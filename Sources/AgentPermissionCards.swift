import Cocoa

/// 权限确认：卡片栏顶上的确认卡，点了把结果交回调用方；换轮时还等着的跟过去，那一轮被换掉 / 拆走时作废
final class AgentPermissionCards {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// round：确认卡现在在哪一轮（新开一轮时跟过去，carryConfirms）；origin：它是哪一轮问的（改掉 / 拆走那一轮时才作废）
    var pending: [String: (round: AgentShellRound, origin: AgentShellRound, completion: (String?) -> Void, reject: String?, keep: Bool, trial: Bool)] = [:]
    private var permCount = 0

    /// 还在等你点的确认卡（TapKite 自己问的：建 / 改 / 删自动任务、正在试跑）跟到新的一轮，照旧排在最上面、照旧算等你确认。
    /// 卡片上的按钮、胶囊上的「等你确认」都只认眼前这一轮：出过一次——确认卡还等着，后台任务跑完 Agent 自己开了一轮，
    /// 卡留在上一轮：清单里没有它，阅读区里那张的按钮是灰的，点不了（以前那种排法里是整张不见了）
    func carryConfirms(into r: AgentShellRound) {
        func n(_ id: String) -> Int { Int(id.split(separator: "-").last ?? "") ?? 0 }
        for id in pending.keys.sorted(by: { n($0) < n($1) }) {
            guard let p = pending[id], p.round !== r, let c = p.round.cards[id], let st = p.round.states[id] else { continue }
            p.round.permIDs.removeAll { $0 == id }
            p.round.cards[id] = nil
            p.round.states[id] = nil
            r.cards[id] = c
            r.states[id] = st
            r.permIDs.append(id)
            pending[id]?.round = r
            Log.info("AI 卡片：确认卡「\(c.title)」还在等你点 → 跟到新的一轮")
        }
    }

    /// 第 index 轮和之后的要去掉了：这几轮里问的确认作废；更早问的、跟到了这几轮里的不作废，先放回留下的最后一轮
    func voidConfirms(from index: Int) {
        let gone = shell.rounds[index...]
        for (id, p) in pending where gone.contains(where: { $0 === p.round }) {
            if index > 0, !gone.contains(where: { $0 === p.origin }), let c = p.round.cards[id], let st = p.round.states[id] {
                let keep = shell.rounds[index - 1]
                keep.cards[id] = c
                keep.states[id] = st
                keep.permIDs.append(id)
                pending[id]?.round = keep
                continue
            }
            pending[id] = nil
            p.completion(nil)
        }
    }

    @discardableResult
    func askPermission(title: String, detail: String?, options: [(id: String, name: String, kind: String)],
                       outlivesRound: Bool = false, trial: Bool = false, rows: [(key: String, value: String)] = [],
                       completion: @escaping (String?) -> Void) -> ((String) -> Void)? {
        guard !shell.isClosing else { completion(nil); return nil }
        permCount += 1
        let id = "perm-\(permCount)"
        var c = AICard(id: id, type: .confirm, title: title.isEmpty ? "需要你确认" : title)
        c.note = trial && !options.contains(where: { $0.kind.hasPrefix("allow") }) ? "可取消" : "等你确认"
        // 给了几行「键：值」的（建 / 改 / 删自动任务）排成两列；别的照原样放一段字
        if !rows.isEmpty {
            c.kv = rows.map { AICardKV(key: $0.key, value: $0.value) }
        } else if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.body = detail
        }
        var primaryUsed = false
        c.actions = options.map { o in
            let allow = o.kind.hasPrefix("allow")
            let style: AICardActionStyle = trial ? .normal : (allow ? (primaryUsed ? .normal : .primary) : .tertiary)
            if allow { primaryUsed = true }
            return AICardAction(title: o.name, kind: allow ? .allow : .deny, style: style, done: allow ? "已允许" : "已拒绝", optionId: o.id)
        }
        if c.actions.isEmpty { c.actions = [AICardAction(title: "知道了", kind: .deny, style: .primary)] }
        let r = shell.current
        r.cards[id] = c
        r.states[id] = AICardState()
        r.permIDs.append(id)
        pending[id] = (r, r, completion, options.first { $0.kind == "reject_once" }?.id, outlivesRound, trial)
        shell.seen = false      // 等你确认：重新算一次没看过
        Log.info("AI 卡片：权限确认 → 卡片栏的确认卡「\(c.title)」")
        shell.notifyStateChanged()
        shell.flush(animated: true)
        guard trial else { return nil }
        return { [weak self] line in
            guard let self, self.pending[id]?.trial == true else { return }
            let shell = self.shell
            self.resolvePermission(id, optionId: nil, line: line, ended: true)
            shell.flush(animated: true)
        }
    }

    func declinePermissions() {
        for id in pending.keys.sorted() {
            resolvePermission(id, optionId: pending[id]?.reject, line: "已拒绝")
        }
        shell.flush(animated: true)
    }

    func resolvePermission(_ id: String, optionId: String?, line: String, ended: Bool = false) {
        guard let p = pending.removeValue(forKey: id), let st = p.round.states[id], let c = p.round.cards[id] else { return }
        let allowed = c.actions.first { $0.optionId == optionId && optionId != nil }?.kind == .allow
        st.usedAt = Date()
        st.usedLine = line
        // 过程里记一行（展开每一步时看得到）
        let note = ended ? AgentNoteView(style: .info, text: line) :
            AgentNoteView(style: allowed ? .allowed : .denied, text: (allowed ? "已允许（\(line)）：" : optionId == nil ? "已取消：" : "已拒绝（\(line)）：") + c.title)
        p.round.steps.append(note)
        p.completion(optionId)
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
        shell.notifyStateChanged()
    }

    /// 试跑中按 Esc 停止。普通权限的收起和关闭沿用原来的行为。
    @discardableResult func cancelTrialCards() -> Bool {
        let trials = pending.compactMap { $0.value.trial ? $0.key : nil }
        for id in trials { resolvePermission(id, optionId: pending[id]?.reject, line: "已取消") }
        if !trials.isEmpty { shell.flush(animated: true) }
        return !trials.isEmpty
    }
}
