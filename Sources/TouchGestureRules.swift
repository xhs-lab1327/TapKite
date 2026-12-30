// TouchGestureRules.swift — 手势的判断：几根手指、按多久、移动多少算什么（纯计算，不碰界面和事件）。测试见 Tests/PointerHitTests
import Foundation
import CoreGraphics

enum SwipeDirection: String { case up = "上", down = "下", left = "左", right = "右" }

/// 一根手指：落在哪、现在在哪（CG 坐标）
struct TouchTrack: Equatable {
    var start: CGPoint
    var current: CGPoint
    /// 离落下的地方多远
    var moved: CGFloat { hypot(current.x - start.x, current.y - start.y) }
}

/// 触摸：长按、滑动、滚动、捏合怎么分
enum TouchRules {
    /// 按下之后多久算「多半要成为长按」：普通点按（一百来毫秒）不算，又给长按成立前留出一段准备的时间
    static func intentDelay(longPress: TimeInterval) -> TimeInterval { min(0.15, longPress * 0.4) }

    /// 三指以上往哪边滑：平均位移超过 70pt、方向明确；还不算滑动是 nil
    static func swipe(_ fingers: [TouchTrack]) -> SwipeDirection? {
        guard !fingers.isEmpty else { return nil }
        var dx: CGFloat = 0, dy: CGFloat = 0
        for t in fingers { dx += t.current.x - t.start.x; dy += t.current.y - t.start.y }
        dx /= CGFloat(fingers.count); dy /= CGFloat(fingers.count)
        let major = max(abs(dx), abs(dy)), minor = min(abs(dx), abs(dy))
        guard major > 70, minor < major * 0.65 else { return nil }
        return abs(dx) > abs(dy) ? (dx > 0 ? .right : .left) : (dy > 0 ? .down : .up)
    }

    static func center(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }

    enum TwoFinger { case undecided, scroll, pinch }

    /// 二指是滚动还是捏合。elapsed：第一根落下多久了（100ms 内不判定，给第三根手指留时间）
    static func twoFinger(_ a: TouchTrack, _ b: TouchTrack, elapsed: TimeInterval, tolerance: CGFloat) -> TwoFinger {
        guard elapsed >= 0.1 else { return .undecided }
        let c = center(a.current, b.current), c0 = center(a.start, b.start)
        let moved = hypot(c.x - c0.x, c.y - c0.y)
        if abs(pinchRatio(a, b) - 1) > 0.12 && moved < 40 { return .pinch }
        return moved > tolerance ? .scroll : .undecided
    }

    /// 两指现在隔多远，是落下时的几倍
    static func pinchRatio(_ a: TouchTrack, _ b: TouchTrack) -> CGFloat {
        let d = hypot(a.current.x - b.current.x, a.current.y - b.current.y)
        let d0 = max(hypot(a.start.x - b.start.x, a.start.y - b.start.y), 1)
        return d / d0
    }

    /// 双指按住时手指容许移动多少：一指的这么多倍
    static let twoHoldSlack: CGFloat = 1.5
    /// 双指轻点：这么久以内抬起才算
    static let twoTapLimit: TimeInterval = 0.4
}

/// 点按和按住（指针、触摸共用的几条，和指针长按自己的）
enum PressRules {
    /// 很快抬起、没怎么动：算点了一下（「点一下再按住」= AI 的前半）
    static func isTap(held: TimeInterval, from a: CGPoint, to b: CGPoint) -> Bool { held < 0.35 && hypot(b.x - a.x, b.y - a.y) < 24 }

    /// 点一下后马上在附近又按下：AI 手势的后半
    static func isTapHold(since: TimeInterval, from a: CGPoint, to b: CGPoint) -> Bool { since < 0.45 && hypot(a.x - b.x, a.y - b.y) < 60 }

    /// 这一下是连着的第几下（最多数到 3）。last：上一下过了多久、在哪、是第几下
    static func tapCount(last: (since: TimeInterval, point: CGPoint, count: Int)?, at p: CGPoint, doubleClick: TimeInterval) -> Int {
        guard let lt = last, lt.since < doubleClick, hypot(lt.point.x - p.x, lt.point.y - p.y) < 24 else { return 1 }
        return min(lt.count + 1, 3)
    }

    /// 手指长按后移开这么远：取消语音（可能是想拖动）
    static let touchCancelReach: CGFloat = 48

    /// 接管后指针挪多远算「滑开取消」。刚接管那一会儿 48pt 就算（按住标题栏其实是想拖窗口、按错了马上划走）；
    /// 已经在说话了就要明显划开才算：按着触控板说十来秒，手指稍微一滚指针就能漂出 48pt，松手时更容易带一下
    /// （实测两次说了 14 / 23 个字，松手前被当成「长按后移动」取消，字全丢了）
    static func ownedCancelReach(heldFor t: TimeInterval) -> CGFloat { t < 1.2 ? 48 : 160 }

    /// 按下后挪出这么远，就不算「按着没动」
    static let intentReach: CGFloat = 4

    /// 触控板按键弹起、手指还在板上：按住超过这么久才算「松了劲」、接着听；指针移出 fingerSlid 就算滑开了
    static let fingerHoldAfter: TimeInterval = 4
    static let fingerSlid: CGFloat = 40

    /// 一个键最后看到的是按下、这么久都没配上抬起：多半丢了。Apple Pencil 按着看不出来，多给些时间
    static func stuckAfter(pencil: Bool) -> TimeInterval { pencil ? 8.0 : 2.0 }
    /// 这么久以内还拖动过：是真的按着，不补抬起
    static let dragGrace: TimeInterval = 1.5

    /// 事件发生到 nowNs（开机以来的纳秒，不含睡眠）过了多少毫秒。事件时间戳有的系统是纳秒、有的是 mach 时钟：两种都认；
    /// numer / denom：mach 时钟怎么换成纳秒
    static func ageMs(stamp ts: UInt64, nowNs: UInt64, numer: UInt32, denom: UInt32) -> Double? {
        guard ts > 0 else { return nil }
        let window: UInt64 = 600_000_000_000   // 10 分钟以内才算对得上
        if ts <= nowNs, nowNs - ts < window { return Double(nowNs - ts) / 1e6 }
        guard numer > 0, denom > 0 else { return nil }
        let ticksNow = nowNs / UInt64(numer) * UInt64(denom)
        if ts <= ticksNow, (ticksNow - ts) / UInt64(denom) * UInt64(numer) < window {
            return Double(ticksNow - ts) * Double(numer) / Double(denom) / 1e6
        }
        return nil
    }
}

/// 手指的移动 → 该滚多少（整数，零头留到下一次）和松手时的速度（pt/s，平滑过）
struct ScrollMotion {
    private(set) var last: CGPoint
    private(set) var lastTime: TimeInterval
    private(set) var vx: CGFloat = 0
    private(set) var vy: CGFloat = 0
    private var rx: CGFloat = 0
    private var ry: CGFloat = 0

    init(last: CGPoint, lastTime: TimeInterval) {
        self.last = last
        self.lastTime = lastTime
    }

    mutating func move(to p: CGPoint, at now: TimeInterval) -> (dx: Int32, dy: Int32) {
        let dx = p.x - last.x + rx, dy = p.y - last.y + ry
        let ix = dx.rounded(.towardZero), iy = dy.rounded(.towardZero)
        rx = dx - ix; ry = dy - iy
        let dt = max(now - lastTime, 0.004)
        vx = vx * 0.6 + (p.x - last.x) / CGFloat(dt) * 0.4
        vy = vy * 0.6 + (p.y - last.y) / CGFloat(dt) * 0.4
        last = p; lastTime = now
        return (Int32(ix), Int32(iy))
    }
}

/// 松手后的惯性：每秒 60 步，一步慢一点
struct ScrollMomentum {
    private(set) var vx: CGFloat
    private(set) var vy: CGFloat
    var speed: CGFloat { hypot(vx, vy) }

    init(vx: CGFloat, vy: CGFloat) {
        self.vx = vx
        self.vy = vy
    }

    /// 松手时比这快才有惯性
    static let start: CGFloat = 250

    /// 走一步；nil = 慢下来了，停
    mutating func step() -> (dx: Int32, dy: Int32)? {
        vx *= 0.95; vy *= 0.95
        if speed < 30 { return nil }
        return (Int32(vx / 60), Int32(vy / 60))
    }
}
