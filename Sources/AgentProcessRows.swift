// AgentProcessRows.swift — 过程块标题上下的三样：接进来的那一行、计划里的几件、插话。
// 各记各的上次画的是什么：流式输出时每 40ms 刷一次，没变的部分不重建（转圈不会一直重启）
import Cocoa

fileprivate typealias S = AgentShellStyle

// MARK: - 接进来的这一轮：第一行（应用小图标 · 「接着问 · 带上了 …」·「改成新对话」），下面一条细线

final class AgentProcessViaRow: AgentShellFlipped {
    private let icon = NSImageView()
    /// 长的窗口标题最多折成 2 行（第 2 行放不下尾部省略），不再一行截断
    private let label = AgentShellText(wraps: true)
    let splitButton = AgentShellTap(label: "改成新对话")
    private let splitLabel = AgentShellText()
    /// 这一行下面的细线：和这一行并排放在过程块里
    let hair = AgentShellFlipped()
    private var shown: AgentRoundVia?
    /// 点了第一行的「改成新对话」
    var onSplit: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 4
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        splitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)     // 和 AgentRouter.splitTitle 一样（外壳不依赖判断逻辑）
        splitButton.addSubview(splitLabel)
        splitButton.baseColor = NSColor(white: 1, alpha: 0.1)
        splitButton.hoverColor = NSColor(white: 1, alpha: 0.17)
        splitButton.pressColor = NSColor(white: 1, alpha: 0.24)
        splitButton.setAccessibilityHelp("停掉这一轮，原对话回到问之前，这句在长按的地方另开一个新对话")
        splitButton.toolTip = "停掉这一轮，原对话回到问之前，这句在长按的地方另开"
        splitButton.onPress = { [weak self] in self?.onSplit?() }
        hair.wantsLayer = true
        hair.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        [icon, label, splitButton].forEach(addSubview)
        isHidden = true
        hair.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 测试用：第一行「接着问 · 带上了 …」（没有 = nil）
    var line: String? { isHidden ? nil : shown?.text }
    /// 测试用：那段字排成了几行（最多 2）
    var lines: Int { isHidden ? 0 : (label.frame.height > Self.lineHeight + 2 ? 2 : 1) }
    /// 一行、两行有多高：按带汉字的一行量（汉字走 PingFang，比西文字体的行高高一截，按字体的 ascender 算会只放得下一行）
    private static let lineHeight: CGFloat = ceil(S.text("国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    private static let twoLines: CGFloat = ceil(S.text("国A\n国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)

    /// 第一行：标签第一段上色（接着问 绿 / 拿不准 琥珀 / 主会话 白，半粗），其余灰；「带上了」后面的地方亮一点
    func update(_ v: AgentRoundVia?) {
        guard v != shown else { return }
        shown = v
        isHidden = v == nil
        hair.isHidden = v == nil
        guard let v else { return }
        if let b = v.bundleID, let img = S.appIcon(b) {
            icon.image = img
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.contentTintColor = nil
        } else {
            icon.image = S.symbol("arrow.turn.down.right", 10, .semibold)
            icon.imageScaling = .scaleNone
            icon.contentTintColor = S.t2
        }
        let s = NSMutableAttributedString()
        let parts = v.label.components(separatedBy: " · ")
        let lead: NSColor = v.tone == .unsure ? S.amber : v.tone == .main ? .white : S.green
        s.append(S.text(parts[0], S.font(12, .semibold), lead, wrap: true))
        // 上了色的第一段和后面隔一个半角空（照稿里 em 的 margin-right，不写「·」，给地方多留点位置）；读出来的照样是整行字
        if parts.count > 1 { s.append(S.text("\u{2002}" + parts.dropFirst().joined(separator: " · "), S.font(12), S.t2, wrap: true)) }
        if let p = v.place {
            s.append(S.text(AgentRoundVia.lead, S.font(12), S.t2, wrap: true))
            s.append(S.text(p, S.font(12, .medium), S.t1, wrap: true))
            s.append(S.text(AgentRoundVia.tail, S.font(12), S.t2, wrap: true))
        }
        label.text = s
        label.setAccessibilityValue(v.text)
        label.toolTip = v.text
    }

    /// 宽 w 时排好这一行（在块的最上面）和细线，返回这一行多高
    func place(width w: CGFloat) -> CGFloat {
        // 接进来的这一轮：最上面一行 + 一条细线（照稿里 .act.hv .viar：30pt 高，下面 8pt 一条线，再空 10pt）。
        // 窗口标题长的折成 2 行（行跟着变高，图标对齐第一行，「改成新对话」居中）
        let bh: CGFloat = 22
        let bs = splitLabel.naturalSize
        let bw = ceil(bs.width) + 20
        let tx: CGFloat = 16 + 8
        let lineH = Self.lineHeight
        var tsz = label.size(max(10, w - bw - 8 - tx))
        tsz.height = min(tsz.height, Self.twoLines)
        let rowH = max(30, tsz.height + 8)
        splitButton.frame = NSRect(x: w - bw, y: floor((rowH - bh) / 2), width: bw, height: bh)
        splitButton.layer?.cornerRadius = bh / 2
        splitLabel.frame = NSRect(x: 10, y: floor((bh - bs.height) / 2), width: bs.width, height: bs.height)
        label.frame = NSRect(x: tx, y: floor((rowH - tsz.height) / 2), width: tsz.width, height: tsz.height)
        var box = NSRect(x: 0, y: floor(label.frame.minY + (lineH - 16) / 2), width: 16, height: 16)
        if icon.imageScaling == .scaleProportionallyUpOrDown { box = box.insetBy(dx: -1.5, dy: -1.5) }   // 应用图标四周有透明边
        icon.frame = box
        frame = NSRect(x: 0, y: 0, width: w, height: rowH)
        hair.frame = NSRect(x: 0, y: rowH + 7, width: w, height: 1)
        return rowH
    }
}

// MARK: - 计划里的几件：✓ 来了卡片、琥珀点 等你拍板、转圈 在办、琥珀 ! 没办成、虚线圈 还没到；没看过的后面一个蓝点

final class AgentProcessChips {
    private unowned let host: NSView
    private var views: [AgentShellTap] = []
    private var key = ""
    /// 点了计划里的第 i 件：带你去看它那张卡
    var onPress: ((Int) -> Void)?

    init(host: NSView) { self.host = host }

    func update(_ chips: [AgentPlanChip]) {
        let ck = chips.map { "\($0.title)\u{1}\($0.state)\u{1}\($0.unseen)" }.joined(separator: "\u{2}")
        guard ck != key else { return }
        key = ck
        views.forEach { $0.removeFromSuperview() }
        views = chips.enumerated().map { i, c in make(c, index: i) }
        views.forEach(host.addSubview)
    }

    private func make(_ c: AgentPlanChip, index: Int) -> AgentShellTap {
        let tip = c.tip
        let v = AgentShellTap(label: c.title)
        v.layer?.cornerRadius = 13
        let warm = c.state == .wait || c.state == .failed
        v.baseColor = warm ? S.amber.withAlphaComponent(0.12) : NSColor(white: 1, alpha: c.state == .todo ? 0.04 : 0.08)
        v.hoverColor = warm ? S.amber.withAlphaComponent(0.18) : NSColor(white: 1, alpha: 0.12)
        v.pressColor = NSColor(white: 1, alpha: 0.16)
        let lead: NSView
        switch c.state {
        case .done: lead = AgentShellImage(symbol: "checkmark", size: 9.5, weight: .bold, color: AgentShellStyle.green)
        case .wait:
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = AgentShellStyle.amber.cgColor
            d.layer?.cornerRadius = 3.5
            d.layer?.shadowColor = AgentShellStyle.amber.cgColor
            d.layer?.shadowOpacity = 0.9
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            lead = d
        case .todo: lead = AgentShellImage(symbol: "circle.dashed", size: 10, weight: .medium, color: AgentShellStyle.t3)
        case .running: lead = AgentShellSpinner(side: 11)
        case .failed: lead = AgentShellImage(symbol: "exclamationmark", size: 9.5, weight: .bold, color: AgentShellStyle.amber)
        }
        let t = AgentShellText(S.text(c.title, S.font(12), c.state == .todo ? S.t3 : (warm ? S.amber : S.t1)))
        v.addSubview(lead)
        v.addSubview(t)
        if c.unseen {
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = DSCard.info.cgColor
            d.layer?.cornerRadius = 3
            d.layer?.shadowColor = S.rgb(0x3fb0ff).cgColor
            d.layer?.shadowOpacity = 1
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            d.identifier = NSUserInterfaceItemIdentifier("unseen")
            v.addSubview(d)
        }
        v.toolTip = c.title + " · " + tip + (c.unseen ? " · 有没看过的" : "")
        v.setAccessibilityValue(tip + (c.unseen ? "，有没看过的" : ""))
        v.setAccessibilityHelp("看这件的卡片")
        v.onPress = { [weak self] in self?.onPress?(index) }
        return v
    }

    /// 从 y0 往下排，返回排到哪
    func place(from y0: CGFloat, width w: CGFloat) -> CGFloat {
        var y = y0
        // 计划小标签（放不下折行）
        if !views.isEmpty {
            y += 10
            var cx: CGFloat = 0, lineY = y
            for v in views {
                guard v.subviews.count >= 2, let t = v.subviews[1] as? AgentShellText else { continue }
                let lead = v.subviews[0]
                let dot = v.subviews.count > 2 ? v.subviews[2] : nil
                let tw = t.size(w - 52).width
                let cw = 10 + 12 + 5 + tw + (dot == nil ? 11 : 5 + 6 + 9)
                if cx > 0 && cx + cw > w { cx = 0; lineY += 26 + 6 }
                v.frame = NSRect(x: cx, y: lineY, width: min(cw, w), height: 26)
                v.layer?.cornerRadius = 13
                let ls: CGFloat = lead is AgentShellImage || lead is AgentShellSpinner ? (lead is AgentShellSpinner ? 11 : 12) : 7
                lead.frame = NSRect(x: 10 + (12 - ls) / 2, y: (26 - ls) / 2, width: ls, height: ls)
                let th = t.naturalSize.height
                let maxT = v.frame.width - 27 - (dot == nil ? 11 : 20)
                t.frame = NSRect(x: 10 + 12 + 5, y: floor((26 - th) / 2), width: min(tw, maxT), height: th)
                dot?.frame = NSRect(x: t.frame.maxX + 5, y: 10, width: 6, height: 6)
                cx += cw + 6
            }
            y = lineY + 26
        }
        return y
    }
}

// MARK: - 插话：一行「你插了 N 句」+ 最近一句，下面一小行是回复；点开看全部

final class AgentProcessInterjections {
    private unowned let host: NSView
    let head = AgentShellTap(label: "插话")
    private let chip = AgentShellChip("", outlined: true, size: 10.5)
    private let text = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private(set) var rows: [NSView] = []
    /// 插话的回复点开看全文的那几句（第几句插话）：回复边写边更新时那几行会重建，开着的照旧开着
    private var openReplies = Set<Int>()
    private let split = AgentShellTap(label: "把这句插话改成新对话")
    private let splitLabel = AgentShellText()
    private var key = ""

    var onToggle: (() -> Void)?
    /// 点了插话那行的「改成新对话」（最近那句插话其实是想另起一个对话）
    var onSplit: (() -> Void)?
    /// 点开 / 收起了一句回复的全文
    var onFold: (() -> Void)?

    init(host: NSView) {
        self.host = host
        splitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)
        split.addSubview(splitLabel)
        split.layer?.cornerRadius = 11
        split.baseColor = NSColor(white: 1, alpha: 0.1)
        split.hoverColor = NSColor(white: 1, alpha: 0.16)
        split.pressColor = NSColor(white: 1, alpha: 0.22)
        split.toolTip = "这句不是对这个对话说的：从这里拿掉，另开一个新对话"
        split.onPress = { [weak self] in self?.onSplit?() }
        split.isHidden = true
        head.hoverColor = nil
        head.pressColor = nil
        head.pressScales = false
        head.onPress = { [weak self] in self?.onToggle?() }
        [chip, text, chevron].forEach(head.addSubview)
    }

    /// inStream：回复已经排在下面那一条里的那几句；toggled：这次是点开 / 收起，layout 先按最终位置排好再做动效
    func update(_ m: AgentProcessModel, inStream: Set<Int>, toggled: Bool, layout: () -> Void) {
        let nk = m.interjections.map { "\($0.text)\u{1}\($0.reply ?? "\u{0}")\u{1}\($0.cut)" }.joined(separator: "\u{2}") + "|\(m.interjectionsOpen)|\(m.interjectionSplit)"
            + "|" + inStream.sorted().map(String.init).joined(separator: ",")
        guard nk != key else { return }
        key = nk
        let old = rows
        // 插话展开 / 收起时先别拿掉旧的几行（开合动效要拍它们的静态图）
        if !toggled { rows.forEach { $0.removeFromSuperview() } }
        rebuild(m, inStream: inStream)
        if toggled {
            layout()
            AIMotion.flipChevron(chevron)
            // 一直在的那行回复（最近一句）不动；新出来的淡入，拿掉的原处淡出
            rows.forEach { AIMotion.fadeIn($0) }
            AIMotion.fadeOut(old, in: host)
        }
    }

    private func rebuild(_ m: AgentProcessModel, inStream: Set<Int>) {
        rows = []
        head.isHidden = m.interjections.isEmpty
        split.isHidden = m.interjections.isEmpty || !m.interjectionSplit
        if split.superview !== host || host.subviews.last !== split { host.addSubview(split, positioned: .above, relativeTo: nil) }
        guard let last = m.interjections.last else { return }
        let title = AgentBlockText.interjectionsTitle(m.interjections.map(\.text))
        chip.set(title, size: 10.5)
        text.text = S.text(last.text, S.font(12.5), S.t1)
        // 点开以后每一句都整段列在下面：这一行不再重复最近那句（只有一句时上下两行一模一样，看着乱）
        text.isHidden = m.interjectionsOpen
        chevron.image = S.symbol(m.interjectionsOpen ? "chevron.up" : "chevron.down", 10, .semibold)
        head.setAccessibilityLabel("\(title)：\(last.text)")
        openReplies = openReplies.filter { $0 < m.interjections.count }
        let list: [(Int, AgentInterjection)] = m.interjectionsOpen
            ? m.interjections.enumerated().map { ($0.offset, $0.element) } : [(m.interjections.count - 1, last)]
        for (i, it) in list {
            if m.interjectionsOpen {
                let row = AgentShellFlipped()
                let chip = AgentShellChip(AICardReplay.notSaidByUser(it.text) ? "自动任务" : "你插话", outlined: true, size: 10.5)
                let q = AgentShellText(S.text(it.text, S.font(13), S.t1, wrap: true, lineHeight: 1.5), wraps: true)
                row.addSubview(chip)
                row.addSubview(q)
                host.addSubview(row)
                rows.append(row)
            }
            // 回复已经排在下面那一条里（点开着）：这里不再写一遍
            if !inStream.contains(i) { rows.append(replyRow(it, index: i)) }
        }
    }

    private func replyRow(_ it: AgentInterjection, index: Int) -> NSView {
        let lead: NSView
        let text = AgentFoldText(foldLines: 3, limitLines: 4)
        if let a = it.reply {
            lead = AgentShellImage(symbol: "arrow.turn.down.right", size: 9.5, weight: .medium, color: AgentShellStyle.t2)
            // Agent 接到这句以后说的第一段话（到它接着去动手为止）：整段折行写出来，看得出它确实回应了、回应的是什么；
            // 长的先露 3 行，点这段展开（开着的在回复更新、这几行重建时照旧开着）
            text.set(a, font: S.font(12), color: S.t2, lineHeight: 1.4)
            text.open = openReplies.contains(index)
            text.onToggle = { [weak self, weak text] in
                guard let self, let text else { return }
                if text.open { self.openReplies.insert(index) } else { self.openReplies.remove(index) }
                self.onFold?()
            }
        } else {
            lead = AgentShellSpinner(side: 12)
            text.set(it.cut ? "先打断这一轮，带上这句重新发…" : "插进去了，Agent 在看…", font: S.font(12), color: S.t3, lineHeight: 1.4)
        }
        let row = AgentReplyRow(lead: lead, text: text)
        host.addSubview(row)
        return row
    }

    /// 从 y0 往下排，返回排到哪
    func place(from y0: CGFloat, width w: CGFloat) -> CGFloat {
        var y = y0
        // 插话那一行
        if !head.isHidden {
            y += 11
            let line = y
            head.frame = NSRect(x: 0, y: line, width: w, height: 30)
            let cw = chip.preferredWidth
            chip.frame = NSRect(x: 0, y: 9 + 2, width: cw, height: chip.height)
            chevron.frame = NSRect(x: w - 14, y: 9 + 3, width: 14, height: 14)
            let tx = cw + 8
            var splitW: CGFloat = 0
            if !split.isHidden {
                let ls = splitLabel.naturalSize
                splitW = ceil(ls.width) + 20
                split.frame = NSRect(x: w - 14 - 8 - splitW, y: line + 9 + 0, width: splitW, height: 22)
                splitLabel.frame = NSRect(x: 10, y: floor((22 - ls.height) / 2), width: ls.width, height: ls.height)
                splitW += 8
            }
            let tsz = text.size(max(0, w - 14 - 8 - tx - splitW))
            text.frame = NSRect(x: tx, y: 9 + floor((22 - tsz.height) / 2), width: tsz.width, height: tsz.height)
            head.layer?.sublayers?.filter { $0.name == "hair" }.forEach { $0.removeFromSuperlayer() }
            let hair = CALayer()
            hair.name = "hair"
            hair.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
            hair.frame = CGRect(x: 0, y: 0, width: w, height: 1)
            head.layer?.addSublayer(hair)
            y = line + 30
            for r in rows {
                if r.subviews.count == 2, let chip = r.subviews[0] as? AgentShellChip, let q = r.subviews[1] as? AgentShellText {
                    y += 8
                    let cw2 = chip.preferredWidth
                    let qs = q.size(max(10, w - cw2 - 8))
                    chip.frame = NSRect(x: 0, y: 1, width: cw2, height: chip.height)
                    q.frame = NSRect(x: cw2 + 8, y: 0, width: qs.width, height: qs.height)
                    r.frame = NSRect(x: 0, y: y, width: w, height: max(chip.height, qs.height))
                    y = r.frame.maxY
                } else if let rr = r as? AgentReplyRow {
                    y += 4
                    let tw = max(10, w - 2 - 12 - 6)
                    let th = rr.text.measure(tw)
                    let h = max(18, th)
                    rr.lead.frame = NSRect(x: 2, y: th > 22 ? 3 : floor((h - 12) / 2), width: 12, height: 12)
                    rr.text.frame = NSRect(x: 2 + 12 + 6, y: floor((h - th) / 2), width: tw, height: th)
                    rr.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y = rr.frame.maxY
                }
            }
        }
        return y
    }
}
