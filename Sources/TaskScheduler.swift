// TaskScheduler.swift — 定时任务 / 条件任务的调度：算下一次、到点排队、一次只跑一个、后台整理在跑就等（用户自己的对话在跑不等）
//
// 下一次什么时候跑记在运行状态里（TaskState.nextRun），不放在内存里的计时器上：电脑睡着、TapKite 没开都不怕，
// 醒来 / 启动后看到 nextRun 已经过了就排进队。开始跑的那一刻从「现在」往后算下一次，所以睡过了好几个钟点也只补跑一次。
// 条件任务不算时间，由监视器（TaskConditionWatcher，实现是 TaskWatcher）在命中时调 conditionMet。
// 设置里的总开关「允许在后台自动运行」关着时只跑手动的（见 autoRun）。
// 自动触发的没跑成：过一会儿重试一次，还不成排一轮让 Agent 修，修不好汇报一次后只记不扰（链怎么走见 TaskRecovery.swift；该排的从运行状态里看，重启接得上）。
import Foundation
import CoreGraphics
import Combine
import AppKit

// MARK: - 时间

/// 下一次触发时间的算法（纯函数，测试直接调）。时刻一律交给 Calendar 按当地时间找，夏令时那几天也是墙上的钟点
enum TaskSchedule {
    /// 严格晚于 after 的下一次（一次性、条件任务：没有下一次）。跑完一次后用「开始跑的时刻」调它
    static func next(_ t: TaskTrigger, after: Date, calendar: Calendar) -> Date? {
        switch t {
        case .once, .condition:
            return nil
        case .daily(let h, let m):
            return at(h, m, weekday: nil, after: after, calendar)
        case .weekly(let days, let h, let m):
            return Set(days).filter { (1...7).contains($0) }.compactMap { at(h, m, weekday: calendarWeekday($0), after: after, calendar) }.min()
        case .dailyIdle(let h, _):
            return at(h, 0, weekday: nil, after: after, calendar)
        }
    }

    /// 新建、改了触发器、重新启用、状态丢了时的第一次：
    /// - 一次性：没跑过（或上次跑在它之前）就是那个时刻，已经过了也照样给（= 马上补跑）；
    /// - 每天 / 每周：从现在往后的下一次（今天的钟点已经过了就是明天）；
    /// - 每天某点后第一次空闲：今天那个钟点之后还没跑过就是今天那个钟点（已经过了 = 等空闲就跑），跑过了是明天。和 MemoryDream 一样
    static func first(_ t: TaskTrigger, lastRun: Date?, now: Date, calendar: Calendar) -> Date? {
        switch t {
        case .once(let at):
            return lastRun.map { $0 < at } ?? true ? at : nil
        case .daily, .weekly:
            return next(t, after: now, calendar: calendar)
        case .dailyIdle(let h, _):
            guard let today = calendar.date(bySettingHour: h, minute: 0, second: 0, of: now) else { return next(t, after: now, calendar: calendar) }
            if now < today { return today }
            if let last = lastRun, last >= today { return next(t, after: now, calendar: calendar) }
            return today
        case .condition:
            return nil
        }
    }

    /// 1 = 周一 … 7 = 周日 → Calendar 的 1 = 周日 … 7 = 周六
    static func calendarWeekday(_ iso: Int) -> Int { iso % 7 + 1 }

    private static func at(_ h: Int, _ m: Int, weekday: Int?, after: Date, _ cal: Calendar) -> Date? {
        var c = DateComponents(hour: h, minute: m, second: 0)
        c.weekday = weekday
        return cal.nextDate(after: after, matching: c, matchingPolicy: .nextTime)
    }
}

// MARK: - 一次触发

struct TaskFiring: Equatable {
    enum Reason: Equatable {
        /// 到点了（due：本来该跑的时刻）
        case schedule(due: Date)
        /// 用户点了「现在跑一次」
        case manual
        /// 条件命中（过了筛选）
        case condition(TaskConditionHit)
        /// 条件任务的探针连续出错，开一轮让 Agent 修探针（监视器调 repairProbe；error 是最后一次的报错）
        case repairProbe(error: String)
        /// 自动触发的那一次没跑成，过一会儿再跑一次（见 TaskRecovery.swift）。hit：条件命中交来、还没处理成的条目，重试照样带上
        case retry(hit: TaskConditionHit?)
        /// 重试也没成：开一轮让 Agent 查原因、修、再把任务做一遍
        case repairTask

        var isProbeRepair: Bool { if case .repairProbe = self { return true } else { return false } }
        /// 排着的这一次能不能把新的条件命中并进去：修探针、修任务那一轮不并（命中另排一次）
        var takesHits: Bool {
            switch self {
            case .repairProbe, .repairTask: return false
            default: return true
            }
        }
    }
    var taskID: UUID
    var reason: Reason
    var queuedAt: Date

    /// 晚了这么久以上才跑算「补跑」（电脑睡着、TapKite 没开、一直有对话在跑）
    static let catchUpAfter: TimeInterval = 5 * 60

    /// 本来该什么时候跑、晚了没有（只有定时的才有）
    func lateness(at now: Date) -> TimeInterval {
        if case .schedule(let due) = reason { return max(0, now.timeIntervalSince(due)) }
        return 0
    }

    /// 写进运行记录的那个词
    func reasonWord(at now: Date) -> String {
        switch reason {
        case .schedule: return lateness(at: now) > Self.catchUpAfter ? "补跑" : "定时"
        case .manual: return "手动"
        case .condition: return "条件命中"
        case .repairProbe: return "修探针"
        case .retry: return "重试"
        case .repairTask: return "修任务"
        }
    }
}

/// 真正去跑一条任务的（UnattendedRun；测试里换成假的）。completion 只调一次，在主线程
protocol TaskRunner: AnyObject {
    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void)
    /// 停掉正在跑的（之后照样会调 completion）
    func cancel()
}

// MARK: - 调度器

/// 主线程使用
final class TaskScheduler: ObservableObject {
    static let shared = TaskScheduler(store: .shared, runner: UnattendedRun.shared)

    let store: TaskStore
    var runner: TaskRunner
    /// 条件任务交给它盯（TaskWatcher；nil = 条件任务只能手动跑、或由别处调 conditionMet）
    var watcher: TaskConditionWatcher? {
        didSet {
            if let old = oldValue, old !== watcher { watched.keys.forEach(old.unwatch) }
            watched.removeAll()
            syncWatcher(store.tasks)
        }
    }
    /// 现在要不要等一等（main.swift 接的是：后台整理正在跑——它和任务共用一条后台连接。用户自己的对话在跑不算）。
    /// 要等时到点的排着，手动跑的不等
    var isBusy: () -> Bool = { false }
    /// 设置里的总开关「允许在后台自动运行」：关着时到点不排队、条件命中不跑、条件任务也不交给监视器（探针会联网，用户说了别在后台动就都别动）；
    /// 手动「现在跑一次」不受影响。改了开关要调 autoRunChanged
    var autoRun: () -> Bool = { Settings.shared.tasksAutoRun }
    /// 用户多久没碰键盘、鼠标、触控板了（秒；「第一次空闲」用）
    var idleSeconds: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// 多久看一次
    var interval: TimeInterval = 30
    /// 自动触发的没跑成后隔多久重试（见 TaskRecovery.swift；测试里可以改）
    var retryDelay: TimeInterval = TaskRecoveryPlan.retryDelay

    /// 排着的（先来先跑）
    @Published private(set) var queue: [TaskFiring] = []
    /// 正在跑的
    @Published private(set) var current: TaskFiring?
    var isRunning: Bool { current != nil }

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var storeSub: AnyCancellable?
    /// 正在跑的那一次是用户点「停下」停的：不算没跑成（不是任务自己的毛病），不进失败那条链
    private var stoppedByUser = false
    /// 交给监视器盯着的（id → 当时的探针定义：探针改了要重新 watch）
    private var watched: [UUID: TaskProbe] = [:]

    init(store: TaskStore, runner: TaskRunner) {
        self.store = store
        self.runner = runner
        // 清单一变就同步监视器。放到下一拍做：@Published 在改之前就发，这时监视器要是回头改清单（记探针结果），会被正在进行的那次赋值盖掉
        storeSub = store.$tasks.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { guard let self else { return }; self.syncWatcher(self.store.tasks) }
        }
    }

    private var now: Date { store.clock.now() }

    /// 开始：每 30 秒看一次；醒来后补看一次；清单变了同步监视器。
    /// 第一次等 45 秒：启动时主线程上有一串预热和放回对话，错过的任务晚一点补跑不碍事
    func start() {
        stop()
        syncWatcher(store.tasks)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in self?.tick() }
        // 睡醒了：等网络连上再看（错过的这时补跑）
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self?.tick() }
        }
        Log.info("任务：调度器启动（\(store.tasks.count) 条，启用 \(store.tasks.filter { $0.def.enabled }.count) 条\(autoRun() ? "" : "，后台自动运行关着")）")
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
    }

    /// 看一次：到点的排进队，能跑就跑下一个（测试里拨快时钟后直接调）
    func tick() {
        let now = self.now
        // 总开关关着：不排新的，手动排着的照样跑
        for t in store.tasks where autoRun() && t.def.enabled && t.def.trigger.isTimed {
            guard let due = t.state.nextRun, due <= now, !isQueuedOrRunning(t.id) else { continue }
            guard idleReady(t) else { continue }
            queue.append(TaskFiring(taskID: t.id, reason: .schedule(due: due), queuedAt: now))
            Log.info("任务：「\(TaskStore.clip(t.def.utterance))」到点了（本该 \(Self.stamp(due))）→ 排队")
        }
        queueRecovery(now)
        startNext()
    }

    /// 现在跑一次（设置页的按钮；停用着的也能跑）。不等后台整理跑完，但照样一次只跑一个
    func runNow(_ id: UUID) {
        guard store.task(id) != nil else { return }
        if queue.contains(where: { $0.taskID == id && $0.reason == .manual }) || current?.taskID == id { return }
        queue.append(TaskFiring(taskID: id, reason: .manual, queuedAt: now))
        startNext()
    }

    /// 条件命中（监视器调）：排进队。已经排着的把新的命中并进去（不再排一次；只留新的会丢掉前一次报的条目）
    func conditionMet(_ id: UUID, hit: TaskConditionHit) {
        guard let t = store.task(id), t.def.enabled, !t.def.trigger.isTimed else { return }
        // 关开关和监视器收手之间可能还有一次命中在路上
        guard autoRun() else { Log.info("任务：「\(TaskStore.clip(t.def.utterance))」条件命中，后台自动运行关着，不跑"); return }
        // 上一次没跑成、正等着重试（还没排进队）：新的命中并进那一次，到点一起跑，不另排一次——
        // 另排的那次要是跑成了，链清掉，没跑成那次的条目就再也没人处理了
        if let rec = t.state.recovery, rec.step == .retry, !isQueuedOrRunning(id) {
            store.updateState(id) { $0.recovery?.hit = rec.hit.map { $0.merged(with: hit) } ?? hit }
            Log.info("任务：「\(TaskStore.clip(t.def.utterance))」又命中了，并进等着的那次重试")
            return
        }
        if let i = queue.firstIndex(where: { $0.taskID == id && $0.reason.takesHits }) {
            switch queue[i].reason {
            case .condition(let queued):
                queue[i].reason = .condition(queued.merged(with: hit))
            case .retry(let queued):
                let merged = queued.map { $0.merged(with: hit) } ?? hit
                queue[i].reason = .retry(hit: merged)
                store.updateState(id) { $0.recovery?.hit = merged }   // 重启后排回来的重试也带上
            default:
                queue[i].reason = .condition(hit)
            }
            Log.info("任务：「\(TaskStore.clip(t.def.utterance))」又命中了，并进排着的那一次")
        } else {
            queue.append(TaskFiring(taskID: id, reason: .condition(hit), queuedAt: now))
            Log.info("任务：「\(TaskStore.clip(t.def.utterance))」条件命中 → 排队")
        }
        startNext()
    }

    /// 探针坏了，排一轮让 Agent 修（监视器调）。和别的无人值守一样一次只跑一个、有对话在跑就等；同一条已经排着或正在修就不再排
    func repairProbe(_ id: UUID, error: String) {
        guard autoRun(), let t = store.task(id), t.def.enabled, t.def.trigger.probe != nil else { return }   // 总开关关着：修探针也是后台自己动，不排
        if current.map({ $0.taskID == id && $0.reason.isProbeRepair }) == true || queue.contains(where: { $0.taskID == id && $0.reason.isProbeRepair }) { return }
        queue.append(TaskFiring(taskID: id, reason: .repairProbe(error: error), queuedAt: now))
        Log.info("任务：「\(TaskStore.clip(t.def.utterance))」的探针坏了 → 排一轮让 Agent 修")
        startNext()
    }

    /// 停掉正在跑的（排着的不动）
    func cancelCurrent() {
        guard current != nil else { return }
        stoppedByUser = true
        runner.cancel()
    }

    /// 从队里拿掉还没跑的（删任务、停用时界面上可以顺手调；不调也行，轮到它时会再查一遍）
    func dequeue(_ id: UUID) { queue.removeAll { $0.taskID == id } }

    /// 总开关改了（设置页调）。
    /// 关掉：排着的自动触发拿掉（手动的留着；重试、修任务也是后台自己动，一起拿掉，链的状态留着），条件任务从监视器收回来。
    /// 打开：关着那段时间到点没跑的，下一次按刚建好时的算法从现在重新算——每天 / 每周的错过就错过了，不一开就补跑一串；
    /// 今天某点后空闲的还没跑过就今天跑；一次性的没跑过照旧马上补一次（用户特意定的一件事，晚了也比丢了好）。
    /// 没跑成后排着的重试、修任务下一次 tick 接着走（只是一次，和一次性的补一次一个道理）。再把条件任务交还监视器
    func autoRunChanged() {
        if autoRun() {
            let now = store.now
            for t in store.tasks where t.def.enabled && t.def.trigger.isTimed {
                guard let due = t.state.nextRun, due <= now else { continue }
                let next = TaskSchedule.first(t.def.trigger, lastRun: t.state.lastRun, now: now, calendar: store.clock.calendar)
                store.updateState(t.id) { $0.nextRun = next }
            }
            Log.info("任务：后台自动运行打开")
        } else {
            let dropped = queue.filter { $0.reason != .manual }.count
            queue.removeAll { $0.reason != .manual }
            Log.info("任务：后台自动运行关掉" + (dropped > 0 ? "，拿掉排着的 \(dropped) 件" : ""))
        }
        syncWatcher(store.tasks)
    }

    // MARK: 内部

    private func isQueuedOrRunning(_ id: UUID) -> Bool { current?.taskID == id || queue.contains { $0.taskID == id } }

    /// 没跑成之后该排的：到点的重试、等着的修任务。从运行状态里看（TaskState.recovery），不靠内存里的计时器——
    /// TapKite 重启了、电脑睡过了，下一次 tick 照样排上。总开关关着不排；这条已经排着或正在跑的（比如用户手动点了）等它完了再说。
    /// 一次性的到点跑过就停用了，它的重试、修理照样排（停用的是 TapKite，不是用户：用户停用会清掉链，见 TaskStore.edit）
    private func queueRecovery(_ now: Date) {
        guard autoRun() else { return }
        for t in store.tasks {
            guard let rec = t.state.recovery, t.def.enabled || t.def.trigger.isOnce, !isQueuedOrRunning(t.id) else { continue }
            switch rec.step {
            case .retry:
                guard let at = rec.retryAt, at <= now else { continue }
                queue.append(TaskFiring(taskID: t.id, reason: .retry(hit: rec.hit), queuedAt: now))
                Log.info("任务：「\(TaskStore.clip(t.def.utterance))」上次没跑成，到点重试 → 排队")
            case .repair:
                queue.append(TaskFiring(taskID: t.id, reason: .repairTask, queuedAt: now))
                Log.info("任务：「\(TaskStore.clip(t.def.utterance))」重试也没成 → 排一轮让 Agent 查原因、修")
            }
        }
    }

    /// 「某点后第一次空闲」要等空闲够了；别的到点就算
    private func idleReady(_ t: TapKiteTask) -> Bool {
        guard case .dailyIdle(_, let mins) = t.def.trigger else { return true }
        return idleSeconds() >= Double(mins) * 60
    }

    /// 一次只跑一个；要等的时候（isBusy）只放手动的过去。轮到的再查一遍还该不该跑（排队这段时间可能停用了、删了、人回来了）
    private func startNext() {
        while current == nil {
            let busy = isBusy()
            guard let i = queue.firstIndex(where: { !busy || $0.reason == .manual }) else { return }
            let f = queue.remove(at: i)
            guard let t = store.task(f.taskID), stillWanted(t, f) else { continue }
            begin(t, f)
        }
    }

    private func stillWanted(_ t: TapKiteTask, _ f: TaskFiring) -> Bool {
        switch f.reason {
        case .manual: return true
        case .condition: return autoRun() && t.def.enabled && !t.def.trigger.isTimed
        // 排着的时候探针自己好了（源头恢复了、用户修了）：不用修了
        case .repairProbe: return autoRun() && t.def.enabled && t.def.trigger.probe != nil && t.state.probeErrors > 0
        case .schedule: return autoRun() && t.def.enabled && t.def.trigger.isTimed && (t.state.nextRun.map { $0 <= now } ?? false) && idleReady(t)
        // 排着的时候链变了（用户改了任务、手动跑成了、别的自动触发跑成了）：不用补了
        case .retry: return autoRun() && (t.def.enabled || t.def.trigger.isOnce) && t.state.recovery?.step == .retry
        case .repairTask: return autoRun() && (t.def.enabled || t.def.trigger.isOnce) && t.state.recovery?.step == .repair
        }
    }

    private func begin(_ t: TapKiteTask, _ f: TaskFiring) {
        let start = store.now
        store.updateState(t.id) { s in
            s.lastRun = start
            s.runningSince = start
            // 定时的：从现在往后算下一次（睡过了几次也只补这一次）。手动、条件命中的不动下一次
            if case .schedule = f.reason { s.nextRun = TaskSchedule.next(t.def.trigger, after: start, calendar: store.clock.calendar) }
        }
        current = f
        stoppedByUser = false
        Log.info("任务：开始跑「\(TaskStore.clip(t.def.utterance))」（\(f.reasonWord(at: start))，排着的还有 \(queue.count) 件）")
        let id = t.id
        // completion 可能同步回来（测试里的假 runner）：current 先设好，这之后不再碰它
        runner.run(store.task(id) ?? t, f) { [weak self] r in self?.finished(id, f, r) }
    }

    private func finished(_ id: UUID, _ f: TaskFiring, _ r: TaskRunRecord) {
        guard current?.taskID == id else { return }
        // 失败那条链往下走一步（重试、修任务、需要处理，见 TaskRecovery.swift）：放回不放回 UnattendedRun 已经按 firing 定了，这里只记状态
        let before = store.task(id)?.state ?? TaskState()
        let next = TaskRecoveryPlan.after(before, f.reason, record: r, stoppedByUser: stoppedByUser, now: store.now, retryDelay: retryDelay)
        store.updateState(id) { s in
            s.runningSince = nil
            s.lastOK = r.ok
            s.lastSummary = r.summary
            if r.conversation != nil { s.lastConversation = r.conversation }
            s.recovery = next.recovery
            s.attention = next.attention
        }
        logRecovery(id, before: before, next: next, failed: r.outcome == .failed)
        store.appendRun(r)
        // 一次性的到点跑过了就停用（成没成都停：要再跑让用户重新定）。手动跑一下不算
        if case .schedule = f.reason, let t = store.task(id), t.def.trigger.isOnce, t.def.enabled {
            store.edit(id, by: .tapkite, what: "一次性任务到点跑过了，自动停用") { $0.enabled = false }
        }
        // 只等一次的条件：等到了、这一轮也确实拿出了结果才停。没有新情况（条件其实还没满足）、没跑成的接着盯；手动跑的不算等到。
        // 命中那次没跑成、后来重试或修的那一轮带着同一批条目做成了，也算等到
        let fromHit: Bool
        switch f.reason {
        case .condition: fromHit = true
        case .retry(let h): fromHit = h != nil
        case .repairTask: fromHit = before.recovery?.hit != nil
        default: fromHit = false
        }
        if fromHit, r.outcome == .result, let t = store.task(id), t.def.enabled, t.def.trigger.probe?.stopAfterHit == true {
            store.edit(id, by: .tapkite, what: "条件等到了、这一轮有了结果，自动停用（只等一次）") { $0.enabled = false }
            Log.info("任务：「\(TaskStore.clip(t.def.utterance))」只等一次，等到了，停用")
        }
        Log.info("任务：跑完「\(TaskStore.clip(store.task(id)?.def.utterance ?? ""))」（\(Self.outcomeWord(r.outcome))，\(Int(r.duration)) 秒）：\(r.summary)")
        current = nil
        // 重试也没成：修任务那一轮马上排上（有对话在跑照样等）
        queueRecovery(store.clock.now())
        startNext()
    }

    private func logRecovery(_ id: UUID, before: TaskState, next: TaskRecoveryPlan.Next, failed: Bool) {
        let name = TaskStore.clip(store.task(id)?.def.utterance ?? "")
        if let r = next.recovery, r != before.recovery {
            switch r.step {
            case .retry: Log.info("任务：「\(name)」没跑成，\(r.retryAt.map { Self.stamp($0) } ?? "过一会儿")重试一次")
            case .repair: if before.recovery?.step != .repair { Log.info("任务：「\(name)」重试也没成，叫 Agent 查原因、修") }
            }
        } else if next.recovery == nil, before.recovery != nil {
            Log.info("任务：「\(name)」不用再补了（跑成了、汇报了，或者用户停了 / 改了）")
        }
        if next.attention != nil, before.attention == nil { Log.info("任务：「\(name)」汇报过了，标成需要处理：之后没跑成只记下") }
        if next.attention == nil, before.attention != nil { Log.info("任务：「\(name)」去掉需要处理的标记") }
        if next.attention != nil, before.attention != nil, failed { Log.info("任务：「\(name)」需要处理，这次没跑成只记进运行记录") }
    }

    /// 条件任务启用着就交给监视器，停用 / 删了 / 改成按时间的、总开关关着就收回来；探针定义变了重新交一次
    private func syncWatcher(_ tasks: [TapKiteTask]) {
        guard let watcher else { return }
        var want: [UUID: TapKiteTask] = [:]
        for t in tasks where autoRun() && t.def.enabled && t.def.trigger.probe != nil { want[t.id] = t }
        for id in watched.keys where want[id] == nil {
            watcher.unwatch(id)
            watched[id] = nil
        }
        for (id, t) in want where watched[id] != t.def.trigger.probe {
            watched[id] = t.def.trigger.probe
            watcher.watch(t) { [weak self] hit in self?.conditionMet(id, hit: hit) }
        }
    }

    private static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f.string(from: d)
    }

    private static func outcomeWord(_ o: TaskRunOutcome) -> String {
        switch o {
        case .result: return "有结果"
        case .nothing: return "没有新情况"
        case .failed: return "没成"
        }
    }
}
