// AgentFolder.swift — 卡片夹的视图（卡片栏的另一种样子；摆什么见 AgentFolderModel.swift）
//
// - 住在卡片栏那个窗口里（AgentRail 在 folder 模式下只放它，两列滚动区空着），是并排的两块玻璃：
//   清单 304 宽，紧挨着对话那一列；点一行，清单外侧隔 8pt 多出一块 328 宽的详情（那张卡），清单在屏幕上的位置不动。
//   两块各按自己的内容定高、顶边对齐，不往对话那一列的高度上拉（试过拉到输入条的底：对话长的时候拉出一大片空的）。
// - 清单：顶上三格「计划 / 现状 / 已完成」（只有一张卡、别的都没有时不摆），下面一组组的行（图标 + 标题 + 小字标记 + 一句话）。
//   行多了清单自己滚。
// - 阅读区：顶上一行小字（这张在哪一栏）+ 关闭，下面是那张卡本身（AICardView，去掉自己的玻璃：chromeless），
//   按钮、换语气、画布都照常；卡片比阅读区高就自己滚。
// - 只管画和报告：点了哪一格、哪一行、关闭，都转成 AgentFolderEvent 交给 AgentRail 再报给外壳。
import Cocoa
import QuartzCore

enum AgentFolderEvent {
    case tab(AgentFolderTab)
    case pick(id: String)
    case close
}

/// 卡片夹这一刻要显示什么
struct AgentFolderModel {
    var list = AgentFolderList()
    /// 阅读区里读的那张（nil = 没点开）
    var reading: AgentRailEntry?
    /// 阅读区顶上那行小字：「现状」「已完成 · 只能看」
    var caption = ""
    /// 对话那一列的高度（现在不用：两块各按自己的内容定高）
    var floor: CGFloat = 0
    var isEmpty: Bool { list.isEmpty }
}

/// 两块并排的玻璃：清单一块、点开的那张卡一块（中间留 8pt 的缝，各按自己的内容定高，顶边对齐）。
/// 这个视图自己不画东西、空白处不接点击（缝里和矮的那块下面点得穿）
final class AgentFolderView: AgentShellFlipped {
    static let listWidth: CGFloat = 304
    static let readWidth: CGFloat = 328
    /// 清单和详情两块之间的缝
    static let gap: CGFloat = 8
    static let rowHeight: CGFloat = 54
    static let groupHeight: CGFloat = 30
    static let tabsHeight: CGFloat = 52
    static let tallyHeight: CGFloat = 26
    static let barHeight: CGFloat = 40
    static let padBottom: CGFloat = 8

    var onEvent: ((AgentFolderEvent) -> Void)?
    /// 卡片夹在对话那一列的哪边：清单总是挨着对话，详情在更外面
    var side: AgentRail.Side = .left { didSet { if side != oldValue { needsLayout = true } } }

    /// 清单那一块 / 详情那一块（各是一块玻璃）
    let listBlock = AIGlassBlock()
    let readBlock = AIGlassBlock()
    private let tabs = AgentFolderTabsView()
    private let listScroll = AgentRailScrollView()
    private let listDoc = AgentShellFlipped()
    private let caption = AgentShellText()
    private let closeTap = AgentShellTap(label: "收起这张卡")
    private let readScroll = AgentRailScrollView()
    private let readDoc = AgentShellFlipped()
    private var rowViews: [AgentFolderRowView] = []
    private var pieces: [(view: NSView, height: CGFloat)] = []
    private(set) var list = AgentFolderList()
    private(set) var readingID: String?
    private(set) var card: AICardView?
    private var readFresh = false
    /// 卡片下面的标注（AgentRail 做好、接好事件的）：各是一块，排在详情那一块下面；没点开卡时排在清单下面
    private(set) var notes: [AgentCardNoteBlock] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        for b in [listBlock, readBlock] {
            b.insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            addSubview(b)
        }
        listBlock.contentView.addSubview(tabs)
        tabs.onPick = { [weak self] t in self?.onEvent?(.tab(t)) }
        for (s, d) in [(listScroll, listDoc), (readScroll, readDoc)] {
            s.drawsBackground = false
            s.contentView.drawsBackground = false
            s.borderType = .noBorder
            s.hasVerticalScroller = false
            s.hasHorizontalScroller = false
            s.horizontalScrollElasticity = .none
            s.verticalScrollElasticity = .automatic
            s.documentView = d
        }
        listBlock.contentView.addSubview(listScroll)
        readBlock.contentView.addSubview(caption)
        let x = AgentShellImage(symbol: "xmark", size: 10.5, weight: .semibold, color: AgentShellStyle.t2)
        x.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        closeTap.addSubview(x)
        closeTap.layer?.cornerRadius = 14
        closeTap.onPress = { [weak self] in self?.onEvent?(.close) }
        readBlock.contentView.addSubview(closeTap)
        readBlock.contentView.addSubview(readScroll)
        readBlock.isHidden = true
        listBlock.setAccessibilityElement(false)
        listBlock.setAccessibilityRole(.group)
        listBlock.setAccessibilityLabel("卡片清单")
        readBlock.setAccessibilityElement(false)
        readBlock.setAccessibilityRole(.group)
        readBlock.setAccessibilityLabel("点开的卡片")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentFolderView.listWidth, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 自己不接点击：缝里、矮的那块下面的空白点得穿到底下的应用
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }

    // MARK: 内容

    /// 点开着一张卡
    var isReading: Bool { card != nil }
    /// 两块加起来多宽
    var wantedWidth: CGFloat { Self.listWidth + (isReading ? Self.gap + Self.readWidth : 0) }
    /// 清单自己要多高（顶上三格 + 各行）
    var listHeight: CGFloat {
        (list.showsTabs ? Self.tabsHeight : 8) + pieces.reduce(0) { $0 + $1.height } + Self.padBottom
    }
    /// 详情自己要多高（顶上那行 + 卡片）
    var readHeight: CGFloat { card.map { Self.barHeight + $0.height(forWidth: Self.readWidth) + Self.padBottom } ?? 0 }
    /// 标注那几块加起来多高（每块上面隔一条缝）
    var notesHeight: CGFloat {
        let w = isReading ? Self.readWidth : Self.listWidth
        return notes.reduce(0) { $0 + Self.gap + ceil($1.fittingHeight(forWidth: w)) }
    }
    /// 两列里高的那列：各按自己的内容，不往对话那一列的高度上拉（对话很长时拉出来一大片空的）；标注排在详情（没点开时是清单）下面
    var wantedHeight: CGFloat {
        isReading ? max(listHeight, readHeight + notesHeight) : listHeight + notesHeight
    }

    /// card：点开的那张卡的视图（AgentRail 做好、接好事件的；nil = 没点开）
    func update(_ m: AgentFolderModel, card v: AICardView?, notes ns: [AgentCardNoteBlock] = []) {
        for old in notes where !ns.contains(where: { $0 === old }) && old.superview === self { old.removeFromSuperview() }
        for n in ns where n.superview !== self { addSubview(n) }
        notes = ns
        if m.list != list || rowViews.isEmpty && !m.list.groups.isEmpty {
            list = m.list
            rebuildList()
        }
        caption.text = AgentShellStyle.text(m.caption, AgentShellStyle.font(12), AgentShellStyle.t3)
        if v !== card {
            if let old = card, old.superview === readDoc { old.removeFromSuperview() }
            card = v
            if let v {
                readDoc.addSubview(v)
                readScroll.contentView.scroll(to: .zero)
                readFresh = true
            }
        }
        readingID = m.reading?.id
        readBlock.isHidden = card == nil
        needsLayout = true
    }

    private func rebuildList() {
        tabs.isHidden = !list.showsTabs
        if list.showsTabs { tabs.update(list) }
        for p in pieces { p.view.removeFromSuperview() }
        pieces = []
        rowViews = []
        func add(_ v: NSView, _ h: CGFloat) {
            listDoc.addSubview(v)
            pieces.append((v, h))
        }
        if let t = list.tally {
            add(AgentFolderCaption(t, font: AgentShellStyle.font(12), color: AgentShellStyle.t3), Self.tallyHeight)
        }
        for g in list.groups {
            if let t = g.title {
                add(AgentFolderCaption(t, font: AgentShellStyle.font(11.5, .semibold), color: AgentShellStyle.t3, bottom: true), Self.groupHeight)
            }
            for r in g.rows {
                let v = AgentFolderRowView(r)
                if r.openable { v.onPress = { [weak self] in self?.onEvent?(.pick(id: r.id)) } }
                rowViews.append(v)
                add(v, Self.rowHeight)
            }
        }
        if let e = list.emptyLine {
            let c = AgentFolderCaption(e, font: AgentShellStyle.font(12.5), color: AgentShellStyle.t3, wraps: true)
            add(c, c.height(forWidth: Self.listWidth))
        }
    }

    // MARK: 位置

    override func layout() {
        super.layout()
        let b = bounds
        let lw = Self.listWidth
        // 清单挨着对话那一列：卡片夹在左边时清单在右，在右边时清单在左。各按自己的内容定高（放不下时到能用的高度为止，自己滚）
        let listX = side == .left ? b.width - lw : 0
        // 标注排在详情下面（没点开卡时排在清单下面）：上面那块放不下时先让它矮一些、自己滚，标注整块留着
        let noteW = card == nil ? lw : Self.readWidth
        let noteHs = notes.map { ceil($0.fittingHeight(forWidth: noteW)) }
        let notesH = noteHs.reduce(0) { $0 + Self.gap + $1 }
        func placeNotes(x: CGFloat, below y0: CGFloat) {
            var y = y0
            for (n, h) in zip(notes, noteHs) {
                y += Self.gap
                n.frame = NSRect(x: x, y: y, width: noteW, height: h)
                y += h
            }
        }
        let lh = card == nil ? max(min(listHeight, 80), min(listHeight, b.height - notesH)) : min(listHeight, b.height)
        listBlock.frame = NSRect(x: listX, y: 0, width: lw, height: lh)
        let top: CGFloat = list.showsTabs ? Self.tabsHeight : 8
        tabs.frame = NSRect(x: 0, y: 0, width: lw, height: Self.tabsHeight)
        listScroll.frame = NSRect(x: 0, y: top, width: lw, height: max(0, lh - top))
        var y: CGFloat = 0
        for p in pieces {
            p.view.frame = NSRect(x: 0, y: y, width: lw, height: p.height)
            y += p.height
        }
        listDoc.frame = NSRect(x: 0, y: 0, width: lw, height: max(y + Self.padBottom, listScroll.frame.height))
        guard let card else { placeNotes(x: listX, below: lh); return }
        let rw = Self.readWidth
        let readX = side == .left ? 0 : lw + Self.gap
        let rh = max(min(readHeight, 80), min(readHeight, b.height - notesH))
        placeNotes(x: readX, below: rh)
        readBlock.frame = NSRect(x: readX, y: 0, width: rw, height: rh)
        let cs = caption.naturalSize
        caption.frame = NSRect(x: 16, y: floor((Self.barHeight - cs.height) / 2) + 2, width: min(cs.width, rw - 60), height: cs.height)
        closeTap.frame = NSRect(x: rw - 8 - 28, y: 8, width: 28, height: 28)
        readScroll.frame = NSRect(x: 0, y: Self.barHeight, width: rw, height: max(0, rh - Self.barHeight))
        let ch = card.height(forWidth: rw)
        card.frame = NSRect(x: 0, y: 0, width: rw, height: ch)
        readDoc.frame = NSRect(x: 0, y: 0, width: rw, height: max(ch + Self.padBottom, readScroll.frame.height))
        if readFresh {
            readFresh = false
            if window != nil { AgentShellStyle.appear(readBlock) }
        }
    }

    // MARK: 给外壳 / 测试看的

    /// 看得见的那几块在窗口里的位置（卡片栏报给外壳：算不算点在卡片上、随航触摸转给谁）
    var blockRects: [NSRect] {
        ([listBlock] + (card == nil ? [] : [readBlock]) + notes as [NSView]).filter { $0.frame.height > 1 }.map { $0.convert($0.bounds, to: nil) }
    }
    /// 某一行的视图
    func rowView(_ id: String) -> AgentFolderRowView? { rowViews.first { $0.row.id == id } }
    var rowIDs: [String] { rowViews.map(\.row.id) }
    func tabView(_ t: AgentFolderTab) -> AgentShellTap? { tabs.tap(t) }
    var closeButton: AgentShellTap { closeTap }
    var captionText: String { caption.text.string }
    /// 清单那一块 / 详情那一块在屏幕上的位置（CG；没在窗口里时 nil）
    var listRectCG: CGRect? { window.map { ScreenGeometry.toCG($0.convertToScreen(listBlock.convert(listBlock.bounds, to: nil))) } }
    var readRectCG: CGRect? {
        guard let w = window, card != nil else { return nil }
        return ScreenGeometry.toCG(w.convertToScreen(readBlock.convert(readBlock.bounds, to: nil)))
    }
    func rowRectCG(_ id: String) -> CGRect? {
        guard let w = window, let v = rowView(id) else { return nil }
        return ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
    }
}

// MARK: - 顶上三格

final class AgentFolderTabsView: AgentShellFlipped {
    var onPick: ((AgentFolderTab) -> Void)?
    private let well = AgentShellFlipped()
    private var cells: [(tab: AgentFolderTab, tap: AgentShellTap, text: AgentShellText, dot: AgentShellFlipped)] = []

    init() {
        super.init(frame: .zero)
        well.wantsLayer = true
        well.layer?.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
        well.layer?.cornerRadius = 12
        well.layer?.cornerCurve = .continuous
        addSubview(well)
        for t in AgentFolderTab.allCases {
            let tap = AgentShellTap(label: t.title)
            tap.hoverColor = nil
            tap.pressColor = NSColor(white: 1, alpha: 0.1)
            tap.layer?.cornerRadius = 9
            tap.onPress = { [weak self] in self?.onPick?(t) }
            let text = AgentShellText()
            tap.addSubview(text)
            let dot = AgentShellFlipped()
            dot.wantsLayer = true
            dot.layer?.backgroundColor = AgentShellStyle.rgb(0x8fc0ff).cgColor
            dot.layer?.cornerRadius = 2.5
            tap.addSubview(dot)
            well.addSubview(tap)
            cells.append((t, tap, text, dot))
        }
        setAccessibilityElement(false)
        setAccessibilityRole(.tabGroup)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func tap(_ t: AgentFolderTab) -> AgentShellTap? { cells.first { $0.tab == t }?.tap }

    func update(_ l: AgentFolderList) {
        for c in cells {
            let on = c.tab == l.tab
            let n = l.count(c.tab)
            // 是 0 的那一格变淡，位置不挪
            let main = on ? AgentShellStyle.t1 : NSColor(white: 1, alpha: n == 0 ? 0.3 : 0.5)
            let s = NSMutableAttributedString(attributedString: AgentShellStyle.text(c.tab.title + " ", AgentShellStyle.font(13, .semibold), main))
            s.append(AgentShellStyle.text("\(n)", .monospacedDigitSystemFont(ofSize: 13, weight: .semibold), main.withAlphaComponent(main.alphaComponent * 0.6)))
            c.text.text = s
            c.tap.baseColor = on ? NSColor(white: 1, alpha: 0.13) : .clear
            c.dot.isHidden = !l.dots.contains(c.tab)
            c.tap.setAccessibilityLabel("\(c.tab.title)，\(n) 件" + (l.dots.contains(c.tab) ? "，有新的" : ""))
            c.tap.setAccessibilitySelected(on)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 3
        for c in cells {
            let ts = c.text.naturalSize
            let dotW: CGFloat = c.dot.isHidden ? 0 : 10
            let w = ceil(ts.width) + 24 + dotW
            c.tap.frame = NSRect(x: x, y: 3, width: w, height: 30)
            c.text.frame = NSRect(x: 12, y: floor((30 - ts.height) / 2), width: ceil(ts.width), height: ts.height)
            c.dot.frame = NSRect(x: 12 + ceil(ts.width) + 5, y: 12.5, width: 5, height: 5)
            x += w
        }
        well.frame = NSRect(x: 12, y: 10, width: x + 3, height: 36)
    }
}

// MARK: - 一行小字（组名、计划那句、空着时那句）

final class AgentFolderCaption: AgentShellFlipped {
    private let label: AgentShellText
    private let bottom: Bool

    /// bottom：字贴着底（组名：上面留空）；否则竖着居中
    init(_ s: String, font: NSFont, color: NSColor, bottom: Bool = false, wraps: Bool = false) {
        label = AgentShellText(AgentShellStyle.text(s, font, color, wrap: wraps, lineHeight: 1.5), wraps: wraps)
        self.bottom = bottom
        super.init(frame: .zero)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var text: String { label.text.string }
    func height(forWidth w: CGFloat) -> CGFloat { label.size(w - 36).height + 20 }

    override func layout() {
        super.layout()
        let s = label.size(bounds.width - 36)
        let y = label.wraps ? 8 : bottom ? bounds.height - s.height - 5 : floor((bounds.height - s.height) / 2)
        label.frame = NSRect(x: 18, y: y, width: s.width, height: s.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 清单里的一行

final class AgentFolderRowView: AgentShellFlipped {
    let row: AgentFolderRow
    var onPress: (() -> Void)? { didSet { tap.onPress = onPress } }
    private let tap: AgentShellTap
    private let lead: NSView
    private let title = AgentShellText()
    private let gist = AgentShellText()

    init(_ r: AgentFolderRow) {
        row = r
        tap = AgentShellTap(label: r.title)
        lead = Self.leadView(r.lead)
        super.init(frame: .zero)
        tap.layer?.cornerRadius = 12
        tap.pressScale = 0.985
        tap.baseColor = r.selected ? NSColor(white: 1, alpha: 0.09) : .clear
        addSubview(tap)
        tap.addSubview(lead)
        let t = NSMutableAttributedString()
        if r.gone {
            t.append(NSAttributedString(string: AgentShellStyle.oneLine(r.title), attributes: [
                .font: AgentShellStyle.font(14, .semibold), .foregroundColor: AgentShellStyle.t3,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: NSColor(white: 1, alpha: 0.35)]))
        } else {
            t.append(AgentShellStyle.text(r.title, AgentShellStyle.font(14, .semibold), AgentShellStyle.t1))
        }
        let blue = AgentShellStyle.rgb(0x8fc0ff)
        for m in r.marks {
            switch m {
            case .version(let n): t.append(AgentShellStyle.text("  第 \(n) 版", AgentShellStyle.font(11.5, .medium), AgentShellStyle.t3))
            case .fresh(let s): t.append(AgentShellStyle.text("  ● ", AgentShellStyle.font(6), blue)); t.append(AgentShellStyle.text(s, AgentShellStyle.font(11.5, .medium), blue))
            case .working(let s): t.append(AgentShellStyle.text("  " + s, AgentShellStyle.font(11.5, .medium), blue))
            case .plain(let s): t.append(AgentShellStyle.text("  " + s, AgentShellStyle.font(11.5, .medium), AgentShellStyle.t3))
            }
        }
        // 整行是一段：放不下时从尾巴截（标题在前，先保标题）
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        t.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: t.length))
        title.text = t
        gist.text = AgentShellStyle.text(r.gist, AgentShellStyle.font(12.5), r.amber ? AgentShellStyle.amber : r.gone ? AgentShellStyle.t3 : AgentShellStyle.t2)
        tap.addSubview(title)
        tap.addSubview(gist)
        var label = r.title
        for m in r.marks {
            switch m {
            case .version(let n): label += "，第 \(n) 版"
            case .fresh(let s), .working(let s), .plain(let s): label += "，" + s
            }
        }
        tap.setAccessibilityLabel(label + (r.gist.isEmpty ? "" : "：" + r.gist))
        tap.setAccessibilitySelected(r.selected)
        if !r.openable {
            // 还没出卡片的：不是按钮，只是一行字
            tap.setAccessibilityRole(.staticText)
            tap.setAccessibilityValue(label + (r.gist.isEmpty ? "" : "：" + r.gist))
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var titleText: String { title.text.string }
    var gistText: String { gist.text.string }
    var isSelected: Bool { row.selected }
    /// 点一下（测试用）
    func press() { onPress?() }

    private static func leadView(_ l: AgentFolderRow.Lead) -> NSView {
        let box = AgentShellFlipped(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        func center(_ v: NSView, _ side: CGFloat) { v.frame = NSRect(x: (24 - side) / 2, y: (24 - side) / 2, width: side, height: side); box.addSubview(v) }
        func symbol(_ name: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .medium) {
            let v = AgentShellImage(symbol: name, size: size, weight: weight, color: color)
            v.frame = box.bounds
            box.addSubview(v)
        }
        func ring(_ color: NSColor, dot: Bool) {
            let v = AgentShellFlipped()
            v.wantsLayer = true
            v.layer?.borderWidth = 1.5
            v.layer?.borderColor = color.cgColor
            v.layer?.cornerRadius = 7.5
            center(v, 15)
            if dot {
                let d = AgentShellFlipped(frame: NSRect(x: 5, y: 5, width: 5, height: 5))
                d.wantsLayer = true
                d.layer?.backgroundColor = AgentShellStyle.amber.cgColor
                d.layer?.cornerRadius = 2.5
                v.addSubview(d)
            }
        }
        switch l {
        case .icon(let name, let type):
            if let n = name, n.contains("."), NSImage(systemSymbolName: n, accessibilityDescription: nil) == nil, let app = AgentShellStyle.appIcon(n) {
                let v = NSImageView(frame: .zero)
                v.image = app
                v.imageScaling = .scaleProportionallyUpOrDown
                center(v, 20)
            } else {
                let n = name.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 } ?? Self.symbol(for: type)
                symbol(n, 15, NSColor(white: 1, alpha: 0.5))
            }
        case .spinner: center(AgentShellSpinner(side: 14), 14)
        case .ring: ring(NSColor(white: 1, alpha: 0.28), dot: false)
        case .waiting: ring(AgentShellStyle.amber.withAlphaComponent(0.8), dot: true)
        case .check(let green): symbol("checkmark", 11.5, green ? AgentShellStyle.green : AgentShellStyle.t2, .bold)
        case .minus: symbol("minus", 11.5, AgentShellStyle.t2, .bold)
        case .undo: symbol("arrow.uturn.backward", 11.5, AgentShellStyle.t3, .semibold)
        }
        return box
    }

    /// 卡片没写图标时按种类给一个
    static func symbol(for t: AICardType) -> String {
        switch t {
        case .event: return "calendar"
        case .object: return "doc"
        case .list: return "list.bullet"
        case .metric: return "chart.line.uptrend.xyaxis"
        case .draft: return "square.and.pencil"
        case .choice: return "arrow.triangle.branch"
        case .confirm: return "checkmark.shield"
        case .diff: return "plusminus"
        case .view: return "chart.bar.xaxis"
        }
    }

    override func layout() {
        super.layout()
        let b = bounds
        tap.frame = NSRect(x: 6, y: 1, width: b.width - 12, height: b.height - 2)
        lead.frame = NSRect(x: 12, y: floor((tap.bounds.height - 24) / 2), width: 24, height: 24)
        let tx: CGFloat = 48, tw = max(10, tap.bounds.width - tx - 12)
        let ts = title.size(tw)
        if row.gist.isEmpty {
            title.frame = NSRect(x: tx, y: floor((tap.bounds.height - ts.height) / 2), width: tw, height: ts.height)
            gist.frame = .zero
        } else {
            let gs = gist.size(tw)
            let h = ts.height + 2 + gs.height
            let y = floor((tap.bounds.height - h) / 2)
            title.frame = NSRect(x: tx, y: y, width: tw, height: ts.height)
            gist.frame = NSRect(x: tx, y: y + ts.height + 2, width: tw, height: gs.height)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 不能点的行（计划里还没出卡片的）不接点击：落到玻璃上
        row.openable ? super.hitTest(point) : (super.hitTest(point) == nil ? nil : self)
    }
}
