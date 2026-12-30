// 一份对话里还没收尾的事：TapKite 按记录算，模型只判断、措辞
import Foundation

/// 一份对话里还没收尾的事。都从记录里来：卡片原文（每一轮的 tapkite 块）、卡片上做过的事（cardStates）、每一轮怎么结束的
struct DreamFacts: Equatable {
    /// 没拍的板：还摆着、等用户按的决策卡（没撤回、没定、没结束、没被更正卡顶掉，用户也没在对话里回应过）
    var undecided: [String] = []
    /// 没成功的交回：点了交回 Agent 的按钮，最后没办成
    var failed: [String] = []
    /// 怎么结束的：nil = 正常答完
    var ending: String?
    /// 助手最后一段以问句收尾，之后用户没再说话
    var askedLast = false
    /// 卡片上点了「稍后」「先不发」这类只记一笔的按钮
    var deferred: [String] = []
    /// 用户说过的、带「回头 / 明天 / 晚点」这类词的原话（按字面挑的）
    var promises: [String] = []

    var isClear: Bool { undecided.isEmpty && failed.isEmpty && ending == nil && !askedLast && deferred.isEmpty }
    /// TapKite 自己就能断定没收尾的：等拍板、没办成、断了、往后放了
    var isOpen: Bool { !undecided.isEmpty || !failed.isEmpty || ending != nil || !deferred.isEmpty }
    /// 只是字面上的线索：助手最后在问、用户说过「回头 / 明天」。常常只是客套，要模型看过、判断是要办的事才跨天带着
    var hasHints: Bool { askedLast || !promises.isEmpty }

    /// 轻重：没办成的最重（用户多半以为已经办了），其次做到一半断了、等拍板、自己往后放的；只有字面线索的最轻
    var weight: Int {
        if !failed.isEmpty { return 5 }
        if ending != nil { return 4 }
        if !undecided.isEmpty { return 3 }
        if !deferred.isEmpty { return 2 }
        return askedLast ? 1 : 0
    }

    /// 一行一件：记账时比对「有没有冒出记账时没有的事」
    var lines: [String] {
        undecided.map { "没拍的板：" + $0 } + failed.map { "没成功的交回：" + $0 } + (ending.map { ["结尾：" + $0] } ?? [])
            + (askedLast ? ["结尾：助手最后在问"] : []) + deferred.map { "往后放了：" + $0 } + promises.map { "原话：" + $0 }
    }

    /// 「为什么停了」：TapKite 按记录写的一句（模型没写、没有可靠的判断时用），对用户说「你」，
    /// 去掉给模型看的「（choice，id: meet）」这类记号
    var stopLine: String {
        func clean(_ s: String) -> String {
            s.replacing(#/（[a-z]+，id: [^）]*）/#, with: "").replacing(#/（id: [^）]*）/#, with: "").replacingOccurrences(of: "用户", with: "你")
        }
        if let x = failed.first {
            let c = clean(x)
            return c.contains("：Agent 回报没办成") ? c.replacingOccurrences(of: "：Agent 回报没办成", with: "交给助手办，没办成") : "你在卡片" + c
        }
        if let e = ending { return clean(e) }
        if let u = undecided.first { return "卡片" + clean(u) + "还等你拍板" }
        if let d = deferred.first { return (d.hasPrefix("「") ? "你在卡片" : "") + clean(d) }
        if askedLast { return "助手最后在问你，你还没回" }
        if let p = promises.last { return "你说过回头再办：" + p }
        return "按记录看还没收尾"
    }

    /// 点「接着办」时发给助手的那句话里「停在哪」：以你的口吻对助手说（「上一轮被我中途停掉了」），不是日报里对你说的那句
    var agentStopLine: String {
        func clean(_ s: String) -> String {
            s.replacing(#/（[a-z]+，id: [^）]*）/#, with: "").replacing(#/（id: [^）]*）/#, with: "")
        }
        if let x = failed.first {
            let c = clean(x)
            if let r = c.range(of: "：Agent 回报没办成") { return "卡片" + c[..<r.lowerBound] + "那件交给你办，没办成" + c[r.upperBound...] }
            return "我在卡片" + c
        }
        if let e = ending {
            if e.hasPrefix("用户中途停掉") { return "上一轮被我中途停掉了，没做完" }
            if e.hasPrefix("最后一轮出错：") { return "上一轮出错断了：" + e.dropFirst("最后一轮出错：".count) }
            if e.hasPrefix("最后一句没有回答") { return "我最后那句你还没回答就断了（应用退出或会话没了）" }
            return clean(e)
        }
        return "上次没做完"
    }
}

enum DreamFactRules {
    /// 这份对话是从哪件事项的「接着聊这件」开的（看第一句里的标记，见 MatterChat）；不是的为 nil
    static func chatMatter(_ c: ConversationRecord) -> String? {
        c.turns.first { $0.role == .user }.flatMap { MatterChat.matterID(in: $0.text) }
    }

    /// 要你接着办的一件点了以后该怎样（TapKite 按记录里的事实定，不靠模型）：
    /// - 有没拍的板、点了「稍后」还没定的 → 去拍板：助手自己接不下去，打开那份对话、那张卡在眼前
    /// - 交回没成功、做到一半断了（被停掉、出错、最后一句没回答）→ 接着办：助手自己能往下做，在后台接回那份对话、发一句接着做
    /// - 只有「你说过回头再说」「助手最后在问你」→ 接着聊：在等你发话，打开那份对话
    /// 两种都有时先要你拍板（不拍板它也接不下去）
    static func nextAction(_ f: DreamFacts) -> DreamNextAction {
        if !f.undecided.isEmpty || !f.deferred.isEmpty { return .decide }
        if !f.failed.isEmpty || f.ending != nil { return .resume }
        return .chat
    }

    /// 日报里对你说的话 → 以你的口吻对助手说的话：日报里「你」是你、「助手」是它；发给助手时你是「我」、它是「你」
    static func toAgentVoice(_ s: String) -> String {
        s.replacingOccurrences(of: "你", with: "\u{1}").replacingOccurrences(of: "助手", with: "你").replacingOccurrences(of: "\u{1}", with: "我")
    }

    /// 点「接着办」时 TapKite 发给助手的那句话（显示在那份对话里，和你自己回去说「接着办」一样，不是隐藏消息）：
    /// 接着办哪件、停在哪（按记录现算的事实）、做到了哪一步、接下来做什么（日报里这件写的），最后让它先看一眼现在的样子再接着做。
    /// line：日报元信息里这件那一行（以前的日报没有进度 / 下一步，就少说两句）
    static func resumeMessage(title: String, facts: DreamFacts, line: ReportTodoLine?) -> String {
        func one(_ s: String) -> String { DreamReportText.sentence(toAgentVoice(DreamText.whole(s))) }
        var out = ["接着办「\(DreamText.whole(title))」——我在日报上点了「接着办」。"]
        var stop = "上次停在：" + DreamReportText.sentence(facts.agentStopLine)
        if let p = line?.progress?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty { stop += "做到了：" + one(p) }
        out.append(stop)
        var next = (line?.next ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = next.firstMatch(of: #/^回到[^，。]*那份对话(接着说)?[，,]?\s*/#) { next = String(next[m.range.upperBound...]) }
        out.append("接下来：" + (next.isEmpty ? "从停下的地方接着做完。" : one(next)))
        out.append("先看一眼现在的样子（文件、网页可能已经变了）再接着做；跟上面说的对不上，先停下来告诉我。")
        return out.joined(separator: "\n")
    }

    static let deferralWords = ["回头", "明天", "晚点", "晚些", "待会", "等会", "一会儿", "稍后", "下次", "改天", "过两天",
                                "之后再", "以后再", "先放", "先不", "先别", "下周", "有空再", "later", "tomorrow"]

    static func facts(_ c: ConversationRecord) -> DreamFacts {
        var f = DreamFacts()
        var cards: [String: AICard] = [:], order: [String] = [], settled: Set<String> = []
        var reports: [String: (ok: Bool, line: String?)] = [:], reportOrder: [String] = []
        for t in c.turns where t.role == .assistant {
            for op in AICardProtocol.split(t.raw ?? t.text).ops {
                switch op {
                case .put(let card):
                    if cards[card.id] == nil { order.append(card.id) }
                    cards[card.id] = card
                    settled.remove(card.id)
                    if let old = card.replaces { settled.insert(old) }
                case .drop(let id, _), .close(let id, _), .resolve(let id, _, _):
                    settled.insert(id)
                case .status(let id, let ok, let line):
                    if reports[id] == nil { reportOrder.append(id) }
                    reports[id] = (ok, line)
                default: break
                }
            }
        }
        var states: [String: (round: Int, rec: AICardStateRecord)] = [:]
        for (key, rec) in c.cardStates ?? [:] {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]) else { continue }
            let id = String(parts[1])
            if let cur = states[id], cur.round >= i { continue }
            states[id] = (i, rec)
        }
        func name(_ id: String) -> String {
            let t = DreamText.line(cards[id]?.title ?? "", 30)
            return (t.isEmpty ? "" : "「\(t)」") + "（" + (cards[id].map { $0.type.rawValue + "，" } ?? "") + "id: \(id)）"
        }
        func deferral(_ s: String) -> Bool { deferralWords.contains { s.localizedCaseInsensitiveContains($0) } }
        var failedIDs: Set<String> = []
        for id in order {
            guard let card = cards[id], !settled.contains(id) else { continue }
            let st = states[id]?.rec
            if let st, let why = st.failed, st.dropped == nil, st.stale != true, st.ended != true {
                let key = st.failedKey ?? ""
                if reports[AICardProtocol.statusTarget(cardId: id, key: key)]?.ok != true {
                    let button = card.action(for: key).map { "上点了「\(DreamText.line($0.title, 16))」" } ?? ""
                    f.failed.append(name(id) + button + "，没办成：" + DreamText.quote(why))
                    failedIDs.insert(id)
                }
                continue
            }
            let decisionKeys = Set(card.decisionKeys)
            let done = st?.done ?? []
            func deferKey(_ k: String) -> Bool { card.action(for: k).map { $0.kind == .local && deferral($0.title) } ?? false }
            func group(_ k: String) -> String { k.hasPrefix("r") ? String(k.split(separator: ":").first ?? "") : "card" }
            for k in done.sorted() where deferKey(k) {
                if done.contains(where: { $0 != k && group($0) == group(k) && decisionKeys.contains($0) && !deferKey($0) }) { continue }
                f.deferred.append(name(id) + "上点了「\(DreamText.line(card.action(for: k)?.title ?? "", 16))」（只记了一笔，没办）")
            }
            guard card.isDecision else { continue }
            let reported = reports.keys.contains { AICardProtocol.splitStatusTarget($0).cardId == id }
            let handled = st.map { s in
                s.pickedOption != nil || !decisionKeys.isDisjoint(with: s.done ?? []) || s.usedAt != nil || s.ignored == true
                    || s.ended == true || s.dropped != nil || s.stale == true || s.removed == true || s.talked == true
            } ?? false
            if handled || reported { continue }
            if st?.deferred == true {
                f.deferred.append(name(id) + "：在一摞里点了「稍后」，之后没再拍板")
            } else {
                f.undecided.append(name(id))
            }
        }
        for target in reportOrder {
            guard let r = reports[target], !r.ok else { continue }
            let id = AICardProtocol.splitStatusTarget(target).cardId
            guard !failedIDs.contains(id), !settled.contains(id), states[id]?.rec.dropped == nil else { continue }
            failedIDs.insert(id)
            f.failed.append(name(id) + "：Agent 回报没办成" + (r.line.map { "：" + DreamText.quote($0) } ?? ""))
        }
        if let last = c.turns.last {
            if last.role == .user {
                f.ending = "最后一句没有回答（做到一半断了：应用退出或会话没了）：「\(DreamText.quote(last.text))」"
            } else if let e = last.error {
                f.ending = e == "已停止" ? "用户中途停掉了最后一轮（没做完）" : "最后一轮出错：" + DreamText.quote(e)
            } else {
                let prose = AICardProtocol.split(last.raw ?? last.text).prose.trimmingCharacters(in: .whitespacesAndNewlines)
                f.askedLast = prose.hasSuffix("？") || prose.hasSuffix("?")
            }
        }
        for t in c.turns where t.role == .user && deferral(t.text) {
            if t.text.hasPrefix("在卡片") || t.text.hasPrefix("后台的「") || t.text.hasPrefix("后台任务有结果了") { continue }
            f.promises.append("\(DreamText.shortFormatter.string(from: t.date))「\(DreamText.line(t.text, 100))」")
        }
        f.promises = Array(f.promises.suffix(5))
        return f
    }

    static func factsText(_ f: DreamFacts) -> String {
        var out = ""
        if f.isClear { out += "- 没有等用户拍板的卡、没有没办成的交回，正常结束。\n" }
        for s in f.undecided { out += "- 没拍的板：\(s)\n" }
        for s in f.failed { out += "- 没成功的交回：\(s)\n" }
        if let e = f.ending { out += "- 结尾：\(e)\n" }
        if f.askedLast { out += "- 结尾：助手最后一段在问用户，之后用户没再说话\n" }
        for s in f.deferred { out += "- 往后放了：\(s)\n" }
        if !f.promises.isEmpty {
            out += "- 用户说过的「回头 / 明天 / 晚点」（按字面挑的，是不是答应要办的事你判断）：\n"
            for p in f.promises { out += "  - \(p)\n" }
        }
        return out
    }
}
