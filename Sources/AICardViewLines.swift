// AICardViewLines.swift — 各种卡都用的几种行：状态行、有底色的一段字、顶上那条「有更新」、一行小字、撤回了
import Cocoa

/// 状态行：绿色 ✓（做好了）或琥珀点（要留意）+ 一句话
final class AICStatusItem: AICItem {
    private let mark: NSView
    private let label: AICText

    init(_ text: String, warn: Bool) {
        if warn {
            let d = AICFlipped(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
            d.wantsLayer = true
            d.layer?.backgroundColor = AIC.amber.cgColor
            d.layer?.cornerRadius = 3.5
            d.layer?.shadowColor = AIC.amber.cgColor
            d.layer?.shadowOpacity = 1
            d.layer?.shadowRadius = 4
            d.layer?.shadowOffset = .zero
            mark = d
        } else {
            mark = AICImage(symbol: "checkmark", size: 10.5, weight: .semibold, color: AIC.green)
        }
        label = AICText(AIC.text(text, AIC.font(12), warn ? AIC.amber : AIC.green, wrap: true, lineHeight: 1.45), wraps: true)
        super.init(frame: .zero)
        addSubview(mark)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.size(w - 19)
        label.frame = NSRect(x: 19, y: 0, width: w - 19, height: s.height)
        let firstLine: CGFloat = min(s.height, 16)
        if mark is AICImage {
            mark.frame = NSRect(x: 0, y: AIC.px((firstLine - 13) / 2), width: 13, height: 13)
        } else {
            mark.frame = NSRect(x: 3, y: AIC.px((firstLine - 7) / 2), width: 7, height: 7)
        }
        return s.height
    }
}

/// 有底色的一段字：草稿框、确认卡正文、改动、「改了啥」
final class AICBoxItem: AICItem {
    enum Style { case draft, dark, update, fail }
    private let label: AICText
    private let pad: NSEdgeInsets
    private let icon: AICImage?

    init(_ text: NSAttributedString, style: Style) {
        label = AICText(text, wraps: true)
        switch style {
        case .draft: pad = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        case .dark: pad = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        case .update: pad = NSEdgeInsets(top: 6, left: 9, bottom: 6, right: 9)
        case .fail: pad = NSEdgeInsets(top: 8, left: 32, bottom: 8, right: 12)
        }
        icon = style == .fail ? AICImage(symbol: "exclamationmark.triangle.fill", size: 11, weight: .medium, color: AIC.amber) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        switch style {
        case .draft:
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = AIC.hair.cgColor
            layer?.cornerRadius = 14
        case .dark:
            layer?.backgroundColor = NSColor(white: 0, alpha: 0.28).cgColor
            layer?.cornerRadius = 12
        case .update:
            layer?.backgroundColor = AIC.blue.withAlphaComponent(0.08).cgColor
            layer?.cornerRadius = 10
        case .fail:
            layer?.backgroundColor = AIC.amber.withAlphaComponent(0.08).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = AIC.amber.withAlphaComponent(0.28).cgColor
            layer?.cornerRadius = 12
        }
        addSubview(label)
        if let icon { addSubview(icon) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tw = max(20, w - pad.left - pad.right)
        let s = label.size(tw)
        label.frame = NSRect(x: pad.left, y: pad.top, width: tw, height: s.height)
        icon?.frame = NSRect(x: 12, y: pad.top + 1, width: 14, height: 14)
        return ceil(pad.top + s.height + pad.bottom)
    }
}

/// 你正在操作时报上来的新版 / 撤回：卡片顶上一条（稿里 .upbar）——蓝点 + 「有更新：…」/「这张撤回了：…」+ 白底「换上」/「收起」；整条都能点
final class AICUpdateBarItem: AICItem {
    let tap: AICTap
    private let dot = AICFlipped()
    private let label: AICText
    private let pill = AICFlipped()
    private let pillText: AICText

    init(text: String, action: String, onTap: @escaping () -> Void) {
        tap = AICTap(label: action)
        label = AICText(AIC.text(text, AIC.font(12), AIC.blueText, wrap: true, lineHeight: 1.4), wraps: true)
        pillText = AICText(AIC.text(action, AIC.font(11.5, .semibold), AIC.ink))
        super.init(frame: .zero)
        tap.onPress = onTap
        tap.layer?.cornerRadius = 12
        tap.layer?.borderWidth = 1
        tap.layer?.borderColor = AIC.blue.withAlphaComponent(0.32).cgColor
        tap.baseColor = AIC.blue.withAlphaComponent(0.13)
        tap.hoverColor = AIC.blue.withAlphaComponent(0.2)
        tap.pressColor = AIC.blue.withAlphaComponent(0.26)
        tap.setAccessibilityValue(text)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AIC.blue.cgColor
        dot.layer?.cornerRadius = 3
        dot.layer?.shadowColor = AIC.blue.cgColor
        dot.layer?.shadowOpacity = 0.9
        dot.layer?.shadowRadius = 3
        dot.layer?.shadowOffset = .zero
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.white.cgColor
        addSubview(tap)
        [dot, label, pill].forEach(tap.addSubview)
        pill.addSubview(pillText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var text: String { label.text.string }

    override func measure(_ w: CGFloat) -> CGFloat {
        let ps = pillText.naturalSize
        let pw = ceil(ps.width) + 22, ph: CGFloat = 22
        let lx: CGFloat = 10 + 6 + 8
        let ls = label.size(max(40, w - lx - 8 - pw - 6))
        let H = max(34, ceil(ls.height) + 12)
        tap.frame = NSRect(x: 0, y: 0, width: w, height: H)
        dot.frame = NSRect(x: 10, y: AIC.px((H - 6) / 2), width: 6, height: 6)
        label.frame = NSRect(x: lx, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        pill.frame = NSRect(x: w - 6 - pw, y: AIC.px((H - ph) / 2), width: pw, height: ph)
        pill.layer?.cornerRadius = ph / 2
        pillText.frame = NSRect(x: 11, y: AIC.px((ph - ps.height) / 2), width: ceil(ps.width), height: ps.height)
        return H
    }
}

/// 一行小字（自动重试：「满房了 · 2 秒后自动重试」）：前面一个小图标
final class AICNoteItem: AICItem {
    private let icon: AICImage
    private let label: AICText

    init(_ text: String, symbol: String, color: NSColor) {
        icon = AICImage(symbol: symbol, size: 10, weight: .semibold, color: color)
        label = AICText(AIC.text(text, AIC.font(12), color, wrap: true, lineHeight: 1.4), wraps: true)
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var text: String { label.text.string }

    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.size(max(20, w - 18))
        label.frame = NSRect(x: 18, y: 0, width: max(20, w - 18), height: s.height)
        icon.frame = NSRect(x: 2, y: AIC.px((min(s.height, 17) - 12) / 2), width: 12, height: 12)
        return s.height
    }
}

/// 撤回了：小标签 + 划掉的标题 + 原因
final class AICDropItem: AICItem {
    private let dropTag = AICBadge("撤回了", .outline)
    private let title: AICText
    private let why: AICText

    init(title: String, why: String) {
        self.title = AICText(AIC.text(title, AIC.font(12.5, .medium), AIC.t2, wrap: true, lineHeight: 1.35, strike: NSColor(white: 1, alpha: 0.4)), wraps: true)
        self.why = AICText(AIC.text(why, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.35), wraps: true)
        super.init(frame: .zero)
        addSubview(dropTag)
        addSubview(self.title)
        addSubview(self.why)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let H: CGFloat = 20
        dropTag.frame = NSRect(x: 0, y: 1, width: dropTag.preferredWidth, height: dropTag.height)
        var x = dropTag.preferredWidth + 8
        let hasWhy = why.text.length > 0
        // 一行放得下：标题、原因并排；放不下：标题折行，原因挪到标题下面（都显示全）
        if title.naturalWidth + (hasWhy ? 8 + why.naturalWidth : 0) <= w - x {
            let ts = title.size(w - x)
            title.frame = NSRect(x: x, y: AIC.px((H - ts.height) / 2), width: ts.width, height: ts.height)
            x += ts.width + 8
            let ws = why.size(max(1, w - x))
            why.frame = NSRect(x: x, y: AIC.px((H - ws.height) / 2), width: ws.width, height: ws.height)
            return H
        }
        let tw = max(40, w - x)
        let ts = title.size(tw)
        let ty = AIC.px((H - title.firstLineHeight) / 2)
        title.frame = NSRect(x: x, y: ty, width: ts.width, height: ts.height)
        var y = ty + ts.height
        if hasWhy {
            let ws = why.size(tw)
            why.frame = NSRect(x: x, y: y + 2, width: ws.width, height: ws.height)
            y += 2 + ws.height
        }
        return max(H, ceil(y + ty))
    }
}
