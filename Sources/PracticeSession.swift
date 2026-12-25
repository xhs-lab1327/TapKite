// 练习只接收本窗按住手势。独立的识别引擎和改写会话不占用全局麦克风回调、
// 对话路由或历史记录；结果只改变本页的原生窗口、日历、草稿和待办视图。
import Cocoa
import SwiftUI
import Speech
import AVFoundation

enum PracticeDevice: String, CaseIterable {
    case trackpad, mouse

    var name: String { self == .trackpad ? "触控板" : "鼠标" }
    var symbol: String { self == .trackpad ? "rectangle.bottomthird.inset.filled" : "computermouse" }
    func hold(ai: Bool) -> String {
        self == .mouse ? (ai ? "按住右键" : "按住左键") : (ai ? "双指按住" : "按住")
    }
}

/// 交给 AI 的两种用法：按住说，或者按住之后在字条上打字（设置里的「唤起后」，见 Composer.swift）。
/// 单指长按的窗口指令、打开应用、语音输入只有说话这一种，不受它影响
enum PracticeWay: String, CaseIterable {
    case speak, type

    var name: String { self == .speak ? "说话" : "打字" }
    /// 设置里 aiInputMode 存的字
    var setting: String { self == .speak ? "voice" : "typing" }
    init(setting: String) { self = setting == "typing" ? .type : .speak }
    /// 打字只用在交给 AI 的两个场景上
    var scenes: [PracticeScene] { self == .type ? [.rewrite, .summary] : PracticeScene.allCases }
}

enum PracticeScene: String, CaseIterable {
    case window, desktop, typing, rewrite, summary

    var ai: Bool { self == .rewrite || self == .summary }
    var name: String {
        switch self {
        case .window: return "窗口靠左"
        case .desktop: return "打开应用"
        case .typing: return "语音输入"
        case .rewrite: return "AI 改写"
        case .summary: return "AI 操作"
        }
    }
    var target: String {
        switch self {
        case .window: return "窗口标题栏"
        case .desktop: return "桌面空白处"
        case .typing, .rewrite: return "输入框"
        case .summary: return "选中的文字"
        }
    }
    var prompt: String {
        switch self {
        case .window: return "靠左"
        case .desktop: return "打开日历"
        case .typing: return "明天十点见"
        case .rewrite: return "改得更礼貌"
        case .summary: return "提取待办"
        }
    }
    var app: String {
        switch self {
        case .window: return "备忘录"
        case .desktop: return "访达"
        case .typing, .rewrite: return "信息"
        case .summary: return "邮件"
        }
    }
    /// way：AI 的两个场景按住之后是说还是打字（别的场景只有说）
    func instruction(_ device: PracticeDevice, way: PracticeWay = .speak) -> String {
        let press = device == .mouse ? (ai ? "右键按住" : "左键按住") : device.hold(ai: ai)
        if ai && way == .type { return "\(press)\(target)，松手后打「\(prompt)」回车" }
        return "\(press)\(target)，说「\(prompt)」"
    }

    static let draft = "把会议纪要发我。"
    static let mail = "新版日历定在下周一发布。设计组请在周三前交付图标，测试组周五完成最后一轮验收。"

    /// 只接受单条练习口令，特别是不能把夹带其他指令的识别结果交给 AI。
    /// 听写按原样保留，包括看起来像命令的句子，绝不转交全局路由。
    func accepts(_ text: String) -> Bool {
        if self != .typing && text.count > 80 { return false }
        let words = text.filter { !$0.isWhitespace && !$0.isPunctuation }
        guard !words.isEmpty else { return false }
        let pattern: String
        switch self {
        case .window: pattern = "(把)?(这个)?(窗口)?(靠左(边)?|左半屏|移(动)?到左边|放到左边)"
        case .desktop: pattern = "(打开|启动)(一下)?(日历|日曆|calendar)(应用)?"
        case .typing: return true
        case .rewrite: pattern = "(把这(句|段)(话|文字)?)?(改写|改|写|说)(的|得|成)?(更|再)?(有)?(礼貌|客气|委婉)(一点|一些|些|点|一点儿)?"
        case .summary: pattern = "(提取|提取出|列出|整理)(一下)?(这(段话|封邮件)(里|中)?的)?(待办|待辦)(事项|清单)?"
        }
        return words.range(of: "^(请)?(帮我|给我)?\(pattern)(吧|谢谢)?$", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

enum OnboardingStep { case intro, way, permissions, practice, finish }

final class OnboardingProgress: ObservableObject {
    let startedInPractice: Bool
    @Published var step: OnboardingStep
    @Published var completed: Set<PracticeScene> = []

    init(start: OnboardingStep = .intro) {
        startedInPractice = start == .practice
        step = start
    }

    /// 练习和完成页都依赖两项语音权限（选了打字的不依赖：调用方传 true）。授权恢复后等待用户明确继续。
    func visibleStep(voiceReady: Bool) -> OnboardingStep {
        !voiceReady && (step == .practice || step == .finish) ? .permissions : step
    }

    /// 下一个还没练过的场景（打字只在 AI 的两个场景里找）
    func next(after scene: PracticeScene, way: PracticeWay = .speak) -> PracticeScene? {
        let all = way.scenes
        let i = all.firstIndex(of: scene) ?? -1
        return (1...all.count).map { all[(i + $0) % all.count] }.first { !completed.contains($0) }
    }

    func endPractice(returnToSource: () -> Void) {
        if startedInPractice { returnToSource() }
        else { step = .finish }
    }
}

enum PracticePermissions {
    /// 仅由对应行按钮调用。打开麦克风不连带请求语音识别，反之亦然。
    static func requestMicrophone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }
        default: AIPermissions.openPane("Privacy_Microphone")
        }
    }
    static func requestSpeech() {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined: SFSpeechRecognizer.requestAuthorization { _ in }
        default: AIPermissions.openPane("Privacy_SpeechRecognition")
        }
    }
    static func requestAccessibility() {
        guard !AX.isTrusted else { return }
        AX.requestTrust()
        AIPermissions.openPane("Privacy_Accessibility")
    }
}

enum PracticeResult: Equatable {
    case aligned, calendar, draft(String), rewritten(String), undone, tasks([String])

    var title: String {
        switch self {
        case .aligned: return "练习窗口已靠左"
        case .calendar: return "已在练习桌面打开日历"
        case .draft: return "文字已填入练习草稿，没有发送"
        case .rewritten: return "AI 已改写练习草稿"
        case .undone: return "已恢复原来的草稿"
        case .tasks(let tasks): return "已提取 \(tasks.count) 项待办，原文保留"
        }
    }

    static func validate(_ response: String, for scene: PracticeScene) -> PracticeResult? {
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096,
              !["无法","不能","抱歉","://"].contains(where:text.contains) else { return nil }
        if scene == .rewrite {
            guard text.count <= 180, text != PracticeScene.draft, text.contains("纪要"),
                  ["请","劳烦","麻烦","方便","感谢","谢谢","能否","可以","辛苦"].contains(where:text.contains),
                  ["发","给","传","分享","提供"].contains(where:text.contains) else { return nil }
            return .rewritten(text)
        }
        guard scene == .summary, let values = try? JSONDecoder().decode([String].self, from: Data(text.utf8)),
              (1...5).contains(values.count) else { return nil }
        let tasks = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let topics = ["图标","验收","发布","上线"]
        guard Set(tasks).count == tasks.count, tasks.allSatisfy({ item in
            (2...40).contains(item.count) && !item.contains(where:\.isNewline)
                && !item.contains("://") && topics.contains(where:item.contains)
        }), tasks.contains(where:{ $0.contains("图标") }), tasks.contains(where:{ $0.contains("验收") }) else { return nil }
        return .tasks(tasks)
    }
}

/// 单次按住的所有异步回调都受同一个编号保护。取消后，排队的开始录音、
/// 最终识别和 AI 回包一律无效。只有 finish 收到的文字可以触发练习动作。
final class PracticeSession: ObservableObject {
    enum Phase: Equatable {
        /// typing：按够了，字条出来了，等用户打字回车（打字这种用法；不录音）
        case idle, holding, starting, listening, awaitingRelease, finishing, typing, processing
        case failed(String), done(PracticeResult)

        var active: Bool {
            switch self {
            case .holding, .starting, .listening, .awaitingRelease, .finishing, .typing, .processing: return true
            default: return false
            }
        }
        var result: PracticeResult? {
            if case .done(let r) = self { return r }
            return nil
        }
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var transcript = ""
    @Published private(set) var level: Float = 0
    @Published private(set) var startedAt = 0.0
    private(set) var point = CGPoint.zero
    private var scene = PracticeScene.window
    /// 这一次按住之后是打字（不是说）
    private(set) var typed = false
    private var service: RewriteAgent?
    private let speech = SpeechEngine.makePracticeEngine()
    private var client: ACPRewriter?
    private var generation = 0
    private var timer: DispatchWorkItem?
    private var onSuccess: ((PracticeScene) -> Void)?
    private var canUseAI: (() -> Bool)?

    /// typing：按够了出字条、打字回车（只对 AI 的两个场景有意义）；否则按住说话
    func press(_ scene: PracticeScene, point: CGPoint, delay: TimeInterval, service: RewriteAgent?, typing: Bool = false,
               canUseAI: @escaping () -> Bool = { true },
               onSuccess: @escaping (PracticeScene) -> Void) {
        guard !phase.active, phase.result == nil else { return }
        cancel()
        self.scene = scene
        typed = typing && scene.ai
        self.service = service
        self.canUseAI = canUseAI
        self.onSuccess = onSuccess
        self.point = point
        startedAt = CACurrentMediaTime()
        phase = .holding
        let id = generation
        schedule(after: delay) { $0.listen(id) }
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping (PracticeSession) -> Void) {
        timer?.cancel()
        let id = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == id else { return }
            action(self)
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var interruption: String? {
        if !Settings.shared.enabled { return "全局手势已暂停，请恢复后再试" }
        if !Coordinator.shared.isIdle || SpeechEngine.shared.isRunning { return "请等当前语音操作结束后再试" }
        return nil
    }

    private func listen(_ id: Int) {
        guard phase == .holding else { return }
        if let interruption { return cancel(interruption) }
        guard typed || speech.isAuthorized else { return cancel("需要开启麦克风和语音识别") }
        if scene.ai {
            guard canUseAI?() == true, let service, ACPRewriter.supportsPractice(service),
                  AIAgentSelector.effective == service, AIAgentSelector.ready(service) else {
                return cancel("请先检查 AI 助手设置")
            }
        }
        if typed {
            // 打字：不开麦克风。字条出来等用户打字回车；松手不结束
            phase = .typing
            schedule(after: 120) { $0.cancel("太久没发出，已取消。可以重新按住") }
            return
        }
        phase = .starting
        speech.dictationMode = scene == .typing
        speech.onLevel = { [weak self] value in
            guard let self, self.generation == id else { return }
            if self.phase == .starting { self.phase = .listening }
            guard self.phase == .listening else { return }
            self.level = value
        }
        speech.onPartial = { [weak self] text in
            guard let self, self.generation == id else { return }
            if self.phase == .starting { self.phase = .listening }
            if self.phase == .listening { self.transcript = text }
        }
        speech.onError = { [weak self] message in
            guard let self, self.generation == id else { return }
            self.cancel(message)
        }
        speech.onAutoEnd = { [weak self] in
            guard let self, self.generation == id, self.phase == .starting || self.phase == .listening else { return }
            // 识别器可能在停顿时提前给出最终文本并停麦。仍须等用户自己松手，
            // 不能把自动结束或麦克风故障视作提交 AI 请求的信号。
            guard self.speech.lastError == nil, !self.transcript.isEmpty else {
                return self.cancel(self.speech.lastError ?? "录音已中止，请重新按住")
            }
            self.level = 0
            self.phase = .awaitingRelease
        }
        do {
            try speech.start(localeID: Settings.shared.localeID, contextualStrings: scene == .typing ? [] : [scene.prompt], autoEnd: false)
            schedule(after: 20) { $0.cancel("录音已超时，请重新按住") }
        } catch { cancel(error.localizedDescription) }
    }

    /// 字条上打完按了回车
    func submit(_ text: String) {
        guard phase == .typing else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }   // 什么都没打：接着打
        handle(words, id: generation)
    }

    func release() {
        if phase == .holding { return cancel(typed ? "再按久一点，等字条出来再松手" : "再按久一点，看到「请说话」再开口") }
        guard phase == .starting || phase == .listening || phase == .awaitingRelease else { return }
        phase = .finishing
        let id = generation
        schedule(after: 5) { $0.cancel("识别超时，请再试一次") }
        speech.finishResult(timeout: 3) { [weak self] text, isFinal in
            guard let self, self.generation == id, self.phase == .finishing else { return }
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if self.scene.ai && (!isFinal || words.isEmpty) {
                let heard = words.isEmpty ? self.transcript : words
                return self.cancel(heard.isEmpty ? "未收到完整语音，请重新按住"
                                   : "只听到「\(heard.prefix(16))」，请重新按住")
            }
            self.handle(words, id: id)
        }
    }

    private func handle(_ text: String, id: Int) {
        if let interruption { return cancel(interruption) }
        guard !text.isEmpty else { return cancel(speech.lastError ?? "没有听到说话，请重新按住") }
        guard scene.accepts(text) else {
            return cancel("\(typed ? "打的是" : "听到")「\(text.prefix(24))」，请试试「\(scene.prompt)」")
        }
        transcript = text
        switch scene {
        case .window: succeed(.aligned)
        case .desktop: succeed(.calendar)
        case .typing: succeed(.draft(text))
        case .rewrite, .summary:
            guard canUseAI?() == true, let service, ACPRewriter.supportsPractice(service),
                  service == AIAgentSelector.effective, AIAgentSelector.ready(service) else {
                return cancel("AI 服务已变化，请检查设置后再试")
            }
            phase = .processing
            schedule(after: 32) { $0.cancel("AI 响应超时，请稍后再试") }
            let client = ACPRewriter.makePracticeClient()
            self.client = client
            let source = scene == .rewrite ? PracticeScene.draft : PracticeScene.mail
            let command = text.filter { !$0.isWhitespace && !$0.isPunctuation }
            let instruction = scene == .rewrite ? command : command + "。仅返回 JSON 字符串数组，每项不超过 18 个字，保留时间。"
            client.rewrite(text: source, instruction: instruction, agent: service, timeout: 30) { [weak self] result in
                guard let self, self.generation == id, self.phase == .processing else { return }
                if let interruption = self.interruption { return self.cancel(interruption) }
                guard self.canUseAI?() == true, service == AIAgentSelector.effective else {
                    return self.cancel("AI 助手设置已变化，请重新练习")
                }
                switch result {
                case .success(let out):
                    guard let parsed = PracticeResult.validate(out, for: self.scene) else {
                        return self.cancel("AI 没有返回可用结果，请重新练习")
                    }
                    self.succeed(parsed)
                case .failure(let error):
                    let message: String
                    switch error as? ACPRewriteError {
                    case .timeout: message = "AI 响应超时，请重新练习"
                    case .refused: message = "服务未返回可用文字，请更换服务或跳过"
                    case .notLoggedIn: message = "请在 AI 助手设置中登录 \(service.displayName)"
                    case .startFailed, .nodeMissing: message = "请先在 AI 助手设置中连接 \(service.displayName)"
                    default: message = "\(service.displayName) 暂时无法完成，请检查登录和网络"
                    }
                    self.cancel(message)
                }
            }
        }
    }

    private func succeed(_ result: PracticeResult) {
        let completion = onSuccess
        endRequest()
        startedAt = CACurrentMediaTime()
        phase = .done(result)
        completion?(scene)
    }

    func undo() {
        if case .done(.rewritten) = phase { phase = .done(.undone) }
    }

    func cancel(_ message: String? = nil) {
        endRequest()
        transcript = ""
        startedAt = 0
        phase = message.map(Phase.failed) ?? .idle
    }

    private func endRequest() {
        generation &+= 1
        timer?.cancel()
        timer = nil
        speech.cancel()
        speech.onPartial = nil
        speech.onLevel = nil
        speech.onAutoEnd = nil
        speech.onError = nil
        if let client {
            client.cancel()
            self.client = nil
            DispatchQueue.global(qos: .utility).async { client.shutdown(grace: 1) }
        }
        level = 0
        onSuccess = nil
        canUseAI = nil
        service = nil
    }

    deinit {
        timer?.cancel()
        speech.cancel()
        if let client {
            client.cancel()
            DispatchQueue.global(qos:.utility).async { client.shutdown(grace:1) }
        }
    }
}
