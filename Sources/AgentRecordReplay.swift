import Cocoa

/// 卡片上做过的事记成什么、从记录重新打开时一轮一轮放回去（规矩在 AICardReplay）
final class AgentRecordReplay {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 从记录重新打开、一轮一轮放回的这段时间（replay）：同一个 id 又报了一版、眼前还没拍过板时，问记录当时出没出更正卡（AICardReplay.recordedFix）
    var replayFix: ((String, AICardState, AgentShellRound) -> String?)?

    /// 每轮卡片上你做过的事（键：「第几轮/卡片 id」，什么都没做过的不记）
    func cardStateRecords() -> [String: AICardStateRecord] {
        var out: [String: AICardStateRecord] = [:]
        for (i, r) in shell.rounds.enumerated() {
            for (id, st) in r.states {
                let rec = AICardStateRecord(st)
                if !rec.isEmpty { out["\(i)/\(id)"] = rec }
            }
        }
        return out
    }

    /// 从记录重新打开：一轮一轮放回去（见 AgentCard.replay）
    func replay(_ turns: [AgentReplayTurn], states: [String: AICardStateRecord]) {
        guard !shell.isClosing else { return }
        // 一轮进行中你点了按钮、Agent 回报又更新了那张卡：当时出了更正卡，可点的按钮要到进下一轮之前才放回去 —— 照记录出（和关掉前一样）
        let replaced = AICardReplay.replacedIDs(turns.filter { !$0.user }.map(\.text))
        replayFix = { [unowned self] id, st, r in
            let i = self.shell.rounds.lastIndex { $0 === r } ?? self.shell.rounds.count - 1
            return AICardReplay.recordedFix(states["\(i)/\(id)"], id: id, puts: st.puts, replaced: replaced.contains(id), taken: { r.cards[$0] != nil })
        }
        shell.replaying = true
        var first = true
        // 这一轮里上一段回答的原文、下一段是不是接在插话后面（接在插话后面的只放新的部分，见 AICardReplay.increment）
        var lastReply: String?, afterInterject = false
        for t in turns {
            if t.user {
                // 进下一轮之前先把这几轮做过的事放回去：带到下一轮的卡按当时的样子挑（拍过板的留在原来那轮）。首问打开卡片时已放好。
                // 卡片上点按钮另开的、Agent 自己开的一轮：当时就不算你开口说了话（眼前没拍的决策卡照样等你），重放时也不算
                if first { first = false } else if t.interject {
                    // 插话：还是这一轮（卡片都在，不按「新的一轮最多带 8 张」挑），后面那段回答接着放进来
                    shell.flow.interject(t.text, steering: true)
                    afterInterject = true
                } else {
                    restoreCardStates(states)
                    if AICardReplay.notSaidByUser(t.text) { shell.flow.beginAgentRound(t.text) } else { shell.flow.appendUser(t.text) }
                    lastReply = nil
                    afterInterject = false
                }
            } else {
                shell.cardClock = t.date       // 卡片的「更新于」按这一轮当时的时间
                shell.output.setMessage(afterInterject ? lastReply.map { AICardReplay.increment(t.text, after: $0) } ?? t.text : t.text)
                lastReply = t.text
                afterInterject = false
                shell.cardClock = nil
            }
        }
        // 卡片上做过的事放回去（拍过的板、按完的、忽略 / 稍后 / 收起的），全部记成看过
        restoreCardStates(states)
        replayFix = nil
        shell.replaying = false
    }

    /// 从记录重新打开：把卡片上做过的事放回去，全部记成看过（不再标蓝点、不算新到）
    func restoreCardStates(_ records: [String: AICardStateRecord]) {
        guard !shell.isClosing else { return }
        for (key, rec) in records {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]), shell.rounds.indices.contains(i), let st = shell.rounds[i].states[String(parts[1])] else { continue }
            rec.apply(to: st)
        }
        for r in shell.rounds {
            for st in r.states.values {
                st.markSeen()
                st.arrivedLive = false
            }
        }
        shell.notifyStateChanged()
        shell.flush(animated: false)
    }
}
