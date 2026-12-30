// AgentPartThought.swift — 思考摘要（灰色小字，默认只显示最后两行，点按展开 / 收起）
import Cocoa

final class AgentThoughtView: AgentItemView {
    var text = "" { didSet { if text != oldValue { cache = nil } } }
    var onToggle: (() -> Void)?
    private var expanded = false
    private let icon = NSImageView()
    private let title = agentLabel(size: 11.5, weight: .semibold, color: .secondaryLabelColor, wraps: false)
    private let chevron = NSImageView()
    private let body = agentLabel(size: 12, color: .secondaryLabelColor)
    private var cache: (width: CGFloat, expanded: Bool, height: CGFloat)?

    init() {
        super.init(frame: .zero)
        icon.image = agentSymbol("brain", size: 11)
        icon.contentTintColor = .tertiaryLabelColor
        title.stringValue = "思考"
        chevron.contentTintColor = .tertiaryLabelColor
        [icon, title, chevron, body].forEach(addSubview)
        agentAddTap(self, target: self, action: #selector(toggle(_:)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("展开或收起思考")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc private func toggle(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        flip()
    }

    override func accessibilityPerformPress() -> Bool { flip(); return true }

    private func flip() {
        expanded.toggle()
        cache = nil
        onToggle?()
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let c = cache, c.width == width, c.expanded == expanded { return c.height }
        chevron.image = agentSymbol(expanded ? "chevron.down" : "chevron.right", size: 9)
        icon.frame = NSRect(x: 0, y: 1, width: 14, height: 14)
        let tw = agentFit(title, width: 200).width + 2
        title.frame = NSRect(x: 18, y: 0, width: tw, height: 16)
        chevron.frame = NSRect(x: 18 + tw + 4, y: 3, width: 10, height: 10)
        let bodyWidth = width - 18
        body.stringValue = expanded ? text : collapsedText(width: bodyWidth)
        let s = agentFit(body, width: bodyWidth)
        body.frame = NSRect(x: 18, y: 20, width: bodyWidth, height: s.height)
        let h = 20 + s.height
        cache = (width, expanded, h)
        return h
    }

    /// 只保留最后两行：先取最后两段，仍超过两行时从开头截掉，前面加「…」
    private func collapsedText(width: CGFloat) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return "" }
        func height(_ s: String) -> CGFloat {
            body.stringValue = s
            return agentFit(body, width: width).height
        }
        let oneLine = height("测")
        let limit = oneLine * 2 + oneLine * 0.5
        let tail = lines.suffix(2).joined(separator: "\n")
        let prefix = lines.count > 2 ? "…" : ""
        if height(prefix + tail) <= limit { return prefix + tail }
        let chars = Array(tail)
        var lo = 1, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if height("…" + String(chars.suffix(mid))) <= limit { lo = mid } else { hi = mid - 1 }
        }
        return "…" + String(chars.suffix(lo))
    }
}
