// AICardViewChoice.swift — 选项卡：一个个选项、展开的预览和按钮、「换一个」「都不合适」
import Cocoa

/// 选项卡的一个选项：编号圆 + 标题 + 小字 + 推荐 + 箭头；展开后预览 + 按钮。picked = 拍过板的那一个（绿 ✓）
final class AICOptionItem: AICItem {
    private let head: AICTap
    private let num = AICFlipped()
    private let numLabel: NSView
    private let title: AICText
    private let sub: AICText?
    private let recTag: AICBadge?
    private let chevron: AICImage?
    private let preview: AICPreviewBox?
    private let buttons: [AICButton]
    /// 第几个选项、展开着没有（开合动效按这个认新旧）
    let index: Int
    let open: Bool
    /// 箭头（开合时转半圈）
    var chevronView: NSView? { chevron }
    /// 展开时新出来的：预览、按钮（淡入）
    var openParts: [NSView] { (preview.map { [$0] } ?? []) + buttons }

    init(index: Int, option o: AICardOption, open: Bool, picked: String?, buttons: [AICButton], onTap: (() -> Void)?) {
        self.index = index
        self.open = open && picked == nil
        head = AICTap(label: picked == nil ? o.title : nil)
        if picked != nil {
            numLabel = AICImage(symbol: "checkmark", size: 10.5, weight: .bold, color: AIC.green)
        } else {
            numLabel = AICText(AIC.text("\(index + 1)", AIC.font(12, .semibold), open ? AIC.ink : AIC.t1))
        }
        title = AICText(AIC.text(o.title, AIC.font(14, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, kern: -0.07), wraps: true)
        let subText = picked ?? o.sub
        // 小字：收起、展开都全写出来（截掉了就没法比较几个选项）
        sub = subText.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.38),
                                                           wraps: true) }
        recTag = o.recommended && picked == nil ? AICBadge("推荐", .recommend) : nil
        chevron = picked == nil ? AICImage(symbol: open ? "chevron.up" : "chevron.down", size: 11, weight: .semibold, color: AIC.t3) : nil
        preview = self.open && !o.preview.isEmpty ? AICPreviewBox(o.preview) : nil
        self.buttons = self.open ? buttons : []
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true          // 展开 / 收起时底色跟着长高变矮，按钮不露到外面
        layer?.backgroundColor = NSColor(white: 1, alpha: self.open ? 0.085 : 0.045).cgColor
        head.layer?.cornerRadius = 16
        if picked == nil {
            head.onPress = onTap
            head.hoverColor = NSColor(white: 1, alpha: 0.03)
            head.pressColor = NSColor(white: 1, alpha: 0.06)
            head.setAccessibilityValue(open ? "已展开" : "收起")
        }
        num.wantsLayer = true
        num.layer?.cornerRadius = 11
        num.layer?.backgroundColor = (picked != nil ? AIC.green.withAlphaComponent(0.18) : open ? NSColor.white : NSColor(white: 1, alpha: 0.1)).cgColor
        num.addSubview(numLabel)
        addSubview(head)
        head.addSubview(num)
        head.addSubview(title)
        if let sub { head.addSubview(sub) }
        if let recTag { head.addSubview(recTag) }
        if let chevron { head.addSubview(chevron) }
        if let preview { addSubview(preview) }
        self.buttons.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tx: CGFloat = 44
        var right = w - 12
        if let chevron { chevron.frame = NSRect(x: right - 15, y: 0, width: 15, height: 15); right -= 15 + 10 }
        if let recTag { right -= recTag.preferredWidth + 10 }
        let tw = max(40, right - tx)
        let ts = title.size(tw)
        let ss = sub?.size(tw) ?? .zero
        let textH = ts.height + (sub == nil ? 0 : 1 + ss.height)
        let headH = max(22, textH) + 20
        head.frame = NSRect(x: 0, y: 0, width: w, height: headH)
        let ty = AIC.px((headH - textH) / 2)
        title.frame = NSRect(x: tx, y: ty, width: ts.width, height: ts.height)
        sub?.frame = NSRect(x: tx, y: ty + ts.height + 1, width: ss.width, height: ss.height)
        // 编号、推荐、箭头和标题第一行对齐
        let firstMid = ty + min(ts.height, title.firstLineHeight) / 2
        num.frame = NSRect(x: 12, y: AIC.px(firstMid - 11), width: 22, height: 22)
        let ns = (numLabel as? AICText)?.naturalSize ?? CGSize(width: 13, height: 13)
        numLabel.frame = NSRect(x: AIC.px((22 - ns.width) / 2), y: AIC.px((22 - ns.height) / 2), width: ns.width, height: ns.height)
        if let recTag {
            recTag.frame = NSRect(x: right + 10, y: AIC.px(firstMid - recTag.height / 2), width: recTag.preferredWidth, height: recTag.height)
        }
        if let chevron { chevron.frame.origin.y = AIC.px(firstMid - 7.5) }
        guard open else { return headH }
        var y = headH
        let bw = w - tx - 12
        if let preview {
            let ph = preview.measure(bw)
            preview.frame = NSRect(x: tx, y: y, width: bw, height: ph)
            y += ph + 10
        }
        if !buttons.isEmpty {
            let fh = aicFlow(buttons, widths: buttons.map(\.preferredWidth), heights: buttons.map { $0.height(bw) }, in: bw)
            for b in buttons { b.frame.origin.x += tx; b.frame.origin.y += y }
            y += fh
        } else if preview != nil {
            y -= 10
        }
        return y + 12
    }
}

/// 选项展开后的小预览：几行 key  value（稿里 .oprev）
final class AICPreviewBox: AICFlipped {
    private let keys: [AICText]
    private let values: [AICText]
    private let keyW: CGFloat

    init(_ kv: [AICardKV]) {
        keys = kv.map { AICText(AIC.text($0.key, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.45), wraps: true) }
        values = kv.map { AICText(AIC.text($0.value, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.45), wraps: true) }
        keyW = max(28, keys.map(\.naturalWidth).max() ?? 0)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.26).cgColor
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        keys.forEach(addSubview)
        values.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 9
        // 左边那列最多占四成：太长的 key 自己折行，不把右边的值挤没
        let keyW = min(self.keyW, max(28, floor((w - 32) * 0.4)))
        let vx = 11 + keyW + 10, vw = max(20, w - vx - 11)
        for (i, k) in keys.enumerated() {
            if i > 0 { y += 4 }
            let ks = k.size(keyW), vs = values[i].size(vw)
            k.frame = NSRect(x: 11, y: y, width: ks.width, height: ks.height)
            values[i].frame = NSRect(x: vx, y: y, width: vw, height: vs.height)
            y += max(ks.height, vs.height)
        }
        return y + 9
    }
}

/// 一行能点的小字：「都不合适？说一下你想要的」「换一个（另外 2 个）」
final class AICLinkItem: AICItem {
    private let tap: AICTap
    private let icon: AICImage
    private let label: AICText

    init(symbol: String, text: String, onTap: (() -> Void)?) {
        tap = AICTap(label: text)
        icon = AICImage(symbol: symbol, size: 11, weight: .medium, color: AIC.t3)
        label = AICText(AIC.text(text, AIC.font(12.5), AIC.t3, wrap: true, lineHeight: 1.4), wraps: true)
        super.init(frame: .zero)
        tap.onPress = onTap
        tap.layer?.cornerRadius = 10
        tap.hoverColor = NSColor(white: 1, alpha: 0.04)
        tap.pressColor = NSColor(white: 1, alpha: 0.08)
        addSubview(tap)
        tap.addSubview(icon)
        tap.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var enabled: Bool {
        get { tap.enabled }
        set { tap.enabled = newValue; tap.alphaValue = newValue ? 1 : 0.5 }
    }

    override func measure(_ w: CGFloat) -> CGFloat {
        let ls = label.size(w - 12 - 19 - 4)
        let H = max(18, ls.height) + 4
        // 稿里 padding 10px 12px 0：上面 10 留给间距，点的区域上下各多 2
        tap.frame = NSRect(x: 0, y: 8, width: min(w, 12 + 19 + ls.width + 12), height: H)
        icon.frame = NSRect(x: 12, y: AIC.px((min(H, 22) - 13) / 2), width: 13, height: 13)
        label.frame = NSRect(x: 31, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        return 8 + H
    }
}

/// 选项卡的正文：拍过板的只留那一个，没拍的一个个列、展开着一个
enum AICChoiceBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card, s = x.state
        if let p = s.picked, c.options.indices.contains(p.option) {
            let o = c.options[p.option]
            let a = o.actions.indices.contains(p.action) ? o.actions[p.action] : nil
            b.add(AICOptionItem(index: p.option, option: o, open: false, picked: a?.done ?? a?.title ?? "已选", buttons: [], onTap: nil),
                gap: b.next + 6)
            if c.options.count > 1 {
                let l = AICLinkItem(symbol: "arrow.clockwise", text: "换一个（另外 \(c.options.count - 1) 个）", onTap: x.onReopen)
                l.enabled = !x.readOnly && !s.stale
                b.add(l, gap: 0)
            }
        } else {
            let sel = AICardViewRules.openOption(c, s), select = x.onSelectOption
            for (i, o) in c.options.enumerated() {
                let open = i == sel
                let buttons = open && !s.stale ? o.actions.enumerated().map { j, a in x.button("o\(i):\(j)", a) } : []
                // 以前的一版：选项点不开（展开哪个是现在这版的事）
                let item = AICOptionItem(index: i, option: o, open: open, picked: nil, buttons: buttons, onTap: x.oldVersion ? nil : { select(open ? -1 : i) })
                b.add(item, gap: i == 0 ? b.next + 6 : 6)
            }
            if let hint = c.noneHint, !hint.isEmpty, !s.stale {
                let l = AICLinkItem(symbol: "mic", text: hint, onTap: x.onNoneHint)
                l.enabled = !x.readOnly
                b.add(l, gap: 0)
            }
        }
        b.next = 12
    }
}
