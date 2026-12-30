// AnswerIconButton.swift — 卡片上的图标按钮：点按、按住说话、滑开取消
import Cocoa
import QuartzCore

/// 图标按钮：NSClickGestureRecognizer 同时接收鼠标点击与随航触摸点按
final class AnswerIconButton: NSView, NSGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    /// 按住：true = 按住到时长，false = 松开。设置后，点按要等确定不是按住才触发
    var onHold: ((Bool) -> Void)? { didSet { if onHold != nil { installHold() } } }
    /// 设置后支持「滑开取消」：按住后手指滑离按钮再松开，回调它而不是 onHold(false)
    var onHoldCancel: (() -> Void)?
    /// 按住时滑出 / 滑回取消范围（滑出时按钮变成红色 ✕）
    var onHoldOutside: ((Bool) -> Void)?
    var isOn = false { didSet { refresh() } }
    /// 打开时的颜色（图标与浅色底；默认强调色）
    var onColor: NSColor? { didSet { refresh() } }
    /// 常态图标颜色（默认次要文字色）
    var baseTint: NSColor? { didSet { refresh() } }
    /// 变暗且不响应（例如「正在停止…」）
    var dimmed = false { didSet { alphaValue = dimmed ? 0.4 : 1 } }
    /// 实心底色（Agent 卡片输入胶囊右端的 ↑ / ■：白底黑字）；nil = 透明底、悬停时浅色
    var fill: NSColor? { didSet { refresh() } }
    /// 打开时的实心底色（锁定了主会话的锚：白底黑字，和钉住的浅灰底分开）；nil = 打开时用 onColor 的浅色底
    var onFill: NSColor? { didSet { refresh() } }
    /// 自己画的图标（模板图，按 tint 上色；没有对应的 SF Symbol 时用，如锚）；设了就不用 symbol
    var templateImage: NSImage? { didSet { refresh() } }
    /// 图标右边的字（「修改」「重说」）；设了以后图标靠左
    var title: String? {
        didSet {
            titleLabel.stringValue = title ?? ""
            titleLabel.isHidden = title == nil
            needsLayout = true
        }
    }
    /// 带字时想要的宽度
    var preferredWidth: CGFloat {
        guard title != nil else { return bounds.width }
        return ceil(8 + 16 + 4 + titleLabel.intrinsicContentSize.width + 10)
    }

    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var symbol: String
    private var onSymbol: String
    private var pointSize: CGFloat
    private var hovering = false
    private var flashSymbol: String?
    private var flashTint: NSColor?
    private var flashToken = 0
    private let click = NSClickGestureRecognizer()
    private var press: NSPressGestureRecognizer?
    private var holding = false
    private var holdID = 0
    private var holdOutside = false
    /// 离按钮多远算滑开
    private static let holdCancelReach: CGFloat = 40

    init(symbol: String, onSymbol: String? = nil, label: String, pointSize: CGFloat = 12) {
        self.symbol = symbol
        self.onSymbol = onSymbol ?? symbol
        self.pointSize = pointSize
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.buttonSize, height: AnswerMetrics.buttonSize))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        imageView.imageScaling = .scaleNone
        addSubview(imageView)
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.isHidden = true
        addSubview(titleLabel)
        toolTip = label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)

        click.target = self
        click.action = #selector(tapped(_:))
        click.allowedTouchTypes = [.direct]   // 鼠标点击不受此项影响；含 .indirect 会抛异常
        addGestureRecognizer(click)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() {
        super.layout()
        guard title != nil else { imageView.frame = bounds; return }
        imageView.frame = NSRect(x: 8, y: 0, width: 16, height: bounds.height)
        let h = ceil(titleLabel.intrinsicContentSize.height)
        titleLabel.frame = NSRect(x: 8 + 16 + 4, y: (bounds.height - h) / 2, width: max(0, bounds.width - 8 - 16 - 4 - 6), height: h)
    }

    /// 换图标（输入胶囊右端：麦克风 / ↑ / ■）
    func setSymbol(_ name: String, onSymbol: String? = nil, pointSize size: CGFloat? = nil) {
        symbol = name
        self.onSymbol = onSymbol ?? name
        if let size { pointSize = size }
        refresh()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    override func accessibilityPerformPress() -> Bool {
        guard !dimmed else { return false }
        onTap?()
        return true
    }

    @objc private func tapped(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, !dimmed else { return }
        // 轻微按压反馈
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0.45
        a.toValue = 1
        a.duration = 0.2
        layer?.add(a, forKey: "press")
        onTap?()
    }

    private func installHold() {
        guard press == nil else { return }
        let p = NSPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        p.minimumPressDuration = 0.35
        p.allowableMovement = 20   // 笔尖按住时的轻微晃动
        p.allowedTouchTypes = [.direct]
        p.delegate = self
        addGestureRecognizer(p)
        press = p
        click.delegate = self
    }

    // MARK: 全屏层转来的触摸按住（卡片在全屏层下面）。模拟的按住鼠标这里的 NSPressGestureRecognizer 不认（实测），
    // 也不能靠 watchRelease 轮询硬件按键判断松手（模拟事件不改硬件状态）：开始、移动、松手都由全屏层直接告诉按钮

    var supportsTouchHold: Bool { onHold != nil && !dimmed }

    /// 触摸按住时判断「滑开取消」用的范围（长按输入框时是输入框）；nil = 按钮自己
    private weak var holdAnchor: NSView?
    /// 按下那一刻按钮（或长按的输入框）在屏幕上的位置：滑开按它算。按住期间卡片会挪（Agent 还在往下写、
    /// 卡片栏少了一张、录音时输入胶囊变样子），按钮跟着跑开，手指没动松手也被当成滑开、说的话就丢了
    private var holdRect: NSRect?

    private func captureHoldRect() {
        let v = holdAnchor ?? self
        holdRect = v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) }
    }

    func touchHoldBegan(anchor: NSView? = nil) {
        guard supportsTouchHold, !holding else { return }
        holding = true
        holdOutside = false
        holdAnchor = anchor
        captureHoldRect()
        holdID += 1   // 作废可能还在跑的 watchRelease
        onHold?(true)
    }

    func touchHoldMoved(toScreen p: CGPoint) {
        guard holding else { return }
        setHoldOutside(isOutside(screen: ScreenGeometry.toNS(p)))
    }

    func touchHoldEnded(atScreen p: CGPoint) {
        guard holding else { return }
        touchHoldMoved(toScreen: p)
        holdAnchor = nil
        endHold()
    }

    @objc private func pressed(_ g: NSPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard !dimmed else { return }
            holding = true
            holdOutside = false
            holdAnchor = nil
            captureHoldRect()
            holdID += 1
            onHold?(true)
            watchRelease(holdID)
        case .changed:
            updateHoldOutside(g.location(in: self))
        case .ended, .cancelled, .failed:
            guard holding else { return }
            if g.state == .ended { updateHoldOutside(g.location(in: self)) }
            endHold()
        default:
            break
        }
    }

    /// p：自己坐标里的点
    private func updateHoldOutside(_ p: NSPoint) {
        guard let w = window else { return }
        setHoldOutside(isOutside(screen: w.convertPoint(toScreen: convert(p, to: nil))))
    }

    /// 屏幕上的点（NS）离按下时的位置超过 holdCancelReach 才算滑开
    private func isOutside(screen p: NSPoint) -> Bool {
        let r = Self.holdCancelReach
        guard let rect = holdRect else { return false }
        return !rect.insetBy(dx: -r, dy: -r).contains(p)
    }

    private func setHoldOutside(_ out: Bool) {
        guard holding, onHoldCancel != nil else { return }
        guard out != holdOutside else { return }
        holdOutside = out
        refresh()
        onHoldOutside?(out)
    }

    /// 松手：在按钮附近 = 结束（onHold(false)），滑开了 = 取消
    private func endHold() {
        holding = false
        holdRect = nil
        let cancel = holdOutside && onHoldCancel != nil
        holdOutside = false
        refresh()
        if cancel { onHoldCancel?() } else { onHold?(false) }
    }

    /// 兜底：松手的抬起可能被别的应用的事件 tap 吞掉（实测：输入法的语音条开着时），手势收不到结束，
    /// 主线程还一直停在事件追踪模式（普通 Timer 不走）。按住期间轮询硬件按键：松开了就当松手，复位手势，
    /// 给本应用补一个抬起（AppKit 的鼠标追踪还在等它），再给系统补一个（见 releaseSwallowedMouseUp）
    private func watchRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.holding, self.holdID == id else { return }
            if CGEventSource.buttonState(.hidSystemState, button: .left) {
                // 拖动事件也可能被吞：真按键按着时指针跟着走，按指针位置判断滑开（手指触摸不动指针，不能这样判断）
                if let w = self.window { self.updateHoldOutside(self.convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)) }
                self.watchRelease(id, sawDown: true)
                return
            }
            // 没见过按下状态（随航的笔不经硬件状态）就不判断；松开要连续两次才算
            guard sawDown, upPolls >= 1 else { self.watchRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            Log.diag("卡片按钮「\(self.accessibilityLabel() ?? "")」没收到抬起，按键已松开 → 按松手处理并补一个抬起")
            self.endHold()
            for g in [self.click, self.press].compactMap({ $0 }) { g.isEnabled = false; g.isEnabled = true }
            if let w = self.window,
               let up = NSEvent.mouseEvent(with: .leftMouseUp, location: w.convertPoint(fromScreen: NSEvent.mouseLocation), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 0) {
                NSApp.postEvent(up, atStart: false)   // 只进本应用的事件队列，不是全局事件
            }
            Self.releaseSwallowedMouseUp(until: ProcessInfo.processInfo.systemUptime + 1)
        }
    }

    /// 抬起是在系统事件流里被吞的，窗口服务器没看到：它仍当按键按着、这次点击归这张卡片，
    /// 下一次按下会被它丢掉（实测：滑开取消后第一次长按没反应，按下根本到不了卡片，抬起倒能到；
    /// 点一下卡片或再按一次才恢复）。等吞事件的 tap 撤掉（语音条关掉后约 0.1s），在指针当前位置
    /// 补一个真正的抬起让它收尾。期间用户又按下了就不补，免得打断这次按住
    static func releaseSwallowedMouseUp(until deadline: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard !CGEventSource.buttonState(.hidSystemState, button: .left) else {
                Log.diag("补系统抬起：用户已再次按下，不补")
                return
            }
            if !EventSynth.foreignMouseTapOwners().isEmpty, ProcessInfo.processInfo.systemUptime < deadline {
                releaseSwallowedMouseUp(until: deadline)
                return
            }
            Log.diag("卡片按钮的抬起被吞 → 给系统补一个抬起")
            EventSynth.post(.leftMouseUp, at: ScreenGeometry.toCG(NSEvent.mouseLocation))
        }
    }

    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRequireFailureOf other: NSGestureRecognizer) -> Bool {
        g === click && other === press
    }

    /// 临时换一个图标（例如复制成功显示 ✓），1.2s 后恢复
    func flash(symbol: String, tint: NSColor) {
        flashToken += 1
        let t = flashToken
        flashSymbol = symbol
        flashTint = tint
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.flashToken == t else { return }
            self.flashSymbol = nil
            self.flashTint = nil
            self.refresh()
        }
    }

    /// 脉动（例如追问语音进行中的麦克风）
    func setPulsing(_ on: Bool) {
        guard let layer else { return }
        if on {
            guard layer.animation(forKey: "pulse") == nil else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.toValue = 0.35
            a.duration = 0.6
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(a, forKey: "pulse")
        } else {
            layer.removeAnimation(forKey: "pulse")
        }
    }

    private func refresh() {
        let name = holdOutside ? "xmark" : flashSymbol ?? (isOn ? onSymbol : symbol)
        if let t = templateImage, !holdOutside, flashSymbol == nil {
            imageView.image = t
        } else {
            imageView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        }
        let on = onColor ?? .controlAccentColor
        let tint = holdOutside ? .systemRed : flashTint ?? (isOn ? on : (baseTint ?? .secondaryLabelColor))
        imageView.contentTintColor = tint
        titleLabel.textColor = tint
        let bg: NSColor
        if let fill, !isOn {
            bg = hovering ? (fill.blended(withFraction: 0.1, of: .black) ?? fill) : fill
        } else if isOn, let f = onFill {
            bg = hovering ? (f.blended(withFraction: 0.08, of: .black) ?? f) : f
        } else if isOn {
            bg = on.withAlphaComponent(0.18)
        } else if hovering {
            bg = answerDynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.1))
        } else {
            bg = .clear
        }
        layer?.backgroundColor = answerCG(bg)
    }
}

/// 长按落在这类视图里时，按住的是另一个按钮（追问输入框 → 麦克风按钮：长按输入框 = 按住说话）
protocol TouchHoldProxy: AnyObject {
    /// hit：手指下的视图；返回要按住的按钮，以及判断「滑开取消」用的范围
    func touchHoldTarget(for hit: NSView) -> (button: AnswerIconButton, anchor: NSView)?
}
