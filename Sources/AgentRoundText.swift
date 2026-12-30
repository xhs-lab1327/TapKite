import Cocoa

/// 往前的每一轮那一项、结论那段写什么
final class AgentRoundText {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 往前的每一轮：内容没变就用上次做好的（结论要渲染 Markdown；几十轮的对话每开一轮、每次卡片状态变都全部重做一遍就卡）
    func historyItem(_ r: AgentShellRound) -> AgentHistoryItem {
        let sig = r.order.map { id in r.states[id].map { "\($0.busy.count)\($0.usedLine ?? "")\($0.ended)\($0.ignored)\($0.stale)\($0.dropped != nil)\($0.picked.map { "\($0.option):\($0.action)" } ?? "")\($0.usedAt != nil)" } ?? "" }.joined(separator: ",")
        let key = r.question + "\u{1}" + r.conclusion + "\u{1}" + r.interjections.map { $0.text + ($0.reply ?? "") }.joined(separator: "\u{2}") + "\u{1}" + sig
            + "\u{1}\(r.order.count)|\(r.steps.count)|\(r.started.timeIntervalSince1970)"
        if let c = r.historyCache, c.key == key { return c.item }
        let item = makeHistoryItem(r)
        r.historyCache = (key, item)
        return item
    }

    private func makeHistoryItem(_ r: AgentShellRound) -> AgentHistoryItem {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let c = r.conclusion
        let one = AgentReplyText.firstSentence(c, complete: false) ?? r.order.first.flatMap { r.cards[$0]?.title } ?? ""
        // 插过的话写在前面（「⤷ 你插话：…—— 回复」），再是结论
        let md = NSMutableAttributedString()
        for it in r.interjections {
            // 「↳」小字号下画得怪：换成 SF Symbol
            md.append(AgentShellStyle.symbolText("arrow.turn.down.right", 10.5, AgentShellStyle.t3, wrap: true, lineHeight: 1.6))
            md.append(AgentShellStyle.text((AICardReplay.notSaidByUser(it.text) ? " " : " 你插话：") + it.text + (it.reply.map { " —— " + $0 } ?? "") + "\n", AgentShellStyle.font(12.5), AgentShellStyle.t2, wrap: true, lineHeight: 1.6))
        }
        md.append(c.isEmpty ? NSAttributedString(string: "（没有文字回答）", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: AgentShellStyle.t3])
                            : AnswerMarkdown.render(c).text)
        let lines = r.order.compactMap { id -> String? in
            guard let card = r.cards[id] else { return nil }
            // 视图卡写 alt（图里的内容）；别的写小字
            let extra = card.type == .view ? (card.plainText == card.title ? nil : card.plainText) : card.note
            // 这张卡后来怎么样了也写上（拍了什么板、结束了、撤回了）：往前翻的时候这一轮的卡片就是一份存档
            var state: String?
            if let st = r.states[id] {
                if st.dropped != nil { state = "撤回了" }
                else if st.stale { state = "已过时" }
                else if st.ended { state = "已结束" + (st.usedLine.map { " · " + $0 } ?? "") }
                else if st.ignored { state = card.isDecision ? "忽略了" : "关掉了" }
                // 点了按钮、Agent 还在办：只写选了什么 + 「在办」，不写按钮的 done 那行字（「已做好」之类，还没做好）
                else if !st.busy.isEmpty {
                    let picked = st.picked.flatMap { p in card.options.indices.contains(p.option) ? "选了「\(card.options[p.option].title)」 · " : nil } ?? ""
                    state = picked + "在办"
                }
                else if let p = st.picked, card.options.indices.contains(p.option) { state = "选了「\(card.options[p.option].title)」" + (st.usedLine.map { " · " + $0 } ?? "") }
                else if st.usedAt != nil { state = st.usedLine ?? "办了" }
            }
            return "· " + card.title + (extra.map { "：" + $0 } ?? "") + (state.map { "（\($0)）" } ?? "")
        }
        // 没用工具的一轮：不写「做了什么」那行
        return AgentHistoryItem(question: r.question, oneLine: one, time: f.string(from: r.started), processTitle: shell.processContent.doneTitle(r)?.title ?? "",
                                conclusion: md, cardLines: lines)
    }

    func conclusionText(_ r: AgentShellRound) -> NSAttributedString {
        let prose = r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines)
        let out = NSMutableAttributedString()
        if !prose.isEmpty {
            // 一句话的结论：照稿里 .hl（14.5 半粗）；长的、带格式的照常用 Markdown 渲染
            let simple = !prose.contains("\n") && prose.count <= 80 && !prose.contains("`") && !prose.hasPrefix("#") && !prose.hasPrefix("- ")
            if simple {
                let plain = prose.replacingOccurrences(of: "**", with: "")
                out.append(AgentShellStyle.text(plain, AgentShellStyle.font(14.5, .semibold), AgentShellStyle.t1, wrap: true, lineHeight: 1.5))
            } else {
                out.append(AnswerMarkdown.render(prose).text)
            }
        }
        for e in r.errors { out.append(AnswerMarkdown.errorParagraph(e, leadingBreak: out.length > 0)) }
        if out.length == 0, !shell.output.running, !r.stopped, r.live, r.order.isEmpty, r.permIDs.isEmpty, r.segments.count == 1 {
            out.append(AnswerMarkdown.note("（没有返回内容）"))
        }
        return out
    }
}
