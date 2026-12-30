// AgentShelfDragViews.swift — 拖的时候跟着出来的两样：右上角的虚线框、跟着手指走的胶囊（什么时候出由 AgentShelfDrag 管）
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

// MARK: - 虚线框（拖回右上角）

final class AgentShelfZone {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let frameLayer = CAShapeLayer()
    private let label = AgentShellText()
    private let labelBox = AgentShellFlipped()
    private(set) var isHot = false
    private(set) var isShown = false
    private(set) var text = ""

    init() {
        window.ignoresMouseEvents = true
        window.hasShadow = false
        root.wantsLayer = true
        window.contentView = root
        frameLayer.fillColor = NSColor(white: 1, alpha: 0.03).cgColor
        frameLayer.strokeColor = NSColor(white: 1, alpha: 0.3).cgColor
        frameLayer.lineWidth = 1.5
        frameLayer.lineDashPattern = [6, 4]
        root.layer?.addSublayer(frameLayer)
        labelBox.wantsLayer = true
        labelBox.layer?.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: 0.9).cgColor
        labelBox.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        labelBox.layer?.borderWidth = 1
        labelBox.addSubview(label)
        root.addSubview(labelBox)
    }

    /// 框在哪、窗口在哪（CG）
    private(set) var rectCG: CGRect = .zero
    private(set) var frameCG: CGRect = .zero

    func show(rect: CGRect, hot: Bool, text t: String, below w: NSWindow? = nil) {
        rectCG = rect
        let pad: CGFloat = 8
        frameCG = CGRect(x: rect.minX - pad, y: rect.minY - pad, width: rect.width + 2 * pad, height: rect.height + pad + 40)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        CATransaction.begin()
        CATransaction.setAnimationDuration(AIMotion.switchFast)
        let r = CGRect(x: pad, y: pad, width: rect.width, height: rect.height)
        frameLayer.frame = root.bounds
        frameLayer.path = CGPath(roundedRect: r, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        frameLayer.fillColor = (hot ? SS.rgb(0x3fb0ff, 0.12) : NSColor(white: 1, alpha: 0.03)).cgColor
        frameLayer.strokeColor = (hot ? SS.rgb(0x3fb0ff) : NSColor(white: 1, alpha: 0.3)).cgColor
        CATransaction.commit()
        isHot = hot
        text = t
        label.text = SS.text(t, SS.font(11.5, .medium), hot ? SS.rgb(0xcfe9ff) : SS.t1)
        labelBox.layer?.borderColor = (hot ? SS.rgb(0x3fb0ff, 0.6) : NSColor(white: 1, alpha: 0.12)).cgColor
        let s = label.naturalSize
        labelBox.isHidden = t.isEmpty
        labelBox.frame = NSRect(x: pad + rect.width - 14 - s.width - 20, y: pad + rect.height + 8, width: s.width + 20, height: s.height + 6)
        labelBox.layer?.cornerRadius = labelBox.frame.height / 2
        label.frame = NSRect(x: 10, y: 3, width: s.width, height: s.height)
        if !isShown {
            isShown = true
            window.alphaValue = 0
            if let w, w.isVisible { window.order(.below, relativeTo: w.windowNumber) } else { window.orderFrontRegardless() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.switchFast
                window.animator().alphaValue = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchFast + 0.1) { [weak self] in
                guard let self, self.isShown, self.window.alphaValue < 1 else { return }
                self.window.alphaValue = 1
            }
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        isHot = false
        let done = { [weak self] in
            guard let self, !self.isShown, self.window.isVisible else { return }
            self.window.orderOut(nil)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AIMotion.switchFast
            window.animator().alphaValue = 0
        }, completionHandler: done)
        // 兜底：显示器休眠时动画不推进、完成回调不来，虚线框会一直挂着
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchFast + 0.1, execute: done)
    }
}

// MARK: - 拖着的胶囊（跟着手指走，下面一行「松手 → 变成独立窗口 / 放回去」）

final class AgentShelfDragGhost {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let item = AgentShelfItem(kind: .capsule)
    private let hintBox = AgentShellFlipped()
    private let hint = AgentShellText()
    private(set) var hintText = ""

    init() {
        window.ignoresMouseEvents = true
        root.wantsLayer = true
        window.contentView = root
        root.addSubview(item)
        hintBox.wantsLayer = true
        hintBox.layer?.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: 0.9).cgColor
        hintBox.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        hintBox.layer?.borderWidth = 1
        hintBox.addSubview(hint)
        root.addSubview(hintBox)
    }

    var capsuleRectCG: CGRect { ScreenGeometry.toCG(window.convertToScreen(item.convert(item.bounds, to: nil))) }

    func show(conv c: AgentCardShell, status: AgentShelfStatus, amber: Bool, stale: Bool) {
        item.update(conv: c, status: status, amber: amber)
        let m = SM.margin
        let size = NSSize(width: SM.capsule + m.left + m.right, height: SM.height + m.top + 40)
        window.setContentSize(size)
        root.frame = NSRect(origin: .zero, size: size)
        item.frame = NSRect(x: m.left, y: m.top, width: SM.capsule, height: SM.height)
        if let l = AIMotion.layer(item), !SS.reduceMotion { l.setAffineTransform(CGAffineTransform(scaleX: 1.04, y: 1.04)) }
        window.alphaValue = 1
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "精简卡的胶囊")
    }

    /// 胶囊左上角挪到 p（CG）
    func move(to p: CGPoint, hint t: String) {
        let m = SM.margin
        let f = ScreenGeometry.toNS(CGRect(x: p.x - m.left, y: p.y - m.top, width: window.frame.width, height: window.frame.height))
        window.setFrameOrigin(f.origin)
        if t != hintText {
            hintText = t
            hint.text = SS.text(t, SS.font(11.5), SS.t1)
            let s = hint.naturalSize
            hintBox.frame = NSRect(x: m.left + (SM.capsule - s.width - 20) / 2, y: m.top + SM.height + 8, width: s.width + 20, height: s.height + 6)
            hintBox.layer?.cornerRadius = hintBox.frame.height / 2
            hint.frame = NSRect(x: 10, y: 3, width: s.width, height: s.height)
        }
    }

    func hide() { window.orderOut(nil) }
}
