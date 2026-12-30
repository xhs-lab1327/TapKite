// ComposerFlight.swift — 带上一样东西时，光从那里汇聚起来、飞进字条的动效
import Cocoa
import QuartzCore

/// 指一处 / 再长按一处 / 截屏：光从那里汇聚起来，飞进字条。
/// - 汇聚：指的是一点 → 一圈彩色的光丝从周围旋进来，外面一圈彩虹细环转着收拢；截的是一块 → 那一块的边框亮起来、收拢，
///   边上的光丝一起往中心流；中心的光晕亮起来，长出一颗光球。
/// - 飞：光球沿一道弧线飞到字条上，后面拖着一条流光带（中间亮、外面一层柔光、最后一缕细丝，颜色沿彩虹流过去，
///   尾巴慢慢追上来收进字条），带子里夹几粒闪一下的光点。
/// - 落：落点轻轻亮一圈，标签在那里长出来。
/// 画在一块不接鼠标的透明面板上（只盖住起点到终点那一块），纯 Core Animation，飞完自己收掉。
/// 所有动画的起止都按 base（图层自己的时间）排，离屏逐帧取图时可以把时间停在任意一刻（Composer.debugFlightFrames）
enum ComposerFlight {
    enum Source {
        case point(CGPoint)
        case rect(CGRect)

        var bounds: CGRect {
            switch self {
            case .point(let p): return CGRect(origin: p, size: .zero)
            case .rect(let r): return r
            }
        }
    }

    /// landed：光球落到字条上的那一刻（这时出标签）
    static func play(from source: Source, to: CGPoint, landed: @escaping () -> Void) {
        let box = source.bounds.insetBy(dx: -84, dy: -84).union(CGRect(origin: to, size: .zero).insetBy(dx: -64, dy: -64))
        let panel = NSPanel(contentRect: ScreenGeometry.toNS(box), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let host = NSView(frame: NSRect(origin: .zero, size: box.size))
        host.wantsLayer = true
        panel.contentView = host
        guard let root = host.layer else { landed(); return }
        // 面板里的坐标：左下角原点（CG 的 y 向下，这里翻过来）
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - box.minX, y: box.maxY - p.y) }
        let from: Source
        switch source {
        case .point(let p): from = .point(local(p))
        case .rect(let r): from = .rect(CGRect(x: r.minX - box.minX, y: box.maxY - r.maxY, width: r.width, height: r.height))
        }
        panel.orderFrontRegardless()
        // 动画的起点时刻等这一轮事件处理完了再定：调用方接下来还要亮光环、把字条叫回来，这些要是慢了，
        // 现在就定的话开头那段（光汇聚）会被跳过去，看着像卡了一下
        let target = local(to)
        DispatchQueue.main.async {
            let times = build(in: root, from: from, to: target, base: root.convertTime(CACurrentMediaTime(), from: nil))
            DispatchQueue.main.asyncAfter(deadline: .now() + times.land) { landed() }
            DispatchQueue.main.asyncAfter(deadline: .now() + times.end + 0.05) { panel.orderOut(nil) }
        }
    }

    /// 彩虹上的一个颜色（p 每 +1 绕一圈）：和光环同一套颜色，略提亮
    private static func color(_ p: Double, alpha: CGFloat = 1) -> CGColor {
        let pal = GlowAnimator.palette
        let x = (p - floor(p)) * Double(pal.count)
        let i = Int(x) % pal.count, f = Float(x - floor(x)), s = f * f * (3 - 2 * f)
        let c = (pal[i] + (pal[(i + 1) % pal.count] - pal[i]) * s) * 0.88 + 0.12
        return NSColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: alpha).cgColor
    }

    private static var spectrum: [CGColor] { (0...8).map { color(Double($0) / 8) } }

    /// 一粒发光的东西
    private static func mote(size: CGSize, color c: CGColor, glow: CGFloat) -> CALayer {
        let l = CALayer()
        l.bounds = CGRect(origin: .zero, size: size)
        l.cornerRadius = min(size.width, size.height) / 2
        l.backgroundColor = c
        l.opacity = 0
        if glow > 0 {
            l.shadowColor = c
            l.shadowRadius = glow
            l.shadowOpacity = 1
            l.shadowOffset = .zero
        }
        return l
    }

    /// 一段带淡入淡出的沿路移动：streak 时顺着走向转（光丝）。begin / duration 是相对 base 的秒数
    private static func travel(_ layer: CALayer, along path: CGPath, base: CFTimeInterval, begin: Double, duration: Double,
                               timing: CAMediaTimingFunction, peak: Float, streak: Bool, keyTimes: [NSNumber]) {
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.calculationMode = .paced
        if streak { move.rotationMode = .rotateAuto }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, peak, peak, 0]
        fade.keyTimes = keyTimes
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.beginTime = base + begin
        group.duration = duration
        group.timingFunction = timing
        layer.add(group, forKey: "travel")
    }

    /// 在图层上排好整段动画（图层坐标：左下角原点）。返回光球落下、全部结束的时刻（相对 base 的秒数）
    @discardableResult
    static func build(in root: CALayer, from source: Source, to b: CGPoint, base: CFTimeInterval) -> (land: Double, end: Double) {
        let center = CGPoint(x: source.bounds.midX, y: source.bounds.midY)
        let gather = 0.42
        let dist = hypot(b.x - center.x, b.y - center.y)
        let fly = min(0.72, max(0.44, Double(dist) / 1500 + 0.38))
        let takeoff = gather - 0.04
        let land = takeoff + fly
        let easeIn = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.5)
        let glide = CAMediaTimingFunction(controlPoints: 0.55, 0, 0.18, 1)

        switch source {
        case .point: gatherAround(center, in: root, base: base, duration: gather, timing: easeIn)
        case .rect(let r): gatherFrame(r, in: root, base: base, duration: gather, timing: easeIn)
        }

        // 中心的光晕：汇聚时慢慢亮起来，起飞时散掉
        let bloom = CAGradientLayer()
        bloom.type = .radial
        bloom.colors = [NSColor.white.withAlphaComponent(0.85).cgColor, color(0.15, alpha: 0.35), color(0.15, alpha: 0)]
        bloom.locations = [0, 0.35, 1]
        bloom.startPoint = CGPoint(x: 0.5, y: 0.5)
        bloom.endPoint = CGPoint(x: 1, y: 1)
        bloom.bounds = CGRect(x: 0, y: 0, width: 76, height: 76)
        bloom.position = center
        bloom.opacity = 0
        root.addSublayer(bloom)
        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [0.2, 1, 0.5]
        swell.keyTimes = [0, 0.75, 1]
        let glowUp = CAKeyframeAnimation(keyPath: "opacity")
        glowUp.values = [0, 0.75, 0]
        glowUp.keyTimes = [0, 0.75, 1]
        let blooming = CAAnimationGroup()
        blooming.animations = [swell, glowUp]
        blooming.beginTime = base + 0.08
        blooming.duration = gather + 0.08
        bloom.add(blooming, forKey: "bloom")

        // ---------- 飞
        let lift = min(110, max(22, dist * 0.24))
        // 弧线拆成一小段一小段的直线：光球按路程匀着走（一整段曲线的话它是按曲线参数走的），和流光带的头才对得上
        let control = CGPoint(x: (center.x + b.x) / 2, y: max(center.y, b.y) + lift)
        let arc = CGMutablePath()
        arc.move(to: center)
        for k in 1...48 {
            let u = CGFloat(k) / 48, v = 1 - u
            arc.addLine(to: CGPoint(x: v * v * center.x + 2 * v * u * control.x + u * u * b.x,
                                    y: v * v * center.y + 2 * v * u * control.y + u * u * b.y))
        }

        // 流光带：沿着飞的那道弧线画，头跟着光球走、尾巴晚一点出发再慢慢追上来；颜色是铺在整块上的彩虹，被这条带子露出来。
        // 三层叠着：外面一层宽的柔光、中间一条亮的、最后拖一缕长长的细丝
        let rainbow = CAGradientLayer()
        rainbow.colors = (0...8).map { color(Double($0) / 8 * 0.9 + 0.05) }
        rainbow.startPoint = CGPoint(x: 0, y: 0)
        rainbow.endPoint = CGPoint(x: 1, y: 1)
        rainbow.frame = root.bounds
        let ribbons = CALayer()
        ribbons.frame = root.bounds
        rainbow.mask = ribbons
        root.addSublayer(rainbow)
        let strips: [(width: CGFloat, lag: Double, alpha: Float)] = [(11, 0.06, 0.34), (4.2, 0.1, 1), (1.6, 0.2, 0.75)]
        for strip in strips {
            let line = CAShapeLayer()
            line.frame = ribbons.bounds
            line.path = arc
            line.fillColor = nil
            line.strokeColor = NSColor.white.cgColor
            line.lineWidth = strip.width
            line.lineCap = .round
            line.opacity = strip.alpha
            line.strokeStart = 0
            line.strokeEnd = 0
            ribbons.addSublayer(line)
            for (key, lag) in [("strokeEnd", 0.0), ("strokeStart", strip.lag)] {
                let run = CABasicAnimation(keyPath: key)
                run.fromValue = 0
                run.toValue = 1
                run.beginTime = base + takeoff + lag
                run.duration = fly
                run.timingFunction = glide
                run.fillMode = .forwards
                run.isRemovedOnCompletion = false
                line.add(run, forKey: key)
            }
        }
        // 带子里夹几粒闪一下的光点
        for i in 1...7 {
            let f = Double(i) / 7
            let side = CGFloat(3.4 - 1.4 * f)
            let spark = mote(size: CGSize(width: side, height: side), color: NSColor.white.cgColor, glow: 3)
            root.addSublayer(spark)
            travel(spark, along: arc, base: base, begin: takeoff + 0.025 + f * 0.15, duration: fly, timing: glide, peak: Float(0.95 - 0.5 * f),
                   streak: false, keyTimes: [0, 0.1, 0.7, 1])
        }

        // 光球：彩虹的光晕，中间一点白
        let orb = CALayer()
        orb.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        orb.position = center
        orb.opacity = 0
        let halo = CAGradientLayer()
        halo.type = .conic
        halo.colors = spectrum
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 0.5, y: 0)
        halo.frame = orb.bounds
        halo.cornerRadius = 9
        halo.shadowColor = color(0.1)
        halo.shadowRadius = 12
        halo.shadowOpacity = 1
        halo.shadowOffset = .zero
        orb.addSublayer(halo)
        let core = CALayer()
        core.frame = orb.bounds.insetBy(dx: 4.5, dy: 4.5)
        core.cornerRadius = 4.5
        core.backgroundColor = NSColor.white.cgColor
        core.shadowColor = NSColor.white.cgColor
        core.shadowRadius = 6
        core.shadowOpacity = 1
        core.shadowOffset = .zero
        orb.addSublayer(core)
        root.addSublayer(orb)

        let born = gather - 0.2
        let life = land + 0.14 - born
        func at(_ t: Double) -> NSNumber { NSNumber(value: min(1, max(0, (t - born) / life))) }
        let shown = CAKeyframeAnimation(keyPath: "opacity")
        shown.values = [0, 1, 1, 0]
        shown.keyTimes = [0, at(gather - 0.06), at(land + 0.03), 1]
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [0.1, 1.45, 1.0, 0.82, 1.5, 0.2]
        pulse.keyTimes = [0, at(gather - 0.03), at(takeoff + 0.08), at(land - 0.02), at(land + 0.05), 1]
        let being = CAAnimationGroup()
        being.animations = [shown, pulse]
        being.beginTime = base + born
        being.duration = life
        orb.add(being, forKey: "being")
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = CGFloat.pi * 3
        turn.beginTime = base + born
        turn.duration = life
        halo.add(turn, forKey: "turn")
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = arc
        move.calculationMode = .paced
        move.beginTime = base + takeoff
        move.duration = fly
        move.timingFunction = glide
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        orb.add(move, forKey: "fly")

        // ---------- 落：落点亮一圈
        let splash = CAShapeLayer()
        splash.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        splash.position = b
        splash.path = CGPath(ellipseIn: splash.bounds, transform: nil)
        splash.fillColor = nil
        splash.strokeColor = color(0.3)
        splash.lineWidth = 1.6
        splash.opacity = 0
        splash.shadowColor = NSColor.white.cgColor
        splash.shadowRadius = 5
        splash.shadowOpacity = 0.9
        splash.shadowOffset = .zero
        root.addSublayer(splash)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.toValue = 4
        let dim = CAKeyframeAnimation(keyPath: "opacity")
        dim.values = [0, 0.9, 0]
        dim.keyTimes = [0, 0.2, 1]
        let ripple = CAAnimationGroup()
        ripple.animations = [grow, dim]
        ripple.beginTime = base + land - 0.02
        ripple.duration = 0.3
        ripple.timingFunction = CAMediaTimingFunction(name: .easeOut)
        splash.add(ripple, forKey: "splash")

        return (land, land + 0.3)
    }

    /// 指的是一点：一圈光丝从周围旋进来（每根转大半圈、越走越快），外面一圈彩虹细环转着收拢
    private static func gatherAround(_ center: CGPoint, in root: CALayer, base: CFTimeInterval, duration: Double, timing: CAMediaTimingFunction) {
        let count = 22
        let radius: CGFloat = 62
        for i in 0..<count {
            let start = CGFloat(i) / CGFloat(count) * 2 * .pi + CGFloat(i % 3) * 0.13
            let reach = radius * (i % 3 == 0 ? 1 : i % 3 == 1 ? 0.8 : 0.62)
            let path = CGMutablePath()
            for k in 0...16 {
                let f = CGFloat(k) / 16
                let r = reach * pow(1 - f, 1.3)
                let a = start + f * 1.6 * .pi
                let p = CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
                if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            let streak = mote(size: CGSize(width: i % 3 == 0 ? 18 : 12, height: i % 3 == 0 ? 3 : 2.4), color: color(Double(i) / Double(count)), glow: 5)
            root.addSublayer(streak)
            travel(streak, along: path, base: base, begin: Double(i % 5) * 0.022, duration: duration - 0.1, timing: timing, peak: 1,
                   streak: true, keyTimes: [0, 0.18, 0.88, 1])
        }
        let ring = CAGradientLayer()
        ring.type = .conic
        ring.colors = spectrum
        ring.startPoint = CGPoint(x: 0.5, y: 0.5)
        ring.endPoint = CGPoint(x: 0.5, y: 0)
        ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        ring.position = center
        ring.opacity = 0
        let band = CAShapeLayer()
        band.frame = ring.bounds
        band.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        band.fillColor = nil
        band.strokeColor = NSColor.white.cgColor
        band.lineWidth = 1.8
        ring.mask = band
        root.addSublayer(ring)
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.08
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 1.5
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.9, 0.8, 0]
        fade.keyTimes = [0, 0.22, 0.82, 1]
        let group = CAAnimationGroup()
        group.animations = [shrink, spin, fade]
        group.beginTime = base
        group.duration = duration
        group.timingFunction = timing
        ring.add(group, forKey: "gather")
    }

    /// 截的是一块：那一块的边框亮起来、收拢到中心；边上的光丝沿着弯路一起流过去
    private static func gatherFrame(_ r: CGRect, in root: CALayer, base: CFTimeInterval, duration: Double, timing: CAMediaTimingFunction) {
        let center = CGPoint(x: r.midX, y: r.midY)
        let frame = CAGradientLayer()
        frame.type = .conic
        frame.colors = spectrum
        frame.startPoint = CGPoint(x: 0.5, y: 0.5)
        frame.endPoint = CGPoint(x: 0.5, y: 0)
        frame.frame = r.insetBy(dx: -2, dy: -2)
        frame.opacity = 0
        let outline = CAShapeLayer()
        outline.frame = frame.bounds
        outline.path = CGPath(roundedRect: frame.bounds.insetBy(dx: 2, dy: 2), cornerWidth: 5, cornerHeight: 5, transform: nil)
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 2.5
        frame.mask = outline
        root.addSublayer(frame)
        let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
        shrink.values = [1, 1, 0.04]
        shrink.keyTimes = [0, 0.3, 1]
        shrink.timingFunctions = [CAMediaTimingFunction(name: .linear), timing]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0.9, 0]
        fade.keyTimes = [0, 0.18, 0.82, 1]
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.beginTime = base
        group.duration = duration + 0.06
        frame.add(group, forKey: "gather")

        let count = 24
        let perimeter = 2 * (r.width + r.height)
        let sides: [(len: CGFloat, dx: CGFloat, dy: CGFloat)] = [(r.width, 1, 0), (r.height, 0, 1), (r.width, -1, 0), (r.height, 0, -1)]
        for i in 0..<count {
            // 沿边框均匀取点
            var d = perimeter * CGFloat(i) / CGFloat(count)
            var p = CGPoint(x: r.minX, y: r.minY)
            for side in sides {
                if d <= side.len {
                    p.x += side.dx * d
                    p.y += side.dy * d
                    break
                }
                p.x += side.dx * side.len
                p.y += side.dy * side.len
                d -= side.len
            }
            // 弯着进去：控制点 = 中点绕中心转一个角
            let mid = CGPoint(x: (p.x + center.x) / 2 - center.x, y: (p.y + center.y) / 2 - center.y)
            let turn: CGFloat = 0.9
            let control = CGPoint(x: center.x + mid.x * cos(turn) - mid.y * sin(turn), y: center.y + mid.x * sin(turn) + mid.y * cos(turn))
            let path = CGMutablePath()
            path.move(to: p)
            path.addQuadCurve(to: center, control: control)
            let streak = mote(size: CGSize(width: i % 2 == 0 ? 16 : 11, height: 2.6), color: color(Double(i) / Double(count)), glow: 5)
            root.addSublayer(streak)
            travel(streak, along: path, base: base, begin: 0.1 + Double(i % 5) * 0.018, duration: duration - 0.14, timing: timing, peak: 1,
                   streak: true, keyTimes: [0, 0.2, 0.86, 1])
        }
    }
}
