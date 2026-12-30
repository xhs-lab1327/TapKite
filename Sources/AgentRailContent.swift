import Cocoa

/// 卡片栏这一刻摆什么（以前那种排法：摊开 / 一行行 / 摞起 / 两列，应用里走不到，离屏测试还在用）
final class AgentRailContent {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 卡片栏这一刻的样子：等你确认的 → 决策卡（这一轮的，再是带过来的）→ 结果卡（同上）→ 用过的；
    /// 结果卡摊开 / 一行行 / 摞起 / 两列，栏头（≥ 3 张时）
    func railModel() -> AgentRailModel {
        let r = shell.current
        let now = Date()
        let carried = Set(r.carried)
        // 点了按钮、交回 Agent 还在办的（busy）：留在原处转圈，不进「用过的」—— 进去就打绿勾、写「办好了」那行字，和「处理中…」对不上；回报了才进
        func used(_ st: AICardState) -> Bool { st.busy.isEmpty && (st.usedAt.map { now.timeIntervalSince($0) >= M.usedDelay } ?? false) }
        func entry(_ id: String, mode: AICardView.Mode) -> AgentRailEntry? {
            guard let c = r.cards[id], let st = r.states[id] else { return nil }
            shell.opener.checkMissing(c, st)
            return AgentRailEntry(id: id, card: c, state: st, mode: mode, previousRound: carried.contains(id),
                                  unseen: mode != .readOnly && st.isUnseen)
        }
        var m = AgentRailModel()
        var usedIDs: [String] = []
        for id in r.permIDs {
            guard let st = r.states[id] else { continue }
            if used(st) { usedIDs.append(id) } else if let e = entry(id, mode: st.collapsed ? .collapsed : .full) { m.top.append(e) }
        }
        let ids = r.allIDs
        let live = ids.filter { r.states[$0].map(AICardReplay.isLive) == true }
        // 单独排着、还没拍的决策卡：标题那行一个小「忽略」（一摞只剩一张、照常展开时也有）
        func ignorable(_ e: AgentRailEntry) -> AgentRailEntry {
            var e = e
            e.ignorable = e.card.isDecision && !r.permIDs.contains(e.id) && e.state.usedAt == nil && e.state.busy.isEmpty && e.state.deckPending == nil
            return e
        }
        // 一摞：要你拍板的 ≥ 2 张叠起来（权限确认卡不进、单独在最上面）；拍过板的在「处理过」里，不再当卡片排
        shell.deck.updateDeckOn(r)
        let deckIDs = r.deckOn ? shell.deck.syncDeck(r) : []
        let rowIDs = Set(r.deckRows.map(\.id))
        for id in live where r.cards[id]?.isDecision == true && !used(r.states[id]!) && !deckIDs.contains(id) && !rowIDs.contains(id) {
            if let e = entry(id, mode: r.states[id]!.collapsed ? .collapsed : .full) { m.top.append(ignorable(e)) }
        }
        if deckIDs.count >= 2 {
            let top = r.states[deckIDs[0]]
            m.deck = AgentRailModel.Deck(cards: deckIDs.compactMap { entry($0, mode: r.deckSpread && r.states[$0]?.collapsed == true ? .collapsed : .full) },
                                         index: r.deckRows.count + 1,
                                         total: r.deckRows.count + deckIDs.count, spread: r.deckSpread, later: top?.deferred ?? false,
                                         canDefer: top?.deckPending == nil && top?.busy.isEmpty == true,
                                         canIgnore: top?.deckPending == nil && top?.busy.isEmpty == true && top?.usedAt == nil)
        } else if let only = deckIDs.first, let e = entry(only, mode: r.states[only]!.collapsed ? .collapsed : .full) {
            m.top.append(ignorable(e))       // 只剩一张：照常展开（点了照样先待发、和同一批一起交出去）；小「忽略」照样有
        }
        if !r.deckRows.isEmpty { m.processed = processedModel(r, remaining: deckIDs.count) }
        m.notes = shell.noteBook.railNotes
        if let o = r.openRow, r.deckRows.contains(where: { $0.id == o && $0.phase != .pending }) { m.openRow = entry(o, mode: .readOnly) }
        let resultIDs = live.filter { r.cards[$0]?.isDecision == false }
        let mode = railMode(r, results: resultIDs.count)
        for id in resultIDs {
            guard let st = r.states[id] else { continue }
            let col = mode == .rows ? !st.expanded : st.collapsed
            if var e = entry(id, mode: mode == .pile ? .full : col ? .collapsed : .full) {
                e.ignorable = st.busy.isEmpty      // 结果卡：标题那行一个小「关掉」
                m.results.append(e)
            }
            if st.isUnseen { m.unseen.insert(id) }
        }
        if mode == .pile && !m.results.isEmpty {
            // 最上面那张：上次翻到的；没有就挑第一张有更新没看的，再没有就第一张
            var i = m.results.firstIndex { $0.id == r.pileTop } ?? -1
            if i < 0 { i = m.results.firstIndex { m.unseen.contains($0.id) } ?? 0; r.pileTop = m.results[i].id }
            m.layout = .pile(top: i)
        } else if mode == .list && m.results.count >= spreadMin && !shell.isDocked && AgentRail.twoRoom(visible: shell.visibleFrame, column: shell.sizer.columnWidth) {
            m.layout = .two      // 右上角展开时不分两列
        }
        // 你打字开的这一轮没带过来的几张：写明还有几张、哪几张，点了拿回来（不让卡片数悄悄变少）
        let left = shell.flow.leftBehindIDs
        if !left.isEmpty {
            m.leftBehind = AgentRailModel.LeftBehind(count: left.count, titles: left.compactMap { id in shell.rounds.last(where: { $0.cards[id] != nil })?.cards[id]?.title })
        }
        let deckCount = m.deck?.cards.count ?? 0
        if m.top.count + deckCount + m.results.count >= 3 {
            // 一摞里能按的都按完了、正要走的那张不算「等你」
            let deckWaiting = m.deck?.cards.filter { $0.state.usedAt == nil }.count ?? 0
            let waiting = m.top.filter { $0.state.usedAt == nil && $0.state.busy.isEmpty && $0.state.failed == nil }.count + deckWaiting
            m.header = AgentRailModel.Header(count: m.top.count + deckCount + m.results.count, waiting: waiting, mode: mode)
        }
        for id in ids where !rowIDs.contains(id) {    // 一摞里拍过板的在「处理过」里，不进「用过的」
            guard let c = r.cards[id], let st = r.states[id], !st.removed else { continue }   // 没看过就撤回的：直接拿掉
            if (c.isDecision && used(st)) || st.dropped != nil || st.stale || st.ignored || st.ended { usedIDs.append(id) }
        }
        // 用过的按用完的先后排（撤回了 / 过时了的按到达顺序跟在后面）
        usedIDs.sort { a, b in
            let ta = r.states[a]?.usedAt ?? .distantFuture, tb = r.states[b]?.usedAt ?? .distantFuture
            return ta < tb
        }
        m.used = usedIDs.compactMap { id in
            guard let c = r.cards[id], let st = r.states[id] else { return nil }
            return AIUsedItem(card: c, state: st)
        }
        // 点开看原卡：只读；忽略了的只是收起来，点开照样能按（按了就不算忽略了，见 cardAction）
        if let o = r.openUsed, usedIDs.contains(o), let ost = r.states[o], ost.dropped == nil {
            m.openUsed = entry(o, mode: ost.ignored && !ost.stale ? .full : .readOnly)
            // 关掉了的结果卡、忽略了的决策卡点开：标题那行一个「放回去」（不小心点了忽略 / 关掉，能反悔）
            if ost.ignored, !ost.stale, !ost.ended, ost.busy.isEmpty { m.openUsed?.ignorable = true }
        }
        // 精简卡：只开一张（要你拍板的优先），没有栏头、用过的、底边那条
        // （自己展开的卡以前只开一张；现在和完整卡一样全摆出来）
        // 底边那条：新到的 / 看过的卡在看不见的地方更新了
        let ns = self.shell.live.notices.filter { n in r.states[n.id].map { $0.dropped == nil && !$0.stale } ?? false }
        if let first = ns.first, let last = ns.last {
            let up = shell.rail.shown(first.id)?.above ?? shell.rail.pileTopID.flatMap { shell.rail.shown($0)?.above } ?? false
            m.notice = AgentRailModel.Notice(text: ns.allSatisfy(\.update) ? "更新了 \(ns.count) 张" : "新到 \(ns.count) 条", line: last.line, up: up)
        }
        return m
    }

    /// 「处理过 N 件」：每件一行（待发 / 在做 / 等着重试 / 办好了 / 没成功），上面一行右边写还剩几件、几件没成功
    private func processedModel(_ r: AgentShellRound, remaining: Int) -> AgentProcessedModel {
        func line(_ row: AgentDeckRow, _ st: AICardState?) -> String {
            switch row.phase {
            case .pending: return row.action.title + " · 待发"
            case .sending: return row.note ?? (row.action.busy ?? "处理中…")
            case .retrying: return row.note ?? "等着自动重试"
            case .done: return row.note ?? st?.statusLine ?? row.action.done ?? row.action.title
            case .failed:
                let n = shell.handoffs.values.first { $0.inDeck && $0.cardId == row.id && $0.key == row.key }?.tries ?? 0
                return (st?.failed ?? "没成功") + (n > 0 ? " · 自动重试了 \(n) 次" : "")
            }
        }
        let rows = r.deckRows.map { row -> AgentProcessedModel.Row in
            let t = r.cards[row.id]?.title ?? ""
            return .init(id: row.id, title: t.isEmpty ? "一张卡" : t, line: line(row, r.states[row.id]), phase: row.phase, open: r.openRow == row.id)
        }
        var p = AgentProcessedModel(rows: rows)
        let bg = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        let failed = r.deckRows.filter { $0.phase == .failed }.count
        let pending = r.deckRows.contains { $0.phase == .pending }
        p.background = remaining > 0 ? bg : 0
        if remaining > 0 { p.right = "还剩 \(remaining) 件" }
        else if failed > 0 { p.right = "\(failed) 件没成功"; p.rightTone = .amber }
        else if pending { p.right = nil }
        else if bg > 0 { p.right = "拍板完了 · 后台还在做 \(bg) 件"; p.rightTone = .purple }
        else { p.right = "都处理完了"; p.rightTone = .green }
        if pending, let b = shell.deck.batch { p.due = b.due; p.window = b.window }
        return p
    }

    /// 结果卡怎么排：这一轮手动选过的为准（摞起至少要 2 张）；没选过：结果卡到设置里的张数（0 = 从不）就摞起
    func railMode(_ r: AgentShellRound, results n: Int) -> AgentRailModel.Mode {
        if let rm = r.railMode { return rm == .pile && n < 2 ? .list : rm }
        let t = Settings.shared.aiCardPileThreshold
        return t > 0 && n >= max(2, t) ? .pile : .list
    }

    /// 摊开时结果卡到几张往里扩成两列（照稿里 pileN || 3；至少 2 张）
    private var spreadMin: Int {
        let t = Settings.shared.aiCardPileThreshold
        return t > 0 ? max(2, t) : 3
    }
}
