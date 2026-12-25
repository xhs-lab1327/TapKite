// TaskTests — 定时任务 / 条件任务的底座：下一次触发时间、调度（睡过头只补一次、排队、有对话在跑就等、一次性跑完停用）、
// 清单存取往返与读写失败、定义和运行状态分两处存（状态变化不产生 git 改动）、按任务分开的运行记录和检查记录（上限、删任务不留、跨任务汇总）、
// 探针输出解析、无人值守的提示语和权限档、收尾（TAPKITE-RESULT 标记、没有新情况只记一行）、只等一次的条件、
// 没跑成之后那条链（10 分钟后重试 → 修任务 → 修好 / 改了文件 / 修不好的汇报卡和两个按钮 / 修的那一轮没跑起来 → 需要处理之后只记不扰；
// 手动的当场放回、用户停的不算、重启接着重试、有对话在跑就等、总开关关着不排、条件命中的条目一路带着）
// ⚠️ 不开 Agent 会话、不碰 ~/tapkite/tasks（清单都建在临时目录里）、不写对话记录（收尾用假的存记录、删会话、放回）、不弹窗口，可以随时跑。
//   需要本机有 git（没有的话 git 那几段跳过）
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
//     Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift \
//     Sources/History.swift Sources/TaskStore.swift Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift \
//     Sources/TaskRecovery.swift Tests/TaskTests/main.swift -o build/task-tests && ./build/task-tests
import Foundation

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
var sh: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

func date(_ s: String, _ cal: Calendar = sh) -> Date {
    let f = DateFormatter()
    f.calendar = cal
    f.timeZone = cal.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

func show(_ d: Date?) -> String {
    guard let d else { return "nil" }
    let f = DateFormatter()
    f.timeZone = sh.timeZone
    f.dateFormat = "yyyy-MM-dd HH:mm:ss EEE"
    return f.string(from: d)
}

final class FakeClock {
    var t: Date
    init(_ t: Date) { self.t = t }
    var task: TaskClock { TaskClock(now: { [unowned self] in self.t }, calendar: sh) }
}

let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-task-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
func tmp(_ name: String) -> URL {
    let d = tmpRoot.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

func makeStore(_ dir: URL, _ clock: FakeClock, git: Bool = false) -> TaskStore {
    let s = TaskStore(dir: dir, clock: clock.task, git: git)
    s.removeDirectory = { try? FileManager.default.removeItem(at: $0) }
    return s
}

func git(_ dir: URL, _ args: String...) -> String { TaskGit.run(dir, args).out }

/// 跑一下主线程的队列（调度器同步监视器放在下一拍）
func pump() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

final class FakeRunner: TaskRunner {
    var calls: [(task: TapKiteTask, firing: TaskFiring)] = []
    private var pending: [(TapKiteTask, TaskFiring, (TaskRunRecord) -> Void)] = []
    var cancels = 0
    let clock: FakeClock
    init(_ clock: FakeClock) { self.clock = clock }

    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void) {
        calls.append((task, firing))
        pending.append((task, firing, completion))
    }
    func cancel() { cancels += 1 }
    var waiting: Int { pending.count }

    /// 让最早开始的那个跑完
    func complete(ok: Bool = true, summary: String = "没有新情况") {
        guard !pending.isEmpty else { return }
        let (t, f, c) = pending.removeFirst()
        c(TaskRunRecord(taskID: t.id, started: clock.t, duration: 12, ok: ok, summary: summary,
                        reason: f.reasonWord(at: clock.t), stopReason: ok ? "end_turn" : "cancelled", conversation: nil))
    }
}

final class FakeWatcher: TaskConditionWatcher {
    var fires: [UUID: (TaskConditionHit) -> Void] = [:]
    var log: [String] = []
    func watch(_ task: TapKiteTask, fire: @escaping (TaskConditionHit) -> Void) {
        fires[task.id] = fire
        log.append("watch \(task.def.trigger.probe?.interval ?? 0)")
    }
    func unwatch(_ id: UUID) {
        fires[id] = nil
        log.append("unwatch")
    }
}

struct Env {
    let clock: FakeClock
    let store: TaskStore
    let runner: FakeRunner
    let scheduler: TaskScheduler
}

var busy = false
var idle: Double = 0
/// 总开关：测试自己拨，不读跑测试那台机器的设置
var autoRunOn = true

func makeEnv(_ name: String, now: String) -> Env {
    let clock = FakeClock(date(now))
    let store = makeStore(tmp(name), clock)
    let runner = FakeRunner(clock)
    let s = TaskScheduler(store: store, runner: runner)
    s.isBusy = { busy }
    s.idleSeconds = { idle }
    s.autoRun = { autoRunOn }
    return Env(clock: clock, store: store, runner: runner, scheduler: s)
}

func dueOf(_ f: TaskFiring?) -> Date? {
    if case .schedule(let due)? = f?.reason { return due }
    return nil
}

// MARK: - 下一次触发时间

section("每天 / 每周的下一次（跨天、跨周、跨月、跨年）") {
    func next(_ t: TaskTrigger, _ after: String) -> String { show(TaskSchedule.next(t, after: date(after), calendar: sh)) }
    eq(sh.component(.weekday, from: date("2026-12-03 10:00")), 5, "前提：2026-12-03 是周四")
    eq(next(.daily(hour: 9, minute: 0), "2026-12-03 08:00"), show(date("2026-12-03 09:00")), "每天 9 点：当天还没到")
    eq(next(.daily(hour: 9, minute: 0), "2026-12-03 09:00"), show(date("2026-12-04 09:00")), "每天 9 点：正好那一刻算过了 → 明天")
    eq(next(.daily(hour: 9, minute: 0), "2026-12-03 21:15"), show(date("2026-12-04 09:00")), "每天 9 点：过了 → 明天")
    eq(next(.daily(hour: 23, minute: 30), "2026-12-31 23:45"), show(date("2027-01-01 23:30")), "跨年")
    eq(next(.daily(hour: 0, minute: 0), "2026-02-28 12:00"), show(date("2026-03-01 00:00")), "跨月（2 月只有 28 天）")
    eq(next(.weekly(weekdays: [4], hour: 9, minute: 0), "2026-12-03 08:00"), show(date("2026-12-03 09:00")), "每周四：当天还没到")
    eq(next(.weekly(weekdays: [4], hour: 9, minute: 0), "2026-12-03 10:00"), show(date("2026-12-10 09:00")), "每周四：过了 → 下周四")
    eq(next(.weekly(weekdays: [1, 3], hour: 9, minute: 0), "2026-12-03 10:00"), show(date("2026-12-07 09:00")), "周一、三：周四之后是下周一")
    eq(next(.weekly(weekdays: [7, 5], hour: 18, minute: 0), "2026-12-03 10:00"), show(date("2026-12-04 18:00")), "周五、日：先到的是明天周五")
    eq(next(.weekly(weekdays: [7], hour: 8, minute: 0), "2026-12-05 09:00"), show(date("2026-12-06 08:00")), "7 = 周日")
    eq(next(.weekly(weekdays: [1], hour: 8, minute: 0), "2026-12-06 09:00"), show(date("2026-12-07 08:00")), "跨周：周日 → 周一")
    eq(next(.weekly(weekdays: [6], hour: 8, minute: 0), "2026-12-26 09:00"), show(date("2027-01-02 08:00")), "跨年的下一个周六")
    eq(next(.weekly(weekdays: [4, 4, 4], hour: 9, minute: 0), "2026-12-03 10:00"), show(date("2026-12-10 09:00")), "重复的星期不影响")
    eq(next(.weekly(weekdays: [1, 2, 3, 4, 5, 6, 7], hour: 7, minute: 5), "2026-12-03 10:00"), show(date("2026-12-04 07:05")), "每周七天 = 每天")
    // 有夏令时的地方：时刻按墙上的钟点，不按 24 小时一跳（不是重点，顺手确认 Calendar 管好了）
    var ny = Calendar(identifier: .gregorian); ny.timeZone = TimeZone(identifier: "America/New_York")!
    let n = TaskSchedule.next(.daily(hour: 9, minute: 0), after: date("2026-03-07 10:00", ny), calendar: ny)
    eq(n, date("2026-03-08 09:00", ny), "夏令时开始那天照样是 9:00")
}

section("一次性、每天某点后第一次空闲、条件的第一次") {
    func first(_ t: TaskTrigger, last: String?, now: String) -> String {
        show(TaskSchedule.first(t, lastRun: last.map { date($0) }, now: date(now), calendar: sh))
    }
    let once = TaskTrigger.once(date("2026-12-04 15:00"))
    eq(first(once, last: nil, now: "2026-12-03 10:00"), show(date("2026-12-04 15:00")), "一次性：还没到")
    eq(first(once, last: nil, now: "2026-12-05 10:00"), show(date("2026-12-04 15:00")), "一次性：已经过了也给（= 马上补跑）")
    eq(first(once, last: "2026-12-04 15:00", now: "2026-12-05 10:00"), "nil", "一次性：跑过了就没有")
    eq(first(once, last: "2026-12-04 08:00", now: "2026-12-04 10:00"), show(date("2026-12-04 15:00")), "一次性：之前手动跑过一下不算")
    eq(show(TaskSchedule.next(once, after: date("2026-12-04 15:00"), calendar: sh)), "nil", "一次性没有下一次")
    eq(first(.daily(hour: 9, minute: 0), last: nil, now: "2026-12-03 10:00"), show(date("2026-12-04 09:00")), "每天 9 点，10 点建的：从明天开始")
    let idleT = TaskTrigger.dailyIdle(afterHour: 4, idleMinutes: 10)
    eq(first(idleT, last: nil, now: "2026-12-03 02:00"), show(date("2026-12-03 04:00")), "空闲：还没到 4 点 → 今天 4 点")
    eq(first(idleT, last: nil, now: "2026-12-03 10:00"), show(date("2026-12-03 04:00")), "空闲：过了 4 点还没跑 → 今天 4 点（等空闲就跑）")
    eq(first(idleT, last: "2026-12-03 05:00", now: "2026-12-03 10:00"), show(date("2026-12-04 04:00")), "空闲：今天跑过了 → 明天")
    eq(first(idleT, last: "2026-12-02 23:00", now: "2026-12-03 10:00"), show(date("2026-12-03 04:00")), "空闲：昨晚跑的不算今天")
    eq(show(TaskSchedule.next(idleT, after: date("2026-12-03 05:00"), calendar: sh)), show(date("2026-12-04 04:00")), "空闲：跑完下一次是明天 4 点")
    let cond = TaskTrigger.condition(TaskProbe(script: "probe.sh", interval: 300))
    eq(first(cond, last: nil, now: "2026-12-03 10:00"), "nil", "条件任务没有时间")
    eq(show(TaskSchedule.next(cond, after: date("2026-12-03 10:00"), calendar: sh)), "nil", "条件任务没有下一次")
}

section("触发器校验、给人看的一句") {
    check(TaskTrigger.daily(hour: 24, minute: 0).problem != nil, "24 点不行")
    check(TaskTrigger.daily(hour: 9, minute: 60).problem != nil, "60 分不行")
    check(TaskTrigger.weekly(weekdays: [], hour: 9, minute: 0).problem != nil, "每周一天都没选不行")
    check(TaskTrigger.weekly(weekdays: [0], hour: 9, minute: 0).problem != nil, "星期 0 不行（1 = 周一 … 7 = 周日）")
    check(TaskTrigger.dailyIdle(afterHour: 4, idleMinutes: 0).problem != nil, "空闲 0 分钟不行")
    check(TaskTrigger.condition(TaskProbe(script: "../x.sh", interval: 60)).problem != nil, "探针不能在任务目录外面")
    check(TaskTrigger.condition(TaskProbe(script: "/usr/local/bin/x", interval: 60)).problem != nil, "探针不能写绝对路径")
    check(TaskTrigger.condition(TaskProbe(script: "state/p.sh", interval: 60)).problem != nil, "探针不能放在不进 git 的 state/")
    check(TaskTrigger.condition(TaskProbe(script: "probe.sh", interval: 5)).problem != nil, "探针至少隔 10 秒")
    eq(TaskTrigger.condition(TaskProbe(script: "probes/new-issues.sh", interval: 600)).problem, nil, "子目录里的探针可以")
    eq(TaskTrigger.weekly(weekdays: [3, 1], hour: 9, minute: 0).problem, nil, "正常的每周")
    eq(TaskTrigger.daily(hour: 9, minute: 5).summary(calendar: sh), "每天 09:05", "每天")
    eq(TaskTrigger.weekly(weekdays: [5, 4, 3, 2, 1], hour: 9, minute: 0).summary(calendar: sh), "工作日 09:00", "工作日")
    eq(TaskTrigger.weekly(weekdays: [3, 1], hour: 18, minute: 30).summary(calendar: sh), "每周一、三 18:30", "每周几")
    eq(TaskTrigger.once(date("2026-12-04 15:00")).summary(calendar: sh), "2026-12-04 15:00（一次）", "一次性")
    eq(TaskTrigger.condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在问我")).summary(calendar: sh),
       "探针 probe.sh 每 5 分钟查一次，再筛一道：是不是在问我", "条件")
}

// MARK: - 清单

section("清单存取往返；定义和运行状态分在两处") {
    let dir = tmp("roundtrip")
    let clock = FakeClock(date("2026-12-03 10:00"))
    let store = makeStore(dir, clock)
    let ctx = TaskContext(app: "终端", bundleID: "com.apple.Terminal", excerpt: "make test\n3 failed")
    let a = store.add(utterance: "明天下午三点提醒我把测试再跑一遍", context: ctx, trigger: .once(date("2026-12-04 15:00")), by: .user)
    let b = store.add(utterance: "每天早上九点看看仓库有没有新 issue", trigger: .daily(hour: 9, minute: 0),
                      permission: .granted("可以直接给新 issue 打标签"), by: .user)
    let c = store.add(utterance: "每周一、三上午整理下载文件夹", trigger: .weekly(weekdays: [1, 3], hour: 10, minute: 30), by: .user)
    let d = store.add(utterance: "每天凌晨空闲时把今天的笔记归一下档", trigger: .dailyIdle(afterHour: 4, idleMinutes: 10), by: .user)
    let e = store.add(utterance: "有人在讨论区提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在问我")), by: .agent)
    check(a != nil && b != nil && c != nil && d != nil && e != nil, "五种触发器都加进去了")
    guard let a, let b, let c, let d, let e else { return }
    eq(store.tasks.count, 5, "5 条")
    eq(a.state.nextRun, date("2026-12-04 15:00"), "一次性：下一次就是那个时刻")
    eq(b.state.nextRun, date("2026-12-04 09:00"), "每天 9 点（10 点建的）：明天")
    eq(c.state.nextRun, date("2026-12-07 10:30"), "每周一、三：下周一")
    eq(d.state.nextRun, date("2026-12-03 04:00"), "空闲：今天 4 点（已经过了，等空闲）")
    eq(e.state.nextRun, nil, "条件任务没有下一次")
    eq(a.def.created, date("2026-12-03 10:00"), "创建时间用清单的时钟")
    store.updateState(b.id) { $0.lastSummary = "有 2 个新 issue"; $0.lastOK = true; $0.lastRun = date("2026-12-03 09:00") }

    let reload = makeStore(dir, clock)
    eq(reload.tasks, store.tasks, "重新读回来一模一样（定义 + 状态）")
    eq(reload.task(a.id)?.def.context, ctx, "上下文")
    eq(reload.task(b.id)?.def.permission, .granted("可以直接给新 issue 打标签"), "权限档")
    eq(reload.task(e.id)?.def.trigger.probe?.filter, "是不是在问我", "筛选标准")

    let defs = (try? String(contentsOf: dir.appendingPathComponent("tasks.json"), encoding: .utf8)) ?? ""
    let states = (try? String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)) ?? ""
    check(defs.contains("每天早上九点看看仓库有没有新 issue") && defs.contains("\"kind\" : \"weekly\""), "tasks.json 里是定义")
    check(!defs.contains("nextRun") && !defs.contains("lastSummary"), "tasks.json 里没有运行状态")
    check(states.contains("nextRun") && states.contains("有 2 个新 issue"), "state.json 里是运行状态")
    check(!states.contains("utterance") && !states.contains("仓库有没有新"), "state.json 里没有定义")

    // 改、启停、删
    let edited = reload.edit(b.id, by: .user) { $0.trigger = .daily(hour: 7, minute: 30) }
    eq(edited?.state.nextRun, date("2026-12-04 07:30"), "改了时间：下一次重新算")
    reload.setEnabled(c.id, false, by: .user)
    eq(reload.task(c.id)?.state.nextRun, nil, "停用：没有下一次")
    clock.t = date("2026-12-08 12:00")
    reload.setEnabled(c.id, true, by: .user)
    eq(reload.task(c.id)?.state.nextRun, date("2026-12-09 10:30"), "重新启用：从现在往后算（错过的不补）")
    check(reload.edit(b.id, by: .user) { $0.trigger = .daily(hour: 25, minute: 0) } == nil, "改成不对的触发器：不改")
    eq(reload.task(b.id)?.def.trigger, .daily(hour: 7, minute: 30), "不对的没改进去")
    check(reload.edit(b.id, by: .user) { $0.id = UUID(); $0.utterance = "每天早上七点半看看仓库" }?.id == b.id, "id 改不了")
    let probeDir = reload.taskDir(e.id)
    reload.remove(e.id, by: .user)
    eq(reload.tasks.count, 4, "删掉一条")
    check(!FileManager.default.fileExists(atPath: probeDir.path), "它的目录也删了")
    check(reload.add(utterance: "不对的", trigger: .daily(hour: 25, minute: 0), by: .user) == nil, "触发器不对：加不进去")
    check(reload.add(TaskDefinition(id: a.id, utterance: "重复", trigger: .daily(hour: 9, minute: 0), created: clock.t), by: .user) == nil, "id 重复：加不进去")

    let again = makeStore(dir, clock)
    eq(again.tasks.map(\.def), reload.tasks.map(\.def), "改过以后再读回来一致")
    eq(again.task(b.id)?.def.utterance, "每天早上七点半看看仓库", "改的说法")
    eq(again.task(c.id)?.def.enabled, true, "启停")

    // 运行记录：每条任务一份，记在它自己的 state/ 里
    again.appendRun(TaskRunRecord(taskID: b.id, started: date("2026-12-04 07:30"), duration: 40, ok: true, summary: "没有新情况",
                                  reason: "定时", stopReason: "end_turn", conversation: nil))
    again.appendRun(TaskRunRecord(taskID: c.id, started: date("2026-12-09 10:30"), duration: 95, ok: false, summary: "没跑完：停掉了",
                                  reason: "定时", stopReason: "cancelled", conversation: UUID()))
    again.waitForRecords()
    // 上次写到一半断了：最后是没有换行的半截
    if let h = try? FileHandle(forWritingTo: again.runsURL(b.id)!) { h.seekToEndOfFile(); h.write(Data("{\"写坏的".utf8)); try? h.close() }
    again.appendRun(TaskRunRecord(taskID: b.id, started: date("2026-12-05 07:30"), duration: 30, ok: true, summary: "有 1 个新 issue",
                                  reason: "补跑", stopReason: "end_turn", conversation: nil))
    eq(again.runs(for: b.id).map(\.summary), ["有 1 个新 issue", "没有新情况"], "按任务取、新的在前；写坏的半截跳过，后来的那行没和它粘在一起")
    eq(again.runs().map(\.summary), ["没跑完：停掉了", "有 1 个新 issue", "没有新情况"], "所有任务的：按开始跑的时间合起来")
    eq(again.runs(for: b.id).count, 2, "按任务筛")
    eq(again.runs(for: b.id, limit: 1).first?.reason, "补跑", "limit")
    check(again.runsURL(b.id)!.path.hasPrefix(dir.appendingPathComponent(b.id.uuidString).appendingPathComponent("state").path), "记在任务自己的 state/ 里")
    check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("runs.jsonl").path), "不再写全局的 runs.jsonl")
    eq(again.runs(for: c.id).first?.outcome, .failed, "没写 outcome：没成的算失败")
    eq(again.runs(for: b.id).first?.outcome, .nothing, "没写 outcome：成了、没存对话的算没有新情况")
}

section("读写失败不崩") {
    let clock = FakeClock(date("2026-12-03 10:00"))
    // 整份读不懂：先备份，从空清单开始，照样能加
    let d1 = tmp("corrupt")
    try? "{这不是 JSON".write(to: d1.appendingPathComponent("tasks.json"), atomically: true, encoding: .utf8)
    let s1 = makeStore(d1, clock)
    eq(s1.tasks.count, 0, "读不懂的清单：从空开始")
    let backups = ((try? FileManager.default.contentsOfDirectory(atPath: d1.path)) ?? []).filter { $0.hasPrefix("tasks.json.unreadable-") }
    eq(backups.count, 1, "原来的文件备份了一份")
    check(s1.add(utterance: "每天看看", trigger: .daily(hour: 9, minute: 0), by: .user) != nil, "照样能加")
    eq(makeStore(d1, clock).tasks.count, 1, "新写的能读回来")

    // 一条读不懂：原样留着，写回时照抄
    let d2 = tmp("partial")
    let good = TaskDefinition(utterance: "每天九点", trigger: .daily(hour: 9, minute: 0), created: date("2026-12-01 10:00"))
    let goodJSON = String(data: try! { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }().encode(good), encoding: .utf8)!
    let file = "{\"version\": 1, \"tasks\": [\(goodJSON), {\"id\": \"\(UUID().uuidString)\", \"utterance\": \"以后的新触发器\", \"trigger\": {\"kind\": \"moon\"}}]}"
    try? file.write(to: d2.appendingPathComponent("tasks.json"), atomically: true, encoding: .utf8)
    let s2 = makeStore(d2, clock)
    eq(s2.tasks.map(\.def.utterance), ["每天九点"], "读得懂的那条读出来了")
    s2.add(utterance: "每周五下午", trigger: .weekly(weekdays: [5], hour: 15, minute: 0), by: .user)
    let written = (try? String(contentsOf: d2.appendingPathComponent("tasks.json"), encoding: .utf8)) ?? ""
    check(written.contains("moon") && written.contains("以后的新触发器"), "读不懂的那条原样写回去了")
    eq(makeStore(d2, clock).tasks.count, 2, "两条读得懂的")

    // 运行状态读不懂：从头算
    try? "乱码".write(to: d2.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)
    let s3 = makeStore(d2, clock)
    eq(s3.tasks.count, 2, "状态坏了定义照样在")
    eq(s3.tasks.first?.state.nextRun, date("2026-12-04 09:00"), "下一次重新算出来了")

    // 目录建不了、写不进去：只在内存里，照样能用
    let blocker = tmp("blocked").appendingPathComponent("file")
    try? "x".write(to: blocker, atomically: true, encoding: .utf8)
    let s4 = makeStore(blocker.appendingPathComponent("tasks", isDirectory: true), clock)
    check(s4.add(utterance: "写不进去也要能加", trigger: .daily(hour: 9, minute: 0), by: .user) != nil, "写不进去：不崩，内存里有")
    eq(s4.tasks.count, 1, "内存里 1 条")
    s4.updateState(s4.tasks[0].id) { $0.lastSummary = "x" }
    s4.appendRun(TaskRunRecord(taskID: s4.tasks[0].id, started: clock.t, duration: 1, ok: true, summary: "x", reason: "手动", stopReason: nil, conversation: nil))
    eq(s4.runs().count, 0, "运行记录写不进去：读出来是空的，不崩")

    // 只在内存里的清单（dir = nil）
    let s5 = TaskStore(dir: nil, clock: clock.task, git: false)
    check(s5.add(utterance: "预览用", trigger: .daily(hour: 9, minute: 0), by: .user) != nil, "dir = nil 也能用")
}

// MARK: - git

section("git：定义和探针进 git，运行状态不进；状态变化不产生改动；git 坏了照样能用") {
    guard TaskGit.executable != nil else { print("  （本机没有 git，跳过）"); return }
    let dir = tmp("git")
    let clock = FakeClock(date("2026-12-03 10:00"))
    let store = makeStore(dir, clock, git: true)
    store.waitForGit()
    check(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path), "建了仓库")
    // 创建条件任务：先拿到目录让 Agent 写探针，再加进清单
    let id = UUID()
    let probe = store.taskDir(id).appendingPathComponent("probe.sh")
    try? "#!/bin/sh\necho '{\"hit\": false}'\n".write(to: probe, atomically: true, encoding: .utf8)
    let t = store.add(TaskDefinition(id: id, utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)),
                                     created: clock.t), by: .agent)
    check(t != nil, "加进去了")
    store.waitForGit()
    let commits = { Int(git(dir, "rev-list", "--count", "HEAD")) ?? 0 }
    let lastMessage = { git(dir, "log", "-1", "--format=%s") }
    check(lastMessage().hasPrefix("Agent：新建任务「讨论区有人提到我就看看」"), "提交信息写了谁、做了什么：\(lastMessage())")
    let tracked = git(dir, "ls-files").split(separator: "\n").map(String.init)
    check(tracked.contains("tasks.json") && tracked.contains(".gitignore") && tracked.contains("\(id.uuidString)/probe.sh"), "定义、探针进了 git：\(tracked)")
    check(!tracked.contains("state.json"), "state.json 没进 git")
    let n0 = commits()

    // 运行状态、运行记录、探针游标、work 目录的变化：一个提交都不产生，工作区也是干净的
    store.updateState(id) { $0.lastRun = clock.t; $0.lastSummary = "没有新情况"; $0.runningSince = clock.t }
    store.recordProbe(id, .failed("退出码 1"))
    store.recordProbe(id, .failed("退出码 1"))
    store.appendRun(TaskRunRecord(taskID: id, started: clock.t, duration: 3, ok: true, summary: "没有新情况", reason: "条件命中", stopReason: "end_turn", conversation: nil))
    try? "last-seen=42".write(to: store.probeStateDir(id).appendingPathComponent("cursor"), atomically: true, encoding: .utf8)
    try? "报告".write(to: store.workDir(id).appendingPathComponent("out.md"), atomically: true, encoding: .utf8)
    store.commitFiles(by: .agent, what: "不该有改动")
    store.waitForGit()
    eq(commits(), n0, "状态变化不产生提交")
    eq(git(dir, "status", "--porcelain"), "", "工作区干净（状态、游标、work 都被忽略）")
    eq(store.task(id)?.state.probeErrors, 2, "探针连续出错 2 次记在状态里")
    store.recordProbe(id, .miss(note: "没有新的"))
    eq(store.task(id)?.state.probeErrors, 0, "成功一次清零")
    eq(store.task(id)?.state.lastProbeNote, "没有新的", "最近一次的 note")

    // 定义变了：用户停用 → 一次提交
    store.setEnabled(id, false, by: .user)
    store.waitForGit()
    eq(commits(), n0 + 1, "停用：一次提交")
    eq(lastMessage(), "用户：改了任务「讨论区有人提到我就看看」：停用", "提交信息")
    // 探针脚本变了：Agent 修完调 commitFiles
    try? "#!/bin/sh\necho '{\"hit\": true, \"items\": [\"a\"]}'\n".write(to: probe, atomically: true, encoding: .utf8)
    store.commitFiles(by: .agent, what: "修了探针 probe.sh")
    store.waitForGit()
    eq(commits(), n0 + 2, "改探针：一次提交")
    eq(lastMessage(), "Agent：修了探针 probe.sh", "提交信息")
    // 前面模拟了运行中，停用不代表已经跑完。结束前不能移走正在使用的目录。
    let busyRemoval = store.remove(id, by: .user)
    if case .failure(.running) = busyRemoval { check(true, "运行中不能移到废纸篓") }
    else { check(false, "运行中必须提示先停止") }
    check(store.task(id)?.state.runningSince != nil && FileManager.default.fileExists(atPath: probe.path), "运行状态和探针未改变")
    store.updateState(id) { $0.runningSince = nil }
    // 删掉：一次提交，探针从仓库里拿掉（历史里还有）
    store.remove(id, by: .user)
    store.waitForGit()
    eq(lastMessage(), "用户：删除任务「讨论区有人提到我就看看」", "删除的提交")
    check(!git(dir, "ls-files").contains("probe.sh"), "探针从仓库里拿掉了")
    check(git(dir, "log", "--all", "--format=%H", "--", "\(id.uuidString)/probe.sh").split(separator: "\n").count >= 2, "历史里还有")

    // 没有 git：照样读写
    let saved = TaskGit.executable
    TaskGit.executable = "/nonexistent/git"
    let d2 = tmp("nogit")
    let s2 = makeStore(d2, clock, git: true)
    check(s2.add(utterance: "没有 git 也要能加", trigger: .daily(hour: 9, minute: 0), by: .user) != nil, "没有 git：照样能加")
    s2.waitForGit()
    check(!FileManager.default.fileExists(atPath: d2.appendingPathComponent(".git").path), "没建仓库")
    eq(makeStore(d2, clock).tasks.count, 1, "读回来 1 条")
    TaskGit.executable = saved

    // 仓库坏了：照样读写
    let d3 = tmp("badrepo")
    let s3 = makeStore(d3, clock, git: true)
    s3.waitForGit()
    try? "garbage".write(to: d3.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    check(s3.add(utterance: "仓库坏了也要能加", trigger: .daily(hour: 9, minute: 0), by: .user) != nil, "仓库坏了：照样能加")
    s3.waitForGit()
    eq(makeStore(d3, clock).tasks.count, 1, "读回来 1 条")
}

section("废纸篓拒绝、重试和重启恢复。任务状态、原件和结果对话各自核对") {
    let fm = FileManager.default
    let env = makeEnv("remove-retry", now: "2026-12-03 08:00")
    let store = env.store, dir = store.dir!
    let watcher = FakeWatcher()
    env.scheduler.watcher = watcher
    let task = store.add(utterance: "导出当周清单", trigger: .condition(TaskProbe(script: "check.sh", interval: 300)), by: .user)!
    let other = store.add(utterance: "保留这条", trigger: .daily(hour: 10, minute: 0), enabled: false, by: .user)!
    let id = task.id, path = store.taskDir(id)
    let probe = path.appendingPathComponent("check.sh")
    try? "测试用的原文".write(to: probe, atomically: true, encoding: .utf8)
    let historyDir = tmp("remove-history")
    let conversation = ConversationRecord(started: env.clock.t, updated: env.clock.t, agent: "测试",
                                          turns: [ConversationTurn(role: .assistant, text: "原结果")])
    let record = historyDir.appendingPathComponent("conversations/\(conversation.id.uuidString).json")
    try? fm.createDirectory(at: record.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try? encoder.encode(conversation).write(to: record)
    store.appendRun(runRecord(id, env.clock.t, .result, "成功", conversation: conversation.id))
    store.appendCheck(TaskProbeCheck(taskID: id, at: env.clock.t, result: .miss))
    let oldTasks = store.tasks
    let oldDefinitions = try? Data(contentsOf: store.definitionsURL!)
    let oldState = try? Data(contentsOf: store.stateURL!)
    let beforeTrash = tmpRoot.appendingPathComponent("crash-before-trash")
    let afterTrash = tmpRoot.appendingPathComponent("crash-after-trash")
    let staged = dir.appendingPathComponent(".tapkite-removing/\(id.uuidString)")
    let journal = dir.appendingPathComponent(".tapkite-removing/pending.json")
    pump()
    check(watcher.fires[id] != nil, "条件任务在监视中")
    var attempts = 0
    store.removeDirectory = { target in
        attempts += 1
        check(target.path == staged.path && !fm.fileExists(atPath: path.path), "先在同卷整体暂存")
        check(fm.fileExists(atPath: target.appendingPathComponent("check.sh").path), "暂存目录保留探针")
        check(fm.fileExists(atPath: target.appendingPathComponent("state/.tapkite/runs.jsonl").path), "待写的运行记录也进入暂存")
        eq(store.tasks, oldTasks, "移入成功前不发布清单变化")
        try fm.copyItem(at: dir, to: beforeTrash)
        throw CocoaError(.fileWriteNoPermission)
    }
    func failure(_ outcome: Result<Void, TaskRemovalFailure>) -> TaskRemovalFailure? {
        if case .failure(let issue) = outcome { return issue }
        return nil
    }
    eq(failure(store.remove(id, by: .user, expected: task.def)), .trash, "废纸篓失败明确报告")
    eq(attempts, 1, "只请求一次，没有永久移除兜底")
    eq(store.tasks, oldTasks, "启用、停用、调度和任务定义保持不变")
    eq(try? Data(contentsOf: store.definitionsURL!), oldDefinitions, "清单原样恢复")
    eq(try? Data(contentsOf: store.stateURL!), oldState, "状态文件原样恢复")
    eq(try? String(contentsOf: probe, encoding: .utf8), "测试用的原文", "探针恢复")
    eq(store.runs(for: id).first?.conversation, conversation.id, "失败后保留同轮记录")
    eq(store.checks(for: id).count, 1, "失败后保留检查记录")
    check(!fm.fileExists(atPath: journal.path) && !fm.fileExists(atPath: staged.path), "已回滚时清除本次暂存")
    eq(store.removalLocation(id)?.path, path.path, "失败时访达定位到原任务目录")
    pump()
    check(watcher.fires[id] != nil && env.runner.calls.isEmpty, "失败没有停用条件监视，也没有额外触发任务")
    let restored = makeStore(beforeTrash, env.clock)
    eq(restored.tasks, oldTasks, "模拟移入前退出，再启动恢复任务及启用状态")
    eq(restored.runs(for: id).first?.conversation, conversation.id, "再启动恢复结果关联")
    eq(restored.checks(for: id).count, 1, "再启动恢复检查记录")
    check(restored.removalIssue == nil && restored.removalLocation(id)?.lastPathComponent == id.uuidString, "恢复后没有悬挂错误")

    let bin = tmpRoot.appendingPathComponent("test-trash")
    store.removeDirectory = { target in
        attempts += 1
        try fm.moveItem(at: target, to: bin)
        try fm.copyItem(at: dir, to: afterTrash)
    }
    eq(failure(store.remove(id, by: .user, expected: task.def)), nil, "重试成功")
    eq(attempts, 2, "只有重试才再次请求")
    check(store.task(id) == nil && store.task(other.id)?.def.enabled == false, "仅移走目标")
    pump()
    check(watcher.fires[id] == nil, "成功后才解绑监视")
    check(fm.fileExists(atPath: bin.appendingPathComponent("state/.tapkite/runs.jsonl").path), "运行记录跟随目录")
    check(fm.fileExists(atPath: bin.appendingPathComponent("state/.tapkite/checks.jsonl").path), "检查记录跟随目录")
    eq(History(dir: historyDir).conversation(conversation.id)?.turns.first?.text, "原结果", "已保存的结果对话仍在独立资料库")
    let completed = makeStore(afterTrash, env.clock)
    eq(completed.tasks, store.tasks, "模拟移入后退出，再启动不会恢复已经移走的任务")
    check(completed.removalIssue == nil, "移入完成的暂存记录能收尾")
}

section("任务移除不使用陈旧确认，不跨目录，不取消正在运行或排队的任务") {
    let env = makeEnv("remove-changing", now: "2026-12-03 08:00")
    let a = env.store.add(utterance: "启动中的任务", trigger: .daily(hour: 10, minute: 0), by: .user)!
    let b = env.store.add(utterance: "接着跑的任务", trigger: .daily(hour: 11, minute: 0), by: .user)!
    let fm = FileManager.default
    var attempts = 0
    env.store.removeDirectory = { _ in attempts += 1; throw CocoaError(.fileWriteNoPermission) }
    env.scheduler.runNow(a.id)
    env.scheduler.runNow(b.id)
    if case .failure(.running) = env.store.remove(a.id, by: .user) { check(true, "等待当前执行结束") }
    else { check(false, "正在执行时必须拒绝") }
    eq(env.scheduler.current?.taskID, a.id, "运行项不改变")
    eq(env.runner.cancels, 0, "不提前取消执行")
    if case .failure(.trash) = env.store.remove(b.id, by: .user) { check(true, "失败保持排队") }
    else { check(false, "队列任务也要核对移动结果") }
    eq(env.scheduler.queue.map(\.taskID), [b.id], "失败不提前移除排队")
    env.runner.complete()
    eq(env.scheduler.current?.taskID, b.id, "前一条完成后仍正常调度")
    env.runner.complete()
    env.store.setEnabled(b.id, false, by: .user)
    if case .failure(.changed) = env.store.remove(b.id, by: .agent, expected: b.def) { check(true, "旧确认被拒绝") }
    else { check(false, "旧确认不能移除新状态") }
    eq(env.store.task(b.id)?.def.enabled, false, "停用仍是停用")
    let dir = env.store.dir!, path = env.store.taskDir(b.id), external = tmp("outside-task")
    let marker = external.appendingPathComponent("keep.txt")
    try? "不可移动".write(to: marker, atomically: true, encoding: .utf8)
    try? fm.moveItem(at: path, to: dir.appendingPathComponent("backed-up"))
    try? fm.createSymbolicLink(at: path, withDestinationURL: external)
    if case .failure(.inaccessible) = env.store.remove(b.id, by: .user) { check(true, "任务目录换成链接时拒绝") }
    else { check(false, "拒绝访问外部目录") }
    eq(env.store.removalLocation(b.id)?.path, dir.path, "无法核实目标时访达只定位父目录")
    eq(try? String(contentsOf: marker, encoding: .utf8), "不可移动", "外部原件仍在")
    eq(attempts, 1, "运行冲突、旧确认、越界均未触达废纸篓")
    let current = try? Data(contentsOf: env.store.definitionsURL!)
    let changed = (current ?? Data()) + Data("\n".utf8)
    try? changed.write(to: env.store.definitionsURL!)
    if case .failure(.changed) = env.store.remove(a.id, by: .user) { check(true, "磁盘清单已变，拒绝覆盖") }
    else { check(false, "应提示清单已变") }
    eq(try? Data(contentsOf: env.store.definitionsURL!), changed, "外部写入保留")
}

// MARK: - 调度

section("到点跑；睡过头只补一次") {
    busy = false; idle = 0
    let env = makeEnv("sched-daily", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 08:59")
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "还没到：不跑")
    env.clock.t = date("2026-12-03 09:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "到点：跑")
    eq(dueOf(env.runner.calls.first?.firing), date("2026-12-03 09:00"), "本该的时刻")
    eq(env.runner.calls.first?.firing.reasonWord(at: env.clock.t), "定时", "按时的叫「定时」")
    eq(env.store.task(t.id)?.state.runningSince, date("2026-12-03 09:00"), "开始时记下在跑")
    eq(env.store.task(t.id)?.state.nextRun, date("2026-12-04 09:00"), "开始时就算好下一次")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "在跑：不重复排")
    check(env.scheduler.isRunning, "isRunning")
    env.clock.t = date("2026-12-03 09:02")
    env.runner.complete(summary: "有 2 个新 issue")
    check(!env.scheduler.isRunning, "跑完了")
    eq(env.store.task(t.id)?.state.runningSince, nil, "跑完清掉在跑")
    eq(env.store.task(t.id)?.state.lastSummary, "有 2 个新 issue", "结果摘要")
    eq(env.store.task(t.id)?.state.lastOK, true, "成没成")
    eq(env.store.runs(for: t.id).count, 1, "runs.jsonl 一行")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "跑完同一天不再跑")

    // 电脑睡了三天多：醒来只补一次
    env.clock.t = date("2026-12-06 15:20")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "醒来补跑一次")
    eq(dueOf(env.runner.calls.last?.firing), date("2026-12-04 09:00"), "补的是最早错过的那次")
    eq(env.runner.calls.last?.firing.reasonWord(at: env.clock.t), "补跑", "晚了 5 分钟以上叫「补跑」")
    eq(env.store.task(t.id)?.state.nextRun, date("2026-12-07 09:00"), "下一次从现在往后算：明天 9 点")
    env.runner.complete()
    env.scheduler.tick()
    env.clock.t = date("2026-12-06 23:59")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "错过的 5、6 号不再一个个补")
    eq(env.store.runs(for: t.id).count, 2, "一共两行运行记录")
    env.clock.t = date("2026-12-07 09:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 3, "之后照常按时")
    env.runner.complete()
}

section("排队、一次只跑一个、有对话在跑就等") {
    busy = false; idle = 0
    let env = makeEnv("sched-queue", now: "2026-12-03 08:00")
    let a = env.store.add(utterance: "九点整理下载文件夹", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let b = env.store.add(utterance: "九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let c = env.store.add(utterance: "九点十分备份笔记", trigger: .daily(hour: 9, minute: 10), by: .user)!
    env.clock.t = date("2026-12-03 09:00")
    env.scheduler.tick()
    eq(env.runner.calls.map(\.task.id), [a.id], "同时到点：先跑第一个")
    eq(env.scheduler.queue.map(\.taskID), [b.id], "第二个排着")
    env.clock.t = date("2026-12-03 09:10")
    env.scheduler.tick()
    eq(env.scheduler.queue.map(\.taskID), [b.id, c.id], "后到点的排在后面")
    env.runner.complete()
    eq(env.runner.calls.map(\.task.id), [a.id, b.id], "前一个跑完，下一个马上接上")
    eq(env.runner.waiting, 1, "还是一次只跑一个")
    env.runner.complete()
    env.runner.complete()
    eq(env.runner.calls.map(\.task.id), [a.id, b.id, c.id], "按顺序跑完")
    check(env.scheduler.queue.isEmpty && !env.scheduler.isRunning, "队空了")

    // 有对话在跑：到点了也等着
    busy = true
    env.clock.t = date("2026-12-04 09:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 3, "有对话在跑：不抢")
    eq(env.scheduler.queue.count, 2, "到点的排着")
    env.clock.t = date("2026-12-04 09:20")
    env.scheduler.tick()
    eq(env.runner.calls.count, 3, "还在跑：继续等")
    eq(env.scheduler.queue.count, 3, "c 也到点了，一起等")
    // 手动的不等
    env.scheduler.runNow(c.id)
    eq(env.runner.calls.count, 4, "手动跑：不等对话")
    eq(env.runner.calls.last?.firing.reason, .manual, "手动")
    eq(env.store.task(c.id)?.state.nextRun, date("2026-12-04 09:10"), "手动跑不动下一次")
    env.runner.complete()
    eq(env.runner.calls.count, 4, "手动的跑完，定时的还在等对话")
    busy = false
    env.scheduler.tick()
    eq(env.runner.calls.count, 5, "对话结束：开始跑")
    env.runner.complete(); env.runner.complete(); env.runner.complete()
    eq(env.runner.calls.count, 7, "排着的都跑完")
    eq(Set(env.runner.calls.suffix(3).map(\.task.id)), [a.id, b.id, c.id], "a、b、c 各一次")

    // 排着的时候被停用了：轮到它时不跑
    busy = true
    env.clock.t = date("2026-12-05 09:00")
    env.scheduler.tick()
    eq(env.scheduler.queue.count, 2, "a、b 排着")
    env.store.setEnabled(a.id, false, by: .user)
    busy = false
    env.scheduler.tick()
    eq(env.runner.calls.last?.task.id, b.id, "停用的 a 跳过，跑 b")
    env.runner.complete()
    check(env.scheduler.queue.isEmpty, "a 没再排进来")

    // 停用的到点也不跑
    env.clock.t = date("2026-12-06 09:30")
    env.scheduler.tick()
    check(!env.runner.calls.suffix(2).contains { $0.task.id == a.id }, "停用的不跑")
    while env.runner.waiting > 0 { env.runner.complete() }
    // 停掉正在跑的：交给 runner
    env.scheduler.runNow(a.id)
    env.scheduler.cancelCurrent()
    eq(env.runner.cancels, 1, "停下交给 runner")
    env.runner.complete(ok: false, summary: "没跑完：停掉了")
    eq(env.store.task(a.id)?.state.lastOK, false, "没成记下")
}

section("每天某点后第一次空闲") {
    busy = false; idle = 0
    let env = makeEnv("sched-idle", now: "2026-12-03 03:00")
    let t = env.store.add(utterance: "凌晨空闲时把笔记归档", trigger: .dailyIdle(afterHour: 4, idleMinutes: 10), by: .user)!
    eq(t.state.nextRun, date("2026-12-03 04:00"), "今天 4 点")
    env.clock.t = date("2026-12-03 03:59"); idle = 3600
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "没到 4 点：空闲也不跑")
    env.clock.t = date("2026-12-03 05:00"); idle = 60
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "过了 4 点但人在用：不跑")
    check(env.scheduler.queue.isEmpty, "也不排队（等空闲）")
    idle = 601
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "空闲 10 分钟：跑")
    env.runner.complete()
    eq(env.store.task(t.id)?.state.nextRun, date("2026-12-04 04:00"), "下一次明天 4 点")
    env.clock.t = date("2026-12-03 23:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "当天不再跑")
    env.clock.t = date("2026-12-06 13:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "隔了几天：空闲时补一次")
    env.runner.complete()
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "只补一次")
    eq(env.store.task(t.id)?.state.nextRun, date("2026-12-07 04:00"), "下一次明天 4 点")
}

section("一次性：到点跑一次，跑完停用；错过了补一次") {
    busy = false; idle = 0
    let env = makeEnv("sched-once", now: "2026-12-03 10:00")
    let t = env.store.add(utterance: "中午十二点提醒我给打印机换墨盒", trigger: .once(date("2026-12-03 12:00")), by: .user)!
    env.clock.t = date("2026-12-03 11:59")
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "还没到")
    env.clock.t = date("2026-12-03 12:00").addingTimeInterval(20)
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "到点跑")
    eq(env.store.task(t.id)?.state.nextRun, nil, "开始时就没有下一次")
    eq(env.store.task(t.id)?.def.enabled, true, "跑完之前还启用着")
    env.runner.complete()
    eq(env.store.task(t.id)?.def.enabled, false, "跑完自动停用")
    env.clock.t = date("2026-12-04 12:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "不再跑")

    // 睡过了那个时刻：醒来补一次
    let u = env.store.add(utterance: "下午三点看看快递到了没有", trigger: .once(date("2026-12-04 15:00")), by: .user)!
    env.clock.t = date("2026-12-05 09:00")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "错过了：补一次")
    eq(env.runner.calls.last?.firing.reasonWord(at: env.clock.t), "补跑", "叫「补跑」")
    env.runner.complete(ok: false, summary: "没跑完：停掉了")
    eq(env.store.task(u.id)?.def.enabled, false, "没成也停用（要再跑让用户重新定）")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "不再跑")

    // 手动跑一下不停用
    let v = env.store.add(utterance: "周末提醒我整理照片", trigger: .once(date("2026-12-06 10:00")), by: .user)!
    env.scheduler.runNow(v.id)
    env.runner.complete()
    eq(env.store.task(v.id)?.def.enabled, true, "手动跑一下：照样启用")
    eq(env.store.task(v.id)?.state.nextRun, date("2026-12-06 10:00"), "到点照跑")
}

section("条件命中、监视器同步") {
    busy = false; idle = 0
    let env = makeEnv("sched-cond", now: "2026-12-03 10:00")
    let watcher = FakeWatcher()
    let c = env.store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    let timed = env.store.add(utterance: "每天九点", trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.scheduler.watcher = watcher
    eq(watcher.log, ["watch 300"], "设上监视器：启用着的条件任务交给它")
    check(watcher.fires[c.id] != nil, "盯着这条")
    // 命中：排队、跑，带上命中的内容
    watcher.fires[c.id]?(TaskConditionHit(items: ["#12 有人问部署脚本怎么用"], note: "1 条新的"))
    eq(env.runner.calls.count, 1, "命中就跑")
    eq(env.runner.calls.first?.firing.reason, .condition(TaskConditionHit(items: ["#12 有人问部署脚本怎么用"], note: "1 条新的")), "带上命中的内容")
    eq(env.store.task(c.id)?.state.nextRun, nil, "条件任务没有下一次")
    eq(env.store.task(c.id)?.state.lastRun, date("2026-12-03 10:00"), "记下上次跑")
    // 跑着的时候又命中：排一个，跑完接着跑
    env.scheduler.conditionMet(c.id, hit: TaskConditionHit(items: ["#13"]))
    env.scheduler.conditionMet(c.id, hit: TaskConditionHit(items: ["#13", "#14"]))
    eq(env.scheduler.queue.count, 1, "跑着时又命中：只排一个")
    env.runner.complete()
    eq(env.runner.calls.last?.firing.reason, .condition(TaskConditionHit(items: ["#13", "#14"])), "排着的换成最新的命中")
    env.runner.complete()
    // 按时任务、停用的条件任务：conditionMet 不理
    env.scheduler.conditionMet(timed.id, hit: TaskConditionHit())
    eq(env.runner.calls.count, 2, "按时任务不吃条件命中")
    // 改探针间隔：重新交一次；停用：收回来；删掉同理
    env.store.edit(c.id, by: .user) { $0.trigger = .condition(TaskProbe(script: "probe.sh", interval: 600)) }
    pump()
    eq(watcher.log.last, "watch 600", "改了探针：按新的重新盯")
    env.store.setEnabled(c.id, false, by: .user)
    pump()
    eq(watcher.log.last, "unwatch", "停用：不盯了")
    env.scheduler.conditionMet(c.id, hit: TaskConditionHit())
    eq(env.runner.calls.count, 2, "停用的命中了也不跑")
    env.store.setEnabled(c.id, true, by: .user)
    pump()
    eq(watcher.log.last, "watch 600", "重新启用：接着盯")
    let c2 = env.store.add(utterance: "下载文件夹多了安装包就提醒我", trigger: .condition(TaskProbe(script: "probe.sh", interval: 120)), by: .agent)!
    pump()
    check(watcher.fires[c2.id] != nil, "新建的条件任务：交给监视器")
    env.store.remove(c2.id, by: .user)
    pump()
    check(watcher.fires[c2.id] == nil, "删掉：不盯了")
}

section("总开关「允许在后台自动运行」：关着只跑手动的；打开后错过的不补一串") {
    busy = false; idle = 0; autoRunOn = true
    defer { autoRunOn = true }
    let env = makeEnv("sched-autorun", now: "2026-12-03 08:00")
    let watcher = FakeWatcher()
    let daily = env.store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let once = env.store.add(utterance: "十点提醒我给打印机换墨盒", trigger: .once(date("2026-12-03 10:00")), by: .user)!
    let idleTask = env.store.add(utterance: "空闲时把笔记归档", trigger: .dailyIdle(afterHour: 4, idleMinutes: 10), by: .user)!
    let cond = env.store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    env.scheduler.watcher = watcher
    check(watcher.fires[cond.id] != nil, "开着：条件任务交给监视器")

    // 关掉：到点的、空闲的、一次性的、条件命中都不跑，探针也不查
    autoRunOn = false
    env.scheduler.autoRunChanged()
    eq(watcher.log.last, "unwatch", "关掉：条件任务从监视器收回来")
    check(watcher.fires[cond.id] == nil, "不盯了")
    env.clock.t = date("2026-12-03 11:00"); idle = 3600
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "关着：每天的、一次性的、空闲的都到点了也不跑")
    check(env.scheduler.queue.isEmpty, "也不排队")
    env.scheduler.conditionMet(cond.id, hit: TaskConditionHit(items: ["#1"]))
    eq(env.runner.calls.count, 0, "关着：路上的条件命中也不跑")
    let c2 = env.store.add(utterance: "下载文件夹多了安装包就提醒我", trigger: .condition(TaskProbe(script: "probe.sh", interval: 120)), by: .agent)!
    pump()
    check(watcher.fires[c2.id] == nil, "关着新建的条件任务：也不交给监视器")
    env.scheduler.runNow(daily.id)
    eq(env.runner.calls.count, 1, "关着：手动照样跑")
    eq(env.runner.calls.last?.firing.reason, .manual, "是手动的")
    env.runner.complete()
    eq(env.store.task(daily.id)?.state.nextRun, date("2026-12-03 09:00"), "手动跑不动下一次")

    // 关了两天再打开：每天的错过就错过了，一次性的补一次，今天某点后空闲的今天跑
    env.clock.t = date("2026-12-05 09:30")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "关着的两天里一次都没跑")
    autoRunOn = true
    env.scheduler.autoRunChanged()
    eq(env.store.task(daily.id)?.state.nextRun, date("2026-12-06 09:00"), "每天的：从现在往后算，不补关着时错过的")
    eq(env.store.task(once.id)?.state.nextRun, date("2026-12-03 10:00"), "一次性的没跑过：照旧到点（马上补）")
    eq(env.store.task(idleTask.id)?.state.nextRun, date("2026-12-05 04:00"), "某点后空闲的：今天还没跑过就今天")
    check(watcher.fires[cond.id] != nil && watcher.fires[c2.id] != nil, "打开：条件任务交还监视器")
    env.scheduler.tick()
    eq(env.runner.calls.last?.task.id, once.id, "一次性的先跑")
    eq(env.runner.calls.last?.firing.reasonWord(at: env.clock.t), "补跑", "叫「补跑」")
    eq(env.scheduler.queue.map(\.taskID), [idleTask.id], "空闲的排在后面")

    // 再关掉：排着的自动触发拿掉，手动排着的留下
    env.scheduler.runNow(daily.id)
    eq(env.scheduler.queue.count, 2, "手动的也排上")
    autoRunOn = false
    env.scheduler.autoRunChanged()
    eq(env.scheduler.queue.map(\.taskID), [daily.id], "关掉：只留手动的")
    env.runner.complete()
    eq(env.runner.calls.last?.task.id, daily.id, "跑完接着跑手动的")
    eq(env.runner.calls.last?.firing.reason, .manual, "手动")
    env.runner.complete()
    check(env.scheduler.queue.isEmpty && !env.scheduler.isRunning, "空闲的那条没跑")
    eq(env.runner.calls.count, 3, "一共跑了三次")

    // 开关被别处改了、没调 autoRunChanged：轮到排着的自动触发时再查一遍
    autoRunOn = true
    env.clock.t = date("2026-12-06 09:00")
    env.scheduler.runNow(cond.id)
    env.scheduler.tick()
    eq(env.scheduler.queue.map(\.taskID), [daily.id, idleTask.id], "到点的排着")
    autoRunOn = false
    env.runner.complete()
    eq(env.runner.calls.count, 4, "轮到时开关关着：不跑")
    check(env.scheduler.queue.isEmpty, "拿出来就扔掉")
}

section("上次跑到一半 TapKite 退出了") {
    let dir = tmp("interrupted")
    let clock = FakeClock(date("2026-12-03 10:00"))
    let s1 = makeStore(dir, clock)
    let a = s1.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let b = s1.add(utterance: "中午提醒我换墨盒", trigger: .once(date("2026-12-03 12:00")), by: .user)!
    s1.updateState(a.id) { $0.runningSince = date("2026-12-04 09:00"); $0.lastRun = date("2026-12-04 09:00"); $0.nextRun = date("2026-12-05 09:00") }
    s1.updateState(b.id) { $0.runningSince = date("2026-12-03 12:00"); $0.lastRun = date("2026-12-03 12:00"); $0.nextRun = nil }
    clock.t = date("2026-12-04 09:30")
    let s2 = makeStore(dir, clock)
    eq(s2.task(a.id)?.state.runningSince, nil, "在跑的标记清掉")
    eq(s2.task(a.id)?.state.lastOK, false, "记成没成")
    eq(s2.task(a.id)?.state.nextRun, date("2026-12-05 09:00"), "下一次不变")
    eq(s2.runs(for: a.id).first?.reason, "中断", "运行记录里记一笔")
    eq(s2.task(b.id)?.def.enabled, false, "跑过的一次性任务停用")
}

// MARK: - 探针

section("探针输出：正常、非法、退出码非 0") {
    eq(TaskProbeOutput.parse(stdout: "{\"hit\": true, \"items\": [\"#12 新回复\", {\"t\": \"x\", \"id\": 2}], \"note\": \"2 条新的\"}\n", exitCode: 0),
       .hit(items: ["#12 新回复", "{\"id\":2,\"t\":\"x\"}"], note: "2 条新的"), "命中：字符串原样，对象写成紧凑 JSON（键排好序）")
    eq(TaskProbeOutput.parse(stdout: "{\"hit\": false}", exitCode: 0), .miss(note: nil), "没命中")
    eq(TaskProbeOutput.parse(stdout: "正在查…\nfetched 3\n{\"hit\": false, \"note\": \"没有新的\"}\n\n", exitCode: 0),
       .miss(note: "没有新的"), "前面的调试行不管，取最后一个非空行")
    eq(TaskProbeOutput.parse(stdout: "{\"hit\": true}", exitCode: 0), .hit(items: [], note: nil), "命中可以不带 items")
    eq(TaskProbeOutput.parse(stdout: "{\"hit\": true, \"items\": [1, true, null, 2.5]}", exitCode: 0),
       .hit(items: ["1", "true", "null", "2.5"], note: nil), "数字、布尔、null 也写成字")
    check(TaskProbeOutput.parse(stdout: "ok", exitCode: 0).isError, "不是 JSON：出错")
    check(TaskProbeOutput.parse(stdout: "", exitCode: 0).isError, "没有输出：出错")
    check(TaskProbeOutput.parse(stdout: "[true]", exitCode: 0).isError, "不是对象：出错")
    check(TaskProbeOutput.parse(stdout: "{\"items\": []}", exitCode: 0).isError, "缺 hit：出错")
    check(TaskProbeOutput.parse(stdout: "{\"hit\": 1}", exitCode: 0).isError, "hit 不是布尔：出错")
    check(TaskProbeOutput.parse(stdout: "{\"hit\": \"true\"}", exitCode: 0).isError, "hit 是字符串：出错")
    check(TaskProbeOutput.parse(stdout: "{\"hit\": true, \"items\": \"#12\"}", exitCode: 0).isError, "items 不是数组：出错")
    let bad = TaskProbeOutput.parse(stdout: "{\"hit\": true}", exitCode: 6, stderr: "curl: (6) Could not resolve host\n")
    if case .failed(let why) = bad {
        check(why.hasPrefix("退出码 6") && why.contains("Could not resolve host"), "退出码非 0：出错，带上 stderr 最后一行（\(why)）")
    } else {
        check(false, "退出码非 0 应该算出错，哪怕输出了 hit：\(bad)")
    }
}

section("探针真跑一次（临时脚本）") {
    let clock = FakeClock(date("2026-12-03 10:00"))
    let store = makeStore(tmp("probe-run"), clock)
    let t = store.add(utterance: "有新文件就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 60)), by: .agent)!
    let script = store.taskDir(t.id).appendingPathComponent("probe.sh")
    // 没有执行权限：交给 /bin/sh。游标写在 TAPKITE_TASK_STATE
    try? """
    echo "checking" >&2
    n=$(cat "$TAPKITE_TASK_STATE/cursor" 2>/dev/null || echo 0)
    echo $((n + 1)) > "$TAPKITE_TASK_STATE/cursor"
    echo "{\\"hit\\": true, \\"items\\": [\\"$TAPKITE_TASK_ID\\"], \\"note\\": \\"第 $((n + 1)) 次\\"}"
    """.write(to: script, atomically: true, encoding: .utf8)
    let r1 = ShellProbeRunner.runSync(script: script, dir: store.taskDir(t.id), state: store.probeStateDir(t.id), taskID: t.id, timeout: 10)
    eq(r1, .hit(items: [t.id.uuidString], note: "第 1 次"), "跑出来、环境变量给到了")
    let r2 = ShellProbeRunner.runSync(script: script, dir: store.taskDir(t.id), state: store.probeStateDir(t.id), taskID: t.id, timeout: 10)
    eq(r2, .hit(items: [t.id.uuidString], note: "第 2 次"), "游标脚本自己记、下次接着用")
    try? "#!/bin/sh\necho oops >&2\nexit 3\n".write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)
    let r3 = ShellProbeRunner.runSync(script: script, dir: store.taskDir(t.id), state: store.probeStateDir(t.id), taskID: t.id, timeout: 10)
    eq(r3, .failed("退出码 3：oops"), "有执行权限：直接跑；退出码非 0 算出错")
    try? "#!/bin/sh\nsleep 5\necho '{\"hit\": false}'\n".write(to: script, atomically: true, encoding: .utf8)
    let started = Date()
    let r4 = ShellProbeRunner.runSync(script: script, dir: store.taskDir(t.id), state: store.probeStateDir(t.id), taskID: t.id, timeout: 0.5)
    check(r4.isError && Date().timeIntervalSince(started) < 4, "超时：结束它，算出错（\(r4)）")
    try? FileManager.default.removeItem(at: script)
    check(ShellProbeRunner.runSync(script: script, dir: store.taskDir(t.id), state: store.probeStateDir(t.id), taskID: t.id, timeout: 5).isError,
          "脚本不在了：出错")
    // 异步的入口
    var got: TaskProbeOutcome?
    try? "echo '{\"hit\": false, \"note\": \"空\"}'\n".write(to: script, atomically: true, encoding: .utf8)
    ShellProbeRunner().run(t, store: store) { got = $0 }
    let until = Date().addingTimeInterval(5)
    while got == nil && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    eq(got, .miss(note: "空"), "run：结果回到主线程")
    var notCond: TaskProbeOutcome?
    let timed = store.add(utterance: "每天九点", trigger: .daily(hour: 9, minute: 0), by: .user)!
    ShellProbeRunner().run(timed, store: store) { notCond = $0 }
    check(notCond?.isError == true, "不是条件任务：直接出错")
}

// MARK: - 无人值守

section("无人值守：权限档") {
    let work = tmp("permission/ID/work")
    let opts: [(id: String, name: String, kind: String)] = [("always", "总是允许", "allow_always"), ("once", "允许", "allow_once"), ("no", "拒绝", "reject_once")]
    let ro = TaskPermission.readOnly
    func pick(_ k: AgentToolKind, _ detail: String?, _ p: TaskPermission = .readOnly) -> String? {
        TaskPermissionPolicy.choose(kind: k, detail: detail, options: opts, permission: p, workDir: work)
    }
    eq(pick(.edit, work.path + "/report.md"), "once", "只读：写自己的 work 目录 → 只允许这一次")
    eq(pick(.edit, work.path + "/sub/a.txt"), "once", "work 下面的子目录也行")
    eq(pick(.edit, "/Users/someone/Documents/a.md"), "no", "只读：写别处 → 拒绝")
    eq(pick(.edit, work.path + "/../../tasks.json"), "no", "只读：.. 绕出去 → 拒绝")
    eq(pick(.edit, work.path + "shop/a.md"), "no", "只读：前缀相同的别的目录 → 拒绝")
    eq(pick(.edit, "report.md"), "no", "只读：看不出绝对路径 → 拒绝")
    eq(pick(.edit, nil), "no", "只读：看不出路径 → 拒绝")
    eq(pick(.execute, "git log --oneline -5"), "once", "只读：已确认是查询的命令允许一次")
    eq(pick(.other, "send_message"), "no", "只读：其它工具（多半是 MCP）→ 拒绝")
    eq(pick(.read, "/etc/hosts"), "once", "只读：读放行")
    eq(pick(.other, "send_message", .granted("可以直接回复")), "once", "放行档：都允许（只允许这一次）")
    eq(pick(.edit, "/Users/someone/Documents/a.md", .granted("可以改文档")), "once", "放行档：写别处也允许")
    eq(TaskPermissionPolicy.choose(kind: .edit, detail: "/tmp/x", options: [("a", "总是允许", "allow_always")], permission: ro, workDir: work), nil,
       "只读：拒绝时没有拒绝选项 → nil（当拒绝）")
    check(TaskPermissionPolicy.inside("~/sample.md", FileManager.default.homeDirectoryForCurrentUser), "~ 展开后比")
    let outside = tmp("permission/other")
    let alias = work.appendingPathComponent("link")
    try! FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
    eq(pick(.edit, alias.path + "/new.txt"), "no", "目标还没创建也不能经过越界链接")
    eq(pick(.edit, alias.path + "/../work/x"), "no", "链接后面跟 .. 时不做词法折叠")
    check(!TaskPermissionPolicy.inside(alias.path + "/x", alias), "工作目录本身被换成链接也拦截")
    let source = outside.appendingPathComponent("original.md")
    try! "fixture".write(to: source, atomically: true, encoding: .utf8)
    try! FileManager.default.linkItem(at: source, to: work.appendingPathComponent("linked.md"))
    eq(pick(.edit, work.path + "/linked.md"), "no", "不写指向另一文件的硬链接")
    for command in ["git log --output=/tmp/test", "git status && echo data", "git log\npwd", "ls >out", "date +%s",
                    "echo $(pwd)", "gh issue create", "bash -c pwd", "unknown", "git log --oneline -0", "pwd | cat", ""] {
        eq(pick(.execute, command), "no", "拒绝未知命令、参数和复合语法 \(command)")
    }
    eq(pick(.execute, nil), "no", "没有命令原文不能放行")
    eq(pick(.execute, "gh issue list"), "once", "允许单条清单查询")
    for permission in [ro, .granted("明确授权")] {
        eq(TaskPermissionPolicy.choose(kind: .read, detail: nil, options: [("a", "", "allow_always"), ("b", "", "reject_always")],
                                       permission: permission, workDir: work), nil, "不允许永久选择")
        eq(TaskPermissionPolicy.choose(kind: .read, detail: nil, options: [("a", "", "allow_session"), ("b", "", "reject_once")],
                                       permission: permission, workDir: work), "b", "拒绝跨次授权")
    }
    func review(_ kind: AgentToolKind, _ inputs: [[String: Any]], permission: TaskPermission = .readOnly) -> String? {
        var targets = ACPDreamTargets()
        for input in inputs { targets.collect(input) }
        let req = AgentPermissionRequest(title: "只读", detail: work.path + "/report.md", kind: kind, options: opts, dreamTargets: targets)
        return TaskPermissionPolicy.review(req, permission: permission, workDir: work).id
    }
    let edit: [String: Any] = ["kind": "edit", "rawInput": ["file_path": work.path + "/report.md"]]
    eq(review(.edit, [edit]), "once", "审批原始路径")
    eq(review(.edit, [["locations": [["path": source.path]]], edit]), "no", "分次上报的多个位置也必须全部在目录内")
    eq(review(.edit, [edit, ["rawInput": ["action": ["files": [source.path]]]]]), "no", "拒绝嵌套的混合目标")
    eq(review(.edit, [edit, ["content": [["type": "diff", "path": source.path]]]]), "no", "拒绝另一份越界差异")
    eq(review(.edit, [edit, ["rawInput": ["command": "pwd"]]]), "no", "拒绝混合执行和写入")
    eq(review(.edit, [edit, ["locations": [["path": work.path + "/inside"], ["line": 12]]]]), "no", "位置不全的混合请求")
    eq(review(.edit, [edit, ["rawInput": ["patch": "未知补丁格式"]]]), "no", "不能只凭第一个位置放行整份未知补丁")
    eq(review(.edit, [edit, ["kind": "move"]]), "no", "移动文件须能核对两端")
    eq(review(.read, [["rawInput": ["command": "unknown"]]]), "no", "伪装成读取仍按原始命令判断")
    eq(review(.read, [["kind": "unverified"]]), "no", "未知能力不能从标题猜成只读")
    eq(review(.execute, [["rawInput": ["command": ["/bin/zsh", "-lc", "git log --oneline -5"]]]]), "once", "命令数组中已知查询")
    eq(review(.execute, [["rawInput": ["command": ["/bin/zsh", "-lc", "pwd", "unknown"]]]]), "no", "不能丢掉命令数组尾部")
    eq(review(.execute, [["rawInput": ["command": "git log", "args": ["--output=file"]]]]), "no", "不能忽略单独传入的参数")
    eq(review(.execute, [["rawInput": ["command": "pwd", "run_in_background": true]]]), "no", "后台子任务不在只读查询清单")
    eq(review(.think, [["kind": "switch_mode"]], permission: .granted("允许回复")), "no", "已授权任务也不能切到完全放行")
    eq(review(.read, [["_meta": ["is_mcp_tool_call": true]]]), "no", "只读任务拒绝外部工具")
    eq(review(.other, [["_meta": ["is_mcp_tool_call": true]]], permission: .granted("允许回复")), "once", "任务显式授权继续按次生效")
}

section("无人值守：提示语、场景、摘要") {
    let created = date("2026-12-01 10:00")
    var def = TaskDefinition(utterance: "每天早上九点看看仓库有没有新 issue，有就帮我分一下类", context: TaskContext(app: "终端", excerpt: "gh issue list\n#12 部署脚本报错"),
                             trigger: .daily(hour: 9, minute: 0), created: created)
    var task = TapKiteTask(def: def, state: TaskState())
    let work = URL(fileURLWithPath: "/Users/someone/tapkite/tasks/\(def.id.uuidString)/work")
    let onTime = TaskFiring(taskID: def.id, reason: .schedule(due: date("2026-12-03 09:00")), queuedAt: date("2026-12-03 09:00"))
    let p1 = UnattendedRun.prompt(task: task, firing: onTime, workDir: work, now: date("2026-12-03 09:00"), calendar: sh)
    check(p1.hasPrefix("【定时任务】"), "开头说明是定时任务、用户不在")
    check(p1.contains("「每天早上九点看看仓库有没有新 issue，有就帮我分一下类」"), "用户原话")
    check(p1.contains("在「终端」里") && p1.contains("> gh issue list\n> #12 部署脚本报错"), "发起时的上下文（引用）")
    check(p1.contains("每天 09:00") && p1.contains("12月3日 09:00 按时触发"), "触发方式、按时")
    check(p1.contains("【权限：只读】") && p1.contains(work.path) && p1.contains("不要对外做动作"), "只读档的规矩和 work 目录")
    check(p1.contains("第一行用一句话写结论"), "要第一行当摘要")
    check(!p1.contains("补跑"), "按时的不提补跑")

    let late = TaskFiring(taskID: def.id, reason: .schedule(due: date("2026-12-01 09:00")), queuedAt: date("2026-12-03 15:00"))
    let p2 = UnattendedRun.prompt(task: task, firing: late, workDir: work, now: date("2026-12-03 15:00"), calendar: sh)
    check(p2.contains("本该在 12月1日 09:00 跑") && p2.contains("补跑一次") && p2.contains("不用把错过的每一次都补上"), "补跑的说明")

    def.permission = .granted("可以直接给 issue 打标签")
    def.trigger = .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是新的问题报告"))
    def.context = nil
    task = TapKiteTask(def: def, state: TaskState())
    let hit = TaskFiring(taskID: def.id, reason: .condition(TaskConditionHit(items: ["#13 安装失败", "#14 文档错字"], note: "2 条新的")), queuedAt: date("2026-12-03 11:00"))
    let p3 = UnattendedRun.prompt(task: task, firing: hit, workDir: work, now: date("2026-12-03 11:00"), calendar: sh)
    check(p3.contains("条件命中") && p3.contains("「是不是新的问题报告」这一道筛选"), "条件命中、筛选")
    check(p3.contains("探针说：2 条新的") && p3.contains("- #13 安装失败\n- #14 文档错字"), "命中的内容列出来")
    check(p3.contains("【权限：用户放行】") && p3.contains("可以直接给 issue 打标签"), "放行档写明放行了什么")
    check(!p3.contains("说这句话时"), "没有上下文就不写")
    let manual = TaskFiring(taskID: def.id, reason: .manual, queuedAt: date("2026-12-03 11:00"))
    check(UnattendedRun.prompt(task: task, firing: manual, workDir: work, now: date("2026-12-03 11:00"), calendar: sh).contains("用户手动"), "手动")

    let scene = UnattendedRun.scene(task: task, firing: late, started: date("2026-12-03 15:00"), calendar: sh)
    check(scene.hasPrefix("定时任务：") && scene.contains(def.id.uuidString) && scene.contains("补跑"), "对话记录的场景：哪条任务、哪一次")

    eq(UnattendedRun.summary("**结论：有 2 个新 issue，都分好类了。**\n\n- #13 安装失败：bug"), "结论：有 2 个新 issue，都分好类了。", "摘要：第一句，去掉加粗")
    eq(UnattendedRun.summary("\n\n# 没有新情况\n查了最近 24 小时"), "没有新情况", "摘要：去掉标题记号、跳过空行")
    eq(UnattendedRun.summary("- 第一条\n- 第二条"), "第一条", "摘要：去掉列表记号")
    eq(UnattendedRun.summary(""), "（没有写结论）", "摘要：空的")
    eq(UnattendedRun.summary(String(repeating: "长", count: 100)).count, 81, "摘要：截到 80 字加省略号")
    eq(UnattendedRun.whyText("error：适配器退出了", timeout: 1200), "适配器退出了", "出错原因")
    eq(UnattendedRun.whyText("timeout", timeout: 1200), "超过 20 分钟没做完，停掉了", "超时")
    eq(UnattendedRun.appName, "TapKite 定时任务", "对话记录里认得出的名字")
    eq(TaskPermission.readOnly.summary, "只读", "权限档的一句")

    // 收尾的标记：怎么写、什么算有、什么算没有、拿不准写哪个
    for k in ["TAPKITE-RESULT: show", "TAPKITE-RESULT: quiet", "拿不准就写 show", "要用户决定或处理", "每次都要告诉他", "和上次比有了变化", "没有新情况，也没有要用户做的",
              "不加粗、不放进代码块", "只在这次回答的末尾写一次"] {
        check(p1.contains(k), "提示语里有「\(k)」")
    }
    check(p1.hasSuffix("用户之后接着问时不用再写。"), "标记的说明在最后")
    check(!p1.contains("上一次"), "没跑过：不提上一次")
    let prev = TaskRunRecord(taskID: def.id, started: date("2026-12-02 09:00"), duration: 30, ok: true, summary: "没有新 issue，最新的还是 #45",
                             reason: "定时", outcome: .nothing)
    let p4 = UnattendedRun.prompt(task: task, firing: onTime, workDir: work, now: date("2026-12-03 09:00"), calendar: sh, previous: prev)
    check(p4.contains("上一次（12月2日 09:00）的结论：「没有新 issue，最新的还是 #45」") && p4.contains("和它比有没有变化"), "带上上一次的结论，好比有没有变化")
    let prevFailed = TaskRunRecord(taskID: def.id, started: date("2026-12-02 09:00"), duration: 1200, ok: false, summary: "没跑完：超过 20 分钟没做完，停掉了",
                                   reason: "定时", error: "超过 20 分钟没做完，停掉了")
    check(UnattendedRun.prompt(task: task, firing: onTime, workDir: work, now: date("2026-12-03 09:00"), calendar: sh, previous: prevFailed)
            .contains("上一次（12月2日 09:00）没跑成：超过 20 分钟没做完，停掉了"), "上一次没跑成就说没跑成")
    check(!p3.contains("只等这一次"), "一直盯着的：不提停用")
    def.trigger = .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true))
    let p5 = UnattendedRun.prompt(task: TapKiteTask(def: def, state: TaskState()), firing: hit, workDir: work, now: date("2026-12-03 11:00"), calendar: sh)
    check(p5.contains("这条任务只等这一次：这一轮标 show，TapKite 就停用它") && p5.contains("标 quiet，接着盯"), "只等一次的：说明 show 会停用、quiet 接着盯")
    let unfiltered = TaskFiring(taskID: def.id, reason: .condition(TaskConditionHit(items: ["#13"], unfiltered: "没登录")), queuedAt: date("2026-12-03 11:00"))
    def.trigger = .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是新的问题报告"))
    check(UnattendedRun.prompt(task: TapKiteTask(def: def, state: TaskState()), firing: unfiltered, workDir: work, now: date("2026-12-03 11:00"), calendar: sh)
            .contains("都不值得处理就第一行写「没有新情况」和为什么，最后标 quiet"), "没筛成：不值得处理的标 quiet")
    let repair = TaskFiring(taskID: def.id, reason: .repairProbe(error: "退出码 1"), queuedAt: date("2026-12-03 11:00"))
    let pr = UnattendedRun.prompt(task: TapKiteTask(def: def, state: TaskState()), firing: repair, workDir: work, now: date("2026-12-03 11:00"), calendar: sh)
    check(!pr.contains("TAPKITE-RESULT") && pr.contains(".tapkite/ 是 TapKite 记的运行和检查记录，不要改"), "修探针那一轮不要标记（每次都放回）；提醒别动 .tapkite/")
}

// MARK: - 运行记录、检查记录

func lineCount(_ url: URL?) -> Int {
    guard let url, let d = try? Data(contentsOf: url) else { return 0 }
    return d.split(separator: 0x0A).count
}

func runRecord(_ id: UUID, _ at: Date, _ outcome: TaskRunOutcome, _ summary: String = "x", conversation: UUID? = nil) -> TaskRunRecord {
    TaskRunRecord(taskID: id, started: at, duration: 10, ok: outcome != .failed, summary: summary, reason: "定时",
                  stopReason: outcome == .failed ? "timeout" : "end_turn", conversation: conversation, outcome: outcome,
                  error: outcome == .failed ? "超过 20 分钟没做完，停掉了" : nil)
}

section("运行记录按任务分开：有上限、重开接着截、删任务后不留、旧的全局 runs.jsonl 不碍事") {
    let dir = tmp("records")
    // 以前的全局运行记录（没发布过，不迁移）：在也不出错、不读
    try? "{\"taskID\": \"00000000-0000-0000-0000-000000000000\", \"ok\": true}\n写坏的\n".write(to: dir.appendingPathComponent("runs.jsonl"), atomically: true, encoding: .utf8)
    let clock = FakeClock(date("2026-12-03 10:00"))
    let store = makeStore(dir, clock)
    store.runCap = 10
    let a = store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let b = store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    eq(store.runs().count, 0, "旧的全局文件不读")
    eq(store.tasks.count, 2, "旧文件在，清单照常读写")
    for i in 0..<25 { store.appendRun(runRecord(a.id, date("2026-12-03 09:00").addingTimeInterval(Double(i) * 60), .nothing, "第 \(i) 次")) }
    store.waitForRecords()
    let n = lineCount(store.runsURL(a.id))
    check(n <= 10 + TaskStore.recordSlack(10) && n >= 10, "文件不无限长：最多上限加一截余量才截一次（现在 \(n) 行）")
    eq(store.runs(for: a.id, limit: 100).count, 10, "读出来最多上限那么多")
    eq(store.runs(for: a.id, limit: 1).first?.summary, "第 24 次", "留下的是最近的")
    eq(store.runs(for: a.id, limit: 100).last?.summary, "第 15 次", "旧的截掉了")
    eq(store.runs(for: b.id).count, 0, "别的任务的不混进来")
    // 重新打开清单：行数从文件里数，接着按上限截
    let reopened = makeStore(dir, clock)
    reopened.runCap = 10
    for i in 25..<40 { reopened.appendRun(runRecord(a.id, date("2026-12-03 09:00").addingTimeInterval(Double(i) * 60), .nothing, "第 \(i) 次")) }
    reopened.waitForRecords()
    check(lineCount(reopened.runsURL(a.id)) <= 10 + TaskStore.recordSlack(10), "重开后照样有上限（\(lineCount(reopened.runsURL(a.id))) 行）")
    eq(reopened.runs(for: a.id, limit: 100).map(\.summary).first, "第 39 次", "最新的在")
    eq(reopened.runs(for: a.id, limit: 100).count, 10, "还是最多 10 条")

    // 删任务：排着还没写的先写完再挪目录，之后来的也不把目录建回来
    let bDir = dir.appendingPathComponent(b.id.uuidString, isDirectory: true)
    reopened.appendRun(runRecord(b.id, clock.t, .result, "有 1 条新回复"))
    reopened.appendCheck(TaskProbeCheck(taskID: b.id, at: clock.t, result: .miss, note: "没有新的"))
    reopened.remove(b.id, by: .user)
    check(!FileManager.default.fileExists(atPath: bDir.path), "删掉：任务目录连同运行记录、检查记录都没了")
    reopened.appendRun(runRecord(b.id, clock.t, .result))
    reopened.appendCheck(TaskProbeCheck(taskID: b.id, at: clock.t, result: .miss))
    reopened.waitForRecords()
    check(!FileManager.default.fileExists(atPath: bDir.path), "删掉以后再来的记录：不写，不把目录建回来")
    eq(reopened.runs(for: b.id).count + reopened.checks(for: b.id).count, 0, "读出来是空的")
    check(!FileManager.default.fileExists(atPath: bDir.path), "读一条删掉的任务也不建目录")
}

section("跨任务汇总：近 7 天每天几次、没跑成几次、做成率（「没有新情况」也算做成）") {
    let clock = FakeClock(date("2026-12-03 10:24"))
    let store = makeStore(tmp("records-stats"), clock)
    let a = store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    let b = store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    for r in [runRecord(a.id, date("2026-12-03 09:00"), .result, conversation: UUID()), runRecord(a.id, date("2026-12-03 00:00"), .nothing),
              runRecord(a.id, date("2026-12-02 23:59"), .failed),
              runRecord(b.id, date("2026-11-27 18:00"), .nothing),      // 6 天前：最左一根
              runRecord(b.id, date("2026-11-26 18:00"), .failed),       // 7 天前：不算
              runRecord(b.id, date("2026-12-04 09:00"), .nothing)] {    // 将来的（时钟拨回去过）：不算
        store.appendRun(r)
    }
    let st = store.runStats()
    eq(st.daily, [1, 0, 0, 0, 0, 1, 2], "每天几次，最后一根是今天（零点整算今天）")
    eq(st.total, 4, "共 4 次")
    eq([st.results, st.nothing, st.failed], [1, 2, 1], "有结果 1、没有新情况 2、没跑成 1")
    eq(st.okRate, 75, "做成率：没有新情况也算做成")
    eq(store.recentRuns().count, 4, "近 7 天的：7 天前的、将来的都不在")
    eq(store.recentRuns().first?.started, date("2026-12-03 09:00"), "新的在前")
    eq(store.runStats(days: 14).daily.count, 14, "天数可以改")
    eq(TaskStore(dir: nil, clock: clock.task, git: false).runStats().okRate, nil, "没跑过：没有做成率")
}

section("探针检查记录：写入、读取（新的在前）、上限、说明截短") {
    let clock = FakeClock(date("2026-12-03 10:00"))
    let store = makeStore(tmp("checks"), clock)
    store.checkCap = 5
    let c = store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在问我")), by: .agent)!
    for i in 0..<12 { store.appendCheck(TaskProbeCheck(taskID: c.id, at: clock.t.addingTimeInterval(Double(i) * 300), result: .miss, note: "没有新的（第 \(i) 次）")) }
    store.appendCheck(TaskProbeCheck(taskID: c.id, at: date("2026-12-03 11:00"), result: .hit, note: "3 条新回复", items: 3, filter: .passed, kept: 1))
    store.appendCheck(TaskProbeCheck(taskID: c.id, at: date("2026-12-03 11:05"), result: .error, note: String(repeating: "长", count: 500)))
    let cs = store.checks(for: c.id, limit: 100)
    eq(cs.count, 5, "最多留 5 次")
    eq(cs.first?.result, .error, "新的在前")
    eq(cs.first?.note?.count, 301, "说明截到 300 字")
    eq(cs[1], TaskProbeCheck(taskID: c.id, at: date("2026-12-03 11:00"), result: .hit, note: "3 条新回复", items: 3, filter: .passed, kept: 1), "命中几条、筛选的结果原样读回来")
    eq(cs.last?.note, "没有新的（第 9 次）", "旧的截掉了")
    store.waitForRecords()
    check(lineCount(store.checksURL(c.id)) <= 5 + TaskStore.recordSlack(5), "文件有上限（\(lineCount(store.checksURL(c.id))) 行）")
    check(store.checksURL(c.id)!.path.contains("/\(c.id.uuidString)/state/.tapkite/"), "在任务自己的 state/.tapkite/ 里（探针清游标不会带走它）")
    eq(store.checks(for: c.id, limit: 2).count, 2, "limit")
    eq(store.runs(for: c.id).count, 0, "检查记录不混进运行记录")
}

// MARK: - 收尾：有没有东西给用户看

section("「有没有东西给用户看」的标记：有 / 没有 / 没写 / 写坏") {
    func v(_ s: String) -> TaskRunVerdict { UnattendedRun.parseVerdict(s).verdict }
    eq(v("有 2 个新 issue，都打好了标签\n\n- #13 安装失败\n\nTAPKITE-RESULT: show"), .show, "有")
    eq(v("没有新 issue，最新的还是 #45\n\nTAPKITE-RESULT: quiet"), .quiet, "没有")
    eq(v("没有新 issue，最新的还是 #45"), .missing, "没写")
    eq(v("没有新 issue\n\nTAPKITE-RESULT: 没有"), .malformed("没有"), "写坏：值不认识")
    eq(v("没有新 issue\n\nTAPKITE-RESULT:"), .malformed(""), "写坏：没写值")
    eq(v("没有新 issue\n\nTAPKITE-RESULT: quiet show"), .malformed("quiet show"), "写坏：两个都写了")
    eq(v("没有新 issue。TAPKITE-RESULT: quiet"), .missing, "没单独一行：不算（按有）")
    eq(v("没有新 issue\nTAPKITE-RESULTS: quiet"), .missing, "名字不对：不算标记")
    for s in ["**TAPKITE-RESULT: quiet**", "`TAPKITE-RESULT: quiet`", "TAPKITE-RESULT：quiet。", "> tapkite_result = QUIET", "- TAPKITE-RESULT: quiet", "  TAPKITE-RESULT:quiet  ", "TapKite RESULT quiet"] {
        eq(v("没有新 issue\n\n" + s), .quiet, "模型爱加的修饰也认：\(s)")
    }
    eq(v("没有新 issue\nTAPKITE-RESULT: quiet\n又查到一条\nTAPKITE-RESULT: show"), .show, "写了两次：最后一个算数")
    eq(v("没有新 issue\n```tapkite\nTAPKITE-RESULT: quiet\n```"), .missing, "```tapkite 块里的不看")
    let fenced = UnattendedRun.parseVerdict("没有新 issue\n\n```\nTAPKITE-RESULT: quiet\n```\n")
    eq(fenced.verdict, .quiet, "包在一个只有它的代码块里也认")
    eq(fenced.text, "没有新 issue", "连同那对空围栏一起去掉")
    let p = UnattendedRun.parseVerdict("有 2 个新 issue\n\n看这段：\n```sh\ngh issue list\n```\n\nTAPKITE-RESULT: show\n")
    eq(p.text, "有 2 个新 issue\n\n看这段：\n```sh\ngh issue list\n```", "标记那一行去掉（不给用户看），别的代码块原样")
    let card = "有一条要你定\n\n```tapkite\n{\"id\": \"reply\", \"type\": \"confirm\", \"title\": \"回复\", \"actions\": [{\"title\": \"发\", \"do\": \"agent\", \"say\": \"发\"}]}\n```\nTAPKITE-RESULT: show"
    eq(UnattendedRun.parseVerdict(card).text, String(card.dropLast("\nTAPKITE-RESULT: show".count)), "卡片原样留着")
    check(TaskRunVerdict.missing.wantsUser && TaskRunVerdict.malformed("x").wantsUser && TaskRunVerdict.show.wantsUser && !TaskRunVerdict.quiet.wantsUser,
          "没写、写坏都按有")
}

let daily = TapKiteTask(def: TaskDefinition(utterance: "每天早上九点看看仓库有没有新 issue", trigger: .daily(hour: 9, minute: 0), created: date("2026-12-01 10:00")),
                    state: TaskState())
let onTimeFiring = TaskFiring(taskID: daily.id, reason: .schedule(due: date("2026-12-03 09:00")), queuedAt: date("2026-12-03 09:00"))

func decide(_ text: String, why: String = "end_turn", task: TapKiteTask = daily, firing: TaskFiring = onTimeFiring, stopped: Bool = false,
            changed: [String] = []) -> TaskRunDecision {
    UnattendedRun.decide(task: task, firing: firing, end: TaskRunEnd(why: why, text: text, userStopped: stopped), timeout: 1200, calendar: sh,
                         changed: changed, now: date("2026-12-03 09:30"))
}

section("跑完怎么收尾：没有新情况只记一行；有结果、没写标记、写坏了、带了卡片的都放回") {
    let quiet = decide("没有新 issue，最新的还是 #45\n\n查了最近 24 小时\n\nTAPKITE-RESULT: quiet")
    eq(quiet.outcome, .nothing, "quiet：没有新情况")
    eq(quiet.present, false, "不放回右上角")
    eq(quiet.summary, "没有新 issue，最新的还是 #45", "摘要是第一行那句结论")
    let show = decide("有 2 个新 issue，都打好了标签\n\n- #13\n\nTAPKITE-RESULT: show")
    eq([show.outcome == .result, show.present], [true, true], "show：有结果、放回")
    eq(show.raw, "有 2 个新 issue，都打好了标签\n\n- #13", "存进对话记录的不带标记")
    eq(decide("没有新 issue").outcome, .result, "没写标记：按有")
    eq(decide("没有新 issue").present, true, "没写标记：放回")
    eq(decide("没有新 issue\nTAPKITE-RESULT: nope").outcome, .result, "写坏了：按有")
    let card = decide("没有新 issue，不过有一条要你定\n\n```tapkite\n{\"id\": \"x\", \"type\": \"confirm\", \"title\": \"要不要关掉 #12\", \"actions\": [{\"title\": \"关\", \"do\": \"agent\", \"say\": \"关\"}]}\n```\nTAPKITE-RESULT: quiet")
    eq(card.outcome, .result, "说 quiet 但带了卡片（要用户点的）：按有")
    let repair = TaskFiring(taskID: daily.id, reason: .repairProbe(error: "退出码 1"), queuedAt: date("2026-12-03 09:00"))
    eq(decide("修好了：网址换了\n\nTAPKITE-RESULT: quiet", firing: repair).present, true, "修探针那一轮：每次都放回")
    eq(decide("TAPKITE-RESULT: quiet").summary, "（没有写结论）", "只有标记：没有新情况，摘要写没写结论")
    eq(decide("TAPKITE-RESULT: quiet").outcome, .nothing, "只有标记也照它说的")
}

section("没跑成怎么收尾：手动的、修探针的当场放回；自动触发的（到点、条件命中、一次性、重试）这一次不打扰；用户停的不放回") {
    let once = TapKiteTask(def: TaskDefinition(utterance: "中午十二点提醒我给打印机换墨盒", trigger: .once(date("2026-12-03 12:00")), created: date("2026-12-01 10:00")), state: TaskState())
    let o = decide("查到一半", why: "timeout", task: once, firing: TaskFiring(taskID: once.id, reason: .schedule(due: date("2026-12-03 12:00")), queuedAt: date("2026-12-03 12:00")))
    eq([o.outcome == .failed, o.present], [true, false], "一次性到点的没跑成：这一次不打扰（交给重试）")
    eq(o.raw, "查到一半\n\n这次没有正常结束（超过 20 分钟没做完，停掉了）。", "写明为什么没跑完")
    eq(o.error, "超过 20 分钟没做完，停掉了", "报错记进运行记录")
    eq(o.summary, "没跑完：超过 20 分钟没做完，停掉了", "摘要")
    eq(o.partial, "查到一半", "停下前写到的也记下（修任务那一轮看得出卡在哪）")
    let manual = TaskFiring(taskID: daily.id, reason: .manual, queuedAt: date("2026-12-03 09:00"))
    eq(decide("", why: "error：适配器退出了", firing: manual).present, true, "手动跑的没跑成：当场放回")
    eq(decide("", why: "error：适配器退出了", firing: manual).raw, "这次没有正常结束（适配器退出了）。", "写明为什么")
    eq(decide("", why: "cancelled", firing: manual, stopped: true).present, false, "用户自己点了停下：不放回")
    eq(decide("", why: "timeout").present, false, "每天的没跑成：不打扰")
    let cond = TapKiteTask(def: TaskDefinition(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), created: date("2026-12-01 10:00")), state: TaskState())
    let hit = TaskFiring(taskID: cond.id, reason: .condition(TaskConditionHit(items: ["#1"])), queuedAt: date("2026-12-03 09:00"))
    eq(decide("", why: "timeout", task: cond, firing: hit).present, false, "条件命中的没跑成：不打扰")
    let retry = TaskFiring(taskID: daily.id, reason: .retry(hit: nil), queuedAt: date("2026-12-03 09:10"))
    eq(decide("", why: "timeout", firing: retry).present, false, "重试也没成：这一次不打扰（接着修任务）")
    eq(decide("", why: "timeout", firing: retry).partial, nil, "什么都没写：没有停下前写到的")
    let repair = TaskFiring(taskID: daily.id, reason: .repairProbe(error: "退出码 1"), queuedAt: date("2026-12-03 09:00"))
    eq(decide("", why: "timeout", firing: repair).present, true, "修探针那一轮没跑成：放回（那条路不变）")
    eq(decide("", why: "end_turn").outcome, .failed, "回答是空的：算没跑成")
    eq(TaskFiring(taskID: daily.id, reason: .retry(hit: nil), queuedAt: Date()).reasonWord(at: Date()), "重试", "运行记录里叫「重试」")
    eq(TaskFiring(taskID: daily.id, reason: .repairTask, queuedAt: Date()).reasonWord(at: Date()), "修任务", "运行记录里叫「修任务」")
}

section("失败那条链怎么走（纯函数 TaskRecoveryPlan.after）") {
    let now = date("2026-12-03 09:01")
    func rec(_ outcome: TaskRunOutcome, _ stop: String = "timeout", reason: String = "定时", summary: String = "没跑完：超过 20 分钟没做完，停掉了",
             error: String? = "超过 20 分钟没做完，停掉了", conversation: UUID? = nil) -> TaskRunRecord {
        TaskRunRecord(taskID: daily.id, started: date("2026-12-03 09:00"), duration: 60, ok: outcome != .failed, summary: summary, reason: reason,
                      stopReason: stop, conversation: conversation, outcome: outcome, error: outcome == .failed ? error : nil, partial: outcome == .failed ? "查到一半" : nil)
    }
    let due = TaskFiring.Reason.schedule(due: date("2026-12-03 09:00"))
    var s = TaskState()
    do {
        let why = "无法核对后台权限，请切换服务"
        let blocked = rec(.failed, "unattendedBlocked", summary: why, error: why)
        var state = TaskState()
        state.recovery = TaskRecoveryPlan.after(state, due, record: rec(.failed), stoppedByUser: false, now: now).recovery
        for reason in [due, .manual, .retry(hit: nil), .repairTask, .repairProbe(error: "连接超时")] {
            let action = TaskRecoveryPlan.after(state, reason, record: blocked, stoppedByUser: false, now: now)
            eq(action.recovery, nil, "后台服务权限未确认时，不排重试或修复")
            eq(action.attention?.why, why, "提示核对服务")
            eq(action.attention?.needsService, true, "服务问题与任务执行失败分开")
        }
        state.recovery = nil
        state.attention = TaskRecoveryPlan.after(state, due, record: blocked, stoppedByUser: false, now: now).attention
        eq(TaskRecoveryPlan.after(state, due, record: rec(.failed), stoppedByUser: false, now: now).recovery?.step, .retry,
           "换服务后的实际执行失败仍有原先的重试")
        eq(TaskRecoveryPlan.after(state, .manual, record: rec(.nothing), stoppedByUser: false, now: now), .init(),
           "手动运行成功清除服务提示")
    }
    let n1 = TaskRecoveryPlan.after(s, due, record: rec(.failed), stoppedByUser: false, now: now)
    eq(n1.recovery?.step, .retry, "自动的第一次没成：等重试")
    eq(n1.recovery?.retryAt, now.addingTimeInterval(600), "10 分钟后")
    eq(n1.recovery?.failures, [TaskFailure(at: date("2026-12-03 09:00"), reason: "定时", kind: .timeout, error: "超过 20 分钟没做完，停掉了", partial: "查到一半")],
       "记下这一次：什么时候、为什么跑、超时、报错、写到哪")
    eq(n1.attention, nil, "不标")
    eq(TaskRecoveryPlan.after(s, due, record: rec(.failed), stoppedByUser: false, now: now, retryDelay: 60).recovery?.retryAt, now.addingTimeInterval(60), "隔多久可以改")
    s.recovery = n1.recovery
    let n2 = TaskRecoveryPlan.after(s, .retry(hit: nil), record: rec(.failed, "error：会话没建起来", reason: "重试", error: "会话没建起来"), stoppedByUser: false, now: now)
    eq(n2.recovery?.step, .repair, "重试也没成：等修")
    eq(n2.recovery?.failures.map(\.kind), [.timeout, .error], "两次各怎么没成的")
    eq(n2.recovery?.retryAt, nil, "不再有重试的时刻")
    s.recovery = n2.recovery
    eq(TaskRecoveryPlan.after(s, .repairTask, record: rec(.nothing, "end_turn"), stoppedByUser: false, now: now), .init(), "修好了：都清掉")
    let conv = UUID()
    let n3 = TaskRecoveryPlan.after(s, .repairTask, record: rec(.failed, "end_turn", reason: "修任务", summary: "没修好：Claude Code 要重新登录", conversation: conv),
                                    stoppedByUser: false, now: now)
    eq(n3.recovery, nil, "没修好：链到头")
    check(n3.attention?.why.contains("Agent 查过也没修好") == true && n3.attention?.why.contains("要重新登录") == true, "标成需要处理，写明为什么：\(n3.attention?.why ?? "nil")")
    eq(n3.attention?.conversation, conv, "记着汇报的那份对话")
    eq(n3.attention?.since, now, "什么时候汇报的")
    let n3b = TaskRecoveryPlan.after(s, .repairTask, record: rec(.failed, "error：会话没建起来", reason: "修任务", error: "会话没建起来"), stoppedByUser: false, now: now)
    check(n3b.attention?.why.contains("修的那一轮也没跑起来（会话没建起来）") == true, "修的那一轮没跑起来：\(n3b.attention?.why ?? "nil")")
    eq(TaskRecoveryPlan.after(s, .repairTask, record: rec(.failed, "cancelled"), stoppedByUser: true, now: now), .init(), "用户停了修的那一轮：到此为止，不标")

    // 需要处理的：没成只记，不重试；跑成一次清掉
    s.recovery = nil; s.attention = n3.attention
    eq(TaskRecoveryPlan.after(s, due, record: rec(.failed), stoppedByUser: false, now: now), .init(recovery: nil, attention: n3.attention), "需要处理的再没成：只记，不重试")
    eq(TaskRecoveryPlan.after(s, .condition(TaskConditionHit()), record: rec(.failed), stoppedByUser: false, now: now).recovery, nil, "条件命中的也一样")
    eq(TaskRecoveryPlan.after(s, due, record: rec(.nothing, "end_turn"), stoppedByUser: false, now: now), .init(), "跑成一次（没有新情况也算）：标记去掉")
    // 手动：没成不动，成了清掉
    eq(TaskRecoveryPlan.after(s, .manual, record: rec(.failed), stoppedByUser: false, now: now), .init(recovery: nil, attention: n3.attention), "手动没成：不进链、标记不动")
    eq(TaskRecoveryPlan.after(s, .manual, record: rec(.result, "end_turn"), stoppedByUser: false, now: now), .init(), "手动跑成了：标记去掉")
    // 用户停的
    s.attention = nil; s.recovery = n1.recovery
    eq(TaskRecoveryPlan.after(TaskState(), due, record: rec(.failed, "cancelled"), stoppedByUser: true, now: now), .init(), "用户停了到点的那次：不算没跑成")
    eq(TaskRecoveryPlan.after(s, .manual, record: rec(.failed, "cancelled"), stoppedByUser: true, now: now).recovery, n1.recovery, "停了手动的：排着的重试不动")
    eq(TaskRecoveryPlan.after(s, .retry(hit: nil), record: rec(.failed, "cancelled"), stoppedByUser: true, now: now), .init(), "停了重试：不算，也不再接着补")
    // 修探针：不碰
    eq(TaskRecoveryPlan.after(s, .repairProbe(error: "x"), record: rec(.failed), stoppedByUser: false, now: now).recovery, n1.recovery, "修探针那条路不碰这条链")
    // 等重试的时候另一次自动的也没成：算第二次
    eq(TaskRecoveryPlan.after(s, due, record: rec(.failed), stoppedByUser: false, now: now).recovery?.step, .repair, "等重试时又一次自动的没成：第二次了，交给 Agent 修")
    // 条件命中的条目：带上，等重试时又命中的并进来
    let h1 = TaskConditionHit(items: ["#1"], note: "1 条新的")
    let c1 = TaskRecoveryPlan.after(TaskState(), .condition(h1), record: rec(.failed, reason: "条件命中"), stoppedByUser: false, now: now)
    eq(c1.recovery?.hit, h1, "命中的条目记下（游标已经往前走了）")
    var cs = TaskState(); cs.recovery = c1.recovery
    let c2 = TaskRecoveryPlan.after(cs, .retry(hit: TaskConditionHit(items: ["#1", "#2"])), record: rec(.failed, reason: "重试"), stoppedByUser: false, now: now)
    eq(c2.recovery?.hit?.items, ["#1", "#2"], "重试带的条目并进来，修的那一轮都拿到")
    // 状态读写
    var st = TaskState(); st.recovery = c2.recovery; st.attention = n3.attention
    let data = try! JSONEncoder().encode(st)
    eq(try? JSONDecoder().decode(TaskState.self, from: data), st, "recovery、attention 存得进 state.json、读得回来")
    let old = Data("{\"runFailures\": 2, \"probeErrors\": 1}".utf8)
    eq((try? JSONDecoder().decode(TaskState.self, from: old))?.probeErrors, 1, "以前的 runFailures 不碍事")
    eq(TaskFailure.Kind.of("error：x"), .error, "报错")
    eq(TaskFailure.Kind.of("end_turn"), .empty, "回答是空的")
    eq(TaskFailure.Kind.of("interrupted"), .interrupted, "TapKite 中途退出")
}

section("修任务那一轮的标记、提示语、任务目录前后比") {
    func r(_ s: String) -> TaskRepairVerdict { UnattendedRun.parseRepair(s).verdict }
    eq(r("修好了\n\nTAPKITE-REPAIR: fixed"), .fixed, "fixed")
    eq(r("没修好\n\nTAPKITE-REPAIR: failed"), .failed, "failed")
    eq(r("没修好"), .missing, "没写")
    eq(r("x\n**TAPKITE-REPAIR：FIXED。**"), .fixed, "修饰照样认")
    eq(r("x\nTAPKITE-REPAIR: 好了"), .malformed("好了"), "写坏了")
    check(!TaskRepairVerdict.missing.isFixed && !TaskRepairVerdict.malformed("x").isFixed, "没写、写坏都当没修好")
    let both = UnattendedRun.parseVerdict("修好了\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet")
    eq(both.verdict, .quiet, "两行标记各认各的")
    eq(UnattendedRun.parseRepair(both.text).text, "修好了", "两行都从回答里去掉")
    eq(UnattendedRun.parseVerdict("x\nTAPKITE-REPAIR: fixed").verdict, .missing, "TAPKITE-REPAIR 不当成 TAPKITE-RESULT")

    // 提示语
    var def = TaskDefinition(utterance: "每天早上九点看看仓库有没有新 issue", context: TaskContext(app: "终端", note: "仓库是 github.com/example/tapkite"),
                             trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), created: date("2026-12-01 10:00"))
    var st = TaskState()
    st.recovery = TaskRecovery(step: .repair, retryAt: nil, failures: [
        TaskFailure(at: date("2026-12-03 09:00"), reason: "条件命中", kind: .timeout, error: "超过 20 分钟没做完，停掉了", partial: "查到第 3 页"),
        TaskFailure(at: date("2026-12-03 09:10"), reason: "重试", kind: .error, error: "会话没建起来（找不到 node）"),
    ], hit: TaskConditionHit(items: ["#12 安装失败", "#13 文档错字"], note: "2 条新的"))
    let dir = URL(fileURLWithPath: "/Users/someone/tapkite/tasks/\(def.id.uuidString)", isDirectory: true)
    let p = UnattendedRun.prompt(task: TapKiteTask(def: def, state: st), firing: TaskFiring(taskID: def.id, reason: .repairTask, queuedAt: date("2026-12-03 09:11")),
                                 workDir: dir.appendingPathComponent("work"), now: date("2026-12-03 09:11"), calendar: sh,
                                 previous: TaskRunRecord(taskID: def.id, started: date("2026-12-02 09:00"), duration: 30, ok: true, summary: "没有新 issue", reason: "条件命中", outcome: .nothing))
    check(p.hasPrefix("【修任务】这是 TapKite 自动发起的一轮：用户设的一条自动任务连着两次没跑成。用户现在可能不在电脑前"), "开头和修探针同一个骨架")
    check(p.contains("这条任务（用户当时说的）：「每天早上九点看看仓库有没有新 issue」") && p.contains("建任务时记下的说明（原话里指的是什么）：仓库是 github.com/example/tapkite"), "这条任务是什么、上下文")
    check(p.contains("- 第一次，12月3日 09:00 条件命中：超时：超过 20 分钟没做完，停掉了\n  停下前写到：查到第 3 页"), "第一次：超时、写到哪")
    check(p.contains("- 第二次，12月3日 09:10 重试：报错：会话没建起来（找不到 node）"), "第二次：报错")
    check(p.contains("- #12 安装失败\n- #13 文档错字") && p.contains("上面列的条目都要处理到"), "条件命中的条目带上")
    check(p.contains("只能改任务目录 \(dir.path) 里的文件；不要动任务清单 /Users/someone/tapkite/tasks/tasks.json"), "能改哪里（和修探针同一句）")
    check(p.contains("任务的定义——说法、触发方式、权限——你改不了：没人看着的会话里改任务的工具是拒绝的"), "改不了任务定义，为什么")
    check(p.contains("先查清为什么没跑成") && p.contains("自己把这条任务原本要做的事做一遍，当作验证"), "先查原因、修、再做一遍")
    check(p.contains("TAPKITE_TASK_STATE=\(dir.path)/state") && p.contains("复制一份到临时目录"), "条件任务：探针的约定、试跑别动游标")
    check(p.contains("【权限：只读】") && p.contains(dir.appendingPathComponent("work").path), "做任务本身照它的权限档")
    check(p.contains("TAPKITE-REPAIR: fixed 或 TAPKITE-REPAIR: failed") && p.contains("TAPKITE-RESULT: show 或 TAPKITE-RESULT: quiet") && p.contains("拿不准写 failed"), "两行标记")
    check(p.contains("要用户做什么（比如重新登录、改任务的说法、确认某个路径）"), "修不好写清楚要用户做什么")
    check(p.contains("上一次跑成是 12月2日 09:00，结论：「没有新 issue」"), "上一次跑成的结论（好比有没有变化）")
    def.trigger = .daily(hour: 9, minute: 0); def.permission = .granted("可以直接给 issue 打标签")
    let p2 = UnattendedRun.prompt(task: TapKiteTask(def: def, state: st), firing: TaskFiring(taskID: def.id, reason: .repairTask, queuedAt: date("2026-12-03 09:11")),
                                  workDir: dir.appendingPathComponent("work"), now: date("2026-12-03 09:11"), calendar: sh)
    check(p2.contains("【权限：用户放行】") && !p2.contains("TAPKITE_TASK_STATE") && p2.contains("state/.tapkite/ 是 TapKite 记的运行记录，不要改"), "定时任务：没有探针那几句；放行档照放行")
    // 重试的提示语
    var rs = TaskState()
    rs.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 09:10"), failures: [st.recovery!.failures[0]], hit: TaskConditionHit(items: ["#12 安装失败"]))
    let pr = UnattendedRun.prompt(task: TapKiteTask(def: def, state: rs), firing: TaskFiring(taskID: def.id, reason: .retry(hit: TaskConditionHit(items: ["#12 安装失败"])), queuedAt: date("2026-12-03 09:10")),
                                  workDir: dir.appendingPathComponent("work"), now: date("2026-12-03 09:10"), calendar: sh)
    check(pr.hasPrefix("【定时任务】") && pr.contains("这一次是重试：12月3日 09:00 那一次（条件命中）没跑成（超时：超过 20 分钟没做完，停掉了），TapKite 隔了一会儿再跑一次"), "重试：说清上次怎么没成")
    check(pr.contains("要处理的还是这些：\n新出现的：\n- #12 安装失败"), "重试带着命中的条目")
    check(pr.contains("TAPKITE-RESULT: show"), "重试照样写 show / quiet")
    check(UnattendedRun.scene(task: TapKiteTask(def: def, state: st), firing: TaskFiring(taskID: def.id, reason: .repairTask, queuedAt: Date()), started: date("2026-12-03 09:11"), calendar: sh)
            .contains("之前没跑成：12月3日 09:00 条件命中（超时："), "对话记录的场景带上之前怎么没成的")
    eq(UnattendedRun.previous(for: TaskFiring(taskID: def.id, reason: .retry(hit: nil), queuedAt: Date()),
                              runs: [runRecord(def.id, date("2026-12-03 09:00"), .failed), runRecord(def.id, date("2026-12-02 09:00"), .nothing, "昨天的")])?.summary,
       "昨天的", "重试拿最近跑成的那次来比")

    // 任务目录前后比：state/、work/ 不算
    let tdir = tmp("snapshot")
    try? "#!/bin/sh\necho 1\n".write(to: tdir.appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
    try? FileManager.default.createDirectory(at: tdir.appendingPathComponent("state/.tapkite"), withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: tdir.appendingPathComponent("work"), withIntermediateDirectories: true)
    let before = TaskDirSnapshot.take(tdir)
    eq(Array(before.files.keys), ["probe.sh"], "只拍进 git 的文件")
    try? "x".write(to: tdir.appendingPathComponent("state/cursor"), atomically: true, encoding: .utf8)
    try? "报告".write(to: tdir.appendingPathComponent("work/out.md"), atomically: true, encoding: .utf8)
    eq(before.changed(to: TaskDirSnapshot.take(tdir)), [], "游标、工作文件变了不算")
    try? "#!/bin/sh\necho 2\n".write(to: tdir.appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
    try? FileManager.default.createDirectory(at: tdir.appendingPathComponent("lib"), withIntermediateDirectories: true)
    try? "jq -r .x".write(to: tdir.appendingPathComponent("lib/parse.sh"), atomically: true, encoding: .utf8)
    eq(before.changed(to: TaskDirSnapshot.take(tdir)), ["lib/parse.sh", "probe.sh"], "改了的、新加的（子目录里的也算）")
}

section("修任务那一轮怎么收尾（decide）：修好按 show / quiet；改了文件一定放回；没修好接汇报卡；没跑起来 TapKite 自己写") {
    var st = TaskState()
    st.recovery = TaskRecovery(step: .repair, retryAt: nil, failures: [
        TaskFailure(at: date("2026-12-03 09:00"), reason: "定时", kind: .timeout, error: "超过 20 分钟没做完，停掉了"),
        TaskFailure(at: date("2026-12-03 09:10"), reason: "重试", kind: .error, error: "会话没建起来（找不到 node）"),
    ])
    let t = TapKiteTask(def: daily.def, state: st)
    let fire = TaskFiring(taskID: t.id, reason: .repairTask, queuedAt: date("2026-12-03 09:11"))
    let quiet = decide("网络恢复了，查完了：没有新 issue\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet", task: t, firing: fire)
    eq([quiet.outcome == .nothing, quiet.present], [true, false], "修好、没改东西、quiet：不打扰")
    eq(quiet.summary, "网络恢复了，查完了：没有新 issue", "摘要是它第一行")
    let show = decide("有 2 个新 issue\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: show", task: t, firing: fire)
    eq([show.outcome == .result, show.present], [true, true], "修好、show：放回")
    check(show.raw.hasPrefix("有 2 个新 issue\n\n之前两次没跑成：12月3日 09:00 定时（超时：超过 20 分钟没做完，停掉了）；12月3日 09:10 重试（报错：会话没建起来（找不到 node））。"),
          "后面接一段之前两次怎么没成的：\(show.raw)")
    check(!show.raw.contains("TAPKITE-REPAIR") && !show.raw.contains("TAPKITE-RESULT") && !show.raw.contains("改了任务目录"), "标记去掉；没改东西不提改了什么")
    let changed = decide("修好了：网址换了\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet", task: t, firing: fire, changed: ["probe.sh"])
    eq([changed.outcome == .result, changed.present], [true, true], "改了任务目录：说 quiet 也放回")
    check(changed.raw.contains("改了任务目录里的 probe.sh，已经记进任务清单的版本记录（署名 Agent）"), "写明改了什么")
    let failed = decide("没修好：Claude Code 没登录，要你重新登录一下\n\n试过：重启适配器\n\nTAPKITE-REPAIR: failed", task: t, firing: fire)
    eq([failed.outcome == .failed, failed.present], [true, true], "没修好：算没跑成，放回")
    eq(failed.summary, "没修好：Claude Code 没登录，要你重新登录一下", "摘要是它的结论")
    let (prose, ops) = AICardProtocol.split(failed.raw)
    check(prose.hasPrefix("没修好：Claude Code 没登录") && prose.contains("试过：重启适配器") && prose.contains("不重试、不再来找你"), "它的回答 + 之后会怎样")
    var card: AICard?
    for op in ops { if case .put(let c) = op { card = c } }
    eq(card?.type, .confirm, "汇报卡")
    eq(card?.title, "这条任务没跑成", "标题")
    eq(card?.note, "两次都没跑成，Agent 也没修好", "副标题")
    eq(card?.kv.map(\.key), ["任务", "第一次", "第二次", "之后"], "kv 按顺序")
    check(card?.kv.first { $0.key == "第一次" }?.value.contains("12月3日 09:00 定时 · 超时") == true, "第一次怎么没成：\(card?.kv.map(\.value) ?? [])")
    eq(card?.actions.map(\.title), ["再跑一次", "停用这条任务", "先不管"], "三个按钮")
    eq(card?.actions.map(\.kind), [.open, .open, .local], "前两个 TapKite 直接做（open 到 tapkite:// 地址），先不管是本地记一笔")
    eq(card?.actions.first.flatMap { AICardProtocol.taskRunID(fromLink: $0.url) }, t.id, "「再跑一次」的地址认得出是哪条任务")
    eq(card.flatMap { AICardProtocol.taskDisableID(fromLink: $0.actions[1].url) }, t.id, "「停用这条任务」的地址认得出")
    eq(AICardProtocol.taskRunID(fromLink: AICardProtocol.taskDisableLink(t.id)), nil, "两种地址不串")
    eq(decide("查完了\n\nTAPKITE-RESULT: show", task: t, firing: fire).outcome, .failed, "没写 TAPKITE-REPAIR：当没修好（宁可多给一张汇报卡）")
    let once = TapKiteTask(def: TaskDefinition(utterance: "中午提醒我换墨盒", trigger: .once(date("2026-12-03 12:00")), created: date("2026-12-01 10:00")), state: st)
    let onceCard = AICardProtocol.split(decide("没修好\nTAPKITE-REPAIR: failed", task: once, firing: fire).raw).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }.first
    eq(onceCard?.actions.map(\.title), ["再跑一次", "先不管"], "一次性的跑过就停用了：不给「停用」")
    let down = decide("", why: "error：会话没建起来（找不到 node）", task: t, firing: fire)
    eq([down.outcome == .failed, down.present], [true, true], "修的那一轮没跑起来：TapKite 自己汇报")
    eq(down.summary, "修的那一轮没跑起来：会话没建起来（找不到 node）", "摘要")
    let downProse = AICardProtocol.split(down.raw).prose
    check(downProse.hasPrefix("「每天早上九点看看仓库有没有新 issue」连着两次没跑成，叫 Agent 来查也没跑起来。"), "TapKite 写的：\(downProse.prefix(60))")
    check(downProse.contains("- 第一次，12月3日 09:00 定时：超时：超过 20 分钟没做完，停掉了\n- 第二次，12月3日 09:10 重试：报错：会话没建起来（找不到 node）\n- 叫 Agent 修，12月3日 09:30：报错：会话没建起来（找不到 node）"),
          "三次各怎么没成：\(downProse)")
    check(downProse.contains("AI 后端这会儿用不了") && downProse.contains("「AI 助手」"), "报错的：多半是后端用不了，去哪确认")
    check(AICardProtocol.split(down.raw).ops.contains { if case .put(let c) = $0 { return c.note == "两次都没跑成，修的那一轮也没跑起来" } else { return false } }, "同一张卡，副标题换成没跑起来")
    check(AICardProtocol.split(decide("", why: "timeout", task: t, firing: fire).raw).prose.contains("修的那一轮也超时了"), "超时的说法不一样")
    eq(decide("查到一半", why: "cancelled", task: t, firing: fire, stopped: true).present, false, "用户停了修的那一轮：不放回")
}

/// 用真的 UnattendedRun.conclude 收尾、不开会话的 runner：跑起来先挂着，测试按排好的结局收场
final class ConcludingRunner: TaskRunner {
    let unattended: UnattendedRun
    var calls: [(task: TapKiteTask, firing: TaskFiring)] = []
    private var pending: (task: TapKiteTask, firing: TaskFiring, started: Date, before: TaskDirSnapshot?, join: UUID?, done: (TaskRunRecord) -> Void)?
    /// 最近一次开跑时带给 Agent 的前情（接着的那份对话现在的样子；新开一份的为 nil）
    var earlier: TaskThreadRecord?
    init(_ u: UnattendedRun) { unattended = u }

    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void) {
        calls.append((task, firing))
        // 和真的一样：去向是「发回建它的那份对话」的先发回去，发回去了就不开后台会话
        if unattended.deliverToOrigin(task, firing, started: unattended.store.now, completion: completion) { return }
        // 修任务那一轮：和真的一样，开始前拍一张任务目录
        let before = firing.reason == .repairTask ? TaskDirSnapshot.take(unattended.store.taskDir(task.id)) : nil
        // 和真的一样：开始时定这一轮有结果接进哪份对话
        let thread = unattended.threadTarget(task, firing, now: unattended.store.now)
        earlier = thread.earlier
        pending = (task, firing, unattended.store.now, before, thread.join, completion)
    }
    /// 用户点了停下：和真的一样，之后以 cancelled 收场
    func cancel() { finish(TaskRunEnd(why: "cancelled", text: "查到一半", sessionID: "s-stop", userStopped: true)) }
    func finish(_ end: TaskRunEnd) {
        guard let p = pending else { return }
        pending = nil
        unattended.conclude(task: p.task, firing: p.firing, agent: .claude, started: p.started, end: end, filesBefore: p.before, join: p.join,
                            completion: p.done)
    }
    var waiting: Bool { pending != nil }
    var last: TaskFiring.Reason? { calls.last?.firing.reason }
}

final class Outside {
    var saved: [TaskRunSave] = []
    var forgot: [String] = []
    var presented: [UUID] = []
    var historyOn = true
    /// 假的对话记录：存过的每一份现在有哪几句、记着哪个会话（删掉一份 = 置 nil）
    var threads: [UUID: TaskThreadRecord] = [:]
    /// 追加进原来那份对话的每一轮
    var appended: [(id: UUID, save: TaskRunSave)] = []
    /// 要接的那份对话在右上角的情况（.released 的 reopen 由 attach 换成记数的）
    enum Shelf { case closed, open, running }
    var shelf: Shelf = .closed
    var held: [UUID] = []
    var reopened: [UUID] = []
    func attach(_ u: UnattendedRun) {
        u.saveConversation = { [unowned self] s in
            guard self.historyOn else { return nil }
            self.saved.append(s)
            let id = UUID()
            self.threads[id] = TaskThreadRecord(turns: [TaskThreadTurn(user: true, text: s.question, date: s.task.state.lastRun ?? Date()),
                                                        TaskThreadTurn(user: false, text: s.raw, date: s.task.state.lastRun ?? Date())],
                                                backend: s.agent.rawValue, sessionID: s.sessionID)
            return id
        }
        u.forgetSession = { [unowned self] _, sid in self.forgot.append(sid) }
        u.present = { [unowned self] in self.presented.append($0) }
        u.threadRecord = { [unowned self] in self.threads[$0] }
        u.holdConversation = { [unowned self] id in
            self.held.append(id)
            switch self.shelf {
            case .closed: return .free
            case .running: return .busy
            case .open: return .released(reopen: { [unowned self] in self.reopened.append(id) })
            }
        }
        u.appendRound = { [unowned self] id, s in
            guard self.historyOn, var rec = self.threads[id] else { return false }
            rec.turns.append(TaskThreadTurn(user: true, text: s.question, date: s.task.state.lastRun ?? Date()))
            rec.turns.append(TaskThreadTurn(user: false, text: s.raw, date: s.task.state.lastRun ?? Date()))
            if let sid = s.sessionID { rec.backend = s.agent.rawValue; rec.sessionID = sid }
            self.threads[id] = rec
            self.appended.append((id, s))
            return true
        }
    }
}

func makeConcludeEnv(_ name: String, now: String, git: Bool = false) -> (clock: FakeClock, store: TaskStore, runner: ConcludingRunner, scheduler: TaskScheduler, out: Outside) {
    let clock = FakeClock(date(now))
    let store = makeStore(tmp(name), clock, git: git)
    let u = UnattendedRun(store: store)
    let out = Outside()
    out.attach(u)
    let runner = ConcludingRunner(u)
    let s = TaskScheduler(store: store, runner: runner)
    s.isBusy = { busy }
    s.idleSeconds = { 0 }
    s.autoRun = { autoRunOn }
    return (clock, store, runner, s, out)
}

section("权限不明时暂停任务，列表、通知和记录保留具体原因") {
    for agent: RewriteAgent in [.pi, .dsh] {
        let clock = FakeClock(date("2026-12-03 08:00"))
        let store = makeStore(tmp("paused-" + agent.rawValue), clock)
        let runner = UnattendedRun(store: store)
        runner.agent = { agent }
        var notices: [String] = []
        runner.notify = { notices.append($0) }
        let out = Outside()
        out.attach(runner)
        let scheduler = TaskScheduler(store: store, runner: runner)
        scheduler.isBusy = { false }
        scheduler.idleSeconds = { 0 }
        scheduler.autoRun = { true }
        let t = store.add(utterance: "保留我的查询", trigger: .daily(hour: 9, minute: 0), permission: .granted("允许一次回复"), by: .user)!
        clock.t = date("2026-12-03 09:00")
        scheduler.tick()
        let state = store.task(t.id)?.state, record = store.runs(for: t.id).first
        eq(record?.stopReason, "unattendedBlocked", "即使明确授权也不使用不可核实的后端")
        eq(record?.error, agent.unattendedBlockedReason, "保留阻断原因")
        eq(state?.lastSummary, agent.unattendedBlockedReason, "任务列表显示相同原因")
        check(state?.attention?.needsService == true && state?.recovery == nil, "无需叫同一个服务重试修复")
        check(notices.count == 1 && notices[0].contains(agent.displayName) && notices[0].contains("AI 助手"), "通知带服务和切换指引")
        check(out.saved.isEmpty && out.forgot.isEmpty && !runner.isRunning, "不建会话、不送材料、不留未发送的聊天")
    }

    let env = makeConcludeEnv("denied", now: "2026-12-03 08:00")
    let task = env.store.add(utterance: "看看是否有变化", trigger: .daily(hour: 9, minute: 0), by: .user)!
    var notices: [String] = []
    env.runner.unattended.notify = { notices.append($0) }
    env.clock.t = date("2026-12-03 09:00")
    env.scheduler.tick()
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有变化\nTAPKITE-RESULT: quiet", denied: "无法确认命令只做查询"))
    check(env.store.runs(for: task.id).first?.summary.contains("已拦截：无法确认命令只做查询") == true, "quiet 不掩盖授权拒绝")
    check(notices.count == 1 && notices[0].contains("已拦截"), "拒绝原因单独通知")
}

section("收尾接上调度器：没有新情况不留对话记录、不放回、后端会话删掉，只记一行；有结果的存、放回") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("conclude", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: "每天早上九点看看仓库有没有新 issue", trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00")
    env.scheduler.tick()
    check(env.runner.waiting, "到点跑起来了")
    env.clock.t = date("2026-12-03 09:01")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue，最新的还是 #45\n\nTAPKITE-RESULT: quiet", tools: ["gh issue list"], sessionID: "s1"))
    eq(env.out.saved.count, 0, "没有新情况：不存对话记录")
    eq(env.out.presented.count, 0, "不放回右上角")
    eq(env.out.forgot, ["s1"], "后端那边的会话删掉（建的时候 keep 了，不删就成了没人认领的一条）")
    let r1 = env.store.runs(for: t.id)
    eq(r1.count, 1, "只记一行运行记录")
    eq(r1.first?.outcome, .nothing, "记成没有新情况")
    eq(r1.first?.summary, "没有新 issue，最新的还是 #45", "带模型给的那句摘要")
    eq(r1.first?.conversation, nil, "没有对话记录")
    eq(r1.first?.duration, 60, "花了多久")
    eq(env.store.task(t.id)?.state.lastConversation, nil, "运行状态里也没有")
    eq(env.store.task(t.id)?.state.lastSummary, "没有新 issue，最新的还是 #45", "上次的结论")

    env.clock.t = date("2026-12-04 09:00")
    env.scheduler.tick()
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "有 2 个新 issue，都打好了标签\n\n- #46 安装失败\n- #47 文档错字\n\nTAPKITE-RESULT: show", tools: ["gh issue list"], sessionID: "s2"))
    eq(env.out.saved.count, 1, "有结果：存了对话记录")
    eq(env.out.saved.first?.raw, "有 2 个新 issue，都打好了标签\n\n- #46 安装失败\n- #47 文档错字", "存的不带标记")
    eq(env.out.saved.first?.sessionID, "s2", "记下会话：接着问能接回")
    eq(env.out.saved.first?.question, "每天早上九点看看仓库有没有新 issue", "问题是那句原话")
    check(env.out.saved.first?.scene.contains("任务 id：\(t.id.uuidString)") == true, "场景写明是哪条任务")
    eq(env.out.saved.first?.tools ?? [], ["gh issue list"], "用过的工具")
    eq(env.out.presented.count, 1, "放回右上角")
    eq(env.out.forgot, ["s1"], "留着的会话不删")
    let r2 = env.store.runs(for: t.id).first
    eq(r2?.outcome, .result, "记成有结果")
    eq(r2?.conversation, env.out.presented.first, "运行记录指向那份对话记录")
    eq(env.store.task(t.id)?.state.lastConversation, env.out.presented.first, "运行状态里也记着")
    eq(env.store.runs(for: t.id).count, 2, "两行")

    // 没开对话记录：有结果也存不下、放不回，会话照样删掉
    env.out.historyOn = false
    env.scheduler.runNow(t.id)
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "有 1 个新 issue\n\nTAPKITE-RESULT: show", sessionID: "s3"))
    eq(env.out.presented.count, 1, "没开对话记录：放不回")
    eq(env.out.forgot, ["s1", "s3"], "会话也删掉")
    eq(env.store.runs(for: t.id).first?.outcome, .result, "照样记成有结果")
    env.out.historyOn = true
}

let timeoutEnd = TaskRunEnd(why: "timeout", text: "", sessionID: "f")
let downEnd = TaskRunEnd(why: "error：会话没建起来（找不到 node）", text: "")
let repo = "每天早上九点看看仓库有没有新 issue"

section("没跑成 → 10 分钟后重试 → 成了：不打扰（照 show / quiet 走），运行记录里两次都在") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("retry-ok", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00")
    env.scheduler.tick()
    env.runner.finish(timeoutEnd)
    eq(env.out.presented.count, 0, "第一次没跑成：不打扰")
    eq(env.out.saved.count, 0, "不存对话记录")
    eq(env.out.forgot, ["f"], "后端会话也删掉")
    eq(env.store.task(t.id)?.state.recovery?.step, .retry, "等重试")
    eq(env.store.task(t.id)?.state.recovery?.retryAt, date("2026-12-03 09:10"), "10 分钟后（按任务的时钟）")
    eq(env.store.runs(for: t.id).first?.error, "超过 20 分钟没做完，停掉了", "运行记录里记成没跑成，带报错")
    env.clock.t = date("2026-12-03 09:09")
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "还没到 10 分钟：不跑")
    env.clock.t = date("2026-12-03 09:10")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "到点重试")
    eq(env.runner.last, .retry(hit: nil), "原因是重试")
    let p = UnattendedRun.prompt(task: env.store.task(t.id)!, firing: env.runner.calls[1].firing, workDir: env.store.workDir(t.id), now: env.clock.t, calendar: sh)
    check(p.contains("这一次是重试：12月3日 09:00 那一次（定时）没跑成（超时：超过 20 分钟没做完，停掉了）"), "提示语说清上次怎么没成")
    eq(env.store.task(t.id)?.state.nextRun, date("2026-12-04 09:00"), "重试不动下一次")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "在跑：不重复排")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue，最新的还是 #45\n\nTAPKITE-RESULT: quiet", sessionID: "r1"))
    eq(env.out.presented.count, 0, "重试成了、quiet：当什么都没发生")
    eq(env.store.task(t.id)?.state.recovery, nil, "链清掉")
    eq(env.store.task(t.id)?.state.lastOK, true, "上次成了")
    let runs = env.store.runs(for: t.id)
    eq(runs.map(\.reason), ["重试", "定时"], "两次都留着，原因写清楚")
    eq(runs.map(\.outcome), [.nothing, .failed], "一次没成、一次没有新情况")
    env.clock.t = date("2026-12-03 09:30")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "不会再重试")

    // 第二天：没成、重试成了且有结果 → 照常放回
    env.clock.t = date("2026-12-04 09:00")
    env.scheduler.tick()
    env.runner.finish(TaskRunEnd(why: "error：适配器退出了", text: ""))
    env.clock.t = date("2026-12-04 09:10")
    env.scheduler.tick()
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "有 1 个新 issue\n\nTAPKITE-RESULT: show", sessionID: "r2"))
    eq(env.out.presented.count, 1, "重试成了、show：照常放回")
    eq(env.out.saved.last?.question, repo, "问题还是那句原话")
    check(env.out.saved.last?.scene.contains("这一次：重试") == true && env.out.saved.last?.scene.contains("之前没跑成：12月4日 09:00 定时（报错：适配器退出了）") == true,
          "场景写明是重试、之前怎么没成：\(env.out.saved.last?.scene ?? "nil")")
}

section("重试也没成 → 马上排一轮修任务；修好、没改东西：按 show / quiet") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("repair-fixed", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    func failTwice(day: Int) {
        env.clock.t = date("2026-12-0\(day) 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
        env.clock.t = date("2026-12-0\(day) 09:10"); env.scheduler.tick(); env.runner.finish(downEnd)
    }
    failTwice(day: 3)
    eq(env.runner.calls.count, 3, "重试没成：修的那一轮马上跑起来")
    eq(env.runner.last, .repairTask, "原因是修任务")
    eq(env.store.task(t.id)?.state.recovery?.step, .repair, "等修")
    eq(env.store.task(t.id)?.state.recovery?.failures.map(\.kind), [.timeout, .error], "两次各怎么没成的都记着")
    eq(env.out.presented.count, 0, "到这里都没打扰")
    let p = UnattendedRun.prompt(task: env.store.task(t.id)!, firing: env.runner.calls[2].firing, workDir: env.store.workDir(t.id), now: env.clock.t, calendar: sh)
    check(p.hasPrefix("【修任务】") && p.contains("- 第二次，12月3日 09:10 重试：报错：会话没建起来（找不到 node）"), "修任务的提示语带着两次的情况")
    env.clock.t = date("2026-12-03 09:12")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "刚才是网络断了，现在好了：没有新 issue\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet", sessionID: "fix1"))
    eq(env.out.presented.count, 0, "修好、没改东西、quiet：不打扰")
    eq(env.out.forgot.last, "fix1", "会话也删掉")
    eq(env.store.task(t.id)?.state.recovery, nil, "链清掉")
    eq(env.store.task(t.id)?.state.attention, nil, "不标需要处理")
    eq(env.store.runs(for: t.id).first?.reason, "修任务", "运行记录里叫修任务")
    eq(env.store.runs(for: t.id).first?.outcome, .nothing, "没有新情况")
    eq(env.store.runs(for: t.id, limit: 10).count, 3, "三次各一行")
    failTwice(day: 4)
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "有 2 个新 issue，都打好了标签\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: show", sessionID: "fix2"))
    eq(env.out.presented.count, 1, "修好、show：放回")
    eq(env.out.saved.last?.question, "连着两次没跑成，查一下、修好再做一遍：" + repo, "问题写明是修任务")
    check(env.out.saved.last?.raw.contains("之前两次没跑成：12月4日 09:00 定时") == true, "后面接之前两次怎么没成的")
    eq(env.store.task(t.id)?.state.attention, nil, "修好了：不标")
}

section("修好、改了任务目录里的文件：说 quiet 也一定放回，改动署名 Agent 提交；条件命中的条目一路带着") {
    guard TaskGit.executable != nil else { print("  （本机没有 git，跳过）"); return }
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("repair-changed", now: "2026-12-03 10:00", git: true)
    let watcher = FakeWatcher()
    let id = UUID()
    let script = env.store.taskDir(id).appendingPathComponent("probe.sh")
    try? "#!/bin/sh\ncurl -s https://forum.example.org/new.json\n".write(to: script, atomically: true, encoding: .utf8)
    let t = env.store.add(TaskDefinition(id: id, utterance: "讨论区有人提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)),
                                         created: env.clock.t), by: .agent)!
    env.scheduler.watcher = watcher
    env.store.waitForGit()
    let hit = TaskConditionHit(items: ["#21 有人问部署脚本"], note: "1 条新的")
    watcher.fires[t.id]?(hit)
    env.runner.finish(timeoutEnd)
    eq(env.store.task(t.id)?.state.recovery?.hit, hit, "命中的条目记进链里")
    env.clock.t = date("2026-12-03 10:10")
    env.scheduler.tick()
    eq(env.runner.last, .retry(hit: hit), "重试带着那几条")
    env.runner.finish(downEnd)
    eq(env.runner.last, .repairTask, "修任务")
    let p = UnattendedRun.prompt(task: env.store.task(t.id)!, firing: env.runner.calls.last!.firing, workDir: env.store.workDir(t.id), now: env.clock.t, calendar: sh)
    check(p.contains("- #21 有人问部署脚本"), "修的那一轮也拿到那几条")
    // Agent 在修的那一轮里改了探针，还在 work/ 留了文件（后者不算）
    try? "#!/bin/sh\ncurl -s https://forum.example.org/latest.json\necho '{\"hit\": false}'\n".write(to: script, atomically: true, encoding: .utf8)
    try? "草稿".write(to: env.store.workDir(t.id).appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "修好了：讨论区换了接口地址，探针改成新的；#21 已经看过，是在问部署脚本的参数\n\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet",
                                 sessionID: "fix"))
    eq(env.out.presented.count, 1, "改了文件：quiet 也放回")
    check(env.out.saved.last?.raw.contains("改了任务目录里的 probe.sh，已经记进任务清单的版本记录（署名 Agent）") == true, "写明改了什么：\(env.out.saved.last?.raw ?? "nil")")
    check(env.out.saved.last?.raw.contains("notes.md") == false, "work/ 里的不算改动")
    eq(env.store.runs(for: t.id).first?.outcome, .result, "记成有结果")
    env.store.waitForGit()
    let dir = env.store.dir!
    eq(git(dir, "log", "-1", "--format=%s"), "Agent：修任务「讨论区有人提到我就帮我看看」：修好了：讨论区换了接口地址，探针改成新的；#21 已经看过，是在问部署脚本的参数",
       "署名 Agent 提交，提交信息是它的结论")
    eq(git(dir, "show", "--name-only", "--format=", "HEAD"), "\(id.uuidString)/probe.sh", "只提交了探针")
    eq(git(dir, "status", "--porcelain"), "", "工作区干净")
    eq(env.store.task(t.id)?.state.recovery, nil, "链清掉")
}

section("修不好：放回汇报卡，标成需要处理；卡上「再跑一次」「停用这条任务」各自生效") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("repair-failed", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    env.clock.t = date("2026-12-03 09:10"); env.scheduler.tick(); env.runner.finish(downEnd)
    env.clock.t = date("2026-12-03 09:15")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没修好：Claude Code 没登录，要你重新登录一下\n\n查了：适配器能起来，但每次都报未登录。\n试过：重启适配器。\n\nTAPKITE-REPAIR: failed",
                                 sessionID: "fix"))
    eq(env.out.presented.count, 1, "放回右上角")
    let raw = env.out.saved.last?.raw ?? ""
    check(!raw.contains("TAPKITE-REPAIR"), "标记不给用户看")
    let (prose, ops) = AICardProtocol.split(raw)
    check(prose.hasPrefix("没修好：Claude Code 没登录") && prose.contains("试过：重启适配器"), "它查到的、试过的")
    var card: AICard?
    for op in ops { if case .put(let c) = op { card = c } }
    eq(card?.title, "这条任务没跑成", "汇报卡")
    eq(card?.actions.map(\.title), ["再跑一次", "停用这条任务", "先不管"], "按钮")
    let runURL = card?.actions[0].url ?? "", offURL = card?.actions[1].url ?? ""
    eq(AICardProtocol.taskRunID(fromLink: runURL), t.id, "卡片解析器读得出「再跑一次」是哪条")
    eq(AICardProtocol.taskDisableID(fromLink: offURL), t.id, "「停用这条任务」也是")
    let st = env.store.task(t.id)!.state
    check(st.attention?.why.contains("Agent 查过也没修好") == true, "标成需要处理：\(st.attention?.why ?? "nil")")
    eq(st.attention?.conversation, env.out.presented.last, "记着汇报那份对话")
    eq(st.recovery, nil, "链到头")
    eq(env.store.runs(for: t.id).first?.outcome, .failed, "这一行记成没跑成")
    eq(env.store.runs(for: t.id).first?.summary, "没修好：Claude Code 没登录，要你重新登录一下", "摘要是它的结论")

    // 「再跑一次」：TapKite 直接手动跑一次；跑成了标记去掉
    let line = env.scheduler.handleCardLink(runURL)
    check(line?.hasPrefix("开始重跑") == true, "胶囊架下说一句：\(line ?? "nil")")
    eq(env.runner.last, .manual, "当成手动跑")
    eq(env.scheduler.handleCardLink(runURL), "「\(TaskStore.clip(repo, 20))」正在跑 · 跑完收在右上角", "正在跑时再点：不重复排")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue\nTAPKITE-RESULT: quiet"))
    eq(env.store.task(t.id)?.state.attention, nil, "手动跑成了：需要处理去掉")
    // 「停用这条任务」
    env.store.updateState(t.id) { $0.attention = TaskAttention(since: env.clock.t, why: "测试", conversation: nil) }
    let off = env.scheduler.handleCardLink(offURL)
    check(off?.hasPrefix("停用了") == true && off?.contains("「自动任务」") == true, "说一句停用了、去哪重新打开：\(off ?? "nil")")
    eq(env.store.task(t.id)?.def.enabled, false, "停用了")
    eq(env.store.task(t.id)?.state.attention, nil, "标记也去掉")
    eq(env.scheduler.handleCardLink(AICardProtocol.taskRunLink(UUID())), "这条任务已经不在了", "任务删了")
    eq(env.scheduler.handleCardLink("https://example.com"), nil, "别的地址不管")
    eq(env.scheduler.handleCardLink(AICardProtocol.conversationLink(UUID())), nil, "接着办的地址不管")
    // 同样办，报成卡片上那一行的样子（main.swift 登记给 AICardLinks；卡片按它改那一行）
    eq(env.scheduler.cardLinkOutcome(offURL)?.outcome, .done(line: "已停用", settles: true, undo: nil), "停用：办成、了结这张汇报卡（收进「用过的」），不给撤销")
    check(env.scheduler.cardLinkOutcome(offURL)?.notice.contains("「自动任务」") == true, "胶囊架下照旧说去哪重新打开")
    eq(env.scheduler.cardLinkOutcome(AICardProtocol.taskDisableLink(UUID()))?.outcome, .failed("这条任务已经不在了"), "任务删了：没办成，卡上写原因")
    check(env.scheduler.cardLinkOutcome("https://example.com") == nil && env.scheduler.cardLinkOutcome(AICardProtocol.conversationLink(UUID())) == nil,
          "别的地址、接着办的地址不管")
    eq(env.scheduler.cardLinkOutcome(runURL)?.outcome, .done(line: "已开始重跑", settles: true, undo: nil), "再跑一次：办成")
    eq(env.runner.last, .manual, "当成手动跑")
    eq(env.scheduler.cardLinkOutcome(runURL)?.outcome, .done(line: "正在跑", settles: true, undo: nil), "正在跑时再点：写「正在跑」，不重复排")
}

section("修的那一轮自己没跑起来：TapKite 用手上的事实发汇报卡，标成需要处理") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("repair-down", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    env.clock.t = date("2026-12-03 09:10"); env.scheduler.tick(); env.runner.finish(downEnd)
    env.runner.finish(downEnd)
    eq(env.out.presented.count, 1, "放回右上角")
    eq(env.out.saved.last?.question, "连着两次没跑成，查一下、修好再做一遍：" + repo, "问题")
    let prose = AICardProtocol.split(env.out.saved.last?.raw ?? "").prose
    check(prose.hasPrefix("「\(repo)」连着两次没跑成，叫 Agent 来查也没跑起来。"), "TapKite 写的：\(prose.prefix(50))")
    check(prose.contains("- 叫 Agent 修，12月3日 09:10：报错：会话没建起来（找不到 node）"), "修的那一轮怎么没起来")
    check(prose.contains("不重试、不再来找你"), "之后会怎样")
    check(env.out.saved.last?.raw.contains(AICardProtocol.taskRunLink(t.id)) == true, "照样有「再跑一次」")
    check(env.store.task(t.id)?.state.attention?.why.contains("修的那一轮也没跑起来") == true, "需要处理")
    eq(env.store.runs(for: t.id).first?.summary, "修的那一轮没跑起来：会话没建起来（找不到 node）", "运行记录")
}

section("汇报过之后再没跑成：只记一行，不重试、不修、不打扰；跑成一次标记去掉；用户改了任务也去掉") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("attention-quiet", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    env.clock.t = date("2026-12-03 09:10"); env.scheduler.tick(); env.runner.finish(downEnd)
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没修好：要重新登录\n\nTAPKITE-REPAIR: failed"))
    eq(env.out.presented.count, 1, "汇报一次")
    let calls = env.runner.calls.count
    for d in 4...6 {
        env.clock.t = date("2026-12-0\(d) 09:00"); env.scheduler.tick()
        env.runner.finish(timeoutEnd)
        env.clock.t = date("2026-12-0\(d) 09:30"); env.scheduler.tick()
    }
    eq(env.runner.calls.count, calls + 3, "照常每天到点跑，但没有重试、没有修")
    eq(env.out.presented.count, 1, "不再弹卡")
    eq(env.store.task(t.id)?.state.recovery, nil, "不进链")
    check(env.store.task(t.id)?.state.attention != nil, "还标着需要处理")
    eq(env.store.runs(for: t.id, limit: 3).map(\.outcome), [.failed, .failed, .failed], "没跑成的只记进运行记录")
    env.clock.t = date("2026-12-07 09:00"); env.scheduler.tick()
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue\nTAPKITE-RESULT: quiet"))
    eq(env.store.task(t.id)?.state.attention, nil, "跑成一次：标记去掉")
    env.clock.t = date("2026-12-08 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    eq(env.store.task(t.id)?.state.recovery?.step, .retry, "之后再没成：重新走这条链")
    // 用户改了任务：链和标记都作废
    env.store.updateState(t.id) { $0.attention = TaskAttention(since: env.clock.t, why: "测试", conversation: nil) }
    env.store.edit(t.id, by: .user) { $0.utterance = "每天早上九点看看仓库有没有新 issue，有就分类" }
    eq(env.store.task(t.id)?.state.recovery, nil, "用户改了：排着的重试作废")
    eq(env.store.task(t.id)?.state.attention, nil, "需要处理也去掉")
    env.clock.t = date("2026-12-08 09:10"); env.scheduler.tick()
    eq(env.runner.waiting, false, "不再重试")
}

section("手动跑的没跑成当场告诉、不进链；用户停掉的不算没跑成") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("manual-stop", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.scheduler.runNow(t.id)
    env.runner.finish(TaskRunEnd(why: "error：适配器退出了", text: ""))
    eq(env.out.presented.count, 1, "手动的没跑成：当场放回")
    eq(env.out.saved.last?.raw, "这次没有正常结束（适配器退出了）。", "写明为什么")
    eq(env.store.task(t.id)?.state.recovery, nil, "不重试、不修")
    // 用户停了到点的那次：不算
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick()
    env.scheduler.cancelCurrent()
    eq(env.out.presented.count, 1, "用户停的：不放回")
    eq(env.store.task(t.id)?.state.recovery, nil, "不算没跑成，不重试")
    eq(env.store.runs(for: t.id).first?.outcome, .failed, "运行记录照记")
    check(env.out.forgot.contains("s-stop"), "会话也删掉")
    // 用户停了重试：链到此为止
    env.clock.t = date("2026-12-04 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    env.clock.t = date("2026-12-04 09:10"); env.scheduler.tick()
    eq(env.runner.last, .retry(hit: nil), "在重试")
    env.scheduler.cancelCurrent()
    eq(env.store.task(t.id)?.state.recovery, nil, "停了重试：不再接着修")
    eq(env.store.task(t.id)?.state.attention, nil, "也不标")
    eq(env.out.presented.count, 1, "不打扰")
    // 等重试时手动跑了一下、又停了：排着的重试不动
    env.clock.t = date("2026-12-05 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    env.scheduler.runNow(t.id)
    env.scheduler.cancelCurrent()
    eq(env.store.task(t.id)?.state.recovery?.step, .retry, "排着的重试还在")
    // 一次性的：到点没成也走这条链（停用的是 TapKite，重试照样排）
    let once = env.store.add(utterance: "今晚九点提醒我把发票寄出去", trigger: .once(date("2026-12-05 21:00")), by: .user)!
    env.clock.t = date("2026-12-05 09:10"); env.scheduler.tick(); env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue\nTAPKITE-RESULT: quiet"))
    env.clock.t = date("2026-12-05 21:00"); env.scheduler.tick()
    eq(env.runner.calls.last?.task.id, once.id, "一次性的到点")
    env.runner.finish(timeoutEnd)
    eq(env.store.task(once.id)?.def.enabled, false, "照样停用")
    eq(env.out.presented.count, 1, "一次性的没跑成：这一次也不打扰")
    eq(env.store.task(once.id)?.state.recovery?.step, .retry, "等重试")
    env.clock.t = date("2026-12-05 21:10"); env.scheduler.tick()
    eq(env.runner.calls.last?.task.id, once.id, "停用了照样重试")
    eq(env.runner.last, .retry(hit: nil), "是重试")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "提醒你：今晚把发票寄出去\nTAPKITE-RESULT: show"))
    eq(env.out.presented.count, 2, "重试成了：放回")
    // 用户自己停用的：排着的重试作废
    let u = env.store.add(utterance: "每天晚上十点整理下载文件夹", trigger: .daily(hour: 22, minute: 0), by: .user)!
    env.clock.t = date("2026-12-05 22:00"); env.scheduler.tick()
    eq(env.runner.calls.last?.task.id, u.id, "到点")
    env.runner.finish(timeoutEnd)
    eq(env.store.task(u.id)?.state.recovery?.step, .retry, "等重试")
    env.store.setEnabled(u.id, false, by: .user)
    env.clock.t = date("2026-12-05 22:10"); env.scheduler.tick()
    check(env.runner.calls.last?.task.id != u.id || env.runner.last != .retry(hit: nil), "用户停用了：不重试")
    eq(env.store.task(u.id)?.state.recovery, nil, "链作废")
}

section("重启后接着重试：排着重试的到点照样重试；排着修的起来就修；跑到一半退出的重来") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("restart", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    eq(env.store.task(t.id)?.state.recovery?.retryAt, date("2026-12-03 09:10"), "排着 09:10 重试")
    // TapKite 退出、09:05 又开了
    let env2 = makeConcludeEnv("restart", now: "2026-12-03 09:05")
    eq(env2.store.task(t.id)?.state.recovery?.step, .retry, "重启后还记得在等重试")
    eq(env2.store.task(t.id)?.state.recovery?.failures.first?.kind, .timeout, "上次怎么没成也记得")
    env2.scheduler.tick()
    eq(env2.runner.calls.count, 0, "没到点：不跑")
    env2.clock.t = date("2026-12-03 09:10")
    env2.scheduler.tick()
    eq(env2.runner.last, .retry(hit: nil), "到点照样重试，不从头算")
    // 重试跑到一半 TapKite 又退出了（runningSince 留着）：起来记一笔中断，重试再来一次
    let env3 = makeConcludeEnv("restart", now: "2026-12-03 09:20")
    eq(env3.store.runs(for: t.id).first?.reason, "中断", "记一笔中断")
    env3.scheduler.tick()
    eq(env3.runner.last, .retry(hit: nil), "重试再来")
    env3.runner.finish(downEnd)
    eq(env3.runner.last, .repairTask, "还不成：修")
    // 修的那一轮排着（有对话在跑）时退出
    busy = true
    let env4 = makeConcludeEnv("restart", now: "2026-12-03 09:30")
    env4.store.updateState(t.id) { $0.runningSince = nil }
    env4.scheduler.tick()
    eq(env4.runner.calls.count, 0, "有对话在跑：等着")
    eq(env4.scheduler.queue.map(\.reason), [.repairTask], "修任务排上了")
    let env5 = makeConcludeEnv("restart", now: "2026-12-03 09:40")
    busy = false
    env5.scheduler.tick()
    eq(env5.runner.last, .repairTask, "起来照样修")
}

section("有对话在跑时：重试、修任务都等着") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("busy-wait", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    busy = true
    env.clock.t = date("2026-12-03 09:10"); env.scheduler.tick()
    eq(env.runner.calls.count, 1, "有对话在跑：重试不跑")
    eq(env.scheduler.queue.map(\.reason), [.retry(hit: nil)], "排着")
    env.clock.t = date("2026-12-03 09:20"); env.scheduler.tick()
    eq(env.scheduler.queue.count, 1, "不重复排")
    busy = false
    env.scheduler.tick()
    eq(env.runner.last, .retry(hit: nil), "对话做完：重试")
    busy = true
    env.runner.finish(downEnd)
    eq(env.runner.calls.count, 2, "有对话在跑：修任务也等着")
    eq(env.scheduler.queue.map(\.reason), [.repairTask], "排着")
    env.scheduler.runNow(t.id)
    eq(env.runner.last, .manual, "手动的照样不等")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新 issue\nTAPKITE-RESULT: quiet"))
    eq(env.store.task(t.id)?.state.recovery, nil, "手动跑成了：链清掉")
    busy = false
    env.scheduler.tick()
    eq(env.runner.calls.count, 3, "排着的修任务轮到时不用修了：跳过")
    check(env.scheduler.queue.isEmpty, "队空了")
}

section("总开关关着：重试、修任务都不排；打开后接着走") {
    busy = false; autoRunOn = true
    defer { autoRunOn = true }
    let env = makeConcludeEnv("autorun-off", now: "2026-12-03 08:00")
    let t = env.store.add(utterance: repo, trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.clock.t = date("2026-12-03 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    autoRunOn = false
    env.scheduler.autoRunChanged()
    env.clock.t = date("2026-12-03 09:10"); env.scheduler.tick()
    eq(env.runner.calls.count, 1, "关着：不重试")
    check(env.scheduler.queue.isEmpty, "也不排")
    eq(env.store.task(t.id)?.state.recovery?.step, .retry, "链的状态留着")
    autoRunOn = true
    env.scheduler.autoRunChanged()
    env.scheduler.tick()
    eq(env.runner.last, .retry(hit: nil), "打开后接着重试")
    autoRunOn = false
    env.runner.finish(downEnd)
    eq(env.runner.calls.count, 2, "重试没成时关着：修任务不排")
    check(env.scheduler.queue.isEmpty, "队里没有")
    eq(env.store.task(t.id)?.state.recovery?.step, .repair, "等修")
    env.scheduler.tick()
    eq(env.runner.calls.count, 2, "tick 也不排")
    autoRunOn = true
    env.scheduler.tick()
    eq(env.runner.last, .repairTask, "打开后接着修")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "好了\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: quiet"))
    // 排着的重试：关掉时拿掉
    env.clock.t = date("2026-12-04 09:00"); env.scheduler.tick(); env.runner.finish(timeoutEnd)
    busy = true
    env.clock.t = date("2026-12-04 09:10"); env.scheduler.tick()
    eq(env.scheduler.queue.map(\.reason), [.retry(hit: nil)], "排着重试")
    autoRunOn = false
    env.scheduler.autoRunChanged()
    check(env.scheduler.queue.isEmpty, "关掉：排着的重试拿掉")
    busy = false
}

section("条件任务：等重试时又命中的并进那次重试，不另跑一次") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("cond-merge", now: "2026-12-03 10:00")
    let watcher = FakeWatcher()
    let c = env.store.add(utterance: "讨论区有人提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)), by: .agent)!
    env.scheduler.watcher = watcher
    watcher.fires[c.id]?(TaskConditionHit(items: ["#1"]))
    env.runner.finish(timeoutEnd)
    env.clock.t = date("2026-12-03 10:05")
    watcher.fires[c.id]?(TaskConditionHit(items: ["#2"], note: "又 1 条"))
    eq(env.runner.calls.count, 1, "等重试时又命中：不另跑")
    eq(env.store.task(c.id)?.state.recovery?.hit?.items, ["#1", "#2"], "并进等着的那次")
    env.clock.t = date("2026-12-03 10:10"); env.scheduler.tick()
    eq(env.runner.last, .retry(hit: TaskConditionHit(items: ["#1", "#2"], note: "又 1 条")), "重试一起处理")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "有人在 #2 里问你部署的事\nTAPKITE-RESULT: show"))
    eq(env.store.task(c.id)?.def.enabled, false, "只等一次的：重试做成、有结果，也算等到了")
    // 排在队里的重试又命中：并进去
    let d = env.store.add(utterance: "下载文件夹多了安装包就提醒我", trigger: .condition(TaskProbe(script: "probe.sh", interval: 120)), by: .agent)!
    pump()
    watcher.fires[d.id]?(TaskConditionHit(items: ["a.pkg"]))
    env.runner.finish(timeoutEnd)
    busy = true
    env.clock.t = date("2026-12-03 10:20"); env.scheduler.tick()
    watcher.fires[d.id]?(TaskConditionHit(items: ["b.pkg"]))
    eq(env.scheduler.queue.map(\.reason), [.retry(hit: TaskConditionHit(items: ["a.pkg", "b.pkg"]))], "排着的重试吃进新的命中")
    eq(env.store.task(d.id)?.state.recovery?.hit?.items, ["a.pkg", "b.pkg"], "也记进状态（重启后排回来的照样带上）")
    busy = false
    env.scheduler.tick()
    env.runner.finish(downEnd)
    eq(env.runner.last, .repairTask, "修任务")
    // 修的那一轮不吃新的命中（和修探针一样）：另排一次，修完接着跑（真用的时候监视器在这条跑着时不探，这里直接调）
    watcher.fires[d.id]?(TaskConditionHit(items: ["c.pkg"]))
    eq(env.scheduler.queue.map(\.reason), [.condition(TaskConditionHit(items: ["c.pkg"]))], "另排一次")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "好了：a.pkg、b.pkg 都提醒过了\nTAPKITE-REPAIR: fixed\nTAPKITE-RESULT: show"))
    eq(env.runner.last, .condition(TaskConditionHit(items: ["c.pkg"])), "修完接着处理新命中的")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "c.pkg 是新的安装包\nTAPKITE-RESULT: show"))
}

section("只等一次的条件：命中、这一轮有结果才停用；没有新情况、没跑成、手动的不停；一直盯着的不停") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("stop-after-hit", now: "2026-12-03 10:00", git: TaskGit.executable != nil)
    let watcher = FakeWatcher()
    let once = env.store.add(utterance: "等 #12 合并了告诉我", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)), by: .agent)!
    let keep = env.store.add(utterance: "每次有人提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    env.scheduler.watcher = watcher
    let show = TaskRunEnd(why: "end_turn", text: "#12 合并了\n\nTAPKITE-RESULT: show")
    watcher.fires[once.id]?(TaskConditionHit(items: ["#12 状态变了"]))
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "#12 还没合并，只是有人评论\n\nTAPKITE-RESULT: quiet"))
    eq(env.store.task(once.id)?.def.enabled, true, "这一轮没有新情况：接着盯")
    watcher.fires[once.id]?(TaskConditionHit(items: ["#12 状态变了"]))
    env.runner.finish(TaskRunEnd(why: "timeout", text: ""))
    eq(env.store.task(once.id)?.def.enabled, true, "没跑成：接着盯")
    env.scheduler.runNow(once.id)
    env.runner.finish(show)
    eq(env.store.task(once.id)?.def.enabled, true, "手动跑出了结果：不算等到")
    env.store.waitForGit()
    watcher.fires[once.id]?(TaskConditionHit(items: ["#12 合并了"]))
    env.runner.finish(show)
    eq(env.store.task(once.id)?.def.enabled, false, "命中、有结果：停用")
    pump()
    check(watcher.fires[once.id] == nil, "不再盯了")
    if TaskGit.executable != nil {
        env.store.waitForGit()
        eq(git(env.store.dir!, "log", "-1", "--format=%s"), "TapKite：改了任务「等 #12 合并了告诉我」：条件等到了、这一轮有了结果，自动停用（只等一次）", "停用的提交署名 TapKite")
    }
    watcher.fires[keep.id]?(TaskConditionHit(items: ["#30 @我"]))
    env.runner.finish(show)
    eq(env.store.task(keep.id)?.def.enabled, true, "一直盯着的：有结果也不停")
    if TaskGit.executable != nil {
        // 放行档的那一轮改了自己的探针、跑完又自动停用：两个提交各是各的，署名不串
        let granted = env.store.add(utterance: "等发布页出了 2.0 就告诉我", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)),
                                    permission: .granted("可以改自己的探针"), by: .agent)!
        try? "#!/bin/sh\necho '{\"hit\": false, \"note\": \"v1\"}'\n".write(to: env.store.taskDir(granted.id).appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
        env.store.commitFiles(by: .agent, what: "写好探针")
        pump()
        env.store.waitForGit()
        watcher.fires[granted.id]?(TaskConditionHit(items: ["2.0 发布了"]))
        try? "#!/bin/sh\necho '{\"hit\": false, \"note\": \"v2\"}'\n".write(to: env.store.taskDir(granted.id).appendingPathComponent("probe.sh"), atomically: true, encoding: .utf8)
        env.runner.finish(show)
        env.store.waitForGit()
        let dir = env.store.dir!
        eq(git(dir, "log", "-2", "--format=%s").split(separator: "\n").map(String.init),
           ["TapKite：改了任务「等发布页出了 2.0 就告诉我」：条件等到了、这一轮有了结果，自动停用（只等一次）",
            "Agent：无人值守跑「等发布页出了 2.0 就告诉我」时改了任务目录"], "先提交它改的探针，再提交 TapKite 的停用")
        eq(git(dir, "show", "--name-only", "--format=", "HEAD~1"), "\(granted.id.uuidString)/probe.sh", "Agent 那个提交只有探针")
        eq(git(dir, "show", "--name-only", "--format=", "HEAD"), "tasks.json", "TapKite 那个提交只有定义")
    }

    // 存法：关着的不写进 tasks.json，开着的写；旧文件没这一项按关
    let defs = (try? String(contentsOf: env.store.definitionsURL!, encoding: .utf8)) ?? ""
    eq(defs.components(separatedBy: "stopAfterHit").count - 1, env.store.tasks.filter { $0.def.trigger.probe?.stopAfterHit == true }.count,
       "只有开着的写了 stopAfterHit（一直盯着的那条没有这一项）")
    let reload = makeStore(env.store.dir!, env.clock)
    eq(reload.task(once.id)?.def.trigger.probe?.stopAfterHit, true, "读回来还是只等一次")
    eq(reload.task(keep.id)?.def.trigger.probe?.stopAfterHit, false, "没写的按一直盯着")
    eq(try? TaskStore.decoder.decode(TaskProbe.self, from: Data("{\"script\": \"probe.sh\", \"interval\": 300}".utf8)), TaskProbe(script: "probe.sh", interval: 300), "旧的探针定义照样读")
    eq(TaskTrigger.condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)).summary(calendar: sh), "探针 probe.sh 每 5 分钟查一次，命中一次后停用", "给人看的一句写上")
}


section("结果放进哪份对话：什么时候接着原来那份、什么时候换新的") {
    let conv = UUID()
    let hit = TaskFiring.Reason.condition(TaskConditionHit(items: ["a"]))
    func target(_ mode: TaskThread, started: String = "2026-12-09 09:10", rounds: Int = 1, now: String, reason: TaskFiring.Reason? = nil,
                exists: Bool = true, state: Bool = true, calendar: Calendar = sh) -> TaskThreadRule.Target {
        TaskThreadRule.target(mode: mode, state: state ? TaskThreadState(conversation: conv, started: date(started), rounds: rounds) : nil,
                              reason: reason ?? hit, exists: { _ in exists }, now: date(now), calendar: calendar)
    }
    eq(target(.daily, now: "2026-12-09 23:50"), .join(conv), "同一天：接着")
    eq(target(.daily, now: "2026-12-10 00:05"), .fresh(why: "过了一天"), "过了零点：换新的")
    eq(target(.daily, now: "2026-12-09 12:00", state: false), .fresh(why: nil), "还没有可接的：新开，不用说为什么")
    eq(target(.fresh, now: "2026-12-09 09:20"), .fresh(why: nil), "每次新开的：有上一份也不接")
    eq(target(.daily, now: "2026-12-09 12:00", exists: false), .fresh(why: "原来那份对话记录不在了"), "记录删了：换新的")
    // 2026-12-07 是周一，12-13 周日，12-14 周一
    eq(target(.weekly, started: "2026-12-07 08:00", now: "2026-12-13 23:00"), .join(conv), "周一到周日是同一周")
    eq(target(.weekly, started: "2026-12-07 08:00", now: "2026-12-14 00:10"), .fresh(why: "过了一周"), "到了下周一：换新的")
    eq(target(.weekly, started: "2026-12-12 08:00", now: "2026-12-13 08:00"), .join(conv), "周六到周日不换")
    var sundayFirst = sh
    sundayFirst.firstWeekday = 1
    eq(target(.weekly, started: "2026-12-12 08:00", now: "2026-12-13 08:00", calendar: sundayFirst), .join(conv), "系统按周日算一周的开头：照样从周一算")
    eq(target(.weekly, started: "2026-12-13 08:00", now: "2026-12-14 08:00", calendar: sundayFirst), .fresh(why: "过了一周"), "周日到周一换")
    eq(target(.always, now: "2027-03-01 09:00"), .join(conv), "一直同一份：隔了几个月也接")
    eq(target(.always, rounds: TaskThreadRule.maxRounds - 1, now: "2026-12-20 09:00"), .join(conv), "没接满：接着")
    eq(target(.always, rounds: TaskThreadRule.maxRounds, now: "2026-12-20 09:00"), .fresh(why: "那份对话已经接了 \(TaskThreadRule.maxRounds) 轮"), "接满了：换新的")
    eq(target(.daily, rounds: TaskThreadRule.maxRounds, now: "2026-12-09 12:00").conversation, nil, "一天里接满了也换")
    eq(target(.always, now: "2026-12-09 12:00", reason: .repairProbe(error: "x")), .fresh(why: nil), "修探针的那一轮单独一份")
    eq(target(.always, now: "2026-12-09 12:00", reason: .repairTask), .fresh(why: nil), "修任务的那一轮单独一份")
    eq(target(.daily, now: "2026-12-09 12:00", reason: .manual), .join(conv), "手动跑的也接")
    eq(target(.daily, now: "2026-12-09 12:00", reason: .retry(hit: nil)), .join(conv), "重试的也接")
    eq(target(.daily, now: "2026-12-09 12:00", reason: .schedule(due: date("2026-12-09 12:00"))), .join(conv), "到点的也接")

    // 说法、Agent 写的词
    eq(TaskThread.standard, .daily, "没写的：同一天的接在一份里")
    eq(TaskThread.allCases.map(\.title), ["发回建它的那份对话", "每次新开一份对话", "同一天的接在一份对话里", "同一周的接在一份对话里", "一直接在同一份对话里"], "五种的说法")
    check(TaskThread.allCases.allSatisfy { !$0.detail.isEmpty && !$0.detail.contains("…") }, "每种都有一句说明，没有省略号")
    eq(TaskThread.parse("fresh"), .fresh, "fresh")
    eq(TaskThread.parse(" Always "), .always, "大小写、空格不挑")
    eq(TaskThread.parse("每周"), .weekly, "中文也认")
    eq(TaskThread.parse("hourly"), nil, "不认识的词不猜")
}

section("结果放进哪份对话：存取") {
    let clock = FakeClock(date("2026-12-09 08:00"))
    let dir = tmp("thread-store")
    let store = makeStore(dir, clock)
    let plain = store.add(utterance: "有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .user)!
    eq(plain.def.thread, .daily, "新建的默认同一天接在一份里")
    let defs0 = (try? String(contentsOf: store.definitionsURL!, encoding: .utf8)) ?? ""
    check(!defs0.contains("thread"), "默认的那一种不写进 tasks.json")
    let edited = store.edit(plain.id, by: .user) { $0.thread = .fresh }
    eq(edited?.def.thread, .fresh, "改得了")
    let defs1 = (try? String(contentsOf: store.definitionsURL!, encoding: .utf8)) ?? ""
    check(defs1.contains("\"thread\"") && defs1.contains("fresh"), "不是默认的写进去")
    let conv = UUID()
    store.updateState(plain.id) { $0.thread = TaskThreadState(conversation: conv, started: date("2026-12-09 08:30"), rounds: 3) }
    let reload = makeStore(dir, clock)
    eq(reload.task(plain.id)?.def.thread, .fresh, "读回来还是每次新开")
    eq(reload.task(plain.id)?.state.thread, TaskThreadState(conversation: conv, started: date("2026-12-09 08:30"), rounds: 3), "接着的那份、接了几轮读得回来")
    let old = "{\"id\": \"\(UUID().uuidString)\", \"utterance\": \"旧任务\", \"trigger\": {\"kind\": \"daily\", \"hour\": 9, \"minute\": 0}}"
    eq((try? TaskStore.decoder.decode(TaskDefinition.self, from: Data(old.utf8)))?.thread, .daily, "加这一项之前的任务：按默认")
    let odd = old.replacingOccurrences(of: "\"utterance\"", with: "\"thread\": \"hourly\", \"utterance\"")
    eq((try? TaskStore.decoder.decode(TaskDefinition.self, from: Data(odd.utf8)))?.thread, .daily, "写了不认识的词：按默认，整条任务照样读得出")
    eq((try? TaskStore.decoder.decode(TaskState.self, from: Data("{\"probeErrors\": 0}".utf8)))?.thread, nil, "旧的运行状态没有这一项")
    var a = plain.def, b = plain.def
    a.thread = .daily; b.thread = .always
    eq(TaskStore.describeChange(a, b, calendar: sh), "结果改成一直接在同一份对话里", "提交信息里写改成了哪一种")
}

section("结果放进哪份对话：带给 Agent 的前情、接进去那一轮开头的那句") {
    func turn(_ user: Bool, _ text: String, _ at: String) -> TaskThreadTurn { TaskThreadTurn(user: user, text: text, date: date(at)) }
    let firing = TaskFiring(taskID: UUID(), reason: .condition(TaskConditionHit(items: ["a"])), queuedAt: date("2026-12-09 10:30"))
    let q2 = UnattendedRun.roundQuestion(firing: firing, started: date("2026-12-09 10:30"), calendar: sh)
    eq(q2, "自动任务又跑了一次（条件命中 · 12月9日 10:30）", "接进去的一轮开头那句")
    check(AICardReplay.notSaidByUser(q2), "这句不算用户开口说的（卡片不因此当成换了话题）")
    check(UnattendedRun.isRoundQuestion(q2) && !UnattendedRun.isRoundQuestion("有人提到我就看看"), "认得出哪句是分隔")
    check(!AICardReplay.notSaidByUser("自动任务怎么又没跑"), "用户自己说的带「自动任务」的话照样算他说的")

    let rec = TaskThreadRecord(turns: [
        turn(true, "有人提到我就看看", "2026-12-09 09:00"),
        turn(false, "有 1 条要你回：甲问周五能不能交初稿\n\n我拟了一份回复草稿。", "2026-12-09 09:01"),
        turn(true, "以后群通知不用告诉我", "2026-12-09 09:20"),
        turn(false, "好，之后群通知不再提。", "2026-12-09 09:20"),
        turn(true, "在卡片「回复草稿」上点了「发送」", "2026-12-09 09:25"),
        turn(false, "发出去了。", "2026-12-09 09:25"),
        turn(true, q2, "2026-12-09 10:30"),
        turn(false, "乙在问排期，草稿在下面。", "2026-12-09 10:31"),
    ], backend: "claude", sessionID: "s2")
    let lines = UnattendedRun.earlierLines(rec, calendar: sh) ?? ""
    let rows = lines.split(separator: "\n").map(String.init)
    eq(rows.count, 6, "任务的原话、「又跑了一次」不占行")
    eq(rows.first, "- 12月9日 09:01 你报过：有 1 条要你回：甲问周五能不能交初稿 我拟了一份回复草稿。", "它报过的：几行并成一行")
    check(rows.contains("- 12月9日 09:20 用户说：「以后群通知不用告诉我」"), "用户在那份对话里说过的话原样带上")
    check(rows.contains("- 12月9日 09:25 在卡片「回复草稿」上点了「发送」"), "卡片上点的按钮照实写，不说成用户说的话")
    eq(rows.last, "- 12月9日 10:31 你报过：乙在问排期，草稿在下面。", "旧的在前、新的在后")
    eq(UnattendedRun.earlierLines(TaskThreadRecord(turns: [turn(true, "有人提到我就看看", "2026-12-09 09:00")], backend: nil, sessionID: nil), calendar: sh),
       nil, "只有任务原话：没有前情可带")

    // 长的：只留最后几句，每句截短，总量有上限，丢了几句写明
    var many = [turn(true, "有人提到我就看看", "2026-12-09 09:00")]
    for i in 0..<30 { many.append(turn(false, "第 \(i) 次：" + String(repeating: "长", count: 900), "2026-12-09 10:00")) }
    let long = UnattendedRun.earlierLines(TaskThreadRecord(turns: many, backend: nil, sessionID: nil), calendar: sh) ?? ""
    let longRows = long.split(separator: "\n").map(String.init)
    check(longRows.first?.hasPrefix("（更早的 ") == true && longRows.first?.hasSuffix(" 句没有列）") == true, "丢掉的写明有几句")
    check(longRows.count - 1 <= UnattendedRun.earlierTurns, "最多留最后几句")
    check(long.count <= UnattendedRun.earlierTotal + 200, "总量有上限")
    check(longRows.last?.contains("第 29 次") == true, "最后一句一定留着")
    check(longRows.dropFirst().allSatisfy { $0.count <= UnattendedRun.earlierAnswer + 40 }, "每句只留开头一段")

    let clock = FakeClock(date("2026-12-09 10:30"))
    let store = makeStore(tmp("thread-prompt"), clock)
    let task = store.add(utterance: "有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .user)!
    let work = store.workDir(task.id)
    let with = UnattendedRun.prompt(task: task, firing: firing, workDir: work, now: date("2026-12-09 10:30"), calendar: sh, earlier: rec)
    check(with.contains("同一份连着的对话") && with.contains("用户说：「以后群通知不用告诉我」"), "接着的一轮：提示语里有之前几轮")
    check(with.contains("报过的不要原样再报一遍") && with.contains("提过的要求") && with.contains("自己再查"), "写明怎么用这些前情")
    check((with.range(of: "同一份连着的对话")?.lowerBound ?? with.endIndex) < (with.range(of: "最后的回答：")?.lowerBound ?? with.startIndex), "前情排在收尾要求前面")
    let without = UnattendedRun.prompt(task: task, firing: firing, workDir: work, now: date("2026-12-09 10:30"), calendar: sh)
    check(!without.contains("同一份连着的对话"), "新开一份的：提示语里没有这一段")
    let only = TaskThreadRecord(turns: [turn(true, "有人提到我就看看", "2026-12-09 09:00")], backend: nil, sessionID: nil)
    check(!UnattendedRun.prompt(task: task, firing: firing, workDir: work, now: date("2026-12-09 10:30"), calendar: sh, earlier: only).contains("同一份连着的对话"),
          "那份对话里没有可带的：也不写这一段")
}

section("结果放进哪份对话：同一天的接在一份里，圆点还是那一个；换新的几种情况") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("thread-run", now: "2026-12-09 09:00")
    let t = env.store.add(utterance: "有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .user)!
    func hit(_ item: String) { env.scheduler.conditionMet(t.id, hit: TaskConditionHit(items: [item])) }
    func show(_ text: String, _ sid: String) -> TaskRunEnd { TaskRunEnd(why: "end_turn", text: text + "\nTAPKITE-RESULT: show", sessionID: sid) }
    var thread: TaskThreadState? { env.store.task(t.id)?.state.thread }

    // 第一次：新开一份，记下之后接着它
    hit("甲 @我")
    eq(env.runner.earlier, nil, "第一次：没有前情")
    env.runner.finish(show("甲问周五能不能交初稿", "s1"))
    eq(env.out.saved.count, 1, "第一次有结果：新开一份对话")
    let c1 = env.out.presented.last
    check(c1 != nil && env.out.presented.count == 1, "放回右上角")
    eq(thread, c1.map { TaskThreadState(conversation: $0, started: date("2026-12-09 09:00"), rounds: 1) }, "记下接着的是这一份")
    eq(env.out.saved.last?.question, "有人提到我就看看", "新开的那份，第一句是任务的原话")

    // 同一天第二次：接进去，不另开
    env.clock.t = date("2026-12-09 10:30")
    hit("乙 @我")
    check(env.runner.earlier?.turns.contains { !$0.user && $0.text.contains("甲问周五") } == true, "第二次开跑时带着第一次报过的")
    env.runner.finish(show("乙在问排期", "s2"))
    eq(env.out.saved.count, 1, "同一天再有结果：不另开一份")
    eq(env.out.appended.count, 1, "追加进原来那份")
    eq(env.out.appended.last?.id, c1, "就是第一次那份")
    eq(env.out.appended.last?.save.question, "自动任务又跑了一次（条件命中 · 12月9日 10:30）", "这一轮开头是「又跑了一次」")
    check(env.out.appended.last?.save.raw.contains("乙在问排期") == true && env.out.appended.last?.save.raw.contains("TAPKITE-RESULT") == false, "回答照常存，标记去掉")
    eq(env.out.presented, [c1, c1].compactMap { $0 }, "右上角还是那一份（再找你一次）")
    eq(thread?.rounds, 2, "多记一轮")
    eq(env.out.forgot, ["s1"], "记录改记这一轮的会话，原来那个在后端删掉")
    eq(c1.flatMap { env.out.threads[$0]?.sessionID }, "s2", "接着问接回的是最新这一轮的会话")
    eq(env.store.runs(for: t.id).first?.conversation, c1, "运行记录里记的也是这一份")
    eq(env.store.task(t.id)?.state.lastConversation, c1, "上次的对话也是它")

    // 没有新情况：不接、不找你，轮数不变
    env.clock.t = date("2026-12-09 11:00")
    hit("丙发了通知")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "没有新情况\nTAPKITE-RESULT: quiet", sessionID: "s3"))
    eq(env.out.appended.count, 1, "没有新情况的一轮不追加")
    eq(env.out.presented.count, 2, "也不找你")
    eq(thread?.rounds, 2, "轮数不变")
    eq(env.out.forgot, ["s1", "s3"], "这一轮的会话照旧删掉")

    // 那份对话开着卡片（空闲）：先让出来，接好在原地重新打开，不另放一次
    env.out.shelf = .open
    env.clock.t = date("2026-12-09 13:00")
    hit("丁 @我")
    env.runner.finish(show("丁要评审意见", "s4"))
    eq(env.out.held.last, c1, "问过那份对话在右上角的情况")
    eq(env.out.reopened, [c1].compactMap { $0 }, "开着的：接好以后在原地重新打开")
    eq(env.out.presented.count, 2, "重新打开的不再另放一次")
    eq(env.out.appended.count, 2, "照样追加进去")
    eq(thread?.rounds, 3, "第三轮")

    // 那份对话正在跑一轮：这次另开一份，之后接着新的
    env.out.shelf = .running
    env.clock.t = date("2026-12-09 14:00")
    hit("戊 @我")
    env.runner.finish(show("戊问会议室", "s5"))
    eq(env.out.saved.count, 2, "正在跑一轮：这次另开一份")
    eq(env.out.appended.count, 2, "不往正忙的那份里塞")
    let c2 = env.out.presented.last
    check(c2 != nil && c2 != c1, "新的那份放回右上角")
    eq(thread, c2.map { TaskThreadState(conversation: $0, started: date("2026-12-09 14:00"), rounds: 1) }, "之后接着新的那份")
    env.out.shelf = .closed
    env.clock.t = date("2026-12-09 15:00")
    hit("己 @我")
    env.runner.finish(show("己催报销", "s6"))
    eq(env.out.appended.last?.id, c2, "下一次接的是新的那份")
    eq(env.out.saved.count, 2, "不再另开")

    // 换过后端的：原来那个会话不为它另起一个服务去删
    if let c2 { env.out.threads[c2]?.backend = "codex" }
    let forgotBefore = env.out.forgot
    env.clock.t = date("2026-12-09 16:00")
    hit("庚 @我")
    env.runner.finish(show("庚问进度", "s7"))
    eq(env.out.forgot, forgotBefore, "原来那个会话是另一个后端的：留着不删")
    eq(c2.flatMap { env.out.threads[$0]?.backend }, "claude", "记录改记现在的后端")

    // 过了一天：换新的
    env.clock.t = date("2026-12-10 09:00")
    hit("辛 @我")
    eq(env.runner.earlier, nil, "第二天：不带昨天那份的前情")
    env.runner.finish(show("辛问周会", "s8"))
    eq(env.out.saved.count, 3, "过了一天：新开一份")
    let c3 = env.out.presented.last
    eq(thread, c3.map { TaskThreadState(conversation: $0, started: date("2026-12-10 09:00"), rounds: 1) }, "接着的换成今天这份")

    // 记录被删了：开跑时就不在 → 新开；开跑后才删 → 收尾时新开
    if let c3 { env.out.threads[c3] = nil }
    env.clock.t = date("2026-12-10 10:00")
    hit("壬 @我")
    eq(env.runner.earlier, nil, "那份记录删了：没有前情")
    env.runner.finish(show("壬问合同", "s9"))
    eq(env.out.saved.count, 4, "记录不在了：新开一份")
    let c4 = env.out.presented.last
    env.clock.t = date("2026-12-10 11:00")
    hit("癸 @我")
    check(env.runner.earlier != nil, "开跑时还在")
    if let c4 { env.out.threads[c4] = nil }
    let appendedBefore = env.out.appended.count
    env.runner.finish(show("癸问发票", "s10"))
    eq(env.out.saved.count, 5, "跑到一半记录被删：收尾时新开一份，结果不丢")
    eq(env.out.appended.count, appendedBefore, "没有追加到不存在的记录里")
    eq(thread?.conversation, env.out.presented.last, "之后接着新开的这份")

    // 手动跑的没跑成（当场放回）：也接在这一份里，带着报错
    env.clock.t = date("2026-12-10 12:00")
    env.scheduler.runNow(t.id)
    env.runner.finish(TaskRunEnd(why: "error：网络不通", text: "查到一半", sessionID: "s11"))
    eq(env.out.appended.count, appendedBefore + 1, "手动跑没跑成：接进同一份")
    check(env.out.appended.last?.save.error?.contains("网络不通") == true, "带着报错")
    eq(env.out.appended.last?.save.question, "自动任务又跑了一次（手动 · 12月10日 12:00）", "写明是手动跑的")

    // 修探针的那一轮：单独一份，不改接着的是哪份
    let before = thread
    let savedBefore = env.out.saved.count
    env.clock.t = date("2026-12-10 13:00")
    env.store.updateState(t.id) { $0.probeErrors = 5 }
    env.scheduler.repairProbe(t.id, error: "探针退出码 1")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "修好了，改了游标的读法", sessionID: "s12"))
    eq(env.out.saved.count, savedBefore + 1, "修探针：单独一份")
    check(env.out.saved.last?.question.hasPrefix("探针坏了，修一下：") == true, "那份的第一句写明是修探针")
    eq(thread, before, "平时接着的那份不变")
    env.store.updateState(t.id) { $0.probeErrors = 0 }

    // 没开对话记录：接不了、也新开不了，只记运行记录；接着的是哪份不动
    env.out.historyOn = false
    env.clock.t = date("2026-12-10 14:00")
    hit("子 @我")
    env.runner.finish(show("子问预算", "s13"))
    eq(env.store.runs(for: t.id).first?.conversation, nil, "没开对话记录：这一轮没有对话")
    check(env.out.forgot.contains("s13"), "会话在后端删掉")
    eq(thread, before, "接着的是哪份不动")
    env.out.historyOn = true

    // 改成每次新开：不接，也不再记
    env.store.edit(t.id, by: .user) { $0.thread = .fresh }
    let s0 = env.out.saved.count, a0 = env.out.appended.count
    env.clock.t = date("2026-12-10 15:00")
    hit("丑 @我")
    eq(env.runner.earlier, nil, "每次新开：不带前情")
    env.runner.finish(show("丑问排班", "s14"))
    env.clock.t = date("2026-12-10 15:30")
    hit("寅 @我")
    env.runner.finish(show("寅问门禁", "s15"))
    eq(env.out.saved.count, s0 + 2, "每次新开：两次两份")
    eq(env.out.appended.count, a0, "不追加")
    eq(thread, before, "不更新接着的是哪份")

    // 一直同一份：隔了很多天也接；接满了换新的
    env.store.edit(t.id, by: .user) { $0.thread = .always }
    env.clock.t = date("2026-12-11 09:00")
    hit("卯 @我")
    env.runner.finish(show("卯问差旅", "s16"))
    let keep = thread?.conversation
    env.clock.t = date("2027-01-20 09:00")
    hit("辰 @我")
    env.runner.finish(show("辰问年会", "s17"))
    eq(env.out.appended.last?.id, keep, "一直同一份：隔了一个多月也接")
    env.store.updateState(t.id) { $0.thread?.rounds = TaskThreadRule.maxRounds }
    let s1 = env.out.saved.count
    env.clock.t = date("2027-01-21 09:00")
    hit("巳 @我")
    env.runner.finish(show("巳问体检", "s18"))
    eq(env.out.saved.count, s1 + 1, "接满了：换一份新的")
    eq(thread?.rounds, 1, "新的那份从第一轮算")
}

section("发回建它的那份对话：存取、菜单里的说法、发不回去时照什么接") {
    let clock = FakeClock(date("2026-12-09 08:00"))
    let dir = tmp("origin-store")
    let store = makeStore(dir, clock)
    let conv = UUID()
    let t = store.add(utterance: "有新的评审意见就接着改", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .user)!
    eq(t.def.origin, nil, "新建的默认没有记着哪份对话")
    eq(t.def.busy, .interject, "默认：那份对话正在忙时插话")
    let edited = store.edit(t.id, by: .agent) { $0.thread = .origin; $0.origin = conv; $0.busy = .wait }
    eq(edited?.def.thread, .origin, "改成发回建它的那份对话")
    let defs = (try? String(contentsOf: store.definitionsURL!, encoding: .utf8)) ?? ""
    check(defs.contains("\"origin\"") && defs.contains(conv.uuidString) && defs.contains("\"busy\"") && defs.contains("wait"), "去向、哪份对话、忙时怎么办都写进 tasks.json")
    let reload = makeStore(dir, clock)
    eq(reload.task(t.id)?.def.thread, .origin, "读回来还是发回那份对话")
    eq(reload.task(t.id)?.def.origin, conv, "哪份对话读得回来")
    eq(reload.task(t.id)?.def.busy, .wait, "忙时等它做完读得回来")
    _ = store.edit(t.id, by: .user) { $0.busy = .interject }
    let defs2 = (try? String(contentsOf: store.definitionsURL!, encoding: .utf8)) ?? ""
    check(!defs2.contains("\"busy\""), "默认的那种（插话）不写进去")
    let old = "{\"id\": \"\(UUID().uuidString)\", \"utterance\": \"旧任务\", \"trigger\": {\"kind\": \"daily\", \"hour\": 9, \"minute\": 0}}"
    let plain = try? TaskStore.decoder.decode(TaskDefinition.self, from: Data(old.utf8))
    check(plain?.origin == nil && plain?.busy == .interject, "加这两项之前的任务：没有那份对话、忙时照默认")
    let odd = old.replacingOccurrences(of: "\"utterance\"", with: "\"origin\": \"不是一个 id\", \"busy\": \"sometimes\", \"utterance\"")
    let bad = try? TaskStore.decoder.decode(TaskDefinition.self, from: Data(odd.utf8))
    check(bad != nil && bad?.origin == nil && bad?.busy == .interject, "写坏了的：当没写，整条任务照样读得出")
    eq(TaskThread.parse("origin"), .origin, "工具里写 origin")
    eq(TaskThread.parse("这份对话"), .origin, "写中文也认")
    eq(TaskBusy.parse("wait"), .wait, "忙时：wait")
    eq(TaskBusy.parse("interject"), .interject, "忙时：interject")
    eq(TaskBusy.parse("whenever"), nil, "不认识的词")
    var a = t.def, b = t.def
    a.thread = .daily; b.thread = .origin; b.origin = conv
    eq(TaskStore.describeChange(a, b, calendar: sh), "结果改成发回建它的那份对话", "提交信息里写改成了发回那份对话")
    a = b; b.busy = .wait
    eq(TaskStore.describeChange(a, b, calendar: sh), "那份对话正在忙时改成等它这一轮做完再发", "只改了忙时怎么办")
    // 发不回去（那份对话记录不在了）时结果另放：照同一天的接在任务自己的一份里
    let own = UUID()
    let state = TaskThreadState(conversation: own, started: date("2026-12-09 09:10"), rounds: 1)
    let hit = TaskFiring.Reason.condition(TaskConditionHit(items: ["a"]))
    eq(TaskThreadRule.target(mode: .origin, state: state, reason: hit, exists: { _ in true }, now: date("2026-12-09 20:00"), calendar: sh), .join(own), "发不回去的那几次：同一天的接在一份里")
    eq(TaskThreadRule.target(mode: .origin, state: state, reason: hit, exists: { _ in true }, now: date("2026-12-10 08:00"), calendar: sh), .fresh(why: "过了一天"), "过了一天换新的")
    eq(TaskThreadRule.target(mode: .origin, state: nil, reason: hit, exists: { _ in true }, now: date("2026-12-09 20:00"), calendar: sh), .fresh(why: nil), "还没有可接的：新开")
}

section("发回建它的那份对话：发过去的那一轮写什么") {
    let conv = UUID()
    var def = TaskDefinition(utterance: "有新意见你就看着改，改完回一句", context: TaskContext(note: "意见写在共享表格第 3 页，名字形如「意见 - 日期」"),
                             trigger: .condition(TaskProbe(script: "probe.sh", interval: 900, filter: "是不是新的问题")),
                             permission: .granted("改完可以直接把说明发给她"), created: date("2026-12-01 10:00"), thread: .origin,
                             summary: "盯着共享表格的意见页，有新意见就改好", origin: conv)
    var task = TapKiteTask(def: def, state: TaskState())
    let hit = TaskFiring(taskID: def.id, reason: .condition(TaskConditionHit(items: ["第 4 条：按钮数字跳两次", "第 5 条：打开没反应"], note: "新增 2 条")), queuedAt: date("2026-12-03 11:00"))
    guard let e = UnattendedRun.originEvent(task: task, firing: hit, now: date("2026-12-03 11:00"), calendar: sh) else { check(false, "条件命中：有一轮要发回去"); return }
    eq(e.question, "自动任务有新情况：盯着共享表格的意见页，有新意见就改好", "对话里看得见的那一行：自动任务有新情况 + 做什么")
    check(AICardReplay.notSaidByUser(e.question), "这一行不算用户开口说的")
    eq(e.busy, .interject, "忙时怎么办照任务的")
    check(e.prompt.hasPrefix("【自动任务 · 发回这份对话】") && e.prompt.contains("不是用户说的话"), "开头说明是自动任务发来的、不是用户说的")
    check(e.prompt.contains("「有新意见你就看着改，改完回一句」") && e.prompt.contains("意见写在共享表格第 3 页"), "原话和建任务时记下的说明")
    check(e.prompt.contains("条件命中") && e.prompt.contains("也过了「是不是新的问题」这一道筛选") && e.prompt.contains("- 第 4 条：按钮数字跳两次") && e.prompt.contains("探针说：新增 2 条"), "探针查到的东西")
    check(e.prompt.contains("用户放行了：改完可以直接把说明发给她") && e.prompt.contains("范围以外的对外动作"), "放行了什么照写")
    check(e.prompt.contains("做完眼前这一步再处理它") && e.prompt.contains("只处理新的和有变化的"), "怎么接：不丢下手上的，对照这份对话里做过的")
    check(!e.prompt.contains(UnattendedRun.marker) && !e.prompt.contains("【定时任务】") && !e.prompt.contains("work 目录"), "不要后台那一套：没有 TAPKITE-RESULT，也不提 work 目录")

    def.permission = .readOnly
    def.busy = .wait
    def.summary = nil
    def.trigger = .daily(hour: 9, minute: 0)
    task = TapKiteTask(def: def, state: TaskState())
    let due = TaskFiring(taskID: def.id, reason: .schedule(due: date("2026-12-04 09:00")), queuedAt: date("2026-12-04 09:00"))
    let e2 = UnattendedRun.originEvent(task: task, firing: due, now: date("2026-12-04 09:00"), calendar: sh)
    eq(e2?.question, "自动任务到点了：有新意见你就看着改，改完回一句", "按时间的：到点了；没写概要用原话")
    check(e2.map { AICardReplay.notSaidByUser($0.question) } == true, "这一行也不算用户说的")
    eq(e2?.busy, .wait, "等它做完的照任务的")
    check(e2?.prompt.contains("12月4日 09:00 到点触发") == true && e2?.prompt.contains("没有另外放行什么") == true && e2?.prompt.contains("写成卡片等用户点") == true, "到点触发、没放行的写法")
    let manual = TaskFiring(taskID: def.id, reason: .manual, queuedAt: date("2026-12-04 10:00"))
    check(UnattendedRun.originEvent(task: task, firing: manual, now: date("2026-12-04 10:00"), calendar: sh)?.prompt.contains("用户手动让它现在") == true, "手动跑的照实写")

    // 不发回去的几种：修探针 / 修任务的那一轮、去向不是这种、没记着是哪份对话
    for r in [TaskFiring.Reason.repairProbe(error: "退出码 2"), .repairTask] {
        check(UnattendedRun.originEvent(task: task, firing: TaskFiring(taskID: def.id, reason: r, queuedAt: date("2026-12-04 10:00")), now: date("2026-12-04 10:00"), calendar: sh) == nil,
              "修探针 / 修任务的那一轮不发回去（照旧单独一份）")
    }
    var other = def
    other.thread = .daily
    check(UnattendedRun.originEvent(task: TapKiteTask(def: other, state: TaskState()), firing: due, now: date("2026-12-04 09:00"), calendar: sh) == nil, "去向是任务自己的对话：不发回去")
    other = def
    other.origin = nil
    check(UnattendedRun.originEvent(task: TapKiteTask(def: other, state: TaskState()), firing: due, now: date("2026-12-04 09:00"), calendar: sh) == nil, "没记着是哪份对话：不发回去")
    let retry = TaskFiring(taskID: def.id, reason: .retry(hit: TaskConditionHit(items: ["第 6 条"])), queuedAt: date("2026-12-04 10:00"))
    check(UnattendedRun.originEvent(task: task, firing: retry, now: date("2026-12-04 10:00"), calendar: sh)?.prompt.contains("- 第 6 条") == true, "重试的那一次：带着没处理成的条目再发一次")
}

section("发回建它的那份对话：发回去了不开后台会话，只记一行；发不回去照常在后台跑") {
    busy = false; autoRunOn = true
    let env = makeConcludeEnv("origin-run", now: "2026-12-09 09:00")
    let conv = UUID()
    var sent: [(id: UUID, event: TaskOriginEvent)] = []
    var answer = TaskOriginDelivery.round
    env.runner.unattended.deliver = { id, e in sent.append((id, e)); return answer }
    var notices: [String] = []
    env.runner.unattended.notify = { notices.append($0) }
    let t = env.store.add(utterance: "有新的评审意见就接着改", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .user)!
    _ = env.store.edit(t.id, by: .agent) { $0.thread = .origin; $0.origin = conv; $0.summary = "有新的评审意见就接着改" }
    func hit(_ item: String) { env.scheduler.conditionMet(t.id, hit: TaskConditionHit(items: [item])) }
    var last: TaskRunRecord? { env.store.runs(for: t.id).first }

    hit("第 1 条")
    eq(sent.count, 1, "条件命中：发回那份对话")
    eq(sent.last?.id, conv, "发给建它的那一份")
    check(sent.last?.event.prompt.contains("- 第 1 条") == true, "带着探针查到的")
    check(!env.runner.waiting && !env.scheduler.isRunning, "不开后台会话：当场就交回了")
    eq(last?.summary, "发回建它的那份对话了，它开了新的一轮接着办", "运行记录里记一行")
    eq(last?.outcome, .result, "算有结果")
    eq(last?.conversation, conv, "记的对话就是那一份（任务页能点开）")
    eq(last?.stopReason, "delivered", "怎么结束的：发回去了")
    eq(env.store.task(t.id)?.state.lastConversation, conv, "上次的对话是它")
    check(env.out.saved.isEmpty && env.out.presented.isEmpty && env.out.appended.isEmpty && env.out.forgot.isEmpty, "不另存一份对话、不另放回右上角")
    eq(env.store.task(t.id)?.state.thread, nil, "不记「任务自己接着的那份」")

    for (how, line) in [(TaskOriginDelivery.interjected, "发回建它的那份对话了：它正在跑，插话带进去了"),
                        (.queued, "发回建它的那份对话：它正在跑，等这一轮做完就发"), (.reopened, "发回建它的那份对话了：重新打开了它，接着办")] {
        answer = how
        env.clock.t = env.clock.t.addingTimeInterval(600)
        hit("又一条")
        eq(last?.summary, line, "运行记录里照实写怎么发的：\(how)")
        check(!env.runner.waiting, "都不开后台会话")
    }
    eq(sent.count, 4, "每次命中都发回去")
    check(notices.isEmpty, "发得回去的不另外通知")

    // 发不回去：这一次照常开后台会话跑，结果放回右上角；右上角说一声
    answer = .refused("那份对话的记录已经不在了")
    env.clock.t = env.clock.t.addingTimeInterval(600)
    hit("第 5 条")
    check(env.runner.waiting, "发不回去：照常开后台会话")
    check(notices.count == 1 && notices[0].contains("发不回建它的那份对话") && notices[0].contains("记录已经不在了"), "右上角说一声为什么")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "第 5 条看过了，要你定\nTAPKITE-RESULT: show", sessionID: "s1"))
    eq(env.out.saved.count, 1, "结果另存一份对话")
    check(env.out.presented.count == 1 && last?.conversation == env.out.presented.last && last?.conversation != conv, "放回右上角的是新的那份")
    eq(env.store.task(t.id)?.state.thread?.conversation, env.out.presented.last, "之后发不回去的接着这一份（同一天）")
    answer = .round
    env.clock.t = env.clock.t.addingTimeInterval(600)
    hit("第 6 条")
    check(!env.runner.waiting && last?.conversation == conv, "那份对话又接得上了：照旧发回去")

    // 只等一次的：发回去就算等到了，停用
    let once = env.store.add(utterance: "构建跑完了接着发版", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)), by: .user)!
    _ = env.store.edit(once.id, by: .agent) { $0.thread = .origin; $0.origin = conv }
    env.scheduler.conditionMet(once.id, hit: TaskConditionHit(items: ["构建成功"]))
    eq(env.store.task(once.id)?.def.enabled, false, "只等一次的：发回去就停用")

    // 修探针的那一轮不发回去
    let n = sent.count
    env.store.updateState(t.id) { $0.probeErrors = 3 }
    env.scheduler.repairProbe(t.id, error: "退出码 2")
    check(sent.count == n && env.runner.waiting, "修探针的那一轮照旧在后台单独跑")
    env.runner.finish(TaskRunEnd(why: "end_turn", text: "修好了\nTAPKITE-RESULT: show", sessionID: "s2"))
}

section("摘要取最后的回答：过程里先说的话不当结论") {
    eq(UnattendedRun.answer("先看一下私聊里发过什么。\n\n新增 2 条，1 条改好了。", after: "先看一下私聊里发过什么。"), "新增 2 条，1 条改好了。", "最后一次工具调用之后写的那一段")
    eq(UnattendedRun.answer("直接回答，没用工具", after: ""), nil, "没用过工具：整段都算")
    eq(UnattendedRun.answer("先看一下。", after: "先看一下。"), nil, "工具之后没再写字：整段都算")
    eq(UnattendedRun.answer("换了说法", after: "先看一下。"), nil, "前后对不上：整段都算")
    let t = TapKiteTask(def: TaskDefinition(utterance: "看看意见页", trigger: .daily(hour: 9, minute: 0), created: date("2026-12-01 10:00")), state: TaskState())
    let firing = TaskFiring(taskID: t.id, reason: .schedule(due: date("2026-12-03 09:00")), queuedAt: date("2026-12-03 09:00"))
    let text = "先看和她的私聊里发过哪些说明，避免重复。\n\n再确认封面换了图。\n\n**新加了 2 条，1 条已改好还没发**\n\n细节……\nTAPKITE-RESULT: show"
    var end = TaskRunEnd(why: "end_turn", text: text, sessionID: "s1")
    eq(UnattendedRun.decide(task: t, firing: firing, end: end, timeout: 1200, calendar: sh).summary, "先看和她的私聊里发过哪些说明，避免重复。", "不知道哪一段是最后的回答时：照旧取第一句")
    end.answer = UnattendedRun.answer(text, after: "先看和她的私聊里发过哪些说明，避免重复。\n\n再确认封面换了图。")
    let d = UnattendedRun.decide(task: t, firing: firing, end: end, timeout: 1200, calendar: sh)
    eq(d.summary, "新加了 2 条，1 条已改好还没发", "知道的时候：取最后那段的第一句")
    check(d.raw.contains("先看和她的私聊") && d.raw.contains("细节……") && !d.raw.contains("TAPKITE-RESULT"), "存下来的回答还是整段")
    end.answer = "TAPKITE-RESULT: show"
    eq(UnattendedRun.decide(task: t, firing: firing, end: end, timeout: 1200, calendar: sh).summary, "先看和她的私聊里发过哪些说明，避免重复。", "最后那段只有标记：照旧取第一句")
}

try? FileManager.default.removeItem(at: tmpRoot)
section("探针的环境变量；卡片里的内容不当执行标记") {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sample")
    let state = dir.appendingPathComponent("trial")
    let id = UUID()
    let env = ShellProbeRunner.environment(directory: dir, taskID: id, state: state)
    for (key, value) in ["DIR": dir.path, "STATE": state.path, "ID": id.uuidString] {
        eq(env["TAPKITE_TASK_" + key], value, "新变量 \(key)")
    }
    eq(UnattendedRun.parseVerdict("```tapkite\nTAPKITE-RESULT: quiet\n```").verdict, .missing, "不把卡片内容当标记")
}

print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
