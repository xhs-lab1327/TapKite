// Coordinator.swift — TapKite 会话调度
// 长按 → 聆听（按住说话）→ 松手 → 识别 → 解析 → 执行 → 反馈
// 快速松手（长按触发后不到 0.6s 且还没说话）→ 切换为「说完自动结束」
// 开头和结尾不丢字：按下停了一小会儿没动（多半要成为长按）就先看是不是输入框、内置识别先开麦克风（pressIntent）；
// 松手结束的多听一小段（ExternalVoice.releaseTail）。见 docs/how-it-works.md
import Cocoa

final class Coordinator: TouchLayerDelegate {
    static let shared = Coordinator()
    var prepareAIGesture: () -> Bool = { true }
    var currentAIService: () -> RewriteAgent? = { AIAgentSelector.effective }

    private let parser = CommandParser()
    private enum State {
        case idle, listening, finishing, executing
        /// 按 esc 能取消：在听，或者说完了还在等识别 / 输入法给字
        var cancellable: Bool { self == .listening || self == .finishing }
    }
    private var state: State = .idle {
        didSet { if state.cancellable != oldValue.cancellable { setEscWatch(state.cancellable) } }
    }
    /// 没在听、没在执行（调试通道用）
    var isIdle: Bool { state == .idle && aiGesture == nil }
    private var context: VoiceContext = .desktop
    private var triggerTime: TimeInterval = 0
    private var transcript = ""
    private var sessionID = 0
    private var holdMode = true
    private enum Mode { case command, dictation }
    private var mode: Mode = .command
    private var dictationTarget: TextFocus?
    var isDictating: Bool { mode == .dictation && state != .idle }
    /// 本次语音交给 AI（改写或提问）
    private var aiMode = false
    private var aiAnchor: CGPoint = .zero
    /// 字条里点话筒说的那一段：已经打的字，说的接在后面
    private var aiPrefix = ""
    /// 这一段说完不发出、交给字条接着写（说话时点了胶囊；或者是在字条里点话筒说的）
    private var aiVoiceToTyping = false
    /// 这一段是在字条里点话筒说的：不出胶囊，说的话直接显示在字条里
    private var composerVoice = false
    /// 字条发出的那一句还带着的东西（另外指的几处、贴的附件）和「一定改写」：handleAI 取走
    private var aiCarry = AskCarry()
    private var aiForceRewrite = false
    /// 这一句是字条发出的：没办成（改写失败）时把话留回字条，下次打开按 ↑ 拿回来
    private var aiFromComposer = false
    /// 交给输入法/第三方听写的会话
    private var external: (shortcut: ExternalVoice.Shortcut, provider: VoiceProvider)?
    private var externalTimeout: DispatchWorkItem?
    /// 正在用暂存框的那一段输入法语音（取消后马上又开始一段时，旧的收尾不能动它）
    private var stagingOwner = 0
    /// 连续几轮共用暂存框时记住最初的输入法，只允许最后接手的一轮恢复。
    private var originalInputSource: String?
    /// 已拿到文字，还在等改写或填框。此时取消可以立即恢复，不必等待旧请求返回。
    private var restoreAfterRouting: (() -> Void)?
    /// 交给输入法时长按的位置：说完后在这里点一下，把光标放回去再插入
    private var externalClickPoint: CGPoint?
    /// 输入法的语音条：按语音键之前已有的窗口，和按键后新出现语音条的进程（按键 0.8 秒后才知道）
    private var voiceBar: (sid: Int, before: Set<CGWindowID>, pids: Set<pid_t>)?
    /// 内置识别、长按在表格 / 幻灯片的编辑区上：说完后在这里点一下（选中格子 / 进入文本框）再填
    private var canvasClickPoint: CGPoint?
    /// AI 手势长按处的场景（说话期间在后台取好）；token 防止上一次的结果晚到
    private var aiScene: AppContext?
    private var aiScenePending = false
    private var aiSceneToken = 0
    /// 胶囊内说话和打字可以互切，手势开始时的服务和松手规则不能随设置改变。
    private struct AIGesture {
        enum Stage { case probing, waitingForMicrophone, active }
        let token: Int
        let agent: RewriteAgent
        let revision: Int
        let typing: Bool
        var stage: Stage = .probing
    }
    private var aiGesture: AIGesture?
    private var aiServiceRevision = 0
    private var aiProbe: DispatchWorkItem?
    private var lastTranscriptChange: TimeInterval = 0
    /// 最近一次长按成立的时刻（只为了在日志里写「长按成立后多久按下语音键」）
    private var holdRecognizedAt: TimeInterval = 0
    private var watchdog: Timer?
    /// 听 / 收尾时接住 esc 的事件 tap（只在这时开着）
    private var escTap: CFMachPort?

    private var hud: HUDController { .shared }
    private var speech: SpeechEngine { .shared }
    private var composer: Composer { .shared }

    func setup() {
        speech.onPartial = { [weak self] t in
            guard let self, self.state == .listening else { return }
            if t != self.transcript { self.lastTranscriptChange = ProcessInfo.processInfo.systemUptime }
            self.transcript = t
            self.hud.update(transcript: self.aiJoin(t))
            if self.composerVoice { self.composer.showVoice(self.aiJoin(t)) }
        }
        speech.onLevel = { [weak self] l in
            guard let self, self.state == .listening else { return }
            self.hud.update(level: l)
            if self.mode == .dictation { MicBubble.shared.update(level: l) }
        }
        // 交给输入法听写时识别不在我们这里：另开一路只听音量，胶囊的声纹照样跟着说话起伏
        MicLevelMonitor.shared.onLevel = { [weak self] l in
            guard let self, self.state == .listening, self.external != nil else { return }
            self.hud.update(level: l)
            if self.mode == .dictation { MicBubble.shared.update(level: l) }
        }
        speech.onAutoEnd = { [weak self] in self?.finishListening() }
        speech.onError = { [weak self] msg in
            guard let self, self.state == .listening || self.state == .finishing else { return }
            if self.aiMode, self.aiVoiceToTyping {   // 说完要交给字条的：出错（多半是没说话）就带着已有的字回字条
                self.speech.cancel()
                self.showAITyping(text: self.aiJoin(self.transcript))
                return
            }
            if !self.transcript.isEmpty { self.finishListening(); return }
            self.fail(msg)
        }
        // 手指已经松开还在听（说完自动结束、点麦克风开始的）：点别处就结束。
        // 只看其它应用收到的点击：胶囊、麦克风按钮、回答卡片上的点击各有各的用处；随航上的轻点转发给应用后也在这里
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            self?.clickedElsewhere(at: e.timestamp)
        }
        composer.pickKeys = {
            let h = ComposerHotkeyMonitor.configured
            return ComposerPickHint.keys(h, title: ComposerHotkeyMonitor.title(h))
        }
        composer.route = { [weak self] text, scene, field, extra in
            self?.composerRoute(text, scene: scene as? AppContext, field: field != nil, extra: extra) ?? Composer.Route()
        }
        composer.submit = { [weak self] d in self?.submitComposer(d) ?? false }
        composer.startVoice = { [weak self] typed in self?.startComposerVoice(typed: typed) ?? false }
        composer.stopVoice = { [weak self] in self?.stopComposerVoice() }
        // 字条上的「指一处」：点的那一点和长按一样取场景
        composer.pickScene = { [weak self] p in self?.addComposerScene(at: p) }
        composer.cancelVoice = { [weak self] in
            guard let self else { return }
            if self.composerVoice { self.cancelSession() } else { self.composer.endVoice(text: nil) }
        }
        TouchLayer.shared.delegate = self
        wireStarredShelf()
        TouchLayer.shared.holdSessionActive = { [weak self] in self.map { $0.state == .listening && $0.holdMode } ?? false }
        // 长按落在应用内容区：是输入框就语音输入；不是输入框由调用方处理（手指 → 右键，笔 → 原样交还给应用）
        TouchLayer.shared.overlayContentLongPress = { [weak self] p, done in
            guard let self, Settings.shared.voiceTypingEnabled, Settings.shared.voiceTypingLongPress else { return false }
            let sid = self.sessionID
            self.holdRecognizedAt = ProcessInfo.processInfo.systemUptime
            TextInputProbe.queue.async {
                let focus = TextInputProbe.textFocusUsingEarly(at: p)   // 按下后提前看过的直接用（pressIntent）
                DispatchQueue.main.async {
                    guard sid == self.sessionID, Settings.shared.enabled else { return }
                    if let f = focus { self.beginDictation(target: f, holdMode: true, at: p) }
                    done(focus != nil)
                }
            }
            return true
        }
        // 一次按下 / 触摸停了一小会儿没动、多半要成为长按：趁长按成立前先准备（看是不是输入框、内置识别先开麦克风）
        TouchLayer.shared.onPressIntent = { [weak self] p, intent in self?.pressIntent(at: p, intent) }
        // 输入框里选着字时按在这个输入框上：照旧扣住按下（长按选中的字 = 说话替换它，按下交给应用会把选区点没）
        TouchLayer.shared.contentPressNeedsHold = { p in
            guard let c = FocusTracker.shared.current, (c.selection?.length ?? 0) > 0 else { return false }
            return c.frame.insetBy(dx: -4, dy: -4).contains(p)
        }
    }

    // MARK: - 输入框语音输入

    /// 麦克风按钮被点：未在听写 → 开始；正在听写 → 结束并输入
    func toggleDictationFromBubble() {
        if external != nil { endExternalDictation(); return }
        if state == .listening, mode == .dictation { finishListening(); return }
        guard state == .idle, let t = MicBubble.shared.focus ?? FocusTracker.shared.current else { return }
        beginDictation(target: t, holdMode: false, at: nil)
    }

    // MARK: AI 手势

    func aiServiceChanged(to agent: RewriteAgent?) {
        if let gesture = aiGesture, agent == gesture.agent { return }
        aiServiceRevision &+= 1
        if aiGesture != nil { cancelAIGesture("AI 服务已变更，已取消，请重新按住") }
    }

    private func cancelAIGesture(_ message: String) {
        fail(message)
        TouchLayer.shared.resetTouchState()
    }

    private func clearAIGesture() {
        aiProbe?.cancel()
        aiProbe = nil
        aiGesture = nil
        aiSceneToken &+= 1
        aiScenePending = false
        aiScene = nil
        aiPrefix = ""
        aiVoiceToTyping = false
        aiCarry = AskCarry()
        aiForceRewrite = false
        aiFromComposer = false
    }

    private func validAIGesture() -> Bool {
        guard let gesture = aiGesture, gesture.token == aiSceneToken else { return false }
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess() else {
            cancelAIGesture("全局手势已停用，已取消")
            return false
        }
        guard gesture.revision == aiServiceRevision, gesture.agent == currentAIService(),
              gesture.agent == AIAgentSelector.effective else {
            cancelAIGesture("AI 服务已变更，已取消，请重新按住")
            return false
        }
        return true
    }

    /// 准备输入法或权限前检查一次；实际调用内置识别或外部快捷键前再检查并标记开始。
    private func checkAIMicrophone(starting: Bool) -> Bool {
        guard validAIGesture(), let gesture = aiGesture, gesture.stage != .probing else { return false }
        if gesture.stage == .waitingForMicrophone, TouchLayer.shared.aiPointerReleased {
            cancelAIGesture("已松手，未开始录音，请重新按住")
            return false
        }
        if starting { aiGesture?.stage = .active }
        return true
    }

    func touchLayerAIBegan(at point: CGPoint) {
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess(), prepareAIGesture(), let agent = currentAIService(),
              agent == AIAgentSelector.effective else { return }
        // 字条开着：再长按 = 把这里也带上（不开新的）。正在字条里说话时不理
        if composer.isOpen {
            if !composer.isListening { addComposerScene(at: point) }
            return
        }
        // 先作废上一轮，避免在新探测等待期间旧识别结果借用新手势的身份。
        if !isIdle { invalidateSession(); hud.dismiss(animated: true) }
        aiSceneToken &+= 1
        let token = aiSceneToken
        aiGesture = AIGesture(token: token, agent: agent, revision: aiServiceRevision,
                              typing: Settings.shared.aiInputMode == "typing")
        aiScene = nil
        aiScenePending = true
        holdRecognizedAt = ProcessInfo.processInfo.systemUptime
        let deadline = DispatchTime.now() + 3
        let probe = DispatchWorkItem { [weak self] in
            // 表格 / 幻灯片的编辑区不当输入框：AI 手势在这里说的多是「求和」「排序」「这页加个标题」这类要 Agent 去做的事
            let focus = TextInputProbe.textFocusUsingEarly(at: point).flatMap { $0.isCanvas ? nil : $0 }
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.aiSceneToken, self.validAIGesture(),
                      let gesture = self.aiGesture, gesture.stage == .probing else { return }
                self.aiProbe = nil
                guard DispatchTime.now() < deadline else {
                    self.cancelAIGesture("应用响应超时，已取消，请重新按住")
                    return
                }
                if gesture.typing {
                    // 打字：开一张字条。字条不属于这次语音会话（松手、别的长按都不影响它），手势到这里就结束
                    self.clearAIGesture()
                    self.openComposer(target: focus, at: point, agent: gesture.agent, scene: .probe(point))
                    return
                }
                self.aiGesture?.stage = .waitingForMicrophone
                self.beginDictation(target: focus, holdMode: true, at: point, ai: true)
                guard token == self.aiSceneToken else { return }
                guard self.aiMode, self.state == .listening else {
                    self.clearAIGesture()
                    self.aiMode = false
                    return
                }
                let contextProbe = DispatchWorkItem { [weak self] in
                    let scene = TextInputProbe.appContext(at: point, target: focus)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, token == self.aiSceneToken, self.aiScenePending else { return }
                        self.aiProbe = nil
                        self.aiScene = scene
                        self.aiScenePending = false
                        if let s = scene { Log.info("AI 场景：\(s.summary)") }
                    }
                }
                self.aiProbe = contextProbe
                TextInputProbe.queue.async(execute: contextProbe)
            }
        }
        aiProbe = probe
        TextInputProbe.queue.async(execute: probe)
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, token == self.aiSceneToken, self.aiGesture?.stage == .probing else { return }
            self.cancelAIGesture("应用响应超时，已取消，请重新按住")
        }
    }

    /// resume：在字条里点话筒说的（不出胶囊，已经打的字留着，说的接在后面、直接显示在字条里）
    func beginDictation(target: TextFocus?, holdMode: Bool, at point: CGPoint?, ai: Bool = false, resume: Bool = false,
                        followUp: AgentCard? = nil) {
        guard Settings.shared.enabled, ai || Settings.shared.voiceTypingEnabled else { return }
        guard !ai || checkAIMicrophone(starting: false) else { return }
        invalidateSession(keepingAIScene: ai)
        let sid = sessionID
        followUpCard = followUp
        aiMode = ai
        let frame = target?.frame ?? CGRect(origin: point ?? .zero, size: .zero)
        let anchor = CGPoint(x: point?.x ?? frame.midX, y: frame.maxY + 90)
        aiAnchor = point ?? anchor
        if !resume {
            aiPrefix = ""
            aiVoiceToTyping = false
        }
        if ExternalVoice.usesExternal { beginExternalDictation(target: target, holdMode: holdMode, at: point, anchor: anchor, resume: resume); return }
        guard speech.isAuthorized else {
            hud.beginListening(at: anchor, context: .desktop, title: "需要授权", icon: nil, hint: "")
            hud.showResult(.fail("请先允许麦克风和语音识别权限"))
            speech.requestAuthorization { _ in }
            return
        }
        state = .listening
        mode = .dictation
        dictationTarget = target
        // 编辑区：长按时按下被本工具接住了，格子没选中、文本框没进入；说完先点一下长按处再填
        canvasClickPoint = target.flatMap { t in t.isCanvas ? point.map { Self.clickPoint($0, in: t.frame) } : nil }
        triggerTime = ProcessInfo.processInfo.systemUptime
        lastTranscriptChange = triggerTime
        transcript = ""
        self.holdMode = holdMode
        FocusTracker.shared.clearTypingSuppression()
        if let t = target { MicBubble.shared.show(for: t); MicBubble.shared.setListening(true) }
        if !resume {
            let who = hudApp(target: target, at: point, ai: ai)
            hud.beginListening(at: anchor, context: .desktop, title: who.title, icon: who.icon,
                               hint: holdMode ? "按住说话" : "说完自动结束", ai: ai, typingSwitch: ai ? aiTypingSwitch : nil)
            if ai { glowForAI(at: point, target: target) }
        }
        startWatchdog()
        speech.dictationMode = true
        defer { speech.dictationMode = false }
        do {
            guard sid == sessionID, !ai || checkAIMicrophone(starting: true) else { return }
            try speech.start(localeID: Settings.shared.localeID, contextualStrings: [], autoEnd: !holdMode)
            Log.info("\(ai ? "AI" : "语音输入") #\(sessionID) 开始：\(target?.summary ?? "无输入框")")
        } catch {
            fail(error.localizedDescription)
        }
    }

    // MARK: 字条（AI 手势之后打字；面板在 Composer.swift，规矩在 ComposerModel.swift）

    /// AI 说话时点胶囊：改用打字
    private var aiTypingSwitch: () -> Void {
        let token = aiSceneToken
        return { [weak self] in
            guard let self, token == self.aiSceneToken else { return }
            self.switchAIToTyping()
        }
    }

    /// 字条记着的：这次用的 AI 服务；发出前在哪点一下把光标放回长按处的输入框
    private struct ComposerOwner {
        let agent: RewriteAgent
        let click: CGPoint?
    }

    /// 字条的第一处场景从哪来
    private enum ComposerSceneSource {
        /// 现取长按处的
        case probe(CGPoint)
        /// 说话时已经取好了
        case ready(AppContext?)
        /// 快捷键唤起，没有手指：取前台窗口和选区
        case front
    }

    /// 开一张字条。字条不属于语音会话：松手、之后别的长按和语音都不影响它，发出时才回到 handleAI / ask
    /// pressed：是手指 / 指针长按出来的（放波纹；按着输入框时发出前在长按处点一下把光标放回去）。
    /// 快捷键唤起的不是：光标本来就在输入框里，点一下反而会把它挪走、把选区点没
    private func openComposer(target: TextFocus?, at point: CGPoint, agent: RewriteAgent, text: String = "", capsule: CGRect? = nil,
                              scene source: ComposerSceneSource, pressed: Bool = true, ripple: Bool = true) {
        guard Settings.shared.enabled else { return }
        let field = target.map { t -> Composer.Field in
            let text = VoiceRouter.shared.sourceTextForAI(t)?.text
            return Composer.Field(app: t.appName, bundleID: t.bundleID, chars: text?.count ?? 0, text: text, payload: t)
        }
        let owner = ComposerOwner(agent: agent, click: pressed ? returnClickPoint(target, at: point) : nil)
        // 按着输入框时不接在胶囊的位置上：那里会盖住输入框
        let id = composer.open(Composer.Request(point: point, capsule: target == nil ? capsule : nil, avoid: target?.frame,
                                                field: field, text: text, owner: owner))
        let center = target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? point
        hud.flashGlow(at: point, windowFrame: Self.appWindow(at: center)?.frame, ripple: ripple)
        Log.info("字条：打开（\(target?.summary ?? "无输入框")\(text.isEmpty ? "" : "，已有 \(text.count) 字")）")
        switch source {
        case .ready(let s):
            finishComposerScene(id, s)
        case .probe(let p):
            TextInputProbe.queue.async { [weak self] in
                let s = TextInputProbe.appContext(at: p, target: target)
                DispatchQueue.main.async { self?.finishComposerScene(id, s) }
            }
        case .front:
            // 给一个屏幕外的点：手指下什么都没有，只取应用、窗口和选中的文字
            TextInputProbe.queue.async { [weak self] in
                let s = TextInputProbe.appContext(at: CGPoint(x: -20000, y: -20000), target: target)
                DispatchQueue.main.async { self?.finishComposerScene(id, s) }
            }
        }
    }

    private func finishComposerScene(_ id: Int, _ s: AppContext?) {
        if let s { Log.info("字条 · 场景：\(s.summary)") }
        composer.finishScene(id, facts: s.map(Self.sceneFacts), bundleID: s?.bundleID, payload: s)
    }

    private static func sceneFacts(_ s: AppContext) -> ComposerSceneFacts {
        ComposerSceneFacts(app: s.app, window: s.windowTitle ?? s.pageTitle, selection: s.selection?.count, pointed: s.pointed?.count,
                           image: s.image?.isImage, terminal: s.terminal != nil, url: s.url, selectionText: s.selection, pointedText: s.pointed,
                           around: s.before != nil || s.after != nil, links: s.links.count, terminalText: s.terminal, imagePath: s.image?.path)
    }

    /// 字条开着时再长按别处：把那里也带上
    private func addComposerScene(at point: CGPoint) {
        guard let id = composer.beginScene(from: point) else {
            Log.info("字条：已经带满 \(ComposerChips.max) 样，这一处没带上")
            hud.showResult(.fail("字条已经带满 \(ComposerChips.max) 样了"))
            return
        }
        hud.flashGlow(at: point, windowFrame: Self.appWindow(at: point)?.frame, ripple: true)
        composer.activate()   // 停着的字条亮回来、拿回键盘：看得见加上了，接着就能写
        Log.info("字条：再带上一处 (\(Int(point.x)),\(Int(point.y)))")
        TextInputProbe.queue.async { [weak self] in
            // 按在终端上取画面上的字；按在别的输入框上不当输入框（它的内容不另外给），取手指下的字
            let terminal = TextInputProbe.textFocus(at: point).flatMap { t in
                t.isWebTerminal || TextInputProbe.terminalBundleIDs.contains(t.bundleID ?? "") ? t : nil
            }
            let s = TextInputProbe.appContext(at: point, target: terminal)
            DispatchQueue.main.async { self?.finishComposerScene(id, s) }
        }
    }

    /// 字条的去向列表：现在有哪些对话、哪些正在做、自动此刻会去哪
    private func composerRoute(_ text: String, scene: AppContext?, field: Bool, extra: Bool) -> Composer.Route {
        let running = Set(agentCards.values.filter { !$0.card.isClosed && $0.card.isRunning }.map(\.key))
        // 按着输入框：改写还是提问、接着哪个对话要等发出时问快速模型；一看就是在问的、还带了别的东西的（一定交给 Agent，
        // 见 submitComposer）现在就能说去哪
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
            RouteCandidate(id: rec.id.uuidString, topic: WorkspaceRecord.conversation(rec).title,
                           lastQuestion: rec.turns.last { $0.role == .user }?.text ?? "", appName: rec.app, bundleID: rec.originBundleID,
                           windowTitle: nil, lastActive: rec.updated)
        }
        // ⌘1、⌘2…：右上角那一排从左往右数（眼睛看到的顺序）
        let numbered = AnswerPanel.shared.shelf.rowLeftToRight.compactMap { shell in
            agentCards.values.first { $0.card.impl === shell && !$0.card.isClosed }?.key
        }
        return Composer.Route(candidates: candidates, starred: starred, running: running,
                              preview: known ? routeDecision(text, scene: scene, hint: nil) : nil, numbered: numbered)
    }

    /// 字条回车：发出。返回 false = 这会儿发不了（字条留着）
    private func submitComposer(_ d: Composer.Draft) -> Bool {
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess(), prepareAIGesture(), let agent = currentAIService(),
              agent == AIAgentSelector.effective else {
            Log.info("字条：AI 服务还没准备好，先不发")
            return false
        }
        // 字条是在另一个 AI 服务下写的（期间换了服务，或者自动退到了另一个）：不悄悄发给新的。
        // 说一声、把字条改记成现在的服务，再按一次回车才发
        if let owner = d.owner as? ComposerOwner, owner.agent != agent {
            Log.info("字条：AI 服务换成了 \(agent.displayName)，先不发，等再按一次回车")
            composer.owner = ComposerOwner(agent: agent, click: owner.click)
            hud.showResult(.fail("AI 服务换成了 \(agent.displayName)，再按一次回车发给它"))
            return false
        }
        let target = d.field as? TextFocus
        let scenes = d.scenes.compactMap { $0 as? AppContext }
        let scene = scenes.first
        let carry = AskCarry(extras: Array(scenes.dropFirst()), files: d.files)
        Log.info("字条发出：「\(d.text.prefix(60))」· 去向 \(d.destination) · 带了 \(scenes.count) 处、\(d.files.count) 个附件")
        // 不在输入框上、或者自己选了去哪个对话：不用问快速模型，直接交给 Agent。
        // 按着输入框但还带了别的东西（另外指的地方、图、文件）也交给 Agent：改写用的快速模型只看得到输入框里的字，
        // 「照截图改」它改不了；Agent 看得到，改好的做成草稿卡，点「插入到 <App>」放回输入框
        let hasCarry = !carry.extras.isEmpty || !carry.files.isEmpty
        let direct: RouteDecision?
        switch d.destination {
        case .new: direct = AgentRouter.picked(.new, utterance: d.text)
        case .conversation(let id): direct = AgentRouter.picked(.continue(id), utterance: d.text)
        case .auto, .rewrite: direct = target == nil || hasCarry ? routeDecision(d.text, scene: scene, hint: nil) : nil
        }
        if let dec = direct {
            let source = target.flatMap { VoiceRouter.shared.sourceTextForAI($0) }
            Log.info("字条：→ Agent（\(agent.displayName)）· \(dec.summary)")
            ask(dec, AgentAsk(question: dec.utterance, context: source?.text, scene: scene, anchor: d.anchor, agent: agent, origin: target,
                              spoken: d.text, carry: carry))
            return true
        }
        guard let target else { return false }
        // 上一句（改写 / 判断）还在处理：这一句先不发，不然会把它顶掉、什么结果都没有
        guard state != .executing else {
            Log.info("字条：上一句还在处理，这一句先不发")
            return false
        }
        // 按着输入框（自动 / 改写）：是改写还是提问要问快速模型。处理中的胶囊接在字条的位置上，之后和说完松手走同一条路
        let spot = composer.capsuleFrame
        composer.close(animated: false)   // 马上让开：下面要在输入框里点一下把光标放回去
        invalidateSession()
        aiSceneToken &+= 1
        aiGesture = AIGesture(token: aiSceneToken, agent: agent, revision: aiServiceRevision, typing: true, stage: .active)
        aiScene = scene
        aiScenePending = false
        aiCarry = carry
        aiForceRewrite = d.destination == .rewrite
        aiFromComposer = true
        aiMode = true
        mode = .dictation
        dictationTarget = target
        holdMode = false
        aiAnchor = d.anchor
        state = .executing
        let sid = sessionID
        let who = hudApp(target: target, at: d.anchor, ai: true)
        hud.beginProcessing(over: spot ?? CGRect(x: d.anchor.x - 100, y: d.anchor.y + 24, width: 200, height: 44),
                            title: who.title, icon: who.icon, transcript: d.text)
        glowForAI(at: d.anchor, target: target)
        guard let p = (d.owner as? ComposerOwner)?.click else { handleAI(d.text, target: target, sid: sid); return true }
        TouchLayer.shared.forwardClick(at: p)   // 字条交还键盘焦点后，光标放回长按处
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.sessionID else { return }
            self.handleAI(d.text, target: target, sid: sid)
        }
        return true
    }

    /// 正在指一处时，唤起字条的那个修饰键按了一下把它取消了：什么时候。紧跟着的第二下（习惯性地连按了两下）不再进指一处
    private var pickTapCancelledAt: Date?

    /// 字条开着时又按了一次唤起的快捷键：停着的 → 回到字条接着写；正在写 → 指一处；正在指 → 不指了
    private func summonAgain() {
        if composer.isPicking {
            Log.info("字条：再按一次快捷键 → 不指了")
            composer.cancelPick()
            return
        }
        if let t = pickTapCancelledAt, Date().timeIntervalSince(t) < 0.6 { pickTapCancelledAt = nil; return }
        guard composer.isActive else { composer.activate(); return }
        Log.info("字条：再按一次快捷键 → 指一处")
        composer.pickFromHotkey()
    }

    /// 唤起字条的那个修饰键干干净净地按了一下（连按两下的第一下也会来）：字条正在指一处 → 不指了
    func composerHotkeyTapped() {
        guard composer.isOpen, composer.isPicking else { return }
        Log.info("字条：按了一下快捷键的那个键 → 不指了")
        pickTapCancelledAt = Date()
        composer.cancelPick()
    }

    /// 快捷键唤起（不用手势）：光标在某个输入框里 → 对着这个输入框（能改写）；否则对着前台窗口。
    /// 字条已经开着 → 停着的回到字条接着写，正在写的进指一处，正在指的不指了（summonAgain）
    func summonComposer() {
        guard Settings.shared.enabled else { return }
        if composer.isOpen { summonAgain(); return }
        guard TouchLayer.shared.hasGlobalAccess(), prepareAIGesture(), let agent = currentAIService(),
              agent == AIAgentSelector.effective else { return }
        // 正在听的那一段不要了；还在处理的（改写、判断）不动它，让它办完
        if state != .executing, !isIdle { invalidateSession(); hud.dismiss(animated: true) }
        let sid = sessionID
        TextInputProbe.focusedTextAsync { [weak self] focus in
            DispatchQueue.main.async {
                guard let self, sid == self.sessionID, !self.composer.isOpen, Settings.shared.enabled else { return }
                // 表格 / 幻灯片的编辑区、本工具自己的输入框不当输入框
                let me = getpid()
                let focus = focus.flatMap { $0.isCanvas || $0.pid == me ? nil : $0 }
                Log.info("字条：快捷键唤起")
                self.openComposer(target: focus, at: Self.summonPoint(focus), agent: agent, scene: .front, pressed: false, ripple: false)
            }
        }
    }

    /// 快捷键唤起时字条出现在哪：小输入框的下沿；大的编辑区里中间偏下；没有输入框就在前台窗口（没有窗口就鼠标所在屏幕）中间偏上
    private static func summonPoint(_ focus: TextFocus?) -> CGPoint {
        if let f = focus?.frame, f.width > 2, f.height > 2 {
            return CGPoint(x: f.midX, y: f.height <= 200 ? f.maxY : f.minY + f.height * 0.55)
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid(),
           let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for d in list where (d[kCGWindowLayer as String] as? Int) == 0 && (d[kCGWindowOwnerPID as String] as? pid_t) == pid {
                guard let bd = d[kCGWindowBounds as String] as? [String: CGFloat], let w = bd["Width"], let h = bd["Height"],
                      w >= 120, h >= 80 else { continue }
                return CGPoint(x: (bd["X"] ?? 0) + w / 2, y: (bd["Y"] ?? 0) + h * 0.3)
            }
        }
        let mouse = ScreenGeometry.toCG(NSEvent.mouseLocation)
        guard let s = ScreenGeometry.screen(containing: mouse) ?? NSScreen.main else { return mouse }
        let vis = ScreenGeometry.visibleFrameCG(s)
        return CGPoint(x: vis.midX, y: vis.minY + vis.height * 0.3)
    }

    /// 字条里点了话筒：已经打的字留着，说的接在后面、直接显示在字条里；说完回到打字（不直接发出）
    private func startComposerVoice(typed: String) -> Bool {
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess(), prepareAIGesture(), let agent = currentAIService(),
              agent == AIAgentSelector.effective else { return false }
        // 上一句还在处理（处理中的胶囊还在）：先不说，不然会把它顶掉
        guard state != .executing else { return false }
        if !isIdle { invalidateSession() }
        hud.dismiss(animated: false)
        aiSceneToken &+= 1
        aiGesture = AIGesture(token: aiSceneToken, agent: agent, revision: aiServiceRevision, typing: true, stage: .active)
        aiScene = nil
        aiScenePending = false
        aiPrefix = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        aiVoiceToTyping = true
        beginDictation(target: nil, holdMode: false, at: composer.anchor, ai: true, resume: true)
        // 没开始（没给麦克风权限、输入法没有点按开始的快捷键…）
        guard state == .listening else {
            Log.info("字条：没能开始说话")
            if aiGesture != nil { clearAIGesture() }
            aiMode = false
            return false
        }
        composerVoice = true
        composer.setListening(true)
        Log.info("字条：改用说话\(aiPrefix.isEmpty ? "" : "（已打 \(aiPrefix.count) 字）")")
        return true
    }

    /// 字条里在听时又点了话筒：说完了
    private func stopComposerVoice() {
        guard composerVoice else { composer.endVoice(text: nil); return }
        if external != nil { endExternalDictation() } else if state == .listening { finishListening() }
    }

    /// 语音会话到此为止、话交给字条：不取消还在收尾的识别（最终结果稍后换进字条），其余和 invalidateSession 一样
    private func leaveSessionForComposer() {
        sessionID += 1
        clearAIGesture()
        composerVoice = false
        watchdog?.invalidate()
        watchdog = nil
        detachFollowUp()
        restoreAfterRouting?()
        if mode == .dictation { MicBubble.shared.setListening(false) }
        state = .idle
        mode = .command
        aiMode = false
        dictationTarget = nil
        transcript = ""
        externalClickPoint = nil
        canvasClickPoint = nil
    }

    /// 这一段说完不发出，话交给字条：在字条里点话筒说的 → 回到字条接着写；说话时点了胶囊 → 在胶囊的位置开一张字条
    private func showAITyping(text: String) {
        if composerVoice {
            leaveSessionForComposer()
            composer.endVoice(text: text)
            return
        }
        guard let agent = aiGesture?.agent else { cancelSession(); return }
        let target = dictationTarget, anchor = aiAnchor
        let source: ComposerSceneSource = aiScenePending ? .probe(anchor) : .ready(aiScene)
        let capsule = hud.capsuleFrame
        leaveSessionForComposer()
        TouchLayer.shared.resetTouchState()
        hud.dismiss(animated: false)
        openComposer(target: target, at: anchor, agent: agent, text: text, capsule: capsule, scene: source, ripple: false)
    }

    /// AI 说话时点了胶囊：说过的话放进字条接着打，这一段不发出
    private func switchAIToTyping() {
        guard aiMode, state == .listening, !composerVoice else { return }
        Log.info("AI #\(sessionID)：改用打字")
        aiVoiceToTyping = true
        if external != nil { endExternalDictation(); return }   // 等输入法把字上屏，再交给字条
        // 内置识别：字条马上出来，先放此刻的识别结果；最终结果回来时字条里的字还没动过，就换成最终结果
        let partial = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        showAITyping(text: partial)
        speech.finish(timeout: 1.5) { [weak self] text in
            let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let self, !final.isEmpty else { return }
            self.composer.replaceText(final, ifStill: partial)
        }
    }

    /// 已有的话 + 新说的
    private func aiJoin(_ t: String) -> String { aiMode ? Self.join(aiPrefix, t) : t }

    /// 中文直接接上；前面以英文字母 / 标点结尾、后面以英文字母 / 数字开头时，中间加空格
    private static func join(_ a: String, _ b: String) -> String {
        let b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = a.last else { return b }
        guard let first = b.first else { return a }
        let space = last.isASCII && !last.isWhitespace && first.isASCII && (first.isLetter || first.isNumber)
        return space ? a + " " + b : a + b
    }

    /// 发出前点哪里把光标放回去：长按处（落在输入框外围留白时改点框里最近的位置）；
    /// 焦点输入框里有选中的文字时不点，点下去选区就没了
    private func returnClickPoint(_ target: TextFocus?, at point: CGPoint?) -> CGPoint? {
        guard let t = target, let p = point else { return nil }
        let selected = t.isSameElement(as: FocusTracker.shared.current) ? t.selection?.length ?? 0 : 0
        return selected > 0 ? nil : Self.clickPoint(p, in: t.frame)
    }

    // MARK: 交给输入法的语音输入

    private func beginExternalDictation(target: TextFocus?, holdMode: Bool, at point: CGPoint?, anchor: CGPoint, resume: Bool) {
        let provider = ExternalVoice.current
        guard let trig = provider.trigger(forHold: holdMode) else { return }
        speech.cancelWarm()   // 这次交给输入法听写：提前开的麦克风用不上
        state = .listening
        mode = .dictation
        dictationTarget = target
        self.holdMode = holdMode
        triggerTime = ProcessInfo.processInfo.systemUptime
        FocusTracker.shared.clearTypingSuppression()
        if let t = target { MicBubble.shared.show(for: t); MicBubble.shared.setListening(true) }

        // 这时不点击、不激活目标应用：那会把键盘焦点从暂存框抢走（输入法上屏落空）；
        // 指针长按时按键还没松开，合成点击还会让系统丢掉真正的抬起。说完后再点回长按处，插入时会把目标调到前台并聚焦。
        // 焦点输入框里有选中的文字时不点：点下去选区就没了，留着给「删除」「改成…」或直接替换
        let selected = target.flatMap { t in t.isSameElement(as: FocusTracker.shared.current) ? t.selection?.length : nil } ?? 0
        externalClickPoint = target.flatMap { t in selected > 0 ? nil : point.map { Self.clickPoint($0, in: t.frame) } }
        if selected > 0 { Log.info("语音输入 #\(sessionID)：输入框里选中了 \(selected) 个字，说的内容会替换它（说「删除」删掉）") }
        var previous: String?
        if let want = provider.inputSourceID, let cur = ExternalVoice.currentInputSourceID(), cur != want {
            previous = cur
            let ok = ExternalVoice.selectInputSource(want)
            Log.info("语音输入：切换输入法 \(cur) → \(want) \(ok ? "✓" : "✗")")
        }
        let sid = sessionID
        let shortcut = ExternalVoice.Shortcut(trig)
        external = (shortcut, provider)
        stagingOwner = sid
        if originalInputSource == nil { originalInputSource = previous }
        // 输入法把识别结果上屏到我们的暂存输入框，拿到文字后再判断要做什么
        StagingInput.shared.onChange = { [weak self] t in
            guard let self, sid == self.sessionID, sid == self.stagingOwner else { return }
            self.hud.update(transcript: self.aiJoin(t))
            if self.composerVoice { self.composer.showVoice(self.aiJoin(t)) }
        }
        StagingInput.shared.begin(near: target?.frame ?? CGRect(origin: anchor, size: .zero))

        let hint: String
        switch trig.kind {
        case .hold: hint = holdMode ? "按住说话" : "说完再点一下麦克风"
        case .tap, .doubleTap: hint = holdMode ? "说完松开手指" : "说完再点一下麦克风"
        }
        if !resume {
            let who = hudApp(target: target, at: point, ai: aiMode)
            hud.beginListening(at: anchor, context: .desktop, title: who.title, icon: who.icon, hint: hint, ai: aiMode,
                               typingSwitch: aiMode ? aiTypingSwitch : nil)
            if aiMode { glowForAI(at: point, target: target) }
        }
        // 等暂存框的焦点（和刚切的输入法）生效后再按语音键
        let recognized = holdRecognizedAt
        holdRecognizedAt = 0
        let wait = ExternalVoice.keyDelay(pointer: point != nil, switchedInputSource: previous != nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            // 这期间已经取消或结束了（立刻滑开、又开了新的一次）：不再按语音键，按下去就没人松开了
            guard let self, sid == self.sessionID, self.external != nil else { return }
            let before = Self.onScreenWindowIDs()
            self.voiceBar = (sid, Set(before.keys), [])
            StagingInput.shared.focus()
            guard sid == self.sessionID, self.external != nil,
                  !self.aiMode || self.checkAIMicrophone(starting: true) else { return }
            shortcut.start()
            MicLevelMonitor.shared.start()
            let since = ProcessInfo.processInfo.systemUptime - recognized
            Log.info("语音输入 #\(sid) 交给「\(provider.name)」（\(trig.display)，\(trig.kindTitle)）"
                     + (recognized > 0 && since < 5 ? "，长按成立后 \(Int(since * 1000))ms 按键" : ""))
            self.timeVoiceBar(sid: sid, before: Set(before.keys), pressedAt: ProcessInfo.processInfo.systemUptime)
            // 诊断：输入法有没有响应快捷键（弹出语音条），键盘焦点在不在暂存输入框
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, sid == self.sessionID, self.voiceBar?.sid == sid else { return }
                let fresh = Self.onScreenWindowIDs().filter { before[$0.key] == nil }.values
                let owners = Set(fresh.map(\.name)).sorted()
                let barPIDs = Self.voiceBarPIDs(Array(fresh))
                self.voiceBar?.pids = barPIDs
                Log.info("语音输入 #\(sid) 诊断：\(owners.isEmpty ? "按键后没有新窗口出现（输入法可能没收到快捷键）" : "按键后新出现窗口：\(owners.joined(separator: "、"))")"
                         + "；暂存框\(StagingInput.shared.isKey ? "是" : "不是") key，前台应用=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")，输入法=\(ExternalVoice.currentInputSourceID() ?? "-")"
                         + Self.eventTapSummary(barPIDs))
                self.watchVoiceBar(pids: barPIDs, before: Set(before.keys), sid: sid)
            }
        }
        // 兜底：输入法一直不收尾就自动结束。按住说话松手才结束，给足时间
        let limit: TimeInterval = holdMode ? 180 : 90
        let w = DispatchWorkItem { [weak self] in
            guard let self, sid == self.sessionID, self.external != nil else { return }
            Log.info("语音输入 #\(sid)：\(Int(limit))s 未结束，自动结束")
            self.endExternalDictation()
        }
        externalTimeout?.cancel()
        externalTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: w)
    }

    /// 说完后点哪里放光标：长按处；长按在输入框外围的留白里时，改点输入框里离它最近的位置（点留白不一定能聚焦输入框）
    private static func clickPoint(_ p: CGPoint, in frame: CGRect) -> CGPoint {
        let r = frame.insetBy(dx: min(4, frame.width / 2), dy: min(3, frame.height / 2))
        return CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    /// 胶囊里那行「应用图标 应用名 · 按住说话」的应用：输入框所在的应用；
    /// AI 没对着输入框时取手指下的窗口，桌面上就是「桌面」；在回答卡片上语音追问 / 重说是「追问」/「重说这句」
    private func hudApp(target: TextFocus?, at point: CGPoint?, ai: Bool) -> (title: String, icon: NSImage?) {
        if !ai, target == nil, let card = followUpCard { return (card.isEditing ? "重说这句" : "追问", NSApp.applicationIconImage) }
        let pid = target?.pid ?? (ai ? point.flatMap { Self.appWindow(at: $0)?.pid } : nil)
        if let app = pid.flatMap({ NSRunningApplication(processIdentifier: $0) }) {
            return (app.localizedName ?? "输入框", app.icon)
        }
        if ai, point != nil { return ("桌面", NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")) }
        let front = NSWorkspace.shared.frontmostApplication
        return (front?.localizedName ?? "输入框", front?.icon)
    }

    /// 屏幕上其它应用的窗口：窗口号 → 所属应用名
    /// AI 提问时的彩虹光环：手指下的应用窗口四周亮起；桌面上（没有窗口）沿整个屏幕边缘亮起
    private func glowForAI(at point: CGPoint?, target: TextFocus?) {
        let p = point ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? ScreenGeometry.toCG(NSEvent.mouseLocation)
        if let f = Self.appWindow(at: p)?.frame { hud.highlight(windowFrame: f) } else { hud.glowScreen(at: p) }
    }

    /// 某点下最上层的普通应用窗口（CG 坐标；不含本应用和桌面）
    private static func appWindow(at p: CGPoint) -> (frame: CGRect, pid: pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = getpid()
        let wins: [(frame: CGRect, pid: pid_t)] = list.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0, let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { return nil }
            return (CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0), pid)
        }
        let screen = ScreenGeometry.screen(containing: p).map { ScreenGeometry.toCG($0.frame) }
        for w in wins where w.frame.contains(p) {
            // 全屏窗口的标题栏（系统另开的那条窗口）：算作底下的全屏窗口
            if let s = screen, let full = wins.first(where: {
                $0.pid == w.pid && $0.frame != w.frame && HeaderWindowInfo.isFullScreenWindow($0.frame, on: s)
                    && HeaderWindowInfo.isFullScreenTitleBar(w.frame, of: $0.frame, on: s)
            }) { return full }
            if w.frame.width >= 120, w.frame.height >= 80 { return w }
        }
        return nil
    }

    private static func onScreenWindowIDs() -> [CGWindowID: (name: String, pid: pid_t)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        let me = getpid()
        var out: [CGWindowID: (name: String, pid: pid_t)] = [:]
        for d in list {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me else { continue }
            out[id] = (d[kCGWindowOwnerName as String] as? String ?? "?", pid)
        }
        return out
    }

    /// 其他进程里启用着、能拦截鼠标点击的主动事件 tap 所属的应用（例如输入法语音条开着时）
    static func foreignMouseTapOwners() -> [String] {
        var n: UInt32 = 0
        CGGetEventTapList(0, nil, &n)
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        CGGetEventTapList(n, &taps, &n)
        let me = getpid()
        let names = taps.prefix(Int(n)).filter { $0.enabled && $0.options == .defaultTap && $0.eventsOfInterest & 0x1E != 0 && $0.tappingProcess != me }
            .map { NSRunningApplication(processIdentifier: $0.tappingProcess)?.localizedName ?? "进程 \($0.tappingProcess)" }
        return Set(names).sorted()
    }

    /// 诊断：语音条所属进程装了哪些事件 tap（主动 tap 会吞掉点击 / 抬起）
    private static func eventTapSummary(_ pids: Set<pid_t>) -> String {
        guard !pids.isEmpty else { return "" }
        var n: UInt32 = 0
        CGGetEventTapList(0, nil, &n)
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        CGGetEventTapList(n, &taps, &n)
        let mine = taps.prefix(Int(n)).filter { pids.contains($0.tappingProcess) && $0.enabled }
        guard !mine.isEmpty else { return "；语音条进程没有事件 tap" }
        let desc = mine.map { t -> String in
            let mouse = t.eventsOfInterest & 0x1E != 0   // 左右键按下 / 抬起
            return "\(t.options == .defaultTap ? "主动" : "监听")\(mouse ? "·含鼠标" : "")"
        }
        return "；语音条进程的事件 tap：\(desc.joined(separator: "、"))"
    }

    /// 输入法的语音条自己关掉了（例如用户点了一下鼠标，输入法把这次点击当成「停止」吞掉）：
    /// 立刻结束，让输入法上屏。否则要再点一次麦克风才拿到文字
    private func watchVoiceBar(pids: Set<pid_t>, before: Set<CGWindowID>, sid: Int, gone: Int = 0) {
        guard !pids.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.sessionID, self.external != nil else { return }
            if Self.voiceBarVisible(pids: pids, before: before) { self.watchVoiceBar(pids: pids, before: before, sid: sid); return }
            guard gone >= 1 else { self.watchVoiceBar(pids: pids, before: before, sid: sid, gone: gone + 1); return }
            Log.info("语音输入 #\(sid)：输入法的语音条已关闭 → 结束")
            self.endExternalDictation()   // 追问卡片的麦克风等拿到文字（deliverFollowUp）再熄：重说靠它判断有没有结果
        }
    }

    /// 记一笔：按下语音键之后多久输入法的语音条才出现（输入法自己那一段有多慢，这边只看得到这个）。最多看 2 秒
    private func timeVoiceBar(sid: Int, before: Set<CGWindowID>, pressedAt: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, sid == self.sessionID, self.external != nil else { return }
            let waited = ProcessInfo.processInfo.systemUptime - pressedAt
            let fresh = Self.onScreenWindowIDs().filter { !before.contains($0.key) }.values
            if !Self.voiceBarPIDs(Array(fresh)).isEmpty {
                Log.info("语音输入 #\(sid)：按键后 \(Int(waited * 1000))ms 输入法的语音条出现")
            } else if waited < 2 {
                self.timeVoiceBar(sid: sid, before: before, pressedAt: pressedAt)
            }
        }
    }

    /// 语音条 = 新出现的、属于第三方应用的窗口（排除 WindowServer、控制中心的麦克风指示等系统窗口）
    private static func voiceBarPIDs(_ fresh: [(name: String, pid: pid_t)]) -> Set<pid_t> {
        Set(fresh.filter { w in
            NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier.map { !$0.hasPrefix("com.apple.") } ?? false
        }.map(\.pid))
    }

    private static func voiceBarVisible(pids: Set<pid_t>, before: Set<CGWindowID>) -> Bool {
        onScreenWindowIDs().contains { !before.contains($0.key) && pids.contains($0.value.pid) }
    }

    /// tail：语音键晚这么久再松 / 再按（松手结束时用：最后一个字往往还没说完，让输入法多听一小段）
    func endExternalDictation(tail: TimeInterval = 0) {
        guard let ex = external else { return }
        let sid = stagingOwner  // 取消或被新会话接替时，sessionID 已经作废
        external = nil
        externalTimeout?.cancel()
        externalTimeout = nil
        MicLevelMonitor.shared.stop()
        let started = ex.shortcut.stop(after: tail) {
            StagingInput.shared.focus()   // 启动过的输入法仍须把文字上屏到暂存框，取消时取回后丢弃
        }
        if sid == sessionID {
            state = .finishing
            TouchLayer.shared.resetTouchState()
            if aiMode, aiVoiceToTyping { hud.setHint("正在转成文字…") } else { hud.showProcessing() }
        }
        let restore = { [weak self] in
            guard let self, self.stagingOwner == sid else { return }
            self.stagingOwner = 0
            self.restoreAfterRouting = nil
            let prev = self.originalInputSource
            self.originalInputSource = nil
            if let prev { ExternalVoice.selectInputSource(prev) }
        }
        // 松手后输入法还要整理一下（豆包把识别结果整理成通顺的句子、改掉错字）：语音条还开着就接着等，拿整理完的文字。
        // 按键后不到 0.8 秒就松手时还不知道语音条是谁的：现在找
        var barOpen: (() -> Bool)?
        if started, let bar = voiceBar, bar.sid == sid {
            let pids = bar.pids.isEmpty ? Self.voiceBarPIDs(Self.onScreenWindowIDs().filter { !bar.before.contains($0.key) }.map(\.value)) : bar.pids
            if !pids.isEmpty { barOpen = { Self.voiceBarVisible(pids: pids, before: bar.before) } }
        }
        voiceBar = nil
        let settled: (String) -> Void = { [weak self] text in
            // 新的一段接手后，旧的回调既不能收起暂存框，也不能改输入法。
            guard let self, self.stagingOwner == sid else { return }
            StagingInput.shared.end()
            StagingInput.shared.onChange = nil
            guard sid == self.sessionID else { restore(); return }
            if self.followUpCard != nil, self.deliverFollowUp(text) { restore(); return }
            guard !self.aiMode || self.validAIGesture() else { restore(); return }
            let target = self.dictationTarget
            let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.aiMode, self.aiVoiceToTyping {
                restore()   // 打字用平时的输入法
                self.showAITyping(text: self.aiJoin(said))
                return
            }
            let t = self.aiMode ? self.aiJoin(said) : said
            guard !t.isEmpty, self.aiMode || target != nil else {
                // 没说话就松手：安静地收起，不报错
                MicBubble.shared.setListening(false)
                self.hud.dismiss(animated: true)
                if self.aiMode { self.clearAIGesture() }
                self.state = .idle; self.mode = .command; self.aiMode = false
                Log.info("语音输入 #\(sid)：没有内容，已收起")
                restore()
                return
            }
            self.hud.update(transcript: t)
            self.state = .executing
            self.restoreAfterRouting = restore
            let go = {
                guard sid == self.sessionID else { restore(); return }
                if self.aiMode { self.handleAI(t, target: target, sid: sid, then: restore); return }
                guard let target else { restore(); return }
                self.route(t, target: target, sid: sid, then: restore)
            }
            guard target != nil, let p = self.externalClickPoint else { go(); return }
            self.externalClickPoint = nil
            TouchLayer.shared.forwardClick(at: p)   // 光标放回长按处
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: go)
        }
        guard started else { settled(""); return }
        Log.info("语音输入 #\(sid)：结束（\(ex.provider.name)），等待上屏")
        // Wispr Flow 的 Flow Bar 一直开着，不是新窗口，认不出它在忙：靠 firstTextTimeout 多等一会儿
        StagingInput.shared.waitForSettledText(firstTextTimeout: ex.provider.firstTextTimeout + tail, busy: barOpen, completion: settled)
    }

    private func finishDictation(sid: Int, text: String) {
        guard sid == sessionID else { return }
        if followUpCard != nil, deliverFollowUp(text) { MicBubble.shared.setListening(false); return }
        guard !aiMode || validAIGesture() else { return }
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if aiMode, aiVoiceToTyping { showAITyping(text: aiJoin(said)); return }
        let t = aiMode ? aiJoin(said) : said
        guard !t.isEmpty, aiMode || dictationTarget != nil else {
            MicBubble.shared.setListening(false)
            hud.dismiss(animated: true)   // 没说话：直接收起
            if aiMode { clearAIGesture() }
            state = .idle; mode = .command; aiMode = false
            return
        }
        hud.update(transcript: t)
        state = .executing
        if aiMode { handleAI(t, target: dictationTarget, sid: sid); return }
        guard let p = canvasClickPoint else { route(t, target: dictationTarget!, sid: sid); return }
        canvasClickPoint = nil
        TouchLayer.shared.forwardClick(at: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.sessionID, let target = self.dictationTarget else { return }
            self.route(t, target: target, sid: sid)
        }
    }

    /// AI：不在输入框 → 直接交给完整能力的 Agent；在输入框 → 先用快速模型判断「改写」还是「提问」（顺便判断接着哪个对话问）。
    /// 提问时按「接着问还是新开」（AgentRouter）决定进哪个对话：不在输入框里用本地规则；在输入框里用快速判断回的 route，没回 / 失败用本地规则
    private func handleAI(_ text: String, target: TextFocus?, sid: Int, then: (() -> Void)? = nil, waited: Int = 0) {
        guard sid == sessionID, validAIGesture(), let agent = aiGesture?.agent else { then?(); return }
        state = .executing
        aiPrefix = ""
        aiVoiceToTyping = false
        hud.update(transcript: text)
        // 场景还没取完（话很短、应用又卡）：最多再等 1 秒
        if aiScenePending, waited < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.handleAI(text, target: target, sid: sid, then: then, waited: waited + 1)
            }
            return
        }
        let anchor = aiAnchor
        let scene = aiScene
        let carry = aiCarry, forceRewrite = aiForceRewrite, fromComposer = aiFromComposer
        // 字条发出的那句没办成：话留着，下次打开字条按 ↑ 拿回来
        let lost = { [weak self] in if fromComposer { self?.composer.keep(text: text) } }
        aiProbe?.cancel()
        aiProbe = nil
        aiScene = nil
        aiScenePending = false
        aiCarry = AskCarry()
        aiForceRewrite = false
        aiFromComposer = false
        let finish = { [weak self] in
            guard let self, sid == self.sessionID else { then?(); return }
            MicBubble.shared.setListening(false)
            self.clearAIGesture()
            self.state = .idle; self.mode = .command; self.aiMode = false
            then?()
        }
        guard let target else {
            let d = routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ Agent（\(agent.displayName)）· \(d.summary)")
            hud.dismiss(animated: true)
            finish()
            ask(d, AgentAsk(question: d.utterance, context: nil, scene: scene, anchor: anchor, agent: agent, spoken: text, carry: carry))
            return
        }
        let source = VoiceRouter.shared.sourceTextForAI(target)
        let applyRewrite = { [weak self] (out: String) in
            guard let self else { return }
            finish()
            Log.info("AI #\(sid)：改写 → \(out.count) 字")
            VoiceRouter.shared.applyAIRewrite(out, source: source, target: target) { r in
                guard sid == self.sessionID else { return }
                self.recordVoice(.ai, text, target: target, app: scene?.app, bundleID: scene?.bundleID, result: r.success ? "已改写" : r.message, ok: r.success)
                if !r.success { lost() }
                self.hud.showResult(r.success ? .ok("已改写 · 说「撤销」可恢复") : r)
            }
        }
        // 字条上自己选了「改写」、输入框里有字：不判断，直接改（输入框是空的就照常判断，由模型来写）
        if forceRewrite, let src = source, !src.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hud.showProcessing()
            Log.info("AI #\(sid)：「\(text)」→ 选的是改写，不判断（输入框原文 \(src.text.count) 字）")
            ACPRewriter.shared.rewrite(text: src.text, instruction: text, agent: agent, timeout: 45) { [weak self] r in
                guard let self else { return }
                guard sid == self.sessionID, self.validAIGesture() else { then?(); return }
                switch r {
                case .success(let out): applyRewrite(out)
                case .failure(let e):
                    finish()
                    lost()
                    Log.info("AI #\(sid)：改写没成（\(e.localizedDescription)）")
                    self.hud.showResult(.fail("没改成，再试一次"))
                }
            }
            return
        }
        // 一看就是在问（问句、没有改写类的说法）：不等快速模型（它要读整段输入框，长的要好几秒），本地判断去向，直接交给 Agent
        if !forceRewrite, AgentRouter.localIntent(text) == .question {
            finish()
            let d = routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ 一看就是在问，不等快速判断 · \(d.summary)")
            hud.dismiss(animated: true)
            ask(d, AgentAsk(question: d.utterance, context: source?.text, scene: scene, anchor: anchor, agent: agent, origin: target,
                            spoken: text, carry: carry))
            return
        }
        hud.showProcessing()
        // 规则定不了去向时，同一次调用顺便判断接着哪个对话（候选给编号、主题、最后一问、应用和窗口）；
        // 是提问就不等回答正文（反正交给完整的 Agent），mode 和 route 一到就收。输入框很长时只给开头和结尾，判断出要改写再带全文问一次
        let judge = AgentRouter.candidatesToJudge(utterance: text, candidates: routeCandidates(), main: mainKey)
        let excerpt = source.flatMap { AgentRouter.classifyExcerpt($0.text) }
        guard sid == sessionID, validAIGesture() else { then?(); return }
        Log.info("AI #\(sid)：「\(text)」→ 判断改写/提问（输入框原文 \(source?.text.count ?? 0) 字\(excerpt == nil ? "" : "，只给节选")\(judge.isEmpty ? "" : "；顺便判断接着哪个对话，\(judge.count) 个候选")）")
        ACPRewriter.shared.respondRouted(utterance: text, fieldText: excerpt ?? source?.text ?? "", scene: scene?.brief, candidates: judge,
                                         agent: agent, timeout: 30, finishEarly: true, modeOnly: excerpt != nil) { [weak self] result in
            guard let self else { return }
            guard sid == self.sessionID, self.validAIGesture() else { then?(); return }
            var hint: RouteHint?
            switch result {
            case .success(let r):
                if case .rewrite(let out) = r.reply {
                    guard excerpt != nil, out.isEmpty else { applyRewrite(out); return }
                    // 节选判断出要改写：带全文再问一次（这次要它写出改好的全文）
                    Log.info("AI #\(sid)：节选判断是改写 → 带全文改写")
                    guard sid == self.sessionID, self.validAIGesture() else { then?(); return }
                    ACPRewriter.shared.respond(utterance: text, fieldText: source?.text ?? "", scene: scene?.brief, agent: agent, timeout: 45) { r2 in
                        guard sid == self.sessionID, self.validAIGesture() else { then?(); return }
                        switch r2 {
                        case .success(.rewrite(let full)): applyRewrite(full)
                        case .success(.answer), .failure:
                            finish()
                            lost()
                            self.hud.showResult(.fail("没改成，再说一次试试"))
                        }
                    }
                    return
                }
                finish()
                hint = r.route
                if !judge.isEmpty && hint == nil { Log.info("AI #\(sid)：快速判断没回能用的 route → 本地判断接着问还是新开") }
            case .failure(let e):
                finish()
                Log.info("AI #\(sid)：快速判断没成（\(e.localizedDescription)）→ 当提问，本地判断接着问还是新开")
            }
            // 提问：交给完整能力的 Agent（能联网、读文件、多步执行），输入框内容作为上下文
            let d = self.routeDecision(text, scene: scene, hint: hint)
            Log.info("AI #\(sid)：接着问还是新开 → \(d.summary)")
            self.hud.dismiss(animated: true)
            // 长按落在输入框上：记下它（草稿卡上「插入到 <App>」插回这里）
            self.ask(d, AgentAsk(question: d.utterance, context: source?.text, scene: scene, anchor: anchor, agent: agent, origin: target,
                                 spoken: text, carry: carry))
        }
    }

    // MARK: Agent 对话卡片

    private var agentCards: [ObjectIdentifier: AgentThread] = [:]
    private let openingRecords = ConversationOpenRequests()
    /// 关掉不久的对话（还在任务面板「最近」里）：5 分钟内的长按也能接着它问，在手边重新打开（新的在前）
    private var closedThreads: [ClosedThread] = []
    /// 正在为这张卡片做语音追问
    private var followUpCard: AgentCard?
    /// 按住麦克风滑开时，HUD 原来的提示（滑回来恢复）
    private var heldHint: String?

    /// carry：字条上另外指的几处（接在【当前场景】后面，格式一样）和贴的附件（给路径）
    private static func agentPrompt(_ q: String, context: String?, scene: AppContext?, carry: AskCarry = AskCarry()) -> String {
        var parts: [String] = []
        if let s = scene { parts.append("【当前场景】\n\(s.full)") }
        if let more = ComposerPrompt.extraScenes(carry.extras.map(\.full)) { parts.append(more) }
        if let c = context?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { parts.append("【用户正在编辑的输入框内容】\n\(c)") }
        if let files = ComposerPrompt.attachments(carry.files) { parts.append(files) }
        guard !parts.isEmpty else { return q }
        return parts.joined(separator: "\n\n") + "\n\n【用户说的话】\n\(q)"
    }

    /// 这一问直接附上的图：手指下的截图（第一处和另外指的几处）+ 贴进来 / 截下来的图片（会话收图片、文件还在时）
    private static func askImages(scene: AppContext?, carry: AskCarry, _ session: AgentSession) -> [String] {
        guard session.acceptsImages else { return [] }
        let shots = ([scene] + carry.extras).compactMap { $0?.image?.path }
        let pasted = carry.files.filter { ["png", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) }
        return (shots + pasted).filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// 卡片的过程里列出随这一问附上的东西（展开能看到 Agent 收到的是哪几张图、哪几个文件）
    private static func showCarried(on card: AgentCard, scene: AppContext?, carry: AskCarry, session: AgentSession, suffix: String = "") {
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
            let pics = session.acceptsImages ? carry.files.filter { ["png", "jpg", "jpeg"].contains(($0 as NSString).pathExtension.lowercased()) } : []
            card.upsertTool(id: "carried-files" + suffix, title: "附上 \(carry.files.count) 个附件", kind: .read, status: "completed",
                            detail: carry.files.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n"), images: pics.map { .file($0) })
        }
    }

    // MARK: 插入到发起时的输入框（阶段 5b，审阅页 #insert；先后和兜底的规矩在 AgentInsertFlow，这里接到 VoiceTyping）

    private static func insertTarget(_ f: TextFocus) -> AgentInsertTarget { AgentInsertTarget(app: f.appName, frame: f.frame) }

    /// 插入 / 撤销在这条队列上做（AX 调用会阻塞；TextInserter 自己也有锁，和语音输入不会同时插）
    private static let insertQueue = DispatchQueue(label: "tapkite.agent-insert", qos: .userInitiated)

    private static let insertFlow = AgentInsertFlow<TextFocus>(
        // 还在、还能编辑（窗口关了、页面跳了、变成只读 → 不在了）
        alive: { TextInputProbe.textFocus(of: $0.element) != nil },
        focused: { TextInputProbe.focusedText(pid: $0.pid) },
        // 只读原生输入框的全文（网页输入框写回会弄乱编辑器状态、终端写不回去：都只能 ⌘Z）；太长的不读
        read: { f in
            guard !f.isWebContent, !f.isCanvas, !f.isWebTerminal,
                  !(f.bundleID.map(TextInputProbe.terminalBundleIDs.contains) ?? false) else { return nil }
            guard let v = f.element.string(kAXValueAttribute), v.utf16.count <= 200_000 else { return nil }
            return v
        },
        insert: { text, f in TextInserter.insert(text, into: f) },
        write: { v, f in
            guard !f.isWebContent else { return false }
            var settable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(f.element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
                  f.element.set(kAXValueAttribute, v as CFString) else { return false }
            return f.element.string(kAXValueAttribute) == v
        },
        undoKey: { f in
            guard let app = NSRunningApplication(processIdentifier: f.pid), !app.isTerminated else { return false }
            if !app.isActive {
                app.activate(options: [])
                let deadline = Date().addingTimeInterval(0.6)
                while !app.isActive && Date() < deadline { usleep(30_000) }
                usleep(80_000)
            }
            // 没切过去就不按：⌘Z 会落到别的应用上
            guard app.isActive else { return false }
            return SystemActions.sendChordResult(keyCode: 6, flags: .maskCommand) == .sent     // ⌘Z
        },
        appName: { $0.appName })

    /// 卡片上点了「插入到 <App>」：按 AgentInsertFlow 插回去（后台），插进去了原输入框亮一下边框（AX 给不了插进去那段字的位置，高亮整个框）
    private static func insertFromCard(_ text: String, origin: TextFocus?, done: @escaping (AgentInsertOutcome) -> Void) {
        let flow = insertFlow
        insertQueue.async {
            let r = flow.run(text, origin: origin)
            var ring: CGRect?
            if case .inserted(let f, _, _, _) = r { ring = (TextInputProbe.textFocus(of: f.element) ?? f).frame }
            DispatchQueue.main.async {
                switch r {
                case .inserted(let f, let app, let elsewhere, let before):
                    Log.info("插入到 \(app)：\(elsewhere ? "原来的输入框不在了 → 插到它现在聚焦的输入框" : "插回发起时的输入框")（\(f.summary)，插入前的全文\(before == nil ? "读不到，撤销用 ⌘Z" : "记下了")）")
                    if let ring, ring.width > 2, ring.height > 2 { AgentWindowPing.flash(ring) }
                    let inserted = TextInserter.prepare(text)
                    done(.inserted(app: app, elsewhere: elsewhere, undo: { finish in
                        insertQueue.async {
                            let ok = flow.undo(inserted, field: f, before: before)
                            DispatchQueue.main.async {
                                Log.info("撤销插入（\(app)）：\(ok ? "✓" : "✗")")
                                finish(ok)
                            }
                        }
                    }))
                case .notFound:
                    Log.info("插入：\(origin == nil ? "发起时不在输入框上" : "原来的输入框不在了，那个应用也没有聚焦的输入框") → 复制")
                    done(.copied(nil))
                case .failed(let why):
                    Log.info("插入没成（\(why)）→ 复制")
                    done(.copied(why.hasSuffix("modifiers-held") ? "松开按着的键再试" : "没能插进去"))
                }
            }
        }
    }

    /// Agent 的启动目录 ~/tapkite：生成的文件放 ~/tapkite/work，记忆在 ~/tapkite/memory（见 AgentMemory）；需要时它也会到别的目录工作
    private static let agentWorkDir: URL = {
        AgentMemory.ensureLayout()
        return AgentMemory.root
    }()

    /// 不经语音、在屏幕下方开一个 Agent 对话（设置页的「升进已确认」等）
    func askAgent(_ q: String) { debugAsk(q) }

    /// 为任务单独协商能力。只有通过检查的会话才能接收草稿、开卡和写入对话记录。
    func prepareTaskSession(agent: RewriteAgent, keep: Bool, completion: @escaping WorkspaceTaskConnection.Reply) {
        let selection = Settings.shared.rewriteAgent
        func ready() -> Bool {
            agent.unattendedMode != nil && WorkspaceTaskConnection.local.available()
                && Settings.shared.rewriteAgent == selection && Settings.shared.keepHistory == keep
                && AIAgentSelector.ready(agent, AIAgentSelector.detect(force: true)) && AIAgentSelector.effective == agent
        }
        guard ready() else { completion(.failure(ACPRewriteError.cancelled)); return }
        ACPRewriter.shared.startAgentSession(agent: agent, cwd: Self.agentWorkDir, keep: keep) { [weak self] result in
            let session: AgentSession
            do { session = try result.get() }
            catch { completion(.failure(error)); return }
            let listed: (String) -> Bool = { TapKiteMCPServer.shared.hasListedTool(TaskTools.createName, key: $0) }
            session.requireListedTool(seen: listed) { [weak self] loaded in
                let connection = WorkspaceTaskConnection.Session(agent: session.agent, hasTaskTool: loaded, submit: { [weak self] text in
                    guard let self, ready(), session.agent == agent, !session.needsReopen,
                          let key = session.mcpKey, listed(key),
                          let screen = NSScreen.main ?? NSScreen.screens.first else { return false }
                    let f = ScreenGeometry.toCG(screen.visibleFrame)
                    self.runAgent(question: "请提出以下自动任务，等我在任务卡上确认。\n" + text, context: nil, scene: nil,
                                  anchor: CGPoint(x: f.midX, y: f.minY + 120), agent: agent, preparedTask: session)
                    return true
                }, discard: { Self.discardUnusedSession(session, kept: keep) })
                completion(.success(connection))
            }
        }
    }

    private static func discardUnusedSession(_ session: AgentSession, kept: Bool) {
        session.close()
        if kept { ACPRewriter.shared.forgetSession(agent: session.agent, sessionId: session.id) }
    }

    /// 调试：直接向 Agent 提问（不经语音）
    func debugAsk(_ q: String) {
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        runAgent(question: q, context: nil, scene: nil, anchor: CGPoint(x: f.midX, y: f.minY + 120), agent: AIAgentSelector.effective)
    }

    /// 调试：在某点亮起 AI 手势的光环和胶囊（不录音、不按语音键），secs 秒后收起；同时记下手指下的输入框与场景判断
    func debugAIGlow(at p: CGPoint, secs: Double) {
        let w = Self.appWindow(at: p)
        Log.info("DEBUG AI 光环 (\(Int(p.x)),\(Int(p.y))) → \(w.map { "窗口 \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "无窗口 → 整屏")")
        hud.beginListening(at: p, context: .desktop, title: "调试", icon: nil, hint: "光环测试", ai: true)
        glowForAI(at: p, target: nil)
        TextInputProbe.queue.async {
            let focus = TextInputProbe.textFocus(at: p)
            let scene = TextInputProbe.appContext(at: p, target: focus)
            Log.info("DEBUG AI 光环 (\(Int(p.x)),\(Int(p.y)))：输入框 \(focus?.summary ?? "无") · 场景 \(scene?.summary ?? "无")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self] in self?.hud.dismiss(animated: true) }
    }

    /// 对话记录里记的场景：第一处 + 另外指的几处
    private static func sceneRecord(_ scene: AppContext?, _ carry: AskCarry) -> String? {
        let parts = [scene?.full, ComposerPrompt.extraScenes(carry.extras.map(\.full))].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// origin：长按落在可编辑的输入框上时是那个输入框（草稿卡上「插入到 <App>」插回去）
    private func runAgent(question: String, context: String?, scene: AppContext?, anchor: CGPoint, agent: RewriteAgent,
                          origin: TextFocus? = nil, preparedTask: AgentSession? = nil, carry: AskCarry = AskCarry()) {
        let originID = origin?.bundleID ?? scene?.bundleID
        let card = AnswerPanel.shared.openAgentCard(question: question, near: anchor, agentName: agent.displayName, appBundleID: originID,
                                                    originWindow: scene?.windowID)
        card.insertTarget = origin.map(Self.insertTarget)
        card.setRunning(true)
        let log = ConversationLog(id: History.shared.startConversation(agent: agent.displayName, app: scene?.app ?? origin?.appName, bundleID: originID,
                                                                       scene: Self.sceneRecord(scene, carry), fieldText: context, question: question))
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
                session.send(Self.agentPrompt(question, context: context, scene: scene, carry: carry),
                             images: Self.askImages(scene: scene, carry: carry, session))
            case .failure(let e):
                log.commit(error: e.localizedDescription)
                card.showError(e.localizedDescription)
                card.setRunning(false)
            }
        }
        if let preparedTask { started(.success(preparedTask)) }
        else { ACPRewriter.shared.startAgentSession(agent: agent, cwd: Self.agentWorkDir, keep: log.id != nil, completion: started) }
    }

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

    /// Agent 自己开的那一轮，问题那行怎么写：「后台的「上传数据集」跑完了」（适配器给的是英文的一句）。
    /// 记录里它是一句「用户的话」，重放时靠这几种说法认出来不算你开口说了话（AICardReplay.notSaidByUser）：改说法要两边一起改
    static func autonomousQuestion(_ why: String) -> String {
        if let m = why.firstMatch(of: #/^Background command "(.+)" (completed|failed|was stopped|stopped|was killed|killed)(?: \(exit code (\d+)\))?/#) {
            let ok = m.2 == "completed" && (m.3.map { $0 == "0" } ?? true)
            return "后台的「\(m.1)」" + (ok ? "跑完了" : m.2 == "completed" || m.2 == "failed" ? "没跑成" + (m.3.map { "（退出码 \($0)）" } ?? "") : "被停掉了")
        }
        return "后台任务有结果了" + (why.isEmpty ? "" : "：" + why)
    }

    /// 重新打开一个被打断的对话时放的那张卡（TapKite 自己写的 tapkite 块，和 Agent 报的卡走同一条路）：「继续」交回 Agent，「不用了」只记一笔
    static func resumeMessage(question: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let card: [String: Any] = [
            "id": "tapkite-resume", "type": "confirm", "title": "上次没做完，接着做？", "icon": "arrow.clockwise",
            "body": q.count > 160 ? String(q.prefix(160)) + "…" : q,
            "actions": [
                ["title": "继续", "do": "agent", "style": "primary", "busy": "接着做…", "done": "接着做了",
                 "say": "用户最后说的那句你还没做完就被打断了（应用中途退出过）。先看已经做到哪一步，做过的不要重做，接着把它做完；做完照常回报这张卡的 status。"],
                ["title": "不用了", "do": "local", "style": "tertiary"],
            ],
        ]
        let json = (try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "上一次做到一半被打断了，这句还没有做完。\n\n```tapkite\n\(json)\n```"
    }

    /// 有没有对话正在跑（后台整理据此不打扰）
    var hasRunningAgent: Bool { agentCards.values.contains { $0.session.isRunning } }

    /// 定时任务的工具（TaskTools）按会话的 mcpKey 找发起的那个对话：确认走它卡片栏的确认卡（和 Agent 的权限请求同一条路），
    /// 场景取最近一次长按（应用、按住处的文字），用户后来才点的结果捎在下一句前面。
    /// 没人看着的会话（定时任务、后台整理自己开的）不在这里，卡片关了的也不算：nil
    func taskToolCaller(mcpKey: String) -> TaskToolCaller? {
        guard let t = agentCards.values.first(where: { $0.session.mcpKey == mcpKey && !$0.card.isClosed }) else { return nil }
        var context: TaskContext?
        if let s = t.scene {
            let pointed = s.fingerOnSelection == false ? s.pointed : (s.selection ?? s.pointed)
            context = TaskContext(app: s.app, bundleID: s.bundleID, excerpt: pointed.map { String($0.prefix(2000)) })
        }
        return TaskToolCaller(
            confirm: { [weak card = t.card] req, reply in
                guard let card, !card.isClosed else { reply(nil); return }
                // 这张卡等的是用户，不跟着这一轮结束而取消（工具等不及会先回 Agent「还在等」，Agent 说完话这一轮就结束了）
                card.askPermission(title: req.title, detail: req.detail, options: req.options, outlivesRound: true, rows: req.rows, completion: reply)
            },
            context: context,
            // 这份对话的记录（没开「保存语音与对话记录」时没有）：任务要发回这份对话时记下它
            conversation: t.log.id,
            // 后端等一次工具调用的上限（Claude Code 对 HTTP 的 MCP 每个请求默认 60 秒、Codex 的工具默认 60 秒）留出余量
            replyWithin: 45,
            notify: { [weak t] note in
                // 下一条发给 Agent 的话前面带的隐藏说明，和「改成新对话」那句走同一个口子
                guard let t else { return }
                t.discardNote = [t.discardNote, note].compactMap { $0 }.joined(separator: "\n\n")
            },
            trialCard: { [weak card = t.card] request, reply in
                guard let card, !card.isClosed else { reply(nil); return nil }
                return card.askPermission(title: request.title, detail: request.detail, options: request.options,
                                          outlivesRound: true, trial: true, completion: reply)
            })
    }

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
    private func wireStarredShelf() {
        let shelf = AnswerPanel.shared.shelf
        shelf.starredRecords = {
            History.shared.starred.map { AgentShelfStarred(id: $0.id, topic: WorkspaceRecord.conversation($0).title,
                                                           bundleID: $0.originBundleID, updated: $0.updated) }
        }
        shelf.onOpenStarred = { [weak self] id in self?.openConversation(id) }
        NotificationCenter.default.addObserver(forName: History.recordChanged, object: History.shared, queue: .main) { [weak self] n in
            guard let id = n.userInfo?[History.recordKey] as? UUID else { return }
            self?.recordChanged(id)
        }
    }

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
    func holdForTaskRound(_ id: UUID) -> TaskThreadHold {
        let shelf = AnswerPanel.shared.shelf
        guard let shell = shelf.convs.first(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else {
            return openingRecords.isPending(id) ? .busy : .free
        }
        guard !openingRecords.isPending(id), !shell.running, followUpCard?.impl !== shell,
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
    private func reopenOnShelf(_ id: UUID, bundleID: String? = nil, as arrival: AgentShelfArrival, archived: Bool = false, main: Bool = false,
                               hidden: Bool = false, draft: RecordDraft? = nil, then: ((AgentThread) -> Void)? = nil) -> AgentCard? {
        guard History.shared.conversation(id) != nil,
              !AnswerPanel.shared.shelf.convs.contains(where: { !$0.isClosing && $0.conversationKey == id.uuidString }) else { return nil }
        return continueConversation(id, reopen: true, bundleID: bundleID, near: nil, then: then,
                                    onShelf: ShelfReopen(archived: archived, main: main, arrival: arrival, hidden: hidden, draft: draft))
    }

    /// 直接收在胶囊架上重开（reopenOnShelf）：归档着 / 主会话 / 接好以后什么样子 / 圆点先藏着等飞过去
    private struct ShelfReopen {
        var archived = false
        var main = false
        var arrival: AgentShelfArrival
        var hidden = false
        var draft: RecordDraft?
    }

    /// near：长按接着问一个关掉不久的对话 → 在长按处附近重新打开（不钉住），会话建好后 then 接着发那一句。
    /// onShelf：直接收在胶囊架上（reopenOnShelf：不钉住、不展开）
    @discardableResult
    private func continueConversation(_ id: UUID, reopen: Bool, bundleID: String?, near: CGPoint?, then: ((AgentThread) -> Void)?,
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
        let queuedService = onShelf?.arrival == .running ? recordService : nil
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
        closedThreads.removeAll { $0.id == id }      // 又开着了：不再是「关掉不久」的候选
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
            if let queuedService, queuedService != self.recordService {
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
                    card.setMessage(Self.resumeMessage(question: q))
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
            ACPRewriter.shared.startAgentSession(agent: backend, cwd: Self.agentWorkDir, keep: true) {
                started($0, backend)
            }
        }
        if let stored {
            ACPRewriter.shared.startAgentSession(agent: stored.agent, cwd: Self.agentWorkDir, resume: stored.sid, keep: true) { [weak self] result in
                if case .failure = result, !card.isClosed, History.shared.sessionVersion(id) == version,
                   History.shared.conversation(id)?.updated == rec.updated, queuedService == nil || queuedService == self?.recordService {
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

    /// scene：首问那次长按的场景（接着问的判断要比应用、窗口）
    @discardableResult
    private func bind(_ card: AgentCard, _ session: AgentSession, log: ConversationLog, scene: AppContext? = nil) -> AgentThread {
        let key = ObjectIdentifier(card)
        let thread = AgentThread(card: card, session: session, log: log, key: log.id?.uuidString ?? "card-" + UUID().uuidString)
        thread.scene = scene
        agentCards[key] = thread
        // 来源账本：这个会话改的记忆记到这份对话记录上（每一轮什么时候开始、停下由会话自己报，见 AgentSession.monitor）
        MemorySources.shared.describe(session: session.id, origin: MemorySourceOrigin(kind: .conversation, conversation: log.id,
                                                                                      backend: session.agent.displayName, session: session.id),
                                      waitForSettle: false)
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
                let q = Self.autonomousQuestion(why)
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
            self.cardCarryTool(tool, card: card)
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
            self.splitOut(thread)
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
        card.onInsert = { [weak thread] text, done in
            Self.insertFromCard(text, origin: thread?.origin, done: done)
        }
        card.onFollowUpVoice = { [weak self, weak card] in
            guard let self, let card else { return }
            // 再点一下麦克风：结束这次追问语音；已经在收尾（等识别结果）就别再开一段，免得刚说的被丢掉
            if self.followUpListening(card) { self.endFollowUpVoice(); return }
            if self.followUpCard === card, self.state == .finishing { return }
            self.beginFollowUpVoice(card, hold: false)
        }
        card.onFollowUpVoiceHold = { [weak self, weak card] down in
            guard let self, let card else { return }
            Log.info("语音追问：\(down ? "按住麦克风" : "松开麦克风")")
            if down {
                // 点按开始的追问还在听：按住也当作结束
                if self.followUpListening(card) { self.endFollowUpVoice(); return }
                self.beginFollowUpVoice(card, hold: true)
            } else if self.followUpListening(card), self.holdMode {
                self.endFollowUpVoice(released: true)   // 松手：结束并发送
            }
        }
        card.onFollowUpVoiceCancel = { [weak self, weak card] in
            guard let card else { return }
            self?.cancelFollowUpVoice(card)
        }
        card.onFollowUpVoiceHoldOutside = { [weak self, weak card] out in
            guard let self, let card, self.followUpCard === card else { return }
            if out {
                self.heldHint = self.hud.hint
                self.hud.setHint("松开手指取消", prominent: true)
            } else if let h = self.heldHint {
                self.hud.setHint(h)
            }
        }
        card.onClose = { [weak self, weak thread] in
            if !log.bindingConflict {
                log.commit()   // 没答完就关掉：留下已有的部分
                History.shared.setCardStates(log.id, card.cardStateRecords())
            }
            session.close()
            self?.agentCards[key] = nil
            self?.cancelFollowUpVoice(card)
            if self?.cardPick?.card === card { self?.endCardPick() }
            guard let self, let thread else { return }
            thread.stopped()     // 「改成新对话」还在等这一轮停下：关掉了就不等了
            // 关掉不久的照样能接着问（在手边重新打开，要有记录才行）
            if let id = log.id {
                self.closedThreads.removeAll { $0.id == id }
                self.closedThreads.insert(ClosedThread(id: id, topic: card.topic, lastQuestion: card.lastQuestion, scene: thread.scene,
                                                       bundleID: card.bundleID, closedAt: Date()), at: 0)
                if self.closedThreads.count > AgentShelfMetrics.recentMax { self.closedThreads.removeLast() }
            }
        }
        return thread
    }

    /// 用户在卡片里说了一句（打字或语音），或者长按的一句接进了这个对话（prompt：带上那次长按的场景；images：手指下的截图）：
    /// Agent 还在做就插话（马上看到，不排队；卡片上记一行，不开新一轮），否则开新一轮
    private func say(_ text: String, thread t: AgentThread, prompt: String? = nil, images: [String] = [], splittable: Bool = false,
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
        let ownScenes = own.scenes.compactMap { $0 as? AppContext }
        var ownCarry: (scene: AppContext?, carry: AskCarry)?
        if !ownScenes.isEmpty || !own.files.isEmpty {
            let carry = AskCarry(extras: Array(ownScenes.dropFirst()), files: own.files)
            prompt = Self.agentPrompt(prompt ?? text, context: nil, scene: ownScenes.first, carry: carry)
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

    // MARK: 对话卡片输入胶囊上的「指一处」「截一块屏幕」（盖在屏幕上的那层、光的动效、截屏都是字条那一套）

    /// 正在为哪张卡片指一处
    private var cardPick: (card: AgentCard, picker: ComposerPicker)?

    private func cardCarryTool(_ tool: AgentCardShell.CarryTool, card: AgentCard) {
        switch tool {
        case .pick:
            let mine = cardPick?.card === card
            endCardPick()
            if !mine { beginCardPick(card) }      // 正在为这张卡指：再来一次（或 Esc）= 不指了
        case .shot:
            endCardPick()
            captureForCard(card)
        }
    }

    /// 屏幕上盖一层接点击的面板（这一下不落到下面的应用上），点的那一点取场景：和长按取到的是同一套东西
    private func beginCardPick(_ card: AgentCard) {
        guard Settings.shared.enabled, !card.isClosed, !card.carryFull else { return }
        let picker = ComposerPicker()
        picker.onPick = { [weak self, weak card] point in
            guard let self else { return }
            self.endCardPick()
            guard let card, !card.isClosed else { return }
            // 那层面板盖在卡片上面：点在卡片上（包括再点一下「指一处」）= 不指了
            guard !AnswerPanel.shared.contains(point) else { Log.info("AI 卡片：指一处，点在了卡片上 → 不指了"); return }
            self.addCardScene(card, at: point)
        }
        picker.onCancel = { [weak self] in self?.endCardPick() }
        cardPick = (card, picker)
        picker.begin()
        card.setPicking(true)
        Log.info("AI 卡片：指一处，等点一下")
    }

    private func endCardPick() {
        guard let p = cardPick else { return }
        cardPick = nil
        p.picker.end()
        p.card.setPicking(false)
    }

    /// 指的那一点：光从那里汇聚、飞进输入胶囊，落下了出一个小标签；场景取到了填上（没取到就去掉）
    private func addCardScene(_ card: AgentCard, at point: CGPoint) {
        let landing = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : card.carryLanding
        guard let id = card.beginCarriedScene(flying: landing != nil) else {
            Log.info("AI 卡片：这会儿带不了（带满了，或者正在改之前那句），这一处没带上")
            return
        }
        hud.flashGlow(at: point, windowFrame: Self.appWindow(at: point)?.frame, ripple: true)
        Log.info("AI 卡片：指一处 (\(Int(point.x)),\(Int(point.y)))")
        if let landing {
            ComposerFlight.play(from: .point(point), to: landing) { [weak card] in card?.revealCarried(id) }
        }
        TextInputProbe.queue.async { [weak card] in
            // 和字条开着时再长按别处一样：按在终端上取画面上的字；按在别的输入框上不当输入框，取那一点的字
            let terminal = TextInputProbe.textFocus(at: point).flatMap { t in
                t.isWebTerminal || TextInputProbe.terminalBundleIDs.contains(t.bundleID ?? "") ? t : nil
            }
            let s = TextInputProbe.appContext(at: point, target: terminal)
            DispatchQueue.main.async {
                guard let card else { return }
                Log.info(s.map { "AI 卡片 · 指的那一处：\($0.summary)" } ?? "AI 卡片：指的那一处没取到东西")
                let facts = s.map(Self.sceneFacts)
                card.finishCarriedScene(id, title: facts.map(ComposerChips.title) ?? "",
                                        preview: facts.map(ComposerChips.preview), payload: s)
            }
        }
    }

    /// 系统的十字框选；截下的那一块的光收拢、飞进输入胶囊，落下了出一个「截图」小标签
    private func captureForCard(_ card: AgentCard) {
        guard Settings.shared.enabled, !card.isClosed, !card.carryFull else { return }
        Log.info("AI 卡片：截一块屏幕")
        card.setCapturing(true)
        let started = ComposerShot.run { [weak card] file, region in
            card?.setCapturing(false)
            guard let card, !card.isClosed else { return }
            guard let file else { Log.info("AI 卡片：截屏取消了"); return }
            guard let region, let landing = card.carryLanding, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                card.addAttachments([file.path], screenshot: true)
                return
            }
            ComposerFlight.play(from: .rect(region), to: landing) { [weak card] in
                card?.addAttachments([file.path], screenshot: true)
            }
        }
        if !started { card.setCapturing(false) }
    }

    private func followUpListening(_ card: AgentCard) -> Bool {
        followUpCard === card && (state == .listening || external != nil)
    }

    /// hold：按住麦克风说话，松开结束；否则说完自动结束或再点一下
    private func beginFollowUpVoice(_ card: AgentCard, hold: Bool) {
        guard !card.isClosed, agentCards[ObjectIdentifier(card)] != nil,
              !(followUpCard === card && state == .finishing) else { return }
        card.setListening(true)
        let f = card.frame
        beginDictation(target: nil, holdMode: hold, at: CGPoint(x: f.midX, y: f.maxY - 20), followUp: card)
        // 没开始（语音输入关着、没授权…）：麦克风别一直亮着
        if followUpCard !== card { card.setListening(false) }
        else if state != .listening { detachFollowUp() }
    }

    /// released：是松开按住的麦克风结束的（多听一小段）；点一下结束的不用
    private func endFollowUpVoice(released: Bool = false) {
        let tail = released ? ExternalVoice.releaseTail : 0
        if external != nil { endExternalDictation(tail: tail) } else { finishListening(tail: tail) }
    }

    private func cancelFollowUpVoice(_ card: AgentCard) {
        guard followUpCard === card else { return }
        Log.info("语音追问：取消，不发送")
        cancelSession()
    }

    @discardableResult
    private func detachFollowUp() -> AgentCard? {
        let card = followUpCard
        followUpCard = nil
        heldHint = nil
        card?.setListening(false)
        return card
    }

    /// 语音追问得到文字后：发给对应卡片的会话
    private func deliverFollowUp(_ text: String) -> Bool {
        guard let card = detachFollowUp() else { return false }
        hud.dismiss(animated: true)
        state = .idle; mode = .command; aiMode = false
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !card.isClosed, let entry = agentCards[ObjectIdentifier(card)] else {
            Log.info("语音追问：\(t.isEmpty ? "没有拿到文字" : "卡片已关闭")")
            return true
        }
        if card.isEditing {
            Log.info("语音修改：「\(t)」")
            card.submitEdit(t)
            return true
        }
        // 「插进去」「就这么回」：按最近那张草稿卡的插入，不发给 Agent
        if card.handleLocalCommand(t) { return true }
        Log.info("语音追问：「\(t)」→ 发给 Agent")
        say(t, thread: entry)
        return true
    }

    // MARK: 接着问还是新开（阶段 4b，审阅页 #route；规矩在 AgentRouter）

    /// 候选：开着的对话（手边 / 右上角收着 / 展开 / 归档），和关掉不到 5 分钟、还在「最近」里的。
    /// 应用 / 窗口取最近一次喂给它的长按；最近活动 = 发问、Agent 的动静、用户碰卡片里最晚的那个
    private func routeCandidates() -> [RouteCandidate] {
        var out = agentCards.values.filter { !$0.card.isClosed }.map { t in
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
    private var mainKey: String? { agentCards.values.first { $0.card.isMain && !$0.card.isClosed }?.key }

    /// hint：快速判断回的 route（nil = 没有这次判断 / 没回 / 失败 → 本地启发式）
    private func routeDecision(_ text: String, scene: AppContext?, hint: RouteHint?) -> RouteDecision {
        AgentRouter.decide(utterance: text, scene: Self.routeScene(scene), candidates: routeCandidates(), main: mainKey, llmHint: hint)
    }

    private static func routeScene(_ s: AppContext?) -> RouteScene? {
        s.map { RouteScene(app: $0.app, bundleID: $0.bundleID, windowTitle: $0.windowTitle, document: $0.url, pageTitle: $0.pageTitle,
                           text: $0.selection ?? $0.pointed) }
    }

    /// 随问题附上的手指下的截图 / 图片（会话收图片、文件还在时）
    private static func sceneImage(_ scene: AppContext?, _ session: AgentSession) -> PointedImage? {
        guard let img = scene?.image, session.acceptsImages, FileManager.default.fileExists(atPath: img.path) else { return nil }
        return img
    }

    /// 按判断的去向发出这一问：接着问 → 那个对话（关掉不久的在手边重新打开）；新开 → 在长按处开一张新卡
    /// 记录：新开的对话只记对话记录（首问、场景都在里面）；接着问进了已有的对话才另记一条「AI 手势」（recordFollowUp）
    private func ask(_ d: RouteDecision, _ a: AgentAsk) {
        if let id = d.continueID {
            let p = AgentRouter.carriedParts(d, scene: Self.routeScene(a.scene))
            let via = AgentRoundVia(label: p?.label ?? AgentRouter.continueLabel, place: p?.place,
                                    tone: d.reason == .main || d.reason == .picked ? .main : d.isUnsure ? .unsure : .sure,
                                    bundleID: a.scene?.bundleID)
            if let t = agentCards.values.first(where: { $0.key == id && !$0.card.isClosed }) {
                continueThread(t, recordFollowUp(a, into: t.log.id, main: d.reason == .main), via: via); return
            }
            if let c = closedThreads.first(where: { $0.id.uuidString == id }) {
                reopenThread(c, recordFollowUp(a, into: c.id, main: d.reason == .main), via: via); return
            }
            // 字条上选的星标对话：现在没开着，照记录重新打开（在手边），接好再发这一句
            if d.reason == .picked, let uuid = UUID(uuidString: id), let rec = History.shared.conversation(uuid) {
                Log.info("接着问：选的是没开着的对话「\(rec.title.prefix(20))」→ 照记录在手边重新打开")
                if continueConversation(uuid, reopen: true, bundleID: rec.originBundleID, near: a.anchor, then: { [weak self] t in
                    guard let self else { return }
                    t.reopened = true
                    self.continueThread(t, self.recordFollowUp(a, into: uuid, main: false), via: via)
                }) != nil { return }
                Log.info("接着问：那份记录这会儿打不开 → 新开")
            }
            Log.info("接着问：要接的对话已经不在了 → 新开")
        }
        runAgent(question: a.question, context: a.context, scene: a.scene, anchor: a.anchor, agent: a.agent, origin: a.origin, carry: a.carry)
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
            a = a.adding(scenes: own.scenes.compactMap { $0 as? AppContext }, files: own.files)
        }
        if let s = a.scene { t.scene = s }
        // 这次是在另一个输入框上长按的：之后插入插到这里（不在输入框上就还插回原来的）
        if let o = a.origin {
            t.origin = o
            t.card.insertTarget = Self.insertTarget(o)
        }
        let prompt = Self.agentPrompt(a.question, context: a.context, scene: a.scene, carry: a.carry)
        guard !t.card.isRunning else {
            Log.info("接着问「\(t.card.topic.prefix(20))」：它还在忙 → 当插话（可以「改成新对话」）")
            // 这句其实可能是想另起一件事（只是被判成接着问、对话又正在跑）：记下这次长按，插话那行给「改成新对话」
            t.interjectedAsk = a
            say(a.question, thread: t, prompt: prompt, splittable: true)
            return
        }
        let users = t.log.id.flatMap { History.shared.conversation($0) }?.turns.filter { $0.role == .user }.count ?? 0
        let cp = RouteCheckpoint(ask: a, round: t.card.roundCount, historyUser: users)
        say(a.question, thread: t, prompt: prompt, images: Self.askImages(scene: a.scene, carry: a.carry, t.session))
        t.checkpoint = cp
        t.card.markContinued(via)
        Self.showCarried(on: t.card, scene: a.scene, carry: a.carry, session: t.session, suffix: "-\(cp.round)")
        Log.info("接着问「\(t.card.topic.prefix(20))」：\(via.text)（检查点：第 \(cp.round) 轮、记录第 \(cp.historyUser) 句）")
    }

    /// 接着问一个关掉不久的对话：在手边重新打开（用记录接着聊），会话建好后再发这一句
    private func reopenThread(_ c: ClosedThread, _ a: AgentAsk, via: AgentRoundVia) {
        AnswerPanel.shared.shelf.dropRecent(key: c.id.uuidString)
        Log.info("接着问：「\(c.topic.prefix(20))」关掉不久 → 在手边重新打开")
        continueConversation(c.id, reopen: true, bundleID: c.bundleID, near: a.anchor) { [weak self] t in
            t.scene = c.scene
            t.reopened = true
            self?.continueThread(t, a, via: via)
        }
    }

    /// 「改成新对话」：这一轮从原对话里拆出来 —— 在跑就先停掉（等 cancelled）；卡片和记录都截回接进来之前；
    /// 原对话下一条发给 Agent 的话前面带上「刚才那一轮作废」（ACP 没有回滚接口，只能这样告诉它）；
    /// 这句用那次长按的场景在原处另开一个新对话（为这句重新打开的旧对话关回去）
    private func splitOut(_ t: AgentThread) {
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
            self.runAgent(question: cp.ask.question, context: cp.ask.context, scene: cp.ask.scene, anchor: cp.ask.anchor, agent: cp.ask.agent,
                          origin: cp.ask.origin, carry: cp.ask.carry)
        }
        guard t.card.isRunning else { go(); return }
        Log.info("改成新对话：先停掉这一轮（session/cancel），停下后再拆")
        t.afterStop = go
        t.card.requestStop()
    }

    /// 统一管道：判断是普通内容、编辑指令还是改写
    private func route(_ text: String, target: TextFocus, sid: Int, then: (() -> Void)? = nil) {
        guard sid == sessionID else { then?(); return }
        VoiceRouter.shared.handle(text, target: target) { [weak self] r in
            guard let self, sid == self.sessionID else { then?(); return }
            self.recordVoice(.dictation, text, target: target, result: r.message, ok: r.success)
            MicBubble.shared.setListening(false)
            self.hud.showResult(r)
            self.state = .idle; self.mode = .command
            then?()
        }
    }

    var isBusy: Bool { state != .idle }

    // MARK: 记录

    private func recordVoice(_ kind: VoiceRecord.Kind, _ text: String, target: TextFocus?, app: String? = nil,
                             bundleID: String? = nil, result: String, ok: Bool) {
        let name = app ?? target.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        History.shared.addVoice(VoiceRecord(kind: kind, text: text, app: name, bundleID: target?.bundleID ?? bundleID, result: result, ok: ok))
    }

    // MARK: - TouchLayerDelegate

    func touchLayerLongPressBegan(at point: CGPoint, context: VoiceContext) {
        beginSession(at: point, context: context, holdMode: true)
    }

    func touchLayerLongPressEnded(at point: CGPoint) {
        // 在字条里点话筒说的那一段不靠松手结束；这时别处一次没被理会的长按松手了，不能把它结束掉
        guard !composerVoice else { return }
        // 只在已经实际开始录音后，短按才表示“说完自动结束”。打字手势本来就允许松手。
        if let gesture = aiGesture, !gesture.typing, gesture.stage != .active {
            cancelAIGesture("已松手，未开始录音，请重新按住")
            return
        }
        if external != nil {
            // 长按后立刻松手：保持听写，改用麦克风按钮结束
            if ProcessInfo.processInfo.systemUptime - triggerTime < 0.6 && holdMode {
                holdMode = false
                return
            }
            endExternalDictation(tail: ExternalVoice.releaseTail)   // 松手那一下话音多半还没落：多听一小段
            return
        }
        guard state == .listening else { return }
        let held = ProcessInfo.processInfo.systemUptime - triggerTime
        if held < 0.6 && transcript.isEmpty {
            // 长按触发后立刻松手：改为说完自动结束
            holdMode = false
            speech.setAutoEnd(true)
            hud.setHint("说完会自动结束")
        } else {
            finishListening(tail: ExternalVoice.releaseTail)
        }
    }

    func touchLayerLongPressCancelled() {
        guard !composerVoice else { return }
        guard state.cancellable || aiGesture?.stage == .probing else { return }
        Log.info("会话 #\(sessionID)：手指移开，取消")
        cancelSession()
    }

    func touchLayerSwipe(_ direction: SwipeDirection, fingers: Int) {
        guard Settings.shared.enabled, state == .idle else { return }
        let action: SystemAction
        switch direction {
        case .up: action = .missionControl
        case .down: action = .appExpose
        case .left: action = Settings.shared.swipeInverted ? .spaceRight : .spaceLeft
        case .right: action = Settings.shared.swipeInverted ? .spaceLeft : .spaceRight
        }
        Log.info("\(fingers) 指\(direction.rawValue)滑 → \(action.title)")
        SystemActions.performAsync(action) { [weak self] r in
            Log.info("手势动作结果：\(r.success ? "✓" : "✗") \(r.message)")
            if !r.success { self?.hud.showResult(r) }
        }
    }

    // MARK: - 长按成立之前先准备

    private var warmWatch: Timer?

    /// 一次按下 / 触摸停了一小会儿没动、多半要成为长按（TouchLayer.onPressIntent）。离长按成立还有一段，趁这一段：
    /// - 按在窗口内容区 / AI 手势：先看那一点是不是输入框，长按成立时不用再等这一趟（实测中位 230ms），胶囊和语音键早出来；
    /// - 这次会用内置识别（桌面 / 标题栏说指令；没交给输入法的语音输入和 AI 手势）：先把麦克风开起来收着声音，
    ///   长按成立时接着用，开口早的那一截也在（SpeechEngine.warmUp）。交给输入法听写的不开：录音在输入法里。
    /// 按下最后没成为长按：麦克风马上关掉（warmWatch），收着的声音丢掉。
    private func pressIntent(at p: CGPoint, _ intent: PressIntent) {
        let s = Settings.shared
        guard s.enabled, state == .idle, aiGesture == nil else { return }
        let external = ExternalVoice.usesExternal
        var builtin = false
        switch intent {
        case .command:
            builtin = true
        case .text, .any:
            // 全屏层上的触摸还不知道落在标题栏（说指令，内置识别）还是内容区；内容区不做语音输入时只可能是标题栏
            guard s.voiceTypingEnabled, s.voiceTypingLongPress else { builtin = intent == .any; break }
            TextInputProbe.prefetchTextFocus(at: p)
            builtin = !external
        case .ai:
            // 字条开着时再长按是「把这里也带上」，不说话；设成打字的也不说话
            guard !composer.isOpen else { return }
            TextInputProbe.prefetchTextFocus(at: p)
            builtin = !external && s.aiInputMode != "typing"
        }
        guard builtin, speech.isAuthorized, !speech.isRunning else { return }
        speech.warmUp()
        guard speech.isWarming, warmWatch == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] t in
            guard let self, self.speech.isWarming else { t.invalidate(); self?.warmWatch = nil; return }
            // 按下松开了 / 挪开了 / 那里不是输入框，也没开始任何一段：不用了
            if !TouchLayer.shared.pressInFlight, self.state == .idle, self.aiGesture == nil {
                self.speech.cancelWarm()
                t.invalidate()
                self.warmWatch = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        warmWatch = timer
    }

    // MARK: - 会话

    func beginSession(at point: CGPoint, context: VoiceContext, holdMode: Bool) {
        guard Settings.shared.enabled else { return }
        invalidateSession()
        guard speech.isAuthorized else {
            hud.beginListening(at: point, context: context.kind, title: "需要授权", icon: nil, hint: "")
            hud.showResult(.fail("请先允许麦克风和语音识别权限"))
            speech.requestAuthorization { ok in if ok { Log.info("语音权限已允许") } }
            return
        }
        state = .listening
        mode = .command
        triggerTime = ProcessInfo.processInfo.systemUptime
        transcript = ""
        self.context = context
        self.holdMode = holdMode

        let title: String
        let icon: NSImage?
        switch context {
        case .desktop:
            title = "桌面"
            icon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
        case .window(let w):
            title = w.appName
            icon = w.app?.icon
        }
        hud.beginListening(at: point, context: context.kind, title: title, icon: icon,
                           hint: holdMode ? "按住说话" : "说完会自动结束")
        lastTranscriptChange = triggerTime
        startWatchdog()
        if let w = context.windowTarget { hud.highlight(windowFrame: w.frame) } else { hud.glowScreen(at: point) }

        var vocab = AppCatalog.shared.contextualStrings(limit: 70)
        vocab.append(contentsOf: CommandParser.vocabulary.prefix(30))
        do {
            try speech.start(localeID: Settings.shared.localeID, contextualStrings: Array(vocab.prefix(100)), autoEnd: !holdMode)
            Log.info("会话 #\(sessionID) 开始：\(context.kind == .desktop ? "桌面" : "窗口「\(title)」")")
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// 按住说话的保护：随航偶尔丢失「抬起」事件（旧 MVP 与本机日志都出现过）。
    /// 说过话后 2.5s 文本不再变化，或一直没说话超过 8s，就当作已松手。
    private func startWatchdog() {
        watchdog?.invalidate()
        let sid = sessionID
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] t in
            guard let self, sid == self.sessionID, self.state == .listening else { t.invalidate(); return }
            guard self.holdMode else { return }   // 自动结束模式由识别引擎处理
            guard !TouchLayer.shared.holdReleaseTracked else { return }   // 触控板 / 鼠标能确切知道什么时候松手，不用猜
            let idle = ProcessInfo.processInfo.systemUptime - self.lastTranscriptChange
            let pause: TimeInterval = self.mode == .dictation ? 4 : 2.5
            if (!self.transcript.isEmpty && idle > pause) || (self.transcript.isEmpty && idle > 8) {
                Log.info("会话 #\(sid)：\(self.transcript.isEmpty ? "8s 没有说话" : "2.5s 没有新内容")，自动结束（未收到松手）")
                t.invalidate()
                self.finishListening()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    /// tail：麦克风再开这么久才停（松手结束时用：最后一个字往往还没说完）
    func finishListening(tail: TimeInterval = 0) {
        guard state == .listening else { return }
        watchdog?.invalidate()
        TouchLayer.shared.resetTouchState()
        state = .finishing
        if !(aiMode && aiVoiceToTyping) { hud.showProcessing() }
        let sid = sessionID
        let dictating = mode == .dictation
        speech.finish(timeout: 1.5, tail: tail) { [weak self] text in
            guard let self, sid == self.sessionID, self.state == .finishing else { return }
            if dictating { self.finishDictation(sid: sid, text: text.isEmpty ? self.transcript : text); return }
            self.execute(text: text.isEmpty ? self.transcript : text)
        }
    }

    /// 执行一句文本指令（语音识别结果，或调试时手动输入）
    func execute(text: String, context explicitContext: VoiceContext? = nil) {
        if let c = explicitContext { invalidateSession(); context = c }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            hud.showResult(.fail("没听清，再说一次"))
            state = .idle
            return
        }
        hud.update(transcript: t)
        let cmds = parser.parse(t, context: context.kind, tabbed: context.windowTarget?.isBrowser ?? false,
                                fullScreen: context.windowTarget?.isFullScreen ?? false)
        Log.info("识别「\(t)」→ \(cmds.map { $0.summary }.joined(separator: "；"))")
        guard !cmds.isEmpty else {
            recordVoice(.command, t, target: nil, app: context.windowTarget?.appName, bundleID: context.windowTarget?.bundleID, result: "没听懂", ok: false)
            hud.showResult(.fail("没听懂：\(t)"))
            state = .idle
            return
        }
        state = .executing
        hud.showProcessing()
        let sid = sessionID
        // 蓝框策略：会让窗口消失/变形的操作立即收起；布局类操作执行后跟随窗口新位置再淡出
        let effect = Self.highlightEffect(of: cmds)
        if effect == .hide { hud.highlight(windowFrame: nil) }
        let target = context.windowTarget
        CommandExecutor.shared.execute(cmds, context: context) { [weak self] r in
            guard let self, sid == self.sessionID else { return }
            Log.info("执行结果：\(r.success ? "✓" : "✗") \(r.message)")
            self.recordVoice(.command, t, target: nil, app: target?.appName, bundleID: target?.bundleID, result: r.message, ok: r.success)
            if r.success, effect == .follow, let el = target?.element {
                DispatchQueue.global(qos: .userInitiated).async {
                    let f = el.frame
                    DispatchQueue.main.async {
                        guard sid == self.sessionID else { return }
                        self.hud.highlight(windowFrame: f)   // HUD 会平滑移动到新位置
                        self.hud.showResult(r)
                    }
                }
            } else {
                if effect != .keep { self.hud.highlight(windowFrame: nil) }
                self.hud.showResult(r)
            }
            self.state = .idle
        }
    }

    enum HighlightEffect { case keep, hide, follow }

    /// 指令对目标窗口高亮的影响
    static func highlightEffect(of cmds: [Command]) -> HighlightEffect {
        var effect = HighlightEffect.keep
        for c in cmds {
            switch c {
            case .window(let a, nil):
                switch a {
                case .close, .minimize, .hideApp, .quitApp, .toggleFullScreen, .enterFullScreen, .exitFullScreen,
                     .newWindow, .newTab, .closeTab, .reload: return .hide
                default: effect = .follow
                }
            case .window(_, _?), .quitApp, .hideApp, .openApp: return .hide
            default: break
            }
        }
        return effect
    }

    // MARK: esc / 点别处

    /// 听的时候按 esc：取消，说过的话也不要。接住这次 esc，前台应用不会收到（不会顺带退出全屏、关掉对话框）
    private func setEscWatch(_ on: Bool) {
        if on, !TouchLayer.shared.hasGlobalAccess() { return }
        if on, escTap == nil {
            let cb: CGEventTapCallBack = { _, type, ev, refcon in
                // 在监听线程上：听的这段时间，别的键一律当场放行，打字不等主线程。只有 esc 要问，问不到就先接住，主线程有空了照样取消
                let me = Unmanaged<Coordinator>.fromOpaque(refcon!).takeUnretainedValue()
                let pass = Unmanaged.passUnretained(ev)
                guard type == .tapDisabledByTimeout || type == .tapDisabledByUserInput || ev.getIntegerValueField(.keyboardEventKeycode) == 53 else { return pass }
                let copy = ev.copy() ?? ev
                let q = MainQuestion()
                MainRelay.post {
                    q.begin()
                    _ = q.finish(me.handleKey(type, copy) != nil)
                }
                guard type == .keyDown else { return pass }
                if let a = q.wait(until: .now() + PointerGate.askLimit) { return a ? pass : nil }
                if case .answered(let a) = q.leave(delivered: false) { return a ? pass : nil }
                return nil
            }
            escTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                       eventsOfInterest: 1 << CGEventMask(CGEventType.keyDown.rawValue),
                                       callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let t = escTap else { Log.info("esc 取消：创建事件 tap 失败"); return }
            TapThread.shared.add(t)
        }
        if let t = escTap { CGEvent.tapEnable(tap: t, enable: on) }
    }

    private func handleKey(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(ev)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard TouchLayer.shared.hasGlobalAccess() else {
                if let t = escTap { CFMachPortInvalidate(t); escTap = nil }
                TouchLayer.shared.stop(accessRevoked: true)
                return pass
            }
            if state.cancellable, let t = escTap { CGEvent.tapEnable(tap: t, enable: true) }
            return pass
        }
        let mods: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard type == .keyDown, ev.getIntegerValueField(.keyboardEventKeycode) == 53, ev.flags.intersection(mods).isEmpty,
              !EventSynth.isSynthetic(ev), state.cancellable else { return pass }
        // 这里在主线程。先拦下已经排队的识别、上屏和探测回调，
        // 清理窗口等工作留到 tap 返回后；这期间如果用户又开了一轮，不能取消新的一轮。
        sessionID += 1
        aiSceneToken += 1
        let sid = sessionID
        DispatchQueue.main.async { [weak self] in
            guard let self, sid == self.sessionID else { return }
            self.cancelSession()
        }
        return nil
    }

    /// 用户取消：识别 / 输入法的结果晚到也不再送出
    private func cancelByUser(_ why: String) {
        guard state.cancellable else { return }
        Log.info("会话 #\(sessionID)：\(why)，取消")
        cancelSession()
    }

    /// 手指已经松开还在听的时候点了别处：没说话就收起；说了的现在就结束，照常处理
    private func clickedElsewhere(at time: TimeInterval) {
        guard state == .listening, !holdMode, time > triggerTime else { return }
        if external != nil {   // 输入法有没有听到字要等它上屏才知道：照常结束，没有内容会自己收起
            Log.info("语音输入 #\(sessionID)：点了别处 → 结束")
            endExternalDictation()
            return
        }
        guard transcript.isEmpty, !(aiMode && aiVoiceToTyping) else {
            Log.info("会话 #\(sessionID)：点了别处 → 结束")
            finishListening()
            return
        }
        cancelByUser("没说话就点了别处")
    }

    /// 先作废回调，再解绑追问、停止录音。替换会话时保留新手势；AI 打字切语音还要沿用原场景。
    private func invalidateSession(keepingAIScene: Bool = false) {
        let viaIME = external != nil
        sessionID += 1
        if !keepingAIScene { clearAIGesture() }
        watchdog?.invalidate()
        watchdog = nil
        detachFollowUp()
        restoreAfterRouting?()
        if external != nil { endExternalDictation() }
        speech.cancel()
        if mode == .dictation { MicBubble.shared.setListening(false) }
        state = .idle
        mode = .command
        aiMode = false
        dictationTarget = nil
        transcript = ""
        externalClickPoint = nil
        canvasClickPoint = nil
        if composerVoice {   // 在字条里说到一半被取消：带着原来打的字回到打字
            composerVoice = false
            // 交给输入法听写的：它还要把这段（不要了的）字上屏到暂存框才算收尾，字条等它收完再拿回键盘，不然那段字会落进字条
            composer.endVoice(text: nil, settle: viaIME ? 0.9 : 0)
        }
    }

    func cancelSession() {
        invalidateSession()
        TouchLayer.shared.resetTouchState()
        hud.dismiss(animated: true)
    }

    /// 撤销辅助功能只收掉跨应用输入。由浮卡自己的按钮触发的追问不依赖触控层。
    func cancelGlobalInput(holdingCard: Bool) {
        if let t = escTap { CFMachPortInvalidate(t); escTap = nil }
        guard holdingCard || followUpCard == nil else { return }
        if isIdle { sessionID += 1; return }   // 尚在探测的普通输入框长按也失效
        cancelSession()
    }

    private func fail(_ msg: String) {
        Log.info("会话 #\(sessionID) 失败：\(msg)")
        invalidateSession()
        hud.showResult(.fail(msg))
    }

    // MARK: - 测试入口（菜单 / 设置窗口）

    /// 不用触控也能体验：在主屏中央开始桌面语音（说完自动结束）
    func testDesktop() {
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        beginSession(at: CGPoint(x: f.midX, y: f.midY + 80), context: .desktop, holdMode: false)
    }

    /// 对前台窗口开始窗口语音（说完自动结束）
    func testFrontWindow() {
        let sid = sessionID
        DispatchQueue.global(qos: .userInitiated).async {
            let w = WindowManager.shared.frontmostWindow()
            DispatchQueue.main.async {
                guard sid == self.sessionID, Settings.shared.enabled else { return }
                guard let w else {
                    HUDController.shared.beginListening(at: CGPoint(x: 600, y: 400), context: .window, title: "窗口", icon: nil, hint: "")
                    HUDController.shared.showResult(.fail("没有找到前台窗口（需要辅助功能权限）"))
                    return
                }
                let p = CGPoint(x: w.frame.midX, y: w.frame.minY + 20)
                self.beginSession(at: p, context: .window(w), holdMode: false)
            }
        }
    }

    /// 调试：直接执行文字指令
    func runTextCommand(_ text: String) {
        let sid = sessionID
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        DispatchQueue.global(qos: .userInitiated).async {
            let w = WindowManager.shared.frontmostWindow()
            DispatchQueue.main.async {
                guard sid == self.sessionID else { return }
                let ctx: VoiceContext = .desktop
                self.hud.beginListening(at: CGPoint(x: f.midX, y: f.midY), context: ctx.kind, title: "文字指令", icon: nil, hint: "")
                self.hud.update(transcript: text)
                _ = w
                self.execute(text: text, context: ctx)
            }
        }
    }
}

/// 主线程上按本机对话 ID 排他打开。先占位再回放，避免快速连点创建两个相同的服务会话。
/// 若用户在接回途中关窗又重开，等旧回调完成清理后只重开一次。
final class ConversationOpenRequests {
    enum Route { case reveal, wait, open }
    private var pending = Set<UUID>()
    private var reopen: [UUID: () -> Void] = [:]

    func begin(_ id: UUID) -> Bool { pending.insert(id).inserted }
    /// 正在按记录重开、会话还没接上
    func isPending(_ id: UUID) -> Bool { pending.contains(id) }

    func route(_ id: UUID, hasCard: Bool, running: Bool, connected: Bool?, retry: @escaping () -> Void) -> Route {
        if hasCard && (pending.contains(id) || (connected ?? running)) { return .reveal }
        if pending.contains(id) {
            reopen[id] = retry
            return .wait
        }
        return .open
    }

    func finish(_ id: UUID) {
        guard pending.remove(id) != nil else { return }
        reopen.removeValue(forKey: id)?()
    }
}

// MARK: - 设置页在后台接着办（RecordDriver 要上层做的几样，见 RecordDriver.swift）

extension Coordinator: RecordDriverHost {
    struct RecordService: Equatable {
        let revision: Int
        let selected: RewriteAgent?
        let effective: RewriteAgent
    }

    private var recordService: RecordService {
        RecordService(revision: aiServiceRevision, selected: currentAIService(), effective: AIAgentSelector.effective)
    }

    func lookup(_ record: UUID) -> RecordLookup {
        let keep = Settings.shared.keepHistory
        guard let rec = History.shared.conversation(record) else { return RecordLookup(exists: false, keepHistory: keep, backendReady: false) }
        // 和 continueConversation 一样：记着的那个后端还能用就接回原来的会话；接不回来 / 没记着就用现在生效的后端新开一个。两个都用不了才算不能用
        let stored = rec.backend.flatMap(RewriteAgent.init(rawValue:))
        let ready = stored.map { AIAgentSelector.ready($0) } == true || AIAgentSelector.ready(AIAgentSelector.effective)
        let interjected = rec.interjectionFlags(notSaid: AICardReplay.notSaidByUser)
        let turns = rec.turns.enumerated().map { i, t in
            AICardReplay.Turn(user: t.role == .user, text: t.role == .user ? t.text : (t.raw ?? t.text), interject: interjected[i])
        }
        return RecordLookup(exists: true, keepHistory: keep, backendReady: ready, turns: turns, states: rec.cardStates ?? [:])
    }

    /// 直接收在胶囊架上、在跑（reopenOnShelf 的 .running）：接上会话后在这张卡上发
    func reopenOnShelf(_ record: UUID, hidden: Bool, draft: RecordDraft?, then: @escaping (AgentCardShell) -> Void) -> AgentCardShell? {
        reopenOnShelf(record, as: .running, hidden: hidden, draft: draft) { t in then(t.card.impl) }?.impl
    }

    /// 报告底部的追问、待办「接着办」都有自己的输入来源，绝不消费浮卡输入框里的待发内容。
    func sendRecordText(_ text: String, to record: UUID, on shell: AgentCardShell) -> Bool {
        guard Settings.shared.keepHistory, let source = History.shared.conversation(record),
              !shell.isClosing, shell.conversationKey == record.uuidString,
              let thread = agentCards.values.first(where: { $0.card.impl === shell && $0.log.id == record }),
              !thread.session.needsReopen, thread.log.accepts(source, backend: thread.session.agent.rawValue,
                                                           sessionId: thread.session.id) else { return false }
        shell.acknowledgeOutstanding()
        say(text, thread: thread, includeCardDraft: false)
        return true
    }

    func recordSteers(_ record: UUID, on shell: AgentCardShell) -> Bool {
        agentCards.values.first { $0.card.impl === shell && $0.log.id == record }?.session.supportsSteering ?? false
    }

    /// 自动任务发回这份对话的一轮（RecordDriver.event）：空着的开新的一轮——和后台的东西跑完、Agent 自己接着做的那种一样，
    /// 问题那行写「自动任务有新情况：…」，不算你说了话；正在跑的当插话塞进这一轮（等你确认的权限不因此作废，那是你说话时才有的规矩）
    func sendRecordEvent(_ event: RecordEvent, to record: UUID, on shell: AgentCardShell, interject: Bool) -> Bool {
        guard Settings.shared.keepHistory, let source = History.shared.conversation(record),
              !shell.isClosing, shell.conversationKey == record.uuidString,
              let t = agentCards.values.first(where: { $0.card.impl === shell && $0.log.id == record }),
              !t.session.needsReopen, t.log.accepts(source, backend: t.session.agent.rawValue, sessionId: t.session.id) else { return false }
        let card = t.card, session = t.session, log = t.log
        if card.isRunning {
            guard interject, session.supportsSteering else { return false }
            Log.info("自动任务插话：「\(event.question.prefix(40))」")
            card.interject(event.question, steering: true)
            t.lastActive = Date()
            log.commit()
            log.user(event.question, interject: true)
            session.steer(log.outgoing(event.prompt))
        } else {
            guard !interject else { return false }
            Log.info("自动任务开了一轮：\(event.question.prefix(40))")
            card.beginAgentRound(event.question)
            t.checkpoint = nil
            card.setRunning(true)
            t.lastActive = Date()
            log.commit()
            log.user(event.question)
            let hidden = card.hiddenContext(includeLedger: true)
            session.send([t.takeDiscardNote(), hidden, log.outgoing(event.prompt)].compactMap { $0 }.joined(separator: "\n\n"), images: [])
        }
        return true
    }

    func reveal(_ record: UUID) { openConversation(record) }
}

/// 一张 Agent 卡片的对话记录：攒一轮回答（流式累计全文）与用过的工具，一轮结束时写入 History
final class ConversationLog {
    let id: UUID?
    private let history: History
    var reply = ""
    /// 这一轮的原文（结论 + tapkite 块）：从记录重新打开时卡片照样出来
    var raw: String?
    private var tools: [(id: String, title: String)] = []
    /// 有一轮在进行（已发出提问、还没收尾）
    private var active = true
    /// 从记录继续聊：第一句追问前附上的前情
    private var primer: String?
    private struct Replacement {
        let previous: History.SessionVersion
        let backend: String
        let sessionId: String
        var submitted: Date?
    }
    private var replacement: Replacement?
    private(set) var bindingConflict = false

    init(id: UUID?, history: History = .shared) { self.id = id; self.history = history }

    func prepareReplacement(_ version: History.SessionVersion, backend: String, sessionId: String, transcript: String) {
        guard version.record == id else { return }
        replacement = Replacement(previous: version, backend: backend, sessionId: sessionId)
        primer = transcript
    }

    func accepts(_ source: ConversationRecord, backend: String, sessionId: String) -> Bool {
        guard id == source.id, !bindingConflict else { return false }
        if let replacement {
            return replacement.backend == backend && replacement.sessionId == sessionId &&
                history.sessionVersion(source.id) == replacement.previous
        }
        return source.backend == backend && source.sessionId == sessionId
    }

    /// 前情已随用户输入交给当前会话。只有本轮收到正文或正常结束，才认定备用会话已接续。
    /// 未发送、失败、取消、仅有思考或工具进度都不能抢占原绑定。失败后重试需再次携带前情。
    func observeReplacement(_ event: AgentEvent) -> Bool? {
        guard let replacement, let updated = replacement.submitted, let id else { return nil }
        switch event {
        case .message(let body) where body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return nil
        case .message, .turnEnded(stopReason: "end_turn"):
            self.replacement = nil
            let bound = history.replaceSession(ifCurrent: replacement.previous, updated: updated,
                                               backend: replacement.backend, sessionId: replacement.sessionId)
            bindingConflict = !bound
            return bound
        case .error, .turnEnded:
            self.replacement?.submitted = nil
            primer = history.conversation(id)?.transcript
        default: break
        }
        return nil
    }

    private func markSubmission() {
        guard replacement != nil, let id else { return }
        replacement?.submitted = history.conversation(id)?.updated
    }

    /// interject：上一段回答还在跑时说的（卡片上是同一轮里的一句插话）
    func user(_ text: String, interject: Bool = false) {
        history.appendTurn(id, ConversationTurn(role: .user, text: text, interject: interject))
        reply = ""
        raw = nil
        tools = []
        active = true
    }

    /// 多久存一次正在跑的这一段
    static let stageEvery: TimeInterval = 3
    private var stageDue = false

    /// 正在跑的这一段边跑边存（最多隔 stageEvery 秒一次）：这一轮要到跑完、或者被插话时才正式记下，一轮跑几个小时的，
    /// 中间进程被直接结束（重新安装、崩溃）就整轮都没了 —— 卡片、回答、用过的工具都在这一段里
    func stage() {
        guard active, !stageDue else { return }
        stageDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stageEvery) { [weak self] in self?.stageNow() }
    }

    func stageNow() {
        stageDue = false
        guard active else { return }
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !tools.isEmpty else { return }
        history.stageTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), raw: r?.isEmpty == false && r != t ? r : nil))
    }

    func tool(_ toolID: String, _ title: String) {
        if let i = tools.firstIndex(where: { $0.id == toolID }) { tools[i].title = title } else { tools.append((toolID, title)) }
    }

    /// 作废的工具调用（没执行过）：不记
    func untool(_ toolID: String) {
        tools.removeAll { $0.id == toolID }
    }

    func commit(error: String? = nil) {
        guard active || error != nil else { return }
        active = false
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { reply = ""; raw = nil; tools = [] }
        guard !t.isEmpty || !tools.isEmpty || error != nil else { return }
        history.appendTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), error: error,
                                                raw: r?.isEmpty == false && r != t ? r : nil))
    }

    /// 用户改了第 index 句（从 0 数）：记录里删掉它和之后的轮次、记下新的一句，返回要发给 Agent 的文字。
    /// 还在同一个会话里（Agent 记得自己按原话做过什么），所以告诉它以新的为准
    func rewind(toUser index: Int, with text: String, replacing old: String) -> String {
        // 用户可能在备用会话第一条回复到达之前就改写了问题。restart 会取消原轮，新轮仍要带上有效前情。
        let primed = replacement != nil
        history.truncateConversation(id, fromUserTurn: index)
        if primed, let id, let rec = history.conversation(id) {
            // 从记录继续、还没发过话：前情换成删过之后的，直接发新的一句
            let p = rec.transcript
            primer = p.isEmpty ? nil : p
        }
        user(text)
        if primed { return outgoing(text) }
        let was = old.count > 300 ? String(old.prefix(300)) + "…" : old
        return "【用户修改了之前说的话】用户把「\(was)」改成了下面这句。以这句为准：从原来那句起的对话（包括你的回答）都作废，不要再参考；"
            + "如果在那之后你已经改动了文件或做了别的操作，先简短说明（需要时撤回）。\n\n【用户说的话】\n\(text)"
    }

    /// 卡片上点的按钮升成了正式的一轮：补记一问一答（这一轮的回答没经过 user() / commit()）
    func action(question: String, reply: String, raw: String) {
        history.appendTurn(id, ConversationTurn(role: .user, text: question))
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines), r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        history.appendTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), raw: r.isEmpty || r == t ? nil : r))
        self.reply = ""; self.raw = nil; tools = []
    }

    /// 卡片按钮的隐藏消息：前情还没发过就带上（不算用户的一句话）
    func outgoingHidden(_ text: String) -> String {
        markSubmission()
        guard let p = primer else { return text }
        primer = nil
        return "下面是你和用户之前的一段对话（用户从记录里打开，接着做）：\n\n\(p)\n\n\(text)"
    }

    /// 实际发给 Agent 的文字
    func outgoing(_ text: String) -> String {
        markSubmission()
        guard let p = primer else { return text }
        primer = nil
        return "下面是你和用户之前的一段对话（用户从记录里打开，接着聊）：\n\n\(p)\n\n【用户接着说】\n\(text)"
    }
}

// MARK: - 接着问还是新开（阶段 4b）用到的

/// 一次 Agent 对话：卡片、会话、记录，和「接着问还是新开」要用的（最近一次喂给它的长按、最近活动、检查点）
private final class AgentThread {
    let card: AgentCard
    let session: AgentSession
    let log: ConversationLog
    /// 候选的 id：有对话记录时是记录的 id（关掉后在「最近」里也认得）
    let key: String
    /// 最近一次喂给它的长按（首问、接着问）：判断下一次长按是不是同一件事时比应用、窗口
    var scene: AppContext?
    /// 最近一次发问 / 收到 Agent 的东西（用户碰卡片另算：card.lastTouched）
    var lastActive = Date()
    /// 这一轮是从别的窗口长按接进来的：「改成新对话」截回这里（开了新的一轮、改了之前的话就作废）
    var checkpoint: RouteCheckpoint?
    /// 「改成新对话」之后，下一条发给 Agent 的话前面带的「刚才那一轮作废」（带过就清掉）
    var discardNote: String?
    /// 最近一次被接进来当插话的长按（这个对话正在跑时）：插话那行点「改成新对话」时用它另开
    var interjectedAsk: AgentAsk?
    /// 这一轮停下后要做的（「改成新对话」等 cancelled）；会话结束这一轮 / 出错 / 卡片关掉时调一次
    var afterStop: (() -> Void)?
    /// 关掉了、为接着问又在手边重新打开的：「改成新对话」后关回去
    var reopened = false
    /// 发起时 / 最近一次接着问时长按的输入框（草稿卡上「插入到 <App>」插回这里；不在输入框上长按的不换）
    var origin: TextFocus?

    init(card: AgentCard, session: AgentSession, log: ConversationLog, key: String) {
        self.card = card
        self.session = session
        self.log = log
        self.key = key
    }

    func takeDiscardNote() -> String? {
        defer { discardNote = nil }
        return discardNote
    }

    func stopped() {
        guard let f = afterStop else { return }
        afterStop = nil
        f()
    }
}

/// 一次长按交给 Agent 的：说的话（去掉了「新开一个」这类路由用语）、输入框内容、场景、长按的位置
private struct AgentAsk {
    let question: String
    let context: String?
    let scene: AppContext?
    let anchor: CGPoint
    let agent: RewriteAgent
    /// 长按落在可编辑的输入框上：那个输入框（草稿插回去）
    var origin: TextFocus? = nil
    /// AI 手势说的原话（去掉「新开一个」之类之前）；接着问进已有对话时记进语音记录。nil = 不是 AI 手势来的
    var spoken: String? = nil
    /// 接着问记下的那条 AI 手势记录（「改成新对话」时删掉）
    var record: UUID? = nil
    /// 字条上另外带的东西
    var carry = AskCarry()

    /// 再带上几处、几个附件（接在已有的后面；没有当前场景时第一处顶上）
    func adding(scenes: [AppContext], files: [String]) -> AgentAsk {
        var more = scenes
        let first = scene ?? (more.isEmpty ? nil : more.removeFirst())
        var out = AgentAsk(question: question, context: context, scene: first, anchor: anchor, agent: agent, origin: origin,
                           spoken: spoken, record: record, carry: carry)
        out.carry.extras += more
        out.carry.files += files.filter { !carry.files.contains($0) }
        return out
    }
}

/// 字条发出的一问除了第一处场景还带着的：另外指的几处、贴进来 / 截下来的图和文件
private struct AskCarry {
    var extras: [AppContext] = []
    var files: [String] = []
}

/// 接着问之前的样子：卡片上有几轮、记录里有几句用户的话（「改成新对话」截回这里），和那次长按（在原处另开）
private struct RouteCheckpoint {
    let ask: AgentAsk
    let round: Int
    let historyUser: Int
}

/// 关掉不久的对话（还在任务面板「最近」里）：5 分钟内的长按也能接着它问，在手边重新打开
private struct ClosedThread {
    let id: UUID
    let topic: String
    let lastQuestion: String
    let scene: AppContext?
    let bundleID: String?
    let closedAt: Date
}
