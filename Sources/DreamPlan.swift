// 这一轮做什么（纯函数）
import Foundation

/// 用户点过「不用了」的一件（给模型认「换了个对话的同一件事」用，编号 D1、D2……）
struct DreamDismissedRef: Equatable {
    var key: String
    var conv: UUID
    var title: String
    var at: Date
}

struct DreamRoundPlan {
    enum Mode: Equatable { case nothing, tapkiteOnly, agent }
    var mode: Mode
    var now: Date
    var since: Date
    /// 上次整理以来的新对话（给摘录、整理记忆和事项）
    var fresh: [ConversationRecord]
    /// 交给模型细看的没办完的事（编号 C1、C2……按先后）
    var reviewed: [DreamCarryItem]
    /// 超过细看件数、事实成立的：日报里按记录列出（「这次没细看」）
    var overflow: [DreamCarryItem]
    /// 超过细看件数、只有字面线索的：这次不列，下一轮接着排
    var held: [DreamCarryItem]
    /// 到了该核实的事项（TapKite 挑的，最多 maxChecks 件）
    var due: [Matter]
    /// 整理前的全部事项
    var matters: [Matter]
    var dismissed: [DreamDismissedRef]
    /// 这一轮要不要出周报（覆盖的那一周）
    var weekly: (name: String, start: Date, end: Date)?
    /// 新对话里最晚的更新时间（正常结束后挪水位线）
    var maxUpdated: Date?
    /// 其它项目这段时间的摘录（设置里关着为 nil；开着、没有活动是空的）
    var external: AgentActivity? = nil
    /// 「找过你的」从哪一刻看起（上次真查到的那一刻；最多回看 DreamBudget.inboxDays 天，第一次看 inboxFirstDays 天）；
    /// nil = 这一轮不查（设置里关了、不开会话的那种）
    var inboxSince: Date? = nil
    /// 该收短的记忆 / 现状（TapKite 按字数挑的，写进 tidy.md；空 = 这一轮没有）
    var tidy: [DreamTidyTarget] = []
    /// 候选里该清的：已经采用成技能的（让模型去掉那一行）、只出现过一次放了很久的（日报里问一句）
    var sweep = DreamCandidateSweep()
    /// 现在启用着的自动任务，一条一行（做什么 + 什么时候）：写进 ideas.md，已经有的不再建议
    var tasks: [String] = []
    /// 之前在日报里建议过的自动任务：写进 ideas.md，不再提
    var pastIdeas: [DreamTaskIdeaMark] = []
    /// 摘录里标了「可以查证」的项目有几个（只读核实的预算按它另加）
    var verifiable: Int { external?.projects.filter(\.verify).count ?? 0 }

    func key(_ i: Int) -> String { "C\(i + 1)" }
    var keyed: [(key: String, item: DreamCarryItem)] { reviewed.enumerated().map { (key($0.offset), $0.element) } }
}

enum DreamPlanRules {
    /// hadDaily：那一段时间里出过日报没有（只在要不要出周报时问一次）；skip：不整理哪些来源的对话
    static func plan(all: [ConversationRecord], state st: DreamState, matters: [Matter], now: Date, budget: DreamBudget,
                     hadDaily: (Date, Date) -> Bool, external: AgentActivity? = nil, inbox: Bool = true, skip: Set<String>) -> DreamRoundPlan {
        let since = st.watermark ?? now.addingTimeInterval(-7 * 86400)
        let fresh = Array(all.filter { c in
            c.updated > since && !skip.contains(c.app ?? "") && c.turns.contains { $0.role == .assistant }
        }.sorted { $0.updated < $1.updated }.suffix(60))
        let open = DreamCarryRules.openItems(all, marks: st.carry ?? [:], since: since, now: now, skip: skip)
        let reviewed = Array(open.prefix(budget.reviewLimit))
        let rest = open.dropFirst(budget.reviewLimit)
        let today = DreamDates.day(now)
        let due = Array(MatterStore.due(matters, today: today).prefix(budget.maxChecks))
        // 用户点过「不用了」的（最近的 10 件）：模型认「换了个对话的同一件」
        let horizon = now.addingTimeInterval(-Double(DreamCarryRules.lookbackDays) * 86400)
        var refs: [DreamDismissedRef] = []
        for (k, m) in st.carry ?? [:] {
            guard let at = m.dismissed ?? (m.verdict == "dismissed" ? m.resolved : nil), at > horizon,
                  let id = UUID(uuidString: k), let c = all.first(where: { $0.id == id }) else { continue }
            refs.append(DreamDismissedRef(key: "", conv: id, title: DreamText.line(c.title, 60), at: at))
        }
        refs = refs.sorted { $0.at > $1.at }.prefix(10).enumerated().map { var r = $0.element; r.key = "D\($0.offset + 1)"; return r }
        // 周报：这一周第一次整理成功时（一般是周一；周一没做成就是之后第一次做成的那天），上一周有东西（日报、事项进度）才出。
        // 这一周已经做成过一次、当时没出：不再补 —— 不然头一回用的人周一刚建好事项，周二会冒出一份上一周的周报（进度是从旧对话里补记的）
        var weekly: (name: String, start: Date, end: Date)?
        let thisWeek = DreamDates.weekStart(now)
        let prev = Calendar.current.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek.addingTimeInterval(-7 * 86400)
        let wname = DreamDates.isoWeek(prev)
        let ranThisWeek = (st.lastRun ?? .distantPast) >= thisWeek
        if st.lastWeekly != wname && !ranThisWeek {
            let from = DreamDates.day(prev), to = DreamDates.day(thisWeek)
            let daily = hadDaily(prev, thisWeek)
            let hadProgress = matters.contains { $0.progress.contains { $0.date >= from && $0.date < to } }
            if daily || hadProgress { weekly = (wname, prev, thisWeek) }
        }
        let tracked = matters.contains { $0.status.isTracked }
        // 其它项目有活动：要模型写「做了什么、停在哪」，也开会话
        let outside = !(external?.isEmpty ?? true)
        let mode: DreamRoundPlan.Mode = !fresh.isEmpty || !reviewed.isEmpty || !due.isEmpty || outside ? .agent
            : (tracked || weekly != nil ? .tapkiteOnly : .nothing)
        var plan = DreamRoundPlan(mode: mode, now: now, since: since, fresh: fresh, reviewed: reviewed,
                             overflow: rest.filter { $0.facts.isOpen }, held: rest.filter { !$0.facts.isOpen }, due: due, matters: matters,
                             dismissed: refs, weekly: weekly, maxUpdated: fresh.map(\.updated).max(), external: external)
        // 设置里关了「看谁找过你」：nil（提示语里那一步写明不查，TapKite 也不追）
        plan.inboxSince = inbox ? max(st.inboxSince ?? now.addingTimeInterval(-budget.inboxFirstDays * 86400), now.addingTimeInterval(-budget.inboxDays * 86400)) : nil
        return plan
    }
}
