// SettingsWindow.swift — 原生主窗口、设置绑定及各资料库的入口。
import Cocoa
import SwiftUI
import AVFoundation
import Speech
import ServiceManagement

/// 读取系统实际状态。登录项可能等待用户批准，注册成功并不保证已经启用。
struct WorkspaceLoginItem {
    var read: () -> SMAppService.Status
    var update: (Bool) throws -> Void
    var openSettings: () -> Void

    static let system = Self(read: { SMAppService.mainApp.status }, update: { enabled in
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }, openSettings: { SMAppService.openSystemSettingsLoginItems() })

    static let offline = Self(read: { .notRegistered }, update: { _ in }, openSettings: {})
}

final class SettingsModel: ObservableObject {
    /// 离屏渲染不查询外部 AI 服务，不观察用户目录。
    let preview: Bool
    private let serviceProbe: WorkspaceServiceProbe
    var copyRecordText: (String) -> Bool
    init(preview: Bool = false, loginItem: WorkspaceLoginItem? = nil, serviceProbe: WorkspaceServiceProbe? = nil,
         taskConnection: WorkspaceTaskConnection? = nil) {
        self.serviceProbe = serviceProbe ?? (preview ? .preview : .local)
        self.taskConnection = taskConnection ?? (preview ? .preview : .local)
        self.preview = preview
        copyRecordText = preview ? { _ in false } : { copyToPasteboard($0) }
        let service = loginItem ?? (preview ? .offline : .system)
        self.loginItem = service
        loginState = service.read()
    }
    @Published var axTrusted = AX.isTrusted
    @Published var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var speechStatus = SFSpeechRecognizer.authorizationStatus()
    @Published var touchStatus = TouchLayer.shared.statusSummary

    @Published var enabled = Settings.shared.enabled { didSet { guard !preview else { return }; Settings.shared.enabled = enabled; AppController.shared.applyEnabled() } }
    @Published var desktopEnabled = Settings.shared.desktopEnabled { didSet { guard !preview else { return }; Settings.shared.desktopEnabled = desktopEnabled; TouchLayer.shared.applySettings() } }
    @Published var headerEnabled = Settings.shared.headerEnabled { didSet { guard !preview else { return }; Settings.shared.headerEnabled = headerEnabled; TouchLayer.shared.applySettings() } }
    @Published var gesturesEnabled = Settings.shared.gesturesEnabled { didSet { Settings.shared.gesturesEnabled = gesturesEnabled } }
    @Published var swipeInverted = Settings.shared.swipeInverted { didSet { Settings.shared.swipeInverted = swipeInverted } }
    @Published var voiceTyping = Settings.shared.voiceTypingEnabled { didSet { guard !preview else { return }; Settings.shared.voiceTypingEnabled = voiceTyping; AppController.shared.applyEnabled() } }
    @Published var voiceTypingBubble = Settings.shared.voiceTypingBubble { didSet { guard !preview else { return }; Settings.shared.voiceTypingBubble = voiceTypingBubble; AppController.shared.applyEnabled() } }
    @Published var provider = Settings.shared.voiceTypingProvider {
        didSet {
            if !preview { Settings.shared.voiceTypingProvider = provider }
            refreshTypingProvider()
        }
    }
    @Published private(set) var currentVoiceProvider = "内置识别"
    func refreshTypingProvider() {
        guard !preview, page == .typing, provider == "auto" else { return }
        let current = ExternalVoice.matchingCurrentInputSource()
        let value = current.id == "builtin" ? "内置识别" : current.name
        if currentVoiceProvider != value { currentVoiceProvider = value }
    }
    @Published var customTrigger = Settings.shared.customVoiceTrigger { didSet { Settings.shared.customVoiceTrigger = customTrigger } }
    @Published var customSource = Settings.shared.customVoiceInputSource { didSet { Settings.shared.customVoiceInputSource = customSource } }
    @Published var recording = false
    @Published var aiTwoFinger = Settings.shared.aiGestureTwoFinger { didSet { Settings.shared.aiGestureTwoFinger = aiTwoFinger } }
    @Published var aiTapHold = Settings.shared.aiGestureTapHold { didSet { Settings.shared.aiGestureTapHold = aiTapHold } }
    @Published var aiInputMode = Settings.shared.aiInputMode { didSet { Settings.shared.aiInputMode = aiInputMode } }
    /// 交给 AI 时是说还是打字（引导里选、设置里换；手势预览和练习跟着它演）
    var way: PracticeWay {
        get { PracticeWay(setting: aiInputMode) }
        set { if newValue.setting != aiInputMode { aiInputMode = newValue.setting } }
    }
    /// 用键盘唤起字条：off / lcmd / rcmd / ropt / rshift / rctrl / custom
    @Published var composerHotkey = Settings.shared.composerHotkey { didSet {
        guard composerHotkey != oldValue else { return }
        Settings.shared.composerHotkey = composerHotkey
        if !preview { ComposerHotkeyMonitor.shared.reload() }
    } }
    @Published var composerHotkeyCustom = Settings.shared.composerHotkeyCustom { didSet {
        Settings.shared.composerHotkeyCustom = composerHotkeyCustom
        if !preview { ComposerHotkeyMonitor.shared.reload() }
    } }
    @Published var recordingComposerHotkey = false
    @Published var voiceRouting = Settings.shared.voiceRouting { didSet { Settings.shared.voiceRouting = voiceRouting } }
    @Published var rewriteAgent = Settings.shared.rewriteAgent { didSet {
        guard rewriteAgent != oldValue else { return }
        invalidateServiceCheck()
        service = .init(agent: modelAgent, phase: .idle)
        if preview {
            refreshAgent(modelAgent, signedIn: true)
            return
        }
        Settings.shared.rewriteAgent = rewriteAgent
        if ACPRewriter.allowsAutomaticInstall { warmExistingService() }
        else {
            AIAgentSelector.fallbackOverride = nil
            ACPRewriter.shared.stopUnused(keep: AIAgentSelector.effective)
            refreshAgent()
        }
        guard ACPRewriter.allowsAutomaticInstall else { return }
        // 切到一个还没有模型列表的后端：马上去问（平时启动后已经问好了）
        if let a = RewriteAgent(rawValue: rewriteAgent), a.direct != nil, ACPOptionStore.catalog(for: a).models.isEmpty {
            ACPRewriter.shared.learnDirectOptions(maxAge: 0, agents: [a])
        }
    } }
    @Published var agentPermission = Settings.shared.agentPermission { didSet { Settings.shared.agentPermission = agentPermission; Log.info("设置：Agent 权限 → \(agentPermission)") } }
    @Published var agentNotes = Settings.shared.agentNotes { didSet { Settings.shared.agentNotes = agentNotes } }
    @Published var dreamEnabled = Settings.shared.dreamEnabled { didSet { Settings.shared.dreamEnabled = dreamEnabled } }
    @Published var dreamHour = Settings.shared.dreamHour { didSet { Settings.shared.dreamHour = dreamHour } }
    @Published var dreamInbox = Settings.shared.dreamInbox { didSet { Settings.shared.dreamInbox = dreamInbox } }
    @Published var tasksAutoRun = Settings.shared.tasksAutoRun { didSet {
        guard tasksAutoRun != oldValue else { return }
        Settings.shared.tasksAutoRun = tasksAutoRun
        TaskScheduler.shared.autoRunChanged()
    } }
    @Published var cardFade = Settings.shared.aiCardFadeMinutes { didSet { Settings.shared.aiCardFadeMinutes = cardFade } }
    @Published var cardArchive = Settings.shared.aiCardArchiveMinutes { didSet { Settings.shared.aiCardArchiveMinutes = cardArchive } }
    @Published var cardRailSide = Settings.shared.aiCardRailSide { didSet { Settings.shared.aiCardRailSide = cardRailSide } }
    @Published private(set) var service = WorkspaceService(agent: .codex, phase: .idle)
    private var serviceRevision = 0
    private(set) var warmDeadline: Date?
    private var cancelPreparation: (() -> Void)?
    var agentInfo: String { service.hint }
    var agentReady: Bool { service.phase == .ready }
    var preparingService: Bool { service.phase == .preparing }
    var preparationFailed: Bool { service.phase == .failed }
    var serviceStarting: Bool { service.phase == .warming || service.phase == .checking }
    var serviceStartFailed: Bool { failedStarts.contains(service.agent) }
    var canUseCurrentService: Bool { agentReady && !checkingService && modelAgent == service.agent }
    private var checkingService = false
    private var failedStarts = Set<RewriteAgent>()

    /// 旧安装仍可预热和自动回退。完成前绝不能用上次缓存的「就绪」放行手势。
    func warmExistingService(current: RewriteAgent? = nil) {
        guard let start = serviceProbe.warm, preview || ACPRewriter.allowsAutomaticInstall else { return }
        invalidateServiceCheck()
        let revision = serviceRevision
        warmDeadline = Date().addingTimeInterval(serviceProbe.warmTimeout)
        service = .init(agent: modelAgent, phase: .warming)
        // 超时只停止等待本轮，不在用户正在使用的服务上强制关闭进程。
        DispatchQueue.main.asyncAfter(deadline: .now() + serviceProbe.warmTimeout) { [weak self] in
            guard let self, revision == self.serviceRevision, self.service.phase == .warming else { return }
            self.invalidateServiceCheck()
            let agent = self.modelAgent
            self.failedStarts.insert(agent)
            self.service = .init(agent: agent, phase: .startFailed)
        }
        let completion: WorkspaceServiceProbe.WarmReply = { [weak self] agent, started in
            guard let self, revision == self.serviceRevision, self.service.phase == .warming else { return }
            self.warmDeadline = nil
            if started { self.failedStarts.remove(agent) } else { self.failedStarts.insert(agent) }
            self.service = .init(agent: self.modelAgent, phase: .idle)
            if self.preview { self.refreshAgent(self.modelAgent, signedIn: true) }
            else { self.refreshAgent() }
        }
        if let current, let rewarm = serviceProbe.rewarm { rewarm(current, completion) }
        else { start(completion) }
    }

    /// 自动刷新只检查本机文件。启动曾经失败时，只有主动重试并启动成功才能恢复。
    func retryService() {
        if service.phase == .startFailed { warmExistingService() }
        else if preview { refreshAgent(modelAgent, signedIn: true) }
        else { refreshAgent() }
    }

    private func finishServiceCheck(_ agent: RewriteAgent, _ result: Result<Void, Error>, installing: Bool) {
        let local = WorkspaceService.outcome(agent: agent, result: result, installing: installing)
        service = local.phase == .ready && failedStarts.contains(agent) ? .init(agent: agent, phase: .startFailed) : local
    }

    /// 用于主程序和设置页。登录只说明本机有账号，不代表运行所需的组件已经存在。
    func refreshAgent() {
        guard !preview else { return }
        let availability = AIAgentSelector.detect()
        let agent = modelAgent
        refreshAgent(agent, signedIn: AIAgentSelector.ready(agent, availability))
    }

    func refreshAgent(_ agent: RewriteAgent, signedIn: Bool) {
        if service.phase == .warming { return }
        if service.agent == agent, signedIn, service.phase == .preparing || service.phase == .startFailed || checkingService { return }
        invalidateServiceCheck()
        guard signedIn else { service = .init(agent: agent, phase: .signedOut); return }
        let revision = serviceRevision
        let retry = service.agent == agent && preparationFailed
        checkingService = true
        if !retry { service = .init(agent: agent, phase: .checking) }
        // 即使某个本机组件失去响应，也保留手动重试。晚到结果不能恢复这一轮的就绪态。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.serviceRevision == revision, self.checkingService else { return }
            self.invalidateServiceCheck()
            self.service = .init(agent: agent, phase: .blocked("本机检查超时，请重新检查。"))
        }
        serviceProbe.check(agent) { [weak self] result in
            guard let self, self.serviceRevision == revision else { return }
            self.checkingService = false
            self.finishServiceCheck(agent, result, installing: retry)
        }
    }

    func prepareService() {
        guard service.canPrepare, service.agent == modelAgent else { return }
        invalidateServiceCheck()
        let revision = serviceRevision, agent = service.agent
        service = .init(agent: agent, phase: .preparing)
        let cancel = serviceProbe.install(agent) { [weak self] result in
            guard let self, self.serviceRevision == revision, self.service.phase == .preparing else { return }
            self.cancelPreparation = nil
            self.finishServiceCheck(agent, result, installing: true)
        }
        if service.phase == .preparing, revision == serviceRevision { cancelPreparation = cancel }
    }

    private func invalidateServiceCheck() {
        cancelTaskCheck(.changed)
        if !preview, service.phase == .warming { AIAgentSelector.invalidatePrewarm() }
        warmDeadline = nil
        serviceRevision += 1
        checkingService = false
        cancelPreparation?()
        cancelPreparation = nil
    }

    func cancelServicePreparation() {
        guard service.phase == .preparing else { return }
        invalidateServiceCheck()
        service = .init(agent: service.agent, phase: .missing)
    }

    // MARK: 模型 / 推理强度（快速判断 与 Agent 各一套；空 = 默认，见 ACPModelKeys.defaultModel）

    @Published var catalogs: [RewriteAgent: ACPOptionCatalog] = [:]
    private var catalogObserver: NSObjectProtocol?

    /// 设置窗口里配哪个后端的模型：手动指定的，或自动模式下当前在用的
    var modelAgent: RewriteAgent {
        if preview { return RewriteAgent(rawValue: rewriteAgent) ?? .codex }
        return rewriteAgent == "auto" ? AIAgentSelector.effective : (RewriteAgent(rawValue: rewriteAgent) ?? AIAgentSelector.effective)
    }

    func refreshCatalogs() {
        catalogs = Dictionary(uniqueKeysWithValues: RewriteAgent.allCases.map { ($0, ACPOptionStore.catalog(for: $0)) })
        if catalogObserver == nil {
            catalogObserver = NotificationCenter.default.addObserver(forName: ACPOptionStore.changed, object: nil, queue: .main) { [weak self] _ in
                self?.refreshCatalogs()
            }
        }
    }

    private func keys(_ agent: RewriteAgent, fast: Bool) -> (model: String, effort: String) {
        fast ? ACPModelKeys.fast(agent) : ACPModelKeys.agent(agent)
    }

    private func stored(_ key: String, fast: Bool, def: String) -> String {
        let d = UserDefaults.standard
        guard let v = d.object(forKey: key) as? String else { return fast ? def : "" }
        return v.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func model(_ agent: RewriteAgent, fast: Bool) -> String {
        stored(keys(agent, fast: fast).model, fast: fast, def: ACPModelKeys.fastDefault(agent).model)
    }

    func effort(_ agent: RewriteAgent, fast: Bool) -> String {
        stored(keys(agent, fast: fast).effort, fast: fast, def: ACPModelKeys.fastDefault(agent).effort)
    }

    func modelBinding(_ agent: RewriteAgent, fast: Bool) -> Binding<String> {
        Binding(get: { self.model(agent, fast: fast) }, set: { v in
            guard v != self.model(agent, fast: fast) else { return }
            self.objectWillChange.send()
            UserDefaults.standard.set(v, forKey: self.keys(agent, fast: fast).model)
            // 新模型不支持原来的强度 → 改回跟随
            let e = self.effort(agent, fast: fast)
            if !e.isEmpty, !self.effortChoices(agent, fast: fast, model: v, current: "").contains(e) {
                UserDefaults.standard.set("", forKey: self.keys(agent, fast: fast).effort)
            }
            self.applied(agent, fast: fast)
        })
    }

    func effortBinding(_ agent: RewriteAgent, fast: Bool) -> Binding<String> {
        Binding(get: { self.effort(agent, fast: fast) }, set: { v in
            guard v != self.effort(agent, fast: fast) else { return }
            self.objectWillChange.send()
            UserDefaults.standard.set(v, forKey: self.keys(agent, fast: fast).effort)
            self.applied(agent, fast: fast)
        })
    }

    /// 菜单栏菜单里直接选
    func setModel(_ agent: RewriteAgent, fast: Bool, _ v: String) { modelBinding(agent, fast: fast).wrappedValue = v }
    func setEffort(_ agent: RewriteAgent, fast: Bool, _ v: String) { effortBinding(agent, fast: fast).wrappedValue = v }

    /// 快速判断用的是预先建好的备用 session：配置变了就按新配置重建（Agent 每次提问新建会话，下次自动生效）
    private func applied(_ agent: RewriteAgent, fast: Bool) {
        if !preview {
            Log.info("设置：\(agent.displayName) \(fast ? "快速判断" : "Agent") → \(modelSummary(agent, fast: fast))")
        }
        if fast, agent == modelAgent { warmExistingService(current: agent) }
    }

    /// 模型列表：Claude 的「default」与「跟随」等价，不重复列出；当前值不在列表里也保留
    func modelChoices(_ agent: RewriteAgent, current: String) -> [ACPChoice] {
        var list = (catalogs[agent] ?? ACPOptionStore.catalog(for: agent)).models.filter { !(agent == .claude && $0.value == "default") }
        if !current.isEmpty, !list.contains(where: { $0.value == current }) { list.append(ACPChoice(value: current, name: current, detail: nil)) }
        return list
    }

    /// model 为空（选「默认」）时按默认实际用的模型列出
    func effortChoices(_ agent: RewriteAgent, fast: Bool, model: String, current: String) -> [String] {
        let cat = catalogs[agent] ?? ACPOptionStore.catalog(for: agent)
        let m = model.isEmpty ? ACPModelKeys.defaultModel(agent, fast: fast, in: cat) : model
        var list = cat.efforts(for: m).map(\.value).filter { $0 != "default" }
        if !current.isEmpty, !list.contains(current) { list.append(current) }
        return list
    }

    /// 不指定模型（跟随本地配置）时实际用的模型名：Agent 会话建好时学到
    private func followName(_ agent: RewriteAgent) -> String? {
        let cat = catalogs[agent] ?? ACPOptionStore.catalog(for: agent)
        guard let f = cat.followModel, let c = cat.models.first(where: { $0.value == f }) else { return nil }
        let name = agent == .claude && f == "default" ? (c.detail ?? c.name) : c.name
        return name.components(separatedBy: " · ").first
    }

    /// 选「默认」时实际用的模型名。未指定默认模型时，显示后端的本地配置。
    private func defaultName(_ agent: RewriteAgent, fast: Bool) -> String? {
        let cat = catalogs[agent] ?? ACPOptionStore.catalog(for: agent)
        let def = ACPModelKeys.defaultModel(agent, fast: fast, in: cat)
        guard !def.isEmpty else { return followName(agent) }
        return (cat.modelName(def) ?? def).components(separatedBy: " · ").first
    }

    func defaultModelTitle(_ agent: RewriteAgent, fast: Bool) -> String {
        defaultName(agent, fast: fast).map { "默认（\($0)）" } ?? "默认"
    }

    func defaultEffortTitle(_ agent: RewriteAgent, fast: Bool) -> String {
        let level = ACPModelKeys.defaultEffort(agent, fast: fast, model: model(agent, fast: fast))
        return level.isEmpty ? "默认" : "默认（\(Self.effortTitle(level))）"
    }

    /// 菜单按钮上的摘要：模型 · 推理强度
    func modelSummary(_ agent: RewriteAgent, fast: Bool) -> String {
        let model = self.model(agent, fast: fast), stored = self.effort(agent, fast: fast)
        let effort = stored.isEmpty ? ACPModelKeys.defaultEffort(agent, fast: fast, model: model) : stored
        let cat = catalogs[agent] ?? ACPOptionStore.catalog(for: agent)
        let raw = model.isEmpty ? (defaultName(agent, fast: fast) ?? "默认模型") : (cat.modelName(model) ?? model)
        let name = raw == "gpt-6.3-astra" ? "Astra 6.3" : raw
        return effort.isEmpty ? name : "\(name) · \(effort == "none" ? "" : "推理强度")\(Self.effortTitle(effort))"
    }

    static func effortTitle(_ e: String) -> String {
        let zh = ["none": "不推理", "minimal": "最少", "low": "低", "medium": "中", "high": "高", "xhigh": "很高", "max": "最高", "ultra": "极限"]
        return zh[e] ?? e
    }
    @Published var doubleTapEnter = Settings.shared.doubleTapEnter { didSet { Settings.shared.doubleTapEnter = doubleTapEnter } }
    let recorder = HotkeyRecorder()
    lazy var inputSources: [(id: String, name: String)] = ExternalVoice.enabledInputSources()

    func record() {
        recording = true
        recorder.onCancel = { [weak self] in self?.recording = false }
        recorder.onRecorded = { [weak self] code, flags, display in
            guard let self else { return }
            let kind = self.customTrigger?.kind ?? (ExternalVoice.modifierFlag(for: code) != nil ? .hold : .tap)
            self.customTrigger = VoiceTrigger(kind: kind, keyCode: code, flags: flags, display: display)
            self.recording = false
        }
        recorder.start()
    }

    func stopRecordingShortcut() {
        recorder.stop()
        if recording { recording = false }
        if recordingComposerHotkey { recordingComposerHotkey = false }
    }

    /// 录一个唤起字条的键：单独一个修饰键 = 连按两下它；组合键原样用。不带修饰键的单个普通键会吞掉平时的输入，不收
    func recordComposerHotkey() {
        if recordingComposerHotkey { stopRecordingShortcut(); return }
        recordingComposerHotkey = true
        recorder.onCancel = { [weak self] in self?.recordingComposerHotkey = false }
        recorder.onRecorded = { [weak self] code, flags, display in
            guard let self else { return }
            self.recordingComposerHotkey = false
            guard flags != 0 || ExternalVoice.modifierFlag(for: code) != nil else { return }
            self.composerHotkeyCustom = VoiceTrigger(kind: .tap, keyCode: code, flags: flags, display: display)
            self.composerHotkey = "custom"
        }
        recorder.start()
    }

    @Published var voiceTypingLongPress = Settings.shared.voiceTypingLongPress { didSet { Settings.shared.voiceTypingLongPress = voiceTypingLongPress } }
    @Published var hideCursor = Settings.shared.hideCursorOnTouch { didSet { guard !preview else { return }; Settings.shared.hideCursorOnTouch = hideCursor; if !hideCursor { CursorHider.show() } } }
    @Published var fullscreenGestures = Settings.shared.fullscreenGestures { didSet { guard !preview else { return }; Settings.shared.fullscreenGestures = fullscreenGestures; TouchLayer.shared.applySettings() } }
    @Published var pencilLongPress = Settings.shared.pencilLongPress { didSet { guard !preview else { return }; Settings.shared.pencilLongPress = pencilLongPress; TouchLayer.shared.syncPointerLongPress() } }
    @Published var trackpadLongPress = Settings.shared.trackpadLongPress { didSet { guard !preview else { return }; Settings.shared.trackpadLongPress = trackpadLongPress; TouchLayer.shared.syncPointerLongPress() } }
    @Published var mouseLongPress = Settings.shared.mouseLongPress { didSet { guard !preview else { return }; Settings.shared.mouseLongPress = mouseLongPress; TouchLayer.shared.syncPointerLongPress() } }
    @Published var playSounds = Settings.shared.playSounds { didSet { Settings.shared.playSounds = playSounds } }
    @Published var preferOnDevice = Settings.shared.preferOnDevice { didSet { Settings.shared.preferOnDevice = preferOnDevice } }
    /// 选中的麦克风（UID），空 = 跟随系统
    @Published var microphone = Settings.shared.microphoneUID {
        didSet {
            guard !preview, microphone != oldValue else { return }
            Settings.shared.microphoneUID = microphone
            Settings.shared.microphoneName = microphones.first { $0.uid == microphone }?.name ?? ""
            SpeechEngine.shared.prewarm()
        }
    }
    @Published private(set) var microphones: [AudioInputDevice] = []
    @Published private(set) var systemMicrophone = ""
    private var microphoneObserver: AnyObject?
    /// 选中的没连接，这会儿用的是系统默认
    var microphoneMissing: Bool { !microphone.isEmpty && !microphones.contains { $0.uid == microphone } }
    var microphoneTitle: String {
        if microphone.isEmpty { return "跟随系统" }
        return microphones.first { $0.uid == microphone }?.name ?? Settings.shared.microphoneName
    }
    var microphoneNote: String? {
        if microphoneMissing, microphonesLoaded { return "没连接，先用系统默认的" }
        let builtin = provider == "builtin" || (provider == "auto" && currentVoiceProvider == "内置识别")
        return builtin ? nil : "输入法听写时，用输入法自己的设置"
    }
    private var microphonesLoaded = false
    /// 语音输入页开着时跟着设备插拔更新。系统音频偶尔会卡住，不在主线程上问
    func watchMicrophones(_ on: Bool) {
        guard !preview else { return }
        microphoneObserver = on ? AudioInputDevice.observe { [weak self] in self?.loadMicrophones() } : nil
        if on { loadMicrophones() }
    }
    private func loadMicrophones() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let all = AudioInputDevice.all(), system = AudioInputDevice.systemDefault?.name ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.microphonesLoaded = true
                self.microphones = all
                self.systemMicrophone = system
            }
        }
    }
    @Published var longPress = Settings.shared.longPressDuration { didSet { Settings.shared.longPressDuration = longPress } }
    @Published var command = ""
    @Published var keepHistory = Settings.shared.keepHistory { didSet { Settings.shared.keepHistory = keepHistory } }
    let loginItem: WorkspaceLoginItem
    @Published private var loginState: SMAppService.Status
    @Published private var loginError = false
    var loginMessage: String? {
        if loginState == .requiresApproval { return "需在系统设置中允许登录时打开" }
        if loginError { return "未能更改，请在系统设置里检查登录项" }
        return nil
    }
    var launchAtLogin: Bool {
        get { loginState == .enabled }
        set {
            refreshLoginItem()
            guard newValue != (loginState == .enabled) else { return }
            if loginState == .requiresApproval { loginItem.openSettings(); return }
            do { try loginItem.update(newValue) }
            catch { Log.info("登录项设置失败：\(error.localizedDescription)") }
            refreshLoginItem()
            loginError = (loginState == .enabled) != newValue && loginState != .requiresApproval
        }
    }
    func refreshLoginItem() {
        let state = loginItem.read()
        if state != loginState { loginState = state; loginError = false }
    }

    // MARK: 页面

    @Published var page: SettingsPage = .overview
    let taskConnection: WorkspaceTaskConnection
    @Published var taskDraft = "" {
        didSet { if oldValue != taskDraft { cancelTaskCheck(.changed) } }
    }
    @Published var composingTask = false {
        didSet { if !composingTask { cancelTaskCheck() } }
    }
    @Published var taskPhase = WorkspaceTaskPhase.editing
    var resumeTaskAfterSettings = false
    @Published var preferencesReturn: SettingsPage = .overview
    @Published var projectReturn: SettingsPage = .general
    @Published var memoryFromReport = false
    @Published var guideScene: PracticeScene = .window
    @Published var device: PracticeDevice = .trackpad
    @Published var onboarding: OnboardingProgress?
    @Published private(set) var firstWelcome = false
    @Published var connectingAI = false
    private var guideReturn: SettingsPage = .overview
    private var interruptedGuide: (page: SettingsPage, origin: SettingsPage, scene: PracticeScene, device: PracticeDevice)?
    @Published var showReportSettings = false {
        willSet { if newValue { interruptWorkspaceInput() } }
    }
    @Published var matterDraft: MatterDraft?
    var sendMatterPrompt: (String) -> Void = { Coordinator.shared.askAgent($0) }

    func previewDiscussion(_ matter: Matter) {
        guard matterDraft == nil else { return }
        interruptWorkspaceInput()
        matterDraft = MatterDraft(prompt: DailyDisplay.discussPrompt(matter, path: dailyStore.matterStore.url(matter.id).path))
    }

    func confirmMatterDraft(_ id: UUID) {
        guard let draft = matterDraft, draft.id == id else { return }
        matterDraft = nil
        sendMatterPrompt(draft.prompt)
    }

    @Published var showSearch = false {
        willSet { if newValue { interruptWorkspaceInput() } }
    }
    /// 只撤销本窗口进行中的采集。手写和已填入的日报草稿直到用户真正关窗才清空。
    func interruptWorkspaceInput() {
        if recording { stopRecordingShortcut() }
        DailyPageNavigator.shared.cancelVoice()
        NotificationCenter.default.post(name: .workspaceHidden, object: nil)
    }
    @Published var shown = 0
    @Published var appearance = WorkspaceAppearance.saved {
        didSet { appearance.apply(save: true) }
    }
    let records = WorkspaceRecordsState()
    lazy var projects: DailyAgentsModel = preview
        ? DailyAgentsModel(load: { AgentSessionsConfig() }, save: { _ in }, discover: { [] })
        : .shared
    lazy var memoryStore = MemoryStore()
    lazy var dailyStore = DailyStore(dismissed: {
        Set((MemoryDream.readState().carry ?? [:]).compactMap { k, v in
            v.dismissed != nil ? UUID(uuidString: k) : nil
        })
    })

    /// 仅切换主窗口中的内容，菜单栏、卡片链接与侧栏走同一路径。
    func navigate(_ destination: SettingsPage, fromReport: Bool = false) {
        if page == .daily && destination != page { DailyPageNavigator.shared.cancelVoice() }
        if page == .tasks && destination != .tasks { composingTask = false }
        showSearch = false
        showReportSettings = false
        matterDraft = nil
        if destination == .projects {
            projectReturn = page == .daily ? .daily : .general
        }
        if destination.isPreference && !page.isPreference { preferencesReturn = page }
        if destination == .memory { memoryFromReport = fromReport }
        if destination == .touch && ![.window, .desktop, .typing].contains(guideScene) { guideScene = .window }
        if destination == .typing { guideScene = .typing }
        if destination == .ai && ![.rewrite, .summary].contains(guideScene) { guideScene = .summary }
        page = destination
        if !destination.isPreference, resumeTaskAfterSettings {
            resumeTaskAfterSettings = false
            if destination == .tasks { beginTaskComposer() }
        }
    }

    /// 单练的返回目标在进入时冻结。临时设置导航不改变独立练习的出口。
    var practiceReturnTitle: String {
        guard onboarding?.startedInPractice == true else { return "返回" }
        return "返回" + guideReturn.title
    }

    var preferencesBackTitle: String {
        if page == .projects { return "返回" + projectReturn.title }
        if connectingAI {
            let ready = micStatus == .authorized && speechStatus == .authorized
            return onboarding?.visibleStep(voiceReady: ready) == .practice ? "返回练习" : "返回引导"
        }
        return "返回" + preferencesReturn.title
    }

    func presentGuide(practice: Bool) {
        firstWelcome = !practice && !WorkspaceLaunch.completedGuide()
        showSearch = false
        connectingAI = false
        interruptedGuide = nil
        guideReturn = practice ? page : .overview
        if !practice { guideScene = .window }
        onboarding = OnboardingProgress(start: practice ? .practice : .intro)
    }

    /// 演示和设置共享的预览参数不能改变用户离开前练到哪一步。
    func configureDuringGuide(_ destination: SettingsPage) {
        if !connectingAI {
            interruptedGuide = (page, preferencesReturn, guideScene, device)
            connectingAI = true
        }
        navigate(destination)
    }

    /// 菜单栏、Dock、历史记录和外部链接必须遵守同一套首次使用流程。
    func openWorkspace(_ destination: SettingsPage?, fromReport: Bool = false) {
        if !WorkspaceLaunch.completedGuide() {
            if onboarding == nil { presentGuide(practice: false) }
            // 允许检查设置，返回时恢复原先的引导步骤。
            if let destination, destination.isPreference { configureDuringGuide(destination) }
            else { suspendGuide() }
            return
        }
        guard let destination else { return }
        if onboarding != nil && destination.isPreference {
            configureDuringGuide(destination)
        } else {
            suspendGuide()
            onboarding = nil
            navigate(destination, fromReport: fromReport && page == .daily)
        }
    }

    func finishGuide(_ destination: SettingsPage? = nil) {
        // 从菜单栏单独练习、查看设置或关窗，不替未完成的用户开启自动整理。
        if firstWelcome {
            guard let progress = onboarding, !progress.startedInPractice,
                  micStatus == .authorized, speechStatus == .authorized,
                  progress.step == .finish else { return }
            if dreamEnabled && keepHistory { projects.prepareInitialSelection() }
            else { projects.freezeInitialSelection() }
            UserDefaults.standard.set(true, forKey: "onboarded")
        }
        firstWelcome = false
        let next = destination ?? guideReturn
        connectingAI = false
        interruptedGuide = nil
        onboarding = nil
        navigate(next)
    }

    /// 中断输入时释放录音与回答，关窗保留内存里的步骤与设备，避免重开又回到第一步。
    func suspendGuide() {
        if connectingAI, let saved = interruptedGuide {
            guideScene = saved.scene
            device = saved.device
            preferencesReturn = saved.origin
            page = saved.page
            interruptedGuide = nil
            connectingAI = false
        }
    }
    func backFromPreferences() {
        if page == .projects { navigate(projectReturn); return }
        if connectingAI { suspendGuide(); return }
        navigate(preferencesReturn)
    }

    func showConversation(_ id: UUID, in history: History) {
        let kind = history.conversation(id).map { WorkspaceRecordKind.forConversation($0) } ?? .conversations
        showRecords(kind, selection: .conversation(id))
    }

    func showRecords(_ kind: WorkspaceRecordKind, selection: WorkspaceRecordID? = nil, day: Date? = nil) {
        records.open(kind, selection: selection, day: day)
        navigate(.records)
    }

    /// 必需权限还缺几项（侧栏角标）
    var missingRequired: Int {
        [axTrusted, micStatus == .authorized, speechStatus == .authorized].filter { !$0 }.count
    }

    // MARK: AI 助手的权限（屏幕录制 / 文件夹 / 自动化）

    @Published var screenRecording = AIPermissions.screenRecording
    @Published var foldersState: AIPermissions.State = .notDetermined
    @Published var automation: [String: AIPermissions.State] = [:]
    let automationTargets = AIPermissions.automationTargets
    private var aiRefreshing = false

    /// 查询不弹窗，但读文件夹 / Apple 事件可能慢：放后台
    func refreshAIPermissions() {
        let sr = AIPermissions.screenRecording
        if sr != screenRecording { screenRecording = sr }
        guard !aiRefreshing else { return }
        aiRefreshing = true
        let targets = automationTargets
        DispatchQueue.global(qos: .utility).async {
            let folders = AIPermissions.foldersState
            let auto = Dictionary(uniqueKeysWithValues: targets.map { ($0.bundleID, AIPermissions.automation($0.bundleID, ask: false)) })
            DispatchQueue.main.async {
                self.aiRefreshing = false
                if self.foldersState != folders { self.foldersState = folders }
                // 没在运行查不到：保留上次查到的结果。没变的不写：@Published 写一次就整页重画一遍
                for (k, v) in auto where (v != .unknown || self.automation[k] == nil) && self.automation[k] != v { self.automation[k] = v }
            }
        }
    }

    func requestScreenRecording() {
        AIPermissions.requestScreenRecording()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.screenRecording = AIPermissions.screenRecording }
    }

    func requestFolders() {
        AIPermissions.requestFolders { self.foldersState = $0 }
    }

    func requestAutomation(_ t: AIPermissions.AutomationTarget) {
        AIPermissions.requestAutomation(t) { s in if s != .unknown { self.automation[t.bundleID] = s } }
    }

    /// 系统没有「允许控制所有应用」的开关，只能逐个应用问：把还没问过的一个接一个问完（每个弹一次框）。
    /// 拒绝过的系统不会再弹框，最后打开隐私设置
    @Published var requestingAllAutomation = false
    func requestAllAutomation() {
        guard !requestingAllAutomation else { return }
        let pending = automationTargets.filter { automation[$0.bundleID] != .granted }
        requestingAllAutomation = true
        func next(_ i: Int) {
            guard i < pending.count else {
                requestingAllAutomation = false
                if pending.contains(where: { automation[$0.bundleID] == .denied }) { AIPermissions.openPane("Privacy_Automation") }
                return
            }
            let t = pending[i]
            if automation[t.bundleID] == .denied { next(i + 1); return }
            AIPermissions.requestAutomation(t, openPaneIfDenied: false) { s in
                if s != .unknown { self.automation[t.bundleID] = s }
                next(i + 1)
            }
        }
        next(0)
    }

    private var timer: Timer?
    private var ticks = 0

    func startRefreshing() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopRefreshing() { timer?.invalidate(); timer = nil }

    /// 每秒一次（设置窗口看得见时）。没变的值不写回去：@Published 哪怕写的是同一个值也会让整个设置页重算、重排一遍，
    /// 以前窗口最小化着也照样每秒重排，空闲时主线程常年占着 30% 左右
    func refresh() {
        guard !preview else { return }
        ticks += 1
        if page == .permissions && ticks % 4 == 1 { refreshAIPermissions() }
        if page == .typing { refreshTypingProvider() }
        let ax = AX.isTrusted
        if ax != axTrusted { axTrusted = ax }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != micStatus { micStatus = mic }
        let sp = SFSpeechRecognizer.authorizationStatus()
        if sp != speechStatus { speechStatus = sp }
        let touch = TouchLayer.shared.statusSummary
        if touch != touchStatus { touchStatus = touch }
        if axTrusted { TouchLayer.shared.upgradePointerMonitorIfPossible() }
    }
}


/// 系统设置风格的方块图标（设置窗口里统一用强调色）
struct TintedIcon: View {
    let symbol: String
    var color: Color = DS.Color.accent
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(color == .gray ? DS.Color.text2 : color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill((color == .gray ? Color.primary : color).opacity(color == .gray ? 0.07 : 0.14)))
    }
}

/// 记忆页接进设置窗口：MemoryPage 只认记忆那几层（测试、离屏渲染能单独编），
/// 后台整理的开关和状态、要跳的页、要打开的对话、交给 Agent 的事从这里交给它（整理记录挪到了「日报」页）
struct MemoryPageHost: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var history: History
    @ObservedObject var dream = MemoryDream.shared
    private var store: MemoryStore { m.memoryStore }

    var body: some View {
        MemoryPage(store: store,
                   dream: MemoryPageDream(enabled: $m.dreamEnabled, hour: $m.dreamHour, running: dream.running,
                                          lastRun: dream.lastRun, keepHistory: m.keepHistory),
                   actions: MemoryPageActions(
                    runDream: { MemoryDream.shared.run(manual: true) },
                    openConversation: { Coordinator.shared.openConversation($0) },
                    showConversation: { m.showConversation($0, in: history) },
                    openDaily: { DailyPageNavigator.shared.openLatestDaily(); m.navigate(.daily) },
                    conversationExists: { history.conversation($0) != nil },
                    askAgent: { Coordinator.shared.askAgent($0) },
                    recordPath: { history.recordURL($0)?.path },
                    verifyHistoryDir: { history.conversationsDir?.path },
                    returnToReport: m.memoryFromReport ? { m.navigate(.daily) } : nil,
                    openReportSettings: { m.showReportSettings = true }))
            // 打开时看一眼记忆目录：手动改过的记成来源不明、提交，账本有了新的会再读一遍
            .onAppear { if !m.preview { MemorySources.shared.observe() } }
            .onChange(of: m.shown) { _, _ in
                guard !m.preview else { return }
                MemorySources.shared.observe()
                store.reload()
            }
    }
}

/// 日报页接进设置窗口：DailyPage 只认日报、事项和对话记录那几层（测试、离屏渲染能单独编），
/// 后台整理的开关和状态（和记忆页同一份）、拿记录 / 写回记录、打开对话、「接着聊这件」从这里交给它；
/// 右上角卡片上的「打开日报」「看这件」先把窗口切到这一页，再经 DailyPageNavigator 选中那一份 / 那一件（main.swift）
struct DailyPageHost: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var history: History
    @ObservedObject var dream = MemoryDream.shared
    private var store: DailyStore { m.dailyStore }
    @StateObject private var voice = WorkspaceVoiceDraft()

    var body: some View {
        DailyPage(store: store,
                  dream: DailyPageDream(enabled: m.dreamEnabled, hour: m.dreamHour, keepHistory: m.keepHistory, running: dream.running, lastRun: dream.lastRun,
                                        revision: dream.revision, manualRunStoppedForScope: dream.manualRunStoppedForScope),
                  actions: DailyPageActions(
                    runDream: { MemoryDream.shared.run(manual: true) },
                    source: DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }),
                    openConversation: { Coordinator.shared.openConversation($0) },
                    continueConversation: { Coordinator.shared.continueConversation($0) },
                    openLocal: { c, a in
                        // 卡片上的打开：和右上角的卡片一样分类（网址、文件、应用；能运行的只在访达里显示）；复制照页面的办法
                        if a.kind == .copy { DailyPageActions.defaultOpenLocal(c, a); return }
                        AgentCardShell.performOpen(AgentCardShell.classifyOpen(a.url)) { _ in }
                    },
                    discussMatter: m.previewDiscussion,
                    pendingReport: { MemoryDream.readState().pendingReport },
                    openProjectSettings: { m.navigate(.projects) },
                    beginVoice: { voice.start(deliver: $0) },
                    openReportSettings: { m.showReportSettings = true }))
            .onDisappear { voice.cancel() }
            .onReceive(NotificationCenter.default.publisher(for: .workspaceHidden)) { _ in voice.cancel() }
            // 窗口又拿出来了（关着的时候这一页还活着，不会再「出现」一次）：事项可能在别的对话里改过、日报可能新出了，重读
            .onChange(of: m.shown) { _, _ in store.reload() }
    }
}

/// 自动任务页接进设置窗口：TasksPage 只认任务那几层（测试、离屏渲染能单独编），
/// 总开关、后台整理的状态、要跳的页、要打开的对话从这里交给它
struct TasksPageHost: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var history: History
    @ObservedObject var dream = MemoryDream.shared

    var body: some View {
        TasksPage(store: .shared, scheduler: .shared, autoRun: $m.tasksAutoRun,
                  dream: TasksDisplay.Dream(enabled: m.dreamEnabled, hour: m.dreamHour, keepHistory: m.keepHistory,
                                            running: dream.running, lastRun: dream.lastRun),
                  actions: TasksPageActions(
                    openMemory: { m.navigate(.memory) },
                    openConversation: { Coordinator.shared.openConversation($0) },
                    showConversation: { m.showConversation($0, in: history) },
                    conversationExists: { history.conversation($0) != nil },
                    conversation: { history.conversation($0) },
                    startTextTask: { m.beginTaskComposer() },
                    unsupportedService: m.modelAgent.unattendedMode == nil ? m.modelAgent.displayName : nil,
                    openService: { m.navigate(.ai) }))
            .sheet(isPresented: $m.composingTask) { WorkspaceTaskComposer(m: m) }
    }
}

/// Form 里的说明文字
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct PermissionRow: View {
    enum Icon { case symbol(String), app(String) }
    let icon: Icon
    let title: String
    let detail: String
    let state: AIPermissions.State
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            iconView
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DS.Workspace.body.weight(.medium))
                Text(detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            switch state {
            case .granted:
                Label("已开启", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon).foregroundStyle(DS.Color.ok).font(.callout)
            case .denied:
                Text("已拒绝").font(.callout).foregroundStyle(DS.Color.warn)
                Button("打开系统设置", action: action).buttonStyle(.dsSecondary)
            case .notDetermined:
                Button("授权", action: action).buttonStyle(.dsSecondary)
            case .unknown:
                Button("授权", action: action).buttonStyle(.dsSecondary).help("此应用未运行，授权时会在后台打开。")
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .symbol(let s):
            TintedIcon(symbol: s, size: 28)
        case .app("com.apple.systemevents"):   // 没有图标
            TintedIcon(symbol: "gearshape.2.fill", color: .gray, size: 28)
        case .app(let bid):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 30, height: 30)
            } else {
                TintedIcon(symbol: "app.fill", color: .gray, size: 28)
            }
        }
    }
}

/// 一行：用途 ｜ 模型 · 推理强度（合在一个菜单里）
struct ModelPickerRow: View {
    @ObservedObject var m: SettingsModel
    let agent: RewriteAgent
    let fast: Bool

    var body: some View {
        let model = m.model(agent, fast: fast)
        let effort = m.effort(agent, fast: fast)
        LabeledContent {
            Menu {
                Picker("模型", selection: m.modelBinding(agent, fast: fast)) {
                    Text(m.defaultModelTitle(agent, fast: fast)).tag("")
                    ForEach(m.modelChoices(agent, current: model), id: \.value) { c in
                        Text(c.name).tag(c.value)
                    }
                }
                .pickerStyle(.inline)
                Picker("推理强度", selection: m.effortBinding(agent, fast: fast)) {
                    Text(m.defaultEffortTitle(agent, fast: fast)).tag("")
                    ForEach(m.effortChoices(agent, fast: fast, model: model, current: effort), id: \.self) { e in
                        Text(SettingsModel.effortTitle(e)).tag(e)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(m.modelSummary(agent, fast: fast))
            }
            .fixedSize()
        } label: {
            Text(fast ? "快速判断" : "回答问题")
            Text(fast ? "每次先判断是改写还是提问，小模型更快" : "联网、读文件、多步操作；越强越准，也越慢")
        }
    }
}

private let fullFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.dateFormat = "yyyy年M月d日 HH:mm"
    return f
}()

@discardableResult func copyToPasteboard(_ s: String) -> Bool {
    guard !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    NSPasteboard.general.clearContents()
    return NSPasteboard.general.setString(s, forType: .string)
}

struct ConversationDetail: View {
    let c: ConversationRecord

    var body: some View {
        let heading = WorkspaceRecord.conversation(c).title
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(heading).font(.system(size: 20, weight: .semibold)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 9) {
                        Label(c.agent, systemImage: "sparkles").fixedSize()
                        if let id = c.iconBundleID, let icon = AgentShellStyle.appIcon(id) {
                            Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit().frame(width: 18, height: 18)
                        }
                        if let app = c.app { Text(app).lineLimit(1) }
                        Spacer(minLength: 4)
                        Text(fullFormatter.string(from: c.started)).fixedSize()
                    }.font(.system(size: 13)).foregroundStyle(DS.Workspace.secondary)
                }
                if let s = c.scene, !s.isEmpty { RecordContextDisclosure(title: "提问时的场景", text: s) }
                if let f = c.fieldText, !f.isEmpty { RecordContextDisclosure(title: "当时输入框里的内容", text: f) }
                Divider()
                ForEach(Array(c.turns.enumerated()), id: \.offset) { index, t in
                    // 首问就是完整标题时由标题展示。摘要、长文和后续重复的问题原样保留。
                    if index != 0 || t.role != .user || WorkspaceRecord.turnText(t, index: index) != heading {
                        TurnView(turn: t, index: index)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

/// 记录里附带的场景、输入框内容：默认收着，点开看全文（对话详情、接着问的 AI 手势共用）
struct RecordContextDisclosure: View {
    let title: String
    let text: String

    var body: some View {
        DisclosureGroup(title) {
            Text(text).font(DS.Workspace.body).foregroundStyle(DS.Workspace.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }.font(DS.Workspace.control)
    }
}

struct TurnView: View {
    let turn: ConversationTurn
    let index: Int

    var body: some View {
        if turn.role == .user {
            HStack {
                Spacer(minLength: 60)
                Text(WorkspaceRecord.turnText(turn, index: index))
                    .font(DS.Workspace.body).lineSpacing(4).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.blue.opacity(0.10)))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                if !turn.tools.isEmpty {
                    Label("用了 \(turn.tools.count) 个工具：" + turn.tools.joined(separator: "、"), systemImage: "wrench.and.screwdriver")
                        .font(.system(size: 13)).foregroundStyle(DS.Workspace.secondary).lineLimit(2)
                }
                if !turn.text.isEmpty { MarkdownText(text: turn.text).font(DS.Workspace.body).lineSpacing(4) }
                if let e = turn.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").font(DS.Workspace.control).foregroundStyle(DS.Color.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 窗口

/// 仅供 --snapshot 及整窗测试。避免系统将屏外窗口移回桌面或捕捉到首帧缩放动画。
final class WorkspaceOffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    static func make(_ controller: NSViewController) -> NSWindow {
        let window = WorkspaceOffscreenWindow(contentViewController: controller)
        window.animationBehavior = .none
        return window
    }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    /// 菜单栏菜单也经它改设置，两边保持一致
    let model: SettingsModel
    init(model: SettingsModel = SettingsModel()) { self.model = model; super.init() }

    static func makeWindow(model: SettingsModel, history: History,
                           create: (NSViewController) -> NSWindow = { NSWindow(contentViewController: $0) }) -> NSWindow {
        let host = NSHostingController(rootView: SettingsRootView(m: model, history: history))
        host.sceneBridgingOptions = []
        host.sizingOptions = [.minSize]
        host.safeAreaRegions = []
        let w = create(host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.title = "TapKite"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 880, height: 600)
        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1060, height: 680)
        w.setContentSize(NSSize(width: min(available.width, 1060), height: min(available.height, 680)))
        return w
    }

    func show(page: SettingsPage? = nil, linkedFromReport: Bool = false) {
        if window == nil {
            let w = Self.makeWindow(model: model, history: .shared)
            w.center()
            w.setFrameAutosaveName("TapKiteWorkspace")
            w.delegate = self
            window = w
        }
        model.openWorkspace(page, fromReport: linkedFromReport)
        model.shown += 1
        model.startRefreshing()
        // 只有主窗口需要 Dock 和应用切换器。保留 LSUIElement 以免登录启动时闪现图标。
        if !model.preview && NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func showRecords(_ kind: WorkspaceRecordKind) {
        model.records.open(kind)
        show(page: .records)
    }

    /// 只接管真正落在主窗口或其表单上的触控。别的应用挡在前面时仍走原来的全局手势。
    func contains(_ point: CGPoint) -> Bool {
        guard let window, window.isVisible, !window.isMiniaturized else { return false }
        let p = ScreenGeometry.toNS(point)
        guard window.frame.contains(p) || window.attachedSheet?.frame.contains(p) == true else { return false }
        var above = 0
        for _ in 0..<16 {
            let n = NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: above)
            guard n > 0, n != above, let hit = NSApp.window(withWindowNumber: n) else { return false }
            if hit === window || hit.sheetParent === window { return true }
            guard hit is TouchSurface || hit.ignoresMouseEvents || (hit as? PointerContentWindow)?.contentHit?(point) == false else { return false }
            above = n
        }
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
        model.refreshLoginItem()
    }

    func windowDidResignKey(_ notification: Notification) { model.interruptWorkspaceInput() }
    func windowWillBeginSheet(_ notification: Notification) { model.interruptWorkspaceInput() }
    func windowWillMiniaturize(_ notification: Notification) { model.interruptWorkspaceInput() }

    func windowWillClose(_ notification: Notification) {
        // 等 AppKit 真正关窗后再退回菜单栏。最小化、被遮挡和切换桌面都保留图标。
        if !model.preview, let closing = notification.object as? NSWindow, closing === window {
            DispatchQueue.main.async { [weak closing] in
                guard let closing, !closing.isVisible, !closing.isMiniaturized else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }
        model.stopRefreshing()
        model.cancelServicePreparation()
        model.composingTask = false
        model.interruptWorkspaceInput()
        DailyPageNavigator.shared.clearDrafts()
        model.showSearch = false
        model.showReportSettings = false
        model.matterDraft = nil
        model.suspendGuide()
    }

    /// 最小化、在其他桌面或被完全遮挡时暂停权限轮询。
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let w = window else { return }
        if w.isVisible && w.occlusionState.contains(.visible) { model.startRefreshing() }
        else {
            model.interruptWorkspaceInput()
            model.stopRefreshing()
        }
    }

    /// 调试：把每个页面渲染成 PNG（示例记录只在内存里，不读写本机记录）
    static func snapshot(to dir: URL) {
        let model = SettingsModel(preview: true)
        let history = History(dir: nil)
        history.loadSamples()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = makeWindow(model: model, history: history, create: WorkspaceOffscreenWindow.make)
        guard let root = w.contentView else { return }
        let height = ProcessInfo.processInfo.environment["SNAPSHOT_HEIGHT"].flatMap(Double.init) ?? 680   // 调高看长页面的下半部分
        w.setContentSize(NSSize(width: 1060, height: height))
        if ProcessInfo.processInfo.environment["SNAPSHOT_DARK"] == "1" { w.appearance = NSAppearance(named: .darkAqua) }
        w.setFrameOrigin(NSPoint(x: -6000, y: -6000))   // 放在屏幕外，用户看不到
        w.orderBack(nil)
        // 合成后的窗口画面（含材质与 Form）；抓自己的窗口不需要屏幕录制权限
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let capture = unsafeBitCast(sym, to: Capture.self)
        for page in SettingsPage.allCases where page != .projects {
            model.navigate(page)
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            if ProcessInfo.processInfo.environment["SNAPSHOT_SCROLL"] == "bottom" {   // 看长页面的末尾
                func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollViews) }
                for sv in scrollViews(root) {
                    guard let doc = sv.documentView else { continue }
                    let y = doc.isFlipped ? max(0, doc.bounds.height - sv.contentView.bounds.height) : 0
                    sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                    sv.reflectScrolledClipView(sv.contentView)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            }
            if let img = capture(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(w.windowNumber),
                                 CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue)?.takeRetainedValue() {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(page.rawValue).png"))
            }
        }
        w.orderOut(nil)
    }
}
