// 一轮会话：这一轮的准入、材料、会话和它做到哪了。会话里的事件、看门狗、停下来、追一句都在这里；
// 什么时候开始、收尾怎么落盘归 MemoryDream，经 Host 交进来
import Foundation

/// 后台整理只需要单轮会话的这部分能力。测试可注入不接触后端的本地会话。
protocol DreamSession: AnyObject {
    var id: String { get }
    var onEvent: ((AgentEvent) -> Void)? { get set }
    var onPermission: ((AgentPermissionRequest, @escaping (String?) -> Void) -> Void)? { get set }
    func send(_ text: String, images: [String])
    func cancel()
    func close()
    func forgetDream()
}

extension AgentSession: DreamSession {
    func forgetDream() { ACPRewriter.shared.forgetSession(agent: agent, sessionId: id, unattended: true) }
}

extension DreamSession {
    /// 不留的会话在 close 时已经按后端能力请求清理。只有原定保留、却没留下对话的才另外请求一次。
    func closeDream(kept: Bool, recorded: Bool = false) {
        close()
        if kept && !recorded { forgetDream() }
    }
}

/// 每轮持有独立的准入状态。扫描或预检期间即使先关再开，也不能把旧轮次继续发出去。
final class DreamRunAccess {
    let manual: Bool
    /// 手动整理可以继续写日报。保存记录一旦关闭，重新开启只对下一轮生效。
    var keepHistory: Bool
    var scanProgress: Progress?
    var scanning: AgentSessionsConfig?
    var activity: AgentActivity?
    var revoked = false
    var stopReason: String { manual ? Self.scopeChanged : Self.automaticDisabled }
    var observers: [NSObjectProtocol] = []

    static let automaticDisabled = "自动整理范围已改变，已停止本轮整理"
    static let scopeChanged = "其它项目的范围已更改，已停止本轮整理"

    init(manual: Bool, keepHistory: Bool) { self.manual = manual; self.keepHistory = keepHistory }
    func stopObserving() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }
    deinit { stopObserving() }
}

final class DreamRound {
    /// 这一轮要问外面的、要告诉外面的。MemoryDream 已经不在了时照「不许、不做」算
    struct Host {
        var budget: () -> DreamBudget
        /// 现在还许不许接着做（会顺带把不许的那一轮作废）
        var permitted: () -> Bool
        var revoke: () -> Void
        /// 发送前用当前设置再核对一次，许了才发
        var send: (_ send: () -> Void) -> Bool
        /// 第一条提示发出去了
        var started: () -> Void
        /// 这一轮到头了：为什么；blocked：后端不许自动执行时它说的那句
        var finish: (_ round: DreamRound, _ why: String, _ blocked: String?) -> Void
    }

    let plan: DreamRoundPlan
    let stamp: String
    let dir: URL
    let agent: RewriteAgent
    let access: DreamRunAccess
    let host: Host
    var manual: Bool { access.manual }
    /// 补跑的那一次（跑完时你正在用电脑，汇报先放在右上角）
    var catchUp = false
    /// 记忆整理前的提交
    private(set) var base = ""
    private(set) var drafts: [String: Date] = [:]
    private(set) var before: [String: Matter] = [:]
    private(set) var written = 0
    private(set) var earlier = 0
    private(set) var scope: DreamScope
    private(set) var session: DreamSession?
    /// 建会话时传给 ACP 的值。收尾时设置可能已经变了。
    var keepSession = false
    private(set) var text = ""
    private var tools: [String: DreamToolUse] = [:]
    private var toolOrder: [String] = []
    private var requests: [DreamToolUse] = []
    private var meter = CheckMeter()
    private var watch: DreamWatch
    private(set) var stopReason: String?
    private var timer: Timer?
    private(set) var done = false
    /// 设置里选的后端（和 agent 不一样 = 这一轮换了一个：日报里说一句是谁整理的）
    var preferred: RewriteAgent?
    /// 做完一轮还缺东西、追了几句让它接着做（DreamBudget.maxNudges）；每次缺的是什么（进运行明细）
    private var nudges = 0
    private(set) var nudgeNotes: [String] = []

    /// 看门狗开过了：这一轮真的开始了（之前是在记整理前的样子）
    var isWatching: Bool { timer != nil }
    /// 这一轮用过的工具，加上问过权限的
    var uses: [DreamToolUse] { toolOrder.compactMap { tools[$0] } + requests }
    var outputFile: URL { dir.appendingPathComponent("daily.json") }

    init(plan: DreamRoundPlan, stamp: String, dir: URL, agent: RewriteAgent, access: DreamRunAccess, scope: DreamScope, now: Date, host: Host) {
        self.plan = plan; self.stamp = stamp; self.dir = dir; self.agent = agent; self.access = access; self.scope = scope; self.host = host
        watch = DreamWatch(started: now)
        // 摘录里标了「可以查证」的项目：只读核实的预算按个数另加一点（整轮的总时长不变）
        meter = CheckMeter(projects: plan.verifiable, budget: host.budget())
    }

    /// 允许写的范围：记忆、事项、技能草稿、日报 / 周报、这一轮的临时目录；offLimits：不许看的（「其它项目的进展」里没勾的项目）
    static func scope(privateDirectory: ACPPrivateDirectory, offLimits: [String] = []) -> DreamScope {
        let r = ReportStore.shared
        return DreamScope(allowed: [AgentMemory.memoryDir.path, MatterStore.shared.dir.path, AgentMemory.draftsDir.path,
                                    r.dailyDir.path, r.weeklyDir.path],
                          root: AgentMemory.root.path, offLimits: offLimits, privateDirectory: privateDirectory)
    }

    func discardExcerpt() {
        if plan.external?.isEmpty == false, scope.privateDirectory?.isValid == true {
            DreamMaterials.discardAgentsFile(in: dir)
        }
    }

    func discardMaterials() {
        if scope.privateDirectory?.isValid == true { try? FileManager.default.removeItem(at: dir) }
    }

    /// 记下整理前的样子：记忆和事项各提交一次、草稿目录、每件事项
    func snapshot() {
        // 平时每一轮对话有改动就各自提交（来源账本）：先把手上还没提交的提交掉，整理结束前不再插别的提交
        MemorySourceHooks.dreamWillStart()
        let snapshot = AgentMemory.commit("整理前快照 \(stamp)")
        base = snapshot ?? AgentMemory.git("rev-parse", "--short", "HEAD").out
        drafts = DreamInspector.draftSnapshot()
        // 事项也先提交一次（用户可能手改过），再记下整理前的样子：日报里「今天有进展的事项」、哪几段今天改写了都按前后比
        let matters = MatterStore.shared
        matters.writeIndex()
        matters.commit("整理前快照 \(stamp)")
        before = matters.snapshot()
    }

    /// 看门狗：墙上时间，每 30 秒看一次（电脑睡醒后第一次看就知道超时了）
    func startWatching() {
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            guard let self, !self.done, self.stopReason == nil else { return }
            guard self.host.permitted() else { self.stop(why: self.access.stopReason); return }
            guard let why = self.watch.check(Date(), budget: self.host.budget()) else { return }
            Log.info("后台整理：\(DreamSchedule.reason(why, budget: self.host.budget()))")
            self.stop(why: why)
        }
    }

    /// 和看门狗共用一个停止流程。先取消，等当前轮安静下来再提交已经发生的改动。
    func stop(why: String) {
        guard !done, stopReason == nil else { return }
        stopReason = why
        guard let session else { host.finish(self, why, nil); return }
        session.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self else { return }
            self.host.finish(self, why, nil)
        }
    }

    /// 会话建好了（或者没建起来）：写材料、接上权限和事件、发第一条提示。all：全部对话，数这周第几次用；skip：不整理哪些来源的
    func opened(_ r: Result<DreamSession, Error>, all: [ConversationRecord], skip: Set<String>) {
        guard host.permitted() else {
            // 会话已建立时仍由 finish 统一关闭、解绑并释放来源账本。
            if case .success(let session) = r { self.session = session }
            host.finish(self, access.stopReason, nil)
            return
        }
        switch r {
        case .failure(let e):
            Log.info("后台整理：会话没建起来（\(e.localizedDescription)）")
            host.finish(self, "会话没建起来（\(e.localizedDescription)）", (e as? ACPRewriteError)?.unattendedBlock)
        case .success(let s):
            session = s
            // 初次协商只能看到空目录。确认权限和本轮目录身份后，才在里面写入对话和项目摘录。
            guard let privateDirectory = scope.privateDirectory, privateDirectory.isValid, (try? FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty) == true else {
                host.finish(self, "本轮临时目录已改变", nil)
                return
            }
            let prep = DreamMaterials.prepare(plan, dir: dir, all: all, skip: skip)
            guard prep.agentsReady else {
                host.finish(self, "无法写入其它项目摘录", nil)
                return
            }
            written = prep.written
            earlier = prep.earlier
            // 来源账本：这个会话写的记作后台整理；整理记录收尾时才建，到时再补上记录 id
            MemorySourceHooks.describe(s.id, MemorySourceOrigin(kind: .dream, backend: agent.displayName, session: s.id,
                                                                excerpt: DreamText.title(now: plan.now)), true)
            // 没人看着：权限请求按 DreamPolicy 自动答（只放行写允许的目录；可能对外的拒；看别处要过预算）
            s.onPermission = { [weak self] req, reply in
                guard let self else { reply(nil); return }
                self.answer(req, reply)
            }
            s.onEvent = { [weak self] ev in self?.handle(ev) }
            let prompt = AgentMemory.located(DreamPrompt.prompt(dir: dir.path, plan: plan, budget: host.budget()))
            guard privateDirectory.isValid else {
                host.finish(self, "本轮临时目录已改变", nil)
                return
            }
            guard host.permitted(), host.send({ s.send(prompt, images: []) }) else {
                host.revoke()
                host.finish(self, access.stopReason, nil)
                return
            }
            host.started()
        }
    }

    private func answer(_ req: AgentPermissionRequest, _ reply: @escaping (String?) -> Void) {
        guard !done, stopReason == nil else { reply(nil); return }
        guard host.permitted() else {
            reply(nil)
            stop(why: access.stopReason)
            return
        }
        let ans = DreamPolicy.decide(kind: req.kind, title: req.title, detail: req.detail, targets: req.dreamTargets,
                                     scope: scope, meter: &meter,
                                     now: Date(), budget: host.budget())
        requests.append(DreamToolUse(kind: req.kind, title: req.title, detail: req.detail, denied: ans != .allow))
        if case .deny(let why) = ans { Log.info("后台整理：拦下「\(req.title)」（\(why)）") }
        reply(DreamPolicy.option(ans, options: req.options))
    }

    private func handle(_ ev: AgentEvent) {
        guard !done else { return }
        if let reason = stopReason {
            switch ev {
            case .turnEnded, .error: host.finish(self, reason, nil)
            default: break
            }
            return
        }
        watch.progressed(Date())
        switch ev {
        case .message(let t): text = t
        case .toolCall(let id, let title, let kind, let status, let detail, _, _):
            // 还没出结果时 detail 是输入（完整命令、文件路径），出了结果就换成输出：只留前者
            if tools[id] == nil { toolOrder.append(id) }
            var u = tools[id] ?? DreamToolUse(kind: kind, title: title)
            u.kind = kind
            u.title = title
            if u.detail == nil, status == "pending" || status == "in_progress" { u.detail = detail }
            tools[id] = u
        case .toolDropped(let id):
            tools[id] = nil
            toolOrder.removeAll { $0 == id }
        case .turnEnded(let why):
            // 说「写好了」不算数：日报交了没有、到期的事项核实了没有、看没看谁找过你，TapKite 数一遍；缺了追一句让它接着做
            if DreamFinishRules.mayNudge(why, nudges: nudges, budget: host.budget()), host.permitted(), let session {
                let output = try? String(contentsOf: outputFile, encoding: .utf8)
                let gaps = DreamFinishRules.gaps(plan: plan, output: output, after: MatterStore.shared.snapshot(), budget: host.budget(),
                                                 chars: DreamMemoryFiles.counter())
                if !gaps.isEmpty {
                    nudges += 1
                    nudgeNotes.append("做完第 \(nudges) 遍还缺：" + gaps.joined(separator: "；") + "，追了一句让它接着做")
                    Log.info("后台整理：还没做完（\(gaps.joined(separator: "；"))），追一句让它接着做（第 \(nudges) 次）")
                    session.send(DreamFinishRules.nudge(gaps), images: [])
                    return
                }
            }
            host.finish(self, why, nil)
        case .error(let e):
            Log.info("后台整理：出错（\(e)）")
            host.finish(self, e, e == agent.unattendedBlockedReason ? e : nil)
        default: break
        }
    }

    /// 到头了：停掉看门狗，收走别的项目的摘录
    func end() {
        done = true
        timer?.invalidate()
        discardExcerpt()
    }

    /// 不留这一轮：来源账本放开、会话关掉，该清的材料清掉
    func discard(head: String, blocked: Bool) {
        MemorySourceHooks.dreamDidEnd(session?.id, nil, base.isEmpty ? nil : base, head.isEmpty ? nil : head, [:])
        session?.closeDream(kept: keepSession)
        if DreamFinishRules.dropsMaterials(revoked: access.revoked, keepHistory: access.keepHistory, blocked: blocked, hasSession: session != nil) { discardMaterials() }
    }
}
