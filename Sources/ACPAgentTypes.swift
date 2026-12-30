// ACPAgentTypes.swift — 完整能力 Agent 会话对外的类型：事件、权限请求、无人值守检查用的目标收集
import Foundation

// MARK: - 完整能力 Agent 会话（公开类型）

/// 工具调用的类别（由 ACP 的 tool kind 归并而来）
enum AgentToolKind: String { case search, fetch, read, edit, execute, think, other }

/// 工具调用里 Agent 看到的图片：工具结果直接带的图片数据（读图片文件、截图类工具），或还没出结果时读取的图片文件
enum AgentToolImage {
    case file(String)
    case data(Data, mime: String)

    /// 判断是否换了图（不比较整份数据）
    var key: String {
        switch self {
        case .file(let p): return p
        case .data(let d, let m): return "\(m):\(d.count)"
        }
    }
}

/// Agent 会话的流式事件（主线程回调）
enum AgentEvent {
    case message(String)        // 本轮回答正文（累计全文，Markdown）
    case thought(String)        // 本轮思考/进度摘要（累计，可能为空；有就给）
    /// status: pending/in_progress/completed/failed；同 id 多次更新。parent：子 Agent 里的调用 = 发起那个子 Agent 的那次调用的 id
    /// （Claude Code 的 _meta.claudeCode.parentToolUseId；一条调用只要有一次更新带过就一直带着），主 Agent 自己的 = nil
    case toolCall(id: String, title: String, kind: AgentToolKind, status: String, detail: String?, images: [AgentToolImage], parent: String? = nil)
    /// 这条工具调用作废了：Claude 还没写完就被插话打断、放下了（或者没写完这一轮就结束了），根本没执行 —— 从过程里拿掉、不算一步。
    /// 之后同一个 id 又来了 toolCall，就是判断错了、它其实在跑：照常当一条放回来
    case toolDropped(id: String)
    case plan([(content: String, status: String)])
    case turnEnded(stopReason: String)   // end_turn / cancelled / max_tokens / refusal…
    case error(String)
    /// 这一轮结束以后还在后台跑的东西（放到后台的命令、监视…）：每次有变化给全量的名字；空 = 都跑完了
    case background([String])
    /// 后台的东西跑完了，Agent 自己又开了一轮接着做（没人发话）：why 是它被叫起来的原因。之后照常有 message / toolCall / turnEnded
    case autonomousTurn(why: String)
}

/// 会话活动（AgentSession.monitor 报的）：这一轮开始 / 停下（带会话那边真正开始 / 停下的时刻），用了什么工具
enum AgentSessionActivity {
    case running(Bool, at: Date)
    case tool(title: String, detail: String?)
}

/// 仅用于无人值守权限检查。标题会省略，locations 和 rawInput 也可能分次到，不能用界面摘要判断范围。
struct ACPDreamTargets {
    private(set) var requestedKind: String?
    private(set) var paths = Set<String>()
    private(set) var directories = Set<String>()
    private(set) var references = Set<String>()
    private(set) var disallowed = false
    private(set) var isMCP = false
    private(set) var switchesMode = false
    private(set) var requestsEdit = false
    private(set) var requestsMove = false
    private(set) var requestsCommand = false
    private(set) var taskCommand: String?
    private(set) var ambiguousTaskInput = false
    private var size = 0

    mutating func collect(_ tool: [String: Any]) {
        if let kind = tool["kind"] as? String {
            requestedKind = kind
            if ["edit", "delete", "move"].contains(kind) { requestsEdit = true }
            if kind == "move" { requestsMove = true }
            if kind == "execute" { requestsCommand = true }
            if kind == "switch_mode" { switchesMode = true }
        }
        let meta = tool["_meta"] as? [String: Any]
        let claude = meta?["claudeCode"] as? [String: Any]
        let title = tool["title"] as? String ?? ""
        let name = claude?["toolName"] as? String ?? ""
        // 整理不使用 MCP、本地工具或权限模式切换。不要因展示时将画布归入思考而放行。
        if meta?["is_mcp_tool_call"] as? Bool == true || claude?["mcpServer"] is [String: Any]
            || [name, title].contains(where: { $0.hasPrefix("mcp__") || $0.hasPrefix("mcp.") }) { isMCP = true }
        if isMCP || switchesMode {
            disallowed = true
            return
        }
        remember(title, path: false)
        if let raw = tool["locations"] {
            if let locations = raw as? [[String: Any]] {
                for location in locations {
                    guard let path = location["path"] as? String, !path.isEmpty else { ambiguousTaskInput = true; continue }
                    remember(path, path: true)
                }
            } else { ambiguousTaskInput = true }
        }
        if let input = tool["rawInput"] {
            if let raw = input as? [String: Any], raw["command"] != nil || raw["cmd"] != nil {
                // 不把另外指定的参数、环境或后台执行折叠成一条看似安全的命令。
                let fields: Set<String> = ["command", "cmd", "description", "cwd", "workdir", "timeout", "timeout_ms", "run_in_background"]
                if !Set(raw.keys).isSubset(of: fields) || (raw["command"] != nil && raw["cmd"] != nil)
                    || (raw["run_in_background"] != nil && raw["run_in_background"] as? Bool != false) { ambiguousTaskInput = true }
            }
            collect(input, key: "", depth: 0)
        }
        for diff in tool["content"] as? [[String: Any]] ?? [] where diff["type"] as? String == "diff" {
            requestsEdit = true
            if let path = diff["path"] as? String, !path.isEmpty { remember(path, path: true) }
            else { ambiguousTaskInput = true }
        }
    }

    private mutating func remember(_ value: String, path: Bool) {
        guard !value.isEmpty, !disallowed else { return }
        if path { paths.insert(value) }
        if references.insert(value).inserted { size += value.utf8.count }
        // 拒绝异常输入，不能截掉后面还没检查的路径。
        if references.count > 256 || size > 131_072 { disallowed = true }
    }

    private mutating func collect(_ value: Any, key: String, depth: Int) {
        guard depth < 12, !disallowed else { disallowed = true; return }
        if key == "command" || key == "cmd" {
            requestsCommand = true
            // 执行参数只采信原始请求，不从标题、输出或省略后的展示文本猜测。
            let command: String?
            if let argv = value as? [String] {
                if argv.count == 3, ["bash", "sh", "zsh", "/bin/bash", "/bin/sh", "/bin/zsh"].contains(argv[0]),
                   ["-c", "-lc"].contains(argv[1]) { command = argv[2] }
                else { command = argv.allSatisfy { !$0.isEmpty && !$0.contains(" ") } ? argv.joined(separator: " ") : nil }
            } else { command = value as? String }
            if depth != 1 || command == nil || (taskCommand != nil && taskCommand != command) { ambiguousTaskInput = true }
            taskCommand = command
        }
        if let object = value as? [String: Any] {
            for (field, child) in object {
                if ["patch", "raw_patch", "patch_text"].contains(field) { ambiguousTaskInput = true }
                if field.hasPrefix("/") || field.hasPrefix("~/") { remember(field, path: true) }
                collect(child, key: field.lowercased().replacingOccurrences(of: "_", with: ""), depth: depth + 1)
                if disallowed { return }
            }
        } else if let list = value as? [Any] {
            for child in list {
                collect(child, key: key == "command" || key == "cmd" ? "args" : key, depth: depth + 1)
                if disallowed { return }
            }
        } else if let text = value as? String {
            // content、old_string、new_string 等正文不当成本机路径，不转给权限或日志。
            if ["cwd", "workingdirectory", "workdir"].contains(key) {
                directories.insert(text)
                remember(text, path: false)
                return
            }
            let path = key.hasSuffix("path") || key.hasSuffix("paths")
                || ["file", "files", "filename", "dir", "directory", "directories", "root", "source", "destination", "target", "from", "to", "moveto"].contains(key)
            if path && text.isEmpty { ambiguousTaskInput = true }
            if path || ["url", "uri", "query", "queries", "pattern", "glob", "cmd", "command", "args"].contains(key) {
                remember(text, path: path)
            }
        }
    }
}

/// 需要用户决定的权限请求
struct AgentPermissionRequest {
    let title: String
    let detail: String?
    let kind: AgentToolKind
    let options: [(id: String, name: String, kind: String)]   // kind: allow_once/allow_always/reject_once/reject_always
    /// TapKite 自己问的（建 / 改 / 删自动任务）：卡上排成「做什么 / 什么时候」这样的几行，不用一整段字。detail 里是同样的内容拼成的字
    var rows: [(key: String, value: String)] = []
    /// 仅无人值守策略使用，不拼到界面、工具记录或来源账本中。
    var dreamTargets: ACPDreamTargets? = nil
}
