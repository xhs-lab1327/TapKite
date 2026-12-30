// AICardViewMetric.swift — 数字卡：大数字、变化、条形
import Cocoa

/// 数字：大数字 + 单位 + 红色变化 + 小字 + 条形（有基准的画成基准 + 红色超出部分）
final class AICMetricItem: AICItem {
    private let big: AICText
    private let bigFont = AIC.digits(34, .semibold)
    private let delta: NSView?
    private let deltaLabel: AICText?
    private let sub: AICText?
    private let bars: [AICBarRow]

    init(_ c: AICard) {
        let s = NSMutableAttributedString(string: c.big ?? "", attributes: [.font: bigFont, .foregroundColor: AIC.t1, .kern: -0.68])
        if let u = c.unit, !u.isEmpty {
            if s.length > 0 { s.addAttribute(.kern, value: 3, range: NSRange(location: s.length - 1, length: 1)) }
            s.append(NSAttributedString(string: u, attributes: [.font: AIC.font(15, .semibold), .foregroundColor: AIC.t1]))
        }
        big = AICText(s)
        if let d = c.delta, !d.isEmpty {
            let v = AICFlipped()
            v.wantsLayer = true
            v.layer?.backgroundColor = AIC.rgb(0xff5a46, 0.15).cgColor
            v.layer?.cornerRadius = 6
            let l = AICText(AIC.text(d, AIC.font(12, .semibold), AIC.red))
            v.addSubview(l)
            delta = v
            deltaLabel = l
        } else {
            delta = nil
            deltaLabel = nil
        }
        sub = c.sub.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.45), wraps: true) }
        let maxV = c.bars.map(\.value).max() ?? 1
        bars = c.bars.map { AICBarRow($0, maxValue: maxV) }
        super.init(frame: .zero)
        addSubview(big)
        if let delta { addSubview(delta) }
        if let sub { addSubview(sub) }
        bars.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let bs = big.size(w)
        big.frame = NSRect(x: 0, y: 0, width: bs.width, height: bs.height)
        let baseline = ceil(bigFont.ascender)
        var deltaBelow: CGFloat = 0
        if let delta, let deltaLabel {
            let ls = deltaLabel.size(w - 12)
            let dw = ls.width + 12
            // 和大数字基线对齐（稿里 align-items: baseline）；数字太长、旁边放不下就挪到数字下面一行
            let pillBaseline = (20 - ls.height) / 2 + AIC.font(12, .semibold).ascender
            if bs.width + 9 + dw <= w {
                delta.frame = NSRect(x: bs.width + 9, y: AIC.px(baseline - pillBaseline), width: dw, height: 20)
            } else {
                delta.frame = NSRect(x: 0, y: bs.height - 3, width: dw, height: 20)
                deltaBelow = 22
            }
            deltaLabel.frame = NSRect(x: 6, y: AIC.px((20 - ls.height) / 2), width: ls.width, height: ls.height)
        }
        // 稿里大数字 line-height 1.05：自然行高下面多出来的那点收回来
        var y = bs.height - 5 + deltaBelow
        if let sub {
            let ss = sub.size(w)
            sub.frame = NSRect(x: 0, y: y + 2, width: w, height: ss.height)
            y += 2 + ss.height
        }
        if !bars.isEmpty {
            y += 13
            // 名字、数字两列按最长的那个留（稿里固定 62 / 46，长一点的名字就只剩省略号），条至少留三成
            let lw = min(max(62, ceil(bars.map(\.labelNatural).max() ?? 0)), floor(w * 0.4))
            let vw = min(max(46, ceil(bars.map(\.valueNatural).max() ?? 0)), floor(w * 0.3))
            for (i, b) in bars.enumerated() {
                b.labelW = lw
                b.valueW = vw
                if i > 0 { y += 8 }
                let bh = b.rowHeight(labelWidth: lw)
                b.frame = NSRect(x: 0, y: y, width: w, height: bh)
                b.needsLayout = true
                y += bh
            }
        }
        return y
    }
}

final class AICBarRow: AICFlipped {
    private let label: AICText
    private let value: AICText
    private let track = AICFlipped()
    private let fill = AICFlipped()
    private let over = AICFlipped()
    private let bar: AICardBar
    private let maxValue: Double
    /// 左边名字、右边数字那两列的宽度（一张卡里几行取一样的：按最长的那个算，见 AICMetricItem）
    var labelW: CGFloat = 62 { didSet { needsLayout = true } }
    var valueW: CGFloat = 46 { didSet { needsLayout = true } }
    var labelNatural: CGFloat { label.naturalWidth }
    var valueNatural: CGFloat { value.naturalWidth }
    /// 名字那列宽 w 时这一行要多高（名字放不下折行）
    func rowHeight(labelWidth w: CGFloat) -> CGFloat { max(20, label.size(w).height + 2) }

    init(_ b: AICardBar, maxValue: Double) {
        bar = b
        self.maxValue = maxValue
        label = AICText(AIC.text(b.label, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.25), wraps: true)
        let shown = b.display ?? Self.format(b.value)
        let isOver = (b.base.map { b.value > $0 }) ?? false
        value = AICText(AIC.text(shown, AIC.digits(12, .semibold), isOver ? AIC.red : AIC.t1))
        super.init(frame: .zero)
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        track.layer?.cornerRadius = 4
        track.layer?.masksToBounds = true
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        fill.layer?.cornerRadius = 4
        over.wantsLayer = true
        over.layer?.backgroundColor = AIC.redBar.cgColor
        over.layer?.cornerRadius = 4
        over.layer?.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        over.layer?.shadowColor = AIC.redBar.cgColor
        over.layer?.shadowOpacity = 0.6
        over.layer?.shadowRadius = 4
        over.layer?.shadowOffset = .zero
        track.addSubview(fill)
        track.addSubview(over)
        addSubview(label)
        addSubview(track)
        addSubview(value)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue("\(b.label) \(shown)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        let ls = label.size(labelW)
        label.frame = NSRect(x: 0, y: AIC.px((h - ls.height) / 2), width: ls.width, height: ls.height)
        let vs = value.size(valueW)
        value.frame = NSRect(x: w - vs.width, y: AIC.px((h - vs.height) / 2), width: vs.width, height: vs.height)
        let tx: CGFloat = labelW + 9, tw = max(10, w - labelW - valueW - 18)
        track.frame = NSRect(x: tx, y: AIC.px((h - 8) / 2), width: tw, height: 8)
        if let base = bar.base, base > 0 {
            // 基准占 1/1.3，超出部分按比例接在后面
            let k = 1.3
            let baseW = tw / CGFloat(k)
            if bar.value >= base {
                let ow = min(tw - baseW, tw * CGFloat((bar.value / base - 1) / k))
                fill.frame = NSRect(x: 0, y: 0, width: baseW, height: 8)
                over.frame = NSRect(x: baseW, y: 0, width: max(0, ow), height: 8)
                over.isHidden = ow <= 0
            } else {
                fill.frame = NSRect(x: 0, y: 0, width: baseW * CGFloat(bar.value / base), height: 8)
                over.isHidden = true
            }
        } else {
            fill.frame = NSRect(x: 0, y: 0, width: tw * CGFloat(maxValue > 0 ? bar.value / maxValue : 0), height: 8)
            over.isHidden = true
        }
    }
}

/// 数字卡的正文
enum AICMetricBody {
    static func fill(_ b: inout AICardBody, _ x: AICardBodyContext) {
        let c = x.card
        b.add(AICMetricItem(c), gap: b.next)
        b.next = 11
    }
}
