import Cocoa

// MARK: - 一轮

final class AgentShellRound {
    enum SegmentKind: Equatable {
        case question
        case interjection
        /// 卡片上点的交回 Agent；idle = 当时没在运行（Agent 只是回一句，不当结论）
        case cardAction(idle: Bool)
        /// 画布自检交回 Agent 改（【画布自检】）：回的是改好的画布，不当结论
        case canvasFix(idle: Bool)

        var isCanvasFix: Bool { if case .canvasFix = self { return true } else { return false } }
    }
    struct Segment {
        var kind: SegmentKind
        /// 卡片上点的交回 Agent 的这一段：点的是什么（「在卡片「挑一个时间」上点了「发邀请」」）。Agent 回了一整段时这一段升成正式的一轮，
        /// 这句就是那一轮的问题；自动重试问的「做了吗」没有
        var label: String?
        var prose = ""
        var cardIDs: [String] = []
        /// 最后一次工具调用开始时已经写出来的正文：算过程（「我查一下明天两地的天气。」），不进结论
        var cutText = ""
        /// 这一轮跑完了（之后工具后面还是没字，就整段当结论）
        var finished = false
        /// Agent 发来的原文（带 tapkite 块）：记进对话记录，从记录重新打开时卡片照样出来
        var raw = ""

        /// 工具调用之后写的（结论那部分）
        var after: String {
            guard !cutText.isEmpty else { return prose }
            if prose.hasPrefix(cutText) { return String(prose.dropFirst(cutText.count)) }
            // 正文前面变了一点（收尾时末尾半个围栏露出来之类）：按相同的前缀切
            var i = prose.startIndex, j = cutText.startIndex
            while i < prose.endIndex, j < cutText.endIndex, prose[i] == cutText[j] {
                i = prose.index(after: i)
                j = cutText.index(after: j)
            }
            return String(prose[i...])
        }
    }
    final class Interjection {
        let text: String
        /// Agent 接到这句以后说的第一段话（整段，到它接着去动手为止；边写边更新）
        var reply: String?
        /// 那段话说完了（Agent 接着去调工具了）：不再跟着后面写的字变
        var replyDone = false
        let cut: Bool
        /// 长按说的、被接进这个正在跑的对话的：可以「改成新对话」
        var splittable = false
        init(text: String, cut: Bool) { self.text = text; self.cut = cut }
    }
    struct ToolInfo {
        var title: String
        var kind: AgentToolKind
        var status: String
    }

    var question: String
    let started = Date()
    var ended: Date?
    /// 运行中收到过 Agent 的东西（回放的旧轮次没有，不显示用时）
    var live = false
    /// 这一轮是在别的窗口长按接进来的（过程块第一行「接着问 · 带上了 …」+「改成新对话」）
    var via: AgentRoundVia?
    // 过程
    var thought: AgentThoughtView?
    var plan: AgentPlanView?
    var steps: [AgentItemView] = []
    var toolOrder: [String] = []
    var toolInfo: [String: ToolInfo] = [:]
    /// 子 Agent 里的每一步：按发起它的那一步（主 Agent 的一步）的 id 挂着，按先后（不在 steps / toolOrder 里，不算主 Agent 的步数）
    var subSteps: [String: [AgentToolRow]] = [:]
    /// 子 Agent 里的一步挂在哪一步下面（子 Agent 里又开的子 Agent 也挂在最外面那一步下面）
    var subParent: [String: String] = [:]
    var errors: [String] = []
    var stopped = false
    var cardPlan: [(id: String, title: String)] = []
    /// 过程块点开 / 收起：nil = 没点过，照默认（在跑问题 / 插话时开着，Agent 过程中说的话看得见；跑完收起），见 AgentCardShell.processShown
    var processOpen: Bool?
    // 结论（每段的正文）
    var segments: [Segment]
    var interjections: [Interjection] = []
    var interjectionsOpen = false
    // 卡片
    var order: [String] = []
    var cards: [String: AICard] = [:]
    var states: [String: AICardState] = [:]
    var permIDs: [String] = []
    var openUsed: String?
    /// 上一轮带过来的卡（和上一轮是同一个 AICardState 对象）：没拍的决策卡在前、结果卡在后（你打字开的一轮最多 8 张），再是你拿回来的；
    /// 卡片和状态也放在 cards / states 里，按钮、回报、账本照常按 id 找
    var carried: [String] = []
    /// 拍过板的卡又被更新：旧的过时，换成更正卡（id-fix）；之后 Agent 再报旧 id，就是在说那张更正卡
    var alias: [String: String] = [:]
    /// 卡片栏：手动选过的排法（nil = 没选过：结果卡到设置里的张数就自动摞起）、摞起时最上面那张（换轮时跟着带过来的卡一起过来，见 carry）
    var railMode: AgentRailModel.Mode?
    var pileTop: String?
    /// 卡片夹：这一轮你点过的那一栏（nil = 没点过：有结果停在「现状」，还没有停在「计划」）
    var folderTab: AgentFolderTab?
    /// 「往前 N 轮」里这一轮那一项（做好的留着，内容没变不重做）
    var historyCache: (key: String, item: AgentHistoryItem)?
    /// 交回 Agent 的事做完后写的字（过程块标题；在做时的「发送中…」按还在办的那件现算）
    var actionDone: String?
    var actionReply: String?
    // 一摞（要你拍板的 ≥ 2 张时叠起来，这一轮不在边做边报时才叠；叠过以后这一轮一直按一摞办，只剩 1 张时照常展开）
    var deckOn = false
    /// 一摞里的卡（最上面那张在前；确认类排前面，再按到的先后；「稍后」放到最后，撤销回到最上面）
    var deckQueue: [String] = []
    /// 拍过板的（「处理过 N 件」，按翻走的先后）
    var deckRows: [AgentDeckRow] = []
    /// 摊开了（全部整张排出来）
    var deckSpread = false
    /// 「处理过」里点开看原卡的那一行
    var openRow: String?
    /// 上一轮带过来、还没办完的「处理过」那几行的卡（只在「处理过」里，不当卡片排）
    var rowCarried: [String] = []
    /// 写作类要求、没有草稿卡时，结论行「插入到 <App>」插成什么样了（nil = 还没按）
    var answerInsert: AgentAnswerInsertState?

    init(question: String) {
        self.question = question
        segments = [Segment(kind: .question)]
    }

    var tools: [AgentToolRow] { steps.compactMap { $0 as? AgentToolRow } }

    /// 结论：最近一段工具调用之后写的正文（之前写的是过程，放进过程块）；这一段跑完了工具后面还是没字，就整段当结论。
    /// 没在运行时点的按钮，Agent 回的那句不算结论
    var conclusion: String {
        // 画布自检交回去改时回的那几句（「改好了」）不顶掉原来的结论；之前一句结论都没有时才用
        for skipFix in [true, false] {
            for s in segments.reversed() where s.kind != .canvasFix(idle: true) && !(skipFix && s.kind.isCanvasFix) {
                // 卡片上点的按钮：Agent 只回一句的（「发出去了」）放在过程块里，不顶掉结论；回了一整段的（办完的结果、接下来怎么办）
                // 就是新的结论 —— 原来那段说的是拍板之前的事（「有两条路…」），再留着就和卡片对不上了
                if s.kind == .cardAction(idle: true), !Self.substantial(s.prose) { continue }
                let a = s.after
                if !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return a }
                if s.finished && !s.prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s.prose }
            }
        }
        return ""
    }

    /// 不只是一句话的回答（超过 80 个字，或者分了段）
    static func substantial(_ prose: String) -> Bool {
        let t = prose.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 80 || t.contains("\n")
    }

    /// 这一段的过程那部分（最后一次工具调用之前写的）
    var progress: String { segments.last?.cutText ?? "" }

    var hasBusyCards: Bool { states.values.contains { !$0.busy.isEmpty } }

    /// 这一轮的卡 + 带过来的卡（卡片栏的顺序；不含权限确认卡）
    var allIDs: [String] { order + carried }

    /// 卡片和状态（账本用；含带过来的、「处理过」里带过来的，不含权限确认卡）
    var cardStates: [(AICard, AICardState)] { (allIDs + rowCarried).compactMap { id in cards[id].flatMap { c in states[id].map { (c, $0) } } } }

    /// Agent 说的 id 现在指哪张（拍过板后更正了的，指更正卡）
    func resolve(_ id: String) -> String {
        var cur = id, n = 0
        while let next = alias[cur], next != cur, n < 8 { cur = next; n += 1 }
        return cur
    }
}

/// 结论行整段插进去的那一下（写作类要求、没有草稿卡时）
final class AgentAnswerInsertState {
    var look: AgentAnswerInsert
    var undo: ((@escaping (Bool) -> Void) -> Void)?
    init(_ look: AgentAnswerInsert) { self.look = look }
}
