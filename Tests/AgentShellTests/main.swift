// AgentShellTests — Agent 对话卡片外壳（AgentCardShell 和从它拆出来的几块）的行为：不开窗口（卡片一直收在右上角的样子，不排位置）
import Cocoa

var passed = 0, failed = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    if ok { passed += 1 } else { failed += 1; print("✗ \(name)（第 \(line) 行）") }
}
func section(_ s: String) { print("— \(s)") }
setvbuf(stdout, nil, _IONBF, 0)
Log.toFile = false
NSApplication.shared.setActivationPolicy(.prohibited)
UserDefaults.standard.setVolatileDomain(["aiCardPileThreshold": 3, "aiCardRailSide": "auto", "aiCardColumnWidth": 0], forName: UserDefaults.argumentDomain)

/// 让主线程转一会儿（定时器、asyncAfter 才会到）；cond 成立就提前回来
@discardableResult
func wait(_ limit: TimeInterval = 5, until cond: () -> Bool = { false }) -> Bool {
    let end = Date().addingTimeInterval(limit)
    while !cond() {
        if Date() >= end { return cond() }
        RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.01)))
    }
    return true
}

func tap(_ s: String) -> String { "\n```tapkite\n" + s + "\n```\n" }
let timeCard = #"{"id":"time","type":"choice","title":"挑一个时间","options":[{"title":"周三","actions":[{"title":"发邀请","do":"agent","style":"primary","say":"发周三的","done":"发了周三"}]},{"title":"周四","actions":[{"title":"发邀请","do":"agent","style":"primary","say":"发周四的","done":"发了周四"}]}]}"#
let guestCard = #"{"id":"guests","type":"list","title":"嘉宾名单","rows":[{"title":"林夏","actions":[{"title":"催","do":"agent","say":"催林夏"}]},{"title":"唐一苇","actions":[{"title":"催","do":"agent","say":"催唐一苇"}]}]}"#
let roomCard = #"{"id":"room","type":"confirm","title":"订会议室","body":"云栖厅，两小时","actions":[{"title":"订","do":"agent","style":"primary","say":"订云栖厅","busy":"在订…"},{"title":"不订","do":"deny"}]}"#

/// 一张收着的卡：不排窗口，别的照常。sent 是交回 Agent 的隐藏消息
final class Desk {
    let shell: AgentCardShell
    var sent: [String] = []
    var flushes = 0
    var text = ""
    init(folder: Bool = true, retries: [TimeInterval] = [0.05, 0.05, 0.05], connected: Bool = true) {
        let was = AgentCardShell.usesFolder
        AgentCardShell.usesFolder = folder
        shell = AgentCardShell(appBundleID: nil)
        AgentCardShell.usesFolder = was
        shell.dock = .shelf
        shell.current.question = "约个时间"
        shell.timing = AgentShellTiming(undo: 0.05, undoMax: 0.1, flip: 0.01, retries: retries)
        if connected { shell.onCardAction = { [unowned self] in self.sent.append($0) } }
        shell.onFlushed = { [unowned self] in self.flushes += 1 }
    }
    /// 一轮：说一段话（带卡片）、结束
    func say(_ s: String) {
        if !shell.running { text = ""; shell.setRunning(true) }
        text += s
        shell.setMessage(text)
    }
    func end() { shell.setRunning(false) }
    func round(_ s: String) { say(s); end() }
    func press(_ id: String, _ key: String) {
        guard let a = shell.current.cards[id]?.action(for: key) else { check(false, "找不到按钮 \(id) \(key)"); return }
        shell.cardAction(id, key: key, action: a)
    }
    /// 点了交回 Agent 的按钮以后，Agent 接着跑这一轮
    func answer(_ s: String) { shell.setRunning(true); text = s; shell.setMessage(s) }
    static func card(_ json: String) -> AICard {
        guard case .put(let c)? = AICardProtocol.parseBlock(json).first else { fatalError("没解析出卡片") }
        return c
    }
    func st(_ id: String) -> AICardState { shell.rounds.last { $0.states[id] != nil }!.states[id]! }
    func hand(_ target: String) -> AgentHandoff? { shell.handoffs[target] }
    /// 自动重试问了几次「做了吗」
    var asks: Int { sent.filter { $0.contains("做了吗") }.count }
}

// ================= 交回 Agent：等回报、自动重试 3 次 =================

section("交回去、按时回报")
do {
    let d = Desk()
    d.round("两个时间都行。" + tap("[\(timeCard),\(guestCard)]"))
    d.press("time", "o0:0")
    check(d.sent.count == 1 && d.sent[0].contains("status 报告 time"), "点了按钮：一条隐藏消息，说清按哪个 id 回报（\(d.sent)）")
    check(d.hand("time")?.phase == .waiting && d.hand("time")?.key == "o0:0" && d.hand("time")?.tries == 0, "记下来等回报")
    check(d.st("time").busy == ["o0:0"] && d.shell.isWorking && d.shell.isActive, "按钮在转圈，算在干活")
    d.press("guests", "r1:0")
    check(d.hand("guests#r1:0")?.cardId == "guests" && d.shell.handoffs.count == 2, "行内按钮按「卡片#行」各等各的")
    check(d.shell.processLook.title == "催…" && d.shell.processLook.spinning, "过程块写最近按的那件（\(d.shell.processLook.title)）")
    d.answer("好的。" + tap(#"{"op":"status","id":"guests#r1:0","ok":true,"line":"催过了"}"#))
    check(d.hand("guests#r1:0") == nil && d.st("guests").done == ["r1:0"] && d.st("guests").busy.isEmpty, "只办好了一件：那一件收掉")
    check(d.hand("time") != nil, "另一件还等着")
    d.answer(tap(#"{"op":"status","id":"time","ok":true,"line":"邀请发出去了"}"#))
    check(d.shell.handoffs.isEmpty && d.st("time").usedLine == "邀请发出去了" && d.st("time").done.contains("o0:0"), "回报办好了：不再等，用过的那行写结果")
    d.end()
    wait(0.2)
    check(d.asks == 0 && d.shell.failedCount == 0, "没有自动重试")
}

section("没回报：自动问 3 次，还不行标琥珀")
do {
    let d = Desk(retries: [0.05, 0.06, 2])
    d.round("挑一个。" + tap(timeCard))
    d.press("time", "o1:0")
    wait(1) { d.st("time").usedAt != nil }
    d.answer("好。")
    d.end()
    var h = d.hand("time")
    check(h?.phase == .retry && h?.tries == 0 && h?.reason == "没回报", "这一轮结束了没回报：等着重试（\(String(describing: h?.phase))）")
    check(d.st("time").retryNote == "没回报 · 0.1 秒后自动重试", "卡上写多久后重试（\(d.st("time").retryNote ?? "nil")）")
    check(d.st("time").busy == ["o1:0"] && d.st("time").failed == nil && d.shell.isWorking, "按钮照样转圈，不算没成功")
    check(d.st("time").usedAt == nil && d.st("time").usedLine == nil && d.st("time").picked == nil && d.st("time").selected == 1, "已经收进「用过的」的拿回来，开着选的那个")
    check(wait(until: { d.asks == 1 }), "到点自动问一次")
    check(d.sent.last?.hasPrefix("【卡片操作】「挑一个时间」（id: time，点的是「发邀请」）做了吗？") == true, "问的是哪张卡、哪个按钮（\(d.sent.last ?? "")）")
    h = d.hand("time")
    check(h?.phase == .waiting && h?.tries == 1 && d.st("time").retryNote == "自动重试第 1 次…", "第 1 次（\(d.st("time").retryNote ?? "nil")）")
    check(d.shell.rounds.count == 2, "自动问的不另开一轮")
    d.answer("嗯。"); d.end()
    check(wait(until: { d.asks == 2 }) && d.st("time").retryNote == "自动重试第 2 次…", "第 2 次")
    d.answer(tap(#"{"op":"status","id":"time","ok":false,"line":"满房了"}"#))
    check(d.hand("time")?.phase == .retry && d.st("time").retryNote == "满房了 · 2 秒后自动重试", "报了没成功：不等这一轮结束，马上排下一次（\(d.st("time").retryNote ?? "nil")）")
    d.answer(tap(#"{"op":"status","id":"time","ok":false,"line":"真满了"}"#))
    check(d.hand("time")?.phase == .retry && d.hand("time")?.reason == "真满了" && d.st("time").retryNote == "满房了 · 2 秒后自动重试", "等着重试时又报没成功：只换原因，次数不变")
    d.end()
    check(d.hand("time")?.phase == .retry, "这一轮结束：已经在等重试的不动")
    check(wait(until: { d.asks == 3 }), "第 3 次")
    d.answer("还是不行。"); d.end()
    check(d.hand("time")?.phase == .failed && d.hand("time")?.tries == 3, "3 次用完：没成功")
    let st = d.st("time")
    check(st.failed == "没回报" && st.failedKey == "o1:0" && st.retried == 3 && st.retryNote == nil && st.busy.isEmpty, "标琥珀，写自动重试了几次")
    check(d.shell.failedCount == 1 && d.shell.needsYou && !d.shell.isWorking && !d.shell.isActive, "要找你了，不算在干活")
    check(d.shell.shelfStatus().line == "1 件没成功 · 点开看" && d.shell.shelfStatus().tone == .amber, "胶囊上写没成功（\(d.shell.shelfStatus().line)）")
    d.shell.acknowledgeOutstanding()
    check(d.shell.failedCount == 1 && !d.shell.needsYou && d.shell.shelfStatus().tone == .plain, "点开看过：还写着，不再琥珀")
    d.answer(tap(#"{"op":"status","id":"time","ok":false,"line":"对方没空"}"#)); d.end()
    check(d.st("time").failed == "对方没空" && d.hand("time")?.phase == .failed, "标了以后又报没成功：换掉写着的原因")
    wait(0.2)
    check(d.asks == 3, "不再自动问")
    // 点「重试」
    d.press("time", "o1:0")
    check(d.asks == 4 && d.hand("time")?.phase == .waiting && d.hand("time")?.tries == 0, "点「重试」：先问做了没有，重新数 3 次")
    check(d.st("time").busy == ["o1:0"] && d.st("time").failed == nil && d.st("time").failedKey == nil && d.st("time").retried == 0, "琥珀去掉、又在转圈")
    d.answer("好。"); d.end()
    check(d.hand("time")?.phase == .retry && d.hand("time")?.tries == 0, "还没回报：从第 1 次重新来")
    d.answer(tap(#"{"op":"status","id":"time","ok":true,"line":"这回发出去了"}"#)); d.end()
    check(d.shell.handoffs.isEmpty && d.st("time").usedAt != nil && d.st("time").usedLine == "这回发出去了" && d.st("time").picked?.option == 1, "晚到的「办好了」照样认，飞进「用过的」")
    let n = d.sent.count
    wait(0.3)
    check(d.sent.count == n, "办好了：排着的那次重试不再问")
}

section("你停下的：不重试")
do {
    let d = Desk()
    d.round(tap("[\(timeCard),\(guestCard)]"))
    d.press("guests", "r0:0")
    d.shell.setRunning(true)
    d.shell.requestStop()
    d.end()
    check(d.shell.handoffs.isEmpty && d.st("guests").busy.isEmpty && d.st("guests").failed == nil, "点了 ■：按钮复原，不等了")
    wait(0.2)
    check(d.asks == 0, "不自动问")
}

section("后台还在跑：不算没回报")
do {
    let d = Desk()
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.shell.setRunning(true)
    d.shell.setBackgroundTasks(["催人"])
    d.end()
    check(d.hand("guests#r0:0")?.phase == .waiting && d.st("guests").retryNote == nil, "后台还有东西在跑：接着等")
    d.answer(tap(#"{"op":"status","id":"guests#r0:0","ok":false,"line":"没接"}"#))
    check(d.hand("guests#r0:0")?.phase == .retry, "报了没成功：照样排重试")
    d.end()
    wait(0.25)
    check(d.asks == 0 && d.hand("guests#r0:0")?.phase == .retry && d.hand("guests#r0:0")?.tries == 0, "到点时后台还在跑：先不问，往后推")
    check((d.hand("guests#r0:0")?.retryAt ?? 0) > CACurrentMediaTime() + 4, "推 5 秒")
}

section("Agent 说还在做")
do {
    let d = Desk(retries: [])
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.answer("好。"); d.end()
    check(d.hand("guests#r0:0")?.phase == .failed && d.st("guests").failed == "没回报" && d.st("guests").retried == 0, "不许自动重试时：第一次没回报就标琥珀")
    d.answer(tap(#"{"op":"progress","id":"guests#r0:0","line":"打第二遍电话"}"#))
    let h = d.hand("guests#r0:0")
    check(h?.phase == .waiting && h?.progressAt != nil && d.st("guests").failed == nil && d.st("guests").busy == ["r0:0"], "说还在做：拉回「在办」")
    check(d.st("guests").retryNote == "打第二遍电话", "卡上写进展")
    d.end()
    check(d.hand("guests#r0:0")?.phase == .waiting, "这一轮结束也不算没回报")
    d.answer(tap(#"{"op":"progress","id":"guests"}"#))
    check(d.st("guests").retryNote == "还在做…", "没带是哪一行：算到这张卡最近交出去的那件")
}

section("卡片撤回了、被更正了、没连上")
do {
    var d = Desk(retries: [0.05])
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.answer(tap(#"{"op":"drop","id":"guests","why":"不办了"}"#))
    check(d.shell.handoffs.isEmpty && d.st("guests").busy.isEmpty, "撤回了：不再等")
    d.end(); wait(0.15)
    check(d.asks == 0, "也不再问")

    d = Desk(retries: [0.05, 0.05])
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.answer("嗯。"); d.end()
    d.shell.onCardAction = nil
    check(wait(until: { d.hand("guests#r0:0")?.phase == .failed }), "到点时没连上 Agent：接着往下数，数完标琥珀")
    check(d.st("guests").failed == "还没连上 Agent" && d.hand("guests#r0:0")?.tries == 2, "写没连上（\(d.st("guests").failed ?? "nil")）")
    d.press("guests", "r0:0")
    check(d.hand("guests#r0:0")?.phase == .failed, "没连上时点「重试」：不动")

    d = Desk(connected: false)
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    check(d.shell.handoffs.isEmpty && d.st("guests").failed == "还没连上 Agent，稍后再点", "没连上时点按钮：不交，写没连上")

    d = Desk(retries: [0.05])
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.answer("嗯。"); d.end()
    d.shell.close(animated: false)
    wait(0.15)
    check(d.asks == 0, "关掉了：排着的重试不再问")
}

section("几件同时到点：合成一条问")
do {
    let d = Desk(retries: [0.05])
    d.round(tap(guestCard))
    d.press("guests", "r0:0")
    d.press("guests", "r1:0")
    d.answer("嗯。"); d.end()
    check(wait(until: { d.asks > 0 }) && d.asks == 1 && d.sent.last?.contains("1. 「嘉宾名单」（id: guests#r0:0") == true && d.sent.last?.contains("2. 「嘉宾名单」（id: guests#r1:0") == true,
          "一条里按交出去的先后写两件（\(d.sent.last ?? "")）")
}

section("一摞里一起交出去的")
do {
    let d = Desk(folder: false, retries: [0.05])
    d.round(tap("[\(timeCard),\(roomCard)]"))
    _ = d.shell.railModel()
    check(d.shell.current.deckOn, "要拍板的 2 张：叠成一摞")
    d.press("room", "a0")
    d.press("time", "o0:0")
    check(d.shell.handoffs.isEmpty && d.shell.batchTimes?.count == 2, "先放着，能撤销")
    check(wait(until: { d.sent.count == 1 }) && d.shell.handoffs.count == 2, "到点一条交出去，各等各的（\(d.shell.handoffs.count)）")
    func row(_ id: String) -> AgentDeckRow? { d.shell.current.deckRows.first { $0.id == id } }
    check(row("room")?.phase == .sending && row("time")?.phase == .sending, "两行都在办")
    d.answer(tap(#"{"op":"status","id":"room","ok":false,"line":"满了"}"#))
    check(row("room")?.phase == .retrying && row("room")?.note == "满了 · 0.1 秒后自动重试", "没成功的那行写多久后重试（\(row("room")?.note ?? "nil")）")
    check(d.st("room").retryNote == nil && d.st("room").picked == nil, "小字写在那一行上，不写在卡上")
    d.answer(tap(#"{"op":"progress","id":"time","line":"在写邀请"}"#))
    check(row("time")?.phase == .sending && row("time")?.note == "在写邀请" && d.st("time").retryNote == "在写邀请", "还在做：行上和卡上都写")
    d.end()
    check(wait(until: { d.asks == 1 }) && row("room")?.note == "自动重试第 1 次…" && row("room")?.phase == .sending, "到点问了，那一行写第几次")
    d.answer("不行。"); d.end()
    check(row("room")?.phase == .failed && row("room")?.note == nil && d.st("room").failed == "没回报" && d.st("room").retried == 1, "用完了：那一行琥珀")
    check(d.shell.railModel().processed?.rows.first { $0.id == "room" }?.line == "没回报 · 自动重试了 1 次", "写自动重试了几次")
    d.shell.rail.onEvent?(.deckRetry(id: "room"))
    check(d.asks == 2 && row("room")?.phase == .sending && d.hand("room")?.phase == .waiting, "那一行点「重试」：再问")
    d.shell.setRunning(true)
    d.shell.requestStop()
    d.end()
    check(row("room")?.phase == .failed && d.st("room").failed == "停下了" && d.hand("room")?.phase == .failed, "停下了：那一行琥珀写「停下了」，还能重试")
    d.answer(tap(#"{"op":"drop","id":"room","why":"改线上了"}"#)); d.end()
    check(d.hand("room") == nil && row("room")?.phase == .done && row("room")?.note == "改线上了", "撤回了：那一行当办完了，写原因")
}

section("AgentHandoffReducer：只看状态和要做的事")
do {
    typealias R = AgentHandoffReducer
    let send = AICardAction(title: "发", kind: .agent)
    var s = AgentHandoffState()
    var facts = AgentHandoffFacts(cards: ["a": .init(title: "甲"), "b": .init(title: "乙")], retries: [2, 5])
    func go(_ a: AgentHandoffAction) -> [AgentHandoffEffect] { R.reduce(&s, a, facts) }

    check(go(.handedOff(cardId: "a", key: "a0", action: send, inDeck: false, at: 10)) == [.cancelTimer(.retry)], "交出去：没有要重试的，不定时")
    _ = go(.handedOff(cardId: "b", key: "r2:0", action: send, inDeck: true, at: 11))
    check(s.items.keys.sorted() == ["a", "b#r2:0"] && s.sorted.map(\.cardId) == ["a", "b"] && s.isBusy, "按回报 id 记着，按先后排")
    check(s.find("b")?.key == "r2:0" && s.find("b#r2:0")?.cardId == "b" && s.find("b#r9:0") == nil && s.find("c") == nil, "回报只写卡片 id：算最近那件；写了哪一行的只认那一行")
    check(go(.turnEnded(stopped: false, at: 20)).last == .startTimer(.retry, at: 22), "这一轮结束：2 秒后问")
    check(s.items["a"]?.phase == .retry && s.items["b#r2:0"]?.phase == .retry, "两件都等着重试")
    check(go(.retryDue(at: 21)) == [.startTimer(.retry, at: 22), .refresh], "没到点：什么都不问，接着等")
    let asked = go(.retryDue(at: 22))
    check(asked.count == 6 && asked.last == .refresh && asked[4] == .ask(s.sorted) && asked[3] == .cancelTimer(.retry), "到点：先改卡片、定好时，再发一条（\(asked.count)）")
    check(s.sorted.map(\.tries) == [1, 1], "各算一次")
    // 报了没成功：第 2 次等 5 秒；另一件办好了
    check(go(.reported(target: "a", ok: false, reason: nil, at: 30)).last == .startTimer(.retry, at: 35) && s.items["a"]?.reason == "没成功", "没写原因：写「没成功」，第 2 次等 5 秒")
    _ = go(.reported(target: "b#r2:0", ok: true, reason: nil, at: 31))
    check(s.items["b#r2:0"] == nil, "办好了：拿掉")
    facts.backgroundCount = 1
    check(go(.retryDue(at: 35)) == [.startTimer(.retry, at: 40)] && s.items["a"]?.tries == 1, "后台还在跑：推 5 秒，不算次数")
    facts.backgroundCount = 0
    facts.connected = false
    let lost = go(.retryDue(at: 40))
    check(s.items["a"]?.phase == .failed && s.items["a"]?.tries == 2 && !lost.contains { if case .ask = $0 { return true } else { return false } }, "没连上：不发，算一次没成功")
    check(go(.retryTapped(target: "a", at: 41)).isEmpty, "没连上时点「重试」：不动")
    facts.connected = true
    _ = go(.acknowledged(targets: ["a", "没有的"]))
    check(s.items["a"]?.acknowledged == true && !s.isBusy, "点开看过")
    check(go(.retryTapped(target: "a", at: 50)).suffix(3) == [.cancelTimer(.retry), .ask(s.sorted), .refresh] && s.items["a"]?.started == 50, "点「重试」：先定时再问，算最近按的")
    facts.retries = []
    _ = go(.turnEnded(stopped: false, at: 51))
    check(s.items["a"]?.phase == .failed && s.items["a"]?.acknowledged == false, "又没成功：重新找你")

    // 还在做
    _ = go(.progressed(target: "a", note: "在弄", at: 60))
    let id = s.items["a"]!.id
    check(go(.turnEnded(stopped: false, at: 61)) == [.cancelTimer(.retry)] && s.items["a"]?.phase == .waiting, "说了还在做：这一轮结束不算没回报")
    check(go(.progressTimedOut(id: id, idle: false, at: 60 + R.inProgressMax)).isEmpty, "15 分钟到了但还在跑：接着等")
    _ = go(.progressed(target: "a", note: "还在弄", at: 100))
    check(go(.progressTimedOut(id: id, idle: true, at: 60 + R.inProgressMax)).isEmpty, "中间又报过一次：从那次重新算")
    let replaced = go(.handedOff(cardId: "a", key: "a0", action: send, inDeck: false, at: 110))
    check(replaced.first == .cancelTimer(.progress(id)) && s.items["a"]?.id != id, "同一个按钮又交一次：旧的那件不等了")
    _ = go(.progressed(target: "a", note: "在弄", at: 120))
    check(go(.progressTimedOut(id: id, idle: true, at: 120 + R.inProgressMax)).isEmpty, "旧的那件的定时不算数")
    check(go(.progressTimedOut(id: s.items["a"]!.id, idle: true, at: 120 + R.inProgressMax)).last == .refresh && s.items["a"]?.reason == "没回报", "15 分钟没再报：按没回报算")

    // 后台都跑完了还没动静、停下、卡片没了、关掉
    _ = go(.handedOff(cardId: "b", key: "a0", action: send, inDeck: true, at: 200))
    check(go(.backgroundWentQuiet(at: 220)).last == .refresh && s.items["b"]?.phase == .failed, "后台跑完好一会没动静：按没回报算")
    check(go(.backgroundWentQuiet(at: 221)).isEmpty, "没有在等的：什么都不做")
    _ = go(.handedOff(cardId: "b", key: "a0", action: send, inDeck: true, at: 230))
    _ = go(.turnEnded(stopped: true, at: 231))
    check(s.items["b"]?.phase == .failed && s.items["b"]?.reason == "停下了", "一摞里的停下：留着，能重试")
    check(go(.cardsChanged).isEmpty, "卡片没变：不动")
    facts.cards["b"]?.withdrawn = "改线上了"
    facts.cards["a"] = nil
    let gone = go(.cardsChanged)
    check(s.items.isEmpty && gone.contains { if case .card(_, .withdrawn(reason: "改线上了")) = $0 { return true } else { return false } }, "撤回了的写原因，找不到卡的直接拿掉")
    _ = go(.handedOff(cardId: "b", key: "a0", action: send, inDeck: false, at: 240))
    facts.cards = [:]
    check(go(.cardsChanged) == [.cancelTimer(.retry)] && s.items.isEmpty, "那张卡哪一轮都没有了：拿掉，定时也取消")
    check(go(.closed) == [.cancelTimer(.retry)] && go(.reported(target: "a", ok: true, reason: nil, at: 1)).isEmpty, "关掉：定时取消；没在等的回报不管")
    check([0, 0.3, 1, 2.4, 10].map(R.secs) == ["0", "0.3", "1", "2", "10"], "秒数的写法")
}

section("只看文字、只看记录的几条规则")
do {
    typealias T = AgentReplyText
    check(T.firstSentence("查好了。明天去。", complete: false) == "查好了。" && T.firstSentence("还没写完", complete: true) == nil && T.firstSentence("还没写完", complete: false) == "还没写完" && T.firstSentence("  \n", complete: false) == nil, "第一句：到句号为止；没写完的看要不要")
    check(T.firstSentence("**重点**\n下一行", complete: true) == "重点", "第一句：换行也算完，去掉粗体记号")
    check(T.lastSentence("先看文件。\n- 再改一处") == "再改一处" && T.lastSentence("---") == nil && T.lastSentence("好！真的好？") == "真的好？", "最后一句：去掉列表记号，分隔线不算")
    check(T.clip(String(repeating: "字", count: 61)).count == 61 && T.clip(String(repeating: "字", count: 61)).hasSuffix("…") && T.clip(String(repeating: "字", count: 60)).count == 60, "太长的截到 60 个字")
    check(T.replyText(" **好** 的\n第二行 ") == "好 的\n第二行" && T.replyText(" ") == nil, "插话的回复：整段留着")

    typealias P = AgentInsertPhrases
    check(["插进去", "插进去吧。", "帮我插入", "就这么回！", "直接插上去"].allSatisfy(P.isInsertCommand) && !["插进去之前改短", "回复他", ""].contains(where: P.isInsertCommand), "「插进去」这类话")
    check(["帮我写封信", "翻译一下", "Draft a reply", "这句润色下"].allSatisfy(P.isWritingRequest) && !["谁写的", "写了什么", "明天天气"].contains(where: P.isWritingRequest), "写作类要求")

    // 插回去的先后：原来的 → 那个应用现在聚焦的 → 没找到
    final class Box { var texts = ["a": "你好", "b": ""]; var gone: Set<String> = []; var keys = 0 }
    let box = Box()
    let flow = AgentInsertFlow<String>(alive: { !box.gone.contains($0) }, focused: { _ in box.gone.contains("b") ? nil : "b" }, read: { box.texts[$0] },
                                       insert: { t, f in box.gone.contains(f) ? (false, "failed:target-gone") : { box.texts[f]! += t; return (true, "ax") }() },
                                       write: { t, f in box.texts[f] = t; return true }, undoKey: { _ in box.keys += 1; return true }, appName: { $0.uppercased() })
    if case .inserted(let f, let app, let elsewhere, let before) = flow.run("！", origin: "a") {
        check(f == "a" && app == "A" && !elsewhere && before == "你好" && box.texts["a"] == "你好！", "原来的输入框还在：插在那儿")
        check(flow.undo("！", field: f, before: before) && box.texts["a"] == "你好" && box.keys == 0, "撤销：整段写回")
        box.texts["a"] = "你好！又打了字"
        check(flow.undo("！", field: f, before: before) && box.keys == 1, "后来又打了字：不整段写回，发 ⌘Z")
    } else { check(false, "没插进去") }
    box.gone = ["a"]
    if case .inserted(let f, _, let elsewhere, _) = flow.run("字", origin: "a") { check(f == "b" && elsewhere, "原来的不在了：插到现在聚焦的") } else { check(false, "没插到聚焦的那个") }
    box.gone = ["a", "b"]
    if case .notFound = flow.run("字", origin: "a") { check(true, "都不在了：没找到") } else { check(false, "都不在了：没找到") }
    if case .notFound = flow.run("字", origin: nil) { check(true, "一开始就没有输入框") } else { check(false, "一开始就没有输入框") }

    // 换轮带卡
    func card(_ id: String, _ type: AICardType) -> AICard { AICard(id: id, type: type, title: id) }
    let r = AgentShellRound(question: "上一轮")
    for i in 0..<10 { let id = "m\(i)"; r.order.append(id); r.cards[id] = card(id, .metric); r.states[id] = AICardState() }
    r.order.append("d"); r.cards["d"] = card("d", .choice); r.states["d"] = AICardState()
    r.permIDs = ["perm-1"]; r.cards["perm-1"] = card("perm-1", .confirm); r.states["perm-1"] = AICardState()
    r.states["m0"]?.dropped = "不用了"
    r.railMode = .pile; r.pileTop = "m9"
    let typed = AgentShellRound(question: "你打的字")
    AgentRoundCarry.carry(from: [r], into: typed, all: false)
    check(typed.carried.count == 8 && typed.carried.first == "d" && !typed.carried.contains("m0") && !typed.carried.contains("perm-1"), "你打字开的：最多 8 张，要拍板的在前，撤回的、权限确认不带")
    check(typed.states["d"] === r.states["d"] && typed.railMode == .pile, "状态是同一个，排法跟过来")
    check(AgentRoundCarry.leftBehind([r, typed]).count == 2, "留下的 2 张还找得到")
    let all = AgentShellRound(question: "后台任务有结果了")
    AgentRoundCarry.carry(from: [r], into: all, all: true)
    check(all.carried.count == 10 && all.pileTop == "m9", "不是你打字开的：全部带过去")
}

section("AgentDeckRules：一摞怎么排")
do {
    let confirm: (String) -> Bool = { $0.hasPrefix("q") }
    check(AgentDeckRules.order([], eligible: ["a", "q1", "b", "q2"], isConfirm: confirm) == ["q1", "q2", "a", "b"], "第一次叠：确认类在前，各按到的先后")
    check(AgentDeckRules.order(["a", "b"], eligible: ["a", "b", "c", "q1"], isConfirm: confirm) == ["a", "q1", "b", "c"], "后来的确认类不顶掉最上面那张")
    check(AgentDeckRules.order(["b", "x", "a"], eligible: ["a", "b"], isConfirm: confirm) == ["b", "a"], "不能进的拿掉，翻过的顺序照旧")
    let t = AgentShellTiming()
    check(AgentDeckRules.undoWindow(first: 100, now: 100, timing: t) == (105, 5), "拍一件：5 秒后交")
    check(AgentDeckRules.undoWindow(first: 100, now: 104, timing: t) == (109, 5) && AgentDeckRules.undoWindow(first: 100, now: 112, timing: t) == (115, 3), "又拍一件重新计时，从第一件算最多 15 秒")
    check(AgentDeckRules.undoWindow(first: 100, now: 120, timing: t).window == 0.05, "早就过了：马上交")
}

section("AgentCapsuleRules：输入胶囊写什么")
do {
    typealias C = AgentCapsuleRules
    var f = AgentCapsuleFacts()
    check(C.mode(f) == .mic && C.placeholder(f) == "接着问，或按住说话" && C.chips(f).isEmpty, "什么都没有：话筒")
    f.pendingReplacement = true
    check(C.placeholder(f) == "原会话未接回，发送时将附上原记录", "会话没接回")
    f.waitingPermission = true
    check(C.placeholder(f) == "或者直接说你想怎么做", "等你确认")
    f.running = true
    check(C.mode(f) == .stop && C.placeholder(f) == "插话：按住说，或轻点输入", "在跑：■")
    f.carrying = true
    check(C.mode(f) == .send && C.placeholder(f) == "说说要拿它做什么（直接发也行）", "带着东西：能直接发")
    f.noted = ["行程"]
    check(C.placeholder(f) == "补一句一起发，或直接发送" && C.chips(f).map(\.text) == ["标注「行程」"], "标注了一张：写标题")
    f.noted = ["行程", "账单"]
    check(C.chips(f).map(\.text) == ["标注 2 张：行程、账单"] && C.chips(f)[0].tip == "标注 2 张：行程、账单", "标注了两张")
    f.picking = true
    check(C.placeholder(f) == "点一下要带上的地方，Esc 取消", "正在指一处")
    f.editing = 1; f.rounds = 3
    check(C.placeholder(f) == "修改后发送…" && C.chips(f).map(\.text) == ["修改第 2 句"], "改之前那句：只有这一个标签")
    f.rounds = 2; f.revoicing = true
    check(C.placeholder(f) == "说完再点一下发送" && C.chips(f).map(\.text) == ["重说这句"] && C.chips(f)[0].closeLabel == "取消重说", "重说")
    f.listening = true
    check(C.mode(f) == .rec && C.placeholder(f) == "正在听…", "在听")
    f.holdRevoice = true
    check(C.placeholder(f) == "松开发送，滑开取消", "按住重说")
    check([C.defaultText(count: 1, files: true), C.defaultText(count: 1, files: false), C.defaultText(count: 2, files: true), C.defaultText(count: 3, files: false)]
        == ["看一下这个", "看一下这里", "看一下这几个附件", "看一下这几样"], "只带了东西：替你说一句")
}

section("AgentShelfStatusRules：胶囊下面那行字")
do {
    func at(_ f: AgentShelfStatusFacts) -> String { let s = AgentShelfStatusRules.status(f); return "\(s.line)|\(s.ind)|\(s.tone)" }
    var f = AgentShelfStatusFacts()
    check(at(f) == "已完成|✓|green", "看过了：绿的")
    f.unseen = true
    check(at(f) == "已完成|✓|blue", "还有没看过的卡：蓝的")
    f.seen = false
    check(at(f) == "完成了 · 点开看|●|amber", "做完了还没看")
    f.failedRound = true
    check(at(f) == "出错了 · 点开看|!|amber", "出错了")
    f.busyCards = true
    check(at(f) == "后台在处理 1 件|…|plain", "卡上点的在办")
    f.queued = 2
    check(at(f) == "马上交出去 2 件|…|plain", "一摞里待发的")
    f.undecided = 3; f.inBackground = 1
    check(at(f) == "还有 3 件要你拍板 · 后台在做 1 件|3|plain", "点开看过的板：不再琥珀")
    f.newUndecided = 1
    check(at(f) == "还有 3 件要你拍板 · 后台在做 1 件|3|amber", "有新的板")
    f.failed = 1; f.newFailed = 1
    check(at(f) == "1 件没成功 · 点开看|!|amber", "没成功的排在前面")
    f.background = "后台还在跑 1 件：上传"
    check(at(f) == "后台还在跑 1 件：上传 · 跑完会接着做|…|plain", "后台还在跑")
    f.stopped = true
    check(at(f) == "已停止||plain", "停下了")
    f.running = true
    check(at(f) == "正在思考…||plain", "在跑，还没有步骤")
    f.step = "查天气…"; f.plan = (3, 1)
    check(at(f) == "查天气…|1/3|plain", "在跑：这一步、计划做到哪")
    f.permission = "执行命令"
    check(at(f) == "等你确认：执行命令|!|amber", "等你确认")
    f.trialRunning = true
    check(at(f) == "执行命令|…|plain", "试跑中的那张")
    f.handingOff = "发送中…"
    check(at(f) == "发送中…|…|plain", "卡上点的交回 Agent 在办")
}

section("没用工具的一轮做完：过程块还在就写着标题")
do {
    let d = Desk()
    d.say("叫「周三见」。")
    d.shell.interject("短一点", steering: true)
    check(d.shell.processLook.title == "正在思考…", "在跑：照旧（\(d.shell.processLook.title)）")
    d.shell.setMessage("好，那就叫「三见」。")
    d.end()
    check(d.shell.processContent.showsProcess && !d.shell.processLook.headless && d.shell.processLook.title == "直接回答" && !d.shell.processLook.spinning,
          "插过话：过程块还在，标题写着字（「\(d.shell.processLook.title)」）")
    let plain = Desk()
    plain.round("叫「周三见」。")
    check(!plain.shell.processContent.showsProcess && plain.shell.processLook.title.isEmpty, "没插话：照旧不要过程块")
    let tool = Desk()
    tool.say("我查一下。")
    tool.shell.interject("短一点", steering: true)
    _ = tool.shell.upsertTool(id: "t", title: "查天气", kind: .search, status: "completed", detail: nil, images: [])
    tool.end()
    check(tool.shell.processLook.title == "用了 1 个工具", "用过工具又插过话：照旧写用了几个（\(tool.shell.processLook.title)）")
}

section("没看过就撤回：告诉 Agent「用户没看过」，卡片夹里那张照样留着")
do {
    let d = Desk()
    d.say(tap("[\(timeCard),\(roomCard)]"))
    d.st("room").markSeen()
    d.say(tap(#"[{"op":"drop","id":"time","why":"改线上了"},{"op":"drop","id":"room","why":"不订了"}]"#))
    d.end()
    func told(_ id: String) -> String { AICardLedger.describe(d.shell.current.cards[id]!, d.st(id)) }
    check(d.st("time").dropped == "改线上了" && !d.st("time").removed, "没看过的也不凭空拿掉")
    check(told("time") == "撤回了（用户没看过）" && told("room") == "撤回了", "没看过的说一声，看过的不说（\(told("time"))、\(told("room"))）")
    let back = AICardState()
    AICardStateRecord(d.st("time")).apply(to: back)
    check(back.droppedUnseen && back.dropped == "改线上了", "重新打开对话：还记得没看过")
    d.round(tap(timeCard))
    check(d.st("time").dropped == nil && !d.st("time").droppedUnseen, "又报上来：当新到的，不再算撤回")
}

section("在日报这类页面上点按钮、对话还在接回：不算等你确认")
do {
    /// 没有开着的卡：按记录重开一张（收着、还没接上），接上的回调留着不调
    final class Host: RecordDriverHost {
        let desk = Desk(connected: false)
        var then: ((AgentCardShell) -> Void)?
        func lookup(_ record: UUID) -> RecordLookup {
            RecordLookup(exists: true, keepHistory: true, backendReady: true,
                         turns: [.init(user: true, text: "约个时间"), .init(user: false, text: tap("[\(timeCard),\(roomCard)]"))])
        }
        func reopenOnShelf(_ record: UUID, hidden: Bool, draft: RecordDraft?, then: @escaping (AgentCardShell) -> Void) -> AgentCardShell? {
            desk.round(tap("[\(timeCard),\(roomCard)]"))
            desk.shell.conversationKey = record.uuidString
            self.then = then
            return desk.shell
        }
        func sendRecordText(_ text: String, to record: UUID, on shell: AgentCardShell) -> Bool { true }
        func recordSteers(_ record: UUID, on shell: AgentCardShell) -> Bool { false }
        func sendRecordEvent(_ event: RecordEvent, to record: UUID, on shell: AgentCardShell, interject: Bool) -> Bool { true }
        func reveal(_ record: UUID) {}
    }
    let host = Host(), driver = RecordDriver(host: host), id = UUID()
    let c = Desk.card(timeCard)
    let r = driver.send(.action(AICardAgentRequest(conversation: id.uuidString, card: c, key: "o0:0", action: c.action(for: "o0:0")!)), to: id, from: nil)
    check(r == .accepted && host.then != nil && host.desk.sent.isEmpty, "接了，会话还没接上、什么都没发（\(r)）")
    check(host.desk.shell.undecidedCount == 2 && !RecordDriver.activity(host.desk.shell).needsUser, "两张都还没拍板，但你就在页面上看着：不写「等你确认」")
    let quiet = Host(), auto = RecordDriver(host: quiet)
    check(auto.event(RecordEvent(question: "自动任务有新情况：盯着评审区", prompt: "看一下", interject: false), to: id) == .reopened, "自动任务重开的")
    check(RecordDriver.activity(quiet.desk.shell).needsUser, "你没在看：照旧催你拍板")
}

section("AgentColumnRules：多宽、多高、点在哪条边上")
do {
    typealias C = AgentColumnRules
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    check(C.heightLimit(cap: nil, visible: screen) == 684 && C.heightLimit(cap: 100, visible: screen) == 220 && C.heightLimit(cap: 5000, visible: screen) == 884, "高度上限：没拖过 76%，拖过的不小于 220、不出屏幕")
    check(C.height(50, room: 800) == 220 && C.height(500.4, room: 800) == 500 && C.height(900, room: 800) == 800 && C.height(900, room: 100) == 220, "拖底边")
    check(C.width(100, room: 1000, from: 360) == 320 && C.width(900, room: 1000, from: 360) == 760 && C.width(500, room: 400, from: 360) == 400, "拖左右边：320–760，不挤出屏幕")
    check(C.width(600, room: 400, from: 500) == 500 && C.width(480, room: 400, from: 500) == 480, "已经比能放的宽：不再变宽，也不一碰就变窄")
    let col = CGRect(x: 100, y: 100, width: 360, height: 400)
    func at(_ x: CGFloat, _ y: CGFloat, _ docked: Bool = false) -> C.Edge? { C.edge(at: CGPoint(x: x, y: y), column: col, docked: docked) }
    check(at(95, 300) == .left && at(465, 300) == .right && at(280, 505) == .bottom && at(280, 300) == nil, "左、右、底边")
    check(at(95, 120) == nil && at(105, 505) == nil && at(105, 498) == .left, "问题那一行不算；底边两头让开圆角")
    check(at(465, 300, true) == nil && at(95, 300, true) == .left, "右上角展开着的只有左边能拖")
}

print(failed == 0 ? "全部通过：\(passed) 项" : "失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
