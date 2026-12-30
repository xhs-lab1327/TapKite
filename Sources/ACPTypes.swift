// ACPTypes.swift — ACP 各处共用的类型：有哪几个后端、出错怎么说、AI 模式的结果、耗时统计
import Foundation

/// 只交给当前会话的私有工作目录。记录创建时的身份，不追随后来替换的链接。
/// macOS 的 Foundation 有时把 realpath 得到的 /private/var 又缩回 /var，适配器则可能用任一写法。
struct ACPPrivateDirectory: Equatable {
    let paths: [String]
    private let device: dev_t
    private let inode: ino_t

    init?(_ directory: URL) {
        let path = directory.path
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        let canonical = String(cString: resolved)
        let alias = canonical.hasPrefix("/private/var/") || canonical.hasPrefix("/private/tmp/")
            ? String(canonical.dropFirst("/private".count)) : canonical
        guard path == canonical || path == alias else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        paths = canonical == alias ? [canonical] : [alias, canonical]
        device = info.st_dev
        inode = info.st_ino
        guard isValid else { return nil }
    }

    var isValid: Bool {
        paths.allSatisfy { path in
            var info = stat()
            return lstat(path, &info) == 0 && info.st_dev == device && info.st_ino == inode
                && info.st_uid == geteuid() && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o077 == 0
        }
    }
}

// MARK: - 公开类型

enum RewriteAgent: String, CaseIterable {
    case codex, claude
    // 自带 ACP 服务的命令行（不经 npm 适配器，直接起它自己的 ACP）
    case agy, kimi, dsh
    // 没有 ACP、只有自己的 RPC：经 TapKite 自带的转换脚本（Resources/pi-acp-bridge.mjs）接进来
    case pi

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .agy: return "Antigravity"
        case .kimi: return "Kimi Code"
        case .dsh: return "DeepSeek Harness"
        case .pi: return "Pi"
        }
    }

    /// 后台每次建会话、接回会话都必须核实的模式。非空只表示有候选值，不能据此认为已生效。
    var unattendedMode: String? {
        switch self {
        case .codex: return "read-only"
        case .claude, .agy, .kimi: return "default"
        case .dsh, .pi: return nil
        }
    }

    var unattendedBlockedReason: String {
        let reason = unattendedMode == nil ? "不支持自动执行" : "未确认后台权限模式"
        return "\(displayName) \(reason)，本次未执行。请在「AI 助手」中换用支持权限核对的服务。"
    }

    /// 自带 ACP 的命令行：命令名、起 ACP 服务的参数、是不是 Node 脚本（要把 node 放进 PATH）。nil = Claude Code / Codex（走 npm 适配器）
    var direct: (command: String, args: [String], needsNode: Bool)? {
        switch self {
        case .codex, .claude: return nil
        case .agy: return ("agy", ["acp"], false)
        case .kimi: return ("kimi", ["acp"], false)
        case .dsh: return ("dsh", ["--profile", "acp"], true)
        case .pi: return ("pi", ["--mode", "rpc"], true)      // 实际起的是 node + 转换脚本，由它去起 pi（见 ACPEnvironment.prepare）
        }
    }

    /// 没登录时怎么办（一句话）
    var loginHint: String {
        switch self {
        case .codex: return "请在终端运行 codex login"
        case .claude: return "请在终端运行 claude，然后输入 /login"
        case .agy: return "请在终端运行 \(commandName) 登录"
        case .kimi: return "请在终端运行 \(commandName) login"
        case .dsh: return "请先运行 \(commandName) web 配好模型的密钥"
        case .pi: return "请在终端运行 \(commandName)，用 /login 登录，或者换一个能用的模型"
        }
    }

    /// 命令行装在哪（没装返回 nil）。GUI 应用的 PATH 很短，常见的安装位置都找一遍
    var executablePath: String? { direct == nil ? nil : localCommands().first }

    /// 显式指定的命令优先，包括用 phi 替换 pi 的设置。菜单和被动检查只查文件，不执行命令。
    func localCommands(nodeDir: String? = nil) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        let key = self == .codex ? "CODEX_PATH" : "CLAUDE_CODE_EXECUTABLE"
        let custom = (direct == nil ? env[key] : UserDefaults.standard.string(forKey: "agentCommand.\(rawValue)"))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let command = custom.isEmpty ? (direct?.command ?? rawValue) : custom
        let fm = FileManager.default
        func executable(_ path: String) -> Bool {
            var st = stat()
            return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG && fm.isExecutableFile(atPath: path)
        }
        if command.contains("/") {
            let path = (command as NSString).expandingTildeInPath
            return path.hasPrefix("/") && executable(path) ? [path] : []
        }
        var dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/bin", "\(home)/.npm-global/bin", "\(home)/Library/pnpm"]
        if self == .kimi { dirs.insert("\(home)/.kimi-code/bin", at: 0) }
        if self == .claude { dirs.insert("\(home)/.claude/local", at: 1) }
        if let nodeDir { dirs.append(nodeDir) }
        // PATH 只采用命令查找会命中的首项，不运行所有被遮蔽的同名程序。
        if let first = (env["PATH"] ?? "").split(separator: ":").map(String.init).first(where: {
            $0.hasPrefix("/") && !$0.contains("/_npx/") && executable($0 + "/" + command)
        }) { dirs.append(first) }
        var seen = Set<String>()
        let paths = dirs.map { $0 + "/" + command }.filter {
            executable($0) && seen.insert(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path).inserted
        }
        return custom.isEmpty ? paths : Array(paths.prefix(1))
    }

    /// 实际用的命令名（隐藏设置换过就是换的那个）：提示里写它
    var commandName: String {
        let custom = (UserDefaults.standard.string(forKey: "agentCommand.\(rawValue)") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? (direct?.command ?? rawValue) : ((custom as NSString).lastPathComponent)
    }

    /// 走 npm 适配器的两个（自动选择只在它们之间挑）
    static let builtin: [RewriteAgent] = [.claude, .codex]
    /// 本机装了的、自带 ACP 的命令行
    static var installedDirect: [RewriteAgent] { allCases.filter { $0.direct != nil && $0.executablePath != nil } }
}

enum ACPRewriteError: LocalizedError {
    case emptyInput
    case nodeMissing(minMajor: Int)
    case adapterInstalling(RewriteAgent)
    case adapterInstallFailed(RewriteAgent, String)
    case notLoggedIn(RewriteAgent)
    case startFailed(RewriteAgent, String)
    case processExited(RewriteAgent, String)
    case requestTimeout(RewriteAgent, String)
    case timeout(RewriteAgent, TimeInterval)
    case cancelled
    case refused(RewriteAgent)
    case emptyOutput(RewriteAgent)
    case unattendedBlocked(RewriteAgent)
    case rpc(RewriteAgent, Int, String)

    /// 需要用户换服务或先准备本机服务。不能交给同一服务自动重试、修任务。
    var unattendedBlock: String? {
        switch self {
        case .unattendedBlocked(let agent): return agent.unattendedBlockedReason
        case .nodeMissing: return "未找到所需的 Node.js，本次未执行。请在「AI 助手」中检查本机服务。"
        case .startFailed(let agent, let reason) where reason.contains("准备本机服务") || reason.hasPrefix("本机没找到"):
            return "\(agent.displayName) 尚未就绪，本次未执行。请在「AI 助手」中准备本机服务或换用其他服务。"
        default: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "没有要改写的文字"
        case .nodeMissing(let m):
            return "未找到 Node.js \(m) 或更高版本：请先安装（例如 brew install node）"
        case .adapterInstalling(let a):
            return "首次使用 \(a.displayName) 需要下载 ACP 适配器（约 400MB，1–4 分钟），已在后台下载，请稍后再试"
        case .adapterInstallFailed(let a, let why):
            return "\(a.displayName) 适配器下载失败：\(why)"
        case .notLoggedIn(let a):
            return "\(a.displayName) 未登录：\(a.loginHint)"
        case .startFailed(let a, let why):
            return "\(a.displayName) 适配器启动失败：\(why)"
        case .processExited(let a, let why):
            return "\(a.displayName) 适配器意外退出（已自动重启，请重试）" + (why.isEmpty ? "" : "：\(why)")
        case .requestTimeout(let a, let what):
            return "\(a.displayName) 无响应（\(what)）"
        case .timeout(let a, let t):
            let secs = t < 10 ? String(format: "%.1f", t) : "\(Int(t.rounded()))"
            return "\(a.displayName) 改写超时（\(secs) 秒），已取消"
        case .cancelled:
            return "改写已取消"
        case .refused(let a):
            return "\(a.displayName) 拒绝了这次改写"
        case .emptyOutput(let a):
            return "\(a.displayName) 没有返回任何文字"
        case .unattendedBlocked(let a):
            return a.unattendedBlockedReason
        case .rpc(let a, let code, let msg):
            return "\(a.displayName) 返回错误（\(code)）：\(msg)"
        }
    }
}

/// AI 模式的结果：改写输入框内容，或回答问题
enum AIReply: Equatable {
    case rewrite(String)   // 输入框的新完整内容
    case answer(String)    // 简洁回答，用用户说话的语言（可能含 Markdown）

    var text: String {
        switch self {
        case .rewrite(let t), .answer(let t): return t
        }
    }
}

/// AI 模式顺便判断了「接着哪个对话问」的结果（见 AgentRouter）。
/// route：没给候选、模型没回这个字段、字段不合法（id 不在候选里等）时为 nil
struct AIRoutedReply: Equatable {
    let reply: AIReply
    let route: RouteHint?
}

/// 最近一次改写的耗时（秒，均从调用 rewrite 起算）
struct ACPRewriteMetrics {
    let agent: RewriteAgent
    /// 本次调用时适配器尚未就绪，包含了启动进程 + initialize
    let coldStart: Bool
    /// 等到适配器就绪
    let ready: TimeInterval
    /// 拿到可用 session（含配置模型/强度）
    let sessionReady: TimeInterval
    /// 收到第一段文字（首包）
    let firstChunk: TimeInterval?
    /// 完成
    let total: TimeInterval
    /// 用的是预先建好的备用 session
    let usedSpareSession: Bool
    /// 实际生效的配置，例如「模型 gpt-6.1-sol · 推理 low · 模式 read-only」
    let config: String
}
