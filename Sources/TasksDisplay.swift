// TasksDisplay.swift — 自动任务页要显示什么：从任务、运行状态、记录算出每一行字和状态，全是纯函数（TasksPageTests 直接测）。
import Foundation

enum TasksDisplay {
    // MARK: 分组

    enum GroupKind: Hashable { case timed, condition, disabled }

    struct Group: Equatable {
        let kind: GroupKind
        let tasks: [TapKiteTask]
        var title: String {
            switch kind {
            case .timed: return "定时"
            case .condition: return "条件"
            case .disabled: return "已停用"
            }
        }
    }

    /// 定时的按下一次先后（快到的在上面，到点没跑的最上面）；条件的按建的先后；
    /// 停用的按最近跑过 / 建的排在上面（一次性任务跑完自动停用，刚跑完的排最前）。空的组不出现
    static func groups(_ tasks: [TapKiteTask]) -> [Group] {
        let timed = tasks.filter { $0.def.enabled && $0.def.trigger.isTimed }.sorted { a, b in
            switch (a.state.nextRun, b.state.nextRun) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return (a.def.created, a.def.utterance) < (b.def.created, b.def.utterance)
            }
        }
        let condition = tasks.filter { $0.def.enabled && !$0.def.trigger.isTimed }
            .sorted { ($0.def.created, $0.def.utterance) < ($1.def.created, $1.def.utterance) }
        let disabled = tasks.filter { !$0.def.enabled }.sorted { a, b in
            let x = a.state.lastRun ?? a.def.created, y = b.state.lastRun ?? b.def.created
            return x != y ? x > y : a.def.utterance < b.def.utterance
        }
        return [Group(kind: .timed, tasks: timed), Group(kind: .condition, tasks: condition), Group(kind: .disabled, tasks: disabled)]
            .filter { !$0.tasks.isEmpty }
    }

    /// 一条都没有：换成说明怎么建的空状态
    static func isEmpty(_ tasks: [TapKiteTask]) -> Bool { tasks.isEmpty }

    /// 列表从上到下的次序：一组接一组
    static func order(_ tasks: [TapKiteTask]) -> [UUID] { groups(tasks).flatMap { $0.tasks.map(\.id) } }

    /// 能不能移到废纸篓：正在跑的不行（这次启动在跑的，或者记着还没收尾的）
    static func canRemove(_ t: TapKiteTask, running: Bool) -> Bool { !running && t.state.runningSince == nil }

    // MARK: AI 服务的提示

    struct ServiceNotice: Equatable { let text: String, button: String }

    /// 选的服务不能在后台跑（unsupported 是它的名字），或者有任务上次没能启动 AI；都没有为 nil
    static func serviceNotice(unsupported: String?, tasks: [TapKiteTask]) -> ServiceNotice? {
        if let service = unsupported {
            return ServiceNotice(text: "\(service) 不支持后台 AI 任务与自动整理。条件检查仍按原设置运行。", button: "切换 AI 服务")
        }
        guard tasks.contains(where: { $0.state.attention?.needsService == true }) else { return nil }
        return ServiceNotice(text: "有任务上次未能启动 AI。可先检查服务，再从任务详情重试。", button: "检查 AI 服务")
    }

    static let emptyTitle = "还没有自动任务"
    static let emptyDetail = "也可以在触控板上双指长按，或按住鼠标右键。说「每天早上九点看看仓库有没有新 issue」，或者「这个页面降到 300 块以下了就告诉我」。"

    // MARK: 状态点

    enum Health: Equatable { case ok, warn, danger, running, off }

    struct Status: Equatable {
        let health: Health
        let label: String

        var needsReview: Bool { health == .warn || health == .danger }
    }

    /// 探针连续出错几次算「连续出错」（标红）。出错一次可能只是网断了一下，标琥珀
    static let probeAlarm = 2

    /// 在跑 > 需要处理 > 停用 > 探针连续出错 > 没跑成、正在补救（等重试 / 等 Agent 修）> 上次没成 > 探针上次出错 > 正常。
    /// 一次性的到点跑过就停用了，但它没跑成之后的重试、需要处理照样标出来：停用的是 TapKite，不是用户（用户停用会清掉这些）
    static func status(_ t: TapKiteTask, running: Bool) -> Status {
        if running { return Status(health: .running, label: "正在跑") }
        let s = t.state
        let live = t.def.enabled || t.def.trigger.isOnce
        if live, s.attention?.needsService == true { return Status(health: .danger, label: "上次未能启动 AI") }
        if live, s.attention != nil { return Status(health: .danger, label: "需要处理") }
        if !t.def.enabled, !(live && s.recovery != nil) {
            if case .once(let due) = t.def.trigger, let last = s.lastRun, last >= due, s.lastOK == false {
                return Status(health: .warn, label: "上次没成")
            }
            return Status(health: .off, label: "已停用")
        }
        if t.def.trigger.probe != nil, s.probeErrors >= probeAlarm { return Status(health: .danger, label: "探针连续出错 \(s.probeErrors) 次") }
        if let r = s.recovery { return Status(health: .warn, label: r.step == .retry ? "没跑成，等着重试" : "重试也没成，等 Agent 修") }
        if s.lastOK == false { return Status(health: .warn, label: "上次没成") }
        if t.def.trigger.probe != nil, s.probeErrors > 0 { return Status(health: .warn, label: "探针上次出错") }
        if s.lastRun == nil, s.lastProbe == nil { return Status(health: .ok, label: "还没跑过") }
        return Status(health: .ok, label: "正常")
    }

    // MARK: 左栏一行

    struct Row: Equatable {
        let id: UUID
        let title: String
        let subtitle: String
        let status: Status
        let enabled: Bool
    }

    static func row(_ t: TapKiteTask, now: Date, calendar: Calendar, running: Bool, queued: Bool, autoRun: Bool) -> Row {
        Row(id: t.id, title: t.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: rowSubtitle(t, now: now, calendar: calendar, running: running, queued: queued, autoRun: autoRun),
            status: status(t, running: running), enabled: t.def.enabled)
    }

    /// 「触发器 · 什么时候」：工作日 09:00 · 下次 明天 09:00；条件任务：每 5 分钟查一次 · 3 分钟前查过
    static func rowSubtitle(_ t: TapKiteTask, now: Date, calendar: Calendar, running: Bool, queued: Bool, autoRun: Bool) -> String {
        let trigger = t.def.trigger, s = t.state
        let head = triggerShort(trigger, now: now, calendar: calendar)
        let tail: String?
        if running {
            tail = "正在跑"
        } else if queued {
            tail = "排着队"
        } else if autoRun, let r = s.recovery, t.def.enabled || trigger.isOnce {
            // 没跑成、正在补救：比「下次什么时候」要紧。重试多半就在十分钟后，同一天的只写钟点（左栏一行放得下）
            switch r.step {
            case .retry:
                tail = r.retryAt.map { at in
                    guard at > now else { return "没跑成，等着重试" }
                    let t = calendar.isDate(at, inSameDayAs: now) ? String(format: "%02d:%02d", calendar.component(.hour, from: at), calendar.component(.minute, from: at))
                                                                 : when(at, now: now, calendar: calendar)
                    return "没跑成，\(t) 重试"
                } ?? "没跑成，等着重试"
            case .repair: tail = "没跑成，等 Agent 修"
            }
        } else if s.attention?.needsService == true && (t.def.enabled || trigger.isOnce) {
            tail = "上次未能启动 AI"
        } else if !t.def.enabled {
            if trigger.isOnce, s.lastRun != nil { tail = "跑过了" } else { tail = s.lastRun.map { "上次 " + when($0, now: now, calendar: calendar) } ?? "没跑过" }
        } else if !autoRun {
            tail = "暂停中"
        } else if trigger.probe != nil {
            tail = s.lastProbe.map { ago($0, now: now, calendar: calendar) + "查过" } ?? "还没查过"
        } else if let next = s.nextRun {
            if next <= now {
                if case .dailyIdle(_, let idle) = trigger { tail = "等你走开 \(idle) 分钟" } else { tail = "已到计划时间，尚未执行" }
            } else if trigger.isOnce {
                tail = nil   // 前半句已经是那个时刻
            } else {
                tail = "下次 " + when(next, now: now, calendar: calendar)
            }
        } else {
            tail = nil
        }
        return [head, tail].compactMap { $0 }.joined(separator: " · ")
    }

    /// 触发器的短说法（一行放得下）。每天 / 每周就是 TaskTrigger.summary；其余的 summary 太长或带了年份，另写一句
    static func triggerShort(_ t: TaskTrigger, now: Date, calendar: Calendar) -> String {
        switch t {
        case .once(let at): return "一次 · " + when(at, now: now, calendar: calendar)
        case .dailyIdle(let h, _): return "每天 \(h):00 后空闲时"
        case .condition(let p): return "每" + TaskTrigger.interval(p.interval) + "查一次"
        case .daily, .weekly: return t.summary(calendar: calendar)
        }
    }

    // MARK: 卡片

    /// 从同一条已完成的记录取时间、摘要和对话。TaskState.lastConversation 在新的一轮没存对话时仍是旧值。
    struct LastResult: Equatable {
        let conversation: UUID
        let started: Date
        let title: String
        let text: String

        /// 从制表符分隔的两列原文保留行列关系。普通段落、代码、列数不齐的内容按原文阅读。
        var columns: [(String, String)]? {
            let rows = text.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
            guard rows.count > 1, rows.allSatisfy({ $0.count == 2 && !$0[0].isEmpty && !$0[1].isEmpty && $0[0].count <= 12 }) else { return nil }
            return rows.map { ($0[0], $0[1]) }
        }
    }

    static func lastResult(_ task: TapKiteTask, latest: TaskRunRecord?, conversation: (UUID) -> ConversationRecord?) -> LastResult? {
        guard let run = latest, run.taskID == task.id, run.outcome == .result, run.ok,
              let id = run.conversation else { return nil }
        // 正在运行时仍能回看上次已完成的一轮。新一轮的记录缺失时，不倒退去用更旧的。
        if task.state.runningSince == nil {
            if task.state.lastOK == false { return nil }
            // 运行日志的 ISO 8601 时间只保留整秒，内存中的 lastRun 还保留小数。
            if let last = task.state.lastRun, floor(last.timeIntervalSince1970) > floor(run.started.timeIntervalSince1970) { return nil }
        }
        guard let record = conversation(id), record.id == id else { return nil }
        // 人在原对话里追问过也只展示这一次运行的助手回复。原始回复已被截去时不把追问当作运行结果。
        // History 生成记录时同步写入第一问。改写首问沿用原 UUID，第一问的时间却已变成后来编辑的时间。
        if let question = record.turns.first, question.role == .user, question.date.timeIntervalSince(record.started) > 1 {
            return nil
        }
        var answer = record.turns.dropFirst(record.turns.first?.role == .user ? 1 : 0).first
        // 同一条任务的结果接在一份对话里（TaskThread）：这一次运行追加的是哪一轮，就取那一轮的回答，不是首轮的。
        // 追加发生在这一次收尾时（开始之后、跑完那一刻）。这一次是首轮的（记录就是它建的）照旧取首轮；对不上哪一轮的不借别的轮次
        let rounds = record.turns.indices.filter { record.turns[$0].role == .user && UnattendedRun.isRoundQuestion(record.turns[$0].text) }
        if !rounds.isEmpty {
            let from = floor(run.started.timeIntervalSince1970), to = run.started.timeIntervalSince1970 + max(0, run.duration) + 2
            func mine(_ d: Date) -> Bool { floor(d.timeIntervalSince1970) >= from && d.timeIntervalSince1970 <= to }
            if let i = rounds.first(where: { mine(record.turns[$0].date) }) {
                answer = record.turns.indices.contains(i + 1) ? record.turns[i + 1] : nil
            } else if !mine(record.started) {
                return nil
            }
        }
        guard let answer, answer.role == .assistant else { return nil }
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let summary = run.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        var title = summary.isEmpty ? "运行结果" : summary
        var body = text
        let end = text.firstIndex(where: \.isNewline) ?? text.endIndex
        let first = String(text[..<end].drop { $0 == "#" || $0.isWhitespace })
        if !summary.isEmpty, first == summary || first == "**" + summary + "**" {
            if end == text.endIndex {
                title = "运行结果"
                body = summary
            } else {
                body = text[end...].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return LastResult(conversation: id, started: run.started, title: title, text: body)
    }

    static func resultTime(_ started: Date, now: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: started)
        let year = c.year == calendar.component(.year, from: now) ? "" : "\(c.year ?? 0) 年 "
        return year + "\(c.month ?? 0) 月 \(c.day ?? 0) 日 " + String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 定时任务显示下次时间，条件任务显示最近一次检查。暂停和异常优先说明原因。
    static func cardSubtitle(_ t: TapKiteTask, now: Date, calendar: Calendar, running: Bool, queued: Bool, autoRun: Bool) -> String {
        let schedule = triggerShort(t.def.trigger, now: now, calendar: calendar)
        let state = status(t, running: running)
        if queued || running || (t.state.recovery != nil && autoRun && state.health == .warn) {
            return rowSubtitle(t, now: now, calendar: calendar, running: running, queued: queued, autoRun: autoRun)
        }
        if state.needsReview { return schedule + " · " + state.label }
        if state.health == .off {
            if case .once(let due) = t.def.trigger, let last = t.state.lastRun, last >= due {
                return "已运行 · " + schedule
            }
            return "已暂停 · " + schedule
        }
        return autoRun
            ? rowSubtitle(t, now: now, calendar: calendar, running: running, queued: queued, autoRun: autoRun)
            : schedule
    }

    // MARK: 顶部统计

    struct Overview: Equatable {
        var timed = 0, condition = 0, disabled = 0
        /// 近 7 天每天跑了几次（最后一个是今天）
        var daily: [Int] = []
        /// 近 7 天没成的次数
        var failed = 0
        /// 没跑顺的条数（状态点是琥珀或红的）：需要处理的、没跑成正在补救的、上次没成的、探针出错的；停用的不算（一次性的没跑成照算）。
        /// 本该是「上次有结果、你还没看」的条数，底座还没记看没看过，先拿这个顶上
        var attention = 0
        var runs: Int { daily.reduce(0, +) }
        /// 近 7 天做成的百分比（往下取整：只有全成了才是 100）；没跑过为 nil
        var okRate: Int? { runs == 0 ? nil : (runs - failed) * 100 / runs }
    }

    /// stats：跨任务的运行汇总（TaskStore.runStats）；任务构成和「没跑顺」从清单算
    static func overview(tasks: [TapKiteTask], stats: TaskRunStats) -> Overview {
        var o = Overview()
        for t in tasks {
            if !t.def.enabled { o.disabled += 1 } else if t.def.trigger.isTimed { o.timed += 1 } else { o.condition += 1 }
            // 停用的状态点是灰的（除了还在补救、需要处理的一次性任务），这里不另查启用
            let h = status(t, running: false).health
            if h == .warn || h == .danger { o.attention += 1 }
        }
        o.daily = stats.daily
        o.failed = stats.failed
        return o
    }

    /// 柱状图右上角：共 12 次（没成几次不写在这：卡片窄，放不下；做成率那张卡已经说了）
    static func runsTrailing(_ o: Overview) -> String { "共 \(o.runs) 次" }

    /// 启用着的定时任务里最快到的那一次
    static func nextUp(_ tasks: [TapKiteTask]) -> (task: TapKiteTask, at: Date)? {
        tasks.filter { $0.def.enabled && $0.def.trigger.isTimed }
            .compactMap { t in t.state.nextRun.map { (task: t, at: $0) } }
            .min { $0.at < $1.at }
    }

    /// 状态卡上总开关上面那一句
    static func statusLine(autoRun: Bool, tasks: [TapKiteTask], now: Date, calendar: Calendar) -> String {
        guard autoRun else { return "已暂停：到点、条件满足都不跑" }
        if let n = nextUp(tasks) { return n.at <= now ? "有任务已到计划时间，尚未执行" : "下一次 " + when(n.at, now: now, calendar: calendar) }
        if tasks.contains(where: { $0.def.enabled }) { return "条件满足时自己跑" }
        return "都停用了，不会自己跑"
    }

    // MARK: 正在跑 / 排队

    struct Activity: Equatable {
        /// 正在跑的那条（只有排队、还没开始跑的为 nil）
        let runningID: UUID?
        let title: String
        let detail: String
    }

    /// nil = 没在跑也没排着，这一条不出现
    static func activity(current: TaskFiring?, queue: [TaskFiring], tasks: [TapKiteTask], now: Date) -> Activity? {
        if let c = current {
            let t = tasks.first { $0.id == c.taskID }
            let since = t?.state.runningSince
            var parts = [c.reasonWord(at: since ?? now)]
            if let since { parts.append("已经跑了 " + duration(now.timeIntervalSince(since))) }
            if !queue.isEmpty { parts.append("后面还排着 \(queue.count) 条") }
            return Activity(runningID: c.taskID, title: t.map { "正在跑「\(TaskStore.clip($0.def.utterance, 24))」" } ?? "正在跑一条已经删掉的任务",
                            detail: parts.joined(separator: " · "))
        }
        guard !queue.isEmpty else { return nil }
        // 排着却没在跑：只有一种可能——有对话（或后台整理）在跑，调度器在等
        return Activity(runningID: nil, title: "排着 \(queue.count) 条", detail: "有对话正在进行，等它做完再跑")
    }

    // MARK: 右栏

    /// 标题旁边要不要写状态：在跑；没做成、没跑顺，而下面的提示块又没在说这件事
    static func headerShowsStatus(_ t: TapKiteTask, health: Health, running: Bool) -> Bool {
        running || (health == .danger && t.state.attention == nil) || (health == .warn && t.state.recovery == nil)
    }

    /// 「最近的检查」最上面几行是眼下还连着的出错（出错的不折叠，一行一次）
    static func currentErrors(_ s: TaskState) -> Int { probeStreak(s) == nil ? 0 : s.probeErrors }

    /// 「结果放在哪」菜单下面那一句：这一种是什么意思；眼下接着一份的，写已经接了几轮
    /// 「结果放在哪」菜单里有哪几种：「发回建它的那份对话」只有记着是哪份对话建的才有（手建的、对话没留记录时建的没有那一份可回）
    static func threadChoices(_ t: TapKiteTask) -> [TaskThread] {
        TaskThread.allCases.filter { $0 != .origin || t.def.origin != nil }
    }

    static func threadText(_ t: TapKiteTask) -> String {
        // 发回建它的那份对话：没有「接了几轮」「另开一份」这些
        if t.def.thread == .origin { return t.def.thread.detail }
        var s = t.def.thread.detail
        if t.def.thread != .fresh, let th = t.state.thread, th.rounds > 1 { s += "现在这一份已经接了 \(th.rounds) 轮。" }
        return t.def.thread == .fresh ? s : s + "那份对话正好在跑一轮时，这一次另开一份。"
    }

    /// 什么时候跑：主句是触发器，副句是下次 / 上次 / 为什么不跑
    static func schedule(_ t: TapKiteTask, now: Date, calendar: Calendar, autoRun: Bool) -> (main: String, sub: String) {
        let trigger = t.def.trigger, s = t.state
        var sub: [String] = []
        let main: String
        if let p = trigger.probe {
            main = "探针查到新东西" + (p.filter != nil ? "、过了筛选" : "") + "就跑"
            sub.append("每" + TaskTrigger.interval(p.interval) + "查一次")
            sub.append(p.stopAfterHit ? "命中一次后停用" : "一直盯着")
        } else {
            main = trigger.summary(calendar: calendar)
        }
        let blocked = s.attention?.needsService == true
        if !t.def.enabled {
            if trigger.isOnce && blocked { sub.append("本次未执行，不会自动补跑") }
            else { sub.append(trigger.isOnce && s.lastRun != nil ? "跑过了，不会再跑" : "停用了，不会自己跑") }
        } else if !autoRun {
            sub.append("后台自动运行关着，先不跑")
        } else if trigger.isTimed, let next = s.nextRun {
            if next > now {
                sub.append("下次 " + when(next, now: now, calendar: calendar))
            } else if case .dailyIdle(_, let idle) = trigger {
                sub.append("到点了，等你走开 \(idle) 分钟就跑")
            } else {
                sub.append("已到计划时间，尚未执行")
            }
        }
        // 调度器的 lastRun 是尝试时间，受阻也要保留，防止重复触发。
        if let last = s.lastRun {
            let label = blocked || s.lastOK == false ? "上次尝试 " : "上次跑 "
            sub.append(label + when(last, now: now, calendar: calendar))
        }
        return (main, sub.joined(separator: " · "))
    }

    /// 详情最上面那块提醒：需要处理（为什么、什么时候汇报的、怎么解除），或者没跑成正在补救（等重试 / 等 Agent 修）。都没有为 nil
    struct Notice: Equatable {
        let title: String
        let lines: [String]
        let health: Health
        /// 汇报的那份对话（还在才有，能点开）
        let conversation: UUID?
    }

    static func notice(_ t: TapKiteTask, now: Date, calendar: Calendar, autoRun: Bool, queued: Bool = false,
                       conversationExists: (UUID) -> Bool = { _ in true }) -> Notice? {
        let s = t.state, once = t.def.trigger.isOnce
        guard t.def.enabled || once else { return nil }
        if let a = s.attention {
            if a.needsService == true {
                let help = once ? "这次不会自动补跑。设置好服务后，可点「现在跑一次」。" :
                    "这次不再自动重试。设置好服务后，可点「现在跑一次」或等待下次触发。"
                return Notice(title: "上次未能启动 AI", lines: [a.why, help], health: .danger, conversation: nil)
            }
            let clear = once
                ? "一次性的已经停用，不会再自己跑；点「现在跑一次」跑成了，这个标记就去掉。"
                : "之后照常跑，再没跑成只记在下面的运行记录里：不重试、不叫 Agent 修、不再来找你。跑成一次、你改了这条任务，或者点「现在跑一次」跑成了，这个标记就去掉。"
            return Notice(title: "需要处理", lines: [a.why, "\(when(a.since, now: now, calendar: calendar)) 汇报过。" + clear], health: .danger,
                          conversation: a.conversation.flatMap { conversationExists($0) ? $0 : nil })
        }
        guard let r = s.recovery else { return nil }
        let failed = r.failures.map { "\(when($0.at, now: now, calendar: calendar)) \($0.reason)那次没跑成 · \(TaskStore.clip($0.line, 120))" }
        let waiting = !autoRun ? "后台自动运行关着，先不补。" : queued ? "排着队，轮到就跑。" : nil
        switch r.step {
        case .retry:
            let next: String
            if let w = waiting { next = w } else if let at = r.retryAt, at > now {
                next = "\(when(at, now: now, calendar: calendar)) 自动重试一次；重试也没成，就叫 Agent 查原因、修好再做一遍。"
            } else {
                next = "到点了，后台整理正在跑，等它做完就重试。"
            }
            return Notice(title: "没跑成，过会儿重试", lines: failed + [next], health: .warn, conversation: nil)
        case .repair:
            let next = waiting ?? "排着让 Agent 查原因、修好再做一遍（后台整理在跑就等它做完）；修不好会把情况收在右上角告诉你。"
            return Notice(title: "重试也没成，等 Agent 修", lines: failed + [next], health: .warn, conversation: nil)
        }
    }

    /// 建任务时记下的说明（原话里「这个」「这里」指的是什么）；没有为 nil
    static func noteText(_ d: TaskDefinition) -> String? {
        guard let n = d.context?.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty else { return nil }
        return n
    }

    /// 什么时候、在哪说的：「12月1日 09:12 在「终端」里说的」
    static func origin(_ d: TaskDefinition, now: Date, calendar: Calendar) -> String {
        let at = d.created.timeIntervalSince1970 > 0 ? when(d.created, now: now, calendar: calendar) + " " : ""
        if let app = d.context?.app, !app.isEmpty { return at + "在「\(app)」里说的" }
        return at.isEmpty ? "" : at + "说的"
    }

    /// 允许做到哪一步：标签 + 一句说明（只读档的规矩和 TaskPermission.agentRules 是同一套，这里是给人看的说法）
    static func permission(_ p: TaskPermission) -> (tag: String, detail: String) {
        switch p.level {
        case .readOnly:
            return ("只读", "能看文件、查网页、跑只看不改的命令，要留下的东西只写在它自己的工作目录里；不发消息、不提交、不删东西。要动手的事做到动手之前，等你回来决定。")
        case .granted:
            let what = (p.grant ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let scope = what.isEmpty ? "没有填写具体授权范围" : what
            return ("已授权", scope + (scope.hasSuffix("。") ? "" : "。") + "其余操作按只读处理。")
        }
    }

    /// 筛选标准
    static func filterText(_ p: TaskProbe) -> String {
        guard let f = p.filter?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else { return "不另外筛：探针查到就跑" }
        return "再筛一道：「\(f)」"
    }

    /// 探针的一次检查：什么时候、命中没有、说了什么
    struct ProbeCheck: Equatable {
        enum Result: Equatable { case hit, miss, error }
        let when: String
        let result: Result
        let note: String
        var failed: Bool { result == .error }
    }

    /// 「最近的检查」里的一行：一次检查，或者折起来的一串没命中
    enum CheckRow: Equatable {
        case check(ProbeCheck)
        /// 「之前 N 次都没命中」：since 是这一串里最早那次的时间
        case quietRun(count: Int, since: String)
    }

    /// 最近的检查最多列几行（折起来的那一行也算一行）
    static let checkRowLimit = 12

    /// 最近的检查（checks 新的在前，TaskStore.checks 给）：一串连着没命中的，留最新那次，后面两次以上的折成「之前 N 次都没命中」——
    /// 没命中的说法多半一样（「没有新的」），一条条列只会把命中、出错的那几次挤出去。
    /// 还没有检查记录、但运行状态里有最近一次的（记录没写进去），拿那一次顶上
    static func checkRows(_ checks: [TaskProbeCheck], state s: TaskState, now: Date, calendar: Calendar, limit: Int = checkRowLimit) -> [CheckRow] {
        guard !checks.isEmpty else {
            guard let last = s.lastProbe else { return [] }
            let failed = s.probeErrors > 0   // 成功一次就清零：还大于 0 说明最近这次是错的
            let note = oneLine(s.lastProbeNote ?? "")
            return [.check(ProbeCheck(when: ago(last, now: now, calendar: calendar), result: failed ? .error : .miss,
                                      note: note.isEmpty ? (failed ? "出错了，没说原因" : "没说什么") : TaskStore.clip(note, 160)))]
        }
        var rows: [CheckRow] = []
        var i = 0
        while i < checks.count, rows.count < limit {
            rows.append(.check(probeCheck(checks[i], now: now, calendar: calendar)))
            if checks[i].result == .miss {
                var j = i + 1
                while j < checks.count, checks[j].result == .miss { j += 1 }
                if j - i - 1 >= 2 {
                    rows.append(.quietRun(count: j - i - 1, since: ago(checks[j - 1].at, now: now, calendar: calendar)))
                    i = j
                    continue
                }
            }
            i += 1
        }
        return Array(rows.prefix(limit))
    }

    /// 一次检查的那句话：命中的写几条、探针说的、筛选的结果；没命中的写探针说的；出错的写原因
    static func probeCheck(_ c: TaskProbeCheck, now: Date, calendar: Calendar) -> ProbeCheck {
        let when = ago(c.at, now: now, calendar: calendar)
        let note = oneLine(c.note ?? "")
        switch c.result {
        case .miss:
            return ProbeCheck(when: when, result: .miss, note: note.isEmpty ? "没有新的" : TaskStore.clip(note, 160))
        case .error:
            return ProbeCheck(when: when, result: .error, note: note.isEmpty ? "出错了，没说原因" : TaskStore.clip(note, 160))
        case .hit:
            var s = c.items > 0 ? "命中 \(c.items) 条" : "命中"
            if !note.isEmpty { s += "：" + TaskStore.clip(note, 120) }
            switch c.filter {
            case .passed?: s += c.items > 0 ? " · 筛完留下 \(c.kept ?? c.items) 条" : " · 过了筛选"
            case .rejected?: s += " · 筛选没过，不处理"
            case .failed?: s += " · 没筛成，全交下去了" + (c.filterError.map { "（\(TaskStore.clip(oneLine($0), 40))）" } ?? "")
            case nil: break
            }
            return ProbeCheck(when: when, result: .hit, note: s)
        }
    }

    /// 折起来的那一行：「之前 23 次都没命中 · 今天 08:10 起」
    static func quietRunText(count: Int, since: String) -> String { "之前 \(count) 次都没命中 · \(since) 起" }

    private static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// 连续出错的那一句（没出错为 nil）：两次以上标红，一次标琥珀
    static func probeStreak(_ s: TaskState) -> (text: String, health: Health)? {
        guard s.probeErrors > 0 else { return nil }
        return s.probeErrors >= probeAlarm ? ("连续出错 \(s.probeErrors) 次", .danger) : ("最近一次出错了", .warn)
    }

    /// 还没查过时那一句
    static func probeEmptyText(enabled: Bool, autoRun: Bool) -> String {
        if !enabled { return "还没查过；停用着，探针不查" }
        if !autoRun { return "还没查过；后台自动运行关着，探针先不查" }
        return "还没查过，查了会出现在这里"
    }

    struct RunRow: Equatable {
        /// 有结果的（两行、能点开那次对话）· 没有新情况的（一行轻的、不能点）· 没跑成的（标出来，带最后的报错）
        enum Kind: Equatable { case result, nothing, failed }
        let kind: Kind
        let summary: String
        /// 今天 09:00 · 定时 · 12 秒（带标签的不再写原因）
        let meta: String
        /// 没跑成的：最后的报错（摘要里已经写了的不再重复）
        let error: String?
        /// 这一次存下、现在还在的对话：只有放回过右上角的运行才有，有的才能点开
        let conversation: UUID?
        /// TapKite 自己补救的那几轮（重试、修任务、修探针）：行上带个标签，和到点、命中的一眼分得开
        var tag: String? = nil
        var ok: Bool { kind != .failed }
        var hasResult: Bool { conversation != nil }
    }

    /// 带标签的原因
    static let taggedReasons: Set<String> = ["重试", "修任务", "修探针"]

    /// conversationExists：对话记录还在不在（删掉了的当成没有，不给点）
    static func runRow(_ r: TaskRunRecord, now: Date, calendar: Calendar, conversationExists: (UUID) -> Bool = { _ in true }) -> RunRow {
        let summary = r.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = taggedReasons.contains(r.reason) ? r.reason : nil
        // 中断的那行记的是 0 秒（没跑完就退出了，不知道跑了多久）：不写耗时。带标签的原因已经在标签上，不再写一遍
        let meta = [when(r.started, now: now, calendar: calendar), tag == nil ? r.reason : nil, r.duration > 0 ? duration(r.duration) : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let kind: RunRow.Kind
        switch r.outcome {
        case .result: kind = .result
        case .nothing: kind = .nothing
        case .failed: kind = .failed
        }
        let err = r.error.map(oneLine).flatMap { $0.isEmpty || summary.contains($0) ? nil : TaskStore.clip($0, 200) }
        return RunRow(kind: kind, summary: summary.isEmpty ? (kind == .failed ? "没成" : "成了") : summary, meta: meta,
                      error: kind == .failed ? err : nil, conversation: r.conversation.flatMap { conversationExists($0) ? $0 : nil }, tag: tag)
    }

    // MARK: 内置：后台整理记忆

    /// 后台整理的状态（设置窗口从 Settings 和 MemoryDream 取了交进来）
    struct Dream: Equatable {
        var enabled = true
        var hour = 4
        var keepHistory = true
        var running = false
        var lastRun: Date?
    }

    /// 后台整理要空闲多久才开始：和 MemoryDream.tick 里写死的 600 秒一致
    static let dreamIdleMinutes = 10

    struct Builtin: Equatable {
        let title: String
        let subtitle: String
        let health: Health
        /// 悬停时的完整说法
        let help: String
    }

    static func dreamRow(_ d: Dream, now: Date, calendar: Calendar) -> Builtin {
        let last = d.lastRun.map { "上次 " + when($0, now: now, calendar: calendar) } ?? "还没整理过"
        let title = "后台整理记忆"
        if !d.enabled || !d.keepHistory {
            let status = d.enabled ? ReportScheduleCopy.paused : ReportScheduleCopy.disabled + " · " + last
            let reason = d.enabled ? ReportScheduleCopy.paused + "。" + ReportScheduleCopy.resume : ReportScheduleCopy.disabled + "。"
            return Builtin(title: title, subtitle: d.running ? "正在整理…" : status, health: d.running ? .running : .off,
                           help: reason + ReportScheduleCopy.manual + "点击前往记忆页。")
        }
        let rule = TaskTrigger.dailyIdle(afterHour: d.hour, idleMinutes: dreamIdleMinutes)
        let help = rule.summary(calendar: calendar) + "且无对话或任务运行时整理记忆和日报。" + ReportScheduleCopy.catchUp + "点击前往记忆页。"
        if d.running { return Builtin(title: title, subtitle: "正在整理…", health: .running, help: help) }
        return Builtin(title: title, subtitle: triggerShort(rule, now: now, calendar: calendar) + " · " + last, health: .ok, help: help)
    }

    // MARK: 时间的说法

    /// 今天 09:00 / 明天 09:00 / 后天 / 昨天，再远写日期，不是今年的带年份
    static func when(_ d: Date, now: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
        switch days {
        case 0: return "今天 " + hm
        case 1: return "明天 " + hm
        case 2: return "后天 " + hm
        case -1: return "昨天 " + hm
        default:
            let md = "\(c.month ?? 0)月\(c.day ?? 0)日 " + hm
            return c.year == calendar.component(.year, from: now) ? md : "\(c.year ?? 0)年" + md
        }
    }

    /// 刚刚 / 3 分钟前，一小时以上照 when
    static func ago(_ d: Date, now: Date, calendar: Calendar) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(Int(s / 60)) 分钟前" }
        return when(d, now: now, calendar: calendar)
    }

    /// 12 秒 / 3 分 5 秒 / 1 小时 2 分
    static func duration(_ seconds: TimeInterval) -> String {
        let n = max(0, Int(seconds.rounded()))
        if n < 60 { return "\(n) 秒" }
        if n < 3600 { return n % 60 == 0 ? "\(n / 60) 分钟" : "\(n / 60) 分 \(n % 60) 秒" }
        let m = (n % 3600) / 60
        return m == 0 ? "\(n / 3600) 小时" : "\(n / 3600) 小时 \(m) 分"
    }

    /// 柱状图左下角的日期（M/d）
    static func dayLabel(daysAgo: Int, now: Date, calendar: Calendar) -> String {
        let d = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }
}
