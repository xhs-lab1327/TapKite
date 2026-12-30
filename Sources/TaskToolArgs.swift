// TaskToolArgs.swift — 建任务的工具收到的参数怎么变成任务定义：宽容地认键和值，不对的说清哪里不对。全是纯函数。
import Foundation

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

/// 一条要建、要改成的任务。script：条件任务新给的探针脚本
struct TaskDraft: Equatable {
    var def: TaskDefinition
    var script: String?
}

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

    // MARK: 整条任务

    /// 新建：参数 → 任务定义和探针脚本。context、here：发起时的场景、眼前那份对话（没留记录的为 nil）
    static func newTask(_ a: [String: Any], context: TaskContext?, here: UUID?, now: Date, calendar: Calendar) -> Result<TaskDraft, TaskToolError> {
        let utterance: String, note: String?, summary: String?, draft: TaskTriggerDraft
        switch Self.utterance(a) { case .failure(let e): return .failure(e); case .success(let u): utterance = u }
        switch Self.note(a) { case .failure(let e): return .failure(e); case .success(let n): note = n }
        switch Self.summary(a) { case .failure(let e): return .failure(e); case .success(let x): summary = x }
        switch Self.trigger(get(a, "trigger"), now: now, calendar: calendar) {
        case .failure(let e): return .failure(e)
        case .success(let d): draft = d
        }
        let permission: TaskPermission
        if case .granted(let g) = grant(a) { permission = .granted(g) } else { permission = .readOnly }
        let thread: TaskThread
        switch Self.thread(a) { case .failure(let e): return .failure(e); case .success(let t): thread = t ?? .standard }
        let busy: TaskBusy
        switch Self.busy(a) { case .failure(let e): return .failure(e); case .success(let b): busy = b ?? .standard }
        // 发回这份对话：记下是哪份对话（对话记录的 id）；没留记录的发不回来，现在就说，不要建一条到时候落空的
        if thread == .origin, here == nil { return .failure(TaskToolError(noOrigin)) }
        var context = context ?? TaskContext()
        context.note = note
        let def = TaskDefinition(utterance: utterance, context: context == TaskContext() ? nil : context, trigger: draft.trigger,
                                 permission: permission, created: now, thread: thread, summary: summary,
                                 origin: thread == .origin ? here : nil, busy: thread == .origin ? busy : .standard)
        return .success(TaskDraft(def: def, script: draft.script))
    }

    /// 修改：只动写了的那几项。script 为 nil = 没给新脚本
    static func edited(_ old: TaskDefinition, by a: [String: Any], here: UUID?, now: Date, calendar: Calendar) -> Result<TaskDraft, TaskToolError> {
        var def = old
        if has(a, "utterance") {
            switch utterance(a) { case .failure(let e): return .failure(e); case .success(let u): def.utterance = u }
        }
        if has(a, "note") {
            switch note(a) {
            case .failure(let e): return .failure(e)
            case .success(let n):
                var c = def.context ?? TaskContext()
                c.note = n
                def.context = c == TaskContext() ? nil : c
            }
        }
        if has(a, "summary") {
            switch summary(a) { case .failure(let e): return .failure(e); case .success(let x): def.summary = x }
        }
        var script: String?
        if has(a, "trigger") {
            switch trigger(get(a, "trigger"), now: now, calendar: calendar, current: old.trigger) {
            case .failure(let e): return .failure(e)
            case .success(let d):
                def.trigger = d.trigger
                script = d.script
            }
            // 一次性的改了时间：要的就是再跑一次（跑过的会被停用）
            if def.trigger.isOnce, def.trigger != old.trigger { def.enabled = true }
        }
        switch grant(a) {
        case .absent: break
        case .readOnly: def.permission = .readOnly
        case .granted(let g): def.permission = .granted(g)
        }
        switch thread(a) {
        case .failure(let e): return .failure(e)
        case .success(let t):
            if let t {
                def.thread = t
                // 改成发回这份对话：记的是现在提出修改的这一份（不一定是当初建它的那一份）；改成别的：不再记
                if t == .origin {
                    guard let here else { return .failure(TaskToolError(noOrigin)) }
                    def.origin = here
                } else {
                    def.origin = nil
                    def.busy = .standard
                }
            }
        }
        switch busy(a) {
        case .failure(let e): return .failure(e)
        case .success(let b): if let b, def.thread == .origin { def.busy = b }
        }
        return .success(TaskDraft(def: def, script: script))
    }

    enum Match: Equatable { case none, one(UUID), many(Int) }

    /// 找任务：id 写全，或者写开头几位（至少 4 位、只对上一条）
    static func match(_ raw: String, in ids: [UUID]) -> Match {
        if let u = UUID(uuidString: raw), ids.contains(u) { return .one(u) }
        let p = raw.uppercased()
        let hits = p.count >= 4 ? ids.filter { $0.uuidString.hasPrefix(p) } : []
        return hits.count == 1 ? .one(hits[0]) : hits.isEmpty ? .none : .many(hits.count)
    }
}
