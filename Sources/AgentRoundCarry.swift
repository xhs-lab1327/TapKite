import Foundation

/// 换轮时哪些卡跟过去、哪些留下（只看几轮的记录，不碰外壳）
enum AgentRoundCarry {
    /// 跨轮带卡（照稿里 carryOf / carryIn）：上一轮（含它带过来的）还在栏里的结果卡、还没拍的决策卡（权限确认卡不带），
    /// 决策卡优先；状态是同一个对象。用过的、撤回的、过时的留在原来那轮（「往前 N 轮」里）。
    /// all = 不是你打字开的一轮（卡片上点按钮另开的、Agent 自己开的）：全部带过去；你打字开的最多 8 张，留下的几张卡片栏里写
    /// 「还有 N 张留在上一轮」，点了拿回来（bringBack）。从记录重新打开时，拿回来过的在开这一轮时就带上（AICardReplay.backInto）。
    /// 挑哪几张用 AICardReplay.carryPick：只凭记录取卡（日报、设置页）照同一套规矩重放，两边带过去的一样。
    /// rounds：到上一轮为止的所有轮（新一轮是第 rounds.count 轮）
    static func carry(from rounds: [AgentShellRound], into r: AgentShellRound, all: Bool) {
        guard let prev = rounds.last else { return }
        let keep = AICardReplay.carryPick(carryCandidates(prev), all: all, card: { prev.cards[$0] }, state: { prev.states[$0] })
        for id in keep {
            r.cards[id] = prev.cards[id]
            r.states[id] = prev.states[id]
        }
        r.carried = keep
        for b in AICardReplay.backInto(rounds.count, rounds: rounds.map { x in (x.allIDs, { x.cards[$0] }, { x.states[$0] }) },
                                       has: { r.cards[$0] != nil }) {
            r.cards[b.id] = b.card
            r.states[b.id] = b.state
            r.carried.append(b.id)
        }
        // 一摞：还没办完的「处理过」那几行跟过来（待发的照常计时、在办的照常等回报）；办好了的留在上一轮。
        // 一摞还在的话照样叠着、顺序照旧
        let unfinished = prev.deckRows.filter { $0.phase != .done }
        for row in unfinished where r.cards[row.id] == nil {
            r.cards[row.id] = prev.cards[row.id]
            r.states[row.id] = prev.states[row.id]
            r.rowCarried.append(row.id)
        }
        r.deckRows = unfinished
        r.deckQueue = prev.deckQueue.filter { keep.contains($0) }
        r.deckOn = prev.deckOn && (!r.deckQueue.isEmpty || !unfinished.isEmpty)
        // 眼前的排法也跟过来：手动选过的排法、摞起时翻到的那张、一摞摊开着没有。没在跑时点了卡片上交回 Agent 的按钮会马上另开一轮，
        // 以前这几样留在上一轮，新一轮的摞起回到第一张——翻到第 7 张点了「采用」，卡片一下跳回第 1 张。这一轮新到的结果卡照旧放到最上面（liveArrived）
        r.railMode = prev.railMode
        if let top = prev.pileTop, keep.contains(top) { r.pileTop = top }
        r.deckSpread = prev.deckSpread && r.deckOn && r.deckQueue.count >= 2
    }

    /// 上一轮里能带过去的那些（去掉权限确认卡和一摞里「处理过」的那几行，它们另外跟过来）
    static func carryCandidates(_ prev: AgentShellRound) -> [String] {
        let rowIDs = Set(prev.deckRows.map(\.id))
        return prev.allIDs.filter { !prev.permIDs.contains($0) && !rowIDs.contains($0) }
    }

    /// 最近那次你打字开的一轮没带过来的几张，眼前这一轮里还没有的。之后点卡片按钮另开的、Agent 自己开的几轮全部带过去，
    /// 留下的那几张照样算（不然点一下「采用」，「还有 4 张留在上一轮」那一行就没了，那几张再也找不回来）
    static func leftBehind(_ rounds: [AgentShellRound]) -> [String] {
        guard let r = rounds.last else { return [] }
        var j = rounds.count - 1
        while j > 0, AICardReplay.notSaidByUser(rounds[j].question) { j -= 1 }
        guard j >= 1 else { return [] }
        let prev = rounds[j - 1]
        return AICardReplay.leftBehind(carryCandidates(prev), card: { prev.cards[$0] }, state: { prev.states[$0] }, has: { r.cards[$0] != nil })
    }
}
