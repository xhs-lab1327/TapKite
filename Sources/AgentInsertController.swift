import Cocoa

/// 把草稿卡 / 整段回答插回发起对话时的输入框，插完能撤销、没插成就复制（阶段 5b，审阅页 #insert）。
/// 插到哪、怎么插由 Coordinator 接（shell.onInsert）；先后和兜底的规则在 AgentInsertRules
final class AgentInsertController {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 插进去了的卡怎么撤销（卡片 id → 恢复插入前的文本 / ⌘Z）
    private var insertUndos: [String: (@escaping (Bool) -> Void) -> Void] = [:]

    /// 「插入到 <App>」：当前选中语气的那段插回发起对话时的输入框（onInsert；Coordinator 接到 VoiceTyping）。
    /// 插进去了 → 按钮「✓ 已插入到 <App>」、旁边「撤销」；没插成 → 复制，按钮上「已复制，没找到能插入的地方」一会儿；
    /// 没有发起时的输入框（按钮写「复制」）/ 没接 onInsert → 照复制办
    func insertDraft(_ id: String, key: String, action a: AICardAction, card: AICard, st: AICardState) {
        let text = a.text ?? card.draftText(tone: st.tone)
        guard shell.insertTarget != nil, let hook = shell.onInsert else {
            AgentCardShell.copy(text)
            st.done.insert(key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak st] in
                guard let st, st.done.contains(key), st.inserted == nil else { return }
                st.done.remove(key)
                self?.shell.scheduleFlush()
            }
            return
        }
        st.busy.insert(key)
        st.inserted = nil
        st.failed = nil
        st.failedKey = nil
        Log.info("AI 卡片：「\(card.title)」点了「\(a.title)」→ 插回发起时的输入框（\(text.count) 字）")
        flyInsert(id)
        hook(text) { [weak self, weak st] outcome in
            guard let self, let st, !self.shell.isClosing else { return }
            let shell = self.shell
            st.busy.remove(key)
            switch outcome {
            case .inserted(let app, let elsewhere, let undo):
                st.done.insert(key)
                st.inserted = AICardInserted(key: key, line: elsewhere ? "已插入到 \(app) 现在的输入框" : "已插入到 \(app)", undoable: true)
                self.insertUndos[id] = undo
                Log.info("AI 卡片：「\(card.title)」插进去了（\(elsewhere ? "原来的输入框不在了，插到 \(app) 现在聚焦的输入框" : app)）")
            case .copied(let why):
                AgentCardShell.copy(text)
                st.done.insert(key)
                let line = "已复制，" + (why ?? "没找到能插入的地方")
                st.inserted = AICardInserted(key: key, line: line, undoable: false)
                Log.info("AI 卡片：「\(card.title)」没插进去 → \(line)")
                DispatchQueue.main.asyncAfter(deadline: .now() + shell.timing.insertNote) { [weak self, weak st] in
                    guard let self, let st, st.inserted?.line == line, st.inserted?.undoable == false else { return }
                    let shell = self.shell
                    st.inserted = nil
                    st.done.remove(key)
                    self.refreshInsertActions([id])
                    shell.flush(animated: true)
                }
            }
            self.refreshInsertActions([id])
            shell.notifyStateChanged()
            shell.flush(animated: true)
        }
    }

    /// 「撤销」：恢复插入前的文本（做不到就 ⌘Z，见 AgentInsertFlow.undo）；成了回到「插入到 <App>」+「复制」，没成按钮琥珀「重试」
    func undoInsert(_ id: String, key: String) {
        guard let st = shell.current.states[id] ?? shell.rounds.last(where: { $0.states[id] != nil })?.states[id],
              let ins = st.inserted, ins.undoable, st.busy.isEmpty else { return }
        st.markSeen()
        let finish = { [weak self, weak st] (ok: Bool) in
            guard let self, let st, !self.shell.isClosing else { return }
            let shell = self.shell
            st.busy.remove(key)
            if ok {
                st.done.remove(ins.key)
                st.inserted = nil
                st.failed = nil
                st.failedKey = nil
                self.insertUndos[id] = nil
                Log.info("AI 卡片：撤销了插入")
            } else {
                st.failed = "没能撤销"
                st.failedKey = key
                Log.info("AI 卡片：撤销插入没成")
            }
            self.refreshInsertActions([id])
            shell.notifyStateChanged()
            shell.flush(animated: true)
        }
        st.failed = nil
        st.failedKey = nil
        guard let undo = insertUndos[id] else { finish(false); return }
        st.busy.insert(key)
        shell.flush(animated: true)
        undo { ok in finish(ok) }
    }

    /// 发起时的输入框换了：每张卡上的插入 / 复制按钮重算
    func insertTargetChanged() {
        refreshInsertActions()
        shell.scheduleFlush(animated: true)
    }

    /// 草稿卡上 TapKite 加的按钮按现在的输入框、插过没有重算（ids = nil：全部；带过来的卡在每一轮里都改）
    private func refreshInsertActions(_ ids: Set<String>? = nil) {
        let app = shell.insertTarget?.app
        for r in shell.rounds {
            for (id, c) in r.cards where ids?.contains(id) ?? true {
                let st = r.states[id]
                r.cards[id] = c.withInsertActions(target: app, inserted: st?.inserted)
                if let p = st?.pendingCard { st?.pendingCard = p.withInsertActions(target: app, inserted: st?.inserted) }
            }
        }
    }

    /// 插入的那段沿弧线飞向原来的输入框（知道它在哪、草稿卡露着的时候；减弱动态效果时不飞）
    private func flyInsert(_ id: String) {
        guard !AgentShellStyle.reduceMotion, let to = shell.insertTarget?.frame, to.width > 2, to.height > 2,
              let v = shell.rail.view(for: id), v.window?.isVisible == true, let w = v.window else { return }
        let from = ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
        guard from.width > 0, from.height > 0 else { return }
        // 落点：输入框里靠左上的一小块（文字落进去的地方），按卡片的比例缩小，不是整个框
        let lw = max(24, min(to.width - 16, from.width * 0.5))
        let land = CGRect(x: to.minX + 8, y: to.minY + 4, width: lw, height: lw * from.height / from.width)
        AgentShelfFlight.fly(from: from, to: land, image: v.snapshotImage(), toImage: nil, duration: AIMotion.flight, arc: true) {}
    }

    /// 结论行的「插入到 <App>」：这一轮做完了、有字、这一轮没有草稿卡、问的是写作类要求、发起时在输入框上（精简卡不给）
    private func canInsertAnswer(_ r: AgentShellRound) -> Bool {
        guard shell.insertTarget != nil, !shell.output.running, !shell.compact, r === shell.current,
              !r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, AgentInsertPhrases.isWritingRequest(r.question) else { return false }
        return !r.order.contains { r.cards[$0]?.type == .draft }
    }

    func answerInsertLook(_ r: AgentShellRound) -> AgentAnswerInsert? {
        guard !shell.compact else { return nil }
        if let s = r.answerInsert { return s.look }
        guard canInsertAnswer(r), let app = shell.insertTarget?.app else { return nil }
        return .ready("插入到 " + app)
    }

    /// 结论行点了「插入到 <App>」：整段回答（去掉 Markdown 记号）当草稿插回去
    func insertAnswer() {
        let shell = shell     // 办的过程中别让外壳先没了
        let r = shell.current
        if let s = r.answerInsert, case .note = s.look { r.answerInsert = nil }
        guard r.answerInsert == nil, canInsertAnswer(r) else { return }
        // 渲染后的字（行内的 ** ` 这些记号都去掉了；plain 只去了块级的）
        let text = AnswerMarkdown.flattened(AnswerMarkdown.render(r.conclusion).text).replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hook = shell.onInsert else {
            AgentCardShell.copy(text)
            shell.conclusion.copyButton.flash("已复制")
            return
        }
        let state = AgentAnswerInsertState(.busy("插入中…"))
        r.answerInsert = state
        Log.info("AI 卡片：写作类要求、没有草稿卡 → 整段回答插回发起时的输入框（\(text.count) 字）")
        shell.flush(animated: true)
        hook(text) { [weak self, weak r] outcome in
            guard let self, let r, r.answerInsert === state, !self.shell.isClosing else { return }
            let shell = self.shell
            switch outcome {
            case .inserted(let app, let elsewhere, let undo):
                state.look = .inserted(elsewhere ? "已插入到 \(app) 现在的输入框" : "已插入到 \(app)")
                state.undo = undo
            case .copied(let why):
                AgentCardShell.copy(text)
                state.look = .note("已复制，" + (why ?? "没找到能插入的地方"))
                DispatchQueue.main.asyncAfter(deadline: .now() + shell.timing.insertNote) { [weak self, weak r] in
                    guard let self, let r, r.answerInsert === state else { return }
                    let shell = self.shell
                    r.answerInsert = nil
                    shell.flush(animated: true)
                }
            }
            shell.flush(animated: true)
        }
    }

    func undoAnswerInsert() {
        let shell = shell     // 办的过程中别让外壳先没了
        let r = shell.current
        guard let state = r.answerInsert, case .inserted(let line) = state.look else { return }
        guard let undo = state.undo else { r.answerInsert = nil; shell.flush(animated: true); return }
        state.look = .busy("撤销中…")
        shell.flush(animated: true)
        undo { [weak self, weak r] ok in
            guard let self, let r, r.answerInsert === state else { return }
            let shell = self.shell
            if ok { r.answerInsert = nil } else {
                state.look = .inserted(line)
                shell.conclusion.undoButton.flash("没能撤销", color: AgentShellStyle.amber)
            }
            shell.flush(animated: true)
        }
    }

    /// 输入胶囊里说的「插进去」「就这么回」：按最近那张草稿卡的插入（这一轮的从后往前，再是带过来的）；没有草稿卡、但结论行能插 → 整段插。
    /// 返回 false = 不是这句话 / 没有能插的（照常发给 Agent）
    func handleLocalCommand(_ text: String) -> Bool {
        guard shell.editor.editingIndex == nil, !shell.isClosing, AgentInsertPhrases.isInsertCommand(text) else { return false }
        let r = shell.current
        for id in Array(r.order.reversed()) + r.carried {
            guard let c = r.cards[id], c.type == .draft, let st = r.states[id], st.dropped == nil, !st.stale,
                  let hit = AgentCardShell.keyedActions(c).first(where: { $0.action.kind == .insert && $0.action.tapkite != .undo }) else { continue }
            let (key, a) = hit
            shell.touched()
            if st.inserted?.undoable == true || !st.busy.isEmpty {
                Log.info("AI 卡片：说了「\(text)」→「\(c.title)」已经插过 / 正在插")
                return true
            }
            Log.info("AI 卡片：说了「\(text)」→ 按「\(c.title)」上的「\(a.title)」（本地做，不发给 Agent）")
            shell.presses.cardAction(id, key: key, action: a)
            return true
        }
        if r.answerInsert != nil || canInsertAnswer(r) {
            shell.touched()
            Log.info("AI 卡片：说了「\(text)」→ 结论行的插入（本地做，不发给 Agent）")
            insertAnswer()
            return true
        }
        return false
    }
}
