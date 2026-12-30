// HUD.swift — 触控语音的浮层：触点波纹 + 聆听胶囊 + 目标窗口高亮
//
// 结构
// - 触点波纹：独立小面板 + Core Animation（两圈圆环 20→90pt 扩散淡出，外加一个「按下被接住」的光点）。
// - 聆听胶囊：一个固定大小的透明「画布」面板（约 600×250pt），胶囊在画布内由 SwiftUI 排版与动画。
//   这样宽度变化、入场/退场、结果弹入都是纯 SwiftUI 动画，不需要每帧调整窗口尺寸，不会闪。
//   44pt 高的单行黑胶囊（深浅色下都是黑底白字），两头是曲率连续的圆头；左边 11×5 点阵声纹，右边一行字：
//   说话前是「应用图标 应用名 · 按住说话」，说话时是说的话（太长只留最后一段），出结果后只留结果。
//   宽度由控制器测量文字后给出（200~520pt，24pt 步进，聆听期间只增不减），文本列宽度不做动画、
//   胶囊外框做弹簧动画并裁剪内容，文字不会在动画中途跳动。
// - 语音输入 / 语音指令：白色点阵——说话时声纹从右往左滚，处理中一束光来回扫，有结果时拼出 ✓ / ✕。
// - AI：同一副胶囊换成彩色的光——点阵用彩虹光环的颜色流动（处理中是游动的极光带），外沿一圈旋转的
//   彩虹描边和柔光（随音量呼吸，处理中加速），处理中说的话上扫过一道流光。
// - AI 说话时胶囊右端有个键盘小圆钮：点一下胶囊改用打字（打字在另一张「字条」上，见 Composer.swift）。点击区是一个
//   盖在胶囊正上方、和胶囊一样大的透明小面板；胶囊本身照旧由画布面板画。
// - 彩虹光环：Apple Intelligence 风格的流光，环绕目标窗口（窗口指令、应用里的 AI 提问）或整个屏幕边缘（桌面）。
//   Metal 着色器逐帧画（Glow.swift）：色点漂移混色 + 噪声扭曲的光晕，从触点展开，随音量起伏。
// - 所有面板：无边框、不激活、忽略鼠标（胶囊上那层点击区除外）、透明、statusBar 层级、所有桌面可见，永不成为 key window。
// - 对外坐标一律 CG 全局坐标（主屏左上角原点，y 向下），内部用 ScreenGeometry.toNS 转换。
// - 所有 API 都要求在主线程调用。
// - 各部分的文件：HUDModel（数据）、HUDStyle（尺寸、动画）、HUDCapsuleView（胶囊的界面）、HUDPanel（面板）、HUDRipple（波纹）、
//   HUDGlow（光环）、HUDSounds（提示音）、HUDSnapshots（调试截图）。这里只管什么时候出、摆在哪、什么时候收。
import Cocoa
import SwiftUI
import QuartzCore

final class HUDController {
    static let shared = HUDController()

    private let model = HUDCardModel()
    private let level = HUDLevelModel()
    private let cardPanel = HUDPanel()
    private let ripple = HUDRippleOverlay()
    private let glow = HUDGlowOverlay()
    private let sounds = HUDSoundPlayer()
    private let input = HUDInputPanel()

    /// 每次 begin / dismiss 自增；所有延迟任务据此作废，保证重复调用时状态干净
    private var generation = 0
    private var touchPoint: CGPoint?
    private var context: VoiceContextKind = .desktop
    private var targetWindowFrame: CGRect?
    private var beganAt: CFTimeInterval = 0
    private var cardOnScreen = false
    private var autoDismissWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var flashWork: DispatchWorkItem?
    /// 画布面板的位置（CG）：算胶囊在屏幕上的外框
    private var canvasRect: CGRect = .zero
    /// AI 说话时点胶囊：改用打字（nil = 这次不能切换，胶囊上不显示键盘）
    private var typingSwitch: (() -> Void)?

    private init() {
        let host = NSHostingView(rootView: HUDCanvasView(model: model, level: level))
        host.sizingOptions = []          // 画布尺寸由我们决定，不让 SwiftUI 反向约束窗口
        cardPanel.contentView = host
        input.onSwitch = { [weak self] in self?.typingSwitch?() }
    }

    // MARK: - 公开 API

    /// 可选：启动时调用一次，提前创建面板并完成首次布局，消除第一次长按时的创建开销
    func prewarm() {
        for panel in [cardPanel, ripple.panel, glow.panel] {
            panel.alphaValue = 0
            panel.setFrame(NSRect(x: -10000, y: -10000, width: 10, height: 10), display: false)
            panel.orderFrontRegardless()
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            panel.orderOut(nil)
            panel.alphaValue = 1
        }
        glow.prewarm()
    }

    /// 长按触发瞬间：在触点播放扩散波纹，并在触点附近显示聆听胶囊
    /// title / icon：说话前那行字开头的「应用图标 应用名」；hint：跟在后面的提示（如「按住说话」）
    /// ai：AI 的样式（彩色点阵 + 流光描边）；typingSwitch：AI 说话时点胶囊改用打字（胶囊右端显示键盘）
    /// quiet：不响、不放波纹（字条发出后处理中的胶囊接在字条的位置上，不是一次新的长按）
    func beginListening(at point: CGPoint, context: VoiceContextKind, title: String, icon: NSImage?, hint: String, ai: Bool = false,
                        typingSwitch: (() -> Void)? = nil, quiet: Bool = false) {
        generation += 1
        autoDismissWork?.cancel(); autoDismissWork = nil
        hideWork?.cancel(); hideWork = nil
        flashWork?.cancel(); flashWork = nil
        input.hide()
        self.typingSwitch = ai ? typingSwitch : nil
        touchPoint = point
        self.context = context
        beganAt = CACurrentMediaTime()

        // 上一次会话留下的光环：只有窗口上下文、且窗口包含触点时沿用（防止亮在旧窗口 / 旧屏幕上）
        if context == .desktop || !(targetWindowFrame?.insetBy(dx: -16, dy: -16).contains(point) ?? false) {
            targetWindowFrame = nil
            glow.hide(animated: false)
        }

        if !quiet {
            sounds.play(.begin)
            ripple.play(at: point)
        }

        withTransaction(HUDAnim.none) {
            model.phase = .listening
            model.ai = ai
            model.title = title
            model.icon = icon.map(Self.rasterize)
            model.transcript = ""
            model.message = ""
            model.hint = hint
            model.hintProminent = false
            model.shown = false
            model.leaving = false
            model.active = true
            model.cardWidth = 0
            model.accessory = wantedAccessory
        }
        level.reset()
        level.markPhase()
        updateWidths(animated: false, allowShrink: true)
        placeCard()
        presentCard()
        syncInput()
    }

    /// 字条发出后：处理中的 AI 胶囊接在 rect 的位置上（rect：字条让出来的那一条，CG 坐标），上面是打的那句话。
    /// 之后照常 showResult / dismiss
    func beginProcessing(over rect: CGRect, title: String, icon: NSImage?, transcript: String) {
        // 桌面上下文的胶囊底边在触点上方 desktopOffset 处：倒推出一个触点，让胶囊落在 rect 上
        beginListening(at: CGPoint(x: rect.midX, y: rect.maxY + HUDMetrics.desktopOffset), context: .desktop, title: title, icon: icon,
                       hint: "", ai: true, quiet: true)
        update(transcript: transcript)
        showProcessing()
    }

    /// 字条打开 / 再带上一处：长按处的窗口（没有窗口时整个屏幕）四周的光环亮一下就灭，不出胶囊；
    /// ripple：手指长按出来的再放触点波纹、响一声（快捷键唤起、从胶囊切过来不放）。胶囊正在屏幕上时不动光环（光环是它的）
    func flashGlow(at point: CGPoint, windowFrame: CGRect?, ripple showRipple: Bool) {
        if showRipple {
            sounds.play(.begin)
            ripple.play(at: point)
        }
        guard !cardOnScreen else { return }
        targetWindowFrame = nil
        if let f = windowFrame, f.width >= 8, f.height >= 8 {
            glow.show(.window(f), origin: point)
        } else if let s = ScreenGeometry.screen(containing: point) ?? NSScreen.main {
            glow.show(.screen(ScreenGeometry.toCG(s.frame)), origin: point)
        }
        flashWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.cardOnScreen else { return }
            self.glow.hide(animated: true)
        }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }

    /// 胶囊现在在屏幕上的外框（CG）；不在屏幕上为 nil。说话时点胶囊改用打字：字条接在这个位置上
    var capsuleFrame: CGRect? { cardOnScreen && !model.leaving ? capsuleRect() : nil }

    /// 目标窗口四周亮起彩虹光环（CG 坐标）；nil 隐藏
    func highlight(windowFrame: CGRect?) {
        targetWindowFrame = windowFrame
        if let f = windowFrame, f.width >= 8, f.height >= 8 {
            glow.show(.window(f), origin: touchPoint)
            if cardOnScreen { cardPanel.orderFrontRegardless() }   // 胶囊始终压在光环之上
        } else {
            glow.hide(animated: true)
        }
        // 触发后很快拿到窗口位置 → 按窗口标题栏重新摆放（胶囊仍在入场，移动会平滑过渡）
        if context == .window, cardOnScreen, model.phase == .listening, CACurrentMediaTime() - beganAt < 0.4 {
            placeCard(animated: true)
        }
    }

    /// 触点所在屏幕的四边亮起彩虹光环（桌面上长按、AI 提问时没有具体窗口）
    func glowScreen(at point: CGPoint) {
        targetWindowFrame = nil
        guard let s = ScreenGeometry.screen(containing: point) ?? NSScreen.main else { return }
        glow.show(.screen(ScreenGeometry.toCG(s.frame)), origin: point)
        if cardOnScreen { cardPanel.orderFrontRegardless() }
    }

    func update(transcript: String) {
        guard cardOnScreen, model.phase == .listening || model.phase == .processing else { return }
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != model.transcript else { return }
        withAnimation(HUDAnim.text) { model.transcript = text }
        updateWidths(animated: true, allowShrink: false)
    }

    func update(level value: Float) {
        guard cardOnScreen, model.phase == .listening else { return }
        level.set(value)
        glow.setLevel(value)
    }

    var hint: String { model.hint }

    /// 换提示。平时提示只在还没说话时显示（「应用名 · 提示」）；
    /// prominent：盖过说的话显示（如「松开手指取消」），之后再调一次 setHint 恢复
    func setHint(_ text: String, prominent: Bool = false) {
        guard text != model.hint || prominent != model.hintProminent else { return }
        withAnimation(HUDAnim.text) {
            model.hint = text
            model.hintProminent = prominent
        }
        if cardOnScreen { updateWidths(animated: true, allowShrink: false) }
    }

    /// 处理中：点阵变成来回扫的光（AI：游动的极光带，说的话上扫过流光）；还没有文字时显示「正在处理…」
    func showProcessing() {
        guard cardOnScreen else { return }
        autoDismissWork?.cancel(); autoDismissWork = nil
        level.reset()
        level.markPhase()
        withAnimation(HUDAnim.state) {
            model.phase = .processing
            model.hint = "正在处理…"
            model.hintProminent = false
        }
        refreshAccessory()
        updateWidths(animated: true, allowShrink: false)
    }

    /// 显示执行结果，成功约 1.4s、失败约 2.6s 后自动淡出（同时取消窗口高亮）
    func showResult(_ result: ExecResult) {
        if !cardOnScreen {
            // 没有经过 beginListening（例如启动阶段就出错）：在上次触点或鼠标位置弹出
            generation += 1
            touchPoint = touchPoint ?? ScreenGeometry.toCG(NSEvent.mouseLocation)
            context = .desktop
            withTransaction(HUDAnim.none) {
                model.ai = false
                model.accessory = nil
                model.title = ""   // 不沿用上一次会话的标题 / 图标
                model.icon = nil
                model.transcript = ""
                model.hint = ""
                model.shown = false
                model.leaving = false
                model.active = true
                model.cardWidth = 0
            }
            placeCard()
        }
        autoDismissWork?.cancel(); autoDismissWork = nil
        hideWork?.cancel(); hideWork = nil
        input.hide()
        level.reset()
        level.markPhase()
        sounds.play(result.success ? .success : .failure)

        let message = result.message.isEmpty ? (result.success ? "完成" : "没有完成") : result.message
        withTransaction(HUDAnim.none) { model.message = message }
        withAnimation(HUDAnim.result) {
            model.phase = result.success ? .success : .failure
            model.hintProminent = false
            model.popToken += 1
            if !result.success { model.shakeToken += 1 }
            if model.leaving { model.leaving = false }
        }
        refreshAccessory()
        updateWidths(animated: true, allowShrink: true)
        if !cardOnScreen { presentCard() }

        // 消息较长时多留一点阅读时间
        let extra = min(1.2, max(0, Double(message.count - 16) * 0.05))
        let delay = (result.success ? 1.4 : 2.6) + extra
        let g = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == g else { return }
            self.dismiss(animated: true)
        }
        autoDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func dismiss(animated: Bool) {
        generation += 1
        let g = generation
        autoDismissWork?.cancel(); autoDismissWork = nil
        hideWork?.cancel(); hideWork = nil
        input.hide()
        typingSwitch = nil
        targetWindowFrame = nil
        glow.hide(animated: animated)
        if !animated { ripple.stop() }
        guard cardOnScreen else { return }
        if animated {
            withAnimation(HUDAnim.disappear) { model.leaving = true }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == g else { return }
                self.finishHide()
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else {
            finishHide()
        }
    }

    // MARK: - AI 说话时点胶囊改用打字

    /// 胶囊右端的小圆钮：AI 说话时是键盘（点胶囊改用打字）
    private var wantedAccessory: HUDCardModel.Accessory? {
        guard model.ai, !model.isResult else { return nil }
        return model.phase == .listening && typingSwitch != nil ? .keyboard : nil
    }

    private func refreshAccessory() {
        let a = wantedAccessory
        if a != model.accessory {
            withAnimation(HUDAnim.text) { model.accessory = a }
            if cardOnScreen { updateWidths(animated: true, allowShrink: false) }
        }
        syncInput()
    }

    /// 点击区跟着胶囊：AI 说话时整个胶囊可点（改用打字），其余时候收起
    private func syncInput() {
        guard cardOnScreen, !model.leaving, model.accessory == .keyboard, let r = capsuleRect() else { input.hide(); return }
        input.showSwitcher(ScreenGeometry.toNS(r))
    }

    /// 胶囊在屏幕上的外框（CG），和 HUDCanvasView 的排版一致
    private func capsuleRect() -> CGRect? {
        guard canvasRect.width > 0 else { return nil }
        let m = HUDMetrics.self
        let size = model.canvasSize
        let w = max(model.cardWidth, 1), h = m.height
        let x = min(max(model.anchorX - w / 2, m.canvasInset), max(m.canvasInset, size.width - m.canvasInset - w))
        let top = model.anchorTop ? m.canvasInset : size.height - m.canvasInset - h
        return CGRect(x: canvasRect.minX + x, y: canvasRect.minY + top, width: w, height: h)
    }

    // MARK: - 内部

    private func presentCard() {
        cardPanel.alphaValue = 1
        cardPanel.orderFrontRegardless()
        SpaceGuard.ensureVisible(cardPanel, "聆听胶囊")
        cardOnScreen = true
        // 先以「未出现」状态完成一次布局，入场动画才有起点（重复 begin 时也能重新弹入）
        cardPanel.contentView?.layoutSubtreeIfNeeded()
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            guard let self, self.generation == g, self.cardOnScreen else { return }
            withAnimation(HUDAnim.appear) { self.model.shown = true }
        }
    }

    private func finishHide() {
        cardPanel.orderOut(nil)
        cardOnScreen = false
        withTransaction(HUDAnim.none) {
            model.active = false
            model.shown = false
            model.leaving = false
            model.accessory = nil
        }
        level.reset()
        touchPoint = nil
    }

    /// 应用图标（IconServices 动态多表示图像）先栅格化成 16pt 小位图：渲染稳定，也省去每帧解析
    static func rasterize(_ icon: NSImage) -> NSImage {
        let side: CGFloat = 16
        let px = Int(side * 4)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        return out
    }

    /// 测量那一行字，更新胶囊宽度与文本列宽度
    private func updateWidths(animated: Bool, allowShrink: Bool) {
        let (card, text) = HUDMetrics.widths(for: model, allowShrink: allowShrink)
        if text != model.textWidth {
            withTransaction(HUDAnim.none) { model.textWidth = text }
        }
        if card != model.cardWidth {
            if animated && model.cardWidth > 0 {
                withAnimation(HUDAnim.resize) { model.cardWidth = card }
            } else {
                withTransaction(HUDAnim.none) { model.cardWidth = card }
            }
            if cardOnScreen { syncInput() }
        }
    }

    /// 计算画布面板位置与胶囊锚点
    private func placeCard(animated: Bool = false) {
        guard let p = touchPoint else { return }
        let m = HUDMetrics.self
        guard let screen = ScreenGeometry.screen(containing: p)
                ?? targetWindowFrame.flatMap({ ScreenGeometry.screen(for: $0) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let vis = ScreenGeometry.visibleFrameCG(screen)
        let inset = m.canvasInset
        let need = m.height + 8
        let width = min(m.canvasWidth, vis.width)

        var anchorTop: Bool
        var edge: CGFloat   // anchorTop 时为胶囊顶边，否则为胶囊底边（CG y）
        switch context {
        case .desktop:
            // 胶囊在触点上方约 70pt，避开手指；上方放不下（贴近菜单栏）才放到下方
            anchorTop = false
            edge = p.y - m.desktopOffset
            if edge - vis.minY < need {
                anchorTop = true
                edge = p.y + m.desktopOffset
            }
        case .window:
            // 胶囊放在窗口标题栏下方（窗口顶边往下约 70pt），且不压在手指上
            let top = targetWindowFrame?.minY ?? (p.y - 14)
            anchorTop = true
            edge = max(top + m.windowOffset, p.y + 40)
            if vis.maxY - edge < need {
                anchorTop = false
                edge = p.y - 48
            }
        }

        var rect: CGRect
        if anchorTop {
            let y = min(max(edge - inset, vis.minY), vis.maxY - need - inset)
            rect = CGRect(x: 0, y: y, width: width, height: min(m.canvasHeight, vis.maxY - y))
        } else {
            let bottom = max(min(edge + inset, vis.maxY), vis.minY + need + inset)
            let y = max(bottom - m.canvasHeight, vis.minY)
            rect = CGRect(x: 0, y: y, width: width, height: bottom - y)
        }
        rect.origin.x = min(max(p.x - width / 2, vis.minX), vis.maxX - width)

        canvasRect = rect
        let newFrame = ScreenGeometry.toNS(rect)
        let sameSize = cardPanel.frame.size == newFrame.size
        withTransaction(HUDAnim.none) {
            model.canvasSize = rect.size
            model.anchorTop = anchorTop
            model.anchorX = p.x - rect.minX
            model.touchY = p.y - rect.minY
        }
        if animated && sameSize && model.shown && cardPanel.isVisible && cardPanel.frame != newFrame {  // 尚未入场就直接就位，避免入场时滑动
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cardPanel.animator().setFrame(newFrame, display: true)
            }
        } else {
            cardPanel.setFrame(newFrame, display: false)
        }
        updateWidths(animated: false, allowShrink: false)
        if cardOnScreen { syncInput() }
    }
}
