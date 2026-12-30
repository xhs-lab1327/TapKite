// PointerHitTests — 指针长按「按下点下面是什么」的判断（Sources/PointerHit.swift）和手势的判断（Sources/TouchGestureRules.swift），都是纯计算
// ⚠️ 只用写死的窗口列表做计算：不读真实窗口、不发任何事件。窗口数据取自真机日志与窗口列表。
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/PointerHit.swift Sources/TouchGestureRules.swift Tests/PointerHitTests/main.swift \
//     -o build/pointer-hit-tests && ./build/pointer-hit-tests
import Foundation

var passed = 0
var failed = 0

func eq(_ a: PointerHit, _ b: PointerHit, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("❌ 失败：\(name)（第 \(line) 行）\n   得到 \(a)\n   期望 \(b)") }
}
func isOther(_ a: PointerHit, _ name: String, line: Int = #line) {
    if case .other = a { passed += 1 } else { failed += 1; print("❌ 失败：\(name)（第 \(line) 行）得到 \(a)，期望 other") }
}

typealias W = HitWindow
let me: pid_t = 44794
let chatGPT: pid_t = 18570
let dock: pid_t = 600
let finder: pid_t = 700
let mainScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)

/// 按窗口列表顺序（前 → 后）挑出包含该点的窗口
func hits(_ all: [W], at p: CGPoint) -> [W] { all.filter { $0.bounds.contains(p) } }
func classify(_ all: [W], at p: CGPoint, target: pid_t, screens: [CGRect] = [mainScreen]) -> PointerHit {
    PointerHit.classify(at: p, target: target, me: me, hits: hits(all, at: p), screens: screens)
}

// ---- 1. 真机复现：ChatGPT 的第 3 层透明窗口只盖住屏幕右边一大块（比屏幕还高）----
let gptOverlay = W(id: 408681, pid: chatGPT, owner: "ChatGPT", layer: 3, bounds: CGRect(x: 593, y: -180, width: 1138, height: 1867))
let mySurface = W(id: 413255, pid: me, owner: "TapKite", layer: 2, bounds: mainScreen, mySurface: true)
let gptMain = W(id: 408677, pid: chatGPT, owner: "ChatGPT", layer: 0, bounds: CGRect(x: 0, y: 33, width: 1467, height: 949))
let gptWindows = [gptOverlay, mySurface, gptMain]
// 日志里取消后按的这些点全被判成 other（x ≥ 593），x < 593 的点才正常
for p in [(782, 476), (736, 462), (774, 487), (689, 477), (641, 533), (711, 52), (1109, 58)] {
    eq(classify(gptWindows, at: CGPoint(x: p.0, y: p.1), target: chatGPT), .window(408677), "ChatGPT 透明浮层下的 (\(p.0),\(p.1)) 算 ChatGPT 主窗口")
}
eq(classify(gptWindows, at: CGPoint(x: 481, y: 527), target: chatGPT), .window(408677), "浮层左边 (481,527) 照旧")
eq(classify(gptWindows, at: CGPoint(x: 782, y: 476), target: 0), .window(408677), "事件里没有接收进程时同样跳过透明浮层")

// ---- 2. 真菜单、弹窗、浮动面板照旧不接管 ----
let menu = W(id: 9001, pid: chatGPT, owner: "ChatGPT", layer: 101, bounds: CGRect(x: 592, y: 487, width: 220, height: 300))
isOther(classify([menu] + gptWindows, at: CGPoint(x: 650, y: 550), target: chatGPT), "右键菜单上")
let palette = W(id: 9002, pid: chatGPT, owner: "ChatGPT", layer: 3, bounds: CGRect(x: 900, y: 200, width: 420, height: 600))
isOther(classify([palette] + gptWindows, at: CGPoint(x: 1000, y: 300), target: chatGPT), "普通大小的浮动面板上")
eq(classify([palette] + gptWindows, at: CGPoint(x: 300, y: 300), target: chatGPT), .window(408677), "浮动面板外照旧")

// ---- 3. 程序坞：整屏透明层 + 可见的程序坞窗口 ----
let dockOverlay = W(id: 50, pid: dock, owner: "程序坞", layer: 20, bounds: mainScreen)
let dockBar = W(id: 51, pid: dock, owner: "程序坞", layer: 20, bounds: CGRect(x: 300, y: 915, width: 912, height: 67))
let desk = [dockBar, dockOverlay, mySurface]
isOther(classify(desk, at: CGPoint(x: 500, y: 950), target: dock), "点在程序坞上")
eq(classify(desk, at: CGPoint(x: 500, y: 400), target: finder), .desktop, "桌面空白处（只有整屏透明层）")

// ---- 4. 本工具的回答卡片在最上面：交给卡片 ----
let card = W(id: 7000, pid: me, owner: "TapKite", layer: 3, bounds: CGRect(x: 600, y: 300, width: 440, height: 360))
isOther(classify([card] + gptWindows, at: CGPoint(x: 700, y: 400), target: chatGPT), "回答卡片上")

// ---- 5. 多屏：大屏上的大浮动面板（没超过那块屏）照旧不接管；比所在屏幕还大才当透明层 ----
let big = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
let bigPanel = W(id: 9003, pid: chatGPT, owner: "ChatGPT", layer: 3, bounds: CGRect(x: 1600, y: 100, width: 1600, height: 1100))
let bigMain = W(id: 9004, pid: chatGPT, owner: "ChatGPT", layer: 0, bounds: CGRect(x: 1512, y: 25, width: 2560, height: 1415))
isOther(classify([bigPanel, bigMain], at: CGPoint(x: 2000, y: 500), target: chatGPT, screens: [mainScreen, big]), "外接大屏上的大浮动面板")
let tallOverlay = W(id: 9005, pid: chatGPT, owner: "ChatGPT", layer: 3, bounds: CGRect(x: 1700, y: -200, width: 1200, height: 1900))
eq(classify([tallOverlay, bigMain], at: CGPoint(x: 2000, y: 500), target: chatGPT, screens: [mainScreen, big]), .window(9004), "比所在屏幕还高的透明层")

// ---- 6. 真机复现：右上角胶囊架那条窗口和屏幕一样宽、贴着菜单栏下沿（第 1 层），盖住了 Safari 的标题栏 ----
// 日志：「左键按下 (1114,66) 不接管：other("本工具的窗口：TapKite#876 第 1 层 -24,27 1515x94")」，右键（双指）同样。
// 透明的地方点击穿到 Safari：TouchLayer 按 AnswerWindow.contentHit 把没画东西的地方标成点不中（mySurface）
let safari: pid_t = 900
let safariMain = W(id: 132, pid: safari, owner: "Safari浏览器", layer: 0, bounds: CGRect(x: 0, y: 33, width: 1512, height: 949))
let stripBounds = CGRect(x: -24, y: 27, width: 1515, height: 94)
let stripGap = W(id: 876, pid: me, owner: "TapKite", layer: 1, bounds: stripBounds, mySurface: true)
let stripOnCapsule = W(id: 876, pid: me, owner: "TapKite", layer: 1, bounds: stripBounds)
for p in [(1114, 66), (417, 68), (430, 103), (1059, 53)] {
    let at = CGPoint(x: p.0, y: p.1)
    eq(classify([stripGap, mySurface, safariMain], at: at, target: safari), .window(132), "胶囊架没画东西的地方 (\(p.0),\(p.1)) 算 Safari 的窗口")
    eq(classify([stripGap, mySurface, safariMain], at: at, target: 0), .window(132), "事件里没有接收进程时 (\(p.0),\(p.1)) 同样算 Safari")
}
// 不激活的面板收到按下，事件里的接收进程是前台应用：按在胶囊上照旧交给胶囊
isOther(classify([stripOnCapsule, mySurface, safariMain], at: CGPoint(x: 1400, y: 60), target: safari), "按在胶囊上")
// 胶囊架下面那条之外（y ≥ 121）本来就不受影响
eq(classify([stripGap, mySurface, safariMain], at: CGPoint(x: 996, y: 146), target: safari), .window(132), "胶囊架下面")

// ---- 7. 手势的判断（Sources/TouchGestureRules.swift）：几根手指、按多久、移动多少算什么 ----
func same<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("❌ 失败：\(name)（第 \(line) 行）\n   得到 \(a)\n   期望 \(b)") }
}
func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func finger(_ x: CGFloat, _ y: CGFloat, by dx: CGFloat, _ dy: CGFloat) -> TouchTrack { TouchTrack(start: at(x, y), current: at(x + dx, y + dy)) }
func three(_ dx: CGFloat, _ dy: CGFloat) -> [TouchTrack] { [100, 200, 300].map { finger($0, 100, by: dx, dy) } }

same(TouchRules.intentDelay(longPress: 0.5), 0.15, "停 0.15 秒没动就报「多半要长按」")
same(TouchRules.intentDelay(longPress: 0.25), 0.1, "长按设得短：按时长的四成")
same(TouchRules.swipe(three(100, 0)), .right, "三指往右")
same(TouchRules.swipe(three(-100, 20)), .left, "三指往左，稍微斜一点")
same(TouchRules.swipe(three(10, -80)), .up, "三指往上")
same(TouchRules.swipe(three(0, 80)), .down, "三指往下")
same(TouchRules.swipe(three(70, 0)), nil, "正好 70pt 还不算")
same(TouchRules.swipe(three(100, 65)), nil, "太斜：方向不明确")
same(TouchRules.swipe([finger(0, 0, by: 200, 0), finger(9, 0, by: 5, 0), finger(20, 0, by: 5, 0)]), nil, "只有一根在动：平均下来不够")
same(TouchRules.swipe([]), nil, "没有手指")

same(TouchRules.twoFinger(finger(100, 100, by: 0, 50), finger(200, 100, by: 0, 50), elapsed: 0.05, tolerance: 12), .undecided, "落下 100ms 内不判定，等第三根")
same(TouchRules.twoFinger(finger(100, 100, by: 0, 50), finger(200, 100, by: 0, 50), elapsed: 0.1, tolerance: 12), .scroll, "一起往下：滚动")
same(TouchRules.twoFinger(finger(100, 100, by: -10, 0), finger(200, 100, by: 10, 0), elapsed: 0.2, tolerance: 12), .pinch, "往两边张开：捏合")
same(TouchRules.twoFinger(finger(100, 100, by: -10, 40), finger(200, 100, by: 10, 40), elapsed: 0.2, tolerance: 12), .scroll, "张开了一点、但整体已经挪了 40pt：滚动")
same(TouchRules.twoFinger(finger(100, 100, by: 5, 5), finger(200, 100, by: 5, 5), elapsed: 0.2, tolerance: 12), .undecided, "都没怎么动：再等等")
same(TouchRules.pinchRatio(finger(100, 100, by: -50, 0), finger(200, 100, by: 50, 0)), 2, "隔得是原来的两倍远")

same(PressRules.isTap(held: 0.34, from: at(0, 0), to: at(23, 0)), true, "很快抬起、没怎么动：点了一下")
same(PressRules.isTap(held: 0.35, from: at(0, 0), to: at(0, 0)), false, "按了 0.35 秒：不算点一下")
same(PressRules.isTap(held: 0.1, from: at(0, 0), to: at(24, 0)), false, "挪了 24pt：不算点一下")
same(PressRules.isTapHold(since: 0.44, from: at(0, 0), to: at(59, 0)), true, "点一下后马上在附近按住：AI")
same(PressRules.isTapHold(since: 0.45, from: at(0, 0), to: at(0, 0)), false, "隔了 0.45 秒：不算")
same(PressRules.isTapHold(since: 0.1, from: at(0, 0), to: at(60, 0)), false, "隔了 60pt：不算")
same(PressRules.tapCount(last: nil, at: at(0, 0), doubleClick: 0.5), 1, "头一下")
same(PressRules.tapCount(last: (0.2, at(0, 0), 1), at: at(5, 5), doubleClick: 0.5), 2, "双击")
same(PressRules.tapCount(last: (0.2, at(0, 0), 3), at: at(0, 0), doubleClick: 0.5), 3, "最多数到 3")
same(PressRules.tapCount(last: (0.5, at(0, 0), 1), at: at(0, 0), doubleClick: 0.5), 1, "隔太久：从头数")
same(PressRules.tapCount(last: (0.2, at(0, 0), 1), at: at(24, 0), doubleClick: 0.5), 1, "离太远：从头数")
same(PressRules.ownedCancelReach(heldFor: 1.1), 48, "刚接管：挪 48pt 就取消")
same(PressRules.ownedCancelReach(heldFor: 1.2), 160, "已经在说话：要明显划开")
same(PressRules.stuckAfter(pencil: true), 8, "笔静止按住：多给些时间才补抬起")
same(PressRules.stuckAfter(pencil: false), 2, "鼠标 / 触控板：2 秒没配上就补")

let ms: UInt64 = 1_000_000, second: UInt64 = 1_000_000_000
same(PressRules.ageMs(stamp: 0, nowNs: second, numer: 1, denom: 1), nil, "没有时间戳")
same(PressRules.ageMs(stamp: 5 * second - 30 * ms, nowNs: 5 * second, numer: 125, denom: 3), 30, "时间戳是纳秒：晚了 30ms")
same(PressRules.ageMs(stamp: 24_000_000 * 1000 - 24_000 * 30, nowNs: 1000 * second, numer: 125, denom: 3).map { ($0 * 1000).rounded() / 1000 }, 30, "时间戳是 mach 时钟（24MHz）：同样是 30ms")
same(PressRules.ageMs(stamp: 9 * second, nowNs: 5 * second, numer: 1, denom: 1), nil, "比现在还晚：对不上")
same(PressRules.ageMs(stamp: 5, nowNs: 5 * second, numer: 0, denom: 0), 4999.999995, "换算系数拿不到，纳秒的照样认")

var motion = ScrollMotion(last: at(0, 0), lastTime: 0)
var step = motion.move(to: at(1.6, -1.6), at: 0.016)
same([step.dx, step.dy], [1, -1], "只滚整数")
step = motion.move(to: at(3.2, -3.2), at: 0.032)
same([step.dx, step.dy], [2, -2], "零头留到下一次，不丢")
same(motion.vx.rounded(), 64, "松手速度是平滑过的：0.6 旧的 + 0.4 新的")
var burst = ScrollMotion(last: at(0, 0), lastTime: 0)
_ = burst.move(to: at(10, 0), at: 0)
same(burst.vx.rounded(), 1000, "两次挨得太近按 4ms 算，速度不会冲到无穷大")

var glide = ScrollMomentum(vx: 0, vy: 1200)
var steps = 0, first: Int32 = 0
while let s = glide.step() { if steps == 0 { first = s.dy }; steps += 1 }
same(first, 19, "惯性第一步：1200 × 0.95 ÷ 60")
same(steps, 71, "每步慢 5%，慢到 30 以下停")
same(ScrollMomentum(vx: 150, vy: 200).speed > ScrollMomentum.start, false, "正好 250 没有惯性")

print(failed == 0 ? "✅ 全部通过（\(passed) 项）" : "❌ \(failed) 项失败，\(passed) 项通过")
exit(failed == 0 ? 0 : 1)
