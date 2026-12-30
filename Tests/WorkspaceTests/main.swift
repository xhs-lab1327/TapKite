
// WorkspaceTests — 启动、导航、跨页内容、危险操作边界和真实窗口离屏走查。
// 由 run.sh 与 Sources/main.swift 的声明一同编译。测试只向专用临时目录写数据。
import SwiftUI
import Carbon
import AVFoundation
import Speech
import ServiceManagement

final class WorkspaceOfflineDriver: RecordConversationDriving {
    private(set) var sends = 0
    func send(_ send: RecordSend, to record: UUID, from origin: RecordSendOrigin?) -> RecordSendResult {
        sends += 1
        return .refused("离线测试不发送请求")
    }
    func activity(of record: UUID) -> RecordActivity? { nil }
    func reveal(_ record: UUID) {}
}

enum WorkspaceChecks {
    static var count = 0, errors = 0
    static let env = ProcessInfo.processInfo.environment
    static let fm = FileManager.default
    static let now = Date()
    static let calendar = Calendar.current
    static func check(_ value: @autoclosure () -> Bool, _ label: String) {
        count += 1
        if !value() { print("FAIL", label); errors += 1 }
        else if env["TAPKITE_WORKSPACE_VERBOSE"] == "1" { print("PASS", label) }
    }
    static func before(_ days: Int, minutes: Int = 0) -> Date {
        calendar.date(byAdding: .day, value: -days, to: now)!.addingTimeInterval(TimeInterval(-60 * minutes))
    }
    static func run() throws {
        guard let path = env["TAPKITE_CHECK_ROOT"], path.contains("TapKiteWorkspaceChecks."), !AgentMemory.isApp else {
            fatalError("请使用 run.sh 在隔离目录运行")
        }
        AgentMemory.root = URL(fileURLWithPath: path, isDirectory: true)
        Log.toFile = false
        _ = WorkspaceCheckApplication.shared
        if env["TAPKITE_WORKSPACE_DOCK"] == "1" {
            guard Bundle.main.bundleIdentifier == env["TAPKITE_CHECK_ID"],
                  fm.homeDirectoryForCurrentUser.path.contains("TapKiteWorkspaceChecks.") else { exit(2) }
            dockLifecycle()
            print("DockTests failures: \(errors)")
            exit(errors == 0 ? 0 : 1)
        }
        NSApp.setActivationPolicy(.prohibited)
        // 启动 AppKit 的辅助功能桥接，确保可以直接查询本进程 SwiftUI 节点。
        if env["TAPKITE_WORKSPACE_PAGES"]?.split(separator: " ").contains(where: { $0 == "scope" || $0 == "service-controls" || $0 == "edges" }) == true {
            NSApp.finishLaunching()
        }
        check(AgentMemory.root != AgentMemory.realRoot, "与正式目录隔离")
        check(fm.homeDirectoryForCurrentUser.path.contains("TapKiteWorkspaceChecks."), "独立 HOME")
        let menuIcon = DS.menuIcon
        check(menuIcon?.isTemplate == true && menuIcon?.accessibilityDescription == "TapKite", "菜单栏图标使用有名称的单色模板")
        check(menuIcon?.size == NSSize(width: 16, height: 16) &&
              menuIcon?.representations.map(\.pixelsWide).sorted() == [16, 32], "菜单栏具有 1× 与 2× 图稿")
        check(Bundle.main.bundleIdentifier == env["TAPKITE_CHECK_ID"] &&
              Bundle.main.bundleIdentifier?.hasPrefix("org.example.tapkite.WorkspaceChecks.") == true, "每次验收使用独立应用身份")
        check(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") != nil, "使用正式版本数据")
        try navigation()
        serviceLifecycle()
        sessionBoundary()
        try reportFiles()
        try historyFiles()
        try starsAndFollowUps()
        try taskCards()
        records()
        try overviewAndSearch()
        if let out = env["TAPKITE_WORKSPACE_SNAPSHOTS"], !out.isEmpty {
            try render(to: URL(fileURLWithPath: out, isDirectory: true))
        }
        print("WorkspaceTests \(count - errors)/\(count)")
        if errors != 0 { exit(1) }
    }

    // 独立应用身份。仅在显式选择时短暂显示真实窗口，普通离屏截图不注册 Dock。
    static func dockLifecycle() {
        NSApp.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let controller = SettingsWindowController(model: SettingsModel(loginItem: .offline, serviceProbe: .preview))
        check(NSApp.activationPolicy() == .accessory, "后台启动不显示 Dock")
        controller.show(page: .touch)
        pump(0.4)
        guard let window = NSApp.windows.first(where: { $0.delegate === controller }) else {
            check(false, "主窗口已创建")
            return
        }
        check(window.isVisible && NSApp.activationPolicy() == .regular, "打开主窗口显示 Dock")
        window.miniaturize(nil)
        pump(0.6)
        check(window.isMiniaturized && NSApp.activationPolicy() == .regular, "最小化保留应用图标")
        controller.show(page: .touch)
        pump(0.6)
        check(!window.isMiniaturized && window.isVisible && NSApp.activationPolicy() == .regular, "恢复主窗口")
        window.performClose(nil)
        pump(0.4)
        check(!window.isVisible && NSApp.activationPolicy() == .accessory, "关闭窗口回到菜单栏")
        controller.show(page: .touch)
        pump(0.3)
        check(window.isVisible && NSApp.activationPolicy() == .regular, "重复打开恢复图标")
        window.close()
        controller.show(page: .touch)
        pump(0.4)
        check(window.isVisible && NSApp.activationPolicy() == .regular, "紧接关闭的重新打开不会被延迟回调覆盖")
        window.close()
        pump(0.3)
        check(NSApp.activationPolicy() == .accessory, "重复关窗隐藏图标")
    }

    static func navigation() throws {
        check(WorkspaceLaunch.destination(background: false, onboarded: false) == .introduction, "首次主动打开")
        check(WorkspaceLaunch.destination(background: false, onboarded: true) == .overview, "老用户冷启动")
        for hasGuide in [false, true] {
            check(WorkspaceLaunch.destination(background: true, onboarded: hasGuide) == .background, "登录启动不抢焦点")
        }
        check(!WorkspaceLaunch.isBackground(nil), "双击启动")
        for code in [keyAELaunchedAsServiceItem, keyAELaunchedAsLogInItem] {
            let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(NSAppleEventDescriptor(enumCode: code), forKeyword: keyAEPropData)
            check(WorkspaceLaunch.isBackground(event), "登录来源 \(code)")
        }
        let prefs = UserDefaults.standard
        let domain = "TapKite.FirstReport.\(UUID().uuidString)"
        let setup = UserDefaults(suiteName: domain)!
        defer { setup.removePersistentDomain(forName: domain) }
        setup.set(true, forKey: "dreamEnabled")
        setup.set(true, forKey: "keepHistory")
        check(!WorkspaceLaunch.permitsAutomaticReport(setup), "未经过引导时禁止自动整理")
        for invalid: Any in ["yes", 1, 2.0, Data([0,1])] {
            setup.set(invalid, forKey: "onboarded")
            check(!WorkspaceLaunch.permitsAutomaticReport(setup), "不能把异常引导标记当作已完成")
        }
        setup.set(true, forKey: "onboarded")
        check(WorkspaceLaunch.permitsAutomaticReport(setup), "已有标记且两个开关都开启")
        for key in ["keepHistory", "dreamEnabled"] {
            setup.set(false, forKey: key)
            check(!WorkspaceLaunch.permitsAutomaticReport(setup), "开关变化阻止自动整理 \(key)")
            setup.set(true, forKey: key)
        }
        prefs.removeObject(forKey: "workspaceAppearance")
        prefs.removeObject(forKey: "onboarded")
        prefs.removeObject(forKey: AgentSessionsConfig.defaultsKey)
        check(AgentSessionsConfig.load().enabled, "新安装默认勾选其它项目的进展")
        check(ACPModelKeys.defaultModel(.codex, fast: false) == "gpt-6.3-astra", "Codex 默认执行模型")
        check(ACPModelKeys.defaultEffort(.codex, fast: false, model: "") == "high", "Codex 默认执行推理等级")
        check(WorkspaceAppearance.saved == .system, "默认跟随系统")
        let m = SettingsModel(preview: true)
        for appearance in WorkspaceAppearance.allCases {
            m.appearance = appearance
            check(WorkspaceAppearance.saved == appearance, "外观保存 \(appearance)")
        }
        m.appearance = .system
        check(m.page == .overview && m.onboarding == nil, "原生主窗口默认页")
        m.presentGuide(practice: false)
        check(m.onboarding?.step == .intro && m.firstWelcome, "欢迎页显示范围说明")
        m.guideScene = .rewrite
        m.device = .mouse
        m.configureDuringGuide(.ai)
        check(m.preferencesBackTitle == "返回引导", "欢迎页中途设置后返回引导")
        m.guideScene = .summary
        m.device = .trackpad
        m.backFromPreferences()
        check(!m.connectingAI && m.onboarding != nil, "连接服务后回到原引导")
        check(m.guideScene == .rewrite && m.device == .mouse, "练习位置与设备不被预览改变")
        m.finishGuide(.overview)
        check(!WorkspaceLaunch.completedGuide() && m.firstWelcome, "首次引导不能直接结束")
        m.openWorkspace(.records)
        check(m.firstWelcome && m.onboarding?.step == .intro, "菜单进入记录不能跳过首次引导")
        m.micStatus = .authorized
        m.speechStatus = .authorized
        m.onboarding?.step = .finish
        m.finishGuide(.overview)
        check(prefs.bool(forKey: "onboarded") && m.onboarding == nil && m.page == .overview, "完成授权和练习步骤进入概览")
        m.presentGuide(practice: true)
        check(m.onboarding?.step == .practice && !m.firstWelcome, "指南可跳入真练习")
        check(m.practiceReturnTitle == "返回概览", "概览进入独立练习沿原路退出")
        m.finishGuide(.overview)
        for page in SettingsPage.primary + [.guide] {
            m.navigate(page)
            m.navigate(.touch)
            check(m.preferencesReturn == page, "保留来源 \(page)")
            m.navigate(.typing)
            check(m.guideScene == .typing, "语音输入预览")
            m.navigate(.ai)
            check(m.guideScene == .summary, "AI 预览")
            m.navigate(.general)
            m.navigate(.projects)
            m.backFromPreferences()
            check(m.page == .general, "项目范围返回通用")
            m.backFromPreferences()
            check(m.page == page, "设置返回来源")
        }
        m.navigate(.daily)
        m.navigate(.projects)
        m.backFromPreferences()
        check(m.page == .daily, "日报切范围后原路返回")
        m.navigate(.memory, fromReport: true)
        check(m.memoryFromReport, "从报告打开记忆")
        m.navigate(.memory)
        check(!m.memoryFromReport, "侧栏不保留伪返回入口")
        m.navigate(.guide)
        m.presentGuide(practice: true)
        check(m.practiceReturnTitle == "返回手势指南", "独立练习未授权返回演示时应标明来源")
        m.onboarding?.completed = [.window, .desktop]
        m.guideScene = .rewrite
        m.device = .mouse
        m.configureDuringGuide(.ai)
        m.guideScene = .summary
        m.device = .trackpad
        m.navigate(.general)
        m.navigate(.projects)
        m.suspendGuide()
        check(!m.connectingAI && m.onboarding?.step == .practice, "嵌套三层时关窗保留重练步骤")
        check(m.onboarding?.completed == [.window, .desktop] && m.device == .mouse && m.guideScene == .rewrite, "已练项目、设备与场景均恢复")
        m.finishGuide()
        check(m.page == .guide && m.onboarding == nil, "从手势指南练习回指南")
        m.presentGuide(practice: false)
        m.onboarding?.step = .permissions
        m.suspendGuide()
        check(m.onboarding?.step == .permissions, "首次授权页临时关闭后重开保留步骤")
        m.finishGuide()
        check(m.page == .overview, "完整流程回概览")
        var state = SMAppService.Status.notRegistered
        var opens = 0, calls = 0
        let login = SettingsModel(preview: true, loginItem: WorkspaceLoginItem(read: { state }, update: { enabled in
            calls += 1
            if calls == 1 { throw CocoaError(.fileWriteNoPermission) }
            state = enabled ? .requiresApproval : .notRegistered
        }, openSettings: { opens += 1 }))
        login.launchAtLogin = true
        check(!login.launchAtLogin && login.loginMessage != nil, "注册失败按系统状态复位并提示")
        login.launchAtLogin = true
        check(!login.launchAtLogin && login.loginMessage?.contains("允许") == true, "待批准不显示已开启")
        login.launchAtLogin = true
        check(calls == 2 && opens == 1, "待批准点击开关直达系统，不重复注册")
        state = .enabled
        login.refreshLoginItem()
        check(login.launchAtLogin && login.loginMessage == nil, "回到 App 反映系统批准")
        login.launchAtLogin = false
        check(!login.launchAtLogin && login.loginMessage == nil && calls == 3, "关闭登录项")
        for i in 0...14 {
            let seconds = Double(6 + i) / 20
            check(HoldDurationSlider.snap(seconds) == seconds, "0.05 秒步长 \(i)")
        }
        check(HoldDurationSlider.snap(0.20) == 0.30 && HoldDurationSlider.snap(1.32) == 1, "长按滑块端点")
    }

    static func records() {
        let id = UUID()
        let c = ConversationRecord(id: id, started: before(8), updated: before(0), agent: "Codex", app: "预览",
            scene: "上周的便签", fieldText: "草稿", turns: [
                .init(role: .user, text: MatterChat.opening(Matter(id: "memo", title: "改文案"), file: "/Samples/memo.md")),
                .init(role: .assistant, text: "要点 Beta", tools: ["读文件"], error: "没有权限")])
        let v = VoiceRecord(id: id, date: before(1), kind: .dictation, text: "是一条语音", app: "备忘录", result: "未填入", ok: false)
        let empty = WorkspaceRecord.voice(VoiceRecord(kind: .dictation, text: " \n ", result: "未检测到声音", ok: false))
        let blank = WorkspaceRecord.voice(VoiceRecord(kind: .dictation, text: "", result: "   ", ok: false))
        check(empty.title == "未检测到声音" && empty.symbol == "exclamationmark.circle", "没有原文时直接提示失败原因")
        check(empty.warning == nil && empty.recoverableText == nil, "空内容不重复警告也不提供空复制")
        check(blank.title == "没有识别到文字" && blank.recoverableText == nil, "缺少原因时仍有清晰的标题")
        check(WorkspaceRecord.voice(v).recoverableText == v.text && WorkspaceRecord.voice(v).warning == "写入失败", "有原文时可以恢复")
        func rows(_ f: RecordFilter) -> [WorkspaceRecord] {
            WorkspaceRecord.rows(conversations: [c], voice: [v], filter: f)
        }
        check(rows(.init()).map(\.id) == [.conversation(id), .voice(id)], "两个资料库相同 UUID 也不能合并")
        check(rows(.init(kind: .voice)).map(\.id) == [.voice(id)], "筛选语音")
        check(rows(.init(kind: .conversations)).map(\.id) == [.conversation(id)], "筛选对话")
        check(rows(.init(kind: .voice, type: .ai)).isEmpty, "按语音类型细分")
        check(rows(.init(kind: .all, day: before(0))).map(\.id) == [.conversation(id)], "按更新日")
        check(rows(.init(kind: .all, day: before(8))).isEmpty, "开始日期不同")
        for token in ["改文案", "beta", "预览", "草稿", "读文件", "上周的便签", "没有权限", "CoDeX"] {
            check(rows(.init(query: token)).map(\.id) == [.conversation(id)], "查对话 \(token)")
        }
        for token in ["是一条", "备忘录", "未填入", "语音输入"] {
            check(rows(.init(query: token)).map(\.id) == [.voice(id)], "查语音 \(token)")
        }
        check(WorkspaceRecord.conversation(c).title == "接着聊「改文案」这件事", "去掉事项内部标记")
        check(!WorkspaceRecord.plainText(c).contains("接着聊事项") && WorkspaceRecord.plainText(c).contains("没有权限"), "复制对话保留错误")
        let quote = ConversationTurn(role: .user, text: "请保留【接着聊事项：memo】原文")
        check(WorkspaceRecord.turnText(quote, index: 0) == quote.text, "非系统开场不做改写")
        check(WorkspaceRecord.turnText(c.turns[0], index: 2) == c.turns[0].text, "用户追问中的逐字引用不做改写")
        check(WorkspaceRecord.voice(v).warning == "写入失败", "听写失败")
        var background = c
        background.id = UUID()
        background.app = "TapKite 后台整理"
        var task = c
        task.id = UUID()
        task.app = UnattendedRun.appName
        for (kind, source, expected) in [(WorkspaceRecordKind.all, Optional<BackgroundRecordSource>.none, 4), (.background, nil, 2),
                                         (.conversations, nil, 1), (.voice, nil, 1), (.background, .task, 1), (.background, .report, 1)] {
            let result = WorkspaceRecord.rows(conversations: [task, c, background], voice: [v], filter: .init(kind: kind, source: source))
            check(result.count == expected, "区分系统产出与用户内容 \(kind)")
        }
        check(WorkspaceDigest.Activity.scope([background, task], []) == .background, "自动任务不会抢个人图表")
        for (cc, vv, scope) in [([c, background], [v], WorkspaceDigest.Activity.personal),
                               ([background], [v], .voice), ([background], [], .background), ([], [v], .voice)] {
            check(WorkspaceDigest.Activity.scope(cc, vv) == scope, "概览内容优先级 \(scope)")
            let all = WorkspaceRecord.rows(conversations: cc, voice: vv, filter: RecordFilter(kind: scope.kind))
            check(all.count == 1, "图表来源不混淆 \(scope)")
            for day in WorkspaceDigest.week(all.map(\.date), now: now) {
                let rows = WorkspaceRecord.rows(conversations: cc, voice: vv, filter: RecordFilter(kind: scope.kind, day: day.id))
                check(rows.count == day.count, "图表和记录日历一致 \(scope) / \(day.id)")
            }
        }
        let state = WorkspaceRecordsState()
        state.open(.voice, selection: .voice(id), day: now)
        state.filter.type = .dictation
        state.filter.query = "abc"
        state.switchKind(.conversations)
        check(state.selection == nil && state.filter.type == nil && state.filter.query == "abc" && state.filter.day == now, "切换保留范围，清理子筛选")
        state.open(.all)
        check(state.filter == RecordFilter(), "重新打开清除旧过滤")
        state.open(.conversations, day: now)
        state.switchKind(.voice)
        check(state.filter.source == nil && state.filter.day == now, "跨种类保留日期，不串入对话来源")
        let history = History(dir: nil)
        history.loadSamples()
        let ids = history.conversations.map(\.id)
        history.clearVoice()
        check(history.voice.isEmpty && history.conversations.map(\.id) == ids && !ids.isEmpty, "清空语音不影响对话")
    }

    static func overviewAndSearch() throws {
        let values = [before(9), before(6), before(6), before(3), now, now, now]
        let week = WorkspaceDigest.week(values, now: now)
        check(week.map(\.count) == [2, 0, 0, 1, 0, 0, 3], "按当地日历分桶并排除更早记录")
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
        func next(_ hour: Int, last: Date? = nil, attempt: DreamAttempts? = nil) -> String {
            ReportTiming.next(now: noon, calendar: calendar, hour: hour, lastRun: last, attempts: attempt)
        }
        check(next(15).contains("今天 15:00") && next(4).contains("等待空闲"), "今日计划与已到点待运行")
        check(next(4, last: noon).contains("明天 04:00"), "已完成当日整理后显示下一日")
        let retry = DreamAttempts(day: DreamSchedule.dayString(noon, calendar), nextTry: noon.addingTimeInterval(900))
        check(next(4, attempt: retry).contains("12:15"), "重试时间优先于空闲提示")
        check(WorkspaceDigest.week([], now: now).count == 7, "空白周也有7日")
        let matters = [Matter(id: "b", title: "2", status: .paused), Matter(id: "a", title: "1", status: .waiting, waitingOn: "小鹿"),
                       Matter(id: "c", title: "3", status: .done), Matter(id: "d", title: "4", status: .active)]
        check(WorkspaceDigest.tracking(matters).map(\.id) == ["d","a","b"], "事项状态顺序和排除已办")
        check(WorkspaceDigest.detail(matters[1]).contains("小鹿"), "等待事项显示真实对象")
        var report = ReportMeta(kind: .daily, name: "2025-12-01", date: before(1), headline: "已归档", summary: "概括", stats: DreamStats(), notes: [])
        check(!WorkspaceDigest.brief(report, now: now).label.contains("今日"), "不把昨天的报告显示为今日")
        report.date = now
        check(WorkspaceDigest.brief(report, now: now).label == "今日日报", "今日日报")
        var digest = report
        let blog = ReportMatterLine(id: "blog", title: "博客主题", change: "已做三套配色，待选", outcome: "", changed: [])
        let files = ReportMatterLine(id: "files", title: "整理下载", change: "有 23 个旧安装包，待核对", outcome: "", changed: [])
        digest.matters = [blog]
        check(WorkspaceDigest.brief(digest, now: now).body == blog.change, "单项进度保留与标题对应的摘要")
        digest.matters = [blog, blog, files]
        check(WorkspaceDigest.keepUnitsTogether("6.1 GB，2 MiB，5 个") == "6.1\u{00A0}GB，2\u{00A0}MiB，5 个", "容量数字与单位不换行")
        let distinct = WorkspaceDigest.brief(digest, now: now)
        check(distinct.title == "2 件事项有进展" && distinct.body.isEmpty && distinct.changes == [blog, files],
              "多件进度按 ID 分行，保留各自标题与进展")
        let safe = ReportStore(root: AgentMemory.root.appendingPathComponent("test-reports"))
        try fm.createDirectory(at: safe.dailyDir, withIntermediateDirectories: true)
        let path = safe.markdownURL(.daily, report.name)
        try "示例正文".write(to: path, atomically: true, encoding: .utf8)
        check(WorkspaceIndex.body(report, store: safe) == "示例正文", "本机报告全文读取")
        try fm.removeItem(at: path)
        try fm.createSymbolicLink(at: path, withDestinationURL: AgentMemory.root)
        check(WorkspaceIndex.body(report, store: safe) == nil, "报告搜索不跟随符号链接")
        report.name = "../../outside"
        check(WorkspaceIndex.body(report, store: safe) == nil, "不接受任意路径")
        let list = (0..<10).map { i in
            WorkspaceIndex.Entry(id: .matter(String(i)), scope: .matter, symbol: "doc", title: i == 7 ? "博客 Theme" : "写作", when: "12/8", terms: ["博客 theme"])
        }
        check(WorkspaceIndex.results(list, scope: .all, query: "博客 theme").first?.id == .matter("7"), "标题优先与多关键词")
        check(WorkspaceIndex.results(list, scope: .all, query: "博客 12/8").count == 10, "搜索跨字段")
        check(WorkspaceIndex.results(list, scope: .conversation, query: "博客").isEmpty, "限制查找范围")
        check(WorkspaceIndex.results(list, scope: .all, query: "").count == 1, "默认只展示每类代表项")
        let m = SettingsModel(preview: true)
        WorkspaceIndex.Link.report(.weekly, "2026-W49", 1).open(m)
        check(m.page == .daily && DailyPageNavigator.shared.target?.projectIndex == 1, "直接定位项目")
        DailyPageNavigator.shared.target = nil
        WorkspaceIndex.Link.memory(.skill("skill")).open(m)
        check(m.page == .memory && MemoryPageNavigator.shared.selectedTarget == .skill("skill"), "技能定位")
        MemoryPageNavigator.shared.selectedTarget = nil
        let id = UUID()
        WorkspaceIndex.Link.record(.voice(id)).open(m)
        check(m.page == .records && m.records.selection == .voice(id), "语音定位")
        let history = History(dir: nil)
        history.loadSamples()
        let definition = TaskDefinition(utterance: "汇总南港评审议程",
                                        context: TaskContext(excerpt: "建任务时的私有选区", note: "按南港项目的二轮反馈整理"),
                                        trigger: .daily(hour: 9, minute: 0), enabled: false, created: now)
        let task = TapKiteTask(def: definition, state: TaskState())
        let result = ConversationRecord(id: task.id, agent: "Codex", app: UnattendedRun.appName,
                                        fieldText: "未展示的原输入框",
                                        turns: [.init(role: .user, text: definition.utterance),
                                                .init(role: .assistant, text: "第一段\n🗂️ 设计复盘内容已归档")])
        let index = WorkspaceIndex.load(.init(reports: safe, matters: m.dailyStore.matterStore, memory: AgentMemory.memoryDir,
                                              skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir,
                                              conversations: history.conversations + [result], voice: history.voice, tasks: [task]))
        check(WorkspaceIndex.results(index, scope: .conversation, query: "Log").count == 1, "跨页搜索真实历史正文")
        let daily = WorkspaceIndex.Entry(id: .report(.daily, "2025-12-01", nil), scope: .daily, symbol: "doc.text",
                                         title: definition.utterance, when: "12/1", terms: [])
        let sameTitle = WorkspaceIndex.results(index + [daily], scope: .all, query: definition.utterance)
        check(sameTitle.map(\.label) == ["自动任务", "任务结果", "日报"], "同名定义、结果与日报不混淆，定义优先")
        check(sameTitle.first?.id == .task(task.id) && sameTitle.first?.when == "已停用", "暂停任务仍能直接找到")
        let note = WorkspaceIndex.results(index, scope: .task, query: "南港 二轮")
        check(note.count == 1 && note.first?.snippet?.contains("二轮反馈") == true, "任务标题和说明联合命中，仅列出任务定义")
        check(WorkspaceIndex.results(index, scope: .task, query: "私有选区").isEmpty, "创建时的选区不进入搜索")
        let turn = WorkspaceIndex.results(index, scope: .all, query: "设计复盘内容").first
        check(turn?.id == .record(.conversation(result.id)) && turn?.snippet == "第一段 🗂️ 设计复盘内容已归档",
              "显示实际命中段落，保留复合字符并折叠换行")
        check(WorkspaceIndex.results(index, scope: .all, query: "未展示的原输入框").first?.snippet == nil,
              "不展示附带的原输入框内容")
        m.resumeTaskAfterSettings = true
        sameTitle.first?.id.open(m)
        check(m.page == .tasks && TasksPageNavigator.shared.target == task.id && !m.composingTask,
              "任务链接只跳转到详情，不开启任务创建面板")
        TasksPageNavigator.shared.target = nil
    }

    static func pump(_ seconds: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
    static func render(to output: URL) throws {
        let driver = WorkspaceOfflineDriver()
        RecordConversations.driver = driver
        defer {
            check(driver.sends == 0, "页面加载不会调用 AI")
            RecordConversations.driver = nil
        }
        let historyDir = AgentMemory.root.appendingPathComponent("history")
        try populateHistory(historyDir)
        let history = History(dir: historyDir)
        let model = SettingsModel(preview: true)
        model.axTrusted = true
        model.micStatus = .authorized
        model.speechStatus = .authorized
        model.rewriteAgent = "codex"
        model.refreshAgent(.codex, signedIn: true)
        let projects = [
            AgentDiscoveredProject(root: "/Samples/blog", name: "博客", agents: [AgentSessions.codex], sessions: 6, last: before(2)),
            AgentDiscoveredProject(root: "/Samples/notes", name: "读书笔记", agents: AgentSessions.allAgents, sessions: 3, last: before(4)),
            AgentDiscoveredProject(root: "/Samples/design", name: "配色方案", agents: [AgentSessions.claudeCode], sessions: 1, last: before(1))
        ]
        model.projects = DailyAgentsModel(load: { AgentSessionsConfig().initialSelection(Array(projects.prefix(2)), now: now) },
                                         save: { _ in }, discover: { projects })
        let sample = DailyStore.load(reports: model.dailyStore.reportStore, matters: model.dailyStore.matterStore, dismissed: { [] })
        model.dailyStore.apply(sample)
        if env["TAPKITE_WORKSPACE_REPORTS"] != nil {
            check(sample.reports.count >= 2 && sample.matters.count >= 3, "读取隔离报告与事项")
        }
        print("样例　对话 \(history.conversations.count)，语音 \(history.voice.count)，日报及周报 \(sample.reports.count)，事项 \(sample.matters.count)，任务 \(TaskStore.shared.tasks.count)")
        let w = SettingsWindowController.makeWindow(model: model, history: history, create: WorkspaceOffscreenWindow.make)
        w.setFrameOrigin(NSPoint(x: -6200, y: -6200))
        w.orderBack(nil)
        defer { w.orderOut(nil) }
        pump(0.65)
        check(w.contentMinSize.width == 880 && w.contentMinSize.height == 600, "最小窗口尺寸")
        let modes = (env["TAPKITE_WORKSPACE_MODES"] ?? "light dark").split(separator: " ").map(String.init)
        for mode in modes {
            let dark = mode.contains("dark")
            let small = mode.contains("small")
            let dest = output.appendingPathComponent(mode, isDirectory: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.setContentSize(small ? NSSize(width: 880, height: 600) : NSSize(width: 1060, height: 680))
            w.setFrameOrigin(NSPoint(x: -6200, y: -6200))
            let names = env["TAPKITE_WORKSPACE_PAGES"]?.split(separator: " ").map(String.init)
            if names?.contains("service-controls") == true {
                try serviceControls(w, model, dest)
                continue
            }
            if names?.contains("service-trace") == true {
                try serviceTrace(w.appearance, dest: dest)
                continue
            }
            if names?.contains("scope") == true {
                try firstScope(w, model, projects, dest)
                continue
            }
            if names?.contains("edges") == true {
                try edges(w.appearance, size: w.frame.size, dest: dest)
                continue
            }
            if names?.contains("trial") == true { try taskCards(w.appearance, dest: dest) }
            if names?.contains("interaction") == true && !small {
                try interactions(w, model, history, dest)
                continue
            }
            func snap(_ name: String, wait: Double = 0.48, _ setup: () -> Void = {}) throws {
                if let names, !names.contains(name) { return }
                setup()
                pump(wait)
                try save(w, to: dest, name: name)
            }
            try snap("home") { model.navigate(.overview) }
            try snap("daily") { WorkspaceIndex.Link.report(.daily, "2026-12-08", nil).open(model) }
            try snap("project") { WorkspaceIndex.Link.report(.daily, "2026-12-08", 0).open(model) }
            try snap("weekly") { WorkspaceIndex.Link.report(.weekly, "2026-W49", nil).open(model) }
            try snap("matter") { WorkspaceIndex.Link.matter("blog-theme").open(model) }
            try snap("memory", wait: 0.75) { model.navigate(.memory) }
            try snap("records") { model.showRecords(.all) }
            if names?.contains("record-pill") == true, let record = history.conversations.first {
                try captureRecordPill(record, appearance: w.appearance, dest: dest)
            }
            try snap("voice") { model.showRecords(.voice) }
            try snap("starred") { model.showRecords(.starred) }
            try snap("followup") {
                model.showRecords(.voice, selection: history.voice.first { $0.conversation != nil }.map { .voice($0.id) })
            }
            try snap("dialog") {
                model.showRecords(.conversations, selection: history.conversations.first.map { .conversation($0.id) })
            }
            model.records.open(.all)
            try snap("tasks", wait: 0.65) { model.navigate(.tasks) }
            try snap("guide") { model.guideScene = .window; model.navigate(.guide) }
            try snap("touch", wait: 0.65) { model.guideScene = .window; model.navigate(.touch) }
            try snap("desktop", wait: 0.65) { model.navigate(.touch); model.guideScene = .desktop }
            try snap("typing", wait: 0.65) { model.navigate(.typing) }
            try snap("ai", wait: 0.65) { model.navigate(.ai) }
            try snap("permissions") { model.navigate(.permissions) }
            AppUpdater.shared.pretend(available: true)   // 正式打的包里多一行「自动更新」
            try snap("general") { model.navigate(.general) }
            try snap("projects") { model.navigate(.projects) }
            model.navigate(.overview)
            if names == nil || names!.contains("lookup") {
                model.showSearch = true
                pump(0.9)
                if let sheet = w.attachedSheet { try save(sheet, to: dest, name: "lookup") }
                else { check(false, "全局搜索打开 sheet") }
                model.showSearch = false
                pump(0.4)
            }
            model.micStatus = .notDetermined
            model.speechStatus = .notDetermined
            model.axTrusted = false
            UserDefaults.standard.removeObject(forKey: "onboarded")
            let previous = model.projects
            model.projects = DailyAgentsModel(load: { AgentSessionsConfig() }, save: { _ in }, discover: { projects })
            model.keepHistory = true
            model.dreamEnabled = true
            model.presentGuide(practice: false)
            try snap("intro") { model.onboarding?.step = .intro }
            try snap("grant") { model.onboarding?.step = .permissions }
            model.micStatus = .authorized
            model.speechStatus = .authorized
            model.axTrusted = true
            model.onboarding?.step = .practice
            for scene in PracticeScene.allCases {
                try snap("practice-" + scene.rawValue, wait: 0.8) { model.guideScene = scene }
            }
            model.onboarding?.step = .finish
            try snap("finish")
            model.finishGuide(.overview)
            model.projects = previous
            print("已完成 \(mode)"); fflush(stdout)
        }
    }

    static func populateHistory(_ dir: URL) throws {
        let convDir = dir.appendingPathComponent("conversations")
        try fm.createDirectory(at: convDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let examples = [
            ("梳理产品访谈里的高频问题", "备忘录", "com.apple.Notes"),
            ("给博客挑一套配色", "预览", "com.apple.Preview"),
            ("整理评审会议纪要", "备忘录", "com.apple.Notes"),
            ("核对下载文件夹的清单", "访达", "com.apple.finder"),
            ("校对新版博客的标题", "文本编辑", "com.apple.TextEdit"),
            ("查看下周计划", "日历", "com.apple.iCal"),
            ("读书笔记要点", "备忘录", "com.apple.Notes")
        ]
        var firstID: UUID?
        for (i, (entry, app, bundleID)) in examples.enumerated() {
            let date = before([0,0,1,1,2,4,6][i], minutes: i * 10 + 1)
            var record = ConversationRecord(started: date, updated: date, agent: "Codex", app: app, bundleID: bundleID)
            record.turns = [.init(role: .user, text: entry, date: date),
                            .init(role: .assistant, text: i == 0 ? "访谈里反复出现了两个问题。\n\n- 第一次打开，不知道从哪开始。\n- 换了设备，想重新练一次长按。" : "整理在这份备忘里。", date: date)]
            // 隔几天才跟进一次的两件事标了星：概览、记录页的「星标」从这里取
            if i == 2 || i == 5 { record.starred = date }
            if i == 0 { firstID = record.id }
            try encoder.encode(record).write(to: convDir.appendingPathComponent(record.id.uuidString + ".json"))
        }
        let list: [VoiceRecord] = [
            VoiceRecord(date: before(0, minutes: 15), kind: .ai, text: "这一页的问题也加进去", app: "预览", bundleID: "com.apple.Preview",
                        result: "接着问已有的对话", ok: true, conversation: firstID,
                        scene: "应用：预览（com.apple.Preview）\n窗口：访谈第二轮.pdf\n【手指按着的文字】\n第一次打开时，不知道该先做什么。", fieldText: nil),
            VoiceRecord(date: before(0, minutes: 21), kind: .dictation, text: "明天十点见，我会提前十五分钟到。", app: "信息", bundleID: "com.apple.MobileSMS", result: "已输入", ok: true),
            VoiceRecord(date: before(0, minutes: 30), kind: .command, text: "把备忘录窗口移到左边", app: "备忘录", bundleID: "com.apple.Notes", result: "已靠左", ok: true),
            VoiceRecord(date: before(0, minutes: 45), kind: .command, text: "打开日历", result: "已打开", ok: true),
            VoiceRecord(date: before(1), kind: .dictation, text: "给我留一份上周的纪要", app: "信息", bundleID: "com.apple.MobileSMS", result: "找不到输入框", ok: false)
        ]
        try encoder.encode(list).write(to: dir.appendingPathComponent("voice.json"))
    }

    static func save(_ w: NSWindow, to dir: URL, name: String) throws {
        // 系统合成器可能在屏外表单返回透明图，直接读取表单真实的 AppKit 视图。
        if w.sheetParent != nil, let frame = w.contentView?.superview {
            frame.layoutSubtreeIfNeeded()
            guard let pixels = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
                check(false, "无法取得表单 \(name)"); return
            }
            frame.cacheDisplay(in: frame.bounds, to: pixels)
            try savePixels(pixels, w, to: dir, name: name)
            return
        }
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { fatalError("窗口截图不可用") }
        let capture = unsafeBitCast(sym, to: Capture.self)
        // 切换桌面或尺寸时，窗口服务器可能暂时返回过渡帧。仍对最终尺寸和内容作完整断言。
        func captureWindow() -> CGImage? {
            capture(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(w.windowNumber),
                    CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue)?.takeRetainedValue()
        }
        var frame = captureWindow()
        for _ in 0..<8 {
            if let frame, abs(CGFloat(frame.width) / w.backingScaleFactor - w.frame.width) < 2,
               abs(CGFloat(frame.height) / w.backingScaleFactor - w.frame.height) < 2 { break }
            pump(0.08)
            frame = captureWindow()
        }
        guard let img = frame else {
            check(false, "无法取得合成窗口 \(name)"); return
        }
        try savePixels(NSBitmapImageRep(cgImage: img), w, to: dir, name: name)
    }
    static func savePixels(_ pixels: NSBitmapImageRep, _ w: NSWindow, to dir: URL, name: String) throws {
        check(abs(CGFloat(pixels.pixelsWide) / w.backingScaleFactor - w.frame.width) < 2, "窗口宽度 \(name)")
        check(abs(CGFloat(pixels.pixelsHigh) / w.backingScaleFactor - w.frame.height) < 2, "窗口高度 \(name)")
        var brightness = Set<Int>()
        for y in stride(from: 3, to: pixels.pixelsHigh, by: max(1, pixels.pixelsHigh / 32)) {
            for x in stride(from: 3, to: pixels.pixelsWide, by: max(1, pixels.pixelsWide / 40)) {
                if let color = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 {
                    brightness.insert(Int(color.brightnessComponent * 255))
                }
            }
        }
        check(brightness.count > 3, "\(name) 有可见内容，非透明帧或单色帧")
        try pixels.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
        print("\(name) \(pixels.pixelsWide)×\(pixels.pixelsHigh)")
        fflush(stdout)
    }
}

AppWiring.connect(applyEnabled: { AppController.shared.applyEnabled() })
try WorkspaceChecks.run()
