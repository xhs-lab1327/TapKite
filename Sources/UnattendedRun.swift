// UnattendedRun.swift — 无人值守地跑一条任务：照 MemoryDream 开会话的方式，开一个普通的 Agent 会话（cwd ~/tapkite，记忆规则照样带上），
// 发一段写明「用户不在、按什么权限做」的提示，超时看门狗兜底。
// 运行记录那一行由调度器在 completion 里写（TaskStore.appendRun，记在这条任务自己的 state/ 里），这里只交回 TaskRunRecord。
//
// 只有「有东西要给用户看」的一轮才打扰用户：存成一份对话记录（app 一栏是 appName），交给 present 放回右上角
// （main.swift 接到 AgentConversations.presentBackgroundResult：收在胶囊架上，没看过的琥珀、自己展开）。其余的只落在这条任务的运行记录里。
// - 有没有：Agent 在回答末尾单独写一行标记 TAPKITE-RESULT: show / quiet（见 parseVerdict）。没写、写坏了都按 show——
//   宁可多打扰一次，也不能把结果吞掉；写了 quiet 但回答里带了卡片（要用户点的）也按 show。
//   quiet：不存对话记录、不放回右上角，运行记录里记一行（摘要是回答第一行那句结论）。
//   对话记录只在这一轮结束、定了要放回时才建，所以不会有「建了又删」；会话建的时候是 keep 的（放回后接着问要接回它），
//   关掉只是关，不删——不留对话记录的那一轮由 forgetSession 在后端那边删掉，不在 Claude / Codex 的会话列表里留一条没人认领的。
// - 没跑成（出错、超时、被停掉）：用户手动点「现在跑一次」的当场放回右上角（人就在跟前）；自动触发的（到点的、条件命中的、一次性到点的）
//   这一次不打扰，交给调度器走失败那条链——过一会儿重试（.retry）、还不成修任务（.repairTask）、修不好汇报，见 TaskRecovery.swift。
//   用户自己点了停下的不放回。
// 修任务那一轮也走这里：换一段修任务的提示语（TaskRepairBrief.taskPrompt），写文件放行到整个任务目录，前后比任务目录里改了什么；
//   回答末尾 TAPKITE-REPAIR: fixed / failed 定修好没有——修好了照 show / quiet 走，改过文件一定放回、署名 Agent 提交；没修好的回答后面接汇报卡；
//   这一轮自己没跑起来，TapKite 用手上的事实写汇报。
// 探针坏了叫 Agent 修（TaskFiring.Reason.repairProbe）也走这里：换一段修探针的提示语，写文件放行到整个任务目录，跑完把改动提交，
// 结果每次都放回右上角（它改了脚本，用户应该知道）。
//
// 有结果的一轮放进哪份对话由任务的 thread 定（TaskThread，默认同一天的接在一份里）：接着的那一轮照旧开一个干净的后台会话，
//   提示语里带上那份对话之前几轮（earlier：它报过什么、用户在里面说过什么），结果追加成那份对话的新一轮（appendRound），
//   对话记录改记这一轮的会话（接着问接回的是它），原来记着的那个会话在后端那边删掉。那份对话开着卡片的先让出来（holdConversation：
//   空闲的关掉、接好后照记录重新打开收在右上角；正在跑一轮的接不了，这次另开一份，之后接着新的那份）。修探针、修任务的那一轮各自单独一份。
//
// 去向是「发回建它的那份对话」的（TaskThread.origin）不走上面这些：run 一开始就把查到的东西交给 deliver（main.swift 接到
//   RecordDriver.event）——那份对话空着就作为新的一轮、正在跑就插话或排着等它做完（任务的 busy）、没开着就照记录重开并接回会话；
//   它带着自己的上下文接着办，用的是那份对话平时的权限（要确认的照常等用户点），没有 20 分钟上限，也不写 TAPKITE-RESULT。
//   这里只记一行「发回去了」就交回运行记录。发不回去（记录不在了、没开对话记录、后端用不了）照常开后台会话跑，结果接在任务自己当天那份里。
//   修探针、修任务的那一轮照旧单独一份。
//
// 后台必须先确认服务的权限模式。只读档在服务交来审批的请求里只允许已知查询和自己的目录，
// 已授权档的具体用途仍靠提示语约束。两者都不能写入永久授权。
import Foundation

/// 一轮怎么结束的（finish 收集好交给 conclude；测试直接造一个）
struct TaskRunEnd {
    /// end_turn / cancelled / timeout / max_tokens / refusal / error：…
    var why: String
    /// Agent 最后的回答原文
    var text: String
    var tools: [String] = []
    /// 这一轮的会话 id（建起来了才有）：不留对话记录时要在后端那边删掉
    var sessionID: String?
    /// 最后一次工具调用之后写的那一段（最后的回答）。摘要从这里取第一句；nil / 空 = 整段都算
    var answer: String?
    /// 用户在设置页点了「停下」
    var userStopped = false
    /// 会话未满足后台执行条件，或运行中有操作被拦截。只记本地生成的原因。
    var blocked: String?
    var denied: String?
}

/// 回答末尾那一行标记说的：这一轮要不要拿给用户看
enum TaskRunVerdict: Equatable {
    case show
    case quiet
    /// 没写
    case missing
    /// 写了但认不出（带着写的值，记日志用）
    case malformed(String)

    /// 没写、写坏了都按「有」：宁可多打扰一次，也不能把结果吞掉
    var wantsUser: Bool { self != .quiet }
}

/// 一轮跑完算出来的：算哪一种、要不要放回右上角、存什么（纯数据，UnattendedRun.decide 给）
struct TaskRunDecision: Equatable {
    var outcome: TaskRunOutcome
    var present: Bool
    var summary: String
    /// 要存进对话记录的回答原文（标记那一行去掉了）
    var raw: String
    /// 没跑成时的报错（一句话）
    var error: String?
    var verdict: TaskRunVerdict
    /// 没跑成时停下前写到的（记进运行记录，修任务那一轮要看）
    var partial: String? = nil
}

/// 修任务那一轮回答末尾的 TAPKITE-REPAIR 标记
enum TaskRepairVerdict: Equatable {
    /// 查清了、修好了，这次也把任务做成了
    case fixed
    /// 没修好，或者这次还是没做成
    case failed
    case missing
    case malformed(String)

    /// 只有明明白白写了 fixed 才算修好：没写、写坏了都当没修好，宁可多给用户一张汇报卡
    var isFixed: Bool { self == .fixed }
}

/// 要存成对话记录的一轮
struct TaskRunSave {
    var task: TapKiteTask
    var agent: RewriteAgent
    var scene: String
    var question: String
    var raw: String
    var tools: [String]
    var error: String?
    var sessionID: String?

    /// 接进原来那份对话时：这一轮开头那句不是任务的原话，是「又跑了一次」
    func round(_ question: String) -> TaskRunSave {
        var s = self
        s.question = question
        return s
    }
}

/// 一条任务接着的那份对话里已经有的几句（写前情用）
struct TaskThreadTurn: Equatable {
    var user: Bool
    var text: String
    var date: Date
}

/// 那份对话记录现在的样子：在不在、有哪几句、记着哪个后端的哪个会话
struct TaskThreadRecord: Equatable {
    var turns: [TaskThreadTurn]
    var backend: String?
    var sessionID: String?
}

/// 发回建它的那份对话的一轮（TaskThread.origin）：question 是那份对话里看得见的那一行（记录里是一句「用户的话」，
/// AICardReplay.notSaidByUser 按开头认），prompt 是发给 Agent 的全文
struct TaskOriginEvent: Equatable {
    var question: String
    var prompt: String
    var busy: TaskBusy
}

/// 发回去的结果（UnattendedRun.deliver；真的那个是 RecordDriver.event）
enum TaskOriginDelivery: Equatable {
    /// 那份对话空着：作为新的一轮发了
    case round
    /// 正在跑：插话，随它的下一步带进去
    case interjected
    /// 正在跑（或还在接回会话）：排着，等它这一轮做完再发
    case queued
    /// 没开着：照记录重开、收在右上角，接回会话后发
    case reopened
    /// 发不回去（记录不在了、没开对话记录、后端用不了）：这一次照常开后台会话跑
    case refused(String)

    /// 运行记录里那一行
    var line: String? {
        switch self {
        case .round: return "发回建它的那份对话了，它开了新的一轮接着办"
        case .interjected: return "发回建它的那份对话了：它正在跑，插话带进去了"
        case .queued: return "发回建它的那份对话：它正在跑，等这一轮做完就发"
        case .reopened: return "发回建它的那份对话了：重新打开了它，接着办"
        case .refused: return nil
        }
    }
}

/// 要往一份对话里接一轮时，它在右上角的情况（UnattendedRun.holdConversation；真的那个是 Coordinator.holdForTaskRound）
enum TaskThreadHold {
    /// 没开着卡片：接进去以后照常放回右上角（present）
    case free
    /// 开着、空闲：卡片已经先关掉了（它手上的会话也关了）；接进去以后调 reopen，照记录重新打开、收在右上角，算刚做完没看
    case released(reopen: () -> Void)
    /// 正在跑一轮、还在接回会话：这一次接不了
    case busy
}

final class UnattendedRun: TaskRunner {
    static let shared = UnattendedRun(store: .shared)
    /// 对话记录里 app 一栏写这个：在记录里认得出是定时任务跑的，后台整理也能据此跳过
    static let appName = "TapKite 定时任务"
    /// 回答末尾那一行标记的名字（TAPKITE-RESULT: show / quiet）
    static let marker = "TAPKITE-RESULT"
    /// 修任务那一轮另写的一行（TAPKITE-REPAIR: fixed / failed）
    static let repairMarker = "TAPKITE-REPAIR"

    let store: TaskStore
    /// 一条最多跑多久
    var timeout: TimeInterval = 20 * 60
    /// 跑完了、要放回右上角的那份对话记录（没开对话记录时不调）
    var present: (UUID) -> Void = { _ in }
    var notify: (String) -> Void = { _ in }
    var agent: () -> RewriteAgent = { AIAgentSelector.effective }
    /// 存成一份对话记录，返回记录 id（没开对话记录时 nil）。测试里换掉，不碰真的对话记录
    var saveConversation: (TaskRunSave) -> UUID? = { UnattendedRun.saveToHistory($0) }
    /// 这一轮没留对话记录：后端那边的会话也删掉（建的时候 keep 了，关掉只是关）。测试里换掉
    var forgetSession: (RewriteAgent, String) -> Void = { ACPRewriter.shared.forgetSession(agent: $0, sessionId: $1, unattended: true) }
    /// 接着的那份对话记录（不在了为 nil）。测试里换掉，不碰真的对话记录
    var threadRecord: (UUID) -> TaskThreadRecord? = { UnattendedRun.threadFromHistory($0) }
    /// 那份对话在右上角的情况；开着、空闲的先让出来（见 TaskThreadHold）。App 启动时接上 Coordinator
    var holdConversation: (UUID) -> TaskThreadHold = { _ in .free }
    /// 发回建它的那份对话（TaskThread.origin）。App 启动时接上 RecordDriver.event；没接上 = 发不回去，照常开后台会话
    var deliver: (UUID, TaskOriginEvent) -> TaskOriginDelivery = { _, _ in .refused("还没接上") }
    /// 把这一轮追加进那份对话记录（记录不在了、没开对话记录：false）。测试里换掉
    var appendRound: (UUID, TaskRunSave) -> Bool = { UnattendedRun.appendToHistory($0, $1) }

    var isRunning: Bool { active != nil }
    private var active: Active?

    private final class Active {
        let task: TapKiteTask
        let firing: TaskFiring
        let agent: RewriteAgent
        let started: Date
        let completion: (TaskRunRecord) -> Void
        /// 修任务那一轮开始前任务目录的样子：收尾时比出它改了哪些文件
        var filesBefore: TaskDirSnapshot?
        /// 这一轮有结果的话接进哪份对话（nil = 新开一份）
        var join: UUID?
        var session: AgentSession?
        var text = ""
        /// 最近一次新的工具调用开始时，回答已经写到的那一段（之后写的才是最后的回答）
        var beforeTools = ""
        var toolOrder: [String] = []
        var toolTitles: [String: String] = [:]
        var denied: String?
        var timedOut = false
        var cancelled = false
        var done = false
        var watchdog: DispatchWorkItem?

        init(task: TapKiteTask, firing: TaskFiring, agent: RewriteAgent, started: Date, completion: @escaping (TaskRunRecord) -> Void) {
            self.task = task
            self.firing = firing
            self.agent = agent
            self.started = started
            self.completion = completion
        }
    }

    init(store: TaskStore) { self.store = store }

    func run(_ task: TapKiteTask, _ firing: TaskFiring, completion: @escaping (TaskRunRecord) -> Void) {
        let started = store.now
        guard active == nil else {
            // 调度器保证一次只跑一个；万一撞上了，不丢 completion
            completion(TaskRunRecord(taskID: task.id, started: started, duration: 0, ok: false, summary: "上一条还没跑完，这次没跑",
                                     reason: firing.reasonWord(at: started), stopReason: "busy", conversation: nil, error: "上一条还没跑完"))
            return
        }
        if deliverToOrigin(task, firing, started: started, completion: completion) { return }
        let agent = self.agent()
        let a = Active(task: task, firing: firing, agent: agent, started: started, completion: completion)
        active = a
        guard agent.unattendedMode != nil else {
            finish(a, why: "unattendedBlocked", blocked: agent.unattendedBlockedReason)
            return
        }
        let workDir = store.workDir(task.id)
        // 修探针那一轮：探针脚本在任务目录里，写文件放行到整个任务目录（tasks.json 在它外面，照样不放）；
        // 别的照只读档，不管任务本身放行了什么（那是给任务做事用的，不是给修探针的）。
        // 修任务那一轮：同样放行到整个任务目录（探针脚本、工作文件）；但它还要把任务本身再做一遍，所以权限档照任务自己的——
        // 放行档的任务原本能做的，这一轮也能做
        let repairTask = firing.reason == .repairTask
        let permission = firing.reason.isProbeRepair ? TaskPermission.readOnly : task.def.permission
        let writable = firing.reason.isProbeRepair || repairTask ? store.taskDir(task.id) : workDir
        if repairTask { a.filesBefore = TaskDirSnapshot.take(store.taskDir(task.id)) }
        // 有结果的话接进哪份对话：现在就定（提示语里要带上那份对话之前几轮）；收尾时那份记录不在了、正忙，再改成新开一份
        let thread = threadTarget(task, firing, now: started)
        a.join = thread.join
        let earlier = thread.earlier
        let prompt = Self.prompt(task: task, firing: firing, workDir: workDir, now: started, calendar: store.clock.calendar,
                                 previous: Self.previous(for: firing, runs: store.runs(for: task.id, limit: 10)), earlier: earlier)
        Log.info("任务：无人值守开始「\(TaskStore.clip(task.def.utterance))」（\(agent.displayName)，\(permission.summary)，最多 \(Int(timeout / 60)) 分钟）")
        // 看门狗从现在算：会话建不起来（适配器卡住）也要收场
        let w = DispatchWorkItem { [weak self, weak a] in
            guard let self, let a, !a.done else { return }
            a.timedOut = true
            Log.info("任务：「\(TaskStore.clip(a.task.def.utterance))」超过 \(Int(self.timeout / 60)) 分钟，停掉")
            guard let s = a.session else { self.finish(a, why: "timeout"); return }
            s.cancel()
            // 停了还不结束（适配器没回 cancelled）：30 秒后直接收场
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self, weak a] in if let self, let a { self.finish(a, why: "timeout") } }
        }
        a.watchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: w)

        ACPRewriter.shared.startAgentSession(agent: agent, cwd: AgentMemory.root, keep: true, unattended: true) { [weak self, a] r in
            guard let self, self.active === a, !a.done else {
                // 收了场才建起来的（看门狗先到了）：没有对话记录认领它，关掉以后在后端那边也删掉
                if case .success(let s) = r { s.close(); self?.forgetSession(agent, s.id) }
                return
            }
            switch r {
            case .failure(let e):
                if let reason = (e as? ACPRewriteError)?.unattendedBlock {
                    self.finish(a, why: "unattendedBlocked", blocked: reason)
                    return
                }
                self.finish(a, why: "error：会话没建起来（\(e.localizedDescription)）")
            case .success(let s):
                a.session = s
                // 来源账本：这个会话改的记忆记作这条自动任务；对话记录收尾时才定（不打扰的那一轮不留），到时再补上
                MemorySourceHooks.describe(s.id, MemorySourceOrigin(kind: .task, backend: agent.displayName, session: s.id,
                                                                    excerpt: task.def.utterance), true)
                if a.cancelled || a.timedOut { self.finish(a, why: a.cancelled ? "cancelled" : "timeout"); return }
                // 没人看着：权限请求按权限档自动答（只读档只放行写自己的 work 目录，见 TaskPermissionPolicy）
                s.onPermission = { [weak a] req, reply in
                    guard let a, !a.done, !a.cancelled, !a.timedOut else { reply(nil); return }
                    let decision = TaskPermissionPolicy.review(req, permission: permission, workDir: writable)
                    if let why = decision.denied, a.denied == nil { a.denied = why }
                    Log.info("任务：\(decision.denied.map { "已拦截，\($0)" } ?? "允许一次")，\(permission.summary)")
                    reply(decision.id)
                }
                s.onEvent = { [weak self, weak a] ev in
                    guard let self, let a else { return }
                    switch ev {
                    case .message(let t):
                        a.text = t
                    case .toolCall(let id, let title, _, _, _, _, _):
                        if a.toolTitles[id] == nil { a.toolOrder.append(id); a.beforeTools = a.text }
                        a.toolTitles[id] = title
                    case .toolDropped(let id):
                        a.toolTitles[id] = nil
                        a.toolOrder.removeAll { $0 == id }
                    case .turnEnded(let why):
                        self.finish(a, why: a.timedOut ? "timeout" : a.cancelled ? "cancelled" : why)
                    case .error(let e):
                        if e == agent.unattendedBlockedReason { self.finish(a, why: "unattendedBlocked", blocked: e) }
                        else { self.finish(a, why: "error：\(e)") }
                    default:
                        break
                    }
                }
                s.send(prompt)
            }
        }
    }

    /// 去向是「发回建它的那份对话」（TaskThread.origin）：不另开后台会话，查到的东西交回那份对话，由它带着上下文接着办。
    /// 发回去了（含排着等它空下来的）：记一行、交回运行记录，返回 true。不是这种去向、发不回去：false（调用方照常开后台会话跑，
    /// 发不回去的在右上角说一声）。run 开头调；测试里的假 runner 也调
    func deliverToOrigin(_ task: TapKiteTask, _ firing: TaskFiring, started: Date, completion: (TaskRunRecord) -> Void) -> Bool {
        guard let origin = task.def.origin,
              let event = Self.originEvent(task: task, firing: firing, now: started, calendar: store.clock.calendar) else { return false }
        let result = deliver(origin, event)
        guard let line = result.line else {
            if case .refused(let why) = result {
                Log.info("任务：「\(TaskStore.clip(task.def.utterance))」发不回建它的那份对话（\(why)）→ 这一次照常在后台跑，结果另放一份")
                notify("自动任务「\(TaskStore.clip(task.def.summary ?? task.def.utterance, 24))」发不回建它的那份对话（\(why)），这一次的结果另放一份")
            }
            return false
        }
        Log.info("任务：「\(TaskStore.clip(task.def.utterance))」\(line)")
        completion(TaskRunRecord(taskID: task.id, started: started, duration: 0, ok: true, summary: line,
                                 reason: firing.reasonWord(at: started), stopReason: "delivered", conversation: origin, outcome: .result))
        return true
    }

    /// 这一轮有结果的话接进哪份对话（nil = 新开一份）、那份对话现在的样子（写前情用）。run 开头调一次；测试里的假 runner 也调
    func threadTarget(_ task: TapKiteTask, _ firing: TaskFiring, now: Date) -> (join: UUID?, earlier: TaskThreadRecord?) {
        let target = TaskThreadRule.target(mode: task.def.thread, state: task.state.thread, reason: firing.reason,
                                           exists: { [threadRecord] in threadRecord($0) != nil }, now: now, calendar: store.clock.calendar)
        switch target {
        case .join(let id):
            return (id, threadRecord(id))
        case .fresh(let why):
            if let why { Log.info("任务：「\(TaskStore.clip(task.def.utterance))」\(why)，这一轮有结果就新开一份对话") }
            return (nil, nil)
        }
    }

    /// 停掉正在跑的（设置页的「停下」）：用户自己停的，停了以后不放回右上角
    func cancel() {
        guard let a = active, !a.done else { return }
        a.cancelled = true
        guard let s = a.session else { finish(a, why: "cancelled"); return }
        s.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak a] in if let self, let a { self.finish(a, why: "cancelled") } }
    }

    private func finish(_ a: Active, why: String, blocked: String? = nil) {
        guard !a.done, active === a else { return }
        a.done = true
        active = nil
        a.watchdog?.cancel()
        let end = TaskRunEnd(why: why, text: a.text, tools: a.toolOrder.compactMap { a.toolTitles[$0] }, sessionID: a.session?.id,
                             answer: Self.answer(a.text, after: a.beforeTools), userStopped: a.cancelled, blocked: blocked, denied: a.denied)
        // 先关会话（keep 的会话关了只是关，不删）：要放回右上角的，接着问时接回的就是它；不留的，conclude 再让后端删掉
        a.session?.close()
        a.session = nil
        conclude(task: a.task, firing: a.firing, agent: a.agent, started: a.started, end: end, filesBefore: a.filesBefore, join: a.join,
                 completion: a.completion)
    }

    /// 收尾：定下这一轮算什么（decide），要放回的存成对话记录、放回右上角，不留记录的让后端删掉会话，交回运行记录。
    /// filesBefore：修任务那一轮开始前任务目录的样子（和现在比，看它改了什么）。
    /// join：有结果的话接进这份对话（开始时按 TaskThreadRule.target 定的；nil = 新开一份）。
    /// finish 调；测试拿假的 TaskRunEnd 直接调（saveConversation、forgetSession、present 换成假的）
    func conclude(task: TapKiteTask, firing: TaskFiring, agent: RewriteAgent, started: Date, end: TaskRunEnd, filesBefore: TaskDirSnapshot? = nil,
                  join: UUID? = nil, completion: (TaskRunRecord) -> Void) {
        let duration = max(0, store.now.timeIntervalSince(started))
        let calendar = store.clock.calendar
        let repairProbe = firing.reason.isProbeRepair
        let repairTask = firing.reason == .repairTask
        let changed = repairTask ? (filesBefore?.changed(to: TaskDirSnapshot.take(store.taskDir(task.id))) ?? []) : []
        var d = Self.decide(task: task, firing: firing, end: end, timeout: timeout, calendar: calendar, changed: changed, now: store.now)
        if let blocked = end.blocked {
            d = TaskRunDecision(outcome: .failed, present: false, summary: blocked, raw: "", error: blocked, verdict: .missing)
        } else if let denied = end.denied {
            let warning = "已拦截：" + denied
            d.summary = warning + "。" + d.summary
            d.raw = warning + "。\n\n" + d.raw
        }
        var conversation: UUID?
        // 接进原来那份对话的：那份开着卡片的话，接好以后怎么在原地重新打开
        var reopen: (() -> Void)?
        var joined = false
        if d.present {
            let question = repairProbe ? "探针坏了，修一下：" + task.def.utterance
                : repairTask ? "连着两次没跑成，查一下、修好再做一遍：" + task.def.utterance : task.def.utterance
            let save = TaskRunSave(task: task, agent: agent, scene: Self.scene(task: task, firing: firing, started: started, calendar: calendar),
                                   question: question, raw: d.raw, tools: end.tools, error: d.error, sessionID: end.sessionID)
            if let join, !repairProbe, !repairTask, let before = threadRecord(join) {
                // 那份对话开着卡片的先让出来（空闲的关掉，接好再打开）；正在跑一轮的接不了
                switch holdConversation(join) {
                case .busy:
                    Log.info("任务：要接的那份对话正在跑一轮，这次另开一份，之后接着新的")
                case .free:
                    joined = appendRound(join, save.round(Self.roundQuestion(firing: firing, started: started, calendar: calendar)))
                case .released(let r):
                    joined = appendRound(join, save.round(Self.roundQuestion(firing: firing, started: started, calendar: calendar)))
                    // 没接成也放回去：照原样重新打开
                    reopen = r
                }
                if joined {
                    conversation = join
                    // 记录改记这一轮的会话了：原来记着的那个没人认领，在后端那边删掉（换过后端的不为它另起一个服务，留着）
                    if let sid = end.sessionID, let old = before.sessionID, old != sid, before.backend == agent.rawValue { forgetSession(agent, old) }
                }
            }
            if conversation == nil { conversation = saveConversation(save) }
            if conversation == nil { Log.info("任务：没开对话记录，这一轮只记进运行记录，放不回右上角") }
            // 之后的几轮接着哪份：接进去的多记一轮；新开的从这一份重新算。修理的那一轮、每次新开的不记
            if let c = conversation, !repairProbe, !repairTask, task.def.thread != .fresh {
                store.updateState(task.id) { s in
                    if joined, s.thread?.conversation == c { s.thread?.rounds += 1 }
                    else { s.thread = TaskThreadState(conversation: c, started: started, rounds: 1) }
                }
            }
        }
        // 没留对话记录（没东西给用户看、不打扰的没跑成、没开对话记录）：后端那边的会话也不留
        if conversation == nil, let sid = end.sessionID { forgetSession(agent, sid) }
        // 来源账本：这一轮改的记忆补上对话记录 id（没留的就空着），看一眼、提交
        if let sid = end.sessionID { MemorySourceHooks.settle(sid, conversation) }
        // 放行档的任务可能改了自己的探针：有改动就提交（只读档只能写 work/，不进 git，不用提交）。
        // 修探针那一轮改的就是探针：提交信息写它自己说的结论（第一行写修好没有、改了什么）。修任务那一轮改了文件也一样（没修好也提交，留个版本好退回）。
        // 只提交这条任务的目录：调度器跑完紧接着可能改定义（自动停用），那是 TapKite 改的，不能算进这个提交
        let name = TaskStore.clip(task.def.utterance)
        if repairTask {
            if !changed.isEmpty { store.commitFiles(by: .agent, what: "修任务「\(name)」：\(d.summary)", only: task.id) }
        } else if (repairProbe || task.def.permission.level == .granted) && (end.sessionID != nil || end.blocked == nil) {
            store.commitFiles(by: .agent, what: repairProbe ? "修探针「\(name)」：\(d.summary)" : "无人值守跑「\(name)」时改了任务目录", only: task.id)
        }
        let verdictNote: String
        switch d.verdict {
        case .malformed(let v): verdictNote = "，标记写坏了（\(TaskStore.clip(v, 40))），按有结果处理"
        case .missing where d.outcome == .result && !repairProbe: verdictNote = "，没写标记，按有结果处理"
        default: verdictNote = ""
        }
        Log.info("任务：无人值守结束「\(name)」（\(end.why)，\(Int(duration)) 秒，\(d.outcome.rawValue)\(verdictNote)"
                 + (changed.isEmpty ? "" : "，改了 \(changed.joined(separator: "、"))") + (d.present ? "" : "，不打扰") + "）")
        completion(TaskRunRecord(taskID: task.id, started: started, duration: duration, ok: d.outcome != .failed, summary: d.summary,
                                 reason: firing.reasonWord(at: started), stopReason: end.why, conversation: conversation,
                                 outcome: d.outcome, error: d.error, partial: d.partial))
        if let warning = end.blocked ?? end.denied.map({ "已拦截：" + $0 }), !end.userStopped,
           firing.reason == .manual || task.state.lastSummary?.hasPrefix(warning) != true {
            notify("定时任务「\(name)」\(warning)")
        }
        // 让出来的卡片重新打开（接进去了的带着新的一轮）；别的照常放回右上角
        if let reopen {
            reopen()
            if let conversation, !joined { present(conversation) }
        } else if let conversation {
            present(conversation)
        }
    }

    /// 写进提示语的「上一次」：重试、修任务那一轮的上一次就是没跑成的那次（提示语里另有交代），拿最近跑成的那次来比有没有变化
    static func previous(for firing: TaskFiring, runs: [TaskRunRecord]) -> TaskRunRecord? {
        switch firing.reason {
        case .retry, .repairTask: return runs.first { $0.outcome != .failed }
        default: return runs.first
        }
    }

    // MARK: 收尾怎么定（纯函数，测试直接调）

    /// 这一轮算有结果 / 没有新情况 / 没跑成，放不放回右上角。
    /// 没跑成的：手动跑的、修探针的当场放回；自动触发的（到点、条件命中、一次性到点、重试）这一次不打扰，交给调度器走失败那条链
    /// （见 TaskRecovery.swift）。修任务那一轮另算（decideRepair）。changed：修任务那一轮改了任务目录里的哪些文件；now：修任务那一轮收尾的时刻
    static func decide(task: TapKiteTask, firing: TaskFiring, end: TaskRunEnd, timeout: TimeInterval, calendar: Calendar,
                       changed: [String] = [], now: Date? = nil) -> TaskRunDecision {
        if firing.reason == .repairTask {
            return decideRepair(task: task, end: end, timeout: timeout, calendar: calendar, changed: changed, now: now ?? Date())
        }
        let repair = firing.reason.isProbeRepair
        let (verdict, text) = parseVerdict(end.text)
        let ok = end.why == "end_turn" && !end.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ok {
            let split = AICardProtocol.split(text)
            // 修探针那一轮改了脚本，每次都放回；说没有新情况、回答里却带了卡片（要用户点的）的，信卡片
            let quiet = !repair && verdict == .quiet && split.ops.isEmpty
            return TaskRunDecision(outcome: quiet ? .nothing : .result, present: !quiet, summary: summary(answerProse(end) ?? split.prose), raw: text,
                                   error: nil, verdict: verdict)
        }
        let whyText = whyText(end.why, timeout: timeout)
        let partial = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 人就在跟前的（手动点的）、修探针的（它改了脚本，用户该知道）当场放回；用户自己停的不放回
        let attended = repair || firing.reason == .manual
        let raw = (partial.isEmpty ? "" : partial + "\n\n") + "这次没有正常结束（\(whyText)）。"
        return TaskRunDecision(outcome: .failed, present: attended && !end.userStopped, summary: "没跑完：" + whyText, raw: raw,
                               error: clip(whyText, 300), verdict: verdict, partial: partial.isEmpty ? nil : clip(partial, 600))
    }

    /// 修任务那一轮怎么收尾：
    /// - TAPKITE-REPAIR: fixed：照 show / quiet 走；改过任务目录里的文件就一定放回，后面接 TapKite 写的一段（之前两次怎么没跑成、改了哪些文件）；
    /// - 写了 failed、没写、写坏：算没跑成（这件事没做成），它的回答后面接汇报卡放回；
    /// - 这一轮自己没正常结束（后端不可用、超时）：TapKite 用手上的事实写汇报。用户自己停的不放回
    static func decideRepair(task: TapKiteTask, end: TaskRunEnd, timeout: TimeInterval, calendar: Calendar, changed: [String], now: Date) -> TaskRunDecision {
        let failures = task.state.recovery?.failures ?? []
        let (verdict, afterResult) = parseVerdict(end.text)
        let (repair, text) = parseRepair(afterResult)
        let ok = end.why == "end_turn" && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ok {
            let split = AICardProtocol.split(text)
            let sum = summary(split.prose)
            if repair.isFixed {
                // 改了文件一定放回：之前两次为什么没成、改了什么，用户该知道
                let quiet = changed.isEmpty && verdict == .quiet && split.ops.isEmpty
                let raw = quiet ? text : text + "\n\n" + TaskNotice.fixedFooter(failures: failures, changed: changed, calendar: calendar)
                return TaskRunDecision(outcome: quiet ? .nothing : .result, present: !quiet, summary: sum, raw: raw, error: nil, verdict: verdict)
            }
            let raw = text + "\n\n" + TaskNotice.afterwards(task) + "\n\n"
                + TaskNotice.taskReportCard(task: task, failures: failures, repairRan: true, calendar: calendar)
            return TaskRunDecision(outcome: .failed, present: true, summary: sum, raw: raw, error: "Agent 查过，没修好", verdict: verdict)
        }
        let whyText = whyText(end.why, timeout: timeout)
        let partial = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if end.userStopped {
            return TaskRunDecision(outcome: .failed, present: false, summary: "没跑完：" + whyText, raw: "", error: clip(whyText, 300), verdict: verdict)
        }
        let me = TaskFailure(at: now, reason: "修任务", kind: .of(end.why), error: clip(whyText, 300), partial: partial.isEmpty ? nil : clip(partial, 600))
        let raw = TaskNotice.taskReportText(task: task, failures: failures, repair: me, calendar: calendar) + "\n\n"
            + TaskNotice.taskReportCard(task: task, failures: failures, repairRan: false, calendar: calendar)
        return TaskRunDecision(outcome: .failed, present: true, summary: "修的那一轮没跑起来：" + whyText, raw: raw,
                               error: clip(whyText, 300), verdict: verdict, partial: me.partial)
    }

    /// 回答里的标记：围栏外单独一行的 TAPKITE-RESULT: show / quiet，最后一个算数；这几行从回答里去掉（不给用户看）。
    /// 模型爱加的修饰都认（加粗、反引号、引用号、列表点、全角冒号、包在一个只有它的代码块里）；值只认 show / quiet，别的算写坏了。
    /// ```tapkite 块里的不看（卡片的 JSON 里不会有它）
    static func parseVerdict(_ text: String) -> (verdict: TaskRunVerdict, text: String) {
        let (value, cleaned) = parseMarker(text, word: "result")
        switch value {
        case nil: return (.missing, cleaned)
        case "show"?: return (.show, cleaned)
        case "quiet"?: return (.quiet, cleaned)
        case let v?: return (.malformed(v), cleaned)
        }
    }

    /// 修任务那一轮的 TAPKITE-REPAIR: fixed / failed（认法和 TAPKITE-RESULT 一样）
    static func parseRepair(_ text: String) -> (verdict: TaskRepairVerdict, text: String) {
        let (value, cleaned) = parseMarker(text, word: "repair")
        switch value {
        case nil: return (.missing, cleaned)
        case "fixed"?: return (.fixed, cleaned)
        case "failed"?: return (.failed, cleaned)
        case let v?: return (.malformed(v), cleaned)
        }
    }

    /// 找围栏外单独一行的 TAPKITE-<word> 标记：返回最后一个的值（小写、去掉修饰；nil = 没写）和去掉这几行的回答
    static func parseMarker(_ text: String, word: String) -> (value: String?, text: String) {
        var verdict: String?
        var out: [Substring] = []
        // 正在一个围栏块里：块的开头在 out 里的位置、是不是 ```tapkite、块里有没有去掉过标记
        var fenceStart: Int?
        var fenceIsTapKite = false, removedInFence = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let start = fenceStart {
                    // 块里只有标记（去掉后只剩空行）：连同这对围栏一起去掉，不留一个空代码块
                    if removedInFence && out[(start + 1)...].allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        out.removeSubrange(start...)
                    } else {
                        out.append(line)
                    }
                    fenceStart = nil
                } else {
                    fenceStart = out.count
                    fenceIsTapKite = AICardProtocol.fenceTags.contains(t.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased())
                    removedInFence = false
                    out.append(line)
                }
                continue
            }
            if !(fenceStart != nil && fenceIsTapKite), let v = markerValue(t, word: word) {
                verdict = v
                if fenceStart != nil { removedInFence = true }
                continue
            }
            out.append(line)
        }
        var cleaned = out.joined(separator: "\n")
        while let c = cleaned.last, c.isWhitespace { cleaned.removeLast() }
        return (verdict, cleaned)
    }

    /// 这一行是不是 TAPKITE-<word> 标记：是就给值（去掉修饰、小写；可能是空的），不是为 nil
    static func markerValue(_ line: String, word: String) -> String? {
        let decor = CharacterSet(charactersIn: "*`_>~#-•·\"'「」【】[]()（） \t")
        let s = line.trimmingCharacters(in: decor).lowercased()
        // 绝大多数行不是标记：先看开头，省得每行都编一次正则
        guard s.hasPrefix("tapkite"),
              let rx = try? Regex("tapkite[\\s_-]*" + word + "(?:\\s*[:：=]\\s*|\\s+|$)(.*)", as: (Substring, Substring).self),
              let m = s.wholeMatch(of: rx) else { return nil }
        return String(m.1).trimmingCharacters(in: decor.union(CharacterSet(charactersIn: "。.!！,，;；")))
    }

    /// 接着的那份对话记录（真的 History）
    static func threadFromHistory(_ id: UUID) -> TaskThreadRecord? {
        guard let rec = History.shared.conversation(id) else { return nil }
        return TaskThreadRecord(turns: rec.turns.map { TaskThreadTurn(user: $0.role == .user, text: $0.text, date: $0.date) },
                                backend: rec.backend, sessionID: rec.sessionId)
    }

    /// 追加成那份对话的新一轮（真的 History）：开头那句「又跑了一次」、这一轮的回答；记录改记这一轮的会话（接着问接回的是它）。
    /// 对话记录关了的不接（那份旧记录留着不动）
    static func appendToHistory(_ id: UUID, _ s: TaskRunSave) -> Bool {
        guard Settings.shared.keepHistory, History.shared.conversation(id) != nil else { return false }
        History.shared.appendTurn(id, ConversationTurn(role: .user, text: s.question))
        History.shared.appendTurn(id, ConversationTurn(role: .assistant, text: AICardProtocol.split(s.raw).prose, tools: s.tools,
                                                       error: s.error, raw: s.raw))
        if let sid = s.sessionID { History.shared.setSession(id, backend: s.agent.rawValue, sessionId: sid) }
        return true
    }

    /// 存成对话记录（真的 History）
    static func saveToHistory(_ s: TaskRunSave) -> UUID? {
        guard let id = History.shared.startConversation(agent: s.agent.displayName, app: appName, scene: s.scene, fieldText: nil,
                                                        question: s.question) else { return nil }
        History.shared.appendTurn(id, ConversationTurn(role: .assistant, text: AICardProtocol.split(s.raw).prose, tools: s.tools,
                                                       error: s.error, raw: s.raw))
        if let sid = s.sessionID { History.shared.setSession(id, backend: s.agent.rawValue, sessionId: sid) }
        return id
    }

    // MARK: 提示词与文字（纯函数，测试直接调）

    /// previous：这条任务上一次的运行记录（有就写进去：和上次比有没有变化，是判断要不要拿给用户看的依据之一）
    /// earlier：这一轮的结果要接进去的那份对话现在的样子（nil = 新开一份）：之前几轮写进提示语，见 earlierLines
    static func prompt(task: TapKiteTask, firing: TaskFiring, workDir: URL, now: Date, calendar: Calendar, previous: TaskRunRecord? = nil,
                       earlier: TaskThreadRecord? = nil) -> String {
        switch firing.reason {
        case .repairProbe(let error):
            return repairPrompt(task: task, error: error, taskDir: workDir.deletingLastPathComponent(), calendar: calendar)
        case .repairTask:
            return TaskRepairBrief.taskPrompt(task: task, taskDir: workDir.deletingLastPathComponent(), workDir: workDir, calendar: calendar, previous: previous)
        default:
            break
        }
        let d = task.def
        var parts: [String] = []
        parts.append("【定时任务】这是 TapKite 按用户设好的任务自动发起的一轮。用户现在可能不在电脑前，不会回答问题：自己判断、做完，最后写清结果，等用户回来看。")
        parts.append("用户当时说的：「\(d.utterance)」")
        parts += contextLines(d)
        var why = "触发方式：\(d.trigger.summary(calendar: calendar))。"
        switch firing.reason {
        case .schedule(let due):
            if firing.lateness(at: now) > TaskFiring.catchUpAfter {
                why += "这一次本该在 \(stamp(due, calendar)) 跑，电脑睡着、TapKite 没开或一直有对话在跑，错过了，现在（\(stamp(now, calendar))）补跑一次：按现在的情况做这一次就行，不用把错过的每一次都补上。"
            } else {
                why += "这一次是 \(stamp(now, calendar)) 按时触发的。"
            }
        case .manual:
            why += "这一次是用户手动让它现在（\(stamp(now, calendar))）跑的。"
        case .condition(let hit):
            if let filter = d.trigger.probe?.filter, let skipped = hit.unfiltered {
                // 筛选那一步没判成，监视器当作通过交了下来（宁可多叫一次）：这一道由 Agent 自己补上
                why += "这一次是条件命中（探针在本机查到了新东西）。本该先按「\(filter)」筛一道，这次没筛成（\(clip(skipped, 120))）：先按这句标准自己判断一遍，都不值得处理就第一行写「没有新情况」和为什么，最后标 quiet，不用往下做。"
            } else {
                why += "这一次是条件命中（探针在本机查到了新东西" + (d.trigger.probe?.filter.map { "，也过了「\($0)」这一道筛选" } ?? "") + "）。"
            }
            why += hitText(hit)
            if d.trigger.probe?.stopAfterHit == true {
                why += "\n这条任务只等这一次：这一轮标 show，TapKite 就停用它；条件其实还没满足（探针误报了）就标 quiet，接着盯。"
            }
        case .retry(let hit):
            // 第一次没跑成、过了一会儿再来：说清这是重试、上次怎么没成，让它按现在的情况做完，不用替上次道歉或解释
            let first = task.state.recovery?.failures.first
            why += "这一次是重试：" + (first.map { "\(stamp($0.at, calendar)) 那一次（\($0.reason)）没跑成（\(clip($0.line, 200))），" } ?? "上一次没跑成，")
                + "TapKite 隔了一会儿再跑一次。很多失败是一时的（断网、后端没登录、电脑刚睡醒）：按现在的情况把这件事做完就行；还是做不成，就写清楚卡在哪一步。"
            if let hit {
                why += "\n那一次是条件命中（探针在本机查到了新东西），要处理的还是这些：" + hitText(hit)
                if d.trigger.probe?.stopAfterHit == true {
                    why += "\n这条任务只等这一次：这一轮标 show，TapKite 就停用它；条件其实还没满足（探针误报了）就标 quiet，接着盯。"
                }
            }
        case .repairProbe, .repairTask:
            break   // 上面已经换成修理的提示语
        }
        parts.append(why)
        if let p = previous {
            let said = p.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            switch p.outcome {
            case .failed: parts.append("上一次（\(stamp(p.started, calendar))）没跑成：\(clip(p.error ?? said, 200))。")
            case .result, .nothing: if !said.isEmpty { parts.append("上一次（\(stamp(p.started, calendar))）的结论：「\(clip(said, 200))」。和它比有没有变化，是判断要不要拿给用户看的依据之一。") }
            }
        }
        if let earlier, let lines = earlierLines(earlier, calendar: calendar) {
            parts.append("""
            这一轮的结果会接在这条任务之前的结果后面，用户回来看到的是同一份连着的对话。那份对话里已经有的（旧的在前）：
            \(lines)
            对照着做：报过的不要原样再报一遍，只说新的和有变化的；用户在那份对话里提过的要求（哪类不用再提、要怎么写）照办。上面只是每一句的开头，你看不到之前几轮查过什么：要用到细节就自己再查。
            """)
        }
        parts.append(d.permission.agentRules(workDir: workDir.path))
        parts.append("""
        最后的回答：第一行用一句话写结论（这一行会当作这次运行的摘要列在任务记录里，比如「有 2 个新 issue，都打好了标签」「没有新 issue，最新的还是 #45」），后面写细节。
        要用户决定的事（要不要发出去、选哪个方案）不要替用户做：做到动手之前为止，写成确认卡，等用户回来点。
        回答的最后单独写一行标记，告诉 TapKite 这一轮要不要拿给用户看。二选一，原样照抄，不加粗、不放进代码块：
        \(marker): show
        \(marker): quiet
        - show：有要用户决定或处理的事；用户说过每次都要告诉他（「每天告诉我……」「跑完说一声」「提醒我……」）；和上次比有了变化（多了新的、数字变了、状态变了）。TapKite 把这一轮收在右上角等用户看。
        - quiet：查过了，没有新情况，也没有要用户做的。TapKite 只把第一行那句结论记进这条任务的运行记录，不打扰用户。
        - 拿不准就写 show。标记只在这次回答的末尾写一次，用户之后接着问时不用再写。
        """)
        return parts.joined(separator: "\n\n")
    }

    /// 带进提示语的前情最多几句、每句最多几个字（它报过的 / 用户说过的）、一共最多几个字
    static let earlierTurns = 12
    static let earlierAnswer = 320
    static let earlierSaid = 400
    static let earlierTotal = 3600

    /// 那份对话里之前的几句，一句一行（旧的在前）：它报过什么（开头那一段）、用户在里面说过什么、在卡片上点过什么。
    /// 第一句是任务的原话（提示语开头已经有了）、「又跑了一次」那几句只是分隔，都不写。没有可写的为 nil
    static func earlierLines(_ rec: TaskThreadRecord, calendar: Calendar) -> String? {
        var lines: [String] = []
        for (i, t) in rec.turns.enumerated() {
            let text = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let at = stamp(t.date, calendar)
            if t.user {
                if i == 0 || isRoundQuestion(text) { continue }
                // 卡片上点的按钮、Agent 自己开的一轮：不是用户开口说的，照实写是什么
                lines.append(AICardReplay.notSaidByUser(text) ? "- \(at) \(clip(text, earlierSaid))" : "- \(at) 用户说：「\(clip(text, earlierSaid))」")
            } else {
                let one = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
                lines.append("- \(at) 你报过：\(clip(one, earlierAnswer))")
            }
        }
        guard !lines.isEmpty else { return nil }
        // 留最后几句；还超的从旧的丢起
        var kept = Array(lines.suffix(earlierTurns))
        while kept.count > 1, kept.reduce(0, { $0 + $1.count }) > earlierTotal { kept.removeFirst() }
        let dropped = lines.count - kept.count
        return (dropped > 0 ? "（更早的 \(dropped) 句没有列）\n" : "") + kept.joined(separator: "\n")
    }

    /// 接进原来那份对话的一轮，开头那句（对话记录里是一句「用户的话」，其实不是用户说的：AICardReplay.notSaidByUser 按开头认，改说法要两边一起改）
    static let roundPrefix = "自动任务又跑了一次"
    static func roundQuestion(firing: TaskFiring, started: Date, calendar: Calendar) -> String {
        "\(roundPrefix)（\(firing.reasonWord(at: started)) · \(stamp(started, calendar))）"
    }
    static func isRoundQuestion(_ text: String) -> Bool { text.hasPrefix(roundPrefix) }

    /// 发起时的上下文：在哪个应用里说的、手指按着的文字、建任务时记下的说明（到点跑、修任务的提示语都带上）
    static func contextLines(_ d: TaskDefinition) -> [String] {
        var parts: [String] = []
        if let c = d.context, c.app != nil || c.excerpt != nil {
            var s = "说这句话时" + (c.app.map { "在「\($0)」里" } ?? "")
            if let e = c.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
                s += "，手指按着的地方写着：\n" + clip(e, 1200).split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
            }
            parts.append(s)
        }
        if let n = d.context?.note?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            parts.append("建任务时记下的说明（原话里指的是什么）：\(clip(n, 1200))")
        }
        return parts
    }

    /// 条件命中交来的东西：探针说的、新出现的条目（最多列 20 条）。每段前面带换行，直接接在一句话后面
    static func hitText(_ hit: TaskConditionHit) -> String {
        var s = ""
        if let n = hit.note, !n.isEmpty { s += "\n探针说：\(clip(n, 500))" }
        if !hit.items.isEmpty {
            s += "\n新出现的：\n" + hit.items.prefix(20).map { "- " + clip($0, 500) }.joined(separator: "\n")
            if hit.items.count > 20 { s += "\n- …另有 \(hit.items.count - 20) 项" }
        }
        return s
    }

    /// 修探针那一轮的提示语：探针在哪、怎么跑、约定是什么、最后的报错；只能改任务目录，修不好写清楚要用户做什么。
    /// 开头、探针的约定、试跑的规矩、能改哪里、修不好怎么办这几段和修任务共用（TaskRepairBrief）
    static func repairPrompt(task: TapKiteTask, error: String, taskDir: URL, calendar: Calendar) -> String {
        let d = task.def
        return """
        \(TaskRepairBrief.opening("修探针", "用户设的一条条件任务的探针坏了"))

        \(TaskRepairBrief.taskLine(d))
        触发方式：\(d.trigger.summary(calendar: calendar))
        \(TaskRepairBrief.probeLines(d, taskDir: taskDir))
        它连续出错了好几次（TapKite 已经放慢了重试），最后一次的报错：\(clip(error, 600))

        要做的：找出原因、改好探针脚本，用同样的工作目录和环境变量自己跑一遍，确认最后一行符合约定。
        - \(TaskRepairBrief.trialRule(taskDir: taskDir))
        - \(TaskRepairBrief.boundary(taskDir: taskDir))
        - \(TaskRepairBrief.giveUp)

        最后的回答：第一行用一句话写结论（修好了、改了什么，或者没修好、为什么；这一行会当作这次的摘要和提交信息），后面写改了哪个文件、哪几处、为什么，以及你自己跑的那一次输出的最后一行。
        """
    }

    /// 对话记录里「当时的场景」一栏：接着问时 Agent 看得到这是哪条任务、哪一次
    static func scene(task: TapKiteTask, firing: TaskFiring, started: Date, calendar: Calendar) -> String {
        let d = task.def
        var s = "定时任务：\(d.trigger.summary(calendar: calendar))，\(d.permission.summary)\n这一次：\(firing.reasonWord(at: started)) \(stamp(started, calendar))\n任务 id：\(d.id.uuidString)"
        if case .repairProbe(let error) = firing.reason { s += "\n探针最后的报错：\(clip(error, 300))" }
        // 重试、修任务：之前那几次怎么没跑成，接着问时 Agent 看得到
        switch firing.reason {
        case .retry, .repairTask:
            if let fs = task.state.recovery?.failures, !fs.isEmpty {
                s += "\n之前没跑成：" + fs.map { "\(stamp($0.at, calendar)) \($0.reason)（\(clip($0.line, 160))）" }.joined(separator: "；")
            }
        default:
            break
        }
        if let app = d.context?.app { s += "\n创建时在：\(app)" }
        if let e = d.context?.excerpt, !e.isEmpty { s += "\n创建时按住处的文字：\(clip(e, 600))" }
        if let n = d.context?.note, !n.isEmpty { s += "\n建任务时记下的说明：\(clip(n, 600))" }
        return s
    }

    /// 最后一次工具调用之后写的那一段（before：那次调用开始时已经写到的）。之前写的是过程里的话（「先看一下…」），不是结论：
    /// 摘要以前取整段回答的第一句，取到的常常是开头那句过程。没用过工具、之后没再写字、前后对不上：nil（整段都算）
    static func answer(_ text: String, after before: String) -> String? {
        guard !before.isEmpty, text.hasPrefix(before) else { return nil }
        let tail = String(text.dropFirst(before.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? nil : tail
    }

    /// 取摘要用的那一段：最后的回答去掉标记和卡片块以后的文字（没有、去掉以后是空的：nil）
    static func answerProse(_ end: TaskRunEnd) -> String? {
        guard let a = end.answer else { return nil }
        let prose = AICardProtocol.split(parseRepair(parseVerdict(a).1).1).prose.trimmingCharacters(in: .whitespacesAndNewlines)
        return prose.isEmpty ? nil : prose
    }

    // MARK: 发回建它的那份对话（纯函数，测试直接调）

    /// 那份对话里看得见的那一行的两种开头（AICardReplay.notSaidByUser 按开头认，改说法要两边一起改）
    static let eventHitPrefix = "自动任务有新情况"
    static let eventDuePrefix = "自动任务到点了"

    /// 这一次该不该发回建它的那份对话、发什么。去向不是 origin、没记着是哪份对话、修探针 / 修任务的那一轮：nil（照常在后台跑）
    static func originEvent(task: TapKiteTask, firing: TaskFiring, now: Date, calendar: Calendar) -> TaskOriginEvent? {
        let d = task.def
        guard d.thread == .origin, d.origin != nil else { return nil }
        let hit: TaskConditionHit?
        switch firing.reason {
        case .repairProbe, .repairTask: return nil
        case .condition(let h): hit = h
        case .retry(let h): hit = h
        case .schedule, .manual: hit = nil
        }
        let name = clip((d.summary ?? d.utterance).trimmingCharacters(in: .whitespacesAndNewlines), 60)
        let question = (hit != nil ? eventHitPrefix : eventDuePrefix) + "：" + name
        var parts: [String] = []
        parts.append("【自动任务 · 发回这份对话】这是 TapKite 按你在这份对话里建的任务自动发来的，不是用户说的话。用户现在可能不在电脑前：自己判断、接着办，办完写清结果，等他回来看。")
        parts.append("任务：「\(name)」。用户当时说的：「\(d.utterance)」")
        if let n = d.context?.note, !n.isEmpty { parts.append("建任务时你记下的说明：\(clip(n, 1200))") }
        var why = "触发方式：\(d.trigger.summary(calendar: calendar))。"
        if let hit {
            why += "这一次是条件命中（\(stamp(now, calendar))，探针在本机查到了新东西" + (d.trigger.probe?.filter.map { "，也过了「\($0)」这一道筛选" } ?? "") + "）。"
            why += hitText(hit)
        } else if firing.reason == .manual {
            why += "这一次是用户手动让它现在（\(stamp(now, calendar))）跑的。"
        } else {
            why += "这一次是 \(stamp(now, calendar)) 到点触发的。"
        }
        parts.append(why)
        if d.permission.level == .granted {
            parts.append("建这条任务时用户放行了：\(d.permission.grant ?? "（没写放行什么）")。放行范围内的可以直接做，做了什么逐条写清楚；范围以外的对外动作（发消息、提交、推送、删除）先写成卡片等用户点。")
        } else {
            parts.append("建这条任务时用户没有另外放行什么：只看、只在本机改的照常做；对外的动作（发消息、提交、推送、删除）做到动手之前为止，写成卡片等用户点。")
        }
        parts.append("""
        怎么接：你手上正有事在做，就做完眼前这一步再处理它，不用停下重来，也不要把正在做的丢下。它和你正在办的是同一件事的新情况：先对照这份对话里已经做过、报过的，只处理新的和有变化的。
        查过了没有要用户知道的新情况：一两句说明就行。
        """)
        return TaskOriginEvent(question: question, prompt: parts.joined(separator: "\n\n"), busy: d.busy)
    }

    /// 回答的第一句当摘要（去掉 Markdown 记号）
    static func summary(_ prose: String, limit: Int = 80) -> String {
        for line in prose.split(whereSeparator: \.isNewline) {
            var s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("```") { continue }
            while let f = s.first, "#>-*•".contains(f) || f == " " { s.removeFirst() }
            s = s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
            if s.isEmpty { continue }
            return clip(s, limit)
        }
        return "（没有写结论）"
    }

    static func whyText(_ why: String, timeout: TimeInterval) -> String {
        switch why {
        case "end_turn": return "回答是空的"
        case "cancelled": return "停掉了"
        case "timeout": return "超过 \(Int(timeout / 60)) 分钟没做完，停掉了"
        case "max_tokens": return "回答太长被截断了"
        case "refusal": return "Agent 拒绝了"
        default: return why.hasPrefix("error：") ? String(why.dropFirst("error：".count)) : why
        }
    }

    /// 提示语、汇报里的时刻：12月3日 09:00
    static func stamp(_ d: Date, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: d)
    }

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
}

// MARK: - 权限档

extension TaskPermission {
    /// 交给 Agent 的规矩（无人值守运行的提示词里）
    func agentRules(workDir: String) -> String {
        let readOnly = "可以读文件、查网页、跑只看不改的命令；要留下来的文件只能写在 \(workDir)（这条任务自己的工作目录）；不要改别处的文件，不要对外做动作（发消息、发邮件、提交或推送代码、下单、删除、改设置、替用户在别的应用里操作）"
        switch level {
        case .readOnly:
            return "【权限：只读】这条任务按默认的只读档运行：\(readOnly)。需要这些动作才能完成的，做到动手之前为止，在回答里写清楚要用户决定什么。"
        case .granted:
            return "【权限：用户放行】用户创建这条任务时明确放行了：\(grant ?? "（没写放行什么）")。放行范围内的动作可以直接做，做了什么在回答里逐条写清楚；范围以外的照只读档：\(readOnly)，需要的话写清楚等用户决定。"
        }
    }
}

/// 只核对后端实际转交的操作。只选单次授权，拒绝时也不能替用户写入永久设置。
enum TaskPermissionPolicy {
    static func review(_ req: AgentPermissionRequest, permission: TaskPermission, workDir: URL) -> (id: String?, denied: String?) {
        guard Set(req.options.map(\.id)).count == req.options.count, req.options.allSatisfy({ !$0.id.isEmpty }) else {
            return (nil, "服务返回的授权选项不明确")
        }
        func deny(_ why: String) -> (String?, String?) {
            (req.options.first { $0.kind == "reject_once" }?.id, why)
        }
        guard let once = req.options.first(where: { $0.kind == "allow_once" }) else {
            return deny("服务没有提供单次授权")
        }
        let targets = req.dreamTargets
        guard targets?.switchesMode != true else { return deny("后台不能更改权限模式") }
        // 具体放行范围由任务说明传给服务。TapKite 不能从自然语言授权中推导命令或路径。
        if permission.level == .granted { return (once.id, nil) }
        guard targets?.disallowed != true, targets?.ambiguousTaskInput != true else {
            return deny("只读任务无法核实这次工具请求")
        }
        let edit = req.kind == .edit || targets?.requestsEdit == true
        let execute = req.kind == .execute || targets?.requestsCommand == true
        if let kind = targets?.requestedKind, !["edit", "delete", "move", "execute", "read", "search", "fetch", "think"].contains(kind) {
            return deny("只读任务无法核实这个工具的用途")
        }
        if edit && execute { return deny("同一请求混合了写文件和执行命令") }
        if edit {
            // 不从可读标题或压缩过的输出推断写入目标。协议里所有分次上报的位置都要核对。
            let paths = targets?.paths ?? Set([req.detail].compactMap { $0 })
            guard !paths.isEmpty, targets?.requestsMove != true || paths.count >= 2,
                  paths.allSatisfy({ inside($0, workDir) }) else {
                return deny("写入位置不明或超出了这条任务的目录")
            }
        } else if execute {
            let command = targets == nil ? req.detail : targets?.taskCommand
            guard let command, readOnlyCommand(command) else { return deny("无法确认命令只做查询") }
        } else if ![.read, .search, .fetch, .think].contains(req.kind) {
            return deny("只读任务不能使用这个工具")
        }
        return (once.id, nil)
    }

    static func choose(_ req: AgentPermissionRequest, permission: TaskPermission, workDir: URL) -> String? {
        review(req, permission: permission, workDir: workDir).id
    }

    static func choose(kind: AgentToolKind, detail: String?, options: [(id: String, name: String, kind: String)],
                       permission: TaskPermission, workDir: URL) -> String? {
        choose(AgentPermissionRequest(title: "", detail: detail, kind: kind, options: options), permission: permission, workDir: workDir)
    }

    /// 只认列明的完整查询及参数。不给 shell 复合语法、重定向、变量替换或未知参数放行。
    static func readOnlyCommand(_ command: String) -> Bool {
        guard command.utf8.count <= 1024 else { return false }
        let words = command.split(separator: " ").map(String.init)
        switch words {
        case ["pwd"], ["date"], ["ls"], ["ls", "-a"], ["ls", "-l"], ["ls", "-la"],
             ["git", "status"], ["git", "status", "--short"], ["git", "branch", "--show-current"],
             ["git", "rev-parse", "HEAD"], ["git", "worktree", "list"],
             ["gh", "issue", "list"], ["gh", "pr", "list"]:
            return true
        default:
            guard words.starts(with: ["git", "log"]) else { return false }
            return words.dropFirst(2).allSatisfy { arg in
                ["--oneline", "--stat", "--name-only", "--no-merges"].contains(arg)
                    || arg.wholeMatch(of: #/-[1-9][0-9]{0,3}/#) != nil
            }
        }
    }

    /// 先核实目录本身，再逐段检查。新文件允许不存在，不能经过链接、硬链接或 ..。
    static func inside(_ path: String, _ dir: URL) -> Bool {
        let target = path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
        guard !target.contains("\0"), !target.contains(where: \.isNewline),
              target.hasPrefix("/"), let full = realpath(dir.path, nil) else { return false }
        defer { free(full) }
        let base = String(cString: full)
        var names = [base]
        if base.hasPrefix("/private/var/") || base.hasPrefix("/private/tmp/") {
            names.append(String(base.dropFirst("/private".count)))
        }
        var info = stat()
        guard names.contains(dir.path), lstat(base, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              let prefix = names.first(where: { target.hasPrefix($0 + "/") }) else { return false }
        let parts = target.dropFirst(prefix.count + 1).split(separator: "/")
        guard !parts.isEmpty, parts.count <= 128 else { return false }
        var partPath = base
        for (index, part) in parts.enumerated() {
            guard part != "..", part != "." else { return false }
            partPath += "/" + part
            if lstat(partPath, &info) == 0 {
                if index < parts.count - 1 {
                    guard info.st_mode & S_IFMT == S_IFDIR else { return false }
                } else if info.st_mode & S_IFMT != S_IFREG || info.st_nlink != 1 { return false }
            } else if errno != ENOENT { return false }
        }
        return true
    }
}
