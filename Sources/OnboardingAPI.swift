// OnboardingAPI.swift — 主窗口打开引导、练习和手势示范时要用的公开接口。
import Foundation

/// 练习要知道的 AI 服务状态。服务归主窗口管，练习只看不改
struct PracticeService {
    /// 现在还不能练的原因
    enum Hold {
        case preparing, checking, startFailed, failed

        /// 同时有几样时先说哪一样
        static func first(preparing: Bool, starting: Bool, startFailed: Bool, failed: Bool) -> Hold? {
            if preparing { return .preparing }
            if starting { return .checking }
            if startFailed { return .startFailed }
            return failed ? .failed : nil
        }
    }
    /// 设置里选的是哪个（可能是 auto）
    let choice: String
    let ready: Bool
    let hold: Hold?
    /// 实际用的是哪个。选 auto 时要现查，用到才问
    let agent: () -> RewriteAgent
}

extension GestureSettings {
    /// 交给 AI 时是说还是打字（引导里选、设置里换；手势预览和练习跟着它演）
    var way: PracticeWay {
        get { PracticeWay(setting: aiInputMode) }
        set { if newValue.setting != aiInputMode { aiInputMode = newValue.setting } }
    }
}

extension Notification.Name {
    /// 主窗口收起来、失去焦点时发：正在进行的练习、示范和录音都停下
    static let workspaceHidden = Notification.Name("tapkite.workspace.hidden")
}
