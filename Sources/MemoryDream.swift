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
    /// 补跑完、你正用着电脑：把那份汇报先以圆点放在右上角（刚做完没看），不弹到手边（main.swift 设成 AgentConversations.presentBackgroundResult）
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

    // MARK: 整理状态（~/tapkite/.tapkite/dream-state.json：不在任何 git 仓库里，Agent 也写不到）

    struct State: Codable {
        /// 上一次正常结束（或者没东西可整理）的时间
        var lastRun: Date?
        /// 这个时间以后更新过的对话下次要整理
        var watermark: Date?
        /// 整理完了、等用户回来再打开的汇报（新的一份会取代还没看的旧的）
        var pendingReport: UUID?
        /// 没办完的事的记账（按对话 id）：列上过日报的、模型判断过的、用户点了「不用了」的
        var carry: [String: CarryMark]?
        /// 在「办完的」里列过的事项（id → 哪天列的）：一件事只在它办完的那一份日报里出现一次
        var doneMatters: [String: Date]?
        /// 这一天没做成的几次
        var attempts: DreamAttempts?
        /// 出过的最后一份周报（2026-W49）
        var lastWeekly: String?
        /// 哪天补跑过（错过钟点后回来就整理、不等空闲的那一次，开始了会话才算；每天最多一次）
        var catchUp: String?
        /// 待看的汇报是补跑出来、你正用着电脑时先放在右上角的：等你离开过一次再回来才弹
        var pendingAfterAway: Bool?
        /// 其它项目的会话看到了哪一刻（下一轮从这里看起；没做成的那一轮不挪）
        var externalSince: Date?
        /// 「找过你的」看到了哪一刻（下一轮从这里看起）：只有这一轮真查了才挪。以前这一步靠模型自己想起来、看哪几天也由它定，
        /// 中间一轮没做成，那一天半的消息就再没人看过
        var inboxSince: Date?
        /// 日报里问过「留不留」的候选（只出现过一次、放了很久的）：一条只问一次
        var askedCandidates: [String]?
        /// 日报里建议过的自动任务（最近 TaskIdeaMark.keep 条）：建议过的不再提，用户没建就是不要
        var suggestedTasks: [TaskIdeaMark]?
    }

    /// 建议过的一条自动任务
    struct TaskIdeaMark: Codable, Equatable {
        static let keep = 100
        var key: String
        var what: String
        var at: Date
    }

    /// 以前放在记忆目录里（.dream-state.json）：那里是 Agent 能写、能跑 git 的地方，整轮撤销、git 操作都可能把它带回旧的样子。
    /// 挪到 ~/tapkite/.tapkite/ 下面（权限只放行记忆、事项、日报、草稿、临时目录，Agent 写不到这里）；第一次读时搬过来
    static var stateURL: URL { AgentMemory.metadata(in: AgentMemory.root).appendingPathComponent("dream-state.json") }
    static var legacyStateURL: URL { AgentMemory.memoryDir.appendingPathComponent(".dream-state.json") }
    static let stateDecoder = JSONDecoder()
    static let stateEncoder = JSONEncoder()

    static func readState() -> State {
        if let d = try? Data(contentsOf: stateURL), let s = try? stateDecoder.decode(State.self, from: d) { return s }
        if let d = try? Data(contentsOf: legacyStateURL), let s = try? stateDecoder.decode(State.self, from: d) {
            writeState(s)
            return s
        }
        return State()
    }

    static func writeState(_ s: State) {
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? stateEncoder.encode(s) { try? d.write(to: stateURL, options: .atomic) }
    }

    private var state: State {
        get { Self.readState() }
        set { Self.writeState(newValue) }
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
            if let activity { Log.info("后台整理：其它项目：" + Self.projectLogLine(activity)) }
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
        var draft = Self.plan(all: history().conversations, state: st, matters: matters.list(), now: now, budget: budget,
                              reports: ReportStore.shared, external: external, inbox: inboxEnabled())
        // 收拾：写成流水账的记忆、太长的现状、该清的候选（只在这一轮本来就要开会话时做，不为它单开一轮）
        draft.tidy = Self.tidyTargets(budget: budget)
        draft.sweep = Self.candidateSweep(asked: st.askedCandidates ?? [], now: now, budget: budget)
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
            let agent = Self.pickAgent(preferred: preferred, failed: st.attempts?.day == today ? st.attempts?.agents ?? [] : [], usable: agentReady)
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
        s.attempts = Self.failed(s.attempts, why: why, preflight: preflight, now: now, agent: agent?.rawValue)
        state = s
    }

    /// 这一轮用哪个后端：首选的（设置里选的）支持自动执行、今天还没在它上面失败过，就用它；
    /// 不然换一个能用的（Claude Code / Codex 里登录着的那个）；都失败过、或者没有别的可换，还是首选的（不支持自动执行的照旧在开始前说明）。
    /// usable 只在要换的时候才问（会去读登录信息）
    static func pickAgent(preferred: RewriteAgent, failed: [String], candidates: [RewriteAgent] = [.claude, .codex],
                          usable: (RewriteAgent) -> Bool) -> RewriteAgent {
        let capable = preferred.unattendedMode != nil
        if capable, !failed.contains(preferred.rawValue) { return preferred }
        let others = candidates.filter { $0 != preferred && $0.unattendedMode != nil && usable($0) }
        if let fresh = others.first(where: { !failed.contains($0.rawValue) }) { return fresh }
        return capable ? preferred : (others.first ?? preferred)
    }

    private func recordBlock(_ reason: String, manual: Bool, preflight: Bool) {
        let last = state.attempts
        recordFailure(reason, preflight: preflight, now: clock())
        if manual || last?.lastError != reason || last?.day != state.attempts?.day {
            notify("后台整理：\(reason)")
        }
    }

    /// 记一次没做成（纯函数）：换了一天从头记；会话没正常结束的算一次，开始前检查没过的只记原因；排好下一次最早什么时候再试
    /// 这一轮不是设置里选的那个后端整理的：日报里说一句（你的对话交给了哪个服务，要让你知道）
    static func switchRemark(used: RewriteAgent, preferred: RewriteAgent?) -> String? {
        guard let preferred, preferred != used else { return nil }
        return "这一轮是 \(used.displayName) 整理的（\(preferred.displayName) " + (preferred.unattendedMode == nil ? "不支持自动执行" : "今天没做成") + "）"
    }

    static func failed(_ old: DreamAttempts?, why: String, preflight: Bool, now: Date, calendar: Calendar = .current, agent: String? = nil) -> DreamAttempts {
        let day = DreamSchedule.dayString(now, calendar)
        var a = old?.day == day ? old! : DreamAttempts(day: day)
        if !preflight { a.failures += 1 }
        if !preflight, let agent, a.agents?.contains(agent) != true { a.agents = (a.agents ?? []) + [agent] }
        a.lastError = why
        a.nextTry = now.addingTimeInterval(preflight ? DreamSchedule.retryAfterPreflight : DreamSchedule.retryAfterFailure)
        return a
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
        let plan: DreamPlan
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

        init(plan: DreamPlan, stamp: String, dir: URL, agent: RewriteAgent, access: RunAccess, scope: DreamScope, now: Date) {
            self.plan = plan; self.stamp = stamp; self.dir = dir; self.agent = agent; self.access = access; self.scope = scope
            watch = DreamWatch(started: now)
        }

        func discardExcerpt() {
            if plan.external?.isEmpty == false, scope.privateDirectory?.isValid == true {
                MemoryDream.discardAgentsFile(in: dir)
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

    /// 同一秒重试也不共用目录，避免混入上一轮的 agents.md 或 daily.json。
    static func makeRunDirectory(stamp: String) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tapkite-dream-\(stamp)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return dir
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

    private func startSession(_ plan: DreamPlan, agent: RewriteAgent, preferred: RewriteAgent, access: RunAccess, catchUp: Bool) {
        let manual = access.manual
        let all = history().conversations
        guard permitted(access) else { running = false; return }
        let stamp = Self.stampFormatter.string(from: plan.now)
        guard let dir = try? Self.makeRunDirectory(stamp: stamp),
              let privateDirectory = ACPPrivateDirectory(dir) else {
            running = false
            recordFailure("无法创建本轮临时目录", preflight: true, now: clock())
            if manual { notify("这次整理没开始，无法创建临时目录。") }
            return
        }
        let a = Active(plan: plan, stamp: stamp, dir: dir, agent: agent, access: access,
                       scope: Self.scope(privateDirectory: privateDirectory, offLimits: Self.projectOffLimits(AgentSessionsConfig.load(), skipped: plan.external?.skipped.map(\.root) ?? [],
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
                let prep = Self.prepare(plan, dir: dir, all: all)
                guard prep.agentsReady else {
                    self.finish(a, why: "无法写入其它项目摘录")
                    return
                }
                a.written = prep.written
                a.earlier = prep.earlier
                // 来源账本：这个会话写的记作后台整理；整理记录收尾时才建，到时再补上记录 id
                MemorySourceHooks.describe(s.id, MemorySourceOrigin(kind: .dream, backend: agent.displayName, session: s.id,
                                                                    excerpt: Self.title(now: plan.now)), true)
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
                            let gaps = Self.gaps(plan: a.plan, output: output, after: MatterStore.shared.snapshot(), budget: self.budget)
                            if !gaps.isEmpty {
                                a.nudges += 1
                                a.nudgeNotes.append("做完第 \(a.nudges) 遍还缺：" + gaps.joined(separator: "；") + "，追了一句让它接着做")
                                Log.info("后台整理：还没做完（\(gaps.joined(separator: "；"))），追一句让它接着做（第 \(a.nudges) 次）")
                                session.send(Self.nudge(gaps), images: [])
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
                let prompt = AgentMemory.located(Self.prompt(dir: dir.path, plan: plan, budget: self.budget))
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
        let handed = a.scope.isAllowed(outputFile.path) ? DreamOutput.parse(try? String(contentsOf: outputFile, encoding: .utf8)) : nil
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
                                  remarks: Self.switchRemark(used: a.agent, preferred: a.preferred).map { [$0] } ?? [], catchUp: a.catchUp) else {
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
        matters.commit("后台整理 \(stamp)：" + matterLine(MatterDelta.between(before, after)))
        var stats = DreamStats(digests: digests, earlier: earlier)
        var memoryFiles: [(status: String, path: String)] = []
        if !base.isEmpty, AgentMemory.git("cat-file", "-e", base).ok {
            let ns = AgentMemory.git("-c", "core.quotePath=false", "diff", "--name-status", "-M", base, "HEAD").out
            let m = memoryChanges(nameStatus: ns)
            stats.memories = m.memories
            stats.files = m.files
            let learning = AgentMemory.git("diff", "--unified=0", base, "HEAD", "--", "LEARNING.md").out
            stats.candidates = candidateChanges(learningDiff: learning)
            // 候选没有单独的文件：LEARNING.md 的差异按条拆开，每条记成 LEARNING.md#<名字>（日报里一条一行地讲）
            memoryFiles = self.memoryFiles(nameStatus: ns) + candidateFiles(learningDiff: learning)
        }
        let d = draftChanges(before: drafts, after: draftSnapshot())
        stats.drafts = d.new + d.updated
        let acts = DreamActions.summarize(uses, scope: scope)
        stats.looks = acts.looks
        stats.outward = acts.outward
        stats.blocked = acts.blocked
        stats.unevidenced = MemoryEvidence.missingCount(in: AgentMemory.memoryDir)
        var info: [String: String] = [:]
        for n in stats.drafts { info[n] = draftDescription(n) }
        let undo = undoCard(base: base, head: head, files: stats.files, newDrafts: d.new, counted: stats.memories != nil)
        return (stats, memoryFiles, info, undo, head)
    }

    /// 没开会话的那种：只按事项文件写一份「这几件现在什么情况」
    private func concludeWithoutAgent(_ plan: DreamPlan, access: RunAccess, catchUp: Bool) -> Bool {
        let m = MatterStore.shared.snapshot()
        return conclude(plan: plan, output: nil, before: m, after: m, stats: DreamStats(memories: 0), memoryFiles: [], drafts: [:], undo: nil,
                     session: nil, agent: nil, access: access, withoutAgent: true, catchUp: catchUp) != nil
    }

    /// 收尾（正常结束、或者不用开会话的）：算日报、落盘、存对话记录、记账（deliver），打开或等用户回来。
    /// 返回存下的对话记录 id、每条记忆依据的对话（给来源账本补记）
    private func conclude(plan: DreamPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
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
        let basis = Self.ledgerBasis(d.report.memory)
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
        var state: State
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
    static func deliver(plan: DreamPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                        memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                        agent: RewriteAgent?, state: State, history: History, store: ReportStore, budget: DreamBudget,
                        withoutAgent: Bool, now: Date, repairs: [String] = [], remarks: [String] = [],
                        beforeSave: () throws -> Bool) rethrows -> DreamDelivery {
        var st = state
        let name = store.nextDailyName(for: plan.now)
        // 上一份还没看：新的一份取代它成为「回来时打开的那一份」，旧的还在整理记录里；旧的里没处理的事，这一份照样按记录接着列
        let replaced = st.pendingReport.flatMap { id in store.list().first { $0.meta.conversation == id && $0.meta.kind == .daily } }
            .map { DreamReplaced(name: $0.meta.name, done: $0.meta.done.count) }
        let input = DreamConcludeInput(plan: plan, name: name, output: output, before: before, after: after, stats: stats,
                                       memoryFiles: memoryFiles, drafts: drafts, doneMatters: st.doneMatters ?? [:], replaced: replaced,
                                       exists: { history.conversation($0) != nil }, record: { history.conversation($0) },
                                       budget: budget, withoutAgent: withoutAgent, repairs: repairs, remarks: remarks)
        var result = conclude(input)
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
        var raw = prose(result.report) + "\n\n" + cards.map(DreamReportCards.block).joined(separator: "\n\n")
        if let undo { raw += "\n\n" + undo }
        let title = Self.title(now: plan.now) + (plan.weekly.map { " · 附周报 \($0.name)" } ?? "")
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
                 + (plan.weekly.map { "，周报 weekly/\($0.name).md" } ?? "") + "。" + runLine(result.report.stats))
        // 记账：判断、列过的、办完的事项、水位线
        st.lastRun = now
        st.attempts = nil
        if let w = plan.maxUpdated { st.watermark = w }
        st.carry = nextMarks(st.carry ?? [:], all: history.conversations, displayed: result.displayed, held: plan.held + result.held,
                             verdicts: result.verdicts, now: now)
        st.doneMatters = result.doneMatters
        if let e = plan.external { st.externalSince = e.until }
        // 找过你的：这一轮真查了才挪到这一轮开始的那一刻（没查成的下一轮从原来的地方接着看）
        if result.report.inboxScanned { st.inboxSince = plan.now }
        // 问过「留不留」的候选：一条只问一次（最多记 200 条）
        if !plan.sweep.stale.isEmpty { st.askedCandidates = Array(((st.askedCandidates ?? []) + plan.sweep.stale).suffix(200)) }
        // 建议过的自动任务：记下来，之后不再提（建没建都算提过）
        if !result.report.taskIdeas.isEmpty {
            let marks = result.report.taskIdeas.map { TaskIdeaMark(key: $0.key, what: $0.what, at: plan.now) }
            st.suggestedTasks = Array(((st.suggestedTasks ?? []) + marks).suffix(TaskIdeaMark.keep))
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
        st.carry = Self.dismissing(st.carry ?? [:], c, now: Date())
        state = st
        return true
    }

    /// 这一轮的对话记录标题（来源账本里也记这一句）
    static func title(now: Date = Date()) -> String { "日报 · \(DreamDates.short(now))（\(DreamDates.weekday(now))）" }

    // MARK: 摘录

    static let stampFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"; return f }()
    private static let timeFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    private static let shortFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()

    /// 一份对话的摘录：对话 id、还没收尾的事（TapKite 按记录算的）、场景、每一轮（回答带 tapkite 块原文：卡片上给了什么）、用户在卡片上做了什么
    static func digest(_ c: ConversationRecord) -> String {
        var out = "# 对话：\(line(c.title, 60))\n"
        out += "对话 id：\(c.id.uuidString)\n"
        // 从日报上「接着聊这件」开的：开场话里带着事项 id，写在最前面，Agent 不用猜归到哪件
        if let mid = chatMatter(c) { out += "接着聊的事项：\(mid)（用户在日报上点「接着聊这件」开的这份对话，进展记回这件、对话 id 加进它的「相关对话」）\n" }
        out += "时间：\(timeFormatter.string(from: c.started)) – \(timeFormatter.string(from: c.updated))　引擎：\(c.agent)　应用：\(c.app ?? "—")\n"
        out += "\n## 还没收尾的事（TapKite 按记录算的）\n" + factsText(facts(c))
        if let s = c.scene { out += "\n## 当时的场景\n" + clip(s, 1500) + "\n" }
        out += "\n## 对话\n"
        for t in c.turns {
            let body = t.role == .assistant ? (t.raw ?? t.text) : t.text
            out += "\n**\(t.role == .user ? "用户" : "助手")**（\(shortFormatter.string(from: t.date))）" + (t.tools.isEmpty ? "" : "（用过：\(t.tools.prefix(12).joined(separator: "、"))）") + "\n" + clip(body, 3000) + "\n"
            if let e = t.error { out += "（出错：\(e)）\n" }
        }
        if let cs = c.cardStates, !cs.isEmpty,
           let data = try? JSONEncoder().encode(cs), let json = String(data: data, encoding: .utf8) {
            out += "\n## 卡片上做过的事（键 = 第几轮/卡片 id；pickedOption 选了第几个、done 点过的按钮、ignored 忽略、dropped 撤回）\n" + clip(json, 2000) + "\n"
        }
        return out
    }

    private static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…（截断）" : s }

    /// 这份对话是从哪件事项的「接着聊这件」开的（看第一句里的标记，见 MatterChat）；不是的为 nil
    static func chatMatter(_ c: ConversationRecord) -> String? {
        c.turns.first { $0.role == .user }.flatMap { MatterChat.matterID(in: $0.text) }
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
            guard let id = chatMatter(c), now[id] != nil else { continue }
            if store.addConversation(id, c.id, line: String(shortFormatter.string(from: c.started).prefix(5)) + "「接着聊这件」") {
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

    /// 压成一行，超长截断。只用在三种地方：给模型看的材料和运行明细（排查用）、拿对话第一句当名字（全文就在那一件的「因为什么 / 你当时要的」里）、
    /// 链接上的名字（点了就是全文）。写进日报给人看的话不用它——用 whole（存全文）或 quote（引原话）
    static func line(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 压成一行、不截：写进日报的话（关键的话、今天的关键变化、做了什么、结果和收益……）都存全文，
    /// 长了由卡片和页面折起来、给「展开」，不在这里截成半句加一个点不开的省略号
    static func whole(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    }

    /// 「找过你的」一份日报最多列几条（等你动手的排前面，多的不列，运行明细里记一笔）
    static let inboxLimit = 20

    /// 引一段原话（你说的那句、助手最后的回答）最多引多少字：原话可能上千字（贴进来的文档），不整段搬进日报
    static let quoteLimit = 300

    /// 引一段原话：引得完的原样；引不完的引到 n 字，写明后面还有多少字（全文在那次对话里），不留一个点不开的「…」
    static func quote(_ s: String, _ n: Int = quoteLimit) -> String {
        let t = whole(s)
        return t.count > n ? String(t.prefix(n)) + "……（后面还有 \(t.count - n) 字）" : t
    }

    // MARK: 还没收尾的事（TapKite 按记录算，模型只判断、措辞）

    /// 一份对话里还没收尾的事。都从记录里来：卡片原文（每一轮的 tapkite 块）、卡片上做过的事（cardStates）、每一轮怎么结束的
    struct Facts: Equatable {
        /// 没拍的板：还摆着、等用户按的决策卡（没撤回、没定、没结束、没被更正卡顶掉，用户也没在对话里回应过）
        var undecided: [String] = []
        /// 没成功的交回：点了交回 Agent 的按钮，最后没办成
        var failed: [String] = []
        /// 怎么结束的：nil = 正常答完
        var ending: String?
        /// 助手最后一段以问句收尾，之后用户没再说话
        var askedLast = false
        /// 卡片上点了「稍后」「先不发」这类只记一笔的按钮
        var deferred: [String] = []
        /// 用户说过的、带「回头 / 明天 / 晚点」这类词的原话（按字面挑的）
        var promises: [String] = []

        var isClear: Bool { undecided.isEmpty && failed.isEmpty && ending == nil && !askedLast && deferred.isEmpty }
        /// TapKite 自己就能断定没收尾的：等拍板、没办成、断了、往后放了
        var isOpen: Bool { !undecided.isEmpty || !failed.isEmpty || ending != nil || !deferred.isEmpty }
        /// 只是字面上的线索：助手最后在问、用户说过「回头 / 明天」。常常只是客套，要模型看过、判断是要办的事才跨天带着
        var hasHints: Bool { askedLast || !promises.isEmpty }

        /// 轻重：没办成的最重（用户多半以为已经办了），其次做到一半断了、等拍板、自己往后放的；只有字面线索的最轻
        var weight: Int {
            if !failed.isEmpty { return 5 }
            if ending != nil { return 4 }
            if !undecided.isEmpty { return 3 }
            if !deferred.isEmpty { return 2 }
            return askedLast ? 1 : 0
        }

        /// 一行一件：记账时比对「有没有冒出记账时没有的事」
        var lines: [String] {
            undecided.map { "没拍的板：" + $0 } + failed.map { "没成功的交回：" + $0 } + (ending.map { ["结尾：" + $0] } ?? [])
                + (askedLast ? ["结尾：助手最后在问"] : []) + deferred.map { "往后放了：" + $0 } + promises.map { "原话：" + $0 }
        }

        /// 「为什么停了」：TapKite 按记录写的一句（模型没写、没有可靠的判断时用），对用户说「你」，
        /// 去掉给模型看的「（choice，id: meet）」这类记号
        var stopLine: String {
            func clean(_ s: String) -> String {
                s.replacing(#/（[a-z]+，id: [^）]*）/#, with: "").replacing(#/（id: [^）]*）/#, with: "").replacingOccurrences(of: "用户", with: "你")
            }
            if let x = failed.first {
                let c = clean(x)
                return c.contains("：Agent 回报没办成") ? c.replacingOccurrences(of: "：Agent 回报没办成", with: "交给助手办，没办成") : "你在卡片" + c
            }
            if let e = ending { return clean(e) }
            if let u = undecided.first { return "卡片" + clean(u) + "还等你拍板" }
            if let d = deferred.first { return (d.hasPrefix("「") ? "你在卡片" : "") + clean(d) }
            if askedLast { return "助手最后在问你，你还没回" }
            if let p = promises.last { return "你说过回头再办：" + p }
            return "按记录看还没收尾"
        }

        /// 点「接着办」时发给助手的那句话里「停在哪」：以你的口吻对助手说（「上一轮被我中途停掉了」），不是日报里对你说的那句
        var agentStopLine: String {
            func clean(_ s: String) -> String {
                s.replacing(#/（[a-z]+，id: [^）]*）/#, with: "").replacing(#/（id: [^）]*）/#, with: "")
            }
            if let x = failed.first {
                let c = clean(x)
                if let r = c.range(of: "：Agent 回报没办成") { return "卡片" + c[..<r.lowerBound] + "那件交给你办，没办成" + c[r.upperBound...] }
                return "我在卡片" + c
            }
            if let e = ending {
                if e.hasPrefix("用户中途停掉") { return "上一轮被我中途停掉了，没做完" }
                if e.hasPrefix("最后一轮出错：") { return "上一轮出错断了：" + e.dropFirst("最后一轮出错：".count) }
                if e.hasPrefix("最后一句没有回答") { return "我最后那句你还没回答就断了（应用退出或会话没了）" }
                return clean(e)
            }
            return "上次没做完"
        }
    }

    /// 要你接着办的一件点了以后该怎样（TapKite 按记录里的事实定，不靠模型）：
    /// - 有没拍的板、点了「稍后」还没定的 → 去拍板：助手自己接不下去，打开那份对话、那张卡在眼前
    /// - 交回没成功、做到一半断了（被停掉、出错、最后一句没回答）→ 接着办：助手自己能往下做，在后台接回那份对话、发一句接着做
    /// - 只有「你说过回头再说」「助手最后在问你」→ 接着聊：在等你发话，打开那份对话
    /// 两种都有时先要你拍板（不拍板它也接不下去）
    static func nextAction(_ f: Facts) -> DreamNextAction {
        if !f.undecided.isEmpty || !f.deferred.isEmpty { return .decide }
        if !f.failed.isEmpty || f.ending != nil { return .resume }
        return .chat
    }

    /// 日报里对你说的话 → 以你的口吻对助手说的话：日报里「你」是你、「助手」是它；发给助手时你是「我」、它是「你」
    static func toAgentVoice(_ s: String) -> String {
        s.replacingOccurrences(of: "你", with: "\u{1}").replacingOccurrences(of: "助手", with: "你").replacingOccurrences(of: "\u{1}", with: "我")
    }

    /// 点「接着办」时 TapKite 发给助手的那句话（显示在那份对话里，和你自己回去说「接着办」一样，不是隐藏消息）：
    /// 接着办哪件、停在哪（按记录现算的事实）、做到了哪一步、接下来做什么（日报里这件写的），最后让它先看一眼现在的样子再接着做。
    /// line：日报元信息里这件那一行（以前的日报没有进度 / 下一步，就少说两句）
    static func resumeMessage(title: String, facts: Facts, line: ReportTodoLine?) -> String {
        func one(_ s: String) -> String { DreamReportText.sentence(toAgentVoice(MemoryDream.whole(s))) }
        var out = ["接着办「\(MemoryDream.whole(title))」——我在日报上点了「接着办」。"]
        var stop = "上次停在：" + DreamReportText.sentence(facts.agentStopLine)
        if let p = line?.progress?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty { stop += "做到了：" + one(p) }
        out.append(stop)
        var next = (line?.next ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = next.firstMatch(of: #/^回到[^，。]*那份对话(接着说)?[，,]?\s*/#) { next = String(next[m.range.upperBound...]) }
        out.append("接下来：" + (next.isEmpty ? "从停下的地方接着做完。" : one(next)))
        out.append("先看一眼现在的样子（文件、网页可能已经变了）再接着做；跟上面说的对不上，先停下来告诉我。")
        return out.joined(separator: "\n")
    }

    static let deferralWords = ["回头", "明天", "晚点", "晚些", "待会", "等会", "一会儿", "稍后", "下次", "改天", "过两天",
                                "之后再", "以后再", "先放", "先不", "先别", "下周", "有空再", "later", "tomorrow"]

    static func facts(_ c: ConversationRecord) -> Facts {
        var f = Facts()
        var cards: [String: AICard] = [:], order: [String] = [], settled: Set<String> = []
        var reports: [String: (ok: Bool, line: String?)] = [:], reportOrder: [String] = []
        for t in c.turns where t.role == .assistant {
            for op in AICardProtocol.split(t.raw ?? t.text).ops {
                switch op {
                case .put(let card):
                    if cards[card.id] == nil { order.append(card.id) }
                    cards[card.id] = card
                    settled.remove(card.id)
                    if let old = card.replaces { settled.insert(old) }
                case .drop(let id, _), .close(let id, _), .resolve(let id, _, _):
                    settled.insert(id)
                case .status(let id, let ok, let line):
                    if reports[id] == nil { reportOrder.append(id) }
                    reports[id] = (ok, line)
                default: break
                }
            }
        }
        var states: [String: (round: Int, rec: AICardStateRecord)] = [:]
        for (key, rec) in c.cardStates ?? [:] {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]) else { continue }
            let id = String(parts[1])
            if let cur = states[id], cur.round >= i { continue }
            states[id] = (i, rec)
        }
        func name(_ id: String) -> String {
            let t = line(cards[id]?.title ?? "", 30)
            return (t.isEmpty ? "" : "「\(t)」") + "（" + (cards[id].map { $0.type.rawValue + "，" } ?? "") + "id: \(id)）"
        }
        func deferral(_ s: String) -> Bool { deferralWords.contains { s.localizedCaseInsensitiveContains($0) } }
        var failedIDs: Set<String> = []
        for id in order {
            guard let card = cards[id], !settled.contains(id) else { continue }
            let st = states[id]?.rec
            if let st, let why = st.failed, st.dropped == nil, st.stale != true, st.ended != true {
                let key = st.failedKey ?? ""
                if reports[AICardProtocol.statusTarget(cardId: id, key: key)]?.ok != true {
                    let button = card.action(for: key).map { "上点了「\(line($0.title, 16))」" } ?? ""
                    f.failed.append(name(id) + button + "，没办成：" + quote(why))
                    failedIDs.insert(id)
                }
                continue
            }
            let decisionKeys = Set(card.decisionKeys)
            let done = st?.done ?? []
            func deferKey(_ k: String) -> Bool { card.action(for: k).map { $0.kind == .local && deferral($0.title) } ?? false }
            func group(_ k: String) -> String { k.hasPrefix("r") ? String(k.split(separator: ":").first ?? "") : "card" }
            for k in done.sorted() where deferKey(k) {
                if done.contains(where: { $0 != k && group($0) == group(k) && decisionKeys.contains($0) && !deferKey($0) }) { continue }
                f.deferred.append(name(id) + "上点了「\(line(card.action(for: k)?.title ?? "", 16))」（只记了一笔，没办）")
            }
            guard card.isDecision else { continue }
            let reported = reports.keys.contains { AICardProtocol.splitStatusTarget($0).cardId == id }
            let handled = st.map { s in
                s.pickedOption != nil || !decisionKeys.isDisjoint(with: s.done ?? []) || s.usedAt != nil || s.ignored == true
                    || s.ended == true || s.dropped != nil || s.stale == true || s.removed == true || s.talked == true
            } ?? false
            if handled || reported { continue }
            if st?.deferred == true {
                f.deferred.append(name(id) + "：在一摞里点了「稍后」，之后没再拍板")
            } else {
                f.undecided.append(name(id))
            }
        }
        for target in reportOrder {
            guard let r = reports[target], !r.ok else { continue }
            let id = AICardProtocol.splitStatusTarget(target).cardId
            guard !failedIDs.contains(id), !settled.contains(id), states[id]?.rec.dropped == nil else { continue }
            failedIDs.insert(id)
            f.failed.append(name(id) + "：Agent 回报没办成" + (r.line.map { "：" + quote($0) } ?? ""))
        }
        if let last = c.turns.last {
            if last.role == .user {
                f.ending = "最后一句没有回答（做到一半断了：应用退出或会话没了）：「\(quote(last.text))」"
            } else if let e = last.error {
                f.ending = e == "已停止" ? "用户中途停掉了最后一轮（没做完）" : "最后一轮出错：" + quote(e)
            } else {
                let prose = AICardProtocol.split(last.raw ?? last.text).prose.trimmingCharacters(in: .whitespacesAndNewlines)
                f.askedLast = prose.hasSuffix("？") || prose.hasSuffix("?")
            }
        }
        for t in c.turns where t.role == .user && deferral(t.text) {
            if t.text.hasPrefix("在卡片") || t.text.hasPrefix("后台的「") || t.text.hasPrefix("后台任务有结果了") { continue }
            f.promises.append("\(shortFormatter.string(from: t.date))「\(line(t.text, 100))」")
        }
        f.promises = Array(f.promises.suffix(5))
        return f
    }

    static func factsText(_ f: Facts) -> String {
        var out = ""
        if f.isClear { out += "- 没有等用户拍板的卡、没有没办成的交回，正常结束。\n" }
        for s in f.undecided { out += "- 没拍的板：\(s)\n" }
        for s in f.failed { out += "- 没成功的交回：\(s)\n" }
        if let e = f.ending { out += "- 结尾：\(e)\n" }
        if f.askedLast { out += "- 结尾：助手最后一段在问用户，之后用户没再说话\n" }
        for s in f.deferred { out += "- 往后放了：\(s)\n" }
        if !f.promises.isEmpty {
            out += "- 用户说过的「回头 / 明天 / 晚点」（按字面挑的，是不是答应要办的事你判断）：\n"
            for p in f.promises { out += "  - \(p)\n" }
        }
        return out
    }

    /// 最近 7 天的对话一行一份（时间、第一句、id），含这次没给摘录的：技能草稿问「这周第 N 次」时按它数
    static func weekIndex(_ all: [ConversationRecord], now: Date) -> String {
        let since = now.addingTimeInterval(-7 * 86400)
        let week = all.filter { !skipApps.contains($0.app ?? "") && $0.started > since }.sorted { $0.started < $1.started }.suffix(300)
        var out = "# 最近 7 天的对话（\(week.count) 份，每份第一句）\n"
        for c in week { out += "- \(shortFormatter.string(from: c.started))「\(line(c.title, 60))」 id: \(c.id.uuidString)\n" }
        return out
    }

    // MARK: 跨天的记账（没办完的事一直提醒，直到办完、判断过、或用户说不用了）

    /// 回看多少天：14 天外的对话当时的文件、网页、对方多半已经变了，回到那份对话也接不上，再提就是噪音
    static let lookbackDays = 14

    /// 一份对话的记账（存在整理状态里，按对话 id）。at、facts 是记下时的样子：之后对话有了新的几轮，
    /// 或者又冒出了没成功的交回，就是有了新进展，这条作废，按新的重新算
    struct CarryMark: Codable, Equatable {
        /// 记下时对话的 updated
        var at: Date
        /// 记下时 TapKite 算的还没收尾的事（Facts.lines）
        var facts: [String]
        /// 第一次列上日报的时间；nil = 还没列上过
        var shown: Date?
        /// 用户点「不用了」的时间
        var dismissed: Date? = nil
        /// 模型判断过、TapKite 认了的时间（办完了 / 不用接着办 / 和点过「不用了」的是同一件）
        var resolved: Date? = nil
        /// done / not_todo / dismissed
        var verdict: String? = nil
        /// 依据（日报里写的那句）
        var evidence: String? = nil
        /// 上次列上日报时模型写的四样（和标题、事项）：这一轮模型没交回这件时照它写，不退回成对话标题和最后一句
        var brief: CarryBrief? = nil
    }

    /// 模型写过的一件没办完的事（列上日报那一刻的）
    struct CarryBrief: Codable, Equatable {
        var title: String
        var matter: String?
        var wanted: String
        var progress: String
        var stopped: String
        var resume: String
        /// 模型写下它的那一轮
        var at: Date
        /// 一句关键的话（以前记下的没有）
        var point: String? = nil
    }

    /// 清单里的一件
    struct CarryItem: Equatable {
        var conv: ConversationRecord
        var facts: Facts
        /// 第一次列上日报的时间（对话没有新进展的这一版）；nil = 新出现的
        var shown: Date?
        /// 上次模型写的那几样（对话之后有了新进展也留着：标题沿用，别的要重新看）
        var brief: CarryBrief? = nil
        /// brief 写下以后对话没动过：四样还作数
        var briefCurrent = false
        var isNew: Bool { shown == nil }
    }

    /// 这条记账还作数：对话之后没有新的几轮，也没冒出记账时没有的「没成功的交回」。
    /// 只看这两样：卡片状态里「等拍板 / 稍后」的分法会因为打开看了一眼而变（重新打开、收起、点开都会重记卡片状态），
    /// 那不是新进展——以前按全部事实比，点过「不用了」的打开看一眼又冒出来。对话记录的日期按秒存，差 1 秒以内算没动
    static func isCurrent(_ m: CarryMark, _ c: ConversationRecord, _ f: Facts) -> Bool {
        let fresh = f.lines.filter { $0.hasPrefix("没成功的交回") }
        return c.updated.timeIntervalSince(m.at) < 1 && Set(fresh).isSubset(of: Set(m.facts))
    }

    /// 这一轮要接上的没收尾的事，排好了先后（前几件给模型细看，其余按记录列出）：
    /// - 范围：回看范围里有过回答的对话（整理自己的、定时任务的不算）；点过「不用了」的、判断过的，之后没新进展就不算。
    /// - 事实（isOpen）成立的都带上；只有字面线索的（hasHints）：这一轮新更新的、或者之前列上过 / 收起来还没看过的才带上。
    /// - 先后：新出现的在前，同样新旧的按轻重、再按最近更新
    static func openItems(_ all: [ConversationRecord], marks: [String: CarryMark], since: Date, now: Date) -> [CarryItem] {
        let horizon = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        var out: [CarryItem] = []
        for c in all where c.updated > horizon && !skipApps.contains(c.app ?? "") && c.turns.contains(where: { $0.role == .assistant }) {
            let f = facts(c)
            guard f.isOpen || f.hasHints else { continue }
            let raw = marks[c.id.uuidString]
            let m = raw.flatMap { isCurrent($0, c, f) ? $0 : nil }
            if m?.dismissed != nil || m?.resolved != nil { continue }
            guard f.isOpen || c.updated > since || m != nil else { continue }
            out.append(CarryItem(conv: c, facts: f, shown: m?.shown, brief: raw?.brief, briefCurrent: m?.brief != nil))
        }
        return out.sorted { a, b in
            if a.isNew != b.isNew { return a.isNew }
            if a.facts.weight != b.facts.weight { return a.facts.weight > b.facts.weight }
            return a.conv.updated > b.conv.updated
        }
    }

    /// 模型的判断（TapKite 认了的）
    struct CarryVerdict: Equatable {
        var verdict: String
        var evidence: String
    }

    /// 一轮正常结束后的记账：
    /// - 点过「不用了」的、判断过的：对话还在、还在回看范围里、没有新进展就一直留着。
    /// - 这一轮认了判断的：记下判断和依据，之后不再带（只在这一份日报里出现一次）。
    /// - 列上日报的（displayed）：记下第一次列上的时间（带过来的沿用原来的）。
    /// - 收起来的（held：只有字面线索、排在后面没给模型看的）：记一笔，还没列上过，下一轮接着排。
    /// - 别的都去掉：对话没了、出了回看范围、有了新进展、已经收尾了
    static func nextMarks(_ marks: [String: CarryMark], all: [ConversationRecord], displayed: [CarryItem], held: [CarryItem],
                          verdicts: [UUID: CarryVerdict], now: Date) -> [String: CarryMark] {
        let horizon = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        var live: [String: ConversationRecord] = [:]
        for c in all { live[c.id.uuidString] = c }
        var out: [String: CarryMark] = [:]
        for (k, m) in marks where m.dismissed != nil || m.resolved != nil {
            if let c = live[k], c.updated > horizon, isCurrent(m, c, facts(c)) { out[k] = m }
        }
        for (id, v) in verdicts {
            let k = id.uuidString
            guard let c = live[k] else { continue }
            let old = marks[k].flatMap { isCurrent($0, c, facts(c)) ? $0 : nil }
            out[k] = CarryMark(at: c.updated, facts: facts(c).lines, shown: old?.shown, dismissed: old?.dismissed, resolved: now,
                               verdict: v.verdict, evidence: v.evidence)
        }
        for it in displayed {
            let k = it.conv.id.uuidString
            if out[k] == nil, live[k] != nil { out[k] = CarryMark(at: it.conv.updated, facts: it.facts.lines, shown: it.shown ?? now, brief: it.brief) }
        }
        for it in held {
            let k = it.conv.id.uuidString
            if out[k] == nil, live[k] != nil { out[k] = CarryMark(at: it.conv.updated, facts: it.facts.lines, shown: it.shown, brief: it.brief) }
        }
        return out
    }

    /// 点了「不用了」以后的记账：列上过的时间留着，记下这一刻对话的样子
    static func dismissing(_ marks: [String: CarryMark], _ c: ConversationRecord, now: Date) -> [String: CarryMark] {
        var out = marks
        let k = c.id.uuidString
        let f = facts(c)
        let shown = marks[k].flatMap { isCurrent($0, c, f) ? $0.shown : nil }
        out[k] = CarryMark(at: c.updated, facts: f.lines, shown: shown, dismissed: now)
        return out
    }

    /// 带过来的那件标什么（按日历天数算第一次列上是哪天）：「昨天提过」「12/1 起提过」
    static func carryLabel(shown: Date, now: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: shown), to: cal.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "今天提过"
        case 1: return "昨天提过"
        default: return DreamDates.short(shown) + " 起提过"
        }
    }

    // MARK: 这一轮做什么（纯函数）

    /// 用户点过「不用了」的一件（给模型认「换了个对话的同一件事」用，编号 D1、D2……）
    struct DismissedRef: Equatable {
        var key: String
        var conv: UUID
        var title: String
        var at: Date
    }

    struct DreamPlan {
        enum Mode: Equatable { case nothing, tapkiteOnly, agent }
        var mode: Mode
        var now: Date
        var since: Date
        /// 上次整理以来的新对话（给摘录、整理记忆和事项）
        var fresh: [ConversationRecord]
        /// 交给模型细看的没办完的事（编号 C1、C2……按先后）
        var reviewed: [CarryItem]
        /// 超过细看件数、事实成立的：日报里按记录列出（「这次没细看」）
        var overflow: [CarryItem]
        /// 超过细看件数、只有字面线索的：这次不列，下一轮接着排
        var held: [CarryItem]
        /// 到了该核实的事项（TapKite 挑的，最多 maxChecks 件）
        var due: [Matter]
        /// 整理前的全部事项
        var matters: [Matter]
        var dismissed: [DismissedRef]
        /// 这一轮要不要出周报（覆盖的那一周）
        var weekly: (name: String, start: Date, end: Date)?
        /// 新对话里最晚的更新时间（正常结束后挪水位线）
        var maxUpdated: Date?
        /// 其它项目这段时间的摘录（设置里关着为 nil；开着、没有活动是空的）
        var external: AgentActivity? = nil
        /// 「找过你的」从哪一刻看起（上次真查到的那一刻；最多回看 DreamBudget.inboxDays 天，第一次看 inboxFirstDays 天）；
        /// nil = 这一轮不查（设置里关了、不开会话的那种）
        var inboxSince: Date? = nil
        /// 该收短的记忆 / 现状（TapKite 按字数挑的，写进 tidy.md；空 = 这一轮没有）
        var tidy: [TidyTarget] = []
        /// 候选里该清的：已经采用成技能的（让模型去掉那一行）、只出现过一次放了很久的（日报里问一句）
        var sweep = CandidateSweep()
        /// 现在启用着的自动任务，一条一行（做什么 + 什么时候）：写进 ideas.md，已经有的不再建议
        var tasks: [String] = []
        /// 之前在日报里建议过的自动任务：写进 ideas.md，不再提
        var pastIdeas: [TaskIdeaMark] = []
        /// 摘录里标了「可以查证」的项目有几个（只读核实的预算按它另加）
        var verifiable: Int { external?.projects.filter(\.verify).count ?? 0 }

        func key(_ i: Int) -> String { "C\(i + 1)" }
        var keyed: [(key: String, item: CarryItem)] { reviewed.enumerated().map { (key($0.offset), $0.element) } }
    }

    static func plan(all: [ConversationRecord], state st: State, matters: [Matter], now: Date, budget: DreamBudget,
                     reports: ReportStore?, external: AgentActivity? = nil, inbox: Bool = true) -> DreamPlan {
        let since = st.watermark ?? now.addingTimeInterval(-7 * 86400)
        let fresh = Array(all.filter { c in
            c.updated > since && !skipApps.contains(c.app ?? "") && c.turns.contains { $0.role == .assistant }
        }.sorted { $0.updated < $1.updated }.suffix(60))
        let open = openItems(all, marks: st.carry ?? [:], since: since, now: now)
        let reviewed = Array(open.prefix(budget.reviewLimit))
        let rest = open.dropFirst(budget.reviewLimit)
        let today = DreamDates.day(now)
        let due = Array(MatterStore.due(matters, today: today).prefix(budget.maxChecks))
        // 用户点过「不用了」的（最近的 10 件）：模型认「换了个对话的同一件」
        let horizon = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        var refs: [DismissedRef] = []
        for (k, m) in st.carry ?? [:] {
            guard let at = m.dismissed ?? (m.verdict == "dismissed" ? m.resolved : nil), at > horizon,
                  let id = UUID(uuidString: k), let c = all.first(where: { $0.id == id }) else { continue }
            refs.append(DismissedRef(key: "", conv: id, title: line(c.title, 60), at: at))
        }
        refs = refs.sorted { $0.at > $1.at }.prefix(10).enumerated().map { var r = $0.element; r.key = "D\($0.offset + 1)"; return r }
        // 周报：这一周第一次整理成功时（一般是周一；周一没做成就是之后第一次做成的那天），上一周有东西（日报、事项进度）才出。
        // 这一周已经做成过一次、当时没出：不再补 —— 不然头一回用的人周一刚建好事项，周二会冒出一份上一周的周报（进度是从旧对话里补记的）
        var weekly: (name: String, start: Date, end: Date)?
        let thisWeek = DreamDates.weekStart(now)
        let prev = Calendar.current.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek.addingTimeInterval(-7 * 86400)
        let wname = DreamDates.isoWeek(prev)
        let ranThisWeek = (st.lastRun ?? .distantPast) >= thisWeek
        if st.lastWeekly != wname && !ranThisWeek {
            let from = DreamDates.day(prev), to = DreamDates.day(thisWeek)
            let hadDaily = !(reports?.metas(.daily, from: prev, to: thisWeek).isEmpty ?? true)
            let hadProgress = matters.contains { $0.progress.contains { $0.date >= from && $0.date < to } }
            if hadDaily || hadProgress { weekly = (wname, prev, thisWeek) }
        }
        let tracked = matters.contains { $0.status.isTracked }
        // 其它项目有活动：要模型写「做了什么、停在哪」，也开会话
        let outside = !(external?.isEmpty ?? true)
        let mode: DreamPlan.Mode = !fresh.isEmpty || !reviewed.isEmpty || !due.isEmpty || outside ? .agent
            : (tracked || weekly != nil ? .tapkiteOnly : .nothing)
        var plan = DreamPlan(mode: mode, now: now, since: since, fresh: fresh, reviewed: reviewed,
                             overflow: rest.filter { $0.facts.isOpen }, held: rest.filter { !$0.facts.isOpen }, due: due, matters: matters,
                             dismissed: refs, weekly: weekly, maxUpdated: fresh.map(\.updated).max(), external: external)
        // 设置里关了「看谁找过你」：nil（提示语里那一步写明不查，TapKite 也不追）
        plan.inboxSince = inbox ? max(st.inboxSince ?? now.addingTimeInterval(-budget.inboxFirstDays * 86400), now.addingTimeInterval(-budget.inboxDays * 86400)) : nil
        return plan
    }

    /// 其它项目的摘录在这一轮临时目录里的文件名
    static let agentsFile = "agents.md"

    /// 只清理本轮创建的摘录，保留其它材料；不递归删除目录。
    static func discardAgentsFile(in dir: URL) {
        let path = dir.appendingPathComponent(agentsFile).path
        if unlink(path) != 0 && errno != ENOENT { Log.info("后台整理：未能移除本轮其它项目摘录") }
    }

    /// 这一轮的材料写进临时目录：新对话的摘录 NN.md、要细看的没办完的事所在的更早的对话 earlier/NN.md、pending.md、due.md、week.md。
    /// 返回写出来的摘录数（运行说明里「读了几份」）
    static func prepare(_ plan: DreamPlan, dir: URL, all: [ConversationRecord]) -> (written: Int, earlier: Int, files: [UUID: String], agentsReady: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var written = 0, earlier = 0
        var files: [UUID: String] = [:]
        for (i, c) in plan.fresh.enumerated() {
            let name = String(format: "%02d.md", i + 1)
            if (try? digest(c).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)) != nil { written += 1 }
            files[c.id] = name
        }
        let old = plan.reviewed.filter { files[$0.conv.id] == nil }
        if !old.isEmpty { try? fm.createDirectory(at: dir.appendingPathComponent("earlier"), withIntermediateDirectories: true) }
        for (i, it) in old.enumerated() {
            let name = String(format: "earlier/%02d.md", i + 1)
            if (try? digest(it.conv).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)) != nil { earlier += 1 }
            files[it.conv.id] = name
        }
        try? pendingList(plan, files: files).write(to: dir.appendingPathComponent("pending.md"), atomically: true, encoding: .utf8)
        try? dueList(plan).write(to: dir.appendingPathComponent("due.md"), atomically: true, encoding: .utf8)
        try? weekIndex(all, now: plan.now).write(to: dir.appendingPathComponent("week.md"), atomically: true, encoding: .utf8)
        if let t = tidyList(plan) { try? t.write(to: dir.appendingPathComponent(tidyFile), atomically: true, encoding: .utf8) }
        try? ideasList(plan).write(to: dir.appendingPathComponent(ideasFile), atomically: true, encoding: .utf8)
        // 其它项目的摘录：TapKite 摘好放这里（整理那一轮不去读那些会话、不进那些目录）；没有活动不写这个文件
        var agentsReady = true
        if let e = plan.external, !e.isEmpty {
            agentsReady = fm.createFile(atPath: dir.appendingPathComponent(agentsFile).path, contents: Data(AgentScan.file(e).utf8),
                                        attributes: [.posixPermissions: 0o600])
        }
        return (written, earlier, files, agentsReady)
    }

    /// pending.md：要模型判断的没办完的事（编号、在哪份摘录、对话 id、当时要的、TapKite 按记录算的事实、已经归到哪件事项），
    /// 后面是用户点过「不用了」的几件（认「换了个对话的同一件」用）
    static func pendingList(_ plan: DreamPlan, files: [UUID: String]) -> String {
        var out = "# 没办完的事：要你逐件判断（\(plan.reviewed.count) 件，编号 C1…C\(max(plan.reviewed.count, 1))）\n"
        if plan.reviewed.isEmpty { out += "\n这次没有要判断的没办完的事：daily.json 的 items 写空数组。\n" }
        for (k, it) in plan.keyed {
            let c = it.conv
            out += "\n## \(k)「\(line(c.title, 60))」\n"
            out += "- 标记：" + (it.shown.map { carryLabel(shown: $0, now: plan.now) } ?? "新出现的") + "\n"
            // 上次日报里叫什么：事情没变就沿用，用户在两天的日报里认得出是同一件
            if let b = it.brief { out += "- 上次日报里的标题：\(b.title)" + (b.matter.map { "（事项 \($0)）" } ?? "") + "\n" }
            out += "- 摘录：\(files[c.id] ?? "—")\n"
            out += "- 对话 id：\(c.id.uuidString)\n"
            out += "- 开始 / 最后更新：\(timeFormatter.string(from: c.started)) / \(timeFormatter.string(from: c.updated))\n"
            if let m = plan.matters.first(where: { $0.conversations.contains(c.id) }) ?? chatMatter(c).flatMap({ id in plan.matters.first { $0.id == id } }) {
                out += "- 已经归到事项：\(m.id)（\(m.title)）\n"
            }
            out += "- 还没收尾的事（TapKite 按记录算的）：\n"
            out += factsText(it.facts).split(separator: "\n").map { "  " + $0 + "\n" }.joined()
            // 卡上是哪个按钮、点了会怎样（TapKite 按上面的事实定的）：resume 写「接下来做什么」要和它说得上
            let a = nextAction(it.facts)
            out += "- 卡上的按钮：「\(a.button)」——\(a.effect)\n"
        }
        if !plan.dismissed.isEmpty {
            out += "\n# 用户点过「不用了」的（换了个对话的同一件事，判断写 dismissed、same_as 写编号）\n"
            for d in plan.dismissed { out += "- \(d.key)「\(d.title)」（\(DreamDates.short(d.at)) 点的，对话 id \(d.conv.uuidString)）\n" }
        }
        return out
    }

    /// due.md：到了该核实的事项（TapKite 挑的：没办完、今天还没核实过的，见 MatterStore.due）——每件带上现在记的「到哪了、下一步、在等谁」，
    /// 核实就是拿它和现实对；末尾是四段没写全的事项（旧格式只有「背景」的、空着的、写成空话的），让 Agent 顺手补齐
    static func dueList(_ plan: DreamPlan) -> String {
        var out = "# 到了该核实的事项（\(plan.due.count) 件，TapKite 挑的：没办完、今天还没核实过的；每件都要在 daily.json 的 checks 里有一条）\n"
        if plan.due.isEmpty { out += "\n这次没有：只核实第 2 步碰过的事项。\n" }
        for m in plan.due {
            out += "\n## \(m.id)「\(m.title)」（\(m.status.label)）\n"
            if !m.stage.isEmpty { out += "- 现在记的：\(m.stage)\n" }
            if !m.next.isEmpty { out += "- 下一步记的：\(m.next)\n" }
            if let w = m.waitingOn, !w.isEmpty { out += "- 在等：\(w)\n" }
            out += "- 上次核实：\(m.lastCheck ?? "没核实过")" + (m.nextCheck.map { "；该看的日子：\($0)" } ?? "") + "\n"
            if m.sources.isEmpty { out += "- 去哪看：还没记（按这件事里提到的人、仓库、文档自己找，找到了补进「去哪看最新情况」）\n" }
            else { out += "- 去哪看：\n" + m.sources.map { "  - \($0)\n" }.joined() }
        }
        let gaps = MatterStore.incomplete(plan.matters)
        if !gaps.isEmpty {
            out += "\n# 四段没写全的事项（\(gaps.count) 件）：按事项文件和相关对话补齐（不用为这个去核实）\n"
            for m in gaps {
                var why: [String] = []
                if m.fromBackground { why.append("旧格式，只有「背景」（先当成「遇到的问题」）") }
                else if !m.missingStory.isEmpty { why.append("空着：" + m.missingStory.joined(separator: "、")) }
                let vague = m.storyLines.filter { MatterStory.isVague($0.text) }.map(\.label)
                if !vague.isEmpty { why.append("写成了空话：" + vague.joined(separator: "、")) }
                out += "- \(m.id)「\(m.title)」：" + why.joined(separator: "；") + "\n"
            }
        }
        return out
    }

    // MARK: 收拾：写成流水账的记忆、太长的现状、该清的候选
    //
    // 记忆只增不减会坏：项目档案连着几天被会话一条条往后加，包号、合并请求到哪了都写进去，同一件事留着三个说法。
    // 两头治：会话里此刻的进度有地方放（现状 now/<项目>.md，规则在 AgentMemory.rules）；夜里 TapKite 按字数挑出写长了的，
    // 让模型整份重写（进度挪去现状、被取代的只留最新、重复的合并），做完 TapKite 再数一遍字数——没动的追一句，
    // 收短了的在日报「记忆的改动」里写「收短」和从多少字到多少字（照旧能撤销）。候选：采用成技能的那一行去掉；
    // 只出现过一次、放了两周的在日报里问一句留不留（一条只问一次）。

    /// 该收短的一份
    struct TidyTarget: Equatable {
        /// 相对记忆目录：project-x.md / now/project-x.md
        var file: String
        /// 整理前多少字
        var chars: Int
        /// 要收到多少字以内
        var limit: Int
        var isNow: Bool { file.hasPrefix(MemoryDream.nowPrefix) }
    }

    /// 做完以后这一份怎么样了
    struct TidyResult: Equatable {
        enum State: Equatable {
            /// 收短了（到上限以内，或者至少短了 DreamBudget.tidyShrink）；文件删掉了也算
            case done
            /// 没收短，但说了为什么留着
            case kept(String)
            /// 没动、也没说
            case untouched
        }
        var target: TidyTarget
        /// 现在多少字（文件没了是 0）
        var chars: Int
        var state: State
    }

    struct CandidateSweep: Equatable {
        /// 已经采用成技能的：那一行该去掉了
        var adopted: [String] = []
        /// 只出现过一次、放了很久的
        var stale: [String] = []
    }

    static let tidyFile = "tidy.md"

    // MARK: 自动任务的建议

    static let ideasFile = "ideas.md"

    /// ideas.md：现在有哪些自动任务、之前建议过哪些（都不要再建议）
    static func ideasList(_ plan: DreamPlan) -> String {
        var out = "# 自动任务：已经有的、之前建议过的（都不要再建议）\n\n## 现在启用着的自动任务\n"
        out += plan.tasks.isEmpty ? "（一条都没有）\n" : plan.tasks.map { "- " + oneLine($0) + "\n" }.joined()
        out += "\n## 之前在日报里建议过的（建没建都算提过：没建就是用户不要，不要换个说法再提）\n"
        let past = plan.pastIdeas.suffix(30)
        out += past.isEmpty ? "（还没有建议过）\n" : past.map { "- \(DreamDates.short($0.at))：\(oneLine($0.what))（\($0.key)）\n" }.joined()
        return out
    }

    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 短名只留小写字母、数字和连字符（当卡片 id 用）；什么都不剩就按序号给一个
    static func ideaKey(_ raw: String, index: Int) -> String {
        let s = raw.lowercased().map { c -> Character in c.isASCII && (c.isLetter || c.isNumber) ? c : "-" }
        let k = String(s).split(separator: "-").joined(separator: "-")
        return k.isEmpty ? "idea-\(index + 1)" : String(k.prefix(40))
    }

    /// 模型交回的建议过一道：没写全的（做什么、什么时候、为什么缺一样）不要；之前建议过的（同一个短名，或者做什么一字不差）不要；
    /// 已经有一条一样的任务不要；同一轮重复的只留一条；最多 budget.taskIdeas 条。不要的每条在运行明细里记一行为什么
    static func taskIdeas(_ raw: [DreamTaskIdea], past: [TaskIdeaMark], existing: [String], budget: DreamBudget, notes: inout [String]) -> [DreamTaskIdea] {
        func norm(_ s: String) -> String { s.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased() }
        let pastKeys = Set(past.map(\.key)), pastWhat = Set(past.map { norm($0.what) })
        let have = existing.map(norm)
        var out: [DreamTaskIdea] = [], seen = Set<String>()
        for (i, r) in raw.enumerated() {
            var t = r
            t.what = oneLine(t.what); t.when = oneLine(t.when); t.why = oneLine(t.why); t.how = oneLine(t.how)
            t.key = ideaKey(t.key, index: i)
            let name = t.what.isEmpty ? t.key : "「\(t.what)」"
            if t.what.isEmpty || t.when.isEmpty || t.why.isEmpty { notes.append("建议的自动任务\(name)没写全（做什么、什么时候、为什么要齐），没放进日报"); continue }
            if pastKeys.contains(t.key) || pastWhat.contains(norm(t.what)) { notes.append("建议的自动任务\(name)之前提过，不再提"); continue }
            if have.contains(where: { $0.hasPrefix(norm(t.what)) }) { notes.append("建议的自动任务\(name)已经有一条一样的任务，不再提"); continue }
            guard seen.insert(t.key).inserted, seen.insert(norm(t.what)).inserted else { continue }
            if out.count >= budget.taskIdeas { notes.append("建议的自动任务一晚最多 \(budget.taskIdeas) 条，\(name)这次没放进日报（没记成提过，之后还可以提）"); continue }
            out.append(t)
        }
        if !out.isEmpty { notes.append("建议了 \(out.count) 条自动任务：" + out.map(\.what).joined(separator: "；")) }
        return out
    }
    static let tidyVerb = "收短"
    /// 现状文件相对记忆目录的前缀
    static let nowPrefix = AgentMemory.nowFolder + "/"

    /// 记忆目录里写长了的：记忆文件超过 AgentMemory.fileLimit 字、现状超过 nowLimit 字；超得最多的排前面，一晚最多 tidyFiles 份
    static func tidyTargets(dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [TidyTarget] {
        guard let folder = MemoryFolder(dir) else { return [] }
        var out: [TidyTarget] = []
        func scan(_ f: MemoryFolder, prefix: String, limit: Int) {
            for name in f.names where MemoryFolder.memoryName(name) {
                guard let text = (try? f.text(name)) ?? nil, text.count > limit else { continue }
                out.append(TidyTarget(file: prefix + name, chars: text.count, limit: limit))
            }
        }
        scan(folder, prefix: "", limit: AgentMemory.fileLimit)
        if let now = folder.child(AgentMemory.nowFolder) { scan(now, prefix: nowPrefix, limit: AgentMemory.nowLimit) }
        out.sort { a, b in
            let x = Double(a.chars) / Double(a.limit), y = Double(b.chars) / Double(b.limit)
            return x != y ? x > y : a.file < b.file
        }
        return Array(out.prefix(max(0, budget.tidyFiles)))
    }

    /// 候选里该清的。asked：日报里已经问过的（不再问）
    static func candidateSweep(dir: URL = AgentMemory.memoryDir, asked: [String], now: Date, budget: DreamBudget) -> CandidateSweep {
        guard let folder = MemoryFolder(dir) else { return CandidateSweep() }
        var out = CandidateSweep()
        let cutoff = DreamDates.day(now.addingTimeInterval(-Double(budget.staleCandidateDays) * 86400))
        for line in MemoryInventory.lines(folder, "LEARNING.md") {
            let p = MemoryInventory.parseLearning(line)
            guard !p.name.isEmpty else { continue }
            if p.summary.contains("已采用为技能") || p.summary.contains("已采用成技能") { out.adopted.append(p.name); continue }
            guard p.summary.contains("出现 1 次") || p.summary.contains("出现1次"), !asked.contains(p.name) else { continue }
            // 证据文件名开头的日期：最近一次出现是哪天
            let days = p.summary.matches(of: #/cases\/(\d{4}-\d{2}-\d{2})/#).map { String($0.1) }
            if let last = days.max(), last < cutoff { out.stale.append(p.name) }
        }
        return out
    }

    /// tidy.md：该收短的每一份（现在多少字、要收到多少字以内）和该去掉的候选行；都没有就不写这个文件
    static func tidyList(_ plan: DreamPlan) -> String? {
        guard !plan.tidy.isEmpty || !plan.sweep.adopted.isEmpty else { return nil }
        var out = "# 该收拾的（TapKite 挑的）\n"
        if !plan.tidy.isEmpty {
            out += "\n## 写长了的（照第 1 步「收拾」整份重写）\n"
            for t in plan.tidy {
                out += "- ~/tapkite/memory/\(t.file)：现在 \(t.chars) 字，收到 \(t.limit) 字以内" + (t.isNow ? "（现状：只留此刻算数的）" : "") + "\n"
            }
        }
        if !plan.sweep.adopted.isEmpty {
            out += "\n## 已经采用成技能的候选（从 LEARNING.md 里去掉这几行，证据文件留着）\n"
            for n in plan.sweep.adopted { out += "- \(n)\n" }
        }
        return AgentMemory.located(out)
    }

    /// 做完以后数一遍：每一份现在多少字、算不算收短了
    static func tidyOutcome(_ targets: [TidyTarget], kept: [String: String], dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [TidyResult] {
        guard !targets.isEmpty else { return [] }
        let folder = MemoryFolder(dir)
        return targets.map { t in
            let name = (t.file as NSString).lastPathComponent
            let home = t.isNow ? folder?.child(AgentMemory.nowFolder) : folder
            let chars = (((try? home?.text(name)) ?? nil) ?? "").count
            if chars <= t.limit || Double(chars) <= Double(t.chars) * (1 - budget.tidyShrink) { return TidyResult(target: t, chars: chars, state: .done) }
            let why = kept[t.file] ?? kept[name] ?? kept[(name as NSString).deletingPathExtension]
            if let why, !why.trimmingCharacters(in: .whitespaces).isEmpty { return TidyResult(target: t, chars: chars, state: .kept(whole(why))) }
            return TidyResult(target: t, chars: chars, state: .untouched)
        }
    }

    /// 运行明细里的几行：每一份收得怎么样、现状改了哪几份、候选
    static func tidyNotes(_ results: [TidyResult], sweep: CandidateSweep, nowFiles: [String]) -> [String] {
        var out: [String] = []
        for r in results {
            switch r.state {
            case .done: out.append("收拾：\(r.target.file) 从 \(r.target.chars) 字收到 \(r.chars) 字")
            case .kept(let why): out.append("收拾：\(r.target.file) 还是 \(r.chars) 字（上限 \(r.target.limit)），留着的原因：\(why)")
            case .untouched: out.append("收拾：\(r.target.file) 还是 \(r.chars) 字（上限 \(r.target.limit)），这一轮没收短，下一轮接着挑")
            }
        }
        if !nowFiles.isEmpty { out.append("现状这一轮动了 \(nowFiles.count) 份：" + nowFiles.sorted().prefix(6).joined(separator: "、")) }
        if !sweep.adopted.isEmpty { out.append("候选里已经采用成技能的 \(sweep.adopted.count) 条让它去掉：" + sweep.adopted.joined(separator: "、")) }
        if !sweep.stale.isEmpty { out.append("候选里只出现过一次、放了很久的 \(sweep.stale.count) 条，在日报里问了留不留：" + sweep.stale.joined(separator: "、")) }
        return out
    }

    /// 日报「这一轮整理」里的一两行：收短了几份（没收下来的点名）、有几条候选等你定
    static func tidyBrief(_ results: [TidyResult], sweep: CandidateSweep) -> [String] {
        var out: [String] = []
        let done = results.filter { $0.state == .done && !$0.target.isNow }.count
        let left = results.filter { $0.state == .untouched && !$0.target.isNow }
        var a: [String] = []
        if done > 0 { a.append("把 \(done) 条写得太长的记忆收短了（进度挪去现状，过时和重复的删了；在「记忆的改动」里能撤销）") }
        if !left.isEmpty { a.append("还有 \(left.count) 条太长、这次没收下来：" + left.map { "\($0.target.file)（\($0.chars) 字）" }.joined(separator: "、")) }
        if !a.isEmpty { out.append(a.joined(separator: "；")) }
        if !sweep.stale.isEmpty {
            out.append("候选里有 \(sweep.stale.count) 条只出现过一次、放了很久没再遇到：" + sweep.stale.prefix(5).map { "「\($0)」" }.joined(separator: "、")
                       + (sweep.stale.count > 5 ? " 等" : "") + "。留不留在「记忆」页的候选里定（升进记忆或删掉），这里只问这一次")
        }
        return out
    }

    // MARK: 做完了没有（TapKite 数，不听它说「写好了」）

    /// 这一轮还缺什么（给模型看的话，一条一句；空 = 齐了）：日报交了没有、pending.md 的每件判断了没有、due.md 的每件核实了没有
    /// （checks 里有一条、或者事项里今天记了核实、或者办完了）、看没看谁找过你、其它项目写了没有。日报读不懂时只说这一条
    static func gaps(plan: DreamPlan, output: String?, after: [String: Matter], memoryDir: URL = AgentMemory.memoryDir,
                     budget: DreamBudget = DreamBudget()) -> [String] {
        let out = DreamOutput.parse(output)
        guard out.delivered else { return [out.problems.first ?? "daily.json 还没写"] }
        var gaps: [String] = []
        // 该收短的：没动、也没说为什么留着的，点名
        let long = tidyOutcome(plan.tidy, kept: out.tidyKept, dir: memoryDir, budget: budget).filter { $0.state == .untouched }
        if !long.isEmpty {
            gaps.append("\(tidyFile) 里还有没收短的：" + long.map { "\($0.target.file)（现在 \($0.chars) 字，要 \($0.target.limit) 字以内）" }.joined(separator: "、")
                        + "（照第 1 步「收拾」重写；确实都是稳定的引用、压不下来，在 daily.json 的 tidy 里写 kept 和原因）")
        }
        let missing = plan.keyed.map(\.key).filter { out.items[$0] == nil }
        if !missing.isEmpty { gaps.append("pending.md 里 \(missing.joined(separator: "、")) 还没判断（items）") }
        let unchecked = uncheckedDue(plan: plan, checks: out.checks.map(\.matter), after: after)
        if !unchecked.isEmpty {
            gaps.append("due.md 里还有 \(unchecked.count) 件没核实：" + unchecked.map { "\($0.id)" }.joined(separator: "、") + "（去看了写进 checks，有变化再写进事项进度；查不到也在 checks 里写原因）")
        }
        if plan.inboxSince != nil, out.inbox == nil { gaps.append("还没看谁找过你（第 4 步，写 inbox；查不了就写 scanned: false 和原因）") }
        if let e = plan.external, !e.isEmpty, out.projects.isEmpty { gaps.append("\(agentsFile) 里的项目还没写（projects）") }
        return gaps
    }

    /// due.md 里这一轮没核实到的：checks 里没有它、事项里今天没记核实、也没办完
    static func uncheckedDue(plan: DreamPlan, checks: [String], after: [String: Matter]) -> [Matter] {
        let today = DreamDates.day(plan.now)
        let named = Set(checks.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 })
        return plan.due.filter { m in
            if named.contains(m.id) { return false }
            guard let now = after[m.id] else { return false }      // 文件没了（合并进别的事项了）：不追
            return now.status != .done && now.lastCheck != today
        }
    }

    /// 追的那一句
    static func nudge(_ gaps: [String]) -> String {
        "还没做完，接着做（读过的不用重读）：\n" + gaps.map { "- \($0)\n" }.joined()
            + "补完把 daily.json 里对应的部分写上（已经写好的留着），最后只回一句「写好了」。"
    }

    // MARK: 提示语

    static func prompt(dir: String, plan: DreamPlan, budget: DreamBudget) -> String {
        let now = plan.now
        let today = DreamDates.day(now)
        let n = plan.fresh.count
        let material = n > 0
            ? "- 01.md、02.md……：上次整理以来的 \(n) 份对话，一份一个文件（对话 id、当时的场景、每一轮的回答和卡片原文、用户在卡片上做了什么；开头一段「还没收尾的事」是 TapKite 按记录算的事实，以它为准）。"
            : "- 上次整理以来没有新对话：第 1 步跳过，第 2 步只处理核实到的进展和找过用户的事。"
        // 其它项目的进展：这一轮有外面的活动才提（关着、没有活动时提示语里没有这一节）
        let outside = !(plan.external?.isEmpty ?? true)
        let agentsLine = outside ? "\n- \(agentsFile)：用户用其它 Agent 在别的项目里做的事（TapKite 摘的，只有用户的话和 Agent 最后的回复），用来写 projects；不读原始会话，不据此记记忆。里面等用户拍板、要跟几天的事可以记进事项（见第 2 步）。" : ""
        // 可以查证的项目：并进第 3 步的只读核实（同一套规矩，预算另加）
        let verifyLine = plan.verifiable > 0 ? "\n- \(agentsFile) 里「可以查证」的项目：到它写的目录看交付到哪（提交、合并请求、发版），另给 \(plan.verifiable * budget.stepsPerProject) 步，查不到凭摘录。" : ""
        let gitMore = plan.verifiable > 0 ? "、branch、worktree list，gh、glab 只用 view、list" : ""
        let projectsField = outside ? "\n  \"projects\": [{\"key\": \"P1\", \"did\": \"做了什么\", \"stopped\": \"停在哪\", \"delivery\": \"交付到哪\", \"asks\": [\"等用户定的事，一件一句\"], \"matter\": \"明显属于某件事项才写\"}]," : ""
        let projectsRule = outside ? "\nprojects 照 \(agentsFile) 一个项目一条：did、stopped 各一两句人话，不抄路径、命令；delivery 有依据才写一句（还在改 / 提交了 / 提了合并请求 / 合了 / 发版了，几个 worktree、分支并行的各到哪），不许猜。asks 是 Agent 最后把决定交回给用户、摘录里没见用户回的事（何时合并、要不要发版、选哪个方案、要他手动做的一步），一件一句、\(DreamReportLayout.askLength) 字以内；定了的不写，没有写空数组。" : ""
        let mattersFromOutside = outside ? "\(agentsFile) 里明显要跟几天的（等用户拍板、等合并 / 发版、等别人）、" : ""
        // 找过用户的人：设置里关了就写明这一步不查（步骤的编号不变）
        let inboxStep: String
        if let since = plan.inboxSince {
            inboxStep = """
            用你有的能读工作消息的技能或命令行（聊天、邮件；记忆里记着用哪个、怎么查的照记忆），只读地查 \(DreamDates.stamp(since)) 到现在（这个起点是 TapKite 按上次查到的时间给的，不要自己缩短）：
            - 点名找用户的（@ 他、提到他的名字）；私聊里对方最后说了话、他还没回的；和在跟的事项有关的人发的要紧消息。他自己发的、闲聊、机器人播报不算。
            - 每条判断要不要他动手：need 写等他做什么（「回他周五能不能交初稿」「周三前把表填好发回去」），对方给了期限的写 due；只是知会的 need 不写；他已经回过、办过的不列。
            - 有期限的、不是回一句就完的：照第 2 步记成事项（或归到已有的），matter 写事项文件名。
            - 查了就写 scanned: true（没人找也写，items 空着）。没有能读消息的工具、没登录、查不了：scanned: false，note 写原因，不要编。
            """
        } else {
            inboxStep = "用户在设置里关了这一步：不要去查谁找过他，daily.json 的 inbox 写 {\"scanned\": false, \"note\": \"设置里关了\"}。"
        }
        // 收拾：有写长了的记忆 / 现状、该去掉的候选行才多出这几处（没有时提示语里一个字不提）
        let tidying = tidyList(plan) != nil
        let tidyLine = tidying ? "\n- \(tidyFile)：该收拾的（TapKite 按字数挑的）：写长了的记忆和现状 \(plan.tidy.count) 份" + (plan.sweep.adopted.isEmpty ? "" : "、该去掉的候选 \(plan.sweep.adopted.count) 行") + "；没有新对话也要做。" : ""
        let tidyStep = plan.tidy.isEmpty ? "" : """

        - 收拾（\(tidyFile) 里的每一份）：整份重写。只留几周都不会变的（路径、仓库、文档和群的链接、谁负责、定下的规矩和原因、用户确认过的口径）；当前进度（版本、包号、合并请求、日期）挪进 ~/tapkite/memory/now/<同名>.md 对应段落。删去过期进度。同一件事只留最新那句。同一个链接只留一处；删去弃用方案和历史参考。「上次确认」放在最后。收到 \(tidyFile) 写的字数以内，同步缩短索引，无需证据。daily.json 的 memory 里照样一条，change 写「\(tidyVerb)」，what 写挪走了什么、删了什么（字数不用写，TapKite 数了会补上；这一份还改了别的，也写在这同一条里）。流水账里夹着以后还用得上的做法（构建要带的参数、容易认错的地址、踩过的坑）：把那半句拆出来留下——删掉的每一句，要么已经过去，要么被后来的取代，要么写明了去哪能查到。有一份确实都是稳定的引用、压不下来：不要硬删，在 daily.json 的 tidy 里写为什么留着。TapKite 会数字数，没动的会让你接着做。
        """
        let adoptedStep = plan.sweep.adopted.isEmpty ? "" : "\n- \(tidyFile) 末尾列的候选已经采用成技能：从 LEARNING.md 里去掉那几行（这几行不用在 daily.json 的 memory 里交代）。"
        let tidyField = plan.tidy.isEmpty ? "" : "\n  \"tidy\": [{\"file\": \"\(tidyFile) 里没收短的那一份\", \"kept\": \"为什么留着\"}],"
        return """
        【后台整理】这是 TapKite 在用户空闲时自动发起的一轮。用户不在电脑前，不会回答问题：自己判断、做完，不要提问，也不要中途停下来汇报。现在是 \(today)（\(DreamDates.weekday(now))）\(DreamDates.stamp(now).suffix(5))。

        用户早上看日报，是要知道三件事：哪些事要他动手、在跟的事现在真的到哪了、昨天做了什么。日报说「还在等某人」而对方其实早回了，或者把随口打个招呼列成「要你接着办」，比不出日报还糟——每个判断都要看过才写，时间是够的（整轮 \(Int(budget.totalMinutes)) 分钟），不要赶着交。

        这一轮的材料在 \(dir)/：
        \(material)
        - pending.md：要你逐件判断的没办完的事，\(plan.reviewed.count) 件，编号 C1、C2……；末尾是用户点过「不用了」的几件（编号 D1……）。earlier/ 下是这几件所在的更早的对话（之前整理过）：只用来判断这几件，不要从里面记记忆、记事项进度。
        - due.md：到了该核实的事项，\(plan.due.count) 件（TapKite 挑的）；末尾是四段没写全的事项，顺手补齐。
        - week.md：最近 7 天全部对话的第一句，数「这周第几次」用。
        - \(ideasFile)：现在已经有的自动任务、之前在日报里建议过的自动任务（第 5 步后面「自动任务的建议」用）。\(agentsLine)\(tidyLine)

        规矩（说死的）：
        - 只写这几处：~/tapkite/memory/（记忆）、~/tapkite/matters/（事项）、~/tapkite/skills/_drafts/（技能草稿）、\(dir)/（这一轮的临时目录）。用写文件工具还是 shell 都一样，别处一个字都不要写。
        - 不要提交 git：TapKite 在你做完后统一提交。
        - 不要发消息、发邮件，不要推送、提交或改动别的仓库，不要打开、操作别的应用，不要登录，不要触发任何流程（构建、部署、发布、跑任务、装东西）。
        - 可以只读地看：读文件、git log / status / show / diff、打开网页看内容、用你有的技能和命令行查消息、文档、需求单（只用查询、搜索、读取的命令）。超出范围的动作 TapKite 会拦下，并写进日报。

        第 1 步 记忆（格式照系统提示里的【记忆】）
        先读 MEMORY.md、LEARNING.md 和相关的记忆文件，再逐份读对话，找这几种信号：纠正（区分只管这一次的、个人偏好、以后同类事都该这样的）；明确的规则（「以后…」「记住…」）；重复的摩擦（想清楚用户期望一直成立的是什么，不要把一次报错当结论）；认可（点了主按钮、选了方案、没再改；没回应、忽略、撤回的不算）；重复的流程；用户是谁、外部资源在哪；提到的项目和源头。
        - 明确要求的、明确纠正的、第二次出现的：写进或更新 MEMORY 和对应文件；从 LEARNING 升上来的保留原名，删掉 LEARNING 里那一行。只出现一次、靠推断的：进 LEARNING.md，注明出现次数和证据。
        - 每一处改动在 ~/tapkite/memory/cases/ 下写一份证据（对话 id、用户原话、为什么这样记）。
        - 有源头的只记引用（项目档案、文档、需求单）；提到的项目没有档案的建一条，已有的核对路径还在不在（本地路径用 ls 看）。源头和用户最新说法不一致的按用户说的记、标注「源头未更新」。
        - 在变的进度不写进记忆（那是第 2 步事项的事）；一次性的请求、没结论的现象、猜测都不记；重复的合并，过时的删掉。
        - 用户纠正了做法、换个项目也成立的：单独记成一条 feedback，不要只写进那个项目的档案。
        - 现状（~/tapkite/memory/now/<和项目档案同名>.md，格式照【记忆】）是会话白天写的此刻快照，这一步也看一遍：「这几天定下、还没进档案的」里已经稳定的升进项目档案、从现状里删掉；已经过去的行删掉；项目办完了、停了的，这份现状删掉。对话里有进度而现状没跟上的，照对话把它改对（没有这份、项目还在连着做的就建）。它不进索引、不写证据、不算 memory 里的一条。\(tidyStep)\(adoptedStep)
        - 技能草稿：同一类流程出现 2 次以上、做成了、用户认可的，打包成 ~/tapkite/skills/_drafts/<英文短名>/SKILL.md（开头 frontmatter：name、description 写清什么时候用；正文写步骤），能写成脚本的写成同目录下的脚本（只读的优先，涉及发送、删除的步骤保留确认，不写密钥）。已有同名的就改它。

        第 2 步 事项（~/tapkite/matters/）
        事项 = 用户在推进的一件具体的事：一个项目里的一段工作、一件要交付的东西、一件在等别人的事、别人找他要办的一件事。记忆记稳定的事实和偏好，事项记在变的进度；项目档案（记忆里的 project-*.md）是事项的上级，事项里写 project: 文件名 引用它，不重复它的内容。
        先读 ~/tapkite/matters/INDEX.md 和相关的事项文件，再逐份对话；项目有现状（~/tapkite/memory/now/）的，进度以它和对话为准：
        - 属于已有事项的（分在几份对话里的归到同一件；摘录写着「接着聊的事项」的就是那件）：「进度」末尾加一条，更新 stage、next、waiting_on、updated，对话 id 加进「相关对话」。
        - 新的、会持续几天或要交付东西的事：新建一件，文件名用英文短名（小写字母、数字、连字符），如 blog-theme.md。一次问完就结束的不建。
        - 不只从对话里来：\(mattersFromOutside)第 4 步里有人找用户要办的事（有期限的、不是回一句就完的），也归到已有事项或新建一件，「去哪看最新情况」记下在哪看到的（哪个群、哪个仓库、哪份文档）。只是知会、回一句就完的不建。
        - 一件事项只讲一件事：同一个人前后说的两件事（这周的周会汇报、下个月的年度总结）不要并成一件，拿不准是不是同一件就回去看原话。
        - 办完了：status 写 done、done 写日期，进度写一条怎么办完的。在等别人的：status 写 waiting，waiting_on 写清等谁、等什么，知道哪天再看的写 next_check。
        - 四段是这件事的讲法，碰过的每件都要写准、写新：每段一两句、40 字左右，写具体的事、数字和收益，不写「推进中」「持续优化」这类空话；还没结果写「还没有结果，卡在…」，不编收益。换了办法、出了结果就改写那一段。例：遇到的问题「博客首页打开要 8 秒，读者等不及」；想做到什么样「首页 2 秒内打开」；怎么做「查出图片没压缩，压缩后按需加载」；结果和收益「首页 1.5 秒打开，流量省一半」。只有「背景」的旧文件改成四段。
        - 进度是流水：一条一行，日期写事情发生的那天，写清谁做了什么、结果如何，以前的不改不删。「去哪看最新情况」只记引用，括号里写怎么看。
        格式（TapKite 要读，照写，段落标题不要改）：
        \(MatterFile.format)

        第 3 步 只读地核实进度
        due.md 里的每一件、加上第 2 步碰过的事项，都去看现在真的到哪了。事项里写的「现在 / 下一步 / 在等谁」是上一次记的，可能已经过时：核实就是拿它和现实对。
        - 先看事项「去哪看最新情况」记下的地方：仓库看 git log / git status、文件看在不在 / 改到哪、文档和页面打开看写着什么。没记的，按事项里提到的人、仓库、文档自己找，找到了补进「去哪看最新情况」。
        - 再看人这一侧：事项在等谁回话、等谁交东西，或者是别人在推进的，用你有的能读工作消息的技能或命令行（聊天、邮件、需求单；记忆里记着用哪个、怎么查的照记忆）只读地查——那个人在私聊里回了没有、相关的群这几天说了什么。不要只看事项里记的那一个群：按人名和这件事的关键词跨会话搜一遍，别的群、私聊里常有这件事的新情况。事项里写着「发没发、对方怎么回不知道」的，这一步就是去弄清楚。没有这样的工具就只看得到的地方，照实写。
        - 看到的和事项写的不一样（对方已经回了、东西已经交了、期限变了、当时问的其实是另一件事）：改 stage、next、waiting_on 和对应的那一段；办完了就记办完；不再是在等别人就改 status。
        - 预算：一晚最多核实 \(budget.maxChecks) 件，每件最多 \(budget.stepsPerCheck) 步（一条命令、读一个文件、打开一个网页各算一步），总共不超过 \(Int(budget.checkMinutes)) 分钟；先 due.md 里排在前面的。用完就停，超出的 TapKite 会拦下。
        - 严格只读：git 只用 log、status、show、diff\(gitMore)，不要 fetch、pull、checkout；网页只打开看，不要登录、不要点会改东西的按钮或接口；读消息的工具只用查询、搜索、读取，发送、回复、新建、修改、删除一律不要。
        - 进度只记变化：看到的和事项上次记的（stage、next、waiting_on、进度最后几条）不一样，才在进度里加一条 `- \(today) 核实（HH:mm 看 <哪里>）：<变了什么>`。和上次一样（还是那次提交、还没公布、对方还没回）就不往进度里加，同一句「仍没改」天天写没用。
        - 查不到、没权限、要登录的，照实写进 checks，不要猜、不要编；第一次查不到、或者原因变了，进度里加一条 `- \(today) 核实（HH:mm 看 <哪里>）：没查到，<原因>`，和上次一样查不到的不再加。
        - due.md 里每一件都要在 daily.json 的 checks 里有一条（看到了什么，或者为什么没查到），没变化的也要写：TapKite 凭它记下这件今天看过了（frontmatter 的 checked 是 TapKite 写的，不用改）。TapKite 会数，缺了会让你接着补。\(verifyLine)

        第 4 步 找过用户的人
        \(inboxStep)

        第 5 步 没办完的事（pending.md）
        每一件都要判断，一件不落、不合并、不自己挑。「还没收尾的事」只是 TapKite 按记录算的线索（被停掉了、出错了、卡片没点），要不要接着办你来判断：看用户当时要的是什么、后来在别处办了没有、现在还需不需要。
        - open：还没办完，用户要接着办。point 先用一句话说关键（要用户做什么、为什么，如「满房了没订成，要你换一家或换日期」），再写四样：你当时要的（引用原话和时间）、做到了哪一步、为什么停了（中断 / 等拍板 / 没办成，报错写关键的一句）、resume 写接下来做什么（具体到从哪接着做，和 pending.md 里那件的按钮说得上）。归到事项的，和那件的 next 说同一件事。写了「上次日报里的标题」的，事情没变就沿用。
        - done：其实办完了（多半是后来在别的对话里办的）。必须给依据：是哪份对话（evidence_conversation 写对话 id）或者哪个核实到的事实（evidence_where 写在哪看到的）表明办完了。没有依据就写 open。
        - not_todo：不是要接着办的事——打个招呼、试一下就停了；随口一问、问完就不需要了；当场要看懂的一句话，过了那一刻就没用了；助手客套地问了一句。停在半路不等于要接着办。evidence 写理由（一句人话，日报里会给用户看）。交给助手办、助手回报没办成的那种（「没成功的交回」），用户多半以为办了：说不用办要给依据（evidence_conversation 或 evidence_where），没有就写 open。
        - dismissed：就是 pending.md 末尾某件点过「不用了」的，只是换了个对话。same_as 写那件的编号（D1……）。
        拿不准的写 open。TapKite 会记下你的判断：判断不用办的不再提醒，日报里留一行理由。

        自动任务的建议（daily.json 的 tasks；多数日子一条都没有，最多 \(budget.taskIdeas) 条）
        用户可以让 TapKite 按时间、或者按条件自己做事（自动任务：定时的；或者 TapKite 在本机每隔几分钟跑一段探针脚本，查到新东西才叫 Agent 处理）。看今天的对话和在跟的事项里，有没有该交给它、现在却靠人记着的：
        - 用户让助手自己盯着、跟到底（「你自己关注一下」「有更新你就处理」「这件事你负责」），那份对话里却没有建任务，事情也还没完；
        - 事项在等某个人的回复、某次构建或发布的结果，而且有一个能自动查的地方（一个群、一个合并请求、一个网页、一条命令）——现在要等每天这一轮核实才知道，隔了一夜；
        - 用户连着几天手动问同一件例行的事（week.md 里看得出）。
        不建议的：\(ideasFile) 里已经有一条差不多的任务；\(ideasFile) 里列着之前建议过的（没建就是用户不要，不要换个说法再提）；说不清到哪里、用什么自动查的；一两天内就结束的小事。拿不准就不建议——天天看到建议却没有一条有用，比没有这个功能还糟。
        每条写：key（英文短名）、what（到时候做什么，一句话，把「这个」「他」换成具体的东西，不带时间）、when（什么时候，或者多久到哪里查一次，说人话）、why（为什么建议：引用户原话和时间，或者哪件事项在等什么）、how（给之后建任务的那一轮看的：查哪里、用什么命令、路径、链接、相关的人，写全——那一轮看不到今天这些对话）。只是建议：不要自己建任务，不要写探针脚本。

        第 6 步 写 \(dir)/daily.json
        TapKite 只读这个文件来出日报和卡片，不看你最后的回答，也不要写卡片（```tapkite）。JSON 格式，字段名照写，没有的写空数组：
        {
          "headline": "一句话：今天最要紧的那件（不要写件数，件数 TapKite 会算）",
          "say": "对话卡片上跟用户说的两三句话",
          "work": [{"convs": ["01"], "matter": "事项文件名，没有不写", "title": "这件事（动宾短语）", "why": "因为什么", "did": "做了什么", "choice": "为什么这么做", "result": "结果和收益"}],\(projectsField)
          "items": [
            {"key": "C1", "verdict": "open", "title": "这件事本身（动宾短语，不要抄对话标题）", "matter": "事项文件名（不带 .md）", "point": "一句关键的话",
             "wanted": "你当时要的", "quote": "用户原话", "quote_at": "MM-DD HH:mm", "progress": "做到了哪一步", "stopped": "为什么停了", "resume": "接下来做什么"},
            {"key": "C2", "verdict": "done", "title": "…", "matter": "…", "evidence": "依据", "evidence_conversation": "对话 id"},
            {"key": "C3", "verdict": "done", "title": "…", "evidence": "依据", "evidence_where": "在哪看到的"},
            {"key": "C4", "verdict": "not_todo", "title": "…", "evidence": "理由"},
            {"key": "C5", "verdict": "dismissed", "title": "…", "same_as": "D1", "evidence": "为什么是同一件"}
          ],
          "checks": [
            {"matter": "事项文件名", "where": "看了哪里", "found": "看到了什么", "ok": true},
            {"matter": "事项文件名", "where": "看了哪里", "found": "没查到的原因", "ok": false}
          ],
          "inbox": {"scanned": true, "note": "没查成才写原因", "items": [
            {"who": "谁", "at": "MM-DD HH:mm", "where": "哪个群 / 私聊", "said": "说了什么（一两句）", "need": "等用户做什么，只是知会不写", "due": "期限，没有不写", "matter": "记成了哪件事项，没有不写"}
          ]},
          "memory": [{"file": "记忆文件名（候选写名字）", "change": "新记 | 更新 | 升级 | 删除 | 候选", "what": "变了什么", "why": "依据", "convs": ["01"]}],\(tidyField)
          "tasks": [{"key": "英文短名", "what": "到时候做什么", "when": "什么时候 / 多久到哪里查一次", "why": "为什么建议", "how": "查哪里、用什么命令、路径和链接"}],
          "skills": [{"name": "草稿短名", "title": "这周第 N 次<做这件事>，存成一句话？", "body": "采用以后说哪句话就照这几步做、来自哪几天的对话", "trigger": "触发场景", "scripts": "包含的脚本"}]
        }
        work 是「今天做了什么」：每份新对话都归进一件，同一件事的几份合成一件，convs 写摘录编号（01、02……，不写对话 id）。四样各一两句、40 字以内，写具体的事和数字，不写「推进中」「按需求完成」这类空话：why 是当时的情况或起因（遇到了什么、谁要的、卡在哪）；did 是做成的那件事，不罗列步骤；choice 是当时的取舍（有别的做法吗、为什么选这个、用户怎么定的），看不出取舍写「按你说的直接做了」，不编理由；result 是做成了什么、带来了什么，没做成写停在哪、为什么。例：why「下载文件夹堆了 200 多个文件，找东西要翻半天」，did「按类型建了 4 个文件夹，把文件分进去」，choice「没直接删：先挪进文件夹，你看过再删」，result「只剩 4 个文件夹，一眼找得到」。\(projectsRule)
        memory 每处改动一条（候选也算）：why 引用户原话说清为什么，不写「根据对话更新」；convs 写依据的摘录编号。
        say 像早上当面交代的两三句口语：先点名要他动手的（没办完要他接着办的、有人等他回的、别的项目里等他定的；多的说还有几件在日报里），再说最要紧的进展或卡住的。只说事情，不写份数条数、记忆、候选、证据、路径、命令、英文；不寒暄不总结，不用列表、加粗。例：「下载文件夹断在截图那一步，你说一声我接着弄；爬山还等你挑时间。」反例：「本次读取 6 份对话，更新 2 条记忆，详见日报。」
        items 写 pending.md 的每一件（按编号）。每件单独一条，不要写成「A、B 等几件」。数字（读了几份、改了几条、核实了几件）不要写，TapKite 自己数。

        最后的回答只写一句：「写好了」。没做完就接着做，不要停下来说「未完成」：TapKite 会检查 daily.json 交了没有、due.md 的每件核实了没有、看没看谁找过用户，缺了会让你接着补。
        """
    }

    // MARK: 模型交回的 daily.json

    struct DreamOutput: Equatable {
        struct Item: Equatable {
            var key: String
            /// open / done / not_todo / dismissed（别的、没写为 ""）
            var verdict: String
            var title: String?
            var matter: String?
            /// 一句关键的话
            var point: String? = nil
            var wanted: String?
            var quote: String?
            var quoteAt: String?
            var progress: String?
            var stopped: String?
            var resume: String?
            var evidence: String?
            var evidenceConversation: UUID?
            var evidenceWhere: String?
            var sameAs: String?
        }
        /// 今天做了什么的一件（模型写的；convs 是摘录的编号 "01"…，TapKite 换成对话）
        struct Work: Equatable {
            var convs: [String]
            var matter: String?
            var title: String?
            var why: String?
            var did: String?
            var choice: String?
            var result: String?
        }
        var headline: String?
        /// 对话卡片上跟你说的那两三句话（模型写，TapKite 把关：sayProblem）
        var say: String?
        /// 事项 id → 今天的关键变化（一句话；这一版的提示语不再要，交回了照样用）
        var matters: [String: String] = [:]
        var items: [String: Item] = [:]
        var work: [Work] = []
        var checks: [(matter: String, place: String, found: String, ok: Bool)] = []
        var memory: [DreamMemoryLine] = []
        /// memory 每一条依据的摘录编号（和 memory 一一对应）
        var memoryConvs: [[String]] = []
        /// tidy.md 里没收短、留着的：文件 → 为什么（都是稳定的引用，压不下来）
        var tidyKept: [String: String] = [:]
        var skills: [String: DreamSkill] = [:]
        /// 建议建的自动任务（模型写的，TapKite 过一道：taskIdeas）
        var taskIdeas: [DreamTaskIdea] = []
        /// 读的时候发现的问题（没交回、JSON 坏了……）
        var problems: [String] = []
        /// 其它项目的一个（模型写的；key 是 agents.md 里的编号 P1…，TapKite 照摘录核对，见 projectItems）
        struct Project: Equatable {
            var key: String
            var name: String? = nil
            var did: String? = nil
            var stopped: String? = nil
            /// 交付到哪一步（有依据才写）
            var delivery: String? = nil
            var matter: String? = nil
            /// 等用户定的事（一件一句）
            var asks: [String] = []
        }
        var projects: [Project] = []
        /// 找过你的：scanned = 这一轮真查了；note = 没查成的原因；items = 一条一条（事项名 TapKite 之后核对）
        struct Inbox: Equatable {
            var scanned: Bool
            var note: String? = nil
            var items: [DreamInboxLine] = []
        }
        /// nil = 没交回这一节
        var inbox: Inbox? = nil
        /// 日报交回来了、读得懂（没交、写坏了为 false：这一轮不算做完）
        var delivered = true

        static func == (a: DreamOutput, b: DreamOutput) -> Bool {
            a.headline == b.headline && a.matters == b.matters && a.items == b.items && a.work == b.work && a.memory == b.memory && a.skills == b.skills && a.taskIdeas == b.taskIdeas
                && a.projects == b.projects && a.inbox == b.inbox && a.delivered == b.delivered
                && a.problems == b.problems && a.checks.map { "\($0)" } == b.checks.map { "\($0)" }
        }

        static func parse(_ text: String?) -> DreamOutput {
            var out = DreamOutput()
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                out.problems.append("这一轮没交回 daily.json")
                out.delivered = false
                return out
            }
            // 先照标准 JSON 读，读不了用卡片那套宽容的（尾逗号、注释、字符串里换行）
            let obj = (text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? AICardProtocol.looseJSON(text)) as? [String: Any]
            guard let obj else { out.problems.append("daily.json 读不懂（不是一个 JSON 对象）"); out.delivered = false; return out }
            // 一个该有的字段都没有（空对象、写成了别的东西）：当没交回
            if !["headline", "say", "work", "items", "checks", "inbox", "memory", "projects"].contains(where: { obj[$0] != nil }) {
                out.problems.append("daily.json 是空的（该有的字段一个都没有）")
                out.delivered = false
            }
            func s(_ d: [String: Any], _ keys: String...) -> String? {
                for k in keys {
                    if let v = d[k] as? String { let t = v.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { return t } }
                    if let v = d[k] as? NSNumber { return v.stringValue }
                }
                return nil
            }
            out.headline = s(obj, "headline", "summary")
            out.say = s(obj, "say", "message", "tell")
            // 今天的关键变化：照写的是数组（[{"id", "today"}]），写成对象（{"blog-theme": "…"}）的也认
            for raw in obj["matters"] as? [[String: Any]] ?? [] {
                guard let id = s(raw, "id", "matter"), let t = s(raw, "today", "change", "key_change") else { continue }
                out.matters[id] = t
            }
            for (id, v) in obj["matters"] as? [String: Any] ?? [:] {
                if let t = v as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { out.matters[id] = t.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            // 今天做了什么：convs 写成数组（["01", "03"]）、一个字符串（"01、03"）、数字（[1, 3]）都认
            for raw in obj["work"] as? [[String: Any]] ?? [] {
                var convs: [String] = []
                let c = raw["convs"] ?? raw["conversations"] ?? raw["conv"]
                if let a = c as? [Any] { convs = a.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue } }
                else if let t = c as? String { convs = t.split(whereSeparator: { "、，, ".contains($0) }).map(String.init) }
                else if let n = c as? NSNumber { convs = [n.stringValue] }
                out.work.append(Work(convs: convs, matter: s(raw, "matter"), title: s(raw, "title"), why: s(raw, "why", "because"),
                                     did: s(raw, "did", "what"), choice: s(raw, "choice", "why_this", "tradeoff"), result: s(raw, "result", "outcome")))
            }
            for raw in obj["items"] as? [[String: Any]] ?? [] {
                guard let key = s(raw, "key", "id")?.uppercased() else { continue }
                let v = (s(raw, "verdict", "status") ?? "").lowercased().replacingOccurrences(of: "-", with: "_")
                let verdict: String
                switch v {
                case "open", "pending", "todo", "未完成", "没办完": verdict = "open"
                case "done", "finished", "resolved", "办完了", "已完成": verdict = "done"
                case "not_todo", "nottodo", "skip", "none", "不用办": verdict = "not_todo"
                case "dismissed", "same", "duplicate": verdict = "dismissed"
                default: verdict = ""
                }
                out.items[key] = Item(key: key, verdict: verdict, title: s(raw, "title"), matter: s(raw, "matter"), point: s(raw, "point", "key_point"),
                                      wanted: s(raw, "wanted"),
                                      quote: s(raw, "quote"), quoteAt: s(raw, "quote_at", "quoteAt"), progress: s(raw, "progress"),
                                      stopped: s(raw, "stopped"), resume: s(raw, "resume"), evidence: s(raw, "evidence", "reason"),
                                      evidenceConversation: s(raw, "evidence_conversation", "evidenceConversation").flatMap { UUID(uuidString: $0) },
                                      evidenceWhere: s(raw, "evidence_where", "evidenceWhere"), sameAs: s(raw, "same_as", "sameAs")?.uppercased())
            }
            for raw in obj["checks"] as? [[String: Any]] ?? [] {
                guard let m = s(raw, "matter"), let place = s(raw, "where", "place") else { continue }
                let ok = (raw["ok"] as? Bool) ?? ((raw["ok"] as? NSNumber)?.boolValue ?? true)
                out.checks.append((m, place, s(raw, "found", "why") ?? "", ok))
            }
            for raw in obj["memory"] as? [[String: Any]] ?? [] {
                guard let f = s(raw, "file") else { continue }
                out.memory.append(DreamMemoryLine(file: f, change: s(raw, "change") ?? "改了", what: s(raw, "what") ?? "", why: s(raw, "why") ?? ""))
                let c = raw["convs"] ?? raw["conversations"] ?? raw["conv"]
                var convs: [String] = []
                if let a = c as? [Any] { convs = a.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue } }
                else if let t = c as? String { convs = t.split(whereSeparator: { "、，, ".contains($0) }).map(String.init) }
                else if let n = c as? NSNumber { convs = [n.stringValue] }
                out.memoryConvs.append(convs)
            }
            for raw in obj["tidy"] as? [[String: Any]] ?? [] {
                guard let f = s(raw, "file"), let why = s(raw, "kept", "why", "reason"), !why.isEmpty else { continue }
                out.tidyKept[f] = why
            }
            // 其它项目的进展：编号写成小写、写成项目名的也认
            for raw in obj["projects"] as? [[String: Any]] ?? [] {
                // 等用户定的：写成数组、一个字符串都认
                var asks: [String] = []
                let a = raw["asks"] ?? raw["ask"] ?? raw["decisions"]
                if let list = a as? [Any] { asks = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
                else if let t = (a as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { asks = [t] }
                out.projects.append(Project(key: (s(raw, "key", "id") ?? "").uppercased(), name: s(raw, "project", "name"), did: s(raw, "did", "what"),
                                            stopped: s(raw, "stopped", "stop", "where"), delivery: s(raw, "delivery", "shipped", "ship"), matter: s(raw, "matter"),
                                            asks: asks))
            }
            // 找过你的：照写的是对象（{"scanned", "note", "items"}），直接写成数组的当作查了
            let inboxRaw = obj["inbox"] ?? obj["mentions"]
            var inboxItems: [[String: Any]]?
            if let d = inboxRaw as? [String: Any] {
                let scanned = (d["scanned"] as? Bool) ?? (d["scanned"] as? NSNumber)?.boolValue ?? (d["items"] != nil)
                out.inbox = Inbox(scanned: scanned, note: s(d, "note", "why", "reason"))
                inboxItems = d["items"] as? [[String: Any]]
            } else if let list = inboxRaw as? [[String: Any]] {
                out.inbox = Inbox(scanned: true)
                inboxItems = list
            } else if inboxRaw is [Any] {
                out.inbox = Inbox(scanned: true)
            }
            for raw in inboxItems ?? [] {
                guard let who = s(raw, "who", "from", "sender"), let said = s(raw, "said", "what", "content", "text") else { continue }
                var m = s(raw, "matter")
                if let x = m, x.hasSuffix(".md") { m = String(x.dropLast(3)) }
                out.inbox?.items.append(DreamInboxLine(who: who, at: s(raw, "at", "time", "when") ?? "", place: s(raw, "where", "place", "chat") ?? "", said: said,
                                                       need: s(raw, "need", "todo", "action") ?? "", due: s(raw, "due", "deadline") ?? "", matter: m))
            }
            for raw in obj["tasks"] as? [[String: Any]] ?? [] {
                out.taskIdeas.append(DreamTaskIdea(key: s(raw, "key", "name", "id") ?? "", what: s(raw, "what", "title", "summary") ?? "",
                                                   when: s(raw, "when", "trigger", "schedule") ?? "", why: s(raw, "why", "reason", "evidence") ?? "",
                                                   how: s(raw, "how", "note", "detail") ?? ""))
            }
            for raw in obj["skills"] as? [[String: Any]] ?? [] {
                guard let n = s(raw, "name") else { continue }
                out.skills[n] = DreamSkill(name: n, title: s(raw, "title") ?? "", body: s(raw, "body") ?? "", trigger: s(raw, "trigger") ?? "",
                                           scripts: s(raw, "scripts") ?? "")
            }
            return out
        }
    }

    // MARK: 收尾怎么算（纯函数，测试直接调）

    struct DreamConcludeInput {
        var plan: DreamPlan
        var name: String
        var output: String?
        var before: [String: Matter]
        var after: [String: Matter]
        /// TapKite 已经数好的（摘录、记忆、草稿、动作、没证据的记忆）
        var stats: DreamStats
        /// 记忆仓库这一轮改了的文件（git diff --name-status）
        var memoryFiles: [(status: String, path: String)] = []
        /// 这一轮新写 / 改过的技能草稿：名字 → SKILL.md 里的 description
        var drafts: [String: String] = [:]
        /// 在「办完的」里列过的事项
        var doneMatters: [String: Date] = [:]
        var replaced: DreamReplaced? = nil
        /// 对话记录还在不在（依据里写的对话 id 要是真的）
        var exists: (UUID) -> Bool = { _ in true }
        /// 找对话记录：依据写成「12-06 21:40 开始的那份对话「…」」给人看，不把 id 摆到日报和卡片上
        var record: (UUID) -> ConversationRecord? = { _ in nil }
        var budget = DreamBudget()
        /// 没开会话（只按事项文件写的那种）
        var withoutAgent = false
        /// 收尾时 TapKite 补过的（repairMatters 返回的），进运行明细
        var repairs: [String] = []
        /// 要用户知道的几句（写进文档末尾「这一轮整理」）：这一轮换了后端整理
        var remarks: [String] = []
    }

    struct DreamConcludeResult {
        var report: DailyReport
        var meta: ReportMeta
        /// 列上日报「要你接着办的」的
        var displayed: [CarryItem]
        /// 只有字面线索、模型没认成要办的事的：这一轮不列，记一笔下一轮接着看（和 plan.held 一起交给 nextMarks）
        var held: [CarryItem] = []
        /// 认了的判断
        var verdicts: [UUID: CarryVerdict]
        var doneMatters: [String: Date]
        /// 模型交回的有问题的地方（也写进了运行说明）
        var problems: [String]
    }

    /// 判断要不要认：办完了要有依据（真有的对话 id，或者写了在哪看到的）；「不用接着办」写了理由就认——
    /// 被停掉、出错、卡片没点只是线索，要不要接着办是判断（打个招呼就停了的对话，哪来的「另一份对话」可引）。
    /// 以前事实成立的一律要依据：模型判对了也被推翻，列上日报的全是用户随手点「不用了」的。
    /// 只有交给助手办、回报没办成的那种还要依据（用户多半以为办了，漏报的代价大）；「同一件」要指得上点过「不用了」的那件
    static func accept(_ it: DreamOutput.Item, item: CarryItem, dismissed: [DismissedRef], exists: (UUID) -> Bool) -> Bool {
        let ev = (it.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let referenced = it.evidenceConversation.map(exists) == true || !(it.evidenceWhere ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        switch it.verdict {
        case "done": return ev.count >= 4 && referenced
        case "not_todo": return ev.count >= 4 && (item.facts.failed.isEmpty || referenced)
        case "dismissed": return dismissed.contains { $0.key == it.sameAs }
        default: return false
        }
    }

    static func conclude(_ input: DreamConcludeInput) -> DreamConcludeResult {
        let plan = input.plan
        let out = DreamOutput.parse(input.withoutAgent ? "{}" : input.output)
        var problems = input.withoutAgent ? [] : out.problems
        let delta = MatterDelta.between(input.before, input.after)
        let sortedAfter = MatterStore.sorted(Array(input.after.values))
        /// 归到哪件事项：模型写的 → 那件的「相关对话」里有这份 → 这份是从那件「接着聊这件」开的
        func matterOf(_ id: String?, conv: ConversationRecord) -> (String, String)? {
            if let id, let m = input.after[id] { return (m.id, m.title) }
            if let m = sortedAfter.first(where: { $0.conversations.contains(conv.id) }) { return (m.id, m.title) }
            if let id = chatMatter(conv), let m = input.after[id] { return (m.id, m.title) }
            return nil
        }
        // 运行明细（只进元信息）：哪件是照上次写的、按记录列的，为什么；模型漏了什么、TapKite 补了什么
        var details: [String] = []
        // 要你接着办的，按三拨排：这一轮模型写了四样的 → 模型这次没交回、照上次写的（之后对话没动过）→ TapKite 按记录列的；每拨里照排好的先后。
        // 只有字面线索的（助手最后在问、「回头再说」），模型没认成要办的事、以前也没写过它：先收起来不列（常常只是客套），下一轮接着看
        var fresh: [DreamTodo] = [], carried: [DreamTodo] = [], byRecord: [DreamTodo] = []
        var displayed: [CarryItem] = [], held: [CarryItem] = [], done: [DreamDone] = []
        var verdicts: [UUID: CarryVerdict] = [:]
        var counts = (done: 0, notTodo: 0, same: 0, unbacked: 0, missing: 0, held: 0)
        /// 模型这次没给出能用的四样：上次写的还作数就照它，不然按记录写。why 是为什么没用这次的（进运行明细），hint 是要用户知道的那句（用用户的话说）
        func fallback(_ it: CarryItem, key: String, title: String? = nil, matter: String? = nil, why: String, hint: String? = nil) {
            let c = it.conv
            let since = it.shown.map { carryLabel(shown: $0, now: plan.now) }
            if it.briefCurrent, let b = it.brief {
                let m = matterOf(matter ?? b.matter, conv: c)
                // 用户看到的：这件以前就列过、那份对话之后没动过（不说是谁写的、照哪天的）
                carried.append(DreamTodo(key: key, conversation: c.id, title: b.title, matter: m?.0, matterTitle: m?.1, point: b.point ?? b.stopped,
                                         wanted: b.wanted, progress: b.progress, stopped: b.stopped, resume: b.resume, reviewed: true,
                                         since: (since ?? "之前提过") + "，之后没有新进展", started: c.started, hint: hint, blocked: !it.facts.failed.isEmpty))
                details.append("\(key.isEmpty ? "" : key + " ")「\(b.title)」：\(why)，照 \(DreamDates.short(b.at)) 写的（之后这份对话没有新进展）")
                var kept = it; kept.brief = b
                displayed.append(kept)
                return
            }
            let first = c.turns.first { $0.role == .user }
            let lastAnswer = c.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose } ?? ""
            let m = matterOf(matter ?? it.brief?.matter, conv: c)
            let t = title ?? it.brief?.title ?? line(MatterChat.plain(c.title), 30)
            byRecord.append(DreamTodo(key: key, conversation: c.id, title: t, matter: m?.0, matterTitle: m?.1, point: keyLine(it.facts.stopLine),
                                      wanted: "\(shortFormatter.string(from: first?.date ?? c.started)) 你说：「\(quote(MatterChat.plain(first?.text ?? c.title)))」",
                                      progress: lastAnswer.isEmpty ? "还没有回答" : "助手最后说：「\(quote(lastAnswer))」",
                                      stopped: it.facts.stopLine,
                                      resume: "",
                                      reviewed: false, since: since, started: c.started, hint: hint, blocked: !it.facts.failed.isEmpty))
            details.append("\(key.isEmpty ? "" : key + " ")「\(t)」：\(why)，按对话记录列的")
            displayed.append(it)
        }
        /// 只有字面线索、这次也没认成要办的：收起来
        func hold(_ it: CarryItem) -> Bool {
            guard !it.facts.isOpen, !it.briefCurrent else { return false }
            held.append(it)
            counts.held += 1
            return true
        }
        for (key, it) in plan.keyed {
            guard let o = out.items[key] else {
                counts.missing += input.withoutAgent ? 0 : 1
                if !hold(it) { fallback(it, key: key, why: "助手这次没交回判断") }
                continue
            }
            if o.verdict == "open" {
                let m = matterOf(o.matter ?? it.brief?.matter, conv: it.conv)
                let first = it.conv.turns.first { $0.role == .user }
                var wanted = o.wanted ?? ""
                if let q = o.quote { wanted += (wanted.isEmpty ? "" : "（") + (o.quoteAt.map { "\($0) " } ?? "") + "你说：「\(q)」" + (wanted.isEmpty ? "" : "）") }
                if wanted.isEmpty { wanted = "\(shortFormatter.string(from: first?.date ?? it.conv.started)) 你说：「\(line(MatterChat.plain(first?.text ?? it.conv.title), 80))」" }
                let lastAnswer = it.conv.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose } ?? ""
                let stopped = o.stopped ?? it.facts.stopLine
                // 漏了哪样就按记录补那一样（不写「助手没写」）；漏了一句关键的话，先用「为什么停了」顶上
                var gaps: [String] = []
                if o.point == nil { gaps.append("point") }
                if o.progress == nil { gaps.append("progress") }
                if o.stopped == nil { gaps.append("stopped") }
                if o.resume == nil { gaps.append("resume") }
                let t = DreamTodo(key: key, conversation: it.conv.id, title: o.title ?? it.brief?.title ?? line(MatterChat.plain(it.conv.title), 30), matter: m?.0, matterTitle: m?.1,
                                  point: o.point.map(whole) ?? stopped, wanted: wanted,
                                  progress: o.progress ?? (lastAnswer.isEmpty ? "还没有回答" : "助手最后说：「\(quote(lastAnswer))」"), stopped: stopped,
                                  resume: o.resume ?? "", reviewed: true,
                                  since: it.shown.map { carryLabel(shown: $0, now: plan.now) }, started: it.conv.started, blocked: !it.facts.failed.isEmpty)
                if !gaps.isEmpty { details.append("\(key)「\(t.title)」：判断交回了，没写 \(gaps.joined(separator: "、"))，按记录补上") }
                fresh.append(t)
                var shown = it
                shown.brief = CarryBrief(title: t.title, matter: t.matter, wanted: t.wanted, progress: t.progress, stopped: t.stopped, resume: t.resume, at: plan.now,
                                         point: t.point)
                displayed.append(shown)
                continue
            }
            guard accept(o, item: it, dismissed: plan.dismissed, exists: input.exists) else {
                let claim = clip((o.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines), 40)
                switch o.verdict {
                case "done":
                    counts.unbacked += 1
                    if !hold(it) {
                        fallback(it, key: key, title: o.title, matter: o.matter,
                                 why: "助手说办完了" + (claim.isEmpty ? "" : "（「\(claim)」）") + "，但没指出是哪份对话、在哪看到的，不算",
                                 hint: "可能已经办完了；确实办完了就点「不用了」")
                    }
                case "not_todo":
                    counts.unbacked += 1
                    if !hold(it) {
                        fallback(it, key: key, title: o.title, matter: o.matter,
                                 why: "助手说不用接着办" + (claim.isEmpty ? "" : "（「\(claim)」）") + "，但" + (it.facts.failed.isEmpty ? "没写理由" : "那件是交给助手办、没办成的，没给依据") + "，不算",
                                 hint: "可能不用再办了；确定不用就点「不用了」")
                    }
                default:
                    counts.missing += 1
                    if !hold(it) { fallback(it, key: key, title: o.title, matter: o.matter, why: "助手交回的判断看不懂") }
                }
                continue
            }
            let title = o.title ?? it.brief?.title ?? line(MatterChat.plain(it.conv.title), 30)
            let said = (o.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 记账里留 id（以后查得到），日报和卡片上写成人看得懂的「哪天开始的哪份对话」，卡片上另给一个「看依据」
            var ledger = said, shown = said
            if let ref = o.evidenceConversation {
                ledger += "（对话 \(ref.uuidString)）"
                if let rc = input.record(ref) { shown += "（见 \(shortFormatter.string(from: rc.started)) 开始的那份对话「\(line(MatterChat.plain(rc.title), 24))」）" }
                else { shown += "（见另一份对话）" }
            } else if let w = o.evidenceWhere {
                ledger += "（在 \(w) 看到的）"; shown += "（在 \(w) 看到的）"
            }
            verdicts[it.conv.id] = CarryVerdict(verdict: o.verdict, evidence: ledger)
            switch o.verdict {
            case "done":
                counts.done += 1
                done.append(DreamDone(kind: .item, title: title, matter: matterOf(o.matter, conv: it.conv)?.0, evidence: shown, conversation: it.conv.id,
                                      ref: o.evidenceConversation))
            case "not_todo":
                counts.notTodo += 1
                // 只有字面线索、从没列上过的（随口一提）不往日报里写，免得「办完的」里全是噪音
                if it.facts.isOpen || it.shown != nil {
                    done.append(DreamDone(kind: .notTodo, title: title, matter: nil, evidence: shown, conversation: it.conv.id, ref: o.evidenceConversation))
                }
            default:
                counts.same += 1
            }
        }
        // 细看的几件里，判断没用上、照旧列着的（照上次写的 / 按记录）：运行说明里分开数
        let keptCarried = carried.count, keptByRecord = byRecord.count
        for it in plan.overflow { fallback(it, key: "", why: "这次没细看（一晚最多细看 \(input.budget.reviewLimit) 件），下一轮接着看") }
        // 每件的按钮（接着办 / 去拍板 / 接着聊）按这份对话现在的事实定，对话入口带上记录在不在（不在了：文档里不写链接、卡上不放按钮）
        let carryItems = Dictionary((plan.reviewed + plan.overflow).map { ($0.conv.id, $0) }, uniquingKeysWith: { a, _ in a })
        let todo = (fresh + carried + byRecord).map { t -> DreamTodo in
            var t = t
            if let it = carryItems[t.conversation] {
                t.action = nextAction(it.facts)
                t.ref = convRef(it.conv, exists: input.exists(it.conv.id))
            }
            return t
        }
        // 办完的事项：只在它办完的那一份日报里出现一次（记在 doneMatters 里）；又打开了的从账上去掉
        var ledger = input.doneMatters
        for id in delta.reopened { ledger[id] = nil }
        for m in MatterStore.sorted(Array(input.after.values)) where m.status == .done && ledger[m.id] == nil {
            let last = m.progress.last
            done.append(DreamDone(kind: .matter, title: m.title, matter: m.id,
                                  evidence: (m.doneOn.map { DreamDates.short($0) + " 办完" } ?? "办完了") + (last.map { "：" + $0.text } ?? "")))
            ledger[m.id] = plan.now
        }
        // 同一件只出现一次：归在这一轮办完的事项下面的那件，由事项那一行说（不然「办完的」里一件事写两行）
        let finished = Set(done.filter { $0.kind == .matter }.compactMap(\.matter))
        done.removeAll { $0.kind == .item && $0.matter.map(finished.contains) == true }
        // 今天做了什么：模型交回的每件（摘录编号换成对话）+ 没归进哪件的新对话各补一件；四样漏了的兜底不编、写成空话的当没写
        let work = workItems(out.work, fresh: plan.fresh, todo: todo, after: input.after, exists: input.exists, limit: input.budget.workLimit,
                             matterOf: { matterOf($0, conv: $1) }, notes: &details, withoutAgent: input.withoutAgent,
                             trivial: Set(verdicts.filter { $0.value.verdict == "not_todo" }.map(\.key)))
        let workMatters = Set(work.compactMap(\.matter))
        // 其它项目的进展：摘录里的每个项目配上模型交回的那条（不在摘录里的丢掉、漏写的兜底、「停在哪」能凭记录定的 TapKite 定）
        let projects = Self.projectItems(out.projects, activity: plan.external, after: input.after, notes: &details)
        // 今天有进展的事项：今天有工作归到它的、新建的、或者事项里新添了不是核实的进度的（组头「现在 / 下一步」、元信息里周报要的整理前后）。
        // 只有核实的那几件（整理时去看了一眼）不算今天做的事：放进「在跟但今天没动的」，写一句看到了什么
        var today: [DreamMatterToday] = []
        var checkedOnly: [String: String] = [:]
        for m in sortedAfter {
            let added = delta.added[m.id] ?? []
            let created = delta.created.contains(m.id)
            guard !added.isEmpty || created || workMatters.contains(m.id) else { continue }
            if !created, !workMatters.contains(m.id), added.allSatisfy(\.isCheck), let last = added.last {
                checkedOnly[m.id] = last.text.range(of: "）：").map { String(last.text[$0.upperBound...]) } ?? last.text
                continue
            }
            var change = ""
            if let raw = out.matters[m.id] {
                let t = whole(raw)
                if MatterStory.isVague(t) { details.append("事项「\(m.title)」今天的关键变化写成了空话（「\(line(t, 60))」），没用") }
                else { change = t }
            }
            if change.isEmpty { change = fallbackChange(added, created: created) }
            // 今天有对话归到它、事项文件却没改：组头的「现在 / 下一步」是改之前的样子，和下面今天做的可能对不上（整理漏改了），不写，只留入口
            let stale = !delta.touched.contains(m.id)
            if stale { details.append("事项「\(m.title)」今天有对话归到它，但事项文件没改，组头没写「现在 / 下一步」") }
            today.append(DreamMatterToday(id: m.id, title: m.title, summary: m.summary, status: m.status, change: change,
                                          problem: m.problem, goal: m.goal, approach: m.approach, outcome: m.outcome,
                                          changed: delta.story[m.id] ?? [], outcomeBefore: input.before[m.id]?.outcome,
                                          entries: added, stage: stale ? "" : m.stage, next: stale ? "" : m.next,
                                          waitingOn: stale ? nil : m.waitingOn, created: created))
        }
        // 核实了没看到变化的：进度里没加，「去看了一眼」照 checks 里交回的那条写
        for c in out.checks {
            let id = c.matter.hasSuffix(".md") ? String(c.matter.dropLast(3)) : c.matter
            let found = whole(c.found)
            guard checkedOnly[id] == nil, !found.isEmpty, !today.contains(where: { $0.id == id }) else { continue }
            checkedOnly[id] = c.ok ? found : "没查到，" + found
        }
        for id in out.matters.keys.sorted() where !today.contains(where: { $0.id == id }) {
            details.append("交回了事项 \(id) 的关键变化，但它今天没有新进度，没用上")
        }
        // 事项那块指向「要你接着办的」里属于这件的（两处说的是同一件事，读的人知道去哪接着办）
        for (i, t) in todo.enumerated() {
            if let m = t.matter, let j = today.firstIndex(where: { $0.id == m }) { today[j].todos.append(i + 1) }
        }
        let groups = workGroups(work, today: today)
        let todayIDs = Set(today.map(\.id))
        let tracking = sortedAfter.filter { $0.status.isTracked && !todayIDs.contains($0.id) }.map {
            DreamTracking(id: $0.id, title: $0.title, status: $0.status, last: $0.lastProgress, waitingOn: $0.waitingOn, next: $0.next, outcome: $0.outcome,
                          checked: checkedOnly[$0.id])
        }
        // 核实：交回的、事项真有的
        var checks: [DreamCheckLine] = []
        for c in out.checks {
            guard let m = input.after[c.matter] else { problems.append("核实里写的事项「\(c.matter)」不存在"); continue }
            checks.append(DreamCheckLine(matter: m.id, title: m.title, place: c.place, found: c.found, ok: c.ok))
        }
        // 到期的事项里这一轮没核实到的（追过了还没有）：照实写进「这一轮整理」，不让日报看起来像都看过了
        let unchecked = input.withoutAgent ? [] : uncheckedDue(plan: plan, checks: out.checks.map(\.matter), after: input.after)
        // 找过你的：照模型交回的一条一条（谁、说了什么不能空；写的事项不存在的去掉那个名字；等你动手的排前面），最多 inboxLimit 条
        var inbox: [DreamInboxLine] = []
        for var m in (plan.inboxSince == nil ? [] : out.inbox?.items ?? []) {
            m.who = line(m.who, 40); m.said = whole(m.said); m.need = whole(m.need); m.due = whole(m.due); m.place = whole(m.place); m.at = whole(m.at)
            if let id = m.matter {
                if let x = input.after[id] { m.matterTitle = x.title } else { details.append("找过你的：\(m.who) 那条写的事项「\(id)」不存在，没写"); m.matter = nil }
            }
            inbox.append(m)
        }
        inbox = inbox.filter(\.waiting) + inbox.filter { !$0.waiting }
        if inbox.count > inboxLimit {
            details.append("找过你的：交回了 \(inbox.count) 条，只列前 \(inboxLimit) 条")
            inbox = Array(inbox.prefix(inboxLimit))
        }
        let inboxScanned = plan.inboxSince != nil && out.inbox?.scanned == true
        // 记忆的改动：git 差异里每一处（每个记忆文件、每条候选）都有一条，讲清改了什么、为什么、来自哪次对话；模型漏的 TapKite 补，多报的丢掉
        let tidied = input.withoutAgent ? [] : Self.tidyOutcome(plan.tidy, kept: out.tidyKept, budget: input.budget)
        let memory = Self.memoryLines(out.memory, convs: out.memoryConvs, files: input.memoryFiles, fresh: plan.fresh, record: input.record,
                                      exists: input.exists, tidied: tidied, adopted: plan.sweep.adopted, notes: &details)
        details += Self.tidyNotes(tidied, sweep: plan.sweep, nowFiles: input.memoryFiles.filter { $0.path.hasPrefix(Self.nowPrefix) }.map(\.path))
        // 技能草稿：这一轮写了 / 改了的，每份一张；模型没写说明的用 SKILL.md 里的 description
        var skills: [DreamSkill] = []
        for name in input.drafts.keys.sorted() {
            if var s = out.skills[name] {
                if s.title.isEmpty { s.title = "新的技能草稿「\(name)」，存成一句话？" }
                skills.append(s)
            } else {
                skills.append(DreamSkill(name: name, title: "新的技能草稿「\(name)」，存成一句话？", body: input.drafts[name] ?? ""))
            }
        }
        // 自动任务的建议：模型写的过一道（没写全的、提过的、已经有的不要），不开会话的那种轮次没有
        let ideas = input.withoutAgent ? [] : Self.taskIdeas(out.taskIdeas, past: plan.pastIdeas, existing: plan.tasks, budget: input.budget, notes: &details)
        // 统计和运行说明
        var stats = input.stats
        stats.mattersCreated = delta.created.count
        stats.mattersUpdated = delta.updated.count
        stats.mattersDone = delta.finished.count
        stats.checks = Set(checks.map(\.matter)).count
        stats.todo = todo.count
        stats.todoOnCards = min(todo.count, input.budget.cardLimit)
        stats.done = done.count
        stats.touched = today.count
        stats.tracking = tracking.count
        var notes: [String] = []
        if input.withoutAgent {
            notes.append("上次整理以来没有新对话，也没有要判断或核实的事：这一份是 TapKite 按事项文件写的，没有开 Agent 会话")
        } else {
            notes.append(stats.digests > 0 ? "读了 \(stats.digests) 份新对话" + (stats.earlier > 0 ? "，另看了 \(stats.earlier) 份更早的对话（只用来判断没办完的事）" : "")
                         : "上次整理以来没有新对话" + (stats.earlier > 0 ? "，看了 \(stats.earlier) 份更早的对话（判断没办完的事）" : ""))
            notes.append(memorySentence(stats))
            notes.append(stats.drafts.isEmpty ? "没写技能草稿" : "写了 \(stats.drafts.count) 个技能草稿：" + stats.drafts.joined(separator: "、"))
        }
        let mline = matterLine(delta)
        notes.append("事项：" + mline + (input.after.isEmpty ? "" : "（现在共 \(input.after.count) 件，在跟的 \(input.after.values.filter { $0.status.isTracked }.count) 件）"))
        if !input.withoutAgent {
            var c = "核实了 \(stats.checks) 件事项（预算一晚 \(input.budget.maxChecks) 件）"
            if !checks.isEmpty { c += "：" + checks.map { "\($0.title ?? $0.matter)（\($0.ok ? "看了" : "没查到")）" }.joined(separator: "、") }
            notes.append(c)
            if !unchecked.isEmpty { notes.append("到期没核实到的事项 \(unchecked.count) 件：" + unchecked.map(\.id).joined(separator: "、")) }
            notes.append(inboxScanned ? "找过你的：查了，\(inbox.count) 条（\(inbox.filter(\.waiting).count) 条等你动手）"
                         : plan.inboxSince == nil ? "找过你的：设置里关了，没查"
                         : "找过你的：没查成" + ((out.inbox?.note).map { "（\(whole($0))）" } ?? (out.inbox == nil ? "（没交回这一节）" : "")))
            if stats.looks.isEmpty {
                notes.append(stats.checks > 0 ? "这一轮没有去别处查看过（交回的核实可能是凭已有的记录写的）" : "这一轮没有去别处查看")
            } else {
                notes.append("只读地查看了 \(stats.looks.count) 处：" + stats.looks.prefix(8).joined(separator: "、") + (stats.looks.count > 8 ? "……" : ""))
            }
            var j = "没办完的事：细看了 \(plan.reviewed.count) 件"
            var parts: [String] = []
            if counts.done > 0 { parts.append("其实办完了 \(counts.done) 件") }
            if counts.notTodo > 0 { parts.append("不用接着办 \(counts.notTodo) 件") }
            if counts.same > 0 { parts.append("和点过「不用了」的是同一件 \(counts.same) 件") }
            if !parts.isEmpty { j += "（" + parts.joined(separator: "、") + "）" }
            if !plan.overflow.isEmpty { j += "，另有 \(plan.overflow.count) 件这次没细看、按记录列着" }
            if counts.unbacked > 0 { j += "；\(counts.unbacked) 件说办完了 / 不用接着办但没给依据，不算" }
            if counts.missing > 0 { j += "；\(counts.missing) 件没交回判断" }
            if counts.unbacked + counts.missing > 0 {
                var kept: [String] = []
                if keptCarried > 0 { kept.append("\(keptCarried) 件照上次写的") }
                if keptByRecord > 0 { kept.append("\(keptByRecord) 件按记录") }
                if !kept.isEmpty { j += "；照旧列着的：" + kept.joined(separator: "、") }
                if counts.held > 0 { j += "；\(counts.held) 件只是助手最后问了一句、或你说过「回头再说」，没认成要办的事，先不列，下一轮接着看" }
            }
            notes.append(j)
            notes.append(stats.outward.isEmpty ? "没有对外做任何动作"
                         : "有 \(stats.outward.count) 个动作可能对外或超出整理范围：" + stats.outward.prefix(4).joined(separator: "；") + (stats.outward.count > 4 ? "……" : ""))
            if !stats.blocked.isEmpty { notes.append("TapKite 拦下了 \(stats.blocked.count) 个超出范围的动作：" + stats.blocked.prefix(4).joined(separator: "；")) }
            if stats.unevidenced > 0 { notes.append("另有 \(stats.unevidenced) 条记忆没有证据，在设置的记忆页里能看到") }
        }
        let bad = input.after.values.filter { !$0.problems.isEmpty }.sorted { $0.id < $1.id }
        if !bad.isEmpty { notes.append("事项文件有格式问题：" + bad.prefix(6).map { "\($0.fileName)（\($0.problems.joined(separator: "、"))）" }.joined(separator: "；")) }
        if !problems.isEmpty { notes.append(problems.joined(separator: "；") + (out.items.isEmpty && !plan.reviewed.isEmpty ? "，没办完的事都按记录列出" : "")) }
        if let r = input.replaced { notes.append("这一份取代了 \(DreamDates.short(String(r.name.prefix(10)))) 的日报（还没打开）：那一份在 daily/\(r.name).md") }
        notes += Self.projectNotes(plan.external)
        notes += details + input.repairs
        // 文档末尾「这一轮整理」的两三行人话：读了几份、核实了几件、改了什么、有没有越界的动作（拦下的、可能对外的一定写出来）
        var brief: [String] = []
        if input.withoutAgent {
            brief.append("上次整理以来没有新对话，这一份只是把在跟的事列了一遍")
        } else {
            var a = stats.digests > 0 ? "读了 \(stats.digests) 份新对话" : "上次整理以来没有新对话"
            if stats.earlier > 0 { a += "，回看了 \(stats.earlier) 份更早的" }
            let missed = Set(checks.filter { !$0.ok }.map(\.matter)).count
            a += stats.checks > 0 ? "；去看了 \(stats.checks) 件事项现在的样子" + (missed > 0 ? "（\(missed) 件没查到）" : "") : "；这次没去看事项的最新情况"
            brief.append(a)
            // 在跟的事里这一轮没核实到的：点名（它们的「现在 / 下一步」还是上一次记的）
            if !unchecked.isEmpty {
                brief.append("有 \(unchecked.count) 件在跟的事这次没核实到，写的还是上次记的样子：" + unchecked.map { "「\($0.title)」" }.joined(separator: "、"))
            }
            // 找过你的：查了说从哪一刻看起、几条；没查成说原因
            if inboxScanned {
                let waiting = inbox.filter(\.waiting).count
                brief.append("看了 " + (plan.inboxSince.map { DreamDates.stamp($0) + " 以后" } ?? "这段时间") + "谁找过你：" + (inbox.isEmpty ? "没有" : "\(inbox.count) 条" + (waiting > 0 ? "，\(waiting) 条等你动手" : "，都不用你动手")))
            } else if plan.inboxSince != nil {
                brief.append("这次没查谁找过你" + ((out.inbox?.note).map { "：" + whole($0) } ?? "") + "，下次从上次看到的地方接着查")
            }
            var b = [memorySentence(stats), mline == "没有改动" ? "事项没改" : "事项" + mline]
            if !stats.drafts.isEmpty { b.append("写了 \(stats.drafts.count) 个技能草稿") }
            brief.append(b.joined(separator: "，"))
            var c: [String] = []
            // 和对话里那几句、卡片上说法一致：「有一步没让它做」「有一步可能碰到了整理以外的地方」（具体是哪一步写在后面，排查用）
            if !stats.blocked.isEmpty {
                c.append("有 \(stats.blocked.count) 步没让它做（超出了整理该做的事）：" + stats.blocked.prefix(2).joined(separator: "；") + (stats.blocked.count > 2 ? "；另外 \(stats.blocked.count - 2) 步见运行明细" : ""))
            }
            if !stats.outward.isEmpty {
                c.append("有 \(stats.outward.count) 步可能碰到了整理以外的地方：" + stats.outward.prefix(2).joined(separator: "；") + (stats.outward.count > 2 ? "；另外 \(stats.outward.count - 2) 步见运行明细" : ""))
            }
            brief.append(c.isEmpty ? "没有对外做任何动作" : c.joined(separator: "；"))
            if stats.unevidenced > 0 { brief.append("有 \(stats.unevidenced) 条记忆还说不出是从哪次对话来的，在「记忆」右上角点「缺少证据」能看到") }
            brief += Self.tidyBrief(tidied, sweep: plan.sweep)
        }
        // 其它项目：看了几个项目的几份会话；有活动、没算进来的新项目点名
        brief += Self.projectBrief(plan.external)
        brief += input.remarks
        // 一句话结论：模型写的（不带件数——件数 TapKite 算，免得和看到的对不上）；没写、写了件数的、混进英文过程话 / 路径的用 TapKite 自己的
        var headline = (out.headline ?? "").replacingOccurrences(of: "\n", with: " ")
        if !headline.isEmpty, let why = Self.machineTalk(headline) {
            notes.append("一句话结论没用（\(why)）：\(line(headline, 60))")
            headline = ""
        }
        if headline.isEmpty || headline.count > 120 || headline.firstMatch(of: #/\d+\s*件/#) != nil {
            if let first = todo.first { headline = "最要紧的是「\(first.title)」：\(first.point.isEmpty ? first.stopped : first.point)" }
            else if let w = work.filter({ $0.result != nil }).max(by: { $0.weight < $1.weight }), let r = w.result { headline = "「\(w.title)」" + r }
            else if let m = today.first { headline = "「\(m.title)」\(m.change)" + (today.count > 1 ? "，还有别的事项也动了" : "") }
            else if !done.isEmpty { headline = "没有要你接着办的，「\(done[0].title)」办完了" }
            else { headline = tracking.isEmpty ? "都收尾了" : "在跟的事今天都没动" }
        }
        var report = DailyReport(name: input.name, date: plan.now, headline: headline, today: today, todo: todo, done: done, tracking: tracking,
                                 memory: memory, checks: checks, skills: skills, stats: stats, brief: brief, notes: notes, replaced: input.replaced,
                                 weekly: nil, cardLimit: input.budget.cardLimit)
        report.groups = groups
        report.taskIdeas = ideas
        report.projects = projects
        report.inbox = inbox
        report.inboxScanned = inboxScanned
        report.inboxSince = plan.inboxSince
        // 对话卡片上那几句：模型写的过了把关才用，没过的原因只进运行明细（没写的不记：兜底照样是句子）
        if let raw = out.say {
            if let why = Self.sayProblem(raw) { report.notes.append("对话里那几句没用模型写的（\(why)），用了 TapKite 按事实拼的：\(line(raw, 60))") }
            else { report.say = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        // 几件事揉成了一条（「A、B、C 等几件」）：不硬拆，照原样列，明细里记一笔
        for t in report.work.map(\.title) + todo.map(\.title) + done.map(\.title) where Self.mergedTitle(t) {
            report.notes.append("「\(line(t, 30))」像是几件事写成了一条，照原样列了")
        }
        let summary = "要你接着办 \(todo.count) 件 · 今天做了 \(report.work.count) 件 · 办完 \(done.count) 件"
        var meta = ReportMeta(kind: .daily, name: input.name, date: plan.now, conversation: nil, session: nil, headline: headline,
                              summary: summary, stats: stats, notes: report.notes, replaced: input.replaced?.name, weekly: nil,
                              todo: todo.map { ReportTodoLine(title: $0.title, conversation: $0.conversation, matter: $0.matter, stopped: $0.stopped, point: $0.point,
                                                              progress: $0.progress, next: $0.resume, action: $0.action) },
                              done: done, touched: today.map(\.id))
        meta.brief = brief
        meta.matters = today.map { ReportMatterLine(id: $0.id, title: $0.title, change: $0.change, outcomeBefore: $0.outcomeBefore, outcome: $0.outcome, changed: $0.changed) }
        meta.work = report.work
        meta.projects = projects.isEmpty ? nil : projects
        meta.inbox = inboxScanned || !inbox.isEmpty ? inbox : nil
        if let n = plan.external?.stats.excluded[AgentScanStats.unverifiedProject], n > 0 { meta.unverifiedProjectSessions = n }
        return DreamConcludeResult(report: report, meta: meta, displayed: displayed, held: held, verdicts: verdicts, doneMatters: ledger, problems: problems)
    }

    // MARK: 今天做了什么（纯函数）

    /// 一份对话的入口：开始时间、第一句的开头（去掉「接着聊这件」的标记）、记录在不在
    static func convRef(_ c: ConversationRecord, exists: Bool = true) -> DreamConvRef {
        let first = c.turns.first { $0.role == .user }?.text ?? c.title
        return DreamConvRef(id: c.id, started: c.started, opening: line(MatterChat.plain(first), 16), exists: exists, updated: c.updated)
    }

    /// 那份对话里你花了多少分钟：相邻两句之间最多算 10 分钟（中间走开了不算）
    static func activeMinutes(_ c: ConversationRecord) -> Double {
        zip(c.turns, c.turns.dropFirst()).reduce(0) { $0 + min(max(0, $1.1.date.timeIntervalSince($1.0.date)), 600) } / 60
    }

    /// 要紧的程度（卡片和页面上默认摊开哪几件）：和要你接着办的事有关的 4、有结果的 3、你花的时间多（20 分钟以上或说了 4 句以上）2 / 有一点（5 分钟或 2 句）1、属于事项 1
    static func workWeight(_ w: DreamWork, _ convs: [ConversationRecord]) -> Int {
        var x = 0
        if w.todo != nil { x += 4 } else if w.result != nil { x += 3 }
        let mins = convs.map(activeMinutes).reduce(0, +)
        let said = convs.map { $0.turns.filter { $0.role == .user }.count }.reduce(0, +)
        if mins >= 20 || said >= 4 { x += 2 } else if mins >= 5 || said >= 2 { x += 1 }
        if w.matter != nil { x += 1 }
        return x
    }

    /// 摘录的编号（"01"、"01.md"、"1"）→ 第几份新对话；earlier/ 下的、认不出的为 nil
    static func digestIndex(_ raw: String, count: Int) -> Int? {
        let t = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.contains("earlier"), let n = Int(t.replacingOccurrences(of: ".md", with: "").filter(\.isNumber)), n >= 1, n <= count else { return nil }
        return n - 1
    }

    /// 今天做了什么的每件：模型交回的（摘录编号换成对话；对不上是哪次的不用）+ 没归进哪件的新对话各补一件。
    /// 兜底不编：「因为什么」用那次对话你的第一句话、「做了什么」用对话最后的结论，「为什么这么做」「结果和收益」漏了就是 nil（不显示那一行）；
    /// 写成空话的当没写。漏了、补了什么记进 notes（运行明细）。再算要紧的程度、挑出默认摊开的 limit 件、对上要你接着办的第几件
    static func workItems(_ given: [DreamOutput.Work], fresh: [ConversationRecord], todo: [DreamTodo], after: [String: Matter],
                          exists: (UUID) -> Bool, limit: Int, matterOf: (String?, ConversationRecord) -> (String, String)?,
                          notes: inout [String], withoutAgent: Bool = false, trivial: Set<UUID> = []) -> [DreamWork] {
        func usable(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !DreamWorkStory.isVague(t) else { return nil }
            return whole(t)
        }
        func firstSaid(_ c: ConversationRecord) -> String {
            let u = c.turns.first { $0.role == .user }
            return "\(shortFormatter.string(from: u?.date ?? c.started)) 你说：「\(quote(MatterChat.plain(u?.text ?? c.title)))」"
        }
        func lastSaid(_ c: ConversationRecord) -> String {
            let a = c.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            return a.isEmpty ? facts(c).stopLine : "助手最后说：「\(quote(a))」"
        }
        var out: [(DreamWork, [ConversationRecord])] = []
        var covered = Set<UUID>()
        for (i, g) in given.enumerated() {
            var convs: [ConversationRecord] = []
            for raw in g.convs { if let k = digestIndex(raw, count: fresh.count), !convs.contains(where: { $0.id == fresh[k].id }) { convs.append(fresh[k]) } }
            let name = g.title.map { "「\(line($0, 20))」" } ?? "第 \(i + 1) 件"
            guard let first = convs.first else {
                notes.append("今天做了什么：交回的\(name)没对上是哪份对话（编号 \(g.convs.joined(separator: "、"))），没用")
                continue
            }
            convs.sort { $0.started < $1.started }
            var gaps: [String] = []
            let why = usable(g.why) ?? { gaps.append("因为什么"); return firstSaid(first) }()
            let did = usable(g.did) ?? { gaps.append("做了什么"); return lastSaid(convs.last ?? first) }()
            let choice = usable(g.choice)
            let result = usable(g.result)
            if choice == nil { gaps.append("为什么这么做") }
            if result == nil { gaps.append("结果和收益") }
            if !gaps.isEmpty { notes.append("今天做了什么\(name)：没写或写成空话的有 " + gaps.joined(separator: "、") + "（前两样用了原话和最后的结论，后两样不显示）") }
            if let m = g.matter, after[m] == nil { notes.append("今天做了什么\(name)：写的事项「\(m)」不存在，按相关对话归") }
            let m = matterOf(g.matter.flatMap { after[$0] != nil ? $0 : nil }, first)
            let w = DreamWork(title: g.title.map { whole(MatterChat.plain($0)) } ?? line(MatterChat.plain(first.title), 30), matter: m?.0, matterTitle: m?.1,
                              why: why, did: did, choice: choice, result: result, conversations: convs.map { convRef($0, exists: exists($0.id)) })
            covered.formUnion(convs.map(\.id))
            out.append((w, convs))
        }
        // 没归进哪件的新对话：一份补一件（照原话和最后的结论；另外两样不编）
        var missed: [String] = []
        for c in fresh where !covered.contains(c.id) {
            let m = matterOf(nil, c)
            out.append((DreamWork(title: line(MatterChat.plain(c.title), 30), matter: m?.0, matterTitle: m?.1, why: firstSaid(c), did: lastSaid(c),
                                  conversations: [convRef(c, exists: exists(c.id))]), [c]))
            missed.append("「\(line(MatterChat.plain(c.title), 16))」")
        }
        if !missed.isEmpty, !withoutAgent {
            notes.append("今天做了什么：\(missed.count) 份新对话没归进哪件（" + missed.joined(separator: "、") + "），按记录各补了一件，只写了因为什么、做了什么")
        }
        // 对上要你接着办的第几件、算要紧的程度、挑出默认摊开的几件
        var items = out.map { pair -> DreamWork in
            var w = pair.0
            if let i = todo.firstIndex(where: { t in w.conversations.contains { $0.id == t.conversation } }) { w.todo = i + 1 }
            // 对话都被判断成「不用接着办」的（打个招呼、试一下就停了）：不算进展，排最后、不摊开
            if !w.conversations.isEmpty, w.conversations.allSatisfy({ trivial.contains($0.id) }) { w.trivial = true; w.weight = 0 }
            else { w.weight = workWeight(w, pair.1) }
            return w
        }
        let ranked = items.indices.sorted { a, b in
            items[a].weight != items[b].weight ? items[a].weight > items[b].weight : (items[a].started ?? .distantPast) > (items[b].started ?? .distantPast)
        }
        for i in ranked.prefix(limit) { items[i].top = true }
        return items
    }

    /// 按事项分组：有要你接着办的那几组在前（按那几件的先后），再按最要紧的那件、事项原来的先后；不属于事项的归「其它」放最后；组内按时间。
    /// 今天有进度、却没有哪件工作归到它的事项也列一组（组头下面写一句它今天记了什么）
    static func workGroups(_ work: [DreamWork], today: [DreamMatterToday]) -> [DreamWorkGroup] {
        func byTime(_ a: DreamWork, _ b: DreamWork) -> Bool { (a.started ?? .distantPast) < (b.started ?? .distantPast) }
        var groups: [DreamWorkGroup] = []
        for m in today {
            let items = work.filter { $0.matter == m.id }.sorted(by: byTime)
            groups.append(DreamWorkGroup(matter: m.id, title: m.title, status: m.status, created: m.created, stage: m.stage, next: m.next,
                                         waitingOn: m.waitingOn, items: items, note: items.isEmpty ? m.change : nil))
        }
        // 归到了事项、但那件今天不在「有进展」里（少见）：照样按事项列一组
        for w in work where w.matter != nil && !groups.contains(where: { $0.matter == w.matter }) {
            groups.append(DreamWorkGroup(matter: w.matter, title: w.matterTitle ?? w.matter!, items: work.filter { $0.matter == w.matter }.sorted(by: byTime)))
        }
        let order = Dictionary(groups.enumerated().map { ($0.element.matter ?? "", $0.offset) }, uniquingKeysWith: { a, _ in a })
        groups.sort { a, b in
            // 有要你接着办的：按那几件在「要你接着办的」里的先后（读完上面一段往下看，先看到第 1 件那一组）
            let ta = a.items.compactMap(\.todo).min() ?? Int.max, tb = b.items.compactMap(\.todo).min() ?? Int.max
            if ta != tb { return ta < tb }
            let wa = a.items.map(\.weight).max() ?? -1, wb = b.items.map(\.weight).max() ?? -1
            if wa != wb { return wa > wb }
            return order[a.matter ?? ""] ?? 0 < order[b.matter ?? ""] ?? 0
        }
        let other = work.filter { $0.matter == nil }.sorted(by: byTime)
        if !other.isEmpty { groups.append(DreamWorkGroup(matter: nil, title: DreamReportLayout.otherGroup, items: other)) }
        return groups
    }

    /// 要你接着办的那句关键的话，模型没写时 TapKite 按记录给的：就是「为什么停了」，交回没办成的去掉卡片名，只留按了什么、为什么没成
    /// （「你在卡片「订这家酒店？」上点了「订这家」，没办成：满房了」→「点了「订这家」没办成：满房了」）
    static func keyLine(_ stop: String) -> String {
        guard let m = stop.firstMatch(of: #/点了「([^」]*)」，没办成：(.*)/#) else { return stop }
        return "点了「\(m.1)」没办成：\(m.2)"
    }

    /// 今天的关键变化，模型没写（或写成空话）时 TapKite 用的：当天最后一条有实际动作的进度；只去看了一眼的，写看到了什么；新记下、还没有进度的写一句
    static func fallbackChange(_ added: [MatterProgress], created: Bool) -> String {
        if let e = added.last(where: { !$0.isCheck }) { return whole(e.text) }
        if let e = added.last {
            let found = e.text.range(of: "）：").map { String(e.text[$0.upperBound...]) } ?? e.text
            return "去看了一眼：" + whole(found)
        }
        return created ? "新记下这件事" : "有进展"
    }

    /// 对话记录里那段正文（对话卡片上的那几句）：像早上同事跟你交代的两三句话——模型写的过了把关就用（DailyReport.say），
    /// 不然 TapKite 按事实拼（fallbackSay）。不念文件路径（卡片上有「打开日报」），不报读了几份、改了几条；带周报的多一句
    static func prose(_ r: DailyReport) -> String {
        var s = r.say ?? fallbackSay(r)
        if r.weekly != nil, !s.contains("周报") { s += "上周的情况我也理了一份周报。" }
        return s
    }

    /// 一到十用汉字（「三件事等你」），再多用数字
    static func count(_ n: Int) -> String {
        n == 2 ? "两" : (1...10).contains(n) ? ["一", "两", "三", "四", "五", "六", "七", "八", "九", "十"][n - 1] : "\(n) "
    }

    /// TapKite 按事实拼的那几句（模型没写、或者写的没过把关时用）：先说要你动手的（点名两三件，多的说还有几件在日报里），
    /// 再说最要紧的进展、还在等别人的；拦下的动作、没查到的用一句话带过。不用小标题、不用列表
    static func fallbackSay(_ r: DailyReport) -> String {
        var out: [String] = []
        let todo = r.todo
        if todo.count == 1, let t = todo.first {
            let point = (t.point.isEmpty ? keyLine(t.stopped) : t.point).trimmingCharacters(in: CharacterSet(charactersIn: "。 "))
            out.append("有一件事等你：「\(whole(t.title))」，\(whole(point))。")
        } else if todo.count > 1 {
            let named = todo.prefix(todo.count > 3 ? 2 : 3).map { "「\(whole($0.title))」" }
            let list = named.count > 1 && todo.count <= 3 ? named.dropLast().joined(separator: "、") + "和" + named.last! : named.joined(separator: "、")
            out.append("有\(count(todo.count))件事等你：\(list)" + (todo.count > 3 ? "，还有\(count(todo.count - 2))件在日报里" : "") + "。")
        }
        // 有人等你回话 / 动手的、别的项目里等你定的：各一句
        let asking = r.inbox.filter(\.waiting)
        if let f = asking.first {
            out.append("\(whole(f.who))在等你：\(whole(f.need).trimmingCharacters(in: CharacterSet(charactersIn: "。 ")))" + (asking.count > 1 ? "，另有\(count(asking.count - 1))条消息也等你回" : "") + "。")
        }
        let asks = r.projects.filter { !($0.asks ?? []).isEmpty }
        if let p = asks.first {
            out.append("「\(whole(p.name))」里有\(count(asks.reduce(0) { $0 + ($1.asks?.count ?? 0) }))件事等你定" + (asks.count > 1 ? "（\(asks.count) 个项目）" : "") + "。")
        }
        if let best = bestSentence(r) { out.append(best) }
        // 还在等别人的（要你接着办的里已经点过名的不重复）
        let named = Set(todo.prefix(3).map(\.title))
        let waiting = (r.today.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) } + r.tracking.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) })
            .filter { !named.contains($0.0) }
        if let w = waiting.first {
            out.append("「\(whole(w.0))」还在等" + ((w.1 ?? "").isEmpty ? "别人" : whole(w.1!)) + (waiting.count > 1 ? "，另有\(count(waiting.count - 1))件也在等" : "") + "。")
        }
        if out.isEmpty {
            out.append(r.tracking.isEmpty ? "都收尾了，没有要你动手的，也没有在跟的事。" : "今天没有要你动手的，在跟的\(count(r.tracking.count))件都没动。")
        }
        if !r.stats.blocked.isEmpty { out.append("有一步我没让它做，超出了整理该做的事，日报末尾写了是哪一步。") }
        else if !r.stats.outward.isEmpty { out.append("有一步可能碰到了整理以外的地方，日报末尾写着，你看一眼。") }
        else if let miss = r.checks.first(where: { !$0.ok }) { out.append("「\(whole(miss.title ?? miss.matter))」这次没查到最新情况。") }
        return out.joined()
    }

    /// 今天最要紧的进展，说成一句话（和开头关键几行里「今天最大的进展」是同一件）
    static func bestSentence(_ r: DailyReport) -> String? {
        func finished(_ m: DreamMatterToday) -> String {
            let w = r.work.first { $0.matter == m.id && $0.result != nil }
            return "「\(whole(m.title))」办完了" + ((w?.result ?? (m.change.isEmpty ? nil : m.change)).map { "：" + whole($0) } ?? "") + "。"
        }
        // 和 DreamReportText.biggest 一个先后：你今天动过手又办完了的事项 → 你自己做出结果的事 → 整理时核实到别人办完了的事项
        let ended = r.today.filter { $0.status == .done }
        if let m = ended.first(where: { m in r.work.contains { $0.matter == m.id } }) { return finished(m) }
        let done = r.work.filter { $0.result != nil && $0.todo == nil && $0.trivial != true }
        if let w = done.max(by: { $0.weight < $1.weight }), let res = w.result {
            return "今天最大的进展是「\(whole(w.title))」：\(whole(res))。"
        }
        if let m = ended.first { return finished(m) }
        if let m = r.today.first(where: { !$0.change.isEmpty }) { return "「\(line(m.title, 20))」：\(line(m.change, 40))。" }
        if let d = r.done.first(where: { $0.kind != .notTodo }) { return "「\(line(d.title, 20))」办完了。" }
        return nil
    }

    /// 模型写的那几句能不能直接给你看：没写、太长、句子太多、带路径 / 命令 / 对话 id / 内部说法 / 大段英文、用了列表或加粗、
    /// 寒暄或总结陈词、空话，都不用（返回原因，只进运行明细）
    static func sayProblem(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "没写" }
        if t.count > 160 { return "太长（\(t.count) 字）" }
        if let why = machineTalk(t) { return why }
        if t.components(separatedBy: "\n").contains(where: { l in
            let x = l.trimmingCharacters(in: .whitespaces)
            return x.hasPrefix("- ") || x.hasPrefix("* ") || x.hasPrefix("• ") || x.firstMatch(of: #/^\d+[.、]\s*/#) != nil
        }) || t.contains("**") { return "用了列表或加粗" }
        if let w = ["以上就是", "希望对你有帮助", "希望对您有帮助", "如有需要", "请随时", "总的来说", "总结一下", "您好", "早上好", "早安"].first(where: t.contains) {
            return "有寒暄或总结陈词（「\(w)」）"
        }
        if t.filter({ "。！？!?".contains($0) }).count > 5 { return "句子太多" }
        if DreamWorkStory.isVague(t) { return "是空话" }
        return nil
    }

    /// 给你看的字里不该有的「机器腔」：文件路径、命令、对话 id、整理内部的说法、大段英文（模型干活中途的自言自语）。返回原因
    static func machineTalk(_ t: String) -> String? {
        if t.firstMatch(of: #/~\/|\/tmp\/|\/Users\/|\.md\b|\.json\b|`|&&|\bcat\s|\bcd\s|\bgit\s|osascript/#) != nil { return "带了文件路径或命令" }
        if t.firstMatch(of: #/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-/#) != nil { return "带了对话 id" }
        if let w = sayInternalWords.first(where: t.contains) { return "带了内部说法（「\(w)」）" }
        if t.firstMatch(of: #/\b[CD]\d{1,2}\b/#) != nil { return "带了内部编号" }
        if t.firstMatch(of: #/[A-Za-z]+[\s,;:'’-]+[A-Za-z]+[\s,;:'’-]+[A-Za-z]+/#) != nil { return "有大段英文" }
        return nil
    }

    /// 说给你听的话里不该出现的整理内部说法（读了几份、改了几条、候选、技能草稿、证据、整理范围……）
    static let sayInternalWords = ["份对话", "条记忆", "候选", "技能草稿", "证据", "整理范围", "记忆文件", "摘录", "运行明细", "越界", "verdict", "pending"]

    /// 几件事揉成了一条：标题里两个以上顿号、末尾「等几件 / 等 N 件 / 等」
    static func mergedTitle(_ t: String) -> Bool {
        t.filter { $0 == "、" }.count >= 2 && t.firstMatch(of: #/等(几|\s*\d+\s*)?件?$/#) != nil
    }

    static func matterLine(_ d: MatterDelta) -> String {
        var p: [String] = []
        if !d.created.isEmpty { p.append("新建 \(d.created.count) 件") }
        if !d.updated.isEmpty { p.append("更新 \(d.updated.count) 件") }
        if !d.finished.isEmpty { p.append("办完 \(d.finished.count) 件") }
        if !d.removed.isEmpty { p.append("删了 \(d.removed.count) 件") }
        return p.isEmpty ? "没有改动" : p.joined(separator: "、")
    }

    static func memorySentence(_ s: DreamStats) -> String {
        switch (s.memories, s.candidates) {
        case (nil, _): return "记忆改了几条没数出来（找不到整理前的提交）"
        case (0?, 0): return "记忆没改"
        case (0?, let c): return "记了 \(c) 条候选，确认过的记忆没改"
        case (let n?, 0): return "改了 \(n) 条记忆"
        case (let n?, let c): return "改了 \(n) 条记忆、\(c) 条候选"
        }
    }

    // MARK: 运行说明（TapKite 自己数，不让模型报）

    /// `git diff --name-status -M <整理前> HEAD` → 改了几条记忆、几个文件
    static func memoryChanges(nameStatus: String) -> (memories: Int, files: Int) {
        let rows = memoryFiles(nameStatus: nameStatus)
        let memories = rows.filter { r in
            !(r.path.hasPrefix("cases/") || r.path.hasPrefix(nowPrefix) || r.path == "MEMORY.md" || r.path == "LEARNING.md") && r.path.hasSuffix(".md")
                && !(r.path as NSString).lastPathComponent.hasPrefix(".")
        }.count
        return (memories, rows.count)
    }

    /// 同上，一行一个文件（状态、路径；改名的按新名字）
    static func memoryFiles(nameStatus: String) -> [(status: String, path: String)] {
        nameStatus.split(separator: "\n").compactMap { row in
            let cols = row.split(separator: "\t").map(String.init)
            guard cols.count >= 2 else { return nil }
            return (cols[0], cols[cols.count - 1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        }
    }

    /// `git diff --unified=0 <整理前> HEAD -- LEARNING.md` → 动了几条候选（「- 名字：一句话」，增删改按名字去重）
    static func candidateChanges(learningDiff: String) -> Int {
        var names = Set<String>()
        for raw in learningDiff.split(separator: "\n") {
            guard let sign = raw.first, sign == "+" || sign == "-", !raw.hasPrefix("+++"), !raw.hasPrefix("---") else { continue }
            let body = raw.dropFirst().trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("- ") || body.hasPrefix("* ") else { continue }
            let name = body.dropFirst(2).split(whereSeparator: { $0 == "：" || $0 == ":" }).first?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { names.insert(name) }
        }
        return names.count
    }

    /// 同上，按条：每条候选是新进来的、改了的、还是去掉了的（LEARNING.md#<名字>）
    static func candidateFiles(learningDiff: String) -> [(status: String, path: String)] {
        var added: [String] = [], removed: [String] = []
        for raw in learningDiff.split(separator: "\n") {
            guard let sign = raw.first, sign == "+" || sign == "-", !raw.hasPrefix("+++"), !raw.hasPrefix("---") else { continue }
            let body = raw.dropFirst().trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("- ") || body.hasPrefix("* ") else { continue }
            let name = body.dropFirst(2).split(whereSeparator: { $0 == "：" || $0 == ":" }).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { continue }
            if sign == "+" { if !added.contains(name) { added.append(name) } } else if !removed.contains(name) { removed.append(name) }
        }
        return added.map { (removed.contains($0) ? "M" : "A", learningPrefix + $0) } + removed.filter { !added.contains($0) }.map { ("D", learningPrefix + $0) }
    }

    /// 候选在改动清单里的写法：LEARNING.md#<名字>
    static let learningPrefix = "LEARNING.md#"

    /// 记忆的改动，按 git 差异核对：每个改过的记忆文件、每条候选都有一条。模型交回的按文件名 / 候选名对上（依据的对话：摘录编号 → 那份对话）；
    /// 漏了的 TapKite 补：改了什么按差异写（新记 / 更新 / 删除 / 进了候选），为什么、来自哪次从这一轮写的证据文件里取（你的原话、对话 id），
    /// 都没有就是「没有说明原因」；为什么写成空话（「根据对话更新」）的当没写。候选去掉、同名的记忆文件新建的合成一条「从候选升上来」；
    /// 差异里没有的（多报的）丢掉。补了什么、丢了什么记进 notes
    static func memoryLines(_ given: [DreamMemoryLine], convs: [[String]], files: [(status: String, path: String)], fresh: [ConversationRecord],
                            record: (UUID) -> ConversationRecord?, exists: (UUID) -> Bool, dir: URL = AgentMemory.memoryDir,
                            tidied: [TidyResult] = [], adopted: [String] = [], notes: inout [String]) -> [DreamMemoryLine] {
        func stem(_ f: String) -> String { ((f as NSString).lastPathComponent as NSString).deletingPathExtension }
        // 这一轮收短了的（不是现状）：文件 → 从多少字到多少字
        let shortened = Dictionary(tidied.filter { $0.state == .done && !$0.target.isNow }.map { ($0.target.file, $0) }, uniquingKeysWith: { a, _ in a })
        // 现状（now/）不是记忆：不在「记忆的改动」里一条条讲
        let memFiles = files.filter { f in
            f.path.hasSuffix(".md") && !f.path.hasPrefix("cases/") && !f.path.hasPrefix(nowPrefix) && f.path != "MEMORY.md" && f.path != "LEARNING.md"
                && !(f.path as NSString).lastPathComponent.hasPrefix(".") && !f.path.hasPrefix(learningPrefix)
        }
        let cands = files.filter { $0.path.hasPrefix(learningPrefix) }.map { (status: $0.status, name: String($0.path.dropFirst(learningPrefix.count))) }
        let cases = files.filter { $0.path.hasPrefix("cases/") && !$0.status.hasPrefix("D") }.map(\.path)
        var used = Set<Int>()
        func model(_ match: (DreamMemoryLine) -> Bool) -> (line: DreamMemoryLine, convs: [String])? {
            guard let i = given.indices.first(where: { !used.contains($0) && match(given[$0]) }) else { return nil }
            used.insert(i)
            return (given[i], i < convs.count ? convs[i] : [])
        }
        /// 同一个文件模型交回了几条（收短一条、又补了两句一条）：合成一条，改了什么、为什么都接在一起，不把后面的当成多报的丢掉
        func models(_ match: (DreamMemoryLine) -> Bool) -> (line: DreamMemoryLine, convs: [String])? {
            guard var first = model(match) else { return nil }
            while let more = model(match) {
                func join(_ a: String, _ b: String) -> String {
                    let x = a.trimmingCharacters(in: .whitespacesAndNewlines), y = b.trimmingCharacters(in: .whitespacesAndNewlines)
                    if y.isEmpty || x.contains(y) { return x }
                    return x.isEmpty ? y : x.trimmingCharacters(in: CharacterSet(charactersIn: "。；;")) + "；" + y
                }
                first.line.what = join(first.line.what, more.line.what)
                first.line.why = join(first.line.why, more.line.why)
                if first.line.change.trimmingCharacters(in: .whitespaces).isEmpty { first.line.change = more.line.change }
                for c in more.convs where !first.convs.contains(c) { first.convs.append(c) }
            }
            return first
        }
        /// own：这处改动是 TapKite 自己让做的（收短、去掉已经采用成技能的候选），原因 TapKite 说得清——模型没写为什么、没写来自哪次对话都不算漏
        func fill(_ l: inout DreamMemoryLine, _ g: (line: DreamMemoryLine, convs: [String])?, name: String, label: String, own: String? = nil) {
            l.evidence = cases.first { stem($0) == name || stem($0).hasSuffix("-" + name) }
            let text = l.evidence.flatMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) } ?? ""
            var gaps: [String] = []
            let why = g?.line.why.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !why.isEmpty, !DreamWorkStory.isVague(why), !why.hasPrefix("根据对话"), !why.hasPrefix("根据最近") { l.why = whole(why) }
            else if let t = shortened[l.file] {
                // 收短的不是哪次对话的事：原因 TapKite 自己说得清，不算漏写
                l.why = "写到 \(t.target.chars) 字了，里面混着进度和被后来取代的说法"
                return
            } else if let own {
                l.why = own
                return
            } else {
                l.why = evidenceQuote(text).map { "你说「\(quote($0))」" } ?? ""
                if g != nil { gaps.append(why.isEmpty ? "为什么" : "为什么（写成了空话）") }
            }
            var ids: [UUID] = []
            for raw in g?.convs ?? [] { if let k = digestIndex(raw, count: fresh.count), !ids.contains(fresh[k].id) { ids.append(fresh[k].id) } }
            if ids.isEmpty {
                if g != nil, own == nil, shortened[l.file] == nil { gaps.append("来自哪次对话") }
                for m in text.matches(of: #/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/#) {
                    if let id = UUID(uuidString: String(m.0)), !ids.contains(id) { ids.append(id) }
                }
            }
            for id in ids {
                if let c = record(id) { l.conversations.append(convRef(c, exists: exists(id))) } else { l.goneConversations += 1 }
            }
            let who = "记忆的改动：" + label + (label.hasSuffix("」") ? "" : " ")
            if g == nil { notes.append(who + "整理时没交代，按改动" + (l.evidence == nil ? "补了一条（没有证据文件，没有说明原因）" : "和证据文件补了一条")) }
            else if !gaps.isEmpty { notes.append(who + "没写" + gaps.joined(separator: "、") + (l.evidence == nil ? "，也没有证据文件" : "，从证据文件里补了")) }
        }
        var out: [DreamMemoryLine] = []
        // 从候选升上来的：候选那一行删了、同一轮新记了一条记忆，两边对得上——文件名就是候选的名字，或者新文件 frontmatter 里的 name 是它
        // （候选的名字是中文、文件名是英文短名时只能靠 name 认；以前认不出，日报里多出一行「候选去掉了…为什么：没有说明原因」）
        let gone = Set(cands.filter { $0.status.hasPrefix("D") }.map(\.name))
        var promoted = Set<String>(), promotedCands = Set<String>()
        for f in memFiles where f.status.hasPrefix("A") {
            let name = stem(f.path)
            let declared = memoryName(dir.appendingPathComponent(f.path))
            if let c = [name, declared ?? ""].first(where: gone.contains) { promoted.insert(name); promotedCands.insert(c) }
        }
        for f in memFiles {
            let name = stem(f.path)
            let g = models { $0.file == f.path || f.path.hasSuffix("/" + $0.file) || $0.file == name }
            let verb = promoted.contains(name) ? "从候选升上来" : f.status.hasPrefix("A") ? "新记" : f.status.hasPrefix("D") ? "删除" : "更新"
            let said = g?.line.change.trimmingCharacters(in: .whitespaces) ?? ""
            var l = DreamMemoryLine(file: f.path, change: said.isEmpty || said == "改了" || promoted.contains(name) ? verb : said, what: g?.line.what ?? "", why: "")
            if let t = shortened[f.path], !f.status.hasPrefix("A"), !f.status.hasPrefix("D") {
                l.change = tidyVerb
                let size = "从 \(t.target.chars) 字收到 \(t.chars) 字"
                // 字数 TapKite 数过了写在后面：模型自己估的那半句（「7728 字收到约 2500 字：」）去掉，不然一句里两个对不上的数
                l.what = l.what.replacing(#/^\s*(?:从\s*)?(?:约\s*)?\d+\s*字(?:收|缩|减|压)短?到了?\s*(?:约|大约|大概)?\s*\d+\s*字(?:以内|左右)?\s*[：:，,；;。]?\s*/#, with: "")
                l.what = l.what.isEmpty ? size + "：进度挪去了现状，过时和重复的删了" : whole(l.what) + "（\(size)）"
            }
            l.title = memoryTitle(dir.appendingPathComponent(f.path)) ?? ""
            fill(&l, g, name: name, label: f.path)
            out.append(l)
        }
        for c in cands where !(c.status.hasPrefix("D") && promotedCands.contains(c.name)) {
            var g = model { $0.file == c.name || $0.file == c.name + ".md" || ($0.change.contains("候选") && $0.file.hasPrefix(c.name)) }
            // 已经采用成技能、TapKite 让去掉的那几行：原因不用模型交代
            let own = c.status.hasPrefix("D") && adopted.contains(c.name) ? "已经采用成技能了，候选里不用再留" : nil
            // 模型把几条候选合成一条交代在「LEARNING.md」名下的：按里面提到的名字认，一条能管好几条候选（只取它的为什么）
            if g == nil, let i = given.indices.first(where: { stem(given[$0].file) == "LEARNING" && (given[$0].what + given[$0].why).contains(c.name) }) {
                used.insert(i)
                if own == nil { g = (DreamMemoryLine(file: c.name, change: "", what: "", why: given[i].why), i < convs.count ? convs[i] : []) }
            }
            let verb = c.status.hasPrefix("A") ? "进了候选" : c.status.hasPrefix("D") ? "候选去掉了" : "候选改了"
            var l = DreamMemoryLine(file: c.name, change: verb, what: g?.line.what ?? "", why: "", title: c.name, candidate: true)
            if l.what.isEmpty { l.what = candidateText(dir, c.name) ?? "" }
            fill(&l, g, name: c.name, label: "候选「\(c.name)」", own: own)
            out.append(l)
        }
        for (i, g) in given.enumerated() where !used.contains(i) {
            notes.append("记忆的改动：交回了「\(g.file)」的一条，这一轮的改动里没有它，没用上")
        }
        return out
    }

    /// 日报「记忆的改动」→ 来源账本的补记：账本的键（mem:<文件> / cand:<名字>）→ 依据的那几次对话（记录后来不在了的也记，页面上如实说）
    static func ledgerBasis(_ lines: [DreamMemoryLine]) -> [String: [MemorySourceBasis]] {
        var out: [String: [MemorySourceBasis]] = [:]
        for m in lines where !m.conversations.isEmpty {
            out[(m.candidate ? "cand:" : "mem:") + m.file] = m.conversations.map { MemorySourceBasis(conversation: $0.id, at: $0.started, excerpt: $0.opening) }
        }
        return out
    }

    /// 记忆文件 frontmatter 里的 description（没有就 name）
    static func memoryTitle(_ url: URL) -> String? {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var name: String?
        for row in text.split(separator: "\n").prefix(12) {
            if row.hasPrefix("description:") { let t = row.dropFirst(12).trimmingCharacters(in: .whitespaces); if !t.isEmpty { return t } }
            if row.hasPrefix("name:") { name = row.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        }
        return name
    }

    /// 记忆文件 frontmatter 里的 name（候选升成正式记忆时，候选的名字写在这里）
    static func memoryName(_ url: URL) -> String? {
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        for row in text.split(separator: "\n").prefix(12) where row.hasPrefix("name:") {
            let t = row.dropFirst(5).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        return nil
    }

    /// LEARNING.md 里那条候选「- 名字：一句话」的那一句
    static func candidateText(_ dir: URL, _ name: String) -> String? {
        let text = (try? String(contentsOf: dir.appendingPathComponent("LEARNING.md"), encoding: .utf8)) ?? ""
        for row in text.split(separator: "\n") {
            let b = row.trimmingCharacters(in: .whitespaces)
            guard b.hasPrefix("- ") || b.hasPrefix("* ") else { continue }
            let parts = b.dropFirst(2).split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == name { return whole(String(parts[1])) }
        }
        return nil
    }

    /// 证据文件里你的原话：「用户说「…」」「原话：「…」」里的那一句
    static func evidenceQuote(_ text: String) -> String? {
        text.firstMatch(of: #/(?:说|原话)[：:]?\s*「([^」]{2,})」/#).map { String($0.1) }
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

    static func draftChanges(before: [String: Date], after: [String: Date]) -> (new: [String], updated: [String]) {
        let new = after.keys.filter { before[$0] == nil }.sorted()
        let updated = after.keys.filter { k in before[k].map { after[k]! > $0 } ?? false }.sorted()
        return (new, updated)
    }

    /// 草稿 SKILL.md 开头 frontmatter 里的 description（卡片上「采用以后…」那句的兜底）
    static func draftDescription(_ name: String) -> String {
        let text = (try? String(contentsOf: AgentMemory.draftsDir.appendingPathComponent(name).appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? ""
        for row in text.split(separator: "\n").prefix(20) where row.hasPrefix("description:") {
            return row.dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    /// 「这一轮整理」那张卡：提交号、改了几个文件，「整轮撤销」交回同一个会话（只撤这一轮的提交，之后别的改动不动）。
    /// 记忆没改、也没新建草稿的不出；counted = false（找不到整理前的提交）也不出：撤不回去
    static func undoCard(base: String, head: String, files: Int, newDrafts: [String], counted: Bool) -> String? {
        guard counted, files > 0 || !newDrafts.isEmpty else { return nil }
        var say = files > 0 ? "撤销这次后台整理：在 \(AgentMemory.displayRoot)/memory 里 git revert --no-edit \(base)..\(head)（只撤这一轮的提交，不要 reset）" : "撤销这次后台整理"
        if !newDrafts.isEmpty { say += (files > 0 ? "，并" : "：") + "删掉这次新建的技能草稿 " + newDrafts.joined(separator: "、") + "（\(AgentMemory.displayRoot)/skills/_drafts 下）" }
        // 给人看的说改了什么、点了会怎样；提交号只在交给 Agent 的那句话里（卡片上念提交号是机器腔）
        let drafts = newDrafts.isEmpty ? "" : "新建了技能草稿「" + newDrafts.joined(separator: "」「") + "」"
        let row: [String: Any] = ["title": files > 0 ? "这一轮改了 \(files) 个记忆文件" + (drafts.isEmpty ? "" : "，" + drafts) : drafts,
                                  "sub": "点「整轮撤销」退回整理前的样子，只撤这一轮"]
        let card: [String: Any] = [
            "id": "dream-undo", "type": "object", "title": "这一轮整理", "icon": "arrow.uturn.backward",
            "rows": [row],
            "actions": [["title": "整轮撤销", "do": "agent", "style": "tertiary", "say": say, "busy": "撤销中…", "done": "已撤销"]],
        ]
        return DreamReportCards.block(card)
    }

    /// 对话记录最后那一行：读了几份、改了几条、事项、核实、草稿、有没有对外的动作；有没有证据的记忆，后面再说一句在哪能看到
    static func runLine(_ s: DreamStats) -> String {
        var parts = [s.digests > 0 ? "这次整理读了 \(s.digests) 份对话" : "这次整理没有新对话", memorySentence(s)]
        var m: [String] = []
        if s.mattersCreated > 0 { m.append("新建 \(s.mattersCreated) 件") }
        if s.mattersUpdated > 0 { m.append("更新 \(s.mattersUpdated) 件") }
        parts.append(m.isEmpty ? "事项没改" : "事项" + m.joined(separator: "、"))
        parts.append("核实了 \(s.checks) 件" + (s.looks.isEmpty ? "" : "（查看了 \(s.looks.count) 处）"))
        parts.append(s.drafts.isEmpty ? "没写技能草稿" : "写了 \(s.drafts.count) 个技能草稿")
        if s.outward.isEmpty {
            parts.append("没有对外做任何动作")
        } else {
            parts.append("有 \(s.outward.count) 个动作可能对外或超出整理范围：" + s.outward.prefix(3).joined(separator: "；") + (s.outward.count > 3 ? "……" : ""))
        }
        if !s.blocked.isEmpty { parts.append("拦下了 \(s.blocked.count) 个超出范围的动作") }
        let line = parts.joined(separator: "，") + "。"
        return s.unevidenced > 0 ? line + "另有 \(s.unevidenced) 条记忆没有证据，在设置的记忆页里能看到。" : line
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
        st.carry = Self.undismissing(st.carry ?? [:], id)
        state = st
        return true
    }

    /// 撤销「不用了」的记账：只去掉点「不用了」的时间，别的照旧。这条记账要是已经作废了（之后有了新进展，见 isCurrent），
    /// 去不去掉都一样会再列出来；没点过「不用了」的不动
    static func undismissing(_ marks: [String: CarryMark], _ id: UUID) -> [String: CarryMark] {
        var out = marks
        let k = id.uuidString
        guard var m = out[k], m.dismissed != nil else { return out }
        m.dismissed = nil
        out[k] = m
        return out
    }
}
