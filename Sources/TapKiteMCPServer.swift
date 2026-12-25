// TapKiteMCPServer.swift — TapKite 给 Agent 的工具：应用里的最小 MCP 服务（Streamable HTTP，只听 127.0.0.1）
//
// 设计稿：审阅页 v3.3「画布：出图前自己先看一眼」。TapKite 给 Agent 一个工具 tapkite_canvas_preview(html, height)：在离屏的同一个沙盒里跑一遍
// （AICanvasSandbox.check），返回报错、被拦的请求、超高 / 溢出、空白、文字看不清 / 压在一起、调了没声明的 tapkite.act，再加一张截图；
// Agent 看了自己改，最多 2 轮，过了再发画布卡。
//
// 怎么接到 Agent 上：ACP 的 session/new 里带上 mcpServers（两个适配器都在 initialize 里声明了 HTTP MCP）：
//   {"type":"http","name":"tapkite","url":"http://127.0.0.1:<端口>/mcp/<随机路径>","headers":[{"name":"Authorization","value":"Bearer <随机令牌>"}]}
// 每个会话一个入口（路径、令牌都随机）：调用进来就知道是哪个会话；会话关掉时 revoke。
//
// 协议（只做用得到的）
// - HTTP/1.1：只收带 Content-Length 的请求体（不收分块），keep-alive，请求头 ≤ 16 KB、请求体 ≤ 1 MB；空闲 2 分钟断开；最多 32 条连接
// - 只绑 127.0.0.1（随机端口；重启监听时先试原来的端口）；对方不是本机地址直接断；Host 不是本机、带了非本机 Origin（网页发来的）→ 403
// - 路径不对 404、令牌不对 401；POST 收 JSON-RPC 2.0（单条或批量），回 application/json；只有通知 / 回复 → 202；GET 等 → 405（不开 SSE 流）
// - initialize（对方要的协议版本支持就照用：2025-06-18 / 2025-03-26 / 2024-11-05，不支持回最新的）、ping、tools/list、tools/call；
//   不发 Mcp-Session-Id（无状态：会话靠入口区分）
//
// 对外 API（都可以在任意线程调，回调在主线程）
// - TapKiteMCPServer.shared.start() -> Bool    起监听，等到就绪（最多 2 秒）；已经起了直接 true。App 启动时调一次
// - endpoint(for: key) -> (url, headers)?   这个会话的入口（没有就新建；没起监听时 nil）；mcpServerEntry(for:) 直接给 ACP 的那一项
// - revoke(key) / revokeAll() / stop()
// - onCanvasPreview(key, phase)             .started / .finished(报告)：外壳在卡片的位置显示「画好了，先自己看一眼」
// - passedPreview(key:html:height:)         这段 html（同样高）在这个会话里预检通过过 → 外壳收到画布卡时可以不再自检（AICanvasView checks: false）
// - log / verbose                           日志出口（默认 NSLog，在服务的队列上调）；verbose = true 时每个请求记一行
// - agentGuide                              接上了这个工具的会话，追加在 Agent 说明里（AIViewSpec.agentGuide 后面）
// - setExtraTools(_:)                       其它本地工具（定时 / 条件任务，TaskTools.swift）：tools/list 跟在画布预检后面，tools/call 交到主线程
// - isPreviewToolCall(_:)                   ACP 的 toolCall（tool_call 更新、权限请求里的）是不是这个工具：
//     Claude Code：_meta.claudeCode.toolName = "mcp__tapkite__tapkite_canvas_preview"（mcpServer.name = "tapkite"，source = "dynamic"），标题同名，kind other
//     Codex：标题 "mcp.tapkite.tapkite_canvas_preview"，kind execute，_meta.is_mcp_tool_call = true
//   实测（claude-agent-acp 0.107.0 / codex-acp 2.6.0）：Claude 的 default 模式每次调用都发 session/request_permission（auto 模式不发；
//   session/new 的 _meta.claudeCode.options 里带 allowedTools: [claudeToolName] 就不发）；Codex 的 read-only / agent 模式都不问（工具标了只读）。
//   Claude Code 里 MCP 工具是延后加载的：它会先用 ToolSearch 搜到这个工具再调（说明里写出工具名就行）
import Cocoa
import Network
import Security

/// 一次画布预检走到哪了
enum TapKiteCanvasPreviewPhase {
    case started
    case finished(AICanvasReport)
}

/// TapKite 给 Agent 的其它本地工具（定时 / 条件任务，见 TaskTools.swift），main.swift 接上。
/// 这里不直接引用那几个文件：画布预检的测试不用连任务那几层一起编
struct TapKiteMCPExtraTools {
    /// tools/list 里跟在画布预检后面的几项
    var specs: [[String: Any]]
    /// initialize 的 instructions 里加的一句
    var instructions: String
    /// 在主线程调；done 调一次（MCP 的工具结果：content + isError），哪个线程都行
    var call: (_ name: String, _ arguments: [String: Any], _ key: String, _ done: @escaping ([String: Any]) -> Void) -> Void

    var names: [String] { specs.compactMap { $0["name"] as? String } }
}

final class TapKiteMCPServer: @unchecked Sendable {
    static let shared = TapKiteMCPServer()

    /// 画布在卡片里的宽：卡片栏 380pt − 黑块左右内边距各 16（AIGlassBlock 默认 insets；agentGuide 里写的「约 348pt」）
    static let canvasWidth: CGFloat = 348
    static let serverName = "tapkite"
    static let toolName = "tapkite_canvas_preview"
    /// 适配器那边看到的名字（见文件开头）
    static let claudeToolName = "mcp__tapkite__tapkite_canvas_preview"
    static let codexToolTitle = "mcp.tapkite.tapkite_canvas_preview"
    static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let maxHTMLBytes = 200 * 1024
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 1024 * 1024
    static let maxConnections = 32
    static let idleTimeout: TimeInterval = 120
    /// 排队等着跑的预检最多几个（一次只跑一个）
    static let maxQueuedChecks = 4
    /// 一次预检最多等多久（沙盒自己 4 秒超时；这里兜住规则表编译卡住之类）
    static let checkTimeout: TimeInterval = 15

    /// 主线程
    var onCanvasPreview: ((String, TapKiteCanvasPreviewPhase) -> Void)?
    /// 在服务自己的队列上调
    var log: (String) -> Void = { NSLog("[TapKite] %@", $0) }
    var verbose = false

    /// 下面的状态都只在 q 上读写
    fileprivate let q = DispatchQueue(label: "tapkite.mcp")
    private var listener: NWListener?
    private var port: UInt16?
    private var lastPort: UInt16?
    private var readyWaiters: [() -> Void] = []
    private var conns: [ObjectIdentifier: TapKiteHTTPConnection] = [:]
    private var byPath: [String: Endpoint] = [:]
    private var pathByKey: [String: String] = [:]
    private var jobs: [CheckJob] = []
    private var checking = false
    private var extra: TapKiteMCPExtraTools?
    private var toolRevision: UInt64 = 0

    /// 接上其它本地工具（起监听前调一次；nil = 只有画布预检）
    func setExtraTools(_ tools: TapKiteMCPExtraTools?) {
        q.sync {
            extra = tools
            toolRevision &+= 1
            // 换目录后，旧的预览目录或同名工具不能当作已加载的任务工具。
            for path in Array(byPath.keys) { byPath[path]?.listed.removeAll() }
        }
    }

    private struct Endpoint {
        let key: String
        let token: String
        var listed = Set<String>()
        /// 最近预检通过的几段（html, 高）
        var passed: [(String, CGFloat)] = []
    }

    private struct CheckJob {
        let key: String
        let html: String
        let height: CGFloat
        let declared: Set<String>
        let done: ([String: Any]) -> Void
    }

    // MARK: 监听

    /// 起监听，阻塞到就绪（别在 q 上调）
    @discardableResult
    func start(timeout: TimeInterval = 2) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        let ready: Bool = q.sync {
            if port != nil { return true }
            readyWaiters.append { sem.signal() }
            if listener == nil { makeListener() }
            return false
        }
        if ready { return true }
        _ = sem.wait(timeout: .now() + timeout)
        return q.sync { port != nil }
    }

    /// 停掉监听、断开所有连接，等端口真的关掉（最多 1 秒；别在 q 上调）。入口保留：再 start 时尽量用原来的端口
    func stop() {
        let sem = DispatchSemaphore(value: 0)
        let had: Bool = q.sync {
            Array(conns.values).forEach { $0.close() }
            guard let l = listener else { return false }
            l.stateUpdateHandler = { st in if case .cancelled = st { sem.signal() } }
            l.cancel()
            listener = nil
            port = nil
            return true
        }
        if had { _ = sem.wait(timeout: .now() + 1) }
    }

    var isRunning: Bool { q.sync { port != nil } }

    private func makeListener() {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: lastPort.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any)
        p.acceptLocalOnly = true
        p.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: p) else { log("MCP 服务起不来：NWListener 创建失败"); lastPort = nil; flushReady(); return }
        l.stateUpdateHandler = { [weak self, weak l] st in
            guard let self, let l, l === self.listener else { return }
            switch st {
            case .ready:
                self.port = l.port?.rawValue
                self.lastPort = self.port
                self.log("MCP 服务就绪：127.0.0.1:\(self.port ?? 0)")
                self.flushReady()
            case .failed(let e), .waiting(let e):
                let wasReady = self.port != nil
                self.log("MCP 服务监听失败：\(e)")
                l.cancel()
                self.listener = nil
                self.port = nil
                if wasReady {
                    // 跑着跑着断了：1 秒后在原来的端口重开，会话里记着的地址照样能用
                    self.q.asyncAfter(deadline: .now() + 1) { if self.listener == nil { self.makeListener() } }
                } else {
                    self.lastPort = nil   // 原来的端口被占了：下次随机
                }
                self.flushReady()
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener = l
        l.start(queue: q)
    }

    private func flushReady() {
        let w = readyWaiters
        readyWaiters = []
        w.forEach { $0() }
    }

    private func accept(_ c: NWConnection) {
        guard conns.count < Self.maxConnections, Self.isLoopback(c.endpoint) else { c.cancel(); return }
        let h = TapKiteHTTPConnection(c, server: self)
        conns[ObjectIdentifier(h)] = h
        h.start()
    }

    fileprivate func closed(_ h: TapKiteHTTPConnection) { conns.removeValue(forKey: ObjectIdentifier(h)) }

    static func isLoopback(_ e: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = e else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || (a.asIPv4?.isLoopback ?? false)
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    // MARK: 入口

    /// 这个会话的入口（没有就新建）；没起监听时 nil
    func endpoint(for key: String) -> (url: String, headers: [[String: String]])? {
        q.sync {
            guard let port else { return nil }
            let path: String
            if let p = pathByKey[key] { path = p } else {
                path = Self.randomHex(16)
                byPath[path] = Endpoint(key: key, token: Self.randomHex(32))
                pathByKey[key] = path
            }
            return ("http://127.0.0.1:\(port)/mcp/\(path)", [["name": "Authorization", "value": "Bearer \(byPath[path]!.token)"]])
        }
    }

    /// ACP session/new 的 mcpServers 里的一项
    func mcpServerEntry(for key: String) -> [String: Any]? {
        guard let e = endpoint(for: key) else { return nil }
        return ["type": "http", "name": Self.serverName, "url": e.url, "headers": e.headers]
    }

    func revoke(_ key: String) {
        q.sync {
            guard let p = pathByKey.removeValue(forKey: key) else { return }
            byPath.removeValue(forKey: p)
        }
    }

    func revokeAll() { q.sync { byPath.removeAll(); pathByKey.removeAll() } }

    /// 生成入口不代表服务会用它。只承认这个入口实际通过令牌检查、取得过的工具目录。
    func hasListedTool(_ name: String, key: String) -> Bool {
        q.sync {
            guard port != nil, let path = pathByKey[key] else { return false }
            return byPath[path]?.listed.contains(name) == true
        }
    }

    /// 这段 html（同样高）在这个会话里预检通过过
    func passedPreview(key: String, html: String, height: CGFloat) -> Bool {
        let h = Self.clampHeight(height)
        return q.sync {
            guard let p = pathByKey[key], let ep = byPath[p] else { return false }
            return ep.passed.contains { $0.0 == html && $0.1 == h }
        }
    }

    static func clampHeight(_ h: CGFloat) -> CGFloat { min(AICanvasSpec.maxHeight, max(AICanvasSpec.minHeight, h)) }

    static func randomHex(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        if SecRandomCopyBytes(kSecRandomDefault, n, &b) != errSecSuccess { b = (0..<n).map { _ in UInt8.random(in: 0...255) } }
        return b.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: HTTP 路由

    fileprivate func handle(_ r: TapKiteHTTPRequest, _ reply: @escaping (TapKiteHTTPResponse) -> Void) {
        // DNS 重绑定：Host 必须是本机；网页发来的（带 Origin）只认本机源
        let host = (r.headers["host"] ?? "127.0.0.1").lowercased()
        let hostName = host.hasPrefix("[") ? host : String(host.split(separator: ":").first ?? "")
        guard ["127.0.0.1", "localhost"].contains(hostName) else { reply(.error(403, "Host 不对")); return }
        if let o = r.headers["origin"]?.lowercased(), !(o.hasPrefix("http://127.0.0.1") || o.hasPrefix("http://localhost")) {
            reply(.error(403, "不接受网页的请求")); return
        }
        let path = String(r.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        guard path.hasPrefix("/mcp/"), let ep = byPath[String(path.dropFirst(5))] else { reply(.error(404, "没有这个入口")); return }
        guard Self.tokenMatches(r.headers["authorization"], ep.token) else {
            reply(.error(401, "令牌不对", extra: [("WWW-Authenticate", "Bearer realm=\"tapkite\"")])); return
        }
        guard r.method == "POST" else { reply(.error(405, "只收 POST（不开 SSE 流）", extra: [("Allow", "POST")])); return }
        if let ct = r.headers["content-type"]?.lowercased(), !ct.contains("json") { reply(.error(415, "请求体要是 JSON")); return }
        guard let obj = try? JSONSerialization.jsonObject(with: r.body) else {
            reply(.json(Self.rpcError(nil, -32700, "JSON 解析不了"), status: 400)); return
        }
        let revision = toolRevision
        rpc(obj, key: ep.key) { [weak self] out in
            guard let out else { reply(TapKiteHTTPResponse(status: 202)); return }
            var response = TapKiteHTTPResponse.json(out)
            // 仅 tools/list 的成功结果有这一层 tools。批量响应也要等整个响应实际写出。
            // 这能确认工具目录已交给本机连接，不能证明服务一定会调用工具。
            let results = (out as? [Any] ?? [out]).compactMap { ($0 as? [String: Any])?["result"] as? [String: Any] }
            if response.body.count > 2, let tools = results.compactMap({ $0["tools"] as? [[String: Any]] }).first {
                let names = Set(tools.compactMap { $0["name"] as? String })
                response.didSend = { [weak self] in
                    guard let self, self.toolRevision == revision, let path = self.pathByKey[ep.key],
                          self.byPath[path]?.token == ep.token else { return }
                    self.byPath[path]?.listed = names
                }
            }
            reply(response)
        }
    }

    /// 比较时间和令牌内容无关
    static func tokenMatches(_ header: String?, _ token: String) -> Bool {
        guard let h = header, h.count > 7, h.prefix(7).lowercased() == "bearer " else { return false }
        let a = Array(h.dropFirst(7).trimmingCharacters(in: .whitespaces).utf8), b = Array(token.utf8)
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for i in a.indices { d |= a[i] ^ b[i] }
        return d == 0
    }

    // MARK: JSON-RPC

    /// done(nil) = 只有通知 / 回复，回 202
    private func rpc(_ obj: Any, key: String, _ done: @escaping (Any?) -> Void) {
        guard let batch = obj as? [Any] else { one(obj, key: key, done); return }
        guard !batch.isEmpty else { done(Self.rpcError(nil, -32600, "空的批量请求")); return }
        var out = [Any?](repeating: nil, count: batch.count)
        var left = batch.count
        for (i, m) in batch.enumerated() {
            one(m, key: key) { r in             // 都在 q 上回调
                out[i] = r
                left -= 1
                if left == 0 { let rs = out.compactMap { $0 }; done(rs.isEmpty ? nil : rs) }
            }
        }
    }

    private func one(_ m: Any, key: String, _ done: @escaping (Any?) -> Void) {
        guard let d = m as? [String: Any] else { done(Self.rpcError(nil, -32600, "不是 JSON-RPC 请求")); return }
        guard let method = d["method"] as? String else { done(nil); return }      // 对方的回复（我们不发请求）：收下
        guard let id = d["id"], !(id is NSNull) else { done(nil); return }        // 通知：initialized、cancelled…
        if verbose { log("MCP \(key.prefix(12))：\(method)") }
        let params = d["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let want = params["protocolVersion"] as? String
            let v = want.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
            done(Self.rpcResult(id, [
                "protocolVersion": v,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.serverName, "title": "TapKite", "version": "1.0"],
                "instructions": Self.instructions + (extra.map { " " + $0.instructions } ?? ""),
            ]))
        case "ping":
            done(Self.rpcResult(id, [String: Any]()))
        case "tools/list":
            let tools = [Self.toolSpec] + (extra?.specs ?? [])
            done(Self.rpcResult(id, ["tools": tools]))
        case "tools/call":
            let name = params["name"] as? String ?? "?"
            let args = params["arguments"] as? [String: Any] ?? [:]
            if name == Self.toolName {
                callPreview(args, key: key) { done(Self.rpcResult(id, $0)) }
            } else if let x = extra, x.names.contains(name) {
                // 其它工具在主线程上做（任务清单只在主线程用）；回复回到 q 上发
                DispatchQueue.main.async { [self] in
                    x.call(name, args, key) { [weak self] r in self?.q.async { done(Self.rpcResult(id, r)) } }
                }
            } else {
                done(Self.rpcError(id, -32602, "没有这个工具：\(name)"))
            }
        default:
            done(Self.rpcError(id, -32601, "不支持 \(method)"))
        }
    }

    static func rpcResult(_ id: Any, _ result: Any) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
    static func rpcError(_ id: Any?, _ code: Int, _ msg: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": msg]]
    }

    // MARK: 工具

    /// 接上了这个工具的会话：追加在 Agent 的说明里（跟在 AIViewSpec.agentGuide 的画布那段后面）
    static let agentGuide = """
    画布先自己看一眼：发画布卡之前，先用工具 \(toolName)（html、height、bridge 填要发的那版）在同一个沙盒里跑一遍，它回【画布自检】报告和截图；
    有问题照着改了再调，最多改 2 轮，通过了再把画布卡写进回答（html、height 用通过的那版，TapKite 就不再查）。2 轮还不过就别发这张画布，结论照样写在正文里，能用积木就用积木。
    """

    /// ACP 的 toolCall 是不是这个工具（tool_call / tool_call_update / session/request_permission 里的 toolCall）
    static func isPreviewToolCall(_ tc: [String: Any]) -> Bool {
        let meta = tc["_meta"] as? [String: Any]
        if let cc = meta?["claudeCode"] as? [String: Any], let name = cc["toolName"] as? String {
            let server = (cc["mcpServer"] as? [String: Any])?["name"] as? String
            return name == claudeToolName && (server == nil || server == serverName)
        }
        let title = tc["title"] as? String
        return title == claudeToolName || title == codexToolTitle
    }

    static let instructions = "TapKite 的工具。发画布卡（type: view, kind: canvas）之前，先用 \(toolName) 在同一个沙盒里跑一遍、看报告和截图，有问题改好再跑，最多改 2 轮。"

    static var toolSpec: [String: Any] {
        [
            "name": toolName,
            "title": "画布预检",
            "description": "在 TapKite 卡片里的同一个画布沙盒（宽 \(Int(canvasWidth))pt、深色底、不能联网）离屏跑一遍画布 html，"
                + "返回自检报告和截图：脚本报错、被拦的请求、超高 / 超宽、空白、文字看不清、文字压在一起 / 超出边缘、调了没在 bridge 里声明的 tapkite.act。"
                + "发画布卡之前先调它；有问题照报告改了再调（最多改 2 轮），通过了再发卡。只读，用户看不到。",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "html": ["type": "string", "description": "要发的画布 html（同画布卡的 html 字段，自包含）"],
                    "height": ["type": "number", "minimum": 120, "maximum": 320, "default": 220, "description": "画布高（pt），同画布卡的 height"],
                    "bridge": ["type": "object", "additionalProperties": ["type": "integer"],
                               "description": "同画布卡的 bridge：tapkite.act 的 id → actions 的下标"],
                ] as [String: Any],
                "required": ["html"],
            ] as [String: Any],
            "annotations": ["title": "画布预检", "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
        ]
    }

    static func toolError(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": "【画布预检】" + text]], "isError": true]
    }

    private func callPreview(_ a: [String: Any], key: String, _ done: @escaping ([String: Any]) -> Void) {
        guard let html = a["html"] as? String, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            done(Self.toolError("缺少 html")); return
        }
        let bytes = html.utf8.count
        guard bytes <= Self.maxHTMLBytes else {
            done(Self.toolError("html 有 \(bytes / 1024) KB，超过 \(Self.maxHTMLBytes / 1024) KB：去掉多余的空白和重复的路径，图片换成矢量或缩小")); return
        }
        var height = AICanvasSpec.defaultHeight
        if let n = a["height"] as? NSNumber { height = CGFloat(n.doubleValue) }
        else if let s = a["height"] as? String, let n = Double(s) { height = CGFloat(n) }
        var declared = Set<String>()
        if let b = a["bridge"] as? [String: Any] { declared = Set(b.keys) }
        else if let b = a["bridge"] as? [String] { declared = Set(b) }
        guard jobs.count < Self.maxQueuedChecks else { done(Self.toolError("同时在跑的预检太多，稍后再试")); return }
        jobs.append(CheckJob(key: key, html: html, height: Self.clampHeight(height), declared: declared, done: done))
        pump()
    }

    /// 一次只跑一个（每次都是一个离屏 WKWebView）
    private func pump() {
        guard !checking, !jobs.isEmpty else { return }
        let j = jobs.removeFirst()
        guard pathByKey[j.key] != nil else { j.done(Self.toolError("会话已经结束")); pump(); return }
        checking = true
        var over = false
        let finish: (AICanvasReport) -> Void = { [weak self] r in      // 在 q 上
            guard let self, !over else { return }
            over = true
            self.checking = false
            if r.ok, let p = self.pathByKey[j.key] {
                self.byPath[p]?.passed.append((j.html, j.height))
                if (self.byPath[p]?.passed.count ?? 0) > 3 { self.byPath[p]?.passed.removeFirst() }
            }
            j.done(Self.toolResult(r))
            if self.verbose { self.log("MCP 画布预检：\(r.ok ? "通过" : r.kinds.map(\.rawValue).joined(separator: ","))（\(String(format: "%.2f", r.duration)) 秒）") }
            DispatchQueue.main.async { self.onCanvasPreview?(j.key, .finished(r)) }
            self.pump()
        }
        q.asyncAfter(deadline: .now() + Self.checkTimeout) {
            var r = AICanvasReport()
            r.size = CGSize(width: Self.canvasWidth, height: j.height)
            r.problems = [AICanvasProblem(kind: .timeout, detail: "\(Int(Self.checkTimeout)) 秒内没跑完")]
            finish(r)
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.onCanvasPreview?(j.key, .started)
                AICanvasSandbox.check(html: j.html, height: j.height, width: Self.canvasWidth, declared: j.declared) { r in
                    self.q.async { finish(r) }
                }
            }
        }
    }

    /// 报告 → MCP 的工具结果：文字（通过 / 编号的问题）+ 截图
    static func toolResult(_ r: AICanvasReport) -> [String: Any] {
        var text = r.reportText()
        if r.ok {
            text += "可以发画布卡了（html、height 就用这次的）。"
        } else if let i = text.range(of: "\n改好后", options: .backwards) {
            // 沙盒的报告是写给「已经发出去的卡」的：这里还没发，换成预检的说法
            text = String(text[..<i.lowerBound]) + "\n改好后再调一次 \(toolName)（最多改 2 轮），过了再发画布卡。"
        }
        var content: [[String: Any]] = []
        if let png = r.snapshotPNG {
            text += "\n截图在后面（合成在画布底色上，就是用户会看到的样子）。"
            content = [["type": "text", "text": text], ["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]]
        } else {
            content = [["type": "text", "text": text]]
        }
        return ["content": content, "isError": false]
    }
}

// MARK: - HTTP/1.1（最小）

fileprivate struct TapKiteHTTPRequest {
    var method: String
    var target: String
    /// 键都是小写
    var headers: [String: String]
    var body: Data
    var keepAlive: Bool
}

fileprivate struct TapKiteHTTPResponse {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()
    var close = false
    var didSend: (() -> Void)?

    static func json(_ obj: Any, status: Int = 200) -> TapKiteHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return TapKiteHTTPResponse(status: status, headers: [("Content-Type", "application/json")], body: data)
    }

    /// 出错：JSON-RPC 格式的错误体（客户端多半会去解析）
    static func error(_ status: Int, _ msg: String, close: Bool = false, extra: [(String, String)] = []) -> TapKiteHTTPResponse {
        var r = json(TapKiteMCPServer.rpcError(nil, -32000, msg), status: status)
        r.headers += extra
        r.close = close
        return r
    }

    static let reasons = [100: "Continue", 200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                          404: "Not Found", 405: "Method Not Allowed", 411: "Length Required", 413: "Payload Too Large",
                          415: "Unsupported Media Type", 431: "Request Header Fields Too Large", 501: "Not Implemented"]

    func serialized(keepAlive: Bool) -> Data {
        var s = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\n"
        for (k, v) in headers { s += "\(k): \(v)\r\n" }
        s += "Content-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return Data(s.utf8) + body
    }
}

fileprivate enum TapKiteHTTPParse {
    case needMore
    case needBody(expectContinue: Bool)
    case request(TapKiteHTTPRequest, used: Int)
    case fail(Int, String)
}

fileprivate enum TapKiteHTTPParser {
    static let crlf2 = Data("\r\n\r\n".utf8)

    static func parse(_ buf: Data) -> TapKiteHTTPParse {
        guard let end = buf.range(of: crlf2) else { return buf.count > TapKiteMCPServer.maxHeaderBytes ? .fail(431, "请求头太大") : .needMore }
        let headLen = end.lowerBound - buf.startIndex
        guard headLen <= TapKiteMCPServer.maxHeaderBytes else { return .fail(431, "请求头太大") }
        guard let head = String(data: buf[buf.startIndex..<end.lowerBound], encoding: .utf8) else { return .fail(400, "请求头不是 UTF-8") }
        var lines = head.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return .fail(400, "请求行不对") }
        var headers: [String: String] = [:]
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { return .fail(400, "请求头不对") }
            let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if let old = headers[k] {
                if k == "content-length" { if old != v { return .fail(400, "Content-Length 不一致") } else { continue } }
                headers[k] = old + ", " + v
            } else {
                headers[k] = v
            }
        }
        let method = String(parts[0]).uppercased()
        if headers["transfer-encoding"] != nil { return .fail(501, "不收分块传输，请带 Content-Length") }
        var length = 0
        if let cl = headers["content-length"] {
            guard let n = Int(cl), n >= 0 else { return .fail(400, "Content-Length 不对") }
            length = n
        } else if method == "POST" {
            return .fail(411, "要带 Content-Length")
        }
        guard length <= TapKiteMCPServer.maxBodyBytes else { return .fail(413, "请求体太大（最多 \(TapKiteMCPServer.maxBodyBytes / 1024) KB）") }
        let bodyStart = end.upperBound
        guard buf.endIndex - bodyStart >= length else { return .needBody(expectContinue: headers["expect"]?.lowercased() == "100-continue") }
        let conn = headers["connection"]?.lowercased() ?? ""
        let keepAlive = parts[2] == "HTTP/1.1" ? !conn.contains("close") : conn.contains("keep-alive")
        let req = TapKiteHTTPRequest(method: method, target: String(parts[1]), headers: headers,
                                 body: buf.subdata(in: bodyStart..<(bodyStart + length)), keepAlive: keepAlive)
        return .request(req, used: bodyStart + length - buf.startIndex)
    }
}

/// 一条连接：按顺序一个一个处理请求（同一条连接上不并发），空闲久了断开
fileprivate final class TapKiteHTTPConnection {
    let conn: NWConnection
    private weak var server: TapKiteMCPServer?
    private var buffer = Data()
    private var busy = false
    private var sentContinue = false
    private var isClosed = false
    /// 对方已经不再发了（半关闭）：手上的请求回完就断
    private var peerDone = false
    private var idle: DispatchWorkItem?

    init(_ c: NWConnection, server: TapKiteMCPServer) {
        conn = c
        self.server = server
    }

    func start() {
        guard let server else { return }
        conn.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        conn.start(queue: server.q)
        touch()
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.touch()
                self.process()
            }
            if complete || error != nil { self.peerDone = true; if !self.busy { self.close() }; return }
            guard !self.isClosed else { return }
            // 处理中的请求后面又堆了太多（流水线）：断开
            if self.buffer.count > TapKiteMCPServer.maxHeaderBytes + TapKiteMCPServer.maxBodyBytes { self.close(); return }
            self.receive()
        }
    }

    private func process() {
        guard !busy, !isClosed else { return }
        switch TapKiteHTTPParser.parse(buffer) {
        case .needMore:
            return
        case .needBody(let expect):
            if expect && !sentContinue {
                sentContinue = true
                conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
            }
        case .fail(let status, let msg):
            busy = true
            respond(.error(status, msg, close: true), keepAlive: false)
        case .request(let r, let used):
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + used))
            sentContinue = false
            busy = true
            guard let server else { close(); return }
            server.handle(r) { [weak self] resp in self?.respond(resp, keepAlive: r.keepAlive) }
        }
    }

    private func respond(_ resp: TapKiteHTTPResponse, keepAlive: Bool) {
        guard !isClosed else { return }
        let keep = keepAlive && !resp.close
        conn.send(content: resp.serialized(keepAlive: keep), completion: .contentProcessed { [weak self] err in
            guard let self, !self.isClosed else { return }
            if err == nil { resp.didSend?() }
            if !keep || err != nil { self.close(); return }
            self.busy = false
            self.touch()
            self.process()
            if self.peerDone && !self.busy { self.close() }
        })
    }

    private func touch() {
        idle?.cancel()
        guard let server else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.isClosed else { return }
            if self.busy { self.touch() } else { self.close() }
        }
        idle = w
        server.q.asyncAfter(deadline: .now() + TapKiteMCPServer.idleTimeout, execute: w)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        idle?.cancel()
        conn.stateUpdateHandler = nil
        conn.cancel()
        server?.closed(self)
    }
}
