import SwiftUI
import QuartzCore

/// 舞台使用左上角坐标。画面、按压命中、声波提示和动画都从同一套局部尺寸得到。
struct GestureLayout {
    let scene: PracticeScene
    let compact: Bool
    let device: PracticeDevice
    var lessonHeight: CGFloat = 361
    /// 示范的是「按住之后打字」（只对 AI 的两个场景有意义；其余场景只有说话）
    var typing = false
    /// 这个场景的示范按打字来演
    var types: Bool { typing && scene.ai }

    var size: CGSize {
        if compact { return CGSize(width:357, height:233) }
        return CGSize(width:(742 * lessonHeight / 361).rounded(), height:lessonHeight)
    }
    var menuHeight: CGFloat { compact ? 21 : 26 }
    var barHeight: CGFloat { compact ? 35 : 54 }
    var center: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    func panel(progress p: CGFloat) -> CGRect {
        let (x, y, w, h): (CGFloat, CGFloat, CGFloat, CGFloat)
        switch scene {
        case .window:
            (x,y,w,h) = compact
                ? (0.205 - 0.18*p, 0.18 - 0.03*p, 0.59 - 0.125*p, 0.72 + 0.06*p)
                : (0.205 - 0.19*p, 0.18 - 0.075*p, 0.59 - 0.1125*p, 0.72 + 0.145*p)
        case .desktop: (x,y,w,h) = (0.205,0.18,0.59,0.72)
        case .rewrite where compact: (x,y,w,h) = (0.11,0.18,0.78,0.72)
        case .typing, .rewrite: (x,y,w,h) = (0.17,0.18,0.66,0.72)
        case .summary:
            (x,y,w,h) = compact ? (0.07,0.18,0.60,0.72) : (0.225 - 0.185*p,0.16,0.55,0.76)
        }
        return CGRect(x: x*size.width, y: y*size.height, width: w*size.width, height: h*size.height)
    }

    var target: CGRect {
        let r = panel(progress: 0)
        switch scene {
        case .window: return CGRect(x: r.minX, y: r.minY, width: r.width, height: barHeight)
        case .desktop: return CGRect(x: 0, y: menuHeight, width: size.width, height: size.height-menuHeight)
        case .typing, .rewrite:
            if compact {
                let percent = scene == .rewrite ? 0.26 : 0.29
                let bottom = scene == .rewrite ? 0.16 : 0.09
                return CGRect(x: r.minX+r.width*0.05, y: r.maxY-r.height*(bottom+percent),
                              width: r.width*0.9, height: r.height*percent)
            }
            return CGRect(x: r.minX+24, y: r.maxY-78, width: r.width-48, height: 55)
        case .summary:
            return CGRect(x: r.minX+(compact ? 14 : 18), y: r.minY+(compact ? 67 : 107),
                          width: r.width-(compact ? 28 : 36), height: compact ? 82 : 107)
        }
    }

    var marker: CGPoint {
        let t = target
        if compact {
            let x: CGFloat = scene == .desktop ? 0.44 : scene == .summary ? 0.90 : 0.72
            let y: CGFloat = scene == .desktop ? 0.42 : scene == .summary ? 0.84 : 0.5
            return CGPoint(x: t.minX+t.width*x, y: t.minY+t.height*y)
        }
        let textOffset: CGFloat = !scene.ai && device == .trackpad ? 40 : 68
        switch scene {
        case .window: return CGPoint(x: t.midX+56.5, y: t.midY)
        case .desktop: return CGPoint(x: t.midX-(textOffset+2)/2, y: t.minY+0.47*t.height)
        case .typing, .rewrite: return CGPoint(x: t.maxX-29.5-textOffset, y: t.midY)
        case .summary: return CGPoint(x: t.maxX-31.5-textOffset, y: t.maxY-23)
        }
    }

    var demoPoint: CGPoint {
        guard compact else { return marker }
        let p: (CGFloat,CGFloat)
        switch scene {
        case .window: p = (0.57,0.255)
        case .desktop: p = (0.43,0.4)
        case .typing: p = (0.44,0.73)
        case .rewrite: p = (0.64,0.69)
        case .summary: p = (0.36,0.53)
        }
        return CGPoint(x: size.width*p.0, y: size.height*p.1)
    }
}

/// 播放示范、试按、正式识别通过不同入口改变状态。演示结束不能回调正式练习。
enum GestureMotion: Equatable {
    case still
    case hint(TimeInterval)
    case demo(TimeInterval)
    case hold(TimeInterval, CGPoint)
    case result(TimeInterval)

    var start: TimeInterval {
        switch self {
        case .still: return 0
        case .hint(let t), .demo(let t), .hold(let t, _), .result(let t): return t
        }
    }

    func duration(compact: Bool, delay: TimeInterval) -> TimeInterval {
        switch self {
        case .still: return 0
        case .hint: return 1.85
        case .demo: return (compact ? 3.9 : 3.27) + delay
        case .hold: return delay + GesturePose.rippleTime   // 按够了之后还要放完那一圈波纹
        case .result: return compact ? 0.70 : 0.58
        }
    }
}

struct GesturePose {
    enum Aim { case none, outline, target }
    var aim: Aim = .none
    var point = CGPoint.zero
    var cursor: CGPoint?
    var ring: CGFloat?
    var pulse: CGFloat?
    var progress: CGFloat = 0
    var message = ""
    var level: CGFloat?
    /// message 是字条上打出来的字（画成字条，不画声波）
    var typed = false
    /// 按够了的那一下：从按下处放出去的波纹走到哪了（0…1；nil = 没在放）
    var ripple: CGFloat?
    /// 胶囊 / 字条从按下处弹出来的进度（0…1）
    var appear: CGFloat = 1

    /// 波纹放多久
    static let rippleTime: TimeInterval = 0.5
    var focus = false
    var angle: CGFloat = 0

    private static func unit(_ value: CGFloat) -> CGFloat { min(1,max(0,value)) }

    /// CSS cubic-bezier 的时间是曲线横坐标。先由时间反求参数，避免错把时间当作参数。
    private static func ease(_ time: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGFloat {
        guard time > 0 && time < 1 else { return unit(time) }
        func cubic(_ u: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            let v = 1-u
            return 3*v*v*u*a + 3*v*u*u*b + u*u*u
        }
        var lo: CGFloat = 0, hi: CGFloat = 1
        for _ in 0..<14 {
            let mid = (lo+hi)/2
            if cubic(mid,x1,x2) < time { lo = mid } else { hi = mid }
        }
        return cubic((lo+hi)/2,y1,y2)
    }

    static func frame(_ motion: GestureMotion, at elapsed: TimeInterval, layout: GestureLayout,
                      delay: TimeInterval, reduced: Bool) -> GesturePose {
        var pose = GesturePose()
        let t = max(0,elapsed), compact = layout.compact, target = layout.demoPoint
        let holdDuration = max(0.1, delay)
        pose.point = target

        func land(_ dt: TimeInterval) -> CGFloat {
            if reduced { return 1 }
            if compact { return 1 - pow(1-unit((dt-0.18)/0.52),3) }
            if layout.scene == .desktop { return ease(dt/0.46,0.17,0.8,0.24,1) }
            return ease(dt/0.58,0.22,0.76,0.14,1)
        }

        switch motion {
        case .still: break
        case .hint:
            pose.aim = .target
            if !reduced && t < 1.85 { pose.pulse = unit(t/1.57) }
        case .hold(_, let point):
            pose.point = point
            pose.ring = reduced ? (t < holdDuration ? 0 : 1) : unit(t/holdDuration)
            pose.focus = compact && t >= holdDuration
            if !reduced, t >= holdDuration, t < holdDuration + rippleTime { pose.ripple = unit((t-holdDuration)/rippleTime) }
        case .result:
            pose.progress = land(t)
        case .demo:
            let press = compact ? 1.0 : 1.13
            let speak = press + holdDuration
            let finish = speak + (compact ? 2.2 : 1.56)
            if t >= finish {
                pose.progress = land(t-finish)
                return pose
            }
            let dx = compact ? layout.size.width*0.76-target.x : 107
            let dy = compact ? layout.size.height*0.66-target.y : 147
            let remainder = reduced ? 0 : compact ? pow(1-unit(t/0.87),3) : 1-ease((t-0.24)/0.85,0.2,0.63,0.15,1)
            pose.cursor = CGPoint(x: target.x+remainder*dx, y: target.y+remainder*dy)
            // 按够了：按下处放一圈波纹，胶囊（或字条）从那里弹出来
            if !reduced, t >= speak {
                if t < speak + rippleTime { pose.ripple = unit((t-speak)/rippleTime) }
                pose.appear = 1 - pow(1-unit((t-speak)/0.26),3)
            }
            if t < press {
                if !compact { pose.aim = .outline }
            } else if layout.types && t >= speak {
                // 打字：按够了就松手（圈收起），字条出来，一个字一个字打出来，最后回车
                let words = layout.scene.prompt
                if !compact && t >= speak+1.12 {
                    pose.message = "回车"
                } else {
                    let count = reduced ? words.count : Int(floor(Double(words.count)*unit((t-speak-0.18)/(compact ? 1.15 : 0.8))))
                    pose.message = String(words.prefix(count))
                    pose.typed = true
                }
                pose.focus = compact
                pose.angle = reduced ? 0 : t*100
            } else {
                pose.ring = reduced ? (t < speak ? 0 : 1) : unit((t-press)/holdDuration)
                if t < speak {
                    pose.message = compact ? "" : "按下"
                } else if !compact && t >= speak+0.88 {
                    pose.message = "松手"
                } else {
                    let words = layout.scene.prompt
                    if compact {
                        let count = reduced ? words.count : Int(floor(Double(words.count)*unit((t-speak-0.14)/1.15)))
                        pose.message = count == 0 ? "聆听中" : String(words.prefix(count))
                        pose.focus = true
                    } else { pose.message = "「\(words)」" }
                    pose.level = reduced ? 0.65 : 0.3+0.7*abs(sin(t*13))
                    pose.angle = reduced ? 0 : t*100
                }
            }
        }
        return pose
    }
}

/// 只在可见且确有位移时刷新。播放进度和按压门限都取单调时钟，定时器只唤醒绘制。
final class GestureTicker: ObservableObject {
    @Published private var elapsed: TimeInterval = 0
    private var timer: Timer?
    private var playing = GestureMotion.still

    /// 切换动作的第一帧不能复用上次完成时的进度。
    func elapsed(for motion: GestureMotion) -> TimeInterval {
        playing == motion ? elapsed : max(0,CACurrentMediaTime() - motion.start)
    }

    func run(_ motion: GestureMotion, compact: Bool, delay: TimeInterval, reduced: Bool) {
        stop()
        playing = motion
        let duration = motion.duration(compact: compact, delay: delay)
        elapsed = min(duration, max(0, CACurrentMediaTime()-motion.start))
        guard elapsed < duration else { return }
        if reduced {
            // 减弱动态只在按下、开口、松手和出现结果时唤醒。
            let marks: [Double]
            switch motion {
            case .demo:
                let press = compact ? 1.0 : 1.13
                let speak = press + max(0.1,delay)
                marks = compact ? [press,speak,speak+2.2] : [press,speak,speak+0.88,speak+1.56]
            case .hold: marks = [max(0.1,delay)]
            default: return
            }
            guard let next = marks.first(where:{ $0 > elapsed }) else { return }
            let t = Timer(fire:Date().addingTimeInterval(next-elapsed),interval:0,repeats:false) { [weak self] _ in
                self?.run(motion,compact:compact,delay:delay,reduced:true)
            }
            timer = t
            RunLoop.main.add(t,forMode:.common)
            return
        }
        let t = Timer(timeInterval:1/60,repeats:true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.elapsed = min(duration, max(0, CACurrentMediaTime()-motion.start))
            if self.elapsed >= duration { self.stop() }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func stop() { timer?.invalidate(); timer = nil }
    deinit { timer?.invalidate() }
}
