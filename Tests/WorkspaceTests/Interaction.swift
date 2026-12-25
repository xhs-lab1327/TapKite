// 在自己的离屏窗口内分发事件，不安装全局监听、移动光标或改变其他 App 的焦点。
import Cocoa
import SwiftUI

final class WorkspaceCheckApplication: NSApplication {
    weak var eventWindow: NSWindow?
    override var keyWindow: NSWindow? { eventWindow?.attachedSheet ?? eventWindow ?? super.keyWindow }
    override var isActive: Bool { eventWindow != nil || super.isActive }
}

extension WorkspaceChecks {
    struct Input {
        let w: NSWindow
        let m: SettingsModel
        let app: WorkspaceCheckApplication
        /// 从原生辅助功能树取得真实点击区，避免排版变化后点在空白处。
        func clickControl(_ id: String) {
            var visited = Set<ObjectIdentifier>()
            func find(_ child: Any) -> NSRect? {
                guard let node = child as? NSObject, visited.insert(ObjectIdentifier(node)).inserted else { return nil }
                func read(_ selector: Selector) -> AnyObject? {
                    node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
                }
                if let key = read(#selector(NSAccessibilityProtocol.accessibilityIdentifier)) as? String, key == id,
                   node.responds(to: NSSelectorFromString("accessibilityFrame")),
                   let value = node.value(forKey: "accessibilityFrame") as? NSValue {
                    return value.rectValue
                }
                for item in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? [] {
                    if let rect = find(item) { return rect }
                }
                return nil
            }
            guard let view = w.contentView, let frame = find(view), !frame.isEmpty, frame.intersects(w.frame) else {
                check(false, "找不到可点击的控件 \(id)"); return
            }
            click(frame.midX - w.frame.minX, w.frame.maxY - frame.midY)
        }
        func click(_ x: CGFloat, _ y: CGFloat, end: CGFloat? = nil, sheet: Bool = false) {
            guard let target = sheet ? w.attachedSheet : w else { check(false, "操作窗口缺失"); return }
            func event(_ type: NSEvent.EventType, _ at: CGFloat, _ delay: Double) -> NSEvent {
                let point = NSPoint(x: at, y: target.frame.height - y)
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime + delay,
                                          windowNumber: target.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            }
            let down = event(.leftMouseDown, x, 0)
            let up = event(.leftMouseUp, end ?? x, 0.065)
            precondition(down.window === target && up.window === target)
            if m.page == .touch && y == 164, let view = target.contentView {
                func tracks(_ v: NSView) -> [NSView] {
                    String(describing: type(of: v)) == "Track" ? [v] : v.subviews.flatMap(tracks)
                }
                let hit = view.hitTest(view.superview!.convert(down.locationInWindow, from: nil))
                let seen = tracks(view)
                check(seen.count == 1 && seen.first === hit && seen.first?.bounds.size == NSSize(width: 348, height: 36), "滑块可点击范围 348 × 36")
            }
            let timeout = DispatchWorkItem { print("FAIL 事件分发超时"); exit(3) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
            print("点击 \(m.page.rawValue) @ \(x), \(y)"); fflush(stdout)
            if let end { app.postEvent(event(.leftMouseDragged, end, 0.035), atStart: false) }
            app.postEvent(up, atStart: false)
            app.sendEvent(down)
            while let e = app.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: .distantPast,
                                        inMode: .default, dequeue: true) {
                precondition(e.window === target)
                app.sendEvent(e)
            }
            timeout.cancel()
            pump(0.26)
            if m.page == .touch && y == 164 {
                check(target.firstResponder.map { String(describing: type(of: $0)) } == "Track", "操作后滑块接受键盘输入")
            }
        }
        @discardableResult
        func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], sheet: Bool = false) -> Bool {
            guard let target = sheet ? w.attachedSheet : w else { check(false, "按键窗口缺失"); return false }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                        context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: code)!
            precondition(event.window === target)
            let handled = target.performKeyEquivalent(with: event)
            if !handled && !modifiers.contains(.command) { target.firstResponder?.keyDown(with: event) }
            pump(0.28)
            return handled
        }
    }

    static func interactions(_ w: NSWindow, _ m: SettingsModel, _ history: History, _ dest: URL) throws {
        precondition(m.preview && w.frame.origin.x < -1000 && w.frame.size == NSSize(width: 1060, height: 680))
        let app = NSApp as! WorkspaceCheckApplication
        app.eventWindow = w
        defer { app.eventWindow = nil }
        func savePage(_ name: String, sheet: Bool = false) throws {
            pump(0.16)
            let target = sheet ? w.attachedSheet : w
            if let target { try save(target, to: dest, name: name) }
            else { check(false, "\(name) 缺少弹窗") }
        }
        let input = Input(w: w, m: m, app: app)
        func click(_ x: CGFloat, _ y: CGFloat, end: CGFloat? = nil, sheet: Bool = false) {
            input.click(x, y, end: end, sheet: sheet)
        }
        @discardableResult
        func key(_ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], sheet: Bool = false) -> Bool {
            input.key(chars, code, modifiers, sheet: sheet)
        }

        m.navigate(.overview)
        pump(0.25)
        click(59, 638)
        check(m.page == .touch && m.preferencesReturn == .overview, "点击设置，记住来源")
        if m.page != .touch {
            try savePage("error-click")
            return
        }
        try savePage("settings-from-home")
        let enabled = m.headerEnabled
        click(560, 286)
        check(m.headerEnabled != enabled && m.guideScene == .window, "触发开关不会切换演示")
        click(320, 335)
        check(m.guideScene == .desktop && m.headerEnabled != enabled, "点预览不改开关")
        click(347, 164, end: 590)
        check(m.longPress == 1, "拖动滑块最大值")
        try savePage("settings-second")
        click(248, 164)
        check(m.longPress == 0.30, "单击最小值")
        key("\u{F703}", 124)
        check(m.longPress == 0.35, "右方向键增加 0.05 秒")
        click(347, 164)
        check(m.longPress == 0.5, "回到 0.50 秒")
        click(560, 286)
        check(m.headerEnabled == enabled && m.guideScene == .desktop, "更改其他开关不抢预览焦点")
        click(61, 235)
        check(m.page == .ai, "从设置进入 AI")
        if m.page == .ai {
            let original = m.aiTwoFinger
            click(686, 145)
            check(m.aiTwoFinger == original && m.guideScene == .rewrite, "AI 演示选择不会改实际手势")
            click(563, 137)
            check(m.aiTwoFinger != original && m.guideScene == .rewrite, "AI 手势与演示独立")
            click(564, 196)
            try savePage("ai-disabled")
            let input = m.aiInputMode
            click(559, 265)
            check(m.aiInputMode == input, "两个触发方式均关闭时输入方式禁用")
            m.aiTwoFinger = original; m.aiTapHold = true
            pump(0.2)
            click(508, 409)
            if w.attachedSheet != nil {
                try savePage("models", sheet: true)
                key("\u{1b}", 53, sheet: true)
                pump(0.3)
            } else { check(false, "打开模型与权限表单") }
        }
        guard w.attachedSheet == nil else { check(false, "Esc 关闭模型表单"); return }
        click(67, 79)
        check(m.page == .overview, "返回概览")
        m.navigate(.overview)
        pump(0.25)
        guard m.enabled else { check(false, "初始状态下可使用手势"); return }
        if !m.dailyStore.reports.isEmpty {
            m.enabled = false
            try savePage("home-paused-data")
            click(382, 179)
            check(m.page == .daily && !m.enabled, "暂停手势后仍能打开最近报告")
            try savePage("home-paused-report")
            m.navigate(.overview)
            pump(0.4)
            click(970, 225)
            click(969, 323)
            check(m.page == .records && m.records.filter.kind == .conversations && !m.enabled &&
                  m.records.filter.day == calendar.startOfDay(for: now), "暂停时仍能查看当天对话")
            try savePage("home-paused-records")
            m.navigate(.overview)
            pump(0.4)
            click(801, 64)
            check(m.enabled && m.page == .overview, "恢复手势不会退出概览")
            m.enabled = true
        }
        click(971, 229)
        try savePage("home-filter")
        click(982, 323)
        check(m.page == .records && m.records.filter.kind == .conversations && m.records.filter.day == calendar.startOfDay(for: now),
              "图表筛选后查看当天，日期与对话来源一致")
        try savePage("same-day")
        m.showRecords(.all)
        pump(0.25)
        click(474, 65)
        check(m.records.filter.kind == .voice, "语音与指令 tab")
        click(397, 164)
        if case .voice = m.records.selection { check(true, "语音详情") } else { check(false, "打开语音详情") }
        try savePage("voice-detail")
        click(293, 66)
        check(m.records.selection == nil && m.records.filter.kind == .voice, "详情返回保留筛选")
        let commandF = key("f", 3, .command)
        check(commandF && w.firstResponder is NSTextView, "⌘F 聚焦记录搜索")
        if let field = w.firstResponder as? NSTextView {
            field.insertText("日历", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.28)
            check(m.records.filter.query == "日历", "查找语音指令")
            try savePage("records-filter")
            key("\u{1b}", 53)
            check(m.records.filter.query.isEmpty, "Esc 清除本页筛选")
        }
        if env["TAPKITE_WORKSPACE_LIBRARY"] != nil {
            click(66, 312)
            check(m.page == .tasks, "从记录进入自动任务")
            if m.page == .tasks {
                pump(0.3)
                try savePage("task-list")
                click(873, 65)
                pump(0.3)
                try savePage("task-composer", sheet: true)
                if let sheet = w.attachedSheet, let editor = sheet.firstResponder as? NSTextView {
                    check(m.taskDraft.isEmpty, "新建任务默认空输入")
                    editor.insertText("每周一汇总下周会议", replacementRange: NSRange(location: NSNotFound, length: 0))
                    pump(0.3)
                    check(m.taskDraft == "每周一汇总下周会议", "自动聚焦后直接输入")
                    try savePage("task-typed", sheet: true)
                    key("\u{1b}", 53, sheet: true)
                    pump(0.32)
                    check(w.attachedSheet == nil && m.taskDraft == "每周一汇总下周会议", "Esc 只暂存本次草稿")
                    if w.attachedSheet == nil {
                        click(854, 65)
                        pump(0.3)
                        if let sheet = w.attachedSheet {
                            try savePage("task-resumed", sheet: true)
                            click(62, sheet.frame.height - 36, sheet: true)
                            pump(0.3)
                            check(w.attachedSheet == nil && m.taskDraft.isEmpty, "明确放弃才清空本次草稿")
                        } else { check(false, "加号和文字间空隙也应可点") }
                    }
                } else {
                    check(false, "新建任务输入框应该自动聚焦")
                    if w.attachedSheet != nil { key("\u{1b}", 53, sheet: true); pump(0.4) }
                }
                m.refreshAgent(.codex, signedIn: false)
                click(873, 65)
                pump(0.34)
                try savePage("task-unready", sheet: true)
                if let editor = w.attachedSheet?.firstResponder as? NSTextView {
                    editor.insertText("草稿", replacementRange: NSRange(location: NSNotFound, length: 0))
                    pump(0.17)
                    try savePage("task-unready-draft", sheet: true)
                    let height = w.attachedSheet!.frame.height
                    click(420, height - 35, sheet: true)
                    pump(0.48)
                    check(m.page == .ai && m.preferencesReturn == .tasks && m.taskDraft == "草稿", "未登录时保留未发任务并进入 AI 助手")
                    if w.attachedSheet != nil { key("\u{1b}", 53, sheet: true); pump(0.4) }
                    m.refreshAgent(.codex, signedIn: true)
                    if m.page == .ai { m.backFromPreferences() }
                    pump(0.65)
                    check((w.attachedSheet?.firstResponder as? NSTextView)?.string == "草稿" && m.taskDraft == "草稿", "设置返回后自动聚焦草稿")
                    if let sheet = w.attachedSheet {
                        click(62, sheet.frame.height - 36, sheet: true)
                        pump(0.4)
                        check(m.taskDraft.isEmpty && w.attachedSheet == nil, "主动放弃未发送草稿后再新建为空")
                    }
                }
                click(902, 154)
                try savePage("task-result")
            }
        }
        m.navigate(.overview)
        pump(0.25)
        check(key("k", 40, .command), "⌘K 打开跨页搜索")
        pump(0.6)
        if let sheet = w.attachedSheet {
            check(sheet.firstResponder is NSTextView, "⌘K 自动聚焦输入")
            key("\u{F701}", 125, sheet: true)
            try savePage("lookup-down", sheet: true)
            key("\r", 36, sheet: true)
            pump(0.6)
            check(m.page == .memory && !m.showSearch, "方向键下移与回车，打开记忆")
            try savePage("lookup-memory")
        } else { check(false, "⌘K 全局检索窗口") }
        m.showSearch = false
        pump(0.35)
        m.navigate(.overview)
        pump(0.25)
        click(96, 66)
        pump(0.55)
        if let sheet = w.attachedSheet, let editor = sheet.firstResponder as? NSTextView {
            editor.insertText("访谈", replacementRange: NSRange(location: NSNotFound, length: 0))
            pump(0.32)
            try savePage("lookup-active", sheet: true)
            check(sheet.firstResponder === editor, "输入后仍有焦点")
            key("\r", 36, sheet: true)
            pump(0.5)
            check(m.page == .records && m.records.selection == history.conversations.first.map { .conversation($0.id) }, "直接打开匹配的对话")
        } else { check(false, "点击搜索框可立即输入") }
        m.showSearch = false
        pump(0.35)
        m.navigate(.overview)
        pump(0.25)
        click(96, 66)
        pump(0.55)
        if w.attachedSheet != nil {
            key("\u{1b}", 53, sheet: true)
            pump(0.32)
            check(!m.showSearch && w.attachedSheet == nil && m.page == .overview, "Esc 不改变当前页面")
        } else { check(false, "重开搜索") }
        check(key(",", 43, .command) && m.page == .touch, "⌘, 打开设置")
        check(key("[", 33, .command) && m.page == .overview, "⌘[ 返回设置来源")

        // 沿界面真实入口测试，不启动后台调度或真实 Agent。
        if !TaskStore.shared.tasks.isEmpty {
            pump(0.3)
            click(96, 66)
            pump(0.55)
            if let editor = w.attachedSheet?.firstResponder as? NSTextView {
                editor.insertText("整理下周的评审议程", replacementRange: NSRange(location: NSNotFound, length: 0))
                pump(0.36)
                try savePage("lookup-task", sheet: true)
                key("\r", 36, sheet: true)
                pump(0.5)
                check(m.page == .tasks && !m.showSearch && !m.composingTask && TasksPageNavigator.shared.target == nil,
                      "匹配的任务进入详情并消费导航目标")
                try savePage("lookup-detail")
            } else { check(false, "跨页搜索可输入任务名") }
        }
        guard env["TAPKITE_WORKSPACE_REPORTS"] != nil else { return }
        WorkspaceIndex.Link.report(.daily, "2026-12-08", nil).open(m)
        pump(0.65)
        click(852, 65)
        pump(0.48)
        check(m.showReportSettings && w.attachedSheet != nil, "日报首屏进入整理设置")
        if w.attachedSheet != nil {
            try savePage("report-settings", sheet: true)
            let wasSaving = m.keepHistory, originalHour = m.dreamHour
            m.keepHistory = false
            try savePage("report-settings-paused", sheet: true)
            check(m.dreamHour == originalHour, "关闭记录保存时仍保留计划时刻")
            m.keepHistory = wasSaving
            key("\u{1b}", 53, sheet: true)
            pump(0.42)
        }
        check(!m.showReportSettings && m.page == .daily, "关闭整理设置回到原报告")
        DailyPageNavigator.shared.target = DailyTarget(selection: .report(.daily, "2026-12-08"), section: DreamReportLayout.projects.anchor)
        pump(0.46)
        try savePage("report-projects")
        WorkspaceIndex.Link.matter("blog-theme").open(m)
        pump(0.62)
        var sent: [String] = []
        let originalSend = m.sendMatterPrompt
        defer { m.sendMatterPrompt = originalSend }
        m.sendMatterPrompt = { sent.append($0) }
        click(590, 638)
        pump(0.42)
        guard let preview = m.matterDraft, w.attachedSheet != nil else {
            check(false, "事项进入开场白预览"); return
        }
        try savePage("preview-matter", sheet: true)
        check(sent.isEmpty && preview.prompt.contains("blog-theme.md"), "预览显示完整路径，不提前发送")
        key("\u{1b}", 53, sheet: true)
        pump(0.45)
        check(sent.isEmpty && m.matterDraft == nil, "取消发送不调用 Agent")
        click(590, 638)
        pump(0.45)
        guard let next = m.matterDraft, let sheet = w.attachedSheet else { check(false, "可以重新预览"); return }
        m.confirmMatterDraft(preview.id)
        check(sent.isEmpty, "过期的确认不能发送新预览")
        click(sheet.frame.width - 83, sheet.frame.height - 42, sheet: true)
        pump(0.45)
        m.confirmMatterDraft(next.id)
        check(sent == [next.prompt] && w.attachedSheet == nil, "确认按钮只发送一次预览原文")
        m.navigate(.memory)
        pump(0.6)
        let originalSelection = MemoryPageNavigator.shared.lastSelection
        click(653, 65)
        pump(0.28)
        try savePage("memory-filtered")
        check(MemoryPageNavigator.shared.onlyMissing, "记忆页直接筛选缺少证据")
        click(653, 65)
        pump(0.28)
        check(!MemoryPageNavigator.shared.onlyMissing, "再次点击清除筛选")
        if let originalSelection { check(MemoryPageNavigator.shared.lastSelection == originalSelection, "清除筛选恢复原选择") }
        click(553, 65)
        pump(0.42)
        check(m.showReportSettings && w.attachedSheet != nil, "记忆页共用整理设置")
        if w.attachedSheet != nil {
            key("\u{1b}", 53, sheet: true)
            pump(0.4)
        }
    }
}

extension WorkspaceChecks {
    static func firstScope(_ w: NSWindow, _ m: SettingsModel, _ samples: [AgentDiscoveredProject], _ dest: URL) throws {
        precondition(m.preview && w.frame.origin.x < -1000)
        let app = NSApp as! WorkspaceCheckApplication
        app.eventWindow = w
        defer { app.eventWindow = nil }
        let input = Input(w: w, m: m, app: app)
        let defaults = UserDefaults.standard
        let small = w.frame.height < 650
        let center = w.frame.width / 2
        let row: CGFloat = small ? 507 : 569
        func shot(_ name: String, sheet: Bool = false) throws {
            pump(0.22)
            if let target = sheet ? w.attachedSheet : w {
                try save(target, to: dest, name: name)
            } else { check(false, "未能取得 \(name)") }
        }
        // 只读本进程自己的 SwiftUI/AppKit 辅助功能树，无需系统辅助功能授权。
        func verifyProjectLabel(_ name: String, sheet: Bool = false) {
            guard let view = (sheet ? w.attachedSheet : w)?.contentView else {
                check(false, "没有范围页"); return
            }
            // SwiftUI 的节点不一定声明 NSAccessibilityProtocol，按公开的选择器分别读取。
            var visited = Set<ObjectIdentifier>()
            var switches = [String]()
            var choices = [String: Bool]()
            var selected = [String: Int]()
            var enabledSwitches = [Bool]()
            var duplicateChoice = false
            func visit(_ child: Any) {
                guard let item = child as? NSObject,
                      visited.insert(ObjectIdentifier(item)).inserted else { return }
                func read(_ selector: Selector) -> AnyObject? {
                    item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() : nil
                }
                let role = read(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String
                let label = read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String
                if role == "AXCheckBox", let label,
                   label == "Claude Code" || label == "Codex" || samples.contains(where: { $0.name == label }),
                   item.responds(to: #selector(NSAccessibilityProtocol.isAccessibilityEnabled)) {
                    if choices[label] != nil { duplicateChoice = true }
                    choices[label] = item.value(forKey: "accessibilityEnabled") as? Bool
                    selected[label] = (read(#selector(NSAccessibilityProtocol.accessibilityValue)) as? NSNumber)?.intValue
                }
                if label == DailyProjectsDisplay.switchLabel {
                    let state = read(#selector(NSAccessibilityProtocol.accessibilityValue)) as? NSNumber
                    switches.append((role ?? "?") + "=" + (state?.stringValue ?? "?"))
                    if item.responds(to: #selector(NSAccessibilityProtocol.isAccessibilityEnabled)),
                       let enabled = item.value(forKey: "accessibilityEnabled") as? Bool {
                        enabledSwitches.append(enabled)
                    }
                }
                for next in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [Any] ?? [] { visit(next) }
            }
            visit(view)
            if sheet || name == "guide-projects" {
                print("可操作的来源及项目 \(dest.lastPathComponent)/\(name).png · \(choices.values.filter { $0 }.count) / \(choices.count)")
                for label in choices.keys.sorted() {
                    print("AX 选项 \(dest.lastPathComponent)/\(name).png · \(label) · AXEnabled=\(choices[label] == true) · AXValue=\(selected[label] ?? -1)")
                }
                check(choices.count == samples.count + 2 && choices.values.allSatisfy { $0 == m.projects.config.enabled },
                      "总开关控制所有来源与项目的可操作状态 \(name)")
                check(!duplicateChoice && selected.count == choices.count && selected.values.allSatisfy { $0 == 1 },
                      "每个选项都有唯一名称，停用时仍可得知原有勾选 \(name)")
            }
            let expected = m.projects.config.enabled ? "1" : "0"
            print("范围辅助功能 \(dest.lastPathComponent)/\(name).png · \(DailyProjectsDisplay.switchLabel) · \(switches) · AXEnabled=\(enabledSwitches)")
            check(switches == ["AXCheckBox=" + expected], "范围开关读出唯一名称、开关角色和实际开关状态 \(name)")
            check(enabledSwitches == [true], "主开关本身可以操作 \(name)")
        }
        // 同一离屏窗口连续切换主题时，先卸载上一个测试的欢迎页和表单。
        m.onboarding = nil
        pump(0.28)
        var stored = AgentSessionsConfig()
        m.projects = DailyAgentsModel(load: { stored }, save: { stored = $0 }, discover: { samples }, clock: { now })
        m.dreamEnabled = true
        m.keepHistory = true
        m.axTrusted = false
        m.micStatus = .notDetermined
        m.speechStatus = .notDetermined
        defaults.removeObject(forKey: "onboarded")
        m.presentGuide(practice: false)
        pump(0.52)
        try shot("welcome")
        print("首次范围", dest.lastPathComponent, m.firstWelcome, m.projects.discovering, stored.firstOn as Any, stored.initialThrough as Any)
        check(m.firstWelcome && !m.projects.discovering && stored.initialThrough == nil &&
              stored.firstOn == nil && !WorkspaceLaunch.permitsAutomaticReport(), "欢迎页不提前读取或初始化范围")
        input.click(center + (small ? 310 : 334), row)
        check(!m.dreamEnabled && !m.projects.discovering && stored.firstOn == nil, "欢迎页可在不扫描项目时直接关闭整理")
        input.click(center + (small ? 310 : 334), row)
        check(m.dreamEnabled && stored.enabled, "重新开启整理保留原项目偏好")
        input.click(center + 224, row)
        pump(0.5)
        guard w.attachedSheet != nil else {
            check(false, "从引导打开范围，不显示主窗口侧栏")
            return
        }
        try shot("scope", sheet: true)
        verifyProjectLabel("scope", sheet: true)
        check(stored.projects.count == samples.count && stored.firstOn != nil, "首次查看范围默认勾选已有项目")
        check(!WorkspaceLaunch.permitsAutomaticReport(), "看完初始项目仍不自动整理")
        let before = stored
        input.click(59, 339, sheet: true)
        input.click(238, 244, sheet: true)
        check(!stored.includes(project: samples[0].root) && !stored.includes(agent: AgentSessions.codex) &&
              stored.includes(agent: AgentSessions.claudeCode), "逐一取消来源或项目")
        try shot("scope-selection", sheet: true)
        // 双位数计数也应给“首次/新增”文案保留完整的一行。
        let extra = (4...34).map {
            AgentDiscoveredProject(root: "/Samples/project-\($0)", name: "示例项目 \($0)",
                                   agents: [AgentSessions.codex], sessions: 1, last: now)
        }
        m.projects.apply(samples + extra)
        check(stored.projects.count == 2, "重新发现不会扩大已选项目")
        for project in extra.prefix(10) { m.projects.setProject(project.root, true) }
        let many = DailyProjectsDisplay.pane(config: stored, discovered: m.projects.discovered, fresh: m.projects.fresh, calendar: .current)
        check(many.included == 12 && many.projects.count == 34, "两位数的已选与候选项目")
        try shot("scope-many", sheet: true)
        for project in extra.prefix(10) { m.projects.setProject(project.root, false) }
        m.projects.apply(samples)
        input.click(643, 37, sheet: true)
        pump(0.35)
        check(w.attachedSheet == nil && !WorkspaceLaunch.completedGuide(), "完成只关范围表单，仍在引导")
        // 中途退出，下次打开引导仍能看到未勾选和新增项目。
        let snapshot = stored
        m.onboarding = nil
        pump(0.3)
        m.projects = DailyAgentsModel(load: { snapshot }, save: { stored = $0 }, discover: { samples }, clock: { now })
        m.presentGuide(practice: false)
        pump(0.15)
        let text = FirstReportScope.summary(automatic: true, saving: true, config: stored)
        check(text.contains("2 个项目"), "欢迎页据实列已选项目数")
        let textWidth = (text as NSString).size(withAttributes: [.font:NSFont.systemFont(ofSize: 14)]).width
        input.click(center + textWidth / 2 + 6, row)
        pump(0.4)
        guard w.attachedSheet != nil else { check(false, "调整后可再次打开同一范围"); return }
        check(!stored.includes(project: samples[0].root) && !stored.includes(agent: AgentSessions.codex),
              "再次打开不覆盖项目与来源的手动选择")
        check(m.projects.discovered.count == samples.count && m.projects.config.projects == snapshot.projects,
              "重新打开首次范围时列出未选项，恢复手动选择")
        input.click(238, 244, sheet: true)
        input.click(59, 339, sheet: true)
        check(Set(stored.projects) == Set(before.projects) && Set(stored.agents) == Set(before.agents), "可以在原位置改变选择")
        input.click(630, 180, sheet: true)
        try shot("scope-limited", sheet: true)
        verifyProjectLabel("scope-limited", sheet: true)
        check(!stored.enabled && stored.projects.count == samples.count, "手动关闭外部项目，保留选择")
        let paused = stored
        input.click(237, 244, sheet: true)
        input.click(59, 339, sheet: true)
        check(stored == paused, "关闭后无法点击来源或项目框修改停用中的选择")
        input.click(630, 105, sheet: true)
        try shot("scope-paused", sheet: true)
        check(!m.dreamEnabled, "日报总开关独立于项目开关")
        _ = input.key("\u{1b}", 53, sheet: true)
        pump(0.4)
        try shot("welcome-paused")
        check(w.attachedSheet == nil && m.firstWelcome, "关闭范围后原位返回")
        check(!m.dreamEnabled && !stored.enabled, "保留两项更改")
        check(!WorkspaceLaunch.completedGuide(), "范围表单不代替引导完成标记")
        if let sheet = w.attachedSheet { w.endSheet(sheet); pump(0.35) }
        m.dreamEnabled = true
        try shot("welcome-limited")
        input.click(center + (small ? 310 : 334), row)
        input.click(center, small ? 563 : 631)
        pump(0.26)
        try shot("permissions-required")
        check(m.onboarding?.step == .permissions && !WorkspaceLaunch.completedGuide(), "欢迎页继续只进入权限设置")
        input.click(w.frame.width - 88, small ? 25 : 31)
        input.click(center + 48, small ? 542 : 589)
        check(m.onboarding?.step == .permissions && !WorkspaceLaunch.completedGuide(), "旧跳过入口和主按钮都不能绕过权限")
        m.micStatus = .authorized
        pump(0.26)
        input.click(center + 48, small ? 542 : 589)
        check(m.onboarding?.step == .permissions, "只有麦克风权限不能进入练习")
        m.speechStatus = .authorized
        pump(0.26)
        input.click(center + 48, small ? 542 : 589)
        pump(0.4)
        try shot("practice-start")
        check(m.onboarding?.step == .practice && !WorkspaceLaunch.completedGuide(), "两项语音权限允许后可练习")
        input.click(center, small ? 521 : 595)
        pump(0.38)
        try shot("practice-skip")
        check(m.onboarding?.step == .finish, "只有练习可以跳过")
        _ = input.key("\r", 36)
        pump(0.32)
        check(m.onboarding == nil && m.page == .overview && WorkspaceLaunch.completedGuide() &&
              !stored.enabled && !m.dreamEnabled && !WorkspaceLaunch.permitsAutomaticReport(),
              "授权并跳过练习后不扩大整理范围")
        m.micStatus = .notDetermined
        m.speechStatus = .notDetermined
        m.dreamEnabled = true
        m.presentGuide(practice: false)
        check(!m.firstWelcome, "以后重温时不重新展示首次范围设置")
        m.finishGuide(.overview)
        defaults.removeObject(forKey: "onboarded")
        m.presentGuide(practice: true)
        m.finishGuide(.overview)
        check(!WorkspaceLaunch.completedGuide(), "从菜单单独练习不代表完成首次引导")
        // 单项复习缺少权限时仅允许返回原入口。
        m.navigate(.guide)
        m.presentGuide(practice: true)
        try shot("guide-permission")
        check(m.practiceReturnTitle == "返回手势指南", "缺少权限时明确返回指南")
        input.click(center - 70, small ? 542 : 589)
        pump(0.28)
        check(m.onboarding == nil && m.page == .guide && !WorkspaceLaunch.completedGuide(), "单练返回不完成首次引导")
        m.presentGuide(practice: true)
        m.configureDuringGuide(.general)
        try shot("guide-settings")
        verifyProjectLabel("guide-settings")
        check(m.preferencesBackTitle == "返回引导", "演示中临时查看设置后仍能返回演示")
        input.click(small ? 742 : 905, small ? 423 : 452)
        check(m.page == .projects && !m.projects.discovering && stored == paused, "停用时可查看保留范围，不自动扫描或开启")
        try shot("guide-projects")
        verifyProjectLabel("guide-projects")
        check(m.preferencesBackTitle == "返回通用", "范围设置先回通用")
        m.backFromPreferences()
        m.backFromPreferences()
        pump(0.32)
        check(m.onboarding?.visibleStep(voiceReady: false) == .permissions && !m.connectingAI, "二级设置原路退回权限页")
        m.finishGuide()
        check(m.page == .guide && m.onboarding == nil && !WorkspaceLaunch.completedGuide(), "返回指南不写完成标记")
        m.presentGuide(practice: true)
        m.configureDuringGuide(.general)
        check(m.preferencesBackTitle == "返回引导", "缺语音权限时实际回到授权页")
        m.micStatus = .authorized
        m.speechStatus = .authorized
        check(m.preferencesBackTitle == "返回练习", "两项权限就绪后可回到语音练习")
        try shot("practice-settings")
        m.backFromPreferences()
        m.finishGuide()
        m.micStatus = .notDetermined
        m.speechStatus = .notDetermined
        m.navigate(.overview)
        m.presentGuide(practice: false)
        m.onboarding?.step = .permissions
        pump(0.26)
        input.click(w.frame.width - 88, small ? 25 : 31)
        check(m.onboarding?.step == .permissions && !WorkspaceLaunch.completedGuide() &&
              m.micStatus == .notDetermined && m.speechStatus == .notDetermined, "权限页右上角不再支持跳过")
        m.micStatus = .authorized
        m.speechStatus = .authorized
        defaults.removeObject(forKey: "onboarded")
        // 暂停任一自动整理条件，完成引导时只能锁定日期。随后发现的新项目须手动选择。
        for save in [true, false] {
            var frozen = AgentSessionsConfig()
            let day = now.addingTimeInterval(-86_400)
            let model = DailyAgentsModel(load: { frozen }, save: { frozen = $0 },
                                         discover: { samples }, clock: { day })
            m.projects = model
            m.keepHistory = save
            m.dreamEnabled = !save
            m.presentGuide(practice: false)
            m.onboarding?.step = .finish
            m.finishGuide()
            pump(0.1)
            check(frozen.initialThrough == day && frozen.firstOn == nil && !model.discovering && model.discovered.isEmpty,
                  "完成引导只保存初选截止日期，不扫描")
            let later = AgentDiscoveredProject(root: "/Samples/next", name: "稍后新建", agents: [AgentSessions.codex], sessions: 1, last: now)
            let restored = DailyAgentsModel(load: { frozen }, save: { frozen = $0 },
                                           discover: { samples + [later] }, clock: { now })
            restored.freezeInitialSelection()
            check(frozen.initialThrough == day, "截止日期跨启动不漂移")
            restored.refresh()
            pump(0.3)
            check(frozen.firstOn == day && frozen.initialThrough == nil && !frozen.includes(project: later.root)
                  && restored.discovered.contains(later) && frozen.includes(project: samples[0].root),
                  "恢复时按原日期初选，新项目可手选")
            defaults.removeObject(forKey: "onboarded")
        }
        // 设置关闭时说明保留的手动日报和既有记录。
        m.navigate(.general)
        try shot("history-off")
        verifyProjectLabel("history-off")
        m.keepHistory = true
        m.dreamEnabled = true
        m.navigate(.overview)
        let untouched = DailyAgentsModel(load: { AgentSessionsConfig() }, save: { _ in }, discover: { samples })
        m.projects = untouched
        m.presentGuide(practice: false)
        let controller = SettingsWindowController(model: m)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        check(!WorkspaceLaunch.completedGuide() && !untouched.discovering && untouched.config.initialThrough == nil,
              "首屏直接关窗不开始扫描、不推进自动整理")
    }
}
