// AgentSessionsProbe — 对这台机器上真的 ~/.claude/projects 和 ~/.codex/sessions 跑一遍「其它项目的进展」的摘录，默认只打印统计：
// 多少文件、多少被排除（按原因）、多少项目、多少轮、读了多少字节、用了多久、摘录出来总共多少字、每个项目的轮数和字数（项目名用序号代替）、
// 不是人打的话按哪条规则滤掉了几条。用来核对解析有没有漏（某种 Agent 读了文件、轮数却是 0，就是没认对格式）。
// 算进来的项目 = 这段时间里所有有会话的项目（TapKite 自己的、临时目录里的照样不算）；不改设置、不写 ~/tapkite，读到哪的记号写在临时目录里。
//
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AgentSession*.swift Tests/AgentSessionsProbe/main.swift \
//     -o build/agent-sessions-probe && ./build/agent-sessions-probe
//
// 参数：
//   --hours N        看最近 N 小时（默认 24）
//   --twice          用临时的「读到哪」记号再跑一遍（看接着读省了多少）
//   --print-content  ⚠️ 打印交给模型的摘录全文（里面是你的工作内容）：只在你自己要看时加
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let hours = Double(value("--hours") ?? "") ?? 24
let printContent = args.contains("--print-content")
let twice = args.contains("--twice")

let now = Date()
let since = now.addingTimeInterval(-hours * 3600)
let home = FileManager.default.homeDirectoryForCurrentUser
let exclusions = AgentSessionExclusions.standard(tapkiteRoots: [home.appendingPathComponent("tapkite")])
let sources = AgentSessions.sources()

print("看最近 \(Int(hours)) 小时（\(AgentSessions.stamp(since)) 起）")
let t0 = Date()
let found = AgentScan.discover(sources: sources, exclusions: exclusions, since: since)
print("发现项目：\(found.count) 个（只读开头，\(String(format: "%.2f", Date().timeIntervalSince(t0))) 秒）")

var config = AgentSessionsConfig()
config = config.turningOn(discovered: found.map(\.root), now: now)
let markURL = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-agent-probe-marks-\(UUID().uuidString.prefix(8)).json")
var scan = AgentScan(sources: sources, config: config, exclusions: exclusions)
if twice { scan.marks = AgentMarkStore(url: markURL) }

func report(_ a: AgentActivity, _ title: String) {
    let s = a.stats
    print("\n== \(title)")
    print("文件（按修改时间筛出来的）：\(s.files) 个；真读了 \(s.read) 个，其中接着上次读的 \(s.resumed) 个")
    for (k, v) in s.excluded.sorted(by: { $0.value > $1.value }) { print("  不算：\(k) \(v) 个") }
    print("读了 \(String(format: "%.1f", Double(s.bytes) / 1_048_576)) MB，用了 \(String(format: "%.2f", s.seconds)) 秒" + (s.timedOut ? "（时间到了，没读完）" : ""))
    print("读到的全部轮数（含这段时间以前的）：\(s.allRounds)")
    print("会话 \(s.sessions) 份、轮 \(s.rounds) 轮、项目 \(a.projects.count) 个；摘录 \(s.chars) 字（上限 \(scan.limits.total)）")
    if s.longLines > 0 { print("太长跳过的行：\(s.longLines)") }
    print("不是人打的话（按规则滤掉的条数）：")
    for (k, v) in s.dropped.sorted(by: { $0.value > $1.value }) { print("  \(k)：\(v)") }
    var byAgent: [String: (sessions: Int, rounds: Int, noReply: Int)] = [:]
    for p in a.projects { for x in p.sessions {
        var e = byAgent[x.agent] ?? (0, 0, 0)
        e.sessions += 1; e.rounds += x.rounds.count; e.noReply += x.ending == .done ? 0 : 1
        byAgent[x.agent] = e
    } }
    for (k, v) in byAgent.sorted(by: { $0.key < $1.key }) {
        print("\(AgentSessions.name(k))：会话 \(v.sessions) 份、轮 \(v.rounds) 轮、最后一轮断在半路的 \(v.noReply) 份")
    }
    for (i, p) in a.projects.enumerated() {
        let zero = p.sessions.filter { $0.rounds.isEmpty }.count
        print(String(format: "  项目 %2d：", i + 1) + "会话 \(p.sessions.count) 份、轮 \(p.rounds) 轮、摘录 \(p.text.count) 字、略去 \(p.omitted) 轮、"
              + p.agentNames.joined(separator: "+") + (p.isGit ? (p.verify ? "、git 仓库（可以查证）" : "、git 仓库") : "、不是 git 仓库") + "、\(p.trees.count) 个工作区"
              + "、最后：\(p.ending.rawValue)" + (zero > 0 ? "、\(zero) 份 0 轮" : ""))
    }
    print("没算进来的新项目：\(a.skipped.count) 个（设置里没见过）")
    print("运行明细 \(a.notes.count) 条（不打印：里面有项目名）")
}

let a = scan.run(since: since, until: now)
report(a, "第一遍" + (twice ? "（从头读）" : ""))
if twice {
    // 第二遍：起点挪到第一遍读完的时刻，从记下的地方接着读
    let mid = Date()
    var s2 = scan
    s2.marks = AgentMarkStore(url: markURL)
    let b = s2.run(since: mid, until: Date())
    report(b, "第二遍（接着读，只看第一遍以后的）")
    try? FileManager.default.removeItem(at: markURL)
}
if printContent {
    print("\n== 摘录全文\n")
    print(AgentScan.file(a))
}

// --diagnose：这段时间改过、却没有这段时间的轮的文件——最后一轮离文件的修改时间多久、整份几轮、去掉了什么（只打印数，不打印内容）
if args.contains("--diagnose") {
    print("\n== 诊断：改过但没有这段时间对话的文件")
    for src in sources {
        for f in src.files(modifiedSince: since) {
            guard let head = src.head(f), exclusions.reason(head.cwd) == nil, let st = AgentSessions.stat(f) else { continue }
            guard let all = src.read(f, since: .distantPast, mark: nil, limits: AgentExcerptLimits(), deadline: .distantFuture) else { print("  读不了"); continue }
            guard AgentRoundBuilder.window(all.rounds, since: since).isEmpty else { continue }
            let last = all.rounds.map(\.last).max()
            let gap = last.map { String(format: "%.1f 小时", st.mtime.timeIntervalSince($0) / 3600) } ?? "没有轮"
            let mb = String(format: "%.0f MB", Double(st.size) / 1_048_576)
            let undated = all.rounds.filter { $0.at == .distantPast }.count
            print("  \(src.name)：整份 \(all.totalRounds) 轮、\(mb)、最后一轮比修改时间早 \(gap)、没时间的轮 \(undated)、去掉的："
                  + all.dropped.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "，"))
        }
    }
}
