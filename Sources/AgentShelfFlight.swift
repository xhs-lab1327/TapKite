// AgentShelfFlight.swift — 卡片和胶囊之间飞来飞去、原窗口亮一下边框（都画在只画不接点击的覆盖窗口里）
import Cocoa
import QuartzCore

fileprivate typealias SS = AgentShellStyle

/// 只画不接点击的覆盖窗口（飞行、亮边框）：四周留了余量，贴着菜单栏时顶边会超出去，
/// 系统默认会把整个窗口往下推，画出来的东西就整体偏低 —— 这里按给的位置放
fileprivate final class AgentOverlayWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - 原窗口亮一下边框（白色细框 + 一圈蓝光，1.2 秒）

enum AgentWindowPing {
    private static var live: [NSWindow] = []

    static func flash(_ f: CGRect) {
        let pad: CGFloat = 50
        let w = AgentOverlayWindow(contentRect: ScreenGeometry.toNS(f.insetBy(dx: -pad, dy: -pad)), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(origin: .zero, size: w.frame.size))
        v.wantsLayer = true
        w.contentView = v
        let ring = CAShapeLayer()
        let r = CGRect(x: pad - 1.5, y: pad - 1.5, width: f.width + 3, height: f.height + 3)
        ring.path = CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = NSColor(white: 1, alpha: 0.95).cgColor
        ring.lineWidth = 3
        ring.shadowColor = NSColor(srgbRed: 150 / 255, green: 180 / 255, blue: 1, alpha: 1).cgColor
        ring.shadowOpacity = 0.55
        ring.shadowRadius = 22
        ring.shadowOffset = .zero
        ring.opacity = 0
        v.layer?.addSublayer(ring)
        w.orderFrontRegardless()
        live.append(w)
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 0]
        a.keyTimes = [0, 0.25, 1]
        a.duration = SS.reduceMotion ? 0.6 : 1.2
        ring.add(a, forKey: "ping")
        DispatchQueue.main.asyncAfter(deadline: .now() + a.duration + 0.05) {
            w.orderOut(nil)
            live.removeAll { $0 === w }
        }
    }
}

// MARK: - 飞行（卡片 ↔ 胶囊：一张静态图沿弧线飞过去、大小跟着变，中途换成落点的样子）

enum AgentShelfFlight {
    private static var live: [NSWindow] = []

    private static func overlay(covering r: CGRect) -> (NSWindow, CALayer, CGRect) {
        let w = AgentOverlayWindow(contentRect: ScreenGeometry.toNS(r), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(origin: .zero, size: r.size))
        v.wantsLayer = true
        w.contentView = v
        w.orderFrontRegardless()
        live.append(w)
        return (w, v.layer!, r)
    }

    /// CG 矩形 → 覆盖窗口里的图层坐标（y 朝上）
    private static func local(_ r: CGRect, in box: CGRect) -> CGRect {
        CGRect(x: r.minX - box.minX, y: box.maxY - r.maxY, width: r.width, height: r.height)
    }

    private static func finish(_ w: NSWindow, _ done: @escaping () -> Void) -> () -> Void {
        var called = false
        return {
            guard !called else { return }
            called = true
            w.orderOut(nil)
            live.removeAll { $0 === w }
            done()
        }
    }

    /// from → to（CG）：image 是起点的样子，toImage 是落点的样子；arc = 沿弧线（往上拱）。
    /// 不把整张图拉伸成落点的形状（宽的问题胶囊塞进圆点会两头压扁）：外面一个圆角框跟着变大小、裁掉多出来的，
    /// 两张图各自保持比例、按框的高度缩放、靠左对齐 —— 问题胶囊往左收进它的图标，圆点往右长出文字，中途交叉淡换
    static func fly(from: CGRect, to: CGRect, image: NSImage?, toImage: NSImage?, duration: TimeInterval, arc: Bool, completion: @escaping () -> Void) {
        guard !SS.reduceMotion, from.width > 0, to.width > 0, from.height > 0, to.height > 0 else { completion(); return }
        let box = from.union(to).insetBy(dx: -60, dy: arc ? -120 : -40)
        let (w, root, _) = overlay(covering: box)
        let done = finish(w, completion)
        let a = local(from, in: box), b = local(to, in: box)
        let clip = CALayer()
        clip.masksToBounds = true
        clip.cornerCurve = .continuous
        let ra = min(AIGlassBlock.cornerRadius, a.height / 2), rb = min(AIGlassBlock.cornerRadius, b.height / 2)
        root.addSublayer(clip)
        let l1 = CALayer(), l2 = CALayer()
        // 每张图：高度跟着框走、宽度按自己的比例，靠左
        func rect(aspect k: CGFloat, height h: CGFloat) -> CGRect { CGRect(x: 0, y: 0, width: h * k, height: h) }
        // 比例按图自己的算，不按起点 / 落点的框：指针停在圆点上、它正往左展开成带字的胶囊时点下去，框是排好以后的宽度（248），
        // 拍到的图却是展开到一半的样子，按框的比例放就被横着拉长，圆头成了椭圆
        func aspect(_ img: NSImage?, _ r: CGRect) -> CGFloat {
            if let s = img?.size, s.width > 1, s.height > 1 { return s.width / s.height }
            return r.width / r.height
        }
        let k1 = aspect(image, a), k2 = aspect(toImage, b)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.bounds = CGRect(origin: .zero, size: b.size)
        clip.position = CGPoint(x: b.midX, y: b.midY)
        clip.cornerRadius = rb
        for (l, img, k) in [(l1, image, k1), (l2, toImage, k2)] {
            l.contents = img
            l.contentsGravity = .resize
            let r = rect(aspect: k, height: b.height)
            l.bounds = r
            l.position = CGPoint(x: r.midX, y: r.midY)
            clip.addSublayer(l)
        }
        l2.opacity = toImage == nil ? 0 : 1
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: a.midX, y: a.midY))
        if arc {
            let c = CGPoint(x: (a.midX + b.midX) / 2 + (b.midX - a.midX) * 0.1, y: max(a.midY, b.midY) + 90)
            path.addQuadCurve(to: CGPoint(x: b.midX, y: b.midY), control: c)
        } else {
            path.addLine(to: CGPoint(x: b.midX, y: b.midY))
        }
        let p = CAKeyframeAnimation(keyPath: "position")
        p.path = path
        p.duration = duration
        p.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)    // 位置：先快后慢地落下（大小用弹簧，轻微过冲）
        clip.add(p, forKey: "path")
        func spring(_ key: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let s = CABasicAnimation(keyPath: key)
            s.fromValue = from
            s.toValue = to
            s.duration = duration
            s.timingFunction = AIMotion.spring
            return s
        }
        clip.add(spring("bounds.size", NSValue(size: a.size), NSValue(size: b.size)), forKey: "size")
        clip.add(spring("cornerRadius", ra, rb), forKey: "radius")
        // 框里的两张图和框用同一条弹簧，高度一直对得上
        for (l, k) in [(l1, k1), (l2, k2)] {
            let r0 = rect(aspect: k, height: a.height), r1 = rect(aspect: k, height: b.height)
            l.add(spring("bounds.size", NSValue(size: r0.size), NSValue(size: r1.size)), forKey: "size")
            l.add(spring("position", NSValue(point: CGPoint(x: r0.midX, y: r0.midY)), NSValue(point: CGPoint(x: r1.midX, y: r1.midY))), forKey: "pos")
        }
        let f1 = CABasicAnimation(keyPath: "opacity")
        f1.fromValue = 1
        f1.toValue = 0
        f1.beginTime = CACurrentMediaTime() + duration * 0.3
        f1.duration = duration * 0.4
        f1.fillMode = .both
        f1.isRemovedOnCompletion = false
        l1.add(f1, forKey: "fade")
        if toImage != nil {
            let f2 = CABasicAnimation(keyPath: "opacity")
            f2.fromValue = 0
            f2.toValue = 1
            f2.beginTime = CACurrentMediaTime() + duration * 0.25
            f2.duration = duration * 0.4
            f2.fillMode = .both
            f2.isRemovedOnCompletion = false
            l2.add(f2, forKey: "fade")
        }
        CATransaction.commit()
        // 兜底：显示器休眠 / 锁屏时动画不推进、完成回调不来
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.25, execute: done)
    }

    /// 整张卡缩进右上角它的圆点（「下一个等你的」换的时候这张往回收）
    static func shrink(image: NSImage?, from: CGRect, into slot: CGRect, completion: @escaping () -> Void) {
        guard !SS.reduceMotion, let image, from.width > 0 else { completion(); return }
        let box = from.union(slot).insetBy(dx: -40, dy: -40)
        let (w, root, _) = overlay(covering: box)
        let done = finish(w, completion)
        let a = local(from, in: box), b = local(slot, in: box)
        let l = CALayer()
        l.contents = image
        l.contentsGravity = .resize
        // 以右上角为原点缩：落在圆点上
        l.anchorPoint = CGPoint(x: 1, y: 1)
        l.bounds = CGRect(origin: .zero, size: a.size)
        l.position = CGPoint(x: a.maxX, y: a.maxY)
        root.addSublayer(l)
        let k = max(0.08, b.width / a.width)
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let t = CABasicAnimation(keyPath: "transform")
        t.toValue = NSValue(caTransform3D: CATransform3DConcat(CATransform3DMakeScale(k, k, 1), CATransform3DMakeTranslation(b.maxX - a.maxX, b.maxY - a.maxY, 0)))
        let o = CABasicAnimation(keyPath: "opacity")
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [t, o]
        g.duration = AIMotion.morph        // 和下一张从圆点长出来同时、一样长
        g.timingFunction = AIMotion.easeInOut
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        l.add(g, forKey: "shrink")
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.morph + 0.25, execute: done)
    }
}
