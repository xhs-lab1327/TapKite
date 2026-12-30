// This file belongs only to the standalone test program. No speech, account,
// live setting, document, permission request or model is accessed in this target.
import Cocoa
import AVFoundation
import Speech
import SwiftUI

// This test target must never present a system permission prompt, including
// when a new test explicitly presses either permission button.
enum AVCaptureDevice {
    static var state: AVAuthorizationStatus = .authorized
    static var request: (() -> Void)?
    static func authorizationStatus(for type: AVMediaType) -> AVAuthorizationStatus {
        precondition(type == .audio)
        return state
    }
    static func requestAccess(for type: AVMediaType, completion: (Bool) -> Void) {
        guard let request, type == .audio else { fatalError("unexpected audio request") }
        request()
        completion(false)
    }
}
enum SFSpeechRecognizer {
    static var state: SFSpeechRecognizerAuthorizationStatus = .authorized
    static var request: (() -> Void)?
    static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus { state }
    static func requestAuthorization(_ reply: (SFSpeechRecognizerAuthorizationStatus) -> Void) {
        guard let request else { fatalError("unexpected speech request") }
        request()
        reply(.denied)
    }
}

final class SettingsModel: ObservableObject {
    let preview: Bool
    init(preview: Bool = false) { self.preview = preview }
    var modelAgent: RewriteAgent { RewriteAgent(rawValue:rewriteAgent) ?? .codex }
    @Published var shown = 0
    @Published var micStatus: AVAuthorizationStatus = .authorized
    @Published var speechStatus: SFSpeechRecognizerAuthorizationStatus = .authorized
    @Published var axTrusted = true
    @Published var longPress = 0.5
    @Published var enabled = true
    @Published var trackpadLongPress = true
    @Published var mouseLongPress = true
    @Published var desktopEnabled = true
    @Published var headerEnabled = true
    @Published var voiceTyping = true
    @Published var voiceTypingLongPress = true
    @Published var fullscreenGestures = true
    @Published var aiTwoFinger = true
    @Published var aiTapHold = true
    @Published var aiInputMode = "voice"
    var way: PracticeWay {
        get { PracticeWay(setting: aiInputMode) }
        set { if newValue.setting != aiInputMode { aiInputMode = newValue.setting } }
    }
    @Published var rewriteAgent = "codex"
    @Published var agentReady = true
    @Published var preparingService = false
    @Published var preparationFailed = false
    @Published var serviceStarting = false
    @Published var serviceStartFailed = false
    var onRefresh: (() -> Void)?
    func refresh() { onRefresh?() }
    func refreshAgent() {}
}
/// 唤起字条的快捷键（ComposerHotkey.swift）的替身：默认连按两下左 ⌘
final class ComposerHotkeyMonitor {
    static let shared = ComposerHotkeyMonitor()
    static var configured = ComposerHotkey.doubleTap(ComposerHotkey.leftCommand)
    static func title(_ hotkey: ComposerHotkey) -> String {
        if case .doubleTap(let code) = hotkey { return ComposerHotkey.presets.first { $0.keyCode == code }?.title ?? "连按两下" }
        return "快捷键"
    }
    var intercept: (() -> Bool)?
}
final class Settings {
    static let shared = Settings()
    var localeID = "zh-CN"
    var enabled = true
}
final class ConversationDouble: ConversationHost {
    static let shared = ConversationDouble()
    var isIdle = true
    func askAgent(_ q: String) {}
    func openConversation(_ id: UUID) {}
    func resumeConversation(_ id: UUID) {}
}
enum Log { static func info(_ s: String) {} }
enum AX {
    static var isTrusted = false
    static var onRequest: (() -> Void)?
    static func requestTrust() {
        guard let onRequest else { fatalError("unexpected permission request") }
        onRequest()
    }
}
enum AIPermissions {
    static var onOpen: ((String) -> Void)?
    static func openPane(_ name: String) {
        guard let onOpen else { fatalError("unexpected permission pane") }
        onOpen(name)
    }
}
enum RewriteAgent: String {
    case claude, codex, pi, kimi
    var displayName: String { rawValue.capitalized }
}
enum AIAgentSelector {
    static var effective = RewriteAgent.codex
    static var available = true
    static func detect(force:Bool) -> Bool { available }
    static func ready(_ service: RewriteAgent) -> Bool { available }
}
enum ACPRewriteError: Error {
    case timeout(RewriteAgent,TimeInterval), refused(RewriteAgent), notLoggedIn(RewriteAgent)
    case startFailed(RewriteAgent,String), nodeMissing(minMajor:Int)
}
struct PracticeError: LocalizedError {
    var errorDescription: String? { "测试错误" }
}
final class SpeechEngine {
    static let shared = SpeechEngine()
    static var latest: SpeechEngine?
    static var observeStart: (() -> Void)?
    static func makePracticeEngine() -> SpeechEngine {
        let engine = SpeechEngine()
        latest = engine
        return engine
    }
    var starts = 0
    var isRunning = false
    var isAuthorized = true
    var shouldFail = false
    var dictationMode = false
    var lastError: String?
    var onLevel: ((Float) -> Void)?
    var onPartial: ((String) -> Void)?
    var onAutoEnd: (() -> Void)?
    var onError: ((String) -> Void)?
    var finishedResult: ((String, Bool) -> Void)?
    var finished: ((String) -> Void)? {
        guard let finishedResult else { return nil }
        return { finishedResult($0, true) }
    }
    func start(localeID: String, contextualStrings: [String], autoEnd: Bool) throws {
        starts += 1
        if shouldFail { throw PracticeError() }
        isRunning = true
        Self.observeStart?()
    }
    func cancel() { isRunning = false }
    func finishResult(timeout: TimeInterval, completion: @escaping (String, Bool) -> Void) {
        isRunning = false
        finishedResult = completion
    }
}
final class ACPRewriter {
    static var latest: ACPRewriter?
    static var calls = 0
    static var availabilityChecks = 0
    static var availability: ((RewriteAgent, @escaping (Result<Void, Error>) -> Void) -> Void)?
    static func checkPracticeAvailability(_ agent: RewriteAgent, completion: @escaping (Result<Void, Error>) -> Void) {
        availabilityChecks += 1
        if let availability { availability(agent,completion) }
        else { DispatchQueue.main.async { completion(.success(())) } }
    }
    static func makePracticeClient() -> ACPRewriter {
        let client = ACPRewriter()
        latest = client
        return client
    }
    static func supportsPractice(_ service: RewriteAgent) -> Bool { service != .kimi }
    var input = ""
    var instruction = ""
    var service: RewriteAgent?
    var cancelled = false
    var timeout = 0.0
    var completion: ((Result<String, Error>) -> Void)?
    func rewrite(text: String, instruction: String, agent: RewriteAgent, timeout: TimeInterval, completion: @escaping (Result<String,Error>) -> Void) {
        Self.calls += 1
        self.input = text
        self.instruction = instruction
        self.service = agent
        self.timeout = timeout
        self.completion = completion
    }
    func cancel() { cancelled = true }
    func shutdown(grace: TimeInterval) {}
}
extension Notification.Name { static let workspaceHidden = Notification.Name("hidden") }
