import Cocoa

/// 你在卡片栏里做的：按按钮、忽略 / 关掉 / 放回去、收起展开、换排法、翻一摞……（交回 Agent 的等回报在 AgentHandoffReducer）
final class AgentCardPresses {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// "o1:0" → (1, 0)
    static func optionPair(_ key: String) -> (option: Int, action: Int)? {
        guard key.hasPrefix("o") else { return nil }
        let p = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    func railEvent(_ e: AgentRailEvent) {
        let shell = shell     // 办的过程中别让外壳先没了
        let r = shell.current
        switch e {
        case .heightChanged, .hover, .pointerMoved, .canvas: break
        default: shell.touched()          // 卡片上的按钮、滚动、点了一下……都算碰了一下
        }
        switch e {
        case .action(let id, let key, let a):
            cardAction(id, key: key, action: a)
        case .folder(let fe):
            switch fe {
            case .tab(let t):
                r.folderTab = t
                shell.flush(animated: true)
            case .pick(let id):
                // 再点正读的那一行 = 收起
                if shell.folder.folderReading == id { shell.folder.closeFolderReading() } else { shell.folder.openInFolder(id) }
            case .close:
                shell.folder.closeFolderReading()
            }
        case .select(let id, let i):
            guard let st = r.states[id] else { return }
            st.selected = i
            // 自己点开了一个选项（还没执行）= 在操作：这时报上来的新版先不换
            st.userSelected = i >= 0
            st.markSeen()
            shell.flush(animated: true)
        case .reopen(let id):
            guard let st = r.states[id] else { return }
            st.markSeen()
            st.picked = nil
            st.done.removeAll()
            st.usedAt = nil
            st.usedLine = nil
            st.selected = nil
            if r.openUsed == id { r.openUsed = nil }
            shell.notifyStateChanged()
            shell.flush(animated: true)
        case .noneHint(let id):
            shell.noteBook.annotate(id)
        case .toggleCollapse(let id):
            guard let st = r.states[id], let c = r.cards[id] else { return }
            // 「收起」模式下的结果卡：点一行展开这一张（再点收回）；其它照常单张收起 / 展开
            let n = r.allIDs.filter { r.cards[$0]?.isDecision == false && r.states[$0]?.dropped == nil && r.states[$0]?.stale == false }.count
            let rows = !c.isDecision && shell.railContent.railMode(r, results: n) == .rows
            if rows { st.expanded.toggle() } else { st.collapsed.toggle() }
            // 展开了收成一行的那张 = 看过（收起不算）
            if rows ? st.expanded : !st.collapsed { st.markSeen() }
            shell.flush(animated: true)
        case .tone(let id, let i):
            r.states[id]?.tone = i
            r.states[id]?.markSeen()
            shell.flush(animated: true)
        case .longPress(let id):
            shell.noteBook.annotate(id)
        case .openUsed(let id):
            r.openUsed = r.openUsed == id ? nil : id
            shell.flush(animated: true)
        case .heightChanged:
            shell.scheduleFlush(animated: true)
        case .mode(let m):
            // 换排法：摊开 = 每张都展开；收起 = 结果卡都收成一行（决策卡照样开着）；摞起 = 结果卡摞成一摞
            r.railMode = m
            for id in r.allIDs + r.permIDs {
                guard let st = r.states[id] else { continue }
                if m == .list { st.collapsed = false }
                if m == .rows { st.expanded = false }
            }
            Log.info("AI 卡片：卡片栏换成「\(m.title)」")
            shell.flush(animated: true)
        case .pileMove(let d):
            let ids = shell.railContent.railModel().results.map(\.id)
            let i = ids.firstIndex(of: r.pileTop ?? "") ?? 0
            let j = min(max(0, i + d), ids.count - 1)
            guard ids.indices.contains(j), j != i else { return }
            flipPile(to: ids[j])
        case .pilePick(let id):
            guard id != r.pileTop else { return }
            flipPile(to: id)
        case .touched(let id):
            // 点了这张（卡片上任何地方）= 看过
            guard let st = r.states[id] else { return }
            let had = shell.live.notices.count
            shell.live.notices.removeAll { $0.id == id }
            if st.markSeen() { shell.notifyStateChanged(); shell.flush(animated: true) } else if shell.live.notices.count != had { shell.scheduleFlush() }
        case .hover(let id, let inside):
            let now = CACurrentMediaTime()
            shell.live.hoverMoved[id] = now        // 进来、出去都是指针动了
            if !inside { shell.live.hoverLeft[id] = now }
            if r.states[id]?.hasPending == true { shell.live.ensureLiveTimer() }
        case .pointerMoved(let id):
            shell.live.hoverMoved[id] = CACurrentMediaTime()
        case .fix(let id), .deckFix(let id):
            // 「改一下」：在卡片下面写标注，下次发话一起带上
            shell.noteBook.annotate(id)
        case .note(let id, let ev):
            shell.noteBook.noteEvent(id, ev)
        case .deckSpread(let on):
            guard r.deckOn else { return }
            r.deckSpread = on && r.deckQueue.count >= 2
            Log.info("AI 卡片：一摞\(r.deckSpread ? "摊开" : "叠回去")")
            shell.flush(animated: true)
        case .deckLater:
            shell.deck.deckLater()
        case .deckIgnore:
            if let top = r.deckQueue.first { ignore(top) }
        case .ignore(let id):
            ignore(id)
        case .deckUndo(let id):
            shell.deck.deckUndo(id)
        case .deckRetry(let id):
            if let h = shell.handoffs.values.first(where: { $0.inDeck && $0.cardId == id && $0.phase == .failed }) { shell.handoff.send(.retryTapped(target: h.target, at: CACurrentMediaTime())) }
        case .deckRow(let id):
            r.openRow = r.openRow == id ? nil : id
            if r.openRow != nil { r.states[id]?.markSeen() }
            shell.flush(animated: true)
        case .applyPending(let id):
            shell.live.applyPending(id, in: r, seen: true)
            shell.notifyStateChanged()
            shell.flush(animated: true)
        case .userScrolled:
            shell.live.userScrolled()
        case .noticeTap:
            guard let n = shell.live.notices.first else { return }
            shell.live.notices.removeFirst()
            shell.live.revealCard(n.id)
        case .bringBack:
            // 拿回来的排在这一轮的卡后面：带你去看第一张（摞起时翻到它）
            if let first = shell.flow.bringBack(shell.flow.leftBehindIDs).first { shell.live.revealCard(first) }
        case .canvas(let id, let ev):
            shell.canvas.canvasEvent(id, ev)
        }
    }

    /// 一摞里翻到某张：它就算看过了
    private func flipPile(to id: String) {
        let r = shell.current
        r.pileTop = id
        r.states[id]?.markSeen()
        shell.live.notices.removeAll { $0.id == id }
        shell.flush(animated: true)
    }

    /// deck = false：不进一摞的 5 秒撤销期，和单张卡上点的一样马上交出去（设置页在后台点的：页面上没有一摞，撤销看不见；
    /// 只有一件时一摞交出去的也是同一句 actionMessage）
    func cardAction(_ id: String, key: String, action a: AICardAction, deck: Bool = true) {
        let r = shell.current
        guard let card = r.cards[id], let st = r.states[id] else { return }
        // 插进去以后 TapKite 加的「撤销」：恢复插入前的文本（不算拍板，不走下面那些规矩）
        if a.tapkite == .undo { shell.insert.undoInsert(id, key: key); return }
        // 忽略了的只是收起来：在「用过的」里点开又按了按钮 = 改主意了，放回要你拍板的那块、照常办
        if st.ignored, !st.stale, st.dropped == nil, a.kind != .open, a.kind != .copy {
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            Log.info("AI 卡片：「\(card.title)」忽略过，又点了「\(a.title)」→ 不算忽略了，照常办")
        }
        // 用过的决策卡（飞走之前那 0.4 秒）、一摞里刚拍了板还没翻走的，不再响应，除了打开 / 复制
        if st.usedAt != nil, a.kind != .open, a.kind != .copy { return }
        if st.deckPending != nil, a.kind != .open, a.kind != .copy { return }
        // 你按的是旧版本的按钮（新版挂在顶上还没换）：先换上新版、把改了啥摊开，请你再按一次；撤回了的不再执行
        if st.pendingCard != nil {
            shell.live.applyPending(id, in: r, seen: true)
            st.recheck = true
            Log.info("AI 卡片：「\(card.title)」按的是旧版本的按钮 → 先换上新版，再按一次才执行")
            shell.notifyStateChanged()
            shell.flush(animated: true)
            return
        }
        if st.pendingDrop != nil {
            shell.live.applyPending(id, in: r, seen: true)
            Log.info("AI 卡片：「\(card.title)」已经撤回了 → 收起，不执行")
            shell.notifyStateChanged()
            shell.flush(animated: true)
            return
        }
        st.recheck = false
        if a.kind != .open && a.kind != .copy { st.userSelected = false }
        st.markSeen()
        // 自动重试用完了、点了琥珀的「重试」：先问 Agent 做了没有（不会做两遍）
        if st.failedKey == key, let h = shell.handoffs[AICardProtocol.statusTarget(cardId: id, key: key)], h.phase == .failed {
            shell.handoff.send(.retryTapped(target: h.target, at: CACurrentMediaTime()))
            return
        }
        // Agent 回报没带是哪个按钮时算到最近按的那个头上：只是去看的（打开、复制）不算
        if !AICardSet.looksOnly(a) { shell.commands.lastPressed[id] = key }
        if st.failedKey == key { st.failed = nil; st.failedKey = nil; st.retried = 0 }
        let picks = key.hasPrefix("o")
        let toAgent = a.kind == .agent || (a.kind == .allow && !r.permIDs.contains(id))
        // 一摞：会用完这张的按钮（交回 Agent / 本地记一笔）先待发 5 秒能撤销，0.3 秒后翻到下一张；复制、打开照常
        if deck, r.deckOn, r.deckQueue.contains(id), card.usesUp(key, a), toAgent || a.kind == .local || (a.kind == .deny && !r.permIDs.contains(id)) {
            guard !toAgent || shell.onCardAction != nil else {
                st.failed = "还没连上 Agent，稍后再点"
                st.failedKey = key
                shell.flush(animated: true)
                return
            }
            self.shell.deck.deckAct(r, id, key: key, action: a)
            return
        }
        switch a.kind {
        case .agent:
            guard shell.onCardAction != nil else {
                st.failed = "还没连上 Agent，稍后再点"
                st.failedKey = key
                shell.flush(animated: true)
                return
            }
            st.busy.insert(key)
            if picks, let p = Self.optionPair(key) { st.picked = p; st.selected = p.option }
            if !key.hasPrefix("r") { st.failed = nil; st.failedKey = nil; st.retried = 0; st.retryNote = nil }   // 换了个按钮再交：之前那次的失败不再挂着
            r.actionDone = a.done
            r.actionReply = nil
            shell.handoff.send(.handedOff(cardId: id, key: key, action: a, inDeck: false, at: CACurrentMediaTime()))
            Log.info("AI 卡片：「\(card.title)」点了「\(a.title)」→ 交回 Agent")
            shell.send(AICardProtocol.actionMessage(card: card, key: key, action: a, extra: toneExtra(card, st)), label: AgentCardShell.actionLabel(card, a))
        case .open:
            shell.opener.open(a, card: id, key: key)
        case .copy:
            AgentCardShell.copy(a.text ?? card.draftText(tone: st.tone))       // 草稿卡复制的是现在选中的语气那段
            st.done.insert(key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak st] in
                guard let st, st.done.contains(key) else { return }
                st.done.remove(key)
                self?.shell.scheduleFlush()
            }
        case .insert:
            shell.insert.insertDraft(id, key: key, action: a, card: card, st: st)
        case .local:
            st.done.insert(key)
            if picks, let p = Self.optionPair(key) { st.picked = p }
        case .edit:
            shell.noteBook.annotate(id)
            return
        case .allow, .deny:
            st.done.insert(key)
            if r.permIDs.contains(id) {
                shell.permissions.resolvePermission(id, optionId: a.optionId, line: a.title)
            } else if a.kind == .allow, shell.onCardAction != nil {
                // Agent 自己报的确认卡：允许 = 交回 Agent 去做
                st.busy.insert(key)
                st.done.remove(key)
                r.actionDone = a.done
                shell.handoff.send(.handedOff(cardId: id, key: key, action: a, inDeck: false, at: CACurrentMediaTime()))
                shell.send(AICardProtocol.actionMessage(card: card, key: key, action: a), label: AgentCardShell.actionLabel(card, a))
            }
            // 不同意：只在本地记一笔，下一轮账本里告诉 Agent
        }
        if card.usesUp(key, a), st.usedAt == nil {
            st.usedAt = Date()
            st.usedLine = st.usedLine ?? usedLine(card, key: key, action: a)
            DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
        }
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 决策卡上能拍板的按钮都按完了（做完了 / 找不到了）、也没在办：卡上没东西可按了，算拍过板 ——
    /// 和按了用完它的按钮一样，0.4 秒后进「用过的」（一摞里的先在最上面停一下再走），不再算「等你」
    func settleSpent() {
        let r = shell.current
        var changed = false
        for id in r.allIDs {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, st.usedAt == nil, !st.ignored, st.busy.isEmpty,
                  st.deckPending == nil, st.failed == nil, st.retryNote == nil, st.dropped == nil, !st.stale, !r.permIDs.contains(id),
                  !r.deckRows.contains(where: { $0.id == id }), st.nothingLeft(on: c) else { continue }
            st.usedAt = Date()
            if st.usedLine == nil {
                if let line = st.statusLine, !line.isEmpty { st.usedLine = line }
                else if let k = st.done.sorted().last, let a = c.action(for: k) { st.usedLine = usedLine(c, key: k, action: a) }
                else if let m = st.links.sorted(by: { $0.key < $1.key }).last(where: { $0.value.kind == .settled })?.value { st.usedLine = m.line }
            }
            changed = true
            Log.info("AI 卡片：「\(c.title)」能按的都按完了 → 算拍过板，0.4 秒后进「用过的」")
        }
        guard changed else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
        shell.notifyStateChanged()
    }

    /// 关掉一张结果卡（标题那行的 ×）：收进「用过的」写「关掉了」（点开能看原卡、能「放回去」），不带到下一轮；
    /// 「往前 N 轮」里那一轮的卡片清单照样记着；下一轮账本里告诉 Agent 这张关掉了；Agent 再报同一个 id（原样或更新）就重新摆出来（liveUpdate）。
    /// 已经关掉的再点（点开后的「放回去」）= 放回卡片栏
    private func closeResult(_ id: String, in r: AgentShellRound) {
        guard r === shell.current, let c = r.cards[id], let st = r.states[id], !r.permIDs.contains(id),
              st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty else { return }
        if st.ignored {
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            r.pileTop = id
            Log.info("AI 卡片：「\(c.title)」放回卡片栏")
            shell.notifyStateChanged()
            shell.flush(animated: true)
            return
        }
        // 摞着的：关的是最上面那张 → 下一张顶上来（没有下一张就上一张）
        if r.pileTop == id {
            let ids = shell.railContent.railModel().results.map(\.id)
            if let i = ids.firstIndex(of: id) { r.pileTop = ids.indices.contains(i + 1) ? ids[i + 1] : i > 0 ? ids[i - 1] : nil }
        }
        st.ignored = true
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)
        st.usedLine = "关掉了"
        st.userSelected = false
        st.markSeen()
        Log.info("AI 卡片：「\(c.title)」点了关掉 → 收进「用过的」")
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 忽略：这张决策卡不拍板、直接关掉 —— 马上离开一摞 / 要你拍板那一块（不进 5 秒的待发，什么都不发给 Agent），
    /// 进「用过的」写「忽略了」（点开能看原卡），不再算「等你」；下一轮账本里告诉 Agent 你忽略了
    private func ignore(_ id: String) {
        if let r = shell.rounds.last(where: { $0.states[id] != nil }), r.cards[id]?.isDecision == false { closeResult(id, in: r); return }
        guard let r = shell.rounds.last(where: { $0.states[id] != nil }), r === shell.current, let c = r.cards[id], let st = r.states[id],
              c.isDecision, !r.permIDs.contains(id), st.busy.isEmpty, st.deckPending == nil else { return }
        // 已经忽略了的再点（点开后的「放回去」）= 放回卡片栏，照样等你拍板
        if st.ignored {
            guard st.dropped == nil, !st.stale, !st.ended else { return }
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            Log.info("AI 卡片：「\(c.title)」忽略了的放回卡片栏")
            shell.notifyStateChanged()
            shell.flush(animated: true)
            return
        }
        guard st.usedAt == nil else { return }
        st.ignored = true
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)      // 不等 0.4 秒：马上进「用过的」
        st.usedLine = "忽略了"
        st.userSelected = false
        st.markSeen()
        if let i = r.deckQueue.firstIndex(of: id) {
            r.deckQueue.remove(at: i)
            if r.deckQueue.count < 2 { r.deckSpread = false }
            if i == 0, let next = r.deckQueue.first { shell.live.pendingReveal = next }
        }
        Log.info("AI 卡片：「\(c.title)」点了忽略 → 不拍板，进「用过的」")
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 「用过的」那一行：选项卡写选了哪个 + 按钮做完的字，其它写按钮做完的字
    func usedLine(_ c: AICard, key: String, action a: AICardAction) -> String {
        let done = a.done ?? a.title
        if key.hasPrefix("o"), let i = key.dropFirst().split(separator: ":").first.flatMap({ Int($0) }), c.options.indices.contains(i) {
            return c.options[i].title + " · " + done
        }
        return done
    }

    /// 草稿换过语气：告诉 Agent 用的是哪一版
    func toneExtra(_ c: AICard, _ st: AICardState) -> String? {
        guard c.type == .draft, let t = st.tone, t != c.defaultTone, c.tones.indices.contains(t) else { return nil }
        let tone = c.tones[t]
        return "用的是「\(tone.name)」那一版：\(tone.text.prefix(200))"
    }

    private func setActionDone(_ id: String, key: String, text: String) {
        guard var c = shell.current.cards[id], let head = key.first else { return }
        let p = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        switch head {
        case "a" where p.count == 1 && c.actions.indices.contains(p[0]): c.actions[p[0]].done = text
        case "o" where p.count == 2 && c.options.indices.contains(p[0]) && c.options[p[0]].actions.indices.contains(p[1]):
            c.options[p[0]].actions[p[1]].done = text
        case "r" where p.count == 2 && c.rows.indices.contains(p[0]) && c.rows[p[0]].actions.indices.contains(p[1]):
            c.rows[p[0]].actions[p[1]].done = text
        default: return
        }
        shell.current.cards[id] = c
    }
}
