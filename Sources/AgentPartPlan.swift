// AgentPartPlan.swift — 计划（待办）
import Cocoa

final class AgentPlanView: AgentItemView {
    var items: [(content: String, status: String)] = [] { didSet { rebuild() } }
    private let icon = NSImageView()
    private let title = agentLabel(size: 11.5, weight: .semibold, color: .secondaryLabelColor, wraps: false)
    private let list = agentLabel(size: 12.5)

    init() {
        super.init(frame: .zero)
        icon.image = agentSymbol("checklist", size: 11)
        icon.contentTintColor = .tertiaryLabelColor
        title.stringValue = "计划"
        [icon, title, list].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private func rebuild() {
        let font = NSFont.systemFont(ofSize: 12.5)
        let p = NSMutableParagraphStyle()
        p.headIndent = 18
        p.tabStops = [NSTextTab(textAlignment: .left, location: 18)]
        p.paragraphSpacing = 3
        let out = NSMutableAttributedString()
        for (i, item) in items.enumerated() {
            let (marker, markerColor, textColor): (String, NSColor, NSColor)
            switch item.status {
            case "completed", "done": (marker, markerColor, textColor) = ("✓", .systemGreen, .secondaryLabelColor)
            case "in_progress", "running": (marker, markerColor, textColor) = ("●", .controlAccentColor, .labelColor)
            default: (marker, markerColor, textColor) = ("○", .tertiaryLabelColor, .labelColor)
            }
            out.append(NSAttributedString(string: marker + "\t", attributes: [.font: font, .foregroundColor: markerColor]))
            out.append(NSAttributedString(string: item.content + (i < items.count - 1 ? "\n" : ""),
                                          attributes: [.font: font, .foregroundColor: textColor]))
        }
        out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
        list.attributedStringValue = out
    }

    override func measure(width: CGFloat) -> CGFloat {
        icon.frame = NSRect(x: 0, y: 1, width: 14, height: 14)
        title.frame = NSRect(x: 18, y: 0, width: width - 18, height: 16)
        let s = agentFit(list, width: width)
        list.frame = NSRect(x: 0, y: 21, width: width, height: s.height)
        return 21 + s.height
    }
}
