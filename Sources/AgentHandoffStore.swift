// AgentHandoffStore.swift — 交回 Agent 的事：拿着状态、执行 Effect（见 AgentHandoffState.swift）
import Cocoa

final class AgentHandoffStore {
    private(set) var state = AgentHandoffState()
    private unowned let shell: AgentCardShell
    private var timers: [AgentHandoffEffect.TimerID: Timer] = [:]

    init(_ shell: AgentCardShell) { self.shell = shell }

    deinit { timers.values.forEach { $0.invalidate() } }

    func send(_ action: AgentHandoffAction) {
        for e in AgentHandoffReducer.reduce(&state, action, facts) { run(e) }
    }

    /// 单张卡上点的、交回 Agent 还在办的（最近按的那件）：过程块标题写它按钮上的「发送中…」
    func busy(in r: AgentShellRound) -> AgentHandoff? {
        state.sorted.last { h in
            !h.inDeck && h.phase != .failed && (r.states[h.cardId]?.busy.contains(h.key) ?? false)
        }
    }

    /// 没成功的交回（琥珀「重试」）。你看到以后直接在对话里说了话的不算（talked：不再催，卡上的「重试」还在）
    var failed: [AgentHandoff] {
        state.items.values.filter { $0.phase == .failed && !(find($0.cardId)?.state.talked ?? false) }
    }

    private func find(_ card: String) -> (card: AICard, state: AICardState)? {
        guard let r = shell.rounds.last(where: { $0.states[card] != nil }), let c = r.cards[card], let st = r.states[card] else { return nil }
        return (c, st)
    }

    private var facts: AgentHandoffFacts {
        var f = AgentHandoffFacts(retries: shell.timing.retries, connected: shell.onCardAction != nil, backgroundCount: shell.backgroundTasks.count)
        for id in Set(state.items.values.map(\.cardId)) {
            guard let (c, st) = find(id) else { continue }
            f.cards[id] = AgentHandoffCard(title: c.title, withdrawn: st.dropped != nil || st.stale ? st.dropped ?? st.staleNote ?? "后来有更正" : nil)
        }
        return f
    }

    private func run(_ effect: AgentHandoffEffect) {
        switch effect {
        case .card(let h, let change):
            if let st = find(h.cardId)?.state { apply(change, h, st) }
        case .startTimer(let id, let at):
            timers.removeValue(forKey: id)?.invalidate()
            guard !shell.isClosing else { return }
            let t = Timer(timeInterval: max(0.01, at - CACurrentMediaTime()), repeats: false) { [weak self] _ in self?.fired(id) }
            RunLoop.main.add(t, forMode: .common)
            timers[id] = t
        case .cancelTimer(let id):
            timers.removeValue(forKey: id)?.invalidate()
        case .ask(let items):
            shell.send(AICardProtocol.retryMessage(items.compactMap { h in find(h.cardId).map { ($0.card, h.key, h.action) } }))
        case .refresh:
            shell.notifyStateChanged()
            shell.flush(animated: true)
        case .log(let s):
            Log.info("AI 卡片：" + s)
        }
    }

    private func fired(_ id: AgentHandoffEffect.TimerID) {
        timers[id] = nil
        let shell = shell     // 办的过程中别让外壳先没了
        let now = CACurrentMediaTime()
        switch id {
        case .retry: send(.retryDue(at: now))
        case .progress(let h): send(.progressTimedOut(id: h, idle: !shell.isClosing && !shell.running && shell.backgroundTasks.isEmpty, at: now))
        }
    }

    private func apply(_ change: AgentHandoffEffect.CardChange, _ h: AgentHandoff, _ st: AICardState) {
        let row = h.inDeck ? shell.rounds.reversed().lazy.flatMap(\.deckRows).first { $0.id == h.cardId && $0.key == h.key } : nil
        switch change {
        case .retryLater(let note):
            st.busy.insert(h.key)
            if h.inDeck {
                row?.phase = .retrying
                row?.note = note
            } else {
                st.retryNote = note
                bringBack(st, key: h.key)
            }
        case .gaveUp(let reason, let tries):
            st.busy.remove(h.key)
            st.failed = reason
            st.failedKey = h.key
            st.retryNote = nil
            st.retried = tries
            if h.inDeck { row?.phase = .failed; row?.note = nil } else { bringBack(st, key: h.key) }
        case .asked(let note):
            st.busy.insert(h.key)
            if h.inDeck { row?.phase = .sending; row?.note = note } else { st.retryNote = note }
        case .restarted:
            st.failed = nil
            st.failedKey = nil
            st.retried = 0
            st.retryNote = nil
            st.busy.insert(h.key)
            row?.phase = .sending
            row?.note = nil
        case .progress(let note):
            st.busy.insert(h.key)
            st.failed = nil
            st.failedKey = nil
            st.retried = 0
            st.talked = false
            // 进展那句也记在卡上：一摞里拍过的那件，「处理过」那一行写着新的进展，点开看原卡时卡上也要有这一句（以前只写在那一行上）
            row?.phase = .sending
            row?.note = note
            st.retryNote = note
        case .stopped:
            st.busy.remove(h.key)
            st.retryNote = nil
            if h.inDeck {
                row?.phase = .failed
                st.failed = "停下了"
                st.failedKey = h.key
            }
        case .withdrawn(let why):
            st.busy.remove(h.key)
            st.retryNote = nil
            row?.phase = .done
            row?.note = why
        case .reason(let why):
            st.failed = why
        }
    }

    /// 单张卡没办成：用过了也拿回来（按钮照样在原处转圈 / 变琥珀），办好了再飞回「用过的」
    private func bringBack(_ st: AICardState, key: String) {
        if st.usedAt != nil {
            st.usedAt = nil
            st.usedLine = nil
        }
        if let p = st.picked { st.selected = p.option; st.picked = nil } else if let p = AgentCardShell.optionPair(key) { st.selected = p.option }
    }
}
