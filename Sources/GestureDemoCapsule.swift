import SwiftUI

/// 示范和练习里的胶囊：照真的那只画（HUDCapsuleView.swift 的 HUDCardView）——黑底、11×5 点阵声纹、白字，
/// AI 的手势多一圈转着的彩虹描边和柔光。
/// 不引用 HUD 的类型（练习的离线测试不编译 HUD.swift）：尺寸、颜色、点阵怎么亮都照那边抄，改了那边记得看这边。
struct GestureCapsule: View {
    enum Phase { case listening, processing, failure }

    var ai: Bool
    var phase = Phase.listening
    var text: String
    /// 还没说话时的那行「应用名 · 按住说话」：细一档、半透明
    var prompt = false
    /// 此刻的音量 0…1（nil = 安静）
    var level: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduced

    static let height: CGFloat = 44
    static let fill = Color(white: 0.05)
    static let ink = Color(red: 0.96, green: 0.96, blue: 0.97)

    var body: some View {
        // 点阵流动、描边转动都跟着时间走；减弱动态时停在一帧
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced)) { context in
            content(time: reduced ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))
        }
    }

    private func content(time t: TimeInterval) -> some View {
        let shape = Capsule()
        let volume = Double(level ?? 0)
        return HStack(spacing: 11) {
            GestureVoiceprint(ai: ai, phase: phase, level: volume, time: t)
            Text(verbatim: text)
                .font(.system(size: 15, weight: prompt ? .medium : .semibold))
                .foregroundStyle(prompt || (ai && phase == .processing) ? Self.ink.opacity(0.62) : Self.ink)
                .lineLimit(1)
                .truncationMode(prompt || phase != .listening ? .tail : .head)
        }
        .padding(.leading, 15)
        .padding(.trailing, 20)
        .frame(height: Self.height)
        .background(shape.fill(Self.fill))
        .overlay {
            if phase == .failure {
                shape.strokeBorder(GestureLight.color(GestureLight.red, 0.9), lineWidth: 1.5)
            } else if ai {
                shape.strokeBorder(GestureLight.conic(t * (phase == .processing ? 300 : 90)), lineWidth: 1.5)
                    .opacity(phase == .processing ? 1 : 0.85)
            } else {
                shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            }
        }
        .background(shape.fill(Color.black.opacity(0.3)).padding(.horizontal, 8).blur(radius: 14).offset(y: 10))
        .background {
            if ai && phase != .failure {
                shape.fill(GestureLight.conic(t * (phase == .processing ? 300 : 90)))
                    .blur(radius: 11)
                    .opacity(phase == .processing ? 0.55 + 0.15 * sin(t * 6) : 0.3 + 0.5 * min(max(volume * 1.4, 0), 1))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// 示范里打字的那张字条：照真的画（Composer.swift）——黑底、左边「自动」、字后面跟着光标、一圈静止的细彩边
struct GestureNote: View {
    var text: String

    var body: some View {
        let shape = Capsule()
        HStack(spacing: 9) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles").font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(GestureLight.conic(30))
                Text("自动").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white.opacity(0.74))
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(Color.white.opacity(0.07), in: Capsule())
            Text(verbatim: text + "▏")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(GestureCapsule.ink)
                .lineLimit(1)
                .frame(minWidth: 104, alignment: .leading)
            Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.86))
                .frame(width: 28, height: 28)
                .background(GestureCapsule.ink.opacity(text.isEmpty ? 0.3 : 1), in: Circle())
        }
        .padding(.horizontal, 8)
        .frame(height: GestureCapsule.height)
        .background(shape.fill(GestureCapsule.fill))
        .overlay(shape.strokeBorder(GestureLight.conic(30), lineWidth: 1.2).opacity(0.7))
        .background(shape.fill(Color.black.opacity(0.3)).padding(.horizontal, 8).blur(radius: 14).offset(y: 10))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("字条：\(text)")
    }
}

/// AI 的光：和彩虹光环同一套颜色（Glow.swift 的 GlowAnimator.palette），略提亮
enum GestureLight {
    static let palette: [SIMD3<Double>] = [0xA85CF5, 0x3D87FF, 0x3FB0FF, 0x8A6CFF, 0xF57BD8, 0xFF5468, 0xFFA24D, 0xF57BD8].map { (hex: Int) in
        SIMD3(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }
    static let white = SIMD3<Double>(0.957, 0.965, 1.0)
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

    /// 绕一圈的彩虹（angle：起点从正上方顺时针转过的角度）
    static func conic(_ angle: Double) -> AngularGradient {
        AngularGradient(gradient: Gradient(colors: (palette + [palette[0]]).map { color($0) }), center: .center, angle: .degrees(angle - 90))
    }
}

/// 11×5 声纹点阵：说话时每列跟着音量起伏、从右往左滚（安静时中间一行轻轻起伏）；处理中一束光来回扫
/// （AI：游动的极光带）；失败拼出 ✕。AI 的点用彩虹的颜色流动
private struct GestureVoiceprint: View {
    let ai: Bool
    let phase: GestureCapsule.Phase
    let level: Double
    let time: TimeInterval

    private static let cols = 11, rows = 5
    private static let cell: CGFloat = 4.4
    private static let pad: CGFloat = 6
    private static let size = CGSize(width: CGFloat(cols) * cell, height: CGFloat(rows) * cell)
    private static let cross: [[Bool]] = ["#...#", ".#.#.", "..#..", ".#.#.", "#...#"].map { $0.map { $0 == "#" } }

    private static func hash(_ n: Double) -> Double {
        let x = sin(n * 127.1 + 311.7) * 43758.5453
        return x - floor(x)
    }

    var body: some View {
        Canvas { g, _ in draw(g) }
            .frame(width: Self.size.width + 2 * Self.pad, height: Self.size.height + 2 * Self.pad)
            .frame(width: Self.size.width, height: Self.size.height)
            .accessibilityHidden(true)
    }

    private func draw(_ g: GraphicsContext) {
        let cols = Self.cols, rows = Self.rows, cell = Self.cell, pad = Self.pad, t = time
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
        var amp = [Double](repeating: 0, count: cols)
        if phase == .listening {
            for c in 0..<cols {
                let tc = t - Double(cols - 1 - c) * 0.07
                amp[c] = pow(level, 1.4) * 2.3 * (0.45 + 0.55 * Self.hash(floor(tc / 0.07)))
            }
        }
        let speaking = clamp(level * 3)
        let c0 = (cols - Self.cross[0].count) / 2
        var dots: [(rect: CGRect, rgb: SIMD3<Double>, b: Double)] = []
        dots.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let rd = Double(r), cd = Double(c), d = abs(rd - 2)
                var b = 0.0
                var rgb = ai ? GestureLight.rgb(cd / Double(cols) * 0.5 + rd * 0.04 - t * 0.2) : GestureLight.white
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
                    rgb = GestureLight.rgb(cd / Double(cols) * 0.6 + rd * 0.05 - t * 0.55)
                case .processing:
                    let pos = 5 + 5 * sin(t * 5)
                    b = r == 2 ? max(0.18, 1 - abs(cd - pos) / 2.4) : 0
                case .failure:
                    let cc = c - c0
                    if cc >= 0, cc < Self.cross[r].count, Self.cross[r][cc] {
                        b = 1
                        rgb = GestureLight.red
                    } else {
                        rgb = GestureLight.white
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
                       with: .color(GestureLight.color(d.rgb, min(1, (d.b - 0.5) * 1.3 * glow * 1.4))))
            }
        }
        for d in dots {
            g.fill(Path(ellipseIn: d.rect), with: .color(GestureLight.color(d.rgb, 0.14 + 0.86 * d.b)))
        }
    }
}
