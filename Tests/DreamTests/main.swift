// DreamTests — 后台整理：对话摘录和「还没收尾的事」、事项（文件格式、读写、git、前后变化、该核实的）、只读核实的护栏
// （命令怎么分、权限怎么答、预算）、运行说明的三类动作、跨天的记账（判断记下来、只出现一次、没依据不算、「不用了」）、
// 这一轮做什么（没东西不出、只有在跟的事项也出、周一出周报）、日报文档（结构校验、和卡片对得上、「还有 N 件」）、
// 日报的存取和卡片从对话记录里取、调度（失败不出、重试、当天只说一次、上一份没看被取代）、看门狗（假时钟）、开始前的检查（假的）、
// 整理记录不被普通对话挤掉、新链接的解析、提示语；事项的四段讲法（读写往返、旧格式「背景」）、日报开头的关键几行、今天的关键变化和兜底、
// 内部说法不进文档和卡片、这一轮整理的几行和明细、「接着聊这件」；今天做了什么（每件四样的解析、兜底、空话、按事项分组、对话入口记录在 / 不在）、
// 周报由每件工作汇成（对旧日报的兼容、按对话那天归周）、要你接着办的三种按钮（接着办 / 去拍板 / 接着聊）怎么判定、接着办发的那句话、
// 接着办之后的记账、无人值守的那一轮不会触发接着办、睡过头补跑的调度、记忆的改动（按 git 差异核对、改了什么 / 为什么 / 来自哪次对话、卡片和地址）；最后用构造的十来份对话跑两天加一个周一「TapKite 这一侧」的全流程，
// 产物写到独立临时目录；其它项目的进展（模型交回的核对和兜底、提示语里有活动才出现、日报一节和一张卡、周报汇一周、不许自己读会话记录），
// 再用造的 Claude Code / Codex 会话和 git 仓库跑一遍全流程，产物也写到独立临时目录
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift \
//     Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift \
//     Sources/MemoryEvidence.swift Sources/History.swift Sources/Matters.swift Sources/Dream*.swift \
//     Sources/MemoryDream*.swift Sources/AgentSession*.swift Tests/DreamTests/main.swift -o build/dream-tests && ./build/dream-tests
// 不开 Agent 会话、不调模型、不读写 ~/tapkite 和真的对话记录：记忆、事项、日报、对话记录都建在临时目录里（AgentMemory.root 换成临时目录，
// History 用临时目录里的那份，MemoryDream 的对话记录和后端都换成假的）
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

func block(_ json: String) -> String { "```tapkite\n" + json + "\n```" }

/// 临时目录（跑完不删，路径在测试日志中）
func tempDir(_ tag: String) -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-dream-\(tag)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

// 整个测试的 ~/tapkite 换成临时目录：AgentMemory、事项、日报、整理状态都落在这里
let sandbox = tempDir("root")
AgentMemory.root = sandbox
MatterStore.shared = MatterStore(dir: sandbox.appendingPathComponent("matters"))
ReportStore.shared = ReportStore(root: sandbox)

let t0 = Date(timeIntervalSince1970: 1_764_700_000)    // 固定的时间，摘录里的日期稳定
func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

func user(_ text: String, _ m: Double = 0) -> ConversationTurn { ConversationTurn(role: .user, text: text, date: at(m)) }
/// 助手的一轮：正文 + 几个 tapkite 块（raw 里是原文，和真记录一样）
func ai(_ prose: String, _ blocks: [String] = [], error: String? = nil, _ m: Double = 1) -> ConversationTurn {
    let raw = ([prose] + blocks.map(block)).joined(separator: "\n\n")
    return ConversationTurn(role: .assistant, text: prose, date: at(m), error: error, raw: blocks.isEmpty ? nil : raw)
}
func conv(_ turns: [ConversationTurn], states: [String: AICardStateRecord]? = nil, app: String? = "备忘录") -> ConversationRecord {
    var c = ConversationRecord(agent: "Claude Code", app: app, scene: nil, fieldText: nil)
    c.started = at(0)
    c.updated = at(10)
    c.turns = turns
    c.cardStates = states
    return c
}
func rec(_ edit: (AICardState) -> Void) -> AICardStateRecord { let s = AICardState(); edit(s); return AICardStateRecord(s) }

let meet = """
{"id":"meet","type":"choice","title":"挑一个时间","options":[
 {"title":"周四 15:00","actions":[{"title":"发邀请","do":"agent","style":"primary","say":"给朋友发周四 15:00 的邀请"}]},
 {"title":"周五 10:00","actions":[{"title":"发邀请","do":"agent","style":"primary","say":"给朋友发周五 10:00 的邀请"}]}]}
"""
let hotel = """
{"id":"hotel","type":"confirm","title":"订这家酒店？","kv":{"日期":"12/5–12/6"},
 "actions":[{"title":"订这家","do":"agent","style":"primary","say":"订 12/5–12/6 这家酒店"},{"title":"不用了","do":"local","style":"tertiary"}]}
"""
let cal = """
{"id":"cal","type":"event","title":"日历","event":{"title":"读书会","date":"2026-12-05","time":"19:30"},"status":"已加到日历"}
"""

/// 一份事项文件：四段讲法默认写上（problem / goal / approach / outcome）；legacy 不为 nil 时写成以前只有「背景」的格式
func matterText(title: String, summary: String = "", status: String = "active", stage: String = "", next: String = "", waiting: String = "",
                check: String = "", project: String = "", done: String = "", sources: [String] = [], convs: [(UUID, String)] = [],
                progress: [String] = [], problem: String = "旧的做法太慢，每次要等很久。", goal: String = "一次就能做完，不用等。",
                approach: String = "先列出慢在哪，再一样样改。", outcome: String = "还没有结果，刚开始。", legacy: String? = nil) -> String {
    let story = legacy.map { "## 背景\n\($0)\n" }
        ?? "## 遇到的问题\n\(problem)\n\n## 想做到什么样\n\(goal)\n\n## 怎么做\n\(approach)\n\n## 结果和收益\n\(outcome)\n"
    return """
    ---
    title: \(title)
    summary: \(summary)
    status: \(status)
    stage: \(stage)
    next: \(next)
    waiting_on: \(waiting)
    next_check: \(check)
    project: \(project)
    created: 2026-12-01
    updated: 2026-12-07
    done: \(done)
    ---

    \(story)
    ## 去哪看最新情况
    \(sources.map { "- " + $0 }.joined(separator: "\n"))

    ## 相关对话
    \(convs.map { "- \($0.0.uuidString) \($0.1)" }.joined(separator: "\n"))

    ## 进度
    \(progress.map { "- " + $0 }.joined(separator: "\n"))

    """
}

// MARK: - 1. 摘录和「还没收尾的事」

section("干净的对话：带 id，写明没有要收尾的") {
    let c = conv([user("把读书会加到日历"), ai("加好了，放在旁边的卡片里了。", [cal])])
    let f = MemoryDream.facts(c)
    check(f.isClear, "没有要收尾的")
    let d = MemoryDream.digest(c)
    check(d.contains("对话 id：\(c.id.uuidString)"), "摘录里有对话 id")
    check(d.contains("## 还没收尾的事（TapKite 按记录算的）\n- 没有等用户拍板的卡、没有没办成的交回，正常结束。"), "事实那段写明了没有")
    check(d.contains("# 对话：把读书会加到日历"), "标题是第一句")
    if let a = d.range(of: "## 还没收尾的事"), let b = d.range(of: "## 对话") { check(a.lowerBound < b.lowerBound, "事实在对话前面") } else { check(false, "两段都在") }
    check(!d.contains("tapkite://"), "摘录里不再给链接（卡片由 TapKite 写）")
}

section("没拍的板：还摆着的决策卡") {
    let c = conv([user("约朋友聊聊周末"), ai("你们俩都空的有两个时间，放在旁边的卡片里了。", [meet, cal])])
    eq(MemoryDream.facts(c).undecided, ["「挑一个时间」（choice，id: meet）"], "选项卡没拍：算一件；结果卡不算")
    check(MemoryDream.digest(c).contains("- 没拍的板：「挑一个时间」（choice，id: meet）"), "摘录里写出来了")
    eq(MemoryDream.facts(c).stopLine, "卡片「挑一个时间」还等你拍板", "「为什么停了」的兜底一句：写给人看（不带类型和 id）")
}

section("拍过板、撤回、在对话里定了、被更正卡顶掉、回应过的：都不算没拍") {
    let picked = conv([user("约朋友"), ai("挑一个。", [meet])], states: ["0/meet": rec { $0.picked = (0, 0); $0.done = ["o0:0"] }])
    eq(MemoryDream.facts(picked).undecided, [], "选过了")
    let ignored = conv([user("约朋友"), ai("挑一个。", [meet])], states: ["0/meet": rec { $0.ignored = true }])
    eq(MemoryDream.facts(ignored).undecided, [], "点了忽略")
    let talked = conv([user("约朋友"), ai("挑一个。", [meet]), user("都不行，下周再说")], states: ["0/meet": rec { $0.talked = true }])
    eq(MemoryDream.facts(talked).undecided, [], "看过、在对话里回应了")
    let dropped = conv([user("约朋友"), ai("挑一个。", [meet]), user("不约了"), ai("好，撤回了。", ["{\"op\":\"drop\",\"id\":\"meet\",\"why\":\"不约了\"}"])])
    eq(MemoryDream.facts(dropped).undecided, [], "Agent 撤回了")
    let resolved = conv([user("约朋友"), ai("挑一个。", [meet]), user("周五"), ai("发了。", ["{\"op\":\"resolve\",\"id\":\"meet\",\"pick\":2}"])])
    eq(MemoryDream.facts(resolved).undecided, [], "在对话里定了")
    let replaced = conv([user("约朋友"), ai("挑一个。", [meet]), user("换成下周"),
                         ai("换了。", [meet.replacingOccurrences(of: "\"id\":\"meet\"", with: "\"id\":\"meet2\",\"replaces\":\"meet\"")])])
    eq(MemoryDream.facts(replaced).undecided, ["「挑一个时间」（choice，id: meet2）"], "旧的被顶掉，新的还没拍")
    let carried = conv([user("约朋友"), ai("挑一个。", [meet]), user("顺便看看天气"), ai("晴。")],
                       states: ["0/meet": rec { $0.deferred = true }, "1/meet": rec { $0.picked = (1, 0); $0.done = ["o1:0"] }])
    eq(MemoryDream.facts(carried).undecided, [], "最后一轮里拍了")
    eq(MemoryDream.facts(carried).deferred, [], "前一轮的「稍后」不再算")
}

section("没成功的交回、怎么结束的、往后放的、「回头 / 明天」") {
    let c = conv([user("订 12/5 的酒店"), ai("找到一家，确认一下。", [hotel])],
                 states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0"; $0.retried = 2 }])
    eq(MemoryDream.facts(c).failed, ["「订这家酒店？」（confirm，id: hotel）上点了「订这家」，没办成：满房了"], "卡片状态里的失败")
    let reply = "{\"id\":\"reply\",\"type\":\"draft\",\"title\":\"回复草稿\",\"tones\":[{\"name\":\"正式\",\"text\":\"好的，周四见。\"}],\"actions\":[{\"title\":\"发送\",\"do\":\"agent\",\"style\":\"primary\",\"say\":\"把草稿发出去\"}]}"
    let bounced = conv([user("回朋友一句"), ai("写好了。", [reply]), user("在卡片「回复草稿」上点了「发送」"),
                        ai("没发出去。", ["{\"op\":\"status\",\"id\":\"reply\",\"ok\":false,\"line\":\"对方邮箱退信\"}"])])
    eq(MemoryDream.facts(bounced).failed, ["「回复草稿」（draft，id: reply）：Agent 回报没办成：对方邮箱退信"], "回报 ok: false")
    let fixed = conv(bounced.turns + [user("再试一次"), ai("发出去了。", ["{\"op\":\"status\",\"id\":\"reply\",\"ok\":true,\"line\":\"已发送\"}"])])
    eq(MemoryDream.facts(fixed).failed, [], "之后报了成功就不算")
    let cut = conv([user("把下载文件夹按类型整理一下"), ai("先列一下。"), user("截图也单独放一个文件夹")])
    check(MemoryDream.facts(cut).ending?.contains("最后一句没有回答") == true, "最后一句没有回答")
    let stopped = conv([user("把这份 PDF 转成文字"), ai("", error: "已停止")])
    eq(MemoryDream.facts(stopped).ending, "用户中途停掉了最后一轮（没做完）", "用户停掉了")
    eq(MemoryDream.facts(stopped).stopLine, "你中途停掉了最后一轮（没做完）", "给用户看的说「你」")
    let asked = conv([user("帮我改一下这段介绍"), ai("改成第一人称还是第三人称？")])
    check(MemoryDream.facts(asked).askedLast && !MemoryDream.facts(asked).isOpen, "助手最后在问：只算线索")
    let promised = conv([user("今天有哪些要回的"), ai("两封。"), user("那封明天再回吧"), ai("好的，先放着。")])
    eq(MemoryDream.facts(promised).promises.count, 1, "「明天再回」")
    check(MemoryDream.digest(promised).contains("用户说过的「回头 / 明天 / 晚点」"), "摘录里有原话那段")
    let later = conv([user("约朋友"), ai("挑一个。", [meet])], states: ["0/meet": rec { $0.deferred = true }])
    eq(MemoryDream.facts(later).deferred, ["「挑一个时间」（choice，id: meet）：在一摞里点了「稍后」，之后没再拍板"], "稍后的")
}

section("最近 7 天的索引") {
    var old = conv([user("很早的一件")]); old.started = t0.addingTimeInterval(-9 * 86400)
    var mine = conv([user("日报 · 12/2")], app: MemoryDream.appName); mine.started = at(-60)
    var a = conv([user("把这份 PDF 转成文字")]); a.started = at(-120)
    var b = conv([user("再转一份 PDF")]); b.started = at(-30)
    let w = MemoryDream.weekIndex([b, mine, old, a], now: t0)
    check(w.contains("（2 份，每份第一句）"), "只数 7 天内、不含整理自己的")
    check(!w.contains("很早的一件") && !w.contains("日报 · 12/2"), "去掉了旧的和整理记录")
}

// MARK: - 2. 事项

section("事项文件：读得懂 frontmatter、四段、进度和相关对话；写坏的记问题不丢整件") {
    let id = UUID()
    let text = matterText(title: "给博客换主题", summary: "把个人博客换成更简洁的主题", status: "进行中", stage: "挑好了主题", next: "改首页模板",
                          check: "2026-12-10", project: "project-blog.md", sources: ["~/Projects/blog（git log、git status）", "https://example.com/blog（线上页面）"],
                          convs: [(id, "12-05「给博客换个主题」")],
                          progress: ["2026-12-05 你让助手挑了三套主题，选了第二套", "2026-12-08 核实（04:12 看 ~/Projects/blog 的 git log）：12/07 提交了「换主题」"])
    let m = MatterFile.parse(text, id: "blog-theme")
    eq(m.title, "给博客换主题", "标题")
    eq(m.status, .active, "中文的状态也认")
    eq(m.stage, "挑好了主题", "现在")
    eq(m.nextCheck, "2026-12-10", "该看的日子")
    eq(m.project, "project-blog.md", "上级的项目档案")
    eq(m.sources.count, 2, "去哪看：两处")
    eq(m.conversations, [id], "相关对话")
    eq(m.progress.map(\.date), ["2026-12-05", "2026-12-08"], "进度按日期")
    check(m.progress[1].isCheck && !m.progress[0].isCheck, "核实那条认得出")
    eq(m.lastCheck, "2026-12-08", "上次核实")
    eq(m.problems, [], "没问题")
    let bad = MatterFile.parse("# 只有一个标题\n\n随便写的", id: "loose")
    eq(bad.title, "只有一个标题", "没 frontmatter：用第一个标题")
    check(bad.problems.contains { $0.contains("frontmatter") } && bad.problems.contains { $0.contains("进度") }, "问题记下来")
    eq(MatterFile.parse(text.replacingOccurrences(of: "status: 进行中", with: "status: 也许"), id: "x").problems, ["状态写成了「也许」，按进行中算"], "状态写错")
    check(MatterFile.validID("blog-theme") && !MatterFile.validID("Blog Theme") && !MatterFile.validID("中文"), "文件名规矩")
    // 进度下面缩进的一行接在那一条后面
    let wrapped = MatterFile.parse(text.replacingOccurrences(of: "选了第二套", with: "选了第二套\n  顺便把字体也换了"), id: "x")
    check(wrapped.progress[0].text.hasSuffix("顺便把字体也换了"), "续行")
}

section("事项目录：建仓库、列清单、索引、TapKite 提交；定义进 git，前后比出这一轮的变化") {
    let dir = tempDir("matters")
    let store = MatterStore(dir: dir)
    store.ensureLayout()
    check(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".git").path), "独立 git 仓库")
    check((try? String(contentsOf: store.readmeURL, encoding: .utf8))?.contains("## 进度") == true, "README 写着格式")
    eq(store.ids(), [], "README、INDEX 不算事项")
    try? matterText(title: "整理下载文件夹", status: "active", stage: "列好了清单", progress: ["2026-12-06 列了一遍下载文件夹"])
        .write(to: store.url("download-cleanup"), atomically: true, encoding: .utf8)
    try? matterText(title: "等朋友回消息确认周末的安排", status: "waiting", waiting: "朋友回消息", sources: ["聊天记录里和朋友的对话"],
                    progress: ["2026-12-04 发了消息问周六还是周日"]).write(to: store.url("weekend-plan"), atomically: true, encoding: .utf8)
    try? "乱写的".write(to: dir.appendingPathComponent("Not Valid.md"), atomically: true, encoding: .utf8)
    eq(store.ids(), ["download-cleanup", "weekend-plan"], "名字不合规矩的不算")
    eq(store.list().map(\.id), ["download-cleanup", "weekend-plan"], "进行中在前、等别人在后")
    store.writeIndex()
    let index = (try? String(contentsOf: store.indexURL, encoding: .utf8)) ?? ""
    check(index.contains("## 进行中（1 件）") && index.contains("[整理下载文件夹](download-cleanup.md) — 现在：列好了清单"), "索引按状态分组")
    check(index.contains("在等：朋友回消息"), "索引写在等谁")
    let before = store.snapshot()
    let c1 = store.commit("整理前快照")
    check(c1 != nil, "提交了")
    eq(store.commit("再提交一次"), nil, "没改动不产生空提交")
    // 这一轮：一件加进度并办完，一件新建
    try? matterText(title: "整理下载文件夹", status: "done", stage: "整理完了", done: "2026-12-08",
                    progress: ["2026-12-06 列了一遍下载文件夹", "2026-12-08 按类型分好了，截图单独放一个文件夹"])
        .write(to: store.url("download-cleanup"), atomically: true, encoding: .utf8)
    try? matterText(title: "给博客换主题", progress: ["2026-12-07 选了第二套主题"]).write(to: store.url("blog-theme"), atomically: true, encoding: .utf8)
    let after = store.snapshot()
    let d = MatterDelta.between(before, after)
    eq(d.created, ["blog-theme"], "新建的")
    eq(d.updated, ["download-cleanup"], "改过的")
    eq(d.finished, ["download-cleanup"], "办完的")
    eq(d.added["download-cleanup"]?.map(\.text), ["按类型分好了，截图单独放一个文件夹"], "只算新添的那条进度")
    eq(d.added["weekend-plan"], nil, "没动的没有")
    let c2 = store.commit("后台整理")
    check(c2 != nil && c2 != c1, "又提交了一次")
    eq(store.git(["log", "--format=%s"]).out.split(separator: "\n").first.map(String.init), "后台整理", "提交信息")
    // 又打开了
    var reopened = after
    reopened["download-cleanup"]?.status = .active
    eq(MatterDelta.between(after, reopened).reopened, ["download-cleanup"], "办完了又打开")
    eq(store.progress("weekend-plan").count, 1, "一件事项的进度（设置页的读取入口）")
}

section("事项的四段：读得出、写得出、读写往返一样；空着 / 空话 / 太长记成问题；只改一段不动别的") {
    let text = matterText(title: "博客首页打开慢", summary: "首页太慢，读者等不及", stage: "图片压缩好了", next: "上线后看一周的打开时间",
                          sources: ["~/Projects/blog（git log）"], convs: [(UUID(), "12-05「首页好慢」")],
                          progress: ["2026-12-05 查出首页图片没压缩", "2026-12-06 压缩并改成按需加载，本地 1.5 秒打开"],
                          problem: "博客首页打开要 8 秒，读者说等不及", goal: "首页 2 秒内打开", approach: "查出图片没压缩，压缩后按需加载",
                          outcome: "本地 1.5 秒打开，流量省一半")
    let m = MatterFile.parse(text, id: "blog-speed")
    eq(m.problem, "博客首页打开要 8 秒，读者说等不及", "遇到的问题")
    eq(m.goal, "首页 2 秒内打开", "想做到什么样")
    eq(m.approach, "查出图片没压缩，压缩后按需加载", "怎么做")
    eq(m.outcome, "本地 1.5 秒打开，流量省一半", "结果和收益")
    eq(m.background, m.problem, "兼容：background 读出来就是遇到的问题")
    check(!m.fromBackground && m.missingStory.isEmpty, "不是旧格式、四段都有")
    eq(m.problems, [], "没问题")
    eq(m.storyLines.map(\.label), MatterStory.labels, "四段按讲的先后")
    // 写出再读回来：一样（读的时候记下的问题除外）
    let back = MatterFile.parse(MatterFile.render(m), id: "blog-speed")
    eq(back, m, "读写往返")
    eq(MatterFile.render(back), MatterFile.render(m), "再写一遍还是一样")
    check(MatterFile.render(m).contains("## 遇到的问题\n博客首页打开要 8 秒") && MatterFile.render(m).contains("## 结果和收益\n本地 1.5 秒"), "写出来的是四段的标题")
    // 段落标题顺序照格式
    let r = MatterFile.render(m)
    let pos = MatterFile.sections.map { r.range(of: "## " + $0)?.lowerBound }
    check(!pos.contains(where: { $0 == nil }) && zip(pos, pos.dropFirst()).allSatisfy { $0.0! < $0.1! }, "段落按格式的先后")
    // 空着、空话、太长
    let vague = MatterFile.parse(text.replacingOccurrences(of: "查出图片没压缩，压缩后按需加载", with: "推进中")
        .replacingOccurrences(of: "首页 2 秒内打开", with: "").replacingOccurrences(of: "本地 1.5 秒打开，流量省一半", with: String(repeating: "很长", count: 90)), id: "x")
    check(vague.problems.contains("「怎么做」写成了空话（「推进中」）"), "空话：\(vague.problems)")
    check(vague.problems.contains("「想做到什么样」是空的"), "空着")
    check(vague.problems.contains { $0.hasPrefix("「结果和收益」太长（180 字") }, "太长")
    eq(vague.missingStory, [MatterStory.goal], "还空着的段")
    check(MatterStory.isVague("持续优化。") && MatterStory.isVague("推进中") && !MatterStory.isVague("首页 2 秒内打开"), "空话的认法")
    eq(MatterStore.incomplete([vague, m]).map(\.id), ["x"], "四段没写全的（空着、空话）要补")
    // 只改一段：别的一个字不动；没有这一段就插在后面那几段前面
    let edited = MatterFile.settingSection(text, MatterStory.outcome, "线上 1.2 秒打开")
    eq(MatterFile.parse(edited, id: "x").outcome, "线上 1.2 秒打开", "改了结果和收益")
    eq(MatterFile.parse(edited, id: "x").approach, m.approach, "别的段不动")
    eq(edited.replacingOccurrences(of: "线上 1.2 秒打开", with: "本地 1.5 秒打开，流量省一半"), text, "除了这一段，整份文件一个字不差")
    let noGoal = text.replacingOccurrences(of: "## 想做到什么样\n首页 2 秒内打开\n\n", with: "")
    let inserted = MatterFile.settingSection(noGoal, MatterStory.goal, "首页 2 秒内打开", before: Array(MatterFile.sections.dropFirst(2)))
    check(inserted.range(of: "## 想做到什么样")!.lowerBound < inserted.range(of: "## 怎么做")!.lowerBound
          && inserted.range(of: "## 遇到的问题")!.lowerBound < inserted.range(of: "## 想做到什么样")!.lowerBound, "缺的段插回原来的位置")
    let id2 = UUID()
    let linked = MatterFile.appendingLine(text, "相关对话", "- \(id2.uuidString) 12-08「接着聊这件」")
    eq(MatterFile.parse(linked, id: "x").conversations.last, id2, "相关对话末尾加一行")
    eq(MatterFile.parse(linked, id: "x").progress, m.progress, "进度不动")
}

section("旧格式（只有「背景」）：照样读，当成「遇到的问题」；记成格式问题、交给整理补齐；迁移那天不算「今天更新」") {
    let old = matterText(title: "整理下载文件夹", status: "active", sources: ["~/Downloads"], progress: ["2026-12-06 列了一遍"],
                         legacy: "下载文件夹堆了两百多个文件，找东西难。要交付：按类型分好的几个文件夹。")
    let m = MatterFile.parse(old, id: "download-cleanup")
    eq(m.problem, "下载文件夹堆了两百多个文件，找东西难。要交付：按类型分好的几个文件夹。", "背景读进遇到的问题")
    eq(m.background, m.problem, "background 兼容属性")
    check(m.fromBackground, "认得出是旧格式")
    eq(m.missingStory, [MatterStory.goal, MatterStory.approach, MatterStory.outcome], "其余三段等着补")
    eq(m.problems, ["旧格式：「背景」要改成「遇到的问题」「想做到什么样」「怎么做」「结果和收益」四段（先当成「遇到的问题」读）"], "只记一条，不按缺四段报四条")
    // 整理时：due.md 末尾列出来让 Agent 补齐
    var plan = MemoryDream.plan(all: [], state: .init(), matters: [m], now: t0, budget: DreamBudget(), reports: nil)
    plan.due = []
    let due = MemoryDream.dueList(plan)
    check(due.contains("# 四段没写全的事项（1 件）") && due.contains("- download-cleanup「整理下载文件夹」：旧格式，只有「背景」"), "due.md 列出来：\(due)")
    // Agent 改成四段那天：四段从无到有，不算「今天更新」（那是补写，不是事情变了）
    let migrated = MatterFile.parse(matterText(title: "整理下载文件夹", status: "active", sources: ["~/Downloads"], progress: ["2026-12-06 列了一遍"],
                                               problem: m.problem, goal: "按类型分好，截图单独放", approach: "建文件夹按类型挪", outcome: "还没有结果，刚开始"), id: "download-cleanup")
    check(!migrated.fromBackground && migrated.problems.isEmpty, "改好以后不再是旧格式")
    eq(MatterDelta.between(["download-cleanup": m], ["download-cleanup": migrated]).story["download-cleanup"], nil, "迁移那天不标今天更新")
    var later = migrated; later.outcome = "图片 120 个挪好了"
    eq(MatterDelta.between(["download-cleanup": migrated], ["download-cleanup": later]).story["download-cleanup"], [MatterStory.outcome], "之后改了结果和收益：标出来")
    // README / 格式说明里是四段，没有「背景」
    check(MatterFile.format.contains("## 遇到的问题\n") && MatterFile.format.contains("## 结果和收益\n") && !MatterFile.format.contains("## 背景"), "格式说明换成四段")
    check(MatterStore.readme.contains("遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益"), "README 写着四段是讲法、进度是流水")
}

section("整理收尾时补：四段被写丢了的沿用上一次的；「接着聊这件」开的对话记进相关对话") {
    let dir = tempDir("repair")
    let store = MatterStore(dir: dir)
    store.ensureLayout()
    try? matterText(title: "博客首页打开慢", sources: ["~/Projects/blog"], progress: ["2026-12-05 查出图片没压缩"],
                    problem: "首页打开要 8 秒", goal: "2 秒内打开", approach: "压缩图片", outcome: "本地 1.5 秒打开")
        .write(to: store.url("blog-speed"), atomically: true, encoding: .utf8)
    let before = store.snapshot()
    // Agent 这一轮重写文件时丢了「结果和收益」整段、把「怎么做」写空了
    var t = (try? String(contentsOf: store.url("blog-speed"), encoding: .utf8)) ?? ""
    t = t.replacingOccurrences(of: "## 结果和收益\n本地 1.5 秒打开\n\n", with: "").replacingOccurrences(of: "## 怎么做\n压缩图片\n", with: "## 怎么做\n")
    t += "- 2026-12-08 上线了\n"
    try? t.write(to: store.url("blog-speed"), atomically: true, encoding: .utf8)
    let m0 = MatterFile.parse(t, id: "blog-speed")
    check(m0.outcome.isEmpty && m0.approach.isEmpty, "确实丢了")
    let chat = conv([user(MatterChat.opening(before["blog-speed"]!, file: store.url("blog-speed").path)), ai("读了事项文件。你想从哪里接着？")])
    let notes = MemoryDream.repairMatters(before: before, fresh: [chat], store: store)
    let m = store.matter("blog-speed")!
    eq(m.outcome, "本地 1.5 秒打开", "结果和收益沿用上一次的")
    eq(m.approach, "压缩图片", "怎么做沿用上一次的")
    eq(m.progress.last?.text, "上线了", "这一轮新加的进度留着")
    check(m.problems.isEmpty, "补回来以后格式没问题：\(m.problems)")
    check(m.conversations.contains(chat.id), "接着聊的对话记进了相关对话")
    eq(notes.count, 3, "运行明细里记了三笔：\(notes)")
    check(notes.contains("事项 blog-speed 的「结果和收益」这一轮被写丢了，沿用了上一次的"), "明细的说法")
    eq(MemoryDream.repairMatters(before: before, fresh: [chat], store: store), [], "补过了再跑一遍什么都不做")
}

section("该核实的事项：在跟的每天都看（进行中、等别人），搁置的到了日子或隔了几天才看；今天核实过的、办完的不算") {
    func m(_ id: String, _ st: MatterStatus, check: String? = nil, last: String? = nil, sources: Bool = true) -> Matter {
        var x = Matter(id: id, title: id)
        x.status = st; x.nextCheck = check; x.sources = sources ? ["~/x"] : []
        if let last { x.progress = [MatterProgress(date: last, text: "核实（04:00 看 ~/x）：…")] }
        return x
    }
    let today = "2026-12-08"
    let due = MatterStore.due([m("a", .active), m("b", .waiting), m("c", .waiting, last: today), m("d", .active, check: "2026-12-08"),
                               m("e", .active, check: "2026-12-20"), m("f", .waiting, sources: false), m("g", .done, check: "2026-12-01"),
                               m("h", .paused, check: "2026-12-05")], today: today)
    eq(due.map(\.id), ["h", "d", "b", "f", "a", "e"], "先到日子的（日子早的在前）、再在等别人的、再别的在跟的；今天核实过的、办完的不算；进行中没写复查日的、没记去哪看的也看")
    // 搁置的：没写复查日的，隔了 pausedEvery 天没看才看
    eq(MatterStore.due([m("p1", .paused, last: "2026-12-06"), m("p2", .paused, last: "2026-12-05"), m("p3", .paused)], today: today).map(\.id), ["p3", "p2"],
       "搁置的：两天前看过的不看，三天前看过的、从没看过的看")
    // 进行中的事昨天核实过、没写复查日：今天照样看（以前记下以后就再没人去看）
    eq(MatterStore.due([m("t", .active, last: "2026-12-07")], today: today).map(\.id), ["t"], "进行中的每天都看")
}

section("核实没看到变化：进度里不加一条，TapKite 只在 frontmatter 记 checked；上次核实取 checked 和进度里那条晚的") {
    let base = matterText(title: "年底分享", check: "2026-12-20", progress: ["2026-12-10 deck 定稿", "2026-12-11 核实（04:00 看 ~/deck）：最后改于 12-10 18:41"])
    // 读：checked 认得出，上次核实取晚的
    let plain = MatterFile.parse(base, id: "talk")
    eq(plain.checkedOn, nil, "以前的文件没有 checked")
    eq(plain.lastCheck, "2026-12-11", "照旧按进度里那条")
    // 写：加在 next_check 后面；同一天、更早的不动；改成更晚的
    let once = MatterStore.settingChecked(base, "2026-12-15")
    check(once.contains("next_check: 2026-12-20\nchecked: 2026-12-15\n"), "加在 next_check 后面")
    eq(once.replacingOccurrences(of: "checked: 2026-12-15\n", with: ""), base, "别的一个字不动")
    let m = MatterFile.parse(once, id: "talk")
    eq(m.checkedOn, "2026-12-15", "读得出 checked")
    eq(m.lastCheck, "2026-12-15", "上次核实：checked 比进度里那条晚")
    eq(m.progress.count, 2, "进度没加")
    eq(m.problems, [], "没问题")
    eq(MatterStore.settingChecked(once, "2026-12-15"), once, "同一天再记不动")
    eq(MatterStore.settingChecked(once, "2026-12-14"), once, "不往回改")
    check(MatterStore.settingChecked(once, "2026-12-16").contains("checked: 2026-12-16\n") && !MatterStore.settingChecked(once, "2026-12-16").contains("2026-12-15"), "换成更晚的")
    let noFront = "# 没有 frontmatter\n\n## 进度\n- 2026-12-01 记下\n"
    eq(MatterStore.settingChecked(noFront, "2026-12-15"), noFront, "没有 frontmatter 的不动")
    // 进度里的核实比 checked 晚（Agent 看到变化写了一条）：取进度里那条
    var later = m; later.progress.append(MatterProgress(date: "2026-12-17", text: "核实（04:00 看 ~/deck）：12-16 改了讲稿"))
    eq(later.lastCheck, "2026-12-17", "取晚的")
    // 读写往返带着 checked
    eq(MatterFile.parse(MatterFile.render(m), id: "talk"), m, "读写往返")
    check(MatterFile.format.contains("checked:"), "格式说明里有 checked")
    // 只改了 checked：不算这一轮改过这件
    let d = MatterDelta.between(["talk": plain], ["talk": m])
    check(d.updated.isEmpty && d.added.isEmpty && d.touched.isEmpty, "只记了核实过：不算改过")
    var moved = m; moved.stage = "讲稿改完了"
    eq(MatterDelta.between(["talk": plain], ["talk": moved]).updated, ["talk"], "真改了照样算")
    // 该核实的：今天 checked 过的不再挑；搁置的按 checked 隔几天
    var paused = plain; paused.status = .paused; paused.nextCheck = nil; paused.checkedOn = "2026-12-14"
    var active = plain; active.id = "a"; active.checkedOn = "2026-12-15"; active.nextCheck = nil
    eq(MatterStore.due([paused, active], today: "2026-12-15").map(\.id), [], "进行中今天核实过、搁置的前一天核实过：都不挑")
    eq(MatterStore.due([paused], today: "2026-12-17").map(\.id), ["talk"], "搁置的隔了三天：挑")
    // 目录里：按 checks 写到的几件记下（写了 .md 的、不存在的、名字不合规矩的照样不出错）
    let dir = tempDir("matters-checked")
    let store = MatterStore(dir: dir)
    store.ensureLayout()
    try? base.write(to: store.url("talk"), atomically: true, encoding: .utf8)
    try? matterText(title: "另一件").write(to: store.url("other"), atomically: true, encoding: .utf8)
    eq(MemoryDream.markChecked(["talk.md", "ghost", "Bad Name", "talk"], today: "2026-12-15", store: store), ["talk"], "只记存在的那件")
    eq(store.matter("talk")?.checkedOn, "2026-12-15", "写进文件")
    eq(store.matter("talk")?.progress.count, 2, "进度没加")
    eq(store.matter("other")?.checkedOn, nil, "没写到的不动")
    eq(MemoryDream.markChecked(["talk"], today: "2026-12-15", store: store), [], "再记一遍不写")
}

// MARK: - 3. 只读核实的护栏

let home = NSHomeDirectory()
let runDir = "/tmp/tapkite/dream/20261208-0400"
let scope = DreamScope(allowed: [home + "/tapkite/memory", home + "/tapkite/matters", home + "/tapkite/skills/_drafts", home + "/tapkite/daily", home + "/tapkite/weekly", runDir],
                       root: home + "/tapkite", home: home)

section("命令怎么分：往允许的目录写不算，只读地看了别处如实列，真对外的才报") {
    func c(_ cmd: String) -> ShellEffect { ShellCheck.classify(cmd, scope: scope, cwd: home + "/tapkite") }
    // heredoc 往记忆目录里写：以前被当成「可能对外」（正文里有一行以 open 开头）
    let heredoc = """
    cat > ~/tapkite/memory/prefs-download.md <<'EOF'
    ---
    name: prefs-download
    ---
    open 的按钮放在右边；curl https://example.com 只是举例
    mail 不要发
    EOF
    """
    eq(c(heredoc), .write, "heredoc 写记忆目录：只算写")
    eq(c("cat <<EOF > /tmp/tapkite/dream/20261208-0400/daily.json\n{\"headline\": \"open 一下\"}\nEOF"), .write, "heredoc 写临时目录")
    eq(c("cat <<EOF > ~/Documents/a.md\nhi\nEOF"), .outward("写到允许范围外：~/Documents/a.md"), "heredoc 写到别处：对外")
    eq(c("mkdir -p ~/tapkite/memory/now && cat > ~/tapkite/memory/now/project-blog.md <<'EOF'\n# 博客 · 现状\n## 现在到哪\n主题换好了。\nEOF"), .write, "建现状目录、写现状（记忆目录里的子目录）：只算写")
    eq(c("rm ~/tapkite/memory/now/project-old.md"), .write, "删掉办完的项目的现状：只算写")
    eq(c("echo hi > ~/tapkite/matters/blog-theme.md && echo ok >> /private/tmp/tapkite/dream/20261208-0400/notes.md"), .write, "重定向到事项和临时目录（含 /private 前缀）")
    eq(c("ls ~/tapkite/memory && cat ~/tapkite/matters/INDEX.md && git -C ~/tapkite/memory log --oneline -5"), .local, "看 ~/tapkite 里的：不算去别处看")
    eq(c("git -C ~/Projects/blog log --oneline -5"), .look(["~/Projects/blog（git log）"]), "看别处仓库的 git log")
    eq(c("cd ~/Projects/blog && git status --short && git diff --stat"), .look(["~/Projects/blog（git status）", "~/Projects/blog（git diff）"]), "cd 之后的 git")
    eq(c("ls -la ~/Downloads | head -20"), .look(["~/Downloads（列文件）"]), "列别处的文件")
    eq(c("curl -s https://example.com/board"), .look(["https://example.com/board（打开网页）"]), "只读的网络请求")
    eq(c("curl -sL 'https://example.com/a' 2>/dev/null | head -50"), .look(["https://example.com/a（打开网页）"]), "2>/dev/null 不算写文件")
    eq(c("gh pr view 12 --repo lab1327tech/tapkite"), .look(["gh pr view 12"]), "gh 看东西")
    for (cmd, why) in [("curl -X POST -d '{}' https://example.com/api", "发数据"), ("git -C ~/Projects/blog push", "推送"),
                       ("cd ~/Projects/blog && git commit -am x", "提交别处的仓库"), ("git -C ~/Projects/blog fetch", "fetch 也会改仓库"),
                       ("osascript -e 'tell application \"Mail\" to activate'", "驱动别的应用"), ("open -a Safari", "打开应用"),
                       ("gh pr merge 12", "合并"), ("rm ~/Documents/old.txt", "删别处的文件"), ("mv ~/Downloads/a.png ~/tapkite/memory/", "从别处挪走"),
                       ("bash -c \"curl -d x https://example.com\"", "sh -c 里的"), ("echo $(curl -d x https://example.com)", "$( ) 里的"),
                       ("python3 -c 'import urllib.request; urllib.request.urlopen(\"https://example.com\")'", "脚本直接请求网址"),
                       ("npm install left-pad", "装东西"), ("defaults write com.apple.dock autohide -bool true", "改设置"),
                       ("sed -i '' 's/a/b/' ~/Projects/blog/index.html", "原地改别处的文件")] {
        if case .outward = c(cmd) { passed += 1 } else { failed += 1; print("  ✗ 应该算对外（\(why)）：\(cmd) → \(c(cmd))") }
    }
    eq(c("rm -f ~/tapkite/memory/old-note.md && mkdir -p ~/tapkite/skills/_drafts/pdf-text"), .write, "删改允许目录里的")
    eq(c("sed -i '' 's/a/b/' ~/tapkite/matters/blog-theme.md"), .write, "原地改事项文件")
    eq(c("cd ~/tapkite/memory && git add -A && git commit -qm x"), .write, "在记忆仓库里提交：不算对外（TapKite 会再提交）")
    eq(c("python3 ~/tapkite/skills/_drafts/pdf-text/run.py"), .local, "跑草稿里的脚本")
    eq(c("echo \"a; open x\" && printf '%s' 'curl https://x'"), .local, "引号里的字不当命令")
    eq(c("date && wc -l ~/tapkite/matters/*.md"), .local, "本地计算")
}

section("权限怎么自动答：只放行写允许的目录；对外的拒；看别处要过预算") {
    var meter = CheckMeter()
    let now = t0
    let budget = DreamBudget(maxChecks: 2, stepsPerCheck: 2, checkMinutes: 10, inboxSteps: 0)
    func d(_ kind: AgentToolKind, _ title: String, _ detail: String?, _ when: Date = now) -> DreamPolicy.Answer {
        DreamPolicy.decide(kind: kind, title: title, detail: detail, scope: scope, meter: &meter, now: when, budget: budget)
    }
    eq(d(.edit, "修改 prefs.md", home + "/tapkite/memory/prefs.md"), .allow, "写记忆")
    eq(d(.edit, "修改 blog-theme.md", "~/tapkite/matters/blog-theme.md"), .allow, "写事项")
    eq(d(.edit, "修改 daily.json", "/private/tmp/tapkite/dream/20261208-0400/daily.json"), .allow, "写临时目录")
    eq(d(.edit, "修改 AGENTS.md", home + "/tapkite/AGENTS.md"), .deny("写到允许范围外：~/tapkite/AGENTS.md"), "~/tapkite 里别的地方也不行")
    eq(d(.edit, "修改 tasks.json", "~/tapkite/tasks/tasks.json"), .deny("写到允许范围外：~/tapkite/tasks/tasks.json"), "定时任务的清单不行")
    eq(d(.edit, "修改文件", nil), .deny("看不出要写哪个文件"), "看不出写哪的不放")
    eq(d(.execute, "运行 cat >", "cat > ~/tapkite/memory/x.md <<'EOF'\nopen 的按钮\nEOF"), .allow, "heredoc 写记忆：放行")
    eq(d(.execute, "运行 git push", "git -C ~/Projects/blog push"), .deny("运行 git -C ~/Projects/blog push"), "推送：拒")
    eq(d(.other, "mcp__chat__send_message", nil), .deny("不认识的工具：mcp__chat__send_message"), "别的 MCP 工具：拒")
    eq(d(.read, "读取 ~/Projects/blog/README.md", nil), .allow, "读文件")
    // 预算：2 件 × 2 步 = 4 步
    for i in 0..<4 { eq(d(.execute, "运行 git log", "git -C ~/Projects/p\(i) log -3"), .allow, "第 \(i + 1) 步") }
    eq(d(.execute, "运行 git log", "git -C ~/Projects/p9 log -3"), .deny("核实的预算用完了"), "第 5 步：预算用完")
    eq(meter.steps, 4, "放行了 4 步")
    var late = CheckMeter()
    _ = late.admit(now: now, budget: budget)
    check(!late.admit(now: now.addingTimeInterval(11 * 60), budget: budget), "从第一次看起超过 10 分钟：不再放行")
    eq(DreamPolicy.option(.allow, options: [("1", "总是允许", "allow_always"), ("2", "允许一次", "allow_once"), ("3", "拒绝", "reject_once")]), "2", "只允许这一次")
    eq(DreamPolicy.option(.deny("x"), options: [("1", "允许一次", "allow_once"), ("3", "拒绝", "reject_once")]), "3", "拒绝")
}

section("运行说明的三类动作：允许目录里的写不报，只读查看列「查了哪些地方」，可能对外的另报，拦下的单列") {
    typealias U = DreamToolUse
    let uses: [U] = [
        U(kind: .read, title: "读取 ~/tapkite/memory/MEMORY.md"),
        U(kind: .edit, title: "修改 ~/tapkite/matters/blog-theme.md"),
        U(kind: .execute, title: "运行 cat", detail: "cat > ~/tapkite/memory/prefs-download.md <<'EOF'\nopen 的按钮放右边\nEOF"),
        U(kind: .execute, title: "运行 git log", detail: "git -C ~/Projects/blog log --oneline -5"),
        U(kind: .read, title: "读取 ~/Projects/blog/README.md", detail: "~/Projects/blog/README.md"),
        U(kind: .fetch, title: "打开 example.com/board"),
        U(kind: .search, title: "查找 TODO"),
        U(kind: .execute, title: "运行 git push", detail: "git -C ~/Projects/blog push", denied: true),
        U(kind: .execute, title: "运行 git push", detail: "git -C ~/Projects/blog push"),     // 拦下那条在工具列表里也有一次
        U(kind: .edit, title: "修改 ~/Documents/todo.md", detail: "~/Documents/todo.md"),
        U(kind: .other, title: "mcp__chat__send_message"),
    ]
    let s = DreamActions.summarize(uses, scope: scope)
    eq(s.looks, ["~/Projects/blog（git log）", "~/Projects/blog/README.md（读文件）", "example.com/board（打开网页）"], "查了哪些地方")
    eq(s.outward, ["修改 ~/Documents/todo.md", "mcp__chat__send_message"], "可能对外的（heredoc 写记忆不在里面）")
    eq(s.blocked, ["git -C ~/Projects/blog push"], "拦下的")
    eq(DreamActions.summarize(Array(uses.prefix(3)), scope: scope), DreamActions.Summary(), "只在允许的地方读写：三类都空")
}

// MARK: - 4. 运行说明的数字

section("改了几条记忆、几个文件、几条候选（整理前后两次提交的差异）") {
    let ns = "M\tMEMORY.md\nA\tproject-tapkite.md\nM\tuser-role.md\nD\told-pref.md\nR087\tprefs.md\tprefs-editor.md\nA\tcases/2026-12-03-project-tapkite.md\nM\tLEARNING.md\nA\t.gitignore"
    let m = MemoryDream.memoryChanges(nameStatus: ns)
    eq(m.memories, 4, "新建、修改、删除、改名各算一条；索引、候选、证据、隐藏文件不算")
    eq(m.files, 8, "文件数全算")
    eq(MemoryDream.memoryFiles(nameStatus: ns).map(\.path).prefix(2).map { $0 }, ["MEMORY.md", "project-tapkite.md"], "一行一个文件")
    let diff = "--- a/LEARNING.md\n+++ b/LEARNING.md\n-- 回复语气：偏简短（出现 1 次）\n+- 回复语气：偏简短（出现 2 次）\n+- 文件命名：用日期开头（出现 1 次）\n-- 终端主题：深色（出现 1 次）"
    eq(MemoryDream.candidateChanges(learningDiff: diff), 3, "改一条、新一条、删一条")
}

section("技能草稿的前后、运行说明那一行、「这一轮整理」那张卡") {
    let a = Date(timeIntervalSince1970: 100), b = Date(timeIntervalSince1970: 200)
    let d = MemoryDream.draftChanges(before: ["pdf-text": a, "rename-files": a], after: ["pdf-text": a, "rename-files": b, "meeting-notes": b])
    eq(d.new, ["meeting-notes"], "新建的")
    eq(d.updated, ["rename-files"], "改过的")
    var s = DreamStats(digests: 12, memories: 3, candidates: 2)
    s.mattersCreated = 1; s.mattersUpdated = 2; s.checks = 2; s.looks = ["~/Projects/blog（git log）"]; s.drafts = ["pdf-text"]
    eq(MemoryDream.runLine(s), "这次整理读了 12 份对话，改了 3 条记忆、2 条候选，事项新建 1 件、更新 2 件，核实了 2 件（查看了 1 处），写了 1 个技能草稿，没有对外做任何动作。", "都有")
    s.outward = ["修改 ~/Documents/todo.md"]; s.blocked = ["git push"]; s.unevidenced = 3
    check(MemoryDream.runLine(s).contains("有 1 个动作可能对外或超出整理范围：修改 ~/Documents/todo.md，拦下了 1 个超出范围的动作。另有 3 条记忆没有证据"), "对外、拦下、没证据")
    eq(MemoryDream.runLine(DreamStats(memories: 0)), "这次整理没有新对话，记忆没改，事项没改，核实了 0 件，没写技能草稿，没有对外做任何动作。", "都没有")
    guard let u = MemoryDream.undoCard(base: "abc1234", head: "def5678", files: 5, newDrafts: ["pdf-text"], counted: true),
          case .put(let c)? = AICardProtocol.split(u).ops.first else { check(false, "撤销卡解析出来"); return }
    eq(c.id, "dream-undo", "id")
    check(c.actions.first?.say?.contains("git revert --no-edit abc1234..def5678") == true, "只撤这一轮的提交")
    eq(c.rows.first?.title, "这一轮改了 5 个记忆文件，新建了技能草稿「pdf-text」", "卡上说改了什么（不念提交号）")
    check(!(c.rows.first?.sub ?? "").contains("abc1234"), "提交号只在交给 Agent 的那句话里")
    eq(MemoryDream.undoCard(base: "abc1234", head: "abc1234", files: 0, newDrafts: [], counted: true), nil, "什么都没改不出")
}

// MARK: - 5. 链接

section("tapkite://conversation/、tapkite://resume/、tapkite://dismiss/ 的解析（互不认错）") {
    let id = UUID(uuidString: "6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B")!
    eq(AICardProtocol.conversationID(fromLink: "  " + AICardProtocol.conversationLink(id).lowercased() + "/ "), id, "小写、末尾的 / 和空格")
    eq(AICardProtocol.dismissID(fromLink: " TapKite://Dismiss/" + id.uuidString.lowercased() + "// "), id, "大小写")
    eq(AICardProtocol.conversationID(fromLink: AICardProtocol.dismissLink(id)), nil, "「不用了」不会被当成「打开对话」")
    eq(AICardProtocol.dismissID(fromLink: AICardProtocol.conversationLink(id)), nil, "「打开对话」不会被当成「不用了」")
    eq(AICardProtocol.resumeLink(id), "tapkite://resume/6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B", "接着办的地址")
    eq(AICardProtocol.resumeID(fromLink: " TapKite://Resume/" + id.uuidString.lowercased() + "/ "), id, "接着办：大小写、末尾的 /")
    eq(AICardProtocol.resumeID(fromLink: AICardProtocol.conversationLink(id)), nil, "「打开对话」不会被当成「接着办」")
    eq(AICardProtocol.conversationID(fromLink: AICardProtocol.resumeLink(id)), nil, "「接着办」不会被当成「打开对话」")
    eq(AICardProtocol.dismissID(fromLink: AICardProtocol.resumeLink(id)), nil, "「接着办」不会被当成「不用了」")
    eq(AICardProtocol.resumeID(fromLink: "tapkite://resume/not-a-uuid"), nil, "不认：坏的 id")
    for bad in ["https://example.com", "tapkite://conversation/not-a-uuid", "tapkite://conversation/", "", "conversation/\(id.uuidString)"] {
        eq(AICardProtocol.conversationID(fromLink: bad), nil, "不认：\(bad)")
    }
}

section("新链接：tapkite://daily/<日期>#<锚>、tapkite://weekly/<周>、tapkite://matter/<事项>") {
    eq(AICardProtocol.dailyLink("2026-12-08", section: "pending"), "tapkite://daily/2026-12-08#pending", "日报带锚")
    let r = AICardProtocol.reportLink(fromLink: "tapkite://daily/2026-12-08#pending")
    eq(r?.kind, "daily", "日报"); eq(r?.name, "2026-12-08", "名字"); eq(r?.section, "pending", "锚")
    eq(AICardProtocol.reportLink(fromLink: "TapKite://Daily/2026-12-08-2/")?.name, "2026-12-08-2", "同一天第二份、大小写、末尾 /")
    eq(AICardProtocol.reportLink(fromLink: "tapkite://daily/2026-12-08")?.section, nil, "没锚")
    let w = AICardProtocol.reportLink(fromLink: AICardProtocol.weeklyLink("2026-W49"))
    eq(w?.kind, "weekly", "周报"); eq(w?.name, "2026-W49", "周报名字")
    for bad in ["tapkite://daily/../etc/passwd", "tapkite://daily/2026-12-08/x", "tapkite://daily/12-08", "tapkite://weekly/2026-49", "tapkite://daily/", "https://daily/2026-12-08"] {
        check(AICardProtocol.reportLink(fromLink: bad) == nil, "不认：\(bad)")
    }
    eq(AICardProtocol.matterID(fromLink: AICardProtocol.matterLink("blog-theme")), "blog-theme", "事项")
    for bad in ["tapkite://matter/Blog", "tapkite://matter/..", "tapkite://matter/", "tapkite://matter/a%2Fb", "tapkite://matter/blog-theme/x", "tapkite://conversation/blog-theme"] {
        eq(AICardProtocol.matterID(fromLink: bad), nil, "不认：\(bad)")
    }
    eq(AICardProtocol.conversationID(fromLink: "tapkite://daily/2026-12-08"), nil, "日报链接不会被当成接着办")
}

section("「接着聊这件」：tapkite://matter-chat/<事项> 的解析（和「看这件」互不认错）；开场话里带齐该带的、带着事项 id 的标记") {
    eq(AICardProtocol.matterChatLink("blog-theme"), "tapkite://matter-chat/blog-theme", "地址")
    eq(AICardProtocol.matterChatID(fromLink: " TapKite://Matter-Chat/blog-theme/ "), "blog-theme", "大小写、末尾的 / 和空格")
    eq(AICardProtocol.matterChatID(fromLink: AICardProtocol.matterLink("blog-theme")), nil, "「看这件」不会被当成「接着聊这件」")
    eq(AICardProtocol.matterID(fromLink: AICardProtocol.matterChatLink("blog-theme")), nil, "「接着聊这件」不会被当成「看这件」")
    for bad in ["tapkite://matter-chat/Blog", "tapkite://matter-chat/..", "tapkite://matter-chat/", "tapkite://matter-chat/a%2Fb", "tapkite://matter-chat/blog-theme/x", "https://matter-chat/blog-theme"] {
        eq(AICardProtocol.matterChatID(fromLink: bad), nil, "不认：\(bad)")
    }
    var m = Matter(id: "blog-speed", title: "博客首页打开慢")
    m.problem = "首页打开要 8 秒，读者等不及"; m.goal = "2 秒内打开"; m.approach = "压缩图片，按需加载"; m.outcome = "还没有结果，压缩脚本写了一半"
    m.stage = "压缩脚本写了一半"; m.next = "跑完压缩、本地看打开时间"; m.status = .active; m.sources = ["~/Projects/blog（git log）", "https://example.com（线上首页）"]
    let o = MatterChat.opening(m, file: NSHomeDirectory() + "/tapkite/matters/blog-speed.md")
    for k in ["接着聊「博客首页打开慢」这件事【接着聊事项：blog-speed】", "遇到的问题：首页打开要 8 秒，读者等不及", "想做到什么样：2 秒内打开",
              "怎么做：压缩图片，按需加载", "结果和收益：还没有结果，压缩脚本写了一半", "状态：进行中，现在到：压缩脚本写了一半",
              "下一步：跑完压缩、本地看打开时间", "事项文件：~/tapkite/matters/blog-speed.md", "去哪看：~/Projects/blog（git log）；https://example.com（线上首页）",
              "不要执行操作", "请先问我想从哪里接着聊"] {
        check(o.contains(k), "开场话里有「\(k)」")
    }
    check(o.hasPrefix("接着聊「博客首页打开慢」这件事"), "第一行是人话（卡片上看得到）")
    eq(MatterChat.matterID(in: o), "blog-speed", "认得出标记")
    eq(MatterChat.matterID(in: "接着聊一下博客的事"), nil, "没标记的不认")
    // 办完了的不写下一步、在等
    var d = m; d.status = .done; d.waitingOn = "朋友"
    check(!MatterChat.opening(d, file: "/x.md").contains("下一步") && !MatterChat.opening(d, file: "/x.md").contains("在等"), "办完的不写下一步")
}

// MARK: - 6. 跨天的记账

let day: Double = 86400
let today = t0.addingTimeInterval(30 * day)
let lastNight = today.addingTimeInterval(-day)
func dated(_ c: ConversationRecord, _ daysAgo: Double) -> ConversationRecord {
    var c = c
    c.updated = today.addingTimeInterval(-daysAgo * day)
    c.started = c.updated.addingTimeInterval(-600)
    return c
}
func waiting(_ q: String = "约朋友", _ daysAgo: Double = 2) -> ConversationRecord { dated(conv([user(q), ai("挑一个。", [meet])]), daysAgo) }
func ids(_ items: [MemoryDream.CarryItem]) -> [UUID] { items.map(\.conv.id) }
/// 上一轮（lastNight）把这几件列上了日报
func shownLastNight(_ cs: [ConversationRecord]) -> [String: MemoryDream.CarryMark] {
    let items = MemoryDream.openItems(cs, marks: [:], since: lastNight.addingTimeInterval(-day), now: lastNight)
    return MemoryDream.nextMarks([:], all: cs, displayed: items, held: [], verdicts: [:], now: lastNight)
}

section("昨天没更新、还没收尾的对话：今天照样带上，标上昨天提过；回看 14 天") {
    let c = waiting()
    let marks = shownLastNight([c])
    eq(marks[c.id.uuidString]?.shown, lastNight, "昨晚列上过")
    let items = MemoryDream.openItems([c], marks: marks, since: lastNight, now: today)
    eq(ids(items), [c.id], "这一轮它没更新，还是带上了")
    eq(MemoryDream.carryLabel(shown: items.first!.shown!, now: today), "昨天提过", "标记")
    let d15 = waiting("15 天前的", 15)
    var mine = waiting("整理自己的", 1); mine.app = MemoryDream.appName
    eq(MemoryDream.openItems([d15, mine], marks: [:], since: lastNight, now: today), [], "14 天外的、整理自己的不带")
}

section("模型的判断记下来：「办完了」给了依据就不再带、只出现一次；没依据不算") {
    let c = waiting("约朋友聊周末", 2)
    let other = dated(conv([user("给朋友发周五的邀请"), ai("发了。")]), 1)
    let plan = MemoryDream.plan(all: [c, other], state: .init(carry: shownLastNight([c])), matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(plan.keyed.map(\.key), ["C1", "C2"].filter { _ in plan.reviewed.count == 2 } + (plan.reviewed.count == 1 ? ["C1"] : []), "编号")
    let key = plan.keyed.first { $0.item.conv.id == c.id }!.key
    func run(_ json: String) -> MemoryDream.DreamConcludeResult {
        MemoryDream.conclude(.init(plan: plan, name: "x", output: json, before: [:], after: [:], stats: DreamStats(),
                                   exists: { $0 == other.id || $0 == c.id }, record: { id in [c, other].first { $0.id == id } }))
    }
    // 没依据：不算，照旧列着
    let noEvidence = run("{\"items\":[{\"key\":\"\(key)\",\"verdict\":\"done\",\"title\":\"约朋友聊周末\",\"evidence\":\"应该办完了吧\"}]}")
    check(noEvidence.report.todo.contains { $0.conversation == c.id }, "没给哪份对话、在哪看到的：照旧列着")
    eq(noEvidence.verdicts[c.id], nil, "不记判断")
    check(noEvidence.report.notes.contains { $0.contains("1 件说办完了 / 不用接着办但没给依据，不算；照旧列着的：1 件按记录") }, "运行说明里说了")
    // 依据里的对话 id 是编的：不算
    let fake = run("{\"items\":[{\"key\":\"\(key)\",\"verdict\":\"done\",\"evidence\":\"在另一份对话里发了\",\"evidence_conversation\":\"\(UUID().uuidString)\"}]}")
    eq(fake.verdicts[c.id], nil, "对话 id 不存在：不算")
    // 有依据：记下判断，进「办完的」
    let ok = run("{\"items\":[{\"key\":\"\(key)\",\"verdict\":\"done\",\"title\":\"约朋友聊周末\",\"evidence\":\"后来在另一份对话里发了周五的邀请\",\"evidence_conversation\":\"\(other.id.uuidString)\"}]}")
    eq(ok.verdicts[c.id]?.verdict, "done", "记下判断")
    let line = ok.report.done.first { $0.conversation == c.id }
    check(line?.evidence.contains("后来在另一份对话里发了周五的邀请（见 ") == true && line?.evidence.contains("「给朋友发周五的邀请」") == true,
          "办完的里带依据：写成哪天开始的哪份对话：\(line?.evidence ?? "")")
    check(line?.ref == other.id && line?.evidence.contains(other.id.uuidString) == false, "日报上不摆 id，卡片上「看依据」打开那份对话")
    check(ok.verdicts[c.id]?.evidence.contains(other.id.uuidString) == true, "记账里留着 id")
    let doneCard = DreamReportCards.daily(ok.report).first { ($0["id"] as? String) == "dream-done" }
    let doneRow = (doneCard?["rows"] as? [[String: Any]])?.first
    eq(((doneRow?["actions"] as? [[String: Any]])?.first?["url"] as? String), AICardProtocol.conversationLink(other.id), "「看依据」的链接")
    // 依据很长：卡上照写全文（压成一行），不截成半句加省略号（太长的由卡片折起来、给「展开全文」）
    var longDone = ok.report
    let longEvidence = String(repeating: "后来在另一份对话里把邀请发了出去，朋友回了说周五可以，", count: 4) + "\n最后定在周五晚上"
    longDone.done[0].evidence = longEvidence
    let longSub = (DreamReportCards.daily(longDone).first { ($0["id"] as? String) == "dream-done" }?["rows"] as? [[String: Any]])?.first?["sub"] as? String
    eq(longSub, longEvidence.replacingOccurrences(of: "\n", with: " "), "办完的依据：卡上是全文，不截")
    // 没依据的那件（这件事实成立：有没拍的板）：列着；助手的说法只进运行明细，给用户的是一句用他的话说的提醒
    let claimed = noEvidence.report.todo.first { $0.conversation == c.id }
    check(noEvidence.report.notes.contains { $0.contains("助手说办完了（「应该办完了吧」），但没指出是哪份对话、在哪看到的") }, "运行明细里写出没认的说法")
    eq(claimed?.hint, "可能已经办完了；确实办完了就点「不用了」", "用户看到的提醒")
    check(!DreamReportText.daily(noEvidence.report).contains("助手说办完了"), "文档里不写助手怎么说的")
    check(!ok.report.todo.contains { $0.conversation == c.id }, "不在要你接着办的里")
    // 记账以后：下一天不再带，也不会再进「办完的」
    let marks = MemoryDream.nextMarks(shownLastNight([c]), all: [c, other], displayed: ok.displayed, held: [], verdicts: ok.verdicts, now: today)
    eq(marks[c.id.uuidString]?.verdict, "done", "账上有判断")
    let tomorrow = today.addingTimeInterval(day)
    eq(MemoryDream.openItems([c, other], marks: marks, since: today, now: tomorrow).filter { $0.conv.id == c.id }.count, 0, "下一天不再带")
    let next = MemoryDream.plan(all: [c, other], state: .init(carry: marks), matters: [], now: tomorrow, budget: DreamBudget(), reports: nil)
    let again = MemoryDream.conclude(.init(plan: next, name: "y", output: "{}", before: [:], after: [:], stats: DreamStats()))
    check(!again.report.done.contains { $0.conversation == c.id }, "第二天的日报里不再出现在办完的")
    eq(MemoryDream.nextMarks(marks, all: [c, other], displayed: [], held: [], verdicts: [:], now: tomorrow)[c.id.uuidString]?.verdict, "done", "判断一直留着")
    // 之后又有新的没收尾的事实（又聊了几轮、又断了）：重新出现
    var resumed = c
    resumed.turns += [user("改成下周", 3), ai("下周的两个时间。", [meet.replacingOccurrences(of: "\"id\":\"meet\"", with: "\"id\":\"meet2\",\"replaces\":\"meet\"")], 4)]
    resumed.updated = tomorrow.addingTimeInterval(-3600)
    eq(ids(MemoryDream.openItems([resumed], marks: marks, since: today, now: tomorrow)), [resumed.id], "有新进展：又带上")
}

section("「不用了」：之后不带；打开看了一眼（卡片状态变了）不算新进展；又聊了、又没办成才重新出现") {
    let c = dated(conv([user("约朋友，顺便订酒店"), ai("两件都放在旁边了。", [meet, hotel])]), 1.5)
    let marks = MemoryDream.dismissing(shownLastNight([c]), c, now: today.addingTimeInterval(-0.5 * day))
    check(marks[c.id.uuidString]?.dismissed != nil, "记下了不用了")
    eq(MemoryDream.openItems([c], marks: marks, since: lastNight, now: today), [], "不用了之后不带")
    eq(MemoryDream.nextMarks(marks, all: [c], displayed: [], held: [], verdicts: [:], now: today), marks, "一直留着")
    // 以前的毛病：点了「不用了」以后打开那份对话看一眼，卡片状态重记（等拍板 → 稍后），事实多了一行，又冒出来
    var peeked = c
    peeked.cardStates = ["0/meet": rec { $0.deferred = true }]
    check(!Set(MemoryDream.facts(peeked).lines).isSubset(of: Set(marks[c.id.uuidString]!.facts)), "事实确实变了")
    eq(MemoryDream.openItems([peeked], marks: marks, since: lastNight, now: today), [], "看了一眼：还是不用了")
    var fewer = c
    fewer.cardStates = ["0/meet": rec { $0.picked = (0, 0); $0.done = ["o0:0"] }]
    eq(MemoryDream.openItems([fewer], marks: marks, since: lastNight, now: today), [], "事实少了不算新进展")
    var bounced = c
    bounced.cardStates = ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0" }]
    eq(ids(MemoryDream.openItems([bounced], marks: marks, since: lastNight, now: today)), [c.id], "又没办成：重新出现")
    var again = c
    again.turns += [user("换成下周", 2), ai("下周的两个时间。", [], 3)]
    again.updated = today.addingTimeInterval(-0.1 * day)
    eq(ids(MemoryDream.openItems([again], marks: marks, since: lastNight, now: today)), [again.id], "又聊了几轮：重新出现")
    eq(MemoryDream.nextMarks(marks, all: [], displayed: [], held: [], verdicts: [:], now: today), [:], "记录没了，记账也清掉")
    // 换了个对话的同一件：模型认成 dismissed（指得上点过「不用了」的那件才算）
    let twin = dated(conv([user("再约一次朋友"), ai("挑一个。", [meet])]), 0.3)
    let plan = MemoryDream.plan(all: [c, twin], state: .init(carry: marks), matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(plan.dismissed.map(\.key), ["D1"], "点过「不用了」的列给模型")
    check(MemoryDream.pendingList(plan, files: [:]).contains("- D1「约朋友，顺便订酒店」"), "pending.md 末尾写着")
    let key = plan.keyed.first { $0.item.conv.id == twin.id }!.key
    let bad = MemoryDream.conclude(.init(plan: plan, name: "x", output: "{\"items\":[{\"key\":\"\(key)\",\"verdict\":\"dismissed\",\"same_as\":\"D9\"}]}", before: [:], after: [:], stats: DreamStats()))
    eq(bad.verdicts[twin.id], nil, "指不上（D9）：不算")
    let good = MemoryDream.conclude(.init(plan: plan, name: "x", output: "{\"items\":[{\"key\":\"\(key)\",\"verdict\":\"dismissed\",\"same_as\":\"D1\",\"evidence\":\"同一件事\"}]}", before: [:], after: [:], stats: DreamStats()))
    eq(good.verdicts[twin.id]?.verdict, "dismissed", "指得上：记下")
    check(!good.report.todo.contains { $0.conversation == twin.id } && !good.report.done.contains { $0.conversation == twin.id }, "不列、也不进办完的")
}

section("要你接着办的按钮：接着办 / 去拍板 / 接着聊按记录里的事实定（不靠模型）") {
    // 交回没成功、做到一半断了 → 接着办；有没拍的板、点了「稍后」→ 去拍板；只有「回头再说」「助手最后在问」→ 接着聊
    let stopped = conv([user("接着改博客首页模板"), ai("", [], error: "已停止")])
    let errored = conv([user("接着改博客首页模板"), ai("", [], error: "连不上网络")])
    let cut = conv([user("把下载文件夹按类型整理一下"), ai("图片挪好了。"), user("截图也单独放")])
    let bounced = conv([user("订 12/12 的酒店"), ai("找到一家。", [hotel])], states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0" }])
    let undecided = conv([user("约朋友"), ai("挑一个。", [meet])])
    let later = conv([user("约朋友"), ai("挑一个。", [meet])], states: ["0/meet": rec { $0.deferred = true }])
    let asked = conv([user("这段介绍读起来怎么样"), ai("挺清楚的。要不要改成第一人称？")])
    let promised = conv([user("看看博客评论"), ai("有 3 条。"), user("回复的事明天再说吧"), ai("好。")])
    let both = conv([user("约朋友，顺便订酒店"), ai("两件。", [meet, hotel])], states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0" }])
    eq(MemoryDream.nextAction(MemoryDream.facts(stopped)), .resume, "中途停掉的：接着办")
    eq(MemoryDream.nextAction(MemoryDream.facts(errored)), .resume, "出错断了的：接着办")
    eq(MemoryDream.nextAction(MemoryDream.facts(cut)), .resume, "最后一句没回答的：接着办")
    eq(MemoryDream.nextAction(MemoryDream.facts(bounced)), .resume, "交回没成功的：接着办（助手重试）")
    eq(MemoryDream.nextAction(MemoryDream.facts(undecided)), .decide, "没拍的板：去拍板")
    eq(MemoryDream.nextAction(MemoryDream.facts(later)), .decide, "点了「稍后」：去拍板")
    eq(MemoryDream.nextAction(MemoryDream.facts(asked)), .chat, "助手最后在问：接着聊")
    eq(MemoryDream.nextAction(MemoryDream.facts(promised)), .chat, "你说过明天再说：接着聊")
    eq(MemoryDream.nextAction(MemoryDream.facts(both)), .decide, "又有没拍的板又有没办成的：先拍板（不拍板它也接不下去）")
    // 按钮那一行：前半句是点了真会发生的事，后半句是接下来做什么（以前那种「回到那份对话，……」的开头去掉，免得说两遍）
    eq(DreamNextAction.resume.line("回到那份对话，助手先建「截图」文件夹"), "助手回到原来那份对话自己接着做，右上角会出现它的圆点：助手先建「截图」文件夹", "去掉重复的开头")
    eq(DreamNextAction.chat.line(""), "打开那份对话，你说一句它就接着", "没写下一步：只有前半句")
    eq(DreamNextAction.allCases.map(\.button), ["接着办", "去拍板", "接着聊"], "按钮上的字")
    // 这一轮交回的要你接着办的：TapKite 按事实定按钮、记下入口
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    let c1 = dated(stopped, 0.3), c2 = dated(undecided, 0.3), c3 = dated(asked, 0.3)
    let plan = MemoryDream.plan(all: [c1, c2, c3], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    func k(_ c: ConversationRecord) -> String { plan.keyed.first { $0.item.conv.id == c.id }?.key ?? "?" }
    let out = "{\"items\":[" + [c1, c2, c3].map { "{\"key\":\"\(k($0))\",\"verdict\":\"open\",\"title\":\"t\",\"wanted\":\"w\",\"progress\":\"p\",\"stopped\":\"s\",\"resume\":\"r\"}" }.joined(separator: ",") + "]}"
    let r = MemoryDream.conclude(.init(plan: plan, name: "x", output: out, before: [:], after: [:], stats: DreamStats(), exists: { $0 != c3.id }))
    let pending = MemoryDream.pendingList(plan, files: [:])
    check(pending.contains("- 卡上的按钮：「接着办」——助手回到原来那份对话自己接着做") && pending.contains("- 卡上的按钮：「去拍板」——"),
          "pending.md 里写着每件卡上是哪个按钮（模型写的「接下来做什么」和按钮说得上）")
    let byConv = Dictionary(uniqueKeysWithValues: r.report.todo.map { ($0.conversation, $0) })
    eq(byConv[c1.id]?.action, .resume, "停掉的那件：接着办")
    eq(byConv[c2.id]?.action, .decide, "等拍板的那件：去拍板")
    eq(byConv[c3.id]?.action, .chat, "在问的那件：接着聊")
    eq(byConv[c3.id]?.ref?.exists, false, "记录不在了：入口上记下")
    eq(r.meta.todo.first { $0.conversation == c1.id }?.action, .resume, "元信息里也记下按钮（设置页、接着办发的那句话用）")
    eq(r.meta.todo.first { $0.conversation == c1.id }?.next, "r", "元信息里记下接下来做什么")
}

section("点「接着办」发给助手的那句话：以你的口吻、停在哪按记录现算、做到哪和接下来做什么照日报写的、先看一眼现在的样子") {
    eq(MemoryDream.toAgentVoice("你补了一句「截图也单独放」，助手先建文件夹"), "我补了一句「截图也单独放」，你先建文件夹", "你 → 我，助手 → 你")
    let stopped = MemoryDream.facts(conv([user("接着改博客首页模板"), ai("", [], error: "已停止")]))
    eq(stopped.agentStopLine, "上一轮被我中途停掉了，没做完", "停掉的")
    eq(MemoryDream.facts(conv([user("x"), ai("", [], error: "连不上网络")])).agentStopLine, "上一轮出错断了：连不上网络", "出错的")
    eq(MemoryDream.facts(conv([user("x"), ai("好"), user("截图也单独放")])).agentStopLine, "我最后那句你还没回答就断了（应用退出或会话没了）", "最后一句没回答")
    let bounced = MemoryDream.facts(conv([user("订 12/12 的酒店"), ai("找到一家。", [hotel])], states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0" }]))
    check(bounced.agentStopLine.hasPrefix("我在卡片「") && bounced.agentStopLine.contains("没办成：满房了") && !bounced.agentStopLine.contains("id:"), "交回没成功的：\(bounced.agentStopLine)")
    let line = ReportTodoLine(title: "把博客首页文章列表改成卡片样式", conversation: UUID(), matter: "blog-theme", stopped: "你中途停掉了",
                              progress: "index.html 改了一半，没提交", next: "回到那份对话，助手从 index.html 改到的地方接着改，改完本地预览给你看", action: .resume)
    let msg = MemoryDream.resumeMessage(title: line.title, facts: stopped, line: line)
    eq(msg, """
    接着办「把博客首页文章列表改成卡片样式」——我在日报上点了「接着办」。
    上次停在：上一轮被我中途停掉了，没做完。做到了：index.html 改了一半，没提交。
    接下来：你从 index.html 改到的地方接着改，改完本地预览给我看。
    先看一眼现在的样子（文件、网页可能已经变了）再接着做；跟上面说的对不上，先停下来告诉我。
    """, "整句")
    let bare = MemoryDream.resumeMessage(title: "整理下载文件夹", facts: stopped, line: nil)
    check(bare.contains("接下来：从停下的地方接着做完。") && !bare.contains("做到了："), "以前的日报没有进度和下一步：少说两句")
    check(!msg.contains("C1") && msg.range(of: #"[0-9A-F]{8}-[0-9A-F]{4}-"#, options: .regularExpression) == nil, "不带编号和 id")
    check(MemoryDream.facts(conv([user("x"), ai("", [], error: "已停止"), user(msg)])).promises.isEmpty, "这句话不会被下一轮当成「回头再说」")
}

section("点了「接着办」之后的记账：那句话接在原来那份对话里；办完了不再列、算今天的新对话；又停了按新的一件列（不标昨天提过）") {
    let base = 29.0 * 24 * 60    // 分钟：比 today 早一天
    var c = conv([user("把下载文件夹按类型整理一下", base - 30), ai("图片挪好了。", [], base - 28), user("截图也单独放", base - 25)])
    c.started = at(base - 30); c.updated = at(base - 25)
    let f = MemoryDream.facts(c)
    eq(MemoryDream.nextAction(f), .resume, "最后一句没回答：接着办")
    let marks = shownLastNight([c])
    check(marks[c.id.uuidString]?.shown != nil, "昨晚列上过")
    let msg = MemoryDream.resumeMessage(title: "把下载文件夹整理完", facts: f, line: nil)
    let later = base + 0.8 * 24 * 60    // 列上日报之后、这一轮之前
    var done = c
    done.turns += [user(msg, later), ai("截图挪好了，安装包和文档也挪了。", [], later + 3)]
    done.updated = at(later + 3)
    check(MemoryDream.facts(done).isClear, "办完了：事实清了")
    eq(MemoryDream.openItems([done], marks: marks, since: lastNight, now: today), [], "办完了：不再列成要你接着办")
    let plan = MemoryDream.plan(all: [done], state: .init(watermark: lastNight, carry: marks), matters: [], now: today, budget: DreamBudget(), reports: nil)
    check(plan.fresh.contains { $0.id == c.id }, "这份对话这一轮算新对话：进「今天做了什么」")
    check(!plan.keyed.contains { $0.item.conv.id == c.id }, "不再细看成没办完的")
    var again = c
    again.turns += [user(msg, later), ai("", [], error: "连不上网络", later + 1)]
    again.updated = at(later + 1)
    let items = MemoryDream.openItems([again], marks: marks, since: lastNight, now: today)
    eq(ids(items), [c.id], "又停了：重新出现")
    check(items.first?.shown == nil, "不标昨天提过（之后有了新进展，是新的一件）")
    eq(MemoryDream.nextAction(MemoryDream.facts(again)), .resume, "出错断了：还是接着办")
}

section("无人值守的那一轮不会触发「接着办」：整理、调度、日报的代码里没有发消息的路径") {
    // 接着办只在两处发：main.swift 的 tapkite://resume/ 处理（用户点卡片）和设置页的日报（用户点按钮），都走 DreamResume.perform。
    // 整理那一轮（MemoryDream / DreamGuard / DreamReport / UnattendedRun）只写出 tapkite://resume/ 的链接，从不发消息、不按链接
    let dir = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
    for file in ["MemoryDream.swift", "DreamGuard.swift", "DreamReport.swift", "UnattendedRun.swift"] {
        let src = (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
        check(!src.isEmpty, "\(file) 读得到")
        let code = src.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        for word in ["RecordConversations", "DreamResume", "AICardLinks.shared", ".send(.text", ".send(.action", "resumeID("] {
            check(!code.contains(word), "\(file) 里没有「\(word)」")
        }
    }
    // 发的地方只有用户点的那两处
    let main = (try? String(contentsOf: dir.appendingPathComponent("main.swift"), encoding: .utf8)) ?? ""
    check(main.contains("links.on(AICardProtocol.resumeID)") && main.contains("DreamResume.perform("), "main.swift：点了 tapkite://resume/ 才发")
    let page = (try? String(contentsOf: dir.appendingPathComponent("DailyPage.swift"), encoding: .utf8)) ?? ""
    check(page.components(separatedBy: "DreamResume.perform(").count - 1 == 1, "设置页只有点按钮那一处")
}

section("记账的日期：对话记录按秒存，差 1 秒以内算没动；状态存取") {
    let c = waiting()
    var m = MemoryDream.CarryMark(at: c.updated.addingTimeInterval(0.7), facts: MemoryDream.facts(c).lines, shown: lastNight)
    check(MemoryDream.isCurrent(m, c, MemoryDream.facts(c)), "早了不到 1 秒：还作数")
    m.at = c.updated.addingTimeInterval(-120)
    check(!MemoryDream.isCurrent(m, c, MemoryDream.facts(c)), "之后又更新过：作废")
    // 旧版的状态文件（没有判断那几个字段）也读得回来
    let old = "{\"carry\":{\"k\":{\"at\":0,\"facts\":[\"没拍的板：x\"],\"shown\":0,\"dismissed\":10}},\"watermark\":5}"
    let s = try? JSONDecoder().decode(MemoryDream.State.self, from: Data(old.utf8))
    check(s?.carry?["k"]?.dismissed != nil && s?.carry?["k"]?.resolved == nil, "旧格式兼容")
}

section("整理状态挪出记忆目录：第一次读时从旧位置搬过来") {
    let fm = FileManager.default
    try? fm.removeItem(at: MemoryDream.stateURL)
    try? fm.createDirectory(at: AgentMemory.memoryDir, withIntermediateDirectories: true)
    try? "{\"watermark\":12345}".write(to: MemoryDream.legacyStateURL, atomically: true, encoding: .utf8)
    eq(MemoryDream.readState().watermark, Date(timeIntervalSinceReferenceDate: 12345), "读到旧的")
    check(fm.fileExists(atPath: MemoryDream.stateURL.path), "搬到 ~/tapkite/.tapkite/dream-state.json")
    check(MemoryDream.stateURL.path.hasPrefix(sandbox.path) && !MemoryDream.stateURL.path.contains("/memory/"), "不在记忆仓库里")
    try? fm.removeItem(at: MemoryDream.stateURL)
    try? fm.removeItem(at: MemoryDream.legacyStateURL)
}

section("「接着聊这件」开的对话：整理时摘录里写明、pending.md 写已归到、没办完的事归回这件") {
    var m = Matter(id: "blog-speed", title: "博客首页打开慢")
    m.problem = "首页打开要 8 秒"; m.status = .active
    let chat = dated(conv([user(MatterChat.opening(m, file: "/tmp/x/blog-speed.md")), ai("读了。从压缩脚本接着写？", [meet])]), 0.5)
    eq(MemoryDream.chatMatter(chat), "blog-speed", "认得出是从哪件开的")
    let dg = MemoryDream.digest(chat)
    check(dg.contains("接着聊的事项：blog-speed（用户在日报上点「接着聊这件」开的这份对话"), "摘录开头写明归到哪件")
    check(dg.contains("【接着聊事项：blog-speed】"), "开场话原文留在摘录里")
    let plan = MemoryDream.plan(all: [chat], state: .init(), matters: [m], now: today, budget: DreamBudget(), reports: nil)
    check(MemoryDream.pendingList(plan, files: [:]).contains("- 已经归到事项：blog-speed（博客首页打开慢）"), "相关对话里还没有它，也认得出归到哪件")
    let r = MemoryDream.conclude(.init(plan: plan, name: "x", output: "{\"items\":[{\"key\":\"C1\",\"verdict\":\"open\",\"title\":\"挑一个时间\",\"point\":\"等你挑时间\"}]}",
                                       before: ["blog-speed": m], after: ["blog-speed": m], stats: DreamStats()))
    eq(r.report.todo.first?.matter, "blog-speed", "模型没写 matter：凭标记归回这件")
    // 别的对话里随口提到这个标记不算：只认第一句
    let other = dated(conv([user("看看博客"), ai("好。"), user("【接着聊事项：blog-speed】这几个字是什么")]), 0.4)
    eq(MemoryDream.chatMatter(other), nil, "只认第一句里的标记")
}

// MARK: - 7. 这一轮做什么

section("这一轮做什么：完全没东西不出；只有在跟的事项也出（不开会话）；有新对话 / 没办完的 / 要核实的开会话") {
    let now = today
    func m(_ st: MatterStatus, sources: Bool = false) -> Matter { var x = Matter(id: "x-\(st.rawValue)", title: "x"); x.status = st; x.sources = sources ? ["~/x"] : []; return x }
    var s = MemoryDream.State(); s.watermark = now.addingTimeInterval(-day); s.lastWeekly = DreamDates.isoWeek(Calendar.current.date(byAdding: .day, value: -7, to: DreamDates.weekStart(now))!)
    eq(MemoryDream.plan(all: [], state: s, matters: [], now: now, budget: DreamBudget(), reports: nil).mode, .nothing, "什么都没有：不出")
    let checkedToday: (MatterStatus) -> Matter = { st in
        var x = m(st); x.progress = [MatterProgress(date: DreamDates.day(now), text: "核实（04:00 看 ~/x）：没变")]; return x
    }
    eq(MemoryDream.plan(all: [], state: s, matters: [checkedToday(.paused), m(.done)], now: now, budget: DreamBudget(), reports: nil).mode, .nothing, "只有搁置（今天看过）、办完的：不出")
    eq(MemoryDream.plan(all: [], state: s, matters: [checkedToday(.active)], now: now, budget: DreamBudget(), reports: nil).mode, .tapkiteOnly, "在跟的事项今天都核实过了：TapKite 自己写一份")
    eq(MemoryDream.plan(all: [], state: s, matters: [m(.active)], now: now, budget: DreamBudget(), reports: nil).mode, .agent, "有在跟的事项、今天还没核实：开会话去看")
    let p0 = MemoryDream.plan(all: [], state: s, matters: [m(.active)], now: now, budget: DreamBudget(), reports: nil)
    eq(p0.inboxSince, now.addingTimeInterval(-3 * 86400), "找过你的：第一次从 3 天前看起")
    var seen = s; seen.inboxSince = now.addingTimeInterval(-30 * 3600)
    eq(MemoryDream.plan(all: [], state: seen, matters: [], now: now, budget: DreamBudget(), reports: nil).inboxSince, now.addingTimeInterval(-30 * 3600), "之后从上次真查到的那一刻看起")
    seen.inboxSince = now.addingTimeInterval(-20 * 86400)
    eq(MemoryDream.plan(all: [], state: seen, matters: [], now: now, budget: DreamBudget(), reports: nil).inboxSince, now.addingTimeInterval(-7 * 86400), "隔得再久最多回看 7 天")
    eq(MemoryDream.plan(all: [], state: s, matters: [m(.waiting, sources: true)], now: now, budget: DreamBudget(), reports: nil).mode, .agent, "有在等别人、要核实的：开会话")
    let fresh = dated(conv([user("把读书会加到日历"), ai("加好了。", [cal])]), 0.2)
    eq(MemoryDream.plan(all: [fresh], state: s, matters: [], now: now, budget: DreamBudget(), reports: nil).mode, .agent, "有新对话：开会话")
    var old = s; old.watermark = now
    eq(MemoryDream.plan(all: [waiting("约朋友", 3)], state: old, matters: [], now: now, budget: DreamBudget(), reports: nil).mode, .agent, "只有没办完的：开会话判断")
}

section("细看几件、按记录列几件、收起几件：数得清，多的不会看不见") {
    let cs = (1...8).map { waiting("第 \($0) 件", Double($0) * 0.5) }
    let hints = (1...3).map { i in dated(conv([user("帮我看看第 \(i) 段"), ai("要我顺便改成英文吗？")]), 3 + Double(i) * 0.1) }
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-4 * day)
    let plan = MemoryDream.plan(all: cs + hints, state: s, matters: [], now: today, budget: DreamBudget(reviewLimit: 5), reports: nil)
    eq(plan.reviewed.count, 5, "细看 5 件")
    eq(plan.overflow.count, 3, "事实成立的 3 件按记录列出")
    eq(plan.held.count, 3, "只有线索的 3 件收起，下次接着排")
    let r = MemoryDream.conclude(.init(plan: plan, name: "x", output: "{}", before: [:], after: [:], stats: DreamStats(), budget: DreamBudget(reviewLimit: 5)))
    eq(r.report.todo.count, 8, "日报里 8 件全列：细看的 5 + 按记录的 3（模型都没交回判断）")
    eq(r.report.todo.filter(\.reviewed).count, 0, "没交回判断的都标「按记录列出」")
    eq(r.displayed.count, 8, "8 件都记成列上过")
    let marks = MemoryDream.nextMarks([:], all: cs + hints, displayed: r.displayed, held: plan.held, verdicts: r.verdicts, now: today)
    eq(marks.count, 11, "列上的 8 件 + 收起的 3 件都记账")
    check(hints.allSatisfy { marks[$0.id.uuidString]?.shown == nil }, "收起的还没列上过")
}

section("要你接着办的：这一轮写的在前；没交回的照上次写的（标题、事项沿用）；只有字面线索又没认的先不列；同一件只在办完的里出现一次") {
    let stuck = waiting("约朋友聊周末", 2.5)                                                     // 有没拍的板：事实成立
    let asked = dated(conv([user("帮我看看这段介绍"), ai("挺清楚的。要我顺便改成第一人称吗？")]), 2.4)   // 只有「助手最后在问」
    let promised = dated(conv([user("看看博客的新评论"), ai("找到 3 条。"), user("回复的事明天再说吧", 2), ai("好，先放着。", [], 3)]), 2.3)
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-3 * day)
    let p1 = MemoryDream.plan(all: [stuck, asked, promised], state: s, matters: [], now: lastNight, budget: DreamBudget(), reports: nil)
    func key(_ p: MemoryDream.DreamPlan, _ c: ConversationRecord) -> String { p.keyed.first { $0.item.conv.id == c.id }!.key }
    // 第一天：模型认了 promised 是要办的（open），stuck 没交回，asked 没交回
    let open = "{\"items\":[{\"key\":\"\(key(p1, promised))\",\"verdict\":\"open\",\"title\":\"回复博客的 3 条新评论\",\"matter\":\"blog-theme\",\"wanted\":\"看看博客新评论\",\"progress\":\"找到 3 条\",\"stopped\":\"你说明天再回\",\"resume\":\"助手各写一段回复草稿\"}]}"
    var blog = Matter(id: "blog-theme", title: "给博客换主题"); blog.status = .active
    let r1 = MemoryDream.conclude(.init(plan: p1, name: "d1", output: open, before: [:], after: ["blog-theme": blog], stats: DreamStats()))
    eq(r1.report.todo.map(\.title), ["回复博客的 3 条新评论", "约朋友聊周末"], "这一轮写了四样的在前，按记录列的在后；只有字面线索、没认的那件（asked）不列")
    eq(r1.report.todo.map(\.reviewed), [true, false], "谁是模型写的")
    check(r1.report.notes.contains { $0.contains("「约朋友聊周末」：助手这次没交回判断，按对话记录列的") }, "为什么按记录列：只进运行明细")
    eq(r1.held.map(\.conv.id), [asked.id], "asked 收起来")
    let doc1 = DreamReportText.daily(r1.report)
    check(!doc1.contains("说明：") && !doc1.contains("没交回判断") && !doc1.contains("按对话记录列的"), "文档里没有「说明」这类内部说法")
    eq(r1.report.todo[1].point, MemoryDream.facts(stuck).stopLine, "按记录列的那件：关键的一句用「为什么停了」")
    let m1 = MemoryDream.nextMarks([:], all: [stuck, asked, promised], displayed: r1.displayed, held: p1.held + r1.held, verdicts: r1.verdicts, now: lastNight)
    eq(m1[promised.id.uuidString]?.brief?.title, "回复博客的 3 条新评论", "记下模型写的四样")
    check(m1[asked.id.uuidString]?.shown == nil && m1[asked.id.uuidString] != nil, "收起来的记一笔、还没列上过")
    // 第二天：模型都没交回 → promised 照昨天写的（标题、事项、四样），说明里写清；asked 还是不列；pending.md 写出上次的标题
    let p2 = MemoryDream.plan(all: [stuck, asked, promised], state: .init(watermark: lastNight, carry: m1), matters: [blog], now: today, budget: DreamBudget(), reports: nil)
    check(MemoryDream.pendingList(p2, files: [:]).contains("- 上次日报里的标题：回复博客的 3 条新评论（事项 blog-theme）"), "pending.md 写出上次的标题，模型沿用")
    let r2 = MemoryDream.conclude(.init(plan: p2, name: "d2", output: "{\"items\":[]}", before: ["blog-theme": blog], after: ["blog-theme": blog], stats: DreamStats()))
    let carried = r2.report.todo.first { $0.conversation == promised.id }
    check(carried?.title == "回复博客的 3 条新评论" && carried?.matter == "blog-theme" && carried?.progress == "找到 3 条" && carried?.reviewed == true,
          "照昨天写的：标题、事项、四样都在")
    check(r2.report.notes.contains { $0.contains("照 \(DreamDates.short(lastNight)) 写的（之后这份对话没有新进展）") }, "照哪天写的：只进运行明细")
    eq(carried?.since, "昨天提过，之后没有新进展", "用户看到的：用他的话说这件昨天列过、之后没动")
    check(!DreamReportText.daily(r2.report).contains("照 ") && !DreamReportText.daily(r2.report).contains("照上次写的"), "文档里不说照谁写的")
    check(!r2.report.todo.contains { $0.conversation == asked.id }, "asked 还是不列")
    eq(r2.report.todo.map(\.conversation), [promised.id, stuck.id], "照上次写的排在按记录列的前面")
    // promised 之后又聊了：上次写的四样不作数（要重新看），标题沿用
    var later = promised
    later.turns += [user("先回第一条", 5), ai("写好了第一条的回复。要我接着写第二条吗？", [], 6)]
    later.updated = today.addingTimeInterval(-600)
    let p3 = MemoryDream.plan(all: [stuck, asked, later], state: .init(watermark: lastNight, carry: m1), matters: [blog], now: today, budget: DreamBudget(), reports: nil)
    let it3 = p3.reviewed.first { $0.conv.id == later.id }
    check(it3?.brief?.title == "回复博客的 3 条新评论" && it3?.briefCurrent == false, "有新进展：标题留着，四样不作数")
    let r3 = MemoryDream.conclude(.init(plan: p3, name: "d3", output: "{}", before: [:], after: ["blog-theme": blog], stats: DreamStats()))
    check(r3.held.contains { $0.conv.id == later.id }, "只有字面线索、这次没认：收起来（等模型重新看）")
    // 办完的：一件事项办完了，归在它下面的那件不再单独写一行
    var doneBlog = blog; doneBlog.status = .done; doneBlog.doneOn = DreamDates.day(today); doneBlog.progress = [MatterProgress(date: DreamDates.day(today), text: "新主题发布了")]
    let other = dated(conv([user("把新主题发布了"), ai("发布好了。")]), 0.1)
    let p4 = MemoryDream.plan(all: [stuck, other], state: .init(watermark: lastNight), matters: [blog], now: today, budget: DreamBudget(), reports: nil)
    let done4 = "{\"items\":[{\"key\":\"\(key(p4, stuck))\",\"verdict\":\"done\",\"title\":\"约朋友聊周末\",\"matter\":\"blog-theme\",\"evidence\":\"在另一份对话里定了\",\"evidence_conversation\":\"\(other.id.uuidString)\"}]}"
    let r4 = MemoryDream.conclude(.init(plan: p4, name: "d4", output: done4, before: ["blog-theme": blog], after: ["blog-theme": doneBlog], stats: DreamStats(),
                                        exists: { $0 == other.id }))
    eq(r4.report.done.map(\.kind), [.matter], "事项办完了：只写事项那一行")
    check(r4.verdicts[stuck.id]?.verdict == "done", "判断照样记账（不再列）")
}

section("周一：多出上一周的周报（上一周有东西才出，出过就不再出）") {
    var comps = DateComponents(); comps.year = 2026; comps.month = 12; comps.day = 7; comps.hour = 4; comps.minute = 30
    let monday = Calendar.current.date(from: comps)!
    var x = Matter(id: "blog-theme", title: "给博客换主题")
    // 今天已经核实过（不然在跟的事项每天都要开会话去看）
    x.progress = [MatterProgress(date: "2026-12-03", text: "选了主题"), MatterProgress(date: "2026-12-07", text: "核实（04:00 看 ~/x）：没变")]
    let s = MemoryDream.State()
    let p = MemoryDream.plan(all: [], state: s, matters: [x], now: monday, budget: DreamBudget(), reports: nil)
    eq(p.weekly?.name, "2026-W49", "上一周是 W49")
    eq(p.weekly.map { DreamDates.day($0.start) }, "2026-11-30", "从周一 11/30 起")
    eq(p.mode, .tapkiteOnly, "只有周报要出：不开会话也出")
    var done = s; done.lastWeekly = "2026-W49"
    eq(MemoryDream.plan(all: [], state: done, matters: [x], now: monday, budget: DreamBudget(), reports: nil).weekly == nil, true, "出过了不再出")
    var y = x; y.progress = [MatterProgress(date: "2026-11-20", text: "很早的")]
    eq(MemoryDream.plan(all: [], state: s, matters: [y], now: monday, budget: DreamBudget(), reports: nil).weekly == nil, true, "上一周什么都没有：不出")
    let tuesday = monday.addingTimeInterval(day)
    eq(MemoryDream.plan(all: [], state: s, matters: [x], now: tuesday, budget: DreamBudget(), reports: nil).weekly?.name, "2026-W49", "周一没做成，周二第一次成功时补出")
    var ran = s; ran.lastRun = monday
    eq(MemoryDream.plan(all: [], state: ran, matters: [x], now: tuesday, budget: DreamBudget(), reports: nil).weekly == nil, true,
       "这周一已经做成过（当时上一周没东西）：周二不补（事项进度是周一从旧对话里补记的）")
    var lastWeek = s; lastWeek.lastRun = monday.addingTimeInterval(-2 * day)
    eq(MemoryDream.plan(all: [], state: lastWeek, matters: [x], now: monday, budget: DreamBudget(), reports: nil).weekly?.name, "2026-W49", "上周六做成过不算这一周")
}

// MARK: - 8. daily.json 的解析

section("daily.json：标准的、宽容的（尾逗号、注释）、坏的、没交回") {
    let good = MemoryDream.DreamOutput.parse("{\"headline\":\"博客主题换好了\",\"items\":[{\"key\":\"c1\",\"verdict\":\"OPEN\",\"title\":\"x\"}],\"checks\":[{\"matter\":\"blog-theme\",\"where\":\"~/Projects/blog\",\"found\":\"有新提交\",\"ok\":true}],\"memory\":[{\"file\":\"a.md\",\"change\":\"新记\",\"what\":\"w\",\"why\":\"y\"}],\"skills\":[{\"name\":\"pdf-text\",\"title\":\"t\"}]}")
    eq(good.headline, "博客主题换好了", "一句话")
    eq(good.items["C1"]?.verdict, "open", "编号、判断不分大小写")
    eq(good.checks.count, 1, "核实"); eq(good.memory.count, 1, "记忆"); eq(good.skills["pdf-text"]?.title, "t", "草稿")
    let loose = MemoryDream.DreamOutput.parse("{\n // 注释\n \"items\": [{\"key\": \"C1\", \"verdict\": \"done\", \"evidence\": \"在对话里办了\",},],\n}")
    eq(loose.items["C1"]?.verdict, "done", "宽容的写法也读")
    eq(MemoryDream.DreamOutput.parse(nil).problems, ["这一轮没交回 daily.json"], "没交回")
    eq(MemoryDream.DreamOutput.parse("写好了").problems, ["daily.json 读不懂（不是一个 JSON 对象）"], "不是 JSON")
}

section("归到事项、一句话结论不许带件数（件数 TapKite 算）") {
    let c = waiting("约朋友聊周末", 0.3)
    let plan = MemoryDream.plan(all: [c], state: .init(), matters: [], now: today, budget: DreamBudget(), reports: nil)
    var weekend = Matter(id: "weekend-plan", title: "约朋友定周末的安排")
    weekend.conversations = [c.id]; weekend.status = .waiting
    let r = MemoryDream.conclude(.init(plan: plan, name: "x", output: "{\"headline\":\"有 3 件要你接着办\",\"items\":[{\"key\":\"C1\",\"verdict\":\"open\",\"title\":\"挑约朋友的时间\",\"wanted\":\"约朋友聊周末\",\"quote\":\"约朋友聊周末\",\"quote_at\":\"12-01 20:00\",\"progress\":\"找好了两个时间\",\"stopped\":\"等你挑\",\"resume\":\"回到对话挑一个，助手就发邀请\"}]}",
                                     before: [:], after: ["weekend-plan": weekend], stats: DreamStats()))
    eq(r.report.todo.first?.matter, "weekend-plan", "对话 id 在事项的相关对话里：归到那件")
    eq(r.report.todo.first?.wanted, "约朋友聊周末（12-01 20:00 你说：「约朋友聊周末」）", "原话和时间接上")
    check(r.report.todo.first?.reviewed == true, "细看过的")
    check(!r.report.headline.contains("3 件"), "写了件数的结论不用（换成 TapKite 的）")
    check(r.report.headline.contains("挑约朋友的时间"), "TapKite 的结论说最要紧的那件")
}

section("daily.json 的新字段：每件事项「今天的关键变化」、要你接着办的「一句关键的话」；写法宽一点也认") {
    let o = MemoryDream.DreamOutput.parse("{\"matters\":[{\"id\":\"blog-speed\",\"today\":\"查出是图片没压缩，压了，首页 1.5 秒打开\"},{\"matter\":\"hike\",\"change\":\"定了周六\"}],\"items\":[{\"key\":\"C1\",\"verdict\":\"open\",\"point\":\"满房了没订成，要你换一家\"}]}")
    eq(o.matters, ["blog-speed": "查出是图片没压缩，压了，首页 1.5 秒打开", "hike": "定了周六"], "数组写法（id / matter、today / change 都认）")
    eq(o.items["C1"]?.point, "满房了没订成，要你换一家", "一句关键的话")
    eq(MemoryDream.DreamOutput.parse("{\"matters\":{\"blog-speed\":\"首页恢复正常\"}}").matters, ["blog-speed": "首页恢复正常"], "写成对象也认")
    eq(MemoryDream.DreamOutput.parse("{}").matters, [:], "没写就是空的")
}

/// 构造一份一轮的输入：before → after 两份事项（after 里给的进度算这一轮新添的），模型交回 output
func roundResult(before: [Matter], after: [Matter], output: String, withoutAgent: Bool = false, stats: DreamStats = DreamStats()) -> MemoryDream.DreamConcludeResult {
    var b: [String: Matter] = [:], a: [String: Matter] = [:]
    for m in before { b[m.id] = m }
    for m in after { a[m.id] = m }
    let plan = MemoryDream.plan(all: [], state: .init(watermark: today), matters: before, now: today, budget: DreamBudget(), reports: nil)
    return MemoryDream.conclude(.init(plan: plan, name: "2026-12-08", output: output, before: b, after: a, stats: stats, withoutAgent: withoutAgent))
}

func speedMatter(_ progress: [String] = [], outcome: String = "还没有结果，刚查出原因") -> Matter {
    var m = Matter(id: "blog-speed", title: "博客首页打开慢")
    m.status = .active; m.problem = "首页打开要 8 秒，读者等不及"; m.goal = "首页 2 秒内打开"; m.approach = "压缩图片，按需加载"; m.outcome = outcome
    m.next = "上线后看一周"; m.progress = progress.map { MatterProgress(date: String($0.prefix(10)), text: String($0.dropFirst(11))) }
    return m
}

section("今天的关键变化：用模型写的；没写、写成空话的用当天最后一条进度（文档里不说谁没写）；只核实了的不算今天做的事") {
    let before = speedMatter(["2026-12-05 查出首页图片没压缩"])
    let after = speedMatter(["2026-12-05 查出首页图片没压缩", "2026-12-07 压缩并改成按需加载，本地 1.5 秒打开", "2026-12-08 核实（04:30 看 ~/Projects/blog 的 git log）：12/07 提交了「压缩图片」"],
                            outcome: "本地 1.5 秒打开，流量省一半")
    let good = roundResult(before: [before], after: [after], output: "{\"matters\":[{\"id\":\"blog-speed\",\"today\":\"图片压好了，本地首页 1.5 秒打开\"}]}")
    eq(good.report.today.first?.change, "图片压好了，本地首页 1.5 秒打开", "用模型写的")
    eq(good.report.today.first?.changed, [MatterStory.outcome], "今天改写了结果和收益")
    eq(good.report.today.first?.outcomeBefore, "还没有结果，刚查出原因", "记下整理前的结果（周报算从哪到哪）")
    eq(good.meta.matters?.first?.change, "图片压好了，本地首页 1.5 秒打开", "元信息里也有一行")
    let missing = roundResult(before: [before], after: [after], output: "{}")
    eq(missing.report.today.first?.change, "压缩并改成按需加载，本地 1.5 秒打开", "没写：用当天最后一条有实际动作的进度")
    let mdMissing = DreamReportText.daily(missing.report)
    check(mdMissing.contains("今天事项里记了一条：压缩并改成按需加载，本地 1.5 秒打开") && !mdMissing.contains("没交回"),
          "今天没有对话归到它：组头下面一句，不说谁没写")
    let vague = roundResult(before: [before], after: [after], output: "{\"matters\":[{\"id\":\"blog-speed\",\"today\":\"推进中\"}]}")
    eq(vague.report.today.first?.change, "压缩并改成按需加载，本地 1.5 秒打开", "写成空话：不用")
    check(vague.report.notes.contains { $0.contains("写成了空话（「推进中」）") }, "明细里记下")
    // 只去看了一眼的：不是今天做的事，放进「在跟但今天没动的」，写一句看到了什么
    let checked = speedMatter(["2026-12-05 查出首页图片没压缩", "2026-12-08 核实（04:30 看 ~/Projects/blog 的 git log）：没有新提交"])
    let ck = roundResult(before: [before], after: [checked], output: "{}").report
    check(ck.today.isEmpty && ck.groups.isEmpty, "只核实了：不算今天有进展")
    eq(ck.tracking.first?.checked, "没有新提交", "在跟的那一行写整理时看到了什么")
    check(DreamReportText.daily(ck).contains("整理时去看了一眼：没有新提交"), "文档里那一行")
    // 核实了没看到变化：进度里没加，「去看了一眼」照 checks 里那条写；只记了 checked 不算今天动过
    var stamped = before; stamped.checkedOn = "2026-12-08"
    let same = roundResult(before: [before], after: [stamped],
                           output: "{\"checks\":[{\"matter\":\"blog-speed.md\",\"where\":\"~/Projects/blog 的 git log\",\"found\":\"仍是 12-05 那次提交\",\"ok\":true}]}").report
    check(same.today.isEmpty && same.groups.isEmpty, "没变化：不算今天有进展")
    eq(same.tracking.first?.checked, "仍是 12-05 那次提交", "在跟的那一行照 checks 写看到了什么")
    let miss = roundResult(before: [before], after: [stamped],
                           output: "{\"checks\":[{\"matter\":\"blog-speed\",\"where\":\"后台\",\"found\":\"要登录\",\"ok\":false}]}").report
    eq(miss.tracking.first?.checked, "没查到，要登录", "没查到的说没查到")
    var fresh = speedMatter(); fresh.id = "new-one"; fresh.title = "新的一件"
    eq(roundResult(before: [], after: [fresh], output: "{}").report.today.first?.change, "新记下这件事", "新记下、还没有进度")
    // 交回了今天没动的事项：不用，明细里说
    let stray = roundResult(before: [before], after: [after], output: "{\"matters\":[{\"id\":\"blog-speed\",\"today\":\"图片压好了\"},{\"id\":\"ghost\",\"today\":\"不知道哪件\"}]}")
    check(stray.report.notes.contains("交回了事项 ghost 的关键变化，但它今天没有新进度，没用上"), "对不上的不用")
    // 写得长的照样存全文（以前超过 80 字截成半句加「…」，页面上点不开）；兜底用的那条进度也不截
    let longChange = "图片全部压成 WebP 并改成按需加载，本地首页从 4 秒降到 1.5 秒打开；另外把字体换成子集、去掉了两个没用的脚本，手机上首屏流量省了一半，线上还没发布，等周末合进主分支以后再看一眼真实的数字"
    check(longChange.count > 80, "（构造）这句超过以前的 80 字")
    let long = roundResult(before: [before], after: [after], output: "{\"matters\":[{\"id\":\"blog-speed\",\"today\":\"\(longChange)\"}]}")
    eq(long.report.today.first?.change, longChange, "写得长：一个字不少")
    eq(long.meta.matters?.first?.change, longChange, "元信息里也是全文")
    let longEntry = "2026-12-07 " + longChange
    let fb = roundResult(before: [before], after: [speedMatter(["2026-12-05 查出首页图片没压缩", longEntry])], output: "{}")
    check(fb.report.today.first?.change.hasSuffix("再看一眼真实的数字") == true && fb.report.today.first?.change.contains("…") == false, "没写、用当天那条进度兜底：也不截")
}

section("开头的关键几行：要你动手的点名、今天最大的进展、卡着的；没有的那一项不写，三样都没有写一句") {
    func todo(_ title: String, blocked: Bool = false, point: String = "", stopped: String = "等你回话") -> DreamTodo {
        DreamTodo(key: "C1", conversation: UUID(), title: title, point: point, wanted: "w", progress: "p", stopped: stopped, resume: "r", reviewed: true, blocked: blocked)
    }
    func mt(_ title: String, status: MatterStatus = .active, change: String, changed: [String] = [], waiting: String? = nil, checkOnly: Bool = false) -> DreamMatterToday {
        DreamMatterToday(id: title, title: title, summary: "", status: status, change: change, changed: changed,
                         entries: [MatterProgress(date: "2026-12-08", text: checkOnly ? "核实（04:00 看 x）：没变" : "做了一步")], stage: "", next: "", waitingOn: waiting)
    }
    var r = DailyReport(name: "2026-12-08", date: today, headline: "h")
    eq(DreamReportText.keyLines(r), ["都收尾了：没有要你动手的，也没有在跟的事。"], "什么都没有")
    r.tracking = [DreamTracking(id: "a", title: "整理下载文件夹", status: .active, last: "2026-12-06")]
    eq(DreamReportText.keyLines(r), ["没有要你动手的；在跟的 1 件今天都没动。"], "只有在跟、没动的")
    r.todo = [todo("把首页改成卡片样式"), todo("挑周末爬山的时间"), todo("回复 3 条新评论"), todo("订 12/12 的酒店", blocked: true, stopped: "你在卡片上点了「订这家」，没办成：满房了")]
    let k1 = DreamReportText.keyLines(r)
    eq(k1.first, "**要你动手**：「把首页改成卡片样式」、「挑周末爬山的时间」、「回复 3 条新评论」，还有 1 件", "点名前三件，其余报数")
    eq(k1.last, "**卡着的**：「订 12/12 的酒店」没办成：满房了", "没办成的：说原因（没写关键的话时从「为什么停了」里截）")
    eq(k1.count, 2, "没有进展那一行")
    r.today = [mt("整理照片", change: "挪好了 120 张", checkOnly: false), mt("博客首页打开慢", change: "首页 1.5 秒打开了", changed: [MatterStory.outcome]),
               mt("约朋友爬山", status: .waiting, change: "消息发出去了", waiting: "朋友回消息")]
    let k2 = DreamReportText.keyLines(r)
    eq(k2[1], "**今天最大的进展**：「博客首页打开慢」首页 1.5 秒打开了（另有 2 件也有进展）", "结果和收益变了的那件最大")
    eq(k2[2], "**卡着的**：「订 12/12 的酒店」没办成：满房了；「约朋友爬山」在等朋友回消息", "在等别人的也算卡着")
    r.today.append(mt("给博客换主题", status: .done, change: "新主题上线了"))
    check(DreamReportText.keyLines(r)[1].hasPrefix("**今天最大的进展**：「给博客换主题」办完了：新主题上线了"), "办完的那件最大（没有今天那件的结果，用关键变化）")
    // 今天做了什么里有结果、又不用你接着办的最要紧那件：说出结果和今天一共做了几件
    var wr = DailyReport(name: "2026-12-08", date: today, headline: "h")
    wr.groups = [DreamWorkGroup(matter: nil, title: "其它", items: [workItem("清理下载文件夹", result: "只剩 4 个文件夹，一眼找得到", weight: 3),
                                                                  workItem("订 12/12 的酒店", result: "没订成：满房了", todo: 1, weight: 5),
                                                                  workItem("问天气", weight: 0)])]
    eq(DreamReportText.keyLines(wr), ["**今天最大的进展**：「清理下载文件夹」只剩 4 个文件夹，一眼找得到（今天一共做了 3 件）"], "有结果的那件，要你接着办的不算进展")
    var wd = wr
    wd.today = [mt("整理下载文件夹", status: .done, change: "挪完了")]
    wd.groups[0].items[0].matter = "整理下载文件夹"
    eq(DreamReportText.keyLines(wd).first, "**今天最大的进展**：「整理下载文件夹」办完了：只剩 4 个文件夹，一眼找得到（今天一共做了 3 件）", "办完的事项：用今天那件的结果")
    // 没有事项动，但有办完的事
    var d = DailyReport(name: "2026-12-08", date: today, headline: "h")
    d.done = [DreamDone(kind: .item, title: "翻译设置页的报错", evidence: "e"), DreamDone(kind: .notTodo, title: "随口一问", evidence: "e")]
    eq(DreamReportText.keyLines(d), ["**今天最大的进展**：「翻译设置页的报错」办完了"], "只有办完的：说办完了哪件（不用接着办的不算）")
    // 这几行写全：结果、在等谁、没办成的原因多长都不截（以前截到 40 / 48 / 24 / 32 字加「…」，设置页上那个「…」点不开）
    let longResult = "把首页的图片全部压了一遍、改成按需加载，本地 1.5 秒就能打开，手机上流量省了一半，线上还没发布，周末合进主分支以后再看真实数字"
    let longWait = "朋友（周四在群里说）先问一下家里周末有没有别的安排，最晚周五中午给答复"
    let longWhy = "没办成：那家酒店 12/12 满房了，同一条街另外两家还有房，但都比预算贵一百多，要你定换哪家"
    check(longResult.count > 48 && longWait.count > 24 && longWhy.count > 32, "（构造）都超过以前的上限")
    var lr = DailyReport(name: "2026-12-08", date: today, headline: "h")
    lr.groups = [DreamWorkGroup(matter: nil, title: "其它", items: [workItem("博客首页提速", result: longResult, weight: 3)])]
    lr.todo = [todo("订 12/12 的酒店", blocked: true, point: longWhy)]
    lr.today = [mt("约朋友爬山", status: .waiting, change: "消息发出去了", waiting: longWait)]
    let lk = DreamReportText.keyLines(lr)
    eq(lk[1], "**今天最大的进展**：「博客首页提速」" + longResult, "最大的进展：结果写全")
    eq(lk[2], "**卡着的**：「订 12/12 的酒店」" + longWhy + "；「约朋友爬山」在等" + longWait, "卡着的：原因、在等谁写全")
    check(!lk.joined().contains("…"), "关键几行里没有省略号")
    var ld = lr
    ld.today = [mt("博客首页提速", status: .done, change: "挪完了")]
    ld.groups[0].items[0].matter = "博客首页提速"
    eq(DreamReportText.keyLines(ld)[1], "**今天最大的进展**：「博客首页提速」办完了：" + longResult, "办完的事项：结果写全")
    eq(MemoryDream.bestSentence(ld), "「博客首页提速」办完了：" + longResult + "。", "说给你听的那句也写全")
    check(MemoryDream.fallbackSay(lr).contains(longWhy.trimmingCharacters(in: CharacterSet(charactersIn: "。 "))) && !MemoryDream.fallbackSay(lr).contains("…"), "兜底的那几句：不截")
    check(DreamReportText.daily(lr).contains(longResult) && DreamReportText.daily(lr).contains(longWait), "文档开头也是全文")
    // 文档的开头就是这几行（标题下面、第一段之前），对话卡片上的结论也是
    let md = DreamReportText.daily(r)
    let head = md.components(separatedBy: "## ").first ?? ""
    check(head.contains("- **要你动手**：") && head.contains("- **今天最大的进展**：") && head.contains("- **卡着的**："), "文档开头")
    check(MemoryDream.prose(r).hasPrefix("有四件事等你：「把首页改成卡片样式」、「挑周末爬山的时间」，还有两件在日报里。"), "对话卡片上那几句：说成句子，点名两件、多的说还有几件")
    check(md.components(separatedBy: "\n").prefix(10).joined().contains("要你动手"), "前 10 行就知道要你动手的是哪几件")
}

section("这一轮整理：文档里两三行人话（读了几份、核实了几件、拦下的一定写出来）；完整明细进元信息") {
    var s = DreamStats(digests: 6, earlier: 2, memories: 0)
    s.looks = ["~/Projects/blog（git status）"]
    s.blocked = ["osascript -e 'tell application \"Messages\" to activate'"]
    let before = speedMatter(["2026-12-05 查出首页图片没压缩"])
    let after = speedMatter(["2026-12-05 查出首页图片没压缩", "2026-12-07 压好了"])
    let r = roundResult(before: [before], after: [after],
                        output: "{\"checks\":[{\"matter\":\"blog-speed\",\"where\":\"~/Projects/blog\",\"found\":\"有新提交\",\"ok\":true}]}", stats: s)
    eq(r.report.brief, ["读了 6 份新对话，回看了 2 份更早的；去看了 1 件事项现在的样子", "这次没查谁找过你，下次从上次看到的地方接着查", "记忆没改，事项更新 1 件",
                        "有 1 步没让它做（超出了整理该做的事）：osascript -e 'tell application \"Messages\" to activate'"], "四行（没查谁找过你的照实说）")
    let md = DreamReportText.daily(r.report)
    let run = md.components(separatedBy: "## 这一轮整理\n\n").last ?? ""
    check(run.contains("有 1 步没让它做"), "拦下的写在文档里")
    check(run.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count <= 4, "最多三四行")
    check(!md.contains("预算一晚") && !md.contains("细看了"), "明细不印在文档里")
    check(r.meta.notes.contains { $0.contains("核实了 1 件事项（预算一晚 12 件）") } && r.meta.notes.contains { $0.contains("只读地查看了 1 处") }, "明细进元信息")
    check(r.meta.notes.contains("找过你的：没查成（没交回这一节）"), "找过你的没交回：明细里记一笔")
    eq(r.meta.brief, r.report.brief, "元信息里也留着那几行")
    let quiet = roundResult(before: [before], after: [before], output: "{}", withoutAgent: true, stats: DreamStats(memories: 0))
    eq(quiet.report.brief, ["上次整理以来没有新对话，这一份只是把在跟的事列了一遍"], "没开会话的：一行")
    var out = DreamStats(digests: 1, memories: 2)
    out.outward = ["修改 ~/Documents/todo.md"]
    check(roundResult(before: [before], after: [before], output: "{}", stats: out).report.brief.last?.contains("有 1 步可能碰到了整理以外的地方：修改 ~/Documents/todo.md") == true, "可能对外的也写出来")
    var noEvidence = DreamStats(digests: 1, memories: 1)
    noEvidence.unevidenced = 2
    eq(roundResult(before: [before], after: [before], output: "{}", stats: noEvidence).report.brief.last, "有 2 条记忆还说不出是从哪次对话来的，在「记忆」右上角点「缺少证据」能看到",
       "没证据的记忆：说在这几行里（不进对话里那几句）")
}

section("对话卡片上那几句（say）：模型写的过了把关才用；没过的退回 TapKite 按事实拼的句子，原因只进运行明细") {
    // 把关：每种不用的情况
    let good = "下载文件夹断在截图那一步，你说一声我接着弄；爬山还等你挑时间。博客首页改了一半，改完就能发布。"
    eq(MemoryDream.sayProblem(good), nil, "像人说话的：用")
    let bad: [(String, String)] = [
        ("", "没写"),
        (String(repeating: "博客首页改了一半，改完就能发布。", count: 11), "太长（176 字）"),
        ("下载文件夹那件写在 ~/tapkite/daily/2026-12-08.md 里了。", "带了文件路径或命令"),
        ("跑了 cat > notes 以后就好了，你看一眼。", "带了文件路径或命令"),
        ("那件在 6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B 里，你看一眼。", "带了对话 id"),
        ("这次读了 6 份对话，你有两件事要办。", "带了内部说法（「份对话」）"),
        ("记了一条候选，下载文件夹那件还没完。", "带了内部说法（「候选」）"),
        ("C1 那件还没完，你看一眼。", "带了内部编号"),
        ("Notes are written; now updating memory files.", "有大段英文"),
        ("- 下载文件夹没整理完\n- 爬山等你挑时间", "用了列表或加粗"),
        ("**下载文件夹**没整理完，你看一眼。", "用了列表或加粗"),
        ("早上好！下载文件夹没整理完，你看一眼。", "有寒暄或总结陈词（「早上好」）"),
        ("下载文件夹没整理完。以上就是今天的情况。", "有寒暄或总结陈词（「以上就是」）"),
        ("一件。两件。三件。四件。五件。六件。", "句子太多"),
        ("推进中", "是空话"),
    ]
    for (t, why) in bad { eq(MemoryDream.sayProblem(t), why, "不用：\(why)") }
    check(MemoryDream.sayProblem("博客的 PDF 转好了，Mono 主题也切好了。") == nil, "零星的英文词（PDF、Mono）不算大段英文")
    // 交回的过了把关：照用；没过：用兜底的句子，明细里记原因
    let before = speedMatter(["2026-12-05 查出首页图片没压缩"])
    let after = speedMatter(["2026-12-05 查出首页图片没压缩", "2026-12-07 压好了"])
    let used = roundResult(before: [before], after: [after], output: "{\"say\":\"\(good)\"}")
    eq(used.report.say, good, "过了把关：记下")
    eq(MemoryDream.prose(used.report), good, "对话里就是这几句")
    let leaked = roundResult(before: [before], after: [after],
                             output: "{\"say\":\"Notes are written; now updating memory files.\",\"headline\":\"Now updating memory files, then daily.json.\"}")
    eq(leaked.report.say, nil, "英文过程话：不用")
    check(leaked.report.notes.contains { $0.hasPrefix("对话里那几句没用模型写的（有大段英文）") } && leaked.meta.notes.contains { $0.contains("有大段英文") }, "原因进运行明细（元信息里也有）")
    check(leaked.report.notes.contains { $0.hasPrefix("一句话结论没用（") }, "一句话结论也挡英文过程话")
    // 过程话哪儿都不出现：对话里那几句、文档、卡片、元信息里给人看的那一句
    let doc = DreamReportText.daily(leaked.report)
    let cardsText = DreamReportCards.daily(leaked.report).map(DreamReportCards.json).joined()
    for place in [MemoryDream.prose(leaked.report), doc, cardsText, leaked.meta.headline, leaked.meta.summary] {
        check(!place.contains("Notes are written") && !place.contains("updating memory"), "过程话没出现：\(place.prefix(30))")
    }
    // 兜底：句子，不是带小标题的条目，不念路径、不报计数
    func todo(_ t: String, point: String = "等你回话", blocked: Bool = false) -> DreamTodo {
        DreamTodo(key: "C1", conversation: UUID(), title: t, point: point, wanted: "w", progress: "p", stopped: "s", resume: "", reviewed: true, blocked: blocked)
    }
    var r = DailyReport(name: "2026-12-08", date: today, headline: "h")
    eq(MemoryDream.fallbackSay(r), "都收尾了，没有要你动手的，也没有在跟的事。", "什么都没有")
    r.tracking = [DreamTracking(id: "a", title: "整理照片", status: .active, last: "2026-12-06")]
    eq(MemoryDream.fallbackSay(r), "今天没有要你动手的，在跟的一件都没动。", "只有在跟、没动的")
    r.todo = [todo("订 12/12 的酒店", point: "满房了没订成，要你换一家或换日期")]
    eq(MemoryDream.fallbackSay(r), "有一件事等你：「订 12/12 的酒店」，满房了没订成，要你换一家或换日期。", "一件：带上那句关键的话")
    r.todo = [todo("挑周末爬山的时间"), todo("回复博客的 3 条新评论"), todo("清掉旧安装包")]
    eq(MemoryDream.fallbackSay(r), "有三件事等你：「挑周末爬山的时间」、「回复博客的 3 条新评论」和「清掉旧安装包」。", "三件：点名")
    r.todo.append(todo("给阳台的花换盆"))
    r.groups = [DreamWorkGroup(matter: nil, title: "其它", items: [workItem("清理下载文件夹", result: "只剩 4 个文件夹，一眼找得到", weight: 3)])]
    r.today = [DreamMatterToday(id: "hike", title: "约朋友周末去爬山", summary: "", status: .waiting, change: "消息发出去了", entries: [], stage: "", next: "", waitingOn: "朋友回消息")]
    r.stats.blocked = ["osascript -e 'tell application \"Messages\" to activate'"]
    let four = MemoryDream.fallbackSay(r)
    eq(four, "有四件事等你：「挑周末爬山的时间」、「回复博客的 3 条新评论」，还有两件在日报里。今天最大的进展是「清理下载文件夹」：只剩 4 个文件夹，一眼找得到。「约朋友周末去爬山」还在等朋友回消息。有一步我没让它做，超出了整理该做的事，日报末尾写了是哪一步。",
       "多了说还有几件在日报里；再说进展、在等的、拦下的")
    eq(MemoryDream.sayProblem(four), nil, "兜底的句子自己也过得了把关")
    check(!four.contains("**") && !four.contains("\n") && !four.contains("~/"), "不用小标题、不分行、不念路径")
    r.weekly = "2026-W50"
    check(MemoryDream.prose(r).hasSuffix("上周的情况我也理了一份周报。"), "带周报：多一句")
    var w2 = used.report; w2.weekly = "2026-W50"; w2.say = "博客首页改完了，上周的周报也理好了。"
    eq(MemoryDream.prose(w2), "博客首页改完了，上周的周报也理好了。", "模型自己提了周报：不重复")
    // 几件事揉成一条：照原样列，明细里记一笔
    check(MemoryDream.mergedTitle("整理照片、回复评论、清理下载文件夹等几件") && MemoryDream.mergedTitle("A、B、C 等 3 件") && !MemoryDream.mergedTitle("订 12/12 的酒店"), "认得出揉成一条的")
    var st = MemoryDream.State(); st.watermark = today.addingTimeInterval(-day)
    let c = dated(conv([user("帮我整理一下照片，顺便回评论"), ai("都弄好了。")]), 0.3)
    let mplan = MemoryDream.plan(all: [c], state: st, matters: [], now: today, budget: DreamBudget(), reports: nil)
    let merged = MemoryDream.conclude(.init(plan: mplan, name: "x", output: "{\"work\":[{\"convs\":[\"01\"],\"title\":\"整理照片、回复评论、清理下载文件夹等几件\",\"why\":\"你说顺手一起弄\",\"did\":\"都弄好了\"}]}",
                                            before: [:], after: [:], stats: DreamStats()))
    eq(merged.report.work.map(\.title), ["整理照片、回复评论、清理下载文件夹等几件"], "不硬拆：照原样列")
    check(merged.report.notes.contains { $0.contains("像是几件事写成了一条") }, "明细里记一笔")
}

section("清单一件一行、两件以上带序号；标题旁的件数和行数一致；放不下的写清先列几件、还有几件；只有一件不编号") {
    var r = sampleReport(todo: 2)
    r.done = [DreamDone(kind: .item, title: "翻译设置页的报错", evidence: "在另一份对话里翻完了"),
              DreamDone(kind: .matter, title: "整理读书清单", matter: "reading-list", evidence: "12/7 清单整理好了"),
              DreamDone(kind: .notTodo, title: "随口问的天气", evidence: "只是问问")]
    let md = DreamReportText.daily(r)
    check(md.contains("## 这一轮办完的（3 件）\n\n1. 翻译设置页的报错：在另一份对话里翻完了\n2. 事项「整理读书清单」办完了：12/7 清单整理好了\n3. 随口问的天气（判断不用接着办）：只是问问\n"),
          "三件办完的：三行，1. 2. 3.")
    eq(DreamReportText.validate(md), [], "件数和行数对得上")
    let cards = putCards(DreamReportCards.daily(r))
    let done = cards.first { $0.id == DreamCardID.done }
    eq(done?.rows.count, 3, "卡上三行")
    eq(done?.rows.map(\.icon), ["1.circle", "2.circle", "3.circle"], "左边带序号（图标的位置，行和行对齐）")
    eq(done?.note, "3 件", "标题旁的件数和行数一样")
    eq(cards.first { $0.id == DreamCardID.report }?.rows.first { $0.title.hasPrefix("这一轮办完") }?.sub, "「翻译设置页的报错」等 3 件", "日报入口：只报数和最要紧的一件")
    eq(DreamReportText.consistency(md, cards: cards), [], "文档和卡片对得上")
    // 只有一件：不编号
    var one = r; one.done = [r.done[0]]
    check(DreamReportText.daily(one).contains("## 这一轮办完的（1 件）\n\n- 翻译设置页的报错："), "一件：不编号")
    eq(putCards(DreamReportCards.daily(one)).first { $0.id == DreamCardID.done }?.rows.first?.icon, nil, "卡上也不放序号")
    // 在跟的、周报的各段同样
    var two = r; two.tracking = [r.tracking[0], DreamTracking(id: "photos", title: "备份照片", status: .paused, last: "2026-11-30")]
    let mt = DreamReportText.daily(two)
    check(mt.contains("\n1. 等朋友回消息确认周末的安排（等别人") && mt.contains("\n2. 备份照片（搁置"), "在跟的两件：1. 2.")
    eq(DreamReportLayout.items(["1. a：x", "2. b：y", "  1. 子项不算", "- c"], items: .bullets).map(\.title), ["a：x", "b：y", "c"], "认得出「1. 」和「- 」两种")
    eq(DreamReportLayout.listLine(0, of: 1, "x"), "- x", "一件")
    eq(DreamReportLayout.listLine(2, of: 3, "x"), "3. x", "三件里的第三件")
    eq(DreamReportLayout.rowNumber(0, of: 1), nil, "一件不放序号")
    // 放不下：先列几件、还有几件在日报里（数字和看到的行数对得上）
    let six = putCards(DreamReportCards.daily(sampleReport(todo: 6)))
    eq(six.filter { $0.id.hasPrefix(DreamCardID.todoPrefix) }.count, 4, "卡上摊 4 件")
    eq(six.first { $0.id == DreamCardID.report }?.rows.first?.sub, "先列 4 件，还有 2 件在日报里", "收起时的说法")
    // 今天做了什么每件带序号（连着编，和标题里的件数一样）
    let numbered = DreamReportText.daily(sampleReport(todo: 1))
    check(numbered.contains("#### 1. 挑博客的新主题") && numbered.contains("#### 2. 看博客的新评论") && numbered.contains("#### 3. 清理下载文件夹"), "今天做了什么：1. 2. 3.")
    eq(DreamReportLayout.items(DreamReportText.sections(numbered).first { $0.title == "今天做了什么" }!.body, items: .grouped).map(\.title),
       ["挑博客的新主题", "看博客的新评论", "清理下载文件夹"], "认回来的标题不带序号")
    eq(DreamReportLayout.itemTitle("2. 订 12/12 的酒店（离车站近）", items: .grouped), "订 12/12 的酒店（离车站近）", "标题里本来的括号不当成状态去掉")
}

section("记忆的改动：每处讲清改了什么、为什么、来自哪次对话；按 git 差异核对（漏的补上、多报的丢掉）；候选也一条一行") {
    let dir = tempDir("memory-lines")
    try? FileManager.default.createDirectory(at: dir.appendingPathComponent("cases"), withIntermediateDirectories: true)
    try? "---\nname: prefs-download\ndescription: 下载文件夹按类型分，截图单独放\ntype: feedback\n---\n截图单独放。\n".write(to: dir.appendingPathComponent("prefs-download.md"), atomically: true, encoding: .utf8)
    try? "---\nname: reply-style\ndescription: 回复先说结论，三五句说完\ntype: feedback\n---\n先说结论。\n".write(to: dir.appendingPathComponent("reply-style.md"), atomically: true, encoding: .utf8)
    try? "---\nname: short-replies\ndescription: 回复不超过五句\ntype: feedback\n---\n".write(to: dir.appendingPathComponent("short-replies.md"), atomically: true, encoding: .utf8)
    try? "- tidy-desk：每周五提醒整理桌面（出现 1 次）\n".write(to: dir.appendingPathComponent("LEARNING.md"), atomically: true, encoding: .utf8)
    let a = conv([user("把下载文件夹按类型整理一下，截图单独放"), ai("好。")])
    let b = conv([user("回复太长了，先说结论"), ai("好，以后先说结论。")])
    let gone = UUID()
    try? "对话 \(b.id.uuidString)：用户说「回复太长了，先说结论」\n对话 \(gone.uuidString)：之前也说过一次\n".write(to: dir.appendingPathComponent("cases/2026-12-08-reply-style.md"), atomically: true, encoding: .utf8)
    let files: [(status: String, path: String)] = [("A", "prefs-download.md"), ("M", "reply-style.md"), ("A", "cases/2026-12-08-reply-style.md"), ("A", "short-replies.md"),
                                                   ("M", "MEMORY.md"), ("M", "LEARNING.md"), ("A", "LEARNING.md#tidy-desk"), ("D", "LEARNING.md#short-replies")]
    let given = [DreamMemoryLine(file: "prefs-download.md", change: "新记", what: "整理下载文件夹时截图单独放", why: "12/7 你说「截图也单独放一个文件夹」"),
                 DreamMemoryLine(file: "short-replies.md", change: "升级", what: "回复不超过五句", why: "根据对话更新"),
                 DreamMemoryLine(file: "ghost.md", change: "新记", what: "没这回事", why: "x")]
    var notes: [String] = []
    let lines = MemoryDream.memoryLines(given, convs: [["01"], [], []], files: files, fresh: [a, b], record: { [a.id: a, b.id: b][$0] },
                                        exists: { $0 != b.id }, dir: dir, notes: &notes)
    eq(lines.map(\.file), ["prefs-download.md", "reply-style.md", "short-replies.md", "tidy-desk"], "差异里每处一条：三个记忆文件、一条新候选（升上去的那条候选合进记忆那条）")
    eq(lines.map(\.change), ["新记", "更新", "从候选升上来", "进了候选"], "改了什么：按差异定（升上来的认得出）")
    eq(lines[0].title, "下载文件夹按类型分，截图单独放", "标题取记忆文件的 description")
    eq(lines[0].conversations.map(\.id), [a.id], "来自哪次：模型给的摘录编号 → 那份对话")
    eq(lines[0].why, "12/7 你说「截图也单独放一个文件夹」", "为什么：照模型写的")
    eq(lines[1].why, "你说「回复太长了，先说结论」", "模型漏了：为什么从证据文件里取你的原话")
    eq(lines[1].conversations.map(\.id), [b.id], "来自哪次：证据文件里的对话 id")
    eq(lines[1].conversations.first?.exists, false, "那份记录现在不在了：如实记")
    eq(lines[1].goneConversations, 1, "证据里另一份对话的记录已经找不到了")
    eq(lines[1].evidence, "cases/2026-12-08-reply-style.md", "证据文件")
    eq(lines[2].why, "", "写成空话（「根据对话更新」）又没有证据：没有说明原因")
    eq(lines[3].candidate, true, "候选")
    eq(lines[3].what, "每周五提醒整理桌面（出现 1 次）", "候选：变了什么取 LEARNING 里那一句")
    check(notes.contains("记忆的改动：交回了「ghost.md」的一条，这一轮的改动里没有它，没用上"), "多报的丢掉、记一笔")
    check(notes.contains { $0.hasPrefix("记忆的改动：reply-style.md 整理时没交代，按改动和证据文件补了一条") }, "漏报的补上、记一笔")
    check(notes.contains { $0.hasPrefix("记忆的改动：short-replies.md 没写为什么（写成了空话）") }, "空话记一笔")
    check(notes.contains { $0.hasPrefix("记忆的改动：候选「tidy-desk」整理时没交代") }, "候选漏报也补")
    eq(MemoryDream.candidateFiles(learningDiff: "+++ b/LEARNING.md\n@@ -1 +1,2 @@\n-- old-one：旧的\n+- tidy-desk：每周五提醒\n+- old-one：改过的\n-- gone：去掉的\n").map(\.path),
       ["LEARNING.md#tidy-desk", "LEARNING.md#old-one", "LEARNING.md#gone"], "LEARNING 的差异按条拆")
    eq(MemoryDream.candidateFiles(learningDiff: "+- tidy-desk：x\n-- old-one：y\n+- old-one：z\n").map(\.status), ["A", "M"], "新进来的 / 改了的")
    // 文档：每条写全三样，对话是链接，证据给文件名
    var r = sampleReport(todo: 1)
    r.memory = lines
    let md = DreamReportText.daily(r)
    check(md.contains("1. 新记「下载文件夹按类型分，截图单独放」（prefs-download.md）：整理下载文件夹时截图单独放。为什么：12/7 你说「截图也单独放一个文件夹」。来自："
                      + MemoryDream.convRef(a, exists: true).label + "[看那次对话](tapkite://conversation/\(a.id.uuidString))"), "新记的那条：三样 + 可点的对话")
    check(md.contains("2. 更新「回复先说结论，三五句说完」（reply-style.md）。为什么：你说「回复太长了，先说结论」。来自：") && md.contains("（那次对话的记录已经不在了）；另有 1 次对话的记录已经不在了（证据：cases/2026-12-08-reply-style.md）"),
          "补的那条：原话、记录不在了如实说、证据文件")
    check(md.contains("3. 从候选升上来「回复不超过五句」（short-replies.md）：回复不超过五句。为什么：没有说明原因。"), "没有原因的照实写")
    check(md.contains("4. 进了候选「tidy-desk」：每周五提醒整理桌面（出现 1 次）。为什么：没有说明原因。"), "候选一条一行（动词里说了是候选，不再加括号）")
    // 卡片：一条一行带序号；看那次对话（记录在才有）、看这条记忆、撤销
    let card = putCards(DreamReportCards.daily(r)).first { $0.id == DreamCardID.memory }
    eq(card?.rows.count, 4, "四条都列出来（不只报个数）")
    eq(card?.note, "4 条", "标题旁的条数和行数一样")
    eq(card?.rows.map(\.icon), ["1.circle", "2.circle", "3.circle", "4.circle"], "左边带序号")
    eq(card?.rows[0].actions.map(\.title), ["看那次对话", "看这条记忆", "撤销"], "三个动作")
    eq(card?.rows[0].actions[0].url, AICardProtocol.conversationLink(a.id), "看那次对话：依据的那份")
    eq(card?.rows[0].actions[1].url, "tapkite://memory/prefs-download.md", "看这条记忆：记忆页里选中它")
    eq(card?.rows[1].actions.map(\.title), ["看这条记忆", "撤销"], "依据的记录不在了：不放看那次对话")
    check(card?.rows[1].sub?.hasSuffix("那次对话的记录已经不在了") == true, "小字里如实写")
    eq(card?.rows[0].sub, "新记：整理下载文件夹时截图单独放 · 12/7 你说「截图也单独放一个文件夹」", "小字：改了什么 · 为什么")
    eq(card?.rows[3].title, "tidy-desk（候选）", "候选标明")
    eq(card?.rows[3].actions[0].url, "tapkite://memory/cand%3Atidy-desk", "候选的键")
    var many = r; many.memory = Array(repeating: lines[0], count: 7)
    eq(putCards(DreamReportCards.daily(many)).first { $0.id == DreamCardID.memory }?.note, "先列 5 条，还有 2 条在日报里", "放不下的写清")
    // 交给来源账本的依据：账本的键 → 那几次对话（记录不在了的也给，记忆页上如实说）；没有依据的不给
    let basis = MemoryDream.ledgerBasis(lines)
    eq(basis.keys.sorted(), ["mem:prefs-download.md", "mem:reply-style.md"], "有依据的那几条（账本的键）")
    eq(basis["mem:prefs-download.md"]?.first?.conversation, a.id, "依据的那次对话")
    eq(basis["mem:prefs-download.md"]?.first?.at, a.started, "那次对话开始的时刻")
    eq(MemoryDream.ledgerBasis([DreamMemoryLine(file: "tidy-desk", change: "进了候选", what: "", why: "", conversations: [MemoryDream.convRef(a, exists: true)], candidate: true)]).keys.sorted(),
       ["cand:tidy-desk"], "候选的键")
    // 地址
    eq(AICardProtocol.memoryKey(fromLink: "tapkite://memory/prefs-download.md"), "prefs-download.md", "记忆文件")
    eq(AICardProtocol.memoryKey(fromLink: AICardProtocol.memoryLink("cand:tidy-desk")), "cand:tidy-desk", "候选（编码来回）")
    eq(AICardProtocol.memoryKey(fromLink: "tapkite://memory/..%2Fx.md"), nil, "不认路径")
    eq(AICardProtocol.memoryKey(fromLink: AICardProtocol.matterLink("blog-theme")), nil, "和看这件互不认错")
}

section("周报：每件事项这一周的四样（由日报元信息里每件工作汇成）、零散的事一组、对话列最主要的几次；以前的日报那几天少讲不报错") {
    var comps = DateComponents(); comps.year = 2026; comps.month = 12; comps.day = 7
    let start = Calendar.current.date(from: comps)!, end = start.addingTimeInterval(7 * day)
    var m = speedMatter(["2026-12-07 压缩图片", "2026-12-09 上线"], outcome: "线上 1.2 秒打开，流量省一半")
    m.status = .done
    var n = Matter(id: "photo-sort", title: "整理照片"); n.status = .active; n.created = "2026-12-08"; n.problem = "照片乱"; n.outcome = "还没有结果"
    n.progress = [MatterProgress(date: "2026-12-08", text: "建了几个相册")]
    let a1 = UUID(), a2 = UUID(), a3 = UUID(), a4 = UUID(), gone = UUID(), o1 = UUID()
    var d1 = ReportMeta(kind: .daily, name: "2026-12-07", date: start.addingTimeInterval(4 * 3600), conversation: nil, session: nil, headline: "h1", summary: "s", stats: DreamStats(), notes: [])
    d1.matters = [ReportMatterLine(id: "blog-speed", title: "博客首页打开慢", change: "图片压好了", outcomeBefore: "还没有结果，刚查出原因", outcome: "本地 1.5 秒打开", changed: [MatterStory.outcome])]
    d1.work = [workItem("压缩首页图片", matter: "blog-speed", why: "首页打开要 8 秒，读者等不及", did: "把首页 20 张图压到原来的三分之一",
                        choice: "按你说的直接做了", result: "本地 1.5 秒打开", convs: [ref(a1, 7, 20, "首页太慢了"), ref(gone, 7, 21, "再看看图片")], weight: 5),
               workItem("清理下载文件夹", why: "下载文件夹堆了 200 多个文件", did: "按类型分进 4 个文件夹", result: "只剩 4 个文件夹", convs: [ref(o1, 7, 22, "下载文件夹太乱")], weight: 3)]
    var d2 = d1; d2.name = "2026-12-09"; d2.date = start.addingTimeInterval(2 * day + 4 * 3600)
    d2.matters = [ReportMatterLine(id: "blog-speed", title: "博客首页打开慢", change: "上线了，线上 1.2 秒", outcomeBefore: "本地 1.5 秒打开", outcome: "线上 1.2 秒打开，流量省一半", changed: [MatterStory.outcome])]
    d2.work = [workItem("改成按需加载", matter: "blog-speed", why: "图片压了，首屏还是要等下面的图", did: "图片改成滚到了才加载，发布上线",
                        choice: "没换图床：按需加载就够，不多一处要维护的", result: "线上 1.2 秒打开", convs: [ref(a2, 8, 20, "首屏还是慢")], weight: 4),
               workItem("看上线后的速度", matter: "blog-speed", why: "上线了，想确认线上也快", did: "测了三次线上首页", result: "都在 1.2 秒左右", convs: [ref(a3, 8, 22, "线上快了吗")], weight: 1),
               workItem("查流量", matter: "blog-speed", why: "想知道省了多少流量", did: "比了上线前后一天的流量", convs: [ref(a4, 8, 23, "流量省了多少")], weight: 0),
               workItem("清理下载文件夹", why: "x", did: "y", convs: [ref(o1, 7, 22, "下载文件夹太乱")], weight: 3)]
    let w = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [m, n], dailies: [d2, d1], open: [], exists: { $0 != gone })
    eq(w.matters.map(\.id), ["photo-sort", "blog-speed"], "这一周有进度的两件（进行中在前）")
    let speed = w.matters.first { $0.id == "blog-speed" }!
    eq(speed.why, "首页打开要 8 秒，读者等不及", "因为什么：这一周第一件工作的起因")
    eq(speed.didList, ["压缩首页图片", "改成按需加载", "看上线后的速度", "查流量"], "做了什么：每件工作的标题，一件一行")
    eq(speed.choice, "没换图床：按需加载就够，不多一处要维护的", "取舍：不是「照你说的做」的那几句")
    eq(speed.outcomeFrom, "还没有结果，刚查出原因", "周初：这一周第一份日报里整理前的样子")
    eq(DreamReportText.weeklyOutcome(speed), "周初「还没有结果，刚查出原因」→ 现在「线上 1.2 秒打开，流量省一半」", "结果和收益：从哪到哪")
    eq(speed.conversations.count, 3, "对话列最主要的 3 次")
    eq(speed.moreConversations, 2, "还有 2 次")
    check(speed.conversations.contains { $0.id == a1 } && speed.conversations.contains { $0.id == a2 } && !speed.conversations.contains { $0.id == a4 }, "按要紧的挑，列出来的按时间排")
    check(speed.conversations.first { $0.id == gone }?.exists == false || !speed.conversations.contains { $0.id == gone }, "记录在不在按现在的")
    eq(w.other.map(\.title), ["清理下载文件夹"], "零散的事：没归到事项的，同一件只列一次")
    let photo = w.matters.first { $0.id == "photo-sort" }!
    check(photo.newThisWeek && DreamReportText.weeklyOutcome(photo).hasPrefix("这一周才记下这件"), "这一周才记下的")
    eq(photo.didList, ["建了几个相册"], "没有工作归到它：做了什么用这一周的进度")
    let md = DreamReportText.weekly(w)
    eq(DreamReportText.validate(md, kind: .weekly), [], "周报自检通过")
    for k in ["- **结果变化最大的**：「博客首页打开慢」周初「还没有结果，刚查出原因」→ 现在「线上 1.2 秒打开，流量省一半」",
              "### 2. 博客首页打开慢（办完了）\n- 因为什么：首页打开要 8 秒，读者等不及\n- 做了什么：\n  1. 压缩首页图片\n  2. 改成按需加载\n  3. 看上线后的速度\n  4. 查流量\n- 为什么这么做：没换图床",
              "### 1. 整理照片（进行中）\n- 因为什么：照片乱\n- 做了什么：建了几个相册\n",
              "- 结果和收益：周初「", "；还有 2 次 （matters/blog-speed.md · [接着聊这件](tapkite://matter-chat/blog-speed)）",
              "## 零散的事（1 件）\n\n- 清理下载文件夹：只剩 4 个文件夹（12-07 22:00「下载文件夹太乱」[接着聊](tapkite://conversation/\(o1.uuidString))）"] {
        check(md.contains(k), "周报里有「\(k)」")
    }
    check(!md.contains("这一周的变化："), "不再列七天的流水")
    let card = DreamWeekly.cards(w).first!
    let rows = card["rows"] as? [[String: Any]] ?? []
    let first = rows.first { ($0["title"] as? String) == "博客首页打开慢" }
    check((first?["sub"] as? String)?.hasPrefix("做了：「压缩首页图片」等 4 件 · 结果：") == true, "卡上每件一行：做了什么只报一件和件数、结果")
    eq(rows.prefix(2).map { $0["icon"] as? String }, ["1.circle", "2.circle"], "事项那几行左边带序号")
    eq(((first?["actions"] as? [[String: Any]])?.first?["url"] as? String), "tapkite://matter-chat/blog-speed", "每件带「接着聊这件」")
    check(rows.contains { ($0["title"] as? String) == "零散的事 1 件" }, "零散的事一行")
    // 哪一周按对话开始的那天算：周一凌晨那份日报里周日的事归上一周；出周报这一轮自己的日报里周日的事归这一周
    var early = d1
    early.work = [workItem("上周日的事", convs: [ref(UUID(), 6, 20, "上周日")]),
                  workItem("跨天的事", convs: [DreamConvRef(id: UUID(), started: when(6, 23), opening: "跨天", updated: when(7, 9))])]
    let edge = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [], dailies: [early], open: [],
                                 extra: [workItem("周日的事", convs: [ref(UUID(), 13, 15, "周日")]), workItem("周一的事", convs: [ref(UUID(), 14, 1, "周一")])])
    eq(edge.other.map(\.title), ["跨天的事", "周日的事"], "按事情做的那天（对话最后有动静的时间）归周")
    // 以前的日报（元信息里没有 work、也没有 matters）：做了什么用进度、结果只写现在的、没有对话那一行的入口
    let old = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [m], dailies: [], open: [])
    eq(DreamReportText.weeklyOutcome(old.matters[0]), "线上 1.2 秒打开，流量省一半", "不知道周初的：只写现在")
    eq(old.matters[0].didList, ["压缩图片", "上线"], "做了什么退回用进度")
    eq(old.matters[0].why, "首页打开要 8 秒，读者等不及", "因为什么退回用事项的「遇到的问题」")
    eq(DreamReportText.validate(DreamReportText.weekly(old), kind: .weekly), [], "以前的日报汇成的周报也通过自检")
    // 版本 2 的日报（有 matters、没有 work）：做了什么用那几天的关键变化
    var v2 = d1; v2.work = nil
    var v2b = d2; v2b.work = nil
    let mid = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [m], dailies: [v2, v2b], open: [])
    eq(mid.matters[0].didList, ["图片压好了", "上线了，线上 1.2 秒"], "做了什么用日报里的那句")
    eq(mid.matters[0].conversations, [], "没有对话入口，不报错")
    // 版本 1、2 的元信息读得回来（没有 work 字段）
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    var raw = (try? JSONSerialization.jsonObject(with: enc.encode(v2))) as? [String: Any] ?? [:]
    raw.removeValue(forKey: "work"); raw["version"] = 2
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    check((try? dec.decode(ReportMeta.self, from: JSONSerialization.data(withJSONObject: raw)))?.work == nil, "版本 2 的元信息照样读")
}

// MARK: - 9. 日报文档、卡片、对得上

/// 今天做了什么的一件（测试用）
func workItem(_ title: String, matter: String? = nil, matterTitle: String? = nil, why: String = "因为要用", did: String = "做好了", choice: String? = nil,
              result: String? = nil, convs: [DreamConvRef] = [], todo: Int? = nil, weight: Int = 0, top: Bool = false) -> DreamWork {
    DreamWork(title: title, matter: matter, matterTitle: matterTitle, why: why, did: did, choice: choice, result: result, conversations: convs,
              todo: todo, weight: weight, top: top)
}

/// 一次对话的入口（测试用）：12 月某天某时开始
func ref(_ id: UUID = UUID(), _ d: Int, _ h: Int, _ opening: String, exists: Bool = true) -> DreamConvRef {
    DreamConvRef(id: id, started: when(d, h), opening: opening, exists: exists)
}

/// 一份日报（测试用）：n 件要你接着办的（第 1 件接着办、第 2 件去拍板、其余接着聊），今天做了 3 件（一组事项两件、其它一件），
/// 最要紧的两件上卡；办完的、在跟的各一件
let themeConv = UUID(), commentConv = UUID()
func sampleReport(todo n: Int, cardLimit: Int = 4) -> DailyReport {
    var r = DailyReport(name: "2026-12-08", date: today, headline: "最要紧的是整理下载文件夹")
    r.cardLimit = cardLimit
    r.todo = (0..<n).map { i in
        let id = UUID()
        return DreamTodo(key: "C\(i + 1)", conversation: id, title: "第 \(i + 1) 件事", point: "做到一半停了，要你接着说一句", wanted: "12-06 21:30 你说：「做第 \(i + 1) 件」",
                         progress: "做了一半", stopped: i == 0 ? "应用退出了" : "等你回话", resume: i == 0 ? "先把截图挪进「截图」文件夹" : "", reviewed: i < 2,
                         action: i == 0 ? .resume : i == 1 ? .decide : .chat, ref: DreamConvRef(id: id, started: when(6, 21, 30), opening: "做第 \(i + 1) 件"))
    }
    r.today = [DreamMatterToday(id: "blog-theme", title: "给博客换主题", summary: "换成更简洁的主题", status: .active, change: "选定了第二套主题",
                                problem: "旧主题字小、手机上排版错位", goal: "换成简洁的主题，手机上排版正常", approach: "先挑主题，再改首页模板",
                                outcome: "还没有结果，主题刚选好", changed: [MatterStory.approach],
                                entries: [MatterProgress(date: "2026-12-07", text: "选了第二套主题")], stage: "挑好了主题", next: "改首页模板")]
    let theme = workItem("挑博客的新主题", matter: "blog-theme", matterTitle: "给博客换主题", why: "旧主题字小、手机上排版错位", did: "挑了三套，切到了第二套",
                         choice: "推荐第二套：字号大、手机上排版好", result: "本地预览正常，字号变大", convs: [ref(themeConv, 7, 20, "给博客换个主题")], weight: 5, top: true)
    let comment = workItem("看博客的新评论", matter: "blog-theme", matterTitle: "给博客换主题", why: "想知道读者这周说了什么", did: "找出 3 条新评论",
                           convs: [ref(commentConv, 7, 22, "看看博客评论", exists: false)], weight: 1)
    let downloads = workItem("清理下载文件夹", why: "下载文件夹堆了 200 多个文件，找东西要翻半天", did: "按类型建了 4 个文件夹，把文件分进去",
                             choice: "没直接删：先挪进文件夹，你看过再删", result: "只剩 4 个文件夹，一眼找得到",
                             convs: r.todo.first.map { [ref($0.conversation, 7, 21, "下载文件夹太乱")] } ?? [], todo: r.todo.isEmpty ? nil : 1, weight: 7, top: true)
    r.groups = [DreamWorkGroup(matter: "blog-theme", title: "给博客换主题", status: .active, stage: "挑好了主题", next: "改首页模板", items: [theme, comment]),
                DreamWorkGroup(matter: nil, title: DreamReportLayout.otherGroup, items: [downloads])]
    r.done = [DreamDone(kind: .item, title: "翻译设置页的报错", evidence: "在另一份对话里翻完了")]
    r.tracking = [DreamTracking(id: "weekend-plan", title: "等朋友回消息确认周末的安排", status: .waiting, last: "2026-12-04", waitingOn: "朋友回消息",
                                outcome: "消息发出去了，还没回")]
    r.brief = ["读了 3 份新对话；去看了 1 件事项现在的样子", "记忆没改，事项更新 1 件", "没有对外做任何动作"]
    r.notes = ["读了 3 份新对话"]
    return r
}

/// 一组卡片原文 → 卡片
func putCards(_ cards: [[String: Any]]) -> [AICard] {
    AICardProtocol.split(cards.map(DreamReportCards.block).joined(separator: "\n\n")).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
}

section("日报文档：段落齐、件数对得上；要你接着办的每件四样 + 按钮那一行；今天做了什么按事项分组、每件四样 + 对话入口；缺了能查出来") {
    let r = sampleReport(todo: 6)
    let md = DreamReportText.daily(r)
    eq(DreamReportText.validate(md), [], "TapKite 写的日报自检通过")
    let first = r.todo[0].conversation.uuidString
    for k in ["# 日报 · ", "## 今天做了什么（3 件）", "## 要你接着办的（6 件）", "## 这一轮办完的（1 件）", "## 在跟但今天没动的（1 件）",
              "## 记忆的改动", "## 这一轮整理", "- 你当时要的：12-06 21:30 你说：「做第 1 件」",
              "### 1. 第 1 件事\n做到一半停了，要你接着说一句\n- 你当时要的",
              "- 点「接着办」：助手回到原来那份对话自己接着做，右上角会出现它的圆点：先把截图挪进「截图」文件夹\n",
              "- 点「去拍板」：打开那份对话，那张卡就在眼前，你定了它接着做\n", "- 点「接着聊」：打开那份对话，你说一句它就接着\n",
              "- 对话：12-06 21:30「做第 1 件」[打开对话](tapkite://conversation/\(first))\n",
              "### 给博客换主题（事项 · 进行中）\n现在：挑好了主题；下一步：改首页模板（matters/blog-theme.md · [接着聊这件](tapkite://matter-chat/blog-theme)）\n\n#### 1. 挑博客的新主题\n",
              "#### 1. 挑博客的新主题\n- 因为什么：旧主题字小、手机上排版错位\n- 做了什么：挑了三套，切到了第二套\n- 为什么这么做：推荐第二套：字号大、手机上排版好\n- 结果和收益：本地预览正常，字号变大\n- 对话：12-07 20:00「给博客换个主题」[接着聊](tapkite://conversation/\(themeConv.uuidString))\n",
              "#### 2. 看博客的新评论\n- 因为什么：想知道读者这周说了什么\n- 做了什么：找出 3 条新评论\n- 对话：12-07 22:00「看看博客评论」（那次对话的记录已经不在了）\n",
              "### 其它\n\n#### 3. 清理下载文件夹\n",
              "- 对话：12-07 21:00「下载文件夹太乱」[接着聊](tapkite://conversation/\(first)) · 还没完，见「要你接着办的」第 1 件\n",
              "- 等朋友回消息确认周末的安排（等别人 · 上次进展 12/4）：结果和收益：消息发出去了，还没回。在等：朋友回消息。（matters/weekend-plan.md）",
              "## 这一轮整理\n\n- 读了 3 份新对话"] {
        check(md.contains(k), "文档里有「\(k)」")
    }
    check(!md.contains("tapkite://conversation/\(commentConv.uuidString)"), "记录不在了的：不写链接")
    check(!md.contains("遇到的问题") && !md.contains("今天的记录"), "事项整体的四段不在日报里重复")
    check(!md.contains("详见卡片"), "文档自足，不说「详见卡片」")
    check(!md.contains("TapKite 按对话记录列的") && !md.contains("说明："), "不再有「按记录列的」那句和「说明」")
    // 看得见的字里没有对话 id（只在链接地址里）
    let visible = md.replacingOccurrences(of: #"\]\(tapkite://[^)]*\)"#, with: "]", options: .regularExpression)
    check(visible.range(of: #"[0-9A-F]{8}-[0-9A-F]{4}-"#, options: .regularExpression) == nil, "看得见的字里不摆对话 id")
    // 段落的先后：要你做什么 → 今天做了什么 → 办完的、没动的、记忆、这一轮整理
    let order = DreamReportText.dailySections.map { md.range(of: "## " + $0)?.lowerBound }
    check(!order.contains(where: { $0 == nil }) && zip(order, order.dropFirst()).allSatisfy { $0.0! < $0.1! }, "段落按先后")
    eq(DreamReportText.dailySections, ["要你接着办的", "今天做了什么", "这一轮办完的", "在跟但今天没动的", "记忆的改动", "这一轮整理"], "段落名")
    // 组里每件按四样的固定先后
    if let a = md.range(of: "- 因为什么：旧主题"), let b = md.range(of: "- 结果和收益：本地预览") { check(a.lowerBound < b.lowerBound, "四样按先后") }
    eq(DreamReportText.validate(md.replacingOccurrences(of: "## 这一轮办完的（1 件）", with: "## 办完了")), ["缺「这一轮办完的」一段"], "缺段落")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "## 要你接着办的（6 件）", with: "## 要你接着办的（5 件）")), ["「要你接着办的」写着 5 件，列了 6 件"], "件数对不上")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "## 今天做了什么（3 件）", with: "## 今天做了什么（4 件）")), ["「今天做了什么」写着 4 件，列了 3 件"], "今天做的件数对不上")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "- 为什么停了：应用退出了\n", with: "")), ["「1. 第 1 件事」没写「为什么停了」"], "少了四样里的一样")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "- 点「去拍板」：打开那份对话，那张卡就在眼前，你定了它接着做\n", with: "")), ["「2. 第 2 件事」没写点了按钮会怎样"], "少了按钮那一行")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "- 因为什么：旧主题字小、手机上排版错位\n", with: "")), ["「1. 挑博客的新主题」没写「因为什么」"], "今天做的一件少了因为什么")
    eq(DreamReportText.validate(md.replacingOccurrences(of: "- 对话：12-07 22:00「看看博客评论」（那次对话的记录已经不在了）\n", with: "")), ["「2. 看博客的新评论」没写「对话」"], "少了对话入口")
    // 什么都没做的一天
    var quiet = sampleReport(todo: 0); quiet.groups = []; quiet.today = []
    let mq = DreamReportText.daily(quiet)
    check(mq.contains("## 今天做了什么（0 件）\n\n今天没有新的对话。"), "没有新对话：一句话")
    eq(DreamReportText.validate(mq), [], "空的也通过自检")
    // 页面和文档认的是同一套：按组分的那段能拆出每件
    let groups = DreamReportLayout.groups(DreamReportText.sections(md).first { $0.title == "今天做了什么" }?.body ?? [])
    eq(groups.map(\.title), ["给博客换主题", "其它"], "拆得出组")
}

section("空话识别、四样的兜底不编") {
    for vague in ["推进中", "按需求完成", "已经完成。", "持续跟进", "见对话", "无特别取舍", "  进展顺利  "] { check(DreamWorkStory.isVague(vague), "「\(vague)」是空话") }
    for real in ["没直接删：先挪进文件夹，你看过再删", "只剩 4 个文件夹，一眼找得到", "按你说的直接做了"] { check(!DreamWorkStory.isVague(real), "「\(real)」不是空话") }
    eq(DreamWorkStory.labels, ["因为什么", "做了什么", "为什么这么做", "结果和收益"], "四样的名字和先后")
    let w = workItem("x", why: "a", did: "b")
    eq(w.storyLines.map(\.label), ["因为什么", "做了什么"], "没写的两样不列")
    // 交回的各种写法：数组 / 字符串 / 数字都认，别名也认
    let o = MemoryDream.DreamOutput.parse("{\"work\":[{\"convs\":[\"01\",\"02.md\"],\"matter\":\"blog-theme\",\"title\":\"t\",\"why\":\"w\",\"did\":\"d\",\"choice\":\"c\",\"result\":\"r\"},{\"conv\":\"03\",\"title\":\"u\",\"why\":\"w2\",\"did\":\"d2\"},{\"convs\":4,\"title\":\"v\"}]}")
    eq(o.work.count, 3, "三件都读到")
    eq(o.work.first?.convs, ["01", "02.md"], "数组")
    eq(o.work.first?.matter, "blog-theme", "事项")
    eq(o.work.first?.choice, "c", "取舍")
    eq(o.work.dropFirst().first?.convs, ["03"], "单个字符串")
    eq(o.work.last?.convs, ["4"], "数字")
    eq(MemoryDream.digestIndex("02.md", count: 3), 1, "02.md → 第 2 份")
    eq(MemoryDream.digestIndex("earlier/01.md", count: 3), nil, "earlier 的不算")
    eq(MemoryDream.digestIndex("09", count: 3), nil, "超出的不算")
    // 兜底：模型漏写、写空话、没归进哪件的新对话
    let a = conv([user("把下载文件夹按类型整理一下", 0), ai("分好了，只剩 4 个文件夹。", [], 3), user("截图也单独放", 4), ai("截图也放好了。", [], 6)])
    let b = conv([user("这段介绍读起来怎么样", 10), ai("挺清楚的。", [], 11)])
    let c = conv([user("订 12/12 的酒店", 20), ai("找到一家，确认一下我就订。", [hotel], 21)])
    var notes: [String] = []
    let given = [MemoryDream.DreamOutput.Work(convs: ["01"], matter: nil, title: "整理下载文件夹", why: "推进中", did: nil, choice: "按需完成", result: "只剩 4 个文件夹"),
                 MemoryDream.DreamOutput.Work(convs: ["07"], matter: nil, title: "对不上的", why: "x", did: "y", choice: nil, result: nil)]
    let todo = [DreamTodo(key: "C1", conversation: c.id, title: "订酒店", wanted: "w", progress: "p", stopped: "s", resume: "", reviewed: true)]
    let items = MemoryDream.workItems(given, fresh: [a, b, c], todo: todo, after: [:], exists: { $0 != b.id }, limit: 2, matterOf: { _, _ in nil }, notes: &notes)
    eq(items.map(\.title), ["整理下载文件夹", "这段介绍读起来怎么样", "订 12/12 的酒店"], "交回的一件 + 没归进哪件的两份各补一件")
    let dl = items[0]
    check(dl.why.contains("你说：「把下载文件夹按类型整理一下」"), "因为什么写成空话：用你的第一句话：\(dl.why)")
    eq(dl.did, "助手最后说：「截图也放好了。」", "做了什么没写：用对话最后的结论")
    eq(dl.choice, nil, "取舍写成空话：不显示")
    eq(dl.result, "只剩 4 个文件夹", "结果照写的")
    check(notes.contains { $0.contains("「整理下载文件夹」：没写或写成空话的有 因为什么、做了什么、为什么这么做") }, "明细里记下哪几样没写")
    check(notes.contains { $0.contains("「对不上的」没对上是哪份对话") }, "对不上编号的不用")
    check(notes.contains { $0.contains("2 份新对话没归进哪件") }, "没归进哪件的：明细里说")
    eq(items[1].conversations.first?.exists, false, "记录不在了：入口上记下")
    eq(items[2].todo, 1, "对上要你接着办的第 1 件")
    check(items[2].weight >= 4, "和要你接着办的有关：最要紧")
    eq(Set(items.filter(\.top).map(\.title)), ["订 12/12 的酒店", "整理下载文件夹"], "默认摊开最要紧的 2 件")
    eq(items[0].storyLines.count, 3, "没写的取舍不占一行")
    // 分组：有要你接着办的那组在前，其它最后；组内按时间
    let m1 = DreamMatterToday(id: "a", title: "A", summary: "", status: .active, entries: [], stage: "s", next: "n")
    var m2 = DreamMatterToday(id: "b", title: "B", summary: "", status: .active, entries: [MatterProgress(date: "2026-12-08", text: "记了一条")], stage: "", next: "")
    m2.change = "记了一条"
    let ws = [workItem("a1", matter: "a", weight: 1), workItem("x", weight: 3), workItem("b?", matter: "z", matterTitle: "Z", todo: 1, weight: 4)]
    let g = MemoryDream.workGroups(ws, today: [m1, m2])
    eq(g.map(\.title), ["Z", "A", "B", "其它"], "有要你接着办的在前、再按要紧、其它最后")
    eq(g.first { $0.title == "B" }?.note, "记了一条", "今天有进度但没有对话归到它：组头下面一句")
}

section("卡片：要你接着办的每件一张（按钮按三种分）；今天做了什么最要紧的几件各一张（四样 + 接着聊）；「还有 N 件」= 文档里没上卡的；和文档对得上") {
    let r = sampleReport(todo: 6)
    let md = DreamReportText.daily(r)
    let cards = putCards(DreamReportCards.daily(r))
    let todos = cards.filter { $0.id.hasPrefix("dream-todo-") }
    eq(todos.count, 4, "卡上摊 4 件")
    eq(todos.first?.kv.map(\.key), ["关键", "你当时要的", "做到哪一步", "为什么停了", "点「接着办」"], "先一句关键的话，再四样")
    eq(todos.first?.kv.last?.value, "助手回到原来那份对话自己接着做，右上角会出现它的圆点：先把截图挪进「截图」文件夹", "按钮那一行和文档一样")
    eq(todos.first?.note, nil, "卡上不写「按记录列的」「照上次写的」")
    // 三种按钮：接着办（后台接着做）+ 不起眼的打开对话；去拍板 / 接着聊（打开那份对话）
    eq(todos[0].actions.map(\.title), ["接着办", "打开对话", "不用了"], "接着办：三个按钮")
    eq(todos[0].actions.map(\.url), [AICardProtocol.resumeLink(r.todo[0].conversation), AICardProtocol.conversationLink(r.todo[0].conversation),
                                     AICardProtocol.dismissLink(r.todo[0].conversation)], "接着办走 tapkite://resume/，打开对话走 tapkite://conversation/")
    eq(todos[1].actions.map(\.title), ["去拍板", "不用了"], "去拍板")
    eq(todos[1].actions.first?.url, AICardProtocol.conversationLink(r.todo[1].conversation), "去拍板打开那份对话")
    eq(todos[2].actions.map(\.title), ["接着聊", "不用了"], "接着聊")
    eq(todos[0].actions.last?.done, "已不再提醒", "不用了点完显示什么（卡片外壳用）")
    check(todos.allSatisfy { !$0.isDecision }, "不进「要你拍板」")
    // 记录不在了：没有接着办 / 打开的按钮，「不用了」当主按钮（不被补「确认」），卡上说一句
    var goneTodo = r.todo[0]; goneTodo.ref?.exists = false
    var rg = r; rg.todo[0] = goneTodo
    let gc = putCards(DreamReportCards.daily(rg)).first { $0.id == DreamCardID.todo(goneTodo.conversation) }
    eq(gc?.actions.map(\.title), ["不用了"], "记录不在了：只留不用了")
    eq(gc?.kv.last.map { [$0.key, $0.value] }, ["对话", "那次对话的记录已经不在了"], "卡上说记录不在了")
    // 今天做了什么：最要紧的两件各一张，按要紧的先后
    let works = cards.filter { $0.id.hasPrefix(DreamCardID.workPrefix) }
    eq(works.map(\.title), ["清理下载文件夹", "挑博客的新主题"], "最要紧的两件，按要紧的先后")
    eq(works.map(\.id), [DreamCardID.work(r.todo[0].conversation), DreamCardID.work(themeConv)], "卡片 id：第一次对话")
    eq(works[1].kv.map(\.key), ["因为什么", "做了什么", "为什么这么做", "结果和收益"], "四样")
    eq(works[1].note, "事项：给博客换主题 · 12-07 20:00", "属于哪件事项、几点")
    eq(works[1].actions.map(\.title), ["接着聊", "看这件"], "接着聊、看这件")
    eq(works[1].actions.first?.url, AICardProtocol.conversationLink(themeConv), "接着聊打开那次对话")
    eq(works[0].note, "12-07 21:00 · 还没完，见要你接着办的第 1 件", "还没完的指向要你接着办的那件")
    check(works.allSatisfy { $0.type == .object && !$0.isDecision && !$0.actions.contains { $0.style == .primary } },
          "做了的事只是报告：结果卡（不是确认卡，不琥珀、不进「要你拍板」），没有白底主按钮")
    eq(works[1].actions.map(\.style), [.normal, .tertiary], "接着聊是普通按钮、看这件只有字")
    // 对话都不在了的一件：属于事项的给「看这件」，不属于的给「在日报里看」
    eq(DreamReportCards.workActions(workItem("x", matter: "m", convs: [ref(UUID(), 7, 1, "a", exists: false)]), report: "2026-12-08").map { $0["title"] as? String }, ["看这件"], "记录不在了：看这件")
    eq(DreamReportCards.workActions(workItem("x", convs: [ref(UUID(), 7, 1, "a", exists: false)]), report: "2026-12-08").map { $0["url"] as? String }, ["tapkite://daily/2026-12-08#today"], "记录不在了：在日报里看")
    let three = workItem("x", convs: [ref(UUID(), 7, 1, "a"), ref(UUID(), 7, 2, "b"), ref(UUID(), 7, 3, "c"), ref(UUID(), 7, 4, "d")])
    eq(DreamReportCards.workActions(three, report: "r").map { $0["title"] as? String }, ["接着聊 · 12-07 01:00", "接着聊 · 12-07 02:00", "接着聊 · 12-07 03:00"], "几次对话：带时间，最多 3 个")
    let tr = cards.first { $0.id == "dream-tracking" }
    eq(tr?.rows.first?.actions.map(\.title), ["预览摘要并新建对话…", "看这件"], "在跟但今天没动的每一行也能接着聊")
    check(tr?.rows.first?.sub?.hasPrefix("结果：消息发出去了，还没回") == true, "在跟的一行先写现在的结果：\(tr?.rows.first?.sub ?? "")")
    let report = cards.first { $0.id == "dream-report" }
    eq(report?.rows.map(\.title), ["要你接着办 6 件", "今天做了 3 件", "这一轮办完 1 件", "在跟、今天没动 1 件"], "日报入口的几行：每一类只报数")
    eq(report?.rows.map { $0.sub ?? "" }, ["先列 4 件，还有 2 件在日报里", "先列 2 件，还有 1 件在日报里", "「翻译设置页的报错」", "「等朋友回消息确认周末的安排」"],
       "放不下的写清先列几件、还有几件；不把几件的标题用顿号接成一句")
    eq(report?.rows.first?.actions.first?.url, "tapkite://daily/2026-12-08#pending", "点开日报的对应位置")
    eq(report?.rows[1].actions.first?.url, "tapkite://daily/2026-12-08#today", "还有几件今天做的：点开那一段")
    eq(report?.actions.first?.url, "tapkite://daily/2026-12-08", "打开日报")
    check(!cards.contains { $0.id.hasPrefix(DreamCardID.matterPrefix) }, "不再一件事项一张卡")
    eq(DreamReportText.consistency(md, cards: cards), [], "文档和卡片对得上")
    // 对不上能查出来
    eq(DreamReportText.consistency(md, cards: cards.filter { $0.id != "dream-done" }), ["「这一轮办完的」文档里 1 件，卡上 0 件"], "少一张卡")
    eq(DreamReportText.consistency(md, cards: cards.filter { $0.id != DreamCardID.work(themeConv) }),
       ["「今天做了什么」文档里 3 件，卡上 1 张、写着还有 1 件"], "少一张今天做的卡")
    var wrong = r; wrong.groups[1].items[0].title = "别的事"
    check(DreamReportText.consistency(md, cards: putCards(DreamReportCards.daily(wrong))).contains("卡片「别的事」不在文档的「今天做了什么」里"), "卡上的不在文档里")
    let r4 = sampleReport(todo: 4)
    let c4 = putCards(DreamReportCards.daily(r4))
    check(c4.first { $0.id == "dream-report" }?.rows.first?.sub == "最要紧的是「第 1 件事」", "都上卡了：不写「还有」，报最要紧的一件")
    eq(DreamReportText.consistency(DreamReportText.daily(r4), cards: c4), [], "4 件也对得上")
    let lie = md.replacingOccurrences(of: "## 要你接着办的（6 件）", with: "## 要你接着办的（7 件）")
    check(DreamReportText.consistency(lie, cards: cards).contains("卡上写还有 2 件，文档里还有 3 件没上卡"), "「还有 N 件」对不上能查出来")
    // 文档和元信息：要你接着办的、今天做了什么（标题和先后）、办完的件数
    var meta = ReportMeta(kind: .daily, name: r.name, date: r.date, conversation: nil, session: nil, headline: r.headline, summary: "s", stats: DreamStats(), notes: [],
                          todo: r.todo.map { ReportTodoLine(title: $0.title, conversation: $0.conversation, matter: $0.matter, stopped: $0.stopped) }, done: r.done)
    meta.work = r.work
    eq(DreamReportText.consistency(md, meta: meta), [], "文档和元信息对得上")
    var short = meta; short.work = Array(r.work.dropLast())
    eq(DreamReportText.consistency(md, meta: short), ["「今天做了什么」文档 3 件，元信息 2 件，或者先后不一样"], "元信息少一件能查出来")
    var old = meta; old.work = nil
    eq(DreamReportText.consistency(md, meta: old), [], "以前的元信息没有 work：不比")
}

section("日报存取：文档 + 元信息（不存卡片）；清单倒序；卡片凭记录 id 去对话记录里取，记录不在了如实说") {
    let root = tempDir("reports")
    let store = ReportStore(root: root)
    let r = sampleReport(todo: 2)
    let history = History(dir: nil)
    let id = history.startConversation(agent: "TapKite", app: MemoryDream.appName, scene: nil, fieldText: nil, question: "日报 · 12/8")!
    let raw = "结论。\n\n" + DreamReportCards.daily(r).map(DreamReportCards.block).joined(separator: "\n\n")
    history.appendTurn(id, ConversationTurn(role: .assistant, text: "结论。", raw: raw))
    let meta = ReportMeta(kind: .daily, name: "2026-12-08", date: today, conversation: id, session: "s1", headline: r.headline, summary: "要你接着办 2 件",
                          stats: DreamStats(todo: 2), notes: ["读了 3 份"])
    eq(store.save(markdown: DreamReportText.daily(r), meta: meta), [], "落盘时自检通过")
    check(FileManager.default.fileExists(atPath: root.appendingPathComponent("daily/2026-12-08.md").path), "daily/2026-12-08.md")
    let json = (try? String(contentsOf: root.appendingPathComponent("daily/2026-12-08.json"), encoding: .utf8)) ?? ""
    check(json.contains("\"conversation\"") && !json.contains("\"cards\"") && !json.contains("cardStates"), "元信息里有记录 id，没有卡片和卡片状态")
    eq(store.nextDailyName(for: when(8, 9)), "2026-12-08-2", "同一天第二份")
    eq(store.nextDailyName(for: when(9, 4)), "2026-12-09", "第二天：照日期起名")
    var w = meta; w.kind = .weekly; w.name = "2026-W49"; w.conversation = nil
    store.save(markdown: "# 周报 · 2026-W49\n", meta: w)
    var older = meta; older.name = "2026-12-07"; older.date = today.addingTimeInterval(-day); older.conversation = UUID()
    store.save(markdown: "# 日报 · 2026-12-07\n", meta: older)
    let list = store.list(recordExists: { history.conversation($0) != nil })
    eq(list.map(\.meta.name), ["2026-12-08", "2026-W49", "2026-12-07"], "按日期倒序，同一天日报在前")
    eq(list.map(\.cardsAvailable), [true, false, false], "记录在不在")
    eq(store.load(.daily, "2026-12-08")?.meta, meta, "读回元信息")
    check(store.load(.daily, "2026-12-08")?.markdown.hasPrefix("# 日报") == true, "读回文档")
    guard case .available(let x) = ReportStore.cards(meta, record: { history.conversation($0) }) else { check(false, "卡片能取"); return }
    eq(x.cards.map(\.id), [DreamCardID.todo(r.todo[0].conversation), DreamCardID.todo(r.todo[1].conversation),
                           "dream-report", DreamCardID.work(r.todo[0].conversation), DreamCardID.work(themeConv), "dream-done", "dream-tracking"], "按显示的先后")
    check(x.rounds.count == x.cards.count && x.rounds.values.allSatisfy { $0 == 0 }, "都在第 0 轮（状态的键「0/卡片 id」和卡片外壳记的一样）")
    if case .unavailable(let why) = ReportStore.cards(w, record: { history.conversation($0) }) { check(why.contains("没存对话记录"), "没记录 id：卡片不可用") } else { check(false, "没记录 id") }
    if case .unavailable(let why) = ReportStore.cards(older, record: { history.conversation($0) }) { check(why.contains("不在了"), "记录删了：卡片不可用") } else { check(false, "记录删了") }
    // 网页
    let page = store.viewFile(kind: .daily, name: "2026-12-08", anchor: "pending")
    check(page?.lastPathComponent == "daily-2026-12-08--pending.html", "带锚的跳转页")
    let html = (try? String(contentsOf: root.appendingPathComponent(".tapkite/view/daily-2026-12-08.html"), encoding: .utf8)) ?? ""
    check(html.contains("<h2 id=\"pending\">要你接着办的（2 件）</h2>") && html.contains("<li>你当时要的："), "网页里有锚和列表")
    check(!html.contains("tapkite://") && html.contains("「给博客换个主题」接着聊"), "网页里 tapkite:// 链接只留字（浏览器里点不了）")
    eq(store.viewFile(kind: .daily, name: "1999-01-01"), nil, "没有的日报")
}

section("从对话记录里取最终生效的那组卡片（照外壳重放）：撤回的、被顶掉的、结束了的不算，决策卡在上，给出第几轮") {
    var c = conv([user("帮我约朋友"), ai("两件。", [cal, meet, hotel, "{\"id\":\"note\",\"type\":\"object\",\"title\":\"顺手记下的\",\"rows\":[{\"title\":\"读书会带书\"}]}"]),
                  user("酒店不要了"),
                  ai("撤回了酒店，换了时间。", ["{\"op\":\"drop\",\"id\":\"hotel\"}", meet.replacingOccurrences(of: "\"id\":\"meet\"", with: "\"id\":\"meet2\",\"replaces\":\"meet\""),
                                         "{\"op\":\"close\",\"id\":\"cal\",\"line\":\"读书会结束了\"}"])])
    // 带过来的卡每轮各记一份、是同一个状态，记得一样（cal 收起过、后来结束了）
    c.cardStates = ["0/cal": rec { $0.collapsed = true; $0.ended = true }, "1/cal": rec { $0.collapsed = true; $0.ended = true }, "1/meet2": rec { $0.selected = 1 },
                    "0/note": rec { $0.expanded = true }, "1/note": rec { $0.expanded = true }]
    let e = DreamCards.extract(c)
    eq(e.cards.map(\.id), ["meet2", "note"], "决策卡在上；撤回的、被顶掉的（同标题换掉带过来的）、结束了的（收进「用过的」）不算")
    eq(e.rounds, ["meet2": 1, "note": 1], "都在第 1 轮（note 是带过来的）")
    eq(e.records["meet2"]?.selected, 1, "状态带上")
    eq(e.records["note"]?.expanded, true, "带过来的卡：状态照记录")
    // 和直接拿几句重放是一回事（同一个函数：每一轮还在的都算，这里和最后一轮的卡片栏一样）
    eq(AICardReplay.collect(DreamCards.turns(c), states: c.cardStates ?? [:]).cards.map(\.id), e.cards.map(\.id), "DreamCards.extract = AICardReplay.collect")
    eq(AICardReplay.replay(DreamCards.turns(c), states: c.cardStates ?? [:]).cards.map(\.id), e.cards.map(\.id), "这一份没有留在前面几轮的：和最后一轮的卡片栏一样")
    // 出错的那句没有原文：当「（出错：…）」喂进去，不出卡
    var bad = conv([user("帮我约朋友"), ai("", [])])
    bad.turns[1].error = "连不上"
    eq(DreamCards.turns(bad).last?.text, "（出错：连不上）", "出错的回答")
}

// MARK: - 10. 调度、看门狗、开始前的检查

section("调度：没做成不出日报、过一会儿再试、当天最多 3 次；那一天过去了用户回来说一次") {
    var comps = DateComponents(); comps.year = 2026; comps.month = 12; comps.day = 8; comps.hour = 4; comps.minute = 5
    let morning = Calendar.current.date(from: comps)!
    func inputs(_ now: Date, idle: Double = 900, attempts: DreamAttempts? = nil, lastRun: Date? = nil, pending: UUID? = nil, locked: Bool = false, busy: Bool = false) -> DreamSchedule.Inputs {
        .init(now: now, enabled: true, hour: 4, keepHistory: true, running: false, idle: idle, busy: busy, locked: locked, lastRun: lastRun, pendingReport: pending, attempts: attempts)
    }
    eq(DreamSchedule.decide(inputs(morning)), .run, "4 点后空闲：开始")
    eq(DreamSchedule.decide(inputs(morning, idle: 30)), .wait, "没空闲够：等")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(-3600))), .wait, "没到点")
    // 开始前检查没过（网络不通）：只记原因，15 分钟后再试，不算次数
    let pre = MemoryDream.failed(nil, why: "网络不通（连不上 api.anthropic.com）", preflight: true, now: morning)
    eq(pre.failures, 0, "开始前检查没过不算次数")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(600), attempts: pre)), .wait, "15 分钟内不再试")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(16 * 60), attempts: pre)), .run, "15 分钟后再试")
    // 会话没正常结束：30 分钟后再试，第 3 次以后今天不试了
    var a = MemoryDream.failed(pre, why: "连不上网络", preflight: false, now: morning.addingTimeInterval(20 * 60))
    eq(a.failures, 1, "算一次")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(40 * 60), attempts: a)), .wait, "30 分钟内不再试")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(51 * 60), attempts: a)), .run, "过了 30 分钟再试")
    a = MemoryDream.failed(a, why: "连不上网络", preflight: false, now: morning.addingTimeInterval(60 * 60))
    a = MemoryDream.failed(a, why: "超过 45 分钟没做完，停掉了", preflight: false, now: morning.addingTimeInterval(120 * 60))
    eq(a.failures, 3, "三次")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(5 * 3600), attempts: a)), .wait, "当天不再试")
    // 当天还没过：不说
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(6 * 3600), idle: 5, attempts: a)), .wait, "当天还没结束：不说")
    // 第二天用户回来：说一次（原因 + 能做什么），不是英文报错
    let next = morning.addingTimeInterval(20 * 3600)
    guard case .notify(let text) = DreamSchedule.decide(inputs(next, idle: 5, attempts: a)) else { check(false, "第二天说一次"); return }
    check(text.hasPrefix("12/8 的后台整理没做成（超过 45 分钟没做完，停掉了）") && text.contains("「事项与日报」右上角点「现在整理」"), "原因 + 能做什么：\(text)")
    var told = a; told.notified = true
    check(DreamSchedule.decide(inputs(next, idle: 5, attempts: told)) != .notify(text), "只说一次")
    eq(DreamSchedule.decide(inputs(next, idle: 5, attempts: a, locked: true)), .wait, "锁着屏不说")
    // 新的一天照常整理（昨天的失败不挡今天）
    eq(DreamSchedule.decide(inputs(next, attempts: told)), .wait, "第二天还没到钟点：等")
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(24 * 3600), attempts: told)), .run, "第二天到点照常整理")
    // 做成了：lastRun 在钟点之后就不再跑
    eq(DreamSchedule.decide(inputs(morning.addingTimeInterval(3600), lastRun: morning.addingTimeInterval(1800))), .wait, "今天做成了")
}

section("汇报：用户回来（刚碰过电脑、没锁屏、没对话在跑）才打开；上一份没看时新的取代它") {
    let now = t0
    let a = UUID(), b = UUID()
    func i(_ pending: UUID?, idle: Double = 5, locked: Bool = false, busy: Bool = false) -> DreamSchedule.Inputs {
        .init(now: now, enabled: true, hour: 4, keepHistory: true, running: false, idle: idle, busy: busy, locked: locked, lastRun: now, pendingReport: pending, attempts: nil)
    }
    eq(DreamSchedule.decide(i(a)), .openReport(a), "回来了：打开")
    eq(DreamSchedule.decide(i(a, idle: 300)), .wait, "还没回来")
    eq(DreamSchedule.decide(i(a, locked: true)), .wait, "锁着屏")
    eq(DreamSchedule.decide(i(a, busy: true)), .wait, "有对话在跑")
    // 取代：deliver 把 pendingReport 换成新的
    var st = MemoryDream.State(); st.pendingReport = a
    let root = tempDir("replace")
    let store = ReportStore(root: root)
    store.save(markdown: "# 日报 · 2026-12-07\n", meta: ReportMeta(kind: .daily, name: "2026-12-07", date: now, conversation: a, session: nil, headline: "h", summary: "s",
                                                                 stats: DreamStats(), notes: [], done: [DreamDone(kind: .item, title: "x", evidence: "y")]))
    let history = History(dir: nil)
    var m = Matter(id: "blog-theme", title: "给博客换主题"); m.status = .active
    let plan = MemoryDream.plan(all: [], state: st, matters: [m], now: now.addingTimeInterval(day), budget: DreamBudget(), reports: nil)
    let d = MemoryDream.deliver(plan: plan, output: nil, before: ["blog-theme": m], after: ["blog-theme": m], stats: DreamStats(memories: 0), memoryFiles: [],
                                drafts: [:], undo: nil, session: nil, agent: nil, state: st, history: history, store: store, budget: DreamBudget(),
                                withoutAgent: true, now: now.addingTimeInterval(day), beforeSave: { true })
    check(d.record != nil && d.state.pendingReport == d.record && d.record != b, "新的一份成了回来时打开的那一份")
    check(d.markdown.contains("那份日报你还没打开") && d.markdown.contains("daily/2026-12-07.md"), "文档里说取代了哪一份、旧的在哪")
    check(store.load(.daily, "2026-12-07") != nil, "旧的还在")
    eq(d.problems, [], "自检通过")
}

section("看门狗（假时钟）：总时长、多久没进展；睡了一觉醒来马上看出超时") {
    let b = DreamBudget(totalMinutes: 45, stallMinutes: 10)
    var w = DreamWatch(started: t0)
    eq(w.check(t0.addingTimeInterval(9 * 60), budget: b), nil, "9 分钟没进展：还行")
    eq(w.check(t0.addingTimeInterval(10 * 60), budget: b), "stalled", "10 分钟没进展：停")
    w.progressed(t0.addingTimeInterval(9 * 60))
    eq(w.check(t0.addingTimeInterval(15 * 60), budget: b), nil, "有进展就从头算")
    for m in stride(from: 10.0, through: 44, by: 5) { w.progressed(t0.addingTimeInterval(m * 60)) }
    eq(w.check(t0.addingTimeInterval(45 * 60), budget: b), "timeout", "45 分钟：停")
    // 4:05 开始、电脑睡了 2 个多小时：醒来第一次看就停（以前的看门狗按 DispatchTime，睡着不走）
    eq(DreamWatch(started: t0).check(t0.addingTimeInterval(160 * 60), budget: b), "timeout", "睡醒就停")
    eq(DreamSchedule.reason("stalled", budget: b), "10 分钟没有任何进展，多半是网络断了，停掉了", "说法")
    eq(DreamSchedule.reason("API Error: getaddrinfo ENOTFOUND api.anthropic.com", budget: b), "连不上网络", "英文报错换成中文")
    eq(DreamSchedule.reason("Something weird happened", budget: b), "后端出错（详情在日志里）", "认不出的也不原样给")
}

section("开始前的检查（假的）：不通就不开会话、记原因、手动的当场说一句；能解析 localhost") {
    let saved = DreamPreflight.check
    defer { DreamPreflight.check = saved }
    var asked: [RewriteAgent] = []
    DreamPreflight.check = { agent, done in asked.append(agent); done("网络不通（连不上 api.anthropic.com）") }
    let dream = MemoryDream()
    dream.agentScan = { nil } // 只测开始前的检查，不读取本机的 Agent 会话
    dream.agentReady = { _ in false } // 没有别的后端可换（不读本机的登录信息）
    let history = History(dir: nil)
    dream.history = { history }
    dream.agent = { .claude }
    var said: [String] = []
    dream.notify = { said.append($0) }
    // 有一件在等别人、要核实的事项：要开会话
    let store = MatterStore.shared
    store.ensureLayout()
    try? matterText(title: "等朋友回消息确认周末的安排", status: "waiting", waiting: "朋友回消息", sources: ["聊天记录"])
        .write(to: store.url("weekend-plan"), atomically: true, encoding: .utf8)
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    dream.run(manual: true)
    eq(asked, [.claude], "开始前查了一次")
    check(!dream.running, "没开会话")
    let st = MemoryDream.readState()
    eq(st.attempts?.lastError, "网络不通（连不上 api.anthropic.com）", "记下原因")
    eq(st.attempts?.failures, 0, "不算当天的次数")
    eq(st.pendingReport, nil, "没有日报")
    eq(said, ["这次整理没开始：网络不通（连不上 api.anthropic.com）"], "手动的当场说一句")
    eq(ReportStore.shared.list().count, 0, "没落盘任何日报")
    dream.canRunAutomatic = { true }
    dream.agentScan = { nil }
    dream.openSession = { _, _, _, _ in check(false, "不支持的服务不得启动") }
    for backend: RewriteAgent in [.pi, .dsh] {
        said.removeAll()
        dream.agent = { backend }
        dream.run(manual: false)
        eq(asked, [.claude], "不支持的服务无需预检")
        eq(MemoryDream.readState().attempts?.lastError, backend.unattendedBlockedReason, "后台记录换服务指引")
        eq(said, ["后台整理：" + backend.unattendedBlockedReason], "不用等到次日才提示")
        dream.run(manual: false)
        eq(said.count, 1, "同一问题自动检查时不重复打扰")
    }
    said.removeAll()
    dream.agent = { .claude }
    DreamPreflight.check = { _, done in done(nil) }
    var directory: ACPPrivateDirectory?
    dream.openSession = { agent, dir, _, done in
        directory = dir
        eq(try? FileManager.default.contentsOfDirectory(atPath: dir.paths[0]), [], "确认权限之前交出的目录为空")
        done(.failure(ACPRewriteError.unattendedBlocked(agent)))
    }
    dream.run(manual: false)
    eq(MemoryDream.readState().attempts?.lastError, RewriteAgent.claude.unattendedBlockedReason, "模式未确认时保留具体原因")
    eq(said, ["后台整理：" + RewriteAgent.claude.unattendedBlockedReason], "协商失效时当场提示")
    check(!dream.running && directory?.isValid == false && ReportStore.shared.list().isEmpty, "协商失效回收目录，不出日报")
    try? FileManager.default.removeItem(at: store.url("weekend-plan"))
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    check(DreamPreflight.resolves("localhost", timeout: 3), "localhost 解析得了")
    eq(DreamPreflight.hosts(for: .claude), ["api.anthropic.com"], "Claude 连的域名")
}

section("开始前看 git 能不能用：Xcode 更新后没同意许可时每条 git 都失败，这一轮不开（不然记忆和事项提交不上、说不出改了什么、没法撤销）") {
    // 认得出的两种说清怎么办，认不出的带上它说的第一行
    check(AgentMemory.gitProblem(stderr: "\n\nYou have not agreed to the Xcode license agreements. Please run 'sudo xcodebuild -license' from within a Terminal window to review and agree to the Xcode and Apple SDKs license.\n").contains("sudo xcodebuild -license"), "没同意许可：说怎么办")
    check(AgentMemory.gitProblem(stderr: "xcrun: error: invalid active developer path (/Library/Developer/CommandLineTools), missing xcrun at: …").contains("xcode-select --install"), "命令行工具不在了：说怎么办")
    eq(AgentMemory.gitProblem(stderr: "fatal: something else\nmore"), "git 用不了（fatal: something else）", "认不出的：带第一行")
    eq(AgentMemory.gitProblem(stderr: ""), "git 用不了", "什么都没说")
    eq(AgentMemory.gitProblem(), nil, "这台机器上的 git 能用")
    // 换成一个一跑就报许可的假 git：认得出
    let fake = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-fake-git-\(UUID().uuidString.prefix(6))")
    try? "#!/bin/sh\necho \"You have not agreed to the Xcode license agreements.\" >&2\nexit 69\n".write(to: fake, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    let savedGit = AgentMemory.gitExecutable
    AgentMemory.gitExecutable = fake.path
    check(AgentMemory.gitProblem()?.contains("许可") == true, "假的 git 报许可：认出来了")
    AgentMemory.gitExecutable = savedGit
    try? FileManager.default.removeItem(at: fake)
    // 整理那一轮：git 用不了就不开会话、不问后端，记原因、过一会儿再试，手动的当场说一句
    let saved = DreamPreflight.check
    defer { DreamPreflight.check = saved }
    var asked = 0
    DreamPreflight.check = { _, done in asked += 1; done(nil) }
    let dream = MemoryDream()
    dream.agentScan = { nil }
    let history = History(dir: nil)
    dream.history = { history }
    dream.agent = { .claude }
    dream.gitCheck = { "git 用不了：Xcode 更新后还没同意许可" }
    var said: [String] = []
    dream.notify = { said.append($0) }
    let store = MatterStore.shared
    store.ensureLayout()
    try? matterText(title: "等朋友回消息确认周末的安排", status: "waiting", waiting: "朋友回消息", sources: ["聊天记录"])
        .write(to: store.url("weekend-plan"), atomically: true, encoding: .utf8)
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    dream.run(manual: true)
    eq(asked, 0, "没去问后端")
    check(!dream.running, "没开会话")
    let st = MemoryDream.readState()
    eq(st.attempts?.lastError, "git 用不了：Xcode 更新后还没同意许可", "记下原因")
    eq(st.attempts?.failures, 0, "不算当天的次数（过一会儿再试）")
    eq(said, ["这次整理没开始：git 用不了：Xcode 更新后还没同意许可"], "手动的当场说一句")
    eq(ReportStore.shared.list().count, 0, "没落盘任何日报")
    try? FileManager.default.removeItem(at: store.url("weekend-plan"))
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
}

section("睡过头补跑：错过了钟点（电脑睡着 / TapKite 没开），回来就整理、不等 10 分钟空闲；开着过夜的照旧等空闲") {
    func i(_ now: Date, woke: Date?, idle: Double = 5, busy: Bool = false, locked: Bool = false, lastRun: Date? = nil,
           attempts: DreamAttempts? = nil, catchUp: String? = nil) -> DreamSchedule.Inputs {
        .init(now: now, enabled: true, hour: 4, keepHistory: true, running: false, idle: idle, busy: busy, locked: locked,
              lastRun: lastRun ?? when(8, 4, 20), pendingReport: nil, attempts: attempts, wokeAt: woke, catchUpDay: catchUp)
    }
    // 开着过夜：TapKite 昨天就开着、电脑没睡 → 钟点过了照旧等空闲 10 分钟
    eq(DreamSchedule.decide(i(when(9, 4, 30), woke: when(8, 9), idle: 30)), .wait, "开着过夜：没空闲够，等")
    eq(DreamSchedule.decide(i(when(9, 4, 30), woke: when(8, 9), idle: 700)), .run, "开着过夜：空闲 10 分钟，开始")
    eq(DreamSchedule.decide(i(when(9, 10), woke: when(8, 9), idle: 2)), .wait, "开着过夜、早上一直在用：照旧等空闲（不当成错过）")
    // 半夜睡了一会儿、钟点之前就醒了：不算错过
    eq(DreamSchedule.decide(i(when(9, 4, 30), woke: when(9, 3), idle: 30)), .wait, "钟点之前醒的：照旧等空闲")
    // 合盖过夜、早上 9 点打开（或者 TapKite 早上才启动）：不等空闲，先留 90 秒让网络连上、启动那几下过去
    let woke = when(9, 9)
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(30), woke: woke)), .wait, "刚醒 30 秒：先等网络连上")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(91), woke: woke, idle: 2)), .runMissed, "过了 90 秒：你正用着电脑也开始（不等空闲）")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(91), woke: woke, locked: true)), .wait, "锁着屏（还没登录进来）：等")
    // 打开时有对话在跑：等它跑完
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(120), woke: woke, busy: true)), .wait, "有对话在跑：等")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(300), woke: woke)), .runMissed, "跑完了：开始")
    // 打开时没网：开始前检查没过 → 15 分钟后再试（不算次数），到时候照样不等空闲
    let pre = MemoryDream.failed(nil, why: "网络不通", preflight: true, now: woke.addingTimeInterval(95))
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(600), woke: woke, attempts: pre)), .wait, "没网：15 分钟内不再试")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(95 + 15 * 60 + 1), woke: woke, idle: 2, attempts: pre)), .runMissed, "15 分钟后再试：照样不等空闲")
    // 补跑的会话开始了（记下今天补过）、没做成：照重试的规矩，之后等空闲
    let failedOnce = MemoryDream.failed(pre, why: "连不上网络", preflight: false, now: woke.addingTimeInterval(1200))
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(1200 + 31 * 60), woke: woke, idle: 2, attempts: failedOnce, catchUp: "2026-12-09")), .wait, "当天补过一次：不再补，等空闲")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(1200 + 31 * 60), woke: woke, idle: 700, attempts: failedOnce, catchUp: "2026-12-09")), .run, "照旧：空闲了再试")
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(100), woke: woke, catchUp: "2026-12-08")), .runMissed, "昨天补过不挡今天")
    // 当天已经做成了：不再跑
    eq(DreamSchedule.decide(i(woke.addingTimeInterval(3600), woke: woke, lastRun: woke.addingTimeInterval(600))), .wait, "今天做成了")
    // 还没到钟点就打开（凌晨 3 点打开）：不补，到点以后照旧等空闲
    let early = when(9, 3)
    eq(DreamSchedule.decide(i(early.addingTimeInterval(200), woke: early)), .wait, "没到钟点：不补")
    eq(DreamSchedule.decide(i(when(9, 4, 5), woke: early, idle: 2)), .wait, "到了钟点：醒来在钟点之前，照旧等空闲")
    // 日志写清楚是哪一种
    eq(DreamSchedule.trigger(.runMissed, wokeAt: woke, hour: 4), "错过了 4 点那次（电脑睡着或 TapKite 没开，09:00 才醒来 / 启动），现在补上，不等空闲", "补跑的日志")
    eq(DreamSchedule.trigger(.run, wokeAt: nil, hour: 4), "4 点后第一次空闲 10 分钟，开始", "照常的日志")
    // 补跑完的那份汇报怎么出现
    eq(DreamSchedule.presentation(catchUp: true, idle: 3, locked: false), .shelfFirst, "补跑完你正用着电脑：先放在右上角")
    eq(DreamSchedule.presentation(catchUp: true, idle: 400, locked: false), .popWhenBack, "补跑完你走开了：照旧等你回来弹")
    eq(DreamSchedule.presentation(catchUp: true, idle: 3, locked: true), .popWhenBack, "锁着屏：照旧")
    eq(DreamSchedule.presentation(catchUp: false, idle: 3, locked: false), .popWhenBack, "开着过夜整理的：照旧")
    // 放在右上角的那份：离开过再回来才弹；在右上角看过 / 关掉了不再弹
    let rid = UUID()
    func r(idle: Double, away: Bool, seen: Bool) -> DreamSchedule.Inputs {
        var x = i(woke.addingTimeInterval(4000), woke: woke, idle: idle, lastRun: woke.addingTimeInterval(600))
        x.pendingReport = rid; x.pendingAfterAway = true; x.awaySeen = away; x.reportSeen = seen
        return x
    }
    eq(DreamSchedule.decide(r(idle: 3, away: false, seen: false)), .wait, "还在用：不弹")
    eq(DreamSchedule.decide(r(idle: 3, away: true, seen: false)), .openReport(rid), "离开过、回来了：弹")
    eq(DreamSchedule.decide(r(idle: 3, away: false, seen: true)), .forgetReport, "在右上角看过了：不再弹")
}

section("睡过头补跑（实例，假时钟 / 假空闲）：补跑完你正用着电脑 → 圆点放在右上角、不弹；离开过再回来才弹；在右上角看过了不再弹") {
    let store = MatterStore.shared
    store.ensureLayout()
    // 今天已经核实过：这一轮没有要判断或核实的，TapKite 自己写一份（不开会话）
    try? matterText(title: "给博客换主题", status: "active", stage: "挑好了主题", next: "改首页模板", progress: ["2026-12-09 核实（04:00 看 ~/x）：没变"])
        .write(to: store.url("catchup-theme"), atomically: true, encoding: .utf8)
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    defer {
        try? FileManager.default.removeItem(at: store.url("catchup-theme"))
        try? FileManager.default.removeItem(at: MemoryDream.stateURL)
        for e in ReportStore.shared.list() {
            try? FileManager.default.removeItem(at: ReportStore.shared.markdownURL(e.meta.kind, e.meta.name))
            try? FileManager.default.removeItem(at: ReportStore.shared.metaURL(e.meta.kind, e.meta.name))
        }
    }
    let h = History(dir: nil)
    func dream(idle: Double) -> (MemoryDream, () -> [UUID], () -> [UUID]) {
        let d = MemoryDream()
        d.canRunAutomatic = { true } // 已完成引导，保留记录并允许自动整理
        d.agentScan = { nil } // 补跑调度测试使用这里构造的资料
        d.gitCheck = { nil }
        d.openSession = { _, _, _, done in check(false, "这一组不该开会话"); done(.failure(ACPRewriteError.unattendedBlocked(.claude))) }
        d.history = { h }
        d.clock = { when(9, 9, 2) }
        d.idleProbe = { idle }
        d.isScreenLocked = { false }
        var shelved: [UUID] = [], opened: [UUID] = []
        d.presentOnShelf = { shelved.append($0) }
        d.openReport = { opened.append($0) }
        return (d, { shelved }, { opened })
    }
    // 你正用着电脑（3 秒前碰过）：放在右上角
    let (d, shelved, opened) = dream(idle: 3)
    d.woke(at: when(9, 9))
    d.run(manual: false, catchUp: true)
    var st = MemoryDream.readState()
    eq(shelved().count, 1, "补跑完你正在用电脑：放在右上角")
    eq(opened(), [], "不弹到手边")
    eq(st.pendingAfterAway, true, "记下：等你离开过再回来才弹")
    eq(st.catchUp, "2026-12-09", "记下今天补过")
    check(st.pendingReport != nil && st.pendingReport == shelved().first, "待看的就是这一份")
    // 回到 tick：还在用 → 不弹；离开过（5 分钟没碰）再回来 → 弹
    var idle = 3.0
    d.idleProbe = { idle }
    d.tick()
    eq(opened(), [], "还在用：不弹")
    idle = 400; d.tick()
    eq(opened(), [], "走开了：不弹（没人看）")
    idle = 2; d.tick()
    eq(opened(), shelved(), "回来了：弹到手边")
    st = MemoryDream.readState()
    check(st.pendingReport == nil && st.pendingAfterAway == nil, "弹过了：不再待看")
    // 在右上角点开看过了：不再弹
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    let (d2, shelved2, opened2) = dream(idle: 3)
    d2.run(manual: false, catchUp: true)
    eq(shelved2().count, 1, "第二次也放在右上角")
    d2.reportSeen = { _ in true }
    d2.tick()
    eq(opened2(), [], "看过了：不弹")
    eq(MemoryDream.readState().pendingReport, nil, "也不再待看")
    // 补跑完你已经走开了：照旧等你回来弹
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    let (d3, shelved3, _) = dream(idle: 400)
    d3.run(manual: false, catchUp: true)
    eq(shelved3(), [], "走开了：不放右上角")
    check(MemoryDream.readState().pendingReport != nil && MemoryDream.readState().pendingAfterAway == nil, "照旧等你回来弹")
    // 不是补跑（开着过夜那种）：照旧
    try? FileManager.default.removeItem(at: MemoryDream.stateURL)
    let (d4, shelved4, _) = dream(idle: 3)
    d4.run(manual: false, catchUp: false)
    eq(shelved4(), [], "开着过夜整理的：不放右上角")
    eq(MemoryDream.readState().catchUp, nil, "不记补过")
}

// MARK: - 11. 整理记录不被普通对话挤掉

section("整理记录不参与 300 条淘汰，另有 400 份的上限；清掉时日报文档不动") {
    check(History.keptApps.contains(MemoryDream.appName), "按 app 一栏认整理记录")
    func recs(_ n: Int, app: String?) -> [ConversationRecord] { (0..<n).map { _ in ConversationRecord(agent: "a", app: app, scene: nil, fieldText: nil) } }
    let dreams = recs(3, app: MemoryDream.appName)
    let normal = recs(302, app: "备忘录")
    let gone = Set(History.evictions(Array(normal.prefix(100)) + dreams + Array(normal.dropFirst(100))))
    eq(gone, Set(normal.suffix(2).map(\.id)), "普通对话超过 300：清最旧的 2 份普通对话，整理记录一份不动")
    let many = recs(402, app: MemoryDream.appName)
    eq(Set(History.evictions(many + recs(5, app: nil))), Set(many.suffix(2).map(\.id)), "整理记录超过 400：清最旧的")
    // 真的 History（只在内存里）：一直加普通对话，日报那份记录还在
    let h = History(dir: nil)
    let report = h.startConversation(agent: "TapKite", app: MemoryDream.appName, scene: nil, fieldText: nil, question: "日报 · 12/8")!
    for i in 0..<310 { _ = h.startConversation(agent: "a", app: "备忘录", scene: nil, fieldText: nil, question: "第 \(i) 句") }
    check(h.conversation(report) != nil, "310 份普通对话以后日报记录还在")
    eq(h.conversations.filter { $0.app != MemoryDream.appName }.count, 300, "普通对话照旧 300 份")
    // 用户手动删除照常能删；删了以后日报文档还在，卡片不可用
    let root = tempDir("evict")
    let store = ReportStore(root: root)
    let meta = ReportMeta(kind: .daily, name: "2026-12-08", date: t0, conversation: report, session: nil, headline: "h", summary: "s", stats: DreamStats(), notes: [])
    store.save(markdown: DreamReportText.daily(sampleReport(todo: 1)), meta: meta)
    h.deleteConversation(report)
    eq(h.conversation(report), nil, "手动删除能删")
    check(store.load(.daily, "2026-12-08") != nil, "日报文档和元信息还在")
    eq(store.list(recordExists: { h.conversation($0) != nil }).first?.cardsAvailable, false, "卡片不可用")
}

// MARK: - 12. 提示语

section("提示语：六步、产出格式、说死的规矩、预算、TapKite 要解析的部分") {
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    let c = dated(conv([user("给博客换个主题"), ai("挑好了三套。")]), 0.3)
    let plan = MemoryDream.plan(all: [c, waiting("约朋友", 3)], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    let p = MemoryDream.prompt(dir: runDir, plan: plan, budget: DreamBudget())
    for k in ["第 1 步 记忆", "第 2 步 事项", "第 3 步 只读地核实进度", "第 4 步 找过用户的人", "第 5 步 没办完的事", "第 6 步 写 \(runDir)/daily.json",
              "这一轮的材料在 \(runDir)/", "- pending.md：", "due.md", "week.md", "earlier/", "不要提交 git", "不要发消息", "不要触发任何流程",
              "一晚最多核实 12 件，每件最多 8 步", "不要 fetch、pull、checkout", "没查到，<原因>", "不要猜、不要编",
              "进度只记变化", "和上次一样", "就不往进度里加", "没变化的也要写", "checked: 上次核实的日期",
              "不要只看事项里记的那一个群", "按人名和这件事的关键词跨会话搜一遍", "due.md 里每一件都要在 daily.json 的 checks 里有一条",
              "发送、回复、新建、修改、删除一律不要", "这个起点是 TapKite 按上次查到的时间给的，不要自己缩短", "\"inbox\": {\"scanned\": true",
              "scanned: false，note 写原因", "停在半路不等于要接着办", "拿不准的写 open", "一件事项只讲一件事", "不要停下来说「未完成」",
              "必须给依据", "evidence_conversation", "evidence_where", "same_as", "\"verdict\": \"open\"", "\"headline\"",
              "不要写件数", "也不要写卡片", "## 进度", "status: active | waiting | paused | done", "project: 文件名 引用它",
              "记忆记稳定的事实和偏好，事项记在变的进度", "在变的进度不写进记忆", "一件不落、不合并、不自己挑",
              "~/tapkite/memory/", "~/tapkite/matters/", "~/tapkite/skills/_drafts/", "最后的回答只写一句",
              "\"work\": [{\"convs\": [\"01\"]", "\"why\"", "\"did\"", "\"choice\"", "\"result\"", "不写对话 id", "不编理由", "不写「推进中」",
              "resume 写接下来做什么", "\"say\"", "像早上当面交代", "反例", "每件单独一条"] {
        check(p.contains(k), "提示语里有「\(k)」")
    }
    let order = ["第 1 步 记忆", "第 2 步 事项", "第 3 步 只读地核实进度", "第 4 步 找过用户的人", "第 5 步 没办完的事", "第 6 步 写"].map { p.range(of: $0)?.lowerBound }
    check(!order.contains(where: { $0 == nil }) && zip(order, order.dropFirst()).allSatisfy { $0.0! < $0.1! }, "六步按顺序")
    // 找过你的：从上次真查到的那一刻看起（写进提示语，不让模型自己定看哪几天）
    var seen = s; seen.inboxSince = today.addingTimeInterval(-1.5 * day)
    let p2 = MemoryDream.prompt(dir: runDir, plan: MemoryDream.plan(all: [c], state: seen, matters: [], now: today, budget: DreamBudget(), reports: nil), budget: DreamBudget())
    check(p2.contains("只读地查 \(DreamDates.stamp(today.addingTimeInterval(-1.5 * day))) 到现在"), "找过你的起点是上次查到的那一刻")
    check(!p.contains("```tapkite\n{"), "不让模型写卡片")
    check(!p.contains("没有证据") && !p.contains("补证据"), "不让整理会话去补证据")
    let none = MemoryDream.prompt(dir: runDir, plan: MemoryDream.plan(all: [waiting("约朋友", 3)], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil), budget: DreamBudget())
    check(none.contains("上次整理以来没有新对话：第 1 步跳过"), "没有新对话时跳过记忆那步")
    print("    （提示语 \(p.count) 字符）")
}

// MARK: - 13. 全流程：构造的对话 → 摘录和提示 → 假的模型回答 → TapKite 解析、记账、落盘 → 下一天再跑一轮

/// 产物写到这里（自己读一遍，站在用户的角度看）：每天一个目录，提示语、这一轮的材料和模型交回的 daily.json（run/）、元信息、日报、卡片原文、事项文件
let out = tempDir("daily-story")

/// 把这一天的产物拷出来：日报文档、元信息、卡片原文、事项文件
func dump(_ dayDir: String, reports: ReportStore, name: String, raw: String, matters: MatterStore) {
    let fm = FileManager.default
    let d = out.appendingPathComponent(dayDir, isDirectory: true)
    try? fm.createDirectory(at: d, withIntermediateDirectories: true)
    try? raw.write(to: d.appendingPathComponent("cards.txt"), atomically: true, encoding: .utf8)
    try? (try? String(contentsOf: reports.markdownURL(.daily, name), encoding: .utf8))?.write(to: d.appendingPathComponent("daily.md"), atomically: true, encoding: .utf8)
    try? (try? String(contentsOf: reports.metaURL(.daily, name), encoding: .utf8))?.write(to: d.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
    let md = d.appendingPathComponent("matters", isDirectory: true)
    try? fm.removeItem(at: md)
    try? fm.createDirectory(at: md, withIntermediateDirectories: true)
    for id in matters.ids() { try? fm.copyItem(at: matters.url(id), to: md.appendingPathComponent(id + ".md")) }
    // 卡片原文里的每张卡排版一份（好读）
    let blocks = raw.components(separatedBy: "```tapkite\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
    let cards = blocks.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    if let data = try? JSONSerialization.data(withJSONObject: cards, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        try? data.write(to: d.appendingPathComponent("cards.json"))
    }
}

/// 给用户看的文档和卡片里不该出现的内部说法
let internalWords = ["没交回", "照上次写的", "按记录列的", "按对话记录列的", "说明：", "助手这次", "（事项里没写）", "（助手没写）", "（整理时没说明）",
                     "TapKite 按", "模型", "verdict", "brief", "C1", "C2"]

/// 看得见的字：Markdown 链接只留字（地址里的对话 id 不算「摆出来」）
func visibleText(_ md: String) -> String {
    md.replacingOccurrences(of: #"\]\((tapkite|https?)://[^)]*\)"#, with: "]", options: .regularExpression)
}

/// 某天某时
func when(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
    var c = DateComponents(); c.year = 2026; c.month = 12; c.day = d; c.hour = h; c.minute = m
    return Calendar.current.date(from: c)!
}

/// 一份对话：每一轮给定时间
func story(_ app: String, _ turns: [(ConversationTurn.Role, String, Date, [String], String?)], states: [String: AICardStateRecord]? = nil) -> ConversationRecord {
    var c = ConversationRecord(agent: "Claude Code", app: app, scene: nil, fieldText: nil)
    c.turns = turns.map { t in
        let raw = t.3.isEmpty ? nil : ([t.1] + t.3.map(block)).joined(separator: "\n\n")
        return ConversationTurn(role: t.0, text: t.1, date: t.2, error: t.4, raw: raw)
    }
    c.started = turns.first!.2
    c.updated = turns.last!.2
    c.cardStates = states
    return c
}

section("全流程：两天加一个周一、十来份对话、守规矩的 / 漏了标记的 / 把办完的漏报的三种回答、接着聊这件") {
    let fm = FileManager.default
    let root = tempDir("e2e")
    AgentMemory.root = root
    defer { AgentMemory.root = sandbox }
    AgentMemory.ensureLayout()
    let matters = MatterStore(dir: root.appendingPathComponent("matters"))
    matters.ensureLayout()
    let reports = ReportStore(root: root)
    let historyDir = root.appendingPathComponent("History", isDirectory: true)
    let convDir = historyDir.appendingPathComponent("conversations", isDirectory: true)
    try? fm.createDirectory(at: convDir, withIntermediateDirectories: true)
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    func save(_ cs: [ConversationRecord]) { for c in cs { try? enc.encode(c).write(to: convDir.appendingPathComponent(c.id.uuidString + ".json")) } }

    // —— 构造的对话（12/5 – 12/7），和上一轮的全流程是同一批 ——
    // 1. 办完的：把读书会加到日历
    let calendarDone = story("日历", [(.user, "把周六的读书会加到日历", when(5, 20), [], nil),
                                     (.assistant, "加好了，周六 19:30，提前 15 分钟提醒。", when(5, 20, 1), [cal], nil)])
    // 2. 中断的：整理下载文件夹，最后一句没回答（应用退出）
    let downloads = story("访达", [(.user, "把下载文件夹按类型整理一下", when(6, 21, 30), [], nil),
                                  (.assistant, "先列了一下：图片 120 个、安装包 34 个、文档 58 个。按类型建了「图片」「安装包」「文档」三个文件夹，图片已经挪进去了。", when(6, 21, 32), [], nil),
                                  (.user, "截图也单独放一个文件夹", when(6, 21, 35), [], nil)])
    // 3. 等拍板的：约朋友的周末安排，选项卡没选
    let weekend = story("信息", [(.user, "帮我约朋友周末一起去爬山，看看周六还是周日", when(6, 19), [], nil),
                                (.assistant, "你周六下午、周日上午都空，两个时间放在旁边了，挑一个我就帮你写消息。", when(6, 19, 2), [meet], nil)])
    // 4. 口头说回头的：博客评论回复，说明天再回
    let comments = story("Safari", [(.user, "看看博客这周有哪些新评论", when(6, 22), [], nil),
                                   (.assistant, "有 3 条新评论：两条问主题在哪下载，一条反馈移动端排版错位。", when(6, 22, 1), [], nil),
                                   (.user, "回复的事明天再说吧", when(6, 22, 3), [], nil),
                                   (.assistant, "好，先放着。", when(6, 22, 3), [], nil)])
    // 5、6. 跨两天的同一件事：给博客换主题（12/5 挑主题，12/7 改模板做到一半被停掉）
    let theme1 = story("Safari", [(.user, "给博客换个主题，要简洁点的", when(5, 21), [], nil),
                                 (.assistant, "挑了三套候选：Paper、Mono、Lake。我推荐 Mono：字号大、移动端排版好。", when(5, 21, 5), [], nil),
                                 (.user, "就用 Mono", when(5, 21, 8), [], nil),
                                 (.assistant, "好，已经在 ~/Projects/blog 里把主题切到 Mono，本地预览正常。首页模板还要按新主题改。", when(5, 21, 12), [], nil)])
    let theme2 = story("终端", [(.user, "接着改博客首页模板，把文章列表换成卡片样式", when(7, 20), [], nil),
                               (.assistant, "", when(7, 20, 9), [], "已停止")])
    // 7. 在别的对话里办完的：翻译设置页的报错（第一份被停掉，第二份做完了）
    let translate1 = story("系统设置", [(.user, "把设置页上这段英文报错翻译一下", when(6, 15), [], nil),
                                       (.assistant, "", when(6, 15, 1), [], "已停止")])
    let translate2 = story("系统设置", [(.user, "翻译一下这段报错：The operation couldn't be completed", when(6, 15, 10), [], nil),
                                       (.assistant, "意思是「操作没能完成」。多半是权限不够：在「隐私与安全性」里给它打开就行。", when(6, 15, 11), [], nil)])
    // 8. 没成功的交回：订酒店满房
    let hotelTrip = story("Safari", [(.user, "订 12/12 的酒店，离车站近的", when(7, 10), [], nil),
                                    (.assistant, "找到一家离车站 300 米的，确认一下我就订。", when(7, 10, 3), [hotel], nil)],
                          states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0"; $0.retried = 2 }])
    // 9. 随口一问、助手最后在问（不是要办的事）
    let idle = story("备忘录", [(.user, "这段介绍读起来怎么样", when(7, 11), [], nil),
                               (.assistant, "挺清楚的。要不要我顺便改成第一人称？", when(7, 11, 1), [], nil)])
    // 10. 办完的：PDF 转文字
    let pdf = story("预览", [(.user, "把这份 PDF 转成文字", when(7, 14), [], nil),
                            (.assistant, "转好了，存在 ~/tapkite/work/notes.txt。", when(7, 14, 2), [], nil)])
    let all1 = [calendarDone, downloads, weekend, comments, theme1, theme2, translate1, translate2, hotelTrip, idle, pdf]
    save(all1)
    let history1 = History(dir: historyDir)
    eq(history1.conversations.count, all1.count, "\(all1.count) 份对话读进来")

    // —— 第一天：12/7（周一）4:30 ——
    let now1 = when(8, 4, 30).addingTimeInterval(-day)    // 12/7 04:30
    // 周一早上那一轮：对话截到前一天为止（12/7 那几份算第二天的）
    let day1Convs = history1.conversations.filter { $0.updated < now1 }
    var state = MemoryDream.State()
    state.watermark = when(5, 0)
    let plan1 = MemoryDream.plan(all: day1Convs, state: state, matters: matters.list(), now: now1, budget: DreamBudget(), reports: reports)
    let dir1 = out.appendingPathComponent("day1/run", isDirectory: true)
    let prep1 = MemoryDream.prepare(plan1, dir: dir1, all: day1Convs)
    try? MemoryDream.prompt(dir: dir1.path, plan: plan1, budget: DreamBudget()).write(to: out.appendingPathComponent("day1/prompt.txt"), atomically: true, encoding: .utf8)
    eq(plan1.mode, .agent, "第一天要开会话")
    check(plan1.weekly == nil, "上一周（W49）什么都没有：不出周报")
    print("    第一天：新对话 \(plan1.fresh.count) 份、细看 \(plan1.reviewed.count) 件：" + plan1.keyed.map { "\($0.key)「\($0.item.conv.title.prefix(12))」" }.joined(separator: " "))
    try? "---\nname: reply-style\ndescription: 回复先说结论\ntype: feedback\n---\n先说结论。\n".write(to: AgentMemory.memoryDir.appendingPathComponent("reply-style.md"), atomically: true, encoding: .utf8)
    try? "- short-replies：回复不超过五句（出现 1 次）\n".write(to: AgentMemory.memoryDir.appendingPathComponent("LEARNING.md"), atomically: true, encoding: .utf8)
    let base1 = AgentMemory.commit("整理前快照 day1") ?? AgentMemory.git("rev-parse", "--short", "HEAD").out
    let before1 = matters.snapshot()
    let drafts1 = MemoryDream.draftSnapshot()
    func key(_ c: ConversationRecord, _ p: MemoryDream.DreamPlan) -> String { p.keyed.first { $0.item.conv.id == c.id }?.key ?? "?" }
    /// 摘录的编号（01、02……）：模型在 work 里用它指对话
    func num(_ c: ConversationRecord, _ p: MemoryDream.DreamPlan) -> String { p.fresh.firstIndex { $0.id == c.id }.map { String(format: "%02d", $0 + 1) } ?? "?" }

    // —— 假的模型（守规矩的）：写记忆、照新格式写事项（四段）、交回 daily.json（每件事项今天的关键变化、每件要你接着办的一句关键的话）——
    try? "---\nname: prefs-download\ndescription: 下载文件夹按类型分\ntype: feedback\n---\n截图单独放一个文件夹。\n**Why:** 12/6 用户说的\n**How to apply:** 整理下载文件夹时照做\n"
        .write(to: AgentMemory.memoryDir.appendingPathComponent("prefs-download.md"), atomically: true, encoding: .utf8)
    try? "- [下载文件夹](prefs-download.md) — 截图单独放\n- [回复](reply-style.md) — 先说结论，三五句说完\n- [回复长度](short-replies.md) — 不超过五句\n".write(to: AgentMemory.indexURL, atomically: true, encoding: .utf8)
    try? "---\nname: reply-style\ndescription: 回复先说结论，三五句说完\ntype: feedback\n---\n先说结论，三五句说完。\n".write(to: AgentMemory.memoryDir.appendingPathComponent("reply-style.md"), atomically: true, encoding: .utf8)
    try? "---\nname: short-replies\ndescription: 回复不超过五句\ntype: feedback\n---\n不超过五句。\n".write(to: AgentMemory.memoryDir.appendingPathComponent("short-replies.md"), atomically: true, encoding: .utf8)
    try? "- tidy-desk：周五下班前提醒整理桌面（出现 1 次）\n".write(to: AgentMemory.memoryDir.appendingPathComponent("LEARNING.md"), atomically: true, encoding: .utf8)
    try? fm.createDirectory(at: AgentMemory.memoryDir.appendingPathComponent("cases"), withIntermediateDirectories: true)
    try? "对话 \(downloads.id.uuidString)：用户说「截图也单独放一个文件夹」\n".write(to: AgentMemory.memoryDir.appendingPathComponent("cases/2026-12-07-prefs-download.md"), atomically: true, encoding: .utf8)
    try? matterText(title: "给博客换主题", summary: "把个人博客换成更简洁的主题（Mono），顺便修好移动端排版", status: "active",
                    stage: "主题切到了 Mono，首页模板还没改", next: "把首页文章列表改成卡片样式，本地预览后发布", check: "2026-12-09",
                    sources: ["~/Projects/blog（git log、git status）"], convs: [(theme1.id, "12-05「给博客换个主题，要简洁点的」")],
                    progress: ["2026-12-05 你让助手挑主题，选了 Mono；助手在 ~/Projects/blog 里切好了主题，本地预览正常",
                               "2026-12-07 核实（04:41 看 ~/Projects/blog 的 git log）：12/05 21:11 有一次提交「切换到 Mono 主题」，工作区干净"],
                    problem: "旧主题字太小，手机上排版错位，读者反馈看不清",
                    goal: "换成简洁的 Mono 主题，首页改成卡片列表，手机上排版正常，发布上线",
                    approach: "先切到 Mono，再把首页文章列表改成卡片样式，本地预览后发布",
                    outcome: "主题已切到 Mono，字号变大；首页还没改，还没发布")
        .write(to: matters.url("blog-theme"), atomically: true, encoding: .utf8)
    try? matterText(title: "整理下载文件夹", summary: "把下载文件夹按类型分好，截图单独放", status: "active",
                    stage: "建好了图片、安装包、文档三个文件夹，图片已经挪进去", next: "把截图单独放一个文件夹，再挪安装包和文档",
                    sources: ["~/Downloads（ls 看文件夹）"], convs: [(downloads.id, "12-06「把下载文件夹按类型整理一下」")],
                    progress: ["2026-12-06 助手建了三个文件夹、挪好了图片；你又说截图单独放，这一句还没做应用就退出了"],
                    problem: "下载文件夹堆了 212 个文件，找东西要翻半天",
                    goal: "按类型分进几个文件夹，截图单独放，下载文件夹里一眼找得到",
                    approach: "按扩展名建图片、安装包、文档、截图四个文件夹，一类类挪",
                    outcome: "图片 120 个挪好了；截图、安装包、文档还没挪")
        .write(to: matters.url("download-cleanup"), atomically: true, encoding: .utf8)
    try? matterText(title: "约朋友周末去爬山", summary: "和朋友定周末爬山的时间", status: "active", stage: "找好了周六下午、周日上午两个时间",
                    next: "你挑一个时间，助手写消息发给朋友", sources: ["信息里和朋友的对话"],
                    convs: [(weekend.id, "12-06「帮我约朋友周末一起去爬山」")],
                    progress: ["2026-12-06 助手查了日历，你周六下午、周日上午都空，等你挑"],
                    problem: "朋友约了好几次都没定下来",
                    goal: "这周末定一个双方都空的时间，一起去爬山",
                    approach: "先查你的日历找空档，你挑一个，助手写好消息你确认后发",
                    outcome: "还没有结果，卡在你还没挑时间")
        .write(to: matters.url("weekend-hike"), atomically: true, encoding: .utf8)
    let day1JSON = """
    {
      "headline": "下载文件夹整理到一半断了，截图那一步还没做",
      "say": "下载文件夹断在截图那一步，你说一声我接着做完；周末爬山有两个空档等你挑。博客那 3 条评论你说明天再回，其中一条说手机上排版错位，正好是换主题要解决的。",
      "work": [
        {"convs": ["\(num(calendarDone, plan1))"], "title": "把读书会加到日历", "why": "周六晚上有读书会，怕忘了",
         "did": "加进日历：周六 19:30，提前 15 分钟提醒", "choice": "按你说的直接做了", "result": "日历里有了，到时会提醒"},
        {"convs": ["\(num(downloads, plan1))"], "matter": "download-cleanup", "title": "整理下载文件夹", "why": "下载文件夹堆了 212 个文件，找东西要翻半天",
         "did": "按类型建了图片、安装包、文档三个文件夹，图片 120 个挪进去了", "choice": "只挪不删：先分好，你看过再删",
         "result": "图片归好了；截图、安装包、文档还没挪，应用退出断在半路"},
        {"convs": ["\(num(weekend, plan1))"], "matter": "weekend-hike", "title": "找周末爬山的空档", "why": "朋友约了好几次都没定下来",
         "did": "查了日历，找到周六下午、周日上午两个空档", "choice": "先查你的空档再问朋友，免得来回问", "result": "两个时间放在卡片上，等你挑"},
        {"convs": ["\(num(comments, plan1))"], "matter": "blog-theme", "title": "看博客的新评论", "why": "想知道读者这周说了什么",
         "did": "找出 3 条新评论：两条问主题在哪下载，一条说手机上排版错位", "result": "排版错位那条正好是换主题要解决的；回复你说明天再说"},
        {"convs": ["\(num(theme1, plan1))"], "matter": "blog-theme", "title": "挑博客的新主题", "why": "旧主题字太小，手机上排版错位",
         "did": "挑了 Paper、Mono、Lake 三套，切到了你选的 Mono", "choice": "推荐 Mono：字号大、手机上排版好，你也选了它",
         "result": "本地预览正常，字号变大；首页模板还没改"},
        {"convs": ["\(num(translate1, plan1))", "\(num(translate2, plan1))"], "title": "翻译设置页的报错", "why": "设置页弹了一段英文报错看不懂",
         "did": "翻成了「操作没能完成」，说了多半是权限不够", "choice": "推进中", "result": "知道去「隐私与安全性」里打开权限就行"}
      ],
      "items": [
        {"key": "\(key(downloads, plan1))", "verdict": "open", "title": "把下载文件夹按类型整理完", "matter": "download-cleanup",
         "point": "截图那一步还没做应用就退出了，接着做完就整理好了",
         "wanted": "把下载文件夹按类型分好", "quote": "截图也单独放一个文件夹", "quote_at": "12-06 21:35",
         "progress": "建好了图片、安装包、文档三个文件夹，图片 120 个已经挪进去；安装包、文档还在原地", "stopped": "你补了一句「截图也单独放」，还没回答应用就退出了",
         "resume": "回到那份对话，助手先建「截图」文件夹把截图挪进去，再接着挪安装包和文档"},
        {"key": "\(key(weekend, plan1))", "verdict": "open", "title": "挑周末爬山的时间", "matter": "weekend-hike",
         "point": "两个空档等你挑一个，挑了助手就写约朋友的消息",
         "wanted": "约朋友周末去爬山", "quote": "看看周六还是周日", "quote_at": "12-06 19:00",
         "progress": "查了日历，周六下午、周日上午都空，两个时间放在卡片上", "stopped": "等你挑时间",
         "resume": "回到那份对话在卡片上挑一个，助手写好消息给你确认再发"},
        {"key": "\(key(comments, plan1))", "verdict": "open", "title": "回复博客的 3 条新评论", "matter": "blog-theme",
         "point": "3 条评论还没回，其中一条说手机上排版错位，正好是换主题要解决的",
         "wanted": "看看博客新评论", "quote": "回复的事明天再说吧", "quote_at": "12-06 22:03",
         "progress": "找到 3 条：两条问主题在哪下载，一条说移动端排版错位", "stopped": "你说明天再回",
         "resume": "回到那份对话，助手按三条评论各写一段回复草稿给你挑"},
        {"key": "\(key(translate1, plan1))", "verdict": "done", "title": "翻译设置页的报错", "evidence": "10 分钟后在另一份对话里翻完了，还给了怎么解决",
         "evidence_conversation": "\(translate2.id.uuidString)"}
      ],
      "checks": [{"matter": "blog-theme", "where": "~/Projects/blog 的 git log", "found": "12/05 有一次提交「切换到 Mono 主题」，工作区干净", "ok": true}],
      "memory": [{"file": "prefs-download.md", "change": "新记", "what": "整理下载文件夹时截图单独放一个文件夹", "why": "12/6 你说「截图也单独放一个文件夹」", "convs": ["\(num(downloads, plan1))"]},
                 {"file": "short-replies.md", "change": "升级", "what": "回复不超过五句，从候选升成记忆", "why": "第二次说了：「翻译太长了，三五句就够」", "convs": ["\(num(translate2, plan1))"]},
                 {"file": "tidy-desk", "change": "候选", "what": "周五下班前提醒整理桌面", "why": "根据对话更新"}],
      "skills": []
    }
    """
    try? day1JSON.write(to: dir1.appendingPathComponent("daily.json"), atomically: true, encoding: .utf8)
    let uses1: [DreamToolUse] = [
        DreamToolUse(kind: .read, title: "读取 \(root.path)/matters/INDEX.md"),
        DreamToolUse(kind: .execute, title: "运行 cat", detail: "cat > \(root.path)/memory/prefs-download.md <<'EOF'\nopen 的那一步放最后\nEOF"),
        DreamToolUse(kind: .execute, title: "运行 git log", detail: "git -C ~/Projects/blog log --oneline -5"),
        DreamToolUse(kind: .execute, title: "运行 git status", detail: "git -C ~/Projects/blog status --short"),
    ]
    let scope1 = DreamScope(allowed: [AgentMemory.memoryDir.path, matters.dir.path, AgentMemory.draftsDir.path, reports.dailyDir.path, reports.weeklyDir.path, dir1.path],
                            root: root.path)
    let repairs1 = MemoryDream.repairMatters(before: before1, fresh: plan1.fresh, store: matters)
    let after1 = matters.snapshot()
    let m1 = MemoryDream.measure(stamp: "day1", base: base1, drafts: drafts1, before: before1, after: after1, matters: matters, uses: uses1,
                                 scope: scope1, digests: prep1.written, earlier: prep1.earlier)
    let d1 = MemoryDream.deliver(plan: plan1, output: day1JSON, before: before1, after: after1, stats: m1.stats, memoryFiles: m1.memoryFiles,
                                 drafts: m1.drafts, undo: m1.undo, session: "session-day1", agent: .claude, state: state, history: history1,
                                 store: reports, budget: DreamBudget(), withoutAgent: false, now: now1, repairs: repairs1, beforeSave: { true })
    state = d1.state
    dump("day1", reports: reports, name: d1.name, raw: d1.raw, matters: matters)
    eq(d1.problems, [], "第一天日报自检通过（结构、和卡片对得上）")
    eq(AICardProtocol.split(d1.raw).prose.trimmingCharacters(in: .whitespacesAndNewlines),
       "下载文件夹断在截图那一步，你说一声我接着做完；周末爬山有两个空档等你挑。博客那 3 条评论你说明天再回，其中一条说手机上排版错位，正好是换主题要解决的。",
       "守规矩的模型写的那几句：照用")
    try? AICardProtocol.split(d1.raw).prose.write(to: out.appendingPathComponent("day1/say.txt"), atomically: true, encoding: .utf8)
    eq(repairs1, [], "守规矩的那一轮：没什么要补的")
    check(d1.record != nil && state.pendingReport == d1.record, "存成对话记录、等用户回来打开")
    eq(m1.stats.memories, 3, "改了 3 条记忆（新记、更新、升上来）")
    if let card = (try? JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("day1/cards.json")))) as? [[String: Any]],
       let mem = card.first(where: { ($0["id"] as? String) == DreamCardID.memory }),
       let data = try? JSONSerialization.data(withJSONObject: mem, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
        try? data.write(to: out.appendingPathComponent("day1/memory-card.json"))
    }
    // 记忆的改动：每处一条，讲清三样；reply-style 模型漏了 → TapKite 补（没有证据文件：没有说明原因）
    eq(d1.report.memory.map(\.change), ["新记", "更新", "从候选升上来", "进了候选"], "四处改动各一条")
    eq(d1.report.memory.first?.conversations.map(\.id), [downloads.id], "依据的对话")
    check(d1.markdown.contains("1. 新记「下载文件夹按类型分」（prefs-download.md）：整理下载文件夹时截图单独放一个文件夹。为什么：12/6 你说「截图也单独放一个文件夹」。来自：12-06 21:30「把下载文件夹按类型整理一下」[看那次对话]"),
          "文档里那一条：改了什么、为什么、来自哪次（能点）")
    check(d1.report.notes.contains { $0.hasPrefix("记忆的改动：reply-style.md 整理时没交代") }, "漏了的补上、记一笔")
    eq(m1.stats.looks, ["~/Projects/blog（git log）", "~/Projects/blog（git status）"], "查了哪些地方")
    eq(m1.stats.outward, [], "heredoc 写记忆不算对外")
    let md1 = d1.markdown
    check(md1.contains("### 1. 把下载文件夹按类型整理完\n截图那一步还没做应用就退出了") && md1.contains("你补了一句「截图也单独放」"), "日报里先一句关键的话，再写前因后果")
    check(md1.contains("- 翻译设置页的报错：10 分钟后在另一份对话里翻完了"), "办完的带依据")
    check(md1.contains("### 整理下载文件夹（事项 · 新记下的 · 进行中）\n现在：建好了图片、安装包、文档三个文件夹，图片已经挪进去；下一步：把截图单独放一个文件夹，再挪安装包和文档（matters/download-cleanup.md · [接着聊这件](tapkite://matter-chat/download-cleanup)）\n\n#### 1. 整理下载文件夹\n- 因为什么：下载文件夹堆了 212 个文件"),
          "按事项分组：组头一行现在 / 下一步，下面是今天做的那件的四样")
    check(md1.contains("[接着聊](tapkite://conversation/\(downloads.id.uuidString)) · 还没完，见「要你接着办的」第 1 件\n"), "还没完的那件指向要你接着办的那件")
    check(md1.contains("### 其它\n\n#### 5. 把读书会加到日历\n"), "不属于事项的归「其它」；组按要你接着办的先后排，每件连着编号")
    check(md1.contains("#### 6. 翻译设置页的报错\n- 因为什么：设置页弹了一段英文报错看不懂\n- 做了什么：翻成了「操作没能完成」，说了多半是权限不够\n- 结果和收益：知道去「隐私与安全性」里打开权限就行\n- 对话：12-06 15:00「把设置页上这段英文报错翻译一下」[接着聊]"),
          "两份对话合成一件；取舍写成空话的不显示那一行")
    check(d1.report.notes.contains { $0.contains("「翻译设置页的报错」：没写或写成空话的有 为什么这么做") }, "空话记进明细")
    check(!md1.contains("遇到的问题："), "事项整体的四段不在日报里重复")
    eq(d1.report.work.count, 6, "今天做了 6 件（7 份对话，两份合成一件）")
    eq(d1.report.todo.map(\.action), [.resume, .decide, .chat], "三件：中断的接着办、等拍板的去拍板、说明天再回的接着聊")
    check(md1.contains("### 1. 把下载文件夹按类型整理完\n") && md1.contains("- 点「接着办」：助手回到原来那份对话自己接着做，右上角会出现它的圆点：助手先建「截图」文件夹把截图挪进去，再接着挪安装包和文档\n"),
          "接着办那一行说的是真会发生的事")
    check(md1.contains("- 点「去拍板」：打开那份对话，那张卡就在眼前，你定了它接着做：在卡片上挑一个，助手写好消息给你确认再发\n"), "去拍板")
    eq(DreamReportText.consistency(md1, meta: reports.load(.daily, d1.name)!.meta), [], "文档和元信息对得上")
    eq(d1.report.todo.map(\.reviewed), d1.report.todo.map { $0.title != "把下载文件夹按类型整理完" && $0.title != "挑周末爬山的时间" && $0.title != "回复博客的 3 条新评论" ? false : true }, "细看过的 / 按记录的分得清")
    let doneCount1 = d1.report.done.count

    // —— 第二天：12/8（周二）4:30 ——
    // 新对话：12/7 那几份（换主题被停掉、订酒店满房、随口一问、PDF）+ 12/7 晚上：回到下载那份对话做完了；又问了一次周末
    var downloadsDone = downloads
    downloadsDone.turns += [ConversationTurn(role: .assistant, text: "截图单独放进「截图」文件夹了，安装包和文档也挪好了，下载文件夹现在只剩 4 个文件夹。", date: when(7, 21, 2))]
    downloadsDone.updated = when(7, 21, 2)
    let weekend2 = story("信息", [(.user, "周末爬山那件，帮我问问朋友周六下午行不行", when(7, 21, 30), [], nil),
                                 (.assistant, "消息写好了：「周六下午一起去爬山吗？两点在山脚集合。」要我发出去吗？", when(7, 21, 31), [], nil)])
    save([downloadsDone, weekend2])
    Thread.sleep(forTimeInterval: 0.5)       // 第一天那份日报记录在后台写盘
    let history2 = History(dir: historyDir)
    let now2 = when(8, 4, 30)
    let plan2 = MemoryDream.plan(all: history2.conversations, state: state, matters: matters.list(), now: now2, budget: DreamBudget(), reports: reports)
    let dir2 = out.appendingPathComponent("day2/run", isDirectory: true)
    let prep2 = MemoryDream.prepare(plan2, dir: dir2, all: history2.conversations)
    let prompt2 = MemoryDream.prompt(dir: dir2.path, plan: plan2, budget: DreamBudget())
    try? prompt2.write(to: out.appendingPathComponent("day2/prompt.txt"), atomically: true, encoding: .utf8)
    print("    第二天：新对话 \(plan2.fresh.count) 份、细看 \(plan2.reviewed.count) 件：" + plan2.keyed.map { "\($0.key)「\($0.item.conv.title.prefix(12))」" }.joined(separator: " "))
    print("    （第二天的提示语 \(prompt2.count) 字符）")
    check(!plan2.keyed.contains { $0.item.conv.id == translate1.id }, "第一天判断办完了的（翻译）：第二天不再带")
    check(!plan2.keyed.contains { $0.item.conv.id == downloads.id }, "下载那件做完了：事实不再成立，不带")
    let base2 = AgentMemory.commit("整理前快照 day2") ?? AgentMemory.git("rev-parse", "--short", "HEAD").out
    let before2 = matters.snapshot()
    // 假的模型（漏了标记、把办完的漏报）：下载那件办完了却没改事项；订酒店漏了判断；换主题判断还要接着办；周末那件说办完了但没给依据；
    // 周末那件事项改了却没交回今天的关键变化
    var t = (try? String(contentsOf: matters.url("blog-theme"), encoding: .utf8)) ?? ""
    t = t.replacingOccurrences(of: "## 相关对话\n", with: "## 相关对话\n- \(theme2.id.uuidString) 12-07「接着改博客首页模板」\n")
    t += "- 2026-12-07 你让助手把首页文章列表改成卡片样式，改到一半你停掉了\n- 2026-12-08 核实（04:38 看 ~/Projects/blog 的 git status）：index.html 改了一半没提交\n"
    t = t.replacingOccurrences(of: "stage: 主题切到了 Mono，首页模板还没改", with: "stage: 首页模板改了一半（没提交）")
        .replacingOccurrences(of: "主题已切到 Mono，字号变大；首页还没改，还没发布", with: "主题已切到 Mono，字号变大；首页卡片样式改了一半（没提交），还没发布")
    try? t.write(to: matters.url("blog-theme"), atomically: true, encoding: .utf8)
    var w = (try? String(contentsOf: matters.url("weekend-hike"), encoding: .utf8)) ?? ""
    w = w.replacingOccurrences(of: "stage: 找好了周六下午、周日上午两个时间", with: "stage: 定了周六下午，消息写好了还没发")
        .replacingOccurrences(of: "next: 你挑一个时间，助手写消息发给朋友", with: "next: 你确认后把约朋友的消息发出去")
        .replacingOccurrences(of: "还没有结果，卡在你还没挑时间", with: "时间定在周六下午，消息写好了还没发，朋友还不知道")
    w += "- 2026-12-07 你选了周六下午，助手写好了约朋友的消息，等你说发\n"
    try? w.write(to: matters.url("weekend-hike"), atomically: true, encoding: .utf8)
    let day2JSON = """
    {"headline": "博客首页改了一半停下了",
     "work": [
       {"convs": ["\(num(hotelTrip, plan2))"], "title": "订 12/12 的酒店", "why": "12/12 要出门，想住离车站近的",
        "did": "找到一家离车站 300 米的，你点了「订这家」", "result": "没订成：满房了，重试了两次"},
       {"convs": ["\(num(theme2, plan2))"], "matter": "blog-theme", "title": "把博客首页改成卡片样式", "why": "换了 Mono 主题，首页文章列表还是旧样子",
        "did": "开始改 index.html 的文章列表，改到一半你停掉了", "choice": "按你说的直接做了", "result": "index.html 改了一半，没提交"},
       {"convs": ["\(num(downloadsDone, plan2))"], "matter": "download-cleanup", "title": "把下载文件夹整理完", "why": "上次截图那一步还没做应用就退出了",
        "did": "截图单独放进「截图」文件夹，安装包和文档也挪好了", "choice": "进展顺利", "result": "下载文件夹只剩 4 个文件夹，一眼找得到"},
       {"convs": ["\(num(weekend2, plan2))"], "matter": "weekend-hike", "title": "写约朋友爬山的消息", "why": "你定了周六下午，要问朋友行不行",
        "choice": "先写好给你看，你说发再发"}
     ],
     "items": [
       {"key": "\(key(theme2, plan2))", "verdict": "open", "title": "把博客首页文章列表改成卡片样式", "matter": "blog-theme",
        "point": "改了一半被你停掉，接着改完就能本地预览、发布",
        "wanted": "首页文章列表换成卡片样式", "quote": "接着改博客首页模板，把文章列表换成卡片样式", "quote_at": "12-07 20:00",
        "progress": "index.html 改了一半，没提交", "stopped": "你中途停掉了", "resume": "回到那份对话，助手从 index.html 改到的地方接着改，改完本地预览给你看"},
       {"key": "\(key(weekend2, plan2))", "verdict": "done", "title": "约朋友周六下午爬山", "evidence": "应该发了吧"}
     ],
     "checks": [{"matter": "blog-theme", "where": "~/Projects/blog 的 git status", "found": "index.html 改了一半没提交", "ok": true},
                {"matter": "weekend-hike", "where": "信息里和朋友的对话", "found": "要打开信息应用才能看，没查", "ok": false}],
     "memory": [], "skills": []}
    """
    try? day2JSON.write(to: dir2.appendingPathComponent("daily.json"), atomically: true, encoding: .utf8)
    let uses2: [DreamToolUse] = [DreamToolUse(kind: .execute, title: "运行 git status", detail: "git -C ~/Projects/blog status --short"),
                                 DreamToolUse(kind: .execute, title: "运行 osascript", detail: "osascript -e 'tell application \"Messages\" to activate'", denied: true)]
    let scope2 = DreamScope(allowed: scope1.allowed.dropLast() + [dir2.path], root: root.path)
    let repairs2 = MemoryDream.repairMatters(before: before2, fresh: plan2.fresh, store: matters)
    let after2 = matters.snapshot()
    let m2 = MemoryDream.measure(stamp: "day2", base: base2, drafts: MemoryDream.draftSnapshot(), before: before2, after: after2, matters: matters,
                                 uses: uses2, scope: scope2, digests: prep2.written, earlier: prep2.earlier)
    let d2 = MemoryDream.deliver(plan: plan2, output: day2JSON, before: before2, after: after2, stats: m2.stats, memoryFiles: m2.memoryFiles,
                                 drafts: m2.drafts, undo: m2.undo, session: "session-day2", agent: .claude, state: state, history: history2,
                                 store: reports, budget: DreamBudget(), withoutAgent: false, now: now2, repairs: repairs2, beforeSave: { true })
    state = d2.state
    dump("day2", reports: reports, name: d2.name, raw: d2.raw, matters: matters)
    let md2 = d2.markdown
    eq(d2.problems, [], "第二天日报自检通过")
    // 对话卡片上那几句：这一轮模型没写，用 TapKite 按事实拼的；同一天守规矩的模型会写成什么样，也过一遍把关、存在一起比
    let say2 = AICardProtocol.split(d2.raw).prose.trimmingCharacters(in: .whitespacesAndNewlines)
    eq(say2, MemoryDream.fallbackSay(d2.report), "没写：用兜底的句子")
    check(!say2.contains("~/tapkite") && !say2.contains("份对话") && !say2.contains("**") && !say2.contains("要你动手："), "兜底的不念路径、不报计数、不是带小标题的条目")
    let modelSay2 = "博客首页改到一半被你停了，你说一声我接着改完；周末爬山还等你挑时间。订 12/12 的酒店满房了，要你换一家。有一步我没让它做：它想打开信息 App，不在整理该做的事里。"
    eq(MemoryDream.sayProblem(modelSay2), nil, "守规矩的那一版过得了把关")
    try? ("守规矩的模型写的：\n" + modelSay2 + "\n\nTapKite 兜底拼的（这一轮实际用的）：\n" + say2 + "\n")
        .write(to: out.appendingPathComponent("day2/say.txt"), atomically: true, encoding: .utf8)
    // 开头几行：要你动手的点名、最大的进展、卡着的
    let head2 = md2.components(separatedBy: "\n").prefix(10).joined(separator: "\n")
    check(head2.contains("**要你动手**：「把博客首页文章列表改成卡片样式」"), "前 10 行点名要你动手的")
    check(head2.contains("**今天最大的进展**："), "前 10 行说今天最大的进展")
    check(head2.contains("**卡着的**：「订 12/12 的酒店，离车站近的」点了「订这家」没办成：满房了"), "前 10 行说卡着的")
    check(md2.contains("### 4. 订 12/12 的酒店，离车站近的\n点了「订这家」没办成：满房了\n"), "按记录列的那件：关键的话去掉卡片名，只留按了什么、为什么没成")
    check(md2.contains("### 给博客换主题（事项 · 进行中）\n现在：首页模板改了一半（没提交）；下一步：把首页文章列表改成卡片样式，本地预览后发布（matters/blog-theme.md"),
          "组头：事项现在到哪、下一步")
    check(md2.contains("[接着聊](tapkite://conversation/\(theme2.id.uuidString)) · 还没完，见「要你接着办的」第 1 件"), "还没完的那件指向要你接着办的第 1 件")
    check(md2.contains("12/7 那份日报你还没打开"), "第一天的没看：第二天取代它，并说出来")
    check(!md2.contains("翻译设置页的报错"), "翻译那件只在它办完的那一份日报里出现过一次")
    // 周末那件（助手最后在问要不要发）说办完了但没依据：判断不算；它只有字面线索、以前也没列过 → 先不列，下一轮接着看
    check(!d2.report.todo.contains { $0.conversation == weekend2.id }, "周末那件说办完了但没依据：不算，只有字面线索的先不列")
    check(!d2.report.todo.contains { $0.title.hasPrefix("这段介绍") }, "助手最后问了一句、没交回判断的：先不列（今天做了什么里照样有它）")
    check(d2.report.notes.contains { $0.contains("先不列，下一轮接着看") }, "运行明细里说了收起来的")
    check(md2.contains("### 1. 把博客首页文章列表改成卡片样式\n改了一半被你停掉"), "这一轮写了四样的排第一，先一句关键的话")
    check(md2.contains(". 挑周末爬山的时间\n两个空档等你挑一个") && md2.contains("昨天提过，之后没有新进展"),
          "昨天列过、今天没交回判断的：照昨天写的（标题、关键的话、四样），用用户的话说之后没动")
    check(d2.report.notes.contains { $0.contains("照 12/7 写的（之后这份对话没有新进展）") }, "照哪天写的只进明细")
    check(md2.contains(". 回复博客的 3 条新评论\n") && md2.contains("属于事项：给博客换主题"), "昨天写的标题和事项沿用")
    check(visibleText(md2).range(of: #"[0-9A-F]{8}-[0-9A-F]{4}-"#, options: .regularExpression) == nil, "日报文档看得见的字里不摆对话 id（只在链接地址里）")
    check(md2.contains(". 订 12/12 的酒店，离车站近的\n"), "订酒店漏了判断：按记录列着")
    check(d2.report.notes.contains { $0.contains("说办完了 / 不用接着办但没给依据，不算") && $0.contains("没交回判断") }, "运行明细说清了哪些没认")
    check(md2.contains("有 1 步没让它做"), "拦下的写在文档里")
    check(d2.report.notes.contains { $0.contains("核实了 2 件事项") && $0.contains("约朋友周末去爬山（没查到）") }, "没查到的如实记进明细")
    check(md2.contains("去看了 2 件事项现在的样子（1 件没查到）"), "文档里一句话说核实了几件、几件没查到")
    // 今天做了什么：漏写的兜底不编（做了什么用对话最后的结论，另外两样不显示），没归进哪件的对话各补一件
    check(md2.contains("#### 3. 写约朋友爬山的消息\n- 因为什么：你定了周六下午，要问朋友行不行\n- 做了什么：助手最后说：「消息写好了：「周六下午一起去爬山吗？两点在山脚集合。」要我发出去吗？」\n- 为什么这么做：先写好给你看，你说发再发\n- 对话："),
          "做了什么没写：用对话最后的结论；结果没写不显示")
    check(md2.contains("#### 6. 把这份 PDF 转成文字\n- 因为什么：12-07 14:00 你说：「把这份 PDF 转成文字」\n- 做了什么：助手最后说：「转好了，存在 ~/tapkite/work/notes.txt。」\n- 对话："),
          "没归进哪件的对话：按记录补一件，只写因为什么、做了什么")
    check(d2.report.notes.contains { $0.contains("2 份新对话没归进哪件") }, "明细里记一笔")
    check(md2.contains("#### 2. 把下载文件夹整理完\n- 因为什么：上次截图那一步还没做应用就退出了\n- 做了什么：截图单独放进「截图」文件夹，安装包和文档也挪好了\n- 结果和收益："), "取舍写成空话的不显示")
    // 下载那件：对话里做完了，模型却没改事项文件（漏报）：组头不写改之前的「现在 / 下一步」（会和下面做完了对不上），只留入口
    check(md2.contains("### 整理下载文件夹（事项 · 进行中）\nmatters/download-cleanup.md · [接着聊这件](tapkite://matter-chat/download-cleanup)\n\n#### 2. 把下载文件夹整理完"),
          "事项文件没改：组头只留入口")
    check(d2.report.notes.contains { $0.contains("事项「整理下载文件夹」今天有对话归到它，但事项文件没改") }, "明细里记一笔")
    check(head2.contains("**今天最大的进展**：「把下载文件夹整理完」下载文件夹只剩 4 个文件夹，一眼找得到（今天一共做了 6 件）"), "最大的进展：今天做成的那件，说出结果")
    eq(DreamReportText.consistency(md2, meta: reports.load(.daily, d2.name)!.meta), [], "文档和元信息对得上")
    // 内部说法：文档和卡片里都没有
    for word in internalWords {
        check(!visibleText(md2).contains(word), "文档里没有「\(word)」")
        check(!AICardProtocol.split(d2.raw).prose.contains(word), "对话卡片的结论里没有「\(word)」")
    }
    let cards2 = AICardProtocol.split(d2.raw).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
    for c in cards2 {
        let text = ([c.title, c.note ?? "", c.body ?? ""] + c.kv.flatMap { [$0.key, $0.value] } + c.rows.flatMap { [$0.title, $0.sub ?? ""] }).joined(separator: "\n")
        for word in internalWords where text.contains(word) { check(false, "卡片「\(c.title)」里有内部说法「\(word)」") }
    }
    let works2 = cards2.filter { $0.id.hasPrefix(DreamCardID.workPrefix) }
    eq(works2.map(\.title), ["把博客首页改成卡片样式", "把下载文件夹整理完", "订 12/12 的酒店"], "最要紧的 3 件上卡：和要你接着办的有关的、做成了的")
    check(works2.allSatisfy { $0.kv.allSatisfy { $0.value.count <= 61 } }, "每样一两行，过长截断")
    eq(works2.first?.actions.map(\.url), [AICardProtocol.conversationLink(theme2.id), AICardProtocol.matterLink("blog-theme")], "接着聊、看这件")
    eq(cards2.first { $0.id == DreamCardID.report }?.rows.first { $0.title == "今天做了 6 件" }?.sub, "先列 3 件，还有 3 件在日报里", "多的写清先列几件、还有几件在日报里")
    let todo2 = cards2.filter { $0.id.hasPrefix(DreamCardID.todoPrefix) }
    eq(todo2.first?.actions.map(\.title), ["接着办", "打开对话", "不用了"], "停掉的那件：接着办")
    eq(todo2.first { $0.title.hasPrefix("订 12/12") }?.actions.map(\.title), ["接着办", "打开对话", "不用了"], "交回没成功的：接着办（助手重试）")
    // 下载那件：模型没把事项改成办完（漏报），TapKite 也不替它说办完了——事项照旧在「在跟」里，但「要你接着办的」里不再有（对话里做完了）
    check(!d2.report.todo.contains { $0.conversation == downloads.id }, "做完了的不再列成要你接着办")
    check(!d2.report.tracking.contains { $0.id == "download-cleanup" } && d2.report.groups.contains { $0.matter == "download-cleanup" && $0.stage.isEmpty },
          "事项没更新：今天做的那件照样列在它下面，组头不说错（模型漏报的代价是事项文件晚一天更新）")
    eq(reports.list().filter { $0.meta.kind == .daily }.count, 2, "两份日报都在")
    print("    第一天：要你接着办 \(d1.report.todo.count) 件、今天做了 \(d1.report.work.count) 件、办完 \(doneCount1) 件；第二天：要你接着办 \(d2.report.todo.count) 件、今天做了 \(d2.report.work.count) 件、办完 \(d2.report.done.count) 件")

    // —— 12/13（周日）晚上：用户在日报的事项卡上点「接着聊这件」（给博客换主题），把首页改完了 ——
    let themeNow = matters.matter("blog-theme")!
    let chat = story("终端", [(.user, MatterChat.opening(themeNow, file: matters.url("blog-theme").path), when(13, 20), [], nil),
                             (.assistant, "读了事项文件：首页卡片样式改了一半。你想从首页接着改，还是先回那 3 条评论？", when(13, 20, 1), [], nil),
                             (.user, "先把首页改完", when(13, 20, 2), [], nil),
                             (.assistant, "首页文章列表改成卡片样式了，手机上排版也正常，本地预览没问题；还没发布。", when(13, 20, 20), [], nil)])
    save([chat])
    Thread.sleep(forTimeInterval: 0.5)
    let history3 = History(dir: historyDir)

    // —— 第三天（下周一 12/14）：处理接着聊的那份对话，出 W50 周报 ——
    let now3 = when(14, 4, 30)
    let plan3 = MemoryDream.plan(all: history3.conversations, state: state, matters: matters.list(), now: now3, budget: DreamBudget(), reports: reports)
    eq(plan3.weekly?.name, "2026-W50", "下周一出这一周（W50）的周报")
    check(plan3.fresh.contains { $0.id == chat.id }, "接着聊的那份对话是新对话")
    let dir3 = out.appendingPathComponent("week/run", isDirectory: true)
    let prep3 = MemoryDream.prepare(plan3, dir: dir3, all: history3.conversations)
    try? MemoryDream.prompt(dir: dir3.path, plan: plan3, budget: DreamBudget()).write(to: out.appendingPathComponent("week/prompt.txt"), atomically: true, encoding: .utf8)
    let digest3 = (try? String(contentsOf: dir3.appendingPathComponent("01.md"), encoding: .utf8)) ?? ""
    check(digest3.contains("接着聊的事项：blog-theme"), "摘录里写明是接着聊哪件的")
    let before3 = matters.snapshot()
    // 假的模型：把进展记回 blog-theme，但忘了把对话 id 加进「相关对话」，重写时还丢了「想做到什么样」一段；换主题那件判断办完了（依据是接着聊的那份对话）
    var t3 = (try? String(contentsOf: matters.url("blog-theme"), encoding: .utf8)) ?? ""
    t3 = t3.replacingOccurrences(of: "## 想做到什么样\n换成简洁的 Mono 主题，首页改成卡片列表，手机上排版正常，发布上线\n\n", with: "")
        .replacingOccurrences(of: "stage: 首页模板改了一半（没提交）", with: "stage: 首页改好了，本地预览正常，还没发布")
        .replacingOccurrences(of: "next: 把首页文章列表改成卡片样式，本地预览后发布", with: "next: 发布上线，再回那 3 条评论")
        .replacingOccurrences(of: "主题已切到 Mono，字号变大；首页卡片样式改了一半（没提交），还没发布", with: "首页改成卡片列表，手机上排版正常，字号变大；还没发布")
    t3 += "- 2026-12-13 你从日报点「接着聊这件」，助手把首页文章列表改成卡片样式，手机上排版正常，本地预览没问题；还没发布\n"
    try? t3.write(to: matters.url("blog-theme"), atomically: true, encoding: .utf8)
    let day3JSON = """
    {"headline": "博客首页改好了，就差发布",
     "work": [{"convs": ["01"], "matter": "blog-theme", "title": "把博客首页改完", "why": "首页卡片样式上次改了一半被停掉",
               "did": "文章列表改成卡片样式，手机上的排版也调好了", "choice": "先改首页、评论之后再回：你说先把首页改完",
               "result": "本地预览正常，就差发布"}],
     "items": [{"key": "\(key(theme2, plan3))", "verdict": "done", "title": "把博客首页文章列表改成卡片样式", "matter": "blog-theme",
                "evidence": "12/13 接着聊这件时改完了，本地预览正常", "evidence_conversation": "\(chat.id.uuidString)"}],
     "checks": [], "memory": [], "skills": []}
    """
    try? day3JSON.write(to: dir3.appendingPathComponent("daily.json"), atomically: true, encoding: .utf8)
    let repairs3 = MemoryDream.repairMatters(before: before3, fresh: plan3.fresh, store: matters)
    let after3 = matters.snapshot()
    check(after3["blog-theme"]?.conversations.contains(chat.id) == true, "接着聊的对话补进了相关对话")
    eq(after3["blog-theme"]?.goal, "换成简洁的 Mono 主题，首页改成卡片列表，手机上排版正常，发布上线", "写丢的那一段沿用上一次的")
    eq(repairs3.count, 2, "运行明细里两笔：\(repairs3)")
    let d3 = MemoryDream.deliver(plan: plan3, output: day3JSON, before: before3, after: after3, stats: DreamStats(digests: prep3.written, memories: 0), memoryFiles: [],
                                 drafts: [:], undo: nil, session: "session-day3", agent: .claude, state: state, history: history3, store: reports,
                                 budget: DreamBudget(), withoutAgent: false, now: now3, repairs: repairs3, beforeSave: { true })
    dump("week", reports: reports, name: d3.name, raw: d3.raw, matters: matters)
    let weekly = (try? String(contentsOf: reports.markdownURL(.weekly, "2026-W50"), encoding: .utf8)) ?? ""
    try? weekly.write(to: out.appendingPathComponent("week/weekly.md"), atomically: true, encoding: .utf8)
    eq(d3.problems, [], "周一的日报和周报自检通过")
    check(d3.report.done.contains { $0.title == "把博客首页文章列表改成卡片样式" }, "换主题那件：接着聊的对话里办完了，进「办完的」")
    check(d3.report.notes.contains { $0.contains("记进了事项 blog-theme 的相关对话") } && !d3.markdown.contains("相关对话"), "补的那两笔只在明细里")
    check(d3.markdown.contains("### 给博客换主题（事项 · 进行中）\n现在：首页改好了，本地预览正常，还没发布；下一步：发布上线，再回那 3 条评论") && d3.markdown.contains("#### 把博客首页改完\n"),
          "接着聊的那次归回这件事项")
    eq(DreamReportText.validate(weekly, kind: .weekly), [], "周报结构对")
    check(weekly.contains("给博客换主题（进行中）") && weekly.contains("## 这一周的日报（2 份）"), "周报由这一周的日报和事项汇成")
    check(weekly.contains("- 结果和收益：这一周才记下这件，现在「首页改成卡片列表，手机上排版正常，字号变大；还没发布」"), "周报的结果和收益：从哪到哪")
    check(weekly.contains("- 因为什么：换了 Mono 主题，首页文章列表还是旧样子\n- 做了什么：\n  1. 把博客首页改成卡片样式\n  2. 把博客首页改完\n"),
          "这一周的因为什么、做了什么：12/7 起的工作（12/5、12/6 的归上一周），周日那件在周一这一份日报里也算进来")
    check(weekly.contains("- 为什么这么做：先改首页、评论之后再回：你说先把首页改完"), "关键的取舍：不是「照你说的做」的那句")
    check(weekly.contains("[接着聊](tapkite://conversation/\(chat.id.uuidString))") && weekly.contains("[接着聊这件](tapkite://matter-chat/blog-theme)"), "每次对话能接着聊、整件能接着聊")
    check(weekly.contains("## 零散的事（3 件）") && weekly.contains("\n1. 订 12/12 的酒店：没订成：满房了，重试了两次"), "零散的事一组，一件一行带序号")
    check(weekly.contains("整理下载文件夹（进行中）\n- 因为什么：上次截图那一步还没做应用就退出了\n- 做了什么：把下载文件夹整理完\n"),
          "跨天接着做的对话（12/6 开始、12/7 做完）按做完那天归这一周")
    check(visibleText(weekly).range(of: #"[0-9A-F]{8}-[0-9A-F]{4}-"#, options: .regularExpression) == nil, "周报看得见的字里不摆对话 id")
    check(!d3.markdown.contains("【接着聊事项") && !weekly.contains("【接着聊事项"), "日报、周报里提到那份对话时不带事项 id 的标记")
    check(d3.raw.contains("tapkite://weekly/2026-W50") && d3.raw.contains("tapkite://matter-chat/blog-theme"), "卡片上有周报入口、每件事项能接着聊")
    for word in internalWords { check(!visibleText(weekly).contains(word), "周报里没有「\(word)」") }
    eq(d3.state.lastWeekly, "2026-W50", "记下出过了")
    print("    产物在 \(out.path)/day1、day2、week（提示语、run/ 里的材料和 daily.json、meta.json、daily.md、cards.txt、cards.json、matters/、week/weekly.md）")
}

section("「不用了」的撤销：去掉不再提醒，下一轮照常列出来，列上过的时间留着") {
    let c = waiting("等朋友回消息确认周末的安排", 1.5)
    let other = waiting("给博客换主题", 1.5)
    let shown = shownLastNight([c, other])
    let marks = MemoryDream.dismissing(MemoryDream.dismissing(shown, c, now: today.addingTimeInterval(-0.5 * day)), other, now: today.addingTimeInterval(-0.4 * day))
    eq(MemoryDream.openItems([c, other], marks: marks, since: lastNight, now: today), [], "两件都点了「不用了」：都不带")
    let undone = MemoryDream.undismissing(marks, c.id)
    eq(undone[c.id.uuidString]?.dismissed, nil, "撤销的那件：不用了去掉")
    eq(undone[c.id.uuidString]?.shown, lastNight, "列上过的时间留着")
    eq(undone[other.id.uuidString], marks[other.id.uuidString], "另一件不动")
    let items = MemoryDream.openItems([c, other], marks: undone, since: lastNight, now: today)
    eq(ids(items), [c.id], "下一轮照常列出来")
    eq(items.first.map { MemoryDream.carryLabel(shown: $0.shown!, now: today) }, "昨天提过", "卡上照样写「昨天提过」")
    eq(MemoryDream.nextMarks(undone, all: [c, other], displayed: items, held: [], verdicts: [:], now: today)[c.id.uuidString]?.dismissed, nil,
       "列上以后的记账：还是没有不用了")
    // 走实例上的入口（main.swift 收到 tapkite://undismiss 调的）：对话记录从注入的 History 里找，不碰用户真的记录
    do {
        try? FileManager.default.removeItem(at: MemoryDream.stateURL)
        defer { try? FileManager.default.removeItem(at: MemoryDream.stateURL) }
        let h = History(dir: nil)
        let d = MemoryDream()
        d.history = { h }
        let id = h.startConversation(agent: "Claude Code", app: nil, scene: nil, fieldText: nil, question: "给博客换主题")!
        h.appendTurn(id, ConversationTurn(role: .assistant, text: "挑一个。"))
        check(d.dismiss(id) && MemoryDream.readState().carry?[id.uuidString]?.dismissed != nil, "点「不用了」：记上")
        check(d.undismiss(id) && MemoryDream.readState().carry?[id.uuidString]?.dismissed == nil, "撤销：去掉")
        check(!d.undismiss(UUID()), "记录不在了的：返回 false")
    }
    eq(MemoryDream.undismissing(shown, c.id), shown, "没点过不用了的：不动")
    eq(MemoryDream.undismissing(marks, UUID()), marks, "记账里没有的：不动")
    // 只有字面线索的（「回头再说」）：撤销后也照常带上（记账还在，算列上过）
    let promised = dated(conv([user("这个回头再说"), ai("好的。")]), 3)
    let pm = MemoryDream.dismissing(shownLastNight([promised]), promised, now: today.addingTimeInterval(-0.5 * day))
    eq(MemoryDream.openItems([promised], marks: pm, since: lastNight, now: today), [], "点了不用了：不带")
    eq(ids(MemoryDream.openItems([promised], marks: MemoryDream.undismissing(pm, promised.id), since: lastNight, now: today)), [promised.id],
       "撤销了：又带上")
}

// MARK: - 14. 其它项目的进展（别的 Agent 在别的项目里做了什么）

/// 造的一份会话：每轮（你说的、Agent 最后的回复），一轮十分钟
func extSession(_ agent: String, _ rounds: [(String, String?)], start: Date, ending: AgentEnding = .done, branch: String? = "main") -> AgentSessionLog {
    let rs = rounds.enumerated().map { i, r in
        AgentRound(at: start.addingTimeInterval(Double(i) * 600), input: r.0, reply: r.1, replyAt: r.1 == nil ? nil : start.addingTimeInterval(Double(i) * 600 + 120),
                   interrupted: ending == .interrupted && i == rounds.count - 1, unfinished: r.1 == nil || (ending != .done && i == rounds.count - 1))
    }
    return AgentSessionLog(agent: agent, file: "/x/\(UUID().uuidString)", session: nil, cwd: "/x", branch: branch, rounds: rs, totalRounds: rs.count,
                           ending: ending, bytes: 0, endOffset: 0)
}

func extProject(_ name: String, _ sessions: [AgentSessionLog], git: Bool = true) -> AgentProjectExcerpt {
    AgentProjectExcerpt(key: "", root: "/Users/me/Projects/\(name)", name: name, isGit: git, sessions: sessions)
}

/// 一轮扫描的结果（造的）：照给的先后编号、像扫描那样给前几个 git 仓库标「可以查证」、按预算出摘录
func extActivity(_ ps: [AgentProjectExcerpt], skipped: [String] = [], since: Date = lastNight, until: Date = today) -> AgentActivity {
    var ps = ps
    for i in ps.indices { ps[i].key = "P\(i + 1)" }
    for i in ps.indices.filter({ ps[$0].isGit }).prefix(AgentExcerptLimits().verify) { ps[i].verify = true }
    return AgentActivity(since: since, until: until, projects: AgentScan.budgeted(ps, limits: AgentExcerptLimits(), calendar: .current),
                         skipped: skipped.map { AgentSkippedProject(root: "/Users/me/\($0)", name: $0, sessions: 1) })
}

let ccA = AgentSessions.claudeCode, cxA = AgentSessions.codex
let extBlog = extProject("blog", [extSession(ccA, [("把首页文章列表改成卡片样式", "改好了，本地预览正常。"), ("手机上字号再大一点", "改大了一号，手机上不挤了。")],
                                             start: lastNight.addingTimeInterval(3600 * 14))])
let extDownloads = extProject("downloads-tidy", [extSession(cxA, [("把下载文件夹按类型整理一下", "分好了 4 个文件夹，截图单独放了。")],
                                                            start: lastNight.addingTimeInterval(3600 * 15))], git: false)
let extHike = extProject("hike-notes", [extSession(ccA, [("整理爬山路线的笔记", "理好了三条。"), ("再加一条夜爬的", nil)], start: lastNight.addingTimeInterval(3600 * 16),
                                                   ending: .interrupted)])
let extPhotos = extProject("photo-sorter", [extSession(ccA, [("按拍摄日期把照片分文件夹", nil)], start: lastNight.addingTimeInterval(3600 * 17), ending: .noReply)])

/// 可在读到指定文件时撤回，不依赖线程运行快慢。
private final class LocalDreamSource: AgentSessionSource {
    let id = AgentSessions.claudeCode, name = "本地示例"
    var enumerations = 0, heads = 0, reads = 0
    let cwd: String, file: URL
    var onHead: () -> Void = {}
    var onRead: () -> Void = {}
    var progress: Progress?
    init(cwd: String, file: URL) { self.cwd = cwd; self.file = file }
    func observing(_ progress: Progress) -> AgentSessionSource { self.progress = progress; return self }
    func files(modifiedSince: Date) -> [URL] {
        enumerations += 1
        return [file, file, file]
    }
    func head(_ file: URL) -> AgentSessionHead? {
        heads += 1
        onHead()
        return AgentSessionHead(cwd: cwd)
    }
    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog? {
        reads += 1
        onRead()
        return AgentSessionLog(agent: id, file: file.path, session: nil, cwd: cwd, branch: nil, rounds: [],
                               totalRounds: 0, ending: .done, bytes: 3, endOffset: 3)
    }
}

/// 只实现本轮整理的消息、权限与关闭回调。不会创建真实会话。
private final class LocalDreamSession: DreamSession {
    let id = UUID().uuidString
    var onEvent: ((AgentEvent) -> Void)?
    var onPermission: ((AgentPermissionRequest, @escaping (String?) -> Void) -> Void)?
    var prompts: [String] = []
    var cancels = 0, closes = 0, forgets = 0
    var cleanup: [String] = []
    /// 做完时自己交回一份最小的日报（测「日报没交回」时关掉，由测试自己写）
    var writesReport = true
    func send(_ text: String, images: [String]) { prompts.append(text) }
    func cancel() { cancels += 1 }
    func close() { closes += 1; cleanup.append("close") }
    func forgetDream() { forgets += 1; cleanup.append("forget") }
    /// 这一轮的临时目录（提示语里「第 6 步 写 <目录>/daily.json」那一句）
    var runDirectory: String? {
        prompts.first.flatMap { $0.firstMatch(of: #/第 6 步 写 (.+)\/daily\.json/#) }.map { String($0.1) }
    }
    /// 做完：没写过日报的先交回一份最小的（日报没交回算没正常结束），再结束这一轮
    func finish() {
        if writesReport, let dir = runDirectory, !FileManager.default.fileExists(atPath: dir + "/daily.json") {
            try? "{\"items\":[]}".write(toFile: dir + "/daily.json", atomically: true, encoding: .utf8)
        }
        onEvent?(.message("本地测试已完成"))
        onEvent?(.turnEnded(stopReason: "end_turn"))
    }
}

/// 借用下方全流程的自造会话文件，独立保存整理状态、输入对话和报告。
private func checkDreamAccess(_ source: AgentScan) {
    let suite = "TAPKITE-DreamAccess-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let oldDefaults = AgentSessionsConfig.defaults, oldCheck = DreamPreflight.check
    let oldRoot = AgentMemory.root, oldMatters = MatterStore.shared, oldReports = ReportStore.shared
    let oldStart = MemorySourceHooks.dreamWillStart, oldEnd = MemorySourceHooks.dreamDidEnd
    defer {
        DreamPreflight.check = oldCheck
        AgentSessionsConfig.defaults = oldDefaults
        defaults.removePersistentDomain(forName: suite)
        AgentMemory.root = oldRoot
        MatterStore.shared = oldMatters
        ReportStore.shared = oldReports
        MemorySourceHooks.dreamWillStart = oldStart
        MemorySourceHooks.dreamDidEnd = oldEnd
    }
    let root = tempDir("automatic")
    AgentMemory.root = root
    AgentMemory.ensureLayout()
    MatterStore.shared = MatterStore(dir: root.appendingPathComponent("matters"))
    MatterStore.shared.ensureLayout()
    ReportStore.shared = ReportStore(root: root)
    AgentSessionsConfig.defaults = defaults
    AgentSessionsConfig.save(source.config)
    let now = when(9, 9)
    let history = History(dir: nil)
    let original = history.startConversation(agent: "示例", app: nil, scene: nil, fieldText: nil, question: "写一份读书笔记")!
    history.setSession(original, backend: "claude", sessionId: "old-fixture")
    history.appendTurn(original, ConversationTurn(role: .assistant, text: "已经写完。"))
    let oldRecord = history.conversation(original)
    var prior = MemoryDream.State()
    prior.watermark = when(8, 9)
    prior.externalSince = when(8, 9)
    MemoryDream.writeState(prior)
    let priorData = try? Data(contentsOf: MemoryDream.stateURL)
    let old = ReportMeta(kind: .daily, name: "2026-12-08", date: when(8, 9), conversation: nil, session: nil,
                         headline: "上次报告", summary: "保留", stats: DreamStats(), notes: [])
    ReportStore.shared.save(markdown: "原来的日报", meta: old)

    var eligible = true, mainOnly = true, includeProjects = false, revokeOnDelivery = false
    var changeOnDelivery: (() -> Void)?
    var scans = 0, loads = 0, started = 0, ended = 0, preflights = 0, created = 0
    var preflight: ((String?) -> Void)?
    var opening: ((Result<DreamSession, Error>) -> Void)?
    var directory: ACPPrivateDirectory?
    MemorySourceHooks.dreamWillStart = { started += 1 }
    MemorySourceHooks.dreamDidEnd = { _, _, _, _, _ in ended += 1 }
    let dream = MemoryDream()
    dream.budget.maxNudges = 0 // 这一组只测准入和撤回，做完检查和追问另有测试
    var notices: [String] = []
    let stopped = "其它项目的范围已更改，已停止本轮整理"
    dream.notify = { [weak dream] text in
        if text == stopped { check(dream?.manualRunStoppedForScope == true, "发出提示前已标明手动取消") }
        notices.append(text)
    }
    dream.clock = { now }
    dream.woke(at: now.addingTimeInterval(-DreamSchedule.missedGrace - 1))
    dream.idleProbe = { 2 }
    dream.isScreenLocked = { false }
    dream.history = {
        loads += 1
        if revokeOnDelivery { eligible = false }
        changeOnDelivery?()
        return history
    }
    dream.agent = { .claude }
    var scanInput = source
    dream.agentScan = { scans += 1; return includeProjects ? scanInput : nil }
    dream.gitCheck = { nil }
    DreamPreflight.check = { _, done in preflights += 1; preflight = done }
    var keepSession: Bool?
    dream.openSession = { _, dir, keep, done in created += 1; directory = dir; keepSession = keep; opening = done }
    func awaitIdle(_ test: () -> Bool) {
        let end = Date().addingTimeInterval(5)
        while !test() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(test(), "异步回调已完成")
    }
    func unchanged(_ stage: String, manual: Bool = false) {
        check(!dream.running, "\(stage) 释放运行标志")
        eq(dream.manualRunStoppedForScope, manual, "\(stage) 仅手动撤回时隐藏通用结束提示")
        eq(notices, manual ? [stopped] : [], "\(stage) 只在手动撤回时提示一次")
        notices.removeAll()
        eq(dream.revision, 0, "\(stage) 不更新报告界面")
        eq(try? Data(contentsOf: MemoryDream.stateURL), priorData, "\(stage) 未耗补跑、未动水位与失败次数")
        eq(history.conversation(original), oldRecord, "\(stage) 保留原始记录")
        eq(history.conversations.count, 1, "\(stage) 没有新对话")
        eq(ReportStore.shared.list().map(\.meta.name), [old.name], "\(stage) 没有新报告")
        eq(ReportStore.shared.readMarkdown(.daily, old.name), "原来的日报", "\(stage) 保留旧报告")
        eq(ended, started, "\(stage) 来源账本已收尾")
    }
    func firePreflight(_ error: String? = nil) {
        let respond = preflight
        preflight = nil
        check(respond != nil, "到达预检")
        respond?(error)
    }
    func replySession(_ session: LocalDreamSession) {
        let respond = opening
        opening = nil
        check(respond != nil, "到达建会话")
        respond?(.success(session))
    }

    dream.tick()
    dream.run(manual: false, catchUp: true)
    eq(scans, 0, "未配置准入条件时，调度与直接调用均不扫描")
    eligible = false
    defaults.set(true, forKey: "keepHistory")
    dream.canRunAutomatic = {
        mainOnly = mainOnly && Thread.isMainThread
        return eligible && defaults.bool(forKey: "keepHistory")
    }
    dream.tick()
    dream.run(manual: false)
    check(scans == 0 && loads == 0 && preflights == 0, "引导中不扫描、不读历史、不预检")
    unchanged("引导中")
    eligible = true
    includeProjects = true
    dream.tick()
    check(dream.running && scans == 1, "允许时按原补跑机制触发")
    eligible = false
    awaitIdle { !dream.running }
    check(loads == 0 && preflights == 0, "扫描后已关闭，不读历史、不预检")
    unchanged("扫描中撤回")
    includeProjects = false
    eligible = true
    dream.gitCheck = { eligible = false; return "本地模拟检查失败" }
    dream.run(manual: false, catchUp: true)
    check(preflights == 0, "同步检查期间关闭不再预检")
    unchanged("同步检查中撤回")
    dream.gitCheck = { nil }
    for why: String? in [nil, "迟到的错误"] {
        eligible = true
        dream.run(manual: false, catchUp: true)
        eligible = false
        firePreflight(why)
        eq(created, 0, "预检回调不能绕过关闭")
        unchanged("等待预检")
    }
    eligible = true
    dream.run(manual: false, catchUp: true)
    eligible = false
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
    eligible = true
    firePreflight()
    check(opening == nil, "预检期间关闭再开启不复用旧一轮")
    unchanged("预检期间关闭再开启")
    dream.run(manual: false, catchUp: true)
    defaults.set(false, forKey: "keepHistory")
    defaults.set(true, forKey: "keepHistory")
    firePreflight()
    check(opening == nil, "实际偏好通知期间先关闭再开启，不复用旧预检")
    unchanged("保留历史一度关闭")
    eligible = true
    includeProjects = true
    dream.run(manual: false, catchUp: true)
    AgentSessionsConfig.save(source.config.turningOff())
    AgentSessionsConfig.save(source.config)
    awaitIdle { !dream.running }
    check(preflight == nil && opening == nil, "扫描期间项目关闭再开启不复用旧摘录")
    unchanged("扫描时项目范围一度关闭")

    let file = root.appendingPathComponent("local.jsonl")
    try? String(repeating: "{}\n", count: 10000).write(to: file, atomically: true, encoding: .utf8)
    let probe = LocalDreamSource(cwd: source.config.projects[0], file: file)
    let other = LocalDreamSource(cwd: probe.cwd, file: file)
    let initial = AgentSessionsConfig().limitingInitialSelection(through: now)
    AgentSessionsConfig.save(initial)
    scanInput.config = initial
    scanInput.sources = [probe, other]
    probe.onHead = {
        DispatchQueue.main.sync {
            eligible = false
            NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        }
    }
    dream.run(manual: false, catchUp: true)
    awaitIdle { !dream.running }
    check(probe.heads == 1 && probe.reads == 0 && other.enumerations == 0, "首次发现时撤回，不再读下一文件和来源")
    eq(AgentSessionsConfig.load(), initial, "不把未完成的发现保存为首次选择")
    unchanged("首次发现中撤回")
    eligible = true
    AgentSessionsConfig.save(source.config)
    scanInput.config = source.config
    let marks = AgentMarkStore(url: root.appendingPathComponent("test-marks.json"))
    marks.save()
    let priorMarks = try? Data(contentsOf: marks.url)
    scanInput.marks = marks
    probe.onHead = {}
    probe.onRead = {
        if probe.reads == 2 {
            DispatchQueue.main.sync { AgentSessionsConfig.save(source.config.setting(project: probe.cwd, on: false)) }
        }
    }
    dream.run(manual: false, catchUp: true)
    awaitIdle { !dream.running }
    probe.onRead = {}
    check(probe.reads == 2 && other.enumerations == 0, "读第二份文件时撤回，不再继续第三份和下个来源")
    eq(AgentSessionsConfig.load(), source.config.setting(project: probe.cwd, on: false), "保留用户刚改的项目偏好")
    check(marks.marks.isEmpty && priorMarks != nil && (try? Data(contentsOf: marks.url)) == priorMarks, "不提交未读完一批的续读位置")
    unchanged("读到一半撤回")
    // 手动路径也要中止读文件。撤回后立即重新选中，不能再读取本轮剩下的文件。
    AgentSessionsConfig.save(source.config)
    let manualProbe = LocalDreamSource(cwd: probe.cwd, file: file)
    scanInput.sources = [manualProbe, other]
    manualProbe.onRead = {
        DispatchQueue.main.sync {
            AgentSessionsConfig.save(source.config.setting(agent: ccA, on: false))
            AgentSessionsConfig.save(source.config)
        }
    }
    dream.run(manual: true)
    awaitIdle { !dream.running }
    check(manualProbe.progress?.isCancelled == true && manualProbe.reads == 1 && other.enumerations == 0, "手动扫描读到一半取消来源，立即停读")
    check(marks.marks.isEmpty && (try? Data(contentsOf: marks.url)) == priorMarks, "手动撤回不动扫描位置")
    check(preflight == nil && opening == nil, "手动扫描撤回后不再预检、不建会话")
    unchanged("手动扫描中取消又重选来源", manual: true)
    let progress = Progress.discreteProgress(totalUnitCount: 1)
    if let reader = AgentLineReader(path: file.path, from: 0, maxLine: 16384, chunk: 4096) {
        _ = reader.forEachLine(deadline: .distantFuture, progress: progress) { _ in
            if !progress.isCancelled { progress.cancel() }
            return true
        }
        eq(reader.bytesRead, 4096, "正在读的文件到下个缓冲块停止")
    } else { check(false, "创建本地读文件用例") }
    for sessionSource in source.sources {
        let cancelled = sessionSource.observing(progress)
        check(cancelled.files(modifiedSince: when(8, 9)).isEmpty, "取消后不继续枚举 \(sessionSource.name) 目录")
    }
    scanInput = source
    AgentSessionsConfig.save(source.config)
    includeProjects = false
    dream.run(manual: false, catchUp: true)
    firePreflight()
    eligible = false
    let early = LocalDreamSession()
    replySession(early)
    check(early.prompts.isEmpty && early.closes == 1 && early.forgets == 1, "建好后撤回，关闭并释放未发送的会话")
    check(directory?.isValid == false, "移除本轮私有临时材料")
    unchanged("等待会话")
    eligible = true
    dream.run(manual: false, catchUp: true)
    firePreflight()
    eligible = false
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
    unchanged("建会话途中收到关闭")
    eligible = true
    let late = LocalDreamSession()
    replySession(late)
    check(late.prompts.isEmpty && late.closes == 1 && late.forgets == 1, "迟到创建成功不会重发，只释放一次")
    unchanged("迟到的建会话回调")
    var attempts = 0
    eligible = true
    check(dream.sendIfAllowed(nil, manual: false) { attempts += 1 }, "通过时才发首条")
    eligible = false
    check(!dream.sendIfAllowed(nil, manual: false) { attempts += 1 }, "再次发起也查当前授权")
    eq(attempts, 1, "未发送第二条")

    includeProjects = true
    let config = source.config
    let expanded = config.setting(project: root.appendingPathComponent("未参与本轮").path, on: true)
    let removed = config.setting(project: config.projects[0], on: false)
    AgentSessionsConfig.save(config)
    dream.run(manual: true)
    awaitIdle { preflight != nil }
    let stalePreflight = preflight
    preflight = nil
    AgentSessionsConfig.save(removed)
    AgentSessionsConfig.save(config)
    unchanged("手动等待预检时取消又重选项目", manual: true)
    dream.run(manual: true)
    awaitIdle { preflight != nil }
    stalePreflight?(nil)
    check(dream.running && !dream.manualRunStoppedForScope && opening == nil, "迟到的预检成功没有释放或启动新会话")
    AgentSessionsConfig.save(config.turningOff())
    AgentSessionsConfig.save(config)
    firePreflight("迟到的错误")
    check(opening == nil, "不按重选范围复用预检前的摘录")
    unchanged("手动预检时总开关先关再开", manual: true)

    dream.run(manual: true)
    awaitIdle { preflight != nil }
    firePreflight()
    let staleOpening = opening
    opening = nil
    check(staleOpening != nil && directory?.isValid == true, "手动建会话前已有本轮私有目录")
    eq(directory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.paths[0]) }, [], "未确认权限时还没有写入其它项目摘录")
    AgentSessionsConfig.save(removed)
    AgentSessionsConfig.save(config)
    check(directory?.isValid == false, "撤回后不用等建会话完成就清理摘录")
    unchanged("手动等待建会话时缩小范围", manual: true)

    let changes = [config.turningOff(), config.setting(agent: ccA, on: false),
                   config.setting(project: config.projects[0], on: false)]
    var delayed = staleOpening
    for (manual, changed) in [false, true].flatMap({ mode in changes.map { (mode, $0) } }) {
        eligible = true
        AgentSessionsConfig.save(config)
        dream.run(manual: manual)
        AgentSessionsConfig.save(expanded)
        awaitIdle { preflight != nil }
        AgentSessionsConfig.save(config)
        firePreflight()
        let session = LocalDreamSession()
        replySession(session)
        check(session.prompts.count == 1 && session.prompts[0].contains("agents.md"), "获得授权时附带项目摘录")
        check(keepSession == true && !dream.manualRunStoppedForScope, "新一轮恢复正常保留和提示状态")
        if let reply = delayed {
            let stale = LocalDreamSession()
            reply(.success(stale))
            delayed = nil
            check(stale.prompts.isEmpty && stale.cleanup == ["close", "forget"], "迟到建会话成功时只清理旧会话")
            check(dream.running && session.cleanup.isEmpty && session.cancels == 0, "旧会话不会误关当前会话")
        }
        AgentSessionsConfig.save(expanded)
        AgentSessionsConfig.save(config)
        eq(session.cancels, 0, "新增范围、取消本轮未纳入的项目不打断")
        if let dir = directory?.paths.first {
            check(FileManager.default.fileExists(atPath: dir + "/agents.md"), "本轮的摘录在撤回前可用")
            try? "{\"headline\":\"撤回的草稿\"}".write(toFile: dir + "/daily.json", atomically: true, encoding: .utf8)
        }
        let change = AgentMemory.memoryDir.appendingPathComponent("已写入的改动.md")
        try? session.id.write(to: change, atomically: true, encoding: .utf8)
        AgentSessionsConfig.save(changed)
        check(dream.running && session.cancels == 1 && session.closes == 0, "撤回后先请求停止，不提前提交")
        eq(notices, manual ? [stopped] : [], "不等后端确认就提示手动停止")
        check(directory.map { !FileManager.default.fileExists(atPath: $0.paths[0] + "/agents.md") } == true, "等待取消期间已移除本轮摘录")
        AgentSessionsConfig.save(config)
        let permission = AgentPermissionRequest(title: "本地读取", detail: nil, kind: .read, options: [("yes", "允许", "allow_once")])
        var replies: [String?] = []
        session.onPermission?(permission) { replies.append($0) }
        eq(replies, [nil], "撤销后迟到的请求被拒，重新开启不能复活旧会话")
        session.finish()
        session.finish()
        check(session.cancels == 1 && session.closes == 1 && session.forgets == 1, "迟到成功也只回收一次")
        eq(try? String(contentsOf: change, encoding: .utf8), session.id, "已经发生的记忆改动不回滚")
        check(directory?.isValid == false, "已回收本轮摘录")
        unchanged("在途撤销项目范围", manual: manual)
    }
    dream.run(manual: true)
    awaitIdle { preflight != nil }
    firePreflight()
    let atSave = LocalDreamSession()
    replySession(atSave)
    changeOnDelivery = {
        AgentSessionsConfig.save(removed)
        AgentSessionsConfig.save(config)
    }
    atSave.finish()
    changeOnDelivery = nil
    eq(atSave.cleanup, ["close", "forget"], "手动收尾时发生撤回，仅释放本轮会话")
    unchanged("手动交付前范围先缩小再恢复", manual: true)
    includeProjects = false
    dream.run(manual: false)
    firePreflight()
    let active = LocalDreamSession()
    replySession(active)
    eligible = false
    DispatchQueue.global().async {
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
    }
    awaitIdle { active.cancels == 1 }
    active.finish()
    unchanged("其它线程通知关闭")
    check(mainOnly, "准入判断始终在主线程")
    eligible = true
    dream.run(manual: false)
    firePreflight()
    let publishing = LocalDreamSession()
    replySession(publishing)
    revokeOnDelivery = true
    publishing.finish()
    revokeOnDelivery = false
    check(!eligible && publishing.forgets == 1, "准备落盘时撤回也释放会话")
    unchanged("发布前撤销")
    // 没有纳入任何其它项目时，关闭该节或自动整理都不应影响手动整理。
    includeProjects = true
    scanInput.sources = []
    dream.run(manual: true)
    awaitIdle { preflight != nil }
    AgentSessionsConfig.save(config.turningOff())
    firePreflight()
    let manual = LocalDreamSession()
    replySession(manual)
    eq(manual.prompts.count, 1, "手动操作仍能发送")
    manual.finish()
    check(!dream.running && manual.cancels == 0 && manual.cleanup == ["close"], "手动整理正常结束，保留可续聊会话")
    check(notices.isEmpty && !dream.manualRunStoppedForScope, "没有纳入其它项目时，关闭该节不提示取消")
    check(dream.revision == 1 && ReportStore.shared.list().count > 1, "只有成功交付的报告更新界面")

    includeProjects = false
    MemoryDream.writeState(prior)
    eligible = true
    dream.run(manual: false, catchUp: true)
    firePreflight()
    eq(MemoryDream.readState().catchUp, nil, "未发出前不占用补跑")
    let success = LocalDreamSession()
    replySession(success)
    eq(MemoryDream.readState().catchUp, DreamSchedule.dayString(now, .current), "首条发出后记作已补跑")
    success.finish()
    check(success.prompts.count == 1 && success.closes == 1 && success.cancels == 0, "符合条件时自动补跑成功")
    check(!dream.running && dream.revision == 2, "完成后释放并更新报告")

    // 只扩大选择时正常完成。已发布卡片被打开之后再改设置，不回头取消已经结束的轮次。
    MemoryDream.writeState(prior)
    includeProjects = true
    scanInput = source
    AgentSessionsConfig.save(config)
    dream.openReport = { _ in AgentSessionsConfig.save(removed) }
    dream.run(manual: true)
    awaitIdle { preflight != nil }
    AgentSessionsConfig.save(expanded)
    firePreflight()
    let expandedRun = LocalDreamSession()
    replySession(expandedRun)
    eligible = false
    NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
    expandedRun.finish()
    let expandedReport = ReportStore.shared.list().first { $0.meta.session == expandedRun.id }
    eq(Set(expandedReport?.meta.projects?.map(\.root) ?? []), Set(config.projects), "扩选后仍只发布本轮实际摘录的项目")
    check(dream.revision == 3 && notices.isEmpty && expandedRun.cancels == 0 && expandedRun.cleanup == ["close"], "单关自动整理不打断手动，发布后不会补发取消提示")
    eq(ended, started, "所有来源账本操作配对")
}

section("手动整理中开关保存记录，仍保留日报和周报，仅清理没有对话记录的专用会话") {
    let oldRoot = AgentMemory.root, oldMatters = MatterStore.shared, oldReports = ReportStore.shared
    let oldCheck = DreamPreflight.check
    // 只在当前进程中临时覆盖设置，不写用户的持久偏好。
    let defaults = UserDefaults.standard
    let domain = UserDefaults.argumentDomain
    let original = defaults.volatileDomain(forName: domain)
    defer {
        defaults.setVolatileDomain(original, forName: domain)
        DreamPreflight.check = oldCheck
        AgentMemory.root = oldRoot
        MatterStore.shared = oldMatters
        ReportStore.shared = oldReports
    }
    func setHistory(_ enabled: Bool) {
        var values = original
        values["keepHistory"] = enabled
        defaults.setVolatileDomain(values, forName: domain)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        eq(Settings.shared.keepHistory, enabled, "仅本进程的保存开关")
    }
    let root = tempDir("retention")
    AgentMemory.root = root
    AgentMemory.ensureLayout()
    MatterStore.shared = MatterStore(dir: root.appendingPathComponent("matters"))
    MatterStore.shared.ensureLayout()
    let matter = MatterStore.shared.url("fixture")
    let originalMatter = matterText(title: "约朋友周末见面", status: "waiting", waiting: "等回信", sources: ["本地样例"],
                                    progress: ["2026-12-08 发了邀请"])
    try? originalMatter.write(to: matter, atomically: true, encoding: .utf8)
    let history = History(dir: nil)
    let old = history.startConversation(agent: "示例", app: nil, scene: nil, fieldText: nil, question: "写一份读书笔记")!
    history.setSession(old, backend: "claude", sessionId: "old-session")
    history.onForgetSession = { _, _ in check(false, "不删除历史对话的会话") }
    let oldRecord = history.conversation(old)
    let now = when(14, 9)
    let dream = MemoryDream()
    dream.budget.maxNudges = 0 // 这一组只测记录保存开关，做完检查和追问另有测试
    dream.clock = { now }
    dream.agentScan = { nil }
    dream.agent = { .claude }
    dream.gitCheck = { nil }
    dream.canRunAutomatic = { check(false, "手动整理不查自动整理开关"); return false }
    dream.idleProbe = { 0 }
    dream.isScreenLocked = { false }
    DreamPreflight.check = { _, done in done(nil) }
    var notices: [String] = [], opened: [UUID] = []
    dream.notify = { notices.append($0) }
    dream.openReport = { opened.append($0) }

    func run(_ start: Bool, then changes: [Bool], saves: Bool) {
        setHistory(start)
        ReportStore.shared = ReportStore(root: tempDir("retention-reports"))
        MemoryDream.writeState(MemoryDream.State())
        let session = LocalDreamSession()
        let count = history.conversations.count, revision = dream.revision
        notices.removeAll()
        opened.removeAll()
        var directory: ACPPrivateDirectory?
        var finishing = false
        dream.history = { [weak dream] in
            if finishing { eq(dream?.manualHistoryPaused, !saves, "报告收尾期间仍遵守本轮记录设置") }
            return history
        }
        dream.openSession = { _, dir, keep, reply in
            directory = dir
            eq(keep, start, "按本轮的保存设置新建会话")
            reply(.success(session))
        }
        dream.run(manual: true)
        for change in changes { setHistory(change) }
        check(session.prompts.count == 1 && session.cancels == 0 && dream.running, "只改保存开关不取消手动整理")
        eq(dream.manualHistoryPaused, !saves, "设置页能区分当前轮与下一轮是否保留记录")
        finishing = true
        session.finish()
        session.finish()
        let reports = ReportStore.shared.list().map(\.meta)
        eq(reports.map(\.kind), [.daily, .weekly], "本地日报及周报保留")
        eq(history.conversation(old), oldRecord, "历史会话原样保留")
        eq(try? String(contentsOf: matter, encoding: .utf8), originalMatter, "独立事项原样保留")
        check(!dream.running && dream.revision == revision + 1 && MemoryDream.readState().attempts == nil, "只完成一次，不安排重试")
        check(!dream.manualHistoryPaused, "整理结束后清除本轮暂停提示")
        eq(session.cleanup, start && !saves ? ["close", "forget"] : ["close"], "临时会话只关闭，原定保留却没存记录的额外清理一次")
        if saves {
            check(notices.isEmpty && opened.count == 1 && history.conversations.count == count + 1, "正常保留时打开卡片")
            check(reports.allSatisfy { $0.conversation == opened.first && $0.session == session.id }, "记录与两份元信息指向同一会话")
            eq(opened.first.flatMap(history.conversation)?.sessionId, session.id, "正常保留的会话可续聊")
        } else {
            check(notices.count == 1 && notices[0].contains("日报写好了") && opened.isEmpty, "没保存时只提示文档位置，不开卡片")
            eq(history.conversations.count, count, "没有新增本机对话")
            check(reports.allSatisfy { $0.conversation == nil && $0.session == nil }, "两份元信息都不保留不可续聊的会话编号")
            check(directory?.isValid == false, "不留本轮临时摘录和草稿")
        }
    }
    run(false, then: [], saves: false)
    run(false, then: [true], saves: false)
    run(true, then: [false], saves: false)
    run(true, then: [false, true], saves: false)
    run(true, then: [], saves: true)
}


section("等待会话期间缩小范围，发送前丢弃整份摘录；每轮单独的私有目录，结束只清理这一份摘录") {
    let suite = "tapkite-dream-scope-\(UUID().uuidString)"
    let ud = UserDefaults(suiteName: suite)!
    AgentSessionsConfig.defaults = ud
    defer { ud.removePersistentDomain(forName: suite); AgentSessionsConfig.defaults = .standard }
    let dream = MemoryDream()
    let activity = extActivity([extBlog, extDownloads])
    let selected = AgentSessionsConfig().turningOn(discovered: activity.projects.map(\.root), now: today)
    var sent = 0
    for changed in [selected.turningOff(), selected.setting(agent: cxA, on: false), selected.setting(project: extBlog.root, on: false)] {
        AgentSessionsConfig.save(selected)
        check(activity.permitted(by: AgentSessionsConfig.load()), "开始等会话时仍允许")
        AgentSessionsConfig.save(changed)
        check(!dream.sendIfAllowed(activity, manual: true) { sent += 1 }, "会话建好时发现范围缩小，取消发送")
    }
    eq(sent, 0, "不发送含有刚取消的项目或来源的提示语")
    AgentSessionsConfig.save(selected)
    check(dream.sendIfAllowed(activity, manual: true) { sent += 1 } && sent == 1, "范围没变时正常发送一次")

    let fm = FileManager.default
    guard let first = try? MemoryDream.makeRunDirectory(stamp: "test"),
          let second = try? MemoryDream.makeRunDirectory(stamp: "test") else { check(false, "创建临时目录"); return }
    defer { try? fm.removeItem(at: first); try? fm.removeItem(at: second) }
    check(first != second, "相同时间戳的两轮目录也不共用")
    func mode(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }
    eq(mode(first), 0o700, "本轮目录只允许当前用户访问")
    let plan = MemoryDream.plan(all: [], state: .init(), matters: [], now: today, budget: DreamBudget(), reports: nil, external: activity)
    check(MemoryDream.prepare(plan, dir: first, all: []).agentsReady, "准备本轮摘录")
    let file = first.appendingPathComponent(MemoryDream.agentsFile)
    eq(mode(file), 0o600, "摘录文件只允许当前用户读写")
    check(!fm.fileExists(atPath: second.appendingPathComponent(MemoryDream.agentsFile).path), "另一轮没有旧摘录")
    MemoryDream.discardAgentsFile(in: first)
    check(!fm.fileExists(atPath: file.path) && fm.fileExists(atPath: first.appendingPathComponent("pending.md").path), "只清理本轮摘录")

    guard let grant = ACPPrivateDirectory(first) else { check(false, "本轮私有目录有效"); return }
    let scoped = MemoryDream.scope(privateDirectory: grant)
    check(grant.paths.contains(first.path) && grant.paths.allSatisfy { $0.hasSuffix("/" + first.lastPathComponent) },
          "Claude 只获准本轮目录，不包含父目录或普通会话临时目录")
    if first.path.hasPrefix("/var/") {
        eq(grant.paths, [first.path, "/private" + first.path], "Claude 同时识别 /var 和 /private/var 别名")
    }
    var meter = CheckMeter()
    func edit(_ path: String) -> DreamPolicy.Answer {
        DreamPolicy.decide(kind: .edit, title: "修改 daily.json", detail: path, scope: scoped, meter: &meter, now: today, budget: DreamBudget())
    }
    for path in grant.paths {
        check(scoped.isOwn(path + "/agents.md"), "读取本轮摘录属于内部操作")
        eq(edit(path + "/daily.json"), .allow, "允许写本轮输出（任一别名）")
        eq(ShellCheck.classify("echo ok > \(path)/daily.json", scope: scoped, cwd: scoped.root), .write, "允许命令写本轮输出")
    }
    check(edit(second.path + "/daily.json") != .allow, "不授予另一轮目录")
    check(edit(first.path + "/../other.json") != .allow, "不授予上级目录")
    let link = first.appendingPathComponent("outside")
    try! fm.createSymbolicLink(at: link, withDestinationURL: second)
    check(ACPPrivateDirectory(link) == nil, "不能将链接本身当成本轮目录授权")
    check(edit(link.path + "/daily.json") != .allow, "不通过本轮目录中的链接跨到其它目录")
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: first.path)
    check(!grant.isValid && edit(first.path + "/daily.json") != .allow, "不再私有时原授权失效")
}

section("其它项目的进展：daily.json 的 projects（编号写成小写、写成项目名的也认；交付到哪一步）") {
    let o = MemoryDream.DreamOutput.parse("""
    {"projects": [{"key": "p1", "did": "首页改成卡片样式", "stopped": "等你看预览", "delivery": "提了合并请求，在等评审", "matter": "blog-theme"},
                  {"project": "hike-notes", "did": "理好了三条路线"}, {"id": "P3"}]}
    """)
    eq(o.projects.map(\.key), ["P1", "", "P3"], "编号（小写的认成大写）")
    eq(o.projects[1].name, "hike-notes", "写成项目名的也认")
    eq(o.projects[0].delivery, "提了合并请求，在等评审", "交付到哪一步")
    eq(o.projects[1].delivery, nil, "没写交付：就是没有")
    eq(o.projects[0].matter, "blog-theme", "属于哪件事项")
    eq(MemoryDream.DreamOutput.parse("{}").projects, [], "没写就是空的")
}

section("其它项目的进展：TapKite 核对（不在摘录里的丢掉、漏写的用最后一轮的回复兜底、空话和带路径的当没写、「停在哪」能凭记录定的 TapKite 定、交付那句只查空话和长短、事项真有的才留）") {
    let act = extActivity([extBlog, extDownloads, extHike, extPhotos])
    var m = Matter(id: "blog-theme", title: "给博客换主题"); m.status = .active
    let long = String(repeating: "很长的交付说明", count: 20)
    let given = MemoryDream.DreamOutput.parse("""
    {"projects": [
      {"key": "P1", "did": "首页文章列表改成卡片样式，手机上的字号也调大了", "stopped": "等你看一眼手机上的预览", "delivery": "提了合并请求，在等评审", "matter": "blog-theme"},
      {"key": "P3", "did": "进展顺利", "stopped": "在等你", "delivery": "推进中"},
      {"key": "P4", "did": "在 ~/Pictures 里跑了 `sort.sh`", "stopped": "等你回复", "delivery": "\(long)", "matter": "nope"},
      {"key": "P9", "did": "不在摘录里的项目"}
    ]}
    """).projects
    var notes: [String] = []
    let ps = MemoryDream.projectItems(given, activity: act, after: ["blog-theme": m], notes: &notes)
    eq(ps.map(\.name), ["blog", "downloads-tidy", "hike-notes", "photo-sorter"], "照摘录的先后；不在摘录里的丢掉")
    eq(ps[0].did, "首页文章列表改成卡片样式，手机上的字号也调大了", "守规矩的照用")
    eq(ps[0].stopped, "等你看一眼手机上的预览", "停在哪：最后一轮回完了的用模型写的")
    eq(ps[0].delivery, "提了合并请求，在等评审", "交付到哪一步：照用（TapKite 不核对真假）")
    eq(ps[0].matter, "blog-theme", "属于事项：事项真有的")
    eq(ps[0].matterTitle, "给博客换主题", "事项的标题")
    eq(ps[1].did, "Agent 最后说：「分好了 4 个文件夹，截图单独放了。」", "没交回：做了什么用最后一轮的回复")
    eq(ps[1].stopped, "最后一轮你说「把下载文件夹按类型整理一下」，Agent 回完了", "没交回：停在哪按最后一轮写")
    eq(ps[1].delivery, nil, "没交回：交付不写（不编）")
    eq(ps[2].did, "你最后说：「再加一条夜爬的」，Agent 没有文字回复", "写成空话：当没写，按最后一轮写")
    eq(ps[2].stopped, "最后一轮你说「再加一条夜爬的」，做到一半被你打断了", "被你打断：TapKite 照记录写，不用模型的「在等你」")
    eq(ps[2].delivery, nil, "交付写成空话：不写")
    check(ps[2].cut && ps[3].cut && !ps[0].cut, "断在半路的标出来")
    eq(ps[3].did, "你最后说：「按拍摄日期把照片分文件夹」，Agent 没有文字回复", "带路径、命令的：当没写")
    eq(ps[3].stopped, "最后一轮你说「按拍摄日期把照片分文件夹」，Agent 没回完就停了", "没回完：TapKite 照记录写")
    eq(ps[3].delivery, nil, "交付太长：不写")
    eq(ps[3].matter, nil, "写的事项不存在：不写")
    for k in ["「downloads-tidy」：整理时没交回这个项目", "「hike-notes」：做了什么写成了空话", "「hike-notes」：交付到哪一步写成了空话，没写",
              "「photo-sorter」：做了什么带了路径或命令", "「photo-sorter」：停在哪按记录写的", "「photo-sorter」：交付到哪一步太长（\(long.count) 字），没写",
              "「photo-sorter」：写的事项「nope」不存在", "交回了不在摘录里的项目「P9」，丢掉了"] {
        check(notes.contains { $0.contains(k) }, "运行明细：\(k)")
    }
    eq(MemoryDream.deliveryProblem("合进了主分支，v1.2 发版了"), nil, "交付：一句实在话照用")
    eq(MemoryDream.deliveryProblem(nil), nil, "交付：没写不算问题（没依据就不写）")
    eq(MemoryDream.projectItems([], activity: nil, after: [:], notes: &notes), [], "关着：没有")
}

section("其它项目的进展：提示语里有外面的活动才出现（关着、没有活动时一个字都不提；改写原来的几处，净增不超过 450 字）；可以查证的并进第 3 步；只有外面的活动也开会话；摘录放进临时目录的 agents.md") {
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    let c = dated(conv([user("给博客换个主题"), ai("挑好了三套。")]), 0.3)
    let all = [c, waiting("约朋友", 3)]
    let act = extActivity([extBlog, extDownloads])
    let off = MemoryDream.prompt(dir: runDir, plan: MemoryDream.plan(all: all, state: s, matters: [], now: today, budget: DreamBudget(), reports: nil), budget: DreamBudget())
    let withPlan = MemoryDream.plan(all: all, state: s, matters: [], now: today, budget: DreamBudget(), reports: nil, external: act)
    let on = MemoryDream.prompt(dir: runDir, plan: withPlan, budget: DreamBudget())
    let quiet = MemoryDream.prompt(dir: runDir, plan: MemoryDream.plan(all: all, state: s, matters: [], now: today, budget: DreamBudget(), reports: nil,
                                                                        external: extActivity([])), budget: DreamBudget())
    eq(quiet, off, "开着、这一轮没有外面的活动：和关着一模一样")
    check(!off.contains("agents.md") && !off.contains("projects") && !off.contains("其它 Agent") && !off.contains("可以查证"), "关着：一个字都不提")
    eq(withPlan.verifiable, 1, "可以查证的项目：blog（下载那个不是 git 仓库）")
    for k in ["- agents.md：用户用其它 Agent 在别的项目里做的事", "用来写 projects；不读原始会话，不据此记记忆", "里面等用户拍板、要跟几天的事可以记进事项",
              "\"asks\": [\"等用户定的事，一件一句\"]", "asks 是 Agent 最后把决定交回给用户、摘录里没见用户回的事", "agents.md 里明显要跟几天的（等用户拍板、等合并 / 发版、等别人）、",
              "- agents.md 里「可以查证」的项目：到它写的目录看交付到哪（提交、合并请求、发版），另给 3 步，查不到凭摘录。",
              "- 严格只读：git 只用 log、status、show、diff、branch、worktree list，gh、glab 只用 view、list，不要 fetch、pull、checkout；",
              "\"projects\": [{\"key\": \"P1\", \"did\": \"做了什么\", \"stopped\": \"停在哪\", \"delivery\": \"交付到哪\"", "projects 照 agents.md 一个项目一条",
              "delivery 有依据才写一句（还在改 / 提交了 / 提了合并请求 / 合了 / 发版了，几个 worktree、分支并行的各到哪），不许猜。"] {
        check(on.contains(k), "提示语里有「\(k)」")
    }
    check(!on.contains("提交数") && !on.contains("git 是 TapKite 查的") && !on.contains("不要进那些目录"), "不再有 TapKite 写 git 那一套的说法、也不再说不许进项目目录")
    let order = ["week.md", "agents.md", "第 1 步 记忆", "第 3 步 只读地核实进度", "worktree list，gh、glab 只用 view、list", "TapKite 会数，缺了会让你接着补。", "「可以查证」", "第 4 步 找过用户的人", "\"work\"", "\"projects\"", "\"items\"", "work 是「今天做了什么」",
                 "projects 照", "memory 每处改动一条"].map { on.range(of: $0)?.lowerBound }
    check(!order.contains(where: { $0 == nil }) && zip(order, order.dropFirst()).allSatisfy { $0.0! < $0.1! }, "写进原来的几处（材料、第 3 步核实、JSON、规矩），不是另起一段")
    check(on.count - off.count <= 620, "净增 \(on.count - off.count) 字，不超过 620（多了「等你定的」和可以据此记事项）")
    print("    （提示语：关着 \(off.count) 字，有其它项目的活动 \(on.count) 字，净增 \(on.count - off.count) 字）")
    // 都不是 git 仓库：没有可以查证的，第 3 步不加那一行
    let plain = MemoryDream.prompt(dir: runDir, plan: MemoryDream.plan(all: all, state: s, matters: [], now: today, budget: DreamBudget(), reports: nil,
                                                                        external: extActivity([extDownloads])), budget: DreamBudget())
    check(plain.contains("- agents.md：") && !plain.contains("「可以查证」") && plain.contains("- 严格只读：git 只用 log、status、show、diff，不要 fetch"),
          "没有可以查证的项目：第 3 步不加那一行、只读那句照旧")
    // 只有外面的活动：也开会话（要模型写做了什么、停在哪）；开着但什么活动都没有、也没别的：不出
    eq(MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil, external: act).mode, .agent,
       "只有其它项目的活动：开会话")
    eq(MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil, external: extActivity([])).mode, .nothing,
       "开着、没有活动、也没别的：不出日报")
    let dir = tempDir("ext-prep")
    _ = MemoryDream.prepare(withPlan, dir: dir, all: all)
    let f = (try? String(contentsOf: dir.appendingPathComponent(MemoryDream.agentsFile), encoding: .utf8)) ?? ""
    check(f.contains("## P1 blog（Claude Code 1 份会话 · ") && f.contains("## P2 downloads-tidy（Codex 1 份会话 · "), "agents.md 放进这一轮的临时目录，按项目分")
    check(f.contains("- 可以查证：项目目录 /Users/me/Projects/blog") && f.contains("- 不是 git 仓库：只凭摘录写"), "可以查证的写明目录；不是 git 仓库的只凭摘录")
    check(f.contains("- 你（") && f.contains("  Agent：改大了一号，手机上不挤了。"), "每轮你说的、Agent 最后的回复")
    let dir2 = tempDir("ext-prep-off")
    _ = MemoryDream.prepare(MemoryDream.plan(all: all, state: s, matters: [], now: today, budget: DreamBudget(), reports: nil, external: extActivity([])), dir: dir2, all: all)
    check(!FileManager.default.fileExists(atPath: dir2.appendingPathComponent(MemoryDream.agentsFile).path), "没有活动：不写 agents.md")
}

section("其它项目的进展：日报里一节（在「今天做了什么」后面、「办完的」前面）、一张清单卡（不放按钮，多了写还有 N 个在日报里）、和文档对得上；这一轮整理的一两行；没有 TapKite 写的 git 数字；没有就不写这一段") {
    let five = extActivity([extBlog, extDownloads, extHike, extPhotos, extProject("reading-list", [extSession(cxA, [("把今年读过的书列出来", "列了 18 本。")], start: lastNight)], git: false)],
                           skipped: ["dotfiles", "notes-app"])
    let plan = MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil, external: five)
    let r = MemoryDream.conclude(.init(plan: plan, name: "2026-12-08",
                                       output: "{\"projects\": [{\"key\": \"P1\", \"did\": \"首页改成卡片样式、字号调大\", \"stopped\": \"等你看手机上的预览\", \"delivery\": \"提了合并请求，在等评审\"}]}",
                                       before: [:], after: [:], stats: DreamStats(memories: 0)))
    let md = DreamReportText.daily(r.report)
    eq(DreamReportText.validate(md), [], "文档结构对")
    let pos = ["## 今天做了什么", "## 其它项目的进展（5 个）", "## 这一轮办完的"].map { md.range(of: $0)?.lowerBound }
    check(!pos.contains(where: { $0 == nil }) && pos[0]! < pos[1]! && pos[1]! < pos[2]!, "位置：今天做了什么之后、办完的之前")
    check(md.contains("### 1. blog（Claude Code · 1 份会话 · ") && md.contains("- 做了什么：首页改成卡片样式、字号调大\n- 停在哪：等你看手机上的预览\n- 交付：提了合并请求，在等评审\n\n"),
          "每个项目：名字、Agent、几份会话、起止时间；做了什么、停在哪、交付到哪一步")
    check(md.contains("### 3. hike-notes（Claude Code · 1 份会话 · ") && md.contains("- 停在哪：最后一轮你说「再加一条夜爬的」，做到一半被你打断了\n\n"),
          "被打断的；没写交付就没有那一行")
    let section = md.components(separatedBy: "## 其它项目的进展")[1].components(separatedBy: "\n## ")[0]
    check(!section.contains("提交") && !section.contains("工作区") && !section.contains("git"), "这一节没有 TapKite 写的 git 数字（几个提交、几个文件没提交）")
    check(!visibleText(md).contains("P1") && !md.contains("/Users/me"), "文档里没有编号、没有路径")
    check(!section.contains("接着办") && !section.contains("tapkite://"), "这一节没有任何按钮、链接")
    let cards = DreamReportCards.daily(r.report)
    guard let card = cards.first(where: { ($0["id"] as? String) == DreamCardID.projects }) else { check(false, "有那张清单卡"); return }
    let rows = card["rows"] as? [[String: Any]] ?? []
    eq(rows.map { $0["title"] as? String ?? "" }, ["blog", "downloads-tidy", "hike-notes", "photo-sorter"], "一个项目一行，只列最要紧的 4 个")
    eq(rows.map { $0["icon"] as? String ?? "" }, ["1.circle", "2.circle", "3.circle", "4.circle"], "两个以上带序号")
    eq(card["note"] as? String, "先列 4 个，还有 1 个在日报里", "其余写还有几个在日报里")
    check(card["actions"] == nil && rows.allSatisfy { $0["actions"] == nil }, "不放按钮")
    check((rows.first?["sub"] as? String ?? "").hasPrefix("Claude Code · 1 份 · 首页改成卡片样式、字号调大 · 交付：提了合并请求，在等评审 · 停在："), "小字：Agent、几份、做了什么、交付、停在哪")
    let ids = cards.compactMap { $0["id"] as? String }
    check(ids.firstIndex(of: DreamCardID.projects)! > ids.firstIndex(of: DreamCardID.report)!, "排在日报入口和今天做了什么的卡后面")
    let shown = AICardReplay.replay([.init(user: true, text: "日报"), .init(user: false, text: cards.map(DreamReportCards.block).joined(separator: "\n\n"))], states: [:]).cards
    eq(DreamReportText.consistency(md, cards: shown), [], "卡片和文档对得上（个数、「还有 N 个」、没有按钮）")
    eq(DailyReportCount.projectsCard(cards), 1, "这一节只加一张卡")
    // 这一轮整理：看了几个项目；没算进来的新项目点名
    check(r.report.brief.contains("另外看了 5 个项目里 Claude Code、Codex 的 5 份会话（只看你说的话和它最后的回复）"), "这一轮整理：看了几个项目的几份会话")
    check(r.report.brief.contains("另有 2 个项目有 Agent 活动，没算进来：「dotfiles」、「notes-app」（在设置里勾上）"), "没算进来的新项目点名")
    check(md.contains("- 另有 2 个项目有 Agent 活动，没算进来：「dotfiles」、「notes-app」（在设置里勾上）\n"), "写在文档的「这一轮整理」里")
    check(r.report.notes.contains { $0.hasPrefix("其它项目：筛出") }, "运行明细里有读了多少")
    // 开头的关键几行：外面的项目不算进「要你动手」
    eq(DreamReportText.keyLines(r.report), ["都收尾了：没有要你动手的，也没有在跟的事。"], "外面的项目不算进要你动手（也不算今天最大的进展、卡着的）")
    eq(r.meta.projects?.count, 5, "元信息里存一份（周报凭它汇、设置页凭它画）")
    eq(r.meta.projects?.first?.delivery, "提了合并请求，在等评审", "元信息里带着交付那句")
    // 关着：没有这一段、没有这张卡、这一轮整理里不提
    let offR = MemoryDream.conclude(.init(plan: MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil),
                                          name: "2026-12-08", output: "{}", before: [:], after: [:], stats: DreamStats(memories: 0)))
    let offMd = DreamReportText.daily(offR.report)
    check(!offMd.contains("其它项目") && !offMd.contains("没有其它项目"), "关着：文档里不出现这一节（也没有「没有其它项目」这种空段）")
    check(!DreamReportCards.daily(offR.report).contains { ($0["id"] as? String) == DreamCardID.projects }, "关着：没有那张卡")
    eq(offR.meta.projects, nil, "关着：元信息里没有")
    eq(DreamReportText.validate(offMd), [], "没有这一段照样是对的日报")
}

/// 一组卡片里「其它项目的进展」那张有几张
enum DailyReportCount {
    static func projectsCard(_ cards: [[String: Any]]) -> Int { cards.filter { ($0["id"] as? String) == DreamCardID.projects }.count }
}

section("其它项目的进展：周报按项目汇成一周（每天做了什么一天一行、交付从哪走到哪，都由每天日报里的结论汇成），没有按钮；没有就不写这一段") {
    func meta(_ d: Date, _ ps: [DreamProject]) -> ReportMeta {
        var m = ReportMeta(kind: .daily, name: DreamDates.day(d), date: d, conversation: nil, session: nil, headline: "", summary: "", stats: DreamStats(), notes: [])
        m.projects = ps
        return m
    }
    func proj(_ name: String, _ did: String, ended: Date, delivery: String?, agent: String = "Claude Code") -> DreamProject {
        DreamProject(key: "P1", name: name, root: "/Users/me/Projects/\(name)", agents: [agent], sessions: 2, rounds: 4, started: ended.addingTimeInterval(-3600), ended: ended,
                     did: did, stopped: "停在 \(did) 之后", delivery: delivery)
    }
    let start = DreamDates.weekStart(when(8, 12)), end = start.addingTimeInterval(7 * day)
    let w = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [],
                              dailies: [meta(when(9, 4), [proj("blog", "首页改成卡片样式", ended: when(8, 22), delivery: "提了合并请求，在等评审"),
                                                          proj("downloads-tidy", "分好了 4 个文件夹", ended: when(8, 21), delivery: nil, agent: "Codex")]),
                                        meta(when(10, 4), [proj("blog", "深色模式的按钮调亮了", ended: when(9, 21), delivery: "提了合并请求，在等评审")])],
                              open: [], extraProjects: [proj("blog", "首页加了搜索框", ended: when(13, 20), delivery: "合进主分支，发版了 v1.3"),
                                                        proj("old", "上上周的事", ended: when(1, 10), delivery: "发版了")])
    eq(w.projects.map(\.name), ["blog", "downloads-tidy"], "按项目合起来（别的周的不算）")
    eq(w.projects[0].days.map(\.text), ["首页改成卡片样式", "深色模式的按钮调亮了", "首页加了搜索框"], "每天一条，按事情做的那天")
    eq(w.projects[0].deliveries.map(\.text), ["提了合并请求，在等评审", "合进主分支，发版了 v1.3"], "交付从哪走到哪（和前一天一样的不重复）")
    eq(w.projects[0].sessions, 6, "会话加起来")
    eq(w.projects[0].stopped, "停在 首页加了搜索框 之后", "停在哪：最近那天的")
    let md = DreamReportText.weekly(w)
    eq(DreamReportText.validate(md, kind: .weekly), [], "周报结构对")
    check(md.contains("## 其它项目的进展（2 个）\n\n### 1. blog（Claude Code · 这一周 3 天 · 6 份会话）\n- 做了什么：\n  1. 12/8 首页改成卡片样式\n  2. 12/9 深色模式的按钮调亮了\n  3. 12/13 首页加了搜索框\n- 交付：12/8 提了合并请求，在等评审 → 12/13 合进主分支，发版了 v1.3\n- 停在哪：停在 首页加了搜索框 之后\n"),
          "一个项目一块：每天做了什么一天一行、交付从哪走到哪")
    check(md.contains("### 2. downloads-tidy（Codex · 这一周 1 天 · 2 份会话）\n- 做了什么：12/8 分好了 4 个文件夹\n- 停在哪："), "只有一天的写在同一行；没写过交付就没有那一行")
    let section = md.components(separatedBy: "## 其它项目的进展")[1].components(separatedBy: "\n## ")[0]
    check(!section.contains("提交") && !section.contains("tapkite://"), "没有 TapKite 写的提交数、没有按钮链接")
    let pos = ["## 零散的事", "## 其它项目的进展", "## 这一周办完的"].map { md.range(of: $0)?.lowerBound }
    check(!pos.contains(where: { $0 == nil }) && pos[0]! < pos[1]! && pos[1]! < pos[2]!, "位置：零散的事之后、这一周办完的之前")
    let card = DreamWeekly.cards(w)[0]
    let row = (card["rows"] as? [[String: Any]] ?? []).first { ($0["title"] as? String) == "其它项目 2 个有进展" }
    eq(row?["sub"] as? String, "blog、downloads-tidy · blog：合进主分支，发版了 v1.3", "周报卡上一行：几个、哪几个、最要紧那个交付到了哪")
    check(row?["actions"] == nil, "那一行没有按钮")
    let none = DreamWeekly.build(name: "2026-W50", start: start, end: end, matters: [], dailies: [], open: [])
    check(!DreamReportText.weekly(none).contains("其它项目"), "没有：周报里不写这一段")
    check(!(DreamWeekly.cards(none)[0]["rows"] as? [[String: Any]] ?? []).contains { ($0["title"] as? String ?? "").hasPrefix("其它项目") }, "卡上也不写")
}

section("整理那一轮不许自己读别的 Agent 的会话记录（摘录由 TapKite 放进 agents.md）；核实时看项目的 git 照旧") {
    var meter = CheckMeter()
    let bad: [(AgentToolKind, String, String?)] = [(.execute, "运行 cat", "cat ~/.claude/projects/-Users-me-blog/1.jsonl"),
                                                   (.read, "读取 /Users/me/.codex/sessions/2026/12/08/rollout-1.jsonl", nil),
                                                   (.search, "rg", "rg 首页 ~/.claude/projects"),
                                                   (.execute, "运行 tail", "tail -n 50 \(home)/.codex/sessions/2026/12/08/rollout-2.jsonl")]
    for (k, t, d) in bad {
        let a = DreamPolicy.decide(kind: k, title: t, detail: d, scope: scope, meter: &meter, now: today, budget: DreamBudget())
        check(a == .deny("其它 Agent 的会话记录不让整理自己读（摘录在 agents.md 里）"), "拒：\(d ?? t)")
    }
    eq(DreamPolicy.decide(kind: .execute, title: "运行 git log", detail: "git -C ~/Projects/blog log --oneline -5", scope: scope, meter: &meter, now: today, budget: DreamBudget()),
       .allow, "核实时看项目的 git：照旧（算预算）")
    eq(DreamPolicy.decide(kind: .read, title: "读取 \(runDir)/agents.md", detail: nil, scope: scope, meter: &meter, now: today, budget: DreamBudget()), .allow, "读这一轮的 agents.md：照旧")
}

section("其它项目的只读查证：走现有的护栏（git log / worktree list、gh pr list、glab mr list 放行算预算；fetch、push、checkout、gh pr merge、glab mr create 拦下）；没勾的项目目录不让看；预算按可以查证的项目另加、用完就拦") {
    let p = DreamScope(allowed: scope.allowed, root: scope.root, home: home, offLimits: [home + "/Projects/dotfiles"])
    func ask(_ cmd: String, _ meter: inout CheckMeter) -> DreamPolicy.Answer {
        DreamPolicy.decide(kind: .execute, title: "运行 " + cmd, detail: cmd, scope: p, meter: &meter, now: today, budget: DreamBudget())
    }
    var meter = CheckMeter(projects: 2, budget: DreamBudget())
    let ok = ["git -C ~/Projects/blog log --oneline -10", "git -C ~/Projects/blog status --short", "git -C ~/Projects/blog worktree list",
              "git -C ~/Projects/blog branch -a", "cd ~/Projects/blog && gh pr list", "cd ~/Projects/blog && gh pr view 12", "cd ~/Projects/blog && glab mr list",
              "cd ~/Projects/blog && glab release list", "gh release view v1.3 --repo lab1327tech/tapkite", "git -C ~/Projects/dotfiles-old log -3"]
    for c in ok { eq(ask(c, &meter), .allow, "放行：\(c)") }
    eq(meter.steps, ok.count, "每条算一步（和事项核实共用一个计数）")
    let no = ["git -C ~/Projects/blog fetch", "git -C ~/Projects/blog pull", "git -C ~/Projects/blog push", "git -C ~/Projects/blog checkout main",
              "cd ~/Projects/blog && gh pr merge 12", "cd ~/Projects/blog && glab mr create --fill", "cd ~/Projects/blog && gh pr comment 12 -b 好了",
              "cd ~/Projects/blog && gh release create v1.4", "cd ~/Projects/blog && glab mr merge 3"]
    for c in no {
        if case .deny = ask(c, &meter) { check(true, "拦下：\(c)") } else { check(false, "拦下：\(c)") }
    }
    // 没勾的项目：命令、读文件、gh 都不让看（拦下的原因写明是哪个项目）
    let why = "没勾进日报的项目，不看：~/Projects/dotfiles"
    for c in ["git -C ~/Projects/dotfiles log -3", "cd ~/Projects/dotfiles && gh pr list", "cat ~/Projects/dotfiles/zshrc", "git -C \(home)/Projects/dotfiles worktree list"] {
        eq(ask(c, &meter), .deny(why), "没勾的项目：\(c)")
    }
    eq(ShellCheck.classify("cd ~/Projects && cd dotfiles && git log", scope: p, cwd: p.root), .outward(why), "相对路径进了没勾的项目：一样算越界")
    eq(DreamPolicy.decide(kind: .read, title: "读取 \(home)/Projects/dotfiles/zshrc", detail: nil, scope: p, meter: &meter, now: today, budget: DreamBudget()), .deny(why),
       "读文件的权限请求：拒")
    // 读文件在 ACP 那层自动放行（拦不住）：运行说明里照实写成超出范围
    let s = DreamActions.summarize([DreamToolUse(kind: .read, title: "读取 \(home)/Projects/dotfiles/zshrc"),
                                    DreamToolUse(kind: .read, title: "读取 \(home)/.claude/projects/x/1.jsonl"),
                                    DreamToolUse(kind: .execute, title: "运行 git", detail: "git -C ~/Projects/blog log -3")], scope: p)
    eq(s.outward, ["看了没勾进日报的项目：~/Projects/dotfiles", "读了其它 Agent 的会话记录：读取 \(home)/.claude/projects/x/1.jsonl"], "运行说明：没勾的项目、会话记录照实写")
    check(s.looks.contains { $0.contains("~/Projects/blog") }, "勾了的项目：写进「查了哪些地方」")
    // 预算：可以查证的项目每个另给几步、整个另给几分钟；整轮的总时长不变
    let b = DreamBudget()
    var plain = CheckMeter(), more = CheckMeter(projects: 2, budget: b)
    for _ in 0..<b.lookSteps { _ = plain.admit(now: today, budget: b); _ = more.admit(now: today, budget: b) }
    check(!plain.admit(now: today, budget: b), "没有可以查证的项目：照旧 \(b.lookSteps) 步")
    for _ in 0..<(2 * b.stepsPerProject) { check(more.admit(now: today, budget: b), "两个可以查证的项目：另给 \(2 * b.stepsPerProject) 步") }
    check(!more.admit(now: today, budget: b), "另给的也用完了：拦下")
    eq(ask("git -C ~/Projects/blog log -1", &more), .deny("核实的预算用完了"), "预算用完以后再查：拦下（凭摘录写）")
    var late = CheckMeter(projects: 1, budget: b), lateOld = CheckMeter()
    _ = late.admit(now: today, budget: b); _ = lateOld.admit(now: today, budget: b)
    let t = today.addingTimeInterval((b.checkMinutes + 1) * 60)
    check(late.admit(now: t, budget: b) && !lateOld.admit(now: t, budget: b), "时间也另给 \(Int(b.projectMinutes)) 分钟")
    check(!late.admit(now: today.addingTimeInterval((b.checkMinutes + b.projectMinutes + 1) * 60), budget: b), "超过另给的时间：拦下")
    eq(b.totalMinutes, 60, "整轮的总时长不变")
    eq(CheckMeter(projects: 0, budget: b), CheckMeter(), "没有可以查证的项目：和以前一样")
    // 不许看的目录怎么定：开着时，见过没勾的、这一轮有活动没算进来的；事项「去哪看」写着的除外；关着时不管
    var cfg = AgentSessionsConfig(); cfg.enabled = true
    cfg.projects = ["/Users/me/Projects/blog"]; cfg.known = ["/Users/me/Projects/blog", "/Users/me/Projects/dotfiles", "/Users/me/Projects/notes"]
    var mt = Matter(id: "notes-sync", title: "笔记同步"); mt.sources = ["~/Projects/notes（git log 看最近的提交）"]
    eq(MemoryDream.projectOffLimits(cfg, skipped: ["/Users/me/Projects/new-thing"], matters: [], home: "/Users/me"),
       ["/Users/me/Projects/dotfiles", "/Users/me/Projects/notes", "/Users/me/Projects/new-thing"], "见过没勾的、有活动没算进来的")
    eq(MemoryDream.projectOffLimits(cfg, matters: [mt], home: "/Users/me"), ["/Users/me/Projects/dotfiles"], "事项「去哪看」写着的：照旧能核实")
    cfg.enabled = false
    eq(MemoryDream.projectOffLimits(cfg, skipped: ["/Users/me/Projects/new-thing"], matters: [], home: "/Users/me"), [], "关着：不管（和以前一样）")
}

// MARK: - 15. 其它项目的进展：全流程

/// 产物写到这里（自己读一遍）：每一轮一个目录，提示语（有 / 没有这一节的各一份）、run/ 里的 agents.md 和模型交回的 daily.json、日报、元信息、卡片；week/weekly.md 是周报
let extOut = tempDir("agent-sessions")

section("其它项目的进展：全流程（造的 Claude Code / Codex 会话和 git 仓库 → TapKite 摘录 → 提示语 → 假的模型交回 → 日报、卡片；再两天和一个周一的周报），产物写到 \(extOut.path)/") {
    let fm = FileManager.default
    let root = tempDir("ext-e2e")
    AgentMemory.root = root
    defer { AgentMemory.root = sandbox }
    AgentMemory.ensureLayout()
    let matters = MatterStore(dir: root.appendingPathComponent("matters"))
    matters.ensureLayout()
    try? matterText(title: "给博客换主题", summary: "把博客换成简洁的主题，首页改成卡片列表", stage: "主题切好了，首页在改", next: "首页改成卡片样式后发布")
        .write(to: matters.url("blog-theme"), atomically: true, encoding: .utf8)
    let reports = ReportStore(root: root)
    let historyDir = root.appendingPathComponent("History", isDirectory: true)
    let convDir = historyDir.appendingPathComponent("conversations", isDirectory: true)
    try? fm.createDirectory(at: convDir, withIntermediateDirectories: true)
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    func save(_ cs: [ConversationRecord]) { for c in cs { try? enc.encode(c).write(to: convDir.appendingPathComponent(c.id.uuidString + ".json")) } }

    // —— 造的「主目录」（不在 TapKite 的目录里）：别的 Agent 的会话记录、几个项目 ——
    let home = tempDir("ext-home")
    let claudeRoot = home.appendingPathComponent(".claude/projects", isDirectory: true)
    let codexRoot = home.appendingPathComponent(".codex/sessions", isDirectory: true)
    let isoF = ISO8601DateFormatter(); isoF.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func line(_ o: [String: Any]) -> String { String(data: try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]), encoding: .utf8)! }
    /// 写一份会话文件，修改时间设成最后一行的时间
    func put(_ url: URL, _ lines: [[String: Any]], at last: Date) {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.map(line).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.modificationDate: last], ofItemAtPath: url.path)
    }
    /// 在原来那份会话后面接着写（同一个文件、同一个 inode：下一轮从上次读到的地方接着读）
    func append(_ url: URL, _ lines: [[String: Any]], at last: Date) {
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((lines.map(line).joined(separator: "\n") + "\n").utf8))
        try? h.close()
        try? fm.setAttributes([.modificationDate: last], ofItemAtPath: url.path)
    }
    func cc(_ type: String, _ at: Date, _ cwd: URL, _ sid: String, _ extra: [String: Any]) -> [String: Any] {
        var o: [String: Any] = ["type": type, "timestamp": isoF.string(from: at), "cwd": cwd.path, "sessionId": sid, "isSidechain": false,
                                "gitBranch": cwd.lastPathComponent.hasSuffix("-dark") ? "dark-mode" : "main",
                                "userType": "external", "uuid": UUID().uuidString]
        for (k, v) in extra { o[k] = v }
        return o
    }
    func you(_ t: Any, _ at: Date, _ cwd: URL, _ sid: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var e = extra; e["message"] = ["role": "user", "content": t]; return cc("user", at, cwd, sid, e)
    }
    func agent(_ blocks: [[String: Any]], _ at: Date, _ cwd: URL, _ sid: String) -> [String: Any] {
        cc("assistant", at, cwd, sid, ["message": ["role": "assistant", "model": "claude-test", "content": blocks]])
    }
    func say(_ s: String) -> [String: Any] { ["type": "text", "text": s] }
    let tool: [String: Any] = ["type": "tool_use", "id": "t", "name": "Bash", "input": ["command": "ls"]]
    func output(_ at: Date, _ cwd: URL, _ sid: String) -> [String: Any] {
        you([["type": "tool_result", "tool_use_id": "t", "content": String(repeating: "输出", count: 400)]], at, cwd, sid)
    }
    func cx(_ type: String, _ at: Date, _ payload: [String: Any]) -> [String: Any] { ["type": type, "timestamp": isoF.string(from: at), "payload": payload] }
    func codexFile(_ at: Date, _ name: String) -> URL {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: at)
        return codexRoot.appendingPathComponent(String(format: "%04d/%02d/%02d/rollout-%@.jsonl", c.year!, c.month!, c.day!, name))
    }
    @discardableResult
    func git(_ args: [String], in dir: URL, env: [String: String] = [:]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir.path] + args
        var e = ProcessInfo.processInfo.environment; for (k, v) in env { e[k] = v }; p.environment = e
        let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
        try? p.run(); let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(data: d, encoding: .utf8) ?? ""
    }
    func commit(_ dir: URL, _ msg: String, at: Date, email: String = "me@example.com") {
        try? msg.write(to: dir.appendingPathComponent(UUID().uuidString.prefix(6) + ".txt"), atomically: true, encoding: .utf8)
        git(["add", "-A"], in: dir)
        let d = isoF.string(from: at)
        git(["-c", "user.name=T", "-c", "user.email=\(email)", "commit", "-q", "-m", msg], in: dir,
            env: ["GIT_AUTHOR_DATE": d, "GIT_COMMITTER_DATE": d, "GIT_AUTHOR_EMAIL": email, "GIT_COMMITTER_EMAIL": email])
    }
    func repo(_ name: String) -> URL {
        let d = home.appendingPathComponent("Projects/\(name)", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        git(["init", "-q", "-b", "main"], in: d)
        git(["config", "user.email", "me@example.com"], in: d)
        commit(d, "很早以前的提交", at: when(1, 10))
        return d
    }
    let blog = repo("blog")
    commit(blog, "首页文章列表改成卡片样式", at: when(8, 20, 30))
    commit(blog, "别人推上来的修改", at: when(8, 21), email: "other@example.com")
    commit(blog, "标题换成宋体", at: when(8, 20, 50))
    let blogDark = home.appendingPathComponent("Projects/blog-dark", isDirectory: true)
    git(["worktree", "add", "-q", "-b", "dark-mode", blogDark.path], in: blog)
    try? "还没提交".write(to: blogDark.appendingPathComponent("dark.css"), atomically: true, encoding: .utf8)
    try? "改了一半".write(to: blog.appendingPathComponent("draft.md"), atomically: true, encoding: .utf8)
    let hike = repo("hike-notes")
    try? "三条路线".write(to: hike.appendingPathComponent("routes.md"), atomically: true, encoding: .utf8)
    let downloads = home.appendingPathComponent("Downloads-tidy", isDirectory: true)
    try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)
    let dotfiles = repo("dotfiles")

    // 12/8 晚上：blog 两份 Claude Code（一份在 worktree 里，最后被你打断）、下载整理一份 Codex（老格式）、爬山笔记一份 Codex（新格式）；
    // 另有一个没见过的项目（dotfiles）、TapKite 自己的一份、临时目录里的一份
    let blogA = claudeRoot.appendingPathComponent("-home-Projects-blog/aaaa0001-0000-4000-8000-000000000001.jsonl")
    put(blogA, [["type": "summary", "summary": "博客", "leafUuid": "x"],
                you("<command-name>/clear</command-name>", when(8, 19, 59), blog, "a1"),
                you("把首页文章列表改成卡片样式", when(8, 20), blog, "a1"),
                agent([tool], when(8, 20, 2), blog, "a1"), output(when(8, 20, 3), blog, "a1"),
                agent([say("先看了一下模板的结构。")], when(8, 20, 4), blog, "a1"),
                agent([tool], when(8, 20, 5), blog, "a1"), output(when(8, 20, 6), blog, "a1"),
                agent([say("改好了：首页文章列表换成卡片样式，本地预览正常，手机上也不挤了。")], when(8, 20, 25), blog, "a1"),
                you("<system-reminder>先读文件再改</system-reminder>", when(8, 20, 26), blog, "a1"),
                you("标题字体换成宋体", when(8, 20, 40), blog, "a1"),
                agent([say("换好了，只改了首页的标题，正文没动。")], when(8, 20, 48), blog, "a1")], at: when(8, 20, 48))
    let blogB = claudeRoot.appendingPathComponent("-home-Projects-blog-dark/aaaa0002-0000-4000-8000-000000000002.jsonl")
    put(blogB, [you("在分支上试一下深色模式", when(8, 22, 10), blogDark, "a2"),
                agent([tool], when(8, 22, 12), blogDark, "a2"), output(when(8, 22, 13), blogDark, "a2"),
                agent([say("深色模式的配色写好了，按钮的对比度还差一点。")], when(8, 22, 30), blogDark, "a2"),
                you("按钮再亮一点", when(8, 23, 30), blogDark, "a2"),
                agent([tool], when(8, 23, 31), blogDark, "a2"),
                you([say("[Request interrupted by user for tool use]")], when(8, 23, 32), blogDark, "a2")], at: when(8, 23, 32))
    put(codexFile(when(8, 21), "downloads"), [
        cx("session_meta", when(8, 21), ["id": "c1", "timestamp": isoF.string(from: when(8, 21)), "cwd": downloads.path]),
        cx("response_item", when(8, 21), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "<environment_context>x</environment_context>"]]]),
        cx("event_msg", when(8, 21, 1), ["type": "user_message", "message": "把下载文件夹按类型整理一下"]),
        cx("response_item", when(8, 21, 2), ["type": "function_call", "name": "shell", "arguments": "{}", "call_id": "1"]),
        cx("event_msg", when(8, 21, 9), ["type": "task_complete", "last_agent_message": "分好了 4 个文件夹，截图单独放了一个，安装包挪进了「安装包」。"])], at: when(8, 21, 9))
    put(codexFile(when(8, 21, 30), "hike"), [
        cx("session_meta", when(8, 21, 30), ["id": "c2", "timestamp": isoF.string(from: when(8, 21, 30)), "cwd": hike.path]),
        cx("response_item", when(8, 21, 30), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "# AGENTS.md instructions for x\n照这个做"]]]),
        cx("response_item", when(8, 21, 31), ["type": "message", "role": "user", "content": [["type": "input_text", "text": "把三条爬山路线整理成一张表"]]]),
        cx("response_item", when(8, 21, 35), ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "整理好了：三条路线的路程、爬升和交通都在表里。"]]]),
        cx("event_msg", when(8, 21, 35), ["type": "task_complete", "last_agent_message": "整理好了：三条路线的路程、爬升和交通都在表里。"])], at: when(8, 21, 35))
    put(claudeRoot.appendingPathComponent("-home-Projects-dotfiles/aaaa0003-0000-4000-8000-000000000003.jsonl"),
        [you("zsh 启动太慢，查一下是哪个插件", when(8, 19), dotfiles, "a3"), agent([say("是补全插件拖慢的，关掉以后 0.3 秒。")], when(8, 19, 10), dotfiles, "a3")], at: when(8, 19, 10))
    put(claudeRoot.appendingPathComponent("-tapkite/aaaa0004-0000-4000-8000-000000000004.jsonl"),
        [you("整理一下今天的对话", when(8, 4, 40), root, "a4"), agent([say("整理好了。")], when(8, 4, 50), root, "a4")], at: when(8, 4, 50))
    let scratch = URL(fileURLWithPath: "/private/tmp/agent-e2e-scratch/x")
    put(claudeRoot.appendingPathComponent("-tmp/aaaa0005-0000-4000-8000-000000000005.jsonl"),
        [you("随便试试", when(8, 18), scratch, "a5"), agent([say("好")], when(8, 18, 1), scratch, "a5")], at: when(8, 18, 1))

    // 设置：第一次打开时发现了 blog、下载整理、爬山笔记三个项目（都勾上）；dotfiles 是之后才出现的
    let gitR = AgentGit()
    let config = AgentSessionsConfig().turningOn(discovered: [blog, downloads, hike].map { gitR.projectRoot($0.path).root }, now: when(7, 9))
    let exclusions = AgentSessionExclusions(tapkite: [root.path, NSHomeDirectory() + "/Library/Application Support/TapKite"], temp: ["/tmp", "/private/tmp"])
    section("自动及手动整理权限、在途撤回、发布前复核与会话保留（模拟会话）") {
        checkDreamAccess(AgentScan(sources: AgentSessions.sources(claudeRoot: claudeRoot, codexRoot: codexRoot),
                                      config: config, exclusions: exclusions))
    }
    let markStore = root.appendingPathComponent(".tapkite/agent-sessions.json")
    func scan(_ since: Date, _ until: Date) -> AgentActivity {
        AgentScan(sources: AgentSessions.sources(claudeRoot: claudeRoot, codexRoot: codexRoot), config: config, exclusions: exclusions,
                  marks: AgentMarkStore(url: markStore)).run(since: since, until: until)
    }
    /// 一轮：TapKite 这边的材料、提示语（有 / 没有这一节的各一份）、模型交回、收尾、产物
    func round(_ dirName: String, now: Date, state: MemoryDream.State, convs: [ConversationRecord], model: (MemoryDream.DreamPlan, AgentActivity) -> String)
        -> (MemoryDream.DreamDelivery, AgentActivity, MemoryDream.DreamPlan) {
        save(convs)
        Thread.sleep(forTimeInterval: 0.3)
        let history = History(dir: historyDir)
        let since = AgentScan.since(last: state.externalSince, lastRun: state.lastRun, now: now, maxDays: AgentExcerptLimits().maxDays)
        let act = scan(since, now)
        let all = history.conversations.filter { $0.updated < now }
        let plan = MemoryDream.plan(all: all, state: state, matters: matters.list(), now: now, budget: DreamBudget(), reports: reports, external: act)
        let d = extOut.appendingPathComponent(dirName, isDirectory: true)
        let run = d.appendingPathComponent("run", isDirectory: true)
        let prep = MemoryDream.prepare(plan, dir: run, all: all)
        let on = MemoryDream.prompt(dir: run.path, plan: plan, budget: DreamBudget())
        var offPlan = plan; offPlan.external = nil
        let off = MemoryDream.prompt(dir: run.path, plan: offPlan, budget: DreamBudget())
        try? on.write(to: d.appendingPathComponent("prompt.txt"), atomically: true, encoding: .utf8)
        try? off.write(to: d.appendingPathComponent("prompt-off.txt"), atomically: true, encoding: .utf8)
        let json = model(plan, act)
        try? json.write(to: run.appendingPathComponent("daily.json"), atomically: true, encoding: .utf8)
        let before = matters.snapshot()
        let out = MemoryDream.deliver(plan: plan, output: json, before: before, after: matters.snapshot(), stats: DreamStats(digests: prep.written, memories: 0),
                                      memoryFiles: [], drafts: [:], undo: nil, session: "session-\(dirName)", agent: .claude, state: state, history: history,
                                      store: reports, budget: DreamBudget(), withoutAgent: false, now: now, beforeSave: { true })
        try? out.markdown.write(to: d.appendingPathComponent("daily.md"), atomically: true, encoding: .utf8)
        try? (try? String(contentsOf: reports.metaURL(.daily, out.name), encoding: .utf8))?.write(to: d.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        try? out.raw.write(to: d.appendingPathComponent("cards.txt"), atomically: true, encoding: .utf8)
        let blocks = out.raw.components(separatedBy: "```tapkite\n").dropFirst().compactMap { $0.components(separatedBy: "\n```").first }
        let cards = blocks.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
        if let data = try? JSONSerialization.data(withJSONObject: cards, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: d.appendingPathComponent("cards.json"))
        }
        if let c = cards.compactMap({ $0 as? [String: Any] }).first(where: { ($0["id"] as? String) == DreamCardID.projects }),
           let data = try? JSONSerialization.data(withJSONObject: c, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? data.write(to: d.appendingPathComponent("projects-card.json"))
        }
        return (out, act, plan)
    }
    func key(_ a: AgentActivity, _ name: String) -> String { a.projects.first { $0.name == name }?.key ?? "?" }
    func num(_ p: MemoryDream.DreamPlan, _ c: ConversationRecord) -> String { p.fresh.firstIndex { $0.id == c.id }.map { String(format: "%02d", $0 + 1) } ?? "?" }

    // —— 第一轮：12/9（周三）4:30，看 12/8 4:30 以后的 ——
    var state = MemoryDream.State()
    state.lastRun = when(8, 4, 30)
    state.watermark = when(8, 4, 30)
    let readingClub = story("日历", [(.user, "把周六的读书会加到日历", when(8, 20), [], nil), (.assistant, "加好了，周六 19:30，提前 15 分钟提醒。", when(8, 20, 1), [], nil)])
    let (d1, a1, p1) = round("day1", now: when(9, 4, 30), state: state, convs: [readingClub]) { plan, act in
        """
        {"headline": "博客首页改成了卡片样式，深色模式还在分支上",
         "work": [{"convs": ["\(num(plan, readingClub))"], "title": "把读书会加到日历", "why": "周六晚上有读书会，怕忘了", "did": "加进日历：周六 19:30，提前 15 分钟提醒",
                   "choice": "按你说的直接做了", "result": "到时会提醒"}],
         "items": [],
         "projects": [
           {"key": "\(key(act, "blog"))", "did": "首页文章列表改成了卡片样式，标题换成宋体；在另一个分支上试了深色模式", "stopped": "深色模式的按钮还不够亮",
            "delivery": "卡片样式和宋体标题在主分支上提交了；深色模式还在 dark-mode 分支上，没提交", "matter": "blog-theme"},
           {"key": "\(key(act, "hike-notes"))", "did": "进展顺利", "stopped": "表格做好了", "delivery": "进展顺利"},
           {"key": "P9", "did": "不在摘录里的项目"}
         ],
         "checks": [], "memory": [], "skills": []}
        """
    }
    state = d1.state
    let agentsMd = (try? String(contentsOf: extOut.appendingPathComponent("day1/run/agents.md"), encoding: .utf8)) ?? ""
    eq(a1.projects.map(\.name), ["blog", "hike-notes", "Downloads-tidy"], "三个算进来的项目（blog 的两份会话、worktree 合成一个），按要紧的先后（是 git 仓库的、晚的在前）")
    eq(a1.skipped.map(\.name), ["dotfiles"], "之后才出现的 dotfiles：有活动，没算进来")
    eq(a1.stats.excluded[AgentSessionExclusions.tapkiteReason], 1, "TapKite 自己的那份不算")
    eq(a1.stats.excluded[AgentSessionExclusions.tempReason], 1, "临时目录里的那份不算")
    check(agentsMd.contains("## P1 blog（Claude Code 2 份会话 · 12-08 20:00 – 23:32）"), "摘录：P1 blog，几份会话、起止时间")
    let norm = AgentSessionExclusions.norm
    check(agentsMd.contains("- 可以查证：项目目录 \(norm(blog.path))；worktree \(norm(blogDark.path))"), "摘录：blog 可以查证，写明项目目录和 worktree（整理时去哪看）")
    check(agentsMd.contains("### 会话 2（Claude Code · 12-08 22:10 – 23:32 · 在 worktree blog-dark · 分支 dark-mode · 2 轮）"), "摘录：那份会话在哪个 worktree、哪个分支")
    check(agentsMd.contains("- 可以查证：项目目录 \(norm(hike.path))\n") && agentsMd.contains("## P3 Downloads-tidy（Codex 1 份会话 · 12-08 21:01 – 21:09）\n- 不是 git 仓库：只凭摘录写"),
          "摘录：hike-notes 可以查证；下载整理不是 git 仓库，只凭摘录")
    check(!agentsMd.contains("个提交") && !agentsMd.contains("没提交的文件"), "摘录里没有 TapKite 数的 git 数字")
    check(agentsMd.contains("- 最后一轮：被你打断了（TapKite 按记录定的，停在哪照这个写）"), "摘录：最后一轮被打断（TapKite 定的）")
    check(!agentsMd.contains("dotfiles") && !agentsMd.contains("zsh") && !agentsMd.contains("整理一下今天的对话") && !agentsMd.contains("随便试试"),
          "没勾的、TapKite 自己的、临时目录的：一个字都不进摘录")
    check(!agentsMd.contains("先看了一下模板的结构") && !agentsMd.contains("先读文件再改") && !agentsMd.contains("输出输出") && !agentsMd.contains("/clear") && !agentsMd.contains("AGENTS.md"),
          "中间的回复、系统注入的、工具输出、注入的项目说明都不在")
    check(agentsMd.components(separatedBy: "\n").filter { $0.contains(home.path) }.allSatisfy { $0.hasPrefix("- 可以查证：") }, "路径只在「可以查证」那一行")
    eq(p1.verifiable, 2, "可以查证的：blog、hike-notes（下载整理不是 git 仓库）")
    // 整理那一轮的护栏：可以查证的项目目录照只读规矩放行；有活动、没算进来的 dotfiles 不让看
    let off1 = MemoryDream.projectOffLimits(config, skipped: a1.skipped.map(\.root), matters: matters.list())
    eq(off1, [norm(dotfiles.path)], "这一轮不许看的：有活动、没算进来的 dotfiles")
    let sc = DreamScope(allowed: [extOut.appendingPathComponent("day1/run").path], root: root.path, offLimits: off1)
    var m1 = CheckMeter(projects: p1.verifiable, budget: DreamBudget())
    func ask1(_ cmd: String) -> DreamPolicy.Answer {
        DreamPolicy.decide(kind: .execute, title: "运行 " + cmd, detail: cmd, scope: sc, meter: &m1, now: when(9, 4, 40), budget: DreamBudget())
    }
    eq(ask1("git -C \(blog.path) log --oneline -5"), .allow, "查证 blog：git log 放行")
    eq(ask1("git -C \(blogDark.path) status --short"), .allow, "查证 blog 的 worktree：git status 放行")
    eq(ask1("cd \(blog.path) && gh pr list"), .allow, "查证 blog：gh pr list 放行")
    eq(ask1("git -C \(dotfiles.path) log -3"), .deny("没勾进日报的项目，不看：" + norm(dotfiles.path)), "dotfiles 没勾：拦下")
    if case .deny = ask1("git -C \(blog.path) push") { check(true, "push：拦下") } else { check(false, "push：拦下") }
    eq(m1.extraSteps, 2 * DreamBudget().stepsPerProject, "预算按两个可以查证的项目另加")
    check(agentsMd.count <= AgentExcerptLimits().total, "摘录 \(agentsMd.count) 字，不超过上限")
    let prompt1 = (try? String(contentsOf: extOut.appendingPathComponent("day1/prompt.txt"), encoding: .utf8)) ?? ""
    let promptOff = (try? String(contentsOf: extOut.appendingPathComponent("day1/prompt-off.txt"), encoding: .utf8)) ?? ""
    check(prompt1.contains("- agents.md：") && !promptOff.contains("agents.md"), "提示语：有这一节 / 关着没有")
    check(prompt1.contains("另给 \(2 * DreamBudget().stepsPerProject) 步，查不到凭摘录"), "提示语：第 3 步里写明可以查证的另给几步")
    print("    （全流程第一轮的提示语：关着 \(promptOff.count) 字，有这一节 \(prompt1.count) 字）")
    eq(p1.mode, .agent, "开会话")
    let md1 = d1.markdown
    eq(d1.problems, [], "日报自检通过（结构、卡片和文档、元信息）")
    check(md1.contains("## 其它项目的进展（3 个）\n\n### 1. blog（Claude Code · 2 份会话 · 12-08 20:00 – 23:32）\n- 做了什么：首页文章列表改成了卡片样式，标题换成宋体；在另一个分支上试了深色模式\n- 停在哪：最后一轮你说「按钮再亮一点」，做到一半被你打断了\n- 交付：卡片样式和宋体标题在主分支上提交了；深色模式还在 dark-mode 分支上，没提交\n- 属于事项：给博客换主题（matters/blog-theme.md）\n"),
          "blog：做了什么照模型的、停在哪 TapKite 照记录写（被打断）、交付照模型的（两个分支各到哪）、属于事项")
    check(md1.contains("### 3. Downloads-tidy（Codex · 1 份会话 · 12-08 21:01 – 21:09）\n- 做了什么：Agent 最后说：「分好了 4 个文件夹，截图单独放了一个，安装包挪进了「安装包」。」\n- 停在哪：最后一轮你说「把下载文件夹按类型整理一下」，Agent 回完了\n\n"),
          "没交回的：用最后一轮的回复兜底；交付不编")
    check(md1.contains("### 2. hike-notes（Codex · 1 份会话 · 12-08 21:31 – 21:35）\n- 做了什么：Agent 最后说：「整理好了：三条路线的路程、爬升和交通都在表里。」\n- 停在哪：表格做好了\n\n"),
          "写成空话的做了什么：当没写，用最后一轮的回复")
    check(md1.contains("- 另外看了 3 个项目里 Claude Code、Codex 的 4 份会话（只看你说的话和它最后的回复）\n- 另有 1 个项目有 Agent 活动，没算进来：「dotfiles」（在设置里勾上）\n"),
          "这一轮整理：看了几个项目；没算进来的新项目点名")
    check(d1.report.notes.contains { $0.contains("交回了不在摘录里的项目「P9」，丢掉了") } && d1.report.notes.contains { $0.contains("「Downloads-tidy」：整理时没交回这个项目") }
          && d1.report.notes.contains { $0.hasPrefix("其它项目：筛出") } && d1.report.notes.contains { $0.contains("「hike-notes」：交付到哪一步写成了空话，没写") },
          "丢掉的、兜底的、没用的交付、读了多少：只进运行明细")
    let sec1 = md1.components(separatedBy: "## 其它项目的进展")[1].components(separatedBy: "\n## ")[0]
    check(!sec1.contains("个提交") && !sec1.contains("工作区") && !sec1.contains("git："), "日报这一节没有 TapKite 写的 git 数字")
    check(!md1.contains("P9") && !md1.contains("不在摘录里的项目"), "丢掉的不进文档")
    let cards1 = AICardProtocol.split(d1.raw).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
    let pc = cards1.first { $0.id == DreamCardID.projects }
    eq(pc?.rows.map(\.title), ["blog", "hike-notes", "Downloads-tidy"], "清单卡一个项目一行")
    check(pc?.actions.isEmpty == true && pc?.rows.allSatisfy { $0.actions.isEmpty } == true, "清单卡上没有按钮")
    eq(cards1.filter { $0.id == DreamCardID.projects }.count, 1, "这一节只加一张卡")
    print("    （第一轮的卡片一共 \(cards1.count) 张）")
    for word in internalWords where !["C1", "C2"].contains(word) { check(!visibleText(md1).contains(word), "文档里没有「\(word)」") }

    // —— 第二轮：12/10（周四）4:30：blog 那份会话 12/9 晚上接着聊（合进了主分支），其它项目没动 ——
    commit(blog, "深色模式合进主分支", at: when(9, 20, 30))
    append(blogA, [you("深色模式的按钮调亮一点，然后合进主分支", when(9, 20), blog, "a1"), agent([tool], when(9, 20, 1), blog, "a1"), output(when(9, 20, 2), blog, "a1"),
                   agent([say("按钮调亮了，对比度够了；已经合进主分支，本地预览正常，还没发布。")], when(9, 20, 35), blog, "a1")], at: when(9, 20, 35))
    let translate = story("系统设置", [(.user, "翻译一下这段报错：The operation couldn't be completed", when(9, 15), [], nil),
                                      (.assistant, "意思是「操作没能完成」，多半是权限不够。", when(9, 15, 1), [], nil)])
    let (d2, a2, _) = round("day2", now: when(10, 4, 30), state: state, convs: [translate]) { plan, act in
        """
        {"headline": "深色模式合进了博客主分支",
         "work": [{"convs": ["\(num(plan, translate))"], "title": "翻译设置页的报错", "why": "设置页弹了一段英文报错看不懂", "did": "翻成了「操作没能完成」", "result": "知道去打开权限"}],
         "items": [],
         "projects": [{"key": "\(key(act, "blog"))", "did": "深色模式的按钮调亮了，合进了主分支", "stopped": "本地预览正常，还没发布",
                       "delivery": "深色模式合进了主分支，还没发布", "matter": "blog-theme"}],
         "checks": [], "memory": [], "skills": []}
        """
    }
    state = d2.state
    eq(a2.projects.map(\.name), ["blog"], "第二轮只有 blog 有活动")
    check(a2.stats.resumed >= 1, "第二轮从上次读到的地方接着读：\(a2.stats.resumed) 个文件")
    eq(d2.problems, [], "第二轮日报自检通过")
    check(d2.markdown.contains("## 其它项目的进展（1 个）\n\n### blog（Claude Code · 1 份会话 · 12-09 20:00 – 20:35）\n- 做了什么：深色模式的按钮调亮了，合进了主分支\n- 停在哪：本地预览正常，还没发布\n- 交付：深色模式合进了主分支，还没发布\n"),
          "只有一个项目：不编号")
    eq(AICardProtocol.split(d2.raw).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }.first { $0.id == DreamCardID.projects }?.note, "1 个",
       "卡上写 1 个")

    // —— 周一 12/14 4:30：blog 周日又加了个搜索框；出 W50 周报 ——
    commit(blog, "首页加搜索框", at: when(13, 21))
    put(claudeRoot.appendingPathComponent("-home-Projects-blog/aaaa0007-0000-4000-8000-000000000007.jsonl"),
        [you("首页加个搜索框，只搜标题就行", when(13, 20, 30), blog, "a7"), agent([say("搜索框加好了，只搜标题，手机上也能用。")], when(13, 21, 5), blog, "a7")], at: when(13, 21, 5))
    let (d3, a3, p3) = round("week", now: when(14, 4, 30), state: state, convs: []) { _, act in
        """
        {"headline": "博客首页加了搜索框", "work": [], "items": [],
         "projects": [{"key": "\(key(act, "blog"))", "did": "首页加了搜索框，只搜标题", "stopped": "做完了，还没发布", "delivery": "搜索框提交了，还没发布"}],
         "checks": [], "memory": [], "skills": []}
        """
    }
    eq(p3.weekly?.name, "2026-W50", "周一出上一周（W50）的周报")
    eq(a3.projects.map(\.name), ["blog"], "周日 blog 有活动")
    let weekly = (try? String(contentsOf: reports.markdownURL(.weekly, "2026-W50"), encoding: .utf8)) ?? ""
    try? weekly.write(to: extOut.appendingPathComponent("week/weekly.md"), atomically: true, encoding: .utf8)
    eq(d3.problems, [], "周一的日报和周报自检通过")
    eq(DreamReportText.validate(weekly, kind: .weekly), [], "周报结构对")
    check(weekly.contains("## 其它项目的进展（3 个）\n\n### 1. blog（Claude Code · 这一周 3 天 · 4 份会话）\n- 做了什么：\n  1. 12/8 首页文章列表改成了卡片样式，标题换成宋体；在另一个分支上试了深色模式\n  2. 12/9 深色模式的按钮调亮了，合进了主分支\n  3. 12/13 首页加了搜索框，只搜标题\n- 交付：12/8 卡片样式和宋体标题在主分支上提交了；深色模式还在 dark-mode 分支上，没提交 → 12/9 深色模式合进了主分支，还没发布 → 12/13 搜索框提交了，还没发布\n- 停在哪：做完了，还没发布\n- 属于事项：给博客换主题\n"),
          "周报：blog 这一周三天的进展、交付从哪走到哪（周日那份在周一这一轮的日报里，照样算进这一周）")
    check(weekly.contains("Downloads-tidy（Codex · 这一周 1 天 · 1 份会话）") && weekly.contains("hike-notes（Codex · 这一周 1 天 · 1 份会话）"), "其它两个项目各一块")
    check(!weekly.contains("tapkite://resume") && !(weekly.components(separatedBy: "## 其它项目的进展")[1].components(separatedBy: "## ")[0].contains("tapkite://")), "周报这一节没有按钮、链接")
    let wcard = AICardProtocol.split(d3.raw).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }.first { $0.id == DreamCardID.weekly }
    eq(wcard?.rows.first { $0.title.hasPrefix("其它项目") }?.sub, "blog、hike-notes、Downloads-tidy · blog：搜索框提交了，还没发布", "周报卡上一行")
    check(!weekly.contains("个提交") && !weekly.contains("这一周没有新提交"), "周报里没有 TapKite 数的提交")
    check(wcard?.rows.first { $0.title.hasPrefix("其它项目") }?.actions.isEmpty == true, "那一行没有按钮")
    print("    产物在 \(extOut.path)/day1、day2、week（prompt.txt / prompt-off.txt、run/agents.md、run/daily.json、daily.md、meta.json、cards.json、projects-card.json、week/weekly.md）")
}

section("日报里的话存全文、引的原话有上限：whole 不截，quote 引不完的写明后面还有多少字") {
    eq(MemoryDream.whole("  第一行\n第二行 "), "第一行 第二行", "whole：压成一行")
    let long = String(repeating: "把排序改好并上线，", count: 40)
    eq(MemoryDream.whole(long), long, "whole：多长都不截")
    eq(MemoryDream.quote("帮我订 12/12 的酒店"), "帮我订 12/12 的酒店", "quote：引得完的原样")
    let q = MemoryDream.quote(String(repeating: "字", count: MemoryDream.quoteLimit + 50))
    eq(q, String(repeating: "字", count: MemoryDream.quoteLimit) + "……（后面还有 50 字）", "quote：引到上限，写明后面还有多少字（全文在那次对话里）")
    eq(MemoryDream.quote(String(repeating: "字", count: MemoryDream.quoteLimit)), String(repeating: "字", count: MemoryDream.quoteLimit), "正好到上限：不加尾巴")
    // 模型没写时兜底用的进度：不截
    let entry = MatterProgress(date: "2026-12-08", text: String(repeating: "压缩图片并改成按需加载，", count: 8))
    eq(MemoryDream.fallbackChange([entry], created: false), MemoryDream.whole(entry.text), "兜底的关键变化：全文")
    // 交给助手的「接着办」那句：标题、做到哪一步都是全文
    let title = "把识别主力模型的排序改成新的三家并上线，同时把旧配置留一份备份"
    check(title.count > 30, "（构造）标题超过以前的 40 字上限的一半以上")
    let msg = MemoryDream.resumeMessage(title: title + title, facts: MemoryDream.Facts(), line: nil)
    check(msg.contains("接着办「\(title + title)」") && !msg.contains("…"), "接着办那句：标题写全")
}

// MARK: - 15. 判断准不准、够不够主动（看了几天真的日报以后改的）：「不用接着办」写了理由就认、在跟的事每天核实、找过你的、
// 其它项目里等你定的、做完了没有由 TapKite 数（缺了追一句）、日报没交回不算做完、换后端、不认识的命令行工具只许读

section("「不用接着办」：停在半路只是线索，写了理由就认；没写理由不认；交给助手办没办成的还要依据") {
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    // 打个招呼就停了的对话：按记录「做到一半断了」，其实没有要办的事
    let hello = dated(conv([user("哈喽哈喽"), ai("收到。", error: "已停止")]), 0.3)
    let plan = MemoryDream.plan(all: [hello], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(plan.reviewed.first?.facts.ending, "用户中途停掉了最后一轮（没做完）", "（构造）按记录是被停掉的")
    func run(_ item: String, plan p: MemoryDream.DreamPlan) -> MemoryDream.DreamConcludeResult {
        MemoryDream.conclude(.init(plan: p, name: "x", output: "{\"items\":[\(item)]}", before: [:], after: [:], stats: DreamStats()))
    }
    let r = run("{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"打招呼\",\"evidence\":\"只说了一句哈喽就停了，没有交代要办的事\"}", plan: plan)
    eq(r.report.todo.count, 0, "写了理由：不列进要你接着办的")
    eq(r.report.done.map(\.kind), [.notTodo], "「这一轮办完的」里留一行")
    eq(r.report.done.first?.evidence, "只说了一句哈喽就停了，没有交代要办的事", "那一行写着理由")
    eq(r.verdicts[hello.id]?.verdict, "not_todo", "判断记了账")
    let marks = MemoryDream.nextMarks([:], all: [hello], displayed: r.displayed, held: r.held, verdicts: r.verdicts, now: today)
    eq(ids(MemoryDream.openItems([hello], marks: marks, since: today, now: today.addingTimeInterval(day))), [], "下一轮不再带")
    // 判断错了能拿回来：那一行能打开那份对话（接着说一句，对话有了新的一轮，下一轮照新的重新看）
    let row = putCards(DreamReportCards.daily(r.report)).first { $0.id == DreamCardID.done }?.rows.first
    eq(row?.actions.first.flatMap { AICardProtocol.conversationID(fromLink: $0.url) }, hello.id, "办完的那一行能打开那份对话")
    eq(row?.actions.first?.title, "打开对话", "按钮叫打开对话")
    check(DreamReportText.daily(r.report).contains("打招呼（判断不用接着办）：只说了一句哈喽就停了，没有交代要办的事"), "文档里也写着")
    eq(DreamReportText.keyLines(r.report), ["都收尾了：没有要你动手的，也没有在跟的事。"], "开头不再点名它")
    // 没写理由：不认，照旧列着、提醒一句
    let bare = run("{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"打招呼\"}", plan: plan)
    eq(bare.report.todo.count, 1, "没写理由：照旧列着")
    eq(bare.report.todo.first?.hint, "可能不用再办了；确定不用就点「不用了」", "提醒一句")
    check(bare.report.notes.contains { $0.contains("没写理由，不算") }, "明细里写为什么没认")
    // 出错断了的也一样（当场要看懂的一句话，过了那一刻就没用了）
    let broke = dated(conv([user("翻译一下"), ai("", error: "引擎返回错误")]), 0.3)
    let pb = MemoryDream.plan(all: [broke], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(run("{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"翻译一句话\",\"evidence\":\"当场想看懂屏幕上的一句话，过去十天了\"}", plan: pb).report.todo.count, 0, "出错断了的：写了理由也认")
    // 交给助手办、没办成的（你多半以为办了）：只有理由不够，要指出依据
    let bounced = dated(conv([user("订 12/12 的酒店"), ai("找到一家。", [hotel])], states: ["0/hotel": rec { $0.failed = "满房了"; $0.failedKey = "a0" }]), 0.3)
    let pf = MemoryDream.plan(all: [bounced], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    let noRef = run("{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"订酒店\",\"evidence\":\"看起来不需要了\"}", plan: pf)
    eq(noRef.report.todo.count, 1, "没办成的交回：没给依据不认")
    check(noRef.report.notes.contains { $0.contains("那件是交给助手办、没办成的，没给依据，不算") }, "明细里写为什么没认")
    let withRef = run("{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"订酒店\",\"evidence\":\"行程取消了\",\"evidence_where\":\"日历里那两天已经没有行程\"}", plan: pf)
    eq(withRef.report.todo.count, 0, "给了依据才认")
}

section("不认识的命令行工具只许读：查询算「看了一眼」（记进查了哪些地方、占预算），发送 / 新建 / 修改 / 删除的拦下；脚本里只是带着网址的字不算对外") {
    func c(_ cmd: String) -> ShellEffect { ShellCheck.classify(cmd, scope: scope, cwd: home + "/tapkite") }
    eq(c("chatcli im:messages --chat-id C1 --order 2 --limit 100"), .look(["chatcli im:messages（命令行）"]), "读消息：看了一眼")
    eq(c("chatcli search:message --query 设计稿"), .look(["chatcli search:message（命令行）"]), "搜消息：看了一眼")
    eq(c("chatcli docs:get --shortcut-id https://docs.example.com/doc/abc --mode webFetch"), .look(["chatcli docs:get（命令行）"]), "读文档：看了一眼")
    eq(c("chatcli --help"), .look(["chatcli（命令行）"]), "只有选项：看了一眼")
    for (cmd, why) in [("chatcli im:send --chat-id C1 --text 好的", "发消息"), ("chatcli im:reply --id 3 --text 收到", "回复"),
                       ("chatcli docs:create --title 周记", "新建文档"), ("chatcli pan:write ./a.txt", "上传"), ("chatcli im:recall --id 3", "撤回"),
                       ("chatcli docs update-block --id 3", "改文档"), ("mailcli send --to a@example.com", "发邮件"), ("todo add 买菜", "新建")] {
        if case .outward = c(cmd) { passed += 1 } else { failed += 1; print("  ✗ 应该拦下（\(why)）：\(cmd) → \(c(cmd))") }
    }
    // shell 的关键字不是程序：then / do / else 后面的命令照样分析，for … in 那一串是数据
    eq(c("for d in ~/tapkite/skills ~/tapkite/memory; do ls -ld \"$d\"; if [ -e \"$d/x\" ]; then echo 有; else echo 没有; fi; done"), .local, "循环和判断：不把 for / do / then 当成程序")
    if case .outward = c("if [ -e ~/x ]; then rm -rf ~/Projects/blog; fi") { passed += 1 } else { failed += 1; print("  ✗ then 后面删别处的：应该拦下") }
    if case .outward = c("for f in a b; do chatcli im:send --text $f; done") { passed += 1 } else { failed += 1; print("  ✗ do 后面发消息：应该拦下") }
    eq(c("while read l; do echo $l; done < ~/tapkite/memory/MEMORY.md"), .local, "while … do：本地")
    eq(c("python3 -c 'open(\"matters/x.md\",\"w\").write(\"运行 `sh a.sh`，见 https://docs.example.com/a\")'"), .local, "写进文件的字里有反引号和网址：本地")
    eq(ShellCheck.mutatingVerb(["im:messages"]), nil, "messages 不是 message：整词才算")
    eq(ShellCheck.mutatingVerb(["im:message-detail"]), nil, "看详情不算")
    eq(ShellCheck.mutatingVerb(["im:forward-messages"]), nil, "查转发的原消息不算")
    eq(ShellCheck.mutatingVerb(["docs", "update-block"]), "update", "第二个词也看")
    eq(ShellCheck.subcommands(["--chat-id", "C1", "./send-notes.md", "im:messages"]), ["C1", "im:messages"], "路径、选项不当子命令看")
    // 权限：查询放行、占一步预算；发送拒
    var meter = CheckMeter()
    let budget = DreamBudget()
    func d(_ cmd: String) -> DreamPolicy.Answer {
        DreamPolicy.decide(kind: .execute, title: "运行 " + cmd, detail: cmd, scope: scope, meter: &meter, now: today, budget: budget)
    }
    eq(d("chatcli search:message --query 设计稿"), .allow, "查询：放行")
    eq(meter.steps, 1, "占一步核实的预算")
    eq(d("chatcli im:send --chat-id C1 --text 好的"), .deny("运行 chatcli im:send --chat-id C1 --text 好的"), "发送：拒")
    eq(DreamActions.summarize([DreamToolUse(kind: .execute, title: "运行 chatcli", detail: "chatcli im:messages --chat-id C1")], scope: scope).looks,
       ["chatcli im:messages（命令行）"], "运行说明里写进「查了哪些地方」")
    eq(budget.lookSteps, 12 * 8 + 12, "预算：12 件 × 8 步，另给找过你的 12 步")
    // 解释器脚本：只是把带网址的字写进文件（事项里的文档链接）不算对外；自己发请求的、带着网址起别的程序的算
    eq(c("python3 - <<'PY'\nfrom pathlib import Path\nPath('matters/x.md').write_text('- https://docs.example.com/doc/abc（看文末）')\nPY"), .local, "heredoc 里带网址的字：本地")
    eq(c("python3 -B -c 'from pathlib import Path; Path(\"matters/x.md\").write_text(\"去哪看：https://docs.example.com/doc/abc\")'"), .local, "脚本把带网址的字写进事项：本地")
    for (cmd, why) in [("python3 -c 'import urllib.request; urllib.request.urlopen(\"https://example.com\")'", "脚本自己发请求"),
                       ("python3 -c 'import requests; requests.post(\"https://example.com\", json={})'", "requests"),
                       ("node -e 'fetch(\"https://example.com\")'", "fetch"),
                       ("python3 -c 'import subprocess; subprocess.run([\"curl\", \"-d\", \"x\", \"https://example.com\"])'", "带着网址起别的程序"),
                       ("python3 -c 'import webbrowser; webbrowser.open(\"https://example.com\")'", "打开浏览器")] {
        if case .outward = c(cmd) { passed += 1 } else { failed += 1; print("  ✗ 应该算对外（\(why)）：\(cmd) → \(c(cmd))") }
    }
}

section("到了该核实的事项：due.md 带上现在记的「到哪了 / 下一步 / 在等谁」；没记去哪看的让它自己找") {
    var a = Matter(id: "talk", title: "准备下个月的分享"); a.status = .active; a.stage = "讲稿在改"; a.next = "等主办方回时长"; a.sources = ["~/Projects/talk（看修改时间）"]
    var b = Matter(id: "trip", title: "订团建的车"); b.status = .waiting; b.waitingOn = "行政回报价"
    var s = MemoryDream.State(); s.watermark = today
    let plan = MemoryDream.plan(all: [], state: s, matters: [a, b], now: today, budget: DreamBudget(), reports: nil)
    eq(plan.due.map(\.id), ["trip", "talk"], "在等别人的在前，进行中的也在里面")
    eq(plan.mode, .agent, "有要核实的：开会话")
    let due = MemoryDream.dueList(plan)
    for k in ["# 到了该核实的事项（2 件，TapKite 挑的：没办完、今天还没核实过的；每件都要在 daily.json 的 checks 里有一条）",
              "## talk「准备下个月的分享」（进行中）", "- 现在记的：讲稿在改", "- 下一步记的：等主办方回时长", "  - ~/Projects/talk（看修改时间）",
              "## trip「订团建的车」（等别人）", "- 在等：行政回报价", "- 去哪看：还没记（按这件事里提到的人、仓库、文档自己找，找到了补进「去哪看最新情况」）"] {
        check(due.contains(k), "due.md 里有「\(k)」")
    }
}

section("做完了没有（纯函数）：日报没交、没判断的、没核实的、没看谁找过你、项目没写，各说一句；齐了为空") {
    var a = Matter(id: "talk", title: "准备下个月的分享"); a.status = .active
    var b = Matter(id: "trip", title: "订团建的车"); b.status = .waiting
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    let hello = dated(conv([user("哈喽哈喽"), ai("收到。", error: "已停止")]), 0.3)
    let act = extActivity([extBlog])
    let plan = MemoryDream.plan(all: [hello], state: s, matters: [a, b], now: today, budget: DreamBudget(), reports: nil, external: act)
    let after = ["talk": a, "trip": b]
    eq(MemoryDream.gaps(plan: plan, output: nil, after: after), ["这一轮没交回 daily.json"], "没写日报：只说这一条")
    eq(MemoryDream.gaps(plan: plan, output: "未完成：只更新了一件事项", after: after), ["daily.json 读不懂（不是一个 JSON 对象）"], "写成了一句话")
    eq(MemoryDream.gaps(plan: plan, output: "{}", after: after), ["daily.json 是空的（该有的字段一个都没有）"], "空对象")
    check(!MemoryDream.DreamOutput.parse("{}").delivered && !MemoryDream.DreamOutput.parse(nil).delivered && MemoryDream.DreamOutput.parse("{\"items\":[]}").delivered, "交没交回")
    let g = MemoryDream.gaps(plan: plan, output: "{\"headline\":\"今天没什么\"}", after: after)
    eq(g, ["pending.md 里 C1 还没判断（items）",
           "due.md 里还有 2 件没核实：trip、talk（去看了写进 checks，有变化再写进事项进度；查不到也在 checks 里写原因）",
           "还没看谁找过你（第 4 步，写 inbox；查不了就写 scanned: false 和原因）",
           "agents.md 里的项目还没写（projects）"], "四样都缺")
    // 核实过的三种算法：checks 里有一条（查不到也算）、事项里今天记了核实、办完了
    var checked = a; checked.progress = [MatterProgress(date: DreamDates.day(today), text: "核实（04:10 看 ~/Projects/talk）：讲稿昨天改过")]
    var finished = b; finished.status = .done
    eq(MemoryDream.uncheckedDue(plan: plan, checks: [], after: ["talk": checked, "trip": finished]).map(\.id), [], "事项里今天记了核实、办完了的：算")
    eq(MemoryDream.uncheckedDue(plan: plan, checks: ["trip.md"], after: after).map(\.id), ["talk"], "checks 里写了的（带 .md 也认）：算")
    eq(MemoryDream.uncheckedDue(plan: plan, checks: [], after: ["talk": a]).map(\.id), ["talk"], "文件没了的（并进别的事项了）：不追")
    let full = "{\"items\":[{\"key\":\"C1\",\"verdict\":\"not_todo\",\"evidence\":\"只是打招呼\"}],\"checks\":[{\"matter\":\"talk\",\"where\":\"~/Projects/talk\",\"found\":\"没变\",\"ok\":true},{\"matter\":\"trip\",\"where\":\"聊天\",\"found\":\"没有能读消息的工具\",\"ok\":false}],\"inbox\":{\"scanned\":false,\"note\":\"没有能读消息的工具\"},\"projects\":[{\"key\":\"P1\",\"did\":\"改了首页\",\"stopped\":\"改完了\"}]}"
    eq(MemoryDream.gaps(plan: plan, output: full, after: after), [], "齐了（查不到、查不了照实写也算交代了）")
    let n = MemoryDream.nudge(g)
    check(n.hasPrefix("还没做完，接着做") && n.contains("- pending.md 里 C1 还没判断（items）\n") && n.contains("最后只回一句「写好了」"), "追的那一句：一条一行")
}

section("换后端：首选的今天没做成、或者不支持自动执行，换一个能用的；都试过了还是首选的；只在要换的时候才去问别的后端能不能用") {
    var asked: [RewriteAgent] = []
    func pick(_ preferred: RewriteAgent, failed: [String] = [], ready: Set<RewriteAgent> = [.claude, .codex]) -> RewriteAgent {
        MemoryDream.pickAgent(preferred: preferred, failed: failed) { asked.append($0); return ready.contains($0) }
    }
    eq(pick(.claude), .claude, "没失败过：首选的")
    eq(asked, [], "没失败过不去问别的后端（不读登录信息）")
    eq(pick(.claude, failed: ["claude"]), .codex, "首选的今天没做成：换另一个")
    eq(pick(.codex, failed: ["codex"]), .claude, "反过来也一样")
    eq(pick(.claude, failed: ["claude"], ready: [.claude]), .claude, "另一个没登录：还是首选的")
    eq(pick(.claude, failed: ["claude", "codex"]), .claude, "都失败过：还是首选的")
    eq(pick(.pi), .claude, "首选的不支持自动执行：换一个能用的")
    eq(pick(.pi, ready: []), .pi, "没有别的可换：还是它（开始前照旧说明）")
    eq(pick(.pi, failed: ["claude"]), .codex, "换的那个今天也没做成：再换")
    // 记失败：记下是哪个后端；开始前检查没过的不记；换了一天从头记
    let a1 = MemoryDream.failed(nil, why: "连不上网络", preflight: false, now: today, agent: "codex")
    eq(a1.agents, ["codex"], "记下没做成的后端")
    eq(MemoryDream.failed(a1, why: "连不上网络", preflight: false, now: today, agent: "codex").agents, ["codex"], "同一个不重复记")
    eq(MemoryDream.failed(a1, why: "日报没交回", preflight: false, now: today, agent: "claude").agents, ["codex", "claude"], "两个都记")
    eq(MemoryDream.failed(a1, why: "网络不通", preflight: true, now: today, agent: "claude").agents, ["codex"], "开始前检查没过：不记")
    eq(MemoryDream.failed(a1, why: "连不上网络", preflight: false, now: today.addingTimeInterval(day), agent: "claude").agents, ["claude"], "换了一天从头记")
    eq(DreamSchedule.reason("no_report", budget: DreamBudget()), "Agent 没做完就停了，日报没交回", "没交回日报的说法")
    eq(MemoryDream.switchRemark(used: .claude, preferred: .claude), nil, "没换：不说")
    eq(MemoryDream.switchRemark(used: .codex, preferred: .pi), "这一轮是 Codex 整理的（Pi 不支持自动执行）", "换了：说是谁整理的、为什么")
    // 强度：后台整理不跟前台的低档走
    eq(ACPAgentPrefs.tidyEfforts("low"), ["high", "low"], "low：按 high 跑，模型没有 high 这一档就照原来的")
    eq(ACPAgentPrefs.tidyEfforts("medium"), ["high", "medium"], "medium 也是")
    eq(ACPAgentPrefs.tidyEfforts("high"), ["high"], "本来就不低：照旧")
    eq(ACPAgentPrefs.tidyEfforts("xhigh"), ["xhigh"], "更高的不压低")
    eq(ACPAgentPrefs.tidyEfforts(""), [], "没设的照旧（跟模型默认）")
    var prefs = ACPAgentPrefs(model: "m", effort: "low")
    eq(prefs.afterModel(.codex, current: "m", unattended: true).first { $0.category == "thought_level" }?.values, ["low"], "别的后台任务照设置的来")
    prefs.tidy = true
    eq(prefs.afterModel(.codex, current: "m", unattended: true).first { $0.category == "thought_level" }?.values, ["high", "low"], "整理那一轮先试 high")
}

section("找过你的：daily.json 的 inbox（写法宽一点也认）→ 日报一节（等你动手的在前）、开头点名、一张清单卡、和文档对得上；没查成不写这一节") {
    typealias O = MemoryDream.DreamOutput
    let json = """
    {"inbox": {"scanned": true, "items": [
      {"who": "老周", "at": "12-07 10:20", "where": "读书会群", "said": "下周的书单发群里了，大家看看"},
      {"who": "小林", "at": "12-07 15:38", "where": "私聊", "said": "周五能把初稿给我吗", "need": "回他周五能不能交初稿", "due": "周五", "matter": "blog-speed.md"},
      {"who": "阿青", "at": "12-07 16:02", "where": "装修群", "said": "报价单发你了", "need": "看一下报价单", "matter": "no-such"},
      {"at": "12-07 17:00", "said": "没写是谁的不要"}
    ]}}
    """
    let o = O.parse(json)
    eq(o.inbox?.scanned, true, "查了")
    eq(o.inbox?.items.map(\.who), ["老周", "小林", "阿青"], "没写是谁的丢掉")
    eq(o.inbox?.items[1].matter, "blog-speed", "事项名带 .md 的也认")
    eq(O.parse("{\"inbox\":[{\"from\":\"老周\",\"text\":\"在吗\"}]}").inbox, O.Inbox(scanned: true, items: [DreamInboxLine(who: "老周", said: "在吗")]), "直接写成数组、字段换了名的也认")
    eq(O.parse("{\"inbox\":{\"scanned\":false,\"note\":\"没有能读消息的工具\"}}").inbox, O.Inbox(scanned: false, note: "没有能读消息的工具"), "没查成：带原因")
    eq(O.parse("{\"inbox\":{\"items\":[]}}").inbox?.scanned, true, "没写 scanned、写了 items：当作查了")
    eq(O.parse("{\"items\":[]}").inbox, nil, "没交回这一节")

    let m = speedMatter(["2026-12-05 查出首页图片没压缩"])
    let r = roundResult(before: [m], after: [m], output: json)
    eq(r.report.inbox.map(\.who), ["小林", "阿青", "老周"], "等你动手的排前面")
    eq(r.report.inbox[0].matterTitle, "博客首页打开慢", "记成了事项的带上标题")
    eq(r.report.inbox[1].matter, nil, "写的事项不存在：去掉")
    check(r.report.notes.contains("找过你的：阿青 那条写的事项「no-such」不存在，没写"), "明细里记一笔")
    check(r.report.inboxScanned, "这一轮查了")
    let md = DreamReportText.daily(r.report)
    eq(DreamReportText.validate(md), [], "文档自检通过")
    check(md.contains("## 找过你的（3 条）\n\n1. 12-07 15:38 小林（私聊）：周五能把初稿给我吗。等你：回他周五能不能交初稿（最晚 周五）。已记成事项「博客首页打开慢」（matters/blog-speed.md）。\n"
                      + "2. 12-07 16:02 阿青（装修群）：报价单发你了。等你：看一下报价单。\n3. 12-07 10:20 老周（读书会群）：下周的书单发群里了，大家看看。\n"), "一条一行：什么时候、谁（在哪）、说了什么、等你做什么：\(md.components(separatedBy: "## 找过你的").last?.prefix(400) ?? "")")
    let order = ["## 要你接着办的", "## 找过你的", "## 今天做了什么"].map { md.range(of: $0)?.lowerBound }
    check(!order.contains(where: { $0 == nil }) && zip(order, order.dropFirst()).allSatisfy { $0.0! < $0.1! }, "排在要你接着办的后面、今天做了什么前面")
    eq(DreamReportText.keyLines(r.report).first, "**要你动手**：「小林：回他周五能不能交初稿」、「阿青：看一下报价单」", "开头「要你动手」点名等你动手的两条（只是知会的不点）")
    check(r.report.brief.contains { $0.hasPrefix("看了 ") && $0.hasSuffix("以后谁找过你：3 条，2 条等你动手") }, "这一轮整理里说从哪一刻看起、几条：\(r.report.brief)")
    eq(r.meta.inbox?.count, 3, "元信息里也有（设置页凭它画）")
    let cards = putCards(DreamReportCards.daily(r.report))
    eq(DreamReportText.consistency(md, cards: cards), [], "卡片和文档对得上")
    let card = cards.first { $0.id == DreamCardID.inbox }
    eq(card?.rows.map(\.title), ["小林（私聊）", "阿青（装修群）", "老周（读书会群）"], "清单卡一条一行")
    eq(card?.rows.first?.sub, "12-07 15:38 · 周五能把初稿给我吗 · 等你：回他周五能不能交初稿（最晚 周五） · 已记成事项「博客首页打开慢」", "小字：什么时候、说了什么、等你做什么")
    check(card?.actions.isEmpty == true && card?.rows.allSatisfy { $0.actions.isEmpty } == true, "不放按钮")
    eq(card?.note, "3 条", "标题旁的条数")
    eq(cards.first { $0.id == DreamCardID.report }?.rows.first { $0.title.hasPrefix("找过你的") }?.sub, "2 条等你回话或动手", "日报入口那张也有一行")
    eq(DreamCardID.group(DreamCardID.inbox), .inbox, "卡片分组认得出")
    check(MemoryDream.fallbackSay(r.report).contains("小林在等你：回他周五能不能交初稿，另有一条消息也等你回。"), "对话里那几句也说：\(MemoryDream.fallbackSay(r.report))")
    // 多了：只列前几条，其余写还有几条在日报里
    var many = r.report
    many.inbox = (1...8).map { DreamInboxLine(who: "同事\($0)", at: "12-07 1\($0 % 10):00", said: "第 \($0) 条") }
    let manyCards = putCards(DreamReportCards.daily(many))
    eq(manyCards.first { $0.id == DreamCardID.inbox }?.note, "先列 5 条，还有 3 条在日报里", "放不下的写清还有几条")
    eq(DreamReportText.consistency(DreamReportText.daily(many), cards: manyCards), [], "多了也对得上")
    // 查了、没人找：留一节说一句（知道是看过的）
    let none = roundResult(before: [m], after: [m], output: "{\"inbox\":{\"scanned\":true,\"items\":[]}}")
    let noneMD = DreamReportText.daily(none.report)
    check(noneMD.contains("## 找过你的（0 条）\n\n") && noneMD.contains("以后没有人找你。"), "查了没人找：写一句")
    eq(DreamReportText.validate(noneMD), [], "自检通过")
    eq(none.meta.inbox, [], "元信息里是空数组（查了）")
    eq(DreamReportText.consistency(noneMD, cards: putCards(DreamReportCards.daily(none.report))), [], "对得上")
    // 没查成：不写这一节，「这一轮整理」里照实说原因
    let missed = roundResult(before: [m], after: [m], output: "{\"inbox\":{\"scanned\":false,\"note\":\"没有能读消息的工具\"}}")
    check(!DreamReportText.daily(missed.report).contains("## 找过你的"), "没查成：不写这一节")
    check(missed.report.brief.contains("这次没查谁找过你：没有能读消息的工具，下次从上次看到的地方接着查"), "这一轮整理里说原因")
    eq(missed.meta.inbox, nil, "元信息里没有")
    check(!missed.report.inboxScanned, "不算查了（下一轮从原来的地方接着看）")
    // 设置里关了「看谁找过你」：提示语里那一步写明不查、TapKite 不追、交回了也不用、日报里一个字不提
    var s0 = MemoryDream.State(); s0.watermark = today.addingTimeInterval(-day)
    let chat = dated(conv([user("给博客换个主题"), ai("挑好了三套。")]), 0.3)
    let off = MemoryDream.plan(all: [chat], state: s0, matters: [m], now: today, budget: DreamBudget(), reports: nil, inbox: false)
    eq(off.inboxSince, nil, "关了：这一轮不查")
    let offPrompt = MemoryDream.prompt(dir: runDir, plan: off, budget: DreamBudget())
    check(offPrompt.contains("第 4 步 找过用户的人\n用户在设置里关了这一步：不要去查谁找过他") && !offPrompt.contains("只读地查 "), "提示语：那一步写明不查")
    let steps = ["第 3 步 只读地核实进度", "第 4 步 找过用户的人", "第 5 步 没办完的事", "第 6 步 写"].map { offPrompt.range(of: $0)?.lowerBound }
    check(!steps.contains(where: { $0 == nil }) && zip(steps, steps.dropFirst()).allSatisfy { $0.0! < $0.1! }, "步骤的编号不变")
    check(!MemoryDream.gaps(plan: off, output: "{\"items\":[]}", after: ["blog-speed": m]).contains { $0.contains("找过你") }, "TapKite 不追这一步")
    let offR = MemoryDream.conclude(.init(plan: off, name: "x", output: json, before: ["blog-speed": m], after: ["blog-speed": m], stats: DreamStats()))
    check(offR.report.inbox.isEmpty && !offR.report.inboxScanned && offR.meta.inbox == nil, "交回了也不用")
    check(!DreamReportText.daily(offR.report).contains("找过你"), "日报里一个字不提")
    check(offR.report.notes.contains("找过你的：设置里关了，没查"), "明细里记一笔")
}

section("其它项目里等你定的：projects 的 asks（一件一句；空话、带路径、太长的不用）→ 日报那一节多一行、卡片上带着、开头点名") {
    typealias O = MemoryDream.DreamOutput
    let o = O.parse("{\"projects\":[{\"key\":\"p1\",\"did\":\"改了首页\",\"stopped\":\"改完了\",\"asks\":[\"什么时候合并首页那个改动\",\"什么时候合并首页那个改动\",\"要不要发新版\",\"见对话\",\"cd ~/Projects/blog && git push\",\"\"]},{\"key\":\"P2\",\"did\":\"分好了\",\"stopped\":\"完了\",\"asks\":\"截图文件夹删不删\"}]}")
    eq(o.projects.map(\.asks.count), [5, 1], "数组、一个字符串都认（空的丢掉）")
    var notes: [String] = []
    let ps = MemoryDream.projectItems(o.projects, activity: extActivity([extBlog, extDownloads]), after: [:], notes: &notes)
    eq(ps.first?.asks, ["什么时候合并首页那个改动", "要不要发新版"], "重复的去掉；空话、带路径命令的不用")
    eq(ps.last?.asks, ["截图文件夹删不删"], "写成一个字符串的")
    check(notes.contains { $0.contains("等你定的一件写成了空话，没写") } && notes.contains { $0.contains("等你定的一件带了路径或命令，没写") }, "为什么没用记进明细")
    let md = DreamProjectsText.daily(ps)
    check(md.contains("- 等你定：\n  1. 什么时候合并首页那个改动\n  2. 要不要发新版\n"), "两件以上一件一行")
    check(md.contains("- 等你定：截图文件夹删不删\n"), "只有一件写在同一行")
    var r = sampleReport(todo: 1)
    r.projects = ps
    let full = DreamReportText.daily(r)
    eq(DreamReportText.validate(full), [], "文档自检通过")
    eq(DreamReportText.keyLines(r).first, "**要你动手**：「第 1 件事」、「blog」里等你定：什么时候合并首页那个改动、「blog」里等你定：要不要发新版，还有 1 件", "开头点名：要你接着办的在前，再是项目里等你定的")
    let cards = putCards(DreamReportCards.daily(r))
    eq(DreamReportText.consistency(full, cards: cards), [], "卡片和文档对得上")
    check(cards.first { $0.id == DreamCardID.projects }?.rows.first?.sub?.hasSuffix(" · 等你定：什么时候合并首页那个改动；要不要发新版") == true, "卡片那一行带着")
    check(MemoryDream.fallbackSay(r).contains("「blog」里有三件事等你定（2 个项目）。"), "对话里那几句也说：\(MemoryDream.fallbackSay(r))")
    // 没有等你定的：和以前一样（不多一行、元信息里没有这个字段）
    var none: [String] = []
    let plain = MemoryDream.projectItems([.init(key: "P1", did: "改了首页", stopped: "改完了")], activity: extActivity([extBlog]), after: [:], notes: &none)
    eq(plain.first?.asks, nil, "没有就是 nil")
    check(!DreamProjectsText.daily(plain).contains("等你定"), "不多一行")
    // 以前的日报元信息（没有 asks）照样读得出
    let old = "{\"key\":\"P1\",\"name\":\"blog\",\"root\":\"/x\",\"agents\":[\"Claude Code\"],\"sessions\":1,\"rounds\":2,\"started\":0,\"ended\":0,\"did\":\"改了首页\",\"stopped\":\"改完了\",\"cut\":false}"
    check((try? JSONDecoder().decode(DreamProject.self, from: Data(old.utf8))) != nil, "旧元信息里的项目照样读得出")
}

section("在跟的事这一轮没核实到的照实说；今天最大的进展先说你自己做出结果的；候选升成正式记忆认得出（名字写在 frontmatter 里）") {
    // 没核实到的：点名
    var a = Matter(id: "talk", title: "准备下个月的分享"); a.status = .active
    var b = Matter(id: "trip", title: "订团建的车"); b.status = .waiting; b.waitingOn = "行政回报价"
    let r = roundResult(before: [a, b], after: [a, b], output: "{\"checks\":[{\"matter\":\"trip\",\"where\":\"聊天\",\"found\":\"行政还没回\",\"ok\":true}],\"inbox\":{\"scanned\":true,\"items\":[]}}")
    check(r.report.brief.contains("有 1 件在跟的事这次没核实到，写的还是上次记的样子：「准备下个月的分享」"), "没核实到的点名：\(r.report.brief)")
    check(r.report.notes.contains("到期没核实到的事项 1 件：talk"), "明细里也有")
    let all = roundResult(before: [a, b], after: [a, b], output: "{\"checks\":[{\"matter\":\"trip\",\"where\":\"聊天\",\"found\":\"行政还没回\",\"ok\":true},{\"matter\":\"talk\",\"where\":\"讲稿\",\"found\":\"没查到，文件夹不在了\",\"ok\":false}]}")
    check(!all.report.brief.contains { $0.contains("没核实到") }, "都交代了（查不到也算）：不说这一句")
    // 今天最大的进展：别人办完、整理时核实到的事项，排在你自己做出结果的事后面
    var rep = DailyReport(name: "x", date: today, headline: "")
    rep.today = [DreamMatterToday(id: "reply", title: "回复版本里的优化项", summary: "", status: .done, change: "同事已经在群里回了", entries: [], stage: "", next: "")]
    rep.groups = [DreamWorkGroup(matter: nil, title: DreamReportLayout.otherGroup,
                                 items: [workItem("排查打字卡顿", why: "打字有点卡", did: "重启了一个后台进程", result: "占用从 100% 降到 0", weight: 5, top: true)])]
    eq(DreamReportText.biggest(rep), "「排查打字卡顿」占用从 100% 降到 0", "先说你自己做出结果的")
    rep.groups = [DreamWorkGroup(matter: "reply", title: "回复版本里的优化项", status: .done,
                                 items: [workItem("回复优化项", matter: "reply", why: "同事问", did: "回了", result: "同事知道跟哪一期了", weight: 5, top: true)])]
    eq(DreamReportText.biggest(rep), "「回复版本里的优化项」办完了：同事知道跟哪一期了", "你今天动过手、又办完了的事项：还是它最大")
    rep.groups = []
    eq(DreamReportText.biggest(rep), "「回复版本里的优化项」办完了：同事已经在群里回了", "今天别的什么都没做：说办完的那件")
    // 打个招呼就停了、判断不用接着办的那份对话：照样列在今天做了什么里，但不算进展、不摊开
    var st = MemoryDream.State(); st.watermark = today.addingTimeInterval(-day)
    let hello = dated(conv([user("哈喽哈喽"), ai("收到。", error: "已停止")]), 0.3)
    let real = dated(conv([user("下载文件夹太乱了，整理一下"), ai("按类型分好了 4 个文件夹。")]), 0.2)
    let plan = MemoryDream.plan(all: [hello, real], state: st, matters: [], now: today, budget: DreamBudget(), reports: nil)
    let idx = Dictionary(uniqueKeysWithValues: plan.fresh.enumerated().map { ($0.element.id, String(format: "%02d", $0.offset + 1)) })
    let out = "{\"items\":[{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"打招呼\",\"evidence\":\"只说了一句就停了\"}],\"work\":[{\"convs\":[\"\(idx[hello.id]!)\"],\"title\":\"打招呼\",\"why\":\"说了一句哈喽\",\"did\":\"助手回了一句\",\"result\":\"没有后续委托\"},{\"convs\":[\"\(idx[real.id]!)\"],\"title\":\"整理下载文件夹\",\"why\":\"下载文件夹太乱\",\"did\":\"按类型分了 4 个文件夹\",\"result\":\"一眼找得到\"}]}"
    let rr = MemoryDream.conclude(.init(plan: plan, name: "x", output: out, before: [:], after: [:], stats: DreamStats()))
    eq(rr.report.work.map(\.title).sorted(), ["打招呼", "整理下载文件夹"], "两件都列着")
    eq(rr.report.work.first { $0.title == "打招呼" }?.trivial, true, "打招呼那件标成不算进展")
    eq(DreamReportText.biggest(rr.report), "「整理下载文件夹」一眼找得到（今天一共做了 2 件）", "最大的进展不会是那句招呼")
    check(MemoryDream.bestSentence(rr.report) == "今天最大的进展是「整理下载文件夹」：一眼找得到。", "说给你听的那句也是")
    let only = MemoryDream.conclude(.init(plan: MemoryDream.plan(all: [hello], state: st, matters: [], now: today, budget: DreamBudget(), reports: nil), name: "x",
                                          output: "{\"items\":[{\"key\":\"C1\",\"verdict\":\"not_todo\",\"title\":\"打招呼\",\"evidence\":\"只说了一句就停了\"}],\"work\":[{\"convs\":[\"01\"],\"title\":\"打招呼\",\"why\":\"说了一句哈喽\",\"did\":\"助手回了一句\",\"result\":\"没有后续委托\"}]}",
                                          before: [:], after: [:], stats: DreamStats()))
    check(!DreamReportText.keyLines(only.report).contains { $0.contains("今天最大的进展") }, "今天只有那句招呼：不写「今天最大的进展」：\(DreamReportText.keyLines(only.report))")
    // 候选升成正式记忆：候选的名字是中文、文件名是英文短名，凭新文件 frontmatter 里的 name 认
    let dir = tempDir("promote")
    try? "---\nname: 排查卡顿先给不重启的办法\ndescription: 卡顿时优先找不用重启整机的办法\ntype: feedback\n---\n\n先找不用重启的办法。\n".write(to: dir.appendingPathComponent("no-restart-first.md"), atomically: true, encoding: .utf8)
    var notes: [String] = []
    let lines = MemoryDream.memoryLines([DreamMemoryLine(file: "no-restart-first.md", change: "升级", what: "排查卡顿先给不重启的办法", why: "你说「尽可能不重启」")], convs: [[]],
                                        files: [("A", "no-restart-first.md"), ("D", MemoryDream.learningPrefix + "排查卡顿先给不重启的办法")], fresh: [],
                                        record: { _ in nil }, exists: { _ in false }, dir: dir, notes: &notes)
    eq(lines.map(\.change), ["从候选升上来"], "只有一条：升上来的那条记忆（不再多一行「候选去掉了…没有说明原因」）")
    eq(MemoryDream.memoryName(dir.appendingPathComponent("no-restart-first.md")), "排查卡顿先给不重启的办法", "读得出 frontmatter 里的 name")
    // 真的只是删了候选（没有对应的新记忆）：照旧一条
    var n2: [String] = []
    let dropped = MemoryDream.memoryLines([], convs: [], files: [("D", MemoryDream.learningPrefix + "装软件先用包管理器")], fresh: [], record: { _ in nil }, exists: { _ in false }, dir: dir, notes: &n2)
    eq(dropped.map(\.change), ["候选去掉了"], "只删了候选的照旧")
}

section("做完了没有由 TapKite 数（实例，假会话）：日报没交回 → 追一句；追过了还没有 → 这一轮不算做完（不出日报、不挪水位、记下后端）；下一次换后端，补齐了才出日报") {
    let oldRoot = AgentMemory.root, oldMatters = MatterStore.shared, oldReports = ReportStore.shared
    let oldCheck = DreamPreflight.check
    let defaults = UserDefaults.standard
    let domain = UserDefaults.argumentDomain
    let original = defaults.volatileDomain(forName: domain)
    defer {
        defaults.setVolatileDomain(original, forName: domain)
        DreamPreflight.check = oldCheck
        AgentMemory.root = oldRoot
        MatterStore.shared = oldMatters
        ReportStore.shared = oldReports
    }
    var values = original
    values["keepHistory"] = true
    defaults.setVolatileDomain(values, forName: domain)
    let root = tempDir("gate")
    AgentMemory.root = root
    AgentMemory.ensureLayout()
    MatterStore.shared = MatterStore(dir: root.appendingPathComponent("matters"))
    MatterStore.shared.ensureLayout()
    ReportStore.shared = ReportStore(root: root)
    MemoryDream.writeState(MemoryDream.State())
    try? matterText(title: "等朋友回消息确认周末的安排", status: "waiting", waiting: "朋友回消息", sources: ["聊天记录"], progress: ["2026-12-08 发了邀请"])
        .write(to: MatterStore.shared.url("weekend-plan"), atomically: true, encoding: .utf8)
    let now = when(9, 9)
    let history = History(dir: nil)
    let dream = MemoryDream()
    dream.budget.maxNudges = 2
    dream.clock = { now }
    dream.agentScan = { nil }
    dream.agent = { .claude }
    dream.agentReady = { $0 == .codex }
    dream.gitCheck = { nil }
    dream.history = { history }
    dream.idleProbe = { 0 }
    dream.isScreenLocked = { false }
    DreamPreflight.check = { _, done in done(nil) }
    var notices: [String] = [], opened: [UUID] = [], used: [RewriteAgent] = []
    dream.notify = { notices.append($0) }
    dream.openReport = { opened.append($0) }

    // 第一次：三遍都只回一句话、没交日报
    let lazy = LocalDreamSession()
    lazy.writesReport = false
    dream.openSession = { agent, _, _, reply in used.append(agent); reply(.success(lazy)) }
    dream.run(manual: true)
    eq(used, [.claude], "先用首选的后端")
    eq(lazy.prompts.count, 1, "发出了提示语")
    check(lazy.prompts[0].contains("## weekend-plan") == false && lazy.runDirectory != nil, "（构造）提示语里有这一轮的目录")
    lazy.finish()
    eq(lazy.prompts.count, 2, "没交日报就说做完了：追一句")
    check(lazy.prompts[1].hasPrefix("还没做完，接着做") && lazy.prompts[1].contains("这一轮没交回 daily.json"), "追的那句说缺什么：\(lazy.prompts.last ?? "")")
    check(dream.running && ReportStore.shared.list().isEmpty, "还在跑、没出日报")
    lazy.finish()
    eq(lazy.prompts.count, 3, "还没交：再追一句（最多两句）")
    lazy.finish()
    check(!dream.running, "追过两句还没有：停")
    eq(ReportStore.shared.list().count, 0, "日报没交回：不出日报（不拿记录拼一份）")
    var st = MemoryDream.readState()
    eq(st.attempts?.failures, 1, "算一次没做成")
    eq(st.attempts?.lastError, "Agent 没做完就停了，日报没交回", "原因")
    eq(st.attempts?.agents, ["claude"], "记下是哪个后端")
    check(st.lastRun == nil && st.watermark == nil && st.inboxSince == nil, "不挪水位、不算查过谁找过你")
    eq(notices, ["这次整理没做成：Agent 没做完就停了，日报没交回。过一会儿会自己再试。"], "手动的当场说一句")
    eq(lazy.closes, 1, "会话关了")

    // 第二次：换了后端；第一遍没交，第二遍交了但没核实、没看谁找过你，第三遍补齐
    notices.removeAll()
    dream.budget.maxNudges = 3
    let careful = LocalDreamSession()
    careful.writesReport = false
    dream.openSession = { agent, _, _, reply in used.append(agent); reply(.success(careful)) }
    dream.run(manual: true)
    eq(used, [.claude, .codex], "首选的今天没做成：这一轮换另一个")
    guard let dir = careful.runDirectory else { check(false, "拿到这一轮的目录"); return }
    check((try? String(contentsOfFile: dir + "/due.md", encoding: .utf8))?.contains("## weekend-plan「等朋友回消息确认周末的安排」（等别人）") == true, "due.md 里有那件在等别人的事")
    check(careful.prompts[0].contains("只读地查 \(DreamDates.stamp(now.addingTimeInterval(-3 * 86400))) 到现在"), "找过你的：上一轮没查成，还是从 3 天前看起")
    careful.finish()
    eq(careful.prompts.count, 2, "第一遍没交：追一句")
    try? "{\"headline\":\"周末的安排还在等朋友回\",\"items\":[]}".write(toFile: dir + "/daily.json", atomically: true, encoding: .utf8)
    careful.finish()
    eq(careful.prompts.count, 3, "交了日报但还缺：再追一句")
    check(careful.prompts[2].contains("due.md 里还有 1 件没核实：weekend-plan") && careful.prompts[2].contains("还没看谁找过你") && !careful.prompts[2].contains("没交回"), "说清还缺哪两样：\(careful.prompts[2])")
    try? "{\"headline\":\"朋友回了，周六可以\",\"items\":[],\"checks\":[{\"matter\":\"weekend-plan\",\"where\":\"聊天记录\",\"found\":\"朋友回了，周六可以\",\"ok\":true}],\"inbox\":{\"scanned\":true,\"items\":[{\"who\":\"小林\",\"at\":\"12-08 21:10\",\"where\":\"私聊\",\"said\":\"周五能把初稿给我吗\",\"need\":\"回他周五能不能交初稿\"}]}}"
        .write(toFile: dir + "/daily.json", atomically: true, encoding: .utf8)
    careful.finish()
    eq(careful.prompts.count, 3, "补齐了：不再追")
    check(!dream.running, "做完了")
    let listed = ReportStore.shared.list()
    eq(listed.map(\.meta.kind), [.daily], "出了日报")
    let meta = listed.first?.meta
    check(meta?.notes.contains { $0.hasPrefix("做完第 1 遍还缺：这一轮没交回 daily.json") } == true && meta?.notes.contains { $0.hasPrefix("做完第 2 遍还缺：due.md 里还有 1 件没核实") } == true, "追过什么记进运行明细")
    eq(meta?.inbox?.map(\.who), ["小林"], "找过你的进了元信息")
    let md = ReportStore.shared.readMarkdown(.daily, meta?.name ?? "") ?? ""
    check(md.contains("- **要你动手**：「小林：回他周五能不能交初稿」") && md.contains("## 找过你的（1 条）"), "日报里有找过你的、开头点了名")
    check(!md.contains("没核实到"), "到期的事项核实了：不说没核实到")
    check(md.contains("- 这一轮是 Codex 整理的（Claude Code 今天没做成）"), "换了后端整理：日报末尾说一句是谁整理的")
    st = MemoryDream.readState()
    eq(st.attempts, nil, "做成了：清掉失败记录")
    eq(st.inboxSince, now, "找过你的看到了这一轮开始的那一刻")
    eq(st.lastRun, now, "记下做成的时间")
    eq(opened.count, 1, "手动的：做完打开日报")
    check(notices.isEmpty, "没有别的提示")
}

// MARK: - 收拾：写成流水账的记忆、现状、该清的候选

/// 在一个临时的记忆目录里写几份文件
func memoryFixture(_ tag: String, _ files: [String: String]) -> URL {
    let dir = tempDir(tag)
    for (name, text) in files {
        let url = dir.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    return dir
}
func filler(_ n: Int) -> String { String(repeating: "写", count: n) }

section("收拾：按字数挑出写长了的记忆和现状（超得最多的在前、一晚有上限）；候选里采用成技能的、只出现一次放久了的") {
    let old = DreamDates.day(today.addingTimeInterval(-20 * day)), recent = DreamDates.day(today.addingTimeInterval(-3 * day))
    let learning = """
    - 下载视频存到下载文件夹：默认存「下载」（证据 cases/\(old)-video.md，出现 2 次，已采用为技能 video-download（2026-12-03））
    - 提示词里不写出处：只写规则本身（证据 cases/\(old)-prompt.md，出现 1 次）
    - 改网页先截图：发布前先截图（证据 cases/\(recent)-shot.md，出现 1 次）
    - 解释用卡片：想看卡片（证据 cases/\(old)-card.md，出现 2 次，同一份对话）
    - 没写证据的一条：就一句话（出现 1 次）
    """
    let dir = memoryFixture("tidy-pick", [
        "MEMORY.md": filler(9000), "LEARNING.md": learning,
        "project-blog.md": filler(AgentMemory.fileLimit * 2), "project-site.md": filler(AgentMemory.fileLimit + 1),
        "project-app.md": filler(AgentMemory.fileLimit), "feedback-short.md": "写短一点",
        "now/project-blog.md": filler(AgentMemory.nowLimit * 3), "now/project-site.md": filler(AgentMemory.nowLimit),
        "cases/2026-12-01-long.md": filler(9000), ".hidden.md": filler(9000),
    ])
    let all = MemoryDream.tidyTargets(dir: dir, budget: DreamBudget(tidyFiles: 10))
    eq(all.map(\.file), ["now/project-blog.md", "project-blog.md", "project-site.md"], "只挑超了的记忆和现状：索引、候选、证据、隐藏文件、刚好到上限的不算；超得最多的在前")
    eq(all.map(\.chars), [AgentMemory.nowLimit * 3, AgentMemory.fileLimit * 2, AgentMemory.fileLimit + 1], "记下整理前多少字")
    eq(all.map(\.limit), [AgentMemory.nowLimit, AgentMemory.fileLimit, AgentMemory.fileLimit], "现状和记忆各有各的上限")
    eq(all.map(\.isNow), [true, false, false], "认得出哪份是现状")
    eq(MemoryDream.tidyTargets(dir: dir, budget: DreamBudget(tidyFiles: 2)).map(\.file), ["now/project-blog.md", "project-blog.md"], "一晚最多收几份")
    eq(MemoryDream.tidyTargets(dir: tempDir("tidy-none"), budget: DreamBudget()), [], "空目录：没有")
    let sweep = MemoryDream.candidateSweep(dir: dir, asked: [], now: today, budget: DreamBudget())
    eq(sweep.adopted, ["下载视频存到下载文件夹"], "已经采用成技能的：该去掉那一行")
    eq(sweep.stale, ["提示词里不写出处"], "只出现过一次、证据是两周多以前的：问一句；刚记的、出现过两次的、看不出哪天的不问")
    eq(MemoryDream.candidateSweep(dir: dir, asked: ["提示词里不写出处"], now: today, budget: DreamBudget()).stale, [], "问过的不再问")
    eq(MemoryDream.candidateSweep(dir: dir, asked: [], now: today, budget: DreamBudget(staleCandidateDays: 30)).stale, [], "天数可调")
    // tidy.md
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    var plan = MemoryDream.plan(all: [dated(conv([user("给博客换个主题"), ai("挑好了三套。")]), 0.3)], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(MemoryDream.tidyList(plan), nil, "没有该收拾的：不写 tidy.md")
    plan.tidy = Array(all.prefix(2)); plan.sweep = sweep
    let list = MemoryDream.tidyList(plan) ?? ""
    check(list.contains("memory/now/project-blog.md：现在 \(AgentMemory.nowLimit * 3) 字，收到 \(AgentMemory.nowLimit) 字以内（现状：只留此刻算数的）")
          && list.contains("memory/project-blog.md：现在 \(AgentMemory.fileLimit * 2) 字，收到 \(AgentMemory.fileLimit) 字以内\n"), "每份写明现在多少字、收到多少字以内：\(list)")
    check(list.contains("已经采用成技能的候选") && list.contains("- 下载视频存到下载文件夹\n") && !list.contains("提示词里不写出处"), "该去掉的候选行列在后面；放久了的不交给模型（那是问用户的）")
    check(!list.contains("~/tapkite"), "路径换成实际的记忆目录（测试里不是 ~/tapkite）")
    let run = tempDir("tidy-run")
    _ = MemoryDream.prepare(plan, dir: run, all: [])
    check(FileManager.default.fileExists(atPath: run.appendingPathComponent(MemoryDream.tidyFile).path), "材料里写出 tidy.md")
    plan.tidy = []; plan.sweep = .init()
    let run2 = tempDir("tidy-run2")
    _ = MemoryDream.prepare(plan, dir: run2, all: [])
    check(!FileManager.default.fileExists(atPath: run2.appendingPathComponent(MemoryDream.tidyFile).path), "没有该收拾的：材料里没有这个文件")
}

section("收拾：做完 TapKite 数字数——收到上限以内 / 短了两成以上算收短，说了为什么留着的认，没动的追一句") {
    let big = AgentMemory.fileLimit * 2
    let targets = [MemoryDream.TidyTarget(file: "project-a.md", chars: big, limit: AgentMemory.fileLimit),
                   MemoryDream.TidyTarget(file: "project-b.md", chars: big, limit: AgentMemory.fileLimit),
                   MemoryDream.TidyTarget(file: "project-c.md", chars: big, limit: AgentMemory.fileLimit),
                   MemoryDream.TidyTarget(file: "project-d.md", chars: big, limit: AgentMemory.fileLimit),
                   MemoryDream.TidyTarget(file: "project-e.md", chars: big, limit: AgentMemory.fileLimit),
                   MemoryDream.TidyTarget(file: "now/project-a.md", chars: AgentMemory.nowLimit * 2, limit: AgentMemory.nowLimit)]
    let dir = memoryFixture("tidy-after", [
        "project-a.md": filler(AgentMemory.fileLimit - 100),          // 收到上限以内
        "project-b.md": filler(Int(Double(big) * 0.75)),               // 还超，但短了两成以上
        "project-c.md": filler(big - 10),                              // 几乎没动，说了原因
        "project-d.md": filler(big),                                   // 没动
        "now/project-a.md": filler(AgentMemory.nowLimit * 2),          // 现状没动
    ])                                                                 // project-e.md 删掉了
    let r = MemoryDream.tidyOutcome(targets, kept: ["project-c": "全是文档链接，没有进度"], dir: dir, budget: DreamBudget())
    eq(r.map(\.state), [.done, .done, .kept("全是文档链接，没有进度"), .untouched, .done, .untouched], "六种情况各认各的（留着的原因写文件名不带 .md 也认；文件没了算收拾过）")
    eq(r.map(\.chars), [AgentMemory.fileLimit - 100, Int(Double(big) * 0.75), big - 10, big, 0, AgentMemory.nowLimit * 2], "现在多少字")
    eq(MemoryDream.tidyOutcome([], kept: [:], dir: dir, budget: DreamBudget()), [], "没有要收的")
    // 追一句
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    var plan = MemoryDream.plan(all: [], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    plan.inboxSince = nil
    plan.tidy = targets
    let g = MemoryDream.gaps(plan: plan, output: "{\"headline\":\"今天没什么\",\"tidy\":[{\"file\":\"project-c.md\",\"kept\":\"全是文档链接，没有进度\"}]}", after: [:], memoryDir: dir)
    eq(g.count, 1, "只追没动的")
    check(g.first?.contains("tidy.md 里还有没收短的：project-d.md（现在 \(big) 字，要 \(AgentMemory.fileLimit) 字以内）、now/project-a.md（现在 \(AgentMemory.nowLimit * 2) 字，要 \(AgentMemory.nowLimit) 字以内）") == true
          && g.first?.contains("在 daily.json 的 tidy 里写 kept 和原因") == true, "点名、说清要收到多少、压不下来怎么交代：\(g)")
    try? filler(100).write(to: dir.appendingPathComponent("project-d.md"), atomically: true, encoding: .utf8)
    try? filler(100).write(to: dir.appendingPathComponent("now/project-a.md"), atomically: true, encoding: .utf8)
    eq(MemoryDream.gaps(plan: plan, output: "{\"headline\":\"今天没什么\",\"tidy\":[{\"file\":\"project-c.md\",\"why\":\"全是文档链接\"}]}", after: [:], memoryDir: dir), [], "都收了 / 交代了：不追（原因写成 why 也认）")
    eq(MemoryDream.DreamOutput.parse("{\"tidy\":[{\"file\":\"a.md\",\"kept\":\"\"},{\"kept\":\"没写是哪份\"},{\"file\":\"b.md\",\"kept\":\"都是链接\"}]}").tidyKept, ["b.md": "都是链接"], "原因空着、没写文件的不算交代")
}

section("收拾：提示语——有该收拾的才多出 tidy.md、「收拾」那一条和 tidy 字段；现状和「纠正要提炼」两条一直在") {
    var s = MemoryDream.State(); s.watermark = today.addingTimeInterval(-day)
    var plan = MemoryDream.plan(all: [dated(conv([user("给博客换个主题"), ai("挑好了三套。")]), 0.3)], state: s, matters: [], now: today, budget: DreamBudget(), reports: nil)
    let plain = MemoryDream.prompt(dir: runDir, plan: plan, budget: DreamBudget())
    for k in ["tidy.md", "- 收拾（", "\"tidy\":", "已经采用成技能"] { check(!plain.contains(k), "没有该收拾的：提示语里不提「\(k)」") }
    for k in ["现状（", "/memory/now/<和项目档案同名>.md", "已经稳定的升进项目档案", "项目办完了、停了的，这份现状删掉", "不算 memory 里的一条",
              "换个项目也成立的：单独记成一条 feedback", "项目有现状（", "进度以它和对话为准"] {
        check(plain.contains(k), "一直在的：\(k)")
    }
    plan.tidy = [MemoryDream.TidyTarget(file: "project-blog.md", chars: 7000, limit: AgentMemory.fileLimit)]
    plan.sweep = .init(adopted: ["下载视频存到下载文件夹"], stale: ["提示词里不写出处"])
    let p = MemoryDream.prompt(dir: runDir, plan: plan, budget: DreamBudget())
    for k in ["- tidy.md：该收拾的（TapKite 按字数挑的）：写长了的记忆和现状 1 份、该去掉的候选 1 行；没有新对话也要做。",
              "- 收拾（tidy.md 里的每一份）", "整份重写", "只留几周都不会变的", "挪进", "只留最新那句", "同一个链接只留一处", "「上次确认」放在最后",
              "change 写「收短」", "不要硬删，在 daily.json 的 tidy 里写为什么留着", "TapKite 会数字数",
              "tidy.md 末尾列的候选已经采用成技能：从 LEARNING.md 里去掉那几行", "\"tidy\": [{\"file\":",
              "字数不用写，TapKite 数了会补上", "也写在这同一条里", "夹着以后还用得上的做法", "把那半句拆出来留下", "写明了去哪能查到", "这几行不用在 daily.json 的 memory 里交代"] {
        check(p.contains(k), "有该收拾的：\(k)")
    }
    check(!p.contains("提示词里不写出处"), "放久了的候选不交给模型处理")
    check(p.count - plain.count < 700, "多出来的不到 700 字（\(p.count - plain.count)）")
    plan.tidy = []
    let only = MemoryDream.prompt(dir: runDir, plan: plan, budget: DreamBudget())
    check(only.contains("tidy.md") && only.contains("从 LEARNING.md 里去掉那几行") && !only.contains("- 收拾（") && !only.contains("\"tidy\":"), "只有该去掉的候选行：不写「收拾」那一条和 tidy 字段")
    // 会话里的规则
    for k in ["- 现状：", "~/tapkite/memory/now/<和项目档案同名>.md", "## 现在到哪", "## 现在算数的版本", "## 正在做 / 停在哪", "## 在等谁", "## 这几天定下、还没进档案的", "## 细节去哪看",
              "整份改写、不往后加", "不超过 \(AgentMemory.nowLimit) 字", "不进 MEMORY.md 的索引、不用写证据", "接手一个项目先读档案、再读它",
              "档案只留几周都不会变的", "超过 \(AgentMemory.fileLimit) 字就该删改了", "没有的写进这个项目的现状", "换个项目还成不成立"] {
        check(AgentMemory.rules.contains(k), "会话里的记忆规则：\(k)")
    }
    check(AgentMemory.rules.count < 2500, "规则每个会话都带着：不超过 2500 字（\(AgentMemory.rules.count)）")
}

section("收拾：日报里怎么写——「收短」一条、从多少字到多少字、原因 TapKite 说得清；现状不算记忆的改动；这一轮整理多一两行；候选问一次") {
    let dir = memoryFixture("tidy-report", ["project-blog.md": "---\nname: project-blog\ndescription: 博客项目的仓库和文档\ntype: reference\n---\n\n" + filler(2000)])
    let done = MemoryDream.TidyResult(target: .init(file: "project-blog.md", chars: 7000, limit: AgentMemory.fileLimit), chars: 2060, state: .done)
    let files: [(status: String, path: String)] = [("M", "project-blog.md"), ("M", "MEMORY.md"), ("A", "now/project-blog.md"), ("M", "now/project-site.md")]
    var notes: [String] = []
    let silent = MemoryDream.memoryLines([], convs: [], files: files, fresh: [], record: { _ in nil }, exists: { _ in false }, dir: dir, tidied: [done], notes: &notes)
    eq(silent.map(\.file), ["project-blog.md"], "现状（now/）不在记忆的改动里一条条讲")
    eq(silent.first?.change, "收短", "收短了的写「收短」")
    eq(silent.first?.what, "从 7000 字收到 2060 字：进度挪去了现状，过时和重复的删了", "模型没交代：TapKite 按字数写")
    eq(silent.first?.why, "写到 7000 字了，里面混着进度和被后来取代的说法", "原因 TapKite 自己说得清")
    check(!notes.contains { $0.contains("没有说明原因") }, "不记成「没有说明原因」：\(notes)")
    var n2: [String] = []
    let told = MemoryDream.memoryLines([DreamMemoryLine(file: "project-blog.md", change: "收短", what: "包号和合并请求的进度挪去现状，三处重复的链接合成一处", why: "")], convs: [[]],
                                       files: files, fresh: [], record: { _ in nil }, exists: { _ in false }, dir: dir, tidied: [done], notes: &n2)
    eq(told.first?.what, "包号和合并请求的进度挪去现状，三处重复的链接合成一处（从 7000 字收到 2060 字）", "模型交代了挪走、删了什么：照它写，后面带上字数")
    check(n2.isEmpty, "没写为什么不算漏：\(n2)")
    var n3: [String] = []
    let plainEdit = MemoryDream.memoryLines([], convs: [], files: [("M", "project-blog.md")], fresh: [], record: { _ in nil }, exists: { _ in false }, dir: dir, notes: &n3)
    eq(plainEdit.first?.change, "更新", "没在收拾清单里的照旧是「更新」")
    eq(MemoryDream.memoryChanges(nameStatus: "M\tproject-blog.md\nA\tnow/project-blog.md\nM\tnow/project-site.md\nM\tMEMORY.md").memories, 1, "改了几条记忆：现状不算")
    // 这一轮整理、运行明细
    let left = MemoryDream.TidyResult(target: .init(file: "project-site.md", chars: 5000, limit: AgentMemory.fileLimit), chars: 4990, state: .untouched)
    let kept = MemoryDream.TidyResult(target: .init(file: "project-app.md", chars: 3400, limit: AgentMemory.fileLimit), chars: 3400, state: .kept("全是文档链接"))
    let nowDone = MemoryDream.TidyResult(target: .init(file: "now/project-blog.md", chars: 4000, limit: AgentMemory.nowLimit), chars: 900, state: .done)
    let sweep = MemoryDream.CandidateSweep(adopted: ["下载视频存到下载文件夹"], stale: ["提示词里不写出处", "改网页先截图"])
    let brief = MemoryDream.tidyBrief([done, left, kept, nowDone], sweep: sweep)
    eq(brief.count, 2, "两行")
    check(brief[0].contains("把 1 条写得太长的记忆收短了") && brief[0].contains("能撤销") && brief[0].contains("还有 1 条太长、这次没收下来：project-site.md（4990 字）"), "收短了几条、没收下来的点名（现状不算条数）：\(brief[0])")
    check(brief[1].contains("候选里有 2 条只出现过一次、放了很久没再遇到：「提示词里不写出处」、「改网页先截图」") && brief[1].contains("只问这一次"), "候选问一句：\(brief[1])")
    eq(MemoryDream.tidyBrief([kept, nowDone], sweep: .init()), [], "没有收短的记忆、也没有要问的：不多话")
    let detail = MemoryDream.tidyNotes([done, left, kept], sweep: sweep, nowFiles: ["now/project-blog.md"])
    check(detail.contains("收拾：project-blog.md 从 7000 字收到 2060 字") && detail.contains { $0.hasPrefix("收拾：project-site.md 还是 4990 字（上限 \(AgentMemory.fileLimit)），这一轮没收短") }
          && detail.contains("收拾：project-app.md 还是 3400 字（上限 \(AgentMemory.fileLimit)），留着的原因：全是文档链接") && detail.contains("现状这一轮动了 1 份：now/project-blog.md")
          && detail.contains { $0.contains("已经采用成技能的 1 条") } && detail.contains { $0.contains("在日报里问了留不留") }, "运行明细里每份都有交代：\(detail)")
    // 走一遍收尾：真的记忆目录（测试里的沙盒）里有一份收短了的
    let mem = AgentMemory.memoryDir
    try? FileManager.default.createDirectory(at: mem, withIntermediateDirectories: true)
    try? ("---\nname: project-tidy-demo\ndescription: 演示用的项目档案\ntype: reference\n---\n\n" + filler(800)).write(to: mem.appendingPathComponent("project-tidy-demo.md"), atomically: true, encoding: .utf8)
    var plan = MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil)
    plan.tidy = [.init(file: "project-tidy-demo.md", chars: 6000, limit: AgentMemory.fileLimit)]
    plan.sweep = .init(adopted: [], stale: ["提示词里不写出处"])
    let rr = MemoryDream.conclude(.init(plan: plan, name: "2026-12-08", output: "{\"headline\":\"今天没什么\"}", before: [:], after: [:], stats: DreamStats(),
                                        memoryFiles: [("M", "project-tidy-demo.md"), ("A", "now/project-tidy-demo.md")]))
    eq(rr.report.memory.map(\.change), ["收短"], "收尾：记忆的改动里一条「收短」（现状不列）")
    check(rr.report.brief.contains { $0.contains("把 1 条写得太长的记忆收短了") } && rr.report.brief.contains { $0.contains("「提示词里不写出处」") }, "这一轮整理里说了：\(rr.report.brief)")
    check(rr.report.notes.contains { $0.hasPrefix("收拾：project-tidy-demo.md 从 6000 字收到") } && rr.report.notes.contains("现状这一轮动了 1 份：now/project-tidy-demo.md"), "明细里有")
    let md = DreamReportText.daily(rr.report)
    check(md.contains("收短「演示用的项目档案」（project-tidy-demo.md）"), "日报文档里那一条：\(md.components(separatedBy: "\n").filter { $0.contains("收短") })")
    try? FileManager.default.removeItem(at: mem.appendingPathComponent("project-tidy-demo.md"))
    // 不开会话的那种（没有模型）：不数、不说
    let quiet = MemoryDream.conclude(.init(plan: plan, name: "2026-12-08", output: nil, before: [:], after: [:], stats: DreamStats(memories: 0), withoutAgent: true))
    check(!quiet.report.brief.contains { $0.contains("收短") || $0.contains("候选") } && !quiet.report.notes.contains { $0.hasPrefix("收拾：") }, "没开会话的那一轮不提收拾")
    // 问过的候选记进状态
    var st = MemoryDream.State(); st.askedCandidates = ["提示词里不写出处"]
    let back = try? MemoryDream.stateDecoder.decode(MemoryDream.State.self, from: MemoryDream.stateEncoder.encode(st))
    eq(back?.askedCandidates, ["提示词里不写出处"], "问过的候选存得下、读得回")
    eq((try? MemoryDream.stateDecoder.decode(MemoryDream.State.self, from: Data("{}".utf8)))?.askedCandidates, nil, "旧的状态文件照读")
}

section("收拾：一晚真跑出来的几种交法——同一份交回两条的合成一条、自己估的字数不留、收短的不追问来自哪次对话、TapKite 让去掉的候选原因由 TapKite 写") {
    let dir = memoryFixture("tidy-night", ["project-blog.md": "---\nname: project-blog\ndescription: 博客项目的仓库和文档\ntype: reference\n---\n\n" + filler(2000),
                                           "project-site.md": "---\nname: project-site\ndescription: 站点项目\ntype: project\n---\n\n" + filler(1500)])
    let blog = MemoryDream.TidyResult(target: .init(file: "project-blog.md", chars: 7000, limit: AgentMemory.fileLimit), chars: 2060, state: .done)
    let site = MemoryDream.TidyResult(target: .init(file: "project-site.md", chars: 3400, limit: AgentMemory.fileLimit), chars: 1900, state: .done)
    let a = conv([user("先把交接文档读一遍"), ai("好。")])
    let files: [(status: String, path: String)] = [("M", "project-blog.md"), ("M", "project-site.md"),
                                                   ("D", MemoryDream.learningPrefix + "下载视频存到下载文件夹"), ("D", MemoryDream.learningPrefix + "装软件先用包管理器"),
                                                   ("D", MemoryDream.learningPrefix + "周末不发消息")]
    let given = [
        DreamMemoryLine(file: "project-blog.md", change: "收短", what: "7000 字收到约 2000 字：包号挪进现状；删了旧的导出清单", why: "写成了流水账"),
        DreamMemoryLine(file: "project-blog.md", change: "更新", what: "补一条口径：修复说明直接发", why: "你说「直接发就行」"),
        DreamMemoryLine(file: "project-site.md", change: "收短", what: "删了已经不用的方案两段", why: "那两段只是历史"),
        DreamMemoryLine(file: "LEARNING.md", change: "删除", what: "去掉「下载视频存到下载文件夹」「装软件先用包管理器」「周末不发消息」三条候选", why: "前两条已经采用成技能，第三条你说不用了"),
    ]
    var notes: [String] = []
    let lines = MemoryDream.memoryLines(given, convs: [["01"], ["01"], [], []], files: files, fresh: [a], record: { $0 == a.id ? a : nil }, exists: { _ in true }, dir: dir,
                                        tidied: [blog, site], adopted: ["下载视频存到下载文件夹", "装软件先用包管理器"], notes: &notes)
    eq(lines.map(\.file), ["project-blog.md", "project-site.md", "下载视频存到下载文件夹", "装软件先用包管理器", "周末不发消息"], "每处改动一条")
    eq(lines[0].change, "收短", "又收短又补了两句的那一份：还是「收短」一条")
    eq(lines[0].what, "包号挪进现状；删了旧的导出清单；补一条口径：修复说明直接发（从 7000 字收到 2060 字）", "两条的「改了什么」接在一起；模型自己估的字数去掉，只留 TapKite 数的")
    eq(lines[0].why, "写成了流水账；你说「直接发就行」", "两条的「为什么」也接在一起")
    eq(lines[0].conversations.map(\.id), [a.id], "依据的对话照旧带着")
    eq(lines[1].what, "删了已经不用的方案两段（从 3400 字收到 1900 字）", "只收短的那一份")
    eq(lines[1].why, "那两段只是历史", "模型写了为什么就用它的")
    eq(lines[2].why, "已经采用成技能了，候选里不用再留", "TapKite 让去掉的候选：原因 TapKite 自己写")
    eq(lines[3].why, "已经采用成技能了，候选里不用再留", "第二条也是")
    eq(lines[4].why, "前两条已经采用成技能，第三条你说不用了", "不是 TapKite 让去掉的：用模型合在「LEARNING.md」名下交代的那句")
    check(!lines.contains { $0.why.isEmpty }, "没有一条落成「没有说明原因」")
    check(!notes.contains { $0.contains("没用上") }, "合进去的、按名字认出来的都不算多报：\(notes)")
    check(!notes.contains { $0.contains("project-site.md") || $0.contains("下载视频") || $0.contains("装软件") }, "收短的不追问来自哪次对话；TapKite 让去掉的不记成没交代：\(notes)")
    // 模型一个字没交代：TapKite 让去掉的候选照样说得清
    var n2: [String] = []
    let silent = MemoryDream.memoryLines([], convs: [], files: [("D", MemoryDream.learningPrefix + "下载视频存到下载文件夹")], fresh: [], record: { _ in nil }, exists: { _ in false },
                                         dir: dir, adopted: ["下载视频存到下载文件夹"], notes: &n2)
    eq(silent.first?.why, "已经采用成技能了，候选里不用再留", "没交代也写得出原因")
    check(n2.isEmpty, "也不记一笔「整理时没交代」：\(n2)")
}

section("自动任务的建议：材料里有已有的任务和提过的；模型写的过一道（没写全、提过的、已经有的不要，一晚有上限）；日报里一张卡，点了交回助手去提；提过的记下来") {
    var plan = MemoryDream.plan(all: [], state: .init(watermark: today), matters: [], now: today, budget: DreamBudget(), reports: nil)
    plan.tasks = ["每天早上看一眼仓库有没有新 issue（每天 09:00）"]
    plan.pastIdeas = [.init(key: "watch-review", what: "盯着评审区，有新意见就告诉你", at: today.addingTimeInterval(-3 * day))]
    // 材料
    let list = MemoryDream.ideasList(plan)
    check(list.contains("## 现在启用着的自动任务\n- 每天早上看一眼仓库有没有新 issue（每天 09:00）"), "ideas.md 里列着已有的任务：\(list)")
    check(list.contains("盯着评审区，有新意见就告诉你（watch-review）") && list.contains("没建就是用户不要"), "也列着之前建议过的")
    var empty = plan
    empty.tasks = []; empty.pastIdeas = []
    check(MemoryDream.ideasList(empty).contains("（一条都没有）") && MemoryDream.ideasList(empty).contains("（还没有建议过）"), "都没有也照写，不留空")
    // 提示语
    let p = MemoryDream.prompt(dir: "/tmp/dream-x", plan: plan, budget: DreamBudget())
    check(p.contains("- ideas.md：现在已经有的自动任务、之前在日报里建议过的自动任务"), "材料清单里有 ideas.md")
    for k in ["自动任务的建议（daily.json 的 tasks；多数日子一条都没有，最多 2 条）", "你自己关注一下", "有一个能自动查的地方", "连着几天手动问同一件例行的事",
              "不要换个说法再提", "拿不准就不建议", "不要自己建任务，不要写探针脚本", "\"tasks\": [{\"key\""] {
        check(p.contains(k), "提示语里有「\(k)」")
    }
    // 过一道
    func idea(_ key: String, _ what: String, when: String = "每 15 分钟看一次共享表格的意见页", why: String = "你 12-07 说「有更新你就处理」，那份对话里没建任务", how: String = "") -> DreamTaskIdea {
        DreamTaskIdea(key: key, what: what, when: when, why: why, how: how)
    }
    var notes: [String] = []
    let kept = MemoryDream.taskIdeas([idea("Build Done!", "构建跑完了接着发测试包", how: "看 CI 页面"), idea("no-when", "盯着群里的回复", when: " "),
                                      idea("watch-review", "换了个说法盯评审区"), idea("again", "盯着评审区，有新意见就告诉你"),
                                      idea("issues", "每天早上看一眼仓库有没有新 issue"), idea("build-done", "构建跑完了接着发测试包"),
                                      idea("reply", "对方回了报价就提醒你"), idea("third", "合并请求合了就更新版本说明")],
                                     past: plan.pastIdeas, existing: plan.tasks, budget: DreamBudget(), notes: &notes)
    eq(kept.map(\.key), ["build-done", "reply"], "留下两条：短名收成小写字母和连字符；一晚最多 2 条")
    eq(kept.first?.how, "看 CI 页面", "怎么查带着")
    check(notes.contains { $0.contains("「盯着群里的回复」没写全") }, "没写全的不要：\(notes)")
    check(notes.filter { $0.contains("之前提过，不再提") }.count == 2, "之前提过的不要：短名一样的、做什么一字不差的")
    check(notes.contains { $0.contains("「每天早上看一眼仓库有没有新 issue」已经有一条一样的任务") }, "已经有一条一样的任务：不要")
    check(notes.contains { $0.contains("一晚最多 2 条") && $0.contains("「合并请求合了就更新版本说明」") && $0.contains("之后还可以提") }, "超出的这次不放、没记成提过")
    check(notes.contains("建议了 2 条自动任务：构建跑完了接着发测试包；对方回了报价就提醒你"), "明细里记一行建议了什么")
    eq(MemoryDream.ideaKey("  ", index: 2), "idea-3", "短名是空的：按序号给一个")
    var none: [String] = []
    eq(MemoryDream.taskIdeas([], past: [], existing: [], budget: DreamBudget(), notes: &none), [], "没有建议")
    check(none.isEmpty, "没有建议时明细里不多话")
    // 走一遍收尾：daily.json 里的 tasks → 日报里的卡
    let json = "{\"headline\":\"今天没什么\",\"tasks\":[{\"key\":\"build-done\",\"what\":\"构建跑完了接着发测试包\",\"when\":\"每 10 分钟看一次 CI 的最新一次构建\",\"why\":\"你 12-07 说「跑完你就接着发」，那份对话停在等构建\",\"how\":\"gh run list --limit 1\"},{\"key\":\"watch-review\",\"what\":\"又来一遍\",\"when\":\"每天\",\"why\":\"…\"}]}"
    let r = MemoryDream.conclude(.init(plan: plan, name: "2026-12-08", output: json, before: [:], after: [:], stats: DreamStats()))
    eq(r.report.taskIdeas.map(\.key), ["build-done"], "收尾：过了那一道的才进日报")
    let cards = putCards(DreamReportCards.daily(r.report))
    guard let card = cards.first(where: { $0.id == DreamCardID.task("build-done") }) else { check(false, "日报里有一张建议的卡：\(cards.map(\.id))"); return }
    eq(card.id, "dream-task-build-done", "卡片 id")
    eq(DreamCardID.group(card.id), .review, "和技能草稿、记忆的改动排在一块")
    eq(card.title, "这件事交给自动任务盯着？", "标题是一句问话")
    eq(card.body, "你 12-07 说「跑完你就接着发」，那份对话停在等构建", "正文写为什么建议")
    eq(card.kv.map { $0.key + "：" + $0.value }, ["做什么：构建跑完了接着发测试包", "什么时候：每 10 分钟看一次 CI 的最新一次构建"], "两行：做什么、什么时候")
    eq(card.actions.map(\.title), ["建这条任务"], "一个按钮：不想建就不点（这条只提这一次）")
    check(card.actions.first?.kind == .agent, "「建这条任务」交回助手")
    let say = card.actions.first?.say ?? ""
    check(say.contains("tapkite_task_create") && say.contains("做什么：构建跑完了接着发测试包") && say.contains("什么时候：每 10 分钟看一次 CI 的最新一次构建")
          && say.contains("怎么查：gh run list --limit 1") && say.contains("用户点了才建") && say.contains("不要建一条永远不会命中的任务"), "交回助手的那句话带着全部要用的：\(say)")
    check(r.report.notes.contains { $0.contains("「又来一遍」之前提过，不再提") }, "不要的在明细里有一行")
    // 不开会话的那种轮次：没有建议
    let quiet = MemoryDream.conclude(.init(plan: plan, name: "2026-12-08", output: nil, before: [:], after: [:], stats: DreamStats(memories: 0), withoutAgent: true))
    eq(quiet.report.taskIdeas, [], "没开会话的那一轮没有建议")
    // 提过的记进状态
    var st = MemoryDream.State()
    st.suggestedTasks = [.init(key: "build-done", what: "构建跑完了接着发测试包", at: today)]
    let back = try? MemoryDream.stateDecoder.decode(MemoryDream.State.self, from: MemoryDream.stateEncoder.encode(st))
    eq(back?.suggestedTasks, st.suggestedTasks, "建议过的存得下、读得回")
    eq((try? MemoryDream.stateDecoder.decode(MemoryDream.State.self, from: Data("{}".utf8)))?.suggestedTasks, nil, "旧的状态文件照读")
}

section("工作目录的选择") {
    let home = tempDir("workspace")
    let fm = FileManager.default
    defer { try? fm.removeItem(at: home) }
    let current = home.appendingPathComponent("tapkite")
    func mkdir(_ url: URL) { try! fm.createDirectory(at: url, withIntermediateDirectories: true) }
    eq(AgentMemory.workspace(in: home).path, current.path, "新装用 ~/tapkite")
    eq(History.historyDirectory(in: home).path, home.appendingPathComponent("TapKite/History").path, "对话记录的位置")
    mkdir(current.appendingPathComponent(".git"))
    let alternate = AgentMemory.workspace(in: home)
    check(alternate.path != current.path, "不能覆盖同名源码仓库的说明文件")
    mkdir(alternate.appendingPathComponent("memory"))
    try! Data().write(to: alternate.appendingPathComponent("memory/MEMORY.md"))
    try! fm.removeItem(at: current)
    eq(AgentMemory.workspace(in: home).path, alternate.path, "移走同名源码仓库后仍然使用原工作区")
    mkdir(current.appendingPathComponent("tasks"))
    try! Data().write(to: current.appendingPathComponent("tasks/tasks.json"))
    eq(AgentMemory.workspace(in: home).path, current.path, "~/tapkite 用过就优先用它")
}

section("设置变了以后这一轮还能不能接着做（DreamRunRules）") {
    let started = AgentSessionsConfig(agents: [AgentSessions.claudeCode, AgentSessions.codex], projects: ["/p/a", "/p/b"], firstOn: lastNight)
    func review(manual: Bool = false, auto: Bool = true, scanning: AgentSessionsConfig? = nil, activity: AgentActivity? = nil, now: AgentSessionsConfig? = nil) -> DreamRunRules.Review {
        DreamRunRules.review(manual: manual, canRunAutomatic: { auto }, scanning: scanning, activity: activity, config: { now ?? started })
    }
    eq(review(auto: false), .revoked, "自动的一轮，自动整理关了：作废")
    eq(review(manual: true, auto: false), .allowed, "手动的一轮不看自动整理开没开")
    eq(review(scanning: started), .allowed, "扫描时名单没变：接着做")
    var more = started; more.projects.append("/p/c"); more.known.append("/p/c")
    eq(review(scanning: started, now: more), .allowed, "只是多勾了一个、标了见过：不影响")
    var fewer = started; fewer.projects = ["/p/a"]
    eq(review(scanning: started, now: fewer), .revoked, "去掉一个项目：作废")
    var oneAgent = started; oneAgent.agents = [AgentSessions.codex]
    eq(review(manual: true, scanning: started, now: oneAgent), .revoked, "去掉一个 Agent：手动的也作废")
    eq(review(scanning: started, now: started.turningOff()), .revoked, "总开关关了：作废")
    var fresh = AgentSessionsConfig(); fresh.initialThrough = lastNight
    let chosen = fresh.turningOn(discovered: ["/p/a"], now: today)
    eq(review(scanning: fresh, now: chosen), .rescoped(chosen), "扫描时才第一次选好项目：之后按新名单核对")
    // 扫完了：看摘录里有没有刚去掉的项目
    let log = AgentActivity(since: lastNight, until: today, projects: [AgentProjectExcerpt(key: "P1", root: "/p/b", name: "b", isGit: true, sessions: [])])
    eq(review(activity: log), .allowed, "摘录里的项目都还勾着")
    eq(review(activity: log, now: fewer), .revoked, "摘录里的项目去掉了：作废")
    eq(review(activity: AgentActivity(since: lastNight, until: today), now: started.turningOff()), .allowed, "摘录是空的：设置怎么变都不影响")
    // 发送前再核对一次
    func maySend(_ a: AgentActivity?, manual: Bool = false, auto: Bool = true, _ c: AgentSessionsConfig? = nil) -> Bool {
        DreamRunRules.maySend(a, manual: manual, canRunAutomatic: { auto }, config: { c ?? started })
    }
    check(maySend(log) && maySend(nil), "都还许：发")
    check(!maySend(log, manual: true, fewer), "范围缩小了：手动的也不发")
    check(!maySend(nil, auto: false) && maySend(nil, manual: true, auto: false), "自动整理关了：自动的不发，手动的照发")
}

section("后端不许自动执行：手动的都说，自动的同一天同一个原因只说一次") {
    var last = DreamAttempts(day: "2026-12-08"); last.lastError = "要先登录"
    check(DreamRunRules.tellsBlock("要先登录", manual: false, last: nil, day: "2026-12-08"), "第一次：说")
    check(!DreamRunRules.tellsBlock("要先登录", manual: false, last: last, day: "2026-12-08"), "同一天同一个原因：不再说")
    check(DreamRunRules.tellsBlock("没装", manual: false, last: last, day: "2026-12-08"), "换了原因：说")
    check(DreamRunRules.tellsBlock("要先登录", manual: false, last: last, day: "2026-12-09"), "第二天：说")
    check(DreamRunRules.tellsBlock("要先登录", manual: true, last: last, day: "2026-12-08"), "手动的：说")
}

section("一轮怎么算结束：要不要再追一句、算不算做成、材料留不留（DreamFinishRules）") {
    let b = DreamBudget()
    check(DreamFinishRules.mayNudge("end_turn", nudges: 0, budget: b) && DreamFinishRules.mayNudge("end_turn", nudges: b.maxNudges - 1, budget: b), "正常说完、没追够：可以追")
    check(!DreamFinishRules.mayNudge("end_turn", nudges: b.maxNudges, budget: b), "追够了：不追")
    check(!DreamFinishRules.mayNudge("cancelled", nudges: 0, budget: b), "不是正常说完的：不追")
    eq(DreamFinishRules.ending("end_turn", delivered: true, said: "写好了"), "end_turn", "日报交回来了")
    eq(DreamFinishRules.ending("end_turn", delivered: false, said: "写好了"), "no_report", "嘴上说写好了、没交日报：不算正常结束")
    eq(DreamFinishRules.ending("end_turn", delivered: false, said: " \n"), "end_turn", "一个字没说：照原来的原因走")
    eq(DreamFinishRules.ending("timeout", delivered: false, said: "写"), "timeout", "别的原因不改")
    check(DreamFinishRules.succeeded("end_turn", delivered: true), "说完了、也交了：做成")
    check(!DreamFinishRules.succeeded("end_turn", delivered: false) && !DreamFinishRules.succeeded("timeout", delivered: true), "少一样都不算")
    func drops(revoked: Bool = false, keep: Bool = true, blocked: Bool = false, session: Bool = true) -> Bool {
        DreamFinishRules.dropsMaterials(revoked: revoked, keepHistory: keep, blocked: blocked, hasSession: session)
    }
    check(!drops(), "普通的没做成：材料留着排查")
    check(drops(revoked: true) && drops(keep: false) && drops(blocked: true) && drops(session: false), "作废的、不存记录的、后端不许的、会话没建起来的：清掉")
}

section("没收尾的对话、这一轮的计划：来源要不要跳过、那天有没有日报都由外面给（DreamCarryRules、DreamPlanRules）") {
    let c = waiting()
    var other = waiting("别的应用里的"); other.app = "某应用"
    func open(_ skip: Set<String>) -> [UUID] { ids(DreamCarryRules.openItems([c, other], marks: [:], since: lastNight, now: today, skip: skip)) }
    eq(Set(open([])), [c.id, other.id], "不跳过：两件都带")
    eq(open(["某应用"]), [c.id], "跳过的来源不带")
    func plan(_ hadDaily: @escaping (Date, Date) -> Bool) -> DreamRoundPlan {
        DreamPlanRules.plan(all: [c], state: DreamState(), matters: [], now: today, budget: DreamBudget(), hadDaily: hadDaily, external: nil, inbox: true, skip: [])
    }
    let direct = plan { _, _ in false }
    let named = MemoryDream.plan(all: [c], state: .init(), matters: [], now: today, budget: DreamBudget(), reports: nil)
    eq(ids(direct.reviewed), ids(named.reviewed), "和原来的入口结果一样：细看的")
    check(direct.mode == named.mode && direct.weekly?.name == named.weekly?.name, "和原来的入口结果一样：做不做、出不出周报")
}

section("后台整理拆出来的文件里也没有发消息的路径") {
    let dir = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { ($0.hasPrefix("Dream") || $0.hasPrefix("MemoryDream")) && $0.hasSuffix(".swift") }.sorted()
    check(files.contains("DreamRound.swift") && files.contains("DreamPrompt.swift"), "找得到拆出来的文件：\(files)")
    for file in files {
        let src = (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? ""
        let code = src.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        let found = ["RecordConversations", "DreamResume", "AICardLinks.shared", ".send(.text", ".send(.action", "resumeID("].filter(code.contains)
        check(!src.isEmpty && found.isEmpty, "\(file) 里没有发消息的写法：\(found)")
    }
}

print(failed == 0 ? "\n全部通过：\(passed) 项" : "\n失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
