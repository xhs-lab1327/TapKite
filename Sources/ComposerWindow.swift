// ComposerWindow.swift — 字条的窗口：能成为 key、不激活本应用的透明画布
import Cocoa
import SwiftUI

/// 能成为 key 但不激活本应用（前台应用不变）：键盘和输入法的字落在这里
final class ComposerPanel: NSPanel, PointerContentWindow {
    var allowsKey = false
    /// 画布上只有字条和列表点得中（PointerContentWindow）
    var contentHit: ((CGPoint) -> Bool)?
    var onKey: ((Bool) -> Void)?
    var onShortcut: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onKey?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKey?(false)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.contains(.command), onShortcut?(event) == true { return }
        super.sendEvent(event)
    }
}

/// 面板不是 key 时第一下点击也算数（在听时点话筒结束、停着时点 ✕）
final class ComposerHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 字条的窗口：开着没有、画布在屏幕上哪一块、字条往哪边长、拖着走。算法在 ComposerPlacement，这里读屏幕、挪窗口。
/// 坐标是 CG 全局坐标
final class ComposerWindow {
    let panel = ComposerPanel()
    private let model: ComposerViewModel
    private(set) var onScreen = false
    private(set) var canvasRect: CGRect = .zero
    /// 正在拖字条：按下时鼠标在哪（NS 坐标）、画布在哪（CG）
    private var dragStart: (mouse: NSPoint, canvas: CGPoint)?

    init(model: ComposerViewModel) { self.model = model }

    /// 字条在屏幕上（在写，或者停着）
    var isOpen: Bool { onScreen && !model.leaving }
    var isDragging: Bool { dragStart != nil }

    static var still: Transaction {
        var t = Transaction()
        t.disablesAnimations = true
        return t
    }

    func show() {
        panel.allowsKey = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        SpaceGuard.ensureVisible(panel, "字条")
        onScreen = true
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    func hide() {
        panel.allowsKey = false
        panel.orderOut(nil)
        onScreen = false
    }

    /// 字条在屏幕上的外框（CG）：发出后处理中的胶囊接在这里
    var frame: CGRect? {
        guard onScreen, canvasRect.width > 0 else { return nil }
        return ComposerPlacement.card(canvas: canvasRect, growDown: model.growDown, width: model.width, height: model.cardHeight)
    }

    /// 字条不动的那条边上 44pt 高的一条（CG）：发出后处理中的胶囊接在这里
    var capsuleFrame: CGRect? { frame.map { ComposerPlacement.capsule(card: $0, growDown: model.growDown) } }

    /// 这一点（CG）是不是落在字条或它的列表上（画布其余的地方是透明的，不算）
    func contains(_ p: CGPoint) -> Bool {
        guard isOpen, let f = frame else { return false }
        return ComposerPlacement.contains(p, card: f, canvas: canvasRect, growDown: model.growDown, menuOpen: model.menu != nil)
    }

    // MARK: 拖动

    /// 拖字条上没有字和按钮的地方：整张字条（连同列表）跟着鼠标走。用屏幕上的鼠标位置算，不用手势自己的位移
    /// （窗口在跟着动，手势在窗口里的坐标会来回跳）。留在屏幕里：至少露出一截能再抓住
    func dragged(ended: Bool) {
        guard isOpen else { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        let down = model.growDown
        guard let start = dragStart else {
            // 记画布贴着字条的那一头（往下长是顶边，往上长是底边）：另一头会按屏幕裁，拖的时候高度会变
            if !ended { dragStart = (mouse, CGPoint(x: canvasRect.minX, y: down ? canvasRect.minY : canvasRect.maxY)) }
            return
        }
        var near = CGPoint(x: start.canvas.x + (mouse.x - start.mouse.x), y: start.canvas.y - (mouse.y - start.mouse.y))
        let m = ComposerMetrics.self
        if let screen = ScreenGeometry.screen(containing: ScreenGeometry.toCG(mouse)) ?? NSScreen.main {
            near = ComposerPlacement.clampDrag(near, growDown: down, width: model.width, height: model.cardHeight,
                                               visible: ScreenGeometry.visibleFrameCG(screen))
        }
        setCanvas(fitCanvas(CGRect(x: near.x, y: down ? near.y : near.y - m.canvasHeight, width: canvasRect.width, height: m.canvasHeight),
                            growDown: down))
        updateMenuSpace()   // 开着的列表跟着变高变矮
        if ended {
            dragStart = nil
            reflow()
        }
    }

    // MARK: 摆放

    /// 画布放哪、字条往哪边长（ComposerPlacement.spot）
    func place(at p: CGPoint, capsule: CGRect?, avoid: CGRect?) {
        guard let screen = ScreenGeometry.screen(containing: p) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let spot = ComposerPlacement.spot(at: p, capsule: capsule, avoid: avoid, visible: ScreenGeometry.visibleFrameCG(screen))
        // 画布先按完整高度算，伸出屏幕没关系（透明的地方不接点击），伸到另一块屏幕上的那一截裁掉（fitCanvas）；
        // 列表能多高另按屏幕上真有的空间算（updateMenuSpace）
        let rect = fitCanvas(spot.canvas, growDown: spot.growDown)
        canvasRect = rect
        withTransaction(Self.still) {
            model.canvasSize = rect.size
            model.width = spot.width
            model.growDown = spot.growDown
            model.anchorX = ComposerPlacement.anchorX(p, canvas: rect, width: spot.width)
        }
        panel.setFrame(ScreenGeometry.toNS(rect), display: false)
        updateMenuSpace()
    }

    /// 画布别伸到另一块屏幕上（ComposerCanvasFit）。ideal：完整高度的画布；字条所在的屏幕按它贴着画布的那一头找
    private func fitCanvas(_ ideal: CGRect, growDown: Bool) -> CGRect {
        let m = ComposerMetrics.self
        let near = CGPoint(x: ideal.midX, y: growDown ? ideal.minY + m.inset + 1 : ideal.maxY - m.inset - 1)
        guard let home = ScreenGeometry.screen(containing: near) ?? ScreenGeometry.screen(for: ideal) else { return ideal }
        let others = NSScreen.screens.filter { $0 !== home }.map { ScreenGeometry.toCG($0.frame) }
        return ComposerCanvasFit.fit(ideal, growDown: growDown, home: ScreenGeometry.toCG(home.frame), others: others,
                                  least: 2 * m.inset + 60)
    }

    /// 画布换个地方（字条开着时）：大小变了连内容一起重排，没变只挪位置
    private func setCanvas(_ rect: CGRect) {
        let resized = rect.size != canvasRect.size
        canvasRect = rect
        guard resized else { panel.setFrameOrigin(ScreenGeometry.toNS(rect).origin); return }
        withTransaction(Self.still) { model.canvasSize = rect.size }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setFrame(ScreenGeometry.toNS(rect), display: true)
    }

    /// 字条长过去的那一边，屏幕上还剩多高给列表（太矮时列表里面滚）
    private func updateMenuSpace() {
        guard let f = frame, let screen = ScreenGeometry.screen(containing: CGPoint(x: f.midX, y: f.midY)) ?? NSScreen.main else { return }
        let space = ComposerPlacement.menuSpace(card: f, canvas: canvasRect, growDown: model.growDown, visible: ScreenGeometry.visibleFrameCG(screen))
        if abs(space - model.menuSpace) > 0.5 { model.menuSpace = space }
    }

    /// 字条被拖到了别处、或者要开列表了：这一边放不下像样的列表、另一边更宽敞，就换到另一边长（字条在屏幕上不动）
    func reflow() {
        guard let f = frame, let screen = ScreenGeometry.screen(containing: CGPoint(x: f.midX, y: f.midY)) ?? NSScreen.main else { return }
        let down = ComposerPlacement.growsDown(now: model.growDown, card: f, visible: ScreenGeometry.visibleFrameCG(screen))
        if down != model.growDown {
            // 画布换个摆法：字条贴着画布的另一头，画布挪到让字条留在原处
            canvasRect = fitCanvas(ComposerPlacement.flipped(card: f, canvas: canvasRect, growDown: down), growDown: down)
            withTransaction(Self.still) {
                model.growDown = down
                model.canvasSize = canvasRect.size
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.setFrame(ScreenGeometry.toNS(canvasRect), display: true)
        }
        updateMenuSpace()
    }
}
