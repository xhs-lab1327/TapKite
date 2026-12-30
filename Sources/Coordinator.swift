// Coordinator.swift — 装配语音、AI 手势、字条、对话、指令，和它们之间的转交
// 长按 → 聆听（按住说话）→ 松手 → 识别 → 解析 → 执行 → 反馈。各段自己的事在各自的功能里：
// VoiceSession（一段语音）、AIGestureSession（AI 手势）、ComposerSession（字条）、AgentConversations / AgentAsks / AskDispatch（对话）
import Cocoa

final class Coordinator: TouchLayerDelegate {
    static let shared = Coordinator()
    var prepareAIGesture: () -> Bool = { true }
    var currentAIService: () -> RewriteAgent? = { AIAgentSelector.effective }

    private let parser = CommandParser()
    private(set) lazy var voice = VoiceSession(host: self, speech: speech, hud: self.hud)
    private(set) lazy var ai = AIGestureSession(host: self)
    /// 对话（见 AgentConversations）和卡片上的「指一处」「截一块屏幕」
    private(set) lazy var conversations = AppWiring.conversations(self)
    private(set) lazy var carry = AppWiring.carry(self)
    private(set) lazy var note = ComposerSession(host: self, desk: conversations.asks, composer: composer, hud: self.hud)
    private lazy var dispatch = AskDispatch(asks: conversations.asks, hud: hud)
    /// 听 / 收尾时接住 esc
    private(set) lazy var escapeKey = EscKeyWatch(cancellable: { [unowned self] in voice.state.cancellable }, cancel: { [unowned self] in escapePressed() })

    private var hud: HUDController { .shared }
    private var composer: Composer { .shared }
    private var speech: SpeechEngine { .shared }

    /// 没在听、没在执行（调试通道用）
    var isIdle: Bool { voice.state == .idle && ai.aiGesture == nil }
    var isBusy: Bool { voice.state != .idle }
    var isDictating: Bool { voice.isDictating }

    /// 现在用的是哪个 AI 服务（设置页在后台接着办的要认得中途换过没有）
    typealias RecordService = AIServiceStamp
    var recordService: RecordService {
        RecordService(revision: ai.aiServiceRevision, selected: currentAIService(), effective: AIAgentSelector.effective)
    }

    func setup() {
        voice.connect()
        // 手指已经松开还在听（说完自动结束、点麦克风开始的）：点别处就结束。
        // 只看其它应用收到的点击：胶囊、麦克风按钮、回答卡片上的点击各有各的用处；随航上的轻点转发给应用后也在这里
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            self?.voice.clickedElsewhere(at: e.timestamp)
        }
        note.connect()
        composer.startVoice = { [weak self] typed in self?.startComposerVoice(typed: typed) ?? false }
        composer.stopVoice = { [weak self] in self?.stopComposerVoice() }
        composer.cancelVoice = { [weak self] in
            guard let self else { return }
            if self.voice.composerVoice { self.voice.cancelSession() } else { self.composer.endVoice(text: nil) }
        }
        TouchLayer.shared.delegate = self
        conversations.wireStarredShelf()
        TouchLayer.shared.holdSessionActive = { [weak self] in self.map { $0.voice.state == .listening && $0.voice.holdMode } ?? false }
        // 长按落在应用内容区：是输入框就语音输入；不是输入框由调用方处理（手指 → 右键，笔 → 原样交还给应用）
        TouchLayer.shared.overlayContentLongPress = { [weak self] p, done in
            guard let self, Settings.shared.voiceTypingEnabled, Settings.shared.voiceTypingLongPress else { return false }
            let sid = self.voice.sessionID
            self.voice.holdRecognized()
            TextInputProbe.queue.async {
                let focus = TextInputProbe.textFocusUsingEarly(at: p)   // 按下后提前看过的直接用（pressIntent）
                DispatchQueue.main.async {
                    guard sid == self.voice.sessionID, Settings.shared.enabled else { return }
                    if let f = focus { self.voice.beginDictation(target: f, holdMode: true, at: p) }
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

    // MARK: - 手势

    func touchLayerLongPressBegan(at point: CGPoint, context: VoiceContext) {
        voice.beginSession(at: point, context: context, holdMode: true)
    }

    func touchLayerAIBegan(at point: CGPoint) { ai.touchLayerAIBegan(at: point) }

    func touchLayerLongPressEnded(at point: CGPoint) {
        // 在字条里点话筒说的那一段不靠松手结束；这时别处一次没被理会的长按松手了，不能把它结束掉
        guard !voice.composerVoice else { return }
        // 只在已经实际开始录音后，短按才表示“说完自动结束”。打字手势本来就允许松手。
        if let gesture = ai.aiGesture, !gesture.typing, gesture.stage != .active {
            ai.cancelAIGesture("已松手，未开始录音，请重新按住")
            return
        }
        voice.released()
    }

    func touchLayerLongPressCancelled() { voice.movedAway(probing: ai.aiGesture?.stage == .probing) }

    func touchLayerSwipe(_ direction: SwipeDirection, fingers: Int) {
        guard Settings.shared.enabled, voice.state == .idle else { return }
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

    func aiServiceChanged(to agent: RewriteAgent?) { ai.aiServiceChanged(to: agent) }

    /// 撤销辅助功能只收掉跨应用输入。由浮卡自己的按钮触发的追问不依赖触控层。
    func cancelGlobalInput(holdingCard: Bool) {
        escapeKey.drop()
        guard holdingCard || voice.followUpCard == nil else { return }
        if isIdle { voice.dropPending(); return }   // 尚在探测的普通输入框长按也失效
        voice.cancelSession()
    }

    /// 按了 esc：这里在主线程，事件 tap 还等着。先拦下已经排队的识别、上屏和探测回调，
    /// 清理窗口等工作留到 tap 返回后；这期间如果用户又开了一轮，不能取消新的一轮。
    private func escapePressed() {
        voice.dropPending()
        ai.dropPending()
        let sid = voice.sessionID
        DispatchQueue.main.async { [weak self] in
            guard let self, sid == self.voice.sessionID else { return }
            self.voice.cancelSession()
        }
    }

    /// 长按成立之前先准备（见 VoiceWarmup）
    private lazy var warmup = VoiceWarmup(speech: speech, idle: { [unowned self] in isIdle }, noteOpen: { [unowned self] in composer.isOpen },
                                          pressing: { TouchLayer.shared.pressInFlight })

    private func pressIntent(at p: CGPoint, _ intent: PressIntent) {
        switch intent {
        case .command: warmup.prepare(at: p, .command)
        case .text: warmup.prepare(at: p, .text)
        case .ai: warmup.prepare(at: p, .ai)
        case .any: warmup.prepare(at: p, .any)
        }
    }

    // MARK: - 说给 AI 的

    /// 手势、授权、AI 服务都准备好了才有
    func readyAIService() -> RewriteAgent? {
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess(), prepareAIGesture(), let agent = currentAIService(),
              agent == AIAgentSelector.effective else { return nil }
        return agent
    }

    /// AI 说话时点胶囊：改用打字
    var aiTypingSwitch: () -> Void {
        let token = ai.aiSceneToken
        return { [weak self] in
            guard let self, token == self.ai.aiSceneToken else { return }
            self.switchAIToTyping()
        }
    }

    /// 说给 AI 的一句拿到了：等场景取完，交给 AskDispatch 判断是改写还是提问
    func handleAI(_ text: String, target: TextFocus?, sid: Int, then: (() -> Void)? = nil, waited: Int = 0) {
        guard sid == voice.sessionID, ai.validAIGesture(), let agent = ai.aiGesture?.agent else { then?(); return }
        voice.aiProcessing()
        hud.update(transcript: text)
        // 场景还没取完（话很短、应用又卡）：最多再等 1 秒
        if ai.aiScenePending, waited < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.handleAI(text, target: target, sid: sid, then: then, waited: waited + 1)
            }
            return
        }
        let anchor = voice.aiAnchor
        let request = ai.takeRequest()
        let scene = request.scene
        // 字条发出的那句没办成：话留着，下次打开字条按 ↑ 拿回来
        let lost = { [weak self] in if request.fromComposer { self?.composer.keep(text: text) } }
        let finish = { [weak self] in
            guard let self, sid == self.voice.sessionID else { then?(); return }
            self.voice.aiFinished()
            then?()
        }
        let source = target.flatMap { VoiceRouter.shared.sourceTextForAI($0) }
        let applyRewrite = { [weak self] (out: String) in
            guard let self, let target else { return }
            finish()
            Log.info("AI #\(sid)：改写 → \(out.count) 字")
            VoiceRouter.shared.applyAIRewrite(out, source: source, target: target) { r in
                guard sid == self.voice.sessionID else { return }
                self.recordVoice(.ai, text, target: target, app: scene?.app, bundleID: scene?.bundleID, result: r.success ? "已改写" : r.message, ok: r.success)
                if !r.success { lost() }
                self.hud.showResult(r.success ? .ok("已改写 · 说「撤销」可恢复") : r)
            }
        }
        dispatch.run(AskDispatch.Spoken(text: text, field: target, fieldText: source?.text, scene: scene, carry: request.carry,
                                        forceRewrite: request.forceRewrite, anchor: anchor, agent: agent, sid: sid),
                     AskDispatch.Steps(valid: { [weak self] in self.map { sid == $0.voice.sessionID && $0.ai.validAIGesture() } ?? false },
                                       finish: finish, abandon: { then?() }, lost: lost, applyRewrite: applyRewrite))
    }

    // MARK: - 说话和字条互相转

    /// 字条里点了话筒：已经打的字留着，说的接在后面、直接显示在字条里；说完回到打字（不直接发出）
    private func startComposerVoice(typed: String) -> Bool {
        guard let agent = readyAIService() else { return false }
        // 上一句还在处理（处理中的胶囊还在）：先不说，不然会把它顶掉
        guard voice.state != .executing else { return false }
        if !isIdle { voice.invalidateSession() }
        hud.dismiss(animated: false)
        ai.beginFromNote(agent: agent)
        // 没开始（没给麦克风权限、输入法没有点按开始的快捷键…）
        guard voice.beginNoteVoice(typed: typed, at: composer.anchor) else {
            Log.info("字条：没能开始说话")
            if ai.aiGesture != nil { ai.clearAIGesture() }
            voice.aiNotStarted()
            return false
        }
        composer.setListening(true)
        Log.info("字条：改用说话\(voice.aiPrefix.isEmpty ? "" : "（已打 \(voice.aiPrefix.count) 字）")")
        return true
    }

    /// 字条里在听时又点了话筒：说完了
    private func stopComposerVoice() {
        guard voice.composerVoice else { composer.endVoice(text: nil); return }
        voice.stopListening()
    }

    /// 这一段说完不发出，话交给字条：在字条里点话筒说的 → 回到字条接着写；说话时点了胶囊 → 在胶囊的位置开一张字条
    func showAITyping(text: String) {
        if voice.composerVoice {
            voice.leaveSessionForComposer()
            composer.endVoice(text: text)
            return
        }
        guard let agent = ai.aiGesture?.agent else { voice.cancelSession(); return }
        let target = voice.dictationTarget, anchor = voice.aiAnchor
        let source: ComposerSession.ComposerSceneSource = ai.aiScenePending ? .probe(anchor) : .ready(ai.aiScene)
        let capsule = hud.capsuleFrame
        voice.leaveSessionForComposer()
        TouchLayer.shared.resetTouchState()
        hud.dismiss(animated: false)
        note.openComposer(target: target, at: anchor, agent: agent, text: text, capsule: capsule, scene: source, ripple: false)
    }

    /// AI 说话时点了胶囊：说过的话放进字条接着打，这一段不发出
    private func switchAIToTyping() {
        guard voice.aiMode, voice.state == .listening, !voice.composerVoice else { return }
        Log.info("AI #\(voice.sessionID)：改用打字")
        // 内置识别：字条马上出来，先放此刻的识别结果；最终结果回来时字条里的字还没动过，就换成最终结果
        guard let partial = voice.switchToTyping() else { return }
        showAITyping(text: partial)
        voice.finalText { [weak self] final in self?.composer.replaceText(final, ifStill: partial) }
    }

    /// 字条在输入框上发出的一句（自动 / 改写）：是改写还是提问要问快速模型。处理中的胶囊接在字条的位置上，之后和说完松手走同一条路
    func processNote(_ text: String, target: TextFocus, scene: AppContext?, carry: AskCarry, rewrite: Bool, anchor: CGPoint, agent: RewriteAgent,
                     spot: CGRect?, click: CGPoint?) {
        voice.invalidateSession()
        ai.beginFromNote(agent: agent, scene: scene, carry: carry, forceRewrite: rewrite, sent: true)
        voice.beginProcessing(target: target, anchor: anchor)
        let sid = voice.sessionID
        let who = voice.hudApp(target: target, at: anchor, ai: true)
        hud.beginProcessing(over: spot ?? CGRect(x: anchor.x - 100, y: anchor.y + 24, width: 200, height: 44),
                            title: who.title, icon: who.icon, transcript: text)
        voice.glowForAI(at: anchor, target: target)
        guard let p = click else { handleAI(text, target: target, sid: sid); return }
        TouchLayer.shared.forwardClick(at: p)   // 字条交还键盘焦点后，光标放回长按处
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.voice.sessionID else { return }
            self.handleAI(text, target: target, sid: sid)
        }
    }

    // MARK: - 说给应用的指令

    /// 执行一句文本指令（语音识别结果，或调试时手动输入）
    func execute(text: String, context explicitContext: VoiceContext? = nil) {
        if let c = explicitContext { voice.adopt(c) }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else {
            hud.showResult(.fail("没听清，再说一次"))
            voice.commandEnded()
            return
        }
        let context = voice.context
        hud.update(transcript: t)
        let cmds = parser.parse(t, context: context.kind, tabbed: context.windowTarget?.isBrowser ?? false,
                                fullScreen: context.windowTarget?.isFullScreen ?? false)
        Log.info("识别「\(t)」→ \(cmds.map { $0.summary }.joined(separator: "；"))")
        guard !cmds.isEmpty else {
            recordVoice(.command, t, target: nil, app: context.windowTarget?.appName, bundleID: context.windowTarget?.bundleID, result: "没听懂", ok: false)
            hud.showResult(.fail("没听懂：\(t)"))
            voice.commandEnded()
            return
        }
        voice.commandRunning()
        hud.showProcessing()
        let sid = voice.sessionID
        // 蓝框策略：会让窗口消失/变形的操作立即收起；布局类操作执行后跟随窗口新位置再淡出
        let effect = CommandHighlight.highlightEffect(of: cmds)
        if effect == .hide { hud.highlight(windowFrame: nil) }
        let target = context.windowTarget
        CommandExecutor.shared.execute(cmds, context: context) { [weak self] r in
            guard let self, sid == self.voice.sessionID else { return }
            Log.info("执行结果：\(r.success ? "✓" : "✗") \(r.message)")
            self.recordVoice(.command, t, target: nil, app: target?.appName, bundleID: target?.bundleID, result: r.message, ok: r.success)
            if r.success, effect == .follow, let el = target?.element {
                DispatchQueue.global(qos: .userInitiated).async {
                    let f = el.frame
                    DispatchQueue.main.async {
                        guard sid == self.voice.sessionID else { return }
                        self.hud.highlight(windowFrame: f)   // HUD 会平滑移动到新位置
                        self.hud.showResult(r)
                    }
                }
            } else {
                if effect != .keep { self.hud.highlight(windowFrame: nil) }
                self.hud.showResult(r)
            }
            self.voice.commandEnded()
        }
    }

    /// 语音记录（填进输入框的、窗口指令、AI 改写）
    private func recordVoice(_ kind: VoiceRecord.Kind, _ text: String, target: TextFocus?, app: String? = nil,
                             bundleID: String? = nil, result: String, ok: Bool) {
        let name = app ?? target.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        History.shared.addVoice(VoiceRecord(kind: kind, text: text, app: name, bundleID: target?.bundleID ?? bundleID, result: result, ok: ok))
    }

    // MARK: - 自动任务和对话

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

    /// 那一点放一圈波纹、所在窗口亮一下
    func glowUnderFinger(at point: CGPoint) {
        hud.flashGlow(at: point, windowFrame: PointedWindow.appWindow(at: point)?.frame, ripple: true)
    }

    // MARK: - 测试入口（菜单 / 设置窗口）

    /// 不用触控也能体验：在主屏中央开始桌面语音（说完自动结束）
    func testDesktop() {
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        voice.beginSession(at: CGPoint(x: f.midX, y: f.midY + 80), context: .desktop, holdMode: false)
    }

    /// 对前台窗口开始窗口语音（说完自动结束）
    func testFrontWindow() {
        let sid = voice.sessionID
        DispatchQueue.global(qos: .userInitiated).async {
            let w = WindowManager.shared.frontmostWindow()
            DispatchQueue.main.async {
                guard sid == self.voice.sessionID, Settings.shared.enabled else { return }
                guard let w else {
                    HUDController.shared.beginListening(at: CGPoint(x: 600, y: 400), context: .window, title: "窗口", icon: nil, hint: "")
                    HUDController.shared.showResult(.fail("没有找到前台窗口（需要辅助功能权限）"))
                    return
                }
                let p = CGPoint(x: w.frame.midX, y: w.frame.minY + 20)
                self.voice.beginSession(at: p, context: .window(w), holdMode: false)
            }
        }
    }

    /// 调试：直接执行文字指令
    func runTextCommand(_ text: String) {
        let sid = voice.sessionID
        let s = NSScreen.main ?? NSScreen.screens[0]
        let f = ScreenGeometry.toCG(s.visibleFrame)
        DispatchQueue.global(qos: .userInitiated).async {
            let w = WindowManager.shared.frontmostWindow()
            DispatchQueue.main.async {
                guard sid == self.voice.sessionID else { return }
                let ctx: VoiceContext = .desktop
                self.hud.beginListening(at: CGPoint(x: f.midX, y: f.midY), context: ctx.kind, title: "文字指令", icon: nil, hint: "")
                self.hud.update(transcript: text)
                _ = w
                self.execute(text: text, context: ctx)
            }
        }
    }

    /// 调试：在某点亮起 AI 手势的光环和胶囊（不录音、不按语音键），secs 秒后收起；同时记下手指下的输入框与场景判断
    func debugAIGlow(at p: CGPoint, secs: Double) {
        let w = PointedWindow.appWindow(at: p)
        Log.info("DEBUG AI 光环 (\(Int(p.x)),\(Int(p.y))) → \(w.map { "窗口 \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "无窗口 → 整屏")")
        hud.beginListening(at: p, context: .desktop, title: "调试", icon: nil, hint: "光环测试", ai: true)
        voice.glowForAI(at: p, target: nil)
        TextInputProbe.queue.async {
            let focus = TextInputProbe.textFocus(at: p)
            let scene = TextInputProbe.appContext(at: p, target: focus)
            Log.info("DEBUG AI 光环 (\(Int(p.x)),\(Int(p.y)))：输入框 \(focus?.summary ?? "无") · 场景 \(scene?.summary ?? "无")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self] in self?.hud.dismiss(animated: true) }
    }
}

// MARK: - 各功能要别处做的几样

extension Coordinator: VoiceSessionHost {
    func resetTouchState() { TouchLayer.shared.resetTouchState() }
    func forwardClick(at p: CGPoint) { TouchLayer.shared.forwardClick(at: p) }
    var holdReleaseTracked: Bool { TouchLayer.shared.holdReleaseTracked }
    func watchEscape(_ on: Bool) { escapeKey.setEscWatch(on) }
    func appWindow(at p: CGPoint) -> (frame: CGRect, pid: pid_t)? { PointedWindow.appWindow(at: p) }

    func validAIGesture() -> Bool { ai.validAIGesture() }
    func checkAIMicrophone(starting: Bool) -> Bool { ai.checkAIMicrophone(starting: starting) }
    func clearAIGesture() { ai.clearAIGesture() }
    func heardForAI(_ text: String, target: TextFocus?, sid: Int, then: (() -> Void)?) { handleAI(text, target: target, sid: sid, then: then) }

    func showNoteVoice(_ text: String) { composer.showVoice(text) }
    func cancelNoteVoice(settle: TimeInterval) { composer.endVoice(text: nil, settle: settle) }

    func acceptsFollowUp(_ card: VoiceRecipient) -> Bool { (card as? AgentCard).map { conversations.acceptsFollowUp($0) } ?? false }
    func deliverFollowUp(_ text: String, to card: VoiceRecipient) {
        if let card = card as? AgentCard { conversations.deliverFollowUp(text, to: card) }
    }
    var spokenVocabulary: [String] {
        var vocab = AppCatalog.shared.contextualStrings(limit: 70)
        vocab.append(contentsOf: CommandParser.vocabulary.prefix(30))
        return vocab
    }
    func runSpokenCommand(_ text: String) { execute(text: text) }
    func recordDictation(_ text: String, target: TextFocus, result: ExecResult) {
        recordVoice(.dictation, text, target: target, result: result.message, ok: result.success)
    }
}

extension Coordinator: AIGestureHost {
    var effectiveAIService: RewriteAgent { AIAgentSelector.effective }
    func addToOpenNote(at p: CGPoint) -> Bool {
        guard composer.isOpen else { return false }
        if !composer.isListening { note.addComposerScene(at: p) }
        return true
    }
    func replaceVoice() {
        if !isIdle { voice.invalidateSession(); hud.dismiss(animated: true) }
    }
    func aiHoldRecognized() { voice.holdRecognized() }
    func openNote(target: TextFocus?, at p: CGPoint, agent: RewriteAgent) { note.openComposer(target: target, at: p, agent: agent, scene: .probe(p)) }
    func listenForAI(target: TextFocus?, at p: CGPoint) { voice.beginDictation(target: target, holdMode: true, at: p, ai: true) }
    var isListeningForAI: Bool { voice.aiMode && voice.state == .listening }
    func aiListeningNotStarted() { voice.aiNotStarted() }
    func aiGestureCleared() { voice.aiGestureCleared() }
    func fail(_ message: String) { voice.fail(message) }
}

extension Coordinator: ComposerSessionHost {
    func windowFrame(at p: CGPoint) -> CGRect? { PointedWindow.appWindow(at: p)?.frame }
    func returnClickPoint(_ target: TextFocus?, at p: CGPoint?) -> CGPoint? { voice.returnClickPoint(target, at: p) }
    var isProcessing: Bool { voice.state == .executing }
    var voiceSession: Int { voice.sessionID }
    func dropListening() {
        if voice.state != .executing, !isIdle { voice.invalidateSession(); hud.dismiss(animated: true) }
    }
}
