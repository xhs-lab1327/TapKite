// AgentCapsuleTokens.swift — 输入胶囊里句子中间的小标签（带上的东西）：插、换、删，在哪、鼠标停在 / 点在哪一个上
import Cocoa

fileprivate typealias S = AgentShellStyle

final class AgentCapsuleTokens {
    private let field: AgentInputField

    /// 用户在输入框里删掉了（或剪走了）小标签：外壳据此不带那一样
    var onTokensChange: (() -> Void)?
    /// 这里改过内容了（插标签、换字、删标签）：胶囊重新量、重新排
    var onRewrite: (() -> Void)?
    /// 自己在改（插标签、换字、整个换掉）：这时字变了不往外报
    private(set) var quiet = false
    private var lastTokens: [Int] = []
    static let font = NSFont.systemFont(ofSize: 13.5)
    private static let textAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: S.t1]

    init(field: AgentInputField) { self.field = field }

    /// 输入框是否正在编辑（字段编辑器是第一响应者）
    var isEditing: Bool {
        guard let tv = field.window?.firstResponder as? NSTextView else { return false }
        return (tv.delegate as? NSTextField) === field
    }

    /// 正在编辑时的字段编辑器
    var editor: NSTextView? { isEditing ? field.currentEditor() as? NSTextView : nil }

    /// 输入框里现在的内容，连小标签（改之前那句时先存着，改完放回来）
    var draft: NSAttributedString {
        if let s = editor?.textStorage { return NSAttributedString(attributedString: s) }
        return field.attributedStringValue
    }

    private static func tokens(in s: NSAttributedString) -> [(id: Int, at: Int, cell: AgentCapsuleToken)] {
        var out: [(id: Int, at: Int, cell: AgentCapsuleToken)] = []
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? AgentCapsuleToken else { return }
            out.append((cell.id, range.location, cell))
        }
        return out
    }

    /// 句子里现在有哪几个小标签（按先后）
    var ids: [Int] { Self.tokens(in: draft).map(\.id) }

    /// 句子里各个小标签上写的字（按先后；测试、无障碍用）
    var labels: [String] { Self.labels(in: draft) }
    static func labels(in s: NSAttributedString) -> [String] { tokens(in: s).map(\.cell.label) }

    private func piece(id: Int, label: String, symbol: String, dim: Bool) -> NSAttributedString {
        let a = NSTextAttachment()
        a.attachmentCell = AgentCapsuleToken(id: id, label: label, symbol: symbol, dim: dim)
        let p = NSMutableAttributedString(attachment: a)
        p.addAttributes(Self.textAttributes, range: NSRange(location: 0, length: p.length))
        return p
    }

    /// 字段编辑器里改了东西：先收拾，再看小标签有没有少
    func edited() {
        guard !quiet else { return }
        tidy()
        let now = ids
        if now != lastTokens {
            lastTokens = now
            onTokensChange?()
        }
    }

    /// 字变了：记下现在有哪几个，之后少了才算用户删的
    func remember() { lastTokens = ids }

    // MARK: 小标签在哪、鼠标停在 / 点在哪一个上（外壳据此出预览：这一样到底带了什么）

    /// 鼠标停到了哪个小标签上（nil = 挪开了）。只在换了一个时报
    var onTokenHover: ((Int?) -> Void)?
    private var hoveredToken: Int?

    /// 句子里各个小标签占的地方（窗口坐标）。正在编辑时问字段编辑器；没在编辑时照输入框画字的办法排一遍
    func rects() -> [(id: Int, rect: NSRect)] {
        let now = draft
        let found = Self.tokens(in: now)
        guard !found.isEmpty, field.window != nil else { return [] }
        if let tv = editor, let lm = tv.layoutManager, let tc = tv.textContainer {
            let origin = tv.textContainerOrigin
            return found.map { t in
                let g = lm.glyphRange(forCharacterRange: NSRange(location: t.at, length: 1), actualCharacterRange: nil)
                let r = lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: origin.x, dy: origin.y)
                return (t.id, tv.convert(r, to: nil))
            }
        }
        guard let cell = field.cell else { return [] }
        let box = cell.titleRect(forBounds: field.bounds)
        let storage = NSTextStorage(attributedString: now)
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: box.width, height: .greatestFiniteMagnitude))
        tc.lineFragmentPadding = 2
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        lm.ensureLayout(for: tc)
        return found.map { t in
            let g = lm.glyphRange(forCharacterRange: NSRange(location: t.at, length: 1), actualCharacterRange: nil)
            let r = lm.boundingRect(forGlyphRange: g, in: tc).offsetBy(dx: box.minX, dy: box.minY)
            return (t.id, field.convert(r, to: nil))
        }
    }

    /// 窗口里这一点落在哪个小标签上
    func token(at windowPoint: NSPoint) -> Int? { rects().first { $0.rect.contains(windowPoint) }?.id }

    func hover(_ id: Int?) {
        guard id != hoveredToken else { return }
        hoveredToken = id
        onTokenHover?(id)
    }

    // MARK: 改

    /// 改一下里面的内容：正在编辑就改字段编辑器里的（记进撤销），否则改输入框存着的。body 返回改完光标放哪（nil = 不动）
    private func rewrite(_ body: (NSMutableAttributedString, NSRange?) -> Int?) {
        quiet = true
        defer {
            quiet = false
            lastTokens = ids
            onRewrite?()
        }
        if let tv = editor, let storage = tv.textStorage {
            if tv.hasMarkedText() {      // 输入法正在组的字先上屏
                tv.unmarkText()
                tv.inputContext?.discardMarkedText()
            }
            var sel = tv.selectedRange()
            if sel.location == NSNotFound || NSMaxRange(sel) > storage.length { sel = NSRange(location: storage.length, length: 0) }
            let copy = NSMutableAttributedString(attributedString: storage)
            let caret = body(copy, sel)
            let whole = NSRange(location: 0, length: storage.length)
            if tv.shouldChangeText(in: whole, replacementString: copy.string) {
                storage.setAttributedString(copy)
                tv.didChangeText()
            } else {
                storage.setAttributedString(copy)
            }
            tv.setSelectedRange(NSRange(location: min(caret ?? min(sel.location, copy.length), copy.length), length: 0))
            tv.typingAttributes = Self.textAttributes
        } else {
            let copy = NSMutableAttributedString(attributedString: field.attributedStringValue)
            _ = body(copy, nil)
            field.attributedStringValue = copy
        }
    }

    /// 在光标处插上一个小标签（选中了一段就替换掉；没在编辑就接在最后）。已经有了就只换上面的字
    func insert(id: Int, label: String, symbol: String, dim: Bool) {
        if ids.contains(id) { update(id: id, label: label, symbol: symbol, dim: dim); return }
        let p = piece(id: id, label: label, symbol: symbol, dim: dim)
        rewrite { s, sel in
            let r = sel ?? NSRange(location: s.length, length: 0)
            s.replaceCharacters(in: r, with: p)
            return r.location + p.length
        }
    }

    /// 那一样的内容变了（场景取到了）：小标签上的字、图标跟着换。没变就不动
    func update(id: Int, label: String, symbol: String, dim: Bool) {
        let now = draft
        guard let t = Self.tokens(in: now).first(where: { $0.id == id }) else { return }
        guard t.cell.label != label || t.cell.symbol != symbol || t.cell.dim != dim else { return }
        let p = piece(id: id, label: label, symbol: symbol, dim: dim)
        rewrite { s, sel in
            s.replaceCharacters(in: NSRange(location: t.at, length: 1), with: p)
            return sel?.location
        }
    }

    func remove(_ id: Int) {
        guard let t = Self.tokens(in: draft).first(where: { $0.id == id }) else { return }
        rewrite { s, sel in
            s.deleteCharacters(in: NSRange(location: t.at, length: 1))
            return sel.map { $0.location > t.at ? $0.location - 1 : $0.location }
        }
    }

    /// 输入框里的话，小标签换成 mention 给的那段字（给 nil 的去掉）
    func text(mention: (Int) -> String?) -> String {
        let now = draft
        return AgentCapsuleLayout.spoken(now.string, tokens: Self.tokens(in: now).map { ($0.id, $0.at) }, mention: mention)
    }

    /// 用户改了字之后收拾一遍：别处粘进来的格式去掉（都是输入框自己的字体、颜色），不认识的对象字符（粘进来的图、
    /// 复制出来的重复标签）去掉。输入法正在组字时不动
    private func tidy() {
        guard let tv = editor, let storage = tv.textStorage, !tv.hasMarkedText() else { return }
        var strays: [NSRange] = [], seen = Set<Int>(), plain: [NSRange] = []
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.attachment, in: whole) { value, range, _ in
            guard value != nil else { plain.append(range); return }
            for i in range.location..<NSMaxRange(range) {
                let cell = (storage.attribute(.attachment, at: i, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? AgentCapsuleToken
                if let cell, cell.id >= 0, seen.insert(cell.id).inserted { continue }
                strays.append(NSRange(location: i, length: 1))
            }
        }
        quiet = true
        storage.beginEditing()
        for r in plain {
            // 光是打字的时候属性本来就对：不白白重设（重设会让整段重新排版）
            var same = true
            storage.enumerateAttributes(in: r) { attrs, _, stop in
                if attrs.count != 2 || (attrs[.font] as? NSFont) != Self.font { same = false; stop.pointee = true }
            }
            if !same { storage.setAttributes(Self.textAttributes, range: r) }
        }
        for r in strays.reversed() { storage.deleteCharacters(in: r) }
        storage.endEditing()
        quiet = false
        tv.typingAttributes = Self.textAttributes
    }

    /// 整个换成存着的那份（连小标签）
    func setDraft(_ d: NSAttributedString) {
        let clean = NSMutableAttributedString(attributedString: d)
        clean.enumerateAttribute(.attachment, in: NSRange(location: 0, length: clean.length)) { value, range, _ in
            if value == nil { clean.setAttributes(Self.textAttributes, range: range) }
        }
        field.attributedStringValue = clean
        field.currentEditor()?.selectedRange = NSRange(location: clean.length, length: 0)
        lastTokens = ids
    }
}
