// 跨天的记账：没办完的事一直提醒，直到办完、判断过、或用户说不用了
import Foundation

/// 一份对话的记账（存在整理状态里，按对话 id）。at、facts 是记下时的样子：之后对话有了新的几轮，
/// 或者又冒出了没成功的交回，就是有了新进展，这条作废，按新的重新算
struct DreamCarryMark: Codable, Equatable {
    /// 记下时对话的 updated
    var at: Date
    /// 记下时 TapKite 算的还没收尾的事（Facts.lines）
    var facts: [String]
    /// 第一次列上日报的时间；nil = 还没列上过
    var shown: Date?
    /// 用户点「不用了」的时间
    var dismissed: Date? = nil
    /// 模型判断过、TapKite 认了的时间（办完了 / 不用接着办 / 和点过「不用了」的是同一件）
    var resolved: Date? = nil
    /// done / not_todo / dismissed
    var verdict: String? = nil
    /// 依据（日报里写的那句）
    var evidence: String? = nil
    /// 上次列上日报时模型写的四样（和标题、事项）：这一轮模型没交回这件时照它写，不退回成对话标题和最后一句
    var brief: DreamCarryBrief? = nil
}

/// 模型写过的一件没办完的事（列上日报那一刻的）
struct DreamCarryBrief: Codable, Equatable {
    var title: String
    var matter: String?
    var wanted: String
    var progress: String
    var stopped: String
    var resume: String
    /// 模型写下它的那一轮
    var at: Date
    /// 一句关键的话（以前记下的没有）
    var point: String? = nil
}

/// 清单里的一件
struct DreamCarryItem: Equatable {
    var conv: ConversationRecord
    var facts: DreamFacts
    /// 第一次列上日报的时间（对话没有新进展的这一版）；nil = 新出现的
    var shown: Date?
    /// 上次模型写的那几样（对话之后有了新进展也留着：标题沿用，别的要重新看）
    var brief: DreamCarryBrief? = nil
    /// brief 写下以后对话没动过：四样还作数
    var briefCurrent = false
    var isNew: Bool { shown == nil }
}

/// 模型的判断（TapKite 认了的）
struct DreamCarryVerdict: Equatable {
    var verdict: String
    var evidence: String
}

enum DreamCarryRules {
    /// 回看多少天：14 天外的对话当时的文件、网页、对方多半已经变了，回到那份对话也接不上，再提就是噪音
    static let lookbackDays = 14

    /// 这条记账还作数：对话之后没有新的几轮，也没冒出记账时没有的「没成功的交回」。
    /// 只看这两样：卡片状态里「等拍板 / 稍后」的分法会因为打开看了一眼而变（重新打开、收起、点开都会重记卡片状态），
    /// 那不是新进展——以前按全部事实比，点过「不用了」的打开看一眼又冒出来。对话记录的日期按秒存，差 1 秒以内算没动
    static func isCurrent(_ m: DreamCarryMark, _ c: ConversationRecord, _ f: DreamFacts) -> Bool {
        let fresh = f.lines.filter { $0.hasPrefix("没成功的交回") }
        return c.updated.timeIntervalSince(m.at) < 1 && Set(fresh).isSubset(of: Set(m.facts))
    }

    /// 这一轮要接上的没收尾的事，排好了先后（前几件给模型细看，其余按记录列出）：
    /// - 范围：回看范围里有过回答的对话（整理自己的、定时任务的不算）；点过「不用了」的、判断过的，之后没新进展就不算。
    /// - 事实（isOpen）成立的都带上；只有字面线索的（hasHints）：这一轮新更新的、或者之前列上过 / 收起来还没看过的才带上。
    /// - 先后：新出现的在前，同样新旧的按轻重、再按最近更新
    static func openItems(_ all: [ConversationRecord], marks: [String: DreamCarryMark], since: Date, now: Date, skip: Set<String>) -> [DreamCarryItem] {
        let horizon = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        var out: [DreamCarryItem] = []
        for c in all where c.updated > horizon && !skip.contains(c.app ?? "") && c.turns.contains(where: { $0.role == .assistant }) {
            let f = DreamFactRules.facts(c)
            guard f.isOpen || f.hasHints else { continue }
            let raw = marks[c.id.uuidString]
            let m = raw.flatMap { isCurrent($0, c, f) ? $0 : nil }
            if m?.dismissed != nil || m?.resolved != nil { continue }
            guard f.isOpen || c.updated > since || m != nil else { continue }
            out.append(DreamCarryItem(conv: c, facts: f, shown: m?.shown, brief: raw?.brief, briefCurrent: m?.brief != nil))
        }
        return out.sorted { a, b in
            if a.isNew != b.isNew { return a.isNew }
            if a.facts.weight != b.facts.weight { return a.facts.weight > b.facts.weight }
            return a.conv.updated > b.conv.updated
        }
    }

    /// 一轮正常结束后的记账：
    /// - 点过「不用了」的、判断过的：对话还在、还在回看范围里、没有新进展就一直留着。
    /// - 这一轮认了判断的：记下判断和依据，之后不再带（只在这一份日报里出现一次）。
    /// - 列上日报的（displayed）：记下第一次列上的时间（带过来的沿用原来的）。
    /// - 收起来的（held：只有字面线索、排在后面没给模型看的）：记一笔，还没列上过，下一轮接着排。
    /// - 别的都去掉：对话没了、出了回看范围、有了新进展、已经收尾了
    static func nextMarks(_ marks: [String: DreamCarryMark], all: [ConversationRecord], displayed: [DreamCarryItem], held: [DreamCarryItem],
                          verdicts: [UUID: DreamCarryVerdict], now: Date) -> [String: DreamCarryMark] {
        let horizon = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        var live: [String: ConversationRecord] = [:]
        for c in all { live[c.id.uuidString] = c }
        var out: [String: DreamCarryMark] = [:]
        for (k, m) in marks where m.dismissed != nil || m.resolved != nil {
            if let c = live[k], c.updated > horizon, isCurrent(m, c, DreamFactRules.facts(c)) { out[k] = m }
        }
        for (id, v) in verdicts {
            let k = id.uuidString
            guard let c = live[k] else { continue }
            let old = marks[k].flatMap { isCurrent($0, c, DreamFactRules.facts(c)) ? $0 : nil }
            out[k] = DreamCarryMark(at: c.updated, facts: DreamFactRules.facts(c).lines, shown: old?.shown, dismissed: old?.dismissed, resolved: now,
                               verdict: v.verdict, evidence: v.evidence)
        }
        for it in displayed {
            let k = it.conv.id.uuidString
            if out[k] == nil, live[k] != nil { out[k] = DreamCarryMark(at: it.conv.updated, facts: it.facts.lines, shown: it.shown ?? now, brief: it.brief) }
        }
        for it in held {
            let k = it.conv.id.uuidString
            if out[k] == nil, live[k] != nil { out[k] = DreamCarryMark(at: it.conv.updated, facts: it.facts.lines, shown: it.shown, brief: it.brief) }
        }
        return out
    }

    /// 点了「不用了」以后的记账：列上过的时间留着，记下这一刻对话的样子
    static func dismissing(_ marks: [String: DreamCarryMark], _ c: ConversationRecord, now: Date) -> [String: DreamCarryMark] {
        var out = marks
        let k = c.id.uuidString
        let f = DreamFactRules.facts(c)
        let shown = marks[k].flatMap { isCurrent($0, c, f) ? $0.shown : nil }
        out[k] = DreamCarryMark(at: c.updated, facts: f.lines, shown: shown, dismissed: now)
        return out
    }

    /// 撤销「不用了」的记账：只去掉点「不用了」的时间，别的照旧。这条记账要是已经作废了（之后有了新进展，见 isCurrent），
    /// 去不去掉都一样会再列出来；没点过「不用了」的不动
    static func undismissing(_ marks: [String: DreamCarryMark], _ id: UUID) -> [String: DreamCarryMark] {
        var out = marks
        let k = id.uuidString
        guard var m = out[k], m.dismissed != nil else { return out }
        m.dismissed = nil
        out[k] = m
        return out
    }

    /// 带过来的那件标什么（按日历天数算第一次列上是哪天）：「昨天提过」「12/1 起提过」
    static func carryLabel(shown: Date, now: Date) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: shown), to: cal.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "今天提过"
        case 1: return "昨天提过"
        default: return DreamDates.short(shown) + " 起提过"
        }
    }
}
