// AICardProtocolLedger.swift — 账本：下一轮开头带给 Agent 的【卡片状态】【卡片栏】
import Foundation

/// 用户对卡片做了什么：下一轮开头带给 Agent（【卡片状态】），它就不用把前面的再说一遍。
/// 只报上次报过之后变了的卡；一张卡几十个字
final class AICardLedger {
    /// 每张卡上次报的那句
    private var reported: [String: String] = [:]

    init() {}

    /// 有变化返回「【卡片状态】cal「日历」：看过；meet「挑一个时间」：选了「周四 15:00」。」，没变化返回 nil
    func report(_ cards: [(AICard, AICardState)]) -> String? {
        var parts: [String] = []
        for (card, st) in cards {
            let p = Self.describe(card, st)
            guard reported[card.id] != p else { continue }
            reported[card.id] = p
            let t = AICardProtocol.clip(card.title.isEmpty ? card.plainText : card.title, 12)
            parts.append(card.id + (t.isEmpty ? "" : "「\(t)」") + "：" + p)
        }
        return parts.isEmpty ? nil : "【卡片状态】" + parts.joined(separator: "；") + "。"
    }

    /// 新对话：从头记
    func reset() { reported.removeAll() }

    /// 卡片栏里现在还摆着哪些卡（每次接着问都带全，不只是变了的）：Agent 才知道这一轮的回答要不要更新 / 撤回前面的。
    /// 【卡片状态】只报变化，用户没碰过的旧卡它就再也看不到；上一轮的卡又会带到这一轮接着摆着，内容过时了也没人改。
    /// 「【卡片栏】现在摆着 2 张：std「新评分标准」（view）、team「做成两套标准」（list，等用户拍板）。」；没有卡返回 nil
    static func inventory(_ cards: [(AICard, AICardState)]) -> String? {
        let items = cards.filter { $0.1.dropped == nil && !$0.1.stale && !$0.1.ignored && !$0.1.ended }.map { c, st -> String in
            let t = AICardProtocol.clip(c.title.isEmpty ? c.plainText : c.title, 16)
            let waiting = c.isDecision && !st.isDecided && st.busy.isEmpty
            return c.id + (t.isEmpty ? "" : "「\(t)」") + "（" + c.type.rawValue + (waiting ? "，等用户拍板" : "") + "）"
        }
        guard !items.isEmpty else { return nil }
        return "【卡片栏】现在摆着 \(items.count) 张：" + items.joined(separator: "、") + "。"
    }

    /// 一张卡在用户那边到哪一步了：没看过 / 看过 v<n> / 选了「…」 / 点了「…」 / 撤回了 / 用户点了忽略 / 已过时；
    /// 用户正在看旧版、新版或撤回还没换上的，后面再说一句
    static func describe(_ c: AICard, _ st: AICardState) -> String {
        var s = describeBase(c, st)
        if st.canvasLimited { s += "（一次最多 1 张画布：这张没画，只显示了 alt）" } else if let n = st.canvasNote, st.dropped == nil { s += "（\(n)）" }
        if st.pendingDrop != nil { return s + "（撤回还没收起：用户正在看这张）" }
        if st.pendingCard != nil { return s + "（新版还没换上：用户正在看旧的）" }
        return s
    }

    private static func describeBase(_ c: AICard, _ st: AICardState) -> String {
        func clip(_ s: String, _ n: Int) -> String { AICardProtocol.clip(s, n) }
        if st.dropped != nil { return st.droppedUnseen || st.removed ? "撤回了（用户没看过）" : "撤回了" }
        if st.ended, !st.stale { return "已结束（收起来了）" }
        if st.ignored, !c.isDecision { return "用户关掉了这张卡（收起来了；内容有更新、需要他再看时重新 put 同一个 id）" }
        if st.ignored { return "用户点了忽略（没拍板，这张关掉了；别再催，要做什么等用户说）" }
        let picked: (action: Int, option: AICardOption)? = st.picked.flatMap { p in
            c.options.indices.contains(p.option) ? (p.action, c.options[p.option]) : nil
        }
        let clickedKeys = st.done.sorted() + st.busy.subtracting(st.done).sorted() + (st.failedKey.map { st.done.contains($0) || st.busy.contains($0) ? [] : [$0] } ?? [])
        let clicked = clickedKeys.compactMap { c.action(for: $0)?.title }.map { clip($0, 12) }
        if st.stale {
            if let pk = picked { return "已过时（当时选了「\(clip(pk.option.title, 24))」）" }
            return clicked.isEmpty ? "已过时" : "已过时（当时点了「\(clicked.joined(separator: "」「"))」）"
        }
        var s: String
        if let pk = picked {
            let o = pk.option
            s = "选了「\(clip(o.title, 24))」"
            if o.actions.count > 1, o.actions.indices.contains(pk.action) { s += "→「\(clip(o.actions[pk.action].title, 12))」" }
        } else if !clickedKeys.isEmpty || st.failed != nil {
            s = clicked.isEmpty ? "点了按钮" : "点了「" + clicked.joined(separator: "」「") + "」"
        } else if st.talked {
            return "看过、没按按钮，之后直接在对话里说了话（TapKite 先不催他拍板了。他说的是在回应这张：照办，并把这张 resolve / 更新 / drop；说的是别的事、这张还要他拍板：把这张原样再报一遍，TapKite 就重新提醒他）"
        } else if st.seenVersion <= 0 {
            return "没看过"
        } else if st.seenVersion < st.version {
            return "看过 v\(st.seenVersion)，v\(st.version) 还没看"
        } else {
            return st.version > 1 ? "看过 v\(st.version)" : "看过"
        }
        if !st.busy.isEmpty {
            s += "，在办"
        } else if let f = st.failed {
            s += "，没成功（\(clip(f, 16))）"
        } else if let u = st.usedLine.map({ clip($0, 16) }), !u.isEmpty, !s.contains(u) {
            s += "（\(u)）"
        }
        return s
    }
}
