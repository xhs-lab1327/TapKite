// AICardProtocolParser.swift — tapkite 块里的 JSON → 指令和卡片（宽容的写法都在这里收，见 AICardProtocol.swift 开头）
import Foundation

/// 一个 JSON 值 → 指令 / 卡片。是哪种卡、缺什么算无效、少了的怎么补：AICardCheck
enum AICardParser {
    /// 一个 JSON 值 → 指令（status 带 items 时一个值出好几条）
    static func ops(from j: CardJSON, now: Date) -> [AICardOp] {
        guard case .object = j else { return [.invalid(raw: j.compact, reason: "不是 JSON 对象")] }
        var name = j["op"]?.text?.lowercased()
        if name == nil, let t = j["type"]?.text?.lowercased(), ["plan", "drop", "status", "resolve", "close"].contains(t) { name = t }
        switch name ?? "put" {
        case "put", "update", "upsert", "add", "new", "set", "card":
            do { return [.put(try card(from: j, now: now))] } catch let e as AICardCheck.Bad { return [.invalid(raw: j.compact, reason: e.reason)] } catch { return [] }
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

    private static func card(from j: CardJSON, now: Date) throws -> AICard {
        var o = j
        // tapkite_report 的写法：{"op":"put","id":"fl","card":{…}}，外层的 id / replaces / need 优先
        if case .object(let outer) = j, let inner = j["card"], case .object(var merged) = inner {
            for (k, v) in outer where !["op", "card"].contains(CardJSON.norm(k)) {
                if let at = merged.firstIndex(where: { CardJSON.norm($0.key) == CardJSON.norm(k) }) { merged[at].value = v } else { merged.append((k, v)) }
            }
            o = .object(merged)
        }
        guard let id = o["id"]?.text else { throw AICardCheck.Bad(reason: "卡片缺少 id") }
        let type = try AICardCheck.type(of: o)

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
            guard let v = AIViewSpec.parse(o.viewObject() as? [String: Any] ?? [:]) else { throw AICardCheck.Bad(reason: "视图卡缺少 blocks / html / alt，没有能画的") }
            c.view = v
            if c.title.isEmpty { c.title = v.title }
            c.actions = actions(o["actions", "acts", "buttons"])
            return c
        }
        // event：放在 "event" 里，或者直接写在卡片上
        if let e = o["event", "ev"], e.isObject { c.event = event(e, title: c.title, loose: true, now: now) } else if type == .event { c.event = event(o, title: c.title, loose: false, now: now) }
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
        return AICardCheck.finished(c)
    }

    /// loose = 卡片里明确给了 event；false = 字段直接写在卡片上，得有日期 / 时间 / 地点才算
    private static func event(_ e: CardJSON, title: String, loose: Bool, now: Date) -> AICardEvent? {
        var ev = AICardEvent(title: (loose ? e["title", "t", "name"]?.text : nil) ?? title)
        ev.month = e["month", "m"]?.text.map { m in m.allSatisfy { $0.isASCII && $0.isNumber } ? m + "月" : m }
        ev.day = e["day", "d"]?.text
        ev.weekday = e["weekday", "w", "week", "dow"]?.text
        ev.time = e["time", "s", "when"]?.text
        ev.place = e["place", "location", "where", "loc"]?.text
        // 只写了 date：月、日、星期由 TapKite 算（Agent 自己算星期容易错）
        if let d = e["date"]?.text, let p = dateParts(d, now: now) {
            if ev.month == nil { ev.month = "\(p.month)月" }
            if ev.day == nil { ev.day = "\(p.day)" }
            if ev.weekday == nil { ev.weekday = p.weekday }
        }
        if !loose, ev.month == nil, ev.day == nil, ev.weekday == nil, ev.time == nil, ev.place == nil { return nil }
        return ev
    }

    /// "2026-11-26" / "2026/11/26 19:30" / "11-26" / "11月26日" → 月、日、星期（没写年按今年）
    private static func dateParts(_ s: String, now: Date) -> (month: Int, day: Int, weekday: String)? {
        let n = s.split(whereSeparator: { !($0.isASCII && $0.isNumber) }).compactMap { Int($0) }
        let cal = Calendar(identifier: .gregorian)
        let (y, m, d): (Int, Int, Int)
        if n.count >= 3, n[0] > 31 { (y, m, d) = (n[0], n[1], n[2]) } else if n.count >= 2 { (y, m, d) = (cal.component(.year, from: now), n[0], n[1]) } else { return nil }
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
        if case .string(let s) = j { return AICardProtocol.parseDiff(s) }
        return (j.list ?? []).compactMap { e in
            if case .string(let s) = e { return .same(s) }
            if case .string(let s)? = e["del", "delete", "removed"] { return .del(s) }
            if case .string(let s)? = e["ins", "insert", "added", "add"] { return .ins(s) }
            if case .string(let s)? = e["same", "text", "keep"] { return .same(s) }
            return nil
        }
    }
}
