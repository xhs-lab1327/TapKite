// GestureSettings.swift — 手势开关和它要的权限。设置页改、新手引导和手势示范也要看要改的那一部分，单独放在这里；
// 主窗口的 SettingsModel 继承它，两边拿的是同一份，不用来回同步。
import Foundation
import AVFoundation
import Speech

class GestureSettings: ObservableObject {
    /// 开关存好以后，哪一处要跟着变
    enum Part { case app, touchLayer, pointer }

    /// 离屏渲染不查询外部 AI 服务，不观察用户目录。
    let preview: Bool
    init(preview: Bool) { self.preview = preview }

    // MARK: 权限（只查不问，不弹窗）

    @Published var axTrusted = AX.isTrusted
    @Published var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var speechStatus = SFSpeechRecognizer.authorizationStatus()

    /// 主窗口每秒查一次（设置窗口看得见时）。没变的值不写回去：@Published 哪怕写的是同一个值也会让整个设置页重算、重排一遍，
    /// 以前窗口最小化着也照样每秒重排，空闲时主线程常年占着 30% 左右
    func refresh() {
        guard !preview else { return }
        let ax = AX.isTrusted
        if ax != axTrusted { axTrusted = ax }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != micStatus { micStatus = mic }
        let sp = SFSpeechRecognizer.authorizationStatus()
        if sp != speechStatus { speechStatus = sp }
    }

    // MARK: 开关。先存进 Settings 再 apply：跟着变的那一处读的是 Settings

    @Published var enabled = Settings.shared.enabled { didSet { guard !preview else { return }; Settings.shared.enabled = enabled; apply(.app) } }
    @Published var desktopEnabled = Settings.shared.desktopEnabled { didSet { guard !preview else { return }; Settings.shared.desktopEnabled = desktopEnabled; apply(.touchLayer) } }
    @Published var headerEnabled = Settings.shared.headerEnabled { didSet { guard !preview else { return }; Settings.shared.headerEnabled = headerEnabled; apply(.touchLayer) } }
    @Published var voiceTyping = Settings.shared.voiceTypingEnabled { didSet { guard !preview else { return }; Settings.shared.voiceTypingEnabled = voiceTyping; apply(.app) } }
    @Published var voiceTypingLongPress = Settings.shared.voiceTypingLongPress { didSet { Settings.shared.voiceTypingLongPress = voiceTypingLongPress } }
    @Published var fullscreenGestures = Settings.shared.fullscreenGestures { didSet { guard !preview else { return }; Settings.shared.fullscreenGestures = fullscreenGestures; apply(.touchLayer) } }
    @Published var trackpadLongPress = Settings.shared.trackpadLongPress { didSet { guard !preview else { return }; Settings.shared.trackpadLongPress = trackpadLongPress; apply(.pointer) } }
    @Published var mouseLongPress = Settings.shared.mouseLongPress { didSet { guard !preview else { return }; Settings.shared.mouseLongPress = mouseLongPress; apply(.pointer) } }
    @Published var aiTwoFinger = Settings.shared.aiGestureTwoFinger { didSet { Settings.shared.aiGestureTwoFinger = aiTwoFinger } }
    @Published var aiInputMode = Settings.shared.aiInputMode { didSet { Settings.shared.aiInputMode = aiInputMode } }
    @Published var longPress = Settings.shared.longPressDuration { didSet { Settings.shared.longPressDuration = longPress } }

    /// 让手势、菜单栏跟着变，由 SettingsModel 实现
    func apply(_ part: Part) {}
}
