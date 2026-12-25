// TaskStore.swift — 定时任务 / 条件任务的清单（存在 ~/tapkite/tasks，和 ~/tapkite/memory 并列）
//
// 一条任务分两半存：
// - 定义（TaskDefinition）：用户说的那句话、发起时的上下文、触发器、权限档、启用与否。很少变，变了就是一次有意义的改动，
//   所以 ~/tapkite/tasks 自己是一个 git 仓库，定义和各任务目录里的探针脚本进 git，每改一次提交一次，提交信息写明谁改的、改了什么。
//   不放进 ~/tapkite/memory 那个仓库：那边每一轮后台整理的提交差异要拿来汇报和撤销，混进任务的改动会搅乱。
// - 运行状态（TaskState）：上次 / 下次运行、结果摘要、探针连续出错次数、没跑成之后排着的重试和「需要处理」……每跑一次都变，进 git 全是噪音，写进 .gitignore。
// - 运行记录、探针检查记录：每条任务一份，放在它自己的 state/ 里（不进 git，删任务时跟着目录走），各有上限，超了截掉旧的。
//   不放一份全局的：条件任务几分钟就查一次，混在一起既难按任务取、删了任务也清不干净。
//
//   ~/tapkite/tasks/            独立 git 仓库
//     .gitignore            TapKite 生成：state.json、runs.jsonl（以前的全局运行记录，不再写）、*/state/、*/work/
//     tasks.json            定义（进 git）
//     state.json            运行状态（不进 git），按任务 id
//     <任务 id>/            一条任务的目录
//       probe.sh …          条件任务的探针脚本（进 git；创建任务时由 Agent 写好）
//       state/              探针自己记的游标等（不进 git；就是探针的 TAPKITE_TASK_STATE）
//         .tapkite/runs.jsonl   这条任务每次运行一行（最近 500 行）
//         .tapkite/checks.jsonl 条件任务每次探针检查一行（最近 200 行）。放在隐藏的 .tapkite/ 里：探针清自己的游标（rm "$TAPKITE_TASK_STATE"/*）不会带走它们
//       work/               无人值守运行时只读档唯一能写的地方（不进 git）
//
// git 只是留个版本：没装 git、仓库坏了都不影响任务本身的读写和运行（记一条日志继续）。
// 读写失败也不崩：读不懂的文件先备份再从空清单开始，读不懂的单条任务原样留着、写回时照抄；记录里写坏的一行跳过。
import Foundation
import Combine
import Darwin

// MARK: - 时钟

/// 调度用的「现在」和日历：测试里换成能拨快的时钟和固定时区。任务相关的代码一律从这里取时间，不直接用 Date()
struct TaskClock {
    var now: () -> Date
    var calendar: Calendar
    /// autoupdatingCurrent：用户改了时区，下一次算时间就跟着变
    static let system = TaskClock(now: { Date() }, calendar: .autoupdatingCurrent)
}

// MARK: - 定义

/// 发起任务时的上下文（长按时手指下的应用、按住处的文字摘录），都可以没有
struct TaskContext: Codable, Equatable {
    var app: String?
    var bundleID: String?
    /// 按住处的文字摘录
    var excerpt: String?
    /// 建任务时 Agent 补的说明：原话里「这个」「这里」指的是什么（文件夹的完整路径、网址）。
    /// 到点跑的那一轮看不到当时的屏幕，只看得到原话、这一句和上面的摘录
    var note: String?

    init(app: String? = nil, bundleID: String? = nil, excerpt: String? = nil, note: String? = nil) {
        self.app = app
        self.bundleID = bundleID
        self.excerpt = excerpt
        self.note = note
    }
}

/// 权限档：默认只读；另一档是用户创建时明确放行了什么
struct TaskPermission: Codable, Equatable {
    enum Level: String, Codable {
        /// 只能读、只能写这条任务自己的 work 目录、不能对外做动作（发消息、提交、删除、改设置……）
        case readOnly
        /// 用户创建时明确放行（grant 里写放行了什么）
        case granted
    }
    var level: Level
    /// 放行了什么，用用户自己的话（「可以直接回复到群里」）；只读档为 nil
    var grant: String?

    static let readOnly = TaskPermission(level: .readOnly, grant: nil)
    static func granted(_ what: String) -> TaskPermission { TaskPermission(level: .granted, grant: what) }

    var summary: String {
        switch level {
        case .readOnly: return "只读"
        case .granted: return "已放行：" + (grant ?? "（没写放行什么）")
        }
    }
}

/// 条件触发：探针 → 筛一道（可选）→ 处理。
/// 探针是创建任务时由 Agent 写好、放在任务目录里的脚本，TapKite 按间隔在本机跑，不花模型用量；
/// 它往标准输出写一行 JSON {"hit": true/false, "items": [...], "note": "..."}，退出码非 0 算出错（解析见 TaskProbe.swift）。
/// 游标（上次看到哪条）脚本自己记，放在任务目录的 state/ 下面。
struct TaskProbe: Codable, Equatable {
    /// 探针脚本，相对这条任务的目录（如 "probe.sh"）
    var script: String
    /// 多久跑一次（秒）
    var interval: Int
    /// 筛一道：探针命中后先交给快速判断模型的标准（「这条消息是不是在给我派活」）；nil = 命中就处理
    var filter: String?
    /// 只等一次（「等 #12 合并了告诉我」）：条件命中、而且那一轮确实有结果（有东西给用户看）后自动停用这条任务。
    /// 那一轮没有新情况、没跑成不算，接着盯。默认关 = 一直盯着（「每次有人提到我就……」）
    var stopAfterHit: Bool

    init(script: String, interval: Int, filter: String? = nil, stopAfterHit: Bool = false) {
        self.script = script
        self.interval = interval
        self.filter = filter
        self.stopAfterHit = stopAfterHit
    }

    private enum K: String, CodingKey { case script, interval, filter, stopAfterHit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        script = try c.decode(String.self, forKey: .script)
        interval = try c.decode(Int.self, forKey: .interval)
        filter = try c.decodeIfPresent(String.self, forKey: .filter)
        stopAfterHit = try c.decodeIfPresent(Bool.self, forKey: .stopAfterHit) ?? false
    }

    /// 关着的不写：原有的条件任务不会因为多了这一项，下次保存时整份 tasks.json 都变样
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(script, forKey: .script)
        try c.encode(interval, forKey: .interval)
        try c.encodeIfPresent(filter, forKey: .filter)
        if stopAfterHit { try c.encode(true, forKey: .stopAfterHit) }
    }
}

/// 触发器。枚举一次定全，后面的人只填实现。
/// 星期一律按中文说法：1 = 周一 … 7 = 周日（和 Calendar 的 1 = 周日不一样，换算只在 TaskSchedule 里做一次）
enum TaskTrigger: Equatable {
    /// 一次性：某个时刻（没跑过就是那个时刻，已经过了 = 马上补跑一次）；跑完自动停用
    case once(Date)
    /// 每天某时某分
    case daily(hour: Int, minute: Int)
    /// 每周某几天某时某分（weekdays：1 = 周一 … 7 = 周日）
    case weekly(weekdays: [Int], hour: Int, minute: Int)
    /// 每天 afterHour 点以后、第一次空闲 idleMinutes 分钟（和后台整理 MemoryDream 的规则一样）
    case dailyIdle(afterHour: Int, idleMinutes: Int)
    /// 条件：探针命中（且过了筛选）才跑
    case condition(TaskProbe)

    /// 按时间触发的（交给调度器算下一次）；条件任务由监视器触发
    var isTimed: Bool { if case .condition = self { return false } else { return true } }
    var isOnce: Bool { if case .once = self { return true } else { return false } }
    var probe: TaskProbe? { if case .condition(let p) = self { return p } else { return nil } }

    /// 哪里不对（nil = 没问题）：创建前先查一下，store 也会拒绝不对的
    var problem: String? {
        func hm(_ h: Int, _ m: Int) -> String? {
            if !(0...23).contains(h) { return "小时要在 0–23" }
            if !(0...59).contains(m) { return "分钟要在 0–59" }
            return nil
        }
        switch self {
        case .once:
            return nil
        case .daily(let h, let m):
            return hm(h, m)
        case .weekly(let days, let h, let m):
            if days.isEmpty { return "每周至少选一天" }
            if days.contains(where: { !(1...7).contains($0) }) { return "星期要在 1（周一）–7（周日）" }
            return hm(h, m)
        case .dailyIdle(let h, let idle):
            if !(0...23).contains(h) { return "小时要在 0–23" }
            return idle >= 1 ? nil : "空闲至少 1 分钟"
        case .condition(let p):
            if p.interval < 10 { return "探针至少隔 10 秒跑一次" }
            return TaskStore.relativeScriptProblem(p.script)
        }
    }

    /// 给人看的一句（设置页、提交信息、提示词里用）
    func summary(calendar: Calendar) -> String {
        func t(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
        switch self {
        case .once(let d):
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.string(from: d) + "（一次）"
        case .daily(let h, let m):
            return "每天 " + t(h, m)
        case .weekly(let days, let h, let m):
            let set = Array(Set(days)).sorted()
            let names = ["一", "二", "三", "四", "五", "六", "日"]
            let which: String
            switch set {
            case [1, 2, 3, 4, 5, 6, 7]: which = "每天"
            case [1, 2, 3, 4, 5]: which = "工作日"
            case [6, 7]: which = "周末"
            default: which = "每周" + set.filter { (1...7).contains($0) }.map { names[$0 - 1] }.joined(separator: "、")
            }
            return which + " " + t(h, m)
        case .dailyIdle(let h, let idle):
            return "每天 \(h):00 以后第一次空闲（\(idle) 分钟没动）"
        case .condition(let p):
            return "探针 \(p.script) 每\(Self.interval(p.interval))查一次" + (p.filter.map { "，再筛一道：\($0)" } ?? "")
                + (p.stopAfterHit ? "，命中一次后停用" : "")
        }
    }

    static func interval(_ s: Int) -> String {
        if s % 3600 == 0 { return " \(s / 3600) 小时" }
        if s % 60 == 0 { return " \(s / 60) 分钟" }
        return " \(s) 秒"
    }
}

/// tasks.json 里的样子：{"kind": "daily", "hour": 9, "minute": 0}——人也能看懂、手改
extension TaskTrigger: Codable {
    private enum K: String, CodingKey { case kind, at, hour, minute, weekdays, afterHour, idleMinutes, probe }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "once": self = .once(try c.decode(Date.self, forKey: .at))
        case "daily": self = .daily(hour: try c.decode(Int.self, forKey: .hour), minute: try c.decode(Int.self, forKey: .minute))
        case "weekly": self = .weekly(weekdays: try c.decode([Int].self, forKey: .weekdays),
                                      hour: try c.decode(Int.self, forKey: .hour), minute: try c.decode(Int.self, forKey: .minute))
        case "dailyIdle": self = .dailyIdle(afterHour: try c.decode(Int.self, forKey: .afterHour),
                                            idleMinutes: try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? 10)
        case "condition": self = .condition(try c.decode(TaskProbe.self, forKey: .probe))
        case let k: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "不认识的触发器：\(k)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        switch self {
        case .once(let d):
            try c.encode("once", forKey: .kind); try c.encode(d, forKey: .at)
        case .daily(let h, let m):
            try c.encode("daily", forKey: .kind); try c.encode(h, forKey: .hour); try c.encode(m, forKey: .minute)
        case .weekly(let days, let h, let m):
            try c.encode("weekly", forKey: .kind); try c.encode(days, forKey: .weekdays)
            try c.encode(h, forKey: .hour); try c.encode(m, forKey: .minute)
        case .dailyIdle(let h, let idle):
            try c.encode("dailyIdle", forKey: .kind); try c.encode(h, forKey: .afterHour); try c.encode(idle, forKey: .idleMinutes)
        case .condition(let p):
            try c.encode("condition", forKey: .kind); try c.encode(p, forKey: .probe)
        }
    }
}

/// 有结果的一轮放进哪份对话。条件任务一天能命中很多次，每次都新开一份，右上角就是一排圆点、记录里一排同名的对话；
/// 接在一份里的：结果追加到同一份对话记录（右上角还是那一个圆点），跑之前把这份对话里之前几轮带给 Agent（见 UnattendedRun.earlier）。
/// 底下每一轮照旧是一个干净的后台会话：不去接前台正开着的会话，对话也不会越接越重。
/// 什么时候换一份新的由 TaskThreadRule.target 定。
///
/// 另有一种去向不是任务自己的对话：发回建它的那份对话（origin）。那条任务是那份对话为了接着办手上的事订的（盯着别人的回复、新的反馈），
/// 查到的东西作为新的一轮（那份对话正在跑时可以插话）交回它，由它带着前面的上下文接着办，不另开后台会话
/// （UnattendedRun.run → deliver；那份对话在哪、接不接得上由 RecordDriver 管）。那份对话记录不在了，照 standard 接在任务自己当天那份里
enum TaskThread: String, Codable, CaseIterable {
    /// 发回建这条任务的那份对话（TaskDefinition.origin）
    case origin
    /// 每次有结果都新开一份
    case fresh
    /// 同一天的接在一份里（过了一天换新的）
    case daily
    /// 同一周的（周一到周日）接在一份里
    case weekly
    /// 一直接在同一份里（接得太多了才换，见 TaskThreadRule.maxRounds）
    case always

    /// 没写的（加这一项之前建的任务、Agent 建任务时没提）
    static let standard: TaskThread = .daily

    /// 设置页的菜单、确认卡、提交信息里的说法
    var title: String {
        switch self {
        case .origin: return "发回建它的那份对话"
        case .fresh: return "每次新开一份对话"
        case .daily: return "同一天的接在一份对话里"
        case .weekly: return "同一周的接在一份对话里"
        case .always: return "一直接在同一份对话里"
        }
    }

    /// 菜单下面那一句：什么时候会换一份新的
    var detail: String {
        switch self {
        case .origin: return "查到的东西发回建这条任务的那份对话，由它带着前面的上下文接着办；那份对话的记录不在了，就接在任务自己当天那份对话里。"
        case .fresh: return "每次有结果，右上角多一个圆点，对话记录里多一份。"
        case .daily: return "当天再有结果，追加到同一份对话、还是那一个圆点；第二天换一份新的。"
        case .weekly: return "这一周（周一到周日）再有结果，追加到同一份对话；下一周换一份新的。"
        case .always: return "每次有结果都追加到同一份对话；接满 \(TaskThreadRule.maxRounds) 轮换一份新的。"
        }
    }

    /// Agent 的工具里写的词 → 哪一种（认不出为 nil）
    static func parse(_ raw: String) -> TaskThread? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "-", with: "_") {
        case "origin", "here", "this", "back", "this_conversation", "原对话", "这份对话", "发回这份对话": return .origin
        case "fresh", "new", "each", "every_time", "每次新开", "每次": return .fresh
        case "daily", "day", "per_day", "每天", "同一天": return .daily
        case "weekly", "week", "per_week", "每周", "同一周": return .weekly
        case "always", "same", "one", "keep", "一直", "同一份": return .always
        default: return nil
        }
    }
}

/// 发回建它的那份对话（TaskThread.origin）时，那份对话正在跑一轮怎么办
enum TaskBusy: String, Codable, CaseIterable {
    /// 插话：随它的下一步带进去，手上这一步不中断（后端不支持插话的，等这一轮做完再发，不为这个停掉它）
    case interject
    /// 等它这一轮做完，再作为新的一轮发
    case wait

    static let standard: TaskBusy = .interject

    var title: String {
        switch self {
        case .interject: return "插话，随它的下一步带进去"
        case .wait: return "等它这一轮做完再发"
        }
    }

    /// Agent 的工具里写的词 → 哪一种（认不出为 nil）
    static func parse(_ raw: String) -> TaskBusy? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "-", with: "_") {
        case "interject", "steer", "now", "interrupt", "插话", "马上": return .interject
        case "wait", "queue", "later", "after", "等", "等这一轮做完": return .wait
        default: return nil
        }
    }
}

/// 一条任务眼下接着的那份对话（运行状态里记着）
struct TaskThreadState: Codable, Equatable {
    var conversation: UUID
    /// 这份对话的第一轮是什么时候开始跑的（按它算「同一天」「同一周」）
    var started: Date
    /// 已经接了几轮（第一轮也算）
    var rounds: Int
}

/// 这一轮有了结果，接进原来那份对话还是新开一份（纯函数，测试直接调）
enum TaskThreadRule {
    /// 一份对话最多接多少轮：再多，重新打开时整段回放要很久，带给 Agent 的前情也只能是最后几轮
    static let maxRounds = 40

    enum Target: Equatable {
        /// 新开一份。why：本来接着一份、这次为什么换（nil = 本来就没有可接的）
        case fresh(why: String?)
        case join(UUID)

        var conversation: UUID? { if case .join(let id) = self { return id } else { return nil } }
    }

    /// exists：那份对话记录还在不在（用户删了、被挤出记录上限了就不在）。
    /// 修探针、修任务的那一轮各自单独一份：那是另一件事（汇报哪里坏了、改了什么），不混进平时的结果里
    static func target(mode: TaskThread, state: TaskThreadState?, reason: TaskFiring.Reason, exists: (UUID) -> Bool,
                       now: Date, calendar: Calendar) -> Target {
        switch reason {
        case .repairProbe, .repairTask: return .fresh(why: nil)
        default: break
        }
        guard mode != .fresh, let state else { return .fresh(why: nil) }
        guard exists(state.conversation) else { return .fresh(why: "原来那份对话记录不在了") }
        switch mode {
        case .fresh:
            return .fresh(why: nil)
        case .origin, .daily:
            // origin 走到这里 = 建它的那份对话发不回去了（记录不在了）：照同一天的接在任务自己的一份里
            if !calendar.isDate(state.started, inSameDayAs: now) { return .fresh(why: "过了一天") }
        case .weekly:
            // 一周从周一算起（和任务里星期的说法一致），不跟着系统的地区设置变
            var cal = calendar
            cal.firstWeekday = 2
            cal.minimumDaysInFirstWeek = 4
            if !cal.isDate(state.started, equalTo: now, toGranularity: .weekOfYear) { return .fresh(why: "过了一周") }
        case .always:
            break
        }
        if state.rounds >= maxRounds { return .fresh(why: "那份对话已经接了 \(state.rounds) 轮") }
        return .join(state.conversation)
    }
}

/// 一条任务的定义（进 git）
struct TaskDefinition: Codable, Equatable, Identifiable {
    var id: UUID
    /// 用户说的那句话（原话）
    var utterance: String
    var context: TaskContext?
    var trigger: TaskTrigger
    var permission: TaskPermission
    var enabled: Bool
    var created: Date
    /// 有结果的一轮放进哪份对话（见 TaskThread）
    var thread: TaskThread
    /// 哪份对话建的（对话记录的 id）：thread 是 origin 时查到的东西发回它。手建的、对话没留记录时建的没有
    var origin: UUID?
    /// thread 是 origin 时，那份对话正在跑一轮怎么办
    var busy: TaskBusy
    /// 一句话说这条任务到时候做什么：建的时候 Agent 写的，给用户在确认卡上看（原话里常有「这个」「到时候」，单看认不出是哪件事）。
    /// 没写的（手建的、以前建的）用原话
    var summary: String?

    init(id: UUID = UUID(), utterance: String, context: TaskContext? = nil, trigger: TaskTrigger,
         permission: TaskPermission = .readOnly, enabled: Bool = true, created: Date, thread: TaskThread = .standard,
         summary: String? = nil, origin: UUID? = nil, busy: TaskBusy = .standard) {
        self.summary = summary
        self.origin = origin
        self.busy = busy
        self.id = id
        self.utterance = utterance
        self.context = context
        self.trigger = trigger
        self.permission = permission
        self.enabled = enabled
        self.created = created
        self.thread = thread
    }

    private enum K: String, CodingKey { case id, utterance, context, trigger, permission, enabled, created, thread, summary, origin, busy }

    /// 手改过的文件少了几项也认：权限缺了按只读、启用缺了按启用
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        id = try c.decode(UUID.self, forKey: .id)
        utterance = try c.decode(String.self, forKey: .utterance)
        context = try c.decodeIfPresent(TaskContext.self, forKey: .context)
        trigger = try c.decode(TaskTrigger.self, forKey: .trigger)
        permission = try c.decodeIfPresent(TaskPermission.self, forKey: .permission) ?? .readOnly
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date(timeIntervalSince1970: 0)
        // 没写、写了不认识的词：按默认的来，不让整条任务读不出来
        thread = (try? c.decodeIfPresent(String.self, forKey: .thread)).flatMap { $0 }.flatMap(TaskThread.init(rawValue:)) ?? .standard
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)).flatMap { $0 }
        origin = (try? c.decodeIfPresent(String.self, forKey: .origin)).flatMap { $0 }.flatMap(UUID.init(uuidString:))
        busy = (try? c.decodeIfPresent(String.self, forKey: .busy)).flatMap { $0 }.flatMap(TaskBusy.init(rawValue:)) ?? .standard
    }

    /// 默认的那一种不写：原有的任务不会因为多了这一项，下次保存时整份 tasks.json 都变样
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(id, forKey: .id)
        try c.encode(utterance, forKey: .utterance)
        try c.encodeIfPresent(context, forKey: .context)
        try c.encode(trigger, forKey: .trigger)
        try c.encode(permission, forKey: .permission)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(created, forKey: .created)
        if thread != .standard { try c.encode(thread.rawValue, forKey: .thread) }
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(origin?.uuidString, forKey: .origin)
        if busy != .standard { try c.encode(busy.rawValue, forKey: .busy) }
    }
}

// MARK: - 运行状态

/// 一条任务的运行状态（不进 git）
struct TaskState: Codable, Equatable {
    /// 下一次该跑的时刻（按时间触发、启用着的才有；已经过了 = 到点了还没跑）
    var nextRun: Date?
    /// 上次开始跑的时刻（手动、条件命中的也算）
    var lastRun: Date?
    var lastOK: Bool?
    /// 上次的结果摘要（一句话）
    var lastSummary: String?
    /// 上次那一轮存成的对话记录
    var lastConversation: UUID?
    /// 正在跑（开始时记、结束时清）：TapKite 中途退出的话下次启动看得出来
    var runningSince: Date?
    /// 探针连续出错几次（成功一次清零；以后到了一定次数叫 Agent 来修探针）
    var probeErrors: Int = 0
    var lastProbe: Date?
    /// 最近一次探针的 note 或出错原因
    var lastProbeNote: String?
    /// 自动触发的那一次没跑成之后走到哪了：等重试、等 Agent 修（见 TaskRecovery.swift）。nil = 没在这条链上。
    /// 存在这里而不是调度器的内存里：TapKite 重启了，排着的重试照样到点跑
    var recovery: TaskRecovery?
    /// 需要用户处理：两次没跑成、Agent 也没修好，汇报过了。之后没跑成只记不打扰，直到跑成一次或用户改了这条任务
    var attention: TaskAttention?
    /// 眼下接着的那份对话（TaskThread 不是每次新开时才用）：下一轮有结果，按 TaskThreadRule.target 看还接不接它
    var thread: TaskThreadState?

    init() {}

    // 以前的 runFailures（连着第 3 次才放回）不再读：旧文件里有这一项也不碍事
    private enum K: String, CodingKey { case nextRun, lastRun, lastOK, lastSummary, lastConversation, runningSince, probeErrors, lastProbe, lastProbeNote, recovery, attention, thread }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        nextRun = try c.decodeIfPresent(Date.self, forKey: .nextRun)
        lastRun = try c.decodeIfPresent(Date.self, forKey: .lastRun)
        lastOK = try c.decodeIfPresent(Bool.self, forKey: .lastOK)
        lastSummary = try c.decodeIfPresent(String.self, forKey: .lastSummary)
        lastConversation = try c.decodeIfPresent(UUID.self, forKey: .lastConversation)
        runningSince = try c.decodeIfPresent(Date.self, forKey: .runningSince)
        probeErrors = try c.decodeIfPresent(Int.self, forKey: .probeErrors) ?? 0
        lastProbe = try c.decodeIfPresent(Date.self, forKey: .lastProbe)
        lastProbeNote = try c.decodeIfPresent(String.self, forKey: .lastProbeNote)
        // 读不懂（以后改了样子）就当没在链上：丢一次重试，不至于整份状态读不出来
        recovery = try? c.decodeIfPresent(TaskRecovery.self, forKey: .recovery)
        attention = try? c.decodeIfPresent(TaskAttention.self, forKey: .attention)
        thread = try? c.decodeIfPresent(TaskThreadState.self, forKey: .thread)
    }
}

/// 一条任务：定义 + 运行状态（读的时候合在一起，存的时候分开）
struct TapKiteTask: Identifiable, Equatable {
    var def: TaskDefinition
    var state: TaskState
    var id: UUID { def.id }
}

/// 这一次跑出了什么（设置页按它分三种行）
enum TaskRunOutcome: String, Codable {
    /// 有东西要给用户看：存成了对话记录、放回过右上角（没开对话记录存不下的，照样算有）
    case result
    /// 查了，没有新情况：不打扰用户，只记这一行
    case nothing
    /// 没跑成：出错、超时、被停掉、跑到一半 TapKite 退出了、探针坏了
    case failed
}

/// 一次运行（这条任务 state/.tapkite/runs.jsonl 里的一行）
struct TaskRunRecord: Codable, Equatable {
    var taskID: UUID
    var started: Date
    /// 花了多久（秒）
    var duration: TimeInterval
    /// 跑成了没有（= outcome 不是 failed；顶部的做成率按它算，「没有新情况」也算做成）
    var ok: Bool
    /// 结果摘要（一句话）
    var summary: String
    /// 为什么跑的：定时 / 补跑 / 手动 / 条件命中 / 重试 / 修任务 / 修探针 / 中断 / 探针出错
    var reason: String
    /// 会话怎么结束的（end_turn / cancelled / timeout / error：…）
    var stopReason: String?
    /// 这一轮存成的对话记录：只有放回过右上角的才有
    var conversation: UUID?
    var outcome: TaskRunOutcome
    /// 没跑成时最后的报错（一句话）；跑成了的为 nil
    var error: String?
    /// 没跑成时停下前写到的（截短）：修任务那一轮看得出上次卡在哪一步
    var partial: String?

    /// outcome 不写就按 ok 和有没有对话记录推（见 derive）
    init(taskID: UUID, started: Date, duration: TimeInterval, ok: Bool, summary: String, reason: String,
         stopReason: String? = nil, conversation: UUID? = nil, outcome: TaskRunOutcome? = nil, error: String? = nil, partial: String? = nil) {
        self.taskID = taskID
        self.started = started
        self.duration = duration
        self.ok = ok
        self.summary = summary
        self.reason = reason
        self.stopReason = stopReason
        self.conversation = conversation
        self.outcome = outcome ?? Self.derive(ok: ok, conversation: conversation)
        self.error = error
        self.partial = partial
    }

    /// 没写 outcome 的（调用方没给、加这一项之前写下的）：没成算失败；成了、存了对话记录算有结果；否则算没有新情况
    static func derive(ok: Bool, conversation: UUID?) -> TaskRunOutcome {
        ok ? (conversation != nil ? .result : .nothing) : .failed
    }

    private enum K: String, CodingKey { case taskID, started, duration, ok, summary, reason, stopReason, conversation, outcome, error, partial }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        taskID = try c.decode(UUID.self, forKey: .taskID)
        started = try c.decode(Date.self, forKey: .started)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        ok = try c.decode(Bool.self, forKey: .ok)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        stopReason = try c.decodeIfPresent(String.self, forKey: .stopReason)
        conversation = try c.decodeIfPresent(UUID.self, forKey: .conversation)
        // 以后多了别的取值、读不懂的：按 ok 推，不丢这一行
        outcome = (try? c.decodeIfPresent(TaskRunOutcome.self, forKey: .outcome)) ?? Self.derive(ok: ok, conversation: conversation)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        partial = try c.decodeIfPresent(String.self, forKey: .partial)
    }
}

/// 条件任务的一次探针检查（这条任务 state/.tapkite/checks.jsonl 里的一行；TaskWatcher 每一轮结束时写）
struct TaskProbeCheck: Codable, Equatable {
    enum Result: String, Codable { case hit, miss, error }
    /// 筛一道的结果。nil = 没筛：没带标准、没命中、出错了、命中了但探针什么都没写
    enum Filter: String, Codable {
        /// 筛过了，留下 kept 条交下去
        case passed
        /// 都不值得处理，到此为止
        case rejected
        /// 没筛成（模型出错、没回来）：当作通过全交下去了，原因在 filterError
        case failed
    }
    var taskID: UUID
    var at: Date
    var result: Result
    /// 探针说的那句话；出错时是出错原因
    var note: String?
    /// 命中了几条
    var items: Int
    var filter: Filter?
    /// 筛完留下几条（passed 时）
    var kept: Int?
    var filterError: String?

    init(taskID: UUID, at: Date, result: Result, note: String? = nil, items: Int = 0, filter: Filter? = nil, kept: Int? = nil, filterError: String? = nil) {
        self.taskID = taskID
        self.at = at
        self.result = result
        self.note = note
        self.items = items
        self.filter = filter
        self.kept = kept
        self.filterError = filterError
    }
}

/// 跨任务的运行汇总（设置页顶部：近 7 天每天跑了几次、做成率）。TaskStore.runStats 给
struct TaskRunStats: Equatable {
    /// 每天几次（最后一个是今天；按开始跑的那天算）
    var daily: [Int] = []
    /// 其中没跑成的
    var failed = 0
    /// 有结果的、没有新情况的
    var results = 0
    var nothing = 0
    var total: Int { daily.reduce(0, +) }
    /// 做成的百分比（往下取整：只有全成了才是 100）；没跑过为 nil。「没有新情况」也算做成
    var okRate: Int? { total == 0 ? nil : (total - failed) * 100 / total }

    /// 只数近 days 天里的（7 天前的、时钟拨回去过留下的「将来」的都不算）
    static func make(_ runs: [TaskRunRecord], now: Date, calendar: Calendar, days: Int = 7) -> TaskRunStats {
        var s = TaskRunStats(daily: Array(repeating: 0, count: max(0, days)))
        for r in runs {
            guard let i = dayIndex(r.started, now: now, calendar: calendar, days: days) else { continue }
            s.daily[i] += 1
            switch r.outcome {
            case .failed: s.failed += 1
            case .result: s.results += 1
            case .nothing: s.nothing += 1
            }
        }
        return s
    }

    /// 第几根柱子（0 = days - 1 天前，最后一根是今天）；不在这几天里为 nil
    static func dayIndex(_ d: Date, now: Date, calendar: Calendar, days: Int) -> Int? {
        guard let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day,
              ago >= 0, ago < days else { return nil }
        return days - 1 - ago
    }
}

/// 谁改的（写进提交信息）
enum TaskEditor: String {
    case user = "用户"
    case agent = "Agent"
    case tapkite = "TapKite"
}

enum TaskRemovalFailure: LocalizedError, Equatable {
    case missing, changed, running, inaccessible, trash, recovery
    var errorDescription: String? {
        switch self {
        case .missing: return "这条任务已不在清单中。"
        case .changed: return "任务或清单已变化，请核对最新内容后重试。"
        case .running: return "这条任务正在运行，请先点「停下」或等它完成后再试。"
        case .inaccessible: return "无法核实任务目录或写入清单，请检查文件位置和权限。"
        case .trash: return "没能移到废纸篓，任务和文件已保留。请检查权限后重试。"
        case .recovery: return "恢复时遇到冲突，已保留暂存资料。请在访达中核对任务目录。"
        }
    }
}

/// 同一时刻只从主线程移除一条。目录用原 UUID 在同卷暂存；启动时根据它还在不在判断废纸篓操作是否完成。
/// 恢复文件只记这次操作前后的清单、状态，不包含用户指定的路径。它和暂存目录都不进 git。
private struct TaskTrash {
    typealias Failure = TaskRemovalFailure
    let root: URL
    private var staging: URL { AgentMemory.metadata(in: root, suffix: "-removing") }
    private var journal: URL { staging.appendingPathComponent("pending.json") }
    private var tasks: URL { root.appendingPathComponent("tasks.json") }
    private var states: URL { root.appendingPathComponent("state.json") }
    private func path(_ id: UUID, staged: Bool = false) -> URL {
        (staged ? staging : root).appendingPathComponent(id.uuidString, isDirectory: true)
    }
    struct Files: Codable, Equatable {
        var definitions: Data
        var state: Data?

        /// 除已核实的 UUID 外，保留旧格式、额外字段和暂时无法识别的其他任务。
        func removing(_ id: UUID) throws -> Files {
            let object = try JSONSerialization.jsonObject(with: definitions)
            var envelope = object as? [String: Any]
            guard let list = envelope?["tasks"] as? [Any] ?? object as? [Any] else { throw Failure.changed }
            let kept = list.filter { element in
                guard let raw = (element as? [String: Any])?["id"] as? String else { return true }
                return UUID(uuidString: raw) != id
            }
            guard kept.count == list.count - 1 else { throw Failure.changed }
            envelope?["tasks"] = kept
            let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let updated = try JSONSerialization.data(withJSONObject: (envelope as Any?) ?? kept, options: options)
            var next: Data?
            if let state {
                guard var map = try JSONSerialization.jsonObject(with: state) as? [String: Any] else { throw Failure.changed }
                map.removeValue(forKey: id.uuidString)
                next = try JSONSerialization.data(withJSONObject: map, options: options)
            }
            return Files(definitions: updated, state: next)
        }
    }
    private struct Pending: Codable {
        let id: UUID
        let before: Files
        let hadDirectory: Bool
    }

    /// 只允许普通目录和独立的普通文件，包含中间目录在内都不能经链接改道。
    private func open(_ url: URL, directory: Bool) throws -> FileHandle? {
        guard url.isFileURL else { throw Failure.inaccessible }
        var p = url.path
        if p.hasPrefix("/var/") || p.hasPrefix("/tmp/") { p = "/private" + p }
        guard !p.utf8.contains(0) else { throw Failure.inaccessible }
        let fd = Darwin.open(p, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | (directory ? O_DIRECTORY : 0))
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.inaccessible }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0,
              directory ? info.st_mode & S_IFMT == S_IFDIR : (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
        else { throw Failure.inaccessible }
        return file
    }
    private func folder(_ url: URL) throws -> Bool {
        guard let file = try open(url, directory: true) else { return false }
        try file.close()
        return true
    }
    private func data(_ url: URL) throws -> Data? {
        guard let file = try open(url, directory: false) else { return nil }
        defer { try? file.close() }
        return try file.readToEnd() ?? Data()
    }
    private func move(_ from: URL, _ to: URL) throws {
        guard try folder(from), try folder(to.deletingLastPathComponent()),
              renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw Failure.inaccessible }
    }
    private func replace(_ url: URL, old: Data?, new: Data?) throws {
        guard try data(url) == old else { throw Failure.changed }
        if old == new { return }
        guard let new else { throw Failure.inaccessible }
        try new.write(to: url, options: .atomic)
    }

    func location(_ id: UUID?) -> URL? {
        guard (try? folder(root)) == true else { return nil }
        if let id {
            for url in [path(id), path(id, staged: true)] where (try? folder(url)) == true { return url }
        }
        return root
    }

    func perform(id: UUID, definitions: Data, state: Data?, trash: (URL) throws -> Void) throws -> Files {
        guard try folder(root) else { throw Failure.inaccessible }
        if try !folder(staging) {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try recover()
        let original = path(id), staged = path(id, staged: true)
        guard try !folder(staged), try data(tasks) == definitions, try data(states) == state else { throw Failure.changed }
        let before = Files(definitions: definitions, state: state)
        let after = try before.removing(id)
        let pending = Pending(id: id, before: before, hadDirectory: try folder(original))
        try replace(journal, old: nil, new: JSONEncoder().encode(pending))
        do {
            if pending.hadDirectory { try move(original, staged) }
            try replace(states, old: state, new: after.state)
            try replace(tasks, old: definitions, new: after.definitions)
            if pending.hadDirectory {
                guard try folder(staged), try !folder(original) else { throw Failure.changed }
                do { try trash(staged) } catch { throw Failure.trash }
                guard try !folder(staged) else { throw Failure.trash }
            }
        } catch {
            do { try recover() } catch { throw Failure.recovery }
            throw error
        }
        // 此时废纸篓和清单均已成功。清理失败也可在下一次启动时识别为完成。
        _ = unlink(journal.path)
        return after
    }

    func recover() throws {
        guard try folder(staging), let bytes = try data(journal) else { return }
        let pending = try JSONDecoder().decode(Pending.self, from: bytes)
        let before = pending.before, after = try before.removing(pending.id)
        let staged = path(pending.id, staged: true), original = path(pending.id)
        let remaining = try folder(staged)
        let defs = try data(tasks), state = try data(states)
        let originalExists = try folder(original)
        if remaining || (pending.hadDirectory && originalExists) || defs != after.definitions || state != after.state {
            // 中断、废纸篓拒绝或写盘错误。遇到外部改写时留下资料，不能拿旧快照覆盖它。
            if remaining { try move(staged, original) }
            if pending.hadDirectory, try !folder(original) { throw Failure.recovery }
            if defs != before.definitions { try replace(tasks, old: after.definitions, new: before.definitions) }
            if state != before.state { try replace(states, old: after.state, new: before.state) }
        }
        guard unlink(journal.path) == 0 else { throw Failure.recovery }
    }
}

// MARK: - 清单

/// 主线程使用
final class TaskStore: ObservableObject {
    static let defaultDir = AgentMemory.root.appendingPathComponent("tasks", isDirectory: true)
    static let shared = TaskStore()

    /// 按创建先后
    @Published private(set) var tasks: [TapKiteTask] = []

    /// 算下一次用的时钟（调度器也用这一个）
    var clock: TaskClock
    /// nil = 只在内存里（测试、界面预览）
    let dir: URL?
    /// 失败时保留原件。测试仅操作隔离目录。
    var removeDirectory: (URL) throws -> Void = { url in
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
    private var savedDefinitions: Data?
    private var savedState: Data?
    private(set) var removalIssue: TaskRemovalFailure?

    private let gitEnabled: Bool
    private let gitQueue = DispatchQueue(label: "tapkite.tasks.git", qos: .utility)
    /// 读不懂的单条任务（原样留着，写回时照抄，免得一条坏了整份丢）
    private var unreadable: [Any] = []

    /// 每条任务留最近几次运行、几次探针检查（测试里调小）
    var runCap = 500
    var checkCap = 200
    /// 运行记录、检查记录又写了一行（设置页据此重读；只是个计数，不存）
    @Published private(set) var recordsVersion = 0
    /// 写记录的串行队列：条件任务几分钟就查一次，追加一行也不放在主线程上。读的时候先在这上面等排着的写完，读到的总是全的
    private let recordsQueue = DispatchQueue(label: "tapkite.tasks.records", qos: .utility)
    /// recordsQueue 上用：各记录文件现在有几行（第一次碰到时数一遍，之后追加一行加一），截不截旧的看它，不用每次读整个文件
    private var lineCounts: [String: Int] = [:]

    init(dir: URL? = TaskStore.defaultDir, clock: TaskClock = .system, git: Bool = true) {
        self.dir = dir
        self.clock = clock
        self.gitEnabled = git && dir != nil
        load()
    }

    // MARK: 路径

    var definitionsURL: URL? { dir?.appendingPathComponent("tasks.json") }
    var stateURL: URL? { dir?.appendingPathComponent("state.json") }
    /// 一条任务的运行记录、检查记录（只算路径，不建目录：读一条已经删掉的任务不能把它的目录建回来）。dir = nil 的清单不记
    func runsURL(_ id: UUID) -> URL? { recordsDir(id)?.appendingPathComponent("runs.jsonl") }
    func checksURL(_ id: UUID) -> URL? { recordsDir(id)?.appendingPathComponent("checks.jsonl") }
    private func recordsDir(_ id: UUID) -> URL? {
        guard let dir else { return nil }
        let state = dir.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent("state", isDirectory: true)
        return AgentMemory.metadata(in: state)
    }

    /// 一条任务的目录（探针脚本放这里）。还没加进清单的 id 也能先拿到：创建时先让 Agent 把探针写进去，再 add
    func taskDir(_ id: UUID) -> URL {
        let base = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-tasks", isDirectory: true)
        let d = base.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    /// 无人值守运行时只读档唯一能写的地方（不进 git）
    func workDir(_ id: UUID) -> URL { subdir(id, "work") }
    /// 探针自己记游标的地方（不进 git）
    func probeStateDir(_ id: UUID) -> URL { subdir(id, "state") }
    /// 条件任务的探针脚本（不是条件任务、路径越出任务目录的为 nil）
    func scriptURL(_ task: TapKiteTask) -> URL? {
        guard let p = task.def.trigger.probe, Self.relativeScriptProblem(p.script) == nil else { return nil }
        return taskDir(task.id).appendingPathComponent(p.script)
    }

    private func subdir(_ id: UUID, _ name: String) -> URL {
        let d = taskDir(id).appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// 探针脚本的路径只能在任务目录里面（相对路径、不带 ..）
    static func relativeScriptProblem(_ path: String) -> String? {
        let p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return "没写探针脚本" }
        if p.hasPrefix("/") || p.hasPrefix("~") { return "探针脚本要写相对任务目录的路径" }
        if p.split(separator: "/").contains("..") { return "探针脚本不能在任务目录外面" }
        if p.split(separator: "/").first.map({ $0 == "state" || $0 == "work" }) == true { return "探针脚本不能放在 state/、work/ 里（那两处不进 git）" }
        return nil
    }

    // MARK: 读

    func task(_ id: UUID) -> TapKiteTask? { tasks.first { $0.id == id } }

    /// 最近的运行（新的在前）；id = nil 是所有任务的（各取各的再按时间合起来）
    func runs(for id: UUID? = nil, limit: Int = 50) -> [TaskRunRecord] {
        guard let id else {
            return Array(tasks.flatMap { runs(for: $0.id, limit: limit) }.sorted { $0.started > $1.started }.prefix(limit))
        }
        guard let url = runsURL(id) else { return [] }
        return readRecords(url, limit: min(limit, runCap), as: TaskRunRecord.self)
    }

    /// 一条条件任务最近的探针检查（新的在前）
    func checks(for id: UUID, limit: Int = 50) -> [TaskProbeCheck] {
        guard let url = checksURL(id) else { return [] }
        return readRecords(url, limit: min(limit, checkCap), as: TaskProbeCheck.self)
    }

    /// 所有任务近 days 天（含今天）的运行（新的在前）：跨任务的汇总从这里取。时钟拨回去过留下的「将来」的不算
    func recentRuns(days: Int = 7) -> [TaskRunRecord] {
        let now = clock.now(), cal = clock.calendar
        return runs(limit: runCap * max(1, tasks.count)).filter { TaskRunStats.dayIndex($0.started, now: now, calendar: cal, days: days) != nil }
    }

    /// 设置页顶部的统计：近 days 天每天跑了几次、没跑成几次、做成率
    func runStats(days: Int = 7) -> TaskRunStats {
        TaskRunStats.make(recentRuns(days: days), now: clock.now(), calendar: clock.calendar, days: days)
    }

    // MARK: 定义（进 git，每次一个提交）

    /// 新建一条：id、创建时间由清单填。触发器不对（见 TaskTrigger.problem）返回 nil
    @discardableResult
    func add(utterance: String, context: TaskContext? = nil, trigger: TaskTrigger, permission: TaskPermission = .readOnly,
             enabled: Bool = true, by: TaskEditor) -> TapKiteTask? {
        add(TaskDefinition(utterance: utterance, context: context, trigger: trigger, permission: permission, enabled: enabled, created: now), by: by)
    }

    /// 加一条现成的定义（先用 taskDir(id) 让 Agent 写好探针、再加进来的走这个）。id 重复、触发器不对返回 nil
    @discardableResult
    func add(_ def: TaskDefinition, by: TaskEditor) -> TapKiteTask? {
        guard task(def.id) == nil else { Log.info("任务：id 重复，没加（\(def.id)）"); return nil }
        if let p = def.trigger.problem { Log.info("任务：触发器不对，没加（\(p)）"); return nil }
        var t = TapKiteTask(def: def, state: TaskState())
        t.state.nextRun = firstRun(t)
        _ = taskDir(def.id)
        tasks.append(t)
        writeDefinitions()
        writeState()
        commit(by: by, "新建任务「\(Self.clip(def.utterance))」（\(def.trigger.summary(calendar: clock.calendar))，\(def.permission.summary)）")
        Log.info("任务：\(by.rawValue)新建「\(Self.clip(def.utterance))」，\(def.trigger.summary(calendar: clock.calendar))")
        return t
    }

    /// 改定义（id 改不了）。改了触发器或启停，下一次重新算。改完触发器不对就不改，返回 nil。
    /// what：提交信息里写改了什么（nil = 按前后差别自动写）
    @discardableResult
    func edit(_ id: UUID, by: TaskEditor, what: String? = nil, _ change: (inout TaskDefinition) -> Void) -> TapKiteTask? {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let old = tasks[i].def
        var def = old
        change(&def)
        def.id = old.id
        if let p = def.trigger.problem { Log.info("任务：触发器不对，没改（\(p)）"); return nil }
        guard def != old else { return tasks[i] }
        tasks[i].def = def
        if def.trigger != old.trigger || def.enabled != old.enabled { tasks[i].state.nextRun = firstRun(tasks[i]) }
        // 用户改了这条任务（Agent 改的也是用户在卡片上点了确认的）：之前没跑成的那条链、「需要处理」都作废，按改过的重新来。
        // TapKite 自己改的（一次性跑完停用、只等一次等到了）不算
        if by != .tapkite, tasks[i].state.recovery != nil || tasks[i].state.attention != nil {
            tasks[i].state.recovery = nil
            tasks[i].state.attention = nil
            Log.info("任务：\(by.rawValue)改了「\(Self.clip(def.utterance))」，之前没跑成的重试 / 需要处理的标记清掉")
        }
        writeDefinitions()
        writeState()
        commit(by: by, "改了任务「\(Self.clip(def.utterance))」：" + (what ?? Self.describeChange(old, def, calendar: clock.calendar)))
        return tasks[i]
    }

    func setEnabled(_ id: UUID, _ on: Bool, by: TaskEditor) {
        edit(id, by: by, what: on ? "启用" : "停用") { $0.enabled = on }
    }

    /// 对话在 History 单独保存。只在移入废纸篓成功后发布清单变化，调度器不会先解绑或停止正在跑的任务。
    @discardableResult
    func remove(_ id: UUID, by: TaskEditor, expected: TaskDefinition? = nil) -> Result<Void, TaskRemovalFailure> {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return .failure(.missing) }
        let t = tasks[i]
        guard expected == nil || expected == t.def else { return .failure(.changed) }
        guard t.state.runningSince == nil else { return .failure(.running) }
        if let dir {
            guard let savedDefinitions else { return .failure(.inaccessible) }
            waitForRecords()
            do {
                let next = try gitQueue.sync {
                    try TaskTrash(root: dir).perform(id: id, definitions: savedDefinitions, state: savedState, trash: removeDirectory)
                }
                self.savedDefinitions = next.definitions
                savedState = next.state
                let path = dir.appendingPathComponent(id.uuidString, isDirectory: true).path
                recordsQueue.sync { lineCounts = lineCounts.filter { !$0.key.hasPrefix(path) } }
                removalIssue = nil
            } catch {
                let issue = (error as? TaskRemovalFailure) ?? .inaccessible
                if issue == .recovery { removalIssue = issue }
                Log.info("任务：\(issue.localizedDescription)")
                return .failure(issue)
            }
        }
        tasks.remove(at: i)
        commit(by: by, "删除任务「\(Self.clip(t.def.utterance))」")
        Log.info("任务：\(by.rawValue)删除「\(Self.clip(t.def.utterance))」")
        return .success(())
    }

    func removalLocation(_ id: UUID?) -> URL? {
        guard let dir else { return nil }
        return TaskTrash(root: dir).location(id)
    }

    /// 任务目录里的文件（探针脚本）被改过了：有改动就提交一次（Agent 写完探针、修完探针后调；无人值守跑完也会兜一次）。
    /// only：只提交这条任务自己的目录。git 在后台队列上 add，排在它后面的定义改动（跑完自动停用）可能先落了盘，
    /// 不限定的话会被算进这个提交，署名就错了
    func commitFiles(by: TaskEditor, what: String, only id: UUID? = nil) {
        commit(by: by, what, paths: id.map { [$0.uuidString] } ?? [])
    }

    // MARK: 运行状态（不进 git）

    func updateState(_ id: UUID, _ change: (inout TaskState) -> Void) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        var s = tasks[i].state
        change(&s)
        guard s != tasks[i].state else { return }
        tasks[i].state = s
        writeState()
    }

    /// 这条任务的运行记录追加一行（在后台写；清单里已经没有这条任务的不写）
    func appendRun(_ r: TaskRunRecord) {
        guard task(r.taskID) != nil, let url = runsURL(r.taskID) else { return }
        appendRecord(r, to: url, cap: runCap)
    }

    /// 这条条件任务的探针检查追加一行（监视器每一轮结束时调）。说明截短了存：几分钟一行，攒满 200 行也不大
    func appendCheck(_ c: TaskProbeCheck) {
        guard task(c.taskID) != nil, let url = checksURL(c.taskID) else { return }
        var c = c
        c.note = c.note.map { Self.clip($0, 300) }
        c.filterError = c.filterError.map { Self.clip($0, 200) }
        appendRecord(c, to: url, cap: checkCap)
    }

    /// 排着的记录都写完（测试里直接看文件前调）
    func waitForRecords() { recordsQueue.sync {} }

    private func appendRecord(_ value: some Encodable, to url: URL, cap: Int) {
        guard var data = try? Self.lineEncoder.encode(value) else { return }
        data.append(0x0A)
        recordsQueue.async { [weak self] in self?.writeRecord(data, to: url, cap: cap) }
        recordsVersion += 1
    }

    /// 超了上限再多攒这么多行才截一次：每追加一行都重写整个文件太费，探针几分钟就一行
    static func recordSlack(_ cap: Int) -> Int { max(cap / 5, 10) }

    /// recordsQueue 上：追加一行；行数超了上限加余量，就只留最近 cap 行重写一遍
    private func writeRecord(_ data: Data, to url: URL, cap: Int) {
        let fm = FileManager.default
        let stateDir = url.deletingLastPathComponent().deletingLastPathComponent()
        // 任务目录没了（删掉了，或者从来没建起来）：不为一行记录把它建回来
        guard fm.fileExists(atPath: stateDir.deletingLastPathComponent().path) else { return }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var lines = lineCounts[url.path] ?? Self.countLines(url)
            if let h = try? FileHandle(forUpdating: url) {
                defer { try? h.close() }
                // 上次写到一半断了（最后一行没有换行）：先补个换行，新的一行不和半截粘在一起
                let end = try h.seekToEnd()
                if end > 0 {
                    try h.seek(toOffset: end - 1)
                    if h.readData(ofLength: 1).first != 0x0A { try h.write(contentsOf: Data([0x0A])) }
                }
                try h.seekToEnd()
                try h.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
                lines = 0
            }
            lines += 1
            if lines > cap + Self.recordSlack(cap) { lines = Self.trimRecords(url, keep: cap) ?? lines }
            lineCounts[url.path] = lines
        } catch {
            Log.info("任务：\(url.lastPathComponent) 没写进去（\(error.localizedDescription)）")
        }
    }

    private static func countLines(_ url: URL) -> Int {
        guard let d = try? Data(contentsOf: url) else { return 0 }
        return d.split(separator: 0x0A).count
    }

    /// 只留最后 keep 行（整个换掉，中途断电也不会剩半个文件）；返回留下几行，失败为 nil
    private static func trimRecords(_ url: URL, keep: Int) -> Int? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let lines = d.split(separator: 0x0A).suffix(keep)
        var out = Data()
        for l in lines { out.append(l); out.append(0x0A) }
        do { try out.write(to: url, options: .atomic) } catch {
            Log.info("任务：\(url.lastPathComponent) 截旧记录没成（\(error.localizedDescription)）")
            return nil
        }
        return lines.count
    }

    /// 读最后 limit 条（新的在前）。在 recordsQueue 上读：排在前面的写都做完了；解析放回调用方这边
    private func readRecords<T: Decodable>(_ url: URL, limit: Int, as: T.Type) -> [T] {
        guard limit > 0, let data = recordsQueue.sync(execute: { try? Data(contentsOf: url) }) else { return [] }
        var out: [T] = []
        for line in data.split(separator: 0x0A).reversed() {
            guard let v = try? Self.decoder.decode(T.self, from: Data(line)) else { continue }   // 写坏的一行跳过
            out.append(v)
            if out.count >= limit { break }
        }
        return out
    }

    /// 探针跑了一次（监视器调）：出错连续计数，成功清零
    func recordProbe(_ id: UUID, _ outcome: TaskProbeOutcome) {
        let at = now
        updateState(id) { s in
            s.lastProbe = at
            switch outcome {
            case .hit(_, let note), .miss(let note):
                s.probeErrors = 0
                s.lastProbeNote = note
            case .failed(let why):
                s.probeErrors += 1
                s.lastProbeNote = why
            }
        }
    }

    // MARK: 下一次

    /// 新建、改了触发器、重新启用、状态丢了时：第一次什么时候跑（停用的、条件任务没有）
    private func firstRun(_ t: TapKiteTask) -> Date? {
        guard t.def.enabled else { return nil }
        return TaskSchedule.first(t.def.trigger, lastRun: t.state.lastRun, now: now, calendar: clock.calendar)
    }

    /// 存进文件的时间取整到秒（ISO 8601 不带小数，读回来要和内存里的一样）
    var now: Date { Date(timeIntervalSince1970: clock.now().timeIntervalSince1970.rounded(.down)) }

    // MARK: 存取

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private static let lineEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private struct DefinitionsFile: Codable {
        var version = 1
        var tasks: [TaskDefinition]
    }

    private func load() {
        guard let dir else { return }
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            Log.info("任务：建不了 \(dir.path)（\(error.localizedDescription)），清单只在内存里")
        }
        if FileManager.default.fileExists(atPath: dir.path), TaskTrash(root: dir).location(nil) == nil {
            removalIssue = .inaccessible
            return
        }
        writeGitignore()
        do { try TaskTrash(root: dir).recover() }
        catch { removalIssue = .recovery; Log.info("任务：未完成的移除操作需要核对") }
        let defs = readDefinitions()
        let states = readStates()
        tasks = defs.map { TapKiteTask(def: $0, state: states[$0.id.uuidString] ?? TaskState()) }
        normalize()
        // 上次没来得及提交的（Agent 写了探针、TapKite 就退出了）和手改的，启动时补一次；新仓库这一次就是初始化
        if gitEnabled {
            let fresh = !FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path)
            gitQueue.async { [weak self] in self?.gitCommit(fresh ? "TapKite：初始化任务清单" : "TapKite：启动时补提交之前没提交的改动") }
        }
    }

    /// 读回来以后理一遍：上次跑到一半 TapKite 退出了的记一笔；启用着的按时任务没有下一次的补上
    private func normalize() {
        var stateChanged = false, disabled: [String] = []
        for i in tasks.indices {
            var t = tasks[i]
            if let since = t.state.runningSince {
                appendRun(TaskRunRecord(taskID: t.id, started: since, duration: 0, ok: false, summary: "上次跑到一半 TapKite 退出了，这次没跑完",
                                        reason: "中断", stopReason: "interrupted", conversation: nil, error: "跑到一半 TapKite 退出了"))
                t.state.runningSince = nil
                t.state.lastOK = false
                t.state.lastSummary = "上次跑到一半 TapKite 退出了，这次没跑完"
            }
            // 一次性的已经跑过了还启用着（跑到一半退出、手改过文件）：停用
            if t.def.enabled, case .once(let at) = t.def.trigger, let last = t.state.lastRun, last >= at {
                t.def.enabled = false
                disabled.append(t.def.utterance)
            }
            if !t.def.enabled || !t.def.trigger.isTimed {
                t.state.nextRun = nil
            } else if t.state.nextRun == nil {
                t.state.nextRun = firstRun(t)
            }
            if t != tasks[i] { tasks[i] = t; stateChanged = true }
        }
        if !disabled.isEmpty {
            writeDefinitions()
            commit(by: .tapkite, "停用跑过的一次性任务「\(disabled.map { Self.clip($0) }.joined(separator: "」「"))」")
        }
        if stateChanged { writeState() }
    }

    private func readDefinitions() -> [TaskDefinition] {
        guard let url = definitionsURL, FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) else {
            backUpUnreadable(url)
            return []
        }
        // {"version": 1, "tasks": [...]}；手写成一个数组的也认
        guard let list = (obj as? [String: Any])?["tasks"] as? [Any] ?? obj as? [Any] else {
            backUpUnreadable(url)
            return []
        }
        savedDefinitions = data
        var defs: [TaskDefinition] = []
        unreadable = []
        for item in list {
            if let d = try? JSONSerialization.data(withJSONObject: item), let def = try? Self.decoder.decode(TaskDefinition.self, from: d),
               !defs.contains(where: { $0.id == def.id }) {
                defs.append(def)
            } else {
                unreadable.append(item)
            }
        }
        if !unreadable.isEmpty { Log.info("任务：tasks.json 里有 \(unreadable.count) 条读不懂，原样留着") }
        return defs
    }

    private func readStates() -> [String: TaskState] {
        guard let url = stateURL, FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url), let s = try? Self.decoder.decode([String: TaskState].self, from: data) else {
            // 运行状态丢了不要紧：下一次重新算（错过的那一次就不补了）
            Log.info("任务：state.json 读不懂，运行状态从头算")
            return [:]
        }
        savedState = data
        return s
    }

    /// 读不懂的整份文件先留一份，免得下一次保存把它盖掉
    private func backUpUnreadable(_ url: URL) {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let backup = url.appendingPathExtension("unreadable-" + f.string(from: now))
        try? FileManager.default.copyItem(at: url, to: backup)
        Log.info("任务：\(url.lastPathComponent) 读不懂，备份到 \(backup.lastPathComponent)，从空清单开始")
    }

    private func writeDefinitions() {
        guard let url = definitionsURL else { return }
        do {
            var data = try Self.encoder.encode(DefinitionsFile(tasks: tasks.map(\.def)))
            if !unreadable.isEmpty, var obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                obj["tasks"] = (obj["tasks"] as? [Any] ?? []) + unreadable
                data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            }
            try data.write(to: url, options: .atomic)
            savedDefinitions = data
        } catch {
            Log.info("任务：tasks.json 没写进去（\(error.localizedDescription)）")
        }
    }

    private func writeState() {
        guard let url = stateURL else { return }
        do {
            let map = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id.uuidString, $0.state) })
            let data = try Self.encoder.encode(map)
            try data.write(to: url, options: .atomic)
            savedState = data
        } catch {
            Log.info("任务：state.json 没写进去（\(error.localizedDescription)）")
        }
    }

    // MARK: git

    static let gitignore = """
    # TapKite 生成，改了会被覆盖。定义（tasks.json、各任务目录里的探针脚本）进 git；运行状态变得太勤，不进
    state.json
    runs.jsonl
    *.unreadable-*
    /.tapkite-removing/
    /*/state/
    /*/work/
    .DS_Store

    """

    private func writeGitignore() {
        guard let dir else { return }
        let url = dir.appendingPathComponent(".gitignore")
        if (try? String(contentsOf: url, encoding: .utf8)) != Self.gitignore {
            try? Self.gitignore.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func commit(by: TaskEditor, _ what: String, paths: [String] = []) {
        guard gitEnabled else { return }
        let message = "\(by.rawValue)：\(what)"
        gitQueue.async { [weak self] in self?.gitCommit(message, paths: paths) }
    }

    /// git 上排着的都做完（测试里查提交前调）
    func waitForGit() { gitQueue.sync {} }

    /// gitQueue 上：没有仓库先建，有改动就提交（paths 不空就只提交这几处）。哪一步失败都只记日志
    private func gitCommit(_ message: String, paths: [String] = []) {
        guard let dir else { return }
        guard TaskGit.executable != nil else { TaskGit.warnMissingOnce(); return }
        if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path) {
            guard TaskGit.run(dir, ["init", "-q"]).ok else { Log.info("任务：git init 失败，清单不记版本"); return }
        }
        if !paths.isEmpty, !paths.contains(where: { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }) {
            return   // 要提交的目录都不在了（任务刚删掉）：删除那一下自己会提交
        }
        let spec = paths.isEmpty ? [] : ["--"] + paths
        guard TaskGit.run(dir, ["add", "-A"] + spec).ok else { Log.info("任务：git add 失败（\(message)）"); return }
        let st = TaskGit.run(dir, ["status", "--porcelain"] + spec)
        guard st.ok else { Log.info("任务：git status 失败（\(message)）"); return }
        guard !st.out.isEmpty else { return }
        if !TaskGit.run(dir, ["commit", "-q", "-m", message] + spec).ok { Log.info("任务：git commit 失败（\(message)）") }
    }

    // MARK: 文字

    static func clip(_ s: String, _ n: Int = 40) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    static func describeChange(_ a: TaskDefinition, _ b: TaskDefinition, calendar: Calendar) -> String {
        var parts: [String] = []
        if a.utterance != b.utterance { parts.append("说法改成「\(clip(b.utterance))」") }
        if a.trigger != b.trigger { parts.append("触发改成\(b.trigger.summary(calendar: calendar))") }
        if a.permission != b.permission { parts.append("权限改成\(b.permission.summary)") }
        if a.enabled != b.enabled { parts.append(b.enabled ? "启用" : "停用") }
        if a.thread != b.thread { parts.append("结果改成\(b.thread.title)") }
        else if a.origin != b.origin { parts.append("改成发回另一份对话") }
        if b.thread == .origin, a.busy != b.busy { parts.append("那份对话正在忙时改成\(b.busy.title)") }
        if a.context != b.context { parts.append("改了上下文") }
        if a.created != b.created { parts.append("改了创建时间") }
        return parts.isEmpty ? "改了定义" : parts.joined(separator: "，")
    }
}

/// 任务清单用的 git。不走 /usr/bin/git：没装命令行工具时那个壳会弹安装框
enum TaskGit {
    /// 能用的 git（nil = 没有：清单照常读写，只是不记版本）。测试里可以换掉
    static var executable: String? = locate()
    private static var warned = false

    static func locate() -> String? {
        var candidates: [String] = []
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            p.waitUntilExit()
            if p.terminationStatus == 0, !out.isEmpty { candidates.append(out + "/usr/bin/git") }
        }
        candidates += ["/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func warnMissingOnce() {
        guard !warned else { return }
        warned = true
        Log.info("任务：没找到 git，任务清单照常用，只是不记版本")
    }

    /// 在 dir 里跑一条 git（同步，别在主线程上调）。提交身份固定成 TapKite；不签名、不跑钩子（用户全局配的签名、钩子会弹窗或卡住）
    @discardableResult
    static func run(_ dir: URL, _ args: [String]) -> (ok: Bool, out: String) {
        guard let git = executable else { return (false, "") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = ["-C", dir.path, "-c", "user.name=TapKite", "-c", "user.email=tapkite@localhost",
                       "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "GIT_TERMINAL_PROMPT": "0"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
}
