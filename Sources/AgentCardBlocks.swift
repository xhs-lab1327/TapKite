// AgentCardBlocks.swift — Agent 对话卡片中间一列各块共用的样式和基础视图
//
// 各块各自成文件：问题胶囊、圆钮、问题全文 AgentQuestionPill，往前 N 轮 AgentHistoryBlock，过程 AgentProcessBlock，结论 AgentConclusionBlock，
// 输入胶囊 AgentInputCapsule；卡片下面的标注 AgentCardNoteBlock，长块顶上钉的「收起」AgentStickyCollapseBar。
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
