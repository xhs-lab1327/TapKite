// AgentRailLegacyFlights.swift — 卡片栏旧排法里的飞：拍了板的卡飞进「用过的」/「处理过」里它那一行
//（旧排法：应用里已经是卡片夹，只有 AnswerDemo 还走；要删时 AgentRailLegacy*.swift 一起删）
import Cocoa
import QuartzCore

final class AgentRailLegacyFlights {
    typealias Flight = (id: String, image: NSImage, from: NSRect)
    private let window: AnswerWindow
    private let usedView: AIUsedSectionView
    private let processed: AgentProcessedBlock
    /// 排好位置之后飞：进「用过的」、进「处理过」、只绿一下的（减弱动态效果）
    var used: [Flight] = []
    var rows: [Flight] = []
    var flashes: [String] = []

    init(window: AnswerWindow, usedView: AIUsedSectionView, processed: AgentProcessedBlock) {
        self.window = window
        self.usedView = usedView
        self.processed = processed
    }

    /// 决策卡飞进「用过的」
    func run(in doc: NSView) {
        let flashes = self.flashes
        self.flashes = []
        if !flashes.isEmpty { usedView.layoutSubtreeIfNeeded(); flashes.forEach { usedView.flashRow($0) } }
        var flies: [(id: String, image: NSImage, from: NSRect, target: NSRect, used: Bool)] = []
        for f in used {
            usedView.layoutSubtreeIfNeeded()
            guard let row = usedView.rowRect(for: f.id) else { continue }
            flies.append((f.id, f.image, f.from, doc.convert(row, from: usedView), true))
        }
        used = []
        // 一摞里拍了板的那张飞进「处理过」里它那一行
        for f in rows {
            processed.layoutSubtreeIfNeeded()
            guard processed.superview === doc, let row = processed.rowRect(for: f.id) else { continue }
            flies.append((f.id, f.image, f.from, doc.convert(row, from: processed), false))
        }
        rows = []
        for f in flies {
            let target = f.target
            // 照稿里：整张按宽度等比缩小（k = 行宽 / 卡宽），框跟着缩到那一行的高度、超出的裁掉，边飞边变淡
            let box = AgentShellFlipped(frame: f.from)
            box.wantsLayer = true
            box.layer?.masksToBounds = true
            box.layer?.cornerRadius = 16
            let iv = NSImageView(frame: NSRect(origin: .zero, size: f.from.size))
            iv.image = f.image
            iv.imageScaling = .scaleAxesIndependently
            box.addSubview(iv)
            doc.addSubview(box)
            let k = target.width / max(1, f.from.width)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.morph
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)     // 照稿里飞进「用过的」：缩小着落进那一行，不回弹
                ctx.allowsImplicitAnimation = true
                box.animator().frame = target
                iv.animator().frame = NSRect(x: 0, y: 0, width: target.width, height: f.from.height * k)
                box.animator().alphaValue = 0.15
            }, completionHandler: { [weak self] in
                box.removeFromSuperview()
                if f.used { self?.usedView.flashRow(f.id) }
                self?.window.refreshShadow()
            })
            // 兜底：显示器休眠时动画不推进
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                box.removeFromSuperview()
                self?.window.refreshShadow()
            }
        }
    }
}
