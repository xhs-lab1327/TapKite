// AgentShelfOpenList.swift — 开着的对话记在偏好设置里（重启 / 重新安装后照样放回胶囊架）
import Foundation

final class AgentShelfOpenList {
    /// 上次记下的（没变就不写）；启动后放回之前不记，免得把上次的单子盖掉
    private var saved: [AgentOpenConversation]?
    private(set) var loaded = false
    /// 启动后正一个一个放回（AgentConversations.restoreOpenConversations）：放完之前不记，免得中途结束时只剩放回了的那几个
    var restoring = false

    /// 开着的变了就记下来
    func save(_ list: [AgentOpenConversation], key: String) {
        guard list != saved else { return }
        saved = list
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: key) }
    }

    /// 启动时取出上次开着的（只取一次；之后才开始记）。key = nil：不记，测试里
    func take(key: String?) -> [AgentOpenConversation] {
        guard !loaded else { return [] }
        loaded = true
        guard let key, let d = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([AgentOpenConversation].self, from: d) else { return [] }
        return list
    }
}
