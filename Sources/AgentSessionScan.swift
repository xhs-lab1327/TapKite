// 扫一遍、按预算截成摘录；每个文件读到哪
import Foundation

// MARK: - 每个文件读到哪（下一轮接着读）

/// ~/tapkite/.tapkite/agent-sessions.json：文件 → 最近几次读到哪。只是加速：没有、对不上（文件变小了、换了一个）就从头读
final class AgentMarkStore {
    let url: URL
    private(set) var marks: [String: [AgentFileMark]] = [:]

    init(url: URL) {
        self.url = url
        // 时间按秒数存（不截成整秒：记号的时间早一点晚一点都会让「之前的内容早于这一刻」不成立）
        if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: [AgentFileMark]].self, from: d) { marks = m }
    }

    /// 能用的那个：在 since 以前记下的（之前的内容都早于 since）、文件还是那个文件、没变小；取最靠后的
    func best(for path: String, since: Date, size: UInt64, inode: UInt64) -> AgentFileMark? {
        (marks[path] ?? []).filter { $0.at <= since && $0.offset <= size && $0.inode == inode && $0.size <= size }.max { $0.offset < $1.offset }
    }

    /// 记下这一次读到哪（每个文件留最近 3 个）；30 天没碰的文件忘掉
    func record(_ path: String, _ m: AgentFileMark, now: Date) {
        var list = (marks[path] ?? []).filter { $0.inode == m.inode && $0.offset <= m.offset }
        list.removeAll { $0.offset == m.offset }
        list.append(m)
        marks[path] = Array(list.sorted { $0.at < $1.at }.suffix(3))
        marks = marks.filter { _, v in (v.last?.at ?? .distantPast) > now.addingTimeInterval(-30 * 86400) }
    }

    /// 整批续读位置一起保存。折算每份文件的位置时如果撤回，内存和磁盘都沿用旧值。
    func save(_ updates: [(String, AgentFileMark)], at now: Date, progress: Progress?) {
        let previous = marks
        for (path, mark) in updates {
            guard progress?.isCancelled != true else { marks = previous; return }
            record(path, mark, now: now)
        }
        guard progress?.isCancelled != true else { marks = previous; return }
        save()
    }

    func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(marks) { try? d.write(to: url, options: .atomic) }
    }
}

// MARK: - 扫一遍

struct AgentScan {
    var sources: [AgentSessionSource]
    var config: AgentSessionsConfig
    var exclusions: AgentSessionExclusions
    var limits = AgentExcerptLimits()
    /// nil = 不记读到哪（每次从头读）
    var marks: AgentMarkStore? = nil
    var git = AgentGit()
    var clock: () -> Date = { Date() }
    var calendar: Calendar = .current

    static func discoveryStart(_ now: Date) -> Date { now.addingTimeInterval(-14 * 86400) }

    /// 后台整理也能完成首次初始化，不依赖用户打开过设置页。
    func runForDream(since: Date, until: Date, progress: Progress? = nil, completion: @escaping (AgentActivity?) -> Void) {
        let worker = DispatchQueue.global(qos: .utility)
        func start(_ current: AgentSessionsConfig) {
            guard current.enabled, progress?.isCancelled != true else { completion(nil); return }
            var pending = self
            pending.config = current
            let scan = pending
            worker.async {
                let activity = scan.run(since: since, until: until, progress: progress)
                DispatchQueue.main.async {
                    completion(progress?.isCancelled != true && activity.permitted(by: AgentSessionsConfig.load()) ? activity : nil)
                }
            }
        }
        guard config.enabled, let cutoff = config.initialCutoff(at: until) else { start(config); return }
        worker.async {
            let selected = sources.filter { config.includes(agent: $0.id) }
            let found = Self.discover(sources: selected, exclusions: exclusions,
                                      since: Self.discoveryStart(cutoff), git: git, through: cutoff, progress: progress)
            DispatchQueue.main.async {
                guard progress?.isCancelled != true else { completion(nil); return }
                start(AgentSessionsConfig.initializeForScan(found, now: until))
            }
        }
    }

    /// 这一轮看哪段时间：上一次看到哪（externalSince）→ 上次整理 → 一天前；最多回看 maxDays 天
    static func since(last: Date?, lastRun: Date?, now: Date, maxDays: Int) -> Date {
        let floor = now.addingTimeInterval(-Double(maxDays) * 86400)
        return max(last ?? lastRun ?? now.addingTimeInterval(-86400), floor)
    }

    func run(since: Date, until: Date, progress: Progress? = nil) -> AgentActivity {
        let empty = AgentActivity(since: since, until: until)
        guard config.enabled, progress?.isCancelled != true else { return empty }
        let t0 = Date()
        // 读到哪记在「这一轮看到 until 为止」：下一轮从 until 看起（since = 这一轮的 until），记号正好用得上
        let stamp = min(clock(), until)
        let deadline = t0.addingTimeInterval(limits.seconds)
        var act = AgentActivity(since: since, until: until)
        var logs: [(AgentSessionLog, AgentProjectRoot)] = []
        var skipped: [String: Int] = [:]
        var g = git
        g.timeout = limits.gitTimeout
        var lookup = AgentProjectLookup(exclusions: exclusions, git: g, progress: progress, deadline: deadline)
        func exclude(_ why: String, _ n: Int = 1) { act.stats.excluded[why, default: 0] += n }
        // 扫描中撤回时连内存里的续读位置也保留原样。
        var pendingMarks: [(String, AgentFileMark)] = []
        func record(_ path: String, _ mark: AgentFileMark) {
            guard let marks else { return }
            if progress == nil { marks.record(path, mark, now: stamp) }
            else { pendingMarks.append((path, mark)) }
        }
        for source in sources {
            guard progress?.isCancelled != true else { return empty }
            let src = progress.map(source.observing) ?? source
            guard config.includes(agent: src.id) else { act.notes.append("\(src.name) 没勾，没看"); continue }
            let files = src.files(modifiedSince: since)
            act.stats.files += files.count
            for f in files {
                guard progress?.isCancelled != true else { return empty }
                if Date() > deadline { act.stats.timedOut = true; exclude("时间到了没读到"); continue }
                guard let head = src.head(f) else { exclude("读不出工作目录"); continue }
                if head.subagent { exclude("子任务"); continue }
                if let why = exclusions.reason(head.cwd) { exclude(why); continue }
                guard progress?.isCancelled != true else { return empty }
                guard let pr = lookup.project(head.cwd) else {
                    if Date() >= deadline { act.stats.timedOut = true }
                    exclude(AgentScanStats.unverifiedProject)
                    continue
                }
                guard progress?.isCancelled != true else { return empty }
                guard let st = AgentSessions.stat(f) else { exclude("读不了"); continue }
                let included = config.includes(project: pr.root)
                if !included, config.known.contains(pr.root) { exclude("没勾的项目"); continue }
                var mark = marks?.best(for: f.path, since: since, size: st.size, inode: st.inode)
                if let saved = mark, !saved.matches(head, project: pr) { mark = nil }
                guard var log = src.read(f, since: since, mark: mark, limits: limits, deadline: deadline) else { exclude("读不了"); continue }
                guard progress?.isCancelled != true else { return empty }
                // 预读与摘录共用检查，空轮也不能越过一次目录变化。读到一半或跳过超长行都无法确认归属。
                if included {
                    if mark != nil { act.stats.resumed += 1 }
                    act.stats.read += 1
                    act.stats.bytes += log.bytes
                    act.stats.longLines += log.longLines
                } else { act.stats.peeked += 1 }
                log.directories.add(head.cwd)
                log.directories.add(log.cwd)
                guard !log.timedOut, log.longLines == 0, let trees = lookup.worktrees(log.directories, in: pr) else {
                    if log.timedOut || Date() >= deadline { act.stats.timedOut = true }
                    exclude(AgentScanStats.unverifiedProject)
                    continue
                }
                if log.directories.paths.count == 1, log.endOffset <= st.size {
                    record(f.path, AgentFileMark(offset: log.endOffset, at: stamp, size: st.size, inode: st.inode, cwd: log.cwd,
                                                session: log.session, branch: log.branch, checkedRoot: pr.root))
                }
                if !included {
                    // 没见过的新项目只数份数，内容不留、不进摘录。
                    exclude("没勾的项目")
                    if !log.rounds.isEmpty { skipped[pr.root, default: 0] += 1 }
                    continue
                }
                act.stats.allRounds += log.totalRounds
                for (k, v) in log.dropped { act.stats.dropped[k, default: 0] += v }
                if log.rounds.isEmpty { exclude("这段时间没有对话"); continue }
                log.worktrees = trees
                if trees.count > 1 { log.branch = nil }
                logs.append((log, pr))
            }
        }
        guard progress?.isCancelled != true else { return empty }
        // 按项目归
        var byRoot: [String: (AgentProjectRoot, [AgentSessionLog])] = [:]
        for (log, pr) in logs { byRoot[pr.root, default: (pr, [])].1.append(log) }
        var projects: [AgentProjectExcerpt] = byRoot.values.map { pr, ls in
            AgentProjectExcerpt(key: "", root: pr.root, name: (pr.root as NSString).lastPathComponent, isGit: pr.isGit,
                                sessions: ls.sorted { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) })
        }
        // 重名的带上一级目录
        let names = Dictionary(grouping: projects, by: \.name)
        for i in projects.indices where (names[projects[i].name]?.count ?? 0) > 1 {
            let parent = ((projects[i].root as NSString).deletingLastPathComponent as NSString).lastPathComponent
            projects[i].name = parent + "/" + projects[i].name
        }
        projects.sort { a, b in a.weight != b.weight ? a.weight > b.weight : a.ended > b.ended }
        for i in projects.indices { projects[i].key = "P\(i + 1)" }
        // 可以查证的：最要紧的几个 git 仓库（交付到哪一步由整理那一轮去看；其余只凭摘录写）
        for i in projects.indices.filter({ projects[$0].isGit }).prefix(limits.verify) { projects[i].verify = true }
        act.projects = Self.budgeted(projects, limits: limits, calendar: calendar)
        act.skipped = skipped.map { AgentSkippedProject(root: $0.key, name: ($0.key as NSString).lastPathComponent, sessions: $0.value) }
            .sorted { $0.sessions != $1.sessions ? $0.sessions > $1.sessions : $0.name < $1.name }
        guard progress?.isCancelled != true else { return empty }
        marks?.save(pendingMarks, at: stamp, progress: progress)
        act.stats.sessions = logs.count
        act.stats.rounds = projects.reduce(0) { $0 + $1.rounds }
        act.stats.seconds = Date().timeIntervalSince(t0)
        act.stats.chars = Self.file(act, limits: limits, calendar: calendar).count
        if act.stats.timedOut { act.notes.append("其它项目的会话读到 \(Int(limits.seconds)) 秒还没读完，用了已经读到的") }
        return act
    }

    // MARK: 摘录（按预算截）

    /// 每个项目一段：先整份写，超了预算就一级级收（只留头一轮和最近几轮、句子再截短、旧的会话只留一行），最后硬截
    static func budgeted(_ projects: [AgentProjectExcerpt], limits: AgentExcerptLimits, calendar: Calendar) -> [AgentProjectExcerpt] {
        guard !projects.isEmpty else { return [] }
        let header = 400
        let full = min(projects.count, limits.projects)
        let per = max(limits.projectFloor, min(limits.project, (limits.total - header - (projects.count - full) * 120) / max(1, full)))
        return projects.enumerated().map { i, p in
            var x = p
            if i < full {
                (x.text, x.omitted) = render(p, budget: per, limits: limits, calendar: calendar)
            } else {
                // 项目太多：只写一行名字和数
                x.text = headLines(p, calendar: calendar).joined(separator: "\n") + "\n（项目太多，这个只列了名字和数）\n"
                x.omitted = p.rounds
            }
            return x
        }
    }

    /// 一个项目的开头几行：名字、Agent 和会话数、时间；可以查证的写明项目目录和各个 worktree（整理时去哪看）；最后一轮的事实
    static func headLines(_ p: AgentProjectExcerpt, calendar: Calendar) -> [String] {
        var counts: [String] = []
        for a in p.agents { counts.append(AgentSessions.name(a) + " \(p.sessions.filter { $0.agent == a }.count) 份会话") }
        var out = ["## \(p.key) \(p.name)（\(counts.joined(separator: "、")) · \(AgentSessions.span(p.started, p.ended, calendar: calendar))）"]
        if !p.isGit {
            out.append("- 不是 git 仓库：只凭摘录写")
        } else if p.verify {
            let more = p.trees.dropFirst()
            out.append("- 可以查证：项目目录 \(p.root)" + (more.isEmpty ? "" : "；worktree " + more.joined(separator: "、")))
        } else {
            out.append("- 这一轮不查证：只凭摘录写")
        }
        switch p.ending {
        case .done: break
        case .noReply: out.append("- 最后一轮：你说完以后 Agent 没回完就停了（TapKite 按记录定的，停在哪照这个写）")
        case .interrupted: out.append("- 最后一轮：被你打断了（TapKite 按记录定的，停在哪照这个写）")
        }
        return out
    }

    /// 一轮写成两行
    static func roundLines(_ r: AgentRound, input: Int, reply: Int, calendar: Calendar) -> [String] {
        var out = ["- 你（\(AgentSessions.hm(r.at, calendar: calendar))）：" + AgentSessions.head(r.input, input)]
        var a = r.reply.map { AgentSessions.tail($0, reply) } ?? "（没有文字回复）"
        if r.interrupted { a += "（被你打断了）" } else if r.unfinished && r.reply != nil { a += "（没有收尾，接着又说了下一句或停了）" }
        out.append("  Agent：" + a)
        return out
    }

    static func render(_ p: AgentProjectExcerpt, budget: Int, limits: AgentExcerptLimits, calendar: Calendar) -> (String, Int) {
        let head = headLines(p, calendar: calendar)
        // 一级级收：(每份会话留最近几轮（nil = 全留）、你说的、Agent 说的、整份写几份会话（其余只写一行）)
        let ladder: [(Int?, Int, Int, Int)] = [(nil, limits.input, limits.reply, .max), (limits.keepLast, limits.input, limits.reply, .max),
                                               (2, 200, 300, .max), (1, 120, 160, .max), (1, 120, 160, 3), (1, 80, 100, 1)]
        var best = ""
        var omittedBest = 0
        for (keep, inLimit, outLimit, fullSessions) in ladder {
            var lines = head
            var omitted = 0
            let ordered = p.sessions
            for (i, s) in ordered.enumerated() {
                let span = s.started.flatMap { a in s.ended.map { AgentSessions.span(a, $0, calendar: calendar) } } ?? ""
                // 在哪个 worktree、哪个分支（看得出几个分支并行）
                let tree = s.tree.flatMap { $0 == p.root ? nil : " · 在 worktree " + ($0 as NSString).lastPathComponent } ?? ""
                let label = "### 会话 \(i + 1)（\(AgentSessions.name(s.agent)) · \(span)\(tree)" + (s.branch.map { $0.isEmpty ? "" : " · 分支 \($0)" } ?? "") + " · \(s.rounds.count) 轮）"
                // 最近的几份整份写，更早的只写一行
                if ordered.count - i > fullSessions {
                    lines.append(label + "：这份略去了")
                    omitted += s.rounds.count
                    continue
                }
                lines.append(label)
                var rs = s.rounds
                var mid = 0
                if let k = keep, rs.count > k + 1 {
                    mid = rs.count - 1 - k
                    rs = [rs[0]] + Array(rs.suffix(k))
                }
                for (j, r) in rs.enumerated() {
                    if j == 1 && mid > 0 { lines.append("（中间略去 \(mid) 轮）") }
                    lines += roundLines(r, input: inLimit, reply: outLimit, calendar: calendar)
                }
                omitted += mid
            }
            let text = lines.joined(separator: "\n") + "\n"
            best = text; omittedBest = omitted
            if text.count <= budget { return (text, omitted) }
        }
        // 还是超：硬截
        return (String(best.prefix(max(0, budget - 20))) + "\n…（这个项目到上限，后面的略去）\n", omittedBest)
    }

    /// 交给整理那一轮的文件（agents.md）：说明 + 每个项目一段。整个不超过 limits.total
    static func file(_ a: AgentActivity, limits: AgentExcerptLimits = AgentExcerptLimits(), calendar: Calendar = .current) -> String {
        guard !a.projects.isEmpty else { return "" }
        var out = "# 其它项目的进展（TapKite 摘的：\(AgentSessions.span(a.since, a.until, calendar: calendar))）\n"
        out += "用户这段时间在别的项目里用其它编程 Agent 做的事，按项目分。每轮只有用户说的话和 Agent 最后一段回复，工具调用、输出、思考都没有。"
        out += "只用来写 daily.json 的 projects：不要去读原始会话记录，也不要从这里记记忆、建事项；标了「可以查证」的项目可以照提示语第 3 步只读地看它写的目录，其余只凭摘录写。\n\n"
        out += a.projects.map(\.text).joined(separator: "\n")
        if out.count > limits.total { out = String(out.prefix(limits.total - 30)) + "\n…（摘录到上限，后面的略去）\n" }
        return out
    }

    // MARK: 设置页列项目用（首次选择核对首尾窗口，之后只读开头）

    /// 首次默认选择时，只用实际会话事件的时间戳证明项目在约定期间出现过。
    /// 文件改动时间只用于快速排除。首尾窗口内找不到可靠日期时，留待手动选择。
    static func confirmedActivity(_ file: URL, in interval: ClosedRange<Date>, progress: Progress? = nil,
                                  sameProject: ((AgentSessionDirectories) -> Bool)? = nil) -> Date? {
        guard progress?.isCancelled != true, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let window = 256 * 1024
        guard let length = try? handle.seekToEnd(), length > 0 else { return nil }
        let offsets: [UInt64] = length > window ? [length - UInt64(window), 0] : [0]
        var latest: Date?
        var directories = AgentSessionDirectories()
        for start in offsets {
            guard progress?.isCancelled != true else { return nil }
            do {
                try handle.seek(toOffset: start)
                guard let region = try handle.read(upToCount: window), !region.isEmpty else { continue }
                // 去掉窗口两端不完整的行。最后一个 JSONL 事件可能正在写入。
                let rows = region.split(separator: 10, omittingEmptySubsequences: false)
                // 一个窗口的工作目录不能跨过未读取的中段来证明另一个窗口的活动。
                var anchored = false
                for line in rows.dropFirst(start > 0 ? 1 : 0).dropLast() where !line.isEmpty {
                    guard progress?.isCancelled != true else { return nil }
                    guard let entry = line.withUnsafeBytes(agentJSON) else { return nil }
                    let kind = entry["type"] as? String
                    let cwd = entry["cwd"] as? String
                    let nested = (entry["payload"] as? [String: Any])?["cwd"] as? String
                    if kind == "turn_context", nested == nil { return nil }
                    directories.add(cwd)
                    directories.add(nested)
                    guard directories.valid else { return nil }
                    if kind == "session_meta" || kind == "turn_context" {
                        anchored = nested != nil
                    }
                    guard sameProject == nil || anchored || cwd != nil,
                          let kind, ["user", "assistant", "session_meta", "event_msg", "response_item"].contains(kind),
                          let stamp = AgentSessions.date(entry["timestamp"]), interval.contains(stamp) else { continue }
                    latest = max(latest ?? stamp, stamp)
                }
            } catch { return nil }
        }
        guard let latest, sameProject?(directories) != false else { return nil }
        return latest
    }

    /// 最近有会话的项目。首次默认选中收窄到确认时刻，之后在设置中列出新项目供人选择。
    static func discover(sources: [AgentSessionSource], exclusions: AgentSessionExclusions, since: Date,
                         git: AgentGit = AgentGit(), through: Date? = nil, progress: Progress? = nil) -> [AgentDiscoveredProject] {
        if let through, through < since { return [] }
        var lookup = AgentProjectLookup(exclusions: exclusions, git: git, progress: progress)
        var out: [String: AgentDiscoveredProject] = [:]
        for source in sources {
            guard progress?.isCancelled != true else { return [] }
            let src = progress.map(source.observing) ?? source
            for f in src.files(modifiedSince: since) {
                guard progress?.isCancelled != true else { return [] }
                guard let head = src.head(f), !head.subagent, let pr = lookup.project(head.cwd) else { continue }
                guard progress?.isCancelled != true else { return [] }
                let m: Date
                if let through {
                    guard let activity = confirmedActivity(f, in: since...through, progress: progress, sameProject: {
                        lookup.worktrees($0, in: pr) != nil
                    }) else { continue }
                    m = activity
                } else {
                    m = AgentSessions.stat(f)?.mtime ?? .distantPast
                }
                guard progress?.isCancelled != true else { return [] }
                var p = out[pr.root] ?? AgentDiscoveredProject(root: pr.root, name: (pr.root as NSString).lastPathComponent, agents: [], sessions: 0, last: .distantPast)
                p.sessions += 1
                p.last = max(p.last, m)
                if !p.agents.contains(src.id) { p.agents.append(src.id) }
                out[pr.root] = p
            }
        }
        guard progress?.isCancelled != true else { return [] }
        return out.values.sorted { $0.last != $1.last ? $0.last > $1.last : $0.name < $1.name }
    }
}
