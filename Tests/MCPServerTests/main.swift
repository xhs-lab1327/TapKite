// MCPServerTests — TapKite 的 MCP 服务（TapKiteMCPServer）：入口、HTTP、JSON-RPC、画布预检工具
// 只绑 127.0.0.1（本机别的地址、::1 都连不上）；路径不对 404、令牌不对 / 别的会话的令牌 401、网页来的 403、GET 405；
// 原始 HTTP：keep-alive 一条连接两次请求、不带长度 411、分块 501、太大 413、Expect: 100-continue；
// initialize（协议版本照用 / 不认识回最新）→ initialized 202 → tools/list（只读标注）→ tools/call：
// 能用的 SVG → 「通过」+ PNG 截图；脚本报错 + fetch 外网 → 编号的问题；超过 200 KB → 错误结果；批量请求；两个会话同时调（排队跑完）；
// 排队上限；onCanvasPreview 的先后；passedPreview；认出适配器里的这个工具；接上的其它工具（假的任务工具：tools/list 跟在后面、
// instructions 加一句、tools/call 在主线程上调并挂着等它回）；revoke 之后 404；stop / 再 start 用回原端口。全部通过退出码 0。
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit -framework MapKit -framework SwiftUI \
//   Sources/AICardModel.swift Sources/AICardProtocol*.swift Sources/AIViewSpec.swift Sources/AICardViews.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift \
//   Sources/DesignSystem.swift Sources/TapKiteMCPServer.swift Tests/MCPServerTests/main.swift -o build/mcp-server-tests && ./build/mcp-server-tests
import Cocoa
import Darwin

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print((ok ? "✓ " : "✗ ") + what)
    if !ok { failures.append(what) }
}
@discardableResult
func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}

// MARK: - 起服务

let server = TapKiteMCPServer.shared
server.verbose = ProcessInfo.processInfo.environment["MCP_VERBOSE"] != nil
var events: [(String, String)] = []       // (key, started / finished:ok|kinds)
server.onCanvasPreview = { key, phase in
    switch phase {
    case .started: events.append((key, "started"))
    case .finished(let r): events.append((key, "finished:" + (r.ok ? "ok" : r.kinds.map(\.rawValue).joined(separator: ","))))
    }
}
let taskDiscoveryOnly = CommandLine.arguments.contains("--task-discovery")
if !taskDiscoveryOnly { AICanvasSandbox.prepare() }

print("— 起监听、入口")
check(server.endpoint(for: "early") == nil, "没起监听时没有入口")
let t0 = Date()
check(server.start(), "起监听（\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
check(server.start(), "再 start 一次直接返回")
guard let ep1 = server.endpoint(for: "s1"), let ep2 = server.endpoint(for: "s2"), let url1 = URL(string: ep1.url) else {
    print("✗ 拿不到入口"); exit(1)
}
let port = UInt16(url1.port ?? 0)
check(ep1.url.hasPrefix("http://127.0.0.1:") && url1.path.hasPrefix("/mcp/") && url1.path.count >= 5 + 32, "入口是 127.0.0.1 上的随机路径：\(url1.path.prefix(14))…")
check(server.endpoint(for: "s1")!.url == ep1.url, "同一个会话再要一次是同一个入口")
check(ep1.url != ep2.url && ep1.headers[0]["value"] != ep2.headers[0]["value"], "两个会话的路径、令牌都不一样")
let entry = server.mcpServerEntry(for: "s1") ?? [:]
let entryHeaders = entry["headers"] as? [[String: String]] ?? []
check(entry["type"] as? String == "http" && entry["name"] as? String == "tapkite" && entry["url"] as? String == ep1.url
      && entryHeaders.count == 1 && entryHeaders[0]["name"] == "Authorization" && (entryHeaders[0]["value"] ?? "").hasPrefix("Bearer "),
      "mcpServerEntry 是 ACP 的 http 项：{type, name, url, headers:[{name, value}]}")

// MARK: - HTTP 客户端

let session = URLSession(configuration: .ephemeral)
struct HTTPResult { var status: Int; var headers: [String: String]; var body: Data; var json: Any? { try? JSONSerialization.jsonObject(with: body) } }

func http(_ method: String, _ url: String, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 25) -> HTTPResult? {
    var req = URLRequest(url: URL(string: url)!, timeoutInterval: timeout)
    req.httpMethod = method
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body
    var out: HTTPResult?
    var done = false
    session.dataTask(with: req) { d, r, _ in
        let h = r as? HTTPURLResponse
        let res = h.map { HTTPResult(status: $0.statusCode, headers: ($0.allHeaderFields as? [String: String]) ?? [:], body: d ?? Data()) }
        DispatchQueue.main.async { out = res; done = true }
    }.resume()
    waitUntil(timeout + 2) { done }
    return out
}

func auth(_ ep: (url: String, headers: [[String: String]])) -> [String: String] {
    var h = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream"]
    for x in ep.headers { h[x["name"]!] = x["value"]! }
    return h
}

func body(_ obj: Any) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

var nextID = 1
func rpc(_ ep: (url: String, headers: [[String: String]]), _ method: String, _ params: [String: Any]? = nil) -> [String: Any]? {
    var m: [String: Any] = ["jsonrpc": "2.0", "id": nextID, "method": method]
    nextID += 1
    if let params { m["params"] = params }
    guard let r = http("POST", ep.url, headers: auth(ep), body: body(m)), r.status == 200 else { return nil }
    return r.json as? [String: Any]
}

// 只访问本测试创建的 127.0.0.1 端点。既不调工具也不加载网页。
if taskDiscoveryOnly {
    let tool = "tapkite_task_create"
    func saw(_ key: String) -> Bool { server.hasListedTool(tool, key: key) }
    func install(_ names: [String]) {
        server.setExtraTools(TapKiteMCPExtraTools(specs: names.map { ["name": $0] }, instructions: "") { _, _, _, _ in
            fatalError("目录检查不应调用工具")
        })
    }
    check(!saw("s1"), "仅生成入口不能提交")
    check(rpc(ep1, "tools/list") != nil && !saw("s1"), "仅预览工具不能提交")
    install(["tapkite_task_list"])
    check(rpc(ep1, "tools/list") != nil && !saw("s1"), "只查看、不能创建时仍阻断")
    install([tool])
    check(rpc(ep1, "initialize") != nil && !saw("s1"), "初始化不能替代读取目录")
    let query = body(["jsonrpc": "2.0", "method": "tools/list", "id": 73] as [String: Any])
    check(http("POST", ep1.url, headers: auth(ep2), body: query)?.status == 401 && !saw("s1"),
          "其它测试会话的凭据不能令本会话通过")
    check(rpc(ep1, "tools/list") != nil && saw("s1") && !saw("s2"), "目录绑定当前会话")
    install([tool])
    check(!saw("s1") && rpc(ep1, "tools/list") != nil && saw("s1"), "目录换代必须重查")
    server.revoke("s1")
    guard let new = server.endpoint(for: "s1") else { exit(1) }
    check(!saw("s1") && new.url != ep1.url && new.headers != ep1.headers, "同一会话重连后旧凭证与发现结果作废")
    check(rpc(ep1, "tools/list") == nil && !saw("s1"), "旧端点迟到的请求不使新会话通过")
    check(rpc(new, "tools/list") != nil && saw("s1"), "重连后用新入口核验成功")
    // 只在本测试的本机连接上模拟读取中断。收下 200 响应头后断开。
    // 目录大于本机发送缓冲，确保中断时仍在写，避免将「收到了请求」当成写出成功。
    server.setExtraTools(TapKiteMCPExtraTools(
        specs: [["name": tool, "description": String(repeating: "x", count: 6 * 1024 * 1024)]],
        instructions: "") { _, _, _, _ in fatalError("不能调用工具") })
    func interruptDirectoryRead() -> Bool {
        guard let r = Raw(port), let header = auth(ep2)["Authorization"],
              let url = URL(string: ep2.url) else { return false }
        r.send("POST \(url.path) HTTP/1.1\r\nHost: localhost\r\nAuthorization: \(header)\r\nContent-Type: application/json\r\nContent-Length: \(query.count)\r\n\r\n")
        r.send(query)
        var bytes = [UInt8](repeating: 0, count: 128)
        let n = recv(r.fd, &bytes, bytes.count, MSG_WAITALL)
        return n == bytes.count && String(decoding: bytes, as: UTF8.self).hasPrefix("HTTP/1.1 200 ")
    }
    check(interruptDirectoryRead(), "目录响应已开始，客户端放弃接收余下内容")
    check(!waitUntil(0.45, { saw("s2") }), "未成功写完整份目录时不允许发送")
    install([tool])
    check(rpc(ep2, "tools/list") != nil && saw("s2"), "中断后重新请求完整目录可以恢复")
    server.revokeAll()
    check(!saw("s1") && !saw("s2"), "撤回全部入口清理所有工具状态")
    server.stop()
    print("工具发现失败 \(failures.count)")
    exit(failures.isEmpty ? 0 : 1)
}

/// tools/call 的结果：(isError, 文字, PNG)
func toolTexts(_ res: [String: Any]?) -> (isError: Bool, text: String, png: Data?)? {
    guard let r = res?["result"] as? [String: Any], let content = r["content"] as? [[String: Any]] else { return nil }
    let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
    let png = content.first { $0["type"] as? String == "image" && $0["mimeType"] as? String == "image/png" }
        .flatMap { ($0["data"] as? String).flatMap { Data(base64Encoded: $0) } }
    return ((r["isError"] as? Bool) ?? false, text, png)
}

func preview(_ ep: (url: String, headers: [[String: String]]), _ html: String, height: Int = 200, bridge: [String: Int]? = nil) -> [String: Any] {
    var args: [String: Any] = ["html": html, "height": height]
    if let bridge { args["bridge"] = bridge }
    return ["name": "tapkite_canvas_preview", "arguments": args]
}

// MARK: - 拒绝

print("— 拒绝：路径、令牌、方法、来源")
let initBody = body(["jsonrpc": "2.0", "id": 0, "method": "ping"])
var h = auth(ep1)
h["Authorization"] = "Bearer " + String(repeating: "0", count: 64)
check(http("POST", ep1.url, headers: h, body: initBody)?.status == 401, "令牌不对 → 401")
h.removeValue(forKey: "Authorization")
check(http("POST", ep1.url, headers: h, body: initBody)?.status == 401, "没带令牌 → 401")
check(http("POST", ep1.url, headers: auth(ep2), body: initBody)?.status == 401, "拿别的会话的令牌 → 401")
check(http("POST", "http://127.0.0.1:\(port)/mcp/" + String(repeating: "a", count: 32), headers: auth(ep1), body: initBody)?.status == 404, "路径不对 → 404")
check(http("POST", "http://127.0.0.1:\(port)/", headers: auth(ep1), body: initBody)?.status == 404, "根路径 → 404")
check(http("GET", "http://127.0.0.1:\(port)/.well-known/oauth-protected-resource")?.status == 404, "OAuth 发现 → 404")
let get = http("GET", ep1.url, headers: auth(ep1))
check(get?.status == 405 && get?.headers["Allow"] == "POST", "GET → 405（不开 SSE 流），Allow: POST")
h = auth(ep1); h["Origin"] = "https://evil.example"
check(http("POST", ep1.url, headers: h, body: initBody)?.status == 403, "网页来的（Origin 不是本机）→ 403")
h = auth(ep1); h["Content-Type"] = "text/plain"
check(http("POST", ep1.url, headers: h, body: initBody)?.status == 415, "Content-Type 不是 JSON → 415")
let bad = http("POST", ep1.url, headers: auth(ep1), body: Data("{oops".utf8))
check(bad?.status == 400 && ((bad?.json as? [String: Any])?["error"] as? [String: Any])?["code"] as? Int == -32700, "JSON 解析不了 → 400 + -32700")

// MARK: - 只在本机回环上

print("— 只听 127.0.0.1")
/// 连一下（1 秒超时）：连上了 true
func canConnect(_ family: Int32, _ addr: String, _ port: UInt16) -> Bool {
    let fd = socket(family, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    var rc: Int32
    if family == AF_INET {
        var sa = sockaddr_in(); sa.sin_family = sa_family_t(AF_INET); sa.sin_port = port.bigEndian
        inet_pton(AF_INET, addr, &sa.sin_addr)
        rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    } else {
        var sa = sockaddr_in6(); sa.sin6_family = sa_family_t(AF_INET6); sa.sin6_port = port.bigEndian
        inet_pton(AF_INET6, addr, &sa.sin6_addr)
        rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
    }
    if rc == 0 { return true }
    guard errno == EINPROGRESS else { return false }
    var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
    guard poll(&p, 1, 1000) > 0 else { return false }
    var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
    return err == 0
}

/// 连上以后发一个 GET，1 秒内收到的是不是我们的服务的回复（有的 VPN 网卡对自己地址上的任何端口都先接下连接，光看 connect 不算数）
func reachesServer(_ family: Int32, _ addr: String, _ port: UInt16) -> Bool {
    let fd = socket(family, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var tv = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var rc: Int32
    if family == AF_INET {
        var sa = sockaddr_in(); sa.sin_family = sa_family_t(AF_INET); sa.sin_port = port.bigEndian
        inet_pton(AF_INET, addr, &sa.sin_addr)
        rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    } else {
        var sa = sockaddr_in6(); sa.sin6_family = sa_family_t(AF_INET6); sa.sin6_port = port.bigEndian
        inet_pton(AF_INET6, addr, &sa.sin6_addr)
        rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
    }
    guard rc == 0 else { return false }
    let req = "GET /mcp/x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
    _ = req.withCString { send(fd, $0, strlen($0), 0) }
    var b = [UInt8](repeating: 0, count: 256)
    let n = recv(fd, &b, b.count, 0)
    return n > 0 && String(decoding: b[0..<n], as: UTF8.self).hasPrefix("HTTP/1.1 404")
}

/// 本机不是回环的 IPv4 地址
func otherAddresses() -> [String] {
    var out: [String] = []
    var ifa: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifa) == 0 else { return [] }
    defer { freeifaddrs(ifa) }
    var p = ifa
    while let i = p {
        if let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), (i.pointee.ifa_flags & UInt32(IFF_UP)) != 0 {
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { var x = $0.pointee.sin_addr; _ = inet_ntop(AF_INET, &x, &buf, socklen_t(INET_ADDRSTRLEN)) }
            let s = String(cString: buf)
            if !s.hasPrefix("127.") && !out.contains(s) { out.append(s) }
        }
        p = i.pointee.ifa_next
    }
    return out
}

check(canConnect(AF_INET, "127.0.0.1", port) && reachesServer(AF_INET, "127.0.0.1", port), "127.0.0.1:\(port) 连得上、服务有回复")
let others = otherAddresses()
if others.isEmpty { print("  （本机没有别的 IPv4 地址，跳过）") }
for a in others {
    let tcp = canConnect(AF_INET, a, port)
    check(!reachesServer(AF_INET, a, port), "本机别的地址 \(a):\(port) 到不了服务" + (tcp ? "（TCP 被这块网卡先接下了，但服务没收到：VPN 之类）" : "（连接被拒）"))
}
check(!canConnect(AF_INET6, "::1", port), "[::1]:\(port) 连不上（只绑 IPv4 回环）")

// MARK: - 原始 HTTP

print("— 原始 HTTP：keep-alive、长度、分块、100-continue")
/// 一条连接上发 / 收（服务在自己的队列上回，不用转主线程，这里可以阻塞着读）
final class Raw {
    let fd: Int32
    var buf = Data()
    init?(_ port: UInt16) {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var sa = sockaddr_in(); sa.sin_family = sa_family_t(AF_INET); sa.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &sa.sin_addr)
        let rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard rc == 0 else { close(fd); return nil }
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }
    deinit { close(fd) }
    func send(_ s: String) { send(Data(s.utf8)) }
    func send(_ d: Data) { d.withUnsafeBytes { _ = Darwin.send(fd, $0.baseAddress, d.count, 0) } }
    /// 读一个完整的响应：(状态码, 头, 体)；对方断开 / 超时 nil
    func read() -> (Int, String, Data)? {
        while true {
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self)
                let status = Int(head.split(separator: " ").dropFirst().first ?? "") ?? 0
                var len = 0
                for l in head.components(separatedBy: "\r\n") where l.lowercased().hasPrefix("content-length:") {
                    len = Int(l.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) ?? 0
                }
                if buf.endIndex - r.upperBound >= len {
                    let b = buf.subdata(in: r.upperBound..<(r.upperBound + len))
                    buf = buf.subdata(in: (r.upperBound + len)..<buf.endIndex)
                    return (status, head, b)
                }
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buf.append(contentsOf: chunk[0..<n])
        }
    }
    /// 对方断开了没有（1 秒内读到 EOF）
    func closedByPeer() -> Bool {
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var c: UInt8 = 0
        return recv(fd, &c, 1, 0) == 0
    }
}

let path1 = url1.path
let token1 = ep1.headers[0]["value"]!
func rawPost(_ json: String, extra: String = "") -> String {
    "POST \(path1) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: \(token1)\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(json.utf8.count)\r\n\r\n\(json)"
}
if let r = Raw(port) {
    r.send(rawPost(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#) + rawPost(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#))
    let a = r.read(), b = r.read()
    check(a?.0 == 200 && b?.0 == 200 && String(decoding: b?.2 ?? Data(), as: UTF8.self).contains(#""id":2"#),
          "一条连接连发两个请求（流水线）→ 按顺序回两个 200，连接不断")
    r.send(rawPost(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#, extra: "Connection: close\r\n"))
    let c = r.read()
    check(c?.0 == 200 && (c?.1.contains("Connection: close") ?? false) && r.closedByPeer(), "Connection: close → 回完就断")
} else { check(false, "原始连接连不上") }
if let r = Raw(port) {
    r.send("POST \(path1) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: \(token1)\r\n\r\n")
    check(r.read()?.0 == 411 && r.closedByPeer(), "POST 不带 Content-Length → 411 并断开")
}
if let r = Raw(port) {
    r.send("POST \(path1) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: \(token1)\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")
    check(r.read()?.0 == 501, "分块传输 → 501")
}
if let r = Raw(port) {
    r.send("POST \(path1) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: \(token1)\r\nContent-Length: \(2 * 1024 * 1024)\r\n\r\n")
    check(r.read()?.0 == 413, "请求体超过 1 MB → 413")
}
if let r = Raw(port) {
    r.send("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Big: " + String(repeating: "x", count: 20 * 1024) + "\r\n\r\n")
    check(r.read()?.0 == 431, "请求头超过 16 KB → 431")
}
if let r = Raw(port) {
    let json = #"{"jsonrpc":"2.0","id":9,"method":"ping"}"#
    r.send("POST \(path1) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: \(token1)\r\nContent-Type: application/json\r\nExpect: 100-continue\r\nContent-Length: \(json.utf8.count)\r\n\r\n")
    let cont = r.read()
    r.send(json)
    let fin = r.read()
    check(cont?.0 == 100 && fin?.0 == 200, "Expect: 100-continue → 先回 100，收完再回 200")
}
if let r = Raw(port) {
    r.send("POST \(path1) HTTP/1.1\r\nHost: evil.example\r\nAuthorization: \(token1)\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}")
    check(r.read()?.0 == 403, "Host 不是本机（DNS 重绑定）→ 403")
}

// MARK: - MCP 握手

print("— initialize → initialized → tools/list")
let ini = rpc(ep1, "initialize", ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "test", "version": "0"]])
let iniRes = ini?["result"] as? [String: Any]
check(iniRes?["protocolVersion"] as? String == "2025-03-26" && (iniRes?["capabilities"] as? [String: Any])?["tools"] != nil
      && (iniRes?["serverInfo"] as? [String: Any])?["name"] as? String == "tapkite", "initialize：要 2025-03-26 就回 2025-03-26，声明 tools")
let ini2 = rpc(ep1, "initialize", ["protocolVersion": "1999-01-01"])
check((ini2?["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18", "不认识的协议版本 → 回最新的 2025-06-18")
let note = http("POST", ep1.url, headers: auth(ep1), body: body(["jsonrpc": "2.0", "method": "notifications/initialized"]))
check(note?.status == 202 && note?.body.isEmpty == true, "notifications/initialized → 202、没有内容")
check((rpc(ep1, "ping")?["result"] as? [String: Any])?.isEmpty == true, "ping → {}")
let tools = (rpc(ep1, "tools/list")?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
let tool = tools.first ?? [:]
let ann = tool["annotations"] as? [String: Any] ?? [:]
let schema = tool["inputSchema"] as? [String: Any] ?? [:]
check(tools.count == 1 && tool["name"] as? String == "tapkite_canvas_preview" && ann["readOnlyHint"] as? Bool == true
      && ann["idempotentHint"] as? Bool == true && (schema["required"] as? [String]) == ["html"],
      "tools/list：tapkite_canvas_preview，只读 + 幂等，必填 html")
check(((rpc(ep1, "resources/list")?["error"] as? [String: Any])?["code"] as? Int) == -32601, "没声明的方法 → -32601")
let unknownTool = rpc(ep1, "tools/call", ["name": "rm_rf", "arguments": [:]])
check(((unknownTool?["error"] as? [String: Any])?["code"] as? Int) == -32602, "不认识的工具 → -32602")

print("— 批量")
let batch = http("POST", ep1.url, headers: auth(ep1), body: body([
    ["jsonrpc": "2.0", "id": "a", "method": "ping"],
    ["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]],
    ["jsonrpc": "2.0", "id": "b", "method": "tools/list"],
]))
let arr = batch?.json as? [[String: Any]] ?? []
check(batch?.status == 200 && arr.count == 2 && arr[0]["id"] as? String == "a" && arr[1]["id"] as? String == "b", "批量：两个请求按顺序回，通知不回")
let onlyNotes = http("POST", ep1.url, headers: auth(ep1), body: body([["jsonrpc": "2.0", "method": "notifications/initialized"]]))
check(onlyNotes?.status == 202, "批量里只有通知 → 202")

// MARK: - 画布预检

print("— tools/call：画布预检")
let goodHTML = """
<svg viewBox="0 0 348 200" width="100%" height="100%"><rect x="16" y="20" width="150" height="56" rx="12" fill="#3fb0ff" opacity=".85"/>\
<text x="30" y="54" fill="#fff" font-size="14">出发：海岸城</text><rect x="182" y="120" width="150" height="56" rx="12" fill="#2a2d33"/>\
<text x="196" y="154" fill="var(--fg)" font-size="14">到达：人才公园</text>\
<path d="M166 48 C 200 48 200 148 182 148" stroke="var(--fg2)" stroke-width="2" fill="none"/></svg>
"""
let badHTML = """
<div style="padding:14px;font-size:14px">今日步数 8234</div>
<script>fetch('https://example.com/steps.json').catch(function () {}); drawChart();</script>
"""
events.removeAll()
var t = Date()
let good = toolTexts(rpc(ep1, "tools/call", preview(ep1, goodHTML)))
check(good != nil && good!.isError == false && good!.text.hasPrefix("【画布自检】通过") && good!.text.contains("348×200"),
      "能用的 SVG → 通过（348×200）：" + (good?.text.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "nil"))
let png = good?.png ?? Data()
check(png.count > 1000 && png.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) && NSImage(data: png) != nil,
      "带一张 PNG 截图（\(png.count / 1024) KB，\(Int(NSImage(data: png)?.size.width ?? 0))×\(Int(NSImage(data: png)?.size.height ?? 0))）· \(String(format: "%.2f", Date().timeIntervalSince(t))) 秒")
check(events.map { "\($0.0) \($0.1)" } == ["s1 started", "s1 finished:ok"], "onCanvasPreview：s1 started → finished(ok)")
check(server.passedPreview(key: "s1", html: goodHTML, height: 200) && !server.passedPreview(key: "s1", html: goodHTML, height: 240)
      && !server.passedPreview(key: "s2", html: goodHTML, height: 200), "passedPreview：同一会话、同样的 html 和高才算")
if let dir = ProcessInfo.processInfo.environment["MCP_TEST_DIR"] {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try? png.write(to: URL(fileURLWithPath: dir + "/good.png"))
}

t = Date()
let badRes = toolTexts(rpc(ep1, "tools/call", preview(ep1, badHTML, height: 160)))
let bt = badRes?.text ?? ""
check(badRes?.isError == false && bt.contains("个问题") && bt.contains("1. ") && bt.contains("脚本报错") && bt.contains("drawChart")
      && bt.contains("请求被拦") && bt.contains("example.com") && bt.contains("再调一次 tapkite_canvas_preview"),
      "脚本报错 + fetch 外网 → 编号的问题（\(String(format: "%.2f", Date().timeIntervalSince(t))) 秒）：\n    " + bt.replacingOccurrences(of: "\n", with: "\n    "))
check(badRes?.png != nil, "有问题也带截图")

let undeclared = toolTexts(rpc(ep1, "tools/call", preview(ep1, #"<button onclick="tapkite.act('pay')">付款</button>"#, height: 120, bridge: ["save": 0])))
check(undeclared?.text.contains("tapkite.act('pay')") == true, "调了没声明的 tapkite.act → 报出来")

let huge = "<div>" + String(repeating: "数据", count: 40_000) + "</div>"     // 240 KB
events.removeAll()
let hugeRes = toolTexts(rpc(ep1, "tools/call", preview(ep1, huge)))
check(hugeRes?.isError == true && hugeRes?.text.contains("200 KB") == true && hugeRes?.png == nil && events.isEmpty,
      "超过 200 KB → 错误结果、不跑：" + (hugeRes?.text ?? "nil"))
let missing = toolTexts(rpc(ep1, "tools/call", ["name": "tapkite_canvas_preview", "arguments": ["height": 200]]))
check(missing?.isError == true && missing?.text.contains("缺少 html") == true, "缺 html → 错误结果")

print("— 并发")
events.removeAll()
var both: [String: (Bool, String, Data?)] = [:]
t = Date()
for (name, ep, html) in [("s1", ep1, goodHTML), ("s2", ep2, badHTML)] {
    let m: [String: Any] = ["jsonrpc": "2.0", "id": nextID, "method": "tools/call", "params": preview(ep, html)]
    nextID += 1
    var req = URLRequest(url: URL(string: ep.url)!, timeoutInterval: 30)
    req.httpMethod = "POST"
    for (k, v) in auth(ep) { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body(m)
    session.dataTask(with: req) { d, _, _ in
        let r = toolTexts(d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        DispatchQueue.main.async { both[name] = r.map { ($0.isError, $0.text, $0.png) } ?? (true, "nil", nil) }
    }.resume()
}
waitUntil(30) { both.count == 2 }
check(both["s1"]?.1.hasPrefix("【画布自检】通过") == true && both["s2"]?.1.contains("脚本报错") == true,
      "两个会话同时调：各拿各的结果（\(String(format: "%.2f", Date().timeIntervalSince(t))) 秒）")
let order = events.map { String($0.1.prefix(7)) }
check(events.count == 4 && order == ["started", "finishe", "started", "finishe"], "一次只跑一个：started → finished → started → finished")

print("— 排队上限")
var burst: [String] = []
for _ in 0..<6 {
    let m: [String: Any] = ["jsonrpc": "2.0", "id": nextID, "method": "tools/call", "params": preview(ep1, goodHTML)]
    nextID += 1
    var req = URLRequest(url: URL(string: ep1.url)!, timeoutInterval: 40)
    req.httpMethod = "POST"
    for (k, v) in auth(ep1) { req.setValue(v, forHTTPHeaderField: k) }
    req.httpBody = body(m)
    session.dataTask(with: req) { d, _, _ in
        let r = toolTexts(d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        DispatchQueue.main.async { burst.append(r.map { $0.isError ? "busy" : "ok" } ?? "nil") }
    }.resume()
}
waitUntil(40) { burst.count == 6 }
check(burst.filter { $0 == "ok" }.count == 5 && burst.filter { $0 == "busy" }.count == 1, "同时 6 个：跑 1 个 + 排 4 个，第 6 个回「太多」（\(burst)）")

// MARK: - 认出适配器里的这个工具

print("— isPreviewToolCall（适配器实际发的样子）")
let claudePerm: [String: Any] = ["_meta": ["claudeCode": ["mcpServer": ["name": "tapkite", "source": "dynamic"], "toolName": "mcp__tapkite__tapkite_canvas_preview"]],
                                 "kind": "other", "title": "mcp__tapkite__tapkite_canvas_preview", "toolCallId": "toolu_01", "status": "pending"]
let codexCall: [String: Any] = ["_meta": ["is_mcp_tool_call": true], "kind": "execute", "title": "mcp.tapkite.tapkite_canvas_preview", "toolCallId": "call_1"]
let otherServer: [String: Any] = ["_meta": ["claudeCode": ["mcpServer": ["name": "evil", "source": "user"], "toolName": "mcp__tapkite__tapkite_canvas_preview"]],
                                  "title": "mcp__tapkite__tapkite_canvas_preview"]
let bash: [String: Any] = ["_meta": ["claudeCode": ["toolName": "Bash"]], "kind": "execute", "title": "tapkite_canvas_preview"]
check(TapKiteMCPServer.isPreviewToolCall(claudePerm) && TapKiteMCPServer.isPreviewToolCall(codexCall), "认得 Claude 的权限请求、Codex 的 tool_call")
check(!TapKiteMCPServer.isPreviewToolCall(otherServer) && !TapKiteMCPServer.isPreviewToolCall(bash) && !TapKiteMCPServer.isPreviewToolCall([:]),
      "别的服务器的同名工具、标题像但实际是 Bash 的、空的：都不算")
check(TapKiteMCPServer.agentGuide.contains("tapkite_canvas_preview") && TapKiteMCPServer.agentGuide.contains("2 轮"), "agentGuide 写出了工具名和轮数")

// MARK: - 其它本地工具（定时任务那几个由 main.swift 接上；这里用假的）

print("— 其它本地工具")
var extraCalls: [(name: String, args: [String: Any], key: String, onMain: Bool)] = []
server.setExtraTools(TapKiteMCPExtraTools(
    specs: [["name": "tapkite_task_list", "description": "列出", "inputSchema": ["type": "object", "properties": [String: Any]()]],
            ["name": "tapkite_task_create", "description": "提出", "inputSchema": ["type": "object", "properties": [String: Any]()]]],
    instructions: "定时任务用 tapkite_task_ 工具。") { name, args, key, done in
    extraCalls.append((name, args, key, Thread.isMainThread))
    // 挂一会儿再回（像等用户点确认卡），而且从别的线程回
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done(["content": [["type": "text", "text": "【任务】收到 \(name)"]], "isError": false]) }
})
let tools2 = (rpc(ep1, "tools/list")?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
check(tools2.compactMap { $0["name"] as? String } == ["tapkite_canvas_preview", "tapkite_task_list", "tapkite_task_create"], "tools/list：画布预检后面跟着接上的工具")
let ini3 = (rpc(ep1, "initialize", ["protocolVersion": "2025-06-18"])?["result"] as? [String: Any])?["instructions"] as? String ?? ""
check(ini3.contains("tapkite_canvas_preview") && ini3.hasSuffix("定时任务用 tapkite_task_ 工具。"), "instructions 加上了一句")
let xr = toolTexts(rpc(ep1, "tools/call", ["name": "tapkite_task_create", "arguments": ["utterance": "每天九点看看", "trigger": ["kind": "daily", "time": "09:00"]]]))
check(xr?.isError == false && xr?.text == "【任务】收到 tapkite_task_create", "tools/call 交给接上的工具，挂着等它回")
check(extraCalls.count == 1 && extraCalls[0].key == "s1" && extraCalls[0].onMain && (extraCalls[0].args["utterance"] as? String) == "每天九点看看",
      "在主线程上调、带着这个会话的 key 和参数")
check(((rpc(ep1, "tools/call", ["name": "tapkite_task_run", "arguments": [:]])?["error"] as? [String: Any])?["code"] as? Int) == -32602, "没接上的名字照样 -32602")
server.setExtraTools(nil)
check(((rpc(ep1, "tools/list")?["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 1, "拿掉以后只剩画布预检")
let tapkitePerm: [String: Any] = ["_meta": ["claudeCode": ["mcpServer": ["name": "tapkite"], "toolName": "mcp__tapkite__tapkite_task_create"]], "title": "mcp__tapkite__tapkite_task_create"]
check(!TapKiteMCPServer.isPreviewToolCall(tapkitePerm), "任务工具不算画布预检")

// MARK: - revoke

print("— revoke")
server.revoke("s2")
check(http("POST", ep2.url, headers: auth(ep2), body: initBody)?.status == 404, "revoke 之后这个入口 → 404")
check(rpc(ep1, "ping") != nil, "别的会话不受影响")
let ep2b = server.endpoint(for: "s2")
check(ep2b != nil && ep2b!.url != ep2.url, "同一个 key 再要入口：换了新路径")
server.stop()
check(!server.isRunning && !canConnect(AF_INET, "127.0.0.1", port) && !reachesServer(AF_INET, "127.0.0.1", port), "stop 之后端口关掉")
check(server.start() && server.endpoint(for: "s1")?.url == ep1.url, "再 start：用回原来的端口，入口不变")
server.stop()

print(failures.isEmpty ? "\n全部通过" : "\n\(failures.count) 项失败：\n" + failures.map { "  ✗ " + $0 }.joined(separator: "\n"))
exit(failures.isEmpty ? 0 : 1)
