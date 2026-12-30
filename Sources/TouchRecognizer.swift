// TouchRecognizer.swift — 触控面板上的手势识别器：数手指、等长按、分滚动 / 捏合 / 滑动，认出来了交给 TouchLayer
// 多少算滑动、滚动、捏合在 TouchRules（TouchGestureRules.swift）
import Cocoa

final class TouchRecognizer: NSGestureRecognizer {
    weak var surface: TouchSurface?

    private var tracks: [NSObject: TouchTrack] = [:]
    /// 落在本工具浮窗上、并入这组触摸的手指（见 TouchHub）
    private var foreign: [NSObject: TouchTrack] = [:]
    /// 这组触摸此刻按着的手指（含浮窗上的）
    private var fingerCount: Int { tracks.count + foreign.count }
    private var primary: NSObject?
    private enum Mode { case idle, pending, longPress, pan, multi }
    private var mode: Mode = .idle {
        // 一指按着等长按的那一段过去了（成了长按 / 拖动 / 多指 / 抬起）：提前准备的那些不用再为它留着
        didSet { if oldValue == .pending, mode != .pending { layer?.touchIntentOver() } }
    }
    private var lpWork: DispatchWorkItem?
    private var swipeFired = false
    private var maxFingers = 0
    private var firstTouchTime: TimeInterval = 0
    private var twoMode: TouchRules.TwoFinger = .undecided
    private var zoomRatio: CGFloat = 1
    private var pinchStarted = false
    private var twoHoldWork: DispatchWorkItem?
    /// 双指轻点（= 右键）的候选：两指的中点。手指移动、变成滚动 / 缩放 / 双指长按、来了第三根时作废
    private var twoTapAt: CGPoint?

    init(surface: TouchSurface) {
        self.surface = surface
        super.init(target: nil, action: nil)
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { fatalError() }

    private var layer: TouchLayer? { surface?.layer_ }
    private var surfaceName: String {
        guard let s = surface else { return "?" }
        if s.isDesktop { return "[桌面]" }
        if s.isOverlay { return "[全屏]" }
        return "[标题栏#\(s.headerWindowID ?? 0)]"
    }

    private func screenPoint(_ t: NSTouch) -> CGPoint {
        guard let w = view?.window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: t.location(in: nil)))
    }

    private func touchSet(_ e: NSEvent, _ phase: NSTouch.Phase) -> Set<NSTouch> {
        guard let v = view else { return [] }
        return e.touches(matching: phase, in: v)
    }

    private var tolerance: CGFloat { CGFloat(Settings.shared.moveTolerance) }

    private func primaryTrack() -> TouchTrack? { primary.flatMap { tracks[$0] } }

    override func touchesBegan(with event: NSEvent) {
        let began = touchSet(event, .began)
        for t in began {
            let p = screenPoint(t)
            tracks[t.identity as! NSObject] = TouchTrack(start: p, current: p)
        }
        maxFingers = max(maxFingers, fingerCount)
        if let first = began.first { layer?.touchDown(at: screenPoint(first)) }
        layer?.touchSequenceBegan()
        layer?.touchHeartbeat()
        Log.info("触摸↓ \(surfaceName) \(tracks.count) 指")

        let starting = mode == .idle
        if mode == .idle, tracks.count == 1, let t = began.first {
            firstTouchTime = ProcessInfo.processInfo.systemUptime
            mode = .pending
            primary = (t.identity as! NSObject)
            swipeFired = false
            let w = DispatchWorkItem { [weak self] in self?.longPressTimerFired() }
            lpWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration, execute: w)
            // 停了一小会儿还按着没动：多半要成为长按，让上层先准备着
            DispatchQueue.main.asyncAfter(deadline: .now() + TouchRules.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
                guard let self, self.mode == .pending, w === self.lpWork, !w.isCancelled, self.tracks.count == 1, let p = self.primaryTrack(),
                      p.moved <= self.tolerance else { return }
                self.layer?.touchPressIntent(at: p.start, surface: self.surface, ai: false)
            }
        } else if fingerCount >= 2 {
            moreFingers()
        }
        // 新的一组触摸：刚落在浮窗上的手指一并算进来（会再走 moreFingers）
        if starting { TouchHub.shared.sequenceBegan(self) }
    }

    /// 手指增加到两根及以上（本视图上的，或并入的浮窗手指）
    private func moreFingers() {
        lpWork?.cancel()
        switch mode {
        case .pending, .idle:
            if mode == .idle { firstTouchTime = ProcessInfo.processInfo.systemUptime }
            mode = .multi
            if fingerCount == 2, foreign.isEmpty {
                scheduleTwoFingerHold()
                let t = Array(tracks.values)
                if t.count == 2 { twoTapAt = TouchRules.center(t[0].start, t[1].start) }
            }
        case .multi where maxFingers >= 3:   // 第三根手指到了：不再是二指滚动 / 捏合 / 双指长按
            twoHoldWork?.cancel()
            twoTapAt = nil
            layer?.scroll.overlayScrollEnd()
            if pinchStarted { pinchStarted = false; layer?.scroll.pinchEnded() }
        case .pan:
            if let p = primaryTrack() { layer?.panEnded(at: p.current, surface: surface) }
            mode = .multi
        case .longPress, .multi: break   // 语音进行中多出的手指忽略
        }
    }

    // MARK: 并入浮窗上的手指（TouchHub）

    /// 浮窗上落下的手指并入这组触摸。语音进行中（长按）不并入：那时按浮窗上的按钮是正常操作
    /// absorbForeign 拒收的原因（写日志用）
    var absorbRefusal: String {
        if mode == .idle { return "已结束" }
        if mode == .longPress { return "长按 / 语音进行中" }
        return String(format: "这组触摸已开始 %.2fs", ProcessInfo.processInfo.systemUptime - firstTouchTime)
    }

    func absorbForeign(_ id: NSObject, start: CGPoint, current: CGPoint) -> Bool {
        guard mode != .idle, mode != .longPress,
              ProcessInfo.processInfo.systemUptime - firstTouchTime < TouchHub.lateJoin else { return false }
        foreign[id] = TouchTrack(start: start, current: current)
        maxFingers = max(maxFingers, fingerCount)
        Log.info("触摸↓ \(surfaceName) 并入浮窗上的 1 指（共 \(fingerCount) 指）")
        moreFingers()
        return true
    }

    func foreignMoved(_ id: NSObject, to p: CGPoint) {
        guard foreign[id] != nil else { return }
        foreign[id]?.current = p
        layer?.touchHeartbeat()
        if mode == .multi { detectSwipe() }
    }

    func foreignEnded(_ id: NSObject) {
        guard foreign[id] != nil else { return }
        if mode == .multi { detectSwipe() }
        foreign[id] = nil
    }

    private func longPressTimerFired() {
        guard mode == .pending, tracks.count == 1, let p = primaryTrack() else { return }
        if p.moved <= tolerance {
            mode = .longPress
            if state == .possible { state = .began }
            layer?.longPressBegan(at: p.start, surface: surface)
        }
    }

    override func touchesMoved(with event: NSEvent) {
        layer?.touchHeartbeat()
        for t in touchSet(event, .moved) {
            let id = t.identity as! NSObject
            if var tr = tracks[id] { tr.current = screenPoint(t); tracks[id] = tr }
        }
        if twoTapAt != nil, tracks.values.contains(where: { $0.moved > tolerance }) {
            twoTapAt = nil
        }
        switch mode {
        case .pending:
            if let p = primaryTrack(), p.moved > tolerance {
                lpWork?.cancel()
                // 三指滑动时第一根手指往往先动：落指后 80ms 内不判定为一指平移
                if ProcessInfo.processInfo.systemUptime - firstTouchTime < 0.05 { break }
                mode = .pan
                layer?.panBegan(at: p.start, surface: surface)
                layer?.panMoved(to: p.current, surface: surface)
            }
        case .pan:
            if let p = primaryTrack() { layer?.panMoved(to: p.current, surface: surface) }
        case .longPress:
            if let p = primaryTrack() {
                if state == .began || state == .changed { state = .changed }
                layer?.longPressMoved(to: p.current, from: p.start, surface: surface)
            }
        case .multi:
            if surface?.isOverlay == true, maxFingers == 2, tracks.count == 2, foreign.isEmpty {
                handleTwoFingers()
            } else {
                detectSwipe()
            }
        case .idle:
            break
        }
    }

    /// 双指按住不动到长按时长 → AI 手势
    private func scheduleTwoFingerHold() {
        twoHoldWork?.cancel()
        guard Settings.shared.aiGestureTwoFinger else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .multi, self.maxFingers == 2, self.tracks.count == 2, self.foreign.isEmpty, self.twoMode == .undecided else { return }
            let still = self.tracks.values.allSatisfy { $0.moved <= self.tolerance * TouchRules.twoHoldSlack }
            guard still else { return }
            let t = Array(self.tracks.values)
            let c = TouchRules.center(t[0].start, t[1].start)
            self.mode = .longPress
            self.twoTapAt = nil
            self.primary = self.tracks.keys.first
            if self.state == .possible { self.state = .began }
            self.layer?.longPressBegan(at: c, surface: self.surface, ai: true)
        }
        twoHoldWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.longPressDuration, execute: w)
        // 两指停了一小会儿没动：多半是 AI 手势，让上层先准备着
        DispatchQueue.main.asyncAfter(deadline: .now() + TouchRules.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
            guard let self, w === self.twoHoldWork, !w.isCancelled, self.mode == .multi, self.maxFingers == 2, self.tracks.count == 2,
                  self.foreign.isEmpty, self.twoMode == .undecided,
                  self.tracks.values.allSatisfy({ $0.moved <= self.tolerance * TouchRules.twoHoldSlack }) else { return }
            let t = Array(self.tracks.values)
            self.layer?.touchPressIntent(at: TouchRules.center(t[0].start, t[1].start), surface: self.surface, ai: true)
        }
    }

    /// 二指：先判定是滚动还是捏合（落指 100ms 内不判定，给第三根手指留时间）
    private func handleTwoFingers() {
        let t = Array(tracks.values)
        guard t.count == 2 else { return }
        let c = TouchRules.center(t[0].current, t[1].current)
        if twoMode == .undecided {
            twoMode = TouchRules.twoFinger(t[0], t[1], elapsed: ProcessInfo.processInfo.systemUptime - firstTouchTime, tolerance: tolerance)
            switch twoMode {
            case .pinch: zoomRatio = 1; twoHoldWork?.cancel()
            case .scroll: twoHoldWork?.cancel()
            case .undecided: return
            }
        }
        switch twoMode {
        case .scroll:
            layer?.scroll.overlayScroll(centroid: c)
        case .pinch:
            let r = TouchRules.pinchRatio(t[0], t[1])
            if zoomRatio == 1 && !pinchStarted { pinchStarted = true; layer?.scroll.pinchBegan(at: c) }
            layer?.scroll.pinchChanged(by: Double(r - zoomRatio), at: c)
            zoomRatio = r
        case .undecided: break
        }
    }

    private func detectSwipe() {
        guard !swipeFired, fingerCount >= 3 else { return }
        // 并入的浮窗手指一起算：三指里有一根落在回答卡片 / 麦克风按钮上也能认出来
        let all = Array(tracks.values) + Array(foreign.values)
        guard let dir = TouchRules.swipe(all) else { return }
        swipeFired = true
        // 不立即执行：调度中心/切换桌面会抢走仍按在屏幕上的触摸，导致识别器卡死。等全部抬手再执行
        layer?.swipeDetected(dir, fingers: all.count)
    }

    override func touchesEnded(with event: NSEvent) {
        let ended = touchSet(event, .ended)
        var lastPrimary: TouchTrack?
        for t in ended {
            let id = t.identity as! NSObject
            if id == primary { lastPrimary = tracks[id] }
            tracks[id] = nil
        }
        if mode == .multi { detectSwipe() }
        guard tracks.isEmpty else { return }
        lpWork?.cancel()
        let p = lastPrimary ?? TouchTrack(start: .zero, current: .zero)
        Log.info("触摸↑ \(surfaceName) 模式=\(mode) 最多 \(maxFingers) 指")
        let flicked = p.moved > tolerance
        switch mode {
        case .pending where flicked:
            layer?.panBegan(at: p.start, surface: surface)
            layer?.panMoved(to: p.current, surface: surface)
            layer?.panEnded(at: p.current, surface: surface)
        case .pending: layer?.tap(at: p.start, surface: surface)
        case .pan: layer?.panEnded(at: p.current, surface: surface)
        case .longPress: layer?.longPressEnded(at: p.current, surface: surface)
        case .multi:
            if surface?.isOverlay == true, maxFingers == 2 { layer?.scroll.overlayScrollEnd() }
            // 双指轻点：0.4s 内抬起、没移动、没变成滚动 / 缩放 → 右键（原来的「长按 = 右键」现在用于拖拽）
            if maxFingers == 2, twoMode == .undecided, let c = twoTapAt,
               ProcessInfo.processInfo.systemUptime - firstTouchTime < TouchRules.twoTapLimit {
                layer?.twoFingerTap(at: c, surface: surface)
            }
        case .idle: break
        }
        state = (state == .began || state == .changed) ? .ended : .failed
        clear()
    }

    override func touchesCancelled(with event: NSEvent) {
        Log.info("触摸✕ \(surfaceName) 被系统取消 模式=\(mode)")
        lpWork?.cancel()
        switch mode {
        case .longPress: layer?.longPressCancelled(surface: surface)
        case .pan: if let p = primaryTrack() { layer?.panEnded(at: p.current, surface: surface) }
        default: break
        }
        state = (state == .began || state == .changed) ? .cancelled : .failed
        clear()
    }

    // 真鼠标事件不参与识别（由 SurfaceView 转发）
    override func mouseDown(with event: NSEvent) { if mode == .idle { state = .failed } }
    override func rightMouseDown(with event: NSEvent) { if mode == .idle { state = .failed } }

    override func reset() {
        super.reset()
        clear()
    }

    private func clear() {
        if mode != .idle || !tracks.isEmpty { layer?.touchSequenceEnded() }
        TouchHub.shared.sequenceEnded(self)
        lpWork?.cancel(); lpWork = nil
        tracks.removeAll(); foreign.removeAll(); primary = nil
        if pinchStarted { layer?.scroll.pinchEnded() }
        twoHoldWork?.cancel(); twoHoldWork = nil
        mode = .idle; swipeFired = false; maxFingers = 0; twoMode = .undecided; pinchStarted = false; zoomRatio = 1; twoTapAt = nil
    }
}
