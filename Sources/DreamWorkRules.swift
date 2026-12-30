// 今天做了什么（纯函数）
import Foundation

enum DreamWorkRules {
    /// 一份对话的入口：开始时间、第一句的开头（去掉「接着聊这件」的标记）、记录在不在
    static func convRef(_ c: ConversationRecord, exists: Bool = true) -> DreamConvRef {
        let first = c.turns.first { $0.role == .user }?.text ?? c.title
        return DreamConvRef(id: c.id, started: c.started, opening: DreamText.line(MatterChat.plain(first), 16), exists: exists, updated: c.updated)
    }

    /// 那份对话里你花了多少分钟：相邻两句之间最多算 10 分钟（中间走开了不算）
    static func activeMinutes(_ c: ConversationRecord) -> Double {
        zip(c.turns, c.turns.dropFirst()).reduce(0) { $0 + min(max(0, $1.1.date.timeIntervalSince($1.0.date)), 600) } / 60
    }

    /// 要紧的程度（卡片和页面上默认摊开哪几件）：和要你接着办的事有关的 4、有结果的 3、你花的时间多（20 分钟以上或说了 4 句以上）2 / 有一点（5 分钟或 2 句）1、属于事项 1
    static func workWeight(_ w: DreamWork, _ convs: [ConversationRecord]) -> Int {
        var x = 0
        if w.todo != nil { x += 4 } else if w.result != nil { x += 3 }
        let mins = convs.map(activeMinutes).reduce(0, +)
        let said = convs.map { $0.turns.filter { $0.role == .user }.count }.reduce(0, +)
        if mins >= 20 || said >= 4 { x += 2 } else if mins >= 5 || said >= 2 { x += 1 }
        if w.matter != nil { x += 1 }
        return x
    }

    /// 摘录的编号（"01"、"01.md"、"1"）→ 第几份新对话；earlier/ 下的、认不出的为 nil
    static func digestIndex(_ raw: String, count: Int) -> Int? {
        let t = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.contains("earlier"), let n = Int(t.replacingOccurrences(of: ".md", with: "").filter(\.isNumber)), n >= 1, n <= count else { return nil }
        return n - 1
    }

    /// 今天做了什么的每件：模型交回的（摘录编号换成对话；对不上是哪次的不用）+ 没归进哪件的新对话各补一件。
    /// 兜底不编：「因为什么」用那次对话你的第一句话、「做了什么」用对话最后的结论，「为什么这么做」「结果和收益」漏了就是 nil（不显示那一行）；
    /// 写成空话的当没写。漏了、补了什么记进 notes（运行明细）。再算要紧的程度、挑出默认摊开的 limit 件、对上要你接着办的第几件
    static func workItems(_ given: [DreamHandback.Work], fresh: [ConversationRecord], todo: [DreamTodo], after: [String: Matter],
                          exists: (UUID) -> Bool, limit: Int, matterOf: (String?, ConversationRecord) -> (String, String)?,
                          notes: inout [String], withoutAgent: Bool = false, trivial: Set<UUID> = []) -> [DreamWork] {
        func usable(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !DreamWorkStory.isVague(t) else { return nil }
            return DreamText.whole(t)
        }
        func firstSaid(_ c: ConversationRecord) -> String {
            let u = c.turns.first { $0.role == .user }
            return "\(DreamText.shortFormatter.string(from: u?.date ?? c.started)) 你说：「\(DreamText.quote(MatterChat.plain(u?.text ?? c.title)))」"
        }
        func lastSaid(_ c: ConversationRecord) -> String {
            let a = c.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            return a.isEmpty ? DreamFactRules.facts(c).stopLine : "助手最后说：「\(DreamText.quote(a))」"
        }
        var out: [(DreamWork, [ConversationRecord])] = []
        var covered = Set<UUID>()
        for (i, g) in given.enumerated() {
            var convs: [ConversationRecord] = []
            for raw in g.convs { if let k = digestIndex(raw, count: fresh.count), !convs.contains(where: { $0.id == fresh[k].id }) { convs.append(fresh[k]) } }
            let name = g.title.map { "「\(DreamText.line($0, 20))」" } ?? "第 \(i + 1) 件"
            guard let first = convs.first else {
                notes.append("今天做了什么：交回的\(name)没对上是哪份对话（编号 \(g.convs.joined(separator: "、"))），没用")
                continue
            }
            convs.sort { $0.started < $1.started }
            var gaps: [String] = []
            let why = usable(g.why) ?? { gaps.append("因为什么"); return firstSaid(first) }()
            let did = usable(g.did) ?? { gaps.append("做了什么"); return lastSaid(convs.last ?? first) }()
            let choice = usable(g.choice)
            let result = usable(g.result)
            if choice == nil { gaps.append("为什么这么做") }
            if result == nil { gaps.append("结果和收益") }
            if !gaps.isEmpty { notes.append("今天做了什么\(name)：没写或写成空话的有 " + gaps.joined(separator: "、") + "（前两样用了原话和最后的结论，后两样不显示）") }
            if let m = g.matter, after[m] == nil { notes.append("今天做了什么\(name)：写的事项「\(m)」不存在，按相关对话归") }
            let m = matterOf(g.matter.flatMap { after[$0] != nil ? $0 : nil }, first)
            let w = DreamWork(title: g.title.map { DreamText.whole(MatterChat.plain($0)) } ?? DreamText.line(MatterChat.plain(first.title), 30), matter: m?.0, matterTitle: m?.1,
                              why: why, did: did, choice: choice, result: result, conversations: convs.map { convRef($0, exists: exists($0.id)) })
            covered.formUnion(convs.map(\.id))
            out.append((w, convs))
        }
        // 没归进哪件的新对话：一份补一件（照原话和最后的结论；另外两样不编）
        var missed: [String] = []
        for c in fresh where !covered.contains(c.id) {
            let m = matterOf(nil, c)
            out.append((DreamWork(title: DreamText.line(MatterChat.plain(c.title), 30), matter: m?.0, matterTitle: m?.1, why: firstSaid(c), did: lastSaid(c),
                                  conversations: [convRef(c, exists: exists(c.id))]), [c]))
            missed.append("「\(DreamText.line(MatterChat.plain(c.title), 16))」")
        }
        if !missed.isEmpty, !withoutAgent {
            notes.append("今天做了什么：\(missed.count) 份新对话没归进哪件（" + missed.joined(separator: "、") + "），按记录各补了一件，只写了因为什么、做了什么")
        }
        // 对上要你接着办的第几件、算要紧的程度、挑出默认摊开的几件
        var items = out.map { pair -> DreamWork in
            var w = pair.0
            if let i = todo.firstIndex(where: { t in w.conversations.contains { $0.id == t.conversation } }) { w.todo = i + 1 }
            // 对话都被判断成「不用接着办」的（打个招呼、试一下就停了）：不算进展，排最后、不摊开
            if !w.conversations.isEmpty, w.conversations.allSatisfy({ trivial.contains($0.id) }) { w.trivial = true; w.weight = 0 }
            else { w.weight = workWeight(w, pair.1) }
            return w
        }
        let ranked = items.indices.sorted { a, b in
            items[a].weight != items[b].weight ? items[a].weight > items[b].weight : (items[a].started ?? .distantPast) > (items[b].started ?? .distantPast)
        }
        for i in ranked.prefix(limit) { items[i].top = true }
        return items
    }

    /// 按事项分组：有要你接着办的那几组在前（按那几件的先后），再按最要紧的那件、事项原来的先后；不属于事项的归「其它」放最后；组内按时间。
    /// 今天有进度、却没有哪件工作归到它的事项也列一组（组头下面写一句它今天记了什么）
    static func workGroups(_ work: [DreamWork], today: [DreamMatterToday]) -> [DreamWorkGroup] {
        func byTime(_ a: DreamWork, _ b: DreamWork) -> Bool { (a.started ?? .distantPast) < (b.started ?? .distantPast) }
        var groups: [DreamWorkGroup] = []
        for m in today {
            let items = work.filter { $0.matter == m.id }.sorted(by: byTime)
            groups.append(DreamWorkGroup(matter: m.id, title: m.title, status: m.status, created: m.created, stage: m.stage, next: m.next,
                                         waitingOn: m.waitingOn, items: items, note: items.isEmpty ? m.change : nil))
        }
        // 归到了事项、但那件今天不在「有进展」里（少见）：照样按事项列一组
        for w in work where w.matter != nil && !groups.contains(where: { $0.matter == w.matter }) {
            groups.append(DreamWorkGroup(matter: w.matter, title: w.matterTitle ?? w.matter!, items: work.filter { $0.matter == w.matter }.sorted(by: byTime)))
        }
        let order = Dictionary(groups.enumerated().map { ($0.element.matter ?? "", $0.offset) }, uniquingKeysWith: { a, _ in a })
        groups.sort { a, b in
            // 有要你接着办的：按那几件在「要你接着办的」里的先后（读完上面一段往下看，先看到第 1 件那一组）
            let ta = a.items.compactMap(\.todo).min() ?? Int.max, tb = b.items.compactMap(\.todo).min() ?? Int.max
            if ta != tb { return ta < tb }
            let wa = a.items.map(\.weight).max() ?? -1, wb = b.items.map(\.weight).max() ?? -1
            if wa != wb { return wa > wb }
            return order[a.matter ?? ""] ?? 0 < order[b.matter ?? ""] ?? 0
        }
        let other = work.filter { $0.matter == nil }.sorted(by: byTime)
        if !other.isEmpty { groups.append(DreamWorkGroup(matter: nil, title: DreamReportLayout.otherGroup, items: other)) }
        return groups
    }

    /// 要你接着办的那句关键的话，模型没写时 TapKite 按记录给的：就是「为什么停了」，交回没办成的去掉卡片名，只留按了什么、为什么没成
    /// （「你在卡片「订这家酒店？」上点了「订这家」，没办成：满房了」→「点了「订这家」没办成：满房了」）
    static func keyLine(_ stop: String) -> String {
        guard let m = stop.firstMatch(of: #/点了「([^」]*)」，没办成：(.*)/#) else { return stop }
        return "点了「\(m.1)」没办成：\(m.2)"
    }

    /// 今天的关键变化，模型没写（或写成空话）时 TapKite 用的：当天最后一条有实际动作的进度；只去看了一眼的，写看到了什么；新记下、还没有进度的写一句
    static func fallbackChange(_ added: [MatterProgress], created: Bool) -> String {
        if let e = added.last(where: { !$0.isCheck }) { return DreamText.whole(e.text) }
        if let e = added.last {
            let found = e.text.range(of: "）：").map { String(e.text[$0.upperBound...]) } ?? e.text
            return "去看了一眼：" + DreamText.whole(found)
        }
        return created ? "新记下这件事" : "有进展"
    }
}
