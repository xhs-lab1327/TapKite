// AgentQuestionPill.swift — 对话卡片中间一列最上面：问题胶囊、圆钮、问题全文
import Cocoa
import QuartzCore

fileprivate typealias S = AgentShellStyle

// MARK: - 发起应用的图标（问题胶囊左边）：运行中外圈彩虹在转，等你确认时琥珀

final class AgentAppIconView: AgentShellFlipped {
    enum Ring { case none, run, wait }
    var ring: Ring = .none { didSet { if ring != oldValue { updateRing() } } }
    private let imageView = NSImageView()
    private let ringHost = CALayer()
    private let ringMask = CAShapeLayer()
    private let ringColors = CAGradientLayer()
    private let amberRing = CAShapeLayer()
    private let side: CGFloat = 24
    private var motionObserver: NSObjectProtocol?

    deinit { if let o = motionObserver { NotificationCenter.default.removeObserver(o) } }

    init(image: NSImage?) {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        // 「减弱动态效果」变了：流光马上停住 / 转起来
        motionObserver = AIMotion.observe { [weak self] in self?.updateRing() }
        wantsLayer = true
        layer?.masksToBounds = false
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 7
        imageView.layer?.cornerCurve = .continuous
        imageView.layer?.masksToBounds = true
        if let image {
            imageView.image = image
            imageView.imageScaling = .scaleProportionallyUpOrDown
        } else {
            // 不知道是哪个应用：沿用原来的通用图标
            imageView.image = S.symbol("sparkles", 13, .semibold)
            imageView.imageScaling = .scaleNone
            imageView.contentTintColor = .controlAccentColor
            imageView.layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        }
        addSubview(imageView)

        // 外圈：彩虹渐变（在转）透过一个圆角矩形环的遮罩露出来；遮罩不转
        ringHost.mask = ringMask
        ringMask.fillColor = nil
        ringMask.strokeColor = NSColor.black.cgColor
        ringMask.lineWidth = 1.6
        ringColors.type = .conic
        ringColors.startPoint = CGPoint(x: 0.5, y: 0.5)
        ringColors.endPoint = CGPoint(x: 0.5, y: 0)
        ringColors.colors = (S.rainbow + [S.rainbow[0]]).map(\.cgColor)
        ringHost.addSublayer(ringColors)
        amberRing.fillColor = nil
        amberRing.strokeColor = S.amber.cgColor
        amberRing.lineWidth = 1.6
        amberRing.shadowColor = S.amber.cgColor
        amberRing.shadowOpacity = 0.9
        amberRing.shadowRadius = 5
        amberRing.shadowOffset = .zero
        for l in [ringHost, amberRing] { l.opacity = 0; layer?.addSublayer(l) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        imageView.frame = bounds
        // macOS 应用图标四周有透明边：画大一点，和稿里的圆角方块一样大
        if imageView.imageScaling == .scaleProportionallyUpOrDown { imageView.frame = bounds.insetBy(dx: -2.5, dy: -2.5) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = bounds.insetBy(dx: -4, dy: -4)
        let path = CGPath(roundedRect: r.insetBy(dx: 0.8, dy: 0.8), cornerWidth: 9.5, cornerHeight: 9.5, transform: nil)
        ringHost.frame = bounds
        ringMask.frame = bounds
        ringMask.path = path
        let big = max(r.width, r.height) * 1.5
        ringColors.bounds = CGRect(x: 0, y: 0, width: big, height: big)
        ringColors.position = CGPoint(x: bounds.midX, y: bounds.midY)
        amberRing.frame = bounds
        amberRing.path = path
        CATransaction.commit()
    }

    /// 流光 3.2 秒一圈（和右上角胶囊的状态环一样）；减弱动态效果时停住，是静止的彩虹描边
    private func updateRing() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(S.reduceMotion ? 0 : AIMotion.switchNormal)
        ringHost.opacity = ring == .run ? 1 : 0
        amberRing.opacity = ring == .wait ? 1 : 0
        CATransaction.commit()
        if ring == .run && !S.reduceMotion {
            guard ringColors.animation(forKey: "spin") == nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = -Double.pi * 2
            a.duration = AIMotion.shimmerPeriod
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            ringColors.add(a, forKey: "spin")
        } else {
            ringColors.removeAnimation(forKey: "spin")
        }
    }

    /// 流光在转（测试用）
    var ringSpinning: Bool { ringColors.animation(forKey: "spin") != nil }
}

// MARK: - 问题胶囊：应用图标 + 这一轮的问题（一行）。点一下看全文（修改 / 重说），拖它挪卡片

final class AgentQuestionPill: AIGlassBlock {
    let icon: AgentAppIconView
    private let label = AgentShellText()
    private(set) var question = ""
    /// 右端的星标（像浏览器地址栏右端的收藏星）：一直看得见（随航上手指没有悬停），没标时淡、标了实心琥珀。
    /// 只管关掉以后能不能找回来，不改卡片在屏幕上的规矩
    let star = AnswerIconButton(symbol: "star", onSymbol: "star.fill", label: "加星标", pointSize: 13)
    /// nil = 没有对话记录（没开记录保存）：不显示星
    var starred: Bool? {
        didSet {
            guard starred != oldValue else { return }
            star.isHidden = starred == nil
            star.isOn = starred == true
            let on = starred == true
            star.toolTip = on ? "取消星标" : "加星标：关掉以后也能在菜单栏、概览里找回来接着聊"
            star.setAccessibilityLabel(on ? "取消星标" : "加星标")
            needsLayout = true
        }
    }
    /// 点了星：要改成的样子（标 / 不标）
    var onStar: ((Bool) -> Void)?
    /// 问题胶囊上的点按、拖动不接按在星上的（星自己接）
    lazy var gestureGate = AgentPillGestureGate(pill: self)
    /// 快到 1 分钟（收到右上角 / 收回胶囊）：底边一条琥珀细线，还剩多少（0–1；nil = 不显示）
    var countdown: CGFloat? { didSet { if countdown != oldValue { updateCountdown() } } }
    private let countdownLine = CALayer()

    init(icon image: NSImage?) {
        icon = AgentAppIconView(image: image)
        super.init(frame: NSRect(x: 0, y: 0, width: 272, height: 44))
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        contentView.addSubview(icon)
        contentView.addSubview(label)
        // 琥珀倒计时细线（稿里 .cd：左右各缩 20、离底 4、2pt 高，从右往左缩短）
        contentView.wantsLayer = true
        countdownLine.backgroundColor = S.amber.withAlphaComponent(0.9).cgColor
        countdownLine.cornerRadius = 1
        countdownLine.anchorPoint = CGPoint(x: 0, y: 0.5)
        countdownLine.opacity = 0
        contentView.layer?.addSublayer(countdownLine)
        star.baseTint = S.t3
        star.onColor = S.amber
        star.onFill = .clear        // 标了只把星涂实，不另加底色
        star.layer?.cornerRadius = 14
        star.isHidden = true
        star.onTap = { [weak self] in
            guard let self, let on = self.starred else { return }
            self.onStar?(!on)
        }
        contentView.addSubview(star)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("点一下看完整的问题，可以修改或重说；拖动挪卡片")
    }

    override func accessibilityChildren() -> [Any]? { star.isHidden ? super.accessibilityChildren() : [star] }

    /// 这次按下落在星上（问题胶囊的点按 / 拖动让给星）
    func onStar(_ event: NSEvent) -> Bool {
        guard !star.isHidden else { return false }
        return star.bounds.contains(star.convert(event.locationInWindow, from: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// animated：新一轮换问题时，旧的淡出、新的淡入
    func setQuestion(_ q: String, animated: Bool) {
        let one = q.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard one != question else { return }
        question = one
        if animated, !S.reduceMotion {
            label.wantsLayer = true
            let t = CATransition()
            t.type = .push
            t.subtype = .fromBottom      // 翻转的图层：新问题从上面落下来
            t.duration = AIMotion.switchSlow
            t.timingFunction = AIMotion.easeOut
            AIMotion.layer(label)?.add(t, forKey: "swap")
        }
        label.text = S.text(one.isEmpty ? "对话" : one, S.font(14), S.t1)
        setAccessibilityLabel(one)
        toolTip = q
        needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool { onTap?(); return onTap != nil }
    var onTap: (() -> Void)?

    override func layoutContent() {
        let b = contentView.bounds
        icon.frame = NSRect(x: 14, y: floor((b.height - 24) / 2), width: 24, height: 24)
        let x: CGFloat = 14 + 24 + 11
        var right: CGFloat = 16
        if !star.isHidden {
            star.frame = NSRect(x: b.width - 8 - 28, y: floor((b.height - 28) / 2), width: 28, height: 28)
            right = 8 + 28 + 4
        }
        let s = label.size(max(0, b.width - x - right))
        label.frame = NSRect(x: x, y: floor((b.height - s.height) / 2), width: s.width, height: s.height)
        updateCountdown()
    }

    /// 倒计时细线的长度（测试用：0 = 不显示）
    var countdownShown: CGFloat { countdownLine.opacity > 0 ? countdown ?? 0 : 0 }

    private func updateCountdown() {
        let b = contentView.bounds
        let w = max(0, b.width - 40)
        CATransaction.begin()
        CATransaction.setDisableActions(countdownLine.opacity == 0)
        CATransaction.setAnimationDuration(0.25)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        countdownLine.bounds = CGRect(x: 0, y: 0, width: w * max(0, min(1, countdown ?? 0)), height: 2)
        // 翻转视图的图层也是翻转的：y 从顶上量
        countdownLine.position = CGPoint(x: 20, y: b.height - 5)
        countdownLine.opacity = countdown == nil ? 0 : 1
        CATransaction.commit()
    }
}

/// 问题胶囊上的点按（看全文）、拖动（挪卡片）：按在星上的不接，让星自己的点按去接
final class AgentPillGestureGate: NSObject, NSGestureRecognizerDelegate {
    private weak var pill: AgentQuestionPill?
    init(pill: AgentQuestionPill) { self.pill = pill }
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        !(pill?.onStar(event) ?? false)
    }
}

// MARK: - 圆钮（锚 / 钉住 / 关闭）：36pt 的独立玻璃圆

final class AgentCircleButton: AIGlassBlock {
    let button: AnswerIconButton

    init(symbol: String, onSymbol: String? = nil, label: String) {
        button = AnswerIconButton(symbol: symbol, onSymbol: onSymbol, label: label, pointSize: 13)
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        radius = 18
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 11, height: 11)
        button.layer?.cornerRadius = 18
        button.baseTint = S.t1
        button.onColor = .white
        contentView.addSubview(button)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layoutContent() { button.frame = contentView.bounds }
}

// MARK: - 问题全文：点问题胶囊展开，带「修改」「重说」

final class AgentQuestionDetailBlock: AIGlassBlock {
    private let text = AgentShellText(wraps: true)
    let editButton = AnswerIconButton(symbol: "pencil", label: "修改这句", pointSize: 11)
    let revoiceButton = AnswerIconButton(symbol: "mic", onSymbol: "mic.fill", label: "重说这句", pointSize: 11)
    private let closeButton = AgentShellTextButton("收起")
    var onClose: (() -> Void)? { didSet { closeButton.onPress = onClose } }
    /// 接了修改回调才有「修改 / 重说」
    var canEdit = false { didSet { editButton.isHidden = !canEdit; revoiceButton.isHidden = !canEdit } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 12, left: 16, bottom: 9, right: 12)
        contentView.addSubview(text)
        editButton.title = "修改"
        revoiceButton.title = "重说"
        editButton.toolTip = "修改这句后重新发送（这一轮的结果会被替换）"
        revoiceButton.toolTip = "重新说这句：点一下开始，或按住说话、松开发送（滑开取消）"
        for b in [editButton, revoiceButton] {
            b.baseTint = S.t2
            b.layer?.cornerRadius = 12
            contentView.addSubview(b)
        }
        revoiceButton.onColor = .systemRed
        contentView.addSubview(closeButton)
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("完整的问题")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 80)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(question: String) {
        text.text = S.text(question, S.font(13.5), S.t1, wrap: true, lineHeight: 1.55)
        needsLayout = true
    }

    /// 重说中：麦克风变红脉动
    func setRevoicing(_ on: Bool) {
        revoiceButton.isOn = on
        revoiceButton.setPulsing(on)
        revoiceButton.setAccessibilityLabel(on ? "说完了，发送" : "重说这句")
    }

    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        let ts = text.size(w - 4)
        text.frame = NSRect(x: 0, y: 0, width: ts.width, height: ts.height)
        var y = ts.height + 6
        var x: CGFloat = -8
        if canEdit {
            for b in [editButton, revoiceButton] {
                let bw = b.preferredWidth
                b.frame = NSRect(x: x, y: y, width: bw, height: 24)
                x += bw + 2
            }
        }
        let cs = closeButton.preferredSize
        closeButton.frame = NSRect(x: w - cs.width + 4, y: y + (24 - cs.height) / 2, width: cs.width, height: cs.height)
        y += 24
        return y
    }
}
