// AIGestureSession.swift — AI 手势（双指长按 / 点一下再长按）从按下到开始说话：看手指下是什么、服务和授权还在不在、场景在后台取好
import Cocoa

/// AI 手势要别的功能做的几样
protocol AIGestureHost: AnyObject {
    /// 现在能用的 AI 服务；手势、授权、服务有一样没准备好就是 nil（没准备好的会引导去设置）
    func readyAIService() -> AIService?
    /// 用户选的 / 实际生效的（中途换了要取消）
    var currentAIService: () -> AIService? { get }
    var effectiveAIService: AIService { get }
    /// 字条开着：把这里也带上（true = 归字条了）
    func addToOpenNote(at p: CGPoint) -> Bool
    /// 上一段语音还没完：作废、收起胶囊
    func replaceVoice()
    func aiHoldRecognized()
    /// 打字：开一张字条
    func openNote(target: VoiceField?, at p: CGPoint, agent: AIService)
    /// 说话：开始听（开始了没有看 isListeningForAI）
    func listenForAI(target: VoiceField?, at p: CGPoint)
    var isListeningForAI: Bool { get }
    func aiListeningNotStarted()
    /// 手势收掉了
    func aiGestureCleared()
    /// 取消并说一句为什么
    func fail(_ message: String)
}

final class AIGestureSession {
    /// 胶囊内说话和打字可以互切，手势开始时的服务和松手规则不能随设置改变。
    struct AIGesture {
        enum Stage { case probing, waitingForMicrophone, active }
        let token: Int
        let agent: AIService
        let revision: Int
        let typing: Bool
        var stage: Stage = .probing
    }
    private(set) var aiGesture: AIGesture?
    private(set) var aiServiceRevision = 0
    private var aiProbe: DispatchWorkItem?
    /// AI 手势长按处的场景（说话期间在后台取好）；token 防止上一次的结果晚到
    private(set) var aiScene: VoiceScene?
    private(set) var aiScenePending = false
    private(set) var aiSceneToken = 0
    /// 字条发出的那一句还带着的东西（另外指的几处、贴的附件）和「一定改写」：takeRequest 取走
    private var aiCarry = AskCarry()
    private var aiForceRewrite = false
    /// 这一句是字条发出的：没办成（改写失败）时把话留回字条，下次打开按 ↑ 拿回来
    private var aiFromComposer = false

    private unowned let host: AIGestureHost

    init(host: AIGestureHost) { self.host = host }

    /// 不经长按、从字条来的一句 / 一段：当成已经开始的打字手势
    func beginFromNote(agent: AIService, scene: VoiceScene? = nil, carry: AskCarry = AskCarry(), forceRewrite: Bool = false, sent: Bool = false) {
        aiSceneToken &+= 1
        aiGesture = AIGesture(token: aiSceneToken, agent: agent, revision: aiServiceRevision, typing: true, stage: .active)
        aiScene = scene
        aiScenePending = false
        aiCarry = carry
        aiForceRewrite = forceRewrite
        aiFromComposer = sent
    }

    /// 这一句带着的东西
    struct Request {
        let scene: VoiceScene?
        let carry: AskCarry
        let forceRewrite: Bool
        let fromComposer: Bool
    }

    /// 要交出去了：取走场景和带着的东西（还没取完的场景不等了）
    func takeRequest() -> Request {
        let r = Request(scene: aiScene, carry: aiCarry, forceRewrite: aiForceRewrite, fromComposer: aiFromComposer)
        aiProbe?.cancel()
        aiProbe = nil
        aiScene = nil
        aiScenePending = false
        aiCarry = AskCarry()
        aiForceRewrite = false
        aiFromComposer = false
        return r
    }

    /// 已经排队的探测、场景回调都不算数了
    func dropPending() { aiSceneToken += 1 }

    func aiServiceChanged(to agent: AIService?) {
        if let gesture = aiGesture, agent == gesture.agent { return }
        aiServiceRevision &+= 1
        if aiGesture != nil { cancelAIGesture("AI 服务已变更，已取消，请重新按住") }
    }

    func cancelAIGesture(_ message: String) {
        host.fail(message)
        TouchLayer.shared.resetTouchState()
    }

    func clearAIGesture() {
        aiProbe?.cancel()
        aiProbe = nil
        aiGesture = nil
        aiSceneToken &+= 1
        aiScenePending = false
        aiScene = nil
        aiCarry = AskCarry()
        aiForceRewrite = false
        aiFromComposer = false
        host.aiGestureCleared()
    }

    func validAIGesture() -> Bool {
        guard let gesture = aiGesture, gesture.token == aiSceneToken else { return false }
        guard Settings.shared.enabled, TouchLayer.shared.hasGlobalAccess() else {
            cancelAIGesture("全局手势已停用，已取消")
            return false
        }
        guard gesture.revision == aiServiceRevision, gesture.agent == host.currentAIService(),
              gesture.agent == host.effectiveAIService else {
            cancelAIGesture("AI 服务已变更，已取消，请重新按住")
            return false
        }
        return true
    }

    /// 准备输入法或权限前检查一次；实际调用内置识别或外部快捷键前再检查并标记开始。
    func checkAIMicrophone(starting: Bool) -> Bool {
        guard validAIGesture(), let gesture = aiGesture, gesture.stage != .probing else { return false }
        if gesture.stage == .waitingForMicrophone, TouchLayer.shared.aiPointerReleased {
            cancelAIGesture("已松手，未开始录音，请重新按住")
            return false
        }
        if starting { aiGesture?.stage = .active }
        return true
    }

    func touchLayerAIBegan(at point: CGPoint) {
        guard let agent = host.readyAIService() else { return }
        // 字条开着：再长按 = 把这里也带上（不开新的）。正在字条里说话时不理
        if host.addToOpenNote(at: point) { return }
        // 先作废上一轮，避免在新探测等待期间旧识别结果借用新手势的身份。
        host.replaceVoice()
        aiSceneToken &+= 1
        let token = aiSceneToken
        aiGesture = AIGesture(token: token, agent: agent, revision: aiServiceRevision,
                              typing: Settings.shared.aiInputMode == "typing")
        aiScene = nil
        aiScenePending = true
        host.aiHoldRecognized()
        let deadline = DispatchTime.now() + 3
        let probe = DispatchWorkItem { [weak self] in
            // 表格 / 幻灯片的编辑区不当输入框：AI 手势在这里说的多是「求和」「排序」「这页加个标题」这类要 Agent 去做的事
            let focus = VoiceProbe.fieldUsingEarly(at: point).flatMap { $0.isCanvas ? nil : $0 }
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
                    self.host.openNote(target: focus, at: point, agent: gesture.agent)
                    return
                }
                self.aiGesture?.stage = .waitingForMicrophone
                self.host.listenForAI(target: focus, at: point)
                guard token == self.aiSceneToken else { return }
                guard self.host.isListeningForAI else {
                    self.clearAIGesture()
                    self.host.aiListeningNotStarted()
                    return
                }
                let contextProbe = DispatchWorkItem { [weak self] in
                    let scene = VoiceProbe.scene(at: point, target: focus)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, token == self.aiSceneToken, self.aiScenePending else { return }
                        self.aiProbe = nil
                        self.aiScene = scene
                        self.aiScenePending = false
                        if let s = scene { Log.info("AI 场景：\(s.summary)") }
                    }
                }
                self.aiProbe = contextProbe
                VoiceProbe.queue.async(execute: contextProbe)
            }
        }
        aiProbe = probe
        VoiceProbe.queue.async(execute: probe)
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            guard let self, token == self.aiSceneToken, self.aiGesture?.stage == .probing else { return }
            self.cancelAIGesture("应用响应超时，已取消，请重新按住")
        }
    }
}
