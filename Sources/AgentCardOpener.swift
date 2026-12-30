import Cocoa

/// 卡片上「打开」的按钮：打开白名单里的、TapKite 自己办的（tapkite://）办完改这张卡、别处点了同一份的跟上；文件还在不在也在这查
final class AgentCardOpener {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    func open(_ a: AICardAction, card id: String, key: String) {
        let t = AgentOpenRules.classifyOpen(a.url)
        switch t {
        case .tapkite:
            pressLink(id, key: key, action: a)
            return
        case .web, .file, .app:
            break
        case .reveal(let u):
            Log.info("AI 卡片：「打开」的是能运行的东西，不打开，只在访达里显示：\(u.lastPathComponent)")
        case .missing(let p):
            Log.info("AI 卡片：要打开的文件不在了：\(p)")
            existsCache[p] = (false, Date())
            shell.current.states[id]?.missing.insert(key)
            shell.flush(animated: true)
        case .refused(let s):
            Log.info("AI 卡片：不打开这个地址（只开网址、mailto:、message:、文件和「应用程序」里的应用）：\(s.prefix(120))")
        }
        AgentOpenRules.performOpen(t) { _ in }
    }

    /// TapKite 自己办的按钮（tapkite://）和它办成以后的「撤销」：交给同一个入口（performOpen → AICardLinks），按结果改这张卡的状态
    /// （AICardLinks.press：在办的、办成了的不再办）。卡片属于一份对话记录时办完发通知，设置页里开着同一份的跟上
    private func pressLink(_ id: String, key: String, action a: AICardAction) {
        let r = shell.current
        guard let card = r.cards[id], let st = r.states[id] else { return }
        let undo = a.tapkite == .undoLink
        let wasUsed = st.usedAt != nil
        let sync = shell.conversationKey.map { (conversation: $0, origin: ObjectIdentifier(shell)) }
        let handled = AICardLinks.press(card: card, state: st, key: key, action: a, sync: sync,
                                        perform: { link, done in AgentOpenRules.performOpen(.tapkite(link), done) }) { [weak self, weak st] outcome in
            guard let self, let st, !self.shell.isClosing else { return }
            if let o = outcome {
                Log.info("AI 卡片：「\(card.title)」\(undo ? "撤销" : "点了")「\(a.title)」→ " + Self.describe(o))
                // 决策卡上了结了（停用任务这类）= 拍了板：和按了用完它的按钮一样，0.4 秒后收进「用过的」
                if !wasUsed, st.usedAt != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
                }
            }
            self.shell.notifyStateChanged()
            self.shell.flush(animated: true)
        }
        if handled, st.busy.contains(key) { Log.info("AI 卡片：「\(card.title)」\(undo ? "撤销" : "点了")「\(a.title)」→ 交给 TapKite 自己办") }
    }

    /// 日志里那半句
    private static func describe(_ o: AICardLinkOutcome) -> String {
        switch o {
        case .navigated: return "去了别处，这一行不变"
        case .done(let line, let settles, let undo): return "办成了（\(line)）" + (settles ? "，这件了结" : "") + (undo != nil ? "，能撤销" : "")
        case .failed(let why): return "没办成：\(why)"
        }
    }

    /// 同一份对话记录在别处（设置页）点了 tapkite:// 按钮：同一个结果记进这里那张卡的状态，重画；之后照旧存回记录
    func linkChangedElsewhere(_ e: AICardLinkEvent) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard !shell.isClosing, let r = shell.rounds.last(where: { $0.states[e.card] != nil }), let c = r.cards[e.card], let st = r.states[e.card] else { return }
        let wasUsed = st.usedAt != nil
        e.apply(to: st, card: c)
        Log.info("AI 卡片：「\(c.title)」在别处\(e.undo ? "撤销了" : "点了")一个按钮 → 这里跟上（" + Self.describe(e.outcome) + "）")
        if !wasUsed, st.usedAt != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.shell.flush(animated: true) }
        }
        shell.notifyStateChanged()
        shell.flush(animated: true)
    }

    private var existsCache: [String: (ok: Bool, at: Date)] = [:]

    /// 画卡片时查一下「打开」的文件还在不在（2 秒内查过的不再查）
    func checkMissing(_ c: AICard, _ st: AICardState) {
        var miss = Set<String>()
        for (key, a) in AgentCardShell.keyedActions(c) where a.kind == .open {
            guard let p = AgentOpenRules.filePath(a.url), !p.isEmpty else { continue }
            let now = Date()
            let ok: Bool
            if let e = existsCache[p], now.timeIntervalSince(e.at) < 2 { ok = e.ok } else {
                ok = FileManager.default.fileExists(atPath: p)
                existsCache[p] = (ok, now)
            }
            if !ok { miss.insert(key) }
        }
        if miss != st.missing { st.missing = miss }
    }
}
