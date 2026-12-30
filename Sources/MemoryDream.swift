import Cocoa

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
    private weak var currentAccess: DreamRunAccess?
    var manualHistoryPaused: Bool {
        guard running, let access = currentAccess else { return false }
        return access.manual && !access.keepHistory
    }
    /// 尚在等待扫描或预检的轮次。取消后迟到的回调不能释放新一轮的运行标志。
    private var waiting: DreamRunAccess?
    private var active: DreamRound?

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
        let access = DreamRunAccess(manual: manual, keepHistory: Settings.shared.keepHistory)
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
    private func proceed(_ access: DreamRunAccess, catchUp: Bool, now: Date, external: AgentActivity?) {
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
        if DreamRunRules.tellsBlock(reason, manual: manual, last: last, day: state.attempts?.day) {
            notify("后台整理：\(reason)")
        }
    }

    // MARK: 一轮会话

    /// 创建会话也是异步的。回到主线程后，发送前用当前设置核对整份摘录。
    func sendIfAllowed(_ external: AgentActivity?, manual: Bool, send: () -> Void) -> Bool {
        guard DreamRunRules.maySend(external, manual: manual, canRunAutomatic: canRunAutomatic, config: AgentSessionsConfig.load) else { return false }
        send()
        return true
    }

    /// 已发出的内容无法收回。这里只停止后续工作，不把被撤销的一轮当成失败重试。
    private func permitted(_ access: DreamRunAccess) -> Bool {
        guard !access.revoked else { return false }
        if !Settings.shared.keepHistory { access.keepHistory = false }
        switch DreamRunRules.review(manual: access.manual, canRunAutomatic: canRunAutomatic, scanning: access.scanning, activity: access.activity,
                                    config: AgentSessionsConfig.load) {
        case .allowed: break
        case .rescoped(let current): access.scanning = current
        case .revoked: revoke(access)
        }
        return !access.revoked
    }

    private func revoke(_ access: DreamRunAccess) {
        guard !access.revoked else { return }
        // 先使本轮失效，再通知。快速重新勾选或重复通知不会复活它，也不会重复提示。
        access.revoked = true
        access.stopObserving()
        access.scanProgress?.cancel()
        if let a = active, a.access === access { a.discardExcerpt() }
        if access.manual {
            manualRunStoppedForScope = true
            notify(DreamRunAccess.scopeChanged)
        }
    }

    private func observeAccess(_ access: DreamRunAccess) {
        // 设置变更在主线程立即处理；其它线程的通知不跨线程读取设置或操作会话。
        for name in [UserDefaults.didChangeNotification, AgentSessionsConfig.changed] {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self, weak access] _ in
                let review = {
                    guard let self, let access, !access.observers.isEmpty, !self.permitted(access) else { return }
                    if self.waiting === access {
                        self.waiting = nil
                        self.running = false
                    } else if let a = self.active, a.access === access, a.isWatching {
                        a.stop(why: access.stopReason)
                    }
                }
                if Thread.isMainThread { review() } else { DispatchQueue.main.async(execute: review) }
            }
            access.observers.append(token)
        }
    }

    private func startSession(_ plan: DreamRoundPlan, agent: RewriteAgent, preferred: RewriteAgent, access: DreamRunAccess, catchUp: Bool) {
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
        let host = DreamRound.Host(
            budget: { [weak self] in self?.budget ?? DreamBudget() },
            permitted: { [weak self] in self?.permitted(access) ?? false },
            revoke: { [weak self] in self?.revoke(access) },
            send: { [weak self] in self?.sendIfAllowed(plan.external, manual: manual, send: $0) ?? false },
            started: { [weak self] in self?.markCatchUp(catchUp, now: plan.now) },
            finish: { [weak self] in self?.finish($0, why: $1, blocked: $2) })
        let a = DreamRound(plan: plan, stamp: stamp, dir: dir, agent: agent, access: access,
                           scope: DreamRound.scope(privateDirectory: privateDirectory, offLimits: DreamProjectRules.projectOffLimits(AgentSessionsConfig.load(), skipped: plan.external?.skipped.map(\.root) ?? [],
                                                                                                                                     matters: plan.matters)), now: Date(), host: host)
        a.catchUp = catchUp
        a.preferred = preferred
        active = a
        a.snapshot()
        Log.info("后台整理：开始（\(plan.fresh.count) 份新对话，没办完的细看 \(plan.reviewed.count) 件、按记录列 \(plan.overflow.count) 件，"
                 + "要核实的事项 \(plan.due.count) 件，\(agent.displayName)，材料在 \(dir.path)）")
        // 上面的 git 调用会转动主线程的 RunLoop，期间可能关掉自动整理或缩小项目范围。
        guard permitted(access) else { finish(a, why: access.stopReason); return }
        a.startWatching()
        let keep = access.keepHistory
        a.keepSession = keep
        openSession(agent, privateDirectory, keep) { [weak self, weak a] r in
            guard let self, let a, !a.done else {
                if case .success(let s) = r { s.closeDream(kept: keep) }
                return
            }
            a.opened(r, all: all, skip: Self.skipApps)
        }
    }

    private func finish(_ a: DreamRound, why: String, blocked: String? = nil) {
        guard !a.done, active === a else { return }
        active = nil
        // 收尾全做完（提交、日报落盘、记账）才算不在跑：中途跑 git 会转 run loop，早早标成不在跑的话页面读到一半的东西，定时那一下也可能再开一轮
        defer { running = false }
        a.end()
        let matters = MatterStore.shared
        let sid = a.session?.id
        let handed = a.scope.isAllowed(a.outputFile.path) ? DreamHandback.parse(try? String(contentsOf: a.outputFile, encoding: .utf8)) : nil
        let delivered = handed?.delivered == true
        let why = DreamFinishRules.ending(why, delivered: delivered, said: a.text)
        guard permitted(a.access), DreamFinishRules.succeeded(why, delivered: delivered) else {
            // 没正常结束：不出日报、不弹出来。它已经改了的留着（各自有证据，下一轮接着整理），提交了好退回
            AgentMemory.commit("后台整理 \(a.stamp)：没正常结束，留下的改动")
            matters.writeIndex()
            matters.commit("后台整理 \(a.stamp)：没正常结束，留下的改动")
            let head = AgentMemory.git("rev-parse", "--short", "HEAD").out
            a.discard(head: head, blocked: blocked != nil)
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
        let repairs = DreamInspector.repairMatters(before: a.before, fresh: a.plan.fresh, store: matters)
        // checks 里有的记下今天核实过（frontmatter 的 checked）：没看到变化的不往进度里加，靠它下一轮才不会再看一遍
        DreamInspector.markChecked(handed?.checks.map(\.matter) ?? [], today: DreamDates.day(a.plan.now), store: matters)
        let after = matters.snapshot()
        let m = DreamInspector.measure(stamp: a.stamp, base: a.base, drafts: a.drafts, before: a.before, after: after, matters: matters,
                             uses: a.uses, scope: a.scope, digests: a.written, earlier: a.earlier)
        // measure 会运行 git 并处理主线程事件。范围收窄后不再读取这轮输出。
        guard permitted(a.access) else { a.discard(head: m.head, blocked: blocked != nil); return }
        let output = try? String(contentsOf: a.outputFile, encoding: .utf8)
        guard let done = conclude(plan: a.plan, output: output, before: a.before, after: after, stats: m.stats, memoryFiles: m.memoryFiles,
                                  drafts: m.drafts, undo: m.undo, session: sid, agent: a.agent, access: a.access, repairs: repairs + a.nudgeNotes,
                                  remarks: DreamRunRules.switchRemark(used: a.agent, preferred: a.preferred).map { [$0] } ?? [], catchUp: a.catchUp) else {
            a.discard(head: m.head, blocked: blocked != nil)
            return
        }
        // 账本里这一轮写下的那几条补记「依据的对话」（记忆页的来源一行：后台整理 · 依据哪次对话，能点开）
        MemorySourceHooks.dreamDidEnd(sid, done.record, a.base.isEmpty ? nil : a.base, m.head.isEmpty ? nil : m.head, done.basis)
        a.session?.closeDream(kept: a.keepSession, recorded: done.record != nil)
        if done.record == nil { a.discardMaterials() }
        Log.info("后台整理：结束（\(why)）")
    }

    /// 没开会话的那种：只按事项文件写一份「这几件现在什么情况」
    private func concludeWithoutAgent(_ plan: DreamRoundPlan, access: DreamRunAccess, catchUp: Bool) -> Bool {
        let m = MatterStore.shared.snapshot()
        return conclude(plan: plan, output: nil, before: m, after: m, stats: DreamStats(memories: 0), memoryFiles: [], drafts: [:], undo: nil,
                     session: nil, agent: nil, access: access, withoutAgent: true, catchUp: catchUp) != nil
    }

    /// 收尾（正常结束、或者不用开会话的）：算日报、落盘、存对话记录、记账（deliver），打开或等用户回来。
    /// 返回存下的对话记录 id、每条记忆依据的对话（给来源账本补记）
    private func conclude(plan: DreamRoundPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                          memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                          agent: RewriteAgent?, access: DreamRunAccess, withoutAgent: Bool = false, repairs: [String] = [],
                          remarks: [String] = [], catchUp: Bool) -> (record: UUID?, basis: [String: [MemorySourceBasis]])? {
        // 状态现读：整理期间用户可能点过「不用了」
        guard let d = try? DreamPublisher.deliver(plan: plan, output: output, before: before, after: after, stats: stats, memoryFiles: memoryFiles, drafts: drafts,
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
