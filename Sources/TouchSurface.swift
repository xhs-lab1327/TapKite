// TouchSurface.swift — 触控层的一块透明面板（桌面 / 标题栏 / 全屏）和它的内容视图
import Cocoa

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
