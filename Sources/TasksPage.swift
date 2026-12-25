// TasksPage.swift — 设置 · 自动任务：我让它盯着哪些事、定了哪些点；它每次跑得怎么样；现在有没有在跑；哪条没跑顺、要我处理
//
// 数据全从 TaskStore（定义、运行状态；运行记录、探针检查按任务取，顶部统计用它的 runStats）和 TaskScheduler（正在跑的、排着的）来，界面不另存一份。
// 「从这些数据算出要显示什么」都在 TasksDisplay 里，是纯函数（TasksPageTests 直接测）；下面的视图拆成小块，只管摆。
// 这一页不碰 SettingsModel、Coordinator：要跳的页、要打开的对话、后台整理的状态由设置窗口传进来（TasksPageHost），
// 测试和离屏渲染只编任务那几层加设计系统就够。
// 由现有 AI 会话创建，支持语音或打字。这里只提供指引，不私自添加任务。
import SwiftUI

// MARK: - 要显示什么（纯函数）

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

extension TasksDisplay.Health {
    var tone: DS.Tone {
        switch self {
        case .ok: return .ok
        case .warn: return .warn
        case .danger: return .danger
        case .running: return .accent
        case .off: return .neutral
        }
    }
}

// MARK: - 页面

/// 要跳的页、要打开的对话：设置窗口给（这一页自己不认识 SettingsModel、Coordinator）
struct TasksPageActions {
    /// 点内置的「后台整理记忆」
    var openMemory: () -> Void = {}
    /// 打开那次运行存下的对话（放回屏幕上，和菜单栏「最近对话」一样）
    var openConversation: (UUID) -> Void = { _ in }
    /// 在对话记录页里看那次的对话
    var showConversation: (UUID) -> Void = { _ in }
    /// 对话记录还在不在（删掉了、当时没开记录的不给点）
    var conversationExists: (UUID) -> Bool = { _ in true }
    /// 只根据具体运行记录里的 UUID 读取正文。
    var conversation: (UUID) -> ConversationRecord? = { _ in nil }
    /// 进入现有的 AI 打字面板，不自动提交。
    var startTextTask: (() -> Void)? = nil
    var unsupportedService: String?
    var openService: (() -> Void)?
}

/// 全局搜索只指定详情页。任务可能在搜索期间被移除，显示时仍以当前清单为准。
final class TasksPageNavigator: ObservableObject {
    static let shared = TasksPageNavigator()
    @Published var target: UUID?
}

/// 标题和计划打开单个任务；结果和开关各自独立。总开关、统计和内置任务在「任务设置」中。
struct TasksPage: View {
    @ObservedObject var store: TaskStore
    @ObservedObject var scheduler: TaskScheduler
    @Binding var autoRun: Bool
    var dream: TasksDisplay.Dream
    var actions: TasksPageActions

    @ObservedObject private var navigator = TasksPageNavigator.shared
    @State private var selection: UUID?
    @State private var missingTask = false
    @State private var order: [UUID]
    @State private var expanded: Set<UUID>
    @State private var showingSettings = false
    @State private var showingCreation = false
    @State private var stats = TaskRunStats()
    @State private var latest: [UUID: TaskRunRecord] = [:]
    @State private var runs: [TaskRunRecord] = []
    @State private var checks: [TaskProbeCheck] = []
    @State private var pendingDelete: TapKiteTask?
    @State private var removalError: (task: TapKiteTask?, issue: TaskRemovalFailure)?

    static let recentRuns = 8

    init(store: TaskStore = .shared, scheduler: TaskScheduler = .shared, autoRun: Binding<Bool>, dream: TasksDisplay.Dream,
         actions: TasksPageActions = TasksPageActions(), selection: UUID? = nil, expanded: Set<UUID> = []) {
        self.store = store
        self.scheduler = scheduler
        self._autoRun = autoRun
        self.dream = dream
        self.actions = actions
        self._selection = State(initialValue: selection)
        self._expanded = State(initialValue: expanded)
        self._order = State(initialValue: TasksDisplay.groups(store.tasks).flatMap { $0.tasks.map(\.id) })
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .frame(height: 36).padding(.top, DS.Workspace.top).padding(.bottom, DS.Workspace.headerGap)
                    serviceNotice
                    if let removalError { removalNotice(removalError.task, issue: removalError.issue) }
                    content(now: store.clock.now(), calendar: store.clock.calendar)
                }
                .padding(.horizontal, DS.Workspace.inset(geo.size.width))
                .padding(.bottom, 18)
            }
        }
        .foregroundStyle(DS.Workspace.ink)
        .background(DS.Workspace.paper)
        .frame(minWidth: 0, idealWidth: 858, maxWidth: .infinity, minHeight: 0, idealHeight: 680, maxHeight: .infinity, alignment: .top)
        .onAppear {
            reloadRecords()
            if let issue = store.removalIssue { removalError = (nil, issue) }
        }
        .onChange(of: store.tasks.map(\.id)) { _, ids in
            // 原地暂停和恢复不会跳走，只有任务增删时才重排。
            order = TasksDisplay.groups(store.tasks).flatMap { $0.tasks.map(\.id) }
            expanded.formIntersection(ids)
            if let selection, !ids.contains(selection) { self.selection = nil }
            reloadRecords()
        }
        .onChange(of: store.recordsVersion) { _, _ in reloadRecords() }
        .onChange(of: navigator.target, initial: true) { _, id in
            guard let id else { return }
            navigator.target = nil
            guard store.task(id) != nil else { missingTask = true; return }
            showingSettings = false
            selection = id
        }
        .alert("这条任务已不在清单中", isPresented: $missingTask) { Button("知道了") {} }
        .onChange(of: selection) { _, _ in reloadDetail() }
        .onChange(of: showingSettings) { _, visible in if visible { stats = store.runStats(days: 7) } }
        .confirmationDialog(pendingDelete.map { "将「\(TaskStore.clip($0.def.utterance, 24))」移到废纸篓？" } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { task in
            Button("移到废纸篓", role: .destructive) { delete(task) }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("移除后任务不再运行。任务目录中的运行记录、检查记录、探针脚本和其他文件会一起移到废纸篓。已保存的结果对话仍保留在「记录」中。")
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            WorkspaceHeading("自动任务")
            Spacer(minLength: 0)
            if selection != nil || showingSettings {
                Button {
                    selection = nil
                    showingSettings = false
                } label: {
                    Label("返回任务列表", systemImage: "chevron.left")
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("tasks.back")
            } else {
                Button {
                    if let start = actions.startTextTask { start() }
                    else { showingCreation = true }
                } label: {
                    Label("新建任务", systemImage: "plus").frame(minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityIdentifier("tasks.create")
                .popover(isPresented: $showingCreation, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("请 AI 新建任务").font(DS.Workspace.section)
                        Text("直接打字，告诉 AI 什么时候做、要做什么，无需麦克风。").font(DS.Workspace.body)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(TasksDisplay.emptyDetail).font(DS.Workspace.body)
                            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(DS.Workspace.ink)
                    .frame(width: 320, alignment: .leading).padding(20)
                }
                Button { showingSettings = true } label: {
                    Label("任务设置", systemImage: "slider.horizontal.3").frame(minHeight: 36).contentShape(Rectangle())
                }
                .help("允许在后台自动运行、近 7 天统计和内置任务")
                .accessibilityIdentifier("tasks.settings")
            }
        }
        .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
    }

    @ViewBuilder private func content(now: Date, calendar: Calendar) -> some View {
        if showingSettings {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("任务设置").font(DS.Workspace.section)
                    TasksOverview(overview: TasksDisplay.overview(tasks: store.tasks, stats: stats),
                                  statusLine: TasksDisplay.statusLine(autoRun: autoRun, tasks: store.tasks, now: now, calendar: calendar),
                                  startLabel: TasksDisplay.dayLabel(daysAgo: 6, now: now, calendar: calendar),
                                  autoRun: $autoRun)
                    Button(action: actions.openMemory) {
                        TaskBuiltinRow(builtin: TasksDisplay.dreamRow(dream, now: now, calendar: calendar), showTag: true)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let id = selection, let task = store.task(id) {
            detail(task, now: now, calendar: calendar)
        } else {
            if !autoRun {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle")
                    Text("已暂停后台自动运行").font(DS.Workspace.body)
                    Spacer()
                    Button("恢复自动运行") { autoRun = true }.buttonStyle(.dsSecondary)
                }
                .foregroundStyle(DS.Workspace.accent)
                .padding(12).background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 12)
            }
            if scheduler.current != nil || !scheduler.queue.isEmpty {
                activityBar.padding(.bottom, 12)
            }
            ScrollView {
                if TasksDisplay.isEmpty(store.tasks) {
                    Text("试着用 AI 手势说「每周五下午四点整理本周进展」。")
                        .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 22)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(order, id: \.self) { id in
                            if let task = store.task(id) {
                                card(task, now: now, calendar: calendar)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 服务提示不替代任务开关。条件脚本、后台 AI 和任务计划各有自己的运行条件。
    @ViewBuilder private var serviceNotice: some View {
        if let open = actions.openService, actions.unsupportedService != nil ||
            store.tasks.contains(where: { $0.state.attention?.needsService == true }) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
                    .accessibilityHidden(true)
                if let service = actions.unsupportedService {
                    Text("\(service) 不支持后台 AI 任务与自动整理。条件检查仍按原设置运行。")
                } else {
                    Text("有任务上次未能启动 AI。可先检查服务，再从任务详情重试。")
                }
                Spacer(minLength: 0)
                Button(actions.unsupportedService == nil ? "检查 AI 服务" : "切换 AI 服务", action: open)
                    .buttonStyle(.dsSecondary).fixedSize()
                    .accessibilityIdentifier("tasks.service")
            }
            .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
            .padding(.bottom, 14)
        }
    }

    private func card(_ task: TapKiteTask, now: Date, calendar: Calendar) -> some View {
        let id = task.id
        let row = TasksDisplay.cardSubtitle(task, now: now, calendar: calendar, running: isRunning(id),
                                            queued: isQueued(id), autoRun: autoRun)
        let status = TasksDisplay.status(task, running: isRunning(id))
        let result = TasksDisplay.lastResult(task, latest: latest[id], conversation: actions.conversation)
        return TaskListRow(task: task, subtitle: row, status: status, result: result, expanded: expanded.contains(id),
                           now: now, calendar: calendar, onDetail: { selection = id }, onToggle: { setEnabled(id, $0) },
                           onDisclose: {
                               if !expanded.insert(id).inserted { expanded.remove(id) }
                           }, onOpen: { conversation in
                               guard actions.conversation(conversation)?.id == conversation else { return }
                               actions.openConversation(conversation)
                           })
            .contextMenu {
                Button("详情和运行记录") { selection = id }
                Button("现在跑一次") { scheduler.runNow(id) }.disabled(isRunning(id) || isQueued(id))
                Button(task.def.enabled ? "暂停" : "恢复") { setEnabled(id, !task.def.enabled) }
                Divider()
                Button("移到废纸篓…", role: .destructive) { confirmRemoval(task) }
            }
    }

    private var activityBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let a = TasksDisplay.activity(current: scheduler.current, queue: scheduler.queue, tasks: store.tasks, now: store.clock.now()) {
                TaskActivityBar(activity: a, onStop: scheduler.current == nil ? nil : { scheduler.cancelCurrent() }) {
                    if let id = a.runningID, store.task(id) != nil { selection = id }
                }
            }
        }
    }

    private func detail(_ task: TapKiteTask, now: Date, calendar: Calendar) -> some View {
        let id = task.id
        let mine = runs.filter { $0.taskID == id }
        return TaskDetailView(task: task, now: now, calendar: calendar, autoRun: autoRun,
                              runs: Array(mine.prefix(Self.recentRuns)), totalRuns: mine.count,
                              checks: checks.filter { $0.taskID == id },
                              isRunning: isRunning(id), isQueued: isQueued(id),
                              loadScript: { [store] in Self.readScript(store, task) },
                              conversationExists: actions.conversationExists,
                              onRunNow: { scheduler.runNow(id) },
                              onStop: { scheduler.cancelCurrent() },
                              onSetEnabled: { setEnabled(id, $0) },
                              onSetThread: { t in store.edit(id, by: .user) { $0.thread = t } },
                              onSetBusy: { b in store.edit(id, by: .user) { $0.busy = b } },
                              onDelete: { confirmRemoval(task) },
                              onOpenConversation: actions.openConversation,
                              onShowConversation: actions.showConversation)
            .id(id)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func isRunning(_ id: UUID) -> Bool { scheduler.current?.taskID == id }
    private func isQueued(_ id: UUID) -> Bool { scheduler.queue.contains { $0.taskID == id } }

    private func setEnabled(_ id: UUID, _ on: Bool) {
        store.setEnabled(id, on, by: .user)
        if !on { scheduler.dequeue(id) }
    }

    private func confirmRemoval(_ task: TapKiteTask) {
        guard !isRunning(task.id), task.state.runningSince == nil else {
            removalError = (task, .running)
            return
        }
        pendingDelete = task
    }

    private func delete(_ task: TapKiteTask) {
        switch store.remove(task.id, by: .user, expected: task.def) {
        case .success:
            scheduler.dequeue(task.id)
            removalError = nil
            if selection == task.id { selection = nil }
        case .failure(let issue):
            removalError = (task, issue)
        }
    }

    private func removalNotice(_ task: TapKiteTask?, issue: TaskRemovalFailure) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
            Text((task.map { "未移除「\(TaskStore.clip($0.def.utterance, 14))」。" } ?? "") + issue.localizedDescription)
                .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let url = store.removalLocation(task?.id) {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if let task, let current = store.task(task.id), current.state.runningSince == nil {
                Button("重试…") { confirmRemoval(current) }
            }
            Button { removalError = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 12)
    }

    private func reloadRecords() {
        latest = Dictionary(uniqueKeysWithValues: store.tasks.compactMap { task in
            store.runs(for: task.id, limit: 1).first.map { (task.id, $0) }
        })
        if showingSettings { stats = store.runStats(days: 7) }
        reloadDetail()
    }

    private func reloadDetail() {
        guard let id = selection, let task = store.task(id) else { runs = []; checks = []; return }
        runs = store.runs(for: id, limit: store.runCap)
        checks = task.def.trigger.probe != nil ? store.checks(for: id, limit: store.checkCap) : []
    }

    static func readScript(_ store: TaskStore, _ t: TapKiteTask) -> String? {
        guard let p = t.def.trigger.probe else { return nil }
        guard let url = store.scriptURL(t) else { return "（探针路径不在任务目录里：\(p.script)）" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "（探针脚本不在了：\(p.script)）"
    }
}

// MARK: - 小块

/// 顶部：任务构成（环形图）· 近 7 天运行（柱状图）· 做成率、没跑顺的条数和总开关
struct TasksOverview: View {
    let overview: TasksDisplay.Overview
    let statusLine: String
    let startLabel: String
    @Binding var autoRun: Bool

    /// 比这窄时柱状图剩不到 200：任务卡只留环形图（各组几条，左栏组标题上也写着）
    static let compactBelow: CGFloat = 656

    var body: some View {
        GeometryReader { geo in
            cards(compact: geo.size.width < Self.compactBelow)
        }
        .frame(height: 158)
    }

    private func cards(compact: Bool) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            DSChartCard(title: "任务") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: [("定时", overview.timed, .accent), ("条件", overview.condition, .info)], centerLabel: "条启用", lineWidth: 10)
                        .frame(width: 76, height: 76)
                    if !compact {
                        DSLegend(items: [("定时", overview.timed, .accent), ("条件", overview.condition, .info), ("已停用", overview.disabled, .neutral)])
                    }
                }
            }
            .frame(width: compact ? 112 : 236)
            .dsAppear(0)

            DSChartCard(title: "近 7 天运行", trailing: TasksDisplay.runsTrailing(overview)) {
                DSBarChart(values: overview.daily, startLabel: startLabel, height: 74)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)

            VStack(alignment: .leading, spacing: DS.Space.m) {
                HStack(alignment: .top, spacing: DS.Space.l) {
                    rate
                    // 口径本该是「上次有结果、你还没看」，底座还没记看没看过，先数没跑顺的（上次没成、探针出错）
                    DSStat(value: overview.attention, label: "没跑顺", tone: .warn)
                        .help("需要处理的、没跑成正在补救的、上次没成的、探针出错的条数")
                }
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    DSStatusDot(tone: autoRun ? .ok : .neutral)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                    Text(statusLine).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .animation(DS.Motion.quick, value: statusLine)
                }
                Spacer(minLength: 0)
                HStack(spacing: DS.Space.xs) {
                    Text("允许在后台自动运行").font(DS.Font.caption).foregroundStyle(DS.Color.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Toggle("允许在后台自动运行", isOn: $autoRun).toggleStyle(.switch).labelsHidden().controlSize(.mini).tint(DS.Color.accent)
                }
                .help("关掉后到点不跑、条件满足也不跑，探针也不查；「现在跑一次」照样能用")
            }
            .frame(width: 196)
            .frame(maxHeight: .infinity, alignment: .top)
            .dsSurface(padding: DS.Space.l)
            .dsAppear(2)
        }
    }

    /// 做成率：没跑过写「–」，不写 0%
    private var rate: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                if let r = overview.okRate {
                    Text("\(r)").font(DS.Font.number()).foregroundStyle(r >= 90 ? DS.Color.ok : DS.Color.text)
                        .contentTransition(.numericText(value: Double(r)))
                        .animation(DS.Motion.gentle, value: r)
                    Text("%").font(DS.Font.captionStrong).foregroundStyle(DS.Color.text2)
                } else {
                    Text("–").font(DS.Font.number()).foregroundStyle(DS.Color.text3)
                }
            }
            Text("近 7 天做成").font(DS.Font.caption).foregroundStyle(DS.Color.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 只在运行或排队时出现。查看正在运行的任务与停止本次运行分别处理。
struct TaskActivityBar: View {
    let activity: TasksDisplay.Activity
    /// nil = 只是排着、没在跑，不给停
    var onStop: (() -> Void)?
    var onSelect: () -> Void = {}

    var body: some View {
        HStack(spacing: DS.Space.s) {
            DSStatusDot(tone: .accent, pulsing: activity.runningID != nil)
            Button(action: onSelect) {
                Text(activity.title).font(DS.Workspace.control).foregroundStyle(DS.Workspace.ink).lineLimit(1)
            }
            .buttonStyle(.plain).disabled(activity.runningID == nil)
            Text(activity.detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Space.s)
            if let onStop {
                Button(action: onStop) { Label("停下", systemImage: "stop.fill") }
                    .buttonStyle(.dsSecondary)
                    .help("停下这一次（排着的不动；停下的不放回右上角）")
            }
        }
        .padding(.leading, DS.Space.m).padding(.trailing, DS.Space.xs + 2).padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(DS.Color.accentSoft))
    }
}

/// 三个互不嵌套的原生控件，点击开关不会同时打开详情或改变结果的展开状态。
private struct TaskListRow: View {
    let task: TapKiteTask
    let subtitle: String
    let status: TasksDisplay.Status
    let result: TasksDisplay.LastResult?
    let expanded: Bool
    let now: Date
    let calendar: Calendar
    let onDetail: () -> Void
    let onToggle: (Bool) -> Void
    let onDisclose: () -> Void
    let onOpen: (UUID) -> Void

    private var title: String { task.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var statusColor: Color {
        switch status.health {
        case .danger: return DS.Color.danger
        case .warn, .running: return DS.Workspace.accent
        case .off: return DS.Workspace.muted
        case .ok: return DS.Workspace.secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Workspace.rowGap) {
                Button(action: onDetail) {
                    HStack(spacing: DS.Workspace.rowGap) {
                        Image(systemName: task.def.trigger.isTimed ? "calendar" : "scope")
                            .font(.system(size: 14))
                            .foregroundStyle(DS.Workspace.accent)
                            .frame(width: DS.Workspace.icon).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(verbatim: title).font(DS.Workspace.section).tracking(0.4)
                                    .foregroundStyle(DS.Workspace.ink)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DS.Workspace.secondary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 24, alignment: .leading)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: subtitle).font(.system(size: 14)).monospacedDigit()
                                    .foregroundStyle(statusColor)
                                let readOnly = task.def.permission.level == .readOnly
                                Text(readOnly ? "只读" : "已授权")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(readOnly ? DS.Workspace.secondary : DS.Workspace.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background((readOnly ? DS.Workspace.muted : DS.Workspace.accent).opacity(0.10),
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                                    .help(TasksDisplay.permission(task.def.permission).detail)
                            }
                            .frame(minHeight: 23, alignment: .leading)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .help("查看任务详情和运行记录")
                .accessibilityHint("查看任务详情和运行记录")
                .accessibilityIdentifier("task.detail.\(task.id)")
                if status.needsReview {
                    Button(action: onDetail) {
                        HStack(spacing: 5) {
                            Text("查看原因").font(DS.Workspace.control)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                                .frame(width: 14).accessibilityHidden(true)
                        }
                        .foregroundStyle(DS.Workspace.accent)
                        .padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                    }
                    .fixedSize()
                    .accessibilityLabel("\(title)，查看原因")
                    .accessibilityIdentifier("task.issue.\(task.id)")
                }
                if result != nil {
                    Button(action: onDisclose) {
                        HStack(spacing: 5) {
                            Text("上次结果").font(DS.Workspace.control)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium)).frame(width: 14)
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(DS.Workspace.accent)
                        .padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                    }
                    .fixedSize()
                    .accessibilityLabel("\(title)，上次结果")
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityIdentifier("task.result.\(task.id)")
                }
                Toggle(title, isOn: Binding(get: { task.def.enabled }, set: onToggle))
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
                    // 轨道右边与结果正文齐，额外的四点只扩大点击区域。
                    .fixedSize().padding(.leading, 8).padding(.trailing, -4)
                    .help(task.def.enabled ? "暂停此任务" : "恢复此任务")
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("task.enabled.\(task.id)")
            }
            .padding(.vertical, 16)
            if let result, expanded {
                TaskResultView(result: result, date: TasksDisplay.resultTime(result.started, now: now, calendar: calendar),
                               onOpen: { onOpen(result.conversation) })
                    .padding(.leading, DS.Workspace.icon + DS.Workspace.rowGap)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Workspace.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DS.Workspace.line).allowsHitTesting(false))
    }
}

private struct TaskResultView: View {
    let result: TasksDisplay.LastResult
    let date: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(DS.Workspace.line).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: result.title).font(.system(size: 17, weight: .semibold)).tracking(0.4)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(date).font(.system(size: 14)).monospacedDigit().foregroundStyle(DS.Workspace.secondary).fixedSize()
            }
            .frame(minHeight: 25).padding(.top, 17).padding(.bottom, 15)
            Group {
                if let columns = result.columns {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                        ForEach(columns.indices, id: \.self) { i in
                            GridRow(alignment: .firstTextBaseline) {
                                Text(verbatim: columns[i].0).monospacedDigit().foregroundStyle(DS.Workspace.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(verbatim: columns[i].1).frame(minHeight: 22)
                            }
                        }
                    }
                } else {
                    Text(verbatim: result.text).lineSpacing(5)
                }
            }
            .textSelection(.enabled)
            .font(DS.Workspace.body)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 18).padding(.horizontal, 20)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))
            Button(action: onOpen) {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left").accessibilityHidden(true)
                    Text("打开原对话")
                    Image(systemName: "chevron.right").font(.system(size: 10)).accessibilityHidden(true)
                }
                .font(DS.Workspace.control)
                .foregroundStyle(DS.Workspace.accent)
                .frame(height: 33).contentShape(Rectangle())
            }
            .padding(.top, 8)
            .accessibilityIdentifier("task.open.\(result.conversation)")
        }
        .padding(.bottom, 14)
    }
}

/// 内置的那一行（后台整理记忆）：只读，点了去记忆页
struct TaskBuiltinRow: View {
    let builtin: TasksDisplay.Builtin
    /// 列表里组标题已经写了「内置」，空状态里没有组标题，自己带一个标签
    var showTag = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "moon.stars").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(builtin.health == .off ? DS.Color.text3 : builtin.health.tone.color).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.xs) {
                    Text(builtin.title).font(DS.Font.body).foregroundStyle(DS.Color.text).lineLimit(1)
                    if showTag { DSTag(text: "内置") }
                }
                Text(builtin.subtitle).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Color.text3)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 7)
        .dsHoverRow()
        .help(builtin.help)
    }
}

/// 右栏：那句话和上下文、什么时候跑、允许做到哪一步、探针（条件任务）、最近几次；底下一排操作
struct TaskDetailView: View {
    let task: TapKiteTask
    let now: Date
    let calendar: Calendar
    let autoRun: Bool
    /// 这条最近几次（新的在前）
    let runs: [TaskRunRecord]
    let totalRuns: Int
    /// 条件任务最近的探针检查（新的在前；不是条件任务的是空的）
    var checks: [TaskProbeCheck] = []
    let isRunning: Bool
    let isQueued: Bool
    var loadScript: () -> String? = { nil }
    var conversationExists: (UUID) -> Bool = { _ in true }
    var onRunNow: () -> Void = {}
    var onStop: () -> Void = {}
    var onSetEnabled: (Bool) -> Void = { _ in }
    var onSetThread: (TaskThread) -> Void = { _ in }
    var onSetBusy: (TaskBusy) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onOpenConversation: (UUID) -> Void = { _ in }
    var onShowConversation: (UUID) -> Void = { _ in }

    /// 探针脚本：出现时读一次，探针改了或又查了一次再读（不在 body 里读文件）
    @State private var script: String?

    private var status: TasksDisplay.Status { TasksDisplay.status(task, running: isRunning) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    header
                    if let n = TasksDisplay.notice(task, now: now, calendar: calendar, autoRun: autoRun, queued: isQueued, conversationExists: conversationExists) {
                        TaskNoticeBox(notice: n, onOpen: n.conversation.map { id in { onOpenConversation(id) } })
                    }
                    when
                    permission
                    thread
                    if let p = task.def.trigger.probe {
                        probe(p)
                        checkList
                    }
                    recent
                }
                .padding(DS.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            actions
                .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.m)
        }
        .onAppear { script = loadScript() }
        .onChange(of: task.def.trigger) { _, _ in script = loadScript() }
        .onChange(of: task.state.lastProbe) { _, _ in script = loadScript() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                DSTag(text: task.def.trigger.isTimed ? "定时" : "条件", tone: task.def.trigger.isTimed ? .accent : .info)
                if isRunning || (status.health == .danger && task.state.attention == nil) || (status.health == .warn && task.state.recovery == nil) {
                    DSStatusDot(tone: status.health.tone, pulsing: status.health == .running)
                    Text(status.label).font(DS.Workspace.caption)
                        .foregroundStyle(status.health == .danger ? DS.Color.danger : DS.Workspace.secondary)
                }
            }
            Text(task.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Workspace.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            let origin = TasksDisplay.origin(task.def, now: now, calendar: calendar)
            if !origin.isEmpty { Text(origin).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted) }
            if let e = task.def.context?.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
                HStack(alignment: .top, spacing: DS.Space.s) {
                    RoundedRectangle(cornerRadius: 1).fill(DS.Color.hairline).frame(width: 2)
                    Text(e).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .help("说这句话时手指按着的地方")
            }
            if let note = TasksDisplay.noteText(task.def) {
                // 到点跑的那一轮看不到当时的屏幕，只靠这一句知道原话里「这个」指什么：写错了在这里一眼看得出
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text("指的是").font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted).fixedSize()
                    Text(note).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .help("建任务时记下的说明：原话里「这个」「这里」指的是什么")
            }
        }
    }

    private var when: some View {
        let s = TasksDisplay.schedule(task, now: now, calendar: calendar, autoRun: autoRun)
        return TaskDetailSection(title: "什么时候跑") {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.main).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink)
                if !s.sub.isEmpty { Text(s.sub).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private var permission: some View {
        let p = TasksDisplay.permission(task.def.permission)
        return TaskDetailSection(title: "允许做到哪一步") {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                DSTag(text: p.tag, tone: task.def.permission.level == .readOnly ? .neutral : .accent)
                Text(p.detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(task.def.permission.level == .readOnly ?
                 "后台任务不使用前台的「完全放行」。TapKite 只能审核服务转交的请求。" :
                 "具体授权范围由任务指令约束。TapKite 只能审核服务转交的请求，不提供独立沙箱。")
                .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 有结果的一轮放进哪份对话：能在这里直接改（别的定义要对 Agent 说、在确认卡上点）
    private var thread: some View {
        TaskDetailSection(title: "结果放在哪") {
            Picker("结果放在哪", selection: Binding(get: { task.def.thread }, set: { if $0 != task.def.thread { onSetThread($0) } })) {
                ForEach(TasksDisplay.threadChoices(task), id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            .accessibilityIdentifier("task-thread")
            Text(TasksDisplay.threadText(task))
                .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if task.def.thread == .origin, let origin = task.def.origin {
                HStack(spacing: 8) {
                    Text("那份对话正在忙时").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    Picker("那份对话正在忙时", selection: Binding(get: { task.def.busy }, set: { if $0 != task.def.busy { onSetBusy($0) } })) {
                        ForEach(TaskBusy.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .accessibilityIdentifier("task-busy")
                }
                if conversationExists(origin) {
                    Button("打开那份对话") { onOpenConversation(origin) }
                        .buttonStyle(.link).font(DS.Workspace.caption)
                        .accessibilityIdentifier("task-origin-open")
                } else {
                    Text("那份对话的记录已经不在了：现在有结果会接在任务自己当天那份对话里。")
                        .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 探针本身：脚本、间隔、筛选标准
    private func probe(_ p: TaskProbe) -> some View {
        TaskDetailSection(title: "探针", trailing: p.script + " · 每" + TaskTrigger.interval(p.interval) + "查一次") {
            TaskProbeScript(text: script ?? "")
            Text(TasksDisplay.filterText(p)).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 探针最近十来次检查：命中的、出错的一条条列，连着没命中的折成一行
    private var checkList: some View {
        let rows = TasksDisplay.checkRows(checks, state: task.state, now: now, calendar: calendar)
        let streak = TasksDisplay.probeStreak(task.state)
        // 最上面这几行是眼下还连着的出错（出错的不折叠，一行一次）
        let currentErrors = streak == nil ? 0 : task.state.probeErrors
        return TaskDetailSection(title: "最近的检查", trailing: checks.count > 1 ? "留最近 \(checks.count) 次" : "") {
            if rows.isEmpty {
                Text(TasksDisplay.probeEmptyText(enabled: task.def.enabled, autoRun: autoRun)).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        switch row {
                        case .check(let c):
                            // 出错的：眼下还连着的那几次跟着连续出错的颜色，早先的标琥珀
                            TaskCheckRow(check: c, tone: Self.tone(c, current: i < currentErrors, streak: streak?.health))
                        case .quietRun(let n, let since):
                            TaskCheckFoldRow(text: TasksDisplay.quietRunText(count: n, since: since))
                        }
                    }
                }
                .padding(.horizontal, -DS.Space.s)   // 行自带的内边距和上面的字对齐
            }
            if let streak {
                Text(streak.text).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(streak.health.tone.color)
            }
        }
    }

    private static func tone(_ c: TasksDisplay.ProbeCheck, current: Bool, streak: TasksDisplay.Health?) -> DS.Tone {
        switch c.result {
        case .hit: return .info
        case .miss: return .ok
        case .error: return current ? (streak ?? .warn).tone : .warn
        }
    }

    /// 最近几次运行：有结果的（存了对话）能点开；「没有新情况」的只是一行轻的记录；没跑成的标出来，带最后的报错
    private var recent: some View {
        TaskDetailSection(title: "运行记录", trailing: totalRuns > 0 ? "共 \(totalRuns) 条记录" : "") {
            if runs.isEmpty {
                Text(task.def.trigger.isTimed ? "还没跑过，到点了会出现在这里" : "还没跑过，探针查到了会出现在这里")
                    .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                        let row = TasksDisplay.runRow(r, now: now, calendar: calendar, conversationExists: conversationExists)
                        if let id = row.conversation {
                            Button { onOpenConversation(id) } label: { TaskRunRowView(row: row) }
                                .buttonStyle(.plain).accessibilityHint("打开这次的对话")
                                .contextMenu {
                                    Button("打开这次的对话") { onOpenConversation(id) }
                                    Button("在对话记录里查看") { onShowConversation(id) }
                                }
                        } else {
                            TaskRunRowView(row: row)
                        }
                    }
                }
                .padding(.horizontal, -DS.Space.s)   // 行自带的内边距和上面的字对齐
            }
        }
    }

    private var actions: some View {
        HStack(spacing: DS.Space.s) {
            if isRunning {
                Button(action: onStop) { Label("停下", systemImage: "stop.fill") }.buttonStyle(.dsSecondary)
            } else {
                Button(action: onRunNow) { Label(isQueued ? "排着队…" : "现在跑一次", systemImage: "play.fill") }
                    .buttonStyle(.dsPrimary)
                    .disabled(isQueued)
                    .help(task.def.enabled ? "不等到点，现在就跑一次" : "停用着也能手动跑一次")
            }
            Button(task.def.enabled ? "停用" : "启用") { onSetEnabled(!task.def.enabled) }.buttonStyle(.dsSecondary)
            Spacer()
            Button("移到废纸篓…", action: onDelete).buttonStyle(.dsDestructive)
        }
    }
}

/// 详情最上面那块：需要处理（红）或者没跑成正在补救（琥珀）。说清为什么、接下来会怎样、怎么解除；汇报的对话还在就能点开
struct TaskNoticeBox: View {
    let notice: TasksDisplay.Notice
    var onOpen: (() -> Void)?

    var body: some View {
        let tone = notice.health.tone
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: notice.health == .danger ? "exclamationmark.octagon.fill" : "arrow.clockwise.circle.fill")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(tone.color)
                Text(notice.title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(tone.color)
                Spacer(minLength: DS.Space.s)
                if let onOpen {
                    Button("查看运行结果", action: onOpen).buttonStyle(.dsSecondary)
                }
            }
            ForEach(Array(notice.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(tone.color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(tone.color.opacity(0.22)))
    }
}

/// 右栏的一节：小标题（右边可带一句）+ 内容
struct TaskDetailSection<Content: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted)
                Spacer(minLength: DS.Space.s)
                if !trailing.isEmpty { Text(trailing).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 探针脚本：等宽、只读、能选中复制；长了上下滚，宽了左右滚（脚本折行就看不懂了）
struct TaskProbeScript: View {
    let text: String
    static let maxHeight: CGFloat = 168

    var body: some View {
        let lines = max(1, text.components(separatedBy: "\n").count)
        ScrollView([.vertical, .horizontal]) {
            Text(text.isEmpty ? " " : text)
                .font(DS.Font.mono).foregroundStyle(DS.Workspace.ink)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize()
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 短脚本不留一大块空白：按行数估高度，封顶
        .frame(height: min(Self.maxHeight, CGFloat(lines) * 16 + DS.Space.m * 2))
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(DS.Color.surface))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(DS.Color.hairline))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
    }
}

/// 一次运行，按 RunRow.Kind 分三种：
/// - 有结果的（到过右上角）：两行，结果摘要在上、时间 · 原因 · 耗时在下；对话记录还在就能点开
/// - 没有新情况的：一行轻的记录，时间在前、摘要淡一级，不能点
/// - 没跑成的：琥珀的叹号，摘要在上，报错和时间在下；放回过右上角的（手动的、修探针的、修任务没修好的汇报）也能点开
/// 重试、修任务、修探针这几轮在时间后面带个标签
struct TaskRunRowView: View {
    let row: TasksDisplay.RunRow

    var body: some View {
        switch row.kind {
        case .result: result
        case .nothing: quiet
        case .failed: failure
        }
    }

    /// 时间 · 耗时，后面跟着标签（有的话）
    private var metaLine: some View {
        HStack(spacing: DS.Space.xs) {
            Text(row.meta).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(1)
            if let tag = row.tag { DSTag(text: tag, tone: tag == "重试" ? .neutral : .info) }
        }
    }

    private var result: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Color.ok)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.summary).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                metaLine
            }
            Spacer(minLength: DS.Space.s)
            openMark
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
        .modifier(RunRowHover(clickable: row.hasResult))
    }

    private var quiet: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Circle().fill(DS.Workspace.muted).frame(width: 5, height: 5)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                .frame(width: 14)
            Text(row.meta).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
            if let tag = row.tag { DSTag(text: tag, tone: tag == "重试" ? .neutral : .info).fixedSize() }
            Text(row.summary).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 4)
        .help("没有新情况，没打扰你：" + row.summary)
    }

    private var failure: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DS.Workspace.accent)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.summary).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let e = row.error {
                    Text(e).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.accent).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                metaLine
            }
            Spacer(minLength: DS.Space.s)
            openMark
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
        .modifier(RunRowHover(clickable: row.hasResult))
    }

    @ViewBuilder private var openMark: some View {
        if row.hasResult {
            Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
        }
    }
}

/// 能点开的行才有悬停底色和提示
private struct RunRowHover: ViewModifier {
    let clickable: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if clickable { content.dsHoverRow().help("打开这次的对话") } else { content }
    }
}

/// 折起来的一串没命中：「之前 23 次都没命中 · 今天 08:10 起」
struct TaskCheckFoldRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "ellipsis").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                .frame(width: 14)
            Text(text).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 3)
    }
}

/// 探针的一次检查：状态点 · 什么时候 · 说了什么
struct TaskCheckRow: View {
    let check: TasksDisplay.ProbeCheck
    var tone: DS.Tone = .ok

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            DSStatusDot(tone: tone)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                .frame(width: 14)
            Text(check.when).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
            Text(check.note).font(DS.Workspace.caption)
                .foregroundStyle(check.failed ? tone.color : DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 4)
    }
}
