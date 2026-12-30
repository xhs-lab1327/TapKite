// ACPModelOptions.swift — 模型、推理强度、权限档位的偏好和可选项：读设置里选的，存从适配器学到的
import Foundation

// MARK: - 偏好（直接读 UserDefaults；键名见回报，Settings 里可加同名属性）

struct ACPPrefs {
    var codexModel: String      // 没选过 = 最新的 Luna（见 ACPModelKeys.defaultModel）；仍为空 = 跟随 ~/.codex/config.toml
    var codexEffort: String     // low / medium / high …
    var codexFast: Bool         // Codex「Fast mode」：约 1.5 倍速度，但消耗更多额度
    var claudeModel: String     // haiku / sonnet / opus / default …
    var claudeEffort: String    // low / medium / high …
    /// 自带 ACP 的那几个（agy / kimi / dsh）：模型留空 = 跟随它自己的配置
    var others: [RewriteAgent: (model: String, effort: String)] = [:]

    static func load() -> ACPPrefs {
        let d = UserDefaults.standard
        func s(_ k: String, _ def: String) -> String {
            (d.object(forKey: k) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? def
        }
        let cx = ACPModelKeys.fast(.codex), cxDef = ACPModelKeys.fastDefault(.codex)
        let cl = ACPModelKeys.fast(.claude), clDef = ACPModelKeys.fastDefault(.claude)
        let codexModel = s(cx.model, cxDef.model)
        var p = ACPPrefs(codexModel: codexModel.isEmpty ? ACPModelKeys.defaultModel(.codex, fast: true) : codexModel,
                         codexEffort: s(cx.effort, cxDef.effort),
                         codexFast: d.object(forKey: "rewriteCodexFastMode") as? Bool ?? false,
                         claudeModel: s(cl.model, clDef.model),
                         claudeEffort: s(cl.effort, clDef.effort))
        for a in RewriteAgent.allCases where a.direct != nil {
            let k = ACPModelKeys.fast(a), def = ACPModelKeys.fastDefault(a)
            p.others[a] = (s(k.model, def.model), s(k.effort, def.effort))
        }
        return p
    }

    /// 希望 session 生效的配置项：按 id 或 category 匹配 configOptions（模型在强度之前设置）
    func desired(for agent: RewriteAgent) -> [ACPDesiredOption] {
        switch agent {
        case .codex:
            var a: [ACPDesiredOption] = [(["mode"], "mode", ["read-only"])]
            if !codexModel.isEmpty { a.append((["model"], "model", [codexModel])) }
            if !codexEffort.isEmpty { a.append((["reasoning_effort"], "thought_level", [codexEffort])) }
            a.append((["fast-mode"], nil, [codexFast ? "on" : "off"]))
            return a
        case .claude:
            // 权限模式用「每次都问」（default），万一出现工具调用也会走 request_permission 被我们拒绝
            var a: [ACPDesiredOption] = [(["mode"], "mode", ["default"])]
            if !claudeModel.isEmpty { a.append((["model"], "model", [claudeModel])) }
            if !claudeEffort.isEmpty { a.append((["effort"], "thought_level", [claudeEffort])) }
            return a
        case .agy, .kimi, .dsh, .pi:
            // 改写不该动手：有「只规划、不执行」的模式就用它（Kimi 的 plan），没有就用每次都问的（问到了我们一律拒绝）
            var a: [ACPDesiredOption] = [(["mode"], "mode", agent == .kimi ? ["plan", "default"] : ["default"])]
            let o = others[agent] ?? ("", "")
            if !o.model.isEmpty { a.append((["model"], "model", [o.model])) }
            if !o.effort.isEmpty { a.append((["effort", "reasoning_effort", "thought_level"], "thought_level", [o.effort])) }
            return a
        }
    }

    func signature(for agent: RewriteAgent) -> String {
        switch agent {
        case .codex: return "codex|\(codexModel)|\(codexEffort)|\(codexFast)"
        case .claude: return "claude|\(claudeModel)|\(claudeEffort)"
        case .agy, .kimi, .dsh, .pi: return "\(agent.rawValue)|\(others[agent]?.model ?? "")|\(others[agent]?.effort ?? "")"
        }
    }
}

/// Agent 会话用的模型偏好。保留用户的选择，只给留空项补默认值。
struct ACPAgentPrefs {
    var model: String
    var effort: String
    /// 后台整理的那一轮（带着私有目录建的会话）：强度不跟前台设置的低档走，见 tidyEfforts
    var tidy = false

    /// 后台整理用的强度，按优先顺序（取第一个这个模型有的）：前台设成 low / medium 是图回答快，整理没人等、要的是看得细——
    /// 设成低档的按 high 跑（模型没有 high 这一档就照原来的）；没设的、本来就不低的照旧
    static func tidyEfforts(_ effort: String) -> [String] {
        guard !effort.isEmpty else { return [] }
        return ["none", "minimal", "low", "medium"].contains(effort.lowercased()) ? ["high", effort] : [effort]
    }

    static func load(_ agent: RewriteAgent, defaults d: UserDefaults = .standard) -> ACPAgentPrefs {
        let k = ACPModelKeys.agent(agent)
        func s(_ key: String) -> String { (d.string(forKey: key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let model = s(k.model)
        return ACPAgentPrefs(model: model.isEmpty ? ACPModelKeys.defaultModel(agent, fast: false) : model, effort: s(k.effort))
    }

    var desiredModel: [ACPDesiredOption] {
        model.isEmpty ? [] : [(["model"], "model", [model])]
    }

    /// 模型可能不可用，或切换失败。仅在适配器确认已切到目标模型后，才补上它的默认强度。
    func afterModel(_ agent: RewriteAgent, current: String?, unattended: Bool = false) -> [ACPDesiredOption] {
        var a: [ACPDesiredOption] = []
        let effort = self.effort.isEmpty && current == model
            ? ACPModelKeys.defaultEffort(agent, fast: false, model: model) : self.effort
        if !effort.isEmpty { a.append((agent == .claude ? ["effort"] : ["reasoning_effort", "effort", "thought_level"], "thought_level", tidy ? Self.tidyEfforts(effort) : [effort])) }
        // 权限模式放在模型之后：可选的模式取决于模型（不支持 Auto 的模型会被适配器退回 acceptEdits）
        let modes = unattended ? [agent.unattendedMode].compactMap { $0 } : Self.modes(agent, Settings.shared.agentPermission)
        a.append((["mode"], "mode", modes))
        return a
    }

    /// 设置里的权限档位 → 适配器的模式值（按优先顺序；适配器改过名的旧名放后面，取第一个可选的）
    static func modes(_ agent: RewriteAgent, _ permission: String) -> [String] {
        switch (agent, permission) {
        case (.claude, "ask"): return ["default"]                         // 执行命令、改文件前都询问
        case (.claude, "full"): return ["bypassPermissions"]              // 全部放行
        case (.claude, _): return ["auto"]                                // Claude 自行判断：常规操作直接做，危险操作才问
        case (.codex, "ask"): return ["read-only"]                        // 只读沙箱，写文件/联网命令需审批
        case (.codex, "full"): return ["agent-full-access", "full-access"]   // 不设沙箱、从不询问
        case (.codex, _): return ["agent", "auto"]                        // Auto review：自动审核，只有判定为可能不安全的才问
        // 自带 ACP 的：各家的模式名不一样，按它们自己列的来（没有这一档的取最接近的；DeepSeek Harness 没有模式，跳过）
        case (.agy, "ask"): return ["default"]                            // 改文件、跑命令前都问
        case (.agy, _): return ["auto"]                                   // 常规的直接做，撤不回来的才问（它没有「全部放行」的模式）
        case (.kimi, "ask"): return ["default"]
        case (.kimi, "full"): return ["yolo", "auto"]
        case (.kimi, _): return ["auto"]
        case (.dsh, "ask"): return ["default", "ask"]
        case (.dsh, "full"): return ["yolo", "full", "auto"]
        case (.dsh, _): return ["auto"]
        case (.pi, _): return []                                          // Pi 没有权限模式（它不问，直接做）
        }
    }
}

/// 模型偏好的 UserDefaults 键名（设置窗口与 ACP 共用）
enum ACPModelKeys {
    /// 快速判断 / 改写
    static func fast(_ agent: RewriteAgent) -> (model: String, effort: String) {
        ("rewrite\(agent.rawValue.capitalized)Model", "rewrite\(agent.rawValue.capitalized)Effort")       // rewriteClaudeModel / rewriteCodexModel / rewriteAgyModel …
    }
    /// Agent 回答问题
    static func agent(_ agent: RewriteAgent) -> (model: String, effort: String) {
        ("agent\(agent.rawValue.capitalized)Model", "agent\(agent.rawValue.capitalized)Effort")
    }
    /// 快速判断的默认值（未设置过时）
    static func fastDefault(_ agent: RewriteAgent) -> (model: String, effort: String) {
        agent == .claude ? ("haiku", "low") : ("", "low")
    }
    private static let codexAgentModel = "gpt-6.3-astra"

    /// Codex 执行固定用 Astra 6.3，快速判断（含改写）仍选最新的 Luna。适配器在建会话时核对可选项。
    static func defaultModel(_ agent: RewriteAgent, fast: Bool, in catalog: ACPOptionCatalog? = nil) -> String {
        guard agent == .codex else { return "" }
        if !fast { return codexAgentModel }
        return (catalog ?? ACPOptionStore.catalog(for: agent)).latest("luna") ?? ""
    }

    /// 仅 Astra 6.3 执行默认用高强度。用户选了其它模型时，空强度保留原先跟随模型的行为。
    static func defaultEffort(_ agent: RewriteAgent, fast: Bool, model: String) -> String {
        guard agent == .codex, !fast, model.isEmpty || model == codexAgentModel else { return "" }
        return "high"
    }
}

// MARK: - 模型 / 推理强度的可选项

/// 从适配器返回的 configOptions 里学到可选项并持久化（设置窗口在没有会话时也能列出来）
enum ACPOptionStore {
    static let changed = Notification.Name("app.tapkite.acpOptionsChanged")
    private static let lock = NSLock()
    private static var learned: [RewriteAgent: ACPOptionCatalog] = [:]

    private static func key(_ agent: RewriteAgent) -> String { "acpOptionCatalog.\(agent.rawValue)" }

    /// 上次从它那儿拿到可选项是什么时候（后台提前学的、正常建会话的都算）
    static func learnedAt(_ agent: RewriteAgent) -> Date? { UserDefaults.standard.object(forKey: key(agent) + ".at") as? Date }
    static func markLearned(_ agent: RewriteAgent) { UserDefaults.standard.set(Date(), forKey: key(agent) + ".at") }

    private static func stored(_ agent: RewriteAgent) -> ACPOptionCatalog {
        if let c = learned[agent] { return c }
        var c = ACPOptionCatalog()
        if let data = UserDefaults.standard.data(forKey: key(agent)),
           let d = try? JSONDecoder().decode(ACPOptionCatalog.self, from: data) { c = d }
        learned[agent] = c
        return c
    }

    /// 可选项：已学到的优先，缺的用兜底补上（Codex 读 ~/.codex/models_cache.json，Claude 用别名）
    static func catalog(for agent: RewriteAgent) -> ACPOptionCatalog {
        lock.lock()
        var c = stored(agent)
        lock.unlock()
        if c.models.isEmpty || (agent == .codex && c.efforts.isEmpty) {
            c.fill(from: fallback(agent))
        }
        return c
    }

    /// 记录一次 configOptions；isFollow = 这是 Agent 会话刚建好、还没改任何配置时的状态（当前模型即「跟随」的模型）
    static func record(_ agent: RewriteAgent, _ opts: [[String: Any]], isFollow: Bool = false) {
        guard ACPOptionCatalog.modelOption(opts) != nil else { return }
        lock.lock()
        var c = stored(agent)
        let before = c
        c.learn(opts, isFollow: isFollow)
        let changedNow = c != before
        if changedNow {
            learned[agent] = c
            if let data = try? JSONEncoder().encode(c) { UserDefaults.standard.set(data, forKey: key(agent)) }
        }
        lock.unlock()
        if changedNow {
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
        }
    }

    private static func fallback(_ agent: RewriteAgent) -> ACPOptionCatalog {
        var c = ACPOptionCatalog()
        switch agent {
        case .claude:
            c.models = [("default", "Default"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]
                .map { ACPChoice(value: $0.0, name: $0.1, detail: nil) }
        case .agy, .kimi, .dsh, .pi:
            break       // 可选的模型只能从它建会话时给的列表里学（用过一次就有了）
        case .codex:
            // Codex CLI 自己维护的模型列表缓存（只取可见的）
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json")
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) else { return c }
            c = ACPOptionCatalog(codexCache: json)
        }
        return c
    }
}
