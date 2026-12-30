// ComposerViews.swift — 字条的界面（SwiftUI）：画布、字条本体、标签、按钮。列表在 ComposerMenuView.swift
import Cocoa
import SwiftUI
import UniformTypeIdentifiers

struct ComposerMenu: Equatable {
    /// add：「＋」里的两行；info：点开某个标签（它的编号），只有一段说明；hint：指一处时的那一句怎么做。add 和 hint 贴着右边那排按钮
    enum Kind: Equatable { case destinations, add, hint, info(Int) }
    struct Row: Equatable, Identifiable {
        var id: String
        var title: String
        var detail: String?
        var symbol: String
        var icon: NSImage?
        var checked: Bool
        var destination: ComposerDestination?
        /// 行尾的小字（快捷键）
        var trailing: String? = nil
    }
    var kind: Kind
    var rows: [Row]
    var selected: Int
    /// 列表底下的说明
    var footer: String?
    /// 说明上面的小标题
    var title: String? = nil
    /// info：这一样的预览（带了什么）
    var preview: ComposerPreview? = nil
    /// 贴着右边那排按钮（否则贴着左边的去向）
    var atButtons: Bool { kind == .add || kind == .hint }
}

final class ComposerViewModel: ObservableObject {
    @Published var token = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
    @Published var chips: [ComposerChip] = []
    @Published var hasText = false
    /// 能发出了（右边是发出按钮；否则是话筒）
    @Published var canSend = false
    @Published var placeholder = ""
    @Published var textHeight: CGFloat = ComposerMetrics.lineHeight
    @Published var parked = false
    @Published var listening = false
    /// 正等着在屏幕上点一下（指一处）
    @Published var picking = false
    /// 带满了：不能再指、再截
    @Published var full = false
    @Published var menu: ComposerMenu?
    @Published var shown = false
    @Published var leaving = false
    @Published var shakeToken = 0
    /// 正拖着文件悬在字条上
    @Published var dropping = false
    /// 列表最高能有多高（字条长过去的那一边屏幕上剩的空间）
    @Published var menuSpace: CGFloat = 480
    @Published var canvasSize: CGSize = .zero
    @Published var width: CGFloat = ComposerMetrics.width
    /// 字条顶边固定、往下长（列表在下面）；否则底边固定、往上长
    @Published var growDown = true
    /// 长按处在字条宽度上的位置（0~1）：入场从这里长出来
    @Published var anchorX: CGFloat = 0.5

    /// 字条现在多高（排版量出来的；不触发重画）
    var measuredHeight: CGFloat = ComposerMetrics.minHeight
    var cardHeight: CGFloat { max(measuredHeight, ComposerMetrics.minHeight) }
}

struct ComposerActions {
    var token: () -> Void = {}
    /// 点了「＋」
    var add: () -> Void = {}
    /// 点了「指一处」（正在指的时候再点一下 = 不指了）
    var pick: () -> Void = {}
    var mic: () -> Void = {}
    var send: () -> Void = {}
    var removeChip: (Int) -> Void = { _ in }
    /// 点了一下标签（看它带了什么）
    var chipInfo: (Int) -> Void = { _ in }
    /// 鼠标移到了上面那排的一个标签上（true）/ 挪开了（false）
    var chipHover: (Int, Bool) -> Void = { _, _ in }
    /// 在拖字条（false）/ 松手了（true）
    var drag: (Bool) -> Void = { _ in }
    var pickRow: (Int) -> Void = { _ in }
    /// 鼠标移到了列表的第几行
    var hoverRow: (Int) -> Void = { _ in }
    var drop: ([URL]) -> Void = { _ in }
}

/// 透明画布：把字条和列表放到位，做入场 / 退场
struct ComposerCanvas: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = ComposerMetrics.self
        let visible = model.shown && !model.leaving
        let scale: CGFloat = model.leaving ? 0.97 : (model.shown ? 1 : (reduceMotion ? 0.98 : 0.6))
        ComposerStack(model: model, textHost: textHost, actions: actions)
            .frame(width: model.width, alignment: .leading)
            .keyframeAnimator(initialValue: CGFloat(0), trigger: model.shakeToken) { content, dx in   // 发不出去：轻摇一下
                content.offset(x: dx)
            } keyframes: { _ in
                LinearKeyframe(-7, duration: 0.05)
                LinearKeyframe(6, duration: 0.08)
                LinearKeyframe(-4, duration: 0.08)
                LinearKeyframe(2, duration: 0.07)
                LinearKeyframe(0, duration: 0.07)
            }
            .scaleEffect(scale, anchor: UnitPoint(x: model.anchorX, y: model.growDown ? 0 : 1))
            .opacity(visible ? 1 : 0)
            .onDrop(of: [UTType.fileURL], isTargeted: Binding(get: { model.dropping }, set: { model.dropping = $0 })) { providers in
                var urls: [URL] = []
                let group = DispatchGroup()
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { urls.append(url) } }
                        DispatchQueue.main.async { group.leave() }
                    }
                }
                group.notify(queue: .main) { actions.drop(urls) }
                return true
            }
            .padding(m.inset)
            .frame(width: max(model.canvasSize.width, 1), height: max(model.canvasSize.height, 1), alignment: model.growDown ? .top : .bottom)
            .environment(\.colorScheme, .dark)
    }
}

/// 字条 + 列表（列表在字条长过去的那一边）
struct ComposerStack: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.growDown, let menu = model.menu { list(menu) }
            ComposerCard(model: model, textHost: textHost, actions: actions)
            if model.growDown, let menu = model.menu { list(menu) }
        }
        .environment(\.colorScheme, .dark)
    }

    private func list(_ menu: ComposerMenu) -> some View {
        ComposerMenuView(menu: menu, space: model.menuSpace, pick: actions.pickRow, hover: actions.hoverRow)
            .frame(maxWidth: .infinity, alignment: menu.atButtons ? .trailing : .leading)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: menu.atButtons ? (model.growDown ? .topTrailing : .bottomTrailing)
                                                                                           : (model.growDown ? .topLeading : .bottomLeading))))
    }
}

/// 字条本体
struct ComposerCard: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions
    @Environment(\.colorScheme) private var scheme
    static let chipHeight: CGFloat = 24
    /// 标签那排离顶边、离下面的字多远
    static let chipTop: CGFloat = 10
    static let chipGap: CGFloat = 8
    private static let button: CGFloat = 28

    var body: some View {
        let m = ComposerMetrics.self
        let shape = RoundedRectangle(cornerRadius: m.radius, style: .continuous)
        let pad = (m.minHeight - m.lineHeight) / 2
        let edge = (m.minHeight - Self.button) / 2
        VStack(alignment: .leading, spacing: 0) {
            if !model.chips.isEmpty {
                ComposerFlow(spacing: 6, lineSpacing: 6) {
                    ForEach(model.chips) { c in
                        ComposerChipView(chip: c, info: { actions.chipInfo(c.id) }, hover: { actions.chipHover(c.id, $0) }) { actions.removeChip(c.id) }
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .padding(.top, Self.chipTop)
                .padding(.horizontal, 2)
                .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: 9) {
                ComposerTokenView(token: model.token, action: actions.token)
                    .padding(.bottom, edge)
                ZStack(alignment: .topLeading) {
                    if !model.hasText {
                        Text(model.listening ? "在听，说完再点一下话筒" : model.placeholder)
                            .font(.system(size: m.fontSize, weight: .medium))
                            .foregroundStyle(m.dimColor)
                            .lineLimit(1)
                            .frame(height: m.lineHeight)
                            .allowsHitTesting(false)
                    }
                    textHost.opacity(model.listening ? 0.72 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: model.textHeight)
                .padding(.top, model.chips.isEmpty ? pad : Self.chipGap)
                .padding(.bottom, pad)
                HStack(spacing: 6) {
                    // 再带点什么：「＋」里是全的（指一处、截一块屏幕，还写着贴图、拖文件）；最常用的指一处另外摆一个在话筒旁边，
                    // 少点一下（在听的时候都收起来）
                    if !model.listening {
                        HStack(spacing: 2) {
                            ComposerToolButton(symbol: "plus", active: model.menu?.kind == .add, dimmed: false, help: Composer.addHelp, label: "带上别的", action: actions.add)
                            ComposerToolButton(symbol: Composer.pickSymbol, active: model.picking, dimmed: model.full,
                                               help: Composer.pickHelp(full: model.full), label: "指一处", action: actions.pick)
                        }
                    }
                    if model.listening {
                        ComposerRoundButton(symbol: "stop.fill", filled: true, tint: Color(red: 1, green: 0.27, blue: 0.23), help: "说完了", action: actions.mic)
                    } else if model.canSend {
                        ComposerRoundButton(symbol: "arrow.up", filled: true, help: "发出（回车）", action: actions.send)
                    } else {
                        ComposerRoundButton(symbol: "mic.fill", filled: false, help: "改用说话", action: actions.mic)
                    }
                }
                .padding(.bottom, edge)
            }
        }
        .padding(.horizontal, edge)
        .background(shape.fill(m.fill))
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: 3).onChanged { _ in actions.drag(false) }.onEnded { _ in actions.drag(true) })
        .background(GeometryReader { g in Color.clear.preference(key: ComposerHeightKey.self, value: g.size.height) })
        .onPreferenceChange(ComposerHeightKey.self) { model.measuredHeight = $0 }
        .overlay { ComposerRim(shape: shape, quiet: model.parked, turning: model.listening) }
        .overlay { if model.dropping { shape.strokeBorder(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) } }
        .clipShape(shape)
        .background(
            shape.fill(Color.black.opacity(scheme == .dark ? 0.45 : 0.25))
                .padding(.horizontal, 8)
                .blur(radius: 14)
                .offset(y: 10)
        )
        .opacity(model.parked ? 0.62 : 1)
        .environment(\.colorScheme, .dark)
    }
}

private struct ComposerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 标签一个接一个排，一行放不下就换行
private struct ComposerFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            let w = min(size.width, width)
            if x > 0, x + w > width {
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            frames.append(CGRect(x: x, y: y, width: w, height: size.height))
            x += w + spacing
            rowH = max(rowH, size.height)
        }
        return (frames, y + rowH)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? ComposerMetrics.width
        return CGSize(width: width, height: arrange(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (v, f) in zip(subviews, frames) {
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(width: f.width, height: f.height))
        }
    }
}

/// 左边那一小块：去向
private struct ComposerTokenView: View {
    let token: ComposerToken
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: token.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(token.picked ? AnyShapeStyle(Color.white) : AnyShapeStyle(ComposerLight.gradient(30)))
                Text(token.text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(token.picked ? 0.96 : 0.74))
                if let g = token.guess {
                    Text("· " + g)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .padding(.leading, 1)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(token.picked ? 0.16 : 0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("发给谁：Tab 选；\(ComposerDestinations.newKey) 新对话；⌘1、⌘2… 右上角那一排从左往右数第几个对话")
    }
}

private struct ComposerChipView: View {
    let chip: ComposerChip
    var info: () -> Void = {}
    /// 鼠标移到标签的字上（true）/ 挪开了（false）
    var hover: (Bool) -> Void = { _ in }
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            // 点标签上的字：看它到底带了什么
            Button(action: info) {
                HStack(spacing: 5) {
                    icon.frame(width: 14, height: 14)
                    Text(chip.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(chip.kind == .pending ? 0.5 : 0.86))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover(perform: hover)
            if chip.kind != .pending {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("不带这个")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, chip.kind == .pending ? 9 : 4)
        .frame(height: ComposerCard.chipHeight)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .fixedSize()
    }

    @ViewBuilder private var icon: some View {
        switch chip.kind {
        case .scene, .field:
            if let i = chip.bundleID.flatMap(ComposerIcons.app) {
                Image(nsImage: i).resizable().interpolation(.high)
            } else {
                Image(systemName: chip.kind == .field ? "character.cursor.ibeam" : "macwindow").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        case .image:
            Image(systemName: "photo").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.7))
        case .file:
            Image(systemName: "doc").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.7))
        case .pending:
            Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.45))
        }
    }
}

private struct ComposerRoundButton: View {
    let symbol: String
    let filled: Bool
    var tint: Color = Color(red: 0.96, green: 0.96, blue: 0.97)
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(filled ? Color.black.opacity(0.86) : Color.white.opacity(0.78))
                .frame(width: 28, height: 28)
                .background(Circle().fill(filled ? tint : Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 话筒旁边的小工具按钮（「＋」、指一处）：平时只有图标，不和话筒 / 发出抢；鼠标移上去垫一块底；
/// active（正等着你在屏幕上点）整个亮着；dimmed（带满了）变淡，点了字条晃一下
private struct ComposerToolButton: View {
    let symbol: String
    let active: Bool
    let dimmed: Bool
    let help: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Color.black.opacity(0.86) : Color.white.opacity(hovering && !dimmed ? 0.95 : 0.62))
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? Color(red: 0.96, green: 0.96, blue: 0.97) : Color.white.opacity(hovering && !dimmed ? 0.12 : 0)))
                .contentShape(Circle())
                .opacity(dimmed ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}
