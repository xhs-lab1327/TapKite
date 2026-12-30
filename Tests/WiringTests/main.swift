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

print(failed == 0 ? "全部通过：\(passed) 项" : "失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
