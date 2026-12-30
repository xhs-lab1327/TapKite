// TaskToolTests — 说一句话建定时 / 条件任务的工具（TaskTools）：参数校验（好的、各种坏的）、工具参数到 TaskTrigger 的换算、
// 确认前不落盘、确认后落盘并提交、拒绝 / 卡片关了 / 等不及先回「还在等」、列出 / 停用 / 启用 / 修改 / 删除、
// 确认卡上只有做什么 / 什么时候（没有脚本）、条件任务点了建才试跑、跑通直接建好、没通过不建、同意过的卡改好脚本再提不用再问、
// 没人看着的会话不能动、给 Agent 的说明和工具清单
// ⚠️ 不开 Agent 会话、不碰 ~/tapkite/tasks（清单、草稿都建在临时目录里）、不弹窗口，可以随时跑。探针用 /bin/sh 真跑；git 那几项要本机有 git
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
//     Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift \
//     Sources/History.swift Sources/TaskStore.swift Sources/TaskProbe.swift Sources/TaskScheduler.swift Sources/UnattendedRun.swift \
//     Sources/TaskRecovery.swift Sources/TaskToolArgs.swift Sources/TaskToolText.swift Sources/TaskTrial.swift Sources/TaskTools.swift Tests/TaskToolTests/main.swift -o build/task-tool-tests && ./build/task-tool-tests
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

final class FakeClock {
    var t: Date
    init(_ t: Date) { self.t = t }
    var task: TaskClock { TaskClock(now: { [unowned self] in self.t }, calendar: sh) }
}

let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-task-tool-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)
AgentMemory.root = tmpRoot
func tmp(_ name: String) -> URL {
    let d = tmpRoot.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

let hasGit = TaskGit.executable != nil
func git(_ dir: URL, _ args: String...) -> String { TaskGit.run(dir, args).out }

/// 发起的那个对话：确认卡记下来，测试里替用户点
final class FakeCaller {
    var requests: [(req: AgentPermissionRequest, reply: (String?) -> Void)] = []
    var notes: [String] = []
    var context: TaskContext? = TaskContext(app: "终端", bundleID: "com.apple.Terminal", excerpt: "gh issue list")
    var replyWithin: TimeInterval = 30
    /// 这份对话的记录（nil = 没留对话记录）
    var conversation: UUID? = UUID()
    typealias TrialUI = (req: AgentPermissionRequest, reply: (String?) -> Void)
    /// 「正在试跑」那张卡（只能取消）
    var progress: TrialUI?
    var closed = [String]()
    var unavailable = false
    var cancelAtStart = false
    var issued = 0
    var caller: TaskToolCaller {
        TaskToolCaller(confirm: { [unowned self] r, reply in self.requests.append((r, reply)) },
                       context: context, conversation: conversation, replyWithin: replyWithin, notify: { [unowned self] in self.notes.append($0) },
                       trialCard: { [unowned self] req, reply in
            guard !self.unavailable else { return nil }
            self.issued += 1
            let id = self.issued
            self.progress = (req, reply)
            if self.cancelAtStart { self.cancelTrial() }
            return { [weak self] line in
                guard let self, self.issued == id else { return }
                self.closed.append(line)
                self.progress = nil
                reply(nil)   // 主动收卡也同步回调 nil。
            }
        })
    }
    var last: AgentPermissionRequest? { requests.last?.req }
    func cancelTrial() {
        let action = progress?.reply
        progress = nil
        action?(TaskTools.trialCancelOption)
    }
    /// 点确认卡上的允许（刚同意过的那张卡不会再放：直接试跑），等试跑出结果
    func runTrial(_ call: Call) {
        if !requests.isEmpty { allow() }
        spin { call.result != nil }
    }
    func allow() { requests.popLast()?.reply(TaskTools.allowOption) }
    func deny() { requests.popLast()?.reply(TaskTools.denyOption) }
    func close() { requests.popLast()?.reply(nil) }
}

final class Call { var replies = 0; var result: TaskToolResult? { didSet { replies += 1 } } }

struct Env {
    let clock: FakeClock
    let store: TaskStore
    let tools: TaskTools
    let user: FakeCaller
    let dir: URL
    let drafts: URL

    @discardableResult
    func call(_ name: String, _ args: [String: Any] = [:], key: String = "k1", wait: Bool = true) -> Call {
        let c = Call()
        let n = user.requests.count, issued = user.issued
        tools.call(name, arguments: args, key: key) { c.result = $0 }
        // 条件任务的试跑在后台：等到确认卡出来，或者已经回了
        if wait { spin { c.result != nil || user.requests.count > n || user.issued != issued } }
        return c
    }

    /// 任务目录（UUID 命名的子目录）有几个：确认前应该一个都没有
    var taskDirs: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { UUID(uuidString: $0) != nil }
    }
    var draftDirs: [String] { (try? FileManager.default.contentsOfDirectory(atPath: drafts.path)) ?? [] }
    var definitions: String { (try? String(contentsOf: dir.appendingPathComponent("tasks.json"), encoding: .utf8)) ?? "" }
}

func spin(_ timeout: TimeInterval = 10, _ until: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

func makeEnv(_ name: String, now: String = "2026-12-03 10:00", git useGit: Bool = false, withCaller: Bool = true) -> Env {
    let clock = FakeClock(date(now))
    let dir = tmp(name)
    let store = TaskStore(dir: dir, clock: clock.task, git: useGit)
    store.removeDirectory = { try? FileManager.default.removeItem(at: $0) }
    let drafts = tmp(name + "-drafts")
    let tools = TaskTools(store: store, draftsRoot: drafts)
    let user = FakeCaller()
    if withCaller { tools.caller = { _ in user.caller } }
    if useGit { store.waitForGit() }
    return Env(clock: clock, store: store, tools: tools, user: user, dir: dir, drafts: drafts)
}

func trig(_ t: [String: Any], now: String = "2026-12-03 10:00", current: TaskTrigger? = nil) -> Result<TaskTriggerDraft, TaskToolError> {
    TaskToolArgs.trigger(t, now: date(now), calendar: sh, current: current)
}
func ok(_ r: Result<TaskTriggerDraft, TaskToolError>) -> TaskTrigger? { if case .success(let d) = r { return d.trigger } else { return nil } }
func err(_ r: Result<TaskTriggerDraft, TaskToolError>) -> String? { if case .failure(let e) = r { return e.message } else { return nil } }

let cursorProbe = """
#!/bin/sh
# 讨论区新帖：第一次只记下现在看到哪了
seen=$(cat "$TAPKITE_TASK_STATE/seen" 2>/dev/null)
if [ -z "$seen" ]; then
  echo 45 > "$TAPKITE_TASK_STATE/seen"
  echo '{"hit": false, "note": "现在 45 条讨论，最新 #45"}'
  exit 0
fi
echo "{\\"hit\\": false, \\"note\\": \\"没有新的（最新还是 #${seen}）\\"}"
"""

// MARK: - 参数：换算

section("工具参数 → 触发器（好的）") {
    eq(ok(trig(["kind": "daily", "time": "09:00"])), .daily(hour: 9, minute: 0), "每天 09:00")
    eq(ok(trig(["kind": "daily", "time": "9点半"])), .daily(hour: 9, minute: 30), "「9点半」")
    eq(ok(trig(["kind": "daily", "time": "21：15"])), .daily(hour: 21, minute: 15), "全角冒号")
    eq(ok(trig(["kind": "daily", "hour": 7, "minute": "5"])), .daily(hour: 7, minute: 5), "hour / minute（数字写成字符串也收）")
    eq(ok(trig(["Kind": "Daily", "Time": "08:00"])), .daily(hour: 8, minute: 0), "键和值不分大小写")
    eq(ok(trig(["kind": "weekly", "weekdays": [3, 1, 3], "time": "18:30"])), .weekly(weekdays: [1, 3], hour: 18, minute: 30), "每周一、三（去重、排好）")
    eq(ok(trig(["kind": "weekly", "weekdays": ["周一", "星期三", "五"], "time": "10:00"])), .weekly(weekdays: [1, 3, 5], hour: 10, minute: 0), "中文星期")
    eq(ok(trig(["kind": "weekly", "weekdays": "工作日", "time": "17:30"])), .weekly(weekdays: [1, 2, 3, 4, 5], hour: 17, minute: 30), "「工作日」")
    eq(ok(trig(["kind": "weekly", "weekdays": "mon,wed", "time": "09:00"])), .weekly(weekdays: [1, 3], hour: 9, minute: 0), "英文缩写")
    eq(ok(trig(["kind": "weekly", "weekdays": [7], "time": "08:00"])), .weekly(weekdays: [7], hour: 8, minute: 0), "7 = 周日")
    // 一次性（现在是 2026-12-03 周四 10:00）
    eq(ok(trig(["kind": "once", "at": "2026-12-03 21:00"])), .once(date("2026-12-03 21:00")), "once：完整的本机时间")
    eq(ok(trig(["kind": "once", "at": "2026/12/04T09:30"])), .once(date("2026-12-04 09:30")), "once：/ 和 T 也收")
    eq(ok(trig(["kind": "once", "at": "今天 21:00"])), .once(date("2026-12-03 21:00")), "once：今天")
    eq(ok(trig(["kind": "once", "at": "明天 09:00"])), .once(date("2026-12-04 09:00")), "once：明天")
    eq(ok(trig(["kind": "once", "at": "后天 8:00"])), .once(date("2026-12-05 08:00")), "once：后天")
    eq(ok(trig(["kind": "once", "at": "今晚 9:00"])), .once(date("2026-12-03 21:00")), "once：今晚 9:00 是 21:00")
    eq(ok(trig(["kind": "once", "at": "tomorrow 07:15"])), .once(date("2026-12-04 07:15")), "once：tomorrow")
    eq(ok(trig(["kind": "once", "at": "21:00"])), .once(date("2026-12-03 21:00")), "once：只有钟点，还没到 → 今天")
    eq(ok(trig(["kind": "once", "at": "08:00"])), .once(date("2026-12-04 08:00")), "once：只有钟点，过了 → 明天")
    eq(ok(trig(["kind": "once", "at": "2026-12-04T09:00:00+08:00"])), .once(date("2026-12-04 09:00")), "once：ISO 8601 带时区")
    eq(ok(trig(["kind": "once", "in_minutes": 30])), .once(date("2026-12-03 10:30")), "once：半小时后")
    eq(ok(trig(["kind": "once", "inMinutes": "90"])), .once(date("2026-12-03 11:30")), "once：驼峰的键、字符串的数字")
    eq(ok(trig(["kind": "once", "at": "2026-12-03 09:59:30"])), .once(date("2026-12-03 09:59").addingTimeInterval(30)), "once：刚过去不到 1 分钟的算现在（马上跑）")
    eq(ok(trig(["kind": "daily_idle", "after_hour": 4])), .dailyIdle(afterHour: 4, idleMinutes: 10), "空闲：默认 10 分钟")
    eq(ok(trig(["kind": "dailyIdle", "after_hour": 22, "idle_minutes": 20])), .dailyIdle(afterHour: 22, idleMinutes: 20), "空闲：驼峰的 kind")
    // 条件
    let c1 = trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5, "filter": "是不是在问我"])
    eq(ok(c1), .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在问我")), "条件：每 5 分钟 = 300 秒、筛选")
    if case .success(let d) = c1 { eq(d.script, cursorProbe, "条件：脚本内容另外带着") }
    eq(ok(trig(["kind": "condition", "script": "#!/usr/bin/env python3\nprint('{\"hit\": false}')", "everyMinutes": 0.5 * 60])),
       .condition(TaskProbe(script: "probe.py", interval: 1800, filter: nil)), "条件：python 脚本存成 probe.py")
    eq(ok(trig(["kind": "condition", "script": "echo '{\"hit\": false, \"note\": \"x\"}'", "every_minutes": 1.5])),
       .condition(TaskProbe(script: "probe.sh", interval: 90, filter: nil)), "条件：没有 #! 存成 probe.sh，1.5 分钟 = 90 秒")
    // 修改时：没写的沿用原来的
    let cur = TaskTrigger.condition(TaskProbe(script: "probe.py", interval: 300, filter: "是不是在问我"))
    let keep = trig(["kind": "condition", "every_minutes": 60], current: cur)
    eq(ok(keep), .condition(TaskProbe(script: "probe.py", interval: 3600, filter: "是不是在问我")), "改间隔：脚本、筛选沿用原来的")
    if case .success(let d) = keep { eq(d.script, nil, "没给新脚本") }
    eq(ok(trig(["kind": "condition", "filter": ""], current: cur)), .condition(TaskProbe(script: "probe.py", interval: 300, filter: nil)), "filter 写空的 = 不再筛")
    eq(ok(trig(["kind": "condition", "filter": NSNull()], current: cur)), .condition(TaskProbe(script: "probe.py", interval: 300, filter: nil)), "filter 写 null 也是")
}

section("工具参数 → 触发器（坏的，原因回给 Agent）") {
    func bad(_ t: Any?, _ want: String, now: String = "2026-12-03 10:00", line: Int = #line) {
        let r = TaskToolArgs.trigger(t, now: date(now), calendar: sh)
        guard let m = err(r) else { failed += 1; print("  ✗ 应该不行：\(String(describing: t))（第 \(line) 行）"); return }
        check(m.contains(want), "「\(want)」：\(m)", line: line)
    }
    bad(nil, "缺 trigger")
    bad("每天九点", "缺 trigger")
    bad(["time": "09:00"], "缺 kind")
    bad(["kind": "hourly"], "不认识的 kind")
    bad(["kind": "daily"], "缺 time")
    bad(["kind": "daily", "time": "nine"], "time 要写成")
    bad(["kind": "daily", "time": "24:00"], "小时要在 0–23")
    bad(["kind": "daily", "hour": 9, "minute": 60], "分钟要在 0–59")
    bad(["kind": "weekly", "time": "09:00"], "weekly 要写 weekdays")
    bad(["kind": "weekly", "weekdays": ["周八"], "time": "09:00"], "weekdays 看不懂")
    bad(["kind": "weekly", "weekdays": [0, 1], "time": "09:00"], "星期要在 1（周一）–7（周日）")
    bad(["kind": "weekly", "weekdays": [], "time": "09:00"], "每周至少选一天")
    bad(["kind": "once"], "once 要写 at")
    bad(["kind": "once", "at": "下周找个时间"], "at 看不懂")
    bad(["kind": "once", "at": "2026-12-03 08:00"], "已经过了")
    bad(["kind": "once", "at": "2025-12-03 21:00"], "现在是 2026-12-03 10:00")
    bad(["kind": "once", "at": "2028-12-03 21:00"], "时间太远了")
    bad(["kind": "once", "in_minutes": 0], "in_minutes 要大于 0")
    bad(["kind": "daily_idle"], "after_hour")
    bad(["kind": "daily_idle", "after_hour": 4, "idle_minutes": 0], "空闲至少 1 分钟")
    bad(["kind": "daily_idle", "after_hour": 25], "小时要在 0–23")
    bad(["kind": "condition", "every_minutes": 5], "探针脚本")
    bad(["kind": "condition", "script": "   ", "every_minutes": 5], "探针脚本")
    bad(["kind": "condition", "script": cursorProbe], "every_minutes")
    bad(["kind": "condition", "script": cursorProbe, "every_minutes": 0.5], "最勤每 1 分钟")
    bad(["kind": "condition", "script": cursorProbe, "every_minutes": 2000], "最长每 1440 分钟")
    bad(["kind": "condition", "script": String(repeating: "echo x\n", count: 1300), "every_minutes": 5], "KB")
    bad(["kind": "condition", "script": String(repeating: "x\n", count: 250), "every_minutes": 5], "超过 200 行")
}

section("其它参数：原话、说明、放行") {
    func u(_ a: [String: Any]) -> String? { if case .success(let s) = TaskToolArgs.utterance(a) { return s } else { return nil } }
    func uErr(_ a: [String: Any]) -> String? { if case .failure(let e) = TaskToolArgs.utterance(a) { return e.message } else { return nil } }
    eq(u(["utterance": "  每天早上九点看看仓库有没有新 issue \n"]), "每天早上九点看看仓库有没有新 issue", "原话去掉首尾空白")
    check(uErr([:])?.contains("缺 utterance") == true, "没写原话")
    check(uErr(["utterance": "  "])?.contains("缺 utterance") == true, "原话是空的")
    check(uErr(["utterance": String(repeating: "长", count: 501)])?.contains("超过 500 字") == true, "原话太长")
    if case .failure(let e) = TaskToolArgs.note(["note": String(repeating: "长", count: 1001)]) { check(e.message.contains("超过 1000 字"), "说明太长") } else { check(false, "说明太长应该不行") }
    if case .success(let n) = TaskToolArgs.note(["note": ""]) { eq(n, nil, "空的说明 = 没写") }
    eq(TaskToolArgs.grant([:]), .absent, "没写 grant")
    eq(TaskToolArgs.grant(["grant": ""]), .readOnly, "grant 写空的 = 只读")
    eq(TaskToolArgs.grant(["grant": NSNull()]), .readOnly, "grant 写 null = 只读")
    eq(TaskToolArgs.grant(["grant": "可以直接回复到讨论区"]), .granted("可以直接回复到讨论区"), "放行")
    eq(TaskToolArgs.scriptName("#!/bin/bash\necho"), "probe.sh", "bash → probe.sh")
    eq(TaskToolArgs.scriptName("#!/usr/bin/env node\n"), "probe.js", "node → probe.js")
    eq(TaskToolArgs.scriptName("curl -s x"), "probe.sh", "没有 #! → probe.sh")
}

// MARK: - 新建

section("新建定时任务：确认前不落盘，点了允许才落盘并提交") {
    let env = makeEnv("create-timed", git: hasGit)
    let commits0 = hasGit ? git(env.dir, "rev-list", "--count", "HEAD") : ""
    let c = env.call(TaskTools.createName, ["utterance": "每天早上九点看看仓库有没有新 issue",
                                            "note": "仓库是 github.com/example/tapkite",
                                            "trigger": ["kind": "daily", "time": "09:00"]])
    eq(env.user.requests.count, 1, "放了一张确认卡")
    check(c.result == nil, "工具挂着，等用户点")
    eq(env.store.tasks.count, 0, "确认前清单里没有")
    check(!env.definitions.contains("仓库有没有新"), "确认前 tasks.json 里没有")
    eq(env.taskDirs, [], "确认前没有任务目录")
    eq(env.tools.pendingCount, 1, "等着的 1 件")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "rev-list", "--count", "HEAD"), commits0, "确认前没有提交") }
    let req = env.user.last
    eq(req?.title, "新建定时任务", "确认卡标题")
    eq(req?.rows.map(\.key) ?? [], ["做什么", "什么时候"], "卡上只有两行：做什么、什么时候")
    let body = req?.detail ?? ""
    eq(body, "做什么：每天早上九点看看仓库有没有新 issue\n什么时候：每天 09:00（下一次：明天 09:00）", "没写 summary 用原话；什么时候带下一次")
    check(!body.contains("github.com") && !body.contains("权限") && !body.contains("工作目录") && !body.contains("尚未保存"),
          "给到时候那一轮看的说明、默认只读这些不上卡")
    eq(req?.options.map(\.name) ?? [], ["建这条任务", "不建"], "两个按钮")
    eq(req?.options.map(\.kind) ?? [], ["allow_once", "reject_once"], "按钮的 kind（卡片按它排主按钮）")

    env.user.allow()
    check(c.result?.isError == false && c.result?.text.contains("任务建好了") == true, "点了允许：回 Agent 建好了：\(c.result?.text ?? "nil")")
    eq(env.store.tasks.count, 1, "清单里有了")
    let t = env.store.tasks.first
    eq(t?.def.utterance, "每天早上九点看看仓库有没有新 issue", "原话")
    eq(t?.def.trigger, .daily(hour: 9, minute: 0), "触发器")
    eq(t?.def.permission, .readOnly, "只读")
    eq(t?.def.context, TaskContext(app: "终端", bundleID: "com.apple.Terminal", excerpt: "gh issue list", note: "仓库是 github.com/example/tapkite"),
       "上下文：发起时的应用、按住处的文字，加上说明")
    eq(t?.state.nextRun, date("2026-12-04 09:00"), "下一次")
    check(c.result?.text.contains(t?.id.uuidString ?? "?") == true && c.result?.text.contains("下一次：明天 09:00") == true, "回给 Agent 的带 id 和下一次")
    check(env.definitions.contains("仓库有没有新"), "tasks.json 里有了")
    eq(env.tools.pendingCount, 0, "没有等着的了")
    if hasGit {
        env.store.waitForGit()
        let msg = git(env.dir, "log", "-1", "--format=%s")
        check(msg.hasPrefix("Agent：新建任务「每天早上九点看看仓库有没有新 issue」（每天 09:00，只读）"), "提交了：\(msg)")
        eq(git(env.dir, "status", "--porcelain"), "", "工作区干净")
    }
    let reload = TaskStore(dir: env.dir, clock: env.clock.task, git: false)
    eq(reload.tasks.map(\.def), env.store.tasks.map(\.def), "读回来一样")
}

section("新建：放行档、一次性、拒绝、卡片关了") {
    let env = makeEnv("create-more")
    let c1 = env.call(TaskTools.createName, ["utterance": "今晚再把这个文件夹理一下", "note": "这个文件夹 = ~/Downloads/项目资料",
                                             "summary": "把「项目资料」文件夹理一下",
                                             "trigger": ["kind": "once", "at": "今天 21:00"]])
    let b1 = env.user.last?.detail ?? ""
    eq(b1, "做什么：把「项目资料」文件夹理一下\n什么时候：今天 21:00 跑一次", "写了 summary：卡上用它，不用原话；一次性的不另写何时停")
    env.user.allow()
    eq(env.store.tasks.last?.def.summary, "把「项目资料」文件夹理一下", "summary 存进定义")
    check(env.definitions.contains("\"summary\""), "写进清单")
    let long = env.call(TaskTools.createName, ["utterance": "明天提醒我", "summary": String(repeating: "很长", count: 31), "trigger": ["kind": "once", "at": "明天 09:00"]])
    check(long.result?.isError == true && long.result?.text.contains("summary 超过 60 字") == true, "summary 太长：回原因，不放卡")
    check(c1.result?.text.contains("下一次：今天 21:00") == true, "回给 Agent 的：\(c1.result?.text ?? "nil")")
    eq(env.store.tasks.last?.def.trigger, .once(date("2026-12-03 21:00")), "一次性建好了")

    let c2 = env.call(TaskTools.createName, ["utterance": "讨论区有人提到我就直接回一句收到", "grant": "可以直接回复到讨论区",
                                             "trigger": ["kind": "weekly", "weekdays": "工作日", "time": "18:00"]])
    let b2 = env.user.last?.detail ?? ""
    check(b2.contains("工作日 18:00") && b2.contains("可以直接做：可以直接回复到讨论区"), "放行了动作才多一行：\(b2)")
    env.user.allow()
    check(c2.result?.isError == false, "建好")
    eq(env.store.tasks.last?.def.permission, .granted("可以直接回复到讨论区"), "放行档存下了")

    // 拒绝
    let n = env.store.tasks.count
    let c3 = env.call(TaskTools.createName, ["utterance": "每周五下午提醒我交周末值班表", "trigger": ["kind": "weekly", "weekdays": [5], "time": "15:00"]])
    env.user.deny()
    check(c3.result?.isError == false && c3.result?.text.contains("没同意") == true && c3.result?.text.contains("没有建") == true, "点了不建：\(c3.result?.text ?? "nil")")
    eq(env.store.tasks.count, n, "没建")
    // 卡片关了（回调 nil）
    let c4 = env.call(TaskTools.createName, ["utterance": "每天下午五点备份笔记", "trigger": ["kind": "daily", "time": "17:00"]])
    env.user.close()
    check(c4.result?.text.contains("没同意") == true, "卡片关了 = 没同意")
    eq(env.store.tasks.count, n, "没建")
    eq(env.tools.pendingCount, 0, "没有等着的")
    // 参数不对：不放确认卡，原因回给 Agent
    let before = env.user.requests.count
    let c5 = env.call(TaskTools.createName, ["utterance": "每天二十五点看看", "trigger": ["kind": "daily", "time": "25:00"]])
    check(c5.result?.isError == true && c5.result?.text.contains("小时要在 0–23") == true, "参数不对：直接回原因：\(c5.result?.text ?? "nil")")
    eq(env.user.requests.count, before, "没放确认卡")
    let c6 = env.call(TaskTools.createName, ["trigger": ["kind": "daily", "time": "09:00"]])
    check(c6.result?.isError == true && c6.result?.text.contains("缺 utterance") == true, "没写原话")
}

section("新建：重复的不再放卡、不再建") {
    let env = makeEnv("create-dup")
    let args: [String: Any] = ["utterance": "每天早上九点看看仓库有没有新 issue", "trigger": ["kind": "daily", "time": "09:00"]]
    let a = env.call(TaskTools.createName, args)
    let b = env.call(TaskTools.createName, args)
    eq(env.user.requests.count, 1, "同一个会话里一样的提议只放一张卡")
    check(b.result?.text.contains("已经在等用户确认了") == true, "第二次：告诉 Agent 已经在等了：\(b.result?.text ?? "nil")")
    let other = env.call(TaskTools.createName, args, key: "k2")
    eq(env.user.requests.count, 2, "另一个会话的照样放卡")
    env.user.deny()
    check(other.result != nil, "另一个会话的回了")
    env.user.allow()
    check(a.result?.text.contains("建好了") == true, "第一次的建好了")
    let c = env.call(TaskTools.createName, args)
    check(c.result?.text.contains("已经有一条一样的任务了") == true && c.result?.text.contains(env.store.tasks[0].id.uuidString) == true, "已经有了：不再建：\(c.result?.text ?? "nil")")
    eq(env.store.tasks.count, 1, "还是 1 条")
}

section("等不及：先回「还在等」，之后点了照样生效、结果捎给 Agent") {
    let env = makeEnv("create-late")
    env.user.replyWithin = 0.2
    let c = env.call(TaskTools.createName, ["utterance": "每天晚上十点提醒我关掉测试服务器", "trigger": ["kind": "daily", "time": "22:00"]])
    check(c.result == nil, "刚放卡时还挂着")
    spin(3) { c.result != nil }
    check(c.result?.isError == false && c.result?.text.contains("用户还没点") == true && c.result?.text.contains("不要再提一遍") == true,
          "到点先回还在等：\(c.result?.text ?? "nil")")
    eq(env.store.tasks.count, 0, "还没建")
    eq(env.user.requests.count, 1, "确认卡还在")
    env.user.allow()
    eq(env.store.tasks.count, 1, "后来点了允许：照样建好")
    eq(env.user.notes.count, 1, "结果捎给 Agent")
    check(env.user.notes.first?.hasPrefix("【任务】刚才那张「新建定时任务」的确认卡，用户后来点了：用户确认了，任务建好了") == true, "捎的话：\(env.user.notes.first ?? "nil")")
    // 后来点了不建
    let d = env.call(TaskTools.createName, ["utterance": "每周一早上整理下载文件夹", "trigger": ["kind": "weekly", "weekdays": [1], "time": "09:00"]])
    spin(3) { d.result != nil }
    env.user.deny()
    eq(env.store.tasks.count, 1, "后来点了不建：没建")
    check(env.user.notes.last?.contains("没有建") == true, "也捎给 Agent")
}

// MARK: - 条件任务

section("条件任务：确认卡上没有脚本，点了建才试跑，跑通直接建好，脚本和游标搬进任务目录并提交") {
    let env = makeEnv("create-cond", git: hasGit)
    let c = env.call(TaskTools.createName, ["utterance": "讨论区有人提到我就帮我先看看，让我决定怎么回",
                                            "summary": "讨论区有人提到你时先帮你看一遍",
                                            "note": "讨论区是 https://github.com/example/tapkite/discussions",
                                            "trigger": ["kind": "condition", "script": cursorProbe, "every_minutes": 10, "filter": "是不是在问我"]])
    eq(env.user.requests.count, 1, "先放确认卡")
    check(c.result == nil, "挂着等用户点")
    check(env.user.progress == nil && env.user.issued == 0 && env.draftDirs.isEmpty && env.taskDirs.isEmpty, "点之前不试跑、无草稿、无落盘")
    let req = env.user.last
    eq(req?.title, "新建条件任务", "标题")
    eq(req?.rows.map(\.key) ?? [], ["做什么", "什么时候", "先判断"], "卡上三行")
    let body = req?.detail ?? ""
    eq(body, "做什么：讨论区有人提到你时先帮你看一遍\n什么时候：每 10 分钟在这台 Mac 上查一次，有新情况才处理；一直盯着\n先判断：是不是在问我", "卡上写的")
    check(!body.contains("#!/bin/sh") && !body.contains("TAPKITE_TASK_STATE") && !body.contains("脚本") && !body.contains("github.com") && !body.contains("权限"),
          "卡上没有脚本、说明、权限")
    eq(req?.options.map(\.name) ?? [], ["建这条任务", "不建"], "只有建 / 不建")
    eq(env.store.tasks.count, 0, "确认前清单里没有")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "status", "--porcelain"), "", "确认前仓库里没有改动") }

    env.user.runTrial(c)
    eq(env.user.requests.count, 0, "试跑通过后没有第二张确认卡")
    eq(env.user.closed, ["试跑通过，任务建好了"], "「正在试跑」那张卡收尾的一句")
    check(c.result?.isError == false && c.result?.text.contains("试跑通过，未发现新内容") == true && c.result?.text.contains("任务建好了") == true
          && c.result?.text.contains("每 10 分钟在本机跑一次探针") == true, "建好了：\(c.result?.text ?? "nil")")
    eq(c.replies, 1, "只回一次")
    guard let t = env.store.tasks.first else { check(false, "应该建好了"); return }
    eq(t.def.trigger, .condition(TaskProbe(script: "probe.sh", interval: 600, filter: "是不是在问我")), "触发器")
    let script = env.store.taskDir(t.id).appendingPathComponent("probe.sh")
    eq(try? String(contentsOf: script, encoding: .utf8), cursorProbe, "脚本搬进了任务目录")
    check(FileManager.default.isExecutableFile(atPath: script.path), "有 #!：给了执行权限")
    eq((try? String(contentsOf: env.store.probeStateDir(t.id).appendingPathComponent("seen"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
       "45", "试跑留下的游标一起搬过去（建好时已有的算看过了）")
    eq(env.draftDirs, [], "草稿清掉了")
    eq(env.tools.pendingCount, 0, "没有等着的了")
    // 搬过去的游标真能接着用
    let again = ShellProbeRunner.runSync(script: script, dir: env.store.taskDir(t.id), state: env.store.probeStateDir(t.id), taskID: t.id, timeout: 10)
    eq(again, .miss(note: "没有新的（最新还是 #45）"), "之后照常跑：接着用游标")
    if hasGit {
        env.store.waitForGit()
        let tracked = git(env.dir, "ls-files").split(separator: "\n").map(String.init)
        check(tracked.contains("\(t.id.uuidString)/probe.sh") && tracked.contains("tasks.json"), "定义和探针进了 git：\(tracked)")
        check(!tracked.contains { $0.contains("/state/") }, "游标不进 git")
        check(git(env.dir, "log", "-1", "--format=%s").hasPrefix("Agent：新建任务「讨论区有人提到我就帮我先看看"), "一个提交")
        eq(git(env.dir, "status", "--porcelain"), "", "工作区干净")
    }
}

section("条件任务：试跑失败 / 看不出读到了东西 → 不建、不留草稿，原因回给 Agent") {
    let env = makeEnv("create-cond-bad", git: hasGit)
    func attempt(_ script: String, _ want: String, line: Int = #line) {
        let c = env.call(TaskTools.createName, ["utterance": "有人提到我就看看", "trigger": ["kind": "condition", "script": script, "every_minutes": 5]])
        env.user.runTrial(c)
        check(c.result?.isError == true && c.result?.text.contains(want) == true && c.result?.text.contains("没有创建任务") == true,
              "「\(want)」：\(c.result?.text ?? "nil")", line: line)
        eq(env.user.requests.count, 0, "没有别的确认卡", line: line)
        check(c.result?.text.contains("gh: not logged in") == false && c.result?.text.contains("PRIVATE_OUTPUT_MARKER") == false, "不把脚本原始输出发送给模型")
        check(env.user.closed.last == "试了一次没通过，没有创建任务", "卡上收尾的一句是给用户看的：\(env.user.closed.last ?? "nil")", line: line)
    }
    attempt("#!/bin/sh\necho 'gh: not logged in' >&2\nexit 4\n", "探针试跑没通过：退出码 4")
    attempt("#!/bin/sh\necho ok\n", "最后一行不是 JSON 对象")
    attempt("#!/bin/sh\necho '{\"hit\": false}'\n", "看不出读到了东西")
    attempt("echo '{\"hit\": true, \"items\": []}'\n", "看不出读到了东西")
    attempt("#!/bin/sh\necho '{\"hit\": \"no\"}'\n", "缺少 hit")
    attempt("#!/bin/sh\necho 'PRIVATE_OUTPUT_MARKER'\n", "最后一行不是 JSON 对象")
    attempt("#!/bin/sh\n/usr/bin/head -c 280000 /dev/zero\n", "输出过长")
    // 超时：用短的试跑时限
    env.tools.probeTimeout = 0.3
    attempt("#!/bin/sh\nsleep 5\necho '{\"hit\": false, \"note\": \"x\"}'\n", "没跑完")
    env.tools.probeTimeout = 20
    eq(env.store.tasks.count, 0, "一条都没建")
    eq(env.taskDirs, [], "没有任务目录")
    eq(env.draftDirs, [], "没留草稿")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "status", "--porcelain"), "", "仓库里没有改动") }
    // 试跑现在就命中：照样能建，回给 Agent 的只说命中了几项
    let c = env.call(TaskTools.createName, ["utterance": "下载文件夹多了安装包就提醒我",
                                            "trigger": ["kind": "condition", "script": "echo '{\"hit\": true, \"items\": [\"a.dmg\", \"b.pkg\"], \"note\": \"2 个安装包\"}'", "every_minutes": 30]])
    env.user.runTrial(c)
    let text = c.result?.text ?? ""
    check(c.result?.isError == false && text.contains("命中 2 项") && !text.contains("a.dmg"), "只汇总命中件数，不回显内容：\(text)")
    let t = env.store.tasks[0]
    check(!FileManager.default.isExecutableFile(atPath: env.store.taskDir(t.id).appendingPathComponent("probe.sh").path), "没有 #! 的不给执行权限（交给 /bin/sh）")
}

func trialArgs(_ script: String = cursorProbe) -> [String: Any] {
    ["utterance": "只在离线样本中检查", "trigger": ["kind": "condition", "script": script, "every_minutes": 10]]
}

/// 仅观察注入的试跑请求，不运行真实任务或访问应用资料。
final class TrialRecorder {
    private let lock = NSLock()
    private var count = 0
    private var outcomes: [TaskProbeOutcome]
    var launches: Int { lock.withLock { count } }

    /// outcomes：依次返回这几个结果，用完了返回「没有新的」
    init(_ env: Env, delay: TimeInterval = 0, outcomes: [TaskProbeOutcome] = [], action: ((URL, URL) -> Void)? = nil) {
        self.outcomes = outcomes
        env.tools.runProbe = { [self] script, _, state, _, _ in
            let next: TaskProbeOutcome = lock.withLock {
                count += 1
                return self.outcomes.isEmpty ? .miss(note: "仅供检测的输出，不应带回对话") : self.outcomes.removeFirst()
            }
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            action?(script, state)
            return next
        }
    }
}

section("没点建、点了不建、关卡、缺少交互界面、点之前情况变了、一开始就取消：一律不运行脚本") {
    for mode in ["wait", "deny", "close", "wrong", "unattended", "no-ui", "lost", "context", "cancel"] {
        let env = makeEnv("trial-" + mode, withCaller: mode != "unattended")
        let rec = TrialRecorder(env)
        if mode == "cancel" { env.user.cancelAtStart = true }
        let c = env.call(TaskTools.createName, trialArgs())
        let stale = env.user.requests.last?.reply
        if mode != "unattended" { eq(env.user.requests.count, 1, mode + "：放了确认卡") }
        switch mode {
        case "wait": RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        case "deny": env.user.deny()
        case "close": env.user.close()
        case "wrong": env.user.requests.popLast()?.reply(TaskTools.trialCancelOption)
        case "no-ui": env.user.unavailable = true; env.user.allow()
        case "lost": env.tools.caller = { _ in nil }; env.user.allow()
        case "context": env.user.context?.excerpt = "换了会话"; env.user.allow()
        case "cancel": env.user.allow()
        default: break
        }
        if mode == "wait" {
            check(c.result == nil && rec.launches == 0 && env.draftDirs.isEmpty && env.user.issued == 0, "没点之前什么都不跑、不落草稿")
            env.user.deny()
        }
        spin(2) { c.result != nil }
        if mode != "wait" { stale?(TaskTools.allowOption) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        eq(c.replies, 1, mode + "：只回复一次")
        eq(rec.launches, 0, mode + "：未调用试跑")
        eq(env.tools.pendingCount, 0, mode + "：无遗留提议")
        check(env.user.requests.isEmpty && env.store.tasks.isEmpty && env.taskDirs.isEmpty && env.draftDirs.isEmpty, mode + "：无确认卡、任务或草稿")
        if ["deny", "close", "wrong"].contains(mode) {
            check(c.result?.isError == false && c.result?.text.contains("没同意") == true && c.result?.text.contains("不要自己去运行那段探针脚本") == true,
                  mode + "：告诉 Agent 没同意、不要自己去跑：\(c.result?.text ?? "nil")")
        }
        if mode == "cancel" { check(c.result?.text.contains("取消了试跑") == true, "取消：\(c.result?.text ?? "nil")") }
    }
}

section("点一次只试跑一次：重复提出、迟到和重入的回调都无效；等不及先回 Agent，结果捎过去") {
    let script = cursorProbe + "\n# trailing spaces  \n\n"
    for mode in ["save", "delay"] {
        let env = makeEnv("trial-duplicate-" + mode)
        let rec = TrialRecorder(env, delay: 0.18)
        if mode == "delay" { env.user.replyWithin = 0.10 }
        let args = trialArgs(script)
        let c = env.call(TaskTools.createName, args)
        func duplicate() {
            let again = env.call(TaskTools.createName, args, wait: false)
            check(again.result?.text.contains("不要再提一遍") == true && env.tools.pendingCount == 1, "相同提议只保留一个")
        }
        duplicate()
        let stale = env.user.requests.last?.reply
        env.user.allow()
        stale?(TaskTools.allowOption)
        stale?(nil)
        spin(2) { env.user.progress != nil }
        eq(env.user.progress?.req.title, "正在试跑", "点了之后放一张「正在试跑」")
        eq(env.user.progress?.req.options.map(\.name), ["取消"], "试跑中只能取消")
        let late = env.user.progress?.reply
        duplicate()
        spin(2) { !env.store.tasks.isEmpty }
        late?(TaskTools.trialCancelOption)
        stale?(TaskTools.allowOption)
        eq(rec.launches, 1, "只试跑一次")
        eq(env.user.closed, ["试跑通过，任务建好了"], "主动收卡同步回调 nil 不误撤销，不重复收卡")
        eq(env.user.requests.count, 0, "没有第二张确认卡")
        eq(env.store.tasks.count, 1, "建好一条")
        if let task = env.store.tasks.first, let url = env.store.scriptURL(task) {
            eq(try? Data(contentsOf: url), Data(script.utf8), "落盘脚本字节和提出的一致（末尾空白也在）")
        }
        eq(c.replies, 1, mode + "：只回复一次")
        eq(env.user.notes.count, mode == "delay" ? 1 : 0, mode + "：等不及的补送一次结果")
        if mode == "delay" {
            check(c.result?.text.contains("正在本机试跑") == true && c.result?.text.contains("不要重复提出") == true, "到点先回正在试跑：\(c.result?.text ?? "nil")")
            check(env.user.notes.first?.hasPrefix("【任务】刚才那张「新建条件任务」的确认卡，用户后来点了：试跑通过") == true
                  && env.user.notes.first?.contains("任务建好了") == true, "捎的话：\(env.user.notes.first ?? "nil")")
        } else {
            check(c.result?.text.contains("任务建好了") == true && c.result?.text.contains("仅供检测") == false, "直接回建好了，不带探针输出")
        }
        check(env.draftDirs.isEmpty && env.tools.pendingCount == 0, "释放临时目录与提议")
    }
}

section("试跑没通过：同意过的这张卡，改好脚本再提不用再问（最多再试 2 次）；卡上内容变了、换了会话、过期了、取消过的重新问") {
    func args(_ n: Int, summary: String = "有人提到你时先看一遍") -> [String: Any] {
        ["utterance": "有人提到我就看看", "summary": summary,
         "trigger": ["kind": "condition", "script": "#!/bin/sh\n# 第 \(n) 版\n", "every_minutes": 5]]
    }
    let env = makeEnv("trial-consent")
    let rec = TrialRecorder(env, outcomes: [.failed("退出码 4"), .failed("退出码 4"), .failed("退出码 4")])
    let c1 = env.call(TaskTools.createName, args(1))
    eq(env.user.requests.count, 1, "第一次：放确认卡")
    env.user.runTrial(c1)
    check(c1.result?.isError == true && c1.result?.text.contains("探针试跑没通过：退出码 4") == true
          && c1.result?.text.contains("用户已经在确认卡上同意了") == true && c1.result?.text.contains("还能这样再试 2 次") == true,
          "没通过：告诉 Agent 改好再提不用再问：\(c1.result?.text ?? "nil")")
    let c2 = env.call(TaskTools.createName, args(2))
    eq(env.user.requests.count, 0, "改了脚本、别的原样再提：不再放确认卡")
    env.user.runTrial(c2)
    check(c2.result?.isError == true && c2.result?.text.contains("还能这样再试 1 次") == true && rec.launches == 2, "直接再试了一次：\(c2.result?.text ?? "nil")")
    let c3 = env.call(TaskTools.createName, args(3))
    eq(env.user.requests.count, 0, "第二次再试：也不问")
    env.user.runTrial(c3)
    check(c3.result?.isError == true && c3.result?.text.contains("不会再问用户") == false && rec.launches == 3, "再试的次数用完：不再许诺不问：\(c3.result?.text ?? "nil")")
    let c4 = env.call(TaskTools.createName, args(4))
    eq(env.user.requests.count, 1, "次数用完了：重新问用户")
    env.user.runTrial(c4)
    check(c4.result?.isError == false && env.store.tasks.count == 1 && rec.launches == 4, "这次通过：建好：\(c4.result?.text ?? "nil")")
    eq(env.store.tasks.first.flatMap { env.store.scriptURL($0) }.flatMap { try? String(contentsOf: $0, encoding: .utf8) }, "#!/bin/sh\n# 第 4 版\n", "存下的是最后通过的那一版")

    // 卡上的内容变了、另一个会话：同意不算数
    let other = makeEnv("trial-consent-other")
    let rec2 = TrialRecorder(other, outcomes: [.failed("退出码 4")])
    let d1 = other.call(TaskTools.createName, args(1))
    other.user.runTrial(d1)
    _ = other.call(TaskTools.createName, args(2, summary: "有人提到你时直接替你回"))
    eq(other.user.requests.count, 1, "做什么变了：重新问")
    other.user.deny()
    var changed = args(2)
    changed["trigger"] = ["kind": "condition", "script": "#!/bin/sh\n", "every_minutes": 1]
    _ = other.call(TaskTools.createName, changed)
    eq(other.user.requests.count, 1, "多久查一次变了：重新问")
    other.user.deny()
    var granted = args(2)
    granted["grant"] = "可以直接回复"
    _ = other.call(TaskTools.createName, granted)
    eq(other.user.requests.count, 1, "多放行了动作：重新问")
    other.user.deny()
    _ = other.call(TaskTools.createName, args(2), key: "k2")
    eq(other.user.requests.count, 1, "另一个会话：重新问")
    other.user.deny()
    eq(rec2.launches, 1, "这几次都没有运行脚本")
    let d2 = other.call(TaskTools.createName, args(2))
    eq(other.user.requests.count, 0, "原来那个会话、卡上内容一样：还是不用问")
    other.user.runTrial(d2)
    check(d2.result?.isError == false && rec2.launches == 2, "直接试跑、建好")

    // 过期了、用户取消过：重新问
    let late = makeEnv("trial-consent-late")
    _ = TrialRecorder(late, outcomes: [.failed("退出码 4")])
    late.tools.consentLifetime = 0.05
    let e1 = late.call(TaskTools.createName, args(1))
    late.user.runTrial(e1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    _ = late.call(TaskTools.createName, args(2))
    eq(late.user.requests.count, 1, "同意过期了：重新问")
    late.user.deny()
    let cancel = makeEnv("trial-consent-cancel")
    let rec4 = TrialRecorder(cancel)
    cancel.user.cancelAtStart = true
    let f1 = cancel.call(TaskTools.createName, args(1))
    cancel.user.runTrial(f1)
    check(f1.result?.text.contains("取消了试跑") == true && f1.result?.text.contains("不会再问用户") == false, "取消：不许诺再试")
    cancel.user.cancelAtStart = false
    _ = cancel.call(TaskTools.createName, args(2))
    eq(cancel.user.requests.count, 1, "用户取消过：重新问")
    eq(rec4.launches, 0, "取消的那次没有运行脚本")
}

section("试跑期间校验文件、上下文、进程环境及来源任务：变了就不建、不改") {
    for mode in ["inside", "mode", "link", "context", "environment", "closed"] {
        let env = makeEnv("trial-mutation-" + mode)
        let marker = "TAPKITE_TRIAL_TEST_" + UUID().uuidString
        defer { if mode == "environment" { unsetenv(marker) } }
        let rec = TrialRecorder(env) { script, _ in
            switch mode {
            case "inside": try? Data("内容已换".utf8).write(to: script)
            case "mode": chmod(script.path, 0o600)
            case "link":
                let other = env.dir.appendingPathComponent("other")
                try? FileManager.default.moveItem(at: script, to: other)
                try? FileManager.default.createSymbolicLink(at: script, withDestinationURL: other)
            case "context": DispatchQueue.main.sync { env.user.context?.excerpt = "另一份上下文" }
            case "environment": setenv(marker, "sample", 1)
            default: DispatchQueue.main.sync { env.tools.caller = { _ in nil } }
            }
        }
        let c = env.call(TaskTools.createName, trialArgs())
        env.user.runTrial(c)
        eq(rec.launches, 1, mode + "：试跑一次")
        check(c.result?.isError == true && c.replies == 1, mode + "：状态变化明确报错，不擅自重试：\(c.result?.text ?? "nil")")
        check(env.draftDirs.isEmpty && env.taskDirs.isEmpty && env.store.tasks.isEmpty, mode + "：清理草稿，不落盘")
    }
    let env = makeEnv("trial-stale-edit")
    let rec = TrialRecorder(env)
    let one = cursorProbe + "\n# é"
    let two = cursorProbe + "\n# e\u{301}"
    let create = env.call(TaskTools.createName, trialArgs(one))
    env.user.runTrial(create)
    guard let old = env.store.tasks.first, let original = env.store.scriptURL(old) else { check(false, "已创建样本"); return }
    let id = old.id.uuidString
    let rename = env.call(TaskTools.updateName, ["id": id, "utterance": "只改任务名称", "trigger": ["kind": "condition", "script": one]])
    check(env.user.last?.title == "修改任务" && env.user.last?.rows.contains { $0.key == "怎么查" } == false, "改名时重复提交原脚本，不算换了查法")
    env.user.allow()
    check(rename.result?.isError == false && rec.launches == 1, "普通更名未再运行")
    let args: [String: Any] = ["id": id, "trigger": ["kind": "condition", "script": two]]
    let change = env.call(TaskTools.updateName, args)
    check(env.user.last?.rows.contains { $0.key == "怎么查" } == true, "规范等价但字节不同的脚本算换了，要确认")
    env.store.setEnabled(old.id, false, by: .agent)
    env.user.runTrial(change)
    check(change.result?.isError == true && env.store.task(old.id)?.def.enabled == false && rec.launches == 1, "点之前任务已变：不试跑、不改，保留新状态")
    eq(try? Data(contentsOf: original), Data(one.utf8), "原脚本保留")
    _ = TrialRecorder(env) { _, _ in try? Data((one + "\n").utf8).write(to: original) }
    let changed = env.call(TaskTools.updateName, args)
    env.user.runTrial(changed)
    check(changed.result?.isError == true && env.draftDirs.isEmpty, "试跑期间原脚本被改了，放弃覆盖")
    eq(try? Data(contentsOf: original), Data((one + "\n").utf8), "外部编辑保留")
}

section("保存脚本时重名文件、运行记录及其它目录不受影响") {
    let env = makeEnv("trial-existing-files")
    let rec = TrialRecorder(env)
    let create = env.call(TaskTools.createName, trialArgs())
    env.user.runTrial(create)
    guard let t = env.store.tasks.first, let original = env.store.scriptURL(t) else { check(false, "创建样本"); return }
    let collision = env.store.taskDir(t.id).appendingPathComponent("probe.applescript")
    let sample = Data("保留已有文件".utf8)
    try? sample.write(to: collision)
    let next = "#!/usr/bin/osascript\nreturn \"{\\\"hit\\\": false, \\\"note\\\": \\\"as\\\"}\"\n"
    let args: [String: Any] = ["id": t.id.uuidString, "trigger": ["kind": "condition", "script": next]]
    let edit = env.call(TaskTools.updateName, args)
    env.user.runTrial(edit)
    check(edit.result?.isError == true && env.store.task(t.id)?.def == t.def, "目标重名则不改原任务")
    eq(try? Data(contentsOf: original), Data(cursorProbe.utf8), "原脚本完整")
    eq(try? Data(contentsOf: collision), sample, "其它文件完整")
    check(env.draftDirs.isEmpty && rec.launches == 2, "不自动重试")
    let state = env.store.probeStateDir(t.id)
    let record = state.appendingPathComponent(".tapkite")
    try? FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
    try? sample.write(to: record.appendingPathComponent("runs.jsonl"))
    var copiedHistory: Bool?
    let rec2 = TrialRecorder(env) { _, state in
        copiedHistory = FileManager.default.fileExists(atPath: state.appendingPathComponent(".tapkite").path)
    }
    let retry = env.call(TaskTools.updateName, args)
    env.user.runTrial(retry)
    eq(copiedHistory, false, "试跑用的那份进度里不复制历史记录")
    eq(rec2.launches, 1, "这次试跑了")
    let link = state.appendingPathComponent("alias")
    try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
    let invalid = env.call(TaskTools.updateName, args)
    env.user.runTrial(invalid)
    check(invalid.result?.isError == true && env.user.requests.isEmpty, "进度中有链接，拒绝试跑")
    check(rec2.launches == 1 && env.draftDirs.isEmpty && env.store.task(t.id)?.def == t.def, "不读取链接、不运行、不改原任务")
}

section("真实离线试跑进程：取消、关卡、超时、组长提前退出都只清理自有组") {
    let witness = Process()
    witness.executableURL = URL(fileURLWithPath: "/bin/sleep")
    witness.arguments = ["2.5"]
    do { try witness.run() } catch { check(false, "无法启动本测试自己的旁路进程"); return }
    defer {
        witness.waitUntilExit()
        eq(witness.terminationStatus, 0, "旁路进程正常自行退出")
    }
    let sample = """
    #!/bin/sh
    /bin/sleep 5 &
    child=$!
    echo "$$ $child" > "$TAPKITE_TASK_STATE/ids"

    """
    for mode in ["cancel", "dismiss", "timeout", "leader"] {
        let env = makeEnv("trial-process-" + mode)
        env.tools.probeTimeout = mode == "timeout" ? 0.45 : 2
        let suffix = mode == "leader" ? "/bin/sleep 0.15\necho '{\"hit\":false,\"note\":\"本地结果\"}'\n" : "wait \"$child\"\n"
        let c = env.call(TaskTools.createName, trialArgs(sample + suffix))
        let start = Date()
        env.user.allow()
        var ids: [pid_t] = []
        spin(1.2) {
            guard let dir = env.draftDirs.first,
                  let raw = try? String(contentsOf: env.drafts.appendingPathComponent(dir + "/state/ids"), encoding: .utf8) else { return false }
            ids = raw.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
            return ids.count == 2
        }
        guard ids.count == 2 else { check(false, mode + "：没有取到本次试跑的进程标识"); env.user.cancelTrial(); return }
        check(ids[0] > 1 && ids[1] > 1 && ids[0] != ids[1] && getpgid(ids[0]) == ids[0] && getpgid(ids[1]) == ids[0],
              mode + "：组长和子进程均属于独立试跑组")
        check(ids[0] != getpgrp() && ids[0] != getpgid(witness.processIdentifier), "与测试和旁路进程隔离")
        if mode == "cancel" { env.user.cancelTrial() }
        if mode == "dismiss" {
            let reply = env.user.progress?.reply
            env.user.progress = nil
            reply?(nil)
        }
        spin(1.3) { c.result != nil }
        if mode == "leader" {
            check(c.result?.isError == false && env.store.tasks.count == 1, "组长退出时不会被仍持有输出管道的子进程卡住，照样建好：\(c.result?.text ?? "nil")")
        } else {
            let reason = mode == "timeout" ? "没跑完" : "取消了试跑"
            check(c.result?.text.contains(reason) == true && env.user.requests.isEmpty, mode + "：明确结果：\(c.result?.text ?? "nil")")
            check(env.taskDirs.isEmpty && env.store.tasks.isEmpty, mode + "：没有建")
        }
        spin(0.3) { ids.allSatisfy { getpgid($0) == -1 && errno == ESRCH } }
        check(ids.allSatisfy { getpgid($0) == -1 && errno == ESRCH }, mode + "：本次试跑组长与子进程都已退出")
        check(Date().timeIntervalSince(start) < 1.5 && witness.isRunning, mode + "：及时收尾，旁路进程仍在运行")
        check(env.draftDirs.isEmpty && c.replies == 1, mode + "：清理完整且只回一次")
    }
}

// MARK: - 没人看着

section("没人看着的会话：只能列出") {
    let env = makeEnv("unattended", withCaller: false)
    let t = env.store.add(utterance: "每天九点看看仓库", trigger: .daily(hour: 9, minute: 0), by: .user)!
    for (name, args) in [(TaskTools.createName, ["utterance": "每天十点", "trigger": ["kind": "daily", "time": "10:00"]] as [String: Any]),
                         (TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "daily", "time": "10:00"]]),
                         (TaskTools.disableName, ["id": t.id.uuidString]),
                         (TaskTools.enableName, ["id": t.id.uuidString]),
                         (TaskTools.deleteName, ["id": t.id.uuidString])] {
        let c = env.call(name, args)
        check(c.result?.isError == true && c.result?.text.contains("没有人看着") == true, "\(name)：不行")
    }
    eq(env.store.tasks.map(\.def), [t.def], "什么都没变")
    let l = env.call(TaskTools.listName)
    check(l.result?.isError == false && l.result?.text.contains("每天九点看看仓库") == true, "列出可以")
    let x = env.call("tapkite_task_run_now", [:])
    check(x.result?.isError == true, "不认识的工具")
}

// MARK: - 列出、停用、启用

section("列出、停用、启用（直接生效）") {
    let env = makeEnv("list", git: hasGit)
    let empty = env.call(TaskTools.listName)
    eq(empty.result?.text, "【任务】现在一条任务都没有。", "空的")
    let a = env.store.add(utterance: "每天早上九点看看仓库有没有新 issue", context: TaskContext(note: "仓库是 github.com/example/tapkite"),
                          trigger: .daily(hour: 9, minute: 0), by: .agent)!
    let b = env.store.add(utterance: "讨论区有人提到我就看看", trigger: .condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是在问我")),
                          permission: .granted("可以直接回复"), by: .agent)!
    env.store.updateState(a.id) { $0.lastRun = date("2026-12-03 09:00"); $0.lastOK = true; $0.lastSummary = "有 2 个新 issue" }
    env.store.recordProbe(b.id, .miss(note: "没有新的"))
    env.store.waitForGit()   // 提交在后台排着做：不等的话几次改动会并进同一个提交
    let l = env.call(TaskTools.listName).result?.text ?? ""
    check(l.contains("共 2 条任务（启用 2 条）"), "条数：\(l)")
    check(l.contains("id \(a.id.uuidString)") && l.contains("id \(b.id.uuidString)"), "带完整 id")
    check(l.contains("每天 09:00 · 只读 · 启用 · 下一次 明天 09:00"), "时间、权限、启用、下一次")
    check(l.contains("说明：仓库是 github.com/example/tapkite"), "说明")
    check(l.contains("上次 今天 09:00 成：有 2 个新 issue"), "上次的结果")
    check(l.contains("条件：每 5 分钟跑一次探针，再筛一道：是不是在问我 · 已放行：可以直接回复"), "条件任务、放行档")
    check(l.contains("最近一次探针 今天 10:00：没有新的"), "最近一次探针")
    check(l.contains("探针脚本：" + env.store.taskDir(b.id).appendingPathComponent("probe.sh").path), "探针脚本的位置")
    // 没跑成正在补救的、需要处理的：用户问起时 Agent 答得上来
    env.store.updateState(a.id) { $0.recovery = TaskRecovery(step: .retry, retryAt: date("2026-12-03 10:10"), failures: []) }
    env.store.updateState(b.id) { $0.attention = TaskAttention(since: date("2026-12-03 08:00"), why: "连着两次没跑成，Agent 查过也没修好", conversation: nil) }
    let l2 = env.call(TaskTools.listName).result?.text ?? ""
    check(l2.contains("上次没跑成，今天 10:10 自动重试一次"), "等重试：\(l2)")
    check(l2.contains("需要处理（今天 08:00 汇报过）：连着两次没跑成，Agent 查过也没修好"), "需要处理")
    env.store.updateState(a.id) { $0.recovery = nil }
    env.store.updateState(b.id) { $0.attention = nil }

    let d = env.call(TaskTools.disableName, ["id": a.id.uuidString])
    check(d.result?.text.contains("停用了「每天早上九点看看仓库有没有新 issue」") == true, "停用：\(d.result?.text ?? "nil")")
    eq(env.store.task(a.id)?.def.enabled, false, "停用了")
    eq(env.store.task(a.id)?.state.nextRun, nil, "没有下一次")
    eq(env.user.requests.count, 0, "停用不用确认")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "log", "-1", "--format=%s"), "Agent：改了任务「每天早上九点看看仓库有没有新 issue」：停用", "提交") }
    let d2 = env.call(TaskTools.disableName, ["id": a.id.uuidString])
    check(d2.result?.text.contains("本来就停用着") == true, "再停一次：本来就停用着")
    // 用 id 开头几位也行
    let e = env.call(TaskTools.enableName, ["id": String(a.id.uuidString.prefix(8)).lowercased()])
    check(e.result?.text.contains("启用了") == true && e.result?.text.contains("下一次 明天 09:00") == true, "启用（id 写开头几位、小写也行）：\(e.result?.text ?? "nil")")
    eq(env.store.task(a.id)?.def.enabled, true, "启用了")
    eq(env.store.task(a.id)?.state.nextRun, date("2026-12-04 09:00"), "下一次重新算")
    let bad = env.call(TaskTools.disableName, ["id": "nope"])
    check(bad.result?.isError == true && bad.result?.text.contains("没有 id 是「nope」的任务") == true, "对不上的 id")
    let none = env.call(TaskTools.disableName, [:])
    check(none.result?.isError == true && none.result?.text.contains("缺 id") == true, "没写 id")
    // 一次性已经跑过的：启用也不会再跑
    let o = env.store.add(utterance: "中午提醒我换墨盒", trigger: .once(date("2026-12-03 12:00")), by: .agent)!
    env.store.updateState(o.id) { $0.lastRun = date("2026-12-03 12:00") }
    env.store.setEnabled(o.id, false, by: .tapkite)
    env.clock.t = date("2026-12-03 13:00")
    let oe = env.call(TaskTools.enableName, ["id": o.id.uuidString])
    check(oe.result?.isError == true && oe.result?.text.contains("已经在 今天 12:00 跑过了") == true, "跑过的一次性：不启用，告诉 Agent 改时间：\(oe.result?.text ?? "nil")")
    eq(env.store.task(o.id)?.def.enabled, false, "还是停用")
}

// MARK: - 修改、删除

section("修改：先确认，点了才改并提交") {
    let env = makeEnv("update", git: hasGit)
    let a = env.store.add(utterance: "每天早上九点看看仓库有没有新 issue", trigger: .daily(hour: 9, minute: 0), by: .agent)!
    env.store.waitForGit()
    let c = env.call(TaskTools.updateName, ["id": a.id.uuidString, "trigger": ["kind": "daily", "time": "07:30"]])
    let body = env.user.last?.detail ?? ""
    eq(env.user.last?.title, "修改任务", "标题")
    eq(body, "做什么：每天早上九点看看仓库有没有新 issue\n什么时候：每天 09:00 → 每天 07:30（下一次：明天 07:30）", "变了的写成原来 → 改成，没变的不多写：\(body)")
    eq(env.user.last?.options.map(\.name) ?? [], ["就这么改", "不改"], "按钮")
    eq(env.store.task(a.id)?.def.trigger, .daily(hour: 9, minute: 0), "确认前没改")
    env.user.allow()
    check(c.result?.text.contains("改好了") == true && c.result?.text.contains("每天 07:30") == true, "改好了：\(c.result?.text ?? "nil")")
    eq(env.store.task(a.id)?.def.trigger, .daily(hour: 7, minute: 30), "改了")
    eq(env.store.task(a.id)?.state.nextRun, date("2026-12-04 07:30"), "下一次重新算")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "log", "-1", "--format=%s"), "Agent：改了任务「每天早上九点看看仓库有没有新 issue」：触发改成每天 07:30", "提交") }
    // 放行、收回放行；不改的不放卡
    let g = env.call(TaskTools.updateName, ["id": a.id.uuidString, "grant": "可以直接给新 issue 打标签", "note": "仓库是 github.com/example/tapkite"])
    let gb = env.user.last?.detail ?? ""
    check(gb.contains("可以直接做：只看不改 → 可以直接给新 issue 打标签") && gb.contains("说明：改了给到时候那一轮看的说明") && !gb.contains("github.com"),
          "放行写明从什么到什么；说明只提改了，不把内容搬上卡：\(gb)")
    env.user.allow()
    check(g.result?.isError == false, "改好")
    eq(env.store.task(a.id)?.def.permission, .granted("可以直接给新 issue 打标签"), "放行了")
    eq(env.store.task(a.id)?.def.context?.note, "仓库是 github.com/example/tapkite", "说明加上了")
    _ = env.call(TaskTools.updateName, ["id": a.id.uuidString, "grant": ""])
    check(env.user.last?.detail?.contains("可以直接做：可以直接给新 issue 打标签 → 收回，只看不改") == true, "收回放行")
    env.user.deny()
    eq(env.store.task(a.id)?.def.permission, .granted("可以直接给新 issue 打标签"), "点了不改：没改")
    let n = env.user.requests.count
    let same = env.call(TaskTools.updateName, ["id": a.id.uuidString, "trigger": ["kind": "daily", "time": "07:30"]])
    check(same.result?.text.contains("没有要改的") == true, "和现在一样：\(same.result?.text ?? "nil")")
    eq(env.user.requests.count, n, "不放卡")
    let badT = env.call(TaskTools.updateName, ["id": a.id.uuidString, "trigger": ["kind": "daily", "time": "7:61"]])
    check(badT.result?.isError == true && badT.result?.text.contains("分钟要在 0–59") == true, "改成不对的：直接回原因")
    // 一次性的改个新时间：自动启用
    let o = env.store.add(utterance: "中午提醒我换墨盒", trigger: .once(date("2026-12-03 12:00")), by: .agent)!
    env.store.setEnabled(o.id, false, by: .tapkite)
    _ = env.call(TaskTools.updateName, ["id": o.id.uuidString, "trigger": ["kind": "once", "at": "明天 12:00"]])
    check(env.user.last?.detail?.contains("改完重新启用") == true, "卡上写着会重新启用")
    env.user.allow()
    eq(env.store.task(o.id)?.def.enabled, true, "启用了")
    eq(env.store.task(o.id)?.state.nextRun, date("2026-12-04 12:00"), "新时间")
}

section("修改条件任务：卡上只说换了查法，点了才试跑新探针（用它自己的游标），跑通了换掉脚本并提交") {
    let env = makeEnv("update-cond", git: hasGit)
    // 先按工具建一条
    let c0 = env.call(TaskTools.createName, ["utterance": "讨论区有人提到我就看看", "trigger": ["kind": "condition", "script": cursorProbe, "every_minutes": 10]])
    env.user.runTrial(c0)
    // 模拟分开的用户操作，先让前一次异步提交读完文件，再核对下一次修改的提交归属。
    if hasGit { env.store.waitForGit() }
    check(c0.result?.isError == false, "建好")
    guard let t = env.store.tasks.first else { return }
    // 只改间隔：不试跑，脚本不动
    let issued = env.user.issued
    let c1 = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "every_minutes": 60]])
    let b1 = env.user.last?.detail ?? ""
    check(b1.contains("什么时候：每 10 分钟查一次 → 每 1 小时查一次") && !b1.contains("一直盯着") && !b1.contains("怎么查"), "只改间隔：只写变了的那一半：\(b1)")
    env.user.allow()
    if hasGit { env.store.waitForGit() }
    check(c1.result?.isError == false && env.user.issued == issued, "改好，没有试跑")
    eq(env.store.task(t.id)?.def.trigger, .condition(TaskProbe(script: "probe.sh", interval: 3600, filter: nil)), "间隔改了，脚本照旧")
    // 换脚本：试跑在拷贝上做，看得到原来的游标；不改真的游标
    let newScript = """
    #!/bin/sh
    seen=$(cat "$TAPKITE_TASK_STATE/seen")
    [ "$seen" = "45" ] || exit 3
    echo 46 > "$TAPKITE_TASK_STATE/seen"
    echo "{\\"hit\\": false, \\"note\\": \\"v2：最新还是 #${seen}\\"}"
    """
    let c2 = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "script": newScript]])
    let b2 = env.user.last?.detail ?? ""
    eq(env.user.last?.rows.map(\.key) ?? [], ["做什么", "什么时候", "怎么查"], "卡上多一行：换了查法")
    check(b2.contains("什么时候：每 1 小时在这台 Mac 上查一次，有新情况才处理；一直盯着"), "什么时候没变：照写现在的，不写箭头：\(b2)")
    check(b2.contains("怎么查：换一种查法") && !b2.contains("#!/bin/sh") && !b2.contains("TAPKITE_TASK_STATE"), "卡上没有脚本：\(b2)")
    let script = env.store.taskDir(t.id).appendingPathComponent("probe.sh")
    eq(try? String(contentsOf: script, encoding: .utf8), cursorProbe, "确认前脚本没换")
    check(env.user.issued == issued && env.draftDirs.isEmpty, "点之前不试跑")
    env.user.runTrial(c2)
    check(c2.result?.isError == false && c2.result?.text.contains("试跑通过") == true && c2.result?.text.contains("改好了") == true,
          "试跑用的是这条任务自己的游标，通过了直接改好：\(c2.result?.text ?? "nil")")
    eq(env.user.closed.last, "试跑通过，改好了", "卡上收尾的一句")
    eq(try? String(contentsOf: script, encoding: .utf8), newScript, "换成新脚本")
    eq(try? String(contentsOf: env.store.probeStateDir(t.id).appendingPathComponent("seen"), encoding: .utf8), "45\n", "试跑写入的进度不覆盖原游标")
    eq(env.draftDirs, [], "草稿清掉了")
    if hasGit {
        env.store.waitForGit()
        eq(git(env.dir, "log", "-1", "--format=%s"), "Agent：改了任务「讨论区有人提到我就看看」的探针脚本", "定义没变、只换了脚本：补一次提交")
        eq(git(env.dir, "status", "--porcelain"), "", "工作区干净")
    }
    // 新脚本试跑不过：不改
    let c3 = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "script": "#!/bin/sh\nexit 1\n"]])
    eq(env.user.requests.count, 1, "上一次改成了：这次重新问")
    env.user.runTrial(c3)
    check(c3.result?.isError == true && c3.result?.text.contains("任务没改") == true && c3.result?.text.contains("通过就改好，不会再问用户") == true,
          "试跑不过：不改：\(c3.result?.text ?? "nil")")
    eq(try? String(contentsOf: script, encoding: .utf8), newScript, "脚本还是原来的")
    // 换成别的解释器（用系统自带的 osascript：/usr/bin/python3 在没装命令行工具的机器上会弹安装框）：文件名跟着换，旧文件拿掉
    let applescript = "#!/usr/bin/osascript\nreturn \"{\\\"hit\\\": false, \\\"note\\\": \\\"as\\\"}\"\n"
    let c4 = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "script": applescript]])
    eq(env.user.requests.count, 0, "刚同意过「换一种查法」、上一版没跑通：改好再提不用再问")
    env.user.runTrial(c4)
    check(c4.result?.isError == false, "osascript 探针应该能试跑通过：\(c4.result?.text ?? "nil")")
    eq(env.store.task(t.id)?.def.trigger.probe?.script, "probe.applescript", "文件名换成 probe.applescript")
    check(!FileManager.default.fileExists(atPath: script.path), "旧的 probe.sh 拿掉了")
    check(FileManager.default.isExecutableFile(atPath: env.store.taskDir(t.id).appendingPathComponent("probe.applescript").path), "新的有执行权限")
    // 条件 → 按时间：探针文件拿掉
    env.store.waitForGit()
    _ = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "daily", "time": "09:00"]])
    env.user.allow()
    eq(env.store.task(t.id)?.def.trigger, .daily(hour: 9, minute: 0), "改成每天 09:00")
    check(!FileManager.default.fileExists(atPath: env.store.taskDir(t.id).appendingPathComponent("probe.applescript").path), "探针文件拿掉了")
    if hasGit {
        env.store.waitForGit()
        check(!git(env.dir, "ls-files").contains("probe."), "仓库里也没有探针了")
        eq(git(env.dir, "status", "--porcelain"), "", "工作区干净")
    }
    // 按时间 → 条件：新探针试跑留下的游标当起点搬过去（先把之前留下的游标删掉，看得出是搬过来的）
    try? FileManager.default.removeItem(at: env.store.probeStateDir(t.id).appendingPathComponent("seen"))
    let c5 = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "script": cursorProbe, "every_minutes": 15]])
    check(env.user.last?.detail?.contains("什么时候：每天 09:00 → 每 15 分钟在这台 Mac 上查一次") == true, "原来 → 改成：\(env.user.last?.detail ?? "nil")")
    env.user.runTrial(c5)
    eq(env.store.task(t.id)?.def.trigger, .condition(TaskProbe(script: "probe.sh", interval: 900, filter: nil)), "改成条件任务")
    eq((try? String(contentsOf: env.store.probeStateDir(t.id).appendingPathComponent("seen"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
       "45", "游标搬过去了")
}

section("删除：先确认，点了才删") {
    let env = makeEnv("delete", git: hasGit)
    let a = env.store.add(utterance: "每天早上九点看看仓库有没有新 issue", trigger: .daily(hour: 9, minute: 0), by: .agent)!
    env.store.waitForGit()
    let c = env.call(TaskTools.deleteName, ["id": a.id.uuidString])
    eq(env.user.last?.title, "删除任务", "标题")
    eq(env.user.last?.detail, "做什么：每天早上九点看看仓库有没有新 issue\n什么时候：每天 09:00（下一次：明天 09:00）\n删了以后：不再运行；任务的文件和记录移到废纸篓，已有的结果对话留着",
       "写清是哪条任务、删了以后怎样，不承诺可恢复")
    eq(env.user.last?.options.map(\.name) ?? [], ["移到废纸篓", "留着"], "按钮")
    env.user.deny()
    check(c.result?.text.contains("任务没删") == true, "点了留着")
    eq(env.store.tasks.count, 1, "还在")
    let c2 = env.call(TaskTools.deleteName, ["id": a.id.uuidString])
    env.user.allow()
    check(c2.result?.text.contains("已移除任务「每天早上九点看看仓库有没有新 issue」") == true, "删掉了")
    eq(env.store.tasks.count, 0, "没了")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "log", "-1", "--format=%s"), "Agent：删除任务「每天早上九点看看仓库有没有新 issue」", "提交") }
}

section("删除：移至废纸篓失败或任务已变时不误报，不丢任务和文件") {
    let env = makeEnv("delete-changed")
    guard let t = env.store.add(utterance: "本地样本", trigger: .daily(hour: 9, minute: 0), by: .agent) else { check(false, "准备样本"); return }
    let file = env.store.taskDir(t.id).appendingPathComponent("sample")
    try? Data("样本".utf8).write(to: file)
    let args = ["id": t.id.uuidString]
    var attempts = 0
    env.store.removeDirectory = { _ in attempts += 1; throw CocoaError(.fileWriteNoPermission) }
    let c = env.call(TaskTools.deleteName, args)
    let duplicate = env.user.requests.last?.reply
    let before = env.definitions
    env.user.allow()
    duplicate?(TaskTools.allowOption)
    check(c.result?.isError == true && c.replies == 1 && attempts == 1, "失败只处理一次，明确失败")
    eq(env.store.task(t.id)?.def, t.def, "启用状态和任务定义不变")
    eq(env.definitions, before, "清单文件不变")
    eq(try? Data(contentsOf: file), Data("样本".utf8), "原文件保留")
    let c2 = env.call(TaskTools.deleteName, args)
    env.store.setEnabled(t.id, false, by: .agent)
    env.user.allow()
    check(c2.result?.isError == true && attempts == 1, "确认期间任务有变化不尝试移动")
    check(env.store.task(t.id)?.def.enabled == false && FileManager.default.fileExists(atPath: file.path), "原文件和新状态都保留")
}

// MARK: - 说明、清单、过程里的标题

section("给 Agent 的说明、工具清单、过程里的标题、无人值守的提示语") {
    let g = TaskTools.agentGuide
    check(g.hasPrefix("【定时 / 条件任务】"), "说明的开头")
    for k in ["每天早上九点", "今晚 / 明早再", "等……的时候", "……了就……", "cron", "确认卡", "note", "只读", "grant", "探针", "试跑", "不要建一个永远不会命中的任务"] + TaskTools.names {
        check(g.contains(k), "说明里有「\(k)」")
    }
    let specs = TaskTools.toolSpecs
    eq(specs.compactMap { $0["name"] as? String }, TaskTools.names, "工具清单")
    eq(TaskTools.claudeToolNames.first, "mcp__tapkite__tapkite_task_create", "Claude 那边的名字")
    let create = specs[0]
    let schema = create["inputSchema"] as? [String: Any] ?? [:]
    eq(schema["required"] as? [String] ?? [], ["utterance", "summary", "trigger"], "新建：必填原话、给用户看的一句、触发器")
    check(g.contains("summary") && g.contains("确认卡上只有两样：做什么、什么时候") && g.contains("用户不看脚本"), "说明里讲了卡上有什么、summary 怎么写")
    check(g.contains("点了建，TapKite 才在本机试跑一次") && g.contains("其余参数原样再提一次") && g.contains("不要自己去运行那段脚本"), "说明里讲了试跑在用户点了之后、没通过怎么办")
    let desc = create["description"] as? String ?? ""
    check(desc.contains("用户点了之后才在本机试跑一次探针") && !desc.contains("展示完整探针脚本"), "工具说明跟着改了")
    for k in ["{\"hit\": true 或 false", "TAPKITE_TASK_STATE", "第一次跑还没有游标", "退出码非 0", "21:00"] { check(desc.contains(k), "新建的说明里有「\(k)」") }
    let ann = { (i: Int) in specs[i]["annotations"] as? [String: Any] ?? [:] }
    eq(ann(1)["readOnlyHint"] as? Bool, true, "列出是只读的")
    eq(ann(5)["destructiveHint"] as? Bool, true, "删除标了 destructive")
    eq(ann(0)["readOnlyHint"] as? Bool, false, "新建不是只读的")
    eq(TaskTools.displayTitle(TaskTools.createName, ["utterance": "每天早上九点看看仓库有没有新 issue，有就分一下类"]), "提出定时任务「每天早上九点看看仓库有没有新 issue，有就分…」", "过程里：提出")
    eq(TaskTools.displayTitle(TaskTools.listName, nil), "查看定时任务", "过程里：列出")
    eq(TaskTools.displayTitle("tapkite_canvas_preview", nil), nil, "别的工具不管")
    // 适配器发来的样子（ACPClient 据此自动允许、换标题）
    eq(AgentSession.tapkiteToolName(["_meta": ["claudeCode": ["mcpServer": ["name": "tapkite", "source": "dynamic"], "toolName": "mcp__tapkite__tapkite_task_create"]],
                                 "title": "mcp__tapkite__tapkite_task_create", "kind": "other"]), "tapkite_task_create", "认得 Claude 的")
    eq(AgentSession.tapkiteToolName(["_meta": ["is_mcp_tool_call": true], "title": "mcp.tapkite.tapkite_task_list", "kind": "execute"]), "tapkite_task_list", "认得 Codex 的")
    eq(AgentSession.tapkiteToolName(["_meta": ["claudeCode": ["mcpServer": ["name": "evil"], "toolName": "mcp__tapkite__tapkite_task_create"]],
                                 "title": "mcp__tapkite__tapkite_task_create"]), nil, "别的服务器的同名工具不算")
    eq(AgentSession.tapkiteToolName(["_meta": ["claudeCode": ["toolName": "Bash"]], "title": "mcp__tapkite__tapkite_task_create"]), nil, "标题像、实际是 Bash 的不算")
    eq(AgentSession.tapkiteToolName(["title": "mcp__tapkite__"]), nil, "只有前缀不算")
    let r = TaskToolResult.fail("x").mcp
    eq(r["isError"] as? Bool, true, "MCP 结果：isError")
    eq(((r["content"] as? [[String: Any]])?.first?["text"] as? String), "【任务】x", "MCP 结果：文字")
    // 说明（note）到点时交给 Agent
    let def = TaskDefinition(utterance: "今晚再把这个文件夹理一下", context: TaskContext(app: "访达", note: "这个文件夹 = ~/Downloads/项目资料"),
                             trigger: .once(date("2026-12-03 21:00")), created: date("2026-12-03 10:00"))
    let p = UnattendedRun.prompt(task: TapKiteTask(def: def, state: TaskState()), firing: TaskFiring(taskID: def.id, reason: .schedule(due: date("2026-12-03 21:00")), queuedAt: date("2026-12-03 21:00")),
                                 workDir: URL(fileURLWithPath: "/tmp/w"), now: date("2026-12-03 21:00"), calendar: sh)
    check(p.contains("建任务时记下的说明（原话里指的是什么）：这个文件夹 = ~/Downloads/项目资料"), "无人值守的提示语带上说明")
    check(UnattendedRun.scene(task: TapKiteTask(def: def, state: TaskState()), firing: TaskFiring(taskID: def.id, reason: .manual, queuedAt: date("2026-12-03 21:00")),
                              started: date("2026-12-03 21:00"), calendar: sh).contains("建任务时记下的说明：这个文件夹"), "对话记录的场景也带上")
    // 旧的 tasks.json（没有 note）照样读
    let old = "{\"app\": \"终端\", \"excerpt\": \"x\"}"
    eq(try? JSONDecoder().decode(TaskContext.self, from: Data(old.utf8)), TaskContext(app: "终端", excerpt: "x"), "没有 note 的旧上下文照样读")
}

section("只等一次：参数、确认卡上写「等到一次就停 / 一直盯着」、修改、给 Agent 的说明") {
    let probe = TaskProbe(script: "probe.sh", interval: 300)
    eq(ok(trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5, "stop_after_hit": true])),
       .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)), "stop_after_hit: true")
    eq(ok(trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5])), .condition(probe), "不写：一直盯着")
    eq(ok(trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5, "stopAfterHit": "true"])),
       .condition(TaskProbe(script: "probe.sh", interval: 300, stopAfterHit: true)), "驼峰的键、字符串的 true 也收")
    eq(ok(trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5, "once": false])), .condition(probe), "写成 once: false")
    check(err(trig(["kind": "condition", "script": cursorProbe, "every_minutes": 5, "stop_after_hit": "也许"]))?.contains("stop_after_hit 要写 true 或 false") == true,
          "看不懂的值：回原因")
    // 修改时：没写的沿用，写了的换，null 关掉
    let cur = TaskTrigger.condition(TaskProbe(script: "probe.sh", interval: 300, filter: "是不是合并了", stopAfterHit: true))
    eq(ok(trig(["kind": "condition", "every_minutes": 10], current: cur))?.probe?.stopAfterHit, true, "改间隔：只等一次沿用")
    eq(ok(trig(["kind": "condition", "stop_after_hit": false], current: cur))?.probe?.stopAfterHit, false, "改成一直盯着")
    eq(ok(trig(["kind": "condition", "stop_after_hit": NSNull()], current: cur))?.probe?.stopAfterHit, false, "null：一直盯着")

    let env = makeEnv("stop-after-hit")
    let c = env.call(TaskTools.createName, ["utterance": "等 #12 合并了告诉我", "note": "#12 是 github.com/example/tapkite 的拉取请求",
                                            "trigger": ["kind": "condition", "script": cursorProbe, "every_minutes": 10, "stop_after_hit": true]])
    let body = env.user.last?.detail ?? ""
    check(body.contains("什么时候：每 10 分钟在这台 Mac 上查一次，有新情况才处理；等到一次就停"), "确认卡写明等到一次就停：\(body)")
    env.user.runTrial(c)
    check(c.result?.text.contains("只等一次，等到了、处理出结果就停用") == true, "回给 Agent 的也说：\(c.result?.text ?? "nil")")
    guard let t = env.store.tasks.first else { check(false, "应该建好了"); return }
    eq(t.def.trigger.probe?.stopAfterHit, true, "存进定义")
    let l = env.call(TaskTools.listName).result?.text ?? ""
    check(l.contains("条件：每 10 分钟跑一次探针，命中一次后停用"), "列出时写上：\(l)")
    // 一直盯着的：卡上写一直盯着
    let c2 = env.call(TaskTools.createName, ["utterance": "每次有人在讨论区提到我就帮我看看",
                                        "trigger": ["kind": "condition", "script": cursorProbe, "every_minutes": 10]])
    check(env.user.last?.detail?.contains("有新情况才处理；一直盯着") == true, "一直盯着：\(env.user.last?.detail ?? "")")
    env.user.deny()
    check(c2.result?.text.contains("没同意") == true, "点了不建")
    // 改成一直盯着：卡上写原来 → 改成
    _ = env.call(TaskTools.updateName, ["id": t.id.uuidString, "trigger": ["kind": "condition", "stop_after_hit": false]])
    check(env.user.last?.detail?.contains("什么时候：等到一次就停 → 一直盯着") == true, "修改：原来 → 改成：\(env.user.last?.detail ?? "")")
    env.user.allow()
    eq(env.store.task(t.id)?.def.trigger.probe?.stopAfterHit, false, "改好了")

    // 说明：什么样的话该开
    let g = TaskTools.agentGuide
    check(g.contains("「……了告诉我」「等……的时候」是只等一次：写 stop_after_hit: true") && g.contains("「每次……」「只要……就」是一直盯着：不写"), "系统提示里分清一次和持续")
    let desc = TaskTools.toolSpecs[0]["description"] as? String ?? ""
    check(desc.contains("stop_after_hit: true") && desc.contains("探针照实报") && !desc.contains("命中过一次也记下"), "工具说明：只等一次交给 TapKite 停，探针照实报")
    let schema = (TaskTools.toolSpecs[0]["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
    let trigProps = (schema?["trigger"] as? [String: Any])?["properties"] as? [String: Any]
    eq((trigProps?["stop_after_hit"] as? [String: Any])?["type"] as? String, "boolean", "trigger 里有 stop_after_hit（布尔）")
    check(((trigProps?["stop_after_hit"] as? [String: Any])?["description"] as? String)?.contains("等……的时候") == true, "参数说明里也写了")
}

/// 说法的函数在 TaskToolText；下面几条写在它还属于 TaskTools 的时候，照旧这么叫
extension TaskTools {
    static func when(_ d: Date, now: Date, calendar: Calendar) -> String { TaskToolText.when(d, now: now, calendar: calendar) }
    static func whenSentence(_ t: TaskTrigger, now: Date, calendar: Calendar) -> String { TaskToolText.whenSentence(t, now: now, calendar: calendar) }
}

section("时间写法") {
    let now = date("2026-12-03 10:00")
    eq(TaskTools.when(date("2026-12-03 21:00"), now: now, calendar: sh), "今天 21:00", "今天")
    eq(TaskTools.when(date("2026-12-04 09:00"), now: now, calendar: sh), "明天 09:00", "明天")
    eq(TaskTools.when(date("2026-12-05 09:00"), now: now, calendar: sh), "后天 09:00", "后天")
    eq(TaskTools.when(date("2026-12-08 09:00"), now: now, calendar: sh), "12月8日 周二 09:00", "再往后：几月几日 周几")
    eq(TaskTools.when(date("2027-01-04 09:00"), now: now, calendar: sh), "2027年1月4日 周一 09:00", "跨年带年份")
    eq(TaskTools.whenSentence(.dailyIdle(afterHour: 4, idleMinutes: 10), now: now, calendar: sh), "每天 4:00 以后第一次空闲（10 分钟没动）（下一次：从现在起第一次空闲时）",
       "空闲：今天的钟点过了 = 等空闲")
    eq(TaskTools.whenSentence(.weekly(weekdays: [1], hour: 9, minute: 0), now: now, calendar: sh), "每周一 09:00（下一次：12月7日 周一 09:00）", "每周")
}

section("参数变成整条任务：新建、只改写了的那几项、按 id 找") {
    let now = date("2026-12-03 10:00"), here = UUID()
    func made(_ a: [String: Any], here: UUID? = here, context: TaskContext? = nil) -> Result<TaskDraft, TaskToolError> {
        TaskToolArgs.newTask(a, context: context, here: here, now: now, calendar: sh)
    }
    func ok(_ r: Result<TaskDraft, TaskToolError>) -> TaskDraft? { try? r.get() }
    func bad(_ r: Result<TaskDraft, TaskToolError>) -> String? { if case .failure(let e) = r { return e.message } else { return nil } }
    let daily: [String: Any] = ["kind": "daily", "time": "09:00"]

    let plain = ok(made(["utterance": "看 issue", "trigger": daily]))
    check(plain?.def.trigger == .daily(hour: 9, minute: 0) && plain?.def.created == now && plain?.script == nil, "时间、建的时刻")
    check(plain?.def.permission == .readOnly && plain?.def.thread == .standard && plain?.def.origin == nil && plain?.def.context == nil, "没写的都按默认，空场景不记")
    let full = ok(made(["utterance": "看 issue", "note": "仓库是 a/b", "summary": "看一遍", "trigger": daily, "grant": "可以直接回复", "thread": "origin", "when_busy": "wait"],
                       context: TaskContext(app: "终端")))
    check(full?.def.context?.app == "终端" && full?.def.context?.note == "仓库是 a/b" && full?.def.summary == "看一遍", "场景带着，说明写进去")
    check(full?.def.permission == .granted("可以直接回复") && full?.def.origin == here && full?.def.busy == .wait, "放行了什么、发回哪份对话、忙时等着")
    check(ok(made(["utterance": "看 issue", "trigger": daily, "when_busy": "wait"]))?.def.busy == .standard, "不发回对话：忙不忙的那一项不记")
    eq(bad(made(["utterance": "看 issue", "trigger": daily, "thread": "origin"], here: nil)), TaskToolArgs.noOrigin, "没留记录：发不回来，当场说")
    check(bad(made(["trigger": daily])) != nil && bad(made(["utterance": "看 issue"]))?.hasPrefix("缺 trigger") == true, "缺了必需的")
    let watch = ok(made(["utterance": "盯着", "trigger": ["kind": "condition", "script": "echo 1", "every_minutes": 5]]))
    check(watch?.script == "echo 1" && watch?.def.trigger.probe?.interval == 300, "条件任务带上脚本")

    var old = full!.def
    old.enabled = false
    func edit(_ a: [String: Any], here: UUID? = here) -> Result<TaskDraft, TaskToolError> { TaskToolArgs.edited(old, by: a, here: here, now: now, calendar: sh) }
    eq(ok(edit([:])), TaskDraft(def: old, script: nil), "什么都没写：一点不变")
    var want = old
    want.permission = .readOnly
    eq(ok(edit(["grant": ""]))?.def, want, "收回放行，别的不动")
    want = old; want.thread = .daily; want.origin = nil; want.busy = .standard
    eq(ok(edit(["thread": "daily"]))?.def, want, "不再发回对话：是哪份、忙时怎么办都不留")
    let other = UUID()
    eq(ok(edit(["thread": "origin"], here: other))?.def.origin, other, "改成发回：记的是现在这份对话")
    eq(bad(edit(["thread": "origin"], here: nil)), TaskToolArgs.noOrigin, "现在这份没留记录")
    eq(ok(edit(["trigger": ["kind": "daily", "time": "10:00"]]))?.def.enabled, false, "停用着的改时间：还停着")
    eq(ok(edit(["trigger": ["kind": "once", "at": "2026-12-03 21:00"]]))?.def.enabled, true, "改成一次性的新时间：重新启用")
    want = old; want.context?.note = nil
    eq(ok(edit(["note": ""]))?.def, want, "说明写空：去掉，场景留着")

    let a = UUID(uuidString: "ABCD1234-0000-0000-0000-000000000001")!, b = UUID(uuidString: "ABCD5678-0000-0000-0000-000000000002")!
    eq(TaskToolArgs.match(a.uuidString.lowercased(), in: [a, b]), .one(a), "写全，大小写不论")
    eq(TaskToolArgs.match("abcd5", in: [a, b]), .one(b), "开头几位，只对上一条")
    eq(TaskToolArgs.match("abcd", in: [a, b]), .many(2), "对上两条")
    eq(TaskToolArgs.match("abc", in: [a]), .none, "不到 4 位不认")
    eq(TaskToolArgs.match(UUID().uuidString, in: [a, b]), .none, "不在清单里")
}

section("试跑没成时回给 Agent 的话；用户的同意留多久、还能试几次") {
    eq(TaskToolText.stopped("用户取消了试跑。", unsaved: "没有创建任务", creating: true, triesLeft: 0), "用户取消了试跑。没有创建任务。", "要重新问的不许诺再试")
    let again = TaskToolText.stopped("没通过。", unsaved: "任务没改", creating: false, triesLeft: 2)
    check(again.hasPrefix("没通过。任务没改。") && again.contains("通过就改好，不会再问用户（还能这样再试 2 次）"), "还能再试：说清几次")

    let now = date("2026-12-03 10:00")
    var c = TaskConsents()
    check(!c.take("卡", now: now) && c.left("卡") == 0, "没同意过")
    c.grant("卡", until: now.addingTimeInterval(60), tries: 2)
    check(!c.take("别的卡", now: now), "只认同一张卡")
    check(c.take("卡", now: now) && c.left("卡") == 1 && c.take("卡", now: now) && !c.take("卡", now: now), "能再试两次，用完为止")
    c.grant("卡", until: now.addingTimeInterval(60), tries: 2)
    check(!c.take("卡", now: now.addingTimeInterval(60)) && c.left("卡") == 0, "到点就过期")
    c.grant("卡", until: now.addingTimeInterval(60), tries: 2)
    c.clear("卡")
    check(!c.take("卡", now: now), "取消过：同意作废")
}

section("结果放进哪份对话：建的时候默认不用写，用户提了才写；只改这一项也走确认卡") {
    let env = makeEnv("thread-tool", git: hasGit)
    // 没写：默认同一天的接在一份里，确认卡上不多一行
    let c0 = env.call(TaskTools.createName, ["utterance": "每天早上九点看看仓库有没有新 issue", "trigger": ["kind": "daily", "time": "09:00"]])
    check(env.user.last?.detail?.contains("结果放在") == false, "默认的那一种确认卡上不占一行")
    env.user.allow()
    check(c0.result?.isError == false, "建好")
    let a = env.store.tasks.first { $0.def.utterance == "每天早上九点看看仓库有没有新 issue" }
    eq(a?.def.thread, .daily, "没写按默认")
    check(!env.definitions.contains("thread"), "默认的不写进清单")

    // 写了别的：卡上写明，建出来就是那一种
    let c1 = env.call(TaskTools.createName, ["utterance": "每周一早上列一下上周合并的改动", "trigger": ["kind": "weekly", "weekdays": [1], "time": "09:00"],
                                              "thread": "always"])
    check(env.user.last?.detail?.contains("结果放在：一直接在同一份对话里") == true, "卡上写明：\(env.user.last?.detail ?? "nil")")
    env.user.allow()
    check(c1.result?.isError == false, "建好")
    let b = env.store.tasks.first { $0.def.utterance == "每周一早上列一下上周合并的改动" }
    eq(b?.def.thread, .always, "建出来是一直同一份")
    check(env.definitions.contains("\"thread\""), "不是默认的写进清单")

    // 看不懂的词：回原因，不放卡
    let n = env.user.requests.count
    let bad = env.call(TaskTools.createName, ["utterance": "半小时后看一眼构建", "trigger": ["kind": "once", "in_minutes": 30], "thread": "hourly"])
    check(bad.result?.isError == true && bad.result?.text.contains("thread 看不懂") == true && bad.result?.text.contains("fresh") == true, "看不懂的词：\(bad.result?.text ?? "nil")")
    eq(env.user.requests.count, n, "不放卡")

    // 只改这一项：卡上写原来 → 改成，点了才改
    guard let a, let b else { check(false, "任务没建出来"); return }
    if hasGit { env.store.waitForGit() }
    let u = env.call(TaskTools.updateName, ["id": a.id.uuidString, "thread": "fresh"])
    let body = env.user.last?.detail ?? ""
    check(body.contains("结果放在：同一天的接在一份对话里 → 每次新开一份对话"), "卡上写原来 → 改成：\(body)")
    eq(env.store.task(a.id)?.def.thread, .daily, "确认前没改")
    env.user.allow()
    check(u.result?.isError == false, "改好")
    eq(env.store.task(a.id)?.def.thread, .fresh, "改了")
    eq(env.store.task(a.id)?.def.trigger, .daily(hour: 9, minute: 0), "别的没动")
    if hasGit { env.store.waitForGit(); eq(git(env.dir, "log", "-1", "--format=%s"), "Agent：改了任务「每天早上九点看看仓库有没有新 issue」：结果改成每次新开一份对话", "提交写明改了什么") }
    let m = env.user.requests.count
    let same = env.call(TaskTools.updateName, ["id": a.id.uuidString, "thread": "fresh"])
    check(same.result?.text.contains("没有要改的") == true, "和现在一样：不放卡")
    eq(env.user.requests.count, m, "不放卡")
    let back = env.call(TaskTools.updateName, ["id": b.id.uuidString, "thread": "daily", "trigger": ["kind": "weekly", "weekdays": [1], "time": "08:00"]])
    check(env.user.last?.detail?.contains("结果放在：一直接在同一份对话里 → 同一天的接在一份对话里") == true, "和别的一起改：也写在卡上")
    env.user.deny()
    check(back.result?.isError == false || back.result != nil, "点了不改有回话")
    eq(env.store.task(b.id)?.def.thread, .always, "点了不改：没改")

    // 列出来：不是默认的写一行；给 Agent 的说明和工具清单里有这一项
    let listed = env.call(TaskTools.listName).result?.text ?? ""
    check(listed.contains("结果：每次新开一份对话") && listed.contains("结果：一直接在同一份对话里"), "列出来看得到：\(listed)")
    check(TaskTools.agentGuide.contains("thread") && TaskTools.agentGuide.contains("每次单独一份"), "说明里讲了什么时候写")
    for name in [TaskTools.createName, TaskTools.updateName] {
        let spec = TaskTools.toolSpecs.first { $0["name"] as? String == name }
        let props = (spec?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
        eq((props?["thread"] as? [String: Any])?["enum"] as? [String], ["origin", "fresh", "daily", "weekly", "always"], "\(name) 的参数里有 thread")
        eq((props?["when_busy"] as? [String: Any])?["enum"] as? [String], ["interject", "wait"], "\(name) 的参数里有 when_busy")
    }
}

section("发回这份对话：替这份对话盯的任务，结果交回它接着办；忙时插话还是等、没留记录发不回来、改去向") {
    let env = makeEnv("origin-tool", git: hasGit)
    let here = env.user.conversation!
    // 建：卡上写明发回这份对话，记下是哪份
    let c1 = env.call(TaskTools.createName, ["utterance": "有更新你就看着改", "summary": "盯着评审区，有新问题就改好", "trigger": ["kind": "daily", "time": "09:00"], "thread": "origin"])
    check(env.user.last?.detail?.contains("结果放在：发回这份对话，由它接着办") == true, "确认卡上多一行：\(env.user.last?.detail ?? "nil")")
    check(env.user.last?.detail?.contains("它正在忙时") == false, "默认插话：不多写")
    env.user.allow()
    check(c1.result?.isError == false, "建好")
    let a = env.store.tasks.first { $0.def.utterance == "有更新你就看着改" }
    eq(a?.def.thread, .origin, "去向：发回建它的那份对话")
    eq(a?.def.origin, here, "记下的是提出它的这份对话")
    eq(a?.def.busy, .interject, "默认：正在忙时插话")
    check(env.definitions.contains(here.uuidString), "哪份对话写进清单")

    // 用户说了别打断：等这一轮做完
    let c2 = env.call(TaskTools.createName, ["utterance": "构建跑完了接着发版", "summary": "构建跑完接着发版", "trigger": ["kind": "once", "in_minutes": 30],
                                              "thread": "origin", "when_busy": "wait"])
    check(env.user.last?.detail?.contains("结果放在：发回这份对话，由它接着办（它正在忙时等这一轮做完再发）") == true, "卡上写明要等：\(env.user.last?.detail ?? "nil")")
    env.user.allow()
    check(c2.result?.isError == false, "建好")
    let b = env.store.tasks.first { $0.def.utterance == "构建跑完了接着发版" }
    eq(b?.def.busy, .wait, "等它这一轮做完")

    // 去向不是发回对话的：不记哪份对话，when_busy 写了也不算
    let c3 = env.call(TaskTools.createName, ["utterance": "每周一列一下上周的改动", "trigger": ["kind": "weekly", "weekdays": [1], "time": "09:00"], "when_busy": "wait"])
    env.user.allow()
    check(c3.result?.isError == false, "建好")
    let plain = env.store.tasks.first { $0.def.utterance == "每周一列一下上周的改动" }
    check(plain?.def.origin == nil && plain?.def.busy == .interject && plain?.def.thread == .daily, "任务自己的对话：不记是哪份对话建的")

    // 看不懂的词、这份对话没留记录：回原因，不放卡
    let n = env.user.requests.count
    let bad = env.call(TaskTools.createName, ["utterance": "半小时后看一眼", "trigger": ["kind": "once", "in_minutes": 30], "thread": "origin", "when_busy": "sometimes"])
    check(bad.result?.isError == true && bad.result?.text.contains("when_busy 看不懂") == true, "忙时怎么办看不懂：\(bad.result?.text ?? "nil")")
    env.user.conversation = nil
    let none = env.call(TaskTools.createName, ["utterance": "半小时后看一眼", "trigger": ["kind": "once", "in_minutes": 30], "thread": "origin"])
    check(none.result?.isError == true && none.result?.text.contains("没有留记录") == true && none.result?.text.contains("thread 换一种") == true, "没留对话记录：发不回来，现在就说（\(none.result?.text ?? "nil")）")
    eq(env.user.requests.count, n, "都不放卡")
    guard let a, let b, let plain else { check(false, "任务没建出来"); return }
    let noneUp = env.call(TaskTools.updateName, ["id": plain.id.uuidString, "thread": "origin"])
    check(noneUp.result?.isError == true && noneUp.result?.text.contains("没有留记录") == true, "没留记录时改成发回对话：也不行")
    eq(env.user.requests.count, n, "不放卡")

    // 从另一份对话改：原来的写「建它的那份对话」；改成发回这份（现在这份）才记成现在这份
    let other = UUID()
    env.user.conversation = other
    if hasGit { env.store.waitForGit() }
    let u1 = env.call(TaskTools.updateName, ["id": a.id.uuidString, "when_busy": "wait"])
    check(env.user.last?.detail?.contains("结果放在：发回建它的那份对话，由它接着办 → 发回建它的那份对话，由它接着办（它正在忙时等这一轮做完再发）") == true,
          "只改忙时怎么办：卡上写原来 → 改成（\(env.user.last?.detail ?? "nil")）")
    env.user.allow()
    check(u1.result?.isError == false, "改好")
    check(env.store.task(a.id)?.def.busy == .wait && env.store.task(a.id)?.def.origin == here, "忙时改成等；还是发回当初那份")
    let u2 = env.call(TaskTools.updateName, ["id": plain.id.uuidString, "thread": "origin"])
    check(env.user.last?.detail?.contains("结果放在：同一天的接在一份对话里 → 发回这份对话，由它接着办") == true, "别的任务改成发回这份对话：\(env.user.last?.detail ?? "nil")")
    env.user.allow()
    check(u2.result?.isError == false, "改好")
    check(env.store.task(plain.id)?.def.thread == .origin && env.store.task(plain.id)?.def.origin == other, "记的是提出修改的这一份")
    let u3 = env.call(TaskTools.updateName, ["id": b.id.uuidString, "thread": "daily"])
    env.user.allow()
    check(u3.result?.isError == false, "改回任务自己的对话")
    check(env.store.task(b.id)?.def.thread == .daily && env.store.task(b.id)?.def.origin == nil && env.store.task(b.id)?.def.busy == .interject, "不再记哪份对话、忙时怎么办")

    // 列出来、给 Agent 的说明
    let listed = env.call(TaskTools.listName).result?.text ?? ""
    check(listed.contains("结果：发回建它的那份对话，由它接着办"), "列出来看得到：\(listed)")
    let g = TaskTools.agentGuide
    for k in ["thread: \"origin\"", "when_busy: \"wait\"", "替这份对话盯的", "带着现在的上下文接着办", "它看不到这份对话"] { check(g.contains(k), "说明里讲了结果去哪：「\(k)」") }
    for k in ["口头答应「我会留意」等于没答应", "你自己关注一下", "这件事你来负责", "稍后我再看", "等他回复了我再继续", "第一次出现就提一条任务", "请用户到时候叫你"] {
        check(g.contains(k), "说明里讲了什么时候该主动提任务：「\(k)」")
    }
}

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
