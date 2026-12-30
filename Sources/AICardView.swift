// AICardView.swift — AI 卡片的原生视图：玻璃块容器、8 种卡片、收成一行、「用过的」一节
//
// 设计稿：审阅页 v3.5（卡片栏 380pt 宽，两列时里面那列 340pt；浅色模式也用黑块）。这里只画「一块」和它的交互回调，
// 卡片栏、摞、两列、窗口都在外壳里做。所有 API 在主线程调用；坐标一律翻转（左上角原点）。
//
// 对外 API
// - AIGlassBlock：所有黑块共用的容器（卡片栏和中间一列都用）
//     contentView            放内容的地方（翻转坐标），已按 insets 缩进；默认上下 13、左右 16
//     amber / dimmed         确认卡：琥珀描边 + 光晕（变成 true 时呼吸两下）/ 内容变淡
//     feather                以前是黑色往四周羽化的距离；现在黑色铺满整块（coreAlpha），不再影响画面
//     castsShadow            块下面的阴影（画在 bounds 外约 20pt，宿主窗口要留边）；放进自己画阴影的透明窗口（hasShadow）后自动不画，
//                            块外面的像素保持完全透明好让点击穿透（drawsDropShadow / drawsGlow：实际画没画，测试用）
//     measureContent         给内容宽度、返回内容高度；fittingHeight(forWidth:) 用它（没设就用 contentView.fittingSize）
//     flash(_:)              亮一下（更新了 / 长按引用时）
//     radius                 圆角（默认 22；36pt 的圆钮 18、48pt 的输入胶囊 24）
//     fade                   滚动区边缘虚化（块自己坐标里还看得见的范围 + 两头渐隐的长度）：毛玻璃用 maskImage、其余用渐变遮罩，
//                            不给滚动容器加遮罩（遮罩加在祖先图层上，里面的毛玻璃不一定跟着变）
//     snapshotImage()        飞进「用过的」时用的静态图（离屏画不出毛玻璃：换成深色底；画布卡拍之前盖上画布自己的截图）
// - AICardView: AIGlassBlock —— 画一张 AICard + AICardState（9 种：8 种 + 视图卡）
//     视图卡：正文是积木（AIViewBlocksView）或画布（AICanvasView，自己开始自检；看不见时停掉网页进程、显示截图）。同一张卡重画时
//            正文这一项不换（画布不重跑）；新版画布在 state.canvasPassed 里（外壳在离屏查过）→ 不再自检、载完淡过去，否则走自检；
//            state.canvasLimited（一次回复多出来的画布）只显示 alt；只读（用过的点开看）且没查过的也只显示 alt。
//            标题那行的灰字在自检时换成「画好了，先自己看一眼」/「有问题，在改…」；画布想做没声明的事 → 下面一行「已拦住…」3 秒。
//            onCanvas(.needsFix / .act / .blocked / .retry / .enlarge / .shown / .failed / .interact)；canvasView、tearDown()（停掉画布）
//     init(width:)、width     宽度（380 / 340）；高度看 fittingSize / intrinsicContentSize（外壳自己设 frame）
//     update(card:state:)    重画；卡片、状态、模式都没变时直接返回，可以频繁调用
//     performLongPress(atWindowPoint:)  全屏层转来的长按：不再等 0.48 秒，直接按长按处理（按在按钮、选项上返回 false）
//     mode                   .full 整张 / .collapsed 只留标题那行（箭头朝下）/ .readOnly 用过的卡点开看（按钮变灰、不能点）
//     previousRound / unseen 状态里没有的两个标记：note 前加「上一轮 · 」/ 左上角蓝点（外壳按 state.isUnseen 设；只换点不重画，
//                            点一下卡片上的按钮就算看过，按下时重画会把这次点击弄丢；滚动区边缘虚化时点跟着变淡）
//     state.pendingCard / pendingDrop  顶上一条「有更新：… · 换上」/「这张撤回了：… · 收起」（点了回调 onApplyPending）
//     state.recheck          你按了旧版本的按钮、外壳先换上了新版：「改了啥」摊开，第一行请你再按一次
//     headerAccessory        标题那行上面再加的一行（摞起来时外壳放「摞着 i / n」那行，高 headerAccessoryHeight，下面空 11）
//     slideContentIn(direction:)  摞里翻页：内容（不含 headerAccessory）带方向滑进来、淡入
//     riseContentIn()        一摞要你拍板的：下一张从下面升上来；bounce(key:) 按下的按钮弹一下（拍了板，0.3 秒后翻走）
//     state.retryNote        交回 Agent 的没回报 / 没成功、等着自动重试：按钮照样转圈，下面一行小字（「满房了 · 2 秒后自动重试」）
//     state.retried          自动重试了 N 次还不行：失败那行写「· 自动重试了 N 次」，下面「改一下」（回调 onFix）
//     state.missing          「打开」的文件不在了的按钮：写「找不到了」、变灰、不能按
//     state.links            TapKite 自己办的按钮（tapkite://）办过的结果（AICardLinks）：清单里的一行 —— 办成的按钮从右边拿掉，标题下面一行
//                            「✓ 不再提醒 · 撤销」，了结了的那一行图标 / 标题 / 小字变淡、标题划掉，别的按钮（接着办）照常；
//                            没办成按钮照旧，行里琥珀一行原因。卡片底部的按钮：写「✓ 已停用」、不能再按，能撤销的旁边「撤销」，
//                            没办成下面琥珀框。「撤销」也走 onAction（key 是原来那个按钮的，action.tapkite == .undoLink）
//     sessionless / canHandOff  只凭对话记录画、没接着会话（AICardSet）：要交回 Agent 的按钮没人接时变灰、底下「到对话里继续」
//     state.history          以前的几版（Agent 同 id 更新过）：右下角那行变成「‹ 第 3 / 3 版 · 更新于 14:32 ›」，‹ 翻回去看旧版——
//                            只读（按钮变灰、不能点），顶上一条「在看第 2 / 3 版 · 回到最新」；翻版本是卡片自己的事，不报给外壳（只报 onHeightChange）
//     collapsible            标题那行右边画不画收起箭头（默认画；readOnly 不画）
//     回调（只报告，不改 state；外壳改完 state 再 update）：
//       onAction(key, action)    按了按钮；key 同模型："a<i>" / "o<i>:<j>" / "r<i>:<j>"
//       onSelectOption(i)        点了选项标题那行：传新的 selected（再点已展开的那个 = -1，都收起）
//       onReopen                 选项卡拍过板后点「换一个」
//       onNoneHint               选项卡最后一行「都不合适？…」
//       onToggleCollapse         点了标题那行（收起 ↔ 展开；收起时点哪都算）
//       onTone(i)                草稿卡换成第 i 种语气（「换个语气」列表是卡片自己开合的）
//       onLongPress              按住 ≥0.48s、没挪动 >8pt（按钮、选项那行、小标签上除外）；这次点击被吞掉
//       onHeightChange           卡片自己改了高度（语气列表、「改了啥」展开收起）：外壳重新排
//       onTouch                  点了这张（任何地方，按钮 / 选项 / 小标签也算；点标题那行收起展开、摞起那行不算）：外壳记成看过
//       onHover(inside)          指针进出这张（hovering 是现在在不在上面）：外壳据此判断「在操作」
//       onApplyPending           点了顶上那条「换上」/「收起」
//       onFix                    点了「改一下」（自动重试了 3 次还不行时）
//       onPointerMove            指针在这张上挪动（最多 0.2 秒一次）：停着不动的指针不算在操作
// - AICardSetView —— 一组卡竖着排，只拿 AICardSet（凭一份对话记录的卡片和状态）来画、把点击交出去：tapkite:// 走 AICardSet.press，
//     要交回 Agent 的走 AICardSet.handOff（agentExit，这一轮没人接），打开 / 复制交 onLocal；activity：顶上一行「正在办：…」
// - AIUsedItem / AIUsedRowView / AIUsedSectionView: AIGlassBlock —— 卡片栏底下「用过的 · N」
//     AIUsedItem(card:state:)    从卡片和状态取标题、那一行字（usedLine → 按过的按钮的 done）、撤回原因、已过时
//     AIUsedSectionView.update(items:)、openID（正点开看原卡的那行，箭头朝上）、onOpen(id)（点一行看原卡，外壳用 .readOnly 打开）
//     rowRect(for:)（飞进来的落点）、flashRow(_:)（那一行绿一下）
//
// 视觉规格照审阅页 CSS（.blk / .ic / .ich / .btn / .ev / .evd / .mt2 / .bar2 / .draft / .opt / .cfr / .df / .obj / .ddl / .ddr / .lvt / .nwd），1px = 1pt。
// 按钮、选项行、小标签都是自己画的 NSView：mouseDown / mouseUp 自己处理（随航触摸转过来的也是鼠标事件），
// accessibilityPerformPress 走同一个回调。不用 NSGestureRecognizer（要加的话 allowedTouchTypes 只能是 [.direct]）。
//
// 按职责分在几个文件里（都叫 AICardView*.swift）：
// - AICardView.swift       一张卡：重画、排版、点击和长按
// - AICardViewRules.swift  按钮此刻写什么、能不能点，标题旁的灰字，下面几行小字……（纯判断）
// - AICardViewBody.swift   正文怎么往下排；每种卡的正文在 Event / Rows / Metric / Draft / Choice / Confirm / Diff 里，图片在 Images，视图卡在 Canvas
// - AICardViewHeader.swift 标题那行、一排按钮；Lines 状态行和几种小字；Stamp 右下角的时间和翻版本
// - AICardViewParts.swift  文字、图标、能按的一块、按钮、小标签；Style 颜色字体；Glass 玻璃容器
// - AICardViewMotion.swift 动效节奏；Morph 一张卡里的开合、翻页
// - AICardViewSet.swift    一组卡；Used「用过的」
import Cocoa
import QuartzCore

// MARK: - 一张卡

/// 一张 AI 卡片：AICard + AICardState 画成原生视图（见文件开头的 API 说明）
final class AICardView: AIGlassBlock {
    enum Mode: Equatable {
        case full        // 整张
        case collapsed   // 只留标题那行（箭头朝下）
        case readOnly    // 用过的卡点开看：按钮变灰、不能点
    }

    static let longPressDelay: TimeInterval = 0.48
    static let longPressSlop: CGFloat = 8

    var width: CGFloat {
        didSet { if width != oldValue { heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    var mode: Mode = .full { didSet { refresh() } }
    /// 上一轮留下来的卡：note 前加「上一轮 · 」
    var previousRound = false { didSet { refresh() } }
    /// 没看过：左上角蓝点（只换点，不重画内容：点一下卡片上的按钮就算看过，按下时重画会把这次点击弄丢）
    var unseen = false { didSet { if unseen != oldValue { updateDot(fade: oldValue && !unseen) } } }
    /// 标题那行右边画不画收起箭头
    var collapsible = true { didSet { refresh() } }
    /// 撤回了的不收成一行，留着原样（只读）、最上面写撤回了和原因：卡片夹的阅读区用（哪张卡都还能点开看）
    var keepsWithdrawn = false { didSet { if keepsWithdrawn != oldValue { snap = nil; refresh() } } }
    /// 标题那行右边一个小「忽略」（要你拍板、单独排着的决策卡：不拍板直接关掉）
    var ignorable = false { didSet { if ignorable != oldValue { refresh() } } }
    /// 标题那行上面再加的一行（摞起来时外壳放「摞着 i / n ⌄ · 小圆点 · ‹ ›」）：视图自己处理点击，长按 / 收起不算它
    var headerAccessory: NSView? {
        didSet {
            guard headerAccessory !== oldValue else { return }
            if let o = oldValue, o.superview === contentView { o.removeFromSuperview() }   // 可能已经挪到别的卡上了
            if let a = headerAccessory { contentView.addSubview(a) }
            heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true
        }
    }
    var headerAccessoryHeight: CGFloat = 31 {
        didSet { if headerAccessoryHeight != oldValue { heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    static let headerAccessoryGap: CGFloat = 11
    /// 内容从多往下开始（有 headerAccessory 时）
    private var accessoryOffset: CGFloat { headerAccessory == nil ? 0 : headerAccessoryHeight + Self.headerAccessoryGap }

    var onAction: ((String, AICardAction) -> Void)?
    var onSelectOption: ((Int) -> Void)?
    var onReopen: (() -> Void)?
    var onNoneHint: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    /// 点了标题那行的「忽略」
    var onIgnore: (() -> Void)?
    var onTone: ((Int) -> Void)?
    /// 点了标题那行的「说一下」（小气泡）：外壳在这张卡下面开标注输入框。设了才画；只读、收成一行、撤回了的不画
    var onComment: (() -> Void)? { didSet { if (onComment == nil) != (oldValue == nil) { snap = nil; refresh() } } }
    var onLongPress: (() -> Void)?
    var onHeightChange: (() -> Void)?
    /// 点了这张（卡片上任何地方，按钮、选项、小标签也算；点标题那行收起 / 展开、摞起那行不算）：外壳记成看过
    var onTouch: (() -> Void)?
    /// 指针进出这张（在操作：外壳不在指针底下换内容）
    var onHover: ((Bool) -> Void)?
    /// 点了顶上「有更新 · 换上」/「这张撤回了 · 收起」那条
    var onApplyPending: (() -> Void)?
    /// 自动重试了 3 次还是不行，点了失败那行后面的「改一下」（外壳在卡片下面开标注输入框）
    var onFix: (() -> Void)?
    /// 指针在这张上挪动（最多 0.2 秒报一次）：外壳据此判断指针是不是真的「在操作」，停着不动的不算
    var onPointerMove: (() -> Void)?
    /// 视图卡的画布：自检要交回 Agent 改、画布里点了声明过的动作、拦下了没声明的、再画一次、放大、查过显示了、没画成
    enum CanvasEvent {
        case needsFix(AICanvasReport, round: Int)
        case act(String)
        case blocked(String)
        case retry
        case enlarge
        case shown(AICanvasSpec)
        case failed(String)
        /// 用户在画布里按下 / 拖 / 松开 / 按键（随航触摸转来的也算：指针藏着也是在操作）
        case interact
    }
    var onCanvas: ((CanvasEvent) -> Void)?
    /// 指针现在在这张上
    private(set) var hovering = false
    private var lastMoveReport: CFTimeInterval = 0

    private(set) var card: AICard?
    private(set) var state: AICardState?

    // 卡片自己管的小状态
    private var tonesOpen = false
    private var changesOpen = false
    /// 清单里灰字折着的，展开了哪几行（第几行）
    private var openRows: Set<Int> = []
    /// 正在看以前的哪一版（state.history 的下标；nil = 现在这版）
    private var viewing: Int?
    private var lastFired: String?

    private var items: [AICItem] = []
    private weak var header: AICHeaderItem?
    /// 视图卡的正文（积木 / 画布）：重画时不换
    private let viewHost = AICViewHost()
    /// 右下角那行小字
    private let stampLine = AICStampLine()
    private var canvasRefreshQueued = false
    private let unseenDot = AICUnseenDot()
    private var snap: AICardSnap?
    private var heights: [CGFloat: CGFloat] = [:]

    // 长按
    private var downAt: NSPoint?
    private var longTimer: Timer?
    private var longFired = false

    /// 只凭对话记录画、没接着 Agent 会话（设置页里看日报 / 汇报，见 AICardSet）：要交回 Agent 的按钮（AICardSet.needsAgent）
    /// 有人接（canHandOff）就照常能点、点了交出去；没人接就画成灰的、不能点，卡片底下一句「到对话里继续」。
    /// TapKite 自己办的（tapkite://）、打开、复制照常。对话卡片里是 false
    var sessionless = false { didSet { if sessionless != oldValue { refresh() } } }
    var canHandOff = false { didSet { if canHandOff != oldValue { refresh() } } }

    init(width: CGFloat = 380) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        viewHost.card = self
        stampLine.card = self
        addSubview(unseenDot)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 重画这张卡；内容没变时直接返回
    func update(card: AICard, state: AICardState) {
        self.card = card
        self.state = state
        if state.changes.isEmpty { changesOpen = false }
        refresh()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: height(forWidth: width)) }
    override var fittingSize: NSSize { intrinsicContentSize }

    func height(forWidth w: CGFloat) -> CGFloat {
        if let h = heights[w] { return h }
        let h = fittingHeight(forWidth: w)
        heights[w] = h
        return h
    }

    /// 排内容用的宽度。卡片还没拿到大小（刚放进一摞、窗口还没排、正从右上角展开）时 contentView 的宽度是 0：
    /// 照 0 排的话标题三个字一行、图标甩到卡片外面，之后要是没再排一遍就一直是那样 → 这时按卡片该有的宽度排
    private var contentWidth: CGFloat {
        let w = contentView.bounds.width
        return w > 40 ? w : max(40, width - insets.left - insets.right)
    }

    override func layoutContent() {
        _ = layoutItems(contentWidth)
        // 蓝点和标题那行对齐（顶上有「有更新」那条时跟着往下）
        let mid = header.map { contentView.frame.minY + $0.frame.minY + AICHeaderItem.rowHeight / 2 } ?? insets.top + accessoryOffset + AICHeaderItem.rowHeight / 2
        unseenDot.frame = NSRect(x: 5, y: AIC.px(mid - 3), width: 6, height: 6)
        unseenDot.follow(fade)
    }

    override var fade: AIBlockFade? { didSet { unseenDot.follow(fade) } }

    // MARK: 重画

    private func refresh() {
        guard let card, let state else { return }
        let s = AICardSnap(card: card, selected: state.selected, picked: state.picked.map { [$0.option, $0.action] } ?? [],
                     done: state.done, busy: state.busy, missing: state.missing, failed: state.failed, statusLine: state.statusLine,
                     statusWarn: state.statusWarn, tone: state.tone, dropped: state.dropped, stale: state.stale,
                     changes: state.changes.map { "\($0.key)\u{1}\($0.old)\u{1}\($0.new)" }, mode: mode,
                     previousRound: previousRound, collapsible: collapsible, ignorable: ignorable,
                     tonesOpen: tonesOpen, changesOpen: changesOpen, openRows: openRows, lastFired: state.failed == nil ? nil : lastFired,
                     pendingCard: state.pendingCard, pendingLine: state.pendingChanges.first?.new, pendingDrop: state.pendingDrop,
                     recheck: state.recheck, retryNote: state.retryNote, retried: state.retried,
                     canvasLimited: state.canvasLimited, updatedAt: state.updatedAt, talked: state.talked, canvasNote: canvasView?.statusNote, canvasBlockNote: viewHost.canvasBlockNote,
                     history: state.history.count, viewing: viewing, links: state.links, sessionless: sessionless, canHandOff: canHandOff)
        guard s != snap else { return }
        // 收起 / 展开、点开另一个选项、语气列表、「改了啥」：在窗口里看得见时带开合动效
        let morph = snap.map { o in
            o.mode != s.mode || o.selected != s.selected || o.tonesOpen != s.tonesOpen || o.changesOpen != s.changesOpen || o.viewing != s.viewing
                || o.openRows != s.openRows
        } ?? false
        let animate = morph && window?.isVisible == true && bounds.height > 0 && s.dropped == nil
        snap = s
        let before = animate ? items.map { (key: AICardViewMorph.itemKey($0, in: items), view: $0, frame: $0.frame) } : []
        keepOldItems = animate
        rebuild(card, state)
        keepOldItems = false
        heights.removeAll()
        invalidateIntrinsicContentSize()
        needsLayout = true
        if animate {
            _ = layoutItems(contentWidth)
            AICardViewMorph.morph(items, from: before, in: contentView)
        }
        let plain = card.plainText
        setAccessibilityLabel(card.type == .view && plain != card.title ? card.title + "：" + plain : card.title)
    }

    // MARK: 开合动效

    /// 重画时先别拿掉旧的几项（开合动效要拍它们的静态图）
    private var keepOldItems = false

    /// 摞起来翻页：内容（不含 headerAccessory）从旁边滑进来、淡入（d = 1 从右边，-1 从左边）
    func slideContentIn(direction d: CGFloat) { AICardViewMorph.slide(items, direction: d) }
    /// 一摞里翻页、下一张升上来：内容晚一点淡进来
    func fadeContentIn(delay: CFTimeInterval) { AICardViewMorph.fade(items, delay: delay) }
    /// 一摞里下一张升上来：内容从下面往上、略放大、淡入
    func riseContentIn() { AICardViewMorph.rise(items) }
    /// 按下的那个按钮轻轻弹一下
    func bounce(key: String) { AICardViewMorph.bounce(key: key, in: contentView) }

    /// 自己改了高度（语气列表、「改了啥」）：重画并告诉外壳
    func localChange(_ change: () -> Void) {
        change()
        refresh()
        onHeightChange?()
    }

    private func add(_ item: AICItem, gap: CGFloat) {
        item.gap = gap
        items.append(item)
        if item.superview !== contentView { contentView.addSubview(item) }
    }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        if let a = headerAccessory {
            a.frame = NSRect(x: 0, y: 0, width: w, height: headerAccessoryHeight)
            y = accessoryOffset
        }
        for (i, it) in items.enumerated() {
            if i > 0 { y += it.gap }
            let h = it.measure(w)
            it.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        return y
    }

    /// 翻到以前的某一版（nil = 回到现在这版）
    private func showVersion(_ i: Int?) {
        guard let s = state else { return }
        let want = i.flatMap { s.history.indices.contains($0) ? $0 : nil }
        guard want != viewing else { return }
        localChange { viewing = want }
        onTouch?()
    }

    private func rebuild(_ c: AICard, _ s: AICardState) {
        // 在看以前的一版：照那一版当时的样子画（只读，状态是空的 —— 拍板、按过的按钮都是现在这版的事）
        if let i = viewing, s.history.indices.contains(i), s.dropped == nil, mode != .collapsed {
            let v = s.history[i]
            let old = AICardState()
            old.updatedAt = v.at
            build(v.card, old, readOnly: true, version: (i, s))
        } else {
            viewing = nil
            build(c, s, readOnly: mode == .readOnly, version: nil)
        }
    }

    /// version：在看以前的一版时是（第几版的下标，现在这张卡的状态）
    private func build(_ c: AICard, _ s: AICardState, readOnly ro: Bool, version: (index: Int, latest: AICardState)?) {
        if !keepOldItems { for it in items where it !== viewHost.viewItem { it.removeFromSuperview() } }
        items.removeAll()
        defer { if let v = viewHost.viewItem, !items.contains(where: { $0 === v }) { v.removeFromSuperview() } }

        // 撤回了：收成一行。卡片夹的阅读区里（keepsWithdrawn）留着原样给你对照：最上面一行「撤回了 + 原因」，下面照旧画（只读）
        if let why = s.dropped {
            if !keepsWithdrawn {
                insets = NSEdgeInsets(top: 11, left: 14, bottom: 11, right: 14)
                feather = CGSize(width: 20, height: 12)
                amber = false
                updateDot(fade: false)
                add(AICDropItem(title: c.title, why: why), gap: 0)
                return
            }
            add(AICDropItem(title: "", why: why.isEmpty ? "Agent 撤回了这一张，下面是原样" : why), gap: 0)
        }

        let stage = AICardViewRules.Stage(readOnly: ro, lastFired: lastFired, sessionless: sessionless, canHandOff: canHandOff)
        let collapsed = mode == .collapsed
        let confirm = c.type == .confirm
        feather = CGSize(width: 24, height: 18)
        insets = collapsed ? NSEdgeInsets(top: 11, left: 16, bottom: 11, right: 16) : NSEdgeInsets(top: 13, left: 16, bottom: 14, right: 16)
        amber = !collapsed && AICardViewRules.waits(c, s, stage)
        updateDot(fade: false)

        // 点了「不用了」（tapkite://dismiss/ 办成了）：整张卡画成取消了的样子；撤销了就回到原样（状态在记录里，重画照记录）
        let cancelled = !s.stale && Self.dismissed(c.actions.enumerated().map { ("a\($0.offset)", $0.element) }, s)
        // 视图卡：正文先备好（收成一行时画布也照样自检，露出来再显示）；自检时标题旁写进度
        let view = c.type == .view ? (version != nil ? viewHost.oldViewBody(c) : viewHost.viewBody(c, s)) : nil
        buildHeader(c, s, stage, version: version, cancelled: cancelled, canvasNote: version == nil && view != nil ? canvasView?.statusNote : nil)
        if collapsed { return }

        var next: CGFloat = confirm ? 11 : 10      // 标题那行和下面的间距
        if (changesOpen || s.recheck) && (!s.changes.isEmpty || s.recheck) && !s.stale {
            add(AICBoxItem(AICDiffBody.changes(s), style: .update), gap: 7)
            next = 10
        }
        let bodyStart = items.count

        // 图片：标题下面、正文上面；读完（高度会变）重排一次
        if !c.images.isEmpty {
            add(AICImagesItem(c.images) { [weak self] in self?.queueCanvasRefresh() }, gap: next)
            next = 10
        }

        // 正文
        if c.type == .view {
            if let b = view { add(b, gap: next); next = 11 }
            if let n = viewHost.canvasBlockNote {
                add(AICNoteItem(n, symbol: "hand.raised", color: AIC.amberText), gap: 8)
                next = 11
            }
        } else {
            var body = AICardBody(next: next)
            body.fill(bodyContext(c, s, stage, oldVersion: version != nil))
            for (item, gap) in body.items { add(item, gap: gap) }
            next = body.next
        }

        // 状态行（Agent 回报后的覆盖它）
        if c.type != .choice && c.type != .confirm, let line = s.statusLine ?? c.status, !line.isEmpty {
            add(AICStatusItem(line, warn: s.statusLine != nil ? s.statusWarn : c.statusWarn), gap: next)
            next = 11
        }

        // 取消了的卡：正文和状态行变淡（按钮各管各的：撤销照旧亮着）
        if cancelled { for it in items[bodyStart...] { it.alphaValue = AICRowsItem.settledAlpha } }

        buildButtons(c, s, stage, cancelled: cancelled, gap: next + 1)
        buildNotes(c, s, stage, oldVersion: version != nil)
        buildStamp(s, version: version)

        if s.stale { for it in items[bodyStart...] { it.alphaValue = 0.42 } }
    }

    /// 标题那行和它上面的一条
    private func buildHeader(_ c: AICard, _ s: AICardState, _ stage: AICardViewRules.Stage, version: (index: Int, latest: AICardState)?,
                             cancelled: Bool, canvasNote: String?) {
        let ro = stage.readOnly, collapsed = mode == .collapsed, confirm = c.type == .confirm
        var badges: [AICBadge] = []
        if s.stale { badges.append(AICBadge("已过时", .outline)) }
        if c.replaces != nil && !s.stale { badges.append(AICBadge("更正", .fix)) }
        if !s.changes.isEmpty && !s.stale && !collapsed {
            let b = AICBadge(changesOpen ? "刚更新" : "刚更新 · 改了啥", .update)
            b.makeButton { [weak self] in self?.localChange { self?.changesOpen.toggle() } }
            badges.append(b)
        } else if !s.changes.isEmpty && !s.stale {
            badges.append(AICBadge("刚更新", .update))
        }
        // 你正在操作时报上来的新版 / 撤回：顶上一条，点了才换
        var headerGap: CGFloat = 0
        if let v = version {
            // 在看以前的一版：顶上一条「在看第 2 / 3 版 · 回到最新」
            let when = v.latest.history[v.index].at.map { "（\(Self.stamp($0))）" } ?? ""
            add(AICUpdateBarItem(text: "在看第 \(v.index + 1) / \(v.latest.versionCount) 版\(when)，只能看", action: "回到最新") { [weak self] in
                self?.showVersion(nil)
            }, gap: 0)
            headerGap = 10
        } else if !ro && !s.stale, let bar = pendingBar(s) {
            add(bar, gap: 0)
            headerGap = 10
        }
        if s.dropped != nil { headerGap = 10 }
        let note = AICardViewRules.note(c, s, canvasNote: canvasNote, previousRound: previousRound)
        let canIgnore = AICardViewRules.canIgnore(s, ignorable: ignorable, readOnly: ro)
        let h = AICHeaderItem(icon: confirm ? nil : c.icon, dot: confirm, title: c.title, strong: confirm && !collapsed,
                              badges: badges, note: note, chevron: collapsible && !ro ? !collapsed : nil,
                              titleLines: collapsed ? 1 : 3, ignore: canIgnore ? { [weak self] in self?.onIgnore?() } : nil, ignoreLook: s.ignored ? .restore : c.isDecision ? .ignore : .close,
                              comment: onComment != nil && !ro && !collapsed ? { [weak self] in self?.onComment?() } : nil, cancelled: cancelled)
        h.onToggle = collapsible && !ro ? { [weak self] in self?.onToggleCollapse?() } : nil
        header = h
        add(h, gap: headerGap)
    }

    /// 正文要用的：卡片、状态，和点了以后做什么
    private func bodyContext(_ c: AICard, _ s: AICardState, _ stage: AICardViewRules.Stage, oldVersion: Bool) -> AICardBodyContext {
        AICardBodyContext(
            card: c, state: s, readOnly: stage.readOnly, oldVersion: oldVersion, tonesOpen: tonesOpen, openRows: openRows,
            button: { [unowned self] key, a in button(key, a, AICardViewRules.button(key, a, c, s, stage)) },
            row: { [unowned self] i, r in rowLook(r, AICardViewRules.row(i, r, c, s, stage)) },
            onFold: { [weak self] i in self?.localChange { self?.openRows.formSymmetricDifference([i]) } },
            setTonesOpen: { [weak self] open in self?.localChange { self?.tonesOpen = open } },
            onTone: { [weak self] i in self?.onTone?(i) },
            onSelectOption: { [weak self] i in self?.onSelectOption?(i) },
            onReopen: { [weak self] in self?.onReopen?() },
            onNoneHint: { [weak self] in self?.onNoneHint?() })
    }

    /// 底部按钮（TapKite 自己办成了、能撤销的，后面跟一个「撤销」：和插入草稿以后旁边的「撤销」一个样子；卡片已经用完的不给）
    private func buildButtons(_ c: AICard, _ s: AICardState, _ stage: AICardViewRules.Stage, cancelled: Bool, gap: CGFloat) {
        guard !c.actions.isEmpty && !s.stale else { return }
        var bs: [AICButton] = []
        for (i, a) in c.actions.enumerated() {
            let key = "a\(i)"
            bs.append(button(key, a, cancelled ? AICardViewRules.cancelled(key, a, c, s, stage) : AICardViewRules.button(key, a, c, s, stage)))
            if let m = AICardViewRules.undo(key, s, readOnly: stage.readOnly) {
                let u = AICButton(title: "撤销", shown: s.busy.contains(key) ? "撤销中…" : "撤销", symbol: "arrow.uturn.backward", look: .tertiary, busy: s.busy.contains(key))
                u.enabled = !s.busy.contains(key)
                u.onPress = { [weak self] in self?.fireUndo(key, m) }
                bs.append(u)
            }
        }
        add(AICButtonsItem(bs), gap: gap)
    }

    /// 按钮下面的几行：没办成的原因、到对话里继续、自动重试、失败和「改一下」
    private func buildNotes(_ c: AICard, _ s: AICardState, _ stage: AICardViewRules.Stage, oldVersion: Bool) {
        // TapKite 自己办的按钮（卡片底部、选项里的）没办成 / 撤销没成：和交回 Agent 没办成一样，下面一个琥珀框写原因（按钮照旧能再点）。
        // 清单里那几行的写在行里
        let linkFails = AICardViewRules.linkFailures(s)
        if !linkFails.isEmpty, !s.stale, !oldVersion {
            add(AICBoxItem(AIC.text(linkFails.joined(separator: "\n"), AIC.font(12), AIC.amberText, wrap: true, lineHeight: 1.45), style: .fail), gap: 10)
        }

        // 只凭记录画、要交回 Agent 的按钮没人接：那几个按钮是灰的，这里说一句去哪接着办
        if AICardViewRules.needsConversation(c, s, stage) {
            add(AICNoteItem("到对话里继续", symbol: "bubble.left", color: AIC.t3), gap: 9)
        }

        if let note = AICardViewRules.retryNote(s, readOnly: stage.readOnly) {
            add(AICNoteItem(note, symbol: "arrow.clockwise", color: AIC.amberText), gap: 9)
        }

        // 失败的原因（按钮那行变琥珀「重试」，下面一行写为什么）；自动重试了 3 次还不行的，后面给「改一下」
        if let text = AICardViewRules.failure(s) {
            add(AICBoxItem(AIC.text(text, AIC.font(12), AIC.amberText, wrap: true, lineHeight: 1.45), style: .fail), gap: 10)
            // 拍过板的选项卡不画按钮：没办成（停下了、没回报）时琥珀的「重试」没处放，只剩一行原因、什么都按不了 → 在原因下面补上那个按钮
            if let again = AICardViewRules.retryAfterPick(c, s, stage) {
                add(AICButtonsItem([button(again.key, again.action, AICardViewRules.button(again.key, again.action, c, s, stage))]), gap: 8)
            }
            if s.retried > 0 && !stage.readOnly {
                let fix = AICButton(title: "改一下", shown: "改一下", symbol: "pencil", look: .normal, busy: false)
                fix.onPress = { [weak self] in self?.onFix?() }
                add(AICButtonsItem([fix]), gap: 8)
            }
        }
    }

    /// 右下角一行小字：最后一次到 / 更新的时间（今天的只写几点，别的日子带月日）；有以前的版本时两边是翻版本的小箭头
    private func buildStamp(_ s: AICardState, version: (index: Int, latest: AICardState)?) {
        if let v = version {
            let n = v.latest.versionCount
            let it = AICVersionItem(Self.versionText(index: v.index, of: n, at: s.updatedAt, updated: v.index > 0),
                                    canPrev: v.index > 0, canNext: true,
                                    onPrev: { [weak self] in self?.showVersion(v.index - 1) },
                                    onNext: { [weak self] in self?.showVersion(v.index + 1 < v.latest.history.count ? v.index + 1 : nil) })
            add(it, gap: 7)
            stampLine.show()
        } else if !s.history.isEmpty {
            let n = s.versionCount
            let it = AICVersionItem(Self.versionText(index: n - 1, of: n, at: s.updatedAt, updated: true),
                                    canPrev: true, canNext: false,
                                    onPrev: { [weak self] in self?.showVersion(s.history.count - 1) }, onNext: {})
            add(it, gap: 7)
            stampLine.show(version: it)
        } else if let t = s.updatedAt {
            let it = AICStampItem((s.version > 1 ? "更新于 " : "") + Self.stamp(t))
            add(it, gap: 7)
            stampLine.show(stamp: it)
        } else {
            stampLine.show()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stampLine.windowChanged()
    }

    // MARK: 视图卡

    func queueCanvasRefresh() {
        guard !canvasRefreshQueued else { return }
        canvasRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.canvasRefreshQueued = false
            self.snap = nil
            self.refresh()
            self.onHeightChange?()
        }
    }

    /// 在画布里按、拖、松开 = 指针在动（在操作）
    func reportCanvasMove() {
        lastMoveReport = CACurrentMediaTime()
        onPointerMove?()
    }

    /// 视图卡的画布（没有 / 只显示 alt 时 nil）
    var canvasView: AICanvasView? { viewHost.canvasView }
    /// 视图卡的积木（测试用）
    var viewBlocksView: AIViewBlocksView? { viewHost.viewItem?.body as? AIViewBlocksView }
    /// 画布下面那行「已拦住…」（测试用）
    var canvasNoteText: String? { viewHost.canvasBlockNote }

    /// 停掉画布（卡片从栏里拿掉、关卡片时）
    func tearDown() { viewHost.stop() }

    /// 飞进「用过的」的静态图：cacheDisplay 画不出画布的网页（在另一个进程里画）→ 拍之前把画布最后一张截图盖上去
    override func snapshotImage() -> NSImage? {
        let c = viewHost.viewItem?.superview === contentView ? canvasView : nil
        let covered = c?.beginSnapshot() ?? false
        defer { if covered { c?.endSnapshot() } }
        return super.snapshotImage()
    }

    // MARK: 按钮

    /// 照算好的样子做一个按钮
    private func button(_ key: String, _ a: AICardAction, _ f: AICardButtonFace) -> AICButton {
        let b = AICButton(title: a.title, shown: f.shown, symbol: a.icon, look: f.look, busy: f.busy)
        b.key = key
        b.enabled = f.enabled
        b.dim = f.dim
        if let tip = f.toolTip { b.toolTip = tip }
        b.onPress = { [weak self] in self?.fire(key) }
        return b
    }

    private func fire(_ key: String) {
        guard let card, let a = card.action(for: key) else { return }
        // 「失败的是哪个按钮」认最近按的那个：只是去看的不算（在办的那个没办成，不能算到「打开目录」头上）
        if !AICardSet.looksOnly(a) { lastFired = key }
        onAction?(key, a)
    }

    /// 点了 TapKite 自己办成的那件旁边的「撤销」：交出去的还是原来那个按钮的 key，带上撤销地址（外壳 / AICardSet 交给 AICardLinks）
    private func fireUndo(_ key: String, _ m: AICardLinkMark) {
        guard let u = m.undo else { return }
        onAction?(key, AICardAction(title: "撤销", kind: .open, style: .tertiary, url: u, busy: "撤销中…", done: "已撤销",
                                    icon: "arrow.uturn.backward", tapkite: .undoLink))
    }

    /// 清单 / 对象卡的一行：照算好的样子做按钮和下面的几行小字
    private func rowLook(_ r: AICardRow, _ f: AICardRowFace) -> AICRowLook {
        AICRowLook(row: r, buttons: f.buttons.map { button($0.key, $0.action, $0.face) }, settled: f.settled, notes: f.notes.map { n in
            AICRowNote(n.text, kind: n.failed ? .failed : .done,
                       undo: n.undo.map { u in { [weak self] in self?.fireUndo(u.key, u.mark) } }, undoBusy: n.undo?.busy ?? false)
        })
    }

    /// 「不用了」办成了（见 AICardViewRules.dismissed）
    static func dismissed(_ actions: [(key: String, action: AICardAction)], _ s: AICardState) -> Bool { AICardViewRules.dismissed(actions, s) }

    /// 顶上那条：撤回 →「这张撤回了：原因 · 收起」；新版 →「有更新：第一处新值（等 N 处）· 换上」
    private func pendingBar(_ s: AICardState) -> AICUpdateBarItem? {
        guard let p = AICardViewRules.pending(s) else { return nil }
        return AICUpdateBarItem(text: p.text, action: p.action) { [weak self] in self?.onApplyPending?() }
    }

    /// 蓝点：没看过、没撤回、没过时才有；看过时散开淡掉（照稿里 lvAnim）
    private func updateDot(fade: Bool) {
        let show = unseen && state?.dropped == nil && state?.stale != true
        if !show && fade && !unseenDot.isHidden && !AIMotion.reduceMotion, let host = layer {
            unseenDot.burst(in: host)
        }
        unseenDot.isHidden = !show
    }

    /// 左上角蓝点现在看不看得见（测试用）
    var showsUnseenDot: Bool { !unseenDot.isHidden }

    /// 顶上那条现在写的字（测试用；没有时 nil）
    var pendingBarText: String? { items.compactMap { $0 as? AICUpdateBarItem }.first?.text }

    /// 卡片上的按钮 / 选项 / 小标签被按下（它们自己接 mouseDown）
    func reportTouch() { onTouch?() }

    override func mouseEntered(with event: NSEvent) {
        guard !hovering else { return }
        hovering = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard hovering else { return }
        hovering = false
        onHover?(false)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let now = CACurrentMediaTime()
        guard now - lastMoveReport >= 0.2 else { return }
        lastMoveReport = now
        onPointerMove?()
    }

    /// 自动重试那行小字（测试用；没有时 nil）
    var retryNoteText: String? { items.compactMap { $0 as? AICNoteItem }.first?.text }

    /// 清单第 i 行的灰字是不是折着（测试用：nil = 放得下、不用折）
    func rowFolded(_ i: Int) -> Bool? {
        _ = layoutItems(contentWidth)
        return items.compactMap { $0 as? AICRowsItem }.first?.folded(i)
    }
    /// 点清单第 i 行的「展开全文 / 收起」（测试用）
    func toggleRowFold(_ i: Int) { localChange { openRows.formSymmetricDifference([i]) } }
    /// 画了键值那几行（测试用）
    var showsKV: Bool { items.contains { $0 is AICKVItem } }

    // MARK: 点击与长按（随航触摸转过来的也是鼠标事件）

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        // 点在卡片上（标题那行是收起 / 展开、摞起那行是翻页，不算）= 看过
        if let p = downAt, !headerHit(p), !accessoryHit(p) { onTouch?() }
        longFired = false
        longTimer?.invalidate()
        let t = Timer(timeInterval: Self.longPressDelay, repeats: false) { [weak self] _ in self?.longPressTimerFired() }
        RunLoop.main.add(t, forMode: .common)
        longTimer = t
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - d.x, p.y - d.y) > Self.longPressSlop {
            longTimer?.invalidate()
            longTimer = nil
            downAt = nil       // 挪开了：既不算长按也不算点击
        }
    }

    override func mouseUp(with event: NSEvent) {
        longTimer?.invalidate()
        longTimer = nil
        let start = downAt
        downAt = nil
        if longFired { longFired = false; return }      // 长按已经触发：这次点击吞掉
        guard start != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if headerHit(p) { onToggleCollapse?() }
    }

    private func longPressTimerFired() {
        longTimer = nil
        guard downAt != nil, onLongPress != nil else { return }
        longFired = true
        flash()
        onLongPress?()
    }

    /// 全屏层转来的长按（随航触摸）：全屏层已经等过一次长按，这里不再等 0.48 秒，直接按长按处理。
    /// 点在按钮、选项那行、小标签上（这些自己处理按下）返回 false
    func performLongPress(atWindowPoint wp: NSPoint) -> Bool {
        guard onLongPress != nil, state?.dropped == nil, let sv = superview else { return false }
        guard let hit = hitTest(sv.convert(wp, from: nil)) else { return false }
        var v: NSView? = hit
        while let cur = v, cur !== self {
            if let t = cur as? AICTap, t.onPress != nil { return false }
            if cur === headerAccessory { return false }
            v = cur.superview
        }
        longTimer?.invalidate()
        longTimer = nil
        downAt = nil
        flash()
        onLongPress?()
        return true
    }

    /// 点在 headerAccessory（摞起那行）上
    private func accessoryHit(_ p: NSPoint) -> Bool {
        guard let a = headerAccessory, a.superview != nil else { return false }
        return a.convert(a.bounds, to: self).contains(p)
    }

    /// 点在标题那行上（收起时整张都算）
    private func headerHit(_ p: NSPoint) -> Bool {
        guard collapsible, mode != .readOnly, state?.dropped == nil, bounds.contains(p) else { return false }
        let top = insets.top + accessoryOffset
        if headerAccessory != nil && p.y < top - 4 { return false }
        if mode == .collapsed { return true }
        // 标题那行（顶上有「有更新」那条时它在下面）
        if let h = header, h.superview != nil {
            let hf = h.convert(h.bounds, to: self)
            return p.y >= hf.minY - 4 && p.y <= hf.maxY + 6
        }
        return p.y <= top + AICHeaderItem.rowHeight + 6
    }
}
