import Cocoa

/// 一摞（以前那种排法，应用里走不到，离屏测试还在用；照稿里 deckRun / deckUndo / deckFlush / deckAdvance）：
/// 要你拍板的叠起来一张张拍，拍了先待发、能撤销，到点合成一条交给 Agent
final class AgentDeckController {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 一摞里待发的一批：5 秒撤销期，再拍一件计时重来（从第一件算最多 15 秒）
    var batch: (rows: [AgentDeckRow], first: CFTimeInterval, due: CFTimeInterval, window: TimeInterval)?
    var batchGen = 0

    /// 能进一摞的：决策卡、不是权限确认卡、没用完、没撤回 / 过时、没在「处理过」里、没失败 / 没在重试、没按过会用完它的按钮
    func deckEligible(_ id: String, in r: AgentShellRound) -> Bool {
        guard let c = r.cards[id], let st = r.states[id], c.isDecision, !r.permIDs.contains(id), !st.ignored, !st.talked,
              st.usedAt == nil || spentShowing(st, c, id, in: r),
              st.dropped == nil, !st.stale, !st.removed, st.failed == nil, st.retryNote == nil,
              !r.deckRows.contains(where: { $0.id == id }) else { return false }
        for k in st.busy.union(st.done) { if let a = c.action(for: k), c.usesUp(k, a) { return false } }
        return true
    }

    /// 一摞里能按的都按完了的那张：和拍了板一样先在最上面停一下（0.4 秒）再走，下一张升上来
    private func spentShowing(_ st: AICardState, _ c: AICard, _ id: String, in r: AgentShellRound) -> Bool {
        guard let u = st.usedAt, r.deckQueue.contains(id), st.nothingLeft(on: c) else { return false }
        return Date().timeIntervalSince(u) < M.usedDelay
    }

    /// 这一轮第一次有 2 张以上要你拍板、又不在边做边报（没在跑）时叠成一摞；叠过以后这一轮一直按一摞办
    func updateDeckOn(_ r: AgentShellRound) {
        guard shell.deckEnabled, !shell.folderMode, !r.deckOn, !shell.output.running, r === shell.current else { return }
        let elig = r.allIDs.filter { deckEligible($0, in: r) }
        guard elig.count >= 2 else { return }
        r.deckOn = true
        r.deckQueue = []
        r.deckSpread = false
        Log.info("AI 卡片：要你拍板的有 \(elig.count) 张 → 叠成一摞")
    }

    /// 一摞里现在有哪几张（最上面的在前）：不能进的拿掉，新来的放进去 —— 确认类排在前面（但不顶掉最上面那张），别的放最后
    @discardableResult
    func syncDeck(_ r: AgentShellRound) -> [String] {
        let elig = r.allIDs.filter { deckEligible($0, in: r) }
        r.deckQueue = AgentDeckRules.order(r.deckQueue, eligible: elig, isConfirm: { r.cards[$0]?.type == .confirm })
        if r.deckQueue.count < 2 { r.deckSpread = false }
        return r.deckQueue
    }

    /// 一摞里拍了板：按钮弹一下，这件先待发（撤销期 5 秒，再拍别的计时重来、从第一件算最多 15 秒），0.3 秒后翻到下一张
    func deckAct(_ r: AgentShellRound, _ id: String, key: String, action a: AICardAction) {
        guard let card = r.cards[id], let st = r.states[id] else { return }
        st.deckPending = key
        if let p = AgentCardPresses.optionPair(key) { st.selected = p.option }
        let row = AgentDeckRow(id: id, key: key, action: a, extra: shell.presses.toneExtra(card, st))
        let now = CACurrentMediaTime()
        var b = batch ?? (rows: [], first: now, due: now, window: 0)
        b.rows.append(row)
        (b.due, b.window) = AgentDeckRules.undoWindow(first: b.first, now: now, timing: shell.timing)
        batch = b
        batchGen += 1
        let g = batchGen
        DispatchQueue.main.asyncAfter(deadline: .now() + b.window) { [weak self] in
            guard let self, self.batchGen == g, !self.shell.isClosing else { return }
            self.flushBatch()
        }
        shell.rail.view(for: id)?.bounce(key: key)
        Log.info("AI 卡片：一摞里「\(card.title)」点了「\(a.title)」→ 先放 \(AgentHandoffReducer.secs(b.window)) 秒，能撤销"
                 + (b.rows.count > 1 ? "（和前面 \(b.rows.count - 1) 件并成一批，计时重来）" : ""))
        DispatchQueue.main.asyncAfter(deadline: .now() + shell.timing.flip) { [weak self, weak row] in
            guard let self, let row, !row.shown, row.phase == .pending, st.deckPending == key, !self.shell.isClosing else { return }
            self.deckAdvance(row)
        }
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 翻：拍了板的那张从一摞里拿掉，变成「处理过」里的一行（飞过去），下一张升上来
    func deckAdvance(_ row: AgentDeckRow, refresh: Bool = true) {
        guard let r = shell.rounds.last(where: { $0.states[row.id] != nil }) else { return }
        row.shown = true
        r.deckQueue.removeAll { $0 == row.id }
        if !r.deckRows.contains(where: { $0 === row }) { r.deckRows.append(row) }
        if r.deckQueue.count < 2 { r.deckSpread = false }
        if let next = r.deckQueue.first { shell.live.pendingReveal = next }
        guard refresh else { return }
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 撤销（只在待发的 5 秒里）：这张回到一摞最上面，什么都没发出去；同一批的其余几件照常计时
    func deckUndo(_ id: String) {
        guard var b = batch, let i = b.rows.firstIndex(where: { $0.id == id && $0.phase == .pending }) else { return }
        let row = b.rows.remove(at: i)
        if b.rows.isEmpty { batch = nil; batchGen += 1 } else { batch = b }
        guard let r = shell.rounds.last(where: { $0.states[id] != nil }), let st = r.states[id] else { return }
        st.deckPending = nil
        r.deckRows.removeAll { $0 === row }
        if let k = r.rowCarried.firstIndex(of: id) {
            // 上一轮带过来的那行撤销了：这张当带过来的决策卡回到一摞
            r.rowCarried.remove(at: k)
            r.carried.insert(id, at: 0)
        }
        r.deckQueue.removeAll { $0 == id }
        r.deckQueue.insert(id, at: 0)
        r.deckSpread = false
        if r.openRow == id { r.openRow = nil }
        shell.live.pendingReveal = id
        Log.info("AI 卡片：撤销「\(r.cards[id]?.title ?? id)」→ 回到一摞最上面" + (batch == nil ? "，什么都没发出去" : "，同一批的其余几件照常计时"))
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 稍后：最上面这张放到最后（在办的不动）
    func deckLater() {
        let r = shell.current
        guard r.deckOn, r.deckQueue.count >= 2, let top = r.deckQueue.first, let st = r.states[top],
              st.deckPending == nil, st.busy.isEmpty else { return }
        r.deckQueue.removeFirst()
        r.deckQueue.append(top)
        st.deferred = true
        shell.live.pendingReveal = r.deckQueue.first
        Log.info("AI 卡片：一摞「稍后」→「\(r.cards[top]?.title ?? top)」放到最后")
        shell.flush(animated: true)
    }

    /// 到点：交给 Agent 的合成一条隐藏消息发出去（那几行转圈等回报），本地的 TapKite 直接办（✓）
    private func flushBatch() {
        guard let b = batch else { return }
        batch = nil
        batchGen += 1
        var items: [(card: AICard, key: String, action: AICardAction)] = []
        var extras: [String?] = []
        var sent: [AgentDeckRow] = []
        var local: [String] = []
        for row in b.rows {
            guard let r = shell.rounds.last(where: { $0.states[row.id] != nil }), let card = r.cards[row.id], let st = r.states[row.id] else { continue }
            if !row.shown { deckAdvance(row, refresh: false) }
            st.deckPending = nil
            // 待发期间这张撤回了 / 被更正了：不交出去（那一行写原因）
            if st.dropped != nil || st.stale {
                row.phase = .done
                row.note = (st.dropped.map { "撤回了：" + $0 } ?? "后来有更正") + "，没交出去"
                continue
            }
            if let p = AgentCardPresses.optionPair(row.key) { st.picked = p }
            shell.commands.lastPressed[row.id] = row.key
            if row.action.kind == .agent || row.action.kind == .allow {
                st.busy.insert(row.key)
                row.phase = .sending
                items.append((card, row.key, row.action))
                extras.append(row.extra)
                sent.append(row)
            } else {
                st.done.insert(row.key)
                row.phase = .done
                local.append(row.action.title)
            }
        }
        if !local.isEmpty { Log.info("AI 卡片：到点 → TapKite 本地办掉：\(local.joined(separator: "、"))") }
        if !items.isEmpty {
            if shell.onCardAction != nil {
                for row in sent { shell.handoff.send(.handedOff(cardId: row.id, key: row.key, action: row.action, inDeck: true, at: CACurrentMediaTime())) }
                shell.current.actionDone = nil
                shell.current.actionReply = nil
                Log.info("AI 卡片：到点 → 一条隐藏消息交给 Agent（\(items.count) 件）")
                shell.send(AICardProtocol.batchMessage(items, extras: extras),
                     label: items.count == 1 ? AgentCardShell.actionLabel(items[0].0, items[0].2)
                        : "在卡片上一起拍板了 \(items.count) 件：" + items.map { "「\($0.2.title)」" }.joined(separator: "、"))
            } else {
                for row in sent {
                    row.phase = .failed
                    if let st = shell.rounds.last(where: { $0.states[row.id] != nil })?.states[row.id] {
                        st.busy.remove(row.key)
                        st.failed = "还没连上 Agent"
                        st.failedKey = row.key
                    }
                }
            }
        }
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 改了之前说的话（rewind）：还在撤销期里的那几件不交出去了（都回到没拍的样子）
    func cancelBatch() {
        guard let b = batch else { return }
        batch = nil
        batchGen += 1
        for row in b.rows {
            for r in shell.rounds {
                r.states[row.id]?.deckPending = nil
                r.deckRows.removeAll { $0 === row }
            }
        }
    }

    /// 测试用：待发的那一批什么时候交出去、从第一件拍下算起
    var batchTimes: (first: CFTimeInterval, due: CFTimeInterval, count: Int)? { batch.map { ($0.first, $0.due, $0.rows.count) } }
}
