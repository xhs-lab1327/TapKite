// AICardViewRows.swift — 对象 / 清单卡：一行行的图标、标题、灰字、行内按钮
import Cocoa

/// 清单 / 对象卡的一行要怎么画（卡片按状态算好，见 AICardView.rowLook）
struct AICRowLook {
    var row: AICardRow
    var buttons: [AICButton]
    /// 了结了（点了「不用了」这类）：图标、标题、小字变淡，标题划掉
    var settled = false
    /// 标题下面的几行小字：TapKite 自己办成了的结果（✓ 不再提醒 · 撤销）、没办成的原因
    var notes: [AICRowNote] = []
}

/// 清单一行里的一行小字（审阅页的状态行缩在行里）：TapKite 自己办的按钮办成了 —— 绿 ✓ + 结果，能撤销的后面跟一个小「撤销」
/// （和标题那行的「忽略」「放回去」一个样子：只有字，悬停浅底）；没办成 —— 琥珀点 + 原因。不跟着这一行变淡：了结了的行里它最清楚
final class AICRowNote: AICFlipped {
    enum Kind { case done, failed }
    private let mark: NSView
    private let label: AICText
    private let undoTap: AICTap?
    private let undoText: AICText?

    init(_ text: String, kind: Kind, undo: (() -> Void)? = nil, undoBusy: Bool = false) {
        if kind == .failed {
            let d = AICFlipped(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
            d.wantsLayer = true
            d.layer?.backgroundColor = AIC.amber.cgColor
            d.layer?.cornerRadius = 3
            mark = d
        } else {
            mark = AICImage(symbol: "checkmark", size: 10, weight: .semibold, color: AIC.green)
        }
        label = AICText(AIC.text(text, AIC.font(12), kind == .failed ? AIC.amberText : AIC.green, wrap: true, lineHeight: 1.4), wraps: true)
        if let undo {
            let t = AICTap(label: "撤销")
            t.layer?.cornerRadius = 10
            t.hoverColor = NSColor(white: 1, alpha: 0.08)
            t.pressColor = NSColor(white: 1, alpha: 0.14)
            t.onPress = undo
            t.enabled = !undoBusy
            t.toolTip = "撤销这一下"
            let l = AICText(AIC.text(undoBusy ? "撤销中…" : "撤销", AIC.font(11.5), AIC.t2))
            t.addSubview(l)
            undoTap = t
            undoText = l
        } else {
            undoTap = nil
            undoText = nil
        }
        super.init(frame: .zero)
        addSubview(mark)
        addSubview(label)
        if let undoTap { addSubview(undoTap) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宽 w 时排好、返回高度（「撤销」跟在第一行字后面）
    func measure(_ w: CGFloat) -> CGFloat {
        let tx: CGFloat = 16
        let uw = undoText.map { ceil($0.naturalWidth) + 14 } ?? 0
        let ls = label.size(max(20, w - tx - (uw > 0 ? uw + 4 : 0)))
        label.frame = NSRect(x: tx, y: 0, width: ls.width, height: ls.height)
        let first = min(ls.height, label.firstLineHeight + 3)
        if mark is AICImage {
            mark.frame = NSRect(x: 0, y: AIC.px((first - 12) / 2), width: 12, height: 12)
        } else {
            mark.frame = NSRect(x: 3, y: AIC.px((first - 6) / 2), width: 6, height: 6)
        }
        if let t = undoTap, let l = undoText {
            let s = l.naturalSize
            t.frame = NSRect(x: label.frame.maxX + 4, y: AIC.px((first - 20) / 2), width: uw, height: 20)
            l.frame = NSRect(x: 7, y: AIC.px((20 - s.height) / 2), width: ceil(s.width), height: s.height)
        }
        return max(ls.height, undoTap == nil ? 0 : 18)
    }
}

/// 对象 / 清单：每行图标 + 粗标题 + 灰字 + 右边的行内按钮，行之间细线；TapKite 自己办成的写在标题下面，了结了的那一行变淡、标题划掉。
/// 灰字超过 foldOver 行时先露 foldTo 行（尾部省略），下面一个「展开全文」，点了全露出来、变成「收起」（展开着哪几行卡片自己记着）
final class AICRowsItem: AICItem {
    private struct Row {
        let icon: AICIconView; let title: AICText; let sub: AICText?; let buttons: [AICButton]; let notes: [AICRowNote]; let line: NSView?
        /// 灰字下面的「展开全文 / 收起」（有灰字的行都备着，放得下就藏起来）
        let fold: AICTap?; let foldLabel: AICText?; let open: Bool
    }
    private var rows: [Row] = []
    /// 了结了的行：图标、标题、小字的透明度（和「已过时」那几项一样淡）
    static let settledAlpha: CGFloat = 0.42
    /// 灰字超过 4 行才折，折起来露 3 行（只多一行的不折：折了反而要多点一下）
    static let foldOver = 4, foldTo = 3
    private static let foldH: CGFloat = 20

    /// 第 i 行的灰字是不是折着（测试用：nil = 这一行不用折）
    func folded(_ i: Int) -> Bool? {
        guard rows.indices.contains(i), let f = rows[i].fold, !f.isHidden else { return nil }
        return !rows[i].open
    }

    /// open：展开着的那几行；onFold：点了第几行的「展开全文 / 收起」
    init(_ data: [AICRowLook], open: Set<Int> = [], onFold: ((Int) -> Void)? = nil) {
        super.init(frame: .zero)
        for (i, d) in data.enumerated() {
            let r = d.row
            let line: NSView? = i == 0 ? nil : {
                let v = AICFlipped()
                v.wantsLayer = true
                v.layer?.backgroundColor = AIC.hair.cgColor
                return v
            }()
            let title = AIC.text(r.title, AIC.font(13.5, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, strike: d.settled ? AIC.t1 : nil)
            let sub = r.sub.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.38), wraps: true) }
            let isOpen = open.contains(i)
            var fold: AICTap?, foldLabel: AICText?
            if sub != nil {
                let t = AICTap(label: isOpen ? "收起" : "展开全文")
                t.layer?.cornerRadius = 10
                t.hoverColor = NSColor(white: 1, alpha: 0.06)
                t.pressColor = NSColor(white: 1, alpha: 0.12)
                t.onPress = onFold.map { f in { f(i) } }
                t.isHidden = true
                let s = NSMutableAttributedString(attributedString: AIC.text(isOpen ? "收起" : "展开全文", AIC.font(11.5, .medium), AIC.t2))
                s.append(AIC.text(isOpen ? "  ⌃" : "  ⌄", AIC.font(11.5, .medium), AIC.t3))
                let l = AICText(s)
                t.addSubview(l)
                fold = t
                foldLabel = l
            }
            let row = Row(icon: AICIconView(icon: r.icon, side: 32, boxed: true), title: AICText(title, wraps: true), sub: sub,
                          buttons: d.buttons, notes: d.notes, line: line, fold: fold, foldLabel: foldLabel, open: isOpen)
            if let line { addSubview(line) }
            addSubview(row.icon)
            addSubview(row.title)
            if let s = row.sub { addSubview(s) }
            if let f = row.fold { addSubview(f) }
            d.buttons.forEach(addSubview)
            d.notes.forEach(addSubview)
            if d.settled {
                for v in [row.icon, row.title, row.sub].compactMap({ $0 as NSView? }) { v.alphaValue = Self.settledAlpha }
                row.title.setAccessibilityValue(r.title + "（已了结）")
            }
            rows.append(row)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for r in rows {
            if let line = r.line { line.frame = NSRect(x: 0, y: y, width: w, height: 1); y += 1 }
            var bx = w
            for b in r.buttons.reversed() { bx -= min(b.preferredWidth, w * 0.5); bx -= 6 }
            let tx: CGFloat = 45
            // 按钮把字挤得太窄（剩不到 130pt，而字本来比这宽），或者小字在按钮旁边被挤成三行以上、用整行的宽度能少折几行：
            // 按钮挪到字下面单独一行，字用整行的宽度
            let inlineW = bx + 6 - 11 - tx
            let wantW = max(r.title.naturalWidth, r.sub?.naturalWidth ?? 0)
            var cramped = false
            if let s = r.sub, inlineW >= 130 {
                let one = s.naturalSize.height, squeezed = s.size(inlineW).height
                cramped = squeezed > one * 2.5 && s.size(w - tx).height < squeezed
            }
            let stacked = !r.buttons.isEmpty && wantW > inlineW && (inlineW < 130 || cramped)
            let tw = max(40, r.buttons.isEmpty || stacked ? w - tx : inlineW)
            let ts = r.title.size(tw)
            var ss = r.sub?.size(tw) ?? .zero
            // 灰字太长：折到 foldTo 行，下面「展开全文」；展开着的全露、下面「收起」
            let long = r.sub.map { ss.height > $0.linesHeight(Self.foldOver) + 1 } ?? false
            if long, !r.open, let s = r.sub { ss.height = min(ss.height, s.linesHeight(Self.foldTo)) }
            r.fold?.isHidden = !long
            let foldH = long ? Self.foldH : 0
            let btnH = r.buttons.map { $0.height(min($0.preferredWidth, w * 0.5)) }.max() ?? 0
            // 结果 / 原因那几行在标题、小字下面：已经低过右边的按钮（按钮和标题那行对齐）就用整行的宽度，不在按钮旁边挤成两行
            let baseH = ts.height + (r.sub == nil ? 0 : 2 + ss.height) + foldH
            let nw = stacked || r.buttons.isEmpty || baseH + 4 >= btnH - 7 ? w - tx : tw
            let noteHs = r.notes.map { $0.measure(nw) }
            let textH = baseH + noteHs.reduce(0) { $0 + 4 + $1 }
            // 标题、小字下面接着办成的结果 / 没办成的原因
            func placeText(_ ty: CGFloat) {
                r.title.frame = NSRect(x: tx, y: ty, width: ts.width, height: ts.height)
                var ny = ty + ts.height
                if let s = r.sub { s.frame = NSRect(x: tx, y: ny + 2, width: ss.width, height: ss.height); ny += 2 + ss.height }
                if long, let f = r.fold, let l = r.foldLabel {
                    // 字左边和灰字对齐，点的区域往左右各多出一点
                    let ls = l.naturalSize
                    f.frame = NSRect(x: tx - 6, y: ny + 1, width: ceil(ls.width) + 12, height: Self.foldH - 1)
                    l.frame = NSRect(x: 6, y: AIC.px((Self.foldH - 1 - ls.height) / 2), width: ceil(ls.width), height: ls.height)
                    ny += foldH
                }
                for (n, h) in zip(r.notes, noteHs) {
                    n.frame = NSRect(x: tx, y: ny + 4, width: nw, height: h)
                    ny += 4 + h
                }
            }
            if stacked {
                let top = y + 7
                r.icon.frame = NSRect(x: 1, y: top + (textH < 32 ? AIC.px((max(34, textH) - 32) / 2) : 1), width: 32, height: 32)
                placeText(top + AIC.px((max(34, textH) - textH) / 2))
                let by = top + max(34, textH) + 8
                let fh = aicFlow(r.buttons, widths: r.buttons.map(\.preferredWidth), heights: r.buttons.map { $0.height(w - tx) }, in: w - tx)
                for b in r.buttons { b.frame.origin.x += tx; b.frame.origin.y += by }
                y = by + fh + 9
                continue
            }
            let rowH = max(34, textH, btnH) + 14
            // 字有好几行时图标靠上（和头两行对齐），不悬在中间
            r.icon.frame = NSRect(x: 1, y: y + (textH > 40 ? 8 : AIC.px((rowH - 32) / 2)), width: 32, height: 32)
            placeText(y + AIC.px((rowH - textH) / 2))
            var x = w
            for b in r.buttons.reversed() {
                let bw = min(b.preferredWidth, w * 0.5)
                x -= bw
                let bh = b.height(bw)
                // 标题下面多了结果那几行时，按钮和标题那行对齐，不悬在整行中间
                let by = r.notes.isEmpty ? y + AIC.px((rowH - bh) / 2) : r.title.frame.minY + AIC.px((min(ts.height, 40) - bh) / 2)
                b.frame = NSRect(x: x, y: max(y + 7, by), width: bw, height: bh)
                x -= 6
            }
            y += rowH
        }
        return y
    }
}

/// 对象 / 清单卡的正文
enum AICRowsBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card
        if !c.rows.isEmpty {
            b.add(AICRowsItem(c.rows.enumerated().map { i, r in x.row(i, r) }, open: x.openRows, onFold: x.onFold), gap: b.next - 3)
            b.next = 5
        }
        // 只报结果、一件事分几样讲的（日报里「今天做了什么」的一件：因为什么、做了什么…）：键值和正文照确认卡的样子画，
        // 但它是结果卡——没有琥珀点和描边，不用拍板
        if !c.kv.isEmpty { b.add(AICKVItem(c.kv), gap: c.rows.isEmpty ? b.next : 10); b.next = 11 }
        if let text = c.body, !text.isEmpty {
            b.add(AICBoxItem(AIC.text(text, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.6), style: .dark), gap: c.rows.isEmpty && c.kv.isEmpty ? b.next : 10)
            b.next = 11
        }
    }
}
