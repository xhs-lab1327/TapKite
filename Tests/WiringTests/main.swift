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
check(FloatingTouchReporter.sink == nil, "触控层没开时浮窗手指不用报")

// 对话要别处做的几样（AppWiring.conversations）
let links = Coordinator.shared.conversations.links
check(links.workDir() == AgentMemory.root && FileManager.default.fileExists(atPath: AgentMemory.root.path), "Agent 在记忆所在的目录启动")
check(links.prompt.extraScenes(["甲"]) == ComposerPrompt.extraScenes(["甲"]) && links.prompt.attachments(["/a"]) == ComposerPrompt.attachments(["/a"]),
      "另外指的几处、附件的写法和字条一样")
let record = ConversationRecord(agent: "测试", turns: [ConversationTurn(role: .user, text: "第一问")])
check(links.recordTitle(record) == WorkspaceRecord.conversation(record).title, "对话记录的标题和记录页一样")
check(links.service() == Coordinator.shared.recordService, "在后台接着办时认得现在的 AI 服务")
let revision = links.service().revision
Coordinator.shared.aiServiceChanged(to: nil)
check(links.service().revision == revision + 1, "AI 服务换过就认得出来")
let card = AgentCard(AgentCardShell(appBundleID: nil))
check(!links.isFollowingUp(card.impl) && !Coordinator.shared.conversations.acceptsFollowUp(card), "没在对着卡片说话；没接上会话的卡片接不住")
var inserted: AgentInsertOutcome?
links.insert("字", nil) { inserted = $0 }
let deadline = Date().addingTimeInterval(3)
while inserted == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
if case .copied(nil)? = inserted { check(true, "插入接上了") } else { check(false, "插入接上了：发起时不在输入框上就复制") }
check(RecordDriver.start(host: Coordinator.shared.conversations.records).host === Coordinator.shared.conversations.records, "在后台接着办交给对话那边")

// 语音、AI 手势、字条互相要对方做的几样（VoiceSessionHost / AIGestureHost / ComposerSessionHost，都由 Coordinator 转交）
let c = Coordinator.shared, note = Composer.shared
c.voice.connect()
check(SpeechEngine.shared.onPartial != nil && SpeechEngine.shared.onLevel != nil && SpeechEngine.shared.onAutoEnd != nil
      && SpeechEngine.shared.onError != nil && MicLevelMonitor.shared.onLevel != nil, "识别的字、音量、说完、出错都接到语音会话")
c.note.connect()
check(note.route != nil && note.submit != nil && note.pickScene != nil && note.pickKeys != nil, "字条的去向、发出、指一处、快捷键提示都接上了")
var asked = 0
c.prepareAIGesture = { asked += 1; return false }
let granted = TouchLayer.shared.hasGlobalAccess
TouchLayer.shared.hasGlobalAccess = { true }
Settings.shared.enabled = true
let draft = Composer.Draft(text: "问", destination: .new, field: nil, scenes: [], files: [], anchor: .zero, owner: nil)
check(note.submit?(draft) == false && asked == 1, "字条发出前问过 AI 服务准备好没有，没准备好就不发")
c.touchLayerAIBegan(at: .zero)
check(asked == 2 && c.ai.aiGesture == nil && c.isIdle, "AI 手势开始前问的是同一处，没准备好就不开始")
TouchLayer.shared.hasGlobalAccess = granted
links.followUpVoice(card, .tap)
check(c.voice.followUpCard == nil && c.isIdle && !(c as VoiceSessionHost).acceptsFollowUp(card), "卡片的麦克风接到语音会话；没接上会话的卡片不开麦克风")
c.ai.beginFromNote(agent: AIAgentSelector.effective)
check(!c.isIdle, "AI 手势开始了就不算空闲")
let session = c.voice.sessionID
c.voice.cancelSession()
check(c.ai.aiGesture == nil && c.isIdle && c.voice.sessionID == session + 1, "取消语音把 AI 手势一起收掉")
let esc = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)!
check(c.escapeKey.handleKey(.keyDown, esc) != nil && c.voice.sessionID == session + 1, "没在听时 esc 放行，什么都不取消")

print(failed == 0 ? "全部通过：\(passed) 项" : "失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
