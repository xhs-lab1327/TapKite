// AgentRailModel.swift — 卡片栏这一刻要显示什么（外壳按状态算好给进来）、卡片栏里点了什么报给外壳
import Cocoa

/// 卡片栏里的一张
struct AgentRailEntry {
    var id: String
    var card: AICard
    var state: AICardState
    var mode: AICardView.Mode
    /// 上一轮带过来的（标题那行的小字前加「上一轮 · 」）
    var previousRound = false
    /// 左上角蓝点（没看过 / 新版还没看）
    var unseen = false
    /// 标题那行一个小「忽略」（单独排着、还没拍的决策卡）
    var ignorable = false
}

/// 卡片栏这一刻要显示什么（外壳按状态算好）
struct AgentRailModel {
    /// 摊开 / 收起（结果卡一行行）/ 摞起
    enum Mode: String, CaseIterable {
        case list, rows, pile
        var title: String { switch self { case .list: return "摊开"; case .rows: return "收起"; case .pile: return "摞起" } }
    }
    typealias Layout = AgentRailLayout
    /// 栏头：卡片 N 张、k 件等你、现在的模式
    struct Header: Equatable {
        var count: Int
        var waiting: Int
        var mode: Mode
    }

    var header: Header?
    /// 权限确认卡 + 决策卡
    var top: [AgentRailEntry] = []
    /// 结果卡（这一轮的在前，上一轮带过来的在后）
    var results: [AgentRailEntry] = []
    var layout: Layout = .list
    /// 结果卡里哪几张有更新还没看（摞起时小圆点是蓝的）
    var unseen: Set<String> = []
    var used: [AIUsedItem] = []
    var openUsed: AgentRailEntry?
    /// 底边那条：你在翻卡片栏时新到的（「新到 N 条」）/ 看过的卡滚在外面、收着、摞在下面时更新了（「更新了 N 张」）；
    /// line 是最后一条的字，up = 第一条那张在上面（箭头朝上）
    struct Notice: Equatable {
        var text: String
        var line: String
        var up: Bool
    }
    var notice: Notice?
    /// 你打字开的这一轮没带过来、留在上一轮的几张（最多带 8 张）：结果卡下面一行「还有 N 张留在上一轮：… · 拿回来」，
    /// 不让卡片数悄悄从 9 变成 8（日报里排在最后的正好是「记忆的改动」「这一轮整理」，唯一能撤销的地方）
    struct LeftBehind: Equatable {
        var count: Int
        /// 那几张的标题（按先后）
        var titles: [String]
    }
    var leftBehind: LeftBehind?
    /// 要你拍板的叠成一摞（外壳算好：≥ 2 张、这一轮不在边做边报时才叠；权限确认卡不进）
    struct Deck {
        /// 一摞里的卡（最上面那张在前）
        var cards: [AgentRailEntry]
        /// 最上面这张是第几件（处理过的 + 1）、一共几件（处理过的 + 还剩的）
        var index: Int
        var total: Int
        /// 摊开：全部整张排出来，上面一行「还有 N 件要你拍板 · 收起」
        var spread = false
        /// 最上面这张是「稍后」放回来的
        var later = false
        /// 能按「稍后」、能摊开（还剩 ≥ 2 张、最上面这张没在办）
        var canDefer = true
        /// 能按「忽略」（最上面这张没在办、没待发）
        var canIgnore = true
    }
    var deck: Deck?
    /// 一摞里拍过板的那几件：「处理过 N 件」一块（在一摞下面）
    var processed: AgentProcessedModel?
    /// 「处理过」里点开看的那张原卡（只读）
    var openRow: AgentRailEntry?
    /// 卡片下面的标注（按写的先后）：跟在它那张卡后面，卡片不在栏里的单独排
    var notes: [AgentRailNote] = []
    /// 卡片夹（应用里外壳只给这个，上面那些都空着；上面那些是以前的排法，只有离屏测试还走）：卡片栏换成一块「清单 + 阅读区」，见 AgentFolder.swift
    var folder: AgentFolderModel?
    var isEmpty: Bool {
        if let folder { return folder.isEmpty }
        return top.isEmpty && results.isEmpty && used.isEmpty && deck == nil && processed == nil && notes.isEmpty && leftBehind == nil
    }
}

enum AgentRailEvent {
    case action(id: String, key: String, action: AICardAction)
    case select(id: String, option: Int)
    case reopen(id: String)
    case noneHint(id: String)
    case toggleCollapse(id: String)
    case tone(id: String, index: Int)
    case longPress(id: String)
    case openUsed(id: String)
    case heightChanged
    /// 栏头的摊开 / 收起 / 摞起，「摞着 i / n ⌄」（= 摊开），「收成一摞」（= 摞起）
    case mode(AgentRailModel.Mode)
    /// 一摞里翻：‹ ›（±1）
    case pileMove(Int)
    /// 一摞里点了某个小圆点
    case pilePick(id: String)
    /// 点了这张（卡片上任何地方）
    case touched(id: String)
    /// 指针进出这张
    case hover(id: String, inside: Bool)
    /// 点了顶上「有更新 · 换上」/「这张撤回了 · 收起」
    case applyPending(id: String)
    /// 你在滚卡片栏（滚轮 / 触控板 / 随航转来的滚动）：滚的过程中和停下时各报
    case userScrolled
    /// 点了底边那条「新到 N 条」/「更新了 N 张」
    case noticeTap
    /// 点了「还有 N 张留在上一轮 · 拿回来」
    case bringBack
    /// 指针在这张上挪动（停着不动的指针不算在操作）
    case pointerMoved(id: String)
    /// 卡片上的「改一下」（自动重试了 3 次还不行）
    case fix(id: String)
    /// 一摞：点了「要你拍板 i / n ⌄」（摊开）/ 摊开后的「收起」
    case deckSpread(Bool)
    /// 一摞：「稍后」（最上面这张放到最后）
    case deckLater
    /// 一摞：「忽略」（最上面这张不拍板、直接关掉）；单张决策卡标题那行的「忽略」
    case deckIgnore
    case ignore(id: String)
    /// 「处理过」里那一行的「撤销」「重试」「改一下」、点了那一行（看原卡）
    case deckUndo(id: String)
    case deckRetry(id: String)
    case deckFix(id: String)
    case deckRow(id: String)
    /// 视图卡的画布：交回改、画布里点了声明过的动作、拦下了、再画一次、放大、查过显示了、没画成
    case canvas(id: String, event: AICardView.CanvasEvent)
    /// 卡片下面的标注：打字、回车记下、点了接着改、去掉、高度变了
    case note(id: String, event: AgentNoteEvent)
    /// 卡片夹：点了顶上哪一格、清单里哪一行、阅读区的关闭
    case folder(AgentFolderEvent)
}
