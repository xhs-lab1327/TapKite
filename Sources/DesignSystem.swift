import SwiftUI

// MARK: - TapKite 设计系统
//
// 方向：原生克制 + 琥珀品牌色。跟着 macOS 走（系统字体、系统中性色、深浅色自动适配），
// 只有一个品牌强调色——AI 卡片已经在用的琥珀（#FFB547）；状态色固定 4 种，和卡片同色相。
// 规则：界面里不直接写颜色、字号、间距、圆角、动画时长，都从这里取；新组件先加到这里再用。
//
//   颜色  DS.Color   中性（文字 3 级、表面 2 级、分隔线）+ accent 琥珀 + 状态 ok / warn / danger / info
//   字号  DS.Font    display 22 / title 15 / body 13 / caption 11（+ 数字等宽）
//   间距  DS.Space   4 的倍数：xs 4 · s 8 · m 12 · l 16 · xl 24
//   圆角  DS.Radius  s 6（胶囊、小按钮）· m 10（行、输入）· l 14（卡片、分组）
//   动效  DS.Motion  quick 0.12s（悬停、按下）· snappy（选中、切换）· gentle（出现、数字变化）
//                     都很短、只动透明度 / 位移 / 缩放；系统开了「减弱动态效果」时全部换成淡入淡出

enum DS {
    // 菜单栏和引导中的模拟桌面共用一份 16 pt 模板，颜色跟随各自的背景。
    static let menuIcon: NSImage? = {
        guard let image = NSImage(named: "TapKiteMenuTemplate") else { return nil }
        image.isTemplate = true
        image.accessibilityDescription = "TapKite"
        return image
    }()

    @ViewBuilder static func menuMark(size: CGFloat) -> some View {
        if let menuIcon {
            Image(nsImage: menuIcon).renderingMode(.template).resizable()
                .interpolation(.high).frame(width: size, height: size)
        } else {
            Text("TapKite")
        }
    }

    enum Color {
        /// 品牌强调色：浅色底上用深一点的琥珀保证对比度
        static let accent = dynamic(light: 0xD98A06, dark: 0xFFB547)
        /// 琥珀底上的字：浅色模式白字，深色模式（亮琥珀）用深色字保证对比度
        static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x2A1A00)
        static let accentSoft = dynamic(light: 0xD98A06, dark: 0xFFB547, alpha: 0.14)
        static let ok = dynamic(light: 0x2E9E5B, dark: 0x7EE2A0)
        static let warn = accent
        static let danger = dynamic(light: 0xD8473A, dark: 0xFF8F80)
        static let info = dynamic(light: 0x1F7FD1, dark: 0x3FB0FF)

        static let text = SwiftUI.Color.primary
        static let text2 = SwiftUI.Color.secondary
        static let text3 = SwiftUI.Color(nsColor: .tertiaryLabelColor)
        /// 分组 / 卡片的底
        static let surface = SwiftUI.Color(nsColor: .controlBackgroundColor)
        /// 悬停、选中的底
        static let hover = SwiftUI.Color.primary.opacity(0.05)
        static let selected = accentSoft
        static let hairline = SwiftUI.Color.primary.opacity(0.08)

        static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> SwiftUI.Color {
            SwiftUI.Color(nsColor: NSColor(name: nil) { ap in
                let hex = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                               blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
            })
        }
    }

    enum Font {
        static let display = SwiftUI.Font.system(size: 22, weight: .semibold)
        static let title = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 13)
        static let bodyStrong = SwiftUI.Font.system(size: 13, weight: .medium)
        static let caption = SwiftUI.Font.system(size: 11)
        static let captionStrong = SwiftUI.Font.system(size: 11, weight: .semibold)
        static func number(_ size: CGFloat = 22) -> SwiftUI.Font { .system(size: size, weight: .semibold, design: .rounded).monospacedDigit() }
        static let mono = SwiftUI.Font.system(size: 12, design: .monospaced)
    }

    enum Space {
        static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24
    }

    enum Radius {
        static let s: CGFloat = 6, m: CGFloat = 10, l: CGFloat = 14
    }

    enum Motion {
        static let quick = Animation.easeOut(duration: 0.12)
        static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.86)
        static let gentle = Animation.spring(response: 0.45, dampingFraction: 0.9)
        /// 一组元素依次出现时，每个比前一个晚这么多
        static let stagger = 0.04
    }

    /// 语义色调：标签、状态点、统计数字共用
    enum Tone {
        case accent, ok, warn, danger, info, violet, neutral
        var color: SwiftUI.Color {
            switch self {
            case .accent: return Color.accent
            case .ok: return Color.ok
            case .warn: return Color.warn
            case .danger: return Color.danger
            case .info: return Color.info
            case .violet: return Color.dynamic(light: 0x7952B6, dark: 0xC2A5F6)
            case .neutral: return Color.text2
            }
        }
    }
}

// MARK: - 动效修饰

private struct DSHover: ViewModifier {
    var selected = false
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                .fill(selected ? DS.Color.selected : (hovering ? DS.Color.hover : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
            .onHover { h in withAnimation(DS.Motion.quick) { hovering = h } }
            .animation(DS.Motion.snappy, value: selected)
    }
}

/// 出现时从下方 6pt 淡入；index 决定依次出现的先后
private struct DSAppear: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 6)
            .onAppear {
                withAnimation(DS.Motion.gentle.delay(Double(index) * DS.Motion.stagger)) { shown = true }
            }
    }
}

extension View {
    /// 列表行：悬停淡出底色，选中用琥珀浅底
    func dsHoverRow(selected: Bool = false) -> some View { modifier(DSHover(selected: selected)) }
    func dsAppear(_ index: Int = 0) -> some View { modifier(DSAppear(index: index)) }
    /// 分组 / 卡片的底
    func dsSurface(padding: CGFloat = DS.Space.l) -> some View {
        self.padding(padding)
            .background(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).fill(DS.Color.surface))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).strokeBorder(DS.Color.hairline))
    }
}

// MARK: - 按钮

struct DSButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, ghost, destructive }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(kind == .primary ? DS.Workspace.control.weight(.semibold) : DS.Font.bodyStrong)
            .padding(.horizontal, DS.Space.m)
            .frame(height: kind == .primary ? 35 : 28)
            .opacity(enabled ? 1 : 0.55)
            .foregroundStyle(foreground)
            .background(RoundedRectangle(cornerRadius: DS.Radius.s + 2, style: .continuous).fill(background(pressed: configuration.isPressed)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(DS.Motion.quick, value: configuration.isPressed)
            .onHover { h in withAnimation(DS.Motion.quick) { hovering = h } }
    }

    private var foreground: Color {
        switch kind {
        case .primary: return DS.Workspace.primaryInk
        case .secondary: return DS.Color.text
        case .ghost: return DS.Color.text2
        case .destructive: return DS.Color.danger
        }
    }

    private func background(pressed: Bool) -> Color {
        let boost = pressed ? 0.06 : (hovering ? 0.03 : 0)
        switch kind {
        case .primary: return DS.Workspace.primaryFill.opacity(pressed ? 0.85 : (hovering ? 0.92 : 1))
        case .secondary: return Color.primary.opacity(0.07 + boost)
        case .ghost: return Color.primary.opacity(boost * 1.5)
        case .destructive: return DS.Color.danger.opacity(0.10 + boost)
        }
    }
}

extension ButtonStyle where Self == DSButtonStyle {
    static var dsPrimary: DSButtonStyle { DSButtonStyle(kind: .primary) }
    static var dsSecondary: DSButtonStyle { DSButtonStyle(kind: .secondary) }
    static var dsGhost: DSButtonStyle { DSButtonStyle(kind: .ghost) }
    static var dsDestructive: DSButtonStyle { DSButtonStyle(kind: .destructive) }
}

// MARK: - 组件

/// 小胶囊标签（类型、状态）
struct DSTag: View {
    let text: String
    var tone: DS.Tone = .neutral
    var body: some View {
        Text(text)
            .font(DS.Font.captionStrong)
            .foregroundStyle(tone.color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(tone.color.opacity(0.13)))
    }
}

/// 状态点；pulsing 时呼吸（进行中）
struct DSStatusDot: View {
    var tone: DS.Tone = .ok
    var pulsing = false
    @State private var phase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle().fill(tone.color)
            .frame(width: 7, height: 7)
            .overlay(Circle().stroke(tone.color.opacity(pulsing ? 0.5 : 0), lineWidth: 4).scaleEffect(phase ? 2 : 1).opacity(phase ? 0 : 1))
            .onAppear { startPulse() }
            .onChange(of: pulsing) { _, _ in startPulse() }
    }
    private func startPulse() {
        phase = false
        guard pulsing, !reduceMotion else { return }
        withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { phase = true }
    }
}

/// 统计数字：数字变化时滚动过去
struct DSStat: View {
    let value: Int
    let label: String
    var tone: DS.Tone = .neutral
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(DS.Font.number())
                .foregroundStyle(value > 0 && tone != .neutral ? tone.color : DS.Color.text)
                .contentTransition(.numericText(value: Double(value)))
                .animation(DS.Motion.gentle, value: value)
            Text(label).font(DS.Font.caption).foregroundStyle(DS.Color.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 列表分组的小标题：名字 + 数量
struct DSListHeader: View {
    let title: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Text(title).font(DS.Font.captionStrong).foregroundStyle(DS.Color.text3)
            if let count { Text("\(count)").font(DS.Font.caption).foregroundStyle(DS.Color.text3).contentTransition(.numericText()) }
            Spacer()
        }
        .textCase(nil)
        .padding(.horizontal, DS.Space.s)
        .padding(.top, DS.Space.m)
        .padding(.bottom, DS.Space.xs)
    }
}

/// 列表行：色标 + 标题 + 一行说明
struct DSListRow: View {
    let title: String
    var subtitle: String = ""
    var tone: DS.Tone = .neutral
    var symbol: String? = nil
    var selected = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tone.color).frame(width: 14)
            } else {
                RoundedRectangle(cornerRadius: 1.5).fill(tone.color).frame(width: 3, height: 12).frame(width: 14)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(DS.Font.body).foregroundStyle(DS.Color.text).lineLimit(1)
                if !subtitle.isEmpty { Text(subtitle).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
        .dsHoverRow(selected: selected)
    }
}

/// 空状态：图标 + 一句话
struct DSEmpty: View {
    let symbol: String
    let title: String
    var detail: String = ""
    var body: some View {
        VStack(spacing: DS.Space.s) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(DS.Color.text3)
                .symbolEffect(.pulse, options: .nonRepeating)
            Text(title).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text2)
            if !detail.isEmpty {
                Text(detail).font(DS.Font.caption).foregroundStyle(DS.Color.text3).multilineTextAlignment(.center).frame(maxWidth: 280)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dsAppear()
    }
}

// MARK: - 数据图

/// 环形图：按比例分段的圆环，中间放总数；出现时顺时针画出来，数值变化时平滑过渡
struct DSDonut: View {
    let segments: [(label: String, value: Int, tone: DS.Tone)]
    var centerLabel: String = ""
    var lineWidth: CGFloat = 12
    @State private var progress: CGFloat = 0
    private var total: Int { segments.reduce(0) { $0 + $1.value } }

    var body: some View {
        ZStack {
            Circle().stroke(DS.Color.hairline, lineWidth: lineWidth)
            ForEach(Array(arcs.enumerated()), id: \.offset) { _, a in
                Circle()
                    .trim(from: a.from * progress, to: max(a.from, a.to - 0.006) * progress)
                    .stroke(a.tone.color.opacity(a.tone == .neutral ? 0.4 : 1), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                Text("\(total)").font(DS.Font.number(24)).foregroundStyle(DS.Color.text)
                    .contentTransition(.numericText(value: Double(total)))
                if !centerLabel.isEmpty { Text(centerLabel).font(DS.Font.caption).foregroundStyle(DS.Color.text2) }
            }
        }
        .padding(lineWidth / 2)
        .animation(DS.Motion.gentle, value: segments.map(\.value))
        .onAppear { withAnimation(.easeOut(duration: 0.7).delay(0.1)) { progress = 1 } }
    }

    private var arcs: [(from: CGFloat, to: CGFloat, tone: DS.Tone)] {
        let t = CGFloat(max(1, total))
        var start: CGFloat = 0
        return segments.filter { $0.value > 0 }.map { seg in
            let end = start + CGFloat(seg.value) / t
            defer { start = end }
            return (start, end, seg.tone)
        }
    }
}

/// 图例：色点 + 名字 + 数量，竖排
struct DSLegend: View {
    let items: [(label: String, value: Int, tone: DS.Tone)]
    var spacing: CGFloat = DS.Space.s
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: DS.Space.s) {
                    RoundedRectangle(cornerRadius: 2).fill(it.tone.color.opacity(it.tone == .neutral ? 0.5 : 1)).frame(width: 8, height: 8)
                    Text(it.label).font(DS.Font.caption).foregroundStyle(DS.Color.text2)
                    Spacer(minLength: DS.Space.s)
                    Text("\(it.value)").font(DS.Font.captionStrong.monospacedDigit()).foregroundStyle(DS.Color.text)
                        .contentTransition(.numericText(value: Double(it.value)))
                }
            }
        }
    }
}

/// 柱状图：每天一根，今天用强调色、有数的用浅强调色；底下标起止日期；出现时依次长高，悬停看数
struct DSBarChart: View {
    let values: [Int]
    var startLabel: String = ""
    var endLabel: String = "今天"
    var height: CGFloat = 72
    @State private var grown = false
    @State private var hovered: Int?

    var body: some View {
        VStack(spacing: DS.Space.xs) {
            GeometryReader { geo in
                let n = max(1, values.count)
                let gap: CGFloat = 4
                let w = max(3, (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n))
                let top = CGFloat(max(1, values.max() ?? 1))
                ZStack(alignment: .bottomLeading) {
                    Rectangle().fill(DS.Color.hairline).frame(height: 1)
                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(Array(values.enumerated()), id: \.offset) { i, v in
                            VStack(spacing: 2) {
                                if hovered == i || (hovered == nil && v > 0 && CGFloat(v) == top) {
                                    Text("\(v)").font(DS.Font.captionStrong.monospacedDigit()).foregroundStyle(DS.Color.text2)
                                        .fixedSize().transition(.opacity)
                                }
                                RoundedRectangle(cornerRadius: min(4, w / 2), style: .continuous)
                                    .fill(color(i, v))
                                    .frame(width: w, height: grown ? max(3, (geo.size.height - 16) * CGFloat(v) / top) : 3)
                                    .animation(DS.Motion.gentle.delay(Double(i) * 0.025), value: grown)
                            }
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                            .onHover { h in withAnimation(DS.Motion.quick) { hovered = h ? i : (hovered == i ? nil : hovered) } }
                        }
                    }
                }
            }
            .frame(height: height)
            HStack {
                Text(startLabel); Spacer(); Text(endLabel)
            }
            .font(DS.Font.caption).foregroundStyle(DS.Color.text3)
        }
        .onAppear { grown = true }
        .animation(DS.Motion.gentle, value: values)
    }

    private func color(_ i: Int, _ v: Int) -> Color {
        if v == 0 { return DS.Color.hairline }
        if i == values.count - 1 || hovered == i { return DS.Color.accent }
        return DS.Color.accent.opacity(0.45)
    }
}

/// 每天一格：底下一个点说这天「有没有」（有 = 强调色实心，没有 = 空心的淡圈），上面的柱子是这天的数（0 不画柱子）；
/// 今天那格的点和柱子用实的强调色。出现时柱子依次长高，悬停那一格写出它的说明（help）
struct DSDayStrip: View {
    struct Day: Equatable {
        var has: Bool
        var count: Int
        /// 悬停时显示的一句（「12/3 · 有日报 · 办完 2 件」）
        var help: String = ""
    }
    let days: [Day]
    var startLabel: String = ""
    var endLabel: String = "今天"
    var height: CGFloat = 60
    @State private var grown = false
    @State private var hovered: Int?

    var body: some View {
        VStack(spacing: DS.Space.xs) {
            GeometryReader { geo in
                let n = max(1, days.count)
                let gap: CGFloat = 4
                let w = max(3, (geo.size.width - gap * CGFloat(n - 1)) / CGFloat(n))
                let top = CGFloat(max(1, days.map(\.count).max() ?? 1))
                let barMax = max(4, geo.size.height - 30)
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                        VStack(spacing: 4) {
                            Spacer(minLength: 0)
                            if d.count > 0 && (hovered == i || (hovered == nil && CGFloat(d.count) == top)) {
                                Text("\(d.count)").font(DS.Font.captionStrong.monospacedDigit()).foregroundStyle(DS.Color.text2)
                                    .fixedSize().transition(.opacity)
                            }
                            if d.count > 0 {
                                RoundedRectangle(cornerRadius: min(3, w / 2), style: .continuous)
                                    .fill(barColor(i))
                                    .frame(width: w, height: grown ? max(3, barMax * CGFloat(d.count) / top) : 3)
                                    .animation(DS.Motion.gentle.delay(Double(i) * 0.025), value: grown)
                            }
                            dot(i, d)
                        }
                        .frame(width: w)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .contentShape(Rectangle())
                        .help(d.help)
                        .onHover { h in withAnimation(DS.Motion.quick) { hovered = h ? i : (hovered == i ? nil : hovered) } }
                    }
                }
            }
            .frame(height: height)
            HStack {
                Text(startLabel); Spacer(); Text(endLabel)
            }
            .font(DS.Font.caption).foregroundStyle(DS.Color.text3)
        }
        .onAppear { grown = true }
        .animation(DS.Motion.gentle, value: days)
    }

    private func barColor(_ i: Int) -> Color {
        i == days.count - 1 || hovered == i ? DS.Color.accent : DS.Color.accent.opacity(0.45)
    }

    @ViewBuilder private func dot(_ i: Int, _ d: Day) -> some View {
        let size: CGFloat = 7
        if d.has {
            Circle().fill(i == days.count - 1 || hovered == i ? DS.Color.accent : DS.Color.accent.opacity(0.6)).frame(width: size, height: size)
        } else {
            Circle().strokeBorder(DS.Color.text3.opacity(0.6), lineWidth: 1).frame(width: size, height: size)
        }
    }
}

/// 图表卡片：小标题 + 内容，带表面底
struct DSChartCard<Content: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Text(title).font(DS.Font.captionStrong).foregroundStyle(DS.Color.text2)
                Spacer()
                if !trailing.isEmpty { Text(trailing).font(DS.Font.caption).foregroundStyle(DS.Color.text3) }
            }
            content()
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .dsSurface(padding: DS.Space.l)
    }
}

/// 进度条：细胶囊，出现时从左长到位
struct DSProgressBar: View {
    let value: Double
    var tone: DS.Tone = .accent
    @State private var shown = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.hairline)
                Capsule().fill(tone.color).frame(width: g.size.width * CGFloat(shown ? min(1, max(0, value)) : 0))
            }
        }
        .frame(height: 6)
        .onAppear { withAnimation(DS.Motion.gentle.delay(0.15)) { shown = true } }
        .animation(DS.Motion.gentle, value: value)
    }
}

/// 图标徽章：琥珀浅底 + 琥珀线条图标（页头、说明卡片用；替代原来每页的蓝色渐变方块）
struct DSIconBadge: View {
    let symbol: String
    var tone: DS.Tone = .accent
    var size: CGFloat = 40
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(tone.color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(tone.color.opacity(0.14)))
    }
}

// MARK: - AI 卡片（AppKit，深色玻璃底）的色板和字体
//
// 卡片永远画在深色玻璃上，所以只有一套值；色相和 DS.Color 的深色值一致。
// AICardViewStyle 的 AIC、AgentCardBlocks 的 AgentShellStyle 都从这里取，不再各写一份。
enum DSCard {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: a)
    }
    // 文字 3 级 + 标题行
    static let t1 = NSColor(white: 1, alpha: 0.93)
    static let t2 = NSColor(white: 1, alpha: 0.62)
    static let t3 = NSColor(white: 1, alpha: 0.42)
    static let head = NSColor(white: 1, alpha: 0.66)
    static let hair = NSColor(white: 1, alpha: 0.085)
    // 强调色与状态色（= DS.Color 的深色值）
    static let accent = rgb(0xffb547)
    static let accentText = rgb(0xffd28a)
    static let ok = rgb(0x7ee2a0)
    static let danger = rgb(0xff8f80)
    static let dangerBar = rgb(0xff6b5b)
    static let info = rgb(0x3fb0ff)
    static let infoText = rgb(0xcfe9ff)
    static let ink = rgb(0x111111)
    // 白色叠层：悬停 / 按下 / 填充
    static let hover = NSColor(white: 1, alpha: 0.06)
    static let press = NSColor(white: 1, alpha: 0.11)
    static let fill = NSColor(white: 1, alpha: 0.08)

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .monospacedDigitSystemFont(ofSize: size, weight: weight) }
}

// MARK: - 主窗口
// 主窗口按 Mac 的阅读距离设字号。HUD、悬浮卡片和菜单仍沿用上面的紧凑值。
extension DS {
    enum Workspace {
        static let ink = DS.Color.dynamic(light: 0x1F2024, dark: 0xF4F4F6)
        static let secondary = DS.Color.dynamic(light: 0x56595F, dark: 0xC7C9D0)
        static let muted = DS.Color.dynamic(light: 0x64666D, dark: 0xB9BBC3)
        static let paper = DS.Color.dynamic(light: 0xFFFFFF, dark: 0x191A1D)
        static let panel = DS.Color.dynamic(light: 0xF6F6F7, dark: 0x26272D)
        static let line = DS.Color.dynamic(light: 0xE8E7E5, dark: 0x393A3F)
        static let accent = DS.Color.dynamic(light: 0x905006, dark: 0xF9BF70)
        static let selection = DS.Color.dynamic(light: 0xFDF4E3, dark: 0x3C3328)
        static let warm = DS.Color.dynamic(light: 0xFFF8EE, dark: 0x3B3836)
        static let primaryFill = DS.Color.dynamic(light: 0x29292E, dark: 0xF2F1EF)
        static let primaryInk = DS.Color.dynamic(light: 0xFFFFFF, dark: 0x1F2024)
        static let navSelection = DS.Color.dynamic(light: 0xE5E5E6, dark: 0x37383D)
        static let heading = SwiftUI.Font.system(size: 23, weight: .semibold)
        static let section = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let body = SwiftUI.Font.system(size: 14)
        static let control = SwiftUI.Font.system(size: 13, weight: .medium)
        static let caption = SwiftUI.Font.system(size: 13)
        static let top: CGFloat = 47
        static let edge: CGFloat = 42
        static let headerGap: CGFloat = 30
        static let rowInset: CGFloat = 12
        static let icon: CGFloat = 17
        static let rowGap: CGFloat = 8
        static func inset(_ width: CGFloat) -> CGFloat { width < 800 ? 24 : edge }
    }
}

struct WorkspaceHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(DS.Workspace.heading)
            .foregroundStyle(DS.Workspace.ink)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .frame(height: 36, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 记忆、记录在相同位置提供本地过滤，⌘K 由窗口管理。
struct WorkspaceSearchField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var isFocused: Bool
    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(DS.Workspace.muted))
                .textFieldStyle(.plain)
                .focused($isFocused)
                .foregroundStyle(DS.Workspace.ink)
                .accessibilityLabel(placeholder)
                .onExitCommand {
                    if text.isEmpty { isFocused = false } else { text = "" }
                }
            if text.isEmpty {
                Text("⌘ F").font(DS.Workspace.caption).fixedSize().accessibilityHidden(true)
            } else {
                Button { text = ""; isFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 18, height: 24)
                }
                .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(DS.Workspace.muted)
        .padding(.horizontal, DS.Space.m)
        .frame(width: 264, height: 36)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: DS.Radius.m))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m)
            .strokeBorder(isFocused ? DS.Workspace.accent : .clear, lineWidth: 1.5)
            .allowsHitTesting(false))
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        .background {
            Button("在本页查找") {
                isFocused = true
                DispatchQueue.main.async {
                    (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                }
            }
            .keyboardShortcut("f", modifiers: .command)
            .opacity(0).accessibilityHidden(true).allowsHitTesting(false)
        }
    }
}

/// 未激活的原生开关会丢失填充色。保留开关的语义和键盘操作，视觉状态同时依靠位置、明度与系统要求的标记。
struct WorkspaceSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var showMarks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var activity
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        let track = on ? DS.Color.dynamic(light: 0x46484D, dark: 0x948775)
                       : DS.Color.dynamic(light: 0xD4D5D8, dark: 0x45464D)
        let thumb = on ? Color.white : DS.Color.dynamic(light: 0xFFFFFF, dark: 0xD8D6D2)
        let outline = contrast == .increased ? DS.Workspace.ink : DS.Color.dynamic(light: 0x787A80, dark: 0x999BA4)
        return Button {
            configuration.isOn.toggle()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 10.5).fill(track)
                    .overlay(RoundedRectangle(cornerRadius: 10.5)
                        .strokeBorder(on && contrast != .increased ? .clear : outline, lineWidth: 1))
                if showMarks {
                    Group {
                        if on { RoundedRectangle(cornerRadius: 1).frame(width: 1.5, height: 7) }
                        else { Circle().strokeBorder(lineWidth: 1.2).frame(width: 7, height: 7) }
                    }
                        .foregroundStyle(on ? thumb : DS.Workspace.ink)
                        .offset(x: on ? -9 : 9)
                }
                Circle().fill(thumb).frame(width: 17, height: 17)
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .offset(x: on ? 7.5 : -7.5)
            }
            .frame(width: 36, height: 21)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: on)
            .opacity(!enabled ? 0.56 : (activity == .inactive && contrast != .increased && on ? 0.94 : 1))
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
