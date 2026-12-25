// CarryPreview.swift — 带上的一样东西的预览：鼠标停在小标签上 / 点一下看到的「这一样到底带了什么」
//
// 字条和对话卡片的输入框里，带上的东西（指的地方、截的图、贴的图片和文件）都是句子里的小标签，标签上只写得下一个名字。
// 预览把它摆开：是哪儿（应用、窗口、网页；文件的大小、位置）、带上的每一块（原文开头一段 / 终端最后几行 / 截下来的图）、
// 原文没给全的写明还有多少。内容是 ComposerPreview（ComposerModel.swift），两边用同一份、同一个视图：
//   · 字条：借去向列表的位置摆在字条旁边（Composer.swift）
//   · 对话卡片：贴着输入胶囊上方开一个小浮窗（CarryPreviewPanel，放不下就开在下方）；不拿键盘，光标还在输入框里
import AppKit
import SwiftUI

enum CarryPreviewImages {
    private static var thumbs: [String: NSImage] = [:]
    /// 预览里的图：读成不超过 720 像素的小图（原图可能是整块屏幕）。读不出来（文件没了、不是图）返回 nil
    static func thumbnail(_ path: String) -> NSImage? {
        if let i = thumbs[path] { return i }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 720]
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if thumbs.count > 24 { thumbs.removeAll() }
        thumbs[path] = image
        return image
    }
}

/// 标签的预览：这一样到底带了什么。最上面是标签上的字（写全）和是哪儿，下面一块一块：小标题 + 原文（终端画面用等宽字）或者图，
/// 原文没给全的写明还有多少；最下面是顺带带上的、怎么指定内容的小字
struct CarryPreviewView: View {
    let preview: ComposerPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text(preview.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.94))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(Array(preview.meta.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(preview.blocks) { b in
                VStack(alignment: .leading, spacing: 5) {
                    Text(b.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                    if let t = b.text {
                        Text(t)
                            .font(b.mono ? .system(size: 10.5, weight: .regular, design: .monospaced) : .system(size: 12, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.88))
                            .lineSpacing(b.mono ? 2 : 4)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
                    }
                    if let path = b.image {
                        if let image = CarryPreviewImages.thumbnail(path) {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: 170, alignment: .leading)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        } else {
                            Text("这张图现在读不出来（文件可能已经不在了）")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(Color.white.opacity(0.45))
                        }
                    }
                    if let m = b.more {
                        Text(m)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                }
            }
            if !preview.notes.isEmpty {
                Text(preview.notes.joined(separator: "\n"))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.disabled)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview.plain)
    }
}

/// 对话卡片这边的浮窗：一块深色圆角板，里面是 CarryPreviewView；太长就在里面滚。挂在卡片窗口上，卡片挪动跟着走
final class CarryPreviewPanel {
    static let width: CGFloat = 330
    /// 最高这么高，再长在里面滚
    static let maxHeight: CGFloat = 420
    /// 离输入胶囊、离屏幕边多远
    static let gap: CGFloat = 8
    static let pad: CGFloat = 6

    private final class Window: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
    /// 鼠标进出这块板（进来了就先别收：要在里面滚着看）
    private final class Board: NSView {
        var onHover: ((Bool) -> Void)?
        private var area: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(a)
            area = a
        }
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    private struct Card: View {
        let preview: ComposerPreview
        let scrolls: Bool
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            Group {
                if scrolls { ScrollView(.vertical, showsIndicators: true) { CarryPreviewView(preview: preview) } }
                else { CarryPreviewView(preview: preview) }
            }
            .padding(CarryPreviewPanel.pad)
            .frame(width: CarryPreviewPanel.width, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(shape.fill(Color(white: 0.07)))
            .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            .clipShape(shape)
            .environment(\.colorScheme, .dark)
        }
    }

    private let window: Window
    private let board = Board()
    private var host: NSHostingView<Card>?
    private(set) var preview: ComposerPreview?
    /// 鼠标进出浮窗
    var onHover: ((Bool) -> Void)?

    init() {
        window = Window(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        board.onHover = { [weak self] inside in self?.onHover?(inside) }
        window.contentView = board
    }

    var isVisible: Bool { window.isVisible }
    /// 浮窗占的地方（屏幕坐标，左下原点）；没开着是 nil
    var frame: NSRect? { window.isVisible ? window.frame : nil }

    /// 这份预览不滚的话要多高
    static func naturalHeight(_ p: ComposerPreview) -> CGFloat {
        let probe = NSHostingController(rootView: CarryPreviewView(preview: p).padding(pad).frame(width: width, alignment: .leading)
            .environment(\.colorScheme, .dark))
        return ceil(probe.sizeThatFits(in: NSSize(width: width, height: 100_000)).height)
    }

    /// 浮窗放哪：优先贴在输入胶囊上方、对着那个小标签；上面放不下整块而下面更宽敞就放下方；左右不出屏幕。
    /// anchor：小标签；capsule：整个输入胶囊；screen：能用的那块屏幕。都是屏幕坐标（左下原点）。返回位置和要不要在里面滚
    static func place(natural: CGFloat, anchor: NSRect, capsule: NSRect, screen: NSRect) -> (frame: NSRect, scrolls: Bool) {
        let above = screen.maxY - gap - (capsule.maxY + gap), below = (capsule.minY - gap) - (screen.minY + gap)
        let up = natural <= above || above >= below
        let room = max(80, min(maxHeight, up ? above : below))
        let h = min(natural, room)
        let x = min(max(anchor.midX - width / 2, screen.minX + gap), screen.maxX - gap - width)
        let y = up ? capsule.maxY + gap : capsule.minY - gap - h
        return (NSRect(x: x, y: y, width: width, height: h), natural > room)
    }

    /// 摆出来（已经开着就换内容 / 挪位置）。parent：卡片的窗口
    func show(_ p: ComposerPreview, anchor: NSRect, capsule: NSRect, parent: NSWindow) {
        let screen = (parent.screen ?? NSScreen.screens.first { $0.frame.intersects(capsule) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let spot = Self.place(natural: Self.naturalHeight(p), anchor: anchor, capsule: capsule, screen: screen)
        let card = Card(preview: p, scrolls: spot.scrolls)
        if let host { host.rootView = card } else {
            let h = NSHostingView(rootView: card)
            h.autoresizingMask = [.width, .height]
            h.frame = board.bounds
            board.addSubview(h)
            host = h
        }
        preview = p
        window.setFrame(spot.frame, display: true)
        if window.parent !== parent {
            window.parent?.removeChildWindow(window)
            window.level = parent.level
            parent.addChildWindow(window, ordered: .above)
        }
        window.orderFront(nil)
        window.invalidateShadow()
    }

    /// 把这块板离屏画成图（演示 / 自测看样子用）。height 不给就是不滚时的高度
    static func image(_ p: ComposerPreview, height: CGFloat? = nil) -> NSBitmapImageRep? {
        let natural = naturalHeight(p), h = height ?? natural
        let view = NSHostingView(rootView: Card(preview: p, scrolls: natural > h))
        view.frame = NSRect(x: 0, y: 0, width: width, height: h)
        let w = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.backgroundColor = .clear
        w.contentView = view
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func hide() {
        guard window.isVisible || window.parent != nil else { return }
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
        preview = nil
    }
}
