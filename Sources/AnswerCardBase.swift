// AnswerCardBase.swift — 卡片基类：窗口、位置、钉住 / 拖动、动画、键盘
import Cocoa
import QuartzCore

class AnswerCardBase: NSObject, NSGestureRecognizerDelegate, AnswerPanelCard, AnswerWindowOwner {
    enum Placement {
        case below(CGPoint)     // 卡片顶边在触点下方 24pt，向下生长
        case above(CGPoint)     // 卡片底边在触点上方 24pt，向上生长
        case free(CGPoint)      // 被拖动过：左上角固定（CG）
    }

    let window = AnswerWindow()
    let chrome = AnswerCardView()
    var onClosed: ((AnswerPanelCard) -> Void)?
    var onStateChanged: ((AnswerPanelCard) -> Void)?

    private(set) var isPinned = false
    private(set) var isClosing = false
    var shownAt: CFTimeInterval = 0
    var placement: Placement = .below(.zero)
    private var drag: (startScreen: NSPoint, startOrigin: NSPoint)?

    /// 活跃（运行中 / 待确认）的卡片点别处不收起
    var isActive: Bool { false }
    var maxHeightRatio: CGFloat { AnswerMetrics.maxHeightRatio }
    var isDismissable: Bool { !isPinned && !isActive && !isClosing }
    var frameCG: CGRect { ScreenGeometry.toCG(window.frame) }
    /// 卡片顶部（拖动卡片的那条）的屏幕位置，CG 坐标
    var headerFrameCG: CGRect {
        let h = chrome.header
        return ScreenGeometry.toCG(window.convertToScreen(h.convert(h.bounds, to: nil)))
    }

    override init() {
        super.init()
        window.owner = self
        window.contentView = chrome
        let h = chrome.header
        h.copyButton.onTap = { [weak self] in self?.copyAll() }
        h.pinButton.onTap = { [weak self] in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }
        h.closeButton.onTap = { [weak self] in self?.close(animated: true) }
        let pan = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [.direct]   // 注意：含 .indirect 会抛 NSInternalInconsistencyException
        pan.delegate = self
        h.addGestureRecognizer(pan)
        // 三指滑动有手指落在卡片上时，并入全屏层那组触摸一起识别（见 TouchHub）。挂在根视图上：
        // 随航的触摸交给手指下视图的整条父视图链上的识别器，落在正文、滚动区上的手指根视图也收得到
        chrome.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    // MARK: AnswerPanelCard

    func hits(_ p: CGPoint) -> Bool { frameCG.contains(p) }
    func onDragHandle(_ p: CGPoint) -> Bool { headerFrameCG.contains(p) }
    var wantsOutsideClicks: Bool { isDismissable }
    func outsideClicked(respectingGrace: Bool) {
        guard isDismissable, !(respectingGrace && CACurrentMediaTime() - shownAt < 0.3) else { return }
        close(animated: true)
    }
    func makeWay() { if isDismissable { close(animated: true) } }

    private weak var heldButton: AnswerIconButton?

    func touchHoldBegan(at p: CGPoint) -> Bool {
        guard let t = holdButton(at: p) else { return false }
        t.button.touchHoldBegan(anchor: t.anchor)
        heldButton = t.button
        return true
    }
    func touchHoldMoved(to p: CGPoint) { heldButton?.touchHoldMoved(toScreen: p) }
    func touchHoldEnded(at p: CGPoint) { heldButton?.touchHoldEnded(atScreen: p); heldButton = nil }

    // MARK: 子类覆写点

    func copyAll() {}
    func willClose() {}
    /// 拖动结束、位置模式变化后重新布局（会夹回屏幕可见区）
    func placementDidChange() {}
    func handleEscape() { close(animated: true) }

    func notifyStateChanged() { onStateChanged?(self) }

    /// Cmd+C：第一响应者是有选中文字的文本视图 → 复制选中内容；否则复制整段答案
    func handleCopyShortcut() {
        if let tv = window.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
            tv.copy(nil)
        } else {
            copyAll()
        }
    }

    func setPinned(_ on: Bool) {
        guard on != isPinned else { return }
        isPinned = on
        chrome.pinned = on
        let b = chrome.header.pinButton
        b.isOn = on
        b.toolTip = on ? "取消钉住" : "钉住"
        b.setAccessibilityLabel(on ? "取消钉住" : "钉住")
        notifyStateChanged()
    }

    private var finalized = false

    func close(animated: Bool) {
        guard !isClosing else { return }
        isClosing = true
        willClose()
        chrome.shimmer.setRunning(false)
        let finalize = { [weak self] in
            guard let self, !self.finalized else { return }
            self.finalized = true
            self.window.orderOut(nil)
            self.chrome.layer?.removeAllAnimations()
            self.onClosed?(self)
        }
        guard animated else { finalize(); return }
        // 兜底：显示器休眠 / 锁屏时窗口动画不推进、完成回调不触发，到时间直接收尾
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finalize() }
        if let layer = chrome.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "transform")
            a.toValue = NSValue(caTransform3D: Self.centeredScale(0.97, in: layer))
            a.duration = 0.16
            a.timingFunction = CAMediaTimingFunction(name: .easeIn)
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            layer.add(a, forKey: "shrink")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { finalize() })
    }

    // MARK: 位置

    static func visibleFrame(containing p: CGPoint) -> CGRect {
        let screen = ScreenGeometry.screen(containing: p) ?? NSScreen.main ?? NSScreen.screens.first
        return screen.map { ScreenGeometry.visibleFrameCG($0) } ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    var currentVisibleFrame: CGRect {
        switch placement {
        case .below(let p), .above(let p):
            return Self.visibleFrame(containing: p)
        case .free:
            let s = ScreenGeometry.screen(for: frameCG) ?? NSScreen.main
            return s.map { ScreenGeometry.visibleFrameCG($0) } ?? frameCG
        }
    }

    /// 优先放在触点下方；下方放不下（且上方更宽裕）才放上方
    func placeNear(_ p: CGPoint, comfortableHeight: CGFloat) {
        let m = AnswerMetrics.self
        let vis = Self.visibleFrame(containing: p)
        let roomBelow = vis.maxY - m.screenMargin - (p.y + m.gapToPoint)
        let roomAbove = (p.y - m.gapToPoint) - (vis.minY + m.screenMargin)
        let want = min(comfortableHeight, vis.height * maxHeightRatio)
        placement = (roomBelow >= want || roomBelow >= roomAbove) ? .below(p) : .above(p)
    }

    func maxHeight(in vis: CGRect) -> CGFloat {
        max(AnswerMetrics.headerHeight + 80, floor(vis.height * maxHeightRatio))
    }

    /// 按位置模式摆放窗口并夹在屏幕可见区内
    func applyFrame(width: CGFloat, height: CGFloat) {
        let m = AnswerMetrics.self
        let vis = currentVisibleFrame
        var x: CGFloat, y: CGFloat
        switch placement {
        case .below(let p): x = p.x - width / 2; y = p.y + m.gapToPoint
        case .above(let p): x = p.x - width / 2; y = p.y - m.gapToPoint - height
        case .free(let topLeft): x = topLeft.x; y = topLeft.y
        }
        x = min(max(x, vis.minX + m.screenMargin), vis.maxX - m.screenMargin - width)
        y = min(max(y, vis.minY + m.screenMargin), vis.maxY - m.screenMargin - height)
        let frame = ScreenGeometry.toNS(CGRect(x: x, y: y, width: width, height: height))
        if frame != window.frame {
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }
        chrome.layoutSubtreeIfNeeded()
    }

    // MARK: 动画

    func animateIn() {
        chrome.layer?.removeAllAnimations()
        window.alphaValue = 0
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "回答卡片")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
        // 兜底：动画若没推进（显示器休眠 / 锁屏），到时间直接显示，绝不留下一张看不见的卡片
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isClosing, self.window.alphaValue < 1 else { return }
            self.window.alphaValue = 1
        }
        shownAt = CACurrentMediaTime()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = chrome.layer else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: Self.centeredScale(0.94, in: layer))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 340
        spring.damping = 26
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    /// 以图层中心为原点的缩放（AppKit 管理的图层 anchorPoint 不一定在中心）
    static func centeredScale(_ s: CGFloat, in layer: CALayer) -> CATransform3D {
        let b = layer.bounds
        let dx = b.width * (0.5 - layer.anchorPoint.x)
        let dy = b.height * (0.5 - layer.anchorPoint.y)
        var t = CATransform3DMakeTranslation(-dx, -dy, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
    }

    // MARK: 拖动（标题栏，鼠标与触摸都支持；拖动即自动钉住）

    func gestureRecognizerShouldBegin(_ g: NSGestureRecognizer) -> Bool {
        !chrome.header.isOnButton(g.location(in: chrome.header))
    }

    // MARK: 全屏层转来的触摸拖动（卡片在全屏层下面，触摸到不了上面的 pan 识别器；模拟鼠标拖动实测不稳）

    /// 点（CG）在卡片顶部、不在顶部按钮上：可以拖
    func canTouchDrag(at p: CGPoint) -> Bool {
        guard headerFrameCG.contains(p) else { return false }
        let h = chrome.header
        return !h.isOnButton(h.convert(window.convertPoint(fromScreen: ScreenGeometry.toNS(p)), from: nil))
    }

    func touchDragBegan(at p: CGPoint) {
        if !isPinned { setPinned(true) }
        drag = (ScreenGeometry.toNS(p), window.frame.origin)
    }

    func touchDragMoved(to p: CGPoint) {
        guard let d = drag else { return }
        let sp = ScreenGeometry.toNS(p)
        window.setFrameOrigin(NSPoint(x: d.startOrigin.x + sp.x - d.startScreen.x, y: d.startOrigin.y + sp.y - d.startScreen.y))
    }

    func touchDragEnded() {
        guard drag != nil else { return }
        drag = nil
        placement = .free(frameCG.origin)
        placementDidChange()
    }

    /// 点（CG）下面能「按住」的按钮（如语音追问；长按追问输入框也算按住麦克风），以及判断滑开用的范围（nil = 按钮自己）
    func holdButton(at p: CGPoint) -> (button: AnswerIconButton, anchor: NSView?)? {
        guard frameCG.contains(p), let root = window.contentView,
              let hit = root.hitTest(window.convertPoint(fromScreen: ScreenGeometry.toNS(p))) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if let b = cur as? AnswerIconButton, b.supportsTouchHold { return (b, nil) }
            if let proxy = cur as? TouchHoldProxy, let t = proxy.touchHoldTarget(for: hit) { return (t.button, t.anchor) }
            v = cur.superview
        }
        return nil
    }

    @objc private func handlePan(_ g: NSPanGestureRecognizer) {
        // 用屏幕坐标计算位移：窗口在移动，窗口坐标系里的位移会抖
        let screenPoint = window.convertPoint(toScreen: g.location(in: nil))
        switch g.state {
        case .began:
            if !isPinned { setPinned(true) }
            drag = (screenPoint, window.frame.origin)
        case .changed:
            guard let d = drag else { return }
            window.setFrameOrigin(NSPoint(x: d.startOrigin.x + screenPoint.x - d.startScreen.x,
                                          y: d.startOrigin.y + screenPoint.y - d.startScreen.y))
        case .ended, .cancelled, .failed:
            guard drag != nil else { return }
            drag = nil
            placement = .free(frameCG.origin)
            placementDidChange()
        default:
            break
        }
    }
}
