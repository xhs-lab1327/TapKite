import Cocoa

/// 视图卡的画布：自检没过交回 Agent 改、新版先在离屏查过再换、画布里点了声明过的动作、⤢ 放大
final class AgentCanvasController {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    // 视图卡的画布
    /// 显示过的画布又报了新版：先在离屏查着的那一版（卡片 id → 新版）；查过了才按边做边报的规矩换上
    var canvasPrechecks: [String: AICard] = [:]
    /// 新版画布没过自检、交回改了几轮（换上了 / 放弃了清掉）
    var canvasUpdateRounds: [String: Int] = [:]
    /// ⤢ 放大看画布（用到时才建）
    private(set) var enlarge: AgentCanvasEnlarge?
    /// 放大的刚被「点外面」收起（同一下点在 ⤢ 上时别又打开）
    private var enlargeClosed: (id: String, at: CFTimeInterval)?
    /// 最近一次在某张卡的画布里按下 / 拖 / 松开 / 按键的时间（在操作）
    var canvasInteracted: [String: CFTimeInterval] = [:]

    /// 同一张画布卡又报了一版。还没显示过（在自检 / 等改 / 没画成）→ 这是改好的 / 重画的版本：悄悄换上（用户没见过旧的），
    /// 卡片里的画布接着查；显示过的 → 新版先在离屏查，过了才走边做边报（canvasPrechecked）。返回 nil = 不归这里管，照常更新
    func canvasPut(_ c: AICard, in r: AgentShellRound) -> String? {
        guard let old = r.cards[c.id], let st = r.states[c.id], st.dropped == nil, !st.stale, !st.canvasLimited,
              old.view?.canvas != nil, let nc = c.view?.canvas else {
            canvasPrechecks[c.id] = nil
            return nil
        }
        let previewed = shell.canvasPreviewed?(nc) == true     // Agent 用工具查过这一版
        if st.canvasPassed.isEmpty {
            r.cards[c.id] = c
            if previewed { st.canvasPassed.insert(nc.checkKey) }
            st.canvasNote = nil
            canvasPrechecks[c.id] = nil
            Log.info("AI 卡片：「\(c.title)」画布改好的版本到了 → 换上，接着查")
            return c.id
        }
        // 查过的那一版（只改了按钮、标题之类，或 Agent 自己查过）：照常更新
        if previewed { st.canvasPassed.insert(nc.checkKey) }
        if st.canvasPassed.contains(nc.checkKey) { canvasPrechecks[c.id] = nil; return nil }
        if canvasPrechecks[c.id] == c { return c.id }
        canvasPrechecks[c.id] = c
        let w = shell.rail.canvasView(for: c.id)?.width ?? (AgentRail.width - 32)
        Log.info("AI 卡片：「\(c.title)」画布报了新版 → 先在离屏查一遍，过了再换（旧的照样显示）")
        AICanvasSandbox.check(nc, width: w) { [weak self] report in self?.canvasPrechecked(c, report) }
        return c.id
    }

    /// 新版画布在离屏查完了：过了 → 记成查过、按边做边报的规矩换上（在操作时挂「有更新 · 换上」）；没过 → 交回改（最多 2 轮），
    /// 还不行就留着旧的（账本里说一声）
    private func canvasPrechecked(_ c: AICard, _ report: AICanvasReport) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard !shell.isClosing, canvasPrechecks[c.id] == c, let nc = c.view?.canvas else { return }   // 又来了更新的一版：以那版为准
        canvasPrechecks[c.id] = nil
        guard let r = shell.rounds.last(where: { $0.states[c.id] != nil }), let st = r.states[c.id], st.dropped == nil, !st.stale else { return }
        if report.ok {
            st.canvasPassed.insert(nc.checkKey)
            st.canvasNote = nil
            canvasUpdateRounds[c.id] = nil
            let landed = shell.live.liveUpdate(c, in: r)
            r.states[landed]?.canvasPassed.insert(nc.checkKey)     // 拍过板的：更正卡用的也是这一版
            Log.info("AI 卡片：「\(c.title)」新版画布查过了 → 换上")
            shell.notifyStateChanged()
            shell.flush(animated: true)
            return
        }
        let n = (canvasUpdateRounds[c.id] ?? 0) + 1
        if n <= 2 {
            canvasUpdateRounds[c.id] = n
            Log.info("AI 卡片：「\(c.title)」新版画布没过自检（\(report.summary)）→ 交回去改，第 \(n) / 2 轮；旧的照样显示")
            sendCanvasFix(AICardProtocol.canvasFixMessage(card: c, report: report.reportText(round: n, of: 2)))
        } else {
            canvasUpdateRounds[c.id] = nil
            st.canvasNote = "新版画布自检 2 轮没过，还显示旧的"
            Log.info("AI 卡片：「\(c.title)」新版画布 2 轮都没过 → 留着旧的")
            shell.notifyStateChanged()
        }
    }

    /// 卡片里画布的事（AICardView.CanvasEvent）
    func canvasEvent(_ id: String, _ ev: AICardView.CanvasEvent) {
        let r = shell.current
        guard let c = r.cards[id], let st = r.states[id] else { return }
        switch ev {
        case .needsFix(let report, let round):
            guard st.dropped == nil, !st.stale else { return }
            Log.info("AI 卡片：「\(c.title)」画布没过自检（\(report.summary)）→ 交回去改，第 \(round) / 2 轮")
            sendCanvasFix(AICardProtocol.canvasFixMessage(card: c, report: report.reportText(round: round, of: 2)))
        case .retry:
            var why: String?
            if case .failed(let w)? = shell.rail.canvasView(for: id)?.state { why = w }
            st.canvasNote = nil
            Log.info("AI 卡片：「\(c.title)」点了「再画一次」→ 交回 Agent 重画")
            sendCanvasFix(AICardProtocol.canvasRedrawMessage(card: c, reason: why))
            shell.notifyStateChanged()
        case .shown(let spec):
            st.canvasPassed.insert(spec.checkKey)
            st.canvasNote = nil
        case .failed(let why):
            st.canvasNote = "画布没画成"
            Log.info("AI 卡片：「\(c.title)」画布没画成（\(why)）")
            shell.notifyStateChanged()
        case .act(let act):
            // 画布里点了声明过的动作 = 点那个按钮（同一条路：一摞、交回 Agent、重试、白名单都照旧）
            guard let key = c.view?.canvas?.actionKey(for: act), let a = c.action(for: key) else {
                Log.info("AI 卡片：「\(c.title)」画布想调 tapkite.act('\(act)')，bridge 指的按钮不存在 → 拦下")
                return
            }
            Log.info("AI 卡片：「\(c.title)」画布里点了 tapkite.act('\(act)') → 和点「\(a.title)」一样")
            shell.presses.cardAction(id, key: key, action: a)
        case .blocked(let act):
            Log.info("AI 卡片：「\(c.title)」画布想调没声明的 tapkite.act('\(act)')（或不是用户点的）→ 拦下")
        case .enlarge:
            toggleEnlarge(id)
        case .interact:
            canvasInteracted[id] = CACurrentMediaTime()
            if st.hasPending { shell.live.ensureLiveTimer() }
        }
    }

    /// 画布自检交回 Agent（【画布自检】）：和卡片按钮同一条路（运行中插进去、空闲时发一条），不算用户的一句话、不等回报、不自动重试
    func sendCanvasFix(_ msg: String) {
        guard let out = shell.onCardAction else { Log.info("AI 卡片：还没连上 Agent，画布自检的报告发不出去"); return }
        shell.flow.startSegment(.canvasFix(idle: !shell.output.running))
        shell.sentLog.append(msg)
        out(msg)
        shell.scheduleFlush()
    }

    /// ⤢：放大 / 收起这张卡的画布
    func toggleEnlarge(_ id: String) {
        if let e = enlarge, e.isOpen, e.cardID == id { e.close(); return }
        // 「点外面」刚把它收起（这一下就点在 ⤢ 上）：不再打开
        if let c = enlargeClosed, c.id == id, CACurrentMediaTime() - c.at < 0.5 { return }
        guard let source = shell.rail.canvasView(for: id), source.state == .shown, let c = shell.current.cards[id] else { return }
        let e = enlarge ?? AgentCanvasEnlarge()
        enlarge = e
        e.onClosed = { [weak self] outside in
            guard let self, outside, let cid = self.lastEnlargedID else { return }
            self.enlargeClosed = (cid, CACurrentMediaTime())
        }
        lastEnlargedID = id
        let near = shell.rail.view(for: id).flatMap { v -> CGPoint? in
            guard let w = v.window else { return nil }
            let r = ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
            return CGPoint(x: r.midX, y: r.midY)
        } ?? CGPoint(x: shell.colFrame.midX, y: shell.colFrame.midY)
        shell.current.states[id]?.markSeen()
        e.open(cardID: id, title: c.title, source: source, visible: shell.visibleFrame, near: near)
        Log.info("AI 卡片：「\(c.title)」画布放大看")
    }
    private var lastEnlargedID: String?
}
