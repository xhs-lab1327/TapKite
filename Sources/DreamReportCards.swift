// 日报的卡片（TapKite 写，和文档出自同一份数据）
import Foundation

enum DreamReportCards {
    static func json(_ card: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func block(_ card: [String: Any]) -> String { "```tapkite\n" + json(card) + "\n```" }

    /// 一件事项的两个按钮（清单里的一行）：接着聊这件（开新对话，开场话 TapKite 拼好）、看这件（打开事项文件）
    static func matterActions(_ id: String) -> [[String: Any]] {
        [["title": "预览摘要并新建对话…", "do": "open", "style": "normal", "url": AICardProtocol.matterChatLink(id)],
         ["title": "看这件", "do": "open", "style": "tertiary", "url": AICardProtocol.matterLink(id)]]
    }

    /// 「记忆的改动」那张卡最多列几条
    static let memoryLimit = 5

    /// 记忆改动的一行：标题是那条记忆，小字「改了什么 · 为什么」；看那次对话（依据的那份记录还在才有）、看这条记忆（记忆页里选中它）、撤销
    static func memoryRow(_ m: DreamMemoryLine, _ i: Int, of n: Int) -> [String: Any] {
        var sub = m.change + (m.what.isEmpty ? "" : "：" + m.what) + " · " + (m.why.isEmpty ? "没有说明原因" : m.why)
        let live = m.conversations.first(where: \.exists)
        if live == nil, m.goneConversations > 0 || m.conversations.contains(where: { !$0.exists }) { sub += " · 那次对话的记录已经不在了" }
        var actions: [[String: Any]] = []
        if let c = live { actions.append(["title": DreamReportLayout.memoryConvLink, "do": "open", "url": AICardProtocol.conversationLink(c.id)]) }
        if !m.change.contains("删") { actions.append(["title": "看这条记忆", "do": "open", "style": "tertiary", "url": AICardProtocol.memoryLink(m.memoryKey)]) }
        actions.append(["title": "撤销", "do": "agent", "style": "tertiary", "done": "已撤销",
                        "say": "撤销后台整理对" + (m.candidate ? "候选「\(m.file)」" : "记忆 \(m.file) ") + "的改动"])
        var row: [String: Any] = ["title": DreamText.whole(m.shownTitle) + (m.candidate ? "（候选）" : ""), "sub": DreamText.whole(sub), "actions": actions]
        if let num = DreamReportLayout.rowNumber(i, of: n) { row["icon"] = num }
        return row
    }

    /// 要你接着办的一件的按钮，按 TapKite 按记录定的那种分：
    /// - 接着办（tapkite://resume/<对话 id>：在后台接回那份对话、发一句接着做）+ 不起眼的「打开对话」+「不用了」
    /// - 去拍板 / 接着聊（tapkite://conversation/<对话 id>：打开那份对话拿到手边）+「不用了」
    /// 那份对话的记录已经不在了：没有接着办 / 打开的按钮可点（点了也接不上），只留「不用了」——确认卡没有主按钮时协议会补一个「确认」，所以「不用了」当主按钮
    static func todoActions(_ t: DreamTodo) -> [[String: Any]] {
        let dismiss: [String: Any] = ["title": "不用了", "do": "open", "style": "tertiary", "url": AICardProtocol.dismissLink(t.conversation), "done": "已不再提醒"]
        guard t.ref?.exists ?? true else { var d = dismiss; d["style"] = "primary"; return [d] }
        switch t.action {
        case .resume:
            return [["title": t.action.button, "do": "open", "style": "primary", "url": AICardProtocol.resumeLink(t.conversation)],
                    ["title": DreamReportLayout.openLink, "do": "open", "style": "tertiary", "url": AICardProtocol.conversationLink(t.conversation)],
                    dismiss]
        case .decide, .chat:
            return [["title": t.action.button, "do": "open", "style": "primary", "url": AICardProtocol.conversationLink(t.conversation)], dismiss]
        }
    }

    /// 今天做了什么的一件：每次对话一个「接着聊」（一次叫「接着聊」，几次的带时间，最多 3 个；记录不在了的不放），属于事项的再给「看这件」；
    /// 对话都不在了、又不属于事项的，给「在日报里看」。这张是报告（结果卡），按钮都只是去看、去聊，没有白底的主按钮
    static func workActions(_ w: DreamWork, report name: String) -> [[String: Any]] {
        let live = w.conversations.filter(\.exists)
        var out: [[String: Any]] = live.prefix(3).map { c in
            ["title": live.count == 1 ? DreamReportLayout.chatLink : "\(DreamReportLayout.chatLink) · \(DreamDates.stamp(c.started))", "do": "open",
             "style": "normal", "url": AICardProtocol.conversationLink(c.id)]
        }
        if let m = w.matter { out.append(["title": "看这件", "do": "open", "style": out.isEmpty ? "normal" : "tertiary", "url": AICardProtocol.matterLink(m)]) }
        if out.isEmpty { out.append(["title": "在日报里看", "do": "open", "style": "normal", "url": AICardProtocol.dailyLink(name, section: DreamReportLayout.today.anchor)]) }
        return out
    }

    /// 找过你的：一张清单卡，一条一行（谁 · 在哪；小字是什么时候、说了什么、等你做什么），不放按钮；多了只列前几条，其余写「还有 N 条在日报里」
    static func inboxCard(_ items: [DreamInboxLine]) -> [String: Any]? {
        guard !items.isEmpty else { return nil }
        let shown = Array(items.prefix(DreamReportLayout.inboxRows))
        let rows: [[String: Any]] = shown.enumerated().map { i, m in
            var sub = [m.at, DreamText.whole(m.said)].filter { !$0.isEmpty }.joined(separator: " · ")
            if m.waiting { sub += " · 等你：" + DreamText.whole(m.need) + (m.due.isEmpty ? "" : "（最晚 \(DreamText.whole(m.due))）") }
            if let id = m.matter { sub += " · 已记成事项「\(m.matterTitle ?? id)」" }
            var row: [String: Any] = ["title": m.who + (m.place.isEmpty ? "" : "（\(DreamText.whole(m.place))）"), "sub": sub]
            if let n = DreamReportLayout.rowNumber(i, of: shown.count) { row["icon"] = n }
            return row
        }
        let more = items.count - shown.count
        return ["id": DreamCardID.inbox, "type": "list", "icon": "bubble.left.and.bubble.right", "title": DreamReportLayout.inbox.title,
                "note": more > 0 ? "先列 \(shown.count) 条，还有 \(more) 条在日报里" : "\(items.count) 条", "rows": rows]
    }

    /// 点了「建这条任务」交回助手的那句话：让它照这条建议用 tapkite_task_create 提出来（建不建还是 TapKite 的确认卡说了算）。
    /// 那一轮看不到整理时读的那些对话，做什么、什么时候、依据、怎么查都写在这里
    static func taskIdeaSay(_ t: DreamTaskIdea) -> String {
        var s = "建一条自动任务：用 tapkite_task_create 提出来（要盯着条件的写探针脚本；这条任务和这份日报的对话无关，thread 不用写）。"
        s += "做什么：\(t.what)。什么时候：\(t.when)。为什么：\(t.why)。"
        if !t.how.isEmpty { s += "怎么查：\(t.how)。" }
        return s + "提出以后 TapKite 会放一张确认卡，写着确切的做什么、什么时候，用户点了才建：一句话请他去点。写不出能跑通的探针就直说卡在哪，不要建一条永远不会命中的任务。"
    }

    /// 日报的一组卡片，按显示的先后（要用户动手的在最上面）：要你接着办的每件一张（最多 cardLimit 张）→ 日报入口（件数、「还有 N 件」、打开日报 / 周报）
    /// → 今天做了什么最要紧的几件各一张（四样 + 接着聊）→ 办完的 → 在跟的 → 技能草稿 → 建议建的自动任务 → 记忆的改动。「这一轮整理」那张撤销卡由调用方接在后面
    static func daily(_ r: DailyReport) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for t in r.onCards {
            var note: [String] = []
            if let m = t.matterTitle ?? t.matter { note.append("事项：" + m) }
            if let s = t.since { note.append(s) }
            // 先一句关键的话，再是四样；第四样是哪个按钮、点了会怎样（和底部的按钮一致）
            var kv: [[String]] = t.point.isEmpty ? [] : [["关键", DreamText.whole(t.point)]]
            kv += [["你当时要的", DreamText.whole(t.wanted)], ["做到哪一步", DreamText.whole(t.progress)],
                   ["为什么停了", DreamText.whole(t.stopped)], [t.action.field, DreamText.whole(t.action.line(t.resume))]]
            if let h = t.hint { kv.append(["提醒", DreamText.whole(h)]) }
            if let ref = t.ref, !ref.exists { kv.append(["对话", DreamReportLayout.convGone]) }
            var card: [String: Any] = [
                "id": DreamCardID.todo(t.conversation), "type": "confirm", "need": false,
                "icon": "arrow.uturn.forward", "title": t.title, "kv": kv, "actions": todoActions(t),
            ]
            if !note.isEmpty { card["note"] = note.joined(separator: " · ") }
            out.append(card)
        }
        // 日报入口：每一类只报数和最要紧的一件（具体的在上下那几张卡里一件一行），不把几件的标题用顿号接成一句；
        // 卡上放不下的写清「先列 4 件，还有 2 件在日报里」，点了跳到那一段
        func first(_ titles: [String], _ n: Int) -> String { titles.first.map { "「\(DreamText.whole($0))」" + (n > 1 ? "等 \(n) 件" : "") } ?? "" }
        func more(_ shown: Int, _ rest: Int) -> String { "先列 \(shown) 件，还有 \(rest) 件在日报里" }
        var rows: [[String: Any]] = []
        var todoRow: [String: Any] = ["title": r.todo.isEmpty ? "没有要你接着办的" : "要你接着办 \(r.todo.count) 件",
                                      "sub": r.todo.isEmpty ? "都收尾了" : r.moreCount > 0 ? more(r.onCards.count, r.moreCount) : "最要紧的是" + first(r.todo.map(\.title), 1)]
        if r.moreCount > 0 { todoRow["actions"] = [["title": "在日报里看", "do": "open", "url": AICardProtocol.dailyLink(r.name, section: DreamReportLayout.todo.anchor)]] }
        rows.append(todoRow)
        let work = r.work
        var workRow: [String: Any] = ["title": "今天做了 \(work.count) 件",
                                      "sub": work.isEmpty ? "今天没有新的对话" : r.moreWork > 0 ? more(r.workOnCards.count, r.moreWork) : "最要紧的是" + first(r.workOnCards.map(\.title), 1)]
        if r.moreWork > 0 { workRow["actions"] = [["title": "在日报里看", "do": "open", "url": AICardProtocol.dailyLink(r.name, section: DreamReportLayout.today.anchor)]] }
        rows.append(workRow)
        rows.append(["title": "这一轮办完 \(r.done.count) 件", "sub": r.done.isEmpty ? "没有" : first(r.done.map(\.title), r.done.count)])
        rows.append(["title": "在跟、今天没动 \(r.tracking.count) 件", "sub": r.tracking.isEmpty ? "没有" : first(r.tracking.map(\.title), r.tracking.count)])
        // 找过你的：这一轮查了才有这一行
        if r.inboxScanned || !r.inbox.isEmpty {
            let waiting = r.inbox.filter(\.waiting).count
            rows.append(["title": "找过你的 \(r.inbox.count) 条", "sub": r.inbox.isEmpty ? "没有" : waiting > 0 ? "\(waiting) 条等你回话或动手" : "都只是知会，不用你动手"])
        }
        var actions: [[String: Any]] = [["title": "打开日报", "do": "open", "style": "primary", "url": AICardProtocol.dailyLink(r.name)]]
        if let w = r.weekly { actions.append(["title": "打开周报", "do": "open", "url": AICardProtocol.weeklyLink(w)]) }
        out.append(["id": DreamCardID.report, "type": "object", "icon": "doc.text", "title": "日报 · \(DreamDates.short(r.date))（\(DreamDates.weekday(r.date))）",
                    "rows": rows, "actions": actions])
        if let c = inboxCard(r.inbox) { out.append(c) }
        // 今天做了什么：最要紧的几件各一张（四样 + 那几次对话的「接着聊」）；属于哪件事项、几点的写在标题旁。
        // 做了的事只是报告：结果卡（object 带键值），不是确认卡——没有琥珀点和描边、不等你拍板；还没完的那部分在「要你接着办的」那张里
        var ids = Set<String>()
        for w in r.workOnCards {
            var note: [String] = []
            if let m = w.matterTitle ?? w.matter { note.append("事项：" + m) }
            if let s = w.started { note.append(DreamDates.stamp(s)) }
            if let n = w.todo { note.append("还没完，见要你接着办的第 \(n) 件") }
            let kv = w.storyLines.map { [$0.label, DreamText.whole($0.text)] }
            // id 按第一次对话起（两件共用一次对话时后一件加序号，不撞）
            var id = w.conversations.first.map { DreamCardID.work($0.id) } ?? DreamCardID.workPrefix + "\(ids.count + 1)"
            if ids.contains(id) { id += "-\(ids.count + 1)" }
            ids.insert(id)
            out.append(["id": id, "type": "object", "icon": "text.bubble", "title": w.title,
                        "note": note.joined(separator: " · "), "kv": kv, "actions": workActions(w, report: r.name)])
        }
        // 其它项目的进展：一张清单卡，一个项目一行，不放按钮（只汇报）
        if let c = DreamProjectsText.card(r.projects) { out.append(c) }
        if !r.done.isEmpty {
            out.append(["id": DreamCardID.done, "type": "object", "icon": "checkmark.circle", "title": "这一轮办完的", "note": "\(r.done.count) 件",
                        "rows": r.done.enumerated().map { i, d -> [String: Any] in
                            var row: [String: Any] = ["title": d.kind == .matter ? "事项「\(d.title)」" : d.title,
                                                      "sub": DreamText.whole((d.kind == .notTodo ? "不用接着办：" : "") + d.evidence)]
                            if let n = DreamReportLayout.rowNumber(i, of: r.done.count) { row["icon"] = n }
                            // 依据在另一份对话里：点开看（判断错了一眼就看得出）
                            if let ref = d.ref { row["actions"] = [["title": "看依据", "do": "open", "url": AICardProtocol.conversationLink(ref)]] }
                            // 判断不用接着办的：判断错了，点开那份对话接着说一句就行（对话有了新的一轮，下一轮照新的重新看）
                            else if d.kind == .notTodo, let c = d.conversation { row["actions"] = [["title": DreamReportLayout.openLink, "do": "open", "url": AICardProtocol.conversationLink(c)]] }
                            else if let m = d.matter, d.kind == .matter { row["actions"] = [["title": "看这件", "do": "open", "url": AICardProtocol.matterLink(m)]] }
                            return row
                        }])
        }
        if !r.tracking.isEmpty {
            out.append(["id": DreamCardID.tracking, "type": "list", "icon": "clock", "title": "在跟、今天没动的",
                        "rows": r.tracking.enumerated().map { i, t -> [String: Any] in
                            var sub = "结果：" + (t.outcome.isEmpty ? "还没有结果" : t.outcome)
                            if let w = t.waitingOn, !w.isEmpty { sub += " · 在等" + w }
                            if let c = t.checked, !c.isEmpty { sub += " · 去看了一眼：" + c }
                            sub += " · " + (t.last.map { "上次进展 " + DreamDates.short($0) } ?? "还没有进展")
                            var row: [String: Any] = ["title": t.title, "sub": DreamText.whole(sub), "actions": matterActions(t.id)]
                            if let n = DreamReportLayout.rowNumber(i, of: r.tracking.count) { row["icon"] = n }
                            return row
                        }])
        }
        for s in r.skills {
            out.append(["id": DreamCardID.skill(s.name), "type": "confirm", "need": false, "title": s.title, "body": s.body,
                        "kv": [["触发场景", s.trigger.isEmpty ? "—" : s.trigger], ["包含的脚本", s.scripts.isEmpty ? "没有" : s.scripts]],
                        "actions": [["title": "采用", "do": "agent", "style": "primary", "done": "已采用",
                                     "say": "采用技能草稿 \(s.name)：\(AgentMemory.adoptSkillSteps(s.name))"],
                                    ["title": "不要", "do": "agent", "style": "tertiary", "done": "已删掉", "say": "删掉技能草稿 \(s.name)"]]])
        }
        for t in r.taskIdeas {
            out.append(["id": DreamCardID.task(t.key), "type": "confirm", "need": false, "icon": "clock.arrow.circlepath",
                        "title": "这件事交给自动任务盯着？", "body": t.why,
                        "kv": [["做什么", t.what], ["什么时候", t.when]],
                        // 只有一个按钮：不想建就不点，这条建议只提这一次（State.suggestedTasks），不用再点一下「不用」
                        "actions": [["title": "建这条任务", "do": "agent", "style": "primary", "busy": "在准备…", "done": "提出来了", "say": taskIdeaSay(t)]]])
        }
        if !r.memory.isEmpty {
            let shown = Array(r.memory.prefix(memoryLimit))
            var card: [String: Any] = ["id": DreamCardID.memory, "type": "list", "icon": "brain", "title": "记忆的改动",
                                       "rows": shown.enumerated().map { i, m -> [String: Any] in memoryRow(m, i, of: shown.count) }]
            // 标题旁的条数和行数一致；放不下的写清先列几条、还有几条在日报里
            card["note"] = r.memory.count > memoryLimit ? "先列 \(memoryLimit) 条，还有 \(r.memory.count - memoryLimit) 条在日报里" : "\(r.memory.count) 条"
            out.append(card)
        }
        return out
    }
}
