// AIViewFlowView.swift — 关系图积木的原生视图（排版在 AIViewFlow.swift，数据和解析在 AIViewSpec.swift）
//
// 和别的积木一家：深色黑块上（浅色模式也是黑块），节点是圆角框（同指标卡的底色），字号、行高、色调跟 AIViewStyle；
// 连线是细的灰白圆角折线 + 小三角箭头，虚线照折线图的点划；标注垫一块卡片底色的小牌子；分组是更淡的大圆角框 + 灰字标题。
// 图比较高时卡片里先露 300pt（底下渐隐），底下一行「展开全图」点开看全（同表格「还有 N 行」那套 canExpand / setExpanded）；
// 超过 12 个节点没画的，底下写「还有 N 个没画」。排不出来（宽度小得离谱）时退成一行行「A → B」的字。
//
// 对外 API
// - AIVFlowView(flow)：AIViewBlocksView 按 AIViewBlock.flow 建它
// - AIFlowMetrics.appKit：界面量字用的（和画的时候同一套字体）
// - AIViewBlocksView.setFlowExpanded(_:) / flowLayouts：测试用
import Cocoa

extension AIFlowMetrics {
    /// 界面用：NSAttributedString 量字（字体、行高和画的时候一样）
    static let appKit = AIFlowMetrics { s, kind, w in AIViewStyle.size(AIVFlowView.text(s, kind), width: min(w, 1e5)) }
}

final class AIVFlowView: AIVBlockView {
    let flow: AIViewFlow
    private(set) var layout: AIFlowLayout?
    private var layoutWidth: CGFloat = -1
    private var w: CGFloat = 0
    /// 收着时露多高（再高的点开看全）；比这高不了多少的就直接画全，不为几点高度多一行「展开全图」
    static let collapsedHeight: CGFloat = 300
    /// 不到 380pt 的照样画全：藏起几十点、多一行「展开全图」不划算
    private static let slack: CGFloat = 80
    private static let footerH: CGFloat = 24
    private var fullH: CGFloat = 0
    private var footerRect: NSRect?
    /// 排不出来时的字
    private var fallback: NSAttributedString?

    init(_ f: AIViewFlow) {
        flow = f
        super.init(frame: .zero)
        setAccessibilityRole(.image)
        setAccessibilityLabel("关系图")
        setAccessibilityValue(Self.summary(f))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    // MARK: 字

    static func text(_ s: String, _ kind: AIFlowText, color: NSColor? = nil) -> NSAttributedString {
        switch kind {
        case .title: return AIViewStyle.text(s, AIViewStyle.font(12, .medium), color ?? AIViewStyle.t1, wrap: true, lineHeight: 1.3, align: .center)
        case .sub: return AIViewStyle.text(s, AIViewStyle.font(10.5), color ?? AIViewStyle.t3, wrap: true, lineHeight: 1.3, align: .center)
        case .label: return AIViewStyle.text(s, AIViewStyle.font(10.5), color ?? AIViewStyle.t2, wrap: true, lineHeight: 1.2, align: .center)
        case .group: return AIViewStyle.text(s, AIViewStyle.font(10.5, .semibold), color ?? AIViewStyle.t3, kern: 0.2)
        }
    }

    /// 读屏、复制用：「按住说话 → 判断意图；判断意图 → 交给 AI（不是指令）」
    static func summary(_ f: AIViewFlow) -> String {
        var parts = f.edges.map { e in
            "\(f.nodes[e.from].title) → \(f.nodes[e.to].title)" + (e.label.map { "（\($0)）" } ?? "")
        }
        let linked = Set(f.edges.flatMap { [$0.from, $0.to] })
        parts += f.nodes.indices.filter { !linked.contains($0) }.map { f.nodes[$0].title }
        if f.more > 0 { parts.append("还有 \(f.more) 个没画") }
        return parts.joined(separator: "；")
    }

    // MARK: 展开 / 收起

    private var tooTall: Bool { fullH > Self.collapsedHeight + Self.slack }
    override var canExpand: Bool { tooTall }
    override var toggleRects: [NSRect] { canExpand || expanded ? [footerRect].compactMap { $0 } : [] }
    private var hasFooter: Bool { tooTall || flow.more > 0 }
    private var shownH: CGFloat { tooTall && !expanded ? Self.collapsedHeight : fullH }

    override func measure(_ width: CGFloat) -> CGFloat {
        w = width
        if abs(layoutWidth - width) > 0.5 {
            layoutWidth = width
            layout = AIFlowLayout.make(flow, width: width, metrics: .appKit)
        }
        if let l = layout {
            fallback = nil
            fullH = l.size.height
        } else {
            let lines = flow.edges.map { "\(flow.nodes[$0.from].title) → \(flow.nodes[$0.to].title)" + ($0.label.map { "（\($0)）" } ?? "") }
            let t = (lines.isEmpty ? flow.nodes.map(\.title) : lines).joined(separator: "\n")
            fallback = AIViewStyle.text(t, AIViewStyle.font(12.5), AIViewStyle.t2, wrap: true, lineHeight: 1.6)
            fullH = AIViewStyle.size(fallback!, width: width).height
        }
        footerRect = hasFooter ? NSRect(x: 0, y: shownH + 3, width: width, height: 21) : nil
        needsDisplay = true
        return ceil(shownH + (hasFooter ? Self.footerH : 0))
    }

    // MARK: 画

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let collapsed = tooTall && !expanded
        if let fb = fallback {
            AIViewStyle.drawWrapped(fb, in: NSRect(x: 0, y: 0, width: w, height: shownH))
        } else if let l = layout {
            ctx.saveGState()
            if collapsed {
                ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: shownH))
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            drawDiagram(l, ctx)
            if collapsed {
                // 底下 32pt 渐隐（擦掉内容，不铺颜色：卡片底下是毛玻璃）
                ctx.setBlendMode(.destinationOut)
                if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [NSColor(white: 0, alpha: 0).cgColor, NSColor(white: 0, alpha: 1).cgColor] as CFArray, locations: [0, 1]) {
                    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: shownH - 32), end: CGPoint(x: 0, y: shownH), options: [.drawsAfterEndLocation])
                }
                ctx.endTransparencyLayer()
            }
            ctx.restoreGState()
        }
        if hasFooter, let f = footerRect {
            let more = flow.more > 0 ? "还有 \(flow.more) 个没画" : ""
            if canExpand || expanded {
                let s = NSMutableAttributedString(attributedString: Self.toggleLabel(expanded ? "收起" : "展开全图", open: expanded))
                if !more.isEmpty { s.append(AIViewStyle.text("   " + more, AIViewStyle.font(11.5), AIViewStyle.t3)) }
                AIViewStyle.draw(s, in: NSRect(x: 6, y: f.minY + 2, width: w - 12, height: 17))
            } else {
                AIViewStyle.draw(AIViewStyle.text(more, AIViewStyle.font(11.5), AIViewStyle.t3), in: NSRect(x: 6, y: f.minY + 2, width: w - 12, height: 17))
            }
        }
    }

    private static let lineColor = NSColor(white: 1, alpha: 0.34)
    private static let arrowColor = NSColor(white: 1, alpha: 0.55)

    private func drawDiagram(_ l: AIFlowLayout, _ ctx: CGContext) {
        let m = AIFlowMetrics.appKit
        // 分组框：最底下、最淡
        for g in l.groups {
            let p = NSBezierPath(roundedRect: g.frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
            NSColor(white: 1, alpha: 0.028).setFill()
            p.fill()
            NSColor(white: 1, alpha: 0.11).setStroke()
            p.lineWidth = 1
            p.stroke()
        }
        // 连线：实线、虚线各一条路径一次描完（共用的总线不会叠出更亮的一截）；箭头一起填
        let solid = CGMutablePath(), dashed = CGMutablePath(), heads = CGMutablePath()
        let sharp = Self.throughJunctions(l.edges.map(\.points))
        for (i, e) in l.edges.enumerated() {
            let (path, head) = Self.edgePath(e.points, arrow: m.arrow, sharp: sharp[i])
            (e.dashed ? dashed : solid).addPath(path)
            heads.addPath(head)
        }
        ctx.saveGState()
        ctx.setLineWidth(1.25)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(Self.lineColor.cgColor)
        ctx.addPath(solid)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        ctx.setLineCap(.butt)
        ctx.addPath(dashed)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.setFillColor(Self.arrowColor.cgColor)
        ctx.addPath(heads)
        ctx.fillPath()
        // 分组标题（压着线的垫一块底色）
        for g in l.groups {
            if g.titleOverLine { Self.pill(g.titleFrame.insetBy(dx: -3, dy: -1)) }
            AIViewStyle.draw(Self.text(g.title, .group), in: g.titleFrame)
        }
        // 节点
        for (i, f) in l.nodes.enumerated() where i < flow.nodes.count {
            let node = flow.nodes[i]
            let (fill, stroke, titleColor) = Self.colors(node.tone)
            let p = NSBezierPath(roundedRect: f.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
            fill.setFill()
            p.fill()
            stroke.setStroke()
            p.lineWidth = 1
            p.stroke()
            let inner = f.width - m.nodePadX * 2
            let th = AIFlowLayout.textHeights(node, innerW: inner, metrics: m)
            let block = th.title + (th.sub > 0 ? m.subGap + th.sub : 0)
            let top = AIViewStyle.px(f.minY + (f.height - block) / 2)
            AIViewStyle.drawWrapped(Self.text(node.title, .title, color: titleColor), in: NSRect(x: f.minX + m.nodePadX, y: top, width: inner, height: th.title))
            if th.sub > 0, let s = node.sub {
                AIViewStyle.drawWrapped(Self.text(s, .sub), in: NSRect(x: f.minX + m.nodePadX, y: top + th.title + m.subGap, width: inner, height: th.sub))
            }
        }
        // 标注：小牌子
        for e in l.edges {
            guard let r = e.label, let t = flow.edges[e.index].label else { continue }
            Self.pill(r)
            AIViewStyle.drawWrapped(Self.text(t, .label), in: r.insetBy(dx: m.labelPadX, dy: m.labelPadY))
        }
    }

    private static func pill(_ r: CGRect) {
        AIViewStyle.card.withAlphaComponent(0.94).setFill()
        NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
    }

    private static func colors(_ t: AIViewStat.Tone) -> (NSColor, NSColor, NSColor) {
        switch t {
        case .normal: return (NSColor(white: 1, alpha: 0.06), NSColor(white: 1, alpha: 0.14), AIViewStyle.t1)
        case .warn: return (AIViewStyle.amber.withAlphaComponent(0.13), AIViewStyle.amber.withAlphaComponent(0.55), AIViewStyle.amberText)
        case .good: return (AIViewStyle.green.withAlphaComponent(0.11), AIViewStyle.green.withAlphaComponent(0.5), AIViewStyle.green)
        case .bad: return (AIViewStyle.redBar.withAlphaComponent(0.12), AIViewStyle.red.withAlphaComponent(0.55), AIViewStyle.red)
        }
    }

    /// 每条线的哪些拐角是「别的线从这儿直穿过去」的岔口：那里拐角画成直角（像梯子的横档），
    /// 画成圆角会像是这条线自己弯走了（两条线交叉换位时看起来像打了个结）。两条线都在这儿拐的（总线分叉）照样圆角
    static func throughJunctions(_ paths: [[CGPoint]]) -> [Set<Int>] {
        func inside(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Bool {
            if abs(a.x - b.x) < 0.5 && abs(p.x - a.x) < 0.5 { return p.y > min(a.y, b.y) + 0.5 && p.y < max(a.y, b.y) - 0.5 }
            if abs(a.y - b.y) < 0.5 && abs(p.y - a.y) < 0.5 { return p.x > min(a.x, b.x) + 0.5 && p.x < max(a.x, b.x) - 0.5 }
            return false
        }
        return paths.enumerated().map { i, ps in
            guard ps.count > 2 else { return [] }
            var out = Set<Int>()
            for j in 1..<(ps.count - 1) {
                let p = ps[j]
                if paths.enumerated().contains(where: { k, q in k != i && q.count > 1 && (1..<q.count).contains { inside(p, q[$0 - 1], q[$0]) } }) { out.insert(j) }
            }
            return out
        }
    }

    /// 圆角折线（圆角 5pt，段短时变小；sharp 里的拐角是直角），最后一段让出箭头的长度；箭头是尖朝终点的小三角
    static func edgePath(_ pts: [CGPoint], arrow: CGFloat, sharp: Set<Int> = []) -> (CGPath, CGPath) {
        let path = CGMutablePath(), head = CGMutablePath()
        guard pts.count >= 2 else { return (path, head) }
        var p = pts
        let a = p[p.count - 2], b = p[p.count - 1]
        let len = max(0.001, hypot(b.x - a.x, b.y - a.y))
        let d = CGPoint(x: (b.x - a.x) / len, y: (b.y - a.y) / len)
        let back = min(arrow, len * 0.7)
        p[p.count - 1] = CGPoint(x: b.x - d.x * back, y: b.y - d.y * back)
        path.move(to: p[0])
        for i in 1..<(p.count - 1) {
            if sharp.contains(i) { path.addLine(to: p[i]); continue }
            let l1 = hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y), l2 = hypot(p[i + 1].x - p[i].x, p[i + 1].y - p[i].y)
            path.addArc(tangent1End: p[i], tangent2End: p[i + 1], radius: max(0.5, min(5, l1 / 2, l2 / 2)))
        }
        path.addLine(to: p[p.count - 1])
        let base = CGPoint(x: b.x - d.x * arrow, y: b.y - d.y * arrow), n = CGPoint(x: -d.y * 3.2, y: d.x * 3.2)
        head.move(to: b)
        head.addLine(to: CGPoint(x: base.x + n.x, y: base.y + n.y))
        head.addLine(to: CGPoint(x: base.x - n.x, y: base.y - n.y))
        head.closeSubpath()
        return (path, head)
    }
}

// MARK: - 测试用

extension AIViewBlocksView {
    /// 第一张能展开的关系图展开 / 收起；返回有没有这样的图
    @discardableResult
    func setFlowExpanded(_ on: Bool) -> Bool {
        guard let v = subviews.compactMap({ $0 as? AIVFlowView }).first(where: { !$0.isHidden && ($0.canExpand || $0.expanded) }) else { return false }
        v.setExpanded(on)
        return true
    }

    /// 关系图的排版（显示着的）
    var flowLayouts: [AIFlowLayout] { subviews.compactMap { ($0 as? AIVFlowView).flatMap { $0.isHidden ? nil : $0.layout } } }
}
