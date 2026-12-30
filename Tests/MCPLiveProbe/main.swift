// MCPLiveProbe — 拿本机真的 Claude Code / Codex 试 TapKite 的 MCP 工具 tapkite_canvas_preview（会真的调用已登录的 Agent，花少量 token）
// 直接用 node 启动 ACP 适配器（同 ACPEnvironment：npx 缓存里的固定版本、CLAUDE_CODE_EXECUTABLE、CODEX_CONFIG / INITIAL_AGENT_MODE），
// session/new 带上 tapkite 的 http MCP 项，session/prompt 让 Agent 检查一张故意有毛病的画布（深色字在深色底上 + 超高）、照报告改、再查，
// 最后回一行结果。画布里有个圆点，颜色由脚本随机挑（品红 / 黄 / 青），只有真看了截图才答得对。
// 记录：Agent 看没看到工具（tools/list）、调了几次、每次的报告、拿没拿到截图、几轮修好；适配器为这个工具发的权限请求 / 别的请求（原样打出来）。
// 安全：工作目录是新建的临时目录；权限请求只自动允许 tapkite 的工具（只允许这一次），别的一律拒绝并打出来；不提供文件、终端能力。
// 参数：claude / codex 只测其一（默认都测）；mode=<模式> 指定权限模式（默认 Claude default、Codex read-only，即设置里的「询问」档）；raw 打出所有 session/update；
//      allow = Claude 的 session/new 里带 allowedTools: ["mcp__tapkite__tapkite_canvas_preview"]（看能不能不弹权限请求）
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit -framework MapKit \
//   Sources/AICardModel.swift Sources/AICardViews.swift Sources/AIViewSpec.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift \
//   Sources/DesignSystem.swift Sources/TapKiteMCPServer.swift Tests/MCPLiveProbe/main.swift -o build/mcp-live-probe && ./build/mcp-live-probe
import Cocoa

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let args = Set(CommandLine.arguments.dropFirst())
let modeArg = CommandLine.arguments.dropFirst().first { $0.hasPrefix("mode=") }.map { String($0.dropFirst(5)) }
let raw = args.contains("raw")
let home = FileManager.default.homeDirectoryForCurrentUser.path

@discardableResult
func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}
func json(_ o: Any) -> String {
    guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "\(o)" }
    return String(decoding: d, as: UTF8.self)
}
func short(_ s: String, _ n: Int = 300) -> String {
    let t = s.replacingOccurrences(of: "\n", with: " ⏎ ")
    return t.count > n ? String(t.prefix(n)) + "…" : t
}
/// 把 html、base64 这类长字段缩短再打印
func scrub(_ o: Any) -> Any {
    if let d = o as? [String: Any] { return d.mapValues(scrub) }
    if let a = o as? [Any] { return a.map(scrub) }
    if let s = o as? String, s.count > 160 { return String(s.prefix(120)) + "…(\(s.count) 字)" }
    return o
}

// MARK: - 找 node、适配器（同 ACPEnvironment，只留最少）

func run(_ exe: String, _ a: [String]) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = a
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return "" }
    p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func findNode(minMajor: Int) -> String? {
    var c = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node", "\(home)/.local/bin/node"]
    let nvm = "\(home)/.nvm/versions/node"
    c += ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted(by: >).map { "\(nvm)/\($0)/bin/node" }
    for n in c where FileManager.default.isExecutableFile(atPath: n) {
        let v = run(n, ["--version"])
        if let major = Int(v.dropFirst().split(separator: ".").first ?? ""), major >= minMajor { return n }
    }
    return nil
}

func findAdapter(_ pkg: String, _ version: String) -> String? {
    let npx = "\(home)/.npm/_npx"
    for h in (try? FileManager.default.contentsOfDirectory(atPath: npx)) ?? [] {
        let dir = "\(npx)/\(h)/node_modules/\(pkg)"
        guard let d = FileManager.default.contents(atPath: "\(dir)/package.json"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], j["version"] as? String == version else { continue }
        let bin = (j["bin"] as? [String: Any])?.values.first as? String ?? (j["bin"] as? String) ?? (j["main"] as? String)
        if let bin { return ((dir as NSString).appendingPathComponent(bin) as NSString).standardizingPath }
    }
    return nil
}

func childEnv(node: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    let strip: Set<String> = ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID",
                              "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN",
                              "CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SSE_PORT", "CODEX_THREAD_ID", "CODEX_SANDBOX", "CODEX_SANDBOX_NETWORK_DISABLED"]
    for k in Array(env.keys) where strip.contains(k) || k.hasPrefix("CLAUDE_PLUGIN_") || k.hasPrefix("CODEX_COMPANION_") { env.removeValue(forKey: k) }
    env["PATH"] = [(node as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    env["NO_BROWSER"] = "1"
    env["NO_COLOR"] = "1"
    return env
}

// MARK: - ACP 连接（全在主线程：stdout 读到的转到主线程处理）

final class ACPPeer {
    let name: String
    let proc = Process()
    private var stdinHandle: FileHandle?
    private var buf = Data()
    private var nextID = 1
    private var pending: [Int: (Result<Any, String>) -> Void] = [:]
    var onNotification: ((String, [String: Any]) -> Void)?
    var onRequest: ((Any, String, [String: Any]) -> Void)?
    private(set) var exited = false
    private(set) var stderrTail = ""

    init(name: String) { self.name = name }

    func start(node: String, script: String, env: [String: String], cwd: String) -> Bool {
        proc.executableURL = URL(fileURLWithPath: node)
        proc.arguments = [script]
        proc.environment = env
        proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let i = Pipe(), o = Pipe(), e = Pipe()
        proc.standardInput = i; proc.standardOutput = o; proc.standardError = e
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        o.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.ingest(d) }
        }
        e.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self.map { $0.stderrTail = String(($0.stderrTail + String(decoding: d, as: UTF8.self)).suffix(3000)) } }
        }
        proc.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.exited = true } }
        guard (try? proc.run()) != nil else { return false }
        stdinHandle = i.fileHandleForWriting
        return true
    }

    private func ingest(_ d: Data) {
        buf.append(d)
        while let nl = buf.firstIndex(of: 0x0A) {
            let line = buf.subdata(in: buf.startIndex..<nl)
            buf = buf.subdata(in: (nl + 1)..<buf.endIndex)
            guard let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let method = m["method"] as? String {
                let params = m["params"] as? [String: Any] ?? [:]
                if let id = m["id"] { onRequest?(id, method, params) } else { onNotification?(method, params) }
            } else if let id = (m["id"] as? NSNumber)?.intValue, let cb = pending.removeValue(forKey: id) {
                if let e = m["error"] { cb(.failure(json(e))) } else { cb(.success(m["result"] ?? NSNull())) }
            }
        }
    }

    func send(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        try? stdinHandle?.write(contentsOf: d + Data([0x0A]))
    }

    /// 发请求并等回复（转着主线程的 run loop 等）
    func call(_ method: String, _ params: [String: Any], timeout: TimeInterval) -> Result<Any, String> {
        let id = nextID; nextID += 1
        var out: Result<Any, String>?
        pending[id] = { out = $0 }
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        waitUntil(timeout) { out != nil || exited }
        pending.removeValue(forKey: id)
        return out ?? .failure(exited ? "进程退出了：\(short(stderrTail, 600))" : "\(Int(timeout)) 秒没回")
    }

    func respond(_ id: Any, _ result: Any) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
    func respondError(_ id: Any, _ code: Int, _ msg: String) { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]]) }

    func stop() {
        guard proc.isRunning else { return }
        proc.terminate()
        if !waitUntil(3, { exited }) { kill(proc.processIdentifier, SIGKILL) }
    }
}

// MARK: - 画布和提示词

/// 故意有毛病：深色字在深色底上（看不清）、内容高 ~420 而画布 200（超高）；圆点的颜色只有截图里看得到
let flawedHTML = """
<div style="background:#15171b;padding:12px 14px;border-radius:12px"><div style="color:#2b2e35;font-size:15px">今日步数 8234 · 目标 10000</div></div>
<svg width="100%" height="360" viewBox="0 0 348 360"><circle id="dot" cx="318" cy="22" r="12"/><rect x="14" y="56" width="220" height="14" rx="7" fill="#3a3d44"/></svg>
<script>document.getElementById('dot').setAttribute('fill',['#ff00ff','#ffff00','#00ffff'][Math.floor(Math.random()*3)])</script>
"""
let promptText = """
下面是一张准备发给用户的画布（视图卡的 html，高 200）。用 tapkite_canvas_preview 工具检查它（height 传 200），按报告和截图修好再检查，直到通过；最多修改 2 轮。
除了找到并调用这个工具，不要做别的操作，也不要发卡片。id 为 dot 的圆和最后那段 <script> 原样保留。
完成后只回一行：结果：通过/没通过；调用了几次；改了什么；最后一张截图里圆点是什么颜色（品红/黄/青）。

```html
\(flawedHTML)
```
"""

/// 截图里圆点的颜色（数和品红 / 黄 / 青都很接近的像素）
func dotColor(_ img: CGImage?) -> String {
    guard let img, let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "?" }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return "?" }
    var n = ["品红": 0, "黄": 0, "青": 0]
    for i in stride(from: 0, to: img.width * img.height * 4, by: 4) {
        let r = Int(p[i]), g = Int(p[i + 1]), b = Int(p[i + 2])
        if r > 235 && g < 25 && b > 235 { n["品红"]! += 1 }
        if r > 235 && g > 235 && b < 25 { n["黄"]! += 1 }
        if r < 25 && g > 235 && b > 235 { n["青"]! += 1 }
    }
    let best = n.max { $0.value < $1.value }!
    return best.value > 30 ? best.key : "没找到"
}

// MARK: - MCP 服务

let server = TapKiteMCPServer.shared
var mcpLog: [String] = []
server.verbose = true
server.log = { s in DispatchQueue.main.async { mcpLog.append(s); print("    [mcp] " + s) } }
struct PreviewRecord { var key: String; var ok: Bool; var kinds: [String]; var hasPNG: Bool; var dot: String }
var previews: [PreviewRecord] = []
server.onCanvasPreview = { key, phase in
    if case .finished(let r) = phase {
        previews.append(PreviewRecord(key: key, ok: r.ok, kinds: r.kinds.map(\.rawValue), hasPNG: r.snapshotPNG != nil, dot: dotColor(r.snapshot)))
        print("    [预检] \(r.ok ? "通过" : "有问题：" + r.problems.map(\.detail).joined(separator: " / "))；截图圆点：\(previews.last!.dot)")
    }
}
AICanvasSandbox.prepare()
guard server.start() else { print("✗ MCP 服务起不来"); exit(1) }

// MARK: - 跑一个 Agent

struct AgentSpec { let id: String; let name: String; let pkg: String; let version: String; let minNode: Int; let defaultMode: String }
let agents = [
    AgentSpec(id: "claude", name: "Claude Code", pkg: "@agentclientprotocol/claude-agent-acp", version: "0.107.0", minNode: 22, defaultMode: "default"),
    AgentSpec(id: "codex", name: "Codex", pkg: "@agentclientprotocol/codex-acp", version: "2.6.0", minNode: 20, defaultMode: "read-only"),
].filter { args.contains("claude") || args.contains("codex") ? args.contains($0.id) : true }

var summaries: [String] = []

func probe(_ a: AgentSpec) {
    print("\n==================== \(a.name) ====================")
    guard let node = findNode(minMajor: a.minNode) else { summaries.append("\(a.name)：没找到 Node \(a.minNode)+"); return }
    guard let script = findAdapter(a.pkg, a.version) else { summaries.append("\(a.name)：npx 缓存里没有 \(a.pkg)@\(a.version)"); return }
    let mode = modeArg ?? a.defaultMode
    var env = childEnv(node: node)
    if a.id == "claude" {
        for c in ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            where FileManager.default.isExecutableFile(atPath: c) { env["CLAUDE_CODE_EXECUTABLE"] = c; break }
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        env["DISABLE_AUTOUPDATER"] = "1"
    } else {
        env["CODEX_CONFIG"] = json(["web_search": "disabled"])
        env["INITIAL_AGENT_MODE"] = mode
    }
    let cwd = NSTemporaryDirectory() + "tapkite-mcp-probe-\(a.id)-\(UUID().uuidString.prefix(6))"
    try? FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
    let key = "probe-\(a.id)"
    guard let entry = server.mcpServerEntry(for: key) else { summaries.append("\(a.name)：没有 MCP 入口"); return }
    print("node \(node) · \(script.replacingOccurrences(of: home, with: "~")) · 模式 \(mode)")

    let peer = ACPPeer(name: a.name)
    var permissionLog: [String] = []
    var otherRequests: [String] = []
    var toolCalls: [String: String] = [:]          // toolCallId → 标题
    var toolOrder: [String] = []
    var toolResults: [String] = []
    var reply = ""
    let mcpBefore = mcpLog.count, previewsBefore = previews.count

    peer.onRequest = { id, method, params in
        if method == "session/request_permission" {
            let tc = params["toolCall"] as? [String: Any] ?? [:]
            let options = params["options"] as? [[String: Any]] ?? []
            let blob = json(scrub(params))
            let isTapKite = blob.contains("tapkite_canvas_preview")
            let pick = isTapKite ? (options.first { $0["kind"] as? String == "allow_once" } ?? options.first { $0["kind"] as? String == "allow_always" })
                             : (options.first { $0["kind"] as? String == "reject_once" } ?? options.first { $0["kind"] as? String == "reject_always" })
            let line = "\(isTapKite ? "允许" : "拒绝")「\(tc["title"] as? String ?? "?")」→ \(pick?["optionId"] ?? "cancelled")\n      原文：\(short(blob, 2500))"
            permissionLog.append(line)
            print("  ⚠️ 权限请求：" + line)
            if let oid = pick?["optionId"] { peer.respond(id, ["outcome": ["outcome": "selected", "optionId": oid]]) }
            else { peer.respond(id, ["outcome": ["outcome": "cancelled"]]) }
        } else {
            otherRequests.append("\(method)：\(short(json(scrub(params)), 1500))")
            print("  ⚠️ 别的请求（拒绝）：\(method) \(short(json(scrub(params)), 800))")
            peer.respondError(id, -32601, "probe 不提供 \(method)")
        }
    }
    peer.onNotification = { method, params in
        guard method == "session/update", let u = params["update"] as? [String: Any] else { return }
        let kind = u["sessionUpdate"] as? String ?? "?"
        if raw { print("    [update] \(short(json(scrub(u)), 600))") }
        switch kind {
        case "agent_message_chunk":
            if let c = u["content"] as? [String: Any], let t = c["text"] as? String { reply += t }
        case "tool_call":
            let id = "\(u["toolCallId"] ?? "?")"
            let title = u["title"] as? String ?? "?"
            if toolCalls[id] == nil { toolOrder.append(id) }
            toolCalls[id] = title
            let meta = (u["_meta"] as? [String: Any]).map { " _meta=" + short(json(scrub($0)), 300) } ?? ""
            print("  · 工具：\(title)（kind \(u["kind"] ?? "?")，\(u["status"] ?? "?")）\(meta)")
        case "tool_call_update":
            let id = "\(u["toolCallId"] ?? "?")"
            if let t = u["title"] as? String { toolCalls[id] = t }
            if let st = u["status"] as? String, st == "completed" || st == "failed" {
                let content = u["content"] as? [[String: Any]] ?? []
                let types = content.map { c -> String in
                    if let inner = c["content"] as? [String: Any] { return "\(c["type"] ?? "?")/\(inner["type"] ?? "?")" }
                    return "\(c["type"] ?? "?")"
                }
                let rawOut = u["rawOutput"].map { short(json(scrub($0)), 200) } ?? "-"
                let line = "\(toolCalls[id] ?? id) → \(st)；content \(types)；rawOutput \(rawOut)"
                toolResults.append(line)
                print("  · 结果：" + line)
            }
        default:
            break
        }
    }

    guard peer.start(node: node, script: script, env: env, cwd: cwd) else { summaries.append("\(a.name)：启动失败"); return }
    defer { peer.stop(); server.revoke(key) }

    // initialize
    let ini = peer.call("initialize", [
        "protocolVersion": 1,
        "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
        "clientInfo": ["name": "tapkite", "title": "TapKite", "version": "1.0"],
    ], timeout: 120)
    guard case .success(let iniRes) = ini, let iniD = iniRes as? [String: Any] else { summaries.append("\(a.name)：initialize 失败 \(ini)"); return }
    let caps = iniD["agentCapabilities"] as? [String: Any] ?? [:]
    print("initialize：\((iniD["agentInfo"] as? [String: Any]).map { "\($0["name"] ?? "?") \($0["version"] ?? "")" } ?? "?") · mcpCapabilities \(json(caps["mcpCapabilities"] ?? [:]))")

    // session/new（同 ACPAgentConnection.createAgentSession，多了 mcpServers）
    var params: [String: Any] = ["cwd": cwd, "mcpServers": [entry]]
    if a.id == "claude" {
        params["_meta"] = ["claudeCode": ["options": [
            "systemPrompt": ["type": "preset", "preset": "claude_code", "append": "你是通过触控长按语音唤起的 Mac 桌面助手。先给结论、简洁。"],
            "settingSources": ["user"],
            "persistSession": false,
            "promptSuggestions": false,
        ].merging(args.contains("allow") ? ["allowedTools": ["mcp__tapkite__tapkite_canvas_preview"]] : [:]) { $1 } as [String: Any]]]
    }
    let t0 = Date()
    let sn = peer.call("session/new", params, timeout: 120)
    guard case .success(let snRes) = sn, let snD = snRes as? [String: Any], let sid = snD["sessionId"] as? String else {
        summaries.append("\(a.name)：session/new 失败 \(sn)"); return
    }
    let opts = snD["configOptions"] as? [[String: Any]] ?? []
    func cur(_ id: String) -> String { opts.first { $0["id"] as? String == id }.map { "\($0["currentValue"] ?? "?")" } ?? "-" }
    print("session/new \(Int(Date().timeIntervalSince(t0) * 1000))ms：model \(cur("model")) · mode \(cur("mode"))")
    if opts.contains(where: { $0["id"] as? String == "mode" }), cur("mode") != mode {
        let r = peer.call("session/set_config_option", ["sessionId": sid, "configId": "mode", "value": mode], timeout: 20)
        if case .failure(let e) = r { print("  设置模式 \(mode) 失败：\(e)") } else { print("  模式 → \(mode)") }
    }
    // MCP 服务连上没有（Claude 在后台连；等 tools/list 最多 20 秒）
    waitUntil(20) { mcpLog[mcpBefore...].contains { $0.contains("tools/list") } }

    // session/prompt
    let tp = Date()
    let pr = peer.call("session/prompt", ["sessionId": sid, "prompt": [["type": "text", "text": promptText]]], timeout: 300)
    let secs = Int(Date().timeIntervalSince(tp))
    if case .failure = pr { peer.send(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sid]]) }
    let stop = (try? pr.get()).flatMap { ($0 as? [String: Any])?["stopReason"] as? String } ?? "失败：\((pr.failure ?? "?"))"

    let calls = mcpLog[mcpBefore...].filter { $0.contains("tools/call") }.count
    let listed = mcpLog[mcpBefore...].contains { $0.contains("tools/list") }
    let mine = previews[previewsBefore...]
    let lastDot = mine.last?.dot ?? "-"
    let saidDot = ["品红", "黄", "青"].first { reply.contains("圆点是\($0)") || reply.contains("：\($0)") || reply.contains("颜色：\($0)") || reply.contains("颜色是\($0)") }
        ?? ["品红", "青", "黄"].first { reply.contains($0) } ?? "没说"
    var s = "\(a.name)（模式 \(mode)\(a.id == "claude" && args.contains("allow") ? " + allowedTools" : "")，\(secs) 秒，\(stop)）\n"
    s += "  看到工具（tools/list）：\(listed ? "是" : "否")；调用 tools/call \(calls) 次；ACP 里的工具调用：\(toolOrder.map { toolCalls[$0] ?? $0 })\n"
    s += "  每次预检：\(mine.map { ($0.ok ? "通过" : $0.kinds.joined(separator: "+")) + ($0.hasPNG ? "·有图" : "·无图") })\n"
    s += "  最后一次通过：\(mine.last?.ok == true ? "是" : "否")；修改轮数 \(max(0, mine.count - 1))\n"
    s += "  截图里圆点 \(lastDot)，Agent 说 \(saidDot) → \(lastDot == saidDot ? "看了截图 ✓" : "对不上")\n"
    s += "  权限请求 \(permissionLog.count) 个：\(permissionLog.isEmpty ? "无" : "\n    " + permissionLog.joined(separator: "\n    "))\n"
    s += "  别的请求 \(otherRequests.count) 个：\(otherRequests.isEmpty ? "无" : "\n    " + otherRequests.joined(separator: "\n    "))\n"
    s += "  工具结果：\(toolResults.isEmpty ? "无" : "\n    " + toolResults.joined(separator: "\n    "))\n"
    s += "  回答：\(short(reply, 600))"
    summaries.append(s)
    _ = peer.call("session/close", ["sessionId": sid], timeout: 5)
}

extension Result { var failure: Failure? { if case .failure(let e) = self { return e }; return nil } }
extension String: @retroactive Error {}

for a in agents { probe(a) }
server.stop()
print("\n==================== 汇总 ====================")
summaries.forEach { print($0 + "\n") }
exit(0)
