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
}
