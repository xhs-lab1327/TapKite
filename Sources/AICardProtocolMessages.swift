// AICardProtocolMessages.swift — 交回 Agent 的隐藏消息：点了按钮、问做了吗、画布要改、卡片没画出来（没有状态）
import Foundation

extension AICardProtocol {
    /// 回报用的 id：卡片底部的按钮、选项里的按钮就用卡片 id（一张卡同一时间只有一件在办）；
    /// 行内按钮几行可能同时在办，用「卡片 id#r<i>:<j>」区分
    static func statusTarget(cardId: String, key: String) -> String {
        key.hasPrefix("r") ? "\(cardId)#\(key)" : cardId
    }

    /// status 回报的 id → 卡片 id + 按钮 key（没带 key = 整张卡）
    static func splitStatusTarget(_ id: String) -> (cardId: String, key: String?) {
        guard let h = id.lastIndex(of: "#"), id.index(after: h) < id.endIndex else { return (id, nil) }
        return (String(id[..<h]), String(id[id.index(after: h)...]))
    }

    /// 用户点了一个要 Agent 来做的按钮（kind == .agent；Agent 自己报的确认卡上的 allow / deny 也走这里——
    /// ACP 权限请求变来的确认卡带 optionId，走 ACP 的权限回复，不发这条）。extra：补充的话（比如草稿选了哪种语气）
    static func actionMessage(card: AICard, key: String, action: AICardAction, extra: String? = nil) -> String {
        var s = "【卡片操作】用户在" + cardName(card, key: nil) + "上" + clicked(card, key, action) + "。"
        if let e = extra.map(sentence), !e.isEmpty { s += "补充：\(e)。" }
        switch action.kind {
        case .agent, .allow, .edit: s += "请照做，做完用 status 报告 \(statusTarget(cardId: card.id, key: key)) 的结果（一句话）。"
        case .deny: s += "用户不同意，不要做这件事，也不用回 status。"
        case .local: s += "TapKite 已经在本地记下了，不用你做什么。"
        case .open, .copy, .insert: s += "TapKite 已经替用户做了，不用你做什么。"
        }
        return s
    }

    /// 一摞里 5 秒内连着拍的几件合成一条（只有一件时和 actionMessage 一样）。extras：每件补充的话（草稿换过语气），按顺序，可以短
    static func batchMessage(_ items: [(card: AICard, key: String, action: AICardAction)], extras: [String?] = []) -> String {
        func extra(_ n: Int) -> String? { extras.indices.contains(n) ? extras[n].map(sentence).flatMap { $0.isEmpty ? nil : $0 } : nil }
        if items.count == 1, let it = items.first { return actionMessage(card: it.card, key: it.key, action: it.action, extra: extra(0)) }
        let lines = items.enumerated().map { n, it -> String in
            var s = "\(n + 1). " + cardName(it.card, key: it.key) + clicked(it.card, it.key, it.action)
            if let e = extra(n) { s += "（补充：\(e)）" }
            switch it.action.kind {
            case .deny: s += "（不同意，不要做）"
            case .local, .open, .copy, .insert: s += "（TapKite 已处理，不用你做）"
            case .agent, .allow, .edit: break
            }
            return s
        }
        return "【卡片操作】用户一起拍板了 \(items.count) 件：\n" + lines.joined(separator: "\n")
            + "\n每做完一件就用 status 报告对应 id 的结果（一句话），不用等全部做完；已经做过的不要重做。"
    }

    /// 交回的事没回报、或者报了没成功：TapKite 2 / 5 / 10 秒后自动问一次（用户点「重试」也是这条）。
    /// 先问「做了吗」，Agent 去查了再决定，不会做两遍。几件同时到点的合成一条
    static func retryMessage(_ items: [(card: AICard, key: String, action: AICardAction)]) -> String {
        func one(_ it: (card: AICard, key: String, action: AICardAction)) -> String {
            let id = statusTarget(cardId: it.card.id, key: it.key)
            let t = clip(it.card.title, 24)
            let a = clip(it.action.title, 20)
            return (t.isEmpty ? "" : "「\(t)」") + "（id: \(id)" + (a.isEmpty ? "" : "，点的是「\(a)」") + "）"
        }
        let ask = "做了吗？没做就做；做了就只回报 status。"
        // 还在做的给一条出路（不然它只能在文字里说「稍后回报」，TapKite 收不到，接着问）
        let tail = "还在做（放到后台了、要等一阵）就回报 progress。回报要写在 tapkite 块里，只在文字里说不算。"
        if items.count == 1, let it = items.first { return "【卡片操作】" + one(it) + ask + tail }
        return "【卡片操作】这几件" + String(ask.dropLast()) + "（每件一个）：\n"
            + items.enumerated().map { "\($0.offset + 1). " + one($0.element) }.joined(separator: "\n") + "\n" + tail
    }

    /// 画布自检没过（TapKite 在离屏沙盒里跑了一遍，Agent 没有预览工具时）：报告原样带上，告诉它是哪张、怎么回。
    /// 不算用户的操作，不等 status、不自动重试；Agent 回一个同 id 的 put 就是改好的版本（再查一遍，最多 2 轮）
    static func canvasFixMessage(card: AICard, report: String) -> String {
        report + "\n这张是" + viewName(card) + "：照着改好，只重发这张卡的 tapkite 块（同一个 id、完整 html），文字回一句就够，不要另写文字版。"
    }

    /// 自检 2 轮还不行、用户点了「再画一次」：再要一版（轮数从头算）
    static func canvasRedrawMessage(card: AICard, reason: String?) -> String {
        let why = reason.map(sentence).flatMap { $0.isEmpty ? nil : "（\(clip($0, 60))）" } ?? ""
        return "【画布自检】重画：" + viewName(card) + "的画布上次没画成\(why)，用户点了「再画一次」。换个更简单、稳当的画法重画，"
            + "只重发这张卡的 tapkite 块（同一个 id、完整 html），文字回一句就够，不要另写文字版。"
    }

    /// 「视图卡「骑行路线」（id: route）」
    private static func viewName(_ c: AICard) -> String {
        let t = clip(c.title.isEmpty ? c.plainText : c.title, 24)
        return "视图卡" + (t.isEmpty ? "" : "「\(t)」") + "（id: \(c.id)）"
    }

    /// 「卡片「回复草稿」（id: reply）」；批量里写「「回复草稿」（id: 回报用的 id）」
    private static func cardName(_ c: AICard, key: String?) -> String {
        let id = key.map { statusTarget(cardId: c.id, key: $0) } ?? c.id
        let t = clip(c.title, 24)
        let name = t.isEmpty ? "（id: \(id)）" : "「\(t)」（id: \(id)）"
        return key == nil ? "卡片" + name : name
    }

    /// 点了什么：选项卡带上选的是哪个，列表带上是哪一行；冒号后是 Agent 写的 say，没写就带上卡片上写的
    private static func clicked(_ c: AICard, _ key: String, _ a: AICardAction) -> String {
        let head = key.first
        let i = key.dropFirst().split(separator: ":").first.flatMap { Int($0) }
        var s: String
        var shown: [String] = []
        if head == "o", let i, c.options.indices.contains(i) {
            let o = c.options[i]
            s = "选了「\(clip(o.title, 30))」，点了「\(clip(a.title, 20))」"
            shown = o.preview.isEmpty ? (o.sub.map { [$0] } ?? []) : o.preview.prefix(3).map { "\($0.key) \($0.value)" }
        } else if head == "r", let i, c.rows.indices.contains(i) {
            s = "「\(clip(c.rows[i].title, 30))」这一行点了「\(clip(a.title, 20))」"
            shown = c.rows[i].sub.map { [$0] } ?? []
        } else {
            s = "点了「\(clip(a.title, 20))」"
            shown = c.kv.prefix(3).map { "\($0.key) \($0.value)" }
        }
        if let say = a.say.map(sentence), !say.isEmpty {
            s += "：" + say
        } else if !shown.isEmpty {
            s += "（卡片上写的：" + shown.map { clip($0, 40) }.joined(separator: "；") + "）"
        }
        return s
    }

    // MARK: 文字小工具（账本也用）

    /// 看不懂的 tapkite 块交回 Agent 重写（隐藏消息【卡片没画出来】）：每块给 id（认得出的话）、哪里不对、原文开头
    static func repairMessage(_ items: [(id: String?, reason: String, raw: String)]) -> String {
        var lines = ["【卡片没画出来】你刚才写的 \(items.count) 个 tapkite 块 TapKite 解析不了，用户看不到\(items.count > 1 ? "这几张卡" : "这张卡")："]
        for (i, it) in items.enumerated() {
            let head = it.raw.replacingOccurrences(of: "\n", with: " ")
            lines.append("\(i + 1). " + (it.id.map { "id: \($0)，" } ?? "") + "原因：\(it.reason)。原文开头：\(head.count > 240 ? String(head.prefix(240)) + "…" : head)")
        }
        lines.append("只把\(items.count > 1 ? "这几张" : "这张")重写一遍：同一个 id，一个 ```tapkite 块里放合法的 JSON（键名和字符串中间不要断行），type 用说明里列的那几种，字段照说明写。不要重报别的卡，文字不用解释，一句都不写也行。")
        return lines.joined(separator: "\n")
    }

    /// 压成一行，超长截断
    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 去掉句末标点，方便后面接「。」
    static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "。.！!；;，,".contains(last) { t.removeLast() }
        return t
    }
}
