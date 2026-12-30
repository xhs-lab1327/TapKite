// TasksPageTests — 设置 · 自动任务页：从任务数据算出要显示什么（TasksDisplay：分组和排序、状态点（含需要处理、没跑成正在补救）、各种时间的说法、
// 7 天柱状图和统计、正在跑那一条、运行记录哪种能点开、重试 / 修任务的标签、详情最上面的提醒、探针的检查、内置的后台整理、空状态），
// 设置 TASKS_PAGE_SNAPSHOT_DIR=目录 时再把这一页按几种数据离屏画成 PNG（空清单、几条混合、有一条在跑、探针连续出错、需要处理、等重试，浅色深色各一份，外加最小窗口宽度一份）。
// 两份页面测试共用 TAPKITE_LIBRARY_FIXTURE_DIR=新目录，生成窗口测试的 memory、skills、tasks、history。已有目标目录不覆盖。
// ⚠️ 清单建在临时目录里（不碰 ~/tapkite/tasks）、不开 Agent 会话、不开窗口、不截屏：NSHostingView 不放进窗口，直接 cacheDisplay。
//   不用 ImageRenderer：它画不了 AppKit 撑着的控件（开关画成黄底禁止符号、ScrollView 里的内容是空的），看不出列表和开关排得对不对。
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI \
//     Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
//     Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/History.swift Sources/TaskStore.swift \
//     Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift Sources/TaskRecovery.swift Sources/DesignSystem.swift \
//     Sources/TasksDisplay.swift Sources/TasksPageRecords.swift Sources/TaskDetailView.swift Sources/TasksPage.swift Tests/TasksPageTests/main.swift -o build/tasks-page-tests && TASKS_PAGE_SNAPSHOT_DIR=/tmp/tapkite-settings ./build/tasks-page-tests
import Foundation
import AppKit
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
Log.toFile = false

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}

func section(_ title: String, _ body: () -> Void) {
    let p0 = passed, f0 = failed
    body()
    print("\(failed == f0 ? "✓" : "✗") \(title)（\(passed - p0) 过 / \(failed - f0) 失败）")
}

// MARK: - 工具

/// 固定时区，结果不随跑测试的机器变
let sh: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.calendar = sh
    f.timeZone = sh.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = s.count > 16 ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

/// 2026-12-03 是周四
let now = date("2026-12-03 10:24")

func task(_ utterance: String, _ trigger: TaskTrigger, enabled: Bool = true, created: String = "2026-11-20 09:00",
          permission: TaskPermission = .readOnly, context: TaskContext? = nil, _ state: (inout TaskState) -> Void = { _ in }) -> TapKiteTask {
    var s = TaskState()
    state(&s)
    return TapKiteTask(def: TaskDefinition(utterance: utterance, context: context, trigger: trigger, permission: permission,
                                       enabled: enabled, created: date(created)), state: s)
}

/// 一次运行：outcome 不写按 ok 和有没有对话记录推（成了、存了对话 = 有结果；成了、没存 = 没有新情况；没成 = 没跑成）
func run(_ id: UUID, _ at: String, ok: Bool = true, _ summary: String = "没有新情况", reason: String = "定时", duration: TimeInterval = 30,
         conversation: UUID? = nil, error: String? = nil) -> TaskRunRecord {
    TaskRunRecord(taskID: id, started: date(at), duration: duration, ok: ok, summary: summary, reason: reason,
                  stopReason: ok ? "end_turn" : "timeout", conversation: conversation, error: error)
}

func probeCheck(_ id: UUID, _ at: String, _ result: TaskProbeCheck.Result, _ note: String? = nil, items: Int = 0,
                filter: TaskProbeCheck.Filter? = nil, kept: Int? = nil, filterError: String? = nil) -> TaskProbeCheck {
    TaskProbeCheck(taskID: id, at: date(at), result: result, note: note, items: items, filter: filter, kept: kept, filterError: filterError)
}

let probe5 = TaskProbe(script: "probe.sh", interval: 300)

// MARK: - 分组和排序

section("分组：定时 / 条件 / 已停用；空组不出现；各组怎么排") {
    let late = task("每天九点看看仓库", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-04 09:00") }
    let soon = task("工作日六点列文档", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 18, minute: 0)) { $0.nextRun = date("2026-12-03 18:00") }
    let due = task("十点提醒我换墨盒", .once(date("2026-12-03 10:00"))) { $0.nextRun = date("2026-12-03 10:00") }
    let tieA = task("同一时刻 A", .daily(hour: 20, minute: 0), created: "2026-11-01 09:00") { $0.nextRun = date("2026-12-03 20:00") }
    let tieB = task("同一时刻 B", .daily(hour: 20, minute: 0), created: "2026-10-01 09:00") { $0.nextRun = date("2026-12-03 20:00") }
    let condNew = task("新的条件", .condition(probe5), created: "2026-12-01 09:00")
    let condOld = task("老的条件", .condition(probe5), created: "2026-11-01 09:00")
    let offOld = task("停用很久的", .daily(hour: 7, minute: 0), enabled: false, created: "2026-10-01 09:00") { $0.lastRun = date("2026-11-01 07:00") }
    let offJustRan = task("刚跑完的一次性", .once(date("2026-12-02 15:00")), enabled: false, created: "2026-11-30 09:00") { $0.lastRun = date("2026-12-02 15:00") }
    let offNever = task("建了就停用的", .daily(hour: 7, minute: 0), enabled: false, created: "2026-11-25 09:00")

    let g = TasksDisplay.groups([late, condNew, offOld, soon, tieA, offJustRan, due, condOld, tieB, offNever])
    eq(g.map(\.kind), [.timed, .condition, .disabled], "三组按这个顺序")
    eq(g.map(\.title), ["定时", "条件", "已停用"], "组名")
    eq(g[0].tasks.map(\.def.utterance), ["十点提醒我换墨盒", "工作日六点列文档", "同一时刻 B", "同一时刻 A", "每天九点看看仓库"],
       "定时：到点没跑的最上面，再按下一次先后；同一时刻按建的先后")
    eq(g[1].tasks.map(\.def.utterance), ["老的条件", "新的条件"], "条件：按建的先后")
    eq(g[2].tasks.map(\.def.utterance), ["刚跑完的一次性", "建了就停用的", "停用很久的"], "已停用：最近跑过 / 建的在上面")
    eq(TasksDisplay.groups([condNew]).map(\.kind), [.condition], "只有条件任务：只出现条件一组")
    eq(TasksDisplay.groups([offOld]).map(\.kind), [.disabled], "全停用了：只有已停用一组")
    check(TasksDisplay.groups([]).isEmpty, "空清单：没有组")
}

section("空状态：一条都没有才出现；保留语音示例") {
    eq(TasksDisplay.emptyTitle, "还没有自动任务", "这一页叫「自动任务」")
    check(TasksDisplay.isEmpty([]), "空清单")
    check(!TasksDisplay.isEmpty([task("停用的也算有", .daily(hour: 9, minute: 0), enabled: false)]), "只有停用的：不算空")
    check(TasksDisplay.emptyDetail.contains("双指长按") && TasksDisplay.emptyDetail.contains("每天早上九点"), "说怎么建：双指长按说「每天早上九点……」")
    check(TasksDisplay.emptyDetail.contains("了就告诉我"), "条件的说法：「……了就告诉我」")
    check(!TasksDisplay.emptyDetail.contains("新建") && !TasksDisplay.emptyDetail.contains("按钮"), "不提按钮建")
}

// MARK: - 状态点

section("状态点：在跑 > 停用 > 探针连续出错 > 上次没成 > 探针上次出错 > 正常") {
    let ok = task("正常的", .daily(hour: 9, minute: 0)) { $0.lastRun = date("2026-12-03 09:00"); $0.lastOK = true }
    eq(TasksDisplay.status(ok, running: false), .init(health: .ok, label: "正常"), "跑过、成了：正常")
    eq(TasksDisplay.status(ok, running: true), .init(health: .running, label: "正在跑"), "在跑")
    eq(TasksDisplay.status(task("新建的", .daily(hour: 9, minute: 0)), running: false), .init(health: .ok, label: "还没跑过"), "没跑过也算正常")
    let failedRun = task("上次没成", .daily(hour: 9, minute: 0)) { $0.lastRun = date("2026-12-03 09:00"); $0.lastOK = false }
    eq(TasksDisplay.status(failedRun, running: false), .init(health: .warn, label: "上次没成"), "上次没成：琥珀")
    let off = task("停用的", .daily(hour: 9, minute: 0), enabled: false) { $0.lastOK = false }
    eq(TasksDisplay.status(off, running: false), .init(health: .off, label: "已停用"), "停用的不管上次成没成")
    let broken = task("探针坏了", .condition(probe5)) { $0.probeErrors = 3; $0.lastProbe = date("2026-12-03 10:00"); $0.lastOK = false }
    eq(TasksDisplay.status(broken, running: false), .init(health: .danger, label: "探针连续出错 3 次"), "探针连续出错：红，压过上次没成")
    let two = task("探针错两次", .condition(probe5)) { $0.probeErrors = 2; $0.lastProbe = date("2026-12-03 10:00") }
    eq(TasksDisplay.status(two, running: false).health, .danger, "两次就算连续出错")
    let once = task("探针错一次", .condition(probe5)) { $0.probeErrors = 1; $0.lastProbe = date("2026-12-03 10:00") }
    eq(TasksDisplay.status(once, running: false), .init(health: .warn, label: "探针上次出错"), "出错一次：琥珀")
    let both = task("都有", .condition(probe5)) { $0.probeErrors = 1; $0.lastOK = false }
    eq(TasksDisplay.status(both, running: false).label, "上次没成", "上次没成排在探针出错一次前面")
    let probed = task("查过没跑过", .condition(probe5)) { $0.lastProbe = date("2026-12-03 10:20") }
    eq(TasksDisplay.status(probed, running: false).label, "正常", "查过就不算「还没跑过」")
    eq(TasksDisplay.Health.danger.tone, .danger, "红")
    eq(TasksDisplay.Health.running.tone, .accent, "在跑用琥珀（呼吸）")
    eq(TasksDisplay.Health.off.tone, .neutral, "停用灰")
}

let failA = TaskFailure(at: date("2026-12-03 09:00"), reason: "定时", kind: .timeout, error: "超过 20 分钟没做完，停掉了")
let failB = TaskFailure(at: date("2026-12-03 09:10"), reason: "重试", kind: .error, error: "会话没建起来（找不到 node）")

section("没跑成之后：需要处理（红）、等重试 / 等 Agent 修（琥珀）；左栏那一行、没跑顺的条数、详情最上面的提醒") {
    let attention = TaskAttention(since: date("2026-12-03 09:15"), why: "连着两次没跑成，Agent 查过也没修好。它的结论：「没修好：要重新登录」", conversation: UUID())
    let needs = task("需要处理的", .daily(hour: 9, minute: 0)) { $0.attention = attention; $0.lastOK = false; $0.nextRun = date("2026-12-04 09:00") }
    eq(TasksDisplay.status(needs, running: false), .init(health: .danger, label: "需要处理"), "需要处理：红")
    eq(TasksDisplay.status(needs, running: true).health, .running, "在跑压过需要处理")
    let broken = task("探针坏了也需要处理", .condition(probe5)) { $0.attention = attention; $0.probeErrors = 3 }
    eq(TasksDisplay.status(broken, running: false).label, "需要处理", "需要处理压过探针连续出错")
    let retrying = task("等重试", .daily(hour: 9, minute: 0)) {
        $0.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 10:34"), failures: [failA]); $0.lastOK = false; $0.nextRun = date("2026-12-04 09:00")
    }
    eq(TasksDisplay.status(retrying, running: false), .init(health: .warn, label: "没跑成，等着重试"), "等重试：琥珀")
    let repairing = task("等修", .daily(hour: 9, minute: 0)) { $0.recovery = TaskRecovery(step: .repair, failures: [failA, failB]) }
    eq(TasksDisplay.status(repairing, running: false).label, "重试也没成，等 Agent 修", "等修")
    let onceRetry = task("一次性的等重试", .once(date("2026-12-03 10:00")), enabled: false) { $0.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 10:30"), failures: [failA]) }
    eq(TasksDisplay.status(onceRetry, running: false).health, .warn, "一次性的跑过停用了，但还在补救：照样琥珀")
    let offWithChain = task("用户停用的", .daily(hour: 9, minute: 0), enabled: false) { $0.attention = attention }
    eq(TasksDisplay.status(offWithChain, running: false).health, .off, "周期任务停用了：灰（用户停用会清掉标记，这里只是兜底）")

    func sub(_ t: TapKiteTask, queued: Bool = false, autoRun: Bool = true) -> String {
        TasksDisplay.rowSubtitle(t, now: now, calendar: sh, running: false, queued: queued, autoRun: autoRun)
    }
    eq(sub(retrying), "每天 09:00 · 没跑成，10:34 重试", "左栏：什么时候重试（同一天只写钟点，一行放得下）")
    eq(sub(repairing), "每天 09:00 · 没跑成，等 Agent 修", "左栏：等修")
    eq(sub(onceRetry), "一次 · 今天 10:00 · 没跑成，10:30 重试", "一次性的也写")
    let overnight = task("跨天重试", .daily(hour: 23, minute: 55)) { $0.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-04 00:05"), failures: [failA]) }
    eq(sub(overnight), "每天 23:55 · 没跑成，明天 00:05 重试", "跨天的写明天")
    eq(sub(retrying, queued: true), "每天 09:00 · 排着队", "排着队的照写排着队")
    eq(sub(retrying, autoRun: false), "每天 09:00 · 暂停中", "总开关关着：暂停中")
    eq(sub(needs), "每天 09:00 · 下次 明天 09:00", "需要处理的照常写下次（照常跑；红点说明了要处理）")

    let o = TasksDisplay.overview(tasks: [needs, retrying, repairing, onceRetry, offWithChain], stats: TaskRunStats())
    eq(o.attention, 4, "没跑顺：需要处理的、正在补救的（含一次性的）；用户停用的不算")

    // 详情最上面的提醒
    let n = TasksDisplay.notice(needs, now: now, calendar: sh, autoRun: true)
    eq(n?.title, "需要处理", "标题")
    eq(n?.health, .danger, "红")
    eq(n?.lines.first, attention.why, "先写为什么")
    check(n?.lines.last?.hasPrefix("今天 09:15 汇报过。之后照常跑，再没跑成只记在下面的运行记录里：不重试、不叫 Agent 修、不再来找你。") == true, "什么时候汇报的、之后会怎样：\(n?.lines.last ?? "nil")")
    check(n?.lines.last?.contains("跑成一次、你改了这条任务，或者点「现在跑一次」跑成了，这个标记就去掉") == true, "怎么解除")
    eq(n?.conversation, attention.conversation, "汇报的对话能点开")
    eq(TasksDisplay.notice(needs, now: now, calendar: sh, autoRun: true) { _ in false }?.conversation, nil, "对话删了：不给点")
    let onceNeeds = task("一次性需要处理", .once(date("2026-12-03 09:00")), enabled: false) { $0.attention = attention }
    check(TasksDisplay.notice(onceNeeds, now: now, calendar: sh, autoRun: true)?.lines.last?.contains("一次性的已经停用，不会再自己跑") == true, "一次性的另一种说法")
    let r = TasksDisplay.notice(retrying, now: now, calendar: sh, autoRun: true)
    eq(r?.title, "没跑成，过会儿重试", "等重试的标题")
    eq(r?.lines, ["今天 09:00 定时那次没跑成 · 超时：超过 20 分钟没做完，停掉了", "今天 10:34 自动重试一次；重试也没成，就叫 Agent 查原因、修好再做一遍。"], "哪次怎么没成、接下来会怎样")
    eq(TasksDisplay.notice(retrying, now: now, calendar: sh, autoRun: false)?.lines.last, "后台自动运行关着，先不补。", "总开关关着")
    eq(TasksDisplay.notice(retrying, now: now, calendar: sh, autoRun: true, queued: true)?.lines.last, "排着队，轮到就跑。", "排着队")
    let due = task("到点了在等", .daily(hour: 9, minute: 0)) { $0.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 10:00"), failures: [failA]) }
    eq(TasksDisplay.notice(due, now: now, calendar: sh, autoRun: true)?.lines.last, "到点了，后台整理正在跑，等它做完就重试。", "到点了还没跑：在等后台整理")
    let m = TasksDisplay.notice(repairing, now: now, calendar: sh, autoRun: true)
    eq(m?.title, "重试也没成，等 Agent 修", "等修的标题")
    eq(m?.lines.count, 3, "两次各一行 + 接下来")
    check(m?.lines.last?.contains("修不好会把情况收在右上角告诉你") == true, "修不好会怎样")
    eq(TasksDisplay.notice(task("好好的", .daily(hour: 9, minute: 0)), now: now, calendar: sh, autoRun: true), nil, "没事：不出现")
    eq(TasksDisplay.notice(offWithChain, now: now, calendar: sh, autoRun: true), nil, "停用的：不出现")
}

// MARK: - 时间的说法

section("时间：今天 / 明天 / 后天 / 昨天 / 日期 / 带年份；几分钟前；耗时") {
    eq(TasksDisplay.when(date("2026-12-03 18:00"), now: now, calendar: sh), "今天 18:00", "今天")
    eq(TasksDisplay.when(date("2026-12-04 09:00"), now: now, calendar: sh), "明天 09:00", "明天")
    eq(TasksDisplay.when(date("2026-12-05 00:05"), now: now, calendar: sh), "后天 00:05", "后天")
    eq(TasksDisplay.when(date("2026-12-02 23:59"), now: now, calendar: sh), "昨天 23:59", "昨天")
    eq(TasksDisplay.when(date("2026-12-01 15:00"), now: now, calendar: sh), "12月1日 15:00", "再早写日期")
    eq(TasksDisplay.when(date("2026-12-07 09:00"), now: now, calendar: sh), "12月7日 09:00", "再晚写日期")
    eq(TasksDisplay.when(date("2027-01-04 09:00"), now: now, calendar: sh), "2027年1月4日 09:00", "不是今年的带年份")
    eq(TasksDisplay.when(date("2027-01-01 00:00"), now: date("2026-12-31 23:00"), calendar: sh), "明天 00:00", "跨年的明天还是明天")
    eq(TasksDisplay.ago(date("2026-12-03 10:23:40"), now: now, calendar: sh), "刚刚", "一分钟内：刚刚")
    eq(TasksDisplay.ago(date("2026-12-03 10:21"), now: now, calendar: sh), "3 分钟前", "几分钟前")
    eq(TasksDisplay.ago(date("2026-12-03 10:30"), now: now, calendar: sh), "刚刚", "时钟往回拨了也不写负数")
    eq(TasksDisplay.ago(date("2026-12-03 08:10"), now: now, calendar: sh), "今天 08:10", "一小时以上写时刻")
    eq(TasksDisplay.duration(0), "0 秒", "0 秒")
    eq(TasksDisplay.duration(12.4), "12 秒", "秒")
    eq(TasksDisplay.duration(60), "1 分钟", "整分钟")
    eq(TasksDisplay.duration(185), "3 分 5 秒", "分秒")
    eq(TasksDisplay.duration(3600), "1 小时", "整小时")
    eq(TasksDisplay.duration(3720), "1 小时 2 分", "小时分")
    eq(TasksDisplay.duration(-5), "0 秒", "负的当 0")
    eq(TasksDisplay.dayLabel(daysAgo: 6, now: now, calendar: sh), "11/27", "柱状图起始日期")
}

section("左栏一行：触发器 · 下次什么时候（条件任务：每 N 分钟查一次 · 上次什么时候查的）") {
    func sub(_ t: TapKiteTask, running: Bool = false, queued: Bool = false, autoRun: Bool = true) -> String {
        TasksDisplay.rowSubtitle(t, now: now, calendar: sh, running: running, queued: queued, autoRun: autoRun)
    }
    let daily = task("每天九点", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-04 09:00") }
    eq(sub(daily), "每天 09:00 · 下次 明天 09:00", "每天")
    let weekly = task("工作日六点", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 18, minute: 0)) { $0.nextRun = date("2026-12-03 18:00") }
    eq(sub(weekly), "工作日 18:00 · 下次 今天 18:00", "工作日")
    let some = task("周一三", .weekly(weekdays: [3, 1], hour: 8, minute: 30)) { $0.nextRun = date("2026-12-07 08:30") }
    eq(sub(some), "每周一、三 08:30 · 下次 12月7日 08:30", "每周几")
    let overdue = task("到点了", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-03 09:00") }
    eq(sub(overdue), "每天 09:00 · 已到计划时间，尚未执行", "到点没跑（有对话在跑）")
    let idle = task("空闲时", .dailyIdle(afterHour: 4, idleMinutes: 10)) { $0.nextRun = date("2026-12-03 04:00") }
    eq(sub(idle), "每天 4:00 后空闲时 · 等你走开 10 分钟", "某点后空闲：到点了在等空闲")
    let idleTomorrow = task("空闲时", .dailyIdle(afterHour: 4, idleMinutes: 10)) { $0.nextRun = date("2026-12-04 04:00") }
    eq(sub(idleTomorrow), "每天 4:00 后空闲时 · 下次 明天 04:00", "某点后空闲：今天跑过了")
    let once = task("一次性", .once(date("2026-12-05 15:00"))) { $0.nextRun = date("2026-12-05 15:00") }
    eq(sub(once), "一次 · 后天 15:00", "一次性：时刻只写一遍")
    let onceDone = task("跑过的一次性", .once(date("2026-12-01 15:00")), enabled: false) { $0.lastRun = date("2026-12-01 15:00") }
    eq(sub(onceDone), "一次 · 12月1日 15:00 · 跑过了", "跑过的一次性")
    let off = task("停用的", .daily(hour: 9, minute: 0), enabled: false) { $0.lastRun = date("2026-12-02 09:00") }
    eq(sub(off), "每天 09:00 · 上次 昨天 09:00", "停用的：写上次")
    eq(sub(task("停用没跑过", .daily(hour: 9, minute: 0), enabled: false)), "每天 09:00 · 没跑过", "停用没跑过")
    let cond = task("条件", .condition(probe5)) { $0.lastProbe = date("2026-12-03 10:21") }
    eq(sub(cond), "每 5 分钟查一次 · 3 分钟前查过", "条件：上次什么时候查的")
    func card(_ t: TapKiteTask, autoRun: Bool = true) -> String {
        TasksDisplay.cardSubtitle(t, now: now, calendar: sh, running: false, queued: false, autoRun: autoRun)
    }
    eq(card(cond), "每 5 分钟查一次 · 3 分钟前查过", "条件卡直接显示最近检查")
    eq(card(task("等待首次检查", .condition(probe5))), "每 5 分钟查一次 · 还没查过", "首次检查前不虚构上次时间")
    eq(card(daily), "每天 09:00 · 下次 明天 09:00", "定时卡直接显示下一次运行时间")
    eq(card(once), "一次 · 后天 15:00", "一次性任务不重复下次时间")
    eq(card(daily, autoRun: false), "每天 09:00", "全局暂停时不承诺下次运行时间")
    eq(sub(task("条件", .condition(TaskProbe(script: "p.sh", interval: 3600)))), "每 1 小时查一次 · 还没查过", "条件：还没查过")
    eq(sub(task("条件", .condition(TaskProbe(script: "p.sh", interval: 45)))), "每 45 秒查一次 · 还没查过", "秒")
    eq(sub(daily, autoRun: false), "每天 09:00 · 暂停中", "总开关关着：不写下次")
    eq(sub(cond, autoRun: false), "每 5 分钟查一次 · 暂停中", "总开关关着：条件也暂停")
    eq(sub(daily, running: true), "每天 09:00 · 正在跑", "在跑")
    eq(sub(cond, queued: true), "每 5 分钟查一次 · 排着队", "排着")
    eq(sub(off, running: true), "每天 09:00 · 正在跑", "停用着手动跑：照样写正在跑")
    let r = TasksDisplay.row(daily, now: now, calendar: sh, running: false, queued: false, autoRun: true)
    eq(r.title, "每天九点", "标题是那句话")
    check(r.enabled && r.status.health == .ok, "开关、状态点")
}

section("右栏：什么时候跑、在哪说的、允许做到哪一步、筛选标准") {
    let daily = task("每天九点", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-04 09:00"); $0.lastRun = date("2026-12-03 09:00") }
    let s1 = TasksDisplay.schedule(daily, now: now, calendar: sh, autoRun: true)
    eq(s1.main, "每天 09:00", "主句是触发器")
    eq(s1.sub, "下次 明天 09:00 · 上次跑 今天 09:00", "下次 · 上次")
    eq(TasksDisplay.schedule(daily, now: now, calendar: sh, autoRun: false).sub, "后台自动运行关着，先不跑 · 上次跑 今天 09:00", "总开关关着")
    let cond = task("条件", .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在给我派活"))) { $0.lastRun = date("2026-12-02 14:20") }
    let s2 = TasksDisplay.schedule(cond, now: now, calendar: sh, autoRun: true)
    eq(s2.main, "探针查到新东西、过了筛选就跑", "条件：主句")
    eq(s2.sub, "每 5 分钟查一次 · 一直盯着 · 上次跑 昨天 14:20", "条件：副句（盯到什么时候）")
    eq(TasksDisplay.schedule(task("不筛", .condition(probe5)), now: now, calendar: sh, autoRun: true).main, "探针查到新东西就跑", "不筛")
    let onceCond = task("等 #12 合并了告诉我", .condition(TaskProbe(script: "probe.sh", interval: 600, stopAfterHit: true)))
    eq(TasksDisplay.schedule(onceCond, now: now, calendar: sh, autoRun: true).sub, "每 10 分钟查一次 · 命中一次后停用", "只等一次的：写命中一次后停用")
    let withNote = task("今晚再把这个文件夹理一下", .once(date("2026-12-03 21:00")), context: TaskContext(app: "访达", note: "  这个文件夹 = ~/Downloads/项目资料\n"))
    eq(TasksDisplay.noteText(withNote.def), "这个文件夹 = ~/Downloads/项目资料", "说明（原话里的「这个」指什么）")
    eq(TasksDisplay.noteText(task("x", .daily(hour: 9, minute: 0), context: TaskContext(app: "终端", note: " ")).def), nil, "空的说明不显示")
    eq(TasksDisplay.noteText(task("x", .daily(hour: 9, minute: 0)).def), nil, "没有上下文")
    let onceDone = task("跑过的一次性", .once(date("2026-12-01 15:00")), enabled: false) { $0.lastRun = date("2026-12-01 15:00") }
    eq(TasksDisplay.schedule(onceDone, now: now, calendar: sh, autoRun: true).sub, "跑过了，不会再跑 · 上次跑 12月1日 15:00", "跑过的一次性")
    var blocked = daily
    blocked.state.lastOK = false
    blocked.state.attention = TaskAttention(since: now, why: "本次未执行", conversation: nil, needsService: true)
    let attempted = TasksDisplay.schedule(blocked, now: now, calendar: sh, autoRun: true)
    eq(attempted.sub, "下次 明天 09:00 · 上次尝试 今天 09:00", "受阻显示尝试时间，保留下次计划")
    eq(TasksDisplay.cardSubtitle(blocked, now: now, calendar: sh, running: false, queued: false, autoRun: true),
       "每天 09:00 · 上次未能启动 AI", "列表不把服务受阻说成一次运行")
    var blockedOnce = onceDone
    blockedOnce.state.lastOK = false
    blockedOnce.state.attention = blocked.state.attention
    eq(TasksDisplay.schedule(blockedOnce, now: now, calendar: sh, autoRun: true).sub,
       "本次未执行，不会自动补跑 · 上次尝试 12月1日 15:00", "一次性受阻明确不会补跑")
    check(!TasksDisplay.rowSubtitle(blockedOnce, now: now, calendar: sh, running: false, queued: false, autoRun: true)
        .contains("跑过了"), "一次性受阻不能回落到成功说明")
    eq(TasksDisplay.schedule(task("停用", .daily(hour: 9, minute: 0), enabled: false), now: now, calendar: sh, autoRun: true).sub, "停用了，不会自己跑", "停用的")
    let idle = task("空闲", .dailyIdle(afterHour: 4, idleMinutes: 10)) { $0.nextRun = date("2026-12-03 04:00") }
    eq(TasksDisplay.schedule(idle, now: now, calendar: sh, autoRun: true).sub, "到点了，等你走开 10 分钟就跑", "空闲的到点了")

    let withApp = task("x", .daily(hour: 9, minute: 0), created: "2026-12-01 09:12", context: TaskContext(app: "终端"))
    eq(TasksDisplay.origin(withApp.def, now: now, calendar: sh), "12月1日 09:12 在「终端」里说的", "什么时候在哪说的")
    eq(TasksDisplay.origin(task("x", .daily(hour: 9, minute: 0), created: "2026-12-03 08:00").def, now: now, calendar: sh), "今天 08:00 说的", "没有应用")
    var old = withApp.def; old.created = Date(timeIntervalSince1970: 0); old.context = nil
    eq(TasksDisplay.origin(old, now: now, calendar: sh), "", "手改的文件缺了创建时间：不写")

    let ro = TasksDisplay.permission(.readOnly)
    eq(ro.tag, "只读", "只读档")
    check(ro.detail.contains("不发消息") && ro.detail.contains("自己的工作目录"), "只读档说清能做什么、不能做什么")
    let gr = TasksDisplay.permission(.granted("可以直接移动下载文件夹里的文件"))
    eq(gr.tag, "已授权", "授权档与列表一致")
    eq(gr.detail, "可以直接移动下载文件夹里的文件。其余操作按只读处理。", "写明放行了什么")
    eq(TasksDisplay.permission(TaskPermission(level: .granted, grant: " ")).detail, "没有填写具体授权范围。其余操作按只读处理。", "放行档没写放行什么")
    eq(TasksDisplay.filterText(TaskProbe(script: "p.sh", interval: 60, filter: "是不是在给我派活")), "再筛一道：「是不是在给我派活」", "筛选标准")
    eq(TasksDisplay.filterText(TaskProbe(script: "p.sh", interval: 60, filter: "  ")), "不另外筛：探针查到就跑", "没写筛选")
}

section("探针：最近的检查（十来次，连着没命中的折起来）、连续出错、还没查过") {
    let id = UUID()
    var s = TaskState()
    check(TasksDisplay.checkRows([], state: s, now: now, calendar: sh).isEmpty, "没查过：空列表")
    eq(TasksDisplay.probeEmptyText(enabled: true, autoRun: true), "还没查过，查了会出现在这里", "没查过")
    eq(TasksDisplay.probeEmptyText(enabled: true, autoRun: false), "还没查过；后台自动运行关着，探针先不查", "总开关关着")
    eq(TasksDisplay.probeEmptyText(enabled: false, autoRun: true), "还没查过；停用着，探针不查", "停用着")
    // 没有检查记录、运行状态里有最近一次：拿那一次顶上
    s.lastProbe = date("2026-12-03 10:21"); s.lastProbeNote = "没有新文件"
    eq(TasksDisplay.checkRows([], state: s, now: now, calendar: sh), [.check(.init(when: "3 分钟前", result: .miss, note: "没有新文件"))], "没记录：用运行状态里的那一次")
    eq(TasksDisplay.probeStreak(s) == nil, true, "没出错：不写连续出错")
    s.probeErrors = 1; s.lastProbeNote = "退出码 6：curl: (6)\nCould not resolve host"
    eq(TasksDisplay.checkRows([], state: s, now: now, calendar: sh).first, .check(.init(when: "3 分钟前", result: .error, note: "退出码 6：curl: (6) Could not resolve host")),
       "出错的一次：换行压成一行")
    eq(TasksDisplay.probeStreak(s)?.health, .warn, "出错一次：琥珀")
    s.probeErrors = 3
    eq(TasksDisplay.probeStreak(s)?.text, "连续出错 3 次", "连续出错")
    eq(TasksDisplay.probeStreak(s)?.health, .danger, "连续出错：红")

    // 一条条的检查记录（新的在前）
    func one(_ c: TaskProbeCheck) -> TasksDisplay.ProbeCheck { TasksDisplay.probeCheck(c, now: now, calendar: sh) }
    eq(one(probeCheck(id, "2026-12-03 10:21", .miss, "没有新文件")), .init(when: "3 分钟前", result: .miss, note: "没有新文件"), "没命中：那句话")
    eq(one(probeCheck(id, "2026-12-03 10:21", .miss)).note, "没有新的", "没命中、没写：没有新的")
    eq(one(probeCheck(id, "2026-12-03 10:21", .error)).note, "出错了，没说原因", "出错没写原因")
    eq(one(probeCheck(id, "2026-12-03 10:21", .hit, "2 个新 PDF", items: 2)).note, "命中 2 条：2 个新 PDF", "命中：几条、探针说的")
    eq(one(probeCheck(id, "2026-12-03 10:21", .hit, "3 条新回复", items: 3, filter: .passed, kept: 1)).note, "命中 3 条：3 条新回复 · 筛完留下 1 条", "筛过")
    eq(one(probeCheck(id, "2026-12-03 10:21", .hit, items: 1, filter: .rejected, kept: 0)).note, "命中 1 条 · 筛选没过，不处理", "筛选没过")
    eq(one(probeCheck(id, "2026-12-03 10:21", .hit, items: 2, filter: .failed, filterError: "Claude Code 没登录")).note, "命中 2 条 · 没筛成，全交下去了（Claude Code 没登录）", "没筛成")
    eq(one(probeCheck(id, "2026-12-03 10:21", .hit, "现价 289", filter: .passed)).note, "命中：现价 289 · 过了筛选", "没列条目的命中")
    eq(one(probeCheck(id, "2026-12-03 10:21", .miss, String(repeating: "长", count: 300))).note.count, 161, "太长截到 160 字")

    // 折叠：一串连着没命中的，留最新那次，后面两次以上折成一行
    var checks: [TaskProbeCheck] = []
    checks.append(probeCheck(id, "2026-12-03 10:21", .miss, "没有新文件"))
    for m in stride(from: 16, through: 1, by: -5) { checks.append(probeCheck(id, "2026-12-03 10:\(String(format: "%02d", m))", .miss, "没有新文件")) }   // 10:16 10:11 10:06 10:01
    checks.append(probeCheck(id, "2026-12-03 09:56", .hit, "1 个新 PDF", items: 1))
    checks.append(probeCheck(id, "2026-12-03 09:51", .miss, "没有新文件"))
    checks.append(probeCheck(id, "2026-12-03 09:46", .miss, "没有新文件"))     // 只多一次：不折
    checks.append(probeCheck(id, "2026-12-03 09:41", .error, "退出码 6"))
    checks.append(probeCheck(id, "2026-12-03 09:36", .error, "退出码 6"))     // 出错的不折
    let rows = TasksDisplay.checkRows(checks, state: TaskState(), now: now, calendar: sh)
    eq(rows.count, 7, "10 次检查列成 7 行")
    eq(rows[0], .check(.init(when: "3 分钟前", result: .miss, note: "没有新文件")), "最新那次照列")
    eq(rows[1], .quietRun(count: 4, since: "23 分钟前"), "后面 4 次没命中折成一行，写最早那次的时间")
    eq(TasksDisplay.quietRunText(count: 4, since: "23 分钟前"), "之前 4 次都没命中 · 23 分钟前 起", "折起来那一行的说法")
    eq(rows[2], .check(.init(when: "28 分钟前", result: .hit, note: "命中 1 条：1 个新 PDF")), "命中的照列")
    func result(_ r: TasksDisplay.CheckRow) -> TasksDisplay.ProbeCheck.Result? {
        if case .check(let c) = r { return c.result }
        return nil
    }
    eq(rows[3...4].map(result), [TasksDisplay.ProbeCheck.Result.miss, .miss], "只多一次没命中：不折")
    eq(rows[5...6].map(result), [TasksDisplay.ProbeCheck.Result.error, .error], "出错的一次一行，不折")
    let many = (0..<40).map { probeCheck(id, "2026-12-03 10:00", $0 % 2 == 0 ? .hit : .error, "x", items: 1) }
    eq(TasksDisplay.checkRows(many, state: TaskState(), now: now, calendar: sh).count, TasksDisplay.checkRowLimit, "最多列 12 行")
    let quiet = (0..<200).map { _ in probeCheck(id, "2026-12-02 10:00", .miss, "没有新的") }
    eq(TasksDisplay.checkRows(quiet, state: TaskState(), now: now, calendar: sh).count, 2, "一直没命中：一行 + 之前 199 次")
}

section("运行记录：有结果的能点开、没有新情况的轻一行不能点、没跑成的标出来带报错；时间 · 原因 · 耗时") {
    let id = UUID(), conv = UUID()
    let a = TasksDisplay.runRow(run(id, "2026-12-03 09:00", "有 2 个新 issue", duration: 42, conversation: conv), now: now, calendar: sh)
    eq(a.meta, "今天 09:00 · 定时 · 42 秒", "时间 · 原因 · 耗时")
    eq(a.kind, .result, "存了对话：有结果")
    check(a.hasResult && a.conversation == conv, "能点开")
    let b = TasksDisplay.runRow(run(id, "2026-12-02 09:00", duration: 12), now: now, calendar: sh)
    eq(b.kind, .nothing, "没有新情况")
    check(!b.hasResult && b.error == nil, "不能点，没有报错")
    eq(b.summary, "没有新情况", "摘要照写")
    let gone = TasksDisplay.runRow(run(id, "2026-12-02 09:00", conversation: conv), now: now, calendar: sh) { _ in false }
    check(!gone.hasResult && gone.kind == .result, "对话记录删掉了：还是有结果的那种，只是不能点")
    let noHistory = TasksDisplay.runRow(TaskRunRecord(taskID: id, started: date("2026-12-02 09:00"), duration: 30, ok: true, summary: "有 1 个新 issue",
                                                      reason: "定时", outcome: .result), now: now, calendar: sh)
    check(noHistory.kind == .result && !noHistory.hasResult, "有结果、当时没开对话记录：有结果、不能点")
    let failed = TasksDisplay.runRow(run(id, "2026-12-02 09:00", ok: false, "没跑完：会话没建起来（找不到 node）", duration: 3, error: "会话没建起来（找不到 node）"), now: now, calendar: sh)
    eq(failed.kind, .failed, "没跑成")
    eq(failed.error, nil, "报错已经在摘要里：不重复")
    let probeBroken = TasksDisplay.runRow(run(id, "2026-12-02 09:00", ok: false, "探针连续 3 次出错：退出码 6", reason: "探针出错", duration: 0,
                                              error: "退出码 6：curl: (6) Could not resolve host: shop.example.com"), now: now, calendar: sh)
    eq(probeBroken.error, "退出码 6：curl: (6) Could not resolve host: shop.example.com", "摘要里没写全的报错：另起一行")
    let notified = TasksDisplay.runRow(run(id, "2026-12-02 09:00", ok: false, "没跑完：停掉了", conversation: conv), now: now, calendar: sh)
    check(notified.kind == .failed && notified.hasResult, "放回过右上角的没跑成（手动的、修任务没修好的汇报）：能点开")
    let interrupted = TasksDisplay.runRow(run(id, "2026-11-29 13:20", ok: false, "上次跑到一半 TapKite 退出了，这次没跑完", reason: "中断", duration: 0), now: now, calendar: sh)
    eq(interrupted.meta, "11月29日 13:20 · 中断", "中断的不写耗时（不知道跑了多久）")
    check(!interrupted.ok && interrupted.kind == .failed, "没成")
    eq(TasksDisplay.runRow(run(id, "2026-12-03 09:00", ok: false, " "), now: now, calendar: sh).summary, "没成", "没写摘要：成了 / 没成")
    eq(TasksDisplay.runRow(run(id, "2026-12-03 09:00", reason: "补跑", duration: 185), now: now, calendar: sh).meta, "今天 09:00 · 补跑 · 3 分 5 秒", "补跑")
    // 重试、修任务：带标签，一眼看得出是 TapKite 自己补救的那几轮
    let retry = TasksDisplay.runRow(run(id, "2026-12-03 09:10", "没有新 issue", reason: "重试", duration: 20), now: now, calendar: sh)
    eq(retry.tag, "重试", "重试带标签")
    eq(retry.meta, "今天 09:10 · 20 秒", "标签上写了，时间那行不再写原因")
    let fix = TasksDisplay.runRow(run(id, "2026-12-03 09:12", ok: false, "没修好：要重新登录", reason: "修任务", duration: 90, conversation: conv,
                                      error: "Agent 查过，没修好"), now: now, calendar: sh)
    eq(fix.tag, "修任务", "修任务带标签")
    check(fix.kind == .failed && fix.hasResult, "没修好的汇报能点开")
    eq(fix.error, "Agent 查过，没修好", "报错另起一行")
    eq(TasksDisplay.runRow(run(id, "2026-12-03 09:12", reason: "修探针"), now: now, calendar: sh).tag, "修探针", "修探针也带（同一类）")
    eq(TasksDisplay.runRow(run(id, "2026-12-03 09:00"), now: now, calendar: sh).tag, nil, "到点的不带")
}

// MARK: - 统计

section("统计：7 天柱状图、做成率、没跑顺的条数（汇总在 TaskStore.runStats / TaskRunStats）") {
    let a = task("每天九点", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-04 09:00"); $0.lastOK = true }
    let b = task("工作日六点", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 18, minute: 0)) { $0.lastOK = false; $0.nextRun = date("2026-12-03 18:00") }
    let c = task("条件", .condition(probe5)) { $0.probeErrors = 2 }
    let d = task("停用的", .daily(hour: 7, minute: 0), enabled: false) { $0.lastOK = false }
    let runs = [
        run(a.id, "2026-12-03 09:00"), run(a.id, "2026-12-03 00:00"),        // 今天两次（零点整算今天）
        run(a.id, "2026-12-02 23:59", ok: false, "没跑完"),                    // 昨天
        run(b.id, "2026-11-27 18:00"),                                          // 6 天前：最左一根
        run(b.id, "2026-11-26 18:00", ok: false, "没跑完"),                   // 7 天前：不算
        run(c.id, "2026-12-01 14:20"), run(c.id, "2026-12-01 15:00"), run(c.id, "2026-12-01 16:00"),
        run(c.id, "2026-12-04 09:00"),                                          // 将来的（时钟拨回去过）：不算
    ]
    func stats(_ r: [TaskRunRecord], days: Int = 7) -> TaskRunStats { TaskRunStats.make(r, now: now, calendar: sh, days: days) }
    eq(stats(runs).daily, [1, 0, 0, 0, 3, 1, 2], "每天几次，最后一根是今天")
    eq(stats([]).daily, [0, 0, 0, 0, 0, 0, 0], "没跑过：7 个 0")
    eq(stats(runs, days: 14).daily.count, 14, "天数可以改")
    let o = TasksDisplay.overview(tasks: [a, b, c, d], stats: stats(runs))
    eq([o.timed, o.condition, o.disabled], [2, 1, 1], "定时 2、条件 1、停用 1")
    eq(o.runs, 7, "7 天里 7 次")
    eq(o.failed, 1, "7 天外没成的不算")
    eq(o.okRate, 85, "做成率往下取整（6/7 = 85.7）")
    eq(o.attention, 2, "没跑顺：上次没成的、探针连续出错的；停用的不算")
    eq(TasksDisplay.runsTrailing(o), "共 7 次", "柱状图右上角只写总数（没成几次看做成率）")
    eq(TasksDisplay.overview(tasks: [a], stats: stats([])).okRate, nil, "没跑过：没有做成率（不写 0%）")
    var many = (0..<299).map { _ in run(a.id, "2026-12-03 09:00") }
    many.append(run(a.id, "2026-12-03 09:00", ok: false))
    eq(TasksDisplay.overview(tasks: [a], stats: stats(many)).okRate, 99, "300 次错 1 次是 99，不是 100")
    let mixed = [run(a.id, "2026-12-03 09:00", conversation: UUID()), run(a.id, "2026-12-02 09:00"), run(a.id, "2026-12-01 09:00", ok: false)]
    eq([stats(mixed).results, stats(mixed).nothing, stats(mixed).failed], [1, 1, 1], "有结果、没有新情况、没跑成各数各的")
    eq(stats(mixed).okRate, 66, "「没有新情况」也算做成")
}

section("状态卡那一句、正在跑那一条") {
    let a = task("每天九点看看仓库有没有新 issue，有的话按标签分好类", .daily(hour: 9, minute: 0)) {
        $0.nextRun = date("2026-12-04 09:00"); $0.runningSince = date("2026-12-03 10:21")
    }
    let b = task("工作日六点", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 18, minute: 0)) { $0.nextRun = date("2026-12-03 18:00") }
    let c = task("条件", .condition(probe5))
    let off = task("停用的", .daily(hour: 7, minute: 0), enabled: false)
    eq(TasksDisplay.statusLine(autoRun: true, tasks: [a, b, c], now: now, calendar: sh), "下一次 今天 18:00", "最快到的那次")
    eq(TasksDisplay.nextUp([a, b, c])?.task.id, b.id, "最快到的是 b")
    eq(TasksDisplay.statusLine(autoRun: false, tasks: [a, b], now: now, calendar: sh), "已暂停：到点、条件满足都不跑", "关着")
    eq(TasksDisplay.statusLine(autoRun: true, tasks: [c, off], now: now, calendar: sh), "条件满足时自己跑", "只有条件任务")
    eq(TasksDisplay.statusLine(autoRun: true, tasks: [off], now: now, calendar: sh), "都停用了，不会自己跑", "全停用了")
    let due = task("到点了", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-03 09:00") }
    eq(TasksDisplay.statusLine(autoRun: true, tasks: [due, b], now: now, calendar: sh), "有任务已到计划时间，尚未执行", "有到点没跑的")

    let tasks = [a, b, c]
    check(TasksDisplay.activity(current: nil, queue: [], tasks: tasks, now: now) == nil, "没在跑也没排：不出现")
    let manual = TaskFiring(taskID: a.id, reason: .manual, queuedAt: date("2026-12-03 10:21"))
    let queued = [TaskFiring(taskID: b.id, reason: .manual, queuedAt: now), TaskFiring(taskID: c.id, reason: .condition(TaskConditionHit()), queuedAt: now)]
    let act = TasksDisplay.activity(current: manual, queue: queued, tasks: tasks, now: date("2026-12-03 10:24:20"))
    eq(act?.runningID, a.id, "哪条在跑")
    eq(act?.title, "正在跑「每天九点看看仓库有没有新 issue，有的话按标…」", "那句话截到 24 字")
    eq(act?.detail, "手动 · 已经跑了 3 分 20 秒 · 后面还排着 2 条", "原因 · 跑了多久 · 排着几条")
    let late = TaskFiring(taskID: a.id, reason: .schedule(due: date("2026-12-03 09:00")), queuedAt: now)
    eq(TasksDisplay.activity(current: late, queue: [], tasks: tasks, now: date("2026-12-03 10:24:20"))?.detail, "补跑 · 已经跑了 3 分 20 秒", "晚了按开始跑的时刻算补跑；没排着的不写")
    let waiting = TasksDisplay.activity(current: nil, queue: queued, tasks: tasks, now: now)
    eq(waiting?.runningID, nil, "只是排着")
    eq(waiting?.title, "排着 2 条", "排着几条")
    eq(waiting?.detail, "有对话正在进行，等它做完再跑", "为什么在等")
    let ghost = TaskFiring(taskID: UUID(), reason: .manual, queuedAt: now)
    eq(TasksDisplay.activity(current: ghost, queue: [], tasks: tasks, now: now)?.title, "正在跑一条已经删掉的任务", "跑着时被删了")
}

section("内置：后台整理记忆（时间规则、上次运行、关着 / 没开记录 / 正在整理）") {
    var d = TasksDisplay.Dream(enabled: true, hour: 4, keepHistory: true, running: false, lastRun: date("2026-12-03 04:12"))
    let r = TasksDisplay.dreamRow(d, now: now, calendar: sh)
    eq(r.title, "后台整理记忆", "名字")
    eq(r.subtitle, "每天 4:00 后空闲时 · 上次 今天 04:12", "时间规则 · 上次")
    eq(r.health, .ok, "正常")
    check(r.help.contains(ReportScheduleCopy.catchUp), "仅内置整理另有唤醒后的补做规则")
    check(r.help.hasPrefix("每天 4:00 以后第一次空闲（10 分钟没动）"), "悬停看完整规则（和任务的说法一样）")
    d.hour = 22; d.lastRun = nil
    eq(TasksDisplay.dreamRow(d, now: now, calendar: sh).subtitle, "每天 22:00 后空闲时 · 还没整理过", "改了钟点、还没整理过")
    d.running = true
    eq(TasksDisplay.dreamRow(d, now: now, calendar: sh).health, .running, "正在整理")
    d.running = false; d.enabled = false; d.lastRun = date("2026-11-30 04:20")
    eq(TasksDisplay.dreamRow(d, now: now, calendar: sh).subtitle, "自动整理已关闭 · 上次 11月30日 04:20", "关着")
    eq(TasksDisplay.dreamRow(d, now: now, calendar: sh).health, .off, "关着灰")
    d.enabled = true; d.keepHistory = false
    let paused = TasksDisplay.dreamRow(d, now: now, calendar: sh)
    eq(paused.subtitle, ReportScheduleCopy.paused, "关闭记录保存后仅暂停自动整理")
    eq(paused.health, .off, "暂停时无启用状态")
    check(paused.help.contains(ReportScheduleCopy.manual) && paused.help.contains(ReportScheduleCopy.resume), "说明手动范围和恢复条件")
    check(!paused.help.contains("22:00") && !paused.help.contains("语音记录页"), "不承诺下次时间或指向旧入口")
    d.running = true
    let manual = TasksDisplay.dreamRow(d, now: now, calendar: sh)
    eq(manual.health, .running, "手动运行不被暂停文案遮盖")
    eq(manual.subtitle, "正在整理…", "显示本次实际进度")
    check(manual.help.contains(ReportScheduleCopy.paused) && !manual.help.contains("每天"), "运行时不误报每日计划")
    d.running = false; d.enabled = false
    let disabled = TasksDisplay.dreamRow(d, now: now, calendar: sh)
    check(disabled.subtitle.hasPrefix(ReportScheduleCopy.disabled), "两个开关均关闭时显示已关闭")
    check(disabled.help.contains(ReportScheduleCopy.manual) && !disabled.help.contains(ReportScheduleCopy.resume), "恢复记录保存不会替用户开启自动整理")
}

// MARK: - 离屏渲染

final class HoldingRunner: TaskRunner {
    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void) {}
    func cancel() {}
}

final class Clock {
    var t: Date
    init(_ t: Date) { self.t = t }
    var task: TaskClock { TaskClock(now: { [unowned self] in self.t }, calendar: sh) }
}

let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-tasks-page-\(UUID().uuidString.prefix(8))", isDirectory: true)

struct Scene {
    let store: TaskStore
    let scheduler: TaskScheduler
    let clock: Clock
    var selection: UUID?
    var autoRun = true
    var conversation: ConversationRecord?
    var expanded: Set<UUID> = []
}

/// 示例数据：几条常见的任务，各种状态都有（时间以 2026-12-03 周四 10:24 为「现在」）
func makeScene(_ name: String, include: Set<String>) -> Scene {
    let dir = tmpRoot.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let clock = Clock(now)
    let store = TaskStore(dir: dir, clock: clock.task, git: false)
    store.removeDirectory = { try? FileManager.default.removeItem(at: $0) }
    let scheduler = TaskScheduler(store: store, runner: HoldingRunner())
    scheduler.autoRun = { true }
    var scene = Scene(store: store, scheduler: scheduler, clock: clock)

    func add(_ utterance: String, _ trigger: TaskTrigger, created: String, permission: TaskPermission = .readOnly,
             context: TaskContext? = nil) -> UUID {
        store.add(TaskDefinition(utterance: utterance, context: context, trigger: trigger, permission: permission, created: date(created)), by: .user)!.id
    }

    if include.contains("repo") {
        let id = add("每天早上九点看看仓库有没有新 issue，有的话按标签分好类", .daily(hour: 9, minute: 0), created: "2026-11-27 21:40",
                     context: TaskContext(app: "终端", note: "仓库是 github.com/example/tapkite"))
        store.updateState(id) { s in
            s.lastRun = date("2026-12-03 09:00"); s.lastOK = true; s.lastSummary = "有 2 个新 issue，都打好了标签"
            s.nextRun = date("2026-12-04 09:00")
        }
        for r in [
            run(id, "2026-11-27 21:41", "有 3 个新 issue：两个安装问题、一个文档错字，都打好了标签", reason: "手动", duration: 96, conversation: UUID()),
            run(id, "2026-11-28 09:00", "没有新 issue，最新的还是 #45", duration: 31),
            run(id, "2026-11-29 13:20", "没有新 issue", reason: "补跑", duration: 28),
            run(id, "2026-11-30 09:00", ok: false, "没跑完：会话没建起来", duration: 3, error: "找不到 node，Claude Code 的适配器起不来"),
            run(id, "2026-12-01 09:00", "有 1 个新 issue：安装脚本在 macOS 14 上报错，标成 bug", duration: 64, conversation: UUID()),
            run(id, "2026-12-02 09:00", "没有新 issue，最新的还是 #46", duration: 22),
            run(id, "2026-12-03 09:00", "有 2 个新 issue，都打好了标签", duration: 42, conversation: UUID()),
        ] { store.appendRun(r) }
    }
    if include.contains("docs") {
        let id = add("工作日下午六点把今天改过的文档列个清单，哪些还没保存的标出来", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 18, minute: 0),
                     created: "2026-11-25 17:30", context: TaskContext(app: "访达"))
        store.updateState(id) { s in
            s.lastRun = date("2026-12-02 18:00"); s.lastOK = false; s.lastSummary = "没跑完：超过 20 分钟没做完，停掉了"
            s.nextRun = date("2026-12-03 18:00")
        }
        for r in [
            run(id, "2026-11-27 18:00", "列了 4 个文档，都保存了", duration: 140, conversation: UUID()),
            run(id, "2026-11-30 18:02", "列了 6 个文档，2 个还没保存", duration: 175, conversation: UUID()),
            run(id, "2026-12-01 18:00", "列了 3 个文档，都保存了", duration: 121, conversation: UUID()),
            run(id, "2026-12-02 18:00", ok: false, "没跑完：超过 20 分钟没做完，停掉了", duration: 1200, conversation: UUID()),
        ] { store.appendRun(r) }
    }
    if include.contains("pdf") {
        let id = add("下载文件夹里出现新的 PDF，就按文件名里的项目名归到对应的文件夹", .condition(TaskProbe(script: "probe.sh", interval: 300)),
                     created: "2026-11-24 11:05", permission: .granted("可以直接移动下载文件夹里的文件"),
                     context: TaskContext(app: "访达", note: "项目文件夹都在 ~/Documents/项目 下面，文件夹名就是项目名"))
        // 最近的检查：命中过两次，中间一长串没命中（列出来会折成一行）
        var checks: [TaskProbeCheck] = []
        var t = date("2026-12-02 14:15")
        while t <= date("2026-12-03 10:21") {
            let hit = t == date("2026-12-02 14:15")
            checks.append(TaskProbeCheck(taskID: id, at: t, result: hit ? .hit : .miss, note: hit ? "3 个新 PDF" : "没有新文件", items: hit ? 3 : 0))
            t = t.addingTimeInterval(t < date("2026-12-03 08:00") ? 3600 : 300)
        }
        checks.append(TaskProbeCheck(taskID: id, at: date("2026-12-03 09:42"), result: .hit, note: "1 个新 PDF", items: 1))
        for c in checks.sorted(by: { $0.at < $1.at }) { store.appendCheck(c) }
        try? """
        #!/bin/sh
        # 下载文件夹里新出现的 PDF（比上次记下的时间新）
        mark="$TAPKITE_TASK_STATE/last"
        [ -f "$mark" ] || touch -t 202601010000 "$mark"
        new=$(find "$HOME/Downloads" -maxdepth 1 -name '*.pdf' -newer "$mark" -print)
        touch "$mark"
        if [ -z "$new" ]; then
          echo '{"hit": false, "note": "没有新文件"}'
        else
          printf '%s\\n' "$new" | jq -R . | jq -sc '{hit: true, items: ., note: "\\(length) 个新 PDF"}'
        fi
        """.write(to: store.taskDir(id).appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
        store.updateState(id) { s in
            s.lastProbe = date("2026-12-03 10:21"); s.lastProbeNote = "没有新文件"
            s.lastRun = date("2026-12-02 14:20"); s.lastOK = true; s.lastSummary = "归好了 3 个 PDF"
        }
        for r in [
            run(id, "2026-11-30 09:12", "归好了 1 个 PDF", reason: "条件命中", duration: 38, conversation: UUID()),
            run(id, "2026-12-02 14:20", "归好了 3 个 PDF", reason: "条件命中", duration: 51, conversation: UUID()),
            run(id, "2026-12-03 09:43", "新的 PDF 是重复下载的，和已经归好的那份一样，没动", reason: "条件命中", duration: 22),
        ] { store.appendRun(r) }
    }
    if include.contains("price") {
        let id = add("这个页面的价格降到 300 以下就告诉我", .condition(TaskProbe(script: "probe.sh", interval: 1800, filter: "价格是不是真的降到 300 以下（不算要凑单的券后价）",
                                                                         stopAfterHit: true)),
                     created: "2026-11-29 19:50", context: TaskContext(app: "Safari", excerpt: "降噪耳机 第二代\n¥329　限时优惠",
                                                                       note: "这个页面 = https://shop.example.com/item/1024"))
        for c in [
            TaskProbeCheck(taskID: id, at: date("2026-12-02 20:12"), result: .miss, note: "现价 329"),
            TaskProbeCheck(taskID: id, at: date("2026-12-02 20:42"), result: .hit, note: "现价 299", items: 1, filter: .rejected, kept: 0),
            TaskProbeCheck(taskID: id, at: date("2026-12-02 21:12"), result: .miss, note: "现价 329"),
            TaskProbeCheck(taskID: id, at: date("2026-12-02 21:42"), result: .miss, note: "现价 329"),
            TaskProbeCheck(taskID: id, at: date("2026-12-02 22:12"), result: .miss, note: "现价 329"),
            TaskProbeCheck(taskID: id, at: date("2026-12-03 08:42"), result: .error, note: "退出码 6：curl: (6) Could not resolve host: shop.example.com"),
            TaskProbeCheck(taskID: id, at: date("2026-12-03 09:42"), result: .error, note: "退出码 6：curl: (6) Could not resolve host: shop.example.com"),
            TaskProbeCheck(taskID: id, at: date("2026-12-03 10:12"), result: .error, note: "退出码 6：curl: (6) Could not resolve host: shop.example.com"),
        ] { store.appendCheck(c) }
        try? """
        #!/bin/sh
        # 抓商品页上的价格，低于 300 算命中
        price=$(curl -fsS "https://shop.example.com/item/1024" | grep -o 'data-price="[0-9.]*"' | head -1 | tr -dc '0-9.')
        [ -n "$price" ] || { echo "没抓到价格" >&2; exit 2; }
        if [ "$(echo "$price < 300" | bc)" = 1 ]; then
          echo "{\\"hit\\": true, \\"items\\": [\\"现价 $price\\"]}"
        else
          echo "{\\"hit\\": false, \\"note\\": \\"现价 $price\\"}"
        fi
        """.write(to: store.taskDir(id).appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
        store.updateState(id) { s in
            s.lastProbe = date("2026-12-03 10:12"); s.probeErrors = 3
            s.lastProbeNote = "退出码 6：curl: (6) Could not resolve host: shop.example.com"
            s.lastRun = date("2026-11-29 20:00"); s.lastOK = true; s.lastSummary = "还是 329，没降"
        }
        store.appendRun(run(id, "2026-11-29 20:00", "还是 329，没降", reason: "手动", duration: 18))
        store.appendRun(run(id, "2026-12-03 10:12", ok: false, "探针连续 3 次出错，叫 Agent 修", reason: "探针出错", duration: 0,
                            error: "退出码 6：curl: (6) Could not resolve host: shop.example.com"))
    }
    if include.contains("broken") {
        // 连着两次没跑成、Agent 也没修好、汇报过：需要处理
        let id = add("工作日早上八点半把昨天合并的 PR 汇总一下，按模块分好", .weekly(weekdays: [1, 2, 3, 4, 5], hour: 8, minute: 30), created: "2026-11-26 18:20",
                     context: TaskContext(app: "终端", note: "仓库是 github.com/example/tapkite"))
        let report = UUID()
        store.updateState(id) { s in
            s.lastRun = date("2026-12-03 08:41"); s.lastOK = false; s.lastSummary = "没修好：gh 没登录，要你在终端里重新登录一下"
            s.nextRun = date("2026-12-04 08:30")
            s.attention = TaskAttention(since: date("2026-12-03 08:43"),
                                        why: "连着两次没跑成，Agent 查过也没修好。它的结论：「没修好：gh 没登录，要你在终端里重新登录一下」", conversation: report)
        }
        for r in [
            run(id, "2026-12-01 08:30", "昨天合并了 4 个 PR：界面 2 个、文档 2 个", duration: 51, conversation: UUID()),
            run(id, "2026-12-02 08:30", "昨天合并了 1 个 PR：修了安装脚本", duration: 33, conversation: UUID()),
            run(id, "2026-12-03 08:30", ok: false, "没跑完：gh: authentication required", duration: 14, error: "gh: authentication required"),
            run(id, "2026-12-03 08:40", ok: false, "没跑完：gh: authentication required", reason: "重试", duration: 12, error: "gh: authentication required"),
            TaskRunRecord(taskID: id, started: date("2026-12-03 08:41"), duration: 96, ok: false, summary: "没修好：gh 没登录，要你在终端里重新登录一下",
                          reason: "修任务", stopReason: "end_turn", conversation: report, outcome: .failed, error: "Agent 查过，没修好"),
        ] { store.appendRun(r) }
    }
    if include.contains("retrying") {
        // 第一次没跑成，等 10 分钟后重试
        let id = add("每天上午十点把下载文件夹里超过 30 天的安装包列出来", .daily(hour: 10, minute: 0), created: "2026-11-28 22:10", context: TaskContext(app: "访达"))
        store.updateState(id) { s in
            s.lastRun = date("2026-12-03 10:16"); s.lastOK = false; s.lastSummary = "没跑完：会话没建起来（找不到 node）"
            s.nextRun = date("2026-12-04 10:00")
            s.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 10:26"), failures: [
                TaskFailure(at: date("2026-12-03 10:16"), reason: "补跑", kind: .error, error: "会话没建起来（找不到 node）"),
            ])
        }
        for r in [
            run(id, "2026-12-01 10:00", "有 3 个超过 30 天的安装包，共 1.2 GB", duration: 28, conversation: UUID()),
            run(id, "2026-12-02 10:00", "没有新的，还是那 3 个", duration: 19),
            run(id, "2026-12-03 10:16", ok: false, "没跑完：会话没建起来（找不到 node）", reason: "补跑", duration: 2, error: "会话没建起来（找不到 node）"),
        ] { store.appendRun(r) }
    }
    if include.contains("invoice") {
        let id = add("明天下午三点提醒我把发票寄出去", .once(date("2026-12-01 15:00")), created: "2026-11-30 20:05")
        store.updateState(id) { s in s.lastRun = date("2026-12-01 15:00"); s.lastOK = true; s.lastSummary = "提醒你：今天下午三点前把发票寄出去" }
        store.setEnabled(id, false, by: .tapkite)
        store.appendRun(run(id, "2026-12-01 15:00", "提醒你：今天下午三点前把发票寄出去", duration: 9, conversation: UUID()))
    }
    scene.selection = nil
    return scene
}

/// 与第十三轮相同的单任务，离屏用的运行记录与原对话通过同一个 UUID 相连。
func reviewTaskScene(_ name: String, paused: Bool = false, retain: Bool = true, long: Bool = false) -> (Scene, ConversationRecord) {
    var scene = makeScene(name, include: [])
    scene.clock.t = date("2026-12-02 10:00")
    let title = "整理下周的评审议程"
    let utterance = long ? String(repeating: title + "，讨论设计、测试进度和下周的安排。", count: 3) : title
    let id = scene.store.add(utterance: utterance, trigger: .weekly(weekdays: [5], hour: 16, minute: 0), by: .user)!.id
    scene.clock.t = date("2026-12-08 10:00")
    let start = date("2026-12-04 16:00")
    let summary = "下周设计评审议程"
    let answer = long ? String(repeating: "章节较长时保留段落和换行，继续向下读到最后。\n", count: 32)
                      : "5 分钟\t回顾问题\n15 分钟\t试用三种原型\n10 分钟\t确认方向"
    var record = ConversationRecord(started: start, updated: start.addingTimeInterval(60), agent: "Codex", app: "TapKite 定时任务")
    record.turns = [ConversationTurn(role: .user, text: utterance, date: start),
                    ConversationTurn(role: .assistant, text: "# " + summary + "\n" + answer, date: start.addingTimeInterval(60))]
    let conversation = retain ? record.id : nil
    scene.store.updateState(id) { state in
        state.lastRun = start
        state.lastConversation = conversation
        state.lastSummary = summary
        state.lastOK = true
        state.nextRun = date("2026-12-11 16:00")
    }
    scene.store.appendRun(TaskRunRecord(taskID: id, started: start, duration: 60, ok: true, summary: summary,
                                        reason: "定时", conversation: conversation, outcome: .result))
    if paused { scene.store.setEnabled(id, false, by: .user) }
    scene.selection = id
    return (scene, record)
}

section("页面上的几个判断：次序、能不能删、AI 服务提示、标题旁的状态、眼下连着几次出错") {
    let timed = task("定时", .daily(hour: 9, minute: 0)) { $0.nextRun = date("2026-12-04 09:00") }
    let sooner = task("更早", .daily(hour: 18, minute: 0)) { $0.nextRun = date("2026-12-03 18:00") }
    let watch = task("条件", .condition(probe5)), off = task("停用", .daily(hour: 9, minute: 0), enabled: false)
    eq(TasksDisplay.order([off, watch, timed, sooner]), [sooner.id, timed.id, watch.id, off.id], "定时（快到的在前）、条件、停用")
    eq(TasksDisplay.order([]), [], "没有任务")

    check(TasksDisplay.canRemove(timed, running: false), "没在跑：能删")
    check(!TasksDisplay.canRemove(timed, running: true), "正在跑：不能删")
    check(!TasksDisplay.canRemove(task("没收尾", .daily(hour: 9, minute: 0)) { $0.runningSince = now }, running: false), "记着在跑、还没收尾：不能删")

    let blocked = task("起不来", .daily(hour: 9, minute: 0)) {
        $0.attention = TaskAttention(since: now, why: "没登录", conversation: nil, needsService: true)
    }
    let needs = task("要处理", .daily(hour: 9, minute: 0)) { $0.attention = TaskAttention(since: now, why: "没修好", conversation: nil) }
    check(TasksDisplay.serviceNotice(unsupported: nil, tasks: [timed, needs]) == nil, "不是 AI 起不来：不提示")
    eq(TasksDisplay.serviceNotice(unsupported: nil, tasks: [timed, blocked])?.button, "检查 AI 服务", "有一条没能启动 AI")
    eq(TasksDisplay.serviceNotice(unsupported: "Kimi", tasks: [blocked]),
       TasksDisplay.ServiceNotice(text: "Kimi 不支持后台 AI 任务与自动整理。条件检查仍按原设置运行。", button: "切换 AI 服务"), "服务本身不支持的先说")

    let retrying = task("等重试", .daily(hour: 9, minute: 0)) { $0.recovery = TaskRecovery(step: .retry, failures: [failA]) }
    check(TasksDisplay.headerShowsStatus(needs, health: .danger, running: true), "在跑：总写")
    check(!TasksDisplay.headerShowsStatus(needs, health: .danger, running: false), "提示块已经说了要处理：标题旁不重复")
    check(TasksDisplay.headerShowsStatus(timed, health: .danger, running: false), "探针连着出错、没有提示块：写")
    check(!TasksDisplay.headerShowsStatus(retrying, health: .warn, running: false), "提示块已经说了在补救：不重复")
    check(TasksDisplay.headerShowsStatus(timed, health: .warn, running: false), "上次没成、没有提示块：写")
    check(!TasksDisplay.headerShowsStatus(timed, health: .ok, running: false) && !TasksDisplay.headerShowsStatus(off, health: .off, running: false), "正常、停用：不写")

    for n in 0...4 {
        var s = TaskState(); s.probeErrors = n
        eq(TasksDisplay.currentErrors(s), TasksDisplay.probeStreak(s) == nil ? 0 : n, "连着出错 \(n) 次")
    }
}

section("页面上的记录：点开哪条读哪条；统计只在要看时算") {
    let scene = makeScene("records", include: ["repo", "docs", "pdf"]), store = scene.store
    defer { withExtendedLifetime(scene.clock) {} }
    store.waitForRecords()
    func find(_ prefix: String) -> UUID { store.tasks.first { $0.def.utterance.hasPrefix(prefix) }!.id }
    let repo = find("每天早上九点"), pdf = find("下载文件夹")
    var r = TasksPageRecords()
    r.reload(store, selection: nil, withStats: false)
    eq(r.latest.count, 3, "每条都有最近一次")
    eq(r.latest[repo]?.started, date("2026-12-03 09:00"), "是最近的那次")
    check(r.runs.isEmpty && r.checks.isEmpty, "没点开：不读详情")
    eq(r.stats, TaskRunStats(), "没开任务设置：不算统计")
    r.reload(store, selection: pdf, withStats: true)
    eq(r.stats, store.runStats(days: 7), "开着任务设置：算近 7 天")
    check(r.runs.count == 3 && r.runs.allSatisfy { $0.taskID == pdf }, "点开的那条的运行")
    check(!r.checks.isEmpty && r.checks.allSatisfy { $0.taskID == pdf }, "条件任务带上检查")
    r.reloadDetail(store, selection: repo)
    check(r.runs.count == 7 && r.checks.isEmpty, "换成定时任务：没有检查")
    r.reloadDetail(store, selection: UUID())
    check(r.runs.isEmpty && r.checks.isEmpty, "任务已经不在：清空")
}

section("结果放在哪：「发回建它的那份对话」只有记着是哪份对话建的才出现在菜单里") {
    var d = TaskDefinition(utterance: "有新反馈就接着改", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), created: Date(timeIntervalSince1970: 0))
    eq(TasksDisplay.threadChoices(TapKiteTask(def: d, state: TaskState())), [.fresh, .daily, .weekly, .always], "手建的、没记着哪份对话：菜单里没有那一种")
    d.origin = UUID()
    eq(TasksDisplay.threadChoices(TapKiteTask(def: d, state: TaskState())), [.origin, .fresh, .daily, .weekly, .always], "记着是哪份对话建的：菜单最上面多一种")
    d.thread = .origin
    var st = TaskState()
    st.thread = TaskThreadState(conversation: UUID(), started: Date(timeIntervalSince1970: 0), rounds: 3)
    let text = TasksDisplay.threadText(TapKiteTask(def: d, state: st))
    eq(text, TaskThread.origin.detail, "菜单下面那一句：只说发回那份对话")
    check(text.contains("带着前面的上下文接着办") && text.contains("记录不在了") && !text.contains("接了 3 轮") && !text.contains("另开一份"), "不写「接了几轮」「另开一份」（那是任务自己的对话才有的）")
    eq(TaskBusy.allCases.map(\.title), ["插话，随它的下一步带进去", "等它这一轮做完再发"], "那份对话正在忙时的两种")
    d.thread = .daily
    check(TasksDisplay.threadText(TapKiteTask(def: d, state: st)).contains("现在这一份已经接了 3 轮"), "别的几种照旧")
}

section("上次结果只认本任务本次运行。暂停、失败、删除和后续追问互不串联") {
    let (s, original) = reviewTaskScene("testResult")
    let id = s.store.tasks[0].id
    let run = s.store.runs(for: id, limit: 1).first!
    let task = s.store.task(id)!
    var record = original
    func read(_ t: TapKiteTask, _ r: TaskRunRecord?) -> TasksDisplay.LastResult? {
        TasksDisplay.lastResult(t, latest: r, conversation: { _ in record })
    }
    let first = read(task, run)
    eq(first?.title, "下周设计评审议程", "标题来自同一次结果")
    eq(first?.conversation, record.id, "原对话直接取同次 UUID")
    eq(first?.started, date("2026-12-04 16:00"), "显示运行起点")
    eq(first?.columns?.map(\.0), ["5 分钟", "15 分钟", "10 分钟"], "保留原有两列结构")
    eq(first?.columns?.map(\.1), ["回顾问题", "试用三种原型", "确认方向"], "每行均来自本轮正文")
    eq(first.map { TasksDisplay.resultTime($0.started, now: s.clock.t, calendar: sh) }, "12 月 4 日 16:00", "时间不取对话最后更新的时间")
    eq(TasksDisplay.cardSubtitle(task, now: s.clock.t, calendar: sh, running: false, queued: false, autoRun: true),
       "每周五 16:00 · 下次 12月11日 16:00", "按时区显示计划和实际下次日期，不重复开关状态")
    record.turns += [ConversationTurn(role: .user, text: "追问"), ConversationTurn(role: .assistant, text: "后来的回答")]
    eq(read(task, run), first, "追问不改变首轮结果")
    s.store.setEnabled(id, false, by: .user)
    let paused = s.store.task(id)!
    eq(read(paused, run), first, "暂停仍可看")
    eq(TasksDisplay.cardSubtitle(paused, now: s.clock.t, calendar: sh, running: false, queued: false, autoRun: true),
       "已暂停 · 每周五 16:00", "暂停时保留原计划并注明状态")
    check(!TasksDisplay.status(paused, running: false).needsReview, "暂停无须查看原因")
    var failedTask = task
    failedTask.state.lastOK = false
    check(TasksDisplay.status(failedTask, running: false).needsReview, "异常有独立查看原因入口")
    var completed = paused
    completed.def.trigger = .once(run.started)
    check(TasksDisplay.cardSubtitle(completed, now: s.clock.t, calendar: sh, running: false, queued: false, autoRun: true)
        .hasPrefix("已运行"), "一次性已完成任务不标为暂停")
    completed.state.lastOK = false
    check(TasksDisplay.status(completed, running: false).needsReview, "一次性任务运行失败仍有查看原因入口")
    eq(read(task, nil), nil, "运行记录缺失不拼接 lastSummary 和 lastConversation")
    var latest = run
    latest.taskID = UUID()
    eq(read(task, latest), nil, "错误任务标识")
    latest = run
    latest.outcome = .nothing
    eq(read(task, latest), nil, "最新没有新情况")
    latest.outcome = .failed
    eq(read(task, latest), nil, "最新失败")
    latest = run
    latest.conversation = nil
    eq(read(task, latest), nil, "无同次对话，不用旧链接")
    var changed = task
    changed.state.lastRun = s.clock.t
    eq(read(changed, run), nil, "最新记录缺失，不用旧运行")
    changed.state.runningSince = s.clock.t
    eq(read(changed, run), first, "运行中保留上一次已完成的结果")
    eq(TasksDisplay.lastResult(task, latest: run, conversation: { _ in nil }), nil, "对话删除，隐藏入口")
    record.id = UUID()
    eq(read(task, run), nil, "错误会话绝不跳转")
    record = original
    record.turns[0] = ConversationTurn(role: .user, text: "改写初始问题", date: record.started.addingTimeInterval(90))
    eq(read(task, run), nil, "沿用同一 UUID 改写首问，不把重写结果当成原结果")
    record = original
    record.turns[1].text = "# " + run.summary
    eq(read(task, run)?.title, "运行结果", "单行 Markdown 标题不重复")
    eq(read(task, run)?.text, run.summary, "只有一个标题时保留内容")
    record.turns[1].text = "  \n"
    eq(read(task, run), nil, "留存正文为空")
    record.turns[1] = ConversationTurn(role: .user, text: "追问")
    record.turns.append(ConversationTurn(role: .assistant, text: "后来才有的回复"))
    eq(read(task, run), nil, "首轮缺失不能用追问")
    record.turns = [ConversationTurn(role: .assistant, text: "第一段\n\n第二段\n第三段")]
    eq(read(task, run)?.text, "第一段\n\n第二段\n第三段", "普通多段结果按原文保留")
    check(read(task, run)?.columns == nil, "普通段落不挤成两栏")
    // 结果接在同一份对话里：每次运行取它自己追加的那一轮
    record = original
    let secondStart = date("2026-12-04 18:00"), thirdStart = date("2026-12-04 20:00")
    record.turns += [
        ConversationTurn(role: .user, text: "把第二项改成 20 分钟", date: date("2026-12-04 16:30")),
        ConversationTurn(role: .assistant, text: "改好了。", date: date("2026-12-04 16:31")),
        ConversationTurn(role: .user, text: "自动任务又跑了一次（定时 · 12月4日 18:00）", date: secondStart.addingTimeInterval(40)),
        ConversationTurn(role: .assistant, text: "议程多了一项\n新增：风险清单", date: secondStart.addingTimeInterval(40)),
        ConversationTurn(role: .user, text: "自动任务又跑了一次（定时 · 12月4日 20:00）", date: thirdStart.addingTimeInterval(55)),
        ConversationTurn(role: .assistant, text: "议程定稿\n没有再改", date: thirdStart.addingTimeInterval(55)),
    ]
    eq(read(task, run), first, "首轮那一次：还是首轮的回答，不被后面几轮顶掉")
    var later = task
    later.state.lastRun = secondStart
    let second = TaskRunRecord(taskID: id, started: secondStart, duration: 41, ok: true, summary: "议程多了一项", reason: "定时",
                               conversation: record.id, outcome: .result)
    eq(read(later, second)?.text, "新增：风险清单", "第二次运行：取它追加的那一轮")
    eq(read(later, second)?.title, "议程多了一项", "标题是这一次的摘要")
    eq(read(later, second)?.started, secondStart, "时间是这一次的")
    later.state.lastRun = thirdStart
    let third = TaskRunRecord(taskID: id, started: thirdStart, duration: 56, ok: true, summary: "议程定稿", reason: "定时",
                              conversation: record.id, outcome: .result)
    eq(read(later, third)?.text, "没有再改", "第三次运行：取第三轮")
    let stray = TaskRunRecord(taskID: id, started: date("2026-12-04 22:00"), duration: 30, ok: true, summary: "对不上的一次", reason: "定时",
                              conversation: record.id, outcome: .result)
    later.state.lastRun = stray.started
    eq(read(later, stray), nil, "对不上是哪一轮：不借别的轮次")
    record.turns.removeLast()
    later.state.lastRun = thirdStart
    eq(read(later, third), nil, "那一轮的回答被截掉了：不拿别的顶替")
    record = original
    let (privacy, _) = reviewTaskScene("testPrivate", retain: false)
    eq(read(privacy.store.tasks[0], privacy.store.runs(limit: 1).first), nil, "只留运行摘要，隐藏上次结果")
}

func id(_ s: Scene, _ prefix: String) -> UUID? { s.store.tasks.first { $0.def.utterance.hasPrefix(prefix) }?.id }

func render(_ scene: Scene, dream: TasksDisplay.Dream, size: CGSize, dark: Bool, to url: URL) -> Bool {
    let page = TasksPage(store: scene.store, scheduler: scene.scheduler, autoRun: .constant(scene.autoRun), dream: dream,
                         actions: TasksPageActions(conversationExists: { scene.conversation?.id == $0 },
                                                   conversation: { scene.conversation?.id == $0 ? scene.conversation : nil }),
                         selection: scene.selection, expanded: scene.expanded)
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(DS.Color.accent)
        .environment(\.colorScheme, dark ? .dark : .light)
        // 不在窗口里没有显示刷新，动效走不动（淡入的卡片一直是透明的）：直接跳到终点
        .transaction { $0.disablesAnimations = true; $0.animation = nil }
    let host = NSHostingView(rootView: page)
    host.frame = CGRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    for _ in 0..<10 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: url)) != nil
}

if let out = ProcessInfo.processInfo.environment["TASKS_PAGE_SNAPSHOT_DIR"], !out.isEmpty {
    let dir = URL(fileURLWithPath: out, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let dream = TasksDisplay.Dream(enabled: true, hour: 4, keepHistory: true, running: false, lastRun: date("2026-12-03 04:12"))
    // 内窗 1060 × 680，减去左栏 202。额外保留 580 × 468 以覆盖更窄的窗口。
    let normal = CGSize(width: 858, height: 680), narrow = CGSize(width: 580, height: 468)

    var scenes: [(String, Scene, CGSize, [Bool])] = []
    for (key, paused, retain, long) in [("home", false, true, false), ("result", false, true, false),
                                        ("result-paused", true, true, false), ("private", false, false, false),
                                        ("long", false, true, true)] {
        let (source, record) = reviewTaskScene(key, paused: paused, retain: retain, long: long)
        var scene = source
        scene.conversation = retain ? record : nil
        if key.hasPrefix("result") || long { scene.expanded = Set(scene.store.tasks.map(\.id)) }
        scene.selection = nil
        if long { scenes.append(("long-narrow", scene, CGSize(width: 714, height: 550), [false, true])) }
        scenes.append((key, scene, normal, [false, true]))
    }
    scenes.append(("empty", makeScene("empty", include: []), normal, [false, true]))
    var mixed = makeScene("mixed", include: ["repo", "docs", "pdf", "invoice"])
    scenes.append(("list", mixed, normal, [false, true]))
    mixed.selection = id(mixed, "每天早上九点")
    scenes.append(("mixed", mixed, normal, [false, true]))
    scenes.append(("mixed-narrow", mixed, narrow, [false]))
    var running = makeScene("running", include: ["repo", "docs", "pdf", "invoice"])
    if let docs = id(running, "工作日"), let repo = id(running, "每天早上九点"), let pdf = id(running, "下载文件夹") {
        running.clock.t = date("2026-12-03 10:21:00")
        running.scheduler.runNow(docs)
        running.scheduler.runNow(repo)
        running.scheduler.runNow(pdf)
        running.clock.t = date("2026-12-03 10:24:20")
        scenes.append(("list-running", running, normal, [false, true]))
        running.selection = docs
    }
    scenes.append(("running", running, normal, [false, true]))
    var probe = makeScene("probe", include: ["repo", "docs", "pdf", "price", "invoice"])
    probe.selection = id(probe, "这个页面")
    scenes.append(("probe-broken", probe, normal, [false, true]))
    // 拉高一份看右栏折下去的部分（最近的检查、最近运行里轻重两种行、内置那一行）
    scenes.append(("probe-broken-tall", probe, CGSize(width: 858, height: 1240), [false]))
    scenes.append(("mixed-tall", mixed, CGSize(width: 858, height: 1100), [true]))
    // 条件任务的详情：最近的检查里命中、折起来的一串没命中、说明（指的是）
    var pdf = makeScene("pdf", include: ["repo", "docs", "pdf", "price", "invoice"])
    pdf.selection = id(pdf, "下载文件夹")
    scenes.append(("pdf-tall", pdf, CGSize(width: 858, height: 1240), [false, true]))
    var paused = makeScene("paused", include: ["repo", "docs", "pdf", "invoice"])
    paused.autoRun = false
    scenes.append(("list-paused", paused, normal, [false, true]))
    paused.selection = id(paused, "下载文件夹")
    scenes.append(("paused", paused, normal, [false]))
    // 没跑成之后：需要处理（红点、详情最上面的提醒、运行记录里的重试 / 修任务标签）、等重试（琥珀、左栏写什么时候重试）
    var broken = makeScene("broken", include: ["repo", "broken", "retrying", "pdf", "invoice"])
    scenes.append(("list-attention", broken, normal, [false, true]))
    broken.selection = id(broken, "工作日早上八点半")
    scenes.append(("attention", broken, normal, [false, true]))
    scenes.append(("attention-tall", broken, CGSize(width: 858, height: 1100), [false]))
    scenes.append(("attention-narrow", broken, narrow, [false]))
    var retrying = broken
    retrying.selection = id(broken, "每天上午十点")
    scenes.append(("retrying", retrying, normal, [false, true]))

    section("离屏渲染（写到 \(dir.path)）") {
        for (name, scene, size, modes) in scenes {
            for dark in modes {
                let url = dir.appendingPathComponent("tasks-\(name)-\(dark ? "dark" : "light").png")
                check(render(scene, dream: dream, size: size, dark: dark, to: url), "写出 \(url.lastPathComponent)")
            }
        }
    }
}

if let path = ProcessInfo.processInfo.environment["TAPKITE_LIBRARY_FIXTURE_DIR"], !path.isEmpty {
    section("导出原生任务、运行记录和同轮原对话") {
        do {
            let (scene, record) = reviewTaskScene("export")
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let tasks = root.appendingPathComponent("tasks")
            let history = root.appendingPathComponent("history/conversations")
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.copyItem(at: scene.store.dir!, to: tasks)
            try fm.createDirectory(at: history, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: history.appendingPathComponent("\(record.id.uuidString).json"), options: .withoutOverwriting)
            let loaded = TaskStore(dir: tasks, clock: scene.clock.task, git: false)
            let records = History(dir: root.appendingPathComponent("history"))
            eq(loaded.tasks.count, 1, "加载任务")
            eq(loaded.runs(limit: 1).first?.conversation, record.id, "从运行记录打开")
            eq(records.conversation(record.id), record, "对话内容完整")
        } catch { check(false, "导出失败 \(error)") }
    }
}

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
