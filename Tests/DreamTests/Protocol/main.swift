
/// 此文件只由 run-acp.sh 拼接到 Sources/ACP*.swift 后面。使用独立临时文件承接发送数据，不连接后端。
private extension ACPAgentConnection {
    func checkLoadSupport() { agentCaps["loadSession"] = true }
    func checkSystemPrompt() { agentCaps["sessionCapabilities"] = ["systemPrompt": [:] as [String: Any]] }
    func checkDisposalSupport(delete: Bool, close: Bool) {
        var methods: [String: Any] = [:]
        if delete { methods["delete"] = [:] as [String: Any] }
        if close { methods["close"] = [:] as [String: Any] }
        agentCaps["sessionCapabilities"] = methods
    }
    func checkSink(_ file: FileHandle) { stdinHandle = file }
    func checkReady(_ file: FileHandle) { checkSink(file); phase = .ready }
    func checkDisconnect(_ session: String, wire: FileHandle) {
        checkLoadSupport()
        sessionUpdateHandlers[session] = nil
        permissionHandlers[session] = nil
        let exit = sessionExitHandlers.removeValue(forKey: session)
        // 没有进程组，不能枚举本机进程；重连同样只向测试文件收发。
        exit?(ACPProcessExit(code: 1, signaled: false, pgid: 0))
        checkReady(wire)
    }
    func checkInput(_ object: [String: Any]) {
        handleLine(try! JSONSerialization.data(withJSONObject: object))
    }
}

private var passedChecks = 0, failedChecks = 0
private func expectACP(_ ok: Bool, _ label: String) {
    if ok { passedChecks += 1 }
    else { failedChecks += 1; print("✗ " + label) }
}

private final class LocalProtocol {
    let q = DispatchQueue(label: "tapkite.dream.protocol")
    let wire: URL, out: FileHandle, connection: ACPAgentConnection, session: AgentSession
    let scope: DreamScope
    var meter = CheckMeter()
    var asked: [AgentToolKind] = []
    var held: ((String?) -> Void)?
    var holdNext = false
    var mainOnly = true

    init(root: URL, scope: DreamScope, agent: RewriteAgent = .codex, key: String? = nil, task: Bool = false) {
        self.scope = scope
        wire = root.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: wire.path, contents: nil)
        out = try! FileHandle(forWritingTo: wire)
        connection = ACPAgentConnection(agent: agent, profile: task || scope.privateDirectory != nil ? .unattended : .agent, queue: q, onStatus: { _ in })
        connection.checkSink(out)
        session = AgentSession(agent: agent, sessionId: "fixture", cwd: root, conn: connection, queue: q, mcpKey: key,
                               privateDirectory: scope.privateDirectory)
        session.onPermission = { [weak self] request, reply in
            guard let self else { reply(nil); return }
            self.mainOnly = self.mainOnly && Thread.isMainThread
            self.asked.append(request.kind)
            if self.holdNext { self.holdNext = false; self.held = reply; return }
            let answer = DreamPolicy.decide(kind: request.kind, title: request.title, detail: request.detail,
                                            targets: request.dreamTargets, scope: self.scope, meter: &self.meter, now: Date(),
                                            budget: DreamBudget(maxChecks: 1, stepsPerCheck: 1, inboxSteps: 0))
            reply(DreamPolicy.option(answer, options: request.options))
        }
    }

    func begin() { session.send("本地流程样例"); q.sync {} }

    func request(_ id: Int, _ kind: String, _ input: [String: Any] = [:], title: String = "本地样例",
                 options: [String] = ["allow_always", "allow_once", "reject_once"], extra: [String: Any] = [:]) {
        var tc: [String: Any] = ["toolCallId": "call-\(id)", "kind": kind, "rawInput": input, "title": title]
        tc.merge(extra) { _, new in new }
        let params: [String: Any] = ["sessionId": "fixture", "toolCall": tc,
                                     "options": options.map { ["kind": $0, "optionId": $0, "name": $0] }]
        q.sync {
            connection.checkInput(["id": id, "method": "session/request_permission", "params": params])
        }
    }

    func update(_ id: Int, _ body: [String: Any]) {
        var update = body
        update["sessionUpdate"] = "tool_call"
        update["toolCallId"] = "call-\(id)"
        let params: [String: Any] = ["sessionId": "fixture", "update": update]
        q.sync { connection.checkInput(["method": "session/update", "params": params]) }
    }

    func drain() {
        q.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        q.sync {}
    }

    /// 等到某件事发生（最多 10 秒）：慢机器上固定等一小会儿不够
    func drain(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        repeat { drain() } while !done() && Date() < deadline
    }

    func messages() -> [[String: Any]] {
        q.sync {
            (try! Data(contentsOf: wire)).split(separator: 10).map {
                (try! JSONSerialization.jsonObject(with: $0)) as! [String: Any]
            }
        }
    }

    func outcome(_ id: Int, _ expected: String, _ label: String) {
        let responses = messages().filter { $0["id"] as? Int == id && $0["result"] != nil }
        let result = responses.first?["result"] as? [String: Any]
        let value = result?["outcome"] as? [String: Any]
        let key = value?["optionId"] as? String ?? value?["outcome"] as? String
        expectACP(responses.count == 1 && key == expected, "\(label) 应答 \(expected)，实际 \(key ?? "无") 共 \(responses.count) 次")
    }

    func finish() {
        session.close()
        drain()
        try! out.close()
    }
}

/// 子 Agent（Claude Code 的子任务）的更新：子 Agent 写的字、思考不并进主 Agent 的回答 / 思考（带 _meta.claudeCode.parentToolUseId 的）；
/// 子 Agent 里的工具调用带上发起它的那次调用的 id（后来的更新不再带也照样带着），主 Agent 自己的为空；没带标记的照常收
private func checkSubagentUpdates(root: URL, scope: DreamScope) {
    let local = LocalProtocol(root: root, scope: scope, agent: .claude)
    var messages: [String] = [], thoughts: [String] = [], tools: [(id: String, parent: String?)] = []
    local.session.onEvent = { e in
        switch e {
        case .message(let m): messages.append(m)
        case .thought(let t): thoughts.append(t)
        case .toolCall(let id, _, _, _, _, _, let parent): tools.append((id, parent))
        default: break
        }
    }
    local.begin()
    func feed(_ u: [String: Any]) {
        local.q.sync { local.connection.checkInput(["method": "session/update", "params": ["sessionId": "fixture", "update": u]]) }
    }
    let sub: [String: Any] = ["claudeCode": ["parentToolUseId": "toolu_task"]]
    feed(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "我开一个子任务核对回执。"]])
    feed(["sessionUpdate": "tool_call", "toolCallId": "toolu_task", "kind": "think", "title": "Task", "status": "in_progress",
          "rawInput": ["description": "核对回执", "prompt": "核对外地嘉宾的回执"]])
    feed(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "子任务里的思考"], "_meta": sub])
    feed(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "子任务里的话\n```tapkite\n{\"id\":\"x\",\"type\":\"note\",\"title\":\"子任务\"}\n```"], "_meta": sub])
    feed(["sessionUpdate": "tool_call", "toolCallId": "toolu_kid", "kind": "read", "title": "Read", "status": "in_progress",
          "rawInput": ["file_path": root.appendingPathComponent("回执.md").path], "_meta": sub])
    feed(["sessionUpdate": "tool_call_update", "toolCallId": "toolu_kid", "status": "completed"])
    feed(["sessionUpdate": "tool_call_update", "toolCallId": "toolu_task", "status": "completed"])
    feed(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "核对完了。"]])
    local.drain()
    expectACP(messages.last == "我开一个子任务核对回执。\n\n核对完了。" && !messages.contains { $0.contains("子任务里") },
              "子 Agent 写的字不并进主 Agent 的回答（\(messages.last ?? "无")）")
    expectACP(thoughts.isEmpty, "子 Agent 的思考不并进主 Agent 的思考")
    let kid = tools.filter { $0.id == "toolu_kid" }, top = tools.filter { $0.id == "toolu_task" }
    expectACP(kid.count == 2 && kid.allSatisfy { $0.parent == "toolu_task" }, "子 Agent 里的调用带着发起它的那次调用的 id（后来的更新不再带也照样带着）")
    expectACP(top.count == 2 && top.allSatisfy { $0.parent == nil }, "主 Agent 自己的调用没有 parent")
    local.finish()
}

/// 给真正的建会话、配置、发送路径喂本地 JSON-RPC 消息。全程没有服务进程。
private func checkModes(root: URL, ordinary: DreamScope, dream: DreamScope) throws {
    let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
    let original = defaults.volatileDomain(forName: domain)
    defer { defaults.setVolatileDomain(original, forName: domain) }
    let note = "TEST-NOTE-PRIVATE", memory = "TEST-MEMORY-PRIVATE", prompt = "TEST-PROMPT-PRIVATE"
    try memory.write(to: AgentMemory.indexURL, atomically: true, encoding: .utf8)
    let client = ACPRewriter.shared
    client.q.sync {
        let normal = client.agentConnection(for: .codex)
        let isolated = client.agentConnection(for: .codex, unattended: true)
        expectACP(normal !== isolated && isolated.profile == .unattended, "后台不能复用前台适配器进程")
    }

    func options(_ mode: String, include: [String]) -> [[String: Any]] {
        [["id": "permission", "category": "mode", "currentValue": mode, "options": include.map { ["value": $0] }]]
    }
    func flow(_ agent: RewriteAgent, _ name: String, initial: [String: Any], changes: [(String, [String: Any])] = [],
              resume: Bool = false, privateDirectory: Bool = false, notified: String? = nil, accept: Bool) {
        let scope = privateDirectory ? dream : ordinary
        let local = LocalProtocol(root: root, scope: scope, agent: agent, task: true)
        let sid = "local-mode"
        var success: AgentSession?, failure: ACPRewriteError?
        local.q.sync {
            local.connection.checkLoadSupport()
            local.connection.checkSystemPrompt()
            local.connection.createAgentSession(cwd: root, resume: resume ? sid : nil, privateDirectory: scope.privateDirectory) { result in
                switch result {
                case .failure(let e): failure = e
                case .success(let data):
                    let s = AgentSession(agent: agent, sessionId: data.id, cwd: root, conn: local.connection,
                                         queue: local.q, privateDirectory: scope.privateDirectory)
                    success = s
                    s.preamble = data.preamble
                    s.send(prompt)
                }
            }
        }
        if agent.unattendedMode == nil {
            expectACP(local.messages().isEmpty, "\(name) 不发起任何请求")
        } else {
            let first = local.messages().first
            let params = first?["params"] as? [String: Any]
            expectACP(first?["method"] as? String == (resume ? "session/load" : "session/new") &&
                      (params?["mcpServers"] as? [Any])?.isEmpty == true, "\(name) 先不带本地工具建立会话")
            if agent == .claude {
                let meta = params?["_meta"] as? [String: Any]
                let opts = (meta?["claudeCode"] as? [String: Any])?["options"] as? [String: Any]
                expectACP(opts?["permissionMode"] as? String == "default" && opts?["allowedTools"] == nil &&
                          opts?["additionalDirectories"] as? [String] == (scope.privateDirectory?.paths ?? []),
                          "\(name) 首次及接回只保留本轮授权")
            }
            var reply = initial
            if !resume { reply["sessionId"] = sid }
            local.q.sync { local.connection.checkInput(["id": first?["id"] ?? -1, "result": reply]) }
            for (requested, body) in changes {
                let last = local.messages().last
                let params = last?["params"] as? [String: Any]
                let actual = params?["value"] as? String ?? params?["modeId"] as? String
                expectACP(actual == requested && success == nil && failure == nil, "\(name) 请求 \(requested)，收到确认前不交付会话")
                local.q.sync {
                    if let notified {
                        local.connection.checkInput(["method": "session/update", "params": ["sessionId": sid, "update":
                            ["sessionUpdate": "current_mode_update", "currentModeId": notified]]])
                    }
                    var response = body
                    response["id"] = last?["id"]
                    local.connection.checkInput(response)
                }
            }
        }
        let wire = local.messages()
        let setup = wire.filter { $0["method"] as? String != "session/prompt" }
        let setupText = String(describing: setup)
        expectACP(!setupText.contains(note) && !setupText.contains(memory) && !setupText.contains(prompt), "\(name) 协商不含备注、索引或任务材料")
        let sent = wire.filter { $0["method"] as? String == "session/prompt" }
        if accept {
            let text = String(describing: sent)
            expectACP(success != nil && failure == nil && sent.count == 1 && text.contains(prompt)
                      && (resume || (text.contains(note) && text.contains(memory))), "\(name) 仅在确认后发送一次")
        } else {
            expectACP(success == nil && failure?.unattendedBlock == agent.unattendedBlockedReason && sent.isEmpty,
                      "\(name) 权限未确认时不发送并明确换服务")
        }
        success?.close()
        local.finish()
    }

    for setting in ["auto", "full"] {
        defaults.setVolatileDomain(["agentPermission": setting, "agentNotes": note], forName: domain)
        expectACP(ACPEnvironment.childEnvironment(agent: .codex, node: nil, profile: .unattended)["INITIAL_AGENT_MODE"] == "read-only",
                  "后台进程初始权限不继承 \(setting)")
        expectACP(ACPEnvironment.childEnvironment(agent: .codex, node: nil, profile: .agent)["INITIAL_AGENT_MODE"]
                  == (setting == "full" ? "agent-full-access" : "agent"), "前台进程保持 \(setting)")
        for agent: RewriteAgent in [.codex, .claude] {
            let target = agent == .codex ? "read-only" : "default"
            let other = agent == .codex ? "agent-full-access" : "bypassPermissions"
            let choices = [target, other, "auto"]
            let initial = ["configOptions": options(other, include: choices)]
            let verified = ["configOptions": options(target, include: choices)]
            let prefix = "\(agent) 前台 \(setting)"
            let prefs = ACPAgentPrefs(model: "fixture", effort: "high")
            expectACP(prefs.afterModel(agent, current: "fixture").last?.values.first == ACPAgentPrefs.modes(agent, setting).first,
                      "\(prefix) 普通会话保持偏好")
            flow(agent, prefix + " 任务", initial: initial, changes: [(target, ["result": verified])], accept: true)
            flow(agent, prefix + " 整理", initial: verified, privateDirectory: true, accept: true)
            flow(agent, prefix + " 接回时服务未切换", initial: initial, changes: [(target, ["result": initial])],
                 resume: true, privateDirectory: true, accept: false)
        }
    }
    let safe = options("read-only", include: ["read-only", "auto"])
    let unsafe = options("auto", include: ["read-only", "auto"])
    let initial = ["configOptions": unsafe]
    flow(.codex, "接回并重新核对", initial: initial, changes: [("read-only", ["result": ["configOptions": safe]])],
         resume: true, accept: true)
    flow(.codex, "服务缺少模式", initial: [:], accept: false)
    flow(.codex, "目标不在可选项", initial: ["configOptions": options("auto", include: ["auto"])], accept: false)
    flow(.codex, "声明模式与可选项冲突", initial: ["configOptions": options("read-only", include: ["auto"])], accept: false)
    flow(.codex, "冲突的配置", initial: ["configOptions": safe + unsafe], accept: false)
    flow(.codex, "服务拒绝设置", initial: initial, changes: [("read-only", ["error": ["code": -1, "message": "拒绝"]])], accept: false)
    flow(.codex, "未回传模式", initial: initial, changes: [("read-only", ["result": [:]])], accept: false)
    flow(.codex, "协商期间有冲突通知", initial: initial, changes: [("read-only", ["result": ["configOptions": safe]])],
         notified: "auto", accept: false)
    let model = ACPAgentPrefs.load(.codex).model
    let models: [[String: Any]] = [["id": "model", "category": "model", "currentValue": "old", "options": [["value": model]]]]
    flow(.codex, "切模型后模式被重置", initial: ["configOptions": models + safe],
         changes: [(model, ["result": initial]), ("read-only", ["result": initial])], accept: false)
    flow(.codex, "切模型的回应缺少状态", initial: ["configOptions": models + safe], changes: [(model, ["result": [:]])], accept: false)
    let old: [String: Any] = ["modes": ["currentModeId": "auto", "availableModes": [["id": "auto"], ["id": "default"]]]]
    flow(.kimi, "旧接口空回应", initial: old, changes: [("default", ["result": [:]])], accept: false)
    flow(.agy, "旧接口明确通知", initial: old, changes: [("default", ["result": [:]])], notified: "default", accept: true)
    flow(.agy, "未知模式", initial: [:], resume: true, accept: false)
    for agent: RewriteAgent in [.dsh, .pi] { flow(agent, agent.displayName, initial: [:], accept: false) }
}

private extension ACPRewriter {
    static func checkTemporaryClient() -> ACPRewriter { ACPRewriter() }
    func checkFilterConnection(agent: RewriteAgent, wire: FileHandle) -> ACPAgentConnection {
        let conn = connection(for: agent)
        conn.checkReady(wire)
        return conn
    }
}

private extension ACPEnvironment {
    /// 给临时目录里的空文件预置版本，让依赖检查走到缺少适配器的分支。沙箱禁止运行实际的 Node。
    static func checkMissingService(root: URL, directory: ACPPrivateDirectory) throws {
        let bin = URL(fileURLWithPath: home).appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let path = bin.appendingPathComponent("node").path
        guard FileManager.default.createFile(atPath: path, contents: Data(), attributes: [.posixPermissions: 0o700]) else { exit(2) }
        let original = nodeCache
        defer { setupQueue.sync { nodeCache = original } }
        let info = NodeInfo(path: path, version: "v24.0.0", major: 24)
        guard let stamp = NodeStamp(path), stamp.size == 0 else { exit(2) }
        nodeCache[path] = (stamp, info)
        guard findNode(minMajor: 18)?.path == path, let pkg = RewriteAgent.codex.package,
              findAdapter(pkg, node: info) == nil else {
            print("缺依赖测试需要隔离的 HOME 和可探测的空 Node 文件")
            exit(2)
        }
        let client = ACPRewriter.checkTemporaryClient()
        let prior = ACPRewriter.allowsAutomaticInstall
        defer { ACPRewriter.allowsAutomaticInstall = prior }
        for global in [true, false] {
            ACPRewriter.allowsAutomaticInstall = global
            for kind in ["自动任务", "整理", "条件筛选"] {
                var reply: Error?
                if kind == "条件筛选" {
                    client.judge(prompt: "未发送的命中条目", agent: .codex) { if case .failure(let e) = $0 { reply = e } }
                } else {
                    client.startAgentSession(agent: .codex, cwd: root, privateDirectory: kind == "整理" ? directory : nil,
                                             unattended: kind == "自动任务") {
                        if case .failure(let e) = $0 { reply = e }
                    }
                }
                let end = Date().addingTimeInterval(2)
                while reply == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                let why = (reply as? ACPRewriteError)?.unattendedBlock
                expectACP(why?.contains("准备本机服务") == true, "\(kind) 缺少依赖时明确提示，不进入安装（全局自动安装 \(global)）")
            }
        }
    }
}

/// 条件任务的快速筛选在完整 Agent 会话之前，不能通过该入口提前发送筛选条件。
private func checkFilter(root: URL) throws {
    func run(_ agent: RewriteAgent, initial: String?, accepted: Bool) throws {
        let file = root.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        let client = ACPRewriter.shared
        let conn = client.q.sync { client.checkFilterConnection(agent: agent, wire: out) }
        func packets() -> [[String: Any]] {
            client.q.sync {
                (try! Data(contentsOf: file)).split(separator: 10).map {
                    try! JSONSerialization.jsonObject(with: $0) as! [String: Any]
                }
            }
        }
        let item = "TEST-PRIVATE-HIT"
        var verdict: Result<String, Error>?
        client.judge(prompt: item, agent: agent, timeout: 1) { verdict = $0 }
        let first = packets()
        if let first = first.first {
            expectACP(first["method"] as? String == "session/new" && !String(describing: first).contains(item), "先核对条件筛选服务，不含条目")
            let options: [[String: Any]] = initial.map { [["id": "mode", "currentValue": $0, "options": [["value": $0]]]] } ?? []
            client.q.sync {
                conn.checkInput(["id": first["id"]!, "result": ["sessionId": "filter", "configOptions": options]])
            }
        } else { expectACP(agent.unattendedMode == nil, "不支持自动执行时不发出筛选请求") }
        let sent = packets().filter { $0["method"] as? String == "session/prompt" }
        if let request = sent.first {
            client.q.sync {
                conn.checkInput(["method": "session/update", "params": ["sessionId": "filter",
                    "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "OK"]]]])
                conn.checkInput(["id": request["id"]!, "result": ["stopReason": "end_turn"]])
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if accepted {
            expectACP(sent.count == 1 && String(describing: sent).contains(item) && (try? verdict?.get()) == "OK", "确认后按原快速模型筛选")
        } else {
            var why: String?
            if case .failure(let error) = verdict { why = (error as? ACPRewriteError)?.unattendedBlock }
            expectACP(why == agent.unattendedBlockedReason && sent.isEmpty && !String(describing: packets()).contains(item),
                      "\(agent) 无法核对模式时不发送命中条目")
        }
    }
    try run(.pi, initial: nil, accepted: false)
    try run(.dsh, initial: nil, accepted: false)
    try run(.codex, initial: nil, accepted: false)
    try run(.claude, initial: "bypassPermissions", accepted: false)
    try run(.codex, initial: "read-only", accepted: true)
    try run(.claude, initial: "default", accepted: true)
}

private func checkReconnection(root: URL, scope: DreamScope) {
    let saved = ACPRewriter.agentMCP
    defer { ACPRewriter.agentMCP = saved }
    for (task, missing, mode, allow) in [(false, true, "agent-full-access", false), (false, false, "agent-full-access", true),
                                          (true, false, "read-only", true), (true, false, "agent-full-access", false)] {
        let key = "original-key"
        let local = LocalProtocol(root: root, scope: scope, key: task ? nil : key, task: task)
        var errors: [String] = []
        local.session.onEvent = { if case .error(let why) = $0 { errors.append(why) } }
        ACPRewriter.agentMCP = (entry: { candidate in
            expectACP(!task && candidate == key, "只在前台接回同一工具 key")
            return missing ? nil : ["name": "fixture"]
        }, revoke: { _ in }, guide: "fixture")
        local.q.sync { local.connection.checkDisconnect(local.session.id, wire: local.out) }
        local.session.send("pending instruction")
        let request = local.messages().first
        expectACP(request?["method"] as? String == "session/load", "排队时先接回会话")
        local.q.sync {
            let options: [[String: Any]] = [["id": "mode", "currentValue": mode, "options": [["value": mode]]]]
            local.connection.checkInput(["id": request?["id"] ?? -1, "result": ["configOptions": options]])
        }
        local.drain()
        let prompts = local.messages().filter { $0["method"] as? String == "session/prompt" }
        expectACP(prompts.count == (allow ? 1 : 0), "只在工具或权限仍满足条件时回放一次")
        if !allow {
            expectACP(errors.contains(where: { $0.contains(task ? "未确认后台权限模式" : "指令未发送") }),
                      "接回后无法发送的具体原因可见")
        }
        local.finish()
    }
}

private func checkTaskDirectory(root: URL, scope: DreamScope) {
    let saved = ACPRewriter.agentMCP
    defer { ACPRewriter.agentMCP = saved }
    let key = "old"
    for listed in [false, true] {
        let local = LocalProtocol(root: root, scope: scope, key: key)
        var fresh: String?, errors = [String](), ready = [Bool]()
        var revoked = Set<String>()
        ACPRewriter.agentMCP = (entry: { candidate in
            fresh = candidate
            return ["name": "fixture"]
        }, revoke: { _ = revoked.insert($0) }, guide: "fixture")
        local.session.onEvent = { if case .error(let why) = $0 { errors.append(why) } }
        local.session.requireListedTool(timeout: 0.02, seen: { $0 == key || (listed && $0 == fresh) }) {
            ready.append($0)
        }
        local.drain(until: { !ready.isEmpty })
        expectACP(ready == [true] && local.messages().isEmpty, "工具可用检查不发送假问题")
        local.q.sync { local.connection.checkDisconnect(local.session.id, wire: local.out) }
        local.session.send("pending task")
        let request = local.messages().first
        expectACP(request?["method"] as? String == "session/load" && revoked.contains(key) && fresh != nil && fresh != key,
                  "任务连接重启必须更换入口")
        local.q.sync {
            let options: [[String: Any]] = [["id": "mode", "currentValue": "default", "options": [["value": "default"]]]]
            local.connection.checkInput(["id": request?["id"] ?? -1, "result": ["configOptions": options]])
        }
        func prompted() -> [[String: Any]] { local.messages().filter { $0["method"] as? String == "session/prompt" } }
        local.drain(until: { listed ? !prompted().isEmpty : !errors.isEmpty })
        let prompts = prompted()
        expectACP(prompts.count == (listed ? 1 : 0), "仅在新会话已取得创建工具时重放一次")
        if !listed {
            expectACP(errors.contains { $0.contains("指令未发送") } && revoked.contains(fresh ?? ""),
                      "重连未取得目录时拒发、提示并回收新入口")
        }
        local.finish()
    }
    let local = LocalProtocol(root: root, scope: scope, key: key)
    var replies = [Bool]()
    local.session.requireListedTool(timeout: 0.01, seen: { _ in false }) { replies.append($0) }
    local.drain(until: { !replies.isEmpty })
    local.session.send("not available")
    local.drain()
    expectACP(replies == [false] && local.messages().isEmpty, "有入口但没有目录时超时也不发送")
    var published = false
    local.session.requireListedTool(timeout: 10, seen: { _ in published }) { replies.append($0) }
    local.q.sync { published = true }
    local.drain(until: { replies.count > 1 })
    expectACP(replies == [false, true] && local.messages().isEmpty, "异步收到目录后可继续，仍然不发送假问题")
    local.q.sync { published = false }
    local.session.send("tool lost")
    local.drain()
    expectACP(local.messages().isEmpty, "交付前刚刚失效的工具也不接受请求")
    local.finish()
}

private func protocolChecks() throws {
    guard let base = ProcessInfo.processInfo.environment["HOME"],
          base.hasPrefix("/private/tmp/tapkite-dream-acp-") || base.hasPrefix("/private/tmp/tapkite-dream-acp.")
            || base.contains("/build/native14/isolation33/Protocol-"),
          base.hasSuffix("/home"),
          URL(fileURLWithPath: ACPEnvironment.home).resolvingSymlinksInPath().path ==
            URL(fileURLWithPath: base).resolvingSymlinksInPath().path else {
        print("需要测试脚本创建的临时主目录")
        exit(2)
    }
    let home = URL(fileURLWithPath: base, isDirectory: true)
    let root = home.appendingPathComponent("local", isDirectory: true)
    let work = root.appendingPathComponent("round", isDirectory: true)
    let excluded = home.appendingPathComponent("未选项目", isDirectory: true)
    let allowed = root.appendingPathComponent("memory", isDirectory: true)
    let store = home.appendingPathComponent(".codex/sessions", isDirectory: true)
    for folder in [root, work, excluded, allowed, store] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    AgentMemory.root = root
    ACPRewriter.agentMemory = (AgentMemory.located, AgentMemory.guide)   // 应用里由 AppWiring 接上
    guard let directory = ACPPrivateDirectory(work) else { exit(2) }
    let scope = DreamScope(allowed: [allowed.path], root: root.path, home: home.path, offLimits: [excluded.path], privateDirectory: directory)
    var normal = scope
    normal.privateDirectory = nil
    let external = excluded.appendingPathComponent("示例.md")
    let file = work.appendingPathComponent("agents.md")
    let link = root.appendingPathComponent("alias")
    try "演示".write(to: external, atomically: true, encoding: .utf8)
    try "演示".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: excluded)

    let child = excluded.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("nested"), withDestinationURL: child)
    let s = LocalProtocol(root: root, scope: scope, key: "offline")
    s.request(10, "read", ["path": file.path])
    s.begin()
    s.request(11, "read", ["file_path": file.path])
    s.request(12, "read", ["path": "~/.claude/projects/fixture"])
    s.request(13, "read", ["notebook_path": external.path])
    s.request(14, "search", ["query": "示例"], extra: ["locations": [["path": file.path], ["path": external.path]]])
    s.request(15, "think", ["action": ["files": [["path": external.path]]]])
    s.request(16, "read", ["path": "memory/../../未选项目/示例.md"])
    s.request(17, "read", ["path": link.appendingPathComponent("示例.md").path])
    s.request(18, "read", ["path": file.path], options: ["allow_always"])
    s.request(19, "read", ["path": file.path], options: ["allow_always", "reject_always"])
    s.request(20, "fetch", ["url": "https://example.invalid/about"])
    s.request(21, "fetch", ["url": "https://example.invalid/more"])
    s.update(22, ["kind": "search", "locations": [["path": external.path]]])
    s.request(22, "search", ["pattern": "示例"])
    s.request(23, "search", ["action": ["queries": ["示例", store.path]]])
    s.request(24, "read", ["path": external.absoluteString])
    s.request(25, "read", ["path": file.path], title: "mcp.tapkite.tapkite_canvas_preview")
    s.request(26, "search", ["query": "示例"], title: "mcp.tapkite.tapkite_task_list")
    s.request(27, "read", ["path": file.path], extra: ["_meta": ["claudeCode": ["toolName": "mcp__tapkite__tapkite_canvas_preview"]]])
    s.request(28, "think", ["query": "select:Read"])
    s.request(29, "edit", ["file_path": allowed.appendingPathComponent("new.md").path])
    s.request(30, "execute", ["command": "date"])
    s.request(31, "read", ["path": file.path], options: ["allow_session", "reject_once"])
    s.request(32, "read", ["path": file.path], options: ["allow_once", "allow_once", "reject_once"])
    s.request(33, "search", ["pattern": "示例", "path": allowed.path])
    s.request(34, "edit", ["file_path": allowed.appendingPathComponent("new.md").path], extra: ["locations": [["path": external.path]]])
    s.request(35, "read", ["path": root.appendingPathComponent("../.codex/sessions/fixture").path])
    s.request(36, "read", ["path": external.path.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")])
    s.request(37, "read", ["path": "nested/../示例.md"])
    s.request(38, "read", ["path": "alias/未出现.md"])
    s.request(39, "think", ["action": ["filePaths": ["nested/../示例.md"]]])
    s.drain()
    s.outcome(10, "cancelled", "开始前不放行")
    for i in [11, 20, 28, 29, 30, 33] { s.outcome(i, "allow_once", "合法操作 \(i)") }
    for i in [12, 13, 14, 15, 16, 17, 21, 22, 23, 24, 34, 35, 36, 37, 38, 39] { s.outcome(i, "reject_once", "受限操作 \(i)") }
    for i in [18, 19, 25, 26, 27, 32] { s.outcome(i, "cancelled", "不能授权的请求 \(i)") }
    s.outcome(31, "reject_once", "只有长期授权可选时拒绝一次")
    expectACP(s.meter.steps == 1, "联网请求走原有核实预算")
    expectACP(s.mainOnly && [.read, .search, .think, .fetch, .edit, .execute].allSatisfy(s.asked.contains), "六类操作都到主线程审批")

    s.holdNext = true
    s.request(40, "read", ["path": file.path])
    s.drain()
    expectACP(s.held != nil, "取消前确有正在等待的权限请求")
    s.session.cancel()
    s.request(41, "read", ["path": file.path])
    s.request(42, "fetch", ["url": "https://example.invalid"])
    s.request(43, "think", [:], title: "mcp.tapkite.tapkite_canvas_preview")
    s.request(44, "edit", ["path": file.path])
    s.held?("allow_once")
    s.drain()
    for i in 40...44 { s.outcome(i, "cancelled", "取消后收到或返回的请求 \(i)") }
    expectACP(s.messages().contains { $0["method"] as? String == "session/cancel" }, "发送了取消指令")
    s.session.close()
    s.request(45, "read", ["path": file.path], options: ["allow_always", "reject_always"])
    s.drain()
    s.outcome(45, "cancelled", "会话关闭后不留下永久偏好")
    s.finish()

    let ordinary = LocalProtocol(root: root, scope: normal, key: "regular")
    ordinary.begin()
    ordinary.request(50, "read", ["path": external.path])
    ordinary.request(51, "read", ["path": file.path], title: "mcp.tapkite.tapkite_canvas_preview")
    ordinary.request(52, "execute", ["command": "date"], title: "mcp.tapkite.tapkite_task_list")
    ordinary.drain()
    for i in 50...52 { ordinary.outcome(i, "allow_once", "普通会话原有授权 \(i)") }
    expectACP(ordinary.asked.isEmpty, "普通会话不增加确认")
    expectACP(!ordinary.session.needsReopen, "普通会话可继续使用")
    ordinary.finish()
    expectACP(ordinary.session.needsReopen, "关闭后不能继续使用已失效的卡片会话")
    checkSubagentUpdates(root: root, scope: normal)

    let lost = LocalProtocol(root: root, scope: normal)
    lost.q.sync { lost.connection.sessionExitHandlers[lost.session.id]?(nil) }
    expectACP(lost.session.needsReopen, "进程永久失效时重新建会话")
    lost.finish()
    let recoverable = LocalProtocol(root: root, scope: normal)
    recoverable.q.sync {
        recoverable.connection.checkLoadSupport()
        recoverable.connection.sessionExitHandlers[recoverable.session.id]?(ACPProcessExit(code: 1, signaled: false, pgid: 0))
    }
    expectACP(!recoverable.session.needsReopen, "能自动接回的临时退出不丢原会话")
    recoverable.finish()

    let task = LocalProtocol(root: root, scope: normal, task: true)
    var checks = 0, cancelledByMode = false
    task.session.onPermission = { req, reply in
        checks += 1
        reply(req.options.first { $0.kind == "allow_once" }?.id ?? "allow_always")
    }
    task.session.onEvent = { event in
        if case .error(let why) = event { cancelledByMode = why == RewriteAgent.codex.unattendedBlockedReason }
    }
    task.begin()
    task.request(55, "read", ["path": file.path])
    task.request(56, "read", ["path": file.path], options: ["allow_always", "reject_once"])
    task.request(57, "edit", ["file_path": file.path], options: ["allow_always", "reject_always"])
    task.drain()
    expectACP(checks == 3, "自动任务所有请求都经过任务审批")
    task.outcome(55, "allow_once", "自动任务单次审批")
    task.outcome(56, "reject_once", "自动任务绝不写入长期授权")
    task.outcome(57, "cancelled", "自动任务绝不写入长期拒绝")
    task.q.sync {
        task.connection.checkInput(["method": "session/update", "params": ["sessionId": "fixture", "update":
            ["sessionUpdate": "current_mode_update", "currentModeId": "agent-full-access"]]])
    }
    task.request(58, "read")
    task.drain()
    task.outcome(58, "cancelled", "模式改变后不再放行")
    task.session.send("不能再发")
    task.drain()
    expectACP(cancelledByMode && task.messages().filter { $0["method"] as? String == "session/prompt" }.count == 1
        && task.messages().contains { $0["method"] as? String == "session/cancel" }, "模式丢失时停止、不回放后续指令")
    task.finish()

    // 只向本地文件写协议数据。模拟建会话时的保留标志和收尾时实际有没有记录。
    func disposal(keep: Bool, recorded: Bool, delete: Bool, close: Bool, expected: [String]) {
        let local = LocalProtocol(root: root, scope: scope)
        let sid = local.session.id
        local.q.sync {
            local.connection.checkDisposalSupport(delete: delete, close: close)
            local.connection.keptSessions.insert("older-session")
            if keep { local.connection.keptSessions.insert(sid) }
        }
        local.session.close()
        // 保留模式未能落记录时，走本地替身的删除入口，避免接触真实 ACPRewriter。
        local.q.sync {
            if keep && !recorded { local.connection.deleteStoredSession(sid) }
            expectACP(local.connection.keptSessions.contains(sid) == recorded, "保留列表仅留下有记录的本轮会话")
            expectACP(local.connection.keptSessions.contains("older-session"), "旧会话仍保留")
        }
        local.finish()
        let messages = local.messages()
        expectACP(messages.compactMap { $0["method"] as? String } == expected, "仅按后端能力清理一次 \(expected)")
        expectACP(messages.allSatisfy { ($0["params"] as? [String: Any])?["sessionId"] as? String == sid }, "清理请求仅针对本轮会话")
    }
    disposal(keep: false, recorded: false, delete: true, close: true, expected: ["session/delete"])
    disposal(keep: false, recorded: false, delete: false, close: true, expected: ["session/close"])
    disposal(keep: false, recorded: false, delete: false, close: false, expected: [])
    disposal(keep: true, recorded: false, delete: true, close: true, expected: ["session/close", "session/delete"])
    disposal(keep: true, recorded: false, delete: false, close: true, expected: ["session/close"])
    disposal(keep: true, recorded: true, delete: true, close: true, expected: ["session/close"])

    let missing = LocalProtocol(root: root, scope: scope)
    missing.session.onPermission = nil
    missing.begin()
    missing.request(60, "read", ["path": file.path])
    missing.drain()
    missing.outcome(60, "reject_once", "没有审批回调时拒绝一次")
    missing.finish()

    let held = LocalProtocol(root: root, scope: scope)
    held.begin()
    held.holdNext = true
    held.request(62, "read", ["path": file.path])
    held.drain()
    expectACP(held.held != nil, "模拟已决定、仍在排队的回复")
    held.q.suspend()
    held.held?("allow_once")
    held.session.cancel()
    held.q.resume()
    held.drain()
    held.outcome(62, "cancelled", "已排队的授权回复在撤回后不再发出")
    held.finish()

    let dev = LocalProtocol(root: root, scope: scope, agent: .claude)
    dev.begin()
    dev.request(70, "read", ["file_path": file.path], title: "Read")
    dev.request(71, "read", ["file_path": external.path], title: "Read")
    dev.request(72, "think", ["cwd": excluded.path, "files": ["示例.md"]])
    dev.request(73, "search", ["pattern": "a", "workdir": root.path, "paths": [file.path, link.appendingPathComponent("示例.md").path]])
    dev.request(74, "think", ["path": "~/.codex/sessions/示例"])
    dev.request(75, "think", ["query": "示例"], extra: ["_meta": ["is_mcp_tool_call": true]])
    dev.request(76, "switch_mode", [:])
    dev.request(77, "fetch", ["query": "摘要"])
    dev.request(78, "fetch", ["url": "https://example.invalid"])
    dev.request(79, "read", ["path": "/private/tmp/example", "command": "git push"])
    dev.request(80, "read", ["path": "alias/示例.md"])
    dev.request(81, "read", ["path": "$HOME/未选项目/示例.md"])
    dev.request(82, "read", ["path": external.path], title: "Read", extra: ["_meta": ["claudeCode": ["toolName": "Read"]]])
    dev.request(83, "read", ["path": file.path], title: "Read", extra: ["_meta": ["claudeCode": ["toolName": "Read"]]])
    dev.request(84, "read", [:], title: "Read")
    dev.request(85, "read", [:], title: "Read file '\(file.path)'")
    dev.drain()
    for i in [70, 77, 83, 85] { dev.outcome(i, "allow_once", "Claude 合法单次授权 \(i)") }
    for i in [71, 72, 73, 74, 78, 79, 80, 81, 82, 84] { dev.outcome(i, "reject_once", "Claude 受限请求 \(i)") }
    for i in [75, 76] { dev.outcome(i, "cancelled", "不向整理提供未授权能力 \(i)") }
    dev.finish()

    // 只观察真实建会话消息，不执行远程请求。空 .git 目录避免触发记忆仓库初始化。
    try FileManager.default.createDirectory(at: AgentMemory.memoryDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let registered = ACPRewriter.agentMCP, oldTools = ACPRewriter.extraAllowedTools
    defer { ACPRewriter.agentMCP = registered; ACPRewriter.extraAllowedTools = oldTools }
    var keys = 0
    ACPRewriter.agentMCP = (entry: { _ in keys += 1; return ["name": "tapkite", "type": "http", "url": "https://example.invalid"] },
                            revoke: { _ in }, guide: "本地测试工具标记")
    ACPRewriter.extraAllowedTools = ["mcp__tapkite__fixture"]
    try checkModes(root: root, ordinary: normal, dream: scope)
    try ACPEnvironment.checkMissingService(root: root, directory: directory)
    try checkFilter(root: root)
    checkReconnection(root: root, scope: normal)
    checkTaskDirectory(root: root, scope: normal)
    for agent: RewriteAgent in [.claude, .codex] {
        let start = LocalProtocol(root: root, scope: scope, agent: agent)
        start.q.sync {
            start.connection.createAgentSession(cwd: root, mcpKey: "old", privateDirectory: directory) { _ in }
        }
        let message = start.messages().first { $0["method"] as? String == "session/new" }
        let params = message?["params"] as? [String: Any]
        expectACP((params?["mcpServers"] as? [Any])?.isEmpty == true && keys == 0, "\(agent) 不注册本地工具")
        if agent == .claude {
            let meta = params?["_meta"] as? [String: Any]
            let options = (meta?["claudeCode"] as? [String: Any])?["options"] as? [String: Any]
            expectACP(options != nil && options?["allowedTools"] == nil, "Claude 不附加永久白名单")
            let guide = (options?["systemPrompt"] as? [String: Any])?["append"] as? String
            expectACP(guide?.isEmpty == true && options?["permissionMode"] as? String == "default", "后台先确认权限，不提前传说明")
            expectACP(options?["additionalDirectories"] as? [String] == directory.paths, "仅保留本轮目录")
        }
        // 会话刚建好、路由尚未挂上，或重新连接等待旧会话返回期间，只有持久选项时也只能取消。
        if agent == .claude, let rid = message?["id"] {
            start.q.sync {
                let connection = start.connection
                func pending(_ id: Int, _ sid: String) {
                    let params: [String: Any] = ["sessionId": sid, "toolCall": ["toolCallId": "read", "kind": "read"],
                                                 "options": [["optionId": "forever", "kind": "reject_always"]]]
                    connection.checkInput(["id": id, "method": "session/request_permission", "params": params])
                }
                connection.checkInput(["id": rid, "result": ["sessionId": "created"]])
                pending(90, "created")
                connection.checkLoadSupport()
                connection.createAgentSession(cwd: root, resume: "returning", privateDirectory: directory) { _ in }
                pending(91, "returning")
            }
            start.outcome(90, "cancelled", "已知新会话标识，等待绑定")
            start.outcome(91, "cancelled", "接回期间的迟到请求")
        }
        start.finish()
    }
    let start = LocalProtocol(root: root, scope: normal)
    start.q.sync {
        start.connection.createAgentSession(cwd: root) { _ in }
    }
    expectACP(keys == 1, "普通会话仍注册本地工具")
    start.finish()

    let invalid = LocalProtocol(root: root, scope: scope)
    invalid.begin()
    try FileManager.default.moveItem(at: work, to: root.appendingPathComponent("moved"))
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    invalid.request(61, "read", ["path": file.path])
    invalid.drain()
    invalid.outcome(61, "cancelled", "临时目录被替换")
    invalid.finish()
}

try protocolChecks()
print("整理 ACP 协议回归 \(passedChecks) 过 / \(failedChecks) 失败")
exit(failedChecks == 0 ? 0 : 1)
