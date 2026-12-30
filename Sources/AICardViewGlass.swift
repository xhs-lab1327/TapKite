// AICardViewGlass.swift — 所有黑块共用的玻璃容器（AIGlassBlock）：材质、边缘虚化、阴影、静态图
import Cocoa
import QuartzCore

// MARK: - 玻璃块

/// 所有黑块的容器：玻璃（macOS 26 起是系统的液态玻璃，之前是毛玻璃）+ 铺满整块的深色（coreAlpha，一直到边、不化开）+ 细描边 + 阴影。
/// 字的底处处一样黑（深色桌面、白色窗口上都一样清楚）；玻璃只在描边那一圈高光和透进来的一点底色里看得出
/// 滚动区边缘虚化：start / end 是块自己坐标里（翻转，顶上是 0）还看得见的范围，往里 topLen / bottomLen 从透明渐变到不透明
struct AIBlockFade: Equatable {
    var start: CGFloat
    var end: CGFloat
    var topLen: CGFloat
    var bottomLen: CGFloat
}

class AIGlassBlock: NSView {
    static let cornerRadius: CGFloat = 22

    /// 放内容的地方（翻转坐标），frame 已按 insets 缩进
    let contentView: NSView = AICFlipped()
    /// 圆角（高度不到 2 倍时按一半画，胶囊 / 圆钮）
    var radius: CGFloat = AIGlassBlock.cornerRadius {
        didSet {
            guard radius != oldValue else { return }
            clip.layer?.cornerRadius = radius
            rim.radius = radius
            if fade == nil { (backdrop as? NSVisualEffectView)?.maskImage = Self.roundedMask(radius: radius) }
            needsLayout = true
        }
    }
    /// 滚动区边缘虚化（nil = 不虚化）
    var fade: AIBlockFade? { didSet { if fade != oldValue { applyFade() } } }
    var insets = NSEdgeInsets(top: 13, left: 16, bottom: 13, right: 16) {
        didSet { needsLayout = true; invalidateIntrinsicContentSize() }
    }
    /// 以前是深色核心边缘化开的距离；现在黑色铺满整块，这个值不再影响画面（各处还在设，留着不动）
    var feather = CGSize(width: 24, height: 18) { didSet { if feather != oldValue { updateCore() } } }
    /// 确认卡：琥珀描边 + 光晕；变成 true 时呼吸两下
    var amber = false {
        didSet {
            guard amber != oldValue else { return }
            rim.amber = amber
            updateGlowPlacement()
            updateShadowLayers()
            if amber { pulseGlow() } else { glow.removeAllAnimations() }
        }
    }
    var dimmed = false { didSet { contentView.alphaValue = dimmed ? 0.45 : 1 } }
    /// 不画自己的玻璃、底色、描边、阴影和光晕，只剩内容：住在别的玻璃块里的时候用（卡片夹的阅读区里那张卡）
    var chromeless = false {
        didSet {
            guard chromeless != oldValue else { return }
            for v in [glassHost, tint, core, rim] as [NSView] { v.isHidden = chromeless }
            updateGlowPlacement()
            updateShadowLayers()
        }
    }
    /// 块下面的阴影（和琥珀光晕一样画在 bounds 外，宿主窗口要留约 20pt 的边）。
    /// 放进「自己画阴影」的透明窗口（!isOpaque && hasShadow，窗口服务器按内容的不透明度算阴影）后自动不画：
    /// 块外面留下半透明的阴影像素会把点击吃掉（完全透明的地方点击才穿透）；琥珀光晕照样画在块里
    var castsShadow = true { didSet { updateShadowLayers() } }
    /// 给内容宽度、返回内容高度
    var measureContent: ((CGFloat) -> CGFloat)?

    private let shadowView = AICPassThrough()
    private let dropShadow = CALayer()
    private let glow = CALayer()
    private let shadowMask = CAShapeLayer()
    private let clip = AICFlipped()
    /// 玻璃：macOS 26 起是系统的液态玻璃（NSGlassEffectView，深色外观），之前是毛玻璃（hudWindow）
    private let backdrop: NSView = AIGlassBlock.makeBackdrop()
    /// 只装着玻璃的一层：边缘虚化的遮罩挂在这里
    private let glassHost = AICPassThrough()
    /// 玻璃上面的几层（底色、深色核心、内容、描边）：边缘虚化时整体加渐变遮罩
    private let body = AICFlipped()
    private let tint = AICFlipped()
    private let core = AICFlipped()
    private let rim = AICRim()
    private let flashView = AICPassThrough()

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)     // 浅色模式也是黑块
        wantsLayer = true
        layer?.masksToBounds = false

        // 阴影 / 光晕：只画在块外面（块里面是半透明玻璃，不能被阴影压暗）
        shadowView.wantsLayer = true
        shadowView.layer?.masksToBounds = false
        shadowMask.fillRule = .evenOdd
        shadowView.layer?.mask = shadowMask
        for l in [dropShadow, glow] {
            l.shadowOffset = .zero
            shadowView.layer?.addSublayer(l)
        }
        dropShadow.shadowColor = NSColor.black.cgColor
        dropShadow.shadowOpacity = 0.55
        dropShadow.shadowRadius = 16
        dropShadow.shadowOffset = CGSize(width: 0, height: 14)   // 翻转坐标：正数朝下
        glow.shadowColor = AIC.amber.cgColor
        glow.shadowOpacity = 0.55
        glow.shadowRadius = 13
        glow.isHidden = true
        addSubview(shadowView)

        clip.wantsLayer = true
        clip.layer?.cornerRadius = Self.cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        addSubview(clip)

        (backdrop as? NSVisualEffectView)?.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        glassHost.wantsLayer = true
        glassHost.addSubview(backdrop)
        clip.addSubview(glassHost)

        body.wantsLayer = true
        clip.addSubview(body)
        tint.wantsLayer = true
        // 液态玻璃不整块压灰（边上那圈要透成透明的玻璃，压了就半透不透）；毛玻璃偏灰，压深一些
        tint.layer?.backgroundColor = NSColor(srgbRed: 26 / 255, green: 26 / 255, blue: 31 / 255, alpha: Self.liquid ? 0 : 0.34).cgColor
        body.addSubview(tint)

        core.wantsLayer = true
        core.layer?.contentsGravity = .resize
        body.addSubview(core)
        updateCore()

        innerGlowView.wantsLayer = true
        innerGlowView.isHidden = true
        innerGlow.fillColor = nil
        innerGlow.strokeColor = AIC.amber.withAlphaComponent(0.9).cgColor
        innerGlow.lineWidth = 3
        innerGlow.shadowColor = AIC.amber.cgColor
        innerGlow.shadowOpacity = 0.75
        innerGlow.shadowRadius = 9
        innerGlow.shadowOffset = .zero
        innerGlowView.layer?.addSublayer(innerGlow)
        body.addSubview(innerGlowView)        // 在内容下面、被圆角裁着：只剩往里的那一半光
        body.addSubview(contentView)
        body.addSubview(rim)
        flashView.wantsLayer = true
        flashView.layer?.masksToBounds = false
        addSubview(flashView)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 380, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宿主窗口自己画阴影：块里不再画（见 castsShadow）
    private(set) var windowDrawsShadow = false

    /// 琥珀光晕画在哪。平时画在块外面一圈；放进「自己画阴影」的透明窗口后改画在块里面贴着边的一圈 ——
    /// 窗口服务器按内容的不透明度算阴影，块外面那圈半透明的琥珀也算内容，它的外沿会多出一道黑边（像卡片外面又套了一圈细线）
    private let innerGlowView = AICPassThrough()
    private let innerGlow = CAShapeLayer()
    private func updateGlowPlacement() {
        glow.isHidden = !amber || windowDrawsShadow || chromeless
        innerGlowView.isHidden = !amber || !windowDrawsShadow || chromeless
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let w = window.map { !$0.isOpaque && $0.hasShadow } ?? false
        if w != windowDrawsShadow { windowDrawsShadow = w; updateGlowPlacement(); updateShadowLayers() }
    }

    /// 块里真的画出来的阴影 / 光晕（测试用）：边缘虚化时都不画
    var drawsDropShadow: Bool { castsShadow && !windowDrawsShadow && fade == nil && !chromeless }
    var drawsGlow: Bool { amber && fade == nil && !chromeless }

    private func updateShadowLayers() {
        dropShadow.isHidden = !(castsShadow && !windowDrawsShadow)
        // 半截露在外面（边缘虚化）的块不画阴影 / 光晕：会画到滚动区外面去
        shadowView.isHidden = chromeless || fade != nil || (dropShadow.isHidden && glow.isHidden)
    }

    /// 宽度 w 时整块的高度
    func fittingHeight(forWidth w: CGFloat) -> CGFloat {
        let inner = max(0, w - insets.left - insets.right)
        let h = measureContent?(inner) ?? contentView.fittingSize.height
        // 量的时候顺手排了子视图：量的宽度和现在不一样，下一轮布局要按真实宽度重排
        if abs(inner - contentView.bounds.width) > 0.5 { needsLayout = true }
        return ceil(insets.top + h + insets.bottom)
    }

    /// 实际画的圆角：不超过短边的一半
    private var drawnRadius: CGFloat { max(0, min(radius, bounds.width / 2, bounds.height / 2)) }

    override func layout() {
        super.layout()
        let b = bounds
        let r = drawnRadius
        shadowView.frame = b
        clip.frame = b
        clip.layer?.cornerRadius = r
        layoutGlass(b)
        if #available(macOS 26.0, *), let g = backdrop as? NSGlassEffectView { g.cornerRadius = r }
        body.frame = b
        tint.frame = b
        core.frame = b
        rim.frame = b
        flashView.frame = b
        innerGlowView.frame = b
        contentView.frame = NSRect(x: insets.left, y: insets.top, width: max(0, b.width - insets.left - insets.right),
                                   height: max(0, b.height - insets.top - insets.bottom))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil)
        dropShadow.frame = b
        // 阴影往里收 12pt（小圆钮收不了那么多）；圆角不能超过短边的一半（CGPath 会断言）
        let sr = b.insetBy(dx: min(12, max(0, b.width / 2 - 2)), dy: min(12, max(0, b.height / 2 - 2)))
        let sc = max(0, min(r - 8, sr.width / 2, sr.height / 2))
        dropShadow.shadowPath = CGPath(roundedRect: sr, cornerWidth: sc, cornerHeight: sc, transform: nil)
        glow.frame = b
        glow.shadowPath = shape
        innerGlow.frame = b
        innerGlow.path = shape
        let m = CGMutablePath()
        m.addRect(b.insetBy(dx: -80, dy: -80))
        m.addPath(shape)
        shadowMask.frame = b
        shadowMask.path = m
        CATransaction.commit()
        if fade != nil { applyFade() }
        updateCore()
        layoutContent()
    }

    // MARK: 玻璃跟着高度动画

    private var glassSize: CGSize = .zero
    /// 玻璃要长高时多留的一截（下次再长一点不用再改玻璃的大小）
    private static let glassHeadroom: CGFloat = 160
    /// 高度动画走到什么时候（之前深色核心按新旧里小的做）
    private var resizeUntil: CFTimeInterval = 0
    private var resizeGen = 0

    /// 液态玻璃一改大小就要重新取样：改的那几帧发亮，也跟不上高度动画（缩的时候直接跳到终点、长的时候落在后面）。
    /// 所以玻璃只长不缩，要长的时候多留一截；多出来的被外面带圆角的裁切挡住，高度动画只动裁切
    private func layoutGlass(_ b: NSRect) {
        let ctx = NSAnimationContext.current
        if ctx.allowsImplicitAnimation, ctx.duration > 0, coreSize.width > 0, coreSize != b.size {
            let now = CACurrentMediaTime()
            resizeUntil = max(resizeUntil, now + ctx.duration)
            resizeGen += 1
            let gen = resizeGen
            DispatchQueue.main.asyncAfter(deadline: .now() + (resizeUntil - now) + 0.03) { [weak self] in
                guard let self, self.resizeGen == gen else { return }
                self.resizeUntil = 0
                self.updateCore()
            }
        }
        guard Self.liquid else {
            glassHost.frame = b         // 毛玻璃跟得上动画，照常跟着走
            backdrop.frame = b
            glassSize = b.size
            return
        }
        guard fade == nil else { setGlass(b.size); return }
        var g = glassSize
        if abs(g.width - b.width) > 0.5 { g = CGSize(width: b.width, height: 0) }
        if g.height < b.height { g.height = b.height + Self.glassHeadroom }
        setGlass(g)
    }

    private func setGlass(_ size: CGSize) {
        let f = NSRect(origin: .zero, size: size)
        guard glassHost.frame != f || backdrop.frame != f else { return }
        // 不跟着外面的动画走：玻璃的大小一次到位（只长不缩时多出来的本来就看不见）
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0
            c.allowsImplicitAnimation = false
            glassHost.frame = f
            backdrop.frame = f
        }
        glassSize = size
    }

    // MARK: 边缘虚化

    private var fadedSize: CGSize = .zero

    private func applyFade() {
        guard let f = fade, bounds.height > 0, bounds.width > 0 else {
            body.layer?.mask = nil
            backdropFade(nil)
            updateShadowLayers()
            fadedSize = .zero
            return
        }
        updateShadowLayers()
        let h = bounds.height
        // 渐变停靠点要单调：两头的渐隐互相挤的时候各让一半
        var s = f.start, e = f.end
        if e < s { e = s }
        var a = s + max(0, f.topLen), z = e - max(0, f.bottomLen)
        if z < a { let mid = (a + z) / 2; a = mid; z = mid }
        s = min(s, a); e = max(e, z)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max(y / h, 0), 1))) }
        let g = (body.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = bounds
        let clear = NSColor.clear.cgColor, black = NSColor.black.cgColor
        g.colors = [clear, clear, black, black, clear, clear]
        g.locations = [0, u(s), u(a), u(z), u(e), 1]
        // 翻转视图的图层也是翻转的：单位坐标 y = 0 在顶上
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint = CGPoint(x: 0.5, y: 1)
        body.layer?.mask = g
        CATransaction.commit()
        backdropFade((s, a, z, e))
        fadedSize = bounds.size
    }

    /// 毛玻璃的遮罩：圆角矩形 × 竖直方向的渐隐（y 从顶上量）
    private static func fadedMask(size: CGSize, radius: CGFloat, start: CGFloat, top: CGFloat, bottom: CGFloat, end: CGFloat) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
            let h = max(1, rect.height)
            func u(_ y: CGFloat) -> CGFloat { min(max(y / h, 0), 1) }
            let colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor) as CFArray
            let locs: [CGFloat] = [0, u(start), u(top), u(bottom), u(end), 1]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
            }
            return true
        }
    }

    // MARK: 静态图

    /// 这一块现在的样子（飞进「用过的」的动画用）：离屏画不出毛玻璃，换成接近的深色底
    func snapshotImage() -> NSImage? {
        let b = bounds
        guard b.width > 0, b.height > 0, let rep = bitmapImageRepForCachingDisplay(in: b) else { return nil }
        let hid = (backdrop.isHidden, shadowView.isHidden, flashView.isHidden)
        // 先藏着等落地的（胶囊架上 alpha 0 的那个）也要拍出样子来：alpha 0 时拍出来是全透明的
        let alpha = alphaValue
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.isHidden = true
        shadowView.isHidden = true
        flashView.isHidden = true
        alphaValue = 1
        cacheDisplay(in: b, to: rep)
        (backdrop.isHidden, shadowView.isHidden, flashView.isHidden) = hid
        alphaValue = alpha
        CATransaction.commit()
        let r = drawnRadius
        return NSImage(size: b.size, flipped: false) { rect in
            NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 35 / 255, alpha: 0.94).setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            // 叠在深色底上（rep.draw(in:) 是整块覆盖，深色底就白画了）
            rep.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            return true
        }
    }

    /// 子类在这里排 contentView 里的东西（contentView.frame 已经设好）
    func layoutContent() {}

    /// 亮一下：描边 + 光晕 1.5 秒淡掉（更新了用蓝色，长按引用用白色）
    func flash(_ color: NSColor = NSColor(white: 1, alpha: 0.95)) {
        guard let host = flashView.layer else { return }
        let f = CALayer()
        f.frame = bounds
        f.cornerRadius = drawnRadius
        f.cornerCurve = .continuous
        f.borderWidth = 1.5
        f.borderColor = color.cgColor
        f.shadowColor = color.cgColor
        f.shadowOpacity = 0.7
        f.shadowRadius = 13
        f.shadowOffset = .zero
        f.opacity = 0
        host.addSublayer(f)
        CATransaction.begin()
        CATransaction.setCompletionBlock { f.removeFromSuperlayer() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = AIMotion.reduceMotion ? 0.4 : AIMotion.flash       // 减弱动态效果：照稿里 400ms
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
        f.add(a, forKey: "flash")
        CATransaction.commit()
    }

    /// 琥珀光呼吸两下（一呼一吸 1.5 秒）；减弱动态效果时常亮不呼吸
    private func pulseGlow() {
        guard !AIMotion.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "shadowOpacity")
        a.fromValue = 0.55
        a.toValue = 0.85
        a.duration = AIMotion.amberBreath / 2
        a.autoreverses = true
        a.repeatCount = 2
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(a, forKey: "pulse")
        let ia = CABasicAnimation(keyPath: "shadowOpacity")
        ia.fromValue = 0.75
        ia.toValue = 1
        ia.duration = AIMotion.amberBreath / 2
        ia.autoreverses = true
        ia.repeatCount = 2
        ia.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        innerGlow.add(ia, forKey: "pulse")
        let b = CABasicAnimation(keyPath: "shadowRadius")
        b.fromValue = 13
        b.toValue = 17
        b.duration = AIMotion.amberBreath / 2
        b.autoreverses = true
        b.repeatCount = 2
        b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(b, forKey: "pulseR")
    }

    // MARK: 玻璃和核心

    /// 用不用系统的液态玻璃（macOS 26 起）
    static var liquid: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    private static func makeBackdrop() -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = cornerRadius
            g.style = .regular                                // 磨砂的玻璃：透进来的那一点是糊开的底色，不是后面窗口里一个个清楚的字
            g.appearance = NSAppearance(named: .darkAqua)    // 深色的玻璃：白字压在上面看得清
            g.contentView = NSView()
            return g
        }
        let e = NSVisualEffectView()
        e.material = .hudWindow
        e.blendingMode = .behindWindow
        e.state = .active              // 应用常驻后台，跟随激活状态会变成灰色材质
        return e
    }

    /// 玻璃那层的边缘虚化：毛玻璃用 maskImage；液态玻璃用图层渐变遮罩（nil = 不虚化，只按圆角裁）
    private func backdropFade(_ f: (start: CGFloat, top: CGFloat, bottom: CGFloat, end: CGFloat)?) {
        if let e = backdrop as? NSVisualEffectView {
            e.maskImage = f.map { Self.fadedMask(size: bounds.size, radius: drawnRadius, start: $0.start, top: $0.top, bottom: $0.bottom, end: $0.end) }
                ?? Self.roundedMask(radius: radius)
            return
        }
        // 液态玻璃自己的图层上挂遮罩不起作用（玻璃照样画满）：挂在它外面那层（只装着玻璃）上
        guard let f, let l = glassHost.layer else { glassHost.layer?.mask = nil; return }
        if Self.liquid { setGlass(bounds.size) }    // 渐隐按块的高度算：玻璃不能留多出来的那截
        let h = max(1, bounds.height)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max(y / h, 0), 1))) }
        let g = (l.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = l.bounds
        g.colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
        g.locations = [0, u(f.start), u(f.top), u(f.bottom), u(f.end), 1]
        let flipped = glassHost.isFlipped
        g.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        g.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        l.mask = g
        CATransaction.commit()
    }

    private var coreKey = ""

    /// 深色核心：圆角矩形（往里缩一点）高斯模糊化开，四角跟着块的圆角走；九宫格拉伸（太小的块按实际大小画）
    private var coreSize: CGSize = .zero

    private func updateCore() {
        var b = bounds
        // 高度动画中按新旧里小的那个做：九宫格的边角两头都放得下（大的边角塞进小的高度会被压扁、发灰）；动画完了再按最终的做
        if CACurrentMediaTime() < resizeUntil, coreSize.width > 2 {
            b.size = CGSize(width: min(b.width, coreSize.width), height: min(b.height, coreSize.height))
        }
        guard b.width > 2, b.height > 2 else { return }
        coreSize = b.size
        let r = max(0, min(radius, b.width / 2, b.height / 2))
        // 整块铺满的深色（不再往边上化开）：以前中间一块黑、外面一圈透明玻璃，字贴着化开的那一段，后面是浅色窗口时
        // 字的底一半黑一半透，黑块在玻璃里又像另套了一个形状（试过矩形、羽化 24 / 12pt，过渡都别扭）。
        // 现在黑一直铺到边，玻璃只剩描边的高光和透进来的一点点底色；blur / edge 留着是给九宫格算边角用的
        let blur: CGFloat = 0, edge: CGFloat = 0
        let reach = r + blur * 1.5 + edge
        let capX = min(ceil(reach), floor(b.width / 2) - 1), capY = min(ceil(reach), floor(b.height / 2) - 1)
        let key = "\(r)|\(blur)|\(edge)|\(capX)|\(capY)"
        guard key != coreKey else { return }
        coreKey = key
        let size = CGSize(width: capX * 2 + 2, height: capY * 2 + 2)
        guard let img = Self.coreImage(size: size, radius: r, edge: edge, blur: blur) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        core.layer?.contents = img
        core.layer?.contentsScale = 2
        core.layer?.contentsCenter = CGRect(x: capX / size.width, y: capY / size.height, width: 2 / size.width, height: 2 / size.height)
        CATransaction.commit()
    }

    /// 黑块有多实：0.92 = 基本全黑，后面再亮也只透出一点点（白窗口上是深灰，不发白），字的底处处一样
    static let coreAlpha: CGFloat = 0.92

    // 深色核心：rgba(17,17,19,coreAlpha) 的圆角矩形；blur > 0 时再高斯模糊（现在不用）
    private static var coreCache: [String: CGImage] = [:]
    private static func coreImage(size: CGSize, radius: CGFloat, edge: CGFloat, blur: CGFloat) -> CGImage? {
        let key = "\(size.width)x\(size.height)|\(radius)|\(edge)|\(blur)"
        if let c = coreCache[key] { return c }
        let scale: CGFloat = 2
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: edge, dy: edge)
        let cr = max(0, min(radius - edge, rect.width / 2, rect.height / 2))
        ctx.setFillColor(CGColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: coreAlpha))
        if rect.width > 0, rect.height > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: cr, cornerHeight: cr, transform: nil))
            ctx.fillPath()
        }
        guard let sharp = ctx.makeImage() else { return nil }
        if blur <= 0 {
            if coreCache.count > 400 { coreCache.removeAll() }
            coreCache[key] = sharp
            return sharp
        }
        let ci = CIImage(cgImage: sharp)
        let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale / 2)).cropped(to: ci.extent)
        let img = coreContext.createCGImage(blurred, from: ci.extent)
        if coreCache.count > 400 { coreCache.removeAll() }
        coreCache[key] = img
        return img
    }
    private static let coreContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// 描边 + 顶部 1px 高光（稿里 inset 0 1px 0 rgba(255,255,255,.17)）；琥珀时描边换成 1.5px 琥珀
final class AICRim: AICFlipped {
    var amber = false { didSet { needsDisplay = true } }
    var radius = AIGlassBlock.cornerRadius { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = max(0, min(radius, bounds.width / 2, bounds.height / 2))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).addClip()
        let hl = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        hl.append(NSBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: 1), xRadius: r, yRadius: r))
        hl.windingRule = .evenOdd
        NSColor(white: 1, alpha: 0.17).setFill()
        hl.fill()
        NSGraphicsContext.restoreGraphicsState()

        let bw: CGFloat = amber ? 1.5 : 1
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: bw / 2, dy: bw / 2), xRadius: r - bw / 2, yRadius: r - bw / 2)
        p.lineWidth = bw
        (amber ? AIC.amber : NSColor(white: 1, alpha: 0.12)).setStroke()
        p.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
