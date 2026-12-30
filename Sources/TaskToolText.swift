// TaskToolText.swift — 建任务的工具要写的话：确认卡上那几行、什么时候跑的说法、回给 Agent 的说明，还有试跑过不过的判断。全是纯函数。
import Foundation

/// 探针试跑一次
struct TaskDryRun: Equatable {
    var outcome: TaskProbeOutcome
    var seconds: Double
}

enum TaskToolText {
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

    // MARK: 确认卡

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

    /// 试跑没成，回给 Agent 的话。triesLeft：用户的同意还留着，改好脚本能不问再试几次（0 = 要重新问）
    static func stopped(_ reason: String, unsaved: String, creating: Bool, triesLeft left: Int) -> String {
        let message = reason + unsaved + "。"
        guard left > 0 else { return message }
        return message + "用户已经在确认卡上同意了：改好脚本、其余参数原样再提一次，TapKite 直接再试，通过就\(creating ? "建好" : "改好")，不会再问用户（还能这样再试 \(left) 次）。"
    }
}
