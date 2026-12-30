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

    /// 对话（见 AgentConversations）和卡片上的「指一处」「截一块屏幕」
    private(set) lazy var conversations = AppWiring.conversations(self)
    private(set) lazy var carry = AppWiring.carry(self)

    /// 现在用的是哪个 AI 服务（设置页在后台接着办的要认得中途换过没有）
    typealias RecordService = AIServiceStamp
    var recordService: RecordService {
        RecordService(revision: aiServiceRevision, selected: currentAIService(), effective: AIAgentSelector.effective)
    }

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
        conversations.wireStarredShelf()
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
        composer.finishScene(id, facts: s.map(AskPrompt.facts), bundleID: s?.bundleID, payload: s)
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
        let d = conversations.asks.destinations(text, scene: scene, field: field, extra: extra)
        return Composer.Route(candidates: d.candidates, starred: d.starred, running: d.running, preview: d.preview, numbered: d.numbered)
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
        case .auto, .rewrite: direct = target == nil || hasCarry ? conversations.asks.routeDecision(d.text, scene: scene, hint: nil) : nil
        }
        if let dec = direct {
            let source = target.flatMap { VoiceRouter.shared.sourceTextForAI($0) }
            Log.info("字条：→ Agent（\(agent.displayName)）· \(dec.summary)")
            conversations.asks.ask(dec, AgentAsk(question: dec.utterance, context: source?.text, scene: scene, anchor: d.anchor, agent: agent, origin: target,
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

    /// 那一点放一圈波纹、所在窗口亮一下
    func glowUnderFinger(at point: CGPoint) {
        hud.flashGlow(at: point, windowFrame: Self.appWindow(at: point)?.frame, ripple: true)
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
            let d = conversations.asks.routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ Agent（\(agent.displayName)）· \(d.summary)")
            hud.dismiss(animated: true)
            finish()
            conversations.asks.ask(d, AgentAsk(question: d.utterance, context: nil, scene: scene, anchor: anchor, agent: agent, spoken: text, carry: carry))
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
            let d = conversations.asks.routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ 一看就是在问，不等快速判断 · \(d.summary)")
            hud.dismiss(animated: true)
            conversations.asks.ask(d, AgentAsk(question: d.utterance, context: source?.text, scene: scene, anchor: anchor, agent: agent, origin: target,
                            spoken: text, carry: carry))
            return
        }
        hud.showProcessing()
        // 规则定不了去向时，同一次调用顺便判断接着哪个对话（候选给编号、主题、最后一问、应用和窗口）；
        // 是提问就不等回答正文（反正交给完整的 Agent），mode 和 route 一到就收。输入框很长时只给开头和结尾，判断出要改写再带全文问一次
        let judge = AgentRouter.candidatesToJudge(utterance: text, candidates: conversations.asks.routeCandidates(), main: conversations.asks.mainKey)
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
            let d = self.conversations.asks.routeDecision(text, scene: scene, hint: hint)
            Log.info("AI #\(sid)：接着问还是新开 → \(d.summary)")
            self.hud.dismiss(animated: true)
            // 长按落在输入框上：记下它（草稿卡上「插入到 <App>」插回这里）
            self.conversations.asks.ask(d, AgentAsk(question: d.utterance, context: source?.text, scene: scene, anchor: anchor, agent: agent, origin: target,
                                 spoken: text, carry: carry))
        }
    }

    /// 正在为这张卡片做语音追问
    private var followUpCard: AgentCard?
    /// 按住麦克风滑开时，HUD 原来的提示（滑回来恢复）
    private var heldHint: String?

    /// 为任务单独协商能力。只有通过检查的会话才能接收草稿、开卡和写入对话记录。
    func prepareTaskSession(agent: RewriteAgent, keep: Bool, completion: @escaping WorkspaceTaskConnection.Reply) {
        let selection = Settings.shared.rewriteAgent
        func ready() -> Bool {
            agent.unattendedMode != nil && WorkspaceTaskConnection.local.available()
                && Settings.shared.rewriteAgent == selection && Settings.shared.keepHistory == keep
                && AIAgentSelector.ready(agent, AIAgentSelector.detect(force: true)) && AIAgentSelector.effective == agent
        }
        guard ready() else { completion(.failure(ACPRewriteError.cancelled)); return }
        ACPRewriter.shared.startAgentSession(agent: agent, cwd: conversations.links.workDir(), keep: keep) { [weak self] result in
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
                    self.conversations.runAgent(question: "请提出以下自动任务，等我在任务卡上确认。\n" + text, context: nil, scene: nil,
                                  anchor: CGPoint(x: f.midX, y: f.minY + 120), agent: agent, preparedTask: session)
                    return true
                }, discard: { AgentConversations.discardUnusedSession(session, kept: keep) })
                completion(.success(connection))
            }
        }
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

    /// 定时任务的工具（TaskTools）按会话的 mcpKey 找发起的那个对话：确认走它卡片栏的确认卡（和 Agent 的权限请求同一条路），
    /// 场景取最近一次长按（应用、按住处的文字），用户后来才点的结果捎在下一句前面。
    /// 没人看着的会话（定时任务、后台整理自己开的）不在这里，卡片关了的也不算：nil
    func taskToolCaller(mcpKey: String) -> TaskToolCaller? {
        guard let t = conversations.thread(mcpKey: mcpKey) else { return nil }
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

    /// 自动任务这一轮的结果要接进这份对话（见 AgentConversations.holdForTaskRound）
    func holdForTaskRound(_ id: UUID) -> TaskThreadHold {
        switch conversations.holdForTaskRound(id) {
        case .free: return .free
        case .busy: return .busy
        case .released(let reopen): return .released(reopen: reopen)
        }
    }

    // MARK: 语音追问（卡片上的麦克风）

    func isFollowingUp(_ shell: AgentCardShell) -> Bool { followUpCard?.impl === shell }

    func followUpVoice(_ card: AgentCard, _ event: FollowUpVoiceEvent) {
        switch event {
        case .tap:
            // 再点一下麦克风：结束这次追问语音；已经在收尾（等识别结果）就别再开一段，免得刚说的被丢掉
            if followUpListening(card) { endFollowUpVoice(); return }
            if followUpCard === card, state == .finishing { return }
            beginFollowUpVoice(card, hold: false)
        case .hold(let down):
            Log.info("语音追问：\(down ? "按住麦克风" : "松开麦克风")")
            if down {
                // 点按开始的追问还在听：按住也当作结束
                if followUpListening(card) { endFollowUpVoice(); return }
                beginFollowUpVoice(card, hold: true)
            } else if followUpListening(card), holdMode {
                endFollowUpVoice(released: true)   // 松手：结束并发送
            }
        case .outside(let out):
            guard followUpCard === card else { return }
            if out {
                heldHint = hud.hint
                hud.setHint("松开手指取消", prominent: true)
            } else if let h = heldHint {
                hud.setHint(h)
            }
        case .cancel:
            cancelFollowUpVoice(card)
        }
    }

    private func followUpListening(_ card: AgentCard) -> Bool {
        followUpCard === card && (state == .listening || external != nil)
    }

    /// hold：按住麦克风说话，松开结束；否则说完自动结束或再点一下
    private func beginFollowUpVoice(_ card: AgentCard, hold: Bool) {
        guard conversations.acceptsFollowUp(card),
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
        conversations.deliverFollowUp(text, to: card)
        return true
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
