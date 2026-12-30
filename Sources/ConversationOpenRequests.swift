import Foundation

/// 主线程上按本机对话 ID 排他打开。先占位再回放，避免快速连点创建两个相同的服务会话。
/// 若用户在接回途中关窗又重开，等旧回调完成清理后只重开一次。
final class ConversationOpenRequests {
    enum Route { case reveal, wait, open }
    private var pending = Set<UUID>()
    private var reopen: [UUID: () -> Void] = [:]

    func begin(_ id: UUID) -> Bool { pending.insert(id).inserted }
    /// 正在按记录重开、会话还没接上
    func isPending(_ id: UUID) -> Bool { pending.contains(id) }

    func route(_ id: UUID, hasCard: Bool, running: Bool, connected: Bool?, retry: @escaping () -> Void) -> Route {
        if hasCard && (pending.contains(id) || (connected ?? running)) { return .reveal }
        if pending.contains(id) {
            reopen[id] = retry
            return .wait
        }
        return .open
    }

    func finish(_ id: UUID) {
        guard pending.remove(id) != nil else { return }
        reopen.removeValue(forKey: id)?()
    }
}
