// AICardViewMotion.swift — 动效节奏：时长、曲线、开合时的位移 / 淡入淡出 / 转箭头；对话卡片那边也用
import Cocoa
import QuartzCore

// MARK: - 动效节奏（审阅页 #motion「一套节奏用到底」）

/// 卡片、中间一列、卡片栏、右上角胶囊架共用的几档时长和曲线（这几个文件里的动效都从这里取，不各写各的数）：
/// - 按压：按下 80ms 缩到 93%（整行宽的 98%），松开 320ms 弹簧弹回 —— 能点的都这样
/// - 小切换 200–340ms ease-out：图标互换、文字滚动、换语气、颜色、渐隐
/// - 块出现 440ms 弹簧，依次错开 45ms；高度 / 位置变化 340ms ease-out；收拢 200ms ease-in，从下往上错开 26ms
/// - 形变 / 飞行 480–760ms 弹簧、轻微过冲：卡片 ↔ 胶囊、飞到右上角、旧问题掉进历史
/// - 状态循环：流光 3.2 秒一圈，琥珀 1.5 秒一呼一吸
/// - 减弱动态效果：位移、缩放、飞行换成 150ms 淡入淡出，流光停住（静止的彩虹描边），琥珀常亮。
///   reduceMotion 每次现读；会一直转的（流光、琥珀）听 changed 通知马上换（系统设置变了、测试里改 override 都发）
enum AIMotion {
    static let pressDown: CFTimeInterval = 0.08
    static let pressUp: CFTimeInterval = 0.32
    static let pressScale: CGFloat = 0.93
    /// 整行宽的（选项那行、历史行、问题胶囊）只缩到 98%
    static let pressScaleWide: CGFloat = 0.98
    /// 小切换：快的（渐隐、颜色）/ 一般（文字滚动、图标互换）/ 慢的（问题换一句）
    static let switchFast: CFTimeInterval = 0.2
    static let switchNormal: CFTimeInterval = 0.26
    static let switchSlow: CFTimeInterval = 0.34
    static let appear: CFTimeInterval = 0.44
    static let stagger: CFTimeInterval = 0.045
    static let resize: CFTimeInterval = 0.34
    static let collapse: CFTimeInterval = 0.2
    static let collapseStagger: CFTimeInterval = 0.026
    /// 形变 / 飞行：短的（原地变形、胶囊长成卡）/ 一般 / 沿弧线飞远的
    static let morph: CFTimeInterval = 0.48
    static let flight: CFTimeInterval = 0.56
    static let flightLong: CFTimeInterval = 0.76
    static let shimmerPeriod: CFTimeInterval = 3.2
    static let amberBreath: CFTimeInterval = 1.5
    static let reducedFade: CFTimeInterval = 0.15

    /// 要加动画的那个视图的图层：卡片里的小视图是跟着上层「隐式」有图层的，刚放进窗口（换卡、摞里翻页）时图层还没建，
    /// 动画加不上去、整个动效悄悄没了 —— 这里没有就先让它自己带图层
    static func layer(_ v: NSView) -> CALayer? {
        if v.layer == nil { v.wantsLayer = true }
        return v.layer
    }
    /// 亮一下（更新了、引用了）的光圈淡掉 / 一行绿一下
    static let flash: CFTimeInterval = 1.5
    static let flashRow: CFTimeInterval = 1.1

    // 曲线（照稿里的 EZ）
    static var easeOut: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1) }
    static var easeIn: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.55, 0, 0.75, 0.2) }
    static var easeInOut: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1) }
    /// 弹簧（贝塞尔近似，轻微过冲）：NSAnimationContext / CABasicAnimation 用
    static var spring: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.34, 1.32, 0.44, 1) }
    /// 软一点的弹簧（胶囊架里挪位置）
    static var soft: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.3, 1.12, 0.4, 1) }

    /// 真的弹簧（阻尼 22、刚度 260，稿里「原生怎么做顺」），时长截到 duration（这时已经停稳）
    static func springAnimation(_ keyPath: String, duration: CFTimeInterval) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: keyPath)
        a.damping = 22
        a.stiffness = 260
        a.mass = 1
        a.duration = min(duration, a.settlingDuration)
        return a
    }

    /// 测试里强制（nil = 跟系统）；改了会发 changed
    static var reduceMotionOverride: Bool? {
        didSet { if reduceMotionOverride != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }
    static var reduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 「减弱动态效果」变了（在 NotificationCenter.default 上发；第一次 observe 时开始转发系统的通知）
    static let changed = Notification.Name("tapkite.aimotion.reduceMotionChanged")
    private static var forwarding: NSObjectProtocol?

    /// 听「减弱动态效果」的变化（主线程回调）；返回的令牌交给 NotificationCenter.default.removeObserver
    static func observe(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        if forwarding == nil {
            forwarding = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                                           object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }
        return NotificationCenter.default.addObserver(forName: changed, object: nil, queue: .main) { _ in handler() }
    }

    /// 绕图层中心缩放（视图的图层锚点在左下 / 左上角）
    static func centered(_ s: CGFloat, in layer: CALayer) -> CATransform3D {
        let b = layer.bounds
        let dx = b.width * (0.5 - layer.anchorPoint.x)
        let dy = b.height * (0.5 - layer.anchorPoint.y)
        var t = CATransform3DMakeTranslation(-dx, -dy, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
    }

    /// 按压：按下 80ms 缩小，松开 320ms 弹簧弹回（只加动画、不改图层的 transform；减弱动态效果时不缩）
    static func press(_ layer: CALayer?, down: Bool, scale: CGFloat? = nil) {
        guard let l = layer else { return }
        if reduceMotion { l.removeAnimation(forKey: "press"); return }
        let k = scale ?? (l.bounds.width > 160 ? pressScaleWide : pressScale)
        let small = NSValue(caTransform3D: centered(k, in: l))
        if down {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            a.toValue = small
            a.duration = pressDown
            a.timingFunction = easeOut
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            l.add(a, forKey: "press")
        } else {
            guard l.animation(forKey: "press") != nil else { return }
            let from = l.presentation()?.transform ?? CATransform3DIdentity
            let a = springAnimation("transform", duration: pressUp)
            a.fromValue = NSValue(caTransform3D: CATransform3DIsIdentity(from) ? centered(k, in: l) : from)
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            l.add(a, forKey: "press")
        }
    }
}

// MARK: - 开合（卡片收起 / 展开、选项展开、往前 N 轮、过程块）

/// 审阅页 #motion：高度 / 位置 340ms ease-out，新出来的内容淡入、收起的内容淡出，箭头转半圈；减弱动态效果：只淡入淡出（150ms），不挪不转
extension AIMotion {
    /// 块换位置 / 高度：340ms ease-out。在动画里当场排一遍块里的几层（毛玻璃、黑色核心、描边、内容区），玻璃跟着块一起长高 / 变矮；
    /// 块里的内容先按最终位置排好（新出来的东西不会从左上角长出来），玻璃没长到的地方裁掉 —— 和网页里 overflow:hidden 的高度过渡一样。
    /// 只设 frame（不在动画里排子视图）的话，系统只动块本身的图层，里面几层一下子就是新高度：展开时直接盖住下面的块，看着就是一跳
    static func animateFrame(_ v: NSView, to f: NSRect, duration: CFTimeInterval = resize) {
        if let g = v as? AIGlassBlock, abs(g.frame.width - f.width) < 0.5 { g.layoutContent() }
        let resized = v.frame.size != f.size
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = easeOut
            ctx.allowsImplicitAnimation = true
            v.frame = f
            if resized { v.needsLayout = true }
            v.layoutSubtreeIfNeeded()
        }
    }

    /// 块里的一项从旧位置 / 大小动到现在的（现在的已经排好；340ms ease-out）
    static func move(_ v: NSView, from old: NSRect) {
        let new = v.frame
        guard old != new, !reduceMotion, layer(v) != nil else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            v.frame = old
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = resize
            ctx.timingFunction = easeOut
            ctx.allowsImplicitAnimation = true
            v.frame = new
        }
    }

    /// 展开时新出来的内容淡入（等高度先动一点）
    static func fadeIn(_ v: NSView, delay: CFTimeInterval = 0.06) {
        guard let l = layer(v) else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = reduceMotion ? reducedFade : switchNormal
        a.timingFunction = easeOut
        a.beginTime = CACurrentMediaTime() + (reduceMotion ? 0 : delay)
        a.fillMode = .backwards
        l.add(a, forKey: "openFade")
    }

    /// 收起时拿掉的内容：原处留一张它的静态图淡出（块变矮时被玻璃裁掉），真的视图马上拿掉
    /// （静态图不接点击、读屏不念，收起后马上找按钮也找不到旧的）
    /// within：只有露在这一块里（host 的坐标，一般是滚动区露出来的那一块）的才留静态图、也只拍露出来的那一截；
    /// 看不见的不拍（几百行的列表每行拍一张要几百毫秒）。remove = false：真的视图留着，调用方自己藏起来下次再用
    static func fadeOut(_ views: [NSView], in host: NSView, within visible: NSRect? = nil, remove: Bool = true) {
        for v in views {
            defer { if remove { v.removeFromSuperview() } }
            guard v.superview === host, v.frame.width > 0, v.frame.height > 0, !v.isHidden, v.alphaValue > 0.01 else { continue }
            var part = v.frame
            if let visible {
                part = v.frame.intersection(visible)
                guard !part.isNull, part.width > 0, part.height > 0 else { continue }
            }
            guard let img = snapshot(v, rect: v.convert(part, from: host)) else { continue }
            fadeOut(img, frame: part, in: host, above: v)
        }
    }

    /// 视图现在的样子：按图层已经画好的内容拍（cacheDisplay 在点击处理里重画会拍出空白）；没有图层时才用 cacheDisplay。
    /// rect：只拍这一块（视图自己的坐标）
    static func snapshot(_ v: NSView, rect: NSRect? = nil) -> NSImage? {
        let b = v.bounds
        let r = (rect ?? b).intersection(b)
        guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
        let scale = v.window?.backingScaleFactor ?? 2
        if let l = v.layer, let ctx = CGContext(data: nil, width: Int(ceil(r.width * scale)), height: Int(ceil(r.height * scale)), bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.scaleBy(x: scale, y: scale)
            // 只拍 r：整张图里 r 那一块挪到位图原点（top = r 的上边离整张图上边多远）
            let top = v.isFlipped ? r.minY - b.minY : b.maxY - r.maxY
            ctx.translateBy(x: b.minX - r.minX, y: r.height + top - b.height)
            // 翻转的视图：图层里 y 朝下，位图 y 朝上
            if v.isFlipped && !l.isGeometryFlipped { ctx.translateBy(x: 0, y: b.height); ctx.scaleBy(x: 1, y: -1) }
            l.render(in: ctx)
            if let cg = ctx.makeImage() { return NSImage(cgImage: cg, size: r.size) }
        }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: r) else { return nil }
        v.cacheDisplay(in: r, to: rep)
        let img = NSImage(size: r.size)
        img.addRepresentation(rep)
        return img
    }

    /// 一张静态图放在 host 里 frame 处淡出，淡完拿掉（拿掉的整块用它自己的 snapshotImage）
    static func fadeOut(_ img: NSImage, frame: NSRect, in host: NSView, above: NSView? = nil) {
        let ghost = AIGhostView(frame: frame)
        ghost.image = img
        if let above, above.superview === host { host.addSubview(ghost, positioned: .above, relativeTo: above) } else { host.addSubview(ghost) }
        guard let l = layer(ghost) else { ghost.removeFromSuperview(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { ghost.removeFromSuperview() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = reduceMotion ? reducedFade : collapse
        a.timingFunction = easeIn
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "closeFade")
        CATransaction.commit()
        // 兜底：显示器休眠时动画不推进
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ghost.removeFromSuperview() }
    }

    /// 绕图层中心转 deg 度（视图的图层锚点在角上，和 centered 一样按锚点换算）
    static func rotated(_ deg: CGFloat, in l: CALayer) -> CATransform3D {
        let b = l.bounds
        let dx = b.width * (0.5 - l.anchorPoint.x), dy = b.height * (0.5 - l.anchorPoint.y)
        var t = CATransform3DMakeTranslation(dx, dy, 0)
        t = CATransform3DRotate(t, deg * .pi / 180, 0, 0, 1)
        return CATransform3DTranslate(t, -dx, -dy, 0)
    }

    /// 换了朝向的箭头从旧的朝向转半圈过来
    static func flipChevron(_ v: NSView) {
        guard !reduceMotion, v.bounds.width > 0, let l = layer(v) else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: rotated(180, in: l))
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = switchSlow
        a.timingFunction = easeOut
        l.add(a, forKey: "chevronFlip")
    }
}

/// 收起时留在原处淡出的静态图：不接点击、读屏不念。
/// 图直接放在图层的 contents 上（不用 NSImageView：它里面还有一层要排，刚放上去就碰上外面带动画的排版时会从 0 大小长出来，看着像没有）
final class AIGhostView: NSView {
    var image: NSImage? {
        didSet {
            layer?.contents = image.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        }
    }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
