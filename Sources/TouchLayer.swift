// TouchLayer.swift — 触控层：接住随航（Sidecar）直接触摸，同时对鼠标与普通触摸保持透明
//
// 实测结论（macOS 27 + iPad 随航，见 Tests/TouchLab）：
//  · 随航触摸只投递给「被命中窗口」里视图上的手势识别器；全局事件监听完全看不到。
//    → 必须用自己的窗口盖在桌面和标题栏上才能接住触摸。
//  · ignoresMouseEvents = true 或 alpha = 0 的窗口收不到触摸；alpha ≥ 0.01 可以。
//    → 触控层用几乎透明的填充，并且平时「接收鼠标」。
//  · 触摸不会移动鼠标指针；真鼠标/触控板会产生全局事件。
//    → 一旦检测到真指针活动，所有触控层立即切到穿透（ignoresMouseEvents=true + CATransaction.flush()，0ms 生效），
//      指针静止约 1.5s 后恢复接收触摸。
//  · 在全局 tap 回调里切穿透来不及影响当前事件（目标窗口已决定）。
//    → 偶发的「指针静止状态下直接点击」会落在触控层上，由触控层转发：切穿透后重发同一事件。
//  · NSWindow.order(.above, relativeTo:) 可以把面板插到其他应用窗口正上方。
//    → 标题栏触控条紧贴目标窗口之上，被其他窗口遮住的部分自然也被遮住。
import Cocoa

// MARK: - 触控时隐藏鼠标指针（像 iPad：用手指时没有指针，碰到鼠标/触控板立即出现）

@_silgen_name("CGSMainConnectionID") func TapKite_CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetConnectionProperty") private func TapKite_CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
// 窗口的事件形状（只在这块区域里接收鼠标 / 触摸）：全屏层在惯性滚动时于指针处开一个小洞，滚动事件从洞里落到下面的应用
@_silgen_name("CGSNewRegionWithRect") private func TapKite_CGSNewRegionWithRect(_ rect: UnsafePointer<CGRect>, _ out: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("CGSDiffRegion") private func TapKite_CGSDiffRegion(_ a: OpaquePointer, _ b: OpaquePointer, _ out: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("CGSSetWindowEventShape") private func TapKite_CGSSetWindowEventShape(_ cid: Int32, _ wid: Int32, _ region: OpaquePointer) -> Int32
@_silgen_name("CGSRegionRelease") private func TapKite_CGSRegionRelease(_ region: OpaquePointer) -> Int32

/// 设置窗口接收事件的区域（窗口坐标，左上角原点）：整个窗口去掉 hole；hole 为 nil 恢复整个窗口
@discardableResult
func setWindowEventShape(_ window: NSWindow, hole: CGRect?) -> Bool {
    let size = window.frame.size
    var full = CGRect(origin: .zero, size: size)
    var fullRegion: OpaquePointer?
    guard TapKite_CGSNewRegionWithRect(&full, &fullRegion) == 0, let fr = fullRegion else { return false }
    defer { _ = TapKite_CGSRegionRelease(fr) }
    var shape = fr
    var diffRegion: OpaquePointer?
    if var h = hole {
        var holeRegion: OpaquePointer?
        guard TapKite_CGSNewRegionWithRect(&h, &holeRegion) == 0, let hr = holeRegion else { return false }
        defer { _ = TapKite_CGSRegionRelease(hr) }
        guard TapKite_CGSDiffRegion(fr, hr, &diffRegion) == 0, let d = diffRegion else { return false }
        shape = d
    }
    defer { if let d = diffRegion { _ = TapKite_CGSRegionRelease(d) } }
    let cid = TapKite_CGSMainConnectionID()
    return TapKite_CGSSetWindowEventShape(cid, Int32(window.windowNumber), shape) == 0
}

enum CursorHider {
    private static var hidden = false
    private static var allowed = false

    /// 做过可能让指针重新露出来的操作（模拟拖放、点击、滚动）：系统 / 前台应用会把指针显示出来，
    /// 本工具却还以为它藏着。实测拖放文件后指针一直露着，直到切换桌面空间时重新确认隐藏才消失。
    /// 这种状态读不出来（CGCursorIsVisible 只反映本应用自己的隐藏计数），只能在这些操作之后主动重新确认
    private static var mayBeRevealed = false
    static func markMayBeRevealed() { mayBeRevealed = true }

    static func hide() {
        guard Settings.shared.hideCursorOnTouch else { return }
        if hidden {
            if mayBeRevealed { mayBeRevealed = false; reassert() }
            return
        }
        mayBeRevealed = false
        if !allowed {
            // 默认只有前台应用能隐藏指针；允许本应用在后台隐藏
            let cid = TapKite_CGSMainConnectionID()
            _ = TapKite_CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            allowed = true
        }
        CGDisplayHideCursor(CGMainDisplayID())
        hidden = true
    }

    static var isHidden: Bool { hidden }

    static func show(reason: String = "") {
        guard hidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        hidden = false
        if !reason.isEmpty { Log.info("显示指针：\(reason)") }
    }

    /// 前台应用切换等情况下系统可能重置指针状态：在触控模式中重新确认隐藏
    static func reassert() {
        guard hidden else { return }
        let cid = TapKite_CGSMainConnectionID()
        _ = TapKite_CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        CGDisplayShowCursor(CGMainDisplayID())
        CGDisplayHideCursor(CGMainDisplayID())
    }
}

// MARK: - 合成事件

enum EventSynth {
    /// 本应用合成事件的标记（写入 eventSourceUserData），全局监听据此忽略
    static let marker: Int64 = 0x5450_4B54   // TPKT

    static func isSynthetic(_ e: CGEvent) -> Bool { e.getIntegerValueField(.eventSourceUserData) == marker }

    static func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton = .left, clickState: Int64 = 1) {
        let src = CGEventSource(stateID: .privateState)
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clickState)
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        if let sink = testSink { sink(e); return }
        e.post(tap: .cghidEventTap)
    }

    /// 触控板式连续滚动（像素单位）。phase: 1 开始 2 变化 4 结束；momentum: 1 开始 2 继续 3 结束
    static func scroll(dx: Int32, dy: Int32, at p: CGPoint, phase: Int64, momentum: Int64 = 0) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.location = p
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    /// 触控板式捏合（gesture 事件，HID 类型 8 = 缩放）。phase: 1 开始 2 变化 4 结束
    static func magnify(_ delta: Double, at p: CGPoint, phase: Int64) {
        guard let e = CGEvent(source: nil), let t = CGEventType(rawValue: 29) else { return }
        e.type = t
        e.location = p
        e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)       // kCGEventGestureHIDType = Zoom
        e.setDoubleValueField(CGEventField(rawValue: 113)!, value: delta)    // 缩放增量
        e.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)   // 手势阶段
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    static func repost(_ e: CGEvent) {
        guard let c = e.copy() else { return }
        c.setIntegerValueField(.eventSourceUserData, value: marker)
        if let sink = testSink { sink(c); return }
        c.post(tap: .cghidEventTap)
    }

    /// 测试用（Tests/PointerPressTests）：设上后点按类的合成事件（post / repost）交给它，不真的发出去
    static var testSink: ((CGEvent) -> Void)?
}

// MARK: - 窗口信息（标题栏触控条的目标）

struct HeaderWindowInfo {
    let windowID: CGWindowID
    let pid: pid_t
    let ownerName: String
    let bundleID: String?
    var bounds: CGRect          // CG 坐标
    var headerHeight: CGFloat
    var element: AXUIElement?
    /// 这是全屏窗口的标题栏（鼠标移到屏幕顶上时系统另开一个窗口画出来）：指令和光环对着这个全屏窗口，element 也是它的
    var fullScreenWindow: (id: CGWindowID, frame: CGRect)? = nil
    /// 全屏窗口本身（不是它的标题栏）：不放触控条，只留在命中列表里，全屏层据此认出手指下的是它
    var isFullScreenContent = false

    var headerRect: CGRect { CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: min(headerHeight, bounds.height)) }

    var target: WindowTarget? {
        guard let el = element else { return nil }
        return WindowTarget(element: el, pid: pid, windowID: fullScreenWindow?.id ?? windowID, frame: fullScreenWindow?.frame ?? bounds,
                            appName: ownerName, bundleID: bundleID, isFullScreen: fullScreenWindow != nil)
    }

    /// 像全屏窗口：和屏幕 s 一样宽、一直到屏幕底。顶上可能让出菜单栏和标题栏（带刘海的屏幕、「全屏时始终显示菜单栏」）
    static func isFullScreenWindow(_ b: CGRect, on s: CGRect) -> Bool {
        abs(b.minX - s.minX) < 2 && abs(b.width - s.width) < 2 && abs(b.maxY - s.maxY) < 2
            && b.minY >= s.minY - 2 && b.minY <= s.minY + 120
    }

    /// 全屏窗口 full 的标题栏：系统另开的窗口，和它一样宽、在屏幕 s 顶上、不高，下沿碰到全屏窗口
    static func isFullScreenTitleBar(_ b: CGRect, of full: CGRect, on s: CGRect) -> Bool {
        abs(b.minX - full.minX) < 2 && abs(b.width - full.width) < 2
            && b.minY >= s.minY - 2 && b.minY <= s.minY + 60 && b.height < s.height / 3 && b.maxY >= full.minY - 2
    }
}

// MARK: - 触控面板

final class TouchSurface: NSPanel {
    enum Kind {
        case desktop(screenID: CGDirectDisplayID)
        case header(windowID: CGWindowID)
        case overlay(screenID: CGDirectDisplayID)   // 全屏手势层（实验）
    }
    let kind: Kind
    weak var layer_: TouchLayer?
    private(set) var surfaceView: SurfaceView!

    init(kind: Kind, frameCG: CGRect, layer: TouchLayer) {
        self.kind = kind
        self.layer_ = layer
        super.init(contentRect: ScreenGeometry.toNS(frameCG), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        // alpha 必须 ≥ 0.01 才能接住触摸（实测 0 不行）；0.012 肉眼不可见
        backgroundColor = NSColor(white: 0.5, alpha: 0.012)
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = false
        switch kind {
        case .desktop:
            level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        case .header:
            level = .normal
            collectionBehavior = [.transient, .ignoresCycle]
        case .overlay:
            // 普通窗口(0)之上、浮动面板(3)之下：应用的浮动窗、我们的麦克风按钮/HUD、菜单、程序坞都在它上面
            level = NSWindow.Level(rawValue: 2)
            collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        }
        let v = SurfaceView(frame: NSRect(origin: .zero, size: frameCG.size))
        v.surface = self
        v.autoresizingMask = [.width, .height]
        contentView = v
        surfaceView = v
        let r = TouchRecognizer(surface: self)
        v.addGestureRecognizer(r)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isDesktop: Bool { if case .desktop = kind { return true }; return false }
    var headerWindowID: CGWindowID? { if case .header(let id) = kind { return id }; return nil }
    var isOverlay: Bool { if case .overlay = kind { return true }; return false }

    func setFrameCG(_ r: CGRect) {
        let ns = ScreenGeometry.toNS(r)
        if frame != ns { setFrame(ns, display: false) }
    }

    /// 不让系统把面板挤到菜单栏下面：全屏窗口的标题栏贴着屏幕顶，触控条要和它重合。
    /// 否则会往下错开菜单栏的高度（随航屏上 30pt），盖住全屏窗口内容区的前几行，在那里长按成了标题栏指令
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// 触控面板内容视图：真鼠标事件一律转发给下层窗口
final class SurfaceView: NSView {
    weak var surface: TouchSurface?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }

    private func forward(_ e: NSEvent) { surface?.layer_?.forwardRealMouseEvent(e) }
    override func mouseDown(with e: NSEvent) { forward(e) }
    override func mouseDragged(with e: NSEvent) { forward(e) }
    override func mouseUp(with e: NSEvent) { forward(e) }
    override func rightMouseDown(with e: NSEvent) { forward(e) }
    override func rightMouseDragged(with e: NSEvent) { forward(e) }
    override func rightMouseUp(with e: NSEvent) { forward(e) }
    override func otherMouseDown(with e: NSEvent) { forward(e) }
    override func otherMouseDragged(with e: NSEvent) { forward(e) }
    override func otherMouseUp(with e: NSEvent) { forward(e) }
    override func scrollWheel(with e: NSEvent) { forward(e) }
}

// MARK: - 跨窗口的手指（触控层 + 本工具浮窗）

/// 随航把每根手指交给它下面的那个窗口。三指滑动有手指落在本工具的浮窗（回答卡片、麦克风按钮）上时，
/// 全屏层只看到一部分手指（两指当成滚动）、浮窗也只看到一部分，谁都认不出三指。
/// 浮窗根视图上的 FloatingTouchReporter 把手指报到这里（实测：随航的触摸交给手指下视图的整条父视图链上的识别器，
/// 根视图收得到；本进程的事件监听、窗口的 sendEvent 都看不到），并入触控层正在进行的那组触摸一起识别；
/// 三根以上全在浮窗上时由这里自己识别滑动
final class TouchHub {
    static let shared = TouchHub()
    /// 触控层这组触摸开始后多久以内落到浮窗上的手指算同一组
    static let lateJoin: TimeInterval = 0.5
    /// 先按在浮窗上、基本没动的手指：触控层随后这么久以内开始的一组触摸把它算进去（实测用户会先按住一根再落另外两根，相隔约 0.5s）
    static let earlyRest: TimeInterval = 1.0

    private struct Finger { var start: CGPoint; var current: CGPoint; let at: TimeInterval; weak var window: NSWindow? }
    /// 触控层上正在进行的那组触摸
    private weak var active: TouchRecognizer?
    /// 浮窗上按着、没有并入触控层的手指
    private var floating: [NSObject: Finger] = [:]
    /// 已并入的手指 → 所在的识别器
    private var routes: [NSObject: TouchRecognizer] = [:]
    /// 只在浮窗上的多指手势
    private var floatingMulti = false
    private var floatingSwipeFired = false

    func began(_ id: NSObject, at p: CGPoint, in w: NSWindow?) {
        guard TouchLayer.shared.running else { return }
        guard floating[id] == nil, routes[id] == nil else { return }
        let name = w.map { String(describing: type(of: $0)) } ?? "?"
        if let r = active {
            if r.absorbForeign(id, start: p, current: p) {
                routes[id] = r
                if let w { Self.cancelGestures(in: w) }
                return
            }
            Log.info("浮窗手指↓ \(name) (\(Int(p.x)),\(Int(p.y)))：触控层这组触摸不收（\(r.absorbRefusal)）")
        } else {
            Log.info("浮窗手指↓ \(name) (\(Int(p.x)),\(Int(p.y)))：触控层此刻没有触摸，先记下")
        }
        floating[id] = Finger(start: p, current: p, at: ProcessInfo.processInfo.systemUptime, window: w)
        if floating.count >= 3, !floatingMulti {
            floatingMulti = true
            floating.values.compactMap { $0.window }.forEach { Self.cancelGestures(in: $0) }
            Log.info("浮窗上 \(floating.count) 指 → 按多指手势识别")
        }
    }

    func moved(_ id: NSObject, to p: CGPoint) {
        if let r = routes[id] { r.foreignMoved(id, to: p); return }
        guard floating[id] != nil else { return }
        floating[id]?.current = p
        if floatingMulti { detectFloatingSwipe() }
    }

    func ended(_ id: NSObject) {
        if let r = routes.removeValue(forKey: id) { r.foreignEnded(id); return }
        guard floating[id] != nil else { return }
        if floatingMulti { detectFloatingSwipe() }
        floating[id] = nil
        guard floating.isEmpty else { return }
        if floatingSwipeFired { TouchLayer.shared.firePendingSwipeIfIdle() }
        floatingMulti = false
        floatingSwipeFired = false
    }

    /// 与 TouchRecognizer.detectSwipe 同样的判定：平均位移超过 70pt、方向明确
    private func detectFloatingSwipe() {
        guard !floatingSwipeFired, floating.count >= 3 else { return }
        let all = Array(floating.values)
        var dx: CGFloat = 0, dy: CGFloat = 0
        for f in all { dx += f.current.x - f.start.x; dy += f.current.y - f.start.y }
        dx /= CGFloat(all.count); dy /= CGFloat(all.count)
        let major = max(abs(dx), abs(dy)), minor = min(abs(dx), abs(dy))
        guard major > 70, minor < major * 0.65 else { return }
        floatingSwipeFired = true
        let dir: SwipeDirection = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        Log.info("浮窗上 \(all.count) 指\(dir.rawValue)滑")
        TouchLayer.shared.swipeDetected(dir, fingers: all.count)   // 等手指全部抬起再执行
    }

    /// 触控层开始一组新的触摸：先按在浮窗上、基本没动的手指一并算进来
    func sequenceBegan(_ r: TouchRecognizer) {
        active = r
        let now = ProcessInfo.processInfo.systemUptime
        for (id, f) in floating where now - f.at < Self.earlyRest && hypot(f.current.x - f.start.x, f.current.y - f.start.y) < 20 {
            guard r.absorbForeign(id, start: f.start, current: f.current) else { continue }
            floating[id] = nil
            routes[id] = r
            if let w = f.window { Self.cancelGestures(in: w) }
        }
    }

    func sequenceEnded(_ r: TouchRecognizer) {
        if active === r { active = nil }
        routes = routes.filter { $0.value !== r }
    }

    func reset() {
        active = nil
        routes.removeAll()
        floating.removeAll()
        floatingMulti = false
        floatingSwipeFired = false
    }

    /// 浮窗上的手指成了多指手势的一部分：复位浮窗里的识别器，正在进行的拖卡片 / 点按钮就此作废
    static func cancelGestures(in w: NSWindow) {
        guard let root = w.contentView else { return }
        var stack = [root]
        while let v = stack.popLast() {
            for g in v.gestureRecognizers where g.isEnabled && !(g is FloatingTouchReporter) { g.isEnabled = false; g.isEnabled = true }
            stack.append(contentsOf: v.subviews)
        }
    }
}

/// 装在浮窗的根视图上：把手指报给 TouchHub，自己不识别任何手势，也不妨碍浮窗原有的识别器
final class FloatingTouchReporter: NSGestureRecognizer, NSGestureRecognizerDelegate {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [.direct]
        delegate = self
        delaysPrimaryMouseButtonEvents = false
        delaysSecondaryMouseButtonEvents = false
        delaysOtherMouseButtonEvents = false
        delaysKeyEvents = false
        delaysMagnificationEvents = false
        delaysRotationEvents = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool { true }

    private func screenPoint(_ t: NSTouch) -> CGPoint {
        guard let w = view?.window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: t.location(in: nil)))
    }

    override func touchesBegan(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .began, in: v) { TouchHub.shared.began(t.identity as! NSObject, at: screenPoint(t), in: v.window) }
    }

    override func touchesMoved(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .moved, in: v) { TouchHub.shared.moved(t.identity as! NSObject, to: screenPoint(t)) }
    }

    override func touchesEnded(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .ended, in: v) { TouchHub.shared.ended(t.identity as! NSObject) }
        if event.touches(matching: .touching, in: v).isEmpty { state = .failed }
    }

    override func touchesCancelled(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .cancelled, in: v) { TouchHub.shared.ended(t.identity as! NSObject) }
        state = .failed
    }

    // 鼠标事件一概不管（不能让这个识别器挡住浮窗的鼠标点击）
    override func mouseDown(with event: NSEvent) { state = .failed }
    override func rightMouseDown(with event: NSEvent) { state = .failed }
}

// MARK: - 手势识别器

enum SwipeDirection: String { case up = "上", down = "下", left = "左", right = "右" }

final class TouchRecognizer: NSGestureRecognizer {
    weak var surface: TouchSurface?

    private struct Track { var start: CGPoint; var current: CGPoint }
    private var tracks: [NSObject: Track] = [:]
    /// 落在本工具浮窗上、并入这组触摸的手指（见 TouchHub）
    private var foreign: [NSObject: Track] = [:]
    /// 这组触摸此刻按着的手指（含浮窗上的）
    private var fingerCount: Int { tracks.count + foreign.count }
    private var primary: NSObject?
    private enum Mode { case idle, pending, longPress, pan, multi }
    private var mode: Mode = .idle {
        // 一指按着等长按的那一段过去了（成了长按 / 拖动 / 多指 / 抬起）：提前准备的那些不用再为它留着
        didSet { if oldValue == .pending, mode != .pending { layer?.touchIntentOver() } }
    }
    private var lpWork: DispatchWorkItem?
    private var swipeFired = false
    private var maxFingers = 0
    private var firstTouchTime: TimeInterval = 0
    private enum TwoFinger { case undecided, scroll, pinch }
    private var twoMode: TwoFinger = .undecided
    private var zoomRatio: CGFloat = 1
    private var pinchStarted = false
    private var twoHoldWork: DispatchWorkItem?
    /// 双指轻点（= 右键）的候选：两指的中点。手指移动、变成滚动 / 缩放 / 双指长按、来了第三根时作废
    private var twoTapAt: CGPoint?

    init(surface: TouchSurface) {
        self.surface = surface
        super.init(target: nil, action: nil)
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { fatalError() }

    private var layer: TouchLayer? { surface?.layer_ }
    private var surfaceName: String {
        guard let s = surface else { return "?" }
        if s.isDesktop { return "[桌面]" }
        if s.isOverlay { return "[全屏]" }
        return "[标题栏#\(s.headerWindowID ?? 0)]"
    }

    private func screenPoint(_ t: NSTouch) -> CGPoint {
        guard let w = view?.window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: t.location(in: nil)))
    }

    private func touchSet(_ e: NSEvent, _ phase: NSTouch.Phase) -> Set<NSTouch> {
        guard let v = view else { return [] }
        return e.touches(matching: phase, in: v)
    }

    private var tolerance: CGFloat { CGFloat(Settings.shared.moveTolerance) }

    private func primaryTrack() -> Track? { primary.flatMap { tracks[$0] } }

    override func touchesBegan(with event: NSEvent) {
        let began = touchSet(event, .began)
        for t in began {
            let p = screenPoint(t)
            tracks[t.identity as! NSObject] = Track(start: p, current: p)
        }
        maxFingers = max(maxFingers, fingerCount)
        if let first = began.first { layer?.touchDown(at: screenPoint(first)) }
        layer?.touchSequenceBegan()
        layer?.touchHeartbeat()
        Log.info("触摸↓ \(surfaceName) \(tracks.count) 指")

        let starting = mode == .idle
        if mode == .idle, tracks.count == 1, let t = began.first {
            firstTouchTime = ProcessInfo.processInfo.systemUptime
            mode = .pending
            primary = (t.identity as! NSObject)
            swipeFired = false
            let w = DispatchWorkItem { [weak self] in self?.longPressTimerFired() }
            lpWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration, execute: w)
            // 停了一小会儿还按着没动：多半要成为长按，让上层先准备着
            DispatchQueue.main.asyncAfter(deadline: .now() + TouchLayer.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
                guard let self, self.mode == .pending, w === self.lpWork, !w.isCancelled, self.tracks.count == 1, let p = self.primaryTrack(),
                      hypot(p.current.x - p.start.x, p.current.y - p.start.y) <= self.tolerance else { return }
                self.layer?.touchPressIntent(at: p.start, surface: self.surface, ai: false)
            }
        } else if fingerCount >= 2 {
            moreFingers()
        }
        // 新的一组触摸：刚落在浮窗上的手指一并算进来（会再走 moreFingers）
        if starting { TouchHub.shared.sequenceBegan(self) }
    }

    /// 手指增加到两根及以上（本视图上的，或并入的浮窗手指）
    private func moreFingers() {
        lpWork?.cancel()
        switch mode {
        case .pending, .idle:
            if mode == .idle { firstTouchTime = ProcessInfo.processInfo.systemUptime }
            mode = .multi
            if fingerCount == 2, foreign.isEmpty {
                scheduleTwoFingerHold()
                let t = Array(tracks.values)
                if t.count == 2 { twoTapAt = CGPoint(x: (t[0].start.x + t[1].start.x) / 2, y: (t[0].start.y + t[1].start.y) / 2) }
            }
        case .multi where maxFingers >= 3:   // 第三根手指到了：不再是二指滚动 / 捏合 / 双指长按
            twoHoldWork?.cancel()
            twoTapAt = nil
            layer?.overlayScrollEnd()
            if pinchStarted { pinchStarted = false; layer?.pinchEnded() }
        case .pan:
            if let p = primaryTrack() { layer?.panEnded(at: p.current, surface: surface) }
            mode = .multi
        case .longPress, .multi: break   // 语音进行中多出的手指忽略
        }
    }

    // MARK: 并入浮窗上的手指（TouchHub）

    /// 浮窗上落下的手指并入这组触摸。语音进行中（长按）不并入：那时按浮窗上的按钮是正常操作
    /// absorbForeign 拒收的原因（写日志用）
    var absorbRefusal: String {
        if mode == .idle { return "已结束" }
        if mode == .longPress { return "长按 / 语音进行中" }
        return String(format: "这组触摸已开始 %.2fs", ProcessInfo.processInfo.systemUptime - firstTouchTime)
    }

    func absorbForeign(_ id: NSObject, start: CGPoint, current: CGPoint) -> Bool {
        guard mode != .idle, mode != .longPress,
              ProcessInfo.processInfo.systemUptime - firstTouchTime < TouchHub.lateJoin else { return false }
        foreign[id] = Track(start: start, current: current)
        maxFingers = max(maxFingers, fingerCount)
        Log.info("触摸↓ \(surfaceName) 并入浮窗上的 1 指（共 \(fingerCount) 指）")
        moreFingers()
        return true
    }

    func foreignMoved(_ id: NSObject, to p: CGPoint) {
        guard foreign[id] != nil else { return }
        foreign[id]?.current = p
        layer?.touchHeartbeat()
        if mode == .multi { detectSwipe() }
    }

    func foreignEnded(_ id: NSObject) {
        guard foreign[id] != nil else { return }
        if mode == .multi { detectSwipe() }
        foreign[id] = nil
    }

    private func longPressTimerFired() {
        guard mode == .pending, tracks.count == 1, let p = primaryTrack() else { return }
        if hypot(p.current.x - p.start.x, p.current.y - p.start.y) <= tolerance {
            mode = .longPress
            if state == .possible { state = .began }
            layer?.longPressBegan(at: p.start, surface: surface)
        }
    }

    override func touchesMoved(with event: NSEvent) {
        layer?.touchHeartbeat()
        for t in touchSet(event, .moved) {
            let id = t.identity as! NSObject
            if var tr = tracks[id] { tr.current = screenPoint(t); tracks[id] = tr }
        }
        if twoTapAt != nil, tracks.values.contains(where: { hypot($0.current.x - $0.start.x, $0.current.y - $0.start.y) > tolerance }) {
            twoTapAt = nil
        }
        switch mode {
        case .pending:
            if let p = primaryTrack(), hypot(p.current.x - p.start.x, p.current.y - p.start.y) > tolerance {
                lpWork?.cancel()
                // 三指滑动时第一根手指往往先动：落指后 80ms 内不判定为一指平移
                if ProcessInfo.processInfo.systemUptime - firstTouchTime < 0.05 { break }
                mode = .pan
                layer?.panBegan(at: p.start, surface: surface)
                layer?.panMoved(to: p.current, surface: surface)
            }
        case .pan:
            if let p = primaryTrack() { layer?.panMoved(to: p.current, surface: surface) }
        case .longPress:
            if let p = primaryTrack() {
                if state == .began || state == .changed { state = .changed }
                layer?.longPressMoved(to: p.current, from: p.start, surface: surface)
            }
        case .multi:
            if surface?.isOverlay == true, maxFingers == 2, tracks.count == 2, foreign.isEmpty {
                handleTwoFingers()
            } else {
                detectSwipe()
            }
        case .idle:
            break
        }
    }

    /// 双指按住不动到长按时长 → AI 手势
    private func scheduleTwoFingerHold() {
        twoHoldWork?.cancel()
        guard Settings.shared.aiGestureTwoFinger else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .multi, self.maxFingers == 2, self.tracks.count == 2, self.foreign.isEmpty, self.twoMode == .undecided else { return }
            let still = self.tracks.values.allSatisfy { hypot($0.current.x - $0.start.x, $0.current.y - $0.start.y) <= self.tolerance * 1.5 }
            guard still else { return }
            let t = Array(self.tracks.values)
            let c = CGPoint(x: (t[0].start.x + t[1].start.x) / 2, y: (t[0].start.y + t[1].start.y) / 2)
            self.mode = .longPress
            self.twoTapAt = nil
            self.primary = self.tracks.keys.first
            if self.state == .possible { self.state = .began }
            self.layer?.longPressBegan(at: c, surface: self.surface, ai: true)
        }
        twoHoldWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration, execute: w)
        // 两指停了一小会儿没动：多半是 AI 手势，让上层先准备着
        DispatchQueue.main.asyncAfter(deadline: .now() + TouchLayer.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
            guard let self, w === self.twoHoldWork, !w.isCancelled, self.mode == .multi, self.maxFingers == 2, self.tracks.count == 2,
                  self.foreign.isEmpty, self.twoMode == .undecided,
                  self.tracks.values.allSatisfy({ hypot($0.current.x - $0.start.x, $0.current.y - $0.start.y) <= self.tolerance * 1.5 }) else { return }
            let t = Array(self.tracks.values)
            self.layer?.touchPressIntent(at: CGPoint(x: (t[0].start.x + t[1].start.x) / 2, y: (t[0].start.y + t[1].start.y) / 2),
                                         surface: self.surface, ai: true)
        }
    }

    /// 二指：先判定是滚动还是捏合（落指 100ms 内不判定，给第三根手指留时间）
    private func handleTwoFingers() {
        let t = Array(tracks.values)
        guard t.count == 2 else { return }
        let c = CGPoint(x: (t[0].current.x + t[1].current.x) / 2, y: (t[0].current.y + t[1].current.y) / 2)
        let c0 = CGPoint(x: (t[0].start.x + t[1].start.x) / 2, y: (t[0].start.y + t[1].start.y) / 2)
        let d = hypot(t[0].current.x - t[1].current.x, t[0].current.y - t[1].current.y)
        let d0 = max(hypot(t[0].start.x - t[1].start.x, t[0].start.y - t[1].start.y), 1)
        if twoMode == .undecided {
            guard ProcessInfo.processInfo.systemUptime - firstTouchTime >= 0.1 else { return }
            let moved = hypot(c.x - c0.x, c.y - c0.y)
            if abs(d / d0 - 1) > 0.12 && moved < 40 { twoMode = .pinch; zoomRatio = 1; twoHoldWork?.cancel() }
            else if moved > tolerance { twoMode = .scroll; twoHoldWork?.cancel() }
            else { return }
        }
        switch twoMode {
        case .scroll:
            layer?.overlayScroll(centroid: c)
        case .pinch:
            let r = d / d0
            if zoomRatio == 1 && !pinchStarted { pinchStarted = true; layer?.pinchBegan(at: c) }
            layer?.pinchChanged(by: Double(r - zoomRatio), at: c)
            zoomRatio = r
        case .undecided: break
        }
    }

    private func detectSwipe() {
        guard !swipeFired, fingerCount >= 3 else { return }
        // 并入的浮窗手指一起算：三指里有一根落在回答卡片 / 麦克风按钮上也能认出来
        let all = Array(tracks.values) + Array(foreign.values)
        var dx: CGFloat = 0, dy: CGFloat = 0
        for t in all { dx += t.current.x - t.start.x; dy += t.current.y - t.start.y }
        dx /= CGFloat(all.count); dy /= CGFloat(all.count)
        let major = max(abs(dx), abs(dy)), minor = min(abs(dx), abs(dy))
        guard major > 70, minor < major * 0.65 else { return }
        swipeFired = true
        let dir: SwipeDirection = abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
        // 不立即执行：调度中心/切换桌面会抢走仍按在屏幕上的触摸，导致识别器卡死。等全部抬手再执行
        layer?.swipeDetected(dir, fingers: all.count)
    }

    override func touchesEnded(with event: NSEvent) {
        let ended = touchSet(event, .ended)
        var lastPrimary: Track?
        for t in ended {
            let id = t.identity as! NSObject
            if id == primary { lastPrimary = tracks[id] }
            tracks[id] = nil
        }
        if mode == .multi { detectSwipe() }
        guard tracks.isEmpty else { return }
        lpWork?.cancel()
        let p = lastPrimary ?? Track(start: .zero, current: .zero)
        Log.info("触摸↑ \(surfaceName) 模式=\(mode) 最多 \(maxFingers) 指")
        let flicked = hypot(p.current.x - p.start.x, p.current.y - p.start.y) > tolerance
        switch mode {
        case .pending where flicked:
            layer?.panBegan(at: p.start, surface: surface)
            layer?.panMoved(to: p.current, surface: surface)
            layer?.panEnded(at: p.current, surface: surface)
        case .pending: layer?.tap(at: p.start, surface: surface)
        case .pan: layer?.panEnded(at: p.current, surface: surface)
        case .longPress: layer?.longPressEnded(at: p.current, surface: surface)
        case .multi:
            if surface?.isOverlay == true, maxFingers == 2 { layer?.overlayScrollEnd() }
            // 双指轻点：0.4s 内抬起、没移动、没变成滚动 / 缩放 → 右键（原来的「长按 = 右键」现在用于拖拽）
            if maxFingers == 2, twoMode == .undecided, let c = twoTapAt,
               ProcessInfo.processInfo.systemUptime - firstTouchTime < 0.4 {
                layer?.twoFingerTap(at: c, surface: surface)
            }
        case .idle: break
        }
        state = (state == .began || state == .changed) ? .ended : .failed
        clear()
    }

    override func touchesCancelled(with event: NSEvent) {
        Log.info("触摸✕ \(surfaceName) 被系统取消 模式=\(mode)")
        lpWork?.cancel()
        switch mode {
        case .longPress: layer?.longPressCancelled(surface: surface)
        case .pan: if let p = primaryTrack() { layer?.panEnded(at: p.current, surface: surface) }
        default: break
        }
        state = (state == .began || state == .changed) ? .cancelled : .failed
        clear()
    }

    // 真鼠标事件不参与识别（由 SurfaceView 转发）
    override func mouseDown(with event: NSEvent) { if mode == .idle { state = .failed } }
    override func rightMouseDown(with event: NSEvent) { if mode == .idle { state = .failed } }

    override func reset() {
        super.reset()
        clear()
    }

    private func clear() {
        if mode != .idle || !tracks.isEmpty { layer?.touchSequenceEnded() }
        TouchHub.shared.sequenceEnded(self)
        lpWork?.cancel(); lpWork = nil
        tracks.removeAll(); foreign.removeAll(); primary = nil
        if pinchStarted { layer?.pinchEnded() }
        twoHoldWork?.cancel(); twoHoldWork = nil
        mode = .idle; swipeFired = false; maxFingers = 0; twoMode = .undecided; pinchStarted = false; zoomRatio = 1; twoTapAt = nil
    }
}

// MARK: - 触控层控制器

protocol TouchLayerDelegate: AnyObject {
    func touchLayerLongPressBegan(at point: CGPoint, context: VoiceContext)
    /// AI 手势（双指长按 / 点一下再长按）
    func touchLayerAIBegan(at point: CGPoint)
    func touchLayerLongPressEnded(at point: CGPoint)
    func touchLayerLongPressCancelled()
    func touchLayerSwipe(_ direction: SwipeDirection, fingers: Int)
}

/// 一次按下 / 触摸多半要成为长按时，它会是哪一种（上层据此提前准备：看是不是输入框、先开麦克风）
enum PressIntent: Equatable {
    /// 桌面 / 标题栏：说指令
    case command
    /// 窗口内容区：是输入框就语音输入
    case text
    /// AI 手势
    case ai
    /// 全屏层上的一指触摸：落在标题栏还是内容区，长按成立时才看
    case any
}

final class TouchLayer {
    static let shared = TouchLayer()
    weak var delegate: TouchLayerDelegate?
    var hasGlobalAccess: () -> Bool = { AX.isTrusted }
    var onAccessRevoked: ((Bool) -> Void)?

    /// 一次按下 / 触摸停了 intentDelay 还按着没动：多半要成为长按（离长按成立还有一段）。上层趁这一段先准备
    var onPressIntent: ((CGPoint, PressIntent) -> Void)?
    /// 按下之后多久算「多半要成为长按」：普通点按（一百来毫秒）不算，又给长按成立前留出一段准备的时间
    static func intentDelay(longPress: TimeInterval) -> TimeInterval { min(0.15, longPress * 0.4) }
    /// 触摸那边报过「多半要成为长按」、还没有下文：到这个时刻为止算还在等（长按成立后看 touchActive）
    private var touchIntentUntil: TimeInterval = 0
    /// 还有一次按下 / 触摸在等着成为长按，或者已经成了长按还没松手（上层据此知道提前准备的东西还要不要留着）
    var pressInFlight: Bool {
        if let pr = press, !pr.ended, pr.phase == .pending || pr.phase == .watching || pr.phase == .owned { return true }
        return touchActive || ProcessInfo.processInfo.systemUptime < touchIntentUntil
    }

    fileprivate func touchPressIntent(at p: CGPoint, surface: TouchSurface?, ai: Bool) {
        guard running, Settings.shared.enabled, let surface else { return }
        let s = Settings.shared
        // 长按成立后最多再等一会儿（看是不是输入框）就有下文
        touchIntentUntil = ProcessInfo.processInfo.systemUptime + s.longPressDuration + 0.4
        onPressIntent?(p, ai ? .ai : surface.isOverlay ? .any : .command)
    }

    fileprivate func touchIntentOver() { touchIntentUntil = 0 }

    private(set) var desktopSurfaces: [CGDirectDisplayID: TouchSurface] = [:]
    private(set) var headerSurfaces: [CGWindowID: TouchSurface] = [:]
    private(set) var overlaySurfaces: [CGDirectDisplayID: TouchSurface] = [:]
    /// 全屏层让开到这个时刻（模拟转发一次后，接下来的操作原生直达应用）
    private var overlayPassUntil: TimeInterval = 0
    private var overlayEnabled: Bool { Settings.shared.fullscreenGestures }
    /// 滚动 / 捏合结束后全屏层再让开多久（让接下来的滑动原生直达应用）。现在不让开（0）：
    /// 随航的触摸只交给手指下那一个窗口，让开期间本工具完全看不见触摸——三指滑动漏给应用（浏览器当成缩放、随航当成撤销），
    /// 长按说话也落空，用户只觉得「时灵时不灵」。和本工具相关的手势都要自己接住；滚动本来就由本工具按触控板格式经窗口系统投递
    var overlayNativeWindow: TimeInterval = 0

    /// 模拟的操作（滚动、捏合、拖拽、按住、右键、点回输入框）收尾后尽快恢复接收触摸，不等 checkRearm 的 0.35s。
    /// 不恢复的话这段时间手指直接落到下面的应用 / 卡片上，本工具收不到：拖完卡片马上再拖、说完话马上点都没反应（实测一两秒）
    private func rearmSoonAfterGesture() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.scrollState == nil, self.pinchCursor == nil, !self.touchActive,
                  self.ownHold == nil, self.contentHold == nil, self.dragWindow == nil,
                  ProcessInfo.processInfo.systemUptime - self.lastPointerActivity > 0.3 else { return }
            self.setArmed(true)
        }
    }
    // 滚动模拟
    /// anchor：滚动起点。指针瞬移到这里，滚动事件都在这一点发出——事件位置跟着手指变，指针会被事件带着移动，
    /// 系统随之把隐藏的指针显示出来（实测：手指移动阶段指针露出，惯性阶段位置不变就不露）
    private struct ScrollState { var last: CGPoint; var lastTime: TimeInterval; var vx: CGFloat; var vy: CGFloat; var began: Bool; var cursor: CGPoint; var rx: CGFloat; var ry: CGFloat; var anchor: CGPoint }
    private var scrollState: ScrollState?
    private var momentumTimer: Timer?
    private var headerInfos: [CGWindowID: HeaderWindowInfo] = [:]
    private var lastZOrder: [CGWindowID] = []

    private(set) var running = false
    private var stopping = false
    private var recoveringTap = false
    private var generation = 0
    private var armed = true
    /// 真鼠标落在触控层上、按下已转发给下层应用的键（它的抬起必须跟着转发）
    private var forwardedDownButtons = Set<Int64>()
    private var lastPointerActivity: TimeInterval = 0
    private var lastSyntheticPost: TimeInterval = 0
    private var touchActive = false          // 有触摸会话（长按/拖动）在进行
    private var rearmTimer: Timer?
    private var pollTimer: Timer?
    private var tap: CFMachPort?
    private var lastCursor = CGPoint(x: -1, y: -1)
    private let pollQueue = DispatchQueue(label: "tapkite.header.poll", qos: .userInitiated)
    private var pollInFlight = false
    private var observers: [NSObjectProtocol] = []

    // 长按状态
    private var longPressSurface: TouchSurface?
    private var longPressStart: CGPoint = .zero
    // 标题栏拖动窗口
    private var dragWindow: (info: HeaderWindowInfo, start: CGPoint, origin: CGPoint)?
    private let axQueue = DispatchQueue(label: "tapkite.touch.ax", qos: .userInteractive)
    private var pendingMove: CGPoint?
    private var moveInFlight = false
    // 轻点计数（双击）
    private var lastTap: (time: TimeInterval, point: CGPoint, count: Int)?

    private(set) var touchInProgress = false
    private var touchSince: TimeInterval = 0
    private var lastTouchEnd: TimeInterval = 0
    private var lastTouchEvent: TimeInterval = 0
    private var pendingSwipe: (dir: SwipeDirection, fingers: Int)?
    func touchSequenceBegan() {
        if !touchInProgress { touchInProgress = true; touchSince = ProcessInfo.processInfo.systemUptime }
        stopMomentum()   // 惯性滑动中碰屏幕：像触控板一样停住
        CursorHider.hide()
    }
    func touchSequenceEnded() {
        touchInProgress = false
        lastTouchEnd = ProcessInfo.processInfo.systemUptime
        firePendingSwipe()
    }
    func touchHeartbeat() { lastTouchEvent = ProcessInfo.processInfo.systemUptime }

    func swipeDetected(_ d: SwipeDirection, fingers: Int) {
        guard pendingSwipe == nil else { return }
        pendingSwipe = (d, fingers)
    }

    /// 浮窗上的多指滑动（见 TouchHub）：手指全部抬起时执行；触控层还有触摸时等它结束再执行
    func firePendingSwipeIfIdle() {
        if !touchInProgress { firePendingSwipe() }
    }

    private func firePendingSwipe() {
        guard let p = pendingSwipe else { return }
        pendingSwipe = nil
        swipe(p.dir, fingers: p.fingers, surface: nil)
    }

    /// 触摸序列丢失（系统把仍按着的触摸交给了调度中心等，识别器收不到抬起/取消）→ 重建所有触控层
    private func healIfTouchLost(now: TimeInterval) {
        guard touchInProgress, !touchActive, now - lastTouchEvent > 4 else { return }
        Log.info("触摸序列丢失（\(Int(now - lastTouchEvent))s 无更新），重建触控层")
        touchInProgress = false
        resetTouchState()
        if scrollState != nil { overlayScrollEnd() }
        firePendingSwipe()
        rebuildAllSurfaces()
    }

    /// 重建全部触控窗口（新窗口 + 新识别器，清掉 AppKit 里可能卡住的手势状态）
    func rebuildAllSurfaces() {
        guard running else { return }
        rebuildDesktopSurfaces()
        headerSurfaces.values.forEach { $0.orderOut(nil) }
        headerSurfaces.removeAll()
        headerInfos.removeAll()
        lastZOrder = []
        pollHeaders(force: true)
    }

    /// 会话结束时复位（防止丢失抬起事件后状态卡死）
    func resetTouchState() {
        touchActive = false
        longPressSurface = nil
        dragWindow = nil
        overlayPanAsDrag = false
        releaseOwnHold()
        if ownCardDrag { ownCardDrag = false; AnswerPanel.shared.touchDragEnded() }
        if ownButtonHold { ownButtonHold = false; AnswerPanel.shared.touchHoldEnded(at: currentCursor()) }
        if let h = contentHold {
            contentHold = nil
            if h.dragging { EventSynth.post(.leftMouseUp, at: h.last) }
        }
        // 会话已经结束（超时、输入法自己收了…）：手指还搭在触控板上的那次按住不用等抬手了，之后的点按照常交给应用
        if let pr = press, pr.heldByFinger { press = nil; completeDeliveredClick(pr, up: nil) }
    }

    /// 指针静止多久后恢复接收触摸
    var rearmDelay: TimeInterval = 1.5

    // MARK: 启停

    func start() {
        guard !running, !stopping, !recoveringTap, hasGlobalAccess() else { return }
        // 从系统设置切回时，先让开刚刚授予权限的点击。静止后由原有定时器恢复接收。
        armed = false
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        generation &+= 1
        running = true
        MainThreadWatch.shared.start()
        rebuildDesktopSurfaces()
        installPointerMonitor()
        syncPointerLongPress()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.pollHeaders() }
        rearmTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkRearm() }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pollHeaders(force: true)
            CursorHider.reassert()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.pollHeaders(force: true)
            CursorHider.reassert()   // 切桌面后系统也可能把指针显示出来
        })
        // 睡眠唤醒后触控板框架可能不再回调：重新找一遍触控板
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { TrackpadContacts.shared.rescan() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.rebuildDesktopSurfaces() })
        pollHeaders(force: true)
        Log.info("触控层已启动：桌面 \(desktopSurfaces.count) 块")
    }

    func stop(accessRevoked: Bool = false) {
        guard running else { return }
        stopping = true
        defer { stopping = false }
        running = false
        let holdingCard = ownButtonHold || ownHold != nil
        // 先让开命中区域并断开手势识别器。窗口移除引起的回调不能复活旧的按住手势。
        setArmed(false)
        for surfaces in [desktopSurfaces, headerSurfaces, overlaySurfaces] {
            for surface in surfaces.values {
                surface.layer_ = nil
                surface.orderOut(nil)
            }
        }
        desktopSurfaces.removeAll(); headerSurfaces.removeAll(); headerInfos.removeAll(); overlaySurfaces.removeAll()
        lastZOrder.removeAll()
        TouchHub.shared.reset()
        touchInProgress = false
        pendingSwipe = nil
        pollTimer?.invalidate(); rearmTimer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        tap = nil
        // 权限丢失时不重放扣下的点击。应用收到过按下的，物理抬起可原生直达；
        // 若抬起已经被扣下，仅在系统仍允许投递时补齐。其余捕获按取消处理。
        if accessRevoked {
            let captured = press
            press = nil
            if let pr = captured, pr.downDelivered, !upPassedBy(pr),
               pr.ended || pr.heldByFinger || endedUnseen(pr), CGPreflightPostEventAccess() {
                completeDeliveredClick(pr, up: nil)
            }
            if (ownHold != nil || contentHold != nil) && !CGPreflightPostEventAccess() {
                ownHold = nil
                contentHold = nil
            }
        }
        syncPointerLongPress()
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumFinish = nil
        momentumHole = nil
        scrollState = nil
        pinchCursor = nil
        overlayPassUntil = 0
        lastTap = nil
        lastPointerDown = nil
        pendingMove = nil
        observedButton.removeAll(); observedUpStamp.removeAll(); observedDragTime.removeAll()
        forwardedDownButtons.removeAll()
        if accessRevoked { onAccessRevoked?(holdingCard) }
        resetTouchState()
        CursorHider.show()
        Log.info("触控层已停止")
    }

    /// 设置变更后刷新（桌面/标题栏开关）
    func applySettings() {
        guard running else { return }
        rebuildDesktopSurfaces()
        pollHeaders(force: true)
    }

    // MARK: 桌面触控层

    private func rebuildDesktopSurfaces() {
        rebuildOverlaySurfaces()
        desktopSurfaces.values.forEach { $0.orderOut(nil) }
        desktopSurfaces.removeAll()
        guard running, Settings.shared.desktopEnabled else { return }
        for s in NSScreen.screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let surf = TouchSurface(kind: .desktop(screenID: id), frameCG: ScreenGeometry.toCG(s.frame), layer: self)
            surf.ignoresMouseEvents = !armed
            surf.orderFrontRegardless()
            desktopSurfaces[id] = surf
        }
    }

    private func rebuildOverlaySurfaces() {
        overlaySurfaces.values.forEach { $0.orderOut(nil) }
        overlaySurfaces.removeAll()
        guard running, overlayEnabled else { return }
        for s in NSScreen.screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let surf = TouchSurface(kind: .overlay(screenID: id), frameCG: ScreenGeometry.toCG(s.frame), layer: self)
            surf.ignoresMouseEvents = !overlayShouldArm
            surf.orderFrontRegardless()
            overlaySurfaces[id] = surf
        }
        Log.info("全屏手势层：\(overlaySurfaces.count) 块")
    }

    private var overlayShouldArm: Bool { armed && ProcessInfo.processInfo.systemUptime >= overlayPassUntil }

    // MARK: 标题栏触控条

    private func pollHeaders(force: Bool = false) {
        guard running else { return }
        guard Settings.shared.headerEnabled else {
            if !headerSurfaces.isEmpty { headerSurfaces.values.forEach { $0.orderOut(nil) }; headerSurfaces.removeAll(); headerInfos.removeAll() }
            return
        }
        if pollInFlight { return }
        pollInFlight = true
        let known = headerInfos
        let current = generation
        let myPid = getpid()
        let screens = NSScreen.screens.map { ScreenGeometry.toCG($0.frame) }
        pollQueue.async { [weak self] in
            let (result, above) = Self.scanWindows(known: known, myPid: myPid, screenFrames: screens)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                guard current == self.generation else { return }
                self.applyHeaders(result, above: above, force: force)
            }
        }
    }

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.notificationcenterui", "com.apple.controlcenter",
        "com.apple.wallpaper.agent", "com.apple.Spotlight", "com.apple.screencaptureui", "com.apple.loginwindow",
    ]
    private static var bundleCache: [pid_t: String?] = [:]

    /// 后台：扫描当前屏幕上的普通窗口，按前→后顺序返回（新窗口用 AX 计算 Header 高度）
    /// 返回（前→后的目标窗口, 每个窗口正上方紧挨着的窗口号）
    private static func scanWindows(known: [CGWindowID: HeaderWindowInfo], myPid: pid_t, screenFrames: [CGRect]) -> ([HeaderWindowInfo], [CGWindowID: Int]) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return ([], [:]) }
        var above: [CGWindowID: Int] = [:]
        var prevNumber: Int?
        for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let n = d[kCGWindowNumber as String] as? Int else { continue }
            if let pn = prevNumber { above[CGWindowID(n)] = pn }
            prevNumber = n
        }
        var out: [HeaderWindowInfo] = []
        var axWindowsByPid: [pid_t: [AXUIElement]] = [:]
        func bounds(_ d: [String: Any]) -> CGRect? {
            guard let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
        }
        func isScreenSized(_ b: CGRect) -> Bool {
            screenFrames.contains { abs($0.minX - b.minX) < 1 && abs($0.minY - b.minY) < 1 && abs($0.width - b.width) < 1 && abs($0.height - b.height) < 1 }
        }
        // 全屏窗口：自己不放触控条。它的标题栏由系统另开一个窗口画（鼠标移到屏幕顶上时出现，
        // 或「全屏时始终显示菜单栏」时一直在），要认出来，指令和光环对着全屏窗口
        let layer0 = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) != myPid }
        var titleBarOf: [CGWindowID: (id: CGWindowID, frame: CGRect)] = [:]   // 标题栏窗口 → 全屏窗口
        var fullScreenIDs = Set<CGWindowID>()
        for d in layer0 {
            guard let fid = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let f = bounds(d), let s = screenFrames.first(where: { HeaderWindowInfo.isFullScreenWindow(f, on: $0) }) else { continue }
            for t in layer0 where (t[kCGWindowOwnerPID as String] as? pid_t) == pid {
                guard let tid = t[kCGWindowNumber as String] as? CGWindowID, tid != fid, let tb = bounds(t),
                      HeaderWindowInfo.isFullScreenTitleBar(tb, of: f, on: s) else { continue }
                // 没贴满屏幕的可能只是最大化的窗口：问一下 AX 是不是真的全屏（认出来以后不再问）
                guard known[tid]?.fullScreenWindow?.id == fid || isScreenSized(f)
                        || findAX(wid: fid, pid: pid, cache: &axWindowsByPid)?.bool("AXFullScreen") == true else { continue }
                titleBarOf[tid] = (fid, f)
                fullScreenIDs.insert(fid)
            }
        }
        for d in layer0 {
            guard let wid = d[kCGWindowNumber as String] as? CGWindowID,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let b = bounds(d) else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let full = titleBarOf[wid]
            guard b.width >= 160, b.height >= 60 || full != nil else { continue }
            let bid: String?
            if let c = bundleCache[pid] { bid = c } else { bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier; bundleCache[pid] = bid }
            if let bid, excludedBundleIDs.contains(bid) { continue }
            let owner = d[kCGWindowOwnerName as String] as? String ?? "应用"

            // 全屏窗口本身：不放触控条（标题栏由系统另开的窗口画，见下），但要留在命中列表里——
            // 否则全屏层找不到手指下的窗口，长按全屏终端的内容区会被当成桌面
            if isScreenSized(b) || fullScreenIDs.contains(wid) {
                var info = known[wid].flatMap { $0.pid == pid && $0.isFullScreenContent ? $0 : nil }
                    ?? HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: 0,
                                        element: nil, isFullScreenContent: true)
                if info.element == nil { info.element = findAX(wid: wid, pid: pid, cache: &axWindowsByPid) }
                info.bounds = b
                info.headerHeight = 0
                out.append(info)
                continue
            }

            // 全屏窗口的标题栏：整条都是标题栏
            if let full {
                var info = known[wid].flatMap { $0.pid == pid && $0.fullScreenWindow?.id == full.id ? $0 : nil }
                    ?? HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: b.height,
                                        element: nil, fullScreenWindow: full)
                if info.element == nil { info.element = findAX(wid: full.id, pid: pid, cache: &axWindowsByPid) }
                info.bounds = b
                info.headerHeight = b.height
                info.fullScreenWindow = full
                out.append(info)
                continue
            }

            if var k = known[wid], k.pid == pid, k.fullScreenWindow == nil, !k.isFullScreenContent {
                if abs(k.bounds.width - b.width) > 0.5 || abs(k.bounds.height - b.height) > 0.5 || k.element == nil {
                    // 尺寸变化后重新测量 Header
                    if let el = k.element ?? findAX(wid: wid, pid: pid, cache: &axWindowsByPid) {
                        if isScaledThumbnail(el, b) { continue }
                        k.element = el
                        k.headerHeight = AX.headerHeight(of: el, frame: b)
                    }
                }
                k.bounds = b
                out.append(k)
            } else {
                let el = findAX(wid: wid, pid: pid, cache: &axWindowsByPid)
                if let el, let sr = el.subrole, sr != kAXStandardWindowSubrole, sr != kAXDialogSubrole { continue } // 跳过浮动面板、弹层等
                if let el, isScaledThumbnail(el, b) { continue }  // 台前调度侧边缩略图
                let hh = el.map { AX.headerHeight(of: $0, frame: b) } ?? 32
                out.append(HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: hh, element: el))
            }
        }
        return (out, above)
    }

    /// 台前调度把窗口缩成侧边缩略图时，屏幕上的尺寸与 AX 报告的真实尺寸不一致
    private static func isScaledThumbnail(_ el: AXUIElement, _ b: CGRect) -> Bool {
        guard let af = el.frame else { return false }
        return abs(af.width - b.width) > max(8, b.width * 0.1) || abs(af.height - b.height) > max(8, b.height * 0.1)
    }

    private static func findAX(wid: CGWindowID, pid: pid_t, cache: inout [pid_t: [AXUIElement]]) -> AXUIElement? {
        guard AX.isTrusted else { return nil }
        if cache[pid] == nil { cache[pid] = AX.app(pid).elements(kAXWindowsAttribute) }
        guard let el = cache[pid]?.first(where: { $0.windowID == wid }) else { return nil }
        AXUIElementSetMessagingTimeout(el, 0.3)
        return el
    }

    private func applyHeaders(_ infos: [HeaderWindowInfo], above: [CGWindowID: Int], force: Bool) {
        guard running, Settings.shared.headerEnabled else { return }
        var seen = Set<CGWindowID>()
        var created = false
        for info in infos {
            // 正在拖动的窗口由拖动逻辑实时维护
            if let dw = dragWindow, dw.info.windowID == info.windowID { seen.insert(info.windowID); continue }
            seen.insert(info.windowID)
            headerInfos[info.windowID] = info
            if info.isFullScreenContent {
                // 全屏窗口不放触控条；刚进全屏的窗口把原来的触控条撤掉（语音会话中的保留到结束）
                if let s = headerSurfaces[info.windowID], longPressSurface !== s {
                    s.orderOut(nil)
                    headerSurfaces[info.windowID] = nil
                }
                continue
            }
            if let s = headerSurfaces[info.windowID] {
                s.setFrameCG(info.headerRect)
            } else {
                let s = TouchSurface(kind: .header(windowID: info.windowID), frameCG: info.headerRect, layer: self)
                s.ignoresMouseEvents = !armed
                headerSurfaces[info.windowID] = s
                created = true
            }
        }
        for (wid, s) in headerSurfaces where !seen.contains(wid) {
            if longPressSurface === s { continue }  // 语音会话中的保留
            s.orderOut(nil)
            headerSurfaces[wid] = nil
            headerInfos[wid] = nil
        }
        // 层级：每条触控条紧贴其窗口之上
        let order = infos.map { $0.windowID }
        // 目标窗口被激活/点击后会跳到触控条之上：只要触控条不再紧贴在目标窗口正上方就重排
        let misplaced = infos.contains { info in
            guard let s = headerSurfaces[info.windowID] else { return false }
            return above[info.windowID] != s.windowNumber
        }
        if force || created || misplaced || order != lastZOrder {
            lastZOrder = order
            for info in infos.reversed() {
                headerSurfaces[info.windowID]?.order(.above, relativeTo: Int(info.windowID))
            }
        }
    }

    // MARK: 指针活动检测（真鼠标/触控板 → 触控层穿透）

    private func installPointerMonitor() {
        guard tap == nil else { return }
        if hasGlobalAccess() {
            var mask: CGEventMask = 0
            let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                        .rightMouseDragged, .otherMouseDown, .otherMouseDragged, .scrollWheel]
            for t in types { mask |= (1 << CGEventMask(t.rawValue)) }
            mask |= (1 << 29)  // 触控板手势（手指放上触控板即产生）
            let cb: CGEventTapCallBack = { _, type, ev, refcon in
                let me = Unmanaged<TouchLayer>.fromOpaque(refcon!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    me.recoverPointerTap(active: false)
                    return Unmanaged.passUnretained(ev)
                }
                me.noteObservedMouse(type, ev)   // 含合成事件：按投递顺序记下每个键最后是按下还是抬起
                if !EventSynth.isSynthetic(ev) {
                    if CursorHider.isHidden {
                        let src = ev.getIntegerValueField(.eventSourceUnixProcessID)
                        var buf = [CChar](repeating: 0, count: 128)
                        proc_name(pid_t(src), &buf, 128)
                        CursorHider.show(reason: "收到真实指针事件 type=\(type.rawValue) 来源进程=\(src)[\(String(cString: buf))] 标记=\(ev.getIntegerValueField(.eventSourceUserData))")
                    }
                    me.pointerActivity()
                }
                return Unmanaged.passUnretained(ev)
            }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                    eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
            if let t = tap {
                CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
                CGEvent.tapEnable(tap: t, enable: true)
                Log.info("指针监听：全局事件 tap")
                return
            }
        }
        Log.info("指针监听：无全局监听权限，改用指针位置轮询")
    }

    /// 权限授予后可再次调用以升级到全局监听
    func upgradePointerMonitorIfPossible() {
        guard running, !recoveringTap else { return }
        guard hasGlobalAccess() else { stop(accessRevoked: true); return }
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { recoverPointerTap(active: false) }
        } else { installPointerMonitor() }
        guard running else { return }
        if let pressTap {
            if !CGEvent.tapIsEnabled(tap: pressTap) { recoverPointerTap(active: true) }
        } else { syncPointerLongPress() }
    }

    /// 两个事件监听都可能在撤权时被系统停用。回调内只能恢复原端口或同步卸载，
    /// 不在这里重新安装监听，避免与停用回调重入。
    private func recoverPointerTap(active: Bool) {
        guard running, !recoveringTap else { return }
        recoveringTap = true
        defer { recoveringTap = false }
        guard hasGlobalAccess() else { stop(accessRevoked: true); return }
        if active {
            releasePress()
            press = nil
        }
        if let port = active ? pressTap : tap {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    private func pointerActivity() {
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        CursorHider.show()
        if armed && !touchActive { setArmed(false) }
    }

    private func checkRearm() {
        let now = ProcessInfo.processInfo.systemUptime
        // 无全局监听时用指针位置轮询兜底
        if tap == nil {
            let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
            if p != lastCursor {
                if lastCursor.x >= 0 && now - lastSyntheticPost > 0.4 { pointerActivity() }
                lastCursor = p
            }
        }
        healIfTouchLost(now: now)
        checkLostUps(now: now)
        healStuckButtons(now: now)
        // 指针长按另有按键状态兜底，长时间说话（> 25s）不在这里强制复位
        if (touchActive || touchInProgress) && now - touchSince > (press?.phase == .owned ? 180 : 25) {
            Log.info("触摸状态超时，强制复位")
            touchInProgress = false; resetTouchState()
        }
        if let st = scrollState, momentumTimer == nil, now - st.lastTime > 3 {
            Log.info("滚动模拟超时，强制结束")
            overlayScrollEnd()
        }
        defer { syncOverlayArming() }
        guard !armed, !touchActive else { return }
        guard now - lastPointerActivity >= rearmDelay, now - lastSyntheticPost >= 0.35 else { return }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) || CGEventSource.buttonState(.combinedSessionState, button: .right) { return }
        setArmed(true)
    }

    /// 全屏层：指针活动时 / 模拟转发后的让开窗口内保持穿透
    private func syncOverlayArming() {
        guard !overlaySurfaces.isEmpty else { return }
        var want = overlayShouldArm
        // 有键按着（应用正在拖动 / 跟踪鼠标）：全屏层先别接管，免得这次的抬起落到全屏层上，应用一直等抬起
        // 最多比原定时刻晚 3s：万一按键状态被别的程序卡在「按着」，全屏层也不会一直不接管（那样触摸就失灵了）
        if want, overlaySurfaces.values.contains(where: { $0.ignoresMouseEvents }),
           ProcessInfo.processInfo.systemUptime - overlayPassUntil < 3,
           CGEventSource.buttonState(.combinedSessionState, button: .left) || CGEventSource.buttonState(.combinedSessionState, button: .right) {
            want = false
        }
        var changed = false
        for s in overlaySurfaces.values where s.ignoresMouseEvents == want { s.ignoresMouseEvents = !want; changed = true }
        if changed { CATransaction.flush() }
    }

    private func setArmed(_ on: Bool) {
        guard armed != on, !on || running else { return }
        if on, !hasGlobalAccess() { stop(accessRevoked: true); return }
        armed = on
        for s in desktopSurfaces.values { s.ignoresMouseEvents = !on }
        for s in headerSurfaces.values { s.ignoresMouseEvents = !on }
        let ov = overlayShouldArm
        for s in overlaySurfaces.values { s.ignoresMouseEvents = !ov }
        CATransaction.flush()   // flush 后窗口服务器还要几毫秒才生效：紧接着发合成事件的用 passThroughForSynthetic(at:) 等它
    }

    /// 让合成事件穿透到下层：所有触控层切穿透，稍后自动恢复。
    /// at：马上要在这一点发合成事件。切穿透要等窗口服务器生效才作数：实测随航屏上要 5～8ms，
    /// 在那之前发出的点击仍落在触控层上，被当成本工具自己的合成事件丢掉（桌面上双击文件夹打不开）。
    /// 所以要确认这一点已经命中不到本工具的触控层再返回（最多等 80ms）
    private func passThroughForSynthetic(at p: CGPoint? = nil) {
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        setArmed(false)
        if let p { waitForPassThrough(at: p) }
    }

    private func waitForPassThrough(at p: CGPoint) {
        let passing = (Array(desktopSurfaces.values) + Array(headerSurfaces.values) + Array(overlaySurfaces.values)).filter { $0.ignoresMouseEvents }
        let mine = Set(passing.map { $0.windowNumber })
        guard !mine.isEmpty else { return }
        let ns = ScreenGeometry.toNS(p)
        let t0 = ProcessInfo.processInfo.systemUptime
        while mine.contains(NSWindow.windowNumber(at: ns, belowWindowWithWindowNumber: 0)) {
            if ProcessInfo.processInfo.systemUptime - t0 > 0.08 {
                Log.diag("触控层切穿透 80ms 仍未生效 (\(Int(p.x)),\(Int(p.y)))，照常发出")
                return
            }
            usleep(1000)
        }
    }

    /// 此刻的指针位置（直接问窗口服务器）。NSEvent.mouseLocation 跟着本应用收到的事件走，
    /// 合成点击落到本工具窗口上后会停在点击处，拿它当「放回原处」的位置，指针就回不去了
    private func currentCursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? ScreenGeometry.toCG(NSEvent.mouseLocation)
    }

    // MARK: 真鼠标事件落到了触控层上（指针静止时直接点击）→ 转发

    func forwardRealMouseEvent(_ e: NSEvent) {
        guard let cg = e.cgEvent else { return }
        if EventSynth.isSynthetic(cg) { return }   // 防止循环
        let button = cg.getIntegerValueField(.mouseEventButtonNumber)
        let isDown = e.type == .leftMouseDown || e.type == .rightMouseDown || e.type == .otherMouseDown
        let isUp = e.type == .leftMouseUp || e.type == .rightMouseUp || e.type == .otherMouseUp
        // 按下已经转发给下层应用：它的抬起无论如何都要转发，否则应用一直等抬起
        if isUp, forwardedDownButtons.remove(button) != nil {
            // 正在触摸时不切穿透（会打断这次触摸）；万一补发的抬起没送到，由 healStuckButtons 兜底
            if !touchInProgress {
                lastPointerActivity = ProcessInfo.processInfo.systemUptime
                setArmed(false)
                waitForPassThrough(at: cg.location)
            }
            EventSynth.repost(cg)
            return
        }
        // 实测：随航长按约 0.7s 时系统会模拟一次右键，并非真鼠标 → 丢弃，绝不能因此切穿透
        if touchInProgress || ProcessInfo.processInfo.systemUptime - lastTouchEnd < 0.6 { return }
        if isDown { forwardedDownButtons.insert(button) }
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        if e.type == .leftMouseDown || e.type == .rightMouseDown { Log.info("真鼠标点在触控层上 → 转发给下层窗口 \(cg.location)") }
        setArmed(false)
        waitForPassThrough(at: cg.location)   // 不等穿透生效，重发的事件又落回触控层、被当成合成事件丢掉
        EventSynth.repost(cg)
    }

    // MARK: 指针长按（Apple Pencil / 触控板 / 鼠标）
    // macOS 26 的随航不再把手指位置交给应用，但 Apple Pencil 仍是普通鼠标事件（子类型 1，带压力）。
    // 主动 tap 先扣住左键按下：很快抬起 → 原样补发点击；移动 → 补发按下与途经的拖动；
    // 按住不动到长按时长 → 本工具接管直到抬起（桌面 / 标题栏说话、输入框语音输入、点一下再按住 = AI）。
    // 右键（触控板双指按下、鼠标右键）按住不动 = AI；很快松开照常右键。
    // 只扣住「长按会有事可做」的按下：菜单、程序坞、本工具自己的界面等一律直接放行。
    // 窗口内容区的按下也不扣（只有长按在输入框上才有事做）：直接交给应用，点文件、拖动、选字都和没装本工具一样跟手；
    // 按住不动到长按时长、手下是输入框才接管说话，松手时替应用补上抬起（就是在那儿点了一下，光标落在按下处）。
    // 例外：输入框里选着字、按在这个输入框上时照旧扣住（contentPressNeedsHold），长按选中的字是要说话替换它。
    // 以前内容区也扣住，按下要等抬起才补发，访达里点文件没有即时反馈（再丢了压力事件，要等下一次点击才有反应）。

    enum PointerSource: String {
        case pencil = "Apple Pencil", trackpad = "触控板", mouse = "鼠标"
        init(subtype: Int64) {
            switch subtype {
            case 1: self = .pencil      // tabletPoint：随航 Apple Pencil、数位板
            case 3: self = .trackpad    // touch：触控板轻点 / 按压
            default: self = .mouse
            }
        }
        var enabled: Bool {
            switch self {
            case .pencil: return Settings.shared.pencilLongPress
            case .trackpad: return Settings.shared.trackpadLongPress
            case .mouse: return Settings.shared.mouseLongPress
            }
        }
    }

    private enum PressAction { case voice(VoiceContext), textField, ai }

    private struct PointerPress {
        // watching：按下没扣住、已经交给应用（窗口内容区的普通点按），只在旁边看是不是按住不动的长按
        // discarded：取消了，余下的拖动与抬起都吞掉、不交还
        enum Phase { case pending, watching, owned, passing, discarded }
        let id: Int
        let source: PointerSource
        let right: Bool             // 右键：按住 = AI
        let start: CGPoint
        let hit: PointerHit
        let ai: Bool
        var events: [CGEvent]       // 扣住的按下、压力、拖动（及已发生的抬起），交还时按原顺序补发
        var phase: Phase = .pending
        /// 按下没扣住、应用已经收到（watching 起头的）：交还时不补发按下；接管说话后，松手时替应用补一个抬起
        var downDelivered = false
        var started = false         // 已开始语音 / AI 会话
        var probing = false         // 已交给输入框探测，等结果
        var ended = false           // 抬起已发生（在 events 末尾）
        var ownedAt: TimeInterval = 0
        var buttonSeen = false      // 轮询看到过硬件按键按着（触控板、鼠标）：松手能可靠发现
        var fingers: Set<TrackpadContacts.Finger> = []   // 触控板：接管时碰着板的手指
        var heldByFinger = false    // 触控板按键已弹起、手指还在板上：接着听，抬手或滑开才结束
        var heldAt = CGPoint.zero   // 按键弹起那一刻的指针位置：之后手指滑开去点别处也算松手
        var downStamp: CGEventTimestamp = 0   // 按下事件的时间戳：之后出现的抬起（哪怕没经过本 tap）都属于这一次
        var reach: CGFloat = 0      // 按下之后离按下处最远挪到过多远
        var button: Int64 { right ? 1 : 0 }

        /// 扣下一个事件，交还时补发。触控板的压力事件也要扣下、按原顺序补发：只补发按下和抬起、丢掉中间的压力，
        /// 访达文件列表里靠压力推进的「用力点按」手势识别器会一直等着，再点一下才有反应。
        /// 按住说话几十秒能攒下几千个压力事件：扣下的超过 holdLimit 个以后，连续的压力事件只留最后一个。
        /// （不能借 NSEvent 看压力级别来合并：压力类型的事件转 NSEvent 会抛异常，在 tap 回调里就是闪退）
        mutating func hold(_ ev: CGEvent) {
            let c = ev.copy() ?? ev
            if events.count >= Self.holdLimit, ev.type.rawValue == 34, let last = events.last, last.type.rawValue == 34 {
                events[events.count - 1] = c
            } else {
                events.append(c)
            }
        }
        static let holdLimit = 600
    }
    private var pressTap: CFMachPort?
    private var pressTapFailed = false
    /// 测试用（调试钩子 hwpid）：把这个进程合成的鼠标事件当成真实硬件事件；-1 = 关闭
    var debugHardwarePid: pid_t = -1
    /// 真实硬件事件（来源进程 0）；调试时也接受指定测试进程合成的事件
    private func isHardwareEvent(_ ev: CGEvent) -> Bool {
        let pid = ev.getIntegerValueField(.eventSourceUnixProcessID)
        return pid == 0 || (debugHardwarePid > 0 && pid == Int64(debugHardwarePid) && UserDefaults.standard.bool(forKey: "debugHooks"))
    }
    /// 主动 tap 在自己的线程上回话，状态都在主线程（见 PointerGate.swift）
    private let gate = PointerGate()
    private var pressStored: PointerPress?
    /// 眼下这次按下。每次改动都公布给监听线程；主线程没空时它可能已经替我们交还了扣着的按下，读的时候先对上
    private var press: PointerPress? {
        get {
            if let pr = pressStored, pr.phase == .pending, gate.isTaken(pr.id) { settleTaken() }
            return pressStored
        }
        set {
            pressStored = newValue
            var p = PointerGate.Press()
            if let pr = newValue {
                p.id = pr.id
                p.button = pr.button
                p.byFinger = pr.heldByFinger
                switch pr.phase {
                case .pending: p.route = .pending; p.events = pr.events
                case .watching, .passing: p.route = .flowing
                case .owned, .discarded: p.route = .held
                }
            }
            gate.publish(p)
        }
    }
    /// 监听线程已经把扣着的按下补发给了应用：这里只记成「应用自己收着」，不再发第二遍
    private func settleTaken() {
        guard var pr = pressStored else { return }
        // 抬起也已经由它发了：这次到此为止。留着的话，下一次按下会以为没收到抬起，又给应用补一个
        if pr.ended { press = nil; return }
        pr.events = []
        pr.phase = .passing
        pr.downDelivered = true
        press = pr
    }
    private var pressSeq = 0
    /// 被动监听按真实投递顺序看到的每个键的最后状态（含本工具补发的、本 tap 被系统停用时直接放行的）；键：0 左 1 右
    private var observedButton: [Int64: (down: Bool, time: TimeInterval, at: CGPoint, hardware: Bool, pencil: Bool)] = [:]
    /// 每个键最近一次被看到的抬起的事件时间戳
    private var observedUpStamp: [Int64: CGEventTimestamp] = [:]
    /// 每个键最近一次被看到拖动的时刻
    private var observedDragTime: [Int64: TimeInterval] = [:]

    /// 被动监听（会话末尾）看到的每一个鼠标按下 / 抬起 / 拖动
    fileprivate func noteObservedMouse(_ type: CGEventType, _ ev: CGEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .leftMouseDown, .rightMouseDown:
            // 真实硬件按下：之后硬件按键状态「按着」才可信（合成事件也会改动硬件层的按键状态）
            let hw = !EventSynth.isSynthetic(ev) && ev.getIntegerValueField(.eventSourceUnixProcessID) == 0
            let pencil = ev.getIntegerValueField(.mouseEventSubtype) == 1   // 随航 Apple Pencil：按着不经硬件按键状态
            observedButton[type == .leftMouseDown ? 0 : 1] = (true, now, ev.location, hw, pencil)
        case .leftMouseUp, .rightMouseUp:
            let b: Int64 = type == .leftMouseUp ? 0 : 1
            observedButton[b] = (false, now, ev.location, false, false)
            observedUpStamp[b] = max(observedUpStamp[b] ?? 0, ev.timestamp)
        case .leftMouseDragged, .rightMouseDragged:
            observedDragTime[type == .leftMouseDragged ? 0 : 1] = now
        default:
            break
        }
    }

    /// 这次按下之后已经出现过抬起，只是没经过本 tap（被系统直接放行了）
    private func upPassedBy(_ pr: PointerPress) -> Bool {
        guard pr.downStamp > 0 else { return false }
        return max(observedUpStamp[pr.button] ?? 0, gate.passedUp(pr.button) ?? 0) > pr.downStamp
    }

    /// 硬件层此刻有没有键按着。触控板只有一个物理按键，双指按下是驱动转成的右键：左右任一按着都算
    private func hardwareButtonDown() -> Bool {
        if let t = testButtonsDown { return t }
        return CGEventSource.buttonState(.hidSystemState, button: .left) || CGEventSource.buttonState(.hidSystemState, button: .right)
    }

    // 测试用（Tests/PointerPressTests）：不装事件 tap、不读真窗口、不发事件，直接喂事件看哪些放行、哪些扣下、交还时补发了什么
    /// 按下点下面是什么（代替读真窗口列表）
    var testPointerHit: ((CGPoint) -> PointerHit)?
    /// 硬件按键此刻按没按着（代替读真的硬件状态；nil = 读真的）
    var testButtonsDown: Bool?
    func testBeginPointerPress() { running = true }
    /// 喂一个指针事件给指针长按的 tap 回调；返回 true = 原样放行
    func testFeedPointer(_ type: CGEventType, _ ev: CGEvent) -> Bool {
        handlePointerPress(type, ev).map { $0.takeUnretainedValue() === ev } ?? false
    }

    /// 从别的线程喂给监听线程那一头（主线程可以正卡着）；返回 true = 放行
    func testWireGate() { wireGate() }
    func testFeedGate(_ type: CGEventType, _ ev: CGEvent) -> Bool { gate.handle(type, ev) }

    /// 这次按下的键其实已经松开了（主线程忙、tap 超时时，抬起事件会被丢掉，谁都收不到）。
    /// 随航的 Apple Pencil 不经硬件按键状态，不能这样判断；触控板双指按下是驱动转成的右键，左右任一按着都算没松
    private func releasedPhysically(_ pr: PointerPress) -> Bool {
        guard pr.source != .pencil else { return false }
        return !hardwareButtonDown()
    }

    /// 这次按下已经结束了，只是本 tap 没收到抬起
    private func endedUnseen(_ pr: PointerPress) -> Bool { !pr.ended && (upPassedBy(pr) || releasedPhysically(pr)) }

    /// 探测回调可能早于排队中的抬起事件，开麦前再核对一次硬件。随航手指的抬起由识别器通知。
    var aiPointerReleased: Bool {
        guard let pr = press, pr.ai, pr.phase == .owned, !pr.heldByFinger else { return false }
        return pr.ended || endedUnseen(pr)
    }

    /// 兜底：应用只收到按下、等不到抬起时会一直卡在跟踪鼠标里（Safari 地址栏点不动、打不了字）。
    /// 1) 指针长按扣着的这次按下，抬起已被系统直接放行 → 按已抬起收尾
    /// 2) 某个键最后投递的是按下，已超过 2s，期间没拖动、硬件也没按着、没有触摸或指针长按在进行 → 补一个抬起
    private func healStuckButtons(now: TimeInterval) {
        if let pr = press, pr.phase == .pending || pr.phase == .watching || pr.phase == .passing ? endedUnseen(pr) : (!pr.ended && upPassedBy(pr)) {
            let at = ScreenGeometry.toCG(NSEvent.mouseLocation)
            switch pr.phase {
            case .pending:
                releasePress()   // 会一并补上抬起，交还成一次完整的点按
            case .watching:
                press = nil      // 应用自己收着这次按下：没什么要补的（真卡住了由下面的通用检查补抬起）
            case .owned:
                if !holdsByFinger() {
                    Log.info("\(pr.source.rawValue) 的抬起没经过本工具（已被系统直接放行）→ 按松手处理")
                    ownedPressEnded(CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                                            mouseCursorPosition: at, mouseButton: pr.right ? .right : .left), at: at)
                }
            case .passing, .discarded:
                press = nil      // 应用若还停在按下状态，由下面的通用检查补抬起
            }
        }
        guard press == nil, !touchActive, !touchInProgress, dragWindow == nil else { return }
        // Apple Pencil 按着看不出来（不经硬件按键状态）：笔静止按住多给些时间，免得把用户的按住当成落单
        for (b, o) in observedButton where o.down && now - o.time > (o.pencil ? 8.0 : 2.0) {
            let button: CGMouseButton = b == 0 ? .left : .right
            // 真的按着：最后那次按下来自硬件（或是转发出去、用户还按着的真鼠标），而且硬件层也按着
            if (o.hardware || forwardedDownButtons.contains(b)) && CGEventSource.buttonState(.hidSystemState, button: button) { continue }
            if let d = observedDragTime[b], now - d < 1.5 { continue }                   // 正在拖
            Log.info("补发抬起：\(b == 0 ? "左" : "右")键按下 \(String(format: "%.1f", now - o.time))s 没配上抬起（应用会一直等抬起、打不了字）→ 补一个 @(\(Int(o.at.x)),\(Int(o.at.y)))")
            observedButton[b] = (false, now, o.at, false, false)   // 先记上，避免重复补
            forwardedDownButtons.remove(b)
            passThroughForSynthetic(at: o.at)
            EventSynth.post(b == 0 ? .leftMouseUp : .rightMouseUp, at: o.at, button: button)
        }
    }
    private var lastPointerDown: (time: TimeInterval, point: CGPoint)?
    /// 协调器还在按住说话（会话已经结束的按下，抬手前不再「接着听」）
    var holdSessionActive: (() -> Bool)?

    /// 当前这次按住说话松手能可靠发现（触控板 / 鼠标能轮询到按键状态，或手指还搭在触控板上）：
    /// 协调器不必再靠「一会儿没有新内容」去猜用户是不是已经松手
    var holdReleaseTracked: Bool { press.map { $0.phase == .owned && ($0.buttonSeen || $0.heldByFinger) } ?? false }

    /// 按设置安装 / 移除扣住按下的主动 tap（需要辅助功能权限）
    func syncPointerLongPress() {
        let s = Settings.shared
        let want = running && (s.pencilLongPress || s.trackpadLongPress || s.mouseLongPress)
        TrackpadContacts.shared.setActive(want && s.trackpadLongPress)
        if !want {
            guard let t = pressTap else { return }
            releasePress(); press = nil
            CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t)
            pressTap = nil
            Log.info("指针长按：已关闭")
            return
        }
        guard pressTap == nil, hasGlobalAccess() else { return }
        var mask: CGEventMask = 0
        for t in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp] {
            mask |= 1 << CGEventMask(t.rawValue)
        }
        mask |= 1 << 33 | 1 << 34   // 快速查看 / 压力（用力按 = 查询，终端里会把字词框出来）
        let cb: CGEventTapCallBack = { _, type, ev, refcon in
            // 这里在监听线程上：只碰 gate，别的状态都归主线程
            let me = Unmanaged<TouchLayer>.fromOpaque(refcon!).takeUnretainedValue()
            let pass = Unmanaged.passUnretained(ev)
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // 停用期间事件都直接到应用，不耽误谁。先核对授权再恢复，等主线程有空
                MainRelay.post { me.recoverPointerTap(active: true) }
                return pass
            }
            // 只管真实硬件事件：本工具补发的、其它应用合成的（自动化工具等）一律放行
            guard !EventSynth.isSynthetic(ev), me.isHardwareEvent(ev) else { return pass }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let r = me.gate.handle(type, ev)
            me.notePressTapTiming(type, ev, startedNs: t0)
            return r ? pass : nil
        }
        wireGate()
        pressTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let t = pressTap else {
            if !pressTapFailed { pressTapFailed = true; Log.info("指针长按：创建事件 tap 失败") }
            return
        }
        TapThread.shared.add(t)
        CGEvent.tapEnable(tap: t, enable: true)
        let on = [PointerSource.pencil, .trackpad, .mouse].filter { $0.enabled }.map { $0.rawValue }
        Log.info("指针长按：已启用（\(on.joined(separator: "、"))）")
    }

    private func wireGate() {
        gate.decide = { [unowned self] type, ev, delivered in
            trackLostUp(type, ev)
            return handlePointerPress(type, ev, delivered: delivered, age: (Self.eventAgeMs(ev, nowNs: DispatchTime.now().uptimeNanoseconds) ?? 0) / 1000) != nil
        }
        gate.forget = { [unowned self] ev in
            // 扣下的回话晚了，按下已经放行给应用
            if let pr = press, pr.phase == .pending, pr.downStamp == ev.timestamp { press = nil }
        }
    }

    // MARK: 诊断：按键事件到本 tap 晚了多久、处理多久，抬起有没有到
    // 这个 tap 在自己的线程上（PointerGate.swift），等主线程最多 80ms（已经在处理的 250ms），主线程卡住也不会拖住别的应用。
    // 抬起没经过本 tap 的，应用多半也没收到，会一直等抬起（再点一下才有反应）

    /// 本 tap 看到的、还没配上抬起的硬件按下；键：0 左 1 右
    private var tapSeenDown: [Int64: (time: TimeInterval, at: CGPoint, source: PointerSource, upPolls: Int)] = [:]

    fileprivate func notePressTapTiming(_ type: CGEventType, _ ev: CGEvent, startedNs t0: UInt64) {
        let isDown = type == .leftMouseDown || type == .rightMouseDown
        guard isDown || type == .leftMouseUp || type == .rightMouseUp, !EventSynth.isSynthetic(ev), isHardwareEvent(ev) else { return }
        let spent = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let late = Self.eventAgeMs(ev, nowNs: t0)
        if (late ?? 0) > 100 || spent > 30 {
            let what = (type == .leftMouseDown || type == .leftMouseUp ? "左键" : "右键") + (isDown ? "按下" : "抬起")
            Log.diag("指针 tap：\(what) (\(Int(ev.location.x)),\(Int(ev.location.y))) 到本工具时已经过了 \(late.map { "\(Int($0))ms" } ?? "?")，等本工具回话 \(Int(spent))ms")
        }
    }

    /// 主线程上：记下按下，配上抬起就划掉（checkLostUps 查没配上的）
    private func trackLostUp(_ type: CGEventType, _ ev: CGEvent) {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            tapSeenDown[type == .leftMouseDown ? 0 : 1] = (ProcessInfo.processInfo.systemUptime, ev.location, PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)), 0)
        case .leftMouseUp, .rightMouseUp:
            tapSeenDown[type == .leftMouseUp ? 0 : 1] = nil
        default: break
        }
    }

    /// 事件发生到 nowNs（开机以来的纳秒，不含睡眠）过了多少毫秒。事件时间戳有的系统是纳秒、有的是 mach 时钟：两种都认
    static func eventAgeMs(_ ev: CGEvent, nowNs: UInt64) -> Double? {
        let ts = ev.timestamp
        guard ts > 0 else { return nil }
        let window: UInt64 = 600_000_000_000   // 10 分钟以内才算对得上
        if ts <= nowNs, nowNs - ts < window { return Double(nowNs - ts) / 1e6 }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        guard tb.numer > 0, tb.denom > 0 else { return nil }
        let ticksNow = nowNs / UInt64(tb.numer) * UInt64(tb.denom)
        if ts <= ticksNow, (ticksNow - ts) / UInt64(tb.denom) * UInt64(tb.numer) < window {
            return Double(ticksNow - ts) * Double(tb.numer) / Double(tb.denom) / 1e6
        }
        return nil
    }

    /// 每 0.2s：本 tap 看到了按下、硬件已经松开（连续两次），抬起却始终没到本 tap → 记下来
    private func checkLostUps(now: TimeInterval) {
        guard !tapSeenDown.isEmpty else { return }
        for (b, d) in tapSeenDown where d.source != .pencil {   // 随航的笔不经硬件按键状态
            if hardwareButtonDown() { tapSeenDown[b]?.upPolls = 0; continue }
            if d.upPolls < 1 { tapSeenDown[b]?.upPolls = d.upPolls + 1; continue }
            tapSeenDown[b] = nil
            let stall = MainThreadWatch.shared.recentStallMs(within: now - d.time + 1)
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"
            Log.diag("抬起没到本工具的 tap：\(b == 0 ? "左" : "右")键（\(d.source.rawValue)）按下 (\(Int(d.at.x)),\(Int(d.at.y))) 已 \(Int((now - d.time) * 1000))ms、硬件早已松开；"
                     + "前台=\(front)\(stall > 0 ? "，期间主线程卡过 \(Int(stall))ms" : "")\(press.map { "，指针长按状态 \($0.phase)" } ?? "")")
        }
    }

    /// 主线程上决定一个事件：nil = 扣下。delivered：应用已经收到它了（主线程没空时监听线程先放行的），只更新状态、扣不住了。
    /// age：事件发生到现在过了多少秒（主线程卡过就不是 0）
    private func handlePointerPress(_ type: CGEventType, _ ev: CGEvent, delivered: () -> Bool = { false }, age: TimeInterval = 0) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(ev)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recoverPointerTap(active: true)
            return pass
        }
        // 只管真实硬件事件：本工具补发的、其它应用合成的（自动化工具等）一律放行
        guard !EventSynth.isSynthetic(ev), isHardwareEvent(ev) else { return pass }
        if type == .leftMouseDown || type == .rightMouseDown {
            guard running else { return pass }
            guard hasGlobalAccess() else { stop(accessRevoked: true); return pass }
        }
        let p = ev.location
        let now = ProcessInfo.processInfo.systemUptime - age
        if type.rawValue == 33 || type.rawValue == 34 {
            // 扣着按下期间的压力 / 快速查看：一样扣下，交还应用时按原顺序补发（hold 里有为什么）。
            // 接管说话的这次按下不交还，用力按也就不会让应用弹「查询」
            guard var pr = press, pr.phase == .pending || pr.phase == .owned || pr.phase == .discarded else { return pass }
            if pr.phase != .discarded, !delivered() { pr.hold(ev); press = pr }
            return nil
        }
        // 手指还搭在触控板上、接着听的这次按住：途中又按下去的拖动、抬起都算它的
        if press?.heldByFinger == true, type != .leftMouseDown, type != .rightMouseDown { return nil }
        switch type {
        case .leftMouseDown, .rightMouseDown:
            // 按住说话时手指一直没离开触控板，只是又按了一下（按键先前弹起过，或抬起事件丢了）：还算这一次
            if PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)) == .trackpad, holdsByFinger() { return nil }
            if finishStalePress() {
                // 刚替上一次补发的抬起（等）排在这次按下后面：这次按下也挪到它们后面补发，应用才按顺序收到。这次不再看长按
                if !delivered() { EventSynth.repost(ev) }
                return nil
            }
            guard PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)).enabled else { return pass }
            if type == .leftMouseDown { lastPointerDown = (now, p) }
            return beginPress(ev, right: type == .rightMouseDown, delivered: delivered(), age: age) ? nil : pass
        case .leftMouseDragged, .rightMouseDragged:
            guard var pr = press, pr.phase != .passing, pr.right == (type == .rightMouseDragged) else { return pass }
            let moved = hypot(p.x - pr.start.x, p.y - pr.start.y)
            let tolerance = CGFloat(Settings.shared.moveTolerance)
            if moved > pr.reach { pr.reach = moved; press = pr }
            if pr.phase == .watching {
                if moved > tolerance { press = nil }   // 是拖动 / 选字：应用一直跟着，不用再等长按
                return pass
            }
            if pr.phase == .discarded { return nil }
            if !delivered() { pr.hold(ev) }
            press = pr
            // 应用已经收到按下的（内容区）：还没开始说话（正在看是不是输入框）就挪开，和扣着时一样按拖动算
            let cancelReach = pr.downDelivered && !pr.started ? tolerance : Self.ownedCancelReach(heldFor: now - pr.ownedAt)
            if pr.phase == .pending, moved > tolerance {
                Log.diag("\(pr.source.rawValue) 按下后移动 \(Int(moved))pt → 当作拖动交还应用")
                releasePress()   // 是拖动：按下与途经的拖动原样补发
            } else if pr.phase == .owned, moved > cancelReach {
                if pr.right {
                    // 右键（触控板双指按下）按住后滑开 = 取消 AI。不把右键按下 + 拖动补发给应用：那会弹出右键菜单，松手还可能点中菜单项
                    Log.info("\(pr.source.rawValue) 右键按住后滑开 → 取消，这次按下不交还应用")
                    discardPress()
                } else {
                    Log.info("\(pr.source.rawValue) 长按后移动 → 取消，转回拖动")
                    releasePress()   // 例如按住标题栏后想拖窗口
                }
            }
            return nil
        case .leftMouseUp, .rightMouseUp:
            // 记下点按：「点一下再按住」= AI
            if type == .leftMouseUp {
                if let d = lastPointerDown, now - d.time < 0.35, hypot(p.x - d.point.x, p.y - d.point.y) < 24 {
                    lastTap = (now, d.point, Int(ev.getIntegerValueField(.mouseEventClickState)))
                }
                lastPointerDown = nil
            }
            guard var pr = press, pr.right == (type == .rightMouseUp) else { return pass }
            switch pr.phase {
            case .watching, .passing:
                press = nil
                return pass
            case .discarded:
                press = nil
                return nil
            case .pending:
                if !delivered() { pr.hold(ev) }
                pr.ended = true
                press = pr
                releasePress()   // 只是点按：补发按下 + 抬起
                return nil
            case .owned:
                if holdsByFinger() { return nil }   // 按键弹起了，手指还在板上：接着听
                ownedPressEnded(delivered() ? nil : ev, at: p)
                return nil
            }
        default:
            return pass
        }
    }

    /// 接管后指针挪多远算「滑开取消」。刚接管那一会儿 48pt 就算（按住标题栏其实是想拖窗口、按错了马上划走）；
    /// 已经在说话了就要明显划开才算：按着触控板说十来秒，手指稍微一滚指针就能漂出 48pt，松手时更容易带一下
    /// （实测两次说了 14 / 23 个字，松手前被当成「长按后移动」取消，字全丢了）
    static func ownedCancelReach(heldFor t: TimeInterval) -> CGFloat { t < 1.2 ? 48 : 160 }

    /// 新的按下来了，上一次却没收到抬起（抬起事件丢了）：当作已抬起收尾。
    /// 不能把旧的按下原样补发给应用：没有配对的抬起，应用会以为一直按着（终端里随指针拖选文字）
    /// 返回 true：替上一次给应用补发了事件（排在正在处理的这次按下后面，调用方要把这次按下也挪到它们后面）
    private func finishStalePress() -> Bool {
        guard let pr = press else { return false }
        let at = pr.events.last?.location ?? pr.start
        let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                         mouseCursorPosition: at, mouseButton: pr.right ? .right : .left)
        Log.diag("\(pr.source.rawValue) 新的按下到来，上一次没收到抬起（\(pr.phase)）→ 按抬起收尾")
        var posted = false
        switch pr.phase {
        case .owned:
            // 还在看是不是输入框的这次就此作废（结果回来时已经对不上）：应用收到过按下的，补上抬起
            if pr.probing { touchActive = false }
            posted = pr.probing ? completeDeliveredClick(pr, up: up) : ownedPressEnded(up, at: at)
        case .pending:
            if let up { press?.events.append(up) }
            press?.ended = true
            releasePress()   // 补成完整的一次点按
            posted = true
        case .passing:
            if let up { passThroughForSynthetic(at: at); EventSynth.repost(up); posted = true }   // 应用已收到按下：补上抬起
        case .watching, .discarded:
            break   // 应用自己收着那次按下 / 应用什么都没收到，不用补
        }
        press = nil
        return posted
    }

    /// 接管中的按下抬起了。返回 true：替应用补发了抬起
    @discardableResult
    private func ownedPressEnded(_ up: CGEvent?, at p: CGPoint) -> Bool {
        guard var pr = press, pr.phase == .owned else { return false }
        if pr.probing {   // 还在判断是不是输入框：结果回来再处理
            if let up { pr.events.append(up.copy() ?? up) }
            pr.ended = true
            press = pr
            return false
        }
        press = nil
        touchActive = false
        let posted = completeDeliveredClick(pr, up: up)
        if pr.started { delegate?.touchLayerLongPressEnded(at: p) }
        return posted
    }

    /// 应用收到过按下的这次（内容区没扣住的按下）就此结束、余下的不再交给应用：替它补一个抬起，落在按下处
    /// （应用那边就是在那儿点了一下，输入框就此点进去，光标落在按下处）。抬起已经从旁边直接到了应用的不补。返回是否补发了
    @discardableResult
    private func completeDeliveredClick(_ pr: PointerPress, up: CGEvent?) -> Bool {
        guard pr.downDelivered, !upPassedBy(pr),
              let u = up?.copy() ?? CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pr.start, mouseButton: .left)
        else { return false }
        u.type = pr.right ? .rightMouseUp : .leftMouseUp
        u.location = pr.start
        passThroughForSynthetic(at: pr.start)
        EventSynth.repost(u)
        return true
    }

    /// 兜底：接管期间轮询硬件按键状态。抬起事件偶尔到不了这里（实测：交给输入法语音时），否则要再点一下才结束
    private func watchRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let pr = self.press, pr.id == id, pr.phase == .owned, !pr.ended else { return }
            // 触控板只有一个物理按键，双指按下是驱动转成的右键：左右任一按着都算没松开
            if self.hardwareButtonDown() {
                if !pr.buttonSeen { self.press?.buttonSeen = true }
                self.watchRelease(id, sawDown: true); return
            }
            // 没见过按下状态（例如随航的笔不经硬件状态）就不判断；松开要连续两次才算
            guard sawDown, upPolls >= 1 else { self.watchRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            if self.holdsByFinger() { self.watchRelease(id, sawDown: true, upPolls: upPolls); return }
            let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
            Log.info(pr.heldByFinger ? "触控板上的手指抬起或滑开了 → 结束" : "\(pr.source.rawValue) 没收到抬起事件，但按键已松开 → 按抬起处理")
            let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: p, mouseButton: pr.right ? .right : .left)
            self.ownedPressEnded(up, at: p)
        }
    }

    /// 触控板按住说话中按键弹起了：按久了手指一松劲，压力不够按键就会弹起，手指却还搭在板上。
    /// 按住超过 4 秒、接管时碰着板的手指都还在 → 不算松手，接着听；抬手或手指滑开（指针移出 40pt）才结束。
    /// 刚按下不久就松开的照旧当松手（很快松开 = 说完自动结束；短指令说完就松）
    private func holdsByFinger() -> Bool {
        guard var pr = press, pr.phase == .owned, pr.started, pr.source == .trackpad,
              holdSessionActive?() == true, TrackpadContacts.shared.stillTouching(pr.fingers) else { return false }
        let at = NSEvent.mouseLocation
        if pr.heldByFinger { return hypot(at.x - pr.heldAt.x, at.y - pr.heldAt.y) <= 40 }
        guard ProcessInfo.processInfo.systemUptime - pr.ownedAt >= 4 else { return false }
        pr.heldByFinger = true
        pr.heldAt = at
        press = pr
        Log.info("触控板按键弹起了，手指还在板上 → 接着听，抬手或滑开才结束")
        return true
    }

    private func beginPress(_ ev: CGEvent, right: Bool, delivered: Bool, age: TimeInterval) -> Bool {
        guard running, Settings.shared.enabled else { return false }
        // 带修饰键的点击（⌘ 点、⇧ 点、⌃ 点 = 右键…）照常
        guard ev.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]).isEmpty else { return false }
        let p = ev.location
        let now = ProcessInfo.processInfo.systemUptime
        let hit = testPointerHit?(p) ?? pointerHit(at: p, target: pid_t(ev.getIntegerValueField(.eventTargetUnixProcessID)))
        let ai = right ? Settings.shared.aiGestureTwoFinger
            : Settings.shared.aiGestureTapHold && (lastTap.map { now - $0.time < 0.45 && hypot($0.point.x - p.x, $0.point.y - p.y) < 60 } ?? false)
        guard let action = pressAction(hit, at: p, ai: ai, right: right), let down = ev.copy() else {
            Log.diag("\(right ? "右键" : "左键")按下 (\(Int(p.x)),\(Int(p.y))) 不接管：\(hit)")
            return false
        }
        // 窗口内容区：不扣住，按下直接交给应用，只在旁边看是不是长按（见本节开头）
        var watch = false
        if case .textField = action, contentPressNeedsHold?(p) != true { watch = true }
        // 主线程没空时已经放行了：要扣住才行的（标题栏、桌面、AI、选着字的输入框）这次就当普通点按
        if delivered, !watch { return false }
        pressSeq += 1
        let id = pressSeq
        var pr = PointerPress(id: id, source: PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)), right: right,
                              start: p, hit: hit, ai: ai, events: watch ? [] : [down], downStamp: ev.timestamp)
        if watch { pr.phase = .watching; pr.downDelivered = true }
        press = pr
        pointerActivity()   // 扣住的事件到不了被动监听：这里同样让触控层切穿透
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delivered ? 0.05 : 0, Settings.shared.longPressDuration - age)) { [weak self] in self?.pressTimerFired(id) }
        let intent: PressIntent
        switch action {
        case .ai: intent = .ai
        case .voice: intent = .command
        case .textField: intent = .text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
            self?.pressIntentFired(id, intent)
        }
        return !watch
    }

    /// 按下停了一小会儿还没动、没松：多半要成为长按，让上层先准备着（看是不是输入框、先开麦克风）
    private func pressIntentFired(_ id: Int, _ intent: PressIntent) {
        guard let pr = press, pr.id == id, pr.phase == .pending || pr.phase == .watching, !pr.ended, !endedUnseen(pr) else { return }
        // 已经在慢慢挪了（还没挪出长按的容差）：多半是要拖 / 选字，不为它提前去问应用、开麦克风
        guard pr.reach <= Self.intentReach else { return }
        onPressIntent?(pr.start, intent)
    }
    /// 按下后挪出这么远，就不算「按着没动」
    static let intentReach: CGFloat = 4

    private func pressAction(_ hit: PointerHit, at p: CGPoint, ai: Bool, right: Bool) -> PressAction? {
        if case .other = hit { return nil }
        if ai { return .ai }
        if right { return nil }
        switch hit {
        case .desktop:
            return Settings.shared.desktopEnabled ? .voice(.desktop) : nil
        case .window(let wid):
            if Settings.shared.headerEnabled, let info = headerInfos[wid], info.headerRect.contains(p) { return .voice(windowContext(info)) }
            // 内容区与手指一致：需开启「在所有窗口上方识别」与「长按输入框直接语音输入」
            let s = Settings.shared
            return s.fullscreenGestures && s.voiceTypingEnabled && s.voiceTypingLongPress && overlayContentLongPress != nil ? .textField : nil
        case .other:
            return nil
        }
    }

    /// 按住不动到长按时长：本工具接管
    private func pressTimerFired(_ id: Int) {
        guard var pr = press, pr.id == id, pr.phase == .pending || pr.phase == .watching else { return }
        if pr.phase == .pending, !gate.claim(id) { settleTaken(); return }
        let watching = pr.phase == .watching
        // 其实早松手了（抬起没经过本 tap）：不是长按，交还成一次点按（应用自己收着的就不用管了）
        if endedUnseen(pr) { if watching { press = nil } else { releasePress() }; return }
        let p = pr.start
        guard let action = pressAction(pr.hit, at: p, ai: pr.ai, right: pr.right) else {
            if watching { press = nil } else { releasePress() }
            return
        }
        // 应用已经收到按下：只有输入框能这样接管（标题栏、桌面要在按下时就扣住；设置刚好改了之类的）
        if watching { guard case .textField = action else { press = nil; return } }
        pr.phase = .owned
        pr.ownedAt = ProcessInfo.processInfo.systemUptime
        if pr.source == .trackpad {
            pr.fingers = TrackpadContacts.shared.fingersNow() ?? []
            Log.diag("触控板长按：接管时 \(pr.fingers.count) 根手指碰着板\(pr.fingers.isEmpty ? "（拿不到手指数据，按键弹起就算松手）" : "")")
        }
        touchActive = true
        touchSince = ProcessInfo.processInfo.systemUptime
        touchDown(at: p)
        switch action {
        case .ai:
            pr.started = true
            press = pr
            lastTap = nil
            let how = !pr.right ? "点一下再按住" : pr.source == .trackpad ? "双指按下不放" : "右键按住"
            Log.info("AI 手势：\(pr.source.rawValue) \(how) (\(Int(p.x)),\(Int(p.y)))")
            delegate?.touchLayerAIBegan(at: p)
        case .voice(let context):
            pr.started = true
            press = pr
            Log.info("\(pr.source.rawValue) 长按 (\(Int(p.x)),\(Int(p.y))) → \(context.kind == .desktop ? "桌面" : "标题栏")")
            delegate?.touchLayerLongPressBegan(at: p, context: context)
        case .textField:
            pr.probing = true
            press = pr
            let handled = overlayContentLongPress?(p) { [weak self] isText in self?.textProbeAnswered(id, isText) } ?? false
            if !handled { press?.probing = false; releasePress() }
        }
        if let pr = press, pr.id == id, pr.phase == .owned { watchRelease(id) }
    }

    private func textProbeAnswered(_ id: Int, _ isText: Bool) {
        guard var pr = press, pr.id == id, pr.probing else {
            if isText { delegate?.touchLayerLongPressCancelled() }   // 这次按下已交还给应用：刚开始的听写作废
            return
        }
        pr.probing = false
        guard isText else {
            Log.diag("\(pr.source.rawValue) 长按处不是输入框 → 交还应用")
            press = pr
            releasePress()   // 不是输入框：原样交还给应用
            return
        }
        Log.info("\(pr.source.rawValue) 长按输入框 → 语音输入")
        pr.started = true
        if pr.ended {
            press = nil
            touchActive = false
            // 等结果时已经松手（抬起扣着）：应用收到过按下的，把抬起交给它
            completeDeliveredClick(pr, up: pr.events.last { $0.type == .leftMouseUp || $0.type == .rightMouseUp })
            delegate?.touchLayerLongPressEnded(at: pr.events.last?.location ?? pr.start)
        } else {
            press = pr
        }
    }

    /// 把这次按下交还给应用：扣住的事件按原顺序补发（含已发生的抬起），之后的直接放行
    private func releasePress() {
        guard var pr = press, pr.phase == .pending || pr.phase == .owned else { return }
        if pr.phase == .pending, !gate.claim(pr.id) { settleTaken(); return }
        if pr.heldByFinger { discardPress(); press = nil; return }   // 按键早已弹起：再补发按下，应用会以为一直按着
        if pr.phase == .owned {
            touchActive = false
            if pr.started { delegate?.touchLayerLongPressCancelled() }
        }
        // 抬起已经发生，只是没经过本 tap（主线程忙时 tap 超时被系统停用，抬起被直接放行给了应用）：
        // 只补发按下，应用会一直等抬起（Safari 地址栏就此卡在跟踪鼠标里、打不了字）→ 补成完整的一次
        if endedUnseen(pr) {
            // 应用收到过按下、抬起也从旁边直接到了应用的，不用再补
            if !(pr.downDelivered && upPassedBy(pr)),
               let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                                mouseCursorPosition: pr.events.last?.location ?? pr.start, mouseButton: pr.right ? .right : .left) {
                Log.info("\(pr.source.rawValue) 的抬起没经过本工具（被系统放行或丢掉了，按键已松开）→ 交还时一并补上抬起")
                pr.events.append(up)
                pr.ended = true
            } else if pr.downDelivered {
                pr.ended = true
            }
        }
        if !pr.events.isEmpty {   // 应用收到过按下的，可能一个也没扣下
            passThroughForSynthetic(at: pr.events.first?.location ?? pr.start)
            pr.events.forEach { EventSynth.repost($0) }
        }
        pr.events = []
        pr.phase = .passing
        pr.started = false
        pr.probing = false
        press = pr.ended ? nil : pr
    }

    /// 取消接管中的按下且不交还应用：扣住的事件丢掉，余下的拖动与抬起也吞掉（应用从头到尾没见过这次按下；
    /// 内容区没扣住、应用收到过按下的，替它补上抬起就此了结）
    private func discardPress() {
        guard var pr = press, pr.phase == .owned else { return }
        touchActive = false
        if pr.started { delegate?.touchLayerLongPressCancelled() }
        completeDeliveredClick(pr, up: nil)
        pr.events = []
        pr.phase = .discarded
        pr.started = false
        pr.probing = false
        press = pr.ended ? nil : pr
    }

    /// 按下点下面是什么。事件里带着系统算好的接收进程（已越过点不中的透明层）：优先找该进程在此处的窗口；
    /// 落在本工具的触控层上（还没切穿透）时才按窗口层级自己推断
    private func pointerHit(at p: CGPoint, target: pid_t) -> PointerHit {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return .other("读不到窗口列表") }
        let me = getpid()
        let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
        var hits: [HitWindow] = []   // 包含该点的窗口，前 → 后
        for d in list {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let b = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
            guard b.contains(p) else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let layer = d[kCGWindowLayer as String] as? Int ?? 0
            if layer >= cursorLevel { continue }   // 指针本身
            // 本工具的触控层、点不中的提示窗，和透明窗口里没画东西的地方：点击穿到下面的应用。
            // 右上角胶囊架那条窗口和屏幕一样宽、贴着菜单栏下沿，只按窗口范围算的话，各窗口的标题栏（Safari 的工具栏）整条都被它挡住
            let surface = pid == me && NSApp.window(withWindowNumber: Int(id)).map { w in
                w is TouchSurface || w.ignoresMouseEvents || (w as? PointerContentWindow)?.contentHit.map { !$0(p) } == true
            } == true
            hits.append(HitWindow(id: id, pid: pid, owner: d[kCGWindowOwnerName as String] as? String ?? "?", layer: layer, bounds: b, mySurface: surface))
        }
        return PointerHit.classify(at: p, target: target, me: me, hits: hits, screens: NSScreen.screens.map { ScreenGeometry.toCG($0.frame) })
    }

    // MARK: 手势回调

    /// 全屏层在 p 处认成的窗口（最前面包含该点的窗口；nil = 桌面）
    private func overlayWindow(at p: CGPoint) -> HeaderWindowInfo? {
        lastZOrder.compactMap { headerInfos[$0] }.first { $0.bounds.contains(p) }
    }

    /// 调试：全屏层在 p 处的判断结果（不触发任何操作）
    func debugOverlayHit(at p: CGPoint) -> String {
        guard let w = overlayWindow(at: p) else { return "无窗口→桌面" }
        return "\(w.ownerName)#\(w.windowID)\(w.isFullScreenContent ? "（全屏）" : w.fullScreenWindow != nil ? "（全屏标题栏）" : "") 窗口\(Int(w.bounds.minX)),\(Int(w.bounds.minY)) \(Int(w.bounds.width))x\(Int(w.bounds.height)) Header高\(Int(w.headerHeight)) \(w.headerRect.contains(p) ? "命中Header" : "内容区")"
    }

    private func header(of surface: TouchSurface?) -> HeaderWindowInfo? {
        guard let wid = surface?.headerWindowID else { return nil }
        return headerInfos[wid]
    }

    func tap(at p: CGPoint, surface: TouchSurface?) {
        let now = ProcessInfo.processInfo.systemUptime
        var count = 1
        if let lt = lastTap, now - lt.time < NSEvent.doubleClickInterval, hypot(lt.point.x - p.x, lt.point.y - p.y) < 24 {
            count = min(lt.count + 1, 3)
        }
        // 正在输入的输入框里：单指双击 = 回车（第一下照常点击定位光标，第二下发送回车）
        let inFocusedField = surface?.isOverlay == true && Settings.shared.doubleTapEnter
            && workspaceHit?(p) != true
            && (FocusTracker.shared.current?.frame.insetBy(dx: -10, dy: -10).contains(p) ?? false)
        if inFocusedField, count == 2 {
            lastTap = nil
            Log.info("输入框内双击 → 回车")
            NSSound(named: "Tink")?.play()
            SystemActions.sendChord(keyCode: 36, flags: [])
            return
        }
        lastTap = (now, p, count)
        let cursor = currentCursor()
        passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.leftMouseDown, at: p, clickState: Int64(count))
        EventSynth.post(.leftMouseUp, at: p, clickState: Int64(count))
        // 把 Mac 指针放回原处（触摸不应搬走鼠标）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        // 轻点后尽快恢复接收：接住双击的第二下，以及紧接着的三指手势。
        // 桌面层、标题栏触控条也一样：之前只有全屏层这样，点在桌面层上时要过 0.35s 以上才恢复，
        // 第二下落空（直接到了访达桌面上），双击文件夹打不开
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, ProcessInfo.processInfo.systemUptime - self.lastPointerActivity > 0.3 else { return }
            self.setArmed(true)
        }
    }

    /// 在某点模拟一次左键单击（用于先聚焦输入框）
    func forwardClick(at p: CGPoint) {
        let cursor = currentCursor()
        passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.leftMouseDown, at: p)
        EventSynth.post(.leftMouseUp, at: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        rearmSoonAfterGesture()
    }

    /// 全屏层上这次一指拖动按标题栏 / 桌面的方式处理（拖窗口、鼠标拖拽），不当滚动
    private var overlayPanAsDrag = false

    /// 全屏层上这一点下面没有任何普通窗口（只有桌面图标、墙纸）。程序坞、菜单栏、控制中心在全屏层之上，触摸落不到这里，不用管
    private func isDesktop(at p: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = getpid()
        for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            if CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0).contains(p) { return false }
        }
        return true
    }

    /// 这一点是不是访达窗口里的一个条目（图标视图里的图标或它下面的文件名；安装包窗口也是）。
    /// 是的话一指拖动就直接拖它（拖文件、把应用拖进「应用程序」），在空白处才滚动。
    /// 实测命中：图标 → AXImage（标题是文件名）；文件名 → AXGroup（父元素是图标视图 AXList）；空白 → AXList/AXCollectionList
    private func finderItem(at p: CGPoint) -> Bool {
        guard let info = overlayWindow(at: p), info.bundleID == "com.apple.finder" else { return false }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AX.app(info.pid), Float(p.x), Float(p.y), &hit) == .success, let el = hit else { return false }
        switch el.role {
        case kAXImageRole:
            return true
        case kAXGroupRole:
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let par = parent,
                  CFGetTypeID(par) == AXUIElementGetTypeID() else { return false }
            return (par as! AXUIElement).role == kAXListRole
        default:
            return false
        }
    }

    // MARK: 本工具浮窗在全屏层下面：落在上面的手势转成鼠标操作交给它们
    // 回答卡片、麦克风按钮放在全屏层下面（三指有手指落在它们上面也能凑齐，见 AnswerWindow 的层级说明），
    // 全屏层接住落在它们上面的触摸：轻点 → 点击（tap 照常），正文上滑动 → 滚动，卡片顶部滑动 → 拖动卡片，
    // 长按 → 按住鼠标（「按住说话」按钮），按住后拖动 → 拖选文字

    /// 主窗口内的长按（包括按住练习和预览）只能交给窗口本身。
    /// 指针路径已有 PointerHit.classify 的本进程过滤，随航的全屏触控层在此单独判断。
    var workspaceHit: ((CGPoint) -> Bool)?
    private enum OwnHit { case cardHeader, cardBody, micButton, workspace }

    private func ownWindowHit(at p: CGPoint) -> OwnHit? {
        if let onHeader = AnswerPanel.shared.cardHit(at: p) { return onHeader ? .cardHeader : .cardBody }
        if let f = MicBubble.shared.frameCG, f.contains(p) { return .micButton }
        if workspaceHit?(p) == true { return .workspace }
        return nil
    }

    /// 长按在本工具浮窗上：鼠标按着，记最后位置
    private var ownHold: CGPoint?
    /// 正在拖卡片（全屏层直接挪卡片窗口）
    private var ownCardDrag = false
    /// 正在按住卡片上的按钮（全屏层直接驱动按钮的按住 / 松手）
    private var ownButtonHold = false

    private func releaseOwnHold(at p: CGPoint? = nil) {
        guard let h = ownHold else { return }
        ownHold = nil
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseUp, at: p ?? h)
        CursorHider.markMayBeRevealed()
        rearmSoonAfterGesture()
    }

    func panBegan(at p: CGPoint, surface: TouchSurface?) {
        if surface?.isOverlay == true, let own = ownWindowHit(at: p) {
            if own == .cardHeader {
                if AnswerPanel.shared.touchDragBegan(at: p) {
                    ownCardDrag = true
                    touchActive = true
                    Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在回答卡片顶部 → 拖动卡片")
                }
            } else {
                overlayScrollBegin(at: p)   // 卡片正文 / 麦克风按钮：滚动（卡片正文跟着滚）
            }
            return
        }
        if surface?.isOverlay == true {
            // 同一个拖动手势，不该因为手指落在全屏层还是标题栏 / 桌面层上而效果不同（那由全屏层此刻有没有让开决定，用户看不出来）：
            // 按手指下面是什么来定——标题栏拖窗口、桌面拖图标 / 框选，窗口内容才滚动
            // 只认普通窗口的标题栏（直接用 AX 挪窗口，不发鼠标事件）。全屏窗口的标题栏不碰：
            // 模拟鼠标拖它会触发系统的「拖动全屏窗口」，系统当场取消这次触摸，之后好几分钟随航的触摸都到不了本工具（实测）
            if let info = overlayWindow(at: p), info.headerRect.contains(p), info.fullScreenWindow == nil, !info.isFullScreenContent {
                overlayPanAsDrag = true
                touchActive = true
                dragWindow = (info, p, info.bounds.origin)
                Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在\(info.ownerName)的标题栏上 → 拖窗口")
                return
            }
            if isDesktop(at: p) || finderItem(at: p) {
                overlayPanAsDrag = true
                touchActive = true
                passThroughForSynthetic(at: p)
                EventSynth.post(.leftMouseDown, at: p)
                Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在\(isDesktop(at: p) ? "桌面" : "访达的图标")上 → 鼠标拖拽")
                return
            }
            overlayScrollBegin(at: p)
            return
        }
        touchActive = true
        // 全屏窗口的标题栏不能挪：和桌面一样转成鼠标拖拽，往下拖由系统退出全屏
        if let info = header(of: surface), info.fullScreenWindow == nil {
            // 标题栏拖动：直接用 AX 移动窗口，不依赖合成事件
            dragWindow = (info, p, info.bounds.origin)
            return
        }
        // 桌面：转成鼠标拖拽（框选 / 拖动图标）
        passThroughForSynthetic(at: p)
        EventSynth.post(.leftMouseDown, at: p)
    }

    func panMoved(to p: CGPoint, surface: TouchSurface?) {
        if ownCardDrag { AnswerPanel.shared.touchDragMoved(to: p); return }
        if surface?.isOverlay == true, !overlayPanAsDrag { overlayScroll(centroid: p); return }
        if let dw = dragWindow {
            let origin = CGPoint(x: dw.origin.x + p.x - dw.start.x, y: dw.origin.y + p.y - dw.start.y)
            var info = dw.info
            info.bounds.origin = origin
            headerSurfaces[info.windowID]?.setFrameCG(info.headerRect)
            headerInfos[info.windowID] = info
            requestMove(info, to: origin)
            return
        }
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseDragged, at: p)
    }

    func panEnded(at p: CGPoint, surface: TouchSurface?) {
        if ownCardDrag {
            ownCardDrag = false
            touchActive = false
            AnswerPanel.shared.touchDragMoved(to: p)
            AnswerPanel.shared.touchDragEnded()
            return
        }
        if surface?.isOverlay == true {
            if !overlayPanAsDrag { overlayScrollEnd(); return }
            overlayPanAsDrag = false
        }
        defer { touchActive = false }
        if let dw = dragWindow {
            let origin = CGPoint(x: dw.origin.x + p.x - dw.start.x, y: dw.origin.y + p.y - dw.start.y)
            requestMove(dw.info, to: origin)
            dragWindow = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.pollHeaders(force: true) }
            rearmSoonAfterGesture()
            return
        }
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseUp, at: p)
        rearmSoonAfterGesture()   // 拖完马上能再拖 / 再点
        // 松手放下时系统会把指针显示出来（实测拖动过程中不露，只在放下那一下露出），放下后不会再藏回去：
        // 紧接着多确认几次隐藏，尽量在它露出来时马上藏回去；下一次触摸时也再确认
        CursorHider.markMayBeRevealed()
        for d in [0.05, 0.12, 0.2, 0.3, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { CursorHider.reassert() } }
    }

    private func requestMove(_ info: HeaderWindowInfo, to origin: CGPoint) {
        guard let el = info.element else { return }
        pendingMove = origin
        guard !moveInFlight else { return }
        moveInFlight = true
        axQueue.async { [weak self] in
            while true {
                var target: CGPoint?
                DispatchQueue.main.sync { target = self?.pendingMove; self?.pendingMove = nil }
                guard let t = target else { break }
                el.setPosition(t)
            }
            DispatchQueue.main.async { self?.moveInFlight = false }
        }
    }

    func longPressBegan(at p: CGPoint, surface: TouchSurface?, ai: Bool = false) {
        guard let surface else { return }
        let own = ownWindowHit(at: p)
        if own == .workspace && !surface.isOverlay { return }
        // AI 手势：双指长按，或点一下后马上在附近长按
        let tapHold = Settings.shared.aiGestureTapHold && !ai
            && (lastTap.map { touchSince - $0.time < 0.45 && hypot($0.point.x - p.x, $0.point.y - p.y) < 60 } ?? false)
        if (ai || tapHold) && own != .workspace {
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            longPressSurface = surface
            longPressStart = p
            lastTap = nil
            Log.info("AI 手势：\(ai ? "双指长按" : "点一下再长按") (\(Int(p.x)),\(Int(p.y)))")
            delegate?.touchLayerAIBegan(at: p)
            return
        }
        if surface.isOverlay, own != nil, AnswerPanel.shared.touchHoldBegan(at: p) {
            ownButtonHold = true
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) 在回答卡片的按钮上 → 按住按钮")
            return
        }
        if surface.isOverlay, own != nil {
            passThroughForSynthetic(at: p)
            CGWarpMouseCursorPosition(p)
            EventSynth.post(.leftMouseDown, at: p)
            ownHold = p
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) 在本工具的浮窗上 → 按住鼠标")
            return
        }
        let context: VoiceContext
        if surface.isOverlay {
            // 判断手指下面是什么：最前面包含该点的窗口
            let front = overlayWindow(at: p)
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) → \(debugOverlayHit(at: p))")
            if let info = front {
                if info.headerRect.contains(p), let t = info.target {
                    context = .window(t)
                } else if let handler = overlayContentLongPress, handler(p, { [weak self] isText in
                    guard let self else { return }
                    if isText { self.contentHold = nil } else { self.contentHoldNotText() }
                }) {
                    touchActive = true; touchSince = ProcessInfo.processInfo.systemUptime
                    longPressSurface = surface; longPressStart = p
                    contentHold = ContentHold(start: p, last: p)
                    return
                } else {
                    // 内容区（不做输入框语音输入时）：长按后拖动 = 拖拽，不动就松手 = 右键
                    touchActive = true; touchSince = ProcessInfo.processInfo.systemUptime
                    contentHold = ContentHold(start: p, last: p, notText: true)
                    return
                }
            } else {
                guard Settings.shared.desktopEnabled else { return }
                context = .desktop
            }
        } else if surface.isDesktop {
            guard Settings.shared.desktopEnabled else { return }
            context = .desktop
        } else if let info = header(of: surface) {
            context = windowContext(info)
        } else { return }
        touchActive = true
        touchSince = ProcessInfo.processInfo.systemUptime
        longPressSurface = surface
        longPressStart = p
        delegate?.touchLayerLongPressBegan(at: p, context: context)
    }

    private func windowContext(_ info: HeaderWindowInfo) -> VoiceContext {
        if let t = info.target { return .window(t) }
        // 没有 AX 元素（多半缺辅助功能权限）：仍触发，但只能执行应用级指令
        return .window(WindowTarget(element: AX.app(info.pid), pid: info.pid, windowID: info.fullScreenWindow?.id ?? info.windowID,
                                    frame: info.fullScreenWindow?.frame ?? info.bounds, appName: info.ownerName, bundleID: info.bundleID,
                                    isFullScreen: info.fullScreenWindow != nil))
    }

    // MARK: 内容区长按：拖动 = 拖拽，不动松手 = 右键
    // 像 iPad 一样「按住拿起来再拖」：在访达窗口里拖文件、把安装包里的应用拖进「应用程序」、拖图片……
    // 一指直接滑动在窗口内容上是滚动，没有别的手势能拖东西（原生随航的手指也拖不了，只有 Pencil 可以）

    private struct ContentHold {
        var start: CGPoint
        var last: CGPoint
        /// 已确认不是输入框（是输入框就走语音输入，不会到这里）
        var notText = false
        var dragging = false
        /// 手指已经抬起，等输入框判定结果出来再补右键
        var ended = false
    }
    private var contentHold: ContentHold?

    /// 输入框判定：不是输入框
    private func contentHoldNotText() {
        guard var h = contentHold else { return }
        longPressSurface = nil   // 没有语音会话，抬手时不用通知协调器
        h.notText = true
        contentHold = h
        if h.ended { finishContentHold(at: h.last) }
        else if hypot(h.last.x - h.start.x, h.last.y - h.start.y) > 8 { contentHoldMoved(to: h.last) }
    }

    /// 返回 true：这次移动由内容区长按处理了
    @discardableResult
    private func contentHoldMoved(to p: CGPoint) -> Bool {
        guard var h = contentHold else { return false }
        h.last = p
        contentHold = h
        guard h.notText else { return true }   // 还在判定是不是输入框
        if !h.dragging {
            guard hypot(p.x - h.start.x, p.y - h.start.y) > 8 else { return true }
            // 在长按的起点按下（拿起那里的东西），再拖到手指当前位置
            passThroughForSynthetic(at: h.start)
            CGWarpMouseCursorPosition(h.start)
            EventSynth.post(.leftMouseDown, at: h.start)
            h.dragging = true
            contentHold = h
            Log.info("内容区长按后拖动 (\(Int(h.start.x)),\(Int(h.start.y))) → 鼠标拖拽")
        }
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseDragged, at: p)
        return true
    }

    /// 手指抬起：拖着的就放下；没动过的补一次右键
    private func finishContentHold(at p: CGPoint) {
        guard let h = contentHold else { return }
        guard h.notText else {
            var e = h; e.ended = true; e.last = p; contentHold = e   // 等判定结果
            return
        }
        contentHold = nil
        touchActive = false
        if h.dragging {
            lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            EventSynth.post(.leftMouseUp, at: p)
            CursorHider.markMayBeRevealed()
            for d in [0.05, 0.12, 0.2, 0.3, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { CursorHider.reassert() } }
            rearmSoonAfterGesture()
        } else {
            forwardRightClick(at: h.start)
        }
    }

    func longPressMoved(to p: CGPoint, from start: CGPoint, surface: TouchSurface?) {
        if ownButtonHold { AnswerPanel.shared.touchHoldMoved(to: p); return }
        if ownHold != nil {
            ownHold = p
            lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            EventSynth.post(.leftMouseDragged, at: p)
            return
        }
        if contentHold != nil, contentHoldMoved(to: p) { return }
        // 长按后手指明显移动：取消语音（可能是想拖动）
        if hypot(p.x - start.x, p.y - start.y) > 48, longPressSurface != nil {
            longPressSurface = nil
            touchActive = false
            delegate?.touchLayerLongPressCancelled()
        }
    }

    func longPressEnded(at p: CGPoint, surface: TouchSurface?) {
        if ownButtonHold { ownButtonHold = false; touchActive = false; AnswerPanel.shared.touchHoldEnded(at: p); return }
        if ownHold != nil { releaseOwnHold(at: p); touchActive = false; return }
        if let h = contentHold {
            if h.notText || longPressSurface == nil { finishContentHold(at: p); return }
            // 还在判定是不是输入框就抬手了：两种结果都接住——不是输入框时补右键（contentHoldNotText），是输入框时语音输入照常结束（下面）
            var e = h; e.ended = true; e.last = p; contentHold = e
        }
        touchActive = false
        guard longPressSurface != nil else { return }
        longPressSurface = nil
        delegate?.touchLayerLongPressEnded(at: p)
    }

    func longPressCancelled(surface: TouchSurface?) {
        if ownButtonHold { ownButtonHold = false; AnswerPanel.shared.touchHoldEnded(at: currentCursor()) }
        releaseOwnHold()
        if let h = contentHold {
            contentHold = nil
            if h.dragging { EventSynth.post(.leftMouseUp, at: h.last) }   // 拖到一半被系统取消：放下，不留按着的键
        }
        touchActive = false
        guard longPressSurface != nil else { return }
        longPressSurface = nil
        delegate?.touchLayerLongPressCancelled()
    }

    /// 双指轻点 = 右键（像触控板）
    func twoFingerTap(at p: CGPoint, surface: TouchSurface?) {
        Log.info("双指轻点 (\(Int(p.x)),\(Int(p.y))) → 右键")
        forwardRightClick(at: p)
    }

    /// 在某点模拟右键
    func forwardRightClick(at p: CGPoint) {
        let cursor = currentCursor()
        passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.rightMouseDown, at: p, button: .right)
        EventSynth.post(.rightMouseUp, at: p, button: .right)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        rearmSoonAfterGesture()
    }

    /// 任意触控层落指：AI 回答卡片据此判断「点在卡片外 → 收起」
    func touchDown(at p: CGPoint) {
        if AnswerPanel.shared.hasVisibleCard { AnswerPanel.shared.handleOutsideInteraction(at: p) }
    }

    /// 长按落在应用内容区时的处理（例如输入框 → 语音输入）；返回 true 表示已接管，之后回调 done(是否输入框)
    var overlayContentLongPress: ((CGPoint, _ done: @escaping (Bool) -> Void) -> Bool)?
    /// 指针按在内容区的这一下要不要照旧扣住（true = 扣住，应用等抬起后才收到）。平时不扣、直接交给应用；
    /// 输入框里选着字、又按在这个输入框上时要扣：长按选中的字是要说话替换它（或说「删除」），按下交给应用就把选区点没了
    var contentPressNeedsHold: ((CGPoint) -> Bool)?

    // MARK: 全屏层：滚动模拟（一指/二指平移 → 触控板式连续滚动 + 惯性）

    func overlayScrollBegin(at p: CGPoint) {
        stopMomentum()   // 惯性还在滑：停住并收起事件洞
        let cursor = scrollState?.cursor ?? currentCursor()
        overlayPassUntil = .greatestFiniteMagnitude          // 滚动期间全屏层保持穿透，滚动事件才能到达应用
        passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)                           // 滚动事件发往指针下的窗口
        scrollState = ScrollState(last: p, lastTime: ProcessInfo.processInfo.systemUptime, vx: 0, vy: 0, began: false, cursor: cursor, rx: 0, ry: 0, anchor: p)
    }

    func overlayScroll(centroid p: CGPoint) {
        if scrollState == nil { overlayScrollBegin(at: p); return }
        guard var st = scrollState else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dx = p.x - st.last.x + st.rx, dy = p.y - st.last.y + st.ry
        let ix = dx.rounded(.towardZero), iy = dy.rounded(.towardZero)
        st.rx = dx - ix; st.ry = dy - iy
        let dt = max(now - st.lastTime, 0.004)
        st.vx = st.vx * 0.6 + (p.x - st.last.x) / CGFloat(dt) * 0.4
        st.vy = st.vy * 0.6 + (p.y - st.last.y) / CGFloat(dt) * 0.4
        st.last = p; st.lastTime = now
        if ix != 0 || iy != 0 {
            // 内容跟随手指：手指向下（CG y 增大）→ 内容向下
            EventSynth.scroll(dx: Int32(ix), dy: Int32(iy), at: st.anchor, phase: st.began ? 2 : 1)
            st.began = true
        }
        lastSyntheticPost = now
        scrollState = st
    }

    // MARK: 惯性滚动时的事件洞
    // 惯性滚动是一帧帧发出的滚动事件，经窗口系统投给指针下的窗口（直接投给进程实测无效）。
    // 以前惯性期间整个全屏层让开，这段时间（快滑约 1s）本工具看不见触摸；现在只在指针处开一个小洞让滚动事件过去，
    // 其余地方松手 0.25s 后就恢复接收，惯性中再碰屏幕像触控板一样停住惯性

    /// 惯性滚动期间全屏层在这一点（屏幕坐标）开着事件洞
    private var momentumHole: CGPoint?
    /// 惯性收尾（关洞、指针放回、恢复接收）；手指中途碰屏幕时提前执行
    private var momentumFinish: (() -> Void)?

    private func openMomentumHole(at p: CGPoint) -> Bool {
        var ok = false
        for s in overlaySurfaces.values {
            let o = ScreenGeometry.toCG(s.frame)
            guard o.contains(p) else { continue }
            ok = setWindowEventShape(s, hole: CGRect(x: p.x - o.minX - 4, y: p.y - o.minY - 4, width: 8, height: 8))
        }
        if ok { momentumHole = p }
        return ok
    }

    private func closeMomentumHole() {
        guard momentumHole != nil else { return }
        momentumHole = nil
        for s in overlaySurfaces.values { setWindowEventShape(s, hole: nil) }
    }

    /// 惯性滑动中手指又碰到屏幕：像触控板一样立即停住，这次触摸照常处理
    private func stopMomentum() {
        guard let t = momentumTimer else { return }
        t.invalidate(); momentumTimer = nil
        if let p = momentumHole { EventSynth.scroll(dx: 0, dy: 0, at: p, phase: 0, momentum: 3) }
        let f = momentumFinish
        momentumFinish = nil
        f?()
    }

    func overlayScrollEnd() {
        guard let st = scrollState else { return }
        if st.began { EventSynth.scroll(dx: 0, dy: 0, at: st.anchor, phase: 4) }
        var vx = st.vx, vy = st.vy
        let p = st.anchor
        let finish = { [weak self] in
            guard let self else { return }
            self.closeMomentumHole()
            CGWarpMouseCursorPosition(st.cursor)
            CursorHider.markMayBeRevealed()   // 实测 Safari 收到滚动事件会把指针显示出来
            self.scrollState = nil
            self.overlayPassUntil = ProcessInfo.processInfo.systemUptime + self.overlayNativeWindow
            self.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            self.rearmSoonAfterGesture()
        }
        guard st.began, hypot(vx, vy) > 250 else { finish(); return }
        momentumFinish = finish
        // 指针、滚动事件、事件洞都在滚动起点；开洞成功就在松手 0.25s 后恢复接收触摸（开不了就照旧整个让开到滑完）
        if openMomentumHole(at: p) {
            overlayPassUntil = ProcessInfo.processInfo.systemUptime + 0.24
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.momentumTimer != nil,
                      ProcessInfo.processInfo.systemUptime - self.lastPointerActivity > 0.3 else { return }
                self.setArmed(true)
            }
        }
        // 惯性：按 60Hz 衰减
        var first = true
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            vx *= 0.95; vy *= 0.95
            let speed = hypot(vx, vy)
            if speed < 30 {
                EventSynth.scroll(dx: 0, dy: 0, at: p, phase: 0, momentum: 3)
                t.invalidate(); self?.momentumTimer = nil
                self?.momentumFinish = nil
                finish()
                return
            }
            EventSynth.scroll(dx: Int32(vx / 60), dy: Int32(vy / 60), at: p, phase: 0, momentum: first ? 1 : 2)
            first = false
            self?.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        }
    }

    // MARK: 全屏层：捏合（原生缩放手势事件）
    private var pinchCursor: CGPoint?
    /// 捏合起点：缩放事件都在这一点发出（位置跟着手指变会带着指针移动，系统随之显示隐藏的指针）
    private var pinchAnchor: CGPoint = .zero

    func pinchBegan(at p: CGPoint) {
        stopMomentum()
        pinchCursor = currentCursor()
        overlayPassUntil = .greatestFiniteMagnitude   // 手势事件发往指针下的窗口：期间保持穿透
        passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)
        pinchAnchor = p
        EventSynth.magnify(0, at: p, phase: 1)
        Log.info("捏合开始")
    }

    func pinchChanged(by delta: Double, at p: CGPoint) {
        guard pinchCursor != nil, delta != 0 else { return }
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.magnify(delta, at: pinchAnchor, phase: 2)
    }

    func pinchEnded() {
        guard let cursor = pinchCursor else { return }
        pinchCursor = nil
        EventSynth.magnify(0, at: pinchAnchor, phase: 4)
        CGWarpMouseCursorPosition(cursor)
        overlayPassUntil = ProcessInfo.processInfo.systemUptime + overlayNativeWindow
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        rearmSoonAfterGesture()
        Log.info("捏合结束")
    }

    /// 捏合缩放一步（快捷键方式，备用）：先激活手指下的应用，再发 ⌘= / ⌘-
    func zoomStep(zoomIn: Bool, at p: CGPoint) {
        if let info = lastZOrder.compactMap({ headerInfos[$0] }).first(where: { $0.bounds.contains(p) }),
           NSWorkspace.shared.frontmostApplication?.processIdentifier != info.pid {
            NSRunningApplication(processIdentifier: info.pid)?.activate()
        }
        Log.info("捏合 → \(zoomIn ? "放大" : "缩小")")
        _ = SystemActions.sendChord(keyCode: zoomIn ? 24 : 27, flags: .maskCommand)
    }

    func swipe(_ d: SwipeDirection, fingers: Int, surface: TouchSurface?) {
        guard Settings.shared.gesturesEnabled else { return }
        delegate?.touchLayerSwipe(d, fingers: fingers)
    }

    // MARK: 诊断

    /// 输出每个普通窗口的扫描细节（AX 角色、Header 高度、顶部子元素、触控条是否紧贴其上）
    func debugDumpWindows() {
        let strips = headerSurfaces.mapValues { $0.windowNumber }
        let myPid = getpid()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
            var prev: Int?
            var lines: [String] = []
            for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
                let n = d[kCGWindowNumber as String] as? Int ?? 0
                defer { prev = n }
                guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != myPid else { continue }
                let owner = d[kCGWindowOwnerName as String] as? String ?? "?"
                let bd = d[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
                let b = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
                let wid = CGWindowID(n)
                var line = "窗口 \(owner)#\(n) \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)) 触控条=\(strips[wid].map { prev == $0 ? "紧贴其上✓" : "存在但不在正上方✗(上方是#\(prev ?? 0))" } ?? "无")"
                let app = AX.app(pid)
                if let el = app.elements(kAXWindowsAttribute).first(where: { $0.windowID == wid }) {
                    AXUIElementSetMessagingTimeout(el, 0.3)
                    let af = el.frame ?? .zero
                    let close = el.element(kAXCloseButtonAttribute)?.frame
                    let tops = el.children.compactMap { c -> String? in
                        guard let f = c.frame, f.minY - b.minY < 70 else { return nil }
                        return "\(c.role ?? "?")[\(Int(f.minY - b.minY))~\(Int(f.maxY - b.minY))]"
                    }.prefix(8).joined(separator: " ")
                    line += " | AX \(el.role ?? "?")/\(el.subrole ?? "?") 尺寸\(Int(af.width))x\(Int(af.height)) 关闭钮\(close.map { "y\(Int($0.minY - b.minY))~\(Int($0.maxY - b.minY))" } ?? "无") Header=\(Int(AX.headerHeight(of: el, frame: b))) 顶部子元素: \(tops)"
                } else {
                    line += " | AX 未找到窗口元素"
                }
                lines.append(line)
            }
            Log.info("DEBUG 窗口扫描：\n" + lines.joined(separator: "\n"))
        }
    }

    /// 调试：按真实触摸的顺序模拟一次手指轻点（触摸开始 → 轻点 → 触摸结束），落在全屏层或桌面层上
    func debugTouchTap(at p: CGPoint, onOverlay: Bool) {
        let surface = onOverlay ? overlaySurfaces.values.first : desktopSurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            self?.tap(at: p, surface: surface)
            self?.touchSequenceEnded()
        }
    }

    /// 调试：模拟一指在全屏层上拖动（全屏层会转成滚动），从 p 拖过 (dx, dy)，约 0.3s
    func debugTouchPan(from p: CGPoint, dx: CGFloat, dy: CGFloat) {
        let surface = overlaySurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        panBegan(at: p, surface: surface)
        for i in 1...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(i)) { [weak self] in
                let q = CGPoint(x: p.x + dx * CGFloat(i) / 10, y: p.y + dy * CGFloat(i) / 10)
                self?.panMoved(to: q, surface: surface)
                if i == 10 { self?.panEnded(at: q, surface: surface); self?.touchSequenceEnded() }
            }
        }
    }

    /// 调试：全屏层在 p（屏幕坐标）处开一个 2r 见方的事件洞；p 为 nil 恢复。同时让全屏层立即接收
    func debugOverlayHole(at p: CGPoint?, r: CGFloat) -> String {
        guard let s = overlaySurfaces.values.first else { return "没有全屏层" }
        let origin = ScreenGeometry.toCG(s.frame).origin
        let hole = p.map { CGRect(x: $0.x - origin.x - r, y: $0.y - origin.y - r, width: 2 * r, height: 2 * r) }
        let ok = setWindowEventShape(s, hole: hole)
        overlayPassUntil = 0
        setArmed(true)
        for o in overlaySurfaces.values { o.ignoresMouseEvents = false }
        return "设置事件形状\(ok ? "成功" : "失败") 洞=\(hole.map { "\($0)" } ?? "无")"
    }

    /// 调试：模拟在全屏层上长按 p、再拖过 (dx, dy) 后抬手（走内容区长按：输入框判定 → 拖拽 / 右键）
    func debugTouchHold(at p: CGPoint, dx: CGFloat, dy: CGFloat) {
        let surface = overlaySurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration) { [weak self] in
            self?.longPressBegan(at: p, surface: surface)
            for i in 1...12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + 0.04 * Double(i)) {
                    self?.longPressMoved(to: CGPoint(x: p.x + dx * CGFloat(i) / 12, y: p.y + dy * CGFloat(i) / 12), from: p, surface: surface)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + 0.04 * 12 + 0.2) {
                self?.longPressEnded(at: CGPoint(x: p.x + dx, y: p.y + dy), surface: surface)
                self?.touchSequenceEnded()
            }
        }
    }

    var statusSummary: String {
        "桌面层 \(desktopSurfaces.count) · 标题栏 \(headerSurfaces.count)\(overlaySurfaces.isEmpty ? "" : " · 全屏层 \(overlaySurfaces.count)（\(overlaySurfaces.values.contains { !$0.ignoresMouseEvents } ? "接收" : "穿透")）") · \(armed ? "接收触摸" : "鼠标穿透中") · 指针监听 \(tap != nil ? "全局" : "轮询")\(pressTap != nil ? " · 笔/指针长按" : "")"
    }
}
