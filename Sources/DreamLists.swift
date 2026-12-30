// 这一轮交给模型看的清单怎么写（纯文字。写进哪个目录见 DreamMaterials.swift）
import Foundation

enum DreamLists {
    /// 其它项目的摘录在这一轮临时目录里的文件名
    static let agentsFile = "agents.md"
    static let tidyFile = "tidy.md"
    static let ideasFile = "ideas.md"

    /// 一份对话的摘录：对话 id、还没收尾的事（TapKite 按记录算的）、场景、每一轮（回答带 tapkite 块原文：卡片上给了什么）、用户在卡片上做了什么
    static func digest(_ c: ConversationRecord) -> String {
        var out = "# 对话：\(DreamText.line(c.title, 60))\n"
        out += "对话 id：\(c.id.uuidString)\n"
        // 从日报上「接着聊这件」开的：开场话里带着事项 id，写在最前面，Agent 不用猜归到哪件
        if let mid = DreamFactRules.chatMatter(c) { out += "接着聊的事项：\(mid)（用户在日报上点「接着聊这件」开的这份对话，进展记回这件、对话 id 加进它的「相关对话」）\n" }
        out += "时间：\(DreamText.timeFormatter.string(from: c.started)) – \(DreamText.timeFormatter.string(from: c.updated))　引擎：\(c.agent)　应用：\(c.app ?? "—")\n"
        out += "\n## 还没收尾的事（TapKite 按记录算的）\n" + DreamFactRules.factsText(DreamFactRules.facts(c))
        if let s = c.scene { out += "\n## 当时的场景\n" + DreamText.clip(s, 1500) + "\n" }
        out += "\n## 对话\n"
        for t in c.turns {
            let body = t.role == .assistant ? (t.raw ?? t.text) : t.text
            out += "\n**\(t.role == .user ? "用户" : "助手")**（\(DreamText.shortFormatter.string(from: t.date))）" + (t.tools.isEmpty ? "" : "（用过：\(t.tools.prefix(12).joined(separator: "、"))）") + "\n" + DreamText.clip(body, 3000) + "\n"
            if let e = t.error { out += "（出错：\(e)）\n" }
        }
        if let cs = c.cardStates, !cs.isEmpty,
           let data = try? JSONEncoder().encode(cs), let json = String(data: data, encoding: .utf8) {
            out += "\n## 卡片上做过的事（键 = 第几轮/卡片 id；pickedOption 选了第几个、done 点过的按钮、ignored 忽略、dropped 撤回）\n" + DreamText.clip(json, 2000) + "\n"
        }
        return out
    }

    /// 最近 7 天的对话一行一份（时间、第一句、id），含这次没给摘录的：技能草稿问「这周第 N 次」时按它数
    static func weekIndex(_ all: [ConversationRecord], now: Date, skip: Set<String>) -> String {
        let since = now.addingTimeInterval(-7 * 86400)
        let week = all.filter { !skip.contains($0.app ?? "") && $0.started > since }.sorted { $0.started < $1.started }.suffix(300)
        var out = "# 最近 7 天的对话（\(week.count) 份，每份第一句）\n"
        for c in week { out += "- \(DreamText.shortFormatter.string(from: c.started))「\(DreamText.line(c.title, 60))」 id: \(c.id.uuidString)\n" }
        return out
    }

    /// pending.md：要模型判断的没办完的事（编号、在哪份摘录、对话 id、当时要的、TapKite 按记录算的事实、已经归到哪件事项），
    /// 后面是用户点过「不用了」的几件（认「换了个对话的同一件」用）
    static func pendingList(_ plan: DreamRoundPlan, files: [UUID: String]) -> String {
        var out = "# 没办完的事：要你逐件判断（\(plan.reviewed.count) 件，编号 C1…C\(max(plan.reviewed.count, 1))）\n"
        if plan.reviewed.isEmpty { out += "\n这次没有要判断的没办完的事：daily.json 的 items 写空数组。\n" }
        for (k, it) in plan.keyed {
            let c = it.conv
            out += "\n## \(k)「\(DreamText.line(c.title, 60))」\n"
            out += "- 标记：" + (it.shown.map { DreamCarryRules.carryLabel(shown: $0, now: plan.now) } ?? "新出现的") + "\n"
            // 上次日报里叫什么：事情没变就沿用，用户在两天的日报里认得出是同一件
            if let b = it.brief { out += "- 上次日报里的标题：\(b.title)" + (b.matter.map { "（事项 \($0)）" } ?? "") + "\n" }
            out += "- 摘录：\(files[c.id] ?? "—")\n"
            out += "- 对话 id：\(c.id.uuidString)\n"
            out += "- 开始 / 最后更新：\(DreamText.timeFormatter.string(from: c.started)) / \(DreamText.timeFormatter.string(from: c.updated))\n"
            if let m = plan.matters.first(where: { $0.conversations.contains(c.id) }) ?? DreamFactRules.chatMatter(c).flatMap({ id in plan.matters.first { $0.id == id } }) {
                out += "- 已经归到事项：\(m.id)（\(m.title)）\n"
            }
            out += "- 还没收尾的事（TapKite 按记录算的）：\n"
            out += DreamFactRules.factsText(it.facts).split(separator: "\n").map { "  " + $0 + "\n" }.joined()
            // 卡上是哪个按钮、点了会怎样（TapKite 按上面的事实定的）：resume 写「接下来做什么」要和它说得上
            let a = DreamFactRules.nextAction(it.facts)
            out += "- 卡上的按钮：「\(a.button)」——\(a.effect)\n"
        }
        if !plan.dismissed.isEmpty {
            out += "\n# 用户点过「不用了」的（换了个对话的同一件事，判断写 dismissed、same_as 写编号）\n"
            for d in plan.dismissed { out += "- \(d.key)「\(d.title)」（\(DreamDates.short(d.at)) 点的，对话 id \(d.conv.uuidString)）\n" }
        }
        return out
    }

    /// due.md：到了该核实的事项（TapKite 挑的：没办完、今天还没核实过的，见 MatterStore.due）——每件带上现在记的「到哪了、下一步、在等谁」，
    /// 核实就是拿它和现实对；末尾是四段没写全的事项（旧格式只有「背景」的、空着的、写成空话的），让 Agent 顺手补齐
    static func dueList(_ plan: DreamRoundPlan) -> String {
        var out = "# 到了该核实的事项（\(plan.due.count) 件，TapKite 挑的：没办完、今天还没核实过的；每件都要在 daily.json 的 checks 里有一条）\n"
        if plan.due.isEmpty { out += "\n这次没有：只核实第 2 步碰过的事项。\n" }
        for m in plan.due {
            out += "\n## \(m.id)「\(m.title)」（\(m.status.label)）\n"
            if !m.stage.isEmpty { out += "- 现在记的：\(m.stage)\n" }
            if !m.next.isEmpty { out += "- 下一步记的：\(m.next)\n" }
            if let w = m.waitingOn, !w.isEmpty { out += "- 在等：\(w)\n" }
            out += "- 上次核实：\(m.lastCheck ?? "没核实过")" + (m.nextCheck.map { "；该看的日子：\($0)" } ?? "") + "\n"
            if m.sources.isEmpty { out += "- 去哪看：还没记（按这件事里提到的人、仓库、文档自己找，找到了补进「去哪看最新情况」）\n" }
            else { out += "- 去哪看：\n" + m.sources.map { "  - \($0)\n" }.joined() }
        }
        let gaps = MatterStore.incomplete(plan.matters)
        if !gaps.isEmpty {
            out += "\n# 四段没写全的事项（\(gaps.count) 件）：按事项文件和相关对话补齐（不用为这个去核实）\n"
            for m in gaps {
                var why: [String] = []
                if m.fromBackground { why.append("旧格式，只有「背景」（先当成「遇到的问题」）") }
                else if !m.missingStory.isEmpty { why.append("空着：" + m.missingStory.joined(separator: "、")) }
                let vague = m.storyLines.filter { MatterStory.isVague($0.text) }.map(\.label)
                if !vague.isEmpty { why.append("写成了空话：" + vague.joined(separator: "、")) }
                out += "- \(m.id)「\(m.title)」：" + why.joined(separator: "；") + "\n"
            }
        }
        return out
    }

    /// ideas.md：现在有哪些自动任务、之前建议过哪些（都不要再建议）
    static func ideasList(_ plan: DreamRoundPlan) -> String {
        var out = "# 自动任务：已经有的、之前建议过的（都不要再建议）\n\n## 现在启用着的自动任务\n"
        out += plan.tasks.isEmpty ? "（一条都没有）\n" : plan.tasks.map { "- " + DreamText.oneLine($0) + "\n" }.joined()
        out += "\n## 之前在日报里建议过的（建没建都算提过：没建就是用户不要，不要换个说法再提）\n"
        let past = plan.pastIdeas.suffix(30)
        out += past.isEmpty ? "（还没有建议过）\n" : past.map { "- \(DreamDates.short($0.at))：\(DreamText.oneLine($0.what))（\($0.key)）\n" }.joined()
        return out
    }

    /// tidy.md：该收短的每一份（现在多少字、要收到多少字以内）和该去掉的候选行；都没有就不写这个文件
    static func tidyList(_ plan: DreamRoundPlan) -> String? {
        guard !plan.tidy.isEmpty || !plan.sweep.adopted.isEmpty else { return nil }
        var out = "# 该收拾的（TapKite 挑的）\n"
        if !plan.tidy.isEmpty {
            out += "\n## 写长了的（照第 1 步「收拾」整份重写）\n"
            for t in plan.tidy {
                out += "- ~/tapkite/memory/\(t.file)：现在 \(t.chars) 字，收到 \(t.limit) 字以内" + (t.isNow ? "（现状：只留此刻算数的）" : "") + "\n"
            }
        }
        if !plan.sweep.adopted.isEmpty {
            out += "\n## 已经采用成技能的候选（从 LEARNING.md 里去掉这几行，证据文件留着）\n"
            for n in plan.sweep.adopted { out += "- \(n)\n" }
        }
        return out
    }
}
