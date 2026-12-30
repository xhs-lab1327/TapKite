// Codex 的会话记录怎么找、怎么读
import Foundation

/// ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl。session_meta 里有工作目录；人说的话在 event_msg 的 user_message（新一些的格式里
/// 只有 response_item 里 role 是 user 的 message，里面也有注入的上下文，按规则滤掉）；每一轮做完有 task_complete（带 last_agent_message）
struct CodexSessions: AgentSessionSource {
    var root: URL
    /// 往回看多少天的日期目录（会话放在开始那天的目录里，过了几天又接着用的也找得到）
    var dayDirs = 30
    let id = AgentSessions.codex
    let name = "Codex"

    var progress: Progress? = nil

    func observing(_ progress: Progress) -> AgentSessionSource {
        var copy = self
        copy.progress = progress
        return copy
    }

    func files(modifiedSince since: Date) -> [URL] {
        guard progress?.isCancelled != true else { return [] }
        let fm = FileManager.default
        var out: [URL] = []
        let cal = Calendar(identifier: .gregorian)
        var seen = Set<String>()
        // 从起点往前 dayDirs 天到今天（起点在今天以后的——测试里的日子——到起点为止）
        let end = max(since, Date())
        let span = min(400, max(0, dayDirs) + Int(ceil(end.timeIntervalSince(min(since, Date())) / 86400)))
        for back in 0...span {
            if progress?.isCancelled == true { return [] }
            guard let d = cal.date(byAdding: .day, value: -back, to: end) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: d)
            let dir = root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), isDirectory: true)
            guard seen.insert(dir.path).inserted else { continue }
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            where f.lastPathComponent.hasPrefix("rollout-") && f.pathExtension == "jsonl" {
                if progress?.isCancelled == true { return [] }
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if m >= since { out.append(f) }
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    static let meta = AgentNeedle("\"session_meta\"")
    static let turnContext = AgentNeedle("\"turn_context\"")
    static let event = AgentNeedle("\"type\":\"event_msg\"")
    static let item = AgentNeedle("\"type\":\"response_item\"")
    static let events = ["\"user_message\"", "\"agent_message\"", "\"task_complete\"", "\"turn_aborted\"", "\"item_completed\""].map(AgentNeedle.init)
    static let roles = ["\"role\":\"user\"", "\"role\":\"assistant\"", "\"role\": \"user\"", "\"role\": \"assistant\""].map(AgentNeedle.init)
    static let work = ["call", "\"reasoning\"", "web_search"].map(AgentNeedle.init)

    func head(_ file: URL) -> AgentSessionHead? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: 0, maxLine: 8 << 20) else { return nil }
        var found: AgentSessionHead?
        var lines = 0
        _ = r.forEachLine(deadline: .distantFuture, progress: progress) { line in
            lines += 1
            if Self.meta.found(in: line), let o = agentJSON(line), o["type"] as? String == "session_meta",
               let p = o["payload"] as? [String: Any], let cwd = p["cwd"] as? String {
                found = AgentSessionHead(cwd: cwd, session: (p["id"] as? String) ?? (p["session_id"] as? String),
                                         branch: (p["git"] as? [String: Any])?["branch"] as? String, subagent: Self.isSubagent(p["source"]))
                return false
            }
            if found == nil, Self.turnContext.found(in: line), let o = agentJSON(line), o["type"] as? String == "turn_context",
               let cwd = (o["payload"] as? [String: Any])?["cwd"] as? String {
                found = AgentSessionHead(cwd: cwd)
            }
            return lines < 60 && r.bytesRead < 4 << 20
        }
        return found
    }

    /// session_meta 的 source 说明是别的 Agent 派生出来的子任务
    static func isSubagent(_ source: Any?) -> Bool {
        if let s = source as? String { return s.lowercased().contains("subagent") }
        if let d = source as? [String: Any] { return d.keys.contains { $0.lowercased().contains("subagent") } }
        return false
    }

    /// 内容块里的字（input_text / output_text / text）、图几张
    static func texts(_ content: Any?) -> (texts: [String], images: Int) {
        if let s = content as? String { return ([s], 0) }
        var out: [String] = [], images = 0
        for x in content as? [[String: Any]] ?? [] {
            let t = (x["type"] as? String ?? "").lowercased()
            if t.contains("image") { images += 1 } else if let s = x["text"] as? String { out.append(s) }
        }
        return (out, images)
    }

    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: mark?.offset ?? 0, maxLine: limits.maxLine) else { return nil }
        // 两种格式：有 event_msg 的 user_message 就按它（只有人打的话），没有就按 response_item 里 role 是 user 的（滤掉注入的上下文）
        var byEvent = AgentRoundBuilder(limits: limits), byItem = AgentRoundBuilder(limits: limits)
        var cwd = mark?.cwd, session = mark?.session, branch = mark?.branch
        var directories = AgentSessionDirectories()
        var dropped: [String: Int] = [:]
        // 有的行不带时间（精简的格式）：用 session_meta 的，再没有用文件的修改时间
        let fileTime = AgentSessions.stat(file)?.mtime ?? Date()
        var lastAt = Date.distantPast
        func when(_ o: [String: Any]) -> Date {
            let at = AgentSessions.date(o["timestamp"]) ?? (lastAt == .distantPast ? fileTime : lastAt)
            lastAt = max(lastAt, at)
            return at
        }
        func both(_ f: (inout AgentRoundBuilder) -> Void) { f(&byEvent); f(&byItem) }
        func human(_ texts: [String]) -> (text: String, why: String?, interrupt: Bool) {
            var keep: [String] = [], why: String?, interrupt = false
            for t in texts {
                let x = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if x.hasPrefix("<turn_aborted>") { interrupt = true; continue }
                if let w = AgentHuman.injected(x) { why = why ?? w; continue }
                if !x.isEmpty { keep.append(x) }
            }
            return (keep.joined(separator: "\n"), why, interrupt)
        }
        let timedOut = r.forEachLine(deadline: deadline, progress: progress) { line in
            guard directories.observe(line, codex: true) else { return false }
            if Self.meta.found(in: line), let o = agentJSON(line), o["type"] as? String == "session_meta",
               let p = o["payload"] as? [String: Any] {
                cwd = cwd ?? p["cwd"] as? String
                session = session ?? (p["id"] as? String) ?? (p["session_id"] as? String)
                if lastAt == .distantPast, let t = AgentSessions.date(p["timestamp"]) ?? AgentSessions.date(o["timestamp"]) { lastAt = t }
                if let g = (p["git"] as? [String: Any])?["branch"] as? String, !g.isEmpty { branch = g }
                return true
            }
            if Self.turnContext.found(in: line), let o = agentJSON(line), o["type"] as? String == "turn_context" {
                if cwd == nil { cwd = (o["payload"] as? [String: Any])?["cwd"] as? String }
                return true
            }
            if Self.event.found(in: line) {
                guard Self.events.contains(where: { $0.found(in: line) }), let o = agentJSON(line), let p = o["payload"] as? [String: Any] else { return true }
                let at = when(o)
                switch p["type"] as? String {
                case "user_message":
                    let h = human([p["message"] as? String ?? ""])
                    if h.interrupt { both { $0.interrupted(at: at) } }
                    if h.text.isEmpty { if let w = h.why { dropped[w, default: 0] += 1 }; return true }
                    byEvent.input(h.text, at: at)
                case "agent_message":
                    if let m = p["message"] as? String { both { $0.reply(m, at: at) } }
                case "task_complete":
                    let m = p["last_agent_message"] as? String
                    both { $0.completed(m, at: at) }
                case "turn_aborted":
                    both { $0.interrupted(at: at) }
                    dropped["打断标记", default: 0] += 1
                case "item_completed":
                    let it = p["item"] as? [String: Any] ?? [:]
                    let kind = (it["type"] as? String ?? "").lowercased().replacingOccurrences(of: "_", with: "")
                    let t = Self.texts(it["content"]).texts
                    if kind.contains("agentmessage") { both { $0.reply(t.joined(separator: "\n"), at: at) } }
                    else if kind.contains("usermessage") {
                        let h = human(t)
                        if !h.text.isEmpty { byEvent.input(h.text, at: at) } else if let w = h.why { dropped[w, default: 0] += 1 }
                    } else if kind.contains("call") || kind.contains("reasoning") { both { $0.work() } }
                default: break
                }
                return true
            }
            if Self.item.found(in: line) {
                if Self.roles.contains(where: { $0.found(in: line) }) {
                    guard let o = agentJSON(line), let p = o["payload"] as? [String: Any], (p["type"] as? String) == "message" else { return true }
                    let at = when(o)
                    let (t, images) = Self.texts(p["content"])
                    switch p["role"] as? String {
                    case "user":
                        let h = human(t)
                        if h.interrupt { both { $0.interrupted(at: at) } }
                        if h.text.isEmpty && images == 0 { if let w = h.why { dropped[w, default: 0] += 1 }; return true }
                        byItem.input(h.text + (images > 0 ? (h.text.isEmpty ? "" : " ") + "（附了 \(images) 张图）" : ""), at: at)
                    case "assistant":
                        both { $0.reply(t.joined(separator: "\n"), at: at) }
                    default: break
                    }
                } else if Self.work.contains(where: { $0.found(in: line) }) {
                    both { $0.work() }
                }
                return true
            }
            return true
        }
        var b = byEvent.hasInput ? byEvent : byItem
        let (all, ending) = b.finish()
        guard let cwd else { return nil }
        return AgentSessionLog(agent: id, file: file.path, session: session, cwd: cwd, branch: branch,
                               rounds: AgentRoundBuilder.window(all, since: since), totalRounds: all.count, ending: ending,
                               bytes: r.bytesRead, endOffset: r.offset, timedOut: timedOut, dropped: dropped, longLines: r.skippedLong,
                               directories: directories)
    }
}
