// 数据缺失、授权中断、背景与前台交替的真实 NSWindow 检查，事件仅投递给临时测试程序。
import AppKit
import ServiceManagement

extension WorkspaceChecks {
    static func serviceControls(_ w: NSWindow, _ model: SettingsModel, _ dest: URL) throws {
        precondition(model.preview && w.frame.minX < -1000)
        let app = NSApp as! WorkspaceCheckApplication
        app.eventWindow = w
        let savedAgent = model.rewriteAgent, savedPermission = model.agentPermission
        defer {
            model.rewriteAgent = savedAgent
            model.agentPermission = savedPermission
            app.eventWindow = nil
        }
        let small = w.frame.width < 1000
        let input = Input(w: w, m: model, app: app)
        func shot(_ name: String, sheet: Bool = false) throws {
            pump(0.43)
            guard let target = sheet ? w.attachedSheet : w else {
                check(false, "没有显示 \(name)"); return
            }
            try save(target, to: dest, name: name)
        }
        func inspectToggle(_ task: TapKiteTask, _ active: Bool, _ scenario: String) {
            var states = [Int](), visited = Set<ObjectIdentifier>()
            func visit(_ object: Any) {
                guard let item = object as? NSObject, visited.insert(ObjectIdentifier(item)).inserted else { return }
                func read(_ selector: Selector) -> AnyObject? {
                    item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() : nil
                }
                let role = read(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String
                let label = read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String
                let identifier = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String
                if role == "AXCheckBox", identifier == "task.enabled.\(task.id)",
                   label == task.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines),
                   let state = read(#selector(NSAccessibilityProtocol.accessibilityValue)) as? NSNumber {
                    states.append(state.intValue)
                }
                for child in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? [] { visit(child) }
            }
            if let view = w.contentView { visit(view) }
            let saved = TaskStore.shared.task(task.id)?.def.enabled
            check(TaskStore.shared.task(task.id)?.def.permission == task.def.permission,
                  "启停和受阻不会更改授权范围 \(scenario)")
            print("任务开关 \(dest.lastPathComponent)/\(scenario).png · AXCheckBox · AXValue=\(states) · enabled=\(saved == true)")
            check(saved == active && states == [active ? 1 : 0], "任务开关与实际启停一致 \(scenario)")
        }
        for agent in RewriteAgent.allCases {
            for preference in ["auto", "ask", "full"] {
                let permission = ForegroundPermission(agent: agent, preference: preference)
                let modes = ACPAgentPrefs.modes(agent, preference)
                if [.pi, .dsh].contains(agent) {
                    check(permission.choices.isEmpty && agent.unattendedMode == nil &&
                          permission.note.contains("无法逐次确认"), "\(agent) 不显示无效权限选项")
                } else {
                    check(ACPAgentPrefs.modes(agent, permission.selection) == modes, "有效前台权限 \(agent), \(preference)")
                    check(!permission.note.contains("都先问"), "不承诺服务会逐次询问")
                    check(agent.unattendedMode == (agent == .codex ? "read-only" : "default"), "后台核对独立于前台权限")
                }
            }
        }
        model.rewriteAgent = "codex"
        model.navigate(.tasks)
        try shot("tasks")
        // 只改当前临时沙盒里复制的任务，下一种窗口尺寸仍从同一个成功结果开始。
        let store = TaskStore.shared
        guard let original = store.tasks.first else { return }
        let id = original.id, reason = RewriteAgent.codex.unattendedBlockedReason
        guard let log = store.runsURL(id), let testRoot = ProcessInfo.processInfo.environment["TAPKITE_CHECK_ROOT"],
              log.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: testRoot).resolvingSymlinksInPath().path + "/"),
              let successful = try? Data(contentsOf: log) else {
            check(false, "需要临时目录中的运行样例"); return
        }
        defer {
            store.waitForRecords()
            do { try successful.write(to: log, options: .atomic) }
            catch { check(false, "无法还原临时任务运行样例") }
            store.edit(id, by: .tapkite) { $0.permission = original.def.permission; $0.enabled = original.def.enabled }
            store.updateState(id) { $0 = original.state }
            model.navigate(.overview)
            pump(0.3)
        }
        inspectToggle(original, true, "tasks")
        input.click(small ? 826 : 988, 154)
        try shot("task-paused")
        inspectToggle(original, false, "task-paused")
        input.click(small ? 826 : 988, 154)
        try shot("task-resumed")
        inspectToggle(original, true, "task-resumed")
        let when = original.state.lastRun?.addingTimeInterval(7 * 86400) ?? Date()
        store.updateState(id) {
            $0.lastOK = false
            $0.lastRun = when
            $0.lastSummary = reason
            $0.attention = TaskAttention(since: when, why: reason, conversation: nil, needsService: true)
        }
        store.appendRun(TaskRunRecord(taskID: id, started: when, duration: 0, ok: false, summary: reason,
                                      reason: "定时", stopReason: "unattendedBlocked", error: reason))
        check(store.runs(for: id).first?.stopReason == "unattendedBlocked", "本次阻断保存在运行记录中")
        guard let blocked = store.task(id) else { check(false, "缺少受阻任务"); return }
        let status = TasksDisplay.status(blocked, running: false)
        let notice = TasksDisplay.notice(blocked, now: Date(), calendar: .current, autoRun: true)
        check(status.needsReview && status.label == "上次未能启动 AI", "后台权限失败不归类为普通错误")
        check(notice?.title == status.label && notice?.lines.first == reason && notice?.conversation == nil,
              "受阻详情说明权限，不指向过时的会话")
        try shot("task-blocked")
        inspectToggle(original, true, "task-blocked")
        input.click(small ? 302 : 413, 211)
        try shot("task-blocked-detail")
        model.navigate(.overview)
        pump(0.3)
        try successful.write(to: log, options: .atomic)
        store.updateState(id) { $0 = original.state }
        model.navigate(.tasks)
        pump(0.4)
        // 单独取一组已授权样例，不把变更权限当作开关操作的结果。
        store.edit(id, by: .tapkite) { $0.permission = .granted("可以更新本地评审议程") }
        try shot("task-granted")
        input.click(small ? 302 : 413, 154)
        try shot("task-granted-detail")
        model.navigate(.overview)
        pump(0.3)
        store.edit(id, by: .tapkite) { $0.permission = original.def.permission }
        model.agentPermission = "ask"
        model.rewriteAgent = "pi"
        model.navigate(.tasks)
        try shot("task-unsupported")
        input.click(small ? 766 : 933, 145)
        check(model.page == .ai, "任务受阻时可以直接切换服务")
        guard model.page == .ai else { return }
        try shot("ai-unattended")
        input.click(small ? 330 : 505, 410)
        try shot("models-unsupported", sheet: true)
        if w.attachedSheet != nil { input.key("\u{1b}", 53, sheet: true) }
        pump(0.3)
        check(model.agentPermission == "ask" && Settings.shared.agentPermission == "ask", "切换 Pi 不会重写前台偏好")
        model.rewriteAgent = "codex"
        check(model.agentPermission == "ask" && model.modelAgent == .codex, "切回 Codex 恢复原设置")
        model.agentPermission = "full"
        pump(0.35)
        input.click(small ? 330 : 505, 410)
        try shot("models-full", sheet: true)
        if w.attachedSheet != nil { input.key("\u{1b}", 53, sheet: true) }
        pump(0.3)
        model.rewriteAgent = "agy"
        let effective = ForegroundPermission(agent: model.modelAgent, preference: model.agentPermission)
        check(effective.selection == "auto" && !effective.choices.contains("full") && model.agentPermission == "full",
              "不支持完全放行的服务保留原始值，显示自动")

    }

    static func edges(_ appearance: NSAppearance?, size: NSSize, dest: URL) throws {
        let small = size.width < 1000
        let app = NSApp as! WorkspaceCheckApplication
        var login = SMAppService.Status.requiresApproval
        let item = WorkspaceLoginItem(read: { login }, update: { _ in throw CocoaError(.fileWriteNoPermission) }, openSettings: {})
        var checks = [WorkspaceServiceProbe.Reply](), installs = [WorkspaceServiceProbe.Reply]()
        var starts = [WorkspaceServiceProbe.WarmReply]()
        var cancels = 0
        let probe = WorkspaceServiceProbe(check: { _, reply in checks.append(reply) },
                                           install: { _, reply in installs.append(reply); return { cancels += 1 } },
                                           warm: { starts.append($0) })
        let m = SettingsModel(preview: true, loginItem: item, serviceProbe: probe)
        let history = History(dir: nil)
        let initial = m.keepHistory, schedule = m.dreamEnabled
        defer { m.keepHistory = initial; m.dreamEnabled = schedule }
        m.keepHistory = true
        m.axTrusted = true; m.micStatus = .authorized; m.speechStatus = .authorized
        m.dailyStore = DailyStore(live: false)
        m.rewriteAgent = "codex"
        m.refreshAgent(.codex, signedIn: true)
        let w = SettingsWindowController.makeWindow(model: m, history: history, create: WorkspaceOffscreenWindow.make)
        w.appearance = appearance
        w.setContentSize(size)
        w.setFrameOrigin(NSPoint(x: -6400, y: -6400))
        w.orderBack(nil)
        app.eventWindow = w
        defer { app.eventWindow = nil; w.orderOut(nil) }
        let input = Input(w: w, m: m, app: app)
        func page(_ name: String, after: Double = 0.36) throws {
            pump(after)
            try save(w, to: dest, name: name)
        }
        try page("home-first", after: 0.55)
        m.enabled = false
        try page("home-paused")
        m.enabled = true
        m.speechStatus = .denied
        try page("home-speech")
        m.micStatus = .denied
        m.axTrusted = false
        try page("home-permissions")
        m.navigate(.permissions)
        try page("permissions-denied")
        m.navigate(.overview)
        m.micStatus = .authorized; m.speechStatus = .authorized
        try page("home-ax")
        m.axTrusted = true
        m.keepHistory = false
        try page("home-disabled")
        m.navigate(.records)
        try page("no-history")
        m.dreamEnabled = true
        m.navigate(.daily)
        try page("daily-paused")
        m.dreamEnabled = false
        try page("daily-off")
        m.dreamEnabled = schedule
        m.keepHistory = true
        m.navigate(.general)
        try page("login-approval")
        login = .notRegistered
        m.refreshLoginItem()
        m.launchAtLogin = true
        try page("login-failed")
        login = .enabled
        m.refreshLoginItem()
        try page("login-enabled")
        m.navigate(.ai)
        // 第一笔检查刻意挂起超过三秒，先验证超时及迟到结果，再明确开始新一轮。
        try page("service-timeout")
        let oldProbe = checks.last
        oldProbe?(.success(()))
        check(!m.canUseCurrentService && m.agentInfo.contains("超时"), "超时后拒绝迟到的本机检查结果")
        input.click(small ? 224 : 281, 389)
        try page("service-checking")
        check(checks.count == 2 && m.service.phase == .checking && installs.isEmpty, "明确重新检查，不自动安装")
        checks.last?(.failure(ACPRewriteError.startFailed(.codex, "缺少组件")))
        try page("service-needed")
        check(m.service.phase == .missing && m.service.canPrepare, "缺少组件与检查超时分别给出对应操作")
        m.prepareService()
        try page("service-preparing")
        m.cancelServicePreparation()
        installs.last?(.success(()))
        check(cancels == 1 && m.service.canPrepare && !m.agentReady, "取消后的真实界面拒绝晚到就绪")
        m.prepareService()
        installs.last?(.failure(ACPRewriteError.adapterInstallFailed(.codex, "离线样例")))
        try page("service-failed")
        m.prepareService()
        installs.last?(.success(()))
        try page("service-ready")
        m.refreshAgent(.codex, signedIn: false)
        try page("service-signin")
        m.refreshAgent(.codex, signedIn: true)
        checks.last?(.failure(ACPRewriteError.nodeMissing(minMajor: 18)))
        try page("service-runtime")
        m.refreshAgent(.codex, signedIn: true)
        checks.last?(.success(()))
        check(m.canUseCurrentService && installs.count == 3, "三次明确准备，单纯切换与检查均不安装")
        m.warmExistingService()
        starts.last?(.codex, false)
        checks.last?(.success(()))
        try page("service-start")
        check(!m.canUseCurrentService && m.service.phase == .startFailed, "启动失败不显示就绪")
        input.click(small ? 224 : 281, 405)
        check(starts.count == 2 && m.service.phase == .warming && m.warmDeadline != nil, "点重新检查才再次预热")
        try page("service-warming")
        starts.last?(.codex, true)
        checks.last?(.success(()))
        check(m.canUseCurrentService && starts.count == 2, "重试启动成功后恢复服务")

        let typingDefault = m.voiceTypingLongPress, localDefault = m.preferOnDevice
        defer { m.voiceTypingLongPress = typingDefault; m.preferOnDevice = localDefault }
        m.voiceTyping = false
        m.voiceTypingBubble = false
        m.voiceTypingLongPress = true
        m.fullscreenGestures = false
        m.guideScene = .window
        m.navigate(.touch)
        try page("touch-needs-typing")
        if !small {
            input.click(411, 431)
            check(m.page == .typing && !m.voiceTyping, "预览标题栏时仍可跳至输入框设置，跳转不代开")
        }
        m.navigate(.typing)
        try page("typing-disabled")
        m.fullscreenGestures = true
        try page("typing-device")
        if !small {
            input.click(568, 148)
            check(m.voiceTypingLongPress, "语音输入关闭时不接受修改长按输入框")
            input.click(571, 283)
            check(m.preferOnDevice != localDefault, "语音输入关闭时仍可修改设备端识别")
            input.click(570, 438)
            check(!m.fullscreenGestures && !m.voiceTyping, "跨页手势的常驻开关可以独立关闭")
            input.click(248, 540)
            func preferencesScroll(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView,
                   scroll.documentView?.bounds.height ?? 0 > scroll.contentSize.height + 1 {
                    return scroll
                }
                for child in view.subviews {
                    if let match = preferencesScroll(child) { return match }
                }
                return nil
            }
            func revealLastOption() {
                pump(0.4)
                if let scroll = preferencesScroll(w.contentView!), let document = scroll.documentView {
                    document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
                }
            }
            revealLastOption()
            try page("typing-missing", after: 1.55)
            input.click(389, 65)
            check(m.voiceTyping && !m.voiceTypingBubble && !m.fullscreenGestures, "启用输入不擅改麦克风和随航开关")
            revealLastOption()
            try page("typing-partial", after: 1.55)
            let preferredDevice = m.preferOnDevice
            input.clickControl("typing.restoreSidecar")
            check(m.voiceTypingBubble && m.fullscreenGestures && m.voiceTyping && m.doubleTapEnter &&
                  m.voiceTypingLongPress && m.preferOnDevice == preferredDevice,
                  "开启这两项只补齐随航前置条件，保留听写和发送偏好")
            m.fullscreenGestures = false
            m.voiceTypingBubble = false
            pump(0.4)
            if let scroll = preferencesScroll(w.contentView!), let document = scroll.documentView {
                document.scrollToVisible(NSRect(x: 0, y: 0, width: 1, height: 1))
                pump(0.8)
            }
            input.click(570, 438)
            input.click(570, 215)
            check(m.voiceTypingBubble && m.fullscreenGestures && m.page == .typing, "当前页直接补齐随航双击缺项")
            try page("typing-complete")
        }

        let voice = VoiceRecord(date: now, kind: .command, text: "打开日历", result: "已打开", ok: true)
        let phrase = "我会在明天下午两点把评审清单发给你。"
        let miss = VoiceRecord(date: now, kind: .dictation, text: phrase, app: "备忘录", bundleID: "com.apple.Notes", result: "没能写入原输入框", ok: false)
        let noText = VoiceRecord(date: now, kind: .dictation, text: "", app: "备忘录", bundleID: "com.apple.Notes", result: "没有识别到文字", ok: false)
        var copied = [String]()
        m.copyRecordText = { copied.append($0); return true }
        func filtered(_ scope: WorkspaceDigest.Activity, _ key: String) throws {
            let count = (scope == .voice ? history.voice.count : history.conversations.count)
            check(WorkspaceDigest.Activity.scope(history.conversations, history.voice) == scope, "概览来源 \(scope)")
            if !small {
                input.click(970, 225)
                try page(key + "-selected")
                input.click(977, 322)
                check(m.page == .records && m.records.filter.day == calendar.startOfDay(for: now),
                      "从图表点击查看当天 \(scope)")
                check(m.records.filter.kind == scope.kind, "按日查看的口径 \(scope)")
                let rows = WorkspaceRecord.rows(conversations: history.conversations, voice: history.voice, filter: m.records.filter)
                check(rows.count == count && count > 0, "图表匹配实际记录 \(scope)")
            } else { m.showRecords(scope.kind, day: calendar.startOfDay(for: now)) }
            try page(key + "-records")
            m.navigate(.overview)
            pump(0.35)
        }
        m.navigate(.overview)
        guard let id = history.startConversation(agent: "Codex", app: "TapKite 后台整理", scene: nil, fieldText: nil,
                                                 question: "回顾昨天的项目讨论，整理成日报") else { check(false, "生成样本"); return }
        history.appendTurn(id, .init(role: .assistant, text: "整理了三条进展，日报已归档。"))
        try page("home-background")
        m.enabled = false
        try page("home-paused-background")
        if !small {
            input.click(397, 186)
            check(m.page == .records && m.records.selection == .conversation(id) && !m.enabled, "仅后台记录，暂停后也能直达最近会话")
            m.navigate(.overview)
            pump(0.4)
        }
        m.enabled = true
        pump(0.25)
        try filtered(.background, "background")
        m.showRecords(.all)
        let task = history.startConversation(agent: "Codex", app: UnattendedRun.appName, scene: nil, fieldText: nil,
                                             question: "每周五下午整理下周评审议程")!
        try page("background-unscoped")
        m.records.switchKind(.background)
        try page("background-both")
        m.records.filterBy(BackgroundRecordSource.task)
        try page("background-task-only")
        _ = history.deleteConversation(task)
        m.showConversation(id, in: history)
        check(m.records.filter.kind == .background, "链接返回后台记录")
        try page("background-detail")
        func confirmation(_ name: String) throws -> [NSButton] {
            input.click(969, 644)
            pump(0.45)
            guard let sheet = w.attachedSheet, let view = sheet.contentView else {
                check(false, "\(name) 单击后必须弹出确认")
                return []
            }
            try save(sheet, to: dest, name: name)
            func controls(_ node: NSView) -> [NSButton] {
                if let button = node as? NSButton { return [button] }
                return node.subviews.flatMap(controls)
            }
            let buttons = controls(view)
            check(buttons.contains { $0.title == "删除" }, "\(name) 确认页明确写出删除")
            return buttons
        }
        if !small {
            input.click(400, 644)
            check(copied.count == 1 && copied[0].contains("整理了三条进展"), "对话复制原文")
            copied = []
            let buttons = try confirmation("background-confirm")
            check(history.conversation(id) != nil, "确认之前不移除后台记录")
            if let cancel = buttons.first(where: { $0.title == "取消" || $0.title == "Cancel" || $0.keyEquivalent == "\u{1b}" }) {
                cancel.performClick(nil)
            } else if w.attachedSheet != nil { input.key("\u{1b}", 53, sheet: true) }
            pump(0.55)
            check(history.conversation(id) != nil && w.attachedSheet == nil && m.records.selection == .conversation(id),
                  "取消后留在原会话")
        }

        m.navigate(.overview)
        history.addVoice(voice)
        try page("home-voice-over-background")
        try filtered(.voice, "mixed")
        _ = history.deleteConversation(id)
        try page("home-voice")
        try filtered(.voice, "voice-only")
        history.addVoice(miss)
        try page("home-missed")
        if !small {
            var attempts = 0
            m.copyRecordText = { text in
                attempts += 1
                if attempts == 1 { return false }
                copied.append(text)
                return true
            }
            input.click(929, 139)
            try page("home-retry")
            check(attempts == 1 && copied.isEmpty, "概览复制失败可重试")
            input.click(929, 139)
            try page("home-recovered")
            input.click(929, 139)
            check(attempts == 2 && copied == [phrase], "重试成功后防止连续写入")
            pump(1.8)
            input.click(929, 139)
            check(attempts == 3 && copied == [phrase, phrase], "提示消退后允许再次复制")
            copied = []
            input.click(990, 139)
            try page("home-restore-preview")
            input.click(370, 181)
            check(m.records.selection == .voice(miss.id) && m.page == .records, "收起找回条后首卡仍能打开这条听写")
        }
        m.showRecords(.voice)
        try page("voice-missed")
        if !small {
            input.click(885, 167)
            check(copied == [phrase] && m.records.selection == nil, "未填入行只复制原文，不打开详情")
            try page("voice-copied")
            input.click(411, 168)
            check(m.records.selection == .voice(miss.id), "标题进入有原文的详情")
        } else { m.showRecords(.voice, selection: .voice(miss.id)) }
        try page("voice-missed-detail")
        if !small {
            let buttons = try confirmation("voice-confirm")
            check(history.voice.count == 2, "确认前未删除语音记录")
            buttons.first(where: { $0.title == "删除" })?.performClick(nil)
            pump(0.6)
            check(w.attachedSheet == nil && m.records.selection == nil && history.voice.map(\.id) == [voice.id],
                  "确认后只删除未填入的那一条，回到列表")
        }
        m.showRecords(.all)
        m.records.filterBy(VoiceRecord.Kind.command)
        try page("record-commands")
        check(m.records.filter.kind == .voice && m.records.filter.type == .command, "筛选指令进入语音")
        let list = WorkspaceRecord.rows(conversations: [], voice: history.voice, filter: m.records.filter)
        check(list.map(\.id) == [.voice(voice.id)], "指令不包含输入")
        let path = AgentMemory.root.appendingPathComponent("edge-\(dest.lastPathComponent)")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let voiceFile = path.appendingPathComponent("voice.json")
        try enc.encode([noText, miss]).write(to: voiceFile)
        let archive = History(dir: path)
        m.showRecords(.voice)
        let w2 = SettingsWindowController.makeWindow(model: m, history: archive, create: WorkspaceOffscreenWindow.make)
        w2.appearance = appearance; w2.setContentSize(size)
        w2.setFrameOrigin(NSPoint(x: -6700, y: -6700)); w2.orderBack(nil)
        defer { w2.orderOut(nil) }
        pump(0.52)
        try save(w2, to: dest, name: "voice-no-text")
        try enc.encode([voice]).write(to: voiceFile, options: .atomic)
        check(!archive.clearVoice(), "外部改动导致清空被拦截")
        pump(0.45)
        try save(w2, to: dest, name: "voice-conflict")
    }
}
