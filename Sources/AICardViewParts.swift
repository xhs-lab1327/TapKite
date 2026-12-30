// AICardViewParts.swift — 卡片的基础零件：文字、图片、图标、转圈、能按的一块、按钮、小标签、蓝点
import Cocoa

// MARK: - 基础视图

class AICFlipped: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 只画、不接点击的一层（阴影、亮一下的描边）：盖在内容上面也不能吞掉按钮 / 输入框的点击
final class AICPassThrough: AICFlipped {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 自己画的文字：大小好量、不吃点击（点击交给外面的行 / 卡片）
final class AICText: AICFlipped {
    var text: NSAttributedString {
        didSet { sizes.removeAll(); natural = nil; needsDisplay = true; setAccessibilityValue(text.string) }
    }
    /// true = 换行；false = 单行尾部省略
    let wraps: Bool
    private var sizes: [CGFloat: CGSize] = [:]
    private var natural: CGSize?

    init(_ text: NSAttributedString = NSAttributedString(), wraps: Bool = false) {
        self.text = text
        self.wraps = wraps
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text.string)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var naturalSize: CGSize {
        if let natural { return natural }
        let r = text.boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let s = CGSize(width: ceil(r.width), height: ceil(r.height))
        natural = s
        return s
    }
    var naturalWidth: CGFloat { naturalSize.width }

    /// 最宽 w 时的大小（单行 = 实际宽度但不超过 w；换行 = 按 w 折行后的高度）
    func size(_ w: CGFloat) -> CGSize {
        let w = max(1, w)
        if !wraps { let n = naturalSize; return CGSize(width: min(n.width, w), height: n.height) }
        if let s = sizes[w] { return s }
        let r = text.boundingRect(with: CGSize(width: w, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        // 不设行数上限：卡片里的字都是要看的，放不下就往下长（卡片栏自己能滚）
        let s = CGSize(width: min(ceil(r.width), w), height: ceil(r.height))
        sizes[w] = s
        return s
    }

    /// 第一行的高度（多行时别的东西和第一行对齐）
    var firstLineHeight: CGFloat {
        guard wraps, text.length > 0 else { return naturalSize.height }
        return ceil(text.attributedSubstring(from: NSRange(location: 0, length: 1))
            .boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// n 行字的高度（和 size(_:) 同一种量法、同样的字体和行距；中文字的行比西文高，按中文量）。
    /// 框只给这么高时，draw 画满 n 行、最后一行尾部省略
    func linesHeight(_ n: Int) -> CGFloat {
        guard text.length > 0, n > 0 else { return 0 }
        let probe = NSAttributedString(string: Array(repeating: "国A", count: n).joined(separator: "\n"), attributes: text.attributes(at: 0, effectiveRange: nil))
        return ceil(probe.boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class AICImage: NSImageView {
    convenience init(symbol: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor) {
        self.init(frame: .zero)
        image = AIC.symbol(symbol, size, weight)
        imageScaling = .scaleNone
        contentTintColor = color
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 应用图标或 SF Symbol。boxed = 列表行里那种：符号放进一个浅色圆角方块
final class AICIconView: AICFlipped {
    private let image = AICImage(frame: .zero)
    private let isApp: Bool
    private let side: CGFloat

    init(icon: String?, side: CGFloat, boxed: Bool, tint: NSColor = AIC.head) {
        self.side = side
        let app = icon.flatMap { AICIcons.app($0) }
        isApp = app != nil
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        addSubview(image)
        if let app {
            image.image = app
            image.imageScaling = .scaleProportionallyUpOrDown
        } else {
            let name = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "app.dashed"
            image.image = AIC.symbol(name, boxed ? side * 0.5 : side * 0.78, .medium)
            image.imageScaling = .scaleNone
            image.contentTintColor = boxed ? AIC.t1 : tint
            if boxed {
                layer?.backgroundColor = NSColor(white: 1, alpha: 0.11).cgColor
                layer?.cornerRadius = side * 0.28
                layer?.cornerCurve = .continuous
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        // macOS 应用图标四周留了约 10% 的透明边：画大一点，看上去和稿里的圆角方块一样大
        image.frame = isApp ? bounds.insetBy(dx: -side * 0.11, dy: -side * 0.11) : bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 转圈：彩虹色的细环（稿里的 .spin）
final class AICSpinner: AICFlipped {
    private let ring = CALayer()

    init(side: CGFloat = 13) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        ring.frame = bounds
        let n = AIC.rainbow.count
        let c = CGPoint(x: side / 2, y: side / 2)
        for i in 0..<n {
            let s = CAShapeLayer()
            let p = CGMutablePath()
            p.addArc(center: c, radius: side / 2 - 1, startAngle: .pi * 2 * CGFloat(i) / CGFloat(n),
                     endAngle: .pi * 2 * CGFloat(i + 1) / CGFloat(n) + 0.06, clockwise: false)
            s.path = p
            s.strokeColor = AIC.rainbow[i].cgColor
            s.fillColor = nil
            s.lineWidth = 2
            ring.addSublayer(s)
        }
        layer?.addSublayer(ring)
        spin()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); spin() }

    private func spin() {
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

/// 能按的一块：按下变色、缩一下（AIMotion.press），在里面松开才算；没设 onPress 时不吃点击（交给卡片，长按照常）
class AICTap: AICFlipped {
    var onPress: (() -> Void)?
    var enabled = true { didSet { setAccessibilityEnabled(enabled); updateLook() } }
    var baseColor: NSColor = .clear { didSet { updateLook() } }
    var hoverColor: NSColor? { didSet { updateLook() } }
    var pressColor: NSColor? { didSet { updateLook() } }
    /// 按下缩到多少（nil = 按宽度：小的 93%、整行 98%）；pressScales = false 时不缩（只变色）
    var pressScale: CGFloat?
    var pressScales = true
    private(set) var pressed = false {
        didSet {
            guard pressed != oldValue else { return }
            updateLook()
            if pressScales { AIMotion.press(layer, down: pressed, scale: pressScale) }
        }
    }
    private var hovering = false { didSet { if hovering != oldValue { updateLook() } } }
    private var tracking = false

    init(label: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        if let label {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(label)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func updateLook() {
        let c: NSColor
        if pressed { c = pressColor ?? hoverColor ?? baseColor }
        else if hovering && enabled && onPress != nil { c = hoverColor ?? baseColor }
        else { c = baseColor }
        layer?.backgroundColor = c.cgColor
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard onPress != nil else { super.mouseDown(with: event); return }
        // 卡片上的按钮 / 选项 / 小标签自己接按下：也告诉卡片「点了这张」（算看过）
        enclosingCard?.reportTouch()
        guard enabled else { return }
        tracking = true
        pressed = true
    }

    private var enclosingCard: AICardView? {
        var v = superview
        while let cur = v {
            if let c = cur as? AICardView { return c }
            v = cur.superview
        }
        return nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard tracking else { if onPress == nil { super.mouseDragged(with: event) }; return }
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard tracking else { if onPress == nil { super.mouseUp(with: event) }; return }
        tracking = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        guard inside, enabled else { return }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled, let onPress else { return false }
        onPress()
        return true
    }
}

/// 卡片上的按钮：主按钮白底黑字 / 普通灰底 / 只有字；执行中转圈、做完 ✓、失败琥珀「重试」、交出去了在办（蓝的 ↗：「已交给 Agent」）
final class AICButton: AICTap {
    typealias Look = AICardButtonLook

    let preferredWidth: CGFloat
    private let label: AICText
    private let lead: NSView?
    var dim = false { didSet { alphaValue = dim ? 0.5 : (busy ? 0.9 : 1) } }
    /// 卡片上按钮的 key（"a0" / "o1:0" / "r2:0"）：外壳要它弹一下时按 key 找
    var key: String?
    private let busy: Bool

    /// title = 无障碍标签（按钮本来的名字）；shown = 现在显示的字（执行中 / 做完 / 重试）
    init(title: String, shown: String, symbol: String?, look: Look, busy: Bool) {
        self.busy = busy
        let fg: NSColor
        switch look {
        case .primary: fg = AIC.ink
        case .normal: fg = AIC.t1
        case .tertiary: fg = AIC.t2
        case .done: fg = AIC.green
        case .failed: fg = AIC.amber
        case .handed: fg = AIC.blueText
        }
        let oneLine = shown.split(whereSeparator: \.isNewline).joined(separator: " ")
        label = AICText(AIC.text(oneLine, AIC.font(12.5, .medium), fg, wrap: true, lineHeight: 1.3), wraps: true)
        if busy {
            lead = AICSpinner()
        } else {
            let name = look == .done ? "checkmark" : look == .failed ? "arrow.clockwise" : look == .handed ? "arrow.up.forward" : symbol
            lead = name.map { AICImage(symbol: $0, size: 11.5, weight: look == .done ? .bold : .medium, color: fg) }
        }
        preferredWidth = ceil(13 + (lead == nil ? 0 : 19) + label.naturalWidth + 13)
        super.init(label: title)
        layer?.cornerRadius = AIC.buttonHeight / 2
        if let lead { addSubview(lead) }
        addSubview(label)
        switch look {
        case .primary: baseColor = .white; hoverColor = NSColor(white: 0.9, alpha: 1); pressColor = NSColor(white: 0.78, alpha: 1)
        case .normal: baseColor = NSColor(white: 1, alpha: 0.1); hoverColor = NSColor(white: 1, alpha: 0.16); pressColor = NSColor(white: 1, alpha: 0.22)
        case .tertiary: hoverColor = NSColor(white: 1, alpha: 0.07); pressColor = NSColor(white: 1, alpha: 0.12)
        case .done: baseColor = AIC.green.withAlphaComponent(0.15)
        case .handed: baseColor = AIC.blue.withAlphaComponent(0.15)
        case .failed: baseColor = AIC.amber.withAlphaComponent(0.15); hoverColor = AIC.amber.withAlphaComponent(0.22); pressColor = AIC.amber.withAlphaComponent(0.3)
        }
        if busy { alphaValue = 0.9 }
        if shown != title { setAccessibilityValue(shown) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宽 w 时要多高：字一行放得下就是普通按钮的高度；放不下（比整行还宽）折行，按钮跟着变高
    func height(_ w: CGFloat) -> CGFloat {
        guard w < preferredWidth - 0.5 else { return AIC.buttonHeight }
        return max(AIC.buttonHeight, label.size(w - 13 - (lead == nil ? 0 : 19) - 13).height + 12)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 13
        if let lead {
            lead.frame = NSRect(x: x, y: AIC.px((bounds.height - 13) / 2), width: 13, height: 13)
            x += 19
        }
        let s = label.size(bounds.width - x - 13)
        label.frame = NSRect(x: x, y: AIC.px((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }
}

/// 标题旁的小标签：刚更新（蓝）/ 更正（琥珀）/ 已过时、撤回了（描边灰）/ 推荐（渐变）
final class AICBadge: AICTap {
    enum Kind { case update, fix, outline, recommend }
    let preferredWidth: CGFloat
    let height: CGFloat
    private let label: AICText
    private var gradient: CAGradientLayer?

    init(_ text: String, _ kind: Kind) {
        let fg: NSColor
        let font: NSFont
        switch kind {
        case .update: fg = AIC.blueText; font = AIC.font(10.5, .medium)
        case .fix: fg = AIC.ink; font = AIC.font(10.5, .semibold)
        case .outline: fg = AIC.t3; font = AIC.font(10.5, .medium)
        case .recommend: fg = AIC.rgb(0x1a1033); font = AIC.font(10.5, .bold)
        }
        label = AICText(AIC.text(text, font, fg))
        preferredWidth = ceil(label.naturalWidth + 14)
        height = kind == .recommend ? 17 : 18
        super.init(label: nil)
        layer?.cornerRadius = height / 2
        switch kind {
        case .update: baseColor = AIC.blue.withAlphaComponent(0.2); hoverColor = AIC.blue.withAlphaComponent(0.3)
        case .fix: baseColor = AIC.amber
        case .outline:
            layer?.borderWidth = 1
            layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        case .recommend:
            let g = CAGradientLayer()
            g.colors = [AIC.rgb(0xd6c3ff).cgColor, AIC.rgb(0xa9d4ff).cgColor]
            g.startPoint = CGPoint(x: 0, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 0.5)
            g.cornerRadius = height / 2
            layer?.addSublayer(g)
            gradient = g
        }
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 能点的（「刚更新 · 改了啥」）当按钮报给无障碍
    func makeButton(_ action: @escaping () -> Void) {
        onPress = action
        setAccessibilityRole(.button)
        setAccessibilityLabel(label.text.string)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient?.frame = bounds
        CATransaction.commit()
        let s = label.naturalSize
        label.frame = NSRect(x: AIC.px((bounds.width - s.width) / 2), y: AIC.px((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }
}

/// 左上角的蓝点（没看过）：外观、跟着滚动区边缘虚化、看过时散开淡掉
final class AICUnseenDot: AICFlipped {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = AIC.blue.cgColor
        layer?.cornerRadius = 3
        layer?.shadowColor = AIC.blue.cgColor
        layer?.shadowOpacity = 0.9
        layer?.shadowRadius = 4
        layer?.shadowOffset = .zero
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 蓝点不在内容图层里，滚动区边缘虚化的遮罩盖不到它：跟着同一条渐隐算透明度（卡片滚出去时点不留在外面）
    func follow(_ fade: AIBlockFade?) {
        guard let f = fade else { alphaValue = 1; return }
        let y = frame.midY
        let top = f.topLen > 0 ? (y - f.start) / f.topLen : (y >= f.start ? 1 : 0)
        let bottom = f.bottomLen > 0 ? (f.end - y) / f.bottomLen : (y <= f.end ? 1 : 0)
        alphaValue = max(0, min(1, top)) * max(0, min(1, bottom))
    }

    /// 看过时散开淡掉（照稿里 lvAnim）；host = 卡片的图层
    func burst(in host: CALayer) {
        let d = CALayer()
        d.frame = frame
        d.backgroundColor = AIC.blue.cgColor
        d.cornerRadius = 3
        d.shadowColor = AIC.blue.cgColor
        d.shadowOpacity = 0.9
        d.shadowRadius = 4
        d.shadowOffset = .zero
        d.opacity = 0
        host.addSublayer(d)
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 1
        o.toValue = 0
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 1
        sc.toValue = 2.4
        let g = CAAnimationGroup()
        g.animations = [o, sc]
        g.duration = 0.56
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { d.removeFromSuperlayer() }
        d.add(g, forKey: "seen")
        CATransaction.commit()
    }
}
