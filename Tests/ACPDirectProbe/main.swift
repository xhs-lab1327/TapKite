// ACPDirectProbe — 自带 ACP 的命令行（Antigravity / Kimi Code / DeepSeek Harness）真实联调：会真的调用本机装的那个命令、用它登录的账号
//   swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift \
//     Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Tests/ACPDirectProbe/main.swift -o build/acp-direct-probe
//   ./build/acp-direct-probe agy        （或 kimi / dsh；加 rewrite / agent 只测其一）
// 测三件事：改写（不动手、只出文字）、AI 模式的意图判断、完整 Agent 会话（TapKite 的说明带没带到：让它出一张决策卡）
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let only = Set(args).intersection(["rewrite", "agent", "models", "resume"])
guard let agent = args.compactMap({ RewriteAgent(rawValue: $0) }).first else {
    print("用法：acp-direct-probe <agy|kimi|dsh|pi> [rewrite] [agent] [models]\n      acp-direct-probe <claude|codex|agy|kimi|dsh|pi> resume"); exit(2)
}

// resume：会话留着、停掉进程（当成应用重启了）、再接回来，看它还记不记得。Claude Code / Codex 也能测
if only.contains("resume") {
    var failed = 0
    func check(_ ok: Bool, _ what: String) { print((ok ? "✓ " : "✗ ") + what); if !ok { failed += 1 } }
    func wait(_ timeout: TimeInterval, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        return done()
    }
    func open(resume: String?) -> Result<AgentSession, Error>? {
        var r: Result<AgentSession, Error>?
        ACPRewriter.shared.startAgentSession(agent: agent, cwd: cwd, resume: resume, keep: true) { r = $0 }
        _ = wait(150) { r != nil }
        return r
    }
    func ask(_ session: AgentSession, _ text: String) -> (message: String, end: String?) {
        var message = "", end: String?
        session.onPermission = { _, reply in reply(nil) }
        session.onEvent = { ev in
            switch ev {
            case .message(let m): message = m
            case .turnEnded(let r): end = r
            case .error(let e): end = "错误：" + e
            default: break
            }
        }
        session.send(text)
        _ = wait(180) { end != nil }
        return (message, end)
    }
    ACPRewriter.agentMemory = (AgentMemory.located, AgentMemory.guide)   // 应用里由 AppWiring 接上
    let cwd = AgentMemory.workDir   // 探针默认用临时的 ~/tapkite 替身，不碰用户真的那个
    try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
    print("=== \(agent.displayName)：留着会话、重启后接回来 ===")
    guard case .success(let first)? = open(resume: nil) else { print("✗ 建会话失败"); exit(1) }
    let sid = first.id
    let word = "蓝莓" + String(Int.random(in: 1000...9999))
    let a = ask(first, "记住这个暗号：\(word)。这句只回答三个字：记住了")
    check(a.end == "end_turn", "第一句（让它记住暗号 \(word)）：\(a.message.prefix(40))")
    first.close()
    _ = wait(3) { false }
    ACPRewriter.shared.shutdown(grace: 3)         // 进程都停掉：相当于应用退出了
    _ = wait(2) { false }
    let t0 = Date()
    switch open(resume: sid) {
    case .success(let again)?:
        check(again.id == sid, "接回来了（\(Int(Date().timeIntervalSince(t0) * 1000))ms，同一个会话 id）")
        let b = ask(again, "刚才让你记住的暗号是什么？只回答暗号本身")
        check(b.message.contains(word), "它还记得：\(b.message.prefix(60))")
        again.close()
    case .failure(let e)?: check(false, "接不回来：\(e.localizedDescription)")
    case nil: check(false, "接回来超时")
    }
    if case .success(let ghost)? = open(resume: UUID().uuidString.lowercased()) {
        check(false, "不存在的会话居然接上了（它会是个空会话）"); ghost.close()
    } else {
        check(true, "不存在的会话：接不回来（TapKite 会另开一个、带上文字记录）")
    }
    ACPRewriter.shared.forgetSession(agent: agent, sessionId: sid)     // 测完把留着的会话删掉
    _ = wait(4) { false }
    ACPRewriter.shared.shutdown(grace: 3)
    print(failed == 0 ? "全部通过" : "\(failed) 项没通过")
    exit(failed == 0 ? 0 : 1)
}

guard let direct = agent.direct else { print("这几项只测自带命令行的后端（agy / kimi / dsh / pi）"); exit(2) }
var failed = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "✓ " : "✗ ") + what); if !ok { failed += 1 } }
func wait(_ timeout: TimeInterval, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    return done()
}

print("=== \(agent.displayName)（\(agent.executablePath ?? "没装") \(direct.args.joined(separator: " "))）===")
guard agent.executablePath != nil else { print("✗ 本机没找到 \(direct.command)"); exit(1) }

// models：只测后台提前学可选的模型（不调模型）
if only.contains("models") {
    UserDefaults.standard.removeObject(forKey: "acpOptionCatalog.\(agent.rawValue)")
    let t0 = Date()
    ACPRewriter.shared.learnDirectOptions(maxAge: 0, agents: [agent])
    _ = wait(120) { ACPOptionStore.learnedAt(agent).map { $0 > t0 } ?? false }
    let c = ACPOptionStore.catalog(for: agent)
    check(!c.models.isEmpty, "后台学到 \(c.models.count) 个模型 \(Int(Date().timeIntervalSince(t0) * 1000))ms · 跟随的是 \(c.followModel ?? "?") · 例：\(c.models.prefix(3).map(\.name).joined(separator: "、"))")
    _ = wait(8) { false }       // 等它把那个进程停掉
    ACPRewriter.shared.shutdown()
    print(failed == 0 ? "全部通过" : "\(failed) 项没通过")
    exit(failed == 0 ? 0 : 1)
}

if only.isEmpty || only.contains("rewrite") {
    var warm: Result<Void, Error>?
    let t0 = Date()
    ACPRewriter.shared.prewarm(agent: agent) { warm = $0 }
    _ = wait(120) { warm != nil }
    if case .failure(let e)? = warm { print("✗ 预热失败：\(e.localizedDescription)"); exit(1) }
    check(warm != nil, "预热（起进程 + initialize + 建备用 session）\(Int(Date().timeIntervalSince(t0) * 1000))ms · \(ACPRewriter.shared.status(for: agent))")

    var out: Result<String, Error>?
    let t1 = Date()
    ACPRewriter.shared.rewrite(text: "明天下午开会，你来不来", instruction: "改得礼貌一点", agent: agent, timeout: 60) { out = $0 }
    _ = wait(70) { out != nil }
    switch out {
    case .success(let s)?:
        check(s.contains("会") && !s.contains("```") && s.count < 80, "改写 \(Int(Date().timeIntervalSince(t1) * 1000))ms：\(s)")
    case .failure(let e)?: check(false, "改写失败：\(e.localizedDescription)")
    case nil: check(false, "改写超时")
    }

    var ai: Result<AIReply, Error>?
    let t2 = Date()
    ACPRewriter.shared.respond(utterance: "翻译成英文", fieldText: "我今天把那个bug修好了", agent: agent, timeout: 60) { ai = $0 }
    _ = wait(70) { ai != nil }
    switch ai {
    case .success(.rewrite(let s))?: check(s.lowercased().contains("bug"), "AI 模式判成改写 \(Int(Date().timeIntervalSince(t2) * 1000))ms：\(s)")
    case .success(.answer(let s))?: check(false, "AI 模式：该是改写，判成了回答：\(s.prefix(80))")
    case .failure(let e)?: check(false, "AI 模式失败：\(e.localizedDescription)")
    case nil: check(false, "AI 模式超时")
    }
    var ai2: Result<AIReply, Error>?
    ACPRewriter.shared.respond(utterance: "一年有几个季度", fieldText: nil, agent: agent, timeout: 60) { ai2 = $0 }
    _ = wait(70) { ai2 != nil }
    if case .success(.answer(let s))? = ai2 { check(s.contains("4") || s.contains("四"), "AI 模式判成回答：\(s.prefix(60))") }
    else { check(false, "AI 模式：问问题没判成回答（\(String(describing: ai2).prefix(120))）") }
}

if only.isEmpty || only.contains("agent") {
    let cwd = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tapkite-direct-probe", isDirectory: true)
    try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
    var started: Result<AgentSession, Error>?
    let t0 = Date()
    ACPRewriter.shared.startAgentSession(agent: agent, cwd: cwd) { started = $0 }
    _ = wait(120) { started != nil }
    guard case .success(let session)? = started else {
        if case .failure(let e)? = started { print("✗ 建 Agent 会话失败：\(e.localizedDescription)") } else { print("✗ 建 Agent 会话超时") }
        exit(1)
    }
    check(true, "Agent 会话建好 \(Int(Date().timeIntervalSince(t0) * 1000))ms · \(session.configLabel)")

    func turn(_ text: String, timeout: TimeInterval = 180) -> (message: String, tools: [String], end: String?, perms: Int) {
        var message = "", tools: [String] = [], end: String?, perms = 0
        session.onPermission = { req, reply in perms += 1; print("    （请求权限：\(req.title) → 拒绝）"); reply(nil) }
        session.onEvent = { ev in
            switch ev {
            case .message(let m): message = m
            case .toolCall(_, let title, _, let status, _, _, _): if status == "completed" || status == "failed" { tools.append(title) }
            case .turnEnded(let r): end = r
            case .error(let e): end = "错误：" + e
            default: break
            }
        }
        session.send(text)
        _ = wait(timeout) { end != nil }
        return (message, tools, end, perms)
    }

    let t1 = Date()
    let a = turn("周末去哪儿走走我拿不定主意。给我两个方案让我选，不用查任何东西，直接出。")
    print("    第 1 轮 \(Int(Date().timeIntervalSince(t1) * 1000))ms · 结束：\(a.end ?? "超时") · 工具 \(a.tools.count) 次 · 回答 \(a.message.count) 字")
    print("    ┌ " + a.message.prefix(700).replacingOccurrences(of: "\n", with: "\n    │ "))
    check(a.end == "end_turn", "第 1 轮正常结束")
    check(a.message.contains("```tapkite"), "TapKite 的说明带到了：回答里有 ```tapkite 卡片块")
    let ops = AICardStream().finish(a.message).ops
    var decision = false
    for op in ops { if case .put(let c) = op, c.isDecision { decision = true } }
    check(decision, "卡片块能解析成一张决策卡（\(ops.count) 条指令）")
    check(!a.message.contains("工作说明") , "没有把 TapKite 的说明当成用户的话来回应")

    let t2 = Date()
    let b = turn("在 \(cwd.path) 下建一个文件 hello.txt，内容是 hi。做完说一句。")
    print("    第 2 轮 \(Int(Date().timeIntervalSince(t2) * 1000))ms · 结束：\(b.end ?? "超时") · 工具：\(b.tools.joined(separator: " / ")) · 请求权限 \(b.perms) 次")
    print("    ┌ " + b.message.prefix(300).replacingOccurrences(of: "\n", with: "\n    │ "))
    check(b.end == "end_turn", "第 2 轮（要动手）正常结束")
    let made = FileManager.default.fileExists(atPath: cwd.appendingPathComponent("hello.txt").path)
    print("    文件\(made ? "建出来了" : "没建")（设置的权限档位：\(Settings.shared.agentPermission)；探针对权限请求一律拒绝）")
    check(!b.tools.isEmpty || b.perms > 0, "工具调用 / 权限请求有上报")
    session.close()
    try? FileManager.default.removeItem(at: cwd)
}

ACPRewriter.shared.shutdown()
print(failed == 0 ? "全部通过" : "\(failed) 项没通过")
exit(failed == 0 ? 0 : 1)
