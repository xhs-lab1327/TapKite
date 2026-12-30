// ACPConnection.swift — 和一个适配器进程的连接：启动、读写、退出和自动重启，在上面建会话、配置会话、关会话
import Foundation

// MARK: - 单个适配器进程 + JSON-RPC 连接（只在 q 上使用）

final class ACPAgentConnection {
    enum Phase { case idle, preparing, installing, starting, ready, failed }

    let agent: RewriteAgent
    let profile: ACPProfile
    let practice: Bool
    private let q: DispatchQueue
    private let onStatus: (String) -> Void
    private(set) var phase: Phase = .idle

    // 进程
    private var process: Process?
    private var launchedCLI: ACPRuntimeInfo?
    var activeCLI: ACPRuntimeInfo? { process?.isRunning == true ? launchedCLI : nil }
    /// 启动时那个命令行文件真正在哪（跟着符号链接走到头）。Homebrew 升级时把旧版本的目录整个删掉、链接指到新目录，
    /// 还在跑的是旧程序，它去自己旁边找辅助程序（Codex 的 codex-code-mode-host）时目录已经没了。适配器自带的不记
    private var launchedCLIFile: String?
    /// 这一次进程结束是 TapKite 自己换的
    private var recycling = false
    /// 各个会话手上有没有事（AgentSession.attach 登记）
    var sessionBusy: [String: () -> Bool] = [:]
    private var stdinHandle: FileHandle?
    private var generation = 0
    private var stopping = false
    private var launchedAt: Date?
    private var stdoutLines = ACPLineBuffer()
    private var stderrBuffer = Data()
    private var stderrTail: [String] = []
    private var stderrGeneration: UInt64?
    private var skipStderrContinuation = false
    private var restartAttempts = 0
    private var restartItem: DispatchWorkItem?
    private var wantsRunning = false

    // JSON-RPC
    private var nextId = 1
    private var pending: [Int: (deletion: Bool, reply: (Result<Any, ACPRewriteError>) -> Void)] = [:]
    private var pendingTimers: [Int: DispatchWorkItem] = [:]
    var sessionUpdateHandlers: [String: ([String: Any]) -> Void] = [:]

    // 协议信息
    private var agentCaps: [String: Any] = [:]
    /// initialize 返回的顶层 _meta.steering.supported：能不能往正在跑的一轮里插话（_session/steering）
    private var steering = false
    private var authMissing = false
    private var readyLabel = ""
    private var busy = false

    // 等待就绪的回调
    private var readyWaiters: [(waitForInstall: Bool, done: (Result<Void, ACPRewriteError>) -> Void)] = []

    private lazy var spares = ACPSpareSession(queue: q, conn: self)
    // 进行中的 session/delete、session/close 数量（退出前等它们完成）
    private var pendingDisposals = 0
    private var stopWaiter: (() -> Void)?
    /// 进程崩溃时留下的 Codex 线程（备用的 + 进行中的），重启后补归档，免得留在 Codex 的会话列表里
    private var orphanSessions: [String] = []

    // 完整能力 Agent 会话：按 sessionId 路由权限请求；进程退出时通知各会话
    var permissionHandlers: [String: (_ requestId: Any, _ params: [String: Any]) -> Void] = [:]
    /// nil = TapKite 自己停掉的（退出 App 时）
    var sessionExitHandlers: [String: (ACPProcessExit?) -> Void] = [:]
    /// 上次进程退出的情况（会话的 session/prompt 先于退出通知收到「进程已退出」时，凭它写原因）；TapKite 自己停掉时清空
    private(set) var lastExit: ACPProcessExit?
    /// 要留着的会话（TapKite 的对话记录里记着它的 id，重启后还要接回来）：用完只关掉、不删
    var keptSessions: Set<String> = []

    init(agent: RewriteAgent, profile: ACPProfile = .rewrite, practice: Bool = false, queue: DispatchQueue, onStatus: @escaping (String) -> Void) {
        self.practice = practice
        self.agent = agent; self.profile = profile; self.q = queue; self.onStatus = onStatus
    }

    private var name: String { agent.displayName + (profile == .unattended ? "（后台）" : profile == .agent ? "（Agent）" : "") }

    /// 进程起着（或正在起）
    var isRunning: Bool { process != nil || phase == .preparing || phase == .installing || phase == .starting }

    // MARK: 就绪

    func ensureReady(waitForInstall: Bool, allowInstall: Bool = true, _ done: @escaping (Result<Void, ACPRewriteError>) -> Void) {
        wantsRunning = true
        switch phase {
        case .ready:
            // 命令行升级过了、这会儿没事：先换一条新的，起好了再回调
            if recycleIfReplaced() { readyWaiters.append((waitForInstall, done)); return }
            done(.success(()))
        case .installing:
            if waitForInstall { readyWaiters.append((true, done)) }
            else { done(.failure(.adapterInstalling(agent))) }
        case .preparing, .starting:
            readyWaiters.append((waitForInstall, done))
        case .idle, .failed:
            readyWaiters.append((waitForInstall, done))
            start(allowInstall: allowInstall)
        }
    }

    /// 启动时用的命令行文件已经不在了（升级换掉了），而这条连接这会儿没事做：结束旧进程，handleExit 里接着起一条新的。
    /// 只在要用这条连接的时候看（ensureReady）：有一轮在跑、在等用户确认、后台命令没跑完、开着的会话接不回来，都不换，下次再看。
    /// 返回 true = 正在换
    private func recycleIfReplaced() -> Bool {
        guard let file = launchedCLIFile, let p = process, p.isRunning, !stopping, !practice, !recycling,
              !FileManager.default.fileExists(atPath: file) else { return false }
        guard pending.isEmpty, !busy, !spares.creating, pendingDisposals == 0,
              !sessionExitHandlers.keys.contains(where: { sessionBusy[$0]?() == true }) else { return false }
        let canResume = resumeMethod != nil && (agent != .claude || Settings.shared.keepHistory)
        guard sessionExitHandlers.isEmpty || canResume else { return false }
        Log.info("[ACP] \(name) 启动时用的命令行已经被换掉（\(file) 不在了，多半是升级了）：这会儿空闲，换一条新的连接"
                 + (sessionExitHandlers.isEmpty ? "" : "；开着的 \(sessionExitHandlers.count) 个会话下次说话时接回"))
        recycling = true
        terminateProcess()
        return true
    }

    private func flushWaiters(_ r: Result<Void, ACPRewriteError>) {
        let w = readyWaiters
        readyWaiters.removeAll()
        for x in w { x.done(r) }
    }

    private func start(allowInstall permitted: Bool) {
        restartItem?.cancel(); restartItem = nil
        spares.discardNew = false
        phase = .preparing
        stopping = false
        onStatus("正在启动 \(name)…")
        let agent = self.agent
        let profile = self.profile
        let allowInstall = permitted && profile != .unattended && !practice && ACPRewriter.allowsAutomaticInstall
        ACPEnvironment.setupQueue.async { [weak self] in
            let r = ACPEnvironment.prepare(agent: agent, profile: profile, allowInstall: allowInstall, inspectCLI: true) {
                self?.q.async { self?.enterInstalling() }
            }
            self?.q.async {
                guard let self, self.phase == .preparing || self.phase == .installing else { return }
                switch r {
                case .failure(let e): self.failStartup(e)
                case .success(let spec): self.launch(spec)
                }
            }
        }
    }

    private func enterInstalling() {
        guard phase == .preparing else { return }
        phase = .installing
        onStatus("正在下载 \(name) 适配器（首次约 1–4 分钟）…")
        if let pkg = agent.package { Log.info("[ACP] \(name) 适配器不在本机，开始用 npx 下载 \(pkg.name)@\(pkg.version)") }
        // 不愿等下载的调用方（改写）立即得到说明
        let keep = readyWaiters.filter { $0.waitForInstall }
        let drop = readyWaiters.filter { !$0.waitForInstall }
        readyWaiters = keep
        for x in drop { x.done(.failure(.adapterInstalling(agent))) }
    }

    private func failStartup(_ e: ACPRewriteError) {
        phase = .failed
        onStatus(ACPAgentConnection.statusText(for: e, agent: agent))
        if !practice { Log.info("[ACP] \(name) 启动失败：\(e.localizedDescription)") }
        flushWaiters(.failure(e))
    }

    static func statusText(for e: ACPRewriteError, agent: RewriteAgent) -> String {
        switch e {
        case .notLoggedIn(let a): return "未登录：\(a.loginHint)"
        case .nodeMissing(let m): return "未找到 Node.js \(m)+：请安装（brew install node）"
        default: return e.localizedDescription
        }
    }

    // MARK: 进程

    private func launch(_ spec: ACPLaunchSpec) {
        generation += 1
        let gen = generation
        let p = Process()
        p.executableURL = URL(fileURLWithPath: spec.node)
        p.arguments = spec.arguments
        p.environment = spec.environment
        p.currentDirectoryURL = ACPEnvironment.workspaceURL()
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        // 对方先退出时写 stdin 不要触发 SIGPIPE（只影响这个 fd）
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.q.async { self?.ingest(d, gen: gen) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let stamp = Log.historyGeneration
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.q.async { self?.ingestStderr(d, gen: gen, stamp: stamp) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            let signaled = proc.terminationReason == .uncaughtSignal
            let pid = proc.processIdentifier
            self?.q.async { self?.handleExit(gen: gen, exit: ACPProcessExit(code: code, signaled: signaled, pgid: pid)) }
        }

        stdoutLines.removeAll()
        stderrBuffer.removeAll(); stderrTail.removeAll()
        stderrGeneration = nil; skipStderrContinuation = false
        agentCaps = [:]; steering = false; authMissing = false; readyLabel = ""
        do {
            try p.run()
        } catch {
            failStartup(.startFailed(agent, error.localizedDescription))
            return
        }
        process = p
        launchedCLI = spec.cli
        launchedCLIFile = spec.cli.bundled ? nil : URL(fileURLWithPath: spec.cli.path).resolvingSymlinksInPath().path
        stdinHandle = inPipe.fileHandleForWriting
        launchedAt = Date()
        phase = .starting
        if !practice { Log.info("[ACP] \(name) 启动：\(spec.summary)") }

        let t0 = Date()
        // 首次运行新下载的二进制可能要过 Gatekeeper 扫描，给足时间
        request("initialize", ACPMessages.initialize, timeout: 120) { [weak self] r in
            guard let self, gen == self.generation else { return }
            switch r {
            case .failure(let e):
                self.failStartup(e)
                self.terminateProcess()
            case .success(let res):
                let hello = ACPMessages.Handshake(res)
                guard hello.version == 1 else {
                    self.failStartup(.startFailed(self.agent, "协议版本不兼容（agent 返回 \(hello.version)，本机只支持 1）"))
                    self.terminateProcess()
                    return
                }
                self.agentCaps = hello.capabilities
                self.steering = hello.steering
                self.phase = .ready
                self.onStatus("\(self.name) 已就绪")
                let orphans = self.orphanSessions
                self.orphanSessions.removeAll()
                if !orphans.isEmpty {
                    Log.info("[ACP] \(self.name) 归档上次崩溃遗留的 \(orphans.count) 个线程")
                    for id in orphans { self.disposeSession(id) }
                }
                if !self.practice { Log.info("[ACP] \(self.name) initialize 完成 \(Int(Date().timeIntervalSince(t0) * 1000))ms（\(hello.agent)\(self.steering ? " · 可插话" : "")）") }
                self.flushWaiters(.success(()))
            }
        }
    }

    private func handleExit(gen: Int, exit: ACPProcessExit) {
        guard gen == generation else { return }
        var exit = exit
        exit.replaced = recycling
        recycling = false
        let ranFor = launchedAt.map { Date().timeIntervalSince($0) } ?? 0
        process = nil
        stdinHandle = nil
        lastExit = exit
        let tail = stderrGeneration != nil && stderrGeneration == Log.historyGeneration
            ? stderrTail.suffix(3).joined(separator: " | ") : ""
        let why = exit.why
        Log.info("[ACP] \(name) 进程结束（\(why)，运行 \(Int(ranFor))s）\(tail.isEmpty ? "" : "；stderr：\(tail)")")

        let err = ACPRewriteError.processExited(agent, String(tail.suffix(200)))
        if agent == .codex {
            orphanSessions += ([spares.current?.id].compactMap { $0 } + Array(sessionUpdateHandlers.keys)).filter { !keptSessions.contains($0) }
        }
        let p = pending
        pending.removeAll()
        for t in pendingTimers.values { t.cancel() }
        pendingTimers.removeAll()
        sessionUpdateHandlers.removeAll()
        permissionHandlers.removeAll()
        let exits = sessionExitHandlers
        sessionExitHandlers.removeAll()
        sessionBusy.removeAll()
        let sw = spares.reset()
        busy = false
        for request in p.values { request.reply(.failure(err)) }
        for cb in sw { cb(.failure(err)) }
        for h in exits.values { h(exit) }

        if exit.replaced {
            // TapKite 自己换的：等着用这条连接的不算失败，马上起新的（按新的命令行），起好了一起回调
            phase = .idle
            start(allowInstall: true)
            if profile != .unattended {
                readyWaiters.append((true, { [weak self] r in
                    if case .success = r { self?.replenishSpare(prefs: ACPPrefs.load()) { _ in } }
                }))
            }
            return
        }
        let wasStarting = phase == .starting
        phase = .failed
        if wasStarting {
            flushWaiters(.failure(.startFailed(agent, tail.isEmpty ? why : String(tail.suffix(300)))))
        } else {
            flushWaiters(.failure(err))
        }

        // 自动重启（指数退避；稳定运行 2 分钟以上就清零）
        guard wantsRunning, !stopping, !practice, profile != .unattended else { onStatus("\(name) 未启动"); return }
        if ranFor > 120 { restartAttempts = 0 }
        restartAttempts += 1
        guard restartAttempts <= 6 else {
            onStatus("\(name) 适配器反复退出，已停止自动重启（下次改写时再试）")
            restartAttempts = 0
            return
        }
        let delay = min(60, pow(2, Double(restartAttempts - 1)))
        onStatus("\(name) 适配器已退出，\(Int(delay)) 秒后重启…")
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .failed || self.phase == .idle, self.wantsRunning else { return }
            self.ensureReady(waitForInstall: true) { r in
                if case .success = r { self.replenishSpare(prefs: ACPPrefs.load()) { _ in } }
            }
        }
        restartItem = item
        q.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func terminateProcess() {
        guard let p = process else { return }
        try? stdinHandle?.close()
        if p.isRunning { p.terminate() }
    }

    var processID: Int32? { process.map { $0.processIdentifier } }

    /// 先丢弃备用 session、等进行中的 dispose 请求返回（最多 grace 秒），再结束进程
    func gracefulStop(grace: TimeInterval, _ done: @escaping () -> Void) {
        spares.cancelReplenish()
        wantsRunning = false
        if let s = spares.take() { disposeSession(s.id) }
        for sid in Array(sessionExitHandlers.keys) { disposeSession(sid) }   // 还开着的 Agent 会话
        var finished = false
        let finish = { [weak self] in
            guard !finished else { return }
            finished = true
            self?.stop()
            done()
        }
        spares.discardNew = true
        stopWaiter = finish
        checkStopReady()
        q.asyncAfter(deadline: .now() + grace) { finish() }
    }

    /// 练习有独立进程，取消后等它答复再关会话。没有答复时仍受 gracefulStop 的时限保护。
    func finishRewriteSession(_ id: String) {
        setBusy(false)
        disposeSession(id)
        checkStopReady()
    }

    func checkStopReady() {
        guard let w = stopWaiter else { return }
        guard stdinHandle == nil || (pendingDisposals == 0 && !spares.creating && !(practice && busy)) else { return }
        stopWaiter = nil
        w()
    }

    func stop() {
        stopping = true
        wantsRunning = false
        restartItem?.cancel()
        spares.cancelReplenish()
        terminateProcess()
        // 旧进程之后的 stdout/退出回调一律忽略（否则紧接着重新启动时会被旧进程的退出事件打断）
        generation += 1
        process = nil
        stdinHandle = nil
        let p = pending
        pending.removeAll()
        for t in pendingTimers.values { t.cancel() }
        pendingTimers.removeAll()
        sessionUpdateHandlers.removeAll()
        permissionHandlers.removeAll()
        let exits = sessionExitHandlers
        sessionExitHandlers.removeAll()
        sessionBusy.removeAll()
        let sw = spares.reset()
        busy = false
        phase = .idle
        pendingDisposals = 0
        stopWaiter = nil
        lastExit = nil
        let err = ACPRewriteError.processExited(agent, "已停止")
        for request in p.values { request.reply(.failure(err)) }
        for cb in sw { cb(.failure(err)) }
        for h in exits.values { h(nil) }
        flushWaiters(.failure(err))
        onStatus("\(name) 未启动")
    }

    // MARK: 读 stdout（按行，处理半行与大消息）

    private func ingest(_ data: Data, gen: Int) {
        guard gen == generation else { return }
        let (lines, overflow) = stdoutLines.append(data)
        if overflow { Log.info("[ACP] \(name) stdout 单行超过 64MB，已丢弃") }
        for l in lines { handleLine(l) }
    }

    private func ingestStderr(_ data: Data, gen: Int, stamp: UInt64?) {
        // 第三方进程可在 stderr 回显输入和回答。练习既不留尾部，也不写诊断日志。
        guard !practice, gen == generation else { return }
        // 管道仍须读完。跨开关的半行整行丢弃，旧尾部也不能随退出错误或重试回放。
        guard let stamp, stamp == Log.historyGeneration else {
            stderrBuffer.removeAll(); stderrTail.removeAll()
            stderrGeneration = nil
            skipStderrContinuation = data.last != 0x0A
            return
        }
        if stderrGeneration != stamp {
            skipStderrContinuation = skipStderrContinuation || !stderrBuffer.isEmpty
            stderrBuffer.removeAll(); stderrTail.removeAll()
            stderrGeneration = stamp
        }
        if skipStderrContinuation {
            guard let nl = data.firstIndex(of: 0x0A) else { return }
            skipStderrContinuation = false
            stderrBuffer.append(data[(nl + 1)...])
        } else {
            stderrBuffer.append(data)
        }
        while let nl = stderrBuffer.firstIndex(of: 0x0A) {
            let lineData = stderrBuffer[stderrBuffer.startIndex..<nl]
            stderrBuffer.removeSubrange(stderrBuffer.startIndex...nl)
            let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            stderrTail.append(String(line.prefix(300)))
            if stderrTail.count > 30 { stderrTail.removeFirst(stderrTail.count - 30) }
            // claude 适配器每建一个 session 都会打印阶段耗时，太吵，不写日志
            if line.hasPrefix("[session/create]") || line.hasPrefix("[session/query]") { continue }
            guard stamp == Log.historyGeneration else { return }
            Log.diag("[ACP \(agent.rawValue) stderr] \(line.prefix(500))")
        }
        if stderrBuffer.count > 1 << 20 { stderrBuffer.removeAll() }
    }

    private func handleLine(_ data: Data) {
        switch ACPMessages.parse(data) {
        case nil:
            if !practice, !data.isEmpty { Log.diag("[ACP \(agent.rawValue)] 非 JSON 输出（\(data.count) 字节）") }
        case .request(let id, let method, let params)?:
            handleAgentRequest(id: id, method: method, params: params)
        case .notification(let method, let params)?:
            handleNotification(method: method, params: params)
        case .response(let id, let error, let result)?:
            guard let request = pending.removeValue(forKey: id) else { return }
            pendingTimers.removeValue(forKey: id)?.cancel()
            if let error {
                // mapRPCError 可能把原文转给状态栏和诊断。删除请求的错误可能回显会话标识。
                let failure: ACPRewriteError = request.deletion ? .rpc(agent, -32603, "服务未确认删除请求") : mapRPCError(error)
                request.reply(.failure(failure))
            } else {
                request.reply(.success(result))
            }
        case .unknown?:
            break
        }
    }

    private func mapRPCError(_ err: [String: Any]) -> ACPRewriteError {
        let (error, auth) = ACPMessages.failure(err, agent: agent)
        switch auth {
        case .none:
            break
        case .blocked(let why):
            onStatus("\(name)：\(why.prefix(80))")
        case .notLoggedIn:
            authMissing = true
            onStatus(ACPAgentConnection.statusText(for: .notLoggedIn(agent), agent: agent))
        }
        return error
    }

    /// agent → client 的请求：权限一律拒绝；其它能力（文件/终端/表单…）一律不提供
    private func handleAgentRequest(id: Any, method: String, params: [String: Any]) {
        switch method {
        case "session/request_permission":
            if profile != .rewrite, let sid = params["sessionId"] as? String, let h = permissionHandlers[sid] {
                h(id, params)
                return
            }
            let options = params["options"] as? [[String: Any]] ?? []
            if profile == .unattended {
                answerPermission(id: id, optionId: nil)
                return
            }
            // 无工具的快速判断（包括条件任务筛选）和练习不能持久改变授权偏好。
            let optId = ACPMessages.rejection(options, always: !(practice || profile == .rewrite))
            let title = (params["toolCall"] as? [String: Any])?["title"] as? String ?? "?"
            answerPermission(id: id, optionId: optId)
            if !practice { Log.info("[ACP] \(name) 请求权限「\(title)」→ 已拒绝") }
        default:
            respondError(id: id, code: -32601, message: "TapKite 不提供 \(method)")
            if !practice { Log.diag("[ACP] \(name) 请求了未提供的能力 \(method)，已拒绝") }
        }
    }

    private func handleNotification(method: String, params: [String: Any]) {
        switch method {
        case "session/update":
            guard let sid = params["sessionId"] as? String, let u = params["update"] as? [String: Any] else { return }
            sessionUpdateHandlers[sid]?(u)
        default:
            if let missing = ACPMessages.authMissing(method: method, params: params) { setAuthMissing(missing) }
        }
    }

    private func setAuthMissing(_ missing: Bool) {
        guard missing != authMissing else { return }
        authMissing = missing
        if missing { onStatus(ACPAgentConnection.statusText(for: .notLoggedIn(agent), agent: agent)) }
        else if phase == .ready { onStatus(readyStatus) }
    }

    private var readyStatus: String {
        readyLabel.isEmpty ? "\(name) 已就绪" : "\(name) 已就绪（\(readyLabel)）"
    }

    func setBusy(_ b: Bool) {
        busy = b
        if authMissing { return }
        onStatus(b ? "\(name) 正在改写…" : readyStatus)
    }

    /// 一次请求真正成功用上了模型 → 一定是已登录（用户在终端重新登录后自动恢复）
    func noteAuthOK() { setAuthMissing(false) }

    // MARK: JSON-RPC 发送

    @discardableResult
    func request(_ method: String, _ params: [String: Any], timeout: TimeInterval?,
                 _ cb: @escaping (Result<Any, ACPRewriteError>) -> Void) -> Int {
        guard stdinHandle != nil else {
            cb(.failure(.processExited(agent, "进程未运行")))
            return -1
        }
        let id = nextId
        nextId += 1
        pending[id] = (method == "session/delete", cb)
        if let t = timeout {
            let item = DispatchWorkItem { [weak self] in
                guard let self, let request = self.pending.removeValue(forKey: id) else { return }
                self.pendingTimers.removeValue(forKey: id)
                request.reply(.failure(.requestTimeout(self.agent, method)))
            }
            pendingTimers[id] = item
            q.asyncAfter(deadline: .now() + t, execute: item)
        }
        send(ACPMessages.request(id: id, method: method, params: params))
        return id
    }

    func notify(_ method: String, _ params: [String: Any]) {
        send(ACPMessages.notification(method, params))
    }

    /// 回复权限请求：optionId 为 nil 表示 cancelled
    func answerPermission(id: Any, optionId: Any?) {
        respond(id: id, result: ACPMessages.permissionOutcome(optionId))
    }

    private func respond(id: Any, result: Any) {
        send(ACPMessages.response(id: id, result: result))
    }

    private func respondError(id: Any, code: Int, message: String) {
        send(ACPMessages.errorResponse(id: id, code: code, message: message))
    }

    private func send(_ obj: [String: Any]) {
        guard let h = stdinHandle else { return }
        guard let data = ACPMessages.encode(obj) else {
            Log.info("[ACP] \(name) 无法编码 JSON-RPC 消息")
            return
        }
        do {
            try h.write(contentsOf: data)
        } catch {
            Log.info("[ACP] \(name) 写入 stdin 失败：\(error.localizedDescription)，结束进程等待重启")
            terminateProcess()
        }
    }

    // MARK: session

    private var caps: ACPCapabilities { ACPCapabilities(raw: agentCaps) }

    /// 能不能往正在跑的一轮里插话；在 q 上读
    var supportsSteering: Bool { steering }

    /// prompt 里能不能带图片（initialize 返回的 promptCapabilities.image）；在 q 上读
    var acceptsImages: Bool { caps.images }

    /// 拿一个可用 session：优先用备用的；正在建备用的就等它；否则现建。
    /// 后台判断的会话每次现建、核对权限；备用会话留给前台。
    func acquireSession(prefs: ACPPrefs, timeout: TimeInterval, background: Bool = false,
                        _ done: @escaping (Result<ACPSessionInfo, ACPRewriteError>) -> Void) {
        if background { createSession(prefs: prefs, timeout: timeout, background: true, done); return }
        spares.acquire(prefs: prefs, timeout: timeout, done)
    }

    /// 改写超时/取消后没用上的 session 留作备用
    func offerSpare(_ s: ACPSessionInfo) { spares.offer(s) }

    /// 预热或改写结束后：预先建好下一个 session
    func replenishSpare(prefs: ACPPrefs, _ done: @escaping (Result<ACPSessionInfo, ACPRewriteError>) -> Void) {
        guard phase == .ready, !authMissing || agent == .claude else {
            done(.failure(authMissing ? .notLoggedIn(agent) : .processExited(agent, "未就绪")))
            return
        }
        spares.replenish(prefs: prefs, done)
    }

    func scheduleReplenish(prefs: ACPPrefs) { spares.scheduleReplenish(prefs: prefs) }

    func createSession(prefs: ACPPrefs, timeout: TimeInterval, background: Bool = false,
                       _ done: @escaping (Result<ACPSessionInfo, ACPRewriteError>) -> Void) {
        if background && agent.unattendedMode == nil {
            done(.failure(.unattendedBlocked(agent)))
            return
        }
        if practice, agent == .pi, !caps.practiceIsolation {
            done(.failure(.startFailed(agent, "当前 Pi 转换脚本不支持练习隔离，请更换服务或跳过")))
            return
        }
        let params = ACPMessages.rewriteSession(agent: agent, cwd: ACPEnvironment.workspaceURL().path, rule: ACPRewriter.sessionRule,
                                                claudeModel: prefs.claudeModel, claudeEffort: prefs.claudeEffort,
                                                practice: practice, capabilities: caps)
        let t0 = Date()
        request("session/new", params, timeout: timeout) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e):
                done(.failure(e))
            case .success(let res):
                guard let d = res as? [String: Any], let sid = d["sessionId"] as? String else {
                    done(.failure(.rpc(self.agent, 0, "session/new 没有返回 sessionId")))
                    return
                }
                // Codex 未登录时 session/new 直接报 -32000；能建出来就说明已登录（Claude 要等 prompt 才知道）
                if self.agent != .claude { self.noteAuthOK() }
                let opts = ACPConfigOptions.parse(d)
                var desired = prefs.desired(for: self.agent)
                if background, let required = self.agent.unattendedMode {
                    guard !sid.isEmpty, self.sessionUpdateHandlers[sid] == nil else {
                        done(.failure(.unattendedBlocked(self.agent)))
                        return
                    }
                    desired.removeAll { $0.category == "mode" }
                    desired.append((["mode"], "mode", [required]))
                }
                let reported = self.watchMode(sid, required: background)
                self.applyConfig(sid, opts, desired[...], background: background) { final in
                    // 精简会话关掉 Pi 扩展后，自定义供应商可能消失。不把练习文字发给回落的另一个模型。
                    if self.practice && self.agent == .pi {
                        let actual = final.first { $0["id"] as? String == "model" }?["currentValue"] as? String ?? ""
                        let selected = prefs.others[.pi]?.model ?? ""
                        if actual.isEmpty || (!selected.isEmpty && selected != actual) {
                            self.disposeSession(sid)
                            done(.failure(.startFailed(.pi, "练习不加载 Pi 扩展，所选模型不可用。可以更换服务或跳过")))
                            return
                        }
                    }
                    let summary = ACPConfigOptions.summarize(final)
                    self.readyLabel = ACPConfigOptions.shortLabel(final)
                    if !self.busy && !self.authMissing { self.onStatus(self.readyStatus) }
                    let finishUp = {
                        if background, ACPConfigOptions.confirmedMode(final, reported: reported()) != self.agent.unattendedMode || self.stdinHandle == nil {
                            self.disposeSession(sid)
                            done(.failure(.unattendedBlocked(self.agent)))
                            return
                        }
                        if !self.practice { Log.info("[ACP] \(self.name) 新 session \(Int(Date().timeIntervalSince(t0) * 1000))ms：\(summary)") }
                        done(.success(ACPSessionInfo(id: sid, signature: prefs.signature(for: self.agent),
                                                     configSummary: summary, createdAt: Date())))
                    }
                    // 显式命名：两个适配器都会额外调一次模型生成标题，命名后即跳过。
                    // Claude 在建 session 时命名（不落盘，无副作用）；Codex 改在发 prompt 时命名（见 nameForPrompt），
                    // 这样没用上的备用线程保持无名、无内容，不会以「TapKite 改写」出现在 Codex 的会话列表里
                    if self.agent == .claude && self.caps.has("sessionCapabilities", "title") {
                        self.request("session/set_title", ["sessionId": sid, "title": "TapKite 改写"], timeout: 10) { _ in finishUp() }
                    } else {
                        finishUp()
                    }
                }
            }
        }
    }

    /// 完整能力 Agent 会话：Claude 用 Claude Code 预设（全部内置工具）+ 用户全局设置，Codex 跟随 config.toml 并开联网搜索；
    /// 前台使用用户设置，后台必须先确认可审核的模式，才能把材料放到第一条消息里。
    /// preamble：这个后端没法在建会话时追加系统提示 —— 这段说明要放在第一句话前面一起发
    /// resume：接回以前的会话（id 是当时留下的）。它记得之前的全部上下文，TapKite 的说明当时已经给过，不再放 preamble
    /// mcpKey：接回会话时沿用原来那条 TapKite 工具地址的 key（卡片按它认预检过的画布）
    func createAgentSession(cwd: URL, resume: String? = nil, mcpKey presetKey: String? = nil,
                            privateDirectory: ACPPrivateDirectory? = nil,
                            _ done: @escaping (Result<(id: String, label: String, mcpKey: String?, preamble: String?), ACPRewriteError>) -> Void) {
        let unattended = profile == .unattended
        guard unattended ? agent.unattendedMode != nil : privateDirectory == nil else {
            done(.failure(.unattendedBlocked(agent)))
            return
        }
        if let privateDirectory, !privateDirectory.isValid {
            done(.failure(.rpc(agent, 0, "会话的临时目录已改变")))
            return
        }
        var prefs = ACPAgentPrefs.load(agent)
        prefs.tidy = privateDirectory != nil
        var method = "session/new"
        if resume != nil {
            guard let m = resumeMethod else { done(.failure(.rpc(agent, 0, "这个后端不支持接回以前的会话"))); return }
            method = m
        }
        // TapKite 的本地工具（画布预检）：每个会话一条自己的地址，关会话就作废
        // 无人值守不给本地工具地址、工具说明或 Claude 的额外白名单，接回也一样。
        let mcp = unattended ? nil : ACPRewriter.agentMCP
        var mcpKey: String? = presetKey ?? UUID().uuidString
        // 自带 ACP 的：声明了收 http 的 MCP 才给（没声明的给了可能整个会话建不出来）
        let mcpOK = agent.direct == nil || caps.has("mcpCapabilities", "http")
        let mcpEntry = mcpOK ? mcpKey.flatMap { mcp?.entry($0) } : nil
        if mcpEntry == nil { mcpKey = nil }
        // 说明含记忆索引和用户备注。后台先只协商配置，成功才随首条 prompt 发送说明。
        let instructions = unattended ? "" : ACPRewriter.agentInstructions(tools: mcpEntry != nil ? mcp?.guide : nil)
        // 后台整理仅给本轮的私有目录；普通会话沿用原有目录，不扩大到整个系统临时目录。
        let (params, instructionsFirst) = ACPMessages.agentSession(
            agent: agent, cwd: cwd.path, resume: resume, instructions: instructions, mcpEntry: mcpEntry,
            directories: unattended ? (privateDirectory?.paths ?? []) : [ACPRewriter.agentTempDir.path, ACPRewriter.agentTempDir.resolvingSymlinksInPath().path],
            allowedTools: [AgentSession.canvasPreviewTool] + ACPRewriter.extraAllowedTools,
            persist: Settings.shared.keepHistory, unattended: unattended, practice: practice, capabilities: caps)
        var preamble = instructionsFirst
        let t0 = Date()
        // session/load 会把以前的消息当通知重放一遍：这时还没给这个会话挂处理的回调，都丢掉（卡片照记录放好了）
        request(method, params, timeout: 90) { [weak self] r in
            guard let self else { mcpKey.map { mcp?.revoke($0) }; return }
            switch r {
            case .failure(let e):
                mcpKey.map { mcp?.revoke($0) }
                done(.failure(e))
            case .success(let res):
                let d = res as? [String: Any] ?? [:]
                guard let sid = resume ?? d["sessionId"] as? String else {
                    mcpKey.map { mcp?.revoke($0) }
                    done(.failure(.rpc(self.agent, 0, "session/new 没有返回 sessionId")))
                    return
                }
                if unattended, sid.isEmpty || (resume != nil && d["sessionId"] != nil && d["sessionId"] as? String != sid)
                    || self.sessionUpdateHandlers[sid] != nil {
                    done(.failure(.unattendedBlocked(self.agent)))
                    return
                }
                let reported = self.watchMode(sid, required: unattended)
                if self.agent != .claude { self.noteAuthOK() }
                let opts = ACPConfigOptions.parse(d)
                if let raw = try? JSONSerialization.data(withJSONObject: opts), let s = String(data: raw, encoding: .utf8) {
                    Log.diag("[ACP] \(self.name) configOptions：\(s.prefix(4000))")
                }
                ACPOptionStore.record(self.agent, opts, isFollow: resume == nil)   // 新会话还没改配置：当前模型就是「跟随本地配置」的模型
                if resume == nil { ACPOptionStore.markLearned(self.agent) }
                self.applyAgentConfig(sid, opts, prefs) { final in
                    Log.info("[ACP] \(self.name) \(resume == nil ? "新会话" : "接回会话（\(method)）") \(Int(Date().timeIntervalSince(t0) * 1000))ms：\(ACPConfigOptions.summarize(final))"
                             + (prefs.model.isEmpty && prefs.effort.isEmpty ? "（跟随本地配置）" : "（设置：模型 \(prefs.model.isEmpty ? "跟随" : prefs.model) · 强度 \(prefs.effort.isEmpty ? "默认" : prefs.effort)）"))
                    let label = ACPConfigOptions.displayLabel(final, agent: self.agent)
                    func complete() {
                        if unattended {
                            let mode = ACPConfigOptions.confirmedMode(final, reported: reported())
                            guard self.stdinHandle != nil, let required = self.agent.unattendedMode, mode == required else {
                                // 仅清理新建的临时会话。接回原有记录失败，不能连原记录一起删掉。
                                if resume != nil { self.keptSessions.insert(sid) }
                                self.disposeSession(sid)
                                done(.failure(.unattendedBlocked(self.agent)))
                                return
                            }
                            if resume == nil { preamble = ACPRewriter.agentInstructions() }
                        }
                        done(.success((sid, label, mcpKey, preamble)))
                    }
                    if resume == nil, self.caps.has("sessionCapabilities", "title") {
                        self.request("session/set_title", ["sessionId": sid, "title": "TapKite 提问"], timeout: 10) { _ in complete() }
                    } else { complete() }
                }
            }
        }
    }

    /// 只为了知道有哪些模型可选：建一个最简单的会话（不带 TapKite 的说明、不接工具），记下它给的配置项，马上关掉。返回学到几个模型
    func learnOptions(_ done: @escaping (Result<Int, ACPRewriteError>) -> Void) {
        var params: [String: Any] = ["cwd": ACPEnvironment.workspaceURL().path, "mcpServers": [Any]()]
        if agent == .pi { params["_meta"] = ["tapkite": ["lean": true]] }      // 不带工具的起得轻一点；模型列表是一样的
        request("session/new", params, timeout: 90) { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e): done(.failure(e))
            case .success(let res):
                let d = res as? [String: Any] ?? [:]
                let opts = ACPConfigOptions.parse(d)
                ACPOptionStore.record(self.agent, opts, isFollow: true)
                ACPOptionStore.markLearned(self.agent)
                if let sid = d["sessionId"] as? String { self.disposeSession(sid) }
                done(.success(ACPOptionStore.catalog(for: self.agent).models.count))
            }
        }
    }

    private func applyAgentConfig(_ sid: String, _ opts: [[String: Any]], _ prefs: ACPAgentPrefs,
                                  _ done: @escaping ([[String: Any]]) -> Void) {
        applyConfig(sid, opts, prefs.desiredModel[...]) { [weak self] updated in
            guard let self else { return }
            let current = ACPConfigOptions.value(updated, category: "model", id: "model")
            self.applyConfig(sid, updated, prefs.afterModel(self.agent, current: current, unattended: self.profile == .unattended)[...], done)
        }
    }

    /// 老适配器会用通知报告实际模式。到交付会话时再取最终结果，和配置回应互相核对。
    private func watchMode(_ sid: String, required: Bool) -> () -> String? {
        guard required else { return { nil } }
        var reported: String?
        sessionUpdateHandlers[sid] = { update in
            if let mode = ACPConfigOptions.modeUpdate(update) { reported = mode }
        }
        return { [weak self] in
            self?.sessionUpdateHandlers[sid] = nil
            return reported
        }
    }

    /// 依次把 configOptions 调成想要的值（不存在/已是该值/不在可选项里的跳过）
    private func applyConfig(_ sid: String, _ opts: [[String: Any]],
                             _ rest: ArraySlice<ACPDesiredOption>, background: Bool = false,
                             _ done: @escaping ([[String: Any]]) -> Void) {
        // 练习的精简模型列表（特别是 Pi 的无扩展列表）不能覆盖正式设置。
        if !practice { ACPOptionStore.record(agent, opts) }
        guard let want = rest.first else { done(opts); return }
        let next = rest.dropFirst()
        let strict = background || profile == .unattended
        func proceed(_ updated: [[String: Any]]) {
            applyConfig(sid, updated, next, background: strict, done)
        }
        switch ACPConfigOptions.step(want, in: opts) {
        case .skip:
            proceed(opts)
        case .unavailable(let optId, let current):
            if !practice { Log.info("[ACP] \(name) 配置项 \(optId) 没有可选值「\(want.values.joined(separator: " / "))」，保持 \(current)") }
            proceed(opts)
        case .legacy(let optId, let value, let kind):
            // 老写法（没有 configOptions，只有 modes / models）：用 session/set_mode、session/set_model 设，结果自己记
            let (method, key) = kind == "mode" ? ("session/set_mode", "modeId") : ("session/set_model", "modelId")
            request(method, ["sessionId": sid, key: value], timeout: 15) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let result):
                    proceed(ACPConfigOptions.afterLegacy(opts, id: optId, value: value, kind: kind, strict: strict, reply: result))
                case .failure(let e):
                    if !self.practice { Log.info("[ACP] \(self.name) 设置 \(optId)=\(value) 失败：\(e.localizedDescription)") }
                    proceed(opts)
                }
            }
        case .set(let optId, let value):
            request("session/set_config_option", ["sessionId": sid, "configId": optId, "value": value], timeout: 15) { [weak self] r in
                guard let self else { return }
                switch r {
                case .success(let res):
                    proceed(ACPConfigOptions.afterSet(opts, strict: strict, reply: res))
                case .failure(let e):
                    if !self.practice { Log.info("[ACP] \(self.name) 设置 \(optId)=\(value) 失败：\(e.localizedDescription)") }
                    proceed(opts)
                }
            }
        }
    }

    /// 改写的 session 规则放不进系统提示时：放在 prompt 开头
    var promptPreamble: String? {
        guard agent.direct != nil, caps.systemPromptMeta("", agent: agent, practice: practice) == nil else { return nil }
        return ACPRewriter.sessionRule
    }

    /// Codex：发 prompt 前命名（与 prompt 背靠背发出、不等待；codex-acp 收到即把标题来源记为 explicit，
    /// 而自动生成标题要等这一轮结束才触发，所以不会多调一次模型）
    func nameForPrompt(_ sid: String) {
        guard agent == .codex, caps.has("sessionCapabilities", "title") else { return }
        request("session/set_title", ["sessionId": sid, "title": "TapKite 改写"], timeout: 10) { _ in }
    }

    /// 用完即弃：Codex 归档线程（不在 Codex 的会话列表里堆积），Claude 关闭 session（结束对应的 claude 子进程）
    func disposeSession(_ sid: String) {
        guard let m = caps.disposeMethod(agent: agent, profile: profile, kept: keptSessions.contains(sid)), stdinHandle != nil else { return }
        pendingDisposals += 1
        request(m, ["sessionId": sid], timeout: 30) { [weak self] r in
            guard let self else { return }
            if !self.practice, case .failure(let e) = r { Log.diag("[ACP] \(self.name) \(m) 失败：\(e.localizedDescription)") }
            self.pendingDisposals = max(0, self.pendingDisposals - 1)
            self.checkStopReady()
        }
    }

    /// 仅在服务声明支持时请求删除，不以请求发出推断远端删除成功。
    func deleteStoredSession(_ sid: String) {
        keptSessions.remove(sid)
        guard caps.has("sessionCapabilities", "delete") else {
            Log.diag("[ACP] 服务不支持会话删除请求")
            return
        }
        guard stdinHandle != nil else {
            Log.diag("[ACP] 本机服务不可用，未发起会话删除请求")
            return
        }
        Log.info("[ACP] 发起会话删除请求")
        request("session/delete", ["sessionId": sid], timeout: 30) { r in
            if case .failure = r { Log.diag("[ACP] 服务未确认会话删除请求") }
        }
    }

    /// 能不能把以前的会话接回来（session/resume，没有就用 session/load）
    var resumeMethod: String? {
        caps.resumeMethod
    }

    /// 取消正在进行的 prompt（ACP：session/cancel 是通知，agent 随后以 stopReason=cancelled 结束 prompt）
    func cancelPrompt(sessionId: String?) {
        guard let sid = sessionId, sessionUpdateHandlers[sid] != nil else { return }
        notify("session/cancel", ["sessionId": sid])
    }
}
