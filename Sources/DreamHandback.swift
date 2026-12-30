// 模型交回的 daily.json：怎么读
import Foundation

struct DreamHandback: Equatable {
    struct Item: Equatable {
        var key: String
        /// open / done / not_todo / dismissed（别的、没写为 ""）
        var verdict: String
        var title: String?
        var matter: String?
        /// 一句关键的话
        var point: String? = nil
        var wanted: String?
        var quote: String?
        var quoteAt: String?
        var progress: String?
        var stopped: String?
        var resume: String?
        var evidence: String?
        var evidenceConversation: UUID?
        var evidenceWhere: String?
        var sameAs: String?
    }
    /// 今天做了什么的一件（模型写的；convs 是摘录的编号 "01"…，TapKite 换成对话）
    struct Work: Equatable {
        var convs: [String]
        var matter: String?
        var title: String?
        var why: String?
        var did: String?
        var choice: String?
        var result: String?
    }
    var headline: String?
    /// 对话卡片上跟你说的那两三句话（模型写，TapKite 把关：sayProblem）
    var say: String?
    /// 事项 id → 今天的关键变化（一句话；这一版的提示语不再要，交回了照样用）
    var matters: [String: String] = [:]
    var items: [String: Item] = [:]
    var work: [Work] = []
    var checks: [(matter: String, place: String, found: String, ok: Bool)] = []
    var memory: [DreamMemoryLine] = []
    /// memory 每一条依据的摘录编号（和 memory 一一对应）
    var memoryConvs: [[String]] = []
    /// tidy.md 里没收短、留着的：文件 → 为什么（都是稳定的引用，压不下来）
    var tidyKept: [String: String] = [:]
    var skills: [String: DreamSkill] = [:]
    /// 建议建的自动任务（模型写的，TapKite 过一道：taskIdeas）
    var taskIdeas: [DreamTaskIdea] = []
    /// 读的时候发现的问题（没交回、JSON 坏了……）
    var problems: [String] = []
    /// 其它项目的一个（模型写的；key 是 agents.md 里的编号 P1…，TapKite 照摘录核对，见 projectItems）
    struct Project: Equatable {
        var key: String
        var name: String? = nil
        var did: String? = nil
        var stopped: String? = nil
        /// 交付到哪一步（有依据才写）
        var delivery: String? = nil
        var matter: String? = nil
        /// 等用户定的事（一件一句）
        var asks: [String] = []
    }
    var projects: [Project] = []
    /// 找过你的：scanned = 这一轮真查了；note = 没查成的原因；items = 一条一条（事项名 TapKite 之后核对）
    struct Inbox: Equatable {
        var scanned: Bool
        var note: String? = nil
        var items: [DreamInboxLine] = []
    }
    /// nil = 没交回这一节
    var inbox: Inbox? = nil
    /// 日报交回来了、读得懂（没交、写坏了为 false：这一轮不算做完）
    var delivered = true

    static func == (a: DreamHandback, b: DreamHandback) -> Bool {
        a.headline == b.headline && a.matters == b.matters && a.items == b.items && a.work == b.work && a.memory == b.memory && a.skills == b.skills && a.taskIdeas == b.taskIdeas
            && a.projects == b.projects && a.inbox == b.inbox && a.delivered == b.delivered
            && a.problems == b.problems && a.checks.map { "\($0)" } == b.checks.map { "\($0)" }
    }

    static func parse(_ text: String?) -> DreamHandback {
        var out = DreamHandback()
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            out.problems.append("这一轮没交回 daily.json")
            out.delivered = false
            return out
        }
        // 先照标准 JSON 读，读不了用卡片那套宽容的（尾逗号、注释、字符串里换行）
        let obj = (text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? AICardProtocol.looseJSON(text)) as? [String: Any]
        guard let obj else { out.problems.append("daily.json 读不懂（不是一个 JSON 对象）"); out.delivered = false; return out }
        // 一个该有的字段都没有（空对象、写成了别的东西）：当没交回
        if !["headline", "say", "work", "items", "checks", "inbox", "memory", "projects"].contains(where: { obj[$0] != nil }) {
            out.problems.append("daily.json 是空的（该有的字段一个都没有）")
            out.delivered = false
        }
        func s(_ d: [String: Any], _ keys: String...) -> String? {
            for k in keys {
                if let v = d[k] as? String { let t = v.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty { return t } }
                if let v = d[k] as? NSNumber { return v.stringValue }
            }
            return nil
        }
        out.headline = s(obj, "headline", "summary")
        out.say = s(obj, "say", "message", "tell")
        // 今天的关键变化：照写的是数组（[{"id", "today"}]），写成对象（{"blog-theme": "…"}）的也认
        for raw in obj["matters"] as? [[String: Any]] ?? [] {
            guard let id = s(raw, "id", "matter"), let t = s(raw, "today", "change", "key_change") else { continue }
            out.matters[id] = t
        }
        for (id, v) in obj["matters"] as? [String: Any] ?? [:] {
            if let t = v as? String, !t.trimmingCharacters(in: .whitespaces).isEmpty { out.matters[id] = t.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        // 今天做了什么：convs 写成数组（["01", "03"]）、一个字符串（"01、03"）、数字（[1, 3]）都认
        for raw in obj["work"] as? [[String: Any]] ?? [] {
            var convs: [String] = []
            let c = raw["convs"] ?? raw["conversations"] ?? raw["conv"]
            if let a = c as? [Any] { convs = a.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue } }
            else if let t = c as? String { convs = t.split(whereSeparator: { "、，, ".contains($0) }).map(String.init) }
            else if let n = c as? NSNumber { convs = [n.stringValue] }
            out.work.append(Work(convs: convs, matter: s(raw, "matter"), title: s(raw, "title"), why: s(raw, "why", "because"),
                                 did: s(raw, "did", "what"), choice: s(raw, "choice", "why_this", "tradeoff"), result: s(raw, "result", "outcome")))
        }
        for raw in obj["items"] as? [[String: Any]] ?? [] {
            guard let key = s(raw, "key", "id")?.uppercased() else { continue }
            let v = (s(raw, "verdict", "status") ?? "").lowercased().replacingOccurrences(of: "-", with: "_")
            let verdict: String
            switch v {
            case "open", "pending", "todo", "未完成", "没办完": verdict = "open"
            case "done", "finished", "resolved", "办完了", "已完成": verdict = "done"
            case "not_todo", "nottodo", "skip", "none", "不用办": verdict = "not_todo"
            case "dismissed", "same", "duplicate": verdict = "dismissed"
            default: verdict = ""
            }
            out.items[key] = Item(key: key, verdict: verdict, title: s(raw, "title"), matter: s(raw, "matter"), point: s(raw, "point", "key_point"),
                                  wanted: s(raw, "wanted"),
                                  quote: s(raw, "quote"), quoteAt: s(raw, "quote_at", "quoteAt"), progress: s(raw, "progress"),
                                  stopped: s(raw, "stopped"), resume: s(raw, "resume"), evidence: s(raw, "evidence", "reason"),
                                  evidenceConversation: s(raw, "evidence_conversation", "evidenceConversation").flatMap { UUID(uuidString: $0) },
                                  evidenceWhere: s(raw, "evidence_where", "evidenceWhere"), sameAs: s(raw, "same_as", "sameAs")?.uppercased())
        }
        for raw in obj["checks"] as? [[String: Any]] ?? [] {
            guard let m = s(raw, "matter"), let place = s(raw, "where", "place") else { continue }
            let ok = (raw["ok"] as? Bool) ?? ((raw["ok"] as? NSNumber)?.boolValue ?? true)
            out.checks.append((m, place, s(raw, "found", "why") ?? "", ok))
        }
        for raw in obj["memory"] as? [[String: Any]] ?? [] {
            guard let f = s(raw, "file") else { continue }
            out.memory.append(DreamMemoryLine(file: f, change: s(raw, "change") ?? "改了", what: s(raw, "what") ?? "", why: s(raw, "why") ?? ""))
            let c = raw["convs"] ?? raw["conversations"] ?? raw["conv"]
            var convs: [String] = []
            if let a = c as? [Any] { convs = a.compactMap { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue } }
            else if let t = c as? String { convs = t.split(whereSeparator: { "、，, ".contains($0) }).map(String.init) }
            else if let n = c as? NSNumber { convs = [n.stringValue] }
            out.memoryConvs.append(convs)
        }
        for raw in obj["tidy"] as? [[String: Any]] ?? [] {
            guard let f = s(raw, "file"), let why = s(raw, "kept", "why", "reason"), !why.isEmpty else { continue }
            out.tidyKept[f] = why
        }
        // 其它项目的进展：编号写成小写、写成项目名的也认
        for raw in obj["projects"] as? [[String: Any]] ?? [] {
            // 等用户定的：写成数组、一个字符串都认
            var asks: [String] = []
            let a = raw["asks"] ?? raw["ask"] ?? raw["decisions"]
            if let list = a as? [Any] { asks = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
            else if let t = (a as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { asks = [t] }
            out.projects.append(Project(key: (s(raw, "key", "id") ?? "").uppercased(), name: s(raw, "project", "name"), did: s(raw, "did", "what"),
                                        stopped: s(raw, "stopped", "stop", "where"), delivery: s(raw, "delivery", "shipped", "ship"), matter: s(raw, "matter"),
                                        asks: asks))
        }
        // 找过你的：照写的是对象（{"scanned", "note", "items"}），直接写成数组的当作查了
        let inboxRaw = obj["inbox"] ?? obj["mentions"]
        var inboxItems: [[String: Any]]?
        if let d = inboxRaw as? [String: Any] {
            let scanned = (d["scanned"] as? Bool) ?? (d["scanned"] as? NSNumber)?.boolValue ?? (d["items"] != nil)
            out.inbox = Inbox(scanned: scanned, note: s(d, "note", "why", "reason"))
            inboxItems = d["items"] as? [[String: Any]]
        } else if let list = inboxRaw as? [[String: Any]] {
            out.inbox = Inbox(scanned: true)
            inboxItems = list
        } else if inboxRaw is [Any] {
            out.inbox = Inbox(scanned: true)
        }
        for raw in inboxItems ?? [] {
            guard let who = s(raw, "who", "from", "sender"), let said = s(raw, "said", "what", "content", "text") else { continue }
            var m = s(raw, "matter")
            if let x = m, x.hasSuffix(".md") { m = String(x.dropLast(3)) }
            out.inbox?.items.append(DreamInboxLine(who: who, at: s(raw, "at", "time", "when") ?? "", place: s(raw, "where", "place", "chat") ?? "", said: said,
                                                   need: s(raw, "need", "todo", "action") ?? "", due: s(raw, "due", "deadline") ?? "", matter: m))
        }
        for raw in obj["tasks"] as? [[String: Any]] ?? [] {
            out.taskIdeas.append(DreamTaskIdea(key: s(raw, "key", "name", "id") ?? "", what: s(raw, "what", "title", "summary") ?? "",
                                               when: s(raw, "when", "trigger", "schedule") ?? "", why: s(raw, "why", "reason", "evidence") ?? "",
                                               how: s(raw, "how", "note", "detail") ?? ""))
        }
        for raw in obj["skills"] as? [[String: Any]] ?? [] {
            guard let n = s(raw, "name") else { continue }
            out.skills[n] = DreamSkill(name: n, title: s(raw, "title") ?? "", body: s(raw, "body") ?? "", trigger: s(raw, "trigger") ?? "",
                                       scripts: s(raw, "scripts") ?? "")
        }
        return out
    }
}
