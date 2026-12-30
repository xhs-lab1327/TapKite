// ShelfTests — 胶囊架的规矩（AgentShelfRules、AgentShelfArrival）：1 分钟规则和长任务、变淡 / 归档、谁要找你、谁在前、
// 带字的胶囊和「+N」、下一个等你的、点别处、重启放回、跟着人换屏幕、按 / 拖 / 划。都是纯函数，时间直接给，不建卡片和窗口
//   scripts/test.sh ShelfTests
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
typealias R = AgentShelfRules
var passed = 0, failed = 0

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}
func check(_ ok: Bool, _ name: String, line: Int = #line) { eq(ok, true, name, line: line) }
func section(_ title: String, _ body: () -> Void) {
    let f0 = failed
    body()
    print("\(failed == f0 ? "·" : "✗") \(title)")
}

section("计不计时") {
    let running = R.Open(working: true)
    check(R.counts(.float, running), "手边在跑：计时")
    check(!R.counts(.float, R.Open()), "手边答完了：不计时，留在原处")
    check(R.counts(.float, R.Open(main: true)), "手边的主会话：答完了也计时")
    check(!R.counts(.float, R.Open(visible: false, working: true)), "看不见的不计时")
    check(R.counts(.expanded, R.Open(visible: false)), "右上角展开着的：不看在不在跑、看不看得见")
    for dock in [AgentDock.float, .expanded] {
        check(!R.counts(dock, R.Open(pinned: true, working: true)), "钉住的不计时")
        check(!R.counts(dock, R.Open(listening: true, working: true)), "正在说话不计时")
        check(!R.counts(dock, R.Open(carrying: true, working: true)), "正在指一处 / 截图不计时")
        check(!R.counts(dock, R.Open(dragging: true, working: true)), "正在拖动不计时")
        check(!R.counts(dock, R.Open(animating: true, working: true)), "正在飞不计时")
    }
    check(!R.counts(.shelf, running) && !R.counts(.archived, running), "收着的、归档的没有 1 分钟规则")
}

section("1 分钟规则和长任务") {
    let t = AgentShelfTiming()
    func at(_ s: CFTimeInterval, quiet: Bool = false, reply: CFTimeInterval = 0) -> R.Timed { R.timed(quiet: quiet, now: 1000 + s, idleSince: 1000, replyAt: 1000 + reply, t) }
    eq(at(0), .waiting(countdown: nil), "刚碰过")
    eq(at(52), .waiting(countdown: nil), "还剩 8 秒整：细线还没出")
    eq(at(54), .waiting(countdown: 0.75), "还剩 6 秒：细线剩四分之三")
    eq(at(60), .overdue, "满 1 分钟：收走")
    eq(at(4.9, quiet: true), .waiting(countdown: nil), "在用工具，不到 5 秒")
    eq(at(5, quiet: true), .longTask, "在用工具、5 秒没出新的回答：长任务")
    eq(at(7, quiet: true, reply: 3), .waiting(countdown: nil), "中间出过回答：从那时重新数 5 秒")
    eq(at(8, quiet: true, reply: 3), .longTask, "从那时起又满 5 秒")
    eq(at(4, quiet: true, reply: -50), .waiting(countdown: nil), "碰过比上次出回答晚：从碰的那下数")
}

section("变淡、归档") {
    func age(_ minutes: Double, keep: Bool = false, unseen: Bool = false, open: Bool = false, fade: Int = 30, archive: Int = 120) -> [Bool] {
        let a = R.aging(untouched: minutes * 60, keep: keep, unseen: unseen, outstanding: open, fadeMinutes: fade, archiveMinutes: archive, minute: 60)
        return [a.stale, a.archive]
    }
    eq(age(29), [false, false], "没到时间")
    eq(age(30), [true, false], "到了变淡的时间")
    eq(age(120), [true, true], "到了归档的时间")
    eq(age(120, open: true), [true, false], "没办完的变淡但不归档")
    eq(age(999, keep: true), [false, false], "钉住的、主会话都不变")
    eq(age(999, unseen: true), [false, false], "有没看过的不变淡也不归档")
    eq(age(999, fade: 0), [false, true], "变淡设成从不")
    eq(age(999, archive: 0), [true, false], "归档设成从不")
}

section("找你") {
    eq(R.attention(wants: true, flagged: false, flying: false, restoring: false), .raise, "变成要找你的那一下")
    eq(R.attention(wants: true, flagged: true, flying: false, restoring: false), .leave, "已经找过")
    eq(R.attention(wants: true, flagged: false, flying: true, restoring: false), .leave, "正在飞：落地再说")
    eq(R.attention(wants: false, flagged: true, flying: true, restoring: false), .clear, "不用找了：下次算新的")
    eq(R.attention(wants: true, flagged: false, flying: false, restoring: true), .leave, "正在放回：放好再说")
    eq(R.attention(wants: false, flagged: true, flying: false, restoring: true), .leave, "正在放回：标记也不动")
    eq(R.summon(.shelf, occupied: false), .expand, "没别的展开着：原地展开精简卡")
    eq(R.summon(.shelf, occupied: true), .blink, "另一张开着：在圆点上闪琥珀")
    eq(R.summon(.expanded, occupied: true), .restartClock, "展开着的重新计时")
    eq(R.summon(.float, occupied: false), .none, "手边的不动")
    eq(R.summon(.archived, occupied: false), .none, "归档的不动")
}

section("琥珀") {
    func amber(_ d: AgentDock = .shelf, restoring: Bool = false, needs: Bool = false, working: Bool = false, seen: Bool = true) -> Bool {
        R.isAmber(d, restoring: restoring, needsYou: needs, working: working, seen: seen)
    }
    check(!amber(), "做完看过")
    check(amber(seen: false), "做完没看")
    check(!amber(working: true, seen: false), "还在跑：没看也不算")
    check(amber(needs: true, working: true), "在跑、等你确认")
    check(!amber(restoring: true, needs: true, seen: false), "正在放回的先不算")
    check(!amber(.expanded, needs: true) && !amber(.float, seen: false), "只有收着的才闪")
}

section("谁在前") {
    func s(_ name: String, amber: Bool = false, working: Bool = false, attn: CFTimeInterval = 0, born: CFTimeInterval) -> (name: String, at: R.Standing) {
        (name, .init(rank: R.rank(amber: amber, working: working), attnAt: attn, born: born))
    }
    let list = [s("看过旧", born: 1), s("看过新", born: 9), s("在跑旧", working: true, born: 2), s("在跑新", working: true, born: 8),
                s("琥珀后到", amber: true, attn: 50, born: 3), s("琥珀先到", amber: true, working: true, attn: 40, born: 4)]
    eq(list.sorted { R.before($0.at, $1.at) }.map(\.name), ["琥珀先到", "琥珀后到", "在跑新", "在跑旧", "看过新", "看过旧"], "琥珀先到先排，然后在跑的、看过的都新的在前")
    let tie = [s("旧", amber: true, attn: 7, born: 1), s("新", amber: true, attn: 7, born: 2)]
    eq(tie.sorted { R.before($0.at, $1.at) }.map(\.name), ["新", "旧"], "同时变琥珀：新的在前")
}

section("带字的胶囊和「+N」") {
    func rack(_ n: Int, amber: Int = 0, expanded: Bool = false) -> [Int] {
        let r = R.rack(amber: (0..<n).map { $0 < amber }, expanded: expanded)
        return [r.lead ? 1 : 0, r.shown]
    }
    eq(rack(0), [0, 0], "一个也没有")
    eq(rack(1), [0, 1], "只是在跑 / 看过的：打头也只留图标")
    eq(rack(1, amber: 1), [1, 1], "等你的：带字")
    eq(rack(5, amber: 2), [1, 5], "打头那个不算在 4 个圆点里")
    eq(rack(5), [0, 5], "打头的只留图标也不算")
    eq(rack(7, amber: 1), [1, 5], "再多的进「+N」")
    eq(rack(4, amber: 4, expanded: true), [0, 4], "有展开着的：都是圆点")
    eq(rack(5, amber: 1, expanded: true), [0, 4], "有展开着的：最多 4 个")
}

section("下一个等你的") {
    final class Key {}
    let keys = (0..<5).map { _ in Key() }
    func w(_ i: Int, attn: CFTimeInterval) -> R.Waiter { .init(topic: "对话\(i)", bundleID: i == 2 ? nil : "app\(i)", attnAt: attn, target: ObjectIdentifier(keys[i])) }
    let all = [w(0, attn: 30), w(1, attn: 10), w(2, attn: 20), w(3, attn: 40)]
    eq(R.next(all, compact: false), AgentNextWaiting(topic: "对话1", count: 4, bundleIDs: ["app1", nil, "app0"], target: ObjectIdentifier(keys[1])), "等得最久的那个，图标最多 3 个")
    eq(R.next(all, compact: true), nil, "精简卡不显示")
    eq(R.next([], compact: false), nil, "没有别的在等")
}

section("点别处") {
    eq(R.outside(.float, visible: true, unfinished: true, compact: false), .shelve, "手边没办完：收到右上角")
    eq(R.outside(.float, visible: true, unfinished: false, compact: false), .close, "手边什么都没了：关闭")
    eq(R.outside(.float, visible: false, unfinished: true, compact: false), .ignore, "看不见的不动")
    eq(R.outside(.expanded, visible: true, unfinished: false, compact: false), .shelve, "右上角的完整卡：收回胶囊，不关")
    eq(R.outside(.expanded, visible: true, unfinished: true, compact: true), .ignore, "精简卡不理")
    eq(R.outside(.shelf, visible: false, unfinished: true, compact: false), .ignore, "收着的不动")
}

section("放回时的样子") {
    let all: [AgentShelfArrival] = [.running, .fresh, .seen, .unseen]
    eq(all.map(\.countsAsSeen), [true, false, true, false], "算不算看过")
    eq(all.map { $0.flagged(wants: true) }, [true, false, true, true], "只有刚做完没看的会再找你一次")
    eq(all.map { $0.flagged(wants: false) }, [false, false, false, false], "不用找你的都不记")
    eq(all.map(\.afterFailure), [.fresh, .unseen, .seen, .unseen], "接不上会话时")
}

section("在哪块屏幕") {
    eq(R.display(.shelf, active: 2, own: 1, screens: [1, 2]), 2, "收着的跟着人")
    eq(R.display(.shelf, active: 3, own: 1, screens: [1, 2]), 1, "人在的那块没了：用自己记的")
    eq(R.display(.shelf, active: nil, own: 1, screens: [1, 2]), 1, "还没定人在哪")
    eq(R.display(.expanded, active: 2, own: 1, screens: [1, 2]), 1, "展开着的留在它展开的那块")

    func follow(_ d: CGDirectDisplayID, from: CGDirectDisplayID?, pending: (id: CGDirectDisplayID, since: CFTimeInterval)? = nil, now: CFTimeInterval = 100, busy: Bool = false) -> R.Follow {
        R.follow(to: d, from: from, screens: [1, 2, 3], pending: pending, now: now, busy: busy)
    }
    eq(follow(1, from: nil), .settle, "还没定：马上定")
    eq(follow(1, from: 9), .settle, "原来那块拔了：马上定")
    eq(follow(1, from: 1, pending: (2, 90)), .stay, "还在原来那块")
    eq(follow(2, from: 1), .arrive, "刚到另一块")
    eq(follow(3, from: 1, pending: (2, 90)), .arrive, "等的时候又去了第三块：重新等")
    eq(follow(2, from: 1, pending: (2, 99.6)), .wait, "不到 0.5 秒")
    eq(follow(2, from: 1, pending: (2, 99.5)), .move, "满 0.5 秒：跟过去")
    eq(follow(2, from: 1, pending: (2, 90), busy: true), .wait, "正按着胶囊、有动画：先不换")
}

section("按、拖、划") {
    eq(R.pull(dx: 4, dy: 4), nil, "不到 6pt 还算点")
    eq(R.pull(dx: 10, dy: 2), .swipe, "往右：划走")
    eq(R.pull(dx: 10, dy: -7.9), .swipe, "偏一点还算往右")
    eq(R.pull(dx: 10, dy: 8), .drag, "太斜：拖出来")
    eq(R.pull(dx: -10, dy: 0), .drag, "往左：拖出来")
    eq(R.pull(dx: 0, dy: 10), .drag, "往下：拖出来")
    check(!R.swipedAway(70) && R.swipedAway(71), "划过 70pt 才移除")
    let v = CGRect(x: 100, y: 25, width: 1440, height: 875)
    eq(R.zoneRect(visible: v), CGRect(x: 1114, y: 27, width: 420, height: 60), "虚线框在右上角")
    check(R.inZone(CGPoint(x: 1101, y: 98), visible: v), "虚线框附近算拖进去")
    check(!R.inZone(CGPoint(x: 1100, y: 98), visible: v) && !R.inZone(CGPoint(x: 1101, y: 99), visible: v), "再远一点不算")
}

guard failed == 0 else { print("✗ \(failed) 条没过"); exit(1) }
print("✓ 全部通过：\(passed) 项")
