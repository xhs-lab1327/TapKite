// AICardViewConfirm.swift — 确认卡：几行键值、正文、改动
import Cocoa

/// 确认卡里的几行 key：value（稿里 .cfr）
final class AICKVItem: AICItem {
    private let keys: [AICText]
    private let values: [AICText]
    private let keyW: CGFloat

    init(_ kv: [AICardKV]) {
        keys = kv.map { AICText(AIC.text($0.key, AIC.font(12.5), AIC.t3, wrap: true, lineHeight: 1.45), wraps: true) }
        values = kv.map { AICText(AIC.text($0.value, AIC.font(12.5, .medium), AIC.t1, wrap: true, lineHeight: 1.45), wraps: true) }
        keyW = min(96, max(44, keys.map(\.naturalWidth).max() ?? 0))
        super.init(frame: .zero)
        keys.forEach(addSubview)
        values.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        let vx = keyW + 10, vw = max(20, w - vx)
        for (i, k) in keys.enumerated() {
            if i > 0 { y += 4 }
            let ks = k.size(keyW), vs = values[i].size(vw)
            k.frame = NSRect(x: 0, y: y, width: ks.width, height: ks.height)
            values[i].frame = NSRect(x: vx, y: y, width: vw, height: vs.height)
            y += max(ks.height, vs.height)
        }
        return y
    }
}

/// 确认卡的正文
enum AICConfirmBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card
        var above = false
        if let e = c.event { b.add(AICEventItem(e), gap: b.next); above = true }
        if !c.kv.isEmpty { b.add(AICKVItem(c.kv), gap: above ? 10 : b.next); above = true }
        if let text = c.body, !text.isEmpty {
            b.add(AICBoxItem(AIC.text(text, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.6), style: .dark), gap: above ? 10 : b.next)
            above = true
        }
        if !c.diff.isEmpty { b.add(AICBoxItem(AICDiffBody.text(c.diff), style: .dark), gap: above ? 10 : b.next) }
        b.next = 11
    }
}
