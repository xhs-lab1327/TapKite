import Cocoa

/// 轮次：一问一答怎么往下走 —— 开新一轮（带哪些卡过去见 AgentRoundCarry）、插话、改之前那句退回去、拆出去、拿回留在前面几轮的卡
final class AgentRoundFlow {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    func appendUser(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shell.isClosing, !t.isEmpty else { return }
        if shell.output.running { interject(t, steering: true); return }
        startRound(t)
    }

    /// 不是用户说的一轮（后台任务跑完 Agent 自己接着做）：照常开新一轮，但不算「用户在对话里回应了决策卡」
    func beginAgentRound(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shell.isClosing, !t.isEmpty, !shell.output.running else { return }
        startRound(t, byUser: false)
    }

    /// 用户说了一句（新一轮 / 插话）：眼前那些看过、还没拍的决策卡，多半就是在说它们 —— 不再算「等你拍板」，等 Agent 来更新
    private func markTalked() {
        let r = shell.current
        var n = 0
        for id in r.allIDs where !r.permIDs.contains(id) {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, !st.talked, !st.isUnseen,
                  st.usedAt == nil, !st.isDecided, st.busy.isEmpty, st.dropped == nil, !st.stale, st.deckPending == nil, st.failed == nil else { continue }
            st.talked = true
            n += 1
        }
        // 交回去没办成、标了琥珀「重试」的也一样：你已经在对话里接着说了，不用再闪着催
        for h in shell.handoffs.values where h.phase == .failed {
            guard let st = shell.rounds.last(where: { $0.states[h.cardId] != nil })?.states[h.cardId], !st.talked, !st.isUnseen else { continue }
            st.talked = true
            n += 1
        }
        if n > 0 { Log.info("AI 卡片：你直接说了话，\(n) 张看过没拍的决策卡不再算等你拍板（等 Agent 更新）") }
    }

    func startRound(_ t: String, byUser: Bool = true) {
        if byUser { markTalked() }
        // 这一轮掉进「往前 N 轮」；它的卡片和状态留在轮次记录里；还在栏里的结果卡和没拍的决策卡带到新一轮
        let r = AgentShellRound(question: t)
        shell.live.settlePending(shell.current)
        // 卡片上点按钮另开的、Agent 自己开的一轮：没换话题，卡全部带过去（你打字开的最多 8 张）
        AgentRoundCarry.carry(from: shell.rounds, into: r, all: !byUser)
        shell.rounds.append(r)
        shell.permissions.carryConfirms(into: r)
        // 阅读区里正读着、这一轮没带过来的那张（你打字开的一轮最多带 8 张）：拿到这一轮，不然它的按钮按不动
        if shell.folderMode, let id = shell.folder.folderReading, r.cards[id] == nil { bringBack([id]) }
        shell.live.resetLive()
        shell.output.stream.reset()
        shell.output.lastMessage = nil
        shell.detailOpen = false
        shell.historyExpanded = nil
        shell.swapQuestion = true
        shell.flush(animated: true)
    }

    /// 你打字开的这一轮没带过来、留在上一轮的几张（还能带的、这一轮里没有的）：卡片栏写「还有 N 张留在上一轮」
    var leftBehindIDs: [String] { AgentRoundCarry.leftBehind(shell.rounds) }

    /// 把更早的轮里的几张拿回到眼前这一轮（卡片栏「还有 N 张留在上一轮 · 拿回来」；设置页里按了这张卡上交回 Agent 的按钮）：
    /// 和带过来的一样排在这一轮的卡后面、状态是同一个对象，记下拿回到第几轮（重新打开时照样在这一轮）。
    /// 这一轮已经有的、哪一轮都找不到的、不在栏里了的（撤回、过时、关掉、结束）不拿。返回拿回来的
    @discardableResult
    func bringBack(_ ids: [String]) -> [String] {
        guard !shell.isClosing else { return [] }
        let r = shell.current, index = shell.rounds.count - 1
        var got: [String] = []
        for id in ids where r.cards[id] == nil {
            guard let o = shell.rounds.last(where: { $0.cards[id] != nil }), let c = o.cards[id], let st = o.states[id], AICardReplay.isLive(st) else { continue }
            r.cards[id] = c
            r.states[id] = st
            r.carried.append(id)
            st.broughtBack.insert(index)
            got.append(id)
        }
        guard !got.isEmpty else { return [] }
        Log.info("AI 卡片：拿回了留在前面几轮的 \(got.count) 张（\(got.compactMap { r.cards[$0]?.title }.joined(separator: "、"))）")
        shell.notifyStateChanged()
        shell.flush(animated: true)
        return got
    }

    /// 最近那句插话「改成新对话」：从这个对话里拿掉那一行（调用方另开新对话、告诉 Agent 别管那句）
    var onSplitInterjection: (() -> Void)?

    func removeLastInterjection() {
        guard !shell.isClosing, let last = shell.current.interjections.last, last.splittable else { return }
        shell.current.interjections.removeLast()
        Log.info("AI 卡片：最近那句插话改成新对话 → 从这里拿掉")
        shell.flush(animated: true)
    }

    func interject(_ text: String, steering: Bool, splittable: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shell.isClosing, !t.isEmpty else { return }
        // 自动任务发回这份对话的插话不是你说的：眼前看过没拍的决策卡不因此变成不再催
        if !AICardReplay.notSaidByUser(t) { markTalked() }
        shell.current.interjections.append(AgentShellRound.Interjection(text: t, cut: !steering))
        shell.current.interjections.last?.splittable = splittable
        startSegment(.interjection)
        shell.flush(animated: true)
    }

    /// 新的一段回答从头累计（会话插话 / 新一轮都会把回答清零）
    func startSegment(_ kind: AgentShellRound.SegmentKind) {
        shell.output.stream.reset()
        shell.output.lastMessage = nil
        shell.current.segments.append(AgentShellRound.Segment(kind: kind))
    }

    func userText(at index: Int) -> String? { shell.rounds.indices.contains(index) ? shell.rounds[index].question : nil }

    func rewind(to index: Int, with text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shell.isClosing, shell.rounds.indices.contains(index), !t.isEmpty else { return }
        if shell.editor.editingIndex != nil { shell.editor.endEdit(restoreDraft: true) }
        // 被换掉的轮次里还在等确认的权限：一并作废（会话那边随后会被停止）
        shell.permissions.voidConfirms(from: index)
        shell.deck.cancelBatch()       // 改了之前说的话：还在撤销期里的那几件不交出去了
        shell.rounds.removeSubrange(index...)
        // 拿回到被换掉的那几轮的不再算（新的这一轮从头带）
        for x in shell.rounds { for st in x.states.values where st.broughtBack.contains(where: { $0 >= index }) { st.broughtBack = st.broughtBack.filter { $0 < index } } }
        let r = AgentShellRound(question: t)
        if let prev = shell.rounds.last { shell.live.settlePending(prev); AgentRoundCarry.carry(from: shell.rounds, into: r, all: false) }
        shell.rounds.append(r)
        shell.permissions.carryConfirms(into: r)
        shell.live.resetLive()
        shell.output.stream.reset()
        shell.output.lastMessage = nil
        shell.detailOpen = false
        shell.historyExpanded = nil
        shell.swapQuestion = true
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 「改成新对话」（4b）：去掉第 index 轮和之后的，不换上新的一句 —— 回到第 index - 1 轮做完时的样子
    /// （它的结论、卡片栏照旧；被拆走那轮里还在等确认的权限作废，撤销期里的不交出去）。首问那轮去不掉
    func dropRounds(from index: Int) {
        guard !shell.isClosing, index >= 1, index < shell.rounds.count else { return }
        if shell.editor.editingIndex != nil { shell.editor.endEdit(restoreDraft: true) }
        shell.permissions.voidConfirms(from: index)
        shell.deck.cancelBatch()
        shell.rounds.removeSubrange(index...)
        shell.live.resetLive()
        shell.output.stream.reset()
        shell.output.lastMessage = nil
        shell.detailOpen = false
        shell.historyExpanded = nil
        shell.swapQuestion = true
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    /// 这一轮是在别的窗口长按接进来的：过程块第一行写清楚带上了哪儿，能一键「改成新对话」
    func markContinued(_ via: AgentRoundVia) {
        guard !shell.isClosing else { return }
        shell.current.via = via
        shell.flush(animated: true)
    }
}
