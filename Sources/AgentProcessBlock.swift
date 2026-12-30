// AgentProcessBlock.swift — 过程块：这一轮在做什么，点开看每一步
import Cocoa
import QuartzCore

fileprivate typealias S = AgentShellStyle

final class AgentProcessBlock: AIGlassBlock {
    var onToggle: (() -> Void)?
    var onToggleInterjections: (() -> Void)?
    /// 点了计划里的第 i 件：带你去看它那张卡
    var onChip: ((Int) -> Void)?
    /// 点了第一行的「改成新对话」
    var onSplit: (() -> Void)?
    /// 点了插话那行的「改成新对话」（最近那句插话其实是想另起一个对话）
    var onSplitInterjection: (() -> Void)?
    /// 块里自己开合了一截（一段的每一步、后面再放一批、一段长的话、插话的回复）：外壳重排，高度带着玻璃一起动
    var onLayoutChange: (() -> Void)?

    private var model = AgentProcessModel()
    private let head = AgentShellTap(label: "过程")
    private var icons: [NSView] = []
    private let title = AgentShellText()
    private let sub = AgentShellText()
    private let spinner = AgentShellSpinner(side: 16)
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 12, weight: .semibold, color: AgentShellStyle.t3)
    private let waitDot = AgentShellFlipped()
    private lazy var chips = AgentProcessChips(host: contentView)
    private lazy var ints = AgentProcessInterjections(host: contentView)
    private let stepsLine = AgentShellFlipped()
    private let metaline = AgentShellText()

    /// 一段一次最多放多少步、一次最多放多少句话（见 AgentRunPaging、AgentProcessPlan）
    static let stepPage = AgentRunPaging.page
    static let messagePage = AgentProcessPlan.messagePage
    /// 点开的那一段，每一步往里缩一点（看得出是哪一行底下的）
    static let stepIndent: CGFloat = 16
    /// 一步下面「子任务 · N 步」那一行缩进多少（箭头对着那一步的标题），子任务里的每一步再往里缩
    static let groupIndent: CGFloat = 30
    static let subIndent: CGFloat = 40
    /// 点了「更早的 N 句话」：新放进来的那一批有多高（外壳重排后把滚动位置往下挪这么多，眼前那几行留在原处）
    var onEarlierSteps: ((CGFloat) -> Void)?
    /// 刚点开了一段、前面还有没放进来的：最新的那一步在这一行，外壳把它滚到眼前（收到的是过程块里的那一行）
    var onShowLatest: ((NSView) -> Void)?
    private let stream = AgentProcessStream()
    /// 这一次 update 是块里自己开合的（一段、再放一批、长的话、插话的回复）：新出来的淡入、拿掉的原处淡出
    private var animateBody = false
    private var lastTitle = ""
    private let viaRow = AgentProcessViaRow()
    var splitButton: AgentShellTap { viaRow.splitButton }
    /// 工具小图标上次画的是什么：流式输出时每 40ms 刷一次，没变就不重建
    private var iconsKey = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        viaRow.onSplit = { [weak self] in self?.onSplit?() }
        contentView.addSubview(viaRow)
        contentView.addSubview(viaRow.hair)
        head.hoverColor = nil
        head.pressColor = nil
        head.pressScales = false        // 整行开合：照稿里 .act-row:active 只变淡，不缩
        head.onPress = { [weak self] in self?.onToggle?() }
        [title, sub, spinner, chevron, waitDot].forEach(head.addSubview)
        waitDot.wantsLayer = true
        waitDot.layer?.backgroundColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.cornerRadius = 4
        waitDot.layer?.shadowColor = AgentShellStyle.amber.cgColor
        waitDot.layer?.shadowOpacity = 1
        waitDot.layer?.shadowRadius = 5
        waitDot.layer?.shadowOffset = .zero
        contentView.addSubview(head)
        chips.onPress = { [weak self] i in self?.onChip?(i) }
        ints.onToggle = { [weak self] in self?.onToggleInterjections?() }
        ints.onSplit = { [weak self] in self?.onSplitInterjection?() }
        ints.onFold = { [weak self] in self?.refreshBody() }
        contentView.addSubview(ints.head)
        stepsLine.wantsLayer = true
        stepsLine.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        contentView.addSubview(stepsLine)
        contentView.addSubview(metaline)
        contentView.addSubview(stream.earlier)
        stream.onFold = { [weak self] in self?.refreshBody() }
        stream.onMore = { [weak self] in
            guard let self else { return }
            self.update(self.model)
            _ = self.layoutItems(self.contentView.bounds.width)
        }
        stream.onEarlierSteps = { [weak self] dy in self?.onEarlierSteps?(dy) }
        stream.onShowLatest = { [weak self] v in self?.onShowLatest?(v) }
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("过程")
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 360, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var currentTitle: String { model.title }
    var currentSub: String { model.sub }

    // MARK: 测试用

    /// 标题那行现在写的字（点开着在跑时是「进行中」+ 说了几句、做了几步）
    var shownTitle: String { title.text.string }
    var shownSub: String { sub.isHidden ? "" : sub.text.string }
    /// 没放进来的更早的话有几句
    var hiddenMessageCount: Int { model.expanded ? stream.plan.hidden : 0 }
    var earlierButton: AgentShellTap { stream.earlier }
    var earlierTitle: String { stream.earlierText.text.string }
    /// 现在放进窗口的每一步（点开了的那几段里的）
    var shownSteps: [AgentItemView] { stream.pieces.compactMap { if case .step(let v, _) = $0 { return v }; return nil } }
    var shownStepCount: Int { shownSteps.count }
    /// 折起来的那几行（按先后，不含在跑时最下面那行）
    var runLineViews: [AgentRunLine] { stream.pieces.compactMap { if case .run(let l, let x) = $0, l !== stream.liveLine, x == 0 { return l }; return nil } }
    /// 一步下面「子任务 · N 步」那几行（按先后）
    var groupLineViews: [AgentRunLine] { stream.pieces.compactMap { if case .run(let l, let x) = $0, x > 0 { return l }; return nil } }
    /// 在跑时最下面那行（没放 = nil）
    var liveLineView: AgentRunLine? { stream.pieces.contains { if case .run(let l, _) = $0 { return l === stream.liveLine }; return false } ? stream.liveLine : nil }
    /// 说的话（按先后，放进来的）
    var messageViews: [AgentFoldText] { stream.pieces.compactMap { if case .message(let v) = $0 { return v }; return nil } }
    /// 点开的段最上面「前面还有 N 步」
    var moreButtons: [AgentShellTap] { stream.pieces.compactMap { if case .more(let b, _) = $0 { return b }; return nil } }
    /// 插话下面的回复
    var replyViews: [AgentFoldText] { ints.rows.compactMap { ($0 as? AgentReplyRow)?.text } }
    /// 点开后这一条从上到下：说的话「说：」、折着 / 开着的段「› / ⌄ N 步 · …」、每一步「· 」、在跑的那行「◌ 」、更早的话「↑ 」
    var streamLines: [String] {
        stream.pieces.map { p in
            switch p {
            case .item(let v): return "□ " + ((v as? AgentNoteView)?.text ?? String(describing: type(of: v)))
            case .earlier: return "↑ " + earlierTitle
            case .message(let v): return "说" + (v.caption.map { "（↪ \($0)）" } ?? "") + "：" + v.fullText
            case .run(let l, let x): return (x > 0 ? "  " : "") + (l === stream.liveLine ? "◌ " + l.line : (l.open ? "⌄ " : "› ") + l.line)
            case .step(let v, let x): return (x > Self.stepIndent ? "    · " : "· ") + ((v as? AgentToolRow)?.titleText ?? (v as? AgentNoteView)?.text ?? "")
            case .more(let b, let x): return (x > Self.stepIndent ? "    ＋ " : "＋ ") + (b.accessibilityLabel() ?? "")
            }
        }
    }
    /// 测试用：计划里每件现在的样子（标题、状态、有没有蓝点）
    var chipLooks: [AgentProcessModel.Chip] { model.chips }
    /// 测试用：第一行「接着问 · 带上了 …」（没有 = nil）
    var viaLine: String? { viaRow.line }
    /// 测试用：那段字排成了几行（最多 2）
    var viaLines: Int { viaRow.lines }
    static func interjectionsTitle(_ texts: [String]) -> String { AgentBlockText.interjectionsTitle(texts) }

    func update(_ m: AgentProcessModel) {
        // 点开 / 收起整块、插话：在窗口里看得见时带开合动效（高度由外壳带着玻璃一起动）
        let animate = window?.isVisible == true && bounds.height > 0 && m.headless == model.headless
        let toggled = animate && m.expanded != model.expanded
        let intsToggled = animate && m.interjectionsOpen != model.interjectionsOpen && !m.interjections.isEmpty
        model = m
        head.isHidden = m.headless
        let ins = m.headless ? NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14) : NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        if ins.top != insets.top { insets = ins }
        viaRow.update(m.via)
        // 工具小图标：最多 3 个，叠着放
        let ik = m.icons.prefix(3).joined(separator: ",")
        if ik != iconsKey {
            iconsKey = ik
            icons.forEach { $0.removeFromSuperview() }
            icons = m.icons.prefix(3).map(makeIcon)
        }

        // 点开以后那一条先排出来（点开着在跑时，标题那行写说了几句、做了几步）
        if !m.expanded { stream.reset() }
        let next = m.expanded ? stream.build(m) : []
        let h = AgentProcessHead(title: m.title, sub: m.sub, openTitle: m.openTitle, expanded: m.expanded, live: m.live != nil,
                                 spinning: m.spinning, waiting: m.waiting, progress: stream.progress)
        let titleChanged = h.title != lastTitle && !lastTitle.isEmpty
        lastTitle = h.title
        title.text = S.text(h.title, S.font(13.5, .medium), S.t1)
        sub.text = S.text(h.sub, S.font(12), S.t3)
        sub.isHidden = h.sub.isEmpty
        spinner.isHidden = !h.spinner
        waitDot.isHidden = !h.waitDot
        chevron.isHidden = !h.chevron
        chevron.image = S.symbol(m.expanded ? "chevron.up" : "chevron.down", 12, .semibold)
        if toggled { AIMotion.flipChevron(chevron) }
        head.setAccessibilityLabel(m.title)
        head.setAccessibilityValue(m.sub)
        head.setAccessibilityHelp(m.expanded ? "收起过程" : "展开过程：Agent 过程中说的话和每一段做了什么")
        if titleChanged, !S.reduceMotion {
            title.wantsLayer = true
            let t = CATransition()
            t.type = .push
            t.subtype = .fromTop          // 翻转图层：新的一步从下面推上来
            t.duration = AIMotion.switchNormal
            t.timingFunction = AIMotion.easeOut
            AIMotion.layer(title)?.add(t, forKey: "tick")
        }

        chips.update(m.chips)
        ints.update(m, inStream: stream.plan.replies, toggled: intsToggled) { _ = layoutItems(contentView.bounds.width) }

        // 点开以后那一条：新出来的放进来，不要了的拿掉
        let views = next.compactMap(\.view)
        let keep = Set(views.map { ObjectIdentifier($0) })
        let hiding = stream.pieces.compactMap(\.view).filter { !keep.contains(ObjectIdentifier($0)) && $0.superview === contentView }
        let lineWas = !stepsLine.isHidden, metaWas = !metaline.isHidden
        let earlier = stream.earlier
        let earlierWas = !earlier.isHidden
        stream.updateEarlier(expanded: m.expanded)
        // 开合的动效只做露在眼前的那一截：滚在外面的行直接拿掉 / 放上
        let view = viewport()
        if toggled && !m.expanded {
            // 收起：这一条、细线、用时那行原处淡出（块变矮时被裁掉）
            AIMotion.fadeOut(hiding + [stepsLine, metaline].filter { !$0.isHidden } + (earlierWas ? [earlier] : []), in: contentView, within: view)
            if lineWas { contentView.addSubview(stepsLine) }
            if metaWas { contentView.addSubview(metaline) }
            if earlierWas { contentView.addSubview(earlier) }
        } else if animateBody {
            AIMotion.fadeOut(hiding, in: contentView, within: view)
        } else {
            hiding.forEach { $0.removeFromSuperview() }
        }
        let fresh = views.filter { $0.superview !== contentView }
        for v in fresh { contentView.addSubview(v) }
        stream.pieces = next
        stepsLine.isHidden = !m.expanded
        metaline.isHidden = !m.expanded || m.elapsed == nil
        metaline.text = S.text(m.elapsed.map { "用时 \($0)" } ?? "", S.font(12), S.t3)
        if (toggled && m.expanded) || (animateBody && !fresh.isEmpty) {
            // 展开：先按最终位置排好，再淡入（玻璃长到哪露到哪）
            _ = layoutItems(contentView.bounds.width)
            let all: [NSView] = fresh + (toggled ? [stepsLine, metaline, earlier].filter { !$0.isHidden } : [])
            all.filter { v in view.map { v.frame.intersects($0) } ?? true }.forEach { AIMotion.fadeIn($0) }
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 块里自己开合了一截：重排这一条（看得见时新出来的淡入、拿掉的淡出），外壳跟着重排高度
    private func refreshBody() {
        animateBody = window?.isVisible == true && bounds.height > 0
        update(model)
        animateBody = false
        onLayoutChange?()
    }

    /// 露在眼前的范围（contentView 坐标，上下各多算 40pt）：开合的动效只做这一截
    private func viewport() -> NSRect? {
        let clip: NSView? = enclosingScrollView?.contentView ?? window?.contentView
        guard let clip else { return nil }
        return contentView.convert(clip.bounds, from: clip).insetBy(dx: 0, dy: -40)
    }

    private func makeIcon(_ name: String) -> NSView {
        let box = AgentShellFlipped()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(srgbRed: 0.24, green: 0.24, blue: 0.27, alpha: 1).cgColor
        box.layer?.cornerRadius = 7
        box.layer?.borderWidth = 2
        box.layer?.borderColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1).cgColor
        let i = AgentShellImage(symbol: name, size: 11, weight: .semibold, color: AgentShellStyle.t1)
        i.frame = NSRect(x: 0, y: 0, width: 24, height: 24)
        box.addSubview(i)
        head.addSubview(box)
        return box
    }

    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        var y0: CGFloat = 0
        if !viaRow.isHidden {
            let rowH = viaRow.place(width: w)
            viaRow.hair.isHidden = model.headless
            // 直接回答的一轮：只有这一行（下面没有细线、标题）
            if model.headless { return rowH }
            y0 = rowH + 8 + 10
        }
        // 第一行（标题）
        var x: CGFloat = 0
        for (i, b) in icons.enumerated() {
            b.frame = NSRect(x: CGFloat(i) * 17 - 2, y: 0, width: 28, height: 28)
            b.subviews.first?.frame = NSRect(x: 2, y: 2, width: 24, height: 24)
            x = b.frame.maxX + 10
        }
        let right = w - 22
        let ts = title.size(max(10, right - x))
        let ss = sub.isHidden ? .zero : sub.size(max(10, right - x))
        let textH = ts.height + (sub.isHidden ? 0 : ss.height + 1)
        let rowH = max(28, textH)
        title.frame = NSRect(x: x, y: floor((rowH - textH) / 2), width: ts.width, height: ts.height)
        sub.frame = NSRect(x: x, y: title.frame.maxY + 1, width: ss.width, height: ss.height)
        spinner.frame = NSRect(x: w - 17, y: floor((rowH - 16) / 2), width: 16, height: 16)
        chevron.frame = NSRect(x: w - 17, y: floor((rowH - 16) / 2), width: 16, height: 16)
        waitDot.frame = NSRect(x: w - 12, y: floor((rowH - 8) / 2), width: 8, height: 8)
        head.frame = NSRect(x: 0, y: y0, width: w, height: rowH)
        var y = y0 + rowH

        // 计划小标签、插话那一行
        y = chips.place(from: y, width: w)
        y = ints.place(from: y, width: w)

        // 点开以后那一条：说的话、折起来的一段（开着的下面是每一步）、在跑时最下面那行
        if !stepsLine.isHidden {
            y += 10
            stepsLine.frame = NSRect(x: 0, y: y, width: w, height: 1)
            y += 10
            y = stream.place(from: y, width: w)
            if !metaline.isHidden {
                let ms = metaline.size(w)
                y += stream.pieces.isEmpty ? 0 : 10
                metaline.frame = NSRect(x: 0, y: y, width: ms.width, height: ms.height)
                y += ms.height
            }
        }
        return y
    }
}
