// ACPSession.swift — 一个完整能力的 Agent 会话：一轮轮地问、插话、停下、问权限，进程没了接回来
import Foundation

/// 一个完整能力的 Agent 会话（同一 session 多轮追问，上下文保留）。
/// - 整理会话统一由 onPermission 决定。普通会话只读类工具（搜索、抓网页、读文件、查找、思考）自动 allow_once；执行命令、写/改文件等交给 onPermission，没有回调就拒绝。
/// - 单轮不设硬超时，可 cancel；进程崩溃时 onEvent(.error) 并标记会话失效 —— 后端能接回会话的，接着说话时先接回原来的会话（同一个 id）再发。
/// - 所有回调都在主线程。
final class AgentSession {
    /// 旁听所有会话的活动（记忆的来源账本用，见 MemorySources：哪条记忆是哪次对话写的）。主线程上调，参数是会话 id；
    /// 不管是谁开的会话（长按的对话、后台整理、自动任务）都报，不用各自在 onEvent 里接。启动时设一次
    static var monitor: ((String, AgentSessionActivity) -> Void)?

    let agent: RewriteAgent
    /// 实际生效的「模型 · 推理强度」（如「Sonnet · medium」），卡片上显示
    var configLabel = ""
    var onEvent: ((AgentEvent) -> Void)?
    /// 需要用户决定的权限请求；回调传入选中的 optionId（nil = 拒绝/取消）
    var onPermission: ((AgentPermissionRequest, @escaping (String?) -> Void) -> Void)?

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    /// 卡片在主线程读取。可自动接回的进程退出仍沿用同一个会话。
    var needsReopen: Bool { lock.withLock { permanentlyClosed } }
    private var permanentlyClosed = false

    /// 首问附带的截图会不会真的发给 Agent（不收图片的只发文字）
    var acceptsImages: Bool { conn.acceptsImages }
    /// 能不能往正在跑的一轮里插话；不能时插话会先停掉这一轮，再带上这句重新发（卡片上的插话一行据此换提示）
    var supportsSteering: Bool { conn.supportsSteering }
    /// 这个会话接上的 TapKite 本地工具的 key（画布预检的进度按它找到卡片）；没接上为 nil。任务入口每次重接都换新地址并重新核验
    var mcpKey: String? {
        lock.lock(); defer { lock.unlock() }
        return toolKey
    }
    private var toolKey: String?
    /// 仅在「新建任务」入口设置。由会话的串行队列持有，不影响普通对话的启动和恢复。
    private var requiredTool: (timeout: TimeInterval, seen: (String) -> Bool)?

    func requireListedTool(timeout: TimeInterval = 8, seen: @escaping (String) -> Bool,
                           ready: @escaping (Bool) -> Void) {
        q.async {
            self.requiredTool = (timeout, seen)
            self.waitForListedTool(self.mcpKey) { loaded in
                DispatchQueue.main.async { ready(loaded) }
            }
        }
    }

    private func waitForListedTool(_ key: String?, until: DispatchTime? = nil, completion: @escaping (Bool) -> Void) {
        guard let requirement = requiredTool else { completion(true); return }
        guard !closed, let key, !key.isEmpty else { completion(false); return }
        if requirement.seen(key) { completion(true); return }
        let deadline = until ?? (.now() + requirement.timeout)
        guard DispatchTime.now() < deadline else {
            Log.info("[ACP] \(agent.displayName) 未加载本机任务工具，未发送任务指令")
            completion(false)
            return
        }
        q.asyncAfter(deadline: min(deadline, .now() + .milliseconds(80))) {
            self.waitForListedTool(key, until: deadline, completion: completion)
        }
    }


    let sessionId: String
    /// 建会话时的工作目录（接回会话时照用）
    private let cwd: URL
    private let privateDirectory: ACPPrivateDirectory?
    /// 会话在后端那边的 id：记进对话记录，重启后凭它接回来
    var id: String { sessionId }
    private let conn: ACPAgentConnection
    private let q: DispatchQueue
    private let lock = NSLock()
    private var running = false
    private var unattended: Bool { conn.profile == .unattended }
    /// 无人值守只跑一轮。同步标记取消，挡住已排进 ACP 队列的请求或权限回复。
    private var unattendedCancelled = false
    private var unattendedStopped: Bool { lock.withLock { unattendedCancelled } }

    // 以下只在 q 上读写
    private var closed = false
    private var dead: String?
    private var lostUnattendedMode = false
    /// 会话因为 Agent 进程退出而失效、而且后端能接回会话：接着说话时先接回来
    private var revivable: ACPProcessExit?
    /// 正在接回：这期间说的话、插的话排在这里，接回来后按顺序照常处理（nil = 没在接回）
    private var reviveQueue: [() -> Void]?
    /// 这个后端没法追加系统提示：TapKite 的说明（怎么做事、卡片怎么写）放在第一句话前面发，发过就清掉
    var preamble: String?
    private var turn = 0
    private var turnStart = Date()
    private var firstEventAt: Date?
    private var message = ""
    private var thought = ""
    private var toolSinceText = false
    /// 这一轮的工具调用
    private var tools: ACPToolCalls
    /// 这一轮里子 Agent 写的文字 / 思考有几段（没并进主 Agent 的回答，一轮结束时日志里记一笔）
    private var nestedText = 0
    private var pendingPermissions: [String: (rid: Any, options: [ACPMessages.PermissionOption])] = [:]
    /// 已发出、Agent 还没答复插没插进去的插话
    private var steersInFlight = 0
    /// 这一轮结束后紧接着要发的话（插话没插进去、Agent 不支持插话、修改了之前的话），带各自的序号
    private var followUps: [(text: String, round: Int)] = []
    /// 这一轮已经结束、但还有插话没答复：结束事件先压着，等插话有了结果再决定发不发
    private var deferredEnd: AgentEvent?
    /// 停止 / 修改时加一：之前发出的插话这时才回来说「没插进去」，就不再补发
    private var epoch = 0
    /// 已经让这一轮停下、还没停完：这时说的话插不进去，等停下后再发
    private var stopping = false
    /// Agent 此刻在回应用户的第几句话；发出的事件带上它
    private var qRound = 0
    /// 插话之后：插话那一刻还在输出的消息（按 messageId）剩下的片段属于被打断的那段话，不算进对插话的回答
    private var staleMessages: Set<String> = []
    /// 上次插话（或这一轮开始）以来出现过的 messageId
    private var streamingMessages: Set<String> = []
    /// 用户最新一句话的序号（send / steer / restart 时加一，受 lock 保护）。
    /// 事件交到主线程时比它旧就丢掉：用户已经说了新的一句，之前那句的余波（回答片段、结束事件）不再交出去
    private var round = 0

    init(agent: RewriteAgent, sessionId: String, cwd: URL, conn: ACPAgentConnection, queue: DispatchQueue, mcpKey: String? = nil,
                     privateDirectory: ACPPrivateDirectory? = nil) {
        self.agent = agent
        self.sessionId = sessionId
        self.cwd = cwd
        self.privateDirectory = privateDirectory
        self.conn = conn
        self.q = queue
        self.toolKey = mcpKey
        tools = ACPToolCalls(tracksDrafts: agent == .claude, unattended: conn.profile == .unattended, text: Self.toolText,
                             fileExists: { FileManager.default.fileExists(atPath: $0) }, ownTitle: { Self.tapkiteToolTitle?($0, $1) })
        // 在 q 上构造：立即挂上路由
        attach()
    }

    /// 在连接上挂好这个会话的路由（建会话时、接回会话后）
    private func attach() {
        conn.sessionUpdateHandlers[sessionId] = { [weak self] u in self?.handleUpdate(u) }
        conn.permissionHandlers[sessionId] = { [weak self, weak conn] rid, params in
            if let self { self.handlePermission(rid, params) } else { conn?.answerPermission(id: rid, optionId: nil) }
        }
        conn.sessionExitHandlers[sessionId] = { [weak self] exit in self?.markDead(exit: exit) }
        // 手上有事（一轮在跑、等用户确认、后台命令还没跑完）：这时不能换连接
        conn.sessionBusy[sessionId] = { [weak self] in
            guard let self else { return false }
            return self.isRunning || !self.pendingPermissions.isEmpty || !self.backgroundTasks.isEmpty
        }
    }

    deinit {
        // 调用方没 close 就丢掉了：替它收尾（Codex 归档线程）
        if let k = mcpKey { ACPRewriter.agentMCP?.revoke(k) }
        let c = conn, sid = sessionId
        q.async {
            guard c.sessionExitHandlers[sid] != nil else { return }
            c.sessionUpdateHandlers[sid] = nil
            c.permissionHandlers[sid] = nil
            c.sessionExitHandlers[sid] = nil
            c.sessionBusy[sid] = nil
            c.disposeSession(sid)
        }
    }

    // MARK: 公开操作

    /// 发送一轮：首问或追问（同一 session，上下文保留）。images：一起附上的图片文件（agent 不收图片时只发文字）。
    /// 这一轮还在跑时等同 steer（图片不发）
    func send(_ text: String, images: [String] = []) {
        let r = nextRound()
        q.async { self.sendNow(text, images: images, round: r) }
    }

    private func sendNow(_ text: String, images: [String], round r: Int) {
        if unattended && unattendedStopped {
            qRound = r
            emit(.turnEnded(stopReason: "cancelled"))
            return
        }
        guard usable(r, retry: { self.sendNow(text, images: images, round: r) }) else { return }
        if isRunning { inject(text, round: r) } else { startTurn(text, images: images, round: r) }
    }

    /// 插话：这一轮还在跑时把这句送进正在进行的这一轮（Agent 马上看到，不排队等这一轮做完）；
    /// 没在跑就开新一轮。之后的回答、思考都算作对这句的回应，最后只有一个 turnEnded。
    /// Agent 不支持插话、或者插不进去时：先停掉这一轮，停下后马上发这句
    func steer(_ text: String) {
        let r = nextRound()
        q.async { self.sendNow(text, images: [], round: r) }
    }

    /// 换掉正在跑的这一轮（修改了之前说的话）：先停掉，停下后再发 text；被停掉那一轮的余波不会交出去。没在跑就直接发
    func restart(_ text: String) {
        let r = nextRound()
        q.async { self.restartNow(text, round: r) }
    }

    private func restartNow(_ text: String, round r: Int) {
        guard usable(r, retry: { self.restartNow(text, round: r) }) else { return }
        epoch += 1   // 之前还没答复的插话：作废，回来说「没插进去」也不补发
        guard isRunning || steersInFlight > 0 else { startTurn(text, images: [], round: r); return }
        followUps = [(text, r)]
        stopTurn()
        Log.info("[ACP] \(agent.displayName)（Agent）停下第 \(turn) 轮，换成修改后的话")
    }

    /// session/cancel 当前轮（agent 随后以 turnEnded("cancelled") 结束）。还没发出的插话一并作废
    func cancel() {
        if unattended { lock.withLock { unattendedCancelled = true } }
        q.async {
            guard !self.closed else { return }
            self.epoch += 1
            self.followUps.removeAll()
            // 还在接回原来的会话：排着的话不发了（接回照样做完，下次说话就不用再等）
            if self.reviveQueue != nil {
                self.reviveQueue = []
                self.qRound = self.latestRound
                self.emit(.turnEnded(stopReason: "cancelled"))
                return
            }
            // 停的是它自己开的那一轮：没有 session/prompt 在等回应，停了也收不到「已取消」，这里直接收掉
            if self.autoTurnID != nil {
                self.conn.notify("session/cancel", ["sessionId": self.sessionId])
                self.endAutoTurn("cancelled", why: "用户停的")
                return
            }
            self.stopTurn()
        }
    }

    /// 结束会话（Codex 归档线程，Claude 关闭 session）
    func close() {
        lock.withLock {
            permanentlyClosed = true
            if unattended { unattendedCancelled = true }
        }
        q.async {
            guard !self.closed else { return }
            if self.isRunning { self.conn.notify("session/cancel", ["sessionId": self.sessionId]) }
            self.cancelPendingPermissions()
            self.closed = true
            self.setRunning(false)
            self.conn.sessionUpdateHandlers[self.sessionId] = nil
            self.conn.permissionHandlers[self.sessionId] = nil
            self.conn.sessionExitHandlers[self.sessionId] = nil
            self.conn.sessionBusy[self.sessionId] = nil
            if self.dead == nil { self.conn.disposeSession(self.sessionId) }
            if let k = self.mcpKey { ACPRewriter.agentMCP?.revoke(k) }
            Log.info("[ACP] \(self.agent.displayName)（Agent）会话已关闭")
        }
    }

    // MARK: 内部（q 上）

    private func setRunning(_ v: Bool) {
        lock.lock(); let changed = running != v; running = v; lock.unlock()
        // 时刻在这里取（会话那边真正开始 / 停下的那一刻），主线程晚一点收到
        if changed, let m = Self.monitor {
            let sid = sessionId, at = Date()
            DispatchQueue.main.async { m(sid, .running(v, at: at)) }
        }
    }

    /// 用户又说了一句：序号加一（调用方线程上同步做，主线程据此丢掉之前那句的余波）
    private func nextRound() -> Int {
        lock.lock(); defer { lock.unlock() }
        round += 1
        return round
    }

    private var latestRound: Int {
        lock.lock(); defer { lock.unlock() }
        return round
    }

    /// 会话还能用吗；已失效就报错（带上这句的序号，免得被当作余波丢掉）。
    /// 能接回的：先接回原来的会话，接回来再做 retry（正在接回就排队）
    private func usable(_ r: Int, retry: @escaping () -> Void) -> Bool {
        guard !closed else { return false }
        if lostUnattendedMode {
            qRound = r
            emit(.error(agent.unattendedBlockedReason))
            return false
        }
        if reviveQueue != nil {
            reviveQueue?.append(retry)
            return false
        }
        if let d = dead {
            if let exit = revivable {
                reviveQueue = [retry]
                revive(exit)
                return false
            }
            qRound = r
            emit(.error(d))
            return false
        }
        if let requirement = requiredTool, mcpKey.map(requirement.seen) != true {
            qRound = r
            emit(.error("本机任务工具已断开，指令未发送。请重新连接"))
            return false
        }
        return true
    }

    private func startTurn(_ text: String, images: [String], round r: Int) {
        setRunning(true)
        turn += 1
        qRound = r
        deferredEnd = nil
        stopping = false
        let myTurn = turn
        turnStart = Date()
        firstEventAt = nil
        message = ""; thought = ""; toolSinceText = false
        tools.startOver(); nestedText = 0
        staleMessages.removeAll(); streamingMessages.removeAll()
        var prompt = ACPMessages.prompt(text, preamble: preamble)
        preamble = nil
        let extra = prompt.count - 1
        if conn.acceptsImages {
            for path in images {
                guard let data = FileManager.default.contents(atPath: path), data.count <= 4_000_000 else { continue }
                prompt.append(ACPMessages.image(data, path: path))
            }
        }
        Log.info("[ACP] \(agent.displayName)（Agent）第 \(myTurn) 轮开始（\(text.count) 字\(extra > 0 ? "，前面带着 TapKite 的说明" : "")\(prompt.count - 1 - extra > 0 ? "，图片 \(prompt.count - 1 - extra) 张" : "")）")
        let params: [String: Any] = ["sessionId": sessionId, "prompt": prompt]
        conn.request("session/prompt", params, timeout: nil) { r in
            guard myTurn == self.turn, !self.closed, !self.lostUnattendedMode else { return }
            self.setRunning(false)
            self.cancelPendingPermissions()
            let ms = Int(Date().timeIntervalSince(self.turnStart) * 1000)
            let first = self.firstEventAt.map { "\(Int($0.timeIntervalSince(self.turnStart) * 1000))ms" } ?? "-"
            switch r {
            case .success(let res):
                let stop = (res as? [String: Any])?["stopReason"] as? String ?? "end_turn"
                if !self.message.isEmpty { self.conn.noteAuthOK() }
                Log.info("[ACP] \(self.agent.displayName)（Agent）第 \(myTurn) 轮结束 \(stop)：首个事件 \(first) · 总 \(ms)ms · 工具 \(self.tools.count) 次 · 回答 \(self.message.count) 字" + (self.nestedText > 0 ? " · 子 Agent 的文字 \(self.nestedText) 段没并进回答" : ""))
                self.deferredEnd = .turnEnded(stopReason: stop)
            case .failure(let e):
                if case .processExited = e { self.markDead(exit: self.conn.lastExit); return }
                Log.info("[ACP] \(self.agent.displayName)（Agent）第 \(myTurn) 轮失败：\(e.localizedDescription)")
                self.deferredEnd = .error(e.localizedDescription)
            }
            self.settle()
        }
    }

    /// 这一轮还在跑：把这句插进去
    private func inject(_ text: String, round r: Int) {
        // 从这里起 Agent 的输出算作对这句的回应：回答、思考从头累计（卡片上这句已经是新的一段）
        qRound = r
        message = ""; thought = ""; toolSinceText = false
        staleMessages.formUnion(streamingMessages)
        streamingMessages.removeAll()
        if stopping {
            Log.info("[ACP] \(agent.displayName)（Agent）第 \(turn) 轮正在停下：停下后马上发这句")
            followUps.append((text, r))
            return
        }
        guard conn.supportsSteering else {
            Log.info("[ACP] \(agent.displayName)（Agent）不支持插话：停下第 \(turn) 轮，马上发这句")
            followUps.append((text, r))
            stopTurn()
            return
        }
        let ep = epoch
        steersInFlight += 1
        tools.steered()
        Log.info("[ACP] \(agent.displayName)（Agent）第 \(turn) 轮插话（\(text.count) 字）")
        conn.request("_session/steering", ACPMessages.steer(text, sessionId: sessionId), timeout: 60) { res in
            self.steersInFlight -= 1
            guard !self.closed, self.dead == nil else { return }
            let outcome: String
            switch res {
            case .success(let v): outcome = (v as? [String: Any])?["outcome"] as? String ?? "?"
            case .failure(let e): outcome = "出错：\(e.localizedDescription)"
            }
            switch outcome {
            case "injected", "startedNewTurn":
                Log.info("[ACP] \(self.agent.displayName)（Agent）插话已送进第 \(self.turn) 轮")
            case "promptRequired":
                // 这一轮恰好已经做完：这句接着作为新一轮发出
                Log.info("[ACP] \(self.agent.displayName)（Agent）插话时这一轮刚好结束，改成新一轮发出")
                if ep == self.epoch { self.followUps.append((text, r)) }
                // 「在跑」的其实是它自己开的那一轮、而且适配器说现在没有在跑的：那一轮早结束了（结束那条没报上来）。
                // 不收掉的话这句会一直排在后面发不出去
                self.endAutoTurn("end_turn", why: "插话时适配器说没有在跑的一轮", emitEnd: false)
            default:
                Log.info("[ACP] \(self.agent.displayName)（Agent）插话没送进去（\(outcome)）：停下这一轮，马上发这句")
                if ep == self.epoch {
                    self.followUps.append((text, r))
                    self.stopTurn()
                }
            }
            self.settle()
        }
    }

    private func stopTurn() {
        guard isRunning else { return }
        stopping = true
        conn.notify("session/cancel", ["sessionId": sessionId])
        cancelPendingPermissions()   // 规范要求：取消时把挂起的权限请求答 cancelled
    }

    /// 这一轮结束、插话也都有了答复之后：有要接着发的就马上开新一轮（这一轮的结束不交出去），否则交出结束事件
    private func settle() {
        guard !isRunning, steersInFlight == 0, !closed, dead == nil else { return }
        if !followUps.isEmpty {
            let next = followUps
            followUps = []
            startTurn(next.map(\.text).joined(separator: "\n\n"), images: [], round: next.map(\.round).max() ?? latestRound)
        } else if let e = deferredEnd {
            deferredEnd = nil
            emit(e)
        }
    }

    private func emit(_ e: AgentEvent) {
        guard !closed else { return }
        if firstEventAt == nil, isRunning { firstEventAt = Date() }
        // 旁听的不管是哪一句的余波：写了文件就是写了
        if case .toolCall(_, let title, _, _, let detail, _, _) = e, let m = Self.monitor {
            let sid = sessionId
            DispatchQueue.main.async { m(sid, .tool(title: title, detail: detail)) }
        }
        let r = qRound
        DispatchQueue.main.async { [weak self] in
            guard let self, r == self.latestRound else { return }
            self.onEvent?(e)
        }
    }

    /// Agent 进程退出（exit 为 nil = TapKite 自己停掉的）：会话失效。后端能接回会话的，接着说话时再接回来
    private func markDead(exit: ACPProcessExit?) {
        guard dead == nil, !closed else { return }
        // 接回靠后端留着的会话记录：Claude Code 没开对话记录时不落盘，接不回来
        let canRevive = exit != nil && conn.resumeMethod != nil && (agent != .claude || Settings.shared.keepHistory)
        // TapKite 自己换的连接（命令行升级了）、接得回来：不是出错，卡片上不报，下次说话时接回
        let quiet = exit?.replaced == true && canRevive
        let what = exit.map { $0.replaced ? "Agent 的连接\($0.why)" : "Agent 进程\($0.why)" } ?? "Agent 已停止"
        let why = what + (canRevive ? "。接着问会接回原来的会话" : "，本会话已失效，请重新提问")
        dead = why
        revivable = canRevive ? exit : nil
        if !canRevive { lock.withLock { permanentlyClosed = true } }
        setRunning(false)
        pendingPermissions.removeAll()
        followUps.removeAll()
        deferredEnd = nil
        autoTurnID = nil
        if let k = mcpKey { ACPRewriter.agentMCP?.revoke(k) }
        Log.info("[ACP] \(agent.displayName)（Agent）\(why)")
        // 进程没了，它报过的后台任务也就没人报结束了：清掉，卡片上别一直挂着「后台还在跑」
        if !backgroundTasks.isEmpty {
            backgroundTasks.removeAll()
            emit(.background([]))
        }
        if !quiet { emit(.error(why)) }
    }

    /// 原来的子进程最多等多久（它在把手上那一轮做完）；过了就结束它再接回
    private static let survivorWait: TimeInterval = 5 * 60

    /// 接回原来的会话（同一个 id），接回来按顺序处理排着的话。
    /// 适配器被强制结束时它开的子进程没跟着退出、还在把这个会话手上的那一轮做完：先等它做完，免得两个进程同时接着写同一个会话
    private func revive(_ exit: ACPProcessExit) {
        let t0 = Date()
        let waitID = "tapkite-revive-wait", resumeID = "tapkite-revive"
        // 卡片上那一轮的过程里记一行（用户停掉了、没有排着的话时不记：那一轮已经结束了）
        func row(_ id: String, _ title: String, _ status: String, _ detail: String? = nil) {
            guard reviveQueue?.isEmpty == false else { return }
            qRound = latestRound
            emit(.toolCall(id: id, title: title, kind: .other, status: status, detail: detail, images: []))
        }
        // 接不回来：这次排着的话报错；下次说话再试着接（可能只是适配器这会儿没起来）
        func fail(_ msg: String) {
            guard !closed else { reviveQueue = nil; return }
            Log.info("[ACP] \(agent.displayName)（Agent）接不回原来的会话：\(msg)")
            // 接的时候适配器又退出了一次：下次接之前要等的是那一次留下的子进程
            if let last = conn.lastExit, last.pgid != exit.pgid { revivable = last }
            row(resumeID, "接回原来的会话", "failed", msg)
            let waiting = reviveQueue?.isEmpty == false
            reviveQueue = nil
            guard waiting else { return }
            qRound = latestRound
            emit(.error(unattended ? msg : "接不回原来的会话（\(msg)）。再说一次会再试；还不行就从对话记录里重新打开这段对话"))
        }
        func resume() {
            guard !closed else { reviveQueue = nil; return }
            row(resumeID, "接回原来的会话", "in_progress")
            conn.ensureReady(waitForInstall: false) { [weak self] r in
                guard let self else { return }
                if case .failure(let e) = r { fail(e.localizedDescription); return }
                guard self.conn.resumeMethod != nil else { fail("这个后端不支持接回以前的会话"); return }
                let previous = self.requiredTool == nil ? self.mcpKey : nil
                self.conn.createAgentSession(cwd: self.cwd, resume: self.sessionId, mcpKey: previous, privateDirectory: self.privateDirectory) { [weak self] r in
                    guard let self else { return }
                    switch r {
                    case .failure(let e):
                        fail(e.localizedDescription)
                    case .success(let s):
                        if self.closed {
                            // 等接回的时候卡片关了：接回来的也关掉
                            self.conn.disposeSession(s.id)
                            if let k = s.mcpKey { ACPRewriter.agentMCP?.revoke(k) }
                            return
                        }
                        if self.mcpKey != nil && s.mcpKey == nil {
                            // 没有重新接上原有工具，不能把排队的任务指令交给缺少工具的会话。
                            self.conn.disposeSession(s.id)
                            fail("没有重新连上 TapKite 工具，这次指令未发送。请重新连接")
                            return
                        }
                        self.waitForListedTool(s.mcpKey) { loaded in
                            guard loaded, !self.closed else {
                                self.conn.disposeSession(s.id)
                                if let k = s.mcpKey { ACPRewriter.agentMCP?.revoke(k) }
                                fail("未能重新加载本机任务工具，指令未发送")
                                return
                            }
                            self.lock.lock(); self.toolKey = s.mcpKey; self.lock.unlock()
                            self.configLabel = s.label
                            self.dead = nil
                            self.revivable = nil
                            self.attach()
                            Log.info("[ACP] \(self.agent.displayName)（Agent）接回了原来的会话（\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
                            row(resumeID, "接回原来的会话", "completed")
                            let queued = self.reviveQueue ?? []
                            self.reviveQueue = nil
                            for f in queued { f() }
                        }
                    }
                }
            }
        }
        var waited = false
        func waitSurvivors() {
            guard !closed else { reviveQueue = nil; return }
            let alive = exit.survivors(of: sessionId)
            if alive.isEmpty {
                if waited {
                    Log.info("[ACP] \(agent.displayName)（Agent）原来的进程做完退出了（等了 \(Int(Date().timeIntervalSince(t0)))s）")
                    row(waitID, "原来的 Agent 把手上的事做完了", "completed")
                }
                resume()
                return
            }
            if !waited {
                waited = true
                Log.info("[ACP] \(agent.displayName)（Agent）适配器退出后原来的进程 \(alive) 还在跑这个会话：等它做完再接回")
                row(waitID, "原来的 Agent 还在把手上的事做完，做完就接回会话", "in_progress", "最多等 \(Int(Self.survivorWait / 60)) 分钟")
            }
            if Date().timeIntervalSince(t0) > Self.survivorWait {
                Log.info("[ACP] \(agent.displayName)（Agent）原来的进程 \(alive) 等了 \(Int(Self.survivorWait))s 还没做完：结束它，接回会话")
                for pid in alive { kill(pid, SIGTERM) }
                row(waitID, "原来的 Agent 等了 \(Int(Self.survivorWait / 60)) 分钟还没做完，已结束它", "completed")
                q.asyncAfter(deadline: .now() + 2) { resume() }
                return
            }
            q.asyncAfter(deadline: .now() + 2) { waitSurvivors() }
        }
        waitSurvivors()
    }

    private func handleUpdate(_ u: [String: Any]) {
        guard !closed, !lostUnattendedMode else { return }
        if unattended, let mode = ACPConfigOptions.modeUpdate(u), mode != agent.unattendedMode {
            lostUnattendedMode = true
            cancelPendingPermissions()
            if isRunning { conn.cancelPrompt(sessionId: sessionId); setRunning(false) }
            emit(.error(agent.unattendedBlockedReason))
            return
        }
        if autoTurnID != nil { autoTurnLast = Date() }
        switch u["sessionUpdate"] as? String {
        case "agent_message_chunk":
            // 子 Agent 写的字（_meta.claudeCode.parentToolUseId；适配器默认把子 Agent 的文字也流过来）：不是主 Agent 的回答，
            // 不并进正文 —— 不然它的话、它写的 ```tapkite 块会算进这一轮的回答、记进对话记录。没带这个标记的照常收
            if ToolDrafts.nested(u) { nestedText += 1; return }
            guard let t = ACPToolText.text(of: u), !t.isEmpty, fresh(u) else { return }
            movedOn(u)
            // 工具调用前后的两段文字之间空一行，免得粘在一起
            // 代码块（尤其是 tapkite 卡片块）写到一半时不插：空行会落在 JSON 的键名、字符串中间，卡片就解析不出内容
            if toolSinceText, !message.isEmpty, !message.hasSuffix("\n"), !ACPToolText.insideFence(message) { message += "\n\n" }
            toolSinceText = false
            message += t
            emit(.message(message))
        case "agent_thought_chunk":
            // 子 Agent 的思考：同上，不并进主 Agent 的思考
            if ToolDrafts.nested(u) { nestedText += 1; return }
            guard let t = ACPToolText.text(of: u), !t.isEmpty, fresh(u) else { return }
            movedOn(u)
            thought += t
            emit(.thought(thought))
        case "tool_call", "tool_call_update":
            if let st = toolUpdate(u) { emit(st) }
        case "plan":
            let entries = (u["entries"] as? [[String: Any]] ?? []).map {
                (content: $0["content"] as? String ?? "", status: $0["status"] as? String ?? "pending")
            }
            emit(.plan(entries))
        case "async_task_spawned":
            guard let id = u["asyncTaskId"] as? String else { return }
            let name = (u["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (u["description"] as? String) ?? "后台任务"
            if u["taskType"] as? String == "turn" {
                // Agent 自己开的一轮（后台的东西跑完了叫它起来）：正跑着用户的一轮时不算（它的输出本来就并在这一轮里）
                guard !isRunning else { return }
                autoTurnID = id
                autoTurnLast = Date()
                qRound = latestRound
                setRunning(true)
                turn += 1
                turnStart = Date()
                firstEventAt = nil
                message = ""; thought = ""; toolSinceText = false
                tools.startOver(); nestedText = 0
                staleMessages.removeAll(); streamingMessages.removeAll()
                let why = u["description"] as? String ?? ""
                Log.info("[ACP] \(agent.displayName)（Agent）第 \(turn) 轮是它自己开的：\(why.prefix(80))")
                emit(.autonomousTurn(why: why))
                watchAutoTurn(id)
            } else {
                backgroundTasks.removeAll { $0.id == id }
                backgroundTasks.append((id, name))
                Log.info("[ACP] \(agent.displayName)（Agent）后台任务开始：\(name)（现在 \(backgroundTasks.count) 件）")
                emit(.background(backgroundTasks.map(\.name)))
            }
        case "async_task_state_update":
            guard let id = u["asyncTaskId"] as? String, let state = u["state"] as? String, state != "running", state != "paused" else { return }
            if id == autoTurnID {
                endAutoTurn(state == "completed" ? "end_turn" : state == "stopped" ? "cancelled" : state, why: "适配器报 \(state)")
            } else if let i = backgroundTasks.firstIndex(where: { $0.id == id }) {
                let name = backgroundTasks.remove(at: i).name
                Log.info("[ACP] \(agent.displayName)（Agent）后台任务结束（\(state)）：\(name)（还剩 \(backgroundTasks.count) 件）")
                emit(.background(backgroundTasks.map(\.name)))
            }
        default:
            break
        }
    }

    /// 还在后台跑的（放到后台的命令…），和 Agent 自己开的那一轮的任务号
    private var backgroundTasks: [(id: String, name: String)] = []
    private var autoTurnID: String?
    /// 它自己开的那一轮里最近一次有动静（任何更新）的时间
    private var autoTurnLast = Date()

    /// Agent 自己开的那一轮结束。这一轮没有对应的 session/prompt 请求，结束全靠适配器报一条状态；那条没来的话（实际遇到过：
    /// 报了开始、之后什么都没有）会话就一直算「在跑」，后面发的话全被当成插话、排着队永远发不出去 —— 所以还有看门狗和几处兜底会调到这里
    private func endAutoTurn(_ stop: String, why: String, emitEnd: Bool = true) {
        guard autoTurnID != nil else { return }
        autoTurnID = nil
        guard isRunning else { return }
        setRunning(false)
        cancelPendingPermissions()
        Log.info("[ACP] \(agent.displayName)（Agent）第 \(turn) 轮（它自己开的）结束 \(stop)（\(why)）· 回答 \(message.count) 字")
        if emitEnd { emit(.turnEnded(stopReason: stop)) }
        settle()
    }

    /// 看门狗：它自己开的那一轮 45 秒没有任何动静、也没有还在跑的工具 → 当它结束了（最长 30 分钟）
    private func watchAutoTurn(_ id: String) {
        q.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.closed, self.autoTurnID == id else { return }
            let idle = Date().timeIntervalSince(self.autoTurnLast), total = Date().timeIntervalSince(self.turnStart)
            let toolRunning = self.tools.anyRunning
            if (idle > 45 && !toolRunning) || total > 30 * 60 {
                self.endAutoTurn("end_turn", why: "\(Int(idle)) 秒没动静，适配器没报结束")
            } else {
                self.watchAutoTurn(id)
            }
        }
    }

    /// 不是被插话打断的那段话剩下的片段（两家适配器插话后都会把正在输出的那条消息再吐几个字，新的回答换一个 messageId）
    private func fresh(_ u: [String: Any]) -> Bool {
        guard let id = u["messageId"] as? String else { return true }
        if staleMessages.contains(id) { return false }
        streamingMessages.insert(id)
        return true
    }

    /// TapKite 自己的本地工具：去掉前缀的工具名，不是为 nil（见 ACPToolText）
    static func tapkiteToolName(_ tc: [String: Any]) -> String? { ACPToolText.tapkiteToolName(tc) }
    static func tapkiteToolName(title: String) -> String? { ACPToolText.tapkiteToolName(title: title) }

    /// TapKite 其它本地工具在过程里怎么写（工具名去掉前缀、输入 → 一行字；main.swift 接上 TaskTools.displayTitle）。
    /// 不接就照原样显示工具名
    static var tapkiteToolTitle: ((String, [String: Any]?) -> String?)?

    /// 并入一次 tool_call / tool_call_update（或权限请求里的 toolCall，permission），返回要发出的事件
    /// （作废的那几条在这里直接发 toolDropped）
    private func toolUpdate(_ u: [String: Any], permission: Bool = false) -> AgentEvent? {
        let r = tools.update(u, permission: permission)
        report(r.changes)
        if r.splitsText { toolSinceText = true }
        return r.event
    }

    /// Claude 写出了新的文字 / 思考：插话前写到一半的调用不会再写完了
    private func movedOn(_ u: [String: Any]) { report(tools.movedOn(u)) }

    private func report(_ changes: [ACPToolCalls.Change]) {
        for c in changes {
            switch c {
            case .dropped(let id, let title, let why):
                Log.info("[ACP] \(agent.displayName)（Agent）工具调用「\(title)」\(why)：从过程里拿掉")
                emit(.toolDropped(id: id))
            case .revived(let title):
                Log.info("[ACP] \(agent.displayName)（Agent）拿掉的工具调用「\(title)」又有了进展：放回来")
            }
        }
    }

    /// 只在 ACP 队列检查会话状态，不跨线程读界面设置。真正的范围判断由主线程回调完成。
    private var canAnswerPermission: Bool {
        guard unattended else { return true }
        return !closed && dead == nil && isRunning && !stopping && !unattendedStopped
            && !lostUnattendedMode && privateDirectory?.isValid != false
    }

    private func handlePermission(_ rid: Any, _ params: [String: Any]) {
        guard canAnswerPermission else { conn.answerPermission(id: rid, optionId: nil); return }
        let tc = params["toolCall"] as? [String: Any] ?? [:]
        // TapKite 自己的画布预检（只读）：只允许这一次（绝不选「总是允许」，Claude 那个会写持久规则）
        if !unattended, mcpKey != nil, ACPToolText.isCanvasPreview(tc), let allow = ACPMessages.allowOnce(params) {
            if let id = tc["toolCallId"] { tools.markOwn("\(id)") }
            conn.answerPermission(id: rid, optionId: "\(allow)")
            return
        }
        // TapKite 的其它本地工具（定时任务）：建、改、删 TapKite 自己会在卡片上确认，列出、停用、启用不用问；这里不再弹一张写着工具名的权限卡。
        // 同样只允许这一次。没人看着的会话（定时任务自己跑的一轮）调进来，工具那边自己拒绝
        if !unattended, mcpKey != nil, let own = AgentSession.tapkiteToolName(tc), let allow = ACPMessages.allowOnce(params) {
            conn.answerPermission(id: rid, optionId: "\(allow)")
            Log.info("[ACP] \(agent.displayName)（Agent）自动允许 TapKite 的工具：\(own)")
            return
        }
        var kind = AgentToolKind.other
        var title = "工具调用"
        var detail: String?
        if tc["toolCallId"] != nil, let ev = toolUpdate(tc, permission: true), case .toolCall(_, let t, let k, _, _, _, _) = ev {
            emit(ev)
            title = t; kind = k
            let id = "\(tc["toolCallId"]!)"
            detail = tools.permissionDetail(id)
            if unattended { kind = tools.reviewKind(id, shown: kind) }
        }
        let options = ACPMessages.permissionOptions(params)
        // 只读类：自动允许（只允许这一次，不写入任何「总是允许」规则）
        if !unattended, let allow = ACPMessages.autoAllow(kind, options) {
            conn.answerPermission(id: rid, optionId: allow.id)
            Log.info("[ACP] \(agent.displayName)（Agent）自动允许只读操作：\(title)")
            return
        }
        var req = AgentPermissionRequest(title: title, detail: detail, kind: kind, options: options)
        if unattended {
            guard let id = tc["toolCallId"], let targets = tools.items["\(id)"]?.dreamTargets,
                  privateDirectory == nil || !targets.disallowed,
                  options.allSatisfy({ !$0.id.isEmpty }), Set(options.map(\.id)).count == options.count else {
                conn.answerPermission(id: rid, optionId: nil)
                return
            }
            req.dreamTargets = targets
        }
        let key = UUID().uuidString
        pendingPermissions[key] = (rid, options)
        Log.info("[ACP] \(agent.displayName)（Agent）请求用户授权：\(title)")
        let q = self.q
        DispatchQueue.main.async { [weak self] in
            let reply: (String?) -> Void = { choice in q.async { self?.resolvePermission(key, choice) } }
            guard let self, !self.unattendedStopped else { reply(nil); return }
            if let h = self.onPermission { h(req, reply) } else { reply(nil) }
        }
    }

    private func resolvePermission(_ key: String, _ choice: String?) {
        guard let p = pendingPermissions.removeValue(forKey: key) else { return }
        if unattended {
            let once = ACPMessages.unattendedReply(choice, p.options)
            conn.answerPermission(id: p.rid, optionId: canAnswerPermission ? once : nil)
            return
        }
        switch ACPMessages.permissionReply(choice, p.options) {
        case .chosen(let id, let name):
            conn.answerPermission(id: p.rid, optionId: id)
            Log.info("[ACP] \(agent.displayName)（Agent）用户选择：\(name)")
        case .rejected(let id):
            conn.answerPermission(id: p.rid, optionId: id)
            Log.info("[ACP] \(agent.displayName)（Agent）已拒绝")
        case .cancelled:
            conn.answerPermission(id: p.rid, optionId: nil)
        }
    }

    private func cancelPendingPermissions() {
        for p in pendingPermissions.values { conn.answerPermission(id: p.rid, optionId: nil) }
        pendingPermissions.removeAll()
    }

    // MARK: 工具调用的可读化

    private static let toolText = ACPToolText(home: NSHomeDirectory())

    /// 一次工具调用的标题（见 ACPToolText.title）。writing：Claude 还在写这条调用
    static func readableTitle(kind: AgentToolKind, raw: String, input: [String: Any]?, locations: [String], writing: Bool = false) -> String {
        toolText.title(kind: kind, raw: raw, input: input, locations: locations, writing: writing, ownTitle: { tapkiteToolTitle?($0, $1) })
    }
}
