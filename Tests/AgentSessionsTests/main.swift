// AgentSessionsTests — 其它项目的进展：别的 Agent 的会话怎么摘（AgentSessions.swift）。全用临时目录里造的会话文件和 git 仓库，不碰真的
// ~/.claude、~/.codex、~/tapkite，不调模型：
// Claude Code（人打的话 / 工具结果 / isMeta / 子任务 / 系统注入的标签 / 压缩后的续接摘要 / 打断 / 来源字段 / 出错提示，每轮只留最后一段回复，
// 截短的规矩，最后一轮断在半路）、Codex（有 user_message 事件的、只有 response_item 的新格式、不带时间的精简格式、子任务），
// 只看 projects/<目录>/ 这一层（subagents 不算），不算的（TapKite 自己的、临时目录、没勾的 Agent / 项目），没见过的新项目有活动才点名，
// 项目根（worktree 归到主仓库、子目录、不是 git 仓库；TapKite 自己只跑 git rev-parse，别的子命令一律不跑），可以查证的几个项目（写明项目目录和 worktree），
// 摘录的预算（每句、每个项目、整节两万字以内，超了保留头一轮和最近几轮、写「中间略去 N 轮」），读到哪（接着读、文件变小了从头读），
// 时间到了用已经读到的，设置（第一次打开都勾上、之后新出现的不自动算进来），一个造出来的大文件的速度。
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AgentSessions.swift Tests/AgentSessionsTests/main.swift \
//     -o build/agent-sessions-tests && ./build/agent-sessions-tests
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}

func section(_ title: String, _ body: () -> Void) {
    let p0 = passed, f0 = failed
    body()
    print("\(failed == f0 ? "✓" : "✗") \(title)（\(passed - p0) 过 / \(failed - f0) 失败）")
}

// MARK: - 工具

let fm = FileManager.default
let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tapkite-agent-sessions-\(UUID().uuidString.prefix(8))", isDirectory: true)
try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
/// 造的「主目录」：项目、~/tapkite 都在这下面。注意它本身在临时目录里——测试里的排除规则只放 ~/tapkite 和一个假的临时目录
let home = tmp.appendingPathComponent("home", isDirectory: true)
let claudeRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
let codexRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
let tapkiteRoot = home.appendingPathComponent("tapkite", isDirectory: true)
let fakeTemp = home.appendingPathComponent("faketmp", isDirectory: true)
for d in [claudeRoot, codexRoot, tapkiteRoot, fakeTemp] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
let exclusions = AgentSessionExclusions(tapkite: [tapkiteRoot.path], temp: [fakeTemp.path, "/private/tmp/agent-fake"])

let now = Date()
func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
let isoF: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
func iso(_ d: Date) -> String { isoF.string(from: d) }

func jsonLine(_ o: [String: Any]) -> String {
    String(data: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), encoding: .utf8)!
}

func write(_ url: URL, _ lines: [[String: Any]]) {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? (lines.map(jsonLine).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
}

func append(_ url: URL, _ lines: [[String: Any]]) {
    guard let h = try? FileHandle(forWritingTo: url) else { return }
    h.seekToEndOfFile()
    h.write((lines.map(jsonLine).joined(separator: "\n") + "\n").data(using: .utf8)!)
    try? h.close()
}

/// Claude Code 的一行
func cc(_ type: String, _ at: Date, cwd: String, session: String, _ extra: [String: Any]) -> [String: Any] {
    var o: [String: Any] = ["type": type, "timestamp": iso(at), "cwd": cwd, "sessionId": session, "gitBranch": "main", "isSidechain": false,
                            "userType": "external", "uuid": UUID().uuidString, "version": "2.0.0"]
    for (k, v) in extra { o[k] = v }
    return o
}
func ccUser(_ content: Any, _ at: Date, cwd: String, session: String, _ extra: [String: Any] = [:]) -> [String: Any] {
    var e = extra; e["message"] = ["role": "user", "content": content]
    return cc("user", at, cwd: cwd, session: session, e)
}
func ccAI(_ blocks: [[String: Any]], _ at: Date, cwd: String, session: String, _ extra: [String: Any] = [:]) -> [String: Any] {
    var e = extra; e["message"] = ["role": "assistant", "model": "claude-test", "content": blocks, "stop_reason": "end_turn"]
    return cc("assistant", at, cwd: cwd, session: session, e)
}
func text(_ s: String) -> [String: Any] { ["type": "text", "text": s] }
let toolUse: [String: Any] = ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]]
let thinking: [String: Any] = ["type": "thinking", "thinking": "想一想"]
func toolResult(_ at: Date, cwd: String, session: String, size: Int = 200) -> [String: Any] {
    ccUser([["type": "tool_result", "tool_use_id": "t1", "content": String(repeating: "x", count: size)]], at, cwd: cwd, session: session,
           ["toolUseResult": ["stdout": String(repeating: "y", count: size), "stderr": ""]])
}

/// git（测试自己建仓库用；AgentGit 不跑这些）
@discardableResult
func git(_ args: [String], in dir: URL, env: [String: String] = [:]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    var e = ProcessInfo.processInfo.environment
    for (k, v) in env { e[k] = v }
    p.environment = e
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    try? p.run()
    let d = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: d, encoding: .utf8) ?? ""
}

func commit(_ dir: URL, _ file: String, _ msg: String, at: Date, email: String = "me@example.com") {
    try? msg.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
    git(["add", "-A"], in: dir)
    let d = iso(at)
    git(["-c", "user.name=T", "-c", "user.email=\(email)", "commit", "-q", "-m", msg], in: dir,
        env: ["GIT_AUTHOR_DATE": d, "GIT_COMMITTER_DATE": d, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_EMAIL": email])
}

/// 一个项目目录（git 仓库）：两个在这段时间里的提交、一个以前的、一个别人的
func makeRepo(_ name: String) -> URL {
    let d = home.appendingPathComponent("Projects/\(name)", isDirectory: true)
    try? fm.createDirectory(at: d, withIntermediateDirectories: true)
    git(["init", "-q", "-b", "main"], in: d)
    git(["config", "user.email", "me@example.com"], in: d)
    commit(d, "a.txt", "很早以前的提交", at: ago(60 * 24 * 10))
    commit(d, "b.txt", "改首页模板", at: ago(120))
    commit(d, "c.txt", "别人推上来的提交", at: ago(100), email: "other@example.com")
    commit(d, "d.txt", "修手机上的字号", at: ago(60))
    return d
}

func realpath(_ u: URL) -> String { AgentSessionExclusions.norm(u.resolvingSymlinksInPath().path) }

let limits = AgentExcerptLimits()
let sources = AgentSessions.sources(claudeRoot: claudeRoot, codexRoot: codexRoot)
let ccSource = sources[0], codexSource = sources[1]

// MARK: - 1. Claude Code：只要人打的话和每轮最后一段回复

let blog = makeRepo("blog")
let blogPath = blog.path
let ccDir = claudeRoot.appendingPathComponent("-home-Projects-blog", isDirectory: true)
let s1 = "11111111-1111-4111-8111-111111111111"
let s1File = ccDir.appendingPathComponent(s1 + ".jsonl")
let longInput = "把首页文章列表改成卡片样式，" + String(repeating: "要简洁一点", count: 120)
let longReply = "先看了模板。" + String(repeating: "中间的过程很长。", count: 300) + "最后：改好了，本地预览正常，手机上也对。"
write(s1File, [
    ["type": "summary", "summary": "改博客", "leafUuid": "x"],
    ccUser("<command-name>/clear</command-name>\n<command-message>clear</command-message>", ago(200), cwd: blogPath, session: s1),
    ccUser("Caveat: The messages below were generated by the user while running local commands. DO NOT respond.", ago(199), cwd: blogPath, session: s1, ["isMeta": true]),
    ccUser(longInput, ago(180), cwd: blogPath, session: s1),
    ccAI([thinking], ago(179), cwd: blogPath, session: s1),
    ccAI([toolUse], ago(179), cwd: blogPath, session: s1),
    toolResult(ago(178), cwd: blogPath, session: s1, size: 5000),
    ccAI([text("先看了模板，准备改。")], ago(177), cwd: blogPath, session: s1),
    ccAI([toolUse], ago(176), cwd: blogPath, session: s1),
    toolResult(ago(175), cwd: blogPath, session: s1),
    ccAI([text(longReply)], ago(170), cwd: blogPath, session: s1),
    ccUser("<system-reminder>记得先读文件</system-reminder>", ago(169), cwd: blogPath, session: s1),
    ccUser("<task-notification>后台任务做完了</task-notification>", ago(168), cwd: blogPath, session: s1, ["origin": ["kind": "task-notification"]]),
    ccUser("This session is being continued from a previous conversation that ran out of context.", ago(160), cwd: blogPath, session: s1, ["isCompactSummary": true]),
    ccUser("This session is being continued from a previous conversation. Summary: …", ago(159), cwd: blogPath, session: s1),
    ccUser("<local-command-stdout>ok</local-command-stdout>", ago(158), cwd: blogPath, session: s1),
    ccUser("子任务里的话", ago(157), cwd: blogPath, session: s1, ["isSidechain": true]),
    ccAI([text("子任务的回复")], ago(156), cwd: blogPath, session: s1, ["isSidechain": true]),
    ccUser("Stop hook feedback: 测试没过", ago(155), cwd: blogPath, session: s1),
    ccUser([text("手机上字号再大一点"), ["type": "image", "source": ["type": "base64", "data": "AAAA"]]], ago(150), cwd: blogPath, session: s1,
           ["origin": ["kind": "human"], "promptSource": "keyboard"]),
    ccAI([text("好，我改一下字号。")], ago(149), cwd: blogPath, session: s1),
    ccAI([toolUse], ago(149), cwd: blogPath, session: s1),
    ccUser([text("[Request interrupted by user for tool use]")], ago(148), cwd: blogPath, session: s1),
    ccUser("先别改了，明天再说", ago(140), cwd: blogPath, session: s1),
    ccAI([text("API Error: 529 overloaded")], ago(139), cwd: blogPath, session: s1, ["isApiErrorMessage": true]),
])

section("Claude Code：每轮 = 人打的那句 + 下一句人话之前 Agent 最后一段文字回复；不是人打的都滤掉") {
    let h = ccSource.head(s1File)
    eq(h?.cwd, blogPath, "开头读出工作目录（第一行没有 cwd 也认）")
    eq(h?.session, s1, "会话 id")
    guard let log = ccSource.read(s1File, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture) else { check(false, "读得出来"); return }
    eq(log.rounds.count, 3, "三轮：改卡片样式、字号、先别改了")
    eq(log.rounds.map { String($0.input.prefix(8)) }, ["把首页文章列表改", "手机上字号再大一", "先别改了，明天再"], "每轮人打的那句")
    check(log.rounds[0].input.count <= limits.input + 1 && log.rounds[0].input.hasSuffix("…"), "你说的那句留开头、截到 \(limits.input) 字")
    check(log.rounds[0].reply?.hasSuffix("最后：改好了，本地预览正常，手机上也对。") == true && log.rounds[0].reply!.hasPrefix("…"),
          "回复留结尾（结论在最后），中间那段「先看了模板，准备改」不要")
    check((log.rounds[0].reply?.count ?? 0) <= limits.reply + 1, "回复截到 \(limits.reply) 字")
    check(log.rounds[1].input.contains("（附了 1 张图）"), "贴了图的写一句")
    check(log.rounds[1].interrupted, "第二轮被你打断了")
    eq(log.rounds[1].reply, "好，我改一下字号。", "打断前最后一段回复")
    eq(log.rounds[2].reply, nil, "最后一轮只有出错提示：没有回复")
    eq(log.ending, .noReply, "最后一轮：你说了话，Agent 没回完就停了")
    let d = log.dropped
    for k in ["工具结果", "系统补的话（isMeta）", "系统注入的标签", "压缩后的续接摘要", "子任务（sidechain）", "钩子输出", "打断标记", "出错提示"] {
        check((d[k] ?? 0) > 0, "滤掉了：\(k)")
    }
    check(d.keys.contains { $0.hasPrefix("来源字段不是人") }, "来源字段写着通知的：滤掉")
    eq(log.rounds.contains { $0.input.contains("子任务") || $0.input.contains("后台任务") || $0.input.contains("记得先读") }, false, "子任务、通知、系统注入的话都不在")
    eq(log.branch, "main", "分支")
    // 这段时间以前的不要
    let late = ccSource.read(s1File, since: ago(145), mark: nil, limits: limits, deadline: .distantFuture)
    eq(late?.rounds.count, 1, "只留这段时间里的轮")
    eq(late?.totalRounds, 3, "整份几轮照样数得出")
}

section("Claude Code：只看 projects/<目录>/ 这一层（子任务目录不算）；被你打断的、正常结束的最后一轮") {
    let sub = ccDir.appendingPathComponent(s1 + "/subagents/agent-1.jsonl")
    write(sub, [ccUser("子任务", ago(30), cwd: blogPath, session: "sub")])
    let files = ccSource.files(modifiedSince: ago(600)).map(\.lastPathComponent)
    check(files.contains(s1 + ".jsonl") && !files.contains("agent-1.jsonl"), "subagents/ 下面的不列：\(files)")
    let f = ccDir.appendingPathComponent("22222222-2222-4222-8222-222222222222.jsonl")
    write(f, [ccUser("给页脚加备案号", ago(50), cwd: blogPath, session: "s2"), ccAI([text("加好了。")], ago(49), cwd: blogPath, session: "s2"),
              ccUser("再加一个深色模式", ago(40), cwd: blogPath, session: "s2"), ccAI([text("开始改")], ago(39), cwd: blogPath, session: "s2"),
              ccUser([text("[Request interrupted by user]")], ago(38), cwd: blogPath, session: "s2")])
    eq(ccSource.read(f, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)?.ending, .interrupted, "最后一轮被打断")
    let g = ccDir.appendingPathComponent("33333333-3333-4333-8333-333333333333.jsonl")
    write(g, [ccUser("文章页加目录", ago(30), cwd: blogPath, session: "s3"), ccAI([toolUse], ago(29), cwd: blogPath, session: "s3"),
              toolResult(ago(29), cwd: blogPath, session: "s3"), ccAI([text("加好了，目录跟着标题走。")], ago(28), cwd: blogPath, session: "s3")])
    eq(ccSource.read(g, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)?.ending, .done, "最后一段是文字回复：正常结束")
}

section("人打的话 vs 系统注入的：规则") {
    for t in ["<system-reminder>x</system-reminder>", "<task-notification>x", "<command-name>/model</command-name>", "<local-command-stdout>x",
              "<environment_context>x</environment_context>", "<user_instructions>x", "<permissions instructions>x", "<INSTRUCTIONS>x",
              "# AGENTS.md instructions for /x", "This session is being continued from a previous conversation", "Stop hook feedback: x"] {
        check(AgentHuman.injected(t) != nil, "注入的：\(t.prefix(24))")
    }
    for t in ["<div>帮我看看这段 HTML", "把 <title> 改一下", "周末去爬山", "<3 喜欢", "1 < 2 吗"] {
        check(AgentHuman.injected(t) == nil, "人打的：\(t)")
    }
    check(AgentHuman.isInterruptMarker("[Request interrupted by user for tool use]"), "打断标记")
    eq(AgentHuman.nonHumanOrigin(["origin.kind": "task-notification"]), "origin.kind 含 notification", "来源字段：通知")
    eq(AgentHuman.nonHumanOrigin(["origin.kind": "human", "promptSource": nil]), nil, "来源字段：人")
}

// MARK: - 2. Codex

let downloads = home.appendingPathComponent("Downloads-tidy", isDirectory: true)
try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)
let cal = Calendar(identifier: .gregorian)
func codexDay(_ d: Date, root: URL = codexRoot) -> URL {
    let c = cal.dateComponents([.year, .month, .day], from: d)
    return root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!), isDirectory: true)
}
func cx(_ type: String, _ at: Date?, _ payload: [String: Any]) -> [String: Any] {
    var o: [String: Any] = ["type": type, "payload": payload]
    if let at { o["timestamp"] = iso(at) }
    return o
}
let codexOld = codexDay(now).appendingPathComponent("rollout-old-format.jsonl")
write(codexOld, [
    cx("session_meta", ago(90), ["id": "c1", "timestamp": iso(ago(90)), "cwd": downloads.path, "originator": "codex_cli_rs", "git": ["branch": "main"]]),
    cx("response_item", ago(89), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<environment_context>\n<cwd>/x</cwd>\n</environment_context>"]]]),
    cx("response_item", ago(88), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "把下载文件夹按类型整理一下"]]]),
    cx("event_msg", ago(88), ["type": "user_message", "message": "把下载文件夹按类型整理一下", "images": []]),
    cx("response_item", ago(87), ["type": "reasoning", "summary": []]),
    cx("response_item", ago(87), ["type": "function_call", "name": "shell", "arguments": "{\"command\":[\"ls\"]}", "call_id": "c"]),
    cx("response_item", ago(86), ["type": "function_call_output", "call_id": "c", "output": String(repeating: "z", count: 3000)]),
    cx("event_msg", ago(85), ["type": "agent_message", "message": "先列了一下"]),
    cx("response_item", ago(85), ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "先列了一下"]]]),
    cx("event_msg", ago(84), ["type": "task_complete", "last_agent_message": "按类型分好了 4 个文件夹，截图单独放了一个。"]),
    cx("event_msg", ago(80), ["type": "user_message", "message": "超过一个月的安装包都删了吧", "images": []]),
    cx("response_item", ago(79), ["type": "function_call", "name": "shell", "arguments": "{}", "call_id": "d"]),
    cx("event_msg", ago(79), ["type": "turn_aborted", "reason": "interrupted"]),
])
let codexNew = codexDay(now).appendingPathComponent("rollout-new-format.jsonl")
write(codexNew, [
    cx("session_meta", ago(70), ["id": "c2", "timestamp": iso(ago(70)), "cwd": downloads.path, "source": "cli"]),
    cx("response_item", ago(69), ["type": "message", "role": "developer", "content": [["type": "input_text", "text": "<permissions instructions>只读</permissions instructions>"]]]),
    cx("response_item", ago(69), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "# AGENTS.md instructions for /x\n照这个做"],
                                                                                  ["type": "input_text", "text": "<environment_context>x</environment_context>"]]]),
    cx("response_item", ago(68), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "截图都挪进一个文件夹"]]]),
    cx("response_item", ago(67), ["type": "custom_tool_call", "name": "apply_patch", "input": "x", "call_id": "e"]),
    cx("response_item", ago(66), ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "挪好了，一共 37 张。"]]]),
    cx("event_msg", ago(66), ["type": "task_complete", "last_agent_message": "挪好了，一共 37 张截图。"]),
])
let codexMini = codexDay(now).appendingPathComponent("rollout-minimal.jsonl")
write(codexMini, [
    cx("session_meta", nil, ["id": "c3", "timestamp": iso(ago(20)), "cwd": downloads.path]),
    cx("response_item", nil, ["type": "message", "role": "user", "content": [["type": "input_text", "text": "空出 10 GB 了吗"]]]),
    cx("event_msg", nil, ["type": "task_complete", "last_agent_message": "空出 12 GB。"]),
])
let codexSub = codexDay(now).appendingPathComponent("rollout-subagent.jsonl")
write(codexSub, [cx("session_meta", ago(10), ["id": "c4", "cwd": downloads.path, "source": ["subagent": ["parent": "c2"]]]),
                 cx("event_msg", ago(10), ["type": "user_message", "message": "子任务"])])

section("Codex：有 user_message 事件的按事件；只有 response_item 的按 role 是 user 的（滤掉注入的上下文）；不带时间的用 session_meta 的；子任务不算") {
    let old = codexSource.read(codexOld, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)
    eq(old?.rounds.map(\.input), ["把下载文件夹按类型整理一下", "超过一个月的安装包都删了吧"], "两轮（response_item 里的同一句、环境上下文都不重复算）")
    eq(old?.rounds.first?.reply, "按类型分好了 4 个文件夹，截图单独放了一个。", "回复以 task_complete 的 last_agent_message 为准")
    eq(old?.ending, .interrupted, "最后一轮被打断（turn_aborted）")
    eq(old?.branch, "main", "分支（session_meta 的 git）")
    let new = codexSource.read(codexNew, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)
    eq(new?.rounds.map(\.input), ["截图都挪进一个文件夹"], "新格式：AGENTS.md、环境上下文、developer 都不算人说的")
    eq(new?.rounds.first?.reply, "挪好了，一共 37 张截图。", "最后一句回复")
    eq(new?.ending, .done, "做完了")
    let mini = codexSource.read(codexMini, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)
    eq(mini?.rounds.count, 1, "精简格式也认")
    check(abs((mini?.rounds.first?.at ?? .distantPast).timeIntervalSince(ago(20))) < 2, "行里没时间：用 session_meta 的")
    eq(codexSource.head(codexSub)?.subagent, true, "子任务（source 写着 subagent）")
    eq(codexSource.head(codexOld)?.cwd, downloads.path, "开头读出工作目录")
    eq(Set(codexSource.files(modifiedSince: ago(600)).map(\.lastPathComponent)),
       ["rollout-old-format.jsonl", "rollout-new-format.jsonl", "rollout-minimal.jsonl", "rollout-subagent.jsonl"], "按日期目录找 rollout-*.jsonl")
}

section("解析宽容：坏行、不认识的行跳过，字段缺了少一点信息，不出错") {
    let f = ccDir.appendingPathComponent("44444444-4444-4444-8444-444444444444.jsonl")
    try? ("{坏的 JSON\n" + jsonLine(["type": "something-new", "x": 1]) + "\n" + jsonLine(ccUser("查一下周末的天气", ago(25), cwd: blogPath, session: "s4"))
          + "\n" + jsonLine(["type": "assistant", "message": ["content": "不是数组的回复"], "timestamp": iso(ago(24))]) + "\n"
          + jsonLine(["type": "user", "message": ["role": "user"]]) + "\n").write(to: f, atomically: true, encoding: .utf8)
    let log = ccSource.read(f, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)
    eq(log?.rounds.count, 1, "认得出的那一轮")
    eq(log?.rounds.first?.reply, "不是数组的回复", "content 是字符串的回复也认")
    try? fm.removeItem(at: f)
}

// MARK: - 3. 不算的、项目根、git

section("不算的：工作目录在 ~/tapkite、TapKite 的应用数据目录、临时目录下的") {
    let ex = AgentSessionExclusions.standard(tapkiteRoots: [URL(fileURLWithPath: "/Users/someone/tapkite")])
    eq(ex.reason("/Users/someone/tapkite"), AgentSessionExclusions.tapkiteReason, "~/tapkite 本身")
    eq(ex.reason("/Users/someone/tapkite/work/x"), AgentSessionExclusions.tapkiteReason, "~/tapkite 下面")
    eq(ex.reason(NSHomeDirectory() + "/Library/Application Support/TapKite/x"), AgentSessionExclusions.tapkiteReason, "应用数据目录")
    eq(ex.reason("/tmp/x"), AgentSessionExclusions.tempReason, "/tmp")
    eq(ex.reason("/private/tmp/x"), AgentSessionExclusions.tempReason, "/private/tmp")
    eq(ex.reason("/private/var/folders/ab/T/x"), AgentSessionExclusions.tempReason, "/private/var/folders")
    eq(ex.reason(NSTemporaryDirectory() + "y"), AgentSessionExclusions.tempReason, "NSTemporaryDirectory")
    eq(ex.reason("/Users/someone/tapkite-site"), nil, "名字像但不是 ~/tapkite 下面的照算")
    eq(ex.reason("/Users/someone/Projects/blog"), nil, "普通项目照算")
}

section("项目根：git 仓库根（worktree 归到主仓库、子目录归到仓库）；不是 git 仓库的就是工作目录本身") {
    let g = AgentGit()
    let wt = home.appendingPathComponent("Projects/blog-feature", isDirectory: true)
    git(["worktree", "add", "-q", "-b", "feature", wt.path], in: blog)
    try? "没提交".write(to: wt.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
    try? fm.createDirectory(at: blog.appendingPathComponent("src/pages"), withIntermediateDirectories: true)
    let main = g.projectRoot(blogPath)
    eq(main.root, realpath(blog), "仓库根")
    check(main.isGit, "是 git 仓库")
    eq(g.projectRoot(wt.path).root, realpath(blog), "worktree 归到主仓库")
    eq(g.projectRoot(wt.path).worktree, realpath(wt), "记下它在哪个工作区")
    eq(g.projectRoot(blog.appendingPathComponent("src/pages").path).root, realpath(blog), "子目录归到仓库根")
    let plain = g.projectRoot(downloads.path)
    eq(plain.root, AgentSessionExclusions.norm(downloads.path), "不是 git 仓库：工作目录本身")
    check(!plain.isGit, "标成不是 git 仓库")
    eq(g.projectRoot(home.appendingPathComponent("gone").path).isGit, false, "目录已经不在了：不是 git 仓库，不出错")
}

section("TapKite 自己只跑 git rev-parse（认项目根）：log、status、fetch、checkout 这些一律不跑；命令卡住超时就停，按工作目录算") {
    let g = AgentGit()
    for bad in [["log"], ["status"], ["fetch"], ["pull"], ["checkout", "main"], ["push"], ["config", "user.email", "x@y"], ["config", "--get", "user.email"],
                ["reset", "--hard"], ["commit", "-m", "x"], ["worktree", "list"]] {
        check(!g.run(bad, in: blogPath).ok, "不跑：git \(bad.joined(separator: " "))")
    }
    check(g.run(["rev-parse", "--show-toplevel"], in: blogPath).ok, "rev-parse 照跑")
    eq(git(["config", "--get", "user.email"], in: blog).trimmingCharacters(in: .whitespacesAndNewlines), "me@example.com", "没被改")
    // 命令卡住（换成一个只会睡觉的假 git）：超时就停
    let fake = tmp.appendingPathComponent("slow-git.sh")
    try? "#!/bin/sh\nsleep 5\n".write(to: fake, atomically: true, encoding: .utf8)
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    var hang = AgentGit(); hang.timeout = 0.5
    hang.executable = fake.path
    let t0 = Date()
    let r = hang.run(["rev-parse", "--show-toplevel"], in: blogPath)
    check(!r.ok && r.timedOut && Date().timeIntervalSince(t0) < 3, "命令卡住：超时就停，记成超时")
    let pr = hang.projectRoot(blogPath)
    check(!pr.isGit && pr.root == AgentSessionExclusions.norm(blogPath), "认不出项目根：按工作目录算，不出错")
}

// MARK: - 4. 扫一遍：范围、排除、点名的新项目、编号

// 再造几份：TapKite 自己的、临时目录里的、没勾的老项目、一个新项目（有活动）、一个新项目（只是文件被碰了一下，这段时间没有人说话）
let tapkiteDir = claudeRoot.appendingPathComponent("-home-tapkite", isDirectory: true)
write(tapkiteDir.appendingPathComponent("aaaaaaaa-0000-4000-8000-000000000001.jsonl"), [ccUser("整理一下今天的对话", ago(30), cwd: tapkiteRoot.path, session: "t1")])
let tmpDir = claudeRoot.appendingPathComponent("-tmp", isDirectory: true)
write(tmpDir.appendingPathComponent("aaaaaaaa-0000-4000-8000-000000000002.jsonl"), [ccUser("试一下", ago(30), cwd: fakeTemp.appendingPathComponent("x").path, session: "t2")])
let oldProj = makeRepo("old-site")
write(claudeRoot.appendingPathComponent("-old/aaaaaaaa-0000-4000-8000-000000000003.jsonl"), [ccUser("改一下旧站", ago(30), cwd: oldProj.path, session: "t3"),
                                                                                            ccAI([text("改好了")], ago(29), cwd: oldProj.path, session: "t3")])
let hikeNotes = home.appendingPathComponent("hike-notes", isDirectory: true)
try? fm.createDirectory(at: hikeNotes, withIntermediateDirectories: true)
write(claudeRoot.appendingPathComponent("-hike/aaaaaaaa-0000-4000-8000-000000000004.jsonl"), [ccUser("整理爬山路线的笔记", ago(30), cwd: hikeNotes.path, session: "t4"),
                                                                                             ccAI([text("理好了三条")], ago(29), cwd: hikeNotes.path, session: "t4")])
let quiet = home.appendingPathComponent("quiet-proj", isDirectory: true)
try? fm.createDirectory(at: quiet, withIntermediateDirectories: true)
let quietFile = claudeRoot.appendingPathComponent("-quiet/aaaaaaaa-0000-4000-8000-000000000005.jsonl")
write(quietFile, [ccUser("很久以前的一句", ago(60 * 24 * 20), cwd: quiet.path, session: "t5"), ["type": "mode", "mode": "x", "sessionId": "t5"]])

// worktree 里的一份会话：归到 blog
let wtPath = home.appendingPathComponent("Projects/blog-feature").path
write(claudeRoot.appendingPathComponent("-home-Projects-blog-feature/aaaaaaaa-0000-4000-8000-000000000006.jsonl"),
      [ccUser("在分支上试一下深色模式", ago(25), cwd: wtPath, session: "t6"), ccAI([text("试好了，截图放在对话里。")], ago(24), cwd: wtPath, session: "t6")])

func fakeCut(_ e: AgentEnding) -> AgentSessionLog {
    AgentSessionLog(agent: AgentSessions.claudeCode, file: "/x/cut", session: nil, cwd: "/x", branch: nil,
                    rounds: [AgentRound(at: ago(10), input: "再试一次", interrupted: e == .interrupted, unfinished: true)], totalRounds: 1, ending: e, bytes: 0, endOffset: 0)
}

func baseConfig() -> AgentSessionsConfig {
    var c = AgentSessionsConfig()
    c.enabled = true
    c.projects = [realpath(blog), AgentSessionExclusions.norm(downloads.path)]
    c.known = c.projects + [realpath(oldProj)]
    return c
}

section("扫一遍：只读勾上的 Agent 和项目；TapKite 自己的、临时目录、子任务不算；没见过的新项目有活动才点名；按要紧的先后编号 P1、P2") {
    let scan = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions)
    let a = scan.run(since: ago(600), until: now)
    eq(a.projects.map(\.name), ["blog", "Downloads-tidy"], "两个项目（同一个项目的几份会话、worktree 合在一起）")
    eq(a.projects.map(\.key), ["P1", "P2"], "编号")
    eq(a.projects.first?.sessions.count, 4, "blog 四份会话（含 worktree 里的那份）")
    eq(a.projects.last?.agents, [AgentSessions.codex], "下载那个用的是 Codex")
    eq(a.stats.excluded[AgentSessionExclusions.tapkiteReason], 1, "TapKite 自己的 1 个")
    eq(a.stats.excluded[AgentSessionExclusions.tempReason], 1, "临时目录里的 1 个")
    eq(a.stats.excluded["子任务"], 1, "子任务 1 个")
    eq(a.stats.excluded["没勾的项目"], 3, "没勾的项目 3 个文件（老项目、新项目、碰了一下的）")
    eq(a.skipped.map(\.name), ["hike-notes"], "没见过、这段时间真有人说话的新项目才点名（见过没勾的老项目、只是文件被碰了一下的都不提）")
    check(!AgentScan.file(a).contains("hike-notes") && !AgentScan.file(a).contains("old-site") && !AgentScan.file(a).contains("爬山路线"),
          "没勾的项目一个字都不进摘录")
    eq(a.projects.map(\.verify), [true, false], "可以查证的：blog（git 仓库）；下载那个不是 git 仓库，不标")
    eq(a.projects.first?.trees, [realpath(blog), realpath(URL(fileURLWithPath: wtPath))], "blog 用到的工作区：主仓库和 worktree")
    check(a.stats.bytes > 0 && a.stats.read == 7, "真读了 7 个文件（blog 4 份 + Codex 3 份；子任务、TapKite 的、临时的、没勾的老项目只读了开头）：\(a.stats.read)")
    eq(a.stats.peeked, 2, "没见过的两个新项目各看了一眼有没有人说话")
    // 没勾的 Agent：那种的文件一个都不看
    var c2 = baseConfig(); c2.agents = [AgentSessions.claudeCode]
    let b = AgentScan(sources: sources, config: c2, exclusions: exclusions).run(since: ago(600), until: now)
    eq(b.projects.map(\.name), ["blog"], "Codex 没勾：只有 blog")
    check(b.notes.contains { $0.contains("Codex 没勾") }, "运行明细里写一句")
}

section("交给模型的摘录：开头几行（名字、Agent 和会话数、时间、可以查证的写明项目目录和 worktree、最后一轮的事实）、每轮两行；别处不带路径") {
    let a = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions).run(since: ago(600), until: now)
    let f = AgentScan.file(a)
    check(f.hasPrefix("# 其它项目的进展（TapKite 摘的："), "标题")
    check(f.contains("不要去读原始会话记录") && f.contains("标了「可以查证」的项目可以照提示语第 3 步只读地看它写的目录，其余只凭摘录写"),
          "说明：只用来写 projects，不读原始会话；可以查证的照第 3 步去看")
    check(f.contains("## P1 blog（Claude Code 4 份会话 · "), "项目一行：编号、名字、几份会话")
    check(f.contains("- 可以查证：项目目录 \(realpath(blog))；worktree \(realpath(URL(fileURLWithPath: wtPath)))"), "可以查证的：项目目录和各个 worktree（整理时去哪看）")
    check(f.contains("- 不是 git 仓库：只凭摘录写"), "不是 git 仓库的：只凭摘录")
    check(f.contains(" · 在 worktree blog-feature · 分支 "), "worktree 里的那份会话：写明在哪个 worktree、哪个分支")
    var noVerify = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions)
    noVerify.limits.verify = 0
    let nv = noVerify.run(since: ago(600), until: now)
    check(nv.projects.allSatisfy { !$0.verify } && AgentScan.file(nv).contains("- 这一轮不查证：只凭摘录写") && !AgentScan.file(nv).contains("可以查证："),
          "超出可以查证的个数的：写「这一轮不查证」，不写目录")
    check(f.contains("## P2 Downloads-tidy（Codex 3 份会话 · ") || f.contains("## P2 Downloads-tidy（Codex 2 份会话 · "), "Codex 的项目")
    // 最近那份会话断在半路的项目：开头写一行最后一轮的事实（TapKite 定的，停在哪照这个写）
    var cut = a.projects[0]
    cut.sessions = [fakeCut(.interrupted)]
    check(AgentScan.headLines(cut, calendar: .current).contains("- 最后一轮：被你打断了（TapKite 按记录定的，停在哪照这个写）"), "被打断：开头写明")
    cut.sessions = [fakeCut(.noReply)]
    check(AgentScan.headLines(cut, calendar: .current).contains { $0.hasPrefix("- 最后一轮：你说完以后 Agent 没回完就停了") }, "没回完：开头写明")
    check(!f.contains("- 最后一轮："), "正常结束的不写")
    check(f.contains("- 你（") && f.contains("  Agent："), "每轮两行")
    check(f.components(separatedBy: "\n").filter { $0.contains(home.path) || $0.contains(realpath(home)) }.allSatisfy { $0.hasPrefix("- 可以查证：") },
          "路径只在「可以查证」那一行")
    check(f.count <= limits.total, "整节不超过 \(limits.total) 字：\(f.count)")
    try? f.write(to: tmp.appendingPathComponent("agents-sample.md"), atomically: true, encoding: .utf8)
}

// MARK: - 5. 预算

func fakeLog(_ agent: String, rounds n: Int, start: Date, input: Int = 40, reply: Int = 200) -> AgentSessionLog {
    let rs = (0..<n).map { i in AgentRound(at: start.addingTimeInterval(Double(i) * 60), input: "第 \(i + 1) 轮：" + String(repeating: "说", count: input),
                                           reply: String(repeating: "回", count: reply) + "第 \(i + 1) 轮的结论", replyAt: start.addingTimeInterval(Double(i) * 60 + 30)) }
    return AgentSessionLog(agent: agent, file: "/x/\(UUID().uuidString)", session: nil, cwd: "/x", branch: "main", rounds: rs, totalRounds: n, ending: .done,
                           bytes: 0, endOffset: 0)
}

section("预算：每个项目不超过 \(limits.project) 字；超了保留每份会话的头一轮和最近几轮，中间写「中间略去 N 轮」；整节不超过 \(limits.total) 字") {
    let big = AgentProjectExcerpt(key: "P1", root: "/x/big", name: "big", isGit: true, sessions: [fakeLog(AgentSessions.claudeCode, rounds: 60, start: ago(500))],
                                  verify: true)
    let one = AgentScan.budgeted([big], limits: limits, calendar: .current)[0]
    check(one.text.count <= limits.project, "一个项目不超过 \(limits.project) 字：\(one.text.count)")
    check(one.text.contains("- 你（") && one.text.contains("第 1 轮："), "头一轮还在")
    check(one.text.contains("第 60 轮的结论") && one.text.contains("第 59 轮"), "最近几轮还在")
    check(one.text.contains("（中间略去 "), "中间写「中间略去 N 轮」")
    check(one.omitted > 0, "记下略去了几轮：\(one.omitted)")
    // 30 个项目：整节两万字以内，前 \(limits.projects) 个写正文，后面的只写一行
    let many = (0..<30).map { i in AgentProjectExcerpt(key: "P\(i + 1)", root: "/x/p\(i)", name: "p\(i)", isGit: false,
                                                      sessions: [fakeLog(AgentSessions.codex, rounds: 20, start: ago(400)), fakeLog(AgentSessions.claudeCode, rounds: 10, start: ago(300))]) }
    let b = AgentScan.budgeted(many, limits: limits, calendar: .current)
    let file = AgentScan.file(AgentActivity(since: ago(600), until: now, projects: b), limits: limits)
    check(file.count <= limits.total, "30 个项目：整节 \(file.count) 字，不超过 \(limits.total)")
    check(b.prefix(limits.projects).allSatisfy { $0.text.contains("- 你（") }, "前 \(limits.projects) 个有正文")
    check(b.dropFirst(limits.projects).allSatisfy { $0.text.contains("只列了名字") }, "后面的只写一行名字和数")
    check(b.prefix(limits.projects).allSatisfy { $0.text.count <= max(limits.projectFloor, (limits.total - 400) / limits.projects) + 20 }, "每个按平分的预算截")
    // 一句很长的话：截短（你说的留开头，Agent 说的留结尾）
    let lines = AgentScan.roundLines(AgentRound(at: now, input: String(repeating: "长", count: 900), reply: "开头" + String(repeating: "中", count: 2000) + "结论在这"),
                                     input: limits.input, reply: limits.reply, calendar: .current)
    check(lines[0].contains(String(repeating: "长", count: limits.input) + "…") && !lines[0].contains(String(repeating: "长", count: limits.input + 1)), "你说的留开头 \(limits.input) 字")
    check(lines[1].hasSuffix("结论在这") && !lines[1].contains("开头"), "Agent 说的留结尾")
}

// MARK: - 6. 读到哪、时间到了

section("读到哪：第二轮从上次读到的地方接着读（只读新加的）；文件变小了、换了一个从头读；起点比记号早的不用记号") {
    let marks = AgentMarkStore(url: tmp.appendingPathComponent("marks.json"))
    var scan = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions)
    scan.marks = marks
    _ = scan.run(since: ago(600), until: now)
    let reread = AgentMarkStore(url: tmp.appendingPathComponent("marks.json"))
    // 列目录时路径可能被规整成 /private/var/…：按文件名找那一份的键
    let key = reread.marks.keys.first { $0.hasSuffix(s1 + ".jsonl") } ?? s1File.path
    check(reread.marks[key] != nil, "记下了 blog 那份读到哪（存进文件）")
    // 过了一会儿：那份会话又说了两句
    let later = Date()
    append(s1File, [ccUser("首页的标题也换个字体", later.addingTimeInterval(0.2), cwd: blogPath, session: s1),
                    ccAI([text("换成了思源宋体。")], later.addingTimeInterval(1), cwd: blogPath, session: s1)])
    var scan2 = scan
    scan2.marks = AgentMarkStore(url: tmp.appendingPathComponent("marks.json"))
    let size = AgentSessions.stat(s1File)!.size
    let b = scan2.run(since: later, until: later.addingTimeInterval(10))
    check(b.stats.resumed >= 1, "接着上次读：\(b.stats.resumed) 个")
    check(b.stats.bytes < size / 4, "只读了新加的那一点：\(b.stats.bytes) / \(size) 字节")
    eq(b.projects.first?.sessions.first?.rounds.map(\.input), ["首页的标题也换个字体"], "新的一轮读到了")
    eq(b.projects.first?.sessions.first?.cwd, blogPath, "工作目录照记号接上")
    // 起点比记号早（比如上一轮没做成、重来一次）：不用后来的记号
    let m = scan2.marks!
    let st = AgentSessions.stat(s1File)!
    check(m.best(for: key, since: Date().addingTimeInterval(60), size: st.size, inode: st.inode) != nil, "起点在记号之后：用记号")
    check(m.best(for: key, since: ago(600), size: size, inode: st.inode) == nil, "起点在记号之前（比如上一轮没做成、重来）：从头读")
    check(m.best(for: key, since: Date().addingTimeInterval(60), size: 10, inode: st.inode) == nil, "文件变小了：不用记号")
    check(m.best(for: key, since: Date().addingTimeInterval(60), size: st.size, inode: st.inode &+ 1) == nil, "换了一个文件（inode 不同）：不用记号")
}

section("时间到了：用已经读到的，运行明细里写明") {
    var l = limits; l.seconds = 0
    let a = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions, limits: l).run(since: ago(600), until: now)
    check(a.stats.timedOut, "记成时间到了")
    check((a.stats.excluded["时间到了没读到"] ?? 0) > 0, "没读到的按原因数")
    check(a.notes.contains { $0.contains("还没读完，用了已经读到的") }, "运行明细写明")
}

// 独立的两个来源，避免其它文件的活动掩盖了这一份的误选或误收。
section("整份会话的工作目录都须属于同一项目，首次选择、摘录和增量读取都要检查") {
    let mixed = tmp.appendingPathComponent("scope")
    let ccRoot = mixed.appendingPathComponent("claude")
    let cxRoot = mixed.appendingPathComponent("codex")
    let ccFile = ccRoot.appendingPathComponent("sample/one.jsonl")
    let cxFile = codexDay(now, root: cxRoot).appendingPathComponent("rollout-one.jsonl")
    let ccOnly = [ClaudeCodeSessions(root: ccRoot)]
    let cxOnly = [CodexSessions(root: cxRoot)]
    let a = blogPath, b = oldProj.path
    let meta = cx("session_meta", ago(9), ["id": "case", "cwd": a, "git": ["branch": "test-branch"]])
    let input = cx("event_msg", ago(3), ["type": "user_message", "message": "输入-样例"])
    let answer = cx("event_msg", ago(2), ["type": "task_complete", "last_agent_message": "回复-样例"])
    func context(_ path: String) -> [String: Any] { cx("turn_context", ago(4), ["cwd": path]) }
    func initial(_ sources: [AgentSessionSource]) -> [String] {
        AgentScan.discover(sources: sources, exclusions: exclusions, since: AgentScan.discoveryStart(now), through: now).map(\.root)
    }
    func reject(_ sources: [AgentSessionSource], _ why: String) {
        let scan = AgentScan(sources: sources, config: baseConfig(), exclusions: exclusions)
        let activity = scan.run(since: ago(10), until: now)
        check(activity.isEmpty && activity.skipped.isEmpty && AgentScan.file(activity).isEmpty, "\(why)：不输出片段、分支或路径")
        eq(activity.stats.excluded, [AgentScanStats.unverifiedProject: 1], "\(why)：仅按匿名原因计数")
        eq(initial(sources), [], "\(why)：不作为自动勾选的依据")
    }
    write(cxFile, [meta, context(b), input, answer, context(a)])
    reject(cxOnly, "Codex 在另一项目工作，又切回原项目")
    write(cxFile, [cx("session_meta", ago(21 * 1440), ["cwd": a]), context(b), input, answer])
    reject(cxOnly, "新活动来自另一项目，不能按旧项目名首选")
    write(cxFile, [meta, input, cx("event_msg", ago(3), ["type": "exec_command_begin", "cwd": b]), answer])
    reject(cxOnly, "Codex 中途改变工作目录，事件本身不在摘录里")
    write(cxFile, [meta, input, context(tapkiteRoot.path), answer])
    reject(cxOnly, "Codex 进入 TapKite 自己的目录")
    write(cxFile, [meta, cx("turn_context", ago(6), [:]), input, answer])
    reject(cxOnly, "缺少新一轮的目录，不能沿用文件头的目录")
    write(cxFile, [meta, context("../elsewhere"), input, answer])
    reject(cxOnly, "不按 TapKite 进程的当前目录补全相对路径")
    let item = cx("response_item", ago(3), ["type": "message", "role":"user", "content":"另一种输入"])
    write(cxFile, [meta, context(b), item, answer])
    reject(cxOnly, "Codex 仅有 response_item 时仍看上下文")
    let gap: [String: Any] = ["type": "snapshot", "data": String(repeating: "x", count: 300_000)]
    write(cxFile, [cx("session_meta", ago(21 * 1440), ["cwd": a]), gap, context(b), gap, input, answer])
    reject(cxOnly, "首尾窗口之间缺少可核实的关联，尾部时间不能归到文件头")
    write(cxFile, [meta, input, cx("event_msg", ago(3), ["type": "tool_output", "result": ["cwd": b]]), answer])
    let nested = AgentScan(sources: cxOnly, config: baseConfig(), exclusions: exclusions).run(since: ago(10), until: now)
    check(nested.sessionCount == 1 && !AgentScan.file(nested).contains(b), "工具输出中的 cwd 既不改变项目，也不进摘录")
    write(cxFile, [meta, input, gap, answer])
    var shortLines = limits
    shortLines.maxLine = 4096
    let incomplete = AgentScan(sources: cxOnly, config: baseConfig(), exclusions: exclusions, limits: shortLines)
        .run(since: ago(10), until: now)
    check(incomplete.isEmpty && incomplete.stats.longLines == 1 && incomplete.stats.excluded[AgentScanStats.unverifiedProject] == 1,
          "超过单行上限后无法核实整份归属，不发送截断片段")
    let user = ccUser("输入-样例", ago(8), cwd: a, session: "case")
    let assistant = ccAI([text("回复-样例")], ago(2), cwd: a, session: "case")
    write(ccFile, [["type":"summary", "input":["cwd":b]], user, assistant])
    eq(ccOnly.first?.head(ccFile)?.cwd, a, "Claude 只按顶层目录识别文件头，忽略工具参数")
    write(ccFile, [user, ccAI([text("回复-样例")], ago(2), cwd: b, session: "case", ["gitBranch": "private-branch"])])
    reject(ccOnly, "Claude 回复属于另一个项目")
    write(ccFile, [user, toolResult(ago(5), cwd: b, session: "case"), assistant])
    reject(ccOnly, "Claude 中途只有工具结果标明了另一个项目")
    write(ccFile, [user, ccUser("第二轮", ago(4), cwd: b, session: "case"), assistant])
    reject(ccOnly, "Claude 同一文件跨项目再切回")
    let submodule = blog.appendingPathComponent("dependency")
    let modules = blog.appendingPathComponent(".git/modules")
    try? fm.createDirectory(at: modules, withIntermediateDirectories: true)
    git(["init", "-q", "--separate-git-dir", modules.appendingPathComponent("dependency").path, submodule.path], in: blog)
    let identity = AgentGit().projectRoot(submodule.path)
    check(identity.isGit && identity.root == realpath(submodule), "子模块的 git 目录位于主仓库内部，顶层仍然独立")
    let link = blog.appendingPathComponent("other")
    try? fm.createSymbolicLink(at: link, withDestinationURL: oldProj)
    let prefix = home.appendingPathComponent("Projects/blog-independent")
    try? fm.createDirectory(at: prefix, withIntermediateDirectories: true)
    git(["init", "-q"], in: prefix)
    for path in [submodule.path, link.path, prefix.path] {
        write(cxFile, [meta, context(path), input, answer])
        reject(cxOnly, "子模块、指向别处的符号链接、前缀相同的目录均不归并")
    }
    let child = blog.appendingPathComponent("src/pages").path
    write(cxFile, [meta, context(child), input, context(wtPath), answer])
    write(ccFile, [user, toolResult(ago(5), cwd: child, session: "case"), ccAI([text("完成")], ago(2), cwd: wtPath, session: "case")])
    let both = AgentSessions.sources(claudeRoot: ccRoot, codexRoot: cxRoot)
    eq(initial(both), [realpath(blog)], "同一仓库的子目录和 worktree 仍可首选")
    let allowed = AgentScan(sources: both, config: baseConfig(), exclusions: exclusions).run(since: ago(10), until: now)
    eq(allowed.sessionCount, 2, "同一仓库的两份会话都保留")
    eq(allowed.projects.first?.trees, [realpath(blog), realpath(URL(fileURLWithPath: wtPath))], "保留核实过的 worktree")
    check(!AgentScan.file(allowed).contains("test-branch"), "不能用主仓库的分支概括横跨多个工作区的会话")
    let same = blog.appendingPathComponent("pages-link")
    try? fm.createSymbolicLink(at: same, withDestinationURL: URL(fileURLWithPath: child))
    write(cxFile, [meta, context(same.path), input, answer])
    eq(AgentScan(sources: cxOnly, config: baseConfig(), exclusions: exclusions).run(since: ago(10), until: now).sessionCount, 1,
       "链接指向已核实的同一仓库子目录时保留")

    // B 的目录变化与实际对话落在相邻两次扫描之间，不能从空的第二次扫描接出一份假 A。
    let marks = mixed.appendingPathComponent("marks.json")
    func rescan(_ from: Date, _ until: Date) -> AgentActivity {
        AgentScan(sources: cxOnly, config: baseConfig(), exclusions: exclusions,
                  marks: AgentMarkStore(url: marks)).run(since: from, until: until)
    }
    write(cxFile, [meta, cx("event_msg", ago(8), ["type":"user_message", "message":"本项目"])])
    eq(rescan(ago(10), ago(7)).sessionCount, 1, "首次正常扫描")
    append(cxFile, [context(b)])
    check(rescan(ago(7), ago(3.5)).isEmpty, "只新增了切换目录的那一行")
    let afterSwitch = AgentMarkStore(url: marks)
    let key = afterSwitch.marks.keys.first { $0.hasSuffix("rollout-one.jsonl") } ?? cxFile.path
    check(afterSwitch.marks[key]?.last?.at == ago(7), "混根后不推进续读位置")
    append(cxFile, [input, answer])
    check(rescan(ago(3.5), now).isEmpty, "增量读取不会越过项目切换标记")

    // 旧版本只写入文件头的 cwd，指针可能已经越过被排除项目的上下文。
    write(cxFile, [meta, context(b)])
    let st = AgentSessions.stat(cxFile)!
    let legacy = AgentMarkStore(url: marks)
    legacy.record(key, AgentFileMark(offset: st.size, at: ago(3.5), size: st.size, inode: st.inode, cwd: a, session: "case", branch: nil), now: now)
    legacy.save()
    append(cxFile, [input, answer])
    let migrated = rescan(ago(3.5), now)
    check(migrated.isEmpty && migrated.stats.resumed == 0, "旧版标记缺少项目核验，必须从头读")

    // 没勾项目走的是预读路径，也不能凭越界活动把它报作新项目。
    var empty = baseConfig()
    empty.projects = []; empty.known = []
    let peek = AgentScan(sources: cxOnly, config: empty, exclusions: exclusions, marks: AgentMarkStore(url: marks))
    let peeked = peek.run(since: ago(10), until: now)
    check(peeked.skipped.isEmpty && peeked.isEmpty && peek.marks?.marks[key]?.last?.at == ago(3.5), "预读不点名、不推进混根会话")
}

// MARK: - 7. 设置

section("设置：默认开；第一次发现把项目都勾上、都算见过；之后再打开不动勾选；去掉一个、勾一个；看过就算见过") {
    let d = AgentSessionsConfig()
    check(d.enabled && d.projects.isEmpty && d.firstOn == nil, "默认开，尚未发现项目")
    eq(d.agents, AgentSessions.allAgents, "Agent 默认两种都算")
    let on = d.turningOn(discovered: ["/p/a", "/p/b"], now: now)
    eq(on.projects, ["/p/a", "/p/b"], "第一次打开：都勾上")
    eq(on.known, ["/p/a", "/p/b"], "都算见过")
    let off = on.setting(project: "/p/b", on: false)
    eq(off.projects, ["/p/a"], "当场去掉一个")
    let again = off.turningOff().turningOn(discovered: ["/p/a", "/p/b", "/p/c"], now: now)
    eq(again.projects, ["/p/a"], "之后再打开：新出现的不自动勾上，去掉的也不回来")
    check(again.known.contains("/p/c"), "这一刻发现的算见过")
    eq(on.seeing(["/p/d"]).known, ["/p/a", "/p/b", "/p/d"], "设置里列出过就算见过")
    eq(on.setting(agent: AgentSessions.codex, on: false).agents, [AgentSessions.claudeCode], "去掉 Codex")
    let ud = UserDefaults(suiteName: "tapkite-agent-sessions-test-\(UUID().uuidString.prefix(6))")!
    AgentSessionsConfig.defaults = ud
    AgentSessionsConfig.save(on)
    eq(AgentSessionsConfig.load(), on, "存取")
    AgentSessionsConfig.defaults = .standard
}

section("首次进入时冻结范围，延迟到后台或重启后也不会自动加入新项目") {
    let through = ago(1800)
    let available = AgentSessionsConfig().limitingInitialSelection(through: through)
    let encoded = try! JSONEncoder().encode(available)
    let restored = try! JSONDecoder().decode(AgentSessionsConfig.self, from: encoded)
    eq(restored.limitingInitialSelection(through: now).initialThrough, through, "截止时间不能在下一次打开时扩大")
    let recent = AgentDiscoveredProject(root: "/sample/old", name: "已有", agents: [AgentSessions.codex], sessions: 1, last: ago(2000))
    var added = recent
    added.root = "/sample/new"; added.last = ago(1799)
    var expired = recent
    expired.root = "/sample/expired"; expired.last = AgentScan.discoveryStart(through).addingTimeInterval(-1)
    let selection = restored.initialSelection([recent, added, expired], now: now)
    eq(selection.projects, [recent.root], "只选入确认前十四天出现过的项目")
    check(selection.firstOn != nil && selection.initialThrough == nil, "确认过的清单不再需要暂存截止时间")
    check(selection.setting(project: recent.root, on: false).initialSelection([recent], now: now).projects.isEmpty,
          "调整范围后不重新加入手动取消的项目")
    check(AgentSessionsConfig().turningOff().limitingInitialSelection(through: through).initialThrough == nil,
          "明确关闭后不初始化项目")
    let file = tmp.appendingPathComponent("initial-window.jsonl")
    let interval = AgentScan.discoveryStart(through)...through
    write(file, [["type":"user", "timestamp":iso(ago(2000))], ["type":"assistant", "timestamp":iso(ago(1799))]])
    check(AgentScan.confirmedActivity(file, in:interval) != nil, "只接受窗口内的会话时间戳")
    write(file, [["type":"assistant", "timestamp":iso(ago(1799))], ["type":"user", "timestamp":"?"]])
    check(AgentScan.confirmedActivity(file, in:interval) == nil, "刚写入且 mtime 新也不能替代事件日期")
    write(file, [["type":"user", "timestamp":iso(ago(2000))], ["type":"user", "text":String(repeating:"A", count:700_000)]])
    check(AgentScan.confirmedActivity(file, in:interval) != nil, "跨越超长行后可以核对文件头")
    write(file, [["type":"user", "text":String(repeating:"B", count:700_000)], ["type":"event_msg", "timestamp":iso(ago(1900))]])
    check(AgentScan.confirmedActivity(file, in:interval) != nil, "可以核对尾部完整的事件")
    try? FileManager.default.removeItem(at: file)
}

section("后台首次整理自动选项目；不覆盖用户明确关掉、取消勾选或空列表；发现与设置页同时完成") {
    let suite = "tapkite-agent-scan-test-\(UUID().uuidString)"
    let ud = UserDefaults(suiteName: suite)!
    AgentSessionsConfig.defaults = ud
    defer { ud.removePersistentDomain(forName: suite); AgentSessionsConfig.defaults = .standard }
    let initial = AgentSessionsConfig.load()
    check(initial.enabled && initial.firstOn == nil, "没保存过设置时默认打开")
    let first = AgentScan(sources: sources, config: initial, exclusions: exclusions)
    func scan(_ pending: AgentScan, concurrent: () -> Void = {}) -> AgentActivity? {
        var done = false
        var result: AgentActivity?
        pending.runForDream(since: ago(600), until: now) { result = $0; done = true }
        concurrent()
        let deadline = Date().addingTimeInterval(10)
        while !done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        check(done, "扫描在时限内完成")
        return result
    }
    let staleRoot = home.appendingPathComponent("Projects/synced", isDirectory: true)
    try? fm.createDirectory(at: staleRoot, withIntermediateDirectories: true)
    let staleFile = claudeRoot.appendingPathComponent("-synced/\(UUID().uuidString).jsonl")
    write(staleFile, [ccUser("上月的旧会话", ago(31 * 24 * 60), cwd: staleRoot.path, session: "synced")])
    defer { try? fm.removeItem(at: staleFile) }
    eq(initial.initialCutoff(at: now), now, "没预存截止日期也要按会话事件筛选")
    check(AgentScan.discover(sources: sources, exclusions: exclusions, since: AgentScan.discoveryStart(now))
        .contains { $0.root == realpath(staleRoot) }, "刚同步的旧会话可以列为手选项目")
    let activity = scan(first)
    let c = AgentSessionsConfig.load()
    eq(c.firstOn, now, "首次整理也会记下初始化时刻")
    let recent = AgentScan.discover(sources: sources, exclusions: exclusions, since: AgentScan.discoveryStart(now), through: now)
    eq(Set(c.projects), Set(recent.map(\.root)), "同设置页的近 14 天项目")
    check(!c.projects.contains(realpath(staleRoot)), "后台初次勾选不把文件同步时间当作会话时间")
    check(c.initialCutoff(at: now) == nil, "已有选择时仍可发现新项目供手选")
    eq(c.known, c.projects, "首轮即记为见过")
    check(activity?.projects.contains { $0.name == "blog" } == true, "首轮就有工作内容，不用等打开设置")
    let excluded = c.setting(project: realpath(oldProj), on: false).setting(agent: AgentSessions.codex, on: false)
    check(activity?.permitted(by: excluded) == false, "关闭来源之后不能沿用原摘录")
    ud.removeObject(forKey: AgentSessionsConfig.defaultsKey)
    let updated = scan(first) { AgentSessionsConfig.save(excluded) }
    eq(AgentSessionsConfig.load(), excluded, "设置页先完成，后台不覆盖取消勾选")
    check(updated?.projects.contains { $0.name == "blog" } == true && updated?.permitted(by: excluded) == true,
          "本轮按照最新项目和来源摘录")
    ud.removeObject(forKey: AgentSessionsConfig.defaultsKey)
    let disabled = scan(first) { AgentSessionsConfig.save(initial.turningOff()) }
    check(disabled == nil && AgentSessionsConfig.load() == initial.turningOff(), "首次发现期间关闭，摘录取消且不再自动打开")
    let closed = AgentScan(sources: sources, config: excluded.turningOff(), exclusions: exclusions)
    eq(closed.run(since: ago(600), until: now).stats.files, 0, "关闭后不读会话")
    ud.removeObject(forKey: AgentSessionsConfig.defaultsKey)
    let empty = AgentSessionsConfig.initializeForScan([], now: now)
    eq(AgentSessionsConfig.initializeForScan(recent, now: now), empty, "初次没有项目，后续出现也不默认勾")
    ud.removeObject(forKey: AgentSessionsConfig.defaultsKey)
    _ = scan(first) { AgentSessionsConfig.save(initial.setting(agent: AgentSessions.codex, on: false)) }
    eq(Set(AgentSessionsConfig.load().projects), Set(recent.filter { $0.agents.contains(AgentSessions.claudeCode) }.map(\.root)),
       "后台首次发现期间关闭 Codex，不自动选它独有的项目")
    ud.set(Data("broken".utf8), forKey: AgentSessionsConfig.defaultsKey)
    check(!AgentSessionsConfig.load().enabled, "读不懂旧配置时不自动扩展权限")
}

section("设置页列项目：最近有会话的项目（只读开头），TapKite 自己的、临时目录、子任务不算；几份会话、哪几种 Agent") {
    let found = AgentScan.discover(sources: sources, exclusions: exclusions, since: ago(600))
    let names = found.map(\.name)
    check(names.contains("blog") && names.contains("Downloads-tidy") && names.contains("hike-notes") && names.contains("old-site"), "列出来了：\(names)")
    check(!names.contains("tapkite") && !names.contains("x"), "TapKite 自己的、临时目录的不列")
    eq(found.first { $0.name == "Downloads-tidy" }?.sessions, 3, "Codex 三份（子任务不算）")
    eq(found.first { $0.name == "blog" }?.agents, [AgentSessions.claudeCode], "哪种 Agent")
}

// MARK: - 8. 大文件的速度

section("大文件：流式读、字节上先筛，只解析要的行；很长的行跳过。量一下速度") {
    let bigDir = home.appendingPathComponent("Projects/big", isDirectory: true)
    try? fm.createDirectory(at: bigDir, withIntermediateDirectories: true)
    let f = claudeRoot.appendingPathComponent("-big/bbbbbbbb-0000-4000-8000-000000000001.jsonl")
    try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: f.path, contents: nil)
    let h = try! FileHandle(forWritingTo: f)
    let mb = String(repeating: "x", count: 1 << 20)
    var rounds = 0
    let t0 = ago(500)
    func put(_ o: [String: Any]) { h.write((jsonLine(o) + "\n").data(using: .utf8)!) }
    for r in 0..<40 {
        let at = t0.addingTimeInterval(Double(r) * 600)
        put(ccUser("第 \(r + 1) 件：把这批图压缩一下", at, cwd: bigDir.path, session: "big"))
        rounds += 1
        for k in 0..<5 {
            put(ccAI([toolUse], at.addingTimeInterval(Double(k)), cwd: bigDir.path, session: "big"))
            // 1 MB 的工具输出
            put(ccUser([["type": "tool_result", "tool_use_id": "t", "content": mb]], at.addingTimeInterval(Double(k) + 0.5), cwd: bigDir.path, session: "big",
                       ["toolUseResult": ["stdout": "", "stderr": ""]]))
        }
        // 每轮一行 3 MB 的整份请求存档（不是 user / assistant）
        put(["type": "api-request", "sessionId": "big", "timestamp": iso(at), "tail": [String(repeating: "q", count: 3 << 20)]])
        put(ccAI([text("压好了第 \(r + 1) 批，省了 40%。")], at.addingTimeInterval(9), cwd: bigDir.path, session: "big"))
    }
    // 一行 70 MB（比单行上限还长）：跳过
    put(["type": "api-request", "sessionId": "big", "tail": [String(repeating: "w", count: 70 << 20)]])
    put(ccUser("最后再看一眼", t0.addingTimeInterval(40 * 600), cwd: bigDir.path, session: "big"))
    put(ccAI([text("都好了。")], t0.addingTimeInterval(40 * 600 + 5), cwd: bigDir.path, session: "big"))
    rounds += 1
    try? h.close()
    let size = AgentSessions.stat(f)!.size
    let start = Date()
    let log = ccSource.read(f, since: ago(600), mark: nil, limits: limits, deadline: .distantFuture)
    let secs = Date().timeIntervalSince(start)
    let mbps = Double(size) / 1_048_576 / max(secs, 0.001)
    print(String(format: "    （造的大文件 %.0f MB，读完 %.2f 秒，%.0f MB/秒）", Double(size) / 1_048_576, secs, mbps))
    eq(log?.rounds.count, rounds, "每轮都认出来了")
    eq(log?.rounds.last?.reply, "都好了。", "最后一轮的回复")
    eq(log?.longLines, 1, "70 MB 那一行跳过了")
    check(secs < 20, "读完不超过 20 秒")
    try? "\(Int(size)) \(secs)".write(to: tmp.appendingPathComponent("speed.txt"), atomically: true, encoding: .utf8)
    try? fm.removeItem(at: f)
}

print("\n" + (failed == 0 ? "全部通过：\(passed) 项" : "\(failed) 项失败（\(passed) 项通过）"))
try? fm.removeItem(at: tmp)
exit(failed == 0 ? 0 : 1)
