// AgentProcessStream.swift — 过程块点开以后那一条：说的话、折起来的一段工具调用、每一步。怎么排由 AgentProcessPlan 定，这里只管视图
import Cocoa

fileprivate typealias S = AgentShellStyle
fileprivate typealias B = AgentProcessBlock

// 点开以后排成一条：Agent 过程中说的话整段写出来（旧的淡、最新的亮），两句话之间的工具调用折成一行「N 步 · …」，
// 点了在原处展开这一段的每一步；在跑时最下面一行是此刻在做什么、这一段已经几步
final class AgentProcessStream {
    enum Piece {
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

        var view: NSView? {
            switch self {
            case .item(let v): return v
            case .earlier: return nil
            case .message(let v): return v
            case .run(let l, _): return l
            case .step(let v, _): return v
            case .more(let b, _): return b
            }
        }
    }

    let earlier = AgentShellTap(label: "更早的话")
    let earlierText = AgentShellText()
    let liveLine = AgentRunLine(live: true)
    /// 现在放着的（过程块把新排好的换上去以后写回来）
    var pieces: [Piece] = []
    private(set) var plan = AgentProcessPlan()

    private var msgViews: [ObjectIdentifier: AgentFoldText] = [:]
    private var runLines: [String: AgentRunLine] = [:]
    private var runMores: [String: AgentShellTap] = [:]
    private var paging = AgentRunPaging()
    /// 开着的段最下面那一行（点开时带你看到这里：最新的一步）
    private var runTail: [String: NSView] = [:]
    /// 点开以后从哪一句话开始放（anchored 之后不再变，跑着时新来的接在后面；nil = 从头放）
    private var firstMessage: ObjectIdentifier?
    private var anchored = false
    /// 点开着的过程（第几句话从这里找）
    private var messages: [AgentNoteView] = []

    /// 自己开合了一截（一段、一段长的话）：过程块重排，新出来的淡入、拿掉的淡出
    var onFold: (() -> Void)?
    /// 往前又放进来一批：过程块按现在的内容重排好（还没报给外壳）
    var onMore: (() -> Void)?
    /// 往前又放进来的那一批有多高
    var onEarlierSteps: ((CGFloat) -> Void)?
    /// 刚点开了一段、前面还有没放进来的：最新的那一步在这一行
    var onShowLatest: ((NSView) -> Void)?

    init() {
        earlier.addSubview(earlierText)
        earlier.layer?.cornerRadius = 8
        earlier.baseColor = NSColor(white: 1, alpha: 0.05)
        earlier.hoverColor = NSColor(white: 1, alpha: 0.1)
        earlier.pressColor = NSColor(white: 1, alpha: 0.15)
        earlier.pressScale = 0.985
        earlier.isHidden = true
        earlier.onPress = { [weak self] in self?.showEarlierMessages() }
    }

    /// 点开着在跑时标题那行的灰字
    var progress: String { AgentBlockText.progress(said: plan.said, steps: plan.toolCount, groups: plan.groupCount) }

    /// 收起整块：下次点开又从最后一批放起
    func reset() {
        anchored = false
        firstMessage = nil
        plan.hidden = 0
        plan.replies = []
        messages = []
    }

    /// 过程排成一条（还没放上去）
    func build(_ m: AgentProcessModel) -> [Piece] {
        messages = []
        let steps = m.steps.map { v -> AgentProcessPlan.Step in
            if let t = v as? AgentToolRow { return .tool(kids: !(m.subSteps[t.toolID] ?? []).isEmpty) }
            if let n = v as? AgentNoteView, n.style == .progress { messages.append(n); return .message(n.text) }
            return v is AgentThoughtView || v is AgentPlanView ? .pinned : .item
        }
        // 只放最后一批话：点开时定下从哪一句放（跑着时新来的接在后面，前面放进来的不动）
        var from: Int?
        if anchored {
            if let f = firstMessage { from = messages.firstIndex { ObjectIdentifier($0) == f } } else { from = 0 }
        }
        plan = AgentProcessPlan(steps: steps, live: m.live != nil, from: from, interjections: m.interjections)
        anchored = true
        firstMessage = plan.hidden > 0 ? ObjectIdentifier(messages[plan.hidden]) : nil

        var runKeys = Set<String>()
        for r in plan.runs {
            let tools = m.steps[r.steps].compactMap { $0 as? AgentToolRow }
            runKeys.insert(Self.key(tools))
            for t in tools where !(m.subSteps[t.toolID] ?? []).isEmpty { runKeys.insert(Self.groupKey(t)) }
        }
        var out: [Piece] = []
        for r in plan.rows {
            switch r {
            case .item(let i): out.append(.item(m.steps[i]))
            case .earlier: out.append(.earlier)
            case .message(let i, let latest, let caption):
                if let n = m.steps[i] as? AgentNoteView { out.append(.message(messageView(n, latest: latest, caption: caption))) }
            case .run(let r): out += runPieces(m.steps[r.steps].compactMap { $0 as? AgentToolRow }, live: r.live, m: m)
            }
        }
        // 这一轮不再有的（换了一轮、工具作废了）不留着
        let msgKeys = Set(messages.map { ObjectIdentifier($0) })
        msgViews = msgViews.filter { msgKeys.contains($0.key) }
        runLines = runLines.filter { runKeys.contains($0.key) }
        runMores = runMores.filter { runKeys.contains($0.key) }
        paging.keep(runKeys)
        runTail = runTail.filter { runKeys.contains($0.key) }
        return out
    }

    /// 「更早的 N 句话」那一行露不露、写什么
    func updateEarlier(expanded: Bool) {
        earlier.isHidden = !expanded || plan.hidden == 0
        if plan.hidden > 0 {
            earlierText.text = S.text(AgentBlockText.earlierMessages(plan.hidden), S.font(12), S.t2)
            earlier.setAccessibilityLabel(earlierText.text.string)
        }
    }

    /// Agent 说的一段话：最新那句亮，之前的淡；长的先露 6 行，点这段展开
    private func messageView(_ n: AgentNoteView, latest: Bool, caption: String?) -> AgentFoldText {
        let k = ObjectIdentifier(n)
        let v: AgentFoldText
        if let o = msgViews[k] { v = o } else {
            v = AgentFoldText(foldLines: 6, limitLines: 8)
            v.onToggle = { [weak self] in self?.onFold?() }
            msgViews[k] = v
        }
        v.set(n.text.trimmingCharacters(in: .whitespacesAndNewlines), font: S.font(13), color: latest ? S.t1 : S.t2, lineHeight: 1.5)
        v.caption = caption
        return v
    }

    /// 一段的名字：第一步是哪个（在跑、还一步都没有时是空的）
    private static func key(_ tools: [AgentToolRow]) -> String { tools.first.map { $0.toolID + "\u{1}\(ObjectIdentifier($0).hashValue)" } ?? "" }

    /// 一段工具调用：折着一行；开着的下面放这一段最后的一批（stepPage，最新的在最下面），更早的收成最上面「前面还有 N 步」
    private func runPieces(_ tools: [AgentToolRow], live: Bool, m: AgentProcessModel) -> [Piece] {
        let key = Self.key(tools)
        let line: AgentRunLine
        if live { line = liveLine } else if let l = runLines[key] { line = l } else { line = AgentRunLine(); runLines[key] = line }
        let open = !tools.isEmpty && (paging.open[key] ?? (plan.sole && !live))
        let groups = tools.filter { !(m.subSteps[$0.toolID] ?? []).isEmpty }
        if live {
            // 在跑的这一步发起了子 Agent：标题下面一小行写子 Agent 此刻在做什么（做了几步）
            let sub = tools.last { $0.isRunning && !(m.subSteps[$0.toolID] ?? []).isEmpty }.map { t -> String in
                let kids = m.subSteps[t.toolID] ?? []
                return AgentBlockText.children(now: kids.last(where: \.isRunning)?.titleText, steps: kids.count)
            }
            line.setLive(m.live ?? "", steps: tools.count, open: open, sub: sub)
        } else {
            line.setFold(steps: tools.count, hint: AgentBlockText.hint(tools.lazy.map(\.titleText)), open: open, extra: groups.isEmpty ? nil : "\(groups.count) 个子任务")
        }
        line.onPress = tools.isEmpty ? nil : { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, 0)]
        guard open else { return out }
        let from = paging.firstStep(key, total: tools.count)
        if let b = moreRow(key, hidden: from, x: B.stepIndent) { out.append(b) }
        for t in tools[from...] {
            out.append(.step(t, B.stepIndent))
            // 这一步发起了子 Agent：下面一行「子任务 · N 步」，点了在它下面展开子 Agent 的每一步（一次放一批）
            if let kids = m.subSteps[t.toolID], !kids.isEmpty { out += groupPieces(t, kids) }
        }
        runTail[key] = out.last?.view
        return out
    }

    private static func groupKey(_ t: AgentToolRow) -> String { "子任务\u{1}" + t.toolID + "\u{1}\(ObjectIdentifier(t).hashValue)" }

    /// 一步下面「子任务 · N 步」那一行，开着时下面是子 Agent 最后的一批步骤（更早的收成最上面「前面还有 N 步」）
    private func groupPieces(_ parent: AgentToolRow, _ kids: [AgentToolRow]) -> [Piece] {
        let key = Self.groupKey(parent)
        let line: AgentRunLine
        if let l = runLines[key] { line = l } else { line = AgentRunLine(); runLines[key] = line }
        let open = paging.open[key] ?? false
        let now = kids.last(where: \.isRunning).map { S.oneLine($0.titleText) }
        line.setGroup(steps: kids.count, now: now, hint: AgentBlockText.hint(kids.lazy.map(\.titleText)), open: open)
        line.onPress = { [weak self] in self?.toggleRun(key, to: !open) }
        var out: [Piece] = [.run(line, B.groupIndent)]
        guard open else { return out }
        let from = paging.firstStep(key, total: kids.count)
        if let b = moreRow(key, hidden: from, x: B.subIndent) { out.append(b) }
        out += kids[from...].map { Piece.step($0, B.subIndent) }
        runTail[key] = out.last?.view
        return out
    }

    /// 「前面还有 N 步 · 再看 40 步」（都放出来了 = nil）
    private func moreRow(_ key: String, hidden rest: Int, x: CGFloat) -> Piece? {
        guard rest > 0 else { return nil }
        let b = moreButton(key)
        let s = AgentBlockText.moreSteps(rest)
        (b.subviews.first as? AgentShellText)?.text = S.text(s, S.font(12), S.t2)
        b.setAccessibilityLabel(s)
        return .more(b, x)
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
        paging.toggle(key, to: open)
        runTail[key] = nil
        onFold?()
        // 前面还有没放进来的（这一段很长）：点开先看到的是最新的一步，往上滑才是「前面还有 N 步」
        if open, (paging.from[key] ?? 0) > 0, let tail = runTail[key] { onShowLatest?(tail) }
    }

    /// 点了「前面还有 N 步」：往前再放一批，排在现在这些的上面（外壳把滚动位置往下挪，眼前那几步留在原处）
    private func showMoreSteps(_ key: String) {
        guard let b = runMores[key], let i = pieces.firstIndex(where: { if case .more(let x, _) = $0 { return x === b }; return false }) else { return }
        let anchor = pieces.indices.contains(i + 1) ? pieces[i + 1].view : nil
        let y0 = anchor?.frame.minY ?? 0
        paging.showMore(key)
        onMore?()
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
    }

    /// 点了「更早的 N 句话」：再放一批进来，排在现在这些的上面
    private func showEarlierMessages() {
        guard plan.hidden > 0 else { return }
        let anchor = pieces.lazy.compactMap { if case .message(let v) = $0 { return v }; return nil }.first
        let y0 = anchor?.frame.minY ?? 0
        let target = max(0, plan.hidden - AgentProcessPlan.messagePage)
        firstMessage = target > 0 && messages.indices.contains(target) ? ObjectIdentifier(messages[target]) : nil
        anchored = true
        onMore?()
        onEarlierSteps?(max(0, (anchor?.frame.minY ?? y0) - y0))
    }

    /// 从 y0 往下排，返回排到哪
    func place(from y0: CGFloat, width w: CGFloat) -> CGFloat {
        var y = y0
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
        return y
    }
}
