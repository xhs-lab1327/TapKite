// MenuChoice.swift — 菜单里点了不收起的选项行
//
// 系统菜单的一行点了就收起整个菜单，没有公开的开关；只有带自绘视图的行，点击交给视图自己处理，菜单留着。
// 菜单栏菜单里带勾的选项（AI 后端、模型、推理强度、唤起后、各项开关）用这种行：点一下就改、勾当场挪过去、
// 跟着变的字（「回答问题：模型 · 推理强度」那样的）当场换掉，菜单不收，可以接着改别的。
// 打开窗口、打开对话、复制这些「做一件事」的行还是系统的行，点了照旧收起。
//
// 自绘的行夹在系统的行中间，得和它们一模一样。下面的尺寸是在 macOS 27 上从系统菜单的视图里量出来的
// （Tests/MenuChoiceTests 的 live 那一步真开一个菜单逐项核对）：
//   · 一行高 24，带小字的 36；选中的底色左右各缩 5、圆角 7、用强调色
//   · 勾是系统符号 checkmark（13pt、粗体、小号，13×11），左边 12，竖直居中
//   · 字的文本框左边 28、里面再让 2；标题 13pt 菜单字体，小字 11pt、次要颜色；右边留 14；选中时字、小字、勾都是白的
// 更早的系统菜单长得不一样、没量过：那上面不换，照旧是系统的行、点了收起（MenuChoice.supported）。
//
// 还有一处要对齐：这版系统只有菜单里出现过打勾的项才留出勾那一栏，一直没有的话系统的行整体左移 14。
// 自绘的行总是按「有勾那一栏」画，所以有选项行的菜单都先让系统把这一栏留出来（reserveStateColumn）——
// 不然全都没勾的时候（比如把「启用全局手势」关了），自绘的行会比上下的行靠右一截。
// （系统还有个毛病：自绘的行排在菜单第一项时，它算菜单宽度会漏掉勾那一栏的 14，后面系统的行右边就少 14 的空。
//  现在有选项行的菜单第一项都是系统的行或分组标题，要么整个菜单全是选项行，碰不到；以后往菜单最前面放选项行要留意。）
import AppKit

enum MenuChoice {
    /// 量过尺寸的系统才换成自绘的行
    static var supported: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    static let rowHeight: CGFloat = 24
    static let subtitleRowHeight: CGFloat = 36
    static let highlightInset: CGFloat = 5
    static let highlightRadius: CGFloat = 7
    static let checkX: CGFloat = 12
    static let checkSize = NSSize(width: 13, height: 11)
    /// 文本框的左边；字从 textX + textPad 起
    static let textX: CGFloat = 28
    static let textPad: CGFloat = 2
    static let trailing: CGFloat = 14
    /// 带小字时文本框上下各让多少（单行的是 (24 - 16) / 2 = 4）
    static let subtitleInset: CGFloat = 3

    static var titleFont: NSFont { NSFont.menuFont(ofSize: 0) }
    static var subtitleFont: NSFont { NSFont.systemFont(ofSize: 11) }
    static var checkImage: NSImage? {
        NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .bold, scale: .small))
    }

    /// 把一项换成点了不收起的行。点下去时调 onPick（这一项自己当参数：行不抓着它，免得互相拽住）
    static func keepOpen(_ item: NSMenuItem, onPick: @escaping (NSMenuItem) -> Void) {
        guard supported else { return }
        item.view = MenuChoiceRow(item: item, onPick: onPick)
    }

    /// 这一项的字 / 小字 / 勾变了之后调一下：行按新的重新量宽、重画
    static func refit(_ item: NSMenuItem) { (item.view as? MenuChoiceRow)?.refit() }

    static func subtitle(_ item: NSMenuItem) -> String? {
        if #available(macOS 14.4, *) { return item.subtitle.flatMap { $0.isEmpty ? nil : $0 } }
        return nil
    }

    /// 让系统给这个菜单留出勾那一栏（留过就一直留着，清空重建也在）。只在有选项行的菜单上做
    static func reserveStateColumn(_ menu: NSMenu) {
        let probe = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        probe.state = .on
        menu.addItem(probe)
        _ = menu.size
        menu.removeItem(probe)
    }

    /// 整棵菜单里，凡是有选项行的那一层都留出勾那一栏
    static func settle(_ menu: NSMenu, alreadyReserved: Bool = false) {
        if !alreadyReserved, menu.items.contains(where: { $0.view is MenuChoiceRow }) { reserveStateColumn(menu) }
        for i in menu.items { if let s = i.submenu { settle(s) } }
    }

    /// 菜单开着的时候按新的内容更新它：行数和每行的种类都没变的就地改字、改勾（开着的下一级菜单不动、鼠标底下那一行不跳），
    /// 变了的那一层整层换掉。fresh 是照现在的设置重新建的一份，用完就不要了
    static func reconcile(_ live: NSMenu, _ fresh: NSMenu) {
        let a = live.items, b = fresh.items
        guard a.count == b.count, zip(a, b).allSatisfy({ sameKind($0, $1) }) else {
            // 这一层原来就有选项行的话，勾那一栏早留好了：开着的菜单里不再塞一项又拿掉
            let reserved = a.contains { $0.view is MenuChoiceRow }
            live.removeAllItems()
            for i in b { fresh.removeItem(i); live.addItem(i) }
            settle(live, alreadyReserved: reserved)
            return
        }
        for (x, y) in zip(a, b) {
            if x.title != y.title { x.title = y.title }
            if x.state != y.state { x.state = y.state }
            if x.isEnabled != y.isEnabled { x.isEnabled = y.isEnabled }
            if x.toolTip != y.toolTip { x.toolTip = y.toolTip }
            if x.image !== y.image { x.image = y.image }
            x.representedObject = y.representedObject
            if #available(macOS 14.4, *), x.subtitle != y.subtitle { x.subtitle = y.subtitle }
            refit(x)
            if let s = x.submenu, let t = y.submenu { reconcile(s, t) }
        }
    }

    private static func sameKind(_ x: NSMenuItem, _ y: NSMenuItem) -> Bool {
        return x.isSectionHeader == y.isSectionHeader && x.isSeparatorItem == y.isSeparatorItem && (x.submenu == nil) == (y.submenu == nil)
            && x.action == y.action && (x.view is MenuChoiceRow) == (y.view is MenuChoiceRow)
            && (x.view == nil) == (y.view == nil)
    }
}

/// 一行选项：勾、标题、可选的小字，画得和系统的行一样；点下去不收菜单
final class MenuChoiceRow: NSView {
    private weak var item: NSMenuItem?
    private let onPick: (NSMenuItem) -> Void
    /// 测试里强行当成选中的样子画（真的选中由菜单定，改不了）
    var forceHighlight: Bool?

    init(item: NSMenuItem, onPick: @escaping (NSMenuItem) -> Void) {
        self.item = item
        self.onPick = onPick
        super.init(frame: .zero)
        autoresizingMask = [.width]
        refit()
    }
    required init?(coder: NSCoder) { fatalError("不从 nib 里来") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var highlighted: Bool { forceHighlight ?? (item?.isHighlighted ?? false) }

    /// 画的字：标题一行，有小字的再一行
    private func text(highlighted: Bool) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let front = highlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor
        let s = NSMutableAttributedString(string: item?.title ?? "",
                                          attributes: [.font: MenuChoice.titleFont, .foregroundColor: front, .paragraphStyle: para])
        if let sub = item.flatMap(MenuChoice.subtitle) {
            // 选中时系统把小字也画成和标题一样的白（量过），不压暗
            let dim = highlighted ? NSColor.selectedMenuItemTextColor : NSColor.secondaryLabelColor
            s.append(NSAttributedString(string: "\n" + sub, attributes: [.font: MenuChoice.subtitleFont, .foregroundColor: dim, .paragraphStyle: para]))
        }
        return s
    }

    /// 这一行自己要多宽（菜单取各行里最宽的）、多高
    var wanted: NSSize {
        var widest: CGFloat = 0
        let lines = [(item?.title ?? "", MenuChoice.titleFont)] + (item.flatMap(MenuChoice.subtitle).map { [($0, MenuChoice.subtitleFont)] } ?? [])
        for (line, font) in lines { widest = max(widest, (line as NSString).size(withAttributes: [.font: font]).width) }
        let h = lines.count > 1 ? MenuChoice.subtitleRowHeight : MenuChoice.rowHeight
        return NSSize(width: MenuChoice.textX + ceil(widest + 2 * MenuChoice.textPad) + MenuChoice.trailing, height: h)
    }

    func refit() {
        let fit = wanted
        // 已经在开着的菜单里：宽度归菜单管，只在自己要得更宽 / 高度变了的时候改
        if frame.height != fit.height || frame.width < fit.width { setFrameSize(NSSize(width: max(frame.width, fit.width), height: fit.height)) }
        setAccessibilityLabel(item?.title)
        needsDisplay = true
    }

    /// 勾和字各画在哪（翻转坐标：y 从上往下）
    var checkRect: NSRect {
        let s = MenuChoice.checkSize
        return NSRect(x: MenuChoice.checkX, y: ceil((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }
    var textRect: NSRect {
        let inset = bounds.height > MenuChoice.rowHeight ? MenuChoice.subtitleInset : (MenuChoice.rowHeight - 16) / 2
        return NSRect(x: MenuChoice.textX + MenuChoice.textPad, y: inset,
                      width: max(0, bounds.width - MenuChoice.textX - MenuChoice.trailing - 2 * MenuChoice.textPad),
                      height: bounds.height - 2 * inset)
    }

    override func draw(_ dirty: NSRect) {
        let lit = highlighted
        if lit {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: MenuChoice.highlightInset, dy: 0),
                         xRadius: MenuChoice.highlightRadius, yRadius: MenuChoice.highlightRadius).fill()
        }
        if item?.state == .on, let check = MenuChoice.checkImage {
            let tint = lit ? NSColor.selectedMenuItemTextColor : NSColor.labelColor
            let r = checkRect
            // 符号图是模板：先画形状，再用颜色盖住形状里的部分
            let tinted = NSImage(size: r.size, flipped: false) { box in
                check.draw(in: box)
                tint.set()
                box.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        text(highlighted: lit).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// 点下去不做事，松手还在这一行上才算（和系统的行一样，按住挪开就不算）
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        pick()
    }

    func pick() {
        guard let item, item.isEnabled else { return }
        onPick(item)
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }
    override func accessibilityPerformPress() -> Bool { pick(); return true }
}
