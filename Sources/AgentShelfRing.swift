// AgentShelfRing.swift — 状态环（胶囊 / 圆点 / 面板里的图标）：彩虹在转 = 在跑；琥珀一呼一吸 = 等你；虚线 = 很久没碰
import Cocoa
import QuartzCore

fileprivate typealias SS = AgentShellStyle

final class AgentStatusRing: AgentShellFlipped {
    enum Ring: Equatable { case none, run, amber }
    var ring: Ring = .none { didSet { if ring != oldValue { update() } } }
    var dashed = false { didSet { if dashed != oldValue { update() } } }
    /// 圆角（nil = 高度的一半）
    var radius: CGFloat?
    private let host = CALayer()
    private let mask = CAShapeLayer()
    private let colors = CAGradientLayer()
    private let amber = CAShapeLayer()
    private let dash = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        host.mask = mask
        mask.fillColor = nil
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = 1.5
        colors.type = .conic
        colors.startPoint = CGPoint(x: 0.5, y: 0.5)
        colors.endPoint = CGPoint(x: 0.5, y: 0)
        colors.colors = (SS.rainbow + [SS.rainbow[0]]).map(\.cgColor)
        host.addSublayer(colors)
        amber.fillColor = nil
        amber.strokeColor = SS.amber.cgColor
        // 只画描边，不带外面那圈光晕：光晕画在块外面，后面是浅色窗口时不发光、是一圈发灰的脏边；
        // 几个一起等你时各闪各的，那圈灰还像在它们之间挪来挪去
        amber.lineWidth = 2
        dash.fillColor = nil
        dash.strokeColor = NSColor(white: 1, alpha: 0.42).cgColor
        dash.lineWidth = 1
        dash.lineDashPattern = [3, 3]
        for l in [host, amber, dash] { l.opacity = 0; layer?.addSublayer(l) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 琥珀在一呼一吸（减弱动态效果时常亮，测试用）
    var amberBreathing: Bool { amber.animation(forKey: "breathe") != nil }
    var rainbowSpinning: Bool { colors.animation(forKey: "spin") != nil }
    var amberShown: Bool { amber.opacity > 0.5 }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds.insetBy(dx: 0.75, dy: 0.75)
        let r = max(0, min(radius ?? b.height / 2, b.width / 2, b.height / 2))
        let path = CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil)
        for l in [host, mask, amber, dash] as [CALayer] { l.frame = bounds }
        mask.path = path
        amber.path = path
        dash.path = path
        let big = max(bounds.width, bounds.height) * 1.5
        colors.bounds = CGRect(x: 0, y: 0, width: big, height: big)
        colors.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    /// 换了「减弱动态效果」也走这里
    func update() {
        let rm = SS.reduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(rm ? 0 : AIMotion.switchNormal)
        host.opacity = ring == .run ? 1 : 0
        amber.opacity = ring == .amber ? 1 : 0
        dash.opacity = dashed ? 1 : 0
        dash.strokeColor = (ring == .amber ? SS.amber.withAlphaComponent(0.8) : NSColor(white: 1, alpha: 0.42)).cgColor
        CATransaction.commit()
        // 流光 3.2 秒一圈；减弱动态效果时停住（静止的彩虹描边）
        if ring == .run && !rm {
            if colors.animation(forKey: "spin") == nil {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0
                a.toValue = -Double.pi * 2
                a.duration = AIMotion.shimmerPeriod
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                colors.add(a, forKey: "spin")
            }
        } else {
            colors.removeAnimation(forKey: "spin")
        }
        // 琥珀 1.5 秒一呼一吸；减弱动态效果时常亮
        if ring == .amber && !rm {
            if amber.animation(forKey: "breathe") == nil {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.3
                a.toValue = 1
                a.duration = AIMotion.amberBreath / 2     // 来回各一半：一呼一吸 1.5 秒
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.isRemovedOnCompletion = false
                // 几个琥珀的一起呼吸：都对到同一个节拍上（不然先后亮起来的各闪各的，一个亮一个暗）
                let now = amber.convertTime(CACurrentMediaTime(), from: nil)
                a.beginTime = now - now.truncatingRemainder(dividingBy: AIMotion.amberBreath)
                amber.add(a, forKey: "breathe")
            }
        } else {
            amber.removeAnimation(forKey: "breathe")
        }
    }
}
