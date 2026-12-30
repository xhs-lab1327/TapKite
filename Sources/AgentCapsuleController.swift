import Cocoa

/// 输入胶囊：打字 / 只带东西 / 只写标注怎么发出去，发之前带上哪些隐藏内容，灰字和小标签跟着现在的样子刷新（写什么在 AgentCapsuleRules）
final class AgentCapsuleController {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    private var canSubmit: Bool { !shell.isClosing && shell.onFollowUp != nil && shell.sessionReady?() != false }

    private let ledger = AICardLedger()

    /// 上次排的时候输入胶囊多高（字多了折行长高；变了就重排）
    var capsuleHeight = M.capsule

    /// 接回失败后从记录重试，保留刚才在同一张卡里写下、尚未发送的内容。
    func recoverInput(from previous: AgentCardShell) {
        guard previous !== shell, previous.isClosing, !shell.isClosing,
              let conversationKey = shell.conversationKey, conversationKey == previous.conversationKey,
              shell.capsule.draft.length == 0, shell.bag.carried.isEmpty, shell.noteBook.notes.isEmpty else { return }
        let draft = previous.editingIndex == nil ? previous.capsule.draft : previous.editor.draftBeforeEdit
        shell.bag.carried = previous.carried.filter { !$0.pending }
        shell.capsule.setDraft(draft)
        shell.bag.nextCarryID = max(shell.bag.nextCarryID, (shell.bag.carried.map(\.id).max() ?? 0) + 1)
        shell.noteBook.notes = previous.noteBook.filledNotes
        refreshCapsule()
        if !shell.noteBook.notes.isEmpty { shell.scheduleFlush() }
    }

    /// 指的那一处还在看时按了发送：正等着它
    private var submitWaiting = false

    func submitFromCapsule(_ text: String, waited: Int = 0) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard canSubmit else { submitWaiting = false; refreshCapsule(); return }
        if waited == 0, submitWaiting { return }
        // 指的那一处还在看：等它一下（最多 2 秒），别话先发出去、东西落在后面
        if shell.editor.editingIndex == nil, shell.bag.carried.contains(where: { $0.pending }), waited < 20 {
            submitWaiting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.submitFromCapsule(text, waited: waited + 1) }
            return
        }
        submitWaiting = false
        var text = text
        // 句子里的小标签这时才换成字：等过的那一处取到了，编号才对得上
        if shell.editor.editingIndex == nil, !text.isEmpty { text = shell.bag.composedText() }
        if text.isEmpty {
            // 只写了标注：照样发（标注那几行由调用方用 takeNoteLines 接在后面）；只带了东西：替你说一句
            let ready = shell.bag.carried.filter { !$0.pending }
            if !ready.isEmpty && shell.noteBook.filledNotes.isEmpty {
                text = AgentCapsuleRules.defaultText(count: ready.count, files: ready.allSatisfy { $0.path != nil })
            } else if shell.noteBook.filledNotes.isEmpty { return }
        }
        shell.capsule.setText("")
        if shell.editor.editingIndex != nil { if !text.isEmpty { shell.editor.submitEdit(text) }; return }     // 改的是之前那句：空的不发（标注留着，随下一句）
        if !text.isEmpty, shell.insert.handleLocalCommand(text) { return }      // 「插进去」「就这么回」：本地按插入，不发给 Agent
        refreshCapsule()
        shell.onFollowUp?(text)
    }

    func hiddenContext(includeLedger: Bool) -> String? {
        var parts: [String] = []
        if !shell.noteBook.sentNotes.isEmpty {
            parts.append("【卡片标注】下面这句里「标注「…」」那几行是用户写在卡片上的：" + shell.noteBook.sentNotes.map { "「\($0.title)」（id: \($0.id)）" }.joined(separator: "、") + "。")
            shell.noteBook.sentNotes = []
        }
        if includeLedger {
            // 账本：这一轮的卡片（含带过来的；这一轮自己还没卡片时连上一轮的一起看），只报变了的
            var list = shell.current.cardStates
            if shell.current.order.isEmpty && shell.rounds.count > 1 {
                let seen = Set(list.map(\.0.id))
                list = shell.rounds[shell.rounds.count - 2].cardStates.filter { !seen.contains($0.0.id) } + list
            }
            if let l = ledger.report(list) { parts.append(l) }
            // 卡片栏里现在摆着的（这一轮的 + 带过来的）：每次带全，Agent 才知道要不要更新 / 撤回前面的
            let r = shell.current
            let shown = r.allIDs.filter { !r.permIDs.contains($0) }.compactMap { id in r.cards[id].flatMap { c in r.states[id].map { (c, $0) } } }
            if let inv = AICardLedger.inventory(shown.filter { $0.1.usedAt == nil }) { parts.append(inv) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    func refreshCapsule() {
        let shell = shell     // 办的过程中别让外壳先没了
        shell.bag.syncTokens()
        let noted = shell.noteBook.filledNotes
        let facts = AgentCapsuleFacts(
            listening: shell.listening, running: shell.output.running, hasText: shell.capsule.hasText, carrying: !shell.bag.carried.isEmpty,
            picking: shell.bag.picking, noted: noted.map(\.title), editing: shell.editor.editingIndex, revoicing: shell.editor.revoicing,
            holdRevoice: shell.editor.holdRevoice, rounds: shell.rounds.count, waitingPermission: !shell.permissions.pending.isEmpty,
            pendingReplacement: shell.pendingReplacement)
        shell.capsule.allowsEmptySubmit = facts.carrying || !noted.isEmpty
        shell.capsule.setMode(AgentCapsuleRules.mode(facts), running: shell.output.running, stopping: shell.output.stopping, canSubmit: canSubmit)
        shell.capsule.setTools(shown: shell.bag.canCarry, full: shell.bag.carryFull, picking: shell.bag.picking, busy: shell.listening || shell.onCarryTool == nil, fullHelp: AgentCarryBag.carryFullHelp)
        shell.capsule.setPlaceholder(AgentCapsuleRules.placeholder(facts))
        shell.capsule.setChips(AgentCapsuleRules.chips(facts))
        // 字多了折行、标签占了地方：输入胶囊要的高度变了 → 重排（卡片跟着长高 / 变矮）
        if shell.capsule.fittingHeight(forWidth: shell.sizer.columnWidth) != capsuleHeight { shell.scheduleFlush(animated: true) }
    }
}
