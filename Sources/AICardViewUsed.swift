// AICardViewUsed.swift — 卡片栏底下「用过的 · N」（一行写什么见 AICardViewRules.swift 的 AIUsedItem）
import Cocoa

/// 「用过的」里的一行：✓ + 标题 + 那一行字 + 箭头（点开看原卡）；撤回了的不能点
final class AIUsedRowView: NSView {
    static let height: CGFloat = 32
    var onPress: (() -> Void)? { didSet { tap.onPress = item.dropped == nil ? onPress : nil } }
    let item: AIUsedItem
    /// 原卡正点开着：箭头朝上
    var isOpen = false { didSet { if isOpen != oldValue { chevron?.image = AIC.symbol(isOpen ? "chevron.up" : "chevron.down", 11, .semibold) } } }

    private let tap: AICTap
    private let lead: NSView
    private let title: AICText
    private let staleTag: AICBadge?
    private let line: AICText
    private let chevron: AICImage?

    override var isFlipped: Bool { true }

    init(item: AIUsedItem) {
        self.item = item
        let dropped = item.dropped != nil
        tap = AICTap(label: dropped ? nil : item.title)
        if dropped {
            lead = AICBadge("撤回了", .outline)
        } else {
            let c = AICFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = (item.ignored || item.ended ? NSColor(white: 1, alpha: 0.1) : AIC.green.withAlphaComponent(0.16)).cgColor
            let ck = item.ignored ? AICImage(symbol: "minus", size: 8.5, weight: .bold, color: AIC.t2)
                : AICImage(symbol: "checkmark", size: 8.5, weight: .bold, color: item.ended ? AIC.t2 : AIC.green)
            ck.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
            c.addSubview(ck)
            lead = c
        }
        title = AICText(dropped ? AIC.text(item.title, AIC.font(12.5, .medium), AIC.t2, strike: NSColor(white: 1, alpha: 0.4))
                                : AIC.text(item.title, AIC.font(12.5, .medium), item.ended ? AIC.t2 : AIC.t1))
        staleTag = item.stale && !dropped ? AICBadge("已过时", .outline) : nil
        let text = item.dropped ?? item.line ?? (item.stale ? "后来有更正" : "用过了")
        line = AICText(AIC.text(text, AIC.font(12.5), AIC.t3))
        chevron = dropped ? nil : AICImage(symbol: "chevron.down", size: 11, weight: .semibold, color: AIC.t3)
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: Self.height))
        tap.layer?.cornerRadius = 12
        tap.hoverColor = NSColor(white: 1, alpha: 0.05)
        tap.pressColor = NSColor(white: 1, alpha: 0.09)
        if !dropped { tap.setAccessibilityValue(line.text.string) }
        addSubview(tap)
        tap.addSubview(lead)
        tap.addSubview(title)
        if let staleTag { tap.addSubview(staleTag) }
        tap.addSubview(line)
        if let chevron { tap.addSubview(chevron) }
        if dropped {
            tap.setAccessibilityElement(true)
            tap.setAccessibilityRole(.staticText)
            tap.setAccessibilityValue("撤回了 \(item.title) \(text)")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 绿一下（飞进来落地；减弱动态效果时代替飞的动画）
    func flashGreen() {
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = AIC.green.withAlphaComponent(0.22).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = AIMotion.flashRow
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        AIMotion.layer(tap)?.add(a, forKey: "flash")
    }

    override func layout() {
        super.layout()
        tap.frame = bounds
        let H = bounds.height, w = bounds.width
        var x: CGFloat = 8
        if let b = lead as? AICBadge {
            b.frame = NSRect(x: x, y: AIC.px((H - b.height) / 2), width: b.preferredWidth, height: b.height)
            x += b.preferredWidth + 9
        } else {
            lead.frame = NSRect(x: x, y: AIC.px((H - 18) / 2), width: 18, height: 18)
            x += 18 + 9
        }
        let right = chevron == nil ? w - 8 : w - 8 - 15 - 9
        chevron?.frame = NSRect(x: w - 8 - 15, y: AIC.px((H - 15) / 2), width: 15, height: 15)
        let ts = title.size(max(40, (w - 16) * 0.48))
        title.frame = NSRect(x: x, y: AIC.px((H - ts.height) / 2), width: ts.width, height: ts.height)
        x += ts.width + 9
        if let staleTag {
            staleTag.frame = NSRect(x: x - 2, y: AIC.px((H - staleTag.height) / 2), width: staleTag.preferredWidth, height: staleTag.height)
            x += staleTag.preferredWidth + 7
        }
        let ls = line.size(max(0, right - x))
        line.frame = NSRect(x: x, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        line.isHidden = right - x < 16
    }
}

/// 卡片栏底下的「用过的 · N」：一次性的卡用完收成一行
final class AIUsedSectionView: AIGlassBlock {
    var width: CGFloat {
        didSet { if width != oldValue { invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    /// 点一行：看原卡（只读）
    var onOpen: ((String) -> Void)?
    /// 正点开看原卡的那一行
    var openID: String? { didSet { rows.forEach { $0.isOpen = $0.item.id == openID } } }
    private(set) var items: [AIUsedItem] = []

    private let head = AICText()
    private var rows: [AIUsedRowView] = []

    init(width: CGFloat = 380) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        contentView.addSubview(head)
        measureContent = { [weak self] w in self?.layoutRows(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("用过的")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(items: [AIUsedItem]) {
        guard items != self.items || head.text.length == 0 else { return }
        self.items = items
        rows.forEach { $0.removeFromSuperview() }
        head.text = AIC.text("用过的 · \(items.count)", AIC.font(11.5), AIC.t3)
        rows = items.map { it in
            let r = AIUsedRowView(item: it)
            r.isOpen = it.id == openID
            r.onPress = { [weak self] in self?.onOpen?(it.id) }
            contentView.addSubview(r)
            return r
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: fittingHeight(forWidth: width)) }
    override var fittingSize: NSSize { intrinsicContentSize }

    override func layoutContent() { _ = layoutRows(contentView.bounds.width) }

    /// 某一行在本块坐标里的位置（飞进来的落点）
    func rowRect(for id: String) -> NSRect? {
        guard let r = rows.first(where: { $0.item.id == id }) else { return nil }
        return convert(r.frame, from: contentView)
    }

    /// 那一行绿一下
    func flashRow(_ id: String) { rows.first { $0.item.id == id }?.flashGreen() }

    private func layoutRows(_ w: CGFloat) -> CGFloat {
        let hs = head.naturalSize
        head.frame = NSRect(x: 8, y: 2, width: min(hs.width, w - 16), height: hs.height)
        var y = 2 + hs.height + 3
        for r in rows {
            r.frame = NSRect(x: 0, y: y, width: w, height: AIUsedRowView.height)
            y += AIUsedRowView.height
        }
        return y
    }
}
