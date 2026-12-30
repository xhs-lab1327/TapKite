// AnswerSimpleCard.swift — 简单回答卡片：问题 + 一段 Markdown（现在只有测试和演示在用，AnswerPanel.show / update / finish / fail）
import Cocoa
import QuartzCore

final class AnswerCard: AnswerCardBase {
    enum Phase { case loading, streaming, done, failed }

    private let body = AnswerSimpleBody()
    private var question = ""
    private var answer = ""
    private var phase: Phase = .loading
    private var errorMessage: String?
    private var widthLatch: CGFloat = 0
    private var renderScheduled = false
    private var plainText = ""

    override init() {
        super.init()
        chrome.content = body
    }

    func present(question: String, near p: CGPoint) {
        self.question = question
        answer = ""
        plainText = ""
        errorMessage = nil
        phase = .loading
        widthLatch = 0
        renderScheduled = false

        chrome.header.setQuestion(question)
        body.loading.text = "正在思考"   // 卡片上不写是哪个 AI
        body.textView.textStorage?.setAttributedString(NSAttributedString())
        placeNear(p, comfortableHeight: 260)
        render()
        animateIn()
    }

    func setAnswer(_ text: String, final: Bool) {
        guard !isClosing else { return }
        answer = text
        if final {
            phase = .done
            render(allowShrink: true)
        } else {
            if phase == .loading || phase == .streaming { phase = .streaming }
            scheduleRender()
        }
    }

    func setFailure(_ message: String) {
        guard !isClosing else { return }
        errorMessage = message.isEmpty ? "出错了" : message
        phase = .failed
        render()
    }

    /// 被新的提问取代：还在等待的卡片给出明确结局
    func settleAsInterrupted() {
        switch phase {
        case .loading: setFailure("已被新的提问取代")
        case .streaming: phase = .done; render()
        default: break
        }
    }

    override func willClose() {
        body.loading.setAnimating(false)
    }

    override func copyAll() {
        let text = plainText.isEmpty ? answer : plainText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        chrome.header.copyButton.flash(symbol: "checkmark", tint: .systemGreen)
    }

    override func placementDidChange() {
        relayout(allowShrink: false, wide: false, naturalWidth: 0)
    }

    // MARK: 渲染

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.renderScheduled, !self.isClosing else { return }
            self.render()
        }
    }

    private func render(allowShrink: Bool = false) {
        renderScheduled = false
        let loading = phase == .loading
        body.showLoading(loading)
        chrome.shimmer.setRunning(phase == .loading || phase == .streaming)

        if !loading {
            let md = AnswerMarkdown.render(answer)
            let full = NSMutableAttributedString(attributedString: md.text)
            plainText = md.plain
            if phase == .done && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                full.append(AnswerMarkdown.note("（没有返回内容）"))
            }
            if phase == .failed, let msg = errorMessage {
                full.append(AnswerMarkdown.errorParagraph(msg, leadingBreak: full.length > 0))
            }
            let follow = phase == .streaming && isScrolledToBottom
            body.textView.textStorage?.setAttributedString(full)
            relayout(allowShrink: allowShrink, wide: md.wide, naturalWidth: md.naturalWidth)
            if follow { scrollToBottom() }
        } else {
            relayout(allowShrink: false, wide: false, naturalWidth: 0)
        }
    }

    private var isScrolledToBottom: Bool {
        let clip = body.scrollView.contentView
        return clip.bounds.maxY >= body.textView.frame.height - 16
    }

    private func scrollToBottom() {
        let clip = body.scrollView.contentView
        let y = max(0, body.textView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        body.scrollView.reflectScrolledClipView(clip)
    }

    private func relayout(allowShrink: Bool, wide: Bool, naturalWidth: CGFloat) {
        let m = AnswerMetrics.self
        let vis = currentVisibleFrame

        // 宽度：普通回答约 420，含代码 / 表格最多 520；短答案收尾时可以收窄（≥320）；流式过程中只增不减
        let headerWant = chrome.header.preferredWidth
        let bodyWant = naturalWidth > 0 ? naturalWidth + m.textInset.width * 2 + 6 : 0
        let screenMax = vis.width - m.screenMargin * 2
        var width: CGFloat
        switch phase {
        case .loading, .streaming: width = max(m.proseWidth, bodyWant)
        case .done, .failed: width = max(headerWant, bodyWant, m.minWidth)
        }
        width = min(width, wide ? m.wideWidth : m.proseWidth)
        if !allowShrink { width = max(width, widthLatch) }
        width = ceil(min(max(width, m.minWidth), screenMax))
        widthLatch = width

        // 高度：标题栏 + 正文，最多屏幕可见高度的 60%，超出滚动
        let bodyHeight = phase == .loading ? m.loadingBodyHeight : measureTextHeight(width: width)
        let height = ceil(min(m.headerHeight + bodyHeight, maxHeight(in: vis)))
        applyFrame(width: width, height: height)
        body.textView.sizeToFit()
    }

    private func measureTextHeight(width: CGFloat) -> CGFloat {
        let tv = body.textView
        tv.setFrameSize(NSSize(width: width, height: max(tv.frame.height, 1)))
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return 80 }
        tc.containerSize = NSSize(width: width - tv.textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).height + tv.textContainerInset.height * 2)
    }
}

/// 简单回答的正文：可滚动 Markdown + 加载中占位
fileprivate final class AnswerSimpleBody: NSView {
    let scrollView = NSScrollView()
    let textView: NSTextView
    let loading = AnswerLoadingView()

    override var isFlipped: Bool { true }

    init() {
        textView = NSTextView(usingTextLayoutManager: false)   // TextKit 1：NSTextBlock 代码块 / 引用
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 80))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = AnswerMetrics.textInset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.linkTextAttributes = AnswerCardView.linkAttributes

        AnswerCardView.configure(scrollView)
        scrollView.documentView = textView
        addSubview(scrollView)
        addSubview(loading)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func showLoading(_ on: Bool) {
        loading.isHidden = !on
        loading.setAnimating(on)
        scrollView.isHidden = on
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        loading.frame = bounds
    }
}

// MARK: - 加载中：「xx 正在思考」+ 三个依次呼吸的圆点

fileprivate final class AnswerLoadingView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var dots: [CALayer] = []
    /// 文字左边距（简单卡片与正文对齐；Agent 时间线里为 0）
    var leftInset: CGFloat = AnswerMetrics.textInset.width { didSet { needsLayout = true } }
    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; needsLayout = true }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        addSubview(label)
        for _ in 0..<3 {
            let d = CALayer()
            d.cornerRadius = 2.5
            layer?.addSublayer(d)
            dots.append(d)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        let size = label.intrinsicContentSize
        let x = leftInset
        label.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, d) in dots.enumerated() {
            d.frame = CGRect(x: label.frame.maxX + 4 + CGFloat(i) * 9, y: bounds.height / 2 - 1, width: 5, height: 5)
            d.backgroundColor = answerCG(.controlAccentColor)
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setAnimating(_ on: Bool) {
        for (i, d) in dots.enumerated() {
            if on {
                guard d.animation(forKey: "breath") == nil else { continue }
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.2
                a.toValue = 1
                a.duration = 0.45
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.15
                a.fillMode = .backwards
                d.add(a, forKey: "breath")
            } else {
                d.removeAnimation(forKey: "breath")
            }
        }
    }
}
