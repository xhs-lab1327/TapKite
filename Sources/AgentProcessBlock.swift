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
    private let intsSplit = AgentShellTap(label: "把这句插话改成新对话")
    private let intsSplitLabel = AgentShellText()

    private var model = AgentProcessModel()
    private let head = AgentShellTap(label: "过程")
    private var icons: [NSView] = []
    private let title = AgentShellText()
    private let sub = AgentShellText()
    private let spinner = AgentShellSpinner(side: 16)
    private let chevron = AgentShellImage(symbol: "chevron.down", size: 12, weight: .semibold, color: AgentShellStyle.t3)
    private let waitDot = AgentShellFlipped()
    private var chips: [AgentShellTap] = []
    private let intsHead = AgentShellTap(label: "插话")
    private let intsChip = AgentShellChip("", outlined: true, size: 10.5)
    private let intsText = AgentShellText()
    private let intsChevron = AgentShellImage(symbol: "chevron.down", size: 10, weight: .semibold, color: AgentShellStyle.t3)
    private var intsRows: [NSView] = []
    /// 插话的回复点开看全文的那几句（第几句插话）：回复边写边更新时那几行会重建，开着的照旧开着
    private var openReplies = Set<Int>()
    private let stepsLine = AgentShellFlipped()
    private let metaline = AgentShellText()

    // 点开以后排成一条：Agent 过程中说的话整段写出来（旧的淡、最新的亮），两句话之间的工具调用折成一行「N 步 · …」，
    // 点了在原处展开这一段的每一步；在跑时最下面一行是此刻在做什么、这一段已经几步
    /// 一段一次最多放进窗口多少步：几百步的一段全放进来，点一下要卡一两秒（每一行都要进窗口、排版、淡入淡出），
    /// 之后系统画这几百层还要再卡几秒。只放这一段最后的一批（最新的在最下面），更早的收成最上面一行「前面还有 N 步」，点了往前再放一批
    static let stepPage = 40
    /// 一次最多放多少句说的话（连同它们之间折起来的那几行）：只放最后这些，更早的收成最上面一行「更早的 N 句话」，点了再放一批
    static let messagePage = 20
    /// 点开的那一段，每一步往里缩一点（看得出是哪一行底下的）
    static let stepIndent: CGFloat = 16
    /// 一步下面「子任务 · N 步」那一行缩进多少（箭头对着那一步的标题），子任务里的每一步再往里缩
    static let groupIndent: CGFloat = 30
    static let subIndent: CGFloat = 40
    /// 点了「更早的 N 句话」：新放进来的那一批有多高（外壳重排后把滚动位置往下挪这么多，眼前那几行留在原处）
    var onEarlierSteps: ((CGFloat) -> Void)?
    private let earlier = AgentShellTap(label: "更早的话")
    private let earlierText = AgentShellText()
    private enum Piece {
        /// 思考、计划、出错 / 权限那几行：原样放
        case item(AgentItemView)
        /// 「更早的 N 句话」
        case earlier
        /// Agent 过程中说的一段话
        case message(AgentFoldText)
        /// 折起来的一段 / 在跑时最下面那行（x = 0）；一步下面「子任务 · N 步」那一行（x = groupIndent）
        case run(AgentRunLine, CGFloat)
        /// 点开那一段里的每一步（x = stepIndent）；点开的子任务里的每一步（x = subIndent）
        case step(AgentItemView, CGFloat)
        /// 点开那一段 / 子任务最上面「前面还有 N 步」
        case more(AgentShellTap, CGFloat)
    }
    private struct Run { var key: String; var tools: [AgentToolRow]; var live: Bool }
    private enum Entry { case pinned(AgentItemView), item(AgentItemView), message(AgentNoteView), run(Run) }
    private var pieces: [Piece] = []
    private var msgViews: [ObjectIdentifier: AgentFoldText] = [:]
    private var runLines: [String: AgentRunLine] = [:]
    private var runMores: [String: AgentShellTap] = [:]
    /// 点过的段：开着 / 收着（没点过的按默认：整轮只有这一段、一句话都没说、又不在跑时开着，别的都折着）
    private var runOpen: [String: Bool] = [:]
    /// 开着的段要放多少步（stepPage 的倍数；没记 = 一批）
    private var runLimit: [String: Int] = [:]
    /// 开着的段从第几步放起（点开时定下：最后一批；之后新来的接在后面、前面放进来的不动；点「前面还有」往前挪一批）
    private var runFrom: [String: Int] = [:]
    /// 开着的段最下面那一行（点开时带你看到这里：最新的一步）
    private var runTail: [String: NSView] = [:]
    /// 刚点开了一段、前面还有没放进来的：最新的那一步在这一行，外壳把它滚到眼前（收到的是过程块里的那一行）
    var onShowLatest: ((NSView) -> Void)?
    private let liveLine = AgentRunLine(live: true)
    /// 点开以后从哪一句话开始放（anchored 之后不再变，跑着时新来的接在后面；nil = 从头放）
    private var firstMessage: ObjectIdentifier?
    private var anchored = false
    private var hiddenMessages = 0
    /// 说了几句、主 Agent 做了几步（子 Agent 里的不算）、有几步发起了子 Agent
    private var said = 0, toolCount = 0, groupCount = 0
    /// 回复已经作为一段话排在下面那一条里的插话（第几句）：插话那行下面不再重复写一遍回复
    private var streamReplies = Set<Int>()
    /// 这一次 update 是块里自己开合的（一段、再放一批、长的话、插话的回复）：新出来的淡入、拿掉的原处淡出
    private var animateBody = false
    private var lastTitle = ""
    // 接进来的这一轮：第一行（应用小图标 · 「接着问 · 带上了 …」·「改成新对话」），下面一条细线
    private let viaRow = AgentShellFlipped()
    private let viaIcon = NSImageView()
    /// 长的窗口标题最多折成 2 行（第 2 行放不下尾部省略），不再一行截断
    private let viaText = AgentShellText(wraps: true)
    let splitButton = AgentShellTap(label: "改成新对话")
    private let splitLabel = AgentShellText()
    private let viaHair = AgentShellFlipped()
    // 各部分上次画的是什么：流式输出时每 40ms 刷一次，没变的部分不重建（转圈不会一直重启）
    private var iconsKey = ""
    private var chipsKey = ""
    private var intsKey = ""
    private var viaShown: AgentRoundVia?

    override init(frame: NSRect) {
        super.init(frame: frame)
        insets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        viaIcon.wantsLayer = true
        viaIcon.layer?.cornerRadius = 4
        viaIcon.layer?.cornerCurve = .continuous
        viaIcon.layer?.masksToBounds = true
        splitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)     // 和 AgentRouter.splitTitle 一样（外壳不依赖判断逻辑）
        splitButton.addSubview(splitLabel)
        splitButton.baseColor = NSColor(white: 1, alpha: 0.1)
        splitButton.hoverColor = NSColor(white: 1, alpha: 0.17)
        splitButton.pressColor = NSColor(white: 1, alpha: 0.24)
        splitButton.setAccessibilityHelp("停掉这一轮，原对话回到问之前，这句在长按的地方另开一个新对话")
        splitButton.toolTip = "停掉这一轮，原对话回到问之前，这句在长按的地方另开"
        splitButton.onPress = { [weak self] in self?.onSplit?() }
        viaHair.wantsLayer = true
        viaHair.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        [viaIcon, viaText, splitButton].forEach(viaRow.addSubview)
        intsSplitLabel.text = S.text("改成新对话", S.font(11.5), S.t1)
        intsSplit.addSubview(intsSplitLabel)
        intsSplit.layer?.cornerRadius = 11
        intsSplit.baseColor = NSColor(white: 1, alpha: 0.1)
        intsSplit.hoverColor = NSColor(white: 1, alpha: 0.16)
        intsSplit.pressColor = NSColor(white: 1, alpha: 0.22)
        intsSplit.toolTip = "这句不是对这个对话说的：从这里拿掉，另开一个新对话"
        intsSplit.onPress = { [weak self] in self?.onSplitInterjection?() }
        intsSplit.isHidden = true
        contentView.addSubview(viaRow)
        contentView.addSubview(viaHair)
        viaRow.isHidden = true
        viaHair.isHidden = true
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
        intsHead.hoverColor = nil
        intsHead.pressColor = nil
        intsHead.pressScales = false
        intsHead.onPress = { [weak self] in self?.onToggleInterjections?() }
        [intsChip, intsText, intsChevron].forEach(intsHead.addSubview)
        contentView.addSubview(intsHead)
        stepsLine.wantsLayer = true
        stepsLine.layer?.backgroundColor = AgentShellStyle.hair.cgColor
        contentView.addSubview(stepsLine)
        contentView.addSubview(metaline)
        earlier.addSubview(earlierText)
        earlier.layer?.cornerRadius = 8
        earlier.baseColor = NSColor(white: 1, alpha: 0.05)
        earlier.hoverColor = NSColor(white: 1, alpha: 0.1)
        earlier.pressColor = NSColor(white: 1, alpha: 0.15)
        earlier.pressScale = 0.985
        earlier.isHidden = true
        earlier.onPress = { [weak self] in self?.showEarlierMessages() }
        contentView.addSubview(earlier)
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
    var hiddenMessageCount: Int { model.expanded ? hiddenMessages : 0 }
    var earlierButton: AgentShellTap { earlier }
    var earlierTitle: String { earlierText.text.string }
    /// 现在放进窗口的每一步（点开了的那几段里的）
    var shownSteps: [AgentItemView] { pieces.compactMap { if case .step(let v, _) = $0 { return v }; return nil } }
    var shownStepCount: Int { shownSteps.count }
    /// 折起来的那几行（按先后，不含在跑时最下面那行）
    var runLineViews: [AgentRunLine] { pieces.compactMap { if case .run(let l, let x) = $0, l !== liveLine, x == 0 { return l }; return nil } }
    /// 一步下面「子任务 · N 步」那几行（按先后）
    var groupLineViews: [AgentRunLine] { pieces.compactMap { if case .run(let l, let x) = $0, x > 0 { return l }; return nil } }
    /// 在跑时最下面那行（没放 = nil）
    var liveLineView: AgentRunLine? { pieces.contains { if case .run(let l, _) = $0 { return l === liveLine }; return false } ? liveLine : nil }
    /// 说的话（按先后，放进来的）
    var messageViews: [AgentFoldText] { pieces.compactMap { if case .message(let v) = $0 { return v }; return nil } }
    /// 点开的段最上面「前面还有 N 步」
    var moreButtons: [AgentShellTap] { pieces.compactMap { if case .more(let b, _) = $0 { return b }; return nil } }
    /// 插话下面的回复
    var replyViews: [AgentFoldText] { intsRows.compactMap { ($0 as? AgentReplyRow)?.text } }
    /// 点开后这一条从上到下：说的话「说：」、折着 / 开着的段「› / ⌄ N 步 · …」、每一步「· 」、在跑的那行「◌ 」、更早的话「↑ 」
    var streamLines: [String] {
        pieces.map { p in
            switch p {
            case .item(let v): return "□ " + ((v as? AgentNoteView)?.text ?? String(describing: type(of: v)))
            case .earlier: return "↑ " + earlierTitle
            case .message(let v): return "说" + (v.caption.map { "（↪ \($0)）" } ?? "") + "：" + v.fullText
            case .run(let l, let x): return (x > 0 ? "  " : "") + (l === liveLine ? "◌ " + l.line : (l.open ? "⌄ " : "› ") + l.line)
            case .step(let v, let x): return (x > Self.stepIndent ? "    · " : "· ") + ((v as? AgentToolRow)?.titleText ?? (v as? AgentNoteView)?.text ?? "")
            case .more(let b, let x): return (x > Self.stepIndent ? "    ＋ " : "＋ ") + (b.accessibilityLabel() ?? "")
            }
        }
    }

    func update(_ m: AgentProcessModel) {
        // 点开 / 收起整块、插话：在窗口里看得见时带开合动效（高度由外壳带着玻璃一起动）
        let animate = window?.isVisible == true && bounds.height > 0 && m.headless == model.headless
        let toggled = animate && m.expanded != model.expanded
        let intsToggled = animate && m.interjectionsOpen != model.interjectionsOpen && !m.interjections.isEmpty
        let oldInts = intsRows
        model = m
        head.isHidden = m.headless
        let ins = m.headless ? NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14) : NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        if ins.top != insets.top { insets = ins }
        if m.via != viaShown {
            viaShown = m.via
            rebuildVia(m.via)
        }
        // 工具小图标：最多 3 个，叠着放
        let ik = m.icons.prefix(3).joined(separator: ",")
        if ik != iconsKey {
            iconsKey = ik
            icons.forEach { $0.removeFromSuperview() }
            icons = m.icons.prefix(3).map(makeIcon)
        }

        // 点开以后那一条先排出来（点开着在跑时，标题那行写说了几句、做了几步）
        if !m.expanded { anchored = false; firstMessage = nil; hiddenMessages = 0; streamReplies = [] }
        let next = m.expanded ? buildStream(m) : []
        // 点开着在跑：此刻这一步写在最下面那行，标题只写「进行中」、灰字写说了几句做了几步，转圈也在下面那行
        let liveOpen = m.expanded && m.live != nil
        let shownTitle = liveOpen ? (m.openTitle ?? m.title) : m.title
        let shownSub = liveOpen ? progressSummary : m.sub
        let titleChanged = shownTitle != lastTitle && !lastTitle.isEmpty
        lastTitle = shownTitle
        title.text = S.text(shownTitle, S.font(13.5, .medium), S.t1)
        sub.text = S.text(shownSub, S.font(12), S.t3)
        sub.isHidden = shownSub.isEmpty
        spinner.isHidden = !m.spinning || liveOpen
        waitDot.isHidden = !(m.waiting && !m.spinning)
        chevron.isHidden = (m.spinning && !liveOpen) || m.waiting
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

        // 计划里的几件：✓ 来了卡片、琥珀点 等你拍板、转圈 在办、琥珀 ! 没办成、虚线圈 还没到；没看过的后面一个蓝点
        let ck = m.chips.map { "\($0.title)\u{1}\($0.state)\u{1}\($0.unseen)" }.joined(separator: "\u{2}")
        if ck != chipsKey {
            chipsKey = ck
            chips.forEach { $0.removeFromSuperview() }
            chips = m.chips.enumerated().map { i, c in makeChip(c, index: i) }
            chips.forEach(contentView.addSubview)
        }

        // 插话：一行「你插了 N 句」+ 最近一句，下面一小行是回复；点开看全部
        let nk = m.interjections.map { "\($0.text)\u{1}\($0.reply ?? "\u{0}")\u{1}\($0.cut)" }.joined(separator: "\u{2}") + "|\(m.interjectionsOpen)|\(m.interjectionSplit)"
            + "|" + streamReplies.sorted().map(String.init).joined(separator: ",")
        if nk != intsKey {
            intsKey = nk
            keepInts = intsToggled
            rebuildInterjections(m)
            keepInts = false
            if intsToggled {
                _ = layoutItems(contentView.bounds.width)
                AIMotion.flipChevron(intsChevron)
                // 一直在的那行回复（最近一句）不动；新出来的淡入，拿掉的原处淡出
                intsRows.forEach { AIMotion.fadeIn($0) }
                AIMotion.fadeOut(oldInts, in: contentView)
            }
        }

        // 点开以后那一条：新出来的放进来，不要了的拿掉
        let views = next.compactMap(Self.view(of:))
        let keep = Set(views.map { ObjectIdentifier($0) })
        let hiding = pieces.compactMap(Self.view(of:)).filter { !keep.contains(ObjectIdentifier($0)) && $0.superview === contentView }
        let lineWas = !stepsLine.isHidden, metaWas = !metaline.isHidden
        let earlierWas = !earlier.isHidden
        earlier.isHidden = !m.expanded || hiddenMessages == 0
        if hiddenMessages > 0 {
            let more = min(hiddenMessages, Self.messagePage)
            earlierText.text = S.text(more == hiddenMessages ? "更早的 \(hiddenMessages) 句话 · 都放出来" : "更早的 \(hiddenMessages) 句话 · 再看 \(more) 句", S.font(12), S.t2)
            earlier.setAccessibilityLabel(earlierText.text.string)
        }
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
        pieces = next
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

    private static func view(of p: Piece) -> NSView? {
        switch p {
        case .item(let v): return v
        case .earlier: return nil
        case .message(let v): return v
        case .run(let l, _): return l
        case .step(let v, _): return v
        case .more(let b, _): return b
        }
    }

    /// 点开着在跑时标题那行的灰字
    private var progressSummary: String {
        let groups = groupCount > 0 ? " · \(groupCount) 个子任务" : ""
        if said > 0 && toolCount > 0 { return "说了 \(said) 句 · 做了 \(toolCount) 步" + groups }
        if said > 0 { return "说了 \(said) 句" }
        return toolCount > 0 ? "做了 \(toolCount) 步" + groups : "刚开始"
    }

    /// 过程排成一条：思考、计划在最上面；Agent 说的话一段一段；两句话之间的工具调用（连着的）折成一段；出错、权限那几行原样放
    private func buildStream(_ m: AgentProcessModel) -> [Piece] {
        var es: [Entry] = []
        var tools: [AgentToolRow] = []
        func key(_ t: AgentToolRow) -> String { t.toolID + "\u{1}\(ObjectIdentifier(t).hashValue)" }
        func close() {
            guard let f = tools.first else { return }
            es.append(.run(Run(key: key(f), tools: tools, live: false)))
            tools = []
        }
        for v in m.steps {
            if let t = v as? AgentToolRow { tools.append(t); continue }
            close()
            if let n = v as? AgentNoteView, n.style == .progress { es.append(.message(n)) }
            else if v is AgentThoughtView || v is AgentPlanView { es.append(.pinned(v)) }
            else { es.append(.item(v)) }
        }
        // 在跑：最后这一段（最近一句话之后的）就是最下面那行
        if m.live != nil { es.append(.run(Run(key: tools.first.map(key) ?? "", tools: tools, live: true))) } else { close() }

        let messages: [AgentNoteView] = es.compactMap { if case .message(let n) = $0 { return n }; return nil }
        var runKeys = Set<String>()
        toolCount = 0
        groupCount = 0
        for e in es {
            guard case .run(let r) = e else { continue }
            runKeys.insert(r.key)
            toolCount += r.tools.count
            for t in r.tools where !(m.subSteps[t.toolID] ?? []).isEmpty {
                groupCount += 1
                runKeys.insert(Self.groupKey(t))
            }
        }
        said = messages.count
        // 只放最后一批话：点开时定下从哪一句放（跑着时新来的接在后面，前面放进来的不动）
        var start = 0
        if anchored, let f = firstMessage {
            if let i = messages.firstIndex(where: { ObjectIdentifier($0) == f }) { start = i } else { anchored = false }
        }
        if !anchored {
            start = max(0, messages.count - Self.messagePage)
            anchored = true
        }
        firstMessage = start > 0 ? ObjectIdentifier(messages[start]) : nil
        hiddenMessages = start
        let cut = start > 0 ? (es.firstIndex { if case .message(let n) = $0 { return n === messages[start] }; return false } ?? 0) : 0
        // 整轮只有一段、一句话都没说：点开整块就是要看这几步，这一段默认开着（在跑时它就是最下面那行，照样折着）
        let sole = runKeys.count == 1 && messages.isEmpty
        // 插话的回复已经是这一条里的一段话：那段上面写一小行「↪ 回你插的话」，插话那行下面就不再重复整段回复
        var replyOf: [ObjectIdentifier: Int] = [:]
        for (i, it) in m.interjections.enumerated() {
            guard let r = it.reply?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty,
                  let n = messages.first(where: { replyOf[ObjectIdentifier($0)] == nil && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == r }) else { continue }
            replyOf[ObjectIdentifier(n)] = i
        }
        streamReplies = []
        var out: [Piece] = []
        var pinned = 0
        for (i, e) in es.enumerated() {
            switch e {
            case .pinned(let v): out.append(.item(v)); pinned += 1
            case .item(let v): if i >= cut { out.append(.item(v)) }
            case .message(let n):
                guard i >= cut else { continue }
                var caption: String?
                if let k = replyOf[ObjectIdentifier(n)] {
                    streamReplies.insert(k)
                    // 最近那句插话的原话就写在上面「你插了 N 句」那行，不再重复；更早的写出是哪一句
                    caption = k == m.interjections.count - 1 ? "回你插的话" : "回你插的「\(S.oneLine(m.interjections[k].text))」"
                }
                out.append(.message(messageView(n, latest: n === messages.last, caption: caption)))
            case .run(let r): if i >= cut { out += runPieces(r, sole: sole, m: m) }
            }
        }
        if hiddenMessages > 0 { out.insert(.earlier, at: min(pinned, out.count)) }
        // 这一轮不再有的（换了一轮、工具作废了）不留着
        let msgKeys = Set(messages.map { ObjectIdentifier($0) })
        msgViews = msgViews.filter { msgKeys.contains($0.key) }
        runLines = runLines.filter { runKeys.contains($0.key) }
        runMores = runMores.filter { runKeys.contains($0.key) }
        runOpen = runOpen.filter { runKeys.contains($0.key) }
        runLimit = runLimit.filter { runKeys.contains($0.key) }
        runFrom = runFrom.filter { runKeys.contains($0.key) }
        runTail = runTail.filter { runKeys.contains($0.key) }
        return out
    }

    /// Agent 说的一段话：最新那句亮，之前的淡；长的先露 6 行，点这段展开
    private func messageView(_ n: AgentNoteView, latest: Bool, caption: String?) -> AgentFoldText {
        let k = ObjectIdentifier(n)
        let v: AgentFoldText
        if let o = msgViews[k] { v = o } else {
            v = AgentFoldText(foldLines: 6, limitLines: 8)
            v.onToggle = { [weak self] in self?.refreshBody() }
            msgViews[k] = v
        }
        v.set(n.text.trimmingCharacters(in: .whitespacesAndNewlines), font: S.font(13), color: latest ? S.t1 : S.t2, lineHeight: 1.5)
        v.caption = caption
        return v
    }

    /// 一段工具调用：折着一行；开着的下面放这一段最后的一批（stepPage，最新的在最下面），更早的收成最上面「前面还有 N 步」
    private func runPieces(_ r: Run, sole: Bool, m: AgentProcessModel) -> [Piece] {
        let line: AgentRunLine
        if r.live { line = liveLine } else if let l = runLines[r.key] { line = l } else { line = AgentRunLine(); runLines[r.key] = line }
        let open = !r.tools.isEmpty && (runOpen[r.key] ?? (sole && !r.live))
        let groups = r.tools.filter { !(m.subSteps[$0.toolID] ?? []).isEmpty }
        if r.live {
            // 在跑的这一步发起了子 Agent：标题下面一小行写子 Agent 此刻在做什么（做了几步）
            let sub = r.tools.last { $0.isRunning && !(m.subSteps[$0.toolID] ?? []).isEmpty }.map { t -> String in
                let kids = m.subSteps[t.toolID] ?? []
                return kids.last(where: \.isRunning).map { "子任务在做：" + S.oneLine($0.titleText) + " · 做了 \(kids.count) 步" } ?? "子任务做了 \(kids.count) 步"
            }
            line.setLive(m.live ?? "", steps: r.tools.count, open: open, sub: sub)
        } else {
            line.setFold(steps: r.tools.count, hint: Self.hint(r.tools), open: open, extra: groups.isEmpty ? nil : "\(groups.count) 个子任务")
        }
        let key = r.key
        line.onPress = r.tools.isEmpty ? nil : { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, 0)]
        guard open else { return out }
        let from = firstStep(key, total: r.tools.count)
        if let b = moreRow(key, hidden: from, x: Self.stepIndent) { out.append(b) }
        for t in r.tools[from...] {
            out.append(.step(t, Self.stepIndent))
            // 这一步发起了子 Agent：下面一行「子任务 · N 步」，点了在它下面展开子 Agent 的每一步（一次放一批）
            if let kids = m.subSteps[t.toolID], !kids.isEmpty { out += groupPieces(t, kids) }
        }
        runTail[key] = out.last.flatMap(Self.view(of:))
        return out
    }

    private static func groupKey(_ t: AgentToolRow) -> String { "子任务\u{1}" + t.toolID + "\u{1}\(ObjectIdentifier(t).hashValue)" }

    /// 一步下面「子任务 · N 步」那一行，开着时下面是子 Agent 最后的一批步骤（更早的收成最上面「前面还有 N 步」）
    private func groupPieces(_ parent: AgentToolRow, _ kids: [AgentToolRow]) -> [Piece] {
        let key = Self.groupKey(parent)
        let line: AgentRunLine
        if let l = runLines[key] { line = l } else { line = AgentRunLine(); runLines[key] = line }
        let open = runOpen[key] ?? false
        let now = kids.last(where: \.isRunning).map { S.oneLine($0.titleText) }
        line.setGroup(steps: kids.count, now: now, hint: Self.hint(kids), open: open)
        line.onPress = { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, Self.groupIndent)]
        guard open else { return out }
        let from = firstStep(key, total: kids.count)
        if let b = moreRow(key, hidden: from, x: Self.subIndent) { out.append(b) }
        out += kids[from...].map { Piece.step($0, Self.subIndent) }
        runTail[key] = out.last.flatMap(Self.view(of:))
        return out
    }

    /// 开着的一段从第几步放起。点开时定在最后一批的头上；之后新来的接在后面，前面放进来的不动（你正看着的不跳）。
    /// 跑着时接出来的比要的多出一整批了，才从前面收掉一批：开着放几个小时也不会攒到几百步（那样点一下又要卡几秒）
    private func firstStep(_ key: String, total: Int) -> Int {
        let want = runLimit[key] ?? Self.stepPage
        let tail = max(0, total - want)
        var from = min(runFrom[key] ?? tail, tail)
        if total - from > want + Self.stepPage { from = tail }
        runFrom[key] = from
        return from
    }

    /// 「前面还有 N 步 · 再看 40 步」（都放出来了 = nil）
    private func moreRow(_ key: String, hidden rest: Int, x: CGFloat) -> Piece? {
        guard rest > 0 else { return nil }
        let b = moreButton(key)
        let more = min(rest, Self.stepPage)
        let s = more == rest ? "前面还有 \(rest) 步 · 都放出来" : "前面还有 \(rest) 步 · 再看 \(more) 步"
        (b.subviews.first as? AgentShellText)?.text = S.text(s, S.font(12), S.t2)
        b.setAccessibilityLabel(s)
        return .more(b, x)
    }

    /// 折起来那一行的提示：这一段用到的前几样（每一步的标题，去重，按先后；一行放不下尾部省略，点开就是每一步）
    static func hint(_ tools: [AgentToolRow]) -> String {
        var seen: [String] = []
        for t in tools {
            let s = S.oneLine(t.titleText).trimmingCharacters(in: .whitespaces)
            if !s.isEmpty, !seen.contains(s) {
                seen.append(s)
                if seen.count == 6 { break }
            }
        }
        return seen.joined(separator: "、")
    }

    private func moreButton(_ key: String) -> AgentShellTap {
        if let b = runMores[key] { return b }
        let b = AgentShellTap(label: "前面的步骤")
        b.addSubview(AgentShellText())
        b.layer?.cornerRadius = 7
        b.baseColor = NSColor(white: 1, alpha: 0.05)
        b.hoverColor = NSColor(white: 1, alpha: 0.1)
        b.pressColor = NSColor(white: 1, alpha: 0.15)
        b.pressScale = 0.985
        b.onPress = { [weak self] in self?.showMoreSteps(key) }
        runMores[key] = b
        return b
    }

    private func toggleRun(_ key: String, to open: Bool) {
        runOpen[key] = open
        runLimit[key] = nil      // 收起、再点开：又只放最后一批
        runFrom[key] = nil
        runTail[key] = nil
        refreshBody()
        // 前面还有没放进来的（这一段很长）：点开先看到的是最新的一步，往上滑才是「前面还有 N 步」
        if open, (runFrom[key] ?? 0) > 0, let tail = runTail[key] { onShowLatest?(tail) }
    }

    /// 点了「前面还有 N 步」：往前再放一批，排在现在这些的上面（外壳把滚动位置往下挪，眼前那几步留在原处）
    private func showMoreSteps(_ key: String) {
        guard let b = runMores[key], let i = pieces.firstIndex(where: { if case .more(let x, _) = $0 { return x === b }; return false }) else { return }
        let anchor = pieces.indices.contains(i + 1) ? Self.view(of: pieces[i + 1]) : nil
        let y0 = anchor?.frame.minY ?? 0
        runLimit[key] = (runLimit[key] ?? Self.stepPage) + Self.stepPage
        runFrom[key] = max(0, (runFrom[key] ?? 0) - Self.stepPage)
        update(model)
        _ = layoutItems(contentView.bounds.width)
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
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

    /// 点了「更早的 N 句话」：再放一批进来，排在现在这些的上面
    private func showEarlierMessages() {
        guard model.expanded, hiddenMessages > 0 else { return }
        let messages = model.steps.compactMap { ($0 as? AgentNoteView).flatMap { $0.style == .progress ? $0 : nil } }
        let anchor = messageViews.first
        let y0 = anchor?.frame.minY ?? 0
        let target = max(0, hiddenMessages - Self.messagePage)
        firstMessage = target > 0 && messages.indices.contains(target) ? ObjectIdentifier(messages[target]) : nil
        anchored = true
        update(model)
        _ = layoutItems(contentView.bounds.width)
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
    }

    /// 插话展开 / 收起时先别拿掉旧的几行（开合动效要拍它们的静态图）
    private var keepInts = false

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

    private func makeChip(_ c: AgentProcessModel.Chip, index: Int) -> AgentShellTap {
        let tip: String
        switch c.state {
        case .done: tip = "做好了"
        case .wait: tip = "等你拍板"
        case .todo: tip = "还没做"
        case .running: tip = "在办"
        case .failed: tip = "没办成"
        }
        let v = AgentShellTap(label: c.title)
        v.layer?.cornerRadius = 13
        let warm = c.state == .wait || c.state == .failed
        v.baseColor = warm ? S.amber.withAlphaComponent(0.12) : NSColor(white: 1, alpha: c.state == .todo ? 0.04 : 0.08)
        v.hoverColor = warm ? S.amber.withAlphaComponent(0.18) : NSColor(white: 1, alpha: 0.12)
        v.pressColor = NSColor(white: 1, alpha: 0.16)
        let lead: NSView
        switch c.state {
        case .done: lead = AgentShellImage(symbol: "checkmark", size: 9.5, weight: .bold, color: AgentShellStyle.green)
        case .wait:
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = AgentShellStyle.amber.cgColor
            d.layer?.cornerRadius = 3.5
            d.layer?.shadowColor = AgentShellStyle.amber.cgColor
            d.layer?.shadowOpacity = 0.9
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            lead = d
        case .todo: lead = AgentShellImage(symbol: "circle.dashed", size: 10, weight: .medium, color: AgentShellStyle.t3)
        case .running: lead = AgentShellSpinner(side: 11)
        case .failed: lead = AgentShellImage(symbol: "exclamationmark", size: 9.5, weight: .bold, color: AgentShellStyle.amber)
        }
        let t = AgentShellText(S.text(c.title, S.font(12), c.state == .todo ? S.t3 : (warm ? S.amber : S.t1)))
        v.addSubview(lead)
        v.addSubview(t)
        if c.unseen {
            let d = AgentShellFlipped()
            d.wantsLayer = true
            d.layer?.backgroundColor = DSCard.info.cgColor
            d.layer?.cornerRadius = 3
            d.layer?.shadowColor = S.rgb(0x3fb0ff).cgColor
            d.layer?.shadowOpacity = 1
            d.layer?.shadowRadius = 3
            d.layer?.shadowOffset = .zero
            d.identifier = NSUserInterfaceItemIdentifier("unseen")
            v.addSubview(d)
        }
        v.toolTip = c.title + " · " + tip + (c.unseen ? " · 有没看过的" : "")
        v.setAccessibilityValue(tip + (c.unseen ? "，有没看过的" : ""))
        v.setAccessibilityHelp("看这件的卡片")
        v.onPress = { [weak self] in self?.onChip?(index) }
        return v
    }

    /// 测试用：计划里每件现在的样子（标题、状态、有没有蓝点）
    var chipLooks: [AgentProcessModel.Chip] { model.chips }
    /// 测试用：第一行「接着问 · 带上了 …」（没有 = nil）
    var viaLine: String? { viaRow.isHidden ? nil : viaShown?.text }
    /// 测试用：那段字排成了几行（最多 2）
    var viaLines: Int { viaRow.isHidden ? 0 : (viaText.frame.height > Self.viaLineHeight + 2 ? 2 : 1) }
    /// 一行、两行有多高：按带汉字的一行量（汉字走 PingFang，比西文字体的行高高一截，按字体的 ascender 算会只放得下一行）
    private static let viaLineHeight: CGFloat = ceil(S.text("国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    private static let viaTwoLines: CGFloat = ceil(S.text("国A\n国A", S.font(12, .semibold), S.t1, wrap: true)
        .boundingRect(with: CGSize(width: 1e4, height: 1e4), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)

    /// 第一行：标签第一段上色（接着问 绿 / 拿不准 琥珀 / 主会话 白，半粗），其余灰；「带上了」后面的地方亮一点
    private func rebuildVia(_ v: AgentRoundVia?) {
        viaRow.isHidden = v == nil
        viaHair.isHidden = v == nil
        guard let v else { return }
        if let b = v.bundleID, let img = S.appIcon(b) {
            viaIcon.image = img
            viaIcon.imageScaling = .scaleProportionallyUpOrDown
            viaIcon.contentTintColor = nil
        } else {
            viaIcon.image = S.symbol("arrow.turn.down.right", 10, .semibold)
            viaIcon.imageScaling = .scaleNone
            viaIcon.contentTintColor = S.t2
        }
        let s = NSMutableAttributedString()
        let parts = v.label.components(separatedBy: " · ")
        let lead: NSColor = v.tone == .unsure ? S.amber : v.tone == .main ? .white : S.green
        s.append(S.text(parts[0], S.font(12, .semibold), lead, wrap: true))
        // 上了色的第一段和后面隔一个半角空（照稿里 em 的 margin-right，不写「·」，给地方多留点位置）；读出来的照样是整行字
        if parts.count > 1 { s.append(S.text("\u{2002}" + parts.dropFirst().joined(separator: " · "), S.font(12), S.t2, wrap: true)) }
        if let p = v.place {
            s.append(S.text(AgentRoundVia.lead, S.font(12), S.t2, wrap: true))
            s.append(S.text(p, S.font(12, .medium), S.t1, wrap: true))
            s.append(S.text(AgentRoundVia.tail, S.font(12), S.t2, wrap: true))
        }
        viaText.text = s
        viaText.setAccessibilityValue(v.text)
        viaText.toolTip = v.text
        needsLayout = true
    }

    /// 插话那一行的小标签：都是你说的「你插了 N 句」，都是自动任务发回来的「自动任务插了 N 句」，两样都有「插进来 N 句」
    static func interjectionsTitle(_ texts: [String]) -> String {
        let auto = texts.filter(AICardReplay.notSaidByUser).count
        return auto == 0 ? "你插了 \(texts.count) 句" : auto == texts.count ? "自动任务插了 \(texts.count) 句" : "插进来 \(texts.count) 句"
    }

    private func rebuildInterjections(_ m: AgentProcessModel) {
        if !keepInts { intsRows.forEach { $0.removeFromSuperview() } }
        intsRows = []
        intsHead.isHidden = m.interjections.isEmpty
        intsSplit.isHidden = m.interjections.isEmpty || !m.interjectionSplit
        if intsSplit.superview !== contentView || contentView.subviews.last !== intsSplit { contentView.addSubview(intsSplit, positioned: .above, relativeTo: nil) }
        guard let last = m.interjections.last else { return }
        let intsTitle = Self.interjectionsTitle(m.interjections.map(\.text))
        intsChip.set(intsTitle, size: 10.5)
        intsText.text = S.text(last.text, S.font(12.5), S.t1)
        // 点开以后每一句都整段列在下面：这一行不再重复最近那句（只有一句时上下两行一模一样，看着乱）
        intsText.isHidden = m.interjectionsOpen
        intsChevron.image = S.symbol(m.interjectionsOpen ? "chevron.up" : "chevron.down", 10, .semibold)
        intsHead.setAccessibilityLabel("\(intsTitle)：\(last.text)")
        openReplies = openReplies.filter { $0 < m.interjections.count }
        let list: [(Int, AgentProcessModel.Interjection)] = m.interjectionsOpen
            ? m.interjections.enumerated().map { ($0.offset, $0.element) } : [(m.interjections.count - 1, last)]
        for (i, it) in list {
            if m.interjectionsOpen {
                let row = AgentShellFlipped()
                let chip = AgentShellChip(AICardReplay.notSaidByUser(it.text) ? "自动任务" : "你插话", outlined: true, size: 10.5)
                let q = AgentShellText(S.text(it.text, S.font(13), S.t1, wrap: true, lineHeight: 1.5), wraps: true)
                row.addSubview(chip)
                row.addSubview(q)
                contentView.addSubview(row)
                intsRows.append(row)
            }
            // 回复已经排在下面那一条里（点开着）：这里不再写一遍
            if !streamReplies.contains(i) { intsRows.append(replyRow(it, index: i)) }
        }
    }

    private func replyRow(_ it: AgentProcessModel.Interjection, index: Int) -> NSView {
        let lead: NSView
        let text = AgentFoldText(foldLines: 3, limitLines: 4)
        if let a = it.reply {
            lead = AgentShellImage(symbol: "arrow.turn.down.right", size: 9.5, weight: .medium, color: AgentShellStyle.t2)
            // Agent 接到这句以后说的第一段话（到它接着去动手为止）：整段折行写出来，看得出它确实回应了、回应的是什么；
            // 长的先露 3 行，点这段展开（开着的在回复更新、这几行重建时照旧开着）
            text.set(a, font: S.font(12), color: S.t2, lineHeight: 1.4)
            text.open = openReplies.contains(index)
            text.onToggle = { [weak self, weak text] in
                guard let self, let text else { return }
                if text.open { self.openReplies.insert(index) } else { self.openReplies.remove(index) }
                self.refreshBody()
            }
        } else {
            lead = AgentShellSpinner(side: 12)
            text.set(it.cut ? "先打断这一轮，带上这句重新发…" : "插进去了，Agent 在看…", font: S.font(12), color: S.t3, lineHeight: 1.4)
        }
        let row = AgentReplyRow(lead: lead, text: text)
        contentView.addSubview(row)
        return row
    }

    override func layoutContent() { _ = layoutItems(contentView.bounds.width) }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        // 接进来的这一轮：最上面一行 + 一条细线（照稿里 .act.hv .viar：30pt 高，下面 8pt 一条线，再空 10pt）。
        // 窗口标题长的折成 2 行（行跟着变高，图标对齐第一行，「改成新对话」居中）
        var y0: CGFloat = 0
        if !viaRow.isHidden {
            let bh: CGFloat = 22
            let bs = splitLabel.naturalSize
            let bw = ceil(bs.width) + 20
            let tx: CGFloat = 16 + 8
            let lineH = Self.viaLineHeight
            var tsz = viaText.size(max(10, w - bw - 8 - tx))
            tsz.height = min(tsz.height, Self.viaTwoLines)
            let rowH = max(30, tsz.height + 8)
            splitButton.frame = NSRect(x: w - bw, y: floor((rowH - bh) / 2), width: bw, height: bh)
            splitButton.layer?.cornerRadius = bh / 2
            splitLabel.frame = NSRect(x: 10, y: floor((bh - bs.height) / 2), width: bs.width, height: bs.height)
            viaText.frame = NSRect(x: tx, y: floor((rowH - tsz.height) / 2), width: tsz.width, height: tsz.height)
            var icon = NSRect(x: 0, y: floor(viaText.frame.minY + (lineH - 16) / 2), width: 16, height: 16)
            if viaIcon.imageScaling == .scaleProportionallyUpOrDown { icon = icon.insetBy(dx: -1.5, dy: -1.5) }   // 应用图标四周有透明边
            viaIcon.frame = icon
            viaRow.frame = NSRect(x: 0, y: 0, width: w, height: rowH)
            viaHair.frame = NSRect(x: 0, y: rowH + 7, width: w, height: 1)
            viaHair.isHidden = model.headless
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

        // 计划小标签（放不下折行）
        if !chips.isEmpty {
            y += 10
            var cx: CGFloat = 0, lineY = y
            for v in chips {
                guard v.subviews.count >= 2, let t = v.subviews[1] as? AgentShellText else { continue }
                let lead = v.subviews[0]
                let dot = v.subviews.count > 2 ? v.subviews[2] : nil
                let tw = t.size(w - 52).width
                let cw = 10 + 12 + 5 + tw + (dot == nil ? 11 : 5 + 6 + 9)
                if cx > 0 && cx + cw > w { cx = 0; lineY += 26 + 6 }
                v.frame = NSRect(x: cx, y: lineY, width: min(cw, w), height: 26)
                v.layer?.cornerRadius = 13
                let ls: CGFloat = lead is AgentShellImage || lead is AgentShellSpinner ? (lead is AgentShellSpinner ? 11 : 12) : 7
                lead.frame = NSRect(x: 10 + (12 - ls) / 2, y: (26 - ls) / 2, width: ls, height: ls)
                let th = t.naturalSize.height
                let maxT = v.frame.width - 27 - (dot == nil ? 11 : 20)
                t.frame = NSRect(x: 10 + 12 + 5, y: floor((26 - th) / 2), width: min(tw, maxT), height: th)
                dot?.frame = NSRect(x: t.frame.maxX + 5, y: 10, width: 6, height: 6)
                cx += cw + 6
            }
            y = lineY + 26
        }

        // 插话那一行
        if !intsHead.isHidden {
            y += 11
            let line = y
            intsHead.frame = NSRect(x: 0, y: line, width: w, height: 30)
            let cw = intsChip.preferredWidth
            intsChip.frame = NSRect(x: 0, y: 9 + 2, width: cw, height: intsChip.height)
            intsChevron.frame = NSRect(x: w - 14, y: 9 + 3, width: 14, height: 14)
            let tx = cw + 8
            var splitW: CGFloat = 0
            if !intsSplit.isHidden {
                let ls = intsSplitLabel.naturalSize
                splitW = ceil(ls.width) + 20
                intsSplit.frame = NSRect(x: w - 14 - 8 - splitW, y: line + 9 + 0, width: splitW, height: 22)
                intsSplitLabel.frame = NSRect(x: 10, y: floor((22 - ls.height) / 2), width: ls.width, height: ls.height)
                splitW += 8
            }
            let tsz = intsText.size(max(0, w - 14 - 8 - tx - splitW))
            intsText.frame = NSRect(x: tx, y: 9 + floor((22 - tsz.height) / 2), width: tsz.width, height: tsz.height)
            intsHead.layer?.sublayers?.filter { $0.name == "hair" }.forEach { $0.removeFromSuperlayer() }
            let hair = CALayer()
            hair.name = "hair"
            hair.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
            hair.frame = CGRect(x: 0, y: 0, width: w, height: 1)
            intsHead.layer?.addSublayer(hair)
            y = line + 30
            for r in intsRows {
                if r.subviews.count == 2, let chip = r.subviews[0] as? AgentShellChip, let q = r.subviews[1] as? AgentShellText {
                    y += 8
                    let cw2 = chip.preferredWidth
                    let qs = q.size(max(10, w - cw2 - 8))
                    chip.frame = NSRect(x: 0, y: 1, width: cw2, height: chip.height)
                    q.frame = NSRect(x: cw2 + 8, y: 0, width: qs.width, height: qs.height)
                    r.frame = NSRect(x: 0, y: y, width: w, height: max(chip.height, qs.height))
                    y = r.frame.maxY
                } else if let rr = r as? AgentReplyRow {
                    y += 4
                    let tw = max(10, w - 2 - 12 - 6)
                    let th = rr.text.measure(tw)
                    let h = max(18, th)
                    rr.lead.frame = NSRect(x: 2, y: th > 22 ? 3 : floor((h - 12) / 2), width: 12, height: 12)
                    rr.text.frame = NSRect(x: 2 + 12 + 6, y: floor((h - th) / 2), width: tw, height: th)
                    rr.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y = rr.frame.maxY
                }
            }
        }

        // 点开以后那一条：说的话、折起来的一段（开着的下面是每一步）、在跑时最下面那行
        if !stepsLine.isHidden {
            y += 10
            stepsLine.frame = NSRect(x: 0, y: y, width: w, height: 1)
            y += 10
            var first = true
            var afterRun = false
            for p in pieces {
                switch p {
                case .item(let v):
                    if !first { y += 8 }
                    let h = v.measure(width: w)
                    v.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y += h
                case .earlier:
                    if !first { y += 8 }
                    let es = earlierText.naturalSize
                    earlier.frame = NSRect(x: 0, y: y, width: w, height: 28)
                    earlierText.frame = NSRect(x: 10, y: floor((28 - es.height) / 2), width: min(es.width, w - 20), height: es.height)
                    y += 28
                case .message(let v):
                    if !first { y += 8 }
                    let h = v.measure(w)
                    v.frame = NSRect(x: 0, y: y, width: w, height: h)
                    y += h
                case .run(let l, let x):
                    // 一步下面「子任务 · N 步」那一行紧贴着那一步
                    if !first { y += x > 0 ? 1 : 5 }
                    let lw = max(10, w - x)
                    let h = l.measure(lw)
                    l.frame = NSRect(x: x, y: y, width: lw, height: h)
                    y += h
                case .step(let v, let x):
                    y += afterRun ? 2 : v.gapBefore
                    let sw = max(10, w - x)
                    let h = v.measure(width: sw)
                    v.frame = NSRect(x: x, y: y, width: sw, height: h)
                    y += h
                case .more(let b, let x):
                    y += 6
                    let sw = max(10, w - x)
                    let t = b.subviews.first as? AgentShellText
                    let ts = t?.naturalSize ?? .zero
                    b.frame = NSRect(x: x, y: y, width: sw, height: 26)
                    t?.frame = NSRect(x: 10, y: floor((26 - ts.height) / 2), width: min(ts.width, sw - 20), height: ts.height)
                    y += 26
                }
                first = false
                if case .run = p { afterRun = true } else { afterRun = false }
            }
            if !metaline.isHidden {
                let ms = metaline.size(w)
                y += pieces.isEmpty ? 0 : 10
                metaline.frame = NSRect(x: 0, y: y, width: ms.width, height: ms.height)
                y += ms.height
            }
        }
        return y
    }
}
