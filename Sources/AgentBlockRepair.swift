import Cocoa

/// 看不懂的卡片块：先放占位、这一轮结束后把原因和原文开头交回 Agent 重写一次
final class AgentBlockRepair {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 交回去重写过的（卡片 id，没有 id 的用原文开头）：每张只交一次，重写了还不行就算了
    private var repairAsked: Set<String> = []
    /// 这一轮结束时一起交回去的
    private var repairQueue: [(id: String?, reason: String, raw: String)] = []
    /// TapKite 先放的占位卡（「没画出来，正在重画」）：Agent 重报同一个 id 就换成真的
    var repairStubs: Set<String> = []
    static let repairMaxPerTurn = 3

    private static func jsonField(_ name: String, in raw: String) -> String? {
        guard let m = raw.firstMatch(of: try! Regex("\"\(name)\"\\s*:\\s*\"([^\"\\n]{1,80})\"")), let v = m.output[1].substring else { return nil }
        let t = v.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// 一个 tapkite 块解析不了：以前只记日志，用户对着「放在旁边的卡片里了」找不到卡，Agent 也不知道自己写坏了。
    /// 现在先放一张占位（认得出 id、栏里又没有这张时），这一轮结束后把原因和原文开头交回 Agent 重写一次；重写还不行就把占位改成说明。
    /// status / drop 这类指令写坏的不管（没有可重画的卡）；从记录重新打开时不交（cardClock 有值 = 在照着记录放）
    func noteBrokenBlock(raw: String, reason: String, in r: AgentShellRound) -> Bool {
        guard r === shell.current, shell.cardClock == nil, !raw.contains("\"op\"") || raw.contains("\"put\"") else { return false }
        let id = Self.jsonField("id", in: raw).map { r.resolve($0) }
        let key = id ?? String(raw.prefix(80))
        if repairAsked.contains(key) {
            // 重写了还是不行：占位改成说明，不再试
            guard let id, repairStubs.contains(id), let c = r.cards[id] else { return false }
            var c2 = c
            c2.status = "这张卡没画出来（\(reason)）"
            c2.statusWarn = true
            r.cards[id] = c2
            repairStubs.remove(id)
            Log.info("AI 卡片：「\(c.title)」重写了还是解析不了 → 留一行说明，不再试")
            return true
        }
        guard shell.onCardAction != nil, repairQueue.count < Self.repairMaxPerTurn else { return false }
        repairAsked.insert(key)
        repairQueue.append((id, reason, raw))
        guard let id, r.cards[id] == nil else { return false }     // 栏里已经有这张（是一次写坏的更新）：旧的留着
        var stub = AICard(id: id, type: .object, title: Self.jsonField("title", in: raw) ?? "卡片")
        stub.icon = "exclamationmark.triangle"
        stub.status = "这张卡没画出来，正在让 AI 重画…"
        stub.statusWarn = true
        r.order.append(id)
        r.states[id] = AICardState()
        r.states[id]?.updatedAt = Date()
        r.cards[id] = stub
        repairStubs.insert(id)
        shell.live.liveArrived(id, in: r)
        return true
    }

    /// 这一轮结束了：攒着的看不懂的块一起交回去（和画布自检同一条路：不算用户的一句话，回的不当结论）
    func flushRepairs() {
        guard !repairQueue.isEmpty else { return }
        let items = repairQueue
        repairQueue = []
        guard !shell.isClosing, !shell.current.stopped, shell.onCardAction != nil else { return }
        Log.info("AI 卡片：\(items.count) 个看不懂的 tapkite 块交回 Agent 重写")
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.shell.isClosing, !self.shell.output.running else { return }
            let shell = self.shell
            shell.canvas.sendCanvasFix(AICardProtocol.repairMessage(items))
        }
    }
}
