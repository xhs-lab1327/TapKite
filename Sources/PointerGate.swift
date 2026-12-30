// PointerGate.swift — 主动事件 tap 的独立线程，和「主线程没空时怎么办」
//
// 扣得住事件的（主动）tap，系统会一直等它回话：回话前，所有应用的点按都排着队。它的回调以前跑在主线程上，
// 主线程卡 3 秒，整台电脑的鼠标就跟着停 3 秒。现在回调在自己的线程上，状态仍全在主线程（PointerPressMonitor 的 PointerPress），
// 两边这样配合：
// - 按下、和扣着还没成长按的那一段：要问主线程扣不扣，最多等 askLimit。
// - 其余的不用问，按主线程最近公布的状态（publish）当场放行或扣下，再照顺序告诉主线程一声。
// - 等不到回话：按下直接放行（内容区的长按之后照样能接上；标题栏、桌面这次就当普通点按）；
//   已经扣着的按下由这边补发给应用（takeBack），后面的都放行。主线程回过神来，会看到「已经交出去了」，不再发第二遍。
import Foundation
import CoreGraphics

/// 放主动 tap 的线程
final class TapThread {
    static let shared = TapThread()
    private var loop: CFRunLoop!

    private init() {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [unowned self] in
            self.loop = CFRunLoopGetCurrent()
            RunLoop.current.add(NSMachPort(), forMode: .common)   // 没有 tap 时也不退出
            ready.signal()
            while true { CFRunLoopRunInMode(.defaultMode, 1e9, false) }
        }
        t.name = "tapkite.eventtap"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
    }

    func add(_ port: CFMachPort) {
        CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CFRunLoopWakeUp(loop)
    }
}

/// 请主线程办一件事。用 run loop 的 block 而不是主队列：主队列在嵌套的 run loop（模态框）里不往下走
enum MainRelay {
    static func post(_ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// 问主线程的一句话：问的一方可以不等了，主线程随后会知道，也知道那个事件最后放行了没有
final class MainQuestion {
    private enum State: Equatable { case waiting, working, answered(Bool), left(delivered: Bool) }
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var state = State.waiting

    /// 不等了，而且那个事件已经放行给应用
    var isDelivered: Bool { lock.lock(); defer { lock.unlock() }; return state == .left(delivered: true) }
    /// 不等了，那个事件扣下没给应用
    var isSwallowed: Bool { lock.lock(); defer { lock.unlock() }; return state == .left(delivered: false) }

    /// 主线程：开始办
    func begin() { lock.lock(); if state == .waiting { state = .working }; lock.unlock() }

    /// 主线程：回话。返回 false = 那边已经不等了，这个回答没用上
    func finish(_ pass: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if case .left = state { return false }
        state = .answered(pass)
        done.signal()
        return true
    }

    /// 监听线程：等到 deadline
    func wait(until deadline: DispatchTime) -> Bool? {
        _ = done.wait(timeout: deadline)
        lock.lock(); defer { lock.unlock() }
        if case .answered(let a) = state { return a }
        return nil
    }

    enum Leave: Equatable { case left, working, answered(Bool) }
    /// 监听线程：不等了。最后一刻有了回话就用那个回话；idleOnly：主线程已经开始办的话先不走
    func leave(delivered: Bool, idleOnly: Bool = false) -> Leave {
        lock.lock(); defer { lock.unlock() }
        if case .answered(let a) = state { return .answered(a) }
        if idleOnly, state == .working { return .working }
        state = .left(delivered: delivered)
        return .left
    }
}

final class PointerGate {
    /// 主线程公布的：眼下这次按下走到哪了
    enum Route {
        case open       // 没有按下在看
        case pending    // 扣着，还没成长按：怎么处理要问主线程
        case flowing    // 应用自己收着：放行
        case held       // 接管了（或取消了）：余下的都扣下
    }
    struct Press {
        var id = 0
        var route = Route.open
        var button: Int64 = 0
        var byFinger = false         // 按键弹起、手指还在板上：哪个键的都算它的
        var events: [CGEvent] = []   // 扣着的，按顺序
    }

    /// 主线程没空时，一次点按最多耽误这么久
    static let askLimit: TimeInterval = 0.08
    /// 主线程已经在处理这次按下了，多等一会儿
    static let workLimit: TimeInterval = 0.25

    /// 主线程上处理一个事件；返回 true = 放行。delivered：应用已经收到这个事件了（扣不住了）
    var decide: ((CGEventType, CGEvent, _ delivered: @escaping () -> Bool) -> Bool)!
    /// 主线程：刚扣下的这次按下其实已经放行了，别再补发
    var forget: ((CGEvent) -> Void)!
    var repost: (CGEvent) -> Void = { EventSynth.repost($0) }

    private let lock = NSLock()
    private var press = Press()
    private var claimedID = 0        // 主线程要动手处理的那次：这边不能再拿走
    private var takenID = 0          // 这边已经替它补发了的那次
    private var bypass: Set<Int64> = []   // 按下没等到回话就放行了的键：到抬起为止都放行
    private var behind = 0           // 没等到回话、主线程还没补办的有几件：这期间的按下不再等
    private var upStamp: [Int64: CGEventTimestamp] = [:]

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    // MARK: 主线程用

    func publish(_ p: Press) {
        locked {
            // 已经被这边补发的那次：主线程还没看到之前公布的旧状态不算数
            if p.id == takenID, p.route == .pending { return }
            press = p
        }
    }
    /// 主线程要处理扣着的这次按下（补发、接管）。false = 监听线程已经替它补发了
    func claim(_ id: Int) -> Bool { locked { if takenID == id { return false }; claimedID = id; return true } }
    func isTaken(_ id: Int) -> Bool { locked { takenID == id } }
    /// 这个键最近一次由这边放行的抬起
    func passedUp(_ button: Int64) -> CGEventTimestamp? { locked { upStamp[button] } }

    // MARK: 监听线程用

    /// 返回 true = 放行
    func handle(_ type: CGEventType, _ ev: CGEvent) -> Bool {
        let button: Int64?   // nil：压力 / 快速查看，不分左右
        var isDown = false, isUp = false
        switch type {
        case .leftMouseDown: button = 0; isDown = true
        case .rightMouseDown: button = 1; isDown = true
        case .leftMouseUp: button = 0; isUp = true
        case .rightMouseUp: button = 1; isUp = true
        case .leftMouseDragged: button = 0
        case .rightMouseDragged: button = 1
        default: button = nil
        }
        // 事件回调结束后系统可能回收、改写原件：交给主线程的都用副本
        let copy = ev.copy() ?? ev
        if isDown, let b = button { return down(type, copy, b) }

        let (p, passing) = locked { (press, button.map { bypass.contains($0) } ?? !bypass.isEmpty) }
        let mine = button == nil || button == p.button || p.byFinger
        if passing || p.route == .open || p.route == .flowing || !mine {
            if isUp, let b = button { locked { upStamp[b] = max(upStamp[b] ?? 0, ev.timestamp); bypass.remove(b) } }
            tell(type, copy, passed: true)
            return true
        }
        if p.route == .held { tell(type, copy, passed: false); return false }

        // 扣着、还没成长按
        let q = MainQuestion()
        ask(q, type, copy)
        if let a = q.wait(until: .now() + Self.askLimit) { return a }
        let held: [CGEvent]? = locked {
            guard press.id == p.id, press.route == .pending, claimedID != p.id else { return nil }
            takenID = p.id
            press.route = .flowing
            if !isUp { bypass.insert(p.button) }
            // 主线程可能恰好已经把眼下这个事件也扣进去、公布了，还没来得及补发：它在下面单独发，这里去掉，免得发两遍
            let e = press.events.filter { !($0.type == copy.type && $0.timestamp == copy.timestamp) }
            press.events = []
            return e
        }
        guard let held else {
            // 主线程恰好刚动手：这次归它，这个事件也交给它；它要是不要，会补给应用
            if case .answered(let a) = q.leave(delivered: false) { return a }
            left()
            return false
        }
        // 拿走了：主线程就算正办着，动手前也会先发现这次不归它了（claim）
        if q.leave(delivered: true) == .left { left() }
        Log.diag("指针 tap：主线程 \(Int(Self.askLimit * 1000))ms 没回话 → 扣着的 \(held.count) 个事件直接交还应用")
        held.forEach(repost)
        repost(copy)   // 排在补发的后面，应用才按顺序收到
        return false
    }

    private func down(_ type: CGEventType, _ ev: CGEvent, _ b: Int64) -> Bool {
        if locked({ behind > 0 }) {   // 还卡着：不再等
            locked { _ = bypass.insert(b) }
            tell(type, ev, passed: true)
            return true
        }
        let q = MainQuestion()
        let start = DispatchTime.now()
        ask(q, type, ev)
        if let a = q.wait(until: start + Self.askLimit) { return a }
        var r = q.leave(delivered: true, idleOnly: true)
        if r == .working {
            if let a = q.wait(until: start + Self.workLimit) { return a }
            r = q.leave(delivered: true)
        }
        if case .answered(let a) = r { return a }
        locked { _ = bypass.insert(b) }
        left()
        Log.diag("指针 tap：主线程没回话 → 这次按下直接放行")
        return true
    }

    // MARK: 交给主线程

    /// 有一件没等到回话。和主线程那边的减一谁先谁后都行：最后都归零
    private func left() { locked { behind += 1 } }

    private func ask(_ q: MainQuestion, _ type: CGEventType, _ ev: CGEvent) {
        MainRelay.post { [self] in
            q.begin()
            let pass = decide(type, ev, { q.isDelivered })
            if q.finish(pass) { return }
            let isDown = type == .leftMouseDown || type == .rightMouseDown
            if q.isSwallowed { if pass { repost(ev) } }
            else if !pass, isDown { forget(ev) }
            locked {
                behind -= 1
                // 主线程已经知道这次按下了：余下的按它公布的状态走
                if isDown { bypass.remove(type == .leftMouseDown ? 0 : 1) }
            }
        }
    }

    private func tell(_ type: CGEventType, _ ev: CGEvent, passed: Bool) {
        MainRelay.post { [self] in
            let pass = decide(type, ev, { passed })
            if pass, !passed { repost(ev) }   // 扣下之后主线程才交还了这次按下：补给应用
        }
    }
}
