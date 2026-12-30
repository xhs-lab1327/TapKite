// AgentShelf.swift — 1 分钟规则与右上角的胶囊架（审阅页 v3.4「1 分钟规则」「很多对话同时在跑」）
//
// - 一次对话（AgentCardShell）在哪：手边（float：刚问完的、拖出来的）、右上角收着（shelf：胶囊或圆点）、右上角展开（expanded：
//   精简卡或完整卡）、归档（archived：只在任务面板里）。状态记在外壳上（dock / compact / seen / stale …），规矩都在这里。
// - 长任务收走（timing.quickReply）：手边的卡在用工具、5 秒没出新的回答（也没碰它）→ 收到右上角；只在想、在答的是快速回复，留在手边等它答完
//   （正在出字的不收，等你确认权限的不收）。1 分钟规则（timing.rule，测试调短）兜底：手边的卡在跑、满 1 分钟没碰 → 收到右上角
//   （各块先往问题胶囊收拢，再沿弧线飞过去）；在原处答完的不挪。前两次从手边收走时胶囊架下面提示一句怎么用。右上角展开着的满 1 分钟没碰 → 收回胶囊（做完了没看过的琥珀闪，减弱动态效果时常亮）。
//   「碰」= 卡片两个窗口收到的点击 / 滚动 / 按键、全屏层转来的拖动 / 长按、卡片上的按钮、按住说话、打字，计时都从头算；
//   快到点时问题胶囊底边一条琥珀倒计时细线。钉住的不计时，正在说话时也不计。
// - 点别处：手边的卡还有没办完的（在跑、等你确认、没拍的板、待发 / 在办 / 没成功的交回）或者是主会话 → 收到右上角；
//   什么都没了 → 关闭（进任务面板的「最近」）。右上角展开的精简卡不理点别处；完整卡收回胶囊（不关掉）。钉住的不动。
// - 收着的时候做完了 / 要你确认 / 要你拍板 → 胶囊原地往下展开成精简卡（结论 + 第一张卡，没有输入胶囊，不抢焦点）；碰一下变完整卡。
//   已经有一张展开着、或任务面板开着 → 不顶掉它，在自己的圆点上闪琥珀。
// - 胶囊架：跟着人走 —— 收着的都在人正在用的那块屏幕的右上角（指针 / 随航触摸在另一块屏幕上停 0.5 秒就跟过去；所有桌面都有），
//   右上角展开着的那张留在它展开的那块（它旁边的胶囊架排在它左边）。最需要你的那个是带字的胶囊
//   （主题 + 实时的这一步），其余是圆点（发起应用的图标 + 状态环：彩虹在转 = 在跑；琥珀闪 = 等你确认 / 做完没看；绿勾 = 看过了）。
//   顺序：琥珀的在前（先到先排），然后在跑的（新的在前），然后做完看过的。圆点最多 4 个，再多是「+N」（点开任务面板）。
//   做完看过的（不在跑、不琥珀）就算排在最前也只留图标（不占带字的胶囊；这时它不算在 4 个圆点里）。
// - 指针停在圆点上（意图延时 timing.hoverIntent，划过去不算）→ 原地往左展开成带字的胶囊（主题 + 这一步），右边不动、左边的圆点
//   跟着往左让；挪开（timing.hoverLeave 的宽限，从一个挪到另一个是一次换过去）→ 收回。宽度 / 位置逐帧排（340ms 展开、260ms 收起，
//   ease-out），字淡入淡出；减弱动态效果时位置直接到、字 150ms 淡入淡出。按着 / 拖着 / 划着时不变；指针被触摸藏起来不算停着。
//   展开着的照样能点（展开卡）、按住（任务面板）、拖、划；全屏层转来的触摸按排到的位置（展开后的）找块。
// - 胶囊 / 圆点：点 = 展开（原窗口亮一下边框）；按住 = 任务面板；往右快速一划 = 移除（在跑的先停掉）；往别的方向拖 = 松手的地方
//   变成一张独立的卡（自动钉住）。卡片顶栏（问题胶囊）拖到右上角 → 虚线框 → 松手收回胶囊、取消钉住。鼠标和全屏层转来的触摸走同一套。
// - 很久没碰（设置 · AI 卡片：aiCardFadeMinutes / aiCardArchiveMinutes，0 = 从不；timing.minute 是一「分钟」多少秒）：
//   收着的、不在跑、都看过了 → 变淡 + 虚线框；再久、而且没有没办完的 → 归档进任务面板（钉住的、主会话都不变）。几个一起归档只提示一次。
// - 任务面板（点「+N」或按住任意胶囊）：所有对话（每行停止 / 关闭），下面「已归档」（点一下放回）、「星标」标了星没开着的（点一下按记录打开，onOpenStarred）、
//   「最近」关掉的（点一下重新打开，onReopen；已在「星标」里的不重复列）。
// - 「下一个等你的」：右上角展开着的完整卡在输入胶囊上面多一行（不跟着滚），点一下这张缩回它的圆点、下一张同时从它的圆点长出来。
// - 主会话（isMain，卡片上的锚，4b）：不变淡、不归档，点别处只收到右上角，胶囊 / 圆点上一个小「主」；同时只有一个（setMain：
//   锁另一个就换过去，提示一句），关掉就解除。解除（取消钉住也是）时「多久没碰」从这一刻重新算，锁过很久的不会一换下来就归档。
// - 接着问（4b）：长按的这句接进了收着 / 展开着 / 归档的对话 → 拿到手边（bringToHand：从胶囊飞到长按处附近）；「最近」按记录 id 认对话。
// - 开新对话时手边那张：有内容（或没办完）的收到右上角，什么都没有的关掉（AnswerPanel.closeDismissable → makeWay）。
// - 按记录直接放回胶囊架（placeRestored → finishRestore(as:)；AgentConversations.reopenOnShelf）：不经过手边、不飞、不抢焦点，放好之前不找你；
//   接上会话后照 AgentShelfArrival 定样子 —— 重启放回（看过的安静、没看的琥珀不展开）、自动任务的结果（刚做完没看：照规矩展开精简卡或闪琥珀）、
//   设置页在后台接着办（在跑：转着的圆点，之后全照收着的规矩）。设置页发起的从页面上点的那块飞过来（landingSpot 是终点，圆点先藏着、arrived 落地露出来）；
//   归档着的又办起事来放回胶囊架、不展开（returnToShelf）。每次刷新完圆点调 onRefresh（RecordDriver 据此发「情况变了」）。
// - enabled = false：照旧（点别处只收起空闲且没钉住的、新卡顶掉旧卡、不计时），测试里前面几张卡用。
// 坐标：对外 CG（主屏左上角原点，y 向下）；所有 API 在主线程调用。时间走 AgentShelf.now（测试里拨快）。
import Cocoa
import QuartzCore

// MARK: - 参数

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

/// 「最近」关掉的一次对话
/// 标了星、现在没开着的对话（任务面板「星标」一节；记录由调用方给，胶囊架不认识对话记录）
struct AgentShelfStarred: Equatable {
    let id: UUID
    let topic: String
    let bundleID: String?
    let updated: Date
}

final class AgentShelfRecent {
    let topic: String
    let bundleID: String?
    let closedAt: CFTimeInterval
    let reopen: (() -> Void)?
    /// 对话记录的 id（AgentCardShell.conversationKey）：长按接着问一个关掉不久的对话时，按它从「最近」里拿掉
    let key: String?
    init(topic: String, bundleID: String?, closedAt: CFTimeInterval, reopen: (() -> Void)?, key: String? = nil) {
        self.topic = topic
        self.bundleID = bundleID
        self.closedAt = closedAt
        self.reopen = reopen
        self.key = key
    }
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
}

extension NSScreen {
    /// 这块屏幕的显示器编号（胶囊架按屏幕分条）
    var tapkiteDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

// MARK: - 管事的

final class AgentShelf: AnswerPanelCard {
    /// 4a 的规矩开关（关掉 = 照旧：点别处只收起空闲且没钉住的、新卡顶掉旧卡、不计时）
    var enabled = true { didSet { if enabled { ensureTimer() } else { tickTimer?.invalidate(); tickTimer = nil } } }
    var timing = AgentShelfTiming() {
        didSet { if timing.tick != oldValue.tick { tickTimer?.invalidate(); tickTimer = nil; ensureTimer() } }
    }
    /// 现在几点（测试里拨快）
    static var now: () -> CFTimeInterval = { CACurrentMediaTime() }
    /// 原窗口现在在哪（CG）：按窗口号问窗口服务器；找不到 = nil（不亮）。测试里换掉
    static var windowFrame: (CGWindowID) -> CGRect? = { id in
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let d = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: d) else { return nil }
        return r
    }
    /// 指针在哪（CG；被触摸藏起来了 = nil，不算停在圆点上）。测试里换掉，不跟着真的鼠标走
    static var pointer: () -> CGPoint? = {
        AgentCardShell.pointerHiddenByTouch() ? nil : ScreenGeometry.toCG(NSEvent.mouseLocation)
    }
    /// 人在哪块屏幕上（CG 点；随航上的触摸也会把指针挪过去，藏起来了也算）：胶囊架跟着它走。nil = 不跟（测试里）
    static var activePoint: () -> CGPoint? = { ScreenGeometry.toCG(NSEvent.mouseLocation) }

    private weak var panel: AnswerPanel?
    /// 所有活着的对话（手边 / 收着 / 展开 / 归档），按打开的先后
    private(set) var convs: [AgentCardShell] = []
    /// 「最近」关掉的（新的在前，最多 5 个）
    private(set) var recent: [AgentShelfRecent] = []
    /// 标了星的对话（调用方按记录给，最近更新的在前）；面板「星标」一节列其中没开着的
    var starredRecords: (() -> [AgentShelfStarred])?
    /// 面板里点了星标的一行：按记录打开（和菜单栏「星标对话」同一个入口）
    var onOpenStarred: ((UUID) -> Void)?
    /// 面板上现在列着的星标（行号 → 记录）
    private var panelStarred: [UUID] = []
    private var strips: [CGDirectDisplayID: AgentShelfStrip] = [:]
    /// 胶囊架在哪块屏幕：人在哪块就在哪块（指针在另一块屏幕上停 0.5 秒才换过去）。
    /// 原来按每个对话收起时所在的屏幕分条，人到了另一块屏幕、或者那块屏幕上换了桌面，就有的地方有、有的地方没有
    private(set) var activeDisplay: CGDirectDisplayID?
    private var pendingDisplay: (id: CGDirectDisplayID, since: CFTimeInterval)?
    private(set) var taskPanel: AgentTaskPanel?
    /// 任务面板开在哪块屏幕的胶囊架下面
    private var panelDisplay: CGDirectDisplayID?
    private var tickTimer: Timer?
    private var press: Press?
    /// 正按着 / 拖着 / 划着某个胶囊（指针停着展开的这时不变）
    var isPressing: Bool { press != nil }
    private var longTimer: Timer?
    private(set) var zone: AgentShelfZone?
    private var toastView: AgentShelfToast?
    private var ghost: AgentShelfDragGhost?
    private var rmObserver: NSObjectProtocol?
    /// 前两次从手边收到右上角时提示一句（记在这里数了几次；nil = 不提示，测试里）
    static var shelveHintKey: String? = "aiShelveHintCount"
    /// 开着的对话记在哪（nil = 不记，测试里）。退出时来不及记（重新安装是直接结束进程），所以一变就记
    static var openListKey: String? = "aiOpenConversations"
    /// 上次记下的（没变就不写）；启动后放回之前不记，免得把上次的单子盖掉
    private var savedOpen: [AgentOpenConversation]?
    private var openListLoaded = false
    /// 启动后正一个一个放回（AgentConversations.restoreOpenConversations）：放完之前不记，免得中途结束时只剩放回了的那几个
    var restoringOpenList = false
    /// 原窗口亮过的边框、出过的提示（按先后，测试用）
    private(set) var pingLog: [CGRect] = []
    private(set) var noticeLog: [String] = []
    /// 每次刷新完圆点的字和环（每 0.25 秒一次、状态一变马上一次）、关掉一个之后调：上层（RecordDriver）在这里看哪份对话的情况变了、发通知。
    /// 刷新圆点本来就是「这一步」「在不在跑」「等不等你」变没变的那个点，不用在外壳里到处插
    var onRefresh: (() -> Void)?

    init(panel: AnswerPanel) {
        self.panel = panel
        // 「减弱动态效果」变了（系统设置 / 测试里的 override）：状态环马上换成常亮 / 恢复流动
        rmObserver = AIMotion.observe { [weak self] in self?.refreshItems(force: true) }
    }

    deinit {
        if let o = rmObserver { NotificationCenter.default.removeObserver(o) }
        tickTimer?.invalidate()
    }

    // MARK: AnswerPanelCard（全屏层转来的触摸：胶囊架和任务面板）

    var isClosing: Bool { false }
    var isDismissable: Bool { false }
    var shownAt: CFTimeInterval { 0 }
    var onClosed: ((AnswerPanelCard) -> Void)?
    var onStateChanged: ((AnswerPanelCard) -> Void)?
    var wantsOutsideClicks: Bool { taskPanel?.isOpen == true }

    func hits(_ p: CGPoint) -> Bool { item(at: p) != nil || (taskPanel?.isOpen == true && taskPanel?.blockRectCG.contains(p) == true) }
    /// 胶囊 / 圆点上算「顶部」：一指滑动 = 拖它 / 往右划（任务面板里滑动 = 滚动）
    func onDragHandle(_ p: CGPoint) -> Bool { item(at: p) != nil }
    func canTouchDrag(at p: CGPoint) -> Bool { item(at: p).map { $0.kind != .more } ?? false }
    func touchDragBegan(at p: CGPoint) {
        guard let it = item(at: p) else { return }
        pressBegan(it, at: p, touch: true)
    }
    func touchDragMoved(to p: CGPoint) { pressMoved(to: p) }
    func touchDragEnded() { pressEnded(at: press?.last ?? .zero) }
    /// 长按胶囊 / 圆点 / 「+N」= 任务面板；任务面板里的长按不管（全屏层照常按住鼠标）
    func touchHoldBegan(at p: CGPoint) -> Bool {
        guard enabled, let it = item(at: p) else { return false }
        openPanel(from: it)
        return true
    }
    func touchHoldMoved(to p: CGPoint) {}
    func touchHoldEnded(at p: CGPoint) {}
    func close(animated: Bool) {}
    func outsideClicked(respectingGrace: Bool) { closePanel() }
    func makeWay() {}

    // MARK: 登记 / 注销（AnswerPanel 调）

    func adopt(_ c: AgentCardShell) {
        c.shelf = self
        convs.append(c)
        ensureTimer()
    }

    /// 卡片关掉了（关闭钮 / 划走 / 面板里关 / 点别处）：问过话的都进「最近」（点一下重新打开 = 接着聊 / 再问一遍）
    func forget(_ c: AgentCardShell) {
        guard let i = convs.firstIndex(where: { $0 === c }) else { return }
        convs.remove(at: i)
        if !c.topic.isEmpty || c.hasContent {
            if let k = c.conversationKey { recent.removeAll { $0.key == k } }      // 同一个对话关了又开、又关：只留最新的一行
            recent.insert(AgentShelfRecent(topic: c.topic, bundleID: c.bundleID, closedAt: Self.now(), reopen: c.reopenHandler, key: c.conversationKey), at: 0)
            if recent.count > SM.recentMax { recent.removeLast(recent.count - SM.recentMax) }
        }
        if convs.isEmpty { tickTimer?.invalidate(); tickTimer = nil }
        relayout()
        refreshPanel()
        saveOpenList()      // 最后一个关掉以后计时器就停了：这里记
        onRefresh?()
    }

    // MARK: 开着的对话（重启后放回）

    /// 现在开着的（有对话记录的），按打开的先后
    private var openList: [AgentOpenConversation] {
        convs.compactMap { c in
            guard !c.isClosing, let k = c.conversationKey else { return nil }
            return AgentOpenConversation(key: k, bundleID: c.bundleID, archived: c.dock == .archived, main: c.isMain, seen: c.seen)
        }
    }

    /// 开着的变了就记下来
    func saveOpenList() {
        // 正在放回的还没定下看没看过（回放时会被算成没看过）：放好了再记
        guard enabled, openListLoaded, !restoringOpenList, let key = Self.openListKey, !convs.contains(where: { $0.restoring }) else { return }
        let list = openList
        guard list != savedOpen else { return }
        savedOpen = list
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// 启动时取出上次开着的（只取一次；之后才开始记）
    func takeOpenList() -> [AgentOpenConversation] {
        guard !openListLoaded else { return [] }
        openListLoaded = true
        guard enabled, let key = Self.openListKey, let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([AgentOpenConversation].self, from: d) else { return [] }
        return list
    }

    /// 按记录放回一个对话：直接收在胶囊架上（或归档），不展开、不飞；放好之前不找你（finishRestore）。
    /// hidden：圆点先藏着，等从发起处飞过去落地再露出来（arrived；落地的回调没来，胶囊架 3 秒后自己露出来）
    func placeRestored(_ c: AgentCardShell, archived: Bool, main: Bool, hidden: Bool = false) {
        c.restoring = true
        c.dock = archived ? .archived : .shelf
        c.shelfDisplay = activeDisplay ?? NSScreen.main?.tapkiteDisplayID
        c.idleSince = Self.now()
        c.touchedAt = Self.now()
        if main && mainConv == nil { c.isMain = true }
        relayout(hiding: hidden && !archived ? [ObjectIdentifier(c)] : [], animated: false)
        refreshPanel()
    }

    /// 放回的对话接上会话了（接没接上都调）：照 arrival 定是什么样子，从这时起照常找你
    func finishRestore(_ c: AgentCardShell, as arrival: AgentShelfArrival) {
        guard c.restoring else { return }
        c.restoring = false
        c.seen = arrival == .seen || arrival == .running
        // 刚做完没看：不记「已经找过你」—— 下一次看（每 0.25 秒、状态一变）就照刚做完的规矩找你。
        // 别的照重启放回的规矩：上次就要你拍板 / 没看的照样闪琥珀，但不自己展开
        c.attnFlag = arrival == .fresh ? false : c.wantsAttention
        if isAmber(c) { c.attnAt = Self.now() }
        refreshItems()
        refreshPanel()
        saveOpenList()
    }

    /// 归档着的又办起事来（设置页在后台接着办）：照接着问的规矩不再归档，但不拿到手边、不展开 —— 放回胶囊架收着，
    /// 在跑就是转着的圆点，做完照收着的规矩找你（hidden：圆点先藏着，等从发起处飞过去落地）
    func returnToShelf(_ c: AgentCardShell, hidden: Bool) {
        guard !c.isClosing, c.dock == .archived else { return }
        c.dock = .shelf
        c.stale = false
        c.idleSince = Self.now()
        c.touchedAt = Self.now()
        if c.shelfDisplay == nil { c.shelfDisplay = activeDisplay ?? NSScreen.main?.tapkiteDisplayID }
        Log.info("AI 卡片：「\(c.topic.prefix(20))」归档着、又办起事来 → 放回胶囊架（不展开）")
        relayout(hiding: hidden ? [ObjectIdentifier(c)] : [])
        refreshPanel()
        saveOpenList()
    }

    /// 这个对话现在在哪儿（CG）：收着的是它的圆点（挤进「+N」的是「+N」），展开着 / 在手边的是问题胶囊；归档的、看不见的没有。
    /// 连同落点的样子（飞过去半路换成它）和那块屏幕的可见区 —— 从别处飞过来的终点（设置页在后台接着办：设置窗口和胶囊架不在同一块屏幕时也是这里）
    func landingSpot(for c: AgentCardShell) -> (rect: CGRect, image: NSImage?, screen: CGRect)? {
        guard !c.isClosing else { return nil }
        switch c.dock {
        case .shelf:
            guard let s = strips[c.shelfDisplay ?? 0] else { return nil }
            let vis = ScreenGeometry.visibleFrameCG(Self.screen(display: s.display))
            if let it = s.item(for: c) { return (s.rectCG(of: it), it.snapshotImage(), vis) }
            if let m = s.moreItem { return (s.rectCG(of: m), m.snapshotImage(), vis) }
            return nil
        case .float, .expanded:
            guard c.window.isVisible else { return nil }
            let r = c.pillRectCG
            return (r, c.pill.snapshotImage(), ScreenGeometry.visibleFrameCG(Self.screen(for: r)))
        case .archived:
            return nil
        }
    }

    /// 从别处飞过来的落地了（bounce）/ 不飞（减弱动态效果、没有起点）：藏着等落地的圆点露出来，落地的弹一下
    func arrived(_ c: AgentCardShell, bounce: Bool) {
        guard !c.isClosing, c.dock == .shelf, let s = strips[c.shelfDisplay ?? 0] else { return }
        if let it = s.item(for: c) {
            s.show(it, fade: !bounce)
            if bounce { it.land() }
        } else if bounce {
            s.moreItem?.land()
        }
    }

    /// 外壳报状态变了（这一轮结束、要你确认…）：马上看一次要不要找你
    func stateChanged(_ c: AgentCardShell) {
        guard enabled else { return }
        checkAttention(c)
        refreshItems()
    }

    // MARK: 碰了一下

    /// 卡片上的任何操作：1 分钟从头算；不在跑就算看过；变淡的恢复；精简卡变完整卡
    func touched(_ c: AgentCardShell) {
        guard enabled, !c.isClosing else { return }
        let now = Self.now()
        c.idleSince = now
        c.touchedAt = now
        c.countdown = nil
        if !c.running { c.seen = true }
        if c.stale { c.stale = false }
        if c.compact {
            c.compact = false
            Log.info("AI 卡片：碰了一下精简卡 → 完整卡")
            panel?.updateMonitors()       // 完整卡点别处要管
        }
        c.acknowledgeOutstanding()        // 点开看过了：眼前没拍的板收起来以后不再闪琥珀
        c.attnFlag = c.wantsAttention
        refreshItems()
    }

    // MARK: 每 0.25 秒

    private func ensureTimer() {
        guard enabled, tickTimer == nil, !convs.isEmpty else { return }
        let t = Timer(timeInterval: timing.tick, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        tickTimer = t
    }

    /// 指针停在卡片上（中间一列或卡片栏的范围里）= 你还在看：1 分钟规则不计时，挪开了才从头算。
    /// 随航触摸藏起来的指针不算（它只是上一次碰的地方）。测试里关掉（真的指针刚好停在测试窗口上会让计时不走）
    static var hoverHolds = true
    private func pointerOver(_ c: AgentCardShell) -> Bool {
        guard Self.hoverHolds, c.window.isVisible, !AgentCardShell.pointerHiddenByTouch() else { return false }
        let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
        if c.columnFrameCG.insetBy(dx: -8, dy: -8).contains(p) { return true }
        return c.railFrameCG.map { $0.insetBy(dx: -8, dy: -8).contains(p) } ?? false
    }

    /// 计时（1 分钟规则、变淡、归档）、找你、胶囊上的字（测试里拨快时钟后直接调）
    func tick() {
        guard enabled else { return }
        followActiveScreen()
        strips.values.forEach { $0.healHidden() }
        let now = Self.now()
        var toShelve: [AgentCardShell] = [], toArchive: [AgentCardShell] = []
        var longTasks = Set<ObjectIdentifier>()
        let fadeMin = Settings.shared.aiCardFadeMinutes, archMin = Settings.shared.aiCardArchiveMinutes
        for c in convs where !c.isClosing {
            checkAttention(c)
            switch c.dock {
            case .float:
                // 手边：在跑（或主会话）才计时；钉住的、正在说话 / 拖动的、看不见的不计
                guard c.window.isVisible, !c.isPinned, !c.isListening, !c.isCarrying, !c.isDragging, !c.animBusy, c.isWorking || c.isMain, !pointerOver(c) else {
                    c.idleSince = now
                    c.countdown = nil
                    continue
                }
                // 在用工具、几秒没出新的回答：是长任务，不等 1 分钟（时间短，不出倒计时线）
                if c.executingQuietly {
                    c.countdown = nil
                    if now - max(c.idleSince, c.replyAt) >= timing.quickReply {
                        toShelve.append(c)
                        longTasks.insert(ObjectIdentifier(c))
                    }
                    continue
                }
                let left = timing.rule - (now - c.idleSince)
                if left <= 0 { toShelve.append(c) } else { c.countdown = left < timing.countdown ? CGFloat(left / timing.countdown) : nil }
            case .expanded:
                guard !c.isPinned, !c.isListening, !c.isCarrying, !c.isDragging, !c.animBusy, !pointerOver(c) else {
                    c.idleSince = now
                    c.countdown = nil
                    continue
                }
                let left = timing.rule - (now - c.idleSince)
                if left <= 0 { toShelve.append(c) } else { c.countdown = left < timing.countdown ? CGFloat(left / timing.countdown) : nil }
            case .shelf:
                // 很久没碰：在跑的一直算新；钉住的、主会话不变；有没看过的不变淡也不归档；没办完的不归档
                if c.isWorking || c.animBusy { c.touchedAt = now }
                let q = now - c.touchedAt
                let keep = c.isPinned || c.isMain, unseen = c.hasUnseen
                let st = !keep && !unseen && fadeMin > 0 && q >= Double(fadeMin) * timing.minute
                if st != c.stale {
                    c.stale = st
                    if st { Log.info("AI 卡片：「\(c.topic.prefix(20))」\(fadeMin >= 60 && fadeMin % 60 == 0 ? "\(fadeMin / 60) 小时" : "\(fadeMin) 分钟")没碰 → 胶囊变淡，虚线") }
                }
                if !keep && !unseen && archMin > 0 && q >= Double(archMin) * timing.minute && !c.hasOutstanding { toArchive.append(c) }
            case .archived:
                break
            }
        }
        for c in toShelve where !c.isClosing {
            if longTasks.contains(ObjectIdentifier(c)) {
                Log.info("AI 卡片：「\(c.topic.prefix(20))」在用工具、\(Int(timing.quickReply)) 秒没出新的回答 → 长任务，收到右上角")
            } else {
                Log.info("AI 卡片：「\(c.topic.prefix(20))」1 分钟没碰 → \(c.dock == .float ? "收到右上角" : "收回胶囊")")
            }
            shelve(c, unpin: false)
        }
        if !toArchive.isEmpty { archive(toArchive) }
        refreshItems()
        refreshPanel()
        saveOpenList()
    }

    /// 要不要找你：变成「要你确认 / 拍板 / 做完了没看」的那一下
    private func checkAttention(_ c: AgentCardShell) {
        guard !c.restoring else { return }                  // 重启后正在放回：放好了再看（finishRestore）
        guard c.wantsAttention else { c.attnFlag = false; return }
        guard !c.attnFlag, !c.animBusy else { return }      // 正在飞：落地后下一次再看
        c.attnFlag = true
        attention(c)
    }

    /// 收着时做完了 / 要你确认：没别的展开着就原地展开精简卡，否则在圆点上闪琥珀
    private func attention(_ c: AgentCardShell) {
        switch c.dock {
        case .expanded:
            c.idleSince = Self.now()
        case .shelf:
            if expanded != nil || taskPanel?.isOpen == true {
                c.attnAt = Self.now()
                Log.info("AI 卡片：「\(c.topic.prefix(20))」要你看，另一张正开着 → 先在圆点上闪琥珀")
                relayout()
                strips.values.compactMap { $0.item(for: c) }.first?.pop()
            } else {
                Log.info("AI 卡片：「\(c.topic.prefix(20))」在后台\(c.needsYou ? "要你确认" : "做完了") → 右上角展开精简卡")
                expand(c, auto: true)
            }
        default:
            break
        }
    }

    // MARK: 状态

    var expanded: AgentCardShell? { convs.first { $0.dock == .expanded && !$0.isClosing } }
    var shelved: [AgentCardShell] { convs.filter { $0.dock == .shelf && !$0.isClosing } }
    var archived: [AgentCardShell] { convs.filter { $0.dock == .archived && !$0.isClosing } }
    var isPanelOpen: Bool { taskPanel?.isOpen == true }

    /// 琥珀：收着、而且要你确认 / 拍板 / 有没成功的 / 做完了没看（重启后正在放回的先不算：回放时会被算成没看过）
    func isAmber(_ c: AgentCardShell) -> Bool {
        c.dock == .shelf && !c.restoring && (c.needsYou || (!c.isWorking && !c.seen))
    }

    private func rank(_ c: AgentCardShell) -> Int { isAmber(c) ? 0 : c.isWorking ? 1 : 2 }

    /// 做完看过的（不在跑、不琥珀）：胶囊架上只留图标（排在最前也不占带字的胶囊），指针停上去再展开
    func isQuiet(_ c: AgentCardShell) -> Bool { rank(c) == 2 }

    /// 打头那个带不带字：只有等你的（琥珀：要你确认 / 拍板、做完了没看）才是带字的胶囊。
    /// 只是在跑的收成圆点（彩虹环在转就看得出在跑），指针停上去再展开看主题和这一步 —— 几个对话一起跑时不再总有一条长胶囊占着右上角
    func leadShowsText(_ c: AgentCardShell) -> Bool { isAmber(c) }

    /// 胶囊架的顺序：琥珀的在前（先到先排），然后在跑的（新的在前），然后做完看过的（新的在前）
    func ordered(_ list: [AgentCardShell]) -> [AgentCardShell] {
        list.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if ra == 0, a.attnAt != b.attnAt { return a.attnAt < b.attnAt }
            return a.born > b.born
        }
    }

    // MARK: 收到右上角 / 展开 / 拖出来 / 关掉 / 归档

    /// 收到右上角（手边的、右上角展开着的）：各块往问题胶囊收拢，再飞到胶囊架上它的位置；收起来就取消钉住
    /// hint：前两次从手边收走时提示一句怎么用（拖回来的不提示：会拖的已经知道）
    func shelve(_ c: AgentCardShell, unpin: Bool = true, animated: Bool = true, hint: Bool = true) {
        guard !c.isClosing, c.dock == .float || c.dock == .expanded else { return }
        let wasVisible = c.window.isVisible
        let fromFloat = c.dock == .float
        let from = c.pillRectCG
        let img = c.pill.snapshotImage()
        if fromFloat || c.shelfDisplay == nil { c.shelfDisplay = Self.screen(for: c.occupiedFrameCG).tapkiteDisplayID }
        if unpin && c.isPinned { c.setPinned(false) }
        c.dock = .shelf
        c.compact = false
        c.nextWaiting = nil
        c.countdown = nil
        c.idleSince = Self.now()
        c.attnFlag = c.wantsAttention
        if isAmber(c) { c.attnAt = Self.now() }
        let key = ObjectIdentifier(c)
        relayout(hiding: [key])
        refreshPanel()
        panel?.updateMonitors()
        if hint && fromFloat && wasVisible { shelveHint(display: c.shelfDisplay) }
        // 收进了「+N」（圆点满了）：没有自己的位置，直接收起
        guard let strip = strips[c.shelfDisplay ?? 0], let it = strip.item(for: c) else { c.hideWindows(); return }
        guard animated, wasVisible else {
            c.hideWindows()
            strip.show(it, fade: true)
            return
        }
        c.animBusy = true
        // 收拢（减弱动态效果时是 150ms 淡出）→ 飞过去（减弱动态效果时胶囊 150ms 淡入）
        c.converge { [weak self, weak c] in
            guard let self, let c else { return }
            guard !c.isClosing, c.dock == .shelf else { c.animBusy = false; return }     // 半路被关了 / 又拿出来了
            c.hideWindows()
            // 收拢的这 0.3 秒里胶囊架可能重排过：按现在的位置飞；没位置了（挤进「+N」）就不飞
            guard let strip = self.strips[c.shelfDisplay ?? 0], let it = strip.item(for: c) else { c.animBusy = false; return }
            if SS.reduceMotion { c.animBusy = false; strip.show(it, fade: true); return }
            AgentShelfFlight.fly(from: from, to: strip.rectCG(of: it), image: img, toImage: it.snapshotImage(), duration: fromFloat ? AIMotion.flightLong : AIMotion.flight, arc: fromFloat) { [weak c, weak strip, weak it] in
                c?.animBusy = false
                if let strip, let it { strip.show(it, fade: false); it.land() }
            }
        }
    }

    /// 展开（auto = 后台做完 / 要你确认时自己展开：精简卡、不抢焦点、不算看过；否则是你点的：完整卡、原窗口亮一下）
    func expand(_ c: AgentCardShell, auto: Bool, animated: Bool = true) {
        guard !c.isClosing, c.dock == .shelf || c.dock == .archived else { return }
        if let other = expanded, other !== c { shelve(other, unpin: false, animated: animated) }
        closePanel()
        let key = ObjectIdentifier(c)
        let fromItem = strips[c.shelfDisplay ?? 0]?.item(for: c)
        let from = fromItem.map { strips[c.shelfDisplay ?? 0]!.rectCG(of: $0) }
        let fromImg = fromItem?.snapshotImage()
        c.dock = .expanded
        c.compact = auto
        c.idleSince = Self.now()
        if !auto {
            touched(c)
            ping(c)
        }
        c.attnFlag = c.wantsAttention
        let screen = Self.screen(display: c.shelfDisplay)
        let anim = animated && !SS.reduceMotion && from != nil
        c.showDocked(on: screen, hideBlocks: anim)
        if animated && SS.reduceMotion { c.fadeIn() }
        relayout(hiding: [], skip: key)
        panel?.updateMonitors()
        guard anim, let from else { return }
        c.animBusy = true
        AgentShelfFlight.fly(from: from, to: c.pillRectCG, image: fromImg, toImage: c.pill.snapshotImage(), duration: AIMotion.morph, arc: false) { [weak c] in
            guard let c else { return }
            c.animBusy = false
            c.revealBlocks(fast: false)
        }
    }

    /// 胶囊拖出来：在松手的地方长成一张独立的卡（钉住：点别处、1 分钟都不收；拖顶栏回右上角就放回去）
    func dragOut(_ c: AgentCardShell, at p: CGPoint, from: CGRect, image: NSImage?) {
        guard !c.isClosing, c.dock == .shelf else { return }
        c.dock = .float
        c.compact = false
        c.setPinned(true)
        touched(c)
        let vis = ScreenGeometry.visibleFrameCG(Self.screen(for: CGRect(origin: p, size: .zero)))
        let tl = CGPoint(x: min(max(vis.minX + SM.right, p.x - 40), vis.maxX - SM.right - c.columnWidth), y: max(vis.minY + SM.top, p.y - 22))
        let anim = !SS.reduceMotion
        c.showFree(topLeft: tl, hideBlocks: anim)
        if !anim { c.fadeIn() }
        relayout()
        panel?.updateMonitors()
        Log.info("AI 卡片：把胶囊拖出来 → 独立的卡（钉住）")
        guard anim else { return }
        c.animBusy = true
        AgentShelfFlight.fly(from: from, to: c.pillRectCG, image: image, toImage: c.pill.snapshotImage(), duration: AIMotion.morph, arc: false) { [weak c] in
            c?.animBusy = false
            c?.revealBlocks(fast: false)
        }
    }

    /// 移除（往右划、面板里关）：stop = 在跑的先停掉
    func remove(_ c: AgentCardShell, stop: Bool) {
        guard !c.isClosing else { return }
        if stop, c.running {
            Log.info("AI 卡片：「\(c.topic.prefix(20))」还在跑 → 停止并移除")
            c.requestStop()
        }
        c.close(animated: true)
    }

    /// 很久没碰的一起归档：只提示一次
    private func archive(_ list: [AgentCardShell]) {
        for c in list {
            c.dock = .archived
            c.stale = false
            c.hideWindows()
            Log.info("AI 卡片：「\(c.topic.prefix(20))」很久没碰、都看过了 → 归档（任务面板里能找回）")
        }
        relayout()
        refreshPanel()
        let m = Settings.shared.aiCardArchiveMinutes
        let span = m >= 60 && m % 60 == 0 ? "\(m / 60) 小时" : "\(m) 分钟"
        notice("归档了 \(list.count) 个 \(span)没碰的对话 · 任务面板里能找回", display: list.first?.shelfDisplay)
    }

    /// 从归档放回右上角（展开给你看）
    func unarchive(_ c: AgentCardShell) {
        guard c.dock == .archived else { return }
        c.dock = .shelf
        c.touchedAt = Self.now()
        relayout()
        Log.info("AI 卡片：从归档里放回右上角")
        expand(c, auto: false)
    }

    /// 「下一个等你的」：这张缩回它的圆点，下一张同时从它的圆点长出来（没有先收再开的前摇）
    func swap(from cur: AgentCardShell, to next: AgentCardShell) {
        guard !cur.isClosing, !next.isClosing, cur.dock == .expanded, next.dock == .shelf else {
            if next.dock == .shelf { expand(next, auto: false) }
            return
        }
        let snap = cur.columnSnapshot()
        let curRect = cur.columnFrameCG
        let display = next.shelfDisplay ?? cur.shelfDisplay ?? 0
        let fromItem = strips[display]?.item(for: next)
        let from = fromItem.map { strips[display]!.rectCG(of: $0) }
        let fromImg = fromItem?.snapshotImage()
        // 这张：收回去（不飞弧线，直接缩进它的圆点；收起来就取消钉住）
        cur.hideWindows()
        if cur.isPinned { cur.setPinned(false) }
        cur.dock = .shelf
        cur.compact = false
        cur.nextWaiting = nil
        cur.countdown = nil
        cur.idleSince = Self.now()
        cur.attnFlag = cur.wantsAttention
        if isAmber(cur) { cur.attnAt = Self.now() }
        // 下一张：展开（是你点的：完整卡、看过、原窗口亮一下）
        next.dock = .expanded
        next.compact = false
        touched(next)
        ping(next)
        next.attnFlag = next.wantsAttention
        let anim = !SS.reduceMotion
        next.showDocked(on: Self.screen(display: next.shelfDisplay), hideBlocks: anim && from != nil)
        if !anim { next.fadeIn() }
        relayout(hiding: [ObjectIdentifier(cur)], skip: ObjectIdentifier(next))
        panel?.updateMonitors()
        Log.info("AI 卡片：点了「下一个等你的」→ 换成「\(next.topic.prefix(20))」")
        let strip = strips[cur.shelfDisplay ?? 0]
        let slotItem = strip?.item(for: cur)
        let slot = slotItem.flatMap { it in strip?.rectCG(of: it) }
        guard anim else { if let strip, let slotItem { strip.show(slotItem, fade: true) }; return }
        cur.animBusy = true
        AgentShelfFlight.shrink(image: snap, from: curRect, into: slot ?? CGRect(x: curRect.maxX - 44, y: curRect.minY, width: 44, height: 44)) { [weak cur, weak strip, weak slotItem] in
            cur?.animBusy = false
            if let strip, let slotItem { strip.show(slotItem, fade: false); slotItem.land() }
        }
        guard let from else { next.revealBlocks(fast: true); return }
        next.animBusy = true
        AgentShelfFlight.fly(from: from, to: next.pillRectCG, image: fromImg, toImage: next.pill.snapshotImage(), duration: AIMotion.morph, arc: false) { [weak next] in
            next?.animBusy = false
            next?.revealBlocks(fast: true)
        }
    }

    /// 点了展开着那张上的「下一个等你的」
    func nextTapped(_ cur: AgentCardShell) {
        guard let n = cur.nextWaiting, let next = convs.first(where: { ObjectIdentifier($0) == n.target }) else { return }
        swap(from: cur, to: next)
    }

    /// 点别处（AnswerPanel 转来；外壳各自判断过钉住 / 刚出现）
    func outsideClicked(_ c: AgentCardShell) {
        guard !c.isPinned, !c.isClosing else { return }
        switch c.dock {
        case .float:
            guard c.window.isVisible else { return }
            if c.hasOutstanding || c.isMain {
                Log.info("AI 卡片：\(c.isMain ? "主会话" : c.running ? "运行中" : "还有没办完的")，点了别处 → 收到右上角")
                shelve(c)
            } else {
                c.close(animated: true)
            }
        case .expanded:
            if c.compact { return }       // 精简卡：点别处不会让它消失
            // 从右上角点开的：点别处收回胶囊（不关掉，办没办完都一样）；只有放在屏幕中间、没钉住的才会点别处就没了
            Log.info("AI 卡片：「\(c.topic.prefix(20))」右上角展开着，点了别处 → 收回胶囊")
            shelve(c)
        default:
            break
        }
    }

    /// 要开新卡了：手边那张有内容（或没办完）就收到右上角，什么都没有就关掉
    func makeWay(_ c: AgentCardShell) {
        guard !c.isClosing, !c.isPinned, c.dock == .float else { return }
        if c.hasContent || c.hasOutstanding || c.isMain {
            Log.info("AI 卡片：又开了一个对话 → 手边那张收到右上角")
            shelve(c)
        } else {
            c.close(animated: true)
        }
    }

    /// 卡片上的「–」/ Esc / ⌘W：收到右上角（任务照跑）
    func requestShelve(_ c: AgentCardShell) {
        guard enabled else { c.close(animated: true); return }
        if c.dock == .float || c.dock == .expanded {
            Log.info("AI 卡片：「\(c.topic.prefix(20))」点了「–」/ Esc / ⌘W → \(c.dock == .float ? "收到右上角" : "收回胶囊")")
        }
        shelve(c)
    }

    // MARK: 主会话、接着问（4b）

    /// 锁定的主会话（同时最多一个）
    var mainConv: AgentCardShell? { convs.first { $0.isMain && !$0.isClosing } }

    /// 卡片上的锚：锁定 / 取消主会话。同时只有一个：锁另一个就换过去（关掉主会话的解除在外壳 close 里）
    func setMain(_ c: AgentCardShell, _ on: Bool) {
        guard !c.isClosing, on != c.isMain else { return }
        if on { for o in convs where o !== c && o.isMain { o.isMain = false } }
        c.isMain = on
        Log.info("AI 卡片：「\(c.topic.prefix(20))」\(on ? "设为主会话（之后在任何窗口长按都接着它问）" : "取消主会话")")
        let display = c.shelfDisplay ?? Self.screen(for: c.occupiedFrameCG).tapkiteDisplayID
        notice(on ? "设为主会话：之后在任何窗口长按，都接着这个对话问；说「新开一个」才另开" : "取消主会话：之后长按照常判断接着问还是新开", display: display)
        refreshPanel()
    }

    /// 长按接着问一个关掉不久的对话（在手边重新打开了）：从「最近」里拿掉
    func dropRecent(key: String) {
        recent.removeAll { $0.key == key }
        refreshPanel()
    }

    /// 接着问：长按的这句接进了收着 / 右上角展开着 / 归档的对话 → 拿到手边（长按处附近），像刚问完一样
    /// （从胶囊 / 原来的顶栏沿弧线飞过去，各块落地后依次出来；归档的直接淡入）。手边那张有内容的给它让位（和开新卡一样）；
    /// 已经在手边的不挪
    func bringToHand(_ c: AgentCardShell, near p: CGPoint) {
        guard !c.isClosing else { return }
        guard c.dock != .float else { c.window.orderFrontRegardless(); return }
        let was = c.dock
        var from: CGRect?, img: NSImage?
        switch was {
        case .shelf:
            if let s = strips[c.shelfDisplay ?? 0], let it = s.item(for: c) { from = s.rectCG(of: it); img = it.snapshotImage() }
        case .expanded:
            from = c.pillRectCG
            img = c.pill.snapshotImage()
            c.hideWindows()
        default:
            break
        }
        panel?.closeDismissable(except: c)
        c.dock = .float
        c.compact = false
        c.nextWaiting = nil
        c.countdown = nil
        c.stale = false
        touched(c)
        let anim = from != nil && !SS.reduceMotion
        c.showNear(p, hideBlocks: anim)
        if !anim { c.fadeIn() }
        relayout()
        refreshPanel()
        panel?.updateMonitors()
        Log.info("AI 卡片：接着问「\(c.topic.prefix(20))」→ 从\(was == .archived ? "归档" : was == .expanded ? "右上角展开" : "右上角")拿到手边")
        guard anim, let from else { return }
        c.animBusy = true
        AgentShelfFlight.fly(from: from, to: c.pillRectCG, image: img, toImage: c.pill.snapshotImage(), duration: AIMotion.flight, arc: true) { [weak c] in
            c?.animBusy = false
            c?.revealBlocks(fast: false)
        }
    }

    // MARK: 卡片顶栏拖到右上角（虚线框）

    /// 开始拖顶栏：右上角展开着的拖出来就是一张独立的卡（钉住）
    func pillDragBegan(_ c: AgentCardShell) {
        guard enabled else { return }
        if c.dock == .expanded {
            c.dock = .float
            c.compact = false
            c.nextWaiting = nil
            touched(c)
            relayout()
            panel?.updateMonitors()
            Log.info("AI 卡片：把右上角的卡拖出来 → 独立的卡（钉住）")
        }
    }

    func pillDragMoved(_ c: AgentCardShell, to p: CGPoint) {
        guard enabled else { return }
        let hot = Self.inZone(p)
        showZone(at: p, hot: hot, text: hot ? "松手 → 收回右上角" : "拖到这里 = 收回右上角", below: c.window)
    }

    /// 松手：在虚线框里 → 收回胶囊、取消钉住（返回 true）
    func pillDragEnded(_ c: AgentCardShell, at p: CGPoint) -> Bool {
        guard enabled else { return false }
        let hot = Self.inZone(p)
        hideZone()
        guard hot else { return false }
        Log.info("AI 卡片：拖回右上角 → 收成胶囊")
        c.shelfDisplay = Self.screen(for: CGRect(origin: p, size: .zero)).tapkiteDisplayID
        shelve(c, unpin: true, hint: false)
        return true
    }

    /// 虚线框：屏幕右上角、宽 420 高 60；p 在它附近（上面 64pt、右边 440pt 里）算拖进去了
    static func zoneRect(on screen: NSScreen) -> CGRect {
        let v = ScreenGeometry.visibleFrameCG(screen)
        return CGRect(x: v.maxX - 6 - SM.zone.width, y: v.minY + SM.top - 8, width: SM.zone.width, height: SM.zone.height)
    }
    static func inZone(_ p: CGPoint) -> Bool {
        guard let s = ScreenGeometry.screen(containing: p) else { return false }
        let v = ScreenGeometry.visibleFrameCG(s)
        return p.y < v.minY + SM.top + 64 && p.x > v.maxX - 440
    }

    /// below：虚线框压在拖着的那张卡下面（拖胶囊时跟着手指的那块另有窗口，在最上面）
    private func showZone(at p: CGPoint, hot: Bool, text: String, below w: NSWindow? = nil) {
        guard let s = ScreenGeometry.screen(containing: p) ?? NSScreen.main else { return }
        let z = zone ?? AgentShelfZone()
        zone = z
        z.show(rect: Self.zoneRect(on: s), hot: hot, text: text, below: w)
    }

    private func hideZone() { zone?.hide() }

    // MARK: 胶囊 / 圆点上的按、拖、划

    private struct Press {
        enum Mode { case none, swipe, drag, held }
        weak var item: AgentShelfItem?
        weak var conv: AgentCardShell?
        let start: CGPoint
        var last: CGPoint
        var mode: Mode = .none
        var dx: CGFloat = 0
        var hot = false
        var off: CGPoint = .zero
        var image: NSImage?
        let touch: Bool
    }

    func pressBegan(_ it: AgentShelfItem, at p: CGPoint, touch: Bool) {
        guard enabled else { return }
        longTimer?.invalidate()
        press = Press(item: it, conv: it.conv, start: p, last: p, touch: touch)
        guard !touch else { return }      // 全屏层转来的长按走 touchHoldBegan
        let t = Timer(timeInterval: timing.longPress, repeats: false) { [weak self] _ in
            guard let self, var s = self.press, s.mode == .none, let it = s.item else { return }
            s.mode = .held
            self.press = s
            self.openPanel(from: it)
        }
        RunLoop.main.add(t, forMode: .common)
        longTimer = t
    }

    func pressMoved(to p: CGPoint) {
        guard var s = press, s.mode != .held, let it = s.item else { return }
        s.last = p
        let dx = p.x - s.start.x, dy = p.y - s.start.y
        if s.mode == .none && hypot(dx, dy) > 6 {
            longTimer?.invalidate()
            guard s.conv != nil else { press = s; return }       // 「+N」不能拖
            // 往右划 = 移除；往左 / 往下拖 = 拿出来（按方向分开）
            s.mode = dx > 0 && abs(dy) < dx * 0.8 ? .swipe : .drag
            if s.mode == .drag {
                let r = it.screenRectCG
                s.off = CGPoint(x: min(p.x - r.minX, 34), y: p.y - r.minY)
                s.image = it.snapshotImage()
                it.lifted = true
                let g = ghost ?? AgentShelfDragGhost()
                ghost = g
                if let c = s.conv { g.show(conv: c, status: c.shelfStatus(), amber: isAmber(c), stale: c.stale) }
            }
        }
        switch s.mode {
        case .swipe:
            s.dx = max(0, dx)
            it.swipeOffset = s.dx
        case .drag:
            s.hot = Self.inZone(p)
            ghost?.move(to: CGPoint(x: p.x - s.off.x, y: p.y - s.off.y), hint: s.hot ? "松手 → 放回去" : "松手 → 变成独立窗口")
            showZone(at: p, hot: s.hot, text: "")
        default:
            break
        }
        press = s
    }

    func pressEnded(at p: CGPoint) {
        longTimer?.invalidate()
        longTimer = nil
        guard let s = press else { return }
        press = nil
        guard let it = s.item else { return }
        switch s.mode {
        case .none:
            tap(it)
        case .held:
            break
        case .swipe:
            if s.dx > 70, let c = s.conv {
                Log.info("AI 卡片：往右划走「\(c.topic.prefix(20))」→ \(c.running ? "停止并移除" : "移除")")
                it.swipeAway { [weak self, weak c] in
                    guard let self, let c else { return }
                    self.remove(c, stop: true)
                }
            } else {
                it.swipeOffset = 0
            }
        case .drag:
            let from = ghost?.capsuleRectCG ?? it.screenRectCG
            ghost?.hide()
            hideZone()
            if s.hot || s.conv == nil {
                it.lifted = false
                it.land()
            } else if let c = s.conv {
                it.lifted = false
                it.alphaValue = 0
                dragOut(c, at: s.last, from: from, image: s.image)
            }
        }
    }

    /// 点：胶囊 / 圆点 = 展开（原窗口亮一下）；「+N」= 任务面板
    func tap(_ it: AgentShelfItem) {
        guard enabled else { return }
        if it.kind == .more { togglePanel(from: it); return }
        guard let c = it.conv, !c.isClosing, !c.animBusy else { return }
        if c.dock == .shelf { expand(c, auto: false) }
    }

    // MARK: 任务面板

    func togglePanel(from it: AgentShelfItem? = nil) {
        if isPanelOpen { closePanel() } else { openPanel(from: it) }
    }

    func openPanel(from it: AgentShelfItem? = nil) {
        guard enabled else { return }
        if let ex = expanded, !ex.animBusy, !ex.isPinned { shelve(ex, unpin: false) }     // 展开着的先收回去（钉住的不动）
        let d = it.flatMap { i in strips.first { $0.value.contains(i) }?.key } ?? strips.keys.first ?? NSScreen.main?.tapkiteDisplayID ?? 0
        panelDisplay = d
        let p = taskPanel ?? makePanel()
        taskPanel = p
        refreshPanel(force: true)
        let vis = ScreenGeometry.visibleFrameCG(Self.screen(display: d))
        p.open(right: vis.maxX - SM.right, top: vis.minY + SM.top + SM.height + 10, maxHeight: floor(vis.height * 0.72))
        Log.info("AI 卡片：打开任务面板")
        panel?.updateMonitors()
    }

    func closePanel() {
        guard let p = taskPanel, p.isOpen else { return }
        p.close()
        panel?.updateMonitors()
    }

    private func makePanel() -> AgentTaskPanel {
        let p = AgentTaskPanel()
        p.onRow = { [weak self] k in self?.panelRow(k) }
        p.onStop = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            Log.info("AI 卡片：任务面板里停止「\(c.topic.prefix(20))」")
            c.requestStop()
            self.refreshPanel()
        }
        p.onClose = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            self.remove(c, stop: true)
        }
        p.onRestore = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            self.closePanel()
            self.unarchive(c)
        }
        p.onStarred = { [weak self] i in
            guard let self, self.panelStarred.indices.contains(i) else { return }
            let id = self.panelStarred[i]
            self.closePanel()
            Log.info("AI 卡片：从「星标」打开一个对话")
            self.onOpenStarred?(id)
        }
        p.onReopen = { [weak self] i in
            guard let self, self.recent.indices.contains(i) else { return }
            let r = self.recent.remove(at: i)
            self.closePanel()
            Log.info("AI 卡片：从「最近」重新打开「\(r.topic.prefix(20))」")
            r.reopen?()
        }
        return p
    }

    private func conv(_ k: ObjectIdentifier) -> AgentCardShell? { convs.first { ObjectIdentifier($0) == k && !$0.isClosing } }

    private func panelRow(_ k: ObjectIdentifier) {
        guard let c = conv(k) else { return }
        closePanel()
        ping(c)
        switch c.dock {
        case .shelf: expand(c, auto: false)
        case .float, .expanded: c.window.orderFrontRegardless()
        case .archived: unarchive(c)
        }
    }

    /// 星标变了（加 / 取消 / 删掉了记录）：面板开着就重列
    func starsChanged() { refreshPanel() }

    /// 面板里的行：所有对话（不含归档），已归档，星标（标了星、没开着的），最近（已经在「星标」里的不重复列）
    private func refreshPanel(force: Bool = false) {
        guard let p = taskPanel, p.isOpen || force else { return }
        let now = Self.now()
        func ring(_ c: AgentCardShell) -> AgentStatusRing.Ring { !c.restoring && (isAmber(c) || c.needsYou) ? .amber : c.isWorking ? .run : .none }
        func age(_ t: CFTimeInterval) -> String { AgentShellStyle.duration(max(1, now - t)) }
        let act = convs.filter { !$0.isClosing && $0.dock != .archived }.map { c -> AgentTaskPanel.Row in
            let s = c.shelfStatus()
            let sub = (c.isMain ? "主会话 · " : "") + (c.stale ? "很久没碰 · " : "") + s.line + " · " + age(c.born)
            return .init(kind: .active, key: ObjectIdentifier(c), index: 0, title: c.topic, sub: sub, bundleID: c.bundleID, ring: ring(c), running: c.running)
        }
        let arch = archived.map { c in
            AgentTaskPanel.Row(kind: .archived, key: ObjectIdentifier(c), index: 0, title: c.topic, sub: "已归档 · " + c.shelfStatus().line, bundleID: c.bundleID, ring: .none, running: false)
        }
        let open = Set(convs.filter { !$0.isClosing }.compactMap(\.conversationKey))
        let stars = Array((starredRecords?() ?? []).filter { !open.contains($0.id.uuidString) }.prefix(SM.starredMax))
        panelStarred = stars.map(\.id)
        let starKeys = Set(stars.map(\.id.uuidString))
        let star = stars.enumerated().map { i, r in
            AgentTaskPanel.Row(kind: .starred, key: nil, index: i, title: r.topic,
                               sub: "星标 · " + AgentShellStyle.duration(max(1, Date().timeIntervalSince(r.updated))) + "前更新",
                               bundleID: r.bundleID, ring: .none, running: false)
        }
        let rec = recent.enumerated().filter { !starKeys.contains($0.element.key ?? "") }.map { i, r in
            AgentTaskPanel.Row(kind: .recent, key: nil, index: i, title: r.topic, sub: "已关闭 · " + age(r.closedAt) + "前", bundleID: r.bundleID, ring: .none, running: false)
        }
        p.update(active: act, archived: arch, starred: star, recent: rec)
    }

    // MARK: 胶囊架

    /// 人换到另一块屏幕上（停了 0.5 秒）：收着的都跟过去。正按着 / 拖着胶囊、有动画在走时先不换
    private func followActiveScreen() {
        guard let p = Self.activePoint(), let d = ScreenGeometry.screen(containing: p)?.tapkiteDisplayID else { return }
        guard let cur = activeDisplay, NSScreen.screens.contains(where: { $0.tapkiteDisplayID == cur }) else {
            activeDisplay = d
            pendingDisplay = nil
            relayout()
            return
        }
        guard d != cur else { pendingDisplay = nil; return }
        let now = CACurrentMediaTime()
        guard let pend = pendingDisplay, pend.id == d else { pendingDisplay = (d, now); return }
        guard now - pend.since >= 0.5, press == nil, zone == nil, ghost == nil, !convs.contains(where: { $0.animBusy }) else { return }
        pendingDisplay = nil
        activeDisplay = d
        let n = convs.filter { !$0.isClosing && $0.dock == .shelf }.count
        if n > 0 {
            if panelDisplay != d { closePanel() }
            Log.info("AI 卡片：换到另一块屏幕（\(Self.screen(display: d).localizedName)）→ 右上角的 \(n) 个跟过去")
            relayout()
        }
    }

    /// 收着的排在哪块屏幕：人在的那块（还没定 / 那块屏幕没了：它自己记的那块）；右上角展开着的就在它展开的那块
    private func display(for c: AgentCardShell) -> CGDirectDisplayID {
        if c.dock == .shelf, let a = activeDisplay, NSScreen.screens.contains(where: { $0.tapkiteDisplayID == a }) { return a }
        return Self.screen(display: c.shelfDisplay).tapkiteDisplayID
    }

    /// 按现在的状态排每块屏幕的胶囊架。hiding：先不露出来的（等飞过去的胶囊落地）；skip：要展开的那张（它的胶囊不排）
    func relayout(hiding: Set<ObjectIdentifier> = [], skip: ObjectIdentifier? = nil, animated: Bool = true) {
        var byDisplay: [CGDirectDisplayID: [AgentCardShell]] = [:]
        for c in convs where !c.isClosing && (c.dock == .shelf || c.dock == .expanded) {
            let d = display(for: c)
            if c.shelfDisplay != d { c.shelfDisplay = d }
            byDisplay[d, default: []].append(c)
        }
        for (d, s) in strips where byDisplay[d] == nil {
            s.sortedKeys = []
            s.apply([], right: 0, vis: .zero, hiding: [], animated: animated)
        }
        for (d, list) in byDisplay {
            let strip = strips[d] ?? {
                let s = AgentShelfStrip(display: d)
                s.shelf = self
                strips[d] = s
                return s
            }()
            let screen = Self.screen(display: d)
            let vis = ScreenGeometry.visibleFrameCG(screen)
            let ex = list.first { $0.dock == .expanded }
            let rest = ordered(list.filter { $0.dock == .shelf && ObjectIdentifier($0) != skip })
            strip.sortedKeys = rest.map(ObjectIdentifier.init)
            var entries: [AgentShelfStrip.Entry] = []
            // 最需要你的那个是带字的胶囊；做完看过的排在最前也只留图标
            for (i, c) in rest.enumerated() { entries.append(.init(kind: ex == nil && i == 0 && leadShowsText(c) ? .capsule : .dot, conv: c)) }
            // 打头那个（没有展开着的时候）收成图标也不算在 4 个圆点里
            let lead = ex == nil ? rest.first.map(ObjectIdentifier.init) : nil
            let dots = entries.filter { $0.kind == .dot && $0.conv.map(ObjectIdentifier.init) != lead }
            if dots.count > SM.maxDots {
                // 圆点最多 4 个：再多的收进「+N」（点开任务面板）
                let hidden = Array(dots.dropFirst(SM.maxDots))
                let hid = Set(hidden.compactMap { $0.conv.map(ObjectIdentifier.init) })
                entries.removeAll { e in e.conv.map { hid.contains(ObjectIdentifier($0)) } ?? false }
                entries.append(.init(kind: .more, conv: nil, count: hidden.count, amber: hidden.contains { $0.conv.map(isAmber) ?? false }))
            }
            var right = vis.maxX - SM.right
            if let ex {
                // 展开着的那张占了右上角：排在它（含卡片栏）左边
                let occ = ex.occupiedFrameCG
                right = min(right, occ.minX - SM.gap)
            }
            strip.apply(entries, right: right, vis: vis, hiding: hiding, animated: animated)
            for e in entries { if let c = e.conv, let it = strip.item(for: c) { it.update(conv: c, status: c.shelfStatus(), amber: isAmber(c)) } }
        }
        updateNextWaiting()
    }

    /// 胶囊上的字、状态环（每 0.25 秒；变了才画）
    func refreshItems(force: Bool = false) {
        for s in strips.values {
            for it in s.liveItems {
                guard let c = it.conv, !c.isClosing else { continue }
                it.update(conv: c, status: c.shelfStatus(), amber: isAmber(c), force: force)
            }
            s.refreshMore { [weak self] cs in cs.contains { self?.isAmber($0) ?? false } }
        }
        // 顺序变了（谁变琥珀了、谁做完了）、打头那个该不该带字变了（停掉了 → 只留图标）：重排
        for (d, s) in strips {
            let list = ordered(convs.filter { !$0.isClosing && $0.dock == .shelf && $0.shelfDisplay == d })
            let want = list.map(ObjectIdentifier.init)
            let ex = convs.contains { !$0.isClosing && $0.dock == .expanded && $0.shelfDisplay == d }
            let lead = !ex && list.first.map { leadShowsText($0) } == true
            if want != s.sortedKeys || lead != (s.entries.first?.kind == .capsule) { relayout(); break }
        }
        updateNextWaiting()
        onRefresh?()
    }

    /// 展开着的完整卡：还有别的在等你 →「下一个等你的：主题 · 共 N 个」
    private func updateNextWaiting() {
        for c in convs where c.dock != .expanded && c.nextWaiting != nil { c.nextWaiting = nil }
        guard let ex = expanded else { return }
        let others = convs.filter { $0 !== ex && !$0.isClosing && isAmber($0) }.sorted { $0.attnAt < $1.attnAt }
        let want = ex.compact || others.isEmpty ? nil
            : AgentNextWaiting(topic: others[0].topic, count: others.count, bundleIDs: others.prefix(3).map(\.bundleID), target: ObjectIdentifier(others[0]))
        if ex.nextWaiting != want { ex.nextWaiting = want }
    }

    /// 展开着的那张排完了（大小变了）：右上角的圆点跟着让
    func expandedLayoutChanged(_ c: AgentCardShell) {
        guard c.dock == .expanded, let s = strips[c.shelfDisplay ?? 0] else { return }
        let occ = c.occupiedFrameCG
        if abs(s.lastRight - min(ScreenGeometry.visibleFrameCG(Self.screen(display: c.shelfDisplay)).maxX - SM.right, occ.minX - SM.gap)) > 0.5 { relayout() }
    }

    /// 右上角那一排的对话，从左往右（眼睛看到的顺序）：有自己位置的胶囊 / 圆点（收进「+N」里的不算），右上角展开着的那张
    /// 在它们右边。字条里 ⌘1、⌘2… 数的就是这个
    var rowLeftToRight: [AgentCardShell] {
        var out: [(x: CGFloat, conv: AgentCardShell)] = []
        for s in strips.values {
            for it in s.liveItems {
                if let c = it.conv, !c.isClosing { out.append((s.rectCG(of: it).minX, c)) }
            }
        }
        if let ex = expanded, !out.contains(where: { $0.conv === ex }) { out.append((ex.occupiedFrameCG.minX, ex)) }
        return out.sorted { $0.x < $1.x }.map(\.conv)
    }

    /// 某点（CG）上的胶囊 / 圆点 / 「+N」
    func item(at p: CGPoint) -> AgentShelfItem? {
        for s in strips.values { if let it = s.item(at: p) { return it } }
        return nil
    }

    /// 某个对话的胶囊 / 圆点（测试用）
    func item(for c: AgentCardShell) -> AgentShelfItem? {
        for s in strips.values { if let it = s.item(for: c) { return it } }
        return nil
    }

    /// 胶囊架（测试用：按屏幕）
    func strip(for c: AgentCardShell) -> AgentShelfStrip? { strips[c.shelfDisplay ?? 0] }
    var allStrips: [AgentShelfStrip] { Array(strips.values) }

    // MARK: 原窗口亮一下、提示

    /// 点圆点 / 胶囊 / 面板里的行：发起时那个窗口亮一下边框（知道它在哪才亮）
    func ping(_ c: AgentCardShell) {
        guard let id = c.originWindow, let f = Self.windowFrame(id), f.width >= 8, f.height >= 8 else { return }
        pingLog.append(f)
        AgentWindowPing.flash(f)
    }

    /// 胶囊架下面一条提示（默认 2.2 秒）
    func notice(_ text: String, display: CGDirectDisplayID?, duration: TimeInterval = 2.2) {
        noticeLog.append(text)
        let t = toastView ?? AgentShelfToast()
        toastView = t
        let vis = ScreenGeometry.visibleFrameCG(Self.screen(display: display))
        t.show(text, right: vis.maxX - SM.right, top: vis.minY + SM.top + SM.height + 12, duration: duration)
    }

    static let shelveHintText = "收在右上角了 · 点一下接着看 · 往右划掉就关闭"

    /// 前两次从手边收走：告诉你东西去哪了、怎么拿回来 / 关掉（卡片上的「–」「✕」看得见，胶囊架上的点、划看不出来）
    private func shelveHint(display: CGDirectDisplayID?) {
        guard let k = Self.shelveHintKey else { return }
        let n = UserDefaults.standard.integer(forKey: k)
        guard n < 2 else { return }
        UserDefaults.standard.set(n + 1, forKey: k)
        notice(Self.shelveHintText, display: display, duration: 5)
    }

    // MARK: 屏幕

    static func screen(display: CGDirectDisplayID?) -> NSScreen {
        if let d = display, let s = NSScreen.screens.first(where: { $0.tapkiteDisplayID == d }) { return s }
        return NSScreen.main ?? NSScreen.screens[0]
    }

    static func screen(for r: CGRect) -> NSScreen {
        if r.width <= 1 || r.height <= 1, let s = ScreenGeometry.screen(containing: r.origin) { return s }
        return ScreenGeometry.screen(for: r) ?? NSScreen.main ?? NSScreen.screens[0]
    }
}

// MARK: - 状态环（胶囊 / 圆点 / 面板里的图标）：彩虹在转 = 在跑；琥珀一呼一吸 = 等你；虚线 = 很久没碰

final class AgentStatusRing: AgentShellFlipped {
    enum Ring: Equatable { case none, run, amber }
    var ring: Ring = .none { didSet { if ring != oldValue { update() } } }
    var dashed = false { didSet { if dashed != oldValue { update() } } }
    /// 圆角（nil = 高度的一半）
    var radius: CGFloat?
    private let host = CALayer()
    private let mask = CAShapeLayer()
    private let colors = CAGradientLayer()
    private let amber = CAShapeLayer()
    private let dash = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        host.mask = mask
        mask.fillColor = nil
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = 1.5
        colors.type = .conic
        colors.startPoint = CGPoint(x: 0.5, y: 0.5)
        colors.endPoint = CGPoint(x: 0.5, y: 0)
        colors.colors = (SS.rainbow + [SS.rainbow[0]]).map(\.cgColor)
        host.addSublayer(colors)
        amber.fillColor = nil
        amber.strokeColor = SS.amber.cgColor
        // 只画描边，不带外面那圈光晕：光晕画在块外面，后面是浅色窗口时不发光、是一圈发灰的脏边；
        // 几个一起等你时各闪各的，那圈灰还像在它们之间挪来挪去
        amber.lineWidth = 2
        dash.fillColor = nil
        dash.strokeColor = NSColor(white: 1, alpha: 0.42).cgColor
        dash.lineWidth = 1
        dash.lineDashPattern = [3, 3]
        for l in [host, amber, dash] { l.opacity = 0; layer?.addSublayer(l) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 琥珀在一呼一吸（减弱动态效果时常亮，测试用）
    var amberBreathing: Bool { amber.animation(forKey: "breathe") != nil }
    var rainbowSpinning: Bool { colors.animation(forKey: "spin") != nil }
    var amberShown: Bool { amber.opacity > 0.5 }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds.insetBy(dx: 0.75, dy: 0.75)
        let r = max(0, min(radius ?? b.height / 2, b.width / 2, b.height / 2))
        let path = CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil)
        for l in [host, mask, amber, dash] as [CALayer] { l.frame = bounds }
        mask.path = path
        amber.path = path
        dash.path = path
        let big = max(bounds.width, bounds.height) * 1.5
        colors.bounds = CGRect(x: 0, y: 0, width: big, height: big)
        colors.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    /// 换了「减弱动态效果」也走这里
    func update() {
        let rm = SS.reduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(rm ? 0 : AIMotion.switchNormal)
        host.opacity = ring == .run ? 1 : 0
        amber.opacity = ring == .amber ? 1 : 0
        dash.opacity = dashed ? 1 : 0
        dash.strokeColor = (ring == .amber ? SS.amber.withAlphaComponent(0.8) : NSColor(white: 1, alpha: 0.42)).cgColor
        CATransaction.commit()
        // 流光 3.2 秒一圈；减弱动态效果时停住（静止的彩虹描边）
        if ring == .run && !rm {
            if colors.animation(forKey: "spin") == nil {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0
                a.toValue = -Double.pi * 2
                a.duration = AIMotion.shimmerPeriod
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                colors.add(a, forKey: "spin")
            }
        } else {
            colors.removeAnimation(forKey: "spin")
        }
        // 琥珀 1.5 秒一呼一吸；减弱动态效果时常亮
        if ring == .amber && !rm {
            if amber.animation(forKey: "breathe") == nil {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.3
                a.toValue = 1
                a.duration = AIMotion.amberBreath / 2     // 来回各一半：一呼一吸 1.5 秒
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.isRemovedOnCompletion = false
                // 几个琥珀的一起呼吸：都对到同一个节拍上（不然先后亮起来的各闪各的，一个亮一个暗）
                let now = amber.convertTime(CACurrentMediaTime(), from: nil)
                a.beginTime = now - now.truncatingRemainder(dividingBy: AIMotion.amberBreath)
                amber.add(a, forKey: "breathe")
            }
        } else {
            amber.removeAnimation(forKey: "breathe")
        }
    }
}

// MARK: - 胶囊 / 圆点 / 「+N」

final class AgentShelfItem: AIGlassBlock {
    enum Kind: Equatable { case capsule, dot, more }
    private(set) var kind: Kind
    weak var conv: AgentCardShell?
    weak var shelf: AgentShelf?
    private let icon = NSImageView()
    private let titleText = AgentShellText()
    private let lineText = AgentShellText()
    private let indText = AgentShellText()
    private let plusText = AgentShellText()
    private let badge = AgentShellFlipped()
    private let badgeText = AgentShellText()
    private let check = AgentShellFlipped()
    let ring = AgentStatusRing()
    private(set) var topic = ""
    private(set) var status = AgentShelfStatus(line: "", ind: "")
    private(set) var count = 0
    private(set) var isStale = false
    private(set) var showsMain = false
    private(set) var showsCheck = false
    private var iconKey: String?
    /// 指针停在圆点上：临时展开成带字的胶囊（宽度由胶囊架逐帧排，这里管字、绿勾的淡入淡出）
    private(set) var peeking = false
    /// 现在露着字（带字的胶囊，或指针停着展开的圆点）
    var showsText: Bool { kind == .capsule || peeking }
    /// 指针进出 / 挪动（胶囊架接着：意图延时后再展开 / 收起）
    var onHover: (() -> Void)?
    /// 拖起来了：原位只留一个淡影
    var lifted = false { didSet { updateAlpha() } }
    /// 往右划了多远（跟着手指走、越来越淡）
    var swipeOffset: CGFloat = 0 {
        didSet {
            layer?.setAffineTransform(CGAffineTransform(translationX: swipeOffset, y: 0))
            updateAlpha()
        }
    }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: kind == .capsule ? SM.capsule : SM.dot, height: SM.height))
        radius = 22
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = kind == .capsule ? CGSize(width: 20, height: 12) : CGSize(width: 11, height: 11)
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 7
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(icon)
        for t in [titleText, lineText, indText, plusText] { contentView.addSubview(t) }
        check.wantsLayer = true
        check.layer?.backgroundColor = SS.green.cgColor
        check.layer?.cornerRadius = 7
        let ck = AgentShellImage(symbol: "checkmark", size: 7.5, weight: .heavy, color: SS.ink)
        ck.frame = NSRect(x: 0, y: 0, width: 14, height: 14)
        check.addSubview(ck)
        check.isHidden = true
        addSubview(ring)
        addSubview(check)
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.white.cgColor
        badge.layer?.cornerRadius = 7
        badge.layer?.shadowColor = NSColor.black.cgColor
        badge.layer?.shadowOpacity = 0.35
        badge.layer?.shadowRadius = 3
        badge.layer?.shadowOffset = CGSize(width: 0, height: -2)
        badgeText.text = SS.text("主", .systemFont(ofSize: 9, weight: .bold), SS.ink)
        badge.addSubview(badgeText)
        badge.isHidden = true
        addSubview(badge)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // 指针停上去展开：胶囊架的窗口是不激活的面板、应用常驻后台，要 activeAlways 才收得到
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        applyKind(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) && alphaValue > 0.05 ? self : nil
    }

    /// 屏幕上的位置（CG）
    var screenRectCG: CGRect {
        guard let w = window else { return .zero }
        return ScreenGeometry.toCG(w.convertToScreen(convert(bounds, to: nil)))
    }

    func setKind(_ k: Kind) {
        guard k != kind else { return }
        kind = k
        if kind != .dot { peeking = false }
        applyKind(animated: true)
    }

    /// 指针停着展开 / 收起（只有圆点会展开；宽度胶囊架排）
    func setPeek(_ on: Bool, animated: Bool) {
        let on = on && kind == .dot
        guard on != peeking else { return }
        peeking = on
        applyKind(animated: animated, peek: true)
        updateAlpha()
    }

    /// peek：指针停着展开 / 收起 —— 展开时字跟着变宽淡入（260ms），收起时先很快淡掉（200ms ease-out，宽度还在收）；
    /// 减弱动态效果时都是 150ms。换形状（胶囊 ↔ 圆点）照旧 200ms，减弱动态效果时直接换
    private func applyKind(animated: Bool, peek: Bool = false) {
        let txt = showsText
        feather = txt ? CGSize(width: 20, height: 12) : CGSize(width: 11, height: 11)
        let dur: CFTimeInterval = !animated ? 0
            : SS.reduceMotion ? (peek ? AIMotion.reducedFade : 0)
            : peek ? (txt ? AIMotion.switchNormal : AIMotion.collapse) : AIMotion.switchFast
        fade([titleText, lineText, indText], to: txt ? 1 : 0, duration: dur)
        plusText.isHidden = kind != .more
        icon.isHidden = kind == .more
        updateCheck(duration: dur)
        needsLayout = true
    }

    private func fade(_ views: [NSView], to a: CGFloat, duration: CFTimeInterval) {
        guard duration > 0, window != nil else { views.forEach { $0.alphaValue = a }; return }
        views.forEach { _ = AIMotion.layer($0) }      // 图层还没建时动画会悄悄没了
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = AIMotion.easeOut
            for v in views { v.animator().alphaValue = a }
        }
    }

    /// 按对话的状态换字 / 环 / 记号（没变就不动）
    func update(conv c: AgentCardShell, status s: AgentShelfStatus, amber: Bool, force: Bool = false) {
        let key = c.bundleID ?? ""
        if key != iconKey {
            iconKey = key
            if let b = c.bundleID, let img = SS.appIcon(b) {
                icon.image = img
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.contentTintColor = nil
                icon.layer?.backgroundColor = nil
            } else {
                icon.image = SS.symbol("sparkles", 13, .semibold)
                icon.imageScaling = .scaleNone
                icon.contentTintColor = .controlAccentColor
                icon.layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
            }
            needsLayout = true
        }
        let t = c.topic
        if t != topic || force {
            topic = t
            titleText.text = SS.text(t.isEmpty ? "对话" : t, SS.font(13, .medium), SS.t1)
            setAccessibilityLabel(t.isEmpty ? "对话" : t)
            needsLayout = true
        }
        if s != status || force {
            let changedLine = s.line != status.line && !status.line.isEmpty
            status = s
            lineText.text = SS.text(s.line, SS.font(11.5), SS.t2)
            let tone: NSColor = s.tone == .amber ? SS.amber : s.tone == .green ? SS.green : s.tone == .blue ? SS.rgb(0x6cc4ff) : SS.t2
            indText.text = SS.text(s.ind, .monospacedDigitSystemFont(ofSize: 11, weight: .medium), tone)
            setAccessibilityValue(s.line)
            toolTip = (t.isEmpty ? "对话" : t) + " · " + s.line
            if changedLine && showsText && !SS.reduceMotion {
                // 这一步换了：新的字从下面滚上来
                lineText.wantsLayer = true
                let tr = CATransition()
                tr.type = .push
                tr.subtype = .fromTop       // 翻转的图层：从下面上来
                tr.duration = AIMotion.switchNormal
                tr.timingFunction = AIMotion.easeOut
                AIMotion.layer(lineText)?.add(tr, forKey: "tick")
            }
            needsLayout = true
        }
        let r: AgentStatusRing.Ring = amber ? .amber : (c.isWorking ? .run : .none)
        ring.ring = r
        if force { ring.update() }
        ring.dashed = c.stale
        if c.stale != isStale { isStale = c.stale; updateAlpha() }
        if c.isMain != showsMain { showsMain = c.isMain; badge.isHidden = !showsMain; needsLayout = true }
        let ck = r == .none && s.tone == .green
        if ck != showsCheck { showsCheck = ck; updateCheck() }
    }

    /// 「+N」：还有几个、里面有没有琥珀的
    func setMore(_ n: Int, amber: Bool) {
        if n != count {
            count = n
            setAccessibilityLabel("还有 \(n) 个对话")
            toolTip = "还有 \(n) 个，点开任务面板"
            needsLayout = true
        }
        plusText.text = SS.text("+\(n)", SS.font(12.5, .semibold), amber ? SS.amber : SS.t1)
        ring.ring = amber ? .amber : .none
    }

    /// 右下角绿勾：圆点才有；指针停着展开时淡掉（右边是「✓」那行字）
    private func updateCheck(duration: CFTimeInterval = 0) {
        check.isHidden = !(showsCheck && kind == .dot)
        fade([check], to: peeking ? 0 : 1, duration: check.isHidden ? 0 : duration)
    }
    /// 绿勾露着（测试用）
    var checkShown: Bool { !check.isHidden && check.alphaValue > 0.5 }
    /// 字露着（测试用：主题那行的不透明度）
    var textAlpha: CGFloat { titleText.alphaValue }

    private func updateAlpha() {
        // 变淡的：指针停上去时亮一点（稿里 .cap.stale:hover）
        var a: CGFloat = lifted ? 0.25 : isStale ? (peeking ? 0.9 : 0.5) : 1
        if swipeOffset > 0 { a = min(a, max(0.15, 1 - swipeOffset / 140)) }
        alphaValue = a
    }

    override func layoutContent() {
        let b = contentView.bounds
        let h = b.height
        // 圆点（44 宽）居中正好也是 10：展开 / 收起的半路图标贴着左边跟着走，不跳
        icon.frame = NSRect(x: min(10, floor((b.width - 24) / 2)), y: floor((h - 24) / 2), width: 24, height: 24)
        // macOS 应用图标四周有透明边：画大一点
        if icon.imageScaling == .scaleProportionallyUpOrDown { icon.frame = icon.frame.insetBy(dx: -2.5, dy: -2.5) }
        let ps = plusText.naturalSize
        plusText.frame = NSRect(x: floor((b.width - ps.width) / 2), y: floor((h - ps.height) / 2), width: ps.width, height: ps.height)
        // 胶囊：图标 · 主题 / 这一步 · 记号（圆点、展开收起的半路照样排在胶囊的宽度里，跟着左边走、被圆角裁掉：
        // 往左展开时字像从右边抽出来，不会半路换行 / 换省略号）
        let W = SM.capsule
        let isz = indText.naturalSize
        let ix = W - 14 - isz.width
        indText.frame = NSRect(x: ix, y: floor((h - isz.height) / 2), width: isz.width, height: isz.height)
        let lx: CGFloat = 44
        let lw = max(0, (isz.width > 0 ? ix - 10 : W - 14) - lx)
        let ts = titleText.size(lw), ls = lineText.size(lw)
        let total = ts.height + ls.height
        let y0 = floor((h - total) / 2)
        titleText.frame = NSRect(x: lx, y: y0, width: ts.width, height: ts.height)
        lineText.frame = NSRect(x: lx, y: y0 + ts.height, width: ls.width, height: ls.height)
    }

    override func layout() {
        super.layout()
        ring.frame = bounds
        ring.radius = 22
        check.frame = NSRect(x: bounds.width - 13, y: bounds.height - 13, width: 14, height: 14)
        let bs = badgeText.naturalSize
        badge.frame = NSRect(x: -4, y: -6, width: bs.width + 8, height: 14)
        badgeText.frame = NSRect(x: 4, y: floor((14 - bs.height) / 2), width: bs.width, height: bs.height)
    }

    // MARK: 按、拖、划（鼠标；全屏层转来的触摸走 AgentShelf.touchDrag*）

    private func cg(_ e: NSEvent) -> CGPoint {
        guard let w = window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: e.locationInWindow))
    }
    override func mouseDown(with event: NSEvent) { shelf?.pressBegan(self, at: cg(event), touch: false) }
    override func mouseDragged(with event: NSEvent) { shelf?.pressMoved(to: cg(event)) }
    override func mouseUp(with event: NSEvent) { shelf?.pressEnded(at: cg(event)) }
    override func accessibilityPerformPress() -> Bool { shelf?.tap(self); return shelf != nil }
    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseExited(with event: NSEvent) { onHover?() }
    override func mouseMoved(with event: NSEvent) { onHover?() }

    // MARK: 动效

    /// 落地 / 被点到：弹一下
    func land() {
        guard let l = layer, !SS.reduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 1.14
        a.toValue = 1
        a.stiffness = 260
        a.damping = 16
        a.duration = a.settlingDuration
        l.add(a, forKey: "land")
    }

    /// 在圆点上闪一下（另一张开着时这张要你看）
    func pop() {
        guard let l = layer, !SS.reduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 1.25
        a.toValue = 1
        a.stiffness = 300
        a.damping = 12
        a.duration = a.settlingDuration
        l.add(a, forKey: "pop")
    }

    /// 划走：往右滑出去、淡掉
    func swipeAway(_ done: @escaping () -> Void) {
        guard !SS.reduceMotion, let l = layer else { alphaValue = 0; done(); return }
        let t = CABasicAnimation(keyPath: "transform.translation.x")
        t.fromValue = swipeOffset
        t.toValue = 220
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = alphaValue
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [t, o]
        g.duration = 0.24
        g.timingFunction = AIMotion.easeIn
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        l.add(g, forKey: "swipe")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            self?.alphaValue = 0
            self?.layer?.removeAnimation(forKey: "swipe")
            done()
        }
    }
}

// MARK: - 一块屏幕的胶囊架（一个透明窗口，横跨屏幕顶上；胶囊 / 圆点从右往左排）

final class AgentShelfStrip {
    struct Entry {
        var kind: AgentShelfItem.Kind
        var conv: AgentCardShell?
        var count = 0
        var amber = false
    }

    let display: CGDirectDisplayID
    let window = AnswerWindow(clear: true)
    weak var shelf: AgentShelf? { didSet { more.shelf = shelf } }
    private let root = AgentShellFlipped()
    private var items: [ObjectIdentifier: AgentShelfItem] = [:]
    private let more = AgentShelfItem(kind: .more)
    private var moreConvs: [AgentCardShell] = []
    private var hidden: Set<ObjectIdentifier> = []
    /// 每个藏着的是什么时候开始藏的（兜底用，见 healHidden）
    private var hiddenSince: [ObjectIdentifier: CFTimeInterval] = [:]

    /// 兜底：藏着等飞行落地的胶囊 / 圆点，正常不到 1 秒就露出来。过了 3 秒还藏着（落地的回调没来、半路换了屏幕、
    /// 被别的动画打断…）就直接露出来 —— 不然它一直是透明的，右上角看着是空的，对话像丢了一样。记一行日志好查是哪条路漏的
    func healHidden() {
        guard !hidden.isEmpty else { return }
        let now = CACurrentMediaTime()
        for k in hidden {
            guard let since = hiddenSince[k] else { hiddenSince[k] = now; continue }
            guard now - since > 3, let it = items[k] else { continue }
            Log.info("AI 卡片：右上角「\(it.conv?.topic.prefix(20) ?? "")」藏了 \(String(format: "%.1f", now - since)) 秒还没露出来（动画中=\(it.conv?.animBusy ?? false)，透明度 \(it.alphaValue)）→ 直接露出来")
            it.conv?.animBusy = false
            show(it, fade: true)
        }
        hiddenSince = hiddenSince.filter { hidden.contains($0.key) }
    }
    private(set) var orderKeys: [ObjectIdentifier] = []
    /// 这条上收着的全部（含收进「+N」的），排好的顺序：变了就重排
    var sortedKeys: [ObjectIdentifier] = []
    private(set) var entries: [Entry] = []
    private(set) var lastRight: CGFloat = 0
    /// 窗口排到哪（CG；锁屏时窗口服务器不挪窗口，按这个算）
    private(set) var frameCG: CGRect = .zero

    init(display: CGDirectDisplayID) {
        self.display = display
        root.wantsLayer = true
        window.contentView = root
        // 这条窗口和屏幕一样宽、贴着菜单栏下沿，只有胶囊 / 圆点点得中：别处是各窗口的标题栏，指针长按照常认成下面那个窗口
        window.contentHit = { [weak self] p in self?.item(at: p) != nil }
        // 三指滑动有手指落在胶囊上时，并入全屏层那组触摸一起识别（见 TouchHub）
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    /// 排着的胶囊 / 圆点（不含「+N」）
    var liveItems: [AgentShelfItem] { entries.compactMap { e in e.conv.flatMap { items[ObjectIdentifier($0)] } } }
    /// 看得见的所有块（测试用：从右往左）
    var shownItems: [AgentShelfItem] { entries.compactMap { e in e.kind == .more ? more : e.conv.flatMap { items[ObjectIdentifier($0)] } } }
    var moreItem: AgentShelfItem? { entries.contains { $0.kind == .more } ? more : nil }

    func contains(_ it: AgentShelfItem) -> Bool { it === more || items.values.contains { $0 === it } }

    func item(for c: AgentCardShell) -> AgentShelfItem? {
        let k = ObjectIdentifier(c)
        guard entries.contains(where: { $0.conv.map(ObjectIdentifier.init) == k }) else { return nil }
        return items[k]
    }

    /// 某块排到的位置（CG；动画还在走时按终点算）
    func rectCG(of it: AgentShelfItem) -> CGRect {
        guard let w = it.targetFrame else { return it.screenRectCG }
        return CGRect(x: frameCG.minX + w.minX, y: frameCG.minY + w.minY, width: w.width, height: w.height)
    }

    func item(at p: CGPoint) -> AgentShelfItem? {
        guard window.isVisible, frameCG.contains(p) else { return nil }
        for it in shownItems where it.alphaValue > 0.1 && !it.isHidden {
            if rectCG(of: it).contains(p) { return it }
        }
        return nil
    }

    /// 排一遍：right = 最右边那块的右边（CG）；hiding 里的先不露出来（等飞过来的胶囊落地）
    func apply(_ list: [Entry], right: CGFloat, vis: CGRect, hiding: Set<ObjectIdentifier>, animated: Bool) {
        let anim = animated && !AgentShellStyle.reduceMotion && window.isVisible
        entries = list
        lastRight = right
        orderKeys = list.compactMap { $0.kind == .more ? nil : $0.conv.map(ObjectIdentifier.init) }
        // 只记有自己位置的（挤进「+N」的不记，不然以后排出来会一直藏着）
        hidden.formUnion(hiding.intersection(orderKeys))
        hidden.formIntersection(orderKeys)
        let nowH = CACurrentMediaTime()
        for k in hidden where hiddenSince[k] == nil { hiddenSince[k] = nowH }
        hiddenSince = hiddenSince.filter { hidden.contains($0.key) }
        if list.isEmpty {
            for (_, it) in items { it.removeFromSuperview() }
            items.removeAll()
            more.removeFromSuperview()
            stopMoves()
            clearHover()
            window.orderOut(nil)
            return
        }
        // 指针停着展开的那个不再是能展开的圆点了（成了胶囊 / 展开了 / 关了 / 等着落地）：不算了
        if let k = peekKey, hidden.contains(k) || !list.contains(where: { $0.kind == .dot && $0.conv.map(ObjectIdentifier.init) == k }) {
            peekKey = nil
            cancelIntent()
        }
        let m = SM.margin
        frameCG = CGRect(x: vis.minX - m.left, y: vis.minY + SM.top - m.top, width: vis.width + m.left + m.right, height: SM.height + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        var x = right - frameCG.minX
        var keep: Set<ObjectIdentifier> = []
        for e in list {
            let w = width(of: e)
            x -= w
            let f = NSRect(x: x, y: m.top, width: w, height: SM.height)
            x -= SM.gap
            let it: AgentShelfItem
            var fresh = false
            if e.kind == .more {
                it = more
                it.setMore(e.count, amber: e.amber)
                moreConvs = []
            } else if let c = e.conv {
                let k = ObjectIdentifier(c)
                keep.insert(k)
                if let old = items[k] { it = old } else {
                    it = AgentShelfItem(kind: e.kind)
                    it.shelf = shelf
                    it.onHover = { [weak self] in self?.hoverChanged(fromEvent: true) }
                    items[k] = it
                    fresh = true
                }
                it.conv = c
                it.setKind(e.kind)
                it.setPeek(k == peekKey, animated: anim)
            } else { continue }
            if it.superview !== root { root.addSubview(it); fresh = true }
            it.targetFrame = f
            let hide = e.conv.map { hidden.contains(ObjectIdentifier($0)) } ?? false
            if fresh || !anim {
                place(it, at: f)
                if hide { it.alphaValue = 0 }
                else if fresh && anim { it.appearPop() }
            } else {
                move(it, to: f, duration: AIMotion.morph, curve: AIMotion.soft)
            }
            if hide { it.alphaValue = 0 }
        }
        if !list.contains(where: { $0.kind == .more }), more.superview != nil { fadeOut(more) }
        for (k, it) in items where !keep.contains(k) {
            items[k] = nil
            hidden.remove(k)
            fadeOut(it)
        }
        if !window.isVisible { window.orderFrontRegardless() }
        SpaceGuard.ensureVisible(window, "右上角的胶囊架")
        window.refreshShadow(settle: anim ? 0.5 : 0)
    }

    /// 等飞过来的胶囊落地：露出来
    func show(_ it: AgentShelfItem, fade: Bool) {
        if let c = it.conv { hidden.remove(ObjectIdentifier(c)) }
        it.lifted = false
        it.swipeOffset = 0
        let target: CGFloat = it.conv?.stale == true ? 0.5 : 1
        if fade {
            // 减弱动态效果时也是 150ms 淡入
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.reducedFade
                it.animator().alphaValue = target
            }
        } else {
            it.alphaValue = target
        }
        window.refreshShadow(settle: 0.3)
    }

    /// 「+N」里有没有琥珀的（每次刷新看一眼）
    func refreshMore(_ anyAmber: ([AgentCardShell]) -> Bool) {
        guard let e = entries.first(where: { $0.kind == .more }) else { return }
        let hiddenConvs = (shelf?.shelved ?? []).filter { c in c.shelfDisplay == display && !orderKeys.contains(ObjectIdentifier(c)) }
        more.setMore(e.count, amber: anyAmber(hiddenConvs))
    }

    // MARK: 挪动：逐帧排（宽度、位置一起变；块里的圆角、描边、字每帧跟着重排，不会先跳到终点再裁）

    private struct Move {
        let item: AgentShelfItem
        let from: NSRect
        let to: NSRect
        let start: CFTimeInterval
        let duration: CFTimeInterval
        let curve: AgentShelfCurve
    }
    private var moves: [ObjectIdentifier: Move] = [:]
    private var moveTimer: Timer?
    /// 还有块在挪（测试用）
    var isMoving: Bool { !moves.isEmpty }

    /// 从现在画着的位置挪到 f（半路换了终点就从半路接着挪，不跳）
    private func move(_ it: AgentShelfItem, to f: NSRect, duration: CFTimeInterval, curve: CAMediaTimingFunction) {
        let k = ObjectIdentifier(it)
        if let m = moves[k], m.to == f { return }
        guard moves[k] != nil || it.frame != f else { return }
        moves[k] = Move(item: it, from: it.frame, to: f, start: CACurrentMediaTime(), duration: max(0.016, duration), curve: AgentShelfCurve(curve))
        guard moveTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.stepMoves() }
        RunLoop.main.add(t, forMode: .common)
        moveTimer = t
    }

    /// 直接放到 f（不动画；正在挪的停下）
    private func place(_ it: AgentShelfItem, at f: NSRect) {
        moves[ObjectIdentifier(it)] = nil
        if it.frame != f { it.frame = f }
    }

    private func stepMoves() {
        let now = CACurrentMediaTime()
        for (k, m) in moves {
            let p = (now - m.start) / m.duration
            guard p < 1 else {
                m.item.frame = m.to
                moves[k] = nil
                continue
            }
            let e = CGFloat(m.curve.value(p))
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
            m.item.frame = NSRect(x: mix(m.from.minX, m.to.minX), y: mix(m.from.minY, m.to.minY),
                                  width: max(0, mix(m.from.width, m.to.width)), height: max(0, mix(m.from.height, m.to.height)))
        }
        // 窗口服务器按内容算阴影：形状变了要重算
        window.refreshShadow()
        if moves.isEmpty { stopMoves() }
    }

    private func stopMoves() {
        for m in moves.values { m.item.frame = m.to }
        moves.removeAll()
        moveTimer?.invalidate()
        moveTimer = nil
    }

    // MARK: 指针停在圆点上：展开成带字的胶囊

    /// 指针停着展开的那个对话
    private(set) var peekKey: ObjectIdentifier?
    /// 在等意图延时的那一下（want = nil：等着收回）
    private var intent: (want: ObjectIdentifier?, timer: Timer)?
    /// 展开着（或在等）的时候每 0.1 秒看一眼指针：出了窗口没收到「离开」、指针被触摸藏起来、块被挪走了都能收回
    private var hoverPoll: Timer?
    private var lastPointer: CGPoint?

    /// 指针停着展开的那块（测试用）
    var peekedItem: AgentShelfItem? { peekKey.flatMap { items[$0] } }

    /// 一块占多宽：带字的胶囊、指针停着展开的圆点 248，其余 44
    private func width(of e: Entry) -> CGFloat {
        if e.kind == .capsule { return SM.capsule }
        if e.kind == .dot, let c = e.conv, ObjectIdentifier(c) == peekKey { return SM.capsule }
        return SM.dot
    }

    /// 指针下面能展开的圆点（按现在画着的位置，不按终点：你看到的是哪块就是哪块）
    private func peekable(at p: CGPoint?) -> ObjectIdentifier? {
        guard let p, window.isVisible, frameCG.contains(p) else { return nil }
        for e in entries where e.kind == .dot {
            guard let c = e.conv, !c.isClosing, c.dock == .shelf else { continue }
            let k = ObjectIdentifier(c)
            guard !hidden.contains(k), let it = items[k], it.superview === root, !it.isHidden, it.alphaValue > 0.1, !it.lifted, it.swipeOffset == 0 else { continue }
            let f = it.frame
            if CGRect(x: frameCG.minX + f.minX, y: frameCG.minY + f.minY, width: f.width, height: f.height).contains(p) { return k }
        }
        return nil
    }

    /// 指针进出 / 挪动（块上的跟踪区转来，fromEvent）或定时看一眼：过了意图延时还停在同一个上才换。
    /// 指针没动（圆点自己挪到了指针下面）不展开新的，只收
    func hoverChanged(fromEvent: Bool) {
        guard let shelf, shelf.enabled else { clearHover(); return }
        if shelf.isPressing { cancelIntent(); return }
        let p = AgentShelf.pointer()
        let moved = fromEvent && p != lastPointer
        if fromEvent { lastPointer = p }
        var want = peekable(at: p)
        if !moved, want != peekKey, !(intent.map { $0.want == want } ?? false) { want = nil }
        if want == peekKey { cancelIntent(); return }
        if let i = intent, i.want == want { return }
        cancelIntent()
        let t = Timer(timeInterval: want == nil ? shelf.timing.hoverLeave : shelf.timing.hoverIntent, repeats: false) { [weak self] _ in self?.commitHover() }
        RunLoop.main.add(t, forMode: .common)
        intent = (want, t)
        ensureHoverPoll()
    }

    private func commitHover() {
        guard let i = intent else { return }
        intent = nil
        guard let shelf, shelf.enabled, !shelf.isPressing else { return }
        let now = peekable(at: AgentShelf.pointer())
        if i.want == nil, now != nil, now == peekKey { return }        // 又回到展开着的那个上了
        if let w = i.want, now != w { hoverChanged(fromEvent: false); return }     // 等的这一会儿挪走了
        setPeek(i.want)
    }

    private func cancelIntent() {
        intent?.timer.invalidate()
        intent = nil
    }

    private func clearHover() {
        cancelIntent()
        peekKey = nil
        hoverPoll?.invalidate()
        hoverPoll = nil
    }

    private func ensureHoverPoll() {
        guard hoverPoll == nil, peekKey != nil || intent != nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.peekKey != nil || self.intent != nil else {
                self.hoverPoll?.invalidate()
                self.hoverPoll = nil
                return
            }
            self.hoverChanged(fromEvent: false)
        }
        RunLoop.main.add(t, forMode: .common)
        hoverPoll = t
    }

    /// 换展开的那个（nil = 都收回）：展开的往左长、右边不动，左边的跟着让；同一条曲线、同一个时长一起挪
    /// （从一个换到另一个时新展开的那个左边不动、正好盖住指针）。减弱动态效果：位置直接到、字 150ms 淡入淡出
    private func setPeek(_ k: ObjectIdentifier?) {
        guard k != peekKey else { return }
        peekKey = k
        let rm = AgentShellStyle.reduceMotion
        let anim = window.isVisible
        let dur = k != nil ? AIMotion.switchSlow : AIMotion.switchNormal
        var x = lastRight - frameCG.minX
        for e in entries {
            let w = width(of: e)
            x -= w
            let f = NSRect(x: x, y: SM.margin.top, width: w, height: SM.height)
            x -= SM.gap
            guard let it = e.kind == .more ? more : e.conv.flatMap({ items[ObjectIdentifier($0)] }) else { continue }
            let peek = e.conv.map { ObjectIdentifier($0) == k } ?? false
            let changed = peek != it.peeking
            it.setPeek(peek, animated: anim)
            it.targetFrame = f
            if rm || !anim {
                let jumped = it.frame.origin != f.origin
                place(it, at: f)
                // 减弱动态效果：挪了位置的旁边几块 150ms 淡入（不滑）
                if rm && anim && jumped && !changed, let l = AIMotion.layer(it) {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = it.alphaValue * 0.35
                    a.toValue = it.alphaValue
                    a.duration = AIMotion.reducedFade
                    l.add(a, forKey: "peekFade")
                }
            } else {
                move(it, to: f, duration: dur, curve: AIMotion.easeOut)
            }
        }
        window.refreshShadow(settle: rm ? 0.05 : dur + 0.05)
        ensureHoverPoll()
    }

    private func fadeOut(_ it: AgentShelfItem) {
        guard !AgentShellStyle.reduceMotion, window.isVisible, it.alphaValue > 0.01 else { it.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AIMotion.switchNormal
            ctx.timingFunction = AIMotion.easeIn
            it.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak it] in
            guard let self, let it else { return }
            // 半路又排回来了就不拿掉
            if it === self.more ? !self.entries.contains(where: { $0.kind == .more }) : !self.items.values.contains(where: { $0 === it }) {
                it.removeFromSuperview()
            }
        })
    }
}

/// 三次贝塞尔缓动（和 CAMediaTimingFunction 同一条曲线；胶囊架逐帧排位置时自己算，过冲的弹簧曲线也照算）
fileprivate struct AgentShelfCurve {
    private let ax, bx, cx, ay, by, cy: Double

    init(_ f: CAMediaTimingFunction) {
        var p1: [Float] = [0, 0], p2: [Float] = [0, 0]
        f.getControlPoint(at: 1, values: &p1)
        f.getControlPoint(at: 2, values: &p2)
        cx = 3 * Double(p1[0]); bx = 3 * (Double(p2[0]) - Double(p1[0])) - cx; ax = 1 - cx - bx
        cy = 3 * Double(p1[1]); by = 3 * (Double(p2[1]) - Double(p1[1])) - cy; ay = 1 - cy - by
    }

    private func x(_ s: Double) -> Double { ((ax * s + bx) * s + cx) * s }

    /// 时间进度 t（0…1）→ 走了多少（弹簧曲线会略超过 1）
    func value(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        // 先牛顿法解 x(s) = t，不收敛再二分
        var s = t
        var ok = false
        for _ in 0..<8 {
            let e = x(s) - t
            if abs(e) < 1e-6 { ok = true; break }
            let d = (3 * ax * s + 2 * bx) * s + cx
            if abs(d) < 1e-6 { break }
            s -= e / d
        }
        if !ok || s < 0 || s > 1 {
            var lo = 0.0, hi = 1.0
            s = t
            for _ in 0..<32 {
                let v = x(s)
                if abs(v - t) < 1e-6 { break }
                if v < t { lo = s } else { hi = s }
                s = (lo + hi) / 2
            }
        }
        return ((ay * s + by) * s + cy) * s
    }
}

private var targetFrameKey = 0
extension AgentShelfItem {
    /// 排到的位置（窗口里；动画还在走时 frame 是中间值）
    var targetFrame: NSRect? {
        get { objc_getAssociatedObject(self, &targetFrameKey) as? NSRect }
        set { objc_setAssociatedObject(self, &targetFrameKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 新出现：从小放大、淡入
    func appearPop() {
        guard let l = layer else { return }
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = 1
        let s = CASpringAnimation(keyPath: "transform.scale")
        s.fromValue = 0.6
        s.toValue = 1
        s.stiffness = 260
        s.damping = 18
        let g = CAAnimationGroup()
        g.animations = [o, s]
        g.duration = AIMotion.appear
        l.add(g, forKey: "appear")
    }
}

// MARK: - 「下一个等你的」（展开着的完整卡上，输入胶囊上面，不跟着滚）

final class AgentNextWaitingBlock: AIGlassBlock {
    static let height: CGFloat = 42
    var onTap: (() -> Void)?
    private let tap = AgentShellTap(label: "下一个等你的")
    private var icons: [AgentShellImage] = []
    private let text = AgentShellText()
    private let dot = CALayer()
    private let chev = AgentShellImage(symbol: "chevron.right", size: 11, weight: .semibold, color: AgentShellStyle.t3)
    private(set) var model: AgentNextWaiting?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        tap.onPress = { [weak self] in self?.onTap?() }
        tap.layer?.cornerRadius = 22
        contentView.addSubview(tap)
        tap.addSubview(text)
        tap.addSubview(chev)
        dot.backgroundColor = SS.amber.cgColor
        dot.cornerRadius = 3.5
        dot.shadowColor = SS.amber.cgColor
        dot.shadowOpacity = 0.9
        dot.shadowRadius = 4
        dot.shadowOffset = .zero
        tap.layer?.addSublayer(dot)
        setAccessibilityElement(false)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: AgentNextWaitingBlock.height)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ m: AgentNextWaiting) {
        guard m != model else { return }
        model = m
        icons.forEach { $0.removeFromSuperview() }
        icons = m.bundleIDs.prefix(3).map { b in
            let v = AgentShellImage()
            v.wantsLayer = true
            v.layer?.cornerRadius = 4
            v.layer?.masksToBounds = true
            if let b, let img = SS.appIcon(b) { v.image = img; v.imageScaling = .scaleProportionallyUpOrDown }
            else { v.image = SS.symbol("sparkles", 9, .semibold); v.contentTintColor = .controlAccentColor; v.imageScaling = .scaleNone }
            tap.addSubview(v)
            return v
        }
        let s = NSMutableAttributedString(attributedString: SS.text("下一个等你的：", SS.font(12.5), SS.t3))
        s.append(SS.text(m.topic, SS.font(12.5, .medium), SS.t1))
        if m.count > 1 { s.append(SS.text(" · 共 \(m.count) 个", SS.font(12.5), SS.t3)) }
        text.text = s
        tap.setAccessibilityLabel("下一个等你的：" + m.topic)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        var x: CGFloat = 12
        for (i, v) in icons.enumerated() {
            v.frame = NSRect(x: x + CGFloat(i) * 11, y: floor((b.height - 18) / 2), width: 18, height: 18)
        }
        if !icons.isEmpty { x += CGFloat(icons.count - 1) * 11 + 18 + 8 }
        let cw: CGFloat = 14
        chev.frame = NSRect(x: b.width - 12 - cw, y: floor((b.height - 14) / 2), width: cw, height: 14)
        let dx = chev.frame.minX - 8 - 7
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: dx, y: floor((b.height - 7) / 2), width: 7, height: 7)
        CATransaction.commit()
        let ts = text.size(max(0, dx - 8 - x))
        text.frame = NSRect(x: x, y: floor((b.height - ts.height) / 2), width: ts.width, height: ts.height)
    }
}

// MARK: - 任务面板

final class AgentTaskPanel {
    struct Row: Equatable {
        enum Kind: Equatable { case active, archived, starred, recent }
        var kind: Kind
        var key: ObjectIdentifier?
        var index: Int
        var title: String
        var sub: String
        var bundleID: String?
        var ring: AgentStatusRing.Ring
        var running: Bool
    }

    let window = AnswerWindow(clear: true)
    let block = AIGlassBlock()
    private let root = AgentShellFlipped()
    private let scroll = NSScrollView()
    private let doc = AgentShellFlipped()
    private(set) var isOpen = false
    private(set) var rows: (active: [Row], archived: [Row], starred: [Row], recent: [Row]) = ([], [], [], [])
    private var views: [NSView] = []
    private var rowViews: [AgentTaskRowView] = []
    private var place: (right: CGFloat, top: CGFloat, maxHeight: CGFloat) = (0, 0, 400)
    /// 窗口排到哪（CG）
    private(set) var frameCG: CGRect = .zero
    var onRow: ((ObjectIdentifier) -> Void)?
    var onStop: ((ObjectIdentifier) -> Void)?
    var onClose: ((ObjectIdentifier) -> Void)?
    var onRestore: ((ObjectIdentifier) -> Void)?
    var onReopen: ((Int) -> Void)?
    var onStarred: ((Int) -> Void)?
    private static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)

    init() {
        root.wantsLayer = true
        window.contentView = root
        window.contentHit = { [weak self] p in self.map { $0.isOpen && $0.blockRectCG.contains(p) } ?? false }
        block.insets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        block.feather = CGSize(width: 28, height: 22)
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .automatic
        scroll.documentView = doc
        block.contentView.addSubview(scroll)
        root.addSubview(block)
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
        block.setAccessibilityElement(true)
        block.setAccessibilityRole(.group)
        block.setAccessibilityLabel("AI 任务")
    }

    var blockRectCG: CGRect {
        guard isOpen else { return .zero }
        return ScreenGeometry.toCG(window.convertToScreen(block.convert(block.bounds, to: nil)))
    }

    func update(active: [Row], archived: [Row], starred: [Row] = [], recent: [Row]) {
        guard active != rows.active || archived != rows.archived || starred != rows.starred || recent != rows.recent else { return }
        // 只是小字变了（用了多久、这一步）：原地换字，不重建（正按着的那一行不会丢）
        func shape(_ r: Row) -> String { "\(r.kind)|\(r.key.map { "\($0.hashValue)" } ?? "-")|\(r.index)|\(r.title)|\(r.running)" }
        let all = active + archived + starred + recent
        let same = (active + archived + starred + recent).map(shape) == (rows.active + rows.archived + rows.starred + rows.recent).map(shape)
            && (active.count, archived.count, starred.count) == (rows.active.count, rows.archived.count, rows.starred.count)
        rows = (active, archived, starred, recent)
        if same && rowViews.count == all.count {
            for (v, r) in zip(rowViews, all) { v.set(r); v.needsLayout = true }
            return
        }
        rebuild()
        if isOpen { relayout() }
    }

    func open(right: CGFloat, top: CGFloat, maxHeight: CGFloat) {
        place = (right, top, maxHeight)
        relayout()
        isOpen = true
        window.alphaValue = 0
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "任务面板")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = SS.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isOpen, self.window.alphaValue < 1 else { return }
            self.window.alphaValue = 1
        }
        if !SS.reduceMotion, let l = block.layer {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.94
            a.toValue = 1
            a.stiffness = 300
            a.damping = 22
            a.duration = a.settlingDuration
            l.add(a, forKey: "pop")
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = SS.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.window.orderOut(nil)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.window.orderOut(nil)
        }
    }

    private func rebuild() {
        views.forEach { $0.removeFromSuperview() }
        views = []
        rowViews = []
        let head = AgentShellText(SS.text("AI 任务", SS.font(14, .semibold), SS.t1))
        let count = AgentShellText(SS.text("\(rows.active.count) 个", SS.font(12), SS.t3))
        let hv = AgentShellFlipped()
        hv.addSubview(head)
        hv.addSubview(count)
        let hs = head.naturalSize, cs = count.naturalSize
        head.frame = NSRect(x: 10, y: 8, width: hs.width, height: hs.height)
        count.frame = NSRect(x: 10 + hs.width + 8, y: 8 + hs.height - cs.height - 1, width: cs.width, height: cs.height)
        hv.frame.size.height = 34
        views.append(hv)
        for r in rows.active { views.append(makeRow(r)) }
        if !rows.archived.isEmpty {
            views.append(section("已归档 · \(rows.archived.count)", right: "点一下放回右上角"))
            for r in rows.archived { views.append(makeRow(r)) }
        }
        if !rows.starred.isEmpty {
            views.append(section("星标 · \(rows.starred.count)", right: "点一下接着聊"))
            for r in rows.starred { views.append(makeRow(r)) }
        }
        if !rows.recent.isEmpty {
            views.append(section("最近", right: nil))
            for r in rows.recent { views.append(makeRow(r)) }
        }
        for v in views { doc.addSubview(v) }
    }

    private func section(_ t: String, right: String?) -> NSView {
        let v = AgentShellFlipped()
        let l = AgentShellText(SS.text(t, SS.font(11.5), SS.t3))
        v.addSubview(l)
        let s = l.naturalSize
        l.frame = NSRect(x: 10, y: 10, width: s.width, height: s.height)
        if let right {
            let r = AgentShellText(SS.text(right, SS.font(11), SS.t3))
            r.alphaValue = 0.8
            v.addSubview(r)
            r.identifier = NSUserInterfaceItemIdentifier("right")
        }
        v.frame.size.height = 28
        return v
    }

    private func makeRow(_ r: Row) -> NSView {
        let label: String
        switch r.kind {
        case .active: label = r.title
        case .archived: label = "放回：" + r.title
        case .starred: label = "接着聊：" + r.title
        case .recent: label = "重新打开：" + r.title
        }
        let row = AgentTaskRowView(label: label)
        row.layer?.cornerRadius = 14
        row.set(r)
        switch r.kind {
        case .active:
            if let k = r.key {
                row.onPress = { [weak self] in self?.onRow?(k) }
                row.trailing.onPress = { [weak self] in r.running ? self?.onStop?(k) : self?.onClose?(k) }
            }
        case .archived:
            if let k = r.key { row.onPress = { [weak self] in self?.onRestore?(k) } }
        case .starred:
            let i = r.index
            row.onPress = { [weak self] in self?.onStarred?(i) }
        case .recent:
            let i = r.index
            row.onPress = { [weak self] in self?.onReopen?(i) }
        }
        row.alphaValue = r.kind == .active ? 1 : r.kind == .starred ? 0.8 : r.kind == .archived ? 0.62 : 0.6
        row.frame.size.height = 48
        rowViews.append(row)
        return row
    }

    private func relayout() {
        let W = SM.panelWidth
        let inner = W - 16
        var y: CGFloat = 0
        for v in views {
            let h = v.frame.height
            v.frame = NSRect(x: 0, y: y, width: inner, height: h)
            if let r = v.subviews.first(where: { $0.identifier?.rawValue == "right" }) as? AgentShellText {
                let s = r.naturalSize
                r.frame = NSRect(x: inner - 10 - s.width, y: 11, width: s.width, height: s.height)
            }
            y += h
        }
        let content = y
        let maxInner = max(120, place.maxHeight - 16)
        let ih = min(content, maxInner)
        let bh = ih + 16
        let m = Self.margin
        frameCG = CGRect(x: place.right - W - m.left, y: place.top - m.top, width: W + m.left + m.right, height: bh + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        block.frame = NSRect(x: m.left, y: m.top, width: W, height: bh)
        block.layoutSubtreeIfNeeded()
        scroll.frame = block.contentView.bounds
        doc.frame = NSRect(x: 0, y: 0, width: inner, height: max(content, ih))
        window.refreshShadow()
    }
}

/// 任务面板里的一行：图标（带状态环）· 主题 / 小字 · 停止 / 关闭
final class AgentTaskRowView: AgentShellTap {
    private let iconBox = AgentShellFlipped()
    private let icon = AgentShellImage()
    private let ring = AgentStatusRing()
    private let title = AgentShellText()
    private let sub = AgentShellText()
    let trailing = AgentShellTap(label: nil)
    private let trailingIcon = AgentShellImage(symbol: "xmark", size: 11, weight: .semibold, color: AgentShellStyle.t2)

    override init(label: String?) {
        super.init(label: label)
        iconBox.wantsLayer = true
        iconBox.layer?.backgroundColor = SS.rgb(0x1c1c1f).cgColor
        iconBox.layer?.cornerRadius = 17
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 6
        icon.layer?.masksToBounds = true
        iconBox.addSubview(icon)
        iconBox.addSubview(ring)
        addSubview(iconBox)
        addSubview(title)
        addSubview(sub)
        trailing.layer?.cornerRadius = 13
        trailing.addSubview(trailingIcon)
        addSubview(trailing)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let p = convert(point, from: superview)
        if !trailing.isHidden, trailing.frame.contains(p) { return trailing }
        return self
    }

    func set(_ r: AgentTaskPanel.Row) {
        if let b = r.bundleID, let img = SS.appIcon(b) { icon.image = img; icon.imageScaling = .scaleProportionallyUpOrDown }
        else { icon.image = SS.symbol("sparkles", 12, .semibold); icon.contentTintColor = .controlAccentColor; icon.imageScaling = .scaleNone }
        ring.ring = r.ring
        title.text = SS.text(r.title.isEmpty ? "对话" : r.title, SS.font(13, .medium), SS.t1)
        sub.text = SS.text(r.sub, SS.font(11.5), SS.t3)
        setAccessibilityValue(r.sub)
        trailing.isHidden = r.kind != .active
        if r.kind == .active {
            trailingIcon.image = SS.symbol(r.running ? "stop.fill" : "xmark", r.running ? 10 : 11, .semibold)
            trailing.setAccessibilityElement(true)
            trailing.setAccessibilityRole(.button)
            trailing.setAccessibilityLabel((r.running ? "停止：" : "关闭：") + r.title)
            trailing.toolTip = r.running ? "停止" : "关闭"
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconBox.frame = NSRect(x: 8, y: floor((h - 34) / 2), width: 34, height: 34)
        icon.frame = NSRect(x: 5, y: 5, width: 24, height: 24)
        if icon.imageScaling == .scaleProportionallyUpOrDown { icon.frame = icon.frame.insetBy(dx: -2, dy: -2) }
        ring.frame = iconBox.bounds
        let tw: CGFloat = trailing.isHidden ? 0 : 26 + 6
        trailing.frame = NSRect(x: bounds.width - 6 - 26, y: floor((h - 26) / 2), width: 26, height: 26)
        trailingIcon.frame = trailing.bounds
        let x: CGFloat = 8 + 34 + 10
        let w = max(0, bounds.width - x - 6 - tw)
        let ts = title.size(w), ss = sub.size(w)
        let y0 = floor((h - ts.height - ss.height) / 2)
        title.frame = NSRect(x: x, y: y0, width: ts.width, height: ts.height)
        sub.frame = NSRect(x: x, y: y0 + ts.height, width: ss.width, height: ss.height)
    }
}

// MARK: - 虚线框（拖回右上角）

final class AgentShelfZone {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let frameLayer = CAShapeLayer()
    private let label = AgentShellText()
    private let labelBox = AgentShellFlipped()
    private(set) var isHot = false
    private(set) var isShown = false
    private(set) var text = ""

    init() {
        window.ignoresMouseEvents = true
        window.hasShadow = false
        root.wantsLayer = true
        window.contentView = root
        frameLayer.fillColor = NSColor(white: 1, alpha: 0.03).cgColor
        frameLayer.strokeColor = NSColor(white: 1, alpha: 0.3).cgColor
        frameLayer.lineWidth = 1.5
        frameLayer.lineDashPattern = [6, 4]
        root.layer?.addSublayer(frameLayer)
        labelBox.wantsLayer = true
        labelBox.layer?.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: 0.9).cgColor
        labelBox.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        labelBox.layer?.borderWidth = 1
        labelBox.addSubview(label)
        root.addSubview(labelBox)
    }

    /// 框在哪、窗口在哪（CG）
    private(set) var rectCG: CGRect = .zero
    private(set) var frameCG: CGRect = .zero

    func show(rect: CGRect, hot: Bool, text t: String, below w: NSWindow? = nil) {
        rectCG = rect
        let pad: CGFloat = 8
        frameCG = CGRect(x: rect.minX - pad, y: rect.minY - pad, width: rect.width + 2 * pad, height: rect.height + pad + 40)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        CATransaction.begin()
        CATransaction.setAnimationDuration(AIMotion.switchFast)
        let r = CGRect(x: pad, y: pad, width: rect.width, height: rect.height)
        frameLayer.frame = root.bounds
        frameLayer.path = CGPath(roundedRect: r, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        frameLayer.fillColor = (hot ? SS.rgb(0x3fb0ff, 0.12) : NSColor(white: 1, alpha: 0.03)).cgColor
        frameLayer.strokeColor = (hot ? SS.rgb(0x3fb0ff) : NSColor(white: 1, alpha: 0.3)).cgColor
        CATransaction.commit()
        isHot = hot
        text = t
        label.text = SS.text(t, SS.font(11.5, .medium), hot ? SS.rgb(0xcfe9ff) : SS.t1)
        labelBox.layer?.borderColor = (hot ? SS.rgb(0x3fb0ff, 0.6) : NSColor(white: 1, alpha: 0.12)).cgColor
        let s = label.naturalSize
        labelBox.isHidden = t.isEmpty
        labelBox.frame = NSRect(x: pad + rect.width - 14 - s.width - 20, y: pad + rect.height + 8, width: s.width + 20, height: s.height + 6)
        labelBox.layer?.cornerRadius = labelBox.frame.height / 2
        label.frame = NSRect(x: 10, y: 3, width: s.width, height: s.height)
        if !isShown {
            isShown = true
            window.alphaValue = 0
            if let w, w.isVisible { window.order(.below, relativeTo: w.windowNumber) } else { window.orderFrontRegardless() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.switchFast
                window.animator().alphaValue = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchFast + 0.1) { [weak self] in
                guard let self, self.isShown, self.window.alphaValue < 1 else { return }
                self.window.alphaValue = 1
            }
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        isHot = false
        let done = { [weak self] in
            guard let self, !self.isShown, self.window.isVisible else { return }
            self.window.orderOut(nil)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AIMotion.switchFast
            window.animator().alphaValue = 0
        }, completionHandler: done)
        // 兜底：显示器休眠时动画不推进、完成回调不来，虚线框会一直挂着
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchFast + 0.1, execute: done)
    }
}

// MARK: - 拖着的胶囊（跟着手指走，下面一行「松手 → 变成独立窗口 / 放回去」）

final class AgentShelfDragGhost {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let item = AgentShelfItem(kind: .capsule)
    private let hintBox = AgentShellFlipped()
    private let hint = AgentShellText()
    private(set) var hintText = ""

    init() {
        window.ignoresMouseEvents = true
        root.wantsLayer = true
        window.contentView = root
        root.addSubview(item)
        hintBox.wantsLayer = true
        hintBox.layer?.backgroundColor = NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: 0.9).cgColor
        hintBox.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        hintBox.layer?.borderWidth = 1
        hintBox.addSubview(hint)
        root.addSubview(hintBox)
    }

    var capsuleRectCG: CGRect { ScreenGeometry.toCG(window.convertToScreen(item.convert(item.bounds, to: nil))) }

    func show(conv c: AgentCardShell, status: AgentShelfStatus, amber: Bool, stale: Bool) {
        item.update(conv: c, status: status, amber: amber)
        let m = SM.margin
        let size = NSSize(width: SM.capsule + m.left + m.right, height: SM.height + m.top + 40)
        window.setContentSize(size)
        root.frame = NSRect(origin: .zero, size: size)
        item.frame = NSRect(x: m.left, y: m.top, width: SM.capsule, height: SM.height)
        if let l = AIMotion.layer(item), !SS.reduceMotion { l.setAffineTransform(CGAffineTransform(scaleX: 1.04, y: 1.04)) }
        window.alphaValue = 1
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "精简卡的胶囊")
    }

    /// 胶囊左上角挪到 p（CG）
    func move(to p: CGPoint, hint t: String) {
        let m = SM.margin
        let f = ScreenGeometry.toNS(CGRect(x: p.x - m.left, y: p.y - m.top, width: window.frame.width, height: window.frame.height))
        window.setFrameOrigin(f.origin)
        if t != hintText {
            hintText = t
            hint.text = SS.text(t, SS.font(11.5), SS.t1)
            let s = hint.naturalSize
            hintBox.frame = NSRect(x: m.left + (SM.capsule - s.width - 20) / 2, y: m.top + SM.height + 8, width: s.width + 20, height: s.height + 6)
            hintBox.layer?.cornerRadius = hintBox.frame.height / 2
            hint.frame = NSRect(x: 10, y: 3, width: s.width, height: s.height)
        }
    }

    func hide() { window.orderOut(nil) }
}

// MARK: - 一条提示（胶囊架下面，2.2 秒）

final class AgentShelfToast {
    let window = AnswerWindow(clear: true)
    private let root = AgentShellFlipped()
    private let block = AIGlassBlock()
    private let label = AgentShellText()
    private var gen = 0
    private(set) var text = ""

    init() {
        window.ignoresMouseEvents = true
        root.wantsLayer = true
        window.contentView = root
        block.radius = 18
        block.insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        block.feather = CGSize(width: 20, height: 12)
        block.contentView.addSubview(label)
        root.addSubview(block)
    }

    func show(_ t: String, right: CGFloat, top: CGFloat, duration: TimeInterval = 2.2) {
        text = t
        gen += 1
        let g = gen
        label.text = SS.text(t, SS.font(12.5), SS.t1)
        let s = label.naturalSize
        let w = s.width + 28, h: CGFloat = 36
        let m = SM.margin
        let frameCG = CGRect(x: right - w - m.left, y: top - m.top, width: w + m.left + m.right, height: h + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        window.setFrame(ns, display: false)
        root.frame = NSRect(origin: .zero, size: ns.size)
        block.frame = NSRect(x: m.left, y: m.top, width: w, height: h)
        label.frame = NSRect(x: 14, y: floor((h - s.height) / 2), width: s.width, height: s.height)
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.switchNormal
            window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.gen == g else { return }
            let done = { [weak self] in
                guard let self, self.gen == g, self.window.isVisible else { return }
                self.window.orderOut(nil)
            }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.switchSlow
                self.window.animator().alphaValue = 0
            }, completionHandler: done)
            // 兜底：显示器休眠时动画不推进、完成回调不来
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.switchSlow + 0.1, execute: done)
        }
    }
}

/// 只画不接点击的覆盖窗口（飞行、亮边框）：四周留了余量，贴着菜单栏时顶边会超出去，
/// 系统默认会把整个窗口往下推，画出来的东西就整体偏低 —— 这里按给的位置放
final class AgentOverlayWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

// MARK: - 原窗口亮一下边框（白色细框 + 一圈蓝光，1.2 秒）

enum AgentWindowPing {
    private static var live: [NSWindow] = []

    static func flash(_ f: CGRect) {
        let pad: CGFloat = 50
        let w = AgentOverlayWindow(contentRect: ScreenGeometry.toNS(f.insetBy(dx: -pad, dy: -pad)), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(origin: .zero, size: w.frame.size))
        v.wantsLayer = true
        w.contentView = v
        let ring = CAShapeLayer()
        let r = CGRect(x: pad - 1.5, y: pad - 1.5, width: f.width + 3, height: f.height + 3)
        ring.path = CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = NSColor(white: 1, alpha: 0.95).cgColor
        ring.lineWidth = 3
        ring.shadowColor = NSColor(srgbRed: 150 / 255, green: 180 / 255, blue: 1, alpha: 1).cgColor
        ring.shadowOpacity = 0.55
        ring.shadowRadius = 22
        ring.shadowOffset = .zero
        ring.opacity = 0
        v.layer?.addSublayer(ring)
        w.orderFrontRegardless()
        live.append(w)
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 0]
        a.keyTimes = [0, 0.25, 1]
        a.duration = SS.reduceMotion ? 0.6 : 1.2
        ring.add(a, forKey: "ping")
        DispatchQueue.main.asyncAfter(deadline: .now() + a.duration + 0.05) {
            w.orderOut(nil)
            live.removeAll { $0 === w }
        }
    }
}

// MARK: - 飞行（卡片 ↔ 胶囊：一张静态图沿弧线飞过去、大小跟着变，中途换成落点的样子）

enum AgentShelfFlight {
    private static var live: [NSWindow] = []

    private static func overlay(covering r: CGRect) -> (NSWindow, CALayer, CGRect) {
        let w = AgentOverlayWindow(contentRect: ScreenGeometry.toNS(r), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: NSRect(origin: .zero, size: r.size))
        v.wantsLayer = true
        w.contentView = v
        w.orderFrontRegardless()
        live.append(w)
        return (w, v.layer!, r)
    }

    /// CG 矩形 → 覆盖窗口里的图层坐标（y 朝上）
    private static func local(_ r: CGRect, in box: CGRect) -> CGRect {
        CGRect(x: r.minX - box.minX, y: box.maxY - r.maxY, width: r.width, height: r.height)
    }

    private static func finish(_ w: NSWindow, _ done: @escaping () -> Void) -> () -> Void {
        var called = false
        return {
            guard !called else { return }
            called = true
            w.orderOut(nil)
            live.removeAll { $0 === w }
            done()
        }
    }

    /// from → to（CG）：image 是起点的样子，toImage 是落点的样子；arc = 沿弧线（往上拱）。
    /// 不把整张图拉伸成落点的形状（宽的问题胶囊塞进圆点会两头压扁）：外面一个圆角框跟着变大小、裁掉多出来的，
    /// 两张图各自保持比例、按框的高度缩放、靠左对齐 —— 问题胶囊往左收进它的图标，圆点往右长出文字，中途交叉淡换
    static func fly(from: CGRect, to: CGRect, image: NSImage?, toImage: NSImage?, duration: TimeInterval, arc: Bool, completion: @escaping () -> Void) {
        guard !SS.reduceMotion, from.width > 0, to.width > 0, from.height > 0, to.height > 0 else { completion(); return }
        let box = from.union(to).insetBy(dx: -60, dy: arc ? -120 : -40)
        let (w, root, _) = overlay(covering: box)
        let done = finish(w, completion)
        let a = local(from, in: box), b = local(to, in: box)
        let clip = CALayer()
        clip.masksToBounds = true
        clip.cornerCurve = .continuous
        let ra = min(AIGlassBlock.cornerRadius, a.height / 2), rb = min(AIGlassBlock.cornerRadius, b.height / 2)
        root.addSublayer(clip)
        let l1 = CALayer(), l2 = CALayer()
        // 每张图：高度跟着框走、宽度按自己的比例，靠左
        func rect(aspect k: CGFloat, height h: CGFloat) -> CGRect { CGRect(x: 0, y: 0, width: h * k, height: h) }
        // 比例按图自己的算，不按起点 / 落点的框：指针停在圆点上、它正往左展开成带字的胶囊时点下去，框是排好以后的宽度（248），
        // 拍到的图却是展开到一半的样子，按框的比例放就被横着拉长，圆头成了椭圆
        func aspect(_ img: NSImage?, _ r: CGRect) -> CGFloat {
            if let s = img?.size, s.width > 1, s.height > 1 { return s.width / s.height }
            return r.width / r.height
        }
        let k1 = aspect(image, a), k2 = aspect(toImage, b)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.bounds = CGRect(origin: .zero, size: b.size)
        clip.position = CGPoint(x: b.midX, y: b.midY)
        clip.cornerRadius = rb
        for (l, img, k) in [(l1, image, k1), (l2, toImage, k2)] {
            l.contents = img
            l.contentsGravity = .resize
            let r = rect(aspect: k, height: b.height)
            l.bounds = r
            l.position = CGPoint(x: r.midX, y: r.midY)
            clip.addSublayer(l)
        }
        l2.opacity = toImage == nil ? 0 : 1
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: a.midX, y: a.midY))
        if arc {
            let c = CGPoint(x: (a.midX + b.midX) / 2 + (b.midX - a.midX) * 0.1, y: max(a.midY, b.midY) + 90)
            path.addQuadCurve(to: CGPoint(x: b.midX, y: b.midY), control: c)
        } else {
            path.addLine(to: CGPoint(x: b.midX, y: b.midY))
        }
        let p = CAKeyframeAnimation(keyPath: "position")
        p.path = path
        p.duration = duration
        p.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)    // 位置：先快后慢地落下（大小用弹簧，轻微过冲）
        clip.add(p, forKey: "path")
        func spring(_ key: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let s = CABasicAnimation(keyPath: key)
            s.fromValue = from
            s.toValue = to
            s.duration = duration
            s.timingFunction = AIMotion.spring
            return s
        }
        clip.add(spring("bounds.size", NSValue(size: a.size), NSValue(size: b.size)), forKey: "size")
        clip.add(spring("cornerRadius", ra, rb), forKey: "radius")
        // 框里的两张图和框用同一条弹簧，高度一直对得上
        for (l, k) in [(l1, k1), (l2, k2)] {
            let r0 = rect(aspect: k, height: a.height), r1 = rect(aspect: k, height: b.height)
            l.add(spring("bounds.size", NSValue(size: r0.size), NSValue(size: r1.size)), forKey: "size")
            l.add(spring("position", NSValue(point: CGPoint(x: r0.midX, y: r0.midY)), NSValue(point: CGPoint(x: r1.midX, y: r1.midY))), forKey: "pos")
        }
        let f1 = CABasicAnimation(keyPath: "opacity")
        f1.fromValue = 1
        f1.toValue = 0
        f1.beginTime = CACurrentMediaTime() + duration * 0.3
        f1.duration = duration * 0.4
        f1.fillMode = .both
        f1.isRemovedOnCompletion = false
        l1.add(f1, forKey: "fade")
        if toImage != nil {
            let f2 = CABasicAnimation(keyPath: "opacity")
            f2.fromValue = 0
            f2.toValue = 1
            f2.beginTime = CACurrentMediaTime() + duration * 0.25
            f2.duration = duration * 0.4
            f2.fillMode = .both
            f2.isRemovedOnCompletion = false
            l2.add(f2, forKey: "fade")
        }
        CATransaction.commit()
        // 兜底：显示器休眠 / 锁屏时动画不推进、完成回调不来
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.25, execute: done)
    }

    /// 整张卡缩进右上角它的圆点（「下一个等你的」换的时候这张往回收）
    static func shrink(image: NSImage?, from: CGRect, into slot: CGRect, completion: @escaping () -> Void) {
        guard !SS.reduceMotion, let image, from.width > 0 else { completion(); return }
        let box = from.union(slot).insetBy(dx: -40, dy: -40)
        let (w, root, _) = overlay(covering: box)
        let done = finish(w, completion)
        let a = local(from, in: box), b = local(slot, in: box)
        let l = CALayer()
        l.contents = image
        l.contentsGravity = .resize
        // 以右上角为原点缩：落在圆点上
        l.anchorPoint = CGPoint(x: 1, y: 1)
        l.bounds = CGRect(origin: .zero, size: a.size)
        l.position = CGPoint(x: a.maxX, y: a.maxY)
        root.addSublayer(l)
        let k = max(0.08, b.width / a.width)
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        let t = CABasicAnimation(keyPath: "transform")
        t.toValue = NSValue(caTransform3D: CATransform3DConcat(CATransform3DMakeScale(k, k, 1), CATransform3DMakeTranslation(b.maxX - a.maxX, b.maxY - a.maxY, 0)))
        let o = CABasicAnimation(keyPath: "opacity")
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [t, o]
        g.duration = AIMotion.morph        // 和下一张从圆点长出来同时、一样长
        g.timingFunction = AIMotion.easeInOut
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        l.add(g, forKey: "shrink")
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.morph + 0.25, execute: done)
    }
}
