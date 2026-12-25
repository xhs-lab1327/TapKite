// RecordDriveRules.swift — 设置页在后台接着办（RecordConversations 的实现，RecordDriver）里「决定做什么」的那部分：纯函数，不碰窗口、会话和对话记录
//
// - 走哪条路（route）：记录在不在、「保存语音与对话记录」开没开、这份对话有没有开着的卡（在手边 / 收着 / 展开着 / 归档着、接没接上会话、在不在跑）、
//   后端能不能用 → 在开着的那张上发（在跑就当插话，照对话卡片里运行中再发的规矩）/ 按记录重开一张直接收进胶囊架再发 / 不接（一句给用户看的原因）。
// - 卡片上那个按钮现在还能不能交出去（actionRefusal）：卡不在了、过时 / 撤回 / 结束了、在办、办过了、刚更新了。
// - 哪份对话的情况变了要发通知（RecordActivityTracker）：开始跑、停下、开始 / 结束等你马上发；只有「这一步」那句字变了的最多 1 秒一次
//   （Agent 想的那几句是流式的，每个增量都会换字）。
// - 从发起处飞到右上角怎么飞（flight）：起点、终点、时长；减弱动态效果、没有起点、没地方落时不飞；设置窗口和胶囊架不在同一块屏幕时，
//   从胶囊架那块屏幕上离起点最近的地方飞一个圆点进去（窗口跨不了屏幕，跨过去那半截看不见）。
// 只依赖 Foundation / CoreGraphics 和卡片模型（AICardModel / AICardProtocol）、约定（RecordConversations）：测试单独编（Tests/RecordDriverTests）
import Foundation
import CoreGraphics

/// 这份记录现在开着的那张对话卡片
struct RecordOpenCard: Equatable {
    enum Place: Equatable { case hand, shelf, expanded, archived }
    var place: Place
    /// 接上会话了（没接上 = 刚按记录重开、还在接回）
    var connected: Bool
    /// 这一轮在跑（Agent 在回答）
    var running: Bool
}

/// 发之前查的那几样
struct RecordDriveFacts: Equatable {
    var recordExists: Bool
    var keepHistory: Bool
    /// 接回原来的会话 / 新开一个用得上的后端有没有（只在要重开时看）
    var backendReady: Bool
    var open: RecordOpenCard?
}

enum RecordDriveRoute: Equatable {
    case refuse(String)
    /// 在开着的那张上发，它在哪就留在哪。interject：它正在跑 → 照对话卡片里运行中再发的规矩当插话（话插进去、按钮的隐藏消息插进这一轮）；
    /// unarchive：归档着的先放回胶囊架收着（不展开、不拿到手边）
    case openCard(interject: Bool, unarchive: Bool)
    /// 没有开着的：按记录重开一张、直接收在胶囊架上（在跑），接回原来的会话后发
    case reopen
}

/// 自动任务发回这份对话的一轮走哪条路（RecordDriveRules.eventRoute）
enum RecordEventRoute: Equatable {
    case refuse(String)
    /// 开着、空着：作为新的一轮发（归档着的先放回胶囊架收着）
    case round(unarchive: Bool)
    /// 开着、在跑、让插话、后端也插得进去：插话
    case interject
    /// 开着但现在发不了（在跑又不插话 / 插不进去、还在接回会话）：排着，空下来再发
    case queue
    /// 没有开着的：照记录重开一张收在胶囊架上，接回会话后发
    case reopen
}

enum RecordDriveRules {
    static let missing = "那份对话的记录已经不在了"
    static let historyOff = "「保存语音与对话记录」关着（设置 → 通用），这里没法接着办，到对话里继续"
    static let noBackend = "现在没有能用的 AI 助手（没登录或没装好）"
    static let connecting = "这份对话正在接回，稍等一下再发"
    static let emptyText = "要说的话是空的"
    static let notAgent = "这个按钮不用交给 Agent"
    static let otherRecord = "这张卡不是这份对话里的"

    /// 走哪条路。开着的那张接上了会话就在它上面发（在跑也发：和对话卡片里一样，运行中再说一句是插话、点按钮是插进这一轮的隐藏消息）；
    /// 还在接回的不发（和对话卡片里没连上时点按钮一样，稍后再试）；没有开着的要后端能用才重开
    static func route(_ f: RecordDriveFacts, send: RecordSend, record: UUID) -> RecordDriveRoute {
        switch send {
        case .draft(let request):
            guard request.record == record else { return .refuse("追问不属于这份对话") }
            if request.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .refuse(emptyText) }
        case .text(let s):
            if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .refuse(emptyText) }
        case .action(let req):
            if !AICardSet.needsAgent(req.action) { return .refuse(notAgent) }
            if let c = req.conversation, c.uppercased() != record.uuidString { return .refuse(otherRecord) }
        }
        guard f.recordExists else { return .refuse(missing) }
        guard f.keepHistory else { return .refuse(historyOff) }
        if let o = f.open {
            guard o.connected else { return .refuse(connecting) }
            return .openCard(interject: o.running, unarchive: o.place == .archived)
        }
        guard f.backendReady else { return .refuse(noBackend) }
        return .reopen
    }

    /// 自动任务发回这份对话的一轮走哪条路。steers：这份对话的后端插得进话（插不进去的不为了这个停掉它正在跑的一轮，照样排着）。
    /// 和 route 不同的地方：它不是人在等着的一次点击，发不了的时候不拒绝、排着（在跑、还在接回会话）；记录不在了、没开对话记录、
    /// 后端用不了才算发不回去（调用方照常开后台会话跑这一次）
    static func eventRoute(_ f: RecordDriveFacts, event: RecordEvent, steers: Bool) -> RecordEventRoute {
        if event.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .refuse(emptyText) }
        guard f.recordExists else { return .refuse(missing) }
        guard f.keepHistory else { return .refuse(historyOff) }
        if let o = f.open {
            guard o.connected else { return .queue }
            guard o.running else { return .round(unarchive: o.place == .archived) }
            return event.interject && steers ? .interject : .queue
        }
        guard f.backendReady else { return .refuse(noBackend) }
        return .reopen
    }

    /// 那张卡上这个按钮现在还能不能交出去（card / state：开着的卡这一轮的，没开着的照记录重放出来的最后一轮的）；能 = nil，不能 = 给用户看的原因。
    /// 照对话卡片里点按钮时不响应的那几种（AgentCardShell.cardAction）：用过了、一摞里刚拍了板、新版 / 撤回挂着；再加上只凭记录看时会过期的：
    /// 卡不在了、过时 / 撤回 / 结束了、这个按钮正在办、页面上那版的按钮和现在的对不上
    static func actionRefusal(_ req: AICardAgentRequest, card: AICard?, state: AICardState?) -> String? {
        guard let c = card, let st = state else { return "那张卡已经不在这份对话里了" }
        if st.dropped != nil { return "这张卡已经撤回了" }
        if st.stale { return "这张卡已经过时了，看一眼新的" }
        if st.ended { return "这件事已经结束了" }
        // 这个按钮在办；卡片级的按钮在办时整张卡的按钮都不能再按（清单里几行可以同时在办）
        if st.busy.contains(req.key) || st.busy.contains(where: { !$0.hasPrefix("r") }) { return "这张卡正在办" }
        if st.deckPending != nil { return "这张卡刚拍了板，马上就交出去" }
        if st.usedAt != nil && !st.ignored { return "这张卡已经办过了" }
        if st.pendingCard != nil || st.pendingDrop != nil { return "这张卡刚更新了，看一眼新的再点" }
        guard let now = c.action(for: req.key), now.title == req.action.title, now.kind == req.action.kind else { return "这张卡刚更新了，看一眼新的再点" }
        return nil
    }

    /// 页面上要显示的那几样（外壳的 isWorking / shelfStatus().line / needsYou）
    static func activity(working: Bool, step: String, needsUser: Bool) -> RecordActivity {
        let s = step.trimmingCharacters(in: .whitespacesAndNewlines)
        return RecordActivity(running: working, step: s.isEmpty ? nil : s, needsUser: needsUser)
    }
}

/// 哪份记录的情况变了、该发 RecordConversations.activityChanged（胶囊架每次刷新圆点时喂给它现在的样子）：
/// 新出现的、没了的（关掉了 → activity 变 nil）、开始跑 / 停下、开始 / 结束等你的马上发；只有「这一步」那句字变了的离上次发不到 stepInterval 秒先不发，
/// 到了再发最新的那句（不丢最后一句）。没变的不发
struct RecordActivityTracker {
    var stepInterval: TimeInterval = 1
    private(set) var posted: [String: (activity: RecordActivity, at: TimeInterval)] = [:]

    init(stepInterval: TimeInterval = 1) { self.stepInterval = stepInterval }

    /// now：每份开着的对话（记录 id → 现在的样子）；at：现在几点（秒）。返回这次要发的记录 id（排好序，好测）
    mutating func changes(_ now: [String: RecordActivity], at t: TimeInterval) -> [String] {
        var out: [String] = []
        for (k, a) in now {
            guard let p = posted[k] else { out.append(k); posted[k] = (a, t); continue }
            guard p.activity != a else { continue }
            let onlyStep = p.activity.running == a.running && p.activity.needsUser == a.needsUser
            if onlyStep && t - p.at < stepInterval { continue }
            out.append(k)
            posted[k] = (a, t)
        }
        for k in posted.keys where now[k] == nil {
            out.append(k)
            posted[k] = nil
        }
        return out.sorted()
    }
}

/// 从发起处飞到右上角的那一下（AgentShelfFlight.fly 的输入）
struct RecordFlightPlan: Equatable {
    var from: CGRect
    var to: CGRect
    var duration: TimeInterval
    var arc: Bool
    /// 起点用发起处的截图（同一块屏幕、有截图）；false = 只飞一个圆点（落点的样子）
    var screenshot: Bool
}

enum RecordFlight {
    /// 圆点多大（胶囊架上的圆点）
    static let dot: CGFloat = 44

    /// origin：发起处（CG）；originScreen / targetScreen：起点、终点所在屏幕的可见区（CG；不知道起点在哪块 = nil，当成同一块）；
    /// target：落点（圆点 / 「+N」/ 问题胶囊，CG）。nil = 不飞（减弱动态效果、没有起点、没地方落、落点没有大小）
    static func plan(origin: CGRect?, screenshot: Bool, originScreen: CGRect?, target: CGRect?, targetScreen: CGRect,
                     reduceMotion: Bool, duration: TimeInterval) -> RecordFlightPlan? {
        guard !reduceMotion, let o = origin, let to = target, o.width > 0, o.height > 0, to.width > 0, to.height > 0 else { return nil }
        let mid = CGPoint(x: o.midX, y: o.midY)
        let sameScreen = originScreen.map { $0 == targetScreen } ?? true
        if sameScreen {
            let from = screenshot ? o : CGRect(x: mid.x - dot / 2, y: mid.y - dot / 2, width: dot, height: dot)
            return RecordFlightPlan(from: from, to: to, duration: duration, arc: true, screenshot: screenshot)
        }
        // 不在同一块屏幕：一个覆盖窗口跨不了两块屏幕（跨过去的那半截看不见），从胶囊架那块屏幕上离起点最近的地方飞一个圆点进去
        let inset: CGFloat = 12
        let x = min(max(mid.x, targetScreen.minX + inset + dot / 2), targetScreen.maxX - inset - dot / 2)
        let y = min(max(mid.y, targetScreen.minY + inset + dot / 2), targetScreen.maxY - inset - dot / 2)
        return RecordFlightPlan(from: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot), to: to, duration: duration, arc: true, screenshot: false)
    }
}
