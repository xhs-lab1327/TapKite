import Foundation

/// 对话给别的功能用的公开接口。实现是 Coordinator，启动时由 AppWiring 接上
protocol ConversationHost: AnyObject {
    /// 没在听、没在处理手势
    var isIdle: Bool { get }
    /// 开一份新对话问这句
    func askAgent(_ q: String)
    /// 把这份对话打开拿到手边
    func openConversation(_ id: UUID)
    /// 照记录接着这份对话
    func resumeConversation(_ id: UUID)
}

enum Conversations {
    static weak var host: ConversationHost?

    static var isIdle: Bool { connected?.isIdle ?? true }
    static func ask(_ q: String) { connected?.askAgent(q) }
    static func open(_ id: UUID) { connected?.openConversation(id) }
    static func resume(_ id: UUID) { connected?.resumeConversation(id) }

    private static var connected: ConversationHost? {
        if host == nil { Log.info("对话还没接上（AppWiring.connect 没有跑）") }
        return host
    }
}
