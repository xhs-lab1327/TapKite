// CommandExecutor.swift — 指令执行器
// 在内部后台串行队列依次执行指令（所有 AX 读写、启动应用、发送按键都不在主线程），
// 多条指令合并成一条结果消息，completion 回到主线程。
import Cocoa
import ApplicationServices

final class CommandExecutor {
    static let shared = CommandExecutor()
    private init() {}

    private let queue = DispatchQueue(label: "tapkite.executor", qos: .userInitiated)

    /// 多条指令之间的间隔（例如先打开应用再靠左，要给窗口出现留时间）
    static let interCommandDelay: TimeInterval = 0.25
    /// 等待应用窗口出现的最长时间
    static let windowWaitTimeout: TimeInterval = 3

    /// 在内部后台串行队列依次执行，completion 在主线程回调（多条指令合并成一条结果消息）。
    /// 某条指令失败后，后面的指令不再执行（避免作用到错误的对象上）。
    func execute(_ commands: [Command], context: VoiceContext, completion: @escaping (ExecResult) -> Void) {
        queue.async {
            var results: [ExecResult] = []
            var skipped = 0
            var session = Session(context: context)
            for (i, command) in commands.enumerated() {
                if i > 0 { Thread.sleep(forTimeInterval: Self.interCommandDelay) }
                let started = Date()
                let r = self.run(command, session: &session)
                Log.info("[执行] \(command.summary) → \(r.success ? "成功" : "失败")：\(r.message)（\(Int(Date().timeIntervalSince(started) * 1000))ms）")
                results.append(r)
                if !r.success {
                    skipped = commands.count - i - 1
                    break
                }
            }
            let merged = Self.merge(results, skipped: skipped)
            DispatchQueue.main.async { completion(merged) }
        }
    }

    /// 合并多条结果：消息用「；」连接，全部成功才算成功
    static func merge(_ results: [ExecResult], skipped: Int = 0) -> ExecResult {
        guard !results.isEmpty else { return .fail("没有可以执行的指令") }
        if results.count == 1 && skipped == 0 { return results[0] }
        var parts = results.map(\.message).filter { !$0.isEmpty }
        if skipped > 0 { parts.append("后面 \(skipped) 条指令没有执行") }
        return ExecResult(success: skipped == 0 && results.allSatisfy(\.success), message: parts.joined(separator: "；"))
    }

    /// 网页搜索 URL：模板里的 %@ 替换为 URL 编码后的关键词（模板里没有 %@ 就追加在末尾）
    static func searchURL(template: String, query: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/;:@$,'!*()")
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let s = template.contains("%@") ? template.replacingOccurrences(of: "%@", with: encoded) : template + encoded
        return URL(string: s)
    }

    // MARK: - 单条指令

    /// 一次 execute 期间的状态：同一句话里先「打开 X」，后面不带应用名的窗口指令就作用于 X
    private struct Session {
        let context: VoiceContext
        var lastApp: AppEntry?
    }

    private func run(_ command: Command, session: inout Session) -> ExecResult {
        switch command {
        case .openApp(let entry):
            let r = openApp(entry)
            if r.success { session.lastApp = entry }
            return r
        case .quitApp(let entry, let force):
            return quitApp(entry, force: force)
        case .hideApp(let entry):
            return hideApp(entry)
        case .window(let action, let app):
            // 没说应用名、但同一句话里刚打开过应用 → 作用于刚打开的应用，并给它的窗口多留些出现时间
            let inherited = app == nil && session.lastApp != nil
            return runWindow(action, app: app ?? session.lastApp, context: session.context, patientWait: inherited)
        case .system(let action):
            return SystemActions.perform(action)
        case .webSearch(let query):
            guard let url = Self.searchURL(template: Settings.shared.searchURLTemplate, query: query) else {
                return .fail(query.trimmingCharacters(in: .whitespaces).isEmpty ? "要搜索什么呢？" : "搜索地址模板无效，请检查设置")
            }
            return NSWorkspace.shared.open(url) ? .ok("正在搜索「\(query)」") : .fail("无法打开浏览器搜索「\(query)」")
        case .openURL(let url):
            return NSWorkspace.shared.open(url) ? .ok("已打开 \(url.host ?? url.absoluteString)") : .fail("无法打开 \(url.absoluteString)")
        case .unresolved(_, let reason):
            return .fail(reason)
        case .unknown(let text):
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .fail(t.isEmpty ? "没听清，请再说一次" : "没听懂：\(t)")
        }
    }

    // MARK: - 应用

    private func running(_ entry: AppEntry) -> NSRunningApplication? {
        entry.runningInstances.first { !$0.isTerminated }
    }

    private func openApp(_ entry: AppEntry) -> ExecResult {
        let name = entry.displayName
        if let app = running(entry) {
            if app.isHidden { app.unhide() }
            app.activate(options: [])
            if AX.isTrusted { AX.app(app.processIdentifier).set(kAXFrontmostAttribute, kCFBooleanTrue) }
            // 应用在运行但没有可见窗口（一个都没有 / 全部最小化 / 没有辅助功能权限无法判断）
            // → 像点程序坞图标一样「重新打开」，让它显示窗口
            var hasVisibleWindow = false
            if AX.isTrusted {
                let windows = AX.app(app.processIdentifier).elements(kAXWindowsAttribute)
                hasVisibleWindow = windows.contains {
                    $0.subrole == kAXStandardWindowSubrole && $0.bool(kAXMinimizedAttribute) != true
                }
            }
            if !hasVisibleWindow {
                _ = SystemActions.launchApp(at: app.bundleURL ?? entry.bundleURL, activate: true, timeout: 2)
            }
            return .ok("已切换到「\(name)」")
        }
        let r = SystemActions.launchApp(at: entry.bundleURL, activate: true, timeout: 5)
        if let e = r.error { return .fail("打开「\(name)」失败：\(e.localizedDescription)") }
        if r.timedOut { return .ok("正在打开「\(name)」") }
        return .ok("已打开「\(name)」")
    }

    private func quitApp(_ entry: AppEntry, force: Bool) -> ExecResult {
        let name = entry.displayName
        let apps = entry.runningInstances.filter { !$0.isTerminated }
        guard !apps.isEmpty else { return .ok("「\(name)」没有在运行") }
        if apps.contains(where: { $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }) {
            return .fail("请从菜单栏图标退出 TapKite")
        }
        let sent = apps.map { force ? $0.forceTerminate() : $0.terminate() }
        guard sent.contains(true) else { return .fail("「\(name)」拒绝退出") }
        return .ok(force ? "已强制退出「\(name)」" : "已退出「\(name)」")
    }

    private func hideApp(_ entry: AppEntry) -> ExecResult {
        let name = entry.displayName
        let apps = entry.runningInstances.filter { !$0.isTerminated }
        guard !apps.isEmpty else { return .ok("「\(name)」没有在运行") }
        let sent = apps.map { $0.hide() || $0.isHidden }
        return sent.contains(true) ? .ok("已隐藏「\(name)」") : .fail("隐藏「\(name)」失败")
    }

    // MARK: - 窗口

    /// 未运行时会先打开应用再操作的动作（布局类、全屏、换屏、新建窗口/标签页）
    private static func launchesIfNotRunning(_ a: WindowAction) -> Bool {
        if WindowManager.isLayoutAction(a) { return true }
        switch a {
        case .toggleFullScreen, .enterFullScreen, .nextDisplay, .newWindow, .newTab: return true
        default: return false
        }
    }

    private func runWindow(_ action: WindowAction, app entry: AppEntry?, context: VoiceContext, patientWait: Bool = false) -> ExecResult {
        let wm = WindowManager.shared

        if let entry {
            // 指定了应用：隐藏/退出不需要窗口
            if action == .quitApp { return quitApp(entry, force: false) }
            if action == .hideApp { return hideApp(entry) }
            // 长按的正是这个应用的窗口 → 就操作被长按的那个窗口，而不是它的焦点窗口
            if let ctx = context.windowTarget, entry.runningInstances.contains(where: { $0.processIdentifier == ctx.pid }) {
                return wm.perform(action, on: ctx)
            }
            let name = entry.displayName
            var justLaunched = false
            if running(entry) == nil {
                guard Self.launchesIfNotRunning(action) else { return .fail("「\(name)」没有在运行") }
                let r = SystemActions.launchApp(at: entry.bundleURL, activate: true, timeout: 5)
                if let e = r.error { return .fail("打开「\(name)」失败：\(e.localizedDescription)") }
                justLaunched = true
                // 新建窗口/标签页：应用刚启动时通常自带一个新窗口，不必再按快捷键
                if action == .newWindow || action == .newTab { return .ok("已打开「\(name)」") }
            }
            guard AX.isTrusted else { return .fail(SystemActions.accessibilityHint) }
            let patient = justLaunched || patientWait
            guard let target = waitForWindow(of: entry, timeout: patient ? Self.windowWaitTimeout : 1) else {
                return .fail(patient ? "「\(name)」已经打开，但等了 \(Int(Self.windowWaitTimeout)) 秒还没有出现窗口" : "「\(name)」没有打开的窗口")
            }
            return wm.perform(action, on: target)
        }

        if let target = context.windowTarget { return wm.perform(action, on: target) }
        guard AX.isTrusted else { return .fail(SystemActions.accessibilityHint) }
        guard let target = wm.frontmostWindow() else { return .fail("没有找到可操作的窗口") }
        return wm.perform(action, on: target)
    }

    /// 轮询等待应用出现窗口
    private func waitForWindow(of entry: AppEntry, timeout: TimeInterval) -> WindowTarget? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let app = running(entry), let w = WindowManager.shared.window(of: app) { return w }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return nil
    }
}
