import Cocoa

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

private extension DreamSession {
    /// 不留的会话在 close 时已经按后端能力请求清理。只有原定保留、却没留下对话的才另外请求一次。
    func closeDream(kept: Bool, recorded: Bool = false) {
        close()
        if kept && !recorded { forgetDream() }
    }
}

/// 后台整理：每天在设定的钟点之后、用户第一次空闲 10 分钟且没有对话在跑时，开一个无人值守的 Agent 会话，分六步：
/// 1. 记忆：把值得留下的写进 ~/tapkite/memory（分层见 AgentMemory），重复走过、用户认可的流程打包成技能草稿；
/// 2. 事项：把新对话归到 ~/tapkite/matters 里已有的事项上或新建，改写四段讲法（遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益）、追加进度、
///    更新下一步（见 Matters.swift：记忆记稳定的事实，事项记在变的进度）；从日报「接着聊这件」开的对话凭开场话里的标记归回那件；
/// 3. 只读地核实：这一轮碰过的、没办完今天还没核实过的事项（在跟的每天都看，见 MatterStore.due），先去它记下的地方看一眼现在的样子，
///    再按人和话题查消息（对方回了没有、东西交了没有），和事项写的对不上就改，写进进度（有预算，见 DreamBudget）；
/// 4. 找过你的人：上次真查到的那一刻（State.inboxSince）以后谁 @ 了你、私聊里谁在等你回，用它装着的读消息的技能只读地查，
///    按条交回（要跟几天的记成事项）；没查成不挪那一刻，下一轮接着看；「整理设置」里能关；
/// 5. 没办完的事：TapKite 按记录算出还没收尾的（Facts，只是线索），逐件交给它判断还要不要接着办——办完了要给依据（哪份对话、哪个核实到的事实）；
///    不用接着办的（打个招呼就停了、当场问一句）写了理由就认，只有交给助手办没办成的还要依据；TapKite 记下判断，之后不再带（除非又冒出新的没收尾的事实）；
/// 6. 写 daily.json：判断和措辞（今天做了什么每件的四样——因为什么 / 做了什么 / 为什么这么做 / 结果和收益——和对应的摘录编号、
///    每件要你接着办的一句关键的话和下一步）。日报文档（~/tapkite/daily/）、卡片、件数、链接、对话入口、每件要你接着办的按钮
///    （接着办 / 去拍板 / 接着聊，按记录的事实定）都由 TapKite 按它和事项文件出（DreamReport.swift），数字和看得到的东西对得上；
///    模型漏了的按记录补（不编：只用你的原话和对话最后的结论），只记进运行明细，不在给用户的文档里说谁漏了什么；
///    每周第一次整理成功时多出一份上一周的周报（~/tapkite/weekly/），由这一周日报元信息里每件的四样和对话汇成。
/// 设置里打开了「其它项目的进展」（默认开）：开始前先在后台把勾上的项目里别的 Agent（Claude Code、Codex）这段时间的会话摘一遍
/// （AgentSessions.swift，只取人说的话和 Agent 最后的回复、git 只读），放进这一轮的 agents.md，模型在 daily.json 里按项目交回，TapKite 核对后写进日报一节（DreamProjects.swift）。
///
/// 一轮怎么跑：开始前确认后端能用、网络通（DreamPreflight），不通不开会话，过一会儿再试；会话有总时长和「多久没进展」的上限（按墙上时间）；
/// 权限请求按 DreamPolicy 自动答（只能写记忆、事项、日报、技能草稿和这一轮的临时目录，可能对外的一律拒）。
/// 它说「写好了」不算数：日报交了没有、pending 的每件判断了没有、到期的事项核实了没有、看没看谁找过你，TapKite 数一遍（gaps），缺了追一句让它接着做
/// （最多 DreamBudget.maxNudges 句）；追过了日报还是没交回，这一轮算没正常结束。
/// 没正常结束的一轮不出日报、不弹出来、不挪水位，当天之后再试（最多 3 次，下一次换一个登录着的后端，pickAgent；日报末尾写明是谁整理的）；
/// 直到当天结束都没成，用户回来时说一句（DreamSchedule）。
/// 正常结束：TapKite 提交记忆和事项、数运行说明、落盘日报，把这一轮存成一份对话记录（卡片在里面，接着办 / 不用了 / 打开日报都在卡上），
/// 用户回来时弹到手边（上一份还没看的，新的取代它；旧的在设置的整理记录里还在）。
/// 没有新对话、也没有要判断 / 核实的，但有在跟的事项：TapKite 自己按事项文件写一份「这几件现在什么情况」，不开会话；什么都没有就不出、不打扰。
final class MemoryDream: ObservableObject {
    static let shared = MemoryDream()
    /// 对话记录里 app 一栏写这个：整理时跳过自己留下的记录；History 按它保护这类记录不被普通对话挤掉（History.keptApps）
    static let appName = "TapKite 后台整理"
    /// 整理时跳过哪些来源的对话：自己留下的；启动时还会加上定时 / 条件任务跑出来的（机器按点跑的，跑得勤了全是噪音）
    static var skipApps: Set<String> = [appName]

    /// Coordinator 告诉这里：现在有没有对话在跑（在跑就不打扰）
    var isBusy: () -> Bool = { false }
    /// 主线程每次重新读取引导完成标记和当前设置。启动时由主程序注入，未注入时不自动整理。
    var canRunAutomatic: () -> Bool = { false }

    /// 建会话的回调在主线程执行。测试替换为延迟返回的本地结果。
    var openSession: (RewriteAgent, ACPPrivateDirectory, Bool, @escaping (Result<DreamSession, Error>) -> Void) -> Void = { agent, directory, keep, done in
        ACPRewriter.shared.startAgentSession(agent: agent, cwd: AgentMemory.root, keep: keep, privateDirectory: directory, unattended: true) {
            done($0.map { $0 as DreamSession })
        }
    }
    /// 开始前看一眼 git 能不能用（nil = 能）。测试里换成假的
    var gitCheck: () -> String? = { AgentMemory.gitProblem() }
    /// 整理完了、要打开汇报的那份对话记录
    var openReport: (UUID) -> Void = { _ in }
    /// 说一句话（那天一直没做成、手动整理没做成、没存成对话记录时日报在哪）
    var notify: (String) -> Void = { _ in }
    /// 锁着屏：汇报等解了锁再弹
    var isScreenLocked: () -> Bool = { MemoryDream.screenLocked }
    /// 对话记录从哪来：测试换成临时目录里的（History.shared 一碰就读用户真的记录）
    var history: () -> History = { History.shared }
    /// 用哪个后端（测试换掉：自动选会去读登录信息）
    var agent: () -> RewriteAgent = { AIAgentSelector.effective }
    /// 别的后端现在能不能用（登录着 / 装着）：首选的那个今天没做成、或者不支持自动执行时，换一个能用的（pickAgent）。测试换掉
    var agentReady: (RewriteAgent) -> Bool = { AIAgentSelector.ready($0) }
    /// 要不要看谁找过你（设置里「看谁找过你」；关了第 4 步不查、日报里没有那一节）
    var inboxEnabled: () -> Bool = { Settings.shared.dreamInbox }
    var budget = DreamBudget()
    /// 现在几点、用户多久没碰电脑（秒）：测试换成假的
    var clock: () -> Date = { Date() }
    var idleProbe: () -> Double = { MemoryDream.idleSeconds }
    /// 电脑最近一次醒来 / TapKite 启动的时间（start 时记启动、之后每次醒来记一次）：晚于今天的钟点就是睡着 / 没开着时错过了，回来就补（DreamSchedule）
    var wokeAt: Date?
    /// 补跑完、你正用着电脑：把那份汇报先以圆点放在右上角（刚做完没看），不弹到手边（main.swift 设成 Coordinator.presentBackgroundResult）
    var presentOnShelf: (UUID) -> Void = { _ in }
    /// 现在启用着的自动任务，一条一行（做什么（什么时候））：建议自动任务时交给模型看，已经有的不再建议（main.swift 接到 TaskStore）
    var existingTasks: () -> [String] = { [] }
    /// 放在右上角的那份汇报你已经点开看过、或者已经关掉了（main.swift 看胶囊架）
    var reportSeen: (UUID) -> Bool = { _ in false }
    /// 其它项目的进展：这一轮要不要先扫一遍别的 Agent 的会话（设置里关着为 nil，什么都不读）。测试换成造的会话目录
    var agentScan: () -> AgentScan? = { MemoryDream.standardAgentScan() }
    /// 补跑出来的汇报放上去以后，你离开过（连着几分钟没碰电脑、或者电脑睡过一觉）
    private var awaySeen = false
    private var wakeObserver: NSObjectProtocol?

    @Published private(set) var running = false
    /// 手动撤回范围时已专门提示，日报页无需再提示一次「本次整理已结束」。
    private(set) var manualRunStoppedForScope = false
    /// 又出了一份日报 / 周报（文档落了盘、账也记好了）就加一：设置里的日报页、记忆页凭它重读。
    /// 不能只看 running 变回 false：收尾时要先提交记忆和事项（跑 git 的那几下会转主线程的 run loop，页面就在那时候重画），
    /// 那时日报还没落盘 —— 页面读到的是新的事项、旧的日报列表，之后再没有别的事让它重读（12-11 的日报就这样没出现在设置页里）
    @Published private(set) var revision = 0
    var lastRun: Date? { state.lastRun }
    private var timer: Timer?
    /// 中途关闭再开启记录保存时，当前手动轮次不补建对话。覆盖收尾期间，且不延长观察者的生命周期。
    private weak var currentAccess: RunAccess?
    var manualHistoryPaused: Bool {
        guard running, let access = currentAccess else { return false }
        return access.manual && !access.keepHistory
    }
    /// 尚在等待扫描或预检的轮次。取消后迟到的回调不能释放新一轮的运行标志。
    private var waiting: RunAccess?
    private var active: Active?

    private var state: DreamState {
        get { DreamStateStore.readState() }
        set { DreamStateStore.writeState(newValue) }
    }

    func start() {
        AgentMemory.ensureLayout()
        // 旧的整理状态不进 git（以前在记忆目录里）：没这一行就补上
        AgentMemory.ignore(".dream-state.json")
        MatterStore.shared.ensureLayout()
        _ = state       // 旧位置的状态搬过来
        // 启动、每次醒来记下时间：今天的钟点在这之前已经过了（睡着 / 没开着时错过的），回来就补跑，不等空闲
        woke(at: clock())
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.woke(at: self.clock())
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// 电脑醒来 / TapKite 启动了：记下时间（补跑看它）；睡过一觉也算你离开过（补跑出来放在右上角的汇报，回来时可以弹了）
    func woke(at t: Date) {
        wokeAt = t
        awaySeen = true
        Log.info("后台整理：电脑醒来 / TapKite 启动（\(DreamDates.stamp(t))）")
    }

    /// 用户多久没碰键盘、鼠标、触控板了（秒）
    static var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    /// 锁着屏（锁屏界面上输密码也算碰了电脑：汇报要等解了锁）
    static var screenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// 平时用的扫描：设置里关着为 nil（不读任何会话文件）。读到哪记在 ~/tapkite/.tapkite/agent-sessions.json（不在 git 里、整理那一轮写不到）
    static func standardAgentScan() -> AgentScan? {
        let c = AgentSessionsConfig.load()
        guard c.enabled else { return nil }
        let roots = AgentMemory.root == AgentMemory.realRoot ? [AgentMemory.realRoot] : [AgentMemory.realRoot, AgentMemory.root]
        return AgentScan(sources: AgentSessions.sources(), config: c, exclusions: .standard(tapkiteRoots: roots),
                         marks: AgentMarkStore(url: AgentMemory.metadata(in: AgentMemory.root).appendingPathComponent("agent-sessions.json")))
    }

    /// 每分钟看一次该做什么（DreamSchedule.decide）。时间、用户多久没碰、醒来的时间都走可注入的 clock / idleProbe / wokeAt
    func tick() {
        let st = state
        let set = Settings.shared
        let idle = idleProbe()
        if idle >= DreamSchedule.awayAfter { awaySeen = true }
        let inputs = DreamSchedule.Inputs(now: clock(), enabled: set.dreamEnabled, hour: set.dreamHour, keepHistory: set.keepHistory,
                                          running: running, idle: idle, busy: isBusy(), locked: isScreenLocked(),
                                          lastRun: st.lastRun, pendingReport: st.pendingReport, attempts: st.attempts,
                                          wokeAt: wokeAt, catchUpDay: st.catchUp, pendingAfterAway: st.pendingAfterAway ?? false,
                                          awaySeen: awaySeen, reportSeen: st.pendingReport.map(reportSeen) ?? false)
        let action = DreamSchedule.decide(inputs)
        switch action {
        case .wait:
            break
        case .openReport(let id):
            var s = state; s.pendingReport = nil; s.pendingAfterAway = nil; state = s
            awaySeen = false
            Log.info("后台整理：用户回来了 → 打开日报")
            openReport(id)
        case .forgetReport:
            var s = state; s.pendingReport = nil; s.pendingAfterAway = nil; state = s
            Log.info("后台整理：补跑出来放在右上角的那份汇报你已经看过了 / 关掉了，不再弹")
        case .notify(let text):
            var s = state; s.attempts?.notified = true; state = s
            Log.info("后台整理：那一天一直没做成，告诉用户：\(text)")
            notify(text)
        case .run, .runMissed:
            guard canRunAutomatic() else { return }
            Log.info("后台整理：" + DreamSchedule.trigger(action, wokeAt: wokeAt, hour: set.dreamHour))
            run(manual: false, catchUp: action == .runMissed)
        }
    }

    /// manual：点了「现在整理」（事项与日报 / 记忆）：不等空闲，跑完马上打开日报；没做成当场说一句。
    /// catchUp：补跑（错过了钟点、回来就整理的那一次）：开始了会话就记下今天补过；跑完时你正在用电脑，汇报先以圆点放在右上角
    func run(manual: Bool, catchUp: Bool = false) {
        guard !running else { Log.info("后台整理：已经在跑了"); return }
        let access = RunAccess(manual: manual)
        guard permitted(access) else { return }
        manualRunStoppedForScope = false
        currentAccess = access
        observeAccess(access)
        let now = clock()
        // 其它项目的进展开着：先在后台把别的 Agent 的会话摘一遍（量大，不在主线程上读），摘完再接着做这一轮；关着照旧
        guard let scan = agentScan() else { proceed(access, catchUp: catchUp, now: now, external: nil); return }
        access.scanProgress = Progress.discreteProgress(totalUnitCount: 1)
        access.scanning = scan.config
        guard permitted(access) else { return }
        let st = state
        let since = AgentScan.since(last: st.externalSince, lastRun: st.lastRun, now: now, maxDays: scan.limits.maxDays)
        waiting = access
        running = true
        Log.info("后台整理：先看一眼其它项目里别的 Agent 的会话（\(DreamDates.stamp(since)) 起）")
        scan.runForDream(since: since, until: now, progress: access.scanProgress) { [weak self, weak access] activity in
            guard let self, let access, self.waiting === access else { return }
            self.waiting = nil
            guard self.permitted(access) else { self.running = false; return }
            access.scanProgress = nil
            access.scanning = nil
            access.activity = activity
            self.running = false
            if let activity { Log.info("后台整理：其它项目：" + DreamProjectRules.projectLogLine(activity)) }
            self.proceed(access, catchUp: catchUp, now: now, external: activity)
        }
    }

    /// 需要会话时，等实际发出第一条提示再记为补跑，避免范围变化取消了也占用当天的机会。
    private func markCatchUp(_ catchUp: Bool, now: Date) {
        guard catchUp else { return }
        var s = state; s.catchUp = DreamSchedule.dayString(now, .current); state = s
    }

    /// 算这一轮做什么、开会话（或不开）。external：其它项目这段时间的摘录（关着为 nil）
    private func proceed(_ access: RunAccess, catchUp: Bool, now: Date, external: AgentActivity?) {
        let manual = access.manual
        guard permitted(access) else { return }
        let st = state
        let matters = MatterStore.shared
        matters.ensureLayout()
        let reports = ReportStore.shared
        var draft = DreamPlanRules.plan(all: history().conversations, state: st, matters: matters.list(), now: now, budget: budget,
                                        hadDaily: { !reports.metas(.daily, from: $0, to: $1).isEmpty }, external: external, inbox: inboxEnabled(), skip: Self.skipApps)
        // 收拾：写成流水账的记忆、太长的现状、该清的候选（只在这一轮本来就要开会话时做，不为它单开一轮）
        draft.tidy = DreamMemoryFiles.tidyTargets(budget: budget)
        draft.sweep = DreamMemoryFiles.candidateSweep(asked: st.askedCandidates ?? [], now: now, budget: budget)
        // 自动任务的建议：现在有哪些任务、之前建议过哪些，都交给它看（已经有的、提过的不再提）
        draft.tasks = existingTasks()
        draft.pastIdeas = st.suggestedTasks ?? []
        let plan = draft
        guard permitted(access) else { return }
        switch plan.mode {
        case .nothing:
            var s = st; s.lastRun = now; s.attempts = nil
            if let e = external { s.externalSince = e.until }
            state = s
            markCatchUp(catchUp, now: now)
            Log.info("后台整理：没有新对话、没有没办完的事，也没有在跟的事项，不出日报")
            if manual { notify("没有要整理的：没有新对话、没有没办完的事，也没有在跟的事项") }
        case .tapkiteOnly:
            Log.info("后台整理：没有新对话、没有要判断或核实的，按事项文件写一份日报（不开会话）")
            if concludeWithoutAgent(plan, access: access, catchUp: catchUp) { markCatchUp(catchUp, now: now) }
        case .agent:
            // git 用不了就不开这一轮（过一会儿再试）：照样跑的话记忆和事项提交不上，日报里说不出记忆改了什么，也没法撤销
            let problem = gitCheck()
            guard permitted(access) else { return }
            if let why = problem {
                recordFailure(why, preflight: true, now: clock())
                Log.info("后台整理：开始前检查没过（\(why)），\(Int(DreamSchedule.retryAfterPreflight / 60)) 分钟后再试" + (catchUp ? "（补跑：到时候照样不等空闲）" : ""))
                if manual { notify("这次整理没开始：\(why)") }
                return
            }
            running = true
            let preferred = self.agent()
            let today = DreamSchedule.dayString(now, .current)
            let agent = DreamRunRules.pickAgent(preferred: preferred, failed: st.attempts?.day == today ? st.attempts?.agents ?? [] : [], usable: agentReady)
            if agent != preferred { Log.info("后台整理：\(preferred.displayName) " + (preferred.unattendedMode == nil ? "不支持自动执行" : "今天没做成") + "，这一轮改用 \(agent.displayName)") }
            guard permitted(access) else { running = false; return }
            guard agent.unattendedMode != nil else {
                running = false
                recordBlock(agent.unattendedBlockedReason, manual: manual, preflight: true)
                return
            }
            waiting = access
            DreamPreflight.check(agent) { [weak self, weak access] why in
                guard let self, let access, self.waiting === access else { return }
                self.waiting = nil
                guard self.permitted(access) else { self.running = false; return }
                if let why {
                    self.running = false
                    self.recordFailure(why, preflight: true, now: self.clock())
                    Log.info("后台整理：开始前检查没过（\(why)），\(Int(DreamSchedule.retryAfterPreflight / 60)) 分钟后再试" + (catchUp ? "（补跑：到时候照样不等空闲）" : ""))
                    if manual { self.notify("这次整理没开始：\(why)") }
                    return
                }
                self.startSession(plan, agent: agent, preferred: preferred, access: access, catchUp: catchUp)
            }
        }
    }

    /// 没做成的一次：记原因、排下一次（开始前检查没过的不算进当天的次数）；agent：会话开起来了、没做成的那个后端（下一次换一个试）
    private func recordFailure(_ why: String, preflight: Bool, now: Date, agent: RewriteAgent? = nil) {
        var s = state
        s.attempts = DreamRunRules.failed(s.attempts, why: why, preflight: preflight, now: now, agent: agent?.rawValue)
        state = s
    }

    private func recordBlock(_ reason: String, manual: Bool, preflight: Bool) {
        let last = state.attempts
        recordFailure(reason, preflight: preflight, now: clock())
        if manual || last?.lastError != reason || last?.day != state.attempts?.day {
            notify("后台整理：\(reason)")
        }
    }

    // MARK: 一轮会话

    /// 每轮持有独立的准入状态。扫描或预检期间即使先关再开，也不能把旧轮次继续发出去。
    private final class RunAccess {
        let manual: Bool
        /// 手动整理可以继续写日报。保存记录一旦关闭，重新开启只对下一轮生效。
        var keepHistory = Settings.shared.keepHistory
        var scanProgress: Progress?
        var scanning: AgentSessionsConfig?
        var activity: AgentActivity?
        var revoked = false
        var stopReason: String { manual ? MemoryDream.scopeChanged : MemoryDream.automaticDisabled }
        var observers: [NSObjectProtocol] = []

        init(manual: Bool) { self.manual = manual }
        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }
        deinit { stopObserving() }
    }

    private final class Active {
        let plan: DreamRoundPlan
        let stamp: String
        let dir: URL
        let agent: RewriteAgent
        let access: RunAccess
        var manual: Bool { access.manual }
        /// 补跑的那一次（跑完时你正在用电脑，汇报先放在右上角）
        var catchUp = false
        /// 记忆整理前的提交
        var base = ""
        var drafts: [String: Date] = [:]
        var before: [String: Matter] = [:]
        var written = 0
        var earlier = 0
        var scope: DreamScope
        var session: DreamSession?
        /// 建会话时传给 ACP 的值。收尾时设置可能已经变了。
        var keepSession = false
        var text = ""
        var tools: [String: DreamToolUse] = [:]
        var toolOrder: [String] = []
        var requests: [DreamToolUse] = []
        var meter = CheckMeter()
        var watch: DreamWatch
        var stopReason: String?
        var timer: Timer?
        var done = false
        /// 设置里选的后端（和 agent 不一样 = 这一轮换了一个：日报里说一句是谁整理的）
        var preferred: RewriteAgent?
        /// 做完一轮还缺东西、追了几句让它接着做（DreamBudget.maxNudges）；每次缺的是什么（进运行明细）
        var nudges = 0
        var nudgeNotes: [String] = []

        init(plan: DreamRoundPlan, stamp: String, dir: URL, agent: RewriteAgent, access: RunAccess, scope: DreamScope, now: Date) {
            self.plan = plan; self.stamp = stamp; self.dir = dir; self.agent = agent; self.access = access; self.scope = scope
            watch = DreamWatch(started: now)
        }

        func discardExcerpt() {
            if plan.external?.isEmpty == false, scope.privateDirectory?.isValid == true {
                DreamMaterials.discardAgentsFile(in: dir)
            }
        }

        func discardMaterials() {
            if scope.privateDirectory?.isValid == true { try? FileManager.default.removeItem(at: dir) }
        }
    }

    /// 允许写的范围：记忆、事项、技能草稿、日报 / 周报、这一轮的临时目录；offLimits：不许看的（「其它项目的进展」里没勾的项目）
    static func scope(privateDirectory: ACPPrivateDirectory, offLimits: [String] = []) -> DreamScope {
        let r = ReportStore.shared
        return DreamScope(allowed: [AgentMemory.memoryDir.path, MatterStore.shared.dir.path, AgentMemory.draftsDir.path,
                                    r.dailyDir.path, r.weeklyDir.path],
                          root: AgentMemory.root.path, offLimits: offLimits, privateDirectory: privateDirectory)
    }

    /// 创建会话也是异步的。回到主线程后，发送前用当前设置核对整份摘录。
    func sendIfAllowed(_ external: AgentActivity?, manual: Bool, send: () -> Void) -> Bool {
        if let external, !external.isEmpty, !external.permitted(by: AgentSessionsConfig.load()) { return false }
        guard manual || canRunAutomatic() else { return false }
        send()
        return true
    }
    private static let automaticDisabled = "自动整理范围已改变，已停止本轮整理"
    private static let scopeChanged = "其它项目的范围已更改，已停止本轮整理"

    /// 已发出的内容无法收回。这里只停止后续工作，不把被撤销的一轮当成失败重试。
    private func permitted(_ access: RunAccess) -> Bool {
        guard !access.revoked else { return false }
        if !Settings.shared.keepHistory { access.keepHistory = false }
        if !access.manual && !canRunAutomatic() {
            revoke(access)
        } else if let scan = access.scanning, scan.enabled {
            // 扫描还没交回摘录时，只要原范围有缩小就丢弃这一轮。单纯新增或标记已看不影响。
            let current = AgentSessionsConfig.load()
            if !current.enabled || !Set(scan.agents).isSubset(of: current.agents) || !Set(scan.projects).isSubset(of: current.projects) {
                revoke(access)
            } else if scan.firstOn == nil, current.firstOn != nil {
                // 首次发现刚选入的项目也要覆盖，哪怕扫描启动时还没有名单。
                access.scanning = current
            }
        } else if let activity = access.activity, !activity.isEmpty, !activity.permitted(by: AgentSessionsConfig.load()) {
            revoke(access)
        }
        return !access.revoked
    }

    private func revoke(_ access: RunAccess) {
        guard !access.revoked else { return }
        // 先使本轮失效，再通知。快速重新勾选或重复通知不会复活它，也不会重复提示。
        access.revoked = true
        access.stopObserving()
        access.scanProgress?.cancel()
        if let a = active, a.access === access { a.discardExcerpt() }
        if access.manual {
            manualRunStoppedForScope = true
            notify(Self.scopeChanged)
        }
    }

    private func observeAccess(_ access: RunAccess) {
        // 设置变更在主线程立即处理；其它线程的通知不跨线程读取设置或操作会话。
        for name in [UserDefaults.didChangeNotification, AgentSessionsConfig.changed] {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self, weak access] _ in
                let review = {
                    guard let self, let access, !access.observers.isEmpty, !self.permitted(access) else { return }
                    if self.waiting === access {
                        self.waiting = nil
                        self.running = false
                    } else if let a = self.active, a.access === access, a.timer != nil {
                        self.stop(a, why: access.stopReason)
                    }
                }
                if Thread.isMainThread { review() } else { DispatchQueue.main.async(execute: review) }
            }
            access.observers.append(token)
        }
    }

    /// 和看门狗共用一个停止流程。先取消，等当前轮安静下来再提交已经发生的改动。
    private func stop(_ a: Active, why: String) {
        guard !a.done, a.stopReason == nil else { return }
        a.stopReason = why
        guard let session = a.session else { finish(a, why: why); return }
        session.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak a] in
            if let self, let a { self.finish(a, why: why) }
        }
    }

    private func startSession(_ plan: DreamRoundPlan, agent: RewriteAgent, preferred: RewriteAgent, access: RunAccess, catchUp: Bool) {
        let manual = access.manual
        let all = history().conversations
        guard permitted(access) else { running = false; return }
        let stamp = DreamText.stampFormatter.string(from: plan.now)
        guard let dir = try? DreamMaterials.makeRunDirectory(stamp: stamp),
              let privateDirectory = ACPPrivateDirectory(dir) else {
            running = false
            recordFailure("无法创建本轮临时目录", preflight: true, now: clock())
            if manual { notify("这次整理没开始，无法创建临时目录。") }
            return
        }
        let a = Active(plan: plan, stamp: stamp, dir: dir, agent: agent, access: access,
                       scope: Self.scope(privateDirectory: privateDirectory, offLimits: DreamProjectRules.projectOffLimits(AgentSessionsConfig.load(), skipped: plan.external?.skipped.map(\.root) ?? [],
                                                                         matters: plan.matters)), now: Date())
        a.catchUp = catchUp
        a.preferred = preferred
        // 摘录里标了「可以查证」的项目：只读核实的预算按个数另加一点（整轮的总时长不变）
        a.meter = CheckMeter(projects: plan.verifiable, budget: budget)
        active = a
        // 平时每一轮对话有改动就各自提交（来源账本）：先把手上还没提交的提交掉，整理结束前不再插别的提交
        MemorySourceHooks.dreamWillStart()
        let snapshot = AgentMemory.commit("整理前快照 \(stamp)")
        a.base = snapshot ?? AgentMemory.git("rev-parse", "--short", "HEAD").out
        a.drafts = Self.draftSnapshot()
        // 事项也先提交一次（用户可能手改过），再记下整理前的样子：日报里「今天有进展的事项」、哪几段今天改写了都按前后比
        let matters = MatterStore.shared
        matters.writeIndex()
        matters.commit("整理前快照 \(stamp)")
        a.before = matters.snapshot()
        Log.info("后台整理：开始（\(plan.fresh.count) 份新对话，没办完的细看 \(plan.reviewed.count) 件、按记录列 \(plan.overflow.count) 件，"
                 + "要核实的事项 \(plan.due.count) 件，\(agent.displayName)，材料在 \(dir.path)）")
        // 上面的 git 调用会转动主线程的 RunLoop，期间可能关掉自动整理或缩小项目范围。
        guard permitted(access) else { finish(a, why: access.stopReason); return }
        // 看门狗：墙上时间，每 30 秒看一次（电脑睡醒后第一次看就知道超时了）
        a.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self, weak a] _ in
            guard let self, let a, !a.done, a.stopReason == nil else { return }
            guard self.permitted(a.access) else { self.stop(a, why: a.access.stopReason); return }
            guard let why = a.watch.check(Date(), budget: self.budget) else { return }
            Log.info("后台整理：\(DreamSchedule.reason(why, budget: self.budget))")
            self.stop(a, why: why)
        }
        let keep = access.keepHistory
        a.keepSession = keep
        openSession(agent, privateDirectory, keep) { [weak self, weak a] r in
            guard let self, let a, !a.done else {
                if case .success(let s) = r { s.closeDream(kept: keep) }
                return
            }
            guard self.permitted(a.access) else {
                // 会话已建立时仍由 finish 统一关闭、解绑并释放来源账本。
                if case .success(let session) = r { a.session = session }
                self.finish(a, why: a.access.stopReason)
                return
            }
            switch r {
            case .failure(let e):
                Log.info("后台整理：会话没建起来（\(e.localizedDescription)）")
                self.finish(a, why: "会话没建起来（\(e.localizedDescription)）", blocked: (e as? ACPRewriteError)?.unattendedBlock)
            case .success(let s):
                a.session = s
                // 初次协商只能看到空目录。确认权限和本轮目录身份后，才在里面写入对话和项目摘录。
                guard privateDirectory.isValid, (try? FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty) == true else {
                    self.finish(a, why: "本轮临时目录已改变")
                    return
                }
                let prep = DreamMaterials.prepare(plan, dir: dir, all: all, skip: Self.skipApps)
                guard prep.agentsReady else {
                    self.finish(a, why: "无法写入其它项目摘录")
                    return
                }
                a.written = prep.written
                a.earlier = prep.earlier
                // 来源账本：这个会话写的记作后台整理；整理记录收尾时才建，到时再补上记录 id
                MemorySourceHooks.describe(s.id, MemorySourceOrigin(kind: .dream, backend: agent.displayName, session: s.id,
                                                                    excerpt: DreamText.title(now: plan.now)), true)
                // 没人看着：权限请求按 DreamPolicy 自动答（只放行写允许的目录；可能对外的拒；看别处要过预算）
                s.onPermission = { [weak self, weak a] req, reply in
                    guard let self, let a, !a.done, a.stopReason == nil else { reply(nil); return }
                    guard self.permitted(a.access) else {
                        reply(nil)
                        self.stop(a, why: a.access.stopReason)
                        return
                    }
                    let ans = DreamPolicy.decide(kind: req.kind, title: req.title, detail: req.detail, targets: req.dreamTargets,
                                                 scope: a.scope, meter: &a.meter,
                                                 now: Date(), budget: self.budget)
                    a.requests.append(DreamToolUse(kind: req.kind, title: req.title, detail: req.detail, denied: ans != .allow))
                    if case .deny(let why) = ans { Log.info("后台整理：拦下「\(req.title)」（\(why)）") }
                    reply(DreamPolicy.option(ans, options: req.options))
                }
                s.onEvent = { [weak self, weak a] ev in
                    guard let self, let a, !a.done else { return }
                    if let reason = a.stopReason {
                        switch ev {
                        case .turnEnded, .error: self.finish(a, why: reason)
                        default: break
                        }
                        return
                    }
                    a.watch.progressed(Date())
                    switch ev {
                    case .message(let t): a.text = t
                    case .toolCall(let id, let title, let kind, let status, let detail, _, _):
                        // 还没出结果时 detail 是输入（完整命令、文件路径），出了结果就换成输出：只留前者
                        if a.tools[id] == nil { a.toolOrder.append(id) }
                        var u = a.tools[id] ?? DreamToolUse(kind: kind, title: title)
                        u.kind = kind
                        u.title = title
                        if u.detail == nil, status == "pending" || status == "in_progress" { u.detail = detail }
                        a.tools[id] = u
                    case .toolDropped(let id):
                        a.tools[id] = nil
                        a.toolOrder.removeAll { $0 == id }
                    case .turnEnded(let why):
                        // 说「写好了」不算数：日报交了没有、到期的事项核实了没有、看没看谁找过你，TapKite 数一遍；缺了追一句让它接着做
                        if why == "end_turn", a.nudges < self.budget.maxNudges, self.permitted(a.access), let session = a.session {
                            let output = try? String(contentsOf: a.dir.appendingPathComponent("daily.json"), encoding: .utf8)
                            let gaps = DreamFinishRules.gaps(plan: a.plan, output: output, after: MatterStore.shared.snapshot(), budget: self.budget,
                                                             chars: DreamMemoryFiles.counter())
                            if !gaps.isEmpty {
                                a.nudges += 1
                                a.nudgeNotes.append("做完第 \(a.nudges) 遍还缺：" + gaps.joined(separator: "；") + "，追了一句让它接着做")
                                Log.info("后台整理：还没做完（\(gaps.joined(separator: "；"))），追一句让它接着做（第 \(a.nudges) 次）")
                                session.send(DreamFinishRules.nudge(gaps), images: [])
                                return
                            }
                        }
                        self.finish(a, why: why)
                    case .error(let e):
                        Log.info("后台整理：出错（\(e)）")
                        self.finish(a, why: e, blocked: e == agent.unattendedBlockedReason ? e : nil)
                    default: break
                    }
                }
                let prompt = AgentMemory.located(DreamPrompt.prompt(dir: dir.path, plan: plan, budget: self.budget))
                guard privateDirectory.isValid else {
                    self.finish(a, why: "本轮临时目录已改变")
                    return
                }
                guard self.permitted(a.access), self.sendIfAllowed(plan.external, manual: manual, send: { s.send(prompt, images: []) }) else {
                    self.revoke(a.access)
                    self.finish(a, why: a.access.stopReason)
                    return
                }
                self.markCatchUp(catchUp, now: plan.now)
            }
        }
    }

    private func finish(_ a: Active, why: String, blocked: String? = nil) {
        guard !a.done, active === a else { return }
        a.done = true
        active = nil
        // 收尾全做完（提交、日报落盘、记账）才算不在跑：中途跑 git 会转 run loop，早早标成不在跑的话页面读到一半的东西，定时那一下也可能再开一轮
        defer { running = false }
        a.timer?.invalidate()
        a.discardExcerpt()
        let matters = MatterStore.shared
        let sid = a.session?.id
        let outputFile = a.dir.appendingPathComponent("daily.json")
        func discard(head: String) {
            MemorySourceHooks.dreamDidEnd(sid, nil, a.base.isEmpty ? nil : a.base, head.isEmpty ? nil : head, [:])
            a.session?.closeDream(kept: a.keepSession)
            if a.access.revoked || !a.access.keepHistory || blocked != nil || a.session == nil { a.discardMaterials() }
        }
        // 日报没交回（没写 daily.json、写坏了）也算没正常结束：以前照样拿记录拼一份「你说：… / 助手最后说：…」的日报、把这一轮记成做完，
        // 那几份对话再没人整理，那段时间找过你的消息也再没人看
        let handed = a.scope.isAllowed(outputFile.path) ? DreamHandback.parse(try? String(contentsOf: outputFile, encoding: .utf8)) : nil
        let delivered = handed?.delivered == true
        var why = why
        if why == "end_turn", !delivered, !a.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { why = "no_report" }
        guard permitted(a.access), why == "end_turn", delivered else {
            // 没正常结束：不出日报、不弹出来。它已经改了的留着（各自有证据，下一轮接着整理），提交了好退回
            AgentMemory.commit("后台整理 \(a.stamp)：没正常结束，留下的改动")
            matters.writeIndex()
            matters.commit("后台整理 \(a.stamp)：没正常结束，留下的改动")
            let head = AgentMemory.git("rev-parse", "--short", "HEAD").out
            discard(head: head)
            guard permitted(a.access) else { Log.info("后台整理：范围或自动整理设置已变更，不发布本轮报告"); return }
            if let blocked {
                recordBlock(blocked, manual: a.manual, preflight: false)
                return
            }
            let reason = DreamSchedule.reason(why, budget: budget)
            recordFailure(reason, preflight: false, now: clock(), agent: a.agent)
            Log.info("后台整理：没正常结束（\(why) → \(reason)），不出日报，过一会儿再试")
            if a.manual { notify("这次整理没做成：\(reason)。过一会儿会自己再试。") }
            return
        }
        // 提交之前先补：四段里被写丢了的沿用上一次的、「接着聊这件」开的对话记进那件的相关对话（只进运行明细）
        let repairs = Self.repairMatters(before: a.before, fresh: a.plan.fresh, store: matters)
        // checks 里有的记下今天核实过（frontmatter 的 checked）：没看到变化的不往进度里加，靠它下一轮才不会再看一遍
        Self.markChecked(handed?.checks.map(\.matter) ?? [], today: DreamDates.day(a.plan.now), store: matters)
        let after = matters.snapshot()
        let m = Self.measure(stamp: a.stamp, base: a.base, drafts: a.drafts, before: a.before, after: after, matters: matters,
                             uses: a.toolOrder.compactMap { a.tools[$0] } + a.requests, scope: a.scope, digests: a.written, earlier: a.earlier)
        // measure 会运行 git 并处理主线程事件。范围收窄后不再读取这轮输出。
        guard permitted(a.access) else { discard(head: m.head); return }
        let output = try? String(contentsOf: outputFile, encoding: .utf8)
        guard let done = conclude(plan: a.plan, output: output, before: a.before, after: after, stats: m.stats, memoryFiles: m.memoryFiles,
                                  drafts: m.drafts, undo: m.undo, session: sid, agent: a.agent, access: a.access, repairs: repairs + a.nudgeNotes,
                                  remarks: DreamRunRules.switchRemark(used: a.agent, preferred: a.preferred).map { [$0] } ?? [], catchUp: a.catchUp) else {
            discard(head: m.head)
            return
        }
        // 账本里这一轮写下的那几条补记「依据的对话」（记忆页的来源一行：后台整理 · 依据哪次对话，能点开）
        MemorySourceHooks.dreamDidEnd(sid, done.record, a.base.isEmpty ? nil : a.base, m.head.isEmpty ? nil : m.head, done.basis)
        a.session?.closeDream(kept: a.keepSession, recorded: done.record != nil)
        if done.record == nil { a.discardMaterials() }
        Log.info("后台整理：结束（\(why)）")
    }

    /// 正常结束后 TapKite 自己数的：先提交记忆和事项（Agent 被告知不要提交），再看整理前后两次提交的差异（记忆）、目录前后（草稿）、
    /// 用过的工具（三类动作）、没有证据的记忆。测试照这个走一遍（临时目录里的记忆仓库）
    static func measure(stamp: String, base: String, drafts: [String: Date], before: [String: Matter], after: [String: Matter], matters: MatterStore,
                        uses: [DreamToolUse], scope: DreamScope, digests: Int, earlier: Int)
        -> (stats: DreamStats, memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, head: String) {
        AgentMemory.commit("后台整理 \(stamp)")
        let head = AgentMemory.git("rev-parse", "--short", "HEAD").out
        matters.writeIndex()
        matters.commit("后台整理 \(stamp)：" + DreamRunNotes.matterLine(MatterDelta.between(before, after)))
        var stats = DreamStats(digests: digests, earlier: earlier)
        var memoryFiles: [(status: String, path: String)] = []
        if !base.isEmpty, AgentMemory.git("cat-file", "-e", base).ok {
            let ns = AgentMemory.git("-c", "core.quotePath=false", "diff", "--name-status", "-M", base, "HEAD").out
            let m = DreamRunNotes.memoryChanges(nameStatus: ns)
            stats.memories = m.memories
            stats.files = m.files
            let learning = AgentMemory.git("diff", "--unified=0", base, "HEAD", "--", "LEARNING.md").out
            stats.candidates = DreamRunNotes.candidateChanges(learningDiff: learning)
            // 候选没有单独的文件：LEARNING.md 的差异按条拆开，每条记成 LEARNING.md#<名字>（日报里一条一行地讲）
            memoryFiles = DreamRunNotes.memoryFiles(nameStatus: ns) + DreamRunNotes.candidateFiles(learningDiff: learning)
        }
        let d = DreamRunNotes.draftChanges(before: drafts, after: draftSnapshot())
        stats.drafts = d.new + d.updated
        let acts = DreamActions.summarize(uses, scope: scope)
        stats.looks = acts.looks
        stats.outward = acts.outward
        stats.blocked = acts.blocked
        stats.unevidenced = MemoryEvidence.missingCount(in: AgentMemory.memoryDir)
        var info: [String: String] = [:]
        for n in stats.drafts { info[n] = draftDescription(n) }
        let undo = DreamRunNotes.undoCard(base: base, head: head, files: stats.files, newDrafts: d.new, counted: stats.memories != nil,
                                          displayRoot: AgentMemory.displayRoot)
        return (stats, memoryFiles, info, undo, head)
    }

    /// 没开会话的那种：只按事项文件写一份「这几件现在什么情况」
    private func concludeWithoutAgent(_ plan: DreamRoundPlan, access: RunAccess, catchUp: Bool) -> Bool {
        let m = MatterStore.shared.snapshot()
        return conclude(plan: plan, output: nil, before: m, after: m, stats: DreamStats(memories: 0), memoryFiles: [], drafts: [:], undo: nil,
                     session: nil, agent: nil, access: access, withoutAgent: true, catchUp: catchUp) != nil
    }

    /// 收尾（正常结束、或者不用开会话的）：算日报、落盘、存对话记录、记账（deliver），打开或等用户回来。
    /// 返回存下的对话记录 id、每条记忆依据的对话（给来源账本补记）
    private func conclude(plan: DreamRoundPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                          memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                          agent: RewriteAgent?, access: RunAccess, withoutAgent: Bool = false, repairs: [String] = [],
                          remarks: [String] = [], catchUp: Bool) -> (record: UUID?, basis: [String: [MemorySourceBasis]])? {
        // 状态现读：整理期间用户可能点过「不用了」
        guard let d = try? Self.deliver(plan: plan, output: output, before: before, after: after, stats: stats, memoryFiles: memoryFiles, drafts: drafts,
                             undo: undo, session: session, agent: agent, state: state, history: history(), store: .shared, budget: budget,
                             withoutAgent: withoutAgent, now: clock(), repairs: repairs, remarks: remarks, beforeSave: {
                                 guard self.permitted(access) else { throw CancellationError() }
                                 access.stopObserving()
                                 return access.keepHistory
                             }) else { return nil }
        var st = d.state
        st.pendingAfterAway = nil
        let basis = DreamRunNotes.ledgerBasis(d.report.memory)
        // 日报落盘了、账在下面三条路里都当场记好：这一句排在它们后面发出去（页面下一次重画时重读，读到的是齐的）
        defer { revision += 1 }
        if let record = d.record, access.manual { st.pendingReport = nil; state = st; openReport(record); return (record, basis) }
        // 补跑完的时候你正在用电脑：汇报先以圆点放在右上角（刚做完没看），不弹到手边打断你；你点它、或者下一次离开再回来时才弹
        if let record = d.record, DreamSchedule.presentation(catchUp: catchUp, idle: idleProbe(), locked: isScreenLocked()) == .shelfFirst {
            st.pendingAfterAway = true
            awaySeen = false
            state = st
            Log.info("后台整理：补跑完了，你正在用电脑 → 汇报先放在右上角（圆点），等你点开或下次回来再弹")
            presentOnShelf(record)
            return (record, basis)
        }
        state = st
        // 没开「保存语音与对话记录」：卡片存不下，日报文档照样落了盘，说一句在哪
        if d.record == nil { notify("日报写好了：\(AgentMemory.displayRoot)/daily/\(d.name).md（本轮没保存对话记录，没有卡片）") }
        return (d.record, basis)
    }

    /// 一轮收尾交出来的
    struct DreamDelivery {
        /// 存下的对话记录（没开「保存语音与对话记录」为 nil）
        var record: UUID?
        /// 记好账的整理状态（pendingReport 已经换成这一份）
        var state: DreamState
        var name: String
        var markdown: String
        /// 存进对话记录的原文（开头的关键几行 + 卡片）
        var raw: String
        var weekly: String?
        /// 文档结构、文档和卡片的一致性有问题的地方（空 = 没问题）
        var problems: [String]
        var report: DailyReport
    }

    /// 收尾：算日报（conclude）→ 周报 → 文档和卡片 → 对一遍 → 存对话记录 → 落盘文档和元信息 → 记账。
    /// history、store 交进来：测试用临时目录里的，不碰用户真的对话记录。
    /// beforeSave 在发布前复核。抛错即放弃发布，返回 false 时只留报告，不建对话。
    static func deliver(plan: DreamRoundPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                        memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                        agent: RewriteAgent?, state: DreamState, history: History, store: ReportStore, budget: DreamBudget,
                        withoutAgent: Bool, now: Date, repairs: [String] = [], remarks: [String] = [],
                        beforeSave: () throws -> Bool) rethrows -> DreamDelivery {
        var st = state
        let name = store.nextDailyName(for: plan.now)
        // 上一份还没看：新的一份取代它成为「回来时打开的那一份」，旧的还在整理记录里；旧的里没处理的事，这一份照样按记录接着列
        let replaced = st.pendingReport.flatMap { id in store.list().first { $0.meta.conversation == id && $0.meta.kind == .daily } }
            .map { DreamReplaced(name: $0.meta.name, done: $0.meta.done.count) }
        let input = DreamWrapUpInput(plan: plan, name: name, output: output, before: before, after: after, stats: stats,
                                       memoryFiles: memoryFiles, drafts: drafts, doneMatters: st.doneMatters ?? [:], replaced: replaced,
                                       exists: { history.conversation($0) != nil }, record: { history.conversation($0) },
                                       budget: budget, withoutAgent: withoutAgent, repairs: repairs, remarks: remarks)
        var result = DreamWrapUp.conclude(input, reads: DreamMemoryFiles.reads())
        // 周报：每周第一次整理成功时，出上一周的
        var weeklyCards: [[String: Any]] = []
        var weeklyDoc: (String, ReportMeta)?
        if let w = plan.weekly {
            let wr = DreamWeekly.build(name: w.name, start: w.start, end: w.end, matters: Array(after.values),
                                       dailies: store.metas(.daily, from: w.start, to: w.end), open: result.meta.todo,
                                       exists: { history.conversation($0) != nil }, extra: result.report.work, extraProjects: result.report.projects)
            weeklyCards = DreamWeekly.cards(wr)
            var ws = DreamStats()
            ws.touched = wr.matters.count; ws.done = wr.done.count; ws.stuck = wr.stuck.count; ws.dailies = wr.dailies.count
            weeklyDoc = (DreamReportText.weekly(wr), ReportMeta(kind: .weekly, name: wr.name, date: plan.now, conversation: nil, session: nil,
                                                                headline: "这一周 \(wr.matters.count) 件事项有进展，办完 \(wr.done.count) 件，还卡着 \(wr.stuck.count) 件",
                                                                summary: "周报 \(wr.name)", stats: ws, notes: [], done: wr.done))
            result.report.weekly = w.name
        }
        let markdown = DreamReportText.daily(result.report)
        // 周报那张接在日报入口后面
        var cards = DreamReportCards.daily(result.report)
        if !weeklyCards.isEmpty, let i = cards.firstIndex(where: { ($0["id"] as? String) == "dream-report" }) { cards.insert(contentsOf: weeklyCards, at: i + 1) }
        var raw = DreamSayRules.prose(result.report) + "\n\n" + cards.map(DreamReportCards.block).joined(separator: "\n\n")
        if let undo { raw += "\n\n" + undo }
        let title = DreamText.title(now: plan.now) + (plan.weekly.map { " · 附周报 \($0.name)" } ?? "")
        // 落盘那一刻拿这一轮的卡片和文档对一遍：卡片照这份记录重放（AICardReplay），就是卡片外壳 / 设置页会画的那组
        let shown = AICardReplay.replay([.init(user: true, text: title), .init(user: false, text: raw)], states: [:]).cards
        var problems = DreamReportText.validate(markdown) + DreamReportText.consistency(markdown, cards: shown)
            + DreamReportText.consistency(markdown, meta: result.meta).map { "元信息：" + $0 }
        if let w = weeklyDoc { problems += DreamReportText.validate(w.0, kind: .weekly).map { "周报：" + $0 } }
        if !problems.isEmpty { Log.info("后台整理：日报自检有问题：" + problems.joined(separator: "；")) }
        // 同步写入前最后核对一次，不先保存历史再尝试删除。
        let keepHistory = try beforeSave()
        // 存成对话记录：卡片和卡片状态只在这里（设置页凭记录 id 来取）
        var record: UUID?
        if keepHistory, let id = history.startConversation(agent: agent?.displayName ?? "TapKite", app: appName, scene: nil, fieldText: nil, question: title) {
            record = id
            history.appendTurn(id, ConversationTurn(role: .assistant, text: AICardProtocol.split(raw).prose, raw: raw))
            if let agent, let session { history.setSession(id, backend: agent.rawValue, sessionId: session) }
        }
        var meta = result.meta
        meta.conversation = record
        meta.session = record == nil ? nil : session
        meta.weekly = plan.weekly?.name
        store.save(markdown: markdown, meta: meta)
        if var w = weeklyDoc {
            w.1.conversation = record
            w.1.session = meta.session
            store.save(markdown: w.0, meta: w.1)
            st.lastWeekly = w.1.name
        }
        Log.info("后台整理：日报 daily/\(name).md（要你接着办 \(result.report.todo.count) 件、今天做了 \(result.report.work.count) 件、办完 \(result.report.done.count) 件）"
                 + (plan.weekly.map { "，周报 weekly/\($0.name).md" } ?? "") + "。" + DreamRunNotes.runLine(result.report.stats))
        // 记账：判断、列过的、办完的事项、水位线
        st.lastRun = now
        st.attempts = nil
        if let w = plan.maxUpdated { st.watermark = w }
        st.carry = DreamCarryRules.nextMarks(st.carry ?? [:], all: history.conversations, displayed: result.displayed, held: plan.held + result.held,
                             verdicts: result.verdicts, now: now)
        st.doneMatters = result.doneMatters
        if let e = plan.external { st.externalSince = e.until }
        // 找过你的：这一轮真查了才挪到这一轮开始的那一刻（没查成的下一轮从原来的地方接着看）
        if result.report.inboxScanned { st.inboxSince = plan.now }
        // 问过「留不留」的候选：一条只问一次（最多记 200 条）
        if !plan.sweep.stale.isEmpty { st.askedCandidates = Array(((st.askedCandidates ?? []) + plan.sweep.stale).suffix(200)) }
        // 建议过的自动任务：记下来，之后不再提（建没建都算提过）
        if !result.report.taskIdeas.isEmpty {
            let marks = result.report.taskIdeas.map { DreamTaskIdeaMark(key: $0.key, what: $0.what, at: plan.now) }
            st.suggestedTasks = Array(((st.suggestedTasks ?? []) + marks).suffix(DreamTaskIdeaMark.keep))
        }
        if let record { st.pendingReport = record }
        return DreamDelivery(record: record, state: st, name: name, markdown: markdown, raw: raw, weekly: plan.weekly?.name,
                             problems: problems, report: result.report)
    }

    /// 汇报卡上点了「不用了」（tapkite://dismiss/<id>，main.swift 认出来交到这里）：这份对话眼下没收尾的事不再提醒。
    /// 按点的那一刻记：之后对话又有了新的几轮、或者又有交回没办成，照样再列出来（见 isCurrent）。对话记录已经不在了的返回 false
    @discardableResult
    func dismiss(_ id: UUID) -> Bool {
        guard let c = history().conversation(id) else { return false }
        var st = state
        st.carry = DreamCarryRules.dismissing(st.carry ?? [:], c, now: Date())
        state = st
        return true
    }

    /// 整理收尾、提交之前 TapKite 补的两样，返回运行明细里的几行（不给用户看）：
    /// - 四段里这一轮被清空了的（整理前有字，整理后空了或整段没了）：沿用上一次的那一段写回去。提示语要求没结果也写「还没有结果」，
    ///   空着多半是 Agent 重写文件时丢了；讲法不该因为一次漏写倒退
    /// - 从「接着聊这件」开的对话（第一句带着事项 id 的标记）：没记进那件「相关对话」的补上，下一轮、设置页都认得出它属于哪件
    static func repairMatters(before: [String: Matter], fresh: [ConversationRecord], store: MatterStore) -> [String] {
        var notes: [String] = []
        let now = store.snapshot()
        for id in before.keys.sorted() {
            guard let old = before[id], let new = now[id] else { continue }
            for (i, label) in MatterStory.labels.enumerated() {
                let was = old.story(label).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !was.isEmpty, new.story(label).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                // 没有这一段就插在它后面那几段前面（顺序照格式）
                if store.setSection(id, label, was, before: Array(MatterFile.sections.dropFirst(i + 1))) {
                    notes.append("事项 \(id) 的「\(label)」这一轮被写丢了，沿用了上一次的")
                }
            }
        }
        for c in fresh {
            guard let id = DreamFactRules.chatMatter(c), now[id] != nil else { continue }
            if store.addConversation(id, c.id, line: String(DreamText.shortFormatter.string(from: c.started).prefix(5)) + "「接着聊这件」") {
                notes.append("「接着聊这件」开的对话（\(c.id.uuidString.prefix(8))）记进了事项 \(id) 的相关对话")
            }
        }
        return notes
    }

    /// daily.json 的 checks 里写到的事项（写了 .md 的去掉）记下今天核实过了，见 MatterStore.markChecked
    @discardableResult
    static func markChecked(_ names: [String], today: String, store: MatterStore) -> [String] {
        store.markChecked(names.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 }, today: today)
    }

    /// 技能草稿目录下每份草稿最后一次修改的时间（草稿不在 git 里，靠前后比）
    static func draftSnapshot() -> [String: Date] {
        let fm = FileManager.default
        var out: [String: Date] = [:]
        let dirs = (try? fm.contentsOfDirectory(at: AgentMemory.draftsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            var latest = Date.distantPast
            if let files = fm.enumerator(at: d, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for case let f as URL in files {
                    if let m = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m > latest { latest = m }
                }
            }
            out[d.lastPathComponent] = latest
        }
        return out
    }

    /// 草稿 SKILL.md 开头 frontmatter 里的 description（卡片上「采用以后…」那句的兜底）
    static func draftDescription(_ name: String) -> String {
        let text = (try? String(contentsOf: AgentMemory.draftsDir.appendingPathComponent(name).appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? ""
        for row in text.split(separator: "\n").prefix(20) where row.hasPrefix("description:") {
            return row.dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }
}

// MARK: - 「不用了」的撤销

extension MemoryDream {
    /// 汇报卡上「不用了」点错了、点了那一行的「撤销」（tapkite://undismiss/<id>，main.swift 认出来交到这里）：去掉这件的「不再提醒」，
    /// 下一轮整理照常列出来（列上过的时间留着，卡上照样写「昨天提过」）。对话记录已经不在了的返回 false（本来也不会再列）
    @discardableResult
    func undismiss(_ id: UUID) -> Bool {
        guard history().conversation(id) != nil else { return false }
        var st = state
        st.carry = DreamCarryRules.undismissing(st.carry ?? [:], id)
        state = st
        return true
    }
}
