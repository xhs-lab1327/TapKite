// 该不该跑、换谁跑、没做成下次什么时候再试（纯函数。几点开始、要不要弹日报见 DreamSchedule）
import Foundation

enum DreamRunRules {
    /// 这一轮用哪个后端：首选的（设置里选的）支持自动执行、今天还没在它上面失败过，就用它；
    /// 不然换一个能用的（Claude Code / Codex 里登录着的那个）；都失败过、或者没有别的可换，还是首选的（不支持自动执行的照旧在开始前说明）。
    /// usable 只在要换的时候才问（会去读登录信息）
    static func pickAgent(preferred: RewriteAgent, failed: [String], candidates: [RewriteAgent] = [.claude, .codex],
                          usable: (RewriteAgent) -> Bool) -> RewriteAgent {
        let capable = preferred.unattendedMode != nil
        if capable, !failed.contains(preferred.rawValue) { return preferred }
        let others = candidates.filter { $0 != preferred && $0.unattendedMode != nil && usable($0) }
        if let fresh = others.first(where: { !failed.contains($0.rawValue) }) { return fresh }
        return capable ? preferred : (others.first ?? preferred)
    }

    /// 记一次没做成（纯函数）：换了一天从头记；会话没正常结束的算一次，开始前检查没过的只记原因；排好下一次最早什么时候再试
    /// 这一轮不是设置里选的那个后端整理的：日报里说一句（你的对话交给了哪个服务，要让你知道）
    static func switchRemark(used: RewriteAgent, preferred: RewriteAgent?) -> String? {
        guard let preferred, preferred != used else { return nil }
        return "这一轮是 \(used.displayName) 整理的（\(preferred.displayName) " + (preferred.unattendedMode == nil ? "不支持自动执行" : "今天没做成") + "）"
    }

    static func failed(_ old: DreamAttempts?, why: String, preflight: Bool, now: Date, calendar: Calendar = .current, agent: String? = nil) -> DreamAttempts {
        let day = DreamSchedule.dayString(now, calendar)
        var a = old?.day == day ? old! : DreamAttempts(day: day)
        if !preflight { a.failures += 1 }
        if !preflight, let agent, a.agents?.contains(agent) != true { a.agents = (a.agents ?? []) + [agent] }
        a.lastError = why
        a.nextTry = now.addingTimeInterval(preflight ? DreamSchedule.retryAfterPreflight : DreamSchedule.retryAfterFailure)
        return a
    }

    /// 设置变了以后这一轮还能不能接着做
    enum Review: Equatable {
        case allowed
        /// 能接着做，核对时改按这份名单
        case rescoped(AgentSessionsConfig)
        case revoked
    }

    /// scanning：正在扫的那份名单（扫完了为 nil）；activity：扫回来的摘录；config：现在的设置，要核对时才读
    static func review(manual: Bool, canRunAutomatic: () -> Bool, scanning: AgentSessionsConfig?, activity: AgentActivity?,
                       config: () -> AgentSessionsConfig) -> Review {
        if !manual && !canRunAutomatic() { return .revoked }
        if let scan = scanning, scan.enabled {
            // 扫描还没交回摘录时，只要原范围有缩小就丢弃这一轮。单纯新增或标记已看不影响。
            let current = config()
            if !current.enabled || !Set(scan.agents).isSubset(of: current.agents) || !Set(scan.projects).isSubset(of: current.projects) {
                return .revoked
            }
            // 首次发现刚选入的项目也要覆盖，哪怕扫描启动时还没有名单。
            if scan.firstOn == nil, current.firstOn != nil { return .rescoped(current) }
            return .allowed
        }
        if let activity, !activity.isEmpty, !activity.permitted(by: config()) { return .revoked }
        return .allowed
    }

    /// 发送前核对整份摘录：范围缩小了不发；自动的那种还要现在仍许自动整理
    static func maySend(_ external: AgentActivity?, manual: Bool, canRunAutomatic: () -> Bool, config: () -> AgentSessionsConfig) -> Bool {
        if let external, !external.isEmpty, !external.permitted(by: config()) { return false }
        return manual || canRunAutomatic()
    }

    /// 后端不许自动执行，要不要当场说一句：手动的都说；自动的同一天同一个原因只说一次。last：上一次没做成的，day：这一次算在哪天
    static func tellsBlock(_ reason: String, manual: Bool, last: DreamAttempts?, day: String?) -> Bool {
        manual || last?.lastError != reason || last?.day != day
    }
}
