// TaskRecovery.swift — 自动任务没跑成之后怎么办：过一会儿重试一次 → 还不成，排一轮让 Agent 查原因、修、再做一遍 →
// 修不好就汇报一次、标成「需要处理」。修探针（TaskWatcher 排的 TaskFiring.Reason.repairProbe）和修任务共用的提示语骨架、汇报卡的写法也在这里。
//
// 这条链只管自动触发的运行：到点的、条件命中的、一次性到点的。状态记在 TaskState.recovery / attention（state.json，不进 git），
// 调度器每次 tick 从状态里看该排什么，所以 TapKite 重启了也接得上：排着重试的照样到点重试，排着修的起来就修。
// 1. 没跑成（用户自己点的停下不算）→ recovery = 等重试（现在 + retryDelay，时间走任务的时钟）。不打扰。
//    条件命中那一次交来的条目记在 recovery.hit：探针的游标已经往前走了，不带上这几条就再也不会报。等重试的时候又命中的并进来，到点一起跑。
// 2. 到点调度器排一次重试（.retry）：和别的无人值守一样一次一个、有对话在跑就等、总开关关着不排。
//    重试成了：链清掉，照 show / quiet 走。运行记录里两次都留着，原因分别写「定时」（或「条件命中」）和「重试」。
// 3. 重试还没成 → recovery = 等修，马上排一轮修任务（.repairTask）。提示语给它这条任务、两次分别怎么没跑成、能改什么（TaskRepairBrief.taskPrompt），
//    让它查清原因、能修的修、再把任务原本要做的事做一遍当验证。收尾在 UnattendedRun.decide：
//    - 回答末尾写 TAPKITE-REPAIR: fixed：照 show / quiet 走；但这一轮改了任务目录里的文件（前后各拍一张 TaskDirSnapshot 比），一定放回右上角，改动署名 Agent 提交；
//    - TAPKITE-REPAIR: failed（没写、写坏也算）：它的回答后面接一张汇报卡（「再跑一次」「停用这条任务」，TapKite 直接做），放回右上角；
//    - 修的那一轮自己都没跑起来（后端不可用、超时）：TapKite 用手上的事实写那张汇报（TaskNotice.taskReport）。
//    后两种标成需要处理（attention），链清掉。
// 4. 需要处理的照常到点跑，没跑成只记进运行记录：不重试、不修、不汇报——每天跑一次的坏任务不会每天弹一张卡、白花一轮修理。
//    跑成一次（自动的、手动的都算）、或者用户改了这条任务（TaskStore.edit），标记就去掉。
// 手动「现在跑一次」的没跑成当场放回（人就在跟前），不进这条链。用户自己停掉的不算没跑成；停的是重试、修的那一轮，这条链到此为止，不再接着补。
// 探针自己出错那条路（连续 3 次、退避、修探针、24 小时冷却、「探针坏了」的卡）不走这里，行为不变，只是提示语的几段、卡片的写法和修任务共用。
import Foundation

// MARK: - 状态

/// 没跑成的一次：修任务那一轮的提示语、汇报卡上要写清楚「怎么没跑成的」
struct TaskFailure: Codable, Equatable {
    /// 报错、超时还是别的（按会话怎么结束的分）
    enum Kind: String, Codable {
        case error, timeout, empty, truncated, refused, interrupted, other

        var word: String {
            switch self {
            case .error: return "报错"
            case .timeout: return "超时"
            case .empty: return "回答是空的"
            case .truncated: return "回答被截断"
            case .refused: return "Agent 拒绝了"
            case .interrupted: return "TapKite 中途退出"
            case .other: return "没正常结束"
            }
        }

        /// TaskRunRecord.stopReason → 哪一种
        static func of(_ stopReason: String?) -> Kind {
            guard let s = stopReason else { return .other }
            switch s {
            case "timeout": return .timeout
            case "end_turn": return .empty
            case "max_tokens": return .truncated
            case "refusal": return .refused
            case "interrupted": return .interrupted
            default: return s.hasPrefix("error") ? .error : .other
            }
        }
    }

    var at: Date
    /// 那一次为什么跑的（定时 / 补跑 / 条件命中 / 重试）
    var reason: String
    var kind: Kind
    /// 报错（一句话）
    var error: String
    /// 停下前写到的（截短）：超时的那种，看得出卡在了哪一步
    var partial: String?

    init(at: Date, reason: String, kind: Kind, error: String, partial: String? = nil) {
        self.at = at
        self.reason = reason
        self.kind = kind
        self.error = error
        self.partial = partial
    }

    init(_ r: TaskRunRecord) {
        let why = r.error ?? (r.summary.hasPrefix("没跑完：") ? String(r.summary.dropFirst("没跑完：".count)) : r.summary)
        self.init(at: r.started, reason: r.reason, kind: .of(r.stopReason), error: TaskStore.clip(why, 300), partial: r.partial)
    }

    /// 「超时：超过 20 分钟没做完，停掉了」
    var line: String { kind.word + "：" + error }
}

/// 一条任务正走在失败那条链上的哪一步（TaskState.recovery；nil = 没在链上）
struct TaskRecovery: Codable, Equatable {
    enum Step: String, Codable {
        /// 第一次没跑成，等 retryAt 到了再跑一次
        case retry
        /// 重试也没成，排着让 Agent 查原因、修
        case repair
    }
    var step: Step
    /// 什么时候重试（step == .retry 时有）
    var retryAt: Date?
    /// 没跑成的那几次（先后，最多两次）
    var failures: [TaskFailure]
    /// 条件命中交来、还没处理成的条目：重试、修的那一轮照样带上
    var hit: TaskConditionHit?
}

/// 需要用户处理（TaskState.attention）：两次没跑成、Agent 也没修好，汇报过了。
/// 之后照常跑，没跑成只记不打扰，直到跑成一次、或者用户改了这条任务
struct TaskAttention: Codable, Equatable {
    /// 什么时候标上的（= 汇报的时候）
    var since: Date
    /// 为什么（一句，设置页写）
    var why: String
    /// 汇报的那份对话（设置页能点开；没开对话记录时没有）
    var conversation: UUID?
    /// 服务未能确认后台权限，不是任务内容出错。旧版记录没有此字段。
    var needsService: Bool? = nil
}

// MARK: - 链怎么走（纯函数）

enum TaskRecoveryPlan {
    /// 第一次没跑成后隔多久重试：断网、后端没登录、电脑刚睡醒这类一时的问题，十分钟多半缓过来了
    static let retryDelay: TimeInterval = 10 * 60

    struct Next: Equatable {
        var recovery: TaskRecovery?
        var attention: TaskAttention?
    }

    /// 一轮跑完以后，这条任务的 recovery / attention 变成什么（调度器在 finished 里调）。
    /// s：跑之前的运行状态；stoppedByUser：用户在设置页点了停下
    static func after(_ s: TaskState, _ reason: TaskFiring.Reason, record r: TaskRunRecord, stoppedByUser: Bool,
                      now: Date, retryDelay: TimeInterval = retryDelay) -> Next {
        let keep = Next(recovery: s.recovery, attention: s.attention)
        let failed = r.outcome == .failed
        // 不让权限检查失败触发重试或由 Agent 自动修任务。换好服务后仍可按原计划运行。
        if !stoppedByUser, failed, r.stopReason == "unattendedBlocked" {
            return Next(recovery: nil, attention: TaskAttention(since: now, why: r.error ?? r.summary,
                                                               conversation: nil, needsService: true))
        }
        switch reason {
        case .repairProbe:
            // 修探针那条路自己管自己（TaskWatcher 的冷却、「探针坏了」的卡），不碰这条链
            return keep
        case .manual:
            // 手动跑成了：任务是好的，标记、排着的补救都不用了。没成的当场放回，不进链
            return failed || stoppedByUser ? keep : Next()
        case .repairTask:
            // 用户停了修的那一轮：人在跟前，链到此为止，也不标
            if stoppedByUser { return Next(recovery: nil, attention: s.attention) }
            guard failed else { return Next() }
            let why: String
            if r.stopReason == "end_turn" {
                why = "连着两次没跑成，Agent 查过也没修好。它的结论：「\(TaskStore.clip(r.summary, 80))」"
            } else {
                why = "连着两次没跑成，叫 Agent 修的那一轮也没跑起来（\(TaskStore.clip(r.error ?? r.summary, 80))）"
            }
            return Next(recovery: nil, attention: TaskAttention(since: now, why: why, conversation: r.conversation))
        case .schedule, .condition, .retry:
            if stoppedByUser {
                // 不算没跑成。停的是重试：用户看着呢，不再接着补
                if case .retry = reason { return Next(recovery: nil, attention: s.attention) }
                return keep
            }
            guard failed else { return Next() }
            // 汇报过了：只记进运行记录，不重试、不修、不再找用户
            if let attention = s.attention, attention.needsService != true {
                return Next(recovery: nil, attention: attention)
            }
            let f = TaskFailure(r)
            let hit = merge(s.recovery?.hit, reason.hit)
            if let rec = s.recovery {
                switch rec.step {
                case .retry:
                    // 等重试的时候又有一次自动的没成（或者就是那次重试）：第二次了，交给 Agent 修
                    return Next(recovery: TaskRecovery(step: .repair, retryAt: nil, failures: Array((rec.failures + [f]).suffix(2)), hit: hit),
                                attention: nil)
                case .repair:
                    // 修的那一轮已经排着：这次只记下
                    var r2 = rec
                    r2.hit = hit
                    return Next(recovery: r2, attention: nil)
                }
            }
            // 状态里没有链却是重试（手改过 state.json）：按第二次算
            if case .retry = reason { return Next(recovery: TaskRecovery(step: .repair, retryAt: nil, failures: [f], hit: hit), attention: nil) }
            return Next(recovery: TaskRecovery(step: .retry, retryAt: now.addingTimeInterval(retryDelay), failures: [f], hit: hit), attention: nil)
        }
    }

    private static func merge(_ a: TaskConditionHit?, _ b: TaskConditionHit?) -> TaskConditionHit? {
        guard let a else { return b }
        return b.map { a.merged(with: $0) } ?? a
    }
}

extension TaskFiring.Reason {
    /// 带着的条件命中（条件命中、重试时有）
    var hit: TaskConditionHit? {
        switch self {
        case .condition(let h): return h
        case .retry(let h): return h
        default: return nil
        }
    }
}

// MARK: - 任务目录前后比

/// 任务目录里会进 git 的那些文件（不含 state/、work/）此刻的内容：修任务那一轮开始前拍一张、收尾时再拍一张，比出它改了哪些文件。
/// 不直接问 git：git 只在后台队列上跑，主线程不等它；没装 git、仓库坏了也得知道改没改；而且只比这一轮前后——
/// 之前用户手改了还没提交的，不会算到 Agent 头上。目录里只有探针脚本这类小文件，拍一张就是读几个文件
struct TaskDirSnapshot: Equatable {
    /// 相对任务目录的路径 → 内容（大文件只记大小和修改时间）
    var files: [String: Data] = [:]

    static func take(_ dir: URL) -> TaskDirSnapshot {
        var s = TaskDirSnapshot()
        let fm = FileManager.default
        let base = dir.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { return s }
        for case let url as URL in e {
            let p = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard p.hasPrefix(base + "/") else { continue }
            let rel = String(p.dropFirst(base.count + 1))
            // 不进 git 的两处（游标、运行记录、工作文件）不算：和 TaskStore.gitignore 一致
            if rel == "state" || rel == "work" { e.skipDescendants(); continue }
            if url.lastPathComponent == ".DS_Store" { continue }
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
            guard v?.isRegularFile == true else { continue }
            if let size = v?.fileSize, size > 1 << 20 {
                s.files[rel] = Data("\(size)@\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)".utf8)
            } else {
                s.files[rel] = (try? Data(contentsOf: url)) ?? Data()
            }
        }
        return s
    }

    /// 和 after 比，改了、加了、删了的文件（按路径排好）
    func changed(to after: TaskDirSnapshot) -> [String] {
        Set(files.keys).union(after.files.keys).filter { files[$0] != after.files[$0] }.sorted()
    }
}

// MARK: - 修理的提示语（修探针、修任务共用的几段）

enum TaskRepairBrief {
    /// 开头：哪种修理、为什么来、用户不在
    static func opening(_ tag: String, _ what: String) -> String {
        "【\(tag)】这是 TapKite 自动发起的一轮：\(what)。用户现在可能不在电脑前，不会回答问题：自己判断、做完，最后写清结果，等用户回来看。"
    }

    static func taskLine(_ d: TaskDefinition) -> String { "这条任务（用户当时说的）：「\(d.utterance)」" }

    /// 条件任务的探针：在哪、怎么跑、约定是什么（两行）
    static func probeLines(_ d: TaskDefinition, taskDir: URL) -> String {
        let p = d.trigger.probe
        let script = taskDir.appendingPathComponent(p?.script ?? "probe.sh").path
        let state = taskDir.appendingPathComponent("state", isDirectory: true).path
        return """
        探针脚本：\(script)。TapKite \(p.map { "每\(TaskTrigger.interval($0.interval))" } ?? "按间隔")在任务目录 \(taskDir.path) 里跑它（工作目录就是任务目录），环境变量 TAPKITE_TASK_ID=\(d.id.uuidString)、TAPKITE_TASK_DIR=\(taskDir.path)、TAPKITE_TASK_STATE=\(state)（脚本自己记游标的地方，不进 git）。
        约定：标准输出最后一行写 {"hit": true/false, "items": [...], "note": "..."}——hit 必填；items 是上次以来新出现的东西，每项一行字或一个对象；note 一句说明；前面可以打别的调试行。退出码非 0 算出错。上次看到哪条脚本自己记在 TAPKITE_TASK_STATE 里。
        """
    }

    /// 试跑探针别动真的游标；.tapkite/ 别碰
    private static func recordsFolder(_ taskDir: URL) -> String {
        AgentMemory.metadata(in: taskDir.appendingPathComponent("state", isDirectory: true)).lastPathComponent
    }

    static func trialRule(taskDir: URL) -> String {
        let state = taskDir.appendingPathComponent("state", isDirectory: true).path
        return "试跑时把 \(state) 复制一份到临时目录，TAPKITE_TASK_STATE 指向那份副本：直接用原来的，试跑会把还没报给用户的新东西记成看过。里面的 \(recordsFolder(taskDir))/ 是 TapKite 记的运行和检查记录，不要改、不要删。"
    }

    /// 能改哪里。external：顺带说不要对外做动作（修探针用；修任务要把任务本身再做一遍，对外的动作按任务的权限档另说）
    static func boundary(taskDir: URL, external: Bool = true) -> String {
        let list = taskDir.deletingLastPathComponent().appendingPathComponent("tasks.json").path
        return "只能改任务目录 \(taskDir.path) 里的文件；不要动任务清单 \(list)，不要改别处的文件"
            + (external ? "，不要对外做动作（发消息、提交或推送代码、删除、改设置）。" : "。")
    }

    static let giveUp = "修不好（要用户重新登录、给权限，或者要查的东西没了）就不要硬改，写清楚要用户做什么。"

    /// 修任务那一轮的提示语：这条任务、两次怎么没跑成、能改什么；查清原因、能修的修、再把任务做一遍；最后两行标记（TAPKITE-REPAIR、TAPKITE-RESULT）。
    /// previous：上一次跑成的那次（有就写进去，和它比有没有变化是 show / quiet 的依据之一）
    static func taskPrompt(task: TapKiteTask, taskDir: URL, workDir: URL, calendar: Calendar, previous: TaskRunRecord? = nil) -> String {
        let d = task.def
        let rec = task.state.recovery
        var parts: [String] = []
        parts.append(opening("修任务", "用户设的一条自动任务连着两次没跑成"))

        var about = [taskLine(d)] + UnattendedRun.contextLines(d)
        about.append("触发方式：\(d.trigger.summary(calendar: calendar))")
        about.append("任务目录：\(taskDir.path)（这条任务自己的文件都在这里：\(d.trigger.probe != nil ? "探针脚本、" : "")work/ 里它平时留下的工作文件）")
        if d.trigger.probe != nil { about.append(probeLines(d, taskDir: taskDir)) }
        parts.append(about.joined(separator: "\n"))

        let failures = rec?.failures ?? []
        if failures.isEmpty {
            parts.append("它连着两次没跑成（TapKite 没记下当时的报错）。")
        } else {
            let names = ["第一次", "第二次"]
            var lines = ["两次没跑成："]
            for (i, f) in failures.enumerated() {
                var l = "- \(i < names.count ? names[i] : "第 \(i + 1) 次")，\(UnattendedRun.stamp(f.at, calendar)) \(f.reason)：\(f.line)"
                if let p = f.partial?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
                    l += "\n  停下前写到：" + UnattendedRun.clip(p.replacingOccurrences(of: "\n", with: " "), 300)
                }
                lines.append(l)
            }
            parts.append(lines.joined(separator: "\n"))
        }
        if let hit = rec?.hit, !hit.items.isEmpty || !(hit.note ?? "").isEmpty {
            parts.append("这两次要处理的是探针查到的这些（还没处理成）：" + UnattendedRun.hitText(hit))
        }
        if let p = previous, p.outcome != .failed, !p.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("上一次跑成是 \(UnattendedRun.stamp(p.started, calendar))，结论：「\(UnattendedRun.clip(p.summary, 200))」。")
        }

        var todo = """
        要做的：
        1. 先查清为什么没跑成：是这台电脑上的环境（网络、登录、命令找不到、权限），还是任务本身（说法不清、路径不对\(d.trigger.probe != nil ? "、探针的输出不合约定" : "")）。一时的问题（断网、电脑刚睡醒）现在可能已经好了。
        2. 能修的就修。\(boundary(taskDir: taskDir, external: false))任务的定义——说法、触发方式、权限——你改不了：没人看着的会话里改任务的工具是拒绝的，要改就写清楚请用户改成什么。
        3. 然后自己把这条任务原本要做的事做一遍，当作验证：做出来的就是用户本来要看的结果。
        """
        if rec?.hit.map({ !$0.items.isEmpty }) == true { todo += "上面列的条目都要处理到。" }
        todo += "\n- " + (d.trigger.probe != nil ? trialRule(taskDir: taskDir)
                                                   : "任务目录里的 state/\(recordsFolder(taskDir))/ 是 TapKite 记的运行记录，不要改、不要删。")
        todo += "\n- " + giveUp
        parts.append(todo)

        parts.append("把任务再做一遍时按它的权限来：" + d.permission.agentRules(workDir: workDir.path))
        parts.append("""
        最后的回答：第一行用一句话写结论（修好了没有、这次做成了什么；这一行会当作这次运行的摘要），后面依次写：查到的原因；改了哪个文件、哪几处、为什么（没改就写没改）；这次把任务做一遍的结果；没修好的话，试过什么、要用户做什么（比如重新登录、改任务的说法、确认某个路径）。
        要用户决定的事（要不要发出去、选哪个方案）不要替用户做：做到动手之前为止，写成确认卡，等用户回来点。
        回答的最后单独写两行标记，原样照抄，不加粗、不放进代码块：
        \(UnattendedRun.repairMarker): fixed 或 \(UnattendedRun.repairMarker): failed
        \(UnattendedRun.marker): show 或 \(UnattendedRun.marker): quiet
        - fixed：查清了、修好了（或者本来就是一时的问题），这次也把任务做成了。failed：没修好，或者这次还是没做成——TapKite 会把你的回答连同「再跑一次」「停用这条任务」两个按钮放回右上角，你不用自己写这张卡。拿不准写 failed。
        - \(UnattendedRun.marker) 只在 fixed 时有用，和平时一样：有要用户决定或处理的事、用户说过每次都要告诉他、和上次比有了变化写 show；没有新情况写 quiet；拿不准写 show。改过任务目录里的文件，TapKite 不管这里写什么都会拿给用户看。
        """)
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - 汇报卡（「探针坏了」、修任务没修好共用的写法）

enum TaskNotice {
    /// 一张卡片的原文（```tapkite 围栏块）。kv 写成一对一对的数组：JSONSerialization 写对象不保证键的顺序，卡片上要按这个顺序排
    static func card(id: String, title: String, icon: String, note: String, kv: [(String, String)], actions: [[String: String]]) -> String {
        let card: [String: Any] = ["id": id, "type": "confirm", "title": title, "icon": icon, "note": note,
                                   "kv": kv.map { [$0.0, $0.1] }, "actions": actions]
        let json = (try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "```tapkite\n\(json)\n```"
    }

    /// 给人看的一段时长：45 秒、40 分钟、1.5 小时
    static func span(_ s: TimeInterval) -> String {
        let s = max(0, s)
        if s < 90 { return "\(Int(s.rounded())) 秒" }
        if s < 90 * 60 { return "\(Int((s / 60).rounded())) 分钟" }
        let h = s / 3600
        if h < 10 {
            let r = (h * 2).rounded() / 2
            return (r == r.rounded() ? "\(Int(r))" : String(format: "%.1f", r)) + " 小时"
        }
        return "\(Int(h.rounded())) 小时"
    }

    /// 汇报卡的 id（同一份对话里只有这一张）
    static let taskReportID = "task-failed"

    /// 修任务没修好、或修的那一轮没跑起来时那张卡：两次怎么没跑成、之后会怎样；「再跑一次」「停用这条任务」由 TapKite 直接做（tapkite:// 地址，main.swift 接住）。
    /// 一次性的跑过就自动停用了，不给「停用」。「先不管」是本地记一笔：确认卡按了它才算处理过，不会一直挂着「要你拍板」
    static func taskReportCard(task: TapKiteTask, failures: [TaskFailure], repairRan: Bool, calendar: Calendar) -> String {
        var kv: [(String, String)] = [("任务", TaskStore.clip(task.def.utterance, 30))]
        let names = ["第一次", "第二次"]
        for (i, f) in failures.prefix(2).enumerated() {
            kv.append((names[i], "\(UnattendedRun.stamp(f.at, calendar)) \(f.reason) · " + TaskStore.clip(f.line, 60)))
        }
        kv.append(("之后", task.def.trigger.isOnce ? "一次性的，不会再自己跑" : "照常跑；再没跑成只记下、不来找你，跑成一次就恢复"))
        var actions: [[String: String]] = [["title": "再跑一次", "do": "open", "style": "primary", "url": AICardProtocol.taskRunLink(task.id)]]
        if !task.def.trigger.isOnce { actions.append(["title": "停用这条任务", "do": "open", "url": AICardProtocol.taskDisableLink(task.id)]) }
        actions.append(["title": "先不管", "do": "local", "style": "tertiary"])
        return card(id: taskReportID, title: "这条任务没跑成", icon: "exclamationmark.triangle",
                    note: repairRan ? "两次都没跑成，Agent 也没修好" : "两次都没跑成，修的那一轮也没跑起来", kv: kv, actions: actions)
    }

    /// 修的那一轮自己都没跑起来：TapKite 用手上的事实写那段话（两次各怎么没成、修的那一轮怎么没起来、可能是什么、之后会怎样）
    static func taskReportText(task: TapKiteTask, failures: [TaskFailure], repair: TaskFailure, calendar: Calendar) -> String {
        var s = "「\(task.def.utterance)」连着两次没跑成，叫 Agent 来查也没跑起来。\n"
        let names = ["第一次", "第二次"]
        for (i, f) in failures.prefix(2).enumerated() { s += "\n- \(names[i])，\(UnattendedRun.stamp(f.at, calendar)) \(f.reason)：\(f.line)" }
        s += "\n- 叫 Agent 修，\(UnattendedRun.stamp(repair.at, calendar))：\(repair.line)"
        switch repair.kind {
        case .error, .interrupted:
            s += "\n\n修的那一轮还没开始做事就停了，多半是 AI 后端这会儿用不了（没登录、网络断了、适配器起不来）。先在设置的「AI 助手」里确认它能用，再点「再跑一次」。"
        case .timeout:
            s += "\n\n修的那一轮也超时了：可能卡在了某一步，或者这件事一次做不完。可以把任务的说法改得具体些，或者先点「再跑一次」看看。"
        default:
            s += "\n\n可以接着问它卡在哪，或者点「再跑一次」。"
        }
        if let p = repair.partial?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            s += "\n\n修的那一轮停下前写到：\n\n" + p
        }
        return s + "\n\n" + afterwards(task)
    }

    /// 汇报之后会怎样（没修好的那段话后面也接这一句）
    static func afterwards(_ task: TapKiteTask) -> String {
        task.def.trigger.isOnce
            ? "这是一次性的任务，已经停用，不会再自己跑。"
            : "之后它照常跑；再没跑成只记在设置「自动任务」里这条任务的运行记录上，不重试、不再来找你，跑成一次就恢复。"
    }

    /// 修好了、这次也做成了：接在它的回答后面的那段——之前两次怎么没跑成，这一轮改了哪些文件（已署名 Agent 提交）
    static func fixedFooter(failures: [TaskFailure], changed: [String], calendar: Calendar) -> String {
        var s = "之前两次没跑成："
        s += failures.prefix(2).map { "\(UnattendedRun.stamp($0.at, calendar)) \($0.reason)（\(TaskStore.clip($0.line, 80))）" }.joined(separator: "；")
        s += failures.isEmpty ? "（TapKite 没记下当时的报错）。" : "。"
        s += "这一轮 Agent 查过原因，又把任务做了一遍。"
        if !changed.isEmpty {
            s += "改了任务目录里的 " + changed.prefix(6).joined(separator: "、") + (changed.count > 6 ? " 等 \(changed.count) 个文件" : "")
                + "，已经记进任务清单的版本记录（署名 Agent），要退回可以接着说。"
        }
        return s
    }
}

// MARK: - 汇报卡上的按钮

extension TaskScheduler {
    /// 汇报卡上的「再跑一次」「停用这条任务」（main.swift 从卡片外壳拦下 tapkite://task-run/<id>、tapkite://task-disable/<id> 交到这里，TapKite 直接做）。
    /// 返回要在胶囊架下说的一句（打开类的按钮按了卡片不变样，说一句才知道做了）；不是这两种地址返回 nil
    func handleCardLink(_ raw: String) -> String? {
        if let id = AICardProtocol.taskRunID(fromLink: raw) {
            guard let t = store.task(id) else { return "这条任务已经不在了" }
            let name = TaskStore.clip(t.def.utterance, 20)
            if current?.taskID == id { return "「\(name)」正在跑 · 跑完收在右上角" }
            runNow(id)
            return "开始重跑「\(name)」 · 跑完收在右上角"
        }
        if let id = AICardProtocol.taskDisableID(fromLink: raw) {
            guard let t = store.task(id) else { return "这条任务已经不在了" }
            store.setEnabled(id, false, by: .user)
            // 已经停用着的（setEnabled 什么都不改）也把标记去掉：用户看过汇报、做了决定
            store.updateState(id) { $0.attention = nil; $0.recovery = nil }
            dequeue(id)
            Log.info("任务：汇报卡上停用了「\(TaskStore.clip(t.def.utterance))」")
            return "停用了「\(TaskStore.clip(t.def.utterance, 20))」 · 在设置的「自动任务」里能重新打开"
        }
        return nil
    }

    /// 同样办，再把结果报成卡片上那一行的样子（main.swift 登记给 AICardLinks）：任务不在了 → 没办成（卡片上写原因）；
    /// 再跑一次 / 停用 → 办成，而且了结了这张汇报卡（它是确认卡：拍了板，收进「用过的」写「已开始重跑」「已停用」）。
    /// 停用不给撤销：卡片收进「用过的」后按钮都是灰的，反悔去设置的「自动任务」里重新打开 —— notice 照旧在胶囊架下说这一句。
    /// 不是这两种地址返回 nil
    func cardLinkOutcome(_ raw: String) -> (outcome: AICardLinkOutcome, notice: String)? {
        let run = AICardProtocol.taskRunID(fromLink: raw), off = AICardProtocol.taskDisableID(fromLink: raw)
        guard let id = run ?? off else { return nil }
        let exists = store.task(id) != nil, running = current?.taskID == id
        guard let notice = handleCardLink(raw) else { return nil }
        guard exists else { return (.failed(notice), notice) }
        if run != nil { return (.done(line: running ? "正在跑" : "已开始重跑", settles: true, undo: nil), notice) }
        return (.done(line: "已停用", settles: true, undo: nil), notice)
    }
}
