// TouchHub.swift — 落在本工具浮窗上的手指，并入触控层正在进行的那组触摸
import Cocoa

// MARK: - 跨窗口的手指（触控层 + 本工具浮窗）

/// 随航把每根手指交给它下面的那个窗口。三指滑动有手指落在本工具的浮窗（回答卡片、麦克风按钮）上时，
/// 全屏层只看到一部分手指（两指当成滚动）、浮窗也只看到一部分，谁都认不出三指。
/// 浮窗根视图上的 FloatingTouchReporter 把手指报到这里（实测：随航的触摸交给手指下视图的整条父视图链上的识别器，
/// 根视图收得到；本进程的事件监听、窗口的 sendEvent 都看不到），并入触控层正在进行的那组触摸一起识别；
/// 三根以上全在浮窗上时由这里自己识别滑动
final class TouchHub: FloatingTouchSink {
    static let shared = TouchHub()
    /// 触控层这组触摸开始后多久以内落到浮窗上的手指算同一组
    static let lateJoin: TimeInterval = 0.5
    /// 先按在浮窗上、基本没动的手指：触控层随后这么久以内开始的一组触摸把它算进去（实测用户会先按住一根再落另外两根，相隔约 0.5s）
    static let earlyRest: TimeInterval = 1.0

    private struct Finger { var track: TouchTrack; let at: TimeInterval; weak var window: NSWindow? }
    /// 触控层上正在进行的那组触摸
    private weak var active: TouchRecognizer?
    /// 浮窗上按着、没有并入触控层的手指
    private var floating: [NSObject: Finger] = [:]
    /// 已并入的手指 → 所在的识别器
    private var routes: [NSObject: TouchRecognizer] = [:]
    /// 只在浮窗上的多指手势
    private var floatingMulti = false
    private var floatingSwipeFired = false

    func began(_ id: NSObject, at p: CGPoint, in w: NSWindow?) {
        guard TouchLayer.shared.running else { return }
        guard floating[id] == nil, routes[id] == nil else { return }
        let name = w.map { String(describing: type(of: $0)) } ?? "?"
        if let r = active {
            if r.absorbForeign(id, start: p, current: p) {
                routes[id] = r
                if let w { Self.cancelGestures(in: w) }
                return
            }
            Log.info("浮窗手指↓ \(name) (\(Int(p.x)),\(Int(p.y)))：触控层这组触摸不收（\(r.absorbRefusal)）")
        } else {
            Log.info("浮窗手指↓ \(name) (\(Int(p.x)),\(Int(p.y)))：触控层此刻没有触摸，先记下")
        }
        floating[id] = Finger(track: TouchTrack(start: p, current: p), at: ProcessInfo.processInfo.systemUptime, window: w)
        if floating.count >= 3, !floatingMulti {
            floatingMulti = true
            floating.values.compactMap { $0.window }.forEach { Self.cancelGestures(in: $0) }
            Log.info("浮窗上 \(floating.count) 指 → 按多指手势识别")
        }
    }

    func moved(_ id: NSObject, to p: CGPoint) {
        if let r = routes[id] { r.foreignMoved(id, to: p); return }
        guard floating[id] != nil else { return }
        floating[id]?.track.current = p
        if floatingMulti { detectFloatingSwipe() }
    }

    func ended(_ id: NSObject) {
        if let r = routes.removeValue(forKey: id) { r.foreignEnded(id); return }
        guard floating[id] != nil else { return }
        if floatingMulti { detectFloatingSwipe() }
        floating[id] = nil
        guard floating.isEmpty else { return }
        if floatingSwipeFired { TouchLayer.shared.firePendingSwipeIfIdle() }
        floatingMulti = false
        floatingSwipeFired = false
    }

    /// 与 TouchRecognizer.detectSwipe 同样的判定（TouchRules.swipe）
    private func detectFloatingSwipe() {
        guard !floatingSwipeFired, floating.count >= 3 else { return }
        let all = floating.values.map(\.track)
        guard let dir = TouchRules.swipe(all) else { return }
        floatingSwipeFired = true
        Log.info("浮窗上 \(all.count) 指\(dir.rawValue)滑")
        TouchLayer.shared.swipeDetected(dir, fingers: all.count)   // 等手指全部抬起再执行
    }

    /// 触控层开始一组新的触摸：先按在浮窗上、基本没动的手指一并算进来
    func sequenceBegan(_ r: TouchRecognizer) {
        active = r
        let now = ProcessInfo.processInfo.systemUptime
        for (id, f) in floating where now - f.at < Self.earlyRest && f.track.moved < 20 {
            guard r.absorbForeign(id, start: f.track.start, current: f.track.current) else { continue }
            floating[id] = nil
            routes[id] = r
            if let w = f.window { Self.cancelGestures(in: w) }
        }
    }

    func sequenceEnded(_ r: TouchRecognizer) {
        if active === r { active = nil }
        routes = routes.filter { $0.value !== r }
    }

    func reset() {
        active = nil
        routes.removeAll()
        floating.removeAll()
        floatingMulti = false
        floatingSwipeFired = false
    }

    /// 浮窗上的手指成了多指手势的一部分：复位浮窗里的识别器，正在进行的拖卡片 / 点按钮就此作废
    static func cancelGestures(in w: NSWindow) {
        guard let root = w.contentView else { return }
        var stack = [root]
        while let v = stack.popLast() {
            for g in v.gestureRecognizers where g.isEnabled && !(g is FloatingTouchReporter) { g.isEnabled = false; g.isEnabled = true }
            stack.append(contentsOf: v.subviews)
        }
    }
}
