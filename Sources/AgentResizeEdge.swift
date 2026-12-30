import Cocoa

// MARK: - 中间一列左右边框上拖动改宽度的那条

/// 看不见的一条（边框两边各 6pt）：指针停上去 / 拖着时边框上露出一小条白色把手，指针换成左右箭头；双击回到默认宽度。
/// 窗口是透明的，完全透明的地方点击会穿透到下面的应用：铺一层看不见的底（和 AnswerWindow 不透明时一样 0.012）才接得到。
/// 滚轮交给中间的滚动区（停在边上滚也照样滚）
final class AgentResizeEdge: NSView {
    /// 横着的一条（底边，拖动改高度）：指针是上下箭头，把手横着、跟着指针左右走
    let horizontal: Bool
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    var onReset: (() -> Void)?
    weak var scrollTarget: NSView?

    private let grip = CALayer()
    private var tracking: NSTrackingArea?
    private var hovering = false
    private var active = false
    private var dragging = false

    init(horizontal: Bool = false) {
        self.horizontal = horizontal
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.012).cgColor
        grip.backgroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        grip.cornerRadius = 1.5
        grip.opacity = 0
        layer?.addSublayer(grip)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var cursor: NSCursor { horizontal ? .resizeUpDown : .resizeLeftRight }
    /// 把手沿着这条边的位置（竖的看 y，横的看 x）
    private func along(_ p: NSPoint) -> CGFloat { horizontal ? p.x : p.y }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        cursor.set()
        showGrip(at: along(convert(event.locationInWindow, from: nil)))
    }
    override func mouseMoved(with event: NSEvent) {
        guard hovering, !dragging else { return }
        showGrip(at: along(convert(event.locationInWindow, from: nil)))
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        guard !dragging, !active else { return }
        hideGrip()
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        dragging = true
        onBegan?(ScreenGeometry.toCG(NSEvent.mouseLocation))
    }
    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        cursor.set()
        onMoved?(ScreenGeometry.toCG(NSEvent.mouseLocation))
    }
    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        onEnded?()
        if !hovering { NSCursor.arrow.set() }
    }

    override func scrollWheel(with event: NSEvent) {
        if let t = scrollTarget { t.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    /// 正在拖（鼠标或全屏层转来的触摸）：把手跟着指针 / 手指（CG）；松手收起
    func setActive(_ on: Bool, at p: CGPoint?) {
        active = on
        if on, let p, let w = window {
            showGrip(at: along(convert(w.convertPoint(fromScreen: ScreenGeometry.toNS(p)), from: nil)))
        } else if !on && !hovering {
            hideGrip()
        }
    }

    private func showGrip(at pos: CGFloat) {
        let h: CGFloat = 36
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if horizontal {
            grip.frame = CGRect(x: min(max(0, pos - h / 2), max(0, bounds.width - h)), y: (bounds.height - 3) / 2, width: min(h, bounds.width), height: 3)
        } else {
            grip.frame = CGRect(x: (bounds.width - 3) / 2, y: min(max(0, pos - h / 2), max(0, bounds.height - h)), width: 3, height: min(h, bounds.height))
        }
        CATransaction.commit()
        guard grip.opacity < 1 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = grip.presentation()?.opacity ?? grip.opacity
        a.duration = 0.12
        grip.opacity = 1
        grip.add(a, forKey: "fade")
    }

    private func hideGrip() {
        guard grip.opacity > 0 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = grip.presentation()?.opacity ?? grip.opacity
        a.duration = 0.18
        grip.opacity = 0
        grip.add(a, forKey: "fade")
    }
}
