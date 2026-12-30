// RecordHost.swift — 设置页在后台接着办、自动任务发回一份对话（RecordDriver 要上层做的几样，见 RecordDriver.swift）
import Foundation

final class RecordHost: RecordDriverHost {
    private unowned let conversations: AgentConversations

    init(_ conversations: AgentConversations) { self.conversations = conversations }

    func lookup(_ record: UUID) -> RecordLookup {
        let keep = Settings.shared.keepHistory
        guard let rec = History.shared.conversation(record) else { return RecordLookup(exists: false, keepHistory: keep, backendReady: false) }
        // 和 continueConversation 一样：记着的那个后端还能用就接回原来的会话；接不回来 / 没记着就用现在生效的后端新开一个。两个都用不了才算不能用
        let stored = rec.backend.flatMap(RewriteAgent.init(rawValue:))
        let ready = stored.map { AIAgentSelector.ready($0) } == true || AIAgentSelector.ready(AIAgentSelector.effective)
        let interjected = rec.interjectionFlags(notSaid: AICardReplay.notSaidByUser)
        let turns = rec.turns.enumerated().map { i, t in
            AICardReplay.Turn(user: t.role == .user, text: t.role == .user ? t.text : (t.raw ?? t.text), interject: interjected[i])
        }
        return RecordLookup(exists: true, keepHistory: keep, backendReady: ready, turns: turns, states: rec.cardStates ?? [:])
    }

    /// 直接收在胶囊架上、在跑（reopenOnShelf 的 .running）：接上会话后在这张卡上发
    func reopenOnShelf(_ record: UUID, hidden: Bool, draft: RecordDraft?, then: @escaping (AgentCardShell) -> Void) -> AgentCardShell? {
        conversations.reopenOnShelf(record, as: .running, hidden: hidden, draft: draft) { t in then(t.card.impl) }?.impl
    }

    /// 报告底部的追问、待办「接着办」都有自己的输入来源，绝不消费浮卡输入框里的待发内容。
    func sendRecordText(_ text: String, to record: UUID, on shell: AgentCardShell) -> Bool {
        guard Settings.shared.keepHistory, let source = History.shared.conversation(record),
              !shell.isClosing, shell.conversationKey == record.uuidString,
              let thread = conversations.agentCards.values.first(where: { $0.card.impl === shell && $0.log.id == record }),
              !thread.session.needsReopen, thread.log.accepts(source, backend: thread.session.agent.rawValue,
                                                           sessionId: thread.session.id) else { return false }
        shell.acknowledgeOutstanding()
        conversations.say(text, thread: thread, includeCardDraft: false)
        return true
    }

    func recordSteers(_ record: UUID, on shell: AgentCardShell) -> Bool {
        conversations.agentCards.values.first { $0.card.impl === shell && $0.log.id == record }?.session.supportsSteering ?? false
    }

    /// 自动任务发回这份对话的一轮（RecordDriver.event）：空着的开新的一轮——和后台的东西跑完、Agent 自己接着做的那种一样，
    /// 问题那行写「自动任务有新情况：…」，不算你说了话；正在跑的当插话塞进这一轮（等你确认的权限不因此作废，那是你说话时才有的规矩）
    func sendRecordEvent(_ event: RecordEvent, to record: UUID, on shell: AgentCardShell, interject: Bool) -> Bool {
        guard Settings.shared.keepHistory, let source = History.shared.conversation(record),
              !shell.isClosing, shell.conversationKey == record.uuidString,
              let t = conversations.agentCards.values.first(where: { $0.card.impl === shell && $0.log.id == record }),
              !t.session.needsReopen, t.log.accepts(source, backend: t.session.agent.rawValue, sessionId: t.session.id) else { return false }
        let card = t.card, session = t.session, log = t.log
        if card.isRunning {
            guard interject, session.supportsSteering else { return false }
            Log.info("自动任务插话：「\(event.question.prefix(40))」")
            card.interject(event.question, steering: true)
            t.lastActive = Date()
            log.commit()
            log.user(event.question, interject: true)
            session.steer(log.outgoing(event.prompt))
        } else {
            guard !interject else { return false }
            Log.info("自动任务开了一轮：\(event.question.prefix(40))")
            card.beginAgentRound(event.question)
            t.checkpoint = nil
            card.setRunning(true)
            t.lastActive = Date()
            log.commit()
            log.user(event.question)
            let hidden = card.hiddenContext(includeLedger: true)
            session.send([t.takeDiscardNote(), hidden, log.outgoing(event.prompt)].compactMap { $0 }.joined(separator: "\n\n"), images: [])
        }
        return true
    }

    func reveal(_ record: UUID) { conversations.openConversation(record) }
}
