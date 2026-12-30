// Same file as the production methods, so the harness needs no product test hooks.
private var checks = 0
private func check(_ ok: Bool, _ name: String, line: Int = #line) {
    precondition(ok, "line \(line): \(name)")
    checks += 1
}
private func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

extension ExternalVoice {
    static func drain() { queue.sync {} }
    static func checkShortcuts() {
        // Touch the local fake's marker first. A build without the fake cannot compile.
        let modifier = VoiceTrigger(kind: .hold, keyCode: 63, flags: 0, display: "fn")
        let tap = VoiceTrigger(kind: .tap, keyCode: 8, flags: CGEventFlags([.maskControl, .maskShift]).rawValue, display: "combo")
        let twice = VoiceTrigger(kind: .doubleTap, keyCode: 58, flags: 0, display: "twice")
        let combo = ["59+", "56+", "8+", "8-", "56-", "59-"]
        let both = ["58+", "58-", "58+", "58-"]
        for (trigger, expected) in [(modifier, ["63+", "63-"]), (tap, combo + combo), (twice, both + both)] {
            CGEvent.posts = []
            let beforeTimer = Shortcut(trigger)
            check(!beforeTimer.stop(), "end before start")
            beforeTimer.start()
            drain()
            check(CGEvent.posts.isEmpty, "delayed start suppressed")

            let queued = Shortcut(trigger), resume = DispatchSemaphore(value: 0)
            queue.async { precondition(resume.wait(timeout: .now() + 2) == .success) }
            queued.start()
            check(!queued.stop(), "queued, not posted")
            resume.signal()
            drain()
            check(CGEvent.posts.isEmpty, "no queued toggle or compensating release")

            CGEvent.failure = trigger.keyCode
            let failed = Shortcut(trigger)
            failed.start()
            drain()
            check(!failed.stop() && CGEvent.posts.isEmpty, "no key down when key up creation failed")
            CGEvent.failure = nil

            let sent = Shortcut(trigger)
            let first = DispatchSemaphore(value: 0)
            CGEvent.signal = first
            sent.start()
            check(first.wait(timeout: .now() + 2) == .success, "first key posted")
            var focused = 0
            check(sent.stop { focused += 1 }, "post wins the cancellation race")
            check(!sent.stop { focused += 1 }, "stop is idempotent")
            sent.start()
            drain()
            CGEvent.signal = nil
            check(CGEvent.posts == expected && focused == 1, "finish whole start then stop once, reverse modifier release")
        }
        CGEvent.posts = []
        print("PASS: hold, combination toggle and double tap before timer, queued, failed, in progress and repeated stop")
    }
}

// The checks below read and set state by its short name; it now lives in the type that owns it.
extension AgentConversations {
    var openCards: [ObjectIdentifier: AgentThread] { get { agentCards } set { agentCards = newValue } }
}
extension Coordinator {
    private var agentCards: [ObjectIdentifier: AgentThread] {
        get { conversations.openCards }
        set { conversations.openCards = newValue }
    }
    private func handleKey(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? { escapeKey.handleKey(type, event) }
    private var state: VoiceSession.State { voice.state }
    private var sessionID: Int { voice.sessionID }
    private var holdMode: Bool { voice.holdMode }
    private var transcript: String { get { voice.transcript } set { voice.setTranscript(newValue) } }
    private var triggerTime: TimeInterval { get { voice.startedAt } set { voice.startedAt = newValue } }
    private var followUpCard: AgentCard? { voice.followUpCard as? AgentCard }
    private var speech: SpeechEngine { .shared }
    private var aiScene: AppContext? { get { ai.aiScene } set { ai.setScene(newValue) } }
    private var aiScenePending: Bool { get { ai.aiScenePending } set { ai.setScenePending(newValue) } }

    private func beginDictation(target: TextFocus?, holdMode: Bool, at: CGPoint?, ai: Bool) { voice.beginDictation(target: target, holdMode: holdMode, at: at, ai: ai) }
    private func finishListening() { voice.finishListening() }
    private func endExternalDictation() { voice.endExternalDictation() }
    private func cancelSession() { voice.cancelSession() }
    private func followUpListening(_ card: AgentCard) -> Bool { voice.listens(to: card) }
    private func beginFollowUpVoice(_ card: AgentCard, hold: Bool) { voice.beginFollowUp(card, hold: hold) }
    private func endFollowUpVoice() { voice.endFollowUp() }
    private func cancelFollowUpVoice(_ card: AgentCard) { voice.cancelFollowUp(card) }
    private func submitComposer(_ draft: Composer.Draft) -> Bool { note.submitComposer(draft) }
}
extension VoiceSession {
    var startedAt: TimeInterval { get { triggerTime } set { triggerTime = newValue } }
    func setTranscript(_ text: String) { transcript = text }
    func listens(to card: AgentCard) -> Bool { followUpListening(card) }
    func beginFollowUp(_ card: AgentCard, hold: Bool) { beginFollowUpVoice(card, hold: hold) }
    func endFollowUp() { endFollowUpVoice() }
    func cancelFollowUp(_ card: AgentCard) { cancelFollowUpVoice(card) }
}
extension AIGestureSession {
    func setScene(_ scene: AppContext?) { aiScene = scene }
    func setScenePending(_ pending: Bool) { aiScenePending = pending }
    func bind(typing: Bool) {
        aiSceneToken += 1
        aiGesture = AIGesture(token: aiSceneToken, agent: AIAgentSelector.effective, revision: aiServiceRevision,
                              typing: typing, stage: typing ? .active : .waitingForMicrophone)
    }
}

extension Coordinator {
    // Existing routing tests start after the focus result and also cover a nil click point.
    private func bindAI(typing: Bool) {
        ai.bind(typing: typing)
    }

    private func listen(_ target: TextFocus = TextFocus(), at: CGPoint? = nil, ai: Bool = false) {
        if ai { bindAI(typing: false) }
        beginDictation(target: target, holdMode: true, at: at, ai: ai)
        check(state == .listening && MicBubble.shared.listening, "new session listening")
    }

    private func escape() {
        let key = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
        check(handleKey(.keyDown, key) == nil, "synthetic test Esc reaches the cancel branch")
    }

    func checkFollowUp() {
        let first = AgentCard(), next = AgentCard()
        for card in [first, next] { agentCards[ObjectIdentifier(card)] = AgentThread(card: card) }
        let router = VoiceRouter.shared
        for path in ["pause", "slide", "close", "failed", "card", "escape", "supersede"] {
            first.isClosed = false
            beginFollowUpVoice(first, hold: true)
            check(followUpListening(first) && first.listening, "card owns microphone " + path)
            endFollowUpVoice()
            let late = speech.finished!
            switch path {
            case "pause": Settings.shared.enabled = false; cancelSession(); Settings.shared.enabled = true
            case "slide": touchLayerLongPressCancelled()
            case "close": first.isClosed = true; cancelFollowUpVoice(first)
            case "card": cancelFollowUpVoice(first)
            case "failed": fail("offline failure")
            case "escape":
                escape()
                late("在 Esc 和界面清理之间返回")
                check(first.sent.isEmpty, "Esc invalidates queued speech before deferred UI cleanup")
                spin(0.01)
            default: break
            }
            if path != "supersede" {
                check(isIdle && followUpCard == nil && !first.listening, "cancel unbinds immediately " + path)
                cancelSession()
            }
            listen()
            late("迟到的追问")
            check(state == .listening && speech.running && followUpCard == nil && !first.listening, "stale card result " + path)
            check(first.sent.isEmpty, "old card cannot receive speech " + path)
            finishListening()
            speech.finished?("普通听写 " + path)
            check(router.insertions.last == "普通听写 " + path && first.sent.isEmpty, "ordinary dictation stays local")
            router.result?(.ok("done"))
            check(isIdle, "normal finish")
        }
        first.isClosed = false
        beginFollowUpVoice(first, hold: false)
        endFollowUpVoice()
        let late = speech.finished!
        beginFollowUpVoice(next, hold: false)
        cancelFollowUpVoice(first)
        late("旧卡片")
        check(followUpListening(next) && next.listening && !first.listening, "old close cannot cancel new card")
        endFollowUpVoice()
        speech.finished?("本轮追问")
        check(isIdle && next.sent == ["本轮追问"] && first.sent.isEmpty, "new card receives only its own voice")
        speech.isAuthorized = false
        beginFollowUpVoice(first, hold: false)
        check(isIdle && followUpCard == nil && !first.listening, "authorization failure clears card")
        speech.isAuthorized = true
        listen()
        escape()
        listen()
        spin(0.01)
        check(state == .listening && speech.running, "deferred escape cleanup cannot cancel new session")
        cancelSession()
        print("PASS: pause, slide, close, failure, card cancellation, Esc, supersession, next card and ordinary dictation")
    }

    func checkCallbacks() {
        let router = VoiceRouter.shared, ai = ACPRewriter.shared
        listen()
        finishListening()
        speech.finished?("已交给路由")
        let routeResult = router.result!
        execute(text: "虚构窗口动作", context: .desktop)
        let commandResult = CommandExecutor.shared.result!
        listen()
        let history = Self.history, results = hud.results
        routeResult(.ok("迟到路由"))
        commandResult(.ok("迟到动作"))
        check(state == .listening && MicBubble.shared.listening, "completion cannot idle a new microphone")
        check(Self.history == history && hud.results == results, "stale completion cannot update HUD or history")

        let inserted = router.insertions
        listen(TextFocus(isCanvas: true), at: .zero)
        finishListening()
        speech.finished?("等点击返回")
        check(TouchLayer.shared.clicks == 1, "current canvas got one fake click")
        cancelSession()
        spin(0.2)
        check(isIdle && inserted == router.insertions, "cancel after click prevents pending insertion")

        listen(ai: true)
        aiScenePending = true
        finishListening()
        speech.finished?("等待场景")
        let calls = ai.calls
        cancelSession()
        listen()
        spin(0.09)
        check(state == .listening && ai.calls == calls && hud.transcript.isEmpty, "late scene retry cannot start AI")

        for stage in ["classify", "fallback", "full", "rewrite"] {
            AgentRouter.excerpt = stage == "full" ? "节选" : nil
            listen(ai: true)
            finishListening()
            speech.finished?("测试改写")
            let routed = ai.routed!
            if stage == "full" { routed(.success(.init(reply: .rewrite("")))) }
            if stage == "rewrite" { routed(.success(.init(reply: .rewrite("有效改写")))) }
            let rewrites = router.rewrites
            cancelSession()
            listen()
            switch stage {
            case "classify": routed(.success(.init(reply: .rewrite("迟到改写"))))
            case "fallback": routed(.failure(NSError(domain: "offline", code: 4)))
            case "full": ai.full!(.success(.rewrite("迟到全文")))
            default: router.result!(.ok("迟到写入结果"))
            }
            check(router.rewrites == rewrites && Self.asked.isEmpty, "no AI apply, fallback or question " + stage)
            check(state == .listening && MicBubble.shared.listening, "old AI cleanup leaves new microphone alone " + stage)
            check(Self.history == history && hud.results == results, "no stale history or feedback " + stage)
        }
        check(router.rewrites == ["有效改写"], "non-cancelled rewrite still applies once")
        // 字条里点话筒：说的话接在已打的字后面交回字条，不发出、不出胶囊
        let note = Composer.shared
        note.isOpen = true
        check(startComposerVoice(typed: "先打字") && state == .listening && note.isListening, "note microphone starts a dictation")
        touchLayerLongPressEnded(at: .zero)
        check(state == .listening && note.isListening, "an unrelated release does not end dictation inside the note")
        stopComposerVoice()
        speech.finished?("再说话")
        check(isIdle && !note.isListening && note.ended.last == "先打字再说话" && Self.asked.isEmpty && hud.processing.isEmpty,
              "note dictation returns to the note without sending")
        check(startComposerVoice(typed: "留着"), "note microphone starts again")
        cancelSession()
        check(isIdle && !note.isListening && note.ended.last == .some(nil), "cancelling note dictation keeps what was typed")
        note.isOpen = false
        // 说话时点胶囊：说过的话交给一张新字条，这一段不发出
        listen(ai: true)
        let oldSwitch = hud.typingSwitch!
        transcript = "说了一半"
        oldSwitch()
        check(isIdle && note.isOpen && note.opened.last == "说了一半" && Self.asked.isEmpty, "capsule → note carries what was said")
        speech.finished?("说了一半多")
        check(note.opened.last == "说了一半多", "the final recognition replaces untouched note text")
        note.isOpen = false
        listen(ai: true)
        oldSwitch()
        check(state == .listening && !note.isOpen, "old capsule switch does not affect a new gesture")
        cancelSession()
        let origin = VoiceContext.Window(appName: "备忘录", isBrowser: false, isFullScreen: false, element: nil, bundleID: "com.apple.Notes")
        execute(text: "窗口靠左", context: .window(origin))
        CommandExecutor.shared.result?(.ok("已靠左"))
        check(Self.sourceID == origin.bundleID, "window command keeps the application at gesture time")
        execute(text: "打开日历", context: .desktop)
        CommandExecutor.shared.result?(.ok("已打开"))
        check(Self.sourceID == nil, "desktop command does not adopt a previous or newly opened application")
        listen(ai: true)
        aiScene = AppContext(app: "访达", brief: "", summary: "", bundleID: "com.apple.finder")
        handleAI("总结", target: nil, sid: sessionID)
        check(Self.sourceID == "com.apple.finder", "AI gesture outside a text field records the scene application")
        cancelSession()
        print("PASS: delayed click, scene retry, dictation, command, AI classification, fallback, full rewrite and typing switch")
    }

    func checkExternal() {
        let settings = Settings.shared, input = StagingInput.shared, router = VoiceRouter.shared
        settings.voiceTypingProvider = "custom"
        settings.customVoiceTrigger = VoiceTrigger(kind: .tap, keyCode: 58, flags: 0, display: "fake")
        settings.customVoiceInputSource = "ime-A"
        let clicks = TouchLayer.shared.clicks
        for path in ["slide", "escape", "pause", "end"] {
            listen(at: .zero)
            switch path {
            case "slide": touchLayerLongPressCancelled()
            case "escape": escape(); spin(0.02)
            case "end": endExternalDictation()
            default: cancelSession()
            }
            check(isIdle && !input.isKey && ExternalVoice.source == "initial", "early end cleans staging immediately " + path)
            check(input.focusCount == 0 && input.completions.isEmpty, "no refocus or pending text without a post")
        }
        spin(0.35)
        ExternalVoice.drain()
        check(CGEvent.posts.isEmpty && !MicLevelMonitor.shared.running, "delayed starts cannot revive cancelled toggles")
        check(TouchLayer.shared.clicks == clicks, "early end cannot dispatch clicks")

        settings.customVoiceTrigger?.kind = .hold
        func awaitStart() {
            let until = Date().addingTimeInterval(2)
            while !MicLevelMonitor.shared.running && Date() < until { spin(0.01) }
            ExternalVoice.drain()
            check(MicLevelMonitor.shared.running && CGEvent.posts.last == "58+", "startup reached the fake event sink")
        }
        let card = AgentCard()
        agentCards[ObjectIdentifier(card)] = AgentThread(card: card)
        beginFollowUpVoice(card, hold: true)
        awaitStart()
        let oldChange = input.onChange!
        cancelSession()
        cancelSession()
        ExternalVoice.drain()
        check(CGEvent.posts == ["58+", "58-"] && !MicLevelMonitor.shared.running, "pause stops posted hold once")
        check(isIdle && !card.listening && followUpCard == nil, "external cancellation clears busy state and card")
        check(input.completions.count == 1 && input.isKey, "cancelled speech is still captured for discard")
        let cancelledText = input.completions.removeFirst()
        let inserted = router.insertions
        settings.customVoiceInputSource = "ime-B"
        listen()
        awaitStart()
        input.onChange?("本轮文字")
        oldChange("迟到片段")
        cancelledText("迟到追问")
        check(card.sent.isEmpty && router.insertions == inserted, "cancelled follow-up neither routes nor sends")
        check(input.isKey && ExternalVoice.source == "ime-B" && hud.transcript == "本轮文字", "stale staging result does not hide or switch new session")
        endExternalDictation()
        input.completions.removeFirst()("保留当前听写")
        check(router.insertions == inserted + ["保留当前听写"], "only current settled text routed")
        let oldRouteResult = router.result!

        settings.customVoiceInputSource = "ime-C"
        listen()
        awaitStart()
        oldRouteResult(.ok("已完成的上一轮"))
        check(state == .listening && MicBubble.shared.listening && ExternalVoice.source == "ime-C", "old route cannot restore over a newer input source")
        endExternalDictation()
        touchLayerLongPressCancelled()
        input.completions.removeFirst()("上一轮已松手后取消")
        check(isIdle && !input.isKey && ExternalVoice.source == "initial", "latest owner restores original input source")
        check(router.insertions == inserted + ["保留当前听写"], "cancelled finishing text discarded")

        listen(ai: true)
        awaitStart()
        endExternalDictation()
        input.completions.removeFirst()("交给 AI 改写")
        let lateAI = ACPRewriter.shared.routed!, previous = router.rewrites
        check(state == .executing && !input.isKey && ExternalVoice.source == "ime-C", "routing started after staging")
        cancelSession()
        check(isIdle && ExternalVoice.source == "initial", "cancel restores immediately without waiting for AI")

        listen(at: .zero)
        awaitStart()
        lateAI(.success(.init(reply: .rewrite("旧改写"))))
        check(ExternalVoice.source == "ime-C" && router.rewrites == previous && state == .listening, "late AI cleanup cannot touch new owner")
        endExternalDictation()
        input.completions.removeFirst()("点回后等待处理")
        check(TouchLayer.shared.clicks == clicks + 1, "current external result targets a fake field once")
        cancelSession()
        settings.voiceTypingProvider = "builtin"
        listen()
        spin(0.2)
        ExternalVoice.drain()
        check(router.insertions == inserted + ["保留当前听写"] && state == .listening, "cancel after click blocks delayed external routing")
        check(CGEvent.posts == Array(repeating: ["58+", "58-"], count: 5).flatMap { $0 }, "each actual external start stopped exactly once")
        check(input.completions.isEmpty && ExternalVoice.source == "initial" && !input.isKey, "no residual staging owner")
        cancelSession()
        print("PASS: pending external starts, follow-up cancellation, late staging and routing, input source handoff and balanced stop")
    }
    func checkGestureLifecycle() {
        let service = OfflineService(), layer = TouchLayer.shared, focus = FocusTracker.shared
        let app = OfflineApp(service)
        defer { withExtendedLifetime(app) {} }
        let a = Agent(), b = Agent(displayName: "other")
        let settings = Settings.shared, ai = ACPRewriter.shared, router = VoiceRouter.shared
        let input = StagingInput.shared, levels = MicLevelMonitor.shared
        func select(_ agent: Agent) {
            AIAgentSelector.effective = agent
            service.service = .init(agent: agent)
        }
        // Pause inside the background probe, then deliver its result after the simulated events.
        func gesture(typing: Bool = false, field: Bool = true, whileProbing: () -> Void = {}) {
            settings.aiInputMode = typing ? "typing" : "voice"
            let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
            TextInputProbe.probe = {
                entered.signal()
                precondition(resume.wait(timeout: .now() + 6) == .success)
                return field ? TextFocus() : nil
            }
            touchLayerAIBegan(at: .zero)
            check(entered.wait(timeout: .now() + 1) == .success, "background focus probe reached")
            whileProbing()
            resume.signal()
            TextInputProbe.queue.sync {}
            spin(0.025)
            TextInputProbe.queue.sync {}
            spin(0.025)
        }

        AX.isTrusted = false
        app.poll()
        touchLayerAIBegan(at: .zero)
        check(isIdle && !layer.running && !focus.isRunning && layer.starts == 0, "untrusted launch has no global layer, bubble or AI")
        AX.isTrusted = true
        NSEvent.pressedMouseButtons = 1
        app.poll()
        check(layer.starts == 0 && !focus.isRunning, "granting click finishes before global gestures can start")
        NSEvent.pressedMouseButtons = 0
        layer.reenter = { app.poll() }
        app.poll()
        layer.reenter = nil
        app.poll()
        check(layer.starts == 1 && layer.running && focus.isRunning, "trust polling is idempotent and reentrancy-safe")
        settings.voiceTypingBubble = false
        app.poll()
        check(layer.running && !focus.isRunning, "bubble setting is independent of the gesture layer")
        settings.voiceTypingBubble = true
        app.poll()
        let starts = speech.starts, calls = ai.calls, asked = Self.asked, scenes = TextInputProbe.scenes
        gesture {
            AX.isTrusted = false
            app.poll()
            AX.isTrusted = true
            app.poll()
        }
        check(isIdle && layer.stops == 1 && layer.starts == 2 && speech.starts == starts, "revoke and regrant invalidate pending focus")
        gesture(field: false) {
            settings.aiInputMode = "typing"
            touchLayerLongPressEnded(at: .zero)
        }
        check(isIdle && speech.starts == starts && !Composer.shared.isOpen && hud.results.last?.contains("已松手") == true,
              "early release uses original voice mode even if preferences change")
        gesture { touchLayerLongPressCancelled() }
        check(isIdle && speech.starts == starts, "cancel during focus ignores late callbacks")
        gesture { select(b); select(a) }
        check(isIdle && speech.starts == starts && hud.results.last?.contains("AI 服务") == true, "A-B-A while probing cancels with visible feedback")
        gesture { layer.aiPointerReleased = true }
        layer.aiPointerReleased = false
        check(isIdle && speech.starts == starts, "physical release before queued event cannot open microphone")
        hud.onListening = { layer.aiPointerReleased = true }
        gesture()
        hud.onListening = nil
        layer.aiPointerReleased = false
        check(isIdle && speech.starts == starts && !MicBubble.shared.listening, "release during HUD setup is rechecked at speech.start")
        gesture { spin(3.1) }
        check(isIdle && speech.starts == starts && hud.results.last?.contains("超时") == true, "focus timeout fails closed")
        check(TextInputProbe.scenes == scenes && ai.calls == calls && Self.asked == asked, "cancelled probes capture no scene and dispatch nothing")

        gesture(typing: true) {
            settings.aiInputMode = "voice"
            touchLayerLongPressEnded(at: .zero)
        }
        let note = Composer.shared
        check(isIdle && note.isOpen && speech.starts == starts, "original typing mode opens a note without microphone and survives release")
        select(a)
        select(a)
        check(isIdle && note.isOpen, "duplicate ready publications keep the note")
        touchLayerAIBegan(at: .zero)
        check(isIdle && note.scenes == 1 && speech.starts == starts, "an AI gesture while a note is open adds that place to the note")
        let clicks = layer.clicks, questions = Self.asked.count
        var draft = Composer.Draft(text: "不可交给 B", field: TextFocus(), owner: note.owner)
        AIAgentSelector.effective = b
        check(!submitComposer(draft) && layer.clicks == clicks && ai.calls == calls && Self.asked.count == questions,
              "silent fallback cannot click or submit typed content")
        select(b)
        check(!submitComposer(draft) && note.isOpen && layer.clicks == clicks && ai.calls == calls && Self.asked.count == questions
              && hud.results.last?.contains("再按一次回车") == true, "a note written under another service is not sent silently")
        draft.owner = note.owner
        draft.field = nil
        check(submitComposer(draft) && Self.asked.last == "不可交给 B" && ai.calls == calls, "confirmed note outside a text field goes to the agent")
        draft.field = TextFocus()
        draft.destination = .rewrite
        check(submitComposer(draft) && !note.isOpen && hud.processing.last == "不可交给 B" && ai.calls == calls + 1,
              "note on a text field with rewrite picked rewrites without classification")
        ai.forced?(.failure(NSError(domain: "offline", code: 5)))
        check(isIdle && note.kept.last == "不可交给 B", "a failed rewrite keeps the typed text for the next note")
        note.isOpen = false
        Self.asked = asked   // 后面的检查还要拿这两个数当「什么都没发出去」的基线
        ai.calls = calls
        select(a)
        gesture(field: false)
        touchLayerLongPressEnded(at: .zero)
        select(a)
        check(speech.starts == starts + 1 && speech.running && speech.autoEnd && !holdMode,
              "short release after actual start still enables auto-end, same service remains active")
        finishListening()
        let lateSpeech = speech.finished!
        select(b)
        select(a)
        lateSpeech("旧问题")
        check(isIdle && Self.asked == asked && ai.calls == calls && !speech.running, "A-B-A during recognition cannot ask a question")
        gesture()
        finishListening()
        service.service = .init(phase: .checking, agent: a)
        select(a)
        speech.finished?("旧指令")
        check(isIdle && ai.calls == calls, "same backend going unavailable invalidates the pending recording")
        AgentRouter.excerpt = "节选"
        let rewrites = router.rewrites
        gesture()
        finishListening()
        speech.finished?("第一次")
        check(ai.calls == calls + 1, "unchanged service can classify")
        AIAgentSelector.effective = b
        ai.routed?(.success(.init(reply: .rewrite(""))))
        check(isIdle && ai.calls == calls + 1 && router.rewrites == rewrites, "changed effective agent prevents full text submission")
        select(a)
        gesture()
        finishListening()
        speech.finished?("第二次")
        ai.routed?(.success(.init(reply: .rewrite(""))))
        check(ai.calls == calls + 3, "full rewrite requested on unchanged service")
        select(b)
        select(a)
        ai.full?(.success(.rewrite("过期改写")))
        check(isIdle && router.rewrites == rewrites, "A-B-A before full result prevents stale write")
        AgentRouter.excerpt = nil

        settings.voiceTypingProvider = "custom"
        let posted = CGEvent.posts, levelStarts = levels.starts
        gesture()
        check(input.isKey && !levels.running, "external shortcut awaiting focus")
        touchLayerLongPressEnded(at: .zero)
        spin(0.34)
        ExternalVoice.drain()
        check(isIdle && !input.isKey && ExternalVoice.source == "initial" && CGEvent.posts == posted && levels.starts == levelStarts,
              "release during staging posts no shortcut, starts no microphone, restores input")
        gesture()
        layer.aiPointerReleased = true
        spin(0.34)
        layer.aiPointerReleased = false
        ExternalVoice.drain()
        check(isIdle && !input.isKey && ExternalVoice.source == "initial" && CGEvent.posts == posted && levels.starts == levelStarts,
              "physical release without event is rechecked at delayed shortcut.start")
        gesture()
        hud.typingSwitch?()
        touchLayerLongPressEnded(at: .zero)
        check(isIdle && Composer.shared.isOpen && !input.isKey && levels.starts == levelStarts,
              "explicit switch to typing while staging survives release")
        Composer.shared.isOpen = false
        cancelSession()
        gesture()
        spin(0.34)
        ExternalVoice.drain()
        check(levels.running && levels.starts == levelStarts + 1, "valid external listening starts once")
        endExternalDictation()
        select(b)
        select(a)
        input.completions.removeFirst()("旧的输入法上屏结果")
        ExternalVoice.drain()
        check(isIdle && !input.isKey && !levels.running && ExternalVoice.source == "initial" && layer.clicks == clicks &&
              ai.calls == calls + 3 && Self.asked == asked, "A-B-A during staging cannot send, refocus source field or leak input")
        settings.voiceTypingProvider = "builtin"
        gesture()
        AX.isTrusted = false
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
        _ = handleKey(.tapDisabledByUserInput, event)
        app.poll()
        check(isIdle && !speech.running && !focus.isRunning && !layer.running && layer.stops == 2, "tap disable promptly revokes and poll does not repeat cleanup")
        let card = AgentCard()
        agentCards[ObjectIdentifier(card)] = AgentThread(card: card)
        beginFollowUpVoice(card, hold: true)
        cancelGlobalInput(holdingCard: false)
        check(card.listening && speech.running && followUpCard === card, "native card microphone works independently of the global layer")
        cancelGlobalInput(holdingCard: true)
        check(isIdle && !card.listening && !speech.running && card.sent.isEmpty, "revocation cancels a card hold owned by the overlay")
        print("PASS: global authorization, voice/typing probe lifetime, timeout, A-B-A, service availability and delayed external start")
    }

    /// 开头：长按触发的、刚切了输入法的等够 0.3 秒再按语音键（缩短了输入法认不到暂存框，字没处上屏）；交给输入法时把提前开的麦克风关掉。
    /// 结尾：松手结束的多听一小段（内置识别晚停麦克风，输入法晚松语音键）；不是松手结束的不多听。
    func checkHeadAndTail() {
        let settings = Settings.shared, input = StagingInput.shared, levels = MicLevelMonitor.shared
        check(ExternalVoice.keyDelay(pointer: true, switchedInputSource: false) == 0.3
              && ExternalVoice.keyDelay(pointer: false, switchedInputSource: true) == 0.3,
              "a pointer hold or an input source switch waits the full 0.3s before the voice key")
        check(ExternalVoice.keyDelay(pointer: false, switchedInputSource: false) < 0.1,
              "only a start with the focus already in TapKite presses the voice key quickly")
        cancelSession()
        ExternalVoice.drain()

        settings.voiceTypingProvider = "builtin"
        listen()
        triggerTime -= 1
        transcript = "说了话"
        touchLayerLongPressEnded(at: .zero)
        check(state == .finishing && speech.tail == ExternalVoice.releaseTail, "releasing a built-in hold keeps the microphone for the tail")
        cancelSession()
        listen()
        finishListening()
        check(state == .finishing && speech.tail == 0, "ending without a release adds no tail")
        cancelSession()

        settings.voiceTypingProvider = "custom"
        settings.customVoiceTrigger = VoiceTrigger(kind: .hold, keyCode: 58, flags: 0, display: "fake")
        settings.customVoiceInputSource = ""
        let dropped = speech.warmCancels
        CGEvent.posts = []
        listen()
        check(speech.warmCancels == dropped + 1, "handing over to the input method drops the early microphone")
        spin(0.2)
        ExternalVoice.drain()
        check(levels.running && CGEvent.posts == ["58+"], "without an input source switch the key is down well before 0.3s")
        triggerTime -= 1
        let released = Date()
        touchLayerLongPressEnded(at: .zero)
        check(state == .finishing && CGEvent.posts == ["58+"], "release does not let go of the key at once")
        ExternalVoice.drain()
        check(CGEvent.posts == ["58+", "58-"] && Date().timeIntervalSince(released) >= ExternalVoice.releaseTail - 0.02,
              "the key is released after the tail")
        input.completions.removeFirst()("")
        check(isIdle && !input.isKey, "an empty result closes quietly")

        settings.customVoiceInputSource = "ime-Z"
        CGEvent.posts = []
        listen()
        spin(0.2)
        ExternalVoice.drain()
        check(CGEvent.posts.isEmpty && !levels.running, "after an input source switch the key waits longer")
        spin(0.16)
        ExternalVoice.drain()
        check(CGEvent.posts == ["58+"] && levels.running, "and goes down once the switch has settled")
        let ended = Date()
        endExternalDictation()
        ExternalVoice.drain()
        check(CGEvent.posts == ["58+", "58-"] && Date().timeIntervalSince(ended) < ExternalVoice.releaseTail - 0.05,
              "ending without a release lets go at once")
        input.completions.removeFirst()("")
        cancelSession()
        settings.voiceTypingProvider = "builtin"
        settings.customVoiceInputSource = ""
        check(isIdle && ExternalVoice.source == "initial", "input source restored")
        print("PASS: key wait for pointer holds and input source switches, early microphone handover, release tail for built-in and external")
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
ExternalVoice.checkShortcuts()
Coordinator.shared.checkFollowUp()
Coordinator.shared.checkCallbacks()
Coordinator.shared.checkExternal()
Coordinator.shared.checkGestureLifecycle()
Coordinator.shared.checkHeadAndTail()
print("TOTAL \(checks) offline coordinator checks · 0 failures")
