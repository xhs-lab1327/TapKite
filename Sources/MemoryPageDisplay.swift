// 记忆页要显示什么（纯函数）
import Foundation

enum MemoryDisplay {
    /// 日报卡上「看这条记忆」的键（记忆文件名 / cand:<候选名>）→ 记忆页里那一条；已经删掉了的为 nil
    static func item(forKey key: String, confirmed: [MemoryItem], candidates: [MemoryItem]) -> MemoryItem? {
        if key.hasPrefix("cand:") {
            let name = String(key.dropFirst(5))
            return candidates.first { $0.title == name }
        }
        return confirmed.first { $0.file == key || $0.file.map { ($0 as NSString).lastPathComponent } == key }
    }

    // MARK: 时间

    /// 今天 15:04 / 昨天 15:04 / 12月2日 15:04，不是今年的带年份
    static func when(_ d: Date, now: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let hm = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "今天 " + hm
        case 1: return "昨天 " + hm
        default:
            let md = "\(c.month ?? 0)月\(c.day ?? 0)日 " + hm
            return c.year == calendar.component(.year, from: now) ? md : "\(c.year ?? 0)年" + md
        }
    }

    /// 12月2日
    static func day(_ d: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    /// 左栏与详情使用相同的账本时间。没有记录时留空，不把最早的 git 快照当作写下时间。
    static func dateLabel(_ date: Date?, calendar: Calendar) -> String {
        guard let date else { return "" }
        let parts = calendar.dateComponents([.month, .day], from: date)
        return "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日"
    }

    static func firstDate(_ item: MemoryItem, sources: [String: [MemorySourceEntry]]) -> Date? {
        lifetime(item, sources: sources).first?.at
    }

    struct Origin: Equatable {
        let text: String
        let conversation: UUID?
    }

    /// 概要只给出初次写下的可核实来源。修改、推断和多个可能的对话留到历史逐条看。
    static func origin(_ item: MemoryItem, sources: [String: [MemorySourceEntry]], exists: (UUID) -> Bool) -> Origin? {
        if item.unlinked { return Origin(text: "未关联，无法核实原文件", conversation: nil) }
        return origin(lifetime(item, sources: sources), exists: exists)
    }

    static func origin(_ skill: MemorySkill, sources: [String: [MemorySourceEntry]], exists: (UUID) -> Bool) -> Origin? {
        origin(lifetime(skill, sources: sources), exists: exists)
    }

    private static func origin(_ life: Lifetime, exists: (UUID) -> Bool) -> Origin? {
        guard let entry = life.writer else {
            return life.uncertain ? Origin(text: "未关联，无法核实本次新增的来源", conversation: nil) : nil
        }
        guard let source = entry.origin else {
            guard let options = entry.candidates, !options.isEmpty else { return nil }
            return Origin(text: "\(count(options.count))个对话之一，可在历史中核对", conversation: nil)
        }
        let original = source.conversation.flatMap { exists($0) ? $0 : nil }
        let excerpt = source.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let label = excerpt.isEmpty ? kindWord(source.kind) : excerpt
        let gone = source.conversation != nil && original == nil
        return Origin(text: label + (gone ? "（原对话已不在记录中）" : ""), conversation: original)
    }

    struct Filter {
        let terms: [String]
        let onlyMissing: Bool
        let calendar: Calendar
        let sources: [String: [MemorySourceEntry]]

        init(query: String, onlyMissing: Bool, calendar: Calendar, sources: [String: [MemorySourceEntry]]) {
            self.terms = Self.normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
            self.onlyMissing = onlyMissing
            self.calendar = calendar
            self.sources = sources
        }

        private static func normalize(_ text: String) -> String {
            text.precomposedStringWithCompatibilityMapping.lowercased()
        }

        private func matches(_ fields: [String], keys: [String]) -> Bool {
            var text = fields
            for key in keys {
                for entry in sources[key] ?? [] {
                    let day = MemoryDisplay.dateLabel(entry.at, calendar: calendar)
                    text += [day, day.replacingOccurrences(of: " ", with: "")]
                    for origin in [entry.origin].compactMap({ $0 }) + (entry.candidates ?? []) {
                        text += [kindWord(origin.kind), origin.excerpt ?? "", origin.backend ?? ""]
                    }
                    text += (entry.basis ?? []).compactMap(\.excerpt)
                }
            }
            let haystack = Self.normalize(text.joined(separator: " "))
            return terms.allSatisfy { haystack.contains($0) }
        }

        func includes(_ item: MemoryItem) -> Bool {
            if onlyMissing && item.evidence.has { return false }
            if terms.isEmpty { return true }
            let fields = [item.title, item.summary, item.text, item.line, item.isCandidate ? "候选" : "已确认",
                          item.evidence.has ? "" : "缺少证据", categoryTitle(item)]
            return matches(fields + Array(item.evidenceTexts.values), keys: item.keys + item.lineage)
        }

        func includes(_ skill: MemorySkill) -> Bool {
            guard !onlyMissing else { return false }
            return terms.isEmpty || matches([skill.name, skill.summary, skill.text, skill.draft ? "技能草稿" : "已采用技能"], keys: skill.keys)
        }
    }

    static func clip(_ s: String, _ n: Int) -> String { MemoryCommitMessage.clip(s, n) }

    // MARK: 来源

    static func kindWord(_ k: MemorySourceOrigin.Kind) -> String {
        switch k {
        case .conversation: return "对话"
        case .dream: return "后台整理"
        case .task: return "自动任务"
        case .settings: return "设置页"
        }
    }

    static func symbol(_ k: MemorySourceOrigin.Kind) -> String {
        switch k {
        case .conversation: return "bubble.left"
        case .dream: return "moon.stars"
        case .task: return "clock"
        case .settings: return "gearshape"
        }
    }

    /// 几个（中文数字到十）
    static func count(_ n: Int) -> String {
        let words = ["零", "一", "两", "三", "四", "五", "六", "七", "八", "九", "十"]
        return n < words.count ? words[n] : "\(n)"
    }

    /// 来源一行
    struct SourceRow: Equatable, Identifiable {
        enum Kind: Equatable { case known, ambiguous, outside }
        struct Option: Equatable {
            var text: String
            var conversation: UUID?
        }
        var id: Int
        var kind: Kind
        var change: MemoryChangeKind
        var origin: MemorySourceOrigin.Kind?
        /// 对话 · 写下
        var title: String
        var when: String
        /// 用户当时说的那句（「…」）、自动任务那句话、设置页做了什么
        var excerpt: String?
        /// 后端 · 提交号；记录不在了的如实写
        var meta: String
        /// 能打开的那次对话（记录还在才有）
        var conversation: UUID?
        /// 分不清时：那几个对话各一行
        var options: [Option] = []
        var symbol: String
        /// 能撤销的这一次（这条自己的键、有提交号）
        var undo: MemorySourceEntry?

        /// 账本可以确认改动发生过，能否复核原话取决于留存的对话。设置页操作本就不产生对话。
        var sourceNote: String? {
            if origin == .settings || conversation != nil { return nil }
            if options.contains(where: { $0.conversation != nil }) {
                return kind == .ambiguous ? "来源待核对" : nil
            }
            return "依据不可核实"
        }
    }

    /// 一条记忆的来源：按时间先后（写下在前，再是之后每一次改动）。own：这条自己的键（能撤销）；lineage：候选那一段（只列）。
    /// 从候选升上来的：那次「移出候选」和「写下」并成一行「升进已确认」
    static func sourceRows(_ sources: [String: [MemorySourceEntry]], own: [String], lineage: [String] = [], now: Date, calendar: Calendar,
                           exists: (UUID) -> Bool) -> [SourceRow] {
        let ownSet = Set(own)
        let es = (own + lineage).flatMap { sources[$0] ?? [] }.sorted { $0.at < $1.at }
        // 升进已确认：候选那行删掉和记忆写下是同一次提交 / 一分钟内同一个来源，并成一行
        var promoted = Set<Int>(), merged = Set<Int>()
        for (i, e) in es.enumerated() where e.key.hasPrefix("mem:") && e.change == .added {
            if let j = es.indices.first(where: { j in
                let c = es[j]
                return !merged.contains(j) && c.key.hasPrefix("cand:") && !ownSet.contains(c.key) && c.change == .deleted
                    && sameTransition(c, e)
            }) {
                promoted.insert(i)
                merged.insert(j)
            }
        }
        var rows: [SourceRow] = []
        for (i, e) in es.enumerated() where !merged.contains(i) {
            let isOwn = ownSet.contains(e.key)
            let change = changeWord(e, own: isOwn, promoted: promoted.contains(i))
            let when = Self.when(e.at, now: now, calendar: calendar)
            let undo = isOwn && e.commit != nil && e.held != true ? e : nil
            var commitNote: String? = e.commit.map { "提交 \($0)" }
            if e.held == true { commitNote = "等后台整理结束一起提交" }
            if let o = e.origin {
                var meta: [String] = []
                if let b = o.backend, o.kind != .settings { meta.append(b) }
                var open: UUID?
                if let c = o.conversation {
                    if exists(c) { open = c } else { meta.append(o.kind == .dream ? "那次整理的记录已经不在了" : "那次对话的记录已经不在了") }
                } else {
                    switch o.kind {
                    case .task: meta.append("那次运行没有留对话记录")
                    case .conversation: meta.append("那次没有存对话记录")
                    case .dream: meta.append("那次整理没有存记录")
                    case .settings: break
                    }
                }
                if e.byTool == true { meta.append("几个对话同时在跑，按工具调用认的") }
                if let c = commitNote { meta.append(c) }
                // 后台整理改的：依据的那几次对话各一行，记录还在的能点开
                let basis = (e.basis ?? []).map { b in
                    SourceRow.Option(text: "依据 " + Self.when(b.at, now: now, calendar: calendar) + " 那次对话" + (b.excerpt.map { "「\(clip($0, 30))」" } ?? ""),
                                     conversation: exists(b.conversation) ? b.conversation : nil)
                }
                rows.append(SourceRow(id: i, kind: .known, change: e.change, origin: o.kind, title: "\(kindWord(o.kind)) · \(change)", when: when, excerpt: excerpt(o),
                                      meta: meta.joined(separator: " · "), conversation: open, options: basis, symbol: symbol(o.kind), undo: undo))
            } else if let cs = e.candidates, !cs.isEmpty {
                let opts = cs.map { o in SourceRow.Option(text: excerpt(o) ?? kindWord(o.kind), conversation: o.conversation.flatMap { exists($0) ? $0 : nil }) }
                rows.append(SourceRow(id: i, kind: .ambiguous, change: e.change, title: "\(count(cs.count))个对话之一 · \(change)", when: when, excerpt: nil,
                                      meta: (["当时这几个同时在跑，分不清是哪一个"] + (commitNote.map { [$0] } ?? [])).joined(separator: " · "),
                                      conversation: nil, options: opts, symbol: "questionmark.circle", undo: undo))
            } else {
                rows.append(SourceRow(id: i, kind: .outside, change: e.change, title: "TapKite 之外 · \(change)", when: when, excerpt: nil,
                                      meta: (["当时没有对话在跑，TapKite 没看到是谁改的（手动改的、别的程序改的都会这样）"] + (commitNote.map { [$0] } ?? [])).joined(separator: " · "),
                                      conversation: nil, symbol: "questionmark.square.dashed", undo: undo))
            }
        }
        return rows
    }

    /// 「写下」「改过」……候选那一段前面带「候选」；从候选升上来的写「升进已确认」
    static func changeWord(_ e: MemorySourceEntry, own: Bool, promoted: Bool = false) -> String {
        if e.key.hasPrefix("cand:") {
            switch e.change {
            case .added: return "记成候选"
            case .modified: return own ? "改过" : "改过候选"
            case .deleted: return own ? "删掉" : "移出候选"
            }
        }
        if promoted { return "升进已确认" }
        switch e.change {
        case .added: return "写下"
        case .modified: return "改过"
        case .deleted: return "删掉"
        }
    }

    /// 来源那一行的第二行：用户的话加引号；设置页的、后台整理的是一句说明，不加
    static func excerpt(_ o: MemorySourceOrigin) -> String? {
        guard let t = o.excerpt.map({ clip($0, 80) }), !t.isEmpty else { return nil }
        switch o.kind {
        case .conversation, .task: return "「\(t)」"
        case .settings, .dream: return t
        }
    }

    /// 历史保留所有行。摘要、列表日期与 AI 只能使用当前条目对应的新增。
    static func knowsWriter(_ sources: [String: [MemorySourceEntry]], own: [String], lineage: [String] = []) -> Bool {
        lifetime(sources, key: own.first, prior: lineage.first).writer != nil
    }

    static let unknownTitle = "来源不明"

    /// 账本里没有它是怎么写下的
    static func unknownDetail(hasLater: Bool) -> String {
        hasLater
            ? "TapKite 开始记来源之前它就在了，不知道最早是哪次对话写的。下面是之后看到的改动。"
            : "TapKite 没看到它是哪次对话写的：可能是 TapKite 开始记来源之前写的，也可能是在 TapKite 之外写的（手动改的、别的程序写的）。"
    }

    /// git 历史里的线索（推断，不当成事实）
    static func inferred(_ g: MemoryGitFirst?, now: Date, calendar: Calendar) -> String? {
        guard let g else { return nil }
        let d = day(g.date, calendar: calendar)
        let s = g.subject
        if s.hasPrefix("初始化记忆") { return nil }
        if s.hasPrefix("后台整理") { return "推断：多半是\(d)的后台整理写下的（记忆仓库里最早出现在那次整理的提交 \(g.commit)）。" }
        if s.hasPrefix("整理前快照") {
            return "推断：\(d)后台整理之前就有了，是那之前的某次对话或手动写下的（最早出现在提交「整理前快照」\(g.commit)，那次把之前一段时间没提交的改动一起收了进去）。"
        }
        if s.hasPrefix("升级前留下的改动") { return "推断：TapKite 开始记来源之前写下、一直没提交，\(d)才收进记忆仓库（提交 \(g.commit)）。" }
        if s.hasPrefix("设置页") { return "推断：\(d)在设置页里改的（提交「\(clip(s, 40))」\(g.commit)）。" }
        return "推断：记忆仓库里最早出现在 \(when(g.date, now: now, calendar: calendar)) 的提交「\(clip(s, 40))」（\(g.commit)）。"
    }

    /// 总数包含首次写下、升为已确认等记录，只有账本的修改项计入修改次数。
    static func sourceTrailing(_ rows: [SourceRow]) -> String {
        guard !rows.isEmpty else { return "" }
        let changes = rows.filter { $0.change == .modified }.count
        return "共 \(rows.count) 条" + (changes > 0 ? " · 修改 \(changes) 次" : "")
    }

    // MARK: 证据

    static func missingCount(_ items: [MemoryItem]) -> Int { items.filter { !$0.evidence.has }.count }

    static func noEvidenceTitle(_ item: MemoryItem) -> String { item.isCandidate ? "这条候选没有留证据" : "这条记忆没有留证据" }

    /// TapKite 知不知道这条是哪次写下的：知道、记录还在 · 知道、但那次的记录已经不在了 · 不知道
    enum WriterState: Equatable { case known, partial, recordGone, noRecord, unknown }

    static func writerState(_ sources: [String: [MemorySourceEntry]], item: MemoryItem, exists: (UUID) -> Bool) -> WriterState {
        guard let w = writer(sources, item: item) else { return .unknown }
        let convs = ([w.origin].compactMap { $0 } + (w.candidates ?? [])).compactMap(\.conversation)
        if convs.isEmpty { return .noRecord }
        // 需要对照多份记录时，少一份就不再直补，改为只读查找来源。
        let count = convs.filter(exists).count
        return count == convs.count ? .known : count == 0 ? .recordGone : .partial
    }

    /// 没有证据时详情里那几句
    static func noEvidenceLines(_ item: MemoryItem, state: WriterState) -> [String] {
        var out: [String] = []
        if item.isCandidate {
            out.append(item.evidence.missing.isEmpty
                       ? "记忆规则要求候选行里写明证据在哪（cases/ 下的一份文件：哪次对话、用户怎么说的、为什么这样记），这条没写，cases/ 里也找不到。"
                       : "候选行里写着证据在 \(item.evidence.missing.joined(separator: "、"))，但这个文件不在。")
        } else {
            out.append(item.evidence.missing.isEmpty
                       ? "记忆规则要求每条记忆在 cases/ 里配一份证据（哪次对话、用户怎么说的、为什么这样记），这条没找到。"
                       : "正文里写着证据在 \(item.evidence.missing.joined(separator: "、"))，但这个文件不在。")
        }
        switch state {
        case .known:
            out.append("TapKite 记下了它是哪次写下的：可以让 Agent 照那次的对话记录补一份；记录里找不到依据的，它会如实告诉你，由你决定删掉还是降成候选。")
        case .partial:
            out.append("TapKite 留了来源线索，但只找到部分对话。请先查找来源，再决定是否保留。")
        case .recordGone:
            out.append("TapKite 记下了它是哪次写下的，但那次的对话记录已经不在了。可以请 AI 查找来源，再由你决定是否保留。")
        case .noRecord:
            out.append("TapKite 留了来源线索，目前没有可核对的原对话。可以请 AI 查找来源，再由你决定是否保留。")
        case .unknown:
            out.append("TapKite 也不知道它是哪次对话写的。可以让 Agent 去翻记忆仓库的 git 历史和对话记录查一下，查到了再问你留不留。")
        }
        return out
    }

    enum EvidenceAction: Equatable { case backfill, investigate }

    /// 补证据要有材料：写下它的那次（或分不清的那几次之一）对话记录还在。不然只能去查
    static func evidenceAction(_ sources: [String: [MemorySourceEntry]], item: MemoryItem, exists: (UUID) -> Bool) -> EvidenceAction {
        writerState(sources, item: item, exists: exists) == .known ? .backfill : .investigate
    }

    /// 路径、候选名和技能名都能复用。每次删除以前的账本仍可查，不能用于下一次新增。
    struct Lifetime: Equatable {
        var first: MemorySourceEntry?
        var deleted: Date?
        var uncertain = false
        var writer: MemorySourceEntry? { first?.isUnknown == false ? first : nil }

        func clue(_ git: MemoryGitFirst?) -> MemoryGitFirst? {
            guard !uncertain, let git, deleted.map({ git.date > $0 }) ?? true else { return nil }
            return git
        }
    }

    static func lifetime(_ item: MemoryItem, sources: [String: [MemorySourceEntry]]) -> Lifetime {
        // 候选即使已有同名正文，也以 LEARNING 中那一行的账本为准。
        lifetime(sources, key: item.keys.first, prior: item.lineage.first)
    }

    static func lifetime(_ skill: MemorySkill, sources: [String: [MemorySourceEntry]]) -> Lifetime {
        let draft = MemoryKey.draft(skill.name)
        return lifetime(sources, key: skill.draft ? draft : MemoryKey.skill(skill.name), prior: skill.draft ? nil : draft)
    }

    private static func sameTransition(_ a: MemorySourceEntry, _ b: MemorySourceEntry) -> Bool {
        if let x = a.commit, let y = b.commit { return !x.isEmpty && x == y }
        guard let x = a.origin, let y = b.origin, x.kind == y.kind, abs(a.at.timeIntervalSince(b.at)) < 60 else { return false }
        if let id = x.conversation { return id == y.conversation }
        if let id = x.session, !id.isEmpty { return id == y.session }
        return x.kind == .settings && x.excerpt?.isEmpty == false && x.excerpt == y.excerpt
    }

    private static func lifetime(_ sources: [String: [MemorySourceEntry]], key: String?, prior: String?) -> Lifetime {
        // 账本按时间顺排；时间相同沿用落盘顺序。只认最近一次删除之后完整记录的新增。
        func cycle(_ entries: ArraySlice<MemorySourceEntry>) -> Lifetime {
            let cut = entries.lastIndex { $0.change == .deleted }
            let active = entries[(cut.map { $0 + 1 } ?? entries.startIndex)...]
            let deleted = cut.map { entries[$0].at }
            guard let first = active.first, first.change == .added else {
                return Lifetime(deleted: deleted, uncertain: deleted != nil)
            }
            // 文件和索引分两步写可能各记一次新增。来源不一致时不能区分旧条目和本次新增。
            if active.dropFirst().contains(where: { $0.change == .added && !sameTransition(first, $0) }) {
                return Lifetime(deleted: deleted, uncertain: true)
            }
            return Lifetime(first: first, deleted: deleted, uncertain: first.isUnknown && deleted != nil)
        }
        guard let key else { return Lifetime() }
        let own = cycle((sources[key] ?? [])[...])
        guard let first = own.first, let prior, let older = sources[prior] else { return own }
        // 只有同一次晋升或采用才能往前接。后续又出现同名候选，不得改变本次记忆的来源。
        let matches = older.indices.filter { i in
            older[i].change == .deleted && (own.deleted.map { older[i].at > $0 } ?? true)
                && sameTransition(older[i], first)
        }
        guard let i = matches.first else { return own }
        let previous = cycle(older[..<i])
        let deleted = [own.deleted, previous.deleted].compactMap { $0 }.max()
        guard matches.count == 1, let start = previous.first, start.at <= first.at,
              deleted.map({ start.at > $0 }) ?? true else {
            return Lifetime(deleted: deleted, uncertain: true)
        }
        return Lifetime(first: start, deleted: deleted, uncertain: start.isUnknown)
    }

    static func writer(_ sources: [String: [MemorySourceEntry]], item: MemoryItem) -> MemorySourceEntry? {
        lifetime(item, sources: sources).writer
    }

    /// 交给 Agent 时怎么称呼这一条
    static func itemRef(_ item: MemoryItem) -> String {
        item.isCandidate ? "\(AgentMemory.displayRoot)/memory/LEARNING.md 里的候选「\(item.title)」" : "记忆 \(AgentMemory.displayRoot)/memory/\(item.file ?? "?")（「\(item.title)」）"
    }

    /// 证据文件该叫什么
    static func caseName(_ item: MemoryItem) -> String {
        let stem = item.isCandidate ? item.title : (item.file.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 } ?? item.title)
        return "<那次对话的日期>-\(stem).md"
    }

    /// 「让 Agent 补一份证据」交给 Agent 的那段话：哪一条、TapKite 记下的来源（哪次、什么时候、用户说的那句、记录在哪），
    /// 照规则补；找不到依据就如实说、建议删掉或降为候选，由用户决定
    static func backfillPrompt(_ item: MemoryItem, writer w: MemorySourceEntry, recordPath: (UUID) -> String?, calendar: Calendar) -> String {
        let at = "\(day(w.at, calendar: calendar)) \(String(format: "%02d:%02d", calendar.component(.hour, from: w.at), calendar.component(.minute, from: w.at)))"
        func record(_ id: UUID) -> String { "对话记录 \(id.uuidString)" + (recordPath(id).map { "，文件在 \($0)" } ?? "") }
        var parts: [String] = []
        parts.append("\(itemRef(item))没有证据：" + (item.evidence.missing.isEmpty
            ? "\(AgentMemory.displayRoot)/memory/cases/ 下找不到它的证据\(item.isCandidate ? "，候选行里也没写证据在哪" : "")。"
            : "写着证据在 \(item.evidence.missing.joined(separator: "、"))，但这个文件不在。"))
        var where_: String
        if let o = w.origin {
            switch o.kind {
            case .dream:
                where_ = "TapKite 的记录：它是 \(at) 的后台整理写下的。" + (o.conversation.map { "整理记录是\(record($0))；那一轮依据的是哪几份对话，看整理记录里的卡片和说明，对话记录都在同一个目录下（文件名是对话 id）。" } ?? "")
            case .task:
                where_ = "TapKite 的记录：它是 \(at) 一次自动任务运行时写下的（任务：「\(clip(o.excerpt ?? "", 80))」）。" + (o.conversation.map { record($0) + "。" } ?? "")
            case .conversation, .settings:
                where_ = "TapKite 的记录：它是 \(at) 在一次对话里写下的" + (o.excerpt.map { "，用户那一轮说的是「\(clip($0, 120))」" } ?? "") + "。" + (o.conversation.map { record($0) + "。" } ?? "")
            }
        } else {
            let cs = w.candidates ?? []
            where_ = "TapKite 的记录：它是 \(at) 写下的，当时有\(count(cs.count))个对话同时在跑，是其中之一：\n"
                + cs.map { o in "- " + (o.excerpt.map { "「\(clip($0, 60))」" } ?? kindWord(o.kind)) + (o.conversation.map { "：" + record($0) } ?? "") }.joined(separator: "\n")
                + "\n先读这几份，认出是哪一次。"
        }
        parts.append(where_)
        parts.append("请读那份记录，照【记忆】的规则在 \(AgentMemory.displayRoot)/memory/cases/ 下补一份证据（文件名 \(caseName(item))）：当时的情况、用户的原话、为什么这样记。"
                     + (item.isCandidate ? "写好后把候选行里的证据路径改成它。" : "")
                     + "只写记录里真有的，不要编，也不要补想象的细节。")
        parts.append("记录里找不到这条的依据（用户没这么说过，或者意思不一样），就不要写证据：直接说明找不到，"
                     + (item.isCandidate ? "建议删掉这条候选" : "建议删掉这条，或者降回 LEARNING.md 当候选")
                     + "，等用户决定，先别动记忆。")
        return parts.joined(separator: "\n\n")
    }

    /// 「让 Agent 查一下来源」：TapKite 不知道是哪次写的（或者那次的记录已经不在了），交给 Agent 去查；只查不改，查到了问用户留不留
    static func investigatePrompt(_ item: MemoryItem, sources: [String: [MemorySourceEntry]], historyDir: String?, calendar: Calendar, now: Date) -> String {
        var parts: [String] = []
        let life = lifetime(item, sources: sources)
        let w = life.writer
        if let w {
            let at = when(w.at, now: now, calendar: calendar)
            var text = "\(itemRef(item))没有证据。TapKite 记下它是 \(at) 写下的"
            if let o = w.origin {
                let label = o.kind == .conversation ? "用户那一轮说的是" : "记录摘要"
                text += "（\(kindWord(o.kind))" + (o.excerpt.map { "，\(label)「\(clip($0, 120))」" } ?? "") + "）"
                text += o.conversation != nil ? "，但那次的对话记录已经不在了" : "，没有可核对的对话记录"
                if let session = o.session { text += "；后端那边的会话 id 是 \(session)" }
            } else if let options = w.candidates {
                text += "。当时有\(count(options.count))个对话同时进行，无法确定是哪一个写下的"
            }
            parts.append(text + "。")
        } else {
            parts.append("\(itemRef(item))没有证据，TapKite 也不知道它是哪次对话写下的：可能是 TapKite 开始记来源之前写的，也可能是在 TapKite 之外写的。")
        }
        if life.deleted != nil || life.uncertain {
            parts.append("只核对当前条目这一次新增的来源。先从账本和提交确认本次新增的边界，不能引用上一次删除之前的条目、同名旧候选或旧对话。分不清就停下并告诉我未关联。")
        }
        if let g = life.clue(item.gitFirst), !g.subject.hasPrefix("初始化记忆") {
            var clue = "线索：记忆仓库里它最早出现在 \(when(g.date, now: now, calendar: calendar)) 的提交 \(g.commit)「\(clip(g.subject, 60))」。"
            if g.subject.hasPrefix("整理前快照") || g.subject.hasPrefix("升级前留下的改动") { clue += "那次提交把之前一段时间没提交的改动一起收了进去，只能说明在那之前就有了。" }
            parts.append(clue)
        }
        let target = item.isCandidate ? "LEARNING.md（找这条候选是哪次加进来的）" : (item.file ?? "")
        var steps = "请帮忙查一下它是怎么来的，先只查、不改记忆：\n"
        steps += "- \(AgentMemory.displayRoot)/memory 的 git 历史：git log --follow -p -- \(target)，看是哪次提交加进来的、后来怎么改的；\n"
        steps += "- 那段时间的对话记录：\(historyDir ?? "TapKite 的对话记录目录")（一份对话一个 JSON，turns 里是每一轮），按时间找用户说过的相关的话；\n"
        steps += "- 后端自己的会话记录：Claude Code 的在 ~/.claude/projects/ 下，Codex 的在 ~/.codex/sessions/ 下。"
        parts.append(steps)
        parts.append("查到了：告诉用户是哪天、哪次对话、用户原话是什么，再问用户是保留并照【记忆】的规则补一份证据，还是删掉；用户说了再动手。查不到就直说查不到、查过哪些地方，不要猜。")
        return parts.joined(separator: "\n\n")
    }

    // MARK: 其它

    // 一套顺序同时用于左栏、键盘导航和统计。候选按确认状态单列，不重复计入分类。
    enum Category: String, CaseIterable {
        case user, feedback, project, reference, other

        init(type: String) { self = Self(rawValue: type) ?? .other }

        var label: (title: String, symbol: String, tone: DS.Tone) {
            switch self {
            case .user: return ("关于你", "person.fill", .violet)
            case .feedback: return ("偏好与纠正", "slider.horizontal.3", .accent)
            case .project: return ("项目", "folder.fill", .info)
            case .reference: return ("引用", "bookmark.fill", .ok)
            case .other: return ("其他", "tray.fill", .neutral)
            }
        }
    }

    struct Group: Identifiable {
        let id: Category
        let items: [MemoryItem]
    }

    static func groups(_ confirmed: [MemoryItem]) -> [Group] {
        let entries = Dictionary(grouping: confirmed, by: { Category(type: $0.type) })
        return Category.allCases.compactMap { category in
            entries[category].map { Group(id: category, items: $0) }
        }
    }

    static func categoryTitle(_ item: MemoryItem) -> String {
        item.isCandidate ? "候选" : Category(type: item.type).label.title
    }

    /// 去掉开头的 frontmatter（--- … ---），返回 (元信息, 正文)
    static func splitFrontmatter(_ text: String) -> (meta: [String: String], body: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("---") else { return ([:], t) }
        let lines = t.components(separatedBy: "\n")
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return ([:], t) }
        return (MemoryInventory.frontmatter(t), lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
