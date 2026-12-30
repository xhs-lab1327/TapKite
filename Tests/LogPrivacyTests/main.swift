
// 和实际的 Sources/ACP*.swift 拼成同一个文件编译。只给管道入口喂合成数据，不连接适配器或读取账号。
enum AIAgentSelector { static let effective = RewriteAgent.codex }

func check(_ ok: Bool, _ reason: String) {
    if !ok { print("FAIL \(reason)"); exit(1) }
}

extension ACPAgentConnection {
    static func checkPrivacy() {
        let conn = ACPAgentConnection(agent: .codex, queue: DispatchQueue(label: "test")) { _ in }
        func send(_ text: String, stamp: UInt64? = Log.historyGeneration) {
            conn.ingestStderr(Data(text.utf8), gen: 0, stamp: stamp)
        }
        func exitMessage() -> String? {
            var message: String?
            conn.readyWaiters.append((false, { if case .failure(let e) = $0 { message = e.localizedDescription } }))
            conn.handleExit(gen: 0, exit: ACPProcessExit(code: 1, signaled: false, pgid: 0))
            return message
        }
        let before = Log.historyGeneration
        send("OLD_ERROR\nHIDDEN_PREFIX")
        Settings.shared.keepHistory = false
        Settings.shared.keepHistory = true
        check(exitMessage()?.contains("OLD_ERROR") == false, "旧 stderr 不进入复开后的错误和重试")
        send("HIDDEN_SUFFIX\n")
        send("HIDDEN_DELAYED\n", stamp: before)
        Settings.shared.keepHistory = false
        let off = Log.historyGeneration
        send("HIDDEN_PROVIDER\nHIDDEN_PART")
        check(conn.stderrBuffer.isEmpty && conn.stderrTail.isEmpty, "关闭时丢弃适配器输出")
        Settings.shared.keepHistory = true
        send("HIDDEN_MORE", stamp: off)
        send("HIDDEN_CONTINUATION")
        send("HIDDEN_END\nVISIBLE_")
        send("ERROR\n")
        check(conn.stderrTail == ["VISIBLE_ERROR"], "只拼接同一保存周期的 stderr")
        check(exitMessage()?.contains("VISIBLE_ERROR") == true, "恢复普通错误提示")
        Log.drain()
        conn.ingest(Data("HIDDEN_MALFORMED".utf8), gen: 0)
        Settings.shared.keepHistory = false
        conn.ingest(Data("_JSON".utf8), gen: 0)
        Settings.shared.keepHistory = true
        conn.ingest(Data("\n".utf8), gen: 0)
    }
}

let env = ProcessInfo.processInfo.environment
let home = FileManager.default.homeDirectoryForCurrentUser
check(home.path == env["HOME"] && home.path == env["CFFIXED_USER_HOME"]
      && home.path.contains("/build/native14/history33/logs."), "独立 HOME")
let logDirectory = home.appendingPathComponent("Library/Logs/TapKite")
Log.toFile = true
if CommandLine.arguments.contains("--off") {
    check(!Settings.shared.keepHistory, "已有关闭偏好")
    Log.info("HIDDEN_AT_START")
    Log.diag("HIDDEN_DIAG_AT_START")
    Log.drain()
    check(!FileManager.default.fileExists(atPath: logDirectory.path), "启动时已关闭，无日志目录")
    print("PASS 启动时已关闭")
    exit(0)
}

Log.info("VISIBLE_INITIAL_APP")
Log.diag("VISIBLE_INITIAL_DIAG")
Log.drain()
check(Settings.shared.keepHistory, "首次启动默认开启")
Log.pause()
Log.info("QUEUED_APP")
Log.diag("QUEUED_DIAG")
Settings.shared.keepHistory = false
DispatchQueue.concurrentPerform(iterations: 16) { index in
    Log.info("听写 HIDDEN_VOICE_\(index)\nAI HIDDEN_COMMAND")
    Log.diag("报错重试 HIDDEN_RPC_\(index)\nHIDDEN_STACK")
}
Log.toFile = false
Log.info("HIDDEN_TERMINAL")
Log.toFile = true
Settings.shared.keepHistory = true
Log.resume()
Log.drain()
ACPAgentConnection.checkPrivacy()
Log.info("VISIBLE_RESUMED_APP")
Log.diag("VISIBLE_RESUMED_DIAG")
Log.drain()
let app = try String(contentsOf: Log.appLog, encoding: .utf8)
let diag = try String(contentsOf: Log.diagLog, encoding: .utf8)
check(app.contains("VISIBLE_INITIAL_APP") && app.contains("VISIBLE_RESUMED_APP"), "保留旧 app.log 并能继续写入")
check(diag.contains("VISIBLE_INITIAL_DIAG") && diag.contains("VISIBLE_RESUMED_DIAG"), "保留旧 diagnostics.log 并能继续写入")
check(diag.contains("VISIBLE_ERROR") && !app.contains("OLD_ERROR"), "适配器错误不会跨开关回放")
check(!(app + diag).contains("QUEUED_") && !(app + diag).contains("HIDDEN_"), "关闭与过期日志均未落盘")
print("PASS 日志文件、异步队列、适配器分段输出与退出提示")
