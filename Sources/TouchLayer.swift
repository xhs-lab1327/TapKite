// TouchLayer.swift — 触控层：接住随航（Sidecar）直接触摸，同时对鼠标与普通触摸保持透明
//
// 实测结论（macOS 27 + iPad 随航，见 Tests/TouchLab）：
//  · 随航触摸只投递给「被命中窗口」里视图上的手势识别器；全局事件监听完全看不到。
//    → 必须用自己的窗口盖在桌面和标题栏上才能接住触摸。
//  · ignoresMouseEvents = true 或 alpha = 0 的窗口收不到触摸；alpha ≥ 0.01 可以。
//    → 触控层用几乎透明的填充，并且平时「接收鼠标」。
//  · 触摸不会移动鼠标指针；真鼠标/触控板会产生全局事件。
//    → 一旦检测到真指针活动，所有触控层立即切到穿透（ignoresMouseEvents=true + CATransaction.flush()，0ms 生效），
//      指针静止约 1.5s 后恢复接收触摸。
//  · 在全局 tap 回调里切穿透来不及影响当前事件（目标窗口已决定）。
//    → 偶发的「指针静止状态下直接点击」会落在触控层上，由触控层转发：切穿透后重发同一事件。
//  · NSWindow.order(.above, relativeTo:) 可以把面板插到其他应用窗口正上方。
//    → 标题栏触控条紧贴目标窗口之上，被其他窗口遮住的部分自然也被遮住。
//
// 这个文件：启停、被动的指针监听、认出来的手势怎么办。别的分在：TouchSurfaces（铺在屏幕上的窗口）、TouchRecognizer / TouchHub（数手指、
// 认手势）、TouchGestureRules（多久、多远算什么，纯计算）、TouchScroll（滚动和捏合）、ContentDrag（内容区长按）、
// PointerPressMonitor（笔 / 触控板 / 鼠标的按住）、HeaderWindows（扫描窗口）、CursorHider（藏指针）。
import Cocoa

// MARK: - 触控层控制器

protocol TouchLayerDelegate: AnyObject {
    func touchLayerLongPressBegan(at point: CGPoint, context: VoiceContext)
    /// AI 手势（双指长按 / 点一下再长按）
    func touchLayerAIBegan(at point: CGPoint)
    func touchLayerLongPressEnded(at point: CGPoint)
    func touchLayerLongPressCancelled()
    func touchLayerSwipe(_ direction: SwipeDirection, fingers: Int)
}

/// 一次按下 / 触摸多半要成为长按时，它会是哪一种（上层据此提前准备：看是不是输入框、先开麦克风）
enum PressIntent: Equatable {
    /// 桌面 / 标题栏：说指令
    case command
    /// 窗口内容区：是输入框就语音输入
    case text
    /// AI 手势
    case ai
    /// 全屏层上的一指触摸：落在标题栏还是内容区，长按成立时才看
    case any
}

final class TouchLayer {
    static let shared = TouchLayer()

    /// 铺在屏幕上的那些透明窗口
    private(set) var surfaces: TouchSurfaces!
    /// 笔 / 触控板 / 鼠标的按住
    private(set) var pointer: PointerPressMonitor!
    /// 全屏层上的滚动和捏合
    private(set) var scroll: TouchScroll!
    /// 手指在窗口内容区长按之后的拖拽 / 右键
    private(set) var content: ContentDrag!
    private let mover = WindowMover()
    init() {
        surfaces = TouchSurfaces(layer: self)
        pointer = PointerPressMonitor(layer: self)
        scroll = TouchScroll(layer: self)
        content = ContentDrag(layer: self)
    }

    weak var delegate: TouchLayerDelegate?
    var hasGlobalAccess: () -> Bool = { AX.isTrusted }
    var onAccessRevoked: ((Bool) -> Void)?

    /// 一次按下 / 触摸停了 intentDelay 还按着没动：多半要成为长按（离长按成立还有一段）。上层趁这一段先准备
    var onPressIntent: ((CGPoint, PressIntent) -> Void)?
    /// 按下之后多久算「多半要成为长按」：普通点按（一百来毫秒）不算，又给长按成立前留出一段准备的时间
    static func intentDelay(longPress: TimeInterval) -> TimeInterval { TouchRules.intentDelay(longPress: longPress) }
    /// 触摸那边报过「多半要成为长按」、还没有下文：到这个时刻为止算还在等（长按成立后看 touchActive）
    private var touchIntentUntil: TimeInterval = 0
    /// 还有一次按下 / 触摸在等着成为长按，或者已经成了长按还没松手（上层据此知道提前准备的东西还要不要留着）
    var pressInFlight: Bool {
        if pointer.inFlight { return true }
        return touchActive || ProcessInfo.processInfo.systemUptime < touchIntentUntil
    }

    func touchPressIntent(at p: CGPoint, surface: TouchSurface?, ai: Bool) {
        guard running, Settings.shared.enabled, let surface else { return }
        let s = Settings.shared
        // 长按成立后最多再等一会儿（看是不是输入框）就有下文
        touchIntentUntil = ProcessInfo.processInfo.systemUptime + s.longPressDuration + 0.4
        onPressIntent?(p, ai ? .ai : surface.isOverlay ? .any : .command)
    }

    func touchIntentOver() { touchIntentUntil = 0 }

    var desktopSurfaces: [CGDirectDisplayID: TouchSurface] { surfaces.desktopSurfaces }
    var headerSurfaces: [CGWindowID: TouchSurface] { surfaces.headerSurfaces }
    var overlaySurfaces: [CGDirectDisplayID: TouchSurface] { surfaces.overlaySurfaces }
    /// 滚动 / 捏合结束后全屏层再让开多久（让接下来的滑动原生直达应用）。现在不让开（0）：
    /// 随航的触摸只交给手指下那一个窗口，让开期间本工具完全看不见触摸——三指滑动漏给应用（浏览器当成缩放、随航当成撤销），
    /// 长按说话也落空，用户只觉得「时灵时不灵」。和本工具相关的手势都要自己接住；滚动本来就由本工具按触控板格式经窗口系统投递
    var overlayNativeWindow: TimeInterval = 0

    /// 模拟的操作（滚动、捏合、拖拽、按住、右键、点回输入框）收尾后尽快恢复接收触摸，不等 checkRearm 的 0.35s。
    /// 不恢复的话这段时间手指直接落到下面的应用 / 卡片上，本工具收不到：拖完卡片马上再拖、说完话马上点都没反应（实测一两秒）
    func rearmSoonAfterGesture() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, !self.scroll.scrolling, !self.scroll.pinching, !self.touchActive,
                  self.ownHold == nil, self.content.hold == nil, self.dragWindow == nil,
                  ProcessInfo.processInfo.systemUptime - self.lastPointerActivity > 0.3 else { return }
            self.surfaces.setArmed(true)
        }
    }

    private(set) var running = false
    private var stopping = false
    private var recoveringTap = false
    /// 真鼠标落在触控层上、按下已转发给下层应用的键（它的抬起必须跟着转发）
    var forwardedDownButtons = Set<Int64>()
    var lastPointerActivity: TimeInterval = 0
    var touchActive = false          // 有触摸会话（长按/拖动）在进行
    private var rearmTimer: Timer?
    private var pollTimer: Timer?
    private var tap: CFMachPort?
    private var lastCursor = CGPoint(x: -1, y: -1)
    private var observers: [NSObjectProtocol] = []

    // 长按状态
    var longPressSurface: TouchSurface?
    private var longPressStart: CGPoint = .zero
    // 标题栏拖动窗口
    var dragWindow: (info: HeaderWindowInfo, start: CGPoint, origin: CGPoint)?
    // 轻点计数（双击）
    var lastTap: (time: TimeInterval, point: CGPoint, count: Int)?

    private(set) var touchInProgress = false
    var touchSince: TimeInterval = 0
    private var lastTouchEnd: TimeInterval = 0
    private var lastTouchEvent: TimeInterval = 0
    private var pendingSwipe: (dir: SwipeDirection, fingers: Int)?
    func touchSequenceBegan() {
        if !touchInProgress { touchInProgress = true; touchSince = ProcessInfo.processInfo.systemUptime }
        scroll.stopMomentum()   // 惯性滑动中碰屏幕：像触控板一样停住
        CursorHider.hide()
    }
    func touchSequenceEnded() {
        touchInProgress = false
        lastTouchEnd = ProcessInfo.processInfo.systemUptime
        firePendingSwipe()
    }
    func touchHeartbeat() { lastTouchEvent = ProcessInfo.processInfo.systemUptime }

    func swipeDetected(_ d: SwipeDirection, fingers: Int) {
        guard pendingSwipe == nil else { return }
        pendingSwipe = (d, fingers)
    }

    /// 浮窗上的多指滑动（见 TouchHub）：手指全部抬起时执行；触控层还有触摸时等它结束再执行
    func firePendingSwipeIfIdle() {
        if !touchInProgress { firePendingSwipe() }
    }

    private func firePendingSwipe() {
        guard let p = pendingSwipe else { return }
        pendingSwipe = nil
        swipe(p.dir, fingers: p.fingers, surface: nil)
    }

    /// 触摸序列丢失（系统把仍按着的触摸交给了调度中心等，识别器收不到抬起/取消）→ 重建所有触控层
    private func healIfTouchLost(now: TimeInterval) {
        guard touchInProgress, !touchActive, now - lastTouchEvent > 4 else { return }
        Log.info("触摸序列丢失（\(Int(now - lastTouchEvent))s 无更新），重建触控层")
        touchInProgress = false
        resetTouchState()
        if scroll.scrolling { scroll.overlayScrollEnd() }
        firePendingSwipe()
        rebuildAllSurfaces()
    }

    /// 重建全部触控窗口（新窗口 + 新识别器，清掉 AppKit 里可能卡住的手势状态）
    func rebuildAllSurfaces() {
        guard running else { return }
        surfaces.rebuildAll()
    }

    /// 会话结束时复位（防止丢失抬起事件后状态卡死）
    func resetTouchState() {
        touchActive = false
        longPressSurface = nil
        dragWindow = nil
        overlayPanAsDrag = false
        releaseOwnHold()
        if ownCardDrag { ownCardDrag = false; AnswerPanel.shared.touchDragEnded() }
        if ownButtonHold { ownButtonHold = false; AnswerPanel.shared.touchHoldEnded(at: currentCursor()) }
        if let h = content.hold {
            content.hold = nil
            if h.dragging { EventSynth.post(.leftMouseUp, at: h.last) }
        }
        // 会话已经结束（超时、输入法自己收了…）：手指还搭在触控板上的那次按住不用等抬手了，之后的点按照常交给应用
        pointer.endFingerHold()
    }

    /// 指针静止多久后恢复接收触摸
    var rearmDelay: TimeInterval = 1.5

    // MARK: 启停

    func start() {
        guard !running, !stopping, !recoveringTap, hasGlobalAccess() else { return }
        // 从系统设置切回时，先让开刚刚授予权限的点击。静止后由原有定时器恢复接收。
        surfaces.armed = false
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        surfaces.generation &+= 1
        running = true
        FloatingTouchReporter.sink = TouchHub.shared
        MainThreadWatch.shared.start()
        surfaces.rebuildDesktopSurfaces()
        installPointerMonitor()
        syncPointerLongPress()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.surfaces.pollHeaders() }
        rearmTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkRearm() }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.surfaces.pollHeaders(force: true)
            CursorHider.reassert()
        })
        observers.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.surfaces.pollHeaders(force: true)
            CursorHider.reassert()   // 切桌面后系统也可能把指针显示出来
        })
        // 睡眠唤醒后触控板框架可能不再回调：重新找一遍触控板
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { TrackpadContacts.shared.rescan() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.surfaces.rebuildDesktopSurfaces() })
        surfaces.pollHeaders(force: true)
        Log.info("触控层已启动：桌面 \(desktopSurfaces.count) 块")
    }

    func stop(accessRevoked: Bool = false) {
        guard running else { return }
        stopping = true
        defer { stopping = false }
        running = false
        let holdingCard = ownButtonHold || ownHold != nil
        surfaces.tearDown()
        TouchHub.shared.reset()
        touchInProgress = false
        pendingSwipe = nil
        pollTimer?.invalidate(); rearmTimer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        tap = nil
        if accessRevoked {
            pointer.accessRevoked()
            if (ownHold != nil || content.hold != nil) && !CGPreflightPostEventAccess() {
                ownHold = nil
                content.hold = nil
            }
        }
        syncPointerLongPress()
        scroll.cancelAll()
        surfaces.overlayPassUntil = 0
        lastTap = nil
        pointer.forget()
        mover.cancel()
        forwardedDownButtons.removeAll()
        if accessRevoked { onAccessRevoked?(holdingCard) }
        resetTouchState()
        CursorHider.show()
        Log.info("触控层已停止")
    }

    /// 设置变更后刷新（桌面/标题栏开关）
    func applySettings() {
        guard running else { return }
        surfaces.rebuildDesktopSurfaces()
        surfaces.pollHeaders(force: true)
    }

    // MARK: 指针活动检测（真鼠标/触控板 → 触控层穿透）

    private func installPointerMonitor() {
        guard tap == nil else { return }
        if hasGlobalAccess() {
            var mask: CGEventMask = 0
            let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
                                        .rightMouseDragged, .otherMouseDown, .otherMouseDragged, .scrollWheel]
            for t in types { mask |= (1 << CGEventMask(t.rawValue)) }
            mask |= (1 << 29)  // 触控板手势（手指放上触控板即产生）
            let cb: CGEventTapCallBack = { _, type, ev, refcon in
                let me = Unmanaged<TouchLayer>.fromOpaque(refcon!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    me.recoverPointerTap(active: false)
                    return Unmanaged.passUnretained(ev)
                }
                me.pointer.noteObservedMouse(type, ev)   // 含合成事件：按投递顺序记下每个键最后是按下还是抬起
                if !EventSynth.isSynthetic(ev) {
                    if CursorHider.isHidden {
                        let src = ev.getIntegerValueField(.eventSourceUnixProcessID)
                        var buf = [CChar](repeating: 0, count: 128)
                        proc_name(pid_t(src), &buf, 128)
                        CursorHider.show(reason: "收到真实指针事件 type=\(type.rawValue) 来源进程=\(src)[\(String(cString: buf))] 标记=\(ev.getIntegerValueField(.eventSourceUserData))")
                    }
                    me.pointerActivity()
                }
                return Unmanaged.passUnretained(ev)
            }
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                    eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
            if let t = tap {
                CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
                CGEvent.tapEnable(tap: t, enable: true)
                Log.info("指针监听：全局事件 tap")
                return
            }
        }
        Log.info("指针监听：无全局监听权限，改用指针位置轮询")
    }

    /// 权限授予后可再次调用以升级到全局监听
    func upgradePointerMonitorIfPossible() {
        guard running, !recoveringTap else { return }
        guard hasGlobalAccess() else { stop(accessRevoked: true); return }
        if let tap {
            if !CGEvent.tapIsEnabled(tap: tap) { recoverPointerTap(active: false) }
        } else { installPointerMonitor() }
        guard running else { return }
        if let pressTap = pointer.pressTap {
            if !CGEvent.tapIsEnabled(tap: pressTap) { recoverPointerTap(active: true) }
        } else { syncPointerLongPress() }
    }

    /// 两个事件监听都可能在撤权时被系统停用。回调内只能恢复原端口或同步卸载，
    /// 不在这里重新安装监听，避免与停用回调重入。
    func recoverPointerTap(active: Bool) {
        guard running, !recoveringTap else { return }
        recoveringTap = true
        defer { recoveringTap = false }
        guard hasGlobalAccess() else { stop(accessRevoked: true); return }
        if active {
            pointer.handBack()
        }
        if let port = active ? pointer.pressTap : tap {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    func pointerActivity() {
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        CursorHider.show()
        if surfaces.armed && !touchActive { surfaces.setArmed(false) }
    }

    private func checkRearm() {
        let now = ProcessInfo.processInfo.systemUptime
        // 无全局监听时用指针位置轮询兜底
        if tap == nil {
            let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
            if p != lastCursor {
                if lastCursor.x >= 0 && now - surfaces.lastSyntheticPost > 0.4 { pointerActivity() }
                lastCursor = p
            }
        }
        healIfTouchLost(now: now)
        pointer.checkLostUps(now: now)
        pointer.healStuckButtons(now: now)
        // 指针长按另有按键状态兜底，长时间说话（> 25s）不在这里强制复位
        if (touchActive || touchInProgress) && now - touchSince > (pointer.owning ? 180 : 25) {
            Log.info("触摸状态超时，强制复位")
            touchInProgress = false; resetTouchState()
        }
        scroll.endIfStuck(now: now)
        defer { surfaces.syncOverlayArming() }
        guard !surfaces.armed, !touchActive else { return }
        guard now - lastPointerActivity >= rearmDelay, now - surfaces.lastSyntheticPost >= 0.35 else { return }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) || CGEventSource.buttonState(.combinedSessionState, button: .right) { return }
        surfaces.setArmed(true)
    }

    /// 此刻的指针位置（直接问窗口服务器）。NSEvent.mouseLocation 跟着本应用收到的事件走，
    /// 合成点击落到本工具窗口上后会停在点击处，拿它当「放回原处」的位置，指针就回不去了
    func currentCursor() -> CGPoint {
        CGEvent(source: nil)?.location ?? ScreenGeometry.toCG(NSEvent.mouseLocation)
    }

    // MARK: 真鼠标事件落到了触控层上（指针静止时直接点击）→ 转发

    func forwardRealMouseEvent(_ e: NSEvent) {
        guard let cg = e.cgEvent else { return }
        if EventSynth.isSynthetic(cg) { return }   // 防止循环
        let button = cg.getIntegerValueField(.mouseEventButtonNumber)
        let isDown = e.type == .leftMouseDown || e.type == .rightMouseDown || e.type == .otherMouseDown
        let isUp = e.type == .leftMouseUp || e.type == .rightMouseUp || e.type == .otherMouseUp
        // 按下已经转发给下层应用：它的抬起无论如何都要转发，否则应用一直等抬起
        if isUp, forwardedDownButtons.remove(button) != nil {
            // 正在触摸时不切穿透（会打断这次触摸）；万一补发的抬起没送到，由 healStuckButtons 兜底
            if !touchInProgress {
                lastPointerActivity = ProcessInfo.processInfo.systemUptime
                surfaces.setArmed(false)
                surfaces.waitForPassThrough(at: cg.location)
            }
            EventSynth.repost(cg)
            return
        }
        // 实测：随航长按约 0.7s 时系统会模拟一次右键，并非真鼠标 → 丢弃，绝不能因此切穿透
        if touchInProgress || ProcessInfo.processInfo.systemUptime - lastTouchEnd < 0.6 { return }
        if isDown { forwardedDownButtons.insert(button) }
        lastPointerActivity = ProcessInfo.processInfo.systemUptime
        if e.type == .leftMouseDown || e.type == .rightMouseDown { Log.info("真鼠标点在触控层上 → 转发给下层窗口 \(cg.location)") }
        surfaces.setArmed(false)
        surfaces.waitForPassThrough(at: cg.location)   // 不等穿透生效，重发的事件又落回触控层、被当成合成事件丢掉
        EventSynth.repost(cg)
    }

    // MARK: 指针长按（PointerPressMonitor）：对外的几样

    /// 协调器还在按住说话（会话已经结束的按下，抬手前不再「接着听」）
    var holdSessionActive: (() -> Bool)? {
        get { pointer.holdSessionActive }
        set { pointer.holdSessionActive = newValue }
    }
    var holdReleaseTracked: Bool { pointer.holdReleaseTracked }
    var aiPointerReleased: Bool { pointer.aiPointerReleased }
    func syncPointerLongPress() { pointer.syncPointerLongPress() }
    static func eventAgeMs(_ ev: CGEvent, nowNs: UInt64) -> Double? { PointerPressMonitor.eventAgeMs(ev, nowNs: nowNs) }
    var debugHardwarePid: pid_t {
        get { pointer.debugHardwarePid }
        set { pointer.debugHardwarePid = newValue }
    }

    // 测试用（Tests/PointerPressTests），说明见 PointerPressMonitor
    var testPointerHit: ((CGPoint) -> PointerHit)? {
        get { pointer.testPointerHit }
        set { pointer.testPointerHit = newValue }
    }
    var testButtonsDown: Bool? {
        get { pointer.testButtonsDown }
        set { pointer.testButtonsDown = newValue }
    }
    func testBeginPointerPress() { running = true }
    func testFeedPointer(_ type: CGEventType, _ ev: CGEvent) -> Bool { pointer.testFeedPointer(type, ev) }
    func testWireGate() { pointer.testWireGate() }
    func testFeedGate(_ type: CGEventType, _ ev: CGEvent) -> Bool { pointer.testFeedGate(type, ev) }

    // MARK: 手势回调

    /// 调试：全屏层在 p 处的判断结果（不触发任何操作）
    func debugOverlayHit(at p: CGPoint) -> String {
        guard let w = surfaces.overlayWindow(at: p) else { return "无窗口→桌面" }
        return "\(w.ownerName)#\(w.windowID)\(w.isFullScreenContent ? "（全屏）" : w.fullScreenWindow != nil ? "（全屏标题栏）" : "") 窗口\(Int(w.bounds.minX)),\(Int(w.bounds.minY)) \(Int(w.bounds.width))x\(Int(w.bounds.height)) Header高\(Int(w.headerHeight)) \(w.headerRect.contains(p) ? "命中Header" : "内容区")"
    }

    func tap(at p: CGPoint, surface: TouchSurface?) {
        let now = ProcessInfo.processInfo.systemUptime
        let count = PressRules.tapCount(last: lastTap.map { (now - $0.time, $0.point, $0.count) }, at: p, doubleClick: NSEvent.doubleClickInterval)
        // 正在输入的输入框里：单指双击 = 回车（第一下照常点击定位光标，第二下发送回车）
        let inFocusedField = surface?.isOverlay == true && Settings.shared.doubleTapEnter
            && workspaceHit?(p) != true
            && (FocusTracker.shared.current?.frame.insetBy(dx: -10, dy: -10).contains(p) ?? false)
        if inFocusedField, count == 2 {
            lastTap = nil
            Log.info("输入框内双击 → 回车")
            NSSound(named: "Tink")?.play()
            SystemActions.sendChord(keyCode: 36, flags: [])
            return
        }
        lastTap = (now, p, count)
        let cursor = currentCursor()
        surfaces.passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.leftMouseDown, at: p, clickState: Int64(count))
        EventSynth.post(.leftMouseUp, at: p, clickState: Int64(count))
        // 把 Mac 指针放回原处（触摸不应搬走鼠标）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        // 轻点后尽快恢复接收：接住双击的第二下，以及紧接着的三指手势。
        // 桌面层、标题栏触控条也一样：之前只有全屏层这样，点在桌面层上时要过 0.35s 以上才恢复，
        // 第二下落空（直接到了访达桌面上），双击文件夹打不开
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, ProcessInfo.processInfo.systemUptime - self.lastPointerActivity > 0.3 else { return }
            self.surfaces.setArmed(true)
        }
    }

    /// 在某点模拟一次左键单击（用于先聚焦输入框）
    func forwardClick(at p: CGPoint) {
        let cursor = currentCursor()
        surfaces.passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.leftMouseDown, at: p)
        EventSynth.post(.leftMouseUp, at: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        rearmSoonAfterGesture()
    }

    /// 全屏层上这次一指拖动按标题栏 / 桌面的方式处理（拖窗口、鼠标拖拽），不当滚动
    private var overlayPanAsDrag = false

    // MARK: 本工具浮窗在全屏层下面：落在上面的手势转成鼠标操作交给它们
    // 回答卡片、麦克风按钮放在全屏层下面（三指有手指落在它们上面也能凑齐，见 AnswerWindow 的层级说明），
    // 全屏层接住落在它们上面的触摸：轻点 → 点击（tap 照常），正文上滑动 → 滚动，卡片顶部滑动 → 拖动卡片，
    // 长按 → 按住鼠标（「按住说话」按钮），按住后拖动 → 拖选文字

    /// 主窗口内的长按（包括按住练习和预览）只能交给窗口本身。
    /// 指针路径已有 PointerHit.classify 的本进程过滤，随航的全屏触控层在此单独判断。
    var workspaceHit: ((CGPoint) -> Bool)?
    private enum OwnHit { case cardHeader, cardBody, micButton, workspace }

    private func ownWindowHit(at p: CGPoint) -> OwnHit? {
        if let onHeader = AnswerPanel.shared.cardHit(at: p) { return onHeader ? .cardHeader : .cardBody }
        if let f = MicBubble.shared.frameCG, f.contains(p) { return .micButton }
        if workspaceHit?(p) == true { return .workspace }
        return nil
    }

    /// 长按在本工具浮窗上：鼠标按着，记最后位置
    private var ownHold: CGPoint?
    /// 正在拖卡片（全屏层直接挪卡片窗口）
    private var ownCardDrag = false
    /// 正在按住卡片上的按钮（全屏层直接驱动按钮的按住 / 松手）
    private var ownButtonHold = false

    private func releaseOwnHold(at p: CGPoint? = nil) {
        guard let h = ownHold else { return }
        ownHold = nil
        surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseUp, at: p ?? h)
        CursorHider.markMayBeRevealed()
        rearmSoonAfterGesture()
    }

    func panBegan(at p: CGPoint, surface: TouchSurface?) {
        if surface?.isOverlay == true, let own = ownWindowHit(at: p) {
            if own == .cardHeader {
                if AnswerPanel.shared.touchDragBegan(at: p) {
                    ownCardDrag = true
                    touchActive = true
                    Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在回答卡片顶部 → 拖动卡片")
                }
            } else {
                scroll.overlayScrollBegin(at: p)   // 卡片正文 / 麦克风按钮：滚动（卡片正文跟着滚）
            }
            return
        }
        if surface?.isOverlay == true {
            // 同一个拖动手势，不该因为手指落在全屏层还是标题栏 / 桌面层上而效果不同（那由全屏层此刻有没有让开决定，用户看不出来）：
            // 按手指下面是什么来定——标题栏拖窗口、桌面拖图标 / 框选，窗口内容才滚动
            // 只认普通窗口的标题栏（直接用 AX 挪窗口，不发鼠标事件）。全屏窗口的标题栏不碰：
            // 模拟鼠标拖它会触发系统的「拖动全屏窗口」，系统当场取消这次触摸，之后好几分钟随航的触摸都到不了本工具（实测）
            if let info = surfaces.overlayWindow(at: p), info.headerRect.contains(p), info.fullScreenWindow == nil, !info.isFullScreenContent {
                overlayPanAsDrag = true
                touchActive = true
                dragWindow = (info, p, info.bounds.origin)
                Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在\(info.ownerName)的标题栏上 → 拖窗口")
                return
            }
            if surfaces.isDesktop(at: p) || surfaces.finderItem(at: p) {
                overlayPanAsDrag = true
                touchActive = true
                surfaces.passThroughForSynthetic(at: p)
                EventSynth.post(.leftMouseDown, at: p)
                Log.info("全屏层一指拖动 (\(Int(p.x)),\(Int(p.y))) 在\(surfaces.isDesktop(at: p) ? "桌面" : "访达的图标")上 → 鼠标拖拽")
                return
            }
            scroll.overlayScrollBegin(at: p)
            return
        }
        touchActive = true
        // 全屏窗口的标题栏不能挪：和桌面一样转成鼠标拖拽，往下拖由系统退出全屏
        if let info = surfaces.header(of: surface), info.fullScreenWindow == nil {
            // 标题栏拖动：直接用 AX 移动窗口，不依赖合成事件
            dragWindow = (info, p, info.bounds.origin)
            return
        }
        // 桌面：转成鼠标拖拽（框选 / 拖动图标）
        surfaces.passThroughForSynthetic(at: p)
        EventSynth.post(.leftMouseDown, at: p)
    }

    func panMoved(to p: CGPoint, surface: TouchSurface?) {
        if ownCardDrag { AnswerPanel.shared.touchDragMoved(to: p); return }
        if surface?.isOverlay == true, !overlayPanAsDrag { scroll.overlayScroll(centroid: p); return }
        if let dw = dragWindow {
            let origin = CGPoint(x: dw.origin.x + p.x - dw.start.x, y: dw.origin.y + p.y - dw.start.y)
            var info = dw.info
            info.bounds.origin = origin
            surfaces.follow(info)
            mover.move(info, to: origin)
            return
        }
        surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseDragged, at: p)
    }

    func panEnded(at p: CGPoint, surface: TouchSurface?) {
        if ownCardDrag {
            ownCardDrag = false
            touchActive = false
            AnswerPanel.shared.touchDragMoved(to: p)
            AnswerPanel.shared.touchDragEnded()
            return
        }
        if surface?.isOverlay == true {
            if !overlayPanAsDrag { scroll.overlayScrollEnd(); return }
            overlayPanAsDrag = false
        }
        defer { touchActive = false }
        if let dw = dragWindow {
            let origin = CGPoint(x: dw.origin.x + p.x - dw.start.x, y: dw.origin.y + p.y - dw.start.y)
            mover.move(dw.info, to: origin)
            dragWindow = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.surfaces.pollHeaders(force: true) }
            rearmSoonAfterGesture()
            return
        }
        surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseUp, at: p)
        rearmSoonAfterGesture()   // 拖完马上能再拖 / 再点
        // 松手放下时系统会把指针显示出来（实测拖动过程中不露，只在放下那一下露出），放下后不会再藏回去：
        // 紧接着多确认几次隐藏，尽量在它露出来时马上藏回去；下一次触摸时也再确认
        CursorHider.markMayBeRevealed()
        for d in [0.05, 0.12, 0.2, 0.3, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { CursorHider.reassert() } }
    }

    func longPressBegan(at p: CGPoint, surface: TouchSurface?, ai: Bool = false) {
        guard let surface else { return }
        let own = ownWindowHit(at: p)
        if own == .workspace && !surface.isOverlay { return }
        // AI 手势：双指长按，或点一下后马上在附近长按
        let tapHold = Settings.shared.aiGestureTapHold && !ai
            && (lastTap.map { PressRules.isTapHold(since: touchSince - $0.time, from: $0.point, to: p) } ?? false)
        if (ai || tapHold) && own != .workspace {
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            longPressSurface = surface
            longPressStart = p
            lastTap = nil
            Log.info("AI 手势：\(ai ? "双指长按" : "点一下再长按") (\(Int(p.x)),\(Int(p.y)))")
            delegate?.touchLayerAIBegan(at: p)
            return
        }
        if surface.isOverlay, own != nil, AnswerPanel.shared.touchHoldBegan(at: p) {
            ownButtonHold = true
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) 在回答卡片的按钮上 → 按住按钮")
            return
        }
        if surface.isOverlay, own != nil {
            surfaces.passThroughForSynthetic(at: p)
            CGWarpMouseCursorPosition(p)
            EventSynth.post(.leftMouseDown, at: p)
            ownHold = p
            touchActive = true
            touchSince = ProcessInfo.processInfo.systemUptime
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) 在本工具的浮窗上 → 按住鼠标")
            return
        }
        let context: VoiceContext
        if surface.isOverlay {
            // 判断手指下面是什么：最前面包含该点的窗口
            let front = surfaces.overlayWindow(at: p)
            Log.info("全屏长按 (\(Int(p.x)),\(Int(p.y))) → \(debugOverlayHit(at: p))")
            if let info = front {
                if info.headerRect.contains(p), let t = info.target {
                    context = .window(t)
                } else if let handler = overlayContentLongPress, handler(p, { [weak self] isText in
                    guard let self else { return }
                    if isText { self.content.hold = nil } else { self.content.notText() }
                }) {
                    touchActive = true; touchSince = ProcessInfo.processInfo.systemUptime
                    longPressSurface = surface; longPressStart = p
                    content.hold = ContentDrag.Hold(start: p, last: p)
                    return
                } else {
                    // 内容区（不做输入框语音输入时）：长按后拖动 = 拖拽，不动就松手 = 右键
                    touchActive = true; touchSince = ProcessInfo.processInfo.systemUptime
                    content.hold = ContentDrag.Hold(start: p, last: p, notText: true)
                    return
                }
            } else {
                guard Settings.shared.desktopEnabled else { return }
                context = .desktop
            }
        } else if surface.isDesktop {
            guard Settings.shared.desktopEnabled else { return }
            context = .desktop
        } else if let info = surfaces.header(of: surface) {
            context = info.context
        } else { return }
        touchActive = true
        touchSince = ProcessInfo.processInfo.systemUptime
        longPressSurface = surface
        longPressStart = p
        delegate?.touchLayerLongPressBegan(at: p, context: context)
    }

    func longPressMoved(to p: CGPoint, from start: CGPoint, surface: TouchSurface?) {
        if ownButtonHold { AnswerPanel.shared.touchHoldMoved(to: p); return }
        if ownHold != nil {
            ownHold = p
            surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            EventSynth.post(.leftMouseDragged, at: p)
            return
        }
        if content.hold != nil, content.moved(to: p) { return }
        // 长按后手指明显移动：取消语音（可能是想拖动）
        if hypot(p.x - start.x, p.y - start.y) > PressRules.touchCancelReach, longPressSurface != nil {
            longPressSurface = nil
            touchActive = false
            delegate?.touchLayerLongPressCancelled()
        }
    }

    func longPressEnded(at p: CGPoint, surface: TouchSurface?) {
        if ownButtonHold { ownButtonHold = false; touchActive = false; AnswerPanel.shared.touchHoldEnded(at: p); return }
        if ownHold != nil { releaseOwnHold(at: p); touchActive = false; return }
        if let h = content.hold {
            if h.notText || longPressSurface == nil { content.finish(at: p); return }
            // 还在判定是不是输入框就抬手了：两种结果都接住——不是输入框时补右键（ContentDrag.notText），是输入框时语音输入照常结束（下面）
            var e = h; e.ended = true; e.last = p; content.hold = e
        }
        touchActive = false
        guard longPressSurface != nil else { return }
        longPressSurface = nil
        delegate?.touchLayerLongPressEnded(at: p)
    }

    func longPressCancelled(surface: TouchSurface?) {
        if ownButtonHold { ownButtonHold = false; AnswerPanel.shared.touchHoldEnded(at: currentCursor()) }
        releaseOwnHold()
        if let h = content.hold {
            content.hold = nil
            if h.dragging { EventSynth.post(.leftMouseUp, at: h.last) }   // 拖到一半被系统取消：放下，不留按着的键
        }
        touchActive = false
        guard longPressSurface != nil else { return }
        longPressSurface = nil
        delegate?.touchLayerLongPressCancelled()
    }

    /// 双指轻点 = 右键（像触控板）
    func twoFingerTap(at p: CGPoint, surface: TouchSurface?) {
        Log.info("双指轻点 (\(Int(p.x)),\(Int(p.y))) → 右键")
        forwardRightClick(at: p)
    }

    /// 在某点模拟右键
    func forwardRightClick(at p: CGPoint) {
        let cursor = currentCursor()
        surfaces.passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)   // 先瞬移过去：由点击事件带着指针移动，系统会把隐藏的指针显示出来
        EventSynth.post(.rightMouseDown, at: p, button: .right)
        EventSynth.post(.rightMouseUp, at: p, button: .right)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { CGWarpMouseCursorPosition(cursor) }
        rearmSoonAfterGesture()
    }

    /// 任意触控层落指：AI 回答卡片据此判断「点在卡片外 → 收起」
    func touchDown(at p: CGPoint) {
        if AnswerPanel.shared.hasVisibleCard { AnswerPanel.shared.handleOutsideInteraction(at: p) }
    }

    /// 长按落在应用内容区时的处理（例如输入框 → 语音输入）；返回 true 表示已接管，之后回调 done(是否输入框)
    var overlayContentLongPress: ((CGPoint, _ done: @escaping (Bool) -> Void) -> Bool)?
    /// 指针按在内容区的这一下要不要照旧扣住（true = 扣住，应用等抬起后才收到）。平时不扣、直接交给应用；
    /// 输入框里选着字、又按在这个输入框上时要扣：长按选中的字是要说话替换它（或说「删除」），按下交给应用就把选区点没了
    var contentPressNeedsHold: ((CGPoint) -> Bool)?

    /// 捏合缩放一步（快捷键方式，备用）：先激活手指下的应用，再发 ⌘= / ⌘-
    func zoomStep(zoomIn: Bool, at p: CGPoint) {
        if let info = surfaces.overlayWindow(at: p),
           NSWorkspace.shared.frontmostApplication?.processIdentifier != info.pid {
            NSRunningApplication(processIdentifier: info.pid)?.activate()
        }
        Log.info("捏合 → \(zoomIn ? "放大" : "缩小")")
        _ = SystemActions.sendChord(keyCode: zoomIn ? 24 : 27, flags: .maskCommand)
    }

    func swipe(_ d: SwipeDirection, fingers: Int, surface: TouchSurface?) {
        guard Settings.shared.gesturesEnabled else { return }
        delegate?.touchLayerSwipe(d, fingers: fingers)
    }

    // MARK: 诊断

    /// 输出每个普通窗口的扫描细节（AX 角色、Header 高度、顶部子元素、触控条是否紧贴其上）
    func debugDumpWindows() {
        let strips = headerSurfaces.mapValues { $0.windowNumber }
        let myPid = getpid()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
            var prev: Int?
            var lines: [String] = []
            for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
                let n = d[kCGWindowNumber as String] as? Int ?? 0
                defer { prev = n }
                guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != myPid else { continue }
                let owner = d[kCGWindowOwnerName as String] as? String ?? "?"
                let bd = d[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
                let b = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
                let wid = CGWindowID(n)
                var line = "窗口 \(owner)#\(n) \(Int(b.minX)),\(Int(b.minY)) \(Int(b.width))x\(Int(b.height)) 触控条=\(strips[wid].map { prev == $0 ? "紧贴其上✓" : "存在但不在正上方✗(上方是#\(prev ?? 0))" } ?? "无")"
                let app = AX.app(pid)
                if let el = app.elements(kAXWindowsAttribute).first(where: { $0.windowID == wid }) {
                    AXUIElementSetMessagingTimeout(el, 0.3)
                    let af = el.frame ?? .zero
                    let close = el.element(kAXCloseButtonAttribute)?.frame
                    let tops = el.children.compactMap { c -> String? in
                        guard let f = c.frame, f.minY - b.minY < 70 else { return nil }
                        return "\(c.role ?? "?")[\(Int(f.minY - b.minY))~\(Int(f.maxY - b.minY))]"
                    }.prefix(8).joined(separator: " ")
                    line += " | AX \(el.role ?? "?")/\(el.subrole ?? "?") 尺寸\(Int(af.width))x\(Int(af.height)) 关闭钮\(close.map { "y\(Int($0.minY - b.minY))~\(Int($0.maxY - b.minY))" } ?? "无") Header=\(Int(AX.headerHeight(of: el, frame: b))) 顶部子元素: \(tops)"
                } else {
                    line += " | AX 未找到窗口元素"
                }
                lines.append(line)
            }
            Log.info("DEBUG 窗口扫描：\n" + lines.joined(separator: "\n"))
        }
    }

    /// 调试：按真实触摸的顺序模拟一次手指轻点（触摸开始 → 轻点 → 触摸结束），落在全屏层或桌面层上
    func debugTouchTap(at p: CGPoint, onOverlay: Bool) {
        let surface = onOverlay ? overlaySurfaces.values.first : desktopSurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
            self?.tap(at: p, surface: surface)
            self?.touchSequenceEnded()
        }
    }

    /// 调试：模拟一指在全屏层上拖动（全屏层会转成滚动），从 p 拖过 (dx, dy)，约 0.3s
    func debugTouchPan(from p: CGPoint, dx: CGFloat, dy: CGFloat) {
        let surface = overlaySurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        panBegan(at: p, surface: surface)
        for i in 1...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(i)) { [weak self] in
                let q = CGPoint(x: p.x + dx * CGFloat(i) / 10, y: p.y + dy * CGFloat(i) / 10)
                self?.panMoved(to: q, surface: surface)
                if i == 10 { self?.panEnded(at: q, surface: surface); self?.touchSequenceEnded() }
            }
        }
    }

    /// 调试：全屏层在 p（屏幕坐标）处开一个 2r 见方的事件洞；p 为 nil 恢复。同时让全屏层立即接收
    func debugOverlayHole(at p: CGPoint?, r: CGFloat) -> String {
        guard let s = overlaySurfaces.values.first else { return "没有全屏层" }
        let origin = ScreenGeometry.toCG(s.frame).origin
        let hole = p.map { CGRect(x: $0.x - origin.x - r, y: $0.y - origin.y - r, width: 2 * r, height: 2 * r) }
        let ok = setWindowEventShape(s, hole: hole)
        surfaces.overlayPassUntil = 0
        surfaces.setArmed(true)
        for o in overlaySurfaces.values { o.ignoresMouseEvents = false }
        return "设置事件形状\(ok ? "成功" : "失败") 洞=\(hole.map { "\($0)" } ?? "无")"
    }

    /// 调试：模拟在全屏层上长按 p、再拖过 (dx, dy) 后抬手（走内容区长按：输入框判定 → 拖拽 / 右键）
    func debugTouchHold(at p: CGPoint, dx: CGFloat, dy: CGFloat) {
        let surface = overlaySurfaces.values.first
        touchDown(at: p)
        touchSequenceBegan()
        touchHeartbeat()
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration) { [weak self] in
            self?.longPressBegan(at: p, surface: surface)
            for i in 1...12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + 0.04 * Double(i)) {
                    self?.longPressMoved(to: CGPoint(x: p.x + dx * CGFloat(i) / 12, y: p.y + dy * CGFloat(i) / 12), from: p, surface: surface)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + 0.04 * 12 + 0.2) {
                self?.longPressEnded(at: CGPoint(x: p.x + dx, y: p.y + dy), surface: surface)
                self?.touchSequenceEnded()
            }
        }
    }

    var statusSummary: String {
        "桌面层 \(desktopSurfaces.count) · 标题栏 \(headerSurfaces.count)\(overlaySurfaces.isEmpty ? "" : " · 全屏层 \(overlaySurfaces.count)（\(overlaySurfaces.values.contains { !$0.ignoresMouseEvents } ? "接收" : "穿透")）") · \(surfaces.armed ? "接收触摸" : "鼠标穿透中") · 指针监听 \(tap != nil ? "全局" : "轮询")\(pointer.pressTap != nil ? " · 笔/指针长按" : "")"
    }
}
