// AgentRailLegacyProcessed.swift — 卡片栏里「处理过 N 件」那一块（一摞里拍过板的）
//（旧排法：应用里已经是卡片夹，只有 AnswerDemo 还走；要删时 AgentRailLegacy*.swift 一起删）
import Cocoa
import QuartzCore

/// 「处理过 N 件」那一块（稿里 .ddl）：上面一行（待发时「N 秒后把这 k 件一起交出去」，否则「处理过 N 件 … 还剩 k 件」），下面每件一行
struct AgentProcessedModel: Equatable {
    enum Phase: Equatable {
        /// 待发：倒计时圈 +「撤销」
        case pending
        /// 交出去了，等回报：转圈
        case sending
        /// 没回报 / 没成功，几秒后自动重试：转圈 + 琥珀小字
        case retrying
        /// 办好了：✓（从别的状态变过来时 ✓ 弹一下、整行绿一下）
        case done
        /// 自动重试 3 次还不行：琥珀一行 +「重试」「改一下」
        case failed
    }
    enum Tone: Equatable { case plain, amber, green, purple }
    struct Row: Equatable {
        var id: String
        var title: String
        var line: String
        var phase: Phase
        /// 原卡点开着（箭头朝上）
        var open = false
    }
    var rows: [Row]
    /// 上面一行右边：「还剩 2 件」/「1 件没成功」/「拍板完了 · 后台还在做 1 件」/「都处理完了」
    var right: String?
    var rightTone: Tone = .plain
    /// 后台在做几件（左边「处理过 N 件 · 后台在做 k 件」，还有没拍的时候才写）
    var background = 0
    /// 待发的几件什么时候交出去（CACurrentMediaTime）、这一批计时从多久开始倒数（倒计时圈按它画；再拍一件就重来）
    var due: CFTimeInterval?
    var window: TimeInterval = 5
    var pendingCount: Int { rows.filter { $0.phase == .pending }.count }
}

// MARK: - 「处理过 N 件」（稿里 .ddl / .ddh / .ddr）

final class AgentProcessedBlock: AIGlassBlock {
    var onUndo: ((String) -> Void)?
    var onRetry: ((String) -> Void)?
    var onFix: ((String) -> Void)?
    var onOpen: ((String) -> Void)?
    private(set) var model: AgentProcessedModel?
    private let left = AgentShellText()
    private let right = AgentShellText()
    private var rows: [AgentProcessedRowView] = []
    private var phases: [String: AgentProcessedModel.Phase] = [:]
    private var ticker: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        contentView.addSubview(left)
        contentView.addSubview(right)
        measureContent = { [weak self] w in self?.layoutRows(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("处理过")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit { ticker?.invalidate() }

    func update(_ m: AgentProcessedModel) {
        let old = model
        model = m
        if old?.rows != m.rows {
            // 行没变的照用（倒计时圈、转圈不重启）；变了的换新的
            var keep: [String: AgentProcessedRowView] = [:]
            for r in rows { keep[r.row.id] = r }
            rows = m.rows.map { row in
                if let v = keep[row.id], v.row == row { keep[row.id] = nil; return v }
                let v = AgentProcessedRowView(row: row)
                v.onUndo = { [weak self] in self?.onUndo?(row.id) }
                v.onRetry = { [weak self] in self?.onRetry?(row.id) }
                v.onFix = { [weak self] in self?.onFix?(row.id) }
                v.onOpen = { [weak self] in self?.onOpen?(row.id) }
                contentView.addSubview(v)
                // 回报办好了：✓ 弹一下、整行绿一下
                if row.phase == .done, let was = phases[row.id], was != .done { v.flashDone() }
                return v
            }
            for (_, v) in keep { v.removeFromSuperview() }
        }
        for r in m.rows { phases[r.id] = r.phase }
        for v in rows where v.row.phase == .pending { v.setCountdown(due: m.due, window: m.window) }
        refreshHead()
        if m.due != nil && m.pendingCount > 0 {
            if ticker == nil {
                let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.refreshHead() }
                RunLoop.main.add(t, forMode: .common)
                ticker = t
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 上面那行：待发时「N 秒后把这 k 件一起交出去」（每 0.1 秒数一次），否则「处理过 N 件 · 后台在做 k 件」；右边「还剩 2 件」等
    private func refreshHead() {
        guard let m = model else { return }
        let f = AgentShellStyle.font(11.5)
        let l: NSMutableAttributedString
        if let due = m.due, m.pendingCount > 0 {
            let n = max(0, Int(ceil(due - CACurrentMediaTime())))
            l = NSMutableAttributedString(attributedString: AgentShellStyle.text("\(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
            l.append(AgentShellStyle.text(" 秒后把这 \(m.pendingCount) 件一起交出去", f, AgentShellStyle.t1))
        } else {
            l = NSMutableAttributedString(attributedString: AgentShellStyle.text("处理过 \(m.rows.count) 件", f, AgentShellStyle.t3))
            if m.background > 0 {
                l.append(AgentShellStyle.text(" · ", f, AgentShellStyle.t3))
                l.append(AgentShellStyle.text("后台在做 \(m.background) 件", f, AgentShellStyle.rgb(0xc9b8ff)))
            }
        }
        if l.string != left.text.string { left.text = l; needsLayout = true }
        let color: NSColor
        switch m.rightTone {
        case .plain: color = AgentShellStyle.t3
        case .amber: color = AgentShellStyle.rgb(0xffd28a)
        case .green: color = AgentShellStyle.green
        case .purple: color = AgentShellStyle.rgb(0xc9b8ff)
        }
        let r = AgentShellStyle.text(m.right ?? "", f, color)
        if r.string != right.text.string || right.text.length == 0 { right.text = r; right.isHidden = (m.right ?? "").isEmpty; needsLayout = true }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: AgentRail.width, height: fittingHeight(forWidth: AgentRail.width)) }

    override func layoutContent() { _ = layoutRows(contentView.bounds.width) }

    private func layoutRows(_ w: CGFloat) -> CGFloat {
        let ls = left.naturalSize, rs = right.naturalSize
        right.frame = NSRect(x: w - 8 - rs.width, y: 2, width: rs.width, height: rs.height)
        left.frame = NSRect(x: 8, y: 2, width: min(ls.width, max(0, w - 16 - (right.isHidden ? 0 : rs.width + 10))), height: ls.height)
        var y = 2 + max(ls.height, rs.height) + 3
        for r in rows {
            let h = r.height(forWidth: w)
            r.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        return y
    }

    /// 某一行在本块坐标里的位置（飞进来的落点）
    func rowRect(for id: String) -> NSRect? {
        guard let r = rows.first(where: { $0.row.id == id }) else { return nil }
        return convert(r.frame, from: contentView)
    }

    /// 上面那行左右两边写的字（测试用）
    var headText: String { left.text.string + (right.isHidden ? "" : " | " + right.text.string) }
    /// 各行（测试用）
    var rowViews: [AgentProcessedRowView] { rows }
}

/// 「处理过」里的一行：倒计时圈 / 转圈 / ✓ / 琥珀 ! + 标题 + 一行字 +「撤销」/「重试」「改一下」/ 箭头
final class AgentProcessedRowView: AgentShellFlipped {
    let row: AgentProcessedModel.Row
    var onUndo: (() -> Void)?
    var onRetry: (() -> Void)?
    var onFix: (() -> Void)?
    var onOpen: (() -> Void)?
    private let tap: AgentShellTap
    private let lead: NSView
    private let ring: AgentCountdownRing?
    private let title = AgentShellText()
    private let line: AgentShellText
    private var pills: [AgentShellTap] = []
    private let chevron: AgentShellImage?

    init(row: AgentProcessedModel.Row) {
        self.row = row
        let fail = row.phase == .failed
        tap = AgentShellTap(label: row.title)
        switch row.phase {
        case .pending:
            let r = AgentCountdownRing()
            ring = r
            lead = r
        case .sending, .retrying:
            ring = nil
            lead = AgentShellSpinner(side: 16)
        case .done:
            ring = nil
            let c = AgentShellFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = AgentShellStyle.green.withAlphaComponent(0.16).cgColor
            let ck = AgentShellImage(symbol: "checkmark", size: 8.5, weight: .bold, color: AgentShellStyle.green)
            ck.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
            c.addSubview(ck)
            lead = c
        case .failed:
            ring = nil
            let c = AgentShellFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = AgentShellStyle.amber.cgColor
            let t = AgentShellText(AgentShellStyle.text("!", .systemFont(ofSize: 11, weight: .bold), AgentShellStyle.ink))
            let ts = t.naturalSize
            t.frame = NSRect(x: floor((18 - ts.width) / 2), y: floor((18 - ts.height) / 2), width: ts.width, height: ts.height)
            c.addSubview(t)
            lead = c
        }
        title.text = AgentShellStyle.text(row.title, AgentShellStyle.font(12.5, .medium), AgentShellStyle.t1)
        let lc: NSColor = row.phase == .retrying || fail ? AgentShellStyle.rgb(0xffd28a) : row.phase == .done ? AgentShellStyle.t3 : AgentShellStyle.t2
        line = AgentShellText(AgentShellStyle.text(row.line, AgentShellStyle.font(12.5), lc, wrap: fail, lineHeight: 1.4), wraps: fail)
        chevron = row.phase == .pending || fail ? nil
            : AgentShellImage(symbol: row.open ? "chevron.up" : "chevron.down", size: 11, weight: .semibold, color: AgentShellStyle.t3)
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 30))
        tap.layer?.cornerRadius = 12
        tap.hoverColor = row.phase == .pending ? nil : NSColor(white: 1, alpha: 0.05)
        tap.pressColor = row.phase == .pending ? nil : NSColor(white: 1, alpha: 0.09)
        if fail {
            tap.baseColor = AgentShellStyle.amber.withAlphaComponent(0.09)
            tap.hoverColor = AgentShellStyle.amber.withAlphaComponent(0.12)
            tap.layer?.borderWidth = 1
            tap.layer?.borderColor = AgentShellStyle.amber.withAlphaComponent(0.32).cgColor
        }
        if row.phase != .pending && !fail { tap.onPress = { [weak self] in self?.onOpen?() } }
        tap.setAccessibilityValue(row.line)
        addSubview(tap)
        [lead, title, line].forEach(tap.addSubview)
        if let chevron { tap.addSubview(chevron) }
        func pill(_ text: String, _ label: String, _ action: @escaping () -> Void) -> AgentShellTap {
            let p = AgentShellTap(label: label)
            let t = AgentShellText(AgentShellStyle.text(text, AgentShellStyle.font(11.5), AgentShellStyle.t1))
            p.addSubview(t)
            p.baseColor = NSColor(white: 1, alpha: 0.1)
            p.hoverColor = NSColor(white: 1, alpha: 0.17)
            p.pressColor = NSColor(white: 1, alpha: 0.22)
            p.onPress = action
            tap.addSubview(p)
            return p
        }
        switch row.phase {
        case .pending: pills = [pill("撤销", "撤销：" + row.title) { [weak self] in self?.onUndo?() }]
        case .failed:
            pills = [pill("重试", "重试：" + row.title) { [weak self] in self?.onRetry?() },
                     pill("改一下", "改一下：" + row.title) { [weak self] in self?.onFix?() }]
        default: break
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setCountdown(due: CFTimeInterval?, window: TimeInterval) { ring?.set(due: due, window: window) }

    /// 倒计时圈现在还剩几成（测试用；不是待发的行 nil）
    var countdownFraction: CGFloat? { ring?.fraction }
    /// 这一行后面的按钮（测试用）
    var pillLabels: [String] { pills.compactMap { $0.accessibilityLabel() } }

    func height(forWidth w: CGFloat) -> CGFloat {
        guard row.phase == .failed else { return 30 }
        let s = line.size(max(20, w - 16 - 27))
        return 30 + ceil(s.height) + 4
    }

    /// 办好了：✓ 弹一下、整行绿一下
    func flashDone() {
        guard !AgentShellStyle.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = AgentShellStyle.green.withAlphaComponent(0.22).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = AIMotion.flashRow
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        AIMotion.layer(tap)?.add(a, forKey: "flash")
        if let l = AIMotion.layer(lead) {
            let p = CASpringAnimation(keyPath: "transform.scale")
            p.fromValue = 0.4
            p.toValue = 1
            p.stiffness = 300
            p.damping = 12
            p.duration = p.settlingDuration
            l.add(p, forKey: "pop")
        }
    }

    override func layout() {
        super.layout()
        tap.frame = bounds
        let w = bounds.width, rowH: CGFloat = 30
        lead.frame = NSRect(x: 8, y: floor((rowH - 18) / 2), width: 18, height: 18)
        var right = w - 8
        if let chevron {
            chevron.frame = NSRect(x: w - 8 - 15, y: floor((rowH - 15) / 2), width: 15, height: 15)
            right = chevron.frame.minX - 9
        }
        for p in pills.reversed() {
            let t = p.subviews.compactMap { $0 as? AgentShellText }.first
            let ts = t?.naturalSize ?? .zero
            let pw = ceil(ts.width) + 20, ph: CGFloat = 22
            p.frame = NSRect(x: right - pw, y: floor((rowH - ph) / 2), width: pw, height: ph)
            p.layer?.cornerRadius = ph / 2
            t?.frame = NSRect(x: 10, y: floor((ph - ts.height) / 2), width: ceil(ts.width), height: ts.height)
            right = p.frame.minX - 6
        }
        let x0: CGFloat = 8 + 18 + 9
        let ts = title.naturalSize
        if row.phase == .failed {
            title.frame = NSRect(x: x0, y: floor((rowH - ts.height) / 2), width: min(ts.width, max(0, right - 3 - x0)), height: ts.height)
            let s = line.size(max(20, w - 8 - x0))
            line.frame = NSRect(x: x0, y: rowH - 4, width: max(20, w - 8 - x0), height: s.height)
        } else {
            let tw = min(ts.width, (w - 16) * 0.48)
            title.frame = NSRect(x: x0, y: floor((rowH - ts.height) / 2), width: tw, height: ts.height)
            let lx = title.frame.maxX + 9
            let ls = line.naturalSize
            line.frame = NSRect(x: lx, y: floor((rowH - ls.height) / 2), width: max(0, min(ls.width, right - 3 - lx)), height: ls.height)
            line.isHidden = right - lx < 16
        }
    }
}

/// 倒计时圈（稿里 .ring）：一圈白线，到交出去时转完；再拍一件、计时重来时从满的重新开始
final class AgentCountdownRing: AgentShellFlipped {
    private let bg = CAShapeLayer()
    private let fg = CAShapeLayer()
    private var due: CFTimeInterval?
    private var span: TimeInterval = 5

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        wantsLayer = true
        for (l, c) in [(bg, NSColor(white: 1, alpha: 0.14)), (fg, NSColor.white)] {
            l.fillColor = nil
            l.strokeColor = c.cgColor
            l.lineWidth = 2.2
            l.lineCap = .round
            layer?.addSublayer(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 现在还剩几成（1 = 满，0 = 到点）
    var fraction: CGFloat {
        guard let due, span > 0 else { return 0 }
        return CGFloat(max(0, min(1, (due - CACurrentMediaTime()) / span)))
    }

    func set(due: CFTimeInterval?, window: TimeInterval) {
        guard due != self.due || window != span else { return }
        self.due = due
        span = window
        animate()
    }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: 1.6, dy: 1.6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 从 12 点开始，顺时针转完（翻转的图层：路径按逆时针画出来就是顺时针）
        let p = CGMutablePath()
        let c = CGPoint(x: r.midX, y: r.midY), rad = r.width / 2
        p.addArc(center: c, radius: rad, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi, clockwise: false)
        for l in [bg, fg] { l.frame = bounds; l.path = p }
        CATransaction.commit()
    }

    private func animate() {
        fg.removeAnimation(forKey: "drain")
        let f = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fg.strokeEnd = 0
        CATransaction.commit()
        guard let due, f > 0 else { return }
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = f
        a.toValue = 0
        a.duration = max(0.05, due - CACurrentMediaTime())
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        fg.add(a, forKey: "drain")
    }
}
