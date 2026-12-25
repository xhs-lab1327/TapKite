// TaskWatchTests — 条件任务的监视器（TaskWatcher）：按间隔跑、不叠着跑、启动错开、睡醒不补一串、命中 → 筛选通过 / 不通过 / 出错 / 没回来、
// 已在排队时并进去不再排、在跑时不探、连续出错后退避并告诉用户（只告诉一次）、成功一次清零、脚本改过马上再探、重启后接着退避、
// 停用和删除后不再跑、探针回不来到点放手；筛选的提示词和解析、探针坏了的那张卡
// ⚠️ 探针、筛选、无人值守都是假的：不跑脚本、不调模型、不开 Agent 会话、不写对话记录、不碰 ~/tapkite/tasks（清单建在临时目录里）、不弹窗口，
//   可以随时跑。时间用假时钟，手动 tick。需要本机有 git 的那一段没有 git 就跳过
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
//     Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift \
//     Sources/History.swift Sources/TaskStore.swift Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift \
//     Sources/TaskRecovery.swift Sources/TaskWatcher.swift Tests/TaskWatchTests/main.swift -o build/task-watch-tests && ./build/task-watch-tests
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

var sh: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.calendar = sh
    f.timeZone = sh.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

let t0 = date("2026-12-03 10:00")

final class FakeClock {
    var t: Date
    init(_ t: Date) { self.t = t }
    var task: TaskClock { TaskClock(now: { [unowned self] in self.t }, calendar: sh) }
}

let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-watch-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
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

/// 跑一下主线程的队列（调度器同步监视器放在下一拍；探针、筛选的放手时限也在主线程上）
func pump(_ s: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

final class FakeRunner: TaskRunner {
    var calls: [(task: TapKiteTask, firing: TaskFiring)] = []
    private var pending: [(TapKiteTask, TaskFiring, (TaskRunRecord) -> Void)] = []
    let clock: FakeClock
    init(_ clock: FakeClock) { self.clock = clock }

    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void) {
        calls.append((task, firing))
        pending.append((task, firing, completion))
    }
    func cancel() {}
    var waiting: Int { pending.count }

    func complete() {
        guard !pending.isEmpty else { return }
        let (t, f, c) = pending.removeFirst()
        c(TaskRunRecord(taskID: t.id, started: clock.t, duration: 12, ok: true, summary: "没有新情况",
                        reason: f.reasonWord(at: clock.t), stopReason: "end_turn", conversation: nil))
    }

    var lastHit: TaskConditionHit? {
        if case .condition(let h)? = calls.last?.firing.reason { return h }
        return nil
    }
}

/// 假探针：按顺序给出排好的结果（用完了给 miss）；immediate = false 时先挂着，等 finish
final class FakeProber: TaskProbeRunning {
    var calls: [UUID] = []
    var outcomes: [UUID: [TaskProbeOutcome]] = [:]
    var immediate = true
    private var pending: [(UUID, (TaskProbeOutcome) -> Void)] = []

    func run(_ task: TapKiteTask, store: TaskStore, completion: @escaping (TaskProbeOutcome) -> Void) {
        calls.append(task.id)
        if immediate { completion(next(task.id)) } else { pending.append((task.id, completion)) }
    }
    func next(_ id: UUID) -> TaskProbeOutcome {
        guard var list = outcomes[id], !list.isEmpty else { return .miss(note: nil) }
        let o = list.removeFirst()
        outcomes[id] = list
        return o
    }
    func finish(_ outcome: TaskProbeOutcome) {
        guard !pending.isEmpty else { return }
        pending.removeFirst().1(outcome)
    }
    func count(_ id: UUID) -> Int { calls.filter { $0 == id }.count }
    var waiting: Int { pending.count }
}

/// 假筛选：按 verdict 回；hold = true 时不回
final class FakeFilter: TaskHitFiltering {
    var calls: [(criterion: String, items: [String], note: String?)] = []
    var verdict: ([String]) -> TaskFilterVerdict = { .pass(items: $0, why: nil) }
    var hold = false

    func judge(criterion: String, items: [String], note: String?, task: TapKiteTask, completion: @escaping (TaskFilterVerdict) -> Void) {
        calls.append((criterion, items, note))
        if !hold { completion(verdict(items)) }
    }
}

var busy = false

final class Env {
    let clock: FakeClock
    let store: TaskStore
    let runner: FakeRunner
    let scheduler: TaskScheduler
    let prober = FakeProber()
    let filter = FakeFilter()
    let watcher: TaskWatcher
    var notices: [(task: UUID, raw: String)] = []
    var presented: [UUID] = []

    init(store: TaskStore, clock: FakeClock) {
        self.clock = clock
        self.store = store
        runner = FakeRunner(clock)
        scheduler = TaskScheduler(store: store, runner: runner)
        scheduler.isBusy = { busy }
        scheduler.idleSeconds = { 0 }
        watcher = TaskWatcher(store: store, prober: prober, filter: filter, autoTick: false)
        let s = scheduler
        watcher.isRunning = { s.current?.taskID == $0 }
        watcher.saveNotice = { [unowned self] t, raw in self.notices.append((t.id, raw)); return UUID() }
        watcher.present = { [unowned self] in self.presented.append($0) }
    }

    /// 和 main.swift 一样：清单读好了再把监视器交给调度器
    func attach() { scheduler.watcher = watcher }

    func at(_ s: TimeInterval) { clock.t = t0.addingTimeInterval(s) }
    func tick(_ s: TimeInterval) { at(s); watcher.tick() }
    func next(_ id: UUID) -> TimeInterval? { watcher.nextProbe(id).map { $0.timeIntervalSince(t0) } }

    @discardableResult
    func cond(_ said: String, interval: Int = 300, filter: String? = nil, id: UUID = UUID()) -> TapKiteTask {
        store.add(TaskDefinition(id: id, utterance: said, trigger: .condition(TaskProbe(script: "probe.sh", interval: interval, filter: filter)),
                                 created: clock.t), by: .agent)!
    }
}

func makeEnv(_ name: String, git: Bool = false) -> Env {
    let clock = FakeClock(t0)
    return Env(store: makeStore(tmp(name), clock, git: git), clock: clock)
}

// MARK: - 探针循环

section("按间隔跑；启动时错开") {
    busy = false
    let env = makeEnv("interval")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 300)
    let b = env.cond("下载文件夹多了安装包就提醒我", interval: 300)
    let c = env.cond("仓库有新的发布就看看", interval: 600)
    let timed = env.store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    env.attach()
    eq(env.watcher.watchedIDs, [a.id, b.id, c.id], "三条条件任务都盯着，按时间的不归它管")
    check(env.watcher.nextProbe(timed.id) == nil, "按时间的没有探针")
    eq([a, b, c].compactMap { env.next($0.id) }.sorted(), [30, 38, 46], "启动时：先等 30 秒，一条一条隔 8 秒，不在同一秒一起跑")
    env.tick(29)
    eq(env.prober.calls.count, 0, "还没到：不探")
    env.tick(30)
    eq(env.prober.calls.count, 1, "第一个槽：探一条")
    env.tick(37)
    eq(env.prober.calls.count, 1, "下一个槽还没到")
    env.tick(38); env.tick(46)
    eq(Set(env.prober.calls), [a.id, b.id, c.id], "三条各探一次")
    let slots = Dictionary(uniqueKeysWithValues: zip(env.prober.calls, [30.0, 38, 46]))
    for t in [a, b, c] {
        eq(env.next(t.id), slots[t.id]! + Double(t.def.trigger.probe!.interval), "下一次 = 这次开始 + 间隔（\(t.def.utterance)）")
    }
    check(env.store.task(a.id)?.state.lastProbe != nil, "结果记进了运行状态")
    // 之后每 10 秒看一眼，看到 1300 秒：5 分钟的各 5 次，10 分钟的 3 次
    env.prober.calls.removeAll()
    var s: TimeInterval = 50
    while s <= 1300 { env.tick(s); s += 10 }
    eq(env.prober.count(a.id), 4, "每 5 分钟（30 秒以后到 1300 秒）：再探 4 次")
    eq(env.prober.count(b.id), 4, "每 5 分钟：再探 4 次")
    eq(env.prober.count(c.id), 2, "每 10 分钟：再探 2 次")
    eq(env.store.runs().count, 0, "没命中：不跑、没有运行记录")
}

section("运行中新建、改了探针、重新启用：很快探第一次") {
    busy = false
    let env = makeEnv("fresh")
    env.attach()
    env.at(600)
    let a = env.cond("下载文件夹多了安装包就提醒我", interval: 300)
    pump()
    eq(env.next(a.id), 605, "过了启动那一阵新建的：5 秒后探第一次（刚写好的探针马上见分晓）")
    env.tick(605)
    eq(env.prober.count(a.id), 1, "探了")
    env.at(700)
    env.store.edit(a.id, by: .user) { $0.trigger = .condition(TaskProbe(script: "probe.sh", interval: 900)) }
    pump()
    eq(env.next(a.id), 705, "改了间隔：按新的定义重新开始")
    env.tick(705)
    eq(env.next(a.id), 705 + 900, "之后按新间隔")
    env.at(800)
    env.store.setEnabled(a.id, false, by: .user)
    pump()
    check(!env.watcher.watchedIDs.contains(a.id), "停用：不盯了")
    env.at(5000)
    env.store.setEnabled(a.id, true, by: .user)
    pump()
    eq(env.next(a.id), 5005, "重新启用：5 秒后探")
}

section("不叠着跑：上一次没回来不另起；跑得比间隔还久的歇一下") {
    busy = false
    let env = makeEnv("overlap")
    let a = env.cond("仓库有新的发布就看看", interval: 60)
    env.attach()
    env.prober.immediate = false
    env.tick(30)
    eq(env.prober.calls.count, 1, "到点：探")
    check(env.watcher.isProbing(a.id), "在路上")
    env.tick(95); env.tick(200)
    eq(env.prober.calls.count, 1, "上一次还没回来：到点了也不另起一次")
    env.prober.finish(.miss(note: "没有新的"))
    check(!env.watcher.isProbing(a.id), "回来了")
    eq(env.next(a.id), 205, "比间隔还久才回来：歇 5 秒再探，不首尾相接")
    env.tick(205)
    eq(env.prober.calls.count, 2, "接着探")
    env.at(212)
    env.prober.finish(.miss(note: nil))
    eq(env.next(a.id), 265, "正常的：间隔按开始的时刻算（205 + 60）")
}

section("睡醒不补一串") {
    busy = false
    let env = makeEnv("wake")
    let ids = ["讨论区有人提到我就帮我看看", "下载文件夹多了安装包就提醒我", "仓库有新的发布就看看"].map { env.cond($0, interval: 60).id }
    env.attach()
    env.tick(30); env.tick(38); env.tick(46)
    eq(env.prober.calls.count, 3, "睡前各探一次")
    // 合上盖子睡了 8 小时：错过了每条 480 次
    let woke: TimeInterval = 8 * 3600 + 50
    env.at(woke)
    env.watcher.didWake()
    env.watcher.tick()
    eq(env.prober.calls.count, 3, "刚醒：先等网络，一条都不马上跑")
    eq(ids.compactMap { env.next($0) }.sorted(), [woke + 20, woke + 28, woke + 36], "20 秒后开始，一条一条隔 8 秒")
    env.tick(woke + 20)
    eq(env.prober.calls.count, 4, "一条")
    env.tick(woke + 28); env.tick(woke + 36)
    eq(env.prober.calls.count, 6, "三条各补一次")
    for id in ids { eq(env.prober.count(id), 2, "错过的 480 次只补这一次") }
    env.tick(woke + 50)
    eq(env.prober.calls.count, 6, "补完不再接着补")
    for id in ids { check((env.next(id) ?? 0) >= woke + 80, "下一次从补的那次往后算") }
    // 没收到睡醒通知、隔很久才看一眼（主线程卡住）：每条也只探一次
    env.tick(woke + 5 * 3600)
    eq(env.prober.calls.count, 9, "隔了 5 小时才看一眼：每条一次，不是一串")
}

// MARK: - 命中与筛选

section("命中：没带筛选标准的直接交给调度器，带上命中的条目") {
    busy = false
    let env = makeEnv("hit-plain")
    let a = env.cond("下载文件夹多了安装包就提醒我", interval: 60)
    env.attach()
    env.prober.outcomes[a.id] = [.hit(items: ["setup-2.0.pkg"], note: "1 个新安装包")]
    env.tick(30)
    eq(env.filter.calls.count, 0, "没带标准：不筛")
    eq(env.runner.calls.count, 1, "交给调度器、跑了")
    eq(env.runner.lastHit, TaskConditionHit(items: ["setup-2.0.pkg"], note: "1 个新安装包"), "命中的条目带过去")
    eq(env.runner.calls.first?.firing.reasonWord(at: env.clock.t), "条件命中", "运行记录里叫「条件命中」")
}

section("筛选通过：只把值得处理的那几条交下去") {
    busy = false
    let env = makeEnv("hit-pass")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60, filter: "是不是在问我问题")
    env.attach()
    let items = ["#21 请问部署脚本怎么用", "#22 已修复，谢谢", "#23 能帮忙看下这个报错吗"]
    env.prober.outcomes[a.id] = [.hit(items: items, note: "3 条新回复")]
    env.filter.verdict = { _ in .pass(items: [items[0], items[2]], why: "两条在问") }
    env.tick(30)
    eq(env.filter.calls.count, 1, "筛了一次")
    eq(env.filter.calls.first?.criterion, "是不是在问我问题", "交给它的是那句标准")
    eq(env.filter.calls.first?.items, items, "和命中的全部条目")
    eq(env.filter.calls.first?.note, "3 条新回复", "和探针的说明")
    eq(env.runner.lastHit, TaskConditionHit(items: [items[0], items[2]], note: "3 条新回复"), "只交值得处理的两条")
    eq(env.runner.lastHit?.unfiltered, nil, "筛过了")
    let p = UnattendedRun.prompt(task: env.store.task(a.id)!, firing: env.runner.calls[0].firing, workDir: env.store.workDir(a.id), now: env.clock.t, calendar: sh)
    check(p.contains("也过了「是不是在问我问题」这一道筛选") && p.contains("- #21 请问部署脚本怎么用\n- #23 能帮忙看下这个报错吗"), "无人值守的提示语：过了筛选、是哪几条")
}

section("筛选不通过：到此为止，不跑") {
    busy = false
    let env = makeEnv("hit-reject")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60, filter: "是不是在问我问题")
    env.attach()
    env.prober.outcomes[a.id] = [.hit(items: ["#22 已修复，谢谢"], note: nil)]
    env.filter.verdict = { _ in .reject(why: "只是道谢") }
    env.tick(30)
    eq(env.filter.calls.count, 1, "筛了")
    eq(env.runner.calls.count, 0, "不值得处理：不排队、不跑")
    check(env.scheduler.queue.isEmpty, "队里也没有")
    check(!env.watcher.isProbing(a.id), "这一轮结束了")
    eq(env.next(a.id), 90, "下一次照常按间隔")
    eq(env.store.task(a.id)?.state.probeErrors, 0, "探针本身没出错")
}

section("筛选出错：当作通过，全部交下去并注明没筛成，Agent 自己补上这一道") {
    busy = false
    let env = makeEnv("hit-filter-error")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60, filter: "是不是在问我问题")
    env.attach()
    let items = ["#21 请问部署脚本怎么用", "#22 已修复，谢谢"]
    env.prober.outcomes[a.id] = [.hit(items: items, note: "2 条新回复")]
    env.filter.verdict = { _ in .failed("Claude Code 没登录") }
    env.tick(30)
    eq(env.runner.calls.count, 1, "模型调用失败：照样交下去（宁可多叫一次，不漏）")
    eq(env.runner.lastHit?.items, items, "全部条目")
    eq(env.runner.lastHit?.unfiltered, "Claude Code 没登录", "注明没筛成、为什么")
    let p = UnattendedRun.prompt(task: env.store.task(a.id)!, firing: env.runner.calls[0].firing, workDir: env.store.workDir(a.id), now: env.clock.t, calendar: sh)
    check(p.contains("这次没筛成（Claude Code 没登录）") && p.contains("先按这句标准自己判断一遍") && p.contains("没有新情况"), "提示语让 Agent 先自己按标准判断")
    check(!p.contains("也过了「"), "不说过了筛选")
}

section("筛选一直不回来：到点放手，当作没判成") {
    busy = false
    let env = makeEnv("hit-filter-hang")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60, filter: "是不是在问我问题")
    env.attach()
    env.watcher.filterDeadline = 0.05
    env.filter.hold = true
    env.prober.outcomes[a.id] = [.hit(items: ["#21 请问部署脚本怎么用"], note: nil)]
    env.tick(30)
    eq(env.filter.calls.count, 1, "交给筛选了")
    check(env.watcher.isProbing(a.id), "等着它")
    env.tick(95)
    eq(env.prober.calls.count, 1, "筛选还没回来：下一轮也不开（不叠着跑）")
    pump(0.2)
    eq(env.runner.calls.count, 1, "到点放手：当作没判成，交下去")
    check(env.runner.lastHit?.unfiltered?.contains("没回来") == true, "注明没回来：\(env.runner.lastHit?.unfiltered ?? "nil")")
    check(!env.watcher.isProbing(a.id), "这一轮结束了")
}

section("命中但探针什么都没写：没东西可筛，直接交") {
    busy = false
    let env = makeEnv("hit-empty")
    let a = env.cond("有新文件就看看", interval: 60, filter: "是不是安装包")
    env.attach()
    env.prober.outcomes[a.id] = [.hit(items: [], note: nil)]
    env.tick(30)
    eq(env.filter.calls.count, 0, "不调模型")
    eq(env.runner.calls.count, 1, "交下去")
}

// MARK: - 重复命中

section("已在排队：新的命中并进排着的那一次，不再排一次") {
    busy = true   // 有对话在跑：调度器排着等
    let env = makeEnv("dup-queued")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60)
    env.attach()
    env.prober.outcomes[a.id] = [.hit(items: ["#21"], note: "1 条"), .hit(items: ["#22", "#21"], note: "2 条")]
    env.tick(30)
    eq(env.runner.calls.count, 0, "有对话在跑：不抢")
    eq(env.scheduler.queue.count, 1, "排着")
    env.tick(90)
    eq(env.prober.calls.count, 2, "排着的时候照常探（命中的能并进去，一次跑完）")
    eq(env.scheduler.queue.count, 1, "又命中：不再排一次")
    eq(env.scheduler.queue.first?.reason, .condition(TaskConditionHit(items: ["#21", "#22"], note: "2 条")), "条目按先后并起来、去掉重复，说明用新的")
    busy = false
    env.scheduler.tick()
    eq(env.runner.calls.count, 1, "对话结束：跑一次")
    eq(env.runner.lastHit?.items, ["#21", "#22"], "带上两次命中的全部条目")
}

section("在跑时不探；探的时候还没跑、命中时已经在跑的，留到跑完后一起交") {
    busy = false
    let env = makeEnv("dup-running")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60)
    env.attach()
    env.prober.outcomes[a.id] = [.hit(items: ["#21"], note: nil), .hit(items: ["#22"], note: nil)]
    env.tick(30)
    eq(env.runner.calls.count, 1, "命中：跑起来了")
    env.tick(90)
    eq(env.prober.calls.count, 1, "它正在跑：这一轮不探（游标不动，新东西留在源头）")
    eq(env.next(a.id), 150, "过一个间隔再看")
    env.runner.complete()
    env.tick(150)
    eq(env.prober.calls.count, 2, "跑完了：接着探")
    eq(env.runner.calls.count, 2, "新的命中：再跑一次")
    eq(env.runner.lastHit?.items, ["#22"], "这次的条目")
    env.runner.complete()
    // 探的时候还没在跑，探针回来时已经在跑了（用户刚点了「现在跑一次」）
    env.prober.immediate = false
    env.tick(210)
    env.scheduler.runNow(a.id)
    eq(env.runner.calls.count, 3, "手动跑起来了")
    env.prober.finish(.hit(items: ["#23"], note: "1 条"))
    eq(env.runner.calls.count, 3, "跑着时命中：不另跑")
    check(env.scheduler.queue.isEmpty, "也不排队")
    env.runner.complete()
    env.prober.immediate = true
    env.tick(270)
    eq(env.runner.calls.count, 4, "跑完后的下一轮：留着的交下去（这一轮没有新的也交）")
    eq(env.runner.lastHit, TaskConditionHit(items: ["#23"], note: "1 条"), "留着的条目")
    env.runner.complete()
    env.prober.immediate = false
    env.tick(330)
    env.scheduler.runNow(a.id)
    env.prober.finish(.hit(items: ["#24"], note: nil))
    env.runner.complete()
    env.prober.outcomes[a.id] = [.hit(items: ["#25"], note: nil)]
    env.prober.immediate = true
    env.tick(390)
    eq(env.runner.lastHit?.items, ["#24", "#25"], "下一轮也命中：留着的和新的并成一次")
}

// MARK: - 探针坏了

section("连续出错：退避、第 3 次告诉用户（只一次）、成功一次清零") {
    busy = false
    let env = makeEnv("broken")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 300)
    env.attach()
    let err = TaskProbeOutcome.failed("退出码 6：curl: (6) Could not resolve host: forum.example.org")
    env.prober.outcomes[a.id] = Array(repeating: err, count: 4)
    env.tick(30)
    eq(env.store.task(a.id)?.state.probeErrors, 1, "出错一次")
    eq(env.next(a.id), 30 + 600, "退避：隔 2 倍间隔")
    env.tick(330)
    eq(env.prober.calls.count, 1, "到了原来的间隔也不探（不猛跑）")
    env.tick(630)
    eq(env.store.task(a.id)?.state.probeErrors, 2, "第二次")
    eq(env.next(a.id), 630 + 1200, "4 倍")
    eq(env.notices.count, 0, "还没到 3 次：不打扰用户")
    check(env.store.task(a.id)?.state.probeBroken == false, "还不算坏")
    env.tick(1830)
    eq(env.store.task(a.id)?.state.probeErrors, 3, "第三次")
    check(env.store.task(a.id)?.state.probeBroken == true, "标成坏了（要处理）")
    eq(env.next(a.id), 1830 + 2400, "停止按间隔空转：8 倍")
    eq(env.notices.count, 1, "告诉用户：存了一份对话记录")
    eq(env.presented.count, 1, "放回右上角")
    check(env.notices.first?.raw.contains("最后一次的报错：退出码 6：curl: (6) Could not resolve host") == true, "写了最后的报错")
    let run = env.store.runs(for: a.id).first
    eq(run?.reason, "探针出错", "运行记录里记一行")
    eq(run?.ok, false, "没成")
    check(run?.summary.hasPrefix("探针连续 3 次出错") == true, "摘要：\(run?.summary ?? "nil")")
    eq(run?.conversation, env.presented.first, "运行记录指向那份对话记录")
    eq(env.runner.calls.count, 0, "探针坏了不会触发任务本身")
    eq(env.watcher.nextWake, env.clock.t.addingTimeInterval(60), "坏着的：每分钟醒来看一眼脚本改没改")
    env.tick(4230)
    eq(env.store.task(a.id)?.state.probeErrors, 4, "第四次")
    eq(env.next(a.id), 4230 + 4800, "16 倍")
    eq(env.notices.count, 1, "接着出错：不再告诉一遍")
    // 好了一次：清零，回到原来的间隔
    env.prober.outcomes[a.id] = [.miss(note: "没有新的")]
    env.tick(9030)
    eq(env.store.task(a.id)?.state.probeErrors, 0, "成功一次清零")
    check(env.store.task(a.id)?.state.probeBroken == false, "不再算坏")
    eq(env.next(a.id), 9030 + 300, "回到原来的间隔")
    // 又坏了：再告诉一次
    env.prober.outcomes[a.id] = Array(repeating: err, count: 3)
    env.tick(9330); env.tick(9330 + 600); env.tick(9330 + 600 + 1200)
    eq(env.store.task(a.id)?.state.probeErrors, 3, "又连续 3 次")
    eq(env.notices.count, 2, "恢复后又坏了：再告诉一次")
    // 退避的上限
    eq(env.watcher.backoff(10, TaskProbe(script: "p.sh", interval: 300)), 6 * 3600, "最多隔 6 小时")
    eq(env.watcher.backoff(3, TaskProbe(script: "p.sh", interval: 7200)), 6 * 3600, "2 小时一次的：8 倍超了，按 6 小时")
    eq(env.watcher.backoff(1, TaskProbe(script: "p.sh", interval: 86400)), 86400, "间隔本来就比上限长的：按间隔")
}

section("自动修探针：第 3 次出错排一轮无人值守的修探针，修的时候不探；一段时间内只自动修一次") {
    busy = false
    let env = makeEnv("auto-repair")
    let s = env.scheduler
    env.watcher.requestRepair = { s.repairProbe($0, error: $1) }
    env.watcher.repairCooldown = 3 * 3600
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 300)
    env.attach()
    let err = TaskProbeOutcome.failed("退出码 22：HTTP 401")
    env.prober.outcomes[a.id] = Array(repeating: err, count: 3)
    env.tick(30); env.tick(630); env.tick(1830)
    eq(env.notices.count, 0, "接上了自动修：不另外发「坏了」的卡（修的那一轮的结果就是）")
    eq(env.runner.calls.count, 1, "排了一轮、跑起来了")
    eq(env.runner.calls.first?.firing.reason, .repairProbe(error: "退出码 22：HTTP 401"), "修探针，带上最后的报错")
    eq(env.runner.calls.first?.firing.reasonWord(at: env.clock.t), "修探针", "运行记录里叫「修探针」")
    eq(env.store.runs(for: a.id).first?.summary, "探针连续 3 次出错：退出码 22：HTTP 401，叫 Agent 修", "先记一行探针出错")
    let n = env.prober.calls.count
    env.tick(1830 + 2400)
    eq(env.prober.calls.count, n, "Agent 在修：不跑探针")
    env.scheduler.repairProbe(a.id, error: "又一次")
    check(env.scheduler.queue.isEmpty, "正在修：不再排一轮")
    let task = env.store.task(a.id)!
    let p = UnattendedRun.prompt(task: task, firing: env.runner.calls[0].firing, workDir: env.store.workDir(a.id), now: env.clock.t, calendar: sh)
    let dir = env.store.taskDir(a.id)
    check(p.hasPrefix("【修探针】") && p.contains("「讨论区有人提到我就帮我看看」"), "修探针的提示语")
    check(p.contains(dir.appendingPathComponent("probe.sh").path) && p.contains("TAPKITE_TASK_STATE=\(dir.path)/state") && p.contains("退出码 22：HTTP 401"),
          "脚本在哪、环境变量、最后的报错")
    check(p.contains("{\"hit\": true/false") && p.contains("复制一份到临时目录"), "约定；试跑不动真的游标")
    check(p.contains("不要动任务清单 \(env.store.dir!.path)/tasks.json") && p.contains("修不好") && p.contains("第一行用一句话写结论"), "只改任务目录；修不好写清楚；第一行当摘要")
    check(UnattendedRun.scene(task: task, firing: env.runner.calls[0].firing, started: env.clock.t, calendar: sh).contains("探针最后的报错：退出码 22"), "对话记录的场景带上报错")
    // 修的那一轮能写的地方：整个任务目录（UnattendedRun.run 把它当 workDir 交给权限档），任务清单在外面
    let opts: [(id: String, name: String, kind: String)] = [("once", "允许", "allow_once"), ("no", "拒绝", "reject_once")]
    eq(TaskPermissionPolicy.choose(kind: .edit, detail: dir.appendingPathComponent("probe.sh").path, options: opts, permission: .readOnly, workDir: dir), "once", "能改探针")
    eq(TaskPermissionPolicy.choose(kind: .edit, detail: env.store.dir!.appendingPathComponent("tasks.json").path, options: opts, permission: .readOnly, workDir: dir), "no", "改不了任务清单")
    // 修好了
    env.runner.complete()
    env.prober.outcomes[a.id] = [.miss(note: nil)]
    env.tick(1830 + 2400 + 300)
    eq(env.store.task(a.id)?.state.probeErrors, 0, "修好后恢复")
    // 3 小时内又坏了：不再自动修，改成告诉用户
    env.prober.outcomes[a.id] = Array(repeating: err, count: 3)
    var t = 1830 + 2400 + 600.0
    env.tick(t); t += 600; env.tick(t); t += 1200; env.tick(t)
    eq(env.store.task(a.id)?.state.probeErrors, 3, "又坏了")
    eq(env.runner.calls.count, 1, "刚修过：不再叫 Agent")
    eq(env.notices.count, 1, "改成告诉用户")
    // 过了 3 小时恢复又坏：再自动修
    env.prober.outcomes[a.id] = [.miss(note: nil)] + Array(repeating: err, count: 3)
    t = 5 * 3600; env.tick(t)
    t += 300; env.tick(t); t += 600; env.tick(t); t += 1200; env.tick(t)
    eq(env.runner.calls.count, 2, "过了冷却：又叫 Agent 修")
    eq(env.notices.count, 1, "不另外发卡")
}

section("修探针排着的时候探针自己好了：不修了；排着的修探针不吃条件命中") {
    busy = true
    let env = makeEnv("repair-queued")
    let s = env.scheduler
    env.watcher.requestRepair = { s.repairProbe($0, error: $1) }
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 300)
    env.attach()
    env.prober.outcomes[a.id] = Array(repeating: .failed("退出码 7"), count: 3) + [.miss(note: nil)]
    env.tick(30); env.tick(630); env.tick(1830)
    eq(env.scheduler.queue.map(\.reason), [.repairProbe(error: "退出码 7")], "有对话在跑：修探针排着")
    env.scheduler.repairProbe(a.id, error: "退出码 7")
    eq(env.scheduler.queue.count, 1, "排着的不再排")
    env.scheduler.conditionMet(a.id, hit: TaskConditionHit(items: ["#21"]))
    eq(env.scheduler.queue.count, 2, "条件命中另排一次，不并进修探针")
    eq(env.scheduler.queue.first?.reason, .repairProbe(error: "退出码 7"), "修探针还是修探针")
    env.scheduler.dequeue(a.id)
    env.scheduler.repairProbe(a.id, error: "退出码 7")
    env.tick(1830 + 2400)
    eq(env.store.task(a.id)?.state.probeErrors, 0, "排着的时候探针自己好了（源头恢复）")
    busy = false
    env.scheduler.tick()
    eq(env.runner.calls.count, 0, "轮到它时不用修了：跳过")
    check(env.scheduler.queue.isEmpty, "队空了")
}

section("探针回不来：到点放手，算出错；晚到的结果不要") {
    busy = false
    let env = makeEnv("probe-hang")
    let a = env.cond("仓库有新的发布就看看", interval: 60)
    env.attach()
    env.watcher.probeDeadline = 0.05
    env.prober.immediate = false
    env.tick(30)
    check(env.watcher.isProbing(a.id), "在路上")
    pump(0.2)
    check(!env.watcher.isProbing(a.id), "到点放手")
    eq(env.store.task(a.id)?.state.probeErrors, 1, "算出错一次")
    check(env.store.task(a.id)?.state.lastProbeNote?.contains("没回来") == true, "原因：\(env.store.task(a.id)?.state.lastProbeNote ?? "nil")")
    env.prober.finish(.hit(items: ["v2.0"], note: nil))
    eq(env.runner.calls.count, 0, "晚到的命中不要")
    eq(env.store.task(a.id)?.state.probeErrors, 1, "也不改计数")
}

section("坏着的探针脚本改过了：不等退避马上再探；恢复后提交任务目录里的改动") {
    guard TaskGit.executable != nil else { print("  （本机没有 git，跳过）"); return }
    busy = false
    let env = makeEnv("repaired", git: true)
    let id = UUID()
    let script = env.store.taskDir(id).appendingPathComponent("probe.sh")
    try? "#!/bin/sh\ncurl -s https://forum.example.org/new.json\n".write(to: script, atomically: true, encoding: .utf8)
    // 文件的时间是真的时间，假时钟是另一回事：先设成很早以前，免得一开始就算「改过了」
    try? FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(-86400)], ofItemAtPath: script.path)
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 300, id: id)
    env.store.waitForGit()
    env.attach()
    env.prober.outcomes[a.id] = Array(repeating: .failed("退出码 7"), count: 3)
    env.tick(30); env.tick(630); env.tick(1830)
    check(env.store.task(a.id)?.state.probeBroken == true, "坏了")
    let lastFail = env.store.task(a.id)!.state.lastProbe!
    eq(env.next(a.id), 1830 + 2400, "在退避")
    env.tick(1900)
    eq(env.prober.calls.count, 3, "脚本没改：照样等")
    // Agent（或用户）修了脚本
    try? "#!/bin/sh\ncurl -s https://forum.example.org/latest.json\necho '{\"hit\": false}'\n".write(to: script, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.modificationDate: lastFail.addingTimeInterval(60)], ofItemAtPath: script.path)
    env.prober.outcomes[a.id] = [.miss(note: "没有新的")]
    env.tick(1950)
    eq(env.prober.calls.count, 4, "脚本改过了：不等退避，马上再探")
    eq(env.store.task(a.id)?.state.probeErrors, 0, "好了")
    env.store.waitForGit()
    let msg = TaskGit.run(env.store.dir!, ["log", "-1", "--format=%s"]).out
    check(msg.hasPrefix("TapKite：「讨论区有人提到我就帮我看看」的探针连续出错后恢复了"), "恢复后提交了改过的探针：\(msg)")
    eq(TaskGit.run(env.store.dir!, ["status", "--porcelain"]).out, "", "工作区干净")
    eq(env.next(a.id), 1950 + 300, "回到原来的间隔")
}

section("重启后：坏着的接着退避，不再告诉一遍") {
    busy = false
    let dir = tmp("restart")
    let clock = FakeClock(t0)
    let s1 = makeStore(dir, clock)
    let a = s1.add(utterance: "讨论区有人提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    s1.updateState(a.id) { $0.probeErrors = 4; $0.lastProbe = t0.addingTimeInterval(-600) }
    // TapKite 重启：重新读清单、新的监视器
    let env = Env(store: makeStore(dir, clock), clock: clock)
    env.attach()
    eq(env.next(a.id), -600 + 300 * 16, "接着退避（上次出错 + 16 倍间隔），不是启动 30 秒后就探")
    env.prober.outcomes[a.id] = [.failed("退出码 7")]
    env.tick(-600 + 4800)
    eq(env.store.task(a.id)?.state.probeErrors, 5, "又错一次")
    eq(env.notices.count, 0, "重启前就告诉过了：不再告诉")
    // 没坏的照常错开
    let clock2 = FakeClock(t0)
    let s2 = makeStore(tmp("restart-ok"), clock2)
    let b = s2.add(utterance: "仓库有新的发布就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), by: .agent)!
    s2.updateState(b.id) { $0.probeErrors = 1; $0.lastProbe = t0.addingTimeInterval(-3600) }
    let env2 = Env(store: makeStore(tmp("restart-ok"), clock2), clock: clock2)
    env2.attach()
    eq(env2.next(b.id), 30, "退避早就过了：照常 30 秒后")
}

// MARK: - 停用、删除

section("停用、删除后不再跑；在路上的那一轮结果不要") {
    busy = false
    let env = makeEnv("stop")
    let a = env.cond("讨论区有人提到我就帮我看看", interval: 60)
    let b = env.cond("下载文件夹多了安装包就提醒我", interval: 60)
    env.attach()
    env.tick(30); env.tick(38)
    eq(env.prober.calls.count, 2, "两条都探了")
    env.store.setEnabled(a.id, false, by: .user)
    pump()
    eq(env.watcher.watchedIDs, [b.id], "停用的不盯了")
    var s: TimeInterval = 40
    while s <= 600 { env.tick(s); s += 10 }
    eq(env.prober.count(a.id), 1, "停用的不再探")
    check(env.prober.count(b.id) > 5, "别的照常")
    // 删掉：在路上的那一轮回来也不交
    env.prober.immediate = false
    env.tick(env.next(b.id)!)
    eq(env.prober.waiting, 1, "b 在路上")
    env.store.remove(b.id, by: .user)
    pump()
    env.prober.finish(.hit(items: ["setup-2.0.pkg"], note: nil))
    eq(env.runner.calls.count, 0, "删了：回来的命中不交")
    check(env.watcher.watchedIDs.isEmpty, "都不盯了")
    let n = env.prober.calls.count
    env.tick(5000)
    eq(env.prober.calls.count, n, "删了的不再探")
    // 停用后马上又启用：旧的那一轮没回来，不另起
    env.prober.immediate = true
    env.at(6000)
    env.store.setEnabled(a.id, true, by: .user)
    pump()
    env.prober.immediate = false
    env.tick(6005)
    eq(env.prober.waiting, 1, "a 在路上")
    env.at(6010)
    env.store.setEnabled(a.id, false, by: .user); pump()
    env.store.setEnabled(a.id, true, by: .user); pump()
    eq(env.next(a.id), 6015, "重新启用：5 秒后")
    env.tick(6015)
    eq(env.prober.waiting, 1, "旧的那一轮还没回来：不另起（不叠着跑）")
    env.prober.finish(.hit(items: ["旧的"], note: nil))
    eq(env.runner.calls.count, 0, "旧定义那一轮的结果不要")
    env.prober.immediate = true
    env.tick(6016)
    eq(env.prober.count(a.id), 3, "旧的回来了：按新的开始")
    // 在路上的那一轮被丢掉（停用、改了定义）：不记检查记录
    eq(env.store.checks(for: a.id, limit: 100).count, 2, "探了 3 次，旧定义那一轮的结果不要，也不记检查")
}

// MARK: - 检查记录

section("检查记录：每一轮一行，记在任务自己那份里（没命中、出错、命中不筛、筛过 / 没过 / 没筛成），按时间记，有上限") {
    busy = false
    let env = makeEnv("checks")
    env.store.checkCap = 8
    let plain = env.cond("下载文件夹多了安装包就提醒我", interval: 60)
    let picky = env.cond("讨论区有人提到我就帮我看看", interval: 60, filter: "是不是在问我问题")
    env.attach()
    env.prober.outcomes[plain.id] = [.miss(note: "没有新文件"), .failed("退出码 1：find: 没有权限"), .hit(items: ["setup-2.0.pkg"], note: "1 个新安装包")]
    env.prober.outcomes[picky.id] = [.hit(items: ["#21 请问部署脚本怎么用", "#22 已修复，谢谢"], note: "2 条新回复"),
                                     .hit(items: ["#23 谢谢"], note: "1 条新回复"),
                                     .hit(items: ["#24 这个报错怎么办"], note: "1 条新回复"),
                                     .hit(items: [], note: nil)]
    var verdicts: [TaskFilterVerdict] = [.pass(items: ["#21 请问部署脚本怎么用"], why: "一条在问"), .reject(why: "只是道谢"), .failed("没登录")]
    env.filter.verdict = { _ in verdicts.isEmpty ? .pass(items: [], why: nil) : verdicts.removeFirst() }
    let plainFirst = env.next(plain.id)!, pickyFirst = env.next(picky.id)!   // 启动时错开的两个槽（谁先谁后不一定）
    env.tick(30); env.tick(38)                     // 第一轮：plain 没命中，picky 筛过
    env.runner.complete()
    env.tick(90); env.tick(98)                     // 第二轮：plain 出错，picky 筛选没过
    env.tick(250); env.tick(258)                   // 第三轮（plain 出错退避过）：plain 命中，picky 没筛成
    while env.runner.waiting > 0 { env.runner.complete() }
    env.tick(400)                                  // picky：命中但什么都没写（没东西可筛）；plain 没命中
    while env.runner.waiting > 0 { env.runner.complete() }
    let p = Array(env.store.checks(for: plain.id, limit: 100).reversed())   // 从早到晚
    eq(p.map(\.result), [.miss, .error, .hit, .miss], "plain：每轮一行")
    eq(p[0], TaskProbeCheck(taskID: plain.id, at: t0.addingTimeInterval(plainFirst), result: .miss, note: "没有新文件"), "没命中：时间、那句话")
    eq(p[1].note, "退出码 1：find: 没有权限", "出错：原因")
    eq([p[2].items, p[2].filter == nil ? 0 : 1], [1, 0], "命中、不用筛：几条，没有筛选结果")
    let q = env.store.checks(for: picky.id, limit: 100)
    eq(q.count, 4, "picky：四轮")
    eq(q.reversed().map(\.filter), [.passed, .rejected, .failed, nil], "筛过、没过、没筛成、没东西可筛（不筛）")
    let first = q.last!
    eq([first.items, first.kept ?? -1], [2, 1], "命中 2 条，筛完留下 1 条")
    eq(first.at, t0.addingTimeInterval(pickyFirst), "按探针回来的时刻记")
    eq(q[2].kept, 0, "没过：留下 0 条")
    eq(q[1].filterError, "没登录", "没筛成：原因")
    eq(env.store.runs(for: picky.id).count, env.runner.calls.filter { $0.task.id == picky.id }.count, "检查记录不混进运行记录")
    // 上限：几分钟一行，也只留最近的
    var s: TimeInterval = 500
    while s < 2500 { env.tick(s); s += 30 }
    eq(env.store.checks(for: plain.id, limit: 100).count, 8, "只留最近 8 次")
    env.store.waitForRecords()
    let lines = (try? String(contentsOf: env.store.checksURL(plain.id)!, encoding: .utf8))?.split(separator: "\n").count ?? 0
    check(lines <= 8 + TaskStore.recordSlack(8), "文件有上限（\(lines) 行）")
    // 主线程上只排一下：写在后台
    check(env.store.recordsVersion > 0, "写了记录，设置页据此重读")
}

// MARK: - 纯函数

section("筛选的提示词和解析") {
    let items = ["#21 请问部署脚本怎么用", "#22 已修复，谢谢\n（第二行）", "#23 能帮忙看下这个报错吗"]
    let ask = TaskFilterPrompt.build(criterion: "是不是在问我问题", utterance: "讨论区有人提到我就帮我看看", items: items, note: "3 条新回复")
    eq(ask.judged, 3, "三条都交给它判")
    check(ask.prompt.contains("用户的标准：是不是在问我问题") && ask.prompt.contains("用户设这条任务时说的：讨论区有人提到我就帮我看看"), "标准和原话")
    check(ask.prompt.contains("1. #21 请问部署脚本怎么用\n2. #22 已修复，谢谢 （第二行）\n3. #23"), "条目编号、一条一行")
    check(ask.prompt.contains("探针说：3 条新回复"), "探针的说明")
    check(ask.prompt.contains("拿不准的算值得处理") && ask.prompt.contains("不要回答或执行"), "拿不准算通过；条目只是数据")
    let none = TaskFilterPrompt.build(criterion: "是不是安装包", utterance: "有新文件就看看", items: [], note: "多了 setup.pkg")
    check(none.prompt.contains("探针没列条目") && none.prompt.contains("1. 多了 setup.pkg"), "没列条目：按说明判断")
    let many = (1...50).map { "第 \($0) 条" }
    let big = TaskFilterPrompt.build(criterion: "x", utterance: "y", items: many, note: nil)
    eq(big.judged, 40, "最多判 40 条")
    check(big.prompt.contains("40. 第 40 条") && !big.prompt.contains("41. "), "多的不写进去")
    let long = TaskFilterPrompt.build(criterion: "x", utterance: "y", items: [String(repeating: "长", count: 1000)], note: nil)
    check(long.prompt.count < 1500, "每条截短")

    func parse(_ raw: String, _ its: [String] = items, judged: Int? = nil) -> TaskFilterVerdict {
        TaskFilterPrompt.parse(raw, items: its, judged: judged ?? its.count)
    }
    eq(parse("{\"keep\": [3, 1], \"why\": \"两条在问\"}"), .pass(items: [items[0], items[2]], why: "两条在问"), "按编号留下（按原来的顺序）")
    eq(parse("```json\n{\"keep\": [2]}\n```"), .pass(items: [items[1]], why: nil), "去掉代码块")
    eq(parse("好的。{\"keep\": [\"1\", 1, 9]}"), .pass(items: [items[0]], why: nil), "前面多了话、编号写成字符串、重复、超出的都容得下")
    eq(parse("{\"keep\": [], \"why\": \"都是道谢\"}"), .reject(why: "都是道谢"), "空的：都不值得")
    eq(parse("{\"keep\": true}"), .pass(items: items, why: nil), "true：全部")
    eq(parse("{\"keep\": false}"), .reject(why: nil), "false：都不")
    check(parse("值得处理").isFailed, "不是 JSON：没判成")
    check(parse("{\"why\": \"x\"}").isFailed, "没回 keep：没判成")
    check(parse("{\"keep\": [0, 7]}").isFailed, "编号一个都对不上：没判成（不当成都不值得）")
    check(parse("{\"keep\": \"1\"}").isFailed, "keep 不是数组：没判成")
    eq(parse("{\"keep\": [2]}", many, judged: 40), .pass(items: ["第 2 条"] + many.dropFirst(40), why: nil), "没交给它判的那几条照样留下")
    eq(parse("{\"keep\": []}", many, judged: 40), .pass(items: Array(many.dropFirst(40)), why: nil), "判过的都不要，没判的还在")
    eq(parse("{\"keep\": [1]}", []), .pass(items: [], why: nil), "没列条目：值得")
    eq(parse("{\"keep\": []}", []), .reject(why: nil), "没列条目：不值得")
}

extension TaskFilterVerdict {
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

section("两次命中并成一次") {
    let a = TaskConditionHit(items: ["#1", "#2"], note: "2 条")
    let b = TaskConditionHit(items: ["#2", "#3"], note: nil, unfiltered: "超时")
    eq(a.merged(with: b), TaskConditionHit(items: ["#1", "#2", "#3"], note: "2 条", unfiltered: "超时"), "按先后、去重；新的没写说明就留旧的；没筛成的标记带上")
    eq(b.merged(with: a).note, "2 条", "说明用后来的")
}

section("探针坏了的说明：一句结论、最后的报错、一张交给 Agent 修的卡") {
    let def = TaskDefinition(utterance: "讨论区有人提到我就帮我看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300)), created: t0)
    let task = TapKiteTask(def: def, state: TaskState())
    let dir = URL(fileURLWithPath: "/Users/someone/tapkite/tasks/\(def.id.uuidString)", isDirectory: true)
    let raw = TaskWatcher.brokenNotice(task: task, error: "退出码 6：curl: (6) Could not resolve host \"forum\"", errors: 3, retryIn: 2400,
                                       script: dir.appendingPathComponent("probe.sh"), dir: dir, stateDir: dir.appendingPathComponent("state"))
    let (prose, ops) = AICardProtocol.split(raw)
    check(prose.hasPrefix("探针坏了：连续 3 次出错，先不每 5 分钟查了") && prose.contains("下一次约 40 分钟后"), "结论：\(prose.prefix(60))")
    check(prose.contains("最后一次的报错：退出码 6：curl: (6) Could not resolve host \"forum\""), "最后的报错")
    check(prose.contains(dir.appendingPathComponent("probe.sh").path), "探针在哪")
    check(!prose.contains("```"), "卡片的原文不在正文里")
    var card: AICard?
    for op in ops { if case .put(let c) = op { card = c } }
    eq(card?.type, .confirm, "确认卡")
    eq(card?.title, "探针坏了", "标题")
    eq(card?.kv.map(\.key), ["任务", "最后的报错", "接下来"], "kv 按顺序")
    let fix = card?.actions.first
    eq(fix?.kind, .agent, "第一个按钮交给 Agent")
    eq(fix?.style, .primary, "主按钮")
    check(fix?.say?.contains(dir.appendingPathComponent("probe.sh").path) == true && fix?.say?.contains("TAPKITE_TASK_STATE=\(dir.path)/state") == true,
          "交给 Agent 的话写明脚本、环境变量")
    check(fix?.say?.contains("{\"hit\": true/false") == true && fix?.say?.contains("Could not resolve host \"forum\"") == true, "约定和报错（引号转义没坏）")
    check(fix?.say?.contains("不要动任务清单 tasks.json") == true && fix?.say?.contains("告诉我改了什么") == true, "不改定义；改完说改了什么")
    eq(card?.actions.dropFirst().first?.kind, .open, "打开任务目录")
    eq(card?.actions.dropFirst().first?.url, dir.path, "目录路径")
    eq(card?.actions.last?.style, .tertiary, "先不管")
    eq(TaskWatcher.span(45), "45 秒", "秒")
    eq(TaskWatcher.span(2400), "40 分钟", "分钟")
    eq(TaskWatcher.span(5400), "1.5 小时", "小时")
    eq(TaskWatcher.span(6 * 3600), "6 小时", "整小时")
}

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
