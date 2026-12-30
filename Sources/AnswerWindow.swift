// AnswerWindow.swift — 卡片的窗口（AnswerWindow）：层级、阴影、按住说话、Esc / ⌘ 快捷键
import Cocoa

/// 鼠标 / 触控板按住不动 = 按住说话的那块（追问输入框）：窗口先压着按下，按住到时长才算；中途松开、拖动了就原样交还（点一下、拖动选字照旧）
protocol MouseHoldProxy: AnyObject {
    func acceptsMouseHold(at windowPoint: NSPoint) -> Bool
    func mouseHoldBegan()
    func mouseHoldMoved(toScreen p: CGPoint)
    func mouseHoldEnded(atScreen p: CGPoint)
}

/// 卡片窗口收到的 Esc / ⌘ 快捷键交给谁
protocol AnswerWindowOwner: AnyObject {
    func handleEscape()
    func handleCopyShortcut()
    func close(animated: Bool)
    /// ⌘W（默认关闭；Agent 对话有没办完的时候收到右上角）
    func handleCloseShortcut()
    /// ⌘V 的图片 / 文件（必须写在协议里：只写在扩展里的话，经 AnswerWindowOwner? 调用时永远走扩展的默认 false）
    func handlePasteShortcut() -> Bool
    /// ⌘⇧P（指一处）/ ⌘⇧S（截一块屏幕）：key 是 "p" / "s"。同样要写在协议里
    func handleCarryShortcut(_ key: String) -> Bool
}

extension AnswerWindowOwner {
    func handleCloseShortcut() { close(animated: true) }
    /// ⌘V：剪贴板里是图片 / 文件时卡片自己收下（返回 true）；否则照常往输入框里粘贴文字
    func handlePasteShortcut() -> Bool { false }
    func handleCarryShortcut(_ key: String) -> Bool { false }
}

final class AnswerWindow: NSPanel {
    weak var owner: AnswerWindowOwner?
    /// 窗口收到点击 / 滚动 / 按键（Agent 对话算「碰了一下」：1 分钟规则从头算）
    var onInteraction: ((NSEvent) -> Void)?

    /// clear = 透明背景、不要窗口阴影（Agent 卡片：一块块玻璃各自画阴影，块之间的缝不接点击）
    init(clear: Bool = false) {
        unconstrained = clear
        super.init(contentRect: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 普通窗口(0)之上、全屏触控层(2)之下：随航把一组几乎同时落下的手指整组交给第一根手指所在的窗口，
        // 卡片压在全屏层上面时，三指滑动有手指落在卡片上就凑不齐（落在另一个窗口上的手指被系统丢掉，实测）。
        // 放在下面后卡片上的触摸都由全屏层接住，再转成鼠标点击 / 滚动 / 拖动交给卡片（见 TouchLayer 的 ownWindowHit）
        level = NSWindow.Level(rawValue: 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        // 随航触摸只投递给 alpha ≥ 0.01 的窗口（与 TouchLayer 实测一致）；0.012 肉眼不可见。
        // 透明的：完全透明的地方点击穿透（块本身不透明，照样接得到）
        backgroundColor = clear ? .clear : NSColor(white: 0.5, alpha: 0.012)
        // 透明的（Agent 卡片的各块）：阴影交给窗口服务器按内容的不透明度算（块里不再画阴影，见 AIGlassBlock.castsShadow），
        // 块外面的像素保持完全透明，点击 / 随航轻点穿透到下面的应用；内容变了要 refreshShadow()
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false               // 拖动由标题栏手势处理（鼠标与触摸都支持）
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true   // 点按钮不抢键盘；点进正文选字 / 追问输入框才成为 key
        worksWhenModal = true
        isExcludedFromWindowsMenu = true
    }

    /// 暂时不接键盘（右上角自己展开的精简卡：没有输入框，也不能把用户正在别处打字的焦点抢过来。
    /// 之前当过 key 的窗口收起再显示时，AppKit 会顺手把它重新设成 key）
    var refusesKey = false
    /// 透明窗口里哪儿画着东西（CG 坐标）：只有那里点得中它，别处的点击被窗口服务器穿到下面的应用。
    /// 指针长按看按下点下面是什么时用（TouchLayer.pointerHit），和全屏层接触摸用的是同一套命中（AnswerPanel.cardHit）。
    /// nil = 整扇窗口都算点中（PointerContentWindow）
    var contentHit: ((CGPoint) -> Bool)?
    override var canBecomeKey: Bool { !refusesKey }
    override var canBecomeMain: Bool { false }

    /// 透明的（Agent 卡片的各块）外圈留了画阴影的透明边，位置由代码按可见区域算好：
    /// 系统默认会把顶边超过菜单栏的窗口整个往下推（右上角那排低了一截、贴顶的卡片和动效落点对不上），这里不让它推
    private let unconstrained: Bool
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        unconstrained ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    private var shadowGen = 0
    private var shadowQueued = false
    /// 内容变了（布局、动画、滚动）：下一轮把阴影按新的内容重算一次（同一轮里叫多次只算一次）；settle > 0 时动画走完再算一次
    func refreshShadow(settle: TimeInterval = 0) {
        if !shadowQueued {
            shadowQueued = true
            DispatchQueue.main.async { [weak self] in
                self?.shadowQueued = false
                self?.invalidateShadow()
            }
        }
        guard settle > 0 else { return }
        shadowGen += 1
        let g = shadowGen
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self, self.shadowGen == g else { return }
            self.invalidateShadow()
        }
    }

    // 按住说话：压着的按下、开始的位置、计时；按住到时长后由这块接管拖动 / 松开
    private var heldDown: NSEvent?
    private weak var holdProxy: MouseHoldProxy?
    private var holdActive = false
    private var holdTimer: Timer?
    static let mouseHoldDelay: TimeInterval = 0.45

    private var replaying = false
    private var holdWatch = 0

    /// 兜底：按住输入框说话时，松手的抬起会被输入法语音条的事件 tap 吞掉（和麦克风按钮上遇到的一样，见 AnswerIconButton.watchRelease），
    /// 这里收不到 leftMouseUp，就一直当你还按着 —— 说完松手不结束、不发送，要再点一下（那一下的抬起到了才结束）。
    /// 按住期间轮询硬件按键：松开了（连续两次）就按松手处理，再给系统补一个抬起
    private func watchHoldRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.holdActive, self.holdWatch == id else { return }
            let at = ScreenGeometry.toCG(NSEvent.mouseLocation)
            if CGEventSource.buttonState(.hidSystemState, button: .left) {
                self.holdProxy?.mouseHoldMoved(toScreen: at)      // 拖动事件也可能被吞：按指针位置判断滑开
                self.watchHoldRelease(id, sawDown: true)
                return
            }
            guard sawDown, upPolls >= 1 else { self.watchHoldRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            Log.diag("按住输入框说话：没收到抬起，按键已松开 → 按松手处理并补一个抬起")
            self.holdActive = false
            self.holdProxy?.mouseHoldEnded(atScreen: at)
            self.holdProxy = nil
            AnswerIconButton.releaseSwallowedMouseUp(until: ProcessInfo.processInfo.systemUptime + 1)
        }
    }

    /// 压着的按下原样交还（松开得早、拖动了）：把这次的事件放回队首，按下从应用那一层重新发一遍
    /// （应用那一层会做「点到输入框就成为 key」，直接交给窗口的话打不了字），后面的事件照常走
    private func releaseHeldDown(requeue next: NSEvent) {
        holdTimer?.invalidate()
        holdTimer = nil
        guard let down = heldDown else { return }
        heldDown = nil
        holdProxy = nil
        NSApp.postEvent(next, atStart: true)
        replaying = true
        NSApp.sendEvent(down)
        replaying = false
    }

    private func screenCG(_ e: NSEvent) -> CGPoint { ScreenGeometry.toCG(convertPoint(toScreen: e.locationInWindow)) }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown, .magnify:
            onInteraction?(event)
        default:
            break
        }
        // 鼠标 / 触控板按住输入框不动 = 按住说话
        if holdActive {
            switch event.type {
            case .leftMouseDragged: holdProxy?.mouseHoldMoved(toScreen: screenCG(event)); return
            case .leftMouseUp:
                holdActive = false
                holdProxy?.mouseHoldEnded(atScreen: screenCG(event))
                holdProxy = nil
                return
            default: break
            }
        } else if let down = heldDown {
            switch event.type {
            case .leftMouseDragged:
                let a = down.locationInWindow, b = event.locationInWindow
                if hypot(b.x - a.x, b.y - a.y) < 6 { return }
                releaseHeldDown(requeue: event)     // 拖动了：选字
                return
            case .leftMouseUp:
                releaseHeldDown(requeue: event)     // 点一下：输入框的跟踪循环会取到这次松开
                return
            default: break
            }
        } else if !replaying, event.type == .leftMouseDown, event.clickCount == 1, let root = contentView,
                  let hit = root.hitTest(event.locationInWindow) {
            var v: NSView? = hit
            while let cur = v, !(cur is MouseHoldProxy) { v = cur.superview }
            if let proxy = v as? MouseHoldProxy, proxy.acceptsMouseHold(at: event.locationInWindow) {
                heldDown = event
                holdProxy = proxy
                // 按下先压着，「点到就成为 key」得趁这次真实按下做：等松开再重发时窗口服务器可能已经不认了
                if !isKeyWindow { makeKey() }
                holdTimer = Timer.scheduledTimer(withTimeInterval: Self.mouseHoldDelay, repeats: false) { [weak self] _ in
                    guard let self, self.heldDown != nil, let p = self.holdProxy else { return }
                    self.heldDown = nil
                    self.holdTimer = nil
                    self.holdActive = true
                    p.mouseHoldBegan()
                    self.holdWatch += 1
                    self.watchHoldRelease(self.holdWatch)
                }
                RunLoop.main.add(holdTimer!, forMode: .common)
                return
            }
        }
        if event.type == .keyDown, let card = owner {
            if event.keyCode == 53 {                       // ESC
                card.handleEscape()
                return
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
                // 菜单栏应用没有「编辑」菜单，标准编辑快捷键要手动派发给第一响应者
                switch ch {
                case "w": card.handleCloseShortcut(); return
                case "c": card.handleCopyShortcut(); return
                case "v":
                    if card.handlePasteShortcut() { return }
                    if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return }
                case "x": if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return }
                case "a": if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return }
                default: break
                }
            }
            // 输入胶囊上的「指一处」「截一块屏幕」（和字条上的快捷键一样）
            if mods == [.command, .shift], let ch = event.charactersIgnoringModifiers?.lowercased(), ch == "p" || ch == "s",
               card.handleCarryShortcut(ch) { return }
        }
        super.sendEvent(event)
    }
}
