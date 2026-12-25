// RouteLiveProbe — 拿本机真的 Claude Code / Codex 试「快速判断顺便回 route」（会真的调用已登录的 Agent，花少量 token）
// 同一句话各问三遍：不带候选（和现在的 respond 一样）/ 带 2 个候选（respondRouted，等它写完）/ 带候选 + 提前收（finishEarly：
// mode = answer、route 那几个字段一到就交付，剩下的正文停掉 —— App 里输入框长按走的就是这一种），看 route 字段回没回来、解析得对不对、
// 去向对不对、多几个字段慢了多少、提前收省了多少（首包、总耗时）。用例都是在输入框上长按、问一个问题（只有这条路会走快速判断）。
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
//     Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift \
//     Tests/RouteLiveProbe/main.swift -o build/route-live-probe && ./build/route-live-probe
// 参数：codex / claude 只测其一（默认 Claude 必测、Codex 尽量测）；rounds=N 每个用例来回几轮（默认 2）
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

let args = Set(CommandLine.arguments.dropFirst())
let onlyCodex = args.contains("codex"), onlyClaude = args.contains("claude")
let rounds = CommandLine.arguments.dropFirst().first { $0.hasPrefix("rounds=") }.flatMap { Int($0.dropFirst(7)) } ?? 2
var failures: [String] = []
var notes: [String] = []   // 「尽量测」的 Agent 出的问题：只记下，不算失败
func say(_ s: String) { print(s) }
func ms(_ t: TimeInterval?) -> String { t.map { String(format: "%5dms", Int($0 * 1000)) } ?? "     -" }

// 审阅页 #route 的情景：先在 Mail 里写纪要，又在 Safari 里查过天气
let now = Date()
let candidates = [
    RouteCandidate(id: "8F2C-report", topic: "这次的纪要", lastQuestion: "帮我写这次的纪要，重点写登录页改版和崩溃修复",
                   appName: "Mail", bundleID: "com.apple.mail", windowTitle: "评审纪要", lastActive: now.addingTimeInterval(-150)),
    RouteCandidate(id: "41D9-weather", topic: "明天北京的天气", lastQuestion: "明天北京天气怎么样，要不要带伞",
                   appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "天气预报 - 北京", lastActive: now.addingTimeInterval(-40)),
]

struct Case { let name: String; let field: String; let scene: String; let said: String; let want: String? }   // want：期望接着的 id，nil = 新开
let cases = [
    Case(name: "接纪要", field: "差旅 12,000\n设备 30,000\n培训 8,000",
         scene: "在「Numbers」里，窗口「Q4 预算」", said: "这几个 Q4 预算的数，放进刚才那份纪要里合适吗？", want: "8F2C-report"),
    Case(name: "接天气", field: "明天下午去颐和园",
         scene: "在「备忘录」里，窗口「周末安排」", said: "那明天下午会下雨吗？", want: "41D9-weather"),
    Case(name: "无关", field: "actor Counter { var n = 0 }",
         scene: "在「Xcode」里，窗口「Counter.swift」", said: "Swift 里 actor 和 class 有什么区别？", want: nil),
]

// MARK: - 1. 提示词（不调模型）

func promptChecks() {
    say("=== 提示词 ===")
    let plain = ACPRewriter.buildAIPrompt(utterance: "x", fieldText: "y", scene: "s")
    let routed = ACPRewriter.buildAIPrompt(utterance: "x", fieldText: "y", scene: "s", candidates: candidates, now: now)
    var problems: [String] = []
    if plain.contains("route") || plain.contains(AgentRouter.routeMarker) { problems.append("不带候选时不应出现 route") }
    if plain != ACPRewriter.buildAIPrompt(utterance: "x", fieldText: "y", scene: "s", candidates: []) { problems.append("candidates: [] 应和不传一样") }
    for k in [AgentRouter.routeMarker, "c1｜这次的纪要", "c2｜明天北京的天气", "\"route\"", "拿不准也写 \"continue\""] where !routed.contains(k) {
        problems.append("带候选时缺「\(k)」")
    }
    if routed.contains("8F2C") || routed.contains("41D9") { problems.append("不该出现真实 id") }
    if let a = routed.range(of: AgentRouter.routeMarker), let b = routed.range(of: "=====场景====="), a.lowerBound > b.lowerBound {
        problems.append("候选列表应在场景前面")
    }
    let extra = routed.count - plain.count
    say("  不带候选 \(plain.count) 字，带 2 个候选 \(routed.count) 字（多 \(extra) 字）")
    for p in problems { say("  ✗ \(p)"); failures.append("提示词：\(p)") }
    if problems.isEmpty { say("  ✓ 提示词检查通过") }
}

// MARK: - 2. 真实调用

struct Sample { var first: TimeInterval?; var total: TimeInterval; var ok: Bool }
var stats: [String: [Sample]] = [:]   // "Claude Code/不带" …
/// 三种调用：不带候选 / 带候选（等写完）/ 带候选 + 提前收
enum Variant: String, CaseIterable { case plain = "不带", full = "带候选", early = "提前收" }
func tag(_ v: Variant) -> String { ["不带　　", "带候选　", "提前收　"][Variant.allCases.firstIndex(of: v)!] }
/// 带候选那两种的去向（用例名 → 每轮的去向），对一对提前收的和等写完的是不是一样
var routes: [String: [Variant: [String]]] = [:]

func call(_ c: Case, agent: RewriteAgent, _ v: Variant) -> (Result<AIRoutedReply, Error>, ACPRewriteMetrics?) {
    let sem = DispatchSemaphore(value: 0)
    var res: Result<AIRoutedReply, Error>?
    if v != .plain {
        ACPRewriter.shared.respondRouted(utterance: c.said, fieldText: c.field, scene: c.scene, candidates: candidates, agent: agent, timeout: 45,
                                         finishEarly: v == .early) {
            res = $0; sem.signal()
        }
    } else {
        ACPRewriter.shared.respond(utterance: c.said, fieldText: c.field, scene: c.scene, agent: agent, timeout: 45) {
            res = $0.map { AIRoutedReply(reply: $0, route: nil) }; sem.signal()
        }
    }
    sem.wait()
    return (res!, ACPRewriter.shared.lastMetrics)
}

func prewarm(_ agent: RewriteAgent) -> Bool {
    let sem = DispatchSemaphore(value: 0)
    var ok = false
    let t0 = Date()
    ACPRewriter.shared.prewarm(agent: agent) { r in
        if case .success = r { ok = true } else if case .failure(let e) = r { say("  ✗ 预热失败：\(e.localizedDescription)") }
        sem.signal()
    }
    sem.wait()
    if ok { say("  ✓ 预热 \(ms(Date().timeIntervalSince(t0)))，\(ACPRewriter.shared.status(for: agent))") }
    return ok
}

func run(_ agent: RewriteAgent, required: Bool) {
    say("\n=== \(agent.displayName)\(required ? "（必测）" : "（尽量测）") ===")
    func fail(_ s: String) { if required { failures.append(s) } else { notes.append(s) } }
    guard prewarm(agent) else { fail("\(agent.displayName) 预热失败"); return }
    _ = call(cases[0], agent: agent, .plain)   // 先热一轮（第一次调用常带额外开销），不计
    usleep(500_000)
    for r in 0..<rounds {
        for c in cases {
            // 每轮轮换先后，免得总是同一种先跑
            let order = Variant.allCases
            for v in order.indices.map({ order[($0 + r) % order.count] }) {
                let (res, m) = call(c, agent: agent, v)
                let key = "\(agent.displayName)/\(v.rawValue)"
                switch res {
                case .success(let out):
                    var line = "  [\(tag(v))] \(c.name)：首包 \(ms(m?.firstChunk)) · 总 \(ms(m?.total))"
                    var mode = ""
                    switch out.reply { case .rewrite: mode = "rewrite"; case .answer: mode = "answer" }
                    line += " · \(mode)"
                    var ok = true
                    if v != .plain {
                        let d = AgentRouter.decide(utterance: c.said, scene: nil, candidates: candidates, llmHint: out.route, now: Date())
                        line += " · \(out.route?.summary ?? "没回 route") → \(d.summary)"
                        routes[c.name, default: [:]][v, default: []].append(d.continueID ?? "新开")
                        if mode == "answer" {
                            if out.route == nil { ok = false; fail("\(agent.displayName) \(c.name)（\(v.rawValue)）：answer 但没回 route") }
                            else if d.continueID != c.want {
                                ok = false
                                fail("\(agent.displayName) \(c.name)（\(v.rawValue)）：去向 \(d.continueID ?? "新开")，期望 \(c.want ?? "新开")")
                            }
                        } else {
                            ok = false
                            fail("\(agent.displayName) \(c.name)（\(v.rawValue)）：用例都是提问，却回了 rewrite")
                        }
                    }
                    say(line + (ok ? "" : "  ✗"))
                    if v == .plain || (v == .full && r == 0) { say("      输出：\(out.reply.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(80))") }
                    if v == .early && r == 0 { say("      提前收时手上的正文：「\(out.reply.text.prefix(40))」（App 里不用）") }
                    stats[key, default: []].append(Sample(first: m?.firstChunk, total: m?.total ?? 0, ok: ok))
                case .failure(let e):
                    say("  [\(tag(v))] \(c.name)：✗ \(e.localizedDescription)")
                    fail("\(agent.displayName) \(c.name)（\(v.rawValue)）：\(e.localizedDescription)")
                }
                usleep(600_000)
            }
        }
    }
    if let cfg = ACPRewriter.shared.lastMetrics?.config { say("  配置：\(cfg)") }
}

func median(_ xs: [TimeInterval]) -> TimeInterval? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

ACPRewriter.shared.statusDidChange = { agent, s in print("    · 状态[\(agent.rawValue)] \(s)") }

DispatchQueue.global().async {
    let t0 = Date()
    promptChecks()
    if !onlyCodex { run(.claude, required: true) }
    if !onlyClaude { run(.codex, required: onlyCodex) }
    say("\n=== 耗时（中位数；输入框里长按时 App 等的就是「总」）===")
    for agent in RewriteAgent.allCases {
        guard let a = stats["\(agent.displayName)/不带"], let b = stats["\(agent.displayName)/带候选"],
              let e = stats["\(agent.displayName)/提前收"] else { continue }
        let ta = median(a.map(\.total)), tb = median(b.map(\.total)), te = median(e.map(\.total))
        func d(_ x: TimeInterval?, _ y: TimeInterval?) -> String { x != nil && y != nil ? String(format: "%+dms", Int((x! - y!) * 1000)) : "-" }
        say("  \(agent.displayName)：不带候选 首包 \(ms(median(a.compactMap(\.first)))) 总 \(ms(ta))"
            + " ｜ 带候选 首包 \(ms(median(b.compactMap(\.first)))) 总 \(ms(tb))"
            + " ｜ 带候选 + 提前收 首包 \(ms(median(e.compactMap(\.first)))) 总 \(ms(te))")
        say("      提前收比等写完 \(d(te, tb))，比原来不带候选的 respond \(d(te, ta)) ｜ 去向对：等写完 \(b.filter(\.ok).count)/\(b.count)，提前收 \(e.filter(\.ok).count)/\(e.count)")
    }
    // 提前收和等写完的去向是不是一样（模型每次可能判得不同，这里只记下来）
    for (name, byV) in routes.sorted(by: { $0.key < $1.key }) {
        let f = byV[.full] ?? [], e = byV[.early] ?? []
        say("  去向 \(name)：等写完 \(f.joined(separator: "、")) ｜ 提前收 \(e.joined(separator: "、"))")
    }
    say(String(format: "\n用时 %.1fs；失败 %d 项", Date().timeIntervalSince(t0), failures.count))
    for f in failures { say("  ✗ \(f)") }
    for n in notes { say("  说明：\(n)") }
    ACPRewriter.shared.shutdown()
    exit(failures.isEmpty ? 0 : 1)
}

// 主线程跑 RunLoop（completion 回主线程）
while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
