// Matters.swift — 事项：用户在推进的一件件具体的事（~/tapkite/matters，独立 git 仓库，由 TapKite 提交）
//
// 和记忆的分工：记忆（~/tapkite/memory）记稳定的事实和偏好，事项记在变的进度。项目档案（记忆里的 project-*.md）是事项的上级，
// 事项里写 project: 文件名 引用它，不重复它的内容。不放进记忆仓库：那边靠两次提交的差异数「改了几条记忆」，还有来源账本在盯，
// 进度一天变好几次，混进去两边都乱。
//
//   ~/tapkite/matters/
//     INDEX.md        索引（TapKite 每次整理完按各文件重新生成，一件一行；平时的对话想知道「那件事到哪了」先看它）
//     README.md       文件格式（TapKite 生成，给人和平时的 Agent 看）
//     <短名>.md       一件一个文件：开头 frontmatter（标题、一句话、状态、现在到哪、下一步、在等谁、什么时候该再看……），
//                     正文先是这件事的讲法（四段：遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益，随事情推进改写），
//                     再是去哪看最新情况（只记引用）、相关对话（对话记录 id）、进度（流水：按日期一条一行，只往后加）
//
// 为什么固定四段：日报写全了但太密，读完不知道关键是什么。一件事按「问题 → 目标 → 做法 → 结果」讲，事项文件、日报、周报、
// 卡片、「接着聊这件」都用同一组词（MatterStory），用户换个地方看也认得出是同一件、也方便接着聊。四段是讲法、会被改写，进度是流水、只追加，两者分开。
// 以前的文件只有「背景」一段：照样读（当成「遇到的问题」），整理时由 Agent 补齐其余三段。
//
// 谁写：后台整理那一轮的 Agent 按对话写、改（格式写在整理提示语里）；TapKite 只读、校验、重新生成索引、提交，
// 只在整理收尾时补两样：四段里被写丢了的沿用上一次的、从「接着聊这件」开的对话记进「相关对话」（MemoryDream.repairMatters）。
// 平时的对话不写（记忆规则里只告诉它在哪、什么时候去看），归属清楚，也不会和整理那一轮抢着改。
// 这里都是纯数据和简单的读写：设置里的事项页从 MatterStore.list() / Matter 的字段取，测试在临时目录里跑。
import Foundation

/// 事项的状态
enum MatterStatus: String, CaseIterable, Codable {
    case active, waiting, paused, done

    var label: String {
        switch self {
        case .active: return "进行中"
        case .waiting: return "等别人"
        case .paused: return "搁置"
        case .done: return "办完了"
        }
    }

    /// 排序：进行中 → 等别人 → 搁置 → 办完了
    var order: Int { MatterStatus.allCases.firstIndex(of: self) ?? 0 }

    /// 在跟的（日报里「在跟但今天没动的」、没新对话也出日报的依据）：进行中、等别人。搁置的、办完的不算
    var isTracked: Bool { self == .active || self == .waiting }

    /// 文件里的写法很宽：英文、中文几种说法都认
    static func parse(_ raw: String) -> MatterStatus? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch s {
        case "active", "doing", "in_progress", "in progress", "ongoing", "进行中", "在做", "推进中": return .active
        case "waiting", "blocked", "等别人", "等待", "在等", "等人", "卡住": return .waiting
        case "paused", "on hold", "hold", "搁置", "暂停", "先放着": return .paused
        case "done", "closed", "finished", "complete", "completed", "办完了", "完成", "已完成", "办完", "结束": return .done
        default: return nil
        }
    }
}

/// 进度的一条：哪天、谁做了什么、结果如何。核实看到了新变化写成「核实（HH:mm 看 <哪里>）：…」（和上次一样的不写，只记在 frontmatter 的 checked）
struct MatterProgress: Codable, Equatable, Hashable {
    /// yyyy-MM-dd（事情发生的那天）
    var date: String
    var text: String

    /// 后台整理只读地去看过一眼（看了哪里、看到了什么）
    var isCheck: Bool { text.hasPrefix("核实") }
}

/// 一件事的讲法：固定四段，全产品（事项文件的段落标题、日报、周报、卡片、「接着聊这件」的开场话）都用这一组词
enum MatterStory {
    static let problem = "遇到的问题"
    static let goal = "想做到什么样"
    static let approach = "怎么做"
    static let outcome = "结果和收益"
    /// 按讲的先后
    static let labels = [problem, goal, approach, outcome]

    /// 空话：只写了这些等于没写（日报、卡片上一眼看不出关键）。整理提示语里不许写，TapKite 读到了记成格式问题、下一轮让 Agent 改
    static let vagueWords: Set<String> = ["推进中", "进行中", "持续优化", "持续推进", "继续推进", "有进展", "在做", "正在做", "处理中",
                                          "跟进中", "待定", "优化中", "完善中", "待补充", "暂无", "无"]

    /// 这一段是不是空话（去掉句末标点后整句就是上面那些词，或者短到说不出东西）
    static func isVague(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "。.！!…"))
        return !t.isEmpty && (vagueWords.contains(t) || t.count < 4)
    }
}

/// 一件事项（从 ~/tapkite/matters/<id>.md 读出来的）
struct Matter: Equatable {
    /// 文件名去掉 .md（英文短名）
    var id: String
    var title: String
    /// 一句话：这是件什么事（索引、清单里标题下面那句）
    var summary: String = ""
    var status: MatterStatus = .active
    /// 现在到哪一步
    var stage: String = ""
    /// 下一步
    var next: String = ""
    /// 卡在谁那里 / 在等谁
    var waitingOn: String? = nil
    /// 什么时候该再去看一眼（yyyy-MM-dd）：到了这天后台整理会去核实
    var nextCheck: String? = nil
    /// 上次核实的日期（frontmatter 的 checked，TapKite 按 daily.json 的 checks 写）：核实没看到变化不往进度里加，靠它记下那天看过了
    var checkedOn: String? = nil
    /// 上级的项目档案（记忆里的 project-*.md 文件名）
    var project: String? = nil
    var created: String? = nil
    var updated: String? = nil
    /// 办完的日期（status: done）
    var doneOn: String? = nil
    /// 四段讲法（MatterStory）：遇到的问题——起因、哪里不对 / 不够好
    var problem: String = ""
    /// 想做到什么样——目标，做成什么样算完
    var goal: String = ""
    /// 怎么做——用的办法；没做完的写打算怎么做、已经做了哪部分
    var approach: String = ""
    /// 结果和收益——现在的结果、带来了什么；还没有结果写「还没有结果」和卡在哪
    var outcome: String = ""
    /// 旧格式的文件：只有「背景」一段（读进了 problem），其余三段等整理时补
    var fromBackground = false
    /// 「去哪看最新情况」：一行一处（仓库路径、文档链接、看板、群），只记引用
    var sources: [String] = []
    /// 「相关对话」里出现的对话记录 id（按出现先后，去重）
    var conversations: [UUID] = []
    /// 「进度」：按文件里的先后
    var progress: [MatterProgress] = []
    /// 读的时候发现的问题（缺了标题、状态写错……）：设置页、运行说明里说一句
    var problems: [String] = []

    /// 最近一次核实的日期：frontmatter 的 checked 和进度里最后一条核实，取晚的（以前的文件只有进度里那条）
    var lastCheck: String? { [checkedOn, progress.last(where: \.isCheck)?.date].compactMap { $0 }.max() }
    /// 最近一条进度的日期（日期字符串按字典序就是时间先后）
    var lastProgress: String? { progress.map(\.date).max() }
    var fileName: String { id + ".md" }

    /// 兼容以前的「背景」：现在就是「遇到的问题」那段（只读；新代码用 problem / goal / approach / outcome）
    var background: String { problem }

    /// 按标题取四段里的一段（标题不是那四个的为空）
    func story(_ label: String) -> String {
        switch label {
        case MatterStory.problem: return problem
        case MatterStory.goal: return goal
        case MatterStory.approach: return approach
        case MatterStory.outcome: return outcome
        default: return ""
        }
    }

    mutating func setStory(_ label: String, _ text: String) {
        switch label {
        case MatterStory.problem: problem = text
        case MatterStory.goal: goal = text
        case MatterStory.approach: approach = text
        case MatterStory.outcome: outcome = text
        default: break
        }
    }

    /// 四段，按讲的先后（空的也在）
    var storyLines: [(label: String, text: String)] { MatterStory.labels.map { ($0, story($0)) } }
    /// 四段里还空着的（整理时要补的）
    var missingStory: [String] { MatterStory.labels.filter { story($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
}

// MARK: - 文件格式

enum MatterFile {
    /// 正文各段的标题（照这个顺序写）：先是四段讲法，再是引用、对话和流水
    static let sections = MatterStory.labels + ["去哪看最新情况", "相关对话", "进度"]
    /// 以前的格式里讲法只有这一段
    static let legacySection = "背景"
    /// 四段每段多长算太长（一两句就够；再长日报和卡片上又密了）
    static let storyLimit = 160

    /// 给人、给 Agent 看的格式说明（README.md 和整理提示语里同一份）
    static let format = """
    ---
    title: 事项的标题（一件具体的事，动宾短语）
    summary: 一句话说清这是件什么事
    status: active | waiting | paused | done（进行中 / 等别人 / 搁置 / 办完了）
    stage: 现在到哪一步
    next: 下一步做什么
    waiting_on: 在等谁、等什么（等别人才写，没有就空着）
    next_check: 什么时候该再去看一眼（YYYY-MM-DD，没有就空着）
    checked: 上次核实的日期（TapKite 写，照抄不改）
    project: 记忆里对应的项目档案文件名（project-xxx.md，没有就空着）
    created: YYYY-MM-DD
    updated: YYYY-MM-DD
    done: 办完的日期（YYYY-MM-DD，没办完就空着）
    ---

    ## 遇到的问题
    起因、哪里不对 / 不够好。

    ## 想做到什么样
    目标：做成什么样算完。

    ## 怎么做
    用的办法；没做完的写打算怎么做、做了哪部分。

    ## 结果和收益
    现在的结果、带来了什么（省了什么、解决了谁的什么问题）；还没有就写「还没有结果」和卡在哪，不编收益。

    ## 去哪看最新情况
    - 一行一处：本地路径、仓库、文档链接、看板、群（只记引用，不抄内容），括号里写怎么看

    ## 相关对话
    - <对话 id> MM-DD「那份对话的第一句」

    ## 进度
    - YYYY-MM-DD 谁做了什么、结果如何（一条一行，只往后加，不改不删以前的）
    - YYYY-MM-DD 核实（HH:mm 看 <哪里>）：看到的新变化 / 没查到，原因（和上次记的一样就不写）
    """

    private static let dateRx = try! Regex("^(\\d{4}-\\d{2}-\\d{2})\\s*[：:·\\-—]?\\s*(.*)$")
    private static let uuidRx = try! Regex("[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")

    /// 读一份事项文件。读得懂多少算多少：frontmatter 坏了、缺段落也不丢整件，记进 problems
    static func parse(_ text: String, id: String) -> Matter {
        var m = Matter(id: id, title: "")
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // frontmatter：第一行是 ---，到下一个 --- 为止
        var front: [String: String] = [:]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for row in lines[1..<end] {
                guard let colon = row.firstIndex(where: { $0 == ":" || $0 == "：" }) else { continue }
                let key = row[..<colon].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
                var value = row[row.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, let f = value.first, let l = value.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
                    value = String(value.dropFirst().dropLast())
                }
                front[key] = value
            }
            lines = Array(lines[(end + 1)...])
        } else {
            m.problems.append("开头没有 frontmatter（--- 包起来的几行）")
        }
        func field(_ keys: String...) -> String? {
            for k in keys { if let v = front[k], !v.isEmpty { return v } }
            return nil
        }
        m.title = field("title", "标题") ?? ""
        m.summary = field("summary", "一句话") ?? ""
        if let s = field("status", "状态") {
            if let st = MatterStatus.parse(s) { m.status = st } else { m.problems.append("状态写成了「\(s)」，按进行中算") }
        } else {
            m.problems.append("没写状态，按进行中算")
        }
        m.stage = field("stage", "现在") ?? ""
        m.next = field("next", "下一步") ?? ""
        m.waitingOn = field("waiting_on", "waiting", "在等")
        m.nextCheck = field("next_check", "check").flatMap(day)
        m.checkedOn = field("checked", "last_check", "上次核实").flatMap(day)
        m.project = field("project", "项目")
        m.created = field("created").flatMap(day)
        m.updated = field("updated").flatMap(day)
        m.doneOn = field("done", "done_on").flatMap(day)

        // 正文按「## 」分段；第一个「# 」标题在 frontmatter 没写 title 时当标题
        var current: String?
        var body: [String: [String]] = [:]
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("## ") {
                current = t.dropFirst(3).trimmingCharacters(in: .whitespaces)
                continue
            }
            if t.hasPrefix("# "), m.title.isEmpty { m.title = t.dropFirst(2).trimmingCharacters(in: .whitespaces); continue }
            if let c = current { body[c, default: []].append(raw) }
        }
        func section(_ name: String) -> [String]? { body.first { $0.key.hasPrefix(name) }?.value }
        func sectionText(_ name: String) -> String { (section(name) ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        for label in MatterStory.labels { m.setStory(label, sectionText(label)) }
        // 旧格式：只有「背景」。照样读（当成「遇到的问题」），记一笔，整理时让 Agent 改成四段
        let legacy = section(legacySection) != nil && !MatterStory.labels.contains { section($0) != nil }
        if section(legacySection) != nil, m.problem.isEmpty { m.problem = sectionText(legacySection) }
        m.fromBackground = legacy
        m.sources = (section("去哪看") ?? []).compactMap(bullet)
        var seen = Set<UUID>()
        for row in section("相关对话") ?? [] {
            for match in row.matches(of: uuidRx) {
                if let u = UUID(uuidString: String(row[match.range])), seen.insert(u).inserted { m.conversations.append(u) }
            }
        }
        // 进度：「- YYYY-MM-DD …」一条；下面缩进的几行接在这条后面
        for row in section("进度") ?? [] {
            if let b = bullet(row), let match = b.wholeMatch(of: dateRx), let d = match.output[1].substring {
                let rest = match.output[2].substring.map(String.init) ?? ""
                m.progress.append(MatterProgress(date: String(d), text: rest.trimmingCharacters(in: .whitespaces)))
            } else if !row.trimmingCharacters(in: .whitespaces).isEmpty, row.hasPrefix(" ") || row.hasPrefix("\t"), !m.progress.isEmpty {
                m.progress[m.progress.count - 1].text += " " + row.trimmingCharacters(in: .whitespaces)
            }
        }
        if m.title.isEmpty { m.title = id; m.problems.append("没写标题，先用文件名") }
        if legacy {
            m.problems.append("旧格式：「背景」要改成「" + MatterStory.labels.joined(separator: "」「") + "」四段（先当成「遇到的问题」读）")
        }
        for s in sections where section(s) == nil && !(legacy && MatterStory.labels.contains(s)) { m.problems.append("缺「\(s)」一段") }
        // 四段写了标题却空着、写成了空话、写得太长：日报和卡片上读不出关键，记下来，下一轮整理补上
        for (label, t) in m.storyLines where section(label) != nil {
            if t.isEmpty { m.problems.append("「\(label)」是空的") }
            else if MatterStory.isVague(t) { m.problems.append("「\(label)」写成了空话（「\(t)」）") }
            else if t.count > storyLimit { m.problems.append("「\(label)」太长（\(t.count) 字，一两句就够）") }
        }
        if m.status == .done, m.doneOn == nil { m.doneOn = m.progress.last?.date ?? m.updated }
        return m
    }

    /// 写出一件事项（照 format 的样子）。整理那一轮由 Agent 直接写文件，这里给 TapKite 自己要写的时候用（设置页改状态、测试造数据）；
    /// 读回来和原来一样（parse(render(m)) == m，读的时候记下的问题除外）。「相关对话」只留得住对话 id（第一句不在 Matter 里）
    static func render(_ m: Matter) -> String {
        func one(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        var out = "---\n"
        out += "title: \(one(m.title))\nsummary: \(one(m.summary))\nstatus: \(m.status.rawValue)\nstage: \(one(m.stage))\nnext: \(one(m.next))\n"
        out += "waiting_on: \(one(m.waitingOn))\nnext_check: \(one(m.nextCheck))\nchecked: \(one(m.checkedOn))\nproject: \(one(m.project))\n"
        out += "created: \(one(m.created))\nupdated: \(one(m.updated))\ndone: \(one(m.doneOn))\n---\n"
        for (label, t) in m.storyLines { out += "\n## \(label)\n" + (t.isEmpty ? "" : t + "\n") }
        out += "\n## 去哪看最新情况\n" + m.sources.map { "- \($0)\n" }.joined()
        out += "\n## 相关对话\n" + m.conversations.map { "- \($0.uuidString)\n" }.joined()
        out += "\n## 进度\n" + m.progress.map { "- \($0.date) \($0.text)\n" }.joined()
        return out
    }

    /// 把文件里「## name」那一段的正文换成 body，别的一个字不动；没有这一段就加在 before 里第一个找得到的那段前面（都没有加在末尾）。
    /// TapKite 只在整理收尾时用它补写丢了的段落：整份重写会丢掉 TapKite 读不懂、Agent 多写的东西
    static func settingSection(_ text: String, _ name: String, _ body: String, before: [String] = []) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let content = body.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        func heading(_ l: String) -> String? {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("## ") ? t.dropFirst(3).trimmingCharacters(in: .whitespaces) : nil
        }
        if let start = lines.firstIndex(where: { heading($0)?.hasPrefix(name) == true }) {
            var end = start + 1
            while end < lines.count, heading(lines[end]) == nil { end += 1 }
            lines.replaceSubrange((start + 1)..<end, with: content + [""])
        } else if let at = before.lazy.compactMap({ b in lines.firstIndex(where: { heading($0)?.hasPrefix(b) == true }) }).first {
            lines.insert(contentsOf: ["## \(name)"] + content + [""], at: at)
        } else {
            if lines.last?.isEmpty == false { lines.append("") }
            lines += ["## \(name)"] + content + [""]
        }
        return lines.joined(separator: "\n")
    }

    /// 在「## name」那一段末尾加一行（这一段没有就加上），别的不动
    static func appendingLine(_ text: String, _ name: String, _ line: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func heading(_ l: String) -> String? {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("## ") ? t.dropFirst(3).trimmingCharacters(in: .whitespaces) : nil
        }
        guard let start = lines.firstIndex(where: { heading($0)?.hasPrefix(name) == true }) else {
            return settingSection(text, name, line)
        }
        var end = start + 1
        while end < lines.count, heading(lines[end]) == nil { end += 1 }
        // 插在这一段最后一行有字的后面（段尾的空行留着）
        var at = end
        while at > start + 1, lines[at - 1].trimmingCharacters(in: .whitespaces).isEmpty { at -= 1 }
        lines.insert(line, at: at)
        return lines.joined(separator: "\n")
    }

    /// 「- xxx」/「* xxx」→ xxx；不是列表行为 nil
    private static func bullet(_ row: String) -> String? {
        let t = row.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("- ") || t.hasPrefix("* ") else { return nil }
        let s = t.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// 只认 YYYY-MM-DD（frontmatter 里多写了时间的去掉）
    static func day(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count >= 10 else { return nil }
        let d = String(t.prefix(10))
        return d.wholeMatch(of: try! Regex("\\d{4}-\\d{2}-\\d{2}")) != nil ? d : nil
    }

    /// 文件名能不能当事项 id：英文短名（小写字母、数字、连字符）
    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 60 && id.allSatisfy { ($0.isASCII && ($0.isLowercase || $0.isNumber)) || $0 == "-" }
    }
}

// MARK: - 索引

enum MatterIndex {
    /// INDEX.md：按状态分组，一件一行。平时的对话、整理那一轮都先看它；每次整理完 TapKite 按文件重新生成，不要手改
    static func render(_ matters: [Matter]) -> String {
        var out = "# 事项索引（TapKite 按各事项文件生成，不要手改）\n\n"
        out += "正在推进的事：一件一个文件，格式见 README.md。想知道某件事到哪了、要接着做某件事时，先读对应的文件。\n"
        if matters.isEmpty { return out + "\n（还没有事项）\n" }
        for st in MatterStatus.allCases {
            let group = MatterStore.sorted(matters.filter { $0.status == st })
            guard !group.isEmpty else { continue }
            out += "\n## \(st.label)（\(group.count) 件）\n"
            for m in group {
                var parts: [String] = []
                if !m.stage.isEmpty { parts.append("现在：" + m.stage) }
                if st != .done, !m.next.isEmpty { parts.append("下一步：" + m.next) }
                if let w = m.waitingOn, !w.isEmpty, st != .done { parts.append("在等：" + w) }
                if let d = st == .done ? m.doneOn : (m.lastProgress ?? m.updated) { parts.append((st == .done ? "办完 " : "更新 ") + d) }
                out += "- [\(m.title)](\(m.fileName))" + (parts.isEmpty ? "" : " — " + parts.joined(separator: " · ")) + "\n"
            }
        }
        return out
    }
}

// MARK: - 一轮前后的变化

/// 整理前后各读一遍事项目录，比出这一轮新建了哪几件、改了哪几件、哪几件办完了、每件新添了哪几条进度。
/// 不靠 git 的差异：git 用不了时照样算得出来；进度只往后加，按「这一条之前没有」算新的
struct MatterDelta: Equatable {
    var created: [String] = []
    var updated: [String] = []
    /// 这一轮变成办完了的
    var finished: [String] = []
    /// 办完了又打开的
    var reopened: [String] = []
    var removed: [String] = []
    /// 每件新添的进度（按文件里的先后）
    var added: [String: [MatterProgress]] = [:]
    /// 每件改写了四段里的哪几段（日报里「今天更新」的那几行）。旧格式第一次改成四段的不算：那天是补写，不是事情有了变化
    var story: [String: [String]] = [:]

    /// 这一轮碰过的（新建或改过）
    var touched: [String] { created + updated }

    static func between(_ before: [String: Matter], _ after: [String: Matter]) -> MatterDelta {
        var d = MatterDelta()
        for id in after.keys.sorted() {
            let new = after[id]!
            guard let old = before[id] else {
                d.created.append(id)
                d.added[id] = new.progress
                if new.status == .done { d.finished.append(id) }
                continue
            }
            var had = Set(old.progress)
            let fresh = new.progress.filter { !had.contains($0) }
            had.formUnion(fresh)
            if !fresh.isEmpty { d.added[id] = fresh }
            if !old.fromBackground {
                let changed = MatterStory.labels.filter { old.story($0).trimmingCharacters(in: .whitespacesAndNewlines) != new.story($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                if !changed.isEmpty { d.story[id] = changed }
            }
            // 只是 TapKite 记了一下「今天核实过」（checked 变了）不算改过：核实没看到变化，这件事就没动
            var same = old
            same.checkedOn = new.checkedOn
            if new != same { d.updated.append(id) }
            if new.status == .done, old.status != .done { d.finished.append(id) }
            if new.status != .done, old.status == .done { d.reopened.append(id) }
        }
        d.removed = before.keys.filter { after[$0] == nil }.sorted()
        return d
    }
}

// MARK: - 读写

/// 事项目录。读是同步的（文件不多、都很小）；git 一次只跑一组（整理收尾、启动时补索引都可能碰到）
final class MatterStore {
    static var shared = MatterStore()
    let dir: URL
    /// 测试里换成不存在的路径，模拟没有 git
    var gitExecutable: String { AgentMemory.gitExecutable }
    private let gitLock = NSLock()

    init(dir: URL = AgentMemory.root.appendingPathComponent("matters", isDirectory: true)) { self.dir = dir }

    var indexURL: URL { dir.appendingPathComponent("INDEX.md") }
    var readmeURL: URL { dir.appendingPathComponent("README.md") }
    func url(_ id: String) -> URL { dir.appendingPathComponent(id + ".md") }

    static let readme = """
    # 事项（TapKite 生成，改了会被覆盖）

    用户正在推进的一件件具体的事：一件一个文件，由后台整理按对话写、改，TapKite 提交 git。
    每件先用四段讲清这件事（遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益，随事情推进改写），「进度」是只往后加的流水。
    记忆（~/tapkite/memory）记稳定的事实和偏好；这里记在变的进度。项目档案（记忆里的 project-*.md）是事项的上级，这里只引用不重复。
    INDEX.md 是索引。平时的对话只读，不改这里的文件。

    每个文件的格式：

    \(MatterFile.format)

    """

    static let gitignore = "# TapKite 生成\n.DS_Store\n"

    /// 建好目录、README、.gitignore、索引和 git 仓库（已有的照旧；README、.gitignore 是 TapKite 的，内容不对就重写）
    func ensureLayout() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (url, text) in [(readmeURL, AgentMemory.located(Self.readme)), (dir.appendingPathComponent(".gitignore"), Self.gitignore)] {
            if (try? String(contentsOf: url, encoding: .utf8)) != text { try? text.write(to: url, atomically: true, encoding: .utf8) }
        }
        if !fm.fileExists(atPath: indexURL.path) { writeIndex() }
        if !fm.fileExists(atPath: dir.appendingPathComponent(".git").path) {
            git(["init", "-q"])
            commit("初始化事项")
        }
    }

    /// 事项文件的 id（文件名去掉 .md；INDEX、README、隐藏文件、名字不合规矩的不算）
    func ids() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }
            .map { String($0.dropLast(3)) }
            .filter { $0 != "INDEX" && $0 != "README" && MatterFile.validID($0) }
            .sorted()
    }

    func matter(_ id: String) -> Matter? {
        guard let text = try? String(contentsOf: url(id), encoding: .utf8) else { return nil }
        return MatterFile.parse(text, id: id)
    }

    /// 全部事项，排好了（进行中 → 等别人 → 搁置 → 办完了，同一组里最近有进展的在前）
    func list() -> [Matter] { Self.sorted(ids().compactMap(matter)) }

    /// 按 id 一份（整理前后各读一次，比出变化）
    func snapshot() -> [String: Matter] {
        var out: [String: Matter] = [:]
        for m in ids().compactMap(matter) { out[m.id] = m }
        return out
    }

    /// 一件事项的进度（设置页的事项详情用）
    func progress(_ id: String) -> [MatterProgress] { matter(id)?.progress ?? [] }

    /// 改一件事项文件里的一段（MatterFile.settingSection，别的不动）；内容没变不写。返回写没写
    @discardableResult
    func setSection(_ id: String, _ name: String, _ body: String, before: [String] = []) -> Bool {
        guard let text = try? String(contentsOf: url(id), encoding: .utf8) else { return false }
        let new = MatterFile.settingSection(text, name, body, before: before)
        guard new != text else { return false }
        return (try? new.write(to: url(id), atomically: true, encoding: .utf8)) != nil
    }

    /// 在一件事项的「相关对话」里加一行（这份对话已经在里面了不加）。返回加没加
    @discardableResult
    func addConversation(_ id: String, _ conversation: UUID, line: String) -> Bool {
        guard let m = matter(id), !m.conversations.contains(conversation),
              let text = try? String(contentsOf: url(id), encoding: .utf8) else { return false }
        let new = MatterFile.appendingLine(text, "相关对话", "- \(conversation.uuidString) \(line)")
        return (try? new.write(to: url(id), atomically: true, encoding: .utf8)) != nil
    }

    /// 四段没写全的（旧格式只有「背景」的、空着的、写成空话的）：整理时交给 Agent 补，办完了的不算
    static func incomplete(_ ms: [Matter]) -> [Matter] {
        ms.filter { m in
            m.status != .done && (m.fromBackground || !m.missingStory.isEmpty || m.storyLines.contains { MatterStory.isVague($0.text) })
        }
    }

    static func sorted(_ ms: [Matter]) -> [Matter] {
        ms.sorted { a, b in
            if a.status != b.status { return a.status.order < b.status.order }
            let x = a.lastProgress ?? a.updated ?? "", y = b.lastProgress ?? b.updated ?? ""
            if x != y { return x > y }
            return a.id < b.id
        }
    }

    /// 按文件重新生成索引（内容没变不写）
    func writeIndex() {
        let text = MatterIndex.render(list())
        if (try? String(contentsOf: indexURL, encoding: .utf8)) != text { try? text.write(to: indexURL, atomically: true, encoding: .utf8) }
    }

    /// 到了该核实的事项（后台整理挑给 Agent 的，总数受预算管）：没办完、今天还没核实过的。
    /// 在跟的（进行中、等别人）每天都看；搁置的到了自己写的 next_check 那天、或者隔了 pausedEvery 天没看才看。
    /// 以前只挑「等别人」和到了 next_check 的：进行中的事没人写复查日，记下以后就再没去看过（「等对方回话」其实当天就回了，日报连着几天还说在等）。
    /// 没记「去哪看」的也给：让 Agent 按事项里提到的人、仓库、文档自己找，找到了补进去。
    /// 先后：到了日子的 → 在等别人的 → 很久没核实的
    static let pausedEvery = 3
    static func due(_ ms: [Matter], today: String, calendar: Calendar = .current) -> [Matter] {
        func date(_ day: String) -> Date? {
            let p = day.split(separator: "-").compactMap { Int($0) }
            return p.count == 3 ? calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) : nil
        }
        func daysSince(_ day: String?) -> Int? {
            guard let day, let a = date(day), let b = date(today) else { return nil }
            return calendar.dateComponents([.day], from: a, to: b).day
        }
        return ms.filter { m in
            guard m.status != .done, m.lastCheck != today else { return false }
            if let c = m.nextCheck, c <= today { return true }
            if m.status.isTracked { return true }
            return (daysSince(m.lastCheck) ?? Int.max) >= pausedEvery
        }.sorted { a, b in
            let da = (a.nextCheck ?? "9999") <= today, db = (b.nextCheck ?? "9999") <= today
            if da != db { return da }
            if da, a.nextCheck != b.nextCheck { return (a.nextCheck ?? "") < (b.nextCheck ?? "") }
            if (a.status == .waiting) != (b.status == .waiting) { return a.status == .waiting }
            if (a.lastCheck ?? "") != (b.lastCheck ?? "") { return (a.lastCheck ?? "") < (b.lastCheck ?? "") }
            return a.id < b.id
        }
    }

    // MARK: git（照记忆仓库的做法：TapKite 提交，Agent 不提交）

    @discardableResult
    func git(_ args: [String]) -> (ok: Bool, out: String) {
        gitLock.lock(); defer { gitLock.unlock() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gitExecutable)
        // 用户全局配的签名、钩子会弹窗或卡住：关掉
        p.arguments = ["-C", dir.path, "-c", "user.name=TapKite", "-c", "user.email=tapkite@localhost",
                       "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "-c", "core.quotePath=false"] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (false, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus == 0, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    /// 有改动就提交一次，返回提交号（没改动、git 不能用时 nil）
    @discardableResult
    func commit(_ message: String) -> String? {
        guard git(["add", "-A"]).ok, !git(["status", "--porcelain"]).out.isEmpty else { return nil }
        guard git(["commit", "-q", "-m", message]).ok else { return nil }
        return git(["rev-parse", "--short", "HEAD"]).out
    }

    var head: String? {
        let r = git(["rev-parse", "--short", "HEAD"])
        return r.ok && !r.out.isEmpty ? r.out : nil
    }
}

// MARK: - 设置页里改状态（标成办完 / 搁置 / 重新在跟）
//
// 单独放在文件最后：只碰 frontmatter 里的状态那几行和进度的末尾，不依赖 Matter 有哪些字段、文件里有哪几段别的内容
// （那些由整理那一轮的 Agent 写，格式还会变）

extension MatterStore {
    /// 改一件事项的状态：改文件、重新生成索引、提交一次。事项不在、读不了、写不进去返回 false；git 不能用时文件照样改了（返回 true）。
    /// 整理那一轮在跑时调用方不要调：整理前后比出来的差会把这一下算成整理改的
    @discardableResult
    func setStatus(_ id: String, _ status: MatterStatus, today: String) -> Bool {
        guard MatterFile.validID(id), let text = try? String(contentsOf: url(id), encoding: .utf8) else { return false }
        let old = MatterFile.parse(text, id: id)
        guard old.status != status else { return true }
        guard (try? Self.settingStatus(text, status, today: today).write(to: url(id), atomically: true, encoding: .utf8)) != nil else { return false }
        writeIndex()
        commit("设置页：「\(old.title)」标成\(status.label)")
        return true
    }

    /// 改过状态的文件（纯函数）：frontmatter 里的 status 换掉（没有就加一行）、updated 写今天、办完写 done 日期（不是办完就清空）；
    /// 「进度」末尾加一条「今天 在设置里标成「办完了」」—— 进度只往后加，时间线上看得到是哪天在设置里改的，下一轮整理的 Agent 读文件也知道。
    /// 别的行一个字不动（Agent 写的格式五花八门，只碰这几行最稳）；没有 frontmatter 的在开头补一段
    static func settingStatus(_ text: String, _ status: MatterStatus, today: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func key(_ row: String) -> String? {
            guard let colon = row.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
            return row[..<colon].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
        }
        let fields: [(keys: Set<String>, line: String)] = [
            (["status", "状态"], "status: \(status.rawValue)"),
            (["updated"], "updated: \(today)"),
            (["done", "done_on"], "done: " + (status == .done ? today : "")),
        ]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            var close = end
            for f in fields {
                if let i = (1..<close).first(where: { key(lines[$0]).map(f.keys.contains) == true }) {
                    lines[i] = f.line
                } else if f.keys.contains("done") && status != .done {
                    continue        // 没写过办完的日期、现在也不是办完：不用加一行空的
                } else {
                    lines.insert(f.line, at: close)
                    close += 1
                }
            }
        } else {
            let head = ["---"] + fields.filter { !$0.keys.contains("done") || status == .done }.map(\.line) + ["---", ""]
            lines.insert(contentsOf: head, at: 0)
        }
        // 「进度」一段的末尾加一条（下一个「## 」之前、段尾空行之前；没有这一段就补上）：和整理收尾补写用同一个写法（MatterFile.appendingLine），
        // 四段的新格式、只有「背景」的旧格式都一样
        var out = MatterFile.appendingLine(lines.joined(separator: "\n"), "进度", "- \(today) 在设置里标成「\(status.label)」")
        if !out.hasSuffix("\n") { out += "\n" }
        return out
    }

    /// 整理收尾记下这几件今天核实过了（daily.json 的 checks 里有的）：只改 frontmatter 的 checked 一行。
    /// 核实没看到变化时进度里不加一条（同一句「还没改」天天写没用），靠它让下一轮知道这件今天看过了。返回改了哪几件
    @discardableResult
    func markChecked(_ ids: [String], today: String) -> [String] {
        var done: [String] = []
        for id in Set(ids).sorted() where MatterFile.validID(id) {
            guard let text = try? String(contentsOf: url(id), encoding: .utf8) else { continue }
            let new = Self.settingChecked(text, today)
            guard new != text, (try? new.write(to: url(id), atomically: true, encoding: .utf8)) != nil else { continue }
            done.append(id)
        }
        return done
    }

    /// frontmatter 里的 checked 换成这一天（没有就加在 next_check 后面、没有 next_check 加在末尾）；已经是这天或更晚的不动。
    /// 没有 frontmatter 的不动（上次核实照旧按进度里那条算）
    static func settingChecked(_ text: String, _ day: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return text }
        func key(_ row: String) -> String? {
            guard let colon = row.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
            return row[..<colon].trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
        }
        let line = "checked: \(day)"
        if let i = (1..<close).first(where: { ["checked", "last_check", "上次核实"].contains(key(lines[$0]) ?? "") }) {
            let value = lines[i].drop(while: { $0 != ":" && $0 != "：" }).dropFirst()
            guard (MatterFile.day(String(value)) ?? "") < day else { return text }
            lines[i] = line
        } else {
            let at = (1..<close).first(where: { ["next_check", "check"].contains(key(lines[$0]) ?? "") }).map { $0 + 1 } ?? close
            lines.insert(line, at: at)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 接着聊这件

/// 日报、周报卡片上的「接着聊这件」（tapkite://matter-chat/<事项 id>）：TapKite 开一个新的对话，第一句由这里拼好交给 Agent。
/// 事项只由后台整理写，平时的对话只读——所以开场话里带着事项 id 的标记：下一轮整理凭它把这份对话归回这件事项（摘录里写明、
/// 「相关对话」里补上、没办完的事归到这件），不靠 Agent 自己猜是哪件。这里只拼字、认标记，不碰对话记录和会话
enum MatterChat {
    /// 开场话第一行末尾的标记（整理时只认对话第一句里的）
    static func marker(_ id: String) -> String { "【接着聊事项：\(id)】" }

    /// 去掉标记：日报、卡片上提到这份对话时写成「接着聊「…」这件事」，不摆事项 id
    static func plain(_ text: String) -> String { text.replacing(#/【接着聊事项：[a-z0-9-]*】/#, with: "") }

    /// 一句话里带的事项 id（没有标记为 nil）
    static func matterID(in text: String) -> String? {
        guard let m = text.firstMatch(of: #/【接着聊事项：([a-z0-9][a-z0-9-]{0,59})】/#) else { return nil }
        return String(m.1)
    }

    /// 开场话：这件事的标题、四段、现在到哪、下一步、事项文件在哪、去哪看，仅请助手讨论，不授权操作。
    /// file 是事项文件的路径（写成 ~/ 开头的给 Agent 看）
    static func opening(_ m: Matter, file: String) -> String {
        func one(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }
        var lines = ["接着聊「\(m.title)」这件事" + marker(m.id)]
        for (label, t) in m.storyLines where !one(t).isEmpty { lines.append("\(label)：\(one(t))") }
        lines.append("状态：\(m.status.label)" + (m.stage.isEmpty ? "" : "，现在到：\(one(m.stage))"))
        if m.status != .done, !m.next.isEmpty { lines.append("下一步：\(one(m.next))") }
        if m.status != .done, let w = m.waitingOn, !w.isEmpty { lines.append("在等：\(one(w))") }
        lines.append("事项文件：\((file as NSString).abbreviatingWithTildeInPath)")
        if !m.sources.isEmpty { lines.append("去哪看：" + m.sources.map(one).joined(separator: "；")) }
        lines.append("请只根据以上摘要讨论这件事，不要执行操作、读取外部文件或做任何修改。请先问我想从哪里接着聊。")
        return lines.joined(separator: "\n")
    }
}
