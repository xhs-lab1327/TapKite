import Foundation

/// 跨功能的接线：各功能要用别处的东西，由这里在启动时传进去。漏接一样，WiringTests 会没过
enum AppWiring {
    static func connect(applyEnabled: @escaping () -> Void) {
        Conversations.host = Coordinator.shared
        ACPRewriter.agentMemory = (AgentMemory.located, AgentMemory.guide)
        WorkspaceTaskConnection.prepare = { Coordinator.shared.prepareTaskSession(agent: $0, keep: $1, completion: $2) }
        AgentCardShell.pointerHiddenByTouch = { CursorHider.isHidden }
        SettingsModel.applyEnabled = applyEnabled
    }
}

extension Coordinator: ConversationHost {
    func resumeConversation(_ id: UUID) { continueConversation(id) }
}
