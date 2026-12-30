import Cocoa

/// 这一轮 Agent 的输出：流式文字（正文进结论、动手前说的进过程）、想法、工具行、待办、出错，跑起来和收尾；
/// 点卡片按钮回了一整段的升成正式的一轮。文字里的 tapkite 块交给 AgentCardCommands
final class AgentTurnOutput {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    let stream = AICardStream()
    var lastMessage: String?
    private(set) var running = false
    var stopping = false

    /// 这一轮最近一次出新的回答（开始跑也算；AgentShelf.now）和最近一次报工具调用：
    /// 在用工具、之后一直没出新的回答 = 在干活（长任务），手边的过几秒就收到右上角；只在想 / 在答的是快速回复，留在手边
    private(set) var replyAt = AgentShelf.now()
    private(set) var toolAt: CFTimeInterval = 0
    /// 在干活、没在回答：这一轮在跑、上次出回答之后又用了工具、也没在等你确认权限（等你的时候你正被问着，不收走）
    var executingQuietly: Bool { running && shell.permissions.pending.isEmpty && toolAt >= replyAt }

    func setMessage(_ markdown: String) {
        guard !shell.isClosing else { return }
        let r = shell.current
        if running { r.live = true }
        if markdown != lastMessage { replyAt = AgentShelf.now() }
        lastMessage = markdown
        let out = stream.feed(markdown)
        r.segments[r.segments.count - 1].prose = out.prose
        r.segments[r.segments.count - 1].raw = markdown
        shell.commands.apply(out.ops, to: r)
        noteReply(r, final: false)
        shell.scheduleFlush()
    }

    var recordedReply: String {
        let r = shell.current
        // 画布自检交回去改的那几句不算（记录里留原来那段回答）
        guard let seg = r.segments.last(where: { !$0.kind.isCanvasFix }) ?? r.segments.last else { return "" }
        var s = seg.prose.trimmingCharacters(in: .whitespacesAndNewlines)
        // 视图卡记 alt（没写就是标题）：复制、历史、朗读都用它
        let titles = seg.cardIDs.compactMap { r.cards[$0]?.plainText }.filter { !$0.isEmpty }
        if !titles.isEmpty { s += (s.isEmpty ? "" : "\n\n") + "（卡片：" + titles.joined(separator: "、") + "）" }
        return s
    }

    /// 记进对话记录、从记录重新打开时喂回 setMessage 的：结论那段正文 + 这一轮各段里的 tapkite 块（按到的先后）。
    /// 卡片按原来的先后重新出来（更新、撤回、回报照样生效）；你在卡片上做过的事另外记（cardStateRecords）
    var restorableReply: String {
        let r = shell.current
        let seg = r.segments.last(where: { !$0.kind.isCanvasFix }) ?? r.segments.last
        let prose = seg?.prose.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let blocks = r.segments.flatMap { AgentCardShell.tapkiteBlocks(in: $0.raw) }
        return ([prose] + blocks).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 插话后的第一句：写在过程块那一行下面；卡片上点的交回 Agent（没在运行时），回的那句写在过程块的灰字里
    private func noteReply(_ r: AgentShellRound, final: Bool) {
        guard let seg = r.segments.last else { return }
        switch seg.kind {
        case .interjection:
            // 插话下面写 Agent 接到这句以后说的第一段话（整段，边写边更新；它接着去调工具时定下来，见 cutProgress），证明它回应了、回应的是什么
            if let it = r.interjections.last, !it.replyDone, let s = AgentReplyText.replyText(seg.prose) { it.reply = s }
        case .cardAction(idle: true):
            if let s = AgentReplyText.firstSentence(seg.prose, complete: !final) { r.actionReply = s }
        default: break
        }
    }

    /// 一次新的工具调用开始了：这一段到现在写出来的正文算过程 —— 新写的那部分记成过程里的一行，结论从这里往后算
    private func cutProgress(_ r: AgentShellRound) {
        let i = r.segments.count - 1
        let seg = r.segments[i]
        let fresh = seg.after.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fresh.isEmpty else { return }
        r.segments[i].cutText = seg.prose
        let note = fresh.replacingOccurrences(of: "**", with: "")
        // 整段记下（不截断）：过程块里整段写出来，长的先折起来、点开看全文
        r.steps.append(AgentNoteView(style: .progress, text: note))
        // 插话后 Agent 说的第一段话到这里说完了（接着去动手了）：插话下面那行定成这一段
        if seg.kind == .interjection, let it = r.interjections.last, !it.replyDone {
            it.reply = note
            it.replyDone = true
        }
    }

    func setThought(_ text: String) {
        guard !shell.isClosing else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = shell.current
        if t.isEmpty && r.thought == nil { return }
        if running { r.live = true }
        if r.thought == nil {
            let v = AgentThoughtView()
            v.onToggle = { [weak self] in self?.shell.flush(animated: true) }
            r.thought = v
        }
        r.thought?.text = t
        shell.scheduleFlush()
    }

    @discardableResult
    func upsertTool(id: String, title: String, kind: AgentToolKind, status: String, detail: String?, images: [AgentToolImage], parent: String? = nil) -> Bool {
        guard !shell.isClosing else { return parent == nil }
        if running { shell.current.live = true }
        toolAt = AgentShelf.now()
        // 子 Agent 里的一步：挂在发起它的那一步下面（不是主 Agent 的一步，不算进几步、不切过程里的话）。
        // 已经当主 Agent 的一步排出来的（来的时候还没见过发起它的那一步）照旧在原处；发起它的那一步没见过就照常当一步
        if shell.rounds.last(where: { $0.toolInfo[id] != nil }) == nil,
           let s = shell.rounds.last(where: { $0.subParent[id] != nil }) ?? parent.flatMap({ p in shell.rounds.last { $0.toolInfo[p] != nil || $0.subParent[p] != nil } }) {
            // 子 Agent 里又开的子 Agent：都挂在最外面那一步下面
            let root = s.subParent[id] ?? parent.map { s.subParent[$0] ?? $0 } ?? ""
            let row: AgentToolRow
            if let existing = s.subSteps[root]?.first(where: { $0.toolID == id }) {
                row = existing
            } else {
                row = AgentToolRow(id: id)
                row.onToggle = { [weak self] in self?.shell.flush(animated: true) }
                s.subSteps[root, default: []].append(row)
                s.subParent[id] = root
            }
            row.update(title: title, kind: kind, status: status, detail: detail, images: images)
            shell.scheduleFlush()
            return false
        }
        let r = shell.rounds.last { $0.toolInfo[id] != nil } ?? shell.current
        let row: AgentToolRow
        if let existing = r.tools.first(where: { $0.toolID == id }) {
            row = existing
        } else {
            // 新的一次工具调用：这之前写出来的正文算过程（进度），过程里记一行，结论只留工具之后写的
            if r === shell.current { cutProgress(r) }
            row = AgentToolRow(id: id)
            row.onToggle = { [weak self] in self?.shell.flush(animated: true) }
            r.steps.append(row)
            r.toolOrder.append(id)
        }
        r.toolInfo[id] = AgentShellRound.ToolInfo(title: title, kind: kind, status: status)
        row.update(title: title, kind: kind, status: status, detail: detail, images: images)
        shell.scheduleFlush()
        return true
    }

    func dropTool(id: String) {
        guard !shell.isClosing else { return }
        // 子 Agent 里作废的一步：从发起它的那一步下面拿掉
        if let s = shell.rounds.last(where: { $0.subParent[id] != nil }), let root = s.subParent[id] {
            s.subSteps[root]?.removeAll { $0.toolID == id }
            if s.subSteps[root]?.isEmpty == true { s.subSteps[root] = nil }
            s.subParent[id] = nil
            shell.scheduleFlush()
            return
        }
        guard let r = shell.rounds.last(where: { $0.toolInfo[id] != nil }) else { return }
        r.steps.removeAll { ($0 as? AgentToolRow)?.toolID == id }
        r.toolOrder.removeAll { $0 == id }
        r.toolInfo[id] = nil
        shell.scheduleFlush()
    }

    func setPlan(_ items: [(content: String, status: String)]) {
        guard !shell.isClosing else { return }
        let r = shell.current
        if items.isEmpty {
            r.plan = nil
        } else {
            if r.plan == nil { r.plan = AgentPlanView() }
            r.plan?.items = items
        }
        shell.scheduleFlush()
    }

    func setRunning(_ on: Bool) {
        guard !shell.isClosing else { return }
        let changed = on != running
        let r = shell.current
        running = on
        if on && changed { replyAt = AgentShelf.now() }      // 新的一轮从这时算有没有快速回复
        if on {
            r.ended = nil
            r.stopped = false
        } else {
            r.ended = Date()
            if stopping { r.stopped = true }
            // 收尾：Agent 忘了写收尾 ``` 的末尾那块也照样解析
            if let last = lastMessage {
                let out = stream.finish(last)
                r.segments[r.segments.count - 1].prose = out.prose
                shell.commands.apply(out.ops, to: r)
            }
            noteReply(r, final: true)
            for i in r.segments.indices { r.segments[i].finished = true }
            shell.handoff.send(.turnEnded(stopped: r.stopped, at: CACurrentMediaTime()))
            // 没交给谁等回报的（旧的路子）：照旧当作办完了
            let tracked = Set(shell.handoffs.values.map { $0.cardId + "\u{1}" + $0.key })
            for (id, st) in r.states where !st.busy.isEmpty {
                let loose = st.busy.filter { !tracked.contains(id + "\u{1}" + $0) }
                guard !loose.isEmpty else { continue }
                st.busy.subtract(loose)
                if !r.stopped { st.done.formUnion(loose) }
            }
            if case .cardAction(idle: _) = r.segments.last?.kind, !r.stopped { r.actionDone = r.actionDone ?? "办好了" }
            // 这一轮结束时会话已经把没答的权限请求取消了：确认卡也收起（晚到的回答会话那边会忽略）。
            // TapKite 自己问的那种（keep：建 / 改 / 删自动任务）不收：出过一次——Agent 等了 45 秒先回了话、说「在旁边的卡片上点一下确认」，
            // 6 秒后这一轮结束，卡被当成「已取消」收走，任务没建成，用户照着它说的去点已经点不了了
            for id in r.permIDs where shell.permissions.pending[id] != nil && shell.permissions.pending[id]?.keep != true { shell.permissions.resolvePermission(id, optionId: nil, line: "已取消") }
            for t in r.tools + r.subSteps.values.joined() where t.isRunning { t.markInterrupted() }
            for i in r.interjections where i.reply == nil && r.stopped { i.reply = "停下了" }
            // 做完了：要你点了 / 滑了才算看过（你自己停下的不算新东西）
            if changed && !r.stopped { shell.seen = false }
        }
        stopping = false
        if !on { promoteActionSegment(r); shell.repair.flushRepairs() }
        if changed { shell.notifyStateChanged() }
        shell.flush(animated: true)
        if !on { shell.stage.scheduleBlockAudit("一轮结束") }
    }

    /// 刚因为点卡片按钮开了新的一轮（问题那句）：调用方取走、在对话记录里记成用户的一句（这一轮的回答照常 commit）
    var actionRoundQuestion: String?

    func takeActionRoundQuestion() -> String? { defer { actionRoundQuestion = nil }; return actionRoundQuestion }

    /// 刚升成正式一轮的那次卡片操作（问题那句）：调用方取走、记进对话记录（recordedReply / restorableReply 这时就是那一轮的）
    private var promotedQuestion: String?

    func takePromotedAction() -> String? { defer { promotedQuestion = nil }; return promotedQuestion }

    /// 没在跑的时候点了卡片上交回 Agent 的按钮，Agent 回了一整段（办完的结果、接下来怎么办）：这不是「回一句办好了」，是正式的一轮 ——
    /// 原来那一轮（连同它拍板之前的回答）掉进「往前 N 轮」，新一轮的问题是「在卡片「…」上点了「…」」，回答、卡片照这一段的原文重新放一遍
    /// （和从记录重新打开是同一条路）。只回一句的照旧留在原来那轮的过程块里
    private func promoteActionSegment(_ r: AgentShellRound) {
        guard r === shell.current, !r.stopped, r.errors.isEmpty, let seg = r.segments.last, seg.kind == .cardAction(idle: true),
              let label = seg.label, AgentShellRound.substantial(seg.prose), r.segments.count > 1 else { return }
        let raw = seg.raw
        r.segments.removeLast()
        r.actionDone = nil
        r.actionReply = nil
        shell.flow.startRound(label, byUser: false)
        let n = shell.current
        lastMessage = raw
        let out = stream.finish(raw)
        n.segments[n.segments.count - 1].prose = out.prose
        n.segments[n.segments.count - 1].raw = raw
        shell.commands.apply(out.ops, to: n)
        for i in n.segments.indices { n.segments[i].finished = true }
        n.ended = Date()
        promotedQuestion = label
        Log.info("AI 卡片：\(label) → Agent 回了一整段（\(out.prose.count) 字），算正式的一轮")
    }

    func showError(_ message: String) {
        guard !shell.isClosing else { return }
        let m = message.isEmpty ? "出错了" : message
        shell.current.errors.append(m)
        shell.current.steps.append(AgentNoteView(style: .error, text: m))
        shell.flush(animated: true)
    }

    func stop() {
        guard running, !stopping else { return }
        stopping = true
        shell.composer.refreshCapsule()
        shell.onStop?()
    }
}
