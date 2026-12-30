// 周报：由这一周的日报汇成，和它的卡片
import Foundation

enum DreamWeekly {
    /// 这一周的对话最多列几次（多的写「还有 N 次」）
    static let conversationLimit = 3
    /// 每件事项「做了什么」最多列几件（多的写「还有 N 件，在每天的日报里」）
    static let didLimit = 6

    /// 「照你说的做」这一类的取舍：一周里每件都这么写，汇成周报时不算「关键的取舍」
    static func plainChoice(_ s: String) -> Bool {
        ["按你说的", "照你说的", "直接做了", "你定的", "你说的直接"].contains { s.contains($0) }
    }

    /// 由这一周的日报（元信息里每件工作的四样和对话、办完的、要你接着办的）和事项（这一周的进度）汇成。TapKite 自己汇（不再问模型）：
    /// 因为什么 = 这一周第一件工作的起因；做了什么 = 这一周每件工作的标题（概括，不是七天的流水）；取舍 = 不是「照你说的做」的那几句；
    /// 结果和收益 = 周初 → 现在；对话 = 最要紧的几次（记录现在还在不在由 exists 现查）。以前的日报没有每件工作的四样：那几天按「今天的关键变化」少讲。
    /// open：现在还要你接着办的（最近一份日报的）；dailies：这一周的日报元信息；
    /// extra：出周报的这一轮自己的日报里每件工作（周一凌晨那份日报讲的是周日的事，它的日期已经在下一周了）
    static func build(name: String, start: Date, end: Date, matters: [Matter], dailies: [ReportMeta], open: [ReportTodoLine],
                      exists: (UUID) -> Bool = { _ in true }, extra: [DreamWork] = [], extraProjects: [DreamProject] = []) -> WeeklyReport {
        let from = DreamDates.day(start), to = DreamDates.day(end)
        var w = WeeklyReport(name: name, start: start, end: end)
        let days = dailies.filter { $0.kind == .daily && $0.date >= start && $0.date < end }.sorted { $0.date < $1.date }
        let known = Set(matters.map(\.id))
        // 这一周每件工作：按事情是哪天做的（对话最后有动静的时间）算哪一周——凌晨的日报讲的是前一天的事：周一那份里周日的事归上一周，
        // 下周一那份里周日的事归这一周；按日报的先后；对话的「记录在不在」按现在的
        func inWeek(_ x: DreamWork) -> Bool { x.last.map { $0 >= start && $0 < end } ?? true }
        let works: [DreamWork] = (days.flatMap { $0.work ?? [] } + extra).filter(inWeek).map { x in
            var y = x
            y.conversations = x.conversations.map { var c = $0; c.exists = exists(c.id); return c }
            return y
        }
        for m in MatterStore.sorted(matters) {
            let entries = m.progress.filter { $0.date >= from && $0.date < to }
            let mine = works.filter { $0.matter == m.id }
            guard !entries.isEmpty || !mine.isEmpty else { continue }
            var wm = WeeklyMatter(id: m.id, title: m.title, summary: m.summary, status: m.status, entries: entries,
                                  stage: m.stage, next: m.next, waitingOn: m.waitingOn,
                                  problem: m.problem, goal: m.goal, approach: m.approach, outcome: m.outcome)
            wm.why = mine.first?.why ?? (m.problem.isEmpty ? m.summary : m.problem)
            var titles: [String] = []
            for x in mine where !titles.contains(x.title) { titles.append(x.title) }
            wm.didList = titles
            var choices: [String] = []
            for c in mine.compactMap(\.choice) where !plainChoice(c) && !choices.contains(c) { choices.append(c) }
            wm.choice = choices.isEmpty ? (mine.contains { $0.choice != nil } ? "都是照你说的直接做的" : nil) : choices.prefix(2).joined(separator: "；")
            // 对话：记录还在的、最要紧的几件工作的对话在前（不在了的点不开，排在「还有 N 次」里），列出来的按时间排
            var refs: [(DreamConvRef, Int)] = []
            for x in mine { for c in x.conversations where !refs.contains(where: { $0.0.id == c.id }) { refs.append((c, x.weight)) } }
            let ranked = refs.sorted { a, b in
                a.0.exists != b.0.exists ? a.0.exists : a.1 != b.1 ? a.1 > b.1 : a.0.started < b.0.started
            }.map(\.0)
            wm.conversations = Array(ranked.prefix(conversationLimit)).sorted { $0.started < $1.started }
            wm.moreConversations = max(0, ranked.count - conversationLimit)
            // 这一周「结果和收益」从哪到哪：这一周第一份写到它的日报里、整理前的样子（那天新记下的就是这一周才有的）；
            // 每天的变化是那几份日报里记下的「今天的关键变化」
            let lines = days.flatMap { d in (d.matters ?? []).filter { $0.id == m.id }.map { (d.date, $0) } }
            if let first = lines.first?.1 {
                if let before = first.outcomeBefore { wm.outcomeFrom = before } else { wm.newThisWeek = true }
            } else if let created = m.created, created >= from, created < to {
                wm.newThisWeek = true
            }
            wm.days = lines.filter { !$0.1.change.isEmpty }.map { MatterProgress(date: DreamDates.day($0.0), text: $0.1.change) }
            // 最后一份日报之后才发生的（周末的事，周一这一轮才记下）：还没有哪份日报总结过，用那几条进度
            if let lastDay = wm.days.last?.date {
                wm.days += entries.filter { $0.date > lastDay && !$0.isCheck }
            }
            // 以前的日报没有每件工作的四样：「做了什么」用那几天的关键变化（再没有就是这一周的进度），少讲但不报错
            if wm.didList.isEmpty {
                let said = (wm.days.isEmpty ? entries.filter { !$0.isCheck } : wm.days).map(\.text)
                wm.didList = said.suffix(didLimit).map(DreamText.whole)
            }
            w.matters.append(wm)
        }
        // 零散的事：没归到事项的（或那件事项已经不在了的），同一件只列一次
        var seenOther = Set<String>()
        for x in works where x.matter.map({ !known.contains($0) }) ?? true {
            let key = x.title + (x.conversations.first?.id.uuidString ?? "")
            if seenOther.insert(key).inserted { w.other.append(x) }
        }
        var seen = Set<String>()
        for d in days.flatMap(\.done) where seen.insert(d.kind.rawValue + d.title).inserted && d.kind != .notTodo { w.done.append(d) }
        for m in matters where m.status == .waiting {
            w.stuck.append(WeeklyStuck(title: m.title, why: "在等：" + (m.waitingOn ?? "（没写在等谁）") + (m.lastProgress.map { " · 上次进展 " + DreamDates.short($0) } ?? ""), matter: m.id))
        }
        for t in open { w.stuck.append(WeeklyStuck(title: t.title, why: "要你接着办：" + t.stopped, matter: t.matter)) }
        w.dailies = days.map { ($0.name, $0.headline) }
        // 其它项目：这一周每份日报里的那几条 + 出周报的这一轮自己的，按项目合起来
        w.projects = DreamProjectsText.weekly(dailies: days, extra: extraProjects, start: start, end: end)
        return w
    }

    /// 周报卡上最多列几件事项（每件一行：这一周的结果从哪到哪、「接着聊这件」）
    static let matterRows = 4

    static func cards(_ w: WeeklyReport) -> [[String: Any]] {
        let listed = Array(w.matters.prefix(matterRows))
        var rows: [[String: Any]] = listed.enumerated().map { i, m in
            // 做了哪些只报最要紧的一件和件数（一件一行的在周报里）
            let did = m.didList.first.map { "做了：「\(DreamText.whole($0))」" + (m.didList.count > 1 ? "等 \(m.didList.count) 件" : "") + " · " } ?? ""
            var row: [String: Any] = ["title": m.title, "sub": DreamText.whole(did + "结果：" + DreamReportText.weeklyOutcome(m)),
                                      "actions": [DreamReportCards.matterActions(m.id)[0]]]
            if let n = DreamReportLayout.rowNumber(i, of: listed.count) { row["icon"] = n }
            return row
        }
        if w.matters.count > matterRows {
            rows.append(["title": "还有 \(w.matters.count - matterRows) 件事项有进展", "sub": DreamText.whole(w.matters.dropFirst(matterRows).map(\.title).joined(separator: "、"))])
        }
        if w.matters.isEmpty { rows.append(["title": "这一周没有事项有进展", "sub": "—"]) }
        if !w.other.isEmpty {
            rows.append(["title": "零散的事 \(w.other.count) 件", "sub": DreamText.whole(w.other.map(\.title).joined(separator: "、")),
                         "actions": [["title": "在周报里看", "do": "open", "url": AICardProtocol.weeklyLink(w.name) + "#" + DreamReportLayout.weekOther.anchor]]])
        }
        // 其它项目：只报个数、哪几个，最要紧那个交付到了哪（没有按钮）；没有就不写这一行
        if !w.projects.isEmpty {
            let lead = w.projects.first { !$0.deliveries.isEmpty }.map { " · \($0.name)：\($0.deliveries.last!.text)" } ?? ""
            rows.append(["title": "其它项目 \(w.projects.count) 个有进展",
                         "sub": DreamText.whole(w.projects.prefix(3).map(\.name).joined(separator: "、") + (w.projects.count > 3 ? " 等" : "") + lead)])
        }
        rows.append(["title": "这一周办完 \(w.done.count) 件", "sub": w.done.isEmpty ? "没有" : DreamText.whole(w.done.map(\.title).joined(separator: "、"))])
        rows.append(["title": "还卡着 \(w.stuck.count) 件", "sub": w.stuck.isEmpty ? "没有" : DreamText.whole(w.stuck.map(\.title).joined(separator: "、"))])
        return [["id": DreamCardID.weekly, "type": "object", "icon": "calendar", "title": "周报 · \(w.name)", "rows": rows,
                 "actions": [["title": "打开周报", "do": "open", "style": "primary", "url": AICardProtocol.weeklyLink(w.name)]]]]
    }
}
