// AgentRailLegacyPile.swift — 卡片栏里的一摞（结果卡、要你拍板的）和它最上面那张标题上面那一行
//（旧排法：应用里已经是卡片夹，只有 AnswerDemo 还走；要删时 AgentRailLegacy*.swift 一起删）
import Cocoa
import QuartzCore

// MARK: - 一摞：最上面那张 + 后面两张错开露出的边角（稿里 .pilew > .pk）

/// 后面露出边角的那张：和玻璃块一个样子（深色、上面亮一点、细描边、同样的圆角），只露出边角
private final class AgentPileBack: CAGradientLayer {
    override init() {
        super.init()
        cornerRadius = AIGlassBlock.cornerRadius
        cornerCurve = .continuous
        masksToBounds = true
        borderWidth = 1
        startPoint = CGPoint(x: 0.5, y: 0)
        endPoint = CGPoint(x: 0.5, y: 1)
        isHidden = true
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 第几张（1 = 紧挨着上面那张，亮一点；2 = 最后面，暗一点）
    func look(_ k: Int) {
        let top = k == 1 ? NSColor(srgbRed: 46 / 255, green: 46 / 255, blue: 54 / 255, alpha: 0.94)
                         : NSColor(srgbRed: 37 / 255, green: 37 / 255, blue: 44 / 255, alpha: 0.9)
        let bottom = k == 1 ? NSColor(srgbRed: 27 / 255, green: 27 / 255, blue: 32 / 255, alpha: 0.94)
                            : NSColor(srgbRed: 22 / 255, green: 22 / 255, blue: 26 / 255, alpha: 0.9)
        colors = [top.cgColor, bottom.cgColor]
        borderColor = NSColor(white: 1, alpha: k == 1 ? 0.13 : 0.09).cgColor
    }
}

final class AgentPileView: AgentShellFlipped {
    static let padTop: CGFloat = 4
    /// 底下留够后面两张露出来的边（最后面那张往下错 10pt，再加转一点甩出来的 ~3.5pt）：
    /// 露出来的边要在自己的范围里，不然压到下一块上、卡片栏算命中时也被切掉（那里画着东西却点不中）
    static let padBottom: CGFloat = 14
    /// 后面两张：和上面那张一样的玻璃卡，往里收一点、往下错一点、各转一点（一左一右），只露出底下一条边和两个角。
    /// 稿里是绕下方 120% 处转 ±3°：卡片又宽又矮时两个下角各甩出 10pt，看着像两块歪了的板子；这里转得小、靠往下错开露边
    struct Back { var inset: CGFloat; var drop: CGFloat; var tilt: CGFloat }
    static let back1 = Back(inset: 7, drop: 5, tilt: 1.1)
    static let back2 = Back(inset: 14, drop: 10, tilt: -1.1)
    private(set) var card: AICardView?
    private(set) var count = 0
    var fade: AIBlockFade? { didSet { if fade != oldValue { applyFade() } } }
    private let peekHost = AgentShellFlipped()
    private let k1 = AgentPileBack()
    private let k2 = AgentPileBack()
    /// 翻页时旧的那张的静态图（滑出去、塞回后面）
    private var ghost: AIGhostView?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 100))
        wantsLayer = true
        layer?.masksToBounds = false
        peekHost.wantsLayer = true
        peekHost.layer?.masksToBounds = false
        addSubview(peekHost)
        k2.look(2)
        k1.look(1)
        for l in [k2, k1] { peekHost.layer?.addSublayer(l) }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("一摞结果卡")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 换最上面那张 / 张数（2 张露一角，3 张以上露两角）
    func setCard(_ v: AICardView?, count n: Int) {
        if card !== v {
            card?.fade = nil
            if let old = card, old.superview === self {
                old.layer?.removeAnimation(forKey: "pileIn")
                old.removeFromSuperview()
            }
            card = v
            if let v { addSubview(v) }
        }
        count = n
        k1.isHidden = n < 2
        k2.isHidden = n < 3
        needsLayout = true
    }

    func height(forWidth w: CGFloat) -> CGFloat { (card?.height(forWidth: w) ?? 0) + Self.padTop + Self.padBottom }


    override func layout() {
        super.layout()
        let b = bounds
        card?.frame = NSRect(x: 0, y: Self.padTop, width: b.width, height: max(0, b.height - Self.padTop - Self.padBottom))
        peekHost.frame = b
        // 外面在带动画排（AIMotion.animateFrame：高度变了）：后面两张跟着一起动；平时直接到位
        let ctx = NSAnimationContext.current
        let animating = ctx.allowsImplicitAnimation && ctx.duration > 0 && window != nil
        CATransaction.begin()
        if animating {
            CATransaction.setAnimationDuration(ctx.duration)
            CATransaction.setAnimationTimingFunction(ctx.timingFunction ?? AIMotion.easeOut)
        } else {
            CATransaction.setDisableActions(true)
        }
        // 后面两张：左右各收 inset、底边比上面那张低 drop，绕自己的中心转一点
        let c = NSRect(x: 0, y: Self.padTop, width: b.width, height: max(0, b.height - Self.padTop - Self.padBottom))
        for (l, k) in [(k1, Self.back1), (k2, Self.back2)] as [(CALayer, Back)] {
            let h = max(0, c.height - k.drop)
            l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            l.bounds = CGRect(x: 0, y: 0, width: max(0, c.width - 2 * k.inset), height: h)
            l.position = CGPoint(x: c.midX, y: c.maxY + k.drop - h / 2)
            let t = CATransform3DMakeRotation(k.tilt * .pi / 180, 0, 0, 1)
            if !CATransform3DEqualToTransform(l.transform, t) { l.transform = t }
        }
        CATransaction.commit()
        applyFade()
    }

    /// 画出来的范围（自己坐标）：上面那张 + 露出来的边角
    var drawnRect: NSRect {
        var r = card?.frame ?? .zero
        for l in [k1, k2] where !l.isHidden { r = r.union(peekHost.convert(l.frame, to: self)) }
        return r
    }

    // MARK: 翻页（审阅页 #pile：一摞扇形的卡片切换）

    /// 最上面那张现在的样子（翻页前拍下来，翻的时候滑出去）
    func snapshotTop() -> (NSImage, NSRect)? {
        guard let c = card, c.superview === self, c.frame.height > 0, let img = c.snapshotImage() else { return nil }
        return (img, c.frame)
    }

    /// 翻页 / 下一张升上来（480ms 弹簧、轻微过冲）：
    /// - d = 1（›、一摞里稍后 / 忽略）：旧的那张往右滑出去、转一点，再塞回后面（淡成露边角的那张）；新的从后面那摞里升上来、回正、放大到最上面
    /// - d = -1（‹）：反过来 —— 新的从后面往左抽出来、再落到最上面；旧的沉回后面那摞
    /// - ghost = nil（一摞里拍了板：旧的飞进「处理过」）：只有新的升上来
    /// 减弱动态效果：150ms 淡入淡出，不挪不转
    func flip(direction d: CGFloat, from old: (NSImage, NSRect)?) {
        ghost?.removeFromSuperview()
        ghost = nil
        guard let c = card, let cl = AIMotion.layer(c) else { return }
        let reduce = AIMotion.reduceMotion
        // 后面那张的样子（以卡片中心为准）：小一点、往下一点、转一点
        func pose(_ l: CALayer, dx: CGFloat, dy: CGFloat, deg: CGFloat, scale k: CGFloat) -> CATransform3D {
            let t = CATransform3DConcat(AIMotion.centered(k, in: l), AIMotion.rotated(deg, in: l))
            return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
        }
        if let (img, f) = old {
            let g = AIGhostView(frame: f)
            g.image = img
            // 先在新的那张上面（往外滑），后半段塞到它后面
            addSubview(g, positioned: .above, relativeTo: c)
            ghost = g
            if let gl = AIMotion.layer(g) {
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self, weak g] in
                    g?.removeFromSuperview()
                    if self?.ghost === g { self?.ghost = nil }
                }
                if reduce {
                    let o = CABasicAnimation(keyPath: "opacity")
                    o.fromValue = 1
                    o.toValue = 0
                    o.duration = AIMotion.reducedFade
                    o.fillMode = .forwards
                    o.isRemovedOnCompletion = false
                    gl.add(o, forKey: "pileOut")
                } else {
                    let back = pose(gl, dx: 0, dy: Self.back2.drop + 2, deg: Self.back2.tilt, scale: 0.92)
                    let t = CAKeyframeAnimation(keyPath: "transform")
                    if d > 0 {
                        // 往右掀开一点、转一点（不出窗口边），再塞回最后面
                        t.values = [CATransform3DIdentity, pose(gl, dx: Self.peel, dy: -5, deg: 3, scale: 0.98), back].map { NSValue(caTransform3D: $0) }
                        t.keyTimes = [0, 0.42, 1]
                    } else {
                        // 沉回紧挨着的那张（back1）
                        t.values = [CATransform3DIdentity, pose(gl, dx: 0, dy: Self.back1.drop + 1, deg: Self.back1.tilt, scale: 0.96)].map { NSValue(caTransform3D: $0) }
                        t.keyTimes = [0, 1]
                    }
                    t.timingFunctions = [AIMotion.easeOut, AIMotion.easeInOut]
                    // 塞到后面以后很快淡掉：玻璃是半透明的，压在新的那张底下还看得见
                    let z = CAKeyframeAnimation(keyPath: "zPosition")
                    z.values = d > 0 ? [1, 1, -1] : [1, -1, -1]
                    z.keyTimes = d > 0 ? [0, 0.42, 1] : [0, 0.3, 1]
                    z.calculationMode = .discrete
                    let o = CAKeyframeAnimation(keyPath: "opacity")
                    o.values = d > 0 ? [1, 1, 0, 0] : [1, 0.5, 0, 0]
                    o.keyTimes = d > 0 ? [0, 0.42, 0.62, 1] : [0, 0.3, 0.55, 1]
                    let grp = CAAnimationGroup()
                    grp.animations = [t, z, o]
                    grp.duration = AIMotion.morph
                    grp.fillMode = .forwards
                    grp.isRemovedOnCompletion = false
                    gl.add(grp, forKey: "pileOut")
                }
                CATransaction.commit()
            }
            // 兜底：显示器休眠时动画不推进
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.morph + 0.2) { [weak self, weak g] in
                g?.removeFromSuperview()
                if self?.ghost === g { self?.ghost = nil }
            }
        }
        // 新的那张：从后面那摞里升上来（‹ 时先往左抽出来），回正、放大到最上面
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = reduce ? 0 : 0.35
        o.toValue = 1
        o.duration = reduce ? AIMotion.reducedFade : AIMotion.switchFast
        o.timingFunction = AIMotion.easeOut
        var anims: [CAAnimation] = [o]
        if !reduce {
            // 从紧挨着的那张（back1）的样子升上来；‹ 时从最后面（back2）往左抽出来
            let from = d > 0 || old == nil ? pose(cl, dx: 0, dy: Self.back1.drop + 1, deg: Self.back1.tilt, scale: 0.96)
                                            : pose(cl, dx: 0, dy: Self.back2.drop + 2, deg: Self.back2.tilt, scale: 0.92)
            let t = CAKeyframeAnimation(keyPath: "transform")
            if d < 0 && old != nil {
                t.values = [from, pose(cl, dx: -Self.peel, dy: -5, deg: -3, scale: 0.98), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
                t.keyTimes = [0, 0.42, 1]
                t.timingFunctions = [AIMotion.easeOut, AIMotion.spring]
                let z = CAKeyframeAnimation(keyPath: "zPosition")
                z.values = [-1, 2, 2]
                z.keyTimes = [0, 0.3, 1]
                z.calculationMode = .discrete
                anims.append(z)
            } else {
                t.values = [from, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
                t.keyTimes = [0, 1]
                t.timingFunctions = [AIMotion.spring]     // 稿里的弹簧：轻微过冲
            }
            anims.append(t)
        }
        let grp = CAAnimationGroup()
        grp.animations = anims
        grp.duration = reduce ? AIMotion.reducedFade : AIMotion.morph
        grp.fillMode = .backwards
        cl.add(grp, forKey: "pileIn")
        // 内容晚一点淡进来（跟着卡片升上来）；有旧的那张压在上面时等它塞到后面再出来，
        // 不然玻璃半透明，两张的字叠在一起
        c.fadeContentIn(delay: reduce ? 0 : old == nil ? 0.08 : AIMotion.morph * (d > 0 ? 0.4 : 0.3))
    }

    /// 翻页时掀开的幅度：卡片栏窗口四周只留了 24pt，再多就被窗口边切掉
    static let peel: CGFloat = 16

    /// 正在翻页（测试用）：新的那张上有翻页动画
    var isFlipping: Bool { card?.layer?.animation(forKey: "pileIn") != nil }

    private func applyFade() {
        guard let f = fade, let c = card, bounds.height > 0 else {
            card?.fade = nil
            peekHost.layer?.mask = nil
            return
        }
        let y0 = c.frame.minY
        c.fade = AIBlockFade(start: f.start - y0, end: f.end - y0, topLen: f.topLen, bottomLen: f.bottomLen)
        // 后面露出来的两张：同一条竖直方向的渐隐（遮罩比自己大一圈，转出去的边角也盖到）
        let pad: CGFloat = 24
        let mr = bounds.insetBy(dx: -pad, dy: -pad)
        let h = mr.height
        var s = f.start, e = max(f.start, f.end)
        var a = s + max(0, f.topLen), z = e - max(0, f.bottomLen)
        if z < a { let mid = (a + z) / 2; a = mid; z = mid }
        s = min(s, a); e = max(e, z)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max((y + pad) / h, 0), 1))) }
        let g = (peekHost.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = mr
        g.colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
        g.locations = [0, u(s), u(a), u(z), u(e), 1]
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint = CGPoint(x: 0.5, y: 1)
        peekHost.layer?.mask = g
        CATransaction.commit()
    }
}

// MARK: - 一摞最上面那张标题上面那行：摞着 i / n ⌄ · 小圆点 · ‹ ›

final class AgentPileHeader: AgentShellFlipped {
    var onSpread: (() -> Void)?
    var onMove: ((Int) -> Void)?
    var onPick: ((Int) -> Void)?
    private(set) var index = 0
    private(set) var count = 0
    let spreadTap = AgentShellTap(label: "摊开看全部")
    private let spreadText = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private var dots: [AgentShellTap] = []
    let prevTap = AgentShellTap(label: "上一张")
    let nextTap = AgentShellTap(label: "下一张")
    private let prevIcon = AgentShellImage(symbol: "chevron.left", size: 11, weight: .semibold, color: AgentShellStyle.t2)
    private let nextIcon = AgentShellImage(symbol: "chevron.right", size: 11, weight: .semibold, color: AgentShellStyle.t2)
    private let hairline = AgentShellFlipped()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 348, height: 31))
        spreadTap.layer?.cornerRadius = 10
        spreadTap.onPress = { [weak self] in self?.onSpread?() }
        spreadTap.toolTip = "摊开看全部（往里扩成两列）"
        spreadTap.addSubview(spreadText)
        spreadTap.addSubview(chevron)
        addSubview(spreadTap)
        for (t, icon, d) in [(prevTap, prevIcon, -1), (nextTap, nextIcon, 1)] {
            t.layer?.cornerRadius = 11
            t.addSubview(icon)
            t.onPress = { [weak self] in self?.onMove?(d) }
            addSubview(t)
        }
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        addSubview(hairline)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(index i: Int, count n: Int, unseen: [Bool]) {
        index = i
        count = n
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("摞着 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(i + 1) / \(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        spreadText.text = t
        spreadTap.setAccessibilityLabel("摞着第 \(i + 1) 张，共 \(n) 张；摊开看全部")
        if dots.count != n {
            dots.forEach { $0.removeFromSuperview() }
            dots = (0..<n).map { k in
                let d = AgentShellTap(label: "第 \(k + 1) 张")
                d.hoverColor = nil
                d.pressColor = nil
                let dot = CALayer()
                dot.cornerRadius = 2.5
                dot.shadowOffset = .zero
                d.layer?.addSublayer(dot)
                d.onPress = { [weak self] in self?.onPick?(k) }
                addSubview(d)
                return d
            }
        }
        for (k, d) in dots.enumerated() {
            guard let dot = d.layer?.sublayers?.last else { continue }
            let nw = k != i && unseen.indices.contains(k) && unseen[k]
            dot.backgroundColor = (k == i ? NSColor.white : nw ? AgentShellStyle.rgb(0x3fb0ff) : NSColor(white: 1, alpha: 0.2)).cgColor
            dot.shadowColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
            dot.shadowOpacity = nw ? 0.8 : 0
            dot.shadowRadius = 3
            d.setAccessibilityValue(k == i ? "当前" : nw ? "有更新" : nil)
        }
        prevTap.enabled = i > 0
        prevTap.alphaValue = i > 0 ? 1 : 0.28
        nextTap.enabled = i < n - 1
        nextTap.alphaValue = i < n - 1 ? 1 : 0.28
        needsLayout = true
    }

    /// 按在这一行的空白处：不当长按、不当收起
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let w = bounds.width, rowH: CGFloat = 22
        let ts = spreadText.naturalSize
        let tw = ceil(ts.width) + 5 + 12
        spreadTap.frame = NSRect(x: -4, y: 1, width: tw + 12, height: 20)
        spreadText.frame = NSRect(x: 6, y: floor((20 - ts.height) / 2), width: ceil(ts.width), height: ts.height)
        chevron.frame = NSRect(x: 6 + ceil(ts.width) + 5, y: 4, width: 12, height: 12)
        var x = spreadTap.frame.maxX + 6
        for d in dots {
            d.frame = NSRect(x: x, y: 0, width: 9, height: rowH)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            d.layer?.sublayers?.last?.frame = CGRect(x: 2, y: (rowH - 5) / 2, width: 5, height: 5)
            CATransaction.commit()
            x += 9
        }
        nextTap.frame = NSRect(x: w + 6 - 26, y: 0, width: 26, height: rowH)
        prevTap.frame = NSRect(x: nextTap.frame.minX - 2 - 26, y: 0, width: 26, height: rowH)
        prevIcon.frame = prevTap.bounds
        nextIcon.frame = nextTap.bounds
        hairline.frame = NSRect(x: -2, y: bounds.height - 1, width: w + 4, height: 1)
    }
}

// MARK: - 一摞要你拍板的：最上面那张标题上面那行（稿里 .dkh）：● 要你拍板 i / n ⌄ · 小圆点 ·［稍后的］…… 稍后

final class AgentDeckHeader: AgentShellFlipped {
    var onSpread: (() -> Void)?
    var onLater: (() -> Void)?
    var onIgnore: (() -> Void)?
    private(set) var index = 0
    private(set) var total = 0
    private(set) var later = false
    private(set) var canDefer = true
    let spreadTap = AgentShellTap(label: "要你拍板")
    let laterButton = AgentShellTextButton("稍后", size: 11.5)
    /// 忽略：这张不拍板、直接关掉（进「用过的」，什么都不发）
    let ignoreButton = AgentShellTextButton("忽略", size: 11.5)
    private(set) var canIgnore = true
    private let dot = AgentShellFlipped()
    private let countText = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private let dotsHost = AgentShellFlipped()
    private var dots: [CALayer] = []
    private let laterTag = AgentShellFlipped()
    private let laterText = AgentShellText(AgentShellStyle.text("稍后的", AgentShellStyle.font(10.5), AgentShellStyle.amber))
    private let hairline = AgentShellFlipped()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 348, height: 31))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        addSubview(dot)
        spreadTap.layer?.cornerRadius = 10
        spreadTap.toolTip = "摊开看全部"
        spreadTap.onPress = { [weak self] in self?.onSpread?() }
        spreadTap.addSubview(countText)
        spreadTap.addSubview(chevron)
        addSubview(spreadTap)
        dotsHost.wantsLayer = true
        addSubview(dotsHost)
        laterTag.wantsLayer = true
        laterTag.layer?.borderWidth = 1
        laterTag.layer?.borderColor = AgentShellStyle.amber.withAlphaComponent(0.35).cgColor
        laterTag.addSubview(laterText)
        addSubview(laterTag)
        laterButton.onPress = { [weak self] in self?.onLater?() }
        laterButton.toolTip = "这张放到最后"
        laterButton.setAccessibilityHelp("这张放到最后，等会儿再拍")
        addSubview(laterButton)
        ignoreButton.onPress = { [weak self] in self?.onIgnore?() }
        ignoreButton.toolTip = "不拍板，这张关掉（进「用过的」，Agent 下一轮会知道）"
        ignoreButton.setAccessibilityHelp("不拍板，这张关掉")
        addSubview(ignoreButton)
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        addSubview(hairline)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// index：最上面这张是第几件；total：一共几件（处理过的在前面，小圆点绿）；later：这张是「稍后」放回来的；
    /// canDefer：还剩 ≥ 2 张、这张没在办（能摊开、能「稍后」）
    func update(index i: Int, total n: Int, later: Bool, canDefer: Bool, canIgnore: Bool = true) {
        index = i
        total = n
        self.later = later
        self.canDefer = canDefer
        self.canIgnore = canIgnore
        ignoreButton.isHidden = !canIgnore
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("要你拍板 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(i) / \(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        countText.text = t
        spreadTap.setAccessibilityLabel("要你拍板第 \(i) 件，共 \(n) 件" + (canDefer ? "；摊开看全部" : ""))
        spreadTap.enabled = canDefer
        spreadTap.hoverColor = canDefer ? NSColor(white: 1, alpha: 0.07) : nil
        chevron.isHidden = !canDefer
        laterButton.isHidden = !canDefer
        laterTag.isHidden = !later
        if dots.count != n {
            dots.forEach { $0.removeFromSuperlayer() }
            dots = (0..<n).map { _ in
                let d = CALayer()
                d.cornerRadius = 2.5
                dotsHost.layer?.addSublayer(d)
                return d
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(AIMotion.switchNormal)
        for (k, d) in dots.enumerated() {
            d.backgroundColor = (k < i - 1 ? AgentShellStyle.green : k == i - 1 ? NSColor.white : NSColor(white: 1, alpha: 0.2)).cgColor
        }
        CATransaction.commit()
        needsLayout = true
    }

    /// 小圆点的颜色（测试用）：ok 处理过 / on 现在这张 / off 还没到
    var dotLooks: [String] {
        dots.indices.map { $0 < index - 1 ? "ok" : $0 == index - 1 ? "on" : "off" }
    }

    /// 按在这一行的空白处：不当长按、不当收起
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let w = bounds.width, rowH: CGFloat = 22
        dot.frame = NSRect(x: 0, y: floor((rowH - 7) / 2), width: 7, height: 7)
        let ts = countText.naturalSize
        let tw = ceil(ts.width) + (chevron.isHidden ? 0 : 5 + 12)
        spreadTap.frame = NSRect(x: 7 + 8 - 6, y: 1, width: tw + 12, height: 20)
        countText.frame = NSRect(x: 6, y: floor((20 - ts.height) / 2), width: ceil(ts.width), height: ts.height)
        chevron.frame = NSRect(x: 6 + ceil(ts.width) + 5, y: 4, width: 12, height: 12)
        var x = spreadTap.frame.maxX + 4
        dotsHost.frame = NSRect(x: x, y: 0, width: CGFloat(dots.count) * 9, height: rowH)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, d) in dots.enumerated() { d.frame = CGRect(x: CGFloat(k) * 9, y: (rowH - 5) / 2, width: 5, height: 5) }
        CATransaction.commit()
        x = dotsHost.frame.maxX + 4
        if !laterTag.isHidden {
            let ls = laterText.naturalSize
            laterTag.frame = NSRect(x: x, y: floor((rowH - 16) / 2), width: ceil(ls.width) + 12, height: 16)
            laterTag.layer?.cornerRadius = 8
            laterText.frame = NSRect(x: 6, y: floor((16 - ls.height) / 2), width: ceil(ls.width), height: ls.height)
        }
        // 右边：［忽略］［稍后］（稍后在最右；只剩不能稍后时忽略靠右）
        var rx = w + 6
        if !laterButton.isHidden {
            let bs = laterButton.preferredSize
            laterButton.frame = NSRect(x: rx - bs.width, y: floor((rowH - bs.height) / 2), width: bs.width, height: bs.height)
            rx = laterButton.frame.minX - 2
        }
        if !ignoreButton.isHidden {
            let gs = ignoreButton.preferredSize
            ignoreButton.frame = NSRect(x: rx - gs.width, y: floor((rowH - gs.height) / 2), width: gs.width, height: gs.height)
        }
        hairline.frame = NSRect(x: -2, y: bounds.height - 1, width: w + 4, height: 1)
    }
}
