import Cocoa

/// 边做边报（照稿里 lvNew / lvUpd / lvDrop / lvNotify / lvState / lvOnScreen）：新到的、更新的、撤回的卡按你对它做到哪一步了
/// 决定怎么换；底边那条「新到 N 条」、滚过去给你看、亮一下、你不操作了再换上
final class AgentLiveUpdates {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    // 边做边报
    /// 底边那条「新到 N 条」/「更新了 N 张」里的几张（先来的在前；点一下带你去看第一张）
    var notices: [(id: String, line: String, update: Bool)] = []
    /// 下次排完位置要滚到的卡（新到的一阵里第一张、点了底边那条 / 进度里那件）
    var pendingReveal: String?
    /// 换了内容、等它露出来再亮一下的卡
    private var flashPending: Set<String> = []
    /// 亮过的卡、滚过去给你看的卡（按先后，测试用）
    private(set) var flashLog: [String] = []
    private(set) var revealLog: [String] = []
    /// 指针什么时候离开的这张（离开 1 秒内还算在操作）
    var hoverLeft: [String: CFTimeInterval] = [:]
    /// 新到的一阵（每张离上一张不到 1.5 秒）：只滚一次、摞起时只换一次最上面
    private var lastArrival: CFTimeInterval = -10
    private var burstRevealed = false
    private var burstTopSet = false
    /// 有「有更新 · 换上」挂着时每 0.25 秒看一眼：你不操作了就换上
    var liveTimer: Timer?
    /// 指针最近一次在某张卡上动（进、出、挪）的时间：停着不动超过 timing.hoverHold 就不算在操作
    var hoverMoved: [String: CFTimeInterval] = [:]

    /// 你这边对这张卡做到哪一步了：拍过板（按过会执行的按钮、在办、用过了；过时的也算）/ 在操作 / 看过 / 没看过
    enum LiveState { case acted, touch, seen, new }

    func liveState(_ id: String, in r: AgentShellRound) -> LiveState {
        guard let st = r.states[id] else { return .new }
        if AICardReplay.acted(st) { return .acted }
        if isOperated(id, st) { return .touch }
        return st.seenVersion > 0 ? .seen : .new
    }

    /// 在操作：指针在这张上（离开 1 秒内也算）而且最近 2 秒在它上面动过、指针不是被触摸藏起来的；
    /// 最近 2 秒在画布里拖过、点过；自己点开了某个选项还没执行；正在给它写标注 / 写了还没发
    func isOperated(_ id: String, _ st: AICardState) -> Bool {
        // 卡片夹：阅读区里正读的那张一直算在操作 —— 新版不在你眼前换，顶上提示「有更新 · 换上」
        if shell.folderMode && shell.folder.folderReading == id && shell.rail.shown(id) != nil { return true }
        if hoverHolds(id) { return true }
        // 在画布里拖、点（随航触摸时指针是藏着的，也算）：最近 timing.hoverHold 秒内动过
        if let t = shell.canvas.canvasInteracted[id], CACurrentMediaTime() - t < shell.timing.hoverHold { return true }
        if st.userSelected && !st.isActed { return true }
        return shell.noteBook.noteEditing == id || shell.noteBook.notes.contains { $0.id == id }
    }

    /// 指针停在卡上算不算在操作：随航点完指针就停在那儿（触摸时指针是藏着的）、指针放着不动超过 2 秒，都不挡更新
    func hoverHolds(_ id: String) -> Bool {
        guard !AgentCardShell.pointerHiddenByTouch() else { return false }
        let now = CACurrentMediaTime()
        let over = shell.rail.view(for: id)?.hovering == true || (hoverLeft[id].map { now - $0 < 1.0 } ?? false)
        guard over, let moved = hoverMoved[id] else { return false }
        return now - moved < shell.timing.hoverHold
    }

    /// 正露在眼前：卡片栏显示着、它在滚动区里露出来（≥ 60pt 或它的 60%）、没收成一行、不在一摞下面
    func isOnScreen(_ id: String) -> Bool {
        guard shell.window.isVisible, !shell.isClosing, let s = shell.rail.shown(id) else { return false }
        return s.visible && !s.collapsed
    }

    /// 新到一张：有没有在翻卡片栏（3 秒内滚过）→ 底边记一条「新到 N 条」，不抢滚动；没有 → 滚过去给你看（一阵里只滚一次），
    /// 摞起时结果卡放到最上面（决策卡不摞）。蓝点：这一轮跑着时到的
    func liveArrived(_ id: String, in r: AgentShellRound) {
        guard let st = r.states[id], let c = r.cards[id] else { return }
        st.arrivedLive = shell.output.running
        let now = CACurrentMediaTime()
        if now - lastArrival >= 1.5 { burstRevealed = false; burstTopSet = false }
        lastArrival = now
        if now - shell.rail.lastUserScroll < 3 {
            addNotice(id, line: (c.isDecision ? "要你拍板：" : "") + Self.cardName(c), update: false)
            Log.info("AI 卡片：新到「\(c.title)」，你在翻卡片栏 → 不抢滚动，底边记一条")
            return
        }
        if !burstRevealed { burstRevealed = true; pendingReveal = id }
        if !c.isDecision && !burstTopSet { burstTopSet = true; r.pileTop = id }
    }

    /// 同一个 id 又报了一版：按你对旧版做到哪一步了换（照稿里 lvUpd）。返回新版落在哪张卡上（拍过板的是新的更正卡）
    func liveUpdate(_ c: AICard, in r: AgentShellRound) -> String {
        let id = c.id
        guard let old = r.cards[id], let st = r.states[id] else { return id }
        if st.pendingCard == c { return id }                    // 挂着的那版原样又报一遍
        if st.ignored && !old.isDecision && st.dropped == nil && !st.stale {
            // 你关掉了的结果卡 Agent 又报上来（原样或更新了）：当新到的一张重新出来
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            swapIn(c, st, in: r, mark: false)
            liveArrived(id, in: r)
            Log.info("AI 卡片：关掉了的「\(c.title)」Agent 又报上来 → 重新摆出来")
            return id
        }
        if old == c && st.dropped == nil {
            // 现在这版原样又报一遍：没变；挂着的新版作废（Agent 改回来了）
            st.pendingCard = nil
            st.pendingChanges = []
            // 你在对话里说过话、这张不再催了，Agent 又把它原样报了一遍 = 这件事还没定，还要你拍板：重新算等你
            if st.talked {
                st.talked = false
                Log.info("AI 卡片：「\(c.title)」Agent 又报了一遍 → 还没定，重新等你拍板")
            }
            return id
        }
        if st.dropped != nil && !st.stale {
            // 撤回了的又报上来：当新到的一张重新出来
            st.dropped = nil
            st.removed = false
            st.droppedUnseen = false
            st.pendingDrop = nil
            swapIn(c, st, in: r, mark: false)
            liveArrived(id, in: r)
            return id
        }
        let state = liveState(id, in: r)
        // 从记录重新打开、一轮一轮放回时：你在卡上点的按钮要到进下一轮之前才放回去，这一版到的时候当时是不是已经拍过板、出了更正卡，问记录
        let recorded = state == .acted ? nil : shell.records.replayFix?(id, st, r)
        if state == .acted || recorded != nil {
            // 拍过板：不改历史 —— 旧的标「已过时」，后面追加一张更正卡（Agent 忘了写 replaces 也这样）
            st.stale = true
            st.pendingCard = nil
            st.pendingChanges = []
            st.pendingDrop = nil
            var fix = c
            fix.id = recorded ?? AICardReplay.fixID(id, taken: { r.cards[$0] != nil })
            fix.replaces = id
            st.fixedBy = (fix.id, st.puts)       // 记进对话记录：重新打开时重放到这里照样出更正卡
            r.alias[id] = fix.id
            r.order.append(fix.id)
            r.states[fix.id] = AICardState()
            r.states[fix.id]?.updatedAt = shell.cardClock ?? Date()
            // 更正卡也翻得回去：拍板时那一版（和它之前的几版）记在它的历史里
            r.states[fix.id]?.history = st.history
            r.states[fix.id]?.archive(old, at: st.updatedAt)
            r.cards[fix.id] = fix
            Log.info("AI 卡片：「\(old.title)」\(recorded != nil ? "当时已经拍过板（照记录）" : "你已经拍过板") → 不改历史，旧的标「已过时」，追加一张更正卡")
            liveArrived(fix.id, in: r)
            return fix.id
        }
        switch state {
        case .acted:
            break       // 上面出了更正卡
        case .touch:
            // 正在操作：不在手指底下换，顶上一条「有更新 · 换上」
            st.pendingCard = c
            st.pendingChanges = c.changes(from: old)
            st.pendingDrop = nil
            ensureLiveTimer()
            Log.info("AI 卡片：「\(old.title)」你正在操作 → 先不换，顶上一条「有更新 · 换上」")
        case .seen:
            // 看过：原地换掉，亮一下，标「刚更新」；滚在外面 / 收成一行 / 摞在下面 → 底边记一条「更新了 1 张」
            let shown = isOnScreen(id)
            swapIn(c, st, in: r, mark: true)
            if !shown { addNotice(id, line: Self.cardName(c), update: true) }
        case .new:
            // 没看过：正露在眼前的也亮一下、标「刚更新」（回执里还是没看过）；不在眼前的悄悄换
            swapIn(c, st, in: r, mark: isOnScreen(id))
        }
        return id
    }

    /// 换上新版：版本 +1；mark = 亮一下（等它露出来）+「刚更新 · 改了啥」
    private func swapIn(_ c: AICard, _ st: AICardState, in r: AgentShellRound, mark: Bool, changes: [(key: String, old: String, new: String)]? = nil) {
        let old = r.cards[c.id]
        if let old, old != c { st.archive(old, at: st.updatedAt) }     // 旧的这版留着，卡片底下翻得回去
        r.cards[c.id] = c
        st.version += 1
        st.talked = false            // 换了新版：重新等你拍板
        st.updatedAt = shell.cardClock ?? Date()
        st.pendingCard = nil
        st.pendingChanges = []
        st.recheck = false
        if mark {
            st.changes = changes ?? old.map { c.changes(from: $0) } ?? []
            flashPending.insert(c.id)
        } else {
            st.changes = []
        }
    }

    /// 撤回一张（照稿里 lvDrop）：拍过板 → 留着标「已过时」（Agent 会另报一张说明）；在操作 → 顶上「这张撤回了 · 收起」；
    /// 看过或正露在眼前 → 收进「用过的」：撤回了 · 原因；没看过也不在眼前 → 直接拿掉
    func liveDrop(_ id: String, _ st: AICardState, why: String, in r: AgentShellRound) {
        guard st.dropped == nil else { return }
        switch liveState(id, in: r) {
        case .acted:
            if !st.stale { st.stale = true; st.staleNote = why }
            st.pendingCard = nil
            st.pendingDrop = nil
        case .touch:
            st.pendingDrop = why
            st.pendingCard = nil
            st.pendingChanges = []
            ensureLiveTimer()
        case .seen:
            st.dropped = why
        case .new:
            st.dropped = why
            // 卡片夹里哪张都不凭空消失：没看过就撤回的也留在「已完成 · 撤回的」
            st.droppedUnseen = !isOnScreen(id)
            st.removed = !shell.folderMode && st.droppedUnseen
        }
        notices.removeAll { $0.id == id }
        flashPending.remove(id)
        Log.info("AI 卡片：撤回「\(r.cards[id]?.title ?? id)」→ \(st.stale ? "拍过板，标已过时" : st.pendingDrop != nil ? "你正在看，顶上提示" : st.removed ? "没看过，直接拿掉" : "收进「用过的」")")
    }

    /// 挂着的新版 / 撤回换上去：点了「换上」/「收起」、按了旧版的按钮、或者你不操作了
    func applyPending(_ id: String, in r: AgentShellRound, seen: Bool) {
        guard let st = r.states[id] else { return }
        if let why = st.pendingDrop {
            st.pendingDrop = nil
            st.dropped = why
            notices.removeAll { $0.id == id }
        } else if let c = st.pendingCard {
            swapIn(c, st, in: r, mark: true, changes: st.pendingChanges)
            if seen { st.markSeen() }
        }
    }

    /// 换轮之前：上一轮还挂着的新版直接换上、撤回直接收起（不亮）
    func settlePending(_ r: AgentShellRound) {
        for (id, st) in r.states where st.hasPending {
            if let why = st.pendingDrop {
                st.dropped = why
            } else if let c = st.pendingCard {
                if let old = r.cards[id], old != c { st.archive(old, at: st.updatedAt) }
                r.cards[id] = c
                st.version += 1
                st.updatedAt = shell.cardClock ?? Date()
                st.changes = []
            }
            st.pendingDrop = nil
            st.pendingCard = nil
            st.pendingChanges = []
        }
    }

    func resetLive() {
        notices.removeAll()
        pendingReveal = nil
        flashPending.removeAll()
        hoverLeft.removeAll()
        hoverMoved.removeAll()
        shell.canvas.canvasInteracted.removeAll()
        lastArrival = -10
    }

    func ensureLiveTimer() {
        guard liveTimer == nil, !shell.isClosing else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.liveTick() }
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    /// 挂着「有更新 · 换上」的卡：你松手（指针离开 1 秒、选项收起、引用发出去）了就换上
    private func liveTick() {
        let shell = shell     // 办的过程中别让外壳先没了
        let r = shell.current
        var changed = false
        for id in r.allIDs + r.permIDs {
            guard let st = r.states[id], st.hasPending, !isOperated(id, st) else { continue }
            Log.info("AI 卡片：「\(r.cards[id]?.title ?? id)」你不操作了 → 换上挂着的\(st.pendingDrop != nil ? "撤回" : "新版")")
            applyPending(id, in: r, seen: false)
            changed = true
        }
        if !r.states.values.contains(where: { $0.hasPending }) {
            liveTimer?.invalidate()
            liveTimer = nil
        }
        if changed { shell.notifyStateChanged(); shell.flush(animated: true) }
    }

    private func addNotice(_ id: String, line: String, update: Bool) {
        notices.removeAll { $0.id == id }
        notices.append((id, line, update))
    }

    /// 已经露出来的、不在了的从底边那条里去掉；返回有没有变
    @discardableResult
    private func pruneNotices() -> Bool {
        let r = shell.current
        let n0 = notices.count
        notices.removeAll { n in
            guard let st = r.states[n.id], st.dropped == nil, !st.stale else { return true }
            return isOnScreen(n.id)
        }
        return notices.count != n0
    }

    /// 你滚了卡片栏：滚的时候露出来的卡算看过；底边那条里滚到了的去掉；该亮的亮
    func userScrolled() {
        let r = shell.current
        var changed = false
        for id in r.allIDs + r.permIDs {
            guard let st = r.states[id], st.dropped == nil, st.seenVersion < st.version, isOnScreen(id) else { continue }
            st.markSeen()
            changed = true
        }
        if pruneNotices() { changed = true }
        checkFlashes()
        if changed { shell.notifyStateChanged(); shell.scheduleFlush() }
    }

    /// 滚动位置变了（程序滚的也算）
    func railScrolled() {
        let shell = shell     // 办的过程中别让外壳先没了
        checkFlashes()
        if pruneNotices() { shell.scheduleFlush(); return }
        // 底边那条的箭头跟着变方向（第一张从下面滚到了上面）
        if let first = notices.first, let shown = shell.rail.notice.model, shell.rail.shown(first.id)?.above ?? shown.up != shown.up { shell.scheduleFlush() }
    }

    /// 换了内容的卡露出来了就亮一下（减弱动态效果时不亮，照样记）
    private func checkFlashes() {
        for id in flashPending where isOnScreen(id) {
            flashPending.remove(id)
            flashLog.append(id)
            if !AgentShellStyle.reduceMotion { shell.rail.flash(id) }
        }
    }

    /// 带你去看某一张（底边那条、进度里那件）：收成一行的展开、摞在下面的翻上来、用过的点开，滚过去、亮一下，算看过
    func revealCard(_ id: String) {
        let r = shell.current
        if shell.folderMode {
            guard r.states[id] != nil else { return }
            shell.folder.openInFolder(id)
            return
        }
        guard let st = r.states[id], let c = r.cards[id], !st.removed else { return }
        if r.deckRows.contains(where: { $0.id == id }) {
            // 在「处理过」里：点开那一行看原卡
            r.openRow = id
            pendingReveal = nil
        } else if st.dropped != nil || st.stale || (c.isDecision && st.usedAt != nil) {
            if st.dropped == nil { r.openUsed = id }
        } else if r.deckOn, let i = r.deckQueue.firstIndex(of: id), r.deckQueue.count >= 2, !r.deckSpread {
            // 压在一摞下面：翻到最上面
            if i > 0 { r.deckQueue.remove(at: i); r.deckQueue.insert(id, at: 0) }
            flashPending.insert(id)
            pendingReveal = id
        } else {
            let n = r.allIDs.filter { r.cards[$0]?.isDecision == false && r.states[$0]?.dropped == nil && r.states[$0]?.stale == false }.count
            let mode = shell.railContent.railMode(r, results: n)
            if !c.isDecision && mode == .rows { st.expanded = true } else { st.collapsed = false }
            if !c.isDecision && mode == .pile { r.pileTop = id }
            flashPending.insert(id)
            pendingReveal = id
        }
        notices.removeAll { $0.id == id }
        if st.markSeen() { shell.notifyStateChanged() }
        shell.flush(animated: true)
    }

    /// 点了过程块里计划的第 i 件
    func planChipTapped(_ i: Int) {
        let r = shell.current
        guard r.cardPlan.indices.contains(i) else { return }
        let id = r.resolve(r.cardPlan[i].id)
        guard r.cards[id] != nil else { return }      // 还在做，做完就出来
        revealCard(id)
    }

    /// 排完位置：滚到要看的那张、露出来的亮一下、滚到了的从底边那条去掉
    func finishLiveLayout(animated: Bool) {
        if let id = pendingReveal {
            pendingReveal = nil
            revealLog.append(id)
            shell.rail.reveal(id, animated: animated)
        }
        checkFlashes()
        if pruneNotices() { shell.scheduleFlush() }
    }

    /// 底边那条、提示里叫它什么
    private static func cardName(_ c: AICard) -> String { c.title.isEmpty ? "一张卡" : c.title }

    deinit { liveTimer?.invalidate() }
}
