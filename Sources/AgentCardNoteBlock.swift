// AgentCardNoteBlock.swift — 卡片下面的标注
import Cocoa

fileprivate typealias S = AgentShellStyle

// MARK: - 卡片下面的标注

/// 卡片下面的一条标注（外壳算好、卡片栏摆）：你在这张卡上写的、还没发出去的话
struct AgentRailNote: Equatable {
    var id: String
    /// 卡片标题（提示字里、卡片不在栏里时那一行开头用）
    var title: String
    var text: String
    /// 输入框开着
    var editing: Bool
}

/// 标注那一块的事（卡片栏转成 AgentRailEvent.note 报给外壳）
enum AgentNoteEvent: Equatable {
    /// 打字了（每改一下都报：还没记下也算，下次发话照样带上）
    case changed(String)
    /// 回车：记下
    case commit(String)
    /// 点了记下的那一行：接着改
    case edit
    /// ✕：去掉这条
    case remove
    /// 字多了折行、高度变了：外壳重排
    case height
}

/// 卡片下面的标注（2026-12-08）：长按卡片 / 点标题那行的「说一下」，在这张卡下面开一个小输入框，写这张卡哪里不对、想怎么改。
/// - 写的时候：输入框（折行长高，最多 maxLines 行）；回车记下，⇧回车换行，Esc 不写了（外壳的 handleEscape）
/// - 记下了：一行「✎ 写的话」（点一下接着改）+ 右边 ✕（去掉）
/// - 卡片不在栏里（用过的、处理过的）时这一块单独排在栏底，开头写卡片标题
/// 写了的卡都列在输入胶囊左边的小标签里，下次发话（打字、语音、长按接进来的）一起带上，发出去就清掉（外壳做）
final class AgentCardNoteBlock: AIGlassBlock, NSTextFieldDelegate {
    let field = AgentInputField()
    private let icon = AgentShellImage(symbol: "square.and.pencil", size: 11, weight: .semibold, color: S.t2)
    private let label = AgentShellText(wraps: true)
    private let editTap = AgentShellTap(label: "改这条标注")
    private let removeTap = AgentShellTap(label: "去掉这条标注")
    private let removeX = AgentShellImage(symbol: "xmark", size: 9, weight: .bold, color: S.t2)
    var onEvent: ((AgentNoteEvent) -> Void)?
    private(set) var note: AgentRailNote?
    /// 卡片不在栏里：这一块单独排着，开头写卡片标题
    private(set) var orphan = false
    private var lastHeight: CGFloat = 0
    /// 外壳排版时往这里写字：不当成你打的（不报回去，免得排版里又触发排版）
    private var updating = false

    static let maxLines = 5
    private static let font = NSFont.systemFont(ofSize: 12.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 16
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 16, height: 10)

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.font
        field.textColor = S.t1
        field.usesSingleLineMode = false
        field.cell?.isScrollable = false
        field.cell?.wraps = true
        field.cell?.lineBreakMode = .byWordWrapping
        field.cell?.truncatesLastVisibleLine = true
        field.maximumNumberOfLines = 0
        field.target = self
        field.action = #selector(commit)
        field.delegate = self
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        field.setAccessibilityLabel("卡片标注")
        field.onChange = { [weak self] in
            guard let self, !self.updating, self.note?.editing == true else { return }
            self.onEvent?(.changed(self.liveText))
            self.heightMayHaveChanged()
        }
        contentView.addSubview(field)

        contentView.addSubview(icon)
        editTap.layer?.cornerRadius = 10
        editTap.pressScales = false
        editTap.onPress = { [weak self] in self?.onEvent?(.edit) }
        editTap.toolTip = "点一下接着改"
        editTap.addSubview(label)
        contentView.addSubview(editTap)
        removeTap.layer?.cornerRadius = 10
        removeTap.hoverColor = NSColor(white: 1, alpha: 0.12)
        removeTap.onPress = { [weak self] in self?.onEvent?(.remove) }
        removeTap.toolTip = "去掉这条标注"
        removeTap.addSubview(removeX)
        contentView.addSubview(removeTap)
        measureContent = { [weak self] w in self?.preferredHeight(forWidth: w) ?? 36 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("卡片标注")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ n: AgentRailNote, orphan: Bool) {
        updating = true
        defer { updating = false; lastHeight = preferredHeight(forWidth: bounds.width > 0 ? bounds.width : 380) }
        let was = note
        note = n
        self.orphan = orphan
        field.isHidden = !n.editing
        icon.isHidden = n.editing
        editTap.isHidden = n.editing
        removeTap.isHidden = false
        if n.editing {
            // 外壳那边的字是从这里报上去的：正在打的时候别拿回来覆盖（拼音还没上屏的会丢）
            if was?.editing != true || (field.currentEditor() == nil && field.stringValue != n.text) { field.stringValue = n.text }
            let hint = orphan ? "标注「\(n.title)」：" : "标注这张卡："
            field.placeholderAttributedString = NSAttributedString(string: hint + "哪里不对、想怎么改…（回车记下）",
                                                                   attributes: [.foregroundColor: S.t3, .font: Self.font])
        } else {
            let t = NSMutableAttributedString()
            if orphan { t.append(S.text("「\(n.title)」", S.font(12.5, .semibold), S.t2, wrap: true, lineHeight: 1.4)) }
            t.append(S.text(n.text, S.font(12.5), S.t1, wrap: true, lineHeight: 1.4))
            label.text = t
            editTap.setAccessibilityLabel("改「\(n.title)」的标注：\(n.text)")
        }
        removeTap.setAccessibilityLabel("去掉「\(n.title)」的标注")
        needsLayout = true
    }

    /// 输入框拿到键盘（窗口先成为 key），光标放到末尾
    func focus() {
        guard note?.editing == true, let w = window else { return }
        w.makeKey()
        w.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    var isEditingText: Bool {
        guard let tv = window?.firstResponder as? NSTextView else { return false }
        return (tv.delegate as? NSTextField) === field
    }

    @objc private func commit() {
        onEvent?(.commit(liveText))
    }

    /// ⇧回车换行（字段编辑器默认当回车、直接记下）
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard sel == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.shift) == true else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    // MARK: 排版

    private var liveText: String { (field.currentEditor() as? NSTextView)?.string ?? field.stringValue }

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
        measureCell.stringValue = text.isEmpty ? " " : text.hasSuffix("\n") ? text + " " : text
        return ceil(measureCell.cellSize(forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }
    private static let lineHeight = measure("中", width: 1000)
    private static let maxFieldHeight = measure(Array(repeating: "中", count: maxLines).joined(separator: "\n"), width: 1000)
    /// 一行时多高（和输入胶囊一个比例，矮一点）
    static let rowHeight: CGFloat = 36
    private static let padX: CGFloat = 14
    private static let removeSide: CGFloat = 20

    private func textWidth(_ w: CGFloat) -> CGFloat {
        let left = note?.editing == true ? Self.padX : Self.padX + 18
        return max(20, w - left - 6 - Self.removeSide - 8)
    }

    private func preferredHeight(forWidth w: CGFloat) -> CGFloat {
        guard let n = note else { return Self.rowHeight }
        let tw = textWidth(w)
        let th: CGFloat
        if n.editing {
            th = min(Self.measure(liveText, width: tw), Self.maxFieldHeight)
        } else {
            th = min(label.size(tw).height, Self.maxFieldHeight)
        }
        return max(Self.rowHeight, ceil(th + Self.rowHeight - Self.lineHeight))
    }

    private func heightMayHaveChanged() {
        let h = preferredHeight(forWidth: bounds.width > 0 ? bounds.width : 380)
        needsLayout = true
        if h != lastHeight { lastHeight = h; onEvent?(.height) }
    }

    override func layoutContent() {
        let b = contentView.bounds
        let top = floor((Self.rowHeight - Self.lineHeight) / 2)
        let tw = textWidth(b.width)
        removeTap.frame = NSRect(x: b.width - 8 - Self.removeSide, y: floor((Self.rowHeight - Self.removeSide) / 2), width: Self.removeSide, height: Self.removeSide)
        removeX.frame = removeTap.bounds
        if note?.editing == true {
            field.frame = NSRect(x: Self.padX, y: top, width: tw, height: min(Self.measure(liveText, width: tw), Self.maxFieldHeight))
        } else {
            icon.frame = NSRect(x: Self.padX - 1, y: floor((Self.rowHeight - 14) / 2), width: 14, height: 14)
            let s = label.size(tw)
            editTap.frame = NSRect(x: Self.padX + 12, y: 2, width: tw + 10, height: max(Self.rowHeight - 4, min(s.height, Self.maxFieldHeight) + 2 * top - 4))
            label.frame = NSRect(x: 6, y: top - 2, width: tw, height: min(s.height, Self.maxFieldHeight))
        }
        lastHeight = bounds.height
    }
}
