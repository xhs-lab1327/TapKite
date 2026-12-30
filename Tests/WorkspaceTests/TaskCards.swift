// 使用真实授权卡、按钮路由和 TaskTools 文案。不会执行这里的示例脚本或触发真实任务。
import Cocoa

extension WorkspaceChecks {
    static func taskCards(_ appearance: NSAppearance? = nil, dest: URL? = nil) throws {
        // 确认卡上只有做什么 / 什么时候，没有探针脚本；条件任务点了建才试跑（「正在试跑」那张只能取消）
        let title = "下载文件夹有评审清单时提醒我"
        let def = TaskDefinition(utterance: title, trigger: .condition(TaskProbe(script: "check.sh", interval: 1800, stopAfterHit: true)), created: now,
                                 summary: "下载文件夹里出现评审清单时提醒你")
        let req = TaskTools.request(title: "新建条件任务", rows: TaskToolText.createRows(def, now: now, calendar: calendar), allow: "建这条任务", deny: "不建")
        let timed = TaskDefinition(utterance: "行，这个事下周二我去出差的时候，顺带提醒我跟老周说一下", context: TaskContext(note: "给到时候那一轮看的长说明，不上卡"),
                                   trigger: .once(now.addingTimeInterval(5 * 86400)), created: now, summary: "提醒你当面和老周说报价单的事")
        let timedReq = TaskTools.request(title: "新建定时任务", rows: TaskToolText.createRows(timed, now: now, calendar: calendar), allow: "建这条任务", deny: "不建")
        var later = def
        later.trigger = .condition(TaskProbe(script: "check.sh", interval: 600, stopAfterHit: true))
        later.permission = .granted("可以直接把清单挪到「评审」文件夹")
        let updateReq = TaskTools.request(title: "修改任务", rows: TaskToolText.updateRows(def, later, newScript: true, now: now, calendar: calendar),
                                          allow: "就这么改", deny: "不改")
        let running = TaskTools.runningTrialRequest()
        func inspect(_ c: AICard, name: String) throws {
            guard let dest else { return }
            let view = AICardView(width: 380)
            view.update(card: c, state: AICardState())
            let w = WorkspaceOffscreenWindow(contentRect: .init(origin: .zero, size: view.intrinsicContentSize),
                                             styleMask: .borderless, backing: .buffered, defer: false)
            w.animationBehavior = .none
            w.appearance = appearance
            w.backgroundColor = NSColor(srgbRed: 0.13, green: 0.15, blue: 0.18, alpha: 1)
            w.contentView = view
            w.setFrameOrigin(NSPoint(x: -7100, y: -7100))
            w.orderBack(nil)
            defer { w.orderOut(nil) }
            pump(0.25)
            try save(w, to: dest, name: name)
        }
        func card(_ req: AgentPermissionRequest, name: String, trial: Bool, action: Int) throws {
            let shell = AgentCardShell(appBundleID: nil)
            // 阻止真实屏幕上的卡片浮层排版显示。需截图时单独在离屏窗口呈现该模型。
            shell.replaying = true
            shell.window.alphaValue = 0
            shell.rail.window.alphaValue = 0
            var replies: [String?] = []
            let finish = shell.askPermission(title: req.title, detail: req.detail, options: req.options,
                                             outlivesRound: true, trial: trial, rows: req.rows) { replies.append($0) }
            guard let id = shell.current.permIDs.first, let model = shell.current.cards[id] else {
                check(false, "生成权限卡 \(name)"); return
            }
            check((finish != nil) == trial && replies.isEmpty, "等待用户，不许预先执行 \(name)")
            check(model.actions.map(\.title) == req.options.map(\.name), "权限卡完整保留按钮 \(name)")
            if req.rows.isEmpty {
                check(model.body == req.detail && model.kv.isEmpty, "没有分行的照原样放一段字 \(name)")
            } else {
                check(model.kv.map(\.key) == req.rows.map(\.key) && model.kv.map(\.value) == req.rows.map(\.value) && model.body == nil,
                      "建 / 改任务的卡排成几行，不另放一段字 \(name)")
                check(model.kv.first?.key == "做什么" && !model.kv.contains { $0.value.contains("#!/") || $0.value.contains("check.sh") },
                      "卡上没有探针脚本 \(name)")
                check(model.actions.first?.style == .primary, "主按钮是建 / 改 \(name)")
            }
            if trial { check(!model.actions.contains { $0.style == .primary } && model.actions.count == 1, "试跑中只有一个取消 \(name)") }
            if req.title == "正在试跑" {
                check(shell.shelfStatus().line == "正在试跑", "试跑中非等待确认")
            }
            if !name.isEmpty { try inspect(model, name: name) }
            var expected: String?
            switch action {
            case 0: shell.handleEscape(); expected = req.options.first?.id
            case 1: shell.close(animated: false)
            case 2: finish?("试跑结束")
            case 3:
                guard let a = model.actions.first(where: { $0.kind == .allow }) else { check(false, "缺少动作"); return }
                shell.cardAction(id, key: "a1", action: a)
                expected = a.optionId
            default: shell.handleCloseShortcut(); expected = req.options.first?.id
            }
            finish?("迟到的结束")
            shell.close(animated: false)
            check(replies.count == 1 && replies[0] == expected, "关闭、取消、允许只通知一次 \(action) \(req.title)")
            check(!shell.window.isVisible && !shell.rail.window.isVisible, "测试没有打开浮动窗口")
        }
        try card(req, name: "task-confirm-condition", trial: false, action: 1)
        try card(timedReq, name: "task-confirm-timed", trial: false, action: 3)
        try card(updateReq, name: "task-confirm-update", trial: false, action: 1)
        try card(running, name: "trial-running", trial: true, action: 0)
        if dest == nil {
            try card(req, name: "", trial: false, action: 3)
            for i in [1,2,4] { try card(running, name: "", trial: true, action: i) }
            taskSubmission()
        } else if let dest {
            try taskDraftWindow(appearance, dest: dest)
        }
    }

    static func taskSubmission() {
        var available = true, pending = [WorkspaceTaskConnection.Reply]()
        var sent = [String](), discarded = 0
        let connection = WorkspaceTaskConnection(available: { available }, connect: { _, _, done in
            pending.append(done)
        }, timeout: 0.1)
        let m = SettingsModel(preview: true, taskConnection: connection)
        let text = "每周一汇总下周会议"
        func reply(_ agent: RewriteAgent = .codex, tool: Bool = true, accept: Bool = true) {
            guard !pending.isEmpty else { check(false, "应先建立任务会话"); return }
            pending.removeFirst()(.success(.init(agent: agent, hasTaskTool: tool, submit: {
                if accept { sent.append($0) }
                return accept
            }, discard: { discarded += 1 })))
        }
        m.navigate(.tasks)
        m.beginTaskComposer()
        m.taskDraft = text
        for agent in [RewriteAgent.pi, .dsh] {
            m.rewriteAgent = agent.rawValue
            m.submitTaskDraft()
            check(m.canUseCurrentService && !m.taskServiceReady && pending.isEmpty && m.taskDraft == text,
                  "\(agent.displayName) 可对话但不可建任务")
        }
        m.rewriteAgent = "codex"
        m.refreshAgent(.codex, signedIn: false)
        m.submitTaskDraft()
        check(pending.isEmpty && m.taskDraft == text, "未登录不协商")
        m.refreshAgent(.codex, signedIn: true)
        available = false
        m.submitTaskDraft()
        check(m.taskPhase == .unavailable && pending.isEmpty && m.taskDraft == text, "本机任务工具未启动不协商")
        available = true
        m.submitTaskDraft()
        m.submitTaskDraft()
        check(pending.count == 1 && m.taskPhase.checking, "重复点击只检查一次")
        reply(tool: false)
        check(m.taskPhase == .missingTools && discarded == 1 && m.taskDraft == text, "会话未取得工具，回收并保留草稿")
        m.submitTaskDraft()
        pending.first?(.failure(ACPRewriteError.cancelled))
        pending.removeAll()
        check(m.taskPhase == .connectionFailed && m.taskDraft == text, "协商失败保留草稿")
        m.submitTaskDraft()
        m.cancelTaskCheck()
        m.submitTaskDraft()
        reply()
        check(m.taskPhase.checking && discarded == 2 && m.taskDraft == text, "已取消的检查晚到，不得覆盖新检查")
        reply(.claude)
        check(m.taskPhase == .changed && discarded == 3, "回传服务不匹配")
        m.submitTaskDraft()
        m.taskDraft += "。"
        m.taskDraft = text
        reply()
        check(m.taskPhase == .changed && discarded == 4, "检查期间改稿再改回，原检查作废")
        m.submitTaskDraft()
        m.rewriteAgent = "claude"
        m.rewriteAgent = "codex"
        reply()
        check(m.taskPhase == .changed && discarded == 5, "检查期间切换服务再切回，原检查作废")
        m.submitTaskDraft()
        available = false
        reply()
        available = true
        check(m.taskPhase == .missingTools && discarded == 6, "发送前工具失效")
        m.submitTaskDraft()
        reply(accept: false)
        check(m.taskPhase == .connectionFailed && discarded == 7 && m.taskDraft == text, "提交前连接变化不发出")
        m.submitTaskDraft()
        // 离屏渲染会占用主线程。等延迟队列真正投递超时，再交还迟到的服务响应。
        let limit = ProcessInfo.processInfo.systemUptime + 2
        while m.taskPhase.checking && ProcessInfo.processInfo.systemUptime < limit { pump(0.03) }
        check(m.taskPhase == .timedOut && m.taskDraft == text && sent.isEmpty, "检查超时但不发稿")
        reply()
        check(m.taskPhase == .timedOut && discarded == 8, "超时后晚到的会话及时回收")
        m.submitTaskDraft()
        SettingsWindowController(model: m).windowWillClose(Notification(name: NSWindow.willCloseNotification))
        reply()
        check(!m.composingTask && m.taskDraft == text && discarded == 9, "关闭窗口只取消协商")
        m.beginTaskComposer()
        m.submitTaskDraft()
        m.switchTaskService()
        reply()
        check(discarded == 10 && sent.isEmpty && m.taskDraft == text && m.preferencesReturn == .tasks, "进入设置取消检查，所有失败均不降级发送")
        m.rewriteAgent = "claude"
        m.backFromPreferences()
        check(m.page == .tasks && m.composingTask && m.taskDraft == text && pending.isEmpty, "返回恢复草稿，等待用户再次提交")
        m.submitTaskDraft()
        reply(.claude)
        check(sent == [text] && !m.composingTask && m.taskDraft.isEmpty && discarded == 10, "重新协商成功后仅发送一次")
    }

    static func taskDraftWindow(_ appearance: NSAppearance?, dest: URL) throws {
        let app = NSApp as! WorkspaceCheckApplication
        var replies = [WorkspaceTaskConnection.Reply](), sent = [String]()
        var connection = WorkspaceTaskConnection(available: { true }, connect: { _, _, done in replies.append(done) })
        let actualDeadline = env["TAPKITE_WORKSPACE_REAL_DEADLINE"] == "1"
        check(connection.timeout == 90, "整个新建任务检查的期限为 90 秒")
        if !actualDeadline { connection.timeout = 1.5 }
        let m = SettingsModel(preview: true, taskConnection: connection)
        m.rewriteAgent = "pi"
        m.navigate(.tasks)
        let w = SettingsWindowController.makeWindow(model: m, history: History(dir: nil), create: WorkspaceOffscreenWindow.make)
        w.appearance = appearance
        w.setContentSize(NSSize(width: 1060, height: 680))
        w.setFrameOrigin(NSPoint(x: -6440, y: -6340))
        w.orderBack(nil)
        app.eventWindow = w
        defer { app.eventWindow = nil; w.orderOut(nil) }
        let input = Input(w: w, m: m, app: app)
        pump(0.4)
        m.beginTaskComposer()
        pump(0.56)
        guard let first = w.attachedSheet else { check(false, "不支持任务时仍能进入草稿"); return }
        try save(first, to: dest, name: "task-pi-empty")
        input.click(420, first.frame.height - 35, sheet: true)
        pump(0.45)
        check(m.page == .ai && replies.isEmpty, "空输入也可切换服务")
        m.rewriteAgent = "dsh"
        m.backFromPreferences()
        pump(0.65)
        guard let second = w.attachedSheet, let editor = second.firstResponder as? NSTextView else {
            check(false, "返回自动聚焦任务编辑器"); return
        }
        let text = "每周一汇总下周会议"
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.26)
        try save(second, to: dest, name: "task-dsh-draft")
        input.click(420, second.frame.height - 35, sheet: true)
        pump(0.45)
        check(m.page == .ai && replies.isEmpty && m.taskDraft == text, "不支持任务的服务只保稿")
        m.rewriteAgent = "codex"
        m.backFromPreferences()
        pump(0.65)
        guard let sheet = w.attachedSheet, let resumed = sheet.firstResponder as? NSTextView else {
            check(false, "切换后打开原任务草稿"); return
        }
        check(resumed.string == text, "切换服务后自动聚焦并显示原稿")
        let suffix = "，列出负责人"
        resumed.insertText(suffix, replacementRange: NSRange(location: NSNotFound, length: 0))
        pump(0.24)
        check(m.taskDraft == text + suffix, "继续输入不会覆盖原稿")
        try save(sheet, to: dest, name: "task-ready-draft")
        input.click(420, sheet.frame.height - 35, sheet: true)
        pump(0.34)
        try save(sheet, to: dest, name: "task-checking")
        guard replies.count == 1 else { check(false, "提交只建立一个任务会话"); return }
        input.click(420, sheet.frame.height - 35, sheet: true)
        replies.removeFirst()(.success(.init(agent: .codex, hasTaskTool: true, submit: { sent.append($0); return true }, discard: {})))
        pump(0.28)
        check(m.taskPhase == .cancelled && sent.isEmpty && m.taskDraft == text + suffix, "取消检查不发出或丢弃草稿")
        try save(sheet, to: dest, name: "task-cancelled")
        input.click(420, sheet.frame.height - 35, sheet: true)
        guard replies.count == 1 else { check(false, "取消检查后可重新提交"); return }
        replies.removeFirst()(.success(.init(agent: .codex, hasTaskTool: false, submit: { sent.append($0); return true }, discard: {})))
        pump(0.4)
        check(m.composingTask && m.taskDraft == text + suffix && sent.isEmpty, "能力未知保留原稿")
        try save(sheet, to: dest, name: "task-no-tools")
        let start = ProcessInfo.processInfo.systemUptime
        input.click(420, sheet.frame.height - 35, sheet: true)
        guard replies.count == 1 else { check(false, "超时用例只建一次会话"); return }
        while m.taskPhase.checking && ProcessInfo.processInfo.systemUptime - start < connection.timeout + 4 {
            pump(0.05)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("任务超时测量 设定 \(connection.timeout) 实测 \(elapsed)")
        check(elapsed >= connection.timeout && elapsed < connection.timeout + 4 && m.taskPhase == .timedOut,
              "任务工具检查到期进入超时态")
        var dropped = false
        replies.removeFirst()(.success(.init(agent: .codex, hasTaskTool: true, submit: { sent.append($0); return true }, discard: { dropped = true })))
        pump(0.35)
        check(dropped && m.taskPhase == .timedOut && m.taskDraft == text + suffix && sent.isEmpty,
              "检查到期后收到具备工具的会话仍不发送，草稿保留")
        try save(sheet, to: dest, name: "task-timeout")
        input.click(420, sheet.frame.height - 35, sheet: true)
        guard replies.count == 1 else { check(false, "到期后手动重试只建一次会话"); return }
        replies.removeFirst()(.failure(ACPRewriteError.cancelled))
        pump(0.36)
        check(m.taskPhase == .connectionFailed && m.taskDraft == text + suffix && sent.isEmpty,
              "连接失败后显示失败原因，不发出或丢弃草稿")
        try save(sheet, to: dest, name: "task-connection-failed")
        input.click(420, sheet.frame.height - 35, sheet: true)
        guard replies.count == 1 else { check(false, "重试重新建立任务会话"); return }
        replies.removeFirst()(.success(.init(agent: .codex, hasTaskTool: true, submit: { sent.append($0); return true }, discard: {})))
        pump(0.42)
        check(w.attachedSheet == nil && m.taskDraft.isEmpty && sent == [text + suffix], "同一会话通过检查后才发草稿")
        m.refreshAgent(.codex, signedIn: false)
        m.taskDraft = text
        m.beginTaskComposer()
        pump(0.55)
        guard let unready = w.attachedSheet else { check(false, "未登录时可编辑草稿"); return }
        try save(unready, to: dest, name: "task-not-ready")
        input.key("\u{1b}", 53, sheet: true)
        pump(0.4)
        check(w.attachedSheet == nil && m.taskDraft == text, "Esc 退出仍保留草稿")
        m.beginTaskComposer()
        pump(0.55)
        guard let final = w.attachedSheet else { check(false, "Esc 后可恢复原稿"); return }
        input.click(62, final.frame.height - 35, sheet: true)
        pump(0.4)
        check(w.attachedSheet == nil && m.taskDraft.isEmpty && replies.isEmpty, "未登录时明确放弃才清空")
    }
}
