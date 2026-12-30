// AIViewCard.swift — 视图卡（第 9 种卡）：积木优先，画布兜底。这里是积木的原生视图和视图卡共用的样式
//
// 设计稿：审阅页 v3.3「视图卡：积木优先，画布兜底；能画就画」。8 种卡装不下的可视化由视图卡画，分两档：
// - 积木：Agent 写声明式组件（数据 + 布局），TapKite 用原生控件画，< 0.1 秒、和别的卡一个样子（本文件）
// - 画布：Agent 写一段自包含的 HTML / SVG（可以带脚本），放进 WKWebView 沙盒里跑，出图前先自检（AICanvasSandbox.swift）
// 数据、宽容解析、给 Agent 的说明在 AIViewSpec.swift（只依赖 Foundation）。
//
// 对外 API
// - AIViewBlocksView(spec:width:) / (blocks:alt:width:)：积木画成原生视图。宽度给定、高度看 intrinsicContentSize / height(forWidth:)，
//     最高 480pt（放不下的积木整块不画，droppedBlocks 记个数）；一块都画不出来时显示 alt。
//     只有组件自带的交互：折线悬停看那一天的数、地图悬停看点名；点击、长按照样落到卡片上（hitTest 返回 nil）。
//     map：先画示意图，MapKit 底图到了再铺上；flow（关系图）在 AIViewFlowView.swift
// - AIViewStyle：视图卡共用的颜色和字体（和 AICardViewStyle 里的 AIC 一致：浅色模式也是黑块）
import Cocoa
import MapKit

// MARK: - 样式（和 AICardViewStyle 的 AIC 一致）

enum AIViewStyle {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }
    static let t1 = NSColor(white: 1, alpha: 0.93)
    static let t2 = NSColor(white: 1, alpha: 0.62)
    static let t3 = NSColor(white: 1, alpha: 0.42)
    static let hair = NSColor(white: 1, alpha: 0.085)
    static let green = rgb(0x7ee2a0)
    static let amber = rgb(0xffb547)
    static let amberText = rgb(0xffd28a)
    static let red = rgb(0xff8f80)
    static let redBar = rgb(0xff6b5b)
    static let blue = rgb(0x3fb0ff)
    static let ink = rgb(0x111111)
    /// 卡片黑色核心的颜色（画布底下就是它）
    static let card = rgb(0x111113)
    static let rainbow: [NSColor] = [0xA85CF5, 0x3D87FF, 0x3FB0FF, 0x8A6CFF, 0xF57BD8, 0xFF5468, 0xFFA24D, 0xF57BD8].map { rgb($0) }
    /// 折线没写颜色时按顺序取：蓝、琥珀、灰白、绿、紫
    static let series: [NSColor] = [rgb(0x3fb0ff), rgb(0xffb547), NSColor(white: 1, alpha: 0.4), rgb(0x7ee2a0), rgb(0xa85cf5)]

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: weight) }

    static func text(_ s: String, _ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil,
                     kern: CGFloat = 0, align: NSTextAlignment = .natural) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        p.alignment = align
        if wrap, let lh = lineHeight { p.lineSpacing = max(0, font.pointSize * lh - (font.ascender - font.descender + font.leading)) }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if kern != 0 { a[.kern] = kern }
        let one = wrap || !s.contains(where: \.isNewline) ? s
            : s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return NSAttributedString(string: one, attributes: a)
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    static func px(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }

    /// 数字的显示（同 AIViewSpec.format）
    static func format(_ v: Double, decimals: Int?) -> String { AIViewSpec.format(v, decimals: decimals) }

    /// "#3FB0FF" / "#3fb" / "#3FB0FF80" / "rgba(255,181,71,.7)" / blue、amber、gray…
    static func color(_ s: String) -> NSColor? { AIViewColor.parse(s).map(nsColor) }

    static func nsColor(_ c: AIViewColor) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r), green: CGFloat(c.g), blue: CGFloat(c.b), alpha: CGFloat(c.a))
    }

    static func size(_ s: NSAttributedString, width: CGFloat = 1e5) -> CGSize {
        let r = s.boundingRect(with: CGSize(width: max(1, width), height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    /// 折了行的字从 rect 顶上往下画（高度是量好的）
    static func drawWrapped(_ s: NSAttributedString, in r: NSRect) {
        s.draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    /// 单行字画在 rect 里（竖直居中、放不下尾部省略）
    static func draw(_ s: NSAttributedString, in r: NSRect) {
        let h = size(s).height
        s.draw(with: NSRect(x: r.minX, y: px(r.minY + (r.height - h) / 2), width: r.width, height: h),
               options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
}

// MARK: - 积木视图

/// 积木的共同基类：自己画（翻转坐标）、不吃点击（点击和长按落到卡片上）。关系图在 AIViewFlowView.swift 里继承它，所以不是 fileprivate
class AIVBlockView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 和上一块的间距
    var gapAbove: CGFloat { 12 }
    /// 按宽度排好，返回高度
    func measure(_ w: CGFloat) -> CGFloat { 0 }

    // 展开 / 收起（表格「还有 N 行」、键值里截断的长文字）：只有那一行接点击，别处照旧落到卡片上
    /// 有没有收着的内容
    var canExpand: Bool { false }
    private(set) var expanded = false
    /// 展开 / 收起后（高度变了）
    var onToggle: (() -> Void)?
    /// 接点击的那几行（自己的坐标）
    var toggleRects: [NSRect] { [] }
    private var downAt: (p: NSPoint, t: TimeInterval)?

    func setExpanded(_ on: Bool) {
        guard on != expanded, canExpand || expanded else { return }
        expanded = on
        onToggle?()
    }

    private func onToggleRow(_ p: NSPoint) -> Bool { toggleRects.contains { $0.insetBy(dx: 0, dy: -4).contains(p) } }

    func toggleHit(_ pointInSuperview: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        return onToggleRow(convert(pointInSuperview, from: sv)) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        downAt = (convert(event.locationInWindow, from: nil), event.timestamp)
        super.mouseDown(with: event)        // 卡片照常记「碰过」、算长按
    }

    override func mouseUp(with event: NSEvent) {
        let d = downAt
        downAt = nil
        super.mouseUp(with: event)
        // 按住不放的是长按（引用这张卡），挪开了的不算
        guard let d, event.timestamp - d.t < 0.45 else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - d.p.x, p.y - d.p.y) < 8, onToggleRow(p) else { return }
        setExpanded(!expanded)
    }

    /// 那一行的字：「还有 11 行 ⌄」/「收起 ⌃」
    static func toggleLabel(_ text: String, open: Bool) -> NSAttributedString {
        let s = NSMutableAttributedString(attributedString: AIViewStyle.text(text, AIViewStyle.font(11.5, .medium), AIViewStyle.t2))
        s.append(AIViewStyle.text(open ? "  ⌃" : "  ⌄", AIViewStyle.font(11.5, .medium), AIViewStyle.t3))
        return s
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
}

/// 指标卡：一排 1–3 格（稿里 .vstats）
fileprivate final class AIVStatsView: AIVBlockView {
    private let stats: [AIViewStat]
    /// 每块：位置、大字、小字、大字 / 小字的高度（一行放不下时折行，整排跟着变高）
    private var tiles: [(r: NSRect, v: NSAttributedString, l: NSAttributedString, vH: CGFloat, lH: CGFloat, vWrap: Bool, lWrap: Bool)] = []
    private static let tileH: CGFloat = 54

    init(_ s: [AIViewStat]) {
        stats = s
        super.init(frame: .zero)
        setAccessibilityValue(s.map { "\($0.label) \($0.value)\($0.unit ?? "")" }.joined(separator: "；"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let n = CGFloat(max(1, stats.count)), gap: CGFloat = 7
        let tw = floor((w - gap * (n - 1)) / n)
        tiles = stats.enumerated().map { i, s in
            let color: NSColor
            switch s.tone {
            case .normal: color = AIViewStyle.t1
            case .warn: color = AIViewStyle.amber
            case .good: color = AIViewStyle.green
            case .bad: color = AIViewStyle.red
            }
            // 放不下就把大字缩小（最小 14）；还放不下就折行，不省略
            var size: CGFloat = 19
            var v = valueText(s, size, color)
            while AIViewStyle.size(v).width > tw - 20 && size > 14 { size -= 1; v = valueText(s, size, color) }
            var vH: CGFloat = 25, lH: CGFloat = 14
            let vWrap = AIViewStyle.size(v).width > tw - 20
            if vWrap {
                v = valueText(s, size, color, wrap: true)
                vH = max(25, AIViewStyle.size(v, width: tw - 20).height + 2)
            }
            var l = AIViewStyle.text(s.label, AIViewStyle.font(10.5), AIViewStyle.t3)
            let lWrap = AIViewStyle.size(l).width > tw - 20
            if lWrap {
                l = AIViewStyle.text(s.label, AIViewStyle.font(10.5), AIViewStyle.t3, wrap: true, lineHeight: 1.25)
                lH = max(14, AIViewStyle.size(l, width: tw - 20).height)
            }
            return (NSRect(x: CGFloat(i) * (tw + gap), y: 0, width: i == stats.count - 1 ? w - CGFloat(i) * (tw + gap) : tw, height: Self.tileH), v, l, vH, lH, vWrap, lWrap)
        }
        let h = tiles.map { 8 + $0.vH + $0.lH + 7 }.max() ?? Self.tileH
        for i in tiles.indices { tiles[i].r.size.height = h }
        needsDisplay = true
        return h
    }

    private func valueText(_ s: AIViewStat, _ size: CGFloat, _ color: NSColor, wrap: Bool = false) -> NSAttributedString {
        let a = NSMutableAttributedString(attributedString: AIViewStyle.text(s.value, AIViewStyle.digits(size, .semibold), color, wrap: wrap, kern: -0.19))
        if let u = s.unit, !u.isEmpty {
            a.append(AIViewStyle.text(" " + u, AIViewStyle.font(11, .medium), AIViewStyle.t2, wrap: wrap))
            a.addAttribute(.kern, value: -1.5, range: NSRange(location: s.value.utf16.count, length: 1))
        }
        return a
    }

    override func draw(_ dirtyRect: NSRect) {
        for t in tiles {
            let r = t.r
            AIViewStyle.rgb(0xffffff, 0.05).setFill()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            let inner = r.insetBy(dx: 10, dy: 0)
            let vr = NSRect(x: inner.minX, y: r.minY + 8, width: inner.width, height: t.vH)
            let lr = NSRect(x: inner.minX, y: r.minY + 8 + t.vH, width: inner.width, height: t.lH)
            if t.vWrap { AIViewStyle.drawWrapped(t.v, in: vr) } else { AIViewStyle.draw(t.v, in: vr) }
            if t.lWrap { AIViewStyle.drawWrapped(t.l, in: lr) } else { AIViewStyle.draw(t.l, in: lr) }
        }
    }
}

/// 折线（稿里的 lineSVG）：网格、刻度、上限线、「今天」、系列（渐变面积 / 虚线 / 点线）、末端标签、标注点、悬停看数
fileprivate final class AIVLineView: AIVBlockView {
    private let line: AIViewLine
    private var w: CGFloat = 340
    private var chartH: CGFloat = 132
    private let legendH: CGFloat = 17
    // 坐标
    private var xMin = 0.0, xMax = 1.0, yMin = 0.0, yMax = 1.0
    private var grid: [Double] = []
    private var ticks: [AIViewLine.Tick] = []
    private let VL: CGFloat = 4, VT: CGFloat = 16, VB: CGFloat = 18
    private var VR: CGFloat = 52
    /// 悬停：对齐后的 x（nil = 没悬停）
    private(set) var hoverX: Double?
    private var tracking: NSTrackingArea?

    init(_ l: AIViewLine) {
        line = l
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        computeRanges()
        setAccessibilityLabel(accessibilitySummary())
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var isDate: Bool { if case .date = line.axis { return true } else { return false } }
    private var categories: [String]? { if case .category(let c) = line.axis { return c } else { return nil } }

    private func computeRanges() {
        let xs = line.series.flatMap { $0.points.map(\.x) } + line.marks.map(\.x) + (line.now.map { [$0] } ?? [])
        xMin = xs.min() ?? 0
        xMax = xs.max() ?? 1
        if let c = categories, !c.isEmpty { xMin = min(xMin, 0); xMax = max(xMax, Double(c.count - 1)) }
        if xMax - xMin < 1e-9 { xMax = xMin + 1 }
        let ys = line.series.flatMap { $0.points.map(\.y) } + (line.cap.map { [$0] } ?? []) + line.marks.compactMap(\.y)
        let lo = ys.min() ?? 0, hi = ys.max() ?? 1
        var y0 = line.yMin ?? ((lo >= 0 && lo <= hi * 0.5) ? 0 : lo)
        var step = Self.niceStep(max(1e-9, (hi - y0) / 4))
        if line.yMin == nil && y0 != 0 { y0 = floor(lo / step) * step; step = Self.niceStep(max(1e-9, (hi - y0) / 4)) }
        var y1 = line.yMax ?? (ceil(hi / step) * step)
        if line.yMax == nil && y1 - hi < step * 0.1 { y1 += step }   // 顶上留点空，末端标签不贴边
        if y1 - y0 < 1e-9 { y1 = y0 + 1 }
        yMin = y0
        yMax = y1
        grid = []
        var g = (floor(y0 / step) + 1) * step
        while g < y1 - step * 0.01 && grid.count < 8 { if g > y0 + step * 0.01 { grid.append(g) }; g += step }
        ticks = line.ticks.isEmpty ? autoTicks() : line.ticks
        let rightLabels = line.cap != nil || line.series.contains { $0.endLabel != nil }
        VR = rightLabels ? 52 : 10
    }

    static func niceStep(_ raw: Double) -> Double {
        let p = pow(10, floor(log10(raw)))
        let f = raw / p
        let n: Double = f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 4 ? 4 : f <= 5 ? 5 : 10
        return n * p
    }

    private static let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()

    private func dayLabel(_ x: Double) -> String {
        let c = Self.utc.dateComponents([.month, .day], from: Date(timeIntervalSince1970: x * 86400))
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    private func xLabel(_ x: Double) -> String {
        if isDate { return dayLabel(x) }
        if let c = categories { let i = Int(x.rounded()); return c.indices.contains(i) ? c[i] : AIViewStyle.format(x, decimals: nil) }
        return AIViewStyle.format(x, decimals: nil)
    }

    private func autoTicks() -> [AIViewLine.Tick] {
        if let c = categories {
            let k = max(1, Int(ceil(Double(c.count) / 6)))
            return stride(from: 0, to: c.count, by: k).map { .init(x: Double($0), label: c[$0]) }
        }
        if isDate {
            if xMax - xMin >= 45 {
                // 每月 1 号：「10 月」
                var out: [AIViewLine.Tick] = []
                var d = Self.utc.date(from: Self.utc.dateComponents([.year, .month], from: Date(timeIntervalSince1970: xMin * 86400)))!
                while d.timeIntervalSince1970 / 86400 <= xMax + 0.01 {
                    let x = d.timeIntervalSince1970 / 86400
                    if x >= xMin - 0.01 { out.append(.init(x: x, label: "\(Self.utc.component(.month, from: d)) 月")) }
                    d = Self.utc.date(byAdding: .month, value: 1, to: d)!
                }
                if out.count >= 2 { return out }
            }
            return (0..<4).map { i in let x = (xMin + (xMax - xMin) * Double(i) / 3).rounded(); return .init(x: x, label: dayLabel(x)) }
        }
        let step = Self.niceStep((xMax - xMin) / 4)
        var out: [AIViewLine.Tick] = []
        var x = ceil(xMin / step) * step
        while x <= xMax + step * 0.01 && out.count < 7 { out.append(.init(x: x, label: AIViewStyle.format(x, decimals: nil))); x += step }
        return out
    }

    // 坐标换算
    private func X(_ x: Double) -> CGFloat { VL + CGFloat((x - xMin) / (xMax - xMin)) * (w - VL - VR) }
    private func Y(_ y: Double) -> CGFloat { VT + CGFloat(1 - (y - yMin) / (yMax - yMin)) * (chartH - VT - VB) }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        chartH = min(150, max(112, (132 * width / 340).rounded()))
        needsDisplay = true
        return chartH + legendH
    }

    // MARK: 悬停

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil).x) }
    override func mouseEntered(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil).x) }
    override func mouseExited(with event: NSEvent) { hover(at: nil) }

    /// 悬停在视图里横坐标 lx 处（nil = 移开）；对齐到最近的一天 / 数据点
    func hover(at lx: CGFloat?) {
        guard let lx else { if hoverX != nil { hoverX = nil; needsDisplay = true }; return }
        let raw = xMin + Double((lx - VL) / max(1, w - VL - VR)) * (xMax - xMin)
        var x = min(xMax, max(xMin, raw))
        let allX = line.series.flatMap { $0.points.map(\.x) }
        if isDate || (allX.allSatisfy { $0 == $0.rounded() } && xMax - xMin >= 8) || categories != nil {
            x = x.rounded()
        } else if let near = allX.min(by: { abs($0 - x) < abs($1 - x) }) {
            x = near
        }
        if x != hoverX { hoverX = x; needsDisplay = true }
    }

    private func value(_ s: AIViewLine.Series, at x: Double) -> Double? {
        let p = s.points
        guard let f = p.first, let l = p.last, x >= f.x - 1e-9, x <= l.x + 1e-9 else { return nil }
        if p.count == 1 { return f.y }
        for i in 1..<p.count where x <= p[i].x + 1e-9 {
            let a = p[i - 1], b = p[i]
            return b.x - a.x < 1e-12 ? b.y : a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
        }
        return l.y
    }

    private func fmt(_ v: Double) -> String {
        var d = line.decimals
        if d == 0 && v != v.rounded() && abs(v) < 1000 { d = 1 }
        return AIViewStyle.format(v, decimals: d) + (line.unit.map { " " + $0 } ?? "")
    }

    /// 悬停那一刻的提示（「11/23 · 实际 86.0 万 · 预算节奏 72.5 万」）
    var hoverText: String? {
        guard let x = hoverX else { return nil }
        let parts = line.series.compactMap { s in value(s, at: x).map { (s.name.isEmpty ? "" : s.name + " ") + fmt($0) } }
        guard !parts.isEmpty else { return nil }
        return ([xLabel(x)] + parts).joined(separator: " · ")
    }

    // MARK: 画

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let plotR = w - VR, bottom = chartH - VB
        let tickFont = AIViewStyle.font(9.5)
        let tickColor = NSColor(white: 1, alpha: 0.38)
        // 网格
        ctx.setLineWidth(1)
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.06).cgColor)
        for g in grid { let y = AIViewStyle.px(Y(g)) + 0.5; ctx.move(to: CGPoint(x: VL, y: y)); ctx.addLine(to: CGPoint(x: plotR, y: y)) }
        ctx.strokePath()
        // 刻度
        for (i, t) in ticks.enumerated() {
            let s = AIViewStyle.text(t.label, tickFont, tickColor)
            let sz = AIViewStyle.size(s)
            var x = X(t.x) - sz.width / 2
            if t.x <= xMin + 1e-9 || i == 0 && x < VL { x = X(t.x) }
            x = min(max(0, x), w - sz.width)
            s.draw(at: NSPoint(x: x, y: chartH - sz.height - 1))
        }
        // 右边的标签（上限、末端）：竖直方向挤开
        var right: [(y: CGFloat, s: NSAttributedString, x: CGFloat)] = []
        // 上限线
        if let cap = line.cap {
            let y = AIViewStyle.px(Y(cap)) + 0.5
            ctx.setStrokeColor(AIViewStyle.amber.withAlphaComponent(0.35).cgColor)
            ctx.setLineDash(phase: 0, lengths: [2, 3])
            ctx.move(to: CGPoint(x: VL, y: y)); ctx.addLine(to: CGPoint(x: plotR, y: y)); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            let label = line.capLabel ?? "上限 " + AIViewStyle.format(cap, decimals: nil)
            right.append((y, AIViewStyle.text(label, AIViewStyle.font(10, .semibold), AIViewStyle.amber.withAlphaComponent(0.75)), plotR + 5))
        }
        // 今天
        if let now = line.now {
            let x = AIViewStyle.px(X(now)) + 0.5
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.28).cgColor)
            ctx.setLineDash(phase: 0, lengths: [2, 3])
            ctx.move(to: CGPoint(x: x, y: VT - 6)); ctx.addLine(to: CGPoint(x: x, y: bottom)); ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            let s = AIViewStyle.text(line.nowLabel ?? (isDate ? "今天" : "现在"), tickFont, tickColor)
            let sz = AIViewStyle.size(s)
            s.draw(at: NSPoint(x: min(max(0, x - sz.width / 2), w - sz.width), y: max(0, VT - 8 - tickFont.ascender)))
        }
        // 系列
        for (i, s) in line.series.enumerated() {
            let color = s.color.map(AIViewStyle.nsColor) ?? AIViewStyle.series[i % AIViewStyle.series.count]
            let pts = s.points.map { CGPoint(x: X($0.x), y: Y($0.y)) }
            guard let first = pts.first, let last = pts.last else { continue }
            let path = CGMutablePath()
            path.addLines(between: pts)
            if s.area && pts.count > 1 {
                let area = CGMutablePath()
                area.addPath(path)
                area.addLine(to: CGPoint(x: last.x, y: Y(max(yMin, 0))))
                area.addLine(to: CGPoint(x: first.x, y: Y(max(yMin, 0))))
                area.closeSubpath()
                ctx.saveGState()
                ctx.addPath(area)
                ctx.clip()
                let bb = area.boundingBoxOfPath
                if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color.withAlphaComponent(color.alphaComponent * 0.32).cgColor, color.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
                    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: bb.minY), end: CGPoint(x: 0, y: bb.maxY), options: [])
                }
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(s.width ?? (s.dash == [5, 4] ? 1.4 : s.area ? 2.2 : 2))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if let d = s.dash { ctx.setLineDash(phase: 0, lengths: d) }
            if pts.count == 1 { ctx.fillEllipse(in: CGRect(x: first.x - 2.5, y: first.y - 2.5, width: 5, height: 5)) } else { ctx.strokePath() }
            ctx.restoreGState()
            if let e = s.endLabel {
                right.append((last.y, AIViewStyle.text(e, AIViewStyle.font(10, .semibold), color.withAlphaComponent(max(color.alphaComponent, 0.7))), last.x + 5))
            }
        }
        // 右边的标签挤开（至少隔 11pt）
        right.sort { $0.y < $1.y }
        var lastY = -CGFloat.infinity
        for (i, r) in right.enumerated() {
            let y = max(r.y, lastY + 11)
            right[i].y = y
            lastY = y
        }
        for r in right {
            let sz = AIViewStyle.size(r.s)
            r.s.draw(with: NSRect(x: r.x, y: AIViewStyle.px(r.y - sz.height / 2), width: max(10, w - r.x), height: sz.height),
                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
        // 标注点
        for m in line.marks {
            guard let y0 = m.y ?? line.series.lazy.compactMap({ self.value($0, at: m.x) }).first else { continue }
            let c = CGPoint(x: X(m.x), y: Y(y0))
            ctx.setFillColor(AIViewStyle.amber.withAlphaComponent(0.22).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16))
            ctx.setFillColor(AIViewStyle.amber.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - 3.6, y: c.y - 3.6, width: 7.2, height: 7.2))
            let s = AIViewStyle.text(m.label, AIViewStyle.font(10, .semibold), AIViewStyle.amber)
            let sz = AIViewStyle.size(s)
            s.draw(at: NSPoint(x: min(max(0, c.x - sz.width / 2), w - sz.width), y: c.y - 11 - sz.height + 3))
        }
        // 悬停
        if let hx = hoverX {
            let x = AIViewStyle.px(X(hx)) + 0.5
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.55).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: x, y: VT)); ctx.addLine(to: CGPoint(x: x, y: bottom)); ctx.strokePath()
            if let y0 = line.series.lazy.compactMap({ self.value($0, at: hx) }).first {
                let c = CGPoint(x: X(hx), y: Y(y0))
                let r = CGRect(x: c.x - 3.6, y: c.y - 3.6, width: 7.2, height: 7.2)
                ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: r)
                ctx.setStrokeColor(AIViewStyle.ink.cgColor); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: r)
            }
            if let t = hoverText {
                let s = AIViewStyle.text(t, AIViewStyle.font(11), AIViewStyle.t1)
                let sz = AIViewStyle.size(s)
                let tw = min(w, sz.width + 16)
                let tx = min(max(0, x - tw / 2), w - tw)
                let box = NSRect(x: tx, y: 0, width: tw, height: 18)
                NSColor(white: 0, alpha: 0.72).setFill()
                NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
                AIViewStyle.draw(s, in: box.insetBy(dx: 8, dy: 0))
            }
        }
        // 图例
        var lx: CGFloat = 0
        let ly = chartH + 2
        for (i, s) in line.series.enumerated() where !s.name.isEmpty {
            let color = s.color.map(AIViewStyle.nsColor) ?? AIViewStyle.series[i % AIViewStyle.series.count]
            let label = AIViewStyle.text(s.name, AIViewStyle.font(11), AIViewStyle.t3)
            let sz = AIViewStyle.size(label)
            guard lx + 19 + sz.width <= w else { break }
            let my = AIViewStyle.px(ly + legendH / 2) + 0.5
            ctx.saveGState()
            ctx.setStrokeColor(color.withAlphaComponent(max(color.alphaComponent, 0.55)).cgColor)
            ctx.setLineWidth(2)
            if let d = s.dash { ctx.setLineDash(phase: 0, lengths: d == [2, 4] ? [2, 2] : [4, 2]) }
            ctx.move(to: CGPoint(x: lx, y: my)); ctx.addLine(to: CGPoint(x: lx + 14, y: my)); ctx.strokePath()
            ctx.restoreGState()
            AIViewStyle.draw(label, in: NSRect(x: lx + 19, y: ly, width: sz.width, height: legendH))
            lx += 19 + sz.width + 14
        }
        let hint = line.hint ?? (isDate ? "悬停看每天" : "悬停看数值")
        if !hint.isEmpty {
            let s = AIViewStyle.text(hint, AIViewStyle.font(11), AIViewStyle.t3)
            let sz = AIViewStyle.size(s)
            if lx + sz.width <= w { AIViewStyle.draw(s, in: NSRect(x: w - sz.width, y: ly, width: sz.width, height: legendH)) }
        }
    }

    private func accessibilitySummary() -> String {
        var parts: [String] = []
        for s in line.series {
            guard let f = s.points.first, let l = s.points.last else { continue }
            parts.append("\(s.name.isEmpty ? "折线" : s.name)：\(xLabel(f.x)) \(fmt(f.y)) → \(xLabel(l.x)) \(fmt(l.y))")
        }
        if let c = line.cap { parts.append(line.capLabel ?? "上限 \(AIViewStyle.format(c, decimals: nil))") }
        parts += line.marks.map(\.label)
        return parts.joined(separator: "；")
    }
}

/// 条形（同指标卡的 .bar2）：标签 · 轨道 · 右边的数；有基准时超出部分标红
fileprivate final class AIVBarsView: AIVBlockView {
    private let bars: [AICardBar]
    private var labelW: CGFloat = 62, valueW: CGFloat = 46, w: CGFloat = 0
    /// 每行的顶和高：名字太长时折行，那一行变高
    private var rowY: [CGFloat] = [], rowHs: [CGFloat] = []
    private func label(_ b: AICardBar, wrap: Bool = false) -> NSAttributedString {
        AIViewStyle.text(b.label, AIViewStyle.font(12), AIViewStyle.t2, wrap: wrap, lineHeight: 1.25)
    }

    init(_ b: [AICardBar]) {
        bars = b
        super.init(frame: .zero)
        setAccessibilityValue(b.map { "\($0.label) \(Self.shown($0))" }.joined(separator: "；"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    static func shown(_ b: AICardBar) -> String { b.display ?? AIViewStyle.format(b.value, decimals: b.value == b.value.rounded() ? 0 : 1) }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        // 名字最宽占四成（至少 96）；再长就折行。数值最宽 120
        labelW = min(max(96, floor(width * 0.4)), max(40, bars.map { AIViewStyle.size(label($0)).width }.max() ?? 0))
        valueW = min(120, max(30, bars.map { AIViewStyle.size(AIViewStyle.text(Self.shown($0), AIViewStyle.digits(12, .semibold), AIViewStyle.t1)).width }.max() ?? 0))
        rowY = []
        rowHs = []
        var y: CGFloat = 0
        for (i, b) in bars.enumerated() {
            if i > 0 { y += 8 }
            let h = AIViewStyle.size(label(b)).width > labelW ? max(20, AIViewStyle.size(label(b, wrap: true), width: labelW).height + 2) : 20
            rowY.append(y)
            rowHs.append(h)
            y += h
        }
        needsDisplay = true
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        let maxV = bars.map(\.value).max() ?? 1
        for (i, b) in bars.enumerated() where i < rowY.count {
            let top = rowY[i], rh = rowHs[i]
            if rh > 20 { AIViewStyle.drawWrapped(label(b, wrap: true), in: NSRect(x: 0, y: top + 1, width: labelW, height: rh - 2)) }
            else { AIViewStyle.draw(label(b), in: NSRect(x: 0, y: top, width: labelW, height: 20)) }
            // 数值和条在这一行里竖直居中
            let y = top + (rh - 20) / 2
            let isOver = (b.base.map { b.value > $0 }) ?? false
            let v = AIViewStyle.text(Self.shown(b), AIViewStyle.digits(12, .semibold), isOver ? AIViewStyle.red : AIViewStyle.t1, align: .right)
            AIViewStyle.draw(v, in: NSRect(x: w - valueW, y: y, width: valueW, height: 20))
            let tx = labelW + 9, tw = max(10, w - labelW - valueW - 18)
            let track = NSRect(x: tx, y: y + 6, width: tw, height: 8)
            NSColor(white: 1, alpha: 0.08).setFill()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).fill()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: track, xRadius: 4, yRadius: 4).addClip()
            if let base = b.base, base > 0 {
                let k: CGFloat = 1.3, baseW = tw / k
                if b.value >= base {
                    let ow = min(tw - baseW, tw * CGFloat((b.value / base - 1)) / k)
                    NSColor(white: 1, alpha: 0.6).setFill()
                    NSBezierPath(roundedRect: NSRect(x: tx, y: track.minY, width: baseW, height: 8), xRadius: 4, yRadius: 4).fill()
                    if ow > 0 {
                        AIViewStyle.redBar.setFill()
                        let p = NSBezierPath()
                        let r = NSRect(x: tx + baseW, y: track.minY, width: ow, height: 8)
                        p.move(to: NSPoint(x: r.minX, y: r.minY)); p.line(to: NSPoint(x: r.maxX - 4, y: r.minY))
                        p.appendArc(withCenter: NSPoint(x: r.maxX - 4, y: r.midY), radius: 4, startAngle: 270, endAngle: 90, clockwise: false)
                        p.line(to: NSPoint(x: r.minX, y: r.maxY)); p.close(); p.fill()
                    }
                } else {
                    NSColor(white: 1, alpha: 0.6).setFill()
                    NSBezierPath(roundedRect: NSRect(x: tx, y: track.minY, width: baseW * CGFloat(b.value / base), height: 8), xRadius: 4, yRadius: 4).fill()
                }
            } else {
                NSColor(white: 1, alpha: 0.6).setFill()
                NSBezierPath(roundedRect: NSRect(x: tx, y: track.minY, width: tw * CGFloat(maxV > 0 ? max(0, b.value) / maxV : 0), height: 8), xRadius: 4, yRadius: 4).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

/// 表格（稿里 .mt）：表头灰字、每行下面一条细线；全是数字的列靠右；最多 4 列，先露 8 行，底下「还有 N 行」点一下展开 / 收起
fileprivate final class AIVTableView: AIVBlockView {
    private let table: AIViewTable
    private var colX: [CGFloat] = [], colW: [CGFloat] = [], align: [AIViewTable.Align] = []
    private let rowH: CGFloat = 24
    private var w: CGFloat = 0
    /// 每行的顶和高（表头在第 0 个）：格子里的字放不下时折行（收着时最多 4 行，再多才省略），那一行跟着变高
    private var rowY: [CGFloat] = [], rowHs: [CGFloat] = []

    init(_ t: AIViewTable) {
        table = t
        super.init(frame: .zero)
        setAccessibilityValue(([t.columns] + t.rows).map { $0.joined(separator: "，") }.joined(separator: "；"))
        align = t.columns.indices.map { i in
            if i < t.align.count, let a = t.align[i] { return a }
            let cells = (t.rows + t.hidden).map { $0[i] }.filter { !$0.isEmpty }
            let numeric = !cells.isEmpty && cells.allSatisfy { c in c.range(of: "^[-+¥$€£]?[0-9][0-9,.]*\\s*[%万亿千kKmMbB元]*$", options: .regularExpression) != nil }
            return numeric && i > 0 ? .right : .left
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 收着时一格最多几行
    private static let cellLines = 4
    /// 有格子折了 4 行还放不下（展开后全显示）
    private var clipped = false
    override var canExpand: Bool { !table.hidden.isEmpty || clipped }
    private var hasFooter: Bool { table.more > 0 || clipped }
    private var shownRows: [[String]] { expanded ? table.rows + table.hidden : table.rows }
    /// 底下那行（「还有 N 行」/「收起」）的位置；没有时 nil
    private var footerRect: NSRect?
    override var toggleRects: [NSRect] { canExpand || expanded ? [footerRect].compactMap { $0 } : [] }

    private func cell(_ s: String, header: Bool, col: Int, wrap: Bool = false) -> NSAttributedString {
        let al: NSTextAlignment = align[col] == .right ? .right : align[col] == .center ? .center : .left
        if header { return AIViewStyle.text(s, AIViewStyle.font(12, .medium), AIViewStyle.t3, wrap: wrap, lineHeight: 1.25, align: al) }
        return AIViewStyle.text(s, align[col] == .right ? AIViewStyle.digits(12) : AIViewStyle.font(12), AIViewStyle.t1,
                                wrap: wrap, lineHeight: 1.25, align: al)
    }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        let n = table.columns.count
        // 每列的自然宽度（加左右各 6 的内边距），放不下时从最宽的列开始压
        var nat = (0..<n).map { c in
            ([cell(table.columns[c], header: true, col: c)] + shownRows.map { cell($0[c], header: false, col: c) })
                .map { AIViewStyle.size($0).width }.max().map { $0 + 12 } ?? 24
        }
        let total = nat.reduce(0, +)
        if total > width {
            var over = total - width
            while over > 0.5 {
                guard let i = nat.indices.max(by: { nat[$0] < nat[$1] }) else { break }
                let second = nat.enumerated().filter { $0.offset != i }.map(\.element).max() ?? 40
                let cut = min(over, max(1, nat[i] - max(second, 40)))
                nat[i] -= cut
                over -= cut
                if nat.allSatisfy({ $0 <= 40.5 }) { break }
            }
        } else if n > 0 {
            // 有余：第一列（一般是名字）吃掉
            nat[0] += width - total
        }
        colW = nat
        colX = []
        var x: CGFloat = 0
        for cw in nat { colX.append(x); x += cw }
        // 被压窄的列：字折行，那一行变高；收着时最多 4 行（再多省略，底下给「展开全文」），展开后全显示
        clipped = false
        rowY = []
        rowHs = []
        var y: CGFloat = 0
        for (r, row) in ([table.columns] + shownRows).enumerated() {
            var h = rowH
            for (c, s) in row.enumerated() where c < colW.count {
                let one = AIViewStyle.size(cell(s, header: r == 0, col: c))
                guard one.width > colW[c] - 12 else { continue }
                let full = AIViewStyle.size(cell(s, header: r == 0, col: c, wrap: true), width: colW[c] - 12).height
                let lines = String(repeating: "国\n", count: Self.cellLines - 1) + "国"
                let cap = AIViewStyle.size(cell(lines, header: r == 0, col: c, wrap: true)).height + 1
                if full > cap { clipped = true }
                h = max(h, (expanded ? full : min(full, cap)) + 9)
            }
            rowY.append(y)
            rowHs.append(h)
            y += h
        }
        needsDisplay = true
        footerRect = hasFooter ? NSRect(x: 0, y: y + 3, width: width, height: 21) : nil
        return y + (hasFooter ? 24 : 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rows = [table.columns] + shownRows
        for (r, row) in rows.enumerated() where r < rowY.count {
            let y = rowY[r], rh = rowHs[r]
            for (c, s) in row.enumerated() where c < colX.count {
                let cw = colW[c] - 12
                if rh > rowH, AIViewStyle.size(cell(s, header: r == 0, col: c)).width > cw {
                    let t = cell(s, header: r == 0, col: c, wrap: true)
                    let th = min(AIViewStyle.size(t, width: cw).height, rh - 9)
                    t.draw(with: NSRect(x: colX[c] + 6, y: AIViewStyle.px(y + (rh - 1 - th) / 2), width: cw, height: th),
                           options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
                } else {
                    AIViewStyle.draw(cell(s, header: r == 0, col: c), in: NSRect(x: colX[c] + 6, y: y, width: cw, height: rh - 1))
                }
            }
            AIViewStyle.hair.setFill()
            NSRect(x: 0, y: y + rh - 1, width: w, height: 1).fill()
        }
        if hasFooter, let f = footerRect {
            // 能展开的：字亮一点、后面带个小箭头；展开后是「收起」（留不下的那些行照实说）
            let lost = table.more - table.hidden.count
            var label = expanded ? "收起" : table.more > 0 ? "还有 \(table.more) 行" : "展开全文"
            if expanded, lost > 0 { label += " · 另有 \(lost) 行太多没放进来" }
            let s = canExpand || expanded ? Self.toggleLabel(label, open: expanded) : AIViewStyle.text(label, AIViewStyle.font(11.5), AIViewStyle.t3)
            AIViewStyle.draw(s, in: NSRect(x: 6, y: f.minY + 2, width: w - 12, height: 17))
        }
    }
}

/// 时间线：左边时间、中间一串点（进行中的蓝点发光、做完的变淡）、右边标题和小字
fileprivate final class AIVTimelineView: AIVBlockView {
    private let events: [AIViewEvent]
    private var rows: [(y: CGFloat, titleH: CGFloat, subY: CGFloat, subH: CGFloat)] = []
    private var timeW: CGFloat = 0, w: CGFloat = 0

    init(_ e: [AIViewEvent]) {
        events = e
        super.init(frame: .zero)
        setAccessibilityValue(e.map { [$0.time, $0.title, $0.sub].compactMap { $0 }.joined(separator: " ") }.joined(separator: "；"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private func title(_ e: AIViewEvent) -> NSAttributedString {
        AIViewStyle.text(e.title, AIViewStyle.font(12.5, .medium), e.state == .done ? AIViewStyle.t2 : AIViewStyle.t1, wrap: true, lineHeight: 1.35)
    }
    private func sub(_ s: String) -> NSAttributedString {
        AIViewStyle.text(s, AIViewStyle.font(11.5), AIViewStyle.t3, wrap: true, lineHeight: 1.35)
    }
    private func time(_ e: AIViewEvent) -> NSAttributedString {
        AIViewStyle.text(e.time ?? "", AIViewStyle.digits(12, .medium), e.state == .now ? AIViewStyle.blue : AIViewStyle.t2)
    }

    private var textX: CGFloat { (timeW > 0 ? timeW + 10 : 0) + 18 }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        timeW = min(max(84, floor(width * 0.4)), events.map { AIViewStyle.size(time($0)).width }.max() ?? 0)
        let tw = max(40, width - textX)
        var y: CGFloat = 0
        rows = []
        for (i, e) in events.enumerated() {
            if i > 0 { y += 10 }
            let th = AIViewStyle.size(title(e), width: tw).height       // 标题、小字都显示全（太高时由容器收着，见 AIViewBlocksView）
            var h = th
            let subY = y + th + 1
            let sh = e.sub.map { max(15, AIViewStyle.size(sub($0), width: tw).height) } ?? 0
            if e.sub != nil { h += sh + 1 }
            rows.append((y, th, subY, sh))
            y += h
        }
        needsDisplay = true
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let railX = (timeW > 0 ? timeW + 10 : 0) + 4
        let tw = max(40, w - textX)
        // 连线
        if rows.count > 1 {
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor)
            ctx.setLineWidth(1)
            for i in 1..<rows.count {
                ctx.move(to: CGPoint(x: railX + 0.5, y: rows[i - 1].y + 15))
                ctx.addLine(to: CGPoint(x: railX + 0.5, y: rows[i].y + 3))
            }
            ctx.strokePath()
        }
        for (i, e) in events.enumerated() {
            let r = rows[i]
            if timeW > 0 { AIViewStyle.draw(time(e), in: NSRect(x: 0, y: r.y, width: timeW, height: 18)) }
            let dot = CGRect(x: railX - 3, y: r.y + 5.5, width: 7, height: 7)
            switch e.state {
            case .now:
                ctx.setFillColor(AIViewStyle.blue.withAlphaComponent(0.25).cgColor)
                ctx.fillEllipse(in: dot.insetBy(dx: -3.5, dy: -3.5))
                ctx.setFillColor(AIViewStyle.blue.cgColor)
                ctx.fillEllipse(in: dot)
            case .done:
                ctx.setFillColor(AIViewStyle.green.withAlphaComponent(0.8).cgColor)
                ctx.fillEllipse(in: dot)
            case .normal:
                ctx.setStrokeColor(NSColor(white: 1, alpha: 0.5).cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: dot.insetBy(dx: 0.75, dy: 0.75))
            }
            title(e).draw(with: NSRect(x: textX, y: r.y, width: tw, height: r.titleH),
                          options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
            if let s = e.sub {
                sub(s).draw(with: NSRect(x: textX, y: r.subY, width: tw, height: r.subH),
                            options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
            }
        }
    }
}

/// 键值（稿里 .vkv）：不是第一块时上面一条细线
fileprivate final class AIVKVView: AIVBlockView {
    private let kv: [AICardKV]
    var separated = false
    private var keyW: CGFloat = 0, w: CGFloat = 0
    private var rowY: [(CGFloat, CGFloat)] = []
    /// 值太长截断了的那几项（收着时）；展开后记着是哪几项，好在底下画「收起」
    private var clipped: Set<Int> = []
    private var toggles: [NSRect] = []
    /// 收着时一项的值最高多少（约 4～6 行，看字体）
    private static let clipH: CGFloat = 102
    private static let toggleH: CGFloat = 20
    override var canExpand: Bool { !clipped.isEmpty }
    override var toggleRects: [NSRect] { toggles }

    init(_ kv: [AICardKV]) {
        self.kv = kv
        super.init(frame: .zero)
        setAccessibilityValue(kv.map { "\($0.key)：\($0.value)" }.joined(separator: "；"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var gapAbove: CGFloat { separated ? 10 : 12 }
    private var top: CGFloat { separated ? 10 : 0 }

    private func key(_ s: String, wrap: Bool = false) -> NSAttributedString { AIViewStyle.text(s, AIViewStyle.font(12), AIViewStyle.t3, wrap: wrap, lineHeight: 1.4) }
    /// 名字太长折了行的那几项（高度）
    private var keyHs: [Int: CGFloat] = [:]
    private func value(_ s: String) -> NSAttributedString { AIViewStyle.text(s, AIViewStyle.font(12, .medium), AIViewStyle.t2, wrap: true, lineHeight: 1.4) }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        keyW = min(96, kv.map { AIViewStyle.size(key($0.key)).width }.max() ?? 0)
        var y = top
        rowY = []
        clipped = []
        toggles = []
        keyHs = [:]
        for (i, p) in kv.enumerated() {
            if i > 0 { y += 4 }
            let full = AIViewStyle.size(value(p.value), width: max(20, width - keyW - 12)).height
            // 太长的先截到 clipH，下面多一行「展开全文」；点了整块的都放开，那一行变成「收起」
            let long = full > Self.clipH + 1
            if long { clipped.insert(i) }
            var h = max(16, long && !expanded ? Self.clipH : full)
            // 名字放不下：折行，不省略
            if AIViewStyle.size(key(p.key)).width > keyW {
                let kh = AIViewStyle.size(key(p.key, wrap: true), width: keyW).height
                keyHs[i] = kh
                h = max(h, kh)
            }
            rowY.append((y, h))
            y += h
            if long {
                toggles.append(NSRect(x: keyW + 12, y: y + 2, width: max(20, width - keyW - 12), height: Self.toggleH - 2))
                y += Self.toggleH
            }
        }
        needsDisplay = true
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        if separated { AIViewStyle.hair.setFill(); NSRect(x: 0, y: 0, width: w, height: 1).fill() }
        for (i, p) in kv.enumerated() {
            let (y, h) = rowY[i]
            if let kh = keyHs[i] { AIViewStyle.drawWrapped(key(p.key, wrap: true), in: NSRect(x: 0, y: y, width: keyW, height: kh)) }
            else { AIViewStyle.draw(key(p.key), in: NSRect(x: 0, y: y, width: keyW, height: 16)) }
            value(p.value).draw(with: NSRect(x: keyW + 12, y: y, width: max(20, w - keyW - 12), height: h),
                                options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
        }
        for r in toggles {
            AIViewStyle.draw(Self.toggleLabel(expanded ? "收起" : "展开全文", open: expanded), in: NSRect(x: r.minX, y: r.minY + 1, width: r.width, height: 17))
        }
    }
}

/// 地图：先画示意图（点按经纬度投影在深色底上，< 0.1 秒、不联网）；MapKit 的深色底图拿到了再铺到下面。悬停看点名
fileprivate final class AIVMapView: AIVBlockView {
    private let map: AIViewMap
    private var w: CGFloat = 0
    private let h: CGFloat = 156
    private var base: NSImage?
    /// 底图上的投影（拿到 MapKit 截图后换成它的）
    private var project: ((AIViewMap.Place) -> CGPoint)?
    private var snapshotter: MKMapSnapshotter?
    private var requestedWidth: CGFloat = 0
    private(set) var hovered: Int?
    private var tracking: NSTrackingArea?
    /// 测试用：MapKit 底图到了没有
    var hasBaseMap: Bool { base != nil }

    init(_ m: AIViewMap) {
        map = m
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel("地图：" + m.places.map(\.title).joined(separator: "、"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit { snapshotter?.cancel() }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        if abs(requestedWidth - width) > 1 { requestBaseMap(width) }
        needsDisplay = true
        return h
    }

    private var region: MKCoordinateRegion {
        let lats = map.places.map(\.lat), lons = map.places.map(\.lon)
        let c = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2, longitude: (lons.min()! + lons.max()!) / 2)
        return MKCoordinateRegion(center: c, span: MKCoordinateSpan(latitudeDelta: max(0.01, (lats.max()! - lats.min()!) * 1.6),
                                                                     longitudeDelta: max(0.01, (lons.max()! - lons.min()!) * 1.6)))
    }

    /// 示意图的投影：等距圆柱 + 纬度余弦校正，四周留 22pt
    private func schematic(_ p: AIViewMap.Place) -> CGPoint {
        let lats = map.places.map(\.lat), lons = map.places.map(\.lon)
        let k = cos((lats.min()! + lats.max()!) / 2 * .pi / 180)
        let dx = max(1e-6, (lons.max()! - lons.min()!) * k), dy = max(1e-6, lats.max()! - lats.min()!)
        let pad: CGFloat = 26
        let s = min((w - pad * 2) / CGFloat(dx), (h - pad * 2) / CGFloat(dy))
        let cx = w / 2 + CGFloat((p.lon - (lons.min()! + lons.max()!) / 2) * k) * s
        let cy = h / 2 - CGFloat(p.lat - (lats.min()! + lats.max()!) / 2) * s
        return CGPoint(x: map.places.count == 1 ? w / 2 : cx, y: map.places.count == 1 ? h / 2 : cy)
    }

    private func requestBaseMap(_ width: CGFloat) {
        requestedWidth = width
        snapshotter?.cancel()
        let o = MKMapSnapshotter.Options()
        o.region = region
        o.size = CGSize(width: width, height: h)
        o.appearance = NSAppearance(named: .darkAqua)
        o.pointOfInterestFilter = .excludingAll
        let s = MKMapSnapshotter(options: o)
        snapshotter = s
        s.start { [weak self] snap, _ in
            DispatchQueue.main.async {
                guard let self, let snap, self.snapshotter === s else { return }
                self.base = snap.image
                let ih = snap.image.size.height
                self.project = { p in let q = snap.point(for: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon)); return CGPoint(x: q.x, y: ih - q.y) }
                self.needsDisplay = true
            }
        }
    }

    private func point(_ p: AIViewMap.Place) -> CGPoint { (base != nil ? project : nil)?(p) ?? schematic(p) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let hit = map.places.indices.min { hypot(point(map.places[$0]).x - p.x, point(map.places[$0]).y - p.y) < hypot(point(map.places[$1]).x - p.x, point(map.places[$1]).y - p.y) }
        let near = hit.flatMap { hypot(point(map.places[$0]).x - p.x, point(map.places[$0]).y - p.y) < 14 ? $0 : nil }
        if near != hovered { hovered = near; needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { if hovered != nil { hovered = nil; needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = NSRect(x: 0, y: 0, width: w, height: h)
        let clip = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        AIViewStyle.rgb(0x1b1d22).setFill()
        r.fill()
        if let base {
            base.draw(in: r, from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
        } else {
            // 示意图的底：细网格
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.04).cgColor)
            ctx.setLineWidth(1)
            var x: CGFloat = 14
            while x < w { ctx.move(to: CGPoint(x: x + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: x + 0.5, y: h)); x += 28 }
            var y: CGFloat = 14
            while y < h { ctx.move(to: CGPoint(x: 0, y: y + 0.5)); ctx.addLine(to: CGPoint(x: w, y: y + 0.5)); y += 28 }
            ctx.strokePath()
        }
        // 点和名字
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = .zero
        for (i, p) in map.places.enumerated() {
            let c = point(p)
            let dot = CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11)
            ctx.setFillColor(AIViewStyle.green.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(AIViewStyle.rgb(0x1b1d22).cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: dot)
            guard !p.title.isEmpty, hovered != i else { continue }
            let s = NSMutableAttributedString(attributedString: AIViewStyle.text(p.title, AIViewStyle.font(10.5, .semibold), AIViewStyle.t1))
            s.addAttribute(.shadow, value: shadow, range: NSRange(location: 0, length: s.length))
            let sz = AIViewStyle.size(s)
            let left = c.x + 9 + sz.width > w - 4
            s.draw(at: NSPoint(x: left ? c.x - 9 - sz.width : c.x + 9, y: c.y - sz.height / 2))
        }
        if let i = hovered {
            let p = map.places[i], c = point(p)
            let t = NSMutableAttributedString(attributedString: AIViewStyle.text(p.title, AIViewStyle.font(11, .medium), AIViewStyle.t1))
            if let s = p.sub { t.append(AIViewStyle.text("\n" + s, AIViewStyle.font(10.5), AIViewStyle.t3)) }
            let sz = AIViewStyle.size(t)
            let box = NSRect(x: min(max(4, c.x - sz.width / 2 - 9), w - sz.width - 22), y: max(4, c.y - sz.height - 20), width: sz.width + 18, height: sz.height + 10)
            AIViewStyle.rgb(0x121216, 0.94).setFill()
            NSBezierPath(roundedRect: box, xRadius: 9, yRadius: 9).fill()
            t.draw(with: box.insetBy(dx: 9, dy: 5), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.08).setStroke()
        let rim = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 11.5, yRadius: 11.5)
        rim.lineWidth = 1
        rim.stroke()
    }
}

/// 整块画不出来时的 alt（稿里 .cvalt）
fileprivate final class AIVAltView: AIVBlockView {
    private let text: NSAttributedString
    private var w: CGFloat = 0, th: CGFloat = 0

    init(_ s: String) {
        text = AIViewStyle.text(s, AIViewStyle.font(12.5), AIViewStyle.t2, wrap: true, lineHeight: 1.6)
        super.init(frame: .zero)
        setAccessibilityValue(s)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        th = AIViewStyle.size(text, width: width - 24).height
        needsDisplay = true
        return th + 20
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.28).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        text.draw(with: NSRect(x: 12, y: 10, width: w - 24, height: th), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
}

/// 容器底下那一行：超过 480pt 没画出来的积木「还有 N 块」，点一下全显示 / 收起
fileprivate final class AIVMoreView: AIVBlockView {
    var count = 0 { didSet { if count != oldValue { needsDisplay = true } } }
    override var canExpand: Bool { true }
    override var toggleRects: [NSRect] { [bounds] }
    override var gapAbove: CGFloat { 8 }
    override func measure(_ w: CGFloat) -> CGFloat { needsDisplay = true; return 21 }
    override func draw(_ dirtyRect: NSRect) {
        AIViewStyle.draw(Self.toggleLabel(expanded ? "收起" : "下面还有 \(count) 块", open: expanded), in: NSRect(x: 6, y: 2, width: bounds.width - 12, height: 17))
    }
}

// MARK: - 积木容器

/// 一张视图卡的积木部分（不含标题那行和按钮：那些在卡片外壳里画）
final class AIViewBlocksView: NSView {
    /// 卡片里积木收着时最高 480pt（画布还是 320，见 AICanvasSpec）：第一块总是画全；后面放不下的整块先不画，
    /// 底下一行「下面还有 N 块」，点了全显示（卡片栏自己能滚）
    static let maxHeight: CGFloat = 480

    var width: CGFloat { didSet { if width != oldValue { relayout() } } }
    /// 放不下没画的积木块数
    private(set) var droppedBlocks = 0
    /// true = 一块积木都画不出来，显示的是 alt
    private(set) var showsAlt = false

    private var views: [AIVBlockView] = []
    private let more = AIVMoreView()
    private var height: CGFloat = 0
    /// 高度自己变了（表格展开 / 收起）
    var onHeightChange: (() -> Void)?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// 点击、长按落到卡片上（悬停靠各块自己的跟踪区域，不用命中）；只有表格底下「还有 N 行」那行自己接
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        let p = convert(point, from: sv)
        for v in views + [more] { if let hit = v.toggleHit(p) { return hit } }
        return nil
    }

    /// 有哪块自己展开着（表格「还有 N 行」、长文字「展开全文」）
    private var blockExpanded: Bool { views.contains { $0.expanded } }

    /// 「下面还有 N 块」展开 / 收起（测试用）；返回有没有这一行
    @discardableResult
    func setMoreExpanded(_ on: Bool) -> Bool {
        guard !more.isHidden else { return false }
        more.setExpanded(on)
        return true
    }

    /// 第一张能展开的表格展开 / 收起（测试用）；返回有没有这样的表格
    @discardableResult
    func setTableExpanded(_ on: Bool) -> Bool { setExpanded(on, where: { $0 is AIVTableView }) }
    /// 第一块有截断文字的键值展开 / 收起（测试用）
    @discardableResult
    func setKVExpanded(_ on: Bool) -> Bool { setExpanded(on, where: { $0 is AIVKVView }) }

    private func setExpanded(_ on: Bool, where match: (AIVBlockView) -> Bool) -> Bool {
        guard let v = views.first(where: { match($0) && ($0.canExpand || $0.expanded) }) else { return false }
        v.setExpanded(on)
        return true
    }

    convenience init(spec: AIViewSpec, width: CGFloat) {
        self.init(blocks: spec.blocks, alt: spec.alt, width: width)
    }

    init(blocks: [AIViewBlock], alt: String? = nil, width: CGFloat) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        appearance = NSAppearance(named: .darkAqua)
        setAccessibilityElement(false)
        update(blocks: blocks, alt: alt)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(blocks: [AIViewBlock], alt: String? = nil) {
        views.forEach { $0.removeFromSuperview() }
        views = blocks.map { b -> AIVBlockView in
            switch b {
            case .stats(let s): return AIVStatsView(s)
            case .line(let l): return AIVLineView(l)
            case .bar(let b): return AIVBarsView(b)
            case .table(let t): return AIVTableView(t)
            case .timeline(let e): return AIVTimelineView(e)
            case .kv(let kv): return AIVKVView(kv)
            case .map(let m): return AIVMapView(m)
            case .flow(let f): return AIVFlowView(f)
            }
        }
        for (i, v) in views.enumerated() { (v as? AIVKVView)?.separated = i > 0 }
        showsAlt = views.isEmpty
        if views.isEmpty { views = [AIVAltView(alt?.isEmpty == false ? alt! : "这张图没画出来")] }
        views.forEach(addSubview)
        if more.superview == nil { addSubview(more) }
        for v in views + [more] {
            v.onToggle = { [weak self] in
                guard let self else { return }
                self.relayout()
                self.onHeightChange?()
            }
        }
        relayout()
    }

    /// 宽度 w 时的高度（不改现在的排版）
    func height(forWidth w: CGFloat) -> CGFloat {
        if abs(w - width) < 0.5 { return height }
        let saved = width
        let h = layoutBlocks(w)
        _ = layoutBlocks(saved)
        return h
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: height) }

    private func relayout() {
        height = layoutBlocks(width)
        setFrameSize(NSSize(width: width, height: height))
        invalidateIntrinsicContentSize()
    }

    @discardableResult
    private func layoutBlocks(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        droppedBlocks = 0
        // 收着的话会有几块画不出来（「下面还有」展开着时也算：没有的话就不留「收起」那一行）
        var yCapped: CGFloat = 0, wouldDrop = 0
        // 有哪块展开着：不按 480pt 截（卡片栏自己能滚）
        let cap = more.expanded || blockExpanded ? CGFloat.greatestFiniteMagnitude : Self.maxHeight
        for (i, v) in views.enumerated() {
            let h = v.measure(w)
            let topCapped = i == 0 ? 0 : yCapped + v.gapAbove
            if i > 0 && topCapped + h > Self.maxHeight { wouldDrop += 1 } else { yCapped = topCapped + h }
            let top = i == 0 ? 0 : y + v.gapAbove
            if i > 0 && top + h > cap {
                v.isHidden = true
                droppedBlocks += 1
                continue
            }
            v.isHidden = false
            v.frame = NSRect(x: 0, y: top, width: w, height: h)
            y = top + h
        }
        // 第一块再高也画全（不从中间切掉）；后面没画的在底下说一声、能点开。
        // 有块自己展开着时全都画了，也不要这一行：按展开后的高度算会多出「下面还有 N 块」，点了什么都不变
        more.count = wouldDrop
        more.isHidden = wouldDrop == 0 || blockExpanded
        if !more.isHidden {   // 藏着的时候不占高度：原来按 wouldDrop 判断，块自己展开着时这一行藏了、高度还加着，卡片底下多出一截空白
            let h = more.measure(w)
            more.frame = NSRect(x: 0, y: y + more.gapAbove, width: w, height: h)
            y += more.gapAbove + h
        }
        return ceil(y)
    }

    // MARK: 测试用

    /// 第一张折线在横向比例 f（0…1，按绘图区）处悬停；nil = 移开。返回提示文字
    @discardableResult
    func hoverLine(atFraction f: CGFloat?) -> String? {
        guard let l = views.compactMap({ $0 as? AIVLineView }).first else { return nil }
        l.hover(at: f.map { 4 + $0 * (l.bounds.width - 4 - 52) })
        return l.hoverText
    }

    /// 各块的名字（显示着的）
    var shownBlockNames: [String] {
        views.filter { !$0.isHidden }.map { v in
            switch v {
            case is AIVStatsView: return "stats"
            case is AIVLineView: return "line"
            case is AIVBarsView: return "bar"
            case is AIVTableView: return "table"
            case is AIVTimelineView: return "timeline"
            case is AIVKVView: return "kv"
            case is AIVMapView: return "map"
            case is AIVFlowView: return "flow"
            default: return "alt"
            }
        }
    }

    /// 地图底图（MapKit）到了没有
    var mapHasBaseMap: Bool { views.contains { ($0 as? AIVMapView)?.hasBaseMap == true } }
}
