// AgentPartBase.swift — 对话卡片的零件共用的：条目基类、文本框、图标、点按，以及提示行和转圈（外壳在 AgentCardShell.swift）
import Cocoa
import QuartzCore

final class AgentFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 时间线条目基类：measure(width:) 负责排版子视图并返回高度
class AgentItemView: NSView {
    override var isFlipped: Bool { true }
    var gapBefore: CGFloat { 8 }
    func measure(width: CGFloat) -> CGFloat { 0 }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

func agentLabel(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                            wraps: Bool = true, selectable: Bool = false, mono: Bool = false) -> NSTextField {
    let f = wraps ? NSTextField(wrappingLabelWithString: "") : NSTextField(labelWithString: "")
    f.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    f.textColor = color
    f.isSelectable = selectable
    f.drawsBackground = false
    f.isBordered = false
    if !wraps {
        f.lineBreakMode = .byTruncatingTail
        f.maximumNumberOfLines = 1
    }
    return f
}

/// 文本框在给定宽度下的实际尺寸（与绘制一致）
func agentFit(_ f: NSTextField, width: CGFloat) -> NSSize {
    f.preferredMaxLayoutWidth = width
    let s = f.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)) ?? .zero
    return NSSize(width: ceil(min(s.width, width)), height: ceil(s.height))
}

func agentSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold) -> NSImage? {
    (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil))?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

/// 点按切换（鼠标点击 + 随航触摸）
func agentAddTap(_ view: NSView, target: AnyObject, action: Selector) {
    let g = NSClickGestureRecognizer(target: target, action: action)
    g.allowedTouchTypes = [.direct]
    view.addGestureRecognizer(g)
}

// MARK: 提示行（错误 / 权限处理结果）

final class AgentNoteView: AgentItemView {
    /// progress：Agent 动手前说的话（「我查一下明天两地的天气。」），记在过程里，不进结论；
    /// info：TapKite 自己记的一行（试跑结束之类，样子和 progress 一样，但不是 Agent 说的话）
    enum Style { case error, allowed, denied, progress, info }
    private let icon = NSImageView()
    private let label: NSTextField
    let style: Style
    var text: String { label.stringValue }

    init(style: Style, text: String) {
        self.style = style
        label = agentLabel(size: 12.5, weight: style == .error ? .medium : .regular,
                           color: style == .error ? .systemRed : .secondaryLabelColor, selectable: true)
        super.init(frame: .zero)
        switch style {
        case .progress, .info:
            icon.image = agentSymbol("text.bubble", size: 11.5, weight: .medium)
            icon.contentTintColor = .tertiaryLabelColor
        case .error:
            icon.image = agentSymbol("exclamationmark.triangle.fill", size: 12)
            icon.contentTintColor = .systemRed
        case .allowed:
            icon.image = agentSymbol("checkmark.shield.fill", size: 12)
            icon.contentTintColor = .systemGreen
        case .denied:
            icon.image = agentSymbol("xmark.shield.fill", size: 12)
            icon.contentTintColor = .secondaryLabelColor
        }
        label.stringValue = text
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 字建好就不变：同样的宽度不再量（过程里几百行，卡片每动一下都全部重量）
    private var measured: (width: CGFloat, height: CGFloat)?

    override func measure(width: CGFloat) -> CGFloat {
        if let m = measured, m.width == width { return m.height }
        icon.frame = NSRect(x: 0, y: 1, width: 16, height: 16)
        let s = agentFit(label, width: width - 22)
        label.frame = NSRect(x: 22, y: 0, width: width - 22, height: s.height)
        let h = max(18, s.height)
        measured = (width, h)
        return h
    }
}

// MARK: 转圈指示（CA，与 HUD 处理中光圈同一语言）

final class AgentSpinner: NSView {
    private let arc = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 1.8
        arc.lineCap = .round
        arc.strokeEnd = 0.72
        layer?.addSublayer(arc)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 13, height: 13)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        arc.strokeColor = answerCG(.controlAccentColor)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setAnimating(_ on: Bool) {
        if on {
            guard arc.animation(forKey: "spin") == nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = -2 * Double.pi
            a.duration = 0.8
            a.repeatCount = .infinity
            arc.add(a, forKey: "spin")
        } else {
            arc.removeAnimation(forKey: "spin")
        }
    }
}
