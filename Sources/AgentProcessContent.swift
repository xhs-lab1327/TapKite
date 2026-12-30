import Cocoa

/// 过程块写什么：标题、灰字、每件计划到哪一步了、点开没有
final class AgentProcessContent {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 过程块运行中的灰字：Agent 动手前说的最后一句（插话的回复已经写在插话那行的不重复）
    private func progressLine(_ r: AgentShellRound) -> String? {
        guard let s = AgentReplyText.lastSentence(r.progress), !s.isEmpty else { return nil }
        if let reply = r.interjections.last?.reply, case .interjection = r.segments.last?.kind,
           reply == s || AgentReplyText.replyText(r.progress) == reply { return nil }
        return s
    }

    private static func kindSymbol(_ k: AgentToolKind) -> String { AgentToolRow.symbol(for: k) }

    private static func kindName(_ k: AgentToolKind) -> String {
        switch k {
        case .search: return "搜索"
        case .fetch: return "网页"
        case .read: return "读文件"
        case .edit: return "改文件"
        case .execute: return "命令"
        case .think: return "思考"
        default: return "工具"
        }
    }

    /// 做完了的标题和灰字；没用到工具、也没别的可写（直接回答）= nil：不要过程块
    func doneTitle(_ r: AgentShellRound) -> (title: String, sub: String)? {
        if r.stopped {
            let last = r.toolOrder.last.flatMap { r.toolInfo[$0]?.title }
            return ("已停止", last.map { "做到第 \(r.toolOrder.count) 步：\($0)" } ?? "还没开始做")
        }
        if let e = r.errors.last { return ("出错了", e) }
        if case .cardAction(idle: true) = r.segments.last?.kind {
            return (r.actionDone ?? "办好了", r.actionReply ?? "你在卡片上点的，Agent 做完了")
        }
        if !r.cardPlan.isEmpty {
            let (n, k, w, f) = planCounts(r)
            if w > 0 { return ("\(k) 件办好，\(w) 件等你拍板" + (f > 0 ? "，\(f) 件没成功" : ""), "拍了板就交给 Agent 去办") }
            if f > 0 { return ("\(k) 件办好，\(f) 件没成功", "看卡片上的「重试」") }
            return (k == n ? "\(n) 件都办好了" : "\(n) 件里做完 \(k) 件", toolSummary(r))
        }
        let n = r.toolOrder.count
        if n > 0 { return ("用了 \(n) 个工具", toolSummary(r)) }
        return nil
    }

    /// 这一轮没什么过程可说：没用工具、没计划、不在跑 / 等你确认 / 交回在办 / 一摞在发、没出错 / 停下、没插话 —— 不要过程块
    /// （接进来的一轮只留「接着问 · 带上了 …」+「改成新对话」那一行，见 AgentProcessModel.headless）
    private func processQuiet(_ r: AgentShellRound) -> Bool {
        guard !shell.output.running, !r.hasBusyCards, doneTitle(r) == nil, r.plan == nil, r.interjections.isEmpty, r.steps.isEmpty,
              r.deckRows.isEmpty, shell.deck.batch == nil, shell.handoff.busy(in: r) == nil else { return false }
        if r.permIDs.contains(where: { shell.permissions.pending[$0] != nil }) { return false }
        if shell.handoffs.values.contains(where: { $0.phase == .failed && r.states[$0.cardId] != nil }) { return false }
        return true
    }

    /// 中间一列要不要过程块
    var showsProcess: Bool { !processQuiet(shell.current) || shell.current.via != nil }

    private func toolSummary(_ r: AgentShellRound) -> String {
        var seen: [String] = []
        for id in r.toolOrder { if let k = r.toolInfo[id]?.kind { let n = Self.kindName(k); if !seen.contains(n) { seen.append(n) } } }
        return seen.isEmpty ? AgentBlockText.direct : seen.joined(separator: " · ")
    }

    /// 计划里：一共几件、来了卡片的几件、来了但等你拍板的几件、没办成的几件（没办成的不算等你拍板）
    func planCounts(_ r: AgentShellRound) -> (Int, Int, Int, Int) {
        var k = 0, w = 0, f = 0
        for t in r.cardPlan {
            let id = r.resolve(t.id)
            guard let c = r.cards[id], let st = r.states[id], st.dropped == nil else { continue }
            if st.failed != nil && st.busy.isEmpty { f += 1 }
            else if c.isDecision && st.usedAt == nil && !st.isDecided && st.busy.isEmpty && st.deckPending == nil { w += 1 }
            else { k += 1 }
        }
        return (r.cardPlan.count, k, w, f)
    }

    /// 在跑的是这一轮的问题 / 插话（不是卡片上点的交回 Agent、不是画布自检交回去改）
    private func questionRunning(_ r: AgentShellRound) -> Bool {
        guard shell.output.running, r === shell.current else { return false }
        if case .cardAction = r.segments.last?.kind { return false }
        return r.segments.last?.kind.isCanvasFix != true
    }

    /// 过程块开着没有：点过的照你点的；没点过的在跑问题 / 插话时开着（Agent 过程中说的话看得见、随时跟得上，工具调用一段段折着），跑完收起
    func processShown(_ r: AgentShellRound) -> Bool {
        r.processOpen ?? questionRunning(r)
    }

    /// 测试用：这一刻过程块的样子（不排窗口也拿得到）
    var processLook: AgentProcessModel { processModel(shell.current) }

    func processModel(_ r: AgentShellRound) -> AgentProcessModel {
        var m = AgentProcessModel()
        var icons: [String] = []
        for id in r.toolOrder.reversed() {
            guard let k = r.toolInfo[id]?.kind else { continue }
            let s = Self.kindSymbol(k)
            if !icons.contains(s) { icons.append(s) }
        }
        m.icons = Array(icons.prefix(3).reversed())
        let waitingPerm = r.permIDs.first { shell.permissions.pending[$0] != nil }
        // 这一轮在跑的是问题 / 插话（不是卡片上点的交回 Agent）
        let questionRun = questionRunning(r)
        // 一摞：待发的、后台在做的（含等着自动重试的）、重试用完了的；单张卡上点的、重试用完了的
        let pendingRows = r.deckRows.filter { $0.phase == .pending }.count
        let bgRows = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        let failedHand = shell.handoffs.values.filter { h in
            h.phase == .failed && (h.inDeck ? r.deckRows.contains { $0.id == h.cardId && $0.key == h.key } : r.states[h.cardId] != nil)
        }
        let failedRows = r.deckRows.filter { $0.phase == .failed }.count
        let failedN = failedRows + failedHand.filter { !$0.inDeck }.count
        if let pid = waitingPerm, let c = r.cards[pid] {
            if shell.permissions.pending[pid]?.trial == true, !c.actions.contains(where: { $0.kind == .allow }) {
                m.title = c.title
                m.sub = "按 Esc 或点「取消」停止"
                m.spinning = true
            } else {
                m.title = "等你确认：" + c.title
                m.sub = "确认后继续"
                m.waiting = true
            }
        } else if !questionRun, let h = shell.handoff.busy(in: r) {
            m.title = h.action.busy ?? (h.action.title + "…")
            m.sub = r.states[h.cardId]?.retryNote ?? "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if !questionRun, pendingRows > 0 {
            m.title = "\(pendingRows) 件拍好了，马上一起交出去"
            m.sub = "交出去之前都能撤销；再拍别的会并进同一批"
        } else if !questionRun, bgRows > 0 {
            m.title = "后台在做 \(bgRows) 件"
            m.sub = "你拍板的交给 Agent 在后台执行，不用等"
            m.spinning = true
        } else if !questionRun, failedN > 0 {
            let tries = failedHand.map(\.tries).max() ?? 0
            m.title = "有 \(failedN) 件没成功"
            m.sub = tries > 0 ? "自动重试了 \(tries) 次，看下面那行" : "看下面那行"
        } else if shell.output.running, r.segments.last?.kind.isCanvasFix == true {
            m.title = "在改画布…"
            m.sub = "TapKite 先跑了一遍画布，有问题交回去改"
            m.spinning = true
        } else if shell.output.running, case .cardAction = r.segments.last?.kind {
            m.title = "在办你点的…"
            m.sub = "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if shell.output.running, let it = r.interjections.last, it.cut, it.reply == nil, r.segments.last?.prose.isEmpty ?? true {
            m.title = "打断了，带上你说的重新发…"
            m.sub = "先停下，带上你的话接着做，做完的不重做"
            m.spinning = true
        } else if shell.output.running {
            let said = progressLine(r)
            if !r.cardPlan.isEmpty {
                let (n, k, w, f) = planCounts(r)
                m.title = "\(n) 件里做完 \(k) 件" + (w > 0 ? " · \(w) 件等你拍板" : "") + (f > 0 ? " · \(f) 件没成功" : "")
                m.sub = said ?? "做完一件报一件，不用等全部做完"
            } else {
                let runningTool = r.toolOrder.last { AgentToolRow.isRunningStatus(r.toolInfo[$0]?.status ?? "") }
                let step = (runningTool ?? r.toolOrder.last).flatMap { r.toolInfo[$0]?.title }
                    ?? r.thought?.text.split(whereSeparator: \.isNewline).last.map(String.init)
                m.title = step.map { AgentReplyText.clip($0) + (runningTool != nil || r.toolOrder.isEmpty ? "…" : "") } ?? "正在思考…"
                m.sub = said ?? (r.toolOrder.isEmpty ? (r.thought == nil ? "刚开始" : "在想怎么做") : "第 \(r.toolOrder.count) 步")
                // 点开着：眼前这一步写在最下面那行（live），标题不再重复
                m.openTitle = "进行中"
            }
            m.spinning = true
        } else if r.hasBusyCards {
            m.title = "在办你点的…"
            m.sub = "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if let d = doneTitle(r) {
            m.title = d.title
            m.sub = d.sub
        } else if !processQuiet(r) {
            // 没用工具，但插过话、想过一阵：过程块还在，标题不能空着
            m.title = AgentBlockText.direct
        }
        // 直接回答的一轮：接进来的只留「接着问 · 带上了 …」那一行（不写标题，薄薄一条）；没接进来的整块不要（showsProcess）
        m.headless = processQuiet(r)
        m.expanded = processShown(r) && !m.headless
        // 在跑问题 / 插话：点开时最下面一行写此刻在做什么（在跑的那一步；没有就看是在写字还是在想）
        if questionRun {
            let runningTool = r.toolOrder.last { AgentToolRow.isRunningStatus(r.toolInfo[$0]?.status ?? "") }
            if let t = runningTool.flatMap({ r.toolInfo[$0]?.title }) {
                m.live = t.isEmpty ? "工具" : t
            } else if !(r.segments.last?.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                m.live = "正在写…"
            } else {
                m.live = r.toolOrder.isEmpty ? (r.thought == nil ? "正在思考…" : "在想怎么做…") : "在想下一步…"
            }
        }
        // 计划里每件：它那张卡（拍过板后更正了的看更正卡）到哪一步了；没看过的带蓝点
        m.chips = r.cardPlan.map { t in
            let id = r.resolve(t.id)
            guard let c = r.cards[id], let st = r.states[id] else { return .init(title: t.title, state: .todo) }
            if st.dropped != nil { return .init(title: t.title, state: .done) }
            let state: AgentProcessModel.ChipState
            if !st.busy.isEmpty || st.deckPending != nil { state = .running }
            else if st.failed != nil { state = .failed }
            else if c.isDecision && st.usedAt == nil && !st.isDecided { state = .wait }
            else { state = .done }
            return .init(title: t.title, state: state, unseen: st.isUnseen)
        }
        m.interjections = r.interjections.map { .init(text: $0.text, reply: $0.reply, cut: $0.cut) }
        m.interjectionSplit = (r.interjections.last?.splittable ?? false) && shell.flow.onSplitInterjection != nil
        m.interjectionsOpen = r.interjectionsOpen
        var steps: [AgentItemView] = []
        if let t = r.thought { steps.append(t) }
        if let p = r.plan { steps.append(p) }
        m.steps = steps + r.steps
        m.subSteps = r.subSteps
        m.via = r.via
        if r.live, !shell.output.running, let end = r.ended { m.elapsed = AgentShellStyle.duration(end.timeIntervalSince(r.started)) }
        return m
    }
}
