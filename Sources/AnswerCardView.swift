// AnswerCardView.swift — 卡片外壳视图：毛玻璃 + 标题栏 + 正文槽位 + 可选底栏
import Cocoa
import QuartzCore

final class AnswerCardView: NSView {
    let effect = NSVisualEffectView()
    let tint = NSView()
    let header = AnswerHeaderView()
    let separator = NSView()
    let shimmer = AnswerShimmerView()

    /// 正文（填满标题栏与底栏之间）
    var content: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let c = content { addSubview(c, positioned: .below, relativeTo: shimmer) }
            needsLayout = true
        }
    }
    /// 底栏（高度为 footerHeight，为 0 时隐藏）
    var footer: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let f = footer { addSubview(f, positioned: .below, relativeTo: shimmer) }
            needsLayout = true
        }
    }
    var footerHeight: CGFloat = 0 { didSet { needsLayout = true } }
    var pinned = false { didSet { updateColors() } }

    override var isFlipped: Bool { true }

    static let linkAttributes: [NSAttributedString.Key: Any] = [
        .foregroundColor: NSColor.linkColor,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand,
    ]

    static func configure(_ sv: NSScrollView) {
        sv.drawsBackground = false
        sv.contentView.drawsBackground = false
        sv.borderType = .noBorder
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.verticalScrollElasticity = .allowed
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 120))
        wantsLayer = true
        layer?.cornerRadius = AnswerMetrics.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active          // 应用常驻后台，跟随激活状态会变成灰色材质
        effect.maskImage = Self.roundedMask(radius: AnswerMetrics.cornerRadius)
        addSubview(effect)

        tint.wantsLayer = true
        addSubview(tint)
        addSubview(header)
        separator.wantsLayer = true
        addSubview(separator)
        addSubview(shimmer)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        let h = AnswerMetrics.headerHeight
        effect.frame = bounds
        tint.frame = bounds
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        separator.frame = NSRect(x: 0, y: h - 0.5, width: bounds.width, height: 0.5)
        shimmer.frame = NSRect(x: 0, y: h - 1.5, width: bounds.width, height: 2)
        let fh = footer == nil ? 0 : footerHeight
        footer?.isHidden = fh <= 0
        footer?.frame = NSRect(x: 0, y: bounds.height - fh, width: bounds.width, height: fh)
        content?.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h - fh))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        // 与 HUD 卡片相同的配方：hudWindow 毛玻璃 + 半透明铺色 + 细描边；正文更长，铺色稍厚以保证可读
        tint.layer?.backgroundColor = answerCG(answerDynamic(light: NSColor.white.withAlphaComponent(0.5),
                                                             dark: NSColor.black.withAlphaComponent(0.2)))
        let border = pinned
            ? NSColor.controlAccentColor.withAlphaComponent(0.75)
            : answerDynamic(light: NSColor.black.withAlphaComponent(0.1), dark: NSColor.white.withAlphaComponent(0.14))
        layer?.borderColor = answerCG(border)
        layer?.borderWidth = pinned ? 1.5 : 1
        separator.layer?.backgroundColor = answerCG(NSColor.separatorColor)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - 标题栏：图标 + 问题（单行省略）+ [停止] 复制 / 钉住 / 关闭

final class AnswerHeaderView: NSView {
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    let stopButton = AnswerIconButton(symbol: "stop.circle.fill", label: "停止", pointSize: 15)
    let copyButton = AnswerIconButton(symbol: "doc.on.doc", label: "复制答案")
    let pinButton = AnswerIconButton(symbol: "pin", onSymbol: "pin.fill", label: "钉住")
    let closeButton = AnswerIconButton(symbol: "xmark", label: "关闭")
    private var buttons: [AnswerIconButton] { [stopButton, copyButton, pinButton, closeButton] }
    private var visibleButtons: [AnswerIconButton] { buttons.filter { !$0.isHidden } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: AnswerMetrics.headerHeight))
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        icon.contentTintColor = .controlAccentColor
        addSubview(icon)

        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        addSubview(label)

        stopButton.baseTint = .systemRed
        stopButton.isHidden = true
        buttons.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setQuestion(_ q: String) {
        let oneLine = q.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        label.stringValue = oneLine.isEmpty ? "AI 回答" : oneLine
        label.toolTip = q
        needsLayout = true
    }

    /// 标题栏想要的宽度（问题完整显示时）
    var preferredWidth: CGFloat {
        ceil(label.attributedStringValue.size().width) + 16 + 16 + 8
            + CGFloat(visibleButtons.count) * (AnswerMetrics.buttonSize + 2) + 8 + 10
    }

    func isOnButton(_ p: NSPoint) -> Bool { visibleButtons.contains { $0.frame.insetBy(dx: -2, dy: -2).contains(p) } }

    override func layout() {
        super.layout()
        let h = bounds.height
        let s = AnswerMetrics.buttonSize
        var x = bounds.width - 8 - s
        for b in visibleButtons.reversed() {
            b.frame = NSRect(x: x, y: (h - s) / 2, width: s, height: s)
            x -= s + 2
        }
        icon.frame = NSRect(x: 16, y: (h - 16) / 2, width: 16, height: 16)
        let labelX: CGFloat = 16 + 16 + 8
        let labelH = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: labelX, y: (h - labelH) / 2, width: max(0, x + s - 6 - labelX), height: labelH)
    }
}

// MARK: - 流光：标题栏下沿一道横扫的强调色光带（加载 / 流式输出期间）

final class AnswerShimmerView: NSView {
    private let gradient = CAGradientLayer()
    private var running = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.locations = [0, 0.15, 0.3]
        layer?.addSublayer(gradient)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        let accent = NSColor.controlAccentColor
        gradient.colors = [answerCG(accent.withAlphaComponent(0)), answerCG(accent.withAlphaComponent(0.9)), answerCG(accent.withAlphaComponent(0))]
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setRunning(_ on: Bool) {
        guard on != running else { return }
        running = on
        isHidden = !on
        if on {
            let a = CABasicAnimation(keyPath: "locations")
            a.fromValue = [-0.3, -0.15, 0.0]
            a.toValue = [1.0, 1.15, 1.3]
            a.duration = 1.3
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            gradient.add(a, forKey: "sweep")
        } else {
            gradient.removeAnimation(forKey: "sweep")
        }
    }
}
