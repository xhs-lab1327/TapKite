// 新建任务必须在同一个已接入本机任务工具的会话中发送。检查时不交出草稿。
import Foundation

struct WorkspaceTaskConnection {
    struct Session {
        let agent: RewriteAgent
        let hasTaskTool: Bool
        let submit: (String) -> Bool
        let discard: () -> Void
    }

    typealias Reply = (Result<Session, Error>) -> Void
    var available: () -> Bool
    var connect: (RewriteAgent, Bool, @escaping Reply) -> Void
    /// 外层上限从点击发送开始，已包含建会话后等待工具目录的时间。
    static let checkLimitSeconds = 90
    var timeout: TimeInterval = TimeInterval(WorkspaceTaskConnection.checkLimitSeconds)

    /// 开一个接了任务工具的会话；启动时由 AppWiring 接上
    static var prepare: (RewriteAgent, Bool, @escaping Reply) -> Void = { _, _, done in
        Log.info("任务会话还没接上（AppWiring.connect 没有跑）")
        done(.failure(ACPRewriteError.cancelled))
    }
    static let local = Self(available: { ACPRewriter.agentMCP != nil && TapKiteMCPServer.shared.isRunning },
                            connect: { prepare($0, $1, $2) })
    static let preview = Self(available: { true }, connect: { _, _, done in done(.failure(ACPRewriteError.cancelled)) })
}

enum WorkspaceTaskPhase: Equatable {
    case editing, checking(UUID), changed, cancelled, unavailable, missingTools, connectionFailed, timedOut

    var checking: Bool {
        if case .checking = self { return true }
        return false
    }
}

extension SettingsModel {
    func beginTaskComposer() {
        guard page == .tasks, !composingTask else { return }
        taskPhase = .editing
        refreshAgent()
        composingTask = true
    }

    func switchTaskService() {
        resumeTaskAfterSettings = true
        navigate(.ai)
    }

    func cancelTaskCheck(_ reason: WorkspaceTaskPhase = .cancelled) {
        if taskPhase.checking { taskPhase = reason }
    }

    var taskServiceReady: Bool { modelAgent.unattendedMode != nil && canUseCurrentService }

    func submitTaskDraft() {
        let draft = taskDraft
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard page == .tasks, composingTask, !taskPhase.checking, !text.isEmpty, taskServiceReady else { return }
        guard taskConnection.available() else { taskPhase = .unavailable; return }

        let agent = modelAgent, selection = rewriteAgent, keep = keepHistory
        let check = WorkspaceTaskPhase.checking(UUID())
        taskPhase = check
        DispatchQueue.main.asyncAfter(deadline: .now() + taskConnection.timeout) { [weak self] in
            if self?.taskPhase == check { self?.taskPhase = .timedOut }
        }
        // 会话完成回调在主线程。取消、切换或改稿会使本轮检查失效，包括改回相同文字的情形。
        taskConnection.connect(agent, keep) { [weak self] result in
            guard let self, self.taskPhase == check else {
                if case .success(let session) = result { session.discard() }
                return
            }
            guard case .success(let session) = result else { self.taskPhase = .connectionFailed; return }
            guard self.page == .tasks, self.composingTask, self.taskDraft == draft, self.keepHistory == keep,
                  self.rewriteAgent == selection, self.modelAgent == agent, self.taskServiceReady, session.agent == agent else {
                session.discard()
                self.taskPhase = .changed
                return
            }
            guard session.hasTaskTool, self.taskConnection.available() else {
                session.discard()
                self.taskPhase = .missingTools
                return
            }
            guard session.submit(text) else {
                session.discard()
                self.taskPhase = .connectionFailed
                return
            }
            self.taskPhase = .editing
            self.taskDraft = ""
            self.composingTask = false
        }
    }
}
