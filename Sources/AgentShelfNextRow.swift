// AgentShelfNextRow.swift — 「下一个等你的」（展开着的完整卡上，输入胶囊上面，不跟着滚）
import Cocoa
import QuartzCore

fileprivate typealias SS = AgentShellStyle

final class AgentNextWaitingBlock: AIGlassBlock {
    static let height: CGFloat = 42
    var onTap: (() -> Void)?
    private let tap = AgentShellTap(label: "下一个等你的")
    private var icons: [AgentShellImage] = []
    private let text = AgentShellText()
    private let dot = CALayer()
    private let chev = AgentShellImage(symbol: "chevron.right", size: 11, weight: .semibold, color: AgentShellStyle.t3)
    private(set) var model: AgentNextWaiting?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        tap.onPress = { [weak self] in self?.onTap?() }
        tap.layer?.cornerRadius = 22
        contentView.addSubview(tap)
        tap.addSubview(text)
        tap.addSubview(chev)
        dot.backgroundColor = SS.amber.cgColor
        dot.cornerRadius = 3.5
        dot.shadowColor = SS.amber.cgColor
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 4
        dot.shadowOffset = .zero
        tap.layer?.addSublayer(dot)
        setAccessibilityElement(false)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: AgentNextWaitingBlock.height)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ m: AgentNextWaiting) {
        guard m != model else { return }
        model = m
        icons.forEach { $0.removeFromSuperview() }
        icons = m.bundleIDs.prefix(3).map { b in
            let v = AgentShellImage()
            v.wantsLayer = true
            v.layer?.cornerRadius = 4
            v.layer?.masksToBounds = true
            if let b, let img = SS.appIcon(b) { v.image = img; v.imageScaling = .scaleProportionallyUpOrDown }
            else { v.image = SS.symbol("sparkles", 9, .semibold); v.contentTintColor = .controlAccentColor; v.imageScaling = .scaleNone }
            tap.addSubview(v)
            return v
        }
        let s = NSMutableAttributedString(attributedString: SS.text("下一个等你的：", SS.font(12.5), SS.t3))
        s.append(SS.text(m.topic, SS.font(12.5, .medium), SS.t1))
        if m.count > 1 { s.append(SS.text(" · 共 \(m.count) 个", SS.font(12.5), SS.t3)) }
        text.text = s
        tap.setAccessibilityLabel("下一个等你的：" + m.topic)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        var x: CGFloat = 12
        for (i, v) in icons.enumerated() {
            v.frame = NSRect(x: x + CGFloat(i) * 11, y: floor((b.height - 18) / 2), width: 18, height: 18)
        }
        if !icons.isEmpty { x += CGFloat(icons.count - 1) * 11 + 18 + 8 }
        let cw: CGFloat = 14
        chev.frame = NSRect(x: b.width - 12 - cw, y: floor((b.height - 14) / 2), width: cw, height: 14)
        let dx = chev.frame.minX - 8 - 7
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: dx, y: floor((b.height - 7) / 2), width: 7, height: 7)
        CATransaction.commit()
        let ts = text.size(max(0, dx - 8 - x))
        text.frame = NSRect(x: x, y: floor((b.height - ts.height) / 2), width: ts.width, height: ts.height)
    }
}
