// VoiceSessionHost.swift — 语音会话要别的功能做的几样（VoiceSession 建的时候由 App 传进来）
import Cocoa

/// 说完交给谁：在卡片上追问 / 重说的那张卡片（真的那个是 AgentCard，AppWiring 接上）
protocol VoiceRecipient: AnyObject {
    var isEditing: Bool { get }
    var frame: CGRect { get }
    /// 麦克风亮着
    func setListening(_ on: Bool)
}

/// 语音会话要别的功能做的几样
protocol VoiceSessionHost: AnyObject {
    // 触控层
    func resetTouchState()
    /// 在这一点点一下，把光标放回去
    func forwardClick(at p: CGPoint)
    /// 触控板 / 鼠标能确切知道什么时候松手
    var holdReleaseTracked: Bool { get }
    /// 听和收尾的时候接住 esc
    func watchEscape(_ on: Bool)
    /// 某点下最上层的普通应用窗口
    func appWindow(at p: CGPoint) -> (frame: CGRect, pid: pid_t)?

    // 说给 AI 的
    /// 这次手势还算不算数（不算就已经取消了）
    func validAIGesture() -> Bool
    /// 能不能开麦克风；starting：马上就开
    func checkAIMicrophone(starting: Bool) -> Bool
    func clearAIGesture()
    /// 说话时点胶囊：改用打字
    var aiTypingSwitch: () -> Void { get }
    func heardForAI(_ text: String, target: TextFocus?, sid: Int, then: (() -> Void)?)

    // 字条
    /// 在字条里说的话直接显示在字条里
    func showNoteVoice(_ text: String)
    /// 在字条里说到一半不要了；settle：等输入法收完再拿回键盘
    func cancelNoteVoice(settle: TimeInterval)
    /// 这一段说完不发出，话交给字条
    func showAITyping(text: String)

    // 追问、指令、记录
    /// 这张卡片接得住追问
    func acceptsFollowUp(_ card: VoiceRecipient) -> Bool
    func deliverFollowUp(_ text: String, to card: VoiceRecipient)
    /// 说指令时多半会提到的词
    var spokenVocabulary: [String] { get }
    func runSpokenCommand(_ text: String)
    func recordDictation(_ text: String, target: TextFocus, result: ExecResult)
}
