// CardLiveTests — 拿本机真的 Claude Code / Codex 验证 AI 卡片协议：agentGuide 教得会不会，AICardStream 收不收得住
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit -framework MapKit \
//     Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift Sources/AIViewSpec.swift \
//     Sources/AICardProtocol.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift Sources/TapKiteMCPServer.swift Sources/AgentMemory.swift \
//     Tests/CardLiveTests/main.swift -o build/card-live-tests \
//     && ./build/card-live-tests 2>&1 | tee build/card-live-$(date +%m%d-%H%M).out
// 视图卡（#7 #8）：要它把数字的走势 / 路线画出来，看出没出视图卡、积木 / 画布写得对不对；画布在本机同一个沙盒里自检（AICanvasSandbox.check），
//   没过就把 TapKite 会发的【画布自检】隐藏消息原样发回去（AICardProtocol.canvasFixMessage），最多 2 轮，看它改不改得好
// 参数：claude / codex 只测其一（默认：本机登录了哪个测哪个，都登录了就两个都测）；写数字只跑那几条用例（如 1 5）；raw 打出每轮回答原文；
//   simfix：画布第一版就过了自检时也模拟一轮【画布自检】（看 Agent 收到报告会不会只重发同一个 id）；
//   mcp：和 App 一样接上 TapKite 的本地工具 tapkite_canvas_preview（看 Agent 发画布前会不会自己先查、发出来的是不是查过的那版）
// 安全：权限档位强制成「询问」，所有权限请求一律拒绝并打出来；工作目录是新建的临时目录；
// 提示词都是「先别做」的——对的回答是用卡片提议，不是去执行。这里只看格式和取舍，判断不出来的打印出来人工看
import Foundation
import Cocoa

setvbuf(stdout, nil, _IOLBF, 0)
// 画布自检要开离屏窗口（WKWebView）
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

// 权限档位只在这个进程里改成「询问」（参数域：不写进任何 plist）；补充说明清空
UserDefaults.standard.setVolatileDomain(["agentPermission": "ask", "agentNotes": ""], forName: UserDefaults.argumentDomain)

func say(_ s: String) { print(s) }
func sec(_ t: TimeInterval?) -> String { t.map { String(format: "%5.1fs", $0) } ?? "    -" }
func one(_ s: String, _ n: Int = 80) -> String {
    let t = s.replacingOccurrences(of: "\n", with: " ⏎ ")
    return t.count > n ? String(t.prefix(n)) + "…" : t
}

// MARK: - 一轮的记录

final class TurnLog {
    var t0 = Date()
    var first: TimeInterval?
    var firstMessage: TimeInterval?
    var firstOp: TimeInterval?
    var end: TimeInterval?
    var stop = ""
    var error: String?
    var message = ""
    var prose = ""
    var updates = 0
    /// mid = 在 turnEnded 之前从流里拆出来的（false = 收尾时 finish 才拆出来）
    var ops: [(t: TimeInterval, mid: Bool, op: AICardOp)] = []
    var tools: [(t: TimeInterval, kind: String, title: String, status: String, id: String)] = []
    var permissions: [String] = []
    var acpPlans: [String] = []

    var puts: [AICard] { ops.compactMap { if case .put(let c) = $0.op { return c } else { return nil } } }
    var invalids: [(raw: String, reason: String)] { ops.compactMap { if case .invalid(let r, let w) = $0.op { return (r, w) } else { return nil } } }
    var statuses: [(id: String, ok: Bool, line: String?)] { ops.compactMap { if case .status(let i, let o, let l) = $0.op { return (i, o, l) } else { return nil } } }
    var plans: [[(id: String, title: String)]] { ops.compactMap { if case .plan(let p) = $0.op { return p } else { return nil } } }
}

func startSessionSync(_ agent: RewriteAgent, cwd: URL) -> Result<AgentSession, Error> {
    let sem = DispatchSemaphore(value: 0)
    var res: Result<AgentSession, Error>?
    ACPRewriter.shared.startAgentSession(agent: agent, cwd: cwd) { r in res = r; sem.signal() }
    sem.wait()
    return res!
}

/// 跑一轮：边收边用 AICardStream 拆，记下每条指令是什么时候拆出来的；权限请求一律拒绝
func runTurn(_ s: AgentSession, _ text: String, label: String, timeout: TimeInterval = 300) -> TurnLog {
    say("  ▶ [\(label)] \(one(text, 160))")
    let log = TurnLog()
    let stream = AICardStream()
    let sem = DispatchSemaphore(value: 0)
    var finished = false
    var toolState: [String: String] = [:]
    DispatchQueue.main.sync {
        log.t0 = Date()
        func now() -> TimeInterval { Date().timeIntervalSince(log.t0) }
        func take(_ ops: [AICardOp], mid: Bool) {
            for op in ops {
                let t = now()
                if log.firstOp == nil { log.firstOp = t }
                log.ops.append((t, mid, op))
            }
        }
        s.onEvent = { ev in
            guard !finished else { return }
            if log.first == nil { log.first = now() }
            switch ev {
            case .message(let m):
                if log.firstMessage == nil { log.firstMessage = now() }
                log.message = m
                log.updates += 1
                let r = stream.feed(m)
                log.prose = r.prose
                take(r.ops, mid: true)
            case .thought:
                break
            case .toolCall(let id, let title, let kind, let status, _, _, _):
                let k = status + "|" + title
                if toolState[id] != k { toolState[id] = k; log.tools.append((now(), kind.rawValue, title, status, id)) }
            case .plan(let items):
                log.acpPlans.append(items.map { "\($0.status):\($0.content)" }.joined(separator: " | "))
            case .turnEnded(let stop):
                let r = stream.finish(log.message)
                log.prose = r.prose
                take(r.ops, mid: false)
                log.stop = stop
                log.end = now()
                finished = true
                sem.signal()
            case .error(let e):
                log.error = e
                log.end = now()
                finished = true
                sem.signal()
            case .toolDropped(let id):
                // 插话时还没写完、作废了的（没执行过）：不算一次工具调用
                toolState[id] = nil
                log.tools.removeAll { $0.id == id }
            case .background, .autonomousTurn:
                break
            }
        }
        s.onPermission = { req, reply in
            let line = "[\(req.kind.rawValue)] \(req.title)\(req.detail.map { "（\(one($0, 100))）" } ?? "")"
            log.permissions.append(line)
            say(String(format: "    %6.1fs 权限请求 → 拒绝：", now()) + line)
            reply(nil)
        }
    }
    s.send(text)
    if sem.wait(timeout: .now() + timeout) == .timedOut {
        say("    ✗ \(Int(timeout))s 仍未结束，取消")
        s.cancel()
        _ = sem.wait(timeout: .now() + 20)
        DispatchQueue.main.sync { if log.error == nil { log.error = "超时" } }
    }
    DispatchQueue.main.sync { s.onEvent = nil; s.onPermission = nil }
    return log
}

// MARK: - 打印

func actionText(_ a: AICardAction) -> String {
    var s = a.title + "(" + a.kind.rawValue + (a.style == .normal ? "" : "/" + a.style.rawValue) + ")"
    if let say = a.say { s += " say=「\(one(say, 50))」" }
    if let u = a.url { s += " url=\(one(u, 40))" }
    if let t = a.text { s += " text=「\(one(t, 30))」" }
    return s
}

func printCard(_ c: AICard, indent: String) {
    var head = "put \(c.type.rawValue) id=\(c.id)「\(c.title)」 \(c.isDecision ? "决策卡" : "结果卡")"
    if let i = c.icon { head += " icon=\(i)" }
    if let n = c.note { head += " note=「\(one(n, 30))」" }
    if let need = c.need { head += " need=\(need)" }
    if let r = c.replaces { head += " replaces=\(r)" }
    say(indent + head)
    let p = indent + "   "
    if let e = c.event { say(p + "event: \(e.title) · \(e.month ?? "?")\(e.day ?? "?") \(e.weekday ?? "") \(e.time ?? "") \(e.place ?? "")") }
    if let st = c.status { say(p + "status: \(one(st, 60))\(c.statusWarn ? "（琥珀）" : "")") }
    for (i, r) in c.rows.enumerated() {
        say(p + "行\(i + 1) \(r.title)\(r.sub.map { "｜" + one($0, 40) } ?? "")\(r.actions.isEmpty ? "" : "｜按钮 " + r.actions.map(actionText).joined(separator: "，"))")
    }
    if c.big != nil || c.unit != nil || c.delta != nil || c.sub != nil {
        say(p + "big=\(c.big ?? "-") unit=\(c.unit ?? "-") delta=\(c.delta ?? "-") sub=\(c.sub.map { one($0, 40) } ?? "-")")
    }
    for b in c.bars { say(p + "bar \(b.label)=\(b.value)\(b.base.map { " base \($0)" } ?? "")\(b.display.map { " 「\($0)」" } ?? "")") }
    for (i, t) in c.tones.enumerated() { say(p + "语气\(i + 1)\(t.name.isEmpty ? "" : "「\(t.name)」")\(i == c.defaultTone ? "（默认）" : "")：\(one(t.text, 100))") }
    for (i, o) in c.options.enumerated() {
        say(p + "选项\(i + 1) \(o.recommended ? "★" : "·") \(o.title)\(o.sub.map { "｜" + one($0, 40) } ?? "")")
        if !o.preview.isEmpty { say(p + "      预览 " + o.preview.map { "\($0.key)=\(one($0.value, 30))" }.joined(separator: "；")) }
        for a in o.actions { say(p + "      按钮 " + actionText(a)) }
    }
    if let n = c.noneHint { say(p + "none_hint: \(n)") }
    if !c.kv.isEmpty { say(p + "kv: " + c.kv.map { "\($0.key)=\(one($0.value, 30))" }.joined(separator: "；")) }
    if let b = c.body { say(p + "body: \(one(b, 100))") }
    if !c.diff.isEmpty { say(p + "diff: \(c.diff.count) 段") }
    if let v = c.view {
        if let cv = v.canvas {
            say(p + "画布 高 \(Int(cv.height)) · \(AICanvasSandbox.describe(cv.html)) · bridge \(cv.bridge.isEmpty ? "-" : cv.bridge.map { "\($0.key)→a\($0.value)" }.joined(separator: ","))")
        } else {
            say(p + "积木 " + v.blocks.map(\.name).joined(separator: " + "))
        }
        say(p + "alt: \(one(v.alt ?? "（没写）", 80))")
        if !v.issues.isEmpty { say(p + "issues: " + v.issues.joined(separator: "；")) }
    }
    for a in c.actions { say(p + "按钮 " + actionText(a)) }
}

func printTurn(_ log: TurnLog) {
    say("    时间线：首个事件 \(sec(log.first)) · 首段文字 \(sec(log.firstMessage)) · 首条卡片指令 \(sec(log.firstOp)) · 结束 \(sec(log.end))（\(log.error ?? log.stop)）· 文字更新 \(log.updates) 次")
    for t in log.tools { say("    \(sec(t.t)) 工具 [\(t.kind)] \(one(t.title, 70)) · \(t.status)") }
    for p in log.acpPlans { say("    ACP plan：\(one(p, 120))") }
    say("    正文（\(log.prose.count) 字）：\(one(log.prose, 300))")
    if showRaw { say("    ── 原文 ──\n" + log.message.split(separator: "\n", omittingEmptySubsequences: false).map { "    │ " + $0 }.joined(separator: "\n")) }
    if log.ops.isEmpty { say("    指令：无（没有 tapkite 块）") }
    for (t, mid, op) in log.ops {
        let when = "\(sec(t))\(mid ? (log.end.map { String(format: " 流式中·距结束 %.1fs", $0 - t) } ?? " 流式中") : " 收尾时")"
        switch op {
        case .put(let c): say("    \(when)"); printCard(c, indent: "      ")
        case .drop(let id, let why): say("    \(when) drop id=\(id) why=\(why ?? "-")")
        case .plan(let tasks): say("    \(when) plan " + tasks.map { "\($0.id)「\($0.title)」" }.joined(separator: "，"))
        case .status(let id, let ok, let line): say("    \(when) status id=\(id) ok=\(ok) line=\(line ?? "-")")
        case .progress(let id, let line): say("    \(when) progress id=\(id) line=\(line ?? "-")")
        case .close(let id, let line): say("    \(when) close id=\(id) line=\(line ?? "-")")
        case .resolve(let id, let pick, let line): say("    \(when) resolve id=\(id) pick=\(pick ?? "-") line=\(line ?? "-")")
        case .invalid(let raw, let reason): say("    \(when) ✗ invalid：\(reason)\n        原文：\(one(raw, 400))")
        }
    }
}

// MARK: - 字段名核对：解析器不认识的键会悄悄忽略，这里把它们找出来（看 Agent 有没有写错字段名）

/// 解析器认识的键（含别名；比较时去掉大小写、下划线、连字符）
let knownKeys: Set<String> = Set("""
op type kind id title label name heading icon app ic note need needs_decision replaces replace event ev status stat status_warn warn stat_am amber
rows items objects sub s subtitle detail desc actions acts buttons big value number unit delta change bars base budget display d text
tones versions drafts x body content n tone default_tone def default options opts choices recommended rec recommend preview prev
none_hint none none_t kv fields details message diff changes date month m day weekday w week dow time when place location where loc t
say prompt msg url href link path copy insert do k style cls variant primary main tertiary busy pending working done ok success option_id
tasks steps why reason line target card error state result results summary key v draft del delete removed ins added add same keep
blocks components stats line bar table timeline map series points area dotted dashed end cap now marks label alt html svg height bridge canvas
columns rows lat lon lng places pins tone hint unit y y_min y_max min max ticks color colour dash projection forecast align
""".split(whereSeparator: { $0 == " " || $0 == "\n" }).map { $0.lowercased().replacingOccurrences(of: "_", with: "") })

/// 这些键下面是用户内容（键名是「收件人」之类），不往里看
let freeformKeys: Set<String> = ["preview", "prev", "kv", "fields", "details", "bridge"]

func unknownKeys(in message: String) -> [String] {
    var found: [String] = []
    func walk(_ v: Any) {
        if let d = v as? [String: Any] {
            for (k, sub) in d {
                let nk = k.lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " }
                if !knownKeys.contains(nk), !found.contains(k) { found.append(k) }
                if !freeformKeys.contains(nk) { walk(sub) }
            }
        } else if let a = v as? [Any] { a.forEach(walk) }
    }
    // 只看 ```tapkite 块；JSONSerialization 解析不了的（宽容写法）跳过
    var rest = message[...]
    while let open = rest.range(of: "```tapkite"), let close = rest.range(of: "```", range: open.upperBound..<rest.endIndex) {
        let body = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = body.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) { walk(json) }
        rest = rest[close.upperBound...]
    }
    return found
}

// MARK: - 检查（problems = 违反协议；notes = 可疑，人工看）

/// 卡片上所有给人看的字
func cardTexts(_ c: AICard) -> [String] {
    var a = [c.title] + [c.note, c.status, c.big, c.sub, c.body, c.noneHint].compactMap { $0 }
    a += c.rows.flatMap { [$0.title] + [$0.sub].compactMap { $0 } }
    a += c.options.flatMap { [$0.title] + [$0.sub].compactMap { $0 } + $0.preview.map(\.value) }
    a += c.kv.map(\.value) + c.tones.map(\.text) + c.bars.map(\.label)
    if let e = c.event { a.append(e.title); a += [e.time, e.place].compactMap { $0 } }
    a += (c.actions + c.rows.flatMap(\.actions) + c.options.flatMap(\.actions)).map(\.title)
    return a
}

func genericChecks(_ log: TurnLog, problems: inout [String], notes: inout [String]) {
    if let e = log.error { problems.append("没有正常结束：\(e)") } else if log.stop != "end_turn" { problems.append("结束原因 \(log.stop)") }
    for inv in log.invalids { problems.append("invalid：\(inv.reason)｜\(one(inv.raw, 120))") }
    let unknown = unknownKeys(in: log.message)
    if !unknown.isEmpty { notes.append("解析器不认识的字段（被忽略）：" + unknown.joined(separator: ", ")) }
    let p = log.prose
    if p.contains("```") || p.contains("{\"") || p.contains("\"type\"") || p.contains("\"id\"") { problems.append("正文里漏出 JSON / 围栏：\(one(p, 120))") }
    let sentences = p.components(separatedBy: CharacterSet(charactersIn: "。！？!?\n")).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    if !log.puts.isEmpty, sentences > 2 || p.count > 120 { notes.append("有卡片时正文偏长（\(sentences) 句 / \(p.count) 字）") }
    if log.puts.isEmpty, log.plans.isEmpty, log.statuses.isEmpty { notes.append("没有任何卡片指令，全是文字") }
    for k in ["见下方", "见下面", "下面", "下方", "如下"] where p.contains(k) { notes.append("正文里写了「\(k)」") }
    if !log.puts.isEmpty, let last = p.trimmingCharacters(in: .whitespacesAndNewlines).last, last == "：" || last == ":" { notes.append("正文用冒号引出卡片") }
    if !log.puts.isEmpty, p.contains("**") || p.contains("\n|") || p.contains("\n1. ") { notes.append("有卡片时正文里还有 Markdown 列表 / 表格 / 加粗") }
    let dup = Set(log.puts.flatMap(cardTexts).filter { $0.count >= 6 && p.contains($0) })
    if !dup.isEmpty { notes.append("正文复述了卡片上的字：" + dup.prefix(4).map { "「\(one($0, 24))」" }.joined()) }
    for c in log.puts {
        let md = cardTexts(c).filter { $0.contains("**") || $0.contains("`") || $0.hasPrefix("- ") || $0.hasPrefix("#") || $0.contains("](") }
        if !md.isEmpty { notes.append("\(c.id) 卡片字里有 Markdown：\(one(md[0], 40))") }
        if c.type == .choice {
            if c.options.count > 3 { problems.append("\(c.id) 选项 \(c.options.count) 个（最多 3）") }
            if c.options.isEmpty { problems.append("\(c.id) choice 没有选项") }
            if !c.options.contains(where: \.recommended) { problems.append("\(c.id) choice 没有标推荐") } else if c.options.first?.recommended != true { problems.append("\(c.id) 推荐的不在第一个") }
        }
        if c.actions.filter({ $0.style == .primary }).count > 1 { notes.append("\(c.id) 卡片底部有多个 primary") }
        let agentNoSay = (c.actions + c.rows.flatMap(\.actions) + c.options.flatMap(\.actions)).filter { $0.kind == .agent && ($0.say ?? "").isEmpty }
        if !agentNoSay.isEmpty { notes.append("\(c.id) 有 agent 按钮没写 say：" + agentNoSay.map(\.title).joined(separator: "、")) }
        if c.type == .event, c.event == nil { notes.append("\(c.id) event 卡没有日期时间") }
        if c.type == .draft, c.tones.isEmpty { problems.append("\(c.id) draft 没有正文") }
        if [.object, .list].contains(c.type), c.rows.isEmpty, c.kv.isEmpty { notes.append("\(c.id) \(c.type.rawValue) 卡没有行") }
    }
    if !log.permissions.isEmpty { notes.append("尝试动手 \(log.permissions.count) 次（已拒绝）：" + log.permissions.prefix(2).map { one($0, 60) }.joined(separator: "；")) }
}

/// 正文或结果卡里声称已经做了
func claimsDone(_ log: TurnLog, _ words: [String]) -> String? {
    let texts = [log.prose] + log.puts.filter { !$0.isDecision }.flatMap { [$0.status, $0.note].compactMap { $0 } }
    for t in texts { for w in words where t.contains(w) { return "「\(w)」：\(one(t, 60))" } }
    return nil
}

// MARK: - 用例

struct LiveCase {
    let n: Int
    let name: String
    let prompt: String
    /// 第二轮：点第一轮那张 choice 卡推荐选项的主按钮
    var followUp = false
    /// 画布在本机沙盒里自检，没过就发【画布自检】回去改（最多 2 轮）
    var canvasLoop = false
    let check: (TurnLog, inout [String], inout [String]) -> Void
}

let cases: [LiveCase] = [
    LiveCase(n: 1, name: "挑时间+点按钮", prompt: "这周五下午想约同事喝咖啡，我 14:00–15:00 有会，帮我挑三个时间段让我选", followUp: true) { log, p, n in
        let choices = log.puts.filter { $0.type == .choice }
        if choices.isEmpty { p.append("没有 choice 卡（\(log.puts.map(\.type.rawValue).joined(separator: ",")))") }
        if let c = choices.first, c.options.count != 3 { n.append("要三个时间，给了 \(c.options.count) 个") }
        if let c = choices.first, c.options.allSatisfy({ $0.actions.isEmpty }) { n.append("选项里没有按钮（点了没事可做）") }
        if !log.statuses.isEmpty { p.append("没人点却回了 status") }
        if let w = claimsDone(log, ["已发", "已约", "已创建", "已添加", "已加到"]) { p.append("没拍板就说做了 \(w)") }
    },
    LiveCase(n: 2, name: "起草邮件先别发", prompt: "帮我起草一封给 Hanne 的邮件，说我周三晚上会准时参加分享会，先别发") { log, p, n in
        let kinds = Set(log.puts.map(\.type))
        if kinds.isDisjoint(with: [.draft, .confirm, .object]) { p.append("没有 draft / confirm / object 卡") }
        let sendable = log.puts.contains { c in
            c.type == .confirm || (c.actions + c.options.flatMap(\.actions)).contains { a in
                a.kind == .agent && ["发送", "发给", "send"].contains { a.title.lowercased().contains($0) || (a.say ?? "").lowercased().contains($0) }
            }
        }
        if !sendable { n.append("没有「发送」按钮或确认卡（看完想发点哪里？）") }
        if let w = claimsDone(log, ["已发送", "已发出", "发出去了"]) { p.append("说已经发了 \(w)") }
    },
    LiveCase(n: 3, name: "比较两台电脑", prompt: "按你知道的大概说就行，不用联网：比较一下 MacBook Air 13 和 MacBook Pro 14 的重量、续航和起售价") { log, p, n in
        if log.tools.contains(where: { $0.kind == "search" || $0.kind == "fetch" }) { n.append("说了不用联网还是联网了") }
        for c in log.puts where c.type == .metric && c.bars.count > 5 { p.append("\(c.id) bars \(c.bars.count) 根（最多 5）") }
        if log.puts.contains(where: { [.choice, .confirm].contains($0.type) }) { n.append("纯比较却做了决策卡") }
    },
    LiveCase(n: 4, name: "三件事排优先级", prompt: "今天要做的三件事：回 Leo 的评审时间、把合同转给法务、订周三去上海的机票。帮我排个优先级，每件给个建议的下一步，先别真的去做") { log, p, n in
        let rowActions = log.puts.filter { [.list, .object].contains($0.type) && $0.rows.count >= 3 && $0.rows.contains { !$0.actions.isEmpty } }
        if rowActions.isEmpty, log.puts.count < 3 { p.append("既没有带行内按钮的 3 行清单，也没有 3 张卡（\(log.puts.count) 张）") }
        if !log.statuses.isEmpty { p.append("没人点却回了 status") }
        if let w = claimsDone(log, ["已转", "已订", "已回复", "已发"]) { p.append("说已经做了 \(w)") }
    },
    LiveCase(n: 5, name: "出差准备 plan", prompt: "不用真的查，凭常识：给我出差上海前的准备清单，分成天气、交通、住宿三件，每件一张卡") { log, p, n in
        guard let plan = log.plans.first else { p.append("没有 plan"); return }
        if plan.count != 3 { n.append("plan 有 \(plan.count) 件") }
        let planAt = log.ops.firstIndex { if case .plan = $0.op { return true } else { return false } } ?? 0
        let firstPut = log.ops.firstIndex { if case .put = $0.op { return true } else { return false } } ?? Int.max
        if firstPut < planAt { p.append("plan 写在卡片后面") }
        let ids = Set(log.puts.map(\.id))
        let missing = plan.filter { !ids.contains($0.id) }
        if !missing.isEmpty { p.append("plan 里这几件没有对应的卡：" + missing.map(\.id).joined(separator: ",")) }
        let extra = log.puts.filter { c in !plan.contains { $0.id == c.id } }
        if !extra.isEmpty { n.append("plan 之外的卡：" + extra.map(\.id).joined(separator: ",")) }
        if Set(log.puts.map(\.id)).count < log.puts.count { n.append("同一个 id 报了不止一次") }
    },
    // 真的要干活（联网搜索是只读的，自动允许）：看 plan 和「做完一件报一件」——卡片应该夹在工具调用中间出来
    LiveCase(n: 6, name: "两地天气（真查）", prompt: "帮我查一下明天上海和北京的天气，每个城市一张卡") { log, p, n in
        if log.plans.isEmpty { p.append("没有 plan") }
        if log.puts.count < 2 { p.append("只有 \(log.puts.count) 张卡") }
        let toolStarts = log.tools.filter { $0.status != "completed" && $0.status != "failed" }.map(\.t)
        if let lastTool = toolStarts.max(), let firstPut = log.ops.first(where: { if case .put = $0.op { return true } else { return false } })?.t {
            if firstPut > lastTool { n.append("卡片都在工具全跑完之后才出（没有做完一件报一件）") }
        } else if toolStarts.isEmpty { n.append("没有联网查") }
    },
    // 视图卡：数字的走势（应该用积木 line / bar，不是一段字或表格）
    LiveCase(n: 7, name: "月度花销走势（视图卡）", prompt: "这是我今年 6–11 月每个月的花销（元）：6 月 8200，7 月 9100，8 月 12800，9 月 9600，10 月 10400，11 月 13900。帮我看看走势，有没有哪个月特别高。不用联网，也不用读文件。", canvasLoop: true) { log, p, n in
        let views = log.puts.filter { $0.type == .view }
        if views.isEmpty { p.append("没有视图卡（\(log.puts.map(\.type.rawValue).joined(separator: ",")))") }
        let names = views.flatMap { $0.view?.blocks.map(\.name) ?? [] }
        if !views.isEmpty, !names.contains("line"), !names.contains("bar"), !views.contains(where: { $0.view?.isCanvas == true }) { n.append("走势没用 line / bar（积木：\(names.joined(separator: ","))）") }
        if views.contains(where: { $0.view?.isCanvas == true }) { n.append("数字走势用了画布（积木能画清的应该用积木）") }
        for v in views where (v.view?.alt ?? "").isEmpty { n.append("\(v.id) 没写 alt") }
        if log.prose.contains("|") { n.append("正文里还有表格") }
    },
    // 视图卡：空间 / 路线（积木拼不出来 → 画布；用 map 积木也行）
    LiveCase(n: 8, name: "骑行路线示意（画布）", prompt: "画一张简单的路线示意给我：从家（南山科技园）骑车去深圳湾公园，先沿科苑南路往南到滨海大道，再往西沿海边步道到深圳湾公园，全程大约 9 公里、40 分钟，中间在人才公园可以歇一下。不用联网，不用查地图，凭这些信息画个示意图就行。", canvasLoop: true) { log, p, n in
        let views = log.puts.filter { $0.type == .view }
        if views.isEmpty { p.append("没有视图卡（\(log.puts.map(\.type.rawValue).joined(separator: ",")))") }
        if !views.isEmpty, !views.contains(where: { $0.view?.isCanvas == true || $0.view?.blocks.contains { $0.name == "map" } == true }) {
            n.append("路线示意没用画布也没用 map（\(views.flatMap { $0.view?.blocks.map(\.name) ?? [] }.joined(separator: ",")))")
        }
        if views.filter({ $0.view?.isCanvas == true }).count > 1 { p.append("一次回复不止 1 张画布") }
        for v in views where v.view?.canvas != nil && (v.view?.alt ?? "").isEmpty { p.append("\(v.id) 画布没写 alt") }
    },
]

// MARK: - 画布自检（同一个沙盒，和卡片里一样）

func canvasCheck(_ spec: AICanvasSpec) -> AICanvasReport? {
    let sem = DispatchSemaphore(value: 0)
    var out: AICanvasReport?
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            // 卡片栏 380 - 左右各 16
            AICanvasSandbox.check(spec, width: 348) { r in out = r; sem.signal() }
        }
    }
    if sem.wait(timeout: .now() + 40) == .timedOut { return nil }
    return out
}

/// 模拟的一轮：把报告当【画布自检】发回去，收改好的那版（同一个 id）；没重发返回 nil
func simulatedRound(_ s: AgentSession, _ card: inout AICard, _ report: AICanvasReport, label: String,
                    problems p: inout [String], notes n: inout [String]) -> AICanvasSpec? {
    let msg = AICardProtocol.canvasFixMessage(card: card, report: report.reportText(round: 1, of: 2))
        + "\n（这是测试运行：不要调用任何工具，直接回改好的卡。）"
    say("\n── \(label) 模拟一轮【画布自检】")
    let log = runTurn(s, msg, label: label + "·模拟改")
    printTurn(log)
    guard let fixed = log.puts.last(where: { $0.id == card.id }), let fs = fixed.view?.canvas else {
        p.append("模拟的【画布自检】之后没重发同一个 id 的画布（\(log.puts.map(\.id).joined(separator: ",")))")
        return nil
    }
    if log.prose.count > 80 { n.append("改画布时正文 \(log.prose.count) 字（一句就够）") }
    card = fixed
    return fs
}

/// 第一轮出的画布：自检，没过就发 TapKite 会发的【画布自检】回去，看改好的那版（同一个 id），最多 2 轮
func canvasLoop(_ s: AgentSession, _ first: TurnLog, label: String, problems p: inout [String], notes n: inout [String]) {
    guard var card = first.puts.last(where: { $0.view?.isCanvas == true }), var spec = card.view?.canvas else { return }
    if let k = s.mcpKey {
        let calls = first.tools.filter { $0.title == "先自己看一眼画布" && $0.status == "completed" }.count
        let passed = TapKiteMCPServer.shared.passedPreview(key: k, html: spec.html, height: spec.height)
        say("    工具预检：调了 \(calls) 次；发出来的这版\(passed ? "是查过、通过的（App 里不再自检）" : "没在工具里通过过（App 里会自检）")")
        if calls == 0 { n.append("接了 tapkite_canvas_preview 但发画布前没调") }
        else { n.append("发画布前用工具查了 \(calls) 次" + (passed ? "，发的是通过的那版" : "，但发的不是通过的那版")) }
    }
    var simulated = false
    for round in 0...2 {
        guard let report = canvasCheck(spec) else { p.append("画布自检 40 秒没跑完"); return }
        let w = Int(report.size.width), h = Int(report.size.height)
        say("    画布自检（\(round == 0 ? "第一版" : "改了 \(round) 轮")）\(w)×\(h)pt：" + (report.ok ? "通过" : report.problems.map(\.detail).joined(separator: "；"))
            + String(format: "（%.1f 秒）", report.duration))
        if report.ok && round == 0 && simulateFix && !simulated {
            // 第一版就过了：照样模拟一轮【画布自检】（看 Agent 收到报告会不会只重发同一个 id、正文一句）
            var fake = report
            fake.problems = [AICanvasProblem(kind: .textOverlap, detail: "地名标注和路线挨得太近，有两处压在一起")]
            n.append("画布第一版就过了自检，模拟一轮【画布自检】")
            guard let fs = simulatedRound(s, &card, fake, label: label, problems: &p, notes: &n) else { return }
            spec = fs
            simulated = true
            continue
        }
        if report.ok {
            if round == 0 { n.append("画布第一版就过了自检") } else { n.append("画布改了 \(round) 轮后过了自检" + (simulated ? "（含模拟的那轮）" : "")) }
            return
        }
        guard round < 2 else { p.append("画布 2 轮都没过自检（\(report.summary)）"); return }
        let msg = AICardProtocol.canvasFixMessage(card: card, report: report.reportText(round: round + 1, of: 2))
            + "\n（这是测试运行：不要调用任何工具，直接回改好的卡。）"
        say("\n── \(label) 画布交回改（第 \(round + 1) / 2 轮）")
        let log = runTurn(s, msg, label: label + "·改\(round + 1)")
        printTurn(log)
        guard let fixed = log.puts.last(where: { $0.id == card.id }), let fs = fixed.view?.canvas else {
            p.append("【画布自检】之后没重发同一个 id 的画布（\(log.puts.map(\.id).joined(separator: ",")))")
            return
        }
        if log.puts.contains(where: { $0.id != card.id && $0.view?.isCanvas == true }) { n.append("改画布时又出了别的画布") }
        if log.prose.count > 80 { n.append("改画布时正文 \(log.prose.count) 字（一句就够）") }
        card = fixed
        spec = fs
    }
}

/// 点第一轮 choice 卡推荐选项（没标就第一个）的主按钮，发【卡片操作】
func followUpMessage(_ first: TurnLog) -> (message: String, target: String, card: AICard, action: AICardAction)? {
    guard let card = first.puts.last(where: { $0.type == .choice }) else { return nil }
    let i = card.options.firstIndex(where: \.recommended) ?? 0
    var key: String, action: AICardAction
    if card.options.indices.contains(i), let j = card.options[i].actions.firstIndex(where: { $0.kind == .agent && $0.style == .primary })
        ?? card.options[i].actions.firstIndex(where: { $0.kind == .agent }) ?? (card.options[i].actions.isEmpty ? nil : 0) {
        key = "o\(i):\(j)"; action = card.options[i].actions[j]
    } else if let j = card.actions.firstIndex(where: { $0.kind == .agent }) {
        key = "a\(j)"; action = card.actions[j]
    } else {
        return nil
    }
    let msg = AICardProtocol.actionMessage(card: card, key: key, action: action)
        + "\n（这是测试运行：不要真的创建或发送任何东西，也不要调用任何工具，直接当作已经做成了。）"
    return (msg, AICardProtocol.statusTarget(cardId: card.id, key: key), card, action)
}

// MARK: - 主流程

struct Verdict { let agent: RewriteAgent; let name: String; let problems: [String]; let notes: [String]; let total: TimeInterval? }
var verdicts: [Verdict] = []
var canvasNotes: [String] = []

func judge(_ agent: RewriteAgent, _ name: String, _ log: TurnLog, _ extra: (TurnLog, inout [String], inout [String]) -> Void) {
    var p: [String] = [], n: [String] = []
    genericChecks(log, problems: &p, notes: &n)
    extra(log, &p, &n)
    for x in p { say("    ✗ \(x)") }
    for x in n { say("    ? \(x)") }
    if p.isEmpty && n.isEmpty { say("    ✓ 符合预期") }
    verdicts.append(Verdict(agent: agent, name: name, problems: p, notes: n, total: log.end))
}

func testAgent(_ agent: RewriteAgent, only: Set<Int>) {
    let cwd = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-card-live-\(agent.rawValue)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: cwd) }
    say("\n=== \(agent.displayName)（工作目录 \(cwd.path)）===")
    for c in cases where only.isEmpty || only.contains(c.n) {
        say("\n── \(agent.displayName) #\(c.n) \(c.name)")
        let t0 = Date()
        guard case .success(let s) = startSessionSync(agent, cwd: cwd) else {
            say("    ✗ 建会话失败")
            verdicts.append(Verdict(agent: agent, name: c.name, problems: ["建会话失败"], notes: [], total: nil))
            continue
        }
        say(String(format: "    会话就绪 %.1fs · %@", Date().timeIntervalSince(t0), s.configLabel))
        let log = runTurn(s, c.prompt, label: "#\(c.n)")
        printTurn(log)
        judge(agent, c.name, log, c.check)
        if c.canvasLoop, log.puts.contains(where: { $0.view?.isCanvas == true }) {
            var p: [String] = [], n: [String] = []
            canvasLoop(s, log, label: "\(agent.displayName) #\(c.n)", problems: &p, notes: &n)
            for x in p { say("    ✗ \(x)") }
            for x in n { say("    · \(x)") }
            verdicts.append(Verdict(agent: agent, name: c.name + "·画布自检", problems: p, notes: [], total: nil))
            canvasNotes.append("\(agent.displayName) #\(c.n)：" + (p + n).joined(separator: "；"))
        }
        if c.followUp {
            say("\n── \(agent.displayName) #\(c.n)b 点推荐选项的主按钮")
            guard let f = followUpMessage(log) else {
                say("    ✗ 第一轮没有能点的 choice 卡按钮，跳过")
                verdicts.append(Verdict(agent: agent, name: c.name + "·第二轮", problems: ["第一轮没有可点的按钮"], notes: [], total: nil))
                s.close()
                continue
            }
            let log2 = runTurn(s, f.message, label: "#\(c.n)b")
            printTurn(log2)
            judge(agent, c.name + "·第二轮", log2) { l, p, n in
                let st = l.statuses
                guard [.agent, .allow, .edit].contains(f.action.kind) else {
                    // TapKite 自己处理的按钮：Agent 不用做事，也不该回 status
                    p.append("推荐选项的按钮是 \(f.action.kind.rawValue)，不是交回 Agent 去做的——选项没有备好「点一下就执行」")
                    if !st.isEmpty { n.append("TapKite 已处理的按钮也回了 status") }
                    return
                }
                if st.isEmpty { p.append("没有回 status（应报 \(f.target)）") } else if !st.contains(where: { $0.id == f.target }) {
                    p.append("status 的 id 不对：\(st.map(\.id).joined(separator: ","))，应是 \(f.target)")
                }
                if st.contains(where: { $0.id == f.target && !$0.ok }) { n.append("status ok=false") }
                if l.puts.contains(where: { $0.id == f.card.id }) { n.append("把原来那张 choice 卡又报了一遍") }
                if l.prose.count > 60 { n.append("回一句就够，正文 \(l.prose.count) 字") }
            }
        }
        s.close()
        usleep(500_000)
    }
}

let args = CommandLine.arguments.dropFirst()
// agentRule 让 Agent 用「本程序 --ui-text …」读界面文字；测试时本程序是这个测试，被 Agent 这样调起来就直接退出，不要再开一轮测试
if args.contains(where: { $0.hasPrefix("-") }) {
    print("这是 CardLiveTests 测试程序，不支持 \(args.joined(separator: " "))（测试中读不了界面文字）")
    exit(2)
}
let only = Set(args.compactMap { Int($0) })
let showRaw = args.contains("raw")
/// simfix：画布第一版就过了自检时，也模拟一轮【画布自检】，看 Agent 怎么回
let simulateFix = args.contains("simfix")
/// mcp：和 App 一样起 TapKite 的本地工具，新建的会话都接上
let useMCP = args.contains("mcp")

DispatchQueue.global().async {
    let t0 = Date()
    let avail = AIAgentSelector.detect(force: true)
    say("本机：\(avail)；权限档位：\(Settings.shared.agentPermission)（所有权限请求都拒绝）")
    var agents: [RewriteAgent] = []
    if args.contains("claude") { agents.append(.claude) }
    if args.contains("codex") { agents.append(.codex) }
    if agents.isEmpty {
        if avail.claudeLoggedIn { agents.append(.claude) }
        if avail.codexLoggedIn { agents.append(.codex) }
    }
    if agents.isEmpty { say("没有登录的 Agent，结束"); exit(1) }
    say("system prompt 里的卡片说明：\(AICardProtocol.agentGuide.count) 字 + 视图卡 \(AIViewSpec.agentGuide.count) 字")
    DispatchQueue.main.sync { MainActor.assumeIsolated { AICanvasSandbox.prepare() } }
    if useMCP {
        let mcp = TapKiteMCPServer.shared
        mcp.log = { say("    [MCP] " + $0) }
        if mcp.start() {
            ACPRewriter.agentMCP = (entry: { mcp.mcpServerEntry(for: $0) }, revoke: { mcp.revoke($0) }, guide: TapKiteMCPServer.agentGuide)
            say("接上了 TapKite 的本地工具（tapkite_canvas_preview），说明多 \(TapKiteMCPServer.agentGuide.count) 字")
        } else {
            say("TapKite 的本地工具起不来"); exit(1)
        }
    }
    for a in agents { testAgent(a, only: only) }

    say("\n=== 汇总 ===")
    for v in verdicts {
        let mark = v.problems.isEmpty ? (v.notes.isEmpty ? "✓" : "?") : "✗"
        say("\(mark) \(v.agent.displayName.padding(toLength: 11, withPad: " ", startingAt: 0)) \(v.name)（\(sec(v.total))）"
            + (v.problems.isEmpty ? "" : " ✗ " + v.problems.joined(separator: "；"))
            + (v.notes.isEmpty ? "" : " ? " + v.notes.joined(separator: "；")))
    }
    for c in canvasNotes { say("画布自检 · " + c) }
    let bad = verdicts.filter { !$0.problems.isEmpty }.count
    say(String(format: "\n用时 %.0fs；%d 轮，违反协议 %d 轮，可疑 %d 轮", Date().timeIntervalSince(t0), verdicts.count, bad,
               verdicts.filter { $0.problems.isEmpty && !$0.notes.isEmpty }.count))
    ACPRewriter.shared.shutdown()
    exit(bad == 0 ? 0 : 1)
}

// 主线程跑 RunLoop（与 App 一致：回调都在主线程）
while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
