// TaskTools.swift — 说一句话建定时 / 条件任务：给 Agent 的本地工具（经 TapKiteMCPServer 接到会话上）。Agent 来建，TapKite 来把关
//
// 用户用 AI 的手势按住说话（「每天早上九点看看仓库有没有新 issue」「讨论区有人提到我就帮我先看看」）。
// Agent 按 agentGuide 认出这是要建任务，调这里的工具：
// - tapkite_task_create：提出一条。TapKite 先校验参数（触发器最后过一遍 TaskTrigger.problem），然后在发起的那张卡的卡片栏放一张确认卡——
//   和 Agent 的权限请求同一条路（AgentCard.askPermission），不另造界面。卡上只有用户定得了的：做什么（Agent 写的一句 summary）、
//   什么时候 / 多久查一次；放行了动作、结果不放默认那份对话时各多一行。探针脚本、工作目录、默认只读这些不上卡——用户看不懂脚本，
//   让他定等于没把关。用户只决定建不建。
//   条件任务点了「建这条任务」之后 TapKite 才在本机试跑一次探针（ShellProbeRunner；用户没点之前什么都不跑），卡片栏一张「正在试跑」能取消；
//   跑通了直接建好，跑不通、看不出读到了东西就把原因回给 Agent、不建。用户同意过的这张卡记 30 分钟：Agent 改好脚本、别的原样再提，
//   卡上的内容一字不差时直接再试（最多再试 2 次），不再问用户。
// - tapkite_task_update / tapkite_task_delete：和新建一样先确认（修改写明哪一项从什么改成什么；换了探针的点了才试跑）。
// - tapkite_task_list / tapkite_task_disable / tapkite_task_enable：直接做（只看，或者随时能改回来）。
//
// 确认前不落盘：草稿（探针脚本、试跑留下的游标）放在 draftsRoot，不碰 ~/tapkite/tasks；试跑通过才搬进任务目录、加进清单，
// 一个提交里带上定义和探针。试跑留下的游标一起搬过去：建好时已经有的那些就算看过了，不会一上来全当成新的。
//
// 工具调用挂着等用户点，回给 Agent 的就是结果。但后端等一次工具调用有上限（Claude Code 对 HTTP 的 MCP 每个请求默认 60 秒，
// Codex 的工具默认也是 60 秒），所以到了 replyWithin（从收到调用算，试跑也占时间）还没有结果时先回「还在等」/「正在试跑」，确认卡留着。
// 之后点了照样生效，结果捎在下一句发给 Agent 的话前面（TaskToolCaller.notify）。
// 没人看着的会话（定时任务自己跑的一轮、后台整理、卡片关了）找不到发起的卡：只能列出，不能建、改、停、删。
//
// 线程：call 在主线程调（TaskStore 只在主线程用），探针试跑在后台队列，done 在主线程回。
import Foundation
import CryptoKit

// MARK: - 发起的那个对话

/// 发起这次工具调用的那个对话（Coordinator 按会话的 mcpKey 找到它的卡片）
struct TaskToolCaller {
    /// 让用户确认：和 Agent 的权限请求同一条路（卡片栏顶上一张确认卡）。reply 选中的 optionId；nil = 卡片关了
    var confirm: (AgentPermissionRequest, @escaping (String?) -> Void) -> Void
    /// 发起时的场景（最近一次长按的应用、按住处的文字）：存进任务，到点跑的那一轮看得到
    var context: TaskContext?
    /// 发起的那份对话的记录 id（没留对话记录的为 nil）：去向写「发回这份对话」的任务记下它
    var conversation: UUID?
    /// 最多挂多久就先回 Agent（后端等工具有上限，见文件开头）
    var replyWithin: TimeInterval = 45
    /// 先回了「还在等」、用户后来才点的：结果捎在下一句发给 Agent 的话前面
    var notify: (String) -> Void = { _ in }
    /// 试跑进行中的那张卡（能取消）。回调 nil 代表关闭，返回的句柄用于完成时收起本张卡。
    /// 无法呈现时返回 nil，不能开始执行。
    var trialCard: ((AgentPermissionRequest, @escaping (String?) -> Void) -> ((String) -> Void)?)? = nil
}

/// 工具回给 Agent 的（MCP 的工具结果）
struct TaskToolResult: Equatable {
    var text: String
    var isError: Bool

    static func ok(_ t: String) -> TaskToolResult { TaskToolResult(text: "【任务】" + t, isError: false) }
    static func fail(_ t: String) -> TaskToolResult { TaskToolResult(text: "【任务】" + t, isError: true) }

    var mcp: [String: Any] { ["content": [["type": "text", "text": text]], "isError": isError] }
}

struct TaskToolError: Error, Equatable {
    let message: String
    init(_ m: String) { message = m }
}

/// 从工具参数解析出来的触发器；条件任务另带探针脚本的内容（trigger 里的 script 是 TapKite 定的文件名）
struct TaskTriggerDraft: Equatable {
    var trigger: TaskTrigger
    /// nil：不是条件任务，或者修改时没给新脚本（沿用原来的）
    var script: String?
}

/// 探针试跑一次
struct TaskDryRun: Equatable {
    var outcome: TaskProbeOutcome
    var seconds: Double
}

// MARK: - 参数

/// 工具参数 → 任务定义（纯函数，测试直接调）。宽容：下划线 / 驼峰 / 大小写算同一个键，数字可以写成字符串
enum TaskToolArgs {
    static let maxUtterance = 500
    static let maxNote = 1000
    static let maxSummary = 60
    static let maxScriptBytes = 8 * 1024
    static let maxScriptLines = 200
    /// 探针间隔（分钟）：太勤了查网页会被限流，太久了不如用按时间的任务
    static let minEvery: Double = 1
    static let maxEvery: Double = 24 * 60

    static func norm(_ k: String) -> String {
        k.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
    }

    /// 按几个名字找一个键（不分下划线、大小写）；值是 JSON null 的也返回（NSNull，表示「清掉」）
    static func get(_ d: [String: Any], _ names: String...) -> Any? {
        let want = Set(names.map(norm))
        for (k, v) in d where want.contains(norm(k)) { return v }
        return nil
    }

    static func has(_ d: [String: Any], _ names: String...) -> Bool {
        let want = Set(names.map(norm))
        return d.keys.contains { want.contains(norm($0)) }
    }

    /// 非空字符串（去掉首尾空白）；数字也收
    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID():
            return n.stringValue
        default:
            return nil
        }
    }

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber where CFGetTypeID(n) != CFBooleanGetTypeID(): return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    /// 布尔：true / false，也收 "true" / "是"、1 / 0；看不出来为 nil
    static func bool(_ v: Any?) -> Bool? {
        switch v {
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return n.boolValue
        case let n as NSNumber: return n.intValue == 1 ? true : n.intValue == 0 ? false : nil
        case let s as String:
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "1", "是", "对": return true
            case "false", "no", "0", "否", "不": return false
            default: return nil
            }
        default: return nil
        }
    }

    /// 整数（9.5 不算）
    static func int(_ v: Any?) -> Int? {
        guard let d = number(v), d.rounded() == d, abs(d) < 1e9 else { return nil }
        return Int(d)
    }

    /// "09:00"、"9:05"、"21：30"、"9点"、"9点半"、"21点15分"
    static func time(_ s: String) -> (hour: Int, minute: Int)? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let m = t.wholeMatch(of: #/(\d{1,2})[:：](\d{1,2})(?:[:：]00)?/#) { return (Int(m.1)!, Int(m.2)!) }
        if let m = t.wholeMatch(of: #/(\d{1,2})点(半|(\d{1,2})分?)?/#) {
            let h = Int(m.1)!
            if m.2 == "半" { return (h, 30) }
            return (h, m.3.flatMap { Int($0) } ?? 0)
        }
        return nil
    }

    /// 一次性的时刻：ISO 8601（带时区）、"2026-12-03 21:00"、"今天 21:00" / "明天 09:00" / "后天 …"、只有钟点（= 下一个这个钟点）
    static func at(_ raw: String, now: Date, calendar: Calendar) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let days: [(word: String, offset: Int, evening: Bool)] = [
            ("今天", 0, false), ("今晚", 0, true), ("明天", 1, false), ("明早", 1, false), ("明晚", 1, true), ("后天", 2, false),
            ("today", 0, false), ("tonight", 0, true), ("tomorrow", 1, false),
        ]
        for d in days where s.lowercased().hasPrefix(d.word) {
            s = String(s.dropFirst(d.word.count)).trimmingCharacters(in: .whitespaces)
            guard var hm = time(s) else { return nil }
            if d.evening && hm.hour < 12 { hm.hour += 12 }      // 「今晚 9:00」是 21:00
            let base = calendar.date(byAdding: .day, value: d.offset, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: hm.hour, minute: hm.minute, second: 0, of: base)
        }
        if let hm = time(s) {
            guard (0...23).contains(hm.hour), (0...59).contains(hm.minute) else { return nil }
            return calendar.nextDate(after: now, matching: DateComponents(hour: hm.hour, minute: hm.minute, second: 0), matchingPolicy: .nextTime)
        }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        let flat = s.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "/", with: "-")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = fmt
            if let d = f.date(from: flat) { return d }
        }
        return nil
    }

    /// 星期：[1, 3]、["周一", "三"]、"工作日" / "周末" / "每天"、"mon,wed"。1 = 周一 … 7 = 周日；不认识的名字 → nil
    static func weekdays(_ v: Any?) -> [Int]? {
        func one(_ x: Any) -> Int? {
            if let n = int(x) { return n }
            guard var s = (x as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), !s.isEmpty else { return nil }
            for p in ["星期", "礼拜", "周"] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
            let zh = ["一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "日": 7, "天": 7, "七": 7]
            if let n = zh[s] { return n }
            let en = ["mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7]
            return s.count >= 3 ? en[String(s.prefix(3))] : nil
        }
        switch v {
        case let list as [Any]:
            let out = list.compactMap(one)
            return out.count == list.count ? out : nil
        case let s as String:
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "工作日", "workdays", "weekdays": return [1, 2, 3, 4, 5]
            case "周末", "weekend", "weekends": return [6, 7]
            case "每天", "everyday", "daily": return [1, 2, 3, 4, 5, 6, 7]
            default:
                let parts = s.split(whereSeparator: { ",，、 ".contains($0) }).map(String.init)
                let out = parts.compactMap(one)
                return !parts.isEmpty && out.count == parts.count ? out : nil
            }
        case let x?:
            return one(x).map { [$0] }
        default:
            return nil
        }
    }

    /// 探针脚本存成什么文件名：看 #! 那一行，方便人在任务目录里认出来（跑的时候照样按 #! 来）
    static func scriptName(_ script: String) -> String {
        guard script.hasPrefix("#!") else { return "probe.sh" }
        let first = script.prefix { $0 != "\n" }.lowercased()
        if first.contains("python") { return "probe.py" }
        if first.contains("node") || first.contains("deno") || first.contains("bun") { return "probe.js" }
        if first.contains("ruby") { return "probe.rb" }
        if first.contains("osascript") { return "probe.applescript" }
        return "probe.sh"
    }

    static func scriptProblem(_ script: String) -> String? {
        if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "条件任务要写探针脚本（trigger.script）" }
        if script.utf8.count > maxScriptBytes { return "探针脚本有 \(script.utf8.count / 1024) KB，最多 \(maxScriptBytes / 1024) KB：探针只管查有没有新东西，处理留给之后那一轮" }
        if script.split(separator: "\n", omittingEmptySubsequences: false).count > maxScriptLines { return "探针脚本超过 \(maxScriptLines) 行：探针只管查有没有新东西，处理留给之后那一轮" }
        if script.contains("\u{0}") { return "探针脚本里有 NUL 字符" }
        return nil
    }

    static func utterance(_ a: [String: Any]) -> Result<String, TaskToolError> {
        guard let u = string(get(a, "utterance")) else { return .failure(TaskToolError("缺 utterance：写用户的原话")) }
        if u.count > maxUtterance { return .failure(TaskToolError("utterance 超过 \(maxUtterance) 字：写用户说的那句原话，补充放 note")) }
        return .success(u)
    }

    /// note：nil = 没写或写了空的
    static func note(_ a: [String: Any]) -> Result<String?, TaskToolError> {
        let n = string(get(a, "note"))
        if let n, n.count > maxNote { return .failure(TaskToolError("note 超过 \(maxNote) 字：只写原话里的指代是什么（路径、网址）")) }
        return .success(n)
    }

    /// summary：给用户在确认卡上看的那一句。nil = 没写或写了空的
    static func summary(_ a: [String: Any]) -> Result<String?, TaskToolError> {
        let v = string(get(a, "summary"))?.replacingOccurrences(of: "\n", with: " ")
        if let v, v.count > maxSummary {
            return .failure(TaskToolError("summary 超过 \(maxSummary) 字：一句话说到时候做什么（「提醒你当面和小王说报价的事」），细节放 note"))
        }
        return .success(v)
    }

    enum GrantChange: Equatable {
        /// 没写（新建 = 只读，修改 = 不动）
        case absent
        /// 写了空的 / null：只读（修改时 = 收回放行）
        case readOnly
        case granted(String)
    }

    static func grant(_ a: [String: Any]) -> GrantChange {
        guard has(a, "grant") else { return .absent }
        guard let g = string(get(a, "grant")) else { return .readOnly }
        return .granted(String(g.prefix(300)))
    }

    /// thread：有结果的一轮放进哪份对话。没写为 nil（新建 = 默认，修改 = 不动）
    static func thread(_ a: [String: Any]) -> Result<TaskThread?, TaskToolError> {
        guard has(a, "thread", "conversation") else { return .success(nil) }
        guard let raw = string(get(a, "thread", "conversation")) else { return .success(.standard) }
        guard let t = TaskThread.parse(raw) else {
            return .failure(TaskToolError("thread 看不懂：\"\(raw)\"。origin（发回这份对话，由你接着办）/ fresh（每次新开一份对话）/ daily（同一天的接在一份里）/ weekly（同一周的）/ always（一直同一份）选一个"))
        }
        return .success(t)
    }

    /// when_busy：发回这份对话时它正在跑一轮怎么办。没写为 nil（新建 = 默认，修改 = 不动）
    static func busy(_ a: [String: Any]) -> Result<TaskBusy?, TaskToolError> {
        guard has(a, "when_busy", "busy") else { return .success(nil) }
        guard let raw = string(get(a, "when_busy", "busy")) else { return .success(.standard) }
        guard let b = TaskBusy.parse(raw) else {
            return .failure(TaskToolError("when_busy 看不懂：\"\(raw)\"。interject（插话，随下一步带进去）/ wait（等这一轮做完再发）选一个"))
        }
        return .success(b)
    }

    /// 发不回来时回给 Agent 的话
    static let noOrigin = "这份对话没有留记录（设置 → 通用「保存语音与对话记录」关着），到时候发不回这份对话：thread 换一种（不写就是接在任务自己当天那份对话里），或者请用户先打开那个开关。"

    /// trigger 对象 → 触发器。current：修改时原来的触发器（条件任务没写 script、filter 的沿用原来的）
    static func trigger(_ v: Any?, now: Date, calendar: Calendar, current: TaskTrigger? = nil) -> Result<TaskTriggerDraft, TaskToolError> {
        func fail(_ s: String) -> Result<TaskTriggerDraft, TaskToolError> { .failure(TaskToolError(s)) }
        guard let t = v as? [String: Any] else { return fail("缺 trigger：写什么时候跑（{\"kind\": \"daily\", \"time\": \"09:00\"} 这样）") }
        guard let kindRaw = string(get(t, "kind", "type")) else { return fail("trigger 缺 kind：once / daily / weekly / daily_idle / condition 选一个") }
        func hm() -> Result<(Int, Int), TaskToolError> {
            if let s = string(get(t, "time", "at")) {
                guard let x = time(s) else { return .failure(TaskToolError("time 要写成 \"09:00\" 这样（24 小时制），收到的是 \"\(s)\"")) }
                return .success((x.hour, x.minute))
            }
            if let h = int(get(t, "hour")) { return .success((h, int(get(t, "minute")) ?? 0)) }
            return .failure(TaskToolError("缺 time：写几点跑，\"09:00\" 这样"))
        }
        var draft: TaskTriggerDraft
        switch norm(kindRaw) {
        case "once", "onetime":
            var date: Date?
            if let m = number(get(t, "in_minutes", "after_minutes")) {
                guard m > 0 else { return fail("in_minutes 要大于 0") }
                date = now.addingTimeInterval(m * 60)
            } else if let s = string(get(t, "at", "time", "date")) {
                guard let d = at(s, now: now, calendar: calendar) else {
                    return fail("at 看不懂：\"\(s)\"。写本机时间 \"2026-12-03 21:00\"、\"今天 21:00\" 或 \"明天 09:00\"")
                }
                date = d
            }
            guard var d = date else { return fail("once 要写 at（几点跑）或 in_minutes（多少分钟后）") }
            d = Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded(.down))
            if d < now.addingTimeInterval(-60) {
                return fail("这个时间已经过了（\(stamp(d, calendar))），现在是 \(stamp(now, calendar))")
            }
            if d > now.addingTimeInterval(400 * 86400) { return fail("时间太远了（\(stamp(d, calendar))），一次性任务最多定到一年以后") }
            draft = TaskTriggerDraft(trigger: .once(d))
        case "daily", "everyday":
            switch hm() {
            case .failure(let e): return .failure(e)
            case .success(let x): draft = TaskTriggerDraft(trigger: .daily(hour: x.0, minute: x.1))
            }
        case "weekly":
            guard let raw = get(t, "weekdays", "days", "weekday") else { return fail("weekly 要写 weekdays：1 = 周一 … 7 = 周日，比如 [1, 3]") }
            guard let days = weekdays(raw) else { return fail("weekdays 看不懂：写 1（周一）… 7（周日）的数组，比如 [1, 3]") }
            switch hm() {
            case .failure(let e): return .failure(e)
            case .success(let x): draft = TaskTriggerDraft(trigger: .weekly(weekdays: Array(Set(days)).sorted(), hour: x.0, minute: x.1))
            }
        case "dailyidle", "idle", "firstidle":
            guard let h = int(get(t, "after_hour", "hour")) else { return fail("daily_idle 要写 after_hour：每天几点以后（0–23）") }
            draft = TaskTriggerDraft(trigger: .dailyIdle(afterHour: h, idleMinutes: int(get(t, "idle_minutes")) ?? 10))
        case "condition", "probe", "watch":
            let old = current?.probe
            let every = number(get(t, "every_minutes", "interval_minutes", "minutes"))
            guard let every = every ?? old.map({ Double($0.interval) / 60 }) else {
                return fail("条件任务要写 every_minutes：每几分钟跑一次探针")
            }
            guard every >= minEvery else { return fail("探针最勤每 \(Int(minEvery)) 分钟跑一次") }
            guard every <= maxEvery else { return fail("探针最长每 \(Int(maxEvery)) 分钟（一天）跑一次；一天看一次就够的，用按时间的任务") }
            var script: String?
            if let s = get(t, "script") as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let p = scriptProblem(s) { return fail(p) }
                script = s
            } else if old == nil {
                return fail("条件任务要写探针脚本（trigger.script）")
            }
            // 修改时：没写 filter 的沿用原来的；写了空的 / null = 不再筛
            let filter: String? = has(t, "filter") ? string(get(t, "filter")).map { String($0.prefix(300)) } : old?.filter
            // 只等一次：修改时没写的沿用原来的；写了 null = 关掉（一直盯着）
            var once = old?.stopAfterHit ?? false
            if has(t, "stop_after_hit", "once", "only_once") {
                let raw = get(t, "stop_after_hit", "once", "only_once")
                if raw is NSNull { once = false } else {
                    guard let b = bool(raw) else { return fail("stop_after_hit 要写 true 或 false") }
                    once = b
                }
            }
            let name = script.map(scriptName) ?? old!.script
            draft = TaskTriggerDraft(trigger: .condition(TaskProbe(script: name, interval: Int((every * 60).rounded()), filter: filter, stopAfterHit: once)),
                                     script: script)
        default:
            return fail("不认识的 kind：\"\(kindRaw)\"。once / daily / weekly / daily_idle / condition 选一个")
        }
        if let p = draft.trigger.problem { return fail("触发器不对：\(p)") }
        return .success(draft)
    }

    static func stamp(_ d: Date, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}

/// 从用户点了确认到保存，只使用这份脚本和同一执行环境。摘要仅供本进程核对，
/// 不将环境变量、原脚本、会话上下文或探针输出写入日志或发回工具调用方。
private struct TaskTrialPlan {
    let id = UUID()
    let key: String
    let signature: String
    let definition: TaskDefinition
    let previous: TaskDefinition?
    let script: String
    let fileName: String
    let directory: URL
    let destination: URL
    let environment: [String: String]
    let fingerprint: SHA256.Digest

    var executable: Bool { script.hasPrefix("#!") }
    var scriptURL: URL { directory.appendingPathComponent(fileName) }
    var state: URL { directory.appendingPathComponent("state", isDirectory: true) }
    var unsaved: String { previous == nil ? "没有创建任务" : "任务没改" }

    init?(key: String, signature: String, definition: TaskDefinition, previous: TaskDefinition?, script: String,
          caller: TaskToolCaller, drafts: URL, tasks: URL) {
        guard let fileName = definition.trigger.probe?.script, fileName == TaskToolArgs.scriptName(script) else { return nil }
        self.key = key
        self.signature = signature
        self.definition = definition
        self.previous = previous
        self.script = script
        self.fileName = fileName
        directory = drafts.appendingPathComponent(id.uuidString, isDirectory: true)
        destination = tasks.appendingPathComponent(definition.id.uuidString, isDirectory: true)
        environment = ShellProbeRunner.environment(directory: directory, taskID: definition.id)
        guard let hash = Self.hash(key, caller.context, definition, previous, script, directory, destination, environment)
            else { return nil }
        fingerprint = hash
    }

    func matches(_ context: TaskContext?, current: TaskDefinition?) -> Bool {
        guard current == previous else { return false }
        let env = ShellProbeRunner.environment(directory: directory, taskID: definition.id)
        return Self.hash(key, context, definition, current, script, directory, destination, env) == fingerprint
    }

    private static func hash(_ key: String, _ context: TaskContext?, _ proposed: TaskDefinition, _ old: TaskDefinition?,
                             _ script: String, _ directory: URL, _ destination: URL, _ env: [String: String]) -> SHA256.Digest? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let shebang = script.hasPrefix("#!") ? String(script.dropFirst(2).prefix { !$0.isNewline }) : "/bin/sh"
        let words = shebang.split(whereSeparator: \.isWhitespace).map(String.init)
        var interpreters = [String]()
        if let command = words.first {
            interpreters.append(fileIdentity(URL(fileURLWithPath: command)))
            if command == "/usr/bin/env", let name = words.dropFirst().first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) {
                let search = (env["PATH"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
                if let selected = search.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
                    interpreters.append(fileIdentity(selected))
                }
            }
        }
        var previousVersion = ""
        if let oldName = old?.trigger.probe?.script {
            guard TaskStore.relativeScriptProblem(oldName) == nil else { return nil }
            let prior = destination.appendingPathComponent(oldName)
            if FileManager.default.fileExists(atPath: prior.path) {
                guard let bytes = safeScript(prior), prior.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().appendingPathComponent(oldName).path else { return nil }
                previousVersion = fileIdentity(prior) + SHA256.hash(data: bytes).description
            }
        }
        let locations = [directory.path, directory.deletingLastPathComponent().resolvingSymlinksInPath().path,
                         destination.resolvingSymlinksInPath().path, fileIdentity(destination), previousVersion]
        // 对 UTF-8 字节而非 Swift String 的规范等价性做比较。各字段以 JSON 独立编码以保留边界。
        do {
            let fields = try [encoder.encode(context), encoder.encode(proposed), encoder.encode(old),
                              encoder.encode(env), encoder.encode(interpreters), encoder.encode(locations),
                              Data(key.utf8), Data(script.utf8)]
            return try SHA256.hash(data: encoder.encode(fields))
        } catch { return nil }
    }

    static func fileIdentity(_ url: URL) -> String {
        var st = stat()
        let path = url.resolvingSymlinksInPath().path
        guard stat(path, &st) == 0 else { return path + "|missing" }
        if st.st_mode & S_IFMT == S_IFDIR { return "\(path)|\(st.st_dev)|\(st.st_ino)|\(st.st_mode)" }
        return "\(path)|\(st.st_dev)|\(st.st_ino)|\(st.st_mode)|\(st.st_mtimespec.tv_sec)|\(st.st_mtimespec.tv_nsec)"
    }

    static func safeScript(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size <= TaskToolArgs.maxScriptBytes else { return nil }
        return try? handle.read(upToCount: TaskToolArgs.maxScriptBytes + 1)
    }

    static func ordinaryDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    var draftIdentity: String {
        [directory, state, scriptURL].map(Self.fileIdentity).joined(separator: "\n")
    }

    /// 只有用户在确认卡上同意之后才创建。创建失败不接管或删除已有目录。
    func prepare(check: () throws -> Void) throws -> String {
        try check()
        let fm = FileManager.default, base = directory.deletingLastPathComponent()
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: attrs)
        guard Self.ordinaryDirectory(base) else { throw CocoaError(.fileWriteNoPermission) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attrs)
        do {
            try fm.createDirectory(at: state, withIntermediateDirectories: false, attributes: attrs)
            if previous?.trigger.probe != nil {
                let seed = destination.appendingPathComponent("state", isDirectory: true)
                guard Self.ordinaryDirectory(destination) else { throw CocoaError(.fileReadNoPermission) }
                if fm.fileExists(atPath: seed.path) { try TaskTools.copyContents(of: seed, to: state, check: check) }
            }
            try check()
            try Self.writeScript(script, to: scriptURL, replacing: false)
            return draftIdentity
        } catch {
            TaskTools.removeDraft(directory)
            throw error
        }
    }

    func verifyDraft() -> Bool {
        Self.ordinaryDirectory(directory.deletingLastPathComponent()) && Self.ordinaryDirectory(directory) &&
        Self.ordinaryDirectory(state) && Self.safeScript(scriptURL) == Data(script.utf8) &&
        FileManager.default.isExecutableFile(atPath: scriptURL.path) == executable
    }

    /// 在同一目录把原文字节和执行权限都准备好，再一次性安装。
    static func writeScript(_ script: String, to url: URL, replacing: Bool) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(".trial-" + UUID().uuidString)
        try Data(script.utf8).write(to: staging, options: .withoutOverwriting)
        defer { unlink(staging.path) }
        guard chmod(staging.path, script.hasPrefix("#!") ? 0o700 : 0o600) == 0,
              renamex_np(staging.path, url.path, replacing ? 0 : UInt32(RENAME_EXCL)) == 0
        else { throw CocoaError(.fileWriteNoPermission) }
    }

}

// MARK: - 工具

/// 主线程使用
final class TaskTools {
    static let shared = TaskTools(store: .shared)

    static let createName = "tapkite_task_create"
    static let listName = "tapkite_task_list"
    static let updateName = "tapkite_task_update"
    static let disableName = "tapkite_task_disable"
    static let enableName = "tapkite_task_enable"
    static let deleteName = "tapkite_task_delete"
    static let names = [createName, listName, updateName, disableName, enableName, deleteName]
    /// Claude 那边看到的名字（mcp__<服务名 tapkite>__<工具名>）：建会话时放进 allowedTools，不然 Claude 每调一次先弹一张写着工具名的权限卡，
    /// 建、改、删 TapKite 自己会再确认一遍，问两次没意义
    static let claudeToolNames = names.map { "mcp__tapkite__" + $0 }
    /// 确认卡上的两个选项（kind 照 ACP 的写，卡片按它排主按钮 / 只有字的按钮）
    static let allowOption = "tapkite-task-allow"
    static let denyOption = "tapkite-task-deny"
    static let trialCancelOption = "tapkite-task-trial-cancel"

    let store: TaskStore
    /// 按会话的 mcpKey 找发起的那个对话（main.swift 接到 Coordinator）；nil = 没人看着
    var caller: (String) -> TaskToolCaller? = { _ in nil }
    /// 确认前的草稿（探针脚本、试跑留下的游标）
    let draftsRoot: URL
    /// 用户在确认卡上同意过的事记多久：试跑没通过、Agent 改好脚本再提同一张卡时不用再问
    var consentLifetime: TimeInterval = 30 * 60
    /// 同意一次之后，试跑没通过还能不问用户再试几次
    static let consentRetries = 2
    /// 试跑最多等多久（比平时的 60 秒短：用户在等，后端等工具也有上限）
    var probeTimeout: TimeInterval = 20
    /// 试跑一次探针（后台线程上调；测试里可以换掉）
    var runProbe: ((_ script: URL, _ dir: URL, _ state: URL, _ id: UUID, _ timeout: TimeInterval) -> TaskProbeOutcome)?

    private let probeQueue = DispatchQueue(label: "tapkite.tasks.tools", qos: .userInitiated, attributes: .concurrent)
    /// 等用户点的确认卡
    private var pending: [UUID: Proposal] = [:]
    /// 用户点了确认之后的那次试跑。试跑期间仍占据同一提议，防止重复请求绕开或重复执行试跑。
    private final class Trial {
        enum Phase { case ready, running, finished }
        let plan: TaskTrialPlan
        let caller: TaskToolCaller
        let started: Date
        let deadline: DispatchTime
        let process = TaskTrialProcess()
        let reply: (TaskToolResult) -> Void
        /// 用户同意的是哪张卡（consentKey）、卡的标题
        let consent: String
        let title: String
        var phase: Phase = .ready
        var close: ((String) -> Void)?
        /// 已经先回过 Agent 了（等不及）：之后的结果捎在下一句前面
        var replied: Bool
        var draftIdentity: String?

        init(plan: TaskTrialPlan, caller: TaskToolCaller, started: Date, consent: String, title: String, replied: Bool,
             reply: @escaping (TaskToolResult) -> Void) {
            self.plan = plan
            self.caller = caller
            self.started = started
            self.consent = consent
            self.title = title
            self.replied = replied
            self.reply = reply
            deadline = .now() + max(0, min(45, caller.replyWithin) - Date().timeIntervalSince(started))
        }

        func finishCard(_ message: String) {
            phase = .finished
            let dismiss = close
            close = nil
            dismiss?(message)
        }
    }
    private var trials = [UUID: Trial]()
    var pendingCount: Int { pending.count + trials.count }

    private func proposed(_ key: String, _ signature: String) -> Bool {
        pending.values.contains { $0.key == key && $0.signature == signature } ||
        trials.values.contains { $0.plan.key == key && $0.plan.signature == signature }
    }

    /// 用户在确认卡上同意过的（会话 + 卡上的内容）：到什么时候、试跑没通过还能不问再试几次
    private var consents = [String: (expires: Date, left: Int)]()

    /// 同意的是「这个会话里、卡上写着这些内容的这件事」：标题和几行字一字不差才算同一张
    private static func consentKey(_ key: String, _ r: AgentPermissionRequest) -> String {
        [key, r.title, r.detail ?? ""].joined(separator: "\n")
    }

    /// 这张卡用户刚同意过、试跑没通过：再试一次不用问。用掉一次
    private func takeConsent(_ k: String) -> Bool {
        consents = consents.filter { $0.value.expires > Date() }
        guard let c = consents[k], c.left > 0 else { return false }
        consents[k] = (c.expires, c.left - 1)
        return true
    }

    /// 一件要用户确认的事
    private struct Proposal {
        let id: UUID
        let key: String
        /// 同一个会话里一模一样的提议不再放第二张卡
        let signature: String
        let request: AgentPermissionRequest
        /// 带着新探针的：用户点了允许先试跑，跑通了才真去做（apply 这时不用）
        var plan: TaskTrialPlan? = nil
        /// 用户点了允许：真去做，返回回给 Agent 的
        let apply: () -> TaskToolResult
        /// 没同意（点了不、插话了、卡片关了）：清掉草稿
        let discard: () -> Void
        let declined: String
    }

    init(store: TaskStore, draftsRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-task-drafts", isDirectory: true)) {
        self.store = store
        self.draftsRoot = draftsRoot
    }

    private var calendar: Calendar { store.clock.calendar }
    private var taskRoot: URL { store.dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-tasks", isDirectory: true) }

    /// 一次工具调用（主线程）。done 只调一次，在主线程
    func call(_ name: String, arguments a: [String: Any], key: String, done: @escaping (TaskToolResult) -> Void) {
        let who = caller(key)
        Log.info("任务工具：\(name)" + (who == nil ? "（没人看着的会话）" : ""))
        if name == Self.listName { done(list()); return }
        guard Self.names.contains(name) else { done(.fail("没有这个工具：\(name)")); return }
        guard let who else { done(.fail(Self.unattended)); return }
        switch name {
        case Self.createName: create(a, key: key, caller: who, done: done)
        case Self.updateName: update(a, key: key, caller: who, done: done)
        case Self.deleteName: delete(a, key: key, caller: who, done: done)
        case Self.disableName: done(setEnabled(a, false))
        default: done(setEnabled(a, true))
        }
    }

    static let unattended = "这个会话现在没有人看着（定时任务自己跑的一轮、后台整理，或者对话卡片已经关了）：建、改、停、删任务都要用户在卡片上点，现在做不了。需要的话把建议写进结论，等用户回来说。"

    // MARK: 新建

    private func create(_ a: [String: Any], key: String, caller: TaskToolCaller, done: @escaping (TaskToolResult) -> Void) {
        let started = Date()      // replyWithin 从收到调用算：试跑探针也占时间
        let now = store.now
        let utterance: String, note: String?, summary: String?, draft: TaskTriggerDraft
        switch TaskToolArgs.utterance(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let u): utterance = u }
        switch TaskToolArgs.note(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let n): note = n }
        switch TaskToolArgs.summary(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let x): summary = x }
        switch TaskToolArgs.trigger(TaskToolArgs.get(a, "trigger"), now: now, calendar: calendar) {
        case .failure(let e): done(.fail(e.message)); return
        case .success(let d): draft = d
        }
        let permission: TaskPermission
        if case .granted(let g) = TaskToolArgs.grant(a) { permission = .granted(g) } else { permission = .readOnly }
        let thread: TaskThread
        switch TaskToolArgs.thread(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let t): thread = t ?? .standard }
        let busy: TaskBusy
        switch TaskToolArgs.busy(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let b): busy = b ?? .standard }
        // 发回这份对话：记下是哪份对话（对话记录的 id）；没留记录的发不回来，现在就说，不要建一条到时候落空的
        if thread == .origin, caller.conversation == nil { done(.fail(TaskToolArgs.noOrigin)); return }
        var context = caller.context ?? TaskContext()
        context.note = note
        // 一样的已经有了：不再建（用户说了两遍、或者先前「还在等」之后 Agent 又提了一次）
        if let same = store.tasks.first(where: { $0.def.utterance == utterance && $0.def.trigger == draft.trigger }) {
            done(.ok("已经有一条一样的任务了（id \(same.id.uuidString)，\(same.def.enabled ? "启用着" : "停用着")），没有再建" + (same.def.enabled ? "。" : "；要恢复用 \(Self.enableName)。")))
            return
        }
        let signature = ["create", utterance, Self.json(draft.trigger), draft.script ?? ""].joined(separator: "\n")
        if proposed(key, signature) {
            done(.ok("同样的任务已经在等用户确认了，确认卡还在卡片栏里：不要再提一遍。")); return
        }
        let def = TaskDefinition(utterance: utterance, context: context == TaskContext() ? nil : context, trigger: draft.trigger,
                                 permission: permission, created: now, thread: thread, summary: summary,
                                 origin: thread == .origin ? caller.conversation : nil, busy: thread == .origin ? busy : .standard)
        let kindWord = draft.trigger.probe == nil ? "定时任务" : "条件任务"
        let declined = "用户没同意（点了「不建」，或者在等确认时说了别的），这条\(kindWord)没有建。不要再提同一条；用户要的话会说怎么改。"
        let request = Self.request(title: "新建" + kindWord, rows: Self.createRows(def, now: now, calendar: calendar, here: caller.conversation), allow: "建这条任务", deny: "不建")
        guard let script = draft.script, draft.trigger.probe != nil else {
            let p = Proposal(id: def.id, key: key, signature: signature, request: request,
                             apply: { [unowned self] in self.applyCreate(def, draftDir: nil) }, discard: {}, declined: declined)
            propose(p, caller: caller, started: started, done: done)
            return
        }
        proposeTrial(def, previous: nil, script: script, request: request, declined: declined + "也不要自己去运行那段探针脚本。",
                     key: key, signature: signature, caller: caller, started: started, done: done)
    }

    /// 用户点了「建这条任务」（条件任务：试跑也过了）：草稿里的探针和试跑留下的游标搬进任务目录，再加进清单（add 的那个提交连探针一起进 git）
    private func applyCreate(_ def: TaskDefinition, draftDir: URL?, script: String? = nil) -> TaskToolResult {
        defer { if let draftDir { Self.removeDraft(draftDir) } }
        if let p = def.trigger.problem { return .fail("触发器不对：\(p)，没有建") }
        let fm = FileManager.default
        var dir: URL?
        if let draftDir, let name = def.trigger.probe?.script, let script {
            do {
                // 只接管本次创建成功的目录，重名或链接都不接管、更不能在失败时删除。
                try fm.createDirectory(at: taskRoot, withIntermediateDirectories: true)
                let d = taskRoot.appendingPathComponent(def.id.uuidString, isDirectory: true)
                try fm.createDirectory(at: d, withIntermediateDirectories: false)
                dir = d
                try TaskTrialPlan.writeScript(script, to: d.appendingPathComponent(name), replacing: false)
                let state = draftDir.appendingPathComponent("state", isDirectory: true)
                try Self.copyContents(of: state, to: store.probeStateDir(def.id))
            } catch {
                if let dir { try? fm.removeItem(at: dir) }
                return .fail("探针脚本放不进任务目录（\(error.localizedDescription)），没有建")
            }
        }
        guard let t = store.add(def, by: .agent) else {
            if let dir { try? fm.removeItem(at: dir) }
            return .fail("清单没收下这条任务（详见 TapKite 的日志），没有建")
        }
        // add 的提交已经带上了探针；万一以后不一样了，这里兜一次（没有改动就什么都不做）
        store.commitFiles(by: .agent, what: "新建任务「\(TaskStore.clip(def.utterance))」的探针")
        Log.info("任务工具：用户确认，建好「\(TaskStore.clip(def.utterance))」")
        var s = "用户确认了，任务建好了（id \(t.id.uuidString)）：\(Self.whenLine(t.def.trigger, now: store.now, calendar: calendar))，\(t.def.permission.summary)。"
        if let p = t.def.trigger.probe {
            s += "TapKite 每\(TaskTrigger.interval(p.interval))在本机跑一次探针，查到新东西才开一轮去处理"
                + (p.stopAfterHit ? "；只等一次，等到了、处理出结果就停用。" : "。")
        } else if let next = t.state.nextRun {
            s += "下一次：\(Self.when(next, now: store.now, calendar: calendar))。"
        }
        return .ok(s + "确认卡上已经写了细节，回答里一句话告诉用户就行，不用再报卡片。")
    }

    // MARK: 修改

    private func update(_ a: [String: Any], key: String, caller: TaskToolCaller, done: @escaping (TaskToolResult) -> Void) {
        let started = Date()
        let now = store.now
        let t: TapKiteTask
        switch find(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let x): t = x }
        var def = t.def
        if TaskToolArgs.has(a, "utterance") {
            switch TaskToolArgs.utterance(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let u): def.utterance = u }
        }
        if TaskToolArgs.has(a, "note") {
            switch TaskToolArgs.note(a) {
            case .failure(let e): done(.fail(e.message)); return
            case .success(let n):
                var c = def.context ?? TaskContext()
                c.note = n
                def.context = c == TaskContext() ? nil : c
            }
        }
        if TaskToolArgs.has(a, "summary") {
            switch TaskToolArgs.summary(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let x): def.summary = x }
        }
        var script: String?
        if TaskToolArgs.has(a, "trigger") {
            switch TaskToolArgs.trigger(TaskToolArgs.get(a, "trigger"), now: now, calendar: calendar, current: t.def.trigger) {
            case .failure(let e): done(.fail(e.message)); return
            case .success(let d):
                def.trigger = d.trigger
                script = d.script
            }
            // 一次性的改了时间：要的就是再跑一次（跑过的会被停用）
            if def.trigger.isOnce, def.trigger != t.def.trigger { def.enabled = true }
        }
        switch TaskToolArgs.grant(a) {
        case .absent: break
        case .readOnly: def.permission = .readOnly
        case .granted(let g): def.permission = .granted(g)
        }
        switch TaskToolArgs.thread(a) {
        case .failure(let e): done(.fail(e.message)); return
        case .success(let t):
            if let t {
                def.thread = t
                // 改成发回这份对话：记的是现在提出修改的这一份（不一定是当初建它的那一份）；改成别的：不再记
                if t == .origin {
                    guard let here = caller.conversation else { done(.fail(TaskToolArgs.noOrigin)); return }
                    def.origin = here
                } else {
                    def.origin = nil
                    def.busy = .standard
                }
            }
        }
        switch TaskToolArgs.busy(a) {
        case .failure(let e): done(.fail(e.message)); return
        case .success(let b): if let b, def.thread == .origin { def.busy = b }
        }
        // 脚本和现在的一字不差：不算改
        if let s = script, let name = t.def.trigger.probe?.script, def.trigger.probe?.script == name {
            let url = taskRoot.appendingPathComponent(t.id.uuidString, isDirectory: true).appendingPathComponent(name)
            if TaskTrialPlan.safeScript(url) == Data(s.utf8),
               FileManager.default.isExecutableFile(atPath: url.path) == s.hasPrefix("#!") { script = nil }
        }
        guard def != t.def || script != nil else { done(.ok("没有要改的：给的和现在一样（\(Self.describe(t, now: now, calendar: calendar).replacingOccurrences(of: "\n", with: "；"))）。")); return }
        let signature = ["update", t.id.uuidString, Self.json(def), script ?? ""].joined(separator: "\n")
        if proposed(key, signature) {
            done(.ok("同样的修改已经在等用户确认了，确认卡还在卡片栏里：不要再提一遍。")); return
        }
        let old = t.def, newDef = def
        let declined = "用户没同意（点了「不改」，或者在等确认时说了别的），任务没改，还是原来的样子。"
        let request = Self.request(title: "修改任务", rows: Self.updateRows(old, newDef, newScript: script != nil, now: now, calendar: calendar, here: caller.conversation),
                                   allow: "就这么改", deny: "不改")
        // 原来没有探针（按时间的改成条件的）：试跑留下的游标当起点搬过去；原来就有的，接着用它自己的游标，试跑在一份拷贝上做
        guard let script, def.trigger.probe != nil else {
            let p = Proposal(id: UUID(), key: key, signature: signature, request: request,
                             apply: { [unowned self] in self.applyUpdate(old, newDef, script: nil, draftDir: nil) },
                             discard: {}, declined: declined)
            propose(p, caller: caller, started: started, done: done)
            return
        }
        proposeTrial(newDef, previous: old, script: script, request: request, declined: declined + "也不要自己去运行那段探针脚本。",
                     key: key, signature: signature, caller: caller, started: started, done: done)
    }

    private func applyUpdate(_ old: TaskDefinition, _ newDef: TaskDefinition, script: String?, draftDir: URL?) -> TaskToolResult {
        defer { if let draftDir { Self.removeDraft(draftDir) } }
        let id = old.id
        guard let t = store.task(id) else { return .fail("这条任务已经不在了（刚被删掉？），没改") }
        guard t.def == old else { return .fail("原任务已变化，请核对后再改。") }
        if let p = newDef.trigger.problem { return .fail("触发器不对：\(p)，没改") }
        let dir = taskRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let oldName = old.trigger.probe?.script, newName = newDef.trigger.probe?.script
        // 文件先准备好，写入失败不能先移走旧脚本。更换文件名也不能覆盖任务目录中的其它文件。
        if script != nil || oldName != newName {
            guard TaskTrialPlan.ordinaryDirectory(dir) else { return .fail("无法核对原任务目录，没改。") }
            var added: URL?
            do {
                if let script, let newName {
                    let url = dir.appendingPathComponent(newName)
                    try TaskTrialPlan.writeScript(script, to: url, replacing: oldName == newName)
                    if oldName != newName { added = url }
                    if oldName == nil, let draftDir {
                        try Self.copyContents(of: draftDir.appendingPathComponent("state", isDirectory: true), to: store.probeStateDir(id))
                    }
                }
                if let oldName, oldName != newName {
                    let prior = dir.appendingPathComponent(oldName)
                    if FileManager.default.fileExists(atPath: prior.path) {
                        guard prior.resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().appendingPathComponent(oldName).path,
                              unlink(prior.path) == 0 else { throw CocoaError(.fileWriteNoPermission) }
                    }
                }
            } catch {
                if let added { unlink(added.path) }
                return .fail("无法安全更新检查脚本或进度，任务没改。请检查任务文件位置和权限。")
            }
        }
        guard let after = store.edit(id, by: .agent, { d in
            d.utterance = newDef.utterance
            d.context = newDef.context
            d.trigger = newDef.trigger
            d.permission = newDef.permission
            d.enabled = newDef.enabled
            d.thread = newDef.thread
            d.origin = newDef.origin
            d.busy = newDef.busy
            d.summary = newDef.summary
        }) else { return .fail("清单没收下这次修改（详见 TapKite 的日志），没改") }
        // 定义没变、只换了脚本：edit 不提交，这里补一次
        if script != nil { store.commitFiles(by: .agent, what: "改了任务「\(TaskStore.clip(after.def.utterance))」的探针脚本") }
        Log.info("任务工具：用户确认，改了「\(TaskStore.clip(after.def.utterance))」")
        return .ok("用户确认了，改好了：" + Self.describe(after, now: store.now, calendar: calendar).replacingOccurrences(of: "\n", with: "；") + "。回答里一句话告诉用户就行。")
    }

    // MARK: 删除、停用、启用

    private func delete(_ a: [String: Any], key: String, caller: TaskToolCaller, done: @escaping (TaskToolResult) -> Void) {
        let t: TapKiteTask
        switch find(a) { case .failure(let e): done(.fail(e.message)); return; case .success(let x): t = x }
        let signature = "delete\n" + t.id.uuidString
        if proposed(key, signature) {
            done(.ok("删这条任务已经在等用户确认了，确认卡还在卡片栏里：不要再提一遍。")); return
        }
        let id = t.id, utterance = t.def.utterance
        let p = Proposal(id: UUID(), key: key, signature: signature,
                         request: Self.request(title: "删除任务", rows: Self.deleteRows(t.def, now: store.now, calendar: calendar),
                                               allow: "移到废纸篓", deny: "留着"),
                         apply: { [unowned self] in
                             guard self.store.task(id) != nil else { return .ok("这条任务已经不在了。") }
                             switch self.store.remove(id, by: .agent, expected: t.def) {
                             case .success: return .ok("用户确认了，已移除任务「\(TaskStore.clip(utterance))」。")
                             case .failure(let error): return .fail(error.localizedDescription)
                             }
                         },
                         discard: {}, declined: "用户没同意（点了「留着」，或者在等确认时说了别的），任务没删。")
        propose(p, caller: caller, started: Date(), done: done)
    }

    private func setEnabled(_ a: [String: Any], _ on: Bool) -> TaskToolResult {
        let t: TapKiteTask
        switch find(a) { case .failure(let e): return .fail(e.message); case .success(let x): t = x }
        let name = "「\(TaskStore.clip(t.def.utterance))」"
        if t.def.enabled == on { return .ok("\(name)本来就\(on ? "启用" : "停用")着，没动。") }
        if on, case .once(let at) = t.def.trigger, let last = t.state.lastRun, last >= at {
            return .fail("\(name)是一次性的，已经在 \(Self.when(at, now: store.now, calendar: calendar)) 跑过了，启用也不会再跑。要再来一次，用 \(Self.updateName) 给它改个新时间（改完自动启用）。")
        }
        store.setEnabled(t.id, on, by: .agent)
        guard let after = store.task(t.id), after.def.enabled == on else { return .fail("没改成（详见 TapKite 的日志）") }
        if !on { return .ok("停用了\(name)（\(after.def.trigger.summary(calendar: calendar))）。定义留着，要恢复用 \(Self.enableName)。回答里一句话告诉用户就行。") }
        var s = "启用了\(name)：\(Self.whenLine(after.def.trigger, now: store.now, calendar: calendar))"
        if let next = after.state.nextRun {
            s += next <= store.now ? "，时间已经过了，马上补跑一次" : "，下一次 \(Self.when(next, now: store.now, calendar: calendar))"
        }
        return .ok(s + "。回答里一句话告诉用户就行。")
    }

    // MARK: 列出

    private func list() -> TaskToolResult {
        let tasks = store.tasks
        guard !tasks.isEmpty else { return .ok("现在一条任务都没有。") }
        let now = store.now
        var lines = ["共 \(tasks.count) 条任务（启用 \(tasks.filter { $0.def.enabled }.count) 条）："]
        for t in tasks {
            lines.append("- 「\(t.def.utterance)」")
            lines.append(Self.describe(t, now: now, calendar: calendar).split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
            if let url = store.scriptURL(t) { lines.append("  探针脚本：\(url.path)") }
        }
        return .ok(lines.joined(separator: "\n"))
    }

    /// 一条任务的几行（列出、修改结果、删除确认里用）
    static func describe(_ t: TapKiteTask, now: Date, calendar: Calendar, withID: Bool = true) -> String {
        var lines: [String] = []
        if withID { lines.append("id \(t.id.uuidString)") }
        if let s = t.def.summary { lines.append("概要：\(s)") }
        if let n = t.def.context?.note, !n.isEmpty { lines.append("说明：\(n)") }
        var head = whenLine(t.def.trigger, now: now, calendar: calendar) + " · " + t.def.permission.summary + " · " + (t.def.enabled ? "启用" : "停用")
        if t.def.enabled, let next = t.state.nextRun { head += " · 下一次 " + when(next, now: now, calendar: calendar) }
        lines.append(head)
        if t.def.thread != .standard { lines.append("结果：" + (threadLabel(t.def, here: nil) ?? t.def.thread.title)) }
        if let last = t.state.lastRun {
            lines.append("上次 \(when(last, now: now, calendar: calendar))" + (t.state.lastOK.map { $0 ? " 成" : " 没成" } ?? "")
                         + (t.state.lastSummary.map { "：\($0)" } ?? ""))
        }
        if t.def.trigger.probe != nil, let p = t.state.lastProbe {
            lines.append("最近一次探针 \(when(p, now: now, calendar: calendar))" + (t.state.lastProbeNote.map { "：\($0)" } ?? "")
                         + (t.state.probeErrors > 0 ? "（连续出错 \(t.state.probeErrors) 次）" : ""))
        }
        // 用户问「那个任务怎么了」时 Agent 答得上来：没跑成正在补救的、汇报过要用户处理的
        if let a = t.state.attention {
            lines.append("需要处理（\(when(a.since, now: now, calendar: calendar)) 汇报过）：\(a.why)。之后没跑成只记下、不再找用户，跑成一次或用户改了任务就恢复")
        } else if let r = t.state.recovery {
            switch r.step {
            case .retry: lines.append("上次没跑成，" + (r.retryAt.map { "\(when($0, now: now, calendar: calendar)) " } ?? "") + "自动重试一次")
            case .repair: lines.append("连着两次没跑成，排着让 Agent 查原因、修")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: 确认

    /// 放确认卡、挂着等：用户点了就回结果；replyWithin 到了还没点先回「还在等」，之后点了的结果走 caller.notify
    private func propose(_ p: Proposal, caller: TaskToolCaller, started: Date, alreadyReplied: Bool = false, done: @escaping (TaskToolResult) -> Void) {
        pending[p.id] = p
        var replied = alreadyReplied
        let reply: (TaskToolResult) -> Void = { r in
            guard !replied else { return }
            replied = true
            done(r)
        }
        Log.info("任务工具：「\(p.request.title)」→ 卡片栏的确认卡，等用户点")
        caller.confirm(p.request) { [weak self] choice in
            guard let self, let p = self.pending.removeValue(forKey: p.id) else { return }
            let allowed = choice == Self.allowOption
            if allowed, let plan = p.plan {
                // 带着新探针：同意的是这张卡上写的事，这时才在本机试跑一次，跑通了直接做
                Log.info("任务工具：「\(p.request.title)」用户允许了 → 试跑探针\(replied ? "（已经先回过 Agent，结果捎在下一句前面）" : "")")
                let consent = Self.consentKey(p.key, p.request)
                self.consents[consent] = (Date().addingTimeInterval(self.consentLifetime), Self.consentRetries)
                let trial = Trial(plan: plan, caller: caller, started: started, consent: consent, title: p.request.title, replied: replied, reply: reply)
                self.trials[plan.id] = trial
                self.startTrial(trial)
                return
            }
            let r: TaskToolResult
            if allowed { r = p.apply() } else { p.discard(); r = .ok(p.declined) }
            Log.info("任务工具：「\(p.request.title)」用户\(allowed ? "允许了" : "没同意")\(replied ? "（已经先回过 Agent，结果捎在下一句前面）" : "")")
            if replied {
                caller.notify("【任务】刚才那张「\(p.request.title)」的确认卡，用户后来点了：" + r.text.replacingOccurrences(of: "【任务】", with: ""))
            } else {
                reply(r)
            }
        }
        guard !replied, pending[p.id] != nil else { return }      // 同步回来了（卡片已经关了）
        let wait = max(1, caller.replyWithin - Date().timeIntervalSince(started))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.pending[p.id] != nil else { return }
            reply(.ok("确认卡已经放在卡片栏了，用户还没点。不要再提一遍：用户点了允许 TapKite 会自己做好（之后 \(Self.listName) 里看得到），点了不同意就算了；结果会捎在用户下一句话前面告诉你。回答里一句话请用户在旁边的卡片上确认就行。"))
        }
    }

    /// 确认卡：几行「键：值」（卡上排成两列）。detail 里是同样的内容拼成的几行字
    static func request(title: String, rows: [(key: String, value: String)], allow: String, deny: String) -> AgentPermissionRequest {
        AgentPermissionRequest(title: title, detail: plain(rows), kind: .other,
                               options: [(id: allowOption, name: allow, kind: "allow_once"), (id: denyOption, name: deny, kind: "reject_once")],
                               rows: rows)
    }

    static func plain(_ rows: [(key: String, value: String)]) -> String { rows.map { $0.key + "：" + $0.value }.joined(separator: "\n") }

    /// 用户在确认卡上看的那一句：Agent 写了 summary 用它，没写用原话
    static func what(_ d: TaskDefinition) -> String { d.summary ?? d.utterance }

    /// 什么时候（一行）：按时间的写钟点和下一次；条件任务写多久查一次、盯到什么时候
    static func whenRow(_ d: TaskDefinition, now: Date, calendar: Calendar) -> String {
        if let p = d.trigger.probe {
            return "每\(TaskTrigger.interval(p.interval))在这台 Mac 上查一次，有新情况才处理；" + (p.stopAfterHit ? "等到一次就停" : "一直盯着")
        }
        return d.enabled ? whenSentence(d.trigger, now: now, calendar: calendar) : whenLine(d.trigger, now: now, calendar: calendar)
    }

    /// 新建的确认卡：做什么、什么时候；命中后还要先判断一道、放行了动作、结果不放默认那份对话时各多一行。
    /// 别的（探针脚本、默认只读、工作目录）不上卡：用户定不了，也不该让他定
    /// 「结果放在」那一行写什么（默认的那种不写：nil）。发回对话的：here 是眼前这份对话，就是它的写「这份对话」，别的写「建它的那份对话」；
    /// 它正在忙时不插话、要等的多写半句
    static func threadLabel(_ d: TaskDefinition, here: UUID?) -> String? {
        guard d.thread != .standard else { return nil }
        guard d.thread == .origin else { return d.thread.title }
        let s = d.origin != nil && d.origin == here ? "发回这份对话，由它接着办" : "发回建它的那份对话，由它接着办"
        return d.busy == .wait ? s + "（它正在忙时等这一轮做完再发）" : s
    }

    static func createRows(_ d: TaskDefinition, now: Date, calendar: Calendar, here: UUID? = nil) -> [(key: String, value: String)] {
        var rows = [(key: "做什么", value: what(d)), (key: "什么时候", value: whenRow(d, now: now, calendar: calendar))]
        if let f = d.trigger.probe?.filter { rows.append(("先判断", f)) }
        if d.permission.level == .granted { rows.append(("可以直接做", d.permission.grant ?? "（没写）")) }
        if let t = threadLabel(d, here: here) { rows.append(("结果放在", t)) }
        return rows
    }

    /// 修改的确认卡：还是那几行，变了的写成「原来的 → 新的」；只换了探针、只改了说明的各写一行，免得卡上看不出改了什么
    static func updateRows(_ old: TaskDefinition, _ new: TaskDefinition, newScript: Bool, now: Date, calendar: Calendar, here: UUID? = nil) -> [(key: String, value: String)] {
        func row(_ key: String, _ a: String?, _ b: String?, none: String, gone: String) -> (key: String, value: String)? {
            if a == b { return b.map { (key, $0) } }
            return (key, (a ?? none) + " → " + (b ?? gone))
        }
        var rows = [(key: String, value: String)]()
        rows.append((key: "做什么", value: what(old) == what(new) ? what(new) : what(old) + " → " + what(new)))
        var when = whenRow(new, now: now, calendar: calendar)
        if let a = old.trigger.probe, let b = new.trigger.probe {
            // 条件任务之间改：只写变了的那一半（多久查一次、盯到什么时候），整句「原来 → 新的」太长，看不出改了哪
            var parts = [String]()
            if a.interval != b.interval { parts.append("每\(TaskTrigger.interval(a.interval))查一次 → 每\(TaskTrigger.interval(b.interval))查一次") }
            if a.stopAfterHit != b.stopAfterHit {
                parts.append((a.stopAfterHit ? "等到一次就停" : "一直盯着") + " → " + (b.stopAfterHit ? "等到一次就停" : "一直盯着"))
            }
            if !parts.isEmpty { when = parts.joined(separator: "；") }
        } else if old.trigger != new.trigger {
            when = (old.trigger.probe == nil ? old.trigger.summary(calendar: calendar) : whenRow(old, now: now, calendar: calendar)) + " → " + when
        }
        rows.append((key: "什么时候", value: when))
        if let r = row("先判断", old.trigger.probe?.filter, new.trigger.probe?.filter, none: "不筛", gone: "不再筛") { rows.append(r) }
        if let r = row("可以直接做", old.permission.grant, new.permission.grant, none: "只看不改", gone: "收回，只看不改") { rows.append(r) }
        if let r = row("结果放在", threadLabel(old, here: here), threadLabel(new, here: here),
                       none: TaskThread.standard.title, gone: TaskThread.standard.title) { rows.append(r) }
        if newScript { rows.append((key: "怎么查", value: "换一种查法")) }
        if old.context?.note != new.context?.note { rows.append((key: "说明", value: new.context?.note == nil ? "去掉了" : "改了给到时候那一轮看的说明")) }
        if !new.enabled { rows.append((key: "状态", value: "停用着，改完还是停用")) }
        else if !old.enabled { rows.append((key: "状态", value: "改完重新启用")) }
        return rows
    }

    /// 删除的确认卡
    static func deleteRows(_ d: TaskDefinition, now: Date, calendar: Calendar) -> [(key: String, value: String)] {
        [(key: "做什么", value: what(d)),
         (key: "什么时候", value: whenRow(d, now: now, calendar: calendar) + (d.enabled ? "" : "（停用着）")),
         (key: "删了以后", value: "不再运行；任务的文件和记录移到废纸篓，已有的结果对话留着")]
    }

    /// 「每天 09:00（下一次：明天 09:00）」「每 5 分钟在本机检查，命中后再处理」
    static func whenSentence(_ t: TaskTrigger, now: Date, calendar: Calendar) -> String {
        let line = whenLine(t, now: now, calendar: calendar)
        if t.isOnce { return line }
        guard let next = TaskSchedule.first(t, lastRun: nil, now: now, calendar: calendar) else { return line }
        // 「某点以后第一次空闲」今天那个钟点已经过了：今天还没跑过，等空闲就跑
        if next <= now { return line + "（下一次：从现在起第一次空闲时）" }
        return line + "（下一次：\(when(next, now: now, calendar: calendar))）"
    }

    /// 触发器一句话：一次性的写成「今天 21:00 跑一次」，别的照 TaskTrigger.summary
    static func whenLine(_ t: TaskTrigger, now: Date, calendar: Calendar) -> String {
        if case .once(let d) = t { return when(d, now: now, calendar: calendar) + " 跑一次" }
        if let p = t.probe {
            return "条件：每\(TaskTrigger.interval(p.interval))跑一次探针" + (p.filter.map { "，再筛一道：\($0)" } ?? "")
                + (p.stopAfterHit ? "，命中一次后停用" : "")
        }
        return t.summary(calendar: calendar)
    }

    static func dryLine(_ d: TaskDryRun) -> String {
        let secs = d.seconds < 10 ? String(format: "%.1f", d.seconds) : "\(Int(d.seconds))"
        switch d.outcome {
        case .miss:
            return "试跑通过，未发现新内容（\(secs) 秒）"
        case .hit(let items, _):
            return "试跑通过，命中 \(items.count) 项（\(secs) 秒）"
        case .failed:
            return "试跑没通过"
        }
    }

    static func when(_ d: Date, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        let hm = f.string(from: d)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 99
        switch days {
        case 0: return "今天 " + hm
        case 1: return "明天 " + hm
        case 2: return "后天 " + hm
        case -1: return "昨天 " + hm
        default: break
        }
        f.dateFormat = calendar.component(.year, from: d) == calendar.component(.year, from: now) ? "M月d日 EEE HH:mm" : "yyyy年M月d日 EEE HH:mm"
        return f.string(from: d)
    }

    // MARK: 试跑

    /// 试跑进行中的那张卡：只有一个取消
    static func runningTrialRequest(updating: Bool = false) -> AgentPermissionRequest {
        AgentPermissionRequest(title: "正在试跑", detail: "在这台 Mac 上试一次这条检查，最长 20 秒。取消的话任务不会\(updating ? "改" : "建")。", kind: .other,
                               options: [(Self.trialCancelOption, "取消", "reject_once")])
    }

    /// 带着新探针的建 / 改：先放确认卡（卡上没有脚本），用户点了才试跑，跑通了直接做（propose 里接着走 startTrial）。
    /// 这张卡用户刚同意过、上一次试跑没通过的：不再问，直接再试
    private func proposeTrial(_ definition: TaskDefinition, previous: TaskDefinition?, script: String, request: AgentPermissionRequest,
                              declined: String, key: String, signature: String, caller: TaskToolCaller, started: Date,
                              done: @escaping (TaskToolResult) -> Void) {
        guard caller.trialCard != nil,
              let plan = TaskTrialPlan(key: key, signature: signature, definition: definition, previous: previous, script: script,
                                       caller: caller, drafts: draftsRoot, tasks: taskRoot) else {
            done(.fail("无法核对本机检查内容或显示试跑进度。没有试跑，\(previous == nil ? "没有创建任务" : "任务没改")。请检查原任务后重新提出。"))
            return
        }
        let consent = Self.consentKey(key, request)
        if takeConsent(consent) {
            Log.info("任务工具：「\(request.title)」用户刚同意过这张卡 → 不再问，直接再试跑")
            let trial = Trial(plan: plan, caller: caller, started: started, consent: consent, title: request.title, replied: false, reply: done)
            trials[plan.id] = trial
            startTrial(trial)
            return
        }
        var p = Proposal(id: plan.id, key: key, signature: signature, request: request,
                         apply: { .fail("没有试跑") }, discard: {}, declined: declined)
        p.plan = plan
        propose(p, caller: caller, started: started, done: done)
    }

    private func current(_ plan: TaskTrialPlan) -> Bool {
        guard let active = caller(plan.key), active.trialCard != nil,
              plan.matches(active.context, current: store.task(plan.definition.id)?.def) else { return false }
        if plan.previous == nil {
            return !store.tasks.contains { $0.def.utterance == plan.definition.utterance && $0.def.trigger == plan.definition.trigger }
        }
        return true
    }

    /// 试跑没成：收卡、清草稿、把原因回给 Agent。card：卡上收尾的那一句（给用户看的；不给就用 reason）。
    /// retry：是脚本自己没跑通（不是用户取消、环境变了）——用户的同意留着，Agent 改好再提同一张卡不用再问
    private func stop(_ trial: Trial, _ reason: String, card: String? = nil, refused: Bool = false, retry: Bool = false) {
        guard trials.removeValue(forKey: trial.plan.id) != nil else { return }
        var message = reason + trial.plan.unsaved + "。"
        if retry, let left = consents[trial.consent]?.left, left > 0 {
            message += "用户已经在确认卡上同意了：改好脚本、其余参数原样再提一次，TapKite 直接再试，通过就\(trial.plan.previous == nil ? "建好" : "改好")，不会再问用户（还能这样再试 \(left) 次）。"
        } else {
            consents[trial.consent] = nil
        }
        trial.finishCard((card ?? reason) + trial.plan.unsaved)
        if trial.draftIdentity != nil { Self.removeDraft(trial.plan.directory) }
        deliver(trial, refused ? TaskToolResult.ok(message) : .fail(message))
    }

    /// 结果回给 Agent：工具还挂着就直接回；已经先回过「还在等」的捎在下一句前面
    private func deliver(_ trial: Trial, _ result: TaskToolResult) {
        if trial.replied {
            trial.caller.notify("【任务】刚才那张「\(trial.title)」的确认卡，用户后来点了：" + result.text.replacingOccurrences(of: "【任务】", with: ""))
        } else {
            trial.reply(result)
        }
    }

    private func startTrial(_ trial: Trial) {
        let plan = trial.plan
        guard current(plan), let present = trial.caller.trialCard else {
            stop(trial, "原任务或执行环境已改变，未运行脚本。请重新提出。", card: "情况变了，没有试跑，")
            return
        }
        trial.phase = .running
        if !trial.replied {
            // 试跑也占时间：后端等工具有上限，到点先回一句，结果随后捎过去
            DispatchQueue.main.asyncAfter(deadline: trial.deadline) { [weak trial] in
                guard let trial, trial.phase == .running, !trial.replied else { return }
                trial.replied = true
                trial.reply(.ok("用户在确认卡上同意了，TapKite 正在本机试跑这条检查，还没\(trial.plan.previous == nil ? "建好" : "改好")。不要重复提出，结果会随后通知。"))
            }
        }
        let req = Self.runningTrialRequest(updating: plan.previous != nil)
        let handle = present(req) { [weak trial] _ in
            let cancel = {
                guard let trial, trial.phase == .running else { return }
                trial.close = nil
                trial.process.cancel()
            }
            if Thread.isMainThread { cancel() } else { DispatchQueue.main.async(execute: cancel) }
        }
        guard !trial.process.cancelled else { stop(trial, "用户取消了试跑，未运行脚本。不要自己去运行它，也不要再提同一条。", card: "已取消，", refused: true); return }
        trial.close = handle
        guard trial.close != nil else { stop(trial, "无法显示取消按钮，未运行脚本。", card: "没能开始试跑，"); return }
        guard current(plan) else { stop(trial, "原任务或执行环境已改变，未运行脚本。请重新提出。", card: "情况变了，没有试跑，"); return }
        let process = trial.process, timeout = min(probeTimeout, 20), run = runProbe
        let start = DispatchTime.now()
        let deadline = start + timeout
        probeQueue.async { [weak self] in
            do {
                let mark = try plan.prepare {
                    if process.cancelled || DispatchTime.now() >= deadline { throw CocoaError(.userCancelled) }
                }
                let outcome: TaskProbeOutcome
                // 复制进度也可能需要时间。启动前重新确认卡片仍在、上下文和原任务均未变化。
                let current = DispatchQueue.main.sync { [weak self] in self?.current(plan) == true }
                if process.cancelled || !current || !plan.verifyDraft() || plan.draftIdentity != mark {
                    outcome = .failed("检查已取消或执行环境已变化")
                } else if DispatchTime.now() >= deadline {
                    outcome = .failed("试跑超时")
                } else if let run {
                    outcome = run(plan.scriptURL, plan.directory, plan.state, plan.definition.id, timeout)
                } else {
                    outcome = process.run(script: plan.scriptURL, executable: plan.executable, directory: plan.directory,
                                          environment: plan.environment, timeout: timeout, deadline: deadline)
                }
                let seconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
                DispatchQueue.main.async { [weak self] in
                    guard let self else { Self.removeDraft(plan.directory); return }
                    trial.draftIdentity = mark
                    self.finishTrial(trial, outcome: outcome, seconds: seconds)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    if process.cancelled { self?.stop(trial, "用户取消了试跑。不要自己去运行它，也不要再提同一条。", card: "已取消，", refused: true) }
                    else if DispatchTime.now() >= deadline { self?.stop(trial, "准备试跑超时，未运行脚本。", card: "没能开始试跑，") }
                    else { self?.stop(trial, "无法准备本机试跑目录，未运行脚本。请检查目录权限后重试。", card: "没能开始试跑，") }
                }
            }
        }
    }

    /// 试跑完了：没通过把原因回给 Agent（用户的同意留着，改好再提不用再问）；通过了直接建 / 改，不再放第二张卡
    private func finishTrial(_ trial: Trial, outcome: TaskProbeOutcome, seconds: Double) {
        guard trial.phase == .running else { return }
        let plan = trial.plan
        if trial.process.cancelled { stop(trial, "用户取消了试跑。不要自己去运行它，也不要再提同一条。", card: "已取消，", refused: true); return }
        let dry: TaskDryRun
        switch Self.judge(outcome, seconds: seconds) {
        case .failure(let error): stop(trial, error.message, card: "试了一次没通过，", retry: true); return
        case .success(let value): dry = value
        }
        guard let mark = trial.draftIdentity, current(plan), plan.verifyDraft(), plan.draftIdentity == mark else {
            stop(trial, "任务、脚本或执行环境已改变，请核对后重新提出。", card: "情况变了，")
            return
        }
        trials[plan.id] = nil
        consents[trial.consent] = nil
        let result: TaskToolResult
        if let old = plan.previous {
            result = applyUpdate(old, plan.definition, script: plan.script, draftDir: plan.directory)
        } else {
            result = applyCreate(plan.definition, draftDir: plan.directory, script: plan.script)
        }
        // 主动收卡也可能同步回调 nil：这时这次试跑已经不在 trials 里了，回调进不来
        trial.finishCard(result.isError ? "试跑通过，但没\(plan.previous == nil ? "建成" : "改成")" : "试跑通过，\(plan.previous == nil ? "任务建好了" : "改好了")")
        deliver(trial, result.isError ? result : .ok(Self.dryLine(dry) + "。" + result.text.replacingOccurrences(of: "【任务】", with: "")))
    }

    /// 试跑的结果过不过：出错不过；hit、items、note 都看不出读到了东西也不过（多半是脚本把错吞了）
    static func judge(_ o: TaskProbeOutcome, seconds: Double) -> Result<TaskDryRun, TaskToolError> {
        switch o {
        case .failed(let why):
            return .failure(TaskToolError("探针试跑没通过：\(why)。改不好就告诉用户卡在哪（比如命令行工具没登录、网址打不开），不要建一个永远不会命中的任务。"))
        case .miss(nil), .hit([], nil):
            return .failure(TaskToolError("探针试跑看不出读到了东西：输出了 hit，但 items、note 都是空的。note 里写一句这次看到了什么（「12 个 open issue，最新 #12」）；读不到就让脚本退出码非 0、原因写到 stderr。"))
        default:
            return .success(TaskDryRun(outcome: o, seconds: seconds))
        }
    }

    // MARK: 小工具

    /// 找任务：id 写全，或者写开头几位（至少 4 位、只对上一条）
    private func find(_ a: [String: Any]) -> Result<TapKiteTask, TaskToolError> {
        guard let raw = TaskToolArgs.string(TaskToolArgs.get(a, "id", "task_id")) else {
            return .failure(TaskToolError("缺 id：先用 \(Self.listName) 找到是哪一条"))
        }
        if let u = UUID(uuidString: raw), let t = store.task(u) { return .success(t) }
        let p = raw.uppercased()
        let hits = p.count >= 4 ? store.tasks.filter { $0.id.uuidString.hasPrefix(p) } : []
        if hits.count == 1 { return .success(hits[0]) }
        if hits.count > 1 { return .failure(TaskToolError("id「\(raw)」对上了 \(hits.count) 条，写全一点")) }
        return .failure(TaskToolError("没有 id 是「\(raw)」的任务。先用 \(Self.listName) 看看现有的"))
    }

    static func json(_ v: some Encodable) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(v)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// 只复制本地普通游标文件。运行历史单独归 TapKite 管理，试跑不可读取或覆盖。
    static func copyContents(of src: URL, to dst: URL, check: () throws -> Void = {}) throws {
        let fm = FileManager.default
        guard TaskTrialPlan.ordinaryDirectory(src), TaskTrialPlan.ordinaryDirectory(dst) else { throw CocoaError(.fileReadNoPermission) }
        for item in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) where item.lastPathComponent.lowercased() != ".tapkite" {
            try check()
            let to = dst.appendingPathComponent(item.lastPathComponent)
            if TaskTrialPlan.ordinaryDirectory(item) {
                if !fm.fileExists(atPath: to.path) { try fm.createDirectory(at: to, withIntermediateDirectories: false) }
                try copyContents(of: item, to: to, check: check)
            } else {
                let fd = open(item.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
                let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? source.close() }
                var st = stat()
                guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { throw CocoaError(.fileReadNoPermission) }
                let tmp = dst.appendingPathComponent(".copy-" + UUID().uuidString)
                let out = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard out >= 0 else { throw CocoaError(.fileWriteNoPermission) }
                let target = FileHandle(fileDescriptor: out, closeOnDealloc: true)
                defer { try? target.close(); unlink(tmp.path) }
                while let block = try source.read(upToCount: 256 * 1024), !block.isEmpty {
                    try check()
                    try target.write(contentsOf: block)
                }
                try target.close()
                guard rename(tmp.path, to.path) == 0 else { throw CocoaError(.fileWriteNoPermission) }
            }
        }
    }

    static func removeDraft(_ dir: URL) { try? FileManager.default.removeItem(at: dir) }

    // MARK: 过程里的标题

    /// 卡片过程里这几个工具怎么写（ACPToolText 拿去换掉 mcp__tapkite__… 这种名字）
    static func displayTitle(_ name: String, _ input: [String: Any]?) -> String? {
        switch name {
        case createName:
            let u = input.flatMap { TaskToolArgs.string(TaskToolArgs.get($0, "utterance")) }
            return "提出定时任务" + (u.map { "「\(TaskStore.clip($0, 24))」" } ?? "")
        case listName: return "查看定时任务"
        case updateName: return "修改定时任务"
        case disableName: return "停用定时任务"
        case enableName: return "启用定时任务"
        case deleteName: return "删除定时任务"
        default: return nil
        }
    }

    // MARK: 给 Agent 的说明

    /// 追加进 Agent 的系统提示（接上了 TapKite 本地工具的会话，跟在画布预检那段后面）。工具的细节（探针约定）写在工具说明里，
    /// 那是要用时才加载的；这里只讲什么样的话是在建任务、用哪几个工具
    static let agentGuide = """
    【定时 / 条件任务】用户要的是以后做、按时重复做、或者等某件事发生了再做（「每天早上九点看看…」「每周一…」「今晚 / 明早再…」「半小时后…」「等……的时候…」「……了就……」「有人……就……」），就交给 TapKite 建一条任务：用 \(createName) 提出，现在不去做那件事，也不要用 cron、launchd、sleep、提醒事项代替。
    - 不用等用户说出「定时」「每次」：这一轮结束后你不会自己醒来，口头答应「我会留意」等于没答应。下面两种情况第一次出现就提一条任务，不要等用户说第二遍——用户让你自己盯着、跟到底（「你自己关注一下」「有更新你就处理」「这件事你来负责」「跟一下」）；你自己要说「稍后我再看」「等他回复了我再继续」「跑完我再检查」。提出来只是放一张确认卡，建不建还是用户点。没有能查的地方、写不出探针，就直说你没法自己盯，请用户到时候叫你。
    - 提出以后 TapKite 在卡片栏放确认卡，用户点了才建；工具回你的就是结果，一句话说清楚就行。不要再写确认卡，也不要在文字里问「要不要建」。
    - 确认卡上只有两样：做什么、什么时候。用户看这两行决定建不建，所以 summary 要写好：一句话说到时候做什么，把原话里的「这个」「他」换成具体的东西，不带时间，不写路径、分支、脚本这些细节（「提醒你当面和小王说报价的事」）。
    - 到点跑的那一轮没人看着，也看不到现在的屏幕：utterance 写原话，原话里的「这个」「这里」在 note 里写清楚（完整路径、网址）；note 是给那一轮看的，不上确认卡。默认只读（只看，不发消息、不提交、不删），用户明确说了「可以直接……」才写 grant，用用户自己的话。
    - 「晚点」「过几天」这种没说清时间的，用文字问一句；没提时间也没提条件的（「看看有没有新 issue」）是现在就做的事，照常做。
    - 条件任务要写探针脚本：TapKite 按间隔在本机跑它，不花模型用量，写法见 \(createName) 的说明。用户不看脚本，只在确认卡上决定建不建；点了建，TapKite 才在本机试跑一次，跑通了直接建好。没通过会把原因回给你：改好脚本、其余参数原样再提一次，TapKite 直接再试，不再问用户；改不好就告诉用户卡在哪（比如 gh 还没登录），不要建一个永远不会命中的任务。用户点了不建、取消了试跑：不要自己去运行那段脚本，也不要再提。
    - 「……了告诉我」「等……的时候」是只等一次：写 stop_after_hit: true，等到了就停。「每次……」「只要……就」是一直盯着：不写。
    - 结果去哪（thread）先想清楚这条任务是替谁盯的。替这份对话盯的——等别人的回复、新的反馈、构建或发布的结果，来了要你接着改、接着回：写 thread: "origin"，到时候 TapKite 把查到的东西发回这份对话，你带着现在的上下文接着办（这份对话正在跑一轮时默认插话带进去；用户说了别打断、等做完再说，写 when_busy: "wait"）。和这份对话正在办的事无关的提醒、例行检查：不写，由一个新的后台会话去做，结果接在任务自己当天那份对话里——它看不到这份对话，note 要写全。用户说了「每次单独一份」「都放在一个对话里」「一周一份」才写 fresh / always / weekly。
    - 用户说「把每天九点那个停掉」「改成每小时查一次」「不用盯了」：先 \(listName) 对上是哪一条（对不上、有好几条像的就用文字问），再用 \(disableName) / \(enableName)（直接生效）或 \(updateName) / \(deleteName)（也要用户点）。
    """

    /// MCP initialize 的 instructions 里加的一句
    static let mcpInstructions = "定时 / 条件任务用 \(createName) 等几个 tapkite_task_ 工具建、改、停、删；建、改、删要用户在卡片上点了才算。"

    private static let triggerSchema: [String: Any] = [
        "type": "object",
        "description": "什么时候跑。kind 选一种，只写那一种用得到的字段",
        "properties": [
            "kind": ["type": "string", "enum": ["once", "daily", "weekly", "daily_idle", "condition"],
                     "description": "once 只跑一次 | daily 每天 | weekly 每周几 | daily_idle 每天某点以后第一次空闲 | condition 条件：探针查到新东西才跑"],
            "at": ["type": "string", "description": "once：本机时间，\"2026-12-03 21:00\"、\"今天 21:00\" 或 \"明天 09:00\""],
            "in_minutes": ["type": "number", "description": "once：多少分钟以后（代替 at；「半小时后」写 30）"],
            "time": ["type": "string", "description": "daily / weekly：几点，\"09:00\"（24 小时制）"],
            "weekdays": ["type": "array", "items": ["type": "integer", "minimum": 1, "maximum": 7],
                         "description": "weekly：1 = 周一 … 7 = 周日；工作日写 [1,2,3,4,5]"],
            "after_hour": ["type": "integer", "minimum": 0, "maximum": 23, "description": "daily_idle：每天几点以后"],
            "idle_minutes": ["type": "integer", "minimum": 1, "description": "daily_idle：多少分钟没碰电脑算空闲，默认 10"],
            "script": ["type": "string", "description": "condition：探针脚本全文（约定见工具说明）"],
            "every_minutes": ["type": "number", "minimum": 1, "maximum": 1440, "description": "condition：每几分钟跑一次探针"],
            "filter": ["type": "string", "description": "condition，可选：探针命中后先按这句判断值不值得处理（「是不是在问我」）"],
            "stop_after_hit": ["type": "boolean",
                               "description": "condition：只等一次写 true（「……了告诉我」「等……的时候」：等到了、那一轮处理出结果就停用）；一直盯着的不写（「每次……」「只要……就」）"],
        ] as [String: Any],
        "required": ["kind"],
    ]

    private static let threadSchema: [String: Any] = [
        "type": "string", "enum": ["origin", "fresh", "daily", "weekly", "always"],
        "description": "可选：有结果的一轮去哪。origin 发回这份对话，由你带着现在的上下文接着办（这条任务是替这份对话盯的：等回复、新反馈、构建结果）| 不写 = daily（一个新的后台会话去做，同一天的结果接在任务自己的一份对话里，右上角还是一个圆点）| fresh 每次新开一份 | weekly 同一周的接在一份里 | always 一直接在同一份里",
    ]

    private static let busySchema: [String: Any] = [
        "type": "string", "enum": ["interject", "wait"],
        "description": "可选，只在 thread 是 origin 时有用：发回来时这份对话正在跑一轮怎么办。不写 = interject（插话，随你的下一步带进去，手上的不中断）| wait 等这一轮做完再发",
    ]

    private static let idSchema: [String: Any] = ["type": "string", "description": "任务的 id（\(listName) 里的）"]

    private static func spec(_ name: String, _ title: String, _ description: String, _ properties: [String: Any], _ required: [String],
                             readOnly: Bool = false, destructive: Bool = false, idempotent: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required] as [String: Any],
            "annotations": ["title": title, "readOnlyHint": readOnly, "destructiveHint": destructive, "idempotentHint": idempotent, "openWorldHint": false],
        ]
    }

    static var toolSpecs: [[String: Any]] {
        [
            spec(createName, "提出定时任务", """
            提出一条定时任务或条件任务（用户要以后做、按时重复做、或者等某件事发生了再做的事）。TapKite 先校验参数，再在卡片栏放一张确认卡，卡上只有做什么（你写的 summary）和什么时候，用户点了才建。条件任务在用户点了之后才在本机试跑一次探针（用户不看脚本；没点、点了不建都不运行）：跑通了直接建好；跑不通、或者看不出读到了东西，就把原因回给你、不建——改好脚本后其余参数原样再提一次，TapKite 直接再试，不再问用户。工具最多等 45 秒：确认卡还没点、或者还在试跑，会先回「还在等」，之后的结果捎在用户下一句话前面。
            时间是用户本机时间；「今晚」没说几点按 21:00，「明早」按 09:00（确认卡上写着，不对用户会改）。
            条件任务（kind: condition）：TapKite 每 every_minutes 分钟在本机跑一次 script（工作目录是这条任务自己的文件夹，不花模型用量），探针说有新东西才开一轮 Agent 去处理。script 的约定：
            - 标准输出最后一行是一行 JSON：{"hit": true 或 false, "items": ["…"], "note": "…"}。items 是这次新出现的，每项一行字，带上能找到它的编号或链接；note 每次都写，一句话说这次看到了什么（「12 个 open issue，最新 #12」）。
            - 游标（上次看到哪了）自己记，存在环境变量 TAPKITE_TASK_STATE 指的目录里。第一次跑还没有游标：只记下现在的位置，输出 hit: false，免得旧的全被当成新的。
            只等一次还是一直盯着：「……了告诉我」「等……的时候」是只等一次，写 stop_after_hit: true，探针照实报（条件满足了就 hit: true），TapKite 在命中、那一轮处理出结果后停用这条任务；「每次……」「只要……就」是一直盯着，不写。
            - 只读、要快：只查不改，几秒内跑完（试跑超过 20 秒、平时超过 60 秒算出错）。用 curl、gh、jq、sqlite3 这类命令行；第一行没写 #! 的用 /bin/sh 跑。读不到（没登录、网络不通、页面改版）就退出码非 0、原因写到 stderr，不要输出 hit: false 装作没事。
            - 间隔按急迫程度定，一般 5–30 分钟；一天看一次就够的，用按时间的任务。
            """, [
                "utterance": ["type": "string", "description": "用户的原话（说的那句，不改写）"],
                "summary": ["type": "string", "description": "给用户在确认卡上看的一句话：到时候做什么。把「这个」「他」换成具体的东西，不带时间，不写路径、分支、脚本这些细节，最多 \(TaskToolArgs.maxSummary) 字（「提醒你当面和小王说报价的事」「讨论区有人提到你时先帮你看一遍」）"],
                "note": ["type": "string", "description": "原话里「这个」「这里」「他」指的是什么：完整路径、网址、仓库、人名。到点跑的那一轮看不到现在的屏幕；给那一轮看的，不上确认卡"],
                "trigger": triggerSchema,
                "grant": ["type": "string", "description": "只有用户明确放行了某个动作才写，用用户自己的话（「可以直接回复到讨论区」）；不写 = 只读"],
                "thread": threadSchema,
                "when_busy": busySchema,
            ], ["utterance", "summary", "trigger"]),
            spec(listName, "查看定时任务", "列出现有的定时任务和条件任务：id、用户的原话、什么时候跑、能做到哪一步、启用没有、下一次、上次的结果；条件任务还有探针脚本的位置和最近一次探针的情况。用户说要改、停、删某一条时，先用它对上是哪一条。只读。",
                 [:], [], readOnly: true, idempotent: true),
            spec(updateName, "修改定时任务", "改一条任务：id 从 \(listName) 拿，只写要改的字段（只改结果放进哪份对话就只写 thread）。trigger 写了就整个换成新的（条件任务没写 script、filter 的沿用原来的，filter 写空字符串 = 不再筛）；grant 写空字符串 = 收回放行、改回只读。和新建一样先给用户确认（卡上写哪一项从什么改成什么），点了才改；换了探针的，用户点了之后 TapKite 才在本机试跑一次，跑通了才改。", [
                "id": idSchema,
                "utterance": ["type": "string", "description": "改成用户新的说法（原话）"],
                "summary": ["type": "string", "description": "事情变了才写：确认卡上那一句「到时候做什么」改成什么"],
                "note": ["type": "string", "description": "原话里的指代是什么；写空字符串 = 去掉"],
                "trigger": triggerSchema,
                "grant": ["type": "string", "description": "用户明确放行了什么（用户自己的话）；写空字符串 = 收回放行、改回只读"],
                "thread": threadSchema,
                "when_busy": busySchema,
            ], ["id"]),
            spec(disableName, "停用定时任务", "停用一条任务（id 从 \(listName) 拿），直接生效：不再按时跑、不再跑探针，定义留着，\(enableName) 能恢复。",
                 ["id": idSchema], ["id"], idempotent: true),
            spec(enableName, "启用定时任务", "重新启用一条停用了的任务（id 从 \(listName) 拿），直接生效；时间、说法、权限都是用户当初确认过的。",
                 ["id": idSchema], ["id"], idempotent: true),
            spec(deleteName, "删除定时任务", "移除一条任务（id 从 \(listName) 拿）。用户确认后任务目录移至废纸篓，移动失败则保留任务和文件。只是暂时不想让它跑，用 \(disableName)。",
                 ["id": idSchema], ["id"], destructive: true),
        ]
    }
}
