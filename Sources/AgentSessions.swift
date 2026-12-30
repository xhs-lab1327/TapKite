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
