// Claude Code 的会话记录怎么找、怎么读
import Foundation

/// ~/.claude/projects/<目录名>/<会话 id>.jsonl：只看这一层（<会话 id>/subagents/ 下面的是子任务，不算）
struct ClaudeCodeSessions: AgentSessionSource {
    var root: URL
    let id = AgentSessions.claudeCode
    let name = "Claude Code"

    var progress: Progress? = nil

    func observing(_ progress: Progress) -> AgentSessionSource {
        var copy = self
        copy.progress = progress
        return copy
    }

    func files(modifiedSince since: Date) -> [URL] {
        guard progress?.isCancelled != true else { return [] }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [URL] = []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if progress?.isCancelled == true { return [] }
            let files = (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
            for f in files where f.pathExtension == "jsonl" {
                if progress?.isCancelled == true { return [] }
                let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard v?.isRegularFile == true, (v?.contentModificationDate ?? .distantPast) >= since else { continue }
                out.append(f)
            }
        }
        return out.sorted { $0.path < $1.path }
    }

    static let cwdKey = AgentNeedle("\"cwd\"")

    func head(_ file: URL) -> AgentSessionHead? {
        // 开头几行多半是 summary、file-history-snapshot、mode 这类没有 cwd 的：读到第一个带 cwd 的行（最多看 4 MB、400 行）
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: 0, maxLine: 8 << 20) else { return nil }
        var found: AgentSessionHead?
        var lines = 0
        _ = r.forEachLine(deadline: .distantFuture, progress: progress) { line in
            lines += 1
            if Self.cwdKey.found(in: line), let head = try? JSONDecoder().decode(AgentSessionHead.self, from: Data(line)), !head.cwd.isEmpty {
                found = head
                return false
            }
            return lines < 400 && r.bytesRead < 4 << 20
        }
        return found
    }

    static let user = [AgentNeedle("\"type\":\"user\""), AgentNeedle("\"type\": \"user\"")]
    static let assistant = [AgentNeedle("\"type\":\"assistant\""), AgentNeedle("\"type\": \"assistant\"")]
    static let sidechain = [AgentNeedle("\"isSidechain\":true"), AgentNeedle("\"isSidechain\": true")]
    static let toolResult = [AgentNeedle("\"type\":\"tool_result\""), AgentNeedle("\"type\": \"tool_result\"")]
    static let text = [AgentNeedle("\"type\":\"text\""), AgentNeedle("\"type\": \"text\""), AgentNeedle("\"content\":\"")]

    func read(_ file: URL, since: Date, mark: AgentFileMark?, limits: AgentExcerptLimits, deadline: Date) -> AgentSessionLog? {
        guard progress?.isCancelled != true, let r = AgentLineReader(path: file.path, from: mark?.offset ?? 0, maxLine: limits.maxLine) else { return nil }
        var b = AgentRoundBuilder(limits: limits)
        var cwd = mark?.cwd, session = mark?.session, branch = mark?.branch
        var directories = AgentSessionDirectories()
        var dropped: [String: Int] = [:]
        var lastAt = Date.distantPast
        func has(_ ns: [AgentNeedle], _ line: UnsafeRawBufferPointer) -> Bool { ns.contains { $0.found(in: line) } }
        let timedOut = r.forEachLine(deadline: deadline, progress: progress) { line in
            guard directories.observe(line, codex: false) else { return false }
            if has(Self.user, line) {
                if has(Self.sidechain, line) { dropped["子任务（sidechain）", default: 0] += 1; return true }
                // 工具结果：Agent 还在做（不解析工具内容，这一行常常带着几 MB 的输出）
                if has(Self.toolResult, line) { b.work(); dropped["工具结果", default: 0] += 1; return true }
                guard let o = agentJSON(line), (o["type"] as? String) == "user" else { return true }
                if cwd == nil { cwd = o["cwd"] as? String }
                if session == nil { session = o["sessionId"] as? String }
                if let g = o["gitBranch"] as? String, !g.isEmpty { branch = g }
                let at = AgentSessions.date(o["timestamp"]) ?? lastAt
                lastAt = max(lastAt, at)
                if o["isSidechain"] as? Bool == true { dropped["子任务（sidechain）", default: 0] += 1; return true }
                if o["isMeta"] as? Bool == true { dropped["系统补的话（isMeta）", default: 0] += 1; return true }
                if o["isCompactSummary"] as? Bool == true { dropped["压缩后的续接摘要", default: 0] += 1; return true }
                if o["isVisibleInTranscriptOnly"] as? Bool == true { dropped["只显示不发给模型的（isVisibleInTranscriptOnly）", default: 0] += 1; return true }
                let origin = (o["origin"] as? [String: Any])?["kind"] as? String
                if let why = AgentHuman.nonHumanOrigin(["origin.kind": origin, "promptSource": o["promptSource"] as? String, "turnOrigin": o["turnOrigin"] as? String]) {
                    dropped["来源字段不是人（\(why)）", default: 0] += 1; return true
                }
                let msg = o["message"] as? [String: Any]
                var texts: [String] = [], images = 0, toolResult = false
                if let s = msg?["content"] as? String { texts = [s] }
                else if let blocks = msg?["content"] as? [[String: Any]] {
                    for x in blocks {
                        switch x["type"] as? String {
                        case "text": if let t = x["text"] as? String { texts.append(t) }
                        case "image": images += 1
                        case "tool_result": toolResult = true
                        default: break
                        }
                    }
                }
                if toolResult { b.work(); dropped["工具结果", default: 0] += 1; return true }
                let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if AgentHuman.isInterruptMarker(text) { b.interrupted(at: at); dropped["打断标记", default: 0] += 1; return true }
                // 一条里几段：注入的那几段去掉，剩下人打的
                let human = texts.filter { AgentHuman.injected($0) == nil && !AgentHuman.isInterruptMarker($0) }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if human.isEmpty {
                    if let why = texts.lazy.compactMap(AgentHuman.injected).first { dropped[why, default: 0] += 1 }
                    if images == 0 { return true }
                }
                b.input(human + (images > 0 ? (human.isEmpty ? "" : " ") + "（附了 \(images) 张图）" : ""), at: at)
                return true
            }
            if has(Self.assistant, line) {
                if has(Self.sidechain, line) { return true }
                // 只有想事情 / 调工具的：不解析（有文字块、或者 content 直接是一段字的才解析）
                guard has(Self.text, line) else { b.work(); return true }
                guard let o = agentJSON(line), (o["type"] as? String) == "assistant" else { return true }
                if o["isSidechain"] as? Bool == true { return true }
                if cwd == nil { cwd = o["cwd"] as? String }
                let at = AgentSessions.date(o["timestamp"]) ?? lastAt
                lastAt = max(lastAt, at)
                if o["isApiErrorMessage"] as? Bool == true { b.work(); dropped["出错提示", default: 0] += 1; return true }
                let msg = o["message"] as? [String: Any]
                if (msg?["model"] as? String) == "<synthetic>" { dropped["合成的回复", default: 0] += 1; return true }
                for x in msg?["content"] as? [[String: Any]] ?? [] {
                    if (x["type"] as? String) == "text", let t = x["text"] as? String { b.reply(t, at: at) } else { b.work() }
                }
                if let s = msg?["content"] as? String { b.reply(s, at: at) }
                return true
            }
            return true
        }
        let (all, ending) = b.finish()
        guard let cwd else { return nil }
        return AgentSessionLog(agent: id, file: file.path, session: session ?? file.deletingPathExtension().lastPathComponent, cwd: cwd, branch: branch,
                               rounds: AgentRoundBuilder.window(all, since: since), totalRounds: all.count, ending: ending,
                               bytes: r.bytesRead, endOffset: r.offset, timedOut: timedOut, dropped: dropped, longLines: r.skippedLong,
                               directories: directories)
    }
}
