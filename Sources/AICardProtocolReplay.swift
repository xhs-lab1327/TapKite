// AICardProtocolReplay.swift — 照卡片外壳的规矩重放一份对话记录（指令怎么落到卡片上见 AICardProtocolMerge.swift）
import Foundation

// MARK: - 照卡片外壳的规矩重放一份对话记录：最终生效的那组卡、各自的状态、属于第几轮

/// 卡片外壳从记录重新打开一份对话（AgentConversations.continueConversation）时一轮一轮回放：每句用户的话开一轮、带上上一轮还在栏里的卡；
/// 每段回答的 tapkite 块按 id 落到卡上（拍过板的又被更新 → 旧的过时、追加更正卡 id-fix，之后这一轮再报旧 id 就是更正卡）；
/// 进下一轮之前把记录里的卡片状态放回去（拍没拍过板决定下一轮同 id 的更新要不要出更正卡、哪些卡带过去）。
/// 一轮进行中你点了按钮、Agent 回报又更新了那张卡的：点的按钮这时还没放回去，照记录里记的「被哪张更正卡顶掉、第几次 put 之后」照样出更正卡
/// （recordedFix；以前这里和外壳都是原地换，重新打开后更正卡没了、原来那张标着「已过时」）。
/// 只凭记录画卡的地方（设置页的日报、AICardSet）要的卡和外壳重放出来的是同一套：这里是同一套规矩的纯数据版本（不依赖 AppKit），
/// 每一轮的卡片 id、先后、状态和外壳重放出来的一致（replay 取最后一轮的卡片栏；设置页的日报用 collect，每一轮还在的卡都算）。
/// 外壳里几条判断直接调这里（acted、isLive、fixID、carryPick、leftBehind、backInto），两边不会各改各的。
/// 外壳里只跟眼前有关的分支（指针在卡上时先挂着不换、画布离屏自检、一摞里撤销期、交回 Agent 在等的回报）重放时走不到，这里不管
enum AICardReplay {
    /// 记录里的一句：用户的话（开一轮），或者一段回答（原文，带 tapkite 块）
    struct Turn {
        var user: Bool
        var text: String
        /// 用户这一句是插话（上一段回答还在跑时说的）：不另开一轮，后面的回答接在同一轮里
        var interject: Bool
        init(user: Bool, text: String, interject: Bool = false) { self.user = user; self.text = text; self.interject = interject }
    }

    struct Result: Equatable {
        /// 卡片栏里的卡（replay：最后一轮的；collect：每一轮还在的），按卡片栏的先后：没拍的决策卡（叠成一摞的那几张排在单独的后面、摞里确认类在前），再是结果卡；
        /// 撤回的、过时的、结束了的、关掉了的结果卡、拍过板的决策卡（「用过的」）不在里面
        var cards: [AICard] = []
        /// 这些卡的状态（按卡片 id；什么都没做过的不在里面）
        var records: [String: AICardStateRecord] = [:]
        /// 这些卡在记录里是第几轮的（AICardSet.storing 写回时用）
        var rounds: [String: Int] = [:]
    }

    /// 一轮里和卡片有关的那几样（外壳 AgentShellRound 的子集）
    final class Round {
        var order: [String] = []
        var carried: [String] = []
        var cards: [String: AICard] = [:]
        var states: [String: AICardState] = [:]
        var alias: [String: String] = [:]
        /// 这一轮回答里落了卡的先后（一次回复最多 1 张画布按它算；重放时一轮只有一段回答）
        var segment: [String] = []
        var allIDs: [String] { order + carried }
        func resolve(_ id: String) -> String {
            var cur = id, n = 0
            while let next = alias[cur], next != cur, n < 8 { cur = next; n += 1 }
            return cur
        }
    }

    /// 你打字开的一轮最多带几张过去（点卡片按钮另开的、Agent 自己开的一轮全部带过去，见 carryPick）
    static let carryMax = 8

    /// 拍过板了（再报同 id 要出更正卡、撤回只标过时）：过时的、按过会执行的按钮的（含在办、用完）、一摞里待发的
    static func acted(_ st: AICardState) -> Bool { st.stale || st.isActed || st.deckPending != nil }

    /// 还在卡片栏里（没撤回、没过时、没关掉、没结束）
    static func isLive(_ st: AICardState) -> Bool { st.dropped == nil && !st.stale && !st.ignored && !st.ended }

    /// 更正卡的 id：id-fix，已经有了就 id-fix2、id-fix3……
    static func fixID(_ id: String, taken: (String) -> Bool) -> String {
        var fix = id + "-fix", n = 1
        while taken(fix) { n += 1; fix = id + "-fix\(n)" }
        return fix
    }

    /// 带到下一轮的卡（ids：上一轮的卡，已经去掉了权限确认卡和一摞里「处理过」的那几行）：还在栏里的结果卡（关掉了的不带）、
    /// 还没拍的决策卡（正在办的也带：新一轮里照样看得见它在转圈），决策卡优先。
    /// all = 这一轮不是你打字开的（卡片上点按钮另开的、Agent 自己开的，notSaidByUser）：没换话题，全部带过去 —— 以前一律最多 8 张，
    /// 卡多的日报点一下「采用」，排在最后的「记忆的改动」「这一轮整理」就掉进了「往前 N 轮」。你打字开的照旧最多 carryMax 张，
    /// 留下的几张卡片栏里写「还有 N 张留在上一轮」、点了拿回来（leftBehind / backInto）
    static func carryPick(_ ids: [String], all: Bool = false, card: (String) -> AICard?, state: (String) -> AICardState?) -> [String] {
        var decisions: [String] = [], results: [String] = []
        for id in ids {
            guard let c = card(id), let st = state(id), st.dropped == nil, !st.stale, !st.ended else { continue }
            if c.isDecision { if st.usedAt == nil || !st.busy.isEmpty { decisions.append(id) } } else if !st.ignored { results.append(id) }
        }
        let picked = decisions + results
        return all ? picked : Array(picked.prefix(carryMax))
    }

    /// 你打字开的一轮没带过来的几张（上一轮还能带的、这一轮里没有的；先后同 carryPick）：卡片栏写「还有 N 张留在上一轮」，点了拿回来。
    /// ids：上一轮的卡（去掉权限确认卡和「处理过」的那几行，同 carryPick）；has：这一轮里有没有这张
    static func leftBehind(_ ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?, has: (String) -> Bool) -> [String] {
        carryPick(ids, all: true, card: card, state: state).filter { !has($0) }
    }

    /// 开第 index 轮时要拿回来的卡（AICardState.broughtBack 记着这一轮）：更早的轮里、这一轮还没有的，同一张取最近那轮的；
    /// 决策卡在前，再按所在的轮（早的在前）、在那一轮里的先后 —— 都是从上一轮拿回来的（卡片栏那一行）时，和点「拿回来」时 leftBehind
    /// 给的先后一样。拿回来的不看还能不能带：当时就在这一轮里（和带过来的一样，之后用过、关掉了也留在这一轮）。
    /// rounds：从第 0 轮起，每轮的卡片 id（allIDs）和按 id 取卡、取状态
    static func backInto(_ index: Int, rounds: [(ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?)],
                         has: (String) -> Bool) -> [(id: String, card: AICard, state: AICardState)] {
        typealias Hit = (id: String, card: AICard, state: AICardState, round: Int, pos: Int)
        var seen: Set<String> = [], hits: [Hit] = []
        for (ri, r) in rounds.enumerated().reversed() {
            for (pos, id) in r.ids.enumerated() where !seen.contains(id) {
                guard let c = r.card(id), let st = r.state(id) else { continue }
                seen.insert(id)
                if st.broughtBack.contains(index), !has(id) { hits.append((id, c, st, ri, pos)) }
            }
        }
        let sorted = hits.sorted { ($0.round, $0.pos) < ($1.round, $1.pos) }
        return (sorted.filter { $0.card.isDecision } + sorted.filter { !$0.card.isDecision }).map { (id: $0.id, card: $0.card, state: $0.state) }
    }

    /// 能叠进一摞的（外壳 deckEligible 去掉只在眼前才有的几条）
    static func deckEligible(_ c: AICard, _ st: AICardState) -> Bool {
        guard c.isDecision, !st.ignored, !st.talked, st.usedAt == nil, st.dropped == nil, !st.stale, !st.removed,
              st.failed == nil, st.retryNote == nil else { return false }
        for k in st.busy.union(st.done) { if let a = c.action(for: k), c.usesUp(k, a) { return false } }
        return true
    }

    /// 重放到第 round 轮、id 这张卡又被报了一版（不是原样），重放出来它还没拍过板 —— 你在卡上点的按钮记在卡片状态里，要到进下一轮之前才放回去，
    /// 一轮进行中点了按钮、Agent 回报又更新了这张卡的，当时在对话卡片里是「拍过板 → 旧的过时、追加更正卡」。问记录当时是不是这样，
    /// 是就返回更正卡的 id（nil = 不是，照常原地换）。外壳从记录重新打开（AgentCard.replay）和这里的 rounds 都调它：
    /// - 新记录记着这张卡「被哪张更正卡顶掉、那时落过几次 put」（AICardStateRecord.fixedBy / fixedAfter）：重放到同一次 put 才出，id 照记的（被占了照常取下一个）
    /// - 旧记录没记这两样：这张卡最后是拍过板（按过、用过）、过时了、又不是撤回标的过时（没有 staleNote），记录里也没有哪张卡写着
    ///   replaces 它（replaced：那样过时是 Agent 自己顶掉的）→ 当成这一版到的时候已经拍过板（关掉前看到的就是更正卡）
    static func recordedFix(_ rec: AICardStateRecord?, id: String, puts: Int, replaced: Bool, taken: (String) -> Bool) -> String? {
        guard let rec else { return nil }
        if let fix = rec.fixedBy {
            guard (rec.fixedAfter ?? 0) == puts else { return nil }
            return taken(fix) ? fixID(id, taken: taken) : fix
        }
        guard rec.fixedAfter == nil, rec.stale == true, rec.staleNote == nil, !replaced else { return nil }
        let acted = rec.done?.isEmpty == false || rec.pickedOption != nil || rec.usedAt != nil || rec.links?.values.contains { $0.kind != .failed } == true
        return acted ? fixID(id, taken: taken) : nil
    }

    /// 卡片上点按钮另开的那一轮的问题（外壳 AgentCardShell.actionLabel 用它；记进对话记录也是这一句）
    static func actionLabel(card: String, action: String) -> String {
        card.isEmpty ? "在卡片上点了「\(action)」" : "在卡片「\(card)」上点了「\(action)」"
    }

    /// 记录里这句「用户的话」其实不是用户开口说的：卡片上点按钮另开的一轮（actionLabel）、Agent 自己开的一轮
    /// （后台的东西跑完了，AskPrompt.autonomousQuestion）、自动任务接进同一份对话的一轮（UnattendedRun.roundQuestion）、
    /// 自动任务发回建它的那份对话的一轮 / 插话（UnattendedRun.originEvent）。外壳当时开这一轮不算「你直接说了话」—— 眼前看过没拍的决策卡不因此变成不再催
    /// （markTalked）—— 重放时照样不算，不然重新打开 / 设置页里那几张会少算等你拍板的
    static func notSaidByUser(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("在卡片"), t.contains("上点了「"), t.hasSuffix("」") { return true }
        if t.hasPrefix("后台的「"), t.hasSuffix("跑完了") || t.hasSuffix("被停掉了") || t.contains("」没跑成") { return true }
        // 自动任务接进同一份对话的一轮（UnattendedRun.roundQuestion）
        if t.hasPrefix("自动任务又跑了一次") { return true }
        // 自动任务发回建它的那份对话的一轮 / 插话（UnattendedRun.originEvent）
        if t.hasPrefix("自动任务有新情况：") || t.hasPrefix("自动任务到点了：") { return true }
        return t.hasPrefix("后台任务有结果了")
    }

    /// 记录里被别的卡写着 replaces 的那几个 id（Agent 自己顶掉的：旧记录推更正卡时不算，见 recordedFix）。
    /// 先按字面找「replaces」，没有就不解析
    static func replacedIDs(_ texts: [String]) -> Set<String> {
        var out: Set<String> = []
        for t in texts where t.contains("\"replaces\"") {
            for op in AICardStream().finish(t).ops { if case .put(let c) = op, let r = c.replaces { out.insert(r) } }
        }
        return out
    }

    /// 原文里写完了的 ```tapkite 块（整块原样，含围栏）
    static func tapkiteBlocks(in raw: String) -> [String] {
        var out: [String] = [], cur: [Substring]?
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if var c = cur {
                c.append(line)
                if t == "```" { out.append(c.joined(separator: "\n")); cur = nil } else { cur = c }
            } else if CardScan.startsCard(line) {
                cur = [line]
            }
        }
        return out
    }

    /// 插话后面那段回答，放回同一轮时只要新的部分。记录里每段回答存的是「这一轮到那时为止全部的 tapkite 块」（外壳 restorableReply 是累计的），
    /// 插话前那一段已经放过一遍：前面和上一段一样的那几块去掉，只留正文和后来多出来的块 —— 不然同一轮里一块放好几遍，
    /// 再存的时候又按段累计一次，记录越存越大
    static func increment(_ raw: String, after previous: String) -> String {
        let old = tapkiteBlocks(in: previous), cur = tapkiteBlocks(in: raw)
        var n = 0
        while n < old.count, n < cur.count, old[n] == cur[n] { n += 1 }
        guard n > 0 else { return raw }
        var prose = raw
        for b in cur { if let r = prose.range(of: b) { prose.removeSubrange(r) } }
        return ([prose.trimmingCharacters(in: .whitespacesAndNewlines)] + cur.dropFirst(n)).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 从对话记录里还原的轮次（外壳重放完的样子），给要看「往前 N 轮」的地方用；一般用 replay
    static func rounds(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date) -> [Round] {
        var rounds = [Round()]          // 卡片打开时就有第 0 轮（首问）
        let stream = AICardStream()
        var first = true
        let replaced = replacedIDs(turns.filter { !$0.user }.map(\.text))
        // 一轮里拍过板后又被更新的卡：问记录当时有没有出更正卡
        let fix: (Int, String, AICardState, Round) -> String? = { i, id, st, r in
            recordedFix(records["\(i)/\(id)"], id: id, puts: st.puts, replaced: replaced.contains(id), taken: { r.cards[$0] != nil })
        }
        // 带过来的卡每轮各记一份、本来是同一个状态，记得一样；万一不一样（手改过的记录），按轮次从前往后放、后面的轮算数，结果不随字典的顺序变
        let keyed: [(round: Int, id: String, rec: AICardStateRecord)] = records.compactMap { key, rec in
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]) else { return nil }
            return (i, String(parts[1]), rec)
        }.sorted { ($0.round, $0.id) < ($1.round, $1.id) }
        func restore() {
            for k in keyed where rounds.indices.contains(k.round) {
                if let st = rounds[k.round].states[k.id] { k.rec.apply(to: st) }
            }
            for r in rounds { for st in r.states.values { _ = st.markSeen(); st.arrivedLive = false } }
        }
        // 这一轮里上一段回答的原文、下一段是不是接在插话后面（接在插话后面的只放新的部分，见 increment）
        var lastReply: String?, afterInterject = false
        for t in turns {
            if t.user {
                // 首问打开卡片时已放好；之后每句先放回做过的事，再开新一轮（空的一句不开）
                if first { first = false; continue }
                restore()
                guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let prev = rounds.last else { continue }
                // 插话：还是同一轮（卡片都在、不挑 8 张），只是你开口说了话；后面那段回答从头累计（外壳 interject → startSegment）
                if t.interject {
                    AICardMerge.markTalked(prev)
                    stream.reset()
                    afterInterject = true
                    continue
                }
                lastReply = nil
                afterInterject = false
                // 点按钮另开的、Agent 自己开的一轮不算你开口说了话，卡也全部带过去（没换话题）
                let notSaid = notSaidByUser(t.text)
                if !notSaid { AICardMerge.markTalked(prev) }
                let r = Round()
                r.carried = carryPick(prev.allIDs, all: notSaid, card: { prev.cards[$0] }, state: { prev.states[$0] })
                for id in r.carried { r.cards[id] = prev.cards[id]; r.states[id] = prev.states[id] }
                // 你后来拿回到这一轮的（「还有 N 张留在上一轮 · 拿回来」）
                for b in backInto(rounds.count, rounds: rounds.map { x in (x.allIDs, { x.cards[$0] }, { x.states[$0] }) }, has: { r.cards[$0] != nil }) {
                    r.carried.append(b.id); r.cards[b.id] = b.card; r.states[b.id] = b.state
                }
                rounds.append(r)
                stream.reset()
                continue
            }
            let i = rounds.count - 1
            let text = afterInterject ? lastReply.map { increment(t.text, after: $0) } ?? t.text : t.text
            lastReply = t.text
            afterInterject = false
            AICardMerge.apply(stream.feed(text).ops, rounds: rounds, now: now) { id, st, r in fix(i, id, st, r) }
        }
        restore()
        return rounds
    }

    /// 重放一份记录（turns 按记录的先后；states：记录里的卡片状态，键「第几轮/卡片 id」），取出最后一轮卡片栏里的那组卡
    static func replay(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date) -> Result {
        let rounds = rounds(turns, states: records, now: now)
        guard let last = rounds.last else { return Result() }
        return pack(last.allIDs, card: { last.cards[$0] }, state: { last.states[$0] }, round: { _ in rounds.count - 1 })
    }

    /// 一份记录里所有还在的卡（设置页的日报：那份日报固定的家）。对话卡片是「现在在聊什么」，你打字开的一轮最多带 carryMax 张，
    /// 留下的进「往前 N 轮」；设置页没有换话题这回事，在对话里多问两句、回到设置页日报不能少几张。所以不只取最后一轮：
    /// 每一轮出现过的卡都算，同一张取最近出现的那一轮（最新的那版、那时的状态，写回也写那一轮）；排在第一次出现的位置。
    /// 还在栏里的才算（撤回的、过时的、关掉了的、结束了的不算，同 replay），先后照卡片栏的规矩（没拍的决策卡、一摞、再是结果卡）。
    /// 后来被别的卡顶掉的不算：别的卡写着 replaces 它，或者后面某一轮出了同标题的卡（换轮时同标题换掉带过来的那张，外壳也是这么认的）
    static func collect(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date) -> Result {
        let rounds = rounds(turns, states: records, now: now)
        var order: [String] = [], home: [String: Int] = [:]
        for (i, r) in rounds.enumerated() {
            for id in r.allIDs where r.cards[id] != nil {
                if home[id] == nil { order.append(id) }
                home[id] = i
            }
        }
        func card(_ id: String) -> AICard? { home[id].flatMap { rounds[$0].cards[id] } }
        // 现在这一版是第几轮到的：带过来的和上一轮是同一个状态，往前找到最早那轮（换轮后同 id 又报了一张新的，从那一轮算）
        var born: [String: Int] = [:]
        for id in order {
            guard let h = home[id], let st = rounds[h].states[id] else { continue }
            var b = h
            while b > 0, rounds[b - 1].states[id] === st { b -= 1 }
            born[id] = b
        }
        // 顶掉它的那张要在它最后出现之后才到（同一轮里顶掉的本来就过时了；同一轮里本来就同标题的两张、一张带过去一张留下，不算顶掉）
        func supersedes(_ o: String, _ id: String) -> Bool { o != id && (born[o] ?? 0) > (home[id] ?? 0) }
        let kept = order.filter { id in
            guard let c = card(id) else { return false }
            if order.contains(where: { o in supersedes(o, id) && card(o)?.replaces == id }) { return false }
            guard !c.title.isEmpty else { return true }
            return !order.contains { o in supersedes(o, id) && card(o)?.title == c.title }
        }
        return pack(kept, card: card, state: { id in home[id].flatMap { rounds[$0].states[id] } }, round: { home[$0] ?? 0 })
    }

    /// 一组卡按卡片栏的规矩排好、带上状态和轮次：还在栏里的；没拍的决策卡（叠成一摞的那几张排在单独的后面），再是结果卡
    private static func pack(_ ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?, round: (String) -> Int) -> Result {
        let live = ids.filter { id in card(id) != nil && state(id).map(isLive) == true }
        let undecided = live.filter { card($0)?.isDecision == true && state($0)?.usedAt == nil }
        // 要你拍板的有 2 张以上能叠：叠成一摞排在单独的后面，确认类在前（重新打开时一摞是从头排的）
        let elig = ids.filter { id in card(id).flatMap { c in state(id).map { deckEligible(c, $0) } } == true }
        var deck: [String] = []
        if elig.count >= 2 {
            deck = elig.filter { card($0)?.type == .confirm } + elig.filter { card($0)?.type != .confirm }
        }
        let shown = undecided.filter { !deck.contains($0) } + deck + live.filter { card($0)?.isDecision == false }
        var out = Result()
        for id in shown {
            guard let c = card(id), let st = state(id) else { continue }
            out.cards.append(c)
            let rec = AICardStateRecord(st)
            if !rec.isEmpty { out.records[id] = rec }
            out.rounds[id] = round(id)
        }
        return out
    }

    /// 记录里这张卡最近在哪一轮（Agent 说的 id 按最后一轮的别名换成更正卡）：设置页按了交回 Agent 的按钮、对话没开着、按记录重开之前先查
    /// 这张卡还能不能点。不在最后一轮（你打字开的一轮没带过来）也找得到：交出去时外壳把它拿回到眼前这一轮（AgentCardShell.bringBack）
    static func latest(_ id: String, in rounds: [Round]) -> (id: String, card: AICard, state: AICardState)? {
        guard let last = rounds.last else { return nil }
        let rid = last.cards[id] != nil ? id : last.resolve(id)
        guard let r = rounds.last(where: { $0.cards[rid] != nil }), let c = r.cards[rid], let st = r.states[rid] else { return nil }
        return (rid, c, st)
    }
}
