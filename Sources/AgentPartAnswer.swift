// AgentPartAnswer.swift — 回答正文（Markdown，可选中复制）
import Cocoa

final class AgentAnswerView: AgentItemView {
    private let textView = NSTextView(usingTextLayoutManager: false)
    private var cache: (width: CGFloat, height: CGFloat)?
    override var gapBefore: CGFloat { 10 }

    init() {
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.linkTextAttributes = AnswerCardView.linkAttributes
        addSubview(textView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func setText(_ s: NSAttributedString) {
        textView.textStorage?.setAttributedString(s)
        cache = nil
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let c = cache, c.width == width { return c.height }
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 0 }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height)
        textView.frame = NSRect(x: 0, y: 0, width: width, height: h)
        cache = (width, h)
        return h
    }
}
