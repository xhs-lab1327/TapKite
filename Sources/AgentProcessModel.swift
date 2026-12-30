// AgentProcessModel.swift — 过程块要显示什么（外壳算好、块照着画）
import Cocoa

// MARK: - 过程块：这一轮在做什么（工具小图标 + 粗标题 + 灰字 + 转圈 / 箭头），点开看每一步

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

struct AgentProcessModel {
    /// 计划里一件：还没卡片 / 有结果了 ✓ / 等你拍板（琥珀点）/ 你点的交回 Agent 在做（转圈）/ 没办成（琥珀 !）
    enum ChipState { case done, wait, todo, running, failed }
    struct Chip: Equatable {
        var title: String
        var state: ChipState
        /// 它那张卡没看过：后面一个蓝点
        var unseen = false
    }
    struct Interjection: Equatable { var text: String; var reply: String?; var cut: Bool }
    /// 最近那句插话是长按说的、被接进了这个正在跑的对话：给一个「改成新对话」（其实是想另起一件事）
    var interjectionSplit = false
    var icons: [String] = []
    var title = ""
    var sub = ""
    var spinning = false
    var waiting = false
    var expanded = false
    var chips: [Chip] = []
    var interjections: [Interjection] = []
    var interjectionsOpen = false
    /// 这一轮的过程（按先后）：思考、计划在最前，再是工具每一步、Agent 过程中说的话（AgentNoteView .progress）、出错 / 权限那几行。
    /// 点开时排成一条：说的话整段写出来，两句话之间的工具调用折成一行「N 步 · …」（点了在原处展开这一段）
    var steps: [AgentItemView] = []
    /// 子 Agent 里的每一步：按发起它的那一步（steps 里的一个工具行）的 toolID 挂着。不是主 Agent 的一步：
    /// 那一步下面一行「子任务 · N 步」，点了在它下面展开；几步、几段都只数主 Agent 的
    var subSteps: [String: [AgentToolRow]] = [:]
    /// Agent 正在跑这一轮：点开时最下面一行写此刻在做什么（转圈 + 这一步，右边这一段已经几步）；nil = 没在跑
    var live: String?
    /// 点开时标题那行写什么（nil = 照 title）：在跑时眼前这一步已经写在最下面那行，标题只写「进行中」
    var openTitle: String?
    var elapsed: String?
    /// 接进来的这一轮：第一行「接着问 · 带上了 …」+「改成新对话」
    var via: AgentRoundVia?
    /// 直接回答的一轮（没用工具、没别的可写）：只有接进来那一行，不写标题，薄薄一条
    var headless = false
}
