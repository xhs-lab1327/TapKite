// AgentSessions.swift — 其它项目的进展：用户在终端里用别的编程 Agent（Claude Code、Codex……）做的事，后台整理时 TapKite 用代码摘出来。
//
// 不调模型，也不把原始记录交给模型：一份会话 → 若干轮，每轮 = 人打的那句话 + 下一句人话之前 Agent 最后一段文字回复；
// 工具调用、工具输出、思考、系统注入的东西（工具结果、isMeta、子任务、<system-reminder> 这类标签、压缩后的续接摘要、钩子输出……）都不要。
// 按项目归（会话工作目录所在的 git 仓库根，worktree 归到主仓库；不是 git 仓库的就是工作目录本身），同一个项目一天十几个会话合成一段。
// 摘录按文件拼轮次及分支，跨项目无法可靠切分。会话中途有别的项目或工作目录归属不明时，整份不计入。
// git 在这里只用来认项目根（rev-parse，有超时，取不到就按工作目录）；交付走到了哪一步（提交、合并请求、发版、几个 worktree 各到哪）由整理那一轮的
// 模型判断：摘录里给今天活动最多的几个项目写明项目目录和各个 worktree（「可以查证」），模型照后台整理现有的只读核实规矩去看（DreamGuard）。
//
// 量很大（一天 Claude Code 就可能几十个会话文件、上 GB，单行几 MB）：先按修改时间筛文件，读开头一小段认出工作目录（TapKite 自己的、临时目录里的、
// 没勾的项目就不往下读），再流式一块一块地读、在字节上找 "type":"user" 这类标记筛行，只对要的行做 JSON 解析；每个文件记下读到哪
// （下一轮从那里接着读）；整个摘录有时间上限（超了用已经读到的，运行明细里写明）。不在主线程上跑。
//
// 来源是一个协议（AgentSessionSource）：Claude Code（~/.claude/projects/<目录>/<会话 id>.jsonl，只看这一层；<会话 id>/subagents/ 下面的子任务不算）、
// Codex（~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl）；以后加别的 Agent 只是多一个实现。解析宽容：不认识的行跳过，字段缺了就少一点信息。
//
// 这里只依赖 Foundation（探针 Tests/AgentSessionsProbe 单独编它）；接进后台整理、日报的部分在 DreamProjects.swift。
import Foundation
import Darwin

// MARK: - 设置：开不开、算哪些 Agent、哪些项目

/// 设置中的「其它项目的进展」默认开启。只从已勾选的项目和来源生成这一节的会话摘录。
struct AgentSessionsConfig: Codable, Equatable {
    var enabled = true
    /// 勾上的 Agent（AgentSessions.claudeCode / .codex）
    var agents: [String] = AgentSessions.allAgents
    /// 勾上的项目（项目根目录的绝对路径）
    var projects: [String] = []
    /// 见过的项目：第一次打开时发现的、之后在设置里列出过的。之后新出现的不自动算进来，日报「这一轮整理」里提一句
    var known: [String] = []
    /// 首选区间结束的时间。即使当时没有项目，以后也不自动勾新项目
    var firstOn: Date? = nil
    /// 首次进入 TapKite 或主动查看范围时冻结候选区间，避免后台几天后才跑，把新项目也自动选上。
    var initialThrough: Date? = nil

    static let defaultsKey = "agentSessions"
    static let initialized = Notification.Name("TapKite.agentSessionsInitialized")
    /// 已经运行的整理也要及时看见缩小后的范围，不能只在下一次调度前读取。
    static let changed = Notification.Name("TapKite.agentSessionsChanged")
    /// 测试换成临时的
    static var defaults: UserDefaults = .standard

    static func load() -> AgentSessionsConfig {
        guard let stored = defaults.object(forKey: defaultsKey) else { return AgentSessionsConfig() }
        // 有旧设置却读不出来时，不用默认值扩大范围。
        guard let d = stored as? Data, let c = try? JSONDecoder().decode(AgentSessionsConfig.self, from: d) else { return AgentSessionsConfig().turningOff() }
        return c
    }

    static func save(_ c: AgentSessionsConfig) {
        guard let d = try? JSONEncoder().encode(c) else { return }
        defaults.set(d, forKey: defaultsKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// 打开总开关：第一次打开时把当时发现的项目都勾上、都记成见过（用户当场能去掉）；以后再打开不动勾选
    func turningOn(discovered: [String], now: Date) -> AgentSessionsConfig {
        var c = self
        c.enabled = true
        if c.firstOn == nil {
            c.firstOn = c.initialThrough ?? now
            c.initialThrough = nil
            for r in discovered where !c.known.contains(r) && !c.projects.contains(r) { c.projects.append(r) }
        }
        for r in discovered where !c.known.contains(r) { c.known.append(r) }
        return c
    }

    func turningOff() -> AgentSessionsConfig { var c = self; c.enabled = false; return c }

    func limitingInitialSelection(through now: Date) -> AgentSessionsConfig {
        guard enabled, firstOn == nil, initialThrough == nil else { return self }
        var c = self
        c.initialThrough = now
        return c
    }

    /// 升级用户和关闭后首次启用的用户可能没有预先冻结的日期，也要核对真实事件。
    func initialCutoff(at now: Date) -> Date? {
        firstOn == nil ? (initialThrough ?? now) : nil
    }

    /// 查找期间可能取消某个来源。只勾选至少有一个来源仍在范围内的项目。
    func initialSelection(_ found: [AgentDiscoveredProject], now: Date) -> AgentSessionsConfig {
        guard enabled, let limit = initialCutoff(at: now) else { return self }
        let roots = found.filter { project in
            guard (AgentScan.discoveryStart(limit)...limit).contains(project.last) else { return false }
            return project.agents.contains { includes(agent: $0) }
        }.map(\.root)
        return turningOn(discovered: roots, now: now)
    }

    /// 发现项目在后台做，提交和设置页的写入都在主线程。若用户已改过范围，始终用最新的。
    static func initializeForScan(_ found: [AgentDiscoveredProject], now: Date) -> AgentSessionsConfig {
        let current = load()
        let initial = current.initialSelection(found, now: now)
        guard current != initial else { return current }
        save(initial)
        NotificationCenter.default.post(name: initialized, object: nil)
        return initial
    }

    func setting(project root: String, on: Bool) -> AgentSessionsConfig {
        var c = self
        c.projects.removeAll { $0 == root }
        if on { c.projects.append(root) }
        if !c.known.contains(root) { c.known.append(root) }
        return c
    }

    func setting(agent id: String, on: Bool) -> AgentSessionsConfig {
        var c = self
        c.agents.removeAll { $0 == id }
        if on { c.agents.append(id) }
        return c
    }

    /// 设置页列出过的项目都算见过：你看过、没勾的就是不要，日报里不再提
    func seeing(_ roots: [String]) -> AgentSessionsConfig {
        var c = self
        for r in roots where !c.known.contains(r) { c.known.append(r) }
        return c
    }

    func includes(project root: String) -> Bool { projects.contains(root) }
    func includes(agent id: String) -> Bool { agents.contains(id) }
}

// MARK: - 上限（写进测试）

struct AgentExcerptLimits: Equatable {
    /// 你说的那句最多留多少字（留开头）
    var input = 300
    /// Agent 那句最多留多少字（留结尾：结论通常在最后）
    var reply = 500
    /// 每个项目最多多少字（项目少的时候每轮都放得下：一两个项目各一万字；多了按整节的预算平分）
    var project = 10_000
    /// 每个项目至少给多少字（项目多的时候平分整节的预算，不低于这个）
    var projectFloor = 1200
    /// 整节交给模型的那个文件的硬上限（字）
    var total = 20_000
    /// 超了预算时每份会话保留头一轮和最近几轮
    var keepLast = 4
    /// 最多几个项目写进摘录的正文（多的只写一行名字和数）
    var projects = 12
    /// 最多几个项目标「可以查证」（今天活动最多的、是 git 仓库的；写明目录，整理时可以只读地看 git、合并请求、发版）
    var verify = 3
    /// 整个摘录最多读多久（秒）：超了用已经读到的
    var seconds: TimeInterval = 60
    /// 回看最多几天（上次整理是很久以前也只看这么多）
    var maxDays = 3
    /// 单行最长（字节）：更长的跳过（那是整份请求的存档，不是人说的话）
    var maxLine = 64 << 20
    /// 认项目根那条 git 命令的超时（秒）
    var gitTimeout: TimeInterval = 5
}

// MARK: - 一轮、一份会话

/// 一轮：人打的那句话 + 下一句人话之前 Agent 最后一段文字回复（都截短过）
struct AgentRound: Codable, Equatable {
    var at: Date
    var input: String
    /// nil = 这一轮没有文字回复
    var reply: String? = nil
    var replyAt: Date? = nil
    /// 被你打断了
    var interrupted = false
    /// 这一轮最后是在调工具 / 想事情，没有收尾的文字回复（中途又说了下一句、或者断了）
    var unfinished = false
    /// 这一轮最后一次有动静（打断的那一刻）：没有文字回复时会话的结束时间按这个算
    var endAt: Date? = nil

    /// 这一轮最晚的时间：说的话、回复、打断，取最晚的
    var last: Date { max(at, replyAt ?? at, endAt ?? at) }
}

/// 一份会话的最后一轮怎么结束的（TapKite 凭记录定的事实，「停在哪」里这一条不靠模型说）
enum AgentEnding: String, Codable, Equatable {
    /// 有回复，正常结束
    case done
    /// 你说了话，Agent 没回完就停了（没有收尾的文字回复；也可能还在跑）
    case noReply
    /// 被你打断了
    case interrupted
}

/// 读出来的一份会话（只留这段时间里的轮）
struct AgentSessionLog: Equatable {
    var agent: String
    var file: String
    var session: String?
    var cwd: String
    var branch: String?
    var rounds: [AgentRound]
    /// 这份会话一共有几轮（读到的，含这段时间以前的）
    var totalRounds: Int
    /// 最后一轮（整份会话的最后一轮）怎么结束的
    var ending: AgentEnding
    /// 读了多少字节、读到哪（下一轮从这里接着读）
    var bytes: UInt64
    var endOffset: UInt64
    /// 读到一半时间到了
    var timedOut = false
    /// 不是人打的话，按规则滤掉了几条（规则 → 条数）
    var dropped: [String: Int] = [:]
    /// 太长跳过的行
    var longLines = 0
    /// 扫描时核实的工作区。跨多个工作区时不能把所有轮次都标作来自其中一个。
    var worktrees: [String] = []
    var tree: String? { worktrees.count == 1 ? worktrees.first : nil }
    var directories = AgentSessionDirectories()

    var started: Date? { rounds.first?.at }
    var ended: Date? { rounds.map(\.last).max() }
}

/// 会话文件开头读出来的：工作目录、会话 id、分支
struct AgentSessionHead: Equatable, Decodable {
    var cwd: String
    var session: String?
    var branch: String?
    /// 子任务（Codex 由别的 Agent 派生出来的会话）：不算
    var subagent = false

    /// Claude 的元信息在顶层。这里不能把工具输入里的 cwd 读作会话的目录。
    private enum CodingKeys: String, CodingKey {
        case cwd, session = "sessionId", branch = "gitBranch"
    }
}

/// 一个文件读到哪：之前的内容写在 at 以前，下一轮的起点（since）不早于 at 时可以从 offset 接着读
struct AgentFileMark: Codable, Equatable {
    var offset: UInt64
    var at: Date
    var size: UInt64
    var inode: UInt64
    var cwd: String?
    var session: String?
    var branch: String?
    /// 旧标记只有文件头的目录，可能已越过一次项目切换。只复用检查过整个前缀的单目录标记。
    var checkedRoot: String? = nil

    func matches(_ head: AgentSessionHead, project: AgentProjectRoot) -> Bool {
        checkedRoot == project.root && cwd == head.cwd && offset > 0 && offset <= size &&
        (head.session == nil || session == head.session)
    }
}

// MARK: - 来源

/// 一种 Agent 的会话记录在哪、怎么读。加一种 Agent = 多一个实现
protocol AgentSessionSource {
    /// 只把可跨线程的取消标记交给扫描副本，不在后台读设置。
    func observing(_ progress: Progress) -> AgentSessionSource
    /// AgentSessions.claudeCode / .codex
    var id: String { get }
    /// 给人看的名字：Claude Code、Codex
    var name: String { get }
    /// 这段时间里改过的会话文件（只看修改时间，不读内容）
    func files(modifiedSince: Date) -> [URL]
    /// 读开头一小段，认出工作目录；认不出为 nil
    func head(_ file: URL) -> AgentSessionHead?
    /// 读一份会话：从 mark 接着读（nil 从头），只留 since 以后的轮；到了 deadline 停下（用已经读到的）
    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog?
}

extension AgentSessionSource {
    /// 其它来源最少也在文件边界检查（AgentScan）。
    func observing(_ progress: Progress) -> AgentSessionSource { self }
}

enum AgentSessions {
    static let claudeCode = "claude-code"
    static let codex = "codex"
    static let allAgents = [claudeCode, codex]

    static func name(_ id: String) -> String {
        switch id {
        case claudeCode: return "Claude Code"
        case codex: return "Codex"
        default: return id
        }
    }

    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// 两种来源，根目录可以换（测试用临时目录里造的会话文件）
    static func sources(claudeRoot: URL = home.appendingPathComponent(".claude/projects", isDirectory: true),
                        codexRoot: URL = home.appendingPathComponent(".codex/sessions", isDirectory: true)) -> [AgentSessionSource] {
        [ClaudeCodeSessions(root: claudeRoot), CodexSessions(root: codexRoot)]
    }

    // MARK: 截短

    /// 空白（含换行）压成一个空格
    static func flat(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// 留开头 n 字
    static func head(_ s: String, _ n: Int) -> String {
        let t = flat(s)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 留结尾 n 字（结论通常在最后）
    static func tail(_ s: String, _ n: Int) -> String {
        let t = flat(s)
        return t.count > n ? "…" + String(t.suffix(n)) : t
    }

    // MARK: 时间

    private static let isoFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static let lock = NSLock()

    static func date(_ any: Any?) -> Date? {
        if let n = any as? NSNumber {
            // 秒或毫秒
            let v = n.doubleValue
            return Date(timeIntervalSince1970: v > 1e11 ? v / 1000 : v)
        }
        guard let s = any as? String, !s.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }

    static func stamp(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: d)
        return String(format: "%02d-%02d %02d:%02d", c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }

    static func hm(_ d: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 「12-07 20:00 – 23:40」（同一天的后半截只写钟点）
    static func span(_ a: Date, _ b: Date, calendar: Calendar = .current) -> String {
        calendar.isDate(a, inSameDayAs: b) ? stamp(a, calendar: calendar) + " – " + hm(b, calendar: calendar)
            : stamp(a, calendar: calendar) + " – " + stamp(b, calendar: calendar)
    }

    // MARK: 文件

    /// 修改时间、大小、inode
    static func stat(_ url: URL) -> (mtime: Date, size: UInt64, inode: UInt64)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let m = a[.modificationDate] as? Date ?? .distantPast
        let s = (a[.size] as? NSNumber)?.uint64Value ?? 0
        let i = (a[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return (m, s, i)
    }
}

// MARK: - 一行一行地读（不整份载入）

/// 一块一块地读 JSONL、找换行；比 maxLine 还长的行跳过（那种是整份请求的存档）
final class AgentLineReader {
    private let fd: Int32
    private var buf: UnsafeMutableRawPointer
    private var cap: Int
    private let maxLine: Int
    private(set) var bytesRead: UInt64 = 0
    private(set) var skippedLong = 0

    init?(path: String, from offset: UInt64, maxLine: Int, chunk: Int = 1 << 20) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        if offset > 0, lseek(fd, off_t(offset), SEEK_SET) < 0 { close(fd); return nil }
        self.fd = fd
        cap = max(4096, min(chunk, maxLine))
        buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 8)
        self.maxLine = maxLine
        self.offset = offset
    }

    deinit {
        close(fd)
        buf.deallocate()
    }

    /// 下一行开头在文件里的位置（读完以后 = 最后一个完整行的末尾：下一轮从这里接着读）
    private(set) var offset: UInt64

    /// 每一个完整的行交给 body（返回 false 停下）；文件末尾没写完的那一行（没有换行）不交，offset 停在它前面。
    /// 到了 deadline 停下，返回 true = 是时间到了停的
    func forEachLine(deadline: Date, progress: Progress? = nil, _ body: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        var start = 0, end = 0
        var skipping = false
        var reads = 0
        while true {
            if start < end, let nl = memchr(buf + start, 0x0A, end - start) {
                let len = buf.distance(to: nl) - start
                if skipping {
                    skipping = false
                } else if !body(UnsafeRawBufferPointer(start: buf + start, count: len)) {
                    offset += UInt64(len + 1)
                    return false
                }
                offset += UInt64(len + 1)
                start += len + 1
                continue
            }
            // 这一块里没有换行了：挪到前面、再读一块
            if start > 0 {
                if end > start { memmove(buf, buf + start, end - start) }
                end -= start
                start = 0
            }
            if end == cap {
                if cap < maxLine {
                    let bigger = min(cap * 2, maxLine)
                    let nb = UnsafeMutableRawPointer.allocate(byteCount: bigger, alignment: 8)
                    nb.copyMemory(from: buf, byteCount: end)
                    buf.deallocate()
                    buf = nb
                    cap = bigger
                } else {
                    // 太长：这一行不要了，读到它的换行为止
                    if !skipping { skippedLong += 1 }
                    skipping = true
                    offset += UInt64(end)
                    end = 0
                }
            }
            reads += 1
            if reads % 8 == 0, Date() > deadline { return true }
            if progress?.isCancelled == true { return false }
            let n = Darwin.read(fd, buf + end, cap - end)
            if n <= 0 { return false }
            end += n
            bytesRead += UInt64(n)
        }
    }
}

/// 字节上找标记（不解析 JSON）
struct AgentNeedle {
    let bytes: [UInt8]
    init(_ s: String) { bytes = Array(s.utf8) }

    func found(in line: UnsafeRawBufferPointer) -> Bool {
        guard let base = line.baseAddress, line.count >= bytes.count else { return false }
        return bytes.withUnsafeBytes { n in memmem(base, line.count, n.baseAddress, n.count) != nil }
    }
}

/// 一行 → JSON 对象（不是对象的为 nil）
func agentJSON(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
    guard let base = line.baseAddress, line.count > 1 else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count))) as? [String: Any]
}

/// 先检查目录，再决定这一行是否值得摘录。工具结果、非文字轮次也可能带有目录变化。
/// 只解码记录自己的 cwd 与 Codex payload.cwd，工具参数、工具输出里的同名字段不代表会话切换。
struct AgentSessionDirectories: Equatable {
    private(set) var paths: Set<String> = []
    private(set) var valid = true
    private static let cwd = AgentNeedle("\"cwd\"")
    private struct Location: Decodable { let cwd: String? }
    private struct CodexLocation: Decodable {
        let type: String?
        let cwd: String?
        let payload: Location?
    }

    static func isPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count < PATH_MAX && !path.contains("\0") && !path.contains("\n")
    }

    mutating func add(_ path: String?) {
        guard let path else { return }
        guard Self.isPath(path) else { valid = false; return }
        paths.insert(path)
        // 工作目录去重后再核对仓库。异常的大量目录不耗尽其它会话的时间预算。
        if paths.count > 32 { valid = false }
    }

    mutating func observe(_ line: UnsafeRawBufferPointer, codex: Bool) -> Bool {
        guard let bytes = line.baseAddress, Self.cwd.found(in: line) || (codex && CodexSessions.turnContext.found(in: line)) else { return true }
        do {
            // 同步解码小字段，避免复制可能含几 MB 工具输出的整行。data 不离开当前读取回调。
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: line.count, deallocator: .none)
            if codex {
                let location = try JSONDecoder().decode(CodexLocation.self, from: data)
                if location.type == "turn_context", location.payload?.cwd == nil { valid = false }
                add(location.cwd)
                add(location.payload?.cwd)
            } else {
                add(try JSONDecoder().decode(Location.self, from: data).cwd)
            }
        } catch { valid = false }
        return valid
    }
}

// MARK: - 不是人打的话

enum AgentHuman {
    /// 一段「用户」的话其实是系统注入的：返回按哪条规则认的（运行明细、探针按规则数），是人打的为 nil
    static func injected(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("This session is being continued from a previous conversation") || t.hasPrefix("This session is being continued") {
            return "压缩后的续接摘要"
        }
        if t.hasPrefix("Caveat: The messages below were generated by the user while running local commands") { return "本地命令的说明" }
        if t.hasPrefix("# AGENTS.md instructions") || t.hasPrefix("# CLAUDE.md") { return "注入的项目说明" }
        for p in ["Stop hook feedback", "SessionStart hook", "UserPromptSubmit hook", "PreToolUse hook", "PostToolUse hook"] where t.hasPrefix(p) {
            return "钩子输出"
        }
        if let tag = leadingTag(t), isInjectedTag(tag) { return "系统注入的标签" }
        return nil
    }

    /// 开头的标签名（「<system-reminder>…」→ system-reminder）；不是标签开头的为 nil
    static func leadingTag(_ t: String) -> String? {
        guard t.hasPrefix("<"), let close = t.firstIndex(of: ">") else { return nil }
        let inner = t[t.index(after: t.startIndex)..<close]
        guard inner.count <= 60, let first = inner.first, first.isLetter else { return nil }
        let name = inner.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let rest = inner.dropFirst(name.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "/" else { return nil }
        return String(name)
    }

    /// 系统用的标签：名字里带连字符 / 下划线（system-reminder、task-notification、command-name、local-command-stdout、environment_context……）、
    /// 全大写（INSTRUCTIONS）、或者是这几个；人打的「<div>」不算
    static let knownTags: Set<String> = ["skill", "system", "instructions", "permissions", "context", "reminder", "hook"]
    static func isInjectedTag(_ name: String) -> Bool {
        name.contains("-") || name.contains("_") || knownTags.contains(name.lowercased()) || (name.count > 2 && name == name.uppercased() && name.contains(where: \.isLetter))
    }

    /// Claude Code 的打断标记（用户按了 Esc，记录里补一条「用户」的话）
    static func isInterruptMarker(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Request interrupted by user")
    }

    /// 来源字段（origin.kind / promptSource / turnOrigin）说明不是人打的：钩子、通知、系统、压缩。取不到值的不算
    /// 返回「哪个字段含哪个词」（运行明细、探针按它数；不带字段的原值），是人打的为 nil
    static func nonHumanOrigin(_ fields: [String: String?]) -> String? {
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) {
            guard let v = v?.lowercased() else { continue }
            if let w = ["hook", "notification", "system", "compact"].first(where: { v.contains($0) }) { return "\(k) 含 \(w)" }
        }
        return nil
    }
}

// MARK: - 一轮一轮地拼

/// 按事件拼出一轮一轮：人说话开一轮；之后 Agent 的文字回复里留最后一段；工具调用 / 输出、想事情只记「最后不是文字回复」
struct AgentRoundBuilder {
    private(set) var rounds: [AgentRound] = []
    private var open: AgentRound?
    private var lastWasReply = false
    private var finished = false
    let limits: AgentExcerptLimits

    init(limits: AgentExcerptLimits) { self.limits = limits }

    var hasInput: Bool { !rounds.isEmpty || open != nil }

    mutating func input(_ text: String, at: Date) {
        flush()
        open = AgentRound(at: at, input: AgentSessions.head(text, limits.input))
        lastWasReply = false
        finished = false
    }

    mutating func reply(_ text: String, at: Date) {
        guard open != nil else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        open!.reply = AgentSessions.tail(t, limits.reply)
        open!.replyAt = at
        lastWasReply = true
    }

    /// 工具调用、工具输出、想事情：Agent 还在做，这一轮最后不是文字回复
    mutating func work() {
        guard open != nil, !finished else { return }
        lastWasReply = false
    }

    mutating func interrupted(at: Date) {
        guard open != nil else { return }
        open!.interrupted = true
        open!.endAt = max(open!.endAt ?? at, at)
        lastWasReply = false
    }

    /// 这一轮做完了（Codex 的 task_complete；带着最后一句回复）
    mutating func completed(_ last: String?, at: Date) {
        if let last { reply(last, at: at) }
        guard open != nil else { return }
        lastWasReply = true
        finished = true
    }

    private mutating func flush() {
        guard var r = open else { return }
        if !lastWasReply { r.unfinished = true }
        rounds.append(r)
        open = nil
    }

    /// 拼完：全部的轮、最后一轮怎么结束的
    mutating func finish() -> (rounds: [AgentRound], ending: AgentEnding) {
        flush()
        guard let last = rounds.last else { return ([], .done) }
        if last.interrupted { return (rounds, .interrupted) }
        return (rounds, last.unfinished ? .noReply : .done)
    }

    /// 只留这段时间里的：说的话、或者回复在 since 以后
    static func window(_ rounds: [AgentRound], since: Date) -> [AgentRound] {
        rounds.filter { $0.at >= since || $0.last >= since }
    }
}

// MARK: - Claude Code

/// ~/.claude/projects/<目录名>/<会话 id>.jsonl：只看这一层（<会话 id>/subagents/ 下面的是子任务，不算）
struct ClaudeCodeSessions: AgentSessionSource {
    var root: URL
    let id = AgentSessions.claudeCode
    let name = "Claude Code"

    var progress: Progress? = nil

    func observing(_ progress: Progress) -> AgentSessionSource {
        var copy = self
        copy.progress = progress
        return copy
    }

    func files(modifiedSince since: Date) -> [URL] {
        guard progress?.isCancelled != true else { return [] }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if progress?.isCancelled == true { return [] }
            let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            for f in files where f.pathExtension == "jsonl" {
                if progress?.isCancelled == true { return [] }
                let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard v?.isRegularFile == true, (v?.contentModificationDate ?? .distantPast) >= since else { continue }
                out.append(f)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    static let cwdKey = AgentNeedle("\"cwd\"")

    func head(_ file: URL) -> AgentSessionHead? {
        // 开头几行多半是 summary、file-history-snapshot、mode 这类没有 cwd 的：读到第一个带 cwd 的行（最多看 4 MB、400 行）
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: 0, maxLine: 8 << 20) else { return nil }
        var found: AgentSessionHead?
        var lines = 0
        _ = r.forEachLine(deadline: .distantFuture, progress: progress) { line in
            lines += 1
            if Self.cwdKey.found(in: line), let head = try? JSONDecoder().decode(AgentSessionHead.self, from: Data(line)), !head.cwd.isEmpty {
                found = head
                return false
            }
            return lines < 400 && r.bytesRead < 4 << 20
        }
        return found
    }

    static let user = [AgentNeedle("\"type\":\"user\""), AgentNeedle("\"type\": \"user\"")]
    static let assistant = [AgentNeedle("\"type\":\"assistant\""), AgentNeedle("\"type\": \"assistant\"")]
    static let sidechain = [AgentNeedle("\"isSidechain\":true"), AgentNeedle("\"isSidechain\": true")]
    static let toolResult = [AgentNeedle("\"type\":\"tool_result\""), AgentNeedle("\"type\": \"tool_result\"")]
    static let text = [AgentNeedle("\"type\":\"text\""), AgentNeedle("\"type\": \"text\""), AgentNeedle("\"content\":\"")]

    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: mark?.offset ?? 0, maxLine: limits.maxLine) else { return nil }
        var b = AgentRoundBuilder(limits: limits)
        var cwd = mark?.cwd, session = mark?.session, branch = mark?.branch
        var directories = AgentSessionDirectories()
        var dropped: [String: Int] = [:]
        var lastAt = Date.distantPast
        func has(_ ns: [AgentNeedle], _ line: UnsafeRawBufferPointer) -> Bool { ns.contains { $0.found(in: line) } }
        let timedOut = r.forEachLine(deadline: deadline, progress: progress) { line in
            guard directories.observe(line, codex: false) else { return false }
            if has(Self.user, line) {
                if has(Self.sidechain, line) { dropped["子任务（sidechain）", default: 0] += 1; return true }
                // 工具结果：Agent 还在做（不解析工具内容，这一行常常带着几 MB 的输出）
                if has(Self.toolResult, line) { b.work(); dropped["工具结果", default: 0] += 1; return true }
                guard let o = agentJSON(line), (o["type"] as? String) == "user" else { return true }
                if cwd == nil { cwd = o["cwd"] as? String }
                if session == nil { session = o["sessionId"] as? String }
                if let g = o["gitBranch"] as? String, !g.isEmpty { branch = g }
                let at = AgentSessions.date(o["timestamp"]) ?? lastAt
                lastAt = max(lastAt, at)
                if o["isSidechain"] as? Bool == true { dropped["子任务（sidechain）", default: 0] += 1; return true }
                if o["isMeta"] as? Bool == true { dropped["系统补的话（isMeta）", default: 0] += 1; return true }
                if o["isCompactSummary"] as? Bool == true { dropped["压缩后的续接摘要", default: 0] += 1; return true }
                if o["isVisibleInTranscriptOnly"] as? Bool == true { dropped["只显示不发给模型的（isVisibleInTranscriptOnly）", default: 0] += 1; return true }
                let origin = (o["origin"] as? [String: Any])?["kind"] as? String
                if let why = AgentHuman.nonHumanOrigin(["origin.kind": origin, "promptSource": o["promptSource"] as? String, "turnOrigin": o["turnOrigin"] as? String]) {
                    dropped["来源字段不是人（\(why)）", default: 0] += 1; return true
                }
                let msg = o["message"] as? [String: Any]
                var texts: [String] = [], images = 0, toolResult = false
                if let s = msg?["content"] as? String { texts = [s] }
                else if let blocks = msg?["content"] as? [[String: Any]] {
                    for x in blocks {
                        switch x["type"] as? String {
                        case "text": if let t = x["text"] as? String { texts.append(t) }
                        case "image": images += 1
                        case "tool_result": toolResult = true
                        default: break
                        }
                    }
                }
                if toolResult { b.work(); dropped["工具结果", default: 0] += 1; return true }
                let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if AgentHuman.isInterruptMarker(text) { b.interrupted(at: at); dropped["打断标记", default: 0] += 1; return true }
                // 一条里几段：注入的那几段去掉，剩下人打的
                let human = texts.filter { AgentHuman.injected($0) == nil && !AgentHuman.isInterruptMarker($0) }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if human.isEmpty {
                    if let why = texts.lazy.compactMap(AgentHuman.injected).first { dropped[why, default: 0] += 1 }
                    if images == 0 { return true }
                }
                b.input(human + (images > 0 ? (human.isEmpty ? "" : " ") + "（附了 \(images) 张图）" : ""), at: at)
                return true
            }
            if has(Self.assistant, line) {
                if has(Self.sidechain, line) { return true }
                // 只有想事情 / 调工具的：不解析（有文字块、或者 content 直接是一段字的才解析）
                guard has(Self.text, line) else { b.work(); return true }
                guard let o = agentJSON(line), (o["type"] as? String) == "assistant" else { return true }
                if o["isSidechain"] as? Bool == true { return true }
                if cwd == nil { cwd = o["cwd"] as? String }
                let at = AgentSessions.date(o["timestamp"]) ?? lastAt
                lastAt = max(lastAt, at)
                if o["isApiErrorMessage"] as? Bool == true { b.work(); dropped["出错提示", default: 0] += 1; return true }
                let msg = o["message"] as? [String: Any]
                if (msg?["model"] as? String) == "<synthetic>" { dropped["合成的回复", default: 0] += 1; return true }
                for x in msg?["content"] as? [[String: Any]] ?? [] {
                    if (x["type"] as? String) == "text", let t = x["text"] as? String { b.reply(t, at: at) } else { b.work() }
                }
                if let s = msg?["content"] as? String { b.reply(s, at: at) }
                return true
            }
            return true
        }
        let (all, ending) = b.finish()
        guard let cwd else { return nil }
        return AgentSessionLog(agent: id, file: file.path, session: session ?? file.deletingPathExtension().lastPathComponent, cwd: cwd, branch: branch,
                               rounds: AgentRoundBuilder.window(all, since: since), totalRounds: all.count, ending: ending,
                               bytes: r.bytesRead, endOffset: r.offset, timedOut: timedOut, dropped: dropped, longLines: r.skippedLong,
                               directories: directories)
    }
}

// MARK: - Codex

/// ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl。session_meta 里有工作目录；人说的话在 event_msg 的 user_message（新一些的格式里
/// 只有 response_item 里 role 是 user 的 message，里面也有注入的上下文，按规则滤掉）；每一轮做完有 task_complete（带 last_agent_message）
struct CodexSessions: AgentSessionSource {
    var root: URL
    /// 往回看多少天的日期目录（会话放在开始那天的目录里，过了几天又接着用的也找得到）
    var dayDirs = 30
    let id = AgentSessions.codex
    let name = "Codex"

    var progress: Progress? = nil

    func observing(_ progress: Progress) -> AgentSessionSource {
        var copy = self
        copy.progress = progress
        return copy
    }

    func files(modifiedSince since: Date) -> [URL] {
        guard progress?.isCancelled != true else { return [] }
        let fm = FileManager.default
        var out: [URL] = []
        let cal = Calendar(identifier: .gregorian)
        var seen = Set<String>()
        // 从起点往前 dayDirs 天到今天（起点在今天以后的——测试里的日子——到起点为止）
        let end = max(since, Date())
        let span = min(400, max(0, dayDirs) + Int(ceil(end.timeIntervalSince(min(since, Date())) / 86400)))
        for back in 0...span {
            if progress?.isCancelled == true { return [] }
            guard let d = cal.date(byAdding: .day, value: -back, to: end) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: d)
            let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), isDirectory: true)
            guard seen.insert(dir.path).inserted else { continue }
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            where f.lastPathComponent.hasPrefix("rollout-") && f.pathExtension == "jsonl" {
                if progress?.isCancelled == true { return [] }
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if m >= since { out.append(f) }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    static let meta = AgentNeedle("\"session_meta\"")
    static let turnContext = AgentNeedle("\"turn_context\"")
    static let event = AgentNeedle("\"type\":\"event_msg\"")
    static let item = AgentNeedle("\"type\":\"response_item\"")
    static let events = ["\"user_message\"", "\"agent_message\"", "\"task_complete\"", "\"turn_aborted\"", "\"item_completed\""].map(AgentNeedle.init)
    static let roles = ["\"role\":\"user\"", "\"role\":\"assistant\"", "\"role\": \"user\"", "\"role\": \"assistant\""].map(AgentNeedle.init)
    static let work = ["call", "\"reasoning\"", "web_search"].map(AgentNeedle.init)

    func head(_ file: URL) -> AgentSessionHead? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: 0, maxLine: 8 << 20) else { return nil }
        var found: AgentSessionHead?
        var lines = 0
        _ = r.forEachLine(deadline: .distantFuture, progress: progress) { line in
            lines += 1
            if Self.meta.found(in: line), let o = agentJSON(line), o["type"] as? String == "session_meta",
               let p = o["payload"] as? [String: Any], let cwd = p["cwd"] as? String {
                found = AgentSessionHead(cwd: cwd, session: (p["id"] as? String) ?? (p["session_id"] as? String),
                                         branch: (p["git"] as? [String: Any])?["branch"] as? String, subagent: Self.isSubagent(p["source"]))
                return false
            }
            if found == nil, Self.turnContext.found(in: line), let o = agentJSON(line), o["type"] as? String == "turn_context",
               let cwd = (o["payload"] as? [String: Any])?["cwd"] as? String {
                found = AgentSessionHead(cwd: cwd)
            }
            return lines < 60 && r.bytesRead < 4 << 20
        }
        return found
    }

    /// session_meta 的 source 说明是别的 Agent 派生出来的子任务
    static func isSubagent(_ source: Any?) -> Bool {
        if let s = source as? String { return s.lowercased().contains("subagent") }
        if let d = source as? [String: Any] { return d.keys.contains { $0.lowercased().contains("subagent") } }
        return false
    }

    /// 内容块里的字（input_text / output_text / text）、图几张
    static func texts(_ content: Any?) -> (texts: [String], images: Int) {
        if let s = content as? String { return ([s], 0) }
        var out: [String] = [], images = 0
        for x in content as? [[String: Any]] ?? [] {
            let t = (x["type"] as? String ?? "").lowercased()
            if t.contains("image") { images += 1 } else if let s = x["text"] as? String { out.append(s) }
        }
        return (out, images)
    }

    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: mark?.offset ?? 0, maxLine: limits.maxLine) else { return nil }
        // 两种格式：有 event_msg 的 user_message 就按它（只有人打的话），没有就按 response_item 里 role 是 user 的（滤掉注入的上下文）
        var byEvent = AgentRoundBuilder(limits: limits), byItem = AgentRoundBuilder(limits: limits)
        var cwd = mark?.cwd, session = mark?.session, branch = mark?.branch
        var directories = AgentSessionDirectories()
        var dropped: [String: Int] = [:]
        // 有的行不带时间（精简的格式）：用 session_meta 的，再没有用文件的修改时间
        let fileTime = AgentSessions.stat(file)?.mtime ?? Date()
        var lastAt = Date.distantPast
        func when(_ o: [String: Any]) -> Date {
            let at = AgentSessions.date(o["timestamp"]) ?? (lastAt == .distantPast ? fileTime : lastAt)
            lastAt = max(lastAt, at)
            return at
        }
        func both(_ f: (inout AgentRoundBuilder) -> Void) { f(&byEvent); f(&byItem) }
        func human(_ texts: [String]) -> (text: String, why: String?, interrupt: Bool) {
            var keep: [String] = [], why: String?, interrupt = false
            for t in texts {
                let x = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if x.hasPrefix("<turn_aborted>") { interrupt = true; continue }
                if let w = AgentHuman.injected(x) { why = why ?? w; continue }
                if !x.isEmpty { keep.append(x) }
            }
            return (keep.joined(separator: "\n"), why, interrupt)
        }
        let timedOut = r.forEachLine(deadline: deadline, progress: progress) { line in
            guard directories.observe(line, codex: true) else { return false }
            if Self.meta.found(in: line), let o = agentJSON(line), o["type"] as? String == "session_meta",
               let p = o["payload"] as? [String: Any] {
                cwd = cwd ?? p["cwd"] as? String
                session = session ?? (p["id"] as? String) ?? (p["session_id"] as? String)
                if lastAt == .distantPast, let t = AgentSessions.date(p["timestamp"]) ?? AgentSessions.date(o["timestamp"]) { lastAt = t }
                if let g = (p["git"] as? [String: Any])?["branch"] as? String, !g.isEmpty { branch = g }
                return true
            }
            if Self.turnContext.found(in: line), let o = agentJSON(line), o["type"] as? String == "turn_context" {
                if cwd == nil { cwd = (o["payload"] as? [String: Any])?["cwd"] as? String }
                return true
            }
            if Self.event.found(in: line) {
                guard Self.events.contains(where: { $0.found(in: line) }), let o = agentJSON(line), let p = o["payload"] as? [String: Any] else { return true }
                let at = when(o)
                switch p["type"] as? String {
                case "user_message":
                    let h = human([p["message"] as? String ?? ""])
                    if h.interrupt { both { $0.interrupted(at: at) } }
                    if h.text.isEmpty { if let w = h.why { dropped[w, default: 0] += 1 }; return true }
                    byEvent.input(h.text, at: at)
                case "agent_message":
                    if let m = p["message"] as? String { both { $0.reply(m, at: at) } }
                case "task_complete":
                    let m = p["last_agent_message"] as? String
                    both { $0.completed(m, at: at) }
                case "turn_aborted":
                    both { $0.interrupted(at: at) }
                    dropped["打断标记", default: 0] += 1
                case "item_completed":
                    let it = p["item"] as? [String: Any] ?? [:]
                    let kind = (it["type"] as? String ?? "").lowercased().replacingOccurrences(of: "_", with: "")
                    let t = Self.texts(it["content"]).texts
                    if kind.contains("agentmessage") { both { $0.reply(t.joined(separator: "\n"), at: at) } }
                    else if kind.contains("usermessage") {
                        let h = human(t)
                        if !h.text.isEmpty { byEvent.input(h.text, at: at) } else if let w = h.why { dropped[w, default: 0] += 1 }
                    } else if kind.contains("call") || kind.contains("reasoning") { both { $0.work() } }
                default: break
                }
                return true
            }
            if Self.item.found(in: line) {
                if Self.roles.contains(where: { $0.found(in: line) }) {
                    guard let o = agentJSON(line), let p = o["payload"] as? [String: Any], (p["type"] as? String) == "message" else { return true }
                    let at = when(o)
                    let (t, images) = Self.texts(p["content"])
                    switch p["role"] as? String {
                    case "user":
                        let h = human(t)
                        if h.interrupt { both { $0.interrupted(at: at) } }
                        if h.text.isEmpty && images == 0 { if let w = h.why { dropped[w, default: 0] += 1 }; return true }
                        byItem.input(h.text + (images > 0 ? (h.text.isEmpty ? "" : " ") + "（附了 \(images) 张图）" : ""), at: at)
                    case "assistant":
                        both { $0.reply(t.joined(separator: "\n"), at: at) }
                    default: break
                    }
                } else if Self.work.contains(where: { $0.found(in: line) }) {
                    both { $0.work() }
                }
                return true
            }
            return true
        }
        var b = byEvent.hasInput ? byEvent : byItem
        let (all, ending) = b.finish()
        guard let cwd else { return nil }
        return AgentSessionLog(agent: id, file: file.path, session: session, cwd: cwd, branch: branch,
                               rounds: AgentRoundBuilder.window(all, since: since), totalRounds: all.count, ending: ending,
                               bytes: r.bytesRead, endOffset: r.offset, timedOut: timedOut, dropped: dropped, longLines: r.skippedLong,
                               directories: directories)
    }
}

// MARK: - 不算的会话

/// TapKite 自己的对话底层也是 Claude Code / Codex 会话：工作目录在 TapKite 的工作根（~/tapkite）、TapKite 的应用数据目录、临时目录下的都不算
struct AgentSessionExclusions: Equatable {
    var tapkite: [String]
    var temp: [String]

    static let tapkiteReason = "TapKite 自己的对话"
    static let tempReason = "临时目录里的"

    /// tapkiteRoots：~/tapkite（AgentMemory.realRoot）和测试里换过的 AgentMemory.root
    static func standard(tapkiteRoots: [URL]) -> AgentSessionExclusions {
        let home = AgentSessions.home
        var tapkite = tapkiteRoots.map(\.path)
        tapkite.append(home.appendingPathComponent("Library/Application Support/TapKite").path)
        let temp = ["/tmp", "/private/tmp", "/private/var/folders", "/var/folders", NSTemporaryDirectory()]
        return AgentSessionExclusions(tapkite: tapkite, temp: temp)
    }

    /// 比较前规整：/private/tmp 和 /tmp、/private/var 和 /var 当成一样；去掉末尾的斜杠
    static func norm(_ p: String) -> String {
        var t = URL(fileURLWithPath: p).standardizedFileURL.path
        for x in ["/private/tmp", "/private/var", "/private/etc"] where t == x || t.hasPrefix(x + "/") { t = String(t.dropFirst("/private".count)) }
        while t.count > 1 && t.hasSuffix("/") { t.removeLast() }
        return t
    }

    static func inside(_ p: String, _ dir: String) -> Bool {
        let a = norm(p), d = norm(dir)
        return a == d || a.hasPrefix(d == "/" ? "/" : d + "/")
    }

    /// 不算的原因；算的为 nil
    func reason(_ cwd: String) -> String? {
        // 工作目录可能是经软链接进来的：两种写法都比
        let real = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        if tapkite.contains(where: { Self.inside(cwd, $0) || Self.inside(real, $0) }) { return Self.tapkiteReason }
        if temp.contains(where: { Self.inside(cwd, $0) }) { return Self.tempReason }
        return nil
    }
}

// MARK: - git（只读）

/// 项目根：工作目录所在的 git 仓库（worktree 归到主仓库）；不是 git 仓库的就是工作目录本身
struct AgentProjectRoot: Equatable {
    var root: String
    var isGit: Bool
    /// 工作目录所在的那个工作区（worktree 的顶层；主仓库就是 root）
    var worktree: String?
}

/// TapKite 自己只跑一种 git 命令：rev-parse（认项目根）。不 fetch / pull / checkout；有超时；不抢 index 锁（--no-optional-locks）
struct AgentGit {
    var executable = "/usr/bin/git"
    var timeout: TimeInterval = 5
    static let allowed: Set<String> = ["rev-parse"]

    struct Result { var ok: Bool; var out: String; var timedOut: Bool }

    func run(_ args: [String], in dir: String) -> Result {
        guard let sub = args.first, Self.allowed.contains(sub) else { return Result(ok: false, out: "", timedOut: false) }
        guard FileManager.default.fileExists(atPath: dir), FileManager.default.isExecutableFile(atPath: executable) else { return Result(ok: false, out: "", timedOut: false) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = ["--no-optional-locks", "-C", dir, "-c", "color.ui=never", "-c", "core.quotePath=false"] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_PAGER"] = "cat"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return Result(ok: false, out: "", timedOut: false) }
        var data = Data()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            _ = done.wait(timeout: .now() + 1)
            _ = reading.wait(timeout: .now() + 1)
            return Result(ok: false, out: "", timedOut: true)
        }
        _ = reading.wait(timeout: .now() + 2)
        return Result(ok: p.terminationStatus == 0, out: String(data: data, encoding: .utf8) ?? "", timedOut: false)
    }

    /// 工作目录 → 项目根（worktree 归到主仓库）
    func projectRoot(_ cwd: String) -> AgentProjectRoot {
        let r = run(["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"], in: cwd)
        let lines = r.out.split(separator: "\n").map(String.init)
        guard r.ok, lines.count == 2 else { return AgentProjectRoot(root: AgentSessionExclusions.norm(cwd), isGit: false) }
        let common = URL(fileURLWithPath: lines[0], relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL
        let top = AgentSessionExclusions.norm(lines[1])
        // 主仓库的 .git：上一级就是项目根；子模块（.git/modules/x）、裸仓库：用工作区顶层
        let root = common.lastPathComponent == ".git" ? AgentSessionExclusions.norm(common.deletingLastPathComponent().path) : top
        return AgentProjectRoot(root: root, isGit: true, worktree: top)
    }
}

/// 每次发现或摘录共用一个缓存。目录包含关系不能证明同库，例如子模块、嵌套仓库和软链接。
private struct AgentProjectLookup {
    let exclusions: AgentSessionExclusions
    let git: AgentGit
    let progress: Progress?
    var deadline = Date.distantFuture
    var cache: [String: AgentProjectRoot] = [:]

    mutating func project(_ path: String) -> AgentProjectRoot? {
        guard progress?.isCancelled != true else { return nil }
        if let result = cache[path] { return result }
        guard AgentSessionDirectories.isPath(path), exclusions.reason(path) == nil else { return nil }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard exclusions.reason(real) == nil, Date() < deadline else { return nil }
        var check = git
        check.timeout = min(git.timeout, deadline.timeIntervalSinceNow)
        let result = check.projectRoot(real)
        guard progress?.isCancelled != true, Date() < deadline, exclusions.reason(result.root) == nil else { return nil }
        cache[path] = result
        return result
    }

    /// 只用已经核实过的工作区。非 git 目录必须是同一实际目录。
    mutating func worktrees(_ directories: AgentSessionDirectories, in expected: AgentProjectRoot) -> [String]? {
        guard directories.valid else { return nil }
        var trees = Set<String>()
        for path in directories.paths {
            guard let candidate = project(path), candidate.root == expected.root, candidate.isGit == expected.isGit else { return nil }
            if let tree = candidate.worktree { trees.insert(tree) }
        }
        return trees.sorted()
    }
}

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
    fileprivate func save(_ updates: [(String, AgentFileMark)], at now: Date, progress: Progress?) {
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

// MARK: - 一轮扫描的结果

/// 一个项目这段时间的摘录（算进来的、有对话的）
struct AgentProjectExcerpt: Equatable {
    /// P1、P2……（模型在 daily.json 里按它交回）
    var key: String
    var root: String
    /// 项目名（目录名；重名的带上一级）
    var name: String
    var isGit: Bool
    var sessions: [AgentSessionLog]
    /// 标了「可以查证」（摘录里写明目录，整理时可以只读地看 git、合并请求、发版）
    var verify = false
    /// 交给模型的那一段（已经按预算截好）
    var text = ""
    /// 预算不够、中间略去的轮数
    var omitted = 0

    var agents: [String] {
        var out: [String] = []
        for s in sessions.sorted(by: { ($0.started ?? .distantPast) < ($1.started ?? .distantPast) }) where !out.contains(s.agent) { out.append(s.agent) }
        return out
    }
    var agentNames: [String] { agents.map(AgentSessions.name) }
    var rounds: Int { sessions.reduce(0) { $0 + $1.rounds.count } }
    var started: Date { sessions.compactMap(\.started).min() ?? .distantPast }
    var ended: Date { sessions.compactMap(\.ended).max() ?? .distantPast }
    /// 最近的那份会话
    var latest: AgentSessionLog? { sessions.max { ($0.ended ?? .distantPast) < ($1.ended ?? .distantPast) } }
    /// 最近那份会话的最后一轮怎么结束的
    var ending: AgentEnding { latest?.ending ?? .done }
    /// 另外几份也断在半路的会话
    var otherCut: Int { sessions.filter { $0.file != latest?.file && $0.ending != .done }.count }
    var lastRound: AgentRound? { latest?.rounds.last }
    /// 这段时间用到的工作区（主仓库和各个 worktree 的目录）：项目根在前
    var trees: [String] {
        var out = [root]
        for t in sessions.flatMap(\.worktrees).sorted() where !out.contains(t) { out.append(t) }
        return out
    }
    /// 要紧的程度：轮数多、是 git 仓库（有交付可查）、断在半路的排前面
    var weight: Int { min(rounds, 20) + (isGit ? 2 : 0) + (ending == .done ? 0 : 3) }
}

/// 有活动、没算进来的项目（之前没见过的新项目）：日报里提一句名字
struct AgentSkippedProject: Equatable {
    var root: String
    var name: String
    var sessions: Int
}

struct AgentScanStats: Equatable {
    static let unverifiedProject = "会话跨项目或归属不明，未计入"
    /// 按修改时间筛出来的文件
    var files = 0
    /// 不算的（原因 → 几个文件）
    var excluded: [String: Int] = [:]
    /// 真读了的文件
    var read = 0
    var bytes: UInt64 = 0
    var sessions = 0
    var rounds = 0
    /// 从上次读到的地方接着读的文件
    var resumed = 0
    /// 没见过的新项目：为了看这段时间有没有人说话读过的文件（只数份数，内容不留）
    var peeked = 0
    var seconds: Double = 0
    var timedOut = false
    /// 交给模型的摘录多少字
    var chars = 0
    /// 不是人打的话按规则滤掉了几条
    var dropped: [String: Int] = [:]
    /// 太长跳过的行
    var longLines = 0
    /// 读到的全部轮数（含这段时间以前的）：和 rounds 一比，看得出是不是只是早于这段时间
    var allRounds = 0
}

/// 一轮扫描：算进来的项目（排好、编好号、摘录截好）、没算进来的新项目、统计、运行明细
struct AgentActivity: Equatable {
    var since: Date
    var until: Date
    var projects: [AgentProjectExcerpt] = []
    var skipped: [AgentSkippedProject] = []
    var stats = AgentScanStats()
    /// 运行明细（只进元信息）
    var notes: [String] = []

    var isEmpty: Bool { projects.isEmpty }
    /// 发现和摘录期间可以改设置。交给模型之前再核对一次，避免使用刚被排除的内容。
    func permitted(by config: AgentSessionsConfig) -> Bool {
        config.enabled && projects.allSatisfy { p in
            config.includes(project: p.root) && p.agents.allSatisfy { config.includes(agent: $0) }
        }
    }
    var sessionCount: Int { projects.reduce(0) { $0 + $1.sessions.count } }
    var agentNames: [String] {
        var out: [String] = []
        for p in projects { for a in p.agentNames where !out.contains(a) { out.append(a) } }
        return out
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

/// 设置页里列的一个项目
struct AgentDiscoveredProject: Equatable, Identifiable {
    var root: String
    var name: String
    var agents: [String]
    var sessions: Int
    var last: Date
    var id: String { root }
}
