// AgentProcessRules.swift — 过程块的纯规则：标题那行写什么、点开以后那一条怎么排、一段放哪几步、各处的字
import Foundation

/// 这一轮是在别的窗口长按、接进这个对话的（审阅页 #route）：过程块第一行「接着问 · 带上了 Numbers「Q4 预算」的内容」+「改成新对话」
struct AgentRoundVia: Equatable {
    /// 标签第一段的颜色：接着问 绿 / 拿不准 琥珀 / 主会话 白（照稿里 .viar em.vj / .vg / .vm）
    enum Tone: Equatable { case sure, unsure, main }
    /// 「接着问」「拿不准 · 先接着问」「主会话 · 接着问」（AgentRouter.carriedParts）
    var label: String
    /// 带上的地方（「Numbers「Q4 预算」」「访达 窗口」）；nil = 不知道长按在哪
    var place: String?
    var tone: Tone = .sure
    /// 那次长按的应用（行首的小图标）
    var bundleID: String?

    /// 整行字
    var text: String { place.map { label + Self.lead + $0 + Self.tail } ?? label }
    /// 和 AgentRouter.carriedText 一样（外壳不依赖判断逻辑）
    static let lead = " · 带上了 ", tail = "的内容"
}

/// 计划里的一件
struct AgentPlanChip: Equatable {
    /// 计划里一件：还没卡片 / 有结果了 ✓ / 等你拍板（琥珀点）/ 你点的交回 Agent 在做（转圈）/ 没办成（琥珀 !）
    enum State { case done, wait, todo, running, failed }
    var title: String
    var state: State
    /// 它那张卡没看过：后面一个蓝点
    var unseen = false

    /// 鼠标停上去、读出来的状态
    var tip: String {
        switch state {
        case .done: return "做好了"
        case .wait: return "等你拍板"
        case .todo: return "还没做"
        case .running: return "在办"
        case .failed: return "没办成"
        }
    }
}

/// 这一轮里你插的一句、Agent 回的话（还没回 = nil）
struct AgentInterjection: Equatable { var text: String; var reply: String?; var cut: Bool }

/// 标题那行写什么、右边露哪一样
struct AgentProcessHead: Equatable {
    var title: String
    var sub: String
    var spinner: Bool
    var waitDot: Bool
    var chevron: Bool

    /// progress：点开着在跑时的灰字（AgentBlockText.progress）
    init(title: String, sub: String, openTitle: String?, expanded: Bool, live: Bool, spinning: Bool, waiting: Bool, progress: String) {
        // 点开着在跑：此刻这一步写在最下面那行，标题只写「进行中」、灰字写说了几句做了几步，转圈也在下面那行
        let liveOpen = expanded && live
        self.title = liveOpen ? (openTitle ?? title) : title
        self.sub = liveOpen ? progress : sub
        spinner = spinning && !liveOpen
        waitDot = waiting && !spinning
        chevron = !((spinning && !liveOpen) || waiting)
    }
}

/// 点开以后那一条怎么排：思考、计划在最上面；Agent 说的话一段一段；两句话之间的工具调用（连着的）折成一段；出错、权限那几行原样放。
/// 行按它在 steps 里是第几个指
struct AgentProcessPlan: Equatable {
    /// 过程里的一行是什么
    enum Step: Equatable {
        /// 主 Agent 的一步；kids：它发起了子 Agent
        case tool(kids: Bool)
        /// Agent 过程中说的一段话
        case message(String)
        /// 思考、计划
        case pinned
        /// 出错、权限那几行
        case item
    }
    /// 连着的几步（live：在跑时最下面那行；这一段还一步都没有时是空的）
    struct Run: Equatable { var steps: Range<Int>; var live: Bool }
    enum Row: Equatable {
        case item(Int)
        /// 「更早的 N 句话」
        case earlier
        /// latest：最新那句；caption：上面那一小行（「回你插的话」）
        case message(Int, latest: Bool, caption: String?)
        case run(Run)
    }
    /// 一次最多放多少句说的话（连同它们之间折起来的那几行）：只放最后这些，更早的收成最上面一行「更早的 N 句话」，点了再放一批
    static let messagePage = 20

    var rows: [Row] = []
    /// 所有的段（没放进来的也在）
    var runs: [Run] = []
    /// 说了几句、主 Agent 做了几步（子 Agent 里的不算）、有几步发起了子 Agent
    var said = 0, toolCount = 0, groupCount = 0
    /// 没放进来的更早的话有几句（= 从第几句放起）
    var hidden = 0
    /// 整轮只有一段、一句话都没说：点开整块就是要看这几步，这一段默认开着（在跑时它就是最下面那行，照样折着）
    var sole = false
    /// 回复已经作为一段话排在这一条里的插话（第几句）：插话那行下面不再重复写一遍回复
    var replies = Set<Int>()

    init() {}

    /// from：从第几句话放起（点开时定下，跑着时新来的接在后面，前面放进来的不动）；nil = 还没定，只放最后一批
    init(steps: [Step], live: Bool, from: Int?, interjections: [AgentInterjection]) {
        enum Entry { case pinned(Int), item(Int), message(Int), run(Run) }
        var es: [Entry] = []
        var texts: [String] = []
        var start: Int?
        func close(_ end: Int, live: Bool = false) {
            guard live || start != nil else { return }
            es.append(.run(Run(steps: (start ?? end)..<end, live: live)))
            start = nil
        }
        for (i, s) in steps.enumerated() {
            if case .tool(let kids) = s {
                start = start ?? i
                toolCount += 1
                if kids { groupCount += 1 }
                continue
            }
            close(i)
            switch s {
            case .message(let t): es.append(.message(i)); texts.append(t.trimmingCharacters(in: .whitespacesAndNewlines))
            case .pinned: es.append(.pinned(i))
            default: es.append(.item(i))
            }
        }
        // 在跑：最后这一段（最近一句话之后的）就是最下面那行
        close(steps.count, live: live)

        runs = es.compactMap { if case .run(let r) = $0 { return r }; return nil }
        said = texts.count
        // 只放最后一批话
        hidden = from ?? max(0, said - Self.messagePage)
        sole = runs.count + groupCount == 1 && texts.isEmpty
        // 插话的回复已经是这一条里的一段话：那段上面写一小行「↪ 回你插的话」，插话那行下面就不再重复整段回复
        var replyOf: [Int: Int] = [:]
        for (i, it) in interjections.enumerated() {
            guard let r = it.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty,
                  let n = texts.indices.first(where: { replyOf[$0] == nil && texts[$0] == r }) else { continue }
            replyOf[n] = i
        }
        var pinned = 0
        var n = 0            // 到第几句话了
        for e in es {
            // 第一句放进来的话之前的都不放（思考、计划除外）
            let shown = hidden == 0 || n > hidden || { if case .message = e { return n == hidden }; return false }()
            switch e {
            case .pinned(let i): rows.append(.item(i)); pinned += 1
            case .item(let i): if shown { rows.append(.item(i)) }
            case .message(let i):
                defer { n += 1 }
                guard shown else { continue }
                var caption: String?
                if let k = replyOf[n] {
                    replies.insert(k)
                    // 最近那句插话的原话就写在上面「你插了 N 句」那行，不再重复；更早的写出是哪一句
                    caption = k == interjections.count - 1 ? "回你插的话" : "回你插的「\(AgentBlockText.oneLine(interjections[k].text))」"
                }
                rows.append(.message(i, latest: n == said - 1, caption: caption))
            case .run(let r): if shown { rows.append(.run(r)) }
            }
        }
        if hidden > 0 { rows.insert(.earlier, at: min(pinned, rows.count)) }
    }
}

/// 点开的那几段（按段的名字记）：开着没有、从第几步放起
struct AgentRunPaging: Equatable {
    /// 一段一次最多放进窗口多少步：几百步的一段全放进来，点一下要卡一两秒（每一行都要进窗口、排版、淡入淡出），
    /// 之后系统画这几百层还要再卡几秒。只放这一段最后的一批（最新的在最下面），更早的收成最上面一行「前面还有 N 步」，点了往前再放一批
    static let page = 40
    /// 点过的段：开着 / 收着（没点过的按默认：整轮只有这一段、一句话都没说、又不在跑时开着，别的都折着）
    private(set) var open: [String: Bool] = [:]
    /// 开着的段要放多少步（page 的倍数；没记 = 一批）
    private var limit: [String: Int] = [:]
    /// 开着的段从第几步放起（点开时定下：最后一批；之后新来的接在后面、前面放进来的不动；点「前面还有」往前挪一批）
    private(set) var from: [String: Int] = [:]

    /// 开着的一段从第几步放起。点开时定在最后一批的头上；之后新来的接在后面，前面放进来的不动（你正看着的不跳）。
    /// 跑着时接出来的比要的多出一整批了，才从前面收掉一批：开着放几个小时也不会攒到几百步（那样点一下又要卡几秒）
    mutating func firstStep(_ key: String, total: Int) -> Int {
        let want = limit[key] ?? Self.page
        let tail = max(0, total - want)
        var first = min(from[key] ?? tail, tail)
        if total - first > want + Self.page { first = tail }
        from[key] = first
        return first
    }

    mutating func toggle(_ key: String, to on: Bool) {
        open[key] = on
        limit[key] = nil      // 收起、再点开：又只放最后一批
        from[key] = nil
    }

    /// 点了「前面还有 N 步」：往前再放一批
    mutating func showMore(_ key: String) {
        limit[key] = (limit[key] ?? Self.page) + Self.page
        from[key] = max(0, (from[key] ?? 0) - Self.page)
    }

    /// 这一轮不再有的（换了一轮、工具作废了）不留着
    mutating func keep(_ keys: Set<String>) {
        open = open.filter { keys.contains($0.key) }
        limit = limit.filter { keys.contains($0.key) }
        from = from.filter { keys.contains($0.key) }
    }
}

/// 中间一列的块里各处写的字
enum AgentBlockText {
    /// 没用工具、直接答的一轮
    static let direct = "直接回答"

    /// 换行、连着的空白压成一个空格（单行显示用）
    static func oneLine(_ s: String) -> String {
        guard s.contains(where: { $0.isNewline || $0 == "\t" }) else { return s }
        return s.split(whereSeparator: { $0.isNewline || $0 == "\t" }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// 点开着在跑时标题那行的灰字
    static func progress(said: Int, steps: Int, groups: Int) -> String {
        let groups = groups > 0 ? " · \(groups) 个子任务" : ""
        if said > 0 && steps > 0 { return "说了 \(said) 句 · 做了 \(steps) 步" + groups }
        if said > 0 { return "说了 \(said) 句" }
        return steps > 0 ? "做了 \(steps) 步" + groups : "刚开始"
    }

    /// 折起来那一行的提示：这一段用到的前几样（每一步的标题，去重，按先后；一行放不下尾部省略，点开就是每一步）
    static func hint(_ titles: some Sequence<String>) -> String {
        var seen: [String] = []
        for t in titles {
            let s = oneLine(t).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty, !seen.contains(s) {
                seen.append(s)
                if seen.count == 6 { break }
            }
        }
        return seen.joined(separator: "、")
    }

    /// 在跑的那行下面：这一步发起的子 Agent 此刻在做什么（now）、做了几步
    static func children(now: String?, steps: Int) -> String {
        now.map { "子任务在做：" + oneLine($0) + " · 做了 \(steps) 步" } ?? "子任务做了 \(steps) 步"
    }

    /// 「前面还有 N 步 · 再看 40 步」
    static func moreSteps(_ rest: Int) -> String {
        let more = min(rest, AgentRunPaging.page)
        return more == rest ? "前面还有 \(rest) 步 · 都放出来" : "前面还有 \(rest) 步 · 再看 \(more) 步"
    }

    /// 「更早的 N 句话 · 再看 20 句」
    static func earlierMessages(_ hidden: Int) -> String {
        let more = min(hidden, AgentProcessPlan.messagePage)
        return more == hidden ? "更早的 \(hidden) 句话 · 都放出来" : "更早的 \(hidden) 句话 · 再看 \(more) 句"
    }

    /// 插话那一行的小标签：都是你说的「你插了 N 句」，都是自动任务发回来的「自动任务插了 N 句」，两样都有「插进来 N 句」
    static func interjectionsTitle(_ texts: [String]) -> String {
        let auto = texts.filter(AICardReplay.notSaidByUser).count
        return auto == 0 ? "你插了 \(texts.count) 句" : auto == texts.count ? "自动任务插了 \(texts.count) 句" : "插进来 \(texts.count) 句"
    }
}
