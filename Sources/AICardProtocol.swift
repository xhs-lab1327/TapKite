// AICardProtocol.swift — AI 卡片的协议：Agent 在回答里写 ```tapkite 块报卡片，TapKite 边收边解析
//
// 格式（agentGuide 教给 Agent 的就是这一套）：回答里单独成行的 ```tapkite … ``` 块，里面是一个 JSON 对象或对象数组：
// - put（不写 op 时默认）：一张卡，字段见 AICard（JSON 里用下划线：status_warn、default_tone、none_hint）
// - drop：撤回一张  {"op":"drop","id":"cal","why":"组织者取消了周会"}
// - plan：这一轮要做的几件  {"op":"plan","tasks":[{"id":"wx","title":"看天气"}]}
// - status：交回给 Agent 的事办完了  {"op":"status","id":"reply","ok":true,"line":"已发给 Hanne"}
// 解析是宽容的：不认识的字段忽略；下划线 / 驼峰 / 大小写算同一个键；数字可以写成字符串；label = title、opts = options、acts = actions；
// 审阅页里 tapkite_report 的写法（卡片放在 "card" 里、status 带 items）也收；JSON 的尾逗号、注释、字符串里直接换行、一块里每行一个对象都收。
// 缺 id、不认识的 type → .invalid（带原因，记日志用）。
// 视图卡（type: view，或没写 type 但带 blocks / canvas / html）：整张卡交给 AIViewSpec.parse（kv 写成对象时先转成数组，保住顺序）；
// 什么能画的都没有（没积木、没画布、没 alt）→ .invalid。
//
// - AICardStream：AgentEvent.message 给的是这一段回答的累计全文，一次次变长地来。每来一次 feed 一次：
//   返回去掉 tapkite 块的正文（没收完的块、末尾半个 ``` 也藏起来，不让半截 JSON 闪出来），和刚收完的块里的指令（每块只发一次）。
//   插话后这一段从头累计（新文本不再以旧文本开头）→ 当新的一段重新数。
// - agentGuide：追加进 Agent 系统提示的说明
// - actionMessage / batchMessage：用户点了交回 Agent 的按钮时 TapKite 发的隐藏消息（【卡片操作】）；
//   retryMessage：交回的事没回报 / 没成功时自动重试问的那句（「做了吗？没做就做；做了就只回报 status。」）
// - canvasFixMessage / canvasRedrawMessage：画布自检没过、用户点了「再画一次」时交回 Agent 的隐藏消息（【画布自检】；不等回报、不重试）
// - AICardLedger：下一轮开头带的【卡片状态】：用户看过哪些、选了什么，只报变化过的
// - conversationLink / conversationID：do: open 按钮上的 tapkite://conversation/<对话 id>，TapKite 打开那份对话拿到手边（汇报卡的「去拍板」「接着聊」「打开对话」）
// - resumeLink / resumeID：do: open 按钮上的 tapkite://resume/<对话 id>，TapKite 在后台接回那份对话、发一句接着做（汇报卡的「接着办」：第一个会让 Agent 动起来的 tapkite:// 动作）
// - dismissLink / dismissID：do: open 按钮上的 tapkite://dismiss/<对话 id>，TapKite 记下这件不再提醒（汇报卡的「不用了」）
// - taskRunLink / taskDisableLink：do: open 按钮上的 tapkite://task-run/<任务 id>、tapkite://task-disable/<任务 id>，自动任务没修好时那张汇报卡的「再跑一次」「停用这条任务」
// - dailyLink / weeklyLink / reportLink：tapkite://daily/<日期>#<锚>、tapkite://weekly/<2026-W49>，日报卡上的「打开日报」「打开周报」「还有 N 件」
// - matterLink / matterID：tapkite://matter/<事项 id>，日报卡上的「看这件」
// - matterChatLink / matterChatID：tapkite://matter-chat/<事项 id>，日报 / 周报卡上的「接着聊这件」（开新对话，开场话由 TapKite 拼好）
import Foundation

// MARK: - 指令

/// 一个 tapkite 块里的一条指令
enum AICardOp: Equatable {
    /// 新卡，或按 id 更新已有的卡
    case put(AICard)
    /// 撤回
    case drop(id: String, why: String?)
    /// 这一轮要做的几件（id 就是之后那张卡的 id）
    case plan([(id: String, title: String)])
    /// 交回 Agent 的事办完了。id 一般是卡片 id；行内按钮是「卡片 id#r<i>:<j>」（见 AICardProtocol.statusTarget）
    case status(id: String, ok: Bool, line: String?)
    /// 交回 Agent 的事还在做（放到后台了、要等一阵）：卡片接着转圈、写这一句，TapKite 不再问「做了吗」；做完再报 status
    case progress(id: String, line: String?)
    /// 用户没按卡片上的按钮、在对话里把这张决策卡定了（说了选哪个 / 同意 / 不要）：卡片记成拍过板，存档进「用过的」。
    /// pick：选项卡定的是哪个（从 1 数的序号或标题）；line：记在卡上的一句（「对话里定的：用 3:3:1」）
    case resolve(id: String, pick: String?, line: String?)
    /// 这件事结束了（办完、上线、不再跟）：卡片变淡收进「用过的」，写「已结束 · line」。和 drop 不一样：不是撤回，内容当时是对的
    case close(id: String, line: String?)
    /// 看不懂的：raw 是原文，reason 说哪里不对（记日志用，不给用户看）
    case invalid(raw: String, reason: String)

    static func == (a: AICardOp, b: AICardOp) -> Bool {
        switch (a, b) {
        case let (.put(x), .put(y)): return x == y
        case let (.drop(i, w), .drop(j, v)): return i == j && w == v
        case let (.plan(x), .plan(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.id == $1.id && $0.title == $1.title }
        case let (.status(i, o, l), .status(j, p, m)): return i == j && o == p && l == m
        case let (.resolve(i, o, l), .resolve(j, p, m)): return i == j && o == p && l == m
        case let (.progress(i, l), .progress(j, m)): return i == j && l == m
        case let (.close(i, l), .close(j, m)): return i == j && l == m
        case let (.invalid(r, s), .invalid(q, t)): return r == q && s == t
        default: return false
        }
    }
}

// MARK: - 协议

enum AICardProtocol {
    /// 卡片代码块的语言标签
    static let fenceTags = ["tapkite"]

    // MARK: 解析

    /// 解析一个 tapkite 块的内容（不含围栏）：一个对象、对象数组，或几个对象挨着写
    static func parseBlock(_ body: String) -> [AICardOp] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [.invalid(raw: body, reason: "空的 tapkite 块")] }
        let (values, failure) = CardJSONParser.parseAll(text)
        var result: [AICardOp] = []
        for v in values {
            if case .array(let items) = v { result += items.flatMap { ops(from: $0) } } else { result += ops(from: v) }
        }
        if let failure { result.append(.invalid(raw: failure.raw, reason: "JSON 解析失败：" + failure.message)) }
        return result
    }

    /// 一次性拆开一段完整的回答（不是流式的时候用，比如翻历史）
    static func split(_ text: String) -> (prose: String, ops: [AICardOp]) { AICardStream().finish(text) }

    /// diff 标记 → 片段：<del>删掉的</del><ins>加上的</ins> 和 [-删掉的-]{+加上的+} 都认；没闭合的标记按原文
    static func parseDiff(_ s: String) -> [AICardDiffSpan] {
        let marks: [(open: String, close: String, ins: Bool)] = [("<del>", "</del>", false), ("<ins>", "</ins>", true),
                                                                  ("[-", "-]", false), ("{+", "+}", true)]
        var out: [AICardDiffSpan] = []
        var same = ""
        func push(_ span: AICardDiffSpan) {
            switch (out.last, span) {   // 相邻同类的并起来
            case let (.same(a)?, .same(b)): out[out.count - 1] = .same(a + b)
            case let (.del(a)?, .del(b)): out[out.count - 1] = .del(a + b)
            case let (.ins(a)?, .ins(b)): out[out.count - 1] = .ins(a + b)
            default: out.append(span)
            }
        }
        var i = s.startIndex
        scan: while i < s.endIndex {
            for m in marks {
                guard let open = s.range(of: m.open, options: [.anchored, .caseInsensitive], range: i..<s.endIndex),
                      let close = s.range(of: m.close, options: .caseInsensitive, range: open.upperBound..<s.endIndex) else { continue }
                if !same.isEmpty { push(.same(same)); same = "" }
                let inner = String(s[open.upperBound..<close.lowerBound])
                if !inner.isEmpty { push(m.ins ? .ins(inner) : .del(inner)) }
                i = close.upperBound
                continue scan
            }
            same.append(s[i])
            i = s.index(after: i)
        }
        if !same.isEmpty { push(.same(same)) }
        return out
    }

    /// 一个 JSON 值 → 指令（status 带 items 时一个值出好几条）
    fileprivate static func ops(from j: CardJSON) -> [AICardOp] {
        guard case .object = j else { return [.invalid(raw: j.compact, reason: "不是 JSON 对象")] }
        var name = j["op"]?.text?.lowercased()
        if name == nil, let t = j["type"]?.text?.lowercased(), ["plan", "drop", "status", "resolve", "close"].contains(t) { name = t }
        switch name ?? "put" {
        case "put", "update", "upsert", "add", "new", "set", "card":
            do { return [.put(try card(from: j))] } catch let e as Bad { return [.invalid(raw: j.compact, reason: e.reason)] } catch { return [] }
        case "drop", "remove", "delete", "retract", "withdraw":
            guard let id = j["id"]?.text else { return [.invalid(raw: j.compact, reason: "drop 缺少 id")] }
            return [.drop(id: id, why: j["why", "reason", "line", "note"]?.text)]
        case "close", "closed", "end", "ended", "finish", "finished", "archive", "archived":
            guard let id = j["id", "target", "card"]?.text else { return [.invalid(raw: j.compact, reason: "close 缺少 id")] }
            return [.close(id: id, line: j["line", "text", "note", "summary", "why", "result"]?.text)]
        case "resolve", "resolved", "decide", "decided", "settle", "settled":
            guard let id = j["id", "target", "card"]?.text else { return [.invalid(raw: j.compact, reason: "resolve 缺少 id")] }
            return [.resolve(id: id, pick: j["pick", "option", "choice", "picked"]?.text, line: j["line", "text", "note", "summary"]?.text)]
        case "plan", "tasks":
            var tasks: [(id: String, title: String)] = []
            for (n, t) in (j["tasks", "items", "steps"]?.list ?? []).enumerated() {
                if case .array(let pair) = t, pair.count >= 2, let id = pair[0].text, let title = pair[1].text {
                    tasks.append((id, title))
                } else if let title = t.text {
                    tasks.append(("\(n + 1)", title))
                } else if let title = t["title", "label", "t", "name", "text"]?.text {
                    tasks.append((t["id"]?.text ?? "\(n + 1)", title))
                }
            }
            return tasks.isEmpty ? [.invalid(raw: j.compact, reason: "plan 缺少 tasks")] : [.plan(tasks)]
        case "progress", "working", "pending", "doing":
            guard let id = j["id", "target", "card"]?.text else { return [.invalid(raw: j.compact, reason: "progress 缺少 id")] }
            return [.progress(id: id, line: j["line", "text", "message", "msg", "summary"]?.text)]
        case "status", "result", "report", "done":
            if let items = j["items", "results"]?.list { return items.map(statusOp) }
            return [statusOp(j)]
        case let other:
            return [.invalid(raw: j.compact, reason: "不认识的 op「\(other)」")]
        }
    }

    private static func statusOp(_ s: CardJSON) -> AICardOp {
        guard let id = s["id", "target", "card"]?.text else { return .invalid(raw: s.compact, reason: "status 缺少 id") }
        // status 里写「还在做」的（state: working / running / in_progress…）：算进度，不算办完
        if s["ok", "success"]?.flag == nil, let st = s["state", "status", "result"]?.text?.lowercased(),
           ["working", "running", "in_progress", "inprogress", "pending", "doing", "进行中", "在做", "处理中"].contains(st) {
            return .progress(id: id, line: s["line", "text", "message", "msg", "summary"]?.text)
        }
        var ok = s["ok", "success"]?.flag
        if ok == nil, let st = s["state", "status", "result"]?.text?.lowercased() {
            if ["ok", "done", "success", "succeeded", "complete", "completed", "成功", "完成", "已完成"].contains(st) { ok = true }
            if ["fail", "failed", "failure", "error", "失败", "没成功"].contains(st) { ok = false }
        }
        let err = s["error", "reason"]?.text
        return .status(id: id, ok: ok ?? (err == nil), line: s["line", "text", "message", "msg", "summary"]?.text ?? err)
    }

    private struct Bad: Error { let reason: String }

    private static func card(from j: CardJSON) throws -> AICard {
        var o = j
        // tapkite_report 的写法：{"op":"put","id":"fl","card":{…}}，外层的 id / replaces / need 优先
        if case .object(let outer) = j, let inner = j["card"], case .object(var merged) = inner {
            for (k, v) in outer where !["op", "card"].contains(CardJSON.norm(k)) {
                if let at = merged.firstIndex(where: { CardJSON.norm($0.key) == CardJSON.norm(k) }) { merged[at].value = v } else { merged.append((k, v)) }
            }
            o = .object(merged)
        }
        guard let id = o["id"]?.text else { throw Bad(reason: "卡片缺少 id") }
        let type: AICardType
        if let t = o["type", "kind"]?.text {
            // 不认识的 type 但带着积木 / 画布：当视图卡（{"type":"chart","blocks":[…]}）
            // 别的不认识的 type（实际遇到过 "table" + rows）：看内容猜，猜得出就照画，不把整张卡丢掉
            guard let known = cardType(t) ?? (hasViewContent(o) ? .view : nil) ?? guessType(o) else { throw Bad(reason: "不认识的卡片类型「\(t)」") }
            type = known
        } else if let guessed = guessType(o) {
            type = guessed
        } else {
            throw Bad(reason: "卡片缺少 type")
        }

        var c = AICard(id: id, type: type, title: o["title", "label", "name", "heading"]?.text ?? "")
        c.icon = o["icon", "app", "ic"]?.text
        // 图片：一个路径、几个路径，或 [{"src","caption"}]；最多 4 张
        if let im = o["images", "image", "imgs", "pictures", "photos"] {
            for x in (im.list ?? [im]) where c.images.count < 4 {
                if let s = x.text { c.images.append(AICardImage(src: s)) }
                else if let s = x["src", "path", "file", "url", "image"]?.text { c.images.append(AICardImage(src: s, caption: x["caption", "alt", "title", "label"]?.text)) }
            }
        }
        c.note = o["note"]?.text
        c.gist = o["gist", "summary", "brief", "tldr"]?.text
        c.need = o["need", "needs_decision"]?.flag
        c.replaces = o["replaces", "replace"]?.text
        if type == .view {
            // 视图卡：积木 / 画布交给 AIViewSpec（同一套宽容解析）；按钮、need、replaces 照常
            guard let v = AIViewSpec.parse(o.viewObject() as? [String: Any] ?? [:]) else { throw Bad(reason: "视图卡缺少 blocks / html / alt，没有能画的") }
            c.view = v
            if c.title.isEmpty { c.title = v.title }
            c.actions = actions(o["actions", "acts", "buttons"])
            return c
        }
        // event：放在 "event" 里，或者直接写在卡片上
        if let e = o["event", "ev"], e.isObject { c.event = event(e, title: c.title, loose: true) } else if type == .event { c.event = event(o, title: c.title, loose: false) }
        c.status = o["status", "stat"]?.text
        c.statusWarn = o["status_warn", "warn", "stat_am", "amber"]?.flag ?? false
        // object / list（确认卡里写成 [键, 值] 的行算 kv）
        for r in o["rows", "items", "objects"]?.list ?? [] {
            if case .array(let pair) = r, pair.count >= 2, let k = pair[0].text, let v = pair[1].text { c.kv.append(AICardKV(key: k, value: v)); continue }
            guard let t = r["title", "label", "t", "name"]?.text ?? r.text else { continue }
            c.rows.append(AICardRow(icon: r["icon", "app", "ic"]?.text, title: t, sub: r["sub", "s", "subtitle", "detail", "desc"]?.text,
                                    actions: actions(r["actions", "acts", "buttons"])))
        }
        // metric
        c.big = o["big", "value", "number"]?.text
        c.unit = o["unit"]?.text
        c.delta = o["delta", "change"]?.text
        c.sub = o["sub", "subtitle"]?.text
        for b in o["bars"]?.list ?? [] {
            if case .array(let pair) = b, pair.count >= 2, let label = pair[0].text {
                c.bars.append(AICardBar(label: label, value: pair[1].number ?? 0, display: pair.count > 2 ? pair[2].text : nil)); continue
            }
            guard let label = b["label", "title", "t", "name"]?.text else { continue }
            c.bars.append(AICardBar(label: label, value: b["value", "v"]?.number ?? 0, base: b["base", "budget"]?.number, display: b["display", "d", "text"]?.text))
        }
        // draft：没写 tones 只写了一段 text 的，算一种语气
        for t in o["tones", "versions", "drafts"]?.list ?? [] {
            if let x = t.text { c.tones.append(AICardTone(name: "", text: x)); continue }
            guard let x = t["text", "x", "body", "content"]?.text else { continue }
            c.tones.append(AICardTone(name: t["name", "n", "title", "label", "tone"]?.text ?? "", text: x))
        }
        if c.tones.isEmpty, type == .draft, let x = o["text", "draft", "content", "body"]?.text { c.tones = [AICardTone(name: o["tone"]?.text ?? "", text: x)] }
        if let d = o["default_tone", "def", "default"] {
            if case .number(let n, _) = d { c.defaultTone = Int(n) } else if let s = d.text {
                c.defaultTone = c.tones.firstIndex { $0.name == s } ?? Int(s) ?? 0
            }
        }
        if !c.tones.indices.contains(c.defaultTone) { c.defaultTone = 0 }
        // choice
        for op in o["options", "opts", "choices"]?.list ?? [] {
            guard let t = op["title", "label", "t", "name"]?.text ?? op.text else { continue }
            c.options.append(AICardOption(title: t, sub: op["sub", "s", "subtitle", "detail", "desc"]?.text,
                                          recommended: op["recommended", "rec", "recommend"]?.flag ?? false,
                                          preview: kvPairs(op["preview", "prev"]), actions: actions(op["actions", "acts", "buttons"])))
        }
        c.noneHint = o["none_hint", "none", "none_t"]?.text
        // confirm / diff
        c.kv += kvPairs(o["kv", "fields", "details"])
        c.body = o["body"]?.text ?? (type == .confirm ? o["text", "message", "content"]?.text : nil)
        if let d = o["diff", "changes"] { c.diff = diffSpans(d) }
        c.actions = actions(o["actions", "acts", "buttons"])
        // 确认卡得有一个能按下去「确认」的按钮：Agent 有时只给了「还要改」「不用了」，用户想同意却没处按 → TapKite 补一个放最前面
        if type == .confirm, !c.actions.contains(where: { $0.style == .primary || $0.kind == .allow }) {
            let t = c.title.isEmpty ? "这张确认卡" : "「\(c.title)」"
            c.actions.insert(AICardAction(title: "确认", kind: .agent, style: .primary, say: "用户确认了\(t)：照卡片上写的做", busy: "处理中…", done: "已确认"), at: 0)
        }
        return c
    }

    private static func cardType(_ s: String) -> AICardType? {
        let t = s.lowercased()
        if let known = AICardType(rawValue: t) { return known }
        switch t {
        case "calendar", "cal", "schedule": return .event
        case "objects", "file", "files", "mail", "email": return .object
        case "todo", "todos", "checklist": return .list
        case "number", "numbers", "stat", "stats", "chart": return .metric
        case "text", "reply": return .draft
        case "options", "pick", "choose": return .choice
        case "confirmation", "approve", "approval": return .confirm
        case "change", "changes", "patch": return .diff
        case "visual", "viz", "visualization", "graph", "canvas", "blocks", "views", "flow", "flowchart", "diagram", "dag": return .view
        default: return nil
        }
    }

    /// 带着积木 / 画布（视图卡的内容）
    private static func hasViewContent(_ o: CardJSON) -> Bool {
        if o["blocks", "components"]?.list != nil { return true }
        if o["canvas"]?.isObject == true { return true }
        // 关系图：{"flow": {...}}，或者 nodes / edges 直接写在卡片上
        if o["flow", "flowchart", "diagram"] != nil || o["nodes"]?.list != nil || o["edges"]?.list != nil { return true }
        return o["html", "svg"]?.text != nil
    }

    /// 没写 type：看内容猜
    private static func guessType(_ o: CardJSON) -> AICardType? {
        if hasViewContent(o) { return .view }
        if o["options", "opts", "choices"] != nil { return .choice }
        if o["event", "ev", "date"] != nil { return .event }
        if o["bars", "big"] != nil { return .metric }
        if o["tones"] != nil { return .draft }
        if o["diff"] != nil { return .diff }
        if o["kv"] != nil { return .confirm }
        if o["rows", "items"] != nil { return .object }
        if o["images", "image"] != nil { return .object }
        return nil
    }

    /// loose = 卡片里明确给了 event；false = 字段直接写在卡片上，得有日期 / 时间 / 地点才算
    private static func event(_ e: CardJSON, title: String, loose: Bool) -> AICardEvent? {
        var ev = AICardEvent(title: (loose ? e["title", "t", "name"]?.text : nil) ?? title)
        ev.month = e["month", "m"]?.text.map { m in m.allSatisfy { $0.isASCII && $0.isNumber } ? m + "月" : m }
        ev.day = e["day", "d"]?.text
        ev.weekday = e["weekday", "w", "week", "dow"]?.text
        ev.time = e["time", "s", "when"]?.text
        ev.place = e["place", "location", "where", "loc"]?.text
        // 只写了 date：月、日、星期由 TapKite 算（Agent 自己算星期容易错）
        if let d = e["date"]?.text, let p = dateParts(d) {
            if ev.month == nil { ev.month = "\(p.month)月" }
            if ev.day == nil { ev.day = "\(p.day)" }
            if ev.weekday == nil { ev.weekday = p.weekday }
        }
        if !loose, ev.month == nil, ev.day == nil, ev.weekday == nil, ev.time == nil, ev.place == nil { return nil }
        return ev
    }

    /// "2026-11-26" / "2026/11/26 19:30" / "11-26" / "11月26日" → 月、日、星期（没写年按今年）
    private static func dateParts(_ s: String) -> (month: Int, day: Int, weekday: String)? {
        let n = s.split(whereSeparator: { !($0.isASCII && $0.isNumber) }).compactMap { Int($0) }
        let cal = Calendar(identifier: .gregorian)
        let (y, m, d): (Int, Int, Int)
        if n.count >= 3, n[0] > 31 { (y, m, d) = (n[0], n[1], n[2]) } else if n.count >= 2 { (y, m, d) = (cal.component(.year, from: Date()), n[0], n[1]) } else { return nil }
        guard (1...12).contains(m), (1...31).contains(d), let date = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return (m, d, names[cal.component(.weekday, from: date) - 1])
    }

    private static func actions(_ j: CardJSON?) -> [AICardAction] {
        guard let j else { return [] }
        if j.isObject { return action(j).map { [$0] } ?? [] }
        return (j.list ?? []).compactMap(action)
    }

    private static func action(_ a: CardJSON) -> AICardAction? {
        guard let title = a["title", "label", "t", "name"]?.text ?? a.text else { return nil }
        let say = a["say", "prompt", "message", "msg"]?.text
        let url = a["url", "href", "link", "path"]?.text
        let text = a["text", "copy", "insert", "value"]?.text
        let kind = a["do", "kind", "k", "type"]?.text.flatMap { actionKind($0.lowercased()) }
            ?? (url != nil ? .open : (text != nil && say == nil ? .copy : .agent))
        var style = a["style", "cls", "variant"]?.text.flatMap { actionStyle($0.lowercased()) } ?? .normal
        if a["primary", "main"]?.flag == true { style = .primary }
        if a["tertiary"]?.flag == true { style = .tertiary }
        return AICardAction(title: title, kind: kind, style: style, say: say, url: url, text: text,
                            busy: a["busy", "pending", "working"]?.text, done: a["done", "ok", "success"]?.text,
                            icon: a["icon", "ic", "symbol"]?.text, optionId: a["option_id"]?.text)
    }

    private static func actionKind(_ s: String) -> AICardActionKind? {
        switch s {
        case "agent", "ai", "ask", "send", "run", "reply", "task": return .agent
        case "open", "url", "link", "launch", "reveal": return .open
        case "copy", "clipboard": return .copy
        case "insert", "paste", "fill": return .insert
        case "local", "note", "record", "dismiss", "skip", "later", "ignore", "none": return .local
        case "edit", "modify", "refine", "revise": return .edit
        case "allow", "approve", "accept", "confirm", "yes": return .allow
        case "deny", "reject", "decline", "cancel", "no": return .deny
        default: return AICardActionKind(rawValue: s)
        }
    }

    private static func actionStyle(_ s: String) -> AICardActionStyle? {
        switch s {
        case "primary", "pri", "main", "prominent": return .primary
        case "normal", "secondary", "sec", "plain", "default": return .normal
        case "tertiary", "ter", "text", "link", "ghost", "subtle", "quiet": return .tertiary
        default: return nil
        }
    }

    /// 几行键值：{"收件人":"Mia"}（按写的顺序）、[["收件人","Mia"]]、[{"key":…,"value":…}]、"收件人：Mia\n主题：…"
    private static func kvPairs(_ j: CardJSON?) -> [AICardKV] {
        func line(_ s: String) -> AICardKV {
            guard let sep = s.firstIndex(where: { $0 == "：" || $0 == ":" }) else { return AICardKV(key: "", value: s) }
            return AICardKV(key: s[..<sep].trimmingCharacters(in: .whitespaces), value: s[s.index(after: sep)...].trimmingCharacters(in: .whitespaces))
        }
        switch j {
        case .object(let pairs)?:
            return pairs.compactMap { p in p.value.text.map { AICardKV(key: p.key, value: $0) } }
        case .array(let items)?:
            return items.compactMap { e in
                if case .array(let pair) = e, pair.count >= 2, let k = pair[0].text, let v = pair[1].text { return AICardKV(key: k, value: v) }
                if let k = e["key", "k", "label", "name", "title"]?.text, let v = e["value", "v", "text"]?.text { return AICardKV(key: k, value: v) }
                return e.text.map(line)
            }
        case .string(let s)?:
            return s.split(separator: "\n").map { line(String($0)) }.filter { !$0.value.isEmpty }
        default:
            return []
        }
    }

    private static func diffSpans(_ j: CardJSON) -> [AICardDiffSpan] {
        if case .string(let s) = j { return parseDiff(s) }
        return (j.list ?? []).compactMap { e in
            if case .string(let s) = e { return .same(s) }
            if case .string(let s)? = e["del", "delete", "removed"] { return .del(s) }
            if case .string(let s)? = e["ins", "insert", "added", "add"] { return .ins(s) }
            if case .string(let s)? = e["same", "text", "keep"] { return .same(s) }
            return nil
        }
    }

    // MARK: TapKite 自己的链接

    /// 「打开那份对话」：do: open 的按钮写这个地址，TapKite 不交给系统去开，而是把那份对话拿到手边（和菜单栏「最近对话」同一个入口）。
    /// 后台整理的汇报卡上「去拍板」「接着聊」「打开对话」、日报里每件的对话入口都是它：只打开、什么都不发。走 open 而不是另加一种按钮：
    /// open 本来就是 TapKite 直接做、不交回 Agent，正合适；卡片外壳认出 tapkite:// 交给 AICardLinks，main.swift 在那里登记了这几种地址怎么办
    static func conversationLink(_ id: UUID) -> String { "tapkite://conversation/" + id.uuidString }

    /// tapkite://conversation/<对话 id> → 对话 id；别的地址 nil（协议、host 不分大小写，末尾多个 / 也认）
    static func conversationID(fromLink raw: String?) -> UUID? { linkID(raw, host: "conversation") }

    /// 「接着办」：汇报卡上助手自己能往下做的那几件（上次被停掉、出错断了、交回没成功）。和 conversation 不同，这是第一个会让 Agent 动起来的
    /// tapkite:// 动作：main.swift 认出来，在后台接回那份对话原来的会话、发一句 TapKite 拼好的话（RecordConversations.driver），对话以圆点出现在右上角。
    /// 只在用户点的时候发生（后台整理那一轮不写卡片、也不点卡片）
    static func resumeLink(_ id: UUID) -> String { "tapkite://resume/" + id.uuidString }

    /// tapkite://resume/<对话 id> → 对话 id；别的地址 nil（规矩和 conversationID 一样，两种地址互不认错）
    static func resumeID(fromLink raw: String?) -> UUID? { linkID(raw, host: "resume") }

    /// 「不用了」：汇报卡上每件没收尾的事除了「接着办」还有这个，用户说这件不用再提醒。照「接着办」的路子走 do: open，
    /// main.swift 认出来交给 MemoryDream.dismiss 记下（记在整理状态里，不进记忆的 git）；那份对话之后有了新进展会再列出来
    static func dismissLink(_ id: UUID) -> String { "tapkite://dismiss/" + id.uuidString }

    /// tapkite://dismiss/<对话 id> → 对话 id；别的地址 nil（规矩和 conversationID 一样）
    static func dismissID(fromLink raw: String?) -> UUID? { linkID(raw, host: "dismiss") }

    /// 「再跑一次」「停用这条任务」：自动任务两次没跑成、Agent 也没修好时那张汇报卡上的两个按钮（TaskNotice.taskReportCard）。
    /// 照「接着办」的路子走 do: open，main.swift 认出来交给 TaskScheduler.handleCardLink，TapKite 直接做，不经 Agent
    static func taskRunLink(_ id: UUID) -> String { "tapkite://task-run/" + id.uuidString }
    static func taskRunID(fromLink raw: String?) -> UUID? { linkID(raw, host: "task-run") }
    static func taskDisableLink(_ id: UUID) -> String { "tapkite://task-disable/" + id.uuidString }
    static func taskDisableID(fromLink raw: String?) -> UUID? { linkID(raw, host: "task-disable") }

    private static func linkID(_ raw: String?, host: String) -> UUID? {
        guard let p = linkPart(raw, host: host) else { return nil }
        return UUID(uuidString: p.0)
    }

    /// tapkite://<host>/<第一段>#<锚> → (第一段, 锚)；协议、host 不分大小写，末尾多个 / 也认
    private static func linkPart(_ raw: String?, host: String) -> (String, String?)? {
        // 路径只能有一段（解码后的 %2F 也算分隔：tapkite://matter/a%2Fb 不认）
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), let u = URL(string: t),
              AICardLinks.acceptsScheme(u.scheme), u.host?.lowercased() == host else { return nil }
        let segs = u.path.split(separator: "/")
        guard segs.count == 1, let first = segs.first else { return nil }
        return (String(first), u.fragment.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// 「打开日报 / 周报」：日报卡上的按钮写 tapkite://daily/<名字>（2026-12-08，同一天第二份 2026-12-08-2）、tapkite://weekly/<名字>（2026-W49），
    /// 后面可以带 #锚 跳到那一段（「还有 N 件」→ #pending）。照「接着办」的路子走 do: open，main.swift 认出来把文档画成网页打开
    static func dailyLink(_ name: String, section: String? = nil) -> String { "tapkite://daily/" + name + (section.map { "#" + $0 } ?? "") }
    static func weeklyLink(_ name: String) -> String { "tapkite://weekly/" + name }

    /// tapkite://daily/… 或 tapkite://weekly/… → 哪一种（"daily" / "weekly"）、名字、锚；名字不像日报 / 周报的不认
    static func reportLink(fromLink raw: String?) -> (kind: String, name: String, section: String?)? {
        if let p = linkPart(raw, host: "daily"), p.0.wholeMatch(of: #/\d{4}-\d{2}-\d{2}(-\d{1,3})?/#) != nil { return ("daily", p.0, p.1) }
        if let p = linkPart(raw, host: "weekly"), p.0.wholeMatch(of: #/\d{4}-W\d{2}/#) != nil { return ("weekly", p.0, p.1) }
        return nil
    }

    /// 「看这件」：日报卡上一件事项的按钮写 tapkite://matter/<事项 id>（~/tapkite/matters/<id>.md 的文件名），main.swift 认出来打开那件事项
    static func matterLink(_ id: String) -> String { "tapkite://matter/" + id }

    /// 「看这条记忆」：日报「记忆的改动」那张卡上每一行，tapkite://memory/<记忆文件名>（候选写 cand:<名字>，百分号编码）。
    /// main.swift 认出来打开设置的记忆页、选中这一条（MemoryPageNavigator）；纯导航
    static func memoryLink(_ key: String) -> String {
        "tapkite://memory/" + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? key)
    }

    /// tapkite://memory/<键> → 键（记忆文件名「reply-style.md」或「cand:名字」）；别的不认
    static func memoryKey(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "memory"), !p.0.isEmpty, !p.0.contains("..") else { return nil }
        return p.0.removingPercentEncoding ?? p.0
    }

    /// tapkite://matter/<事项 id> → 事项 id（小写字母、数字、连字符；别的不认）
    static func matterID(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "matter"), p.0.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,59}/#) != nil else { return nil }
        return p.0
    }

    /// 「接着聊这件」：日报 / 周报卡上一件事项的按钮写 tapkite://matter-chat/<事项 id>，main.swift 认出来开一个新的对话，
    /// 第一句由 TapKite 拼好（这件事的四段、现在到哪、下一步、事项文件在哪，见 MatterChat）。和「看这件」分开两种地址：一个打开文件看，一个接着办
    static func matterChatLink(_ id: String) -> String { "tapkite://matter-chat/" + id }

    /// tapkite://matter-chat/<事项 id> → 事项 id（规矩和 matterID 一样；tapkite://matter/… 不会被认成这个）
    static func matterChatID(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "matter-chat"), p.0.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,59}/#) != nil else { return nil }
        return p.0
    }

    /// 宽容地解析一段 JSON（后台整理交回的 daily.json 也用卡片这一套：尾逗号、注释、字符串里直接换行都收），
    /// 给 JSONSerialization 那样的值（字典、数组、字符串、NSNumber）；一个值都解析不出来为 nil
    static func looseJSON(_ text: String) -> Any? {
        let (values, _) = CardJSONParser.parseAll(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return values.first?.viewObject()
    }

    // MARK: 交回 Agent 的隐藏消息

    /// 回报用的 id：卡片底部的按钮、选项里的按钮就用卡片 id（一张卡同一时间只有一件在办）；
    /// 行内按钮几行可能同时在办，用「卡片 id#r<i>:<j>」区分
    static func statusTarget(cardId: String, key: String) -> String {
        key.hasPrefix("r") ? "\(cardId)#\(key)" : cardId
    }

    /// status 回报的 id → 卡片 id + 按钮 key（没带 key = 整张卡）
    static func splitStatusTarget(_ id: String) -> (cardId: String, key: String?) {
        guard let h = id.lastIndex(of: "#"), id.index(after: h) < id.endIndex else { return (id, nil) }
        return (String(id[..<h]), String(id[id.index(after: h)...]))
    }

    /// 用户点了一个要 Agent 来做的按钮（kind == .agent；Agent 自己报的确认卡上的 allow / deny 也走这里——
    /// ACP 权限请求变来的确认卡带 optionId，走 ACP 的权限回复，不发这条）。extra：补充的话（比如草稿选了哪种语气）
    static func actionMessage(card: AICard, key: String, action: AICardAction, extra: String? = nil) -> String {
        var s = "【卡片操作】用户在" + cardName(card, key: nil) + "上" + clicked(card, key, action) + "。"
        if let e = extra.map(sentence), !e.isEmpty { s += "补充：\(e)。" }
        switch action.kind {
        case .agent, .allow, .edit: s += "请照做，做完用 status 报告 \(statusTarget(cardId: card.id, key: key)) 的结果（一句话）。"
        case .deny: s += "用户不同意，不要做这件事，也不用回 status。"
        case .local: s += "TapKite 已经在本地记下了，不用你做什么。"
        case .open, .copy, .insert: s += "TapKite 已经替用户做了，不用你做什么。"
        }
        return s
    }

    /// 一摞里 5 秒内连着拍的几件合成一条（只有一件时和 actionMessage 一样）。extras：每件补充的话（草稿换过语气），按顺序，可以短
    static func batchMessage(_ items: [(card: AICard, key: String, action: AICardAction)], extras: [String?] = []) -> String {
        func extra(_ n: Int) -> String? { extras.indices.contains(n) ? extras[n].map(sentence).flatMap { $0.isEmpty ? nil : $0 } : nil }
        if items.count == 1, let it = items.first { return actionMessage(card: it.card, key: it.key, action: it.action, extra: extra(0)) }
        let lines = items.enumerated().map { n, it -> String in
            var s = "\(n + 1). " + cardName(it.card, key: it.key) + clicked(it.card, it.key, it.action)
            if let e = extra(n) { s += "（补充：\(e)）" }
            switch it.action.kind {
            case .deny: s += "（不同意，不要做）"
            case .local, .open, .copy, .insert: s += "（TapKite 已处理，不用你做）"
            case .agent, .allow, .edit: break
            }
            return s
        }
        return "【卡片操作】用户一起拍板了 \(items.count) 件：\n" + lines.joined(separator: "\n")
            + "\n每做完一件就用 status 报告对应 id 的结果（一句话），不用等全部做完；已经做过的不要重做。"
    }

    /// 交回的事没回报、或者报了没成功：TapKite 2 / 5 / 10 秒后自动问一次（用户点「重试」也是这条）。
    /// 先问「做了吗」，Agent 去查了再决定，不会做两遍。几件同时到点的合成一条
    static func retryMessage(_ items: [(card: AICard, key: String, action: AICardAction)]) -> String {
        func one(_ it: (card: AICard, key: String, action: AICardAction)) -> String {
            let id = statusTarget(cardId: it.card.id, key: it.key)
            let t = clip(it.card.title, 24)
            let a = clip(it.action.title, 20)
            return (t.isEmpty ? "" : "「\(t)」") + "（id: \(id)" + (a.isEmpty ? "" : "，点的是「\(a)」") + "）"
        }
        let ask = "做了吗？没做就做；做了就只回报 status。"
        // 还在做的给一条出路（不然它只能在文字里说「稍后回报」，TapKite 收不到，接着问）
        let tail = "还在做（放到后台了、要等一阵）就回报 progress。回报要写在 tapkite 块里，只在文字里说不算。"
        if items.count == 1, let it = items.first { return "【卡片操作】" + one(it) + ask + tail }
        return "【卡片操作】这几件" + String(ask.dropLast()) + "（每件一个）：\n"
            + items.enumerated().map { "\($0.offset + 1). " + one($0.element) }.joined(separator: "\n") + "\n" + tail
    }

    /// 画布自检没过（TapKite 在离屏沙盒里跑了一遍，Agent 没有预览工具时）：报告原样带上，告诉它是哪张、怎么回。
    /// 不算用户的操作，不等 status、不自动重试；Agent 回一个同 id 的 put 就是改好的版本（再查一遍，最多 2 轮）
    static func canvasFixMessage(card: AICard, report: String) -> String {
        report + "\n这张是" + viewName(card) + "：照着改好，只重发这张卡的 tapkite 块（同一个 id、完整 html），文字回一句就够，不要另写文字版。"
    }

    /// 自检 2 轮还不行、用户点了「再画一次」：再要一版（轮数从头算）
    static func canvasRedrawMessage(card: AICard, reason: String?) -> String {
        let why = reason.map(sentence).flatMap { $0.isEmpty ? nil : "（\(clip($0, 60))）" } ?? ""
        return "【画布自检】重画：" + viewName(card) + "的画布上次没画成\(why)，用户点了「再画一次」。换个更简单、稳当的画法重画，"
            + "只重发这张卡的 tapkite 块（同一个 id、完整 html），文字回一句就够，不要另写文字版。"
    }

    /// 一次回复最多几张画布（设计：1 张；多的只显示 alt，账本里告诉 Agent）
    static let maxCanvasesPerReply = 1

    /// 这张新到的卡是不是多出来的画布：earlier = 这一段回答里已经到了的卡（按先后；同 id 的是更新，不算）
    static func canvasOverLimit(_ c: AICard, earlier: [AICard]) -> Bool {
        guard c.view?.isCanvas == true else { return false }
        return earlier.filter { $0.id != c.id && $0.view?.isCanvas == true }.count >= maxCanvasesPerReply
    }

    /// 「视图卡「骑行路线」（id: route）」
    private static func viewName(_ c: AICard) -> String {
        let t = clip(c.title.isEmpty ? c.plainText : c.title, 24)
        return "视图卡" + (t.isEmpty ? "" : "「\(t)」") + "（id: \(c.id)）"
    }

    /// 「卡片「回复草稿」（id: reply）」；批量里写「「回复草稿」（id: 回报用的 id）」
    private static func cardName(_ c: AICard, key: String?) -> String {
        let id = key.map { statusTarget(cardId: c.id, key: $0) } ?? c.id
        let t = clip(c.title, 24)
        let name = t.isEmpty ? "（id: \(id)）" : "「\(t)」（id: \(id)）"
        return key == nil ? "卡片" + name : name
    }

    /// 点了什么：选项卡带上选的是哪个，列表带上是哪一行；冒号后是 Agent 写的 say，没写就带上卡片上写的
    private static func clicked(_ c: AICard, _ key: String, _ a: AICardAction) -> String {
        let head = key.first
        let i = key.dropFirst().split(separator: ":").first.flatMap { Int($0) }
        var s: String
        var shown: [String] = []
        if head == "o", let i, c.options.indices.contains(i) {
            let o = c.options[i]
            s = "选了「\(clip(o.title, 30))」，点了「\(clip(a.title, 20))」"
            shown = o.preview.isEmpty ? (o.sub.map { [$0] } ?? []) : o.preview.prefix(3).map { "\($0.key) \($0.value)" }
        } else if head == "r", let i, c.rows.indices.contains(i) {
            s = "「\(clip(c.rows[i].title, 30))」这一行点了「\(clip(a.title, 20))」"
            shown = c.rows[i].sub.map { [$0] } ?? []
        } else {
            s = "点了「\(clip(a.title, 20))」"
            shown = c.kv.prefix(3).map { "\($0.key) \($0.value)" }
        }
        if let say = a.say.map(sentence), !say.isEmpty {
            s += "：" + say
        } else if !shown.isEmpty {
            s += "（卡片上写的：" + shown.map { clip($0, 40) }.joined(separator: "；") + "）"
        }
        return s
    }

    // MARK: 文字小工具（账本也用）

    /// 看不懂的 tapkite 块交回 Agent 重写（隐藏消息【卡片没画出来】）：每块给 id（认得出的话）、哪里不对、原文开头
    static func repairMessage(_ items: [(id: String?, reason: String, raw: String)]) -> String {
        var lines = ["【卡片没画出来】你刚才写的 \(items.count) 个 tapkite 块 TapKite 解析不了，用户看不到\(items.count > 1 ? "这几张卡" : "这张卡")："]
        for (i, it) in items.enumerated() {
            let head = it.raw.replacingOccurrences(of: "\n", with: " ")
            lines.append("\(i + 1). " + (it.id.map { "id: \($0)，" } ?? "") + "原因：\(it.reason)。原文开头：\(head.count > 240 ? String(head.prefix(240)) + "…" : head)")
        }
        lines.append("只把\(items.count > 1 ? "这几张" : "这张")重写一遍：同一个 id，一个 ```tapkite 块里放合法的 JSON（键名和字符串中间不要断行），type 用说明里列的那几种，字段照说明写。不要重报别的卡，文字不用解释，一句都不写也行。")
        return lines.joined(separator: "\n")
    }

    /// 压成一行，超长截断
    fileprivate static func clip(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 去掉句末标点，方便后面接「。」
    fileprivate static func sentence(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = t.last, "。.！!；;，,".contains(last) { t.removeLast() }
        return t
    }

    // MARK: 给 Agent 的说明

    /// 追加进 Agent 的系统提示
    static let agentGuide = """
    【卡片】TapKite 将 ```tapkite 块画成卡片，放在对话旁边单独的一栏。用户可能先看到卡片。

    什么时候用
    - 一句话说得清就用文字。缺信息（发给谁、哪一天）直接问。
    - 日程、邮件、文件、联系人等具体对象，数字对比、流程或结构、选项、清单、步骤、待办及需要用户确认的事都用卡片，不要写成文字里的编号列表或表格。

    怎么回答
    - 一句话说清做了什么，或用户需要做什么。别重复卡片内容。
    - 文字要独立成句，以句号收尾。提及卡片用「旁边的卡片」，不用「下面」「以下」「如下」「见下方卡片」，不要用冒号引出卡片。
    - 调用工具前的话（如「我查一下」）只在过程里显示。工具用完再写结论。
    - 围栏各占一行，首行 ```tapkite，末行 ```，中间只写 JSON 对象或对象数组。
    - 用用户的语言写纯文本，标题几个字，小字一行，不用 Markdown。
    - 同类事项合进一张 list，如今天要回的 3 封邮件，每行一个按钮。

    卡片字段（仅 id 和 type 必填）
    - id：英文短词（cal、reply、flight），同一件事一直用同一个
    - type：event 日程 | object 对象（邮件、文件…）| list 清单 | metric 数字 | draft 草稿 | choice 选项 | confirm 确认 | diff 改动 | view 图（图表、流程、结构，见最后「视图卡」）
    - title 标题；icon 应用的 bundle id（com.apple.mail）或 SF Symbol 名；note 标题旁的小字
    - gist：一句话写这张卡的结果（「8 位里 6 位确认，2 位没回」）。卡片收进清单时只显示标题和这一句，每张卡都写，不要重复标题
    - images：卡片里放图，哪种卡都能带：["/绝对路径/a.png"] 或 [{"src","caption"}]，最多 4 张。src 写本机文件路径；网上的图先下载到本机（写网址的要用户点一下才加载）。
    - event：{"title","date":"2026-11-26","time","place"}（月、日、星期由 TapKite 按 date 算）；status 一行写做了什么，status_warn: true 标成琥珀色
    - object / list：rows: [{"icon","title","sub","actions"}]，最多 3 行；要用户去办的几件（待办、要回的消息），每行带一个办下一步的按钮
    - metric：big 大数字、unit、delta、sub；bars: [{"label","value","base","display"}]，有 base 时单独画出超出的部分，最多 5 根
    - draft：tones: [{"name","text"}]，平时只写一种语气；「插入到 <应用>」「复制」按钮 TapKite 自己加（在输入框上问的插回那个输入框，否则复制），不用写 copy / insert
    - choice：options: [{"title","sub","recommended","preview":{"键":"值"},"actions"}]，最多 3 个，推荐的放第一个；每个选项带一个照它去做的 primary 按钮（do: agent），先备好（邀请、草稿写好）；none_hint 如「都不合适？说一下你想要的」
    - confirm：kv: {"键":"值"}，body 正文摘要，diff；必须带一个同意的 primary 按钮（do: agent，say 写全要做的事），不同意的（改一下、不用了）放它后面
    - diff："原文<del>删掉的</del><ins>加上的</ins>"
    - actions: [{"title","do","style","say","url","text","busy","done"}]。style：primary 主按钮（一张最多一个）、normal、tertiary（只有字：撤销、不用了）；busy、done 是执行中、做完后按钮上的字

    按钮的 do
    - agent：交回给你。用户点了，TapKite 把 say 作为一条消息发给你；你照做，做完用 status 报告。say 写成完整的指令（「把草稿 Re: 分享会 发给 Hanne」）。
    - open：TapKite 打开 url：http(s) 网址、mailto:、message:、存在的文件 / 文件夹（绝对路径或 ~）、「应用程序」里的应用；别的协议不开，脚本和可执行文件只在访达里显示。
    - copy：TapKite 复制 text。insert：把 text 插进用户发起时的输入框（没有输入框时变成复制）；草稿不用写，TapKite 会加。
    - local：TapKite 只记一笔（「先不发」「稍后」），下一轮在【卡片状态】里告诉你。
    - edit：用户要改一下：TapKite 在卡下面开标注框，标注随下一句发给你。

    决策卡和结果卡
    - 要用户动手的是决策卡：choice、confirm，或带 primary 按钮等用户按的卡；也可以写 "need": true。
    - 只告诉用户结果的（建好的日程、存好的草稿）是结果卡：按钮只放打开、撤销这类，不放 primary。
    - 撤不回的事——对外发送、删除、付款、提交——不要先做，也不要在文字里问「要不要我…」：做成 confirm 卡或带 primary 按钮（do: agent）的卡，把对象和内容写清楚，等用户点。能撤销的（加日程、写草稿、改本地文件）直接做，报结果卡，带一个撤销按钮。
    - 用户说「先别发」「先别做」：不做，但照样把做这件事的按钮备好（primary，do: agent，say 写全），用户看完点一下就行。

    例子：挑时间（推荐的放第一个）
    ```tapkite
    {"id":"meet","type":"choice","title":"挑一个时间","icon":"com.apple.iCal","note":"你和 Hanne 都空",
     "options":[
      {"title":"周四 11/26 15:00–15:30","sub":"前后都没会","recommended":true,
       "preview":{"邀请":"聊聊设计工具 · 30 分钟","给":"Hanne"},
       "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","say":"给 Hanne 发周四 11/26 15:00–15:30 的会议邀请","busy":"发送中…","done":"邀请已发出"}]},
      {"title":"周五 11/27 10:00–10:30","sub":"10:30 有站会，会比较赶",
       "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","say":"给 Hanne 发周五 11/27 10:00–10:30 的会议邀请","busy":"发送中…","done":"邀请已发出"}]}],
     "none_hint":"都不合适？说一下你想要的"}
    ```
    例子：发出去之前确认
    ```tapkite
    {"id":"send-mia","type":"confirm","title":"要发出去了，确认一下","icon":"com.apple.mail",
     "kv":{"收件人":"Mia","主题":"City Cycling Guide"},
     "body":"Hi Mia, here’s the English version of the City Cycling Guide…",
     "actions":[{"title":"发送给 Mia","do":"agent","style":"primary","say":"把写好的邮件 City Cycling Guide 发给 Mia","busy":"发送中…","done":"已发送"},
      {"title":"先存草稿","do":"agent","say":"不发了，把这封邮件存进草稿箱"},
      {"title":"不用了","do":"local","style":"tertiary"}]}
    ```
    例子：做完了，报结果
    ```tapkite
    {"id":"cal","type":"event","title":"日历","icon":"com.apple.iCal","note":"刚刚添加",
     "event":{"title":"设计分享会","date":"2026-11-26","time":"19:30–21:00","place":"南山 LandMark Coffee"},
     "status":"已加到「个人」日历 · 提前 15 分钟提醒",
     "actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app"},
      {"title":"撤销","do":"agent","style":"tertiary","say":"删掉刚建的日历事件「设计分享会」","done":"已撤销"}]}
    ```

    更新、撤回、更正（下面这些也都写在 tapkite 块里）
    - 再报同一个 id 就是更新这张卡：整张替换，要写全。
    - 不再成立的撤回：{"op":"drop","id":"cal","why":"组织者取消了周会"}
    - 用户已经拍过板的卡不要再改：报一张新 id 的卡，写 "replaces":"旧 id"，说清变了什么。

    卡片是存档：定下来的事、给过的结果都以卡片为准，卡片要跟着对话走
    - 用户没按按钮、在对话里把一张决策卡定了（说了选哪个、同意、不要）：照做，并写 {"op":"resolve","id":"meet","pick":2,"line":"对话里定的：周五 10:00"}（pick 是选项的序号或标题，不是选项卡不用写），这张卡就记成拍过板；用户说不要了就 drop。别让定过的卡还摆着等用户拍板。
    - 对话里新定的事、新给的结果，原来没有卡的：补一张结果卡记下来（一句闲聊、一个小问题的回答不用）。
    - 结果卡的内容后来变了：重报同一个 id 更新。
    - 这件事办完了、不用再跟了：{"op":"close","id":"deploy","line":"已上线"}，卡片变淡收起来、写「已结束」加这一句，用户还能点开看。内容不对了、作废了、被新卡取代了才用 drop（why 写原因）。

    一次做几件事、出几张卡（每件一张）
    - 动手前，第一个 tapkite 块先写 {"op":"plan","tasks":[{"id":"wx","title":"看天气"},{"id":"fl","title":"订机票"}]}：TapKite 先按它摆好占位，用户马上知道要等哪几件。每件的 id 就是它那张卡的 id。
    - 做完一件就马上写这一件的 tapkite 块，不要等全部做完；只写这一件，报过的不要再写。最后用一句话说整体结论。

    回报
    - 交回给你的事做完了：{"op":"status","id":"reply","ok":true,"line":"已发给 Hanne"}；没做成写 "ok":false，line 写原因。一件一个，id 用【卡片操作】里给的。
    - 一时做不完（放到后台跑了、要等几分钟）：这一轮结束前先报 {"op":"progress","id":"reply","line":"发布中，约 5 分钟"}，卡片就接着转圈、写这一句；真做完了再报 status。
    - 回报指令要写入 tapkite 块。只在文字里说「做完了」「稍后回报」会触发追问「做了吗」。

    用户在卡片上写了标注：消息末尾「标注「标题」：…」几行是写在那几张卡下面的话（可能没有别的话），【卡片标注】给出 id。每条只说它那张卡：要改就重报同一个 id（拍过板的用 replaces），不要了就 drop，只是问就用文字答；没被标注的卡不要动。

    你会收到的几种消息（用户看不见）
    - 【卡片栏】：用户眼前现在还摆着哪些卡（id、标题、类型），上一轮的也算。每次回答前对一遍：这次的回答让哪张的内容不对了，就重报同一个 id 把它整张更新；不再成立、被新卡取代的，用 drop 撤回（新卡换了 id 时尤其要撤旧的）。还成立的不用动，也不要重报。
    - 【卡片没画出来】：你写的某个 tapkite 块 TapKite 解析不了（JSON 不合法、type 不认识、缺 id），用户看不到那张卡。照里面说的把那一张重写一遍，别的不用动。
    - 【卡片操作】：用户点了交回给你的按钮。照做，做过的不要重做，做完一件报一个 status；文字回一句就够。不用重报那张卡，做出了新东西（比如发出的邀请）才报新卡。问「做了吗？」的是 TapKite 没收到你的 status：先去查（发件箱、日历）再决定，做过的不要再做，只回报 status。
    - 【卡片状态】：用户对之前的卡做了什么（没看过、看过、选了、点了、忽略了、撤回了、已过时）。用来决定接下来怎么做（用户已经订了这班，就别再推荐别的）；不要复述，也不要因为它把旧卡再报一遍。
    """
}

// MARK: - 流式提取

/// 边收边拆：feed 累计全文 → 去掉 tapkite 块的正文 + 刚收完的块里的指令。只在主线程（或同一个队列）上用
final class AICardStream {
    /// 上一次的全文
    private var last = ""
    /// 这一段里已经发出指令的完整块数
    private var emitted = 0

    init() {}

    /// 流式中途：没收完的块、末尾半个围栏都藏起来，不发指令
    func feed(_ fullText: String) -> (prose: String, ops: [AICardOp]) { run(fullText, final: false) }

    /// 这一轮结束时最后来一次：Agent 忘了写收尾的 ``` 时，末尾那块也照样解析；末尾的 ` 不再藏
    func finish(_ fullText: String) -> (prose: String, ops: [AICardOp]) { run(fullText, final: true) }

    func reset() { last = ""; emitted = 0 }

    private func run(_ text: String, final: Bool) -> (prose: String, ops: [AICardOp]) {
        // 按字节比：按字符比时，后面接上的组合符号（é 的重音、emoji 的连接符）会让旧文本「不是前缀」，误判成新的一段
        if !text.utf8.starts(with: last.utf8) { emitted = 0 }
        last = text
        let scan = CardScan(text, final: final)
        var ops: [AICardOp] = []
        if scan.blocks.count > emitted {
            for b in scan.blocks[emitted...] { ops += AICardProtocol.parseBlock(b) }
            emitted = scan.blocks.count
        }
        return (scan.prose, ops)
    }
}

/// 把全文切成正文和 tapkite 块。只认 ```tapkite 开头的块（行首；也收「好了：```tapkite」这种写在行尾的），
/// 收尾是单独一行的 ```（也收紧跟在 JSON 后面的「}```」）；其它代码块原样留在正文里，里面的 ```tapkite 也不算
private struct CardScan {
    private(set) var blocks: [String] = []
    private(set) var prose = ""

    private enum Mode {
        case prose
        case code(fence: Character, count: Int)
        case card(start: String.Index, count: Int, head: String, body: String.Index)
    }

    init(_ text: String, final: Bool) {
        var hidden: [Range<String.Index>] = []
        var mode = Mode.prose
        var at = text.startIndex
        while at < text.endIndex {
            // 按字节找换行：比按字符（字素簇）快得多；"\r\n" 的 "\r" 留在行尾，判断围栏时会去掉
            let nl = text.utf8[at...].firstIndex(of: 0x0A)
            let end = nl ?? text.endIndex
            let next = nl.map { text.utf8.index(after: $0) } ?? text.endIndex
            let line = text[at..<end]
            switch mode {
            case .prose:
                if let f = Self.fence(line) {
                    if let head = f.cardHead {
                        mode = .card(start: at, count: f.count, head: head, body: next)
                    } else if nl == nil, !final, f.char == "`", AICardProtocol.fenceTags.contains(where: { $0.hasPrefix(f.info.lowercased()) }) {
                        hidden.append(at..<end)                       // 末尾的 "```" / "```t"：可能正要写成 ```tapkite
                    } else {
                        mode = .code(fence: f.char, count: f.count)
                    }
                } else if let inline = Self.trailingCardFence(line) {
                    mode = .card(start: inline.start, count: inline.count, head: "", body: next)
                } else if nl == nil, !final, let start = Self.partialFence(line) {
                    hidden.append(start..<end)                        // 末尾半个围栏："``"、"好了：```t"
                }
            case .code(let ch, let n):
                if Self.isClosing(line, ch, n) { mode = .prose }
            case .card(let start, let n, let head, let body):
                var cut: String.Index?
                if Self.isClosing(line, "`", n) { cut = at } else if let c = Self.gluedClosing(line, n) { cut = c }
                if let cut {
                    blocks.append(Self.join(head, text[body..<max(body, cut)]))
                    hidden.append(start..<next)
                    mode = .prose
                }
            }
            at = next
        }
        if case .card(let start, _, let head, let body) = mode {
            hidden.append(start..<text.endIndex)                      // 还没收完的块：整块藏起来
            if final {
                let lines = text[body...].split(separator: "\n", omittingEmptySubsequences: false)
                let kept = lines.reversed().drop { $0.allSatisfy { $0 == "`" || $0.isWhitespace } }.reversed()
                blocks.append(Self.join(head, Substring(kept.joined(separator: "\n"))))
            }
        }
        prose = Self.stitch(text, hidden)
    }

    private static func join(_ head: String, _ body: Substring) -> String {
        head.isEmpty ? String(body) : head + "\n" + body
    }

    private struct Fence {
        let char: Character
        let count: Int
        let info: String
        /// ```tapkite 的块：返回写在同一行 tapkite 后面的内容（一般是空的）；不是 tapkite 块返回 nil
        var cardHead: String? {
            guard char == "`" else { return nil }
            let lower = info.lowercased()
            guard let tag = AICardProtocol.fenceTags.first(where: { lower.hasPrefix($0) }) else { return nil }
            let rest = info.dropFirst(tag.count)
            guard rest.first.map({ $0.isWhitespace || $0 == "{" || $0 == "[" }) ?? true else { return nil }
            return rest.trimmingCharacters(in: .whitespaces)
        }
    }

    static func startsCard(_ line: Substring) -> Bool { fence(line)?.cardHead != nil }

    /// 行首的围栏（``` 或 ~~~，至少 3 个；``` 的说明里不能再有 `，否则是行内代码）
    private static func fence(_ line: Substring) -> Fence? {
        let s = line.drop { $0 == " " || $0 == "\t" }
        guard let c = s.first, c == "`" || c == "~" else { return nil }
        let count = s.prefix { $0 == c }.count
        guard count >= 3 else { return nil }
        let info = s.dropFirst(count).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
        if c == "`", info.contains("`") { return nil }
        return Fence(char: c, count: count, info: info)
    }

    /// 收尾：整行只有 ≥ n 个同样的围栏字符
    private static func isClosing(_ line: Substring, _ ch: Character, _ n: Int) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
        return t.count >= n && t.allSatisfy { $0 == ch }
    }

    /// 「}```」：收尾的 ``` 紧跟在 JSON 后面（前面是 } 或 ]，合法 JSON 里这不会出现在字符串中间）
    private static func gluedClosing(_ line: Substring, _ n: Int) -> String.Index? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        let ticks = t.prefix { $0 == "`" }.count
        guard ticks >= n, let last = t.dropFirst(ticks).first(where: { !$0.isWhitespace }), last == "}" || last == "]" else { return nil }
        return t.dropFirst(ticks).startIndex.base     // 反向视图的位置 → 正向：``` 开始的地方
    }

    /// 写在行尾的 ```tapkite（「好了：```tapkite」）：返回 ``` 开始的位置和个数
    private static func trailingCardFence(_ line: Substring) -> (start: String.Index, count: Int)? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        guard let tag = AICardProtocol.fenceTags.first(where: {
            String(t.prefix($0.count).reversed()).lowercased() == $0
        }) else { return nil }
        let before = t.dropFirst(tag.count)
        let ticks = before.prefix { $0 == "`" }.count
        guard ticks >= 3 else { return nil }
        return (before.dropFirst(ticks).startIndex.base, ticks)
    }

    private static let partialTags = Set(AICardProtocol.fenceTags.flatMap { tag in
        (0..<tag.count).map { String(tag.prefix($0).reversed()) }
    })

    /// 末尾还在打的半个围栏：整行是 1~3 个 `，或者行尾是 ``` 加任一标签的前缀。返回要藏的起点
    private static func partialFence(_ line: Substring) -> String.Index? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        for tail in partialTags where String(t.prefix(tail.count)).lowercased() == tail {
            let ticks = t.dropFirst(tail.count).prefix { $0 == "`" }.count
            guard ticks > 0 else { continue }
            let rest = t.dropFirst(tail.count + ticks)
            let wholeLine = rest.allSatisfy { $0 == " " || $0 == "\t" }
            if ticks >= 3 || (wholeLine && tail.isEmpty) { return wholeLine ? line.startIndex : rest.startIndex.base }
        }
        return nil
    }

    /// 去掉藏起来的几段，接缝处的空行收成一个
    private static func stitch(_ text: String, _ hidden: [Range<String.Index>]) -> String {
        guard let first = hidden.first else { return text }
        var out = String(text[..<first.lowerBound])
        softenLeadIn(&out)
        var cursor = first.upperBound
        func add(_ seg: Substring) {
            // 去掉开头的空行（保留第一行有字那行的缩进）
            guard let firstChar = seg.firstIndex(where: { !$0.isWhitespace }) else { return }
            let lineStart = seg[..<firstChar].lastIndex(of: "\n").map { seg.index(after: $0) } ?? seg.startIndex
            trimTrailing(&out)
            if !out.isEmpty { out += "\n\n" }
            out += seg[lineStart...]
        }
        for r in hidden.dropFirst() {
            add(text[cursor..<r.lowerBound])
            softenLeadIn(&out)
            cursor = r.upperBound
        }
        add(text[cursor...])
        trimTrailing(&out)
        return out
    }

    /// 卡片块前面那句话用冒号收尾（「还要补下面三件事：」）：卡片不在这句话下面，在旁边那一栏，冒号后面什么都没有 → 换成句号
    private static func softenLeadIn(_ s: inout String) {
        trimTrailing(&s)
        guard let c = s.last, c == "：" || c == ":" else { return }
        // 「时间：」「http:」这种不是一句话的不动：冒号前面得是一句正经的话（那一行至少 6 个字）
        let line = s[(s.lastIndex(of: "\n").map { s.index(after: $0) } ?? s.startIndex)...]
        guard line.count >= 6 else { return }
        s.removeLast()
        s += c == "：" ? "。" : "."
    }

    private static func trimTrailing(_ s: inout String) {
        while let c = s.last, c.isWhitespace { s.removeLast() }
    }
}

// MARK: - 账本

/// 用户对卡片做了什么：下一轮开头带给 Agent（【卡片状态】），它就不用把前面的再说一遍。
/// 只报上次报过之后变了的卡；一张卡几十个字
final class AICardLedger {
    /// 每张卡上次报的那句
    private var reported: [String: String] = [:]

    init() {}

    /// 有变化返回「【卡片状态】cal「日历」：看过；meet「挑一个时间」：选了「周四 15:00」。」，没变化返回 nil
    func report(_ cards: [(AICard, AICardState)]) -> String? {
        var parts: [String] = []
        for (card, st) in cards {
            let p = Self.describe(card, st)
            guard reported[card.id] != p else { continue }
            reported[card.id] = p
            let t = AICardProtocol.clip(card.title.isEmpty ? card.plainText : card.title, 12)
            parts.append(card.id + (t.isEmpty ? "" : "「\(t)」") + "：" + p)
        }
        return parts.isEmpty ? nil : "【卡片状态】" + parts.joined(separator: "；") + "。"
    }

    /// 新对话：从头记
    func reset() { reported.removeAll() }

    /// 卡片栏里现在还摆着哪些卡（每次接着问都带全，不只是变了的）：Agent 才知道这一轮的回答要不要更新 / 撤回前面的。
    /// 【卡片状态】只报变化，用户没碰过的旧卡它就再也看不到；上一轮的卡又会带到这一轮接着摆着，内容过时了也没人改。
    /// 「【卡片栏】现在摆着 2 张：std「新评分标准」（view）、team「做成两套标准」（list，等用户拍板）。」；没有卡返回 nil
    static func inventory(_ cards: [(AICard, AICardState)]) -> String? {
        let items = cards.filter { $0.1.dropped == nil && !$0.1.stale && !$0.1.ignored && !$0.1.ended }.map { c, st -> String in
            let t = AICardProtocol.clip(c.title.isEmpty ? c.plainText : c.title, 16)
            let waiting = c.isDecision && !st.isDecided && st.busy.isEmpty
            return c.id + (t.isEmpty ? "" : "「\(t)」") + "（" + c.type.rawValue + (waiting ? "，等用户拍板" : "") + "）"
        }
        guard !items.isEmpty else { return nil }
        return "【卡片栏】现在摆着 \(items.count) 张：" + items.joined(separator: "、") + "。"
    }

    /// 一张卡在用户那边到哪一步了：没看过 / 看过 v<n> / 选了「…」 / 点了「…」 / 撤回了 / 用户点了忽略 / 已过时；
    /// 用户正在看旧版、新版或撤回还没换上的，后面再说一句
    static func describe(_ c: AICard, _ st: AICardState) -> String {
        var s = describeBase(c, st)
        if st.canvasLimited { s += "（一次最多 1 张画布：这张没画，只显示了 alt）" } else if let n = st.canvasNote, st.dropped == nil { s += "（\(n)）" }
        if st.pendingDrop != nil { return s + "（撤回还没收起：用户正在看这张）" }
        if st.pendingCard != nil { return s + "（新版还没换上：用户正在看旧的）" }
        return s
    }

    private static func describeBase(_ c: AICard, _ st: AICardState) -> String {
        func clip(_ s: String, _ n: Int) -> String { AICardProtocol.clip(s, n) }
        if st.dropped != nil { return st.removed ? "撤回了（用户没看过）" : "撤回了" }
        if st.ended, !st.stale { return "已结束（收起来了）" }
        if st.ignored, !c.isDecision { return "用户关掉了这张卡（收起来了；内容有更新、需要他再看时重新 put 同一个 id）" }
        if st.ignored { return "用户点了忽略（没拍板，这张关掉了；别再催，要做什么等用户说）" }
        let picked: (action: Int, option: AICardOption)? = st.picked.flatMap { p in
            c.options.indices.contains(p.option) ? (p.action, c.options[p.option]) : nil
        }
        let clickedKeys = st.done.sorted() + st.busy.subtracting(st.done).sorted() + (st.failedKey.map { st.done.contains($0) || st.busy.contains($0) ? [] : [$0] } ?? [])
        let clicked = clickedKeys.compactMap { c.action(for: $0)?.title }.map { clip($0, 12) }
        if st.stale {
            if let pk = picked { return "已过时（当时选了「\(clip(pk.option.title, 24))」）" }
            return clicked.isEmpty ? "已过时" : "已过时（当时点了「\(clicked.joined(separator: "」「"))」）"
        }
        var s: String
        if let pk = picked {
            let o = pk.option
            s = "选了「\(clip(o.title, 24))」"
            if o.actions.count > 1, o.actions.indices.contains(pk.action) { s += "→「\(clip(o.actions[pk.action].title, 12))」" }
        } else if !clickedKeys.isEmpty || st.failed != nil {
            s = clicked.isEmpty ? "点了按钮" : "点了「" + clicked.joined(separator: "」「") + "」"
        } else if st.talked {
            return "看过、没按按钮，之后直接在对话里说了话（TapKite 先不催他拍板了。他说的是在回应这张：照办，并把这张 resolve / 更新 / drop；说的是别的事、这张还要他拍板：把这张原样再报一遍，TapKite 就重新提醒他）"
        } else if st.seenVersion <= 0 {
            return "没看过"
        } else if st.seenVersion < st.version {
            return "看过 v\(st.seenVersion)，v\(st.version) 还没看"
        } else {
            return st.version > 1 ? "看过 v\(st.version)" : "看过"
        }
        if !st.busy.isEmpty {
            s += "，在办"
        } else if let f = st.failed {
            s += "，没成功（\(clip(f, 16))）"
        } else if let u = st.usedLine.map({ clip($0, 16) }), !u.isEmpty, !s.contains(u) {
            s += "（\(u)）"
        }
        return s
    }
}

// MARK: - 宽容的 JSON

/// 自己解析 JSON：保留键的顺序（kv / preview 写成对象时按 Agent 写的顺序显示，JSONSerialization 会打乱），
/// 顺带收下 Agent 常见的小毛病：尾逗号、// 和 /* */ 注释、字符串里直接换行、单引号、键不加引号、几个值挨着写
fileprivate enum CardJSON {
    case object([(key: String, value: CardJSON)])
    case array([CardJSON])
    case string(String)
    case number(Double, raw: String)
    case bool(Bool)
    case null

    /// 按键名取值：大小写、下划线、连字符都不管（status_warn = statusWarn）；null 当没写；几个别名按顺序找
    subscript(_ names: String...) -> CardJSON? {
        guard case .object(let pairs) = self else { return nil }
        for n in names {
            let k = Self.norm(n)
            guard let v = pairs.first(where: { Self.norm($0.key) == k })?.value else { continue }
            if case .null = v { continue }
            return v
        }
        return nil
    }

    /// 键名里混进来的空白、换行也不算（流式中间被插过空行的 "rows\n\n" 还认得出是 rows）
    static func norm(_ s: String) -> String { s.lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace } }

    /// 字符串（去掉首尾空白，空的算没写）或数字的原文
    var text: String? {
        switch self {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .number(_, let raw): return raw
        default: return nil
        }
    }

    /// 数字，或字符串里的第一个数（"¥35.4 万" → 35.4，"1,280" → 1280）
    var number: Double? {
        switch self {
        case .number(let d, _): return d
        case .string(let s):
            let t = s.replacingOccurrences(of: ",", with: "")
            return t.range(of: "-?[0-9]+(\\.[0-9]+)?", options: .regularExpression).flatMap { Double(t[$0]) }
        default: return nil
        }
    }

    var flag: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let d, _): return d != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "y", "1", "是", "对": return true
            case "false", "no", "n", "0", "否", "不": return false
            default: return nil
            }
        default: return nil
        }
    }

    var list: [CardJSON]? { if case .array(let a) = self { return a } else { return nil } }

    var isObject: Bool { if case .object = self { return true } else { return false } }

    /// 转成 JSONSerialization 的样子（给 AIViewSpec.parse）：对象 → [String: Any]（不保序），所以 kv 写成对象时转成 [[键, 值]] 保住顺序
    func viewObject(parentKey: String? = nil) -> Any {
        switch self {
        case .object(let pairs):
            if let k = parentKey, ["kv", "fields", "pairs", "details", "facts"].contains(Self.norm(k)) {
                return pairs.map { [$0.key, $0.value.viewObject()] as [Any] }
            }
            var d: [String: Any] = [:]
            for p in pairs where d[p.key] == nil { d[p.key] = p.value.viewObject(parentKey: p.key) }
            return d
        case .array(let items): return items.map { $0.viewObject() }
        case .string(let s): return s
        case .number(let n, _): return NSNumber(value: n)
        case .bool(let b): return NSNumber(value: b)
        case .null: return NSNull()
        }
    }

    /// 紧凑的 JSON 文本（.invalid 里放原文用）
    var compact: String {
        switch self {
        case .object(let pairs): return "{" + pairs.map { Self.quote($0.key) + ":" + $0.value.compact }.joined(separator: ",") + "}"
        case .array(let items): return "[" + items.map(\.compact).joined(separator: ",") + "]"
        case .string(let s): return Self.quote(s)
        case .number(_, let raw): return raw
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}

fileprivate struct CardJSONParser {
    private struct Failure: Error { let message: String }

    private let b: [UInt8]
    private var i = 0

    private init(_ text: String) { b = Array(text.utf8) }

    /// 解析整块：可能是一个值，也可能几个值挨着写（中间空白或逗号）。中途出错时返回已经解析出来的，和出错那段的原文
    static func parseAll(_ text: String) -> (values: [CardJSON], failure: (raw: String, message: String)?) {
        var p = CardJSONParser(text)
        var values: [CardJSON] = []
        p.skipSpace()
        while p.i < p.b.count {
            let start = p.i
            do {
                values.append(try p.value(depth: 0))
            } catch let f as Failure {
                return (values, (String(decoding: p.b[start...], as: UTF8.self), f.message))
            } catch {
                return (values, (String(decoding: p.b[start...], as: UTF8.self), "\(error)"))
            }
            p.skipSpace()
            while p.i < p.b.count, p.b[p.i] == UInt8(ascii: ",") { p.i += 1; p.skipSpace() }
        }
        return (values, nil)
    }

    private func fail(_ what: String) -> Failure {
        let line = b[..<min(i, b.count)].reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
        return Failure(message: "第 \(line) 行：\(what)")
    }

    private mutating func skipSpace() {
        while i < b.count {
            switch b[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            case 0xEF where i + 2 < b.count && b[i + 1] == 0xBB && b[i + 2] == 0xBF: i += 3   // BOM
            case UInt8(ascii: "/") where i + 1 < b.count && b[i + 1] == UInt8(ascii: "/"):
                while i < b.count, b[i] != 0x0A { i += 1 }
            case UInt8(ascii: "/") where i + 1 < b.count && b[i + 1] == UInt8(ascii: "*"):
                i += 2
                while i + 1 < b.count, !(b[i] == UInt8(ascii: "*") && b[i + 1] == UInt8(ascii: "/")) { i += 1 }
                i = min(i + 2, b.count)
            default: return
            }
        }
    }

    private mutating func value(depth: Int) throws -> CardJSON {
        guard depth < 64 else { throw fail("嵌套太深") }
        skipSpace()
        guard i < b.count else { throw fail("JSON 不完整") }
        switch b[i] {
        case UInt8(ascii: "{"): return try object(depth)
        case UInt8(ascii: "["): return try array(depth)
        case UInt8(ascii: "\""), UInt8(ascii: "'"): return .string(try string())
        case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "0")...UInt8(ascii: "9"): return try number()
        default:
            let w = word()
            switch w {
            case "": throw fail("看不懂的字符「\(String(decoding: b[i..<min(i + 4, b.count)], as: UTF8.self))」")
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: return .string(w)          // 没加引号的值（{"do": agent}）
            }
        }
    }

    private mutating func object(_ depth: Int) throws -> CardJSON {
        i += 1
        var pairs: [(key: String, value: CardJSON)] = []
        while true {
            skipSpace()
            guard i < b.count else { throw fail("缺少 }") }
            if b[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }          // 多余的逗号
            let key: String
            if b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") { key = try string() } else { key = word() }
            guard !key.isEmpty else { throw fail("这里应该是键名") }
            skipSpace()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { throw fail("「\(key)」后面缺少冒号") }
            i += 1
            pairs.append((key, try value(depth: depth + 1)))
            skipSpace()
            guard i < b.count else { throw fail("缺少 }") }
            if b[i] == UInt8(ascii: ",") { i += 1 } else if b[i] != UInt8(ascii: "}") { throw fail("「\(key)」的值后面缺少逗号或 }") }
        }
    }

    private mutating func array(_ depth: Int) throws -> CardJSON {
        i += 1
        var items: [CardJSON] = []
        while true {
            skipSpace()
            guard i < b.count else { throw fail("缺少 ]") }
            if b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            items.append(try value(depth: depth + 1))
            skipSpace()
            guard i < b.count else { throw fail("缺少 ]") }
            if b[i] == UInt8(ascii: ",") { i += 1 } else if b[i] != UInt8(ascii: "]") { throw fail("数组里缺少逗号或 ]") }
        }
    }

    private mutating func string() throws -> String {
        let q = b[i]
        i += 1
        var buf: [UInt8] = []
        while i < b.count {
            let c = b[i]
            i += 1
            if c == q { return String(decoding: buf, as: UTF8.self) }
            guard c == UInt8(ascii: "\\") else { buf.append(c); continue }   // 直接换行的也原样收下
            guard i < b.count else { break }
            let e = b[i]
            i += 1
            switch e {
            case UInt8(ascii: "n"): buf.append(0x0A)
            case UInt8(ascii: "t"): buf.append(0x09)
            case UInt8(ascii: "r"): buf.append(0x0D)
            case UInt8(ascii: "b"): buf.append(0x08)
            case UInt8(ascii: "f"): buf.append(0x0C)
            case UInt8(ascii: "u"):
                guard var v = hex4() else { throw fail("\\u 后面要有 4 位十六进制") }
                if (0xD800...0xDBFF).contains(v), i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                    let save = i
                    i += 2
                    if let lo = hex4(), (0xDC00...0xDFFF).contains(lo) { v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00) } else { i = save }
                }
                buf.append(contentsOf: Array(String(Character(Unicode.Scalar(v) ?? "\u{FFFD}")).utf8))
            default: buf.append(e)          // \" \\ \/ \' 和不认识的转义：照原样
            }
        }
        throw fail("字符串缺少结束的引号")
    }

    private mutating func hex4() -> UInt32? {
        guard i + 4 <= b.count, let v = UInt32(String(decoding: b[i..<i + 4], as: UTF8.self), radix: 16) else { return nil }
        i += 4
        return v
    }

    private mutating func number() throws -> CardJSON {
        let start = i
        i += 1
        while i < b.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b[i]) || [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"), UInt8(ascii: "+"), UInt8(ascii: "-")].contains(b[i]) { i += 1 }
        let raw = String(decoding: b[start..<i], as: UTF8.self)
        guard let d = Double(raw) else { throw fail("看不懂的数字「\(raw)」") }
        return .number(d, raw: raw.hasPrefix("+") ? String(raw.dropFirst()) : raw)
    }

    /// 不加引号的词：键名或 true / false / null
    private mutating func word() -> String {
        let start = i
        while i < b.count, b[i] >= 0x80 || b[i] == UInt8(ascii: "_") || b[i] == UInt8(ascii: "$") || b[i] == UInt8(ascii: "-")
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b[i]) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b[i])
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b[i]) { i += 1 }
        return String(decoding: b[start..<i], as: UTF8.self)
    }
}

// MARK: - TapKite 自己给的撤销地址

extension AICardProtocol {
    /// 「不用了」点错了的撤销：tapkite://undismiss/<对话 id>。不写在 Agent 的卡上 ——「不用了」办成以后由 main.swift 作为撤销地址交给卡片
    /// （AICardLinkOutcome.done 的 undo），用户点那一行的「撤销」时再交回 main.swift，去掉 MemoryDream 里这件的「不再提醒」
    static func undismissLink(_ id: UUID) -> String { "tapkite://undismiss/" + id.uuidString }
    static func undismissID(fromLink raw: String?) -> UUID? { linkID(raw, host: "undismiss") }
}

// MARK: - 照卡片外壳的规矩重放一份对话记录：最终生效的那组卡、各自的状态、属于第几轮

/// 卡片外壳从记录重新打开一份对话（AgentConversations.continueConversation）时一轮一轮回放：每句用户的话开一轮、带上上一轮还在栏里的卡；
/// 每段回答的 tapkite 块按 id 落到卡上（拍过板的又被更新 → 旧的过时、追加更正卡 id-fix，之后这一轮再报旧 id 就是更正卡）；
/// 进下一轮之前把记录里的卡片状态放回去（拍没拍过板决定下一轮同 id 的更新要不要出更正卡、哪些卡带过去）。
/// 一轮进行中你点了按钮、Agent 回报又更新了那张卡的：点的按钮这时还没放回去，照记录里记的「被哪张更正卡顶掉、第几次 put 之后」照样出更正卡
/// （recordedFix；以前这里和外壳都是原地换，重新打开后更正卡没了、原来那张标着「已过时」）。
/// 只凭记录画卡的地方（设置页的日报、AICardSet）要的卡和外壳重放出来的是同一套：这里是同一套规矩的纯数据版本（不依赖 AppKit），
/// 每一轮的卡片 id、先后、状态和外壳重放出来的一致（replay 取最后一轮的卡片栏；设置页的日报用 collect，每一轮还在的卡都算）。
/// 外壳里几条判断直接调这里（acted、isLive、fixID、carryPick、leftBehind、backInto），两边不会各改各的。
/// 外壳里只跟眼前有关的分支（指针在卡上时先挂着不换、画布离屏自检、一摞里撤销期、交回 Agent 在等的回报）重放时走不到，这里不管
enum AICardReplay {
    /// 记录里的一句：用户的话（开一轮），或者一段回答（原文，带 tapkite 块）
    struct Turn {
        var user: Bool
        var text: String
        /// 用户这一句是插话（上一段回答还在跑时说的）：不另开一轮，后面的回答接在同一轮里
        var interject: Bool
        init(user: Bool, text: String, interject: Bool = false) { self.user = user; self.text = text; self.interject = interject }
    }

    struct Result: Equatable {
        /// 卡片栏里的卡（replay：最后一轮的；collect：每一轮还在的），按卡片栏的先后：没拍的决策卡（叠成一摞的那几张排在单独的后面、摞里确认类在前），再是结果卡；
        /// 撤回的、过时的、结束了的、关掉了的结果卡、拍过板的决策卡（「用过的」）不在里面
        var cards: [AICard] = []
        /// 这些卡的状态（按卡片 id；什么都没做过的不在里面）
        var records: [String: AICardStateRecord] = [:]
        /// 这些卡在记录里是第几轮的（AICardSet.storing 写回时用）
        var rounds: [String: Int] = [:]
    }

    /// 一轮里和卡片有关的那几样（外壳 AgentShellRound 的子集）
    final class Round {
        var order: [String] = []
        var carried: [String] = []
        var cards: [String: AICard] = [:]
        var states: [String: AICardState] = [:]
        var alias: [String: String] = [:]
        /// 这一轮回答里落了卡的先后（一次回复最多 1 张画布按它算；重放时一轮只有一段回答）
        var segment: [String] = []
        var allIDs: [String] { order + carried }
        func resolve(_ id: String) -> String {
            var cur = id, n = 0
            while let next = alias[cur], next != cur, n < 8 { cur = next; n += 1 }
            return cur
        }
    }

    /// 你打字开的一轮最多带几张过去（点卡片按钮另开的、Agent 自己开的一轮全部带过去，见 carryPick）
    static let carryMax = 8

    /// 拍过板了（再报同 id 要出更正卡、撤回只标过时）：过时的、按过会执行的按钮的（含在办、用完）、一摞里待发的
    static func acted(_ st: AICardState) -> Bool { st.stale || st.isActed || st.deckPending != nil }

    /// 还在卡片栏里（没撤回、没过时、没关掉、没结束）
    static func isLive(_ st: AICardState) -> Bool { st.dropped == nil && !st.stale && !st.ignored && !st.ended }

    /// 更正卡的 id：id-fix，已经有了就 id-fix2、id-fix3……
    static func fixID(_ id: String, taken: (String) -> Bool) -> String {
        var fix = id + "-fix", n = 1
        while taken(fix) { n += 1; fix = id + "-fix\(n)" }
        return fix
    }

    /// 带到下一轮的卡（ids：上一轮的卡，已经去掉了权限确认卡和一摞里「处理过」的那几行）：还在栏里的结果卡（关掉了的不带）、
    /// 还没拍的决策卡（正在办的也带：新一轮里照样看得见它在转圈），决策卡优先。
    /// all = 这一轮不是你打字开的（卡片上点按钮另开的、Agent 自己开的，notSaidByUser）：没换话题，全部带过去 —— 以前一律最多 8 张，
    /// 卡多的日报点一下「采用」，排在最后的「记忆的改动」「这一轮整理」就掉进了「往前 N 轮」。你打字开的照旧最多 carryMax 张，
    /// 留下的几张卡片栏里写「还有 N 张留在上一轮」、点了拿回来（leftBehind / backInto）
    static func carryPick(_ ids: [String], all: Bool = false, card: (String) -> AICard?, state: (String) -> AICardState?) -> [String] {
        var decisions: [String] = [], results: [String] = []
        for id in ids {
            guard let c = card(id), let st = state(id), st.dropped == nil, !st.stale, !st.ended else { continue }
            if c.isDecision { if st.usedAt == nil || !st.busy.isEmpty { decisions.append(id) } } else if !st.ignored { results.append(id) }
        }
        let picked = decisions + results
        return all ? picked : Array(picked.prefix(carryMax))
    }

    /// 你打字开的一轮没带过来的几张（上一轮还能带的、这一轮里没有的；先后同 carryPick）：卡片栏写「还有 N 张留在上一轮」，点了拿回来。
    /// ids：上一轮的卡（去掉权限确认卡和「处理过」的那几行，同 carryPick）；has：这一轮里有没有这张
    static func leftBehind(_ ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?, has: (String) -> Bool) -> [String] {
        carryPick(ids, all: true, card: card, state: state).filter { !has($0) }
    }

    /// 开第 index 轮时要拿回来的卡（AICardState.broughtBack 记着这一轮）：更早的轮里、这一轮还没有的，同一张取最近那轮的；
    /// 决策卡在前，再按所在的轮（早的在前）、在那一轮里的先后 —— 都是从上一轮拿回来的（卡片栏那一行）时，和点「拿回来」时 leftBehind
    /// 给的先后一样。拿回来的不看还能不能带：当时就在这一轮里（和带过来的一样，之后用过、关掉了也留在这一轮）。
    /// rounds：从第 0 轮起，每轮的卡片 id（allIDs）和按 id 取卡、取状态
    static func backInto(_ index: Int, rounds: [(ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?)],
                         has: (String) -> Bool) -> [(id: String, card: AICard, state: AICardState)] {
        typealias Hit = (id: String, card: AICard, state: AICardState, round: Int, pos: Int)
        var seen: Set<String> = [], hits: [Hit] = []
        for (ri, r) in rounds.enumerated().reversed() {
            for (pos, id) in r.ids.enumerated() where !seen.contains(id) {
                guard let c = r.card(id), let st = r.state(id) else { continue }
                seen.insert(id)
                if st.broughtBack.contains(index), !has(id) { hits.append((id, c, st, ri, pos)) }
            }
        }
        let sorted = hits.sorted { ($0.round, $0.pos) < ($1.round, $1.pos) }
        return (sorted.filter { $0.card.isDecision } + sorted.filter { !$0.card.isDecision }).map { (id: $0.id, card: $0.card, state: $0.state) }
    }

    /// 能叠进一摞的（外壳 deckEligible 去掉只在眼前才有的几条）
    static func deckEligible(_ c: AICard, _ st: AICardState) -> Bool {
        guard c.isDecision, !st.ignored, !st.talked, st.usedAt == nil, st.dropped == nil, !st.stale, !st.removed,
              st.failed == nil, st.retryNote == nil else { return false }
        for k in st.busy.union(st.done) { if let a = c.action(for: k), c.usesUp(k, a) { return false } }
        return true
    }

    /// 重放到第 round 轮、id 这张卡又被报了一版（不是原样），重放出来它还没拍过板 —— 你在卡上点的按钮记在卡片状态里，要到进下一轮之前才放回去，
    /// 一轮进行中点了按钮、Agent 回报又更新了这张卡的，当时在对话卡片里是「拍过板 → 旧的过时、追加更正卡」。问记录当时是不是这样，
    /// 是就返回更正卡的 id（nil = 不是，照常原地换）。外壳从记录重新打开（AgentCard.replay）和这里的 rounds 都调它：
    /// - 新记录记着这张卡「被哪张更正卡顶掉、那时落过几次 put」（AICardStateRecord.fixedBy / fixedAfter）：重放到同一次 put 才出，id 照记的（被占了照常取下一个）
    /// - 旧记录没记这两样：这张卡最后是拍过板（按过、用过）、过时了、又不是撤回标的过时（没有 staleNote），记录里也没有哪张卡写着
    ///   replaces 它（replaced：那样过时是 Agent 自己顶掉的）→ 当成这一版到的时候已经拍过板（关掉前看到的就是更正卡）
    static func recordedFix(_ rec: AICardStateRecord?, id: String, puts: Int, replaced: Bool, taken: (String) -> Bool) -> String? {
        guard let rec else { return nil }
        if let fix = rec.fixedBy {
            guard (rec.fixedAfter ?? 0) == puts else { return nil }
            return taken(fix) ? fixID(id, taken: taken) : fix
        }
        guard rec.fixedAfter == nil, rec.stale == true, rec.staleNote == nil, !replaced else { return nil }
        let acted = rec.done?.isEmpty == false || rec.pickedOption != nil || rec.usedAt != nil || rec.links?.values.contains { $0.kind != .failed } == true
        return acted ? fixID(id, taken: taken) : nil
    }

    /// 卡片上点按钮另开的那一轮的问题（外壳 AgentCardShell.actionLabel 用它；记进对话记录也是这一句）
    static func actionLabel(card: String, action: String) -> String {
        card.isEmpty ? "在卡片上点了「\(action)」" : "在卡片「\(card)」上点了「\(action)」"
    }

    /// 记录里这句「用户的话」其实不是用户开口说的：卡片上点按钮另开的一轮（actionLabel）、Agent 自己开的一轮
    /// （后台的东西跑完了，AskPrompt.autonomousQuestion）、自动任务接进同一份对话的一轮（UnattendedRun.roundQuestion）、
    /// 自动任务发回建它的那份对话的一轮 / 插话（UnattendedRun.originEvent）。外壳当时开这一轮不算「你直接说了话」—— 眼前看过没拍的决策卡不因此变成不再催
    /// （markTalked）—— 重放时照样不算，不然重新打开 / 设置页里那几张会少算等你拍板的
    static func notSaidByUser(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("在卡片"), t.contains("上点了「"), t.hasSuffix("」") { return true }
        if t.hasPrefix("后台的「"), t.hasSuffix("跑完了") || t.hasSuffix("被停掉了") || t.contains("」没跑成") { return true }
        // 自动任务接进同一份对话的一轮（UnattendedRun.roundQuestion）
        if t.hasPrefix("自动任务又跑了一次") { return true }
        // 自动任务发回建它的那份对话的一轮 / 插话（UnattendedRun.originEvent）
        if t.hasPrefix("自动任务有新情况：") || t.hasPrefix("自动任务到点了：") { return true }
        return t.hasPrefix("后台任务有结果了")
    }

    /// 记录里被别的卡写着 replaces 的那几个 id（Agent 自己顶掉的：旧记录推更正卡时不算，见 recordedFix）。
    /// 先按字面找「replaces」，没有就不解析
    static func replacedIDs(_ texts: [String]) -> Set<String> {
        var out: Set<String> = []
        for t in texts where t.contains("\"replaces\"") {
            for op in AICardStream().finish(t).ops { if case .put(let c) = op, let r = c.replaces { out.insert(r) } }
        }
        return out
    }

    /// 原文里写完了的 ```tapkite 块（整块原样，含围栏）
    static func tapkiteBlocks(in raw: String) -> [String] {
        var out: [String] = [], cur: [Substring]?
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if var c = cur {
                c.append(line)
                if t == "```" { out.append(c.joined(separator: "\n")); cur = nil } else { cur = c }
            } else if CardScan.startsCard(line) {
                cur = [line]
            }
        }
        return out
    }

    /// 插话后面那段回答，放回同一轮时只要新的部分。记录里每段回答存的是「这一轮到那时为止全部的 tapkite 块」（外壳 restorableReply 是累计的），
    /// 插话前那一段已经放过一遍：前面和上一段一样的那几块去掉，只留正文和后来多出来的块 —— 不然同一轮里一块放好几遍，
    /// 再存的时候又按段累计一次，记录越存越大
    static func increment(_ raw: String, after previous: String) -> String {
        let old = tapkiteBlocks(in: previous), cur = tapkiteBlocks(in: raw)
        var n = 0
        while n < old.count, n < cur.count, old[n] == cur[n] { n += 1 }
        guard n > 0 else { return raw }
        var prose = raw
        for b in cur { if let r = prose.range(of: b) { prose.removeSubrange(r) } }
        return ([prose.trimmingCharacters(in: .whitespacesAndNewlines)] + cur.dropFirst(n)).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 从对话记录里还原的轮次（外壳重放完的样子），给要看「往前 N 轮」的地方用；一般用 replay
    static func rounds(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date = Date()) -> [Round] {
        var rounds = [Round()]          // 卡片打开时就有第 0 轮（首问）
        let stream = AICardStream()
        var first = true
        let replaced = replacedIDs(turns.filter { !$0.user }.map(\.text))
        // 一轮里拍过板后又被更新的卡：问记录当时有没有出更正卡
        let fix: (Int, String, AICardState, Round) -> String? = { i, id, st, r in
            recordedFix(records["\(i)/\(id)"], id: id, puts: st.puts, replaced: replaced.contains(id), taken: { r.cards[$0] != nil })
        }
        // 带过来的卡每轮各记一份、本来是同一个状态，记得一样；万一不一样（手改过的记录），按轮次从前往后放、后面的轮算数，结果不随字典的顺序变
        let keyed: [(round: Int, id: String, rec: AICardStateRecord)] = records.compactMap { key, rec in
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]) else { return nil }
            return (i, String(parts[1]), rec)
        }.sorted { ($0.round, $0.id) < ($1.round, $1.id) }
        func restore() {
            for k in keyed where rounds.indices.contains(k.round) {
                if let st = rounds[k.round].states[k.id] { k.rec.apply(to: st) }
            }
            for r in rounds { for st in r.states.values { _ = st.markSeen(); st.arrivedLive = false } }
        }
        // 这一轮里上一段回答的原文、下一段是不是接在插话后面（接在插话后面的只放新的部分，见 increment）
        var lastReply: String?, afterInterject = false
        for t in turns {
            if t.user {
                // 首问打开卡片时已放好；之后每句先放回做过的事，再开新一轮（空的一句不开）
                if first { first = false; continue }
                restore()
                guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let prev = rounds.last else { continue }
                // 插话：还是同一轮（卡片都在、不挑 8 张），只是你开口说了话；后面那段回答从头累计（外壳 interject → startSegment）
                if t.interject {
                    markTalked(prev)
                    stream.reset()
                    afterInterject = true
                    continue
                }
                lastReply = nil
                afterInterject = false
                // 点按钮另开的、Agent 自己开的一轮不算你开口说了话，卡也全部带过去（没换话题）
                let notSaid = notSaidByUser(t.text)
                if !notSaid { markTalked(prev) }
                let r = Round()
                r.carried = carryPick(prev.allIDs, all: notSaid, card: { prev.cards[$0] }, state: { prev.states[$0] })
                for id in r.carried { r.cards[id] = prev.cards[id]; r.states[id] = prev.states[id] }
                // 你后来拿回到这一轮的（「还有 N 张留在上一轮 · 拿回来」）
                for b in backInto(rounds.count, rounds: rounds.map { x in (x.allIDs, { x.cards[$0] }, { x.states[$0] }) }, has: { r.cards[$0] != nil }) {
                    r.carried.append(b.id); r.cards[b.id] = b.card; r.states[b.id] = b.state
                }
                rounds.append(r)
                stream.reset()
                continue
            }
            let i = rounds.count - 1
            let text = afterInterject ? lastReply.map { increment(t.text, after: $0) } ?? t.text : t.text
            lastReply = t.text
            afterInterject = false
            apply(stream.feed(text).ops, rounds: rounds, now: now) { id, st, r in fix(i, id, st, r) }
        }
        restore()
        return rounds
    }

    /// 重放一份记录（turns 按记录的先后；states：记录里的卡片状态，键「第几轮/卡片 id」），取出最后一轮卡片栏里的那组卡
    static func replay(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date = Date()) -> Result {
        let rounds = rounds(turns, states: records, now: now)
        guard let last = rounds.last else { return Result() }
        return pack(last.allIDs, card: { last.cards[$0] }, state: { last.states[$0] }, round: { _ in rounds.count - 1 })
    }

    /// 一份记录里所有还在的卡（设置页的日报：那份日报固定的家）。对话卡片是「现在在聊什么」，你打字开的一轮最多带 carryMax 张，
    /// 留下的进「往前 N 轮」；设置页没有换话题这回事，在对话里多问两句、回到设置页日报不能少几张。所以不只取最后一轮：
    /// 每一轮出现过的卡都算，同一张取最近出现的那一轮（最新的那版、那时的状态，写回也写那一轮）；排在第一次出现的位置。
    /// 还在栏里的才算（撤回的、过时的、关掉了的、结束了的不算，同 replay），先后照卡片栏的规矩（没拍的决策卡、一摞、再是结果卡）。
    /// 后来被别的卡顶掉的不算：别的卡写着 replaces 它，或者后面某一轮出了同标题的卡（换轮时同标题换掉带过来的那张，外壳也是这么认的）
    static func collect(_ turns: [Turn], states records: [String: AICardStateRecord], now: Date = Date()) -> Result {
        let rounds = rounds(turns, states: records, now: now)
        var order: [String] = [], home: [String: Int] = [:]
        for (i, r) in rounds.enumerated() {
            for id in r.allIDs where r.cards[id] != nil {
                if home[id] == nil { order.append(id) }
                home[id] = i
            }
        }
        func card(_ id: String) -> AICard? { home[id].flatMap { rounds[$0].cards[id] } }
        // 现在这一版是第几轮到的：带过来的和上一轮是同一个状态，往前找到最早那轮（换轮后同 id 又报了一张新的，从那一轮算）
        var born: [String: Int] = [:]
        for id in order {
            guard let h = home[id], let st = rounds[h].states[id] else { continue }
            var b = h
            while b > 0, rounds[b - 1].states[id] === st { b -= 1 }
            born[id] = b
        }
        // 顶掉它的那张要在它最后出现之后才到（同一轮里顶掉的本来就过时了；同一轮里本来就同标题的两张、一张带过去一张留下，不算顶掉）
        func supersedes(_ o: String, _ id: String) -> Bool { o != id && (born[o] ?? 0) > (home[id] ?? 0) }
        let kept = order.filter { id in
            guard let c = card(id) else { return false }
            if order.contains(where: { o in supersedes(o, id) && card(o)?.replaces == id }) { return false }
            guard !c.title.isEmpty else { return true }
            return !order.contains { o in supersedes(o, id) && card(o)?.title == c.title }
        }
        return pack(kept, card: card, state: { id in home[id].flatMap { rounds[$0].states[id] } }, round: { home[$0] ?? 0 })
    }

    /// 一组卡按卡片栏的规矩排好、带上状态和轮次：还在栏里的；没拍的决策卡（叠成一摞的那几张排在单独的后面），再是结果卡
    private static func pack(_ ids: [String], card: (String) -> AICard?, state: (String) -> AICardState?, round: (String) -> Int) -> Result {
        let live = ids.filter { id in card(id) != nil && state(id).map(isLive) == true }
        let undecided = live.filter { card($0)?.isDecision == true && state($0)?.usedAt == nil }
        // 要你拍板的有 2 张以上能叠：叠成一摞排在单独的后面，确认类在前（重新打开时一摞是从头排的）
        let elig = ids.filter { id in card(id).flatMap { c in state(id).map { deckEligible(c, $0) } } == true }
        var deck: [String] = []
        if elig.count >= 2 {
            deck = elig.filter { card($0)?.type == .confirm } + elig.filter { card($0)?.type != .confirm }
        }
        let shown = undecided.filter { !deck.contains($0) } + deck + live.filter { card($0)?.isDecision == false }
        var out = Result()
        for id in shown {
            guard let c = card(id), let st = state(id) else { continue }
            out.cards.append(c)
            let rec = AICardStateRecord(st)
            if !rec.isEmpty { out.records[id] = rec }
            out.rounds[id] = round(id)
        }
        return out
    }

    /// 记录里这张卡最近在哪一轮（Agent 说的 id 按最后一轮的别名换成更正卡）：设置页按了交回 Agent 的按钮、对话没开着、按记录重开之前先查
    /// 这张卡还能不能点。不在最后一轮（你打字开的一轮没带过来）也找得到：交出去时外壳把它拿回到眼前这一轮（AgentCardShell.bringBack）
    static func latest(_ id: String, in rounds: [Round]) -> (id: String, card: AICard, state: AICardState)? {
        guard let last = rounds.last else { return nil }
        let rid = last.cards[id] != nil ? id : last.resolve(id)
        guard let r = rounds.last(where: { $0.cards[rid] != nil }), let c = r.cards[rid], let st = r.states[rid] else { return nil }
        return (rid, c, st)
    }

    /// 用户开口说新一轮：看过、还没拍的决策卡不再算等你拍板（外壳 markTalked）
    private static func markTalked(_ r: Round) {
        for id in r.allIDs {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, !st.talked, !st.isUnseen, st.usedAt == nil, !st.isDecided,
                  st.busy.isEmpty, st.dropped == nil, !st.stale, st.deckPending == nil, st.failed == nil else { continue }
            st.talked = true
        }
    }

    /// 一段回答里的指令落到这一轮（外壳 apply(_:to:) 里和卡片落在哪、状态怎么变有关的部分）。
    /// hint：同一个 id 又报了一版、重放出来还没拍过板时问记录当时出没出更正卡（recordedFix）
    private static func apply(_ ops: [AICardOp], rounds: [Round], now: Date, hint: (String, AICardState, Round) -> String?) {
        guard let r = rounds.last else { return }
        // 回报、在对话里定了、结束了：找最近一轮里有这张卡的（带过来的卡和上一轮是同一个状态）
        func owner(_ id: String) -> (card: AICard, state: AICardState)? {
            guard let o = rounds.last(where: { $0.states[id] != nil }), let c = o.cards[id], let st = o.states[id] else { return nil }
            return (c, st)
        }
        for op in ops {
            switch op {
            case .put(var c):
                let asked = c.id
                c.id = r.resolve(c.id)
                if c.id != asked && c.replaces == nil { c.replaces = asked }
                // 新一轮报了同一个 id（或同一个标题）的卡：换掉带过来的那张
                if let i = r.carried.firstIndex(of: c.id) {
                    r.carried.remove(at: i); r.cards[c.id] = nil; r.states[c.id] = nil
                }
                if r.cards[c.id] == nil, !c.title.isEmpty, let j = r.carried.firstIndex(where: { r.cards[$0]?.title == c.title }) {
                    let old = r.carried.remove(at: j); r.cards[old] = nil; r.states[old] = nil
                }
                // 草稿卡的「复制」TapKite 自己加（重新打开时不知道是在哪问的，没有「插入到」）
                c = c.withInsertActions(target: nil, inserted: r.states[c.id]?.inserted)
                let landed: String
                if r.cards[c.id] == nil {
                    let limited = AICardProtocol.canvasOverLimit(c, earlier: r.segment.compactMap { r.cards[$0] })
                    let st = AICardState()
                    st.updatedAt = now
                    st.canvasLimited = limited
                    r.order.append(c.id)
                    r.states[c.id] = st
                    r.cards[c.id] = c
                    landed = c.id
                } else if let old = r.cards[c.id], let st = r.states[c.id], st.dropped == nil, !st.stale, !st.canvasLimited,
                          old.view?.canvas != nil, c.view?.canvas != nil {
                    // 画布改了一版：重放时没查过，原地换上接着查（外壳 canvasPut）
                    r.cards[c.id] = c
                    landed = c.id
                } else {
                    landed = update(c, in: r, now: now, hint: hint)
                }
                r.states[landed]?.puts += 1
                if !r.segment.contains(landed) { r.segment.append(landed) }
                if let old = c.replaces, old != landed, let st = r.states[old], !st.stale { st.stale = true }
            case .drop(let asked, let why):
                let id = r.resolve(asked)
                guard let st = r.states[id], st.dropped == nil else { continue }
                // 拍过板的留着标「已过时」；别的收进「用过的」（重放时都看过了）
                if acted(st) { if !st.stale { st.stale = true; st.staleNote = why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要" } }
                else { st.dropped = why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要" }
            case .status(let target, let ok, let line):
                // 重放时没有在等的交接：照记录里报的直接记（外壳 resolveStatus 没有 handoff 的那支）
                let (cid, key) = AICardProtocol.splitStatusTarget(target)
                guard let st = owner(cid)?.state else { continue }
                let keys: Set<String> = key.map { Set([$0]) } ?? st.busy.filter { !$0.hasPrefix("r") }
                let text = trimmed(line)
                if ok {
                    st.busy.subtract(keys)
                    st.done.formUnion(keys)
                    st.failed = nil; st.failedKey = nil; st.retryNote = nil; st.retried = 0
                    if let text { st.statusLine = text; st.statusWarn = false; if st.usedAt != nil { st.usedLine = text } }
                } else {
                    st.busy.subtract(keys)
                    st.failed = text ?? "没成功"
                    st.failedKey = keys.first
                    if st.usedAt != nil { st.usedAt = nil; st.usedLine = nil; st.picked = nil }
                }
            case .resolve(let asked, let pick, let line):
                let id = r.resolve(asked)
                guard let o = owner(id) else { continue }
                let st = o.state
                guard st.dropped == nil, !st.stale, st.usedAt == nil || st.ignored, st.busy.isEmpty, st.deckPending == nil else { continue }
                resolveInTalk(o.card, st, pick: pick, line: line, now: now)
            case .close(let asked, let line):
                let id = r.resolve(asked)
                guard let st = owner(id)?.state, st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty, st.deckPending == nil else { continue }
                st.ended = true
                st.ignored = false
                st.failed = nil; st.failedKey = nil; st.retryNote = nil
                st.usedAt = now
                st.usedLine = trimmed(line)
            case .plan, .progress, .invalid:
                break
            }
        }
    }

    /// 用户在对话里把这张决策卡定了（外壳 resolveInTalk）：选项卡按 pick 记选了哪个，别的卡记主按钮按过，收进「用过的」
    private static func resolveInTalk(_ c: AICard, _ st: AICardState, pick: String?, line: String?, now: Date) {
        var key: String?
        if c.type == .choice, !c.options.isEmpty {
            let p = pick?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let i = Int(p).map { $0 - 1 }.flatMap { c.options.indices.contains($0) ? $0 : nil }
                ?? (p.isEmpty ? nil : c.options.firstIndex { $0.title == p } ?? c.options.firstIndex { $0.title.contains(p) || p.contains($0.title) })
                ?? st.selected.flatMap { c.options.indices.contains($0) ? $0 : nil }
            if let i {
                st.picked = (i, 0)
                st.selected = i
                if !c.options[i].actions.isEmpty { key = "o\(i):0" }
            }
        } else if let i = c.actions.firstIndex(where: { $0.style == .primary }) ?? (c.actions.isEmpty ? nil : 0) {
            key = "a\(i)"
        }
        if let key { st.done.insert(key) }
        st.ignored = false
        st.failed = nil; st.failedKey = nil; st.retryNote = nil
        st.usedAt = now
        st.usedLine = trimmed(line) ?? "对话里定了"
    }

    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// 同一个 id 又报了一版（外壳 liveUpdate 里重放走得到的分支）。返回新版落在哪张卡上（拍过板的是新的更正卡；
    /// 重放出来还没拍过板、记录说当时已经拍过板出了更正卡的也是，见 recordedFix）
    private static func update(_ c: AICard, in r: Round, now: Date, hint: (String, AICardState, Round) -> String?) -> String {
        let id = c.id
        guard let old = r.cards[id], let st = r.states[id] else { return id }
        func swapIn() {
            if old != c { st.archive(old, at: st.updatedAt) }
            r.cards[id] = c
            st.version += 1
            st.talked = false
            st.updatedAt = now
        }
        if st.ignored && !old.isDecision && st.dropped == nil && !st.stale {
            // 关掉了的结果卡又报上来：重新出来
            st.ignored = false; st.usedAt = nil; st.usedLine = nil
            swapIn()
            return id
        }
        if old == c && st.dropped == nil {
            st.talked = false            // 原样又报一遍 = 还没定，重新等你拍板
            return id
        }
        if st.dropped != nil && !st.stale {
            // 撤回了的又报上来：重新出来
            st.dropped = nil; st.removed = false
            swapIn()
            return id
        }
        let recorded = acted(st) ? nil : hint(id, st, r)
        if acted(st) || recorded != nil {
            // 拍过板：旧的标「已过时」，追加一张更正卡；之后这一轮再报旧 id 就是它
            st.stale = true
            var fix = c
            fix.id = recorded ?? fixID(id, taken: { r.cards[$0] != nil })
            fix.replaces = id
            st.fixedBy = (fix.id, st.puts)
            r.alias[id] = fix.id
            r.order.append(fix.id)
            let fs = AICardState()
            fs.updatedAt = now
            fs.history = st.history
            fs.archive(old, at: st.updatedAt)
            r.states[fix.id] = fs
            r.cards[fix.id] = fix
            return fix.id
        }
        swapIn()
        return id
    }
}
