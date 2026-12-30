// 对话卡片上说给你听的那两三句：模型写的能不能用，不能用时 TapKite 按事实拼（纯函数）
import Foundation

enum DreamSayRules {
    /// 对话记录里那段正文（对话卡片上的那几句）：像早上同事跟你交代的两三句话——模型写的过了把关就用（DailyReport.say），
    /// 不然 TapKite 按事实拼（fallbackSay）。不念文件路径（卡片上有「打开日报」），不报读了几份、改了几条；带周报的多一句
    static func prose(_ r: DailyReport) -> String {
        var s = r.say ?? fallbackSay(r)
        if r.weekly != nil, !s.contains("周报") { s += "上周的情况我也理了一份周报。" }
        return s
    }

    /// 一到十用汉字（「三件事等你」），再多用数字
    static func count(_ n: Int) -> String {
        n == 2 ? "两" : (1...10).contains(n) ? ["一", "两", "三", "四", "五", "六", "七", "八", "九", "十"][n - 1] : "\(n) "
    }

    /// TapKite 按事实拼的那几句（模型没写、或者写的没过把关时用）：先说要你动手的（点名两三件，多的说还有几件在日报里），
    /// 再说最要紧的进展、还在等别人的；拦下的动作、没查到的用一句话带过。不用小标题、不用列表
    static func fallbackSay(_ r: DailyReport) -> String {
        var out: [String] = []
        let todo = r.todo
        if todo.count == 1, let t = todo.first {
            let point = (t.point.isEmpty ? DreamWorkRules.keyLine(t.stopped) : t.point).trimmingCharacters(in: CharacterSet(charactersIn: "。 "))
            out.append("有一件事等你：「\(DreamText.whole(t.title))」，\(DreamText.whole(point))。")
        } else if todo.count > 1 {
            let named = todo.prefix(todo.count > 3 ? 2 : 3).map { "「\(DreamText.whole($0.title))」" }
            let list = named.count > 1 && todo.count <= 3 ? named.dropLast().joined(separator: "、") + "和" + named.last! : named.joined(separator: "、")
            out.append("有\(count(todo.count))件事等你：\(list)" + (todo.count > 3 ? "，还有\(count(todo.count - 2))件在日报里" : "") + "。")
        }
        // 有人等你回话 / 动手的、别的项目里等你定的：各一句
        let asking = r.inbox.filter(\.waiting)
        if let f = asking.first {
            out.append("\(DreamText.whole(f.who))在等你：\(DreamText.whole(f.need).trimmingCharacters(in: CharacterSet(charactersIn: "。 ")))" + (asking.count > 1 ? "，另有\(count(asking.count - 1))条消息也等你回" : "") + "。")
        }
        let asks = r.projects.filter { !($0.asks ?? []).isEmpty }
        if let p = asks.first {
            out.append("「\(DreamText.whole(p.name))」里有\(count(asks.reduce(0) { $0 + ($1.asks?.count ?? 0) }))件事等你定" + (asks.count > 1 ? "（\(asks.count) 个项目）" : "") + "。")
        }
        if let best = bestSentence(r) { out.append(best) }
        // 还在等别人的（要你接着办的里已经点过名的不重复）
        let named = Set(todo.prefix(3).map(\.title))
        let waiting = (r.today.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) } + r.tracking.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) })
            .filter { !named.contains($0.0) }
        if let w = waiting.first {
            out.append("「\(DreamText.whole(w.0))」还在等" + ((w.1 ?? "").isEmpty ? "别人" : DreamText.whole(w.1!)) + (waiting.count > 1 ? "，另有\(count(waiting.count - 1))件也在等" : "") + "。")
        }
        if out.isEmpty {
            out.append(r.tracking.isEmpty ? "都收尾了，没有要你动手的，也没有在跟的事。" : "今天没有要你动手的，在跟的\(count(r.tracking.count))件都没动。")
        }
        if !r.stats.blocked.isEmpty { out.append("有一步我没让它做，超出了整理该做的事，日报末尾写了是哪一步。") }
        else if !r.stats.outward.isEmpty { out.append("有一步可能碰到了整理以外的地方，日报末尾写着，你看一眼。") }
        else if let miss = r.checks.first(where: { !$0.ok }) { out.append("「\(DreamText.whole(miss.title ?? miss.matter))」这次没查到最新情况。") }
        return out.joined()
    }

    /// 今天最要紧的进展，说成一句话（和开头关键几行里「今天最大的进展」是同一件）
    static func bestSentence(_ r: DailyReport) -> String? {
        func finished(_ m: DreamMatterToday) -> String {
            let w = r.work.first { $0.matter == m.id && $0.result != nil }
            return "「\(DreamText.whole(m.title))」办完了" + ((w?.result ?? (m.change.isEmpty ? nil : m.change)).map { "：" + DreamText.whole($0) } ?? "") + "。"
        }
        // 和 DreamReportText.biggest 一个先后：你今天动过手又办完了的事项 → 你自己做出结果的事 → 整理时核实到别人办完了的事项
        let ended = r.today.filter { $0.status == .done }
        if let m = ended.first(where: { m in r.work.contains { $0.matter == m.id } }) { return finished(m) }
        let done = r.work.filter { $0.result != nil && $0.todo == nil && $0.trivial != true }
        if let w = done.max(by: { $0.weight < $1.weight }), let res = w.result {
            return "今天最大的进展是「\(DreamText.whole(w.title))」：\(DreamText.whole(res))。"
        }
        if let m = ended.first { return finished(m) }
        if let m = r.today.first(where: { !$0.change.isEmpty }) { return "「\(DreamText.line(m.title, 20))」：\(DreamText.line(m.change, 40))。" }
        if let d = r.done.first(where: { $0.kind != .notTodo }) { return "「\(DreamText.line(d.title, 20))」办完了。" }
        return nil
    }

    /// 模型写的那几句能不能直接给你看：没写、太长、句子太多、带路径 / 命令 / 对话 id / 内部说法 / 大段英文、用了列表或加粗、
    /// 寒暄或总结陈词、空话，都不用（返回原因，只进运行明细）
    static func sayProblem(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return "没写" }
        if t.count > 160 { return "太长（\(t.count) 字）" }
        if let why = machineTalk(t) { return why }
        if t.components(separatedBy: "\n").contains(where: { l in
            let x = l.trimmingCharacters(in: .whitespaces)
            return x.hasPrefix("- ") || x.hasPrefix("* ") || x.hasPrefix("• ") || x.firstMatch(of: #/^\d+[.、]\s*/#) != nil
        }) || t.contains("**") { return "用了列表或加粗" }
        if let w = ["以上就是", "希望对你有帮助", "希望对您有帮助", "如有需要", "请随时", "总的来说", "总结一下", "您好", "早上好", "早安"].first(where: t.contains) {
            return "有寒暄或总结陈词（「\(w)」）"
        }
        if t.filter({ "。！？!?".contains($0) }).count > 5 { return "句子太多" }
        if DreamWorkStory.isVague(t) { return "是空话" }
        return nil
    }

    /// 给你看的字里不该有的「机器腔」：文件路径、命令、对话 id、整理内部的说法、大段英文（模型干活中途的自言自语）。返回原因
    static func machineTalk(_ t: String) -> String? {
        if t.firstMatch(of: #/~\/|\/tmp\/|\/Users\/|\.md\b|\.json\b|`|&&|\bcat\s|\bcd\s|\bgit\s|osascript/#) != nil { return "带了文件路径或命令" }
        if t.firstMatch(of: #/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-/#) != nil { return "带了对话 id" }
        if let w = sayInternalWords.first(where: t.contains) { return "带了内部说法（「\(w)」）" }
        if t.firstMatch(of: #/\b[CD]\d{1,2}\b/#) != nil { return "带了内部编号" }
        if t.firstMatch(of: #/[A-Za-z]+[\s,;:'’-]+[A-Za-z]+[\s,;:'’-]+[A-Za-z]+/#) != nil { return "有大段英文" }
        return nil
    }

    /// 说给你听的话里不该出现的整理内部说法（读了几份、改了几条、候选、技能草稿、证据、整理范围……）
    static let sayInternalWords = ["份对话", "条记忆", "候选", "技能草稿", "证据", "整理范围", "记忆文件", "摘录", "运行明细", "越界", "verdict", "pending"]

    /// 几件事揉成了一条：标题里两个以上顿号、末尾「等几件 / 等 N 件 / 等」
    static func mergedTitle(_ t: String) -> Bool {
        t.filter { $0 == "、" }.count >= 2 && t.firstMatch(of: #/等(几|\s*\d+\s*)?件?$/#) != nil
    }
}
