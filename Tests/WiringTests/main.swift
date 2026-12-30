// WiringTests — 跨功能的接线（Sources/AppWiring.swift）：每一样都真的接上了。漏接时应用照样能编译、能启动，只是功能悄悄没了，所以单独查
import Cocoa

var passed = 0, failed = 0
func check(_ ok: Bool, _ name: String, line: Int = #line) {
    if ok { passed += 1 } else { failed += 1; print("✗ \(name)（第 \(line) 行）") }
}
Log.toFile = false

// 接之前：都是安全的空值，不崩
check(Conversations.host == nil && Conversations.isIdle, "对话没接上时算空闲")
Conversations.open(UUID())
check(ACPRewriter.agentMemory == nil, "记忆说明要等启动时接")
check(!ACPRewriter.agentInstructions().contains("MEMORY.md 当前内容"), "没接上时说明里没有记忆")
var refused = false
WorkspaceTaskConnection.prepare(.codex, false) { if case .failure = $0 { refused = true } }
check(refused, "任务会话没接上时当场回绝，不会一直等")
check(!AgentCardShell.pointerHiddenByTouch(), "指针默认算没藏起来")

var applied = 0
AppWiring.connect(applyEnabled: { applied += 1 })

check(Conversations.host === Coordinator.shared, "对话接到 Coordinator")
check(Conversations.isIdle == Coordinator.shared.isIdle, "空闲与否问的是 Coordinator")
let text = ACPRewriter.agentInstructions()
check(text.contains("MEMORY.md 当前内容") && text.contains(AgentMemory.guide().prefix(200)), "给 Agent 的说明里带上记忆的规则和索引")
check(text.contains(AICardProtocol.agentGuide.prefix(40)), "原来的卡片说明还在")
SettingsModel.applyEnabled()
check(applied == 1, "设置里的开关叫得到应用")

// 手势开关：先存进 Settings 再让别处跟着变，顺序反了那一处读到的就是旧值
final class SwitchRecorder: GestureSettings {
    var log: [String] = []
    override func apply(_ part: Part) {
        let s = Settings.shared
        log.append("\(part) \(s.enabled) \(s.headerEnabled) \(s.desktopEnabled) \(s.voiceTypingEnabled) \(s.fullscreenGestures) \(s.trackpadLongPress) \(s.mouseLongPress)")
    }
}
do {
    let s = Settings.shared
    func all(_ on: Bool) {
        s.enabled = on; s.headerEnabled = on; s.desktopEnabled = on; s.voiceTypingEnabled = on
        s.fullscreenGestures = on; s.trackpadLongPress = on; s.mouseLongPress = on
    }
    let saved = (s.enabled, s.headerEnabled, s.desktopEnabled, s.voiceTypingEnabled, s.fullscreenGestures, s.trackpadLongPress, s.mouseLongPress)
    let ai = s.aiGestureTwoFinger, mode = s.aiInputMode, hold = s.longPressDuration, input = s.voiceTypingLongPress
    all(true)
    let g = SwitchRecorder(preview: false)
    g.enabled = false; g.headerEnabled = false; g.desktopEnabled = false; g.voiceTyping = false
    g.fullscreenGestures = false; g.trackpadLongPress = false; g.mouseLongPress = false
    check(g.log == ["app false true true true true true true", "touchLayer false false true true true true true",
                    "touchLayer false false false true true true true", "app false false false false true true true",
                    "touchLayer false false false false false true true", "pointer false false false false false false true",
                    "pointer false false false false false false false"], "七个开关都是先存好再通知，通知的地方没变")
    g.log = []
    g.aiTwoFinger = !ai; g.voiceTypingLongPress = !input; g.aiInputMode = "typing"; g.longPress = 0.7
    check(g.log.isEmpty && s.aiGestureTwoFinger == !ai && s.voiceTypingLongPress == !input && s.aiInputMode == "typing" && s.longPressDuration == 0.7,
          "用到时才读的四样只存不通知")
    check(g.way == .type, "唤起后打字，练习跟着用打字")
    all(true)
    let p = SwitchRecorder(preview: true)
    p.enabled = false; p.headerEnabled = false; p.voiceTyping = false; p.mouseLongPress = false
    check(p.log.isEmpty && s.enabled && s.headerEnabled && s.voiceTypingEnabled && s.mouseLongPress, "离屏预览不存也不通知")
    (s.enabled, s.headerEnabled, s.desktopEnabled, s.voiceTypingEnabled, s.fullscreenGestures, s.trackpadLongPress, s.mouseLongPress) = saved
    s.aiGestureTwoFinger = ai; s.aiInputMode = mode; s.longPressDuration = hold; s.voiceTypingLongPress = input

    // SettingsModel 继承自它：两边的状态变了，看着 m 的界面都要重画
    let m = SettingsModel(preview: true)
    var redraws = 0
    let watch = m.objectWillChange.sink { redraws += 1 }
    m.enabled.toggle(); m.micStatus = .denied
    check(redraws == 2, "开关和权限变了，设置页会重画")
    m.shown += 1
    check(redraws == 3, "主窗口自己的状态变了也会重画")
    m.navigate(.permissions)
    let mic = m.micStatus
    m.refresh()
    check(m.micStatus == mic, "离屏预览不去查系统权限")
    watch.cancel()
}
check(PracticeService.Hold.first(preparing: true, starting: true, startFailed: true, failed: true) == .preparing
      && PracticeService.Hold.first(preparing: false, starting: true, startFailed: true, failed: true) == .checking
      && PracticeService.Hold.first(preparing: false, starting: false, startFailed: true, failed: true) == .startFailed
      && PracticeService.Hold.first(preparing: false, starting: false, startFailed: false, failed: true) == .failed
      && PracticeService.Hold.first(preparing: false, starting: false, startFailed: false, failed: false) == nil, "还不能练的几种原因按先后说")
check(FloatingTouchReporter.sink == nil, "触控层没开时浮窗手指不用报")

print(failed == 0 ? "全部通过：\(passed) 项" : "失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
