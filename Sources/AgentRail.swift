// AgentRail.swift — Agent 对话卡片旁边的卡片栏（v3.5「卡片栏：放在旁边」）
//
// - 一个透明的子窗口（AnswerWindow，挂在中间一列的窗口下面：拖动卡片时一起走），顶上和问题胶囊对齐，
//   最多到屏幕可见区底边，放不下就自己滚动（边缘虚化：每块各自加遮罩，见 AIGlassBlock.fade）。
// - 从上到下：栏头（要你拍板的 + 结果卡 ≥ 3 张时：「卡片 N · ● k 件等你」+ 摊开 / 收起 / 摞起，不跟着滚动）→
//   等你确认的（权限确认卡）→ 决策卡（这一轮的，再是上一轮带过来的）→ 一摞要你拍板的（≥ 2 张时外壳给 deck）→
//   「处理过 N 件」（一摞里拍过板的，每件一行：待发 / 在做 / 等着重试 / ✓ / 没成功）→ 点开看的那一行的原卡（只读）→
//   结果卡 →「用过的」一节 → 点开看的那张（只读）。
// - 卡片下面的标注（AgentCardNoteBlock，外壳给 notes）：跟在它那张卡后面（摞着的跟在那一摞后面，两列时在它那一列）；
//   卡片不在栏里（用过的、处理过的）时单独排在「用过的」前面，开头写卡片标题。输入框里的事转成 .note 报给外壳。
// - 一摞要你拍板的（AgentPileView，和结果卡那摞一个样子）：最上面那张整张，标题上面一行 AgentDeckHeader
//   「● 要你拍板 i / n ⌄ · 小圆点（处理过的绿）·［稍后的］…… 稍后」；摊开 = 全部整张排出来，上面一行「还有 N 件要你拍板 · 收起」。
//   换了最上面那张（翻走 / 稍后 / 撤销）新的一张从下面升上来；拍了板的那张的静态图飞进「处理过」里它那一行。
// - 结果卡三种排法（外壳按模式算好 AgentRailModel.layout）：
//     摊开：一列，每张整张、能单独收起；结果卡到设置里的张数时往里扩成两列（外面 380 那列放决策卡、「N 张结果卡摊在左边 · 收成一摞」
//           和「用过的」，里面 340 那列放结果卡，各自滚动、各自虚化）；
//     收起：结果卡只留标题那行（外壳给 .collapsed），点一张展开那一张；决策卡照样开着；
//     摞起：结果卡摞成一摞（AgentPileView）：最上面那张整张，标题上面多一行「摞着 i / n ⌄ · 小圆点 · ‹ ›」，
//           后面两张像扇子一样错开露出边角；翻页时内容带方向滑进来。决策卡从不摞。
// - 决策卡用完 0.4 秒后：原卡的静态图从原位置飞（位置 + 缩放）进「用过的」里它那一行，落地绿一下（减弱动态效果时只绿一下）。
// - 放哪边：AgentRail.fit（照审阅页 railFit）——离手指远的那边；放不下就把整张卡往里挪（≤140pt，拖过的卡不挪），再不行换边。
//   设置里能固定左 / 右（Settings.aiCardRailSide）。两列时外沿不动、往里扩，中间一列往外让（外壳做）。
// - 底边那条（AgentRailNoticeBlock，不跟着滚）：你在翻卡片栏时新到的「新到 N 条」/ 看过的卡在看不见的地方更新了「更新了 N 张」，
//   箭头指向第一张；点了外壳带你去看。
// - 边做边报要的几样：滚动区收到滚动事件（滚轮 / 触控板 / 随航转来的）记成「你在滚」（lastUserScroll，报 .userScrolled，滚完 0.7 秒内的
//   位置变化也报）；shown(id) 某张露没露出来（≥ 60pt 或 60%）、在上面还是下面、收没收成一行；reveal(id) 滚到它（程序滚的不算你滚）；
//   flash(id) 蓝色亮一下；卡片上点了 / 指针进出 / 点了「换上」都转成事件报给外壳。
// - 阴影：窗口自己画（AnswerWindow 透明 + hasShadow），块之间、四周的空白完全透明，点击 / 随航轻点穿透到下面的应用；
//   块外面只剩确认卡的琥珀光晕。滚动区和文档视图在空白处不接点击（两列的滚动区左右有重叠）。
// - 视图卡的画布：卡片视图自己管（自检、停掉看不见的网页进程）；拿掉的卡（用过的、撤回的…）先 tearDown 停掉画布；
//   关卡片时 tearDownCanvases()。画布的事件（交回改、桥、再画一次、放大…）转成 .canvas 报给外壳。
// - 放大看画布（AgentCanvasEnlarge）：浮在卡片上面的一块，最宽 720pt、高按比例（放不下按屏幕缩），同一份画布、不再自检，
//   桥照样指回卡片；Esc / 点外面 / 再点 ⤢ 收起。
// 只管画和报告：状态都在外壳（AgentCardShell），外壳改完状态调 apply + layout。坐标：对外 CG，窗口里翻转。
import Cocoa
import QuartzCore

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
    /// 结果卡怎么排：一列（含「收起」的一行行）/ 摞成一摞（第几张在最上面）/ 往里扩成两列
    enum Layout: Equatable { case list, pile(top: Int), two }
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

/// 「处理过 N 件」那一块（稿里 .ddl）：上面一行（待发时「N 秒后把这 k 件一起交出去」，否则「处理过 N 件 … 还剩 k 件」），下面每件一行
struct AgentProcessedModel: Equatable {
    enum Phase: Equatable {
        /// 待发：倒计时圈 +「撤销」
        case pending
        /// 交出去了，等回报：转圈
        case sending
        /// 没回报 / 没成功，几秒后自动重试：转圈 + 琥珀小字
        case retrying
        /// 办好了：✓（从别的状态变过来时 ✓ 弹一下、整行绿一下）
        case done
        /// 自动重试 3 次还不行：琥珀一行 +「重试」「改一下」
        case failed
    }
    enum Tone: Equatable { case plain, amber, green, purple }
    struct Row: Equatable {
        var id: String
        var title: String
        var line: String
        var phase: Phase
        /// 原卡点开着（箭头朝上）
        var open = false
    }
    var rows: [Row]
    /// 上面一行右边：「还剩 2 件」/「1 件没成功」/「拍板完了 · 后台还在做 1 件」/「都处理完了」
    var right: String?
    var rightTone: Tone = .plain
    /// 后台在做几件（左边「处理过 N 件 · 后台在做 k 件」，还有没拍的时候才写）
    var background = 0
    /// 待发的几件什么时候交出去（CACurrentMediaTime）、这一批计时从多久开始倒数（倒计时圈按它画；再拍一件就重来）
    var due: CFTimeInterval?
    var window: TimeInterval = 5
    var pendingCount: Int { rows.filter { $0.phase == .pending }.count }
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

final class AgentRail {
    enum Side { case left, right }

    /// 外面那列（一列时就是它）
    static let width: CGFloat = 380
    /// 两列时里面那列
    static let innerWidth: CGFloat = 340
    static let columnGap: CGFloat = 8
    static var twoWidth: CGFloat { width + columnGap + innerWidth }
    static let headerHeight: CGFloat = 44
    static let noticeHeight: CGFloat = 42
    /// 窗口四周留给琥珀光晕的边（光晕画在块外约 20pt；阴影是窗口画的，不占这里）
    static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)
    static let gap: CGFloat = 8

    let window = AnswerWindow(clear: true)
    var onEvent: ((AgentRailEvent) -> Void)?
    /// 滚动位置变了（程序滚的也算）：外壳看要不要补亮一下
    var onScrolled: (() -> Void)?
    private(set) var isEmpty = true
    private(set) var side: Side = .right
    /// 现在是两列
    private(set) var isTwo = false
    private(set) var hasHeader = false
    private(set) var hasNotice = false
    /// 摞起时最上面那张的 id
    private(set) var pileTopID: String?
    /// 你最近一次滚卡片栏的时间（CACurrentMediaTime；程序滚的不算）
    private(set) var lastUserScroll: CFTimeInterval = 0
    /// 正在程序滚（带你去看某张）
    private var autoScrolling = false
    let notice = AgentRailNoticeBlock()

    private let root = AgentShellFlipped()
    private let outer = AgentRailColumn(width: AgentRail.width)
    private let inner = AgentRailColumn(width: AgentRail.innerWidth)
    let header = AgentRailHeaderBlock()
    let spread = AgentSpreadBlock()
    let pile = AgentPileView()
    let pileHeader = AgentPileHeader()
    /// 一摞要你拍板的（和结果卡那摞一个样子）：最上面那张整张，标题上面一行「要你拍板 i / n ⌄ · 小圆点 · 稍后」
    let deckPile = AgentPileView()
    let deckHeader = AgentDeckHeader()
    /// 一摞摊开时上面那一行「还有 N 件要你拍板 · 收起」
    let deckSpreadBlock = AgentDeckSpreadBlock()
    /// 「处理过 N 件」
    let processed = AgentProcessedBlock()
    /// 「还有 N 张留在上一轮 · 拿回来」
    let leftBehind = AgentLeftBehindBlock()
    /// 一摞最上面那张的 id
    private(set) var deckTopID: String?
    private var pendingRise = false
    private var pendingRowFlies: [(id: String, image: NSImage, from: NSRect)] = []
    private var rowIDs: Set<String> = []
    private var rowView: AICardView?
    private var rowID: String?
    private var cardViews: [String: AICardView] = [:]
    /// 卡片下面的标注那几块（按卡片 id）
    private var noteViews: [String: AgentCardNoteBlock] = [:]
    private var openView: AICardView?
    private var openID: String?
    private let usedView = AIUsedSectionView(width: AgentRail.width)
    private var topIDs: [String] = []
    private var usedIDs: [String] = []
    /// 上一次每块在哪（0 外面那列、1 里面那列、2 摞里）：换了地方的当新出现的块淡入，不从旧坐标动过去
    private var placeOf: [ObjectIdentifier: Int] = [:]
    private var pendingFlies: [(id: String, image: NSImage, from: NSRect)] = []
    private var pendingFlashes: [String] = []
    private var pendingFlip: CGFloat?
    /// 翻页 / 一摞换了最上面那张：旧的那张的样子（滑出去、塞回后面；拍了板飞进「处理过」的没有）
    private var flipGhost: (NSImage, NSRect)?
    private var deckGhost: (NSImage, NSRect)?
    private var deckDirection: CGFloat = 1
    private var observers: [NSObjectProtocol] = []
    /// 每块排到哪（动画还在走时 frame 是中间值；露没露出来、滚到哪按这个算）
    private var targetFrames: [ObjectIdentifier: NSRect] = [:]
    private func target(_ b: NSView) -> NSRect { targetFrames[ObjectIdentifier(b)] ?? b.frame }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    init() {
        root.wantsLayer = true
        window.contentView = root
        for c in [inner, outer] {
            root.addSubview(c.scroll)
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: c.scroll.contentView, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.updateFades()
                self.window.refreshShadow()
                // 滚完（含惯性）露出来的卡算看过：你滚过后 0.7 秒内的位置变化都报给外壳（带你去看某张时程序滚的不算）
                if !self.autoScrolling && CACurrentMediaTime() - self.lastUserScroll < 0.7 { self.onEvent?(.userScrolled) }
                self.onScrolled?()
            })
            c.scroll.onUserScroll = { [weak self] in
                guard let self else { return }
                self.lastUserScroll = CACurrentMediaTime()
                self.onEvent?(.userScrolled)
            }
        }
        notice.onTap = { [weak self] in self?.onEvent?(.noticeTap) }
        inner.scroll.isHidden = true
        usedView.onOpen = { [weak self] id in self?.onEvent?(.openUsed(id: id)) }
        header.onMode = { [weak self] m in self?.onEvent?(.mode(m)) }
        spread.onCollapse = { [weak self] in self?.onEvent?(.mode(.pile)) }
        pileHeader.onSpread = { [weak self] in self?.onEvent?(.mode(.list)) }
        pileHeader.onMove = { [weak self] d in self?.onEvent?(.pileMove(d)) }
        pileHeader.onPick = { [weak self] i in
            guard let self, self.pileIDs.indices.contains(i) else { return }
            self.onEvent?(.pilePick(id: self.pileIDs[i]))
        }
        deckPile.setAccessibilityLabel("一摞要你拍板的")
        deckHeader.onSpread = { [weak self] in self?.onEvent?(.deckSpread(true)) }
        deckHeader.onLater = { [weak self] in self?.onEvent?(.deckLater) }
        deckHeader.onIgnore = { [weak self] in self?.onEvent?(.deckIgnore) }
        deckSpreadBlock.onCollapse = { [weak self] in self?.onEvent?(.deckSpread(false)) }
        processed.onUndo = { [weak self] id in self?.onEvent?(.deckUndo(id: id)) }
        processed.onRetry = { [weak self] id in self?.onEvent?(.deckRetry(id: id)) }
        processed.onFix = { [weak self] id in self?.onEvent?(.deckFix(id: id)) }
        processed.onOpen = { [weak self] id in self?.onEvent?(.deckRow(id: id)) }
        leftBehind.onBringBack = { [weak self] in self?.onEvent?(.bringBack) }
        // 三指滑动有手指落在卡片栏上时，并入全屏层那组触摸一起识别（见 TouchHub）
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    private var pileIDs: [String] = []

    /// 卡片夹（外壳给了 AgentRailModel.folder 时只放这一块）
    let folder = AgentFolderView()
    private(set) var isFolder = false
    private var folderFresh = false

    // MARK: 内容

    /// 按模型更新各块（还没排位置）；返回内容总高度（含栏头，不含窗口四周的边）
    @discardableResult
    func apply(_ m: AgentRailModel, animated: Bool) -> CGFloat {
        if let f = m.folder { return applyFolder(f, notes: m.notes, animated: animated) }
        if isFolder { leaveFolder() }
        let two = m.layout == .two
        let deckIDs = m.deck?.cards.map(\.id) ?? []
        let newTop = m.top.map(\.id) + deckIDs + m.results.map(\.id)
        let newUsed = m.used.map(\.id)
        // 一摞里刚拍了板的那张：记下原来的样子和位置，变成「处理过」里的一行之后飞过去
        let newRows = Set(m.processed?.rows.map(\.id) ?? [])
        if animated && !AgentShellStyle.reduceMotion {
            for id in newRows.subtracting(rowIDs) {
                guard let v = cardViews[id], v.isDescendant(of: outer.doc), v.frame.height > 0, let img = v.snapshotImage() else { continue }
                pendingRowFlies.append((id, img, v.convert(v.bounds, to: outer.doc)))
            }
        }
        rowIDs = newRows
        // 刚用完的决策卡：记下原来的样子和位置，换成「用过的」一行之后飞过去（减弱动态效果时那一行只绿一下）
        if AgentShellStyle.reduceMotion {
            pendingFlashes += newUsed.filter { topIDs.contains($0) && !newTop.contains($0) }
        } else if animated {
            for id in newUsed where topIDs.contains(id) && !newTop.contains(id) {
                guard let v = cardViews[id], v.superview === outer.doc, v.frame.height > 0,
                      let item = m.used.first(where: { $0.id == id }), item.dropped == nil, !item.stale,
                      let img = v.snapshotImage() else { continue }
                pendingFlies.append((id, img, v.frame))
            }
        }

        func card(_ e: AgentRailEntry, width: CGFloat) -> AICardView {
            let v: AICardView
            if let old = cardViews[e.id] { v = old } else { v = makeCardView(id: e.id); cardViews[e.id] = v }
            if v.width != width { v.width = width }
            if v.mode != e.mode { v.mode = e.mode }
            if v.previousRound != e.previousRound { v.previousRound = e.previousRound }
            if v.unseen != e.unseen { v.unseen = e.unseen }
            if v.ignorable != e.ignorable { v.ignorable = e.ignorable }
            v.update(card: e.card, state: e.state)
            return v
        }

        var outerNext: [NSView] = []
        var innerNext: [NSView] = []
        var place: [ObjectIdentifier: Int] = [:]
        var pileCard: AICardView?
        var deckCard: AICardView?
        for e in m.top { outerNext.append(card(e, width: Self.width)) }
        // 一摞要你拍板的：叠着（最上面那张 + 后面露边角）或摊开（全部整张）；下面是「处理过 N 件」
        if let d = m.deck, let first = d.cards.first {
            if d.spread {
                deckSpreadBlock.update(count: d.cards.count)
                outerNext.append(deckSpreadBlock)
                for e in d.cards { outerNext.append(card(e, width: Self.width)) }
                deckTopID = nil
            } else {
                let v = card(first, width: Self.width)
                deckCard = v
                // 换了最上面那张（拍了板翻走、稍后、忽略、撤销回来）：新的一张从扇形里升上来；旧的先拍下来（头上那行还没换字）
                if let old = deckTopID, old != first.id, deckPile.superview != nil, animated || AgentShellStyle.reduceMotion {
                    pendingRise = true
                    // 稍后 / 忽略：旧的那张掀开、塞回后面；撤销回来的（旧的还在一摞里、新的是刚撤销的）反着来；拍了板的飞进「处理过」，不留影子
                    deckDirection = deckIDs.contains(old) && !topIDs.contains(first.id) ? -1 : 1
                    deckGhost = newRows.contains(old) ? nil : deckPile.snapshotTop()
                }
                deckHeader.update(index: d.index, total: d.total, later: d.later, canDefer: d.canDefer, canIgnore: d.canIgnore)
                deckTopID = first.id
                deckPile.setCard(v, count: d.cards.count)
                outerNext.append(deckPile)
            }
        } else {
            deckTopID = nil
        }
        if let p = m.processed {
            processed.update(p)
            outerNext.append(processed)
            if let o = m.openRow {
                if rowID != o.id || rowView == nil {
                    rowView?.tearDown()
                    rowView?.removeFromSuperview()
                    let v = makeCardView(id: o.id)
                    v.collapsible = false
                    rowView = v
                    rowID = o.id
                }
                rowView?.mode = .readOnly
                rowView?.update(card: o.card, state: o.state)
                if let v = rowView { outerNext.append(v) }
            }
        }
        if m.processed == nil || m.openRow == nil {
            rowView?.tearDown()
            rowView?.removeFromSuperview()
            rowView = nil
            rowID = nil
        }
        switch m.layout {
        case .two:
            spread.update(count: m.results.count, side: side)
            outerNext.append(spread)
            for e in m.results { innerNext.append(card(e, width: Self.innerWidth)) }
            pileIDs = []
        case .pile(let i):
            let k = min(max(0, i), m.results.count - 1)
            let e = m.results[k]
            let v = card(e, width: Self.width)
            pileCard = v
            pileIDs = m.results.map(\.id)
            // 换了最上面那张：旧的那张滑出去塞回后面、新的从扇形里升上来（第一次摞起时不动）；旧的先拍下来（头上那行还没换字）
            if let old = pileTopID, old != e.id, pile.superview != nil, animated || AgentShellStyle.reduceMotion {
                let oi = m.results.firstIndex { $0.id == old }
                pendingFlip = (oi.map { k > $0 } ?? true) ? 1 : -1
                flipGhost = pile.snapshotTop()
            }
            pileHeader.update(index: k, count: m.results.count, unseen: m.results.map { m.unseen.contains($0.id) })
            pileTopID = e.id
            pile.setCard(v, count: m.results.count)
            outerNext.append(pile)
        case .list:
            for e in m.results { outerNext.append(card(e, width: Self.width)) }
            pileIDs = []
        }
        if pileCard == nil { pileTopID = nil }
        // 摞里那张：标题上面多一行「摞着 i / n」/「要你拍板 i / n」，不能单独收起；别的卡复原
        for (_, v) in cardViews where v !== pileCard && v !== deckCard {
            if v.headerAccessory != nil { v.headerAccessory = nil }
            if !v.collapsible { v.collapsible = true }
        }
        if let v = pileCard {
            if v.headerAccessory !== pileHeader { v.headerAccessory = pileHeader }
            if v.collapsible { v.collapsible = false }
        }
        if let v = deckCard {
            if v.headerAccessory !== deckHeader { v.headerAccessory = deckHeader }
            if v.collapsible { v.collapsible = false }
        }
        if pileCard == nil { pile.setCard(nil, count: 0) }
        if deckCard == nil { deckPile.setCard(nil, count: 0) }

        // 留在上一轮的几张：跟在结果卡后面（两列时在外面那列）、「用过的」前面
        if let lb = m.leftBehind {
            leftBehind.update(lb)
            outerNext.append(leftBehind)
        }
        if !m.used.isEmpty {
            usedView.update(items: m.used)
            usedView.openID = m.openUsed?.id
            outerNext.append(usedView)
        }
        if let o = m.openUsed {
            if openID != o.id || openView == nil {
                openView?.tearDown()
                openView?.removeFromSuperview()
                let v = makeCardView(id: o.id)
                v.collapsible = false
                openView = v
                openID = o.id
            }
            // 照外壳给的来：一般是只读；忽略了 / 关掉了的点开照样能按，标题那行有「放回去」
            // （以前这里一律只读：外壳说能按也按不了，「放回去」也出不来）
            openView?.mode = o.mode
            openView?.ignorable = o.ignorable
            openView?.update(card: o.card, state: o.state)
            if let v = openView { outerNext.append(v) }
        } else {
            openView?.tearDown()
            openView?.removeFromSuperview()
            openView = nil
            openID = nil
        }
        // 卡片下面的标注：跟在它那张卡后面（摞着的跟在那一摞后面）；卡片不在栏里的单独排在「用过的」前面
        var liveNotes = Set<String>()
        for n in m.notes {
            liveNotes.insert(n.id)
            let nb: AgentCardNoteBlock
            if let old = noteViews[n.id] { nb = old } else { nb = makeNoteBlock(id: n.id); noteViews[n.id] = nb }
            func host(_ list: [NSView]) -> Int? {
                if let v = cardViews[n.id], let i = list.firstIndex(where: { $0 === v }) { return i }
                if pileCard != nil, pileTopID == n.id, let i = list.firstIndex(where: { $0 === pile }) { return i }
                if deckCard != nil, deckTopID == n.id, let i = list.firstIndex(where: { $0 === deckPile }) { return i }
                return nil
            }
            if let i = host(innerNext) {
                nb.update(n, orphan: false)
                innerNext.insert(nb, at: i + 1)
            } else if let i = host(outerNext) {
                nb.update(n, orphan: false)
                outerNext.insert(nb, at: i + 1)
            } else {
                nb.update(n, orphan: true)
                outerNext.insert(nb, at: outerNext.firstIndex(where: { $0 === usedView }) ?? outerNext.count)
            }
        }
        for (id, v) in noteViews where !liveNotes.contains(id) {
            v.removeFromSuperview()
            noteViews[id] = nil
        }

        let keep = Set(newTop)
        for (id, v) in cardViews where !keep.contains(id) {
            v.tearDown()          // 用过的、撤回的、换掉的：画布的网页进程停掉（飞走的截图上面已经拍好了）
            v.removeFromSuperview()
            cardViews[id] = nil
        }
        for b in outerNext { place[ObjectIdentifier(b)] = 0 }
        for b in innerNext { place[ObjectIdentifier(b)] = 1 }
        if let p = pileCard { place[ObjectIdentifier(p)] = 2 }
        if let p = deckCard { place[ObjectIdentifier(p)] = 3 }

        // 先摘掉不在原处的，再放上去（卡片在两列 / 摞之间换地方时会换父视图）
        for b in outer.blocks where !outerNext.contains(where: { $0 === b }) && b.superview === outer.doc { b.removeFromSuperview() }
        for b in inner.blocks where !innerNext.contains(where: { $0 === b }) && b.superview === inner.doc { b.removeFromSuperview() }
        for b in outerNext where b.superview !== outer.doc { outer.doc.addSubview(b) }
        for b in innerNext where b.superview !== inner.doc { inner.doc.addSubview(b) }
        if animated {
            for b in outerNext + innerNext where placeOf[ObjectIdentifier(b)] != place[ObjectIdentifier(b)] {
                (place[ObjectIdentifier(b)] == 1 ? inner : outer).fresh.insert(ObjectIdentifier(b))
            }
        }
        placeOf = place
        outer.blocks = outerNext
        inner.blocks = innerNext
        if two != isTwo {
            isTwo = two
            inner.scroll.isHidden = !two
            if !two { inner.scroll.contentView.scroll(to: .zero) }
        }

        if let h = m.header {
            header.update(h)
            if header.superview == nil {
                root.addSubview(header)          // 在两个滚动区上面
                if animated { headerFresh = true }
            }
            hasHeader = true
        } else {
            header.removeFromSuperview()
            hasHeader = false
        }
        if let n = m.notice {
            notice.update(n)
            if notice.superview == nil {
                root.addSubview(notice)          // 在两个滚动区上面，不跟着滚
                if animated { noticeFresh = true }
            }
            hasNotice = true
        } else {
            notice.removeFromSuperview()
            hasNotice = false
        }
        topIDs = newTop
        usedIDs = newUsed
        isEmpty = m.isEmpty
        return contentHeight
    }

    private var headerFresh = false
    private var noticeFresh = false

    /// 卡片夹：两列滚动区清空，只放卡片夹这一块；阅读区里那张卡在这里做好（事件照常从 makeCardView 报出去）
    private func applyFolder(_ f: AgentFolderModel, notes: [AgentRailNote], animated: Bool) -> CGFloat {
        if !isFolder {
            isFolder = true
            for b in outer.blocks + inner.blocks { b.removeFromSuperview() }
            outer.blocks = []
            inner.blocks = []
            isTwo = false
            inner.scroll.isHidden = true
            header.removeFromSuperview()
            notice.removeFromSuperview()
            hasHeader = false
            hasNotice = false
            for v in noteViews.values { v.removeFromSuperview() }
            noteViews = [:]
            for v in [rowView, openView].compactMap({ $0 }) { v.tearDown(); v.removeFromSuperview() }
            rowView = nil; rowID = nil; openView = nil; openID = nil
            for v in cardViews.values { v.tearDown(); v.removeFromSuperview() }
            cardViews = [:]
            pile.setCard(nil, count: 0)
            deckPile.setCard(nil, count: 0)
            pileTopID = nil; deckTopID = nil; pileIDs = []; rowIDs = []
            placeOf = [:]; targetFrames = [:]
            folder.onEvent = { [weak self] e in self?.onEvent?(.folder(e)) }
        }
        var reading: AICardView?
        if let e = f.reading {
            let v: AICardView
            if let old = cardViews[e.id] { v = old } else {
                v = makeCardView(id: e.id)
                v.chromeless = true
                v.collapsible = false
                v.keepsWithdrawn = true
                cardViews[e.id] = v
            }
            if v.width != AgentFolderView.readWidth { v.width = AgentFolderView.readWidth }
            if v.mode != e.mode { v.mode = e.mode }
            if v.previousRound != e.previousRound { v.previousRound = e.previousRound }
            if v.unseen { v.unseen = false }
            if v.ignorable != e.ignorable { v.ignorable = e.ignorable }
            v.update(card: e.card, state: e.state)
            reading = v
        }
        for (id, v) in cardViews where v !== reading {
            v.tearDown()
            v.removeFromSuperview()
            cardViews[id] = nil
        }
        // 卡片下面的标注：点开的那张的跟在它下面，别的卡的（没点开着）开头写卡片标题、排在后面
        var blocks: [AgentCardNoteBlock] = []
        var liveNotes = Set<String>()
        for n in notes.sorted(by: { a, _ in a.id == f.reading?.id }) {
            liveNotes.insert(n.id)
            let nb: AgentCardNoteBlock
            if let old = noteViews[n.id] { nb = old } else { nb = makeNoteBlock(id: n.id); noteViews[n.id] = nb }
            nb.update(n, orphan: n.id != f.reading?.id)
            blocks.append(nb)
        }
        for (id, v) in noteViews where !liveNotes.contains(id) {
            v.removeFromSuperview()
            noteViews[id] = nil
        }
        folder.side = side
        folder.update(f, card: reading, notes: blocks)
        if folder.superview == nil {
            root.addSubview(folder)
            if animated { folderFresh = true }
        }
        topIDs = f.reading.map { [$0.id] } ?? []
        usedIDs = []
        isEmpty = f.isEmpty
        return contentHeight
    }

    /// 从卡片夹换回原来的卡片栏（开着的卡片不会换；测试里会）
    private func leaveFolder() {
        isFolder = false
        for v in cardViews.values { v.tearDown(); v.removeFromSuperview() }
        cardViews = [:]
        for v in noteViews.values { v.removeFromSuperview() }
        noteViews = [:]
        folder.update(AgentFolderModel(), card: nil, notes: [])
        folder.removeFromSuperview()
    }

    private func makeCardView(id: String) -> AICardView {
        let v = AICardView(width: Self.width)
        v.onAction = { [weak self] key, a in self?.onEvent?(.action(id: id, key: key, action: a)) }
        v.onSelectOption = { [weak self] i in self?.onEvent?(.select(id: id, option: i)) }
        v.onReopen = { [weak self] in self?.onEvent?(.reopen(id: id)) }
        v.onNoneHint = { [weak self] in self?.onEvent?(.noneHint(id: id)) }
        v.onToggleCollapse = { [weak self] in self?.onEvent?(.toggleCollapse(id: id)) }
        v.onIgnore = { [weak self] in self?.onEvent?(.ignore(id: id)) }
        v.onTone = { [weak self] i in self?.onEvent?(.tone(id: id, index: i)) }
        v.onLongPress = { [weak self] in self?.onEvent?(.longPress(id: id)) }
        v.onComment = { [weak self] in self?.onEvent?(.longPress(id: id)) }       // 看得见的「说一下」= 长按：在卡片下面写标注
        v.onHeightChange = { [weak self] in self?.onEvent?(.heightChanged) }
        v.onTouch = { [weak self] in self?.onEvent?(.touched(id: id)) }
        v.onHover = { [weak self] inside in self?.onEvent?(.hover(id: id, inside: inside)) }
        v.onApplyPending = { [weak self] in self?.onEvent?(.applyPending(id: id)) }
        v.onFix = { [weak self] in self?.onEvent?(.fix(id: id)) }
        v.onPointerMove = { [weak self] in self?.onEvent?(.pointerMoved(id: id)) }
        v.onCanvas = { [weak self] e in self?.onEvent?(.canvas(id: id, event: e)) }
        return v
    }

    private func makeNoteBlock(id: String) -> AgentCardNoteBlock {
        let b = AgentCardNoteBlock()
        b.onEvent = { [weak self] e in self?.onEvent?(.note(id: id, event: e)) }
        return b
    }

    /// 标注的输入框拿到键盘、滚到看得见（外壳排完位置后调）
    func focusNote(_ id: String) {
        guard let b = noteViews[id], b.superview != nil else { return }
        b.scrollToVisible(b.bounds.insetBy(dx: 0, dy: -12))
        b.focus()
    }
    /// 标注那一块（测试用）
    func noteView(for id: String) -> AgentCardNoteBlock? { noteViews[id] }
    /// 现在有标注输入框在打字
    var isEditingNote: Bool { noteViews.values.contains { $0.isEditingText } }

    /// 关卡片：所有画布停掉（网页进程关掉）
    func tearDownCanvases() {
        for v in cardViews.values { v.tearDown() }
        rowView?.tearDown()
        openView?.tearDown()
    }

    /// 某张卡里的画布（只读点开看的也算；放大用）
    func canvasView(for id: String) -> AICanvasView? {
        cardViews[id]?.canvasView ?? (openID == id ? openView?.canvasView : nil) ?? (rowID == id ? rowView?.canvasView : nil)
    }

    static func blockHeight(_ b: NSView, width w: CGFloat) -> CGFloat {
        if let c = b as? AICardView { return c.height(forWidth: w) }
        if let p = b as? AgentPileView { return p.height(forWidth: w) }
        if let g = b as? AIGlassBlock { return g.fittingHeight(forWidth: w) }
        return b.fittingSize.height
    }

    /// 栏头 + 两列里高的那列 + 底边那条
    var contentHeight: CGFloat {
        if isFolder { return folder.wantedHeight }
        let body = max(outer.contentHeight, isTwo ? inner.contentHeight : 0)
        var h = body
        if hasHeader { h = Self.headerHeight + (body > 0 ? Self.gap + body : 0) }
        if hasNotice { h += (h > 0 ? Self.gap : 0) + Self.noticeHeight }
        return h
    }

    /// 现在的总宽度（一列 380 / 两列 728）
    var currentWidth: CGFloat { isFolder ? folder.wantedWidth : isTwo ? Self.twoWidth : Self.width }

    // MARK: 位置

    /// x：卡片栏左边（CG，两列时是整个两列的左边）；top：顶边（和问题胶囊顶边对齐）；height：能用的高度（放不下就滚动）
    func layout(x: CGFloat, top: CGFloat, height: CGFloat, animated: Bool) {
        layoutGen += 1
        let gen = layoutGen
        let m = Self.margin
        let W = currentWidth
        let frameCG = CGRect(x: x - m.left, y: top - m.top, width: W + m.left + m.right, height: height + m.top + m.bottom)
        let anim = animated && !AgentShellStyle.reduceMotion
        // 变矮时窗口先不缩（透明的，看不见），等块动完再缩：往上挪的块、收起的卡在动的时候不会被窗口底边裁掉
        var shownCG = frameCG
        if anim && window.isVisible {
            let old = ScreenGeometry.toCG(window.frame)
            if abs(old.minX - frameCG.minX) < 0.5 && abs(old.width - frameCG.width) < 0.5 { shownCG = old.union(frameCG) }
        }
        let off = frameCG.minY - shownCG.minY        // 真正的顶边在临时大框里往下多少（翻转坐标）
        let nsFrame = ScreenGeometry.toNS(shownCG)
        if window.frame != nsFrame { window.setFrame(nsFrame, display: false) }
        root.frame = NSRect(origin: .zero, size: nsFrame.size)
        // 减弱动态效果：位置照样跳到位，新出来的块 150ms 淡入（appear 自己按减弱动态效果换成淡入）
        let fade = animated && AgentShellStyle.reduceMotion
        if isFolder {
            // 卡片夹：就一块。只变高矮时带动画；变宽（点开 / 收起阅读区）时窗口和这一块一步到位，清单在屏幕上不动，阅读区自己淡入
            let f = NSRect(x: m.left, y: off + m.top, width: W, height: height)
            if anim && !folderFresh && folder.frame.width > 0 && abs(folder.frame.width - W) < 0.5 && folder.frame != f {
                AIMotion.animateFrame(folder, to: f)
            } else {
                folder.frame = f
            }
            if folderFresh && (anim || fade) { AgentShellStyle.appear(folder) }
            folderFresh = false
            window.refreshShadow(settle: anim ? AIMotion.resize + 0.08 : 0)
            if shownCG != frameCG {
                DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.resize + 0.04) { [weak self] in
                    guard let self, self.layoutGen == gen, self.window.isVisible else { return }
                    self.layout(x: x, top: top, height: height, animated: false)
                }
            }
            return
        }
        let hh: CGFloat = hasHeader ? Self.headerHeight + Self.gap : 0
        if hasHeader {
            header.frame = NSRect(x: m.left, y: off + m.top, width: W, height: Self.headerHeight)
            if headerFresh && (anim || fade) { AgentShellStyle.appear(header) }
        }
        headerFresh = false
        // 底边那条：贴着（真正的）窗口底边（留出下面的边），不跟着滚
        let nh: CGFloat = hasNotice ? Self.noticeHeight + Self.gap : 0
        if hasNotice {
            let f = NSRect(x: m.left, y: off + frameCG.height - m.bottom - Self.noticeHeight, width: W, height: Self.noticeHeight)
            if anim && !noticeFresh && notice.frame.width > 0 && notice.frame != f {
                AIMotion.animateFrame(notice, to: f)
            } else {
                notice.frame = f
            }
            if noticeFresh && (anim || fade) { AgentShellStyle.appear(notice) }
        }
        noticeFresh = false
        // 滚动区：从栏头下面到底边那条上面；没有底边那条时到临时大框的底
        let bodyTop = off + hh
        let bodyBottom = hasNotice ? off + frameCG.height - nh : shownCG.height
        // 两列：放右边时里面那列在左（挨着中间一列），放左边时在右
        var outerX: CGFloat = 0, innerX: CGFloat = 0
        if isTwo {
            if side == .right { innerX = 0; outerX = Self.innerWidth + Self.columnGap }
            else { outerX = 0; innerX = Self.width + Self.columnGap }
        }
        layoutColumn(outer, x: outerX, bodyTop: bodyTop, bodyBottom: bodyBottom, animated: anim, fade: fade, delay: 0)
        if isTwo { layoutColumn(inner, x: innerX, bodyTop: bodyTop, bodyBottom: bodyBottom, animated: anim, fade: fade, delay: 0.1) }
        updateFades()
        runFlies()
        // 翻页：旧的那张滑出去塞回后面，新的从扇形里升上来（AgentPileView.flip）
        if let d = pendingFlip {
            pendingFlip = nil
            if pile.card != nil { pile.flip(direction: d, from: flipGhost) }
            flipGhost = nil
        }
        if pendingRise {
            pendingRise = false
            if deckPile.card != nil { deckPile.flip(direction: deckDirection, from: deckGhost) }
            deckGhost = nil
        }
        window.refreshShadow(settle: anim ? AIMotion.resize + 0.08 : 0)
        // 动完把窗口缩回真正的大小
        if shownCG != frameCG {
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.resize + 0.04) { [weak self] in
                guard let self, self.layoutGen == gen, self.window.isVisible else { return }
                self.layout(x: x, top: top, height: height, animated: false)
            }
        }
    }
    private var layoutGen = 0

    private func layoutColumn(_ c: AgentRailColumn, x: CGFloat, bodyTop: CGFloat, bodyBottom: CGFloat,
                              animated anim: Bool, fade: Bool = false, delay: CFTimeInterval) {
        let m = Self.margin
        let w = c.width
        let sf = NSRect(x: x, y: bodyTop, width: w + m.left + m.right, height: max(0, bodyBottom - bodyTop))
        c.scroll.frame = sf
        // 文档：上下留出窗口的边（块上面的光、下面的阴影），左右也是
        let docH = max(c.contentHeight + m.top + m.bottom, sf.height)
        c.doc.frame = NSRect(x: 0, y: 0, width: sf.width, height: docH)
        var y = m.top
        for b in c.blocks {
            let h = Self.blockHeight(b, width: w)
            let f = NSRect(x: m.left, y: y, width: w, height: h)
            targetFrames[ObjectIdentifier(b)] = f
            let isFresh = c.fresh.remove(ObjectIdentifier(b)) != nil
            if anim && !isFresh && b.frame.width > 0 && b.frame != f {
                // 高度 / 位置变化：340ms ease-out（玻璃跟着一起长高 / 变矮，见 AIMotion.animateFrame）
                AIMotion.animateFrame(b, to: f)
            } else {
                b.frame = f
            }
            if isFresh && (anim || fade) { AgentShellStyle.appear(b, delay: anim ? delay : 0) }
            y += h + Self.gap
        }
        c.fresh.removeAll()
        // 滚动位置不超出内容
        let maxY = max(0, docH - c.scroll.contentView.bounds.height)
        if c.scroll.contentView.bounds.minY > maxY {
            c.scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            c.scroll.reflectScrolledClipView(c.scroll.contentView)
        }
    }

    /// 决策卡飞进「用过的」
    private func runFlies() {
        let flashes = pendingFlashes
        pendingFlashes = []
        if !flashes.isEmpty { usedView.layoutSubtreeIfNeeded(); flashes.forEach { usedView.flashRow($0) } }
        var flies: [(id: String, image: NSImage, from: NSRect, target: NSRect, used: Bool)] = []
        let doc = outer.doc
        for f in pendingFlies {
            usedView.layoutSubtreeIfNeeded()
            guard let row = usedView.rowRect(for: f.id) else { continue }
            flies.append((f.id, f.image, f.from, doc.convert(row, from: usedView), true))
        }
        pendingFlies = []
        // 一摞里拍了板的那张飞进「处理过」里它那一行
        for f in pendingRowFlies {
            processed.layoutSubtreeIfNeeded()
            guard processed.superview === doc, let row = processed.rowRect(for: f.id) else { continue }
            flies.append((f.id, f.image, f.from, doc.convert(row, from: processed), false))
        }
        pendingRowFlies = []
        for f in flies {
            let target = f.target
            // 照稿里：整张按宽度等比缩小（k = 行宽 / 卡宽），框跟着缩到那一行的高度、超出的裁掉，边飞边变淡
            let box = AgentShellFlipped(frame: f.from)
            box.wantsLayer = true
            box.layer?.masksToBounds = true
            box.layer?.cornerRadius = 16
            let iv = NSImageView(frame: NSRect(origin: .zero, size: f.from.size))
            iv.image = f.image
            iv.imageScaling = .scaleAxesIndependently
            box.addSubview(iv)
            doc.addSubview(box)
            let k = target.width / max(1, f.from.width)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.morph
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)     // 照稿里飞进「用过的」：缩小着落进那一行，不回弹
                ctx.allowsImplicitAnimation = true
                box.animator().frame = target
                iv.animator().frame = NSRect(x: 0, y: 0, width: target.width, height: f.from.height * k)
                box.animator().alphaValue = 0.15
            }, completionHandler: { [weak self] in
                box.removeFromSuperview()
                if f.used { self?.usedView.flashRow(f.id) }
                self?.window.refreshShadow()
            })
            // 兜底：显示器休眠时动画不推进
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                box.removeFromSuperview()
                self?.window.refreshShadow()
            }
        }
    }

    // MARK: 边缘虚化

    func updateFades() {
        AgentRail.applyFades(outer.blocks, in: outer.scroll, padTop: Self.margin.top, padBottom: Self.margin.bottom)
        if isTwo { AgentRail.applyFades(inner.blocks, in: inner.scroll, padTop: Self.margin.top, padBottom: Self.margin.bottom) }
    }

    /// 滚动区里每块的边缘虚化：能滚时，上面还有内容就顶边渐隐（18pt），下面还有就底边渐隐（34pt）；pad 是上下留白（完全透明）
    static func applyFades(_ blocks: [NSView], in scroll: NSScrollView, padTop: CGFloat, padBottom: CGFloat) {
        guard let doc = scroll.documentView else { return }
        let vis = scroll.contentView.bounds
        let scrollable = doc.frame.height > vis.height + 1
        let s = vis.minY + padTop, e = vis.maxY - padBottom
        let ft: CGFloat = vis.minY > 1 ? 18 : 0
        let fb: CGFloat = vis.maxY < doc.frame.height - 1 ? 34 : 0
        for b in blocks {
            let f = b.frame
            var fade: AIBlockFade?
            if scrollable && f.height > 0 && !(f.minY >= s + ft - 0.5 && f.maxY <= e - fb + 0.5) {
                fade = AIBlockFade(start: s - f.minY, end: e - f.minY, topLen: ft, bottomLen: fb)
            }
            if let g = b as? AIGlassBlock { g.fade = fade } else if let p = b as? AgentPileView { p.fade = fade }
        }
    }

    // MARK: 命中

    /// 看得见的各块（CG）：块之间的缝、四周的空白不算；一摞算上后面露出来的边角
    func blockRectsCG() -> [CGRect] {
        guard window.isVisible, !isEmpty else { return [] }
        if isFolder {
            // 清单、详情各一块：两块之间的缝、矮的那块下面不算卡片
            guard folder.superview != nil else { return [] }
            return folder.blockRects.map { ScreenGeometry.toCG(window.convertToScreen($0)) }
        }
        var out: [CGRect] = []
        if hasHeader, header.superview != nil {
            out.append(ScreenGeometry.toCG(window.convertToScreen(header.convert(header.bounds, to: nil))))
        }
        if hasNotice, notice.superview != nil {
            out.append(ScreenGeometry.toCG(window.convertToScreen(notice.convert(notice.bounds, to: nil))))
        }
        for c in isTwo ? [outer, inner] : [outer] {
            let vis = c.scroll.contentView.bounds
            let box = NSRect(x: vis.minX, y: vis.minY + Self.margin.top, width: vis.width,
                             height: max(0, vis.height - Self.margin.top - Self.margin.bottom))
            for b in c.blocks {
                let shown = (b as? AgentPileView).map { $0.convert($0.drawnRect, to: c.doc) } ?? b.frame
                let r = shown.intersection(box)
                guard !r.isNull, r.height > 1 else { continue }
                out.append(ScreenGeometry.toCG(window.convertToScreen(c.doc.convert(r, to: nil))))
            }
        }
        return out
    }

    /// 点（CG）下的卡片（长按引用用）：两列、摞里那张都算
    func cardView(at p: CGPoint) -> AICardView? {
        guard window.isVisible else { return nil }
        let wp = window.convertPoint(fromScreen: ScreenGeometry.toNS(p))
        guard let hit = root.hitTest(wp) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if let c = cur as? AICardView { return c === openView || c === rowView ? nil : c }
            v = cur.superview
        }
        return nil
    }

    func windowPoint(_ p: CGPoint) -> NSPoint { window.convertPoint(fromScreen: ScreenGeometry.toNS(p)) }

    /// 测试 / 外壳用：某张卡的视图
    func view(for id: String) -> AICardView? { cardViews[id] }
    var openCardView: AICardView? { openView }
    /// 「处理过」里点开看的那张原卡（只读）
    var rowCardView: AICardView? { rowView }
    /// 模型里的顺序（决策卡 + 结果卡；摞起时没显示的也在）
    var orderedIDs: [String] { topIDs }
    var usedOrder: [String] { usedIDs }
    /// 外面那列 / 里面那列现在的块（测试用）
    var outerBlocks: [NSView] { outer.blocks }
    var innerBlocks: [NSView] { inner.blocks }
    var outerScroll: NSScrollView { outer.scroll }
    var innerScroll: NSScrollView { inner.scroll }

    // MARK: 露没露出来、带你去看

    /// 某张卡现在在卡片栏里的样子：nil = 不在（摞在下面、没有这张、卡片栏没显示）；
    /// visible = 在滚动区里露出 ≥ 60pt（或它的 60%）；above = 在看得见的范围上面（底边那条的箭头朝上）；collapsed = 收成了一行
    func shown(_ id: String) -> (visible: Bool, above: Bool, collapsed: Bool)? {
        // 卡片夹：只有阅读区里正读的那张算露在眼前；清单里的一行不算看过
        if isFolder { return window.isVisible && window.alphaValue > 0.01 && folder.readingID == id && cardViews[id] != nil ? (true, false, false) : nil }
        guard window.isVisible, window.alphaValue > 0.01, let v = cardViews[id], let (block, c) = placed(v) else { return nil }
        let vis = c.scroll.contentView.bounds
        let lo = vis.minY + Self.margin.top, hi = vis.maxY - Self.margin.bottom
        var f = target(block)
        if block === pile || block === deckPile {
            f = NSRect(x: f.minX, y: f.minY + AgentPileView.padTop, width: f.width, height: max(0, f.height - AgentPileView.padTop - AgentPileView.padBottom))
        }
        let overlap = min(f.maxY, hi) - max(f.minY, lo)
        let visible = f.height > 0 && overlap >= min(60, f.height * 0.6)
        return (visible, !visible && f.midY < lo, v.mode == .collapsed)
    }

    /// 卡片视图在哪一列、以哪一块排着（摞里只有最上面那张算，块是整摞）
    private func placed(_ v: AICardView) -> (NSView, AgentRailColumn)? {
        if isFolder { return nil }
        if v.superview === pile { return pile.card === v && pile.superview === outer.doc ? (pile, outer) : nil }
        if v.superview === deckPile { return deckPile.card === v && deckPile.superview === outer.doc ? (deckPile, outer) : nil }
        if v.superview === outer.doc { return (v, outer) }
        if isTwo && v.superview === inner.doc { return (v, inner) }
        return nil
    }

    /// 滚到这张（已经整张看得见就不动）：在上面 → 顶边对齐（让开渐隐）；在下面 → 放得下就底边对齐，放不下顶边对齐。返回有没有滚
    @discardableResult
    func reveal(_ id: String, animated: Bool) -> Bool {
        guard let v = cardViews[id], let (block, c) = placed(v) else { return false }
        let clip = c.scroll.contentView
        let vis = clip.bounds
        let m = Self.margin
        let fadeTop: CGFloat = 18, fadeBottom: CGFloat = 34
        let f = target(block)
        let lo = vis.minY + m.top, hi = vis.maxY - m.bottom
        let room = hi - lo
        var y = vis.minY
        if f.minY < lo + (vis.minY > 1 ? fadeTop : 0) { y = f.minY - m.top - fadeTop }
        else if f.maxY > hi { y = f.height + fadeTop + fadeBottom <= room ? f.maxY + m.bottom + fadeBottom - vis.height : f.minY - m.top - fadeTop }
        let maxY = max(0, c.doc.frame.height - vis.height)
        y = min(max(0, y), maxY)
        guard abs(y - vis.minY) > 0.5 else { return false }
        autoScrolling = true
        if animated && !AgentShellStyle.reduceMotion {
            var done = false
            let finish = { [weak self] in
                guard !done else { return }
                done = true
                if abs(clip.bounds.minY - y) > 0.5 { clip.scroll(to: NSPoint(x: vis.minX, y: y)) }
                c.scroll.reflectScrolledClipView(clip)
                self?.autoScrolling = false
                self?.onScrolled?()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.switchSlow
                ctx.timingFunction = AIMotion.easeOut
                clip.animator().setBoundsOrigin(NSPoint(x: vis.minX, y: y))
            } completionHandler: { finish() }
            // 兜底：显示器休眠时动画不推进、回调不来 —— 直接滚到位（不然亮一下、算看过都不发生）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { finish() }
        } else {
            clip.scroll(to: NSPoint(x: vis.minX, y: y))
            c.scroll.reflectScrolledClipView(clip)
            autoScrolling = false
        }
        return true
    }

    /// 某张卡（摞里的是整摞）排在它那列文档里的哪儿（翻转坐标；不在栏里时 nil）
    func blockFrame(_ id: String) -> NSRect? {
        guard let v = cardViews[id], let (block, _) = placed(v) else { return nil }
        return target(block)
    }

    /// 亮一下（蓝色描边 + 光晕，1.5 秒淡掉）：摞里那张亮整摞最上面那张
    func flash(_ id: String) {
        cardViews[id]?.flash(AgentShellStyle.rgb(0x3fb0ff))
    }

    // MARK: 放哪边（照审阅页 railFit）

    /// left：中间一列左边（CG）；fingerX：手指的位置；sticky：上次放的那边；setting：设置（auto / left / right）；
    /// shift：能不能把整张卡往里挪（用户拖过的不挪）；railWidth：卡片栏宽度。返回放哪边、中间一列挪到哪
    static func fit(visible vis: CGRect, left: CGFloat, column: CGFloat, fingerX: CGFloat?, sticky: Side?, setting: String,
                    shift: Bool, railWidth: CGFloat = AgentRail.width) -> (side: Side, left: CGFloat) {
        let need = railWidth + 10, m: CGFloat = 12
        func fits(_ s: Side, _ l: CGFloat) -> Bool { s == .right ? l + column + need <= vis.maxX - m : l - need >= vis.minX + m }
        let want: Side
        switch setting {
        case "left": want = .left
        case "right": want = .right
        default: want = sticky ?? ((fingerX.map { $0 > left + column / 2 } ?? false) ? .left : .right)
        }
        let other: Side = want == .right ? .left : .right
        let l2 = want == .right ? vis.maxX - m - need - column : vis.minX + m + need
        let ok2 = l2 >= vis.minX + m && l2 + column <= vis.maxX - m
        if fits(want, left) { return (want, left) }
        if shift && ok2 && abs(l2 - left) <= 140 { return (want, l2) }
        if fits(other, left) { return (other, left) }
        if shift && ok2 { return (want, l2) }
        return (vis.maxX - left - column >= left - vis.minX ? .right : .left, left)
    }

    /// 两列放得下吗（中间一列 + 间距 + 728）
    static func twoRoom(visible vis: CGRect, column: CGFloat) -> Bool {
        vis.width - 24 >= column + 10 + twoWidth
    }

    func setSide(_ s: Side) { side = s }
}

// MARK: - 一列（滚动区 + 文档 + 块）

private final class AgentRailColumn {
    let width: CGFloat
    let scroll = AgentRailScrollView()
    let doc = AgentRailDoc()
    var blocks: [NSView] = []
    var fresh: Set<ObjectIdentifier> = []

    init(width: CGFloat) {
        self.width = width
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .automatic
        scroll.documentView = doc
        scroll.contentView.postsBoundsChangedNotifications = true
    }

    var contentHeight: CGFloat {
        guard !blocks.isEmpty else { return 0 }
        return blocks.reduce(CGFloat(0)) { $0 + AgentRail.blockHeight($1, width: width) } + CGFloat(blocks.count - 1) * AgentRail.gap
    }
}

/// 空白处不接点击的滚动区 / 文档：两列的滚动区左右各留了光晕的边，会互相盖住一点
final class AgentRailScrollView: NSScrollView {
    /// 你在滚（滚轮 / 触控板 / 随航转来的滚动事件，含惯性）
    var onUserScroll: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self || v === contentView ? nil : v
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onUserScroll?()
    }
}

final class AgentRailDoc: AgentShellFlipped {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }
}

// MARK: - 栏头：卡片 N · ● k 件等你 · 摊开 / 收起 / 摞起

final class AgentRailHeaderBlock: AIGlassBlock {
    var onMode: ((AgentRailModel.Mode) -> Void)?
    private(set) var model: AgentRailModel.Header?
    private let countText = AgentShellText()
    private let waitDot = AgentShellFlipped()
    private let waitText = AgentShellText()
    private let seg = AgentShellFlipped()
    private var segs: [(mode: AgentRailModel.Mode, tap: AgentShellTap, text: AgentShellText)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in AgentRail.headerHeight }
        contentView.addSubview(countText)
        waitDot.wantsLayer = true
        waitDot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.cornerRadius = 3
        waitDot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.shadowOpacity = 0.9
        waitDot.layer?.shadowRadius = 4
        waitDot.layer?.shadowOffset = .zero
        contentView.addSubview(waitDot)
        contentView.addSubview(waitText)
        seg.wantsLayer = true
        seg.layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        seg.layer?.cornerCurve = .continuous
        contentView.addSubview(seg)
        for m in AgentRailModel.Mode.allCases {
            let t = AgentShellTap(label: m.title)
            let tx = AgentShellText()
            t.addSubview(tx)
            t.hoverColor = nil
            t.pressColor = NSColor(white: 1, alpha: 0.1)
            t.onPress = { [weak self] in self?.onMode?(m) }
            seg.addSubview(t)
            segs.append((m, t, tx))
        }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("卡片栏")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: AgentRail.headerHeight)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ h: AgentRailModel.Header) {
        guard h != model else { return }
        model = h
        let c = NSMutableAttributedString(attributedString: AgentShellStyle.text("卡片 ", AgentShellStyle.font(12), AgentShellStyle.t3))
        c.append(AgentShellStyle.text("\(h.count)", .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), AgentShellStyle.t1))
        countText.text = c
        waitText.text = AgentShellStyle.text("\(h.waiting) 件等你", AgentShellStyle.font(12), AgentShellStyle.amber)
        waitDot.isHidden = h.waiting == 0
        waitText.isHidden = h.waiting == 0
        for s in segs {
            let on = s.mode == h.mode
            s.text.text = AgentShellStyle.text(s.mode.title, AgentShellStyle.font(12), on ? AgentShellStyle.t1 : AgentShellStyle.t2)
            s.tap.baseColor = on ? NSColor(white: 1, alpha: 0.17) : .clear
            s.tap.setAccessibilityValue(on ? "当前" : nil)
            s.tap.setAccessibilitySelected(on)
        }
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        let cs = countText.naturalSize
        countText.frame = NSRect(x: 14, y: floor((b.height - cs.height) / 2), width: cs.width, height: cs.height)
        let ws = waitText.naturalSize
        let wx = countText.frame.maxX + 10
        waitDot.frame = NSRect(x: wx, y: floor(b.height / 2 - 3), width: 6, height: 6)
        waitText.frame = NSRect(x: wx + 11, y: floor((b.height - ws.height) / 2), width: ws.width, height: ws.height)
        // 分段：每段左右 10、上下 3，外面一圈 2
        var x: CGFloat = 2
        var h: CGFloat = 0
        for s in segs {
            let ts = s.text.naturalSize
            let w = ceil(ts.width) + 20
            h = max(h, ceil(ts.height) + 6)
            s.tap.frame = NSRect(x: x, y: 2, width: w, height: ceil(ts.height) + 6)
            s.text.frame = NSRect(x: 10, y: 3, width: ceil(ts.width), height: ceil(ts.height))
            s.tap.layer?.cornerRadius = s.tap.frame.height / 2
            x += w
        }
        let sw = x + 2, sh = h + 4
        seg.frame = NSRect(x: b.width - 6 - sw, y: floor((b.height - sh) / 2), width: sw, height: sh)
        seg.layer?.cornerRadius = sh / 2
    }

    /// 测试用：某个模式的那一段
    func segment(_ m: AgentRailModel.Mode) -> AgentShellTap? { segs.first { $0.mode == m }?.tap }
}

// MARK: - 两列时外面那列的一小块：N 张结果卡摊在左边 · 收成一摞

final class AgentSpreadBlock: AIGlassBlock {
    var onCollapse: (() -> Void)?
    private let text = AgentShellText()
    let collapseButton = AgentShellTextButton("收成一摞", size: 11.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        contentView.addSubview(text)
        contentView.addSubview(collapseButton)
        collapseButton.onPress = { [weak self] in self?.onCollapse?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// side：卡片栏在中间一列的哪边（放右边 → 结果卡在里面那列 = 左边）
    func update(count: Int, side: AgentRail.Side) {
        text.text = AgentShellStyle.text("\(count) 张结果卡摊在\(side == .left ? "右" : "左")边", AgentShellStyle.font(11.5), AgentShellStyle.t3)
        setAccessibilityLabel(text.text.string)
        needsLayout = true
    }

    override func layoutContent() {
        let b = contentView.bounds
        let s = text.naturalSize
        text.frame = NSRect(x: 8, y: floor((b.height - s.height) / 2), width: min(s.width, b.width - 100), height: s.height)
        let bs = collapseButton.preferredSize
        collapseButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
    }
}

// MARK: - 底边那条：● 新到 N 条 · 最后一条 ⌄（稿里 .rnq .nqr.nwr）

final class AgentRailNoticeBlock: AIGlassBlock {
    var onTap: (() -> Void)?
    private(set) var model: AgentRailModel.Notice?
    let tap = AgentShellTap(label: "新到")
    private let dot = AgentShellFlipped()
    private let text = AgentShellText()
    private let arrow = AgentShellImage(symbol: "chevron.down", size: 12, weight: .semibold, color: AgentShellStyle.t3)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in AgentRail.noticeHeight }
        tap.hoverColor = NSColor(white: 1, alpha: 0.04)
        tap.pressColor = NSColor(white: 1, alpha: 0.08)
        tap.onPress = { [weak self] in self?.onTap?() }
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        contentView.addSubview(tap)
        [dot, text, arrow].forEach(tap.addSubview)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: AgentRail.noticeHeight)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ n: AgentRailModel.Notice) {
        guard n != model else { return }
        let flip = model.map { $0.up != n.up } ?? false
        model = n
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text(n.text, AgentShellStyle.font(12.5, .medium), AgentShellStyle.t1))
        if !n.line.isEmpty { t.append(AgentShellStyle.text(" · " + n.line, AgentShellStyle.font(12.5), AgentShellStyle.t3)) }
        text.text = t
        tap.setAccessibilityLabel(t.string)
        tap.setAccessibilityHelp(n.up ? "滚上去看" : "滚下去看")
        arrow.image = AgentShellStyle.symbol(n.up ? "chevron.up" : "chevron.down", 12, .semibold)
        if flip, !AgentShellStyle.reduceMotion {
            arrow.wantsLayer = true
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.2
            a.toValue = 1
            a.duration = AIMotion.switchNormal
            AIMotion.layer(arrow)?.add(a, forKey: "flip")
        }
        needsLayout = true
    }

    /// 现在写的字（测试用）
    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        tap.frame = b
        tap.layer?.cornerRadius = min(22, b.height / 2)
        dot.frame = NSRect(x: 16, y: floor((b.height - 7) / 2), width: 7, height: 7)
        arrow.frame = NSRect(x: b.width - 12 - 16, y: floor((b.height - 16) / 2), width: 16, height: 16)
        let tx: CGFloat = 16 + 7 + 10
        let ts = text.size(max(10, arrow.frame.minX - 8 - tx))
        text.frame = NSRect(x: tx, y: floor((b.height - ts.height) / 2), width: min(ts.width, arrow.frame.minX - 8 - tx), height: ts.height)
    }
}

// MARK: - 一摞：最上面那张 + 后面两张错开露出的边角（稿里 .pilew > .pk）

/// 后面露出边角的那张：和玻璃块一个样子（深色、上面亮一点、细描边、同样的圆角），只露出边角
private final class AgentPileBack: CAGradientLayer {
    override init() {
        super.init()
        cornerRadius = AIGlassBlock.cornerRadius
        cornerCurve = .continuous
        masksToBounds = true
        borderWidth = 1
        startPoint = CGPoint(x: 0.5, y: 0)
        endPoint = CGPoint(x: 0.5, y: 1)
        isHidden = true
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 第几张（1 = 紧挨着上面那张，亮一点；2 = 最后面，暗一点）
    func look(_ k: Int) {
        let top = k == 1 ? NSColor(srgbRed: 46 / 255, green: 46 / 255, blue: 54 / 255, alpha: 0.94)
                         : NSColor(srgbRed: 37 / 255, green: 37 / 255, blue: 44 / 255, alpha: 0.9)
        let bottom = k == 1 ? NSColor(srgbRed: 27 / 255, green: 27 / 255, blue: 32 / 255, alpha: 0.94)
                            : NSColor(srgbRed: 22 / 255, green: 22 / 255, blue: 26 / 255, alpha: 0.9)
        colors = [top.cgColor, bottom.cgColor]
        borderColor = NSColor(white: 1, alpha: k == 1 ? 0.13 : 0.09).cgColor
    }
}

final class AgentPileView: AgentShellFlipped {
    static let padTop: CGFloat = 4
    /// 底下留够后面两张露出来的边（最后面那张往下错 10pt，再加转一点甩出来的 ~3.5pt）：
    /// 露出来的边要在自己的范围里，不然压到下一块上、卡片栏算命中时也被切掉（那里画着东西却点不中）
    static let padBottom: CGFloat = 14
    /// 后面两张：和上面那张一样的玻璃卡，往里收一点、往下错一点、各转一点（一左一右），只露出底下一条边和两个角。
    /// 稿里是绕下方 120% 处转 ±3°：卡片又宽又矮时两个下角各甩出 10pt，看着像两块歪了的板子；这里转得小、靠往下错开露边
    struct Back { var inset: CGFloat; var drop: CGFloat; var tilt: CGFloat }
    static let back1 = Back(inset: 7, drop: 5, tilt: 1.1)
    static let back2 = Back(inset: 14, drop: 10, tilt: -1.1)
    private(set) var card: AICardView?
    private(set) var count = 0
    var fade: AIBlockFade? { didSet { if fade != oldValue { applyFade() } } }
    private let peekHost = AgentShellFlipped()
    private let k1 = AgentPileBack()
    private let k2 = AgentPileBack()
    /// 翻页时旧的那张的静态图（滑出去、塞回后面）
    private var ghost: AIGhostView?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 100))
        wantsLayer = true
        layer?.masksToBounds = false
        peekHost.wantsLayer = true
        peekHost.layer?.masksToBounds = false
        addSubview(peekHost)
        k2.look(2)
        k1.look(1)
        for l in [k2, k1] { peekHost.layer?.addSublayer(l) }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("一摞结果卡")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 换最上面那张 / 张数（2 张露一角，3 张以上露两角）
    func setCard(_ v: AICardView?, count n: Int) {
        if card !== v {
            card?.fade = nil
            if let old = card, old.superview === self {
                old.layer?.removeAnimation(forKey: "pileIn")
                old.removeFromSuperview()
            }
            card = v
            if let v { addSubview(v) }
        }
        count = n
        k1.isHidden = n < 2
        k2.isHidden = n < 3
        needsLayout = true
    }

    func height(forWidth w: CGFloat) -> CGFloat { (card?.height(forWidth: w) ?? 0) + Self.padTop + Self.padBottom }


    override func layout() {
        super.layout()
        let b = bounds
        card?.frame = NSRect(x: 0, y: Self.padTop, width: b.width, height: max(0, b.height - Self.padTop - Self.padBottom))
        peekHost.frame = b
        // 外面在带动画排（AIMotion.animateFrame：高度变了）：后面两张跟着一起动；平时直接到位
        let ctx = NSAnimationContext.current
        let animating = ctx.allowsImplicitAnimation && ctx.duration > 0 && window != nil
        CATransaction.begin()
        if animating {
            CATransaction.setAnimationDuration(ctx.duration)
            CATransaction.setAnimationTimingFunction(ctx.timingFunction ?? AIMotion.easeOut)
        } else {
            CATransaction.setDisableActions(true)
        }
        // 后面两张：左右各收 inset、底边比上面那张低 drop，绕自己的中心转一点
        let c = NSRect(x: 0, y: Self.padTop, width: b.width, height: max(0, b.height - Self.padTop - Self.padBottom))
        for (l, k) in [(k1, Self.back1), (k2, Self.back2)] as [(CALayer, Back)] {
            let h = max(0, c.height - k.drop)
            l.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            l.bounds = CGRect(x: 0, y: 0, width: max(0, c.width - 2 * k.inset), height: h)
            l.position = CGPoint(x: c.midX, y: c.maxY + k.drop - h / 2)
            let t = CATransform3DMakeRotation(k.tilt * .pi / 180, 0, 0, 1)
            if !CATransform3DEqualToTransform(l.transform, t) { l.transform = t }
        }
        CATransaction.commit()
        applyFade()
    }

    /// 画出来的范围（自己坐标）：上面那张 + 露出来的边角
    var drawnRect: NSRect {
        var r = card?.frame ?? .zero
        for l in [k1, k2] where !l.isHidden { r = r.union(peekHost.convert(l.frame, to: self)) }
        return r
    }

    // MARK: 翻页（审阅页 #pile：一摞扇形的卡片切换）

    /// 最上面那张现在的样子（翻页前拍下来，翻的时候滑出去）
    func snapshotTop() -> (NSImage, NSRect)? {
        guard let c = card, c.superview === self, c.frame.height > 0, let img = c.snapshotImage() else { return nil }
        return (img, c.frame)
    }

    /// 翻页 / 下一张升上来（480ms 弹簧、轻微过冲）：
    /// - d = 1（›、一摞里稍后 / 忽略）：旧的那张往右滑出去、转一点，再塞回后面（淡成露边角的那张）；新的从后面那摞里升上来、回正、放大到最上面
    /// - d = -1（‹）：反过来 —— 新的从后面往左抽出来、再落到最上面；旧的沉回后面那摞
    /// - ghost = nil（一摞里拍了板：旧的飞进「处理过」）：只有新的升上来
    /// 减弱动态效果：150ms 淡入淡出，不挪不转
    func flip(direction d: CGFloat, from old: (NSImage, NSRect)?) {
        ghost?.removeFromSuperview()
        ghost = nil
        guard let c = card, let cl = AIMotion.layer(c) else { return }
        let reduce = AIMotion.reduceMotion
        // 后面那张的样子（以卡片中心为准）：小一点、往下一点、转一点
        func pose(_ l: CALayer, dx: CGFloat, dy: CGFloat, deg: CGFloat, scale k: CGFloat) -> CATransform3D {
            let t = CATransform3DConcat(AIMotion.centered(k, in: l), AIMotion.rotated(deg, in: l))
            return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
        }
        if let (img, f) = old {
            let g = AIGhostView(frame: f)
            g.image = img
            // 先在新的那张上面（往外滑），后半段塞到它后面
            addSubview(g, positioned: .above, relativeTo: c)
            ghost = g
            if let gl = AIMotion.layer(g) {
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self, weak g] in
                    g?.removeFromSuperview()
                    if self?.ghost === g { self?.ghost = nil }
                }
                if reduce {
                    let o = CABasicAnimation(keyPath: "opacity")
                    o.fromValue = 1
                    o.toValue = 0
                    o.duration = AIMotion.reducedFade
                    o.fillMode = .forwards
                    o.isRemovedOnCompletion = false
                    gl.add(o, forKey: "pileOut")
                } else {
                    let back = pose(gl, dx: 0, dy: Self.back2.drop + 2, deg: Self.back2.tilt, scale: 0.92)
                    let t = CAKeyframeAnimation(keyPath: "transform")
                    if d > 0 {
                        // 往右掀开一点、转一点（不出窗口边），再塞回最后面
                        t.values = [CATransform3DIdentity, pose(gl, dx: Self.peel, dy: -5, deg: 3, scale: 0.98), back].map { NSValue(caTransform3D: $0) }
                        t.keyTimes = [0, 0.42, 1]
                    } else {
                        // 沉回紧挨着的那张（back1）
                        t.values = [CATransform3DIdentity, pose(gl, dx: 0, dy: Self.back1.drop + 1, deg: Self.back1.tilt, scale: 0.96)].map { NSValue(caTransform3D: $0) }
                        t.keyTimes = [0, 1]
                    }
                    t.timingFunctions = [AIMotion.easeOut, AIMotion.easeInOut]
                    // 塞到后面以后很快淡掉：玻璃是半透明的，压在新的那张底下还看得见
                    let z = CAKeyframeAnimation(keyPath: "zPosition")
                    z.values = d > 0 ? [1, 1, -1] : [1, -1, -1]
                    z.keyTimes = d > 0 ? [0, 0.42, 1] : [0, 0.3, 1]
                    z.calculationMode = .discrete
                    let o = CAKeyframeAnimation(keyPath: "opacity")
                    o.values = d > 0 ? [1, 1, 0, 0] : [1, 0.5, 0, 0]
                    o.keyTimes = d > 0 ? [0, 0.42, 0.62, 1] : [0, 0.3, 0.55, 1]
                    let grp = CAAnimationGroup()
                    grp.animations = [t, z, o]
                    grp.duration = AIMotion.morph
                    grp.fillMode = .forwards
                    grp.isRemovedOnCompletion = false
                    gl.add(grp, forKey: "pileOut")
                }
                CATransaction.commit()
            }
            // 兜底：显示器休眠时动画不推进
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.morph + 0.2) { [weak self, weak g] in
                g?.removeFromSuperview()
                if self?.ghost === g { self?.ghost = nil }
            }
        }
        // 新的那张：从后面那摞里升上来（‹ 时先往左抽出来），回正、放大到最上面
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = reduce ? 0 : 0.35
        o.toValue = 1
        o.duration = reduce ? AIMotion.reducedFade : AIMotion.switchFast
        o.timingFunction = AIMotion.easeOut
        var anims: [CAAnimation] = [o]
        if !reduce {
            // 从紧挨着的那张（back1）的样子升上来；‹ 时从最后面（back2）往左抽出来
            let from = d > 0 || old == nil ? pose(cl, dx: 0, dy: Self.back1.drop + 1, deg: Self.back1.tilt, scale: 0.96)
                                            : pose(cl, dx: 0, dy: Self.back2.drop + 2, deg: Self.back2.tilt, scale: 0.92)
            let t = CAKeyframeAnimation(keyPath: "transform")
            if d < 0 && old != nil {
                t.values = [from, pose(cl, dx: -Self.peel, dy: -5, deg: -3, scale: 0.98), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
                t.keyTimes = [0, 0.42, 1]
                t.timingFunctions = [AIMotion.easeOut, AIMotion.spring]
                let z = CAKeyframeAnimation(keyPath: "zPosition")
                z.values = [-1, 2, 2]
                z.keyTimes = [0, 0.3, 1]
                z.calculationMode = .discrete
                anims.append(z)
            } else {
                t.values = [from, CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
                t.keyTimes = [0, 1]
                t.timingFunctions = [AIMotion.spring]     // 稿里的弹簧：轻微过冲
            }
            anims.append(t)
        }
        let grp = CAAnimationGroup()
        grp.animations = anims
        grp.duration = reduce ? AIMotion.reducedFade : AIMotion.morph
        grp.fillMode = .backwards
        cl.add(grp, forKey: "pileIn")
        // 内容晚一点淡进来（跟着卡片升上来）；有旧的那张压在上面时等它塞到后面再出来，
        // 不然玻璃半透明，两张的字叠在一起
        c.fadeContentIn(delay: reduce ? 0 : old == nil ? 0.08 : AIMotion.morph * (d > 0 ? 0.4 : 0.3))
    }

    /// 翻页时掀开的幅度：卡片栏窗口四周只留了 24pt，再多就被窗口边切掉
    static let peel: CGFloat = 16

    /// 正在翻页（测试用）：新的那张上有翻页动画
    var isFlipping: Bool { card?.layer?.animation(forKey: "pileIn") != nil }

    private func applyFade() {
        guard let f = fade, let c = card, bounds.height > 0 else {
            card?.fade = nil
            peekHost.layer?.mask = nil
            return
        }
        let y0 = c.frame.minY
        c.fade = AIBlockFade(start: f.start - y0, end: f.end - y0, topLen: f.topLen, bottomLen: f.bottomLen)
        // 后面露出来的两张：同一条竖直方向的渐隐（遮罩比自己大一圈，转出去的边角也盖到）
        let pad: CGFloat = 24
        let mr = bounds.insetBy(dx: -pad, dy: -pad)
        let h = mr.height
        var s = f.start, e = max(f.start, f.end)
        var a = s + max(0, f.topLen), z = e - max(0, f.bottomLen)
        if z < a { let mid = (a + z) / 2; a = mid; z = mid }
        s = min(s, a); e = max(e, z)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max((y + pad) / h, 0), 1))) }
        let g = (peekHost.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = mr
        g.colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
        g.locations = [0, u(s), u(a), u(z), u(e), 1]
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint = CGPoint(x: 0.5, y: 1)
        peekHost.layer?.mask = g
        CATransaction.commit()
    }
}

// MARK: - 一摞最上面那张标题上面那行：摞着 i / n ⌄ · 小圆点 · ‹ ›

final class AgentPileHeader: AgentShellFlipped {
    var onSpread: (() -> Void)?
    var onMove: ((Int) -> Void)?
    var onPick: ((Int) -> Void)?
    private(set) var index = 0
    private(set) var count = 0
    let spreadTap = AgentShellTap(label: "摊开看全部")
    private let spreadText = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private var dots: [AgentShellTap] = []
    let prevTap = AgentShellTap(label: "上一张")
    let nextTap = AgentShellTap(label: "下一张")
    private let prevIcon = AgentShellImage(symbol: "chevron.left", size: 11, weight: .semibold, color: AgentShellStyle.t2)
    private let nextIcon = AgentShellImage(symbol: "chevron.right", size: 11, weight: .semibold, color: AgentShellStyle.t2)
    private let hairline = AgentShellFlipped()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 348, height: 31))
        spreadTap.layer?.cornerRadius = 10
        spreadTap.onPress = { [weak self] in self?.onSpread?() }
        spreadTap.toolTip = "摊开看全部（往里扩成两列）"
        spreadTap.addSubview(spreadText)
        spreadTap.addSubview(chevron)
        addSubview(spreadTap)
        for (t, icon, d) in [(prevTap, prevIcon, -1), (nextTap, nextIcon, 1)] {
            t.layer?.cornerRadius = 11
            t.addSubview(icon)
            t.onPress = { [weak self] in self?.onMove?(d) }
            addSubview(t)
        }
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        addSubview(hairline)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(index i: Int, count n: Int, unseen: [Bool]) {
        index = i
        count = n
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("摞着 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(i + 1) / \(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        spreadText.text = t
        spreadTap.setAccessibilityLabel("摞着第 \(i + 1) 张，共 \(n) 张；摊开看全部")
        if dots.count != n {
            dots.forEach { $0.removeFromSuperview() }
            dots = (0..<n).map { k in
                let d = AgentShellTap(label: "第 \(k + 1) 张")
                d.hoverColor = nil
                d.pressColor = nil
                let dot = CALayer()
                dot.cornerRadius = 2.5
                dot.shadowOffset = .zero
                d.layer?.addSublayer(dot)
                d.onPress = { [weak self] in self?.onPick?(k) }
                addSubview(d)
                return d
            }
        }
        for (k, d) in dots.enumerated() {
            guard let dot = d.layer?.sublayers?.last else { continue }
            let nw = k != i && unseen.indices.contains(k) && unseen[k]
            dot.backgroundColor = (k == i ? NSColor.white : nw ? AgentShellStyle.rgb(0x3fb0ff) : NSColor(white: 1, alpha: 0.2)).cgColor
            dot.shadowColor = AgentShellStyle.rgb(0x3fb0ff).cgColor
            dot.shadowOpacity = nw ? 0.8 : 0
            dot.shadowRadius = 3
            d.setAccessibilityValue(k == i ? "当前" : nw ? "有更新" : nil)
        }
        prevTap.enabled = i > 0
        prevTap.alphaValue = i > 0 ? 1 : 0.28
        nextTap.enabled = i < n - 1
        nextTap.alphaValue = i < n - 1 ? 1 : 0.28
        needsLayout = true
    }

    /// 按在这一行的空白处：不当长按、不当收起
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let w = bounds.width, rowH: CGFloat = 22
        let ts = spreadText.naturalSize
        let tw = ceil(ts.width) + 5 + 12
        spreadTap.frame = NSRect(x: -4, y: 1, width: tw + 12, height: 20)
        spreadText.frame = NSRect(x: 6, y: floor((20 - ts.height) / 2), width: ceil(ts.width), height: ts.height)
        chevron.frame = NSRect(x: 6 + ceil(ts.width) + 5, y: 4, width: 12, height: 12)
        var x = spreadTap.frame.maxX + 6
        for d in dots {
            d.frame = NSRect(x: x, y: 0, width: 9, height: rowH)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            d.layer?.sublayers?.last?.frame = CGRect(x: 2, y: (rowH - 5) / 2, width: 5, height: 5)
            CATransaction.commit()
            x += 9
        }
        nextTap.frame = NSRect(x: w + 6 - 26, y: 0, width: 26, height: rowH)
        prevTap.frame = NSRect(x: nextTap.frame.minX - 2 - 26, y: 0, width: 26, height: rowH)
        prevIcon.frame = prevTap.bounds
        nextIcon.frame = nextTap.bounds
        hairline.frame = NSRect(x: -2, y: bounds.height - 1, width: w + 4, height: 1)
    }
}

// MARK: - 一摞要你拍板的：最上面那张标题上面那行（稿里 .dkh）：● 要你拍板 i / n ⌄ · 小圆点 ·［稍后的］…… 稍后

final class AgentDeckHeader: AgentShellFlipped {
    var onSpread: (() -> Void)?
    var onLater: (() -> Void)?
    var onIgnore: (() -> Void)?
    private(set) var index = 0
    private(set) var total = 0
    private(set) var later = false
    private(set) var canDefer = true
    let spreadTap = AgentShellTap(label: "要你拍板")
    let laterButton = AgentShellTextButton("稍后", size: 11.5)
    /// 忽略：这张不拍板、直接关掉（进「用过的」，什么都不发）
    let ignoreButton = AgentShellTextButton("忽略", size: 11.5)
    private(set) var canIgnore = true
    private let dot = AgentShellFlipped()
    private let countText = AgentShellText()
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private let dotsHost = AgentShellFlipped()
    private var dots: [CALayer] = []
    private let laterTag = AgentShellFlipped()
    private let laterText = AgentShellText(AgentShellStyle.text("稍后的", AgentShellStyle.font(10.5), AgentShellStyle.amber))
    private let hairline = AgentShellFlipped()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 348, height: 31))
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        addSubview(dot)
        spreadTap.layer?.cornerRadius = 10
        spreadTap.toolTip = "摊开看全部"
        spreadTap.onPress = { [weak self] in self?.onSpread?() }
        spreadTap.addSubview(countText)
        spreadTap.addSubview(chevron)
        addSubview(spreadTap)
        dotsHost.wantsLayer = true
        addSubview(dotsHost)
        laterTag.wantsLayer = true
        laterTag.layer?.borderWidth = 1
        laterTag.layer?.borderColor = AgentShellStyle.amber.withAlphaComponent(0.35).cgColor
        laterTag.addSubview(laterText)
        addSubview(laterTag)
        laterButton.onPress = { [weak self] in self?.onLater?() }
        laterButton.toolTip = "这张放到最后"
        laterButton.setAccessibilityHelp("这张放到最后，等会儿再拍")
        addSubview(laterButton)
        ignoreButton.onPress = { [weak self] in self?.onIgnore?() }
        ignoreButton.toolTip = "不拍板，这张关掉（进「用过的」，Agent 下一轮会知道）"
        ignoreButton.setAccessibilityHelp("不拍板，这张关掉")
        addSubview(ignoreButton)
        hairline.wantsLayer = true
        hairline.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        addSubview(hairline)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// index：最上面这张是第几件；total：一共几件（处理过的在前面，小圆点绿）；later：这张是「稍后」放回来的；
    /// canDefer：还剩 ≥ 2 张、这张没在办（能摊开、能「稍后」）
    func update(index i: Int, total n: Int, later: Bool, canDefer: Bool, canIgnore: Bool = true) {
        index = i
        total = n
        self.later = later
        self.canDefer = canDefer
        self.canIgnore = canIgnore
        ignoreButton.isHidden = !canIgnore
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("要你拍板 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(i) / \(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        countText.text = t
        spreadTap.setAccessibilityLabel("要你拍板第 \(i) 件，共 \(n) 件" + (canDefer ? "；摊开看全部" : ""))
        spreadTap.enabled = canDefer
        spreadTap.hoverColor = canDefer ? NSColor(white: 1, alpha: 0.07) : nil
        chevron.isHidden = !canDefer
        laterButton.isHidden = !canDefer
        laterTag.isHidden = !later
        if dots.count != n {
            dots.forEach { $0.removeFromSuperlayer() }
            dots = (0..<n).map { _ in
                let d = CALayer()
                d.cornerRadius = 2.5
                dotsHost.layer?.addSublayer(d)
                return d
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(AIMotion.switchNormal)
        for (k, d) in dots.enumerated() {
            d.backgroundColor = (k < i - 1 ? AgentShellStyle.green : k == i - 1 ? NSColor.white : NSColor(white: 1, alpha: 0.2)).cgColor
        }
        CATransaction.commit()
        needsLayout = true
    }

    /// 小圆点的颜色（测试用）：ok 处理过 / on 现在这张 / off 还没到
    var dotLooks: [String] {
        dots.indices.map { $0 < index - 1 ? "ok" : $0 == index - 1 ? "on" : "off" }
    }

    /// 按在这一行的空白处：不当长按、不当收起
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        let w = bounds.width, rowH: CGFloat = 22
        dot.frame = NSRect(x: 0, y: floor((rowH - 7) / 2), width: 7, height: 7)
        let ts = countText.naturalSize
        let tw = ceil(ts.width) + (chevron.isHidden ? 0 : 5 + 12)
        spreadTap.frame = NSRect(x: 7 + 8 - 6, y: 1, width: tw + 12, height: 20)
        countText.frame = NSRect(x: 6, y: floor((20 - ts.height) / 2), width: ceil(ts.width), height: ts.height)
        chevron.frame = NSRect(x: 6 + ceil(ts.width) + 5, y: 4, width: 12, height: 12)
        var x = spreadTap.frame.maxX + 4
        dotsHost.frame = NSRect(x: x, y: 0, width: CGFloat(dots.count) * 9, height: rowH)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (k, d) in dots.enumerated() { d.frame = CGRect(x: CGFloat(k) * 9, y: (rowH - 5) / 2, width: 5, height: 5) }
        CATransaction.commit()
        x = dotsHost.frame.maxX + 4
        if !laterTag.isHidden {
            let ls = laterText.naturalSize
            laterTag.frame = NSRect(x: x, y: floor((rowH - 16) / 2), width: ceil(ls.width) + 12, height: 16)
            laterTag.layer?.cornerRadius = 8
            laterText.frame = NSRect(x: 6, y: floor((16 - ls.height) / 2), width: ceil(ls.width), height: ls.height)
        }
        // 右边：［忽略］［稍后］（稍后在最右；只剩不能稍后时忽略靠右）
        var rx = w + 6
        if !laterButton.isHidden {
            let bs = laterButton.preferredSize
            laterButton.frame = NSRect(x: rx - bs.width, y: floor((rowH - bs.height) / 2), width: bs.width, height: bs.height)
            rx = laterButton.frame.minX - 2
        }
        if !ignoreButton.isHidden {
            let gs = ignoreButton.preferredSize
            ignoreButton.frame = NSRect(x: rx - gs.width, y: floor((rowH - gs.height) / 2), width: gs.width, height: gs.height)
        }
        hairline.frame = NSRect(x: -2, y: bounds.height - 1, width: w + 4, height: 1)
    }
}

// MARK: - 一摞摊开时上面那一行：● 还有 N 件要你拍板 · 挑一张先处理 …… 收起

final class AgentDeckSpreadBlock: AIGlassBlock {
    var onCollapse: (() -> Void)?
    private let dot = AgentShellFlipped()
    private let text = AgentShellText()
    let collapseButton = AgentShellTextButton("收起", size: 11.5)

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        dot.layer?.cornerRadius = 3.5
        dot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        dot.layer?.shadowOpacity = 1
        dot.layer?.shadowRadius = 4
        dot.layer?.shadowOffset = .zero
        contentView.addSubview(dot)
        contentView.addSubview(text)
        contentView.addSubview(collapseButton)
        collapseButton.setAccessibilityLabel("叠回一摞")
        collapseButton.onPress = { [weak self] in self?.onCollapse?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(count: Int) {
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("还有 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(count)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        t.append(AgentShellStyle.text(" 件要你拍板 · 挑一张先处理", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        text.text = t
        setAccessibilityLabel(t.string)
        needsLayout = true
    }

    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        dot.frame = NSRect(x: 8, y: floor((b.height - 7) / 2), width: 7, height: 7)
        let s = text.naturalSize
        text.frame = NSRect(x: 23, y: floor((b.height - s.height) / 2), width: min(s.width, b.width - 100), height: s.height)
        let bs = collapseButton.preferredSize
        collapseButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
    }
}

// MARK: - 结果卡下面那一行：还有 N 张留在上一轮：记忆的改动、这一轮整理 …… 拿回来

/// 你打字开的一轮最多带 8 张，留下的几张不悄悄消失：写明几张、哪几张，点「拿回来」放回这一轮的卡片栏（AgentCardShell.bringBack）
final class AgentLeftBehindBlock: AIGlassBlock {
    var onBringBack: (() -> Void)?
    private let icon = AgentShellImage(symbol: "arrow.uturn.backward", size: 10.5, weight: .semibold, color: AgentShellStyle.t3)
    private let text = AgentShellText()
    let bringButton = AgentShellTextButton("拿回来", size: 11.5)
    private(set) var model: AgentRailModel.LeftBehind?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        measureContent = { _ in 22 }
        contentView.addSubview(icon)
        contentView.addSubview(text)
        contentView.addSubview(bringButton)
        bringButton.onPress = { [weak self] in self?.onBringBack?() }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 32)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(_ m: AgentRailModel.LeftBehind) {
        guard m != model else { return }
        model = m
        let t = NSMutableAttributedString(attributedString: AgentShellStyle.text("还有 ", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        t.append(AgentShellStyle.text("\(m.count)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
        t.append(AgentShellStyle.text(" 张留在上一轮", AgentShellStyle.font(11.5), AgentShellStyle.t2))
        let names = m.titles.filter { !$0.isEmpty }
        if !names.isEmpty { t.append(AgentShellStyle.text("：" + names.joined(separator: "、"), AgentShellStyle.font(11.5), AgentShellStyle.t3)) }
        text.text = t
        setAccessibilityLabel(t.string)
        bringButton.setAccessibilityLabel("把这 \(m.count) 张拿回卡片栏")
        needsLayout = true
    }

    /// 现在写的字（测试用）
    var shownText: String { text.text.string }

    override func layoutContent() {
        let b = contentView.bounds
        icon.frame = NSRect(x: 6, y: floor((b.height - 14) / 2), width: 14, height: 14)
        let bs = bringButton.preferredSize
        bringButton.frame = NSRect(x: b.width - bs.width + 2, y: floor((b.height - bs.height) / 2), width: bs.width, height: bs.height)
        let tx: CGFloat = 25
        let s = text.size(max(10, bringButton.frame.minX - 6 - tx))
        text.frame = NSRect(x: tx, y: floor((b.height - s.height) / 2), width: s.width, height: s.height)
    }
}

// MARK: - 「处理过 N 件」（稿里 .ddl / .ddh / .ddr）

final class AgentProcessedBlock: AIGlassBlock {
    var onUndo: ((String) -> Void)?
    var onRetry: ((String) -> Void)?
    var onFix: ((String) -> Void)?
    var onOpen: ((String) -> Void)?
    private(set) var model: AgentProcessedModel?
    private let left = AgentShellText()
    private let right = AgentShellText()
    private var rows: [AgentProcessedRowView] = []
    private var phases: [String: AgentProcessedModel.Phase] = [:]
    private var ticker: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        contentView.addSubview(left)
        contentView.addSubview(right)
        measureContent = { [weak self] w in self?.layoutRows(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("处理过")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: AgentRail.width, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit { ticker?.invalidate() }

    func update(_ m: AgentProcessedModel) {
        let old = model
        model = m
        if old?.rows != m.rows {
            // 行没变的照用（倒计时圈、转圈不重启）；变了的换新的
            var keep: [String: AgentProcessedRowView] = [:]
            for r in rows { keep[r.row.id] = r }
            rows = m.rows.map { row in
                if let v = keep[row.id], v.row == row { keep[row.id] = nil; return v }
                let v = AgentProcessedRowView(row: row)
                v.onUndo = { [weak self] in self?.onUndo?(row.id) }
                v.onRetry = { [weak self] in self?.onRetry?(row.id) }
                v.onFix = { [weak self] in self?.onFix?(row.id) }
                v.onOpen = { [weak self] in self?.onOpen?(row.id) }
                contentView.addSubview(v)
                // 回报办好了：✓ 弹一下、整行绿一下
                if row.phase == .done, let was = phases[row.id], was != .done { v.flashDone() }
                return v
            }
            for (_, v) in keep { v.removeFromSuperview() }
        }
        for r in m.rows { phases[r.id] = r.phase }
        for v in rows where v.row.phase == .pending { v.setCountdown(due: m.due, window: m.window) }
        refreshHead()
        if m.due != nil && m.pendingCount > 0 {
            if ticker == nil {
                let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.refreshHead() }
                RunLoop.main.add(t, forMode: .common)
                ticker = t
            }
        } else {
            ticker?.invalidate()
            ticker = nil
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 上面那行：待发时「N 秒后把这 k 件一起交出去」（每 0.1 秒数一次），否则「处理过 N 件 · 后台在做 k 件」；右边「还剩 2 件」等
    private func refreshHead() {
        guard let m = model else { return }
        let f = AgentShellStyle.font(11.5)
        let l: NSMutableAttributedString
        if let due = m.due, m.pendingCount > 0 {
            let n = max(0, Int(ceil(due - CACurrentMediaTime())))
            l = NSMutableAttributedString(attributedString: AgentShellStyle.text("\(n)", .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), AgentShellStyle.t1))
            l.append(AgentShellStyle.text(" 秒后把这 \(m.pendingCount) 件一起交出去", f, AgentShellStyle.t1))
        } else {
            l = NSMutableAttributedString(attributedString: AgentShellStyle.text("处理过 \(m.rows.count) 件", f, AgentShellStyle.t3))
            if m.background > 0 {
                l.append(AgentShellStyle.text(" · ", f, AgentShellStyle.t3))
                l.append(AgentShellStyle.text("后台在做 \(m.background) 件", f, AgentShellStyle.rgb(0xc9b8ff)))
            }
        }
        if l.string != left.text.string { left.text = l; needsLayout = true }
        let color: NSColor
        switch m.rightTone {
        case .plain: color = AgentShellStyle.t3
        case .amber: color = AgentShellStyle.rgb(0xffd28a)
        case .green: color = AgentShellStyle.green
        case .purple: color = AgentShellStyle.rgb(0xc9b8ff)
        }
        let r = AgentShellStyle.text(m.right ?? "", f, color)
        if r.string != right.text.string || right.text.length == 0 { right.text = r; right.isHidden = (m.right ?? "").isEmpty; needsLayout = true }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: AgentRail.width, height: fittingHeight(forWidth: AgentRail.width)) }

    override func layoutContent() { _ = layoutRows(contentView.bounds.width) }

    private func layoutRows(_ w: CGFloat) -> CGFloat {
        let ls = left.naturalSize, rs = right.naturalSize
        right.frame = NSRect(x: w - 8 - rs.width, y: 2, width: rs.width, height: rs.height)
        left.frame = NSRect(x: 8, y: 2, width: min(ls.width, max(0, w - 16 - (right.isHidden ? 0 : rs.width + 10))), height: ls.height)
        var y = 2 + max(ls.height, rs.height) + 3
        for r in rows {
            let h = r.height(forWidth: w)
            r.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        return y
    }

    /// 某一行在本块坐标里的位置（飞进来的落点）
    func rowRect(for id: String) -> NSRect? {
        guard let r = rows.first(where: { $0.row.id == id }) else { return nil }
        return convert(r.frame, from: contentView)
    }

    /// 上面那行左右两边写的字（测试用）
    var headText: String { left.text.string + (right.isHidden ? "" : " | " + right.text.string) }
    /// 各行（测试用）
    var rowViews: [AgentProcessedRowView] { rows }
}

/// 「处理过」里的一行：倒计时圈 / 转圈 / ✓ / 琥珀 ! + 标题 + 一行字 +「撤销」/「重试」「改一下」/ 箭头
final class AgentProcessedRowView: AgentShellFlipped {
    let row: AgentProcessedModel.Row
    var onUndo: (() -> Void)?
    var onRetry: (() -> Void)?
    var onFix: (() -> Void)?
    var onOpen: (() -> Void)?
    private let tap: AgentShellTap
    private let lead: NSView
    private let ring: AgentCountdownRing?
    private let title = AgentShellText()
    private let line: AgentShellText
    private var pills: [AgentShellTap] = []
    private let chevron: AgentShellImage?

    init(row: AgentProcessedModel.Row) {
        self.row = row
        let fail = row.phase == .failed
        tap = AgentShellTap(label: row.title)
        switch row.phase {
        case .pending:
            let r = AgentCountdownRing()
            ring = r
            lead = r
        case .sending, .retrying:
            ring = nil
            lead = AgentShellSpinner(side: 16)
        case .done:
            ring = nil
            let c = AgentShellFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = AgentShellStyle.green.withAlphaComponent(0.16).cgColor
            let ck = AgentShellImage(symbol: "checkmark", size: 8.5, weight: .bold, color: AgentShellStyle.green)
            ck.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
            c.addSubview(ck)
            lead = c
        case .failed:
            ring = nil
            let c = AgentShellFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = AgentShellStyle.amber.cgColor
            let t = AgentShellText(AgentShellStyle.text("!", .systemFont(ofSize: 11, weight: .bold), AgentShellStyle.ink))
            let ts = t.naturalSize
            t.frame = NSRect(x: floor((18 - ts.width) / 2), y: floor((18 - ts.height) / 2), width: ts.width, height: ts.height)
            c.addSubview(t)
            lead = c
        }
        title.text = AgentShellStyle.text(row.title, AgentShellStyle.font(12.5, .medium), AgentShellStyle.t1)
        let lc: NSColor = row.phase == .retrying || fail ? AgentShellStyle.rgb(0xffd28a) : row.phase == .done ? AgentShellStyle.t3 : AgentShellStyle.t2
        line = AgentShellText(AgentShellStyle.text(row.line, AgentShellStyle.font(12.5), lc, wrap: fail, lineHeight: 1.4), wraps: fail)
        chevron = row.phase == .pending || fail ? nil
            : AgentShellImage(symbol: row.open ? "chevron.up" : "chevron.down", size: 11, weight: .semibold, color: AgentShellStyle.t3)
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 30))
        tap.layer?.cornerRadius = 12
        tap.hoverColor = row.phase == .pending ? nil : NSColor(white: 1, alpha: 0.05)
        tap.pressColor = row.phase == .pending ? nil : NSColor(white: 1, alpha: 0.09)
        if fail {
            tap.baseColor = AgentShellStyle.amber.withAlphaComponent(0.09)
            tap.hoverColor = AgentShellStyle.amber.withAlphaComponent(0.12)
            tap.layer?.borderWidth = 1
            tap.layer?.borderColor = AgentShellStyle.amber.withAlphaComponent(0.32).cgColor
        }
        if row.phase != .pending && !fail { tap.onPress = { [weak self] in self?.onOpen?() } }
        tap.setAccessibilityValue(row.line)
        addSubview(tap)
        [lead, title, line].forEach(tap.addSubview)
        if let chevron { tap.addSubview(chevron) }
        func pill(_ text: String, _ label: String, _ action: @escaping () -> Void) -> AgentShellTap {
            let p = AgentShellTap(label: label)
            let t = AgentShellText(AgentShellStyle.text(text, AgentShellStyle.font(11.5), AgentShellStyle.t1))
            p.addSubview(t)
            p.baseColor = NSColor(white: 1, alpha: 0.1)
            p.hoverColor = NSColor(white: 1, alpha: 0.17)
            p.pressColor = NSColor(white: 1, alpha: 0.22)
            p.onPress = action
            tap.addSubview(p)
            return p
        }
        switch row.phase {
        case .pending: pills = [pill("撤销", "撤销：" + row.title) { [weak self] in self?.onUndo?() }]
        case .failed:
            pills = [pill("重试", "重试：" + row.title) { [weak self] in self?.onRetry?() },
                     pill("改一下", "改一下：" + row.title) { [weak self] in self?.onFix?() }]
        default: break
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setCountdown(due: CFTimeInterval?, window: TimeInterval) { ring?.set(due: due, window: window) }

    /// 倒计时圈现在还剩几成（测试用；不是待发的行 nil）
    var countdownFraction: CGFloat? { ring?.fraction }
    /// 这一行后面的按钮（测试用）
    var pillLabels: [String] { pills.compactMap { $0.accessibilityLabel() } }

    func height(forWidth w: CGFloat) -> CGFloat {
        guard row.phase == .failed else { return 30 }
        let s = line.size(max(20, w - 16 - 27))
        return 30 + ceil(s.height) + 4
    }

    /// 办好了：✓ 弹一下、整行绿一下
    func flashDone() {
        guard !AgentShellStyle.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = AgentShellStyle.green.withAlphaComponent(0.22).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = AIMotion.flashRow
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        AIMotion.layer(tap)?.add(a, forKey: "flash")
        if let l = AIMotion.layer(lead) {
            let p = CASpringAnimation(keyPath: "transform.scale")
            p.fromValue = 0.4
            p.toValue = 1
            p.stiffness = 300
            p.damping = 12
            p.duration = p.settlingDuration
            l.add(p, forKey: "pop")
        }
    }

    override func layout() {
        super.layout()
        tap.frame = bounds
        let w = bounds.width, rowH: CGFloat = 30
        lead.frame = NSRect(x: 8, y: floor((rowH - 18) / 2), width: 18, height: 18)
        var right = w - 8
        if let chevron {
            chevron.frame = NSRect(x: w - 8 - 15, y: floor((rowH - 15) / 2), width: 15, height: 15)
            right = chevron.frame.minX - 9
        }
        for p in pills.reversed() {
            let t = p.subviews.compactMap { $0 as? AgentShellText }.first
            let ts = t?.naturalSize ?? .zero
            let pw = ceil(ts.width) + 20, ph: CGFloat = 22
            p.frame = NSRect(x: right - pw, y: floor((rowH - ph) / 2), width: pw, height: ph)
            p.layer?.cornerRadius = ph / 2
            t?.frame = NSRect(x: 10, y: floor((ph - ts.height) / 2), width: ceil(ts.width), height: ts.height)
            right = p.frame.minX - 6
        }
        let x0: CGFloat = 8 + 18 + 9
        let ts = title.naturalSize
        if row.phase == .failed {
            title.frame = NSRect(x: x0, y: floor((rowH - ts.height) / 2), width: min(ts.width, max(0, right - 3 - x0)), height: ts.height)
            let s = line.size(max(20, w - 8 - x0))
            line.frame = NSRect(x: x0, y: rowH - 4, width: max(20, w - 8 - x0), height: s.height)
        } else {
            let tw = min(ts.width, (w - 16) * 0.48)
            title.frame = NSRect(x: x0, y: floor((rowH - ts.height) / 2), width: tw, height: ts.height)
            let lx = title.frame.maxX + 9
            let ls = line.naturalSize
            line.frame = NSRect(x: lx, y: floor((rowH - ls.height) / 2), width: max(0, min(ls.width, right - 3 - lx)), height: ls.height)
            line.isHidden = right - lx < 16
        }
    }
}

/// 倒计时圈（稿里 .ring）：一圈白线，到交出去时转完；再拍一件、计时重来时从满的重新开始
final class AgentCountdownRing: AgentShellFlipped {
    private let bg = CAShapeLayer()
    private let fg = CAShapeLayer()
    private var due: CFTimeInterval?
    private var span: TimeInterval = 5

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        wantsLayer = true
        for (l, c) in [(bg, NSColor(white: 1, alpha: 0.14)), (fg, NSColor.white)] {
            l.fillColor = nil
            l.strokeColor = c.cgColor
            l.lineWidth = 2.2
            l.lineCap = .round
            layer?.addSublayer(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 现在还剩几成（1 = 满，0 = 到点）
    var fraction: CGFloat {
        guard let due, span > 0 else { return 0 }
        return CGFloat(max(0, min(1, (due - CACurrentMediaTime()) / span)))
    }

    func set(due: CFTimeInterval?, window: TimeInterval) {
        guard due != self.due || window != span else { return }
        self.due = due
        span = window
        animate()
    }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: 1.6, dy: 1.6)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 从 12 点开始，顺时针转完（翻转的图层：路径按逆时针画出来就是顺时针）
        let p = CGMutablePath()
        let c = CGPoint(x: r.midX, y: r.midY), rad = r.width / 2
        p.addArc(center: c, radius: rad, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi, clockwise: false)
        for l in [bg, fg] { l.frame = bounds; l.path = p }
        CATransaction.commit()
    }

    private func animate() {
        fg.removeAnimation(forKey: "drain")
        let f = fraction
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fg.strokeEnd = 0
        CATransaction.commit()
        guard let due, f > 0 else { return }
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = f
        a.toValue = 0
        a.duration = max(0.05, due - CACurrentMediaTime())
        a.timingFunction = CAMediaTimingFunction(name: .linear)
        fg.add(a, forKey: "drain")
    }
}

// MARK: - 放大看画布

/// ⤢ 放大看画布（稿里 cvZoom）：浮在卡片上面的一块玻璃，标题那行（标题 · 沙盒 · 不能联网 · 只能调用卡片里声明的动作 · ×）+ 同一份画布
/// （不再自检，桥照样指回卡片）。最宽 720pt，高按画布的比例，放不下按屏幕可见区缩。Esc / 点外面 / 再点 ⤢ / × 收起
final class AgentCanvasEnlarge: AnswerWindowOwner {
    static let maxWidth: CGFloat = 720
    let window = AnswerWindow(clear: true)
    private let block = AgentCanvasEnlargeBlock()
    private(set) var cardID: String?
    private(set) var canvas: AICanvasView?
    private var monitors: [Any] = []
    /// 收起了（outside = 点外面收起的：这一下要是点在 ⤢ 上，外壳别又打开）
    var onClosed: ((_ outside: Bool) -> Void)?
    var isOpen: Bool { cardID != nil }

    init() {
        let root = AgentShellFlipped()
        window.contentView = root
        window.owner = self
        window.contentHit = { [weak self] p in self?.contains(p) ?? false }
        root.addSubview(block)
        block.onClose = { [weak self] in self?.close() }
    }

    /// 放大 source 这张画布：放在 visible（CG，屏幕可见区）里、离 near（CG，卡片中心）最近的地方
    func open(cardID id: String, title: String, source: AICanvasView, visible: CGRect, near: CGPoint) {
        close()
        let m = AgentRail.margin
        let pad: CGFloat = 16                                      // 块的左右内边距
        let headH: CGFloat = 20, gap: CGFloat = 10
        let ratio = source.canvasHeight / max(1, source.width)
        var w = min(Self.maxWidth, visible.width - 2 * 24 - 2 * pad)
        var h = (w * ratio).rounded()
        let maxH = visible.height - 2 * 24 - 13 - 14 - headH - gap
        if h > maxH { h = max(120, maxH); w = min(w, (h / max(0.01, ratio)).rounded()) }
        let blockW = w + 2 * pad, blockH = 13 + headH + gap + h + 14
        let c = source.enlargedCopy(width: w, height: h)
        c.onEnlarge = { [weak self] in self?.close() }           // 放大里的 ⤢ = 收起
        canvas = c
        cardID = id
        block.set(title: title, canvas: c)
        // 放在卡片中心附近，整块在可见区里
        let x = min(max(visible.minX + 12, near.x - blockW / 2), visible.maxX - 12 - blockW)
        let y = min(max(visible.minY + 12, near.y - blockH / 2), visible.maxY - 12 - blockH)
        let frameCG = CGRect(x: x - m.left, y: y - m.top, width: blockW + m.left + m.right, height: blockH + m.top + m.bottom)
        window.setFrame(ScreenGeometry.toNS(frameCG), display: false)
        window.contentView?.frame = NSRect(origin: .zero, size: frameCG.size)
        block.frame = NSRect(x: m.left, y: m.top, width: blockW, height: blockH)
        block.layoutSubtreeIfNeeded()
        window.alphaValue = 1
        window.orderFrontRegardless()
        window.makeKey()                                          // Esc 交给它
        window.refreshShadow(settle: 0.3)
        if !AgentShellStyle.reduceMotion, let l = block.layer {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: AgentCardShell.centeredScale(0.92, in: l))
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            a.duration = AIMotion.switchSlow
            a.timingFunction = AIMotion.spring
            l.add(a, forKey: "zoomIn")
        }
        // 点外面收起（本应用别的窗口、别的应用）
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
            guard let self, self.isOpen, e.window !== self.window else { return e }
            let p = e.window.map { $0.convertPoint(toScreen: e.locationInWindow) } ?? NSEvent.mouseLocation
            if !self.contains(ScreenGeometry.toCG(p)) { DispatchQueue.main.async { self.close(outside: true) } }
            return e
        }) { monitors.append(l) }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            DispatchQueue.main.async { self?.close(outside: true) }
        }) { monitors.append(g) }
    }

    func close(outside: Bool = false) {
        guard isOpen else { return }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        canvas?.stop()
        canvas = nil
        cardID = nil
        block.set(title: "", canvas: nil)
        window.orderOut(nil)
        onClosed?(outside)
    }

    /// 放大的那块（CG）：命中、点外面判断用
    var blockRectCG: CGRect? {
        guard isOpen, window.isVisible else { return nil }
        return ScreenGeometry.toCG(window.convertToScreen(block.convert(block.bounds, to: nil)))
    }

    func contains(_ p: CGPoint) -> Bool { blockRectCG?.contains(p) ?? false }

    // AnswerWindowOwner：Esc 收起
    func handleEscape() { close() }
    func handleCopyShortcut() {}
    func close(animated: Bool) { close() }
}

/// 放大那块：标题那行 + 画布
final class AgentCanvasEnlargeBlock: AIGlassBlock {
    var onClose: (() -> Void)?
    private let titleText = AgentShellText()
    private let noteText = AgentShellText()
    private let closeTap = AgentShellTap(label: "收起放大的画布")
    private let closeIcon = AgentShellImage(symbol: "xmark", size: 10, weight: .semibold, color: AgentShellStyle.t2)
    private var canvas: AICanvasView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        contentView.addSubview(titleText)
        contentView.addSubview(noteText)
        closeTap.layer?.cornerRadius = 11
        closeTap.addSubview(closeIcon)
        closeTap.onPress = { [weak self] in self?.onClose?() }
        contentView.addSubview(closeTap)
        noteText.text = AgentShellStyle.text("沙盒 · 不能联网 · 只能调用卡片里声明的动作", AgentShellStyle.font(11.5), AgentShellStyle.t3)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("放大的画布")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(title: String, canvas c: AICanvasView?) {
        canvas?.removeFromSuperview()
        canvas = c
        if let c { contentView.addSubview(c) }
        titleText.text = AgentShellStyle.text(title, AgentShellStyle.font(12, .semibold), NSColor(white: 1, alpha: 0.66))
        needsLayout = true
    }

    override func layoutContent() {
        let w = contentView.bounds.width
        let ts = titleText.size(w * 0.5)
        titleText.frame = NSRect(x: 0, y: (20 - ts.height) / 2, width: ts.width, height: ts.height)
        closeTap.frame = NSRect(x: w - 22, y: -1, width: 22, height: 22)
        closeIcon.frame = closeTap.bounds
        let nx = ts.width + 10
        let ns = noteText.size(max(0, w - nx - 30))
        noteText.frame = NSRect(x: nx, y: (20 - ns.height) / 2, width: ns.width, height: ns.height)
        if let c = canvas { c.frame = NSRect(x: 0, y: 30, width: w, height: c.canvasHeight) }
    }

    /// 测试用：标题那行写的字
    var shownTitle: String { titleText.text.string }
}
