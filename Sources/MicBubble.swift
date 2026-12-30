// MicBubble.swift — 输入框右侧内缘的小麦克风按钮。不激活、不抢焦点（目标应用的光标保持不动），可触摸（随航）或鼠标点击
// API 只在主线程调用。摆在哪由 MicBubbleLayout（VoiceTypingRules.swift）算
import Cocoa
import QuartzCore

final class MicBubble {
    static let shared = MicBubble()

    /// 主线程：用户点了按钮（触摸轻点或鼠标点击；已去抖）
    var onTap: (() -> Void)?

    /// 按钮直径
    static let diameter = MicBubbleLayout.diameter
    /// 面板边长（= 命中区域；比按钮略大，便于手指点中，也给脉动环留空间）
    static let panelSide: CGFloat = 38
    /// 距控件右内缘
    static let innerInset = MicBubbleLayout.innerInset

    private(set) var isVisible = false
    /// 按钮此刻在屏幕上的位置（CG 坐标），不可见时 nil
    var frameCG: CGRect? { isVisible ? ScreenGeometry.toCG(panel.frame) : nil }
    private(set) var isListening = false
    /// 按钮当前对应的控件
    private(set) var focus: TextFocus?

    private lazy var panel = MicBubblePanel()
    private lazy var view: MicBubbleView = {
        let v = MicBubbleView(frame: NSRect(x: 0, y: 0, width: Self.panelSide, height: Self.panelSide))
        v.bubble = self
        return v
    }()
    private var token = 0
    private var lastTap: TimeInterval = 0
    private var installed = false

    private init() {}

    private func install() {
        guard !installed else { return }
        installed = true
        panel.contentView = view
    }

    /// 可选：启动时调用，提前创建面板，消除第一次出现的创建开销
    func prewarm() {
        install()
        guard !isVisible else { return }
        panel.alphaValue = 0
        panel.setFrame(NSRect(x: -10000, y: -10000, width: Self.panelSide, height: Self.panelSide), display: false)
        panel.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// 显示在输入框右侧内缘（多次调用 = 跟随控件移动）
    func show(for focus: TextFocus) {
        install()
        let screen = ScreenGeometry.screen(for: focus.frame)
        let visible = screen.map { ScreenGeometry.visibleFrameCG($0) } ?? .null
        let b = Self.bubbleFrame(for: focus.frame, screen: visible)
        let m = (Self.panelSide - Self.diameter) / 2
        let target = ScreenGeometry.toNS(b.insetBy(dx: -m, dy: -m))
        // 普通窗口里的输入框：按钮放在第 1 层（全屏触控层之下，三指有一根落在按钮上也能凑齐）；
        // 浮动面板等更高层窗口里的输入框：仍放在它上面一层，免得被挡住
        let lv = focus.windowLevel <= 0 ? 1 : min(focus.windowLevel + 1, NSWindow.Level.screenSaver.rawValue - 1)
        if panel.level.rawValue != lv { panel.level = NSWindow.Level(rawValue: lv) }

        let wasVisible = isVisible
        let sameField = self.focus?.isSameElement(as: focus) ?? false
        self.focus = focus
        token += 1   // 作废进行中的收起
        if panel.frame != target { panel.setFrame(target, display: false) }
        view.setBackingScale(screen?.backingScaleFactor ?? 2)
        isVisible = true
        if !wasVisible || !panel.isVisible {
            view.animateIn()
            panel.orderFrontRegardless()
        } else if !sameField {
            view.pop()
            panel.orderFrontRegardless()
        }
        SpaceGuard.ensureVisible(panel, "麦克风按钮")
        view.updateAccessibility(listening: isListening)
    }

    /// 聆听态：强调色底 + 声波图标 + 脉动环
    func setListening(_ on: Bool) {
        install()
        guard on != isListening else { return }
        isListening = on
        view.setListening(on)
        view.updateAccessibility(listening: on)
    }

    /// 输入电平 0...1（SpeechEngine.onLevel）：外圈光晕随音量起伏
    func update(level: Float) {
        guard isListening, isVisible else { return }
        view.setLevel(level)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        token += 1
        let t = token
        view.animateOut { [weak self] in
            guard let self, self.token == t else { return }
            self.panel.orderOut(nil)
        }
    }

    /// 触摸 / 鼠标点击（去抖：随航可能对同一次轻点同时给出触摸和模拟鼠标）
    fileprivate func handleTap(source: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard isVisible, now - lastTap > 0.45 else { return }
        lastTap = now
        Log.info("[语音输入] 麦克风按钮被点击（\(source)）")
        view.pop()
        onTap?()
    }

    static func bubbleFrame(for fieldFrame: CGRect, screen visible: CGRect) -> CGRect { MicBubbleLayout.bubbleFrame(for: fieldFrame, screen: visible) }
}

/// 按钮面板：无边框、不激活（点它不会抢走目标应用的焦点和光标）、永不成为 key/main
fileprivate final class MicBubblePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: -10000, y: -10000, width: MicBubble.panelSide, height: MicBubble.panelSide),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        // alpha 必须 ≥ 0.01 才能接住随航触摸（实测 0 不行）；0.012 肉眼不可见
        backgroundColor = NSColor(white: 0.5, alpha: 0.012)
        hasShadow = false
        // 全屏触控层(2)之下：理由同回答卡片（三指有一根落在按钮上会凑不齐）；按钮上的轻点由全屏层转成鼠标点击
        level = NSWindow.Level(rawValue: 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        ignoresMouseEvents = false
        becomesKeyOnlyIfNeeded = true
        worksWhenModal = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 按钮视图：Core Animation 绘制；鼠标点击 + 触摸轻点识别
fileprivate final class MicBubbleView: NSView {
    weak var bubble: MicBubble?

    private let container = CALayer()   // 入场 / 退场 / 弹跳
    private let halo = CAShapeLayer()   // 电平光晕
    private let ring = CAShapeLayer()   // 聆听脉动环
    private let button = CALayer()      // 悬停 / 按下缩放
    private let disc = CAShapeLayer()
    private let icon = CALayer()

    private var listening = false
    private var hovering = false
    private var pressed = false
    private var mouseTracking = false
    private var scale: CGFloat = 2
    private var level: CGFloat = 0

    // 触摸状态：触摸进行中及结束后 0.6s 内的鼠标事件视为随航模拟，不当成真点击
    private(set) var touchActive = false
    private var lastTouchEnd: TimeInterval = 0
    var touchSuppressesMouse: Bool { touchActive || ProcessInfo.processInfo.systemUptime - lastTouchEnd < 0.6 }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        let d = MicBubble.diameter
        for l in [halo, ring] as [CAShapeLayer] {
            l.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            l.path = CGPath(ellipseIn: l.bounds, transform: nil)
            l.opacity = 0
        }
        halo.strokeColor = nil
        ring.fillColor = nil
        ring.lineWidth = 1.5
        button.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        disc.frame = button.bounds
        disc.path = CGPath(ellipseIn: disc.bounds.insetBy(dx: 0.25, dy: 0.25), transform: nil)
        disc.shadowPath = disc.path
        disc.lineWidth = 0.5
        disc.shadowOffset = CGSize(width: 0, height: -1)
        disc.shadowRadius = 3
        disc.shadowColor = NSColor.black.cgColor
        icon.contentsGravity = .center
        button.addSublayer(disc)
        button.addSublayer(icon)
        container.addSublayer(halo)
        container.addSublayer(ring)
        container.addSublayer(button)
        layer?.addSublayer(container)
        layoutLayers()
        addGestureRecognizer(MicTapRecognizer(owner: self))
        // 三指滑动有手指落在麦克风按钮上时，并入全屏层那组触摸一起识别（见 TouchHub）
        addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateAccessibility(listening: false)
        applyStyle(animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc private func systemColorsChanged() { applyStyle(animated: false) }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutLayers()
    }

    /// 所有图层以视图中心为锚（缩放动画围绕中心）；首次显示前 layout() 未必已执行，所以 init / 尺寸变化时也调用
    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.bounds = CGRect(origin: .zero, size: bounds.size)
        container.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let c = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        halo.position = c
        ring.position = c
        button.position = c
        icon.position = CGPoint(x: MicBubble.diameter / 2, y: MicBubble.diameter / 2)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle(animated: false)
    }

    func setBackingScale(_ s: CGFloat) {
        guard s != scale else { return }
        scale = s
        applyStyle(animated: false)
    }

    func updateAccessibility(listening: Bool) {
        setAccessibilityLabel(listening ? "结束语音输入" : "语音输入")
    }

    // MARK: 外观

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    private func accentColor() -> NSColor {
        var c = NSColor.systemBlue
        effectiveAppearance.performAsCurrentDrawingAppearance {
            c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        return c
    }

    private func applyStyle(animated: Bool) {
        let dark = isDark
        let accent = accentColor()
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.2) } else { CATransaction.setDisableActions(true) }
        for l in [container, halo, ring, button, disc, icon] { l.contentsScale = scale }
        if listening {
            disc.fillColor = accent.cgColor
            disc.strokeColor = accent.blended(withFraction: 0.25, of: .black)?.cgColor ?? accent.cgColor
            disc.shadowOpacity = dark ? 0.55 : 0.3
        } else {
            disc.fillColor = dark ? NSColor(white: 0.22, alpha: 1).cgColor : NSColor(white: 1, alpha: 1).cgColor
            disc.strokeColor = hovering ? accent.withAlphaComponent(0.7).cgColor
                : (dark ? NSColor(white: 1, alpha: 0.16).cgColor : NSColor(white: 0, alpha: 0.14).cgColor)
            disc.shadowOpacity = dark ? 0.5 : 0.22
        }
        halo.fillColor = accent.withAlphaComponent(dark ? 0.32 : 0.24).cgColor
        ring.strokeColor = accent.withAlphaComponent(0.9).cgColor
        let (name, tint): (String, NSColor) = listening ? ("waveform", .white) : ("mic.fill", accent)
        if let img = Self.symbol(name, color: tint, pointSize: listening ? 12 : 12.5, scale: scale) {
            icon.contents = img.image
            icon.bounds = CGRect(origin: .zero, size: img.size)
        }
        CATransaction.commit()
    }

    private static var symbolCache: [String: (image: CGImage, size: CGSize)] = [:]

    /// SF Symbol 栅格化为 CGImage（颜色已解析，避免图层显示时外观不确定）；按名称 / 颜色 / 缩放缓存
    private static func symbol(_ name: String, color: NSColor, pointSize: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(name)|\(pointSize)|\(scale)|\(Int(rgb.redComponent * 255)),\(Int(rgb.greenComponent * 255)),\(Int(rgb.blueComponent * 255)),\(Int(rgb.alphaComponent * 255))"
        if let hit = symbolCache[key] { return hit }
        guard let made = renderSymbol(name, color: rgb, pointSize: pointSize, scale: scale) else { return nil }
        if symbolCache.count > 32 { symbolCache.removeAll() }
        symbolCache[key] = made
        return made
    }

    private static func renderSymbol(_ name: String, color: NSColor, pointSize: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
        let size = img.size
        let w = max(1, Int(ceil(size.width * scale))), h = max(1, Int(ceil(size.height * scale)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return (cg, size)
    }

    // MARK: 动画

    func animateIn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.removeAnimation(forKey: "out")
        container.opacity = 1
        container.transform = CATransform3DIdentity
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        container.add(fade, forKey: "in-fade")
        if !reduceMotion {
            let s = CASpringAnimation(keyPath: "transform.scale")
            s.fromValue = 0.55
            s.toValue = 1
            s.mass = 1
            s.stiffness = 340
            s.damping = 20
            s.duration = s.settlingDuration
            container.add(s, forKey: "in-scale")
        }
    }

    func animateOut(completion: @escaping () -> Void) {
        let fromOpacity = container.presentation()?.opacity ?? container.opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        CATransaction.setDisableActions(true)
        container.removeAnimation(forKey: "in-fade")
        container.removeAnimation(forKey: "in-scale")
        container.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = 0
        let group = CAAnimationGroup()
        if reduceMotion {
            group.animations = [fade]
        } else {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 1
            s.toValue = 0.7
            group.animations = [fade, s]
        }
        group.duration = 0.14
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        container.add(group, forKey: "out")
        CATransaction.commit()
    }

    /// 轻微弹跳：换到另一个输入框 / 被点击
    func pop() {
        guard !reduceMotion else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 0.84, 1.07, 1]
        a.keyTimes = [0, 0.3, 0.7, 1]
        a.duration = 0.28
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        button.add(a, forKey: "pop")
    }

    func setListening(_ on: Bool) {
        guard on != listening else { return }
        listening = on
        applyStyle(animated: true)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        halo.opacity = on ? 1 : 0
        halo.transform = CATransform3DIdentity
        CATransaction.commit()
        level = 0
        if on && !reduceMotion {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 1
            s.toValue = 1.42
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0.85
            o.toValue = 0
            let g = CAAnimationGroup()
            g.animations = [s, o]
            g.duration = 1.2
            g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(g, forKey: "pulse")
        } else {
            ring.removeAnimation(forKey: "pulse")
        }
    }

    func setLevel(_ raw: Float) {
        // 去掉底噪、放大说话区间（与 HUD 的电平映射一致）
        let target = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
        level += (target - level) * 0.5
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.1)
        let s = 1 + 0.4 * level
        halo.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    private func updateButtonScale() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(pressed ? 0.06 : 0.14)
        let s: CGFloat = pressed ? 0.9 : (hovering && !listening ? 1.07 : 1)
        button.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    func setPressed(_ on: Bool) {
        guard on != pressed else { return }
        pressed = on
        updateButtonScale()
    }

    // MARK: 触摸（由 MicTapRecognizer 驱动）

    func touchBegan() {
        touchActive = true
        setPressed(true)
    }

    func touchEnded() {
        touchActive = false
        lastTouchEnd = ProcessInfo.processInfo.systemUptime
        setPressed(false)
    }

    func touchTapped() { bubble?.handleTap(source: "触摸") }

    // MARK: 鼠标

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard !touchSuppressesMouse else { return }   // 随航触摸期间 AppKit 模拟出的鼠标事件
        mouseTracking = true
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard mouseTracking else { return }
        setPressed(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseTracking else { return }
        mouseTracking = false
        setPressed(false)
        guard !touchSuppressesMouse, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        bubble?.handleTap(source: "鼠标")
    }

    // 随航长按约 0.7s 时系统会模拟一次右键：一律忽略（也不弹菜单）
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !touchActive else { return }
        hovering = true
        applyStyle(animated: true)
        updateButtonScale()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        applyStyle(animated: true)
        updateButtonScale()
    }
}

/// 单指轻点识别：只接随航直接触摸；按下 < 0.4s 且位移 < 10pt 视为点击
fileprivate final class MicTapRecognizer: NSGestureRecognizer {
    private weak var owner: MicBubbleView?
    private var start: CGPoint?
    private var startTime: TimeInterval = 0
    private var moved = false
    private var maxFingers = 0
    private static let maxDuration: TimeInterval = 0.4
    private static let maxMove: CGFloat = 10

    init(owner: MicBubbleView) {
        self.owner = owner
        super.init(target: nil, action: nil)
        allowedTouchTypes = [.direct]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func touchesBegan(with event: NSEvent) {
        guard let v = view else { return }
        maxFingers = max(maxFingers, event.touches(matching: .touching, in: v).count)
        if start == nil, let t = event.touches(matching: .began, in: v).first {
            start = t.location(in: nil)
            startTime = ProcessInfo.processInfo.systemUptime
            moved = false
            owner?.touchBegan()
        }
        if maxFingers > 1 { moved = true; owner?.setPressed(false) }
    }

    override func touchesMoved(with event: NSEvent) {
        guard let v = view, let s = start else { return }
        for t in event.touches(matching: .moved, in: v) {
            let p = t.location(in: nil)
            if hypot(p.x - s.x, p.y - s.y) > Self.maxMove { moved = true; owner?.setPressed(false) }
        }
    }

    override func touchesEnded(with event: NSEvent) {
        guard let v = view else { return }
        guard event.touches(matching: .touching, in: v).isEmpty else { return }   // 还有手指没抬起
        if let s = start, let t = event.touches(matching: .ended, in: v).first {
            let p = t.location(in: nil)
            if hypot(p.x - s.x, p.y - s.y) > Self.maxMove { moved = true }
        }
        let quick = ProcessInfo.processInfo.systemUptime - startTime < Self.maxDuration
        let isTap = start != nil && !moved && maxFingers == 1 && quick
        owner?.touchEnded()
        if isTap {
            state = .ended
            owner?.touchTapped()
        } else {
            state = .failed
        }
        clear()
    }

    override func touchesCancelled(with event: NSEvent) {
        if start != nil { owner?.touchEnded() }
        state = .failed
        clear()
    }

    // 鼠标事件不参与识别（交给视图的 mouseDown/mouseUp）
    override func mouseDown(with event: NSEvent) { if start == nil { state = .failed } }
    override func rightMouseDown(with event: NSEvent) { if start == nil { state = .failed } }

    override func reset() {
        // 被外部复位（手指并入了多指手势，见 TouchHub）：按钮的按下效果也要收回
        if start != nil { owner?.touchEnded() }
        super.reset()
        clear()
    }

    private func clear() {
        start = nil
        moved = false
        maxFingers = 0
    }
}
