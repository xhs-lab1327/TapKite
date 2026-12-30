// ConversationLog.swift — 一份对话记录怎么边跑边写：正在跑的这一轮、备用会话接替、发给 Agent 前带上的前情
import Foundation

/// 一张 Agent 卡片的对话记录：攒一轮回答（流式累计全文）与用过的工具，一轮结束时写入 History
final class ConversationLog {
    let id: UUID?
    private let history: History
    var reply = ""
    /// 这一轮的原文（结论 + tapkite 块）：从记录重新打开时卡片照样出来
    var raw: String?
    private var tools: [(id: String, title: String)] = []
    /// 有一轮在进行（已发出提问、还没收尾）
    private var active = true
    /// 从记录继续聊：第一句追问前附上的前情
    private var primer: String?
    private struct Replacement {
        let previous: History.SessionVersion
        let backend: String
        let sessionId: String
        var submitted: Date?
    }
    private var replacement: Replacement?
    private(set) var bindingConflict = false

    init(id: UUID?, history: History = .shared) { self.id = id; self.history = history }

    func prepareReplacement(_ version: History.SessionVersion, backend: String, sessionId: String, transcript: String) {
        guard version.record == id else { return }
        replacement = Replacement(previous: version, backend: backend, sessionId: sessionId)
        primer = transcript
    }

    func accepts(_ source: ConversationRecord, backend: String, sessionId: String) -> Bool {
        guard id == source.id, !bindingConflict else { return false }
        if let replacement {
            return replacement.backend == backend && replacement.sessionId == sessionId &&
                history.sessionVersion(source.id) == replacement.previous
        }
        return source.backend == backend && source.sessionId == sessionId
    }

    /// 前情已随用户输入交给当前会话。只有本轮收到正文或正常结束，才认定备用会话已接续。
    /// 未发送、失败、取消、仅有思考或工具进度都不能抢占原绑定。失败后重试需再次携带前情。
    func observeReplacement(_ event: AgentEvent) -> Bool? {
        guard let replacement, let updated = replacement.submitted, let id else { return nil }
        switch event {
        case .message(let body) where body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            return nil
        case .message, .turnEnded(stopReason: "end_turn"):
            self.replacement = nil
            let bound = history.replaceSession(ifCurrent: replacement.previous, updated: updated,
                                               backend: replacement.backend, sessionId: replacement.sessionId)
            bindingConflict = !bound
            return bound
        case .error, .turnEnded:
            self.replacement?.submitted = nil
            primer = history.conversation(id)?.transcript
        default: break
        }
        return nil
    }

    private func markSubmission() {
        guard replacement != nil, let id else { return }
        replacement?.submitted = history.conversation(id)?.updated
    }

    /// interject：上一段回答还在跑时说的（卡片上是同一轮里的一句插话）
    func user(_ text: String, interject: Bool = false) {
        history.appendTurn(id, ConversationTurn(role: .user, text: text, interject: interject))
        reply = ""
        raw = nil
        tools = []
        active = true
    }

    /// 多久存一次正在跑的这一段
    static let stageEvery: TimeInterval = 3
    private var stageDue = false

    /// 正在跑的这一段边跑边存（最多隔 stageEvery 秒一次）：这一轮要到跑完、或者被插话时才正式记下，一轮跑几个小时的，
    /// 中间进程被直接结束（重新安装、崩溃）就整轮都没了 —— 卡片、回答、用过的工具都在这一段里
    func stage() {
        guard active, !stageDue else { return }
        stageDue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stageEvery) { [weak self] in self?.stageNow() }
    }

    func stageNow() {
        stageDue = false
        guard active else { return }
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !tools.isEmpty else { return }
        history.stageTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), raw: r?.isEmpty == false && r != t ? r : nil))
    }

    func tool(_ toolID: String, _ title: String) {
        if let i = tools.firstIndex(where: { $0.id == toolID }) { tools[i].title = title } else { tools.append((toolID, title)) }
    }

    /// 作废的工具调用（没执行过）：不记
    func untool(_ toolID: String) {
        tools.removeAll { $0.id == toolID }
    }

    func commit(error: String? = nil) {
        guard active || error != nil else { return }
        active = false
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { reply = ""; raw = nil; tools = [] }
        guard !t.isEmpty || !tools.isEmpty || error != nil else { return }
        history.appendTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), error: error,
                                                raw: r?.isEmpty == false && r != t ? r : nil))
    }

    /// 用户改了第 index 句（从 0 数）：记录里删掉它和之后的轮次、记下新的一句，返回要发给 Agent 的文字。
    /// 还在同一个会话里（Agent 记得自己按原话做过什么），所以告诉它以新的为准
    func rewind(toUser index: Int, with text: String, replacing old: String) -> String {
        // 用户可能在备用会话第一条回复到达之前就改写了问题。restart 会取消原轮，新轮仍要带上有效前情。
        let primed = replacement != nil
        history.truncateConversation(id, fromUserTurn: index)
        if primed, let id, let rec = history.conversation(id) {
            // 从记录继续、还没发过话：前情换成删过之后的，直接发新的一句
            let p = rec.transcript
            primer = p.isEmpty ? nil : p
        }
        user(text)
        if primed { return outgoing(text) }
        let was = old.count > 300 ? String(old.prefix(300)) + "…" : old
        return "【用户修改了之前说的话】用户把「\(was)」改成了下面这句。以这句为准：从原来那句起的对话（包括你的回答）都作废，不要再参考；"
            + "如果在那之后你已经改动了文件或做了别的操作，先简短说明（需要时撤回）。\n\n【用户说的话】\n\(text)"
    }

    /// 卡片上点的按钮升成了正式的一轮：补记一问一答（这一轮的回答没经过 user() / commit()）
    func action(question: String, reply: String, raw: String) {
        history.appendTurn(id, ConversationTurn(role: .user, text: question))
        let t = reply.trimmingCharacters(in: .whitespacesAndNewlines), r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        history.appendTurn(id, ConversationTurn(role: .assistant, text: t, tools: tools.map(\.title), raw: r.isEmpty || r == t ? nil : r))
        self.reply = ""; self.raw = nil; tools = []
    }

    /// 卡片按钮的隐藏消息：前情还没发过就带上（不算用户的一句话）
    func outgoingHidden(_ text: String) -> String {
        markSubmission()
        guard let p = primer else { return text }
        primer = nil
        return "下面是你和用户之前的一段对话（用户从记录里打开，接着做）：\n\n\(p)\n\n\(text)"
    }

    /// 实际发给 Agent 的文字
    func outgoing(_ text: String) -> String {
        markSubmission()
        guard let p = primer else { return text }
        primer = nil
        return "下面是你和用户之前的一段对话（用户从记录里打开，接着聊）：\n\n\(p)\n\n【用户接着说】\n\(text)"
    }
}
