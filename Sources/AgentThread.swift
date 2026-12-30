// AgentThread.swift — 一次 Agent 对话记着的东西
import Foundation

/// 一次 Agent 对话：卡片、会话、记录，和「接着问还是新开」要用的（最近一次喂给它的长按、最近活动、检查点）
final class AgentThread {
    let card: AgentCard
    let session: AgentSession
    let log: ConversationLog
    /// 候选的 id：有对话记录时是记录的 id（关掉后在「最近」里也认得）
    let key: String
    /// 最近一次喂给它的长按（首问、接着问）：判断下一次长按是不是同一件事时比应用、窗口
    var scene: AskScene?
    /// 最近一次发问 / 收到 Agent 的东西（用户碰卡片另算：card.lastTouched）
    var lastActive = Date()
    /// 这一轮是从别的窗口长按接进来的：「改成新对话」截回这里（开了新的一轮、改了之前的话就作废）
    var checkpoint: RouteCheckpoint?
    /// 「改成新对话」之后，下一条发给 Agent 的话前面带的「刚才那一轮作废」（带过就清掉）
    var discardNote: String?
    /// 最近一次被接进来当插话的长按（这个对话正在跑时）：插话那行点「改成新对话」时用它另开
    var interjectedAsk: AgentAsk?
    /// 这一轮停下后要做的（「改成新对话」等 cancelled）；会话结束这一轮 / 出错 / 卡片关掉时调一次
    var afterStop: (() -> Void)?
    /// 关掉了、为接着问又在手边重新打开的：「改成新对话」后关回去
    var reopened = false
    /// 发起时 / 最近一次接着问时长按的输入框（草稿卡上「插入到 <App>」插回这里；不在输入框上长按的不换）
    var origin: AskField?

    init(card: AgentCard, session: AgentSession, log: ConversationLog, key: String) {
        self.card = card
        self.session = session
        self.log = log
        self.key = key
    }

    func takeDiscardNote() -> String? {
        defer { discardNote = nil }
        return discardNote
    }

    func stopped() {
        guard let f = afterStop else { return }
        afterStop = nil
        f()
    }
}

/// 接着问之前的样子：卡片上有几轮、记录里有几句用户的话（「改成新对话」截回这里），和那次长按（在原处另开）
struct RouteCheckpoint {
    let ask: AgentAsk
    let round: Int
    let historyUser: Int
}

/// 关掉不久的对话（还在任务面板「最近」里）：5 分钟内的长按也能接着它问，在手边重新打开
struct ClosedThread {
    let id: UUID
    let topic: String
    let lastQuestion: String
    let scene: AskScene?
    let bundleID: String?
    let closedAt: Date
}

/// 要往一份对话里接一轮时，它在右上角的情况（AgentConversations.holdForTaskRound）
enum AgentThreadHold {
    /// 没开着
    case free
    /// 开着、空闲：已经先关掉了；接好以后调 reopen 重新打开
    case released(reopen: () -> Void)
    /// 这一次接不了
    case busy
}
