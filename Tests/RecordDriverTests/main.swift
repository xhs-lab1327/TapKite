// RecordDriverTests — 设置页在后台接着办（RecordDriver）里「决定做什么」的纯逻辑：走哪条路、卡上的按钮还能不能交出去、哪份对话的情况变了要发通知、
//   从发起处飞到右上角的起点 / 终点 / 时长；交出去的那一轮写回记录后，凭记录重放得到的状态（按过哪个、选了哪个、在办的不再算在办）。
//   不开窗口、不碰对话记录和会话（外壳、胶囊架那一半在 AnswerDemo 的「后台接着办」一段）
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AIViewFlow.swift \
//     Sources/AICardProtocol*.swift Sources/RecordConversations.swift Sources/RecordDriveRules.swift Tests/RecordDriverTests/main.swift \
//     -o build/record-driver-tests && ./build/record-driver-tests
import Foundation
import CoreGraphics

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

func card(_ json: String) -> AICard {
    guard case .put(let c)? = AICardProtocol.parseBlock(json).first else { fatalError("没解析出卡片：\(json)") }
    return c
}

let record = UUID(uuidString: "0A0B0C0D-1111-4222-8333-444455556666")!
let adoptJSON = #"{"id":"skill","type":"confirm","title":"把这条做法记成习惯？","actions":[{"title":"采用","do":"agent","style":"primary"},{"title":"先不要","do":"agent"}]}"#
let pickJSON = #"{"id":"slot","type":"choice","title":"周会挪到哪天","options":[{"title":"周二","actions":[{"title":"就这天","do":"agent"}]},{"title":"周四","actions":[{"title":"就这天","do":"agent"}]}]}"#
let listJSON = #"{"id":"todo","type":"list","title":"还没办完的","rows":[{"title":"整理照片","actions":[{"title":"接着办","do":"agent"}]},{"title":"续订域名","actions":[{"title":"接着办","do":"agent"}]}]}"#
let adopt = card(adoptJSON), pick = card(pickJSON), list = card(listJSON)
func req(_ c: AICard, _ key: String, conversation: String? = record.uuidString) -> AICardAgentRequest {
    AICardAgentRequest(conversation: conversation, card: c, key: key, action: c.action(for: key)!)
}
let ok = RecordDriveFacts(recordExists: true, keepHistory: true, backendReady: true, open: nil)
func open(_ p: RecordOpenCard.Place, connected: Bool = true, running: Bool = false) -> RecordDriveFacts {
    var f = ok
    f.open = RecordOpenCard(place: p, connected: connected, running: running)
    return f
}

section("走哪条路：开着的卡、重开、不接") {
    let say = RecordSend.text("周会改到周四吧")
    let draft = RecordDraft(record: record, original: "追问", timeout: 30) { _, _ in }
    eq(RecordDriveRules.route(ok, send: .draft(draft), record: record), .reopen, "同一记录的追问可等待重接")
    eq(RecordDriveRules.route(open(.hand, connected: false), send: .draft(draft), record: record), .refuse(RecordDriveRules.connecting),
       "等待接回时不能直接调用浮卡发送")
    eq(RecordDriveRules.route(open(.hand), send: .draft(draft), record: UUID()), .refuse("追问不属于这份对话"),
       "不允许用其它记录的追问打开卡片")
    let empty = RecordDraft(record: record, original: " \n", timeout: 30) { _, _ in }
    eq(RecordDriveRules.route(ok, send: .draft(empty), record: record), .refuse(RecordDriveRules.emptyText), "空稿不排队")
    eq(RecordDriveRules.route(ok, send: say, record: record), .reopen, "没有开着的、后端能用：按记录重开，直接收进胶囊架")
    eq(RecordDriveRules.route(open(.hand), send: say, record: record), .openCard(interject: false, unarchive: false), "开在手边：就在它上面发，留在手边")
    eq(RecordDriveRules.route(open(.shelf), send: say, record: record), .openCard(interject: false, unarchive: false), "收在右上角：就在它上面发")
    eq(RecordDriveRules.route(open(.expanded), send: say, record: record), .openCard(interject: false, unarchive: false), "右上角展开着：就在它上面发")
    eq(RecordDriveRules.route(open(.archived), send: say, record: record), .openCard(interject: false, unarchive: true), "归档着：先放回胶囊架（不展开）再发")
    eq(RecordDriveRules.route(open(.shelf, running: true), send: say, record: record), .openCard(interject: true, unarchive: false),
       "正在跑上一轮：照对话卡片里运行中再说一句的规矩，当插话发（不拒绝）")
    eq(RecordDriveRules.route(open(.shelf, running: true), send: .action(req(adopt, "a0")), record: record), .openCard(interject: true, unarchive: false),
       "正在跑时点按钮：隐藏消息插进这一轮（和对话卡片里一样）")
    eq(RecordDriveRules.route(open(.shelf, connected: false), send: say, record: record), .refuse(RecordDriveRules.connecting),
       "刚按记录重开、还在接回：不发（和对话卡片里没连上时一样，稍后再试）")
    var noBackend = ok
    noBackend.backendReady = false
    eq(RecordDriveRules.route(noBackend, send: say, record: record), .refuse(RecordDriveRules.noBackend), "要重开但后端用不了：不接")
    var openNoBackend = open(.shelf)
    openNoBackend.backendReady = false
    eq(RecordDriveRules.route(openNoBackend, send: say, record: record), .openCard(interject: false, unarchive: false), "开着、接上了会话的不看后端")
    var gone = ok
    gone.recordExists = false
    eq(RecordDriveRules.route(gone, send: say, record: record), .refuse(RecordDriveRules.missing), "记录不在了")
    var off = open(.hand)
    off.keepHistory = false
    eq(RecordDriveRules.route(off, send: say, record: record), .refuse(RecordDriveRules.historyOff), "「保存语音与对话记录」关着：开着也不接")
    eq(RecordDriveRules.route(ok, send: .text("  \n "), record: record), .refuse(RecordDriveRules.emptyText), "空的一句不发")
    let openBtn = AICardAgentRequest(conversation: record.uuidString, card: adopt, key: "a9", action: AICardAction(title: "打开", kind: .open, url: "https://example.com"))
    eq(RecordDriveRules.route(ok, send: .action(openBtn), record: record), .refuse(RecordDriveRules.notAgent), "打开 / 复制这类按钮不归这里")
    let link = AICardAgentRequest(conversation: record.uuidString, card: adopt, key: "a9", action: AICardAction(title: "不用了", kind: .open, url: "tapkite://dismiss/" + record.uuidString))
    eq(RecordDriveRules.route(ok, send: .action(link), record: record), .refuse(RecordDriveRules.notAgent), "tapkite:// 按钮 TapKite 自己办，不交给 Agent")
    eq(RecordDriveRules.route(ok, send: .action(req(adopt, "a0", conversation: UUID().uuidString)), record: record), .refuse(RecordDriveRules.otherRecord),
       "卡片属于别的记录：不接")
    eq(RecordDriveRules.route(ok, send: .action(req(adopt, "a0", conversation: record.uuidString.lowercased())), record: record), .reopen, "记录 id 大小写不算")
    eq(RecordDriveRules.route(ok, send: .action(req(adopt, "a0", conversation: nil)), record: record), .reopen, "没写记录 id 的请求照常接")
    check(![RecordDriveRules.missing, RecordDriveRules.historyOff, RecordDriveRules.noBackend, RecordDriveRules.connecting].contains { $0.contains("Claude") || $0.contains("Codex") },
          "原因是给用户看的中文短句，不写是哪个 AI")
}

section("自动任务发回这份对话的一轮：空着开新一轮、在跑插话或排着、没开着重开、发不回去") {
    let ev = RecordEvent(question: "自动任务有新情况：盯着评审区", prompt: "【自动任务 · 发回这份对话】…", interject: true)
    var wait = ev
    wait.interject = false
    eq(RecordDriveRules.eventRoute(open(.shelf), event: ev, steers: true), .round(unarchive: false), "开着、空着：作为新的一轮发")
    eq(RecordDriveRules.eventRoute(open(.hand), event: wait, steers: false), .round(unarchive: false), "在手边、空着：也是新的一轮（它在哪就留在哪）")
    eq(RecordDriveRules.eventRoute(open(.expanded), event: ev, steers: true), .round(unarchive: false), "展开着、空着：新的一轮")
    eq(RecordDriveRules.eventRoute(open(.archived), event: ev, steers: true), .round(unarchive: true), "归档着：先放回胶囊架收着，再开新的一轮")
    eq(RecordDriveRules.eventRoute(open(.shelf, running: true), event: ev, steers: true), .interject, "在跑、让插话、后端插得进去：插话")
    eq(RecordDriveRules.eventRoute(open(.shelf, running: true), event: wait, steers: true), .queue, "在跑、让等：排着")
    eq(RecordDriveRules.eventRoute(open(.shelf, running: true), event: ev, steers: false), .queue, "在跑、后端插不进话：排着，不为这个停掉它")
    eq(RecordDriveRules.eventRoute(open(.shelf, connected: false), event: ev, steers: true), .queue, "还在接回会话：排着（不像页面上点的那样拒绝）")
    eq(RecordDriveRules.eventRoute(ok, event: ev, steers: false), .reopen, "没有开着的、后端能用：照记录重开")
    var f = ok
    f.backendReady = false
    eq(RecordDriveRules.eventRoute(f, event: ev, steers: false), .refuse(RecordDriveRules.noBackend), "没开着、后端用不了：发不回去")
    f = ok
    f.recordExists = false
    eq(RecordDriveRules.eventRoute(f, event: ev, steers: false), .refuse(RecordDriveRules.missing), "记录不在了：发不回去")
    f = open(.shelf)
    f.keepHistory = false
    eq(RecordDriveRules.eventRoute(f, event: ev, steers: true), .refuse(RecordDriveRules.historyOff), "没开对话记录：发不回去")
    var blank = ev
    blank.prompt = " \n"
    eq(RecordDriveRules.eventRoute(open(.shelf), event: blank, steers: true), .refuse(RecordDriveRules.emptyText), "空的不发")
    check(AICardReplay.notSaidByUser("自动任务有新情况：盯着评审区") && AICardReplay.notSaidByUser("自动任务到点了：每天九点看一眼"), "这两种开头的那一行不算你开口说的")
    check(!AICardReplay.notSaidByUser("自动任务到点了吗") && !AICardReplay.notSaidByUser("自动任务有新情况就告诉我"), "你自己说的带这几个字的话照样算你说的")
}

section("卡上的按钮还能不能交出去") {
    func st(_ f: (AICardState) -> Void = { _ in }) -> AICardState { let s = AICardState(); f(s); return s }
    eq(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st()), nil, "没动过的：能点")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: nil, state: nil) != nil, "卡不在这份对话里了")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.dropped = "不用了" })?.contains("撤回") == true, "撤回了")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.stale = true })?.contains("过时") == true, "过时了")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.ended = true })?.contains("结束") == true, "结束了")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.busy = ["a0"] })?.contains("正在办") == true, "这个按钮正在办")
    check(RecordDriveRules.actionRefusal(req(adopt, "a1"), card: adopt, state: st { $0.busy = ["a0"] })?.contains("正在办") == true, "卡片级的按钮在办：整张卡都不能再按")
    eq(RecordDriveRules.actionRefusal(req(list, "r1:0"), card: list, state: st { $0.busy = ["r0:0"] }), nil, "清单里另一行在办：这一行照样能点")
    check(RecordDriveRules.actionRefusal(req(list, "r0:0"), card: list, state: st { $0.busy = ["r0:0"] }) != nil, "清单里这一行在办")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.deckPending = "a0" }) != nil, "一摞里刚拍了板（撤销期里）")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.usedAt = Date(); $0.done = ["a0"] })?.contains("办过") == true, "办过了")
    eq(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.usedAt = Date(); $0.ignored = true }), nil, "忽略了的又点：改主意了，照常办（和对话卡片里一样）")
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: adopt, state: st { $0.pendingCard = adopt }) != nil, "新版挂着（对话卡片里正有人在看）")
    var renamed = adopt
    renamed.actions[0].title = "记下来"
    check(RecordDriveRules.actionRefusal(req(adopt, "a0"), card: renamed, state: st())?.contains("更新") == true, "页面上那版的按钮和现在的对不上：卡刚更新了")
    eq(RecordDriveRules.actionRefusal(req(pick, "o1:0"), card: pick, state: st()), nil, "选项里的按钮")
}

section("哪份对话的情况变了要发通知") {
    var t = RecordActivityTracker(stepInterval: 1)
    let a = "A", b = "B"
    let run = RecordActivity(running: true, step: "正在思考…", needsUser: false)
    eq(t.changes([a: run], at: 0), [a], "新出现的（开始办）：发")
    eq(t.changes([a: run], at: 0.25), [], "没变：不发")
    var s2 = run
    s2.step = "搜索 周会 安排…"
    eq(t.changes([a: s2], at: 0.5), [], "只有「这一步」换了字、离上次不到 1 秒：先不发")
    var s3 = run
    s3.step = "搜索 周会 安排…（第 2 步）"
    eq(t.changes([a: s3], at: 1.1), [a], "到 1 秒了：发最新的那句（中间那句不丢成旧的）")
    eq(t.posted[a]?.activity.step, s3.step, "记下发出去的是哪句")
    var perm = s3
    perm.needsUser = true
    perm.step = "等你确认：删掉 3 个文件"
    eq(t.changes([a: perm], at: 1.2), [a], "开始等你：马上发（不等 1 秒）")
    var idle = perm
    idle.running = false
    idle.needsUser = false
    idle.step = "已完成"
    eq(t.changes([a: idle, b: run], at: 1.3), [a, b], "停下：马上发；另一份新出现也发")
    eq(t.changes([b: run], at: 1.4), [a], "关掉了（没了）：发一次（activity 变 nil）")
    eq(t.changes([b: run], at: 5), [], "之后不再发")
    eq(t.changes([a: run, b: run], at: 6), [a], "又开了：发")
    var stream = RecordActivityTracker(stepInterval: 1)
    var n = 0
    for i in 0..<40 {      // Agent 想的那几句流式出字：每 0.25 秒换一次字，10 秒
        var x = run
        x.step = "在想怎么排" + String(repeating: "。", count: i)
        n += stream.changes([a: x], at: Double(i) * 0.25).count
    }
    check(n <= 11, "流式出字每个增量都换字：10 秒里最多发 11 次（实际 \(n)）")
    eq(RecordDriveRules.activity(working: true, step: "  ", needsUser: false), RecordActivity(running: true, step: nil, needsUser: false), "没有这一步的字：step 是 nil")
}

section("从发起处飞到右上角") {
    let screen = CGRect(x: 0, y: 25, width: 1512, height: 920)
    let dot = CGRect(x: 1456, y: 35, width: 44, height: 44)
    let button = CGRect(x: 600, y: 500, width: 120, height: 32)
    let p = RecordFlight.plan(origin: button, screenshot: true, originScreen: screen, target: dot, targetScreen: screen, reduceMotion: false, duration: 0.76)
    eq(p, RecordFlightPlan(from: button, to: dot, duration: 0.76, arc: true, screenshot: true), "同一块屏幕、有截图：从按钮那块（截图）沿弧线飞进圆点")
    let p2 = RecordFlight.plan(origin: button, screenshot: false, originScreen: nil, target: dot, targetScreen: screen, reduceMotion: false, duration: 0.76)
    eq(p2?.from, CGRect(x: 660 - 22, y: 516 - 22, width: 44, height: 44), "没截图：从按钮中间飞一个圆点")
    check(p2?.screenshot == false && p2?.to == dot, "终点是圆点")
    eq(RecordFlight.plan(origin: button, screenshot: true, originScreen: screen, target: dot, targetScreen: screen, reduceMotion: true, duration: 0.76), nil,
       "减弱动态效果：不飞（圆点直接出现）")
    eq(RecordFlight.plan(origin: nil, screenshot: false, originScreen: nil, target: dot, targetScreen: screen, reduceMotion: false, duration: 0.76), nil, "没有起点：不飞")
    eq(RecordFlight.plan(origin: button, screenshot: true, originScreen: screen, target: nil, targetScreen: screen, reduceMotion: false, duration: 0.76), nil, "没地方落：不飞")
    // 设置窗口在左边那块屏幕，胶囊架在右边那块（主屏）：从主屏上离按钮最近的地方（左边缘、同样高）飞一个圆点进去
    let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    let far = CGRect(x: -900, y: 400, width: 120, height: 32)
    let p3 = RecordFlight.plan(origin: far, screenshot: true, originScreen: left, target: dot, targetScreen: screen, reduceMotion: false, duration: 0.76)
    eq(p3?.from, CGRect(x: 12, y: 416 - 22, width: 44, height: 44), "不在同一块屏幕：从胶囊架那块屏幕上离起点最近的地方飞一个圆点")
    check(p3?.to == dot && p3?.screenshot == false && p3.map { screen.contains($0.from) && screen.contains($0.to) } == true, "整段都在胶囊架那块屏幕上（终点是胶囊架实际所在的位置）")
    let below = CGRect(x: 200, y: 1200, width: 100, height: 30)
    let p4 = RecordFlight.plan(origin: below, screenshot: false, originScreen: CGRect(x: 0, y: 1080, width: 1920, height: 1080), target: dot, targetScreen: screen,
                               reduceMotion: false, duration: 0.76)
    eq(p4?.from, CGRect(x: 250 - 22, y: 25 + 920 - 12 - 44, width: 44, height: 44), "下面那块屏幕：从胶囊架那块的底边进来")
}

section("交出去的那一轮写回记录后：凭记录重放得到的状态") {
    // 页面上只凭记录画了这三张（AICardReplay.replay）；在页面里点了「采用」、选了「周四 · 就这天」、点了清单第 2 行的「接着办」。
    // driver 在对话卡片里照点同一个按钮办（没在跑 → 新的一轮「在卡片「…」上点了「…」」，按钮在办、带到新的一轮）；Agent 回报以后外壳写回记录：
    // 新的一轮记成用户的一句 + 回答，卡片状态（按过哪个、选了哪个、用完了）记在卡所在的那几轮（带过去的同一个状态，两轮记得一样）
    let first = "我把这几件理了一下。\n\n```tapkite\n[" + [adoptJSON, pickJSON, listJSON].joined(separator: ",") + "]\n```"
    let before: [AICardReplay.Turn] = [.init(user: true, text: "这周的事帮我理一下"), .init(user: false, text: first)]
    let page = AICardReplay.replay(before, states: [:])
    eq(page.cards.map(\.id), ["skill", "slot", "todo"], "页面上画的三张（没拍的决策卡在前）")
    // 页面那边：交给 driver（这里是假的出口）→ 按钮在办
    let set = AICardSet(cards: page.cards, records: page.records, conversation: record.uuidString)
    var asked: [AICardAgentRequest] = []
    AICardSet.agentExit = { asked.append($0); return true }
    check(set.handOff("skill", key: "a0", action: adopt.actions[0]) && set.state("skill")?.busy == ["a0"], "页面：交出去了，「采用」在办")
    check(asked.first.map { RecordDriveRules.route(ok, send: .action($0), record: record) } == .reopen, "交出去的请求 driver 接得住（这份对话没开着：重开）")
    check(asked.first.map { RecordDriveRules.actionRefusal($0, card: AICardReplay.rounds(before, states: [:]).last?.cards["skill"],
                                                             state: AICardReplay.rounds(before, states: [:]).last?.states["skill"]) } == .some(nil),
          "照记录重放查：这个按钮能点")
    AICardSet.agentExit = nil
    // 外壳办完写回的记录（照 AgentCardShell.cardAction / promote / cardStateRecords 的样子）
    func rec(_ f: (AICardState) -> Void) -> AICardStateRecord { let s = AICardState(); f(s); return AICardStateRecord(s) }
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    let adopted = rec { $0.done = ["a0"]; $0.usedAt = t0; $0.usedLine = "记成习惯了"; $0.statusLine = "记成习惯了" }
    let picked = rec { $0.picked = (1, 0); $0.selected = 1; $0.done = ["o1:0"]; $0.usedAt = t0; $0.usedLine = "周会改到周四了" }
    let rowDone = rec { $0.done = ["r1:0"]; $0.statusLine = "续订好了" }
    let turns = before + [
        .init(user: true, text: "在卡片「把这条做法记成习惯？」上点了「采用」"),
        .init(user: false, text: "记下了。\n\n```tapkite\n" + #"{"op":"status","id":"skill","ok":true,"line":"记成习惯了"}"# + "\n```"),
        .init(user: true, text: "在卡片「周会挪到哪天」上点了「周四 · 就这天」"),
        .init(user: false, text: "改好了。\n\n```tapkite\n" + #"{"op":"status","id":"slot","ok":true,"line":"周会改到周四了"}"# + "\n```"),
        .init(user: true, text: "在卡片「还没办完的」上点了「接着办」"),
        .init(user: false, text: "续订好了。\n\n```tapkite\n" + #"{"op":"status","id":"todo#r1:0","ok":true,"line":"续订好了"}"# + "\n```"),
    ]
    let states = ["0/skill": adopted, "1/skill": adopted, "0/slot": picked, "1/slot": picked, "2/slot": picked,
                  "0/todo": rowDone, "1/todo": rowDone, "2/todo": rowDone, "3/todo": rowDone]
    let rounds = AICardReplay.rounds(turns, states: states)
    eq(rounds.count, 4, "三次点按钮各是一轮")
    let r0 = rounds[0]
    check(r0.states["skill"]?.done == ["a0"] && r0.states["skill"]?.usedAt == t0, "采用了：「采用」按过、用完了")
    check(r0.states["slot"]?.picked?.option == 1 && r0.states["slot"]?.picked?.action == 0 && r0.states["slot"]?.done == ["o1:0"], "选了哪个：周四 · 就这天")
    check(r0.states["todo"]?.done == ["r1:0"] && r0.states["todo"]?.statusLine == "续订好了", "清单第 2 行按过、回报的那句")
    check(rounds.allSatisfy { $0.states.values.allSatisfy { $0.busy.isEmpty } }, "重放出来没有在办的（在办不记进记录）")
    let after = AICardReplay.replay(turns, states: states)
    eq(after.cards.map(\.id), ["todo"], "最后一轮卡片栏里：拍过板的两张收进「用过的」，结果卡还在")
    eq(after.records["todo"]?.done, ["r1:0"], "结果卡的状态照记录")
    // 页面按更新了的记录重画：交出去的不再算在办，拍过板的不在栏里了
    set.replace(cards: after.cards, records: after.records)
    check(set.card("skill") == nil && set.state("todo")?.done == ["r1:0"] && set.state("todo")?.busy.isEmpty == true, "页面按记录重画：不再算在办，状态照记录")

    // 点按钮另开的那一轮在记录里是一句「用户的话」，但不是你开口说的：眼前另一张没拍的决策卡照样等你（外壳当时就是这样，重放也一样）
    let one: [AICardReplay.Turn] = before + [
        .init(user: true, text: AICardReplay.actionLabel(card: adopt.title, action: "采用")),
        .init(user: false, text: "记下了。\n\n```tapkite\n" + #"{"op":"status","id":"skill","ok":true}"# + "\n```"),
    ]
    let oneRounds = AICardReplay.rounds(one, states: ["0/skill": adopted, "1/skill": adopted])
    check(oneRounds[1].states["slot"] != nil && oneRounds[1].states["slot"]?.talked == false, "点按钮另开的一轮：没拍的「周会挪到哪天」带过去、还在等你拍板")
    check(AICardReplay.replay(one, states: ["0/skill": adopted, "1/skill": adopted]).records["slot"]?.talked == nil, "页面上它照样是要你拍板的样子")
    let said = before + [.init(user: true, text: "都先放着吧"), .init(user: false, text: "好。")]
    check(AICardReplay.rounds(said, states: [:])[1].states["slot"]?.talked == true, "真的开口说了一句：照旧算在回应眼前的卡（不再催）")
    check(AICardReplay.notSaidByUser("在卡片「把这条做法记成习惯？」上点了「采用」") && AICardReplay.notSaidByUser("在卡片上点了「好」")
          && AICardReplay.notSaidByUser("后台的「上传数据集」跑完了") && AICardReplay.notSaidByUser("后台的「打包」没跑成（退出码 1）")
          && AICardReplay.notSaidByUser("后台的「监视」被停掉了") && AICardReplay.notSaidByUser("后台任务有结果了：好了")
          && !AICardReplay.notSaidByUser("在卡片上写点什么") && !AICardReplay.notSaidByUser("后台的事你看着办"), "哪几句不是你开口说的")
}

section("页面上那张卡留在了前面几轮（你打字开的一轮只带 8 张）：照样能交出去，交出去时拿回到眼前这一轮") {
    // 卡多的一份：9 张结果卡 + 排在最后的「还没办完的」清单（行里有交回 Agent 的「接着办」）；之后你打字问了一句
    let fillers = (1...9).map { #"{"id":"f\#($0)","type":"object","title":"第 \#($0) 件","rows":[{"title":"x"}]}"# }
    let first = "整理好了。\n\n```tapkite\n[" + (fillers + [listJSON]).joined(separator: ",") + "]\n```"
    let turns: [AICardReplay.Turn] = [.init(user: true, text: "日报"), .init(user: false, text: first), .init(user: true, text: "第三件怎么回事")]
    let rounds = AICardReplay.rounds(turns, states: [:])
    check(rounds[1].cards["todo"] == nil, "你打字开的一轮：排在最后的「还没办完的」没带过去")
    eq(AICardReplay.collect(turns, states: [:]).cards.map(\.id).last, "todo", "页面上照样画着（每一轮还在的都算）")
    let hit = AICardReplay.latest("todo", in: rounds)
    check(hit?.state === rounds[0].states["todo"], "按记录查：找到第 0 轮那张")
    eq(RecordDriveRules.actionRefusal(req(list, "r0:0"), card: hit?.card, state: hit?.state), nil, "能点（以前只看最后一轮：「那张卡已经不在这份对话里了」）")
    // 外壳交出去时拿回到第 1 轮、记进状态；重新打开照样在第 1 轮，再开的一轮照常带
    let back = AICardStateRecord({ let s = AICardState(); s.broughtBack = [1]; s.busy = []; s.done = ["r0:0"]; s.statusLine = "办好了"; return s }())
    let after = turns + [.init(user: false, text: "第三件是这样的。"), .init(user: true, text: AICardReplay.actionLabel(card: list.title, action: "接着办"))]
    let r2 = AICardReplay.rounds(after, states: ["0/todo": back, "1/todo": back, "2/todo": back])
    check(r2[1].states["todo"] === r2[0].states["todo"] && r2[2].states["todo"] === r2[0].states["todo"], "拿回到第 1 轮、点按钮开的第 2 轮照常带过去（同一个状态）")
    eq(r2[2].states["todo"]?.statusLine, "办好了", "状态照记录")
}

print(failed == 0 ? "\n全部通过：\(passed) 项" : "\n失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
