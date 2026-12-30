// 记忆页的数据：一条记忆、一个技能、读和改
import Foundation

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
