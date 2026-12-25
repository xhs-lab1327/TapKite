// 这里所有安装、语音和试跑均为替身，消息不出测试进程。
import AppKit

extension WorkspaceChecks {
    static func serviceLifecycle() {
        let prefs = UserDefaults.standard
        let key = "workspaceExplicitServiceSetup"
        for old in [true, false] {
            prefs.removeObject(forKey: key)
            prefs.set(old, forKey: "onboarded")
            check(WorkspaceLaunch.managesServiceSetup(prefs) == !old, "首次区分已有安装 \(old)")
            prefs.set(true, forKey: "onboarded")
            check(WorkspaceLaunch.managesServiceSetup(prefs) == !old, "完成或跳过引导不会改变安装授权 \(old)")
        }
        var pending: [(RewriteAgent, WorkspaceServiceProbe.Reply)] = []
        var installs: [WorkspaceServiceProbe.Reply] = []
        var warmups: [WorkspaceServiceProbe.WarmReply] = []
        var cancelled = 0
        let app = SettingsModel(preview: true, serviceProbe: .init(check: { pending.append(($0, $1)) },
            install: { _, done in installs.append(done); return { cancelled += 1 } }, warm: { warmups.append($0) }))
        app.rewriteAgent = "codex"
        app.refreshAgent(.codex, signedIn: false)
        check(!app.agentReady && app.service.phase == .signedOut, "尚未登录不下载")
        app.prepareService()
        check(installs.isEmpty, "尚未登录不能准备")
        pending.removeAll()
        app.refreshAgent(.codex, signedIn: true)
        app.refreshAgent(.codex, signedIn: true)
        check(pending.count == 1 && !app.agentReady, "检查合并")
        app.rewriteAgent = "claude"
        check(pending.count == 2 && pending[1].0 == .claude, "转到 Claude 会重新检测")
        pending[0].1(.success(()))
        check(!app.canUseCurrentService && app.service.agent == .claude, "旧服务的成功不能解锁另一个服务")
        pending[1].1(.failure(ACPRewriteError.nodeMissing(minMajor: 18)))
        check(app.agentInfo.contains("Node.js 18") && !app.service.canPrepare, "缺基础依赖时提示具体处理")
        let missing = ACPRewriteError.startFailed(.codex, "缺本机组件")
        app.rewriteAgent = "codex"
        pending.last!.1(.failure(missing))
        check(!app.canUseCurrentService && app.service.canPrepare && app.agentInfo.contains("联网下载"), "已登录但缺组件")
        check(installs.isEmpty, "切换设置只检查本地")
        app.prepareService()
        app.prepareService()
        app.refreshAgent(.codex, signedIn: true)
        check(app.service.phase == .preparing && installs.count == 1, "显式启动一次，检查不抢占准备")
        app.cancelServicePreparation()
        app.cancelServicePreparation()
        installs[0](.success(()))
        check(cancelled == 1 && !app.agentReady && app.service.canPrepare, "取消后迟到成功失效")
        app.prepareService()
        installs[1](.failure(missing))
        check(app.service.phase == .failed && app.service.canPrepare, "失败可重试")
        app.prepareService()
        app.rewriteAgent = "claude"
        installs[2](.success(()))
        check(cancelled == 2 && !app.agentReady && app.service.agent == .claude, "切换服务终止旧准备")
        pending.last!.1(.failure(missing))
        app.prepareService()
        let controller = SettingsWindowController(model: app)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        installs[3](.success(()))
        check(cancelled == 3 && app.service.phase == .missing, "关窗撤销准备且不接受晚到结果")
        app.prepareService()
        installs[4](.success(()))
        check(app.canUseCurrentService && !app.service.canPrepare, "准备完成才允许使用")
        app.prepareService()
        check(installs.count == 5 && cancelled == 3, "已准备时不重复调用")
        app.refreshAgent(.claude, signedIn: true)
        check(!app.canUseCurrentService && app.service.phase == .checking, "本机复查不沿用旧就绪状态")
        let beforeWarmup = pending.last!.1
        app.warmExistingService()
        beforeWarmup(.success(()))
        app.refreshAgent(.claude, signedIn: true)
        check(!app.canUseCurrentService && app.service.phase == .warming && app.agentInfo.contains("不会收音"),
              "旧用户预热期间不能被较早的检查或重查解锁")
        warmups[0](.claude, true)
        check(!app.canUseCurrentService, "预热结束后等新检查确认可用")
        app.refreshAgent(.claude, signedIn: true)
        pending.last!.1(.success(()))
        check(app.canUseCurrentService, "预热后验证通过才允许使用")
        app.warmExistingService()
        warmups[1](.claude, false)
        pending.last!.1(.success(()))
        check(app.service.phase == .startFailed && !app.canUseCurrentService && app.agentInfo.contains("启动未成功"),
              "命令存在但启动失败时不收音")
        let afterFailure = pending.count
        app.refreshAgent(.claude, signedIn: true)
        warmups[1](.claude, true)
        check(warmups.count == 2 && pending.count == afterFailure && !app.canUseCurrentService, "被动重查和晚到成功不会消除启动失败")
        app.refreshAgent(.claude, signedIn: false)
        check(app.service.phase == .signedOut, "登录失效优先显示登录路径")
        app.refreshAgent(.claude, signedIn: true)
        pending.last!.1(.failure(missing))
        check(app.service.canPrepare && !app.canUseCurrentService, "缺少组件时保留明确准备入口")
        app.prepareService()
        installs.last?(.success(()))
        check(!app.canUseCurrentService && app.service.phase == .startFailed, "补齐文件仍要确认能启动")
        app.retryService()
        check(warmups.count == 3 && app.service.phase == .warming, "显式重试会实际启动")
        app.rewriteAgent = "codex"
        warmups[2](.claude, true)
        pending.last!.1(.success(()))
        check(app.canUseCurrentService && app.service.agent == .codex, "切换后旧启动结果不影响新服务")
        app.rewriteAgent = "claude"
        pending.last!.1(.success(()))
        check(!app.canUseCurrentService && app.service.phase == .startFailed, "切回原服务仍不能通过文件检查解锁")
        app.retryService()
        warmups[3](.claude, true)
        check(!app.canUseCurrentService && app.service.phase == .checking, "重启成功继续复查本机组件")
        pending.last!.1(.success(()))
        check(app.canUseCurrentService, "重启和组件复查均成功才恢复 AI 手势")
        app.refreshAgent(.claude, signedIn: true)
        pending.last!.1(.failure(missing))
        check(!app.canUseCurrentService, "重新检查发现组件消失，停止手势")
        verifyQuickModelChanges()
        let enabled = Settings.shared.enabled
        Settings.shared.enabled = true
        let coordinator = Coordinator.shared
        let layer = TouchLayer.shared, previousAccess = layer.hasGlobalAccess
        let previousPrepare = coordinator.prepareAIGesture
        defer {
            layer.hasGlobalAccess = previousAccess
            coordinator.prepareAIGesture = previousPrepare
            Settings.shared.enabled = enabled
        }
        var intercepted = 0
        coordinator.prepareAIGesture = { intercepted += 1; return false }
        layer.hasGlobalAccess = { false }
        coordinator.touchLayerAIBegan(at: .zero)
        check(intercepted == 0 && coordinator.isIdle, "未授权时不检查 AI 服务、不采集输入")
        layer.hasGlobalAccess = { true }
        coordinator.touchLayerAIBegan(at: .zero)
        check(intercepted == 1 && coordinator.isIdle, "服务未就绪不录音，不启动上下文采集")
    }

    /// 用可挂起的预热替身检查快速配置变更，不接入本机的真实后端。
    private static func verifyQuickModelChanges() {
        let defaults = UserDefaults.standard
        let fast = ACPModelKeys.fast(.codex)
        let keys = [fast.model, fast.effort, ACPModelKeys.agent(.codex).model,
                    ACPModelKeys.agent(.codex).effort, ACPModelKeys.fast(.claude).effort]
        let originals = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in originals { defaults.set(value, forKey: key) } }
        var checks = [WorkspaceServiceProbe.Reply]()
        var changed = [(RewriteAgent, WorkspaceServiceProbe.WarmReply)]()
        var starts = [WorkspaceServiceProbe.WarmReply]()
        let app = SettingsModel(preview: true, serviceProbe: .init(
            check: { _, reply in checks.append(reply) },
            install: { _, _ in fatalError("切换快速配置不安装服务") },
            warm: { starts.append($0) },
            rewarm: { changed.append(($0, $1)) }, warmTimeout: 0.12))
        app.rewriteAgent = "codex"
        app.refreshAgent(.codex, signedIn: true)
        checks.last?(.success(()))
        check(app.canUseCurrentService, "切换配置前就绪")
        app.setModel(.codex, fast: false, "offline-author")
        app.setEffort(.claude, fast: true, "offline-effort")
        check(changed.isEmpty && starts.isEmpty && app.canUseCurrentService, "非快速配置和其它后端不干扰当前服务")
        app.setModel(.codex, fast: true, "offline-fast")
        check(changed.count == 1 && changed.first?.0 == .codex && !app.canUseCurrentService, "更换快速模型重建实际服务，检查前不可用")
        app.setEffort(.codex, fast: true, "offline-latest")
        changed.first?.1(.codex, true)
        check(changed.count == 2 && app.service.phase == .warming, "连续修改时废弃前一个预热结果")
        changed.last?.1(.codex, false)
        checks.last?(.success(()))
        check(app.service.phase == .startFailed && !app.canUseCurrentService, "快速配置启动失败不能沿用旧就绪")
        app.retryService()
        pump(0.21)
        check(starts.count == 1 && app.service.phase == .startFailed && !app.canUseCurrentService && app.warmDeadline == nil, "预热超时回到重试入口")
        starts.first?(.codex, true)
        check(app.service.phase == .startFailed, "超时后的回调无法解锁")
        app.retryService()
        starts.last?(.codex, true)
        checks.last?(.success(()))
        check(starts.count == 2 && app.canUseCurrentService, "新轮预热并重新核对后恢复")
    }

    static func sessionBoundary() {
        let app = SettingsModel(preview: true)
        let controller = SettingsWindowController(model: app)
        let reading = DailyPageNavigator.shared.reading(.report(.daily, "2026-11-24"))
        let events: [(String, () -> Void)] = [
            ("搜索", { app.showSearch = true }),
            ("失去焦点", { controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }),
            ("打开弹窗", { controller.windowWillBeginSheet(Notification(name: NSWindow.willBeginSheetNotification)) }),
            ("最小化", { controller.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification)) }),
            ("转到记忆", { app.navigate(.memory) }),
            ("关窗", { controller.windowWillClose(Notification(name: NSWindow.willCloseNotification)) })
        ]
        for (name, trigger) in events {
            app.navigate(.daily)
            reading.draft = "已手写的追问"
            app.taskDraft = "未发送的任务"
            var reply: ((Result<String, Error>) -> Void)?
            var stops = 0
            reading.begin { done in reply = done; return { stops += 1 } }
            check(reading.listening, "正在听写 \(name)")
            trigger()
            reply?(.success("迟到的听写"))
            pump(0.025)
            check(!reading.listening && stops == 1, "中断 \(name)")
            if name == "关窗" {
                check(reading.draft.isEmpty && reading.voiceError == nil && !app.showSearch, "关窗丢弃临时追问和异步结果")
                check(app.taskDraft == "未发送的任务" && !app.composingTask, "关窗保留本次运行中未发送的任务草稿")
            } else {
                check(reading.draft == "已手写的追问" && !app.taskDraft.isEmpty && reading.voiceError != nil, "短暂离开中止录音但保留手写 \(name)")
            }
        }
        for (mic, speech, names) in [(true, true, ""), (true, false, "语音识别"),
                                     (false, true, "麦克风"), (false, false, "麦克风和语音识别")] {
            check(WorkspaceVoiceDraft.missing(mic: mic, speech: speech) == names, "准确描述权限缺项 \(names)")
        }
    }

    static func reportFiles() throws {
        let store = ReportStore(root: AgentMemory.root.appendingPathComponent("metadata-tests"))
        var m = ReportMeta(kind: .daily, name: "2026-10-02", date: now, headline: "讨论", summary: "摘要", stats: DreamStats(), notes: [])
        let name = m.name
        for item in [name, name + "-10", name + "-2"] {
            m.name = item
            store.save(markdown: "第 \(item) 份", meta: m)
            check(store.load(.daily, item)?.markdown == "第 \(item) 份", "报告回读 \(item)")
        }
        check(store.list().map(\.meta.name) == [name + "-10", name + "-2", name], "同日多份按编号逆序")
        let meta = store.metaURL(.daily, name)
        let md = store.markdownURL(.daily, name)
        let data = try Data(contentsOf: meta)
        try data.write(to: store.metaURL(.daily, "异名"))
        check(store.meta(.daily, "异名") == nil, "元数据文件名和内部名字必须相符")
        try fm.createDirectory(at: store.weeklyDir, withIntermediateDirectories: true)
        try data.write(to: store.metaURL(.weekly, name))
        check(store.meta(.weekly, name) == nil, "类型不相符")
        try Data("{".utf8).write(to: meta)
        check(store.load(.daily, name) == nil, "损坏元数据")
        try fm.removeItem(at: meta)
        check(store.load(.daily, name) == nil, "元数据缺失")
        let ext = AgentMemory.root.appendingPathComponent("unrelated-fixture")
        try data.write(to: ext)
        try fm.createSymbolicLink(at: meta, withDestinationURL: ext)
        check(store.meta(.daily, name) == nil, "元数据不能从链接借入")
        try fm.removeItem(at: meta)
        try data.write(to: meta)
        try fm.removeItem(at: md)
        check(store.load(.daily, name) == nil, "正文缺失")
        try fm.createSymbolicLink(at: md, withDestinationURL: ext)
        check(store.readMarkdown(.daily, name) == nil, "拒绝正文链接")
        let original = store.dailyDir.deletingLastPathComponent().appendingPathComponent("moved-daily")
        try fm.moveItem(at: store.dailyDir, to: original)
        try fm.createSymbolicLink(at: store.dailyDir, withDestinationURL: original)
        check(store.list().isEmpty && store.load(.daily, name + "-2") == nil, "日报目录替换成链接后不读取")
    }
}
