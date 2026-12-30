// ComposerInput.swift — 字条的输入框：NSTextView，和句子里的小标签（附件字符）
import Cocoa
import SwiftUI

final class ComposerTextView: NSTextView {
    /// ⌘V 先问一句是不是图片 / 文件（是就收成附件）
    var onPaste: (() -> Bool)?
    /// 输入法正在组字的内容变了（这时 textDidChange 不一定来）
    var onMarked: (() -> Void)?

    /// 选中的那一段写成纯文字（小标签换成〔…〕）
    var plain: ((NSRange) -> String)?
    /// 点了一下句子里的小标签（它的编号）
    var onTokenClick: ((Int) -> Void)?
    /// 鼠标停在哪个小标签上（nil = 挪开了）
    var onTokenHover: ((Int?) -> Void)?
    private var hoverArea: NSTrackingArea?
    private var hovered: Int?

    /// 这一点（输入框自己的坐标）上的小标签
    func token(at p: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell else { return }
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
            let box = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: origin.x, dy: origin.y)
            if box.contains(p) {
                found = cell.id
                stop.pointee = true
            }
        }
        return found
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        // 字条停着（不是 key）时也要知道鼠标在哪
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }

    private func hover(_ event: NSEvent) {
        let id = token(at: convert(event.locationInWindow, from: nil))
        if id != nil { NSCursor.pointingHand.set() }   // 小标签点得动：不是打字的那个光标
        guard id != hovered else { return }
        hovered = id
        onTokenHover?(id)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === hoverArea, hovered != nil else { return }
        hovered = nil
        onTokenHover?(nil)
    }

    /// 按在小标签上：松手时还在它上面 = 点了它一下（不选中它、不把它拖走）；别处照常
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 1, let id = token(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard e.type == .leftMouseUp else { continue }
            if token(at: convert(e.locationInWindow, from: nil)) == id { onTokenClick?(id) }
            break
        }
    }

    /// 只读纯文字进来（粘贴、拖进来的带格式的字都按纯文字收）
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func paste(_ sender: Any?) {
        if onPaste?() == true { return }
        // 对象字符不收（别处复制来的小标签在这里只是个空位）
        guard let s = NSPasteboard.general.string(forType: .string)?.replacingOccurrences(of: "\u{FFFC}", with: ""), !s.isEmpty else { return }
        insertText(s, replacementRange: selectedRange())
    }

    override func copy(_ sender: Any?) { writeSelection() }

    override func cut(_ sender: Any?) {
        if writeSelection() { delete(sender) }
    }

    @discardableResult
    private func writeSelection() -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plain?(range) ?? (string as NSString).substring(with: range), forType: .string)
        return true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarked?()
    }

    override func unmarkText() {
        super.unmarkText()
        onMarked?()
    }
}

/// 句子里的小标签：带上的一样东西（另外指的一处、一张图、一个文件），在输入框里占一个字符的位置。
/// 样子和上面那排的标签一样（图标 + 字），矮一点，放得进 20pt 的行高里；点一下看它带了什么
final class ComposerTokenCell: NSTextAttachmentCell {
    let id: Int
    /// 上面写的字（NSCell 自己有个 title，不用它）
    var label: String
    /// 应用图标；没有就画 symbol
    var icon: NSImage?
    var symbol: String
    /// 还在看（「正在看这里…」）：淡一些
    var dim: Bool

    static let height: CGFloat = 18
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    /// 字最宽这么多，再长截掉（点一下能看全）
    private static let maxTitle: CGFloat = 150
    /// 和两边的字隔开一点
    private static let margin: CGFloat = 2
    private static let iconSide: CGFloat = 13

    init(id: Int, label: String, icon: NSImage?, symbol: String, dim: Bool) {
        self.id = id
        self.label = label
        self.icon = icon
        self.symbol = symbol
        self.dim = dim
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("ComposerTokenCell 不从归档里来") }

    /// NSCell 默认的复制是按位拷贝，Swift 的存储属性经不起：自己重新建一个
    override func copy(with zone: NSZone? = nil) -> Any {
        ComposerTokenCell(id: id, label: label, icon: icon, symbol: symbol, dim: dim)
    }

    private var titleWidth: CGFloat {
        min(ceil((label as NSString).size(withAttributes: [.font: Self.font]).width), Self.maxTitle)
    }

    override func cellSize() -> NSSize {
        NSSize(width: Self.margin * 2 + 6 + Self.iconSide + 4 + titleWidth + 7, height: Self.height)
    }

    /// 往基线下面沉一点：和旁边 15pt 的字上下居中
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -4) }

    override func wantsToTrackMouse() -> Bool { true }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        let pill = frame.insetBy(dx: Self.margin, dy: 0)
        NSColor.white.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        let box = NSRect(x: pill.minX + 6, y: pill.midY - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        if let icon {
            icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: dim ? 0.5 : 1, respectFlipped: true,
                      hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(dim ? 0.45 : 0.75)]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let size = glyph.size
                let k = min(1, box.width / max(size.width, 1), box.height / max(size.height, 1))
                let r = NSRect(x: box.midX - size.width * k / 2, y: box.midY - size.height * k / 2, width: size.width * k, height: size.height * k)
                glyph.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.white.withAlphaComponent(dim ? 0.5 : 0.9),
                                                    .paragraphStyle: style]
        let h = ceil(Self.font.ascender - Self.font.descender)
        let line = NSRect(x: box.maxX + 4, y: pill.midY - h / 2, width: titleWidth + 1, height: h)
        (label as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    /// 画成一张图（状态图里用，和输入框里画出来的是同一份）
    func rendered() -> NSImage {
        NSImage(size: cellSize(), flipped: true) { [self] rect in
            draw(withFrame: rect, in: nil)
            return true
        }
    }
}

struct ComposerTextHost: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { scroll }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

/// 字条的输入框和里面的小标签：打字、换字、插 / 去小标签、写成纯文字、量高度。带着哪些东西在 ComposerCarry，按了键怎么办由字条定
final class ComposerInput: NSObject, NSTextViewDelegate {
    let textView = ComposerTextView()
    let scroll = NSScrollView()
    private let model: ComposerViewModel
    private var syncing = false

    /// 现在带着哪些东西
    var carry: () -> ComposerCarry = { ComposerCarry() }
    var onScreen: () -> Bool = { false }
    /// 输入框里现在有哪些小标签（每次字变了都报一遍）
    var onTokens: (Set<Int>) -> Void = { _ in }
    /// 用户改了字
    var onTyped: () -> Void = {}
    /// 编辑命令（回车、Esc、Tab、↑↓、退格）：返回 true = 已经办了
    var onCommand: (Selector) -> Bool = { _ in false }
    /// ⌘V：剪贴板里是图片 / 文件就收成附件，返回 true
    var onPaste: () -> Bool = { false }
    var onTokenClick: (Int) -> Void = { _ in }
    /// 鼠标停在哪个小标签上（nil = 挪开了）
    var onTokenHover: (Int?) -> Void = { _ in }

    init(model: ComposerViewModel) {
        self.model = model
        super.init()
        configureText()
    }

    /// 光标在哪（CG）；没有窗口、量不出来是 nil
    var caret: CGPoint? {
        guard textView.window != nil else { return nil }
        let caret = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        guard caret.origin.x.isFinite, caret.origin.y.isFinite, caret != .zero else { return nil }
        return ScreenGeometry.toCG(NSPoint(x: caret.minX + 12, y: caret.midY))
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool { onCommand(sel) }

    // MARK: 句子里的小标签

    /// 输入框里的小标签，按出现的先后
    func tokens() -> [(id: Int, range: NSRange, cell: ComposerTokenCell)] {
        guard let storage = textView.textStorage else { return [] }
        var out: [(id: Int, range: NSRange, cell: ComposerTokenCell)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell else { return }
            out.append((cell.id, NSRange(location: range.location, length: 1), cell))
        }
        return out
    }

    /// 在光标处插上这一样的小标签（选中了一段就替换掉；输入法正在组的字先上屏）。能撤销
    /// 返回 false = 没有这一样
    @discardableResult
    func insertToken(_ id: Int) -> Bool {
        guard let look = carry().look(id), let storage = textView.textStorage else { return false }
        if textView.hasMarkedText() {
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ComposerTokenCell(id: id, label: look.title, icon: look.bundleID.flatMap(ComposerIcons.app), symbol: look.symbol, dim: look.dim)
        let piece = NSMutableAttributedString(attachment: attachment)
        piece.addAttributes(ComposerMetrics.textAttributes, range: NSRange(location: 0, length: piece.length))
        var range = textView.selectedRange()
        if range.location == NSNotFound || NSMaxRange(range) > storage.length { range = NSRange(location: storage.length, length: 0) }
        if textView.isEditable, textView.shouldChangeText(in: range, replacementString: piece.string) {
            storage.replaceCharacters(in: range, with: piece)
            textView.didChangeText()
        } else {
            storage.replaceCharacters(in: range, with: piece)
            textChanged(typed: false)
        }
        textView.setSelectedRange(NSRange(location: range.location + piece.length, length: 0))
        textView.typingAttributes = ComposerMetrics.textAttributes
        textView.scrollRangeToVisible(textView.selectedRange())
        return true
    }

    /// 这一样没了（没取到东西）：句子里的小标签去掉
    func removeToken(_ id: Int) {
        guard let storage = textView.textStorage, let t = tokens().first(where: { $0.id == id }) else { return }
        storage.replaceCharacters(in: t.range, with: "")
        textChanged(typed: false)
    }

    /// 这一样的内容变了（场景取到了）：小标签上的字、图标跟着换
    func refreshToken(_ id: Int) {
        guard let storage = textView.textStorage, let look = carry().look(id), let t = tokens().first(where: { $0.id == id }) else { return }
        t.cell.label = look.title
        t.cell.icon = look.bundleID.flatMap(ComposerIcons.app)
        t.cell.symbol = look.symbol
        t.cell.dim = look.dim
        storage.edited(.editedAttributes, range: t.range, changeInLength: 0)   // 宽度变了：重新排版
        textView.needsDisplay = true
        measure()
    }

    /// 字变了之后对一遍：不认识的对象字符去掉（从别处粘进来的、小标签被拖动弄丢了的、对应的东西已经没了的），
    /// 再看哪些小标签还在 —— 被删掉的那一样就不算带着了
    private func syncTokens() {
        guard !syncing, let storage = textView.textStorage else { return }
        syncing = true
        defer { syncing = false }
        if !textView.hasMarkedText() {
            let known = carry().inlineIDs
            let text = storage.string as NSString
            var seen = Set<Int>()
            var strays: [NSRange] = []
            for i in 0..<text.length where text.character(at: i) == 0xFFFC {
                let cell = (storage.attribute(.attachment, at: i, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell
                if let cell, known.contains(cell.id), seen.insert(cell.id).inserted { continue }
                strays.append(NSRange(location: i, length: 1))
            }
            for r in strays.reversed() { storage.replaceCharacters(in: r, with: "") }
        }
        onTokens(Set(tokens().map(\.id)))
    }

    /// 输入框里的话（range：只要这一段），小标签换成〔第 2 处：…〕〔附件 1：…〕—— 编号和发出去的各处、附件的先后对得上
    func plainText(in range: NSRange? = nil) -> String {
        guard let storage = textView.textStorage else { return textView.string }
        let whole = NSRange(location: 0, length: storage.length)
        let range = range.map { NSIntersectionRange($0, whole) } ?? whole
        let text = storage.string as NSString
        let now = carry()
        var out = ""
        var at = range.location
        for t in tokens() where NSLocationInRange(t.range.location, range) {
            out += text.substring(with: NSRange(location: at, length: t.range.location - at))
            out += now.mention(t.id) ?? ""
            at = NSMaxRange(t.range)
        }
        out += text.substring(with: NSRange(location: at, length: NSMaxRange(range) - at))
        return out.replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// 打的字（不算小标签）
    var bareText: String {
        textView.string.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 小标签不当文件拖出去
    func textView(_ view: NSTextView, draggedCell cell: NSTextAttachmentCellProtocol, in rect: NSRect, event: NSEvent, at charIndex: Int) {}

    // MARK: 字

    private func configureText() {
        let m = ComposerMetrics.self
        textView.delegate = self
        textView.isRichText = true   // 句子里的小标签是附件字符；能读进来的只有纯文字（ComposerTextView.readablePasteboardTypes）
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = m.font
        textView.textColor = m.textNSColor
        textView.insertionPointColor = .white
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.minSize = NSSize(width: 0, height: m.lineHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.defaultParagraphStyle = m.paragraph
        textView.typingAttributes = m.textAttributes
        textView.appearance = NSAppearance(named: .darkAqua)
        textView.onPaste = { [weak self] in self?.onPaste() ?? false }
        textView.plain = { [weak self] range in self?.plainText(in: range) ?? "" }
        textView.onMarked = { [weak self] in self?.textChanged(typed: false) }
        textView.onTokenClick = { [weak self] id in self?.onTokenClick(id) }
        textView.onTokenHover = { [weak self] id in self?.onTokenHover(id) }
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak self] _ in
            self?.measure()
        }
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.appearance = NSAppearance(named: .darkAqua)
    }

    /// 程序换字。keepTokens：新的字里的对象字符按先后对应原来的小标签，留在原位（说话时已打的那段带着小标签）
    func setText(_ s: String, keepTokens: Bool = false) {
        guard textView.string != s else { textChanged(typed: false); return }
        guard keepTokens, s.contains("\u{FFFC}"), let storage = textView.textStorage else {
            textView.string = s
            textReplaced()
            return
        }
        var old = tokens().compactMap { storage.attribute(.attachment, at: $0.range.location, effectiveRange: nil) as? NSTextAttachment }
        let attrs = ComposerMetrics.textAttributes
        let out = NSMutableAttributedString()
        for (i, part) in s.components(separatedBy: "\u{FFFC}").enumerated() {
            if i > 0, !old.isEmpty {
                let piece = NSMutableAttributedString(attachment: old.removeFirst())
                piece.addAttributes(attrs, range: NSRange(location: 0, length: piece.length))
                out.append(piece)
            }
            out.append(NSAttributedString(string: part, attributes: attrs))
        }
        storage.setAttributedString(out)
        textReplaced()
    }

    /// 换上一段带着小标签的字（拿回没发的草稿）
    func setRich(_ rich: NSAttributedString) {
        textView.textStorage?.setAttributedString(rich)
        textReplaced()
    }

    private func textReplaced() {
        textView.undoManager?.removeAllActions()   // 程序换的字不进撤销记录（否则 ⌘Z 会把上一张字条的修改撤到这张上）
        textView.typingAttributes = ComposerMetrics.textAttributes
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        textChanged(typed: false)
    }

    func textDidChange(_ notification: Notification) { textChanged(typed: true) }

    private func textChanged(typed: Bool) {
        syncTokens()
        let marked = textView.hasMarkedText()
        let has = !textView.string.isEmpty || marked
        if has != model.hasText { model.hasText = has }
        // 能发出：打了字，或者带了图 / 文件（只带了一处、一个字没打的不行）
        let send = marked || !bareText.isEmpty || !carry().liveFiles.isEmpty
        if send != model.canSend { model.canSend = send }
        measure()
        guard typed else { return }
        onTyped()
    }

    /// 字有几行 → 输入框多高（1~6 行，再多在框里滚）
    private func measure() {
        // 还没排版（宽度是 0）时量出来的行数不对：等 frame 变了再量
        guard let lm = textView.layoutManager, let tc = textView.textContainer, textView.bounds.width > 40 else { return }
        lm.ensureLayout(for: tc)
        let h = ComposerPlacement.textHeight(lines: Int((lm.usedRect(for: tc).height / ComposerMetrics.lineHeight).rounded()))
        guard h != model.textHeight else { return }
        if onScreen() && model.shown { withAnimation(ComposerAnim.resize) { model.textHeight = h } }
        else { withTransaction(ComposerWindow.still) { model.textHeight = h } }
    }
}
