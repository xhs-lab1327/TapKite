// AICardProtocolMerge.swift — 指令落到卡片上：同 id 更新（拍过板的出更正卡）、撤回、回报、在对话里定了、结束了。重放记录用（AICardReplay）
import Foundation

enum AICardMerge {
    /// 用户开口说新一轮：看过、还没拍的决策卡不再算等你拍板（外壳 markTalked）
    static func markTalked(_ r: AICardReplay.Round) {
        for id in r.allIDs {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, !st.talked, !st.isUnseen, st.usedAt == nil, !st.isDecided,
                  st.busy.isEmpty, st.dropped == nil, !st.stale, st.deckPending == nil, st.failed == nil else { continue }
            st.talked = true
        }
    }

    /// 一段回答里的指令落到这一轮（外壳 apply(_:to:) 里和卡片落在哪、状态怎么变有关的部分）。
    /// hint：同一个 id 又报了一版、重放出来还没拍过板时问记录当时出没出更正卡（recordedFix）
    static func apply(_ ops: [AICardOp], rounds: [AICardReplay.Round], now: Date, hint: (String, AICardState, AICardReplay.Round) -> String?) {
        guard let r = rounds.last else { return }
        for op in ops {
            switch op {
            case .put(let c): put(c, in: r, now: now, hint: hint)
            case .drop(let asked, let why): drop(asked, why: why, in: r)
            case .status(let target, let ok, let line): status(target, ok: ok, line: line, rounds: rounds)
            case .resolve(let asked, let pick, let line): resolve(asked, pick: pick, line: line, in: r, rounds: rounds, now: now)
            case .close(let asked, let line): close(asked, line: line, in: r, rounds: rounds, now: now)
            case .plan, .progress, .invalid:
                break
            }
        }
    }

    /// 回报、在对话里定了、结束了：找最近一轮里有这张卡的（带过来的卡和上一轮是同一个状态）
    private static func owner(_ id: String, _ rounds: [AICardReplay.Round]) -> (card: AICard, state: AICardState)? {
        guard let o = rounds.last(where: { $0.states[id] != nil }), let c = o.cards[id], let st = o.states[id] else { return nil }
        return (c, st)
    }

    /// 报了一张卡（新的，或者同一个 id 又一版）
    private static func put(_ card: AICard, in r: AICardReplay.Round, now: Date, hint: (String, AICardState, AICardReplay.Round) -> String?) {
        var c = card
        let asked = c.id
        c.id = r.resolve(c.id)
        if c.id != asked && c.replaces == nil { c.replaces = asked }
        // 新一轮报了同一个 id（或同一个标题）的卡：换掉带过来的那张
        if let i = r.carried.firstIndex(of: c.id) {
            r.carried.remove(at: i); r.cards[c.id] = nil; r.states[c.id] = nil
        }
        if r.cards[c.id] == nil, !c.title.isEmpty, let j = r.carried.firstIndex(where: { r.cards[$0]?.title == c.title }) {
            let old = r.carried.remove(at: j); r.cards[old] = nil; r.states[old] = nil
        }
        // 草稿卡的「复制」TapKite 自己加（重新打开时不知道是在哪问的，没有「插入到」）
        c = c.withInsertActions(target: nil, inserted: r.states[c.id]?.inserted)
        let landed: String
        if r.cards[c.id] == nil {
            let limited = AICardProtocol.canvasOverLimit(c, earlier: r.segment.compactMap { r.cards[$0] })
            let st = AICardState()
            st.updatedAt = now
            st.canvasLimited = limited
            r.order.append(c.id)
            r.states[c.id] = st
            r.cards[c.id] = c
            landed = c.id
        } else if let old = r.cards[c.id], let st = r.states[c.id], st.dropped == nil, !st.stale, !st.canvasLimited,
                  old.view?.canvas != nil, c.view?.canvas != nil {
            // 画布改了一版：重放时没查过，原地换上接着查（外壳 canvasPut）
            r.cards[c.id] = c
            landed = c.id
        } else {
            landed = update(c, in: r, now: now, hint: hint)
        }
        r.states[landed]?.puts += 1
        if !r.segment.contains(landed) { r.segment.append(landed) }
        if let old = c.replaces, old != landed, let st = r.states[old], !st.stale { st.stale = true }
    }

    /// 撤回
    private static func drop(_ asked: String, why: String?, in r: AICardReplay.Round) {
        let id = r.resolve(asked)
        guard let st = r.states[id], st.dropped == nil else { return }
        // 拍过板的留着标「已过时」；别的收进「用过的」（重放时都看过了）
        if AICardReplay.acted(st) { if !st.stale { st.stale = true; st.staleNote = why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要" } }
        else { st.dropped = why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要" }
    }

    /// 交回 Agent 的那件办完了 / 没办成
    private static func status(_ target: String, ok: Bool, line: String?, rounds: [AICardReplay.Round]) {
        // 重放时没有在等的交接：照记录里报的直接记（外壳 resolveStatus 没有 handoff 的那支）
        let (cid, key) = AICardProtocol.splitStatusTarget(target)
        guard let st = owner(cid, rounds)?.state else { return }
        let keys: Set<String> = key.map { Set([$0]) } ?? st.busy.filter { !$0.hasPrefix("r") }
        let text = trimmed(line)
        if ok {
            st.busy.subtract(keys)
            st.done.formUnion(keys)
            st.failed = nil; st.failedKey = nil; st.retryNote = nil; st.retried = 0
            if let text { st.statusLine = text; st.statusWarn = false; if st.usedAt != nil { st.usedLine = text } }
        } else {
            st.busy.subtract(keys)
            st.failed = text ?? "没成功"
            st.failedKey = keys.first
            if st.usedAt != nil { st.usedAt = nil; st.usedLine = nil; st.picked = nil }
        }
    }

    /// 你在对话里把这张定了
    private static func resolve(_ asked: String, pick: String?, line: String?, in r: AICardReplay.Round, rounds: [AICardReplay.Round], now: Date) {
        let id = r.resolve(asked)
        guard let o = owner(id, rounds) else { return }
        let st = o.state
        guard st.dropped == nil, !st.stale, st.usedAt == nil || st.ignored, st.busy.isEmpty, st.deckPending == nil else { return }
        resolveInTalk(o.card, st, pick: pick, line: line, now: now)
    }

    /// 这件事结束了
    private static func close(_ asked: String, line: String?, in r: AICardReplay.Round, rounds: [AICardReplay.Round], now: Date) {
        let id = r.resolve(asked)
        guard let st = owner(id, rounds)?.state, st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty, st.deckPending == nil else { return }
        st.ended = true
        st.ignored = false
        st.failed = nil; st.failedKey = nil; st.retryNote = nil
        st.usedAt = now
        st.usedLine = trimmed(line)
    }

    /// 用户在对话里把这张决策卡定了（外壳 resolveInTalk）：选项卡按 pick 记选了哪个，别的卡记主按钮按过，收进「用过的」
    private static func resolveInTalk(_ c: AICard, _ st: AICardState, pick: String?, line: String?, now: Date) {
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
        st.failed = nil; st.failedKey = nil; st.retryNote = nil
        st.usedAt = now
        st.usedLine = trimmed(line) ?? "对话里定了"
    }

    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// 同一个 id 又报了一版（外壳 liveUpdate 里重放走得到的分支）。返回新版落在哪张卡上（拍过板的是新的更正卡；
    /// 重放出来还没拍过板、记录说当时已经拍过板出了更正卡的也是，见 recordedFix）
    private static func update(_ c: AICard, in r: AICardReplay.Round, now: Date, hint: (String, AICardState, AICardReplay.Round) -> String?) -> String {
        let id = c.id
        guard let old = r.cards[id], let st = r.states[id] else { return id }
        func swapIn() {
            if old != c { st.archive(old, at: st.updatedAt) }
            r.cards[id] = c
            st.version += 1
            st.talked = false
            st.updatedAt = now
        }
        if st.ignored && !old.isDecision && st.dropped == nil && !st.stale {
            // 关掉了的结果卡又报上来：重新出来
            st.ignored = false; st.usedAt = nil; st.usedLine = nil
            swapIn()
            return id
        }
        if old == c && st.dropped == nil {
            st.talked = false            // 原样又报一遍 = 还没定，重新等你拍板
            return id
        }
        if st.dropped != nil && !st.stale {
            // 撤回了的又报上来：重新出来
            st.dropped = nil; st.removed = false; st.droppedUnseen = false
            swapIn()
            return id
        }
        let recorded = AICardReplay.acted(st) ? nil : hint(id, st, r)
        if AICardReplay.acted(st) || recorded != nil {
            // 拍过板：旧的标「已过时」，追加一张更正卡；之后这一轮再报旧 id 就是它
            st.stale = true
            var fix = c
            fix.id = recorded ?? AICardReplay.fixID(id, taken: { r.cards[$0] != nil })
            fix.replaces = id
            st.fixedBy = (fix.id, st.puts)
            r.alias[id] = fix.id
            r.order.append(fix.id)
            let fs = AICardState()
            fs.updatedAt = now
            fs.history = st.history
            fs.archive(old, at: st.updatedAt)
            r.states[fix.id] = fs
            r.cards[fix.id] = fix
            return fix.id
        }
        swapIn()
        return id
    }
}
