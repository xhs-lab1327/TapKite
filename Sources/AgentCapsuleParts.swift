// AgentCapsuleParts.swift — 输入胶囊里的两种小标签：插在句子里的、输入框上面那一排的
import Cocoa

fileprivate typealias S = AgentShellStyle

/// 输入框句子里的一个小标签（附件字符）：带上的一样东西。样子和字条里的一样
final class AgentCapsuleToken: NSTextAttachmentCell {
    let id: Int
    /// 上面写的字（NSCell 自己有个 title，不用它）
    var label: String
    var symbol: String
    /// 还在看（「正在看这里…」）：淡一些
    var dim: Bool

    /// 不比输入框的一行字高：插了标签这一行不变高，胶囊不跟着跳
    static let height: CGFloat = 15
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    /// 字最宽这么多，再长截掉（鼠标停上去看全的）
    private static let maxTitle: CGFloat = 150
    private static let margin: CGFloat = 2
    private static let iconSide: CGFloat = 12

    init(id: Int, label: String, symbol: String, dim: Bool) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.dim = dim
        super.init(textCell: "")
    }

    /// 从剪贴板回来的（剪切再粘贴）认不出是哪一样：当成不认识的对象字符，输入框自己会去掉
    required init(coder: NSCoder) {
        id = -1
        label = ""
        symbol = "questionmark"
        dim = true
        super.init(coder: coder)
    }

    /// NSCell 默认的复制是按位拷贝，Swift 的存储属性经不起：自己重新建一个
    override func copy(with zone: NSZone? = nil) -> Any { AgentCapsuleToken(id: id, label: label, symbol: symbol, dim: dim) }

    private var titleWidth: CGFloat { min(ceil((label as NSString).size(withAttributes: [.font: Self.font]).width), Self.maxTitle) }

    override func cellSize() -> NSSize {
        NSSize(width: Self.margin * 2 + 6 + Self.iconSide + 4 + titleWidth + 7, height: Self.height)
    }

    /// 往基线下面沉一点：和旁边 13.5pt 的字上下居中
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -3) }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        let pill = frame.insetBy(dx: Self.margin, dy: 0)
        NSColor.white.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
        let box = NSRect(x: pill.minX + 6, y: pill.midY - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(dim ? 0.45 : 0.75)]))
        if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let size = glyph.size
            let k = min(1, box.width / max(size.width, 1), box.height / max(size.height, 1))
            let r = NSRect(x: box.midX - size.width * k / 2, y: box.midY - size.height * k / 2, width: size.width * k, height: size.height * k)
            glyph.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: label, attributes: [.font: Self.font, .paragraphStyle: style,
                                                                  .foregroundColor: NSColor.white.withAlphaComponent(dim ? 0.55 : 0.92)])
        let size = text.size()
        text.draw(with: NSRect(x: box.maxX + 4, y: pill.midY - size.height / 2, width: titleWidth + 1, height: size.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// 输入胶囊里的一个小标签：字（前面可以有个图标）+ 右边的 ✕
final class AgentCapsuleChip: AgentShellFlipped {
    static let height = AgentCapsuleLayout.chipHeight
    /// 字最宽多少（再长省略，鼠标停上去看全的）
    static let maxText: CGFloat = 150
    let label = AgentShellText()
    let close = AgentShellTap(label: "去掉")
    private let x = AgentShellImage(symbol: "xmark", size: 9, weight: .bold, color: AgentShellStyle.t2)
    private(set) var chip: AgentInputCapsule.Chip

    init(_ chip: AgentInputCapsule.Chip) {
        self.chip = chip
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
        addSubview(label)
        close.layer?.cornerRadius = 10
        close.hoverColor = NSColor(white: 1, alpha: 0.12)
        close.addSubview(x)
        addSubview(close)
        update(chip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ c: AgentInputCapsule.Chip) {
        chip = c
        let color = c.dim ? S.t2 : S.t1
        let t = NSMutableAttributedString()
        if let symbol = c.symbol { t.append(S.symbolText(symbol, 10, S.t2)); t.append(S.text(" ", S.font(12), color)) }
        t.append(S.text(c.text, S.font(12), color))
        label.text = t
        close.setAccessibilityLabel(c.closeLabel)
        toolTip = c.tip
        needsLayout = true
    }

    /// 这一排最宽 limit 时标签占多宽
    func width(limit: CGFloat) -> CGFloat {
        min(limit, 10 + label.size(Self.maxText).width + 2 + 20 + 3)
    }

    override func layout() {
        super.layout()
        let ts = label.size(max(1, bounds.width - 35))
        label.frame = NSRect(x: 10, y: floor((Self.height - ts.height) / 2), width: ts.width, height: ts.height)
        close.frame = NSRect(x: bounds.width - 3 - 20, y: 3, width: 20, height: 20)
        x.frame = close.bounds
    }
}
