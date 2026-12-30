// 其它项目的进展的设置：开不开、算哪些 Agent、哪些项目
import Foundation

/// 设置中的「其它项目的进展」默认开启。只从已勾选的项目和来源生成这一节的会话摘录。
struct AgentSessionsConfig: Codable, Equatable {
    var enabled = true
    /// 勾上的 Agent（AgentSessions.claudeCode / .codex）
    var agents: [String] = AgentSessions.allAgents
    /// 勾上的项目（项目根目录的绝对路径）
    var projects: [String] = []
    /// 见过的项目：第一次打开时发现的、之后在设置里列出过的。之后新出现的不自动算进来，日报「这一轮整理」里提一句
    var known: [String] = []
    /// 首选区间结束的时间。即使当时没有项目，以后也不自动勾新项目
    var firstOn: Date? = nil
    /// 首次进入 TapKite 或主动查看范围时冻结候选区间，避免后台几天后才跑，把新项目也自动选上。
    var initialThrough: Date? = nil

    static let defaultsKey = "agentSessions"
    static let initialized = Notification.Name("TapKite.agentSessionsInitialized")
    /// 已经运行的整理也要及时看见缩小后的范围，不能只在下一次调度前读取。
    static let changed = Notification.Name("TapKite.agentSessionsChanged")
    /// 测试换成临时的
    static var defaults: UserDefaults = .standard

    static func load() -> AgentSessionsConfig {
        guard let stored = defaults.object(forKey: defaultsKey) else { return AgentSessionsConfig() }
        // 有旧设置却读不出来时，不用默认值扩大范围。
        guard let d = stored as? Data, let c = try? JSONDecoder().decode(AgentSessionsConfig.self, from: d) else { return AgentSessionsConfig().turningOff() }
        return c
    }

    static func save(_ c: AgentSessionsConfig) {
        guard let d = try? JSONEncoder().encode(c) else { return }
        defaults.set(d, forKey: defaultsKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// 打开总开关：第一次打开时把当时发现的项目都勾上、都记成见过（用户当场能去掉）；以后再打开不动勾选
    func turningOn(discovered: [String], now: Date) -> AgentSessionsConfig {
        var c = self
        c.enabled = true
        if c.firstOn == nil {
            c.firstOn = c.initialThrough ?? now
            c.initialThrough = nil
            for r in discovered where !c.known.contains(r) && !c.projects.contains(r) { c.projects.append(r) }
        }
        for r in discovered where !c.known.contains(r) { c.known.append(r) }
        return c
    }

    func turningOff() -> AgentSessionsConfig { var c = self; c.enabled = false; return c }

    func limitingInitialSelection(through now: Date) -> AgentSessionsConfig {
        guard enabled, firstOn == nil, initialThrough == nil else { return self }
        var c = self
        c.initialThrough = now
        return c
    }

    /// 升级用户和关闭后首次启用的用户可能没有预先冻结的日期，也要核对真实事件。
    func initialCutoff(at now: Date) -> Date? {
        firstOn == nil ? (initialThrough ?? now) : nil
    }

    /// 查找期间可能取消某个来源。只勾选至少有一个来源仍在范围内的项目。
    func initialSelection(_ found: [AgentDiscoveredProject], now: Date) -> AgentSessionsConfig {
        guard enabled, let limit = initialCutoff(at: now) else { return self }
        let roots = found.filter { project in
            guard (AgentScan.discoveryStart(limit)...limit).contains(project.last) else { return false }
            return project.agents.contains { includes(agent: $0) }
        }.map(\.root)
        return turningOn(discovered: roots, now: now)
    }

    /// 发现项目在后台做，提交和设置页的写入都在主线程。若用户已改过范围，始终用最新的。
    static func initializeForScan(_ found: [AgentDiscoveredProject], now: Date) -> AgentSessionsConfig {
        let current = load()
        let initial = current.initialSelection(found, now: now)
        guard current != initial else { return current }
        save(initial)
        NotificationCenter.default.post(name: initialized, object: nil)
        return initial
    }

    func setting(project root: String, on: Bool) -> AgentSessionsConfig {
        var c = self
        c.projects.removeAll { $0 == root }
        if on { c.projects.append(root) }
        if !c.known.contains(root) { c.known.append(root) }
        return c
    }

    func setting(agent id: String, on: Bool) -> AgentSessionsConfig {
        var c = self
        c.agents.removeAll { $0 == id }
        if on { c.agents.append(id) }
        return c
    }

    /// 设置页列出过的项目都算见过：你看过、没勾的就是不要，日报里不再提
    func seeing(_ roots: [String]) -> AgentSessionsConfig {
        var c = self
        for r in roots where !c.known.contains(r) { c.known.append(r) }
        return c
    }

    func includes(project root: String) -> Bool { projects.contains(root) }
    func includes(agent id: String) -> Bool { agents.contains(id) }
}
