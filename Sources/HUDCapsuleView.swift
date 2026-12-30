// HUDCapsuleView.swift — 胶囊的界面：外形、点阵声纹、那一行字、AI 的彩虹描边和柔光
import Cocoa
import SwiftUI
import QuartzCore

/// AI 的光：和彩虹光环同一套颜色（Glow.swift），略提亮成粉彩
fileprivate enum HUDLight {
    static let palette = GlowAnimator.palette.map { SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z)) }
    static let white = SIMD3<Double>(0.957, 0.965, 1.0)
    static let green = SIMD3<Double>(48, 209, 88) / 255
    static let red = SIMD3<Double>(255, 69, 58) / 255

    /// 色带上的颜色（p 每 +1 绕一圈），相邻颜色平滑过渡
    static func rgb(_ p: Double) -> SIMD3<Double> {
        let n = palette.count
        let x = (p - floor(p)) * Double(n)
        let i = Int(x) % n, f = x - floor(x), s = f * f * (3 - 2 * f)
        return (palette[i] + (palette[(i + 1) % n] - palette[i]) * s) * 0.9 + 0.1
    }

    static func color(_ c: SIMD3<Double>, _ opacity: Double = 1) -> Color {
        Color(red: c.x, green: c.y, blue: c.z, opacity: opacity)
    }

    /// 绕胶囊一圈的彩虹（angle：起点从正上方顺时针转过的角度）
    static func conic(_ angle: Double) -> AngularGradient {
        AngularGradient(gradient: Gradient(colors: (palette + [palette[0]]).map { color($0) }),
                        center: .center, angle: .degrees(angle - 90))
    }
}

/// 胶囊外形：两头是曲率连续的圆头——直边先接一段回旋曲线（曲率从 0 线性增大），再接圆弧顶。
/// 普通胶囊在直边与半圆的接缝处曲率突变，看着有一道「折」；这样过渡更顺，两头仍是圆的
fileprivate struct HUDCapsule: InsettableShape {
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> HUDCapsule {
        var s = self
        s.inset += amount
        return s
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let h = r.height / 2
        let q = Self.profile
        let ext = q.extent * h
        guard h > 0, r.width >= 2 * ext else { return Capsule().path(in: r) }
        let ds = q.step * h
        // 顺时针四段：右上、右下（倒着走）、左下、左上（倒着走）；每个节点带走向，节点之间用三次曲线连
        let quarters: [[(p: CGPoint, d: CGVector)]] = [
            q.nodes.map { (CGPoint(x: r.maxX - ext + $0.x * h, y: r.minY + $0.y * h), CGVector(dx: cos($0.a), dy: sin($0.a))) },
            q.nodes.reversed().map { (CGPoint(x: r.maxX - ext + $0.x * h, y: r.maxY - $0.y * h), CGVector(dx: -cos($0.a), dy: sin($0.a))) },
            q.nodes.map { (CGPoint(x: r.minX + ext - $0.x * h, y: r.maxY - $0.y * h), CGVector(dx: -cos($0.a), dy: -sin($0.a))) },
            q.nodes.reversed().map { (CGPoint(x: r.minX + ext - $0.x * h, y: r.minY + $0.y * h), CGVector(dx: cos($0.a), dy: -sin($0.a))) },
        ]
        var path = Path()
        path.move(to: quarters[0][0].p)
        for nodes in quarters {
            if let first = nodes.first, let cur = path.currentPoint, hypot(first.p.x - cur.x, first.p.y - cur.y) > 0.01 {
                path.addLine(to: first.p)    // 下边的直线
            }
            for (a, b) in zip(nodes, nodes.dropFirst()) {
                path.addCurve(to: b.p,
                              control1: CGPoint(x: a.p.x + a.d.dx * ds / 3, y: a.p.y + a.d.dy * ds / 3),
                              control2: CGPoint(x: b.p.x - b.d.dx * ds / 3, y: b.p.y - b.d.dy * ds / 3))
            }
        }
        path.closeSubpath()                  // 上边的直线
        return path
    }

    /// 半高为 1 时的右上四分之一：从上边直线的末端顺时针到最右端（半高处）
    private struct Profile {
        var nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)]
        var extent: CGFloat     // 圆头横向占多宽
        var step: CGFloat       // 相邻节点间的弧长
    }

    private static let profile: Profile = {
        // 整个圆头（上边 → 下边，转 180°）弧长 S：两头的回旋曲线一共占一半，中间是圆弧。
        // 二分 S，让走完一半时正好下降到半高
        let n = 1024, every = 64
        func trace(_ s: Double, keep: Bool) -> (y: Double, nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)]) {
            let ramp = 0.25 * s, k = Double.pi / (s - ramp), ds = s / Double(n)
            func angle(_ u: Double) -> Double { u <= ramp ? k * u * u / (2 * ramp) : k * ramp / 2 + k * (u - ramp) }
            var x = 0.0, y = 0.0
            var nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)] = keep ? [(0, 0, 0)] : []
            for i in 0..<(n / 2) {
                let a = angle((Double(i) + 0.5) * ds)
                x += cos(a) * ds
                y += sin(a) * ds
                if keep, (i + 1) % every == 0 { nodes.append((CGFloat(x), CGFloat(y), CGFloat(angle(Double(i + 1) * ds)))) }
            }
            return (y, nodes)
        }
        var lo = 2.0, hi = 8.0
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if trace(mid, keep: false).y < 1 { lo = mid } else { hi = mid }
        }
        let s = (lo + hi) / 2
        let nodes = trace(s, keep: true).nodes
        return Profile(nodes: nodes, extent: nodes.last?.x ?? 1, step: CGFloat(s / Double(n) * Double(every)))
    }()
}

/// 透明画布：只负责把胶囊放到锚点处，并做入场 / 退场动画
struct HUDCanvasView: View {
    @ObservedObject var model: HUDCardModel
    let level: HUDLevelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = HUDMetrics.canvasInset
        let size = model.canvasSize
        let w = max(model.cardWidth, 1)
        let h = HUDMetrics.height
        let x = min(max(model.anchorX - w / 2, inset), max(inset, size.width - inset - w))
        // 入场缩放锚点 = 触点相对胶囊的位置（可以在胶囊外），胶囊像是从手指处「长」出来
        let cardTop = model.anchorTop ? inset : size.height - inset - h
        let anchor = UnitPoint(x: min(max((model.anchorX - x) / w, -0.5), 1.5),
                               y: min(max((model.touchY - cardTop) / h, -1.5), 2.5))
        let visible = model.shown && !model.leaving
        let scale: CGFloat = model.leaving ? 0.96 : (model.shown ? 1 : (reduceMotion ? 0.98 : 0.5))

        ZStack(alignment: model.anchorTop ? .topLeading : .bottomLeading) {
            Color.clear
            HUDCardView(model: model, level: level)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: model.popToken) { content, s in
                    content.scaleEffect(s)
                } keyframes: { _ in
                    SpringKeyframe(1.045, duration: 0.13, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
                }
                .keyframeAnimator(initialValue: CGFloat(0), trigger: model.shakeToken) { content, dx in
                    content.offset(x: dx)
                } keyframes: { _ in
                    LinearKeyframe(-7, duration: 0.05)
                    LinearKeyframe(6, duration: 0.08)
                    LinearKeyframe(-4, duration: 0.08)
                    LinearKeyframe(2, duration: 0.07)
                    LinearKeyframe(0, duration: 0.07)
                }
                .scaleEffect(scale, anchor: model.leaving ? .center : anchor)
                .opacity(visible ? 1 : 0)
                .offset(x: x, y: model.anchorTop ? inset : -inset)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// 胶囊本体：左边点阵、右边一行字；深浅色下都是黑底白字
struct HUDCardView: View {
    @ObservedObject var model: HUDCardModel
    let level: HUDLevelModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let m = HUDMetrics.self
        let shape = HUDCapsule()
        HStack(spacing: m.matrixSpacing) {
            HUDVoiceprint(phase: model.phase, ai: model.ai, level: level, active: model.active)
            line.frame(width: model.textWidth, alignment: .leading)
            if let a = model.accessory { HUDAccessoryIcon(kind: a).transition(.opacity) }
        }
        .padding(.leading, m.leadingPad)
        .padding(.trailing, model.accessory == nil ? m.trailingPad : m.accessoryTrailingPad)
        .frame(width: max(model.cardWidth, 1), height: m.height, alignment: .leading)
        .background(shape.fill(m.fill))      // 不透明：半透明的话底下的投影 / 柔光会透上来，显得脏
        .overlay {
            if model.ai {
                HUDRim(phase: model.phase, level: level, active: model.active)
            } else {
                shape.strokeBorder(border, lineWidth: 1)
            }
        }
        .clipShape(shape)                    // 外框动画时，超出部分被裁掉（文字像被「展开」）
        .background(                         // 柔和投影（画在裁剪之外）
            shape.fill(Color.black.opacity(scheme == .dark ? 0.45 : 0.25))
                .padding(.horizontal, 8)
                .blur(radius: 14)
                .offset(y: 10)
        )
        .background {                        // AI：最底下一圈彩虹柔光
            if model.ai { HUDHalo(phase: model.phase, level: level, active: model.active) }
        }
        .environment(\.colorScheme, .dark)
    }

    private var border: Color {
        switch model.phase {
        case .success: return HUDLight.color(HUDLight.green, 0.5)
        case .failure: return HUDLight.color(HUDLight.red, 0.5)
        default: return Color.white.opacity(0.1)
        }
    }

    private var line: some View {
        let m = HUDMetrics.self
        let prompt = model.isPrompt
        let weight: Font.Weight = prompt ? .medium : .semibold
        // 说的话太长时保留最新的部分；提示和结果从头显示
        let truncation: Text.TruncationMode = prompt || model.isResult ? .tail : .head
        return HStack(spacing: m.iconSpacing) {
            if model.showsIcon, let icon = model.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: m.iconSize, height: m.iconSize)
                    .transition(.opacity)
            }
            if model.ai && model.phase == .processing {
                HUDShimmerText(text: model.line, font: .system(size: m.fontSize, weight: weight),
                               truncation: truncation, level: level, active: model.active)
            } else {
                Text(model.line)
                    .font(.system(size: m.fontSize, weight: weight))
                    .foregroundStyle(prompt ? m.promptColor : m.textColor)
                    .lineLimit(1)
                    .truncationMode(truncation)
                    .contentTransition(model.isResult ? .opacity : .identity)
            }
        }
    }
}

/// 胶囊右端的小圆钮：AI 说话时是键盘（点胶囊改用打字）。这里只画图标，点击由盖在胶囊上的那层接住
fileprivate struct HUDAccessoryIcon: View {
    let kind: HUDCardModel.Accessory

    var body: some View {
        let m = HUDMetrics.self
        Image(systemName: "keyboard")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.78))
            .frame(width: m.accessorySize, height: m.accessorySize)
            .background(Circle().fill(Color.white.opacity(0.1)))
    }
}

/// 11×5 声纹点阵：说话时每列是过去某一刻的音量，从右往左滚（安静时中间一行轻轻起伏）；
/// 处理中一束光来回扫（AI：游动的极光带）；有结果时拼出 ✓ / ✕。AI 的点用彩虹光环的颜色流动
struct HUDVoiceprint: View {
    let phase: HUDCardModel.Phase
    let ai: Bool
    let level: HUDLevelModel
    let active: Bool

    static let cols = 11
    static let rows = 5
    static let cell: CGFloat = 4.4
    static let size = CGSize(width: CGFloat(cols) * cell, height: CGFloat(rows) * cell)
    private static let pad: CGFloat = 6      // 给光晕留的边，不被裁掉

    private static func grid(_ rows: [String]) -> [[Bool]] { rows.map { $0.map { $0 == "#" } } }
    private static let check = grid(["......#", ".....#.", "#...#..", ".#.#...", "..#...."])
    private static let cross = grid(["#...#", ".#.#.", "..#..", ".#.#.", "#...#"])
    private static func hash(_ n: Double) -> Double {
        let x = sin(n * 127.1 + 311.7) * 43758.5453
        return x - floor(x)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let now = level.now()
            let slow = Double(level.sample().slow)
            Canvas { g, _ in draw(g, now: now, slow: slow) }
                .frame(width: Self.size.width + 2 * Self.pad, height: Self.size.height + 2 * Self.pad)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func draw(_ g: GraphicsContext, now: CFTimeInterval, slow: Double) {
        let cols = Self.cols, rows = Self.rows, cell = Self.cell, pad = Self.pad
        let t = now.truncatingRemainder(dividingBy: 1000)
        let age = now - level.phaseAt
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
        // 每列一个音量：越靠左越早；再乘一点跟着时间片滚动的随机起伏，像真的声纹
        var amp = [Double](repeating: 0, count: cols)
        if phase == .listening {
            for c in 0..<cols {
                let tc = now - Double(cols - 1 - c) * 0.07
                amp[c] = pow(Double(level.level(at: tc)), 1.4) * 2.3 * (0.45 + 0.55 * Self.hash(floor(tc / 0.07)))
            }
        }
        let speaking = clamp(slow * 3)
        let mark = phase == .success ? Self.check : Self.cross
        let c0 = (cols - mark[0].count) / 2
        var dots: [(rect: CGRect, rgb: SIMD3<Double>, b: Double)] = []
        dots.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let rd = Double(r), cd = Double(c), d = abs(rd - 2)
                var b = 0.0
                var rgb = ai ? HUDLight.rgb(cd / Double(cols) * 0.5 + rd * 0.04 - t * 0.2) : HUDLight.white
                switch phase {
                case .listening:
                    let a = amp[c]
                    if d == 0 {
                        let idle = 0.3 + 0.35 * max(0, sin(t * 4 - cd * 0.7))
                        b = idle + (max(0.4, clamp(a + 0.5)) - idle) * speaking
                    } else {
                        b = clamp(a - d + 0.6) * (1 - 0.3 * d / (a + 1))
                    }
                case .processing where ai:
                    let y1 = 2 + 1.55 * sin(cd * 0.78 - t * 7.5), y2 = 2 + 1.2 * sin(cd * 0.55 - t * 5.1 + 2)
                    b = max(clamp(1 - abs(rd - y1) / 0.95), 0.55 * clamp(1 - abs(rd - y2) / 0.8), r == 2 ? 0.12 : 0)
                    rgb = HUDLight.rgb(cd / Double(cols) * 0.6 + rd * 0.05 - t * 0.55)
                case .processing:
                    let pos = 5 + 5 * sin(t * 5)
                    b = r == 2 ? max(0.18, 1 - abs(cd - pos) / 2.4) : 0
                case .success, .failure:
                    let cc = c - c0
                    if cc >= 0, cc < mark[r].count, mark[r][cc] {
                        b = clamp(age / 0.35)
                        rgb = phase == .success ? HUDLight.green : HUDLight.red
                    } else {
                        rgb = HUDLight.white
                    }
                }
                b = clamp(b)
                let s = cell * (0.45 + 0.27 * b)
                let x = pad + (CGFloat(c) + 0.5) * cell, y = pad + (CGFloat(r) + 0.5) * cell
                dots.append((CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s), rgb, b))
            }
        }
        // 亮的点先垫一层模糊光晕，像 LED
        let glow = ai ? 0.95 : 0.7
        g.drawLayer { l in
            l.addFilter(.blur(radius: cell * 0.62))
            for d in dots where d.b > 0.5 {
                l.fill(Path(ellipseIn: d.rect.insetBy(dx: -cell * 0.15, dy: -cell * 0.15)),
                       with: .color(HUDLight.color(d.rgb, min(1, (d.b - 0.5) * 1.3 * glow * 1.4))))
            }
        }
        for d in dots {
            g.fill(Path(ellipseIn: d.rect), with: .color(HUDLight.color(d.rgb, 0.14 + 0.86 * d.b)))
        }
    }
}

/// AI：胶囊外沿一圈旋转的彩虹描边（说话时 4 秒一圈，处理中 1.2 秒一圈），出结果后变成绿 / 红
fileprivate struct HUDRim: View {
    let phase: HUDCardModel.Phase
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let angle = level.rimAngle(degreesPerSecond: phase == .processing ? 300 : 90)
            let result = phase == .success || phase == .failure
            let k = result ? min(max((level.now() - level.phaseAt) / 0.3, 0), 1) : 0
            ZStack {
                if k < 1 { HUDCapsule().strokeBorder(HUDLight.conic(angle), lineWidth: 1.5) }
                if result {
                    HUDCapsule().strokeBorder(HUDLight.color(phase == .success ? HUDLight.green : HUDLight.red), lineWidth: 1.5)
                        .opacity(k)
                }
            }
            .opacity(result ? 1 - 0.25 * k : phase == .processing ? 1 : 0.85)
        }
    }
}

/// AI：胶囊背后的彩虹柔光——随音量呼吸，处理中明暗起伏，出结果后变成绿 / 红并慢慢收起
fileprivate struct HUDHalo: View {
    let phase: HUDCardModel.Phase
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let now = level.now()
            let t = now.truncatingRemainder(dividingBy: 1000)
            let angle = level.rimAngle(degreesPerSecond: phase == .processing ? 300 : 90)
            let slow = Double(level.sample().slow)
            let age = now - level.phaseAt
            let result = phase == .success || phase == .failure
            let k = result ? min(max(age / 0.3, 0), 1) : 0
            let opacity: Double = result ? 0.45 * (1 - min(max(age / 1.6, 0), 1)) + 0.2
                : phase == .processing ? 0.55 + 0.15 * sin(t * 6)
                : 0.3 + 0.5 * min(max(slow * 1.4, 0), 1)
            ZStack {
                if k < 1 { HUDCapsule().fill(HUDLight.conic(angle)) }
                if result {
                    HUDCapsule().fill(HUDLight.color(phase == .success ? HUDLight.green : HUDLight.red, 0.9))
                        .opacity(k)
                }
            }
            .blur(radius: 11)
            .opacity(opacity)
        }
    }
}

/// AI 处理中：说的话上扫过一道彩色流光
fileprivate struct HUDShimmerText: View {
    let text: String
    let font: Font
    let truncation: Text.TruncationMode
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let t = level.now().truncatingRemainder(dividingBy: 1000)
            let a = -2 + 2 * (t * 0.9 - floor(t * 0.9))        // 流光从左扫到右，约 1.1 秒一趟
            let base = Color(red: 0.92, green: 0.92, blue: 0.96, opacity: 0.62)
            let band = [-t * 0.3, 0.15 - t * 0.3, 0.3 - t * 0.3].map { HUDLight.color(HUDLight.rgb($0)) }
            Text(text)
                .font(font)
                .lineLimit(1)
                .truncationMode(truncation)
                .foregroundStyle(LinearGradient(stops: [
                    .init(color: base, location: 0), .init(color: base, location: 0.38),
                    .init(color: band[0], location: 0.44), .init(color: .white, location: 0.5),
                    .init(color: band[1], location: 0.56), .init(color: band[2], location: 0.6),
                    .init(color: base, location: 0.66), .init(color: base, location: 1),
                ], startPoint: UnitPoint(x: a, y: 0.5), endPoint: UnitPoint(x: a + 3, y: 0.5)))
        }
    }
}
