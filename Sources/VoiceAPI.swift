// VoiceAPI.swift — 语音给别的功能用的公开接口：手指下是哪个输入框、什么场景，输入框里的字
import Foundation

/// 一个能打字的地方
typealias VoiceField = TextFocus
/// 手指下的场景：应用、窗口、选中的文字、手指按住的内容
typealias VoiceScene = AppContext

/// 看手指下是什么。AX 调用会阻塞：带 done 的在后台看、回主线程；不带的要自己放到 queue 上
enum VoiceProbe {
    static let queue = TextInputProbe.queue

    /// 那一点是不是输入框（按下后提前看过的直接用）
    static func fieldUsingEarly(at p: CGPoint) -> VoiceField? { TextInputProbe.textFocusUsingEarly(at: p) }

    static func scene(at p: CGPoint, target: VoiceField?) -> VoiceScene? { TextInputProbe.appContext(at: p, target: target) }

    static func scene(at p: CGPoint, target: VoiceField?, done: @escaping (VoiceScene?) -> Void) {
        queue.async {
            let s = scene(at: p, target: target)
            DispatchQueue.main.async { done(s) }
        }
    }

    /// 另外再带上的一处（字条开着时再长按别处、「指一处」）
    static func extraScene(at point: CGPoint, done: @escaping (VoiceScene?) -> Void) {
        queue.async {
            // 按在终端上取画面上的字；按在别的输入框上不当输入框（它的内容不另外给），取手指下的字
            let terminal = TextInputProbe.textFocus(at: point).flatMap { t in
                t.isWebTerminal || TextInputProbe.terminalBundleIDs.contains(t.bundleID ?? "") ? t : nil
            }
            let s = TextInputProbe.appContext(at: point, target: terminal)
            DispatchQueue.main.async { done(s) }
        }
    }

    /// 键盘焦点在哪个输入框（回调在后台）
    static func focusedField(_ completion: @escaping (VoiceField?) -> Void) { TextInputProbe.focusedTextAsync(completion: completion) }

    /// 输入框里现在的字
    static func text(of field: VoiceField) -> String? { VoiceRouter.shared.sourceTextForAI(field)?.text }
}
