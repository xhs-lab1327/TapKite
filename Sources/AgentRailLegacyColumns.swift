// AgentRailLegacyColumns.swift — 卡片栏的旧排法：摊开 / 收起 / 摞起 / 往里扩成两列（v3.5「卡片栏：放在旁边」）。
// 应用里已经是卡片夹（AgentFolder.swift），只有 AnswerDemo 把 AgentCardShell.usesFolder 关掉时还走这里。
// 要删的时候：AgentRailLegacy*.swift 一起删，再去掉 AgentRail 里的 legacy、AgentRailModel 里除 folder / notes 以外的那些
//
// - 从上到下：栏头（要你拍板的 + 结果卡 ≥ 3 张时：「卡片 N · ● k 件等你」+ 摊开 / 收起 / 摞起，不跟着滚动）→
//   等你确认的（权限确认卡）→ 决策卡（这一轮的，再是上一轮带过来的）→ 一摞要你拍板的（≥ 2 张时外壳给 deck）→
//   「处理过 N 件」（一摞里拍过板的，每件一行：待发 / 在做 / 等着重试 / ✓ / 没成功）→ 点开看的那一行的原卡（只读）→
//   结果卡 →「用过的」一节 → 点开看的那张（只读）。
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
// - 底边那条（AgentRailNoticeBlock，不跟着滚）：你在翻卡片栏时新到的「新到 N 条」/ 看过的卡在看不见的地方更新了「更新了 N 张」，
//   箭头指向第一张；点了外壳带你去看。
// - 边做边报要的几样：滚动区收到滚动事件（滚轮 / 触控板 / 随航转来的）记成「你在滚」（lastUserScroll，报 .userScrolled，滚完 0.7 秒内的
//   位置变化也报）；shown(id) 某张露没露出来（≥ 60pt 或 60%）、在上面还是下面、收没收成一行；reveal(id) 滚到它（程序滚的不算你滚）；
//   flash(id) 蓝色亮一下；卡片上点了 / 指针进出 / 点了「换上」都转成事件报给外壳。
// 排出哪些块、什么顺序、各在哪，是纯规则（AgentRailLegacyPlan.swift）；飞进「用过的」「处理过」见 AgentRailLegacyFlights.swift。
// 坐标：对外 CG，窗口里翻转。
import Cocoa
import QuartzCore

final class AgentRailLegacyColumns {
    private typealias G = AgentRailLegacyGeometry

    var onEvent: ((AgentRailEvent) -> Void)?
    /// 滚动位置变了（程序滚的也算）
    var onScrolled: (() -> Void)?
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

    private let root: NSView
    private let window: AnswerWindow
    private let cards: AgentRailCards
    fileprivate let outer = AgentRailColumn(width: AgentRailGeometry.width)
    fileprivate let inner = AgentRailColumn(width: AgentRailLegacyGeometry.innerWidth)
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
    private var rowIDs: Set<String> = []
    /// 「处理过」里点开看的那张原卡（只读）
    private(set) var rowView: AICardView?
    private var rowID: String?
    private(set) var openView: AICardView?
    private var openID: String?
    private let usedView = AIUsedSectionView(width: AgentRail.width)
    /// 上一次每块在哪（0 外面那列、1 里面那列、2 摞里）：换了地方的当新出现的块淡入，不从旧坐标动过去
    private var placeOf: [ObjectIdentifier: Int] = [:]
    private lazy var flights = AgentRailLegacyFlights(window: window, usedView: usedView, processed: processed)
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

    init(root: NSView, window: AnswerWindow, cards: AgentRailCards) {
        self.root = root
        self.window = window
        self.cards = cards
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
    }

    private var pileIDs: [String] = []

    // MARK: 内容

    /// 排法里的一块是哪个视图
    private func view(_ b: AgentRailLegacyBlock) -> NSView {
        switch b {
        case .card(let id): return cards.card(id)
        case .note(let id): return cards.note(id)
        case .deck: return deckPile
        case .deckSpread: return deckSpreadBlock
        case .processed: return processed
        case .openRow: return rowView!
        case .pile: return pile
        case .spread: return spread
        case .leftBehind: return leftBehind
        case .used: return usedView
        case .openUsed: return openView!
        }
    }

    /// 按模型更新各块（还没排位置）。was：上一次栏里的卡；返回这一次的（决策卡 + 结果卡；摞起时没显示的也在）
    func apply(_ m: AgentRailModel, side: AgentRailSide, was topIDs: [String], animated: Bool) -> [String] {
        let plan = AgentRailLegacyPlan(.init(m))
        let two = m.layout == .two
        let deckIDs = m.deck?.cards.map(\.id) ?? []
        let newTop = m.top.map(\.id) + deckIDs + m.results.map(\.id)
        let newRows = Set(m.processed?.rows.map(\.id) ?? [])
        if animated && !AgentShellStyle.reduceMotion {
            // 一摞里刚拍了板的那张：记下原来的样子和位置，变成「处理过」里的一行之后飞过去
            for id in newRows.subtracting(rowIDs) {
                guard let v = cards.views[id], v.isDescendant(of: outer.doc), v.frame.height > 0, let img = v.snapshotImage() else { continue }
                flights.rows.append((id, img, v.convert(v.bounds, to: outer.doc)))
            }
        }
        rowIDs = newRows
        // 刚用完的决策卡：记下原来的样子和位置，换成「用过的」一行之后飞过去（减弱动态效果时那一行只绿一下）
        let justUsed = AgentRailLegacyPlan.justUsed(m.used.map(\.id), was: topIDs, now: newTop)
        if AgentShellStyle.reduceMotion {
            flights.flashes += justUsed
        } else if animated {
            for id in justUsed {
                guard let v = cards.views[id], v.superview === outer.doc, v.frame.height > 0,
                      let item = m.used.first(where: { $0.id == id }), item.dropped == nil, !item.stale,
                      let img = v.snapshotImage() else { continue }
                flights.used.append((id, img, v.frame))
            }
        }

        func card(_ e: AgentRailEntry, width: CGFloat) -> AICardView {
            let v = cards.card(e.id)
            if v.width != width { v.width = width }
            if v.mode != e.mode { v.mode = e.mode }
            if v.previousRound != e.previousRound { v.previousRound = e.previousRound }
            if v.unseen != e.unseen { v.unseen = e.unseen }
            if v.ignorable != e.ignorable { v.ignorable = e.ignorable }
            v.update(card: e.card, state: e.state)
            return v
        }

        var pileCard: AICardView?
        var deckCard: AICardView?
        for e in m.top { _ = card(e, width: outer.width) }
        // 一摞要你拍板的：叠着（最上面那张 + 后面露边角）或摊开（全部整张）；下面是「处理过 N 件」
        if let d = m.deck, let first = d.cards.first {
            if d.spread {
                deckSpreadBlock.update(count: d.cards.count)
                for e in d.cards { _ = card(e, width: outer.width) }
                deckTopID = nil
            } else {
                let v = card(first, width: outer.width)
                deckCard = v
                // 换了最上面那张（拍了板翻走、稍后、忽略、撤销回来）：新的一张从扇形里升上来；旧的先拍下来（头上那行还没换字）
                if let old = deckTopID, old != first.id, deckPile.superview != nil, animated || AgentShellStyle.reduceMotion {
                    pendingRise = true
                    // 稍后 / 忽略：旧的那张掀开、塞回后面；撤销回来的（旧的还在一摞里、新的是刚撤销的）反着来；拍了板的飞进「处理过」，不留影子
                    deckDirection = AgentRailLegacyPlan.deckTurn(from: old, to: first.id, deck: deckIDs, was: topIDs)
                    deckGhost = newRows.contains(old) ? nil : deckPile.snapshotTop()
                }
                deckHeader.update(index: d.index, total: d.total, later: d.later, canDefer: d.canDefer, canIgnore: d.canIgnore)
                deckTopID = first.id
                deckPile.setCard(v, count: d.cards.count)
            }
        } else {
            deckTopID = nil
        }
        if let p = m.processed {
            processed.update(p)
            if let o = m.openRow {
                if rowID != o.id || rowView == nil {
                    rowView?.tearDown()
                    rowView?.removeFromSuperview()
                    let v = cards.makeCard(id: o.id)
                    v.collapsible = false
                    rowView = v
                    rowID = o.id
                }
                rowView?.mode = .readOnly
                rowView?.update(card: o.card, state: o.state)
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
            for e in m.results { _ = card(e, width: inner.width) }
            pileIDs = []
        case .pile:
            let k = plan.pileIndex!
            let e = m.results[k]
            let v = card(e, width: outer.width)
            pileCard = v
            pileIDs = m.results.map(\.id)
            // 换了最上面那张：旧的那张滑出去塞回后面、新的从扇形里升上来（第一次摞起时不动）；旧的先拍下来（头上那行还没换字）
            if let old = pileTopID, old != e.id, pile.superview != nil, animated || AgentShellStyle.reduceMotion {
                pendingFlip = AgentRailLegacyPlan.pileTurn(from: old, to: k, in: m.results.map(\.id))
                flipGhost = pile.snapshotTop()
            }
            pileHeader.update(index: k, count: m.results.count, unseen: m.results.map { m.unseen.contains($0.id) })
            pileTopID = e.id
            pile.setCard(v, count: m.results.count)
        case .list:
            for e in m.results { _ = card(e, width: outer.width) }
            pileIDs = []
        }
        if pileCard == nil { pileTopID = nil }
        // 摞里那张：标题上面多一行「摞着 i / n」/「要你拍板 i / n」，不能单独收起；别的卡复原
        for (_, v) in cards.views where v !== pileCard && v !== deckCard {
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
        if let lb = m.leftBehind { leftBehind.update(lb) }
        if !m.used.isEmpty {
            usedView.update(items: m.used)
            usedView.openID = m.openUsed?.id
        }
        if let o = m.openUsed {
            if openID != o.id || openView == nil {
                openView?.tearDown()
                openView?.removeFromSuperview()
                let v = cards.makeCard(id: o.id)
                v.collapsible = false
                openView = v
                openID = o.id
            }
            // 照外壳给的来：一般是只读；忽略了 / 关掉了的点开照样能按，标题那行有「放回去」
            // （以前这里一律只读：外壳说能按也按不了，「放回去」也出不来）
            openView?.mode = o.mode
            openView?.ignorable = o.ignorable
            openView?.update(card: o.card, state: o.state)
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
            cards.note(n.id).update(n, orphan: plan.orphans.contains(n.id))
        }
        cards.keepNotes(liveNotes)

        let keep = Set(newTop)
        let outerNext = plan.outer.map(view), innerNext = plan.inner.map(view)
        cards.keepCards { id, _ in keep.contains(id) }
        var place: [ObjectIdentifier: Int] = [:]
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
        return newTop
    }

    private var headerFresh = false
    private var noticeFresh = false

    /// 换成卡片夹：这里的块全拿掉
    func clear() {
        for b in outer.blocks + inner.blocks { b.removeFromSuperview() }
        outer.blocks = []
        inner.blocks = []
        isTwo = false
        inner.scroll.isHidden = true
        header.removeFromSuperview()
        notice.removeFromSuperview()
        hasHeader = false
        hasNotice = false
        cards.keepNotes([])
        for v in [rowView, openView].compactMap({ $0 }) { v.tearDown(); v.removeFromSuperview() }
        rowView = nil; rowID = nil; openView = nil; openID = nil
        cards.keepCards { _, _ in false }
        pile.setCard(nil, count: 0)
        deckPile.setCard(nil, count: 0)
        pileTopID = nil; deckTopID = nil; pileIDs = []; rowIDs = []
        placeOf = [:]; targetFrames = [:]
    }

    func tearDownCanvases() {
        rowView?.tearDown()
        openView?.tearDown()
    }

    /// 只读点开看的那张里的画布
    func canvasView(for id: String) -> AICanvasView? {
        (openID == id ? openView?.canvasView : nil) ?? (rowID == id ? rowView?.canvasView : nil)
    }

    /// 栏头 + 两列里高的那列 + 底边那条
    var contentHeight: CGFloat {
        G.content(body: max(outer.contentHeight, isTwo ? inner.contentHeight : 0), header: hasHeader, notice: hasNotice)
    }

    var width: CGFloat { isTwo ? G.twoWidth : AgentRail.width }

    // MARK: 位置

    /// width：几列的总宽；height：窗口（真正的，不是临时大框 shownHeight）多高；off：真正的顶边在临时大框里往下多少
    func layout(width W: CGFloat, height: CGFloat, shownHeight: CGFloat, off: CGFloat, side: AgentRailSide, animated anim: Bool, fade: Bool) {
        let m = AgentRail.margin
        if hasHeader {
            header.frame = NSRect(x: m.left, y: off + m.top, width: W, height: G.headerHeight)
            if headerFresh && (anim || fade) { AgentShellStyle.appear(header) }
        }
        headerFresh = false
        // 底边那条：贴着（真正的）窗口底边（留出下面的边），不跟着滚
        if hasNotice {
            let f = NSRect(x: m.left, y: off + height - m.bottom - G.noticeHeight, width: W, height: G.noticeHeight)
            if anim && !noticeFresh && notice.frame.width > 0 && notice.frame != f {
                AIMotion.animateFrame(notice, to: f)
            } else {
                notice.frame = f
            }
            if noticeFresh && (anim || fade) { AgentShellStyle.appear(notice) }
        }
        noticeFresh = false
        // 滚动区：从栏头下面到底边那条上面；没有底边那条时到临时大框的底
        let body = G.body(off: off, frameHeight: height, shownHeight: shownHeight, header: hasHeader, notice: hasNotice)
        // 两列：放右边时里面那列在左（挨着中间一列），放左边时在右
        let x = G.columnX(two: isTwo, side: side)
        layoutColumn(outer, x: x.outer, bodyTop: body.top, bodyBottom: body.bottom, animated: anim, fade: fade, delay: 0)
        if isTwo { layoutColumn(inner, x: x.inner, bodyTop: body.top, bodyBottom: body.bottom, animated: anim, fade: fade, delay: 0.1) }
        updateFades()
        flights.run(in: outer.doc)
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
    }

    private func layoutColumn(_ c: AgentRailColumn, x: CGFloat, bodyTop: CGFloat, bodyBottom: CGFloat,
                              animated anim: Bool, fade: Bool = false, delay: CFTimeInterval) {
        let m = AgentRail.margin
        let w = c.width
        let sf = NSRect(x: x, y: bodyTop, width: w + m.left + m.right, height: max(0, bodyBottom - bodyTop))
        c.scroll.frame = sf
        // 文档：上下留出窗口的边（块上面的光、下面的阴影），左右也是
        let docH = max(c.contentHeight + m.top + m.bottom, sf.height)
        c.doc.frame = NSRect(x: 0, y: 0, width: sf.width, height: docH)
        for (b, f) in zip(c.blocks, G.frames(c.heights, width: w)) {
            targetFrames[ObjectIdentifier(b)] = f
            let isFresh = c.fresh.remove(ObjectIdentifier(b)) != nil
            if anim && !isFresh && b.frame.width > 0 && b.frame != f {
                // 高度 / 位置变化：340ms ease-out（玻璃跟着一起长高 / 变矮，见 AIMotion.animateFrame）
                AIMotion.animateFrame(b, to: f)
            } else {
                b.frame = f
            }
            if isFresh && (anim || fade) { AgentShellStyle.appear(b, delay: anim ? delay : 0) }
        }
        c.fresh.removeAll()
        // 滚动位置不超出内容
        let maxY = max(0, docH - c.scroll.contentView.bounds.height)
        if c.scroll.contentView.bounds.minY > maxY {
            c.scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            c.scroll.reflectScrolledClipView(c.scroll.contentView)
        }
    }

    // MARK: 边缘虚化

    private func updateFades() {
        AgentRail.applyFades(outer.blocks, in: outer.scroll, padTop: AgentRail.margin.top, padBottom: AgentRail.margin.bottom)
        if isTwo { AgentRail.applyFades(inner.blocks, in: inner.scroll, padTop: AgentRail.margin.top, padBottom: AgentRail.margin.bottom) }
    }

    // MARK: 命中

    /// 看得见的各块（CG）：一摞算上后面露出来的边角
    func blockRectsCG() -> [CGRect] {
        var out: [CGRect] = []
        if hasHeader, header.superview != nil {
            out.append(ScreenGeometry.toCG(window.convertToScreen(header.convert(header.bounds, to: nil))))
        }
        if hasNotice, notice.superview != nil {
            out.append(ScreenGeometry.toCG(window.convertToScreen(notice.convert(notice.bounds, to: nil))))
        }
        for c in isTwo ? [outer, inner] : [outer] {
            let vis = c.scroll.contentView.bounds
            let box = NSRect(x: vis.minX, y: vis.minY + AgentRail.margin.top, width: vis.width,
                             height: max(0, vis.height - AgentRail.margin.top - AgentRail.margin.bottom))
            for b in c.blocks {
                let shown = (b as? AgentPileView).map { $0.convert($0.drawnRect, to: c.doc) } ?? b.frame
                let r = shown.intersection(box)
                guard !r.isNull, r.height > 1 else { continue }
                out.append(ScreenGeometry.toCG(window.convertToScreen(c.doc.convert(r, to: nil))))
            }
        }
        return out
    }

    // MARK: 露没露出来、带你去看

    func shown(_ id: String) -> (visible: Bool, above: Bool, collapsed: Bool)? {
        guard window.isVisible, window.alphaValue > 0.01, let v = cards.views[id], let (block, c) = placed(v) else { return nil }
        let vis = c.scroll.contentView.bounds
        var f = target(block)
        if block === pile || block === deckPile {
            f = NSRect(x: f.minX, y: f.minY + AgentPileView.padTop, width: f.width, height: max(0, f.height - AgentPileView.padTop - AgentPileView.padBottom))
        }
        let s = G.shown(f, visible: vis)
        return (s.visible, s.above, v.mode == .collapsed)
    }

    /// 卡片视图在哪一列、以哪一块排着（摞里只有最上面那张算，块是整摞）
    private func placed(_ v: AICardView) -> (NSView, AgentRailColumn)? {
        if v.superview === pile { return pile.card === v && pile.superview === outer.doc ? (pile, outer) : nil }
        if v.superview === deckPile { return deckPile.card === v && deckPile.superview === outer.doc ? (deckPile, outer) : nil }
        if v.superview === outer.doc { return (v, outer) }
        if isTwo && v.superview === inner.doc { return (v, inner) }
        return nil
    }

    /// 滚到这张，返回有没有滚（见 AgentRail.reveal）
    func reveal(_ id: String, animated: Bool) -> Bool {
        guard let v = cards.views[id], let (block, c) = placed(v) else { return false }
        let clip = c.scroll.contentView
        let vis = clip.bounds
        let y = G.revealY(target(block), visible: vis, docHeight: c.doc.frame.height)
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
        guard let v = cards.views[id], let (block, _) = placed(v) else { return nil }
        return target(block)
    }
}

// MARK: - 一列（滚动区 + 文档 + 块）

fileprivate final class AgentRailColumn {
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

    var heights: [CGFloat] { blocks.map { AgentRail.blockHeight($0, width: width) } }
    var contentHeight: CGFloat { AgentRailLegacyGeometry.column(heights) }
}

private extension AgentRailLegacyPlan.Input {
    init(_ m: AgentRailModel) {
        self.init(top: m.top.map(\.id), deck: m.deck?.cards.map(\.id), deckSpread: m.deck?.spread ?? false, results: m.results.map(\.id), layout: m.layout,
                  processed: m.processed != nil, openRow: m.openRow != nil, leftBehind: m.leftBehind != nil, used: !m.used.isEmpty, openUsed: m.openUsed != nil,
                  notes: m.notes.map(\.id))
    }
}

// MARK: - 外壳和 AnswerDemo 还直接问 AgentRail 要的那几样

extension AgentRail {
    static var twoWidth: CGFloat { AgentRailLegacyGeometry.twoWidth }
    static func twoRoom(visible vis: CGRect, column: CGFloat) -> Bool { AgentRailLegacyGeometry.twoRoom(visible: vis, column: column) }
    var isTwo: Bool { legacy.isTwo }
    var hasHeader: Bool { legacy.hasHeader }
    var hasNotice: Bool { legacy.hasNotice }
    var header: AgentRailHeaderBlock { legacy.header }
    var spread: AgentSpreadBlock { legacy.spread }
    var notice: AgentRailNoticeBlock { legacy.notice }
    var pileTopID: String? { legacy.pileTopID }
    var lastUserScroll: CFTimeInterval { legacy.lastUserScroll }
    var pile: AgentPileView { legacy.pile }
    var pileHeader: AgentPileHeader { legacy.pileHeader }
    var deckTopID: String? { legacy.deckTopID }
    var deckPile: AgentPileView { legacy.deckPile }
    var deckHeader: AgentDeckHeader { legacy.deckHeader }
    var deckSpreadBlock: AgentDeckSpreadBlock { legacy.deckSpreadBlock }
    var processed: AgentProcessedBlock { legacy.processed }
    var leftBehind: AgentLeftBehindBlock { legacy.leftBehind }
    var openCardView: AICardView? { legacy.openView }
    /// 「处理过」里点开看的那张原卡（只读）
    var rowCardView: AICardView? { legacy.rowView }
    /// 外面那列 / 里面那列现在的块（测试用）
    var outerBlocks: [NSView] { legacy.outer.blocks }
    var innerBlocks: [NSView] { legacy.inner.blocks }
    var outerScroll: NSScrollView { legacy.outer.scroll }
    func blockFrame(_ id: String) -> NSRect? { isFolder ? nil : legacy.blockFrame(id) }
}
