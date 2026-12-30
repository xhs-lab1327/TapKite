// VoiceSession.swift — 一段语音从开始到结束：聆听（按住说话）→ 松手 → 识别 → 交出去
// 快速松手（长按触发后不到 0.6s 且还没说话）→ 切换为「说完自动结束」
// 开头和结尾不丢字：按下停了一小会儿没动就先准备（VoiceWarmup）；松手结束的多听一小段（ExternalVoice.releaseTail）。见 docs/how-it-works.md
// 说的是窗口指令、填进输入框的话、说给 AI 的话还是对卡片的追问，都是这一段；拿到文字以后交给谁由 VoiceSessionHost 办。主线程调用
import Cocoa

final class VoiceSession {
    enum State {
        case idle, listening, finishing, executing
        /// 按 esc 能取消：在听，或者说完了还在等识别 / 输入法给字
        var cancellable: Bool { self == .listening || self == .finishing }
    }
    private(set) var state: State = .idle {
        didSet { if state.cancellable != oldValue.cancellable { host.watchEscape(state.cancellable) } }
    }
    private(set) var context: VoiceContext = .desktop
    private var triggerTime: TimeInterval = 0
    private(set) var transcript = ""
    private(set) var sessionID = 0
    private(set) var holdMode = true
    private enum Mode { case command, dictation }
    private var mode: Mode = .command
    private(set) var dictationTarget: TextFocus?
    var isDictating: Bool { mode == .dictation && state != .idle }
    /// 本次语音交给 AI（改写或提问）
    private(set) var aiMode = false
    private(set) var aiAnchor: CGPoint = .zero
    /// 字条里点话筒说的那一段：已经打的字，说的接在后面
    private(set) var aiPrefix = ""
    /// 这一段说完不发出、交给字条接着写（说话时点了胶囊；或者是在字条里点话筒说的）
    private var aiVoiceToTyping = false
    /// 这一段是在字条里点话筒说的：不出胶囊，说的话直接显示在字条里
    private(set) var composerVoice = false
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
    private var lastTranscriptChange: TimeInterval = 0
    /// 最近一次长按成立的时刻（只为了在日志里写「长按成立后多久按下语音键」）
    private var holdRecognizedAt: TimeInterval = 0
    private var watchdog: Timer?
    /// 正在为这张卡片做语音追问
    private(set) var followUpCard: VoiceRecipient?
    /// 按住麦克风滑开时，HUD 原来的提示（滑回来恢复）
    private var heldHint: String?

    private unowned let host: VoiceSessionHost
    /// 用到才取：提示浮层一建就会开窗口，别提前
    private let makeHUD: () -> HUDController
    private var hud: HUDController { makeHUD() }
    private let speech: SpeechEngine

    init(host: VoiceSessionHost, speech: SpeechEngine, hud: @autoclosure @escaping () -> HUDController) {
        self.host = host
        self.speech = speech
        makeHUD = hud
    }

    /// 接上识别和音量
    func connect() {
        speech.onPartial = { [weak self] t in
            guard let self, self.state == .listening else { return }
            if t != self.transcript { self.lastTranscriptChange = ProcessInfo.processInfo.systemUptime }
            self.transcript = t
            self.hud.update(transcript: self.aiJoin(t))
            if self.composerVoice { self.host.showNoteVoice(self.aiJoin(t)) }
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
                self.host.showAITyping(text: self.aiJoin(self.transcript))
                return
            }
            if !self.transcript.isEmpty { self.finishListening(); return }
            self.fail(msg)
        }
    }

    // MARK: 别处推着走的几步

    /// 长按成立了
    func holdRecognized() { holdRecognizedAt = ProcessInfo.processInfo.systemUptime }

    /// 已经排队的识别、上屏、探测回调都不算数了
    func dropPending() { sessionID += 1 }

    /// 这次的手势收掉了：已打的字、说完交给字条的打算也不留
    func aiGestureCleared() {
        aiPrefix = ""
        aiVoiceToTyping = false
    }

    /// AI 手势没能开始听
    func aiNotStarted() { aiMode = false }

    /// 在字条里点话筒：已经打的字留着，说的接在后面，说完交回字条
    func beginNoteVoice(typed: String, at p: CGPoint?) -> Bool {
        aiPrefix = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        aiVoiceToTyping = true
        beginDictation(target: nil, holdMode: false, at: p, ai: true, resume: true)
        guard state == .listening else { return false }
        composerVoice = true
        return true
    }

    /// 说话时点了胶囊：这一段说完不发出。交给输入法的等它把字上屏（返回 nil）；内置识别返回此刻的识别结果
    func switchToTyping() -> String? {
        aiVoiceToTyping = true
        if external != nil { endExternalDictation(); return nil }   // 等输入法把字上屏，再交给字条
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 话已经交给字条了，还在收尾的识别有了最终结果再说一声（没有字就不说）
    func finalText(_ done: @escaping (String) -> Void) {
        speech.finish(timeout: 1.5) { text in
            let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !final.isEmpty else { return }
            done(final)
        }
    }

    /// 说完了 / 不说了（字条里又点了话筒）
    func stopListening() {
        if external != nil { endExternalDictation() } else if state == .listening { finishListening() }
    }

    /// 说给 AI 的话拿到了，在处理
    func aiProcessing() {
        state = .executing
        aiGestureCleared()
    }

    /// 字条在输入框上发出的一句：没有录音，直接到「在处理」
    func beginProcessing(target: TextFocus, anchor: CGPoint) {
        aiMode = true
        mode = .dictation
        dictationTarget = target
        holdMode = false
        aiAnchor = anchor
        state = .executing
    }

    /// AI 那边办完了
    func aiFinished() {
        MicBubble.shared.setListening(false)
        host.clearAIGesture()
        state = .idle; mode = .command; aiMode = false
    }

    /// 指令：换到这个窗口（或桌面）上办 / 在办 / 办完了
    func adopt(_ c: VoiceContext) { invalidateSession(); context = c }
    func commandRunning() { state = .executing }
    func commandEnded() { state = .idle }

    // MARK: 开始

    /// 麦克风按钮被点：未在听写 → 开始；正在听写 → 结束并输入
    func toggleDictationFromBubble() {
        if external != nil { endExternalDictation(); return }
        if state == .listening, mode == .dictation { finishListening(); return }
        guard state == .idle, let t = MicBubble.shared.focus ?? FocusTracker.shared.current else { return }
        beginDictation(target: t, holdMode: false, at: nil)
    }

    /// resume：在字条里点话筒说的（不出胶囊，已经打的字留着，说的接在后面、直接显示在字条里）
    func beginDictation(target: TextFocus?, holdMode: Bool, at point: CGPoint?, ai: Bool = false, resume: Bool = false,
                        followUp: VoiceRecipient? = nil) {
        guard Settings.shared.enabled, ai || Settings.shared.voiceTypingEnabled else { return }
        guard !ai || host.checkAIMicrophone(starting: false) else { return }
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
        canvasClickPoint = target.flatMap { t in t.isCanvas ? point.map { VoiceRules.clickPoint($0, in: t.frame) } : nil }
        triggerTime = ProcessInfo.processInfo.systemUptime
        lastTranscriptChange = triggerTime
        transcript = ""
        self.holdMode = holdMode
        FocusTracker.shared.clearTypingSuppression()
        if let t = target { MicBubble.shared.show(for: t); MicBubble.shared.setListening(true) }
        if !resume {
            let who = hudApp(target: target, at: point, ai: ai)
            hud.beginListening(at: anchor, context: .desktop, title: who.title, icon: who.icon,
                               hint: holdMode ? "按住说话" : "说完自动结束", ai: ai, typingSwitch: ai ? host.aiTypingSwitch : nil)
            if ai { glowForAI(at: point, target: target) }
        }
        startWatchdog()
        speech.dictationMode = true
        defer { speech.dictationMode = false }
        do {
            guard sid == sessionID, !ai || host.checkAIMicrophone(starting: true) else { return }
            try speech.start(localeID: Settings.shared.localeID, contextualStrings: [], autoEnd: !holdMode)
            Log.info("\(ai ? "AI" : "语音输入") #\(sessionID) 开始：\(target?.summary ?? "无输入框")")
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// 已有的话 + 新说的
    private func aiJoin(_ t: String) -> String { aiMode ? VoiceRules.join(aiPrefix, t) : t }

    /// 发出前点哪里把光标放回去：长按处（落在输入框外围留白时改点框里最近的位置）；
    /// 焦点输入框里有选中的文字时不点，点下去选区就没了
    func returnClickPoint(_ target: TextFocus?, at point: CGPoint?) -> CGPoint? {
        guard let t = target, let p = point else { return nil }
        let selected = t.isSameElement(as: FocusTracker.shared.current) ? t.selection?.length ?? 0 : 0
        return selected > 0 ? nil : VoiceRules.clickPoint(p, in: t.frame)
    }

    /// 胶囊里那行「应用图标 应用名 · 按住说话」的应用：输入框所在的应用；
    /// AI 没对着输入框时取手指下的窗口，桌面上就是「桌面」；在回答卡片上语音追问 / 重说是「追问」/「重说这句」
    func hudApp(target: TextFocus?, at point: CGPoint?, ai: Bool) -> (title: String, icon: NSImage?) {
        if !ai, target == nil, let card = followUpCard { return (card.isEditing ? "重说这句" : "追问", NSApp.applicationIconImage) }
        let pid = target?.pid ?? (ai ? point.flatMap { host.appWindow(at: $0)?.pid } : nil)
        if let app = pid.flatMap({ NSRunningApplication(processIdentifier: $0) }) {
            return (app.localizedName ?? "输入框", app.icon)
        }
        if ai, point != nil { return ("桌面", NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")) }
        let front = NSWorkspace.shared.frontmostApplication
        return (front?.localizedName ?? "输入框", front?.icon)
    }

    /// AI 提问时的彩虹光环：手指下的应用窗口四周亮起；桌面上（没有窗口）沿整个屏幕边缘亮起
    func glowForAI(at point: CGPoint?, target: TextFocus?) {
        let p = point ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? ScreenGeometry.toCG(NSEvent.mouseLocation)
        if let f = host.appWindow(at: p)?.frame { hud.highlight(windowFrame: f) } else { hud.glowScreen(at: p) }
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

        let vocab = host.spokenVocabulary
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
            guard !self.host.holdReleaseTracked else { return }   // 触控板 / 鼠标能确切知道什么时候松手，不用猜
            let idle = ProcessInfo.processInfo.systemUptime - self.lastTranscriptChange
            if VoiceRules.missedRelease(silent: self.transcript.isEmpty, idle: idle, dictation: self.mode == .dictation) {
                Log.info("会话 #\(sid)：\(self.transcript.isEmpty ? "8s 没有说话" : "2.5s 没有新内容")，自动结束（未收到松手）")
                t.invalidate()
                self.finishListening()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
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
        externalClickPoint = target.flatMap { t in selected > 0 ? nil : point.map { VoiceRules.clickPoint($0, in: t.frame) } }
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
            if self.composerVoice { self.host.showNoteVoice(self.aiJoin(t)) }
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
                               typingSwitch: aiMode ? host.aiTypingSwitch : nil)
            if aiMode { glowForAI(at: point, target: target) }
        }
        // 等暂存框的焦点（和刚切的输入法）生效后再按语音键
        let recognized = holdRecognizedAt
        holdRecognizedAt = 0
        let wait = ExternalVoice.keyDelay(pointer: point != nil, switchedInputSource: previous != nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            // 这期间已经取消或结束了（立刻滑开、又开了新的一次）：不再按语音键，按下去就没人松开了
            guard let self, sid == self.sessionID, self.external != nil else { return }
            let before = VoiceBar.onScreenWindowIDs()
            self.voiceBar = (sid, Set(before.keys), [])
            StagingInput.shared.focus()
            guard sid == self.sessionID, self.external != nil,
                  !self.aiMode || self.host.checkAIMicrophone(starting: true) else { return }
            shortcut.start()
            MicLevelMonitor.shared.start()
            let since = ProcessInfo.processInfo.systemUptime - recognized
            Log.info("语音输入 #\(sid) 交给「\(provider.name)」（\(trig.display)，\(trig.kindTitle)）"
                     + (recognized > 0 && since < 5 ? "，长按成立后 \(Int(since * 1000))ms 按键" : ""))
            self.timeVoiceBar(sid: sid, before: Set(before.keys), pressedAt: ProcessInfo.processInfo.systemUptime)
            // 诊断：输入法有没有响应快捷键（弹出语音条），键盘焦点在不在暂存输入框
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, sid == self.sessionID, self.voiceBar?.sid == sid else { return }
                let fresh = VoiceBar.onScreenWindowIDs().filter { before[$0.key] == nil }.values
                let owners = Set(fresh.map(\.name)).sorted()
                let barPIDs = VoiceBar.voiceBarPIDs(Array(fresh))
                self.voiceBar?.pids = barPIDs
                Log.info("语音输入 #\(sid) 诊断：\(owners.isEmpty ? "按键后没有新窗口出现（输入法可能没收到快捷键）" : "按键后新出现窗口：\(owners.joined(separator: "、"))")"
                         + "；暂存框\(StagingInput.shared.isKey ? "是" : "不是") key，前台应用=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "-")，输入法=\(ExternalVoice.currentInputSourceID() ?? "-")"
                         + VoiceBar.eventTapSummary(barPIDs))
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

    /// 输入法的语音条自己关掉了（例如用户点了一下鼠标，输入法把这次点击当成「停止」吞掉）：
    /// 立刻结束，让输入法上屏。否则要再点一次麦克风才拿到文字
    private func watchVoiceBar(pids: Set<pid_t>, before: Set<CGWindowID>, sid: Int, gone: Int = 0) {
        guard !pids.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.sessionID, self.external != nil else { return }
            if VoiceBar.voiceBarVisible(pids: pids, before: before) { self.watchVoiceBar(pids: pids, before: before, sid: sid); return }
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
            let fresh = VoiceBar.onScreenWindowIDs().filter { !before.contains($0.key) }.values
            if !VoiceBar.voiceBarPIDs(Array(fresh)).isEmpty {
                Log.info("语音输入 #\(sid)：按键后 \(Int(waited * 1000))ms 输入法的语音条出现")
            } else if waited < 2 {
                self.timeVoiceBar(sid: sid, before: before, pressedAt: pressedAt)
            }
        }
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
            host.resetTouchState()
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
            let pids = bar.pids.isEmpty ? VoiceBar.voiceBarPIDs(VoiceBar.onScreenWindowIDs().filter { !bar.before.contains($0.key) }.map(\.value)) : bar.pids
            if !pids.isEmpty { barOpen = { VoiceBar.voiceBarVisible(pids: pids, before: bar.before) } }
        }
        voiceBar = nil
        let settled: (String) -> Void = { [weak self] text in
            // 新的一段接手后，旧的回调既不能收起暂存框，也不能改输入法。
            guard let self, self.stagingOwner == sid else { return }
            StagingInput.shared.end()
            StagingInput.shared.onChange = nil
            guard sid == self.sessionID else { restore(); return }
            if self.followUpCard != nil, self.deliverFollowUp(text) { restore(); return }
            guard !self.aiMode || self.host.validAIGesture() else { restore(); return }
            let target = self.dictationTarget
            let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.aiMode, self.aiVoiceToTyping {
                restore()   // 打字用平时的输入法
                self.host.showAITyping(text: self.aiJoin(said))
                return
            }
            let t = self.aiMode ? self.aiJoin(said) : said
            guard !t.isEmpty, self.aiMode || target != nil else {
                // 没说话就松手：安静地收起，不报错
                MicBubble.shared.setListening(false)
                self.hud.dismiss(animated: true)
                if self.aiMode { self.host.clearAIGesture() }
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
                if self.aiMode { self.host.heardForAI(t, target: target, sid: sid, then: restore); return }
                guard let target else { restore(); return }
                self.route(t, target: target, sid: sid, then: restore)
            }
            guard target != nil, let p = self.externalClickPoint else { go(); return }
            self.externalClickPoint = nil
            host.forwardClick(at: p)   // 光标放回长按处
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
        guard !aiMode || host.validAIGesture() else { return }
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if aiMode, aiVoiceToTyping { host.showAITyping(text: aiJoin(said)); return }
        let t = aiMode ? aiJoin(said) : said
        guard !t.isEmpty, aiMode || dictationTarget != nil else {
            MicBubble.shared.setListening(false)
            hud.dismiss(animated: true)   // 没说话：直接收起
            if aiMode { host.clearAIGesture() }
            state = .idle; mode = .command; aiMode = false
            return
        }
        hud.update(transcript: t)
        state = .executing
        if aiMode { host.heardForAI(t, target: dictationTarget, sid: sid, then: nil); return }
        guard let p = canvasClickPoint else { route(t, target: dictationTarget!, sid: sid); return }
        canvasClickPoint = nil
        host.forwardClick(at: p)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, sid == self.sessionID, let target = self.dictationTarget else { return }
            self.route(t, target: target, sid: sid)
        }
    }

    /// 统一管道：判断是普通内容、编辑指令还是改写
    private func route(_ text: String, target: TextFocus, sid: Int, then: (() -> Void)? = nil) {
        guard sid == sessionID else { then?(); return }
        VoiceRouter.shared.handle(text, target: target) { [weak self] r in
            guard let self, sid == self.sessionID else { then?(); return }
            self.host.recordDictation(text, target: target, result: r)
            MicBubble.shared.setListening(false)
            self.hud.showResult(r)
            self.state = .idle; self.mode = .command
            then?()
        }
    }

    /// tail：麦克风再开这么久才停（松手结束时用：最后一个字往往还没说完）
    func finishListening(tail: TimeInterval = 0) {
        guard state == .listening else { return }
        watchdog?.invalidate()
        host.resetTouchState()
        state = .finishing
        if !(aiMode && aiVoiceToTyping) { hud.showProcessing() }
        let sid = sessionID
        let dictating = mode == .dictation
        speech.finish(timeout: 1.5, tail: tail) { [weak self] text in
            guard let self, sid == self.sessionID, self.state == .finishing else { return }
            if dictating { self.finishDictation(sid: sid, text: text.isEmpty ? self.transcript : text); return }
            self.host.runSpokenCommand(text.isEmpty ? self.transcript : text)
        }
    }

    // MARK: 松手 / 移开

    /// 长按松手了
    func released() {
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

    /// 手指移开了（probing：AI 手势还在看手指下是什么）
    func movedAway(probing: Bool) {
        guard !composerVoice else { return }
        guard state.cancellable || probing else { return }
        Log.info("会话 #\(sessionID)：手指移开，取消")
        cancelSession()
    }

    // MARK: 语音追问（卡片上的麦克风）

    func followUpVoice(_ card: VoiceRecipient, _ event: FollowUpVoiceEvent) {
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

    private func followUpListening(_ card: VoiceRecipient) -> Bool {
        followUpCard === card && (state == .listening || external != nil)
    }

    /// hold：按住麦克风说话，松开结束；否则说完自动结束或再点一下
    private func beginFollowUpVoice(_ card: VoiceRecipient, hold: Bool) {
        guard host.acceptsFollowUp(card),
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

    private func cancelFollowUpVoice(_ card: VoiceRecipient) {
        guard followUpCard === card else { return }
        Log.info("语音追问：取消，不发送")
        cancelSession()
    }

    @discardableResult
    private func detachFollowUp() -> VoiceRecipient? {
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
        host.deliverFollowUp(text, to: card)
        return true
    }

    // MARK: 取消

    /// 用户取消：识别 / 输入法的结果晚到也不再送出
    private func cancelByUser(_ why: String) {
        guard state.cancellable else { return }
        Log.info("会话 #\(sessionID)：\(why)，取消")
        cancelSession()
    }

    /// 手指已经松开还在听的时候点了别处：没说话就收起；说了的现在就结束，照常处理
    func clickedElsewhere(at time: TimeInterval) {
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
    func invalidateSession(keepingAIScene: Bool = false) {
        let viaIME = external != nil
        sessionID += 1
        if !keepingAIScene { host.clearAIGesture() }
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
            host.cancelNoteVoice(settle: viaIME ? 0.9 : 0)
        }
    }

    func cancelSession() {
        invalidateSession()
        host.resetTouchState()
        hud.dismiss(animated: true)
    }

    /// 语音会话到此为止、话交给字条：不取消还在收尾的识别（最终结果稍后换进字条），其余和 invalidateSession 一样
    func leaveSessionForComposer() {
        sessionID += 1
        host.clearAIGesture()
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

    func fail(_ msg: String) {
        Log.info("会话 #\(sessionID) 失败：\(msg)")
        invalidateSession()
        hud.showResult(.fail(msg))
    }
}
