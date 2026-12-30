// AgentConversations.swift — 开着的对话：开新的、按记录重新打开、放回胶囊架、把卡片和会话接起来、发话
// 接着问还是新开在 AgentAsks，设置页和自动任务在后台接着办在 RecordHost。所有方法在主线程调用
import Cocoa

/// 接着办要认得是不是还在同一个 AI 服务上（中途换过再换回来也算换过）
struct AIServiceStamp: Equatable {
    let revision: Int
    let selected: RewriteAgent?
    let effective: RewriteAgent
}

final class AgentConversations {
    /// 要别的功能做的几样：建的时候由 App 传进来
    struct Links {
        var prompt: AskPrompt
        /// Agent 的启动目录
        var workDir: () -> URL
        /// 来源账本：这个会话改的记忆记到这份对话记录上
        var describeSession: (AgentSession, UUID?) -> Void
        /// 一份对话记录在列表里怎么叫
        var recordTitle: (ConversationRecord) -> String
        /// 「插入到 <App>」：插回发起时的输入框
        var insert: (String, AskField?, @escaping (AgentInsertOutcome) -> Void) -> Void
        /// 现在用的是哪个 AI 服务
        var service: () -> AIServiceStamp
        /// 卡片上的麦克风
        var followUpVoice: (AgentCard, FollowUpVoiceEvent) -> Void
        /// 正对着这张卡片说话
        var isFollowingUp: (AgentCardShell) -> Bool
        /// 输入胶囊上的「指一处」「截一块屏幕」 / 卡片关了，正在为它指的不指了
        var carry: (AgentCardShell.CarryTool, AgentCard) -> Void
        var carryEnded: (AgentCard) -> Void
    }

    let links: Links
    private(set) lazy var asks = AgentAsks(self)
    private(set) lazy var records = RecordHost(self)
    private(set) var agentCards: [ObjectIdentifier: AgentThread] = [:]
    private let openingRecords = ConversationOpenRequests()

    init(links: Links) { self.links = links }

    private static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// 这一问直接附上的图（见 AskPrompt.images）
    static func askImages(scene: AskScene?, carry: AskCarry, _ session: AgentSession) -> [String] {
        AskPrompt.images(scene: scene, carry: carry, acceptsImages: session.acceptsImages, exists: exists)
    }

    private static func sceneImage(_ scene: AskScene?, _ session: AgentSession) -> AskShot? {
        AskPrompt.shot(scene, acceptsImages: session.acceptsImages, exists: exists)
    }

    /// 卡片的过程里列出随这一问附上的东西（展开能看到 Agent 收到的是哪几张图、哪几个文件）
    static func showCarried(on card: AgentCard, scene: AskScene?, carry: AskCarry, session: AgentSession, suffix: String = "") {
        if let img = sceneImage(scene, session) {
            card.upsertTool(id: "scene-image" + suffix, title: img.isImage ? "附上手指按住的图片" : "附上手指下的截图",
                            kind: .read, status: "completed", detail: nil, images: [.file(img.path)])
        }
        let more = carry.extras.compactMap { sceneImage($0, session) }
        if !more.isEmpty {
            card.upsertTool(id: "scene-image-more" + suffix, title: "附上另外指的 \(more.count) 处的截图",
                            kind: .read, status: "completed", detail: nil, images: more.map { .file($0.path) })
        }
        if !carry.files.isEmpty {
            let pics = session.acceptsImages ? carry.files.filter(AskPrompt.isPicture) : []
            card.upsertTool(id: "carried-files" + suffix, title: "附上 \(carry.files.count) 个附件", kind: .read, status: "completed",
                            detail: carry.files.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n"), images: pics.map { .file($0) })
        }
    }

    static func insertTarget(_ f: AskField) -> AgentInsertTarget { AgentInsertTarget(app: f.appName, frame: f.frame) }

    // MARK: 开新的

    /// 不经语音、在屏幕下方开一个 Agent 对话（设置页的「升进已确认」等，调试也用它）
    func askAgent(_ q: String) {
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        runAgent(question: q, context: nil, scene: nil, anchor: CGPoint(x: f.midX, y: f.minY + 120), agent: AIAgentSelector.effective)
    }

    static func discardUnusedSession(_ session: AgentSession, kept: Bool) {
        session.close()
        if kept { ACPRewriter.shared.forgetSession(agent: session.agent, sessionId: session.id) }
    }

    /// origin：长按落在可编辑的输入框上时是那个输入框（草稿卡上「插入到 <App>」插回去）
    func runAgent(question: String, context: String?, scene: AskScene?, anchor: CGPoint, agent: RewriteAgent,
                          origin: AskField? = nil, preparedTask: AgentSession? = nil, carry: AskCarry = AskCarry()) {
        let originID = origin?.bundleID ?? scene?.bundleID
        let card = AnswerPanel.shared.openAgentCard(question: question, near: anchor, agentName: agent.displayName, appBundleID: originID,
                                                    originWindow: scene?.windowID)
        card.insertTarget = origin.map(Self.insertTarget)
        card.setRunning(true)
        let log = ConversationLog(id: History.shared.startConversation(agent: agent.displayName, app: scene?.app ?? origin?.appName, bundleID: originID,
                                                                       scene: links.prompt.sceneRecord(scene, carry), fieldText: context, question: question))
        card.conversationKey = log.id?.uuidString
        bindStar(card, log.id)
        // 关掉以后在任务面板「最近」里点了：用记录接着聊（在右上角展开）
        if let id = log.id { card.onReopen = { [weak self] in self?.continueConversation(id, reopen: true, bundleID: originID) } }
        // 卡片句柄要强引用：面板不持有句柄本身，弱引用会在回调前被释放（实测：会话刚建好就被误关）
        // 有对话记录的：会话留着（记下它的 id），重启后重新打开能接回来
        let started: (Result<AgentSession, Error>) -> Void = { [weak self] r in
            guard let self, !card.isClosed else {
                if case .success(let s) = r { Self.discardUnusedSession(s, kept: log.id != nil) }
                return
            }
            switch r {
            case .success(let session):
                History.shared.setSession(log.id, backend: agent.rawValue, sessionId: session.id)
                self.bind(card, session, log: log, scene: scene).origin = origin
                card.setModelInfo(session.configLabel)
                // 随问题附上的截图、附件也列出来：展开能看到 Agent 收到的是哪些
                Self.showCarried(on: card, scene: scene, carry: carry, session: session)
                session.send(self.links.prompt.text(question, context: context, scene: scene, carry: carry),
                             images: Self.askImages(scene: scene, carry: carry, session))
            case .failure(let e):
                log.commit(error: e.localizedDescription)
                card.showError(e.localizedDescription)
                card.setRunning(false)
            }
        }
        if let preparedTask { started(.success(preparedTask)) }
        else { ACPRewriter.shared.startAgentSession(agent: agent, cwd: links.workDir(), keep: log.id != nil, completion: started) }
    }

    // MARK: 按记录打开

    /// 记录、日报、菜单、任务面板共用同一入口。重复打开时保留原来的钉住状态。
    /// 从最近面板重开的新卡展开在右上角，主窗口中重开的新卡钉在手边。
    func continueConversation(_ id: UUID, reopen: Bool = false, bundleID: String? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.continueConversation(id, reopen: reopen, bundleID: bundleID)
            }
            return
        }
        let shelf = AnswerPanel.shared.shelf
        let shell = shelf.convs.first { !$0.isClosing && $0.conversationKey == id.uuidString }
        let thread = shell.flatMap { current in agentCards.values.first { $0.card.impl === current } }
        // 新建连接、回放、从胶囊架恢复时，都可能先有卡片再有会话。
        let connected = thread.map { !$0.session.needsReopen }
        let outcome = openingRecords.route(id, hasCard: shell != nil, running: shell?.running == true,
                                           connected: connected) { [weak self] in
            self?.continueConversation(id, reopen: reopen, bundleID: bundleID)
        }
        switch outcome {
        case .reveal:
            guard let shell, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
            let f = ScreenGeometry.toCG(screen.visibleFrame)
            shelf.bringToHand(shell, near: CGPoint(x: f.midX, y: f.minY + 120))
        case .wait:
            break
        case .open:
            // 无法恢复的旧卡已失效。关闭时先保存现有卡片状态，再从本地记录重放。
            if let shell {
                guard History.shared.conversation(id) != nil else { return }
                shell.close(animated: false)
            }
            let replacement = continueConversation(id, reopen: reopen, bundleID: shell?.bundleID ?? bundleID, near: nil, then: nil)
            if let shell { replacement?.impl.recoverInput(from: shell) }
        }
    }

    /// 有没有对话正在跑（后台整理据此不打扰）
    var hasRunningAgent: Bool { agentCards.values.contains { $0.session.isRunning } }

    /// 按会话的 mcpKey 找发起的那个对话（卡片关了的不算）
    func thread(mcpKey: String) -> AgentThread? { agentCards.values.first { $0.session.mcpKey == mcpKey && !$0.card.isClosed } }

    // MARK: 星标

    /// 卡片上的星标照记录显示（没有记录不显示），点了改记录；别处（记录页、概览）改了由 recordChanged 同步回来
    private func bindStar(_ card: AgentCard, _ id: UUID?) {
        guard let id else { card.starred = nil; card.onStar = nil; return }
        card.starred = History.shared.conversation(id).map { $0.starred != nil }
        card.onStar = { [weak card] on in
            guard History.shared.setStarred(id, on) else { return }
            Log.info("星标：「\(card?.topic.prefix(20) ?? "")」\(on ? "加星标" : "取消星标")")
        }
    }

    /// 某份对话记录变了：开着的那张卡的星跟着记录走（删掉了就不显示）；任务面板里的「星标」一节跟着刷新
    private func recordChanged(_ id: UUID) {
        let key = id.uuidString
        for t in agentCards.values where t.card.conversationKey == key && !t.card.isClosed {
            t.card.starred = History.shared.conversation(id).map { $0.starred != nil }
        }
        AnswerPanel.shared.shelf.starsChanged()
    }

    /// 任务面板「星标」一节：标了星、现在没开着的对话（最近更新的在前）
    func wireStarredShelf() {
        let shelf = AnswerPanel.shared.shelf
        let title = links.recordTitle
        shelf.starredRecords = {
            History.shared.starred.map { AgentShelfStarred(id: $0.id, topic: title($0),
                                                           bundleID: $0.originBundleID, updated: $0.updated) }
        }
        shelf.onOpenStarred = { [weak self] id in self?.openConversation(id) }
        NotificationCenter.default.addObserver(forName: History.recordChanged, object: History.shared, queue: .main) { [weak self] n in
            guard let id = n.userInfo?[History.recordKey] as? UUID else { return }
            self?.recordChanged(id)
        }
    }

    // MARK: 放回手边 / 胶囊架

    /// 菜单栏「最近对话」点了一个：还开着就拿到手边（收着的展开到屏幕上），关掉了就照记录重新打开（卡片、做过的事都在）。
    /// 刚按记录重开、还在接回会话的（设置页在后台接着办、自动任务的结果）也算开着：拿到手边，不另开一张
    func openConversation(_ id: UUID) {
        continueConversation(id)
    }

    /// 重启 / 重新安装后：上次开着的对话照样放回胶囊架（收着；归档的还在任务面板里），接回原来的会话。
    /// 看过的不会因为重启又闪琥珀；上次做到一半的照旧给一张「继续」的卡
    func restoreOpenConversations() {
        let shelf = AnswerPanel.shared.shelf
        let list = shelf.takeOpenList()
        guard !list.isEmpty else { return }
        shelf.restoringOpenList = true
        restoreNext(list[...], placed: 0, total: list.count)
    }

    /// 一个一个放：每个都要在主线程上回放整段记录、排一遍版（长对话要几百毫秒），连着放会把主线程堵上好几秒，
    /// 全系统的点按都等着本工具的事件 tap（久了系统还会把 tap 停掉）。中间让出 0.5 秒
    private func restoreNext(_ rest: ArraySlice<AgentOpenConversation>, placed: Int, total: Int) {
        let shelf = AnswerPanel.shared.shelf
        guard let e = rest.first else {
            Log.info("重启前开着 \(total) 个对话 → 放回胶囊架 \(placed) 个")
            shelf.restoringOpenList = false
            shelf.saveOpenList()
            return
        }
        var n = placed
        if let id = UUID(uuidString: e.key),
           reopenOnShelf(id, bundleID: e.bundleID, as: e.seen ? .seen : .unseen, archived: e.archived, main: e.main) != nil {
            n += 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.restoreNext(rest.dropFirst(), placed: n, total: total) }
    }

    /// 后台跑完的一份对话记录（定时任务，见 UnattendedRun）放到右上角：直接收在胶囊架上（不飞、不出窗口、不抢焦点），
    /// 接回那次的会话（接着问能接上）。放好后是「刚在后台做完、还没看」：下一拍胶囊架就按刚做完处理——没别的展开着就原地展开精简卡，
    /// 否则在圆点上闪琥珀（接不上会话的只闪琥珀，见 AgentShelfArrival.afterFailure）
    func presentBackgroundResult(_ id: UUID, bundleID: String? = nil) {
        guard reopenOnShelf(id, bundleID: bundleID, as: .fresh) != nil else { return }
        Log.info("后台跑完的对话放回右上角（\(id.uuidString.prefix(8))）")
    }

    /// 自动任务这一轮的结果要接进这份对话（UnattendedRun.holdConversation）：记录马上要多一轮、改记另一个会话，开着的那张卡得先让出来。
    /// - 没开着：.free，接好以后照常放回右上角；
    /// - 开着、空闲：先关掉（它手上的会话跟着关；没发出去的字留着），.released —— 接好以后调 reopen，照记录重新打开、收在胶囊架上，
    ///   算刚做完没看（没别的展开着就原地展开精简卡）。原来在手边、归档着的也放回胶囊架：新的一轮照「接着问」的规矩不再归档；
    /// - 正在跑一轮、还在接回会话、正对着它说话：.busy，这一次接不了（那一轮另开一份）
    func holdForTaskRound(_ id: UUID) -> AgentThreadHold {
        let shelf = AnswerPanel.shared.shelf
        guard let shell = shelf.convs.first(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else {
            return openingRecords.isPending(id) ? .busy : .free
        }
        guard !openingRecords.isPending(id), !shell.running, !links.isFollowingUp(shell),
              let thread = agentCards.values.first(where: { $0.card.impl === shell }), !thread.session.isRunning else { return .busy }
        let bundleID = shell.bundleID, main = shell.isMain
        Log.info("自动任务的结果要接进开着的对话（\(id.uuidString.prefix(8))）：先关掉这张卡，接好再打开")
        shell.close(animated: false)
        return .released(reopen: { [weak self] in
            guard let self else { return }
            let card = self.reopenOnShelf(id, bundleID: bundleID, as: .fresh, main: main)
            card?.impl.recoverInput(from: shell)
        })
    }

    /// 按记录重开一张卡、直接收在胶囊架上 —— 不经过手边、不飞、不抢焦点（hidden：圆点先藏着，等从发起处飞过去落地再露出来），
    /// 接回原来的会话（接不回来照老办法新开一个、第一句话前面带上文字记录）。接好以后是什么样子由 arrival 定（AgentShelfArrival）：
    /// 自动任务跑完的结果（presentBackgroundResult）是 .fresh「刚做完没看」，设置页在后台接着办（RecordDriver）是 .running「在跑」，
    /// 重启放回上次开着的是 .seen「看过了」/ .unseen。接上了调 then（在这张卡上接着发；接不上不调）。
    /// 记录不在了、这份对话已经开着（手边 / 收着 / 展开 / 归档，还在接回的也算）：不开，nil
    @discardableResult
    func reopenOnShelf(_ id: UUID, bundleID: String? = nil, as arrival: AgentShelfArrival, archived: Bool = false, main: Bool = false,
                               hidden: Bool = false, draft: RecordDraft? = nil, then: ((AgentThread) -> Void)? = nil) -> AgentCard? {
        guard History.shared.conversation(id) != nil,
              !AnswerPanel.shared.shelf.convs.contains(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else { return nil }
        return continueConversation(id, reopen: true, bundleID: bundleID, near: nil, then: then,
                                    onShelf: ShelfReopen(archived: archived, main: main, arrival: arrival, hidden: hidden, draft: draft))
    }

    /// 直接收在胶囊架上重开（reopenOnShelf）：归档着 / 主会话 / 接好以后什么样子 / 圆点先藏着等飞过去
    struct ShelfReopen {
        var archived = false
        var main = false
        var arrival: AgentShelfArrival
        var hidden = false
        var draft: RecordDraft?
    }

    /// near：长按接着问一个关掉不久的对话 → 在长按处附近重新打开（不钉住），会话建好后 then 接着发那一句。
    /// onShelf：直接收在胶囊架上（reopenOnShelf：不钉住、不展开）
    @discardableResult
    func continueConversation(_ id: UUID, reopen: Bool, bundleID: String?, near: CGPoint?, then: ((AgentThread) -> Void)?,
                                      onShelf: ShelfReopen? = nil) -> AgentCard? {
        // 旧记录没记哪几句是插话：先认出来、记到记录上（卡片状态的轮次跟着改），放回来时插话还算同一轮
        History.shared.adoptInterjections(id, notSaid: AICardReplay.notSaidByUser)
        guard let rec = History.shared.conversation(id), let version = History.shared.sessionVersion(id),
              !AnswerPanel.shared.shelf.convs.contains(where: { !$0.isClosing && $0.conversationKey == id.uuidString }),
              openingRecords.begin(id) else { return nil }
        // 记录里记着当时的会话、那个后端现在还能用：先接回原来的会话（它记得全部上下文）。接不回来再新开一个、把文字记录当前情给它
        let stored: (agent: RewriteAgent, sid: String)? = rec.backend.flatMap(RewriteAgent.init(rawValue:)).flatMap { a in
            rec.sessionId.flatMap { AIAgentSelector.ready(a) ? (a, $0) : nil }
        }
        // 只有带着操作排队接回的入口需要冻结本次选择。原会话不可用时也不能把待发内容带到新选择。
        let queuedService = onShelf?.arrival == .running ? links.service() : nil
        let agent = stored?.agent ?? queuedService?.effective ?? AIAgentSelector.effective
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        let originID = rec.originBundleID ?? bundleID
        let card = AnswerPanel.shared.openAgentCard(question: rec.title, near: near ?? CGPoint(x: f.midX, y: f.minY + 120), agentName: agent.displayName,
                                                    appBundleID: originID, docked: reopen && near == nil,
                                                    restoring: onShelf.map { ($0.archived, $0.main) }, hidden: onShelf?.hidden ?? false)
        if !reopen && near == nil { card.setPinned(true) }
        card.conversationKey = id.uuidString
        bindStar(card, id)
        asks.forgetClosed(id)      // 又开着了：不再是「关掉不久」的候选
        card.onReopen = { [weak self] in self?.continueConversation(id, reopen: true, bundleID: originID) }
        let replayStart = CFAbsoluteTimeGetCurrent()
        // 一轮一轮放回去（卡片、做过的事；一轮里拍过板后又被更新的照记录出更正卡）。有原文（结论 + tapkite 块）的用原文：卡片照样出来；旧记录只有正文
        let interjected = rec.interjectionFlags(notSaid: AICardReplay.notSaidByUser)
        card.replay(rec.turns.enumerated().map { i, t in
            switch t.role {
            case .user: return AgentReplayTurn(user: true, text: t.text, interject: interjected[i])
            case .assistant:
                let body = t.raw ?? t.text
                return AgentReplayTurn(user: false, text: body.isEmpty ? t.error.map { "（出错：\($0)）" } ?? "" : body, date: t.date)
            }
        }, states: rec.cardStates ?? [:])
        let replayMs = Int((CFAbsoluteTimeGetCurrent() - replayStart) * 1000)
        if let draft = onShelf?.draft {
            // 接通前尚未安装 bind 里的关闭与停止回调，先让这两个动作能够撤回追问。
            card.onClose = { draft.cancel("对话已关闭，草稿已保留") }
            card.onStop = { [weak card] in
                draft.cancel("已停止连接，草稿已保留")
                card?.close()
            }
        }
        card.setRunning(true)
        let log = ConversationLog(id: rec.id)
        Log.info("继续对话：「\(rec.title.prefix(30))」（\(rec.turns.count) 条，放回用了 \(replayMs) 毫秒）→ \(agent.displayName)\(stored != nil ? "，先试着接回原来的会话" : "")")
        let started: (Result<AgentSession, Error>, RewriteAgent?) -> Void = { [weak self] result, fresh in
            defer { self?.openingRecords.finish(id) }
            guard let self, !card.isClosed, History.shared.sessionVersion(id) == version,
                  History.shared.conversation(id)?.updated == rec.updated else {
                onShelf?.draft?.cancel("对话已关闭、移除或更新，请重新打开")
                if case .success(let session) = result { session.close() }
                if !card.isClosed { card.close() }
                return
            }
            if let queuedService, queuedService != self.links.service() {
                onShelf?.draft?.cancel("AI 服务已变更，请确认后重新发送")
                if case .success(let session) = result { session.close() }
                card.showError("AI 服务已变更，未发送。请重新打开对话。")
                card.setRunning(false)
                if let onShelf { card.finishRestore(as: onShelf.arrival.afterFailure) }
                return
            }
            switch result {
            case .success(let session):
                if let fresh {
                    // 仅浏览、接回失败或打开后直接关闭时，下一次仍优先尝试原会话。
                    log.prepareReplacement(version, backend: fresh.rawValue, sessionId: session.id, transcript: rec.transcript)
                    card.impl.pendingReplacement = true
                }
                let t = self.bind(card, session, log: log)
                card.setModelInfo(fresh == nil ? session.configLabel : "原会话暂未接回，将带上原记录继续。关闭后重新打开可重试。")
                // 最后一句没有回答 = 上次做到一半断了（应用退出、会话没了）：不用再手打「继续」，给一张卡，点一下接着做。
                // 长按接进来的、设置页在后台发的（then）马上会有新的一句，不用问；自动任务的结果是刚跑完的一轮，不是被打断的
                if then == nil, onShelf?.arrival != .fresh, rec.turns.last?.role == .user, let q = rec.turns.last?.text {
                    card.setMessage(AskPrompt.resumeMessage(question: q))
                    Log.info("继续对话：最后一句没做完（上次被打断）→ 给一张「继续」的卡")
                }
                card.setRunning(false)
                if let onShelf { card.finishRestore(as: onShelf.arrival) }
                then?(t)
            case .failure(let e):
                onShelf?.draft?.cancel("未能接回对话，请重新打开对话后重试")
                card.showError(e.localizedDescription)
                card.setRunning(false)
                if let onShelf { card.finishRestore(as: onShelf.arrival.afterFailure) }
            }
        }
        func openFresh(_ backend: RewriteAgent) {
            ACPRewriter.shared.startAgentSession(agent: backend, cwd: links.workDir(), keep: true) {
                started($0, backend)
            }
        }
        if let stored {
            ACPRewriter.shared.startAgentSession(agent: stored.agent, cwd: links.workDir(), resume: stored.sid, keep: true) { [weak self] result in
                if case .failure = result, !card.isClosed, History.shared.sessionVersion(id) == version,
                   History.shared.conversation(id)?.updated == rec.updated, queuedService == nil || queuedService == self?.links.service() {
                    openFresh(queuedService?.effective ?? AIAgentSelector.effective)
                } else {
                    started(result, nil)
                }
            }
        } else {
            openFresh(agent)
        }
        return card
    }

    // MARK: 卡片和会话接起来

    /// scene：首问那次长按的场景（接着问的判断要比应用、窗口）
    @discardableResult
    private func bind(_ card: AgentCard, _ session: AgentSession, log: ConversationLog, scene: AskScene? = nil) -> AgentThread {
        let key = ObjectIdentifier(card)
        let thread = AgentThread(card: card, session: session, log: log, key: log.id?.uuidString ?? "card-" + UUID().uuidString)
        thread.scene = scene
        agentCards[key] = thread
        // 来源账本：这个会话改的记忆记到这份对话记录上（每一轮什么时候开始、停下由会话自己报，见 AgentSession.monitor）
        links.describeSession(session, log.id)
        session.onEvent = { [weak thread] ev in
            guard !card.isClosed, !log.bindingConflict else { return }
            thread?.lastActive = Date()
            defer {
                // 这一轮停下了（「改成新对话」在等 cancelled）
                if case .turnEnded = ev { thread?.stopped() } else if case .error = ev { thread?.stopped() }
            }
            if let bound = log.observeReplacement(ev) {
                card.impl.pendingReplacement = false
                guard bound else {
                    thread?.session.close()
                    card.onFollowUp = nil
                    card.onCardAction = nil
                    card.onEditMessage = nil
                    card.setModelInfo("原会话未切换，请重新打开对话。")
                    card.showError("原记录已变化或无法保存，未切换会话。请重新打开对话。")
                    card.setRunning(false)
                    return
                }
                let model = thread?.session.configLabel ?? ""
                card.setModelInfo(model.isEmpty ? "已带上原记录继续" : model)
            }
            switch ev {
            case .message(let m):
                card.setMessage(m)
                log.reply = card.recordedReply   // 给人看的：正文（去掉卡片块）+ 卡片标题
                log.raw = card.restorableReply   // 重新打开用的：结论 + tapkite 块
                log.stage()                      // 边跑边存：进程被直接结束（重装、崩溃）时这一段不丢
            case .thought(let t): card.setThought(t)
            case .toolCall(let id, let title, let kind, let status, let detail, let images, let parent):
                if status != "in_progress" { Log.info("Agent 工具 [\(kind.rawValue)] \(title) · \(status)" + (parent == nil ? "" : "（子 Agent 里的）")) }
                // 子 Agent 里的一步挂在发起它的那一步下面，不是主 Agent 的一步：对话记录只记主 Agent 用过的工具（发起子 Agent 的那一步照样记）；
                // 发起它的那一步卡片上没见过（照常当一步排出来的）照样记
                if card.upsertTool(id: id, title: title, kind: kind, status: status, detail: detail, images: images, parent: parent) {
                    log.tool(id, title)
                    log.stage()
                }
            case .toolDropped(let id):
                log.untool(id)
                card.dropTool(id: id)
            case .plan(let items): card.setPlan(items)
            case .turnEnded(let reason):
                Log.info("Agent 一轮结束：\(reason)")
                log.commit(error: reason == "cancelled" ? "已停止" : nil)
                card.setRunning(false)
                // 卡片上点的按钮、Agent 回了一整段：卡片那边升成了正式的一轮，记录里也记成一问一答（重新打开、前情都带得上）
                if let q = card.takePromotedAction() { log.action(question: q, reply: card.recordedReply, raw: card.restorableReply) }
            case .error(let e):
                log.commit(error: e)
                card.showError(e)
                card.setRunning(false)
            case .background(let names):
                card.setBackgroundTasks(names)
            case .autonomousTurn(let why):
                // 后台的东西跑完了，Agent 自己接着做：当成新的一轮（问题那行写它为什么被叫起来），记录里也记一问一答
                let q = AskPrompt.autonomousQuestion(why)
                Log.info("Agent 自己开了一轮：\(q.prefix(80))")
                card.beginAgentRound(q)
                card.setRunning(true)
                log.commit()
                log.user(q)
            }
        }
        session.onPermission = { req, reply in
            Log.info("Agent 请求权限：\(req.title)")
            card.askPermission(title: req.title, detail: req.detail, options: req.options, completion: reply)
        }
        card.onStop = { session.cancel() }
        // 卡片上做过的事记进对话记录（排得再勤也最多 1 秒存一次；没变不存）
        var statesQueued = false
        card.onFlushed = { [weak card] in
            guard log.id != nil, !statesQueued else { return }
            statesQueued = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak card] in
                statesQueued = false
                guard let card, !card.isClosed, !log.bindingConflict else { return }
                History.shared.setCardStates(log.id, card.cardStateRecords())
            }
        }
        // Agent 用 TapKite 的工具预检过的画布：收到时不再自检
        if let k = session.mcpKey {
            card.canvasPreviewed = { spec in TapKiteMCPServer.shared.passedPreview(key: k, html: spec.html, height: spec.height) }
        }
        card.impl.sessionReady = { [weak session] in session?.needsReopen == false }
        card.onFollowUp = { [weak self, weak thread] text in
            guard let self, let thread else { return }
            self.say(text, thread: thread)
        }
        // 输入胶囊上的「指一处」「截一块屏幕」：带上的东西跟下一句一起发（见 say）
        card.onCarryTool = { [weak self, weak card] tool in
            guard let self, let card else { return }
            self.links.carry(tool, card)
        }
        // 卡片上点了交回 Agent 的按钮：隐藏消息，不算用户的一句话，也不开新一轮
        card.onCardAction = { [weak card, weak thread] message in
            guard let card else { return }
            // 从记录重新打开后第一下就是点卡片上的按钮：前情还没给过 Agent（新会话什么都不记得），一起带上
            // 这次点击另开了一轮：记录里记成用户的一句，这一轮的回答照常记
            if let q = card.takeActionRoundQuestion() {
                thread?.log.commit()
                thread?.log.user(q)
                thread?.checkpoint = nil
            }
            let primed = thread?.log.outgoingHidden(message) ?? message
            let out = [thread?.takeDiscardNote(), primed].compactMap { $0 }.joined(separator: "\n\n")
            thread?.lastActive = Date()
            if card.isRunning {
                session.steer(out)
            } else {
                session.send(out)
                card.setRunning(true)
            }
        }
        card.onEditMessage = { [weak card, weak thread] index, text in
            guard let card else { return }
            let old = card.userText(at: index) ?? ""
            Log.info("修改第 \(index + 1) 句后重新发给 Agent\(card.isRunning ? "（先停掉当前这一轮）" : "")")
            card.rewind(to: index, with: text)
            card.setRunning(true)
            thread?.checkpoint = nil       // 接进来的那一轮被换掉了：不能再「改成新对话」
            // 还在跑：会话先停掉这一轮，停下后再发；被换掉那一轮的余波不会再交过来
            let out = [thread?.takeDiscardNote(), log.rewind(toUser: index, with: text, replacing: old)].compactMap { $0 }.joined(separator: "\n\n")
            session.restart(out)
        }
        // 过程块第一行的「改成新对话」
        card.onSplit = { [weak self, weak thread] in
            guard let self, let thread else { return }
            self.asks.splitOut(thread)
        }
        // 插话那行的「改成新对话」：那句不是对这个对话说的 —— 从这里拿掉，告诉 Agent 别管它，用当时那次长按另开一个对话
        card.onSplitInterjection = { [weak self, weak thread, weak card] in
            guard let self, let thread, let card, let a = thread.interjectedAsk else { return }
            thread.interjectedAsk = nil
            card.removeLastInterjection()
            if let v = a.record { History.shared.deleteVoice([v]) }
            let note = "【刚才那句不是对你说的】用户刚才插进来的那句「\(a.question.prefix(120))」其实是另一件事，已经改成一个新的对话。别管那句，接着做原来的事；要是已经因为它动了什么，简短说明、能撤的撤回。"
            if card.isRunning { session.steer(note) } else { thread.discardNote = note }
            Log.info("插话改成新对话：「\(a.question.prefix(30))」从「\(card.topic.prefix(20))」里拿出来，另开")
            self.runAgent(question: a.question, context: a.context, scene: a.scene, anchor: a.anchor, agent: a.agent, origin: a.origin,
                          carry: a.carry)
        }
        // 「插入到 <App>」：插回发起时（最近一次长按）的输入框
        let insert = links.insert
        card.onInsert = { [weak thread] text, done in
            insert(text, thread?.origin, done)
        }
        card.onFollowUpVoice = { [weak self, weak card] in
            guard let self, let card else { return }
            self.links.followUpVoice(card, .tap)
        }
        card.onFollowUpVoiceHold = { [weak self, weak card] down in
            guard let self, let card else { return }
            self.links.followUpVoice(card, .hold(down))
        }
        card.onFollowUpVoiceCancel = { [weak self, weak card] in
            guard let card else { return }
            self?.links.followUpVoice(card, .cancel)
        }
        card.onFollowUpVoiceHoldOutside = { [weak self, weak card] out in
            guard let self, let card else { return }
            self.links.followUpVoice(card, .outside(out))
        }
        card.onClose = { [weak self, weak thread] in
            if !log.bindingConflict {
                log.commit()   // 没答完就关掉：留下已有的部分
                History.shared.setCardStates(log.id, card.cardStateRecords())
            }
            session.close()
            self?.agentCards[key] = nil
            self?.links.followUpVoice(card, .cancel)
            self?.links.carryEnded(card)
            guard let self, let thread else { return }
            thread.stopped()     // 「改成新对话」还在等这一轮停下：关掉了就不等了
            self.asks.closed(thread)
        }
        return thread
    }

    /// 用户在卡片里说了一句（打字或语音），或者长按的一句接进了这个对话（prompt：带上那次长按的场景；images：手指下的截图）：
    /// Agent 还在做就插话（马上看到，不排队；卡片上记一行，不开新一轮），否则开新一轮
    func say(_ text: String, thread t: AgentThread, prompt: String? = nil, images: [String] = [], splittable: Bool = false,
                     includeCardDraft: Bool = true) {
        let card = t.card, session = t.session, log = t.log
        var text = text, prompt = prompt, images = images
        // 卡片下面写了的标注：接在这句后面一起发（看得见、记进对话记录；隐藏前缀里带上那几张卡的 id），发了就清掉。
        // 长按接进来的那句（prompt 带着场景）也接上
        if includeCardDraft, let lines = card.takeNoteLines() {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = t.isEmpty ? lines : t + "\n\n" + lines
            prompt = prompt.map { $0 + "\n\n" + lines }
        }
        // 输入胶囊里带着的东西跟这句一起发，写法和首问一样：指的几处是【当前场景】【另外指的第 N 处】（截图直接附上），
        // 图片 / 文件给路径（图片也直接附上；文件、太大的图、插话时都靠路径）。
        // 长按接进来的那句（prompt 带着它自己的场景）在 continueThread 里已经把卡片里带的并进去了，到这里是空的
        let own = includeCardDraft ? card.takeCarried() : (scenes: [], files: [])
        let ownScenes = own.scenes.compactMap { $0 as? AskScene }
        var ownCarry: (scene: AskScene?, carry: AskCarry)?
        if !ownScenes.isEmpty || !own.files.isEmpty {
            let carry = AskCarry(extras: Array(ownScenes.dropFirst()), files: own.files)
            prompt = links.prompt.text(prompt ?? text, context: nil, scene: ownScenes.first, carry: carry)
            images += Self.askImages(scene: ownScenes.first, carry: carry, session)
            if let s = ownScenes.first { t.scene = s }
            ownCarry = (ownScenes.first, carry)
            Log.info("卡片里带的：\(ownScenes.count) 处、\(own.files.count) 个附件跟这句一起发（直接附上的图 \(images.count) 张）")
        }
        let steering = card.isRunning
        // 用户看不见的前缀：标注了哪几张卡（id）；接着问时再带上卡片状态账本（用户对上一轮的卡做了什么）
        let hidden = card.hiddenContext(includeLedger: !steering)
        if steering {
            Log.info("Agent 插话：「\(text.prefix(40))」")
            card.declinePermissions()   // 还在等确认的操作：当作「不要这样做，听我的」
            card.interject(text, steering: session.supportsSteering, splittable: splittable)
        } else {
            card.appendUser(text)
            t.checkpoint = nil          // 新的一轮：之前接进来的那一轮进了「往前 N 轮」，不能再拆
            // 这一轮的过程里列出随这句附上的东西（展开能看到 Agent 收到的是哪几张图、哪几个文件）
            if let c = ownCarry { Self.showCarried(on: card, scene: c.scene, carry: c.carry, session: session, suffix: "-own\(card.roundCount)") }
        }
        card.setRunning(true)
        t.lastActive = Date()
        log.commit()   // 被插话打断的这一轮：已有的部分记作上一句的回答（没有进行中的一轮时什么也不做）
        log.user(text, interject: steering)      // 插话记成插话：从记录重新打开时还算同一轮
        // 「改成新对话」之后的第一句：前面带上「刚才那一轮作废」
        let out = [t.takeDiscardNote(), hidden, log.outgoing(prompt ?? text)].compactMap { $0 }.joined(separator: "\n\n")
        if steering { session.steer(out) } else { session.send(out, images: images) }
    }

    /// 这张卡片接得住语音追问（还开着、接上了会话）
    func acceptsFollowUp(_ card: AgentCard) -> Bool { !card.isClosed && agentCards[ObjectIdentifier(card)] != nil }

    /// 语音追问得到文字后：发给对应卡片的会话
    func deliverFollowUp(_ text: String, to card: AgentCard) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !card.isClosed, let entry = agentCards[ObjectIdentifier(card)] else {
            Log.info("语音追问：\(t.isEmpty ? "没有拿到文字" : "卡片已关闭")")
            return
        }
        if card.isEditing {
            Log.info("语音修改：「\(t)」")
            card.submitEdit(t)
            return
        }
        // 「插进去」「就这么回」：按最近那张草稿卡的插入，不发给 Agent
        if card.handleLocalCommand(t) { return }
        Log.info("语音追问：「\(t)」→ 发给 Agent")
        say(t, thread: entry)
    }
}
