// AgentShelfModel.swift — 胶囊架的尺寸、时间，和一次对话收在右上角时的几样数据
import CoreGraphics
import Foundation

enum AgentShelfMetrics {
    /// 胶囊架顶边离屏幕可见区顶边（右上角展开的卡顶边也在这）
    static let top: CGFloat = 10
    static let right: CGFloat = 12
    static let height: CGFloat = 44
    static let capsule: CGFloat = 248
    static let dot: CGFloat = 44
    static let gap: CGFloat = 8
    static let maxDots = 4
    /// 窗口四周留给琥珀光晕的透明边
    static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)
    static let panelWidth: CGFloat = 330
    static let zone = CGSize(width: 420, height: 60)
    static let recentMax = 5
    /// 任务面板「星标」一节最多几行（更多的在菜单栏、记录页里）
    static let starredMax = 6
}

/// 4a 的几个时间（照稿里 RULE / STALE_S / ARCH_S；测试里调短）
struct AgentShelfTiming: Equatable {
    /// 手边的卡在用工具、这么久没出新的回答 → 算长任务，收到右上角
    var quickReply: TimeInterval = 5
    /// 1 分钟规则
    var rule: TimeInterval = 60
    /// 快到点前多久出现琥珀倒计时细线
    var countdown: TimeInterval = 8
    /// 设置里的「分钟」是多少秒（变淡 / 归档）
    var minute: TimeInterval = 60
    /// 按住胶囊多久算长按（任务面板）
    var longPress: TimeInterval = 0.52
    /// 多久看一次（计时、胶囊上的字）
    var tick: TimeInterval = 0.25
    /// 指针停在圆点上多久才展开（划过去不算）
    var hoverIntent: TimeInterval = 0.12
    /// 指针离开后多久收回（挪到旁边那个圆点：一次换过去，不先收再开）
    var hoverLeave: TimeInterval = 0.16
}

/// 一次对话在哪
enum AgentDock: Equatable {
    /// 手边：刚问完的、拖出来的
    case float
    /// 右上角收成胶囊 / 圆点
    case shelf
    /// 右上角展开（精简卡或完整卡）
    case expanded
    /// 归档：只在任务面板里
    case archived
}

/// 「下一个等你的」那一行
struct AgentNextWaiting: Equatable {
    var topic: String
    var count: Int
    var bundleIDs: [String?]
    var target: ObjectIdentifier
}

/// 胶囊下面那行字和右边的小记号
struct AgentShelfStatus: Equatable {
    enum Tone: Equatable { case plain, amber, green, blue }
    var line: String
    var ind: String
    var tone: Tone = .plain
}

/// 标了星、现在没开着的对话（任务面板「星标」一节；记录由调用方给，胶囊架不认识对话记录）
struct AgentShelfStarred: Equatable {
    let id: UUID
    let topic: String
    let bundleID: String?
    let updated: Date
}

/// 开着的一次对话（随时记下来：重启 / 重新安装后照样放回胶囊架，接回原来的会话）
struct AgentOpenConversation: Codable, Equatable {
    /// 对话记录的 id（AgentCardShell.conversationKey）
    let key: String
    let bundleID: String?
    /// 归档着（只在任务面板里）；其余（手边 / 收着 / 展开着）都放回胶囊架收着
    let archived: Bool
    let main: Bool
    /// 做完了你看过没有（没看过的放回去照样闪琥珀）
    let seen: Bool
}

/// 按记录重开一张卡、直接收在胶囊架上（不经过手边、不飞、不抢焦点）接上会话之后是什么样子（AgentShelf.finishRestore）
enum AgentShelfArrival: Equatable {
    /// 在跑：设置页在后台接着办（RecordDriver），接上就发这一轮 —— 圆点在转，算你看过（你刚在页面上点的）；
    /// 之后要确认、要拍板、做完了全照收着的规矩（琥珀、原地展开精简卡）
    case running
    /// 刚做完没看：自动任务的结果（presentBackgroundResult）—— 照刚做完的规矩找你：没别的展开着就原地展开精简卡，否则在圆点上闪琥珀
    case fresh
    /// 看过了：重启放回上次看过的 —— 安静地收着（上次就没拍的板照样闪琥珀，但不自己展开）
    case seen
    /// 没看过、上次已经找过你：重启放回上次没看的 —— 琥珀，但不自己展开
    case unseen

    /// 接不上会话（卡上是出错的那一行）时：设置页发起的那一轮没发出去 → 当成刚做完没看（找你）；自动任务的结果照旧只闪琥珀、不自己展开
    /// （以前接不上时不清「找过你」的标记，保持不变）；重启放回的照旧
    var afterFailure: AgentShelfArrival {
        switch self {
        case .running: return .fresh
        case .fresh: return .unseen
        case .seen, .unseen: return self
        }
    }

    /// 放好以后算不算你看过
    var countsAsSeen: Bool { self == .seen || self == .running }

    /// 放好以后记不记「已经找过你」（wants：现在要不要找你）。
    /// 刚做完没看：不记 —— 下一次看（每 0.25 秒、状态一变）就照刚做完的规矩找你。
    /// 别的照重启放回的规矩：上次就要你拍板 / 没看的照样闪琥珀，但不自己展开
    func flagged(wants: Bool) -> Bool { self == .fresh ? false : wants }
}
