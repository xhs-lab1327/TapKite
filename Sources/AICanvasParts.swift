// AICanvasParts.swift — 画布的零件：盖在上面的截图、自检进度、「图没画成 · 再画一次」、「画布」小标签
import Cocoa

/// 停着时 / 拍静态图时盖在画布上的截图：圆角自己裁（离屏 cacheDisplay 不管图层的圆角）；不接点击（点了落到卡片上）
final class AICanvasStillView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).addClip()
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

class AICanvasFlipped: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 彩虹细环转圈（同卡片的 .spin）
final class AICanvasSpinner: AICanvasFlipped {
    private let ring = CALayer()

    init(side: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        ring.frame = bounds
        let colors = AIViewStyle.rainbow
        let c = CGPoint(x: side / 2, y: side / 2)
        for (i, col) in colors.enumerated() {
            let s = CAShapeLayer()
            let p = CGMutablePath()
            p.addArc(center: c, radius: side / 2 - 1, startAngle: .pi * 2 * CGFloat(i) / CGFloat(colors.count),
                     endAngle: .pi * 2 * CGFloat(i + 1) / CGFloat(colors.count) + 0.06, clockwise: false)
            s.path = p
            s.strokeColor = col.cgColor
            s.fillColor = nil
            s.lineWidth = 2
            ring.addSublayer(s)
        }
        layer?.addSublayer(ring)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard ring.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = Double.pi * 2
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        ring.add(a, forKey: "spin")
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 自检进度（稿里 .cvck）：网格 + 两团光 + 扫光，进度一行行从下往上长
final class AICanvasCheckPanel: AICanvasFlipped {
    struct Row: Equatable {
        enum Icon: Equatable { case ok, warn, spin }
        var icon: Icon
        var title: String
        var detail: String?
        init(_ icon: Icon, _ title: String, _ detail: String? = nil) { self.icon = icon; self.title = title; self.detail = detail }
    }

    var rows: [Row] = [] { didSet { rebuild() } }
    var animating = false { didSet { if animating != oldValue { updateShimmer() } } }
    private var spinners: [AICanvasSpinner] = []
    private let shimmer = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        shimmer.colors = [NSColor.clear.cgColor, NSColor(white: 1, alpha: 0.07).cgColor, NSColor.clear.cgColor]
        shimmer.locations = [0.3, 0.5, 0.7]
        shimmer.startPoint = CGPoint(x: 0, y: 0.45)
        shimmer.endPoint = CGPoint(x: 1, y: 0.55)
        layer?.addSublayer(shimmer)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func add(_ r: Row) { rows.append(r) }
    func replaceLast(_ r: Row) { if rows.isEmpty { rows = [r] } else { rows[rows.count - 1] = r } }

    private func rebuild() {
        spinners.forEach { $0.removeFromSuperview() }
        spinners = rows.filter { $0.icon == .spin }.map { _ in AICanvasSpinner(side: 14) }
        spinners.forEach(addSubview)
        setAccessibilityValue(rows.map { $0.title + ($0.detail.map { "：" + $0 } ?? "") }.joined(separator: "；"))
        needsLayout = true
        needsDisplay = true
    }

    private func updateShimmer() {
        shimmer.removeAllAnimations()
        shimmer.isHidden = !animating || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !shimmer.isHidden else { return }
        let a = CABasicAnimation(keyPath: "locations")
        a.fromValue = [-0.4, -0.2, 0]
        a.toValue = [1, 1.2, 1.4]
        a.duration = 1.6
        a.repeatCount = .infinity
        shimmer.add(a, forKey: "skel")
    }

    private static let rowH: CGFloat = 22

    /// 从下往上排（最新的在最下面），放不下的旧行切掉
    private var rowFrames: [NSRect] {
        let pad: CGFloat = 12
        var y = bounds.height - pad - Self.rowH
        var out = [NSRect](repeating: .zero, count: rows.count)
        for i in rows.indices.reversed() {
            out[i] = NSRect(x: pad, y: y, width: bounds.width - pad * 2, height: Self.rowH)
            y -= Self.rowH
        }
        return out
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shimmer.frame = bounds
        CATransaction.commit()
        let fr = rowFrames
        var k = 0
        for (i, r) in rows.enumerated() where r.icon == .spin {
            spinners[k].frame = NSRect(x: fr[i].minX + 1, y: fr[i].minY + 4, width: 14, height: 14)
            spinners[k].isHidden = fr[i].minY < 4
            k += 1
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        NSColor(white: 0, alpha: 0.26).setFill()
        b.fill()
        // 两团光
        for (cx, cy, rx, ry, col) in [(0.3, 0.4, 120.0, 60.0, AIViewStyle.rgb(0x3d87ff, 0.16)), (0.72, 0.58, 140.0, 70.0, AIViewStyle.rgb(0xa85cf5, 0.14))] {
            ctx.saveGState()
            ctx.translateBy(x: b.width * cx, y: b.height * cy)
            ctx.scaleBy(x: 1, y: CGFloat(ry / rx))
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [col.cgColor, col.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: CGFloat(rx), options: [])
            }
            ctx.restoreGState()
        }
        // 网格
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.035).cgColor)
        ctx.setLineWidth(1)
        var x: CGFloat = 0
        while x < b.width { ctx.move(to: CGPoint(x: x + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: x + 0.5, y: b.height)); x += 28 }
        var y: CGFloat = 0
        while y < b.height { ctx.move(to: CGPoint(x: 0, y: y + 0.5)); ctx.addLine(to: CGPoint(x: b.width, y: y + 0.5)); y += 28 }
        ctx.strokePath()
        // 进度
        for (i, f) in rowFrames.enumerated() where f.minY >= 4 {
            let r = rows[i]
            let icon = NSRect(x: f.minX, y: f.minY + 3, width: 16, height: 16)
            switch r.icon {
            case .ok:
                AIViewStyle.green.withAlphaComponent(0.16).setFill()
                NSBezierPath(ovalIn: icon).fill()
                let p = NSBezierPath()
                p.move(to: NSPoint(x: icon.minX + 4.6, y: icon.midY + 0.2))
                p.line(to: NSPoint(x: icon.minX + 7, y: icon.midY + 2.6))
                p.line(to: NSPoint(x: icon.minX + 11.4, y: icon.midY - 2.4))
                p.lineWidth = 1.6
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                AIViewStyle.green.setStroke()
                p.stroke()
            case .warn:
                AIViewStyle.amber.withAlphaComponent(0.2).setFill()
                NSBezierPath(ovalIn: icon).fill()
                AIViewStyle.draw(AIViewStyle.text("!", .systemFont(ofSize: 10, weight: .bold), AIViewStyle.amber, align: .center), in: icon)
            case .spin:
                break
            }
            let title = AIViewStyle.text(r.icon == .spin ? r.title + "…" : r.title, AIViewStyle.font(12, .medium), r.icon == .spin ? AIViewStyle.t2 : AIViewStyle.t1)
            let tsz = AIViewStyle.size(title)
            AIViewStyle.draw(title, in: NSRect(x: f.minX + 24, y: f.minY, width: min(tsz.width, f.width - 24), height: f.height))
            if let d = r.detail {
                let dx = f.minX + 24 + tsz.width + 8
                AIViewStyle.draw(AIViewStyle.text(d, AIViewStyle.font(11.5), r.icon == .warn ? AIViewStyle.amberText : AIViewStyle.t3),
                                 in: NSRect(x: dx, y: f.minY, width: max(0, f.maxX - dx), height: f.height))
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 「图没画成 · 再画一次」（稿里 .cvfail）
final class AICanvasFailPanel: AICanvasFlipped {
    var reason = "" { didSet { needsLayout = true; needsDisplay = true; setAccessibilityValue("图没画成：" + reason) } }
    var busy = false { didSet { button.busy = busy } }
    var onRetry: (() -> Void)?
    private let button = AICanvasButton(title: "再画一次")

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(button)
        button.onPress = { [weak self] in self?.onRetry?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var text: NSAttributedString {
        let s = NSMutableAttributedString(attributedString: AIViewStyle.text("图没画成", AIViewStyle.font(12.5, .semibold), AIViewStyle.amberText, wrap: true, lineHeight: 1.45))
        if !reason.isEmpty { s.append(AIViewStyle.text(" · " + reason, AIViewStyle.font(12.5), AIViewStyle.amberText, wrap: true, lineHeight: 1.45)) }
        return s
    }

    private func textWidth(_ w: CGFloat) -> CGFloat { max(40, w - 12 - 14 - 9 - button.preferredWidth - 9 - 10) }

    func height(forWidth w: CGFloat) -> CGFloat {
        max(52, min(AIViewStyle.size(text, width: textWidth(w)).height, 54) + 20)
    }

    override func layout() {
        super.layout()
        let bw = button.preferredWidth
        button.frame = NSRect(x: bounds.width - 10 - bw, y: AIViewStyle.px((bounds.height - 32) / 2), width: bw, height: 32)
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        let p = NSBezierPath(roundedRect: b, xRadius: 14, yRadius: 14)
        AIViewStyle.amber.withAlphaComponent(0.08).setFill()
        p.fill()
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        rim.lineWidth = 1
        AIViewStyle.amber.withAlphaComponent(0.28).setStroke()
        rim.stroke()
        if let img = AIViewStyle.symbol("arrow.clockwise", 12, .semibold) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                AIViewStyle.amber.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: 12, y: AIViewStyle.px((b.height - img.size.height) / 2), width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let tw = textWidth(b.width)
        let h = min(AIViewStyle.size(text, width: tw).height, 54)
        text.draw(with: NSRect(x: 12 + 14 + 9, y: AIViewStyle.px((b.height - h) / 2), width: tw, height: h),
                  options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
}

/// 卡片按钮的样子（灰底 32 高；同 AICButton 的 normal）
final class AICanvasButton: AICanvasFlipped {
    var onPress: (() -> Void)?
    var busy = false { didSet { spinner.isHidden = !busy; needsLayout = true; needsDisplay = true } }
    private let title: String
    private let spinner = AICanvasSpinner(side: 13)
    private var pressed = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        addSubview(spinner)
        spinner.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var label: NSAttributedString { AIViewStyle.text(title, AIViewStyle.font(12.5, .medium), AIViewStyle.t1) }
    var preferredWidth: CGFloat { ceil(13 + 19 + AIViewStyle.size(label).width + 13) }

    override func layout() {
        super.layout()
        spinner.frame = NSRect(x: 13, y: AIViewStyle.px((bounds.height - 13) / 2), width: 13, height: 13)
    }

    override func draw(_ dirtyRect: NSRect) {
        let a: CGFloat = pressed ? 0.22 : hovering ? 0.16 : 0.1
        NSColor(white: 1, alpha: a).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let lw = AIViewStyle.size(label).width
        let x = busy ? 13 + 19 : (bounds.width - lw) / 2
        AIViewStyle.draw(label, in: NSRect(x: x, y: 0, width: lw, height: bounds.height))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { guard !busy else { return }; pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = pressed
        pressed = false
        if was && inside && !busy { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard !busy, let onPress else { return false }
        onPress()
        return true
    }
}

/// 「画布」小标签 + ⤢：浮在画布上时垫一层深色胶囊
final class AICanvasAccessory: NSView {
    var showsZoom = true { didSet { if showsZoom != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    var onZoom: (() -> Void)?
    private var hoveringZoom = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("放大画布")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var label: NSAttributedString { AIViewStyle.text("画布", AIViewStyle.font(10.5, .medium), AIViewStyle.t2) }
    var preferredSize: CGSize { CGSize(width: ceil(9 + AIViewStyle.size(label).width + (showsZoom ? 6 + 22 : 9)), height: 24) }
    override var intrinsicContentSize: NSSize { preferredSize }
    private var zoomRect: NSRect { NSRect(x: bounds.width - 24, y: 1, width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        NSColor(white: 0, alpha: 0.5).setFill()
        NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2).fill()
        NSColor(white: 1, alpha: 0.12).setStroke()
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: b.height / 2 - 0.5, yRadius: b.height / 2 - 0.5)
        rim.lineWidth = 1
        rim.stroke()
        let ls = AIViewStyle.size(label)
        AIViewStyle.draw(label, in: NSRect(x: 9, y: 0, width: ls.width, height: b.height))
        guard showsZoom else { return }
        let z = zoomRect
        if hoveringZoom { NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(ovalIn: z).fill() }
        if let img = AIViewStyle.symbol("arrow.up.left.and.arrow.down.right", 10, .semibold) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                AIViewStyle.t1.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: AIViewStyle.px(z.midX - img.size.width / 2), y: AIViewStyle.px(z.midY - img.size.height / 2), width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseMoved(with event: NSEvent) { hoveringZoom = showsZoom && zoomRect.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hoveringZoom = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        // 整个胶囊都算（小标签太小，手指点不准）
        if showsZoom && bounds.contains(convert(event.locationInWindow, from: nil)) { onZoom?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard showsZoom, let onZoom else { return false }
        onZoom()
        return true
    }
}
