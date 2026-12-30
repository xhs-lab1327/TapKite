// AgentHandoffState.swift — 交回 Agent 的事：有哪些在等、会发生什么（Action）、要外壳去做什么（Effect）
//
// 单向数据流的一块（样板）：
//   外壳 / 定时器 ──Action──▶ AgentHandoffReducer（纯函数，改 State）──Effect──▶ AgentHandoffStore（改卡片、定时、发消息、记日志）
// State 只有 AgentHandoffStore 能改，改法只有发 Action；时间由 Action 带进来，卡片、有没有连上这些外面的情况由 AgentHandoffFacts 带进来。
import Foundation

/// 交回 Agent 的一件事（单张卡上点的，或一摞里并批交出去的）：等它按 id 回报；这一轮结束了还没回报、或者报了没成功，
/// 2 / 5 / 10 秒后各自动问一次「做了吗？」，3 次都不行才标琥珀找你。晚到的回报照样认
struct AgentHandoff: Equatable {
    enum Phase: Equatable {
        /// 交出去了，等回报
        case waiting
        /// 没回报 / 没成功，等着自动重试（retryAt 到点再问）
        case retry
        /// 自动重试也用完了：琥珀，「重试」「改一下」
        case failed
    }
    /// 第几件（同一个按钮又交一次是新的一件，旧的那件的定时不算数）
    let id: Int
    let cardId: String
    let key: String
    let action: AICardAction
    /// 一摞里交出去的（「处理过」里那一行）；false = 单张卡上点的
    let inDeck: Bool
    /// Agent 报过「还在做」（progress）的时间：这一轮结束时不算没回报，接着等（最多等 AgentHandoffReducer.inProgressMax）
    var progressAt: CFTimeInterval?
    var phase: Phase = .waiting
    /// 自动重试了几次
    var tries = 0
    var reason: String?
    var retryAt: CFTimeInterval = 0
    /// 交出去（或点「重试」）的时间：过程块标题写最近按的那件
    var started: CFTimeInterval
    /// 没成功以后你点开看过了：收起来不再为它闪琥珀（再没成功一次重新算）
    var acknowledged = false

    /// 回报用的 id（AICardProtocol.statusTarget）
    var target: String { AICardProtocol.statusTarget(cardId: cardId, key: key) }
}

struct AgentHandoffState: Equatable {
    /// 交回 Agent、还没有结果的（按回报 id）：等回报 / 等着自动重试 / 重试用完了（晚到的回报照样认）
    private(set) var items: [String: AgentHandoff] = [:]
    private(set) var lastID = 0

    /// 还在办的（等回报、等着自动重试）
    var isBusy: Bool { items.values.contains { $0.phase != .failed } }

    /// 按交出去的先后
    var sorted: [AgentHandoff] { items.values.sorted { ($0.started, $0.id) < ($1.started, $1.id) } }

    /// 回报的 id 说的是哪一件：正好是它；只写了卡片 id 的，算到这张卡最近交出去的那件
    func find(_ reported: String) -> AgentHandoff? {
        if let h = items[reported] { return h }
        let (card, key) = AICardProtocol.splitStatusTarget(reported)
        return key == nil ? sorted.last { $0.cardId == card } : nil
    }

    /// 只给 AgentHandoffReducer 用
    mutating func set(_ h: AgentHandoff) { items[h.target] = h }
    mutating func remove(_ target: String) { items[target] = nil }
    mutating func nextID() -> Int { lastID += 1; return lastID }
}

/// 发生了什么。at：什么时候（CACurrentMediaTime）
enum AgentHandoffAction: Equatable {
    /// 交给 Agent 了一件（同一个回报 id 之前那件不等了）
    case handedOff(cardId: String, key: String, action: AICardAction, inDeck: Bool, at: CFTimeInterval)
    /// Agent 报了 status；target 是在等的那件的
    case reported(target: String, ok: Bool, reason: String?, at: CFTimeInterval)
    /// Agent 报了 progress：还在做
    case progressed(target: String, note: String, at: CFTimeInterval)
    /// 报了「还在做」以后过了 inProgressMax；idle = 没在跑、后台也没东西
    case progressTimedOut(id: Int, idle: Bool, at: CFTimeInterval)
    /// 这一轮结束了；stopped = 你点了 ■
    case turnEnded(stopped: Bool, at: CFTimeInterval)
    /// 后台都跑完了好一会，Agent 还没动静
    case backgroundWentQuiet(at: CFTimeInterval)
    /// 自动重试到点了
    case retryDue(at: CFTimeInterval)
    /// 你点了琥珀的「重试」
    case retryTapped(target: String, at: CFTimeInterval)
    /// 有卡片撤回了 / 过时了
    case cardsChanged
    /// 你点开看过没成功的那几件了
    case acknowledged(targets: [String])
    /// 卡片关掉了
    case closed
}

/// 一张卡此刻的情况（只写用得着的）
struct AgentHandoffCard: Equatable {
    var title: String
    /// 撤回了 / 过时了：写在「处理过」那一行的原因
    var withdrawn: String?
}

/// 外面此刻的情况
struct AgentHandoffFacts: Equatable {
    /// 在等的几件各在哪张卡上；找不到的不在里面
    var cards: [String: AgentHandoffCard] = [:]
    /// 第 1、2、3 次自动重试前各等多久（AgentShellTiming.retries）
    var retries: [TimeInterval] = []
    /// 连着 Agent（发得出去）
    var connected = true
    /// 后台还在跑几件（Agent 把活放到后台就停下了，跑完它会自己接着做、再回报）
    var backgroundCount = 0
}

/// 要外壳去做的，按先后执行
enum AgentHandoffEffect: Equatable {
    enum TimerID: Hashable {
        /// 下一次自动重试
        case retry
        /// 报了「还在做」的那件最多再等多久
        case progress(Int)
    }
    /// 卡片（和「处理过」那一行）上的样子改成
    enum CardChange: Equatable {
        /// 等着自动重试：照样转圈，写一行小字
        case retryLater(note: String)
        /// 重试用完了：琥珀
        case gaveUp(reason: String, tries: Int)
        /// 自动问了一次
        case asked(note: String)
        /// 你点了「重试」：重新来
        case restarted
        /// Agent 说还在做
        case progress(note: String)
        /// 停下了
        case stopped
        /// 撤回了 / 过时了：不再等
        case withdrawn(reason: String)
        /// 已经标了没成功，又报了一个原因
        case reason(String)
    }
    case card(AgentHandoff, CardChange)
    /// 到点了把对应的 Action 发回来；同一个 id 再开就是重新定
    case startTimer(TimerID, at: CFTimeInterval)
    case cancelTimer(TimerID)
    /// 发一条隐藏消息问 Agent「做了吗？没做就做；做了就只回报 status」（几件合成一条）
    case ask([AgentHandoff])
    /// 告诉外面状态变了、重画
    case refresh
    case log(String)
}
