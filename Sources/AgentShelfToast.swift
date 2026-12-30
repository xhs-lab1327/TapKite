// AgentShelfToast.swift — 一条提示（胶囊架下面，2.2 秒）
import Cocoa

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

final class AgentShelfToast {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let block = AIGlassBlock()
    private let label = AgentShellText()
    private var gen = 0
    private(set) var text = ""

    init() {
        window.ignoresMouseEvents = true
        root.wantsLayer = true
        window.contentView = root
        block.radius = 18
        block.insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        block.feather = CGSize(width: 20, height: 12)
        block.contentView.addSubview(label)
        root.addSubview(block)
    }

    func show(_ t: String, right: CGFloat, top: CGFloat, duration: TimeInterval = 2.2) {
        text = t
        gen += 1
        let g = gen
        label.text = SS.text(t, SS.font(12.5), SS.t1)
        let s = label.naturalSize
        let w = s.width + 28, h: CGFloat = 36
        let m = SM.margin
        let frameCG = CGRect(x: right - w - m.left, y: top - m.top, width: w + m.left + m.right, height: h + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        window.setFrame(ns, display: false)
        root.frame = NSRect(origin: .zero, size: ns.size)
        block.frame = NSRect(x: m.left, y: m.top, width: w, height: h)
        label.frame = NSRect(x: 14, y: floor((h - s.height) / 2), width: s.width, height: s.height)
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.switchNormal
            window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.gen == g else { return }
            let done = { [weak self] in
                guard let self, self.gen == g, self.window.isVisible else { return }
                self.window.orderOut(nil)
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.switchSlow
                self.window.animator().alphaValue = 0
            }, completionHandler: done)
            // 兜底：显示器休眠时动画不推进、完成回调不来
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchSlow + 0.1, execute: done)
        }
    }
}
