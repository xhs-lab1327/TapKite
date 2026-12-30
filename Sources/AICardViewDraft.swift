// AICardViewDraft.swift — 草稿卡：正文 + 「换个语气」那排小胶囊
import Cocoa

/// 一排小胶囊（草稿卡：换个语气 / 换成 …）
final class AICChipsItem: AICItem {
    private let views: [NSView]
    private let sizes: [CGSize]

    init(leading: String?, chips: [AICTap]) {
        var v: [NSView] = [], s: [CGSize] = []
        if let leading {
            let l = AICText(AIC.text(leading, AIC.font(12), AIC.t3))
            v.append(l)
            s.append(CGSize(width: l.naturalWidth + 2, height: l.naturalSize.height))
        }
        for c in chips {
            v.append(c)
            s.append(c.frame.size)
        }
        views = v
        sizes = s
        super.init(frame: .zero)
        v.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        aicFlow(views, widths: sizes.map(\.width), heights: sizes.map(\.height), in: w)
    }

    /// 描边小胶囊；frame.size 就是它要的大小
    static func chip(_ text: String?, symbol: String? = nil, strong: Bool, label: String) -> AICTap {
        let t = AICTap(label: label)
        let fg = strong ? AIC.t1 : AIC.t2
        var w: CGFloat = 0
        if let text {
            let l = AICText(AIC.text(text, AIC.font(12), fg))
            let s = l.naturalSize
            l.frame = NSRect(x: 10, y: AIC.px((24 - s.height) / 2), width: s.width, height: s.height)
            t.addSubview(l)
            w = s.width + 20
        } else if let symbol {
            let i = AICImage(symbol: symbol, size: 9, weight: .semibold, color: fg)
            i.frame = NSRect(x: 7, y: 6, width: 12, height: 12)
            t.addSubview(i)
            w = 26
        }
        t.frame = NSRect(x: 0, y: 0, width: ceil(w), height: 24)
        t.layer?.cornerRadius = 12
        t.layer?.borderWidth = 1
        t.layer?.borderColor = NSColor(white: 1, alpha: strong ? 0.24 : 0.15).cgColor
        t.hoverColor = NSColor(white: 1, alpha: 0.06)
        t.pressColor = NSColor(white: 1, alpha: 0.12)
        return t
    }
}

/// 草稿卡的正文：现在这种语气的字，几种语气时下面一排「换个语气」
enum AICDraftBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card, s = x.state
        let tone = AICardViewRules.toneIndex(c, s), setOpen = x.setTonesOpen, pick = x.onTone
        let text = tone.map { c.tones[$0].text } ?? c.body ?? ""
        b.add(AICBoxItem(AIC.text(text, AIC.font(13.5), AIC.t1, wrap: true, lineHeight: 1.6), style: .draft), gap: b.next)
        b.next = 11
        if c.tones.count > 1 {
            let canUse = !x.readOnly && s.busy.isEmpty && !s.stale
            var chips: [AICTap] = []
            if x.tonesOpen {
                for (i, t) in c.tones.enumerated() where i != tone {
                    let chip = AICChipsItem.chip(t.name, strong: true, label: "换成" + t.name)
                    chip.onPress = { setOpen(false); pick(i) }
                    chips.append(chip)
                }
                let close = AICChipsItem.chip(nil, symbol: "xmark", strong: false, label: "不换了")
                close.onPress = { setOpen(false) }
                chips.append(close)
            } else {
                let chip = AICChipsItem.chip("换个语气", strong: true, label: "换个语气")
                chip.onPress = { setOpen(true) }
                chips.append(chip)
            }
            chips.forEach { $0.enabled = canUse; if x.readOnly { $0.alphaValue = 0.5 } }
            b.add(AICChipsItem(leading: x.tonesOpen ? "换成" : nil, chips: chips), gap: 10)
        }
    }
}
