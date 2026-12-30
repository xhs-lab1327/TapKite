// 日报 / 周报的结构：有哪几段、各叫什么、锚是什么、一件怎么写（文档按它写，设置页按它认）；卡片的 id
import Foundation

/// 日报 / 周报里的一段。段落的名字、先后、锚、一件怎么写只在这里定一次：文档（DreamReportText）、卡片上的「在日报里看」、
/// 设置里的日报页（DailyPage）都从这里取——以前页面自己又写了一遍段落名和每件的写法，这边一改讲法就对不上
struct DreamReportSection: Equatable {
    enum Items: Equatable {
        /// 每件一个「### 1. 标题」，下面几行「- 名字：内容」（要你接着办的）
        case numbered
        /// 每件一个「### 标题（状态）」，下面几行（事项）
        case tagged
        /// 按组排：每组一个「### 组名（…）」，组里每件一个「#### 标题」，下面几行（今天做了什么）。
        /// 以前的日报这一段每件是「### 标题（状态）」、没有「#### 」：照 tagged 认
        case grouped
        /// 每件一行「- 」（办完的、在跟的、还卡着的、这一周的日报、记忆的改动）
        case bullets
        /// 不按件（这一轮整理）
        case none
    }
    let title: String
    /// 网页、页面里跳到这一段用（tapkite://daily/<名字>#pending）
    let anchor: String
    let items: Items
    /// 标题里写件数时的量词（「## 要你接着办的（3 件）」「（2 份）」）；nil = 不写件数
    let unit: String?
    /// 明细：页面上排在后面、默认收起、字淡一些（记忆的改动、这一轮整理）
    let detail: Bool
    /// 以前的日报里这一段叫什么（旧日报照样认得、照样有锚）
    var formerly: [String] = []
    /// 可有可无的一段：有内容才写（其它项目的进展：功能关着、这一轮没有外面的活动就没有这一段，不写空段）；校验不要求有
    var optional = false

    var counted: Bool { unit != nil }
    var names: [String] { [title] + formerly }

    /// 「## 」后面那一截：「要你接着办的（3 件）」；不写件数的段只有名字
    func heading(_ count: Int) -> String { unit.map { "\(title)（\(count) \($0)）" } ?? title }
}

enum DreamReportLayout {
    // 日报：用户最先要知道「要我做什么」，其次「今天做了什么、因为什么、得到了什么」；办完的、没动的、记忆、这一轮整理往后放
    static let todo = DreamReportSection(title: "要你接着办的", anchor: "pending", items: .numbered, unit: "件", detail: false)
    /// 今天做了什么：按事项分组，每件四样 + 对话入口。上一版这一段叫「今天有进展的事项」（每件事项整段四段），再早叫「今天做了什么」（每件事项一组流水）
    static let today = DreamReportSection(title: "今天做了什么", anchor: "today", items: .grouped, unit: "件", detail: false, formerly: ["今天有进展的事项"])
    /// 其它项目的进展：用户在别的项目里用其它 Agent 做了什么、停在哪（DreamProjects.swift）。放在「今天做了什么」后面——都是今天做了的事，
    /// 这一段是你在 TapKite 外面做的；只汇报、不要你动手，排在办完的 / 在跟的（TapKite 记的事项账）前面。功能关着、没有外面的活动就没有这一段
    static let projects = DreamReportSection(title: "其它项目的进展", anchor: "projects", items: .tagged, unit: "个", detail: false, optional: true)
    static let done = DreamReportSection(title: "这一轮办完的", anchor: "done", items: .bullets, unit: "件", detail: false)
    static let tracking = DreamReportSection(title: "在跟但今天没动的", anchor: "tracking", items: .bullets, unit: "件", detail: false)
    static let memory = DreamReportSection(title: "记忆的改动", anchor: "memory", items: .bullets, unit: nil, detail: true)
    static let run = DreamReportSection(title: "这一轮整理", anchor: "run", items: .none, unit: nil, detail: true, formerly: ["运行说明"])
    /// 找过你的：上次看到的那一刻以后，谁 @ 了你、私聊里问了你还没回（整理那一轮只读地查的）。排在「要你接着办的」后面——都是要你动手的；
    /// 这一轮没查成（没有能读消息的工具、没登录）就没有这一段
    static let inbox = DreamReportSection(title: "找过你的", anchor: "inbox", items: .bullets, unit: "条", detail: false, optional: true)
    static let daily = [todo, inbox, today, projects, done, tracking, memory, run]
    /// 卡片上最多列几条找过你的（多的写「还有 N 条在日报里」）
    static let inboxRows = 5

    // 周报：在跟的事项这一周的四样排最前，零散的事合成一段
    static let weekMatters = DreamReportSection(title: "这一周的事项", anchor: "matters", items: .tagged, unit: "件", detail: false)
    static let weekOther = DreamReportSection(title: "零散的事", anchor: "other", items: .bullets, unit: "件", detail: false)
    /// 其它项目这一周的进展（每天做了什么合起来、提交加起来）；没有就没有这一段
    static let weekProjects = DreamReportSection(title: "其它项目的进展", anchor: "projects", items: .tagged, unit: "个", detail: false, optional: true)
    static let weekDone = DreamReportSection(title: "这一周办完的", anchor: "done", items: .bullets, unit: "件", detail: false)
    static let weekStuck = DreamReportSection(title: "还卡着的", anchor: "stuck", items: .bullets, unit: "件", detail: false)
    static let weekDailies = DreamReportSection(title: "这一周的日报", anchor: "dailies", items: .bullets, unit: "份", detail: false)
    static let weekly = [weekMatters, weekOther, weekProjects, weekDone, weekStuck, weekDailies]

    static func sections(_ kind: ReportKind) -> [DreamReportSection] { kind == .daily ? daily : weekly }

    /// 「## 」标题（件数去掉以后）是哪一段：现在的名字和以前的都认；认不出为 nil
    static func section(_ title: String, kind: ReportKind) -> DreamReportSection? {
        sections(kind).first { $0.names.contains(title) }
    }

    // MARK: 一件

    /// 要你接着办的一件的小标题（不带「### 」）：「1. 标题」
    static func numberedHeading(_ n: Int, _ title: String) -> String { "\(n). \(title)" }

    /// 几件事的清单一件一行（不把几件用顿号、分号接成一句）：两件以上带序号「1. 」，只有一件不编号「- 」。文档里的清单都走这里
    static func listLine(_ i: Int, of n: Int, _ text: String) -> String { n > 1 ? "\(i + 1). \(text)" : "- \(text)" }
    /// 小标题前的序号（今天做了什么每件「#### 1. 标题」、周报每件事项「### 1. 标题（状态）」）：两件以上才编
    static func numbered(_ i: Int, of n: Int, _ title: String) -> String { n > 1 ? "\(i + 1). \(title)" : title }
    /// 卡片清单行左边的序号：图标的位置放 1.circle、2.circle……（行和行对齐，标题还是原来的字）；只有一件、超过 50 件不放
    static func rowNumber(_ i: Int, of n: Int) -> String? { n > 1 && i < 50 ? "\(i + 1).circle" : nil }
    /// 清单行开头的序号去掉（「1. 」「12. 」）
    static func stripNumber(_ s: String) -> String {
        s.firstMatch(of: #/^\d+\.\s+/#).map { String(s[$0.range.upperBound...]) } ?? s
    }
    /// 事项的小标题：「标题（进行中 · 新记下的）」
    static func taggedHeading(_ title: String, _ tags: String) -> String { "\(title)（\(tags)）" }
    /// 以前的日报里事项那件下面第一行「今天：…」的小标题（卡片上同一个字）
    static let todayLabel = "今天"

    /// 「今天做了什么」一组的小标题（不带「### 」）：「给博客换主题（事项 · 进行中）」；不属于事项的那组叫「其它」
    static let otherGroup = "其它"
    static func groupHeading(_ title: String, tags: String?) -> String { tags.map { "\(title)（\($0)）" } ?? title }
    /// 组里一件的小标题前缀
    static let workMark = "#### "
    /// 每件下面那一行对话入口的小标题（「- 对话：…」）
    static let convField = "对话"
    /// 对话入口上那个链接的字
    static let chatLink = "接着聊"
    static let openLink = "打开对话"
    /// 记忆改动的依据那次对话的链接字
    static let memoryConvLink = "看那次对话"
    /// 记录已经不在了的那次对话：不写链接，写这一句
    static let convGone = "那次对话的记录已经不在了"

    /// 一次对话的入口（文档里）：在的写「12-07 20:00「开头」[接着聊](tapkite://conversation/<id>)」，不在了写「12-07 20:00「开头」（那次对话的记录已经不在了）」。
    /// 看得见的字里没有 id；在访达、别的编辑器里打开，链接点不了，字照样读得通
    static func convEntry(_ r: DreamConvRef, link: String = chatLink) -> String {
        r.exists ? "\(r.label)[\(link)](\(AICardProtocol.conversationLink(r.id)))" : "\(r.label)（\(convGone)）"
    }

    /// 小标题（「### 」后面那一截）→ 这件事的标题：按这一段的写法去掉前面的「1. 」或后面的「（状态）」
    static func itemTitle(_ heading: String, items: DreamReportSection.Items) -> String {
        var t = heading.trimmingCharacters(in: .whitespaces)
        switch items {
        case .numbered, .grouped:
            // 今天做了什么每件「#### 1. 标题」：标题里本来就可能带括号（「订 12/12 的酒店（离车站近）」），只去序号
            if let m = t.firstMatch(of: #/^\d+\.\s*/#) { t = String(t[m.range.upperBound...]) }
        case .tagged:
            if let m = t.firstMatch(of: #/^\d+\.\s+/#) { t = String(t[m.range.upperBound...]) }
            if t.hasSuffix("）"), let open = t.lastIndex(of: "（") { t = String(t[..<open]) }
        case .bullets, .none:
            break
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// 一段正文里的每一件（标题 + 下面几行）：小标题的按「### 」分（按组排的按「#### 」分，组头那几行不算哪一件），
    /// 一行一件的每个「- 」「1. 」开头的行是一件（缩进的子项不算）；不按件的段为空
    static func items(_ body: [String], items style: DreamReportSection.Items) -> [(title: String, lines: [String])] {
        var out: [(title: String, lines: [String])] = []
        switch style {
        case .numbered, .tagged:
            for l in body {
                if l.hasPrefix("### ") { out.append((itemTitle(String(l.dropFirst(4)), items: style), [])) }
                else if !out.isEmpty { out[out.count - 1].lines.append(l) }
            }
        case .grouped:
            // 以前的日报这一段每件是「### 标题（状态）」：没有「#### 」的照那种认
            guard body.contains(where: { $0.hasPrefix(workMark) }) else { return items(body, items: .tagged) }
            var inItem = false
            for l in body {
                if l.hasPrefix(workMark) { out.append((itemTitle(String(l.dropFirst(workMark.count)), items: .grouped), [])); inItem = true }
                else if l.hasPrefix("### ") { inItem = false }
                else if inItem { out[out.count - 1].lines.append(l) }
            }
        case .bullets:
            // 一件一行：「- 」（只有一件）或「1. 」（两件以上）；缩进的子项不算
            for l in body {
                if l.hasPrefix("- ") { out.append((String(l.dropFirst(2)), [])) }
                else if l.firstMatch(of: #/^\d+\.\s/#) != nil { out.append((stripNumber(l), [])) }
            }
        case .none:
            break
        }
        return out
    }

    /// 按组排的一段：每组（组名、组头那几行、组里每件的标题）。不是按组写的（以前的日报）为空
    static func groups(_ body: [String]) -> [(title: String, head: [String], items: [String])] {
        guard body.contains(where: { $0.hasPrefix(workMark) }) else { return [] }
        var out: [(title: String, head: [String], items: [String])] = []
        var inItem = false
        for l in body {
            if l.hasPrefix(workMark) {
                if out.isEmpty { out.append(("", [], [])) }
                out[out.count - 1].items.append(itemTitle(String(l.dropFirst(workMark.count)), items: .grouped)); inItem = true
            } else if l.hasPrefix("### ") {
                out.append((itemTitle(String(l.dropFirst(4)), items: .tagged), [], [])); inItem = false
            } else if !inItem, !out.isEmpty, !l.trimmingCharacters(in: .whitespaces).isEmpty {
                out[out.count - 1].head.append(l)
            }
        }
        return out
    }

    // MARK: 开头的关键几行

    /// 标题下面那几行的小标题（「- **要你动手**：…」）
    enum Key {
        static let todo = "要你动手"
        static let best = "今天最大的进展"
        static let stuck = "卡着的"
        static let week = "这一周"
        static let moved = "结果变化最大的"
    }

    /// 关键的一行（不带「- 」）：小标题加粗
    static func keyLine(_ label: String, _ text: String) -> String { "**\(label)**：\(text)" }

    /// 标题和第一段「## 」之间的几行（去掉空行和「# 」标题）
    static func intro(_ md: String) -> [String] {
        var out: [String] = []
        for line in md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("## ") { break }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("# ") { continue }
            out.append(t)
        }
        return out
    }

    /// 文档开头的关键几行 →（小标题，内容）；没有小标题的那种（「都收尾了：……」）小标题是空的。以前的日报开头没有这几行，返回空
    static func keyLines(_ md: String) -> [(label: String, text: String)] {
        intro(md).compactMap { l -> (label: String, text: String)? in
            guard l.hasPrefix("- ") else { return nil }
            let t = String(l.dropFirst(2))
            if t.hasPrefix("**"), let close = t.range(of: "**：", range: t.index(t.startIndex, offsetBy: 2)..<t.endIndex) {
                return (String(t[t.index(t.startIndex, offsetBy: 2)..<close.lowerBound]), String(t[close.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            return ("", t.trimmingCharacters(in: .whitespaces))
        }
    }

    /// 开头不是关键几行的那些（以前的日报开头是「> 结论」一句）：给人看的字
    static func introNotes(_ md: String) -> [String] {
        intro(md).filter { !$0.hasPrefix("- ") }.map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : $0 }
    }
}

/// 整理出的卡片的 id：卡片（DreamReportCards / DreamWeekly / MemoryDream.undoCard）、落盘时的核对（consistency）、设置页的分组都认这一组
enum DreamCardID {
    static let todoPrefix = "dream-todo-"
    /// 今天做了什么的一件（最要紧的几件各一张）：dream-work-<第一次对话 id 的前 8 位>
    static let workPrefix = "dream-work-"
    /// 以前的日报里今天有进展的事项（每件一张四段的卡）；现在的日报不再出
    static let matterPrefix = "dream-matter-"
    static let skillPrefix = "dream-skill-"
    /// 建议建的一条自动任务：dream-task-<短名>
    static let taskPrefix = "dream-task-"
    static let report = "dream-report"
    static let done = "dream-done"
    static let tracking = "dream-tracking"
    /// 其它项目的进展（一张清单卡，没有按钮）
    static let projects = "dream-projects"
    /// 找过你的（一张清单卡，没有按钮）
    static let inbox = "dream-inbox"
    static let memory = "dream-memory"
    static let weekly = "dream-weekly"
    /// 「这一轮整理」那张整轮撤销（MemoryDream.undoCard）
    static let undo = "dream-undo"
    /// 以前的日报里列「今天有进展的事项」的那一张清单（现在每件一张 dream-matter-<事项 id>）
    static let formerMatters = "dream-matters"

    /// 要你接着办的一件：对话 id 的前 8 位
    static func todo(_ conversation: UUID) -> String { todoPrefix + String(conversation.uuidString.prefix(8)).lowercased() }
    static func work(_ conversation: UUID) -> String { workPrefix + String(conversation.uuidString.prefix(8)).lowercased() }
    static func matter(_ id: String) -> String { matterPrefix + id }
    static func skill(_ name: String) -> String { skillPrefix + name }
    static func task(_ key: String) -> String { taskPrefix + key }
    /// 事项卡 → 事项 id；不是事项卡为 nil
    static func matterID(_ card: String) -> String? { card.hasPrefix(matterPrefix) ? String(card.dropFirst(matterPrefix.count)) : nil }

    /// 是不是整理出的卡（不是的：之后接着办出来的）
    static func isDream(_ id: String) -> Bool { id.hasPrefix("dream-") }

    enum Group: Equatable {
        /// 要你接着办的
        case todo
        /// 今天做了什么（最要紧的几件各一张；设置页按元信息里的每件画，不画这几张）
        case work
        /// 以前的日报里今天有进展的事项（每件一张）
        case matter
        /// 其它项目的进展（设置页按元信息画，不画这张）
        case projects
        /// 找过你的（设置页按元信息画，不画这张）
        case inbox
        /// 整理改了什么：技能草稿、记忆、整轮撤销
        case review
        /// 清单：日报入口、周报、办完的、在跟的
        case lists
    }

    /// 一张整理出的卡归哪一组；不是整理出的、或者认不出的为 nil
    static func group(_ id: String) -> Group? {
        if id.hasPrefix(todoPrefix) { return .todo }
        if id.hasPrefix(workPrefix) { return .work }
        if id.hasPrefix(matterPrefix) { return .matter }
        if id == projects { return .projects }
        if id == inbox { return .inbox }
        if id.hasPrefix(skillPrefix) || id.hasPrefix(taskPrefix) || id == memory || id == undo { return .review }
        if [report, done, tracking, weekly, formerMatters].contains(id) { return .lists }
        return nil
    }
}
