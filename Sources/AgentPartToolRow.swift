// AgentPartToolRow.swift — 工具行：图标 + 标题 + 状态（转圈 / ✓ / ✕），点按展开 detail 与 Agent 看到的图片
import Cocoa

final class AgentToolRow: AgentItemView {
    let toolID: String
    var onToggle: (() -> Void)?
    private(set) var status = ""
    private var detail: String?
    private var images: [AgentToolImage] = []
    private var imageViews: [NSImageView] = []
    private var expanded = false { didSet { measured = nil } }
    /// 上次排的宽度和高度：内容、开合都没变就不再排（过程里几百个工具，卡片每动一下都全部重排、重新上图标要几十毫秒）
    private var measured: (width: CGFloat, height: CGFloat)?
    private let line = AgentFlippedView()
    private let icon = NSImageView()
    private let title = agentLabel(size: 12.5, wraps: false)
    private let spinner = AgentSpinner()
    private let statusIcon = NSImageView()
    private let chevron = NSImageView()
    private let detailBox = AgentFlippedView()
    private let detailLabel = agentLabel(size: 11, color: .secondaryLabelColor, selectable: true, mono: true)

    override var gapBefore: CGFloat { 4 }

    var isRunning: Bool { Self.isRunningStatus(status) }
    /// 这一步的标题（过程块折起来的那一行拼提示用）
    var titleText: String { title.stringValue }
    /// 标题一行放不下（中间省略了）：这一行也能点开，点开后标题整段折行写出来
    private var titleCut = false
    /// 测试用：标题现在是不是只露了一截（中间「…」）
    var titleTruncated: Bool { titleCut && !expanded }

    init(id: String) {
        toolID = id
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        [icon, title, spinner, statusIcon, chevron].forEach(line.addSubview)
        addSubview(line)
        detailBox.wantsLayer = true
        detailBox.layer?.cornerRadius = 6
        detailBox.addSubview(detailLabel)
        detailLabel.maximumNumberOfLines = 18
        detailLabel.lineBreakMode = .byTruncatingTail
        addSubview(detailBox)
        agentAddTap(line, target: self, action: #selector(toggle(_:)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    static func isRunningStatus(_ s: String) -> Bool {
        ["pending", "in_progress", "running", ""].contains(s)
    }

    func update(title t: String, kind: AgentToolKind, status s: String, detail d: String?, images imgs: [AgentToolImage]) {
        title.stringValue = t.isEmpty ? "工具" : t
        if imgs.map(\.key) != images.map(\.key) { setImages(imgs) }
        icon.image = agentSymbol(imageViews.isEmpty ? Self.symbol(for: kind) : "photo", size: 11.5)
        status = s
        detail = d?.trimmingCharacters(in: .whitespacesAndNewlines)
        measured = nil
        setAccessibilityLabel("\(title.stringValue)（\(s)）")
        refreshStatus()
    }

    func markInterrupted() {
        status = "cancelled"
        refreshStatus()
    }

    private func setImages(_ imgs: [AgentToolImage]) {
        images = imgs
        imageViews.forEach { $0.removeFromSuperview() }
        imageViews = imgs.enumerated().compactMap { i, img in
            let image: NSImage?
            switch img {
            case .file(let p): image = NSImage(contentsOfFile: p)
            case .data(let d, _): image = NSImage(data: d)
            }
            guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
            let v = NSImageView()
            v.image = image
            v.imageScaling = .scaleProportionallyUpOrDown
            v.wantsLayer = true
            v.layer?.cornerRadius = 6
            v.layer?.masksToBounds = true
            v.layer?.borderWidth = 0.5
            v.tag = i
            v.toolTip = "点按用「预览」打开原图"
            v.isHidden = true
            agentAddTap(v, target: self, action: #selector(openImage(_:)))
            addSubview(v)
            return v
        }
        updateColors()
    }

    /// 用「预览」打开：文件直接打开，工具结果里的图片数据先存到临时文件
    @objc private func openImage(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, let i = g.view?.tag, images.indices.contains(i) else { return }
        let url: URL
        switch images[i] {
        case .file(let p):
            url = URL(fileURLWithPath: p)
        case .data(let d, let mime):
            let ext = mime.split(separator: "/").last.map { $0 == "jpeg" ? "jpg" : String($0) } ?? "png"
            url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-image-\(toolID.prefix(12))-\(i).\(ext)")
            guard (try? d.write(to: url)) != nil else { return }
        }
        NSWorkspace.shared.open(url)
    }

    static func symbol(for kind: AgentToolKind) -> String {
        switch kind {
        case .search: return "magnifyingglass"
        case .fetch: return "globe"
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .execute: return "terminal"
        case .think: return "brain"
        default: return "wrench.and.screwdriver"
        }
    }

    private func refreshStatus() {
        let running = isRunning
        spinner.isHidden = !running
        spinner.setAnimating(running)
        statusIcon.isHidden = running
        switch status {
        case "completed", "success", "done":
            statusIcon.image = agentSymbol("checkmark.circle.fill", size: 12)
            statusIcon.contentTintColor = .systemGreen
        case "failed", "error":
            statusIcon.image = agentSymbol("xmark.circle.fill", size: 12)
            statusIcon.contentTintColor = .systemRed
        default:
            statusIcon.image = agentSymbol("minus.circle", size: 12)
            statusIcon.contentTintColor = .tertiaryLabelColor
        }
        icon.contentTintColor = running ? .controlAccentColor : .secondaryLabelColor
        title.textColor = running ? .labelColor : .secondaryLabelColor
    }

    @objc private func toggle(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        flip()
    }

    override func accessibilityPerformPress() -> Bool { flip(); return true }

    private func flip() {
        guard !(detail ?? "").isEmpty || !imageViews.isEmpty || titleCut else { return }
        expanded.toggle()
        onToggle?()
    }

    /// 测试用：和点这一行一样
    func toggleForTest() { flip() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        detailBox.layer?.backgroundColor = answerCG(AnswerMarkdown.blockBackground)
        imageViews.forEach { $0.layer?.borderColor = answerCG(NSColor.separatorColor) }
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let m = measured, m.width == width { return m.height }
        let h = layoutRow(width: width)
        measured = (width, h)
        return h
    }

    private func layoutRow(width: CGFloat) -> CGFloat {
        let hasText = !(detail ?? "").isEmpty
        let media = hasText || !imageViews.isEmpty
        // 标题放不下就是被中间省略了：这一行照样能点开（点开后标题整段折行），不留点不开的「…」
        let natural = ceil(title.attributedStringValue.size().width) + 4
        titleCut = natural > max(0, width - 20 - 20 - (media ? 16 : 0))
        let hasDetail = media || titleCut
        var right = width
        chevron.isHidden = !hasDetail
        if hasDetail {
            chevron.image = agentSymbol(expanded ? "chevron.down" : "chevron.right", size: 9)
            chevron.contentTintColor = .tertiaryLabelColor
            chevron.frame = NSRect(x: right - 10, y: 6, width: 10, height: 10)
            right -= 16
        }
        spinner.frame = NSRect(x: right - 13, y: 4.5, width: 13, height: 13)
        statusIcon.frame = NSRect(x: right - 14, y: 4, width: 14, height: 14)
        right -= 20
        let tw = max(0, right - 20)
        var rowH: CGFloat = 22
        if expanded && titleCut {
            title.maximumNumberOfLines = 0
            title.lineBreakMode = .byCharWrapping
            title.cell?.wraps = true
            let th = agentFit(title, width: tw).height
            title.frame = NSRect(x: 20, y: 3, width: tw, height: th)
            rowH = max(22, th + 6)
        } else {
            title.maximumNumberOfLines = 1
            title.lineBreakMode = .byTruncatingMiddle
            title.cell?.wraps = false
            title.frame = NSRect(x: 20, y: 3, width: tw, height: 16)
        }
        line.frame = NSRect(x: 0, y: 0, width: width, height: rowH)
        icon.frame = NSRect(x: 0, y: 4, width: 14, height: 14)

        detailBox.isHidden = !(expanded && hasText)
        imageViews.forEach { $0.isHidden = !expanded }
        guard expanded, media else { return rowH }
        var y = rowH + 4
        if let d = detail, hasText {
            detailLabel.stringValue = d
            let s = agentFit(detailLabel, width: width - 20 - 16)
            detailBox.frame = NSRect(x: 20, y: y, width: width - 20, height: s.height + 12)
            detailLabel.frame = NSRect(x: 8, y: 6, width: width - 20 - 16, height: s.height)
            y += s.height + 12 + 6
        }
        // 图片按比例缩到卡片宽度、最高 260pt，不放大
        for v in imageViews {
            guard let size = v.image?.size else { continue }
            let k = min((width - 20) / size.width, 260 / size.height, 1)
            let w = floor(size.width * k), h = floor(size.height * k)
            v.frame = NSRect(x: 20, y: y, width: w, height: h)
            y += h + 6
        }
        return y - 6
    }
}
