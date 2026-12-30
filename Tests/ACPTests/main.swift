// ACPTests — ACP 改写后端真实联调（会真的调用本机已登录的 Codex / Claude Code）
//   swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift \
//     Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Tests/ACPTests/main.swift -o build/acp-tests && ./build/acp-tests
// --model-defaults 只测模型偏好，不启动适配器，不联网。
// 可选参数：codex / claude 只测其一；ai 只测 AI 模式（respond）；agent 只测完整能力 Agent 会话；--no-auth-test 跳过「未登录」模拟；
//   revive 只测 Agent 适配器被 kill -9 之后接回会话；steer 只测 Claude 写命令写到一半时插话（写到一半的那条从过程里拿掉）
import Foundation

/// Core.swift 的 Settings.customVoiceTrigger 引用了 ExternalVoice.swift 里的 VoiceTrigger，
/// 而 ExternalVoice 又依赖一串 UI/事件模块。本测试只编译 Core + ACPClient，所以放一个最小替身。
/// （若以后 VoiceTrigger 挪进 Core.swift，删掉这行即可）

setvbuf(stdout, nil, _IOLBF, 0)

struct Case { let name: String; let text: String; let instruction: String; let check: (String) -> String? }

func hasCJK(_ s: String) -> Bool { s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }

let cases: [Case] = [
    Case(name: "礼貌", text: "明天下午开会，你来不来", instruction: "改得礼貌一点") { out in
        if !out.contains("会") { return "应仍是关于开会的中文句子" }
        if out.hasPrefix("\"") || out.hasPrefix("“") || out.contains("```") { return "不应带引号/代码块" }
        return nil
    },
    Case(name: "翻译", text: "我今天把那个bug修好了然后部署到了测试环境", instruction: "翻译成英文") { out in
        if hasCJK(out) { return "译文里不应再有中文" }
        if !out.lowercased().contains("bug") || !out.lowercased().contains("test") { return "译文应包含 bug / test" }
        return nil
    },
    Case(name: "待办", text: "买牛奶 取快递 给妈妈打电话", instruction: "整理成三条编号的待办") { out in
        let lines = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count != 3 { return "应为 3 行，实际 \(lines.count) 行" }
        for k in ["牛奶", "快递", "妈妈"] where !out.contains(k) { return "缺少「\(k)」" }
        if !(lines[0].hasPrefix("1") && lines[2].hasPrefix("3")) { return "应带 1/2/3 编号" }
        return nil
    },
]

var failures: [String] = []
var notes: [String] = []
func say(_ s: String) { print(s) }
func ms(_ t: TimeInterval?) -> String { t.map { String(format: "%5dms", Int($0 * 1000)) } ?? "     -" }

let args = Set(CommandLine.arguments.dropFirst())
let onlyCodex = args.contains("codex"), onlyClaude = args.contains("claude"), onlyAI = args.contains("ai"), onlyAgent = args.contains("agent")

func modelDefaultTests() {
    let suite = "TAPKITE-ACP-test-" + UUID().uuidString
    let d = UserDefaults(suiteName: suite)!
    defer { d.removePersistentDomain(forName: suite) }
    let k = ACPModelKeys.agent(.codex)
    func check(_ ok: Bool, _ label: String) {
        say((ok ? "  ✓ " : "  ✗ ") + label)
        if !ok { failures.append(label) }
    }
    let pref = ACPAgentPrefs.load(.codex, defaults: d)
    func effort(_ preferences: ACPAgentPrefs, active: String?) -> [String]? {
        preferences.afterModel(.codex, current: active).first { $0.ids.contains("reasoning_effort") }?.values
    }
    check(pref.desiredModel.first?.values == ["gpt-6.3-astra"] &&
          effort(pref, active: "gpt-6.3-astra") == ["high"], "Codex 默认执行模型 Astra 6.3 生效后请求 high")
    check(effort(pref, active: "gpt-6.1-terra") == nil, "切换模型失败时保留实际模型的强度")
    check(effort(pref, active: nil) == nil, "适配器未报告当前模型时不强制使用 high")
    d.set("", forKey: k.model)
    d.set("", forKey: k.effort)
    let empty = ACPAgentPrefs.load(.codex, defaults: d)
    check(empty.model == pref.model && effort(empty, active: pref.model) == ["high"], "显式选回默认与首次使用相同")
    d.set("high", forKey: k.effort)
    check(effort(ACPAgentPrefs.load(.codex, defaults: d), active: "gpt-6.1-terra") == ["high"], "显式选择 high 后其它模型也保留该强度")
    d.set("medium", forKey: k.effort)
    check(effort(ACPAgentPrefs.load(.codex, defaults: d), active: pref.model) == ["medium"], "默认模型保留手动指定的强度")
    d.set("gpt-6.1-terra", forKey: k.model)
    let custom = ACPAgentPrefs.load(.codex, defaults: d)
    check(custom.model == "gpt-6.1-terra" && custom.effort == "medium", "保留用户选择的模型和强度")
    d.removeObject(forKey: k.effort)
    check(effort(ACPAgentPrefs.load(.codex, defaults: d), active: custom.model) == nil, "其它模型继续跟随本机强度")
    let cat = ACPOptionCatalog(models: ["gpt-6.1-luna", "gpt-6.4-astra", "gpt-6.2-luna"].map { ACPChoice(value: $0, name: $0) })
    check(ACPModelKeys.defaultModel(.codex, fast: false, in: cat) == "gpt-6.3-astra", "执行默认固定版本，不依赖本地模型缓存")
    check(ACPModelKeys.defaultModel(.codex, fast: true, in: cat) == "gpt-6.2-luna" &&
          ACPModelKeys.fastDefault(.codex).effort == "low", "快速判断和改写仍用最新 Luna / low")
    let claude = ACPAgentPrefs.load(.claude, defaults: d)
    check(claude.model.isEmpty && claude.effort.isEmpty, "Claude 执行继续跟随本机配置")
}

// MARK: - 1. 输出清理（纯函数）

func unitTests() {
    say("=== 输出清理 cleanOutput ===")
    let t: [(String, String, String)] = [
        ("```\nHello world\n```", "你好世界", "Hello world"),
        ("```text\n1. 买牛奶\n2. 取快递\n```", "x", "1. 买牛奶\n2. 取快递"),
        ("“请问您明天下午方便参加会议吗？”", "明天下午开会，你来不来", "请问您明天下午方便参加会议吗？"),
        ("「改好了」", "改", "改好了"),
        ("以下是改写后的文本：\n请问您明天方便吗？", "明天来吗", "请问您明天方便吗？"),
        ("译文：I fixed the bug.", "我修好了 bug", "I fixed the bug."),
        ("Here is the translation:\n\nI fixed the bug.", "我修好了 bug", "I fixed the bug."),
        ("请问您方便吗？\n\n（注：语气更委婉）", "你来不来", "请问您方便吗？"),
        ("=====原文开始=====\n好的\n=====原文结束=====", "好", "好的"),
        ("\"他说\"你好\"\"", "他说你好", "\"他说\"你好\"\""),          // 内部还有同种引号：不剥
        ("“保留”", "“保留”", "“保留”"),                           // 原文本身带引号：不剥
        ("  1. 买牛奶\n2. 取快递\n3. 给妈妈打电话  ", "x", "1. 买牛奶\n2. 取快递\n3. 给妈妈打电话"),
    ]
    for (raw, orig, want) in t {
        let got = ACPRewriter.cleanOutput(raw, original: orig)
        if got == want { say("  ✓ \(raw.debugDescription.prefix(40))") }
        else { say("  ✗ \(raw.debugDescription) → \(got.debugDescription)，期望 \(want.debugDescription)"); failures.append("cleanOutput: \(raw.debugDescription)") }
    }
}

// MARK: - 1b. 适配器退出：原因文字、留下没退出的子进程（不联网）

func processExitTests() {
    say("=== 适配器退出 ACPProcessExit ===")
    func check(_ ok: Bool, _ what: String) { say((ok ? "  ✓ " : "  ✗ ") + what); if !ok { failures.append("ACPProcessExit：" + what) } }
    check(ACPProcessExit(code: 9, signaled: true, pgid: 0).why.contains("强制结束（信号 9"), "信号 9 写成被强制结束")
    check(ACPProcessExit(code: 15, signaled: true, pgid: 0).why == "被信号 15 终止", "其他信号照写信号几")
    check(ACPProcessExit(code: 1, signaled: false, pgid: 0).why == "退出码 1", "正常退出写退出码")
    check(ACPProcessExit.arguments(of: getpid()) == CommandLine.arguments, "读得出自己的命令行参数")
    // 子进程自成一组（同 TapKite 起的适配器）；命令行带 --session-id=…（加个 true 免得 sh 直接 exec 成 sleep、参数就变了）
    let sid = UUID().uuidString.lowercased()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "sleep 30; true", "sh", "--session-id=\(sid)"]
    do { try p.run() } catch { check(false, "起不了子进程：\(error)"); return }
    usleep(200_000)
    let e = ACPProcessExit(code: 9, signaled: true, pgid: p.processIdentifier)
    check(getpgid(p.processIdentifier) == p.processIdentifier, "Process 起的子进程自成一组")
    check(e.survivors(of: sid) == [p.processIdentifier], "按会话 id 找到组里还在跑的那个：\(e.survivors(of: sid))")
    check(e.survivors(of: UUID().uuidString.lowercased()).isEmpty, "别的会话 id 找不到")
    p.terminate()
    p.waitUntilExit()
    check(e.survivors(of: sid).isEmpty, "退出以后找不到了")
}

// MARK: - 1c. 插话打断写到一半的工具调用（ToolDrafts，不联网）
// 更新的形状照 claude-agent-acp 0.107.0 的报法：开头 tool_call（rawInput 是空的、带 content）→ 写完一个字段补报一次（tool_call_update，
// 只有 rawInput、不带 content）→ 写完补报完整的（带 content）→ 结果（status + content）。插话打断写到一半的那条以后，
// 它要到整轮结束才被报成 failed（「Claude stopped this tool call before it ran.」）

func draftTests() {
    say("=== 插话打断写到一半的工具调用 ToolDrafts ===")
    func check(_ ok: Bool, _ what: String) { say((ok ? "  ✓ " : "  ✗ ") + what); if !ok { failures.append("ToolDrafts：" + what) } }
    func meta(_ parent: String?) -> [String: Any] {
        var cc: [String: Any] = ["toolName": "Bash"]
        if let parent { cc["parentToolUseId"] = parent }
        return ["claudeCode": cc]
    }
    func start(_ id: String, parent: String? = nil) -> [String: Any] {
        ["sessionUpdate": "tool_call", "toolCallId": id, "status": "pending", "title": "Terminal", "kind": "execute",
         "rawInput": [String: Any](), "content": [[String: Any]](), "_meta": meta(parent)]
    }
    func partial(_ id: String, _ input: [String: Any]) -> [String: Any] {
        ["sessionUpdate": "tool_call_update", "toolCallId": id, "rawInput": input, "title": "ls", "kind": "execute", "_meta": meta(nil)]
    }
    func full(_ id: String, parent: String? = nil) -> [String: Any] {
        ["sessionUpdate": "tool_call_update", "toolCallId": id, "rawInput": ["command": "ls", "description": "列目录"], "title": "ls",
         "kind": "execute", "content": [["type": "terminal", "terminalId": id]], "_meta": meta(parent)]
    }
    func result(_ id: String, _ status: String) -> [String: Any] {
        ["sessionUpdate": "tool_call_update", "toolCallId": id, "status": status,
         "content": [["type": "content", "content": ["type": "text", "text": status == "failed" ? "Claude stopped this tool call before it ran." : "ok"]]]]
    }
    let text: [String: Any] = ["sessionUpdate": "agent_message_chunk", "messageId": "m2", "content": ["type": "text", "text": "好"]]
    let subText: [String: Any] = ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": "…"], "_meta": meta("P")]

    // 没插话：照常一条条写、跑，什么都不拿掉
    var d = ToolDrafts()
    var r = d.update(start("A"))
    check(r.abandoned.isEmpty && r.this == .show && d.isWriting("A"), "开头那次：还在写")
    _ = d.update(partial("A", ["command": "ls"]))
    check(d.isWriting("A"), "写完一个字段补报的（不带 content）：还在写")
    _ = d.update(full("A"))
    check(!d.isWriting("A"), "完整的那次（带 content）：写完了")
    check(d.update(result("A", "completed")).this == .show, "结果照常")
    _ = d.update(start("B"))
    check(d.movedOn(text).isEmpty, "没插过话：写到一半的不会因为后面的文字被拿掉")
    check(d.update(result("B", "failed")).this == .drop, "没写完就被报失败（停下 / 一轮没写完就结束）：没执行过，拿掉")

    // 截图里那种：写命令写到一半插话 → Claude 换成回应插话，下一条直接是新的工具调用
    d = ToolDrafts()
    _ = d.update(start("A"))
    d.steered()
    r = d.update(start("B"))
    check(r.abandoned == ["A"] && r.this == .show, "插话后来了新的一条调用：写到一半的那条作废（\(r.abandoned)）")
    check(!d.isWriting("A") && d.isWriting("B") && d.dropped == ["A"], "作废的记下了，新的那条照常在写")
    check(d.update(result("A", "failed")).this == .ignore, "整轮结束时适配器补报它失败：不再显示")
    _ = d.update(full("B"))
    check(d.movedOn(text).isEmpty, "插话以后才开始写的那条不受这次插话影响")

    // 插话后 Claude 先说话 / 先想
    d = ToolDrafts()
    _ = d.update(start("A"))
    _ = d.update(partial("A", ["file_path": "/tmp/x"]))
    d.steered()
    check(d.movedOn(subText).isEmpty, "子 Agent 的思考不算这一层接着往下")
    check(d.movedOn(text) == ["A"], "插话后出了新的文字：写到一半的那条作废（写完了几个字段的也算）")

    // 插话时命令已经在跑（截图里 go build 那条：挪到后台跑完）
    d = ToolDrafts()
    _ = d.update(start("A")); _ = d.update(full("A"))
    d.steered()
    check(d.movedOn(text).isEmpty && d.update(start("B")).abandoned.isEmpty, "插话时已经写完在跑的：不动")
    check(d.update(result("A", "completed")).this == .show, "它跑完的结果照常")

    // 插话到的时候 Claude 正好把这条写完了
    d = ToolDrafts()
    _ = d.update(start("A"))
    d.steered()
    _ = d.update(full("A"))
    check(d.update(start("B")).abandoned.isEmpty, "插话后这条还是写完了：不动")

    // 权限请求带的调用：交去执行以后才会问，算写完了
    d = ToolDrafts()
    _ = d.update(start("A"))
    _ = d.update(["toolCallId": "A", "title": "ls", "rawInput": ["command": "ls"], "status": "pending"], permission: true)
    d.steered()
    check(d.movedOn(text).isEmpty, "问过权限的：不当成写到一半")

    // 子 Agent 里的调用：和这一层写什么无关
    d = ToolDrafts()
    _ = d.update(start("P")); _ = d.update(full("P"))
    _ = d.update(start("N", parent: "P"))
    _ = d.update(start("A"))
    d.steered()
    r = d.update(start("S", parent: "P"))
    check(r.abandoned.isEmpty, "子 Agent 新开的调用不算这一层接着往下")
    check(d.movedOn(text) == ["A"], "这一层接着往下时只拿掉这一层写到一半的，不动子 Agent 的（\(d.dropped.sorted())）")

    // 判断错了：拿掉的那条又有了进展 → 放回来
    d = ToolDrafts()
    _ = d.update(start("A"))
    d.steered()
    _ = d.movedOn(text)
    check(d.update(full("A")).this == .revive && !d.isWriting("A"), "拿掉的那条又来了完整的输入：放回来")
    check(d.update(result("A", "completed")).this == .show, "放回来以后结果照常")

    // 第一次见就是失败的：不当成在写
    d = ToolDrafts()
    check(d.update(result("X", "failed")).this == .show, "第一次见就是结果：照常显示")
    d.steered()
    check(d.movedOn(text).isEmpty, "它不会被当成写到一半拿掉")

    // 连着插两次：每次都看插话那一刻在写的
    d = ToolDrafts()
    _ = d.update(start("A"))
    d.steered()
    check(d.update(start("B")).abandoned == ["A"], "第一次插话：A 作废")
    d.steered()
    check(d.movedOn(text) == ["B"], "第二次插话：B 作废")

    // 标题：还在写、只有占位标题时写「正在写…」
    check(AgentSession.readableTitle(kind: .execute, raw: "Terminal", input: [:], locations: [], writing: true) == "正在写命令", "还在写命令：正在写命令")
    check(AgentSession.readableTitle(kind: .execute, raw: "Terminal", input: [:], locations: []) == "运行命令", "不是在写（Codex 等）：照旧「运行命令」")
    check(AgentSession.readableTitle(kind: .execute, raw: "ls", input: ["command": "ls"], locations: [], writing: true) == "运行 ls", "命令写完了、描述还在写：写命令本身")
    check(AgentSession.readableTitle(kind: .edit, raw: "Write", input: [:], locations: [], writing: true) == "正在写改动", "还在写改动：正在写改动")
    check(AgentSession.readableTitle(kind: .edit, raw: "Write", input: ["file_path": "/tmp/a.txt"], locations: [], writing: true) == "修改 /tmp/a.txt", "文件路径写完了：写路径")
}

// MARK: - 同步包装（completion 回到主线程，测试逻辑跑在后台线程等待）

struct RunRecord { let agent: RewriteAgent; let label: String; let caseName: String; let ok: Bool; let text: String; let m: ACPRewriteMetrics?; let partials: Int }
var records: [RunRecord] = []

func rewriteSync(_ text: String, _ instruction: String, agent: RewriteAgent, timeout: TimeInterval,
                 cancelAfter: TimeInterval? = nil) -> (Result<String, Error>, ACPRewriteMetrics?, Int) {
    let sem = DispatchSemaphore(value: 0)
    var result: Result<String, Error>?
    var partials = 0
    ACPRewriter.shared.rewrite(text: text, instruction: instruction, agent: agent, timeout: timeout,
                               onPartial: { _ in partials += 1 }) { r in
        dispatchPrecondition(condition: .onQueue(.main))
        precondition(Thread.isMainThread, "completion 必须在主线程")
        result = r
        sem.signal()
    }
    if let c = cancelAfter {
        DispatchQueue.global().asyncAfter(deadline: .now() + c) { ACPRewriter.shared.cancel() }
    }
    sem.wait()
    var p = 0
    DispatchQueue.main.sync { p = partials }
    return (result!, ACPRewriter.shared.lastMetrics, p)
}

@discardableResult
func runCase(_ c: Case, agent: RewriteAgent, label: String, timeout: TimeInterval) -> Bool {
    let (r, m, partials) = rewriteSync(c.text, c.instruction, agent: agent, timeout: timeout)
    switch r {
    case .success(let out):
        let problem = c.check(out)
        say("  [\(label)] \(c.name)：首包 \(ms(m?.firstChunk)) · 总 \(ms(m?.total)) · 就绪 \(ms(m?.ready)) · session \(ms(m?.sessionReady))\(m?.usedSpareSession == true ? "(备用)" : "") · 流式块 \(partials)")
        say("      原文：\(c.text)  ｜ 指令：\(c.instruction)")
        say("      输出：\(out.replacingOccurrences(of: "\n", with: " ⏎ "))")
        if let p = problem { say("      ✗ \(p)"); failures.append("\(agent.displayName) \(c.name)：\(p)") }
        records.append(RunRecord(agent: agent, label: label, caseName: c.name, ok: problem == nil, text: out, m: m, partials: partials))
        return problem == nil
    case .failure(let e):
        say("  [\(label)] \(c.name)：✗ \(e.localizedDescription)（总 \(ms(m?.total))）")
        failures.append("\(agent.displayName) \(c.name)：\(e.localizedDescription)")
        records.append(RunRecord(agent: agent, label: label, caseName: c.name, ok: false, text: e.localizedDescription, m: m, partials: partials))
        return false
    }
}

func prewarmSync(_ agent: RewriteAgent) -> (Result<Void, Error>, TimeInterval) {
    let sem = DispatchSemaphore(value: 0)
    var res: Result<Void, Error>?
    let t0 = Date()
    ACPRewriter.shared.prewarm(agent: agent) { r in res = r; sem.signal() }
    sem.wait()
    return (res!, Date().timeIntervalSince(t0))
}

func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end { if cond() { return true }; usleep(100_000) }
    return cond()
}

// MARK: - 2. 单个 Agent 的完整流程

func testAgent(_ agent: RewriteAgent, required: Bool) {
    say("\n=== \(agent.displayName)\(required ? "（必测）" : "（尽量测）") ===")
    let failuresBefore = failures.count

    // ① 冷启动：不预热，直接改写（含 node 启动 + initialize + session/new）
    let coldOK = runCase(cases[0], agent: agent, label: "冷启动", timeout: 60)
    if !coldOK, let last = records.last, last.text.contains("未登录") || last.text.contains("Node.js") || last.text.contains("下载") {
        notes.append("\(agent.displayName) 不可用：\(last.text)")
        if !required { failures.removeLast(failures.count - failuresBefore) }
        return
    }
    say("  状态：\(ACPRewriter.shared.status(for: agent))")

    // ② 预热后：其余两条 + 再跑一次第一条（此时都有备用 session）
    _ = waitUntil(5) { ACPRewriter.shared.status(for: agent).contains("已就绪") }
    usleep(800_000)   // 让后台把下一个备用 session 建好，测的就是「预热后」
    for c in [cases[1], cases[2], cases[0]] {
        runCase(c, agent: agent, label: "预热后", timeout: 20)
        usleep(800_000)
    }
}

// MARK: - 3. 取消 / 超时 / 崩溃重启 / 未登录

func testRobustness(_ agent: RewriteAgent) {
    say("\n=== \(agent.displayName) 健壮性 ===")
    // 超时：0.5s 一定来不及 → session/cancel，返回超时错误
    let (r1, m1, _) = rewriteSync("今天天气不错", "翻译成英文", agent: agent, timeout: 0.5)
    if case .failure(let e) = r1, case .timeout = e as? ACPRewriteError {
        say("  ✓ 超时：\(e.localizedDescription)（\(ms(m1?.total))）")
    } else { say("  ✗ 超时测试结果不对：\(r1)"); failures.append("\(agent.displayName) 超时测试") }

    // 主动取消
    let (r2, m2, _) = rewriteSync("今天天气不错", "翻译成日文", agent: agent, timeout: 20, cancelAfter: 0.3)
    if case .failure(let e) = r2, case .cancelled = e as? ACPRewriteError {
        say("  ✓ 取消：\(e.localizedDescription)（\(ms(m2?.total))）")
    } else { say("  ✗ 取消测试结果不对：\(r2)"); failures.append("\(agent.displayName) 取消测试") }

    // 取消后连接仍可用
    usleep(1_500_000)
    runCase(cases[1], agent: agent, label: "取消后", timeout: 20)

    // 崩溃：直接 kill -9 适配器进程 → 自动重启 → 再改写成功
    usleep(1_000_000)   // 等上一条的 session 归档完成（模拟的是「空闲时崩溃」）
    if let pid = ACPRewriter.shared.debugProcessID(for: agent) {
        kill(pid, SIGKILL)
        say("  已 kill -9 适配器进程 \(pid)，等待自动重启…")
        let restarted = waitUntil(30) {
            if let p = ACPRewriter.shared.debugProcessID(for: agent), p != pid { return ACPRewriter.shared.status(for: agent).contains("已就绪") }
            return false
        }
        say(restarted ? "  ✓ 已自动重启（新 pid \(ACPRewriter.shared.debugProcessID(for: agent) ?? -1)），状态：\(ACPRewriter.shared.status(for: agent))"
                      : "  ✗ 30s 内没有自动重启，状态：\(ACPRewriter.shared.status(for: agent))")
        if !restarted { failures.append("\(agent.displayName) 崩溃后自动重启") }
        runCase(cases[2], agent: agent, label: "重启后", timeout: 30)
    }
}

/// 用一个空的 CODEX_HOME / CLAUDE_CONFIG_DIR 模拟「未登录」，检查中文错误与状态
func testNotLoggedIn(_ agent: RewriteAgent) {
    say("\n=== \(agent.displayName) 未登录模拟 ===")
    ACPRewriter.shared.shutdown()
    let dir = FileManager.default.currentDirectoryPath + "/build/acp-auth-test-\(agent.rawValue)"
    try? FileManager.default.removeItem(atPath: dir)
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let key = agent == .codex ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR"
    setenv(key, dir, 1)
    defer {
        ACPRewriter.shared.shutdown()
        unsetenv(key)
        usleep(500_000)
        try? FileManager.default.removeItem(atPath: dir)
    }
    let (r, _, _) = rewriteSync("你好", "翻译成英文", agent: agent, timeout: 30)
    if case .failure(let e) = r, case .notLoggedIn = e as? ACPRewriteError {
        say("  ✓ 错误：\(e.localizedDescription)")
        say("  ✓ 状态：\(ACPRewriter.shared.status(for: agent))")
    } else {
        say("  ✗ 期望未登录错误，实际：\(r)")
        failures.append("\(agent.displayName) 未登录模拟")
    }
}

// MARK: - 4. AI 模式（respond）

func aiUnitTests() {
    say("\n=== AI 模式解析 parseAIReply / previewAnswer ===")
    let f = "明天下午开会你来不来"
    let parse: [(String, String?, AIReply)] = [
        (#"{"mode":"rewrite","text":"请问您明天下午方便参加会议吗？"}"#, f, .rewrite("请问您明天下午方便参加会议吗？")),
        ("```json\n{\"mode\": \"answer\", \"text\": \"在问对方明天下午能否来开会。\"}\n```", f, .answer("在问对方明天下午能否来开会。")),
        ("好的：\n{\"mode\":\"answer\",\"text\":\"第一行\\n第二行\"}\n以上。", f, .answer("第一行\n第二行")),
        ("{\"mode\":\"rewrite\",\"text\":\"1. 买牛奶\n2. 取快递\"}", "买牛奶 取快递", .rewrite("1. 买牛奶\n2. 取快递")),   // 字符串里有裸换行：非法 JSON，宽松提取
        (#"{"mode":"rewrite","text":"x"}"#, nil, .answer("x")),                                         // 没有输入框：只能 answer
        ("今天适合穿薄外套。", nil, .answer("今天适合穿薄外套。")),                                           // 不是 JSON：整段当回答
        (#"{"mode":"answer","text":"\u4f60\u597d \ud83d\ude00 \"引号\""}"#, nil, .answer("你好 😀 \"引号\"")),
        (#"{"mode":"rewrite","text":"“请问您方便吗？”"}"#, f, .rewrite("请问您方便吗？")),                 // 改写结果仍做引号清理
        (#"{"mode":"answer","text":"未闭合的回答"#, f, .answer("未闭合的回答")),
    ]
    for (raw, field, want) in parse {
        let got = ACPRewriter.parseAIReply(raw, fieldText: field)
        if got == want { say("  ✓ \(raw.debugDescription.prefix(46))") }
        else { say("  ✗ \(raw.debugDescription) → \(got)，期望 \(want)"); failures.append("parseAIReply: \(raw.debugDescription)") }
    }
    let preview: [(String, Bool, String?)] = [
        (#"{"mode":"answer","text":"今天北京"#, true, "今天北京"),
        (#"{"mode":"ans"#, true, nil),                          // mode 未确定
        (#"{"mode":"rewrite","text":"请问"#, true, nil),         // 改写不预览
        (#"{"mode":"rewrite","text":"请问"#, false, "请问"),      // 没有输入框时 rewrite 也会当回答
        (#"{"text":"abc"#, true, nil),                          // 先给 text、mode 未知
        (#"{"mode":"answer","text":"a\"#, true, "a"),           // 转义未到齐
        (#"{"mode":"answer","text":"a\u4f"#, true, "a"),
        (#"{"mode":"answer","text":"第一行\n第二"#, true, "第一行\n第二"),
        (#"```json\n{"mode":"answer","text":"嗯"#, true, "嗯"),
    ]
    for (raw, hasField, want) in preview {
        let got = ACPRewriter.previewAnswer(raw, fieldAvailable: hasField)
        if got == want { say("  ✓ 预览 \(raw.debugDescription.prefix(40)) → \(got.debugDescription)") }
        else { say("  ✗ 预览 \(raw.debugDescription) → \(got.debugDescription)，期望 \(want.debugDescription)"); failures.append("previewAnswer: \(raw.debugDescription)") }
    }
}

struct AICase { let name: String; let field: String?; let said: String; let expect: String; let check: (String) -> String? }
let aiCases: [AICase] = [
    AICase(name: "AI改写", field: "明天下午开会你来不来", said: "改得礼貌一点", expect: "rewrite") { t in
        t.contains("会") && !t.contains("{") ? nil : "应是改写后的开会句子"
    },
    AICase(name: "AI问义", field: "明天下午开会你来不来", said: "这句话是什么意思", expect: "answer") { t in
        t.count >= 6 ? nil : "回答太短"
    },
    AICase(name: "AI提问", field: nil, said: "北京今天适合穿什么", expect: "answer") { t in
        t.count >= 6 ? nil : "回答太短"
    },
    AICase(name: "AI加条", field: "买牛奶 取快递", said: "帮我加一条给妈妈打电话", expect: "rewrite") { t in
        ["牛奶", "快递", "妈妈"].allSatisfy { t.contains($0) } ? nil : "应保留原有两条并加上新的一条"
    },
    // 「清空重写」后面跟的是一个问题：要写进输入框，而不是回答它
    AICase(name: "AI重写问句", field: "这里用的模型是哪个", said: "清空，然后重新写。我的意思是，这里调用的AI没有指定用Haiku模型吗？而是跟随我本地的配置吗？", expect: "rewrite") { t in
        t.contains("Haiku") && t.contains("配置") && !t.contains("我的意思是") ? nil : "应是整理后的问句本身"
    },
    AICase(name: "AI改成问句", field: "帮我看看", said: "改成：这个函数为什么会返回空值", expect: "rewrite") { t in
        t.contains("返回空值") && t.count < 30 ? nil : "应把问句写进输入框"
    },
    AICase(name: "AI空框起草", field: "", said: "帮我写一段请假说明，明天上午去医院", expect: "rewrite") { t in
        t.contains("假") && t.contains("明天") ? nil : "应在输入框里写出请假说明"
    },
]

func respondSync(_ c: AICase, agent: RewriteAgent, timeout: TimeInterval) -> (Result<AIReply, Error>, ACPRewriteMetrics?, [String]) {
    let sem = DispatchSemaphore(value: 0)
    var result: Result<AIReply, Error>?
    var partials: [String] = []
    ACPRewriter.shared.respond(utterance: c.said, fieldText: c.field, agent: agent, timeout: timeout,
                               onPartial: { p in partials.append(p) }) { r in
        precondition(Thread.isMainThread, "completion 必须在主线程")
        result = r
        sem.signal()
    }
    sem.wait()
    var ps: [String] = []
    DispatchQueue.main.sync { ps = partials }
    return (result!, ACPRewriter.shared.lastMetrics, ps)
}

func testAI(_ agent: RewriteAgent, required: Bool) {
    say("\n=== \(agent.displayName) AI 模式\(required ? "（必测）" : "（尽量测）") ===")
    for c in aiCases {
        let (r, m, partials) = respondSync(c, agent: agent, timeout: 45)
        let label = m?.coldStart == true ? "AI冷" : "AI"
        switch r {
        case .success(let reply):
            let mode: String
            switch reply { case .rewrite: mode = "rewrite"; case .answer: mode = "answer" }
            var problem = mode == c.expect ? c.check(reply.text) : "意图判断为 \(mode)，期望 \(c.expect)"
            // 预览只在 answer 时出现，且不能是 JSON 原文
            if mode == "rewrite", !partials.isEmpty { problem = problem ?? "rewrite 不应有预览" }
            if partials.contains(where: { $0.contains("\"mode\"") || $0.hasPrefix("{") }) { problem = problem ?? "预览里出现了 JSON 原文" }
            say("  [\(label)] \(c.name) → \(mode)：首包 \(ms(m?.firstChunk)) · 总 \(ms(m?.total)) · session \(ms(m?.sessionReady))\(m?.usedSpareSession == true ? "(备用)" : "") · 预览 \(partials.count) 次")
            say("      输入框：\(c.field ?? "（无）")  ｜ 说：\(c.said)")
            say("      输出：\(reply.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
            if let last = partials.last { say("      最后一次预览：\(String(last.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(60)))") }
            if let p = problem { say("      ✗ \(p)"); failures.append("\(agent.displayName) \(c.name)：\(p)") }
            records.append(RunRecord(agent: agent, label: label, caseName: c.name, ok: problem == nil, text: "[\(mode)] \(reply.text)", m: m, partials: partials.count))
        case .failure(let e):
            say("  [\(label)] \(c.name)：✗ \(e.localizedDescription)（总 \(ms(m?.total))）")
            failures.append("\(agent.displayName) \(c.name)：\(e.localizedDescription)")
            records.append(RunRecord(agent: agent, label: label, caseName: c.name, ok: false, text: e.localizedDescription, m: m, partials: 0))
        }
        usleep(800_000)
    }
}

// MARK: - 5. 完整能力 Agent 会话

struct TurnResult { var first: TimeInterval?; var firstMessage: TimeInterval?; var total: TimeInterval = 0; var stop = ""; var error: String?
                    var message = ""; var thoughtLen = 0; var tools: [String: (title: String, kind: AgentToolKind, status: String)] = [:]
                    var permissions: [String] = []; var plans = 0 }
var agentSamples: [String: String] = [:]   // 每类事件的一个样例

func startSessionSync(_ agent: RewriteAgent) -> (Result<AgentSession, Error>, TimeInterval) {
    let sem = DispatchSemaphore(value: 0)
    var res: Result<AgentSession, Error>?
    let t0 = Date()
    ACPRewriter.shared.startAgentSession(agent: agent, cwd: AgentMemory.root) { r in
        res = r; sem.signal()
    }
    sem.wait()
    return (res!, Date().timeIntervalSince(t0))
}

/// 跑一轮并打印事件时间线；permission 决定如何回答权限请求（返回 optionId 或 nil=拒绝）
func runTurn(_ s: AgentSession, _ text: String, label: String, permission: @escaping (AgentPermissionRequest) -> String?) -> TurnResult {
    say("  ▶ [\(label)] \(text)")
    let sem = DispatchSemaphore(value: 0)
    var r = TurnResult()
    let t0 = Date()
    func t() -> String { String(format: "%6.2fs", Date().timeIntervalSince(t0)) }
    DispatchQueue.main.sync {
        s.onEvent = { ev in
            let now = Date().timeIntervalSince(t0)
            if r.first == nil { r.first = now }
            switch ev {
            case .message(let m):
                if r.firstMessage == nil { r.firstMessage = now; say("    \(t()) message（首段）\(String(m.prefix(40)).replacingOccurrences(of: "\n", with: " "))…") }
                r.message = m
            case .thought(let th):
                if r.thoughtLen == 0 { say("    \(t()) thought（首段）\(String(th.prefix(50)).replacingOccurrences(of: "\n", with: " "))…") }
                r.thoughtLen = th.count
                agentSamples["thought"] = String(th.prefix(60)).replacingOccurrences(of: "\n", with: " ")
            case .toolCall(let id, let title, let kind, let status, let detail, _, _):
                let old = r.tools[id]
                if old?.status != status || old?.title != title {
                    say("    \(t()) toolCall [\(kind.rawValue)] \(title) · \(status)\(detail.map { " · " + String($0.prefix(60)).replacingOccurrences(of: "\n", with: " ") } ?? "")")
                }
                r.tools[id] = (title, kind, status)
                if agentSamples["toolCall.\(kind.rawValue)"] == nil { agentSamples["toolCall.\(kind.rawValue)"] = "\(title) · \(status)" }
            case .plan(let items):
                r.plans += 1
                say("    \(t()) plan \(items.map { "\($0.status):\($0.content)" }.joined(separator: " | ").prefix(120))")
                agentSamples["plan"] = items.map { "\($0.status):\($0.content)" }.joined(separator: " | ")
            case .turnEnded(let stop):
                r.stop = stop; r.total = now
                if !r.message.isEmpty, agentSamples["message"] == nil { agentSamples["message"] = String(r.message.prefix(80)) }
                say("    \(t()) turnEnded(\(stop))")
                agentSamples["turnEnded"] = stop
                sem.signal()
            case .error(let e):
                r.error = e; r.total = now
                say("    \(t()) error \(e)")
                agentSamples["error"] = e
                sem.signal()
            case .background(let names):
                say("    \(t()) background \(names)")
                agentSamples["background"] = names.joined(separator: "、")
            case .autonomousTurn(let why):
                say("    \(t()) autonomousTurn \(why)")
                agentSamples["autonomousTurn"] = why
            case .toolDropped(let id):
                say("    \(t()) toolDropped \(r.tools[id]?.title ?? id)")
                r.tools[id] = nil
                agentSamples["toolDropped"] = id
            }
        }
        s.onPermission = { req, reply in
            let choice = permission(req)
            let picked = choice.flatMap { c in req.options.first { $0.id == c }?.name } ?? "拒绝"
            say("    \(t()) 权限请求 [\(req.kind.rawValue)] \(req.title)\(req.detail.map { "（\(String($0.prefix(60)))）" } ?? "") 选项 \(req.options.map { $0.kind }.joined(separator: "/")) → \(picked)")
            r.permissions.append("\(req.kind.rawValue):\(req.title)→\(picked)")
            agentSamples["permission"] = "[\(req.kind.rawValue)] \(req.title) → \(picked)"
            reply(choice)
        }
    }
    s.send(text)
    if sem.wait(timeout: .now() + 300) == .timedOut {
        say("    ✗ 300s 仍未结束，取消")
        s.cancel()
        _ = sem.wait(timeout: .now() + 20)
        r.error = r.error ?? "超时"
    }
    var out = r
    DispatchQueue.main.sync { out = r }
    let toolKinds = Set(out.tools.values.map { $0.kind.rawValue }).sorted().joined(separator: ",")
    say("    → 首个事件 \(ms(out.first)) · 首段回答 \(ms(out.firstMessage)) · 总 \(ms(out.total)) · 工具 \(out.tools.count) 次[\(toolKinds)] · 权限 \(out.permissions.count) 次 · 思考 \(out.thoughtLen) 字")
    say("    回答：\(out.message.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(400))")
    return out
}

func allowOnce(_ req: AgentPermissionRequest) -> String? { req.options.first { $0.kind == "allow_once" }?.id }

func testAgentSessions(_ agent: RewriteAgent, required: Bool) {
    say("\n=== \(agent.displayName) 完整能力 Agent 会话\(required ? "（必测）" : "（尽量测）") ===")
    func fail(_ m: String) { say("    ✗ \(m)"); if required { failures.append("\(agent.displayName) Agent：\(m)") } else { notes.append("\(agent.displayName) Agent：\(m)") } }

    let (r1, dt1) = startSessionSync(agent)
    guard case .success(let s) = r1 else {
        if case .failure(let e) = r1 { fail("建会话失败：\(e.localizedDescription)") }
        return
    }
    say("  会话就绪 \(ms(dt1))（冷启动：含进程启动 + initialize + session/new）")

    // ① 实时信息：应触发联网搜索并给出出处
    let a = runTurn(s, "今天苹果公司的股价大概多少？", label: "①联网", permission: allowOnce)
    if a.error != nil || a.stop != "end_turn" { fail("① 没有正常结束：\(a.error ?? a.stop)") }
    if !a.tools.values.contains(where: { $0.kind == .search || $0.kind == .fetch }) { fail("① 没有触发联网搜索/抓取") }
    if a.message.count < 10 { fail("① 回答太短") }
    let cited = a.message.contains("http") || a.message.contains("来源") || a.message.contains("出处") || a.message.contains("据") || a.message.contains("](")
    if !cited { notes.append("\(agent.displayName) ① 回答里没有明显的出处标注") }

    // ② 追问：同一 session 上下文
    let b = runTurn(s, "那和上个月比呢？", label: "②追问", permission: allowOnce)
    if b.error != nil || b.stop != "end_turn" { fail("② 没有正常结束：\(b.error ?? b.stop)") }
    if !(b.message.contains("苹果") || b.message.contains("AAPL") || b.message.contains("Apple") || b.message.contains("股价")) { fail("② 追问没有接上上下文") }
    s.close()

    // ③ 读本机文件 + ④ 允许一次 + ⑤ 拒绝一次（新会话）
    let (r2, dt2) = startSessionSync(agent)
    guard case .success(let s2) = r2 else { fail("第二个会话建立失败"); return }
    say("  第二个会话就绪 \(ms(dt2))（进程已在）")
    let c = runTurn(s2, "列出我桌面上的文件", label: "③桌面", permission: allowOnce)
    if c.error != nil || c.stop != "end_turn" { fail("③ 没有正常结束：\(c.error ?? c.stop)") }
    if c.tools.isEmpty { fail("③ 没有调用任何读取/执行工具") }
    say("    ③ 权限回调 \(c.permissions.isEmpty ? "未触发（只读操作被自动允许或无需授权）" : "已触发 \(c.permissions.count) 次")")

    let d = runTurn(s2, "用命令 curl -sI https://example.com | head -3 看一下 example.com 的响应头", label: "④允许", permission: allowOnce)
    if d.permissions.isEmpty { fail("④ 执行命令没有走权限回调") }
    else if !d.message.contains("HTTP") && !d.message.contains("200") { notes.append("\(agent.displayName) ④ 允许后回答里没看到响应头") }

    let marker = "/tmp/tapkite-agent-test-\(agent.rawValue).txt"
    try? FileManager.default.removeItem(atPath: marker)
    let e = runTurn(s2, "在 \(marker) 新建一个文件，内容写 hi", label: "⑤拒绝", permission: { _ in nil })
    if e.permissions.isEmpty { fail("⑤ 写文件没有走权限回调") }
    if FileManager.default.fileExists(atPath: marker) { fail("⑤ 拒绝后文件仍被创建"); try? FileManager.default.removeItem(atPath: marker) }
    else { say("    ⑤ 已确认拒绝后没有创建 \(marker)") }

    // ⑥ 计划（plan 事件）：多步任务，要求先列待办
    let f = runTurn(s2, "请先用待办清单列出 3 个步骤，再逐步完成：1. 查看今天的日期 2. 数一下我桌面上有几个文件夹 3. 用一句话总结", label: "⑥计划", permission: allowOnce)
    if f.plans == 0 { notes.append("\(agent.displayName) ⑥ 没有发出 plan 事件") }

    // 取消：长任务中途 cancel
    let sem = DispatchSemaphore(value: 0)
    var stopReason = ""
    DispatchQueue.main.sync {
        s2.onEvent = { ev in
            switch ev {
            case .turnEnded(let r): stopReason = r; sem.signal()
            case .error(let m): agentSamples["error"] = m; say("    error 事件：\(m)")
            default: break
            }
        }
        s2.onPermission = { _, reply in reply(nil) }
    }
    s2.send("详细介绍一下 Swift 语言的发展历史，至少 800 字")
    usleep(500_000)
    s2.send("（上一轮还没结束时再发一条，应得到 error 事件）")
    usleep(2_000_000)
    s2.cancel()
    _ = sem.wait(timeout: .now() + 30)
    say("  取消：stopReason = \(stopReason)")
    if stopReason != "cancelled" { notes.append("\(agent.displayName) 取消后 stopReason=\(stopReason)") }
    s2.close()
    usleep(1_000_000)
}

// MARK: - 主流程

ACPRewriter.agentMemory = (AgentMemory.located, AgentMemory.guide)   // 应用里由 AppWiring 接上
modelDefaultTests()
if args.contains("--model-defaults") { exit(failures.isEmpty ? 0 : 1) }

ACPRewriter.shared.statusDidChange = { agent, s in print("    · 状态[\(agent.rawValue)] \(s)") }

DispatchQueue.global().async {
    let t0 = Date()
    unitTests()
    aiUnitTests()
    processExitTests()
    draftTests()

    if args.contains("models") {
        // Agent 会话的模型设置：默认 → 指定模型+强度 → 只指定模型；每次都看实际生效的配置与学到的可选项
        let d = UserDefaults.standard
        for agent in [RewriteAgent.claude, .codex] where !(agent == .claude ? onlyCodex : onlyClaude) {
            say("\n=== \(agent.displayName) Agent 模型设置 ===")
            let k = ACPModelKeys.agent(agent)
            let cat0 = ACPOptionStore.catalog(for: agent)
            let pick = agent == .claude ? "sonnet" : (cat0.models.last?.value ?? "")
            let trials: [(String, String, String)] = [("默认", "", ""), ("指定 \(pick) + low", pick, "low"), ("只指定 \(pick)", pick, "")]
            for (title, m, e) in trials {
                if m.isEmpty { d.removeObject(forKey: k.model) } else { d.set(m, forKey: k.model) }
                if e.isEmpty { d.removeObject(forKey: k.effort) } else { d.set(e, forKey: k.effort) }
                let sem = DispatchSemaphore(value: 0)
                var label = "", err: String?
                ACPRewriter.shared.startAgentSession(agent: agent, cwd: AgentMemory.root) { r in
                    switch r {
                    case .success(let s): label = s.configLabel; s.close()
                    case .failure(let x): err = x.localizedDescription
                    }
                    sem.signal()
                }
                sem.wait()
                if let err { say("  ✗ \(title)：\(err)"); failures.append("\(agent.displayName) \(title)：\(err)"); continue }
                var problem: String?
                if !m.isEmpty, let n = ACPOptionStore.catalog(for: agent).modelName(m), !label.contains(n) { problem = "应生效模型 \(n)" }
                if !e.isEmpty, !label.hasSuffix(e) { problem = "应生效强度 \(e)" }
                say("  \(problem == nil ? "✓" : "✗") \(title) → \(label)\(problem.map { "（\($0)）" } ?? "")")
                if let problem { failures.append("\(agent.displayName) \(title)：\(problem)") }
            }
            d.removeObject(forKey: k.model); d.removeObject(forKey: k.effort)
            let cat = ACPOptionStore.catalog(for: agent)
            say("  跟随的模型：\(cat.followModel ?? "?")")
            for mm in cat.models {
                say("  · \(mm.value)｜\(mm.name)\(mm.detail.map { "｜\($0.prefix(60))" } ?? "")｜强度 \(cat.efforts(for: mm.value).map(\.value).joined(separator: "/"))\(cat.efforts[mm.value] == nil ? "（推测）" : "")")
            }
        }
        say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
        for f in failures { say("  ✗ \(f)") }
        ACPRewriter.shared.shutdown()
        exit(failures.isEmpty ? 0 : 1)
    }

    // bg：放到后台的命令（Claude Code）—— 这一轮结束时报「后台还在跑」，跑完报空，Agent 自己再开一轮、有头有尾
    if args.contains("bg") {
        say("=== 后台任务（Claude Code）===")
        let (r, _) = startSessionSync(.claude)
        guard case .success(let s) = r else { say("  ✗ 会话没起来"); exit(1) }
        var log: [String] = [], ended = 0, bgStates: [[String]] = [], auto: [String] = []
        let done = DispatchSemaphore(value: 0)
        let t0b = Date()
        DispatchQueue.main.sync {
            s.onPermission = { req, reply in reply(req.options.first { $0.kind.hasPrefix("allow") }?.id) }
            s.onEvent = { ev in
                let t = String(format: "%5.1fs", Date().timeIntervalSince(t0b))
                switch ev {
                case .background(let n): bgStates.append(n); log.append("\(t) background \(n)")
                case .autonomousTurn(let why): auto.append(why); log.append("\(t) autonomousTurn \(why)")
                case .turnEnded(let stop): ended += 1; log.append("\(t) turnEnded(\(stop))"); if ended == 2 { done.signal() }
                case .error(let e): log.append("\(t) error \(e)"); done.signal()
                case .toolCall(_, let title, _, let status, _, _, _): log.append("\(t) toolCall \(title) · \(status)")
                case .message(let m): if log.last?.contains("message") != true { log.append("\(t) message \(m.prefix(50))") }
                default: break
                }
            }
        }
        s.send("Use the Bash tool with run_in_background set to true to run exactly: sleep 10; echo finished-marker. Then immediately end your turn with one short sentence; do not wait for it and do not poll.")
        let timedOut = done.wait(timeout: .now() + 90) == .timedOut
        DispatchQueue.main.sync { log.forEach { say("    " + $0) } }
        func check(_ ok: Bool, _ what: String) { say((ok ? "  ✓ " : "  ✗ ") + what); if !ok { failures.append("后台任务：" + what) } }
        check(!timedOut, "90 秒内收到两次结束（用户的一轮 + 它自己开的一轮）")
        check(bgStates.first?.count == 1, "第一轮里报了 1 件后台任务：\(bgStates.first ?? [])")
        check(bgStates.last?.isEmpty == true, "跑完以后后台清单变空")
        check(auto.count == 1, "后台跑完后它自己开了一轮：\(auto.first ?? "-")")
        s.close()
        ACPRewriter.shared.shutdown()
        exit(failures.isEmpty ? 0 : 1)
    }

    // steer：Claude 正在写一条长命令时插话 —— 写到一半的那条作废、从过程里拿掉（不一直转圈、结束时也不变成失败），插的话照常被回应
    if args.contains("steer") {
        say("=== 写命令写到一半时插话（Claude Code）===")
        func check(_ ok: Bool, _ what: String) { say((ok ? "  ✓ " : "  ✗ ") + what); if !ok { failures.append("插话打断：" + what) } }
        let (r, _) = startSessionSync(.claude)
        guard case .success(let s) = r else { say("  ✗ 会话没起来"); exit(1) }
        var log: [String] = [], states: [String: String] = [:], titles: [String: String] = [:], dropped: [String] = []
        var writing: String?, cut: String?, end: String?, msg = ""
        let done = DispatchSemaphore(value: 0)
        let t0s = Date()
        func t() -> String { String(format: "%5.1fs", Date().timeIntervalSince(t0s)) }
        DispatchQueue.main.sync {
            s.onPermission = { req, reply in reply(req.options.first { $0.kind.hasPrefix("allow") }?.id) }
            s.onEvent = { ev in
                switch ev {
                case .toolCall(let id, let title, let kind, let status, _, _, _):
                    if states[id] != status || titles[id] != title { log.append("\(t()) toolCall \(title.prefix(50)) · \(status)") }
                    states[id] = status; titles[id] = title
                    guard kind == .execute, title == "正在写命令", writing == nil else { break }
                    writing = id
                    // 等它写一会儿再插（还在写才插；已经写完了就是没赶上）
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        guard titles[id] == "正在写命令" else { log.append("\(t()) 没赶上：命令已经写完了"); return }
                        cut = id
                        log.append("\(t()) 插话")
                        s.steer("停，这条命令不用写了，也别再调用任何工具，直接回复「好的」两个字。")
                    }
                case .toolDropped(let id):
                    dropped.append(id); states[id] = "dropped"
                    log.append("\(t()) toolDropped \(titles[id] ?? id)")
                case .message(let m):
                    msg = m
                case .turnEnded(let stop):
                    end = stop; log.append("\(t()) turnEnded(\(stop))"); done.signal()
                case .error(let e):
                    end = "error：\(e)"; log.append("\(t()) error \(e)"); done.signal()
                default: break
                }
            }
        }
        s.send("请只调用一次 Bash 工具，执行一条命令：cat <<'EOF' > /dev/null，后面直接跟一首你现编的、至少 120 行的中文长诗（每行都不一样），最后一行 EOF。诗要整首写在这条命令里。调用工具之前不要说任何话。")
        let timedOut = done.wait(timeout: .now() + 240) == .timedOut
        var snap: (log: [String], states: [String: String], dropped: [String], writing: String?, cut: String?, end: String?, msg: String) = ([], [:], [], nil, nil, nil, "")
        DispatchQueue.main.sync { snap = (log, states, dropped, writing, cut, end, msg) }
        snap.log.forEach { say("    " + $0) }
        check(!timedOut, "240 秒内结束")
        check(snap.writing != nil, "命令还在写的时候显示「正在写命令」")
        if let id = snap.cut {
            check(snap.dropped.contains(id), "插话打断的那条从过程里拿掉了")
            check(snap.states[id] == "dropped", "拿掉以后没再出现（没变成失败、没放回来）：\(snap.states[id] ?? "-")")
        } else {
            notes.append("插话打断：Claude 1.5 秒内就把命令写完了，没测到写到一半时插话")
        }
        check(snap.end == "end_turn", "这一轮正常结束：\(snap.end ?? "-")")
        check(!snap.states.values.contains { $0 == "pending" || $0 == "in_progress" }, "结束时没有还在转圈的行：\(snap.states)")
        check(snap.cut == nil || snap.msg.contains("好"), "插的话被回应了：\(snap.msg.prefix(40))")
        s.close()
        for n in notes { say("说明：\(n)") }
        say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
        for f in failures { say("  ✗ \(f)") }
        ACPRewriter.shared.shutdown()
        exit(failures.isEmpty ? 0 : 1)
    }

    // revive：Agent 适配器被 kill -9 → 卡片收到「接着问会接回」、后台清单清空 → 原来的 claude 还在跑这个会话就先等它做完 →
    // 接回同一个会话，还记得之前说的话
    if args.contains("revive") {
        say("=== 适配器被强制结束后接回会话（Claude Code）===")
        func check(_ ok: Bool, _ what: String) { say((ok ? "  ✓ " : "  ✗ ") + what); if !ok { failures.append("接回会话：" + what) } }
        let (r, _) = startSessionSync(.claude)
        guard case .success(let s) = r else { say("  ✗ 会话没起来"); exit(1) }
        let allow: (AgentPermissionRequest) -> String? = { req in req.options.first { $0.kind.hasPrefix("allow") }?.id }
        // 说清楚只在这次对话里用：照记忆规则「记住…」是要写进记忆的，写了以后新会话的系统提示里就带着暗号，
        // 后面「还记得」就分不清是接回了原来的会话，还是从记忆里读到的
        let a = runTurn(s, "这次对话里的暗号是：蓝鲸42。只在这次对话里用，不要写进记忆、不要写任何文件。只回复「好的」两个字。", label: "记暗号", permission: allow)
        check(a.error == nil && a.stop == "end_turn", "第一轮正常结束")
        // 放一件后台任务：适配器死后原来的 claude 不会马上走（等后台跑完、自己再开一轮才走）
        let b = runTurn(s, "Use the Bash tool with run_in_background set to true to run exactly: sleep 20; echo revive-marker. Then immediately end your turn with one short sentence; do not wait for it and do not poll.", label: "后台", permission: allow)
        check(b.error == nil, "放后台任务那一轮正常结束")

        var bg: [[String]] = [], deadMsg: String?
        let died = DispatchSemaphore(value: 0)
        DispatchQueue.main.sync {
            s.onEvent = { ev in
                switch ev {
                case .background(let n): bg.append(n)
                case .error(let m): deadMsg = m; died.signal()
                default: break
                }
            }
        }
        guard let pid = ACPRewriter.shared.debugAgentProcessID(for: .claude) else { say("  ✗ 找不到 Agent 适配器进程"); exit(1) }
        kill(pid, SIGKILL)
        say("  已 kill -9 Agent 适配器 \(pid)")
        _ = died.wait(timeout: .now() + 10)
        var msg: String?, bgs: [[String]] = []
        DispatchQueue.main.sync { msg = deadMsg; bgs = bg }
        check(msg?.contains("信号 9") == true && msg?.contains("接着问会接回") == true, "卡片收到失效原因：\(msg ?? "-")")
        check(bgs.last?.isEmpty == true, "后台清单清空：\(bgs)")
        usleep(500_000)
        let left = ACPProcessExit(code: 9, signaled: true, pgid: pid).survivors(of: s.id)
        say("  原来还在跑这个会话的进程：\(left.isEmpty ? "没有" : "\(left)")")
        if left.isEmpty { notes.append("接回会话：kill 以后原来的 claude 马上走了，没测到「等它做完」") }

        let c = runTurn(s, "刚才让你记住的暗号是什么？只回答暗号本身。", label: "接着问", permission: allow)
        check(c.error == nil && c.stop == "end_turn", "接着问正常结束：\(c.error ?? c.stop)")
        check(c.tools["tapkite-revive"]?.status == "completed", "过程里有「接回原来的会话」：\(c.tools["tapkite-revive"].map { $0.status } ?? "-")")
        if !left.isEmpty { check(c.tools["tapkite-revive-wait"]?.status == "completed", "先等原来的进程做完：\(c.tools["tapkite-revive-wait"].map { "\($0.title) · \($0.status)" } ?? "-")") }
        check(c.message.contains("蓝鲸42"), "接回的是原来的会话（记得暗号）")
        let leaked = (FileManager.default.enumerator(at: AgentMemory.memoryDir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains("蓝鲸") }.map(\.lastPathComponent)
        check(leaked.isEmpty, "暗号没被写进记忆（写了的话「记得」可能来自记忆）：\(leaked)")
        check(AgentMemory.root != AgentMemory.realRoot, "测试用的是临时的记忆目录，不是用户的 ~/tapkite")
        check(ACPProcessExit(code: 9, signaled: true, pgid: pid).survivors(of: s.id).isEmpty, "接回时原来的进程已经不在了")
        s.close()
        for n in notes { say("说明：\(n)") }
        say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
        for f in failures { say("  ✗ \(f)") }
        ACPRewriter.shared.shutdown()
        exit(failures.isEmpty ? 0 : 1)
    }

    if onlyAgent {
        if !onlyCodex { testAgentSessions(.claude, required: true) }
        if !onlyClaude { testAgentSessions(.codex, required: false) }
        say("\n=== 每类 AgentEvent 实测样例 ===")
        for (k, v) in agentSamples.sorted(by: { $0.key < $1.key }) { say("  \(k)：\(v.replacingOccurrences(of: "\n", with: " ").prefix(100))") }
        for n in notes { say("说明：\(n)") }
        say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
        for f in failures { say("  ✗ \(f)") }
        ACPRewriter.shared.shutdown()
        exit(failures.isEmpty ? 0 : 1)
    }

    if !onlyClaude {
        if !onlyAI {
            testAgent(.codex, required: true)
            testRobustness(.codex)
        }
        testAI(.codex, required: false)
    }
    if !onlyCodex {
        // Claude：先测「预热」本身的冷启动耗时，再测 3 条
        ACPRewriter.shared.shutdown()
        say("\n=== Claude Code 预热（冷启动）===")
        let (pr, dt) = prewarmSync(.claude)
        switch pr {
        case .success: say("  ✓ 预热完成 \(ms(dt))，状态：\(ACPRewriter.shared.status(for: .claude))")
        case .failure(let e): say("  ✗ 预热失败：\(e.localizedDescription)"); notes.append("Claude 预热失败：\(e.localizedDescription)")
        }
        if case .success = pr {
            usleep(300_000)
            if !onlyAI {
                for c in cases { runCase(c, agent: .claude, label: "预热后", timeout: 20); usleep(800_000) }
                testRobustness(.claude)
            }
            testAI(.claude, required: true)
        }
    }
    if !args.contains("--no-auth-test") && !onlyAI {
        if !onlyClaude { testNotLoggedIn(.codex) }
        if !onlyCodex { testNotLoggedIn(.claude) }
    }

    // 汇总
    say("\n=== 汇总（毫秒）===")
    say("Agent        阶段     用例   首包    总耗时  备用session  配置")
    for r in records {
        say("\(r.agent.displayName.padding(toLength: 12, withPad: " ", startingAt: 0)) \(r.label.padding(toLength: 6, withPad: "　", startingAt: 0)) \(r.caseName)  \(ms(r.m?.firstChunk)) \(ms(r.m?.total))  \(r.m?.usedSpareSession == true ? "是" : "否")         \(r.ok ? "" : "✗ ")\(r.m?.config ?? "")")
    }
    for n in notes { say("说明：\(n)") }
    say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
    for f in failures { say("  ✗ \(f)") }
    ACPRewriter.shared.shutdown()
    exit(failures.isEmpty ? 0 : 1)
}

// 主线程跑 RunLoop（与 App 一致：主队列在主线程上执行；dispatchMain() 会让主队列跑在工作线程上）
while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
