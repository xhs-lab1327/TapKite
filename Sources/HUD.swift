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
    fileprivate static func rasterize(_ icon: NSImage) -> NSImage {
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

// MARK: - 参数

fileprivate enum HUDMetrics {
    /// 胶囊：44pt 高的单行黑胶囊，左边点阵、右边一行字
    static let height: CGFloat = 44
    static let minWidth: CGFloat = 200
    static let maxWidth: CGFloat = 520
    static let widthStep: CGFloat = 24
    static let leadingPad: CGFloat = 15
    static let matrixSpacing: CGFloat = 11
    static let trailingPad: CGFloat = 20
    /// 右端的小圆钮（点胶囊改用打字）：和右端的圆头同心
    static let accessorySize: CGFloat = 24
    static let accessoryTrailingPad: CGFloat = 10
    /// 那行字在胶囊里的起点
    static var textX: CGFloat { leadingPad + HUDVoiceprint.size.width + matrixSpacing }
    static var chrome: CGFloat { chrome(accessory: false) }
    static func chrome(accessory: Bool) -> CGFloat {
        textX + (accessory ? matrixSpacing + accessorySize + accessoryTrailingPad : trailingPad)
    }

    static let canvasWidth: CGFloat = 600
    static let canvasHeight: CGFloat = 250
    static let canvasInset: CGFloat = 40       // 投影、AI 柔光、弹入缩放的留白
    static let desktopOffset: CGFloat = 70
    static let windowOffset: CGFloat = 70

    static let fontSize: CGFloat = 15
    static let iconSize: CGFloat = 14
    static let iconSpacing: CGFloat = 6
    static let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    /// 还没说话时的「应用名 · 提示」：细一档、半透明
    static let promptFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)

    static let fill = Color(white: 0.05)
    static let textColor = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let promptColor = Color(red: 0.92, green: 0.92, blue: 0.96).opacity(0.6)

    static func width(of s: String, font: NSFont) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        return (s as NSString).size(withAttributes: [.font: font]).width
    }

    /// 胶囊宽度（24pt 步进，夹在 200~520 与画布之间）与文本列宽度；allowShrink 为 false 时只增不减
    static func widths(for model: HUDCardModel, allowShrink: Bool) -> (card: CGFloat, text: CGFloat) {
        let chrome = chrome(accessory: model.accessory != nil)
        let maxCard = max(minWidth, min(maxWidth, model.canvasSize.width - 2 * canvasInset))
        let natural = width(of: model.line, font: model.isPrompt ? promptFont : font)
            + (model.showsIcon ? iconSize + iconSpacing : 0)
        var card = ceil((ceil(natural) + 6 + chrome) / widthStep) * widthStep
        card = min(max(card, minWidth), maxCard)
        if !allowShrink { card = max(card, model.cardWidth) }
        return (card, card - chrome)
    }
}

fileprivate enum HUDAnim {
    static let appear = Animation.spring(response: 0.42, dampingFraction: 0.76)
    static let disappear = Animation.easeOut(duration: 0.22)
    static let resize = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let text = Animation.easeOut(duration: 0.18)
    static let state = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let result = Animation.spring(response: 0.38, dampingFraction: 0.7)
    static var none: Transaction {
        var t = Transaction()
        t.disablesAnimations = true
        return t
    }
}

// MARK: - 面板

/// 所有浮层共用：无边框、不激活、不拦截鼠标/触摸、透明、不成为 key/main window
fileprivate final class HUDPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// AI 说话时盖在胶囊正上方、和胶囊一样大的透明小面板（比胶囊高一层，胶囊的面板会被反复提到最前）：
/// 整个胶囊是点击区，点一下改用打字。不成为 key，不抢键盘焦点。胶囊本身（底色、描边、声纹、小圆钮的图标）还是画布面板画的
fileprivate final class HUDInputPanel: NSPanel {
    private let switcher = HUDClickView()
    var onSwitch: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = false   // 明确设成 false：整块都接点击（默认会按透明度放行，透明的点击区就点不中）
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        contentView = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        switcher.toolTip = "改用打字"
        switcher.onClick = { [weak self] in self?.onSwitch?() }
        contentView?.addSubview(switcher)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AI 说话时：整个胶囊可点（frame 是胶囊外框，NS 坐标）
    func showSwitcher(_ frame: NSRect) {
        if self.frame != frame { setFrame(frame, display: false) }
        contentView?.frame = NSRect(origin: .zero, size: frame.size)
        switcher.frame = NSRect(origin: .zero, size: frame.size)
        alphaValue = 1
        if !isVisible { orderFrontRegardless() }
        SpaceGuard.ensureVisible(self, "AI 胶囊的点击区")
    }

    func hide() {
        if isVisible { orderOut(nil) }
    }
}

/// 只接点击的透明视图（所在面板不是 key 时，第一下也算数）
fileprivate final class HUDClickView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

fileprivate func hudAccentCGColor(for appearance: NSAppearance) -> CGColor {
    var color = NSColor.systemBlue.cgColor
    appearance.performAsCurrentDrawingAppearance {
        color = (NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor).cgColor
    }
    return color
}

// MARK: - 触点波纹（Core Animation）

fileprivate final class HUDRippleOverlay {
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

// MARK: - 彩虹光环：Apple Intelligence 风格的流光（Metal，见 Glow.swift），环绕目标窗口或整个屏幕边缘

fileprivate final class HUDGlowOverlay {
    enum Target {
        /// 窗口帧（CG 坐标）：光环贴在窗口外沿
        case window(CGRect)
        /// 屏幕帧（CG 坐标）：光环沿屏幕四边往里发光
        case screen(CGRect)
    }

    /// 面板盖住目标所在的整块屏幕：换窗口、窗口 ↔ 整屏都只改着色器参数，平滑过渡
    let panel = HUDPanel()
    private let view = GlowView()
    private(set) var target: Target?
    private var screenFrame: CGRect = .null

    init() {
        panel.contentView = view
        view.onFinished = { [weak self] in
            guard let self, self.target == nil else { return }
            self.panel.orderOut(nil)
        }
    }

    /// 启动时编译着色器（几十毫秒），放到后台
    func prewarm() {
        DispatchQueue.global(qos: .utility).async { _ = GlowRenderer.shared }
    }

    /// origin：触点（CG 坐标），光从这里向外展开
    func show(_ t: Target, origin: CGPoint?) {
        let rect: CGRect
        var isScreen = false
        switch t {
        case .window(let f) where !Self.fillsScreen(f):
            rect = f
        case .window(let f):
            // 最大化 / 全屏的窗口：贴着窗口外沿的线会落到屏幕外，改成沿屏幕边缘
            rect = ScreenGeometry.screen(for: f).map { ScreenGeometry.toCG($0.frame) } ?? f
            isScreen = true
        case .screen(let f):
            rect = f
            isScreen = true
        }
        guard let screen = ScreenGeometry.screen(for: rect) ?? NSScreen.main else { return }
        let sf = ScreenGeometry.toCG(screen.frame)
        let local = rect.offsetBy(dx: -sf.minX, dy: -sf.minY)
        let shape = isScreen ? GlowAnimator.Shape.screen(local, corner: Self.cornerRadius(screen)) : .window(local)
        let now = CACurrentMediaTime()
        let fresh = target == nil || !panel.isVisible || sf != screenFrame || !view.isRunning
        target = t
        if fresh {
            screenFrame = sf
            panel.setFrame(screen.frame, display: false)
            let o = origin.flatMap { sf.contains($0) ? CGPoint(x: $0.x - sf.minX, y: $0.y - sf.minY) : nil }
                ?? CGPoint(x: local.midX, y: local.midY)
            view.animator.begin(shape, origin: o, now: now)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(panel, "彩虹光环")
            view.start()
        } else {
            view.animator.morph(to: shape, now: now)
        }
    }

    func hide(animated: Bool) {
        guard target != nil else { return }
        target = nil
        if animated, view.isRunning {
            view.animator.end(now: CACurrentMediaTime())   // 退场播完后 onFinished 收起面板
        } else {
            view.stop()
            panel.orderOut(nil)
        }
    }

    /// 说话音量（与光球同一套原始电平）：光晕变亮、火苗变大
    func setLevel(_ raw: Float) {
        guard target != nil else { return }
        view.animator.levelTarget = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
    }

    private static func fillsScreen(_ f: CGRect) -> Bool {
        guard let s = ScreenGeometry.screen(for: f) else { return false }
        let sf = ScreenGeometry.toCG(s.frame)
        let overlap = f.intersection(sf)
        return !overlap.isNull && overlap.width * overlap.height >= 0.9 * sf.width * sf.height
    }

    /// 内建屏（MacBook）四角是圆的，外接显示器是直角
    private static func cornerRadius(_ s: NSScreen?) -> CGFloat {
        guard let id = s?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return 0 }
        return CGDisplayIsBuiltin(id) != 0 ? 10 : 0
    }
}

// MARK: - 调试：光环截图

extension HUDController {
    /// 离屏渲染光环（窗口 / 整屏 × 深色 / 浅色背景）的几帧，存成 PNG（不启动触控层、不开窗口）
    static func glowSnapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let renderer = GlowRenderer.shared else { print("Metal 不可用"); return }
        let scale: CGFloat = 2
        for screenStyle in [false, true] {
            let size = screenStyle ? CGSize(width: 900, height: 560) : CGSize(width: 760, height: 520)
            let win = CGRect(x: 60, y: 60, width: size.width - 120, height: size.height - 120)
            let shape = screenStyle ? GlowAnimator.Shape.screen(CGRect(origin: .zero, size: size), corner: 10) : .window(win)
            let origin = CGPoint(x: size.width * 0.62, y: size.height * 0.55)
            let anim = GlowAnimator()
            anim.begin(shape, origin: origin, now: 0)
            var now: CFTimeInterval = 0
            for t in [0.12, 0.3, 0.55, 1.0, 1.8, 3.0] {
                while now < t { now += 1.0 / 60; anim.step(now: now) }
                // 1.8 秒那帧模拟正在说话
                anim.levelTarget = t >= 1.6 && t < 2.5 ? 0.8 : 0
                guard let glow = renderer.image(anim.uniforms(canvas: size, scale: scale, now: now),
                                                width: Int(size.width * scale), height: Int(size.height * scale)) else { continue }
                for (name, dark) in [("dark", true), ("light", false)] {
                    let w = Int(size.width * scale), h = Int(size.height * scale)
                    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                    ctx.setFillColor(dark ? CGColor(gray: 0.12, alpha: 1) : CGColor(gray: 0.93, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    if !screenStyle {
                        // CGContext 原点在左下；假窗口上下对称，不用翻转
                        let r = CGRect(x: win.minX * scale, y: win.minY * scale, width: win.width * scale, height: win.height * scale)
                        ctx.setFillColor(dark ? CGColor(gray: 0.2, alpha: 1) : .white)
                        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil))
                        ctx.fillPath()
                    }
                    ctx.draw(glow, in: CGRect(x: 0, y: 0, width: w, height: h))
                    guard let img = ctx.makeImage() else { continue }
                    let file = dir.appendingPathComponent("\(screenStyle ? "screen" : "window")-\(name)-\(Int(t * 100)).png")
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
                }
            }
        }
        // 整屏（3024×1964 像素）入场过程与稳定后的每帧耗时
        let full = CGSize(width: 1512, height: 982)
        let anim = GlowAnimator()
        anim.begin(.screen(CGRect(origin: .zero, size: full), corner: 10), origin: CGPoint(x: 700, y: 500), now: 0)
        for (label, start) in [("入场", 0.0), ("稳定", 2.0)] {
            let frames = (0..<60).map { i -> [SIMD4<Float>] in
                let now = start + Double(i) / 60
                anim.step(now: now)
                return anim.uniforms(canvas: full, scale: 2, now: now)
            }
            print(String(format: "整屏%@：每帧 GPU %.2f ms", label, renderer.gpuMilliseconds(width: 3024, height: 1964, frames: frames)))
        }
    }
}

// MARK: - 音效

/// 提示音在自己的队列上播，不占主线程：开始放声音要等输出设备起来，蓝牙耳机上这一下要几百毫秒，
/// 在主线程上等的话，这期间的动画（光环、字条的光球）会卡，系统里所有鼠标按键事件也都在等本工具的事件 tap
fileprivate final class HUDSoundPlayer {
    enum Cue: Hashable { case begin, success, failure }
    private var cache: [Cue: NSSound] = [:]
    private let queue = DispatchQueue(label: "app.tapkite.hud-sounds", qos: .userInteractive)

    init() {
        cache[.begin] = Self.load("Tink", volume: 0.45)
        cache[.success] = Self.load("Pop", volume: 0.6)
        cache[.failure] = Self.load("Funk", volume: 0.55)
    }

    private static func load(_ name: String, volume: Float) -> NSSound? {
        // 复制一份，避免修改系统共享实例的音量
        guard let s = NSSound(named: NSSound.Name(name))?.copy() as? NSSound else { return nil }
        s.volume = volume
        return s
    }

    func play(_ cue: Cue) {
        // 这几个 NSSound 建好之后只在这条队列上碰
        guard Settings.shared.playSounds, let s = cache[cue] else { return }
        queue.async {
            if s.isPlaying { s.stop() }
            s.play()
        }
    }
}

// MARK: - SwiftUI 模型

fileprivate final class HUDCardModel: ObservableObject {
    enum Phase: Equatable { case listening, processing, success, failure }
    enum Accessory: Equatable { case keyboard }

    @Published var phase: Phase = .listening
    @Published var ai = false
    @Published var title = ""               // 应用名
    @Published var icon: NSImage?           // 应用图标
    @Published var transcript = ""
    @Published var hint = ""
    @Published var hintProminent = false    // 提示盖过说的话（如「松开手指取消」）
    @Published var message = ""
    @Published var accessory: Accessory?    // 右端的小圆钮：AI 说话时「改用打字」

    @Published var shown = false        // 入场
    @Published var leaving = false      // 退场
    @Published var active = false       // 动画时钟是否运行（隐藏时暂停，不耗电）
    @Published var popToken = 0         // 结果弹入
    @Published var shakeToken = 0       // 失败轻摇

    @Published var cardWidth: CGFloat = 0
    @Published var textWidth: CGFloat = 150
    @Published var canvasSize: CGSize = .zero
    @Published var anchorTop = false
    @Published var anchorX: CGFloat = 0     // 触点在画布中的 x
    @Published var touchY: CGFloat = 0      // 触点在画布中的 y（向下）

    var isResult: Bool { phase == .success || phase == .failure }
    /// 还没说话：那行字是「应用图标 应用名 · 提示」，细一档、半透明
    var isPrompt: Bool { !isResult && transcript.isEmpty && !(hintProminent && !hint.isEmpty) }
    var showsIcon: Bool { isPrompt && icon != nil }

    /// 胶囊里唯一的一行字：结果 > 醒目提示 > 说的话 > 「应用名 · 提示」
    var line: String {
        if isResult { return message }
        if hintProminent, !hint.isEmpty { return hint }
        if !transcript.isEmpty { return transcript }
        return [title, hint].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// 电平：不走 @Published（避免 30Hz 触发整卡 diff），由点阵 / 柔光的 TimelineView 每帧读取并插值；
/// 另记最近 1.2 秒的历史，声纹每列显示过去某一刻的音量（从右往左滚）
fileprivate final class HUDLevelModel {
    private var target: CGFloat = 0
    private var fast: CGFloat = 0
    private var slow: CGFloat = 0
    private var lastSample: CFTimeInterval = 0
    private var history: [(t: CFTimeInterval, v: CGFloat)] = []
    private var rim: (t: CFTimeInterval, angle: Double) = (0, -40)
    /// 当前状态从何时开始（✓ / ✕ 渐亮、描边变色都从这里算）
    private(set) var phaseAt: CFTimeInterval = 0
    /// 截图时把时钟停住
    private var frozen: CFTimeInterval?

    func now() -> CFTimeInterval { frozen ?? CACurrentMediaTime() }

    func set(_ raw: Float) {
        // 去掉底噪、放大说话区间：-44dB 以下视为安静，约 -14dB 满幅
        target = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
    }

    func reset() {
        target = 0
        fast = 0
        slow = 0
        history.removeAll(keepingCapacity: true)
    }

    func markPhase() { phaseAt = now() }

    /// 返回（快、慢）两路平滑值：快的进声纹历史，慢的给「是否在说话」和 AI 柔光的呼吸
    @discardableResult
    func sample() -> (fast: CGFloat, slow: CGFloat) {
        let now = now()
        let dt = lastSample == 0 ? 1.0 / 60 : min(0.1, max(0, now - lastSample))
        lastSample = now
        fast += (target - fast) * CGFloat(1 - exp(-dt / 0.07))
        slow += (target - slow) * CGFloat(1 - exp(-dt / 0.22))
        if now - (history.last?.t ?? 0) >= 1.0 / 90 {
            history.append((now, fast))
            if let i = history.firstIndex(where: { now - $0.t <= 1.2 }), i > 0 { history.removeFirst(i) }
        }
        return (fast, slow)
    }

    /// 过去某一刻的音量（线性插值；比最早的记录还早时为 0）
    func level(at t: CFTimeInterval) -> CGFloat {
        guard let last = history.last else { return 0 }
        if t >= last.t { return last.v }
        var i = history.count - 1
        while i > 0, history[i - 1].t > t { i -= 1 }
        guard i > 0 else { return 0 }
        let a = history[i - 1], b = history[i]
        return a.v + (b.v - a.v) * CGFloat((t - a.t) / max(b.t - a.t, 1e-6))
    }

    /// 描边 / 柔光的转角（度）：按时间积分，换速度时不跳
    func rimAngle(degreesPerSecond speed: Double) -> Double {
        let now = now()
        rim = (now, (rim.angle + speed * min(0.1, max(0, now - rim.t))).truncatingRemainder(dividingBy: 360))
        return rim.angle
    }

    /// 截图用：时钟停在 at；speech 这段时间在说话，照真实的平滑方式算出声纹历史和两路平滑值
    func simulate(at t: CFTimeInterval, speech: ClosedRange<CFTimeInterval>?, phaseAge: CFTimeInterval, rimAngle: Double) {
        frozen = t
        lastSample = t
        phaseAt = t - phaseAge
        rim = (t, rimAngle)
        fast = 0
        slow = 0
        history = []
        let dt = 1.0 / 90
        for u in stride(from: t - 2, through: t, by: dt) {
            let raw = speech?.contains(u) == true ? Self.speech(u) : 0
            fast += (raw - fast) * CGFloat(1 - exp(-dt / 0.07))
            slow += (raw - slow) * CGFloat(1 - exp(-dt / 0.22))
            if t - u <= 1.2 { history.append((u, fast)) }
        }
        target = fast
    }

    /// 像说话的音量起伏：一个个音节，偶尔停顿
    private static func speech(_ u: Double) -> CGFloat {
        let syllable = pow(abs(sin(u * .pi / 0.2 + 0.4)), 0.7)
        let gap = sin(u * 2.3) > -0.7 ? 1.0 : 0.15
        let raw = (0.42 + 0.4 * syllable * (0.6 + 0.4 * sin(u * 5.3 + 1))) * gap
        return CGFloat(min(max((raw - 0.12) / 0.6, 0), 1))
    }
}

// MARK: - SwiftUI 视图

/// AI 的光：和彩虹光环同一套颜色（Glow.swift），略提亮成粉彩
fileprivate enum HUDLight {
    static let palette = GlowAnimator.palette.map { SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z)) }
    static let white = SIMD3<Double>(0.957, 0.965, 1.0)
    static let green = SIMD3<Double>(48, 209, 88) / 255
    static let red = SIMD3<Double>(255, 69, 58) / 255

    /// 色带上的颜色（p 每 +1 绕一圈），相邻颜色平滑过渡
    static func rgb(_ p: Double) -> SIMD3<Double> {
        let n = palette.count
        let x = (p - floor(p)) * Double(n)
        let i = Int(x) % n, f = x - floor(x), s = f * f * (3 - 2 * f)
        return (palette[i] + (palette[(i + 1) % n] - palette[i]) * s) * 0.9 + 0.1
    }

    static func color(_ c: SIMD3<Double>, _ opacity: Double = 1) -> Color {
        Color(red: c.x, green: c.y, blue: c.z, opacity: opacity)
    }

    /// 绕胶囊一圈的彩虹（angle：起点从正上方顺时针转过的角度）
    static func conic(_ angle: Double) -> AngularGradient {
        AngularGradient(gradient: Gradient(colors: (palette + [palette[0]]).map { color($0) }),
                        center: .center, angle: .degrees(angle - 90))
    }
}

/// 胶囊外形：两头是曲率连续的圆头——直边先接一段回旋曲线（曲率从 0 线性增大），再接圆弧顶。
/// 普通胶囊在直边与半圆的接缝处曲率突变，看着有一道「折」；这样过渡更顺，两头仍是圆的
fileprivate struct HUDCapsule: InsettableShape {
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> HUDCapsule {
        var s = self
        s.inset += amount
        return s
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let h = r.height / 2
        let q = Self.profile
        let ext = q.extent * h
        guard h > 0, r.width >= 2 * ext else { return Capsule().path(in: r) }
        let ds = q.step * h
        // 顺时针四段：右上、右下（倒着走）、左下、左上（倒着走）；每个节点带走向，节点之间用三次曲线连
        let quarters: [[(p: CGPoint, d: CGVector)]] = [
            q.nodes.map { (CGPoint(x: r.maxX - ext + $0.x * h, y: r.minY + $0.y * h), CGVector(dx: cos($0.a), dy: sin($0.a))) },
            q.nodes.reversed().map { (CGPoint(x: r.maxX - ext + $0.x * h, y: r.maxY - $0.y * h), CGVector(dx: -cos($0.a), dy: sin($0.a))) },
            q.nodes.map { (CGPoint(x: r.minX + ext - $0.x * h, y: r.maxY - $0.y * h), CGVector(dx: -cos($0.a), dy: -sin($0.a))) },
            q.nodes.reversed().map { (CGPoint(x: r.minX + ext - $0.x * h, y: r.minY + $0.y * h), CGVector(dx: cos($0.a), dy: -sin($0.a))) },
        ]
        var path = Path()
        path.move(to: quarters[0][0].p)
        for nodes in quarters {
            if let first = nodes.first, let cur = path.currentPoint, hypot(first.p.x - cur.x, first.p.y - cur.y) > 0.01 {
                path.addLine(to: first.p)    // 下边的直线
            }
            for (a, b) in zip(nodes, nodes.dropFirst()) {
                path.addCurve(to: b.p,
                              control1: CGPoint(x: a.p.x + a.d.dx * ds / 3, y: a.p.y + a.d.dy * ds / 3),
                              control2: CGPoint(x: b.p.x - b.d.dx * ds / 3, y: b.p.y - b.d.dy * ds / 3))
            }
        }
        path.closeSubpath()                  // 上边的直线
        return path
    }

    /// 半高为 1 时的右上四分之一：从上边直线的末端顺时针到最右端（半高处）
    private struct Profile {
        var nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)]
        var extent: CGFloat     // 圆头横向占多宽
        var step: CGFloat       // 相邻节点间的弧长
    }

    private static let profile: Profile = {
        // 整个圆头（上边 → 下边，转 180°）弧长 S：两头的回旋曲线一共占一半，中间是圆弧。
        // 二分 S，让走完一半时正好下降到半高
        let n = 1024, every = 64
        func trace(_ s: Double, keep: Bool) -> (y: Double, nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)]) {
            let ramp = 0.25 * s, k = Double.pi / (s - ramp), ds = s / Double(n)
            func angle(_ u: Double) -> Double { u <= ramp ? k * u * u / (2 * ramp) : k * ramp / 2 + k * (u - ramp) }
            var x = 0.0, y = 0.0
            var nodes: [(x: CGFloat, y: CGFloat, a: CGFloat)] = keep ? [(0, 0, 0)] : []
            for i in 0..<(n / 2) {
                let a = angle((Double(i) + 0.5) * ds)
                x += cos(a) * ds
                y += sin(a) * ds
                if keep, (i + 1) % every == 0 { nodes.append((CGFloat(x), CGFloat(y), CGFloat(angle(Double(i + 1) * ds)))) }
            }
            return (y, nodes)
        }
        var lo = 2.0, hi = 8.0
        for _ in 0..<50 {
            let mid = (lo + hi) / 2
            if trace(mid, keep: false).y < 1 { lo = mid } else { hi = mid }
        }
        let s = (lo + hi) / 2
        let nodes = trace(s, keep: true).nodes
        return Profile(nodes: nodes, extent: nodes.last?.x ?? 1, step: CGFloat(s / Double(n) * Double(every)))
    }()
}

/// 透明画布：只负责把胶囊放到锚点处，并做入场 / 退场动画
fileprivate struct HUDCanvasView: View {
    @ObservedObject var model: HUDCardModel
    let level: HUDLevelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = HUDMetrics.canvasInset
        let size = model.canvasSize
        let w = max(model.cardWidth, 1)
        let h = HUDMetrics.height
        let x = min(max(model.anchorX - w / 2, inset), max(inset, size.width - inset - w))
        // 入场缩放锚点 = 触点相对胶囊的位置（可以在胶囊外），胶囊像是从手指处「长」出来
        let cardTop = model.anchorTop ? inset : size.height - inset - h
        let anchor = UnitPoint(x: min(max((model.anchorX - x) / w, -0.5), 1.5),
                               y: min(max((model.touchY - cardTop) / h, -1.5), 2.5))
        let visible = model.shown && !model.leaving
        let scale: CGFloat = model.leaving ? 0.96 : (model.shown ? 1 : (reduceMotion ? 0.98 : 0.5))

        ZStack(alignment: model.anchorTop ? .topLeading : .bottomLeading) {
            Color.clear
            HUDCardView(model: model, level: level)
                .keyframeAnimator(initialValue: CGFloat(1), trigger: model.popToken) { content, s in
                    content.scaleEffect(s)
                } keyframes: { _ in
                    SpringKeyframe(1.045, duration: 0.13, spring: .snappy)
                    SpringKeyframe(1.0, duration: 0.4, spring: .bouncy)
                }
                .keyframeAnimator(initialValue: CGFloat(0), trigger: model.shakeToken) { content, dx in
                    content.offset(x: dx)
                } keyframes: { _ in
                    LinearKeyframe(-7, duration: 0.05)
                    LinearKeyframe(6, duration: 0.08)
                    LinearKeyframe(-4, duration: 0.08)
                    LinearKeyframe(2, duration: 0.07)
                    LinearKeyframe(0, duration: 0.07)
                }
                .scaleEffect(scale, anchor: model.leaving ? .center : anchor)
                .opacity(visible ? 1 : 0)
                .offset(x: x, y: model.anchorTop ? inset : -inset)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// 胶囊本体：左边点阵、右边一行字；深浅色下都是黑底白字
fileprivate struct HUDCardView: View {
    @ObservedObject var model: HUDCardModel
    let level: HUDLevelModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let m = HUDMetrics.self
        let shape = HUDCapsule()
        HStack(spacing: m.matrixSpacing) {
            HUDVoiceprint(phase: model.phase, ai: model.ai, level: level, active: model.active)
            line.frame(width: model.textWidth, alignment: .leading)
            if let a = model.accessory { HUDAccessoryIcon(kind: a).transition(.opacity) }
        }
        .padding(.leading, m.leadingPad)
        .padding(.trailing, model.accessory == nil ? m.trailingPad : m.accessoryTrailingPad)
        .frame(width: max(model.cardWidth, 1), height: m.height, alignment: .leading)
        .background(shape.fill(m.fill))      // 不透明：半透明的话底下的投影 / 柔光会透上来，显得脏
        .overlay {
            if model.ai {
                HUDRim(phase: model.phase, level: level, active: model.active)
            } else {
                shape.strokeBorder(border, lineWidth: 1)
            }
        }
        .clipShape(shape)                    // 外框动画时，超出部分被裁掉（文字像被「展开」）
        .background(                         // 柔和投影（画在裁剪之外）
            shape.fill(Color.black.opacity(scheme == .dark ? 0.45 : 0.25))
                .padding(.horizontal, 8)
                .blur(radius: 14)
                .offset(y: 10)
        )
        .background {                        // AI：最底下一圈彩虹柔光
            if model.ai { HUDHalo(phase: model.phase, level: level, active: model.active) }
        }
        .environment(\.colorScheme, .dark)
    }

    private var border: Color {
        switch model.phase {
        case .success: return HUDLight.color(HUDLight.green, 0.5)
        case .failure: return HUDLight.color(HUDLight.red, 0.5)
        default: return Color.white.opacity(0.1)
        }
    }

    private var line: some View {
        let m = HUDMetrics.self
        let prompt = model.isPrompt
        let weight: Font.Weight = prompt ? .medium : .semibold
        // 说的话太长时保留最新的部分；提示和结果从头显示
        let truncation: Text.TruncationMode = prompt || model.isResult ? .tail : .head
        return HStack(spacing: m.iconSpacing) {
            if model.showsIcon, let icon = model.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: m.iconSize, height: m.iconSize)
                    .transition(.opacity)
            }
            if model.ai && model.phase == .processing {
                HUDShimmerText(text: model.line, font: .system(size: m.fontSize, weight: weight),
                               truncation: truncation, level: level, active: model.active)
            } else {
                Text(model.line)
                    .font(.system(size: m.fontSize, weight: weight))
                    .foregroundStyle(prompt ? m.promptColor : m.textColor)
                    .lineLimit(1)
                    .truncationMode(truncation)
                    .contentTransition(model.isResult ? .opacity : .identity)
            }
        }
    }
}

/// 胶囊右端的小圆钮：AI 说话时是键盘（点胶囊改用打字）。这里只画图标，点击由盖在胶囊上的那层接住
fileprivate struct HUDAccessoryIcon: View {
    let kind: HUDCardModel.Accessory

    var body: some View {
        let m = HUDMetrics.self
        Image(systemName: "keyboard")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.78))
            .frame(width: m.accessorySize, height: m.accessorySize)
            .background(Circle().fill(Color.white.opacity(0.1)))
    }
}

/// 11×5 声纹点阵：说话时每列是过去某一刻的音量，从右往左滚（安静时中间一行轻轻起伏）；
/// 处理中一束光来回扫（AI：游动的极光带）；有结果时拼出 ✓ / ✕。AI 的点用彩虹光环的颜色流动
fileprivate struct HUDVoiceprint: View {
    let phase: HUDCardModel.Phase
    let ai: Bool
    let level: HUDLevelModel
    let active: Bool

    static let cols = 11
    static let rows = 5
    static let cell: CGFloat = 4.4
    static let size = CGSize(width: CGFloat(cols) * cell, height: CGFloat(rows) * cell)
    private static let pad: CGFloat = 6      // 给光晕留的边，不被裁掉

    private static func grid(_ rows: [String]) -> [[Bool]] { rows.map { $0.map { $0 == "#" } } }
    private static let check = grid(["......#", ".....#.", "#...#..", ".#.#...", "..#...."])
    private static let cross = grid(["#...#", ".#.#.", "..#..", ".#.#.", "#...#"])
    private static func hash(_ n: Double) -> Double {
        let x = sin(n * 127.1 + 311.7) * 43758.5453
        return x - floor(x)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let now = level.now()
            let slow = Double(level.sample().slow)
            Canvas { g, _ in draw(g, now: now, slow: slow) }
                .frame(width: Self.size.width + 2 * Self.pad, height: Self.size.height + 2 * Self.pad)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func draw(_ g: GraphicsContext, now: CFTimeInterval, slow: Double) {
        let cols = Self.cols, rows = Self.rows, cell = Self.cell, pad = Self.pad
        let t = now.truncatingRemainder(dividingBy: 1000)
        let age = now - level.phaseAt
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
        // 每列一个音量：越靠左越早；再乘一点跟着时间片滚动的随机起伏，像真的声纹
        var amp = [Double](repeating: 0, count: cols)
        if phase == .listening {
            for c in 0..<cols {
                let tc = now - Double(cols - 1 - c) * 0.07
                amp[c] = pow(Double(level.level(at: tc)), 1.4) * 2.3 * (0.45 + 0.55 * Self.hash(floor(tc / 0.07)))
            }
        }
        let speaking = clamp(slow * 3)
        let mark = phase == .success ? Self.check : Self.cross
        let c0 = (cols - mark[0].count) / 2
        var dots: [(rect: CGRect, rgb: SIMD3<Double>, b: Double)] = []
        dots.reserveCapacity(cols * rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let rd = Double(r), cd = Double(c), d = abs(rd - 2)
                var b = 0.0
                var rgb = ai ? HUDLight.rgb(cd / Double(cols) * 0.5 + rd * 0.04 - t * 0.2) : HUDLight.white
                switch phase {
                case .listening:
                    let a = amp[c]
                    if d == 0 {
                        let idle = 0.3 + 0.35 * max(0, sin(t * 4 - cd * 0.7))
                        b = idle + (max(0.4, clamp(a + 0.5)) - idle) * speaking
                    } else {
                        b = clamp(a - d + 0.6) * (1 - 0.3 * d / (a + 1))
                    }
                case .processing where ai:
                    let y1 = 2 + 1.55 * sin(cd * 0.78 - t * 7.5), y2 = 2 + 1.2 * sin(cd * 0.55 - t * 5.1 + 2)
                    b = max(clamp(1 - abs(rd - y1) / 0.95), 0.55 * clamp(1 - abs(rd - y2) / 0.8), r == 2 ? 0.12 : 0)
                    rgb = HUDLight.rgb(cd / Double(cols) * 0.6 + rd * 0.05 - t * 0.55)
                case .processing:
                    let pos = 5 + 5 * sin(t * 5)
                    b = r == 2 ? max(0.18, 1 - abs(cd - pos) / 2.4) : 0
                case .success, .failure:
                    let cc = c - c0
                    if cc >= 0, cc < mark[r].count, mark[r][cc] {
                        b = clamp(age / 0.35)
                        rgb = phase == .success ? HUDLight.green : HUDLight.red
                    } else {
                        rgb = HUDLight.white
                    }
                }
                b = clamp(b)
                let s = cell * (0.45 + 0.27 * b)
                let x = pad + (CGFloat(c) + 0.5) * cell, y = pad + (CGFloat(r) + 0.5) * cell
                dots.append((CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s), rgb, b))
            }
        }
        // 亮的点先垫一层模糊光晕，像 LED
        let glow = ai ? 0.95 : 0.7
        g.drawLayer { l in
            l.addFilter(.blur(radius: cell * 0.62))
            for d in dots where d.b > 0.5 {
                l.fill(Path(ellipseIn: d.rect.insetBy(dx: -cell * 0.15, dy: -cell * 0.15)),
                       with: .color(HUDLight.color(d.rgb, min(1, (d.b - 0.5) * 1.3 * glow * 1.4))))
            }
        }
        for d in dots {
            g.fill(Path(ellipseIn: d.rect), with: .color(HUDLight.color(d.rgb, 0.14 + 0.86 * d.b)))
        }
    }
}

/// AI：胶囊外沿一圈旋转的彩虹描边（说话时 4 秒一圈，处理中 1.2 秒一圈），出结果后变成绿 / 红
fileprivate struct HUDRim: View {
    let phase: HUDCardModel.Phase
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let angle = level.rimAngle(degreesPerSecond: phase == .processing ? 300 : 90)
            let result = phase == .success || phase == .failure
            let k = result ? min(max((level.now() - level.phaseAt) / 0.3, 0), 1) : 0
            ZStack {
                if k < 1 { HUDCapsule().strokeBorder(HUDLight.conic(angle), lineWidth: 1.5) }
                if result {
                    HUDCapsule().strokeBorder(HUDLight.color(phase == .success ? HUDLight.green : HUDLight.red), lineWidth: 1.5)
                        .opacity(k)
                }
            }
            .opacity(result ? 1 - 0.25 * k : phase == .processing ? 1 : 0.85)
        }
    }
}

/// AI：胶囊背后的彩虹柔光——随音量呼吸，处理中明暗起伏，出结果后变成绿 / 红并慢慢收起
fileprivate struct HUDHalo: View {
    let phase: HUDCardModel.Phase
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let now = level.now()
            let t = now.truncatingRemainder(dividingBy: 1000)
            let angle = level.rimAngle(degreesPerSecond: phase == .processing ? 300 : 90)
            let slow = Double(level.sample().slow)
            let age = now - level.phaseAt
            let result = phase == .success || phase == .failure
            let k = result ? min(max(age / 0.3, 0), 1) : 0
            let opacity: Double = result ? 0.45 * (1 - min(max(age / 1.6, 0), 1)) + 0.2
                : phase == .processing ? 0.55 + 0.15 * sin(t * 6)
                : 0.3 + 0.5 * min(max(slow * 1.4, 0), 1)
            ZStack {
                if k < 1 { HUDCapsule().fill(HUDLight.conic(angle)) }
                if result {
                    HUDCapsule().fill(HUDLight.color(phase == .success ? HUDLight.green : HUDLight.red, 0.9))
                        .opacity(k)
                }
            }
            .blur(radius: 11)
            .opacity(opacity)
        }
    }
}

/// AI 处理中：说的话上扫过一道彩色流光
fileprivate struct HUDShimmerText: View {
    let text: String
    let font: Font
    let truncation: Text.TruncationMode
    let level: HUDLevelModel
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in
            let t = level.now().truncatingRemainder(dividingBy: 1000)
            let a = -2 + 2 * (t * 0.9 - floor(t * 0.9))        // 流光从左扫到右，约 1.1 秒一趟
            let base = Color(red: 0.92, green: 0.92, blue: 0.96, opacity: 0.62)
            let band = [-t * 0.3, 0.15 - t * 0.3, 0.3 - t * 0.3].map { HUDLight.color(HUDLight.rgb($0)) }
            Text(text)
                .font(font)
                .lineLimit(1)
                .truncationMode(truncation)
                .foregroundStyle(LinearGradient(stops: [
                    .init(color: base, location: 0), .init(color: base, location: 0.38),
                    .init(color: band[0], location: 0.44), .init(color: .white, location: 0.5),
                    .init(color: band[1], location: 0.56), .init(color: band[2], location: 0.6),
                    .init(color: base, location: 0.66), .init(color: base, location: 1),
                ], startPoint: UnitPoint(x: a, y: 0.5), endPoint: UnitPoint(x: a + 3, y: 0.5)))
        }
    }
}

// MARK: - 调试：胶囊截图

extension HUDController {
    /// 离屏渲染胶囊（不开窗口、不碰麦克风）：
    /// - hud-dark.png / hud-light.png：语音输入 / AI 的各个状态
    /// - frames/：两种胶囊各走一遍「说话前 → 说话 → 处理中 → 完成」的逐帧画面（深色、浅色并排，30 帧/秒）
    static func hudSnapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let notes = rasterize(NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"))
        struct Shot {
            var label = ""
            var phase = HUDCardModel.Phase.listening
            var transcript = ""
            var message = ""
            var hint = "按住说话"
            var prominent = false
        }
        func said(_ ai: Bool) -> String { ai ? "帮我改得礼貌一点，再加一句谢谢" : "明天下午三点开会，记得带上周的数据" }
        func done(_ ai: Bool) -> String { ai ? "已改写 · 说「撤销」可恢复" : "已输入" }
        func shots(ai: Bool) -> [Shot] {
            let long = ai ? "帮我把这段话改得礼貌一点，再加一句谢谢，语气轻松一些，别太正式" : "明天下午三点在三楼大会议室开周会，记得带上周的销售数据和下季度的计划"
            return [
                Shot(label: "说话前"),
                Shot(label: "说话中", transcript: said(ai)),
                Shot(label: "说了很长一段", transcript: long),
                Shot(label: "滑开取消", transcript: said(ai), hint: "松开手指取消", prominent: true),
                Shot(label: "处理中", phase: .processing, transcript: said(ai), hint: "正在处理…"),
                Shot(label: "完成", phase: .success, transcript: said(ai), message: done(ai), hint: ""),
                Shot(label: "失败", phase: .failure, transcript: said(ai), message: ai ? "没有完成，再说一次" : "没听清，再说一次", hint: ""),
            ]
        }
        func capsule(ai: Bool, _ s: Shot, level: HUDLevelModel) -> AnyView {
            let model = HUDCardModel()
            model.ai = ai
            model.title = "备忘录"
            model.icon = notes
            model.phase = s.phase
            model.transcript = s.transcript
            model.message = s.message
            model.hint = s.hint
            model.hintProminent = s.prominent
            model.accessory = ai && !model.isResult && s.phase == .listening ? .keyboard : nil
            model.shown = true
            model.active = true
            model.canvasSize = CGSize(width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight)
            (model.cardWidth, model.textWidth) = HUDMetrics.widths(for: model, allowShrink: true)
            return AnyView(HUDCardView(model: model, level: level))
        }
        func write(_ img: CGImage?, _ file: URL) {
            guard let img else { return }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
        }

        MainActor.assumeIsolated {
            // 各个状态
            for dark in [true, false] {
                let sheet = HStack(alignment: .top, spacing: 40) {
                    ForEach([false, true], id: \.self) { ai in
                        VStack(alignment: .leading, spacing: 26) {
                            Text(ai ? "双指 · AI" : "单指 · 语音输入")
                                .font(.system(size: 13, weight: .semibold))
                            ForEach(Array(shots(ai: ai).enumerated()), id: \.offset) { _, s in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(s.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    capsule(ai: ai, s, level: {
                                        let level = HUDLevelModel()
                                        let t: CFTimeInterval = s.phase == .processing ? 1000.53 : 1000   // 处理中这一帧流光正扫到字中间
                                        level.simulate(at: t, speech: s.phase == .listening && !s.transcript.isEmpty ? (t - 5)...(t + 1) : nil,
                                                       phaseAge: s.phase == .processing ? 0.4 : 0.6, rimAngle: 30)
                                        return level
                                    }())
                                }
                            }
                        }
                        .frame(width: HUDMetrics.maxWidth, alignment: .leading)
                    }
                }
                .padding(48)
                .background(HUDSnapshotBackdrop(dark: dark))
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 2
                write(renderer.cgImage, dir.appendingPathComponent("hud-\(dark ? "dark" : "light").png"))
            }

            // 逐帧：说话前 → 说话（字一个个出来）→ 处理中 → 完成
            let frames = dir.appendingPathComponent("frames", isDirectory: true)
            try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            let fps = 30.0, speakAt = 0.9, releaseAt = 3.6, resultAt = 4.5, end = 6.0, t0 = 1000.0
            let panel = CGSize(width: HUDMetrics.maxWidth + 88, height: 236)
            let backdrops = [true, false].map { dark -> CGImage? in
                let r = ImageRenderer(content: HUDSnapshotBackdrop(dark: dark).frame(width: panel.width, height: panel.height).clipped())
                r.scale = 2
                return r.cgImage
            }
            for i in 0..<Int(end * fps) {
                let u = Double(i) / fps
                let phase: HUDCardModel.Phase = u < releaseAt ? .listening : u < resultAt ? .processing : .success
                let phaseStart = phase == .listening ? 0 : phase == .processing ? releaseAt : resultAt
                let angle = -40 + 90 * min(u, releaseAt) + 300 * min(max(u - releaseAt, 0), resultAt - releaseAt) + 90 * max(0, u - resultAt)
                let k = min(max((u - speakAt - 0.15) / (releaseAt - 0.3 - speakAt - 0.15), 0), 1)
                func shot(_ ai: Bool) -> Shot {
                    let text = said(ai)
                    return Shot(phase: phase, transcript: String(text.prefix(Int(ceil(k * Double(text.count))))),
                                message: done(ai), hint: phase == .processing ? "正在处理…" : "按住说话")
                }
                func level() -> HUDLevelModel {
                    let level = HUDLevelModel()
                    level.simulate(at: t0 + u, speech: (t0 + speakAt + 0.1)...(t0 + releaseAt - 0.15), phaseAge: u - phaseStart, rimAngle: angle)
                    return level
                }
                let frame = HStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { side in
                        VStack(alignment: .leading, spacing: 38) {
                            ForEach([false, true], id: \.self) { ai in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(ai ? "双指 · AI" : "单指 · 语音输入")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    capsule(ai: ai, shot(ai), level: level())
                                }
                            }
                        }
                        .padding(.horizontal, 44)
                        .frame(width: panel.width, height: panel.height, alignment: .leading)
                        .background { backdrops[side].map { Image(decorative: $0, scale: 2) } }
                        .environment(\.colorScheme, side == 0 ? .dark : .light)
                    }
                }
                let renderer = ImageRenderer(content: frame)
                renderer.scale = 2
                write(renderer.cgImage, frames.appendingPathComponent(String(format: "f-%04d.png", i)))
            }
        }
    }
}

/// 截图背景：像桌面一样带几团柔和的色块，好看出投影和柔光
fileprivate struct HUDSnapshotBackdrop: View {
    let dark: Bool

    var body: some View {
        ZStack {
            dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.93, green: 0.93, blue: 0.95)
            Circle().fill(Color(red: 0.24, green: 0.53, blue: 1).opacity(dark ? 0.22 : 0.16))
                .frame(width: 520, height: 520).blur(radius: 90).offset(x: -380, y: -260)
            Circle().fill(Color(red: 0.96, green: 0.48, blue: 0.85).opacity(dark ? 0.16 : 0.12))
                .frame(width: 460, height: 460).blur(radius: 90).offset(x: 420, y: 240)
            Circle().fill(Color(red: 1, green: 0.64, blue: 0.3).opacity(0.1))
                .frame(width: 380, height: 380).blur(radius: 80).offset(x: 360, y: -300)
        }
    }
}
