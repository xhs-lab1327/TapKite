// RouteTests — 「接着问还是新开」的纯逻辑测试：本地规则（「新开一个」「接着刚才的」）、候选筛选、规则表的先后、
// 本地启发式（审阅页 #route 的例子）、快速判断的 route 字段解析、提示词里的候选列表、卡片上的字、提前收（流式 JSON 写到哪能收）
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AgentRouter.swift Tests/RouteTests/main.swift -o build/route-tests && ./build/route-tests
// 后面几节是对话卡片各块和卡片栏的纯规则（AgentProcessRules、AgentCapsuleRules、AgentRailGeometry…）：要和 Sources 里别的文件一起编，用 scripts/test.sh RouteTests 跑
// 例子照审阅页 v3.3 #route：先在 Mail 里说「帮我写这次的纪要」，再去别的窗口长按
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

let now = Date(timeIntervalSince1970: 1_800_000_000)

func cand(_ id: String, _ topic: String, _ last: String, app: String, bundle: String, window: String?, ago: TimeInterval,
          main: Bool = false, doc: String? = nil) -> RouteCandidate {
    RouteCandidate(id: id, topic: topic, lastQuestion: last, appName: app, bundleID: bundle, windowTitle: window, document: doc,
                   lastActive: now.addingTimeInterval(-ago), isMain: main)
}

// 审阅页的纪要：2 分钟前在 Mail 里问的
let report = cand("report", "这次的纪要", "帮我写这次的纪要", app: "Mail", bundle: "com.apple.mail", window: "评审纪要", ago: 120)
let weather = cand("weather", "明天北京的天气", "明天北京天气怎么样", app: "Safari", bundle: "com.apple.Safari", window: "天气预报 - 北京", ago: 30)
let numbers = RouteScene(app: "Numbers", bundleID: "com.apple.iWork.Numbers", windowTitle: "Q4 预算 — 已编辑")
let blog = RouteScene(app: "Safari", bundleID: "com.apple.Safari", windowTitle: "Swift 并发入门 - 博客", pageTitle: "Swift 并发入门")
let calendar = RouteScene(app: "日历", bundleID: "com.apple.iCal", windowTitle: "日历")

// MARK: - 1. 本地规则

section("本地规则：「新开一个」") {
    let cases: [(String, String)] = [
        ("新开一个，帮我查一下明天的天气", "帮我查一下明天的天气"),
        ("新开一个帮我查一下明天的天气", "帮我查一下明天的天气"),              // 没有标点（语音识别常这样）
        ("新开一个 帮我查一下明天的天气", "帮我查一下明天的天气"),
        ("新开一个对话问一下明天的天气", "问一下明天的天气"),
        ("帮我查一下明天的天气，新开一个", "帮我查一下明天的天气"),            // 放在句尾
        ("帮我查一下明天的天气 新开一个对话", "帮我查一下明天的天气"),
        ("帮我查一下明天的天气新开一个对话。", "帮我查一下明天的天气"),          // 句尾、没隔开：带「对话」才算
        ("新开一个", ""),
        ("新开一个吧", ""),
        ("开个新对话：Swift 的 actor 怎么用", "Swift 的 actor 怎么用"),
        ("新对话，明天北京天气怎么样？", "明天北京天气怎么样？"),
        ("别接着刚才的，问一下明天的天气", "问一下明天的天气"),
        ("不要接着刚才那个对话，明天几号", "明天几号"),
        ("好，那就新开一个吧。明天北京天气怎么样？", "明天北京天气怎么样？"),
        ("请另开一个会话，帮我翻译这段", "帮我翻译这段"),
        ("Start a new chat: what is the weather tomorrow?", "what is the weather tomorrow?"),
    ]
    for (said, rest) in cases {
        let r = AgentRouter.explicitRoute(said)
        eq(r?.kind, .new, "「\(said)」→ 新开")
        eq(r?.rest, rest, "「\(said)」去掉路由用语")
    }
}

section("本地规则：「接着刚才的」") {
    let cases: [(String, String)] = [
        ("接着刚才的，把 Q4 预算这几个数也加进去", "把 Q4 预算这几个数也加进去"),
        ("把 Q4 预算这几个数也加进去，接着刚才的", "把 Q4 预算这几个数也加进去"),
        ("把 Q4 预算这几个数也加进去 接着刚才的", "把 Q4 预算这几个数也加进去"),
        ("继续刚才那个对话：再加一段招聘进展", "再加一段招聘进展"),
        ("接着上一个对话问一下 Q4 的数", "问一下 Q4 的数"),
        ("接着问，Q4 的数字呢", "Q4 的数字呢"),
        ("还是刚才那个，改短一点", "改短一点"),
        ("回到之前的话题。预算还差多少", "预算还差多少"),
        ("继续", ""),
        ("我们继续。", ""),
        ("Continue the last one, add the Q4 numbers", "add the Q4 numbers"),
    ]
    for (said, rest) in cases {
        let r = AgentRouter.explicitRoute(said)
        eq(r?.kind, .continue, "「\(said)」→ 接着问")
        eq(r?.rest, rest, "「\(said)」去掉路由用语")
    }
}

section("本地规则：不是路由用语的（交给判断）") {
    let cases = [
        "新开一个标签页", "新开一个 Safari 窗口", "帮我在浏览器里新开一个标签页", "帮我新开一个新的文档写纪要", "新开个终端跑一下测试",
        "新开的那家店怎么样", "新对话框的按钮放哪", "继续之前的工作", "接着刚才的把 Q4 预算加进去", "还是之前的方案好",
        "不要接着之前的思路，换个方法", "这个函数为什么不能继续", "帮我写这次的纪要", "继续优化一下这段代码", "",
    ]
    for said in cases {
        let r = AgentRouter.explicitRoute(said)
        check(r == nil, "「\(said)」不该命中规则（实际 \(String(describing: r))）")
    }
}

// MARK: - 2. 候选筛选

section("候选：5 分钟、最多 4 个、最近的在前、主会话总在") {
    let a = cand("a", "A", "a", app: "X", bundle: "x", window: nil, ago: 10)
    let b = cand("b", "B", "b", app: "X", bundle: "x", window: nil, ago: 60)
    let c = cand("c", "C", "c", app: "X", bundle: "x", window: nil, ago: 200)
    let d = cand("d", "D", "d", app: "X", bundle: "x", window: nil, ago: 290)
    let e = cand("e", "E", "e", app: "X", bundle: "x", window: nil, ago: 250)
    let old = cand("old", "旧", "旧", app: "X", bundle: "x", window: nil, ago: 310)
    let edge = cand("edge", "边", "边", app: "X", bundle: "x", window: nil, ago: 300)
    eq(AgentRouter.filter([old, c, a, edge], now: now).map(\.id), ["a", "c", "edge"], "超过 5 分钟的去掉，正好 5 分钟的留下，最近的在前")
    eq(AgentRouter.filter([d, a, c, e, b], now: now).map(\.id), ["a", "b", "c", "e"], "最多 4 个：去掉最旧的")
    let lockedOld = cand("main", "主", "主", app: "X", bundle: "x", window: nil, ago: 900, main: true)
    eq(AgentRouter.filter([d, a, c, lockedOld, b], now: now).map(\.id), ["a", "b", "c", "main"], "主会话不看时间、总在里面，挤掉最旧的")
    eq(AgentRouter.filter([d, a, c, old, b], now: now, main: "old").map(\.id), ["a", "b", "c", "old"], "主会话也可以由参数指定")
    eq(AgentRouter.filter([a, a, b], now: now).map(\.id), ["a", "b"], "重复的 id 只留一个")
    eq(AgentRouter.filter([], now: now).count, 0, "没有卡片")

    // 快速判断带哪些候选：规则能定的就不带（提示词不变）
    eq(AgentRouter.candidatesToJudge(utterance: "明天几号", candidates: [old, c, a], now: now).map(\.id), ["a", "c"], "要判断：带筛好的候选")
    eq(AgentRouter.candidatesToJudge(utterance: "新开一个，明天几号", candidates: [c, a], now: now).count, 0, "说了新开：不带")
    eq(AgentRouter.candidatesToJudge(utterance: "接着刚才的，明天几号", candidates: [c, a], now: now).count, 0, "说了接着刚才的：不带")
    eq(AgentRouter.candidatesToJudge(utterance: "明天几号", candidates: [c, a, lockedOld], now: now).count, 0, "锁定了主会话：不带")
    eq(AgentRouter.candidatesToJudge(utterance: "明天几号", candidates: [c, a], main: "c", now: now).count, 0, "参数指定了主会话：不带")
    eq(AgentRouter.candidatesToJudge(utterance: "明天几号", candidates: [old], now: now).count, 0, "没有 5 分钟内的：不带")
}

// MARK: - 3. 规则表的先后

section("规则表：新开 > 接着刚才的 > 主会话 > 没候选 > 快速判断 > 本地启发式") {
    let locked = cand("main", "Swift 并发", "actor 和 Sendable 的区别", app: "Xcode", bundle: "com.apple.dt.Xcode", window: "App.swift", ago: 900, main: true)
    let all = [report, weather, locked]

    var d = AgentRouter.decide(utterance: "明天北京天气怎么样", scene: calendar, candidates: all, now: now)
    eq(d.target, .continue("main"), "锁定了主会话：不用判断，直接进主会话（哪怕和天气那个更像）")
    eq(d.reason, .main, "理由：主会话")

    d = AgentRouter.decide(utterance: "新开一个，明天北京天气怎么样", scene: calendar, candidates: all, now: now)
    eq(d.target, .new, "主会话锁着，说「新开一个」照样另开")
    eq(d.reason, .explicitNew, "理由：说了新开")
    eq(d.utterance, "明天北京天气怎么样", "交给 Agent 的话去掉了「新开一个」")

    d = AgentRouter.decide(utterance: "接着刚才的，再查一下后天", scene: calendar, candidates: all, now: now)
    eq(d.target, .continue("weather"), "说「接着刚才的」：最近那个对话（规则表里排在主会话前面）")
    eq(d.reason, .explicitContinue, "理由：说了接着刚才的")
    eq(d.utterance, "再查一下后天", "去掉了「接着刚才的」")

    d = AgentRouter.decide(utterance: "明天北京天气怎么样", scene: calendar, candidates: [report, weather], main: "gone", now: now)
    check(d.reason != .main, "主会话的卡片已经关了（不在候选里）：不算")

    d = AgentRouter.decide(utterance: "明天北京天气怎么样", scene: calendar, candidates: [report, weather], main: "report",
                           llmHint: .continue(id: "weather", confidence: 0.9), now: now)
    eq(d.target, .continue("report"), "参数指定的主会话优先于快速判断")

    let stale = cand("stale", "这次的纪要", "帮我写这次的纪要", app: "Mail", bundle: "com.apple.mail", window: "评审纪要", ago: 600)
    d = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去", scene: numbers, candidates: [stale], now: now)
    eq(d.target, .new, "最近 5 分钟没有对话：新开")
    eq(d.reason, .noCandidates, "理由：没有候选")

    d = AgentRouter.decide(utterance: "接着刚才的，把 Q4 预算这几个数也加进去", scene: numbers, candidates: [stale], now: now)
    eq(d.target, .continue("stale"), "「接着刚才的」不受 5 分钟限制（卡片还开着）")

    d = AgentRouter.decide(utterance: "接着刚才的", scene: numbers, candidates: [], now: now)
    eq(d.target, .new, "说了接着刚才的，但一个对话都没有：新开")
    eq(d.reason, .noCandidates, "理由：没有候选")
    eq(d.utterance, "接着刚才的", "只说了路由用语：保持原话")

    // 快速判断
    let two = [report, weather]
    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: two, llmHint: .continue(id: "report", confidence: 0.9), now: now)
    eq(d.target, .continue("report"), "快速判断很确定：接过去")
    eq(d.reason, .judgedSure, "理由：很确定")
    eq(d.judge, .llm, "判断来自快速判断")
    eq(d.label, "接着问", "标签：接着问")

    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: two, llmHint: .continue(id: "report", confidence: 0.4), now: now)
    eq(d.target, .continue("report"), "快速判断拿不准：也接过去")
    eq(d.reason, .judgedUnsure, "理由：拿不准")
    eq(d.label, "拿不准 · 先接着问", "标签：拿不准 · 先接着问")

    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: two, llmHint: .continue(id: "report", confidence: nil), now: now)
    eq(d.reason, .judgedUnsure, "没给 confidence：按拿不准")

    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: two, llmHint: .new(confidence: 0.8), now: now)
    eq(d.target, .new, "快速判断说无关：新开")
    eq(d.reason, .unrelated, "理由：无关")
    eq(d.label, nil, "新开没有标签")

    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: two, llmHint: .timedOut, now: now)
    eq(d.target, .new, "快速判断超时：新开")
    eq(d.reason, .timeout, "理由：超时")

    d = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去", scene: numbers, candidates: [report, stale],
                           llmHint: .continue(id: "stale", confidence: 0.9), now: now)
    eq(d.judge, .local, "快速判断给的对话不在 5 分钟内的候选里：当没有，走本地启发式")
    eq(d.target, .continue("report"), "本地启发式接到纪要")
}

// MARK: - 4. 本地启发式

section("本地启发式：审阅页的例子") {
    // ① Numbers 里「把 Q4 预算这几个数也加进去」：接续词「也」「加进」，别的窗口 → 拿不准，也接进纪要
    var d = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去", scene: numbers, candidates: [report], now: now)
    eq(d.target, .continue("report"), "Numbers 里「把 Q4 预算这几个数也加进去」→ 接进纪要")
    check(d.reason == .judgedUnsure || d.reason == .judgedSure, "判断为很确定或拿不准（实际 \(d.reason)）")
    eq(d.judge, .local, "本地判断")
    print("    ① \(d.summary)")

    // ② 网页上「总结一下这篇」：只有近指词「这篇」，指的是眼前这篇 → 没有正面信号，新开（不是审阅页原型里的「拿不准」，见文件头）
    d = AgentRouter.decide(utterance: "总结一下这篇", scene: blog, candidates: [report], now: now)
    eq(d.target, .new, "网页上「总结一下这篇」（和纪要无关的页面）→ 新开")
    eq(d.reason, .unrelated, "理由：无关")
    print("    ② \(d.summary)")

    // ②' 同一句话，但网页就是在讲 Q4 预算、纪要里问的也是 Q4 预算 → 场景和对话主题对上了，拿不准，也接
    let budgetChat = cand("budget", "Q4 预算", "帮我核对 Q4 预算表里的差旅费", app: "Numbers", bundle: "com.apple.iWork.Numbers",
                          window: "Q4 预算", ago: 90)
    let budgetPage = RouteScene(app: "Safari", bundleID: "com.apple.Safari", windowTitle: "Q4 预算说明 - 财务", pageTitle: "Q4 预算说明")
    d = AgentRouter.decide(utterance: "总结一下这篇", scene: budgetPage, candidates: [budgetChat], now: now)
    eq(d.target, .continue("budget"), "讲 Q4 预算的网页上「总结一下这篇」→ 接进 Q4 预算那个对话")
    eq(d.reason, .judgedUnsure, "拿不准")
    print("    ②' \(d.summary)")

    // ③ 别的应用里一个明显无关的问题 → 新开
    d = AgentRouter.decide(utterance: "明天北京天气怎么样", scene: calendar, candidates: [report], now: now)
    eq(d.target, .new, "日历里「明天北京天气怎么样」→ 新开")
    check(d.confidence > 0.7, "新开的把握够大（实际 \(d.confidence)）")
    print("    ③ \(d.summary)")
}

section("本地启发式：很确定 / 拿不准 / 无关") {
    let reportWindow = RouteScene(app: "Mail", bundleID: "com.apple.mail", windowTitle: "评审纪要")
    var d = AgentRouter.decide(utterance: "再加一段关于招聘的进展", scene: reportWindow, candidates: [report], now: now)
    eq(d.target, .continue("report"), "同一个窗口里又说「再加一段」→ 接着问")
    eq(d.reason, .judgedSure, "很确定（同应用 + 同窗口 + 接续词）")

    d = AgentRouter.decide(utterance: "下午三点的会议室是哪间", scene: reportWindow, candidates: [report], now: now)
    eq(d.target, .continue("report"), "同一个窗口里问别的：5 分钟内又在同一份东西上长按，大胆接")
    eq(d.reason, .judgedUnsure, "但只是拿不准")

    // 跨应用，靠共同的实词：Q4、预算、差旅
    let budgetChat = cand("budget", "Q4 预算", "帮我核对 Q4 预算表里的差旅费", app: "Numbers", bundle: "com.apple.iWork.Numbers",
                          window: "Q4 预算", ago: 90)
    let mail = RouteScene(app: "Mail", bundleID: "com.apple.mail", windowTitle: "新邮件")
    d = AgentRouter.decide(utterance: "把 Q4 预算的差旅费那几行写进邮件", scene: mail, candidates: [budgetChat], now: now)
    eq(d.target, .continue("budget"), "Mail 里「把 Q4 预算的差旅费那几行写进邮件」→ 接进预算对话")
    eq(d.reason, .judgedSure, "很确定（≥2 个共同实词 + 远指「那几」）")

    // 两个候选：靠实词分开，而不是只看谁最近
    d = AgentRouter.decide(utterance: "纪要里再加上 Q4 预算", scene: numbers, candidates: [report, weather], now: now)
    eq(d.target, .continue("report"), "两个候选：「纪要」对上了纪要，哪怕天气那个更近")

    // 只有「同一个应用」+ 近指词：Safari 里查过天气，现在在另一个网页上「总结一下这篇」→ 不接
    d = AgentRouter.decide(utterance: "总结一下这篇", scene: blog, candidates: [weather], now: now)
    eq(d.target, .new, "只是同一个应用（Safari）+「这篇」：不算正面信号，新开")

    d = AgentRouter.decide(utterance: "这是什么", scene: RouteScene(app: "访达", bundleID: "com.apple.finder", windowTitle: "下载"),
                           candidates: [report, weather], now: now)
    eq(d.target, .new, "「这是什么」：没有正面信号，新开")

    d = AgentRouter.decide(utterance: "也许明天再说吧", scene: calendar, candidates: [report], now: now)
    // 「也许」不算接续，「再」算：只有接续词，拿不准也接（设计：大胆接，有「改成新对话」兜底）
    eq(d.reason, .judgedUnsure, "「也许」不算接续词，「再」算 → 拿不准")

    // 英文
    let budgetEN = cand("en", "Quarterly budget review", "check the Q4 budget numbers", app: "Numbers", bundle: "com.apple.iWork.Numbers",
                        window: "Budget", ago: 60)
    d = AgentRouter.decide(utterance: "add the travel costs to the Q4 budget too", scene: mail, candidates: [budgetEN], now: now)
    eq(d.target, .continue("en"), "英文：共同的词 q4、budget + too → 接着问")
    eq(d.reason, .judgedSure, "英文：很确定")
    d = AgentRouter.decide(utterance: "what's the capital of Australia", scene: mail, candidates: [budgetEN], now: now)
    eq(d.target, .new, "英文：无关 → 新开")

    // 网址相同算同一份文档（窗口标题变了也算）
    let doc = cand("doc", "这篇文章讲什么", "这篇文章讲什么", app: "Safari", bundle: "com.apple.Safari", window: "旧标题", ago: 60,
                   doc: "https://example.com/post/1#intro")
    d = AgentRouter.decide(utterance: "作者是谁", scene: RouteScene(app: "Safari", bundleID: "com.apple.Safari", windowTitle: "新标题",
                                                                   document: "https://example.com/post/1/"),
                           candidates: [doc], now: now)
    eq(d.target, .continue("doc"), "同一个网址：同一份文档，接着问")
}

section("本地启发式：实词") {
    eq(AgentRouter.grams("把 Q4 预算这几个数也加进去"), ["q4", "预算"], "虚词、哪儿都有的两字词去掉")
    eq(AgentRouter.grams("帮我写这次的纪要"), ["纪要"], "「这次」带虚词「这」去掉")
    eq(AgentRouter.grams("Please summarize the quarterly reports"), ["quarterly", "report"], "英文：停用词去掉，复数还原")
    check(AgentRouter.grams("总结一下这篇").isEmpty, "「总结一下这篇」没有实词")
}

section("本地启发式：耗时") {
    let many = [report, weather,
                cand("x1", "Swift 并发", "actor 和 Sendable 的区别是什么，什么时候用", app: "Xcode", bundle: "com.apple.dt.Xcode", window: "App.swift", ago: 100),
                cand("x2", "Q4 预算", "帮我核对 Q4 预算表里的差旅费", app: "Numbers", bundle: "com.apple.iWork.Numbers", window: "Q4 预算", ago: 200)]
    let scene = RouteScene(app: "Numbers", bundleID: "com.apple.iWork.Numbers", windowTitle: "Q4 预算 — 已编辑",
                           text: String(repeating: "差旅费 住宿 交通 餐补 合计 ", count: 40))
    _ = AgentRouter.decide(utterance: "预热", scene: scene, candidates: many, now: now)
    let n = 500
    let t0 = Date()
    for _ in 0..<n { _ = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去，顺便看看差旅费对不对", scene: scene, candidates: many, now: now) }
    let ms = Date().timeIntervalSince(t0) / Double(n) * 1000
    print(String(format: "    每次 %.3f ms（4 个候选）", ms))
    check(ms < 5, "一次判断 < 5 ms")
}

// MARK: - 5. 快速判断的 route 字段

section("解析 route 字段") {
    let two = [report, weather]   // 提示词里 c1 = report，c2 = weather
    let cases: [(String, RouteHint?, String)] = [
        (#"{"mode":"answer","route":"continue","id":"c1","confidence":0.82,"text":"好的"}"#, .continue(id: "report", confidence: 0.82), "标准 JSON"),
        ("```json\n{\"mode\": \"answer\", \"route\": \"continue\", \"id\": \"c2\", \"confidence\": 0.6, \"text\": \"嗯\"}\n```", .continue(id: "weather", confidence: 0.6), "代码块包着"),
        ("好的：\n{\"mode\":\"answer\",\"route\":\"new\",\"id\":\"\",\"confidence\":0.9,\"text\":\"x\"}\n以上。", .new(confidence: 0.9), "前后有多余文字"),
        (#"{"mode":"answer","route":"continue","confidence":0.8,"text":"x"}"#, nil, "continue 缺 id → 当没有"),
        (#"{"mode":"answer","route":"continue","id":"","confidence":0.8,"text":"x"}"#, nil, "continue 的 id 是空的 → 当没有"),
        (#"{"mode":"answer","route":"continue","id":"c9","confidence":0.8,"text":"x"}"#, nil, "id 不在候选里 → 当没有"),
        (#"{"mode":"answer","route":"continue","id":"zzz","confidence":0.8,"text":"x"}"#, nil, "id 认不出 → 当没有"),
        (#"{"mode":"answer","route":"continue","id":"weather","text":"x"}"#, .continue(id: "weather", confidence: nil), "用真实 id、没给 confidence"),
        (#"{"mode":"answer","route":"continue","id":2,"confidence":"0.7","text":"x"}"#, .continue(id: "weather", confidence: 0.7), "id 是数字、confidence 是字符串"),
        (#"{"mode":"answer","route":"Continue","id":"[C1]","confidence":85,"text":"x"}"#, .continue(id: "report", confidence: 0.85), "大小写、方括号、百分数"),
        (#"{"mode":"answer","route":"continue","id":"c1","confidence":1.7,"text":"x"}"#, .continue(id: "report", confidence: 1), "confidence 超过 1 → 截到 1"),
        (#"{"mode":"answer","route":"continue","id":"c1","confidence":-0.3,"text":"x"}"#, .continue(id: "report", confidence: 0), "confidence 小于 0 → 截到 0"),
        (#"{"mode":"answer","route":"continue","id":"c1","confidence":true,"text":"x"}"#, .continue(id: "report", confidence: nil), "confidence 是布尔 → 不要"),
        (#"{"mode":"answer","route":"maybe","id":"c1","text":"x"}"#, nil, "route 认不出 → 当没有"),
        (#"{"mode":"rewrite","text":"改好的"}"#, nil, "改写时没有 route"),
        ("{\"mode\":\"answer\",\"route\":\"continue\",\"id\":\"c2\",\"confidence\":0.75,\"text\":\"第一行\n第二行\"}", .continue(id: "weather", confidence: 0.75), "text 里有裸换行（JSON 不合法）→ 宽松提取"),
        ("{\"mode\":\"answer\",\"text\":\"第一行\n第二行\",\"route\":\"new\"}", .new(confidence: nil), "route 写在 text 后面 + 裸换行"),
        ("今天适合穿薄外套。", nil, "不是 JSON"),
    ]
    for (raw, want, name) in cases { eq(AgentRouter.parseHint(raw, candidates: two), want, name) }
    eq(AgentRouter.parseHint(#"{"route":"continue","id":"c1"}"#, candidates: []), nil, "没给候选 → 不解析")
}

// MARK: - 6. 提示词里的候选

section("提示词：候选列表紧凑、有编号、不给全文") {
    check(AgentRouter.promptSection([], now: now) == nil, "没有候选：不加任何东西（提示词和原来一样）")
    let longTopic = String(repeating: "很长的主题", count: 20)
    let longQ = "第一行问题\n第二行" + String(repeating: "很长的问题内容", count: 30) + "结尾的秘密"
    let c1 = cand("uuid-1111", longTopic, longQ, app: "Numbers", bundle: "com.apple.iWork.Numbers", window: "Q4 预算 — 已编辑", ago: 130)
    let c2 = cand("uuid-2222", "明天北京的天气", "明天北京天气怎么样", app: "Safari", bundle: "com.apple.Safari", window: "天气预报", ago: 20)
    guard let p = AgentRouter.promptSection([c1, c2], now: now) else { check(false, "有候选时应有提示"); return }
    let lines = p.list.split(separator: "\n").map(String.init)
    eq(lines.first, AgentRouter.routeMarker, "以分隔标记开头")
    eq(lines.count, 3, "标记 + 每个候选一行")
    check(lines[1].hasPrefix("c1｜") && lines[2].hasPrefix("c2｜"), "编号 c1、c2 按传入顺序")
    check(!p.list.contains("uuid-"), "不暴露真实 id（编号更短、模型不容易抄错）")
    check(!p.list.contains("结尾的秘密") && !p.list.contains(String(repeating: "很长的问题内容", count: 9)), "最后一问截短，不给全文")
    check(lines[1].contains("第一行问题 第二行"), "换行合并成空格")
    check(lines[1].contains("…"), "超长的加省略号")
    check(lines[1].contains("Numbers · Q4 预算｜"), "应用 · 窗口（去掉「已编辑」）")
    check(lines[1].hasSuffix("2 分钟前") && lines[2].hasSuffix("刚刚"), "多久前")
    check(lines.allSatisfy { $0.count <= 160 }, "每行不超过 160 字")
    check(p.format.contains("\"route\"") && p.format.contains("\"id\"") && p.format.contains("\"confidence\""), "格式行有三个新字段")
    check(p.rules.contains("拿不准也写 \"continue\""), "规则：拿不准也接")
    check(p.rules.contains("只能从列表里选"), "规则：id 只能从列表里选")
    check(p.rules.contains("\"rewrite\" 时省略"), "规则：改写时省略")
}

// MARK: - 7. 卡片上的字

section("卡片：标签、「接着问 · 带上了 …」、「改成新对话」") {
    var d = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去", scene: numbers, candidates: [report], now: now)
    eq(AgentRouter.carriedRow(d, scene: numbers), "拿不准 · 先接着问 · 带上了 Numbers「Q4 预算」的内容", "拿不准时那一行")
    d = AgentRouter.decide(utterance: "x", scene: numbers, candidates: [report], llmHint: .continue(id: "report", confidence: 0.9), now: now)
    eq(AgentRouter.carriedRow(d, scene: numbers), "接着问 · 带上了 Numbers「Q4 预算」的内容", "很确定时那一行")
    eq(AgentRouter.carriedRow(d, scene: RouteScene(app: "访达")), "接着问 · 带上了 访达 窗口的内容", "没有窗口标题")
    eq(AgentRouter.carriedRow(d, scene: RouteScene(app: "Claude", windowTitle: "Claude")), "接着问 · 带上了 Claude 窗口的内容", "窗口标题就是应用名：不重复写")
    d = AgentRouter.decide(utterance: "明天北京天气怎么样", scene: calendar, candidates: [report], now: now)
    eq(AgentRouter.carriedRow(d, scene: calendar), nil, "新开：没有这一行")
    eq(AgentRouter.splitTitle, "改成新对话", "按钮的字")
    let note = AgentRouter.discardNote(question: "把 Q4 预算这几个数也加进去")
    check(note.contains("刚才那一轮作废，别接着说"), "作废提示照设计的说法")
    check(note.contains("把 Q4 预算这几个数也加进去"), "作废提示带上那句话")
    check(AgentRouter.discardNote(question: String(repeating: "长", count: 300)).count < 200, "很长的问题截短")
}

section("卡片：主会话的标签、标签和地方分开给") {
    let main = cand("main", "这次的纪要", "帮我写这次的纪要", app: "Mail", bundle: "com.apple.mail", window: "评审纪要", ago: 3000, main: true)
    var d = AgentRouter.decide(utterance: "总结一下这篇", scene: blog, candidates: [main, weather], now: now)
    eq(d.label, "主会话 · 接着问", "锁定的主会话：标签写「主会话 · 接着问」")
    eq(AgentRouter.carriedRow(d, scene: blog), "主会话 · 接着问 · 带上了 Safari「Swift 并发入门 - 博客」的内容", "主会话那一行")
    d = AgentRouter.decide(utterance: "把 Q4 预算这几个数也加进去", scene: numbers, candidates: [report], now: now)
    let p = AgentRouter.carriedParts(d, scene: numbers)
    eq(p?.label, "拿不准 · 先接着问", "分开给：标签")
    eq(p?.place, "Numbers「Q4 预算」", "分开给：带上的地方")
    eq(AgentRouter.carriedParts(d, scene: nil)?.place, nil, "没有场景：没有地方")
    eq(AgentRouter.carriedRow(d, scene: nil), "拿不准 · 先接着问", "没有场景：只有标签")
    d = AgentRouter.decide(utterance: "接着刚才的，再加一段", scene: numbers, candidates: [report, weather], now: now)
    eq(d.label, "接着问", "说了「接着刚才的」：标签照常")
}

// MARK: - 8. 提前收：输入框里那次调用拿到 mode = answer 和 route 就收

section("提前收：流式 JSON 写到哪能收") {
    // 候选默认 c1 = 纪要、c2 = 天气
    func early(_ s: String, _ c: [RouteCandidate] = [report, weather], field: Bool = true) -> AgentRouter.EarlyAnswer? {
        AgentRouter.earlyAnswer(s, candidates: c, fieldAvailable: field)
    }
    // mode 还没写完 / 是 rewrite：等
    eq(early(""), nil, "什么都没有：等")
    eq(early(#"{"mo"#), nil, "键还没写完：等")
    eq(early(#"{"mode": "ans"#), nil, "mode 还没写完：等")
    eq(early(#"{"mode": "rewrite", "text": "把第二句"#), nil, "rewrite：等全文")
    eq(early(#"{"mode": "rewrite", "text": "整段写完了"}"#), nil, "rewrite 写完了也不在这里收（走原来的收尾）")
    eq(early(#"{"mode": "改写", "text": "x"#), nil, "中文的「改写」也算 rewrite")
    eq(early(#"{"mode": "rewrite", "text": "x"#, [], field: false), AgentRouter.EarlyAnswer(route: nil), "不在输入框里：写了 rewrite 也当 answer")
    // 没给候选：answer 一写完就收
    eq(early(#"{"mode": "answer", "#, []), AgentRouter.EarlyAnswer(route: nil), "没给候选：mode = answer 写完就收")
    eq(early(#"{"mode": "answer""#, []), AgentRouter.EarlyAnswer(route: nil), "没给候选：值的引号一闭合就收")
    // 给了候选：route 那几个字段要到齐
    eq(early(#"{"mode": "answer", "#), nil, "给了候选：route 还没出现，等")
    eq(early(#"{"mode": "answer", "route": "conti"#), nil, "route 还没写完，等")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c"#), nil, "id 还没写完，等")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c1", "confidence": 0.8"#), nil, "confidence 后面还没跟东西（可能是 0.85），等")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c1", "confidence": 0.8,"#),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.8)), "三个字段到齐：收，编号换回真实 id")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c2", "confidence": 0.55, "text": "明天下午有"#),
       AgentRouter.EarlyAnswer(route: .continue(id: "weather", confidence: 0.55)), "text 写到一半：收（正文不要）")
    eq(early(#"{"mode":"answer","route":"new","id":"","confidence":0.9}"#),
       AgentRouter.EarlyAnswer(route: .new(confidence: 0.9)), "紧凑写法、route = new")
    eq(early(#"{"mode": "answer", "route": "new", "id": "", "confidence": 0.9 "#),
       AgentRouter.EarlyAnswer(route: .new(confidence: 0.9)), "数字后面跟了空白也算写完")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c1", "confidence": "0.75", "#),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.75)), "confidence 写成字符串")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c1", "confidence": 85, "#),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.85)), "写成百分数")
    eq(early(#"{"mode": "answer", "route": "continue", "id": 2, "confidence": 0.7, "#),
       AgentRouter.EarlyAnswer(route: .continue(id: "weather", confidence: 0.7)), "id 写成数字")
    eq(early(#"{"mode": "answer", "route": "continue", "text": "好"#), AgentRouter.EarlyAnswer(route: nil),
       "route 之后直接写 text（没写 id）：收，route 当没回（走本地判断）")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c9", "confidence": 0.9, "#), AgentRouter.EarlyAnswer(route: nil),
       "id 不在候选里：收，route 当没回")
    eq(early(#"{"mode": "answer", "route": "maybe", "id": "", "confidence": 0.5, "#), AgentRouter.EarlyAnswer(route: nil), "route 认不出：收，当没回")
    eq(early(#"{"mode": "answer", "text": "先写了正文"#), nil, "text 写在 route 前面、还没写完：等（route 可能在后面）")
    eq(early(#"{"mode": "answer", "text": "先写了正文", "route": "continue", "id": "c1", "confidence": 0.8}"#),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.8)), "text 在前面：route 到齐了照样收")
    eq(early(#"{"mode": "answer", "text": "里面有 \"route\": \"new\" 这几个字"#), nil, "正文里的引号转义了：不会被当成 route")
    eq(early("```json\n{\"mode\": \"answer\", \"route\": \"new\", \"id\": \"\", \"confidence\": 0.6,"),
       AgentRouter.EarlyAnswer(route: .new(confidence: 0.6)), "包在 ```json 里")
    eq(early("好的：{\"mode\": \"answer\", \"route\": \"continue\", \"id\": \"#1\", \"confidence\": 0.9,"),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.9)), "JSON 前面有多余的字、编号写成 #1")
    eq(early(#"{"mode": "ANSWER", "route": "NEW", "id": "", "confidence": 1, "#), AgentRouter.EarlyAnswer(route: .new(confidence: 1)), "大小写不敏感")
    eq(early(#"{"mode": "answer", "route": "continue", "id": "c1", "confidence": 0.8, "extra": {"a": "#),
       AgentRouter.EarlyAnswer(route: .continue(id: "report", confidence: 0.8)), "后面跟了没写完的对象：route 已经到齐，收")
    // 扫描器本身
    let f = AgentRouter.scanFields(#"{"mode": "answer", "n": 12, "o": {"x": [1, "}"]}, "t": "a\"b中"#)
    eq(f.map(\.key), ["mode", "n", "o", "t"], "扫描：键按先后")
    eq(f[1].raw, "12", "扫描：数字")
    check(f[2].done && f[2].raw == nil, "扫描：嵌套对象整个跳过（里面的「}」在字符串里不算）")
    check(!f[3].done && f[3].string == nil, "扫描：没写完的字符串")
    let g = AgentRouter.scanFields(#"{"t": "a\"b中\n", "u": tr"#)
    eq(g.first?.string, "a\"b中\n", "扫描：转义（引号、换行、中文）")
    check(g.count == 2 && !g[1].done && g[1].raw == "tr", "扫描：没写完的字面量（true 写到一半）")
    eq(AgentRouter.scanFields(#"{"t": "a\u4e"#).first?.done, false, "扫描：\\u 没到齐 = 没写完")
    // 很长的流也很快（每来一段就判断一次）
    let long = #"{"mode": "answer", "text": ""# + String(repeating: "很长的回答，", count: 400)
    let t0 = Date()
    for _ in 0..<200 { _ = early(long) }
    check(Date().timeIntervalSince(t0) / 200 < 0.005, "长输出每次判断 < 5ms（\(String(format: "%.2f", Date().timeIntervalSince(t0) / 200 * 1000))ms）")
}

section("输入框里长按：本地先定「提问」") {
    eq(AgentRouter.localIntent("这次都做了啥？"), .question, "问句、没有改写的说法 → 直接提问")
    eq(AgentRouter.localIntent("这段写的什么意思"), .question, "「什么意思」→ 提问")
    eq(AgentRouter.localIntent("帮我查一下他的邮箱"), .question, "「查」→ 提问")
    eq(AgentRouter.localIntent("翻译成英文"), .unsure, "翻译 → 交给快速模型")
    eq(AgentRouter.localIntent("把第二段改得正式一点吗"), .unsure, "有「改」就算带了问号也交给快速模型")
    eq(AgentRouter.localIntent("帮我回复他说周五可以"), .unsure, "回复 → 交给快速模型")
    eq(AgentRouter.localIntent("好的"), .unsure, "看不出来 → 交给快速模型")
    check(AgentRouter.classifyExcerpt(String(repeating: "字", count: 2000)) == nil, "不长的输入框给全文")
    let long = String(repeating: "甲", count: 5000) + "尾巴"
    let ex = AgentRouter.classifyExcerpt(long) ?? ""
    check(ex.count < 2100 && ex.hasSuffix("尾巴") && ex.contains("中间省略"), "很长的输入框只给开头和结尾（\(ex.count) 字）")
}

section("交给 Agent 的一问怎么写（AskPrompt）") {
    let prompt = AskPrompt(extraScenes: { $0.isEmpty ? nil : "另外 \($0.count) 处：" + $0.joined(separator: "/") },
                           attachments: { $0.isEmpty ? nil : "附件：" + $0.joined(separator: "/") })
    var first = AppContext(app: "Mail", bundleID: "com.apple.mail", windowTitle: "评审纪要")
    first.pointed = "周五下午三点"
    let second = AppContext(app: "日历")
    let carry = AskCarry(extras: [second], files: ["/a/图.PNG", "/a/表.numbers"])
    eq(prompt.text("帮我约", context: " \n", scene: nil), "帮我约", "什么都没带：就是那句话")
    eq(prompt.text("帮我约", context: "草稿", scene: first, carry: carry),
       "【当前场景】\n\(first.full)\n\n另外 1 处：\(second.full)\n\n【用户正在编辑的输入框内容】\n草稿\n\n附件：/a/图.PNG//a/表.numbers\n\n【用户说的话】\n帮我约",
       "场景、另外指的、输入框、附件、说的话，先后固定")
    check(prompt.sceneRecord(nil, AskCarry()) == nil, "没有场景：记录里不记")
    eq(prompt.sceneRecord(first, carry), first.full + "\n\n另外 1 处：" + second.full, "记录里记第一处和另外指的")
    first.image = PointedImage(path: "/s/1.jpg", frame: .zero, isImage: true, finger: .zero)
    let gone: (String) -> Bool = { $0 != "/s/1.jpg" }
    eq(AskPrompt.images(scene: first, carry: carry, acceptsImages: true, exists: { _ in true }), ["/s/1.jpg", "/a/图.PNG"], "截图在前、贴的图在后，表格不算图")
    eq(AskPrompt.images(scene: first, carry: carry, acceptsImages: true, exists: gone), ["/a/图.PNG"], "文件不在了的不附")
    eq(AskPrompt.images(scene: first, carry: carry, acceptsImages: false, exists: { _ in true }), [], "会话不收图片：一张都不附")
    check(AskPrompt.shot(first, acceptsImages: true, exists: gone) == nil
          && AskPrompt.shot(first, acceptsImages: true, exists: { _ in true })?.isImage == true, "手指下的截图：文件在才算")
    let r = AskPrompt.routeScene(first)
    eq(r?.text, "周五下午三点", "判断去向：没选中文字就用手指下的")
    first.selection = "选中的"
    eq(AskPrompt.routeScene(first)?.text, "选中的", "选中了文字就用选中的")
    let f = AskPrompt.facts(first)
    check(f.window == "评审纪要" && f.selection == 3 && f.image == true && f.imagePath == "/s/1.jpg" && !f.around, "小标签要的几样")
    eq(AskPrompt.autonomousQuestion("Background command \"上传\" completed (exit code 0)"), "后台的「上传」跑完了", "后台跑完了")
    eq(AskPrompt.autonomousQuestion("Background command \"上传\" completed (exit code 2)"), "后台的「上传」没跑成（退出码 2）", "退出码不是 0 算没跑成")
    eq(AskPrompt.autonomousQuestion("Background command \"上传\" was killed"), "后台的「上传」被停掉了", "被停掉")
    eq(AskPrompt.autonomousQuestion("别的"), "后台任务有结果了：别的", "认不出来的照原话")
    let resume = AskPrompt.resumeMessage(question: String(repeating: "问", count: 200))
    check(resume.contains("```tapkite") && resume.contains(String(repeating: "问", count: 160) + "…") && !resume.contains(String(repeating: "问", count: 161)),
          "「继续」那张卡：问题太长只给开头")
}

// MARK: - 过程块（AgentProcessRules）

section("过程块：标题那行写什么") {
    func head(expanded: Bool = false, live: Bool = false, spinning: Bool = false, waiting: Bool = false, open: String? = "进行中") -> AgentProcessHead {
        AgentProcessHead(title: "读取 表.xlsx", sub: "第 3 步", openTitle: open, expanded: expanded, live: live, spinning: spinning, waiting: waiting, progress: "做了 3 步")
    }
    let run = head(live: true, spinning: true)
    check(run.title == "读取 表.xlsx" && run.sub == "第 3 步" && run.spinner && !run.chevron && !run.waitDot, "收着在跑：写眼前这一步，右边转圈")
    let open = head(expanded: true, live: true, spinning: true)
    check(open.title == "进行中" && open.sub == "做了 3 步" && !open.spinner && open.chevron, "点开在跑：眼前这一步在最下面那行，标题只写进行中，转圈也在那行")
    eq(head(expanded: true, live: true, open: nil).title, "读取 表.xlsx", "没给点开时的标题：照旧")
    check(head(expanded: true).title == "读取 表.xlsx" && head(expanded: true).sub == "第 3 步", "点开没在跑：照旧")
    let wait = head(waiting: true)
    check(wait.waitDot && !wait.chevron && !wait.spinner, "等你确认：琥珀点，不露箭头")
    let both = head(spinning: true, waiting: true)
    check(both.spinner && !both.waitDot, "又转又等：只转圈")
    eq(AgentBlockText.progress(said: 2, steps: 7, groups: 1), "说了 2 句 · 做了 7 步 · 1 个子任务", "说了几句、做了几步")
    eq(AgentBlockText.progress(said: 2, steps: 0, groups: 0), "说了 2 句", "只说了话")
    eq(AgentBlockText.progress(said: 0, steps: 4, groups: 0), "做了 4 步", "只做了事")
    eq(AgentBlockText.progress(said: 0, steps: 0, groups: 0), "刚开始", "什么都还没有")
    eq([AgentPlanChip.State.done, .wait, .todo, .running, .failed].map { AgentPlanChip(title: "", state: $0).tip }, ["做好了", "等你拍板", "还没做", "在办", "没办成"], "计划里一件的状态")
}

section("过程块：点开以后怎么排") {
    typealias P = AgentProcessPlan
    let t = P.Step.tool(kids: false)
    func plan(_ s: [P.Step], live: Bool = false, from: Int? = nil, ints: [AgentInterjection] = []) -> P { P(steps: s, live: live, from: from, interjections: ints) }
    let a = plan([.pinned, t, t, .message("看完了"), t, .item, t])
    eq(a.rows, [.item(0), .run(.init(steps: 1..<3, live: false)), .message(3, latest: true, caption: nil), .run(.init(steps: 4..<5, live: false)), .item(5), .run(.init(steps: 6..<7, live: false))],
       "两句话之间连着的几步折成一段，出错那几行也隔开")
    check(a.said == 1 && a.toolCount == 4 && a.groupCount == 0 && !a.sole && a.hidden == 0, "说了几句、做了几步")
    eq(plan([t, t], live: true).rows, [.run(.init(steps: 0..<2, live: true))], "在跑：最后这一段就是最下面那行")
    eq(plan([t, .message("好")], live: true).rows.last, .run(.init(steps: 2..<2, live: true)), "在跑、刚说完话：最下面那行还没有步")
    eq(plan([]).rows, [], "什么都没有")
    check(plan([t, t]).sole && !plan([t, .item, t]).sole && !plan([t, .message("好")]).sole, "整轮只有一段、没说话：默认开着")
    let kids = plan([.tool(kids: true), t])
    check(kids.groupCount == 1 && !kids.sole, "有子任务：不算只有一段")

    // 只放最后一批话
    let many: [P.Step] = [.pinned, t] + (0..<25).flatMap { [P.Step.message("第 \($0) 句"), t] }
    let m = plan(many)
    check(m.hidden == 5 && m.said == 25 && m.runs.count == 26, "25 句：前 5 句先不放，段数照全部的数")
    check(m.rows.count == 1 + 1 + 40 && m.rows[0] == .item(0) && m.rows[1] == .earlier && m.rows[2] == .message(12, latest: false, caption: nil), "思考在最上面，下面是「更早的 N 句话」")
    eq(plan(many, from: 0).rows.count, many.count, "从头放：全在，没有那一行")
    check(plan(many, from: 3).hidden == 3 && plan(many, from: 3).rows[2] == .message(8, latest: false, caption: nil), "定下从第几句放：新来的不把前面的挤走")

    // 插话的回复
    let ints = [AgentInterjection(text: "先别\n发", reply: " 好，先不发。\n", cut: false), AgentInterjection(text: "改到周五", reply: "改好了", cut: false), AgentInterjection(text: "还有", reply: nil, cut: false)]
    let r = plan([.message("好，先不发。"), t, .message("改好了"), .message("改好了")], ints: ints)
    eq(r.replies, [0, 1], "两句回复都已经排在里面")
    check(r.rows[0] == .message(0, latest: false, caption: "回你插的「先别 发」") && r.rows[2] == .message(2, latest: false, caption: "回你插的「改到周五」")
          && r.rows[3] == .message(3, latest: true, caption: nil), "写出回的是哪一句；一样的话只认一次")
    eq(plan([.message("改好了")], ints: [ints[1]]).rows, [.message(0, latest: true, caption: "回你插的话")], "最近那句：原话就在上面，不重复")
    let far = plan(many, ints: [AgentInterjection(text: "问", reply: "第 2 句", cut: false)])
    eq(far.replies, [], "回复在没放进来的那一批里：插话那行照样写")
}

section("过程块：一段放哪几步") {
    var p = AgentRunPaging()
    eq(p.firstStep("a", total: 30), 0, "不到一批：全放")
    eq(p.firstStep("b", total: 100), 60, "只放最后 40 步")
    eq(p.firstStep("b", total: 120), 60, "跑着时新来的接在后面，前面的不动")
    eq(p.firstStep("b", total: 141), 101, "多出一整批：从前面收掉")
    p.showMore("b")
    eq(p.firstStep("b", total: 141), 61, "往前再放一批")
    p.showMore("b"); p.showMore("b")
    eq(p.firstStep("b", total: 141), 0, "都放出来了")
    p.toggle("b", to: false)
    check(p.open["b"] == false && p.from["b"] == nil, "收起")
    p.toggle("b", to: true)
    eq(p.firstStep("b", total: 141), 101, "再点开：又只放最后一批")
    p.keep(["a"])
    check(p.open.isEmpty && p.from == ["a": 0], "不再有的段不留着")
}

section("过程块：各处的字") {
    eq(AgentBlockText.oneLine("第一段\n\n\t 第二段 \n"), "第一段 第二段", "换行压成一个空格")
    eq(AgentBlockText.oneLine(" 本来就一行 "), " 本来就一行 ", "没有换行：原样")
    eq(AgentBlockText.hint(["读取 a", "读取 a", " ", "搜索\nb", "3", "4", "5", "6", "7"]), "读取 a、搜索 b、3、4、5、6", "去重、按先后，最多 6 样")
    eq(AgentBlockText.children(now: "跑\n测试", steps: 3), "子任务在做：跑 测试 · 做了 3 步", "子任务在做什么")
    eq(AgentBlockText.children(now: nil, steps: 3), "子任务做了 3 步", "子任务停着")
    eq([40, 41].map(AgentBlockText.moreSteps), ["前面还有 40 步 · 都放出来", "前面还有 41 步 · 再看 40 步"], "前面还有几步")
    eq([20, 21].map(AgentBlockText.earlierMessages), ["更早的 20 句话 · 都放出来", "更早的 21 句话 · 再看 20 句"], "更早的几句")
    let auto = "自动任务有新情况：会议室空出来了"
    eq([["好"], [auto], ["好", auto]].map(AgentBlockText.interjectionsTitle), ["你插了 1 句", "自动任务插了 1 句", "插进来 2 句"], "谁插的话")
}

// MARK: - 输入胶囊（AgentCapsuleRules）

section("输入胶囊：右端那个钮") {
    func now(_ l: Bool, _ c: Bool, _ r: Bool) -> AgentCapsuleMode { .now(listening: l, hasContent: c, running: r) }
    eq([now(false, false, false), now(false, true, false), now(false, false, true)], [.mic, .send, .stop], "空着是麦克风，有字是发送，在跑是停止")
    eq(now(false, true, true), .send, "在跑又打了字：发送（插话）")
    eq(now(true, true, true), .rec, "正在听：说完了发送")
    func look(_ m: AgentCapsuleMode, running: Bool = false, stopping: Bool = false, can: Bool = true) -> AgentCapsuleButton { .init(m, running: running, stopping: stopping, canSubmit: can) }
    let mic = look(.mic, can: false)
    check(mic.symbol == "mic.fill" && !mic.solid && mic.label == "语音追问" && !mic.dimmed && !mic.pulsing, "麦克风：淡底；没连上也能按")
    check(look(.send).help == "发送" && look(.send, running: true).help.hasPrefix("插话：") && look(.send).solid, "发送；在跑时写明是插话")
    let wait = look(.send, running: true, can: false)
    check(wait.dimmed && wait.help == "请等待对话连接后再发送", "还没连上：变淡，写为什么")
    check(look(.stop).pointSize == 12 && !look(.stop).dimmed && look(.stop, stopping: true).dimmed && look(.stop, stopping: true).help == "正在停止…", "停止；正在停时变淡")
    check(look(.rec).pulsing && look(.rec).symbol == "arrow.up" && look(.rec).label == "结束语音追问", "正在听：一闪一闪")
}

section("输入胶囊：「＋」和「指一处」") {
    func look(full: Bool = false, picking: Bool = false, busy: Bool = false) -> AgentCapsuleTools { .init(full: full, picking: picking, busy: busy, fullHelp: "满了") }
    check(!look().addDimmed && !look().pickDimmed && look().pickLabel == CarryTools.pickTitle && look().pickHelp.contains(CarryTools.pickKey), "平时都亮着，写快捷键")
    check(look(full: true).addDimmed && look(full: true).pickDimmed && look(full: true).addHelp == "满了" && look(full: true).pickHelp == "满了", "带满了：都变淡，写满了")
    check(look(busy: true).addDimmed && look(busy: true).pickDimmed && look(busy: true).addHelp.hasPrefix("带上别的"), "正在听：都变淡")
    let p = look(full: true, picking: true)
    check(p.addDimmed && !p.pickDimmed && p.pickLabel == "不指了" && p.pickHelp == "不指了（Esc）", "正在指：再点一下不指了，一直能点")
}

section("输入胶囊：摆在哪") {
    typealias L = AgentCapsuleLayout
    check(L.field(width: 360, tools: true) == (18, 232) && L.field(width: 360, tools: false) == (18, 292), "两个钮不摆时输入框宽一截")
    check(L.field(width: 60, tools: true).w == 0, "再窄也不是负的")
    eq(L.chipLimit(width: 360), 340, "标签最宽一整排")
    eq(L.chipLimit(width: 40), 60, "太窄时至少 60")
    let f = L.chips([100, 100, 200, 340], width: 360)
    eq(f.map(\.origin), [CGPoint(x: 10, y: 9), CGPoint(x: 116, y: 9), CGPoint(x: 10, y: 39), CGPoint(x: 10, y: 69)], "往右排，放不下折到下一排")
    eq(L.chipExtra([], textTop: 16), 0, "没有标签：不多出来")
    eq(L.chipExtra(f, textTop: 16), 86, "最下面一排离字 7pt")
    eq(L.height(text: 16, line: 16, row: 48, chipExtra: 0), 48, "一行 48pt")
    eq(L.height(text: 32.5, line: 16, row: 48, chipExtra: 26), 91, "多一行长一行，再加标签那一排")
}

section("输入胶囊：发出去的话") {
    let s = "把\u{FFFC}改成\u{FFFC}这样\u{FFFC}"
    let at = [(id: 7, at: 1), (id: 8, at: 4)]
    eq(AgentCapsuleLayout.spoken(s, tokens: at) { $0 == 7 ? "〔第 2 处：标题〕" : nil }, "把〔第 2 处：标题〕改成这样", "标签换成那段字，给 nil 的和不认识的对象字符去掉")
    eq(AgentCapsuleLayout.spoken("😀好\u{FFFC}", tokens: [(id: 1, at: 3)]) { _ in "〔附件 1〕" }, "😀好〔附件 1〕", "位置按 NSString 数")
    eq(AgentCapsuleLayout.spoken("", tokens: []) { _ in "x" }, "", "空的")
}

// MARK: - 卡片栏（AgentRailGeometry）和它的旧排法（AgentRailLegacyPlan）

section("卡片栏：窗口和边缘虚化") {
    typealias G = AgentRailGeometry
    let w = G.window(x: 100, top: 50, width: 380, height: 300)
    eq(w, CGRect(x: 76, y: 34, width: 428, height: 350), "四周加上留给光晕的边")
    eq(G.whileMoving(from: CGRect(x: 76, y: 34, width: 428, height: 500), to: w), CGRect(x: 76, y: 34, width: 428, height: 500), "变矮：先不缩")
    eq(G.whileMoving(from: CGRect(x: 76, y: 34, width: 776, height: 500), to: w), w, "左右变了：直接到位")
    // 看得见 100…400，内容 1000 高，上下各留 16 / 34
    let vis = CGRect(x: 0, y: 100, width: 428, height: 300)
    func fade(_ y: CGFloat, _ h: CGFloat, vis v: CGRect? = nil, doc: CGFloat = 1000) -> [CGFloat]? {
        G.fade(CGRect(x: 24, y: y, width: 380, height: h), visible: v ?? vis, docHeight: doc, padTop: 16, padBottom: 34).map { [$0.start, $0.end, $0.top, $0.bottom] }
    }
    eq(fade(150, 100), nil, "整块都看得清：不虚化")
    eq(fade(60, 100), [56, 306, 18, 34], "伸到上面去了：顶边 18，底边 34（块自己的坐标）")
    eq(fade(20, 280, vis: CGRect(x: 0, y: 0, width: 428, height: 300)), [-4, 246, 0, 34], "在最顶上：顶边不虚化")
    eq(fade(20, 280, vis: CGRect(x: 0, y: 0, width: 428, height: 300), doc: 301), nil, "不用滚就不虚化")
    eq(fade(60, 0), nil, "没有高度的不管")
}

section("卡片栏：放哪边") {
    let vis = CGRect(x: 0, y: 0, width: 1440, height: 900)
    func fit(_ left: CGFloat, finger: CGFloat? = nil, sticky: AgentRailSide? = nil, setting: String = "auto", shift: Bool = true, in v: CGRect? = nil) -> [CGFloat] {
        let f = AgentRailGeometry.fit(visible: v ?? vis, left: left, column: 360, fingerX: finger, sticky: sticky, setting: setting, shift: shift, railWidth: 380)
        return [f.side == .left ? -1 : 1, f.left]
    }
    eq(fit(500), [1, 500], "两边都放得下：默认右边")
    eq(fit(500, finger: 800), [-1, 500], "手指偏右：放左边")
    eq(fit(500, finger: 800, sticky: .right), [1, 500], "上次放右边：接着放右边")
    eq(fit(500, setting: "left"), [-1, 500], "设置里固定左边")
    eq(fit(750), [1, 678], "右边差一点：整张往里挪（不超过 140）")
    eq(fit(750, shift: false), [-1, 750], "拖过的不挪：换到左边")
    eq(fit(900), [-1, 900], "要挪太多：换边")
    eq(fit(100, shift: false, in: CGRect(x: 0, y: 0, width: 700, height: 900)), [1, 100], "哪边都放不下：放空得多的那边")
}

section("卡片栏旧排法：排出哪些块") {
    typealias P = AgentRailLegacyPlan
    let one = P(.init(top: ["ok", "d1"], deck: ["a", "b", "c"], results: ["r1", "r2"], processed: true, openRow: true, leftBehind: true, used: true, openUsed: true))
    eq(one.outer, [.card("ok"), .card("d1"), .deck, .processed, .openRow, .card("r1"), .card("r2"), .leftBehind, .used, .openUsed], "一列：从上到下")
    check(one.inner.isEmpty && one.deckTop == "a" && one.pileIndex == nil && one.orphans.isEmpty, "叠着时只排最上面那张")
    let spread = P(.init(deck: ["a", "b"], deckSpread: true))
    check(spread.outer == [.deckSpread, .card("a"), .card("b")] && spread.deckTop == nil, "要你拍板的摊开：上面一行，全部整张")
    eq(P(.init(deck: [], openRow: true)).outer, [], "空的一摞、没有「处理过」：都不排")
    let two = P(.init(top: ["d"], results: ["r1", "r2"], layout: .two, leftBehind: true))
    check(two.outer == [.card("d"), .spread, .leftBehind] && two.inner == [.card("r1"), .card("r2")], "两列：结果卡去里面那列，外面留一行")
    let pile = P(.init(results: ["r1", "r2", "r3"], layout: .pile(top: 1), used: true))
    check(pile.outer == [.pile, .used] && pile.pileIndex == 1, "摞起：结果卡是一块")
    eq([-3, 9].map { P(.init(results: ["r1", "r2"], layout: .pile(top: $0))).pileIndex }, [0, 1], "翻过头了停在两头")
}

section("卡片栏旧排法：标注跟在哪") {
    typealias P = AgentRailLegacyPlan
    eq(P(.init(results: ["r1", "r2"], notes: ["r1"])).outer, [.card("r1"), .note("r1"), .card("r2")], "跟在它那张卡后面")
    let two = P(.init(top: ["d"], results: ["r1", "r2"], layout: .two, notes: ["r2", "d"]))
    check(two.inner == [.card("r1"), .card("r2"), .note("r2")] && two.outer == [.card("d"), .note("d"), .spread], "两列：在它那一列")
    let pile = P(.init(results: ["r1", "r2"], layout: .pile(top: 1), used: true, notes: ["r2", "r1"]))
    check(pile.outer == [.pile, .note("r2"), .note("r1"), .used] && pile.orphans == ["r1"], "摞着：最上面那张的跟着整摞，压在下面的单独排在「用过的」前面")
    let deck = P(.init(deck: ["a", "b"], processed: true, notes: ["a", "b"]))
    check(deck.outer == [.deck, .note("a"), .processed, .note("b")] && deck.orphans == ["b"], "一摞要你拍板的也一样；没有「用过的」就排在最后")
}

section("卡片栏旧排法：谁飞走、往哪边翻") {
    typealias P = AgentRailLegacyPlan
    eq(P.justUsed(["a", "b", "c"], was: ["a", "b", "x"], now: ["b"]), ["a"], "刚用完的：上次在栏里、这次不在")
    eq([P.pileTurn(from: "a", to: 1, in: ["a", "b", "c"]), P.pileTurn(from: "c", to: 1, in: ["a", "b", "c"]), P.pileTurn(from: "x", to: 0, in: ["a", "b"])], [1, -1, 1], "往后翻 1，往前翻 -1，旧的不在了算往后")
    eq(P.deckTurn(from: "a", to: "b", deck: ["b", "c", "a"], was: ["a", "b", "c"]), 1, "稍后：旧的塞回后面")
    eq(P.deckTurn(from: "b", to: "a", deck: ["a", "b"], was: ["b"]), -1, "撤销回来的：反着来")
}

section("卡片栏旧排法：多高、在哪") {
    typealias G = AgentRailLegacyGeometry
    eq([G.column([]), G.column([100]), G.column([100, 50, 30])], [0, 100, 196], "块之间隔 8")
    eq([G.content(body: 100, header: false, notice: false), G.content(body: 100, header: true, notice: true), G.content(body: 0, header: true, notice: false), G.content(body: 0, header: false, notice: true)],
       [100, 202, 44, 42], "栏头 44、底边那条 42，空的不留缝")
    eq(G.twoWidth, 728, "两列一共 728")
    check(G.columnX(two: false, side: .right) == (0, 0) && G.columnX(two: true, side: .right) == (348, 0) && G.columnX(two: true, side: .left) == (0, 388), "里面那列挨着中间一列")
    check(G.body(off: 10, frameHeight: 500, shownHeight: 700, header: true, notice: true) == (62, 460) && G.body(off: 10, frameHeight: 500, shownHeight: 700, header: false, notice: false) == (10, 700), "滚动区让开栏头和底边那条")
    eq(G.frames([100, 50], width: 380), [CGRect(x: 24, y: 16, width: 380, height: 100), CGRect(x: 24, y: 124, width: 380, height: 50)], "一块块往下排")
}

section("卡片栏旧排法：露没露出来、滚到哪") {
    typealias G = AgentRailLegacyGeometry
    let vis = CGRect(x: 0, y: 200, width: 428, height: 350)      // 除掉留的边：216…516
    func f(_ y: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: 24, y: y, width: 380, height: h) }
    check(G.shown(f(456, 200), visible: vis) == (true, false) && G.shown(f(457, 200), visible: vis) == (false, false), "露出 60pt 就算")
    check(G.shown(f(492, 40), visible: vis) == (true, false) && G.shown(f(493, 40), visible: vis) == (false, false), "矮的露出 60% 就算")
    check(G.shown(f(20, 100), visible: vis) == (false, true), "在上面")
    func y(_ r: CGRect, doc: CGFloat = 2000) -> CGFloat { G.revealY(r, visible: vis, docHeight: doc) }
    eq(y(f(300, 100)), 200, "已经整块看得见：不动")
    eq(y(f(100, 100)), 66, "在上面：顶边对齐，让开渐隐")
    eq(y(f(16, 100)), 0, "不滚过头（顶上）")
    eq(y(f(600, 100)), 418, "在下面、放得下：底边对齐")
    eq(y(f(600, 400)), 566, "放不下：顶边对齐")
    eq(y(f(600, 100), doc: 700), 350, "不滚过头（底下）")
}

print(failed == 0 ? "\n全部通过（\(passed) 项）" : "\n失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
