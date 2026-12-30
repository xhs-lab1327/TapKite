// ACPMessages.swift — ACP 消息的解析和拼装（JSON-RPC 2.0，一行一条）。纯规则：不碰进程，不读设置，不看时间
import Foundation

/// stdout 按行切，处理半行与大消息
struct ACPLineBuffer {
    private var buffer = Data()
    private var scanOffset = 0
    private let limit: Int

    init(limit: Int = 64 << 20) { self.limit = limit }

    mutating func removeAll() { buffer.removeAll(); scanOffset = 0 }

    /// 并入一块，返回凑齐的完整行（不含空行）；overflow = 攒了 limit 还没有换行，已经丢弃
    mutating func append(_ data: Data) -> (lines: [Data], overflow: Bool) {
        buffer.append(data)
        // 只从上次扫描到的位置继续找换行（大消息分多块到达时不重复扫描）
        let count = buffer.count
        let from = scanOffset
        var ranges: [Range<Int>] = []
        var consumed = 0
        buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var pos = from
            while pos < count, let hit = memchr(base + pos, 0x0A, count - pos) {
                let nl = base.distance(to: UnsafeRawPointer(hit))
                if nl > consumed { ranges.append(consumed..<nl) }
                consumed = nl + 1
                pos = nl + 1
            }
        }
        // 先把完整的行取出来、整理好缓冲区，再逐行处理（处理过程中可能发请求）
        let lines = ranges.map { buffer.subdata(in: $0) }
        if consumed > 0 { buffer.removeSubrange(0..<consumed) }
        scanOffset = buffer.count
        guard buffer.count > limit else { return (lines, false) }   // 64MB 还没有换行：协议异常，丢弃
        removeAll()
        return (lines, true)
    }
}

enum ACPMessages {
    // MARK: 收

    enum Incoming {
        /// agent → client 的请求，要答复
        case request(id: Any, method: String, params: [String: Any])
        case notification(method: String, params: [String: Any])
        /// 我们发出的请求的答复；error 为 nil = 成功
        case response(id: Int, error: [String: Any]?, result: Any)
        /// 是 JSON 对象，但认不出是什么：不理
        case unknown
    }

    /// 一行消息；nil = 不是 JSON 对象
    static func parse(_ line: Data) -> Incoming? {
        guard let obj = try? JSONSerialization.jsonObject(with: line), let msg = obj as? [String: Any] else { return nil }
        if let method = msg["method"] as? String {
            let params = msg["params"] as? [String: Any] ?? [:]
            if let rid = msg["id"], !(rid is NSNull) { return .request(id: rid, method: method, params: params) }
            return .notification(method: method, params: params)
        }
        guard let id = (msg["id"] as? NSNumber)?.intValue else { return .unknown }
        return .response(id: id, error: msg["error"] as? [String: Any], result: msg["result"] ?? NSNull())
    }

    /// 出错的答复说明了什么登录状况
    enum AuthHint: Equatable {
        case none
        /// 登录了，但用不了：它给的原因
        case blocked(String)
        case notLoggedIn
    }

    static func failure(_ err: [String: Any], agent: RewriteAgent) -> (error: ACPRewriteError, auth: AuthHint) {
        let code = (err["code"] as? NSNumber)?.intValue ?? 0
        let message = err["message"] as? String ?? "未知错误"
        let lower = message.lowercased()
        // 「Authentication required: 具体原因」（登录了，但套餐不含这个、额度没了……）：把它给的原因原样告诉用户，别只说「未登录」
        if let r = message.range(of: "authentication required:", options: [.caseInsensitive, .anchored]) {
            let why = message[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if why.count > 12 { return (.rpc(agent, code, String(why.prefix(300))), .blocked(why)) }
        }
        if code == -32000 || lower.contains("authentication required") || lower.contains("not logged in")
            || lower.contains("please run /login") || lower.contains("codex login") {
            return (.notLoggedIn(agent), .notLoggedIn)
        }
        var detail = message
        if let data = err["data"] {
            if let s = data as? String { detail += "：\(s)" }
            else if let d = data as? [String: Any], let m = d["message"] as? String { detail += "：\(m)" }
        }
        return (.rpc(agent, code, String(detail.prefix(300))), .none)
    }

    /// 对方报的登录状态；nil = 这条没说。只用 kind/label 判断登录状态；不记录账号信息
    static func authMissing(method: String, params: [String: Any]) -> Bool? {
        switch method {
        case "_auth/status_update":
            guard let kind = (params["authStatus"] as? [String: Any])?["kind"] else { return nil }
            return kind as? String == "none"
        case "auth/status_update":
            return (params["state"] as? String).map { $0 == "unauthenticated" }
        default:
            return nil
        }
    }

    // MARK: 发

    /// 编成一行；nil = 编不出来
    static func encode(_ obj: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return nil }
        data.append(0x0A)   // JSONSerialization 会转义字符串里的换行，所以一条消息一定是一行
        return data
    }

    static func request(id: Int, method: String, params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
    }

    static func notification(_ method: String, _ params: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "method": method, "params": params]
    }

    static func response(id: Any, result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    // MARK: 权限

    /// 回复权限请求：optionId 为 nil 表示 cancelled
    static func permissionOutcome(_ optionId: Any?) -> [String: Any] {
        if let o = optionId { return ["outcome": ["outcome": "selected", "optionId": o]] }
        return ["outcome": ["outcome": "cancelled"]]
    }

    /// 一律拒绝时选哪一项；nil = 没有能选的，答 cancelled。always：没有「这次拒绝」时能不能选「总是拒绝」
    static func rejection(_ options: [[String: Any]], always: Bool) -> Any? {
        let reject = options.first { $0["kind"] as? String == "reject_once" }
            ?? (always ? options.first { $0["kind"] as? String == "reject_always" } : nil)
        return reject?["optionId"]
    }

    typealias PermissionOption = (id: String, name: String, kind: String)

    static func permissionOptions(_ params: [String: Any]) -> [PermissionOption] {
        (params["options"] as? [[String: Any]] ?? []).compactMap { o in
            guard let oid = o["optionId"] else { return nil }
            return (id: "\(oid)", name: o["name"] as? String ?? "\(oid)", kind: o["kind"] as? String ?? "")
        }
    }

    /// 只允许这一次的那一项
    static func allowOnce(_ params: [String: Any]) -> Any? {
        (params["options"] as? [[String: Any]] ?? []).first(where: { $0["kind"] as? String == "allow_once" })?["optionId"]
    }

    /// 只读类：自动允许（只允许这一次，不写入任何「总是允许」规则）；nil = 要问用户
    static func autoAllow(_ kind: AgentToolKind, _ options: [PermissionOption]) -> PermissionOption? {
        let readOnly: Set<AgentToolKind> = [.search, .fetch, .read, .think]
        guard readOnly.contains(kind) else { return nil }
        return options.first(where: { $0.kind == "allow_once" }) ?? options.first(where: { $0.kind == "allow_always" })
    }

    enum PermissionReply: Equatable {
        case chosen(id: String, name: String)
        case rejected(id: String)
        /// 没选、也没有能选的「拒绝」：答 cancelled
        case cancelled
    }

    /// 用户选了 choice（nil = 拒绝 / 取消）时怎么答复
    static func permissionReply(_ choice: String?, _ options: [PermissionOption]) -> PermissionReply {
        if let c = choice, let picked = options.first(where: { $0.id == c }) { return .chosen(id: c, name: picked.name) }
        if let rej = options.first(where: { $0.kind == "reject_once" }) ?? options.first(where: { $0.kind == "reject_always" }) { return .rejected(id: rej.id) }
        return .cancelled
    }

    /// 无人值守：只认「允许这一次」，别的都当拒绝这一次；nil = 答 cancelled
    static func unattendedReply(_ choice: String?, _ options: [PermissionOption]) -> String? {
        (options.first { $0.id == choice && $0.kind == "allow_once" } ?? options.first { $0.kind == "reject_once" })?.id
    }

    // MARK: 一轮

    /// 一条 prompt 的内容。preamble：这个后端没法追加系统提示时，放在第一句话前面发的说明
    static func prompt(_ text: String, preamble: String?) -> [[String: Any]] {
        var prompt: [[String: Any]] = []
        if let p = preamble {
            prompt.append(["type": "text", "text": "【TapKite 的工作说明】这段是你所在的应用给你的固定说明，不是用户说的话；整个对话里都照它做，不用回应它。\n\n" + p + "\n\n【说明结束，下面是用户的话】"])
        }
        prompt.append(["type": "text", "text": text])
        return prompt
    }

    static func image(_ data: Data, path: String) -> [String: Any] {
        let mime = path.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg"
        return ["type": "image", "mimeType": mime, "data": data.base64EncodedString()]
    }

    /// 往正在跑的一轮里插一句（_session/steering）
    static func steer(_ text: String, sessionId: String) -> [String: Any] {
        ["sessionId": sessionId, "prompt": [["type": "text", "text": text]],
         "_meta": ["steering": ["idleBehavior": "promptRequired"]]]
    }

    // MARK: 握手

    static let initialize: [String: Any] = [
        "protocolVersion": 1,
        // asyncTasks：适配器把放到后台的命令当成单独的任务报开始 / 结束，后台跑完后 Agent 自己接着做的那一轮也有头有尾
        // （不声明的话只能看到它突然又冒出几句话，不知道后台还有没有东西在跑）
        "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false,
                               "_meta": ["jetbrains": ["air": ["version": 1, "capabilities": ["asyncTasks"]]]]],
        "clientInfo": ["name": "tapkite", "title": "TapKite", "version": "1.0"],
    ]

    /// initialize 的答复
    struct Handshake {
        /// 没给为 -1
        let version: Int
        let capabilities: [String: Any]
        /// 顶层 _meta.steering.supported：能不能往正在跑的一轮里插话（_session/steering）
        let steering: Bool
        /// 适配器自己报的名字和版本（日志用）
        let agent: String

        init(_ res: Any) {
            let d = res as? [String: Any] ?? [:]
            version = (d["protocolVersion"] as? NSNumber)?.intValue ?? -1
            capabilities = d["agentCapabilities"] as? [String: Any] ?? [:]
            steering = (((d["_meta"] as? [String: Any])?["steering"] as? [String: Any])?["supported"] as? NSNumber)?.boolValue ?? false
            let info = d["agentInfo"] as? [String: Any]
            agent = "\(info?["name"] as? String ?? "?") \(info?["version"] as? String ?? "")"
        }
    }

    // MARK: 建会话

    /// 改写用的会话。rule：中性规则，具体任务的要求都写在 prompt 里
    static func rewriteSession(agent: RewriteAgent, cwd: String, rule: String, claudeModel: String, claudeEffort: String,
                               practice: Bool, capabilities caps: ACPCapabilities) -> [String: Any] {
        var params: [String: Any] = ["cwd": cwd, "mcpServers": [Any]()]
        switch agent {
        case .codex:
            // 中性规则追加到 developer instructions（具体任务的约束都在 prompt 里，改写与 AI 模式共用备用 session）
            if caps.has("sessionCapabilities", "systemPrompt") {
                params["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": rule]]]
            }
        case .claude:
            // Claude Agent SDK 选项：不给任何工具、只用短的中性 system prompt、不读 ~/.claude 设置/CLAUDE.md、
            // 不落盘会话记录、不生成后续建议、关闭 thinking —— 上下文约 700 token，首包约 1.5s
            var o: [String: Any] = [
                "tools": [Any](),
                "systemPrompt": rule,
                "settingSources": [Any](),
                "persistSession": false,
                "promptSuggestions": false,
                "thinking": ["type": "disabled"],
                "maxTurns": 1,
            ]
            if !claudeModel.isEmpty { o["model"] = claudeModel }
            if !claudeEffort.isEmpty { o["effort"] = claudeEffort }
            params["_meta"] = ["claudeCode": ["options": o]]
        case .agy, .kimi, .dsh, .pi:
            // 能追加系统提示的（Antigravity）在这里给；不能的由 promptPreamble 放进 prompt 开头
            if let m = caps.systemPromptMeta(rule, agent: agent, lean: true, practice: practice) { params["_meta"] = m }
        }
        return params
    }

    /// 完整能力 Agent 会话。directories、allowedTools 只有 Claude 用。
    /// 返回的 preamble：这个后端没法在建会话时追加系统提示 —— 这段说明要放在第一句话前面一起发
    static func agentSession(agent: RewriteAgent, cwd: String, resume: String?, instructions: String, mcpEntry: [String: Any]?,
                             directories: @autoclosure () -> [String], allowedTools: [String], persist: Bool, unattended: Bool,
                             practice: Bool, capabilities caps: ACPCapabilities) -> (params: [String: Any], preamble: String?) {
        var preamble: String?
        var params: [String: Any] = ["cwd": cwd, "mcpServers": mcpEntry.map { [$0] } ?? [Any]()]
        switch agent {
        case .codex:
            if !unattended && caps.has("sessionCapabilities", "systemPrompt") {
                params["systemPrompt"] = ["mode": "append", "content": [["type": "text", "text": instructions]]]
            }
        case .claude:
            var options: [String: Any] = [
                "systemPrompt": ["type": "preset", "preset": "claude_code", "append": instructions],
                "additionalDirectories": directories(),
                "settingSources": ["user"],      // 用户的全局偏好、语言习惯、权限白名单生效
                // 开着对话记录时会话落盘（写进 ~/.claude/projects，也会出现在 claude --resume 里）：重启后从记录重新打开能接回原来的会话，
                // 不用把文字记录重新贴给一个什么都不记得的新会话。没开对话记录就不落盘
                "persistSession": persist,
                "promptSuggestions": false,
            ]
            if unattended { options["permissionMode"] = "default" }
            // 画布预检是只读的：默认模式下也不要每次问。定时任务的工具要确认的 TapKite 自己在卡片上问
            if mcpEntry != nil { options["allowedTools"] = allowedTools }
            params["_meta"] = ["claudeCode": ["options": options]]
        case .agy, .kimi, .dsh, .pi:
            if !unattended {
                if let m = caps.systemPromptMeta(instructions, agent: agent, practice: practice) { params["_meta"] = m } else { preamble = instructions }
            }
        }
        if let resume {
            params["sessionId"] = resume
            preamble = nil
        }
        return (params, preamble)
    }
}

/// initialize 返回的 agentCapabilities：这个后端会什么
struct ACPCapabilities {
    let raw: [String: Any]

    func has(_ path: String...) -> Bool {
        var cur: Any? = raw
        for k in path { cur = (cur as? [String: Any])?[k] }
        return cur != nil && !(cur is NSNull)
    }

    /// prompt 里能不能带图片（initialize 返回的 promptCapabilities.image）
    var images: Bool { ((raw["promptCapabilities"] as? [String: Any])?["image"] as? NSNumber)?.boolValue ?? false }

    /// Pi 的转换脚本支持练习隔离
    var practiceIsolation: Bool {
        ((raw["_meta"] as? [String: Any])?["tapkite"] as? [String: Any])?["practice"] as? Bool == true
    }

    /// 能不能把以前的会话接回来（session/resume，没有就用 session/load）
    var resumeMethod: String? {
        if has("sessionCapabilities", "resume") { return "session/resume" }
        if (raw["loadSession"] as? NSNumber)?.boolValue == true { return "session/load" }
        return nil
    }

    /// 用完一个会话发什么：nil = 不用发
    func disposeMethod(agent: RewriteAgent, profile: ACPProfile, kept: Bool) -> String? {
        let close = has("sessionCapabilities", "close") ? "session/close" : nil
        // 留着的会话（重启后要接回来）：只关掉、放开它占的进程，不删
        if kept { return close }
        let delete = has("sessionCapabilities", "delete") ? "session/delete" : nil
        switch agent {
        case .codex: return delete ?? close
        // 改写的会话本来就不落盘：关掉就行。Agent 会话落了盘又不留的（没开对话记录）：删掉
        case .claude: return profile != .rewrite ? delete ?? close : close
        // 自带 ACP 的：能删就删（TapKite 的对话自己有记录，不在它那边的会话列表里堆），不能删就关掉
        case .agy, .kimi, .dsh, .pi: return delete ?? close
        }
    }

    /// 自带 ACP 的后端里能在建会话时追加系统提示的：返回要放进 session/new 的 _meta；不能的返回 nil
    func systemPromptMeta(_ text: String, agent: RewriteAgent, lean: Bool = false, practice: Bool) -> [String: Any]? {
        switch agent {
        case .pi:
            // 普通精简会话仍允许扩展提供模型，练习单独关闭扩展。
            var tapkite: [String: Any] = ["systemPrompt": ["append": text]]
            if lean { tapkite["lean"] = true }
            if practice { tapkite["practice"] = true }
            return ["tapkite": tapkite]
        case .agy:
            // Antigravity：initialize 的 agentCapabilities._meta.antigravity.systemPrompt.append 声明了才给
            let cap = ((raw["_meta"] as? [String: Any])?["antigravity"] as? [String: Any])?["systemPrompt"] as? [String: Any]
            guard (cap?["append"] as? NSNumber)?.boolValue == true else { return nil }
            return ["antigravity": ["systemPrompt": ["append": text]]]
        default:
            return nil
        }
    }
}
