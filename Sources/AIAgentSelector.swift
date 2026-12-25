// AIAgentSelector.swift — 根据本机登录 / 订阅情况选择 AI 后端
// 规则（设置为「自动」时）：Claude Code 已登录且有订阅 → Claude Code；否则 Codex 已登录 → Codex；都没有 → Claude Code（届时提示登录）。
// 只检查登录信息「是否存在」与订阅字段，绝不读取令牌、邮箱等内容。
// 自带 ACP 的命令行（Antigravity / Kimi Code / DeepSeek Harness）和经转换脚本接进来的 Pi 只在手动指定时用：装没装看得出来，登没登录要等建会话时它自己说。
import Foundation
import Security

enum AIAgentSelector {
    struct Availability: CustomStringConvertible {
        var claudeLoggedIn = false
        var claudeSubscribed = false
        var codexLoggedIn = false
        var codexSubscribed = false

        var description: String {
            let c = claudeLoggedIn ? (claudeSubscribed ? "Claude Code 已登录（订阅）" : "Claude Code 已登录（无订阅）") : "Claude Code 未登录"
            let x = codexLoggedIn ? (codexSubscribed ? "Codex 已登录（ChatGPT 订阅）" : "Codex 已登录（API Key）") : "Codex 未登录"
            return "\(c) · \(x)"
        }
    }

    /// 运行时兜底：首选后端预热失败（如登录过期）时临时改用另一个
    static var fallbackOverride: RewriteAgent?
    private static var cached: (Availability, Date)?

    static func detect(force: Bool = false) -> Availability {
        if !force, let c = cached, Date().timeIntervalSince(c.1) < 60 { return c.0 }
        var a = Availability()
        // Claude Code：钥匙串里的凭据条目（只查属性，不取数据）
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "Claude Code-credentials",
                                kSecMatchLimit as String: kSecMatchLimitOne,
                                kSecReturnAttributes as String: true]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        a.claudeLoggedIn = st == errSecSuccess || st == errSecInteractionNotAllowed
        // 订阅：~/.claude.json 的 oauthAccount 是否带订阅字段
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let data = try? Data(contentsOf: home.appendingPathComponent(".claude.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let account = json["oauthAccount"] as? [String: Any] {
            let billing = (account["billingType"] as? String ?? "").lowercased()
            let since = account["subscriptionCreatedAt"] as? String ?? ""
            a.claudeSubscribed = billing.contains("subscription") || !since.isEmpty
            if !a.claudeLoggedIn { a.claudeLoggedIn = true }   // 有账号信息也视为已登录
        }
        // Codex：~/.codex/auth.json
        if let data = try? Data(contentsOf: home.appendingPathComponent(".codex/auth.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let hasTokens = (json["tokens"] as? [String: Any]).map { !$0.isEmpty } ?? false
            let hasKey = (json["OPENAI_API_KEY"] as? String).map { !$0.isEmpty } ?? false
            a.codexLoggedIn = hasTokens || hasKey
            a.codexSubscribed = (json["auth_mode"] as? String) == "chatgpt" && hasTokens
        }
        cached = (a, Date())
        return a
    }

    /// 按规则（或用户手动选择）得到的后端
    static var preferred: RewriteAgent {
        let pick = Settings.shared.rewriteAgent
        if pick != "auto", let a = RewriteAgent(rawValue: pick) { return a }
        switch pick {
        default:
            let a = detect()
            if a.claudeLoggedIn && a.claudeSubscribed { return .claude }
            if a.codexLoggedIn { return .codex }
            return .claude
        }
    }

    /// 实际使用的后端（自动模式下考虑运行时兜底）
    static var effective: RewriteAgent {
        if Settings.shared.rewriteAgent == "auto", let f = fallbackOverride { return f }
        return preferred
    }

    /// 这个后端能不能用（Claude Code / Codex 看登录；自带 ACP 的看装没装）
    static func ready(_ agent: RewriteAgent, _ a: Availability? = nil) -> Bool {
        switch agent {
        case .claude: return (a ?? detect()).claudeLoggedIn
        case .codex: return (a ?? detect()).codexLoggedIn
        case .agy, .kimi, .dsh, .pi: return agent.executablePath != nil
        }
    }

    /// 预热首选后端；自动模式下失败则改用另一个可用的后端
    private static var warmRevision = 0

    static func invalidatePrewarm() { warmRevision += 1 }

    static func prewarm(startingWith current: RewriteAgent? = nil, completed: @escaping (RewriteAgent, Bool) -> Void) {
        warmRevision += 1
        let revision = warmRevision
        let availability = detect(force: true)
        // 只改快速配置时从实际使用的服务开始，不因编辑强度而切回另一订阅。
        let first = current ?? preferred
        if current == nil { fallbackOverride = nil }
        Log.info("AI 后端：\(availability) → \(Settings.shared.rewriteAgent == "auto" ? "自动选择" : "手动指定") \(first.displayName)")
        ACPRewriter.shared.stopUnused(keep: first)
        ACPRewriter.shared.prewarm(agent: first) { r in
            guard revision == warmRevision else { return }
            switch r {
            case .success:
                Log.info("AI 后端已就绪：\(first.displayName)")
                ACPRewriter.shared.prewarmAgent(agent: first)   // 完整能力的 Agent 进程也预热
                completed(first, true)
            case .failure(let e):
                Log.info("AI 后端预热失败（\(first.displayName)）：\(e.localizedDescription)")
                guard Settings.shared.rewriteAgent == "auto", RewriteAgent.builtin.contains(first) else { completed(first, false); return }
                let other: RewriteAgent = first == .claude ? .codex : .claude
                let a = detect()
                guard other == .codex ? a.codexLoggedIn : a.claudeLoggedIn else { completed(first, false); return }
                fallbackOverride = other
                Log.info("自动改用 \(other.displayName)")
                ACPRewriter.shared.prewarm(agent: other) { r2 in
                    guard revision == warmRevision else { return }
                    switch r2 {
                    case .failure(let e2):
                        Log.info("AI 后端预热失败（\(other.displayName)）：\(e2.localizedDescription)")
                        completed(other, false)
                    case .success:
                        Log.info("AI 后端已就绪：\(other.displayName)")
                        completed(other, true)
                    }
                }
            }
        }
    }
}
