import SwiftUI

// MemoryPage.swift — 设置 · 记忆：后台整理的开关、~/tapkite/memory 里的记忆（已确认 / 候选）、~/tapkite/skills 里的技能（已采用 / 草稿）；
// 整理记录（日报、周报、事项）在「日报」页（DailyPage），这里只留一个入口。
// 每条记忆能看到它是哪次对话写下 / 改过的（来源账本，见 MemorySources），有没有证据（见 MemoryEvidence）、证据写了什么；
// 没有证据的在左栏标出来，详情里说清楚，给一个交给 Agent 的动作（来源已知：照那次的对话记录补证据；不明：去查来源）。
// 这里的删除、撤销都落到文件上，由来源账本当成设置页的一次操作提交 git，可以回滚。
// 要显示什么由 MemoryDisplay 的纯函数算；页面不认识 SettingsModel、Coordinator、MemoryDream，要跳的页、要打开的对话从 MemoryPageHost 交进来
// （测试能单独编、离屏画成 PNG）。

// MARK: - 数据

/// 一条记忆或候选（读一遍文件算好的，界面里不读文件）
struct MemoryItem: Identifiable, Equatable {
    enum Kind: Equatable { case memory, candidate }
    var id: String { (kind == .memory ? "m:" : "c:") + line }
    var kind: Kind
    var title: String
    var summary: String
    /// 记忆文件（相对记忆目录）；没有单独文件的候选为 nil
    var file: String?
    /// 索引 / LEARNING 里的原行（删除时按它去掉）
    var line: String
    /// frontmatter 的 type（user / feedback / project / reference）
    var type: String
    /// 文件全文
    var text: String
    var evidence: MemoryEvidence.Result
    /// 对上的证据文件 → 内容
    var evidenceTexts: [String: String] = [:]
    /// 账本里这条自己的键（能撤销的那几次在这些键下）
    var keys: [String]
    /// 也列出来、但不能单独撤销的：确认过的记忆从候选升上来之前那行候选的经过
    var lineage: [String] = []
    /// 没有账本记录时的线索：记忆仓库里最早收进它的提交
    var gitFirst: MemoryGitFirst?
    var unlinked = false

    var isCandidate: Bool { kind == .candidate }
}

struct MemorySkill: Identifiable, Equatable {
    var id: String { url.path }
    let name: String
    let summary: String
    let url: URL
    let draft: Bool
    var text: String = ""
    var keys: [String] { [MemoryKey.draft(name), MemoryKey.skill(name)] }
}

/// 记忆页的数据：在后台读好（reload），测试里直接 load + apply
final class MemoryStore: ObservableObject {
    struct Snapshot {
        var confirmed: [MemoryItem] = []
        var candidates: [MemoryItem] = []
        var skills: [MemorySkill] = []
        var activity: [Int] = Array(repeating: 0, count: 14)
        var caseCount = 0
        /// 账本：键 → 条目（按时间先后）
        var sources: [String: [MemorySourceEntry]] = [:]
    }

    @Published private(set) var confirmed: [MemoryItem] = []
    @Published private(set) var candidates: [MemoryItem] = []
    @Published private(set) var skills: [MemorySkill] = []
    /// 近 14 天每天改了几条记忆（从记忆目录的 git 记录算；最后一个是今天）
    @Published private(set) var activity: [Int] = Array(repeating: 0, count: 14)
    /// 证据（cases/）有几份
    @Published private(set) var caseCount = 0
    @Published private(set) var sources: [String: [MemorySourceEntry]] = [:]
    /// 异步快照完整到达后再处理日报或搜索传来的选中目标。
    @Published private(set) var revision = 0
    @Published var message: String?
    /// message 是不是没办成（撤销撤不回去之类）
    @Published var messageIsWarning = false

    let dir: URL
    let skillsDir: URL
    let draftsDir: URL
    /// 测试里关掉：不自己去读、不听账本的通知（数据由 apply 给）
    let live: Bool
    private let queue = DispatchQueue(label: "tapkite.memory-page", qos: .userInitiated)
    private var observer: NSObjectProtocol?
    private(set) var loading = false
    private var again = false

    init(dir: URL = AgentMemory.memoryDir, skillsDir: URL = AgentMemory.skillsDir, draftsDir: URL = AgentMemory.draftsDir, live: Bool = true) {
        self.dir = dir
        self.skillsDir = skillsDir
        self.draftsDir = draftsDir
        self.live = live
        if live {
            observer = NotificationCenter.default.addObserver(forName: MemorySources.didChange, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        }
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    /// 后台读一遍（git log、账本、每个文件），读完在主线程换上；读着的时候又要读就读完再来一次
    func reload() {
        guard live else { return }
        if loading { again = true; return }
        loading = true
        let (d, s, dr) = (dir, skillsDir, draftsDir)
        queue.async { [weak self] in
            let snap = Self.load(dir: d, skillsDir: s, draftsDir: dr)
            DispatchQueue.main.async {
                guard let self else { return }
                self.apply(snap)
                self.loading = false
                if self.again { self.again = false; self.reload() }
            }
        }
    }

    func apply(_ s: Snapshot) {
        confirmed = s.confirmed
        candidates = s.candidates
        skills = s.skills
        activity = s.activity
        caseCount = s.caseCount
        sources = s.sources
        revision += 1
    }

    /// 读一遍（任何线程）。git 不能用时活动图和线索是空的，别的照常
    static func load(dir: URL, skillsDir: URL, draftsDir: URL, now: Date = Date(), calendar: Calendar = .current) -> Snapshot {
        var s = Snapshot()
        let inv = MemoryInventory.read(dir)
        let ev = MemoryEvidence.check(inv)
        let folder = MemoryFolder(dir)
        let cases = folder?.child("cases")
        // 自定义样例目录不能从另一处默认仓库借用 git 历史。
        let ownRepo = folder != nil && dir.standardizedFileURL.path == AgentMemory.memoryDir.standardizedFileURL.path
        let git = ownRepo ? MemoryGitHistory.load() : nil
        func caseTexts(_ r: inout MemoryEvidence.Result) -> [String: String] {
            var out: [String: String] = [:]
            for f in r.files { out[f] = try? cases?.text(f) }
            r.files.removeAll { out[$0] == nil }
            return out
        }
        for (i, m) in inv.memories.enumerated() {
            let stem = m.file.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 }
            var evidence = m.unlinked ? MemoryEvidence.Result() : ev.memories[i]
            let texts = caseTexts(&evidence)
            s.confirmed.append(MemoryItem(kind: .memory, title: m.title, summary: m.summary, file: m.exists ? m.file : nil, line: m.line, type: m.type,
                                          text: m.text, evidence: evidence, evidenceTexts: texts,
                                          keys: m.unlinked ? [] : m.file.map { [MemoryKey.memory($0)] } ?? [],
                                          lineage: m.unlinked ? [] : stem.map { [MemoryKey.candidate($0)] } ?? [],
                                          gitFirst: m.file.flatMap { git?.files[$0] }, unlinked: m.unlinked))
        }
        for (i, c) in inv.candidates.enumerated() {
            var evidence = c.unlinked ? MemoryEvidence.Result() : ev.candidates[i]
            let texts = caseTexts(&evidence)
            s.candidates.append(MemoryItem(kind: .candidate, title: c.name, summary: c.summary, file: c.file, line: c.line,
                                           type: MemoryInventory.frontmatter(c.text)["type"] ?? "", text: c.text,
                                           evidence: evidence, evidenceTexts: texts,
                                           keys: c.unlinked ? [] : [MemoryKey.candidate(c.name)] + (c.file.map { [MemoryKey.memory($0)] } ?? []),
                                           gitFirst: git?.candidates[c.name], unlinked: c.unlinked))
        }
        s.skills = skills(in: skillsDir, draft: false) + skills(in: draftsDir, draft: true)
        s.caseCount = inv.cases.count
        if ownRepo { s.activity = activity(days: 14, now: now, calendar: calendar) }
        for e in MemoryLedger.read(dir) { s.sources[e.key, default: []].append(e) }
        for k in s.sources.keys { s.sources[k]?.sort { $0.at < $1.at } }
        return s
    }

    /// git log 里每天改过的记忆文件数（不算证据、索引以外的杂项）
    private static func activity(days: Int, now: Date, calendar cal: Calendar) -> [Int] {
        let out = AgentMemory.git("log", "--since=\(days).days", "--date=short", "--format=@%ad", "--name-only").out
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.calendar = cal; f.timeZone = cal.timeZone
        let today = cal.startOfDay(for: now)
        var counts = Array(repeating: 0, count: days)
        var day: Int?
        for line in out.components(separatedBy: "\n") {
            if line.hasPrefix("@") {
                day = f.date(from: String(line.dropFirst())).flatMap { cal.dateComponents([.day], from: $0, to: today).day }
            } else if let d = day, d >= 0, d < days, line.hasSuffix(".md"), !line.hasPrefix("cases/"), line != "MEMORY.md" {
                counts[days - 1 - d] += 1
            }
        }
        return counts
    }

    private static func skills(in dir: URL, draft: Bool) -> [MemorySkill] {
        guard let root = MemoryFolder(dir) else { return [] }
        let names = root.names.filter { !$0.hasPrefix("_") }.sorted()
        return names.compactMap { n in
            let u = dir.appendingPathComponent(n, isDirectory: true)
            guard let folder = root.child(n) else { return nil }
            let md: String
            do { md = try folder.text("SKILL.md") ?? "" } catch { return nil }
            let desc = md.components(separatedBy: "\n").first { $0.hasPrefix("description:") }
                .map { String($0.dropFirst("description:".count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) } ?? ""
            return MemorySkill(name: n, summary: desc, url: u, draft: draft, text: md.isEmpty ? "（没有 SKILL.md）" : md)
        }
    }

    // MARK: 操作（都落到文件上；来源账本把它当成设置页的一次操作记账、提交）

    /// 从最新索引中精确定位一行。别的条目可以改变，这条的名字、原行和正文必须仍匹配。
    private func removal(_ item: MemoryItem) throws -> [MemoryFolder.Edit] {
        guard !item.unlinked, let folder = MemoryFolder(dir) else { throw MemoryFolder.Failure.inaccessible }
        let index = item.isCandidate ? "LEARNING.md" : "MEMORY.md"
        guard let original = try folder.data(index), let text = String(data: original, encoding: .utf8)
        else { throw MemoryFolder.Failure.inaccessible }
        var lines = text.components(separatedBy: "\n")
        let matches = lines.indices.filter { i in
            let line = lines[i]
            guard line.trimmingCharacters(in: .whitespaces).hasPrefix("- ") else { return false }
            if item.isCandidate { return MemoryInventory.parseLearning(line).name == item.title }
            guard let file = item.file else { return line == item.line }
            return MemoryInventory.parseIndex(line).file?.caseInsensitiveCompare(file) == .orderedSame
        }
        guard let i = matches.first, matches.count == 1, lines[i].utf8.elementsEqual(item.line.utf8)
        else { throw MemoryFolder.Failure.changed }
        let source = item.isCandidate ? item.title + ".md" : MemoryInventory.parseIndex(lines[i]).file
        var edits: [MemoryFolder.Edit] = []
        if let source {
            guard MemoryFolder.memoryName(source) else { throw MemoryFolder.Failure.inaccessible }
            let body = try folder.data(source)
            guard item.file == (body == nil ? nil : source),
                  body == item.file.map({ _ in Data(item.text.utf8) }) else { throw MemoryFolder.Failure.changed }
            if !item.isCandidate {
                guard body != nil else { throw MemoryFolder.Failure.inaccessible }
                edits.append(.init(folder: folder, name: source, before: body, after: nil))
            }
        } else if item.file != nil {
            throw MemoryFolder.Failure.changed
        }
        lines.remove(at: i)
        edits.append(.init(folder: folder, name: index, before: original, after: Data(lines.joined(separator: "\n").utf8)))
        return edits
    }

    /// 预览或确认框打开期间，磁盘可能已经变化，而后台快照还没有送到页面。
    func matches(_ item: MemoryItem, lifetime: MemoryDisplay.Lifetime) -> Bool {
        guard !item.unlinked, !loading else { return false }
        guard live else { return true }
        guard (try? removal(item)) != nil else { return false }
        let keys = Set(item.keys + item.lineage)
        let ledger = MemoryLedger.read(dir).filter { keys.contains($0.key) }.sorted { $0.at < $1.at }
        let latest = Dictionary(grouping: ledger, by: \.key)
        guard MemoryDisplay.lifetime(item, sources: latest) == lifetime else { return false }
        let cases = MemoryFolder(dir)?.child("cases")
        return item.evidenceTexts.allSatisfy { file, text in (try? cases?.text(file)) == text }
    }

    /// 确认过的删文件和索引原行，候选只删 LEARNING 里的原行。
    func delete(_ item: MemoryItem, lifetime: MemoryDisplay.Lifetime? = nil,
                check: (MemoryFolder.Stage) throws -> Void = { _ in }) {
        let candidate = item.isCandidate
        let label = (candidate ? "候选" : "记忆") + "「\(item.title)」"
        defer { reload() }
        let current = MemoryDisplay.lifetime(item, sources: sources)
        guard lifetime == nil || lifetime == current, matches(item, lifetime: current) else {
            say("未删除，原文或来源可能已变化，请核对后重试。", warning: true)
            return
        }
        var failure: Error?
        MemorySources.shared.performing("删除" + label) {
            do {
                let edits = try removal(item)
                try MemoryFolder.apply(edits, check: check)
                return edits.map(\.name)
            } catch {
                failure = error
                return []
            }
        }
        if let failure { say("未删除，" + failure.localizedDescription, warning: true) }
        else { say(candidate ? "已删除候选「\(item.title)」" : "已删除「\(item.title)」") }
    }

    /// 撤销账本里的一次改动（只退这条记忆的那几处，别的不动；后来又改过就不动、如实说）
    func undo(_ e: MemorySourceEntry, title: String, calendar: Calendar = .current) {
        let when = MemoryDisplay.day(e.at, calendar: calendar)
        MemorySources.shared.revert(e, title: title) { [weak self] out in
            guard let self else { return }
            switch out {
            case .done:
                self.say("已撤销 \(when)那次对「\(title)」的改动（撤销本身也提交了一次，可以再撤回来）")
            case .conflict(let where_):
                self.say("撤不回去：\(where_.joined(separator: "、"))在那之后又改过。先看看现在的内容，要退回就手动改", warning: true)
            case .failed(let why):
                self.say("没撤销：\(why)", warning: true)
            }
            self.reload()
        }
    }

    func matches(_ skill: MemorySkill) -> Bool {
        let root = skill.draft ? draftsDir : skillsDir
        guard MemoryFolder.component(skill.name), !skill.name.hasPrefix("."), !skill.name.hasPrefix("_"),
              skill.url.path == root.appendingPathComponent(skill.name).path,
              let folder = MemoryFolder(root)?.child(skill.name) else { return false }
        do { return (try folder.text("SKILL.md") ?? "（没有 SKILL.md）").utf8.elementsEqual(skill.text.utf8) }
        catch { return false }
    }

    /// 采用技能草稿：移到 ~/tapkite/skills，再软链接给 Claude / Codex / Pi（已有同名的不覆盖）
    func adopt(_ s: MemorySkill) {
        guard s.draft, matches(s), MemoryFolder(skillsDir) != nil else {
            say("未采用，无法核实当前技能草稿。", warning: true)
            reload()
            return
        }
        let fm = FileManager.default
        let dest = skillsDir.appendingPathComponent(s.name, isDirectory: true)
        guard !fm.fileExists(atPath: dest.path) else { say("\(AgentMemory.displayRoot)/skills 里已经有「\(s.name)」，没有采用", warning: true); return }
        var moved: Error?
        MemorySources.shared.performing("采用技能「\(s.name)」") {
            do { try fm.moveItem(at: s.url, to: dest) } catch { moved = error }
            return [s.name]
        }
        if let moved { say("没移过去：\(moved.localizedDescription)", warning: true); return }
        let home = fm.homeDirectoryForCurrentUser
        var skipped: [String] = []
        for rel in [".claude/skills", ".codex/skills", ".pi/agent/skills"] {
            let dir = home.appendingPathComponent(rel, isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let link = dir.appendingPathComponent(s.name)
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil || fm.fileExists(atPath: link.path) { skipped.append("~/" + rel); continue }
            do { try fm.createSymbolicLink(at: link, withDestinationURL: dest) } catch { skipped.append("~/" + rel) }
        }
        reload()
        say("已采用「\(s.name)」" + (skipped.isEmpty ? "，Claude、Codex、Pi 都能用了" : "；\(skipped.joined(separator: "、")) 里已有同名的，没链接"))
        Log.info("记忆页：采用技能 \(s.name)" + (skipped.isEmpty ? "" : "（跳过 \(skipped.joined(separator: ","))）"))
    }

    /// 不要这份草稿：移到废纸篓
    func discard(_ s: MemorySkill) {
        guard s.draft, matches(s) else {
            say("未删除，无法核实当前技能草稿。", warning: true)
            reload()
            return
        }
        var failed: Error?
        MemorySources.shared.performing("不要技能草稿「\(s.name)」") {
            do { try FileManager.default.trashItem(at: s.url, resultingItemURL: nil) } catch { failed = error }
            return [s.name]
        }
        if let failed { say("没删掉：\(failed.localizedDescription)", warning: true) } else { say("「\(s.name)」已移到废纸篓") }
        reload()
    }

    func say(_ text: String, warning: Bool = false) {
        message = text
        messageIsWarning = warning
        Log.info("记忆页：" + text)
    }
}

// MARK: - 要显示什么（纯函数）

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

// MARK: - 页面

/// 要跳的页、要打开的对话、交给 Agent 的事：设置窗口给（这一页自己不认识 SettingsModel、Coordinator、MemoryDream）
struct MemoryPageActions {
    var runDream: () -> Void = {}
    /// 打开那次对话（放回屏幕上，和菜单栏「最近对话」一样）
    var openConversation: (UUID) -> Void = { _ in }
    /// 在对话记录页里看
    var showConversation: (UUID) -> Void = { _ in }
    /// 去「日报」页（整理记录、日报、周报、事项都在那里）
    var openDaily: () -> Void = {}
    /// 对话记录还在不在（删掉了、被挤出去了的不给点）
    var conversationExists: (UUID) -> Bool = { _ in true }
    /// 开一个对话交给 Agent（候选升级、补证据、查来源）
    var askAgent: (String) -> Void = { _ in }
    /// 一份对话记录的文件路径（交给 Agent 去读）
    var recordPath: (UUID) -> String? = { _ in nil }
    /// 对话记录的目录
    var historyDir: String? = nil
    /// 仅在用户准备查看或确认请求时读取，避免 SwiftUI 刷新页面时检查磁盘。
    var verifyHistoryDir: (() -> String?)? = nil
    var returnToReport: (() -> Void)? = nil
    var openReportSettings: (() -> Void)? = nil

    enum HistoryReference: Equatable {
        case records([UUID: String])
        case directory(String)

        var action: MemoryDisplay.EvidenceAction {
            switch self {
            case .records: return .backfill
            case .directory: return .investigate
            }
        }
    }

    func verifiedDirectory() -> String? {
        // 已提供动态验证时，失败不得退回之前缓存的路径。
        let path = verifyHistoryDir != nil ? verifyHistoryDir?() : historyDir
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return path
    }

    /// 预览和发送各核对一次。引了多份可能的记录时，不能只检查其中一份。
    func reference(for action: MemoryDisplay.EvidenceAction, writer: MemorySourceEntry?) -> HistoryReference? {
        switch action {
        case .investigate:
            return verifiedDirectory().map(HistoryReference.directory)
        case .backfill:
            guard let writer else { return nil }
            let origins = writer.origin.map { [$0] } ?? writer.candidates ?? []
            var paths: [UUID: String] = [:]
            for id in origins.compactMap(\.conversation) where paths[id] == nil {
                guard conversationExists(id), let path = recordPath(id), path.hasPrefix("/"),
                      !path.utf8.contains(0) else { return nil }
                paths[id] = path
            }
            return paths.isEmpty ? nil : .records(paths)
        }
    }
}

/// 日报「记忆的改动」那张卡上的「看这条记忆」（tapkite://memory/<键>）：先把设置窗口切到记忆页，再经它选中那一条（main.swift，照日报页的 DailyPageNavigator）
final class MemoryPageNavigator: ObservableObject {
    static let shared = MemoryPageNavigator()
    /// 记忆文件名（reply-style.md）或 cand:<候选名>；记忆页接住以后清掉
    @Published var target: String?
    @Published var selectedTarget: MemoryPage.Selection?
    @Published var query = ""
    var lastSelection: MemoryPage.Selection?
    var onlyMissing = false

    /// 只有快照可用后才取走请求。首次加载期间不能把「尚未读到」误认为「已删除」。
    func resolve(in store: MemoryStore) -> MemoryPage.Selection? {
        guard !store.live || (store.revision > 0 && !store.loading) else { return nil }
        let selected: MemoryPage.Selection?
        if let requested = selectedTarget {
            selectedTarget = nil
            target = nil
            switch requested {
            case .item(let id):
                selected = (store.confirmed + store.candidates).contains { $0.id == id } ? requested : nil
            case .skill(let id):
                selected = store.skills.contains { $0.id == id } ? requested : nil
            }
        } else if let key = target {
            target = nil
            selected = MemoryDisplay.item(forKey: key, confirmed: store.confirmed, candidates: store.candidates).map { .item($0.id) }
        } else {
            return nil
        }
        guard let selected else {
            store.say("没有找到这条记忆或技能，可能已经移除。", warning: true)
            return nil
        }
        query = ""
        onlyMissing = false
        lastSelection = selected
        return selected
    }
}

/// 后台整理的开关和状态
struct MemoryPageDream {
    var enabled: Binding<Bool>
    var hour: Binding<Int>
    var running = false
    var lastRun: Date?
    var keepHistory = true

    /// 保留用户的时间与开关偏好。是否会自动执行，还取决于记录保存。
    enum Schedule: Equatable {
        case disabled, paused, daily(Int)

        init(enabled: Bool, keepHistory: Bool, hour: Int) {
            if !enabled { self = .disabled }
            else if !keepHistory { self = .paused }
            else { self = .daily(hour) }
        }

        var status: String {
            switch self {
            case .disabled: return ReportScheduleCopy.disabled
            case .paused: return ReportScheduleCopy.paused
            case .daily(let hour): return String(format: "每天 %02d:00 后空闲时整理", hour)
            }
        }

        var explanation: String {
            switch self {
            case .daily: return ReportScheduleCopy.timing()
            case .paused: return status + "。" + ReportScheduleCopy.resume + ReportScheduleCopy.manual
            case .disabled: return status + "。" + ReportScheduleCopy.manual
            }
        }

        var active: Bool {
            if case .daily = self { return true }
            return false
        }
    }

    var schedule: Schedule { Schedule(enabled: enabled.wrappedValue, keepHistory: keepHistory, hour: hour.wrappedValue) }

    func label(compact: Bool) -> String {
        if running { return "正在整理…" }
        switch schedule {
        case .disabled: return compact ? "已关闭" : ReportScheduleCopy.disabled
        case .paused:
            let title = compact ? "暂停" : "自动整理暂停"
            return title + String(format: " · 计划 %02d:00", hour.wrappedValue)
        case .daily: return "后台整理"
        }
    }

    func status(now: Date, calendar: Calendar) -> String {
        if running { return "正在整理…" }
        guard schedule.active, let lastRun else { return schedule.status }
        return "上次整理 " + MemoryDisplay.when(lastRun, now: now, calendar: calendar)
    }

    func save(enabled on: Bool, hour h: Int) -> String {
        hour.wrappedValue = h
        enabled.wrappedValue = on
        let saved = Schedule(enabled: on, keepHistory: keepHistory, hour: h)
        return saved.active ? saved.status : saved.explanation
    }
}

/// 记忆、候选和技能共用本页筛选。左栏和右栏独立滚动，标题与搜索始终留在页顶。
struct MemoryPage: View {
    @ObservedObject var store: MemoryStore
    var dream: MemoryPageDream
    var actions: MemoryPageActions
    var clock: () -> Date
    var calendar: Calendar
    @ObservedObject private var navigator: MemoryPageNavigator
    @State private var selection: Selection?
    @State private var onlyMissing: Bool
    @State private var showHistory: Bool
    @State private var showDreamSettings = false
    @State private var beforeFilter: Selection?
    @State private var topRow: String?
    @State private var beforeFilterTop: String?
    @State private var showOverview = false
    @State private var pendingDelete: (item: MemoryItem, lifetime: MemoryDisplay.Lifetime)?
    @State private var pendingDiscard: MemorySkill?
    @State private var pendingUndo: (entry: MemorySourceEntry, title: String)?
    @State private var pendingRequest: Request?
    @State private var historyIssue: HistoryIssue?

    enum Selection: Hashable {
        case item(String), skill(String)

        // 与两个 ForEach 的原始 ID 一致，LazyVStack 才能定位尚未渲染的条目。
        var rowID: String {
            switch self {
            case .item(let id), .skill(let id): return id
            }
        }
    }
    private struct Request {
        let id = UUID()
        let item: MemoryItem
        let lifetime: MemoryDisplay.Lifetime
        let title: String
        let prompt: String
        var reference: MemoryPageActions.HistoryReference?
    }
    private struct HistoryIssue {
        let item: MemoryItem
        let directory: String?
        let retried: Bool
    }

    init(store: MemoryStore, dream: MemoryPageDream, actions: MemoryPageActions = MemoryPageActions(),
         selection: Selection? = nil, onlyMissing: Bool = false, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current,
         navigator: MemoryPageNavigator = .shared, showHistory: Bool = false) {
        self.store = store
        self.navigator = navigator
        self.dream = dream
        self.actions = actions
        self.clock = clock
        self.calendar = calendar
        self._selection = State(initialValue: selection ?? navigator.lastSelection)
        self._onlyMissing = State(initialValue: onlyMissing || navigator.onlyMissing)
        self._showHistory = State(initialValue: showHistory)
    }

    private var drafts: [MemorySkill] { store.skills.filter(\.draft) }
    private var missing: Int { MemoryDisplay.missingCount(store.confirmed) + MemoryDisplay.missingCount(store.candidates) }

    private struct Library {
        let groups: [MemoryDisplay.Group]
        let candidates: [MemoryItem]
        let skills: [MemorySkill]
        let ids: [Selection]
        init(store: MemoryStore, query: String, onlyMissing: Bool, calendar: Calendar) {
            let filter = MemoryDisplay.Filter(query: query, onlyMissing: onlyMissing, calendar: calendar, sources: store.sources)
            groups = MemoryDisplay.groups(store.confirmed.filter(filter.includes))
            candidates = store.candidates.filter(filter.includes)
            skills = store.skills.filter(filter.includes).sorted { $0.draft && !$1.draft }
            ids = (groups.flatMap(\.items) + candidates).map { .item($0.id) } + skills.map { .skill($0.id) }
        }
    }

    var body: some View {
        let library = Library(store: store, query: navigator.query, onlyMissing: onlyMissing, calendar: calendar)
        let selected = selection.flatMap { library.ids.contains($0) ? $0 : nil } ?? library.ids.first
        let page = GeometryReader { geo in
            let inset = DS.Workspace.inset(geo.size.width)
            let width = geo.size.width - 2 * inset
            VStack(alignment: .leading, spacing: 0) {
                header(width: width)
                    .frame(height: 36)
                    .padding(.top, DS.Workspace.top).padding(.bottom, DS.Workspace.headerGap)
                if let historyIssue { historyNotice(historyIssue) }
                else if let message = store.message { notice(message) }
                if showOverview {
                    overview.padding(.bottom, 16)
                }
                if store.live && store.revision == 0 {
                    ProgressView("正在读取记忆…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let selected {
                    HStack(alignment: .top, spacing: width < 720 ? 24 : 37) {
                        list(library, selected: selected, narrow: width < 730)
                            .frame(width: min(348, floor(width * 0.45)))
                        detail(selected).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    empty
                }
            }
            .padding(.horizontal, inset).padding(.bottom, 18)
        }
        .background(DS.Workspace.paper)
        .foregroundStyle(DS.Workspace.ink)
        .frame(minWidth: 0, idealWidth: 858, maxWidth: .infinity, minHeight: 0, idealHeight: 680, maxHeight: .infinity)
        .onAppear {
            store.reload()
            resolveNavigation()
        }
        .onChange(of: store.revision) { _, _ in
            dismissRemovedRequest()
            resolveNavigation()
        }
        .onChange(of: navigator.target) { _, target in if target != nil { resolveNavigation() } }
        .onChange(of: navigator.selectedTarget) { _, target in if target != nil { resolveNavigation() } }
        .onChange(of: dream.running) { _, running in if !running { store.reload() } }
        .onChange(of: store.message) { _, text in if text != nil { historyIssue = nil } }
        .onChange(of: selected) { old, id in
            if selection != id { showHistory = false }
            dismissRemovedRequest()
            if let old, store.message == nil {
                let missing: Bool
                switch old {
                case .item(let key): missing = !(store.confirmed + store.candidates).contains { $0.id == key }
                case .skill(let key): missing = !store.skills.contains { $0.id == key }
                }
                if missing { store.say("原条目已变化或移除，请查看最新列表。", warning: true) }
            }
            if let request = pendingRequest, id != .item(request.item.id) { pendingRequest = nil }
            if let issue = historyIssue, id != .item(issue.item.id) { historyIssue = nil }
            navigator.lastSelection = id
        }
        .onChange(of: onlyMissing) { _, value in navigator.onlyMissing = value }
        return confirmations(page)
    }

    // 三个确认框和它们的标题单独放：都接在 body 那一长串后面时，Swift 6.3（macOS 26 的命令行工具）推不出类型，编不过
    private var deleteTitle: String {
        guard let pending = pendingDelete else { return "" }
        return "删除「\(pending.item.title)」？"
    }
    private var discardTitle: String {
        guard let skill = pendingDiscard else { return "" }
        return "不要技能草稿「\(skill.name)」？"
    }
    private var undoTitle: String {
        guard let undo = pendingUndo else { return "" }
        let day: String = MemoryDisplay.day(undo.entry.at, calendar: calendar)
        return "撤销\(day)那次对「\(undo.title)」的改动？"
    }

    private func confirmations(_ page: some View) -> some View {
        page
        .confirmationDialog(deleteTitle,
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { pending in
            Button("删除", role: .destructive) { store.delete(pending.item, lifetime: pending.lifetime) }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("从记忆列表中移除这条内容。原对话会保留。")
        }
        .confirmationDialog(discardTitle,
                            isPresented: Binding(get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }),
                            presenting: pendingDiscard) { skill in
            Button("移到废纸篓", role: .destructive) { store.discard(skill) }
            Button("取消", role: .cancel) { pendingDiscard = nil }
        }
        .confirmationDialog(undoTitle,
                            isPresented: Binding(get: { pendingUndo != nil }, set: { if !$0 { pendingUndo = nil } }),
                            presenting: pendingUndo) { undo in
            Button("撤销这一次", role: .destructive) { store.undo(undo.entry, title: undo.title, calendar: calendar) }
            Button("取消", role: .cancel) { pendingUndo = nil }
        } message: { _ in
            Text("只退回那一次对这条记忆的改动，包括文件、索引行和一起写下的证据。后来又改过时会提示冲突。撤销本身也会记录一次。")
        }
    }

    private func resolveNavigation() {
        if let next = navigator.resolve(in: store) {
            beforeFilter = nil
            beforeFilterTop = nil
            onlyMissing = false
            select(next)
        }
    }

    private func dismissRemovedRequest() {
        guard let request = pendingRequest,
              !(store.confirmed + store.candidates).contains(where: { $0.id == request.item.id }) else { return }
        pendingRequest = nil
        store.say("原条目已变化或移除，请求未发送。", warning: true)
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: store.messageIsWarning ? "exclamationmark.triangle" : "checkmark.circle")
            Text(verbatim: text).font(DS.Workspace.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { store.message = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .foregroundStyle(DS.Workspace.accent)
        .padding(.bottom, 12)
        .task(id: text) {
            guard !store.messageIsWarning else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled && store.message == text { store.message = nil }
        }
    }

    private func historyNotice(_ issue: HistoryIssue) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
            Text(issue.retried ? "仍未发送。请先确认记录目录和原文件已恢复，再重新核对。"
                               : "无法核实对话记录，未发送。请核对记录文件和目录。")
                .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let path = issue.directory {
                Button("在访达中显示") {
                    // 文件可能已被替换。只定位重新核实过的上级目录，不打开冲突文件。
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    guard actions.verifiedDirectory() == path, MemoryFolder(url) != nil else {
                        historyIssue = HistoryIssue(item: issue.item, directory: nil, retried: true)
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Button("重新核对") {
                let action = MemoryDisplay.evidenceAction(store.sources, item: issue.item, exists: actions.conversationExists)
                askEvidence(issue.item, action: action)
            }
            Button { historyIssue = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 12)
    }

    private func toggleEvidenceFilter() {
        if onlyMissing {
            onlyMissing = false
            if let beforeFilter { select(beforeFilter) }
            beforeFilter = nil
            if let row = beforeFilterTop {
                DispatchQueue.main.async { topRow = row }
            }
            beforeFilterTop = nil
        } else {
            beforeFilter = selection ?? navigator.lastSelection
            beforeFilterTop = topRow
            onlyMissing = true
        }
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: width < 710 ? 6 : 12) {
            WorkspaceHeading("记忆")
            if let back = actions.returnToReport {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        if width >= 760 { Text("返回事项与日报") }
                    }
                }.fixedSize().accessibilityLabel("返回事项与日报").help("返回事项与日报")
            }
            Spacer(minLength: 0)
            Button {
                if let open = actions.openReportSettings { open() }
                else { showDreamSettings = true }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                    Text("整理设置")
                }
                .frame(height: 34).contentShape(Rectangle())
            }
            .fixedSize().accessibilityLabel("整理设置").help(dream.schedule.explanation)
            .accessibilityIdentifier("memory.schedule")
            .popover(isPresented: $showDreamSettings, arrowEdge: .bottom) {
                MemorySchedule(dream: dream) { enabled, hour in
                    let message = dream.save(enabled: enabled, hour: hour)
                    showDreamSettings = false
                    store.say(message)
                }
            }
            if missing > 0 || onlyMissing {
                Button(action: toggleEvidenceFilter) {
                    HStack(spacing: 5) {
                        Image(systemName: onlyMissing ? "xmark.circle.fill" : "line.3.horizontal.decrease.circle")
                        Text("缺少证据 \(missing)")
                    }
                    .padding(.horizontal, 9).frame(height: 31)
                    .foregroundStyle(onlyMissing ? DS.Workspace.accent : DS.Workspace.secondary)
                    .background(onlyMissing ? DS.Workspace.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DS.Workspace.line))
                }
                .fixedSize().accessibilityIdentifier("memory.missing")
                .accessibilityLabel(onlyMissing ? "清除缺少证据筛选" : "只看缺少证据的 \(missing) 条记忆")
                .accessibilityAddTraits(onlyMissing ? .isSelected : [])
            }
            Menu {
                Button(showOverview ? "收起统计" : "记忆统计") { showOverview.toggle() }
                Divider()
                Button("现在整理", action: actions.runDream).disabled(dream.running)
                Button("查看日报", action: actions.openDaily)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(DS.Workspace.secondary).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("更多记忆操作").help("统计与整理记录")
            WorkspaceSearchField(placeholder: "搜索记忆、来源或原话", text: $navigator.query)
        }
        .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
    }

    // MARK: 概览

    private var overview: some View {
        GeometryReader { geo in
            overviewCards(compact: geo.size.width < 620)
        }
        .frame(height: typeSegments.count > 5 ? 178 : 158)
    }

    private func overviewCards(compact: Bool) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            // 构成：环形图 + 图例（窄的时候只留环形图）
            DSChartCard(title: "记忆构成") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: typeSegments, centerLabel: "条记忆")
                        .frame(width: 88, height: 88)
                    if !compact { DSLegend(items: typeSegments, spacing: typeSegments.count > 4 ? 3 : DS.Space.s) }
                }
            }
            .frame(width: compact ? 122 : 248)
            .dsAppear(0)

            // 活跃：近 14 天柱状图
            DSChartCard(title: "近 14 天改动", trailing: "共 \(store.activity.reduce(0, +)) 处") {
                DSBarChart(values: store.activity, startLabel: dayLabel(daysAgo: store.activity.count - 1), height: 74)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)

            // 状态：证据、没有证据（点了只看这些）、草稿、整理
            VStack(alignment: .leading, spacing: DS.Space.m) {
                // 三个数各带一点内边距（「没有证据」选中时的底色不贴着旁边的数），整排往外挪回去，和下面的字左对齐
                HStack(spacing: 0) {
                    DSStat(value: store.caseCount, label: "证据")
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                    DSStat(value: missing, label: "没有证据", tone: .warn)
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                        .dsHoverRow(selected: onlyMissing)
                        .onTapGesture { if missing > 0 || onlyMissing { withAnimation(DS.Motion.snappy) { toggleEvidenceFilter() } } }
                        .help(onlyMissing ? "点一下显示全部" : missing > 0 ? "点一下只看没有证据的" : "每条记忆都有证据")
                    DSStat(value: drafts.count, label: "技能草稿", tone: .accent)
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                }
                .padding(.horizontal, -DS.Space.xs).padding(.vertical, -2)
                HStack(spacing: DS.Space.s) {
                    DSStatusDot(tone: dream.running ? .accent : (dream.schedule.active ? .ok : .neutral), pulsing: dream.running)
                    Text(dreamStatus).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(2)
                        .contentTransition(.opacity)
                        .animation(DS.Motion.quick, value: dreamStatus)
                }
                Spacer(minLength: 0)
                HStack(spacing: DS.Space.xs) {
                    Button("现在整理", action: actions.runDream).buttonStyle(.dsPrimary).disabled(dream.running)
                    Button("收起") { showOverview = false }.buttonStyle(.dsGhost)
                }
            }
            .frame(width: compact ? 196 : 216)
            .frame(maxHeight: .infinity, alignment: .top)
            .dsSurface(padding: DS.Space.l)
            .dsAppear(2)
        }
    }

    private var typeSegments: [(label: String, value: Int, tone: DS.Tone)] {
        // 统计始终覆盖全部记忆，左栏计数跟随搜索及缺证筛选。
        var segments = MemoryDisplay.groups(store.confirmed).map {
            ($0.id.label.title, $0.items.count, $0.id.label.tone)
        }
        if !store.candidates.isEmpty { segments.append(("候选", store.candidates.count, .neutral)) }
        return segments
    }

    private func dayLabel(daysAgo: Int) -> String {
        let d = calendar.date(byAdding: .day, value: -daysAgo, to: clock()) ?? clock()
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    private var dreamStatus: String {
        dream.status(now: clock(), calendar: calendar)
    }

    private func list(_ library: Library, selected: Selection, narrow: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("memory.first")
                    ForEach(library.groups) { group in
                        let label = group.id.label
                        groupTitle(label.title, symbol: label.symbol, tone: label.tone, count: group.items.count)
                            .padding(.top, group.id == library.groups.first?.id ? 0 : 20)
                        ForEach(group.items) { item in
                            memoryRow(item, selected: selected, narrow: narrow)
                        }
                    }
                    if !library.candidates.isEmpty {
                        groupTitle("候选记忆", symbol: "clock", tone: .neutral, count: library.candidates.count)
                            .padding(.top, library.groups.isEmpty ? 0 : 20)
                        ForEach(library.candidates) { item in
                            memoryRow(item, selected: selected, narrow: narrow)
                        }
                    }
                    if !library.skills.isEmpty {
                        groupTitle("技能", symbol: "wand.and.stars", tone: .neutral, count: library.skills.count)
                            .padding(.top, library.groups.isEmpty && library.candidates.isEmpty ? 0 : 20)
                        ForEach(library.skills) { skill in
                            let key = Selection.skill(skill.id)
                            MemoryListRow(title: skill.name, symbol: skill.draft ? "doc.badge.ellipsis" : "checkmark.seal",
                                          note: skill.draft ? "草稿" : "已采用", date: "", selected: selected == key) {
                                select(key)
                            }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $topRow, anchor: .top)
            .onAppear {
                // 首次布局完成才有可滚动范围，深链到折叠线以下也要露出选中项。
                if selected != library.ids.first { DispatchQueue.main.async { proxy.scrollTo(selected.rowID) } }
            }
            .onChange(of: selected) { _, id in
                if id == library.ids.first { proxy.scrollTo("memory.first", anchor: .top) }
                else { proxy.scrollTo(id.rowID) }
            }
            .onChange(of: navigator.query) { _, _ in
                if selected == library.ids.first { proxy.scrollTo("memory.first", anchor: .top) }
                else { proxy.scrollTo(selected.rowID) }
            }
            .onMoveCommand { direction in
                guard let index = library.ids.firstIndex(of: selected) else { return }
                let next = index + (direction == .up ? -1 : direction == .down ? 1 : 0)
                if next != index && library.ids.indices.contains(next) { select(library.ids[next]) }
            }
        }
    }

    private func select(_ id: Selection) {
        pendingRequest = nil
        historyIssue = nil
        showHistory = false
        selection = id
        navigator.lastSelection = id
    }

    private func groupTitle(_ text: String, symbol: String, tone: DS.Tone, count: Int) -> some View {
        HStack(spacing: DS.Workspace.rowGap) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: DS.Workspace.icon).foregroundStyle(tone.color).accessibilityHidden(true)
            Text(text).font(DS.Workspace.section)
            Text(String(count)).font(DS.Workspace.control.monospacedDigit()).foregroundStyle(DS.Workspace.muted)
        }
        .frame(height: 22).padding(.bottom, 7)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func memoryRow(_ item: MemoryItem, selected: Selection, narrow: Bool) -> some View {
        let key = Selection.item(item.id)
        return MemoryListRow(title: item.title, symbol: item.isCandidate ? "clock" : "doc.text",
                             note: item.unlinked ? "未关联" : (item.evidence.has ? "" : "缺少证据"),
                             date: MemoryDisplay.dateLabel(MemoryDisplay.firstDate(item, sources: store.sources), calendar: calendar),
                             selected: selected == key, narrow: narrow) {
            select(key)
        }
        .contextMenu {
            Button("查看历史") { select(key); showHistory = true }
            if item.isCandidate && !item.unlinked { Button("确认并交给 AI…") { select(key); promote(item) } }
            if item.file != nil { Button("在访达中显示") { reveal(item) } }
            if !item.unlinked {
                Button("删除…", role: .destructive) { confirmDelete(item) }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if !navigator.query.isEmpty || onlyMissing {
            VStack(spacing: 10) {
                Text(navigator.query.isEmpty ? "每条记忆都有证据" : "没有匹配的记忆")
                    .font(DS.Workspace.body).foregroundStyle(DS.Workspace.muted)
                Button(navigator.query.isEmpty ? "显示全部" : "清除搜索") {
                    if navigator.query.isEmpty { toggleEvidenceFilter() } else { navigator.query = "" }
                }
                .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
            }
            .frame(maxWidth: 348).padding(.top, 34)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "brain.head.profile").font(.system(size: 28)).foregroundStyle(DS.Workspace.muted)
                Text("还没有记忆").font(.system(size: 18, weight: .semibold))
                Text("和 AI 助手对话后，可以在这里查看整理出的偏好和项目约定。")
                    .multilineTextAlignment(.center)
                    .font(DS.Workspace.body).lineSpacing(5).foregroundStyle(DS.Workspace.muted)
                    .frame(maxWidth: 330)
            }
            .frame(maxWidth: .infinity).padding(.top, 126)
        }
    }

    @ViewBuilder private func detail(_ selected: Selection) -> some View {
        if let request = pendingRequest, selected == .item(request.item.id) {
            requestPreview(request)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch selected {
                    case .item(let id):
                        if let item = (store.confirmed + store.candidates).first(where: { $0.id == id }) {
                            itemDetail(item)
                        }
                    case .skill(let id):
                        if let skill = store.skills.first(where: { $0.id == id }) {
                            skillDetail(skill)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 18))
            }
            .id(selected).id(showHistory)
        }
    }

    private func detailHeader(_ label: String, delete: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            Text(label).font(DS.Workspace.body.weight(.semibold)).foregroundStyle(DS.Workspace.ink)
            Spacer(minLength: 0)
            Button(showHistory ? "返回详情" : "历史") { showHistory.toggle() }
                .font(DS.Workspace.caption)
                .help("查看原文、来源和修改记录")
                .accessibilityIdentifier("memory.history")
            if let delete {
                Button(action: delete) {
                    Image(systemName: "trash").font(.system(size: 14)).frame(width: 32, height: 32)
                }
                .accessibilityLabel(label == "已确认" ? "删除记忆" : "删除" + label)
                .help(label == "已确认" ? "删除记忆" : "删除" + label)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(DS.Workspace.muted)
        .frame(height: 32).padding(.bottom, 12)
    }

    private func itemDetail(_ item: MemoryItem) -> some View {
        let origin = MemoryDisplay.origin(item, sources: store.sources, exists: actions.conversationExists)
        let sourceDate = MemoryDisplay.firstDate(item, sources: store.sources)
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(item.isCandidate ? "候选" : "已确认", delete: item.unlinked ? nil : { confirmDelete(item) })
            if showHistory {
                itemHistory(item)
            } else {
                article(item)
                if let origin {
                    HStack {
                        Text("来源").font(DS.Workspace.body.weight(.semibold))
                        Spacer()
                        Text(MemoryDisplay.dateLabel(sourceDate, calendar: calendar)).font(DS.Workspace.caption)
                            .monospacedDigit().foregroundStyle(DS.Workspace.muted)
                    }
                    .frame(height: 22).padding(.top, 18)
                    paragraph(origin.text).padding(.top, 6)
                }
                if !item.unlinked && (origin?.conversation != nil || !item.evidence.has || item.isCandidate) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { itemButtons(item, conversation: origin?.conversation) }
                        VStack(spacing: 10) { itemButtons(item, conversation: origin?.conversation) }
                    }
                    .padding(.top, 17)
                }
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text).font(DS.Workspace.body).lineSpacing(7)
            .foregroundStyle(DS.Workspace.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 26, alignment: .leading)
            .textSelection(.enabled)
    }

    private func article(_ item: MemoryItem) -> some View {
        let body = MemoryDisplay.splitFrontmatter(item.text).body
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: item.title).font(.system(size: 17, weight: .semibold)).tracking(0.4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 27, alignment: .leading).textSelection(.enabled)
            if !body.isEmpty {
                MarkdownText(text: body.replacingOccurrences(of: "~", with: "\\~"))
                    .font(DS.Workspace.body).tracking(0.4).lineSpacing(7).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 20, alignment: .leading)
                    .padding(.trailing, 5)
                    .padding(.vertical, 3)
                    .padding(.top, 6)
            } else if !item.summary.isEmpty {
                paragraph(item.summary).padding(.top, 6)
            }
            if item.evidence.has {
                Text("证据").font(DS.Workspace.body.weight(.semibold))
                    .frame(height: 22).padding(.top, 22)
                if item.evidence.byName {
                    Text("按名称匹配，候选没有写明证据路径。").font(DS.Workspace.caption)
                        .foregroundStyle(DS.Workspace.secondary).padding(.top, 6)
                }
                ForEach(item.evidence.files, id: \.self) { file in
                    let evidence = item.evidenceTexts[file]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    MarkdownText(text: evidence.isEmpty ? "没有读到这份证据的正文。" : evidence.replacingOccurrences(of: "~", with: "\\~"))
                        .font(DS.Workspace.body).tracking(0.4).lineSpacing(7).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 3).padding(.leading, 15)
                        .overlay(alignment: .leading) { Rectangle().fill(DS.Color.accent).frame(width: 2) }
                        .padding(.top, 9).help("cases/" + file)
                }
            }
        }
        .padding(21)
        .frame(maxWidth: .infinity, minHeight: item.evidence.has ? 235 : 0, alignment: .topLeading)
        .background(DS.Workspace.paper, in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private func itemButtons(_ item: MemoryItem, conversation: UUID?) -> some View {
        if let id = conversation {
            MemoryAction("打开原对话", symbol: "bubble.left") { openConversation(id) }
                .contextMenu { Button("在记录中查看") { actions.showConversation(id) } }
        }
        if !item.evidence.has {
            let action = MemoryDisplay.evidenceAction(store.sources, item: item, exists: actions.conversationExists)
            MemoryAction(action == .backfill ? "让 AI 补充证据" : "让 AI 查找来源", accent: true) {
                askEvidence(item, action: action)
            }
        } else if item.isCandidate {
            MemoryAction("确认并交给 AI", accent: true) { promote(item) }
        }
    }

    private func openConversation(_ id: UUID) {
        guard actions.conversationExists(id) else {
            store.say("找不到原对话。", warning: true)
            return
        }
        actions.openConversation(id)
    }

    private func confirmDelete(_ item: MemoryItem) {
        pendingDelete = (item, MemoryDisplay.lifetime(item, sources: store.sources))
    }

    private func reveal(_ item: MemoryItem) {
        guard let file = item.file, MemoryFolder.memoryName(file),
              (try? MemoryFolder(store.dir)?.data(file)) == Data(item.text.utf8) else {
            store.say("未关联，无法核实原文件。", warning: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([store.dir.appendingPathComponent(file)])
    }

    private func itemHistory(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: item.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            if !item.summary.isEmpty { paragraph(item.summary) }
            if item.unlinked {
                paragraph("未关联，无法核实原文件。请先核对索引和文件位置。")
            } else {
                history(own: item.keys, lineage: item.lineage, title: item.title,
                        life: MemoryDisplay.lifetime(item, sources: store.sources), first: item.gitFirst)
            }
            if !item.unlinked && !item.evidence.has {
                let state = MemoryDisplay.writerState(store.sources, item: item, exists: actions.conversationExists)
                MemoryNoticeBox(title: MemoryDisplay.noEvidenceTitle(item), lines: MemoryDisplay.noEvidenceLines(item, state: state))
            }
            if !item.unlinked && item.isCandidate {
                MemoryAction("确认并交给 AI", accent: true) { promote(item) }
            }
            if !item.text.isEmpty || !item.evidence.files.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                        if !item.text.isEmpty {
                            MemoryDetailSection(title: "原文", trailing: MemoryDisplay.categoryTitle(item)) {
                                fileBody(item.text, file: item.file)
                            }
                        }
                        ForEach(item.evidence.files, id: \.self) { file in
                            MemoryDetailSection(title: "cases/" + file) {
                                fileBody(item.evidenceTexts[file] ?? "")
                            }
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("原文与文件").font(DS.Workspace.control)
                }
                .accessibilityIdentifier("memory.files")
            }
            if item.file != nil {
                MemoryAction("在访达中显示", symbol: "folder") { reveal(item) }
            }
        }
    }

    private func history(own: [String], lineage: [String], title: String,
                         life: MemoryDisplay.Lifetime, first: MemoryGitFirst? = nil) -> some View {
        let rows = MemoryDisplay.sourceRows(store.sources, own: own, lineage: lineage, now: clock(), calendar: calendar,
                                            exists: actions.conversationExists)
        return MemoryDetailSection(title: "来源与修改记录", trailing: MemoryDisplay.sourceTrailing(rows)) {
            VStack(alignment: .leading, spacing: 8) {
                if life.writer == nil {
                    MemoryUnknownSource(detail: life.uncertain ? "未关联，无法核实本次新增的来源。以下为同名条目的历史记录。" : MemoryDisplay.unknownDetail(hasLater: !rows.isEmpty),
                                        inferred: MemoryDisplay.inferred(life.clue(first), now: clock(), calendar: calendar))
                }
                ForEach(rows) { row in
                    MemorySourceRowView(row: row, onOpen: openConversation, onUndo: row.undo.map { entry in
                        { pendingUndo = (entry, title) }
                    })
                    .contextMenu {
                        if let id = row.conversation {
                            Button("打开原对话") { openConversation(id) }
                            Button("在记录中查看") { actions.showConversation(id) }
                        }
                        if let entry = row.undo { Button("撤销这一次…") { pendingUndo = (entry, title) } }
                    }
                }
            }
            .padding(.horizontal, -8)
        }
    }

    private func skillDetail(_ skill: MemorySkill) -> some View {
        let origin = MemoryDisplay.origin(skill, sources: store.sources, exists: actions.conversationExists)
        return VStack(alignment: .leading, spacing: 14) {
            detailHeader(skill.draft ? "技能草稿" : "已采用技能", delete: skill.draft ? { pendingDiscard = skill } : nil)
            Text(verbatim: skill.name).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            if showHistory {
                history(own: [], lineage: skill.keys, title: skill.name, life: MemoryDisplay.lifetime(skill, sources: store.sources))
            } else if !skill.summary.isEmpty {
                paragraph(skill.summary)
            }
            fileBody(skill.text)
            if !showHistory, let origin {
                VStack(alignment: .leading, spacing: 6) {
                    Text("来源").font(DS.Workspace.body.weight(.semibold))
                    paragraph(origin.text)
                }
                if let id = origin.conversation {
                    MemoryAction("打开原对话", symbol: "bubble.left") { openConversation(id) }
                        .contextMenu { Button("在记录中查看") { actions.showConversation(id) } }
                }
            }
            if skill.draft {
                Text("采用后会链接到 Claude、Codex 和 Pi 的技能目录。")
                    .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                MemoryAction("采用技能", accent: true) { store.adopt(skill) }
            }
            MemoryAction("在访达中显示", symbol: "folder") {
                guard store.matches(skill) else {
                    store.say("未关联，无法核实当前技能。", warning: true)
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting([skill.url])
            }
        }
    }

    /// 文件正文（去掉 frontmatter），底下一行文件名和改于哪天
    private func fileBody(_ text: String, file: String? = nil) -> some View {
        let (meta, body) = MemoryDisplay.splitFrontmatter(text)
        let info = [file, meta["modified"].map { "改于 " + String($0.prefix(10)) }].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            // ~/路径 里的 ~ 成对出现会被 Markdown 当成删除线：转义掉
            MarkdownText(text: body.isEmpty ? "（没有正文）" : body.replacingOccurrences(of: "~", with: "\\~"))
                .font(DS.Workspace.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !info.isEmpty {
                Text(info).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            }
        }
        .padding(DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(padding: DS.Space.m)
    }

    private func promote(_ item: MemoryItem) {
        historyIssue = nil
        pendingRequest = Request(item: item, lifetime: MemoryDisplay.lifetime(item, sources: store.sources), title: "将候选转为正式记忆",
            prompt: "把 \(AgentMemory.displayRoot)/memory/LEARNING.md 里的候选「\(item.title)」升进 MEMORY：按【记忆】的格式写成记忆文件（名字不变）、在 MEMORY.md 加一行索引、从 LEARNING.md 删掉那一行，在 cases/ 里记一份证据，写明是用户在设置页手动确认的。原行：\(item.line)")
    }

    private func askEvidence(_ item: MemoryItem, action: MemoryDisplay.EvidenceAction) {
        let life = MemoryDisplay.lifetime(item, sources: store.sources)
        guard (store.confirmed + store.candidates).contains(item), store.matches(item, lifetime: life) else {
            sourceChanged()
            return
        }
        guard let reference = actions.reference(for: action, writer: life.writer) else {
            recordChanged(item, action: action)
            return
        }
        historyIssue = nil
        store.message = nil
        switch reference {
        case .records(let paths):
            guard let writer = life.writer else { sourceChanged(); return }
            pendingRequest = Request(item: item, lifetime: life, title: "补充证据",
                prompt: MemoryDisplay.backfillPrompt(item, writer: writer, recordPath: { paths[$0] }, calendar: calendar),
                reference: reference)
        case .directory(let directory):
            pendingRequest = Request(item: item, lifetime: life, title: "查找来源",
                prompt: MemoryDisplay.investigatePrompt(item, sources: store.sources, historyDir: directory,
                                                        calendar: calendar, now: clock()),
                reference: reference)
        }
    }

    private func sourceChanged() {
        historyIssue = nil
        store.say("这条记忆或来源已经变化，请核对后再试。", warning: true)
        store.reload()
    }

    private func recordChanged(_ item: MemoryItem, action: MemoryDisplay.EvidenceAction) {
        let folder = action == .backfill ? actions.verifiedDirectory() : nil
        historyIssue = HistoryIssue(item: item, directory: folder, retried: historyIssue != nil)
        store.message = nil
    }

    private func requestPreview(_ request: Request) -> some View {
        MemoryRequestPreview(title: request.title, type: MemoryDisplay.categoryTitle(request.item),
                             text: request.prompt, cancel: { pendingRequest = nil }) {
            guard pendingRequest?.id == request.id else { return }
            pendingRequest = nil
            guard store.matches(request.item, lifetime: request.lifetime),
                  (store.confirmed + store.candidates).contains(request.item),
                  MemoryDisplay.lifetime(request.item, sources: store.sources) == request.lifetime else {
                sourceChanged()
                return
            }
            if let reference = request.reference {
                let current = MemoryDisplay.evidenceAction(store.sources, item: request.item, exists: actions.conversationExists)
                guard current == reference.action, actions.reference(for: current, writer: request.lifetime.writer) == reference else {
                    recordChanged(request.item, action: reference.action)
                    return
                }
            }
            actions.askAgent(request.prompt)
            store.say("已请求 AI 处理「\(request.item.title)」")
        }
        .id(request.id)
    }
}

private struct MemoryRequestPreview: View {
    let title: String
    let type: String
    let text: String
    let cancel: () -> Void
    let confirm: () -> Void
    @State private var position = Position.whole

    private enum Position { case whole, more, end }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("将发给 AI").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(type).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            }
            Text(title + " · 确认后会开启新对话。").font(DS.Workspace.control)
                .foregroundStyle(DS.Workspace.secondary)
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView {
                        Text(verbatim: text).font(DS.Workspace.body)
                            .textSelection(.enabled).lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 3)
                            .background {
                                GeometryReader { body in
                                    let frame = body.frame(in: .named("memory.prompt"))
                                    let height = viewport.size.height + 1
                                    let edge: Position = frame.height <= height ? .whole : frame.maxY <= height ? .end : .more
                                    Color.clear.onChange(of: edge, initial: true) { _, value in position = value }
                                }
                            }
                            .id("prompt")
                    }
                    .coordinateSpace(name: "memory.prompt")
                    .scrollIndicators(.visible)
                    .mask {
                        VStack(spacing: 0) {
                            if position == .end {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                            }
                            Color.black
                            if position == .more {
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 20)
                            }
                        }
                    }
                }
                .padding(.vertical, 13)
                .background(DS.Workspace.paper, in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 8) {
                    if position != .whole {
                        Button(position == .end ? "返回开头" : "查看末尾") {
                            proxy.scrollTo("prompt", anchor: position == .end ? .top : .bottom)
                        }
                        .buttonStyle(.plain).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.accent)
                    }
                    Spacer(minLength: 0)
                    Button("取消", action: cancel).buttonStyle(.dsSecondary).keyboardShortcut(.cancelAction)
                    Button("确认交给 AI", action: confirm).buttonStyle(.dsPrimary)
                }
            }
        }
        .padding(16)
        .foregroundStyle(DS.Workspace.ink)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct MemorySchedule: View {
    @Environment(\.dismiss) private var dismiss
    @State private var enabled: Bool
    @State private var hour: Int
    let keepHistory: Bool
    let save: (Bool, Int) -> Void

    init(dream: MemoryPageDream, save: @escaping (Bool, Int) -> Void) {
        _enabled = State(initialValue: dream.enabled.wrappedValue)
        _hour = State(initialValue: dream.hour.wrappedValue)
        keepHistory = dream.keepHistory
        self.save = save
    }

    var body: some View {
        let plan = MemoryPageDream.Schedule(enabled: enabled, keepHistory: keepHistory, hour: hour)
        VStack(alignment: .leading, spacing: 10) {
            Text("后台整理").font(DS.Workspace.section)
            HStack {
                Text("每天整理一次").font(DS.Workspace.body)
                Spacer()
                Toggle("每天整理一次", isOn: $enabled)
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
                    .accessibilityLabel("每天整理一次")
            }
            Text(plan.explanation)
                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if enabled {
                // 记录保存关着时仍可编辑偏好，只有用户按下保存才写回。
                Picker("计划时间", selection: $hour) {
                    ForEach(0..<24, id: \.self) { h in
                        Text(String(format: "%02d:00", h)).tag(h)
                    }
                }
                .pickerStyle(.menu)
                .tint(DS.Workspace.ink)
                .accessibilityIdentifier("memory.schedule.hour")
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).tint(DS.Workspace.ink)
                Button("保存") { save(enabled, hour) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(DS.Workspace.primaryFill)
            }
            .padding(.top, 4)
        }
        .buttonStyle(.automatic)
        .foregroundStyle(DS.Workspace.ink)
        .frame(width: 290).padding(20)
    }
}

private struct MemoryAction: View {
    let title: String
    let symbol: String?
    let accent: Bool
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, accent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.accent = accent
        self.action = action
    }

    var body: some View {
        if accent {
            Button(action: action) {
                Text(title).frame(maxWidth: .infinity)
            }.buttonStyle(.dsPrimary)
        } else {
            Button(action: action) {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                    Text(title)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                }
                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
                .frame(minHeight: 35).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

private struct MemoryListRow: View {
    let title: String
    let symbol: String
    let note: String
    let date: String
    let selected: Bool
    var narrow = false
    let action: () -> Void
    @State private var hovering = false

    private var noteTag: some View {
        HStack(spacing: 3) {
            if note == "缺少证据" || note == "未关联" { Image(systemName: "exclamationmark.circle") }
            Text(note)
        }
        .font(DS.Workspace.caption).fixedSize()
        .foregroundStyle(note == "草稿" || note == "已采用" ? DS.Workspace.secondary : DS.Workspace.accent)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 5))
    }

    private var dateText: some View {
        Text(date).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).monospacedDigit().fixedSize()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Workspace.rowGap) {
                Image(systemName: symbol).font(.system(size: 14))
                    .frame(width: DS.Workspace.icon).accessibilityHidden(true)
                    .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(DS.Workspace.body.weight(selected ? .semibold : .medium))
                        .tracking(0.3)
                        .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !date.isEmpty && (narrow || !note.isEmpty) {
                        HStack(spacing: 8) {
                            if narrow { dateText }
                            if !note.isEmpty { noteTag }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !note.isEmpty && date.isEmpty { noteTag }
                if !date.isEmpty && !narrow { dateText }
            }
            .padding(.vertical, 9).padding(.horizontal, DS.Workspace.rowInset)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(selected ? DS.Workspace.selection : hovering ? DS.Workspace.panel : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }
}

/// 右栏的一节：小标题（右边可带一句）+ 内容
struct MemoryDetailSection<Content: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted)
                Spacer(minLength: DS.Space.s)
                if !trailing.isEmpty { Text(trailing).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 历史补充缺证的完整原因，首屏只保留补证或查找操作。
struct MemoryNoticeBox: View {
    let title: String
    let lines: [String]

    var body: some View {
        let tone = DS.Tone.warn
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "doc.questionmark").font(.system(size: 11, weight: .semibold))
                Text(title).font(DS.Workspace.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(tone.color)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(tone.color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(tone.color.opacity(0.22)))
    }
}

/// 来源不明的那一行：说明 + git 历史里的线索（标明是推断）
struct MemoryUnknownSource: View {
    let detail: String
    let inferred: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "questionmark.square.dashed").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Workspace.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(MemoryDisplay.unknownTitle).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text)
                Text(detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
                if let inferred {
                    Text(inferred).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
    }
}

/// 来源一行：图标 · 谁 · 写下 / 改过 · 什么时候；用户当时说的那句；后端、提交号（记录不在了的如实写）。
/// 那次对话还在就能点开；有提交号的能「撤销这一次」；分不清的几个各一行，各自能点开
struct MemorySourceRowView: View {
    let row: MemoryDisplay.SourceRow
    var onOpen: (UUID) -> Void = { _ in }
    var onUndo: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: row.symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(row.sourceNote == nil ? DS.Workspace.secondary : DS.Workspace.muted).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                // 能打开的箭头跟在时间后面：每一行的右边缘一样齐，下面的「撤销这一次」也对得齐
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text(row.title).font(DS.Workspace.control)
                        .foregroundStyle(row.sourceNote == nil ? DS.Workspace.ink : DS.Workspace.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: DS.Space.s)
                    Text(row.when).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
                    if row.conversation != nil {
                        Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                    }
                }
                .modifier(MemoryClickable(id: row.conversation, onOpen: onOpen, help: "打开那次对话"))
                if let ex = row.excerpt {
                    Text(ex).font(DS.Workspace.body)
                        .foregroundStyle(row.sourceNote == nil ? DS.Workspace.secondary : DS.Workspace.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                ForEach(Array(row.options.enumerated()), id: \.offset) { _, o in
                    HStack(spacing: DS.Space.xs) {
                        Text(o.text).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if o.conversation != nil {
                            Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                        } else {
                            Text("· 记录不在了").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DS.Space.xs).padding(.vertical, 1)
                    .modifier(MemoryClickable(id: o.conversation, onOpen: onOpen, help: "打开这次对话"))
                }
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    if row.sourceNote != nil || !row.meta.isEmpty {
                        Text([row.sourceNote, row.meta].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let onUndo {
                        // 和这一行的字一样小：每一行都有一个，做成按钮样式太抢眼
                        Button(action: onUndo) {
                            Label("撤销这一次", systemImage: "arrow.uturn.backward").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .help("只退回这一次对这条的改动（它的文件、索引行和那次一起写的证据），别的记忆不动")
                    }
                }
            }
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
    }
}

/// 能打开对话的才有悬停底色、能点
private struct MemoryClickable: ViewModifier {
    let id: UUID?
    let onOpen: (UUID) -> Void
    let help: String
    @ViewBuilder func body(content: Content) -> some View {
        if let id {
            Button { onOpen(id) } label: { content.contentShape(Rectangle()) }
                .buttonStyle(.plain).dsHoverRow().help(help).accessibilityHint(help)
        } else { content }
    }
}
