// HUDRipple.swift — 触点波纹（Core Animation）
import Cocoa
import QuartzCore

fileprivate func hudAccentCGColor(for appearance: NSAppearance) -> CGColor {
    var color = NSColor.systemBlue.cgColor
    appearance.performAsCurrentDrawingAppearance {
        color = (NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor).cgColor
    }
    return color
}

final class HUDRippleOverlay {
    let panel = HUDPanel()
    private let host = NSView()
    private var token = 0
    private let side: CGFloat = 180

    init() {
        host.wantsLayer = true
        host.frame = NSRect(x: 0, y: 0, width: side, height: side)
        panel.contentView = host
    }

    func play(at p: CGPoint) {
        token += 1
        let t = token
        let frame = ScreenGeometry.toNS(CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side))
        panel.setFrame(frame, display: false)
        guard let root = host.layer else { return }
        let scale = (ScreenGeometry.screen(containing: p) ?? NSScreen.main)?.backingScaleFactor ?? 2
        let accent = hudAccentCGColor(for: panel.effectiveAppearance)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let now = CACurrentMediaTime()
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.sublayers?.forEach { $0.removeFromSuperlayer() }

        // 1) 按压光点：迅速鼓起再淡出 ——「按下去被接住」
        let dot = CAShapeLayer()
        dot.frame = bounds
        dot.contentsScale = scale
        dot.path = Self.circle(in: bounds, diameter: 30)
        dot.fillColor = accent.copy(alpha: 0.32)
        dot.opacity = 0
        let dotScale = CAKeyframeAnimation(keyPath: "transform.scale")
        dotScale.values = reduceMotion ? [1, 1] : [0.45, 1.12, 0.92]
        dotScale.keyTimes = reduceMotion ? [0, 1] : [0, 0.4, 1]
        let dotOpacity = CAKeyframeAnimation(keyPath: "opacity")
        dotOpacity.values = [0, 1, 0.85, 0]
        dotOpacity.keyTimes = [0, 0.18, 0.5, 1]
        let dotGroup = CAAnimationGroup()
        dotGroup.animations = [dotScale, dotOpacity]
        dotGroup.duration = 0.5
        dotGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
        dotGroup.fillMode = .both
        dotGroup.isRemovedOnCompletion = false
        dotGroup.beginTime = now
        dot.add(dotGroup, forKey: "press")
        root.addSublayer(dot)

        // 2) 两圈波纹：20pt → 90pt 扩散并淡出，第二圈稍晚、稍淡
        if !reduceMotion {
            for (delay, alpha, endDiameter) in [(0.0, Float(0.95), CGFloat(90)), (0.13, Float(0.6), CGFloat(84))] {
                let ring = CAShapeLayer()
                ring.frame = bounds
                ring.contentsScale = scale
                ring.fillColor = nil
                ring.strokeColor = accent
                ring.lineWidth = 1.2
                ring.path = Self.circle(in: bounds, diameter: endDiameter)
                ring.opacity = 0
                ring.shadowColor = accent
                ring.shadowOpacity = 0.7
                ring.shadowRadius = 4
                ring.shadowOffset = .zero

                let path = CABasicAnimation(keyPath: "path")
                path.fromValue = Self.circle(in: bounds, diameter: 20)
                path.toValue = Self.circle(in: bounds, diameter: endDiameter)
                let width = CABasicAnimation(keyPath: "lineWidth")
                width.fromValue = 4
                width.toValue = 1.2
                let opacity = CAKeyframeAnimation(keyPath: "opacity")
                opacity.values = [0, alpha, alpha * 0.55, 0]
                opacity.keyTimes = [0, 0.1, 0.55, 1]
                let group = CAAnimationGroup()
                group.animations = [path, width, opacity]
                group.duration = 0.52
                group.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.7, 0.3, 1)
                group.fillMode = .both
                group.isRemovedOnCompletion = false
                group.beginTime = now + delay
                ring.add(group, forKey: "ripple")
                root.addSublayer(ring)
            }
        }
        CATransaction.commit()

        panel.alphaValue = 1
        panel.orderFrontRegardless()
        SpaceGuard.ensureVisible(panel, "触点波纹")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.token == t else { return }
            self.stop()
        }
    }

    func stop() {
        token += 1
        panel.orderOut(nil)
        host.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }

    private static func circle(in bounds: CGRect, diameter d: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d), transform: nil)
    }
}
