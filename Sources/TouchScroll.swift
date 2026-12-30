// TouchScroll.swift — 全屏层上的滚动和捏合：把手指的移动转成触控板那样的滚动 / 缩放事件，松手后带惯性
// 滚多快、滑多久的计算在 ScrollMotion、ScrollMomentum（TouchGestureRules.swift）
import Cocoa

final class TouchScroll {
    private unowned let layer: TouchLayer
    init(layer: TouchLayer) { self.layer = layer }

    /// anchor：滚动起点。指针瞬移到这里，滚动事件都在这一点发出——事件位置跟着手指变，指针会被事件带着移动，
    /// 系统随之把隐藏的指针显示出来（实测：手指移动阶段指针露出，惯性阶段位置不变就不露）
    private struct ScrollState { var motion: ScrollMotion; var began: Bool; var cursor: CGPoint; var anchor: CGPoint }
    private var scrollState: ScrollState?
    private var momentumTimer: Timer?

    /// 正在滚动或惯性滑动
    var scrolling: Bool { scrollState != nil }
    var pinching: Bool { pinchCursor != nil }

    /// 滚了一半、很久没有下文（抬起丢了）：强制结束
    func endIfStuck(now: TimeInterval) {
        if let st = scrollState, momentumTimer == nil, now - st.motion.lastTime > 3 {
            Log.info("滚动模拟超时，强制结束")
            overlayScrollEnd()
        }
    }

    /// 触控层停了：不再滑，什么都不补发
    func cancelAll() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumFinish = nil
        momentumHole = nil
        scrollState = nil
        pinchCursor = nil
    }

    // MARK: 全屏层：滚动模拟（一指/二指平移 → 触控板式连续滚动 + 惯性）

    func overlayScrollBegin(at p: CGPoint) {
        stopMomentum()   // 惯性还在滑：停住并收起事件洞
        let cursor = scrollState?.cursor ?? layer.currentCursor()
        layer.surfaces.overlayPassUntil = .greatestFiniteMagnitude          // 滚动期间全屏层保持穿透，滚动事件才能到达应用
        layer.surfaces.passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)                           // 滚动事件发往指针下的窗口
        scrollState = ScrollState(motion: ScrollMotion(last: p, lastTime: ProcessInfo.processInfo.systemUptime), began: false, cursor: cursor, anchor: p)
    }

    func overlayScroll(centroid p: CGPoint) {
        if scrollState == nil { overlayScrollBegin(at: p); return }
        guard var st = scrollState else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let (ix, iy) = st.motion.move(to: p, at: now)
        if ix != 0 || iy != 0 {
            // 内容跟随手指：手指向下（CG y 增大）→ 内容向下
            EventSynth.scroll(dx: ix, dy: iy, at: st.anchor, phase: st.began ? 2 : 1)
            st.began = true
        }
        layer.surfaces.lastSyntheticPost = now
        scrollState = st
    }

    // MARK: 惯性滚动时的事件洞
    // 惯性滚动是一帧帧发出的滚动事件，经窗口系统投给指针下的窗口（直接投给进程实测无效）。
    // 以前惯性期间整个全屏层让开，这段时间（快滑约 1s）本工具看不见触摸；现在只在指针处开一个小洞让滚动事件过去，
    // 其余地方松手 0.25s 后就恢复接收，惯性中再碰屏幕像触控板一样停住惯性

    /// 惯性滚动期间全屏层在这一点（屏幕坐标）开着事件洞
    private var momentumHole: CGPoint?
    /// 惯性收尾（关洞、指针放回、恢复接收）；手指中途碰屏幕时提前执行
    private var momentumFinish: (() -> Void)?

    private func openMomentumHole(at p: CGPoint) -> Bool {
        var ok = false
        for s in layer.surfaces.overlaySurfaces.values {
            let o = ScreenGeometry.toCG(s.frame)
            guard o.contains(p) else { continue }
            ok = setWindowEventShape(s, hole: CGRect(x: p.x - o.minX - 4, y: p.y - o.minY - 4, width: 8, height: 8))
        }
        if ok { momentumHole = p }
        return ok
    }

    private func closeMomentumHole() {
        guard momentumHole != nil else { return }
        momentumHole = nil
        for s in layer.surfaces.overlaySurfaces.values { setWindowEventShape(s, hole: nil) }
    }

    /// 惯性滑动中手指又碰到屏幕：像触控板一样立即停住，这次触摸照常处理
    func stopMomentum() {
        guard let t = momentumTimer else { return }
        t.invalidate(); momentumTimer = nil
        if let p = momentumHole { EventSynth.scroll(dx: 0, dy: 0, at: p, phase: 0, momentum: 3) }
        let f = momentumFinish
        momentumFinish = nil
        f?()
    }

    func overlayScrollEnd() {
        guard let st = scrollState else { return }
        if st.began { EventSynth.scroll(dx: 0, dy: 0, at: st.anchor, phase: 4) }
        var momentum = ScrollMomentum(vx: st.motion.vx, vy: st.motion.vy)
        let p = st.anchor
        let finish = { [weak self] in
            guard let self else { return }
            self.closeMomentumHole()
            CGWarpMouseCursorPosition(st.cursor)
            CursorHider.markMayBeRevealed()   // 实测 Safari 收到滚动事件会把指针显示出来
            self.scrollState = nil
            self.layer.surfaces.overlayPassUntil = ProcessInfo.processInfo.systemUptime + self.layer.overlayNativeWindow
            self.layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            self.layer.rearmSoonAfterGesture()
        }
        guard st.began, momentum.speed > ScrollMomentum.start else { finish(); return }
        momentumFinish = finish
        // 指针、滚动事件、事件洞都在滚动起点；开洞成功就在松手 0.25s 后恢复接收触摸（开不了就照旧整个让开到滑完）
        if openMomentumHole(at: p) {
            layer.surfaces.overlayPassUntil = ProcessInfo.processInfo.systemUptime + 0.24
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, self.momentumTimer != nil,
                      ProcessInfo.processInfo.systemUptime - self.layer.lastPointerActivity > 0.3 else { return }
                self.layer.surfaces.setArmed(true)
            }
        }
        // 惯性：按 60Hz 衰减
        var first = true
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let step = momentum.step() else {
                EventSynth.scroll(dx: 0, dy: 0, at: p, phase: 0, momentum: 3)
                t.invalidate(); self?.momentumTimer = nil
                self?.momentumFinish = nil
                finish()
                return
            }
            EventSynth.scroll(dx: step.dx, dy: step.dy, at: p, phase: 0, momentum: first ? 1 : 2)
            first = false
            self?.layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        }
    }

    // MARK: 全屏层：捏合（原生缩放手势事件）
    private var pinchCursor: CGPoint?
    /// 捏合起点：缩放事件都在这一点发出（位置跟着手指变会带着指针移动，系统随之显示隐藏的指针）
    private var pinchAnchor: CGPoint = .zero

    func pinchBegan(at p: CGPoint) {
        stopMomentum()
        pinchCursor = layer.currentCursor()
        layer.surfaces.overlayPassUntil = .greatestFiniteMagnitude   // 手势事件发往指针下的窗口：期间保持穿透
        layer.surfaces.passThroughForSynthetic(at: p)
        CGWarpMouseCursorPosition(p)
        pinchAnchor = p
        EventSynth.magnify(0, at: p, phase: 1)
        Log.info("捏合开始")
    }

    func pinchChanged(by delta: Double, at p: CGPoint) {
        guard pinchCursor != nil, delta != 0 else { return }
        layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.magnify(delta, at: pinchAnchor, phase: 2)
    }

    func pinchEnded() {
        guard let cursor = pinchCursor else { return }
        pinchCursor = nil
        EventSynth.magnify(0, at: pinchAnchor, phase: 4)
        CGWarpMouseCursorPosition(cursor)
        layer.surfaces.overlayPassUntil = ProcessInfo.processInfo.systemUptime + layer.overlayNativeWindow
        layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        layer.rearmSoonAfterGesture()
        Log.info("捏合结束")
    }
}
