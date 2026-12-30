// AgentRailLegacyHeader.swift — 卡片栏里几行一条的块：栏头，摊开成两列 / 摊开一摞时上面那一行
//（旧排法：应用里已经是卡片夹，只有 AnswerDemo 还走；要删时 AgentRailLegacy*.swift 一起删）
import Cocoa

// MARK: - 栏头：卡片 N · ● k 件等你 · 摊开 / 收起 / 摞起

final class AgentRailHeaderBlock: AIGlassBlock {
    var onMode: ((AgentRailModel.Mode) -> Void)?
    private(set) var model: AgentRailModel.Header?
    private let countText = AgentShellText()
    private let waitDot = AgentShellFlipped()
    private let waitText = AgentShellText()
    private let seg = AgentShellFlipped()
    private var segs: [(mode: AgentRailModel.Mode, tap: AgentShellTap, text: AgentShellText)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in AgentRailLegacyGeometry.headerHeight }
        contentView.addSubview(countText)
        waitDot.wantsLayer = true
        waitDot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.cornerRadius = 3
        waitDot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.shadowOpacity = 0.9
        waitDot.layer?.shadowRadius = 4
        waitDot.layer?.shadowOffset = .zero
        contentView.addSubview(waitDot)
        contentView.addSubview(waitText)
        seg.wantsLayer = true
        seg.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        seg.layer?.cornerCurve = .continuous
        contentView.addSubview(seg)
        for m in AgentRailModel.Mode.allCases {
            let t = AgentShellTap(label: m.title)
            let tx = AgentShellText()
            t.addSubview(tx)
            t.hoverColor = nil
            t.pressColor = NSColor(white: 1, alpha: 0.1)
            t.onPress = { [weak self] in self?.onMode?(m) }
            seg.addSubview(t)
            segs.append((m, t, tx))
        }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("卡片栏")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: AgentRailLegacyGeometry.headerHeight)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ h: AgentRailModel.Header) {
        guard h != model else { return }
        model = h
        let c = NSMutableAttributedString(attributedString: AgentShellStyle.text("卡片 ", AgentShellStyle.font(12), AgentShellStyle.t3))
        c.append(AgentShellStyle.text("\(h.count)", .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), AgentShellStyle.t1))
        countText.text = c
        waitText.text = AgentShellStyle.text("\(h.waiting) 件等你", AgentShellStyle.font(12), AgentShellStyle.amber)
        waitDot.isHidden = h.waiting == 0
        waitText.isHidden = h.waiting == 0
        for s in segs {
            let on = s.mode == h.mode
            s.text.text = AgentShellStyle.text(s.mode.title, AgentShellStyle.font(12), on ? AgentShellStyle.t1 : AgentShellStyle.t2)
            s.tap.baseColor = on ? NSColor(white: 1, alpha: 0.17) : .clear
            s.tap.setAccessibilityValue(on ? "当前" : nil)
            s.tap.setAccessibilitySelected(on)
        }
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        let cs = countText.naturalSize
        countText.frame = NSRect(x: 14, y: floor((b.height - cs.height) / 2), width: cs.width, height: cs.height)
        let ws = waitText.naturalSize
        let wx = countText.frame.maxX + 10
        waitDot.frame = NSRect(x: wx, y: floor(b.height / 2 - 3), width: 6, height: 6)
        waitText.frame = NSRect(x: wx + 11, y: floor((b.height - ws.height) / 2), width: ws.width, height: ws.height)
        // 分段：每段左右 10、上下 3，外面一圈 2
        var x: CGFloat = 2
        var h: CGFloat = 0
        for s in segs {
            let ts = s.text.naturalSize
            let w = ceil(ts.width) + 20
            h = max(h, ceil(ts.height) + 6)
            s.tap.frame = NSRect(x: x, y: 2, width: w, height: ceil(ts.height) + 6)
            s.text.frame = NSRect(x: 10, y: 3, width: ceil(ts.width), height: ceil(ts.height))
            s.tap.layer?.cornerRadius = s.tap.frame.height / 2
            x += w
        }
        let sw = x + 2, sh = h + 4
        seg.frame = NSRect(x: b.width - 6 - sw, y: floor((b.height - sh) / 2), width: sw, height: sh)
        seg.layer?.cornerRadius = sh / 2
    }

    /// 测试用：某个模式的那一段
    func segment(_ m: AgentRailModel.Mode) -> AgentShellTap? { segs.first { $0.mode == m }?.tap }
}

// MARK: - 两列时外面那列的一小块：N 张结果卡摊在左边 · 收成一摞

final class AgentSpreadBlock: AIGlassBlock {
    var onCollapse: (() -> Void)?
    private let text = AgentShellText()
    let collapseButton = AgentShellTextButton("收成一摞", size: 11.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        contentView.addSubview(text)
        contentView.addSubview(collapseButton)
        collapseButton.onPress = { [weak self] in self?.onCollapse?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// side：卡片栏在中间一列的哪边（放右边 → 结果卡在里面那列 = 左边）
    func update(count: Int, side: AgentRail.Side) {
        text.text = AgentShellStyle.text("\(count) 张结果卡摊在\(side == .left ? "右" : "左")边", AgentShellStyle.font(11.5), AgentShellStyle.t3)
        setAccessibilityLabel(text.text.string)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        let s = text.naturalSize
        text.frame = NSRect(x: 8, y: floor((b.height - s.height) / 2), width: min(s.width, b.width - 100), height: s.height)
        let bs = collapseButton.preferredSize
        collapseButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
    }
}

// MARK: - 一摞摊开时上面那一行：● 还有 N 件要你拍板 · 挑一张先处理 …… 收起

final class AgentDeckSpreadBlock: AIGlassBlock {
    var onCollapse: (() -> Void)?
    private let dot = AgentShellFlipped()
    private let text = AgentShellText()
    let collapseButton = AgentShellTextButton("收起", size: 11.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        contentView.addSubview(dot)
        contentView.addSubview(text)
        contentView.addSubview(collapseButton)
        collapseButton.setAccessibilityLabel("叠回一摞")
        collapseButton.onPress = { [weak self] in self?.onCollapse?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(count: Int) {
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("还有 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(count)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        t.append(AgentShellStyle.text(" 件要你拍板 · 挑一张先处理", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        text.text = t
        setAccessibilityLabel(t.string)
        needsLayout = true
    }

    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        dot.frame = NSRect(x: 8, y: floor((b.height - 7) / 2), width: 7, height: 7)
        let s = text.naturalSize
        text.frame = NSRect(x: 23, y: floor((b.height - s.height) / 2), width: min(s.width, b.width - 100), height: s.height)
        let bs = collapseButton.preferredSize
        collapseButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
    }
}
