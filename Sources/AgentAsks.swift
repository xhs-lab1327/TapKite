// AgentAsks.swift — 一问交给哪份对话：接着问（开着的、关掉不久的、选的星标对话）还是新开，和「改成新对话」（阶段 4b，审阅页 #route；规矩在 AgentRouter）
import Cocoa

final class AgentAsks: AskDesk {
    private unowned let conversations: AgentConversations
    /// 关掉不久的对话（还在任务面板「最近」里）：5 分钟内的长按也能接着它问，在手边重新打开（新的在前）
    private var closedThreads: [ClosedThread] = []

    init(_ conversations: AgentConversations) { self.conversations = conversations }

    private var threads: [AgentThread] { Array(conversations.agentCards.values) }

    /// 关掉了一份：关掉不久的照样能接着问（在手边重新打开，要有记录才行）
    func closed(_ thread: AgentThread) {
        let card = thread.card
        if let id = thread.log.id {
            closedThreads.removeAll { $0.id == id }
            closedThreads.insert(ClosedThread(id: id, topic: card.topic, lastQuestion: card.lastQuestion, scene: thread.scene,
                                              bundleID: card.bundleID, closedAt: Date()), at: 0)
            if closedThreads.count > AgentShelfMetrics.recentMax { closedThreads.removeLast() }
        }
    }

    /// 又开着了：不再是「关掉不久」的候选
    func forgetClosed(_ id: UUID) { closedThreads.removeAll { $0.id == id } }

    /// 候选：开着的对话（手边 / 右上角收着 / 展开 / 归档），和关掉不到 5 分钟、还在「最近」里的。
    /// 应用 / 窗口取最近一次喂给它的长按；最近活动 = 发问、Agent 的动静、用户碰卡片里最晚的那个
    func routeCandidates() -> [RouteCandidate] {
        var out = threads.filter { !$0.card.isClosed }.map { t in
            RouteCandidate(id: t.key, topic: t.card.topic, lastQuestion: t.card.lastQuestion, appName: t.scene?.app,
                           bundleID: t.scene?.bundleID ?? t.card.bundleID, windowTitle: t.scene?.windowTitle, document: t.scene?.url,
                           lastActive: max(t.lastActive, t.card.lastTouched), isMain: t.card.isMain)
        }
        let open = Set(out.map(\.id))
        let recent = Set(AnswerPanel.shared.shelf.recent.compactMap(\.key))
        closedThreads.removeAll { Date().timeIntervalSince($0.closedAt) > AgentRouter.window }
        for c in closedThreads where recent.contains(c.id.uuidString) && !open.contains(c.id.uuidString) {
            out.append(RouteCandidate(id: c.id.uuidString, topic: c.topic, lastQuestion: c.lastQuestion, appName: c.scene?.app,
                                      bundleID: c.scene?.bundleID ?? c.bundleID, windowTitle: c.scene?.windowTitle, document: c.scene?.url,
                                      lastActive: c.closedAt))
        }
        return out
    }

    /// 锁定的主会话（卡片上的锚）
    var mainKey: String? { threads.first { $0.card.isMain && !$0.card.isClosed }?.key }

    /// hint：快速判断回的 route（nil = 没有这次判断 / 没回 / 失败 → 本地启发式）
    func routeDecision(_ text: String, scene: AskScene?, hint: RouteHint?) -> RouteDecision {
        AgentRouter.decide(utterance: text, scene: AskPrompt.routeScene(scene), candidates: routeCandidates(), main: mainKey, llmHint: hint)
    }

    func decide(_ text: String, scene: AskScene?) -> RouteDecision { routeDecision(text, scene: scene, hint: nil) }

    /// 字条的去向列表：现在有哪些对话、哪些正在做、自动此刻会去哪
    func destinations(_ text: String, scene: AskScene?, field: Bool, extra: Bool) -> AskDestinations {
        let running = Set(threads.filter { !$0.card.isClosed && $0.card.isRunning }.map(\.key))
        // 按着输入框：改写还是提问、接着哪个对话要等发出时问快速模型；一看就是在问的、还带了别的东西的（一定交给 Agent，
        // 见 ComposerSession.submitComposer）现在就能说去哪
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = !field || extra || (!t.isEmpty && AgentRouter.localIntent(t) == .question)
        // 列表里每行左边的图标：首次触发这份对话时所在的应用（在桌面上触发的画默认的对话图标）；判断去向用的还是 routeCandidates
        let candidates = routeCandidates().map { c -> RouteCandidate in
            var c = c
            if let rec = UUID(uuidString: c.id).flatMap({ History.shared.conversation($0) }) { c.bundleID = rec.iconBundleID }
            return c
        }
        // 星标对话：关着的也列出来（选了照记录重新打开、接着问）；开着的已经在候选里
        let open = Set(candidates.map(\.id))
        let starred = History.shared.starred.sorted { $0.updated > $1.updated }.filter { !open.contains($0.id.uuidString) }.map { rec in
            RouteCandidate(id: rec.id.uuidString, topic: conversations.links.recordTitle(rec),
                           lastQuestion: rec.turns.last { $0.role == .user }?.text ?? "", appName: rec.app, bundleID: rec.originBundleID,
                           windowTitle: nil, lastActive: rec.updated)
        }
        // ⌘1、⌘2…：右上角那一排从左往右数（眼睛看到的顺序）
        let numbered = AnswerPanel.shared.shelf.rowLeftToRight.compactMap { shell in
            threads.first { $0.card.impl === shell && !$0.card.isClosed }?.key
        }
        return AskDestinations(candidates: candidates, starred: starred, running: running,
                               preview: known ? routeDecision(text, scene: scene, hint: nil) : nil, numbered: numbered)
    }

    /// 按判断的去向发出这一问：接着问 → 那个对话（关掉不久的在手边重新打开）；新开 → 在长按处开一张新卡
    /// 记录：新开的对话只记对话记录（首问、场景都在里面）；接着问进了已有的对话才另记一条「AI 手势」（recordFollowUp）
    func ask(_ d: RouteDecision, _ a: AgentAsk) {
        if let id = d.continueID {
            let p = AgentRouter.carriedParts(d, scene: AskPrompt.routeScene(a.scene))
            let via = AgentRoundVia(label: p?.label ?? AgentRouter.continueLabel, place: p?.place,
                                    tone: d.reason == .main || d.reason == .picked ? .main : d.isUnsure ? .unsure : .sure,
                                    bundleID: a.scene?.bundleID)
            if let t = threads.first(where: { $0.key == id && !$0.card.isClosed }) {
                continueThread(t, recordFollowUp(a, into: t.log.id, main: d.reason == .main), via: via); return
            }
            if let c = closedThreads.first(where: { $0.id.uuidString == id }) {
                reopenThread(c, recordFollowUp(a, into: c.id, main: d.reason == .main), via: via); return
            }
            // 字条上选的星标对话：现在没开着，照记录重新打开（在手边），接好再发这一句
            if d.reason == .picked, let uuid = UUID(uuidString: id), let rec = History.shared.conversation(uuid) {
                Log.info("接着问：选的是没开着的对话「\(rec.title.prefix(20))」→ 照记录在手边重新打开")
                if conversations.continueConversation(uuid, reopen: true, bundleID: rec.originBundleID, near: a.anchor, then: { [weak self] t in
                    guard let self else { return }
                    t.reopened = true
                    self.continueThread(t, self.recordFollowUp(a, into: uuid, main: false), via: via)
                }) != nil { return }
                Log.info("接着问：那份记录这会儿打不开 → 新开")
            }
            Log.info("接着问：要接的对话已经不在了 → 新开")
        }
        conversations.runAgent(question: a.question, context: a.context, scene: a.scene, anchor: a.anchor, agent: a.agent, origin: a.origin, carry: a.carry)
    }

    /// AI 手势接着问进了已有的对话：记一条「AI 手势」，连着那份对话、带上这次长按的场景和输入框内容
    /// （对话记录只存首问的场景；在记录里能看出这句是在哪说的、交给了哪份对话）。记下的 id 跟着这次提问走：「改成新对话」时删掉
    private func recordFollowUp(_ a: AgentAsk, into record: UUID?, main: Bool) -> AgentAsk {
        guard let spoken = a.spoken, Settings.shared.keepHistory else { return a }
        let v = VoiceRecord(kind: .ai, text: spoken, app: a.scene?.app ?? a.origin?.appName, bundleID: a.origin?.bundleID ?? a.scene?.bundleID,
                            result: main ? "接着问主会话" : "接着问已有的对话", ok: true,
                            conversation: record, scene: a.scene?.full, fieldText: a.context)
        History.shared.addVoice(v)
        var a = a
        a.record = v.id
        return a
    }

    /// 接着问：卡片拿到手边，这一句带上这次长按的场景（和首问一样的格式、截图）在原来的会话里发；
    /// 记下检查点、过程块第一行写「接着问 · 带上了 …」。它还在跑就当插话（不开新一轮，也就不能「改成新对话」）
    private func continueThread(_ t: AgentThread, _ a: AgentAsk, via: AgentRoundVia) {
        t.card.bringToHand(near: a.anchor)
        // 这张卡的输入胶囊里还带着没发的东西（指的地方、图、文件）：跟这一句一起带上，接在这次长按带的后面
        var a = a
        let own = t.card.takeCarried()
        if !own.scenes.isEmpty || !own.files.isEmpty {
            a = a.adding(scenes: own.scenes.compactMap { $0 as? AskScene }, files: own.files)
        }
        if let s = a.scene { t.scene = s }
        // 这次是在另一个输入框上长按的：之后插入插到这里（不在输入框上就还插回原来的）
        if let o = a.origin {
            t.origin = o
            t.card.insertTarget = AgentConversations.insertTarget(o)
        }
        let prompt = conversations.links.prompt.text(a.question, context: a.context, scene: a.scene, carry: a.carry)
        guard !t.card.isRunning else {
            Log.info("接着问「\(t.card.topic.prefix(20))」：它还在忙 → 当插话（可以「改成新对话」）")
            // 这句其实可能是想另起一件事（只是被判成接着问、对话又正在跑）：记下这次长按，插话那行给「改成新对话」
            t.interjectedAsk = a
            conversations.say(a.question, thread: t, prompt: prompt, splittable: true)
            return
        }
        let users = t.log.id.flatMap { History.shared.conversation($0) }?.turns.filter { $0.role == .user }.count ?? 0
        let cp = RouteCheckpoint(ask: a, round: t.card.roundCount, historyUser: users)
        conversations.say(a.question, thread: t, prompt: prompt, images: AgentConversations.askImages(scene: a.scene, carry: a.carry, t.session))
        t.checkpoint = cp
        t.card.markContinued(via)
        AgentConversations.showCarried(on: t.card, scene: a.scene, carry: a.carry, session: t.session, suffix: "-\(cp.round)")
        Log.info("接着问「\(t.card.topic.prefix(20))」：\(via.text)（检查点：第 \(cp.round) 轮、记录第 \(cp.historyUser) 句）")
    }

    /// 接着问一个关掉不久的对话：在手边重新打开（用记录接着聊），会话建好后再发这一句
    private func reopenThread(_ c: ClosedThread, _ a: AgentAsk, via: AgentRoundVia) {
        AnswerPanel.shared.shelf.dropRecent(key: c.id.uuidString)
        Log.info("接着问：「\(c.topic.prefix(20))」关掉不久 → 在手边重新打开")
        conversations.continueConversation(c.id, reopen: true, bundleID: c.bundleID, near: a.anchor) { [weak self] t in
            t.scene = c.scene
            t.reopened = true
            self?.continueThread(t, a, via: via)
        }
    }

    /// 「改成新对话」：这一轮从原对话里拆出来 —— 在跑就先停掉（等 cancelled）；卡片和记录都截回接进来之前；
    /// 原对话下一条发给 Agent 的话前面带上「刚才那一轮作废」（ACP 没有回滚接口，只能这样告诉它）；
    /// 这句用那次长按的场景在原处另开一个新对话（为这句重新打开的旧对话关回去）
    func splitOut(_ t: AgentThread) {
        guard let cp = t.checkpoint else { return }
        t.checkpoint = nil
        let go = { [weak self] in
            guard let self else { return }
            t.card.dropRounds(from: cp.round)
            History.shared.truncateConversation(t.log.id, fromUserTurn: cp.historyUser)
            // 这句成了新对话的首问：那条「接着问」的 AI 手势记录不再对（新对话只记对话记录）
            if let v = cp.ask.record { History.shared.deleteVoice([v]) }
            t.discardNote = AgentRouter.discardNote(question: cp.ask.question)
            Log.info("改成新对话：「\(cp.ask.question.prefix(30))」拆出去另开，原对话回到第 \(cp.round) 轮之前")
            if t.reopened { t.card.close() }
            self.conversations.runAgent(question: cp.ask.question, context: cp.ask.context, scene: cp.ask.scene, anchor: cp.ask.anchor, agent: cp.ask.agent,
                          origin: cp.ask.origin, carry: cp.ask.carry)
        }
        guard t.card.isRunning else { go(); return }
        Log.info("改成新对话：先停掉这一轮（session/cancel），停下后再拆")
        t.afterStop = go
        t.card.requestStop()
    }
}
