// This target shadows the event and window APIs. All observed actions are RAM-only.
import Cocoa
import Combine

enum AX { static var isTrusted = true }
enum NSEvent { static var pressedMouseButtons = 0 }
enum TextInputProbe {
    static let queue = DispatchQueue(label: "offline.focus")
    static var probe: () -> TextFocus? = { TextFocus() }
    static var scenes = 0
    static func textFocus(at point: CGPoint) -> TextFocus? { probe() }
    static func textFocusUsingEarly(at point: CGPoint) -> TextFocus? { probe() }
    static func appContext(at point: CGPoint, target: TextFocus?) -> AppContext? {
        scenes += 1
        return nil
    }
    static let terminalBundleIDs: Set<String> = []
    static func focusedTextAsync(completion: @escaping (TextFocus?) -> Void) { queue.async { completion(probe()) } }
}
enum PointedWindow { static func appWindow(at p: CGPoint) -> (frame: CGRect, pid: pid_t)? { nil } }

enum EventSynth {
    static let marker: Int64 = 811
    static func isSynthetic(_ event: CGEvent) -> Bool { event.marker == marker }
}
struct CGEventSource {
    init(stateID: CGEventSourceStateID) {}
}
final class CGEvent {
    static var posts: [String] = []
    static var failure: UInt16?
    static var signal: DispatchSemaphore?
    let key: UInt16, down: Bool
    var type = CGEventType.keyDown
    var flags: CGEventFlags = []
    var timestamp: UInt64 = 0
    var marker: Int64 = 0
    init?(keyboardEventSource: CGEventSource?, virtualKey: UInt16, keyDown: Bool) {
        if Self.failure == virtualKey && !keyDown { return nil }
        key = virtualKey
        down = keyDown
    }
    func setIntegerValueField(_ field: CGEventField, value: Int64) { marker = value }
    func getIntegerValueField(_ field: CGEventField) -> Int64 { Int64(key) }
    static func tapEnable(tap: CFMachPort, enable: Bool) { fatalError("event taps disabled") }
    func post(tap: CGEventTapLocation) {
        precondition(marker == EventSynth.marker && timestamp != 0)
        Self.posts.append("\(key)" + (down ? "+" : "-"))
        Self.signal?.signal()
    }
}
enum NSWorkspace {
    struct Front { let localizedName: String }
    struct Workspace { var frontmostApplication: Front? }
    static let shared = Workspace()
}
enum Log { static func info(_ text: String) {} }
final class Settings {
    static let shared = Settings()
    var voiceTypingProvider = "builtin", customVoiceInputSource = ""
    var customVoiceTrigger: VoiceTrigger?
    var enabled = true, voiceTypingEnabled = true
    var voiceTypingBubble = true, aiInputMode = "voice"
    let localeID = "zh-CN"
}
extension ExternalVoice {
    static var source = "initial"
    static func currentInputSourceID() -> String? { source }
    @discardableResult static func selectInputSource(_ id: String) -> Bool { source = id; return true }
}
struct TextFocus {
    let frame = CGRect(x: 10, y: 10, width: 100, height: 40)
    let summary = "offline"
    var selection: NSRange?
    var isCanvas = false, isWebTerminal = false
    let bundleID: String? = nil
    func isSameElement(as: TextFocus?) -> Bool { false }
}
struct ExecResult {
    let success: Bool, message: String
    static func ok(_ text: String) -> Self { Self(success: true, message: text) }
    static func fail(_ text: String) -> Self { Self(success: false, message: text) }
}
enum VoiceContext {
    case desktop
    case window(Window)
    struct Element { let frame: CGRect }
    struct Window {
        let appName: String, isBrowser: Bool, isFullScreen: Bool
        let element: Element?
        let bundleID: String?
    }
    var windowTarget: Window? { if case .window(let w) = self { return w }; return nil }
    var kind: VoiceContext { self }
}
struct CommandParser {
    static let vocabulary: [String] = []
    struct Command { let summary: String }
    func parse(_ text: String, context: VoiceContext, tabbed: Bool, fullScreen: Bool) -> [Command] {
        [Command(summary: text)]
    }
}
final class AppCatalog {
    static let shared = AppCatalog()
    func contextualStrings(limit: Int) -> [String] { [] }
}
final class CommandExecutor {
    static let shared = CommandExecutor()
    var result: ((ExecResult) -> Void)?
    func execute(_ commands: [CommandParser.Command], context: VoiceContext, completion: @escaping (ExecResult) -> Void) {
        result = completion
    }
}
protocol TouchLayerDelegate {}
final class TouchLayer {
    static let shared = TouchLayer()
    var hasGlobalAccess: () -> Bool = { AX.isTrusted }
    var holdReleaseTracked = true
    var clicks = 0
    var running = false, aiPointerReleased = false
    var starts = 0, stops = 0
    var onAccessRevoked: ((Bool) -> Void)?
    var reenter: (() -> Void)?
    func start() {
        precondition(!running && AX.isTrusted)
        starts += 1
        reenter?()
        running = true
    }
    func stop(accessRevoked: Bool) {
        guard running else { return }
        running = false
        stops += 1
        if accessRevoked { onAccessRevoked?(false) }
    }
    func upgradePointerMonitorIfPossible() { precondition(running && AX.isTrusted) }
    func resetTouchState() {}
    func forwardClick(at point: CGPoint) { clicks += 1 }
}
final class StagingInput {
    static let shared = StagingInput()
    var onChange: ((String) -> Void)?
    var isKey = false, focusCount = 0
    var completions: [(String) -> Void] = []
    func begin(near: CGRect) { isKey = true }
    func focus() { focusCount += 1 }
    func end() { isKey = false }
    func waitForSettledText(firstTextTimeout: TimeInterval, busy: (() -> Bool)?, completion: @escaping (String) -> Void) {
        completions.append(completion)
    }
}
final class FocusTracker {
    static let shared = FocusTracker()
    let current: TextFocus? = nil
    var isRunning = false
    func start() { precondition(AX.isTrusted); isRunning = true }
    func stop() { isRunning = false }
    func clearTypingSuppression() {}
}
final class MicBubble {
    static let shared = MicBubble()
    var listening = false
    func setListening(_ value: Bool) { listening = value }
    func show(for target: TextFocus) {}
    func hide() { listening = false }
}
final class MicLevelMonitor {
    static let shared = MicLevelMonitor()
    var running = false
    var starts = 0
    func start() { running = true; starts += 1 }
    func stop() { running = false }
}
final class SpeechEngine {
    static let shared = SpeechEngine()
    var running = false, dictationMode = false, isAuthorized = true
    var finished: ((String) -> Void)?
    func cancel() { running = false }
    var starts = 0, autoEnd = false
    func start(localeID: String, contextualStrings: [String], autoEnd: Bool) throws {
        running = true
        starts += 1
        self.autoEnd = autoEnd
    }
    func setAutoEnd(_ value: Bool) { autoEnd = value }
    /// 松手结束时多听的那一小段（最近一次 finish 传进来的）
    var tail: TimeInterval = 0
    var warmCancels = 0
    func cancelWarm() { warmCancels += 1 }
    func finish(timeout: TimeInterval, tail: TimeInterval = 0, completion: @escaping (String) -> Void) {
        running = false
        self.tail = tail
        finished = completion
    }
    func requestAuthorization(_ callback: (Bool) -> Void) { callback(false) }
}
final class HUDController {
    static let shared = HUDController()
    var transcript = "", results: [String] = []
    var typingSwitch: (() -> Void)?
    var onListening: (() -> Void)?
    /// 处理中的胶囊接在字条位置上的次数（字条在输入框上发出）
    var processing: [String] = []
    var capsuleFrame: CGRect? { nil }
    func beginListening(at: CGPoint, context: VoiceContext, title: String, icon: NSImage?, hint: String,
                        ai: Bool = false, typingSwitch: (() -> Void)? = nil) {
        self.typingSwitch = typingSwitch
        transcript = ""
        onListening?()
    }
    func beginProcessing(over: CGRect, title: String, icon: NSImage?, transcript: String) {
        typingSwitch = nil
        self.transcript = transcript
        processing.append(transcript)
    }
    func flashGlow(at: CGPoint, windowFrame: CGRect?, ripple: Bool) {}
    func dismiss(animated: Bool) {}
    func setHint(_ hint: String) {}
    func showProcessing() {}
    func highlight(windowFrame: CGRect?) {}
    func update(transcript: String) { self.transcript = transcript }
    func showResult(_ result: ExecResult) { results.append(result.message) }
}
/// 字条（Composer.swift）的替身：只记被叫了什么
final class Composer {
    static let shared = Composer()
    struct Draft {
        var text: String
        var destination: ComposerDestination = .auto
        var field: Any? = nil
        var scenes: [Any] = []
        var files: [String] = []
        var anchor = CGPoint.zero
        var owner: Any? = nil
    }
    var isOpen = false, isListening = false
    var anchor = CGPoint.zero
    var capsuleFrame: CGRect? { nil }
    var owner: Any?
    /// 打开时带的字、在听时显示过的字、说完交回的字（nil = 这一段不要了）、没办成留下的字、再带上了几处
    var opened: [String] = [], voice: [String] = [], ended: [String?] = [], kept: [String] = [], scenes = 0
    func setListening(_ on: Bool) { isListening = on }
    func showVoice(_ text: String) { voice.append(text) }
    func endVoice(text: String?, settle: TimeInterval = 0) { isListening = false; ended.append(text) }
    func replaceText(_ new: String, ifStill old: String) { if opened.last == old { opened[opened.count-1] = new } }
    func keep(text: String) { kept.append(text) }
    func close(animated: Bool = true) { isOpen = false }
    func activate() {}
}
enum ComposerDestination: Equatable { case auto, new, rewrite, conversation(String) }
struct AskCarry { var extras: [AppContext] = []; var files: [String] = [] }
final class ComposerHotkeyMonitor {
    static let shared = ComposerHotkeyMonitor()
    var active = false
    func setActive(_ on: Bool) { active = on }
}
final class AgentCard: VoiceRecipient {
    var listening = false, isClosed = false, isEditing = false
    let frame = CGRect.zero
    var sent: [String] = []
    func setListening(_ value: Bool) { listening = value }
    func handleLocalCommand(_ text: String) -> Bool { false }
    func submitEdit(_ text: String) { sent.append(text) }
}
struct AgentThread { let card: AgentCard }
struct AppContext { let app: String, brief: String, summary: String, bundleID: String? }
struct Agent: Equatable { var displayName = "offline" }
typealias RewriteAgent = Agent
typealias AIService = RewriteAgent
typealias AskScene = AppContext
typealias AskField = TextFocus
enum AIAgentSelector { static var effective = Agent() }
final class OfflineService {
    enum Phase { case ready, checking }
    struct Status { var phase: Phase = .ready; var agent = Agent() }
    @Published var service = Status()
    var canUseCurrentService: Bool { service.phase == .ready }
}
struct AgentAsk {
    let question: String, context: String?, scene: AppContext?, anchor: CGPoint, agent: Agent
    var origin: TextFocus?
    var spoken: String? = nil
    var record: UUID? = nil
    var carry = AskCarry()
}
struct RouteHint {}
struct Decision { let utterance: String, summary: String }
typealias RouteDecision = Decision
enum AgentRouter {
    enum Target { case new, `continue`(String) }
    static func picked(_ target: Target, utterance: String) -> Decision { Decision(utterance: utterance, summary: "picked") }
    enum Intent { case question, rewrite }
    static var excerpt: String?
    static func localIntent(_ text: String) -> Intent { .rewrite }
    static func candidatesToJudge(utterance: String, candidates: [Int], main: Int) -> [Int] { [] }
    static func classifyExcerpt(_ text: String) -> String? { excerpt }
}
final class ACPRewriter {
    static let shared = ACPRewriter()
    enum Reply { case rewrite(String), answer }
    struct Routed { let reply: Reply; var route: RouteHint? }
    var routed: ((Result<Routed, Error>) -> Void)?
    var full: ((Result<Reply, Error>) -> Void)?
    var calls = 0
    func respondRouted(utterance: String, fieldText: String, scene: String?, candidates: [Int], agent: Agent,
                       timeout: Int, finishEarly: Bool, modeOnly: Bool, completion: @escaping (Result<Routed, Error>) -> Void) {
        calls += 1
        routed = completion
    }
    func respond(utterance: String, fieldText: String, scene: String?, agent: Agent,
                 timeout: Int, completion: @escaping (Result<Reply, Error>) -> Void) { calls += 1; full = completion }
    /// 字条上选了「改写」：不判断，直接改
    var forced: ((Result<String, Error>) -> Void)?
    func rewrite(text: String, instruction: String, agent: Agent, timeout: Int,
                 completion: @escaping (Result<String, Error>) -> Void) { calls += 1; forced = completion }
}
final class VoiceRouter {
    static let shared = VoiceRouter()
    struct Source { let text: String }
    var insertions: [String] = [], rewrites: [String] = []
    var result: ((ExecResult) -> Void)?
    func sourceTextForAI(_ target: TextFocus) -> Source? { Source(text: "offline") }
    func handle(_ text: String, target: TextFocus, completion: @escaping (ExecResult) -> Void) {
        insertions.append(text)
        result = completion
    }
    func applyAIRewrite(_ out: String, source: Source?, target: TextFocus, completion: @escaping (ExecResult) -> Void) {
        rewrites.append(out)
        result = completion
    }
}
extension Coordinator {
    enum Kind { case ai, dictation, command }
    static var history: [String] = []
    static var sourceID: String?
    static var asked: [String] = []
    func recordVoice(_ kind: Kind, _ text: String, target: TextFocus?, app: String? = nil, bundleID: String? = nil, result: String, ok: Bool) {
        Self.sourceID = bundleID
        Self.history.append(text)
    }
}
extension VoiceSession {
    func hudApp(target: TextFocus?, at: CGPoint?, ai: Bool) -> (title: String, icon: NSImage?) { ("offline", nil) }
    func glowForAI(at: CGPoint?, target: TextFocus?) {}
    func watchVoiceBar(pids: Set<pid_t>, before: Set<CGWindowID>, sid: Int) {}
    func timeVoiceBar(sid: Int, before: Set<CGWindowID>, pressedAt: TimeInterval) {}
}
extension ComposerSession {
    /// 字条的面板不在这个目标里：只记开了一张、上面带着什么字
    func openComposer(target: TextFocus?, at: CGPoint, agent: Agent, text: String = "", capsule: CGRect? = nil,
                      scene: ComposerSceneSource, pressed: Bool = true, ripple: Bool = true) {
        Composer.shared.isOpen = true
        Composer.shared.owner = ComposerOwner(agent: agent, click: nil)
        Composer.shared.opened.append(text)
    }
    func addComposerScene(at: CGPoint) { Composer.shared.scenes += 1 }
}
extension AgentConversations {
    func say(_ text: String, thread: AgentThread) { thread.card.sent.append(text) }
}
/// 接着问还是新开（AgentAsks.swift）的替身：只记问了什么
protocol AskDesk: AnyObject {
    func decide(_ text: String, scene: AskScene?) -> RouteDecision
    func ask(_ decision: RouteDecision, _ ask: AgentAsk)
}
final class AgentAsks: AskDesk {
    var mainKey: Int { 0 }
    func routeCandidates() -> [Int] { [] }
    func routeDecision(_ text: String, scene: AppContext?, hint: RouteHint?) -> Decision { Decision(utterance: text, summary: "") }
    func decide(_ text: String, scene: AppContext?) -> Decision { routeDecision(text, scene: scene, hint: nil) }
    /// 交给 Agent 的一问不再另记语音记录（对话记录里有首问和场景；接着问才由 recordFollowUp 记）：这里记下它带着的场景应用
    func ask(_ decision: Decision, _ ask: AgentAsk) {
        Coordinator.asked.append(ask.question)
        Coordinator.sourceID = ask.scene?.bundleID
    }
}
final class CarryCapture {}
struct AIServiceStamp { let revision: Int; let selected: Agent?; let effective: Agent }
enum AppWiring {
    static func conversations(_ c: Coordinator) -> AgentConversations { AgentConversations() }
    static func carry(_ c: Coordinator) -> CarryCapture { CarryCapture() }
}
extension EscKeyWatch {
    func setEscWatch(_ on: Bool) {}
}
enum VoiceBar {
    static func onScreenWindowIDs() -> [CGWindowID: (name: String, pid: pid_t)] { [:] }
    static func voiceBarPIDs(_ fresh: [(name: String, pid: pid_t)]) -> Set<pid_t> { [] }
    static func voiceBarVisible(pids: Set<pid_t>, before: Set<CGWindowID>) -> Bool { false }
    static func eventTapSummary(_ pids: Set<pid_t>) -> String { "" }
}
enum CommandHighlight {
    enum HighlightEffect { case keep, hide, follow }
    static func highlightEffect(of: [CommandParser.Command]) -> HighlightEffect { .keep }
}
