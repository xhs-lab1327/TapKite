// 其它项目的进展：一轮、一份会话、一个项目的摘录、一轮扫描的结果（只有数据，不碰文件）
import Foundation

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

/// 设置页里列的一个项目
struct AgentDiscoveredProject: Equatable, Identifiable {
    var root: String
    var name: String
    var agents: [String]
    var sessions: Int
    var last: Date
    var id: String { root }
}
