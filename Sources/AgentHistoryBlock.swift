// AgentHistoryBlock.swift — 对话卡片中间一列的「往前 N 轮」
import Cocoa
import QuartzCore

fileprivate typealias S = AgentShellStyle

// MARK: - 往前 N 轮

/// 「往前 N 轮」里一轮的摘要
struct AgentHistoryItem {
    var question: String
    var oneLine: String          // 结论的第一句
    var time: String             // 「10:24」
    var processTitle: String     // 「用了 3 个工具」
    var conclusion: NSAttributedString
    var cardLines: [String]      // 「· 日历：刚刚添加」
}

final class AgentHistoryBlock: AIGlassBlock {
    var onToggle: (() -> Void)?
    var onSelect: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?
    var onCopy: ((Int) -> Void)?
    /// 重说第 i 轮：tap / hold(down) / holdCancel / holdOutside 都转给外壳
    var onRevoice: ((Int) -> Void)?
    var onRevoiceHold: ((Int, Bool) -> Void)?
    var onRevoiceHoldCancel: ((Int) -> Void)?
    var onRevoiceHoldOutside: ((Bool) -> Void)?
    var canEdit = false

    private(set) var items: [AgentHistoryItem] = []
    private(set) var open = false
    private(set) var expanded: Int?
    private var subviewsBuilt: [NSView] = []
    private let head = AgentShellTap(label: "往前几轮")
    private let chip = AgentShellChip("")
    private let summary = AgentShellText()
    private let headRight = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 11, weight: .semibold, color: AgentShellStyle.t3)
    /// 一轮一行。内容没变的行一直留着用（收起时只是藏起来）：几百轮的对话每次开合、点开一轮都全部重建、重新量字要几百毫秒
    private var rows: [AgentShellTap] = []
    private var rowKeys: [String] = []
    private var full: NSView?
    private var lastCount = 0
    /// 展开时依次淡入的最多几行（露在眼前的；再往下的和前一行一起出来）
    static let staggeredRows = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        head.layer?.cornerRadius = 20
        head.hoverColor = nil
        head.pressColor = nil
        head.onPress = { [weak self] in self?.onToggle?() }
        head.addSubview(chip)
        head.addSubview(summary)
        head.addSubview(headRight)
        head.addSubview(chevron)
        contentView.addSubview(head)
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 40)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(items: [AgentHistoryItem], open: Bool, expanded: Int?) {
        let bump = items.count > lastCount && lastCount > 0
        lastCount = items.count
        // 展开 / 收起「往前 N 轮」、点开 / 收起其中一轮：在窗口里看得见时带开合动效（高度由外壳带着玻璃一起动）
        let newExpanded = open ? expanded : nil
        let animate = window?.isVisible == true && bounds.height > 0 && items.map(\.question) == self.items.map(\.question)
            && (open != self.open || newExpanded != self.expanded)
        let wasOpen = self.open
        let oldFrames = rows.map(\.frame), oldExtras = (full.map { [$0] } ?? []) + hairs
        // 收起之前：露在眼前的那几行和点开的那一轮各留一张静态图淡出（只拍露出来的），行本身藏起来留着下次用
        let view = viewport()
        if animate && wasOpen && !open { AIMotion.fadeOut(rows, in: contentView, within: view, remove: false) }
        self.items = items
        self.open = open
        self.expanded = newExpanded
        chip.set("往前 \(items.count) 轮")
        if bump { chip.pop() }
        summary.text = S.text(Self.summaryLine(items.map(\.question)), S.font(12.5), S.t3)
        headRight.text = S.text("收起", S.font(12), S.t3)
        summary.isHidden = open
        headRight.isHidden = !open
        chevron.image = S.symbol(open ? "chevron.up" : "chevron.down", 11, .semibold)
        head.setAccessibilityLabel(open ? "收起往前 \(items.count) 轮" : "往前 \(items.count) 轮")
        if animate { AIMotion.fadeOut(oldExtras, in: contentView, within: view) } else { oldExtras.forEach { $0.removeFromSuperview() } }
        full = nil
        hairs = []
        // 换掉的行（点开 / 收起的那一轮、内容变了的）：新的从它原来的位置挪过去，旧的直接拿掉
        var replaced: Set<Int> = []
        if open {
            var next: [AgentShellTap] = [], keys: [String] = []
            for (i, it) in items.enumerated() {
                let on = newExpanded == i
                let key = Self.rowKey(it, on: on)
                if i < rows.count, rowKeys[i] == key {
                    next.append(rows[i])
                } else {
                    if i < rows.count { rows[i].removeFromSuperview(); replaced.insert(i) }
                    let r = makeRow(it, index: i, on: on)
                    contentView.addSubview(r)
                    next.append(r)
                }
                keys.append(key)
                if on {
                    full = makeFull(it, index: i)
                    // 和前后几轮之间各一条细线（第一轮上面、最后一轮下面不画）
                    if i > 0 { hairs.append(makeHair()) }
                    if i < items.count - 1 { hairs.append(makeHair()) }
                }
            }
            rows.dropFirst(items.count).forEach { $0.removeFromSuperview() }
            rows = next
            rowKeys = keys
            if let full { contentView.addSubview(full) }
            hairs.forEach(contentView.addSubview)
        }
        // 收着的时候行不拿掉、不跟着改（下次展开时对一遍），只藏起来：看不见、点不到、读屏也不念
        rows.forEach { $0.isHidden = !open }
        invalidateIntrinsicContentSize()
        needsLayout = true
        guard animate else { return }
        // 新的先按最终位置排好：认得出的那几轮从原来的位置挪过去，新出来的淡入，拿掉的原处淡出，箭头转半圈。
        // 都只管露在眼前的：滚动区外面的几百行直接摆好，不排动效
        _ = layoutItems(contentView.bounds.width)
        let seen = { (f: NSRect) in view.map { f.intersects($0) } ?? true }
        if open != wasOpen {
            AIMotion.flipChevron(chevron)
            AIMotion.fadeIn(open ? headRight : summary, delay: 0)
            if open {
                var n = 0
                for r in rows where seen(r.frame) {
                    AIMotion.fadeIn(r, delay: 0.04 + Double(min(n, Self.staggeredRows)) * AIMotion.stagger / 2)
                    n += 1
                }
                (full.map { [$0] } ?? []).forEach { AIMotion.fadeIn($0) }
            }
        } else {
            for (i, r) in rows.enumerated() where i < oldFrames.count && (seen(oldFrames[i]) || seen(r.frame)) {
                if replaced.contains(i) || oldFrames[i] != r.frame { AIMotion.move(r, from: oldFrames[i]) }
            }
            ((full.map { [$0] } ?? []) + hairs).forEach { AIMotion.fadeIn($0) }
        }
    }

    /// 收着时标题右边那一行：只露得下几十个字，拼够了就停（几百轮全拼起来再量、再画，每次开合都白费几毫秒）
    static func summaryLine(_ questions: [String]) -> String {
        var s = ""
        for q in questions {
            if !s.isEmpty { s += " · " }
            s += S.oneLine(q)
            if s.count > 160 { break }
        }
        return s
    }

    private static func rowKey(_ it: AgentHistoryItem, on: Bool) -> String {
        [it.question, it.oneLine, it.time, on ? "1" : "0"].joined(separator: "\u{1}")
    }

    /// 一轮那一行：问题 · 结论第一句 · 时间。点开的那一轮问题整段折行写出来（说了一大段的，收着时只露得下一行）
    private func makeRow(_ it: AgentHistoryItem, index i: Int, on: Bool) -> AgentShellTap {
        let r = AgentShellTap(label: it.question)
        r.layer?.cornerRadius = 12
        r.baseColor = .clear          // 点开的那一轮不再垫一块底色（不在黑块里再套一个框）
        r.onPress = { [weak self] in self?.onSelect?(i) }
        let q = on ? AgentShellText(S.text(it.question, S.font(12.5, .medium), S.t1, wrap: true, lineHeight: Self.questionLineHeight), wraps: true)
                   : AgentShellText(S.text(it.question, S.font(12.5), S.t1))
        let a = AgentShellText(S.text(it.oneLine, S.font(12.5), S.t3))
        let t = AgentShellText(S.text(it.time, NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), S.t3))
        a.isHidden = on
        [q, a, t].forEach(r.addSubview)
        return r
    }

    /// 点开的那一轮问题折行时的行高（倍数）
    private static let questionLineHeight: CGFloat = 1.45
    /// 那一行问题第一行的高度（折行的字最后一行不带行距，只有一行时和收着的一样高）
    private static let questionFirstLine: CGFloat = AgentShellText(S.text("你 Ag", S.font(12.5, .medium), S.t1)).naturalSize.height

    /// 中间滚动区现在露出来的那一块（contentView 的坐标，上下各多留一点）；不在滚动区里就按窗口算；都没有 = nil（都算看得见）
    private func viewport() -> NSRect? {
        let clip: NSView? = enclosingScrollView?.contentView ?? window?.contentView
        guard let clip else { return nil }
        return contentView.convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -40)
    }

    private var hairs: [NSView] = []

    private func makeHair() -> NSView {
        let h = AgentShellFlipped()
        h.wantsLayer = true
        h.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        return h
    }

    /// 点开的一轮：做了什么 + 结论 + 那一轮的卡片标题（卡片在这里不能点）+ 修改 / 重说 / 复制。
    /// 平铺在黑块里（和问题那行左边对齐，不另垫底色、不套圆角框），和前后几轮之间用细线隔开
    private func makeFull(_ it: AgentHistoryItem, index i: Int) -> NSView {
        let box = AgentShellFlipped()
        box.wantsLayer = true
        let act = AgentShellText(S.text(it.processTitle, S.font(12), S.t3))
        act.isHidden = it.processTitle.isEmpty         // 没用工具的一轮不写「做了什么」
        let body = AgentAnswerView()
        body.setText(it.conclusion)
        let cards = AgentShellText(S.text(it.cardLines.joined(separator: "\n"), S.font(12.5), S.t2, wrap: true, lineHeight: 1.6), wraps: true)
        cards.isHidden = it.cardLines.isEmpty
        let edit = AnswerIconButton(symbol: "pencil", label: "修改这句", pointSize: 10.5)
        edit.title = "修改"
        edit.onTap = { [weak self] in self?.onEdit?(i) }
        let revoice = AnswerIconButton(symbol: "mic", onSymbol: "mic.fill", label: "重说这句", pointSize: 10.5)
        revoice.title = "重说"
        revoice.onTap = { [weak self] in self?.onRevoice?(i) }
        revoice.onHold = { [weak self] down in self?.onRevoiceHold?(i, down) }
        revoice.onHoldCancel = { [weak self] in self?.onRevoiceHoldCancel?(i) }
        revoice.onHoldOutside = { [weak self] out in self?.onRevoiceHoldOutside?(out) }
        revoice.onColor = .systemRed
        let copy = AnswerIconButton(symbol: "doc.on.doc", label: "复制这一轮的回答", pointSize: 10.5)
        copy.title = "复制"
        copy.onTap = { [weak self, weak copy] in
            self?.onCopy?(i)
            copy?.flash(symbol: "checkmark", tint: AgentShellStyle.green)
        }
        for b in [edit, revoice, copy] { b.baseTint = S.t2; b.layer?.cornerRadius = 11 }
        edit.isHidden = !canEdit
        revoice.isHidden = !canEdit
        [act, body, cards, edit, revoice, copy].forEach(box.addSubview)
        box.setAccessibilityElement(false)
        return box
    }

    // 「往前 N 轮 · 收起」那一行跟着内容滚，不自己吸顶：滚过了顶边由外壳在中间滚动区顶上钉一条「收起」
    // （AgentStickyCollapseBar，过程也用它）；两边都吸顶时两条「收起」上下叠着露出来
    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        let rowH: CGFloat = 40
        head.frame = NSRect(x: 0, y: 0, width: w, height: rowH)
        let cw = chip.preferredWidth
        chip.frame = NSRect(x: 9, y: (rowH - chip.height) / 2, width: cw, height: chip.height)
        chevron.frame = NSRect(x: w - 12 - 15, y: (rowH - 15) / 2, width: 15, height: 15)
        let sx = 9 + cw + 10
        let ss = summary.size(max(0, chevron.frame.minX - 8 - sx))
        summary.frame = NSRect(x: sx, y: floor((rowH - ss.height) / 2), width: ss.width, height: ss.height)
        let hs = headRight.naturalSize
        headRight.frame = NSRect(x: chevron.frame.minX - 6 - hs.width, y: floor((rowH - hs.height) / 2), width: hs.width, height: hs.height)
        guard open else { return rowH }
        var y = rowH
        var hairIndex = 0
        func hair() {
            guard hairIndex < hairs.count else { return }
            y += 5
            hairs[hairIndex].frame = NSRect(x: 17, y: y, width: max(0, w - 34), height: 1)
            hairIndex += 1
            y += 1 + 5
        }
        for (i, r) in rows.enumerated() {
            var rh: CGFloat = 34
            if expanded == i && i > 0 { hair() }
            let rw = w - 10
            let parts = r.subviews.compactMap { $0 as? AgentShellText }
            if parts.count == 3 {
                let (q, a, t) = (parts[0], parts[1], parts[2])
                let ts = t.naturalSize
                t.frame = NSRect(x: rw - 12 - ts.width, y: floor((rh - ts.height) / 2), width: ts.width, height: ts.height)
                if q.wraps {
                    // 点开的那一轮：问题整段折行，行跟着变高；第一行和时间对齐（单行时和收着的一样高）
                    let qs = q.size(max(10, t.frame.minX - 10 - 12))
                    let top = floor((rh - Self.questionFirstLine) / 2)
                    q.frame = NSRect(x: 12, y: top, width: qs.width, height: qs.height)
                    rh = max(rh, top + qs.height + top)
                } else {
                    let qs = q.size((rw - 24) * 0.46)
                    q.frame = NSRect(x: 12, y: floor((rh - qs.height) / 2), width: qs.width, height: qs.height)
                }
                let ax = q.frame.maxX + 10
                let asz = a.size(max(0, t.frame.minX - 10 - ax))
                a.frame = NSRect(x: ax, y: floor((rh - asz.height) / 2), width: asz.width, height: asz.height)
            }
            r.frame = NSRect(x: 5, y: y, width: rw, height: rh)
            y += rh
            if expanded == i, let full {
                let fh = layoutFull(full, width: w - 10)
                full.frame = NSRect(x: 5, y: y, width: w - 10, height: fh)
                y += fh
                if i < rows.count - 1 { hair() }
            }
        }
        return y + 6
    }

    private func layoutFull(_ box: NSView, width w: CGFloat) -> CGFloat {
        let v = box.subviews
        guard v.count == 6, let act = v[0] as? AgentShellText, let body = v[1] as? AgentAnswerView,
              let cards = v[2] as? AgentShellText else { return 0 }
        let inner = w - 24
        var y: CGFloat = 0
        if !act.isHidden {
            let asz = act.size(inner)
            act.frame = NSRect(x: 12, y: y, width: asz.width, height: asz.height)
            y += asz.height + 6
        }
        let bh = body.measure(width: inner)
        body.frame = NSRect(x: 12, y: y, width: inner, height: bh)
        y += bh
        if !cards.isHidden {
            let cs = cards.size(inner)
            cards.frame = NSRect(x: 12, y: y + 4, width: cs.width, height: cs.height)
            y += cs.height + 4
        }
        y += 6
        // 按钮那行：图标和上面的字左边对齐（按钮自己左右各有一点留白）
        var x: CGFloat = 4
        for b in v[3...].compactMap({ $0 as? AnswerIconButton }) where !b.isHidden {
            let bw = b.preferredWidth
            b.frame = NSRect(x: x, y: y, width: bw, height: 22)
            x += bw + 2
        }
        return y + 22 + 4
    }
}
