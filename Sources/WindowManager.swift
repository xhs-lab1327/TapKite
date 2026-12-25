// WindowManager.swift — 窗口布局与窗口动作（AX）
// 约定：
// - perform / frontmostWindow / window(of:) 都会做同步 AX 调用，必须在后台队列调用（CommandExecutor 已保证）。
// - 所有几何计算都是纯函数（CG 坐标，左上角原点，y 向下），结果取整到整数点，便于单元测试。
import Cocoa
import ApplicationServices

private let axTrue: CFTypeRef = kCFBooleanTrue
private let axFalse: CFTypeRef = kCFBooleanFalse

final class WindowManager {
    static let shared = WindowManager()
    private init() {}

    private let lock = NSLock()
    private var restoreStore = RestoreStore()

    // MARK: - 公开接口

    /// 在调用线程同步执行（执行器会在后台队列调用）
    func perform(_ action: WindowAction, on window: WindowTarget) -> ExecResult {
        let name = window.appName
        if Thread.isMainThread { Log.diag("[窗口] ⚠️ 在主线程执行 \(action.rawValue)，AX 调用可能卡住界面") }

        // 应用级动作，不需要辅助功能权限
        switch action {
        case .hideApp:
            guard let app = window.app, !app.isTerminated else { return .ok("「\(name)」已经退出了") }
            return app.hide() || app.isHidden ? .ok("已隐藏「\(name)」") : .fail("隐藏「\(name)」失败")
        case .quitApp:
            guard let app = window.app, !app.isTerminated else { return .ok("「\(name)」已经退出了") }
            return app.terminate() ? .ok("已退出「\(name)」") : .fail("「\(name)」拒绝退出")
        default:
            break
        }

        guard AX.isTrusted else { return .fail(SystemActions.accessibilityHint) }
        AXUIElementSetMessagingTimeout(window.element, 0.5)

        // 全屏窗口不能最小化、也没有位置可还原：「缩小」「还原」= 退出全屏
        if action == .minimize || action == .restore, window.element.bool("AXFullScreen") == true {
            return setFullScreen(window, .exitFullScreen)
        }

        switch action {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf,
             .topLeft, .topRight, .bottomLeft, .bottomRight,
             .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
             .maximize, .center:
            return applyLayout(action, to: window)
        case .restore:
            return restore(window)
        case .nextDisplay:
            return moveToNextDisplay(window)
        case .toggleFullScreen, .enterFullScreen, .exitFullScreen:
            return setFullScreen(window, action)
        case .minimize:
            return minimize(window)
        case .close:
            return close(window)
        case .newWindow, .newTab, .closeTab, .reload:
            return sendAppShortcut(action, to: window)
        case .hideApp, .quitApp:
            return .fail("内部错误")   // 上面已处理
        }
    }

    /// 前台应用的当前窗口（排除本应用）。前台应用没有窗口时，回退到屏幕上最靠前的普通窗口。
    func frontmostWindow() -> WindowTarget? {
        if let app = NSWorkspace.shared.frontmostApplication, !Self.isSelf(app), let w = window(of: app) {
            return w
        }
        let infos = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let selfPID = ProcessInfo.processInfo.processIdentifier
        for cand in Self.frontWindowCandidates(from: infos, excludingPID: selfPID) {
            guard let app = NSRunningApplication(processIdentifier: cand.pid), !Self.isSelf(app),
                  app.activationPolicy == .regular else { continue }
            let appEl = AX.app(cand.pid)
            if let el = appEl.elements(kAXWindowsAttribute).first(where: { $0.windowID == cand.windowID }) {
                AXUIElementSetMessagingTimeout(el, 0.5)
                if let t = AX.windowTarget(el) { return t }
            }
            if let w = window(of: app) { return w }
        }
        return nil
    }

    /// 某应用的当前窗口（应用需在运行）
    func window(of app: NSRunningApplication) -> WindowTarget? {
        guard !app.isTerminated, AX.isTrusted, let el = AX.focusedWindow(of: app.processIdentifier) else { return nil }
        AXUIElementSetMessagingTimeout(el, 0.5)
        return AX.windowTarget(el)
    }

    // MARK: - 纯几何（单元测试覆盖）

    /// 计算布局目标矩形（纯函数，CG 坐标）；非布局动作返回 nil
    static func targetFrame(for action: WindowAction, current: CGRect, visible: CGRect) -> CGRect? {
        let v = visible
        switch action {
        case .leftHalf:       return fraction(v, x: (0, 1.0 / 2), y: (0, 1))
        case .rightHalf:      return fraction(v, x: (1.0 / 2, 1), y: (0, 1))
        case .topHalf:        return fraction(v, x: (0, 1), y: (0, 1.0 / 2))
        case .bottomHalf:     return fraction(v, x: (0, 1), y: (1.0 / 2, 1))
        case .topLeft:        return fraction(v, x: (0, 1.0 / 2), y: (0, 1.0 / 2))
        case .topRight:       return fraction(v, x: (1.0 / 2, 1), y: (0, 1.0 / 2))
        case .bottomLeft:     return fraction(v, x: (0, 1.0 / 2), y: (1.0 / 2, 1))
        case .bottomRight:    return fraction(v, x: (1.0 / 2, 1), y: (1.0 / 2, 1))
        case .leftThird:      return fraction(v, x: (0, 1.0 / 3), y: (0, 1))
        case .centerThird:    return fraction(v, x: (1.0 / 3, 2.0 / 3), y: (0, 1))
        case .rightThird:     return fraction(v, x: (2.0 / 3, 1), y: (0, 1))
        case .leftTwoThirds:  return fraction(v, x: (0, 2.0 / 3), y: (0, 1))
        case .rightTwoThirds: return fraction(v, x: (1.0 / 3, 1), y: (0, 1))
        case .maximize:       return fraction(v, x: (0, 1), y: (0, 1))
        case .center:         return centered(size: current.size, in: v)
        default:              return nil
        }
    }

    /// 按比例切分可用区。先算出各条边再分别取整，保证相邻两块之间既不重叠也没有缝。
    static func fraction(_ v: CGRect, x: (CGFloat, CGFloat), y: (CGFloat, CGFloat)) -> CGRect {
        let x0 = (v.minX + v.width * x.0).rounded(), x1 = (v.minX + v.width * x.1).rounded()
        let y0 = (v.minY + v.height * y.0).rounded(), y1 = (v.minY + v.height * y.1).rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 在可用区内居中，尺寸超出可用区就裁剪
    static func centered(size: CGSize, in v: CGRect) -> CGRect {
        let minX = v.minX.rounded(), minY = v.minY.rounded()
        let maxX = v.maxX.rounded(), maxY = v.maxY.rounded()
        let w = min(size.width.rounded(), maxX - minX)
        let h = min(size.height.rounded(), maxY - minY)
        var x = (v.midX - w / 2).rounded(), y = (v.midY - h / 2).rounded()
        x = min(max(x, minX), maxX - w)
        y = min(max(y, minY), maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 尺寸固定（或被应用限制）时的位置：在目标区域内居中，再夹回可用区，超出时自然贴边
    static func placement(size: CGSize, in target: CGRect, visible v: CGRect) -> CGRect {
        var x = (target.midX - size.width / 2).rounded()
        var y = (target.midY - size.height / 2).rounded()
        x = max(min(x, (v.maxX - size.width).rounded()), v.minX.rounded())
        y = max(min(y, (v.maxY - size.height).rounded()), v.minY.rounded())
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// 移到另一块屏幕：保持相对位置与相对比例，并保证完全落在目标屏幕可用区内
    static func relocate(_ f: CGRect, from s: CGRect, to d: CGRect) -> CGRect {
        guard s.width > 0, s.height > 0 else { return centered(size: f.size, in: d) }
        let w = min(f.width / s.width * d.width, d.width)
        let h = min(f.height / s.height * d.height, d.height)
        var x = d.minX + (f.minX - s.minX) / s.width * d.width
        var y = d.minY + (f.minY - s.minY) / s.height * d.height
        x = min(max(x, d.minX), d.maxX - w)
        y = min(max(y, d.minY), d.maxY - h)
        let x0 = x.rounded(), y0 = y.rounded()
        return CGRect(x: x0, y: y0, width: (x + w).rounded() - x0, height: (y + h).rounded() - y0)
    }

    /// 与矩形相交面积最大的屏幕下标
    static func screenIndex(for r: CGRect, among screens: [CGRect]) -> Int? {
        var best: (Int, CGFloat)?
        for (i, s) in screens.enumerated() {
            let inter = s.intersection(r)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > (best?.1 ?? -1) { best = (i, area) }
        }
        return best?.0
    }

    static func isClose(_ a: CGRect, _ b: CGRect, tolerance t: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t && abs(a.width - b.width) <= t && abs(a.height - b.height) <= t
    }

    static func isLayoutAction(_ a: WindowAction) -> Bool {
        switch a {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf, .topLeft, .topRight, .bottomLeft, .bottomRight,
             .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds, .maximize, .center:
            return true
        default:
            return false
        }
    }

    /// 动作成功后的提示短语：「已将「微信」靠左」
    static func phrase(for a: WindowAction) -> String {
        switch a {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .center, .restore, .minimize:
            return a.title
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return "移到" + a.title
        case .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds:
            return "放到" + a.title
        case .nextDisplay:
            return "移到另一块屏幕"
        default:
            return a.title
        }
    }

    // MARK: - 还原记录

    /// 还原记录的键：优先 windowID，没有就用 pid + 标题
    static func restoreKey(windowID: CGWindowID?, pid: pid_t, title: String?) -> String {
        if let id = windowID { return "wid:\(id)" }
        return "pid:\(pid):\(title ?? "")"
    }

    /// 纯数据：记录「本工具第一次调整之前」的位置。
    /// 连续调整时保留最初的位置；若用户在两次调整之间手动挪过窗口，就以新位置为准。
    struct RestoreStore {
        struct Record: Equatable {
            var original: CGRect
            var applied: CGRect?
        }
        private(set) var records: [String: Record] = [:]
        private var order: [String] = []
        let capacity: Int

        init(capacity: Int = 200) { self.capacity = capacity }

        mutating func willChange(key: String, current: CGRect, tolerance: CGFloat = 4) {
            if let r = records[key], let applied = r.applied, WindowManager.isClose(applied, current, tolerance: tolerance) {
                return   // 仍在本工具上次放置的位置 → 保留最初的位置
            }
            records[key] = Record(original: current, applied: nil)
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > capacity { records.removeValue(forKey: order.removeFirst()) }
        }

        mutating func didApply(key: String, frame: CGRect) {
            records[key]?.applied = frame
        }

        func original(for key: String) -> CGRect? { records[key]?.original }

        mutating func remove(_ key: String) {
            records.removeValue(forKey: key)
            order.removeAll { $0 == key }
        }
    }

    private func restoreKey(for w: WindowTarget) -> String {
        let wid = w.windowID ?? w.element.windowID
        return Self.restoreKey(windowID: wid, pid: w.pid, title: wid == nil ? w.element.title : nil)
    }

    private func withStore<T>(_ body: (inout RestoreStore) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&restoreStore)
    }

    // MARK: - 前台窗口候选（纯函数）

    /// 从 CGWindowListCopyWindowInfo 结果里按前后顺序挑出普通窗口（layer 0、可见、不太小、非本进程）
    static func frontWindowCandidates(from infos: [[String: Any]], excludingPID selfPID: pid_t) -> [(pid: pid_t, windowID: CGWindowID)] {
        infos.compactMap { info in
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != selfPID,
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  ((info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1) == 0 else { return nil }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 { return nil }
            if let b = info[kCGWindowBounds as String] as? NSDictionary,
               let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.width < 50 || r.height < 50 { return nil }
            return (pid, wid)
        }
    }

    private static func isSelf(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return true }
        if let mine = Bundle.main.bundleIdentifier, app.bundleIdentifier == mine { return true }
        return false
    }

    // MARK: - 布局

    private func applyLayout(_ action: WindowAction, to w: WindowTarget) -> ExecResult {
        let name = w.appName
        let el = w.element
        if let failure = prepareForMove(w) { return failure }
        guard let current = el.frame else { return .fail("读取不到「\(name)」的窗口位置（窗口可能已经关闭，或应用没有响应）") }
        guard let screen = ScreenGeometry.screen(for: current) else { return .fail("找不到「\(name)」所在的屏幕") }
        let visible = ScreenGeometry.visibleFrameCG(screen)
        guard let target = Self.targetFrame(for: action, current: current, visible: visible) else { return .fail("不支持的布局动作") }

        let key = restoreKey(for: w)
        withStore { $0.willChange(key: key, current: current) }
        let outcome = setFrame(target, on: w, visible: visible)
        if let actual = outcome.actual { withStore { $0.didApply(key: key, frame: actual) } }
        if !outcome.moved { return .fail("「\(name)」拒绝移动窗口（应用可能没有响应）") }
        bringToFront(w)
        return .ok("已将「\(name)」\(Self.phrase(for: action))" + outcome.note)
    }

    private func restore(_ w: WindowTarget) -> ExecResult {
        let name = w.appName
        let key = restoreKey(for: w)
        guard let original = withStore({ $0.original(for: key) }) else { return .fail("没有可以还原的位置") }
        if let failure = prepareForMove(w) { return failure }
        let visible = ScreenGeometry.screen(for: original).map(ScreenGeometry.visibleFrameCG) ?? original
        let outcome = setFrame(original, on: w, visible: visible)
        if !outcome.moved { return .fail("「\(name)」拒绝移动窗口（应用可能没有响应）") }
        withStore { $0.remove(key) }
        bringToFront(w)
        return .ok("已将「\(name)」还原" + outcome.note)
    }

    private func moveToNextDisplay(_ w: WindowTarget) -> ExecResult {
        let name = w.appName
        let screens = NSScreen.screens
        guard screens.count > 1 else { return .fail("只有一块屏幕") }
        if let failure = prepareForMove(w) { return failure }
        guard let current = w.element.frame else { return .fail("读取不到「\(name)」的窗口位置") }
        let fulls = screens.map { ScreenGeometry.toCG($0.frame) }
        let visibles = screens.map { ScreenGeometry.visibleFrameCG($0) }
        guard let i = Self.screenIndex(for: current, among: fulls) else { return .fail("找不到「\(name)」所在的屏幕") }
        let j = (i + 1) % screens.count
        let target = Self.relocate(current, from: visibles[i], to: visibles[j])

        let key = restoreKey(for: w)
        withStore { $0.willChange(key: key, current: current) }
        let outcome = setFrame(target, on: w, visible: visibles[j])
        if let actual = outcome.actual { withStore { $0.didApply(key: key, frame: actual) } }
        if !outcome.moved { return .fail("「\(name)」拒绝移动窗口（应用可能没有响应）") }
        bringToFront(w)
        return .ok("已将「\(name)」移到另一块屏幕" + outcome.note)
    }

    /// 移动前的准备：最小化的先恢复；原生全屏的窗口不能移动
    private func prepareForMove(_ w: WindowTarget) -> ExecResult? {
        let el = w.element
        if el.bool("AXFullScreen") == true { return .fail("「\(w.appName)」正处于全屏状态，请先退出全屏再调整") }
        if el.bool(kAXMinimizedAttribute) == true {
            el.set(kAXMinimizedAttribute, axFalse)
            Thread.sleep(forTimeInterval: 0.35)   // 等待从程序坞弹出的动画
        }
        return nil
    }

    private struct FrameOutcome {
        var actual: CGRect?
        var moved: Bool
        var note: String
    }

    /// 稳健地设置窗口 frame（参考 Rectangle）：
    /// 临时关闭 AXEnhancedUserInterface → size → position → size → 读回，偏差 > 2pt 再试一次；
    /// 不能改尺寸的窗口只移动位置；应用限制了尺寸时按实际尺寸重新摆放。
    private func setFrame(_ target: CGRect, on w: WindowTarget, visible: CGRect) -> FrameOutcome {
        let el = w.element
        let appEl = AX.app(w.pid)
        let enhanced = appEl.bool("AXEnhancedUserInterface") == true
        if enhanced { appEl.set("AXEnhancedUserInterface", axFalse) }
        defer { if enhanced { appEl.set("AXEnhancedUserInterface", axTrue) } }

        var settable: DarwinBoolean = false
        let sizeSettable = AXUIElementIsAttributeSettable(el, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue

        var desired = target
        if !sizeSettable, let size = el.size { desired = Self.placement(size: size, in: target, visible: visible) }

        var actual: CGRect?
        var positionAccepted = false
        for attempt in 0..<2 {
            if sizeSettable { el.setSize(desired.size) }
            if el.setPosition(desired.origin) { positionAccepted = true }
            if sizeSettable { el.setSize(desired.size) }
            actual = el.frame
            guard let a = actual else { break }
            if Self.isClose(a, desired) { break }
            if attempt == 0 {
                if sizeSettable && (abs(a.width - desired.width) > 2 || abs(a.height - desired.height) > 2) {
                    // 应用限制了最小/最大尺寸：按它接受的尺寸在目标区域内重新摆放
                    desired = Self.placement(size: a.size, in: target, visible: visible)
                }
                Thread.sleep(forTimeInterval: 0.03)
            }
        }

        var note = ""
        if !sizeSettable {
            note = "（该窗口不能调整大小，只移动了位置）"
        } else if let a = actual, abs(a.width - target.width) > 16 || abs(a.height - target.height) > 16 {
            // 终端等按字符网格取整的应用会差几个点，不算「限制」
            note = "（应用限制了窗口尺寸）"
        }
        let moved: Bool
        if let a = actual {
            moved = positionAccepted || Self.isClose(a, desired, tolerance: 4)
        } else {
            moved = positionAccepted
        }
        Log.info("[窗口] \(w.appName) 目标 \(desired) 实际 \(actual.map { "\($0)" } ?? "未知")")
        return FrameOutcome(actual: actual, moved: moved, note: note)
    }

    /// 把窗口提到前面并激活应用
    private func bringToFront(_ w: WindowTarget) {
        let el = w.element
        AX.app(w.pid).set(kAXFrontmostAttribute, axTrue)
        el.set(kAXMainAttribute, axTrue)
        el.perform(kAXRaiseAction)
        if let app = w.app, !app.isActive { app.activate(options: []) }
    }

    // MARK: - 其他窗口动作

    /// 进入 / 退出 / 切换全屏。已经是要的状态就不动（「全屏」不会把全屏的窗口切回去）
    private func setFullScreen(_ w: WindowTarget, _ action: WindowAction) -> ExecResult {
        let name = w.appName
        let el = w.element
        let fs = el.bool("AXFullScreen")
        let want = action == .enterFullScreen ? true : action == .exitFullScreen ? false : !(fs ?? w.isFullScreen)
        if let fs, fs == want { return .ok(want ? "「\(name)」已经是全屏了" : "「\(name)」没有在全屏") }
        if fs != nil {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(el, "AXFullScreen" as CFString, &settable) == .success, settable.boolValue,
               el.set("AXFullScreen", want ? axTrue : axFalse) {
                return .ok(want ? "已让「\(name)」进入全屏" : "已让「\(name)」退出全屏")
            }
        }
        // 全屏按钮只能切换：读不到现在的状态时照样按（长按的是全屏标题栏就知道是全屏）
        if let button = el.element(kAXFullScreenButtonAttribute), button.perform(kAXPressAction) {
            return .ok(want ? "已让「\(name)」进入全屏" : "已让「\(name)」退出全屏")
        }
        return .fail("「\(name)」的这个窗口不支持全屏")
    }

    private func minimize(_ w: WindowTarget) -> ExecResult {
        let name = w.appName
        let el = w.element
        if el.bool(kAXMinimizedAttribute) == true { return .ok("「\(name)」已经最小化了") }
        if el.set(kAXMinimizedAttribute, axTrue) { return .ok("已将「\(name)」最小化") }
        if let button = el.element(kAXMinimizeButtonAttribute), button.perform(kAXPressAction) { return .ok("已将「\(name)」最小化") }
        return .fail("「\(name)」的这个窗口不能最小化")
    }

    private func close(_ w: WindowTarget) -> ExecResult {
        let name = w.appName
        guard let button = w.element.element(kAXCloseButtonAttribute) else { return .fail("「\(name)」的这个窗口没有关闭按钮") }
        guard button.perform(kAXPressAction) else { return .fail("关闭「\(name)」的窗口失败（应用可能没有响应）") }
        let key = restoreKey(for: w)
        withStore { $0.remove(key) }
        return .ok("已关闭「\(name)」的窗口")
    }

    /// 新建窗口/新建标签页/关闭标签页/刷新：把目标窗口切到前台后发送 ⌘N / ⌘T / ⌘W / ⌘R
    private func sendAppShortcut(_ action: WindowAction, to w: WindowTarget) -> ExecResult {
        let name = w.appName
        let keyCode: CGKeyCode
        switch action {
        case .newWindow: keyCode = SystemActions.Key.n
        case .newTab: keyCode = SystemActions.Key.t
        case .closeTab: keyCode = SystemActions.Key.w
        case .reload: keyCode = SystemActions.Key.r
        default: return .fail("不支持的快捷键动作")
        }
        guard let app = w.app, !app.isTerminated else { return .fail("「\(name)」已经退出了") }
        if app.isHidden { app.unhide() }
        bringToFront(w)

        // 等到目标应用（以及目标窗口）真正成为焦点再发按键，避免 ⌘W 之类发到别的应用
        let wantWindowID = w.windowID ?? w.element.windowID
        var appFocused = false, windowFocused = wantWindowID == nil
        let deadline = Date().addingTimeInterval(1.2)
        while Date() < deadline {
            let focusedPID = AX.systemWide.element(kAXFocusedApplicationAttribute)?.pid
            appFocused = focusedPID == w.pid || NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
            if appFocused, let want = wantWindowID {
                windowFocused = AX.app(w.pid).element(kAXFocusedWindowAttribute)?.windowID == want
            }
            if appFocused && windowFocused { break }
            if appFocused { raiseWindow(w) }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard appFocused else { return .fail("没能把「\(name)」切到前台，已取消\(action.title)") }
        if action == .closeTab && !windowFocused { return .fail("没能聚焦到「\(name)」的目标窗口，为安全起见已取消关闭标签页") }
        Thread.sleep(forTimeInterval: 0.08)

        let r = SystemActions.sendChordResult(keyCode: keyCode, flags: .maskCommand)
        guard r == .sent else { return .fail(r.message) }
        switch action {
        case .newWindow: return .ok("已在「\(name)」新建窗口")
        case .newTab: return .ok("已在「\(name)」新建标签页")
        case .closeTab: return .ok("已关闭「\(name)」的当前标签页")
        default: return .ok("已刷新「\(name)」")
        }
    }

    private func raiseWindow(_ w: WindowTarget) {
        w.element.set(kAXMainAttribute, axTrue)
        w.element.perform(kAXRaiseAction)
    }
}
