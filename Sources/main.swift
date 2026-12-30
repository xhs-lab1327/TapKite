// main.swift — 应用入口与菜单栏
import Cocoa
import Combine

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let shared = AppController()
    private var statusItem: NSStatusItem!
    private var serviceWatch: AnyCancellable?
    private var accessTimer: Timer?
    private var updatingGestures = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let updated = UpdateRelaunch.take()
        let background = updated || WorkspaceLaunch.isBackground(NSAppleEventManager.shared().currentAppleEvent)
        let managedSetup = WorkspaceLaunch.managesServiceSetup()
        ACPRewriter.allowsAutomaticInstall = !managedSetup
        WorkspaceAppearance.saved.apply(save: false)
        installMainMenu()
        Log.info("==== TapKite 启动 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "") · \(ProcessInfo.processInfo.operatingSystemVersionString) · AX=\(AX.isTrusted)")
        AppCatalog.shared.reload { Log.info("应用目录：\(AppCatalog.shared.entries.count) 个") }
        AppWiring.connect(applyEnabled: { AppController.shared.applyEnabled() })
        Coordinator.shared.setup()
        ComposerHotkeyMonitor.shared.onFire = { Coordinator.shared.note.summonComposer() }
        ComposerHotkeyMonitor.shared.onTap = { Coordinator.shared.note.composerHotkeyTapped() }
        HUDController.shared.prewarm()
        MicBubble.shared.prewarm()
        MicBubble.shared.onTap = { Coordinator.shared.voice.toggleDictationFromBubble() }
        // 改写后端：通过 ACP 调用 Codex / Claude Code（订阅登录），启动时预热常驻进程
        VoiceRouter.shared.rewriteHandler = { text, instruction, completion in
            let agent = AIAgentSelector.effective
            ACPRewriter.shared.rewrite(text: text, instruction: instruction, agent: agent, timeout: 30,
                                       onPartial: { partial in HUDController.shared.update(transcript: partial) },
                                       completion: completion)
        }
        // AI 卡片：先编好画布沙盒的规则表；起给 Agent 的本地工具（画布预检，只听本机），之后新建的 Agent 会话都接上它
        AICanvasSandbox.prepare()
        let mcp = TapKiteMCPServer.shared
        mcp.log = { Log.info("[MCP] " + $0) }
        // 说一句话建定时 / 条件任务（见 TaskTools）：Agent 用这几个工具提出，建、改、删先在发起的那张卡上让用户确认
        TaskTools.shared.caller = { Coordinator.shared.taskToolCaller(mcpKey: $0) }
        mcp.setExtraTools(TapKiteMCPExtraTools(specs: TaskTools.toolSpecs, instructions: TaskTools.mcpInstructions) { name, args, key, done in
            TaskTools.shared.call(name, arguments: args, key: key) { done($0.mcp) }
        })
        if mcp.start() {
            ACPRewriter.extraAllowedTools = TaskTools.claudeToolNames
            AgentSession.tapkiteToolTitle = TaskTools.displayTitle
            ACPRewriter.agentMCP = (entry: { mcp.mcpServerEntry(for: $0) }, revoke: { mcp.revoke($0) },
                                    guide: TapKiteMCPServer.agentGuide + "\n\n" + TaskTools.agentGuide)
        }
        if managedSetup { prefs.refreshAgent() }
        else { prefs.warmExistingService() }
        // 预热、显式准备与重新检查都要等当前后端就绪。升级用户同样先检查再采集。
        Coordinator.shared.prepareAIGesture = {
            let window = SettingsWindowController.shared
            guard !window.model.canUseCurrentService else { return true }
            window.show(page: .ai)
            window.model.refreshAgent()
            return false
        }
        Coordinator.shared.currentAIService = { [prefs] in prefs.canUseCurrentService ? prefs.service.agent : nil }
        // 相同服务的就绪状态重复发布不打断手势。重查、失效或切换时立刻撤销旧手势。
        serviceWatch = prefs.$service.map { $0.phase == .ready ? $0.agent : nil }
            .removeDuplicates().dropFirst().sink { Coordinator.shared.aiServiceChanged(to: $0) }
        // 后台整理记忆：每天空闲时跑一轮（见 MemoryDream）。日报那份对话记录：用户回来时走「最近对话」那条路打开——
        // 没开着就照记录重新打开、弹到屏幕下方手边、钉住（不会 1 分钟后自己收走），开着就拿到手边
        MemoryDream.shared.isBusy = { Coordinator.shared.conversations.hasRunningAgent }
        MemoryDream.shared.openReport = { Coordinator.shared.openConversation($0) }
        // 那一天一直没做成、手动整理没做成、日报存不成对话记录时说的一句：在胶囊架下面多停一会儿
        MemoryDream.shared.notify = { AnswerPanel.shared.shelf.notice($0, display: nil, duration: 8) }
        // 错过钟点后回来补跑、跑完你正在用电脑：那份汇报照自动任务的结果那样放回右上角（刚做完没看，圆点琥珀），不弹到手边；
        // 你点开看过（seen）或者已经关掉了（不在胶囊架上了）就不再弹
        MemoryDream.shared.presentOnShelf = { Coordinator.shared.conversations.presentBackgroundResult($0) }
        MemoryDream.shared.existingTasks = {
            let cal = TaskStore.shared.clock.calendar
            return TaskStore.shared.tasks.filter { $0.def.enabled }.map { ($0.def.summary ?? $0.def.utterance) + "（" + $0.def.trigger.summary(calendar: cal) + "）" }
        }
        MemoryDream.shared.reportSeen = { id in
            guard let s = AnswerPanel.shared.shelf.convs.first(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else { return true }
            return !s.restoring && s.seen      // 还在接回会话时 seen 还没按「刚做完没看」定下来
        }
        MemoryDream.shared.canRunAutomatic = { WorkspaceLaunch.permitsAutomaticReport() }
        MemoryDream.shared.start()
        // 来源账本（见 MemorySources）：每个 Agent 会话的每一轮什么时候开始 / 停下、用过的工具由会话自己报；
        // 后台整理、自动任务经 MemorySourceHooks 报是谁开的、什么时候收尾；一轮停下后看一眼记忆目录，有变化就记账、提交 git。
        // 放在后台整理启动之后：两边启动时都会补 .gitignore，错开
        let sources = MemorySources.shared
        sources.excerpt = { id in History.shared.conversation(id)?.turns.last { $0.role == .user }?.text }
        AgentSession.monitor = { sid, activity in
            switch activity {
            case .running(let on, let at): sources.activity(session: sid, running: on, at: at)
            case .tool(let title, let detail): sources.tool(session: sid, title: title, detail: detail)
            }
        }
        MemorySourceHooks.describe = { sources.describe(session: $0, origin: $1, waitForSettle: $2) }
        MemorySourceHooks.settle = { sources.settle(session: $0, conversation: $1) }
        MemorySourceHooks.dreamWillStart = { sources.dreamWillStart() }
        MemorySourceHooks.dreamDidEnd = { sources.dreamDidEnd(session: $0, conversation: $1, base: $2, head: $3, basis: $4) }
        sources.start()
        // 定时 / 条件任务（见 TaskScheduler）：到点了一次跑一个，后台整理在跑就等；跑完的结果放回右上角。
        // 用户自己的对话在跑不用等：任务用的是另一条后台连接，两边互不耽搁——等的话一条对话跑得久，到点的提醒就一直出不来
        // （手动「现在跑一次」本来就不等）。后台整理反过来也等任务跑完（两个都是无人值守的会话、共用那条后台连接，不同时跑）
        TaskScheduler.shared.isBusy = { MemoryDream.shared.running }
        UnattendedRun.shared.notify = { AnswerPanel.shared.shelf.notice($0, display: nil, duration: 8) }
        UnattendedRun.shared.present = { Coordinator.shared.conversations.presentBackgroundResult($0, bundleID: Bundle.main.bundleIdentifier) }
        UnattendedRun.shared.holdConversation = { Coordinator.shared.holdForTaskRound($0) }
        // 去向是「发回建它的那份对话」的任务：查到的东西交给那份对话（开着的在它上面发，没开着的照记录重开）
        UnattendedRun.shared.deliver = { record, e in
            switch RecordDriver.shared.event(RecordEvent(question: e.question, prompt: e.prompt, interject: e.busy == .interject), to: record) {
            case .round: return .round
            case .interjected: return .interjected
            case .queued: return .queued
            case .reopened: return .reopened
            case .refused(let why): return .refused(why)
            }
        }
        // 只凭对话记录显示的地方（设置里的日报 / 周报）让那份对话在后台接着办：以圆点待在右上角（见 RecordDriver）
        RecordConversations.driver = RecordDriver.start(host: Coordinator.shared.conversations.records)
        let dreamBusy = MemoryDream.shared.isBusy
        MemoryDream.shared.isBusy = { dreamBusy() || TaskScheduler.shared.isRunning }
        MemoryDream.skipApps.insert(UnattendedRun.appName)
        // 条件任务：探针按各自的间隔在本机跑，命中了（过了筛选）交给调度器；这条正在跑就先不探；探针坏了排一轮让 Agent 修（结果放回右上角）
        let watcher = TaskWatcher(store: .shared, isRunning: { TaskScheduler.shared.current?.taskID == $0 }, present: { UnattendedRun.shared.present($0) })
        watcher.requestRepair = { TaskScheduler.shared.repairProbe($0, error: $1) }
        TaskScheduler.shared.watcher = watcher
        TaskScheduler.shared.start()
        // 卡片上 TapKite 自己办的按钮（do: open 到 tapkite://… 的地址，见 AICardLinks）：每种地址在这里登记一段「怎么办、结果是什么」，
        // 谁画的卡片（对话卡片、设置页）点了都交到这里，按报回的结果改那一行：办成（一句结果；了结这件的那一行变淡划掉，可带撤销地址）/
        // 没办成（原因写在行里，还能再点）/ 只是去了别处（这一行不变）。按登记的先后认；不认识的地址卡片上写「不认识这个按钮」
        let links = AICardLinks.shared
        // 汇报卡的「去拍板」「接着聊」「打开对话」、日报里每件的对话入口 tapkite://conversation/<对话 id>：把那份对话拿到手边，什么都不发（只是去了别处）
        links.on(AICardProtocol.conversationID) { id, done in
            guard History.shared.conversation(id) != nil else {
                Log.info("AI 卡片：要打开的那份对话记录已经不在了（删掉了或被挤出去了）：\(id.uuidString)")
                done(.failed("那份对话的记录已经不在了"))
                return
            }
            Log.info("AI 卡片：打开那份对话（\(id.uuidString)）")
            Coordinator.shared.openConversation(id)
            done(.navigated)
        }
        // 汇报卡的「接着办」tapkite://resume/<对话 id>（助手自己能往下做的那几件：上次被停掉、出错断了、交回没成功）：照记录再核对一遍，
        // 拼好那句话交给 RecordConversations.driver，在后台接回那份对话原来的会话发过去，圆点从点的地方飞到右上角（办成了：「已交给 Agent，在右上角」）。
        // 设置页里的卡片走 DailyRecordModel，同一个 DreamResume.perform，只是起点用那张卡的位置和截图。只在用户点的时候发生：后台整理那一轮不点卡片
        links.on(AICardProtocol.resumeID) { id, done in
            let outcome = DreamResume.perform(id, line: DreamResume.line(for: id, in: .shared), origin: DreamResume.pointerOrigin(),
                                              driver: RecordConversations.driver, record: { History.shared.conversation($0) })
            Log.info("AI 卡片：「接着办」（\(id.uuidString.prefix(8))）→ \(outcome)")
            done(outcome)
        }
        // 「不用了」tapkite://dismiss/<对话 id>：这件不再提醒（MemoryDream.dismiss），那一行了结；能撤销（下面的 undismiss）。
        // 之后又点「接着办」不撤销：只是回去看看不算改主意，真在那份对话里接着说了，它有了新进展自己会再列出来
        links.on(AICardProtocol.dismissID) { id, done in
            guard MemoryDream.shared.dismiss(id) else {
                Log.info("AI 卡片：「不用了」的那份对话记录已经不在了（删掉了或被挤出去了）：\(id.uuidString)")
                done(.failed("那份对话的记录已经不在了"))
                return
            }
            Log.info("AI 卡片：「不用了」→ 这件不再提醒（\(id.uuidString)）")
            done(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(id)))
        }
        // 「不用了」的撤销 tapkite://undismiss/<对话 id>（TapKite 自己给的，不在汇报卡上）：又会提醒了，那一行回到原样
        links.on(AICardProtocol.undismissID) { id, done in
            guard MemoryDream.shared.undismiss(id) else {
                done(.failed("那份对话的记录已经不在了"))
                return
            }
            Log.info("AI 卡片：撤销「不用了」→ 这件之后照常提醒（\(id.uuidString)）")
            done(.done(line: "会再提醒", settles: false, undo: nil))
        }
        // 日报卡上的「打开日报 / 周报」「还有 N 件」tapkite://daily/<名字>#<锚>、tapkite://weekly/<名字>：打开设置里的「日报」页、选中那一份
        // （带锚的展开那一段、滚过去）。右上角的卡片上点的和设置页里点的去同一个地方（只是去了别处）
        links.on(AICardProtocol.reportLink) { r, done in
            let kind: ReportKind = r.kind == "weekly" ? .weekly : .daily
            guard ReportStore.shared.load(kind, r.name) != nil else {
                done(.failed("无法打开\(kind == .daily ? "日报" : "周报") \(r.name)，原文或报告信息缺失或已损坏。"))
                return
            }
            Log.info("AI 卡片：打开\(kind == .daily ? "日报" : "周报") \(r.name)\(r.section.map { "#" + $0 } ?? "") → 设置 · 日报")
            SettingsWindowController.shared.show(page: .daily)
            DailyPageNavigator.shared.target = DailyTarget(selection: .report(kind, r.name), section: r.section)
            done(.navigated)
        }
        // 日报卡上一件事项的「看这件」tapkite://matter/<事项 id>：设置里的「日报」页、选中那件事项
        links.on(AICardProtocol.matterID) { id, done in
            guard MatterStore.shared.matter(id) != nil else {
                done(.failed("这件事项找不到了（\(AgentMemory.displayRoot)/matters/\(id).md）"))
                return
            }
            Log.info("AI 卡片：打开事项 \(id) → 设置 · 日报")
            SettingsWindowController.shared.show(page: .daily)
            DailyPageNavigator.shared.target = DailyTarget(selection: .matter(id))
            done(.navigated)
        }
        // 日报「记忆的改动」那张卡上的「看这条记忆」tapkite://memory/<记忆文件名 或 cand:候选名>：设置里的记忆页、选中那一条（正文、来源、证据都在那里）
        links.on(AICardProtocol.memoryKey) { key, done in
            Log.info("AI 卡片：看记忆 \(key) → 设置 · 记忆")
            SettingsWindowController.shared.show(page: .memory, linkedFromReport: true)
            MemoryPageNavigator.shared.selectedTarget = nil
            MemoryPageNavigator.shared.target = key
            done(.navigated)
        }
        // 日报 / 周报卡上一件事项的「接着聊这件」tapkite://matter-chat/<事项 id>：开一个新的对话，第一句由 TapKite 拼好（四段、现在到哪、下一步、
        // 文件路径、去哪看，带着事项 id 的标记，下一轮整理凭它把这份对话归回这件）。走设置页交给 Agent 的同一个入口，不另开路（只是去了别处）
        links.on(AICardProtocol.matterChatID) { id, done in
            let store = MatterStore.shared
            guard let m = store.matter(id) else {
                done(.failed("这件事项找不到了（\(AgentMemory.displayRoot)/matters/\(id).md）"))
                return
            }
            let controller = SettingsWindowController.shared
            guard controller.model.matterDraft == nil else {
                done(.failed("请先处理正在预览的事项摘要"))
                return
            }
            controller.show(page: .daily)
            DailyPageNavigator.shared.target = DailyTarget(selection: .matter(id))
            controller.model.previewDiscussion(m)
            done(.navigated)
        }
        // 自动任务没修好时那张汇报卡的「再跑一次」tapkite://task-run/<任务 id>、「停用这条任务」tapkite://task-disable/<任务 id>：
        // TapKite 直接做；卡片收进「用过的」，胶囊架下照旧说一句跑完收在哪 / 去哪重新打开
        links.on({ AICardProtocol.taskRunID(fromLink: $0) ?? AICardProtocol.taskDisableID(fromLink: $0) != nil ? $0 : nil }) { raw, done in
            guard let r = TaskScheduler.shared.cardLinkOutcome(raw) else { done(.failed("这条任务的按钮认不出来")); return }
            Log.info("AI 卡片：汇报卡上的按钮 → \(r.notice)")
            AnswerPanel.shared.shelf.notice(r.notice, display: nil)
            done(r.outcome)
        }
        // 对话记录删掉 / 挤出去时：它在后端那边留着的会话也删
        History.shared.onForgetSession = { backend, sid in
            if let a = RewriteAgent(rawValue: backend) { ACPRewriter.shared.forgetSession(agent: a, sessionId: sid) }
        }
        // 重启 / 重新安装前开着的对话放回胶囊架：等启动时那几下主线程上的预热（后端检测、语音引擎）过去再放
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Coordinator.shared.conversations.restoreOpenConversations() }
        // 自带命令行的那几个后端：可选的模型在后台提前问好（半天内问过的不再问），设置里切过去就能直接选
        if !managedSetup {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { ACPRewriter.shared.learnDirectOptions(maxAge: 12 * 3600) }
        }
        let prevTyping = FocusTracker.shared.onTyping
        FocusTracker.shared.onTyping = { prevTyping?(); VoiceRouter.shared.resetDraft() }   // 手动打字后草稿与实际内容对不上
        FocusTracker.shared.onChange = { focus in
            let s = Settings.shared
            if let f = focus, s.enabled, s.voiceTypingEnabled, s.voiceTypingBubble {
                MicBubble.shared.show(for: f)
            } else if !Coordinator.shared.isDictating {
                MicBubble.shared.hide()
            }
        }
        setupStatusItem()

        // 初次授权由引导逐项申请。登录自启不显示窗口，也不触发系统授权面板。
        if SpeechEngine.shared.isAuthorized { SpeechEngine.shared.prewarm(localeID: Settings.shared.localeID) }
        TouchLayer.shared.workspaceHit = { point in
            // 字条也是：手指长按在字条上交给字条自己，不当成按在它下面的窗口上
            SettingsWindowController.shared.contains(point) || Composer.shared.contains(point)
        }
        TouchLayer.shared.onAccessRevoked = { holdingCard in
            FocusTracker.shared.stop()
            MicBubble.shared.hide()
            Coordinator.shared.cancelGlobalInput(holdingCard: holdingCard)
        }
        applyEnabled()
        // 即使没有窗口或事件监听已被系统关闭，也能感知授权及撤回。查询不弹系统面板。
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.syncGlobalGestures() }
        accessTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        let launch = WorkspaceLaunch.destination(background: background, onboarded: WorkspaceLaunch.completedGuide())
        if launch != .background { SettingsWindowController.shared.show() }
        else { Log.info(updated ? "更新后重新启动，只留在菜单栏" : "登录时启动，只留在菜单栏") }
        startUpdater()
        installDebugHooks()
        // 程序坞重启后，收着的「所有桌面都在」的窗口（胶囊、光环、收着的卡片…）会被钉在一个桌面上：重新设一遍
        SpaceGuard.watchDockRestarts()
    }

    /// 自动更新：重启会打断正在做的事、丢掉没发的字，这些都没有时才换
    private func startUpdater() {
        AppUpdater.shared.moment = { [prefs] in
            let c = Coordinator.shared
            let cards = AnswerPanel.shared.shelf.convs
            return UpdateMoment(
                idle: MemoryDream.idleSeconds,
                voice: c.isBusy || !c.isIdle,
                working: MemoryDream.shared.running || MemoryDream.shared.isBusy() || cards.contains { $0.isWorking || $0.restoring },
                draft: Composer.shared.isOpen || Composer.shared.holdsDraft || cards.contains { $0.hasUnsent }
                    || !prefs.taskDraft.isEmpty || prefs.matterDraft != nil || DailyPageNavigator.shared.hasDraft,
                ready: WorkspaceLaunch.completedGuide())
        }
        AppUpdater.shared.start()
    }

    /// 开发调试通道（defaults write app.tapkite.mac debugHooks -bool true 后生效）
    /// 外部脚本通过分布式通知驱动：模拟真鼠标点击、只解析不执行、执行文字指令、输出状态
    private func installDebugHooks() {
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("app.tapkite.debug"), object: nil, queue: .main) { n in
            guard UserDefaults.standard.bool(forKey: "debugHooks"), let info = n.userInfo as? [String: String], let cmd = info["cmd"] else { return }
            switch cmd {
            case "click":
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                let src = CGEventSource(stateID: .hidSystemState)
                for t in [CGEventType.leftMouseDown, .leftMouseUp] {
                    CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                Log.info("DEBUG 模拟真鼠标点击 \(p)")
            case "update":      // 等于按一下设置里自动更新那一行的按钮
                AppUpdater.shared.act()
                Log.info("DEBUG 自动更新：\(AppUpdater.shared.phase)")
            case "audiohang":   // 模拟系统音频卡住：之后每次启动麦克风先卡 secs 秒再失败（0 = 恢复）
                SpeechEngine.debugStartHang = Double(info["secs"] ?? "0") ?? 0
                Log.info("DEBUG 启动麦克风先卡 \(SpeechEngine.debugStartHang) 秒")
            case "micstart":    // 直接开一次识别会话（不经过胶囊、不执行指令），cancel 秒后取消
                do {
                    try SpeechEngine.shared.start(localeID: Settings.shared.localeID, contextualStrings: [], autoEnd: true)
                    Log.info("DEBUG 识别会话已开始")
                } catch {
                    Log.info("DEBUG 识别会话没开起来：\(error.localizedDescription)")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(info["cancel"] ?? "1.5") ?? 1.5)) {
                    if Coordinator.shared.isIdle { SpeechEngine.shared.cancel() }
                }
            case "parse":
                let kind: VoiceContextKind = info["context"] == "window" ? .window : .desktop
                let cmds = CommandParser().parse(info["text"] ?? "", context: kind)
                Log.info("DEBUG 解析「\(info["text"] ?? "")」(\(kind.rawValue)) → \(cmds.map { $0.summary }.joined(separator: "；"))")
            case "text":
                Coordinator.shared.runTextCommand(info["text"] ?? "")
            case "windows":
                TouchLayer.shared.debugDumpWindows()
            case "hidprobe":
                HIDTouchMonitor.shared.probe(seconds: Double(info["seconds"] ?? "45") ?? 45)
            case "sys":
                let map: [String: SystemAction] = ["missionControl": .missionControl, "appExpose": .appExpose, "showDesktop": .showDesktop,
                                                   "spaceLeft": .spaceLeft, "spaceRight": .spaceRight]
                if let a = map[info["action"] ?? ""] {
                    SystemActions.performAsync(a) { r in Log.info("DEBUG 系统动作 \(a.title)：\(r.success ? "✓" : "✗") \(r.message)") }
                } else if info["action"] == "missionControlApp" {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"), configuration: NSWorkspace.OpenConfiguration()) { _, e in
                        Log.info("DEBUG 打开 Mission Control.app：\(e.map { "✗ \($0.localizedDescription)" } ?? "✓")")
                    }
                }
            case "termline":
                DispatchQueue.global().async {
                    guard let app = info["bundle"].flatMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }) ?? NSWorkspace.shared.frontmostApplication else { return }
                    let el = AX.app(app.processIdentifier).element(kAXFocusedUIElementAttribute)
                    let v = el?.string(kAXValueAttribute) ?? ""
                    var range = CFRange()
                    if let r = el?.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID() { AXValueGetValue(r as! AXValue, .cfRange, &range) }
                    let line = (el?.rawAttribute(kAXInsertionPointLineNumberAttribute) as? NSNumber)?.intValue ?? -1
                    let ns = v as NSString
                    let loc = min(range.location, ns.length)
                    let lineRange = ns.lineRange(for: NSRange(location: max(0, loc - (loc == ns.length && loc > 0 ? 1 : 0)), length: 0))
                    let cursorLine = ns.substring(with: lineRange)
                    let tail = v.split(separator: "\n", omittingEmptySubsequences: false).suffix(4).joined(separator: "⏎")
                    Log.info("DEBUG 终端：应用=\(app.localizedName ?? "") 角色=\(el?.role ?? "-") 内容长度=\(ns.length) 光标=\(range.location)/\(range.length) 行号=\(line)\n光标所在行=「\(cursorLine.trimmingCharacters(in: .newlines))」\n末尾4行=「\(tail.suffix(400))」")
                }
            case "cursortest":
                // 隐藏指针后，模拟鼠标事件 / 光标瞬移会不会让系统重新显示指针
                let p0 = ScreenGeometry.toCG(NSEvent.mouseLocation)
                CursorHider.hide()
                Log.info("DEBUG 指针实验：隐藏后 可见=\(DebugCursor.visible)")
                EventSynth.post(.mouseMoved, at: CGPoint(x: p0.x + 1, y: p0.y))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    Log.info("DEBUG 指针实验：模拟鼠标移动后 可见=\(DebugCursor.visible)")
                    CGWarpMouseCursorPosition(p0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        Log.info("DEBUG 指针实验：光标瞬移后 可见=\(DebugCursor.visible)")
                        CursorHider.show(reason: "退出")
                        Log.info("DEBUG 指针实验：恢复后 可见=\(DebugCursor.visible)")
                    }
                }
            case "scrolltest":
                // 实验：滚动事件直接投递给目标进程（不经窗口路由），能否滚动？
                let bid = info["bundle"] ?? "com.apple.Terminal"
                guard let target = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first else { break }
                let mode = info["mode"] ?? "pid"
                DispatchQueue.global().async {
                    let pid = target.processIdentifier
                    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
                    guard let w = list.filter({ ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 })
                            .max(by: { (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) < (($1[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) }),
                          let wid = w[kCGWindowNumber as String] as? Int, let bd = w[kCGWindowBounds as String] as? [String: CGFloat] else { Log.info("DEBUG 滚动实验：找不到窗口"); return }
                    let c = CGPoint(x: (bd["X"] ?? 0) + (bd["Width"] ?? 0) / 2, y: (bd["Y"] ?? 0) + (bd["Height"] ?? 0) / 2)
                    func scrollValue() -> Double? {
                        func find(_ e: AXUIElement, _ depth: Int) -> AXUIElement? {
                            if e.role == kAXScrollAreaRole, e.element(kAXVerticalScrollBarAttribute) != nil { return e }
                            guard depth < 14 else { return nil }
                            for ch in e.children { if let f = find(ch, depth + 1) { return f } }
                            return nil
                        }
                        guard let win = AX.app(pid).elements(kAXWindowsAttribute).first(where: { $0.windowID == CGWindowID(wid) }),
                              let area = find(win, 0), let bar = area.element(kAXVerticalScrollBarAttribute) else { return nil }
                        return (bar.rawAttribute(kAXValueAttribute) as? NSNumber)?.doubleValue
                    }
                    func burst(_ dy: Int32) {
                        for i in 0..<12 {
                            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { continue }
                            e.location = c
                            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : (i == 11 ? 4 : 2))
                            e.setIntegerValueField(CGEventField(rawValue: 91)!, value: Int64(wid))
                            e.setIntegerValueField(CGEventField(rawValue: 92)!, value: Int64(wid))
                            e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
                            if mode == "pid" { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) }
                            usleep(16_000)
                        }
                    }
                    let before = scrollValue()
                    burst(60)          // 内容向下 = 往上翻
                    usleep(400_000)
                    let mid = scrollValue()
                    burst(-60)         // 翻回来
                    usleep(400_000)
                    let after = scrollValue()
                    Log.info("DEBUG 滚动实验(\(mode))：\(target.localizedName ?? "") 窗口#\(wid) 滚动条 \(before.map { String(format: "%.4f", $0) } ?? "读不到") → \(mid.map { String(format: "%.4f", $0) } ?? "-") → \(after.map { String(format: "%.4f", $0) } ?? "-")")
                }
            case "ask":
                Coordinator.shared.askAgent(info["text"] ?? "")
            case "settingsshot":
                // 打开设置窗口、滚到 y（0…1）处，把窗口内容渲染成 PNG（不需要录屏权限）
                SettingsWindowController.shared.show()
                let frac = Double(info["y"] ?? "0") ?? 0
                let path = info["path"] ?? NSTemporaryDirectory() + "tapkite-settings.png"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard let w = NSApp.windows.first(where: { $0.isVisible && $0.title == "TapKite" }) ?? NSApp.keyWindow,
                          let content = w.contentView else { Log.info("DEBUG settingsshot：找不到设置窗口"); return }
                    func findScroll(_ v: NSView) -> NSScrollView? {
                        if let s = v as? NSScrollView { return s }
                        for c in v.subviews { if let s = findScroll(c) { return s } }
                        return nil
                    }
                    if let sv = findScroll(content), let doc = sv.documentView {
                        let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
                        let y = doc.isFlipped ? maxY * frac : maxY * (1 - frac)
                        sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                        sv.reflectScrolledClipView(sv.contentView)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
                        content.cacheDisplay(in: content.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                        Log.info("DEBUG settingsshot → \(path)")
                    }
                }
            case "rejoinspaces":
                // 测试用：把所有「所有桌面都在」的窗口重新设一遍（程序坞重启后自动做的那件事）
                SpaceGuard.rejoinAll()
            case "spaceid":
                Log.info("DEBUG 当前桌面 ID：\(DebugSpaces.activeSpace())")
            case "status":
                Log.info("DEBUG 状态：\(TouchLayer.shared.statusSummary) · 前台=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-") · AX=\(AX.isTrusted) · 语音=\(SpeechEngine.shared.authorizationSummary)")
            case "hwpid":
                // 测试用：把这个进程合成的鼠标事件当成真实硬件事件（走指针长按的扣住 / 补发流程）；pid=-1 关闭
                TouchLayer.shared.debugHardwarePid = pid_t(Int(info["pid"] ?? "-1") ?? -1)
                Log.info("DEBUG 视为硬件事件的进程：\(TouchLayer.shared.debugHardwarePid)")
            case "stall":
                // 测试用：主线程卡住几秒（模拟主线程忙，事件 tap 超时被系统停用）
                let secs = Double(info["secs"] ?? "1.5") ?? 1.5
                Log.info("DEBUG 主线程卡住 \(secs)s")
                Thread.sleep(forTimeInterval: secs)
                Log.info("DEBUG 主线程恢复")
            case "hittest":
                // 测试用：全屏层在这一点会认成哪个窗口（不触发任何操作）
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                Log.info("DEBUG 命中 (\(Int(p.x)),\(Int(p.y))) → \(TouchLayer.shared.debugOverlayHit(at: p))")
            case "aiglow":
                // 测试用：在某点亮起 AI 手势的光环（不录音），secs 秒后收起
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                Coordinator.shared.debugAIGlow(at: p, secs: Double(info["secs"] ?? "3") ?? 3)
            case "touchtap":
                // 测试用：模拟手指轻点 n 次（间隔 gap 秒），on=overlay（全屏层，默认）/ desktop（桌面层）
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                let n = Int(info["n"] ?? "1") ?? 1, gap = Double(info["gap"] ?? "0.2") ?? 0.2
                for i in 0..<n {
                    DispatchQueue.main.asyncAfter(deadline: .now() + gap * Double(i)) {
                        TouchLayer.shared.debugTouchTap(at: p, onOverlay: info["on"] != "desktop")
                    }
                }
            case "touchpan":
                // 测试用：模拟一指在全屏层上拖动（转成滚动）
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                TouchLayer.shared.debugTouchPan(from: p, dx: Double(info["dx"] ?? "0") ?? 0, dy: Double(info["dy"] ?? "-200") ?? -200)
            case "evhole":
                // 实验：全屏层开事件洞（x、y、r），off=1 恢复
                let p = info["off"] == "1" ? nil : CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                Log.info("DEBUG 事件洞：\(TouchLayer.shared.debugOverlayHole(at: p, r: Double(info["r"] ?? "3") ?? 3))")
            case "touchhold":
                // 测试用：模拟长按后拖动（dx、dy 为 0 时就是长按不动后松手）
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                TouchLayer.shared.debugTouchHold(at: p, dx: Double(info["dx"] ?? "0") ?? 0, dy: Double(info["dy"] ?? "0") ?? 0)
            case "cursor":
                Log.info("DEBUG 指针：本工具认为已隐藏=\(CursorHider.isHidden) · 系统实际可见=\(DebugCursor.visible) · 位置=\(ScreenGeometry.toCG(NSEvent.mouseLocation)) · \(TouchLayer.shared.statusSummary)")
            case "aigesture":
                // 测试用：走一遍真实的双指 AI 手势（会开始听），secs 秒后按「取消」收尾（不交给 Agent）
                let p = CGPoint(x: Double(info["x"] ?? "0") ?? 0, y: Double(info["y"] ?? "0") ?? 0)
                Log.info("DEBUG 模拟 AI 手势 (\(Int(p.x)),\(Int(p.y)))")
                Coordinator.shared.touchLayerAIBegan(at: p)
                DispatchQueue.main.asyncAfter(deadline: .now() + (Double(info["secs"] ?? "3") ?? 3)) {
                    Coordinator.shared.touchLayerLongPressCancelled()
                }
            default: break
            }
        }
    }

    /// 主动重开回到主窗口上次所在的页面
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        SettingsWindowController.shared.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        accessTimer?.invalidate()
        accessTimer = nil
        serviceWatch = nil
        prefs.cancelServicePreparation()
        prefs.interruptWorkspaceInput()
        CursorHider.show()
        _ = ClipboardKeeper.general.restoreNow()   // 粘贴兜底期间退出：先还原剪贴板
        ACPRewriter.shared.shutdown(grace: 1.5)      // 归档改写会话并结束适配器进程
        TouchLayer.shared.stop()
        SpeechEngine.shared.cancel()
        History.shared.flush()
    }

    func requestSpeechPermissions() {
        SpeechEngine.shared.requestAuthorization { ok in
            Log.info("语音/麦克风权限：\(SpeechEngine.shared.authorizationSummary)")
            // 预先建好识别器与音频引擎（不打开麦克风），降低第一次长按的延迟
            if ok { SpeechEngine.shared.prewarm(localeID: Settings.shared.localeID) }
        }
    }

    func applyEnabled() {
        syncGlobalGestures()
        if !Settings.shared.enabled {
            Coordinator.shared.voice.cancelSession()
            MicBubble.shared.hide()
        }
        statusItem?.button?.appearsDisabled = !Settings.shared.enabled
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if accessTimer != nil { syncGlobalGestures() }
    }

    // 未获授权时无法可靠地把停顿后的第一次点击补发给下层应用，不能先装透明窗口。
    // 本窗练习和浮卡按钮有自己的 AppKit 输入路径，无需触控层。
    private func syncGlobalGestures() {
        guard !updatingGestures else { return }
        updatingGestures = true
        defer { updatingGestures = false }
        let s = Settings.shared
        let layer = TouchLayer.shared
        let trusted = layer.hasGlobalAccess()
        if s.enabled && trusted {
            if layer.running { layer.upgradePointerMonitorIfPossible() }
            else if NSEvent.pressedMouseButtons == 0 { layer.start() }
        } else {
            layer.stop(accessRevoked: !trusted)
        }
        ComposerHotkeyMonitor.shared.setActive(s.enabled && trusted)   // 用键盘唤起字条：和全局手势同开同关
        if layer.running && s.voiceTypingEnabled && s.voiceTypingBubble {
            FocusTracker.shared.start()
        } else if FocusTracker.shared.isRunning {
            FocusTracker.shared.stop()
            MicBubble.shared.hide()
        }
    }

    /// 菜单栏应用没有主菜单，设置窗口里的输入框也就没有 ⌘C / ⌘V / ⌘A：补一个不可见的主菜单
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "退出 TapKite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))   // 不绑 ⌘Q：关设置窗口时误按会把整个工具退掉
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        let winItem = NSMenuItem()
        let win = NSMenu(title: "窗口")
        win.addItem(NSMenuItem(title: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        win.addItem(NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        winItem.submenu = win
        main.addItem(winItem)
        NSApp.mainMenu = main
    }

    // MARK: 菜单栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            b.image = DS.menuIcon
            b.setAccessibilityLabel("TapKite")
            if b.image == nil {
                statusItem.length = NSStatusItem.variableLength
                b.title = "TapKite"
            }
        }
        let m = NSMenu()
        m.delegate = self
        statusItem.menu = m
    }

    /// 菜单里的开关和 AI 配置都经设置窗口的模型去改：设置窗口开着时两边保持一致
    private var prefs: SettingsModel { SettingsWindowController.shared.model }

    /// 第一层只放常用的：星标对话直接列出来（点一下回到那个对话）、最近对话、AI 配置；各项开关、手势指南收进二级菜单。
    /// 按住 ⌥ 打开时多出触控层状态和日志
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        fill(m)
        MenuChoice.settle(m)
    }

    private func fill(_ m: NSMenu) {
        if !AX.isTrusted { m.addItem(warning("需要辅助功能权限…")) }
        if !SpeechEngine.shared.isAuthorized { m.addItem(warning("需要麦克风与语音识别权限…")) }
        if let title = AppUpdater.shared.menuTitle { m.addItem(item(title, #selector(updateApp), symbol: "arrow.down.circle")) }
        if m.numberOfItems > 0 { m.addItem(.separator()) }
        m.addItem(item("打开主窗口", #selector(openWorkspace), symbol: "macwindow"))
        m.addItem(toggle("启用全局手势", Settings.shared.enabled, #selector(toggleEnabled)))
        m.addItem(.separator())
        addStarred(to: m)
        m.addItem(submenu("最近对话", symbol: "text.bubble", conversationsMenu()))
        m.addItem(.separator())
        m.addItem(submenu("AI 助手：\(AIAgentSelector.effective.displayName)", symbol: "sparkles", aiMenu()))
        m.addItem(submenu("触控与手势", symbol: "hand.tap", touchMenu()))
        m.addItem(submenu("语音记录", symbol: "waveform", voiceMenu()))
        m.addItem(.separator())
        m.addItem(item("设置…", #selector(openSettings), key: ","))
        if NSEvent.modifierFlags.contains(.option) {
            m.addItem(.separator())
            m.addItem(note(TouchLayer.shared.statusSummary))
            m.addItem(item("打开日志", #selector(openLog)))
        }
        m.addItem(.separator())
        m.addItem(item("退出 TapKite", #selector(quit), key: "q"))
    }

    /// 星标对话最多直接列几个（更多的在记录页「星标」里）
    private static let starredInMenu = 5

    /// 第一层的「星标对话」：标了星的直接列出来，点一下回到那个对话（还开着的拿到手边，关掉了照记录重新打开）
    private func addStarred(to m: NSMenu) {
        let stars = History.shared.starred
        guard !stars.isEmpty else { return }
        m.addItem(.sectionHeader(title: "星标对话"))
        for c in stars.prefix(Self.starredInMenu) {
            m.addItem(conversationItem(c, symbol: "star.fill", detail: false))
        }
        if stars.count > Self.starredInMenu {
            m.addItem(item("全部 \(stars.count) 个星标对话…", #selector(openStarred)))
        }
    }

    /// 最近的对话：点一下把当时的 AI 卡片打开（卡片、做过的事都在；还开着的拿到手边），全部记录在主窗口里。
    /// 星标的已经在第一层列着、自动任务和后台整理的在各自的页面里：这里只列人自己发起的
    private func conversationsMenu() -> NSMenu {
        let sub = NSMenu()
        let list = History.shared.conversations.lazy
            .filter { $0.starred == nil && BackgroundRecordSource.of($0) == nil }.prefix(10)
        if list.isEmpty {
            let note: String
            if History.shared.conversations.isEmpty { note = Settings.shared.keepHistory ? "还没有对话记录" : "未保存记录，可在「记录」中开启" }
            else { note = History.shared.starred.isEmpty ? "还没有自己发起的对话" : "其余的对话都在星标里" }
            sub.addItem(self.note(note))
        } else {
            sub.addItem(.sectionHeader(title: "点一下打开当时的卡片"))
            for c in list { sub.addItem(conversationItem(c, symbol: nil, detail: true)) }
        }
        sub.addItem(.separator())
        sub.addItem(item("查看全部记录…", #selector(openRecords)))
        return sub
    }

    /// 一行对话：标题（第一问）+ 小字（什么时候、哪个 AI、在哪个应用、几轮）；截断了的悬停看全文
    private func conversationItem(_ c: ConversationRecord, symbol: String?, detail: Bool) -> NSMenuItem {
        let title = WorkspaceRecord.conversation(c).title
        let it = item(Self.clip(title), #selector(openConversation(_:)), symbol: symbol)
        it.representedObject = c.id
        // 没指定图标的（最近对话）：首次触发时所在的应用；在桌面上触发的画默认的对话图标
        if symbol == nil {
            if let id = c.iconBundleID, let icon = AgentShellStyle.appIcon(id)?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                it.image = icon
            } else {
                it.image = NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)
            }
        }
        if title.count > Self.clipLength { it.toolTip = title }
        var info = [Self.when(c.updated)]
        if detail { info.append(c.agent) }
        if let app = c.app { info.append(app) }
        let rounds = c.turns.filter { $0.role == .user }.count
        if rounds > 1 { info.append("\(rounds) 轮") }
        Self.setSubtitle(it, info.joined(separator: " · "))
        return it
    }

    /// 最近说过的话：点一下复制
    private func voiceMenu() -> NSMenu {
        let sub = NSMenu()
        let list = History.shared.voice.prefix(12)
        if list.isEmpty {
            sub.addItem(note(Settings.shared.keepHistory ? "还没有语音记录" : "未保存记录，可在「记录」中开启"))
        } else {
            sub.addItem(.sectionHeader(title: "点一下复制"))
            for r in list {
                let symbol = r.kind == .ai ? "sparkles" : (r.kind == .command ? "command" : "character.cursor.ibeam")
                let it = item(Self.clip(r.text), #selector(copyText(_:)), symbol: symbol)
                it.representedObject = r.text
                if r.text.count > Self.clipLength { it.toolTip = r.text }
                var info = [Self.when(r.date)]
                if let app = r.app { info.append(app) }
                if !r.result.isEmpty { info.append(Self.clip(r.result, 20)) }
                Self.setSubtitle(it, info.joined(separator: " · "))
                sub.addItem(it)
            }
        }
        sub.addItem(.separator())
        sub.addItem(item("全部语音记录…", #selector(openVoiceHistory)))
        return sub
    }

    /// AI 后端、两套模型（回答问题 / 快速判断）、唤起后说话还是打字
    private func aiMenu() -> NSMenu {
        let sub = NSMenu()
        let mode = Settings.shared.rewriteAgent
        let login = AIAgentSelector.detect()
        sub.addItem(.sectionHeader(title: "AI 后端"))
        let auto = radio("自动", mode == "auto", #selector(pickBackend(_:)), "auto")
        Self.setSubtitle(auto, "有 Claude 订阅时优先用 Claude Code")
        sub.addItem(auto)
        for agent in RewriteAgent.builtin + RewriteAgent.allCases.filter({ $0.direct != nil && ($0.executablePath != nil || $0.rawValue == mode) }) {
            let it = radio(agent.displayName, mode == agent.rawValue, #selector(pickBackend(_:)), agent.rawValue)
            if !AIAgentSelector.ready(agent, login) { Self.setSubtitle(it, agent.direct.map { _ in "本机没找到 \(agent.commandName) 命令" } ?? "未登录：\(agent.loginHint)") }
            sub.addItem(it)
        }
        let agent = prefs.modelAgent
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "\(agent.displayName) 模型"))
        sub.addItem(modelItem(agent, fast: false))
        sub.addItem(modelItem(agent, fast: true))
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "唤起后"))
        let typing = Settings.shared.aiInputMode == "typing"
        sub.addItem(radio("说话", !typing, #selector(pickAIInput(_:)), "voice"))
        sub.addItem(radio("打字", typing, #selector(pickAIInput(_:)), "typing"))
        sub.addItem(.separator())
        sub.addItem(item("AI 助手设置…", #selector(openAISettings)))
        return sub
    }

    private struct ModelPick { let agent: RewriteAgent; let fast: Bool; let effort: Bool; let value: String }

    /// 「回答问题：模型 · 推理强度」，二级菜单里分模型、推理强度两组（和设置窗口里的选择器一样）
    private func modelItem(_ agent: RewriteAgent, fast: Bool) -> NSMenuItem {
        let p = prefs
        let model = p.model(agent, fast: fast), effort = p.effort(agent, fast: fast)
        let sub = NSMenu()
        func add(_ title: String, _ on: Bool, effort isEffort: Bool, _ value: String) {
            sub.addItem(radio(title, on, #selector(pickModel(_:)), ModelPick(agent: agent, fast: fast, effort: isEffort, value: value)))
        }
        sub.addItem(.sectionHeader(title: "模型"))
        add(p.defaultModelTitle(agent, fast: fast), model.isEmpty, effort: false, "")
        for c in p.modelChoices(agent, current: model) { add(c.name, c.value == model, effort: false, c.value) }
        let efforts = p.effortChoices(agent, fast: fast, model: model, current: effort)
        if !efforts.isEmpty {
            sub.addItem(.separator())
            sub.addItem(.sectionHeader(title: "推理强度"))
            add(p.defaultEffortTitle(agent, fast: fast), effort.isEmpty, effort: true, "")
            for e in efforts { add(SettingsModel.effortTitle(e), e == effort, effort: true, e) }
        }
        let it = NSMenuItem(title: "\(fast ? "快速判断" : "回答问题")：\(p.modelSummary(agent, fast: fast))", action: nil, keyEquivalent: "")
        it.submenu = sub
        return it
    }

    private func touchMenu() -> NSMenu {
        let s = Settings.shared
        let sub = NSMenu()
        sub.addItem(.sectionHeader(title: "长按说话"))
        sub.addItem(toggle("桌面", s.desktopEnabled, #selector(toggleDesktop)))
        sub.addItem(toggle("窗口标题栏", s.headerEnabled, #selector(toggleHeader)))
        sub.addItem(toggle("在所有窗口上识别", s.fullscreenGestures, #selector(toggleFullscreen)))
        var durations = [0.35, 0.5, 0.7, 1.0]
        if !durations.contains(where: { abs($0 - s.longPressDuration) < 0.01 }) { durations = (durations + [s.longPressDuration]).sorted() }
        let dur = NSMenu()
        for v in durations { dur.addItem(radio(String(format: "%.2f 秒", v), abs(s.longPressDuration - v) < 0.01, #selector(setLongPress(_:)), v)) }
        let lp = NSMenuItem(title: String(format: "长按时长：%.2f 秒", s.longPressDuration), action: nil, keyEquivalent: "")
        lp.submenu = dur
        sub.addItem(lp)
        sub.addItem(.separator())
        sub.addItem(.sectionHeader(title: "随航手势"))
        sub.addItem(toggle("三指手势", s.gesturesEnabled, #selector(toggleGestures)))
        sub.addItem(.separator())
        sub.addItem(toggle("输入框旁的麦克风按钮", s.voiceTypingEnabled && s.voiceTypingBubble, #selector(toggleBubble)))
        sub.addItem(toggle("提示音", s.playSounds, #selector(toggleSounds)))
        sub.addItem(.separator())
        sub.addItem(item("手势指南…", #selector(openGestureGuide), symbol: "book"))
        sub.addItem(submenu("不用触控试一下", symbol: "mic", tryMenu()))
        sub.addItem(.separator())
        sub.addItem(item("触控与指针设置…", #selector(openTouchSettings)))
        return sub
    }

    /// 不用触控也能体验（收在「触控与手势」里）
    private func tryMenu() -> NSMenu {
        let sub = NSMenu()
        sub.addItem(.sectionHeader(title: "操作当前桌面和窗口"))
        sub.addItem(item("桌面指令（开始录音）", #selector(testDesktop)))
        sub.addItem(item("操作当前窗口（开始录音）", #selector(testWindow)))
        return sub
    }

    private func item(_ t: String, _ a: Selector?, key: String = "", symbol: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: key)
        i.target = self
        if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return i
    }
    /// 带勾的选项（开关、几选一）：点了不收菜单，改完可以接着改别的（见 MenuChoice.swift）
    private func toggle(_ t: String, _ on: Bool, _ a: Selector) -> NSMenuItem {
        let i = item(t, a); i.state = on ? .on : .off
        MenuChoice.keepOpen(i) { [weak self] it in self?.picked(it) }
        return i
    }
    /// 点了一个选项：照常做它的事，然后把还开着的菜单按新的设置更新——勾挪过去，跟着变的也换掉
    /// （换了后端，下面的模型两行跟着换；换了模型，推理强度那几项和上一级的「回答问题：…」跟着换）
    private func picked(_ i: NSMenuItem) {
        guard let a = i.action else { return }
        NSApp.sendAction(a, to: i.target, from: i)
        guard let live = statusItem?.menu else { return }
        let fresh = NSMenu()
        fill(fresh)
        MenuChoice.reconcile(live, fresh)
    }
    private func radio(_ t: String, _ on: Bool, _ a: Selector, _ value: Any) -> NSMenuItem {
        let i = toggle(t, on, a); i.representedObject = value; return i
    }
    private func submenu(_ t: String, symbol: String, _ sub: NSMenu) -> NSMenuItem {
        let i = item(t, nil, symbol: symbol); i.submenu = sub; return i
    }
    private func note(_ t: String) -> NSMenuItem {
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.isEnabled = false; return i
    }
    private func warning(_ t: String) -> NSMenuItem {
        let i = item(t, #selector(openPermissions))
        i.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))
        return i
    }

    private static func setSubtitle(_ i: NSMenuItem, _ s: String) {
        if #available(macOS 14.4, *) { i.subtitle = s }
        MenuChoice.refit(i)
    }

    private static let clipLength = 13
    /// 菜单按最长的一项撑宽：长文字压成一行再截断
    private static func clip(_ s: String, _ n: Int = clipLength) -> String {
        let line = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > n ? String(line.prefix(n)) + "…" : line
    }

    private static func when(_ d: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(d) { f.dateFormat = "HH:mm" }
        else if cal.isDateInYesterday(d) { f.dateFormat = "昨天 HH:mm" }
        else { f.dateFormat = cal.isDate(d, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日" }
        return f.string(from: d)
    }

    /// 调试：按层级打印菜单（--menu-dump）
    static func dump(_ m: NSMenu, depth: Int = 0) {
        let pad = String(repeating: "    ", count: depth)
        for i in m.items {
            if i.isSeparatorItem { print(pad + "────────"); continue }
            if i.isSectionHeader { print(pad + "【\(i.title)】"); continue }
            var line = pad + (i.state == .on ? "✓ " : "  ") + i.title
            if i.view is MenuChoiceRow { line += "  ⟲" }   // 点了不收菜单的选项行
            if #available(macOS 14.4, *), let s = i.subtitle { line += "   ｜ " + s }
            if !i.keyEquivalent.isEmpty { line += "   ⌘" + i.keyEquivalent.uppercased() }
            if i.submenu != nil { line += "  ▸" } else if i.action == nil { line += "   （灰）" }
            print(line)
            if let s = i.submenu { dump(s, depth: depth + 1) }
        }
    }

    /// 调试（--menu-dump）：照现在的设置再建一份去更新开着的菜单。设置没变时每一层都该是就地改，没有哪一行被换掉
    /// （换掉的话，点一下选项鼠标底下那一行就会跳、开着的下一级菜单会关）
    func refreshKeepsRows(_ m: NSMenu) -> Bool {
        func all(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
        let before = all(m)
        let fresh = NSMenu()
        fill(fresh)
        MenuChoice.reconcile(m, fresh)
        let after = all(m)
        return before.count == after.count && zip(before, after).allSatisfy { $0 === $1 }
    }

    @objc private func toggleEnabled() { prefs.enabled = !Settings.shared.enabled }
    @objc private func toggleDesktop() { prefs.desktopEnabled = !Settings.shared.desktopEnabled }
    @objc private func toggleHeader() { prefs.headerEnabled = !Settings.shared.headerEnabled }
    @objc private func toggleGestures() { prefs.gesturesEnabled = !Settings.shared.gesturesEnabled }
    @objc private func toggleFullscreen() { prefs.fullscreenGestures = !Settings.shared.fullscreenGestures }
    @objc private func updateApp() { AppUpdater.shared.act() }
    @objc private func toggleSounds() { prefs.playSounds = !Settings.shared.playSounds }
    @objc private func toggleBubble() {
        let on = !(Settings.shared.voiceTypingEnabled && Settings.shared.voiceTypingBubble)
        if on && !Settings.shared.voiceTypingEnabled { prefs.voiceTyping = true }
        prefs.voiceTypingBubble = on
    }
    @objc private func setLongPress(_ sender: NSMenuItem) { if let v = sender.representedObject as? Double { prefs.longPress = v } }
    @objc private func pickBackend(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String, tag != Settings.shared.rewriteAgent else { return }
        prefs.rewriteAgent = tag
    }
    @objc private func pickAIInput(_ sender: NSMenuItem) { if let tag = sender.representedObject as? String { prefs.aiInputMode = tag } }
    @objc private func pickModel(_ sender: NSMenuItem) {
        guard let p = sender.representedObject as? ModelPick else { return }
        if p.effort { prefs.setEffort(p.agent, fast: p.fast, p.value) } else { prefs.setModel(p.agent, fast: p.fast, p.value) }
    }
    @objc private func copyText(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    @objc private func openConversation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        Coordinator.shared.openConversation(id)
    }
    @objc private func testDesktop() { Coordinator.shared.testDesktop() }
    @objc private func testWindow() { Coordinator.shared.testFrontWindow() }
    @objc private func openWorkspace() { SettingsWindowController.shared.show() }
    @objc private func openGestureGuide() { SettingsWindowController.shared.show(page: .guide) }
    @objc private func openSettings() { SettingsWindowController.shared.show(page: .touch) }
    @objc private func openPermissions() { SettingsWindowController.shared.show(page: .permissions) }
    @objc private func openAISettings() { SettingsWindowController.shared.show(page: .ai) }
    @objc private func openTouchSettings() { SettingsWindowController.shared.show(page: .touch) }
    @objc private func openRecords() { SettingsWindowController.shared.showRecords(.all) }
    @objc private func openStarred() { SettingsWindowController.shared.showRecords(.starred) }
    @objc private func openVoiceHistory() { SettingsWindowController.shared.showRecords(.voice) }
    @objc private func openLog() { NSWorkspace.shared.open(Log.appLog) }
    @objc private func quit() { NSApp.terminate(nil) }
}

enum DebugCursor {
    private typealias Fn = @convention(c) () -> Int32
    private static let fn: Fn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible").map { unsafeBitCast($0, to: Fn.self) }
    static var visible: Bool { (fn?() ?? -1) != 0 }
}

enum DebugSpaces {
    @_silgen_name("CGSGetActiveSpace") static func CGSGetActiveSpace(_ cid: Int32) -> UInt64
    static func activeSpace() -> UInt64 { CGSGetActiveSpace(TapKite_CGSMainConnectionID()) }
}

// 带参数运行就是给 Agent 用的命令行：读窗口界面上的文字后退出（不创建 NSApplication、不碰设置和记录）。
// 只有不带参数（或系统 / 调试参数）才启动常驻界面：Agent 漏写 --ui-text 时不会再多开一个实例、一直卡到超时
let cliArgs = Array(CommandLine.arguments.dropFirst())
if !cliArgs.isEmpty, !cliArgs.contains(where: { ["--snapshot", "--glow-snapshot", "--hud-snapshot", "--composer-snapshot", "--permission-guide-snapshot", "--menu-dump"].contains($0) || $0.hasPrefix("-psn_") || $0.hasPrefix("-NS") || $0.hasPrefix("-Apple") }) {
    exit(UIText.main(cliArgs))
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
    // 调试：把设置窗口各页渲染成 PNG 后退出（不启动触控层、不碰本机记录）
    let isolatedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("TapKite-snapshot-" + UUID().uuidString)
    AgentMemory.root = isolatedRoot
    SettingsWindowController.snapshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
    try? FileManager.default.removeItem(at: isolatedRoot)
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--glow-snapshot"), i + 1 < CommandLine.arguments.count {
    // 调试：把彩虹光环渲染成 PNG 后退出
    HUDController.glowSnapshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--composer-snapshot"), i + 1 < CommandLine.arguments.count {
    // 调试：把字条（AI 手势之后打字的那张小条）的各个状态渲染成 PNG 后退出
    Composer.snapshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--permission-guide-snapshot"), i + 1 < CommandLine.arguments.count {
    // 调试：把权限引导条（贴在「系统设置」窗口上的那一条）的各个样子渲染成 PNG 后退出
    PermissionGuide.snapshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--hud-snapshot"), i + 1 < CommandLine.arguments.count {
    // 调试：把聆听胶囊的各个状态渲染成 PNG 后退出
    HUDController.hudSnapshot(to: URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
    exit(0)
}
if CommandLine.arguments.contains("--menu-dump") {
    // 调试：把菜单栏菜单（含二级菜单）按层级打印出来后退出（只读本机设置和记录，不启动触控层）
    let menu = NSMenu()
    AppController.shared.menuNeedsUpdate(menu)
    AppController.dump(menu)
    print("\n⟲ = 点了不收菜单的选项行。再建一份去更新：" + (AppController.shared.refreshKeepsRows(menu) ? "各行都是就地改，没有换掉的" : "有的行被换掉了（不该）"))
    exit(0)
}
// 只跑一个常驻实例（两个实例会抢触控和快捷键）：刚被结束的旧实例给它 3 秒退干净，还在就退出
if let bid = Bundle.main.bundleIdentifier {
    func others() -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bid).map(\.processIdentifier)
            .filter { $0 != getpid() && kill($0, 0) == 0 }
    }
    for _ in 0..<30 where !others().isEmpty { usleep(100_000) }
    if let other = others().first {
        Log.info("已有实例在运行（pid \(other)），本实例退出")
        exit(0)
    }
}
app.delegate = AppController.shared
app.run()
