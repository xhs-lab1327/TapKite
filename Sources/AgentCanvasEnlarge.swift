// AgentCanvasEnlarge.swift
// - 放大看画布（AgentCanvasEnlarge）：浮在卡片上面的一块，最宽 720pt、高按比例（放不下按屏幕缩），同一份画布、不再自检，
//   桥照样指回卡片；Esc / 点外面 / 再点 ⤢ 收起。
import Cocoa
import QuartzCore

// MARK: - 放大看画布

/// ⤢ 放大看画布（稿里 cvZoom）：浮在卡片上面的一块玻璃，标题那行（标题 · 沙盒 · 不能联网 · 只能调用卡片里声明的动作 · ×）+ 同一份画布
/// （不再自检，桥照样指回卡片）。最宽 720pt，高按画布的比例，放不下按屏幕可见区缩。Esc / 点外面 / 再点 ⤢ / × 收起
final class AgentCanvasEnlarge: AnswerWindowOwner {
    static let maxWidth: CGFloat = 720
    let window = AnswerWindow(clear: true)
    private let block = AgentCanvasEnlargeBlock()
    private(set) var cardID: String?
    private(set) var canvas: AICanvasView?
    private var monitors: [Any] = []
    /// 收起了（outside = 点外面收起的：这一下要是点在 ⤢ 上，外壳别又打开）
    var onClosed: ((_ outside: Bool) -> Void)?
    var isOpen: Bool { cardID != nil }

    init() {
        let root = AgentShellFlipped()
        window.contentView = root
        window.owner = self
        window.contentHit = { [weak self] p in self?.contains(p) ?? false }
        root.addSubview(block)
        block.onClose = { [weak self] in self?.close() }
    }

    /// 放大 source 这张画布：放在 visible（CG，屏幕可见区）里、离 near（CG，卡片中心）最近的地方
    func open(cardID id: String, title: String, source: AICanvasView, visible: CGRect, near: CGPoint) {
        close()
        let m = AgentRail.margin
        let pad: CGFloat = 16                                      // 块的左右内边距
        let headH: CGFloat = 20, gap: CGFloat = 10
        let ratio = source.canvasHeight / max(1, source.width)
        var w = min(Self.maxWidth, visible.width - 2 * 24 - 2 * pad)
        var h = (w * ratio).rounded()
        let maxH = visible.height - 2 * 24 - 13 - 14 - headH - gap
        if h > maxH { h = max(120, maxH); w = min(w, (h / max(0.01, ratio)).rounded()) }
        let blockW = w + 2 * pad, blockH = 13 + headH + gap + h + 14
        let c = source.enlargedCopy(width: w, height: h)
        c.onEnlarge = { [weak self] in self?.close() }           // 放大里的 ⤢ = 收起
        canvas = c
        cardID = id
        block.set(title: title, canvas: c)
        // 放在卡片中心附近，整块在可见区里
        let x = min(max(visible.minX + 12, near.x - blockW / 2), visible.maxX - 12 - blockW)
        let y = min(max(visible.minY + 12, near.y - blockH / 2), visible.maxY - 12 - blockH)
        let frameCG = CGRect(x: x - m.left, y: y - m.top, width: blockW + m.left + m.right, height: blockH + m.top + m.bottom)
        window.setFrame(ScreenGeometry.toNS(frameCG), display: false)
        window.contentView?.frame = NSRect(origin: .zero, size: frameCG.size)
        block.frame = NSRect(x: m.left, y: m.top, width: blockW, height: blockH)
        block.layoutSubtreeIfNeeded()
        window.alphaValue = 1
        window.orderFrontRegardless()
        window.makeKey()                                          // Esc 交给它
        window.refreshShadow(settle: 0.3)
        if !AgentShellStyle.reduceMotion, let l = block.layer {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: AgentCardShell.centeredScale(0.92, in: l))
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            a.duration = AIMotion.switchSlow
            a.timingFunction = AIMotion.spring
            l.add(a, forKey: "zoomIn")
        }
        // 点外面收起（本应用别的窗口、别的应用）
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            guard let self, self.isOpen, e.window !== self.window else { return e }
            let p = e.window.map { $0.convertPoint(toScreen: e.locationInWindow) } ?? NSEvent.mouseLocation
            if !self.contains(ScreenGeometry.toCG(p)) { DispatchQueue.main.async { self.close(outside: true) } }
            return e
        }) { monitors.append(l) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            DispatchQueue.main.async { self?.close(outside: true) }
        }) { monitors.append(g) }
    }

    func close(outside: Bool = false) {
        guard isOpen else { return }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        canvas?.stop()
        canvas = nil
        cardID = nil
        block.set(title: "", canvas: nil)
        window.orderOut(nil)
        onClosed?(outside)
    }

    /// 放大的那块（CG）：命中、点外面判断用
    var blockRectCG: CGRect? {
        guard isOpen, window.isVisible else { return nil }
        return ScreenGeometry.toCG(window.convertToScreen(block.convert(block.bounds, to: nil)))
    }

    func contains(_ p: CGPoint) -> Bool { blockRectCG?.contains(p) ?? false }

    // AnswerWindowOwner：Esc 收起
    func handleEscape() { close() }
    func handleCopyShortcut() {}
    func close(animated: Bool) { close() }
}

/// 放大那块：标题那行 + 画布
final class AgentCanvasEnlargeBlock: AIGlassBlock {
    var onClose: (() -> Void)?
    private let titleText = AgentShellText()
    private let noteText = AgentShellText()
    private let closeTap = AgentShellTap(label: "收起放大的画布")
    private let closeIcon = AgentShellImage(symbol: "xmark", size: 10, weight: .semibold, color: AgentShellStyle.t2)
    private var canvas: AICanvasView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView.addSubview(titleText)
        contentView.addSubview(noteText)
        closeTap.layer?.cornerRadius = 11
        closeTap.addSubview(closeIcon)
        closeTap.onPress = { [weak self] in self?.onClose?() }
        contentView.addSubview(closeTap)
        noteText.text = AgentShellStyle.text("沙盒 · 不能联网 · 只能调用卡片里声明的动作", AgentShellStyle.font(11.5), AgentShellStyle.t3)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("放大的画布")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(title: String, canvas c: AICanvasView?) {
        canvas?.removeFromSuperview()
        canvas = c
        if let c { contentView.addSubview(c) }
        titleText.text = AgentShellStyle.text(title, AgentShellStyle.font(12, .semibold), NSColor(white: 1, alpha: 0.66))
        needsLayout = true
    }

    override func layoutContent() {
        let w = contentView.bounds.width
        let ts = titleText.size(w * 0.5)
        titleText.frame = NSRect(x: 0, y: (20 - ts.height) / 2, width: ts.width, height: ts.height)
        closeTap.frame = NSRect(x: w - 22, y: -1, width: 22, height: 22)
        closeIcon.frame = closeTap.bounds
        let nx = ts.width + 10
        let ns = noteText.size(max(0, w - nx - 30))
        noteText.frame = NSRect(x: nx, y: (20 - ns.height) / 2, width: ns.width, height: ns.height)
        if let c = canvas { c.frame = NSRect(x: 0, y: 30, width: w, height: c.canvasHeight) }
    }

    /// 测试用：标题那行写的字
    var shownTitle: String { titleText.text.string }
}
