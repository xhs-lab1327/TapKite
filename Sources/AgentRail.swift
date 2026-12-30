// AgentRail.swift — Agent 对话卡片旁边的卡片栏（v3.5「卡片栏：放在旁边」）
//
// - 一个透明的子窗口（AnswerWindow，挂在中间一列的窗口下面：拖动卡片时一起走），顶上和问题胶囊对齐，
//   最多到屏幕可见区底边，放不下就自己滚动（边缘虚化：每块各自加遮罩，见 AIGlassBlock.fade）。
// - 卡片下面的标注（AgentCardNoteBlock，外壳给 notes）：跟在它那张卡后面（摞着的跟在那一摞后面，两列时在它那一列）；
//   卡片不在栏里（用过的、处理过的）时单独排在「用过的」前面，开头写卡片标题。输入框里的事转成 .note 报给外壳。
// - 放哪边：AgentRail.fit（照审阅页 railFit）——离手指远的那边；放不下就把整张卡往里挪（≤140pt，拖过的卡不挪），再不行换边。
//   设置里能固定左 / 右（Settings.aiCardRailSide）。两列时外沿不动、往里扩，中间一列往外让（外壳做）。
// - 阴影：窗口自己画（AnswerWindow 透明 + hasShadow），块之间、四周的空白完全透明，点击 / 随航轻点穿透到下面的应用；
//   块外面只剩确认卡的琥珀光晕。滚动区和文档视图在空白处不接点击（两列的滚动区左右有重叠）。
// - 视图卡的画布：卡片视图自己管（自检、停掉看不见的网页进程）；拿掉的卡（用过的、撤回的…）先 tearDown 停掉画布；
//   关卡片时 tearDownCanvases()。画布的事件（交回改、桥、再画一次、放大…）转成 .canvas 报给外壳。
// 只管画和报告：状态都在外壳（AgentCardShell），外壳改完状态调 apply + layout。坐标：对外 CG，窗口里翻转。
// 分在几个文件里：
//   AgentRailModel（外壳给的内容、报回去的事）、AgentRailGeometry（放哪边、虚化到哪，纯规则）、AgentRailCards（卡片和标注的视图）、
//   AgentFolder（卡片夹，应用里只有这一种）、AgentCanvasEnlarge（放大看画布）；
//   AgentRailLegacy*（旧排法：摊开 / 收起 / 摞起 / 两列，只有 AnswerDemo 还走，以后整个删）
import Cocoa
import QuartzCore

final class AgentRail {
    typealias Side = AgentRailSide

    static let width = AgentRailGeometry.width
    static let margin = AgentRailGeometry.margin

    let window = AnswerWindow(clear: true)
    var onEvent: ((AgentRailEvent) -> Void)?
    /// 滚动位置变了（程序滚的也算）：外壳看要不要补亮一下
    var onScrolled: (() -> Void)?
    private(set) var isEmpty = true
    private(set) var side: Side = .right

    private let root = AgentShellFlipped()
    private let cards = AgentRailCards()
    /// 旧排法的那些块（卡片夹时都空着）
    let legacy: AgentRailLegacyColumns
    /// 卡片夹（外壳给了 AgentRailModel.folder 时只放这一块）
    let folder = AgentFolderView()
    private(set) var isFolder = false
    private var folderFresh = false
    private var topIDs: [String] = []
    private var usedIDs: [String] = []

    init() {
        root.wantsLayer = true
        window.contentView = root
        legacy = AgentRailLegacyColumns(root: root, window: window, cards: cards)
        cards.onEvent = { [weak self] e in self?.onEvent?(e) }
        legacy.onEvent = { [weak self] e in self?.onEvent?(e) }
        legacy.onScrolled = { [weak self] in self?.onScrolled?() }
        // 三指滑动有手指落在卡片栏上时，并入全屏层那组触摸一起识别（见 TouchHub）
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    // MARK: 内容

    /// 按模型更新各块（还没排位置）；返回内容总高度（含栏头，不含窗口四周的边）
    @discardableResult
    func apply(_ m: AgentRailModel, animated: Bool) -> CGFloat {
        if let f = m.folder { return applyFolder(f, notes: m.notes, animated: animated) }
        if isFolder { leaveFolder() }
        topIDs = legacy.apply(m, side: side, was: topIDs, animated: animated)
        usedIDs = m.used.map(\.id)
        isEmpty = m.isEmpty
        return contentHeight
    }

    /// 卡片夹：两列滚动区清空，只放卡片夹这一块；阅读区里那张卡在这里做好（事件照常从 cards 报出去）
    private func applyFolder(_ f: AgentFolderModel, notes: [AgentRailNote], animated: Bool) -> CGFloat {
        if !isFolder {
            isFolder = true
            legacy.clear()
            folder.onEvent = { [weak self] e in self?.onEvent?(.folder(e)) }
        }
        var reading: AICardView?
        if let e = f.reading {
            let v = cards.card(e.id) { v in
                v.chromeless = true
                v.collapsible = false
                v.keepsWithdrawn = true
            }
            if v.width != AgentFolderView.readWidth { v.width = AgentFolderView.readWidth }
            if v.mode != e.mode { v.mode = e.mode }
            if v.previousRound != e.previousRound { v.previousRound = e.previousRound }
            if v.unseen { v.unseen = false }
            if v.ignorable != e.ignorable { v.ignorable = e.ignorable }
            v.update(card: e.card, state: e.state)
            reading = v
        }
        cards.keepCards { _, v in v === reading }
        // 卡片下面的标注：点开的那张的跟在它下面，别的卡的（没点开着）开头写卡片标题、排在后面
        var blocks: [AgentCardNoteBlock] = []
        var liveNotes = Set<String>()
        for n in notes.sorted(by: { a, _ in a.id == f.reading?.id }) {
            liveNotes.insert(n.id)
            let nb = cards.note(n.id)
            nb.update(n, orphan: n.id != f.reading?.id)
            blocks.append(nb)
        }
        cards.keepNotes(liveNotes)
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
        cards.keepCards { _, _ in false }
        cards.keepNotes([])
        folder.update(AgentFolderModel(), card: nil, notes: [])
        folder.removeFromSuperview()
    }

    /// 标注的输入框拿到键盘、滚到看得见（外壳排完位置后调）
    func focusNote(_ id: String) {
        guard let b = cards.notes[id], b.superview != nil else { return }
        b.scrollToVisible(b.bounds.insetBy(dx: 0, dy: -12))
        b.focus()
    }
    /// 标注那一块（测试用）
    func noteView(for id: String) -> AgentCardNoteBlock? { cards.notes[id] }
    /// 现在有标注输入框在打字
    var isEditingNote: Bool { cards.notes.values.contains { $0.isEditingText } }

    /// 关卡片：所有画布停掉（网页进程关掉）
    func tearDownCanvases() {
        for v in cards.views.values { v.tearDown() }
        legacy.tearDownCanvases()
    }

    /// 某张卡里的画布（只读点开看的也算；放大用）
    func canvasView(for id: String) -> AICanvasView? {
        cards.views[id]?.canvasView ?? legacy.canvasView(for: id)
    }

    static func blockHeight(_ b: NSView, width w: CGFloat) -> CGFloat {
        if let c = b as? AICardView { return c.height(forWidth: w) }
        if let p = b as? AgentPileView { return p.height(forWidth: w) }
        if let g = b as? AIGlassBlock { return g.fittingHeight(forWidth: w) }
        return b.fittingSize.height
    }

    /// 内容总高（不含窗口四周的边）
    var contentHeight: CGFloat { isFolder ? folder.wantedHeight : legacy.contentHeight }

    /// 现在的总宽度（一列 380 / 两列 728）
    var currentWidth: CGFloat { isFolder ? folder.wantedWidth : legacy.width }

    // MARK: 位置

    /// x：卡片栏左边（CG，两列时是整个两列的左边）；top：顶边（和问题胶囊顶边对齐）；height：能用的高度（放不下就滚动）
    func layout(x: CGFloat, top: CGFloat, height: CGFloat, animated: Bool) {
        layoutGen += 1
        let gen = layoutGen
        let m = Self.margin
        let W = currentWidth
        let frameCG = AgentRailGeometry.window(x: x, top: top, width: W, height: height)
        let anim = animated && !AgentShellStyle.reduceMotion
        // 变矮时窗口先不缩（透明的，看不见），等块动完再缩：往上挪的块、收起的卡在动的时候不会被窗口底边裁掉
        var shownCG = frameCG
        if anim && window.isVisible { shownCG = AgentRailGeometry.whileMoving(from: ScreenGeometry.toCG(window.frame), to: frameCG) }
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
        } else {
            legacy.layout(width: W, height: frameCG.height, shownHeight: shownCG.height, off: off, side: side, animated: anim, fade: fade)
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

    // MARK: 边缘虚化

    /// 滚动区里每块的边缘虚化：能滚时，上面还有内容就顶边渐隐（18pt），下面还有就底边渐隐（34pt）；pad 是上下留白（完全透明）
    static func applyFades(_ blocks: [NSView], in scroll: NSScrollView, padTop: CGFloat, padBottom: CGFloat) {
        guard let doc = scroll.documentView else { return }
        let vis = scroll.contentView.bounds
        for b in blocks {
            let fade = AgentRailGeometry.fade(b.frame, visible: vis, docHeight: doc.frame.height, padTop: padTop, padBottom: padBottom)
                .map { AIBlockFade(start: $0.start, end: $0.end, topLen: $0.top, bottomLen: $0.bottom) }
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
        return legacy.blockRectsCG()
    }

    /// 点（CG）下的卡片（长按引用用）：两列、摞里那张都算
    func cardView(at p: CGPoint) -> AICardView? {
        guard window.isVisible else { return nil }
        let wp = window.convertPoint(fromScreen: ScreenGeometry.toNS(p))
        guard let hit = root.hitTest(wp) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if let c = cur as? AICardView { return c === legacy.openView || c === legacy.rowView ? nil : c }
            v = cur.superview
        }
        return nil
    }

    func windowPoint(_ p: CGPoint) -> NSPoint { window.convertPoint(fromScreen: ScreenGeometry.toNS(p)) }

    /// 测试 / 外壳用：某张卡的视图
    func view(for id: String) -> AICardView? { cards.views[id] }
    /// 模型里的顺序（决策卡 + 结果卡；摞起时没显示的也在）
    var orderedIDs: [String] { topIDs }
    var usedOrder: [String] { usedIDs }

    // MARK: 露没露出来、带你去看

    /// 某张卡现在在卡片栏里的样子：nil = 不在（摞在下面、没有这张、卡片栏没显示）；
    /// visible = 在滚动区里露出 ≥ 60pt（或它的 60%）；above = 在看得见的范围上面（底边那条的箭头朝上）；collapsed = 收成了一行
    func shown(_ id: String) -> (visible: Bool, above: Bool, collapsed: Bool)? {
        // 卡片夹：只有阅读区里正读的那张算露在眼前；清单里的一行不算看过
        if isFolder { return window.isVisible && window.alphaValue > 0.01 && folder.readingID == id && cards.views[id] != nil ? (true, false, false) : nil }
        return legacy.shown(id)
    }

    /// 滚到这张（已经整张看得见就不动）：在上面 → 顶边对齐（让开渐隐）；在下面 → 放得下就底边对齐，放不下顶边对齐。返回有没有滚
    @discardableResult
    func reveal(_ id: String, animated: Bool) -> Bool {
        isFolder ? false : legacy.reveal(id, animated: animated)
    }

    /// 亮一下（蓝色描边 + 光晕，1.5 秒淡掉）：摞里那张亮整摞最上面那张
    func flash(_ id: String) {
        cards.views[id]?.flash(AgentShellStyle.rgb(0x3fb0ff))
    }

    // MARK: 放哪边（照审阅页 railFit）

    /// 见 AgentRailGeometry.fit
    static func fit(visible vis: CGRect, left: CGFloat, column: CGFloat, fingerX: CGFloat?, sticky: Side?, setting: String,
                    shift: Bool, railWidth: CGFloat = AgentRail.width) -> (side: Side, left: CGFloat) {
        AgentRailGeometry.fit(visible: vis, left: left, column: column, fingerX: fingerX, sticky: sticky, setting: setting, shift: shift, railWidth: railWidth)
    }

    func setSide(_ s: Side) { side = s }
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
