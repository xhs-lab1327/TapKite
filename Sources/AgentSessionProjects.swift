// 会话归到哪个项目：不算的目录、git 仓库根（只读）
import Foundation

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
struct AgentProjectLookup {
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
