// AgentInputCapsule.swift — 对话卡片中间一列最下面的输入胶囊
import Cocoa
import QuartzCore

fileprivate typealias S = AgentShellStyle

// MARK: - 输入胶囊：输入框 + 右端一个钮（空着是麦克风，有字是 ↑，运行中是 ■）；字多了折行、胶囊跟着长高（最多 6 行，再多在框里滚动）
// 话筒左边是「＋」和「指一处」（和字条上的一样）。带上的东西（指的地方、截的图、贴的图片和文件）是插在句子里光标处的小标签
//（AgentCapsuleToken，和字条一样：位置就是你说到它的地方，删掉 = 不带，发出时换成〔第 2 处：…〕〔附件 1：…〕）；
// 标注、「修改这句」是输入框上面一排小标签（放不下折行）

final class AgentInputCapsule: AIGlassBlock, TouchHoldProxy, MouseHoldProxy, NSTextFieldDelegate {
    typealias Mode = AgentCapsuleMode

    /// 输入框上面的一个小标签。key：点 ✕ 时报回去的名字
    struct Chip: Equatable {
        var key: String
        var text: String
        var symbol: String? = nil
        var closeLabel = "去掉"
        /// 鼠标停上去看到的（带的是什么）
        var tip: String? = nil
        /// 淡一些（「正在看这里…」）
        var dim = false
    }

    let field = AgentInputField()
    let morph = AnswerIconButton(symbol: "mic.fill", label: "语音追问", pointSize: 15)
    /// 「＋」：指一处、截一块屏幕（系统菜单，右边标着快捷键）
    let add = AnswerIconButton(symbol: "plus", label: "带上别的", pointSize: 13)
    /// 「指一处」：最常用，单独摆出来少点一下
    let pick = AnswerIconButton(symbol: CarryTools.pickSymbol, label: CarryTools.pickTitle, pointSize: 13)
    private(set) var chips: [Chip] = []
    private(set) var chipViews: [AgentCapsuleChip] = []
    private(set) var mode: Mode = .mic

    var onSubmit: ((String) -> Void)?
    var onMorphTap: ((Mode) -> Void)?
    var onVoiceHold: ((Bool) -> Void)? { didSet { morph.onHold = onVoiceHold } }
    var onVoiceHoldCancel: (() -> Void)? { didSet { morph.onHoldCancel = onVoiceHoldCancel } }
    var onVoiceHoldOutside: ((Bool) -> Void)? { didSet { morph.onHoldOutside = onVoiceHoldOutside } }
    /// 点了某个小标签的 ✕（参数是它的 key）
    var onChipClose: ((String) -> Void)?
    var onTextChange: (() -> Void)?
    /// 点了「指一处」（按钮或「＋」里那一行）：没在指就开始，正在指就不指了
    var onPick: (() -> Void)?
    /// 「＋」里的「截一块屏幕」
    var onShot: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 24
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.font
        field.textColor = S.t1
        // 一行放不下就折行、胶囊跟着长高（最多 maxLines 行，再多在框里跟着光标滚动）；回车发送，⇧回车（和 ⌥回车）换行
        field.usesSingleLineMode = false
        field.cell?.isScrollable = false
        field.cell?.wraps = true
        field.cell?.lineBreakMode = .byWordWrapping
        field.cell?.truncatesLastVisibleLine = true
        field.maximumNumberOfLines = 0
        field.target = self
        field.action = #selector(submit)
        field.delegate = self
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        field.setAccessibilityLabel("追问输入框")
        // 句子里要放小标签（附件字符）：输入框收带格式的字。别处粘进来的格式、图片在 tidy 里去掉
        field.allowsEditingTextAttributes = true
        field.importsGraphics = true
        field.onEdit = { [weak self] in self?.tokens.edited() }
        tokens.onRewrite = { [weak self] in
            guard let self else { return }
            self.lastMeasure = nil
            self.needsLayout = true
            self.field.needsDisplay = true
        }
        field.tokenAt = { [weak self] point in self?.token(at: point) }
        field.onTokenClick = { [weak self] id in self?.onTokenClick?(id) }
        field.onChange = { [weak self] in
            guard let self, !self.tokens.quiet else { return }
            self.tokens.remember()
            self.needsLayout = true        // 输入框马上按新的行数排（胶囊等卡片重排时再跟着长高）
            self.onTextChange?()
        }
        contentView.addSubview(field)
        measureContent = { [weak self] w in self?.preferredHeight(forWidth: w) ?? AgentShellMetrics.capsule }

        morph.layer?.cornerRadius = 18
        morph.onTap = { [weak self] in
            guard let self else { return }
            self.onMorphTap?(self.mode)
        }
        contentView.addSubview(morph)
        for b in [add, pick] {
            b.layer?.cornerRadius = AgentCapsuleLayout.toolSide / 2
            b.baseTint = S.t2
            b.onColor = S.t1
            contentView.addSubview(b)
        }
        add.onTap = { [weak self] in self?.showAddMenu() }
        pick.onTap = { [weak self] in self?.onPick?() }
        setTools(shown: true, full: false, picking: false, busy: true)      // 外壳接上以后才亮
        setMode(.mic, running: false, stopping: false)
        setPlaceholder("接着问，或按住说话")

        // 随航触摸点按输入框：让卡片成为 key 并聚焦（鼠标点击由 NSTextField 自己处理，buttonMask = 0 不拦截鼠标）
        let touchFocus = NSClickGestureRecognizer(target: self, action: #selector(touchFocus(_:)))
        touchFocus.allowedTouchTypes = [.direct]
        touchFocus.buttonMask = 0
        addGestureRecognizer(touchFocus)
        // 随航触摸长按胶囊 = 按住说话（松开发送，滑出胶囊再松手取消）；全屏层转来的长按见 TouchHoldProxy
        let press = NSPressGestureRecognizer(target: self, action: #selector(fieldPressed(_:)))
        press.minimumPressDuration = 0.45
        press.allowableMovement = 20
        press.allowedTouchTypes = [.direct]
        press.buttonMask = 0   // 这个只认随航触摸；鼠标 / 触控板见下面那个
        addGestureRecognizer(press)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("输入")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 48)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 打的字（句子里的小标签不算）
    var text: String { field.stringValue.replacingOccurrences(of: "\u{FFFC}", with: "") }
    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: 句子里的小标签（带上的东西）

    private lazy var tokens = AgentCapsuleTokens(field: field)
    private var tokenArea: NSTrackingArea?
    /// 用户在输入框里删掉了（或剪走了）小标签：外壳据此不带那一样
    var onTokensChange: (() -> Void)? { didSet { tokens.onTokensChange = onTokensChange } }
    /// 鼠标停到了哪个小标签上（nil = 挪开了）。只在换了一个时报
    var onTokenHover: ((Int?) -> Void)? { didSet { tokens.onTokenHover = onTokenHover } }
    /// 点了一下哪个小标签
    var onTokenClick: ((Int) -> Void)?

    /// 输入框是否正在编辑（字段编辑器是第一响应者）
    var isEditingText: Bool { tokens.isEditing }
    /// 输入框里现在的内容，连小标签（改之前那句时先存着，改完放回来）
    var draft: NSAttributedString { tokens.draft }
    /// 句子里现在有哪几个小标签（按先后）
    var tokenIDs: [Int] { tokens.ids }
    /// 句子里各个小标签上写的字（按先后；测试、无障碍用）
    var tokenLabels: [String] { tokens.labels }
    func tokenRects() -> [(id: Int, rect: NSRect)] { tokens.rects() }
    /// 这个小标签占的地方（窗口坐标）；句子里没有它是 nil
    func tokenRect(_ id: Int) -> NSRect? { tokenRects().first { $0.id == id }?.rect }
    /// 窗口里这一点落在哪个小标签上
    func token(at windowPoint: NSPoint) -> Int? { tokens.token(at: windowPoint) }
    func insertToken(id: Int, label: String, symbol: String, dim: Bool) { tokens.insert(id: id, label: label, symbol: symbol, dim: dim) }
    func updateToken(id: Int, label: String, symbol: String, dim: Bool) { tokens.update(id: id, label: label, symbol: symbol, dim: dim) }
    func removeToken(_ id: Int) { tokens.remove(id) }
    /// 输入框里的话，小标签换成 mention 给的那段字（给 nil 的去掉）
    func text(mention: (Int) -> String?) -> String { tokens.text(mention: mention) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tokenArea { removeTrackingArea(tokenArea) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["tokens": true])
        addTrackingArea(a)
        tokenArea = a
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        tokens.hover(token(at: event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === tokenArea { tokens.hover(nil) }
    }

    func setPlaceholder(_ p: String) {
        field.placeholderAttributedString = NSAttributedString(string: p, attributes: [.foregroundColor: S.t3, .font: NSFont.systemFont(ofSize: 13.5)])
    }

    /// 输入框上面那排小标签：「修改这句」「重说这句」、「✎ 标注 2 张：A、B」（写了标注的卡）、带上的东西（一样一个）；空 = 没有这一排
    func setChips(_ new: [Chip]) {
        guard new != chips else { return }
        chips = new
        while chipViews.count > new.count { chipViews.removeLast().removeFromSuperview() }
        for (i, c) in new.enumerated() {
            if i < chipViews.count { chipViews[i].update(c) }
            else {
                let v = AgentCapsuleChip(c)
                contentView.addSubview(v)
                chipViews.append(v)
            }
            chipViews[i].close.onPress = { [weak self] in self?.onChipClose?(c.key) }
        }
        needsLayout = true
    }

    // MARK: 「＋」和「指一处」

    private(set) var toolsShown = true
    private var toolsFull = false
    static let fullHelp = "已经带满了"

    /// shown：摆不摆这两个钮（改之前那句时不摆）；full：带满了（变淡，点了没用）；picking：正在指（「指一处」亮着，再点一下不指了）；
    /// busy：这会儿带不了（正在听）
    func setTools(shown: Bool, full: Bool, picking: Bool, busy: Bool, fullHelp: String = AgentInputCapsule.fullHelp) {
        if shown != toolsShown {
            toolsShown = shown
            lastMeasure = nil
            needsLayout = true
        }
        toolsFull = full
        add.isHidden = !shown
        pick.isHidden = !shown
        let look = AgentCapsuleTools(full: full, picking: picking, busy: busy, fullHelp: fullHelp)
        add.dimmed = look.addDimmed
        pick.dimmed = look.pickDimmed
        pick.isOn = picking
        add.toolTip = look.addHelp
        pick.toolTip = look.pickHelp
        pick.setAccessibilityLabel(look.pickLabel)
    }

    /// 「＋」里的两行（和字条的一样；系统菜单，快捷键标在右边）+ 一句说明
    func addMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func row(_ title: String, _ detail: String, _ symbol: String, _ key: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.command, .shift]
            item.target = self
            if #available(macOS 14.4, *) { item.subtitle = detail } else { item.toolTip = detail }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        row(CarryTools.pickTitle, CarryTools.pickDetail, CarryTools.pickSymbol, "p", #selector(menuPick))
        row(CarryTools.shotTitle, CarryTools.shotDetail, CarryTools.shotSymbol, "s", #selector(menuShot))
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "⌘V 贴图片或文件", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        return menu
    }

    private func showAddMenu() {
        guard !toolsFull else { return }
        // 等这次点击处理完再弹：菜单开着时这里是停住的
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, !self.add.isHidden else { return }
            self.addMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: self.add.bounds.maxY + 6), in: self.add)
        }
    }

    @objc private func menuPick() { onPick?() }
    @objc private func menuShot() { onShot?() }

    /// 新带上的东西落在哪（窗口坐标）：光标处（小标签就插在那儿；光球往这儿飞）。没在编辑就是输入框里字的末尾
    var carryLanding: NSPoint {
        if let tv = tokens.editor, let w = window {
            let r = tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil)
            if r.origin.x.isFinite, r.origin.y.isFinite, r != .zero { return w.convertPoint(fromScreen: NSPoint(x: r.minX, y: r.midY)) }
        }
        let used = Self.measureCell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width
        let x = field.frame.minX + min(max(8, used), max(8, field.frame.width - 8))
        return contentView.convert(NSPoint(x: x, y: field.frame.maxY - Self.lineHeight / 2), to: nil)
    }

    func setMode(_ m: Mode, running: Bool, stopping: Bool, canSubmit: Bool = true) {
        mode = m
        let look = AgentCapsuleButton(m, running: running, stopping: stopping, canSubmit: canSubmit)
        morph.setSymbol(look.symbol, pointSize: look.pointSize)
        morph.fill = look.solid ? .white : NSColor(white: 1, alpha: 0.09)
        morph.baseTint = look.solid ? S.ink : S.t1
        morph.setAccessibilityLabel(look.label)
        morph.toolTip = look.help
        morph.dimmed = look.dimmed
        morph.setPulsing(look.pulsing)
    }

    /// keepCaret：已经在这个输入框里打字的，光标留在原处（指一处时：小标签要插在说到它的那个位置）
    func focus(keepCaret: Bool = false) {
        if keepCaret, isEditingText { window?.makeKey(); return }
        window?.makeKey()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// 换输入框里的字：光标放到末尾（正在编辑时字段编辑器会全选新文字）。句子里的小标签也没了（外壳会把还带着的补回来）
    func setText(_ text: String) {
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    /// 整个换成存着的那份（连小标签）
    func setDraft(_ d: NSAttributedString) {
        tokens.setDraft(d)
        lastMeasure = nil
        needsLayout = true
        onTextChange?()
    }

    /// 没打字也能发（贴了附件时）
    var allowsEmptySubmit = false

    @objc private func submit() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || allowsEmptySubmit else { return }
        // 和点发送共用外壳的提交检查。正在接回时保留输入框内的完整原文。
        onSubmit?(t)
    }

    /// ⇧回车换行（字段编辑器默认把它当回车、直接发出去）；正在打拼音时回车归输入法，到不了这里
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.shift) == true else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    @objc private func touchFocus(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        let p = g.location(in: self)
        if onControl(convert(p, to: contentView)) { return }
        focus()
    }

    @objc private func fieldPressed(_ g: NSPressGestureRecognizer) {
        guard let w = window else { return }
        let sp = ScreenGeometry.toCG(w.convertPoint(toScreen: g.location(in: nil)))
        switch g.state {
        case .began: morph.touchHoldBegan(anchor: self)
        case .changed: morph.touchHoldMoved(toScreen: sp)
        case .ended, .cancelled, .failed: morph.touchHoldEnded(atScreen: sp)
        default: break
        }
    }

    // MARK: 鼠标 / 触控板按住输入框不动 = 按住说话（窗口先压着按下，见 AnswerWindow；点一下、拖动选字照旧）

    func acceptsMouseHold(at windowPoint: NSPoint) -> Bool {
        guard morph.supportsTouchHold else { return false }
        let p = contentView.convert(windowPoint, from: nil)
        guard contentView.bounds.contains(p) else { return false }
        return !onControl(p)
    }

    /// 这一点（contentView 里）落在右端的钮、「＋」「指一处」或某个小标签上
    private func onControl(_ p: NSPoint) -> Bool {
        if morph.frame.contains(p) { return true }
        if toolsShown, add.frame.contains(p) || pick.frame.contains(p) { return true }
        return chipViews.contains { $0.frame.contains(p) }
    }
    func mouseHoldBegan() { morph.touchHoldBegan(anchor: self) }
    func mouseHoldMoved(toScreen p: CGPoint) { morph.touchHoldMoved(toScreen: p) }
    func mouseHoldEnded(atScreen p: CGPoint) { morph.touchHoldEnded(atScreen: p) }

    /// 长按胶囊（输入框那块，不在右端的钮上）= 按住右端的钮说话
    func touchHoldTarget(for hit: NSView) -> (button: AnswerIconButton, anchor: NSView)? {
        guard morph.supportsTouchHold, hit === self || hit.isDescendant(of: self),
              !hit.isDescendant(of: add), !hit.isDescendant(of: pick), !chipViews.contains(where: { hit.isDescendant(of: $0) }) else { return nil }
        return (morph, self)
    }

    // MARK: 折行、长高

    /// 最多露出几行，再多在框里滚动（光标在哪滚到哪）
    static let maxLines = 6
    private static let font = AgentCapsuleTokens.font
    /// 量字高用的（和输入框一样的字体、折行方式）
    private static let measureCell: NSTextFieldCell = {
        let c = NSTextFieldCell(textCell: "")
        c.font = font
        c.isBordered = false
        c.isBezeled = false
        c.drawsBackground = false
        c.usesSingleLineMode = false
        c.isScrollable = false
        c.wraps = true
        c.lineBreakMode = .byWordWrapping
        return c
    }()
    private static func measure(_ text: String, width: CGFloat) -> CGFloat {
        measure(NSAttributedString(string: text, attributes: [.font: font]), width: width)
    }
    /// 带着小标签的也量得准（标签有自己的宽度）
    private static func measure(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        // 空的按一行算；末尾是换行的（⇧回车 / ⌥回车）补个空格，最后那一空行也算上
        let s = NSMutableAttributedString(attributedString: text)
        if s.length == 0 || s.string.hasSuffix("\n") { s.append(NSAttributedString(string: " ", attributes: [.font: font])) }
        measureCell.attributedStringValue = s
        return ceil(measureCell.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }
    private static let lineHeight = measure("中", width: 1000)
    private static let maxTextHeight = measure(Array(repeating: "中", count: maxLines).joined(separator: "\n"), width: 1000)
    /// 第一行的顶边（只有一行时上下居中：和原来 48pt 高的胶囊一样）
    private static let textTop = floor((AgentShellMetrics.capsule - lineHeight) / 2)

    private var lastMeasure: (text: String, width: CGFloat, height: CGFloat)?

    /// 输入框里现在的字：正在编辑时取字段编辑器里的（还没上屏的拼音也算）
    private var liveText: String { (field.currentEditor() as? NSTextView)?.string ?? field.stringValue }

    /// 输入框要的高度（不超过 maxLines 行）
    private func textHeight(width: CGFloat) -> CGFloat {
        let now = draft
        // 小标签上的字变了宽度也跟着变：一起算进有没有变
        let t = now.string + "\u{1}" + AgentCapsuleTokens.labels(in: now).joined(separator: "\u{1}")
        if let m = lastMeasure, m.text == t, m.width == width { return m.height }
        let h = min(Self.measure(now, width: width), Self.maxTextHeight)
        lastMeasure = (t, width, h)
        return h
    }

    /// 输入框左右：右边让开右端的钮和「＋」「指一处」
    private func fieldSpan(_ width: CGFloat) -> (x: CGFloat, w: CGFloat) { AgentCapsuleLayout.field(width: width, tools: toolsShown) }

    private func chipFrames(width: CGFloat) -> [NSRect] {
        let limit = AgentCapsuleLayout.chipLimit(width: width)
        return AgentCapsuleLayout.chips(chipViews.map { $0.width(limit: limit) }, width: width)
    }

    /// 有小标签时，输入框（和整个胶囊）比没有时往下多出多少
    private func chipExtra(width: CGFloat) -> CGFloat { AgentCapsuleLayout.chipExtra(chipFrames(width: width), textTop: Self.textTop) }

    private func preferredHeight(forWidth w: CGFloat) -> CGFloat {
        AgentCapsuleLayout.height(text: textHeight(width: fieldSpan(w).w), line: Self.lineHeight, row: AgentShellMetrics.capsule, chipExtra: chipExtra(width: w))
    }

    override func layoutContent() {
        let b = contentView.bounds
        let s = AgentCapsuleLayout.morphSide
        // 长高了：右端的钮贴底（和最后一行对齐），输入框贴着上面（胶囊长高时第一行不跳，新的一行从下面露出来）；只有一行、没有小标签时都上下居中
        morph.frame = NSRect(x: b.width - 6 - s, y: max(0, b.height - 6 - s), width: s, height: s)
        let t = AgentCapsuleLayout.toolSide
        pick.frame = NSRect(x: morph.frame.minX - 4 - t, y: morph.frame.midY - t / 2, width: t, height: t)
        add.frame = NSRect(x: pick.frame.minX - 2 - t, y: pick.frame.minY, width: t, height: t)
        for (v, f) in zip(chipViews, chipFrames(width: b.width)) { v.frame = f }
        let span = fieldSpan(b.width)
        field.frame = NSRect(x: span.x, y: Self.textTop + chipExtra(width: b.width), width: span.w, height: textHeight(width: span.w))
    }
}
