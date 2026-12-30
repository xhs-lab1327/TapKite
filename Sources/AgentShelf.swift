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
// - 各部分的文件：规矩（纯函数）AgentShelfRules、数据和尺寸 AgentShelfModel、胶囊架 AgentShelfRack（每块屏幕一条 AgentShelfStrip，
//   上面一块块是 AgentShelfItem，状态环 AgentShelfRing）、按拖划 AgentShelfDrag、任务面板 AgentShelfPanelHost、提示 AgentShelfNotices、
//   飞行 AgentShelfFlight、开着的单子 AgentShelfOpenList。这里管一次对话什么时候收、展开、拿到手边、归档。
// - enabled = false：照旧（点别处只收起空闲且没钉住的、新卡顶掉旧卡、不计时），测试里前面几张卡用。
// 坐标：对外 CG（主屏左上角原点，y 向下）；所有 API 在主线程调用。时间走 AgentShelf.now（测试里拨快）。
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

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

    private(set) weak var panel: AnswerPanel?
    /// 所有活着的对话（手边 / 收着 / 展开 / 归档），按打开的先后
    private(set) var convs: [AgentCardShell] = []
    /// 胶囊架（每块屏幕一条）
    private(set) lazy var rack = AgentShelfRack(shelf: self)
    /// 胶囊上的按、拖、划
    private(set) lazy var drag = AgentShelfDrag(shelf: self)
    /// 任务面板，「最近」「星标」
    private(set) lazy var panels = AgentShelfPanelHost(shelf: self)
    /// 提示、原窗口亮一下
    private let notices = AgentShelfNotices()
    private let openSaved = AgentShelfOpenList()
    private var tickTimer: Timer?
    private var rmObserver: NSObjectProtocol?
    /// 前两次从手边收到右上角时提示一句（记在这里数了几次；nil = 不提示，测试里）
    static var shelveHintKey: String? = "aiShelveHintCount"
    /// 开着的对话记在哪（nil = 不记，测试里）。退出时来不及记（重新安装是直接结束进程），所以一变就记
    static var openListKey: String? = "aiOpenConversations"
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
    var wantsOutsideClicks: Bool { isPanelOpen }

    func hits(_ p: CGPoint) -> Bool { item(at: p) != nil || (isPanelOpen && taskPanel?.blockRectCG.contains(p) == true) }
    /// 胶囊 / 圆点上算「顶部」：一指滑动 = 拖它 / 往右划（任务面板里滑动 = 滚动）
    func onDragHandle(_ p: CGPoint) -> Bool { item(at: p) != nil }
    func canTouchDrag(at p: CGPoint) -> Bool { item(at: p).map { $0.kind != .more } ?? false }
    func touchDragBegan(at p: CGPoint) {
        if let it = item(at: p) { drag.pressBegan(it, at: p, touch: true) }
    }
    func touchDragMoved(to p: CGPoint) { drag.pressMoved(to: p) }
    func touchDragEnded() { drag.touchEnded() }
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
        panels.remember(c)
        if convs.isEmpty { tickTimer?.invalidate(); tickTimer = nil }
        relayout()
        panels.refresh()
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
        guard enabled, openSaved.loaded, !restoringOpenList, let key = Self.openListKey, !convs.contains(where: { $0.restoring }) else { return }
        openSaved.save(openList, key: key)
    }

    /// 启动时取出上次开着的（只取一次；之后才开始记）
    func takeOpenList() -> [AgentOpenConversation] { openSaved.take(key: enabled ? Self.openListKey : nil) }
    /// 启动后正一个一个放回（AgentConversations.restoreOpenConversations）：放完之前不记
    var restoringOpenList: Bool { get { openSaved.restoring } set { openSaved.restoring = newValue } }

    /// 按记录放回一个对话：直接收在胶囊架上（或归档），不展开、不飞；放好之前不找你（finishRestore）。
    /// hidden：圆点先藏着，等从发起处飞过去落地再露出来（arrived；落地的回调没来，胶囊架 3 秒后自己露出来）
    func placeRestored(_ c: AgentCardShell, archived: Bool, main: Bool, hidden: Bool = false) {
        c.restoring = true
        c.dock = archived ? .archived : .shelf
        c.shelfDisplay = rack.activeDisplay ?? NSScreen.main?.tapkiteDisplayID
        c.idleSince = Self.now()
        c.touchedAt = Self.now()
        if main && mainConv == nil { c.isMain = true }
        relayout(hiding: hidden && !archived ? [ObjectIdentifier(c)] : [], animated: false)
        panels.refresh()
    }

    /// 放回的对话接上会话了（接没接上都调）：照 arrival 定是什么样子，从这时起照常找你
    func finishRestore(_ c: AgentCardShell, as arrival: AgentShelfArrival) {
        guard c.restoring else { return }
        c.restoring = false
        c.seen = arrival.countsAsSeen
        c.attnFlag = arrival.flagged(wants: c.wantsAttention)
        if isAmber(c) { c.attnAt = Self.now() }
        refreshItems()
        panels.refresh()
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
        if c.shelfDisplay == nil { c.shelfDisplay = rack.activeDisplay ?? NSScreen.main?.tapkiteDisplayID }
        Log.info("AI 卡片：「\(c.topic.prefix(20))」归档着、又办起事来 → 放回胶囊架（不展开）")
        relayout(hiding: hidden ? [ObjectIdentifier(c)] : [])
        panels.refresh()
        saveOpenList()
    }

    /// 这个对话现在在哪儿（CG）：收着的是它的圆点（挤进「+N」的是「+N」），展开着 / 在手边的是问题胶囊；归档的、看不见的没有。
    /// 连同落点的样子（飞过去半路换成它）和那块屏幕的可见区 —— 从别处飞过来的终点（设置页在后台接着办：设置窗口和胶囊架不在同一块屏幕时也是这里）
    func landingSpot(for c: AgentCardShell) -> (rect: CGRect, image: NSImage?, screen: CGRect)? {
        guard !c.isClosing else { return nil }
        switch c.dock {
        case .shelf:
            guard let s = rack.strip(for: c) else { return nil }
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
        guard !c.isClosing, c.dock == .shelf, let s = rack.strip(for: c) else { return }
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
        rack.followActiveScreen()
        rack.healHidden()
        let now = Self.now()
        var toShelve: [AgentCardShell] = [], toArchive: [AgentCardShell] = []
        var longTasks = Set<ObjectIdentifier>()
        let fadeMin = Settings.shared.aiCardFadeMinutes, archMin = Settings.shared.aiCardArchiveMinutes
        for c in convs where !c.isClosing {
            checkAttention(c)
            switch c.dock {
            case .float, .expanded:
                let open = AgentShelfRules.Open(visible: c.window.isVisible, pinned: c.isPinned, listening: c.isListening, carrying: c.isCarrying,
                                                dragging: c.isDragging, animating: c.animBusy, working: c.isWorking, main: c.isMain)
                guard AgentShelfRules.counts(c.dock, open), !pointerOver(c) else {
                    c.idleSince = now
                    c.countdown = nil
                    continue
                }
                switch AgentShelfRules.timed(quiet: c.dock == .float && c.executingQuietly, now: now, idleSince: c.idleSince, replyAt: c.output.replyAt, timing) {
                case .waiting(let left):
                    c.countdown = left
                case .overdue:
                    toShelve.append(c)
                case .longTask:
                    c.countdown = nil
                    toShelve.append(c)
                    longTasks.insert(ObjectIdentifier(c))
                }
            case .shelf:
                // 很久没碰：在跑的一直算新；钉住的、主会话不变；有没看过的不变淡也不归档；没办完的不归档
                if c.isWorking || c.animBusy { c.touchedAt = now }
                let age = AgentShelfRules.aging(untouched: now - c.touchedAt, keep: c.isPinned || c.isMain, unseen: c.hasUnseen, outstanding: c.hasOutstanding,
                                                fadeMinutes: fadeMin, archiveMinutes: archMin, minute: timing.minute)
                if age.stale != c.stale {
                    c.stale = age.stale
                    if c.stale { Log.info("AI 卡片：「\(c.topic.prefix(20))」\(fadeMin >= 60 && fadeMin % 60 == 0 ? "\(fadeMin / 60) 小时" : "\(fadeMin) 分钟")没碰 → 胶囊变淡，虚线") }
                }
                if age.archive { toArchive.append(c) }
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
        panels.refresh()
        saveOpenList()
    }

    /// 要不要找你：变成「要你确认 / 拍板 / 做完了没看」的那一下
    private func checkAttention(_ c: AgentCardShell) {
        switch AgentShelfRules.attention(wants: c.wantsAttention, flagged: c.attnFlag, flying: c.animBusy, restoring: c.restoring) {
        case .leave: break
        case .clear: c.attnFlag = false
        case .raise:
            c.attnFlag = true
            attention(c)
        }
    }

    /// 收着时做完了 / 要你确认：没别的展开着就原地展开精简卡，否则在圆点上闪琥珀
    private func attention(_ c: AgentCardShell) {
        switch AgentShelfRules.summon(c.dock, occupied: expanded != nil || isPanelOpen) {
        case .restartClock:
            c.idleSince = Self.now()
        case .blink:
            c.attnAt = Self.now()
            Log.info("AI 卡片：「\(c.topic.prefix(20))」要你看，另一张正开着 → 先在圆点上闪琥珀")
            relayout()
            item(for: c)?.pop()
        case .expand:
            Log.info("AI 卡片：「\(c.topic.prefix(20))」在后台\(c.needsYou ? "要你确认" : "做完了") → 右上角展开精简卡")
            expand(c, auto: true)
        case .none: break
        }
    }

    // MARK: 状态

    var expanded: AgentCardShell? { convs.first { $0.dock == .expanded && !$0.isClosing } }
    var shelved: [AgentCardShell] { convs.filter { $0.dock == .shelf && !$0.isClosing } }
    var archived: [AgentCardShell] { convs.filter { $0.dock == .archived && !$0.isClosing } }
    var isPanelOpen: Bool { panels.isOpen }
    var taskPanel: AgentTaskPanel? { panels.panel }
    /// 「最近」关掉的（新的在前，最多 5 个）
    var recent: [AgentShelfRecent] { panels.recent }
    /// 标了星的对话（调用方按记录给，最近更新的在前）；点了一行按记录打开
    var starredRecords: (() -> [AgentShelfStarred])? { get { panels.starredRecords } set { panels.starredRecords = newValue } }
    var onOpenStarred: ((UUID) -> Void)? { get { panels.onOpenStarred } set { panels.onOpenStarred = newValue } }
    /// 正按着 / 拖着 / 划着某个胶囊（指针停着展开的这时不变）
    var isPressing: Bool { drag.isPressing }
    var zone: AgentShelfZone? { drag.zone }

    /// 琥珀：收着、而且要你确认 / 拍板 / 有没成功的 / 做完了没看（重启后正在放回的先不算：回放时会被算成没看过）
    func isAmber(_ c: AgentCardShell) -> Bool {
        AgentShelfRules.isAmber(c.dock, restoring: c.restoring, needsYou: c.needsYou, working: c.isWorking, seen: c.seen)
    }

    /// 胶囊架的顺序：琥珀的在前（先到先排），然后在跑的（新的在前），然后做完看过的（新的在前）
    func ordered(_ list: [AgentCardShell]) -> [AgentCardShell] {
        list.map { c in
            (conv: c, at: AgentShelfRules.Standing(rank: AgentShelfRules.rank(amber: isAmber(c), working: c.isWorking), attnAt: c.attnAt, born: c.born))
        }.sorted { AgentShelfRules.before($0.at, $1.at) }.map(\.conv)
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
        panels.refresh()
        panel?.updateMonitors()
        if hint && fromFloat && wasVisible { notices.shelveHint(display: c.shelfDisplay) }
        // 收进了「+N」（圆点满了）：没有自己的位置，直接收起
        guard let strip = rack.strip(for: c), let it = strip.item(for: c) else { c.hideWindows(); return }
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
            guard let strip = self.rack.strip(for: c), let it = strip.item(for: c) else { c.animBusy = false; return }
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
        let fromStrip = rack.strip(for: c)
        let fromItem = fromStrip?.item(for: c)
        let from = fromItem.flatMap { fromStrip?.rectCG(of: $0) }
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
        panels.refresh()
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
        let fromStrip = rack.strip(on: next.shelfDisplay ?? cur.shelfDisplay ?? 0)
        let fromItem = fromStrip?.item(for: next)
        let from = fromItem.flatMap { fromStrip?.rectCG(of: $0) }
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
        let strip = rack.strip(for: cur)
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
        switch AgentShelfRules.outside(c.dock, visible: c.window.isVisible, unfinished: c.hasOutstanding || c.isMain, compact: c.compact) {
        case .ignore: break
        case .close: c.close(animated: true)
        case .shelve:
            if c.dock == .float {
                Log.info("AI 卡片：\(c.isMain ? "主会话" : c.running ? "运行中" : "还有没办完的")，点了别处 → 收到右上角")
            } else {
                Log.info("AI 卡片：「\(c.topic.prefix(20))」右上角展开着，点了别处 → 收回胶囊")
            }
            shelve(c)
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
        panels.refresh()
    }

    /// 长按接着问一个关掉不久的对话（在手边重新打开了）：从「最近」里拿掉
    func dropRecent(key: String) { panels.dropRecent(key: key) }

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
            if let s = rack.strip(for: c), let it = s.item(for: c) { from = s.rectCG(of: it); img = it.snapshotImage() }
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
        panels.refresh()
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

    func pillDragMoved(_ c: AgentCardShell, to p: CGPoint) { if enabled { drag.pillMoved(c, to: p) } }

    /// 松手：在虚线框里 → 收回胶囊、取消钉住（返回 true）
    func pillDragEnded(_ c: AgentCardShell, at p: CGPoint) -> Bool {
        guard enabled, drag.pillEnded(at: p) else { return false }
        Log.info("AI 卡片：拖回右上角 → 收成胶囊")
        c.shelfDisplay = Self.screen(for: CGRect(origin: p, size: .zero)).tapkiteDisplayID
        shelve(c, unpin: true, hint: false)
        return true
    }

    // MARK: 胶囊 / 圆点上的点，任务面板

    /// 点：胶囊 / 圆点 = 展开（原窗口亮一下）；「+N」= 任务面板
    func tap(_ it: AgentShelfItem) {
        guard enabled else { return }
        if it.kind == .more { if isPanelOpen { closePanel() } else { openPanel(from: it) }; return }
        guard let c = it.conv, !c.isClosing, !c.animBusy else { return }
        if c.dock == .shelf { expand(c, auto: false) }
    }

    func openPanel(from it: AgentShelfItem? = nil) { panels.open(from: it) }
    func closePanel() { panels.close() }

    /// 星标变了（加 / 取消 / 删掉了记录）：面板开着就重列
    func starsChanged() { panels.refresh() }

    // MARK: 胶囊架

    /// 按现在的状态排每块屏幕的胶囊架。hiding：先不露出来的（等飞过去的胶囊落地）；skip：要展开的那张（它的胶囊不排）
    func relayout(hiding: Set<ObjectIdentifier> = [], skip: ObjectIdentifier? = nil, animated: Bool = true) {
        rack.relayout(hiding: hiding, skip: skip, animated: animated)
        updateNextWaiting()
    }

    /// 胶囊上的字、状态环（每 0.25 秒；变了才画）
    func refreshItems(force: Bool = false) {
        rack.refresh(force: force)
        updateNextWaiting()
        onRefresh?()
    }

    /// 展开着的完整卡：还有别的在等你 →「下一个等你的：主题 · 共 N 个」
    private func updateNextWaiting() {
        for c in convs where c.dock != .expanded && c.nextWaiting != nil { c.nextWaiting = nil }
        guard let ex = expanded else { return }
        let waiters = convs.filter { $0 !== ex && !$0.isClosing && isAmber($0) }
            .map { AgentShelfRules.Waiter(topic: $0.topic, bundleID: $0.bundleID, attnAt: $0.attnAt, target: ObjectIdentifier($0)) }
        let want = AgentShelfRules.next(waiters, compact: ex.compact)
        if ex.nextWaiting != want { ex.nextWaiting = want }
    }

    /// 展开着的那张排完了（大小变了）：右上角的圆点跟着让
    func expandedLayoutChanged(_ c: AgentCardShell) { rack.expandedLayoutChanged(c) }
    /// 右上角那一排的对话，从左往右：字条里 ⌘1、⌘2… 数的就是这个
    var rowLeftToRight: [AgentCardShell] { rack.rowLeftToRight }
    /// 某点（CG）上的胶囊 / 圆点 / 「+N」
    func item(at p: CGPoint) -> AgentShelfItem? { rack.item(at: p) }
    /// 某个对话的胶囊 / 圆点，它在的那条胶囊架，全部胶囊架（测试用）
    func item(for c: AgentCardShell) -> AgentShelfItem? { rack.item(for: c) }
    func strip(for c: AgentCardShell) -> AgentShelfStrip? { rack.strip(for: c) }
    var allStrips: [AgentShelfStrip] { rack.all }

    // MARK: 原窗口亮一下、提示

    /// 点圆点 / 胶囊 / 面板里的行：发起时那个窗口亮一下边框（知道它在哪才亮）
    func ping(_ c: AgentCardShell) { notices.ping(c) }
    /// 胶囊架下面一条提示（默认 2.2 秒）
    func notice(_ text: String, display: CGDirectDisplayID?, duration: TimeInterval = 2.2) { notices.notice(text, display: display, duration: duration) }
    /// 原窗口亮过的边框、出过的提示（按先后，测试用）
    var pingLog: [CGRect] { notices.pingLog }
    var noticeLog: [String] { notices.noticeLog }

    static let shelveHintText = "收在右上角了 · 点一下接着看 · 往右划掉就关闭"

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
