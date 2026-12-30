import Cocoa

/// 要不要找你：还没拍的板、没成功的交回、看没看过；胶囊下面那行字（怎么写在 AgentShelfStatusRules）
final class AgentAttention {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 「后台还在跑 2 件：上传数据集 等」
    var backgroundLine: String? {
        guard let first = shell.backgroundTasks.first else { return nil }
        let name = first.count > 24 ? String(first.prefix(24)) + "…" : first
        return "后台还在跑 \(shell.backgroundTasks.count) 件：\(name)" + (shell.backgroundTasks.count > 1 ? " 等" : "")
    }

    /// 还没拍板的决策卡的状态（这一轮的 + 带过来的；一摞里的也算；权限确认卡另算）
    private var undecidedStates: [AICardState] {
        let r = shell.current
        return r.allIDs.compactMap { id in
            guard let c = r.cards[id], let st = r.states[id], c.isDecision else { return nil }
            let open = st.usedAt == nil && !st.isDecided && st.busy.isEmpty && st.dropped == nil && !st.stale && st.deckPending == nil && st.failed == nil
                && !st.talked
            return open ? st : nil
        }
    }

    /// 还没拍的板
    var undecidedCount: Int { undecidedStates.count }

    /// 交回 Agent 的、自动重试也没成功的
    var failedCount: Int { shell.handoff.failed.count }

    /// 你点开这段对话以后才有的（没拍的板、没成功的交回）：收着时只有这些让右上角闪琥珀；点开看过的还在、只是不再催
    private var newUndecidedCount: Int { undecidedStates.filter { !$0.acknowledged }.count }
    private var newFailedCount: Int { shell.handoff.failed.filter { !$0.acknowledged }.count }

    /// 点开了这段对话：眼前没拍的板、没成功的交回都算你看过了，收起来以后不再为它们闪琥珀（换了新版 / 又没成功会重新算）。
    /// 等你确认的权限不算：Agent 卡在那儿等你，照样一直催
    func acknowledgeOutstanding() {
        var n = 0
        for st in undecidedStates where !st.acknowledged { st.ackVersion = st.version; n += 1 }
        let failed = shell.handoff.failed.filter { !$0.acknowledged }.map(\.target)
        shell.handoff.send(.acknowledged(targets: failed))
        n += failed.count
        guard n > 0 else { return }
        Log.info("AI 卡片：点开看过了，\(n) 件没拍板 / 没成功的收起来以后不再闪琥珀")
        shell.notifyStateChanged()
        shell.scheduleFlush()     // 对话记录里也记上（重新打开、重启放回后不再闪）
    }

    /// 要你动手（右上角闪琥珀、收着时自己展开）：等你确认的权限，你点开以后才有的没拍的板、没成功的交回
    var needsYou: Bool { !shell.permissions.pending.isEmpty || newUndecidedCount > 0 || newFailedCount > 0 }

    /// 还有没办完的（点别处 / 开新对话时不关，收到右上角；不归档）：看过没拍的板、没成功的交回也算
    var hasOutstanding: Bool {
        shell.isWorking || !shell.permissions.pending.isEmpty || undecidedCount > 0 || failedCount > 0 || shell.current.deckRows.contains { $0.phase == .pending }
    }

    /// 要找你：要你动手的，或者做完了你还没看
    var wantsAttention: Bool { needsYou || (!shell.isWorking && !shell.seen) }

    /// 有你没看过的（不变淡、不归档）：做完了还没看，或者边做边报里有没看过的卡
    var hasUnseen: Bool { !shell.seen || shell.current.cardStates.contains { $0.1.isUnseen } }

    /// 胶囊下面那行字（实时的这一步）和右边的小记号（照稿里 capStatus / capInd）
    func shelfStatus() -> AgentShelfStatus {
        let r = shell.current
        var f = AgentShelfStatusFacts(running: shell.output.running, stopped: r.stopped, background: backgroundLine, seen: shell.seen)
        if !shell.output.running, let h = shell.handoff.busy(in: r) { f.handingOff = h.action.busy ?? (h.action.title + "…") }
        if let pid = r.permIDs.first(where: { shell.permissions.pending[$0] != nil }) {
            f.permission = r.cards[pid]?.title ?? ""
            if shell.permissions.pending[pid]?.trial == true, let c = r.cards[pid] { f.trialRunning = !c.actions.contains(where: { $0.kind == .allow }) }
        }
        if !r.cardPlan.isEmpty { let (n, k, _, _) = shell.processContent.planCounts(r); f.plan = (n, k) }
        f.step = shell.process.currentTitle
        f.failed = failedCount
        f.newFailed = newFailedCount
        f.undecided = undecidedCount
        f.newUndecided = newUndecidedCount
        f.inBackground = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        f.queued = shell.deck.batch?.rows.count
        f.busyCards = r.hasBusyCards
        f.failedRound = !r.errors.isEmpty
        f.unseen = r.cardStates.contains { $0.1.isUnseen }
        return AgentShelfStatusRules.status(f)
    }
}
