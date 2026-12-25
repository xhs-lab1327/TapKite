// AgentCardBlocks.swift — Agent 对话卡片中间一列的各块：问题胶囊、圆钮、问题全文、往前 N 轮、过程、结论、输入胶囊
//
// 设计稿：审阅页 v3.5「卡片本体」（.qp / .circ / .hist / .act / .ans.hd / .inp）。每块都是一个 AIGlassBlock（黑色核心羽化成玻璃），
// 块只管画和报告点击，状态都在外壳（AgentCardShell）里；外壳改完状态再 update，块按宽度量高度（fittingHeight）。
// 点击：自己画的 AgentShellTap（mouseDown / mouseUp，随航触摸转过来的也是鼠标事件；无障碍按下走同一个回调）；
// 要「按住」的（语音、重说）用 AnswerIconButton（手势识别 + 全屏层转来的按住）。坐标一律翻转（左上角原点）。
import Cocoa
import QuartzCore

// MARK: - 样式

enum AgentShellStyle {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor { DSCard.rgb(hex, a) }
    // 颜色、字体都从设计系统的 DSCard 取（和卡片视图同一套）
    static let t1 = DSCard.t1
    static let t2 = DSCard.t2
    static let t3 = DSCard.t3
    static let hair = DSCard.hair
    static let green = DSCard.ok
    static let amber = DSCard.accent
    static let red = DSCard.danger
    static let ink = DSCard.ink
    /// 和 HUD 光环、卡片转圈同一套彩虹色
    static let rainbow: [NSColor] = [0xA85CF5, 0x3D87FF, 0x3FB0FF, 0x8A6CFF, 0xF57BD8, 0xFF5468, 0xFFA24D, 0xF57BD8].map { rgb($0) }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSCard.font(size, weight) }

    static func text(_ s: String, _ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        if wrap, let lh = lineHeight {
            p.lineSpacing = max(0, font.pointSize * lh - (font.ascender - font.descender + font.leading))
        }
        // 单行的字里带着换行（说的话分了好几段）：照样会画成好几行、撑出那一行的框，叠到上下的块上 → 压成一行
        return NSAttributedString(string: wrap ? s : S.oneLine(s), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }

    /// 换行、连着的空白压成一个空格（单行显示用）
    static func oneLine(_ s: String) -> String {
        guard s.contains(where: { $0.isNewline || $0 == "\t" }) else { return s }
        return s.split(whereSeparator: { $0.isNewline || $0 == "\t" }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 文字里插一个 SF Symbol（按 color 上色、和文字基线对齐）；wrap / lineHeight 同 text(…)，好和后面的字接成一段
    static func symbolText(_ name: String, _ size: CGFloat, _ color: NSColor, weight: NSFont.Weight = .semibold,
                           wrap: Bool = false, lineHeight: CGFloat? = nil) -> NSAttributedString {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
              let img = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))) else { return NSAttributedString() }
        let a = NSTextAttachment()
        a.image = img
        let font = S.font(size)
        a.bounds = CGRect(x: 0, y: round((font.capHeight - img.size.height) / 2), width: img.size.width, height: img.size.height)
        let out = NSMutableAttributedString(attachment: a)
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        if wrap, let lh = lineHeight {
            let f = S.font(12.5)
            p.lineSpacing = max(0, f.pointSize * lh - (f.ascender - f.descender + f.leading))
        }
        out.addAttributes([.paragraphStyle: p, .foregroundColor: color], range: NSRange(location: 0, length: out.length))
        return out
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSImage? {
        (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil))?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    /// 锚（主会话的圆钮）：系统没有这个 SF Symbol，照稿里的图画（24 格：顶上小圆、竖杆、横杆、底下的弧；圆头描边），模板图按按钮的颜色上色
    static func anchorImage(side: CGFloat = 17, lineWidth: CGFloat = 1.6) -> NSImage {
        let img = NSImage(size: NSSize(width: side, height: side), flipped: true) { r in
            let k = r.width / 24
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * k, y: y * k) }
            let p = NSBezierPath()
            p.lineWidth = lineWidth
            p.lineCapStyle = .round
            p.lineJoinStyle = .round
            p.appendOval(in: NSRect(x: 9.8 * k, y: 3.3 * k, width: 4.4 * k, height: 4.4 * k))
            p.move(to: pt(12, 7.7)); p.line(to: pt(12, 20.5))
            p.move(to: pt(7.5, 11)); p.line(to: pt(16.5, 11))
            // 底下的弧：圆心 (12, 13.5)、半径 7.5，从左端经过最下面到右端（翻转的坐标里 90° 朝下）
            p.move(to: pt(4.5, 13.5))
            p.appendArc(withCenter: pt(12, 13.5), radius: 7.5 * k, startAngle: 180, endAngle: 0, clockwise: true)
            NSColor.black.setStroke()
            p.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }

    /// 「减弱动态效果」（测试里用 reduceMotionOverride 强制；nil = 跟系统）：和卡片视图同一个开关（AIMotion）
    static var reduceMotionOverride: Bool? {
        get { AIMotion.reduceMotionOverride }
        set { AIMotion.reduceMotionOverride = newValue }
    }
    static var reduceMotion: Bool { AIMotion.reduceMotion }

    private static var appIcons: [String: NSImage] = [:]
    /// 发起应用的图标（bundle id）；找不到返回 nil
    static func appIcon(_ bundleID: String) -> NSImage? {
        if let i = appIcons[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        appIcons[bundleID] = i
        return i
    }

    /// 「用时 12 秒」「用时 1 分 5 秒」
    static func duration(_ t: TimeInterval) -> String {
        let s = max(1, Int(t.rounded()))
        return s < 60 ? "\(s) 秒" : "\(s / 60) 分\(s % 60 == 0 ? "" : " \(s % 60) 秒")"
    }

    /// 块出现：从上面 10pt、96% 弹进来、淡入（440ms 弹簧，delay 给依次错开用）；减弱动态效果时只 150ms 淡入
    static func appear(_ v: NSView, delay: CFTimeInterval = 0) {
        guard let l = AIMotion.layer(v) else { return }
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = 1
        let g = CAAnimationGroup()
        if reduceMotion {
            g.animations = [o]
            g.duration = AIMotion.reducedFade
        } else {
            let t = CABasicAnimation(keyPath: "transform")
            // 翻转的图层：负数 = 往上
            t.fromValue = NSValue(caTransform3D: CATransform3DConcat(AIMotion.centered(0.96, in: l), CATransform3DMakeTranslation(0, -10, 0)))
            t.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            g.animations = [o, t]
            g.duration = AIMotion.appear
            g.timingFunction = AIMotion.spring
        }
        g.beginTime = CACurrentMediaTime() + delay
        g.fillMode = .backwards
        l.add(g, forKey: "appear")
    }
}

fileprivate typealias S = AgentShellStyle

// MARK: - 基础视图

class AgentShellFlipped: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 自己画的文字：好量大小、不吃点击
final class AgentShellText: AgentShellFlipped {
    var text: NSAttributedString {
        didSet { sizes.removeAll(); natural = nil; needsDisplay = true; setAccessibilityValue(text.string) }
    }
    let wraps: Bool
    private var sizes: [CGFloat: CGSize] = [:]
    private var natural: CGSize?

    init(_ text: NSAttributedString = NSAttributedString(), wraps: Bool = false) {
        self.text = text
        self.wraps = wraps
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text.string)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var naturalSize: CGSize {
        if let natural { return natural }
        let r = text.boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let s = CGSize(width: ceil(r.width), height: ceil(r.height))
        natural = s
        return s
    }

    /// 最宽 w 时的大小（单行：实际宽度但不超过 w；换行：按 w 折行后的高度）
    func size(_ w: CGFloat) -> CGSize {
        let w = max(1, w)
        if !wraps { let n = naturalSize; return CGSize(width: min(n.width, w), height: n.height) }
        if let s = sizes[w] { return s }
        let r = text.boundingRect(with: CGSize(width: w, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let s = CGSize(width: min(ceil(r.width), w), height: ceil(r.height))
        sizes[w] = s
        return s
    }

    override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class AgentShellImage: NSImageView {
    convenience init(symbol: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor) {
        self.init(frame: .zero)
        image = S.symbol(symbol, size, weight)
        imageScaling = .scaleNone
        contentTintColor = color
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 能点的一块：按下变色、缩一下（AIMotion.press），在里面松开才算（随航触摸转来的也是鼠标事件）；无障碍按下走同一个回调
class AgentShellTap: AgentShellFlipped {
    var onPress: (() -> Void)?
    var enabled = true { didSet { setAccessibilityEnabled(enabled); updateLook() } }
    var baseColor: NSColor = .clear { didSet { updateLook() } }
    var hoverColor: NSColor? = DSCard.hover { didSet { updateLook() } }
    var pressColor: NSColor? = DSCard.press { didSet { updateLook() } }
    /// 按下缩到多少（nil = 按宽度：小的 93%、整行 98%）；pressScales = false 时不缩（过程块那种整行开合的，照稿里只变淡）
    var pressScale: CGFloat?
    var pressScales = true
    private var pressed = false {
        didSet {
            guard pressed != oldValue else { return }
            updateLook()
            if pressScales { AIMotion.press(layer, down: pressed, scale: pressScale) }
            else if !S.reduceMotion { alphaValue = pressed ? 0.8 : 1 }
        }
    }
    private var hovering = false { didSet { if hovering != oldValue { updateLook() } } }
    private var tracking = false

    init(label: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        if let label {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(label)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func updateLook() {
        let c: NSColor
        if pressed { c = pressColor ?? hoverColor ?? baseColor }
        else if hovering && enabled && onPress != nil { c = hoverColor ?? baseColor }
        else { c = baseColor }
        layer?.backgroundColor = c.cgColor
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard onPress != nil else { super.mouseDown(with: event); return }
        guard enabled else { return }
        tracking = true
        pressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard tracking else { super.mouseDragged(with: event); return }
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard tracking else { super.mouseUp(with: event); return }
        tracking = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        guard inside, enabled else { return }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled, let onPress else { return false }
        onPress()
        return true
    }
}

/// 小字按钮：「复制」「收起」「全部」（只有字，悬停浅底）
final class AgentShellTextButton: AgentShellTap {
    private let label = AgentShellText()
    private var normal: String
    private var token = 0

    init(_ title: String, size: CGFloat = 11.5) {
        normal = title
        super.init(label: title)
        label.text = S.text(title, S.font(size), S.t2)
        addSubview(label)
        layer?.cornerRadius = 9
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var preferredSize: CGSize { let s = label.naturalSize; return CGSize(width: s.width + 16, height: max(20, s.height + 4)) }

    /// 换成别的字（「插入到 Mail」「✓ 已插入到 Mail」）：之后 flash 也回到这个；同时是无障碍标签
    func setTitle(_ title: String, color: NSColor = AgentShellStyle.t2, symbol: String? = nil) {
        token += 1
        normal = title
        let f = (label.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? S.font(11.5)
        let t = NSMutableAttributedString()
        if let symbol { t.append(S.symbolText(symbol, f.pointSize - 1, color)); t.append(S.text(" ", f, color)) }
        t.append(S.text(title, f, color))
        label.text = t
        setAccessibilityLabel(title)
        needsLayout = true
    }

    /// 现在显示的字（测试用）
    var shownTitle: String { label.text.string }

    /// 换一下字（「已复制」），过一会儿换回来
    func flash(_ text: String, color: NSColor = AgentShellStyle.green) {
        token += 1
        let t = token
        let f = (label.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) ?? S.font(11.5)
        label.text = S.text(text, f, color)
        needsLayout = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.token == t else { return }
            self.label.text = S.text(self.normal, f, S.t2)
            self.needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let s = label.naturalSize
        label.frame = NSRect(x: 8, y: floor((bounds.height - s.height) / 2), width: min(s.width, bounds.width - 16), height: s.height)
    }
}

/// 彩虹细环转圈（稿里的 .spin）
final class AgentShellSpinner: AgentShellFlipped {
    private let ring = CALayer()

    init(side: CGFloat = 16) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        ring.frame = bounds
        let n = S.rainbow.count
        let c = CGPoint(x: side / 2, y: side / 2)
        for i in 0..<n {
            let s = CAShapeLayer()
            let p = CGMutablePath()
            p.addArc(center: c, radius: side / 2 - 1.2, startAngle: .pi * 2 * CGFloat(i) / CGFloat(n),
                     endAngle: .pi * 2 * CGFloat(i + 1) / CGFloat(n) + 0.06, clockwise: false)
            s.path = p
            s.strokeColor = S.rainbow[i].cgColor
            s.fillColor = nil
            s.lineWidth = side > 14 ? 2.2 : 2
            ring.addSublayer(s)
        }
        layer?.addSublayer(ring)
        spin()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); spin() }

    private func spin() {
        guard ring.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = Double.pi * 2
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        ring.add(a, forKey: "spin")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 一行里的小标签：「往前 2 轮」「你插了 1 句」「你插话」
final class AgentShellChip: AgentShellFlipped {
    private let label = AgentShellText()
    let outlined: Bool

    init(_ text: String, outlined: Bool = false, size: CGFloat = 11.5) {
        self.outlined = outlined
        super.init(frame: .zero)
        wantsLayer = true
        if outlined {
            layer?.borderWidth = 1
            layer?.borderColor = NSColor(white: 1, alpha: 0.2).cgColor
        } else {
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        }
        set(text, size: size)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ text: String, size: CGFloat = 11.5) {
        label.text = S.text(text, S.font(size), outlined ? S.t2 : S.t1)
        needsLayout = true
    }

    var height: CGFloat { outlined ? 18 : 22 }
    var preferredWidth: CGFloat { ceil(label.naturalSize.width) + (outlined ? 14 : 18) }

    /// 数字跳一下（往前 N 轮多了一轮）
    func pop() {
        guard let l = layer, !S.reduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 1.25
        a.toValue = 1
        a.stiffness = 300
        a.damping = 14
        a.duration = a.settlingDuration
        l.add(a, forKey: "pop")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let s = label.naturalSize
        label.frame = NSRect(x: floor((bounds.width - s.width) / 2), y: floor((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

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

// MARK: - 往前 N 轮

/// 「往前 N 轮」里一轮的摘要
struct AgentHistoryItem {
    var question: String
    var oneLine: String          // 结论的第一句
    var time: String             // 「10:24」
    var processTitle: String     // 「用了 3 个工具」
    var conclusion: NSAttributedString
    var cardLines: [String]      // 「· 日历：刚刚添加」
}

final class AgentHistoryBlock: AIGlassBlock {
    var onToggle: (() -> Void)?
    var onSelect: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?
    var onCopy: ((Int) -> Void)?
    /// 重说第 i 轮：tap / hold(down) / holdCancel / holdOutside 都转给外壳
    var onRevoice: ((Int) -> Void)?
    var onRevoiceHold: ((Int, Bool) -> Void)?
    var onRevoiceHoldCancel: ((Int) -> Void)?
    var onRevoiceHoldOutside: ((Bool) -> Void)?
    var canEdit = false

    private(set) var items: [AgentHistoryItem] = []
    private(set) var open = false
    private(set) var expanded: Int?
    private var subviewsBuilt: [NSView] = []
    private let head = AgentShellTap(label: "往前几轮")
    private let chip = AgentShellChip("")
    private let summary = AgentShellText()
    private let headRight = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 11, weight: .semibold, color: AgentShellStyle.t3)
    /// 一轮一行。内容没变的行一直留着用（收起时只是藏起来）：几百轮的对话每次开合、点开一轮都全部重建、重新量字要几百毫秒
    private var rows: [AgentShellTap] = []
    private var rowKeys: [String] = []
    private var full: NSView?
    private var lastCount = 0
    /// 展开时依次淡入的最多几行（露在眼前的；再往下的和前一行一起出来）
    static let staggeredRows = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        head.layer?.cornerRadius = 20
        head.hoverColor = nil
        head.pressColor = nil
        head.onPress = { [weak self] in self?.onToggle?() }
        head.addSubview(chip)
        head.addSubview(summary)
        head.addSubview(headRight)
        head.addSubview(chevron)
        contentView.addSubview(head)
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 40)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(items: [AgentHistoryItem], open: Bool, expanded: Int?) {
        let bump = items.count > lastCount && lastCount > 0
        lastCount = items.count
        // 展开 / 收起「往前 N 轮」、点开 / 收起其中一轮：在窗口里看得见时带开合动效（高度由外壳带着玻璃一起动）
        let newExpanded = open ? expanded : nil
        let animate = window?.isVisible == true && bounds.height > 0 && items.map(\.question) == self.items.map(\.question)
            && (open != self.open || newExpanded != self.expanded)
        let wasOpen = self.open
        let oldFrames = rows.map(\.frame), oldExtras = (full.map { [$0] } ?? []) + hairs
        // 收起之前：露在眼前的那几行和点开的那一轮各留一张静态图淡出（只拍露出来的），行本身藏起来留着下次用
        let view = viewport()
        if animate && wasOpen && !open { AIMotion.fadeOut(rows, in: contentView, within: view, remove: false) }
        self.items = items
        self.open = open
        self.expanded = newExpanded
        chip.set("往前 \(items.count) 轮")
        if bump { chip.pop() }
        summary.text = S.text(Self.summaryLine(items.map(\.question)), S.font(12.5), S.t3)
        headRight.text = S.text("收起", S.font(12), S.t3)
        summary.isHidden = open
        headRight.isHidden = !open
        chevron.image = S.symbol(open ? "chevron.up" : "chevron.down", 11, .semibold)
        head.setAccessibilityLabel(open ? "收起往前 \(items.count) 轮" : "往前 \(items.count) 轮")
        if animate { AIMotion.fadeOut(oldExtras, in: contentView, within: view) } else { oldExtras.forEach { $0.removeFromSuperview() } }
        full = nil
        hairs = []
        // 换掉的行（点开 / 收起的那一轮、内容变了的）：新的从它原来的位置挪过去，旧的直接拿掉
        var replaced: Set<Int> = []
        if open {
            var next: [AgentShellTap] = [], keys: [String] = []
            for (i, it) in items.enumerated() {
                let on = newExpanded == i
                let key = Self.rowKey(it, on: on)
                if i < rows.count, rowKeys[i] == key {
                    next.append(rows[i])
                } else {
                    if i < rows.count { rows[i].removeFromSuperview(); replaced.insert(i) }
                    let r = makeRow(it, index: i, on: on)
                    contentView.addSubview(r)
                    next.append(r)
                }
                keys.append(key)
                if on {
                    full = makeFull(it, index: i)
                    // 和前后几轮之间各一条细线（第一轮上面、最后一轮下面不画）
                    if i > 0 { hairs.append(makeHair()) }
                    if i < items.count - 1 { hairs.append(makeHair()) }
                }
            }
            rows.dropFirst(items.count).forEach { $0.removeFromSuperview() }
            rows = next
            rowKeys = keys
            if let full { contentView.addSubview(full) }
            hairs.forEach(contentView.addSubview)
        }
        // 收着的时候行不拿掉、不跟着改（下次展开时对一遍），只藏起来：看不见、点不到、读屏也不念
        rows.forEach { $0.isHidden = !open }
        invalidateIntrinsicContentSize()
        needsLayout = true
        guard animate else { return }
        // 新的先按最终位置排好：认得出的那几轮从原来的位置挪过去，新出来的淡入，拿掉的原处淡出，箭头转半圈。
        // 都只管露在眼前的：滚动区外面的几百行直接摆好，不排动效
        _ = layoutItems(contentView.bounds.width)
        let seen = { (f: NSRect) in view.map { f.intersects($0) } ?? true }
        if open != wasOpen {
            AIMotion.flipChevron(chevron)
            AIMotion.fadeIn(open ? headRight : summary, delay: 0)
            if open {
                var n = 0
                for r in rows where seen(r.frame) {
                    AIMotion.fadeIn(r, delay: 0.04 + Double(min(n, Self.staggeredRows)) * AIMotion.stagger / 2)
                    n += 1
                }
                (full.map { [$0] } ?? []).forEach { AIMotion.fadeIn($0) }
            }
        } else {
            for (i, r) in rows.enumerated() where i < oldFrames.count && (seen(oldFrames[i]) || seen(r.frame)) {
                if replaced.contains(i) || oldFrames[i] != r.frame { AIMotion.move(r, from: oldFrames[i]) }
            }
            ((full.map { [$0] } ?? []) + hairs).forEach { AIMotion.fadeIn($0) }
        }
    }

    /// 收着时标题右边那一行：只露得下几十个字，拼够了就停（几百轮全拼起来再量、再画，每次开合都白费几毫秒）
    static func summaryLine(_ questions: [String]) -> String {
        var s = ""
        for q in questions {
            if !s.isEmpty { s += " · " }
            s += S.oneLine(q)
            if s.count > 160 { break }
        }
        return s
    }

    private static func rowKey(_ it: AgentHistoryItem, on: Bool) -> String {
        [it.question, it.oneLine, it.time, on ? "1" : "0"].joined(separator: "\u{1}")
    }

    /// 一轮那一行：问题 · 结论第一句 · 时间。点开的那一轮问题整段折行写出来（说了一大段的，收着时只露得下一行）
    private func makeRow(_ it: AgentHistoryItem, index i: Int, on: Bool) -> AgentShellTap {
        let r = AgentShellTap(label: it.question)
        r.layer?.cornerRadius = 12
        r.baseColor = .clear          // 点开的那一轮不再垫一块底色（不在黑块里再套一个框）
        r.onPress = { [weak self] in self?.onSelect?(i) }
        let q = on ? AgentShellText(S.text(it.question, S.font(12.5, .medium), S.t1, wrap: true, lineHeight: Self.questionLineHeight), wraps: true)
                   : AgentShellText(S.text(it.question, S.font(12.5), S.t1))
        let a = AgentShellText(S.text(it.oneLine, S.font(12.5), S.t3))
        let t = AgentShellText(S.text(it.time, NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), S.t3))
        a.isHidden = on
        [q, a, t].forEach(r.addSubview)
        return r
    }

    /// 点开的那一轮问题折行时的行高（倍数）
    private static let questionLineHeight: CGFloat = 1.45
    /// 那一行问题第一行的高度（折行的字最后一行不带行距，只有一行时和收着的一样高）
    private static let questionFirstLine: CGFloat = AgentShellText(S.text("你 Ag", S.font(12.5, .medium), S.t1)).naturalSize.height

    /// 中间滚动区现在露出来的那一块（contentView 的坐标，上下各多留一点）；不在滚动区里就按窗口算；都没有 = nil（都算看得见）
    private func viewport() -> NSRect? {
        let clip: NSView? = enclosingScrollView?.contentView ?? window?.contentView
        guard let clip else { return nil }
        return contentView.convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -40)
    }

    private var hairs: [NSView] = []

    private func makeHair() -> NSView {
        let h = AgentShellFlipped()
        h.wantsLayer = true
        h.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        return h
    }

    /// 点开的一轮：做了什么 + 结论 + 那一轮的卡片标题（卡片在这里不能点）+ 修改 / 重说 / 复制。
    /// 平铺在黑块里（和问题那行左边对齐，不另垫底色、不套圆角框），和前后几轮之间用细线隔开
    private func makeFull(_ it: AgentHistoryItem, index i: Int) -> NSView {
        let box = AgentShellFlipped()
        box.wantsLayer = true
        let act = AgentShellText(S.text(it.processTitle, S.font(12), S.t3))
        act.isHidden = it.processTitle.isEmpty         // 没用工具的一轮不写「做了什么」
        let body = AgentAnswerView()
        body.setText(it.conclusion)
        let cards = AgentShellText(S.text(it.cardLines.joined(separator: "\n"), S.font(12.5), S.t2, wrap: true, lineHeight: 1.6), wraps: true)
        cards.isHidden = it.cardLines.isEmpty
        let edit = AnswerIconButton(symbol: "pencil", label: "修改这句", pointSize: 10.5)
        edit.title = "修改"
        edit.onTap = { [weak self] in self?.onEdit?(i) }
        let revoice = AnswerIconButton(symbol: "mic", onSymbol: "mic.fill", label: "重说这句", pointSize: 10.5)
        revoice.title = "重说"
        revoice.onTap = { [weak self] in self?.onRevoice?(i) }
        revoice.onHold = { [weak self] down in self?.onRevoiceHold?(i, down) }
        revoice.onHoldCancel = { [weak self] in self?.onRevoiceHoldCancel?(i) }
        revoice.onHoldOutside = { [weak self] out in self?.onRevoiceHoldOutside?(out) }
        revoice.onColor = .systemRed
        let copy = AnswerIconButton(symbol: "doc.on.doc", label: "复制这一轮的回答", pointSize: 10.5)
        copy.title = "复制"
        copy.onTap = { [weak self, weak copy] in
            self?.onCopy?(i)
            copy?.flash(symbol: "checkmark", tint: AgentShellStyle.green)
        }
        for b in [edit, revoice, copy] { b.baseTint = S.t2; b.layer?.cornerRadius = 11 }
        edit.isHidden = !canEdit
        revoice.isHidden = !canEdit
        [act, body, cards, edit, revoice, copy].forEach(box.addSubview)
        box.setAccessibilityElement(false)
        return box
    }

    // 「往前 N 轮 · 收起」那一行跟着内容滚，不自己吸顶：滚过了顶边由外壳在中间滚动区顶上钉一条「收起」
    // （AgentStickyCollapseBar，过程也用它）；两边都吸顶时两条「收起」上下叠着露出来
    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        let rowH: CGFloat = 40
        head.frame = NSRect(x: 0, y: 0, width: w, height: rowH)
        let cw = chip.preferredWidth
        chip.frame = NSRect(x: 9, y: (rowH - chip.height) / 2, width: cw, height: chip.height)
        chevron.frame = NSRect(x: w - 12 - 15, y: (rowH - 15) / 2, width: 15, height: 15)
        let sx = 9 + cw + 10
        let ss = summary.size(max(0, chevron.frame.minX - 8 - sx))
        summary.frame = NSRect(x: sx, y: floor((rowH - ss.height) / 2), width: ss.width, height: ss.height)
        let hs = headRight.naturalSize
        headRight.frame = NSRect(x: chevron.frame.minX - 6 - hs.width, y: floor((rowH - hs.height) / 2), width: hs.width, height: hs.height)
        guard open else { return rowH }
        var y = rowH
        var hairIndex = 0
        func hair() {
            guard hairIndex < hairs.count else { return }
            y += 5
            hairs[hairIndex].frame = NSRect(x: 17, y: y, width: max(0, w - 34), height: 1)
            hairIndex += 1
            y += 1 + 5
        }
        for (i, r) in rows.enumerated() {
            var rh: CGFloat = 34
            if expanded == i && i > 0 { hair() }
            let rw = w - 10
            let parts = r.subviews.compactMap { $0 as? AgentShellText }
            if parts.count == 3 {
                let (q, a, t) = (parts[0], parts[1], parts[2])
                let ts = t.naturalSize
                t.frame = NSRect(x: rw - 12 - ts.width, y: floor((rh - ts.height) / 2), width: ts.width, height: ts.height)
                if q.wraps {
                    // 点开的那一轮：问题整段折行，行跟着变高；第一行和时间对齐（单行时和收着的一样高）
                    let qs = q.size(max(10, t.frame.minX - 10 - 12))
                    let top = floor((rh - Self.questionFirstLine) / 2)
                    q.frame = NSRect(x: 12, y: top, width: qs.width, height: qs.height)
                    rh = max(rh, top + qs.height + top)
                } else {
                    let qs = q.size((rw - 24) * 0.46)
                    q.frame = NSRect(x: 12, y: floor((rh - qs.height) / 2), width: qs.width, height: qs.height)
                }
                let ax = q.frame.maxX + 10
                let asz = a.size(max(0, t.frame.minX - 10 - ax))
                a.frame = NSRect(x: ax, y: floor((rh - asz.height) / 2), width: asz.width, height: asz.height)
            }
            r.frame = NSRect(x: 5, y: y, width: rw, height: rh)
            y += rh
            if expanded == i, let full {
                let fh = layoutFull(full, width: w - 10)
                full.frame = NSRect(x: 5, y: y, width: w - 10, height: fh)
                y += fh
                if i < rows.count - 1 { hair() }
            }
        }
        return y + 6
    }

    private func layoutFull(_ box: NSView, width w: CGFloat) -> CGFloat {
        let v = box.subviews
        guard v.count == 6, let act = v[0] as? AgentShellText, let body = v[1] as? AgentAnswerView,
              let cards = v[2] as? AgentShellText else { return 0 }
        let inner = w - 24
        var y: CGFloat = 0
        if !act.isHidden {
            let asz = act.size(inner)
            act.frame = NSRect(x: 12, y: y, width: asz.width, height: asz.height)
            y += asz.height + 6
        }
        let bh = body.measure(width: inner)
        body.frame = NSRect(x: 12, y: y, width: inner, height: bh)
        y += bh
        if !cards.isHidden {
            let cs = cards.size(inner)
            cards.frame = NSRect(x: 12, y: y + 4, width: cs.width, height: cs.height)
            y += cs.height + 4
        }
        y += 6
        // 按钮那行：图标和上面的字左边对齐（按钮自己左右各有一点留白）
        var x: CGFloat = 4
        for b in v[3...].compactMap({ $0 as? AnswerIconButton }) where !b.isHidden {
            let bw = b.preferredWidth
            b.frame = NSRect(x: x, y: y, width: bw, height: 22)
            x += bw + 2
        }
        return y + 22 + 4
    }
}

// MARK: - 过程块：这一轮在做什么（工具小图标 + 粗标题 + 灰字 + 转圈 / 箭头），点开看每一步

/// 这一轮是在别的窗口长按、接进这个对话的（审阅页 #route）：过程块第一行「接着问 · 带上了 Numbers「Q4 预算」的内容」+「改成新对话」
struct AgentRoundVia: Equatable {
    /// 标签第一段的颜色：接着问 绿 / 拿不准 琥珀 / 主会话 白（照稿里 .viar em.vj / .vg / .vm）
    enum Tone: Equatable { case sure, unsure, main }
    /// 「接着问」「拿不准 · 先接着问」「主会话 · 接着问」（AgentRouter.carriedParts）
    var label: String
    /// 带上的地方（「Numbers「Q4 预算」」「访达 窗口」）；nil = 不知道长按在哪
    var place: String?
    var tone: Tone = .sure
    /// 那次长按的应用（行首的小图标）
    var bundleID: String?

    /// 整行字
    var text: String { place.map { label + Self.lead + $0 + Self.tail } ?? label }
    /// 和 AgentRouter.carriedText 一样（外壳不依赖判断逻辑）
    static let lead = " · 带上了 ", tail = "的内容"
}

struct AgentProcessModel {
    /// 计划里一件：还没卡片 / 有结果了 ✓ / 等你拍板（琥珀点）/ 你点的交回 Agent 在做（转圈）/ 没办成（琥珀 !）
    enum ChipState { case done, wait, todo, running, failed }
    struct Chip: Equatable {
        var title: String
        var state: ChipState
        /// 它那张卡没看过：后面一个蓝点
        var unseen = false
    }
    struct Interjection: Equatable { var text: String; var reply: String?; var cut: Bool }
    /// 最近那句插话是长按说的、被接进了这个正在跑的对话：给一个「改成新对话」（其实是想另起一件事）
    var interjectionSplit = false
    var icons: [String] = []
    var title = ""
    var sub = ""
    var spinning = false
    var waiting = false
    var expanded = false
    var chips: [Chip] = []
    var interjections: [Interjection] = []
    var interjectionsOpen = false
    /// 这一轮的过程（按先后）：思考、计划在最前，再是工具每一步、Agent 过程中说的话（AgentNoteView .progress）、出错 / 权限那几行。
    /// 点开时排成一条：说的话整段写出来，两句话之间的工具调用折成一行「N 步 · …」（点了在原处展开这一段）
    var steps: [AgentItemView] = []
    /// 子 Agent 里的每一步：按发起它的那一步（steps 里的一个工具行）的 toolID 挂着。不是主 Agent 的一步：
    /// 那一步下面一行「子任务 · N 步」，点了在它下面展开；几步、几段都只数主 Agent 的
    var subSteps: [String: [AgentToolRow]] = [:]
    /// Agent 正在跑这一轮：点开时最下面一行写此刻在做什么（转圈 + 这一步，右边这一段已经几步）；nil = 没在跑
    var live: String?
    /// 点开时标题那行写什么（nil = 照 title）：在跑时眼前这一步已经写在最下面那行，标题只写「进行中」
    var openTitle: String?
    var elapsed: String?
    /// 接进来的这一轮：第一行「接着问 · 带上了 …」+「改成新对话」
    var via: AgentRoundVia?
    /// 直接回答的一轮（没用工具、没别的可写）：只有接进来那一行，不写标题，薄薄一条
    var headless = false
}

/// 过程块里一段可能很长的字（Agent 过程中说的话、插话的回复）：整段折行写出来；超过 limitLines 行时先只露前 foldLines 行
/// （最后一行末尾「…」），下面一小行「展开全文」—— 点这段字本身展开 / 收起，不留点不开的省略号
final class AgentFoldText: AgentShellTap {
    let textView = AgentShellText(wraps: true)
    /// 字上面一小行（「↪ 回你插的话」）；nil = 没有
    private let captionView = AgentShellText(wraps: true)
    private let hint = AgentShellText()
    private let hintIcon = AgentShellImage(symbol: "chevron.down", size: 8.5, weight: .semibold, color: AgentShellStyle.t3)
    let foldLines: Int
    let limitLines: Int
    /// 点开了（整段都露出来）
    var open = false
    /// 长到要折（只看行数，开没开都算）
    private(set) var foldable = false
    var onToggle: (() -> Void)?
    private var shown: (String, NSColor, CGFloat)?
    private var linesHeight: [Int: CGFloat] = [:]

    init(foldLines: Int, limitLines: Int) {
        self.foldLines = foldLines
        self.limitLines = max(foldLines, limitLines)
        super.init(label: nil)
        hoverColor = NSColor(white: 1, alpha: 0.04)
        pressColor = NSColor(white: 1, alpha: 0.07)
        pressScales = false
        layer?.cornerRadius = 6
        hint.isHidden = true
        hintIcon.isHidden = true
        captionView.isHidden = true
        [captionView, textView, hint, hintIcon].forEach(addSubview)
    }

    /// 字上面那一小行（nil = 不要；前面自己加 ↪）
    var caption: String? {
        didSet {
            guard caption != oldValue else { return }
            captionView.isHidden = caption == nil
            guard let s = caption else { return }
            let t = NSMutableAttributedString(attributedString: S.symbolText("arrow.turn.down.right", 10, S.t3, wrap: true, lineHeight: 1.35))
            t.append(S.text(" " + s, S.font(11.5), S.t3, wrap: true, lineHeight: 1.35))
            captionView.text = t
            captionView.setAccessibilityValue(s)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 换字（一样的就不动：流式输出时每 40ms 刷一次）
    func set(_ s: String, font: NSFont, color: NSColor, lineHeight: CGFloat) {
        if let o = shown, o.0 == s, o.1 == color, o.2 == font.pointSize { return }
        shown = (s, color, font.pointSize)
        textView.text = S.text(s, font, color, wrap: true, lineHeight: lineHeight)
        linesHeight = [:]
    }

    /// 现在只露了一截（测试用）
    var isCut: Bool { foldable && !open }
    var fullText: String { textView.text.string }

    /// 宽 w 时排好里面、返回高度
    func measure(_ w: CGFloat) -> CGFloat {
        var top: CGFloat = 0
        if !captionView.isHidden {
            let cs = captionView.size(w)
            captionView.frame = NSRect(x: 0, y: 0, width: w, height: cs.height)
            top = cs.height + 2
        }
        let full = textView.size(w)
        foldable = full.height > lines(limitLines) + 1
        let th = foldable && !open ? min(full.height, lines(foldLines)) : full.height
        textView.frame = NSRect(x: 0, y: top, width: w, height: th)
        var h = top + th
        hint.isHidden = !foldable
        hintIcon.isHidden = !foldable
        onPress = foldable ? { [weak self] in self?.flip() } : nil
        setAccessibilityElement(foldable)
        if foldable {
            setAccessibilityRole(.button)
            setAccessibilityLabel(open ? "收起这段" : "展开这段全文")
            hint.text = S.text(open ? "收起" : "展开全文", S.font(11.5), S.t3)
            hintIcon.image = S.symbol(open ? "chevron.up" : "chevron.down", 8.5, .semibold)
            let hs = hint.naturalSize
            hint.frame = NSRect(x: 0, y: h + 2, width: hs.width, height: hs.height)
            hintIcon.frame = NSRect(x: hs.width + 3, y: h + 2 + floor((hs.height - 10) / 2), width: 10, height: 10)
            h += 2 + hs.height
        }
        return h
    }

    /// n 行字有多高（按带汉字的一行量：汉字走 PingFang，比西文的行高高一截）
    private func lines(_ n: Int) -> CGFloat {
        if let v = linesHeight[n] { return v }
        guard textView.text.length > 0 else { return 0 }
        let attrs = textView.text.attributes(at: 0, effectiveRange: nil)
        let probe = NSAttributedString(string: Array(repeating: "国A", count: n).joined(separator: "\n"), attributes: attrs)
        let v = ceil(probe.boundingRect(with: CGSize(width: 1e4, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        linesHeight[n] = v
        return v
    }

    private func flip() {
        open.toggle()
        onToggle?()
    }
}

/// 过程块里折起来的一段工具调用：「› 12 步 · 读取 …、搜索：…」（一行，放不下尾部省略：点这一行就在下面展开这一段的每一步）；
/// 也用作一步下面「子任务 · 37 步 · 正在：…」那一行（那一步发起的子 Agent 做的每一步，点了在它下面展开）；
/// live = 这一轮还在跑时最下面那行：转圈 + 此刻这一步（整段折行，不省略）+ 右边「这一段 N 步」，下面一小行子任务在做什么
final class AgentRunLine: AgentShellTap {
    private let chevron = AgentShellImage(symbol: "chevron.right", size: 9, weight: .bold, color: AgentShellStyle.t3)
    private let label = AgentShellText()
    private let spinner: AgentShellSpinner?
    private let liveText = AgentShellText(wraps: true)
    private let liveSub = AgentShellText(wraps: true)
    private let count = AgentShellText()
    let live: Bool
    private(set) var open = false
    private(set) var steps = 0

    init(live: Bool = false) {
        self.live = live
        spinner = live ? AgentShellSpinner(side: 12) : nil
        super.init(label: "一段")
        hoverColor = NSColor(white: 1, alpha: 0.06)
        pressColor = NSColor(white: 1, alpha: 0.1)
        pressScales = false
        layer?.cornerRadius = 7
        addSubview(chevron)
        if let spinner {
            [spinner, liveText, liveSub, count].forEach(addSubview)
            liveSub.isHidden = true
        } else {
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 这一行写的字（测试用）
    var line: String {
        live ? liveText.text.string + (steps > 0 ? " · " + count.text.string : "") + (liveSub.isHidden ? "" : " / " + liveSub.text.string) : label.text.string
    }

    /// 折起来的一段：「12 步」（extra：「 · 2 个子任务」）+ 用到的前几样
    func setFold(steps n: Int, hint: String, open o: Bool, extra: String? = nil) {
        open = o
        steps = n
        let s = NSMutableAttributedString(attributedString: S.text("\(n) 步", S.font(12, .medium), S.t2))
        if let extra { s.append(S.text(" · " + extra, S.font(12), S.t2)) }
        if !hint.isEmpty { s.append(S.text(" · " + hint, S.font(12), S.t3)) }
        if !label.text.isEqual(to: s) { label.text = s }
        setAccessibilityLabel("\(n) 步" + (extra.map { "，" + $0 } ?? "") + (hint.isEmpty ? "" : "：" + hint))
        setAccessibilityHelp(o ? "收起这一段" : "展开这一段的每一步")
    }

    /// 一步下面那一行：它发起的子 Agent 做了几步；在做时写正在做的那一步，做完了写用到的前几样
    func setGroup(steps n: Int, now: String?, hint: String, open o: Bool) {
        open = o
        steps = n
        let s = NSMutableAttributedString(attributedString: S.text("子任务 · \(n) 步", S.font(12, .medium), S.t2))
        if let now { s.append(S.text(" · 正在：" + now, S.font(12), S.t3)) } else if !hint.isEmpty { s.append(S.text(" · " + hint, S.font(12), S.t3)) }
        if !label.text.isEqual(to: s) { label.text = s }
        setAccessibilityLabel("子任务 · \(n) 步" + (now.map { "，正在：" + $0 } ?? (hint.isEmpty ? "" : "：" + hint)))
        setAccessibilityHelp(o ? "收起子任务的每一步" : "展开子任务的每一步")
    }

    /// sub：标题下面一小行（这一步发起的子 Agent 在做什么），nil = 没有
    func setLive(_ title: String, steps n: Int, open o: Bool, sub: String? = nil) {
        open = o
        steps = n
        let t = S.text(title, S.font(12.5, .medium), S.t1, wrap: true, lineHeight: 1.35)
        if !liveText.text.isEqual(to: t) { liveText.text = t }
        let c = S.text("这一段 \(n) 步", S.font(12), S.t3)
        if !count.text.isEqual(to: c) { count.text = c }
        liveSub.isHidden = sub == nil
        if let sub {
            let st = S.text(sub, S.font(12), S.t3, wrap: true, lineHeight: 1.35)
            if !liveSub.text.isEqual(to: st) { liveSub.text = st }
        }
        setAccessibilityLabel("现在：" + title + (sub.map { "，" + $0 } ?? "") + (n > 0 ? "，这一段 \(n) 步" : ""))
        setAccessibilityHelp(n == 0 ? "" : o ? "收起这一段" : "展开这一段的每一步")
    }

    /// 宽 w 时排好里面、返回高度
    func measure(_ w: CGFloat) -> CGFloat {
        chevron.image = S.symbol(open ? "chevron.down" : "chevron.right", 9, .bold)
        guard live, let spinner else {
            let h: CGFloat = 24
            chevron.frame = NSRect(x: 4, y: 6, width: 12, height: 12)
            let ls = label.size(max(10, w - 22 - 8))
            label.frame = NSRect(x: 22, y: floor((h - ls.height) / 2), width: ls.width, height: ls.height)
            return h
        }
        chevron.isHidden = steps == 0
        count.isHidden = steps == 0
        let cs = count.isHidden ? .zero : count.naturalSize
        let right = w - 6 - (chevron.isHidden ? 0 : 16) - (count.isHidden ? 0 : cs.width + 8)
        let tw = max(10, right - 22)
        let ts = liveText.size(tw)
        var h = max(24, ts.height + 8)
        spinner.frame = NSRect(x: 4, y: 6, width: 12, height: 12)
        liveText.frame = NSRect(x: 22, y: ts.height + 8 > 24 ? 4 : floor((24 - ts.height) / 2), width: tw, height: ts.height)
        if !liveSub.isHidden {
            let ss = liveSub.size(max(10, w - 6 - 22))
            liveSub.frame = NSRect(x: 22, y: liveText.frame.maxY + 1, width: ss.width, height: ss.height)
            h = max(h, liveSub.frame.maxY + 4)
        }
        var x = w - 6
        if !chevron.isHidden { x -= 12; chevron.frame = NSRect(x: x, y: 6, width: 12, height: 12); x -= 4 }
        if !count.isHidden { count.frame = NSRect(x: x - cs.width, y: floor((24 - cs.height) / 2), width: cs.width, height: cs.height) }
        return h
    }
}

/// 插话下面那一行：↪ + Agent 接到这句以后说的第一段话（整段折行，长的先露 3 行、点这段展开）；还没回时转圈
final class AgentReplyRow: AgentShellFlipped {
    let lead: NSView
    let text: AgentFoldText
    init(lead: NSView, text: AgentFoldText) {
        self.lead = lead
        self.text = text
        super.init(frame: .zero)
        addSubview(lead)
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
}

final class AgentProcessBlock: AIGlassBlock {
    var onToggle: (() -> Void)?
    var onToggleInterjections: (() -> Void)?
    /// 点了计划里的第 i 件：带你去看它那张卡
    var onChip: ((Int) -> Void)?
    /// 点了第一行的「改成新对话」
    var onSplit: (() -> Void)?
    /// 点了插话那行的「改成新对话」（最近那句插话其实是想另起一个对话）
    var onSplitInterjection: (() -> Void)?
    /// 块里自己开合了一截（一段的每一步、后面再放一批、一段长的话、插话的回复）：外壳重排，高度带着玻璃一起动
    var onLayoutChange: (() -> Void)?
    private let intsSplit = AgentShellTap(label: "把这句插话改成新对话")
    private let intsSplitLabel = AgentShellText()

    private var model = AgentProcessModel()
    private let head = AgentShellTap(label: "过程")
    private var icons: [NSView] = []
    private let title = AgentShellText()
    private let sub = AgentShellText()
    private let spinner = AgentShellSpinner(side: 16)
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 12, weight: .semibold, color: AgentShellStyle.t3)
    private let waitDot = AgentShellFlipped()
    private var chips: [AgentShellTap] = []
    private let intsHead = AgentShellTap(label: "插话")
    private let intsChip = AgentShellChip("", outlined: true, size: 10.5)
    private let intsText = AgentShellText()
    private let intsChevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private var intsRows: [NSView] = []
    /// 插话的回复点开看全文的那几句（第几句插话）：回复边写边更新时那几行会重建，开着的照旧开着
    private var openReplies = Set<Int>()
    private let stepsLine = AgentShellFlipped()
    private let metaline = AgentShellText()

    // 点开以后排成一条：Agent 过程中说的话整段写出来（旧的淡、最新的亮），两句话之间的工具调用折成一行「N 步 · …」，
    // 点了在原处展开这一段的每一步；在跑时最下面一行是此刻在做什么、这一段已经几步
    /// 一段一次最多放进窗口多少步：几百步的一段全放进来，点一下要卡一两秒（每一行都要进窗口、排版、淡入淡出），
    /// 之后系统画这几百层还要再卡几秒。只放这一段最后的一批（最新的在最下面），更早的收成最上面一行「前面还有 N 步」，点了往前再放一批
    static let stepPage = 40
    /// 一次最多放多少句说的话（连同它们之间折起来的那几行）：只放最后这些，更早的收成最上面一行「更早的 N 句话」，点了再放一批
    static let messagePage = 20
    /// 点开的那一段，每一步往里缩一点（看得出是哪一行底下的）
    static let stepIndent: CGFloat = 16
    /// 一步下面「子任务 · N 步」那一行缩进多少（箭头对着那一步的标题），子任务里的每一步再往里缩
    static let groupIndent: CGFloat = 30
    static let subIndent: CGFloat = 40
    /// 点了「更早的 N 句话」：新放进来的那一批有多高（外壳重排后把滚动位置往下挪这么多，眼前那几行留在原处）
    var onEarlierSteps: ((CGFloat) -> Void)?
    private let earlier = AgentShellTap(label: "更早的话")
    private let earlierText = AgentShellText()
    private enum Piece {
        /// 思考、计划、出错 / 权限那几行：原样放
        case item(AgentItemView)
        /// 「更早的 N 句话」
        case earlier
        /// Agent 过程中说的一段话
        case message(AgentFoldText)
        /// 折起来的一段 / 在跑时最下面那行（x = 0）；一步下面「子任务 · N 步」那一行（x = groupIndent）
        case run(AgentRunLine, CGFloat)
        /// 点开那一段里的每一步（x = stepIndent）；点开的子任务里的每一步（x = subIndent）
        case step(AgentItemView, CGFloat)
        /// 点开那一段 / 子任务最上面「前面还有 N 步」
        case more(AgentShellTap, CGFloat)
    }
    private struct Run { var key: String; var tools: [AgentToolRow]; var live: Bool }
    private enum Entry { case pinned(AgentItemView), item(AgentItemView), message(AgentNoteView), run(Run) }
    private var pieces: [Piece] = []
    private var msgViews: [ObjectIdentifier: AgentFoldText] = [:]
    private var runLines: [String: AgentRunLine] = [:]
    private var runMores: [String: AgentShellTap] = [:]
    /// 点过的段：开着 / 收着（没点过的按默认：整轮只有这一段、一句话都没说、又不在跑时开着，别的都折着）
    private var runOpen: [String: Bool] = [:]
    /// 开着的段要放多少步（stepPage 的倍数；没记 = 一批）
    private var runLimit: [String: Int] = [:]
    /// 开着的段从第几步放起（点开时定下：最后一批；之后新来的接在后面、前面放进来的不动；点「前面还有」往前挪一批）
    private var runFrom: [String: Int] = [:]
    /// 开着的段最下面那一行（点开时带你看到这里：最新的一步）
    private var runTail: [String: NSView] = [:]
    /// 刚点开了一段、前面还有没放进来的：最新的那一步在这一行，外壳把它滚到眼前（收到的是过程块里的那一行）
    var onShowLatest: ((NSView) -> Void)?
    private let liveLine = AgentRunLine(live: true)
    /// 点开以后从哪一句话开始放（anchored 之后不再变，跑着时新来的接在后面；nil = 从头放）
    private var firstMessage: ObjectIdentifier?
    private var anchored = false
    private var hiddenMessages = 0
    /// 说了几句、主 Agent 做了几步（子 Agent 里的不算）、有几步发起了子 Agent
    private var said = 0, toolCount = 0, groupCount = 0
    /// 回复已经作为一段话排在下面那一条里的插话（第几句）：插话那行下面不再重复写一遍回复
    private var streamReplies = Set<Int>()
    /// 这一次 update 是块里自己开合的（一段、再放一批、长的话、插话的回复）：新出来的淡入、拿掉的原处淡出
    private var animateBody = false
    private var lastTitle = ""
    // 接进来的这一轮：第一行（应用小图标 · 「接着问 · 带上了 …」·「改成新对话」），下面一条细线
    private let viaRow = AgentShellFlipped()
    private let viaIcon = NSImageView()
    /// 长的窗口标题最多折成 2 行（第 2 行放不下尾部省略），不再一行截断
    private let viaText = AgentShellText(wraps: true)
    let splitButton = AgentShellTap(label: "改成新对话")
    private let splitLabel = AgentShellText()
    private let viaHair = AgentShellFlipped()
    // 各部分上次画的是什么：流式输出时每 40ms 刷一次，没变的部分不重建（转圈不会一直重启）
    private var iconsKey = ""
    private var chipsKey = ""
    private var intsKey = ""
    private var viaShown: AgentRoundVia?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        viaIcon.wantsLayer = true
        viaIcon.layer?.cornerRadius = 4
        viaIcon.layer?.cornerCurve = .continuous
        viaIcon.layer?.masksToBounds = true
        splitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)     // 和 AgentRouter.splitTitle 一样（外壳不依赖判断逻辑）
        splitButton.addSubview(splitLabel)
        splitButton.baseColor = NSColor(white: 1, alpha: 0.1)
        splitButton.hoverColor = NSColor(white: 1, alpha: 0.17)
        splitButton.pressColor = NSColor(white: 1, alpha: 0.24)
        splitButton.setAccessibilityHelp("停掉这一轮，原对话回到问之前，这句在长按的地方另开一个新对话")
        splitButton.toolTip = "停掉这一轮，原对话回到问之前，这句在长按的地方另开"
        splitButton.onPress = { [weak self] in self?.onSplit?() }
        viaHair.wantsLayer = true
        viaHair.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        [viaIcon, viaText, splitButton].forEach(viaRow.addSubview)
        intsSplitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)
        intsSplit.addSubview(intsSplitLabel)
        intsSplit.layer?.cornerRadius = 11
        intsSplit.baseColor = NSColor(white: 1, alpha: 0.1)
        intsSplit.hoverColor = NSColor(white: 1, alpha: 0.16)
        intsSplit.pressColor = NSColor(white: 1, alpha: 0.22)
        intsSplit.toolTip = "这句不是对这个对话说的：从这里拿掉，另开一个新对话"
        intsSplit.onPress = { [weak self] in self?.onSplitInterjection?() }
        intsSplit.isHidden = true
        contentView.addSubview(viaRow)
        contentView.addSubview(viaHair)
        viaRow.isHidden = true
        viaHair.isHidden = true
        head.hoverColor = nil
        head.pressColor = nil
        head.pressScales = false        // 整行开合：照稿里 .act-row:active 只变淡，不缩
        head.onPress = { [weak self] in self?.onToggle?() }
        [title, sub, spinner, chevron, waitDot].forEach(head.addSubview)
        waitDot.wantsLayer = true
        waitDot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.cornerRadius = 4
        waitDot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.shadowOpacity = 1
        waitDot.layer?.shadowRadius = 5
        waitDot.layer?.shadowOffset = .zero
        contentView.addSubview(head)
        intsHead.hoverColor = nil
        intsHead.pressColor = nil
        intsHead.pressScales = false
        intsHead.onPress = { [weak self] in self?.onToggleInterjections?() }
        [intsChip, intsText, intsChevron].forEach(intsHead.addSubview)
        contentView.addSubview(intsHead)
        stepsLine.wantsLayer = true
        stepsLine.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        contentView.addSubview(stepsLine)
        contentView.addSubview(metaline)
        earlier.addSubview(earlierText)
        earlier.layer?.cornerRadius = 8
        earlier.baseColor = NSColor(white: 1, alpha: 0.05)
        earlier.hoverColor = NSColor(white: 1, alpha: 0.1)
        earlier.pressColor = NSColor(white: 1, alpha: 0.15)
        earlier.pressScale = 0.985
        earlier.isHidden = true
        earlier.onPress = { [weak self] in self?.showEarlierMessages() }
        contentView.addSubview(earlier)
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("过程")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var currentTitle: String { model.title }
    var currentSub: String { model.sub }

    // MARK: 测试用

    /// 标题那行现在写的字（点开着在跑时是「进行中」+ 说了几句、做了几步）
    var shownTitle: String { title.text.string }
    var shownSub: String { sub.isHidden ? "" : sub.text.string }
    /// 没放进来的更早的话有几句
    var hiddenMessageCount: Int { model.expanded ? hiddenMessages : 0 }
    var earlierButton: AgentShellTap { earlier }
    var earlierTitle: String { earlierText.text.string }
    /// 现在放进窗口的每一步（点开了的那几段里的）
    var shownSteps: [AgentItemView] { pieces.compactMap { if case .step(let v, _) = $0 { return v }; return nil } }
    var shownStepCount: Int { shownSteps.count }
    /// 折起来的那几行（按先后，不含在跑时最下面那行）
    var runLineViews: [AgentRunLine] { pieces.compactMap { if case .run(let l, let x) = $0, l !== liveLine, x == 0 { return l }; return nil } }
    /// 一步下面「子任务 · N 步」那几行（按先后）
    var groupLineViews: [AgentRunLine] { pieces.compactMap { if case .run(let l, let x) = $0, x > 0 { return l }; return nil } }
    /// 在跑时最下面那行（没放 = nil）
    var liveLineView: AgentRunLine? { pieces.contains { if case .run(let l, _) = $0 { return l === liveLine }; return false } ? liveLine : nil }
    /// 说的话（按先后，放进来的）
    var messageViews: [AgentFoldText] { pieces.compactMap { if case .message(let v) = $0 { return v }; return nil } }
    /// 点开的段最上面「前面还有 N 步」
    var moreButtons: [AgentShellTap] { pieces.compactMap { if case .more(let b, _) = $0 { return b }; return nil } }
    /// 插话下面的回复
    var replyViews: [AgentFoldText] { intsRows.compactMap { ($0 as? AgentReplyRow)?.text } }
    /// 点开后这一条从上到下：说的话「说：」、折着 / 开着的段「› / ⌄ N 步 · …」、每一步「· 」、在跑的那行「◌ 」、更早的话「↑ 」
    var streamLines: [String] {
        pieces.map { p in
            switch p {
            case .item(let v): return "□ " + ((v as? AgentNoteView)?.text ?? String(describing: type(of: v)))
            case .earlier: return "↑ " + earlierTitle
            case .message(let v): return "说" + (v.caption.map { "（↪ \($0)）" } ?? "") + "：" + v.fullText
            case .run(let l, let x): return (x > 0 ? "  " : "") + (l === liveLine ? "◌ " + l.line : (l.open ? "⌄ " : "› ") + l.line)
            case .step(let v, let x): return (x > Self.stepIndent ? "    · " : "· ") + ((v as? AgentToolRow)?.titleText ?? (v as? AgentNoteView)?.text ?? "")
            case .more(let b, let x): return (x > Self.stepIndent ? "    ＋ " : "＋ ") + (b.accessibilityLabel() ?? "")
            }
        }
    }

    func update(_ m: AgentProcessModel) {
        // 点开 / 收起整块、插话：在窗口里看得见时带开合动效（高度由外壳带着玻璃一起动）
        let animate = window?.isVisible == true && bounds.height > 0 && m.headless == model.headless
        let toggled = animate && m.expanded != model.expanded
        let intsToggled = animate && m.interjectionsOpen != model.interjectionsOpen && !m.interjections.isEmpty
        let oldInts = intsRows
        model = m
        head.isHidden = m.headless
        let ins = m.headless ? NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14) : NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        if ins.top != insets.top { insets = ins }
        if m.via != viaShown {
            viaShown = m.via
            rebuildVia(m.via)
        }
        // 工具小图标：最多 3 个，叠着放
        let ik = m.icons.prefix(3).joined(separator: ",")
        if ik != iconsKey {
            iconsKey = ik
            icons.forEach { $0.removeFromSuperview() }
            icons = m.icons.prefix(3).map(makeIcon)
        }

        // 点开以后那一条先排出来（点开着在跑时，标题那行写说了几句、做了几步）
        if !m.expanded { anchored = false; firstMessage = nil; hiddenMessages = 0; streamReplies = [] }
        let next = m.expanded ? buildStream(m) : []
        // 点开着在跑：此刻这一步写在最下面那行，标题只写「进行中」、灰字写说了几句做了几步，转圈也在下面那行
        let liveOpen = m.expanded && m.live != nil
        let shownTitle = liveOpen ? (m.openTitle ?? m.title) : m.title
        let shownSub = liveOpen ? progressSummary : m.sub
        let titleChanged = shownTitle != lastTitle && !lastTitle.isEmpty
        lastTitle = shownTitle
        title.text = S.text(shownTitle, S.font(13.5, .medium), S.t1)
        sub.text = S.text(shownSub, S.font(12), S.t3)
        sub.isHidden = shownSub.isEmpty
        spinner.isHidden = !m.spinning || liveOpen
        waitDot.isHidden = !(m.waiting && !m.spinning)
        chevron.isHidden = (m.spinning && !liveOpen) || m.waiting
        chevron.image = S.symbol(m.expanded ? "chevron.up" : "chevron.down", 12, .semibold)
        if toggled { AIMotion.flipChevron(chevron) }
        head.setAccessibilityLabel(m.title)
        head.setAccessibilityValue(m.sub)
        head.setAccessibilityHelp(m.expanded ? "收起过程" : "展开过程：Agent 过程中说的话和每一段做了什么")
        if titleChanged, !S.reduceMotion {
            title.wantsLayer = true
            let t = CATransition()
            t.type = .push
            t.subtype = .fromTop          // 翻转图层：新的一步从下面推上来
            t.duration = AIMotion.switchNormal
            t.timingFunction = AIMotion.easeOut
            AIMotion.layer(title)?.add(t, forKey: "tick")
        }

        // 计划里的几件：✓ 来了卡片、琥珀点 等你拍板、转圈 在办、琥珀 ! 没办成、虚线圈 还没到；没看过的后面一个蓝点
        let ck = m.chips.map { "\($0.title)\u{1}\($0.state)\u{1}\($0.unseen)" }.joined(separator: "\u{2}")
        if ck != chipsKey {
            chipsKey = ck
            chips.forEach { $0.removeFromSuperview() }
            chips = m.chips.enumerated().map { i, c in makeChip(c, index: i) }
            chips.forEach(contentView.addSubview)
        }

        // 插话：一行「你插了 N 句」+ 最近一句，下面一小行是回复；点开看全部
        let nk = m.interjections.map { "\($0.text)\u{1}\($0.reply ?? "\u{0}")\u{1}\($0.cut)" }.joined(separator: "\u{2}") + "|\(m.interjectionsOpen)|\(m.interjectionSplit)"
            + "|" + streamReplies.sorted().map(String.init).joined(separator: ",")
        if nk != intsKey {
            intsKey = nk
            keepInts = intsToggled
            rebuildInterjections(m)
            keepInts = false
            if intsToggled {
                _ = layoutItems(contentView.bounds.width)
                AIMotion.flipChevron(intsChevron)
                // 一直在的那行回复（最近一句）不动；新出来的淡入，拿掉的原处淡出
                intsRows.forEach { AIMotion.fadeIn($0) }
                AIMotion.fadeOut(oldInts, in: contentView)
            }
        }

        // 点开以后那一条：新出来的放进来，不要了的拿掉
        let views = next.compactMap(Self.view(of:))
        let keep = Set(views.map { ObjectIdentifier($0) })
        let hiding = pieces.compactMap(Self.view(of:)).filter { !keep.contains(ObjectIdentifier($0)) && $0.superview === contentView }
        let lineWas = !stepsLine.isHidden, metaWas = !metaline.isHidden
        let earlierWas = !earlier.isHidden
        earlier.isHidden = !m.expanded || hiddenMessages == 0
        if hiddenMessages > 0 {
            let more = min(hiddenMessages, Self.messagePage)
            earlierText.text = S.text(more == hiddenMessages ? "更早的 \(hiddenMessages) 句话 · 都放出来" : "更早的 \(hiddenMessages) 句话 · 再看 \(more) 句", S.font(12), S.t2)
            earlier.setAccessibilityLabel(earlierText.text.string)
        }
        // 开合的动效只做露在眼前的那一截：滚在外面的行直接拿掉 / 放上
        let view = viewport()
        if toggled && !m.expanded {
            // 收起：这一条、细线、用时那行原处淡出（块变矮时被裁掉）
            AIMotion.fadeOut(hiding + [stepsLine, metaline].filter { !$0.isHidden } + (earlierWas ? [earlier] : []), in: contentView, within: view)
            if lineWas { contentView.addSubview(stepsLine) }
            if metaWas { contentView.addSubview(metaline) }
            if earlierWas { contentView.addSubview(earlier) }
        } else if animateBody {
            AIMotion.fadeOut(hiding, in: contentView, within: view)
        } else {
            hiding.forEach { $0.removeFromSuperview() }
        }
        let fresh = views.filter { $0.superview !== contentView }
        for v in fresh { contentView.addSubview(v) }
        pieces = next
        stepsLine.isHidden = !m.expanded
        metaline.isHidden = !m.expanded || m.elapsed == nil
        metaline.text = S.text(m.elapsed.map { "用时 \($0)" } ?? "", S.font(12), S.t3)
        if (toggled && m.expanded) || (animateBody && !fresh.isEmpty) {
            // 展开：先按最终位置排好，再淡入（玻璃长到哪露到哪）
            _ = layoutItems(contentView.bounds.width)
            let all: [NSView] = fresh + (toggled ? [stepsLine, metaline, earlier].filter { !$0.isHidden } : [])
            all.filter { v in view.map { v.frame.intersects($0) } ?? true }.forEach { AIMotion.fadeIn($0) }
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private static func view(of p: Piece) -> NSView? {
        switch p {
        case .item(let v): return v
        case .earlier: return nil
        case .message(let v): return v
        case .run(let l, _): return l
        case .step(let v, _): return v
        case .more(let b, _): return b
        }
    }

    /// 点开着在跑时标题那行的灰字
    private var progressSummary: String {
        let groups = groupCount > 0 ? " · \(groupCount) 个子任务" : ""
        if said > 0 && toolCount > 0 { return "说了 \(said) 句 · 做了 \(toolCount) 步" + groups }
        if said > 0 { return "说了 \(said) 句" }
        return toolCount > 0 ? "做了 \(toolCount) 步" + groups : "刚开始"
    }

    /// 过程排成一条：思考、计划在最上面；Agent 说的话一段一段；两句话之间的工具调用（连着的）折成一段；出错、权限那几行原样放
    private func buildStream(_ m: AgentProcessModel) -> [Piece] {
        var es: [Entry] = []
        var tools: [AgentToolRow] = []
        func key(_ t: AgentToolRow) -> String { t.toolID + "\u{1}\(ObjectIdentifier(t).hashValue)" }
        func close() {
            guard let f = tools.first else { return }
            es.append(.run(Run(key: key(f), tools: tools, live: false)))
            tools = []
        }
        for v in m.steps {
            if let t = v as? AgentToolRow { tools.append(t); continue }
            close()
            if let n = v as? AgentNoteView, n.style == .progress { es.append(.message(n)) }
            else if v is AgentThoughtView || v is AgentPlanView { es.append(.pinned(v)) }
            else { es.append(.item(v)) }
        }
        // 在跑：最后这一段（最近一句话之后的）就是最下面那行
        if m.live != nil { es.append(.run(Run(key: tools.first.map(key) ?? "", tools: tools, live: true))) } else { close() }

        let messages: [AgentNoteView] = es.compactMap { if case .message(let n) = $0 { return n }; return nil }
        var runKeys = Set<String>()
        toolCount = 0
        groupCount = 0
        for e in es {
            guard case .run(let r) = e else { continue }
            runKeys.insert(r.key)
            toolCount += r.tools.count
            for t in r.tools where !(m.subSteps[t.toolID] ?? []).isEmpty {
                groupCount += 1
                runKeys.insert(Self.groupKey(t))
            }
        }
        said = messages.count
        // 只放最后一批话：点开时定下从哪一句放（跑着时新来的接在后面，前面放进来的不动）
        var start = 0
        if anchored, let f = firstMessage {
            if let i = messages.firstIndex(where: { ObjectIdentifier($0) == f }) { start = i } else { anchored = false }
        }
        if !anchored {
            start = max(0, messages.count - Self.messagePage)
            anchored = true
        }
        firstMessage = start > 0 ? ObjectIdentifier(messages[start]) : nil
        hiddenMessages = start
        let cut = start > 0 ? (es.firstIndex { if case .message(let n) = $0 { return n === messages[start] }; return false } ?? 0) : 0
        // 整轮只有一段、一句话都没说：点开整块就是要看这几步，这一段默认开着（在跑时它就是最下面那行，照样折着）
        let sole = runKeys.count == 1 && messages.isEmpty
        // 插话的回复已经是这一条里的一段话：那段上面写一小行「↪ 回你插的话」，插话那行下面就不再重复整段回复
        var replyOf: [ObjectIdentifier: Int] = [:]
        for (i, it) in m.interjections.enumerated() {
            guard let r = it.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty,
                  let n = messages.first(where: { replyOf[ObjectIdentifier($0)] == nil && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == r }) else { continue }
            replyOf[ObjectIdentifier(n)] = i
        }
        streamReplies = []
        var out: [Piece] = []
        var pinned = 0
        for (i, e) in es.enumerated() {
            switch e {
            case .pinned(let v): out.append(.item(v)); pinned += 1
            case .item(let v): if i >= cut { out.append(.item(v)) }
            case .message(let n):
                guard i >= cut else { continue }
                var caption: String?
                if let k = replyOf[ObjectIdentifier(n)] {
                    streamReplies.insert(k)
                    // 最近那句插话的原话就写在上面「你插了 N 句」那行，不再重复；更早的写出是哪一句
                    caption = k == m.interjections.count - 1 ? "回你插的话" : "回你插的「\(S.oneLine(m.interjections[k].text))」"
                }
                out.append(.message(messageView(n, latest: n === messages.last, caption: caption)))
            case .run(let r): if i >= cut { out += runPieces(r, sole: sole, m: m) }
            }
        }
        if hiddenMessages > 0 { out.insert(.earlier, at: min(pinned, out.count)) }
        // 这一轮不再有的（换了一轮、工具作废了）不留着
        let msgKeys = Set(messages.map { ObjectIdentifier($0) })
        msgViews = msgViews.filter { msgKeys.contains($0.key) }
        runLines = runLines.filter { runKeys.contains($0.key) }
        runMores = runMores.filter { runKeys.contains($0.key) }
        runOpen = runOpen.filter { runKeys.contains($0.key) }
        runLimit = runLimit.filter { runKeys.contains($0.key) }
        runFrom = runFrom.filter { runKeys.contains($0.key) }
        runTail = runTail.filter { runKeys.contains($0.key) }
        return out
    }

    /// Agent 说的一段话：最新那句亮，之前的淡；长的先露 6 行，点这段展开
    private func messageView(_ n: AgentNoteView, latest: Bool, caption: String?) -> AgentFoldText {
        let k = ObjectIdentifier(n)
        let v: AgentFoldText
        if let o = msgViews[k] { v = o } else {
            v = AgentFoldText(foldLines: 6, limitLines: 8)
            v.onToggle = { [weak self] in self?.refreshBody() }
            msgViews[k] = v
        }
        v.set(n.text.trimmingCharacters(in: .whitespacesAndNewlines), font: S.font(13), color: latest ? S.t1 : S.t2, lineHeight: 1.5)
        v.caption = caption
        return v
    }

    /// 一段工具调用：折着一行；开着的下面放这一段最后的一批（stepPage，最新的在最下面），更早的收成最上面「前面还有 N 步」
    private func runPieces(_ r: Run, sole: Bool, m: AgentProcessModel) -> [Piece] {
        let line: AgentRunLine
        if r.live { line = liveLine } else if let l = runLines[r.key] { line = l } else { line = AgentRunLine(); runLines[r.key] = line }
        let open = !r.tools.isEmpty && (runOpen[r.key] ?? (sole && !r.live))
        let groups = r.tools.filter { !(m.subSteps[$0.toolID] ?? []).isEmpty }
        if r.live {
            // 在跑的这一步发起了子 Agent：标题下面一小行写子 Agent 此刻在做什么（做了几步）
            let sub = r.tools.last { $0.isRunning && !(m.subSteps[$0.toolID] ?? []).isEmpty }.map { t -> String in
                let kids = m.subSteps[t.toolID] ?? []
                return kids.last(where: \.isRunning).map { "子任务在做：" + S.oneLine($0.titleText) + " · 做了 \(kids.count) 步" } ?? "子任务做了 \(kids.count) 步"
            }
            line.setLive(m.live ?? "", steps: r.tools.count, open: open, sub: sub)
        } else {
            line.setFold(steps: r.tools.count, hint: Self.hint(r.tools), open: open, extra: groups.isEmpty ? nil : "\(groups.count) 个子任务")
        }
        let key = r.key
        line.onPress = r.tools.isEmpty ? nil : { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, 0)]
        guard open else { return out }
        let from = firstStep(key, total: r.tools.count)
        if let b = moreRow(key, hidden: from, x: Self.stepIndent) { out.append(b) }
        for t in r.tools[from...] {
            out.append(.step(t, Self.stepIndent))
            // 这一步发起了子 Agent：下面一行「子任务 · N 步」，点了在它下面展开子 Agent 的每一步（一次放一批）
            if let kids = m.subSteps[t.toolID], !kids.isEmpty { out += groupPieces(t, kids) }
        }
        runTail[key] = out.last.flatMap(Self.view(of:))
        return out
    }

    private static func groupKey(_ t: AgentToolRow) -> String { "子任务\u{1}" + t.toolID + "\u{1}\(ObjectIdentifier(t).hashValue)" }

    /// 一步下面「子任务 · N 步」那一行，开着时下面是子 Agent 最后的一批步骤（更早的收成最上面「前面还有 N 步」）
    private func groupPieces(_ parent: AgentToolRow, _ kids: [AgentToolRow]) -> [Piece] {
        let key = Self.groupKey(parent)
        let line: AgentRunLine
        if let l = runLines[key] { line = l } else { line = AgentRunLine(); runLines[key] = line }
        let open = runOpen[key] ?? false
        let now = kids.last(where: \.isRunning).map { S.oneLine($0.titleText) }
        line.setGroup(steps: kids.count, now: now, hint: Self.hint(kids), open: open)
        line.onPress = { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, Self.groupIndent)]
        guard open else { return out }
        let from = firstStep(key, total: kids.count)
        if let b = moreRow(key, hidden: from, x: Self.subIndent) { out.append(b) }
        out += kids[from...].map { Piece.step($0, Self.subIndent) }
        runTail[key] = out.last.flatMap(Self.view(of:))
        return out
    }

    /// 开着的一段从第几步放起。点开时定在最后一批的头上；之后新来的接在后面，前面放进来的不动（你正看着的不跳）。
    /// 跑着时接出来的比要的多出一整批了，才从前面收掉一批：开着放几个小时也不会攒到几百步（那样点一下又要卡几秒）
    private func firstStep(_ key: String, total: Int) -> Int {
        let want = runLimit[key] ?? Self.stepPage
        let tail = max(0, total - want)
        var from = min(runFrom[key] ?? tail, tail)
        if total - from > want + Self.stepPage { from = tail }
        runFrom[key] = from
        return from
    }

    /// 「前面还有 N 步 · 再看 40 步」（都放出来了 = nil）
    private func moreRow(_ key: String, hidden rest: Int, x: CGFloat) -> Piece? {
        guard rest > 0 else { return nil }
        let b = moreButton(key)
        let more = min(rest, Self.stepPage)
        let s = more == rest ? "前面还有 \(rest) 步 · 都放出来" : "前面还有 \(rest) 步 · 再看 \(more) 步"
        (b.subviews.first as? AgentShellText)?.text = S.text(s, S.font(12), S.t2)
        b.setAccessibilityLabel(s)
        return .more(b, x)
    }

    /// 折起来那一行的提示：这一段用到的前几样（每一步的标题，去重，按先后；一行放不下尾部省略，点开就是每一步）
    static func hint(_ tools: [AgentToolRow]) -> String {
        var seen: [String] = []
        for t in tools {
            let s = S.oneLine(t.titleText).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty, !seen.contains(s) {
                seen.append(s)
                if seen.count == 6 { break }
            }
        }
        return seen.joined(separator: "、")
    }

    private func moreButton(_ key: String) -> AgentShellTap {
        if let b = runMores[key] { return b }
        let b = AgentShellTap(label: "前面的步骤")
        b.addSubview(AgentShellText())
        b.layer?.cornerRadius = 7
        b.baseColor = NSColor(white: 1, alpha: 0.05)
        b.hoverColor = NSColor(white: 1, alpha: 0.1)
        b.pressColor = NSColor(white: 1, alpha: 0.15)
        b.pressScale = 0.985
        b.onPress = { [weak self] in self?.showMoreSteps(key) }
        runMores[key] = b
        return b
    }

    private func toggleRun(_ key: String, to open: Bool) {
        runOpen[key] = open
        runLimit[key] = nil      // 收起、再点开：又只放最后一批
        runFrom[key] = nil
        runTail[key] = nil
        refreshBody()
        // 前面还有没放进来的（这一段很长）：点开先看到的是最新的一步，往上滑才是「前面还有 N 步」
        if open, (runFrom[key] ?? 0) > 0, let tail = runTail[key] { onShowLatest?(tail) }
    }

    /// 点了「前面还有 N 步」：往前再放一批，排在现在这些的上面（外壳把滚动位置往下挪，眼前那几步留在原处）
    private func showMoreSteps(_ key: String) {
        guard let b = runMores[key], let i = pieces.firstIndex(where: { if case .more(let x, _) = $0 { return x === b }; return false }) else { return }
        let anchor = pieces.indices.contains(i + 1) ? Self.view(of: pieces[i + 1]) : nil
        let y0 = anchor?.frame.minY ?? 0
        runLimit[key] = (runLimit[key] ?? Self.stepPage) + Self.stepPage
        runFrom[key] = max(0, (runFrom[key] ?? 0) - Self.stepPage)
        update(model)
        _ = layoutItems(contentView.bounds.width)
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
    }

    /// 块里自己开合了一截：重排这一条（看得见时新出来的淡入、拿掉的淡出），外壳跟着重排高度
    private func refreshBody() {
        animateBody = window?.isVisible == true && bounds.height > 0
        update(model)
        animateBody = false
        onLayoutChange?()
    }

    /// 露在眼前的范围（contentView 坐标，上下各多算 40pt）：开合的动效只做这一截
    private func viewport() -> NSRect? {
        let clip: NSView? = enclosingScrollView?.contentView ?? window?.contentView
        guard let clip else { return nil }
        return contentView.convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -40)
    }

    /// 点了「更早的 N 句话」：再放一批进来，排在现在这些的上面
    private func showEarlierMessages() {
        guard model.expanded, hiddenMessages > 0 else { return }
        let messages = model.steps.compactMap { ($0 as? AgentNoteView).flatMap { $0.style == .progress ? $0 : nil } }
        let anchor = messageViews.first
        let y0 = anchor?.frame.minY ?? 0
        let target = max(0, hiddenMessages - Self.messagePage)
        firstMessage = target > 0 && messages.indices.contains(target) ? ObjectIdentifier(messages[target]) : nil
        anchored = true
        update(model)
        _ = layoutItems(contentView.bounds.width)
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
    }

    /// 插话展开 / 收起时先别拿掉旧的几行（开合动效要拍它们的静态图）
    private var keepInts = false

    private func makeIcon(_ name: String) -> NSView {
        let box = AgentShellFlipped()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(srgbRed: 0.24, green: 0.24, blue: 0.27, alpha: 1).cgColor
        box.layer?.cornerRadius = 7
        box.layer?.borderWidth = 2
        box.layer?.borderColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1).cgColor
        let i = AgentShellImage(symbol: name, size: 11, weight: .semibold, color: AgentShellStyle.t1)
        i.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        box.addSubview(i)
        head.addSubview(box)
        return box
    }

    private func makeChip(_ c: AgentProcessModel.Chip, index: Int) -> AgentShellTap {
        let tip: String
        switch c.state {
        case .done: tip = "做好了"
        case .wait: tip = "等你拍板"
        case .todo: tip = "还没做"
        case .running: tip = "在办"
        case .failed: tip = "没办成"
        }
        let v = AgentShellTap(label: c.title)
        v.layer?.cornerRadius = 13
        let warm = c.state == .wait || c.state == .failed
        v.baseColor = warm ? S.amber.withAlphaComponent(0.12) : NSColor(white: 1, alpha: c.state == .todo ? 0.04 : 0.08)
        v.hoverColor = warm ? S.amber.withAlphaComponent(0.18) : NSColor(white: 1, alpha: 0.12)
        v.pressColor = NSColor(white: 1, alpha: 0.16)
        let lead: NSView
        switch c.state {
        case .done: lead = AgentShellImage(symbol: "checkmark", size: 9.5, weight: .bold, color: AgentShellStyle.green)
        case .wait:
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = AgentShellStyle.amber.cgColor
            d.layer?.cornerRadius = 3.5
            d.layer?.shadowColor = AgentShellStyle.amber.cgColor
            d.layer?.shadowOpacity = 0.9
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            lead = d
        case .todo: lead = AgentShellImage(symbol: "circle.dashed", size: 10, weight: .medium, color: AgentShellStyle.t3)
        case .running: lead = AgentShellSpinner(side: 11)
        case .failed: lead = AgentShellImage(symbol: "exclamationmark", size: 9.5, weight: .bold, color: AgentShellStyle.amber)
        }
        let t = AgentShellText(S.text(c.title, S.font(12), c.state == .todo ? S.t3 : (warm ? S.amber : S.t1)))
        v.addSubview(lead)
        v.addSubview(t)
        if c.unseen {
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = DSCard.info.cgColor
            d.layer?.cornerRadius = 3
            d.layer?.shadowColor = S.rgb(0x3fb0ff).cgColor
            d.layer?.shadowOpacity = 1
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            d.identifier = NSUserInterfaceItemIdentifier("unseen")
            v.addSubview(d)
        }
        v.toolTip = c.title + " · " + tip + (c.unseen ? " · 有没看过的" : "")
        v.setAccessibilityValue(tip + (c.unseen ? "，有没看过的" : ""))
        v.setAccessibilityHelp("看这件的卡片")
        v.onPress = { [weak self] in self?.onChip?(index) }
        return v
    }

    /// 测试用：计划里每件现在的样子（标题、状态、有没有蓝点）
    var chipLooks: [AgentProcessModel.Chip] { model.chips }
    /// 测试用：第一行「接着问 · 带上了 …」（没有 = nil）
    var viaLine: String? { viaRow.isHidden ? nil : viaShown?.text }
    /// 测试用：那段字排成了几行（最多 2）
    var viaLines: Int { viaRow.isHidden ? 0 : (viaText.frame.height > Self.viaLineHeight + 2 ? 2 : 1) }
    /// 一行、两行有多高：按带汉字的一行量（汉字走 PingFang，比西文字体的行高高一截，按字体的 ascender 算会只放得下一行）
    private static let viaLineHeight: CGFloat = ceil(S.text("国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    private static let viaTwoLines: CGFloat = ceil(S.text("国A\n国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)

    /// 第一行：标签第一段上色（接着问 绿 / 拿不准 琥珀 / 主会话 白，半粗），其余灰；「带上了」后面的地方亮一点
    private func rebuildVia(_ v: AgentRoundVia?) {
        viaRow.isHidden = v == nil
        viaHair.isHidden = v == nil
        guard let v else { return }
        if let b = v.bundleID, let img = S.appIcon(b) {
            viaIcon.image = img
            viaIcon.imageScaling = .scaleProportionallyUpOrDown
            viaIcon.contentTintColor = nil
        } else {
            viaIcon.image = S.symbol("arrow.turn.down.right", 10, .semibold)
            viaIcon.imageScaling = .scaleNone
            viaIcon.contentTintColor = S.t2
        }
        let s = NSMutableAttributedString()
        let parts = v.label.components(separatedBy: " · ")
        let lead: NSColor = v.tone == .unsure ? S.amber : v.tone == .main ? .white : S.green
        s.append(S.text(parts[0], S.font(12, .semibold), lead, wrap: true))
        // 上了色的第一段和后面隔一个半角空（照稿里 em 的 margin-right，不写「·」，给地方多留点位置）；读出来的照样是整行字
        if parts.count > 1 { s.append(S.text("\u{2002}" + parts.dropFirst().joined(separator: " · "), S.font(12), S.t2, wrap: true)) }
        if let p = v.place {
            s.append(S.text(AgentRoundVia.lead, S.font(12), S.t2, wrap: true))
            s.append(S.text(p, S.font(12, .medium), S.t1, wrap: true))
            s.append(S.text(AgentRoundVia.tail, S.font(12), S.t2, wrap: true))
        }
        viaText.text = s
        viaText.setAccessibilityValue(v.text)
        viaText.toolTip = v.text
        needsLayout = true
    }

    /// 插话那一行的小标签：都是你说的「你插了 N 句」，都是自动任务发回来的「自动任务插了 N 句」，两样都有「插进来 N 句」
    static func interjectionsTitle(_ texts: [String]) -> String {
        let auto = texts.filter(AICardReplay.notSaidByUser).count
        return auto == 0 ? "你插了 \(texts.count) 句" : auto == texts.count ? "自动任务插了 \(texts.count) 句" : "插进来 \(texts.count) 句"
    }

    private func rebuildInterjections(_ m: AgentProcessModel) {
        if !keepInts { intsRows.forEach { $0.removeFromSuperview() } }
        intsRows = []
        intsHead.isHidden = m.interjections.isEmpty
        intsSplit.isHidden = m.interjections.isEmpty || !m.interjectionSplit
        if intsSplit.superview !== contentView || contentView.subviews.last !== intsSplit { contentView.addSubview(intsSplit, positioned: .above, relativeTo: nil) }
        guard let last = m.interjections.last else { return }
        let intsTitle = Self.interjectionsTitle(m.interjections.map(\.text))
        intsChip.set(intsTitle, size: 10.5)
        intsText.text = S.text(last.text, S.font(12.5), S.t1)
        // 点开以后每一句都整段列在下面：这一行不再重复最近那句（只有一句时上下两行一模一样，看着乱）
        intsText.isHidden = m.interjectionsOpen
        intsChevron.image = S.symbol(m.interjectionsOpen ? "chevron.up" : "chevron.down", 10, .semibold)
        intsHead.setAccessibilityLabel("\(intsTitle)：\(last.text)")
        openReplies = openReplies.filter { $0 < m.interjections.count }
        let list: [(Int, AgentProcessModel.Interjection)] = m.interjectionsOpen
            ? m.interjections.enumerated().map { ($0.offset, $0.element) } : [(m.interjections.count - 1, last)]
        for (i, it) in list {
            if m.interjectionsOpen {
                let row = AgentShellFlipped()
                let chip = AgentShellChip(AICardReplay.notSaidByUser(it.text) ? "自动任务" : "你插话", outlined: true, size: 10.5)
                let q = AgentShellText(S.text(it.text, S.font(13), S.t1, wrap: true, lineHeight: 1.5), wraps: true)
                row.addSubview(chip)
                row.addSubview(q)
                contentView.addSubview(row)
                intsRows.append(row)
            }
            // 回复已经排在下面那一条里（点开着）：这里不再写一遍
            if !streamReplies.contains(i) { intsRows.append(replyRow(it, index: i)) }
        }
    }

    private func replyRow(_ it: AgentProcessModel.Interjection, index: Int) -> NSView {
        let lead: NSView
        let text = AgentFoldText(foldLines: 3, limitLines: 4)
        if let a = it.reply {
            lead = AgentShellImage(symbol: "arrow.turn.down.right", size: 9.5, weight: .medium, color: AgentShellStyle.t2)
            // Agent 接到这句以后说的第一段话（到它接着去动手为止）：整段折行写出来，看得出它确实回应了、回应的是什么；
            // 长的先露 3 行，点这段展开（开着的在回复更新、这几行重建时照旧开着）
            text.set(a, font: S.font(12), color: S.t2, lineHeight: 1.4)
            text.open = openReplies.contains(index)
            text.onToggle = { [weak self, weak text] in
                guard let self, let text else { return }
                if text.open { self.openReplies.insert(index) } else { self.openReplies.remove(index) }
                self.refreshBody()
            }
        } else {
            lead = AgentShellSpinner(side: 12)
            text.set(it.cut ? "先打断这一轮，带上这句重新发…" : "插进去了，Agent 在看…", font: S.font(12), color: S.t3, lineHeight: 1.4)
        }
        let row = AgentReplyRow(lead: lead, text: text)
        contentView.addSubview(row)
        return row
    }

    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        // 接进来的这一轮：最上面一行 + 一条细线（照稿里 .act.hv .viar：30pt 高，下面 8pt 一条线，再空 10pt）。
        // 窗口标题长的折成 2 行（行跟着变高，图标对齐第一行，「改成新对话」居中）
        var y0: CGFloat = 0
        if !viaRow.isHidden {
            let bh: CGFloat = 22
            let bs = splitLabel.naturalSize
            let bw = ceil(bs.width) + 20
            let tx: CGFloat = 16 + 8
            let lineH = Self.viaLineHeight
            var tsz = viaText.size(max(10, w - bw - 8 - tx))
            tsz.height = min(tsz.height, Self.viaTwoLines)
            let rowH = max(30, tsz.height + 8)
            splitButton.frame = NSRect(x: w - bw, y: floor((rowH - bh) / 2), width: bw, height: bh)
            splitButton.layer?.cornerRadius = bh / 2
            splitLabel.frame = NSRect(x: 10, y: floor((bh - bs.height) / 2), width: bs.width, height: bs.height)
            viaText.frame = NSRect(x: tx, y: floor((rowH - tsz.height) / 2), width: tsz.width, height: tsz.height)
            var icon = NSRect(x: 0, y: floor(viaText.frame.minY + (lineH - 16) / 2), width: 16, height: 16)
            if viaIcon.imageScaling == .scaleProportionallyUpOrDown { icon = icon.insetBy(dx: -1.5, dy: -1.5) }   // 应用图标四周有透明边
            viaIcon.frame = icon
            viaRow.frame = NSRect(x: 0, y: 0, width: w, height: rowH)
            viaHair.frame = NSRect(x: 0, y: rowH + 7, width: w, height: 1)
            viaHair.isHidden = model.headless
            // 直接回答的一轮：只有这一行（下面没有细线、标题）
            if model.headless { return rowH }
            y0 = rowH + 8 + 10
        }
        // 第一行（标题）
        var x: CGFloat = 0
        for (i, b) in icons.enumerated() {
            b.frame = NSRect(x: CGFloat(i) * 17 - 2, y: 0, width: 28, height: 28)
            b.subviews.first?.frame = NSRect(x: 2, y: 2, width: 24, height: 24)
            x = b.frame.maxX + 10
        }
        let right = w - 22
        let ts = title.size(max(10, right - x))
        let ss = sub.isHidden ? .zero : sub.size(max(10, right - x))
        let textH = ts.height + (sub.isHidden ? 0 : ss.height + 1)
        let rowH = max(28, textH)
        title.frame = NSRect(x: x, y: floor((rowH - textH) / 2), width: ts.width, height: ts.height)
        sub.frame = NSRect(x: x, y: title.frame.maxY + 1, width: ss.width, height: ss.height)
        spinner.frame = NSRect(x: w - 17, y: floor((rowH - 16) / 2), width: 16, height: 16)
        chevron.frame = NSRect(x: w - 17, y: floor((rowH - 16) / 2), width: 16, height: 16)
        waitDot.frame = NSRect(x: w - 12, y: floor((rowH - 8) / 2), width: 8, height: 8)
        head.frame = NSRect(x: 0, y: y0, width: w, height: rowH)
        var y = y0 + rowH

        // 计划小标签（放不下折行）
        if !chips.isEmpty {
            y += 10
            var cx: CGFloat = 0, lineY = y
            for v in chips {
                guard v.subviews.count >= 2, let t = v.subviews[1] as? AgentShellText else { continue }
                let lead = v.subviews[0]
                let dot = v.subviews.count > 2 ? v.subviews[2] : nil
                let tw = t.size(w - 52).width
                let cw = 10 + 12 + 5 + tw + (dot == nil ? 11 : 5 + 6 + 9)
                if cx > 0 && cx + cw > w { cx = 0; lineY += 26 + 6 }
                v.frame = NSRect(x: cx, y: lineY, width: min(cw, w), height: 26)
                v.layer?.cornerRadius = 13
                let ls: CGFloat = lead is AgentShellImage || lead is AgentShellSpinner ? (lead is AgentShellSpinner ? 11 : 12) : 7
                lead.frame = NSRect(x: 10 + (12 - ls) / 2, y: (26 - ls) / 2, width: ls, height: ls)
                let th = t.naturalSize.height
                let maxT = v.frame.width - 27 - (dot == nil ? 11 : 20)
                t.frame = NSRect(x: 10 + 12 + 5, y: floor((26 - th) / 2), width: min(tw, maxT), height: th)
                dot?.frame = NSRect(x: t.frame.maxX + 5, y: 10, width: 6, height: 6)
                cx += cw + 6
            }
            y = lineY + 26
        }

        // 插话那一行
        if !intsHead.isHidden {
            y += 11
            let line = y
            intsHead.frame = NSRect(x: 0, y: line, width: w, height: 30)
            let cw = intsChip.preferredWidth
            intsChip.frame = NSRect(x: 0, y: 9 + 2, width: cw, height: intsChip.height)
            intsChevron.frame = NSRect(x: w - 14, y: 9 + 3, width: 14, height: 14)
            let tx = cw + 8
            var splitW: CGFloat = 0
            if !intsSplit.isHidden {
                let ls = intsSplitLabel.naturalSize
                splitW = ceil(ls.width) + 20
                intsSplit.frame = NSRect(x: w - 14 - 8 - splitW, y: line + 9 + 0, width: splitW, height: 22)
                intsSplitLabel.frame = NSRect(x: 10, y: floor((22 - ls.height) / 2), width: ls.width, height: ls.height)
                splitW += 8
            }
            let tsz = intsText.size(max(0, w - 14 - 8 - tx - splitW))
            intsText.frame = NSRect(x: tx, y: 9 + floor((22 - tsz.height) / 2), width: tsz.width, height: tsz.height)
            intsHead.layer?.sublayers?.filter { $0.name == "hair" }.forEach { $0.removeFromSuperlayer() }
            let hair = CALayer()
            hair.name = "hair"
            hair.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
            hair.frame = CGRect(x: 0, y: 0, width: w, height: 1)
            intsHead.layer?.addSublayer(hair)
            y = line + 30
            for r in intsRows {
                if r.subviews.count == 2, let chip = r.subviews[0] as? AgentShellChip, let q = r.subviews[1] as? AgentShellText {
                    y += 8
                    let cw2 = chip.preferredWidth
                    let qs = q.size(max(10, w - cw2 - 8))
                    chip.frame = NSRect(x: 0, y: 1, width: cw2, height: chip.height)
                    q.frame = NSRect(x: cw2 + 8, y: 0, width: qs.width, height: qs.height)
                    r.frame = NSRect(x: 0, y: y, width: w, height: max(chip.height, qs.height))
                    y = r.frame.maxY
                } else if let rr = r as? AgentReplyRow {
                    y += 4
                    let tw = max(10, w - 2 - 12 - 6)
                    let th = rr.text.measure(tw)
                    let h = max(18, th)
                    rr.lead.frame = NSRect(x: 2, y: th > 22 ? 3 : floor((h - 12) / 2), width: 12, height: 12)
                    rr.text.frame = NSRect(x: 2 + 12 + 6, y: floor((h - th) / 2), width: tw, height: th)
                    rr.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y = rr.frame.maxY
                }
            }
        }

        // 点开以后那一条：说的话、折起来的一段（开着的下面是每一步）、在跑时最下面那行
        if !stepsLine.isHidden {
            y += 10
            stepsLine.frame = NSRect(x: 0, y: y, width: w, height: 1)
            y += 10
            var first = true
            var afterRun = false
            for p in pieces {
                switch p {
                case .item(let v):
                    if !first { y += 8 }
                    let h = v.measure(width: w)
                    v.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y += h
                case .earlier:
                    if !first { y += 8 }
                    let es = earlierText.naturalSize
                    earlier.frame = NSRect(x: 0, y: y, width: w, height: 28)
                    earlierText.frame = NSRect(x: 10, y: floor((28 - es.height) / 2), width: min(es.width, w - 20), height: es.height)
                    y += 28
                case .message(let v):
                    if !first { y += 8 }
                    let h = v.measure(w)
                    v.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y += h
                case .run(let l, let x):
                    // 一步下面「子任务 · N 步」那一行紧贴着那一步
                    if !first { y += x > 0 ? 1 : 5 }
                    let lw = max(10, w - x)
                    let h = l.measure(lw)
                    l.frame = NSRect(x: x, y: y, width: lw, height: h)
                    y += h
                case .step(let v, let x):
                    y += afterRun ? 2 : v.gapBefore
                    let sw = max(10, w - x)
                    let h = v.measure(width: sw)
                    v.frame = NSRect(x: x, y: y, width: sw, height: h)
                    y += h
                case .more(let b, let x):
                    y += 6
                    let sw = max(10, w - x)
                    let t = b.subviews.first as? AgentShellText
                    let ts = t?.naturalSize ?? .zero
                    b.frame = NSRect(x: x, y: y, width: sw, height: 26)
                    t?.frame = NSRect(x: 10, y: floor((26 - ts.height) / 2), width: min(ts.width, sw - 20), height: ts.height)
                    y += 26
                }
                first = false
                if case .run = p { afterRun = true } else { afterRun = false }
            }
            if !metaline.isHidden {
                let ms = metaline.size(w)
                y += pieces.isEmpty ? 0 : 10
                metaline.frame = NSRect(x: 0, y: y, width: ms.width, height: ms.height)
                y += ms.height
            }
        }
        return y
    }
}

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

// MARK: - 输入胶囊：输入框 + 右端一个钮（空着是麦克风，有字是 ↑，运行中是 ■）；字多了折行、胶囊跟着长高（最多 6 行，再多在框里滚动）
// 话筒左边是「＋」和「指一处」（和字条上的一样）。带上的东西（指的地方、截的图、贴的图片和文件）是插在句子里光标处的小标签
//（AgentCapsuleToken，和字条一样：位置就是你说到它的地方，删掉 = 不带，发出时换成〔第 2 处：…〕〔附件 1：…〕）；
// 标注、「修改这句」是输入框上面一排小标签（放不下折行）

/// 输入框句子里的一个小标签（附件字符）：带上的一样东西。样子和字条里的一样
final class AgentCapsuleToken: NSTextAttachmentCell {
    let id: Int
    /// 上面写的字（NSCell 自己有个 title，不用它）
    var label: String
    var symbol: String
    /// 还在看（「正在看这里…」）：淡一些
    var dim: Bool

    /// 不比输入框的一行字高：插了标签这一行不变高，胶囊不跟着跳
    static let height: CGFloat = 15
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    /// 字最宽这么多，再长截掉（鼠标停上去看全的）
    private static let maxTitle: CGFloat = 150
    private static let margin: CGFloat = 2
    private static let iconSide: CGFloat = 12

    init(id: Int, label: String, symbol: String, dim: Bool) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.dim = dim
        super.init(textCell: "")
    }

    /// 从剪贴板回来的（剪切再粘贴）认不出是哪一样：当成不认识的对象字符，输入框自己会去掉
    required init(coder: NSCoder) {
        id = -1
        label = ""
        symbol = "questionmark"
        dim = true
        super.init(coder: coder)
    }

    /// NSCell 默认的复制是按位拷贝，Swift 的存储属性经不起：自己重新建一个
    override func copy(with zone: NSZone? = nil) -> Any { AgentCapsuleToken(id: id, label: label, symbol: symbol, dim: dim) }

    private var titleWidth: CGFloat { min(ceil((label as NSString).size(withAttributes: [.font: Self.font]).width), Self.maxTitle) }

    override func cellSize() -> NSSize {
        NSSize(width: Self.margin * 2 + 6 + Self.iconSide + 4 + titleWidth + 7, height: Self.height)
    }

    /// 往基线下面沉一点：和旁边 13.5pt 的字上下居中
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -3) }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        let pill = frame.insetBy(dx: Self.margin, dy: 0)
        NSColor.white.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
        let box = NSRect(x: pill.minX + 6, y: pill.midY - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(dim ? 0.45 : 0.75)]))
        if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let size = glyph.size
            let k = min(1, box.width / max(size.width, 1), box.height / max(size.height, 1))
            let r = NSRect(x: box.midX - size.width * k / 2, y: box.midY - size.height * k / 2, width: size.width * k, height: size.height * k)
            glyph.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: label, attributes: [.font: Self.font, .paragraphStyle: style,
                                                                  .foregroundColor: NSColor.white.withAlphaComponent(dim ? 0.55 : 0.92)])
        let size = text.size()
        text.draw(with: NSRect(x: box.maxX + 4, y: pill.midY - size.height / 2, width: titleWidth + 1, height: size.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// 输入胶囊里的一个小标签：字（前面可以有个图标）+ 右边的 ✕
final class AgentCapsuleChip: AgentShellFlipped {
    static let height: CGFloat = 26
    /// 字最宽多少（再长省略，鼠标停上去看全的）
    static let maxText: CGFloat = 150
    let label = AgentShellText()
    let close = AgentShellTap(label: "去掉")
    private let x = AgentShellImage(symbol: "xmark", size: 9, weight: .bold, color: AgentShellStyle.t2)
    private(set) var chip: AgentInputCapsule.Chip

    init(_ chip: AgentInputCapsule.Chip) {
        self.chip = chip
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
        addSubview(label)
        close.layer?.cornerRadius = 10
        close.hoverColor = NSColor(white: 1, alpha: 0.12)
        close.addSubview(x)
        addSubview(close)
        update(chip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ c: AgentInputCapsule.Chip) {
        chip = c
        let color = c.dim ? S.t2 : S.t1
        let t = NSMutableAttributedString()
        if let symbol = c.symbol { t.append(S.symbolText(symbol, 10, S.t2)); t.append(S.text(" ", S.font(12), color)) }
        t.append(S.text(c.text, S.font(12), color))
        label.text = t
        close.setAccessibilityLabel(c.closeLabel)
        toolTip = c.tip
        needsLayout = true
    }

    /// 这一排最宽 limit 时标签占多宽
    func width(limit: CGFloat) -> CGFloat {
        min(limit, 10 + label.size(Self.maxText).width + 2 + 20 + 3)
    }

    override func layout() {
        super.layout()
        let ts = label.size(max(1, bounds.width - 35))
        label.frame = NSRect(x: 10, y: floor((Self.height - ts.height) / 2), width: ts.width, height: ts.height)
        close.frame = NSRect(x: bounds.width - 3 - 20, y: 3, width: 20, height: 20)
        x.frame = close.bounds
    }
}

final class AgentInputCapsule: AIGlassBlock, TouchHoldProxy, MouseHoldProxy, NSTextFieldDelegate {
    enum Mode { case mic, send, stop, rec }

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
        field.onEdit = { [weak self] in
            guard let self, !self.quiet else { return }
            self.tidy()
            let now = self.tokenIDs
            if now != self.lastTokens {
                self.lastTokens = now
                self.onTokensChange?()
            }
        }
        field.tokenAt = { [weak self] point in self?.token(at: point) }
        field.onTokenClick = { [weak self] id in self?.onTokenClick?(id) }
        field.onChange = { [weak self] in
            guard let self, !self.quiet else { return }
            self.lastTokens = self.tokenIDs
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
            b.layer?.cornerRadius = Self.toolSide / 2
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

    /// 用户在输入框里删掉了（或剪走了）小标签：外壳据此不带那一样
    var onTokensChange: (() -> Void)?
    /// 自己在改（插标签、换字、整个换掉）：这时字变了不往外报
    private var quiet = false
    private var lastTokens: [Int] = []
    private static let textAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: S.t1]

    /// 正在编辑时的字段编辑器
    private var editor: NSTextView? { isEditingText ? field.currentEditor() as? NSTextView : nil }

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
    var tokenIDs: [Int] { Self.tokens(in: draft).map(\.id) }

    /// 句子里各个小标签上写的字（按先后；测试、无障碍用）
    var tokenLabels: [String] { Self.tokens(in: draft).map(\.cell.label) }

    private func piece(id: Int, label: String, symbol: String, dim: Bool) -> NSAttributedString {
        let a = NSTextAttachment()
        a.attachmentCell = AgentCapsuleToken(id: id, label: label, symbol: symbol, dim: dim)
        let p = NSMutableAttributedString(attachment: a)
        p.addAttributes(Self.textAttributes, range: NSRange(location: 0, length: p.length))
        return p
    }

    // MARK: 小标签在哪、鼠标停在 / 点在哪一个上（外壳据此出预览：这一样到底带了什么）

    /// 鼠标停到了哪个小标签上（nil = 挪开了）。只在换了一个时报
    var onTokenHover: ((Int?) -> Void)?
    /// 点了一下哪个小标签
    var onTokenClick: ((Int) -> Void)?
    private var hoveredToken: Int?
    private var tokenArea: NSTrackingArea?

    /// 句子里各个小标签占的地方（窗口坐标）。正在编辑时问字段编辑器；没在编辑时照输入框画字的办法排一遍
    func tokenRects() -> [(id: Int, rect: NSRect)] {
        let now = draft
        let found = Self.tokens(in: now)
        guard !found.isEmpty, window != nil else { return [] }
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

    /// 这个小标签占的地方（窗口坐标）；句子里没有它是 nil
    func tokenRect(_ id: Int) -> NSRect? { tokenRects().first { $0.id == id }?.rect }

    /// 窗口里这一点落在哪个小标签上
    func token(at windowPoint: NSPoint) -> Int? { tokenRects().first { $0.rect.contains(windowPoint) }?.id }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tokenArea { removeTrackingArea(tokenArea) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["tokens": true])
        addTrackingArea(a)
        tokenArea = a
    }

    private func hover(_ id: Int?) {
        guard id != hoveredToken else { return }
        hoveredToken = id
        onTokenHover?(id)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(token(at: event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === tokenArea { hover(nil) }
    }

    /// 改一下里面的内容：正在编辑就改字段编辑器里的（记进撤销），否则改输入框存着的。body 返回改完光标放哪（nil = 不动）
    private func rewrite(_ body: (NSMutableAttributedString, NSRange?) -> Int?) {
        quiet = true
        defer {
            quiet = false
            lastTokens = tokenIDs
            lastMeasure = nil
            needsLayout = true
            field.needsDisplay = true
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
    func insertToken(id: Int, label: String, symbol: String, dim: Bool) {
        if tokenIDs.contains(id) { updateToken(id: id, label: label, symbol: symbol, dim: dim); return }
        let p = piece(id: id, label: label, symbol: symbol, dim: dim)
        rewrite { s, sel in
            let r = sel ?? NSRange(location: s.length, length: 0)
            s.replaceCharacters(in: r, with: p)
            return r.location + p.length
        }
    }

    /// 那一样的内容变了（场景取到了）：小标签上的字、图标跟着换。没变就不动
    func updateToken(id: Int, label: String, symbol: String, dim: Bool) {
        let now = draft
        guard let t = Self.tokens(in: now).first(where: { $0.id == id }) else { return }
        guard t.cell.label != label || t.cell.symbol != symbol || t.cell.dim != dim else { return }
        let p = piece(id: id, label: label, symbol: symbol, dim: dim)
        rewrite { s, sel in
            s.replaceCharacters(in: NSRange(location: t.at, length: 1), with: p)
            return sel?.location
        }
    }

    func removeToken(_ id: Int) {
        guard let t = Self.tokens(in: draft).first(where: { $0.id == id }) else { return }
        rewrite { s, sel in
            s.deleteCharacters(in: NSRange(location: t.at, length: 1))
            return sel.map { $0.location > t.at ? $0.location - 1 : $0.location }
        }
    }

    /// 输入框里的话，小标签换成 mention 给的那段字（给 nil 的去掉）
    func text(mention: (Int) -> String?) -> String {
        let now = draft
        let s = now.string as NSString
        var out = "", at = 0
        for t in Self.tokens(in: now) {
            out += s.substring(with: NSRange(location: at, length: t.at - at))
            out += mention(t.id) ?? ""
            at = t.at + 1
        }
        out += s.substring(from: at)
        return out.replacingOccurrences(of: "\u{FFFC}", with: "")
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

    /// 输入框是否正在编辑（字段编辑器是第一响应者）
    var isEditingText: Bool {
        guard let tv = window?.firstResponder as? NSTextView else { return false }
        return (tv.delegate as? NSTextField) === field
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
        add.dimmed = full || busy
        pick.dimmed = (full || busy) && !picking
        pick.isOn = picking
        add.toolTip = full ? fullHelp : "带上别的：指一处、截一块屏幕；图片和文件用 ⌘V 贴进来"
        pick.toolTip = picking ? "不指了（Esc）" : full ? fullHelp : "\(CarryTools.pickTitle)：\(CarryTools.pickDetail)（\(CarryTools.pickKey)）"
        pick.setAccessibilityLabel(picking ? "不指了" : CarryTools.pickTitle)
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
        if let tv = editor, let w = window {
            let r = tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil)
            if r.origin.x.isFinite, r.origin.y.isFinite, r != .zero { return w.convertPoint(fromScreen: NSPoint(x: r.minX, y: r.midY)) }
        }
        let used = Self.measureCell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width
        let x = field.frame.minX + min(max(8, used), max(8, field.frame.width - 8))
        return contentView.convert(NSPoint(x: x, y: field.frame.maxY - Self.lineHeight / 2), to: nil)
    }

    func setMode(_ m: Mode, running: Bool, stopping: Bool, canSubmit: Bool = true) {
        mode = m
        switch m {
        case .mic:
            morph.setSymbol("mic.fill", pointSize: 15)
            morph.fill = NSColor(white: 1, alpha: 0.09)
            morph.baseTint = S.t1
            morph.setAccessibilityLabel("语音追问")
            morph.toolTip = "语音追问：点一下开始，或按住说话、松开发送（滑开取消）"
        case .send:
            morph.setSymbol("arrow.up", pointSize: 15)
            morph.fill = .white
            morph.baseTint = S.ink
            morph.setAccessibilityLabel("发送")
            morph.toolTip = !canSubmit ? "请等待对话连接后再发送" : running ? "插话：Agent 马上看到，不用等它做完" : "发送"
        case .stop:
            morph.setSymbol("stop.fill", pointSize: 12)
            morph.fill = .white
            morph.baseTint = S.ink
            morph.setAccessibilityLabel("停止")
            morph.toolTip = stopping ? "正在停止…" : "停止（按住可以插话）"
        case .rec:
            morph.setSymbol("arrow.up", pointSize: 15)
            morph.fill = .white
            morph.baseTint = S.ink
            morph.setAccessibilityLabel("结束语音追问")
            morph.toolTip = "说完了，发送"
        }
        morph.dimmed = (m == .stop && stopping) || (m == .send && !canSubmit)
        morph.setPulsing(m == .rec)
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
        let clean = NSMutableAttributedString(attributedString: d)
        clean.enumerateAttribute(.attachment, in: NSRange(location: 0, length: clean.length)) { value, range, _ in
            if value == nil { clean.setAttributes(Self.textAttributes, range: range) }
        }
        field.attributedStringValue = clean
        field.currentEditor()?.selectedRange = NSRange(location: clean.length, length: 0)
        lastTokens = tokenIDs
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
    private static let font = NSFont.systemFont(ofSize: 13.5)
    private static let morphSide: CGFloat = 36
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
        let t = now.string + "\u{1}" + Self.tokens(in: now).map(\.cell.label).joined(separator: "\u{1}")
        if let m = lastMeasure, m.text == t, m.width == width { return m.height }
        let h = min(Self.measure(now, width: width), Self.maxTextHeight)
        lastMeasure = (t, width, h)
        return h
    }

    static let toolSide: CGFloat = 28
    /// 小标签那一排：离顶边、左右两边多远，标签之间、两排之间隔多少，最下面一排离输入框的字多远
    private static let chipTop: CGFloat = 9
    private static let chipInset: CGFloat = 10
    private static let chipGap: CGFloat = 6
    private static let chipRowGap: CGFloat = 4
    private static let chipToText: CGFloat = 7

    /// 输入框左右：右边让开右端的钮和「＋」「指一处」
    private func fieldSpan(_ width: CGFloat) -> (x: CGFloat, w: CGFloat) {
        let x: CGFloat = 18
        let right = toolsShown ? width - 6 - Self.morphSide - 4 - 2 * Self.toolSide - 2 - 6 : width - 6 - Self.morphSide - 8
        return (x, max(0, right - x))
    }

    /// 小标签一个个往右排，放不下折到下一排（一个标签最宽一整排）
    private func chipFrames(width: CGFloat) -> [NSRect] {
        let x0 = Self.chipInset, maxX = max(x0 + 60, width - Self.chipInset)
        var x = x0, y = Self.chipTop
        return chipViews.map { v in
            let w = v.width(limit: maxX - x0)
            if x > x0, x + w > maxX {
                x = x0
                y += AgentCapsuleChip.height + Self.chipRowGap
            }
            defer { x += w + Self.chipGap }
            return NSRect(x: x, y: y, width: w, height: AgentCapsuleChip.height)
        }
    }

    /// 有小标签时，输入框（和整个胶囊）比没有时往下多出多少
    private func chipExtra(width: CGFloat) -> CGFloat {
        guard let last = chipFrames(width: width).last else { return 0 }
        return max(0, ceil(last.maxY + Self.chipToText - Self.textTop))
    }

    /// 胶囊要多高：一行是 48pt，多一行长一行；有小标签再加上那一排
    private func preferredHeight(forWidth w: CGFloat) -> CGFloat {
        let th = textHeight(width: fieldSpan(w).w)
        return max(AgentShellMetrics.capsule, ceil(th + AgentShellMetrics.capsule - Self.lineHeight)) + chipExtra(width: w)
    }

    override func layoutContent() {
        let b = contentView.bounds
        let s = Self.morphSide
        // 长高了：右端的钮贴底（和最后一行对齐），输入框贴着上面（胶囊长高时第一行不跳，新的一行从下面露出来）；只有一行、没有小标签时都上下居中
        morph.frame = NSRect(x: b.width - 6 - s, y: max(0, b.height - 6 - s), width: s, height: s)
        let t = Self.toolSide
        pick.frame = NSRect(x: morph.frame.minX - 4 - t, y: morph.frame.midY - t / 2, width: t, height: t)
        add.frame = NSRect(x: pick.frame.minX - 2 - t, y: pick.frame.minY, width: t, height: t)
        for (v, f) in zip(chipViews, chipFrames(width: b.width)) { v.frame = f }
        let span = fieldSpan(b.width)
        field.frame = NSRect(x: span.x, y: Self.textTop + chipExtra(width: b.width), width: span.w, height: textHeight(width: span.w))
    }
}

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

// MARK: - 展开着的长块：顶上钉一条「收起」

/// 过程 / 往前 N 轮展开得很长、往下滚到标题那行已经看不见时，中间一列顶上钉着的一条（2026-12-08）：
/// 「⌃ 收起 · 过程的标题」，点一下收起那一块、滚回它的标题那行（外壳摆放、决定什么时候露）。整条都能点
final class AgentStickyCollapseBar: AIGlassBlock {
    static let height: CGFloat = 34
    var onTap: (() -> Void)?
    private let tap = AgentShellTap(label: "收起")
    private let icon = AgentShellImage(symbol: "chevron.up", size: 11, weight: .semibold, color: S.t1)
    private let label = AgentShellText()
    private(set) var text = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        radius = 17
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 14, height: 8)
        tap.layer?.cornerRadius = 17
        tap.hoverColor = NSColor(white: 1, alpha: 0.07)
        tap.pressColor = NSColor(white: 1, alpha: 0.12)
        tap.pressScales = false
        tap.onPress = { [weak self] in self?.onTap?() }
        tap.addSubview(icon)
        tap.addSubview(label)
        contentView.addSubview(tap)
        measureContent = { _ in Self.height }
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 「收起」后面跟着的那一块是什么（过程的标题 /「往前 3 轮」）
    func setText(_ t: String) {
        guard t != text else { return }
        text = t
        let a = NSMutableAttributedString(attributedString: S.text("收起", S.font(12.5, .semibold), S.t1))
        if !t.isEmpty { a.append(S.text(" · " + t, S.font(12.5), S.t2)) }
        label.text = a
        tap.setAccessibilityLabel(t.isEmpty ? "收起" : "收起：" + t)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        icon.frame = NSRect(x: 14, y: floor((b.height - 14) / 2), width: 14, height: 14)
        let s = label.naturalSize
        let w = min(s.width, max(0, b.width - 36 - 14))
        label.frame = NSRect(x: 36, y: floor((b.height - s.height) / 2), width: w, height: s.height)
    }
}
