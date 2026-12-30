// ComposerMenuView.swift — 字条的列表（去向 / 「＋」），也用来放一段说明或预览（SwiftUI）
import Cocoa
import SwiftUI

/// 放在滚动内容里的一小块：找到包着它的 NSScrollView，滚动时报告滚到了哪（内容被推上去多少点）
private struct ComposerScrollProbe: NSViewRepresentable {
    let moved: (CGFloat) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.moved = moved }

    final class Probe: NSView {
        var moved: ((CGFloat) -> Void)?
        private weak var watched: NSClipView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard let clip = enclosingScrollView?.contentView, clip !== watched else { return }
            if let watched { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: watched) }
            watched = clip
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            scrolled()
        }

        @objc private func scrolled() {
            guard let clip = watched else { return }
            moved?(clip.bounds.origin.y)
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

/// 去向 / 「＋」的列表；也用来放一段说明（标签带了什么、指一处怎么做）
struct ComposerMenuView: View {
    let menu: ComposerMenu
    /// 最高能有多高：行多了放不下就在里面滚，上下边缘虚化提示还有
    var space: CGFloat = 480
    let pick: (Int) -> Void
    var hover: (Int) -> Void = { _ in }
    /// 滚到哪了（内容顶边相对列表顶边，往上滚是负的）
    @State private var offset: CGFloat = 0

    private static let rowGap: CGFloat = 2
    private static let pad: CGFloat = 6
    private static func rowHeight(_ row: ComposerMenu.Row) -> CGFloat { row.detail == nil ? 32 : 42 }
    /// 那几行本来要多高
    private var rowsHeight: CGFloat {
        menu.rows.reduce(0) { $0 + Self.rowHeight($1) } + Self.rowGap * CGFloat(max(0, menu.rows.count - 1))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        // 只有去向列表会长（开着的对话、星标对话）：超出能放的高度才包进滚动里
        let room = space - 2 * Self.pad
        let scrolls = menu.kind == .destinations && rowsHeight > room
        VStack(alignment: .leading, spacing: Self.rowGap) {
            if scrolls { scrolling(height: room) } else { rows }
            if let p = menu.preview {
                // 放得下就整块摆出来（有多高占多高）；太长（屏幕边上地方小）在里面滚
                ComposerCapHeight(max: room) {
                    ViewThatFits(in: .vertical) {
                        CarryPreviewView(preview: p)
                        ScrollView(.vertical, showsIndicators: true) { CarryPreviewView(preview: p) }
                    }
                }
            }
            if let t = menu.title {
                Text(t)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
            }
            if let f = menu.footer {
                // 列表底下的说明是淡的；只有说明（点开标签看带了什么）时它就是正文，亮一些
                Text(f)
                    .font(.system(size: menu.rows.isEmpty && menu.title != nil ? 12 : 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(menu.rows.isEmpty && menu.title != nil ? 0.86 : 0.45))
                    .lineSpacing(menu.rows.isEmpty && menu.title != nil ? 5 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                    .padding(.horizontal, 10)
                    .padding(.top, menu.title == nil ? 6 : 3)
                    .padding(.bottom, 4)
            }
        }
        .padding(Self.pad)
        .frame(width: menu.kind == .add ? 290 : menu.kind == .hint ? 300 : 330, alignment: .leading)
        .background(shape.fill(Color(white: 0.07)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .background(shape.fill(Color.black.opacity(0.35)).padding(.horizontal, 8).blur(radius: 14).offset(y: 10))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            ForEach(Array(menu.rows.enumerated()), id: \.element.id) { i, row in
                Button { pick(i) } label: { rowView(row, selected: i == menu.selected) }
                    .buttonStyle(.plain)
                    .onHover { inside in if inside { hover(i) } }
                    .id(row.id)
            }
        }
    }

    /// 放不下：在里面滚。上面 / 下面还有没露出来的行时，那一头虚化；键盘挪高亮时把那一行滚进来
    private func scrolling(height: CGFloat) -> some View {
        let more = rowsHeight - height   // 一共能滚多远
        let fadeTop: CGFloat = offset < -1 ? 26 : 0
        let fadeBottom: CGFloat = offset > -more + 1 ? 26 : 0
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // 滚到哪了问底下的 NSScrollView（SwiftUI 这边量不到滚动中的位置）
                rows.background(ComposerScrollProbe { y in if abs(offset + y) > 0.5 { offset = -y } })
            }
            .onChange(of: menu.selected) { _, i in
                guard menu.rows.indices.contains(i) else { return }
                withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo(menu.rows[i].id, anchor: .center) }
            }
            .onAppear {
                if menu.rows.indices.contains(menu.selected) { proxy.scrollTo(menu.rows[menu.selected].id, anchor: .center) }
            }
        }
        .frame(height: height)
        .mask(
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: fadeTop)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fadeBottom)
            }
        )
        .animation(.easeOut(duration: 0.12), value: fadeTop)
        .animation(.easeOut(duration: 0.12), value: fadeBottom)
    }

    private func rowView(_ row: ComposerMenu.Row, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Group {
                if let i = row.icon {
                    Image(nsImage: i).resizable().interpolation(.high).frame(width: 16, height: 16)
                } else {
                    Image(systemName: row.symbol).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(row.symbol == ComposerDestinations.starSymbol ? Color(red: 1, green: 0.8, blue: 0.3) : Color.white.opacity(0.75))
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white.opacity(0.94)).lineLimit(1)
                if let d = row.detail {
                    Text(d).font(.system(size: 11, weight: .regular)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let t = row.trailing {
                Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.42))
            }
            if row.checked {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: row.detail == nil ? 32 : 42)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(selected ? 0.11 : 0)))
        .contentShape(Rectangle())
    }
}

/// 里面的东西最高这么高：它要多高就占多高（不像 frame(maxHeight:) 那样有多少地方占多少）
private struct ComposerCapHeight: Layout {
    var max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        return v.sizeThatFits(ProposedViewSize(width: proposal.width, height: max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
