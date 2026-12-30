// 做完了没有（TapKite 数，不听它说「写好了」）：还缺什么、追哪一句（纯函数）
import Foundation

enum DreamFinishRules {
    /// 这一轮还缺什么（给模型看的话，一条一句；空 = 齐了）：日报交了没有、pending.md 的每件判断了没有、due.md 的每件核实了没有
    /// （checks 里有一条、或者事项里今天记了核实、或者办完了）、看没看谁找过你、其它项目写了没有。日报读不懂时只说这一条。
    /// chars：该收短的那几份现在多少字
    static func gaps(plan: DreamRoundPlan, output: String?, after: [String: Matter], budget: DreamBudget,
                     chars: (DreamTidyTarget) -> Int) -> [String] {
        let out = DreamHandback.parse(output)
        guard out.delivered else { return [out.problems.first ?? "daily.json 还没写"] }
        var gaps: [String] = []
        // 该收短的：没动、也没说为什么留着的，点名
        let long = DreamTidyRules.tidyOutcome(plan.tidy, kept: out.tidyKept, budget: budget, chars: chars).filter { $0.state == .untouched }
        if !long.isEmpty {
            gaps.append("\(DreamLists.tidyFile) 里还有没收短的：" + long.map { "\($0.target.file)（现在 \($0.chars) 字，要 \($0.target.limit) 字以内）" }.joined(separator: "、")
                        + "（照第 1 步「收拾」重写；确实都是稳定的引用、压不下来，在 daily.json 的 tidy 里写 kept 和原因）")
        }
        let missing = plan.keyed.map(\.key).filter { out.items[$0] == nil }
        if !missing.isEmpty { gaps.append("pending.md 里 \(missing.joined(separator: "、")) 还没判断（items）") }
        let unchecked = uncheckedDue(plan: plan, checks: out.checks.map(\.matter), after: after)
        if !unchecked.isEmpty {
            gaps.append("due.md 里还有 \(unchecked.count) 件没核实：" + unchecked.map { "\($0.id)" }.joined(separator: "、") + "（去看了写进 checks，有变化再写进事项进度；查不到也在 checks 里写原因）")
        }
        if plan.inboxSince != nil, out.inbox == nil { gaps.append("还没看谁找过你（第 4 步，写 inbox；查不了就写 scanned: false 和原因）") }
        if let e = plan.external, !e.isEmpty, out.projects.isEmpty { gaps.append("\(DreamLists.agentsFile) 里的项目还没写（projects）") }
        return gaps
    }

    /// due.md 里这一轮没核实到的：checks 里没有它、事项里今天没记核实、也没办完
    static func uncheckedDue(plan: DreamRoundPlan, checks: [String], after: [String: Matter]) -> [Matter] {
        let today = DreamDates.day(plan.now)
        let named = Set(checks.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 })
        return plan.due.filter { m in
            if named.contains(m.id) { return false }
            guard let now = after[m.id] else { return false }      // 文件没了（合并进别的事项了）：不追
            return now.status != .done && now.lastCheck != today
        }
    }

    /// 追的那一句
    static func nudge(_ gaps: [String]) -> String {
        "还没做完，接着做（读过的不用重读）：\n" + gaps.map { "- \($0)\n" }.joined()
            + "补完把 daily.json 里对应的部分写上（已经写好的留着），最后只回一句「写好了」。"
    }
}
