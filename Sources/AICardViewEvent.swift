// AICardViewEvent.swift — 日程卡：日期方块 + 标题 + 时间地点
import Cocoa

/// 白色日期方块：红色月份条 + 日 + 星期
final class AICDateTile: AICFlipped {
    private let face = AICFlipped()
    private let bar = AICFlipped()
    private let month: AICText
    private let day: AICText
    private let week: AICText

    init(_ e: AICardEvent) {
        month = AICText(AIC.text(e.month ?? "", AIC.font(10, .bold), .white))
        day = AICText(AIC.text(e.day ?? "", AIC.font(25, .semibold), AIC.ink, kern: -0.5))
        week = AICText(AIC.text(e.weekday ?? "", AIC.font(9.5), AIC.rgb(0x8a8a8e)))
        super.init(frame: NSRect(x: 0, y: 0, width: 54, height: 58))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        layer?.shadowPath = CGPath(roundedRect: CGRect(x: 4, y: 6, width: 46, height: 50), cornerWidth: 12, cornerHeight: 12, transform: nil)
        face.wantsLayer = true
        face.layer?.backgroundColor = NSColor.white.cgColor
        face.layer?.cornerRadius = 13
        face.layer?.cornerCurve = .continuous
        face.layer?.masksToBounds = true
        bar.wantsLayer = true
        bar.layer?.backgroundColor = AIC.calRed.cgColor
        addSubview(face)
        face.addSubview(bar)
        bar.addSubview(month)
        face.addSubview(day)
        face.addSubview(week)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue([e.month, e.day, e.weekday].compactMap { $0 }.joined(separator: " "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        face.frame = bounds
        bar.frame = NSRect(x: 0, y: 0, width: 54, height: 16)
        func center(_ t: AICText, _ top: CGFloat, _ lineH: CGFloat) {
            let s = t.naturalSize
            t.frame = NSRect(x: AIC.px((54 - s.width) / 2), y: AIC.px(top + (lineH - s.height) / 2), width: s.width, height: s.height)
        }
        center(month, 0, 16)
        center(day, 16, 27)
        center(week, 43, 12)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 日期方块 + 标题 + 时间地点
final class AICEventItem: AICItem {
    private let tile: AICDateTile
    private let title: AICText
    private let sub: AICText

    init(_ e: AICardEvent) {
        tile = AICDateTile(e)
        title = AICText(AIC.text(e.title, AIC.font(16, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, kern: -0.16), wraps: true)
        let s = [e.time, e.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        sub = AICText(AIC.text(s, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.42), wraps: true)
        super.init(frame: .zero)
        addSubview(tile)
        addSubview(title)
        addSubview(sub)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tw = max(40, w - 68)
        let ts = title.size(tw)
        let ss = sub.text.length == 0 ? .zero : sub.size(tw)
        let gap: CGFloat = ss.height > 0 ? 3 : 0
        let textH = ts.height + gap + ss.height
        let H = max(58, textH)
        tile.frame = NSRect(x: 0, y: AIC.px((H - 58) / 2), width: 54, height: 58)
        let y0 = AIC.px((H - textH) / 2)
        title.frame = NSRect(x: 68, y: y0, width: tw, height: ts.height)
        sub.frame = NSRect(x: 68, y: y0 + ts.height + gap, width: tw, height: ss.height)
        return H
    }
}

/// 日程卡的正文
enum AICEventBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card
        if let e = c.event { b.add(AICEventItem(e), gap: b.next); b.next = 11 }
    }
}
