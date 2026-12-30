// AgentConclusionBlock.swift — 对话卡片中间一列的结论
import Cocoa
import QuartzCore

fileprivate typealias S = AgentShellStyle

// MARK: - 结论：正文（去掉卡片块），做完后下面一行「用时 X 秒 · 复制」

/// 结论行右边的「插入到 <App>」（审阅页 #insert：没用草稿卡、但这一轮是「写 / 回 / 起草 / 翻译 / 改写」这类要求时，整段回答就是草稿）
enum AgentAnswerInsert: Equatable {
    /// 「插入到 Mail」
    case ready(String)
    /// 「插入中…」/「撤销中…」
    case busy(String)
    /// 「✓ 已插入到 Mail」+「撤销」
    case inserted(String)
    /// 「已复制，没找到能插入的地方」（一会儿回到 ready）
    case note(String)
}

final class AgentConclusionBlock: AIGlassBlock {
    let body = AgentAnswerView()
    private let meta = AgentShellText()
    let copyButton = AgentShellTextButton("复制")
    /// 「插入到 <App>」和插进去以后的「撤销」（setInsert）
    let insertButton = AgentShellTextButton("插入")
    let undoButton = AgentShellTextButton("撤销")
    private(set) var insertLook: AgentAnswerInsert?
    private var showsFooter = false
    /// 精简卡：正文只露 96pt（底下渐隐），下面一行「碰一下看完整内容 · 还有 N 张卡片」
    private let peekText = AgentShellText()
    private(set) var peek: String?
    private let clampMask = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 12, left: 16, bottom: 10, right: 16)
        contentView.addSubview(body)
        contentView.addSubview(meta)
        contentView.addSubview(copyButton)
        contentView.addSubview(insertButton)
        contentView.addSubview(undoButton)
        insertButton.isHidden = true
        undoButton.isHidden = true
        contentView.addSubview(peekText)
        peekText.isHidden = true
        clampMask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        clampMask.locations = [0, 0.55, 1]
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("结论")
    }

    /// 精简卡的那一行（nil = 完整显示）
    func setPeek(_ p: String?) {
        guard p != peek else { return }
        peek = p
        peekText.text = S.text(p ?? "", S.font(11.5), S.t3)
        peekText.isHidden = p == nil
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// footer：「用时 12 秒」；nil = 还在做（不显示那一行）。showCopy：做完了才能复制
    func update(text: NSAttributedString, footer: String?, showCopy: Bool) {
        body.setText(text)
        showsFooter = footer != nil || showCopy
        meta.text = S.text(footer ?? "", S.font(11.5), S.t3)
        meta.isHidden = footer == nil
        copyButton.isHidden = !showCopy
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 复制左边的「插入到 <App>」（nil = 没有：不是写作类要求、有草稿卡、触发点不是输入框、还没做完）
    func setInsert(_ look: AgentAnswerInsert?) {
        guard look != insertLook else { return }
        insertLook = look
        switch look {
        case .ready(let t)?:
            insertButton.setTitle(t, color: S.t1, symbol: "text.insert")
            insertButton.enabled = true
        case .busy(let t)?:
            insertButton.setTitle(t, color: S.t3)
            insertButton.enabled = false
        case .inserted(let t)?:
            insertButton.setTitle(t, color: S.green, symbol: "checkmark")
            insertButton.enabled = false
        case .note(let t)?:
            insertButton.setTitle(t, color: S.green)
            insertButton.enabled = false
        case nil: break
        }
        insertButton.isHidden = look == nil
        if case .inserted? = look { undoButton.isHidden = false } else { undoButton.isHidden = true }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        let full = body.measure(width: w)
        if let _ = peek {
            // 精简卡：正文最多露 96pt，超出的底下渐隐
            let clamped = full > 96
            let h = min(full, 96)
            body.frame = NSRect(x: 0, y: 0, width: w, height: h)
            body.wantsLayer = true
            body.layer?.masksToBounds = clamped
            if clamped {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clampMask.frame = body.bounds
                // 翻转的图层：startPoint 在顶上
                clampMask.startPoint = CGPoint(x: 0.5, y: 0)
                clampMask.endPoint = CGPoint(x: 0.5, y: 1)
                body.layer?.mask = clampMask
                CATransaction.commit()
            } else {
                body.layer?.mask = nil
            }
            let ps = peekText.size(w)
            let y = h > 0 ? h + 6 : 0
            peekText.frame = NSRect(x: 0, y: y, width: ps.width, height: ps.height)
            meta.isHidden = true
            copyButton.isHidden = true
            insertButton.isHidden = true
            undoButton.isHidden = true
            return y + ps.height
        }
        body.layer?.mask = nil
        body.layer?.masksToBounds = false
        insertButton.isHidden = insertLook == nil || !showsFooter
        if case .inserted? = insertLook, showsFooter { undoButton.isHidden = false } else { undoButton.isHidden = true }
        let h = full
        body.frame = NSRect(x: 0, y: 0, width: w, height: h)
        guard showsFooter else { return h }
        let y = h + 4
        // 右边从右往左：复制、撤销（插进去以后）、插入到 <App>
        var right = w + 8
        for b in [copyButton, undoButton, insertButton] where !b.isHidden {
            let bs = b.preferredSize
            right -= bs.width
            b.frame = NSRect(x: right, y: y, width: bs.width, height: bs.height)
            right -= 2
        }
        let ms = meta.size(max(10, right - 8))
        meta.frame = NSRect(x: 0, y: y + floor((20 - ms.height) / 2), width: ms.width, height: ms.height)
        return y + 20
    }
}
