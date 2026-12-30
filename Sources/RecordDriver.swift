// RecordDriver.swift — RecordConversations 的实现：只凭对话记录显示的地方（设置里的日报 / 周报）让那份对话在后台接着办事
//
// 对话始终「住」在右上角那一套里，页面只是同一份记录的另一个观看处（产品上的意图见 RecordConversations.swift 开头）：
// - send：走哪条路由 RecordDriveRules.route 定 ——
//   · 这份记录开着一张对话卡片（手边 / 收着 / 展开着 / 归档着）、接上了会话：就在那张上发，它在哪就留在哪（手边的不收走、展开着的不收回）；
//     归档着的照接着问的规矩不再归档，但不拿到手边，放回胶囊架收着（转着的圆点）。它正在跑：照对话卡片里运行中再发的规矩，话是插话、按钮的隐藏消息插进这一轮。
//     还在接回（刚按记录重开、会话没接上）的不发：和对话卡片里没连上时点按钮一样，请稍后再试。
//   · 没有开着的：按记录重开一张、直接收在胶囊架上（host.reopenOnShelf：不经过手边、不抢焦点，接回原来的会话；接不回照老办法新开一个、
//     第一句前面带上文字记录），接上后在它上面发。
//   · .text / .draft：只发页面传来的文字，不取浮卡里还没发的附件和标注。没在跑开新一轮，在跑是插话。
//     .action：和在对话卡片里点同一个按钮一样（AgentCardShell.cardAction：按钮进「在办」、发【卡片操作】隐藏消息、等回报、没回报自动重试；
//     只是不进一摞的 5 秒撤销期 —— 页面上没有一摞、撤销看不见，马上交出去）。点之前查这个按钮还能不能交出去
//     （RecordDriveRules.actionRefusal：开着的看卡片这一轮的状态，没开着的照记录重放）。
//   · 发出去以后（没开着的一重开就算）：页面上看的就是这些卡，算你看过了眼前没拍的板（acknowledgeOutstanding：不为它们闪琥珀；等你确认的权限照样催）。
//   · 动效：from 有值、没开减弱动态效果 → 从发起处飞到这个对话现在在的地方（收着的飞进它的圆点，新放上去的圆点落地才露出来；
//     展开着 / 在手边的飞到问题胶囊），沿用手边的卡收到右上角的那套飞行（AgentShelfFlight.fly）。先发，动效并行，不挡发送。
// - event：自动任务发回这份对话的一轮（去向是「发回建它的那份对话」的任务）。走哪条路由 RecordDriveRules.eventRoute 定：
//   · 开着、空着：作为新的一轮发（Agent 自己开的一轮那种，不算你说了话）；归档着的先放回胶囊架收着。
//   · 开着、在跑：任务让插话、后端也插得进去就插话（随它的下一步带进去，不中断）；否则排着，每 2 秒看一眼，这一轮做完就发。
//     还在接回会话的也排着。排着的时候卡片被关了：下一眼照记录重开再发。排队只在内存里，TapKite 退出就没了。
//   · 没有开着的：照记录重开一张收在胶囊架上，接回会话后发。
//   · 记录不在了、没开对话记录、后端用不了：发不回去（调用方照常开后台会话跑这一次）。
// - activity：开着的那张卡现在的样子（isWorking = 圆点在转、shelfStatus 那句、needsYou = 圆点琥珀的那种等你）；没有开着的 nil。
// - activityChanged：胶囊架每次刷新圆点（每 0.25 秒、状态一变马上）时看一眼（AgentShelf.onRefresh），变了才发（RecordActivityTracker）。
// - reveal：host.reveal（Coordinator.openConversation：开着的拿到手边，没有就照记录打开）。
// 会话、对话记录、后端由 host（Coordinator）管；演示里换成脚本扮演的 host，外壳和胶囊架是真的。所有 API 在主线程调用
import AppKit

/// RecordDriver 要上层做的几样（Coordinator 实现；演示里换成脚本）
protocol RecordDriverHost: AnyObject {
    /// 这份记录现在的情况
    func lookup(_ record: UUID) -> RecordLookup
    /// 按记录重开一张卡，直接收在胶囊架上（在跑；hidden = 圆点先藏着，等从发起处飞过去落地），接回原来的会话（接不回照「接回失败就新开会话并带上前情」）。
    /// 接上了调 then（在这张卡上发这一轮）；返回那张卡（记录不在了 / 已经开着：nil）。重放记录是同步的，返回时卡片已经放好
    func reopenOnShelf(_ record: UUID, hidden: Bool, draft: RecordDraft?, then: @escaping (AgentCardShell) -> Void) -> AgentCardShell?
    /// 与浮卡输入框分开，只有已接入指定记录的会话可以接收。
    func sendRecordText(_ text: String, to record: UUID, on shell: AgentCardShell) -> Bool
    /// 这份对话的后端插得进话（正在跑的一轮里塞一句，不用先停掉它）
    func recordSteers(_ record: UUID, on shell: AgentCardShell) -> Bool
    /// 自动任务发回这份对话的一轮：interject = 它正在跑、当插话发；否则它空着、开新的一轮（不算用户说了话）。
    /// 发不了（会话正要重开、状态变了）：false，调用方排着再试
    func sendRecordEvent(_ event: RecordEvent, to record: UUID, on shell: AgentCardShell, interject: Bool) -> Bool
    /// 把这份对话拿到手边（开着的拿过来，没有的照记录打开）
    func reveal(_ record: UUID)
}

/// 一份记录现在的情况（RecordDriverHost.lookup）
struct RecordLookup {
    var exists: Bool
    /// 设置里「保存语音与对话记录」开着
    var keepHistory: Bool
    /// 接回原来的会话 / 新开一个用得上的后端有没有
    var backendReady: Bool
    /// 记录里的几句（没开着的卡时，照记录重放查那张卡还能不能点）和卡片状态
    var turns: [AICardReplay.Turn] = []
    var states: [String: AICardStateRecord] = [:]
}

final class RecordDriver: RecordConversationDriving {
    /// 应用里那一个（RecordConversations.driver 是 weak 的：这里持有）
    static let shared = RecordDriver()

    weak var host: RecordDriverHost?
    let panel: AnswerPanel
    private var tracker = RecordActivityTracker()
    /// 发过的通知（记录 id，按先后，最近 200 条；测试用）
    private(set) var postLog: [UUID] = []
    /// 最近一次算出来的飞行（测试看起止、时长；不飞是 nil）
    private(set) var lastFlight: RecordFlightPlan?

    init(host: RecordDriverHost? = nil, panel: AnswerPanel = .shared) {
        self.host = host
        self.panel = panel
    }

    /// 启动时接上（main.swift）：设好 host、开始看胶囊架的刷新，返回自己（设给 RecordConversations.driver）
    @discardableResult
    static func start(host: RecordDriverHost) -> RecordDriver {
        shared.host = host
        shared.watch()
        return shared
    }

    /// 胶囊架每次刷新圆点时看一眼哪份对话的情况变了（演示里自己的 driver 也调）
    func watch() {
        panel.shelf.onRefresh = { [weak self] in self?.refreshActivity() }
    }

    // MARK: RecordConversationDriving

    func send(_ send: RecordSend, to record: UUID, from origin: RecordSendOrigin?) -> RecordSendResult {
        guard let host else { return .refused("还没接上，稍后再试") }
        let shell = openShell(record)
        let info = host.lookup(record)
        let facts = RecordDriveFacts(recordExists: info.exists, keepHistory: info.keepHistory, backendReady: info.backendReady,
                                     open: shell.map(Self.openCard))
        let route = RecordDriveRules.route(facts, send: send, record: record)
        switch route {
        case .refuse(let why):
            Log.info("后台接着办（\(record.uuidString.prefix(8))）：不接 —— \(why)")
            return .refused(why)
        case .openCard(let interject, let unarchive):
            guard let shell else { return .refused(RecordDriveRules.missing) }
            if case .action(let req) = send, let why = refusal(req, on: shell) {
                Log.info("后台接着办（\(record.uuidString.prefix(8))）：卡上的「\(req.action.title)」不能点 —— \(why)")
                return .refused(why)
            }
            let anim = Self.willFly(origin)
            if unarchive { panel.shelf.returnToShelf(shell, hidden: anim) }
            Log.info("后台接着办（\(record.uuidString.prefix(8))）：「\(shell.topic.prefix(20))」开着（\(Self.place(shell.dock))）→ 就在它上面发\(interject ? "（它在跑：插话）" : "")")
            let result = deliver(send, to: record, on: shell)
            guard result == .accepted else {
                if unarchive { panel.shelf.arrived(shell, bounce: false) }
                return result
            }
            fly(shell, from: origin)
            return .accepted
        case .reopen:
            if case .action(let req) = send {
                // 不在最后一轮的也找（设置页的日报每一轮还在的卡都画，你打字开的一轮没带过去的那几张也在）：重开后交出去时外壳把它拿回到眼前这一轮
                let hit = AICardReplay.latest(req.card.id, in: AICardReplay.rounds(info.turns, states: info.states))
                if let why = RecordDriveRules.actionRefusal(req, card: hit?.card, state: hit?.state) {
                    Log.info("后台接着办（\(record.uuidString.prefix(8))）：卡上的「\(req.action.title)」不能点（照记录）—— \(why)")
                    return .refused(why)
                }
            }
            let anim = Self.willFly(origin)
            guard let shell = host.reopenOnShelf(record, hidden: anim, draft: send.pendingDraft, then: { [weak self] s in
                guard let self else { send.pendingDraft?.cancel("对话已关闭"); return }
                self.deliver(send, to: record, on: s)
            }) else {
                return .refused(RecordDriveRules.missing)
            }
            // 接回会话的这一会儿也算看过：不然页面上刚点完就写「等你确认」，圆点也闪琥珀
            shell.acknowledgeOutstanding()
            Log.info("后台接着办（\(record.uuidString.prefix(8))）：没开着 → 按记录重开、直接收在胶囊架上，接上会话后发")
            fly(shell, from: origin)
            return .accepted
        }
    }

    func activity(of record: UUID) -> RecordActivity? {
        openShell(record).map(Self.activity)
    }

    // MARK: 自动任务发回这份对话

    /// 排着还没发的（按先后）；测试看
    private(set) var eventQueue: [(record: UUID, event: RecordEvent)] = []
    private var eventTimer: Timer?
    /// 多久看一眼排着的能不能发了
    var eventPoll: TimeInterval = 2

    func event(_ event: RecordEvent, to record: UUID) -> RecordEventResult {
        // 前面还排着发给这份对话的：接在后面，先后不乱
        if eventQueue.contains(where: { $0.record == record }) {
            eventQueue.append((record, event))
            return .queued
        }
        let r = attempt(event, to: record)
        if r == .queued {
            eventQueue.append((record, event))
            startEventTimer()
        }
        return r
    }

    private func attempt(_ e: RecordEvent, to record: UUID) -> RecordEventResult {
        guard let host else { return .refused("还没接上，稍后再试") }
        let shell = openShell(record)
        let info = host.lookup(record)
        let facts = RecordDriveFacts(recordExists: info.exists, keepHistory: info.keepHistory, backendReady: info.backendReady,
                                     open: shell.map(Self.openCard))
        let route = RecordDriveRules.eventRoute(facts, event: e, steers: shell.map { host.recordSteers(record, on: $0) } ?? false)
        let tag = record.uuidString.prefix(8)
        switch route {
        case .refuse(let why):
            Log.info("自动任务发回对话（\(tag)）：发不回去 —— \(why)")
            return .refused(why)
        case .queue:
            return .queued
        case .round(let unarchive):
            guard let shell, host.sendRecordEvent(e, to: record, on: shell, interject: false) else { return .queued }
            if unarchive { panel.shelf.returnToShelf(shell, hidden: false) }
            Log.info("自动任务发回对话（\(tag)）：「\(shell.topic.prefix(20))」开着、空着 → 开新的一轮")
            panel.shelf.refreshItems()
            return .round
        case .interject:
            guard let shell, host.sendRecordEvent(e, to: record, on: shell, interject: true) else { return .queued }
            Log.info("自动任务发回对话（\(tag)）：「\(shell.topic.prefix(20))」正在跑 → 插话")
            panel.shelf.refreshItems()
            return .interjected
        case .reopen:
            guard host.reopenOnShelf(record, hidden: false, draft: nil, then: { [weak self] s in
                guard let self, let host = self.host else { return }
                // 接上了却发不了（刚接上就在跑、状态变了）：排着再试
                if !host.sendRecordEvent(e, to: record, on: s, interject: false) {
                    self.eventQueue.append((record, e))
                    self.startEventTimer()
                }
                self.panel.shelf.refreshItems()
            }) != nil else { return .refused(RecordDriveRules.missing) }
            Log.info("自动任务发回对话（\(tag)）：没开着 → 照记录重开、收在胶囊架上，接上会话后发")
            return .reopened
        }
    }

    private func startEventTimer() {
        guard eventTimer == nil else { return }
        let t = Timer(timeInterval: eventPoll, repeats: true) { [weak self] _ in self?.drainEvents() }
        RunLoop.main.add(t, forMode: .common)
        eventTimer = t
    }

    /// 排着的挨个再试一次：一份对话一次只发一条（发了一条它就在跑了，下一条等下一眼），发不回去的丢掉并记日志
    func drainEvents() {
        let pending = eventQueue
        eventQueue = []
        var held = Set<UUID>()
        var rest: [(record: UUID, event: RecordEvent)] = []
        for item in pending {
            if held.contains(item.record) { rest.append(item); continue }
            switch attempt(item.event, to: item.record) {
            case .queued:
                held.insert(item.record)
                rest.append(item)
            case .refused(let why):
                Log.info("自动任务发回对话（\(item.record.uuidString.prefix(8))）：排着的一条发不出去了（\(why)），丢掉：\(item.event.question.prefix(40))")
            case .round, .interjected, .reopened:
                held.insert(item.record)
            }
        }
        eventQueue = rest + eventQueue
        if eventQueue.isEmpty {
            eventTimer?.invalidate()
            eventTimer = nil
        }
    }

    func reveal(_ record: UUID) {
        host?.reveal(record)
    }

    // MARK: 发

    /// 这份记录开着的那张对话卡片（手边 / 收着 / 展开着 / 归档着；还在接回的也算）
    func openShell(_ record: UUID) -> AgentCardShell? {
        panel.shelf.convs.first { !$0.isClosing && $0.conversationKey == record.uuidString }
    }

    static func openCard(_ s: AgentCardShell) -> RecordOpenCard {
        let place: RecordOpenCard.Place
        switch s.dock {
        case .float: place = .hand
        case .shelf: place = .shelf
        case .expanded: place = .expanded
        case .archived: place = .archived
        }
        // 接上会话的才有这两个回调（AgentConversations.bind 设的）：和对话卡片里「还没连上 Agent，稍后再点」用的是同一个判断
        return RecordOpenCard(place: place, connected: s.onFollowUp != nil && s.onCardAction != nil && s.sessionReady?() != false,
                              running: s.running)
    }

    static func activity(_ s: AgentCardShell) -> RecordActivity {
        RecordDriveRules.activity(working: s.isWorking, step: s.shelfStatus().line, needsUser: s.needsYou)
    }

    private static func place(_ d: AgentDock) -> String {
        switch d {
        case .float: return "在手边"
        case .shelf: return "收在右上角"
        case .expanded: return "在右上角展开着"
        case .archived: return "归档着"
        }
    }

    /// 开着的那张卡上这个按钮还能不能交出去（拍过板后更正过的，按 Agent 的说法指更正卡）。眼前这一轮没有的（你打字开的一轮没带过来的）
    /// 照它最近在的那一轮看：交出去时拿回到眼前这一轮（deliver）
    private func refusal(_ req: AICardAgentRequest, on s: AgentCardShell) -> String? {
        let (c, st) = Self.target(req, on: s)
        return RecordDriveRules.actionRefusal(req, card: c, state: st)
    }

    /// 这个按钮那张卡：眼前这一轮的，没有就是更早的轮里最近那张
    private static func target(_ req: AICardAgentRequest, on s: AgentCardShell) -> (AICard?, AICardState?) {
        let r = s.current
        let id = r.cards[req.card.id] != nil ? req.card.id : r.resolve(req.card.id)
        if let c = r.cards[id] { return (c, r.states[id]) }
        guard let o = s.rounds.last(where: { $0.cards[id] != nil }) else { return (nil, nil) }
        return (o.cards[id], o.states[id])
    }

    /// 只有接回原卡且尚未取消的输入，才能送到会话。按钮仍走浮卡原有授权路径。
    @discardableResult
    private func deliver(_ send: RecordSend, to record: UUID, on s: AgentCardShell) -> RecordSendResult {
        guard !s.isClosing, s.conversationKey == record.uuidString, let host else {
            send.pendingDraft?.cancel(RecordDriveRules.missing)
            return .refused(RecordDriveRules.missing)
        }
        func submit(_ text: String) -> Bool {
            host.sendRecordText(text, to: record, on: s)
        }
        switch send {
        case .draft(let request):
            let result = request.deliver(to: record, send: submit)
            guard result == .accepted else { return result }
        case .text(let t):
            guard submit(t.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .refused(RecordDriveRules.connecting) }
        case .action(let req):
            s.acknowledgeOutstanding()
            let r = s.current
            let id = r.cards[req.card.id] != nil ? req.card.id : r.resolve(req.card.id)
            // 你打字开的一轮没带过来、留在前面几轮的：先拿回到眼前这一轮再点（和卡片栏「拿回来」一样，重新打开也在这一轮）
            if r.cards[id] == nil { s.bringBack([id]) }
            guard let c = r.cards[id] else { return .refused("这张卡已经不在了") }
            // 不进一摞的 5 秒撤销期：页面上没有一摞、撤销看不见，马上交出去（只有一件时一摞交出去的也是这一句）
            s.cardAction(id, key: req.key, action: c.action(for: req.key) ?? req.action, deck: false)
        }
        panel.shelf.refreshItems()
        return .accepted
    }

    // MARK: 飞

    private static func willFly(_ origin: RecordSendOrigin?) -> Bool { origin != nil && !AIMotion.reduceMotion }

    /// 从发起处飞到这个对话现在在的地方，落地时藏着的圆点露出来；不飞（减弱动态效果、没有起点、没地方落）就直接露出来
    private func fly(_ s: AgentCardShell, from origin: RecordSendOrigin?) {
        let shelf = panel.shelf
        guard let spot = shelf.landingSpot(for: s) else { lastFlight = nil; shelf.arrived(s, bounce: false); return }
        let originScreen = origin.flatMap { o in ScreenGeometry.screen(containing: CGPoint(x: o.rect.midX, y: o.rect.midY)).map(ScreenGeometry.visibleFrameCG) }
        let plan = RecordFlight.plan(origin: origin?.rect, screenshot: origin?.image != nil, originScreen: originScreen, target: spot.rect,
                                     targetScreen: spot.screen, reduceMotion: AIMotion.reduceMotion, duration: AIMotion.flightLong)
        lastFlight = plan
        guard let plan else { shelf.arrived(s, bounce: false); return }
        // 飞进圆点的这一会儿和别的飞行一样算「正在飞」：这期间做完了 / 要你确认，落地后下一拍再找你（不从还藏着的圆点展开）
        let busy = s.dock == .shelf && !s.animBusy
        if busy { s.animBusy = true }
        AgentShelfFlight.fly(from: plan.from, to: plan.to, image: plan.screenshot ? origin?.image : spot.image, toImage: spot.image,
                             duration: plan.duration, arc: plan.arc) { [weak s, weak shelf] in
            guard let s, let shelf else { return }
            if busy { s.animBusy = false }
            shelf.arrived(s, bounce: true)
        }
    }

    // MARK: 情况变了

    /// 胶囊架刷新完：每份开着的对话现在的样子交给 tracker，变了的发通知（主线程）
    func refreshActivity() {
        var now: [String: RecordActivity] = [:]
        for c in panel.shelf.convs where !c.isClosing {
            guard let k = c.conversationKey, UUID(uuidString: k) != nil, now[k] == nil else { continue }
            now[k] = Self.activity(c)
        }
        for k in tracker.changes(now, at: CACurrentMediaTime()) {
            guard let id = UUID(uuidString: k) else { continue }
            postLog.append(id)
            if postLog.count > 200 { postLog.removeFirst(postLog.count - 200) }
            NotificationCenter.default.post(name: RecordConversations.activityChanged, object: nil, userInfo: [RecordConversations.recordKey: id])
        }
    }
}
