// AICardViewDiff.swift — 改动卡：删掉的划掉、加上的绿底；「改了啥」
import Cocoa

/// 改动卡的正文；确认卡里的改动、「改了啥」也用这里的字
enum AICDiffBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card
        b.add(AICBoxItem(text(c.diff), style: .dark), gap: b.next)
        b.next = 11
    }

    static func text(_ spans: [AICardDiffSpan]) -> NSAttributedString {
        let t = NSMutableAttributedString()
        let f = AIC.font(12.5)
        for sp in spans {
            switch sp {
            case .same(let s): t.append(AIC.text(s, f, AIC.t2, wrap: true, lineHeight: 1.65))
            case .del(let s): t.append(AIC.text(s, f, AIC.red, wrap: true, lineHeight: 1.65, strike: AIC.red.withAlphaComponent(0.6)))
            case .ins(let s):
                var a = AIC.attrs(f, AIC.green, wrap: true, lineHeight: 1.65)
                a[.backgroundColor] = AIC.green.withAlphaComponent(0.13)
                t.append(NSAttributedString(string: s, attributes: a))
            }
        }
        return t
    }

    /// 「改了啥」：旧的划掉 → 新的；你按的是旧版本的按钮时最上面请你再按一次
    static func changes(_ s: AICardState) -> NSAttributedString {
        let t = NSMutableAttributedString()
        if s.recheck {
            // 你按的是旧版本的按钮：先换上了新版，看清改了啥再按一次
            t.append(AIC.text("这张刚更新了，看一下改了啥，再按一次", AIC.font(12, .semibold), AIC.blueText, wrap: true, lineHeight: 1.45))
        }
        for (i, ch) in s.changes.enumerated() {
            if i > 0 || s.recheck { t.append(NSAttributedString(string: "\n")) }
            if !ch.old.isEmpty {
                t.append(AIC.text(ch.old, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.45, strike: AIC.t3))
                t.append(AIC.text("  →  ", AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.45))
            }
            t.append(AIC.text(ch.new, AIC.font(12, .medium), AIC.blueText, wrap: true, lineHeight: 1.45))
        }
        return t
    }
}
