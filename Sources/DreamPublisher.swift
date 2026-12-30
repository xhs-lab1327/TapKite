// 收尾落盘：日报、周报、对话记录、记账
import Foundation

/// 一轮收尾交出来的
struct DreamDelivered {
    /// 存下的对话记录（没开「保存语音与对话记录」为 nil）
    var record: UUID?
    /// 记好账的整理状态（pendingReport 已经换成这一份）
    var state: DreamState
    var name: String
    var markdown: String
    /// 存进对话记录的原文（开头的关键几行 + 卡片）
    var raw: String
    var weekly: String?
    /// 文档结构、文档和卡片的一致性有问题的地方（空 = 没问题）
    var problems: [String]
    var report: DailyReport
}

enum DreamPublisher {
    /// 收尾：算日报（conclude）→ 周报 → 文档和卡片 → 对一遍 → 存对话记录 → 落盘文档和元信息 → 记账。
    /// history、store 交进来：测试用临时目录里的，不碰用户真的对话记录。
    /// beforeSave 在发布前复核。抛错即放弃发布，返回 false 时只留报告，不建对话。
    static func deliver(plan: DreamRoundPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                        memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                        agent: RewriteAgent?, state: DreamState, history: History, store: ReportStore, budget: DreamBudget,
                        withoutAgent: Bool, now: Date, repairs: [String] = [], remarks: [String] = [],
                        beforeSave: () throws -> Bool) rethrows -> DreamDelivered {
        var st = state
        let name = store.nextDailyName(for: plan.now)
        // 上一份还没看：新的一份取代它成为「回来时打开的那一份」，旧的还在整理记录里；旧的里没处理的事，这一份照样按记录接着列
        let replaced = st.pendingReport.flatMap { id in store.list().first { $0.meta.conversation == id && $0.meta.kind == .daily } }
            .map { DreamReplaced(name: $0.meta.name, done: $0.meta.done.count) }
        let input = DreamWrapUpInput(plan: plan, name: name, output: output, before: before, after: after, stats: stats,
                                       memoryFiles: memoryFiles, drafts: drafts, doneMatters: st.doneMatters ?? [:], replaced: replaced,
                                       exists: { history.conversation($0) != nil }, record: { history.conversation($0) },
                                       budget: budget, withoutAgent: withoutAgent, repairs: repairs, remarks: remarks)
        var result = DreamWrapUp.conclude(input, reads: DreamMemoryFiles.reads())
        // 周报：每周第一次整理成功时，出上一周的
        var weeklyCards: [[String: Any]] = []
        var weeklyDoc: (String, ReportMeta)?
        if let w = plan.weekly {
            let wr = DreamWeekly.build(name: w.name, start: w.start, end: w.end, matters: Array(after.values),
                                       dailies: store.metas(.daily, from: w.start, to: w.end), open: result.meta.todo,
                                       exists: { history.conversation($0) != nil }, extra: result.report.work, extraProjects: result.report.projects)
            weeklyCards = DreamWeekly.cards(wr)
            var ws = DreamStats()
            ws.touched = wr.matters.count; ws.done = wr.done.count; ws.stuck = wr.stuck.count; ws.dailies = wr.dailies.count
            weeklyDoc = (DreamReportText.weekly(wr), ReportMeta(kind: .weekly, name: wr.name, date: plan.now, conversation: nil, session: nil,
                                                                headline: "这一周 \(wr.matters.count) 件事项有进展，办完 \(wr.done.count) 件，还卡着 \(wr.stuck.count) 件",
                                                                summary: "周报 \(wr.name)", stats: ws, notes: [], done: wr.done))
            result.report.weekly = w.name
        }
        let markdown = DreamReportText.daily(result.report)
        // 周报那张接在日报入口后面
        var cards = DreamReportCards.daily(result.report)
        if !weeklyCards.isEmpty, let i = cards.firstIndex(where: { ($0["id"] as? String) == "dream-report" }) { cards.insert(contentsOf: weeklyCards, at: i + 1) }
        var raw = DreamSayRules.prose(result.report) + "\n\n" + cards.map(DreamReportCards.block).joined(separator: "\n\n")
        if let undo { raw += "\n\n" + undo }
        let title = DreamText.title(now: plan.now) + (plan.weekly.map { " · 附周报 \($0.name)" } ?? "")
        // 落盘那一刻拿这一轮的卡片和文档对一遍：卡片照这份记录重放（AICardReplay），就是卡片外壳 / 设置页会画的那组
        let shown = AICardReplay.replay([.init(user: true, text: title), .init(user: false, text: raw)], states: [:]).cards
        var problems = DreamReportText.validate(markdown) + DreamReportText.consistency(markdown, cards: shown)
            + DreamReportText.consistency(markdown, meta: result.meta).map { "元信息：" + $0 }
        if let w = weeklyDoc { problems += DreamReportText.validate(w.0, kind: .weekly).map { "周报：" + $0 } }
        if !problems.isEmpty { Log.info("后台整理：日报自检有问题：" + problems.joined(separator: "；")) }
        // 同步写入前最后核对一次，不先保存历史再尝试删除。
        let keepHistory = try beforeSave()
        // 存成对话记录：卡片和卡片状态只在这里（设置页凭记录 id 来取）
        var record: UUID?
        if keepHistory, let id = history.startConversation(agent: agent?.displayName ?? "TapKite", app: MemoryDream.appName, scene: nil, fieldText: nil, question: title) {
            record = id
            history.appendTurn(id, ConversationTurn(role: .assistant, text: AICardProtocol.split(raw).prose, raw: raw))
            if let agent, let session { history.setSession(id, backend: agent.rawValue, sessionId: session) }
        }
        var meta = result.meta
        meta.conversation = record
        meta.session = record == nil ? nil : session
        meta.weekly = plan.weekly?.name
        store.save(markdown: markdown, meta: meta)
        if var w = weeklyDoc {
            w.1.conversation = record
            w.1.session = meta.session
            store.save(markdown: w.0, meta: w.1)
            st.lastWeekly = w.1.name
        }
        Log.info("后台整理：日报 daily/\(name).md（要你接着办 \(result.report.todo.count) 件、今天做了 \(result.report.work.count) 件、办完 \(result.report.done.count) 件）"
                 + (plan.weekly.map { "，周报 weekly/\($0.name).md" } ?? "") + "。" + DreamRunNotes.runLine(result.report.stats))
        // 记账：判断、列过的、办完的事项、水位线
        st.lastRun = now
        st.attempts = nil
        if let w = plan.maxUpdated { st.watermark = w }
        st.carry = DreamCarryRules.nextMarks(st.carry ?? [:], all: history.conversations, displayed: result.displayed, held: plan.held + result.held,
                             verdicts: result.verdicts, now: now)
        st.doneMatters = result.doneMatters
        if let e = plan.external { st.externalSince = e.until }
        // 找过你的：这一轮真查了才挪到这一轮开始的那一刻（没查成的下一轮从原来的地方接着看）
        if result.report.inboxScanned { st.inboxSince = plan.now }
        // 问过「留不留」的候选：一条只问一次（最多记 200 条）
        if !plan.sweep.stale.isEmpty { st.askedCandidates = Array(((st.askedCandidates ?? []) + plan.sweep.stale).suffix(200)) }
        // 建议过的自动任务：记下来，之后不再提（建没建都算提过）
        if !result.report.taskIdeas.isEmpty {
            let marks = result.report.taskIdeas.map { DreamTaskIdeaMark(key: $0.key, what: $0.what, at: plan.now) }
            st.suggestedTasks = Array(((st.suggestedTasks ?? []) + marks).suffix(DreamTaskIdeaMark.keep))
        }
        if let record { st.pendingReport = record }
        return DreamDelivered(record: record, state: st, name: name, markdown: markdown, raw: raw, weekly: plan.weekly?.name,
                             problems: problems, report: result.report)
    }
}
