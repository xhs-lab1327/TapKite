// DreamProjects.swift — 日报 / 周报里「其它项目的进展」：用户在别的项目里用其它编程 Agent 做了什么、停在哪。
//
// 照「今天做了什么」（DreamWork）的路子：TapKite 用代码摘（AgentSessions.swift，不调模型）→ 摘录放进这一轮临时目录的 agents.md →
// 模型在 daily.json 里按项目交回做了什么、停在哪（各一两句人话），有依据时再加一句交付走到了哪一步（还在改 / 提交了 / 提了合并请求 / 合了 /
// 发版了，几个 worktree、分支并行的各到哪；摘录里标了「可以查证」的项目，它可以照只读核实的规矩去看 git、合并请求、发版）→ TapKite 核对：
// 不在摘录里的项目丢掉，漏写的用最后一轮的回复兜底，空话、带路径的当没写；交付那句只查不是空话、不超长，不核对真假，没依据就不写；
// 「停在哪」里 TapKite 凭记录能定的（最后一轮没回完 / 被打断）由 TapKite 定。这些只进运行明细。文档、卡片、周报都没有「接着办 / 接着聊」按钮；
// Agent 最后把决定交回给你、你还没回的（什么时候合并、要不要发版、选哪个方案）模型按项目交回「等你定的」（asks），日报这一节多一行、开头「要你动手」点名；
// 里面要跟几天的（等你拍板、等合并 / 发版、等别人）整理时可以记成事项，之后照事项每天核实。功能关着、这一轮没有外面的活动：提示语、文档、卡片里都不出现这一节。
import Foundation

/// 日报里的一个项目（元信息里也存一份：周报凭它汇、设置页凭它画）
struct DreamProject: Codable, Equatable {
    /// 这一轮里的编号（P1、P2……）
    var key: String
    /// 项目名（目录名）
    var name: String
    /// 项目根目录（只进元信息：周报按它把几天的同一个项目合起来；文档里不写路径）
    var root: String
    /// 用了哪几种 Agent（给人看的名字）
    var agents: [String]
    var sessions: Int
    var rounds: Int
    var started: Date
    var ended: Date
    /// 做了什么（模型写的；没写、写成空话的用最后一轮的回复）
    var did: String
    /// 停在哪（最后一轮没回完 / 被打断的由 TapKite 照记录写）
    var stopped: String
    /// 交付到哪一步（模型有依据才写：还在改 / 提交了 / 提了合并请求 / 合了 / 发版了）；没写为 nil
    var delivery: String? = nil
    /// 属于哪件事项（模型提的、事项真有的）
    var matter: String? = nil
    var matterTitle: String? = nil
    /// 最后一轮断在半路（TapKite 凭记录定的）
    var cut = false
    /// 等你定的事（Agent 最后把决定交回给你、你还没回的：什么时候合并、要不要发版、几个方案选哪个）；模型照摘录写，没有为 nil
    var asks: [String]? = nil

    /// 标题旁的小字：「Claude Code · 3 份会话 · 12-07 20:00 – 23:40」
    var tags: String {
        "\(agents.joined(separator: "、")) · \(sessions) 份会话 · " + AgentSessions.span(started, ended, calendar: DreamDates.calendar)
    }
}

/// 周报里的一个项目：这一周每天做了什么、交付从哪走到哪（都由每天日报里模型的结论汇成）
struct WeeklyProject: Codable, Equatable {
    var name: String
    var root: String
    var agents: [String]
    var sessions: Int
    /// 每天一条（那天的日期、那天做了什么）
    var days: [MatterProgress]
    /// 交付到哪一步，按天（和前一天一样的不重复）
    var deliveries: [MatterProgress] = []
    var ended: Date = .distantPast
    /// 最近那天停在哪
    var stopped: String
    var matterTitle: String? = nil

    var tags: String { "\(agents.joined(separator: "、")) · 这一周 \(days.count) 天 · \(sessions) 份会话" }
}

extension DreamReportLayout {
    /// 卡片上最多列几个项目（多的写「还有 N 个在日报里」）
    static let projectRows = 4
    /// 每个项目下面那几行的小标题
    static let projectDid = DreamWorkStory.did
    static let projectStopped = "停在哪"
    static let projectDelivery = "交付"
    static let projectMatter = "属于事项"
    static let projectAsks = "等你定"
    /// 一个项目最多列几件等你定的、每件最长多少字
    static let asksLimit = 4
    static let askLength = 80
    /// 交付那句最长多少字（一句话；更长的不用）
    static let deliveryLimit = 100
}

// MARK: - 模型交回的 → 日报里的（TapKite 核对、兜底）

extension MemoryDream {
    /// 「停在哪」里 TapKite 凭记录定的那句（最后一轮没回完 / 被打断）；正常结束的为 nil
    static func projectStopFact(_ p: AgentProjectExcerpt) -> String? {
        let said = p.lastRound.map { "你说「\(whole(MatterChat.plain($0.input)))」" } ?? "你说的那句"
        let more = p.otherCut > 0 ? "（另有 \(p.otherCut) 份会话也停在半路）" : ""
        switch p.ending {
        case .done: return nil
        case .noReply: return "最后一轮\(said)，Agent 没回完就停了" + more
        case .interrupted: return "最后一轮\(said)，做到一半被你打断了" + more
        }
    }

    /// 模型写的一句能不能用：空的、空话、带路径 / 命令的不用（返回原因）；太长的截短
    static func projectTalkProblem(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return "没写" }
        if DreamWorkStory.isVague(t) { return "写成了空话" }
        if t.firstMatch(of: #/~\/|\/Users\/|\/tmp\/|```|&&|\bcd\s|\bgit\s+(add|commit|push|log|status)/#) != nil { return "带了路径或命令" }
        return nil
    }

    /// 交付那句：只查不是空话、不带路径命令、不超长（不核对真假）；没写不算问题（没依据就不写）
    static func deliveryProblem(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if let why = projectTalkProblem(t) { return why }
        if t.count > DreamReportLayout.deliveryLimit { return "太长（\(t.count) 字）" }
        return nil
    }

    /// 「其它项目的进展」每个项目：摘录里的项目（TapKite 排好的先后）配上模型交回的那条（按编号认，编号不对按名字认）。
    /// 做了什么：模型的过了把关才用，不然用最后一轮的回复；停在哪：最后一轮没回完 / 被打断由 TapKite 写，不然用模型的，没写用最后一轮。
    /// 事项：模型提的、事项真有的才留。不在摘录里的丢掉。漏了、补了、丢了什么都记进 notes（运行明细）
    static func projectItems(_ given: [DreamOutput.Project], activity: AgentActivity?, after: [String: Matter], notes: inout [String]) -> [DreamProject] {
        guard let a = activity, !a.projects.isEmpty else {
            if !given.isEmpty { notes.append("其它项目的进展：交回了 \(given.count) 个项目，但这一轮没有摘录，没用上") }
            return []
        }
        var used = Set<Int>()
        var out: [DreamProject] = []
        for p in a.projects {
            let i = given.indices.first { !used.contains($0) && given[$0].key == p.key }
                ?? given.indices.first { !used.contains($0) && given[$0].name.map { $0.caseInsensitiveCompare(p.name) == .orderedSame } == true }
            if let i { used.insert(i) }
            let g = i.map { given[$0] }
            let who = "其它项目的进展「\(p.name)」："
            let last = p.lastRound
            // 做了什么
            var did: String
            if let why = projectTalkProblem(g?.did) {
                if let r = last?.reply, !r.isEmpty { did = "Agent 最后说：「\(whole(r))」" }
                else if let r = last { did = "你最后说：「\(whole(r.input))」，Agent 没有文字回复" }
                else { did = "有 \(p.rounds) 轮对话" }
                notes.append(who + (g == nil ? "整理时没交回这个项目，做了什么用了最后一轮的回复" : "做了什么\(why)，用了最后一轮的回复"))
            } else {
                did = whole(g!.did!)
            }
            // 停在哪
            var stopped: String
            if let fact = projectStopFact(p) {
                stopped = fact
                if let s = g?.stopped, !s.isEmpty, projectTalkProblem(s) == nil { notes.append(who + "停在哪按记录写的（最后一轮没收尾），没用整理写的") }
            } else if let why = projectTalkProblem(g?.stopped) {
                stopped = last.map { "最后一轮你说「\(whole(MatterChat.plain($0.input)))」，Agent 回完了" } ?? "最后一轮回完了"
                if g != nil { notes.append(who + "停在哪\(why)，按最后一轮写的") }
            } else {
                stopped = whole(g!.stopped!)
            }
            // 交付到哪一步：模型有依据才写；空话、太长的不用
            var delivery: String?
            if let d = g?.delivery?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                if let why = deliveryProblem(d) { notes.append(who + "交付到哪一步\(why)，没写") } else { delivery = d }
            }
            // 属于事项：模型提的、事项真有的
            var matter: String?, matterTitle: String?
            if let m = g?.matter?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
                let id = m.hasSuffix(".md") ? String(m.dropLast(3)) : m
                if let x = after[id] { matter = x.id; matterTitle = x.title }
                else { notes.append(who + "写的事项「\(m)」不存在，没写") }
            }
            // 等你定的：一件一句；空话、带路径命令、太长的不用，重复的去掉，最多列几件
            var asks: [String] = []
            for raw in g?.asks ?? [] {
                let t = whole(raw)
                if let why = projectTalkProblem(t) { notes.append(who + "等你定的一件\(why)，没写"); continue }
                if t.count > DreamReportLayout.askLength { notes.append(who + "等你定的一件太长（\(t.count) 字），没写"); continue }
                if !asks.contains(t) { asks.append(t) }
            }
            if asks.count > DreamReportLayout.asksLimit {
                notes.append(who + "等你定的交回了 \(asks.count) 件，只列前 \(DreamReportLayout.asksLimit) 件")
                asks = Array(asks.prefix(DreamReportLayout.asksLimit))
            }
            out.append(DreamProject(key: p.key, name: p.name, root: p.root, agents: p.agentNames, sessions: p.sessions.count, rounds: p.rounds,
                                    started: p.started, ended: p.ended, did: did, stopped: stopped, delivery: delivery, matter: matter, matterTitle: matterTitle,
                                    cut: p.ending != .done, asks: asks.isEmpty ? nil : asks))
        }
        for (i, g) in given.enumerated() where !used.contains(i) {
            notes.append("其它项目的进展：交回了不在摘录里的项目「\(g.name ?? g.key)」，丢掉了")
        }
        return out
    }

    /// 「这一轮整理」里的一两行：看了几个项目的几份会话；有活动、没算进来的新项目点名（在设置里勾上）
    static func projectBrief(_ a: AgentActivity?) -> [String] {
        guard let a else { return [] }
        var out: [String] = []
        if !a.projects.isEmpty {
            out.append("另外看了 \(a.projects.count) 个项目里 \(a.agentNames.joined(separator: "、")) 的 \(a.sessionCount) 份会话（只看你说的话和它最后的回复）")
        }
        if !a.skipped.isEmpty {
            let names = a.skipped.prefix(4).map { "「\($0.name)」" }.joined(separator: "、") + (a.skipped.count > 4 ? "等" : "")
            out.append("另有 \(a.skipped.count) 个项目有 Agent 活动，没算进来：\(names)（在设置里勾上）")
        }
        return out
    }

    static func projectExclusionNotice(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return "有 \(count) 份会话跨项目或无法核实归属，未计入。不同项目请分开会话。"
    }

    /// 运行明细里的几行：读了多少、不算的按原因、摘录多少字，再接扫描时记下的
    static func projectNotes(_ a: AgentActivity?) -> [String] {
        guard let a else { return [] }
        let s = a.stats
        var line = "其它项目：筛出 \(s.files) 个会话文件，读了 \(s.read) 个（" + String(format: "%.1f MB，%.1f 秒", Double(s.bytes) / 1_048_576, s.seconds)
            + (s.resumed > 0 ? "，\(s.resumed) 个接着上次读" : "") + "）"
        let others = s.excluded.filter { $0.key != AgentScanStats.unverifiedProject }
        if !others.isEmpty { line += "；不算的：" + others.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value) 个" }.joined(separator: "、") }
        line += "；\(s.sessions) 份会话 \(s.rounds) 轮，摘录 \(s.chars) 字"
        if !s.dropped.isEmpty { line += "；不是人打的话滤掉 \(s.dropped.values.reduce(0, +)) 条" }
        var details = [line]
        if let note = projectExclusionNotice(s.excluded[AgentScanStats.unverifiedProject]) { details.append(note) }
        return details + a.notes
    }

    /// 日志里的一行
    static func projectLogLine(_ a: AgentActivity) -> String {
        let omitted = a.stats.excluded[AgentScanStats.unverifiedProject, default: 0]
        return "看了 \(a.stats.read) 个会话文件（\(String(format: "%.1f MB，%.1f 秒", Double(a.stats.bytes) / 1_048_576, a.stats.seconds))），"
            + "算进来的项目 \(a.projects.count) 个、没算进来的新项目 \(a.skipped.count) 个，摘录 \(a.stats.chars) 字" + (a.stats.timedOut ? "（时间到了，没读完）" : "")
            + (omitted > 0 ? "，跨项目或归属不明未计入 \(omitted) 份" : "")
    }

    /// 整理那一轮不许看的目录：开着时，见过但没勾的项目、这一轮有活动但没算进来的新项目（事项「去哪看」里写着的除外：那是用户自己让核实的地方）；
    /// 关着时为空（照旧）
    static func projectOffLimits(_ c: AgentSessionsConfig, skipped: [String] = [], matters: [Matter], home: String = NSHomeDirectory()) -> [String] {
        guard c.enabled else { return [] }
        let named = matters.flatMap(\.sources).map { $0.replacingOccurrences(of: "~/", with: home + "/") }
        var out: [String] = []
        for r in c.known + skipped where !c.includes(project: r) && !out.contains(r) && !named.contains(where: { $0.contains(r) }) { out.append(r) }
        return out
    }

    /// 平时用的扫描：设置里关着为 nil（不读任何会话文件）。读到哪记在 ~/tapkite/.tapkite/agent-sessions.json（不在 git 里、整理那一轮写不到）
    static func standardAgentScan() -> AgentScan? {
        let c = AgentSessionsConfig.load()
        guard c.enabled else { return nil }
        let roots = AgentMemory.root == AgentMemory.realRoot ? [AgentMemory.realRoot] : [AgentMemory.realRoot, AgentMemory.root]
        return AgentScan(sources: AgentSessions.sources(), config: c, exclusions: .standard(tapkiteRoots: roots),
                         marks: AgentMarkStore(url: AgentMemory.metadata(in: AgentMemory.root).appendingPathComponent("agent-sessions.json")))
    }
}

// MARK: - 文档、卡片

enum DreamProjectsText {
    /// 日报里这一节（没有项目为空串：文档里不出现空段）
    static func daily(_ ps: [DreamProject]) -> String {
        guard !ps.isEmpty else { return "" }
        typealias L = DreamReportLayout
        var out = "## \(L.projects.heading(ps.count))\n\n"
        for (i, p) in ps.enumerated() {
            out += "### \(L.numbered(i, of: ps.count, L.taggedHeading(p.name, p.tags)))\n"
            out += "- \(L.projectDid)：\(p.did)\n"
            out += "- \(L.projectStopped)：\(p.stopped)\n"
            if let d = p.delivery { out += "- \(L.projectDelivery)：\(d)\n" }
            if let asks = p.asks, !asks.isEmpty {
                if asks.count == 1 { out += "- \(L.projectAsks)：\(asks[0])\n" }
                else { out += "- \(L.projectAsks)：\n" + asks.enumerated().map { "  \($0.offset + 1). \($0.element)\n" }.joined() }
            }
            if let m = p.matter { out += "- \(L.projectMatter)：\(p.matterTitle ?? m)（matters/\(m).md）\n" }
            out += "\n"
        }
        return out
    }

    /// 卡片：一张清单卡，一个项目一行、两个以上带序号，不放按钮；多了只列最要紧的几个，其余写「还有 N 个在日报里」
    static func card(_ ps: [DreamProject]) -> [String: Any]? {
        guard !ps.isEmpty else { return nil }
        let shown = Array(ps.prefix(DreamReportLayout.projectRows))
        let rows: [[String: Any]] = shown.enumerated().map { i, p in
            // 不截字（长的由卡片折起来、给「展开全文」，和日报别的卡一个规矩）
            var sub = p.agents.joined(separator: "、") + " · \(p.sessions) 份 · " + p.did
            if let d = p.delivery { sub += " · \(DreamReportLayout.projectDelivery)：" + d }
            sub += " · 停在：" + p.stopped
            if let asks = p.asks, !asks.isEmpty { sub += " · \(DreamReportLayout.projectAsks)：" + asks.joined(separator: "；") }
            sub = sub.replacingOccurrences(of: "\n", with: " ")
            var row: [String: Any] = ["title": p.name, "sub": sub]
            if let n = DreamReportLayout.rowNumber(i, of: shown.count) { row["icon"] = n }
            return row
        }
        let more = ps.count - shown.count
        return ["id": DreamCardID.projects, "type": "list", "icon": "folder", "title": DreamReportLayout.projects.title,
                "note": more > 0 ? "先列 \(shown.count) 个，还有 \(more) 个在日报里" : "\(ps.count) 个", "rows": rows]
    }

    // MARK: 周报

    /// 这一周每个项目：这一周的日报元信息里每天的那条（按事情做的那天归周）+ 出周报的这一轮自己的；按项目根合起来
    static func weekly(dailies: [ReportMeta], extra: [DreamProject], start: Date, end: Date) -> [WeeklyProject] {
        let days = dailies.filter { $0.kind == .daily }.sorted { $0.date < $1.date }
        var items = days.flatMap { $0.projects ?? [] } + extra
        items = items.filter { $0.ended >= start && $0.ended < end }
        var order: [String] = []
        var groups: [String: [DreamProject]] = [:]
        for p in items {
            let k = p.root.isEmpty ? p.name : p.root
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(p)
        }
        var out: [WeeklyProject] = []
        for k in order {
            let ps = groups[k]!.sorted { $0.ended < $1.ended }
            var agents: [String] = []
            for a in ps.flatMap(\.agents) where !agents.contains(a) { agents.append(a) }
            // 同一天的几条（同一天整理了两次）合成一条
            var byDay: [(String, String)] = []
            for p in ps {
                let d = DreamDates.day(p.ended)
                if let j = byDay.firstIndex(where: { $0.0 == d }) { byDay[j].1 = p.did } else { byDay.append((d, p.did)) }
            }
            // 交付从哪走到哪：每天的那句，和前一条一样的不重复
            var deliveries: [MatterProgress] = []
            for p in ps {
                guard let d = p.delivery else { continue }
                let day = DreamDates.day(p.ended)
                if let j = deliveries.lastIndex(where: { $0.date == day }) { deliveries[j].text = d } else if deliveries.last?.text != d { deliveries.append(MatterProgress(date: day, text: d)) }
            }
            out.append(WeeklyProject(name: ps.last!.name, root: k, agents: agents, sessions: ps.reduce(0) { $0 + $1.sessions },
                                     days: byDay.map { MatterProgress(date: $0.0, text: $0.1) }, deliveries: deliveries, ended: ps.last!.ended,
                                     stopped: ps.last!.stopped, matterTitle: ps.last { $0.matterTitle != nil }?.matterTitle))
        }
        return out.sorted { a, b in a.days.count != b.days.count ? a.days.count > b.days.count : a.ended > b.ended }
    }

    /// 周报里这一节（没有为空串）
    static func weeklySection(_ ws: [WeeklyProject]) -> String {
        guard !ws.isEmpty else { return "" }
        typealias L = DreamReportLayout
        var out = "## \(L.weekProjects.heading(ws.count))\n\n"
        for (i, w) in ws.enumerated() {
            out += "### \(L.numbered(i, of: ws.count, L.taggedHeading(w.name, w.tags)))\n"
            if w.days.count > 1 {
                out += "- \(L.projectDid)：\n"
                for (j, d) in w.days.enumerated() { out += "  \(j + 1). \(DreamDates.short(d.date)) \(d.text)\n" }
            } else if let d = w.days.first {
                out += "- \(L.projectDid)：\(DreamDates.short(d.date)) \(d.text)\n"
            }
            if !w.deliveries.isEmpty {
                out += "- \(L.projectDelivery)：" + w.deliveries.map { "\(DreamDates.short($0.date)) \($0.text)" }.joined(separator: " → ") + "\n"
            }
            out += "- \(L.projectStopped)：\(w.stopped)\n"
            if let m = w.matterTitle { out += "- \(L.projectMatter)：\(m)\n" }
            out += "\n"
        }
        return out
    }
}
