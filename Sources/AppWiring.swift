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

    /// Agent 的启动目录 ~/tapkite：生成的文件放 ~/tapkite/work，记忆在 ~/tapkite/memory（见 AgentMemory）；需要时它也会到别的目录工作
    private static let agentWorkDir: URL = {
        AgentMemory.ensureLayout()
        return AgentMemory.root
    }()

    /// 「插入到 <App>」用语音输入那一套读写输入框
    private static let inserter = AgentInserter<TextFocus>(
        flow: AgentInsertFlow(alive: FieldInsertion.alive, focused: FieldInsertion.focused, read: FieldInsertion.read, insert: FieldInsertion.insert,
                              write: FieldInsertion.write, undoKey: FieldInsertion.undoKey, appName: { $0.appName }),
        frame: FieldInsertion.frame, summary: { $0.summary }, prepare: FieldInsertion.prepare)

    /// 对话要的：记忆、对话记录的标题、字条的写法、输入框、麦克风、指一处
    static func conversations(_ c: Coordinator) -> AgentConversations {
        AgentConversations(links: .init(
            prompt: AskPrompt(extraScenes: ComposerPrompt.extraScenes, attachments: ComposerPrompt.attachments),
            workDir: { agentWorkDir },
            describeSession: { session, record in
                MemorySources.shared.describe(session: session.id, origin: MemorySourceOrigin(kind: .conversation, conversation: record,
                                                                                              backend: session.agent.displayName, session: session.id),
                                              waitForSettle: false)
            },
            recordTitle: { WorkspaceRecord.conversation($0).title },
            insert: { text, origin, done in inserter.insertFromCard(text, origin: origin as? TextFocus, done: done) },
            service: { [unowned c] in c.recordService },
            followUpVoice: { [unowned c] card, event in c.followUpVoice(card, event) },
            isFollowingUp: { [unowned c] shell in c.isFollowingUp(shell) },
            carry: { [unowned c] tool, card in
                switch tool {
                case .pick: c.carry.togglePick(card)
                case .shot: c.carry.shoot(card)
                }
            },
            carryEnded: { [unowned c] card in c.carry.ended(card) }))
    }

    /// 对话卡片上「指一处」取的场景：和字条开着时再长按别处一样
    static func carry(_ c: Coordinator) -> CarryCapture {
        CarryCapture(scene: { point, done in
            TextInputProbe.queue.async {
                // 和字条开着时再长按别处一样：按在终端上取画面上的字；按在别的输入框上不当输入框，取那一点的字
                let terminal = TextInputProbe.textFocus(at: point).flatMap { t in
                    t.isWebTerminal || TextInputProbe.terminalBundleIDs.contains(t.bundleID ?? "") ? t : nil
                }
                let s = TextInputProbe.appContext(at: point, target: terminal)
                DispatchQueue.main.async {
                    done(s.map { s in
                        let facts = AskPrompt.facts(s)
                        return CarryCapture.Scene(title: ComposerChips.title(facts), preview: ComposerChips.preview(facts), payload: s, summary: s.summary)
                    })
                }
            }
        }, onCard: { AnswerPanel.shared.contains($0) }, glow: { [unowned c] in c.glowUnderFinger(at: $0) })
    }
}

extension Coordinator: ConversationHost {
    func askAgent(_ q: String) { conversations.askAgent(q) }
    func openConversation(_ id: UUID) { conversations.openConversation(id) }
    func resumeConversation(_ id: UUID) { conversations.continueConversation(id) }
}

extension AppContext: AskScene {
    var shot: AskShot? { image.map { AskShot(path: $0.path, isImage: $0.isImage) } }
}
extension TextFocus: AskField {}
extension AgentCard: CarryTarget {}
