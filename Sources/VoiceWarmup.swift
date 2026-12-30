// VoiceWarmup.swift — 长按成立之前先准备：看是不是输入框、内置识别先开麦克风
import Cocoa

final class VoiceWarmup {
    /// 这一下多半要成为哪一种长按
    enum Press {
        /// 桌面 / 标题栏：说指令
        case command
        /// 窗口内容区：是输入框就语音输入
        case text
        /// AI 手势
        case ai
        /// 全屏层上的一指触摸：落在标题栏还是内容区，长按成立时才看
        case any
    }
    private let speech: SpeechEngine
    /// 没在听、没在处理手势 / 字条开着 / 那一下还按着
    private let idle: () -> Bool
    private let noteOpen: () -> Bool
    private let pressing: () -> Bool

    init(speech: SpeechEngine, idle: @escaping () -> Bool, noteOpen: @escaping () -> Bool, pressing: @escaping () -> Bool) {
        self.speech = speech
        self.idle = idle
        self.noteOpen = noteOpen
        self.pressing = pressing
    }

    private var warmWatch: Timer?

    /// 一次按下 / 触摸停了一小会儿没动、多半要成为长按。离长按成立还有一段，趁这一段：
    /// - 按在窗口内容区 / AI 手势：先看那一点是不是输入框，长按成立时不用再等这一趟（实测中位 230ms），胶囊和语音键早出来；
    /// - 这次会用内置识别（桌面 / 标题栏说指令；没交给输入法的语音输入和 AI 手势）：先把麦克风开起来收着声音，
    ///   长按成立时接着用，开口早的那一截也在（SpeechEngine.warmUp）。交给输入法听写的不开：录音在输入法里。
    /// 按下最后没成为长按：麦克风马上关掉（warmWatch），收着的声音丢掉。
    func prepare(at p: CGPoint, _ press: Press) {
        let s = Settings.shared
        guard s.enabled, idle() else { return }
        let external = ExternalVoice.usesExternal
        var builtin = false
        switch press {
        case .command:
            builtin = true
        case .text, .any:
            // 全屏层上的触摸还不知道落在标题栏（说指令，内置识别）还是内容区；内容区不做语音输入时只可能是标题栏
            guard s.voiceTypingEnabled, s.voiceTypingLongPress else { builtin = press == .any; break }
            TextInputProbe.prefetchTextFocus(at: p)
            builtin = !external
        case .ai:
            // 字条开着时再长按是「把这里也带上」，不说话；设成打字的也不说话
            guard !noteOpen() else { return }
            TextInputProbe.prefetchTextFocus(at: p)
            builtin = !external && s.aiInputMode != "typing"
        }
        guard builtin, speech.isAuthorized, !speech.isRunning else { return }
        speech.warmUp()
        guard speech.isWarming, warmWatch == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] t in
            guard let self, self.speech.isWarming else { t.invalidate(); self?.warmWatch = nil; return }
            // 按下松开了 / 挪开了 / 那里不是输入框，也没开始任何一段：不用了
            if !self.pressing(), self.idle() {
                self.speech.cancelWarm()
                t.invalidate()
                self.warmWatch = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        warmWatch = timer
    }
}
