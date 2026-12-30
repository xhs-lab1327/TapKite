// 日报 / 周报的文档：数据 → Markdown，落盘前自检
import Foundation

enum DreamReportText {
    /// 日报各段的先后（段落的名字、先后、锚都在 DreamReportLayout 里定）
    static let dailySections = DreamReportLayout.daily.filter { !$0.optional }.map(\.title)
    /// 标题里带件数的几段（「## 要你接着办的（3 件）」）：件数要和下面列的对得上
    static let countedDaily = DreamReportLayout.daily.filter(\.counted).map(\.title)
    static let weeklySections = DreamReportLayout.weekly.filter { !$0.optional }.map(\.title)
    /// 要你接着办的每件都写的三样；第四样「点「接着办 / 去拍板 / 接着聊」」随按钮变（DreamNextAction.field）
    static let todoFields = ["你当时要的", "做到了哪一步", "为什么停了"]
    /// 每段在网页里的锚（卡片上「还有 N 件」点开日报的对应位置：tapkite://daily/<名字>#pending）；旧名字的段落（以前的日报）照样有锚
    static let anchors: [String: String] = Dictionary((DreamReportLayout.daily + DreamReportLayout.weekly).flatMap { s in s.names.map { ($0, s.anchor) } },
                                                      uniquingKeysWith: { a, _ in a })
    /// 补上句号（已经有句末标点的不补）
    static func sentence(_ s: String) -> String {
        guard let last = s.last, !"。！？.!?…）)".contains(last) else { return s }
        return s + "。"
    }

    // MARK: 开头的关键几行

    /// 标题下面两三行，说完这一份最要紧的：要你动手的是哪几件（点名）、今天最大的进展、卡着的。没有的那一项不写；三样都没有写一句「没事」
    static func keyLines(_ r: DailyReport) -> [String] {
        typealias K = DreamReportLayout.Key
        var out: [String] = []
        let hands = r.hands
        if !hands.isEmpty {
            out.append(DreamReportLayout.keyLine(K.todo, hands.prefix(3).joined(separator: "、")
                                                 + (hands.count > 3 ? "，还有 \(hands.count - 3) 件" : "")))
        }
        if let best = biggest(r) { out.append(DreamReportLayout.keyLine(K.best, best)) }
        let stuck = stuckLines(r)
        if !stuck.isEmpty { out.append(DreamReportLayout.keyLine(K.stuck, stuck.joined(separator: "；"))) }
        if out.isEmpty {
            out.append(r.tracking.isEmpty ? "都收尾了：没有要你动手的，也没有在跟的事。" : "没有要你动手的；在跟的 \(r.tracking.count) 件今天都没动。")
        }
        return out
    }

    /// 今天最大的进展：今天办完的事项 > 今天做的事里有结果、又不用你接着办的最要紧那件（说出结果）> 以前那种按事项的说法；
    /// 今天什么都没做、但有办完的事，说办完了哪件
    static func biggest(_ r: DailyReport) -> String? {
        let n = r.work.count
        let more = n > 1 ? "（今天一共做了 \(n) 件）" : ""
        func finished(_ m: DreamMatterToday) -> String {
            // 结果优先用今天那件的「结果和收益」，没有就用事项今天的关键变化（都是写好的话，不另编）
            let w = r.work.first { $0.matter == m.id && $0.result != nil }
            let why = w?.result ?? (m.change.isEmpty ? nil : m.change)
            return "「\(m.title)」办完了" + (why.map { "：" + DreamText.whole($0) } ?? "") + more
        }
        // 今天办完的事项里，你今天动过手的（有对话归到它）排最前；只是整理时核实到别人办完了的，排在你自己做出结果的事后面——
        // 以前不分，「最大的进展」成了一件你没参与、别人回了句话的事
        let ended = r.today.filter { $0.status == .done }
        if let m = ended.first(where: { m in r.work.contains { $0.matter == m.id } }) { return finished(m) }
        let done = r.work.filter { $0.result != nil && $0.todo == nil && $0.trivial != true }
        if let w = done.max(by: { ($0.weight, -($0.started ?? .distantPast).timeIntervalSince1970) < ($1.weight, -($1.started ?? .distantPast).timeIntervalSince1970) }),
           let res = w.result {
            return "「\(w.title)」" + DreamText.whole(res) + more
        }
        if let m = ended.first { return finished(m) }
        func rank(_ m: DreamMatterToday) -> Int {
            if m.changed.contains(MatterStory.outcome) { return 1 }
            if m.entries.contains(where: { !$0.isCheck }) { return 2 }
            return 3
        }
        if let m = r.today.enumerated().min(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) })?.element {
            let change = m.change.isEmpty ? "有进展" : m.change
            return "「\(m.title)」" + change + (r.today.count > 1 ? "（另有 \(r.today.count - 1) 件也有进展）" : "")
        }
        let doneItems = r.done.filter { $0.kind != .notTodo }
        guard let d = doneItems.first else { return nil }
        return "「\(d.title)」办完了" + (doneItems.count > 1 ? "（一共办完 \(doneItems.count) 件）" : "")
    }

    /// 卡着的：交给助手办没办成的（说原因）、在等别人的事项（说等谁），最多点名 3 件
    static func stuckLines(_ r: DailyReport) -> [String] {
        var out: [String] = []
        for t in r.todo where t.blocked {
            // 模型写了关键的话就用它；没写（关键的话就是「为什么停了」那句）从「没办成」截起，前面怎么点的按钮这里不用说
            var why = t.point
            if why.isEmpty || why == t.stopped { why = t.stopped.range(of: "没办成").map { String(t.stopped[$0.lowerBound...]) } ?? t.stopped }
            out.append("「\(t.title)」" + DreamText.whole(why))
        }
        let waiting = r.today.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) } + r.tracking.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) }
        for (title, w) in waiting { out.append("「\(title)」" + ((w ?? "").isEmpty ? "在等别人" : "在等" + DreamText.whole(w!))) }
        return out.count > 3 ? Array(out.prefix(3)) + ["还有 \(out.count - 3) 件"] : out
    }

    // MARK: 日报

    static func daily(_ r: DailyReport) -> String {
        var out = "# 日报 · \(DreamDates.day(r.date))（\(DreamDates.weekday(r.date))）\n\n"
        for l in keyLines(r) { out += "- \(l)\n" }
        out += "\n"
        let groupIDs = Set(r.groups.compactMap(\.matter))
        typealias L = DreamReportLayout

        out += "## \(L.todo.heading(r.todo.count))\n\n"
        if r.todo.isEmpty { out += "没有要你接着办的。\n\n" }
        for (i, t) in r.todo.enumerated() {
            out += "### \(L.numberedHeading(i + 1, t.title))\n"
            if !t.point.isEmpty { out += t.point + "\n" }
            out += "- 你当时要的：\(t.wanted)\n"
            out += "- 做到了哪一步：\(t.progress)\n"
            out += "- 为什么停了：\(t.stopped)\n"
            // 按钮是哪一个、点了真会怎样（TapKite 按记录定的按钮，和卡片上的一致）
            out += "- \(t.action.field)：\(t.action.line(t.resume))\n"
            if let m = t.matter { out += "- 属于事项：\(t.matterTitle ?? m)" + (groupIDs.contains(m) ? "（今天做的见下面）" : "（matters/\(m).md）") + "\n" }
            if let h = t.hint { out += "- 提醒：\(h)\n" }
            // 那份对话的入口：不起眼的「打开对话」（去拍板、接着聊本来就是打开它；接着办是在后台办，想自己看也能打开）
            let entry = t.ref.map { L.convEntry($0, link: L.openLink) } ?? (t.started.map { DreamDates.stamp($0) + " 开始的那份" } ?? "那份对话")
            out += "- \(L.convField)：" + entry + (t.since.map { " · \($0)" } ?? "") + "\n\n"
        }

        // 找过你的：这一轮真去查了才有这一段（查了、没人找也写一句，知道是看过的）
        out += inboxSection(r)

        // 今天做了什么：按事项分组（事项在前、其它最后，组内按时间），每件四样 + 对话入口；事项整体的四段不重复，组头一行「现在 / 下一步」
        out += "## \(L.today.heading(r.work.count))\n\n"
        if r.groups.isEmpty { out += "今天没有新的对话。\n\n" }
        var workIndex = 0
        for g in r.groups {
            if let m = g.matter {
                var tags = ["事项"]
                if g.created { tags.append("新记下的") }
                if let s = g.status { tags.append(s.label) }
                out += "### \(L.groupHeading(g.title, tags: tags.joined(separator: " · ")))\n"
                var head: [String] = []
                if !g.stage.isEmpty { head.append("现在：\(g.stage)") }
                if g.status != .done {
                    if !g.next.isEmpty { head.append("下一步：\(g.next)") }
                    if let w = g.waitingOn, !w.isEmpty { head.append("在等：\(w)") }
                }
                let entry = "matters/\(m).md · [接着聊这件](\(AICardProtocol.matterChatLink(m)))"
                out += (head.isEmpty ? entry : head.joined(separator: "；") + "（\(entry)）") + "\n"
                if let n = g.note { out += "今天事项里记了一条：\(n)\n" }
                out += "\n"
            } else {
                out += "### \(L.groupHeading(L.otherGroup, tags: nil))\n\n"
            }
            for w in g.items {
                out += L.workMark + L.numbered(workIndex, of: r.work.count, w.title) + "\n"
                workIndex += 1
                for (label, text) in w.storyLines { out += "- \(label)：\(text)\n" }
                var conv = w.conversations.map { L.convEntry($0) }.joined(separator: "；")
                if let n = w.todo { conv += " · 还没完，见「\(L.todo.title)」第 \(n) 件" }
                out += "- \(L.convField)：\(conv)\n\n"
            }
        }

        // 其它项目的进展：只汇报（做了什么、停在哪、git 照事实），没有按钮；没有就不写这一段
        out += DreamProjectsText.daily(r.projects)

        out += "## \(L.done.heading(r.done.count))\n\n"
        if r.done.isEmpty { out += "这一轮没有新办完的。\n\n" }
        for (i, d) in r.done.enumerated() {
            let text: String
            switch d.kind {
            case .item: text = "\(d.title)：\(d.evidence)"
            case .matter: text = "事项「\(d.title)」办完了：\(d.evidence)"
            case .notTodo: text = "\(d.title)（判断不用接着办）：\(d.evidence)"
            }
            out += L.listLine(i, of: r.done.count, text) + "\n"
        }
        if !r.done.isEmpty { out += "\n" }

        out += "## \(L.tracking.heading(r.tracking.count))\n\n"
        if r.tracking.isEmpty { out += "没有别的在跟的事项。\n\n" }
        for (i, t) in r.tracking.enumerated() {
            // 几样之间用句号隔开：结果和收益那句里常有自己的分号
            var parts = ["\(MatterStory.outcome)：" + (t.outcome.isEmpty ? "还没有结果" : DreamText.whole(t.outcome))]
            if !t.next.isEmpty { parts.append("下一步：\(t.next)") }
            if let w = t.waitingOn, !w.isEmpty { parts.append("在等：\(w)") }
            if let c = t.checked, !c.isEmpty { parts.append("整理时去看了一眼：\(DreamText.whole(c))") }
            out += L.listLine(i, of: r.tracking.count, "\(t.title)（\(t.status.label) · " + (t.last.map { "上次进展 " + DreamDates.short($0) } ?? "还没有进展") + "）："
                + parts.map(sentence).joined() + "（matters/\(t.id).md）") + "\n"
        }
        if !r.tracking.isEmpty { out += "\n" }

        out += "## \(L.memory.title)\n\n"
        if r.memory.isEmpty { out += (r.stats.memories == nil ? "没数出来（找不到整理前的提交）。" : "记忆没有改动。") + "\n\n" }
        for (i, m) in r.memory.enumerated() {
            // 改了什么 · 为什么（你的原话）· 来自哪次对话（链接）· 证据文件
            // 每一截都以句号收住（「（出现 1 次）」「（reply-style.md）」这种括号结尾的也补）
            func end(_ s: String) -> String { s.last.map { "。！？.!?…".contains($0) } == true ? s : s + "。" }
            let head = "\(m.change)「\(m.shownTitle)」" + (m.candidate ? (m.change.contains("候选") ? "" : "（候选）") : m.title.isEmpty ? "" : "（\(m.file)）")
            var t = end(head + (m.what.isEmpty ? "" : "：\(m.what)")) + "为什么：" + end(m.why.isEmpty ? "没有说明原因" : m.why)
            let convs = m.conversations.map { L.convEntry($0, link: L.memoryConvLink) }
            if !convs.isEmpty || m.goneConversations > 0 {
                let gone = m.goneConversations
                t += "来自：" + convs.joined(separator: "；") + (gone == 0 ? "" : convs.isEmpty ? "\(gone) 次对话，记录都已经不在了" : "；另有 \(gone) 次对话的记录已经不在了")
            }
            if let e = m.evidence { t += "（证据：\(e)）" }
            out += L.listLine(i, of: r.memory.count, t) + "\n"
        }
        if !r.memory.isEmpty { out += "\n" }

        // 这一轮整理：两三行人话；完整的明细在元信息（daily/<名字>.json 的 notes）里
        out += "## \(L.run.title)\n\n"
        for n in r.brief { out += "- \(n)\n" }
        if let w = r.weekly { out += "- 这一轮还出了上一周的周报：weekly/\(w).md\n" }
        if let p = r.replaced {
            out += "- \(DreamDates.short(String(p.name.prefix(10)))) 那份日报你还没打开，那里要你接着办的都接着列在这里了"
                + (p.done > 0 ? "；那一份里办完的 \(p.done) 件见 daily/\(p.name).md" : "") + "\n"
        }
        return out
    }

    /// 「找过你的」一条写成一行：什么时候、谁（在哪）：说了什么。等你：做什么（最晚什么时候）。已记成事项「…」
    static func inboxLine(_ m: DreamInboxLine) -> String {
        var t = [m.at, m.who].filter { !$0.isEmpty }.joined(separator: " ") + (m.place.isEmpty ? "" : "（\(DreamText.whole(m.place))）") + "：" + sentence(DreamText.whole(m.said))
        // 「等你：做什么（最晚什么时候）。」——括号结尾的也收一个句号（后面还接着「已记成事项」）
        if m.waiting { t += "等你：" + DreamText.whole(m.need).trimmingCharacters(in: CharacterSet(charactersIn: "。 ")) + (m.due.isEmpty ? "" : "（最晚 \(DreamText.whole(m.due))）") + "。" }
        if let id = m.matter { t += "已记成事项「\(m.matterTitle ?? id)」（matters/\(id).md）。" }
        return t
    }

    /// 日报里「找过你的」这一节（这一轮没查成为空串：文档里不出现空段）
    static func inboxSection(_ r: DailyReport) -> String {
        guard r.inboxScanned || !r.inbox.isEmpty else { return "" }
        typealias L = DreamReportLayout
        let out = "## \(L.inbox.heading(r.inbox.count))\n\n"
        if r.inbox.isEmpty {
            return out + (r.inboxSince.map { DreamDates.stamp($0) + " 以后" } ?? "这段时间") + "没有人找你。\n\n"
        }
        return out + r.inbox.enumerated().map { L.listLine($0.offset, of: r.inbox.count, inboxLine($0.element)) + "\n" }.joined() + "\n"
    }

    /// 四段，按讲的先后；空着的照用户读得懂的写（问题没写用那一句「这是件什么事」，结果没写是「还没有结果」，别的「还没写」），不写「事项里没写」这类话
    static func storyLines(problem: String, goal: String, approach: String, outcome: String, summary: String = "") -> [(String, String)] {
        func one(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ") }
        return [(MatterStory.problem, one(problem).isEmpty ? (one(summary).isEmpty ? "还没写" : one(summary)) : one(problem)),
                (MatterStory.goal, one(goal).isEmpty ? "还没写" : one(goal)),
                (MatterStory.approach, one(approach).isEmpty ? "还没写" : one(approach)),
                (MatterStory.outcome, one(outcome).isEmpty ? "还没有结果" : one(outcome))]
    }

    /// 周报里一件的「结果和收益」：周初 → 现在（这一周没变的、这一周才记下的各自说清）
    static func weeklyOutcome(_ m: WeeklyMatter) -> String {
        let now = m.outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "还没有结果" : m.outcome.replacingOccurrences(of: "\n", with: " ")
        if m.newThisWeek { return "这一周才记下这件，现在「\(now)」" }
        guard let from = m.outcomeFrom else { return now }
        let f = from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "还没有结果" : from.replacingOccurrences(of: "\n", with: " ")
        return f == now ? "这一周没变：\(now)" : "周初「\(f)」→ 现在「\(now)」"
    }

    // MARK: 周报

    /// 周报开头几行：这一周的数、结果变化最大的那件、卡着的
    static func weeklyKeyLines(_ w: WeeklyReport) -> [String] {
        typealias K = DreamReportLayout.Key
        var out = [DreamReportLayout.keyLine(K.week, "\(w.matters.count) 件事项有进展" + (w.other.isEmpty ? "" : "、另有 \(w.other.count) 件零散的事")
                                             + "，办完 \(w.done.count) 件，还卡着 \(w.stuck.count) 件")]
        let moved = w.matters.filter { m in !m.newThisWeek && m.outcomeFrom != nil && weeklyOutcome(m).hasPrefix("周初") }
        if let m = moved.first(where: { $0.status == .done }) ?? moved.first {
            out.append(DreamReportLayout.keyLine(K.moved, "「\(m.title)」" + weeklyOutcome(m)))
        }
        if !w.stuck.isEmpty {
            out.append(DreamReportLayout.keyLine(K.stuck, w.stuck.prefix(3).map { "「\($0.title)」" }.joined(separator: "、") + (w.stuck.count > 3 ? "，还有 \(w.stuck.count - 3) 件" : "")))
        }
        return out
    }

    static func weekly(_ w: WeeklyReport) -> String {
        typealias L = DreamReportLayout
        let last = w.end.addingTimeInterval(-86400)
        var out = "# 周报 · \(w.name)（\(DreamDates.short(w.start)) – \(DreamDates.short(last))）\n\n"
        for l in weeklyKeyLines(w) { out += "- \(l)\n" }
        out += "\n"
        // 每件事项这一周的四样（和日报每件同一组词）：因为什么在推进、做了什么（概括）、关键的取舍、结果和收益从周初到周末；
        // 下面是这一周和它有关的对话（最主要的几次）、接着聊这件
        out += "## \(L.weekMatters.heading(w.matters.count))\n\n"
        if w.matters.isEmpty { out += "这一周没有事项有进展。\n\n" }
        for (mi, m) in w.matters.enumerated() {
            out += "### \(L.numbered(mi, of: w.matters.count, L.taggedHeading(m.title, m.status.label)))\n"
            out += "- \(DreamWorkStory.why)：\(m.why.isEmpty ? (m.summary.isEmpty ? "还没写" : m.summary) : m.why)\n"
            // 做了哪些：一件一行带序号（只有一件就写在同一行）
            if m.didList.count > 1 {
                out += "- \(DreamWorkStory.did)：\n"
                for (i, d) in m.didList.prefix(DreamWeekly.didLimit).enumerated() { out += "  \(i + 1). \(d)\n" }
                if m.didList.count > DreamWeekly.didLimit { out += "  还有 \(m.didList.count - DreamWeekly.didLimit) 件，在每天的日报里\n" }
            } else {
                out += "- \(DreamWorkStory.did)：\(m.didList.first ?? "这一周没有对话，只在事项里记了进度")\n"
            }
            if let c = m.choice { out += "- \(DreamWorkStory.choice)：\(c)\n" }
            out += "- \(DreamWorkStory.result)：\(weeklyOutcome(m))\n"
            if m.status != .done {
                var next = m.next
                if let w = m.waitingOn, !w.isEmpty { next += (next.isEmpty ? "" : "；") + "在等：\(w)" }
                if !next.isEmpty { out += "- 下一步：\(next)\n" }
            }
            var conv = m.conversations.map { L.convEntry($0) }
            if m.moreConversations > 0 { conv.append("还有 \(m.moreConversations) 次") }
            out += "- \(L.convField)：" + (conv.isEmpty ? "" : conv.joined(separator: "；") + " ")
                + "（matters/\(m.id).md · [接着聊这件](\(AICardProtocol.matterChatLink(m.id)))）\n\n"
        }
        // 零散的事：没归到事项的，一件一行（做了什么：结果，对话入口），文档里全列
        out += "## \(L.weekOther.heading(w.other.count))\n\n"
        if w.other.isEmpty { out += "这一周没有别的零散的事。\n\n" }
        for (i, x) in w.other.enumerated() {
            let res = x.result ?? x.did
            out += L.listLine(i, of: w.other.count, "\(x.title)：\(DreamText.whole(res))" + (x.conversations.isEmpty ? "" : "（" + x.conversations.map { L.convEntry($0) }.joined(separator: "；") + "）")) + "\n"
        }
        if !w.other.isEmpty { out += "\n" }
        out += DreamProjectsText.weeklySection(w.projects)
        out += "## \(L.weekDone.heading(w.done.count))\n\n"
        if w.done.isEmpty { out += "这一周没有办完的。\n\n" }
        for (i, d) in w.done.enumerated() { out += L.listLine(i, of: w.done.count, (d.kind == .matter ? "事项「\(d.title)」" : d.title) + "：\(d.evidence)") + "\n" }
        if !w.done.isEmpty { out += "\n" }
        out += "## \(L.weekStuck.heading(w.stuck.count))\n\n"
        if w.stuck.isEmpty { out += "没有卡着的。\n\n" }
        for (i, s) in w.stuck.enumerated() { out += L.listLine(i, of: w.stuck.count, "\(s.title)：\(s.why)") + "\n" }
        if !w.stuck.isEmpty { out += "\n" }
        out += "## \(L.weekDailies.heading(w.dailies.count))\n\n"
        if w.dailies.isEmpty { out += "这一周没有日报。\n" }
        for (i, d) in w.dailies.enumerated() { out += L.listLine(i, of: w.dailies.count, "\(DreamDates.short(String(d.name.prefix(10)))) \(d.headline)（daily/\(d.name).md）") + "\n" }
        return out
    }

    // MARK: 校验

    struct Section {
        var title: String
        var count: Int?
        var body: [String]
    }

    /// 按「## 」拆段；标题里的「（N 件）」「（N 份）」取出来
    static func sections(_ md: String) -> [Section] {
        var out: [Section] = []
        for line in md.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                var t = String(line.dropFirst(3))
                var n: Int?
                if let open = t.lastIndex(of: "（"), t.hasSuffix("）") {
                    let inner = t[t.index(after: open)..<t.index(before: t.endIndex)]
                    n = Int(inner.split(separator: " ").first ?? "")
                    t = String(t[..<open])
                }
                out.append(Section(title: t.trimmingCharacters(in: .whitespaces), count: n, body: []))
            } else if !out.isEmpty {
                out[out.count - 1].body.append(line)
            }
        }
        return out
    }

    /// 文档的结构对不对：必需的段落都在、件数对得上列出来的、要你接着办的每件四样都写了（第四样是哪个按钮都行）、
    /// 今天做了什么每件都有「因为什么」「做了什么」和对话入口、周报每件事项有这一周的因为什么 / 做了什么 / 结果和收益。返回问题（空 = 没问题）
    static func validate(_ md: String, kind: ReportKind = .daily) -> [String] {
        var problems: [String] = []
        let head = kind == .daily ? "# 日报" : "# 周报"
        if !md.hasPrefix(head) { problems.append("开头不是「\(head)」") }
        let secs = sections(md)
        let required = kind == .daily ? dailySections : weeklySections
        for name in required where !secs.contains(where: { $0.title == name }) { problems.append("缺「\(name)」一段") }
        for s in secs {
            guard let layout = DreamReportLayout.sections(kind).first(where: { $0.title == s.title }), layout.counted else { continue }
            guard let n = s.count else { problems.append("「\(s.title)」标题里没写件数"); continue }
            let listed = DreamReportLayout.items(s.body, items: layout.items).count
            if listed != n { problems.append("「\(s.title)」写着 \(n) 件，列了 \(listed) 件") }
        }
        typealias L = DreamReportLayout
        /// 一段里每件的几行（第一行是小标题）：按组排的那段按「#### 」分，别的按「### 」
        func blocks(_ name: String, mark: String = "### ") -> [[String]] {
            var out: [[String]] = []
            var inItem = false
            for l in secs.first(where: { $0.title == name })?.body ?? [] {
                if l.hasPrefix(mark) { out.append([l]); inItem = true }
                else if l.hasPrefix("### ") || l.hasPrefix("#### ") { inItem = false }
                else if inItem { out[out.count - 1].append(l) }
            }
            return out
        }
        func has(_ b: [String], _ f: String) -> Bool {
            guard let i = b.firstIndex(where: { $0.hasPrefix("- \(f)：") }) else { return false }
            // 写在同一行；或者「- 做了什么：」下面一件一行（缩进的「1. 」）
            return b[i].count > f.count + 3 || (i + 1 < b.count && b[i + 1].hasPrefix("  ") && b[i + 1].trimmingCharacters(in: .whitespaces).count > 2)
        }
        func require(_ name: String, _ fields: [String], mark: String = "### ") {
            for b in blocks(name, mark: mark) {
                for f in fields where !has(b, f) { problems.append("「\(b[0].dropFirst(mark.count))」没写「\(f)」") }
            }
        }
        if kind == .daily {
            require(L.todo.title, todoFields)
            for b in blocks(L.todo.title) where !DreamNextAction.allCases.contains(where: { has(b, $0.field) }) {
                problems.append("「\(b[0].dropFirst(4))」没写点了按钮会怎样")
            }
            // 今天做了什么：每件一定有「因为什么」「做了什么」（兜底也有）和对话入口；另外两样漏了不写那一行，不算错
            require(L.today.title, DreamWorkStory.required + [L.convField], mark: L.workMark)
            // 其它项目的进展（有这一段时）：每个项目都有做了什么、停在哪
            require(L.projects.title, [L.projectDid, L.projectStopped])
        } else {
            require(L.weekMatters.title, [DreamWorkStory.why, DreamWorkStory.did, DreamWorkStory.result])
            require(L.weekProjects.title, [L.projectDid, L.projectStopped])
        }
        return problems
    }

    /// 文档和卡片说的是不是同一批事、数字一不一致（落盘那一刻拿这一轮的卡片对一遍）。返回问题（空 = 一致）
    static func consistency(_ md: String, cards: [AICard]) -> [String] {
        typealias L = DreamReportLayout
        var problems: [String] = []
        let secs = sections(md)
        func sec(_ s: DreamReportSection) -> Section? { secs.first { $0.title == s.title } }
        let todoTitles = L.items(sec(L.todo)?.body ?? [], items: L.todo.items).map(\.title)
        let todoN = sec(L.todo)?.count ?? 0
        let todoCards = cards.filter { $0.id.hasPrefix(DreamCardID.todoPrefix) }
        if todoCards.count > todoN { problems.append("卡上摊了 \(todoCards.count) 件要你接着办的，文档里只有 \(todoN) 件") }
        for (i, c) in todoCards.enumerated() {
            if i >= todoTitles.count || todoTitles[i] != c.title { problems.append("卡片「\(c.title)」和文档里第 \(i + 1) 件对不上") }
        }
        // 「还有 N 件」：卡上没摊的，文档里都列着（日报入口那一类那一行的小字「先列 4 件，还有 2 件在日报里」）
        func more(_ prefix: String) -> Int {
            guard let row = cards.first(where: { $0.id == DreamCardID.report })?.rows.first(where: { $0.title.hasPrefix(prefix) }),
                  let m = (row.sub ?? "").firstMatch(of: #/还有 (\d+) 件在日报里/#) else { return 0 }
            return Int(m.1) ?? 0
        }
        let moreTodo = more("要你接着办")
        if moreTodo != todoN - todoCards.count { problems.append("卡上写还有 \(moreTodo) 件，文档里还有 \(todoN - todoCards.count) 件没上卡") }
        // 今天做了什么：最要紧的几件各一张卡（每张都是文档里的某一件），多的在日报入口上写「还有 N 件今天做的事」
        let workTitles = L.items(sec(L.today)?.body ?? [], items: L.today.items).map(\.title)
        let workCards = cards.filter { $0.id.hasPrefix(DreamCardID.workPrefix) }
        for c in workCards where !workTitles.contains(c.title) { problems.append("卡片「\(c.title)」不在文档的「\(L.today.title)」里") }
        let moreWork = more("今天做了")
        let todayN = sec(L.today)?.count ?? 0
        if workCards.count + moreWork != todayN { problems.append("「\(L.today.title)」文档里 \(todayN) 件，卡上 \(workCards.count) 张、写着还有 \(moreWork) 件") }
        if cards.contains(where: { $0.id.hasPrefix(DreamCardID.matterPrefix) }) { problems.append("还出了以前那种一件事项一张的卡") }
        // 今天做了什么那几张卡上的对话入口：每个「接着聊」都指向一份对话（tapkite://conversation/）
        for c in workCards where !c.actions.contains(where: { AICardProtocol.conversationID(fromLink: $0.url) != nil || AICardProtocol.matterID(fromLink: $0.url) != nil || AICardProtocol.reportLink(fromLink: $0.url) != nil }) {
            problems.append("卡片「\(c.title)」没有对话入口")
        }
        // 其它项目的进展：卡上列的 + 「还有 N 个在日报里」= 文档里的个数；卡上没有按钮
        let projectsN = sec(L.projects)?.count ?? 0
        let projectsCard = cards.first { $0.id == DreamCardID.projects }
        let projectRows = projectsCard?.rows.count ?? 0
        let projectMore = (projectsCard?.note ?? "").firstMatch(of: #/还有 (\d+) 个在日报里/#).flatMap { Int($0.1) } ?? 0
        if projectRows + projectMore != projectsN { problems.append("「\(L.projects.title)」文档里 \(projectsN) 个，卡上 \(projectRows) 行、写着还有 \(projectMore) 个") }
        if let c = projectsCard, !c.actions.isEmpty || c.rows.contains(where: { !$0.actions.isEmpty }) { problems.append("「\(L.projects.title)」卡上不该有按钮") }
        let projectTitles = L.items(sec(L.projects)?.body ?? [], items: L.projects.items).map(\.title)
        for r in projectsCard?.rows ?? [] where !projectTitles.contains(r.title) { problems.append("卡上的项目「\(r.title)」不在文档的「\(L.projects.title)」里") }
        // 找过你的：卡上列的 + 「还有 N 条在日报里」= 文档里的条数；卡上没有按钮
        let inboxN = sec(L.inbox)?.count ?? 0
        let inboxCard = cards.first { $0.id == DreamCardID.inbox }
        let inboxMore = (inboxCard?.note ?? "").firstMatch(of: #/还有 (\d+) 条在日报里/#).flatMap { Int($0.1) } ?? 0
        if (inboxCard?.rows.count ?? 0) + inboxMore != inboxN { problems.append("「\(L.inbox.title)」文档里 \(inboxN) 条，卡上 \(inboxCard?.rows.count ?? 0) 行、写着还有 \(inboxMore) 条") }
        if let c = inboxCard, !c.actions.isEmpty || c.rows.contains(where: { !$0.actions.isEmpty }) { problems.append("「\(L.inbox.title)」卡上不该有按钮") }
        let pairs: [(DreamReportSection, String)] = [(L.done, DreamCardID.done), (L.tracking, DreamCardID.tracking)]
        for (s, id) in pairs {
            let n = sec(s)?.count ?? 0
            let rows = cards.first { $0.id == id }?.rows.count ?? 0
            if n != rows { problems.append("「\(s.title)」文档里 \(n) 件，卡上 \(rows) 件") }
        }
        return problems
    }

    /// 文档和元信息说的是不是同一批事（周报凭元信息汇、设置页凭元信息画）：要你接着办的、今天做了什么（件数和每件的标题、先后）、办完的件数
    static func consistency(_ md: String, meta: ReportMeta) -> [String] {
        typealias L = DreamReportLayout
        var problems: [String] = []
        let secs = sections(md)
        func titles(_ s: DreamReportSection) -> [String] { L.items(secs.first { $0.title == s.title }?.body ?? [], items: s.items).map(\.title) }
        if titles(L.todo) != meta.todo.map(\.title) { problems.append("「\(L.todo.title)」文档和元信息对不上") }
        if let work = meta.work, titles(L.today) != work.map(\.title) { problems.append("「\(L.today.title)」文档 \(titles(L.today).count) 件，元信息 \(work.count) 件，或者先后不一样") }
        let done = secs.first { $0.title == L.done.title }?.count ?? 0
        if done != meta.done.count { problems.append("「\(L.done.title)」文档 \(done) 件，元信息 \(meta.done.count) 件") }
        return problems
    }
}
