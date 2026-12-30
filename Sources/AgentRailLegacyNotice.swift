// AgentRailLegacyNotice.swift — 卡片栏里的提示：底边那条「新到 N 条」，结果卡下面「还有 N 张留在上一轮」
//（旧排法：应用里已经是卡片夹，只有 AnswerDemo 还走；要删时 AgentRailLegacy*.swift 一起删）
import Cocoa

// MARK: - 底边那条：● 新到 N 条 · 最后一条 ⌄（稿里 .rnq .nqr.nwr）

final class AgentRailNoticeBlock: AIGlassBlock {
    var onTap: (() -> Void)?
    private(set) var model: AgentRailModel.Notice?
    let tap = AgentShellTap(label: "新到")
    private let dot = AgentShellFlipped()
    private let text = AgentShellText()
    private let arrow = AgentShellImage(symbol: "chevron.down", size: 12, weight: .semibold, color: AgentShellStyle.t3)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in AgentRailLegacyGeometry.noticeHeight }
        tap.hoverColor = NSColor(white: 1, alpha: 0.04)
        tap.pressColor = NSColor(white: 1, alpha: 0.08)
        tap.onPress = { [weak self] in self?.onTap?() }
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        contentView.addSubview(tap)
        [dot, text, arrow].forEach(tap.addSubview)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: AgentRailLegacyGeometry.noticeHeight)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ n: AgentRailModel.Notice) {
        guard n != model else { return }
        let flip = model.map { $0.up != n.up } ?? false
        model = n
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text(n.text, AgentShellStyle.font(12.5, .medium), AgentShellStyle.t1))
        if !n.line.isEmpty { t.append(AgentShellStyle.text(" · " + n.line, AgentShellStyle.font(12.5), AgentShellStyle.t3)) }
        text.text = t
        tap.setAccessibilityLabel(t.string)
        tap.setAccessibilityHelp(n.up ? "滚上去看" : "滚下去看")
        arrow.image = AgentShellStyle.symbol(n.up ? "chevron.up" : "chevron.down", 12, .semibold)
        if flip, !AgentShellStyle.reduceMotion {
            arrow.wantsLayer = true
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.2
            a.toValue = 1
            a.duration = AIMotion.switchNormal
            AIMotion.layer(arrow)?.add(a, forKey: "flip")
        }
        needsLayout = true
    }

    /// 现在写的字（测试用）
    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        tap.layer?.cornerRadius = min(22, b.height / 2)
        dot.frame = NSRect(x: 16, y: floor((b.height - 7) / 2), width: 7, height: 7)
        arrow.frame = NSRect(x: b.width - 12 - 16, y: floor((b.height - 16) / 2), width: 16, height: 16)
        let tx: CGFloat = 16 + 7 + 10
        let ts = text.size(max(10, arrow.frame.minX - 8 - tx))
        text.frame = NSRect(x: tx, y: floor((b.height - ts.height) / 2), width: min(ts.width, arrow.frame.minX - 8 - tx), height: ts.height)
    }
}

// MARK: - 结果卡下面那一行：还有 N 张留在上一轮：记忆的改动、这一轮整理 …… 拿回来

/// 你打字开的一轮最多带 8 张，留下的几张不悄悄消失：写明几张、哪几张，点「拿回来」放回这一轮的卡片栏（AgentCardShell.bringBack）
final class AgentLeftBehindBlock: AIGlassBlock {
    var onBringBack: (() -> Void)?
    private let icon = AgentShellImage(symbol: "arrow.uturn.backward", size: 10.5, weight: .semibold, color: AgentShellStyle.t3)
    private let text = AgentShellText()
    let bringButton = AgentShellTextButton("拿回来", size: 11.5)
    private(set) var model: AgentRailModel.LeftBehind?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        contentView.addSubview(icon)
        contentView.addSubview(text)
        contentView.addSubview(bringButton)
        bringButton.onPress = { [weak self] in self?.onBringBack?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ m: AgentRailModel.LeftBehind) {
        guard m != model else { return }
        model = m
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("还有 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(m.count)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        t.append(AgentShellStyle.text(" 张留在上一轮", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        let names = m.titles.filter { !$0.isEmpty }
        if !names.isEmpty { t.append(AgentShellStyle.text("：" + names.joined(separator: "、"), AgentShellStyle.font(11.5), AgentShellStyle.t3)) }
        text.text = t
        setAccessibilityLabel(t.string)
        bringButton.setAccessibilityLabel("把这 \(m.count) 张拿回卡片栏")
        needsLayout = true
    }

    /// 现在写的字（测试用）
    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        icon.frame = NSRect(x: 6, y: floor((b.height - 14) / 2), width: 14, height: 14)
        let bs = bringButton.preferredSize
        bringButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
        let tx: CGFloat = 25
        let s = text.size(max(10, bringButton.frame.minX - 6 - tx))
        text.frame = NSRect(x: tx, y: floor((b.height - s.height) / 2), width: s.width, height: s.height)
    }
}
