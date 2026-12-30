import Cocoa

/// 卡片指令：Agent 写的 tapkite 块（新卡、更新、撤回、计划、回报、还在做、对话里定了、结束了）落到这一轮的卡上
final class AgentCardCommands {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    func apply(_ ops: [AICardOp], to r: AgentShellRound) {
        guard !ops.isEmpty else { return }
        var changed = false
        for op in ops {
            switch op {
            case .put(var c):
                // 拍过板后更正过的：Agent 再报旧 id 说的是那张更正卡
                let asked = c.id
                c.id = r.resolve(c.id)
                if shell.repair.repairStubs.remove(c.id) != nil { Log.info("AI 卡片：「\(c.title)」重写好了 → 换掉占位") }
                if c.id != asked && c.replaces == nil { c.replaces = asked }
                // 新一轮报了同一个 id（或同一个标题）的卡：换掉带过来的那张（新卡用新的状态，以前的几版接着记，翻得回去）
                var inherited: [AICardVersion] = []
                func inherit(_ id: String) {
                    guard let oc = r.cards[id], let os = r.states[id] else { return }
                    inherited = os.history + (oc == c ? [] : [AICardVersion(card: oc, at: os.updatedAt)])
                }
                if let i = r.carried.firstIndex(of: c.id) {
                    inherit(c.id)
                    r.carried.remove(at: i)
                    r.cards[c.id] = nil
                    r.states[c.id] = nil
                    if r.pileTop == c.id { r.pileTop = nil }
                }
                if r.cards[c.id] == nil, !c.title.isEmpty, let j = r.carried.firstIndex(where: { r.cards[$0]?.title == c.title }) {
                    let old = r.carried[j]
                    inherit(old)
                    r.carried.remove(at: j)
                    r.cards[old] = nil
                    r.states[old] = nil
                    if r.pileTop == old { r.pileTop = c.id }
                }
                // 草稿卡的「插入到 <App>」/「复制」TapKite 自己加（Agent 不用知道是在哪问的）；同 id 的更新带上插过的样子，免得被当成改了按钮
                c = c.withInsertActions(target: shell.insertTarget?.app, inserted: r.states[c.id]?.inserted)
                let landed: String
                if r.cards[c.id] == nil {
                    // 一次回复最多 1 张画布：这一段回答里已经有一张了，这张只显示 alt
                    let seg = r.segments[r.segments.count - 1].cardIDs.compactMap { r.cards[$0] }
                    let limited = AICardProtocol.canvasOverLimit(c, earlier: seg)
                    r.order.append(c.id)
                    r.states[c.id] = AICardState()
                    r.states[c.id]?.updatedAt = shell.cardClock ?? Date()
                    r.states[c.id]?.canvasLimited = limited
                    // 版本号、看没看过照旧从这一轮算（蓝点、账本不变），只是以前的几版接着记
                    if !inherited.isEmpty { r.states[c.id]?.history = Array(inherited.suffix(AICardState.maxHistory)) }
                    // Agent 已经用工具（tapkite_canvas_preview）查过这一版：不再自检，直接出图
                    if !limited, let cv = c.view?.canvas, shell.canvasPreviewed?(cv) == true { r.states[c.id]?.canvasPassed.insert(cv.checkKey) }
                    r.cards[c.id] = c
                    if limited { Log.info("AI 卡片：「\(c.title)」是这次回复的第 2 张画布 → 一次最多 1 张，只显示 alt") }
                    shell.live.liveArrived(c.id, in: r)
                    landed = c.id
                } else if let routed = shell.canvas.canvasPut(c, in: r) {
                    landed = routed
                } else {
                    landed = shell.live.liveUpdate(c, in: r)
                }
                r.states[landed]?.puts += 1       // 和从记录重放数的是同一样东西（AICardReplay）：更正卡记下「第几次之后」
                if !r.segments[r.segments.count - 1].cardIDs.contains(landed) { r.segments[r.segments.count - 1].cardIDs.append(landed) }
                if let old = c.replaces, old != landed, let st = r.states[old], !st.stale {
                    st.stale = true
                    st.pendingCard = nil
                    st.pendingDrop = nil
                }
                changed = true
            case .drop(let asked, let why):
                let id = r.resolve(asked)
                if let st = r.states[id] {
                    shell.live.liveDrop(id, st, why: why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要", in: r)
                    changed = true
                }
            case .plan(let tasks):
                r.cardPlan = tasks
                changed = true
            case .status(let id, let ok, let line):
                resolveStatus(id, ok: ok, line: line)
                changed = true
            case .progress(let id, let line):
                if noteProgress(id, line: line) { changed = true }
            case .resolve(let asked, let pick, let line):
                if resolveInTalk(r.resolve(asked), pick: pick, line: line) { changed = true }
            case .close(let asked, let line):
                if endCard(r.resolve(asked), line: line) { changed = true }
            case .invalid(let raw, let reason):
                Log.info("AI 卡片：看不懂的 tapkite 块（\(reason)）：\(raw.prefix(120))")
                if shell.repair.noteBrokenBlock(raw: raw, reason: reason, in: r) { changed = true }
            }
        }
        if changed { shell.handoff.send(.cardsChanged); shell.notifyStateChanged() }
    }

    /// 用户在对话里把这张决策卡定了（没按按钮）：记成拍过板、存档进「用过的」。选项卡按 pick（从 1 数的序号 / 标题）记选了哪个，
    /// 别的卡记主按钮按过；什么都不发给 Agent（它自己已经照着做了）。已经拍过 / 在办 / 撤回 / 过时的不动
    @discardableResult
    private func resolveInTalk(_ id: String, pick: String?, line: String?) -> Bool {
        guard let r = shell.rounds.last(where: { $0.states[id] != nil }), let c = r.cards[id], let st = r.states[id] else {
            Log.info("AI 卡片：resolve 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard st.dropped == nil, !st.stale, st.usedAt == nil || st.ignored, st.busy.isEmpty, st.deckPending == nil, !r.permIDs.contains(id) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        var key: String?
        if c.type == .choice, !c.options.isEmpty {
            let p = pick?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let i = Int(p).map { $0 - 1 }.flatMap { c.options.indices.contains($0) ? $0 : nil }
                ?? (p.isEmpty ? nil : c.options.firstIndex { $0.title == p } ?? c.options.firstIndex { $0.title.contains(p) || p.contains($0.title) })
                ?? st.selected.flatMap { c.options.indices.contains($0) ? $0 : nil }
            if let i {
                st.picked = (i, 0)
                st.selected = i
                if !c.options[i].actions.isEmpty { key = "o\(i):0" }
            }
        } else if let i = c.actions.firstIndex(where: { $0.style == .primary }) ?? (c.actions.isEmpty ? nil : 0) {
            key = "a\(i)"
        }
        if let key { st.done.insert(key) }
        st.ignored = false
        st.failed = nil
        st.failedKey = nil
        st.retryNote = nil
        st.usedAt = Date()
        st.usedLine = text ?? "对话里定了"
        if let i = r.deckQueue.firstIndex(of: id) { r.deckQueue.remove(at: i) }
        Log.info("AI 卡片：「\(c.title)」在对话里定了\(text.map { "（\($0)）" } ?? "") → 记成拍过板，进「用过的」")
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
        return true
    }

    /// 这件事结束了（Agent 报的 close）：卡片变淡收进「用过的」，写「已结束 · 结果」；不算撤回，点开还能看原卡（只读）。
    /// 在办的、已经撤回 / 过时的不动
    @discardableResult
    private func endCard(_ id: String, line: String?) -> Bool {
        guard let r = shell.rounds.last(where: { $0.states[id] != nil }), let c = r.cards[id], let st = r.states[id] else {
            Log.info("AI 卡片：close 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty, st.deckPending == nil, !r.permIDs.contains(id) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        st.ended = true
        st.ignored = false
        st.failed = nil
        st.failedKey = nil
        st.retryNote = nil
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)
        st.usedLine = text
        if let i = r.deckQueue.firstIndex(of: id) { r.deckQueue.remove(at: i) }
        if r.openUsed == id { r.openUsed = nil }
        Log.info("AI 卡片：「\(c.title)」结束了\(text.map { "（\($0)）" } ?? "") → 变淡，收进「用过的」")
        return true
    }

    /// 交回 Agent 的事还在做（progress）：卡片接着转圈、下面写这一句，这一轮结束也不问「做了吗」；已经标了没成功的拉回「在办」
    private func noteProgress(_ id: String, line: String?) -> Bool {
        let (cid, _) = AICardProtocol.splitStatusTarget(id)
        guard shell.rounds.contains(where: { $0.states[cid] != nil }) else {
            Log.info("AI 卡片：progress 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard let h = shell.handoff.state.find(id) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "还在做…"
        shell.handoff.send(.progressed(target: h.target, note: text, at: CACurrentMediaTime()))
        return true
    }

    /// 交回 Agent 的事有回报了：按回报的 id 找到那张卡和那个按钮（和在等的那件）。办好了 → ✓（一摞里那一行绿一下；
    /// 单张卡重试后才办好的飞进「用过的」）；没办成 → 在等的算一次失败，自动重试（见 AgentHandoffReducer）。晚到的照样认
    private func resolveStatus(_ id: String, ok: Bool, line: String?) {
        let (cid, key) = AICardProtocol.splitStatusTarget(id)
        guard let r = shell.rounds.last(where: { $0.states[cid] != nil }), let st = r.states[cid] else {
            Log.info("AI 卡片：回报的 id「\(id)」找不到对应的卡")
            return
        }
        let h = shell.handoff.state.find(id)
        var keys: Set<String> = h.map { Set([$0.key]) } ?? key.map { Set([$0]) } ?? st.busy.filter { !$0.hasPrefix("r") }
        if keys.isEmpty, key == nil, let last = lastPressed[cid] { keys = [last] }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let row = shell.rounds.reversed().lazy.flatMap(\.deckRows).first { $0.id == cid && keys.contains($0.key) }
        if ok {
            let wasRetried = h.map { $0.tries > 0 || $0.phase != .waiting } ?? false
            if let h { shell.handoff.send(.reported(target: h.target, ok: true, reason: nil, at: CACurrentMediaTime())) }
            st.busy.subtract(keys)
            st.done.formUnion(keys)
            st.failed = nil
            st.failedKey = nil
            st.retryNote = nil
            st.retried = 0
            if let text {
                st.statusLine = text
                st.statusWarn = false
                if st.usedAt != nil { st.usedLine = text }
                if r === shell.current { r.actionDone = text }
            }
            if let row {
                row.phase = .done
                row.note = nil
                Log.info("AI 卡片：「\(r.cards[cid]?.title ?? cid)」办好了（一摞里那一行 ✓）\(wasRetried ? "，重试后才成" : "")")
            } else if h != nil, let c = r.cards[cid], let k = keys.first, let a = c.action(for: k), c.usesUp(k, a), st.usedAt == nil {
                // 单张卡：之前没成功拿回来了，现在办好了 → 用完，飞进「用过的」
                if let p = AgentCardPresses.optionPair(k) { st.picked = p }
                st.usedAt = Date()
                st.usedLine = text ?? shell.presses.usedLine(c, key: k, action: a)
                DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
            }
        } else {
            let reason = text ?? "没成功"
            if let h {
                shell.handoff.send(.reported(target: h.target, ok: false, reason: reason, at: CACurrentMediaTime()))
            } else {
                // 没在等的（Agent 自己报的）：照旧直接标失败
                st.busy.subtract(keys)
                st.failed = reason
                st.failedKey = keys.first
                if st.usedAt != nil {
                    st.usedAt = nil
                    st.usedLine = nil
                    st.picked = nil
                }
                if let row { row.phase = .failed }
            }
        }
    }

    var lastPressed: [String: String] = [:]
}
