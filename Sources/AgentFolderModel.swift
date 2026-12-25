// AgentFolderModel.swift — 卡片夹里摆什么（纯逻辑，不碰界面）
//
// 卡片夹 = 卡片栏的样子（视图在 AgentFolder.swift）：
// 对话旁边一份清单，顶上三格「计划 / 现状 / 已完成」，一次只摆一栏；点一行，那张卡在清单外侧的阅读区里读。
// 每件事只待在一栏里，状态变了自己挪过去；哪张卡都不会凭空消失（撤回的在「已完成」最下面，只能看）。
//
// 三栏只靠 Agent 现在已经会报的东西分：
//   计划   = 这一轮 plan 里说了要做、卡片还没出来的
//   现状   = 出来了、现在还算数的卡（等你拍板的排最上面；之前几轮留下还能用的排最后）
//   已完成 = 你拍过板的 / Agent 标了办完的（close）/ 你关掉的 / 撤回的（drop、过时）
// 外壳（AgentCardShell.folderList）只管把卡片和状态收齐交进来。
import Foundation

/// 清单顶上的三格
enum AgentFolderTab: String, CaseIterable {
    case plan, now, done
    var title: String {
        switch self {
        case .plan: return "计划"
        case .now: return "现状"
        case .done: return "已完成"
        }
    }
}

/// 清单里的一行
struct AgentFolderRow: Equatable {
    /// 行首画什么
    enum Lead: Equatable {
        /// 卡片自己的图标（bundle id 或 SF Symbol；没写按卡片种类给一个）
        case icon(String?, AICardType)
        /// 正在做
        case spinner
        /// 排着、还没做
        case ring
        /// 等你拍板（琥珀）
        case waiting
        /// 了结了：你拍的板（绿）/ Agent 办完的（灰）
        case check(green: Bool)
        /// 你关掉的
        case minus
        /// 撤回的
        case undo
    }
    /// 标题后面的小字
    enum Mark: Equatable {
        /// 「第 3 版」
        case version(Int)
        /// 「新」「刚更新」（蓝）
        case fresh(String)
        /// 「在办」（蓝，带转圈）
        case working(String)
        /// 「上一轮」这类灰字
        case plain(String)
    }
    var id: String
    var lead: Lead
    var title: String
    /// 标题下面那一句
    var gist: String
    var marks: [Mark] = []
    /// 那一句用琥珀色（在等你）
    var amber = false
    /// 撤回的：标题划线、整行变淡
    var gone = false
    /// 点了能在阅读区里读（计划里还没出卡片的不能点）
    var openable = true
    /// 正在阅读区里读的那一行
    var selected = false
}

struct AgentFolderGroup: Equatable {
    /// 「正在做 · 1」；nil = 不写组名（这一栏只有一组）
    var title: String?
    var rows: [AgentFolderRow]
}

/// 清单这一刻的样子
struct AgentFolderList: Equatable {
    var tab: AgentFolderTab = .now
    var counts: [AgentFolderTab: Int] = [:]
    /// 没在看的栏里来了新东西：那一格亮一个蓝点
    var dots: Set<AgentFolderTab> = []
    /// 只有一张卡、也没有计划和了结的：不摆这三格，就是一行
    var showsTabs = true
    /// 「计划」栏最上面那句：一共 8 件：做出来 5 件，还有 3 件
    var tally: String?
    var groups: [AgentFolderGroup] = []
    /// 这一栏是空的时候写的一句
    var emptyLine: String?

    var isEmpty: Bool { AgentFolderTab.allCases.allSatisfy { (counts[$0] ?? 0) == 0 } }
    var rows: [AgentFolderRow] { groups.flatMap(\.rows) }
    func count(_ t: AgentFolderTab) -> Int { counts[t] ?? 0 }
}

enum AgentFolderSort {
    /// 一张卡现在待在哪
    enum Place: Equatable {
        /// 现状 · 等你拍板（权限确认、还没拍的决策卡）
        case waiting
        /// 现状
        case now
        /// 已完成 · 你拍板的
        case decided
        /// 已完成 · 办完的（Agent 标了结束）
        case finished
        /// 已完成 · 你关掉的
        case closed
        /// 已完成 · 撤回的（只能看）
        case withdrawn
    }

    /// 交进来的一张卡
    struct Item {
        var id: String
        var card: AICard
        var state: AICardState
        /// 用完了（按过主按钮、过了飞走前那一小会儿；交回 Agent 还在办的不算）
        var used: Bool
        /// 权限确认卡
        var permission = false
        /// 之前几轮带过来的 / 留在前面几轮、还能用的
        var earlier = false
        /// 了结以后那一行字（「约了 周四 15:00」「忽略了」「已结束 · 已上线」；外壳照「用过的」那一行的规矩算好）
        var doneLine: String?
    }

    /// 计划里卡片还没出来的一件
    struct Task: Equatable {
        enum Phase: Equatable {
            /// 正在做（后面是进展那一句，没有就空着）
            case doing(String)
            /// 排着
            case queued
            /// 这一轮跑完了也没做出来
            case missed
        }
        var id: String
        var title: String
        var phase: Phase
    }

    static func place(_ c: AICard, _ st: AICardState, used: Bool, permission: Bool = false) -> Place {
        if st.dropped != nil || st.stale { return .withdrawn }
        if st.ended { return .finished }
        if st.ignored { return .closed }
        if permission || c.isDecision { return used ? .decided : .waiting }
        return .now
    }

    /// 没点过哪一栏时停在哪：有结果就「现状」，还没有就「计划」，都没有才「已完成」
    static func autoTab(plan: Int, now: Int, done: Int) -> AgentFolderTab {
        if now > 0 { return .now }
        if plan > 0 { return .plan }
        return done > 0 ? .done : .now
    }

    /// picked：你这一轮点过的那一栏（nil = 没点过，照 autoTab）；planned：这一轮计划里一共几件；reading：阅读区里正读的那张
    static func list(picked: AgentFolderTab?, tasks: [Task], planned: Int, items: [Item], reading: String?) -> AgentFolderList {
        var waiting: [AgentFolderRow] = [], fresh: [AgentFolderRow] = [], earlier: [AgentFolderRow] = []
        var decided: [AgentFolderRow] = [], finished: [AgentFolderRow] = [], closed: [AgentFolderRow] = [], withdrawn: [AgentFolderRow] = []
        var unseenNow = false

        for it in items {
            let c = it.card, st = it.state
            let title = c.title.isEmpty ? (it.permission ? "要你确认" : "一张卡") : c.title
            var row = AgentFolderRow(id: it.id, lead: .icon(c.icon, c.type), title: title, gist: c.gistLine)
            row.selected = it.id == reading
            switch place(c, st, used: it.used, permission: it.permission) {
            case .waiting:
                row.lead = .waiting
                row.amber = true
                if !st.busy.isEmpty { row.marks.append(.working("在办")); row.amber = false; row.lead = .spinner }
                else if let f = st.failed { row.gist = f }
                else if row.gist.isEmpty { row.gist = "等你拍板" }
                if st.isUnseen { unseenNow = true }
                waiting.append(row)
            case .now:
                if st.versionCount > 1 { row.marks.append(.version(st.versionCount)) }
                if !st.busy.isEmpty { row.marks.append(.working("在办")) }
                else if st.pendingCard != nil { row.marks.append(.fresh("有新版")) }
                else if st.isUnseen { row.marks.append(.fresh(st.version > 1 ? "刚更新" : "新")) }
                if st.isUnseen { unseenNow = true }
                if let line = st.statusLine, !line.isEmpty, c.gist == nil { row.gist = line }
                if it.earlier { earlier.append(row) } else { fresh.append(row) }
            case .decided:
                row.lead = .check(green: true)
                row.gist = it.doneLine ?? "拍过板了"
                decided.append(row)
            case .finished:
                row.lead = .check(green: false)
                row.gist = it.doneLine ?? "已结束"
                finished.append(row)
            case .closed:
                row.lead = .minus
                row.gist = it.doneLine ?? "关掉了"
                closed.append(row)
            case .withdrawn:
                row.lead = .undo
                row.gone = true
                row.gist = st.dropped.map { $0.isEmpty ? "撤回了" : "撤回了：" + $0 } ?? it.doneLine ?? "后来有更正"
                withdrawn.append(row)
            }
        }

        var doing: [AgentFolderRow] = [], queued: [AgentFolderRow] = [], missed: [AgentFolderRow] = []
        for t in tasks {
            var row = AgentFolderRow(id: "plan:" + t.id, lead: .ring, title: t.title.isEmpty ? t.id : t.title, gist: "", openable: false)
            switch t.phase {
            case .doing(let line):
                row.lead = .spinner
                row.gist = line.isEmpty ? "正在做，还没出结果" : line
                doing.append(row)
            case .queued:
                row.gist = "排在后面"
                queued.append(row)
            case .missed:
                row.gist = "这一轮没做出来"
                missed.append(row)
            }
        }

        let nPlan = doing.count + queued.count + missed.count
        let nNow = waiting.count + fresh.count + earlier.count
        let nDone = decided.count + finished.count + closed.count + withdrawn.count
        var out = AgentFolderList()
        out.counts = [.plan: nPlan, .now: nNow, .done: nDone]
        out.tab = picked ?? autoTab(plan: nPlan, now: nNow, done: nDone)
        out.showsTabs = !(nPlan == 0 && nDone == 0 && nNow <= 1)
        if !out.showsTabs { out.tab = .now }
        if unseenNow && out.tab != .now { out.dots.insert(.now) }

        func groups(_ parts: [(String, [AgentFolderRow])]) -> [AgentFolderGroup] {
            let live = parts.filter { !$0.1.isEmpty }
            // 只有一组、又是这一栏最平常的那组：不写组名
            if live.count == 1, live[0].0.isEmpty { return [AgentFolderGroup(title: nil, rows: live[0].1)] }
            return live.map { AgentFolderGroup(title: ($0.0.isEmpty ? "这一轮" : $0.0) + " · \($0.1.count)", rows: $0.1) }
        }
        switch out.tab {
        case .plan:
            if planned > 0 {
                let made = max(0, planned - nPlan)
                out.tally = nPlan == 0 ? "一共 \(planned) 件，都做出来了" : "一共 \(planned) 件：做出来 \(made) 件，还有 \(nPlan) 件"
            }
            out.groups = [("正在做", doing), ("排着的", queued), ("没做出来的", missed)].filter { !$0.1.isEmpty }
                .map { AgentFolderGroup(title: $0.0 + " · \($0.1.count)", rows: $0.1) }
            if nPlan == 0 { out.emptyLine = planned > 0 ? nil : "Agent 这一轮没有先列计划。" }
        case .now:
            out.groups = groups([("等你拍板", waiting), ("", fresh), ("之前几轮", earlier)])
            if nNow == 0 { out.emptyLine = nPlan > 0 ? "还没有结果，做出来的会放在这里。" : "现在没有还算数的卡。" }
        case .done:
            out.groups = [("你拍板的", decided), ("办完的", finished), ("你关掉的", closed), ("撤回的 · 只能看", withdrawn)].filter { !$0.1.isEmpty }
                .map { g in AgentFolderGroup(title: g.0.contains("只能看") ? "撤回的 · \(g.1.count) · 只能看" : g.0 + " · \(g.1.count)", rows: g.1) }
            if nDone == 0 { out.emptyLine = "还没有了结的。拍过板的、办完的、撤回的会放在这里。" }
        }
        return out
    }
}
