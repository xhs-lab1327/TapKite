import Foundation

// MemorySources.swift — 来源账本：一条记忆是哪次对话写下 / 改过的，由 TapKite 自己记，不靠 Agent 在文件里自报（它会漏，也可能写错）。
// 同一个观察点上顺手做 git：记忆目录一有变化就由 TapKite 提交一次，提交信息写明来源，账本每条记下提交号（记忆页能「撤销这一次」）。
//
// 怎么观察：每个 Agent 会话的每一轮什么时候开始、什么时候停下，AgentSession 自己报（AgentSession.monitor，带真正开始 / 停下的时刻），
// 用过的工具（标题、文件路径或命令）也报一声；开会话的地方报这个会话是谁开的（哪份对话记录、哪个后端、后台整理 / 自动任务 / 设置页）。
// 一轮停下后过 1 秒，在后台队列上看一眼记忆目录（MemoryScan）：先只比每个文件的大小和修改时间，绝大多数时候一样，到此为止；
// 不一样才读内容（只读变了的那几个，内容没变的只是被碰了一下）、按行比 MEMORY / LEARNING，得出这次哪些记忆、候选、证据、技能草稿
// 是新增、改动、删除的（MemoryChange）。
//
// 怎么归属（attribute）：一处改动有它的时刻（文件的修改时间；删掉的文件拿所在目录的修改时间；索引行、候选行拿 MEMORY / LEARNING 的修改时间），
// 只有那一刻正在跑的那一轮（前后各宽 2 秒）可能是它写的：
//   - 只有一个对话在跑：就是它；
//   - 几个对话同时在跑：看谁的工具调用里提到了这个文件（先看最具体的名字：记忆文件、证据文件，再看 MEMORY.md / LEARNING.md），
//     正好一个提到了就是它（记一笔「按工具调用认的」）；分不清就如实记成「这几个对话之一」，不乱归；
//   - 没有对话在跑：来源不明（手动改的、别的程序改的、TapKite 没开的时候改的）。
//   同一份对话记录前后换过会话的算一个。文件的修改时间不可信（比上一次观察还早：mv、cp -p 会保留原来的时间）时，
//   改用「上一次观察到这一次」这段时间里跑过的那几轮。
//   账本出现之前就有的记忆没有记录，页面上如实写「来源不明」，再用记忆仓库的 git 历史补一个「最早出现在哪次提交」当线索，标明是推断。
//
// 提交：一次观察有改动就提交一次（只提交这次看到的那几个路径），提交信息照现有风格写来源和改了什么，带对话记录 id 的前 8 位：
//   「对话：「回复用中文、简短」（新增 reply-style.md、改了 MEMORY）[对话 6F1E2B7A]」。Agent 自己已经提交了的，记它那次的提交号。
//   后台整理在跑的那段时间里不插提交（它靠「整理前快照」和整理后两次提交的差异数这一轮改了几条、整轮撤销 git revert base..head）：
//   这段时间看到的改动照常记账，提交号等整理结束时统一记成整理后的那次提交；整理开始前先把手上的改动各自提交掉（dreamWillStart），
//   整理前快照在没有未提交改动时照旧不产生空提交。
//   升级后第一次启动：记忆目录里可能已经有一批没提交的改动，单独提交一次「升级前留下的改动（来源不明）」，不算到任何对话头上。
//   git 不能用、仓库坏了：不影响记忆读写和账本，提交号记空，只记日志。
//
// 存哪：~/tapkite/memory/.tapkite/sources.jsonl（一行一条，追加）和 scan.json（上一次看到的样子）。.tapkite/ 写进 .gitignore：不进 git、不给 Agent——
// 后台整理按两次提交的差异数「改了几条」，账本进了 git 会把那个数搞乱。有上限：每条记忆最多留 20 条（第一条留着），
// 记忆删掉 30 天后它的条目清掉，总共最多 3000 条。

enum MemoryChangeKind: String, Codable { case added, modified, deleted }

/// 账本里的一条：一处改动、什么时候、谁做的、哪次提交
struct MemorySourceEntry: Codable, Equatable {
    /// mem:<文件>（确认过的记忆，含它的索引行）· cand:<名字>（候选行）· case:<文件>（证据）· now:<文件>（项目的现状）· draft:<名字> · skill:<名字>
    var key: String
    var change: MemoryChangeKind
    /// 改动的时刻（拿不准时是观察到的时刻）
    var at: Date
    /// 谁做的；nil 且 candidates 为空 = 来源不明
    var origin: MemorySourceOrigin? = nil
    /// 分不清是哪一个时：那段时间同时在跑的几个
    var candidates: [MemorySourceOrigin]? = nil
    /// 几个同时在跑、按工具调用里提到这个文件认出来的
    var byTool: Bool? = nil
    /// 收进了哪次提交（短提交号）；没提交上的为 nil
    var commit: String? = nil
    /// 撤销时比的「之前」：后台整理那一轮是整理前的提交（这一轮可能有好几次提交）；nil = commit 的上一个
    var base: String? = nil
    /// 后台整理在跑时看到的，等整理结束记成整理后的那次提交
    var held: Bool? = nil
    /// 后台整理改的：依据的是哪几次对话（整理结束时照日报「记忆的改动」补记；别的来源、旧的条目为 nil）
    var basis: [MemorySourceBasis]? = nil

    var isUnknown: Bool { origin == nil && (candidates ?? []).isEmpty }
}

/// 账本里的键
enum MemoryKey {
    static func memory(_ file: String) -> String { "mem:" + file }
    static func candidate(_ name: String) -> String { "cand:" + name }
    static func evidence(_ file: String) -> String { "case:" + file }
    /// 项目的现状（now/<文件>）：只记账、跟着提交，不是一条记忆（记忆页的清单、「改了几条记忆」都不算它）
    static func now(_ file: String) -> String { "now:" + file }
    static func draft(_ name: String) -> String { "draft:" + name }
    static func skill(_ name: String) -> String { "skill:" + name }
}

// MARK: - 记忆目录的样子

/// 某一刻记忆目录的样子（存在 .tapkite/scan.json，下一次和它比）
struct MemoryScan: Codable, Equatable {
    struct Stamp: Codable, Equatable {
        var size: Int64
        var mtime: Double
        /// 内容的指纹（技能目录是文件数）
        var hash: String?
    }
    /// 根目录的 .md（含 MEMORY.md、LEARNING.md）和 cases/、now/ 下的 .md，相对记忆目录
    var files: [String: Stamp] = [:]
    /// 索引行：记忆文件名 → 那一行
    var index: [String: String] = [:]
    /// 候选行：名字 → 那一行
    var candidates: [String: String] = [:]
    /// 技能目录：draft:<名字> / skill:<名字> → 里面所有文件合起来的大小、最新的修改时间、文件数
    var skills: [String: Stamp] = [:]
    /// 目录自己的修改时间（"" 记忆目录、cases、drafts、skills）：删掉的文件没有自己的时间，拿它当删除的时刻
    var dirs: [String: Double] = [:]
    var at = Date.distantPast

    /// 不看内容的比较：大小和修改时间都一样就当没变（目录自己的修改时间不算：.gitignore 原子地写一下它就会变）
    func sameStamps(_ o: MemoryScan) -> Bool {
        func key(_ m: [String: Stamp]) -> [String: String] { m.mapValues { "\($0.size):\($0.mtime)" } }
        return key(files) == key(o.files) && key(skills) == key(o.skills)
    }

    /// 现在有哪些键（账本清理时，还在的不清）
    var liveKeys: Set<String> {
        var out = Set<String>()
        for f in files.keys {
            if f.hasPrefix("cases/") { out.insert(MemoryKey.evidence(String(f.dropFirst(6)))) }
            else if f.hasPrefix(Self.nowPrefix) { out.insert(MemoryKey.now(String(f.dropFirst(Self.nowPrefix.count)))) }
            else if f != "MEMORY.md" && f != "LEARNING.md" { out.insert(MemoryKey.memory(f)) }
        }
        for t in index.keys { out.insert(MemoryKey.memory(t)) }
        for n in candidates.keys { out.insert(MemoryKey.candidate(n)) }
        out.formUnion(skills.keys)
        return out
    }

    /// 现状文件在 files 里的前缀
    static let nowPrefix = AgentMemory.nowFolder + "/"

    /// 看一眼目录。previous 里大小和修改时间都没变的文件不读内容（沿用上次的指纹），MEMORY / LEARNING 没变的不重新拆行
    static func take(memory dir: URL, skills: URL, drafts: URL, previous: MemoryScan?, now: Date) -> MemoryScan {
        var s = MemoryScan()
        s.at = now
        guard let folder = MemoryFolder(dir) else { return s }
        let cases = folder.child("cases"), current = folder.child(AgentMemory.nowFolder), installed = MemoryFolder(skills), pending = MemoryFolder(drafts)
        func mtime(_ info: stat) -> Double {
            Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) * 1e-9
        }
        func list(_ d: MemoryFolder, prefix: String) {
            for name in d.names where name.hasSuffix(".md") {
                guard let v = d.info(name), v.st_mode & S_IFMT == S_IFREG, v.st_nlink == 1 else { continue }
                let rel = prefix + name
                var st = Stamp(size: v.st_size, mtime: mtime(v), hash: nil)
                if let p = previous?.files[rel], p.size == st.size, p.mtime == st.mtime { st.hash = p.hash }
                else if let data = try? d.data(name) { st.hash = fingerprint(data) }
                else { continue }
                s.files[rel] = st
            }
        }
        list(folder, prefix: "")
        if let cases { list(cases, prefix: "cases/") }
        if let current { list(current, prefix: nowPrefix) }
        if let p = previous, p.files["MEMORY.md"]?.hash == s.files["MEMORY.md"]?.hash {
            s.index = p.index
        } else {
            for line in MemoryInventory.lines(folder, "MEMORY.md") {
                if let f = MemoryInventory.parseIndex(line).file, MemoryFolder.memoryName(f), s.index[f] == nil { s.index[f] = line }
            }
        }
        if let p = previous, p.files["LEARNING.md"]?.hash == s.files["LEARNING.md"]?.hash {
            s.candidates = p.candidates
        } else {
            for line in MemoryInventory.lines(folder, "LEARNING.md") {
                let n = MemoryInventory.parseLearning(line).name
                if !n.isEmpty, s.candidates[n] == nil { s.candidates[n] = line }
            }
        }
        s.dirs[""] = folder.info().map(mtime)
        s.dirs["cases"] = cases?.info().map(mtime)
        s.dirs["now"] = current?.info().map(mtime)
        s.dirs["skills"] = installed?.info().map(mtime)
        s.dirs["drafts"] = pending?.info().map(mtime)
        // 技能目录：不读内容，文件数、合计大小、最新修改时间合起来当样子（草稿目录很小）
        func skillDirs(_ base: MemoryFolder?, kind: (String) -> String) {
            guard let base else { return }
            for name in base.names where !name.hasPrefix("_") {
                guard let d = base.child(name) else { continue }
                var size: Int64 = 0, latest = d.info().map(mtime) ?? 0, count = 0
                func collect(_ folder: MemoryFolder) {
                    for name in folder.names {
                        guard let v = folder.info(name) else { continue }
                        if v.st_mode & S_IFMT == S_IFDIR, let child = folder.child(name) { collect(child) }
                        if v.st_mode & S_IFMT == S_IFREG, v.st_nlink == 1 {
                            count += 1
                            size += v.st_size
                            latest = max(latest, mtime(v))
                        }
                    }
                }
                collect(d)
                s.skills[kind(name)] = Stamp(size: size, mtime: latest, hash: "\(count)")
            }
        }
        skillDirs(installed, kind: MemoryKey.skill)
        skillDirs(pending, kind: MemoryKey.draft)
        return s
    }

    /// 内容的指纹（FNV-1a 64 位）：只用来认「内容变没变」
    static func fingerprint(_ url: URL) -> String? {
        guard let data = try? MemoryFolder(url.deletingLastPathComponent())?.data(url.lastPathComponent) else { return nil }
        return fingerprint(data)
    }

    static func fingerprint(_ data: Data) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in data { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}

/// 两次观察之间的一处改动
struct MemoryChange: Equatable {
    var key: String
    var change: MemoryChangeKind
    /// 改动的时刻；拿不准（比上一次观察还早、比现在还晚）为 nil
    var time: Date?
    /// 要提交的路径（相对记忆目录）；技能目录不在记忆仓库里，为空
    var paths: [String]
    /// 在工具调用里找这几个名字认是谁改的（具体的在前：记忆文件、证据文件，再是 MEMORY.md / LEARNING.md）
    var names: [String]
    /// 提交信息里怎么说（「新增 reply-style.md」「改了 MEMORY」）
    var labels: [String]
}

extension MemoryScan {
    /// 从 a 到 b 改了什么（纯函数）。slack：修改时间比 a 早、比 b 晚多少以内还算数
    static func diff(_ a: MemoryScan, _ b: MemoryScan, slack: TimeInterval = 2) -> [MemoryChange] {
        func valid(_ t: Double?) -> Date? {
            guard let t else { return nil }
            let d = Date(timeIntervalSince1970: t)
            return d >= a.at.addingTimeInterval(-slack) && d <= b.at.addingTimeInterval(slack) ? d : nil
        }
        func kind(_ x: Stamp?, _ y: Stamp?) -> MemoryChangeKind? {
            switch (x, y) {
            case (nil, _?): return .added
            case (_?, nil): return .deleted
            case (let x?, let y?): return x.hash == y.hash ? nil : .modified
            default: return nil
            }
        }
        func word(_ k: MemoryChangeKind) -> String { k == .added ? "新增" : k == .deleted ? "删掉" : "改了" }
        var out: [MemoryChange] = []

        // 确认过的记忆：文件本身 + 它在 MEMORY.md 里的那一行，合成一处
        let roots = Set(a.files.keys).union(b.files.keys).filter { !$0.hasPrefix("cases/") && !$0.hasPrefix(nowPrefix) && $0 != "MEMORY.md" && $0 != "LEARNING.md" }
        let targets = roots.union(a.index.keys).union(b.index.keys)
        let memTime = valid(b.files["MEMORY.md"]?.mtime ?? b.dirs[""])
        for t in targets.sorted() {
            let fileKind = roots.contains(t) ? kind(a.files[t], b.files[t]) : nil
            let idx: MemoryChangeKind? = a.index[t] == b.index[t] ? nil : (a.index[t] == nil ? .added : b.index[t] == nil ? .deleted : .modified)
            guard fileKind != nil || idx != nil else { continue }
            var k: MemoryChangeKind = .modified
            if fileKind == .added || (idx == .added && fileKind != .deleted) { k = .added }
            else if fileKind == .deleted || (idx == .deleted && fileKind != .added) { k = .deleted }
            var paths: [String] = [], labels: [String] = [], names: [String] = []
            var fileTime: Date?
            if let fk = fileKind {
                paths.append(t); names.append(t); labels.append("\(word(fk)) \(t)")
                fileTime = valid(fk == .deleted ? b.dirs[""] : b.files[t]?.mtime)
            }
            if idx != nil {
                paths.append("MEMORY.md"); names.append("MEMORY.md"); labels.append("改了 MEMORY")
            }
            // 记忆文件自己的时间优先：MEMORY.md 是大家共用的，它的修改时间是最后一个人写的那一刻，可能是别的对话
            out.append(MemoryChange(key: MemoryKey.memory(t), change: k, time: fileTime ?? (idx != nil ? memTime : nil), paths: paths, names: names, labels: labels))
        }
        // 候选：LEARNING.md 一行一条，按名字比
        let learnTime = valid(b.files["LEARNING.md"]?.mtime ?? b.dirs[""])
        for n in Set(a.candidates.keys).union(b.candidates.keys).sorted() where a.candidates[n] != b.candidates[n] {
            let k: MemoryChangeKind = a.candidates[n] == nil ? .added : b.candidates[n] == nil ? .deleted : .modified
            out.append(MemoryChange(key: MemoryKey.candidate(n), change: k, time: learnTime, paths: ["LEARNING.md"],
                                    names: ["LEARNING.md", n], labels: ["\(word(k))候选「\(n)」"]))
        }
        // 证据
        for f in Set(a.files.keys).union(b.files.keys).filter({ $0.hasPrefix("cases/") }).sorted() {
            guard let k = kind(a.files[f], b.files[f]) else { continue }
            let name = String(f.dropFirst(6))
            out.append(MemoryChange(key: MemoryKey.evidence(name), change: k, time: valid(k == .deleted ? b.dirs["cases"] : b.files[f]?.mtime),
                                    paths: [f], names: [name], labels: ["\(word(k))证据 \(name)"]))
        }
        // 项目的现状（会话里随时改写的那一份）：记账、跟着提交
        for f in Set(a.files.keys).union(b.files.keys).filter({ $0.hasPrefix(nowPrefix) }).sorted() {
            guard let k = kind(a.files[f], b.files[f]) else { continue }
            let name = String(f.dropFirst(nowPrefix.count))
            out.append(MemoryChange(key: MemoryKey.now(name), change: k, time: valid(k == .deleted ? b.dirs["now"] : b.files[f]?.mtime),
                                    paths: [f], names: [f, name], labels: ["\(word(k))现状 \(name)"]))
        }
        // 技能目录（不在记忆仓库里：只记账，不提交）
        for key in Set(a.skills.keys).union(b.skills.keys).sorted() {
            let x = a.skills[key], y = b.skills[key]
            let k: MemoryChangeKind? = x == nil ? .added : y == nil ? .deleted : (x == y ? nil : .modified)
            guard let k else { continue }
            let name = String(key.split(separator: ":", maxSplits: 1).last ?? "")
            let draft = key.hasPrefix("draft:")
            out.append(MemoryChange(key: key, change: k, time: valid(k == .deleted ? b.dirs[draft ? "drafts" : "skills"] : y?.mtime),
                                    paths: [], names: [name], labels: ["\(word(k))\(draft ? "技能草稿" : "技能") \(name)"]))
        }
        return out
    }
}

// MARK: - 归属

/// 一个会话的一轮：从开始到停下（还在跑的 end 为 nil），用过的工具里提到记忆目录的那几条
struct MemoryWindow: Equatable {
    var session: String
    /// 谁开的（开会话时报的；用户的对话按这一轮开始时用户说的那句填 excerpt）
    var origin: MemorySourceOrigin?
    var start: Date
    var end: Date? = nil
    /// 工具调用的标题和输入（文件路径、命令），只留提到记忆 / 技能目录的
    var touched: [String] = []
}

enum MemoryAttribution: Equatable {
    case single(MemoryWindow, byTool: Bool)
    case ambiguous([MemoryWindow])
    case unknown
}

enum MemoryAttribute {
    /// 前后各宽这么多秒：文件系统的时间精度、会话那边停下到主线程收到之间的空隙
    static let slack: TimeInterval = 2

    /// 一处改动是谁做的（纯函数）。since：上一次观察的时刻（改动时刻拿不准时，用这段时间里跑过的）
    static func attribute(_ c: MemoryChange, windows: [MemoryWindow], since: Date, now: Date) -> MemoryAttribution {
        let active = windows.filter { w in
            let end = w.end ?? now
            if let t = c.time { return w.start.addingTimeInterval(-slack) <= t && t <= end.addingTimeInterval(slack) }
            return w.start <= now.addingTimeInterval(slack) && end >= since.addingTimeInterval(-slack)
        }
        // 按「谁」分组：同一份对话记录前后换过会话的算一个；每组留和这处改动最相关的那一轮（改动时刻落在里面的、最晚开始的）
        var groups: [String] = []
        var best: [String: MemoryWindow] = [:]
        var touched: [String: [String]] = [:]
        for w in active {
            let g = w.origin?.conversation?.uuidString ?? w.session
            if best[g] == nil { groups.append(g) }
            if let cur = best[g] {
                let inside = { (x: MemoryWindow) in c.time.map { x.start <= $0 && $0 <= (x.end ?? now) } ?? false }
                if (inside(w) && !inside(cur)) || (inside(w) == inside(cur) && w.start > cur.start) { best[g] = w }
            } else {
                best[g] = w
            }
            touched[g, default: []] += w.touched
        }
        guard !groups.isEmpty else { return .unknown }
        if groups.count == 1 { return .single(best[groups[0]]!, byTool: false) }
        // 几个同时在跑：先找最具体的名字，正好一个提到了就是它；提到它的不止一个，就在这几个里分不清
        for name in c.names {
            let hits = groups.filter { g in (touched[g] ?? []).contains { mentions($0, name) } }
            if hits.count == 1 { return .single(best[hits[0]]!, byTool: true) }
            if hits.count > 1 { return .ambiguous(hits.map { best[$0]! }) }
        }
        return .ambiguous(groups.map { best[$0]! })
    }

    /// s 里提到了 name（前面不是字母数字、- 和 _：reply.md 不算 my-reply.md）
    static func mentions(_ s: String, _ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        var from = s.startIndex
        while let r = s.range(of: name, options: .caseInsensitive, range: from..<s.endIndex) {
            if r.lowerBound == s.startIndex { return true }
            let before = s[s.index(before: r.lowerBound)]
            if !(before.isLetter || before.isNumber || before == "-" || before == "_") { return true }
            from = r.upperBound
        }
        return false
    }

    static func entry(_ c: MemoryChange, _ a: MemoryAttribution, now: Date) -> MemorySourceEntry {
        var e = MemorySourceEntry(key: c.key, change: c.change, at: c.time ?? now)
        func origin(_ w: MemoryWindow) -> MemorySourceOrigin {
            var o = w.origin ?? MemorySourceOrigin(kind: .conversation)
            if o.kind != .settings, o.session == nil { o.session = w.session }
            return o
        }
        switch a {
        case .single(let w, let byTool):
            e.origin = origin(w)
            if byTool { e.byTool = true }
        case .ambiguous(let ws):
            e.candidates = ws.map(origin)
        case .unknown:
            break
        }
        return e
    }
}

// MARK: - 提交信息

enum MemoryCommitMessage {
    static func shortID(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 一个来源的叫法：对话：「…」/ 自动任务：「…」/ 设置页：… / 后台整理
    static func label(_ o: MemorySourceOrigin) -> String {
        let ex = o.excerpt.map { clip($0, 30) }.flatMap { $0.isEmpty ? nil : $0 }
        switch o.kind {
        case .conversation: return "对话" + (ex.map { "：「\($0)」" } ?? "")
        case .task: return "自动任务" + (ex.map { "：「\($0)」" } ?? "")
        case .settings: return "设置页" + (o.excerpt.map { "：" + clip($0, 40) } ?? "")
        case .dream: return "后台整理"
        }
    }

    /// 一次观察要提交的那几处改动 → 提交信息。entries 和 changes 一一对应（同一次观察的）
    static func make(entries: [MemorySourceEntry], changes: [MemoryChange]) -> String {
        var labels: [String] = []
        var who: [MemorySourceEntry] = []
        for (e, c) in zip(entries, changes) where !c.paths.isEmpty {
            for l in c.labels where !labels.contains(l) { labels.append(l) }
            if !who.contains(where: { same($0, e) }) { who.append(e) }
        }
        let summary = labels.count > 4 ? labels.prefix(4).joined(separator: "、") + " 等 \(labels.count) 处" : labels.joined(separator: "、")
        func ids(_ os: [MemorySourceOrigin], sep: String) -> String {
            var seen: [String] = []
            for o in os { if let c = o.conversation.map(shortID), !seen.contains(c) { seen.append(c) } }
            return seen.isEmpty ? "" : "[对话 " + seen.joined(separator: sep) + "]"
        }
        if who.count == 1, let e = who.first {
            if let o = e.origin { return "\(label(o))（\(summary)）" + ids([o], sep: "、") }
            if let cs = e.candidates, !cs.isEmpty {
                let ex = cs.map { o in o.excerpt.map { "「\(clip($0, 20))」" } ?? label(o) }.joined(separator: "/")
                return "这几个对话之一：\(ex)（\(summary)）" + ids(cs, sep: " 或 ")
            }
            return "来源不明：当时没有对话在跑（\(summary)）"
        }
        let parts = who.map { e -> String in
            if let o = e.origin { return label(o) }
            if let cs = e.candidates, !cs.isEmpty { return "这几个对话之一" }
            return "来源不明"
        }
        let all = who.flatMap { e in e.origin.map { [$0] } ?? (e.candidates ?? []) }
        return "\(who.count) 处来源：\(parts.joined(separator: "；"))（\(summary)）" + ids(all, sep: "、")
    }

    /// 两条是不是同一个来源（同一个对话 / 会话 / 设置页的同一件事，或者同一组分不清的、都不明的）
    static func same(_ a: MemorySourceEntry, _ b: MemorySourceEntry) -> Bool {
        func k(_ o: MemorySourceOrigin) -> String { "\(o.kind.rawValue)|\(o.conversation?.uuidString ?? o.session ?? o.excerpt ?? "")" }
        switch (a.origin, b.origin) {
        case (let x?, let y?): return k(x) == k(y)
        case (nil, nil): return Set((a.candidates ?? []).map(k)) == Set((b.candidates ?? []).map(k))
        default: return false
        }
    }
}

// MARK: - 账本文件

enum MemoryLedger {
    static func dir(_ memoryDir: URL) -> URL { AgentMemory.metadata(in: memoryDir) }
    static func url(_ memoryDir: URL) -> URL { dir(memoryDir).appendingPathComponent("sources.jsonl") }
    static func scanURL(_ memoryDir: URL) -> URL { dir(memoryDir).appendingPathComponent("scan.json") }

    static let perKey = 20
    static let keepGone: TimeInterval = 30 * 86400
    static let cap = 3000

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    /// 读账本（写坏的行跳过：追加到一半被打断的最后一行）
    static func read(_ memoryDir: URL) -> [MemorySourceEntry] {
        guard let text = try? MemoryFolder(memoryDir)?.child(dir(memoryDir).lastPathComponent)?.text("sources.jsonl") else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(MemorySourceEntry.self, from: Data($0.utf8)) }
    }

    static func line(_ e: MemorySourceEntry) -> String? {
        (try? encoder.encode(e)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// 记账失败时不能推进扫描位置，否则重新打开会跳过这次删除。
    @discardableResult
    static func append(_ es: [MemorySourceEntry], _ memoryDir: URL) -> Bool {
        guard !es.isEmpty else { return true }
        guard let folder = MemoryFolder(memoryDir)?.child(dir(memoryDir).lastPathComponent, create: true) else { return false }
        let text = es.compactMap(line).map { $0 + "\n" }.joined()
        do { try folder.append(Data(text.utf8), to: "sources.jsonl"); return true }
        catch { return false }
    }

    static func write(_ es: [MemorySourceEntry], _ memoryDir: URL) {
        guard let folder = MemoryFolder(memoryDir)?.child(dir(memoryDir).lastPathComponent, create: true) else { return }
        let data = Data(es.compactMap(line).map { $0 + "\n" }.joined().utf8)
        try? folder.replace("sources.jsonl", with: data, matching: folder.data("sources.jsonl"))
    }

    static func readScan(_ memoryDir: URL) -> MemoryScan? {
        (try? MemoryFolder(memoryDir)?.child(dir(memoryDir).lastPathComponent)?.data("scan.json")).flatMap { try? decoder.decode(MemoryScan.self, from: $0) }
    }

    static func writeScan(_ s: MemoryScan, _ memoryDir: URL) {
        guard let folder = MemoryFolder(memoryDir)?.child(dir(memoryDir).lastPathComponent, create: true), let d = try? encoder.encode(s) else { return }
        try? folder.replace("scan.json", with: d, matching: folder.data("scan.json"))
    }

    /// 清理（纯函数）：已经不在的、最后一条比 keepGone 还早的整个清掉；每个键最多留 perKey 条（第一条——谁写下的——留着）；
    /// 总数超过 cap 先从不在了的里面按先后删，还多就删最早的
    static func prune(_ es: [MemorySourceEntry], live: Set<String>, now: Date, perKey: Int = perKey, keepGone: TimeInterval = keepGone,
                      cap: Int = cap) -> [MemorySourceEntry] {
        var byKey: [String: [Int]] = [:]
        for (i, e) in es.enumerated() { byKey[e.key, default: []].append(i) }
        var keep = Set<Int>()
        for (key, idx) in byKey {
            if !live.contains(key), let last = idx.last, now.timeIntervalSince(es[last].at) > keepGone { continue }
            if idx.count > perKey { keep.insert(idx[0]); keep.formUnion(idx.suffix(perKey - 1)) } else { keep.formUnion(idx) }
        }
        var out = es.indices.filter(keep.contains)
        if out.count > cap {
            let gone = out.filter { !live.contains(es[$0].key) }
            let drop = Set(gone.prefix(out.count - cap))
            out.removeAll(where: drop.contains)
        }
        if out.count > cap { out.removeFirst(out.count - cap) }
        return out.map { es[$0] }
    }
}

// MARK: - git 历史里的线索（没有账本记录的用：标明是推断）

/// 记忆仓库里最早收进某个文件 / 某条候选的那次提交
struct MemoryGitFirst: Equatable {
    var commit: String
    var date: Date
    var subject: String
}

enum MemoryGitHistory {
    /// 每个文件第一次出现的提交（改名的当新文件）
    static let addedArgs = ["-c", "core.quotePath=false", "log", "--reverse", "--no-renames", "--diff-filter=A", "--name-only", "--format=@%h%x09%aI%x09%s"]
    /// LEARNING.md 每一次的改动（找每条候选第一次出现的那次）
    static let learningArgs = ["log", "--reverse", "--format=@%h%x09%aI%x09%s", "-p", "--unified=0", "--", "LEARNING.md"]

    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    private static func header(_ line: Substring) -> MemoryGitFirst? {
        let parts = line.dropFirst().split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let d = iso.date(from: String(parts[1])) else { return nil }
        return MemoryGitFirst(commit: String(parts[0]), date: d, subject: String(parts[2]))
    }

    /// `git log --reverse --diff-filter=A --name-only --format=@…` → 路径 → 第一次出现的提交
    static func firstAdded(_ log: String) -> [String: MemoryGitFirst] {
        var out: [String: MemoryGitFirst] = [:]
        var cur: MemoryGitFirst?
        for line in log.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("@") { cur = header(line); continue }
            guard let c = cur else { continue }
            let path = line.trimmingCharacters(in: .whitespaces)
            if !path.isEmpty, out[path] == nil { out[path] = c }
        }
        return out
    }

    /// `git log --reverse -p --unified=0 -- LEARNING.md` → 候选名字 → 第一次出现的提交
    static func firstCandidates(_ log: String) -> [String: MemoryGitFirst] {
        var out: [String: MemoryGitFirst] = [:]
        var cur: MemoryGitFirst?
        for line in log.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("@") && !line.hasPrefix("@@") { cur = header(line); continue }
            guard let c = cur, line.hasPrefix("+"), !line.hasPrefix("+++") else { continue }
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("- ") else { continue }
            let n = MemoryInventory.parseLearning(body).name
            if !n.isEmpty, out[n] == nil { out[n] = c }
        }
        return out
    }

    /// 读记忆仓库（git 不能用时两样都是空的）
    static func load() -> (files: [String: MemoryGitFirst], candidates: [String: MemoryGitFirst]) {
        let a = AgentMemory.git(addedArgs), l = AgentMemory.git(learningArgs)
        return (a.ok ? firstAdded(a.out) : [:], l.ok ? firstCandidates(l.out) : [:])
    }
}

// MARK: - 撤销一次改动

/// 只回退某一次提交里对一条记忆（它的文件、索引行、证据文件；从候选升上来的连同那行候选）的改动。
/// 不用 git revert（那会把那次提交里别的记忆也一起退掉）：逐个比——现在的内容还和那次提交之后一模一样，才换回那次之前的；
/// 有一处后来又改过就整个不动，如实说哪里改过。撤销本身由调用的人当成设置页的一次操作提交、记账
enum MemoryRevert {
    enum Outcome: Equatable {
        /// 改了这几个路径
        case done([String])
        /// 后来又改过的地方（给人看的）
        case conflict([String])
        case failed(String)
        var paths: [String] { if case .done(let p) = self { return p }; return [] }
    }

    /// 某个版本里的文件（不存在为 nil）
    private static func show(_ rev: String?, _ path: String) -> String? {
        guard let rev else { return nil }
        let r = AgentMemory.gitRaw(["show", "\(rev):\(path)"])
        return r.ok ? r.out : nil
    }

    static func indexLine(_ text: String?, target: String) -> String? {
        text?.components(separatedBy: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") && MemoryInventory.parseIndex($0).file == target }
    }

    static func learningLine(_ text: String?, name: String) -> String? {
        text?.components(separatedBy: "\n").first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") && MemoryInventory.parseLearning($0).name == name }
    }

    /// 把 text 里认得出的那一行换成 new（nil = 删掉）；现在没有那一行就插回去：插在「之前」版本里它上面那一行的后面，找不到就放最后
    static func replacing(_ text: String, old: String?, new: String?, before: String?) -> String {
        var ls = text.components(separatedBy: "\n")
        if let old, let i = ls.firstIndex(of: old) {
            if let new { ls[i] = new } else { ls.remove(at: i) }
        } else if let new {
            var at: Int?
            if let b = before?.components(separatedBy: "\n"), let j = b.firstIndex(of: new), j > 0, let k = ls.firstIndex(of: b[j - 1]) { at = k + 1 }
            if at == nil {
                // 放在最后一行内容后面（结尾的空行留在最后）
                var end = ls.count
                while end > 0, ls[end - 1].isEmpty { end -= 1 }
                at = end
            }
            ls.insert(new, at: at!)
        }
        return ls.joined(separator: "\n")
    }

    static func revert(key: String, commit: String, base: String?, dir: URL) -> Outcome {
        guard let folder = MemoryFolder(dir) else { return .failed("无法核实记忆目录") }
        guard [commit, base].compactMap({ $0 }).allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isHexDigit) }) else {
            return .failed("无法核实记录的提交号")
        }
        guard AgentMemory.git("cat-file", "-e", commit + "^{commit}").ok else { return .failed("记忆仓库里找不到提交 \(commit)（git 不能用，或者历史被改过）") }
        let before: String? = base ?? {
            let r = AgentMemory.git("rev-parse", "--verify", "-q", commit + "^")
            return r.ok && !r.out.isEmpty ? r.out : nil
        }()
        let changedOut = before.map { AgentMemory.git("-c", "core.quotePath=false", "diff", "--name-only", "--no-renames", $0, commit) }
            ?? AgentMemory.git("-c", "core.quotePath=false", "show", "--name-only", "--format=", commit)
        guard changedOut.ok else { return .failed("读不到那次提交改了什么") }
        let changed = Set(changedOut.out.split(separator: "\n").map(String.init))

        // 这条记忆认哪几个名字；整份要换回去的文件；要改的行
        var files: [String] = []
        var exact: [String] = []
        var indexTarget: String?
        var learningName: String?
        if key.hasPrefix("mem:") {
            let f = String(key.dropFirst(4))
            guard MemoryFolder.memoryName(f) else { return .failed("无法核实记忆文件的位置") }
            let fm = MemoryInventory.frontmatter(show(commit, f) ?? show(before, f) ?? "")
            exact = MemoryEvidence.exactNames(file: f, name: fm["name"] ?? "")
            if changed.contains(f) { files.append(f) }
            indexTarget = f
            learningName = String(f.dropLast(f.hasSuffix(".md") ? 3 : 0))
        } else if key.hasPrefix("cand:") {
            let n = String(key.dropFirst(5))
            guard MemoryFolder.memoryName(n + ".md") else { return .failed("无法核实候选文件的位置") }
            exact = MemoryEvidence.exactNames(file: n + ".md", name: n)
            if changed.contains(n + ".md") { files.append(n + ".md") }
            learningName = n
        } else {
            return .failed("这一类改动不能单独撤销")
        }
        // 那次提交里一起写的证据：按名字对得上的，或者记忆正文 / 候选行里写着的
        let mentioned = Set(MemoryEvidence.refs(in: [files.first.flatMap { show(commit, $0) }, learningName.flatMap { learningLine(show(commit, "LEARNING.md"), name: $0) }]
            .compactMap { $0 }.joined(separator: "\n")))
        for f in changed.sorted() where f.hasPrefix("cases/") {
            let name = String(f.dropFirst(6))
            guard MemoryFolder.component(name), name.hasSuffix(".md"), !name.hasPrefix(".") else { continue }
            let c = MemoryInventory.CaseFile(name: name, heading: MemoryEvidence.heading(show(commit, f) ?? show(before, f) ?? ""))
            if mentioned.contains(name) || !MemoryEvidence.matchByName(exact: exact, cases: [c], claimed: []).isEmpty { files.append(f) }
        }
        // 索引行、候选行：只动这一条的那一行
        struct LineEdit { let path: String; let after: String?; let before: String?; let beforeText: String?; let what: String }
        var edits: [LineEdit] = []
        if let t = indexTarget, changed.contains("MEMORY.md") {
            let a = indexLine(show(commit, "MEMORY.md"), target: t), b = indexLine(show(before, "MEMORY.md"), target: t)
            if a != b {
                edits.append(LineEdit(path: "MEMORY.md", after: a, before: b, beforeText: show(before, "MEMORY.md"), what: "MEMORY.md 里「\(t)」那一行"))
            }
        }
        if let n = learningName, changed.contains("LEARNING.md") {
            let a = learningLine(show(commit, "LEARNING.md"), name: n), b = learningLine(show(before, "LEARNING.md"), name: n)
            if a != b {
                edits.append(LineEdit(path: "LEARNING.md", after: a, before: b, beforeText: show(before, "LEARNING.md"), what: "LEARNING.md 里候选「\(n)」那一行"))
            }
        }
        guard !files.isEmpty || !edits.isEmpty else { return .failed("那次提交里没有这一条的改动") }

        // 先全部比一遍：有一处后来又改过就整个不动
        var conflicts: [String] = []
        var restore: [MemoryFolder.Edit] = []
        do {
            for f in files {
                let evidence = f.hasPrefix("cases/")
                let name = evidence ? String(f.dropFirst(6)) : f
                guard let parent = evidence ? folder.child("cases", create: true) : folder else {
                    return .failed("无法核实证据目录")
                }
                let cur = try parent.data(name)
                if cur != show(commit, f).map({ Data($0.utf8) }) { conflicts.append(f); continue }
                restore.append(.init(folder: parent, name: name, before: cur, after: show(before, f).map { Data($0.utf8) }))
            }
            for e in edits {
                let text = try folder.text(e.path)
                let rows = (text ?? "").components(separatedBy: "\n").filter { line in
                    guard line.trimmingCharacters(in: .whitespaces).hasPrefix("- ") else { return false }
                    if e.path == "LEARNING.md" { return MemoryInventory.parseLearning(line).name == learningName }
                    return MemoryInventory.parseIndex(line).file == indexTarget
                }
                guard rows.count <= 1, rows.first == e.after else { conflicts.append(e.what); continue }
                let updated = replacing(text ?? "", old: rows.first, new: e.before, before: e.beforeText)
                restore.append(.init(folder: folder, name: e.path, before: text.map { Data($0.utf8) }, after: Data(updated.utf8)))
            }
            guard conflicts.isEmpty else { return .conflict(conflicts) }
            try MemoryFolder.apply(restore)
        } catch {
            return .failed(error.localizedDescription)
        }
        return .done(files + edits.map(\.path))
    }
}

// MARK: - 活的那一个

/// 接在应用里：会话的活动从 AgentSession.monitor 来，谁开的从 MemorySourceHooks 和 Coordinator 来（main.swift 接上）。
/// 主线程上记各会话的每一轮；看目录、记账、提交都在后台的串行队列上
final class MemorySources {
    static let shared = MemorySources()
    /// 账本有了新的（记忆页重读）：主线程上发
    static let didChange = Notification.Name("tapkite.memory-sources.changed")

    /// 对话记录 id → 用户最近说的那句（main.swift 接 History）：一轮开始时记下，当「当时用户说的那句」
    var excerpt: (UUID) -> String? = { _ in nil }
    /// 一轮停下后等多久再看目录（几个对话前后脚停下时并成一次）
    var observeDelay: TimeInterval = 1
    /// 后台整理最多跑多久就当它结束了（防它没报结束、一直不让提交）
    var dreamHoldLimit: TimeInterval = 2 * 3600

    // 主线程上的
    private var windows: [MemoryWindow] = []
    private var origins: [String: MemorySourceOrigin] = [:]
    /// 等收尾才知道对话记录的会话（后台整理、自动任务）：一轮停下时先不看目录，等 settle
    private var waiting: Set<String> = []
    /// 后台整理开始的时刻：到整理结束之前不插提交
    private var dreamSince: Date?
    private var scheduled = false

    // 队列上的
    private let queue = DispatchQueue(label: "tapkite.memory-sources", qos: .utility)
    private var scan: MemoryScan?
    private var loaded = false
    private var appended = 0
    private var deferrals = 0

    private var memoryDir: URL { AgentMemory.memoryDir }

    /// 启动：.tapkite/ 写进 .gitignore，看一眼目录（第一次：记下现在的样子，升级前没提交的改动单独提交；
    /// 以后：TapKite 没开的时候改的记成来源不明、提交），清理账本
    func start() {
        let fm = FileManager.default
        for url in [AgentMemory.root, memoryDir, AgentMemory.skillsDir, AgentMemory.draftsDir] {
            if fm.fileExists(atPath: url.path), MemoryFolder(url) == nil { return }
        }
        AgentMemory.ensureLayout()
        guard let root = MemoryFolder(memoryDir) else { return }
        do { _ = try root.text(".gitignore") } catch { return }
        // .gitignore 在主线程上改（后台整理启动时也在主线程上改它，两边都是读了再写，错开才不会丢一行）；只在缺这一行时才跑 git
        for folder in AgentMemory.ledgerFolders { AgentMemory.ignore(folder + "/") }
        let ctx = context()
        queue.async {
            // 补的这一行单独提交，不混进「升级前留下的改动」里
            AgentMemory.commit("来源账本不进 git", paths: [".gitignore"])
            self.run(ctx, startup: true)
        }
    }

    // MARK: 会话报来的

    func describe(session: String, origin: MemorySourceOrigin, waitForSettle: Bool) {
        var o = origin
        // 整理可能在进行中关闭记录保存。账本始终使用本地关联号，服务端会话号只用于内存中接收事件。
        if o.kind == .dream { o.session = "dream-" + UUID().uuidString }
        else if o.kind != .settings, o.session == nil { o.session = session }
        origins[session] = o
        if waitForSettle { waiting.insert(session) } else { waiting.remove(session) }
    }

    /// 一轮开始 / 停下（at：会话那边真正开始 / 停下的时刻）
    func activity(session: String, running: Bool, at: Date) {
        if running {
            var o = origins[session]
            // 用户的对话：这一轮开始时用户说的那句（记录里最后一句用户的话）
            if o?.kind == .conversation, let c = o?.conversation, let t = excerpt(c) { o?.excerpt = MemoryCommitMessage.clip(t, 120) }
            windows.append(MemoryWindow(session: session, origin: o, start: at))
        } else {
            guard let i = windows.lastIndex(where: { $0.session == session && $0.end == nil }) else { return }
            windows[i].end = at
            if !waiting.contains(session) { schedule() }
        }
        prune()
    }

    /// 用过的工具：只留提到记忆 / 技能目录的（几个对话同时在跑时，靠它认是谁改的）
    func tool(session: String, title: String, detail: String?) {
        let s = [title, detail ?? ""].joined(separator: "\n")
        guard s.range(of: "memory", options: .caseInsensitive) != nil || s.range(of: "skills", options: .caseInsensitive) != nil
                || s.contains("cases/") else { return }
        guard let i = windows.lastIndex(where: { $0.session == session }) else { return }
        if windows[i].touched.count < 80 { windows[i].touched.append(String(s.prefix(600))) }
    }

    /// 后台整理、自动任务收尾：补上对话记录 id，看一眼目录、提交
    func settle(session: String, conversation: UUID?) {
        waiting.remove(session)
        fill(session, conversation)
        request(patch: Patch(session: session, conversation: conversation))
    }

    /// 后台整理开始前：先把手上的改动记账、各自提交（同步做完：紧接着就是整理前快照，不能让它把这些扫进去），然后不再插提交
    func dreamWillStart() {
        request(sync: true)
        dreamSince = Date()
    }

    /// 后台整理结束：这期间看到的改动都记成整理后的那次提交（base..head 是这一轮的提交范围）
    func dreamDidEnd(session: String?, conversation: UUID?, base: String?, head: String?, basis: [String: [MemorySourceBasis]] = [:]) {
        if let s = session { waiting.remove(s); fill(s, conversation) }
        dreamSince = nil
        let localID = session.flatMap { origins[$0]?.session }
        request(mode: .assign(base: base, head: head), patch: Patch(session: localID, conversation: conversation, dream: (base, head), basis: basis))
    }

    /// 设置页里 TapKite 自己做的一件事（删除、采用技能、撤销一次改动）：body 返回动了哪几个路径（相对记忆目录，或技能的名字），
    /// 当成一个只跑了这一下的「会话」记账（几个对话同时在跑时，靠这几个路径认出是它），然后看目录、提交
    func performing(_ note: String, _ body: () -> [String]) {
        let start = Date()
        let paths = body()
        guard !paths.isEmpty else { return }
        windows.append(MemoryWindow(session: "settings-" + UUID().uuidString, origin: MemorySourceOrigin(kind: .settings, excerpt: note),
                                    start: start, end: Date(), touched: paths))
        request()
    }

    /// 撤销账本里的一次改动：先把手上的改动提交掉，再在队列上逐个比、换回去（MemoryRevert），换了的当成设置页的一次操作提交
    func revert(_ e: MemorySourceEntry, title: String, completion: @escaping (MemoryRevert.Outcome) -> Void) {
        guard let commit = e.commit else { completion(.failed("这一次没有提交号，撤不回去")); return }
        let ctx = context(), start = Date(), dir = memoryDir
        queue.async {
            self.run(ctx)
            let out = MemoryRevert.revert(key: e.key, commit: commit, base: e.base, dir: dir)
            DispatchQueue.main.async {
                if !out.paths.isEmpty {
                    self.windows.append(MemoryWindow(session: "settings-" + UUID().uuidString,
                                                     origin: MemorySourceOrigin(kind: .settings, excerpt: "撤销 \(commit) 对「\(title)」的改动"),
                                                     start: start, end: Date(), touched: out.paths))
                    self.request()
                }
                completion(out)
            }
        }
    }

    /// 现在就看一眼（记忆页打开时：抓手动改过的）
    func observe() { request() }
    /// 同步看一眼（测试、整理开始前）
    func observeNow() { request(sync: true) }

    // MARK: 内部

    private func fill(_ session: String, _ conversation: UUID?) {
        origins[session]?.conversation = conversation
        for i in windows.indices where windows[i].session == session { windows[i].origin?.conversation = conversation }
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + observeDelay) { [weak self] in
            self?.scheduled = false
            self?.request()
        }
    }

    /// 停下一个小时以上、不再等收尾的轮次不要了
    private func prune() {
        let cutoff = Date().addingTimeInterval(-3600)
        windows.removeAll { w in (w.end.map { $0 < cutoff } ?? false) && !waiting.contains(w.session) }
    }

    enum Mode: Equatable { case normal, assign(base: String?, head: String?) }

    struct Patch {
        var session: String?
        var conversation: UUID?
        /// 后台整理结束：等着的条目记成这次提交
        var dream: (base: String?, head: String?)? = nil
        /// 后台整理结束：这一轮每条记忆依据的对话（账本的键 → 那几次对话），补记到这个会话写下的那几条上
        var basis: [String: [MemorySourceBasis]] = [:]
    }

    struct Context {
        var windows: [MemoryWindow]
        var hold: Bool
        var now: Date
        var mode: Mode = .normal
        var patch: Patch? = nil
        /// 能不能推到下一次再看（同步的那几次——整理开始前、测试——不推：调用的人等着它做完）
        var allowDefer = false
    }

    private func context(mode: Mode = .normal, patch: Patch? = nil) -> Context {
        let now = Date()
        let hold = dreamSince.map { now.timeIntervalSince($0) < dreamHoldLimit } ?? false
        return Context(windows: windows, hold: hold, now: now, mode: mode, patch: patch)
    }

    private func request(sync: Bool = false, mode: Mode = .normal, patch: Patch? = nil) {
        var ctx = context(mode: mode, patch: patch)
        // 收尾补记的那几次也不推：补记要和这一次看到的一起做
        ctx.allowDefer = !sync && mode == .normal && patch == nil
        if sync { queue.sync { self.run(ctx) } } else { queue.async { self.run(ctx) } }
    }

    /// 队列上：看目录 → 记账 → 提交 → 补记（收尾时的对话记录 id、整理的提交号）
    private func run(_ ctx: Context, startup: Bool = false) {
        let dir = memoryDir
        guard MemoryFolder(dir) != nil else { return }
        if !loaded { scan = MemoryLedger.readScan(dir); loaded = true }
        var changed = false
        guard let prev = scan else {
            // 第一次：记下现在的样子；之前没提交的改动单独提交，不算到任何对话头上
            let s = MemoryScan.take(memory: dir, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: nil, now: ctx.now)
            scan = s
            MemoryLedger.writeScan(s, dir)
            if let h = AgentMemory.commit("升级前留下的改动（来源不明）") { Log.info("记忆来源：升级前留下的改动单独提交了（\(h)）") }
            return
        }
        let now = MemoryScan.take(memory: dir, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: prev, now: ctx.now)
        if !now.sameStamps(prev) {
            let changes = MemoryScan.diff(prev, now)
            // 有一处是在「记下各会话在跑的样子」之后才写的（请求排在队列里那一会儿，有个对话刚开始就写了）：
            // 拿旧的样子判断会把它记成来源不明。这次先不看，回主线程拿新的样子再来（最多连着推 3 次，防修改时间在未来的怪文件）
            let late = changes.contains { c in c.time.map { $0 > ctx.now.addingTimeInterval(0.5) && $0 <= Date().addingTimeInterval(1) } ?? false }
            if late, ctx.allowDefer, deferrals < 3 {
                deferrals += 1
                DispatchQueue.main.async { self.request() }
                return
            }
            deferrals = 0
            if !changes.isEmpty {
                var entries = changes.map { MemoryAttribute.entry($0, MemoryAttribute.attribute($0, windows: ctx.windows, since: prev.at, now: ctx.now), now: ctx.now) }
                let tracked = changes.indices.filter { !changes[$0].paths.isEmpty }
                if !tracked.isEmpty {
                    if ctx.hold {
                        for i in tracked { entries[i].held = true }
                    } else if case .assign(let base, let head) = ctx.mode {
                        // 整理后的那次提交已经把它们收进去了；整理没跑起来（没有提交）的先挂着，下面补记时一起收
                        for i in tracked { if let head { entries[i].commit = head; entries[i].base = base } else { entries[i].held = true } }
                    } else {
                        let msg = MemoryCommitMessage.make(entries: entries, changes: changes)
                        var paths: [String] = []
                        for i in tracked { for p in changes[i].paths where !paths.contains(p) { paths.append(p) } }
                        var hash = AgentMemory.commit(msg, paths: paths)
                        if hash == nil {
                            // 已经被提交了（Agent 自己 git commit 了）：记那次提交；git 不能用就空着
                            let r = AgentMemory.git(["log", "-1", "--format=%h%x09%at", "--"] + paths)
                            let parts = r.out.split(separator: "\t")
                            if r.ok, parts.count == 2, let t = Double(parts[1]), t >= prev.at.timeIntervalSince1970 - 5 { hash = String(parts[0]) }
                            if hash == nil { Log.info("记忆来源：这次的改动没提交上（git 不能用，或者没有可提交的）：\(msg)") }
                        }
                        for i in tracked { entries[i].commit = hash }
                    }
                }
                guard MemoryLedger.append(entries, dir) else {
                    Log.info("记忆来源：未能写入本地账本，保留上次的扫描位置")
                    return
                }
                appended += entries.count
                changed = true
                Log.info("记忆来源：" + entries.map { "\($0.key) \($0.change.rawValue) ← \(Self.describe($0))\($0.commit.map { "（\($0)）" } ?? "")" }.joined(separator: "；"))
            }
            scan = now
            MemoryLedger.writeScan(now, dir)
        }
        if let p = ctx.patch, applyPatch(p, dir: dir) { changed = true }
        if startup {
            // 上次整理没收尾就退出了之类，留着没提交的：收一次，等着的条目记成它
            if !ctx.hold, !AgentMemory.git("status", "--porcelain").out.isEmpty, let h = AgentMemory.commit("之前没提交上的改动（来源不明）") {
                var es = MemoryLedger.read(dir)
                var hit = false
                for i in es.indices where es[i].held == true { es[i].held = nil; es[i].commit = h; hit = true }
                if hit { MemoryLedger.write(es, dir) }
                changed = true
            }
            compact(dir: dir, live: now.liveKeys, now: ctx.now)
        } else if appended > 300 {
            compact(dir: dir, live: now.liveKeys, now: ctx.now)
        }
        if changed { DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) } }
    }

    /// 收尾时补记：这个会话写下的条目补上对话记录 id；后台整理结束时，等着的条目记成整理后的那次提交
    private func applyPatch(_ p: Patch, dir: URL) -> Bool {
        var es = MemoryLedger.read(dir)
        var hit = false
        // 整理没跑起来（没有整理后的提交）：这期间看到、还没提交的改动自己收一次
        var dream = p.dream
        if let d = dream, d.head == nil, es.contains(where: { $0.held == true }) {
            dream = (nil, AgentMemory.commit("后台整理期间看到的改动（整理没正常结束）"))
        }
        for i in es.indices {
            if let s = p.session, let c = p.conversation {
                if es[i].origin?.session == s, es[i].origin?.conversation == nil { es[i].origin?.conversation = c; hit = true }
                if var cs = es[i].candidates, cs.contains(where: { $0.session == s && $0.conversation == nil }) {
                    for j in cs.indices where cs[j].session == s && cs[j].conversation == nil { cs[j].conversation = c }
                    es[i].candidates = cs
                    hit = true
                }
            }
            if let d = dream, es[i].held == true {
                es[i].held = nil
                es[i].commit = d.head
                es[i].base = d.base
                hit = true
            }
            if let s = p.session, es[i].origin?.kind == .dream, es[i].origin?.session == s, es[i].basis == nil, let b = p.basis[es[i].key], !b.isEmpty {
                es[i].basis = b
                hit = true
            }
        }
        if hit { MemoryLedger.write(es, dir) }
        return hit
    }

    private func compact(dir: URL, live: Set<String>, now: Date) {
        appended = 0
        let es = MemoryLedger.read(dir)
        let kept = MemoryLedger.prune(es, live: live, now: now)
        if kept.count != es.count { MemoryLedger.write(kept, dir) }
    }

    /// 日志里的一句：谁做的
    static func describe(_ e: MemorySourceEntry) -> String {
        if let o = e.origin { return MemoryCommitMessage.label(o) + (e.byTool == true ? "（按工具调用认的）" : "") }
        if let cs = e.candidates, !cs.isEmpty { return "\(cs.count) 个对话之一" }
        return "来源不明"
    }
}
