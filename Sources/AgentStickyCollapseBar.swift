// AgentStickyCollapseBar.swift — 展开着的长块顶上钉的那条「收起」
import Cocoa

fileprivate typealias S = AgentShellStyle

// MARK: - 展开着的长块：顶上钉一条「收起」

/// 过程 / 往前 N 轮展开得很长、往下滚到标题那行已经看不见时，中间一列顶上钉着的一条（2026-12-08）：
/// 「⌃ 收起 · 过程的标题」，点一下收起那一块、滚回它的标题那行（外壳摆放、决定什么时候露）。整条都能点
final class AgentStickyCollapseBar: AIGlassBlock {
    static let height: CGFloat = 34
    var onTap: (() -> Void)?
    private let tap = AgentShellTap(label: "收起")
    private let icon = AgentShellImage(symbol: "chevron.up", size: 11, weight: .semibold, color: S.t1)
    private let label = AgentShellText()
    private(set) var text = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 17
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 14, height: 8)
        tap.layer?.cornerRadius = 17
        tap.hoverColor = NSColor(white: 1, alpha: 0.07)
        tap.pressColor = NSColor(white: 1, alpha: 0.12)
        tap.pressScales = false
        tap.onPress = { [weak self] in self?.onTap?() }
        tap.addSubview(icon)
        tap.addSubview(label)
        contentView.addSubview(tap)
        measureContent = { _ in Self.height }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 「收起」后面跟着的那一块是什么（过程的标题 /「往前 3 轮」）
    func setText(_ t: String) {
        guard t != text else { return }
        text = t
        let a = NSMutableAttributedString(attributedString: S.text("收起", S.font(12.5, .semibold), S.t1))
        if !t.isEmpty { a.append(S.text(" · " + t, S.font(12.5), S.t2)) }
        label.text = a
        tap.setAccessibilityLabel(t.isEmpty ? "收起" : "收起：" + t)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        icon.frame = NSRect(x: 14, y: floor((b.height - 14) / 2), width: 14, height: 14)
        let s = label.naturalSize
        let w = min(s.width, max(0, b.width - 36 - 14))
        label.frame = NSRect(x: 36, y: floor((b.height - s.height) / 2), width: w, height: s.height)
    }
}
