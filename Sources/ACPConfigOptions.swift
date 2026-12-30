// ACPConfigOptions.swift — 会话的配置项（configOptions）：解析、核对权限模式、决定怎么调成想要的值、写成给人看的一行。纯规则
import Foundation

enum ACPConfigOptions {
    /// session/new 返回的配置项。有的后端不给 configOptions，只给老写法的 modes / models：折成同样的形状（带 _tapkiteLegacy 记号，
    /// 设的时候走 session/set_mode / session/set_model），后面挑模型、挑权限模式是同一套
    static func parse(_ d: [String: Any]) -> [[String: Any]] {
        var opts = d["configOptions"] as? [[String: Any]] ?? []
        func has(_ cat: String) -> Bool { opts.contains { $0["category"] as? String == cat || $0["id"] as? String == cat } }
        if !has("model"), let m = d["models"] as? [String: Any], let list = m["availableModels"] as? [[String: Any]], !list.isEmpty {
            opts.append(["id": "model", "category": "model", "name": "Model", "_tapkiteLegacy": "model", "currentValue": m["currentModelId"] ?? "",
                         "options": list.map { ["value": $0["modelId"] ?? "", "name": $0["name"] ?? $0["modelId"] ?? ""] }])
        }
        if !has("mode"), let m = d["modes"] as? [String: Any], let list = m["availableModes"] as? [[String: Any]], !list.isEmpty {
            opts.append(["id": "mode", "category": "mode", "name": "Mode", "_tapkiteLegacy": "mode", "currentValue": m["currentModeId"] ?? "",
                         "options": list.map { ["value": $0["id"] ?? "", "name": $0["name"] ?? $0["id"] ?? ""] }])
        }
        return opts
    }

    static func confirmedMode(_ opts: [[String: Any]], reported: String?) -> String? {
        let modes = opts.filter { $0["category"] as? String == "mode" || $0["id"] as? String == "mode" }
        guard modes.count == 1, let option = modes.first, let id = option["id"] as? String, !id.isEmpty,
              option["category"] == nil || option["category"] as? String == "mode" else { return nil }
        // 老式 set_mode 常只回 {}。必须另有 current_mode_update 才能采信。
        let legacy = option["_tapkiteLegacy"] as? String == "mode"
        let choices = optionValues(option)
        guard let value = option["currentValue"] as? String ?? (legacy ? reported : nil),
              reported == nil || reported == value, choices.isEmpty || choices.contains(value) else { return nil }
        return value
    }

    static func modeUpdate(_ update: [String: Any]) -> String? {
        switch update["sessionUpdate"] as? String {
        case "current_mode_update": return update["currentModeId"] as? String ?? ""
        case "config_option_update": return confirmedMode(parse(update), reported: nil) ?? ""
        default: return nil
        }
    }

    /// 把一个配置项调成想要的值，这一步怎么做
    enum Step {
        /// 没有这一项，或者已经是该值
        case skip
        /// 有这一项，但想要的值都不在可选项里：保持现在的
        case unavailable(id: String, current: String)
        /// 老写法（没有 configOptions，只有 modes / models）：用 session/set_mode、session/set_model 设，结果自己记
        case legacy(id: String, value: String, kind: String)
        case set(id: String, value: String)
    }

    static func step(_ want: ACPDesiredOption, in opts: [[String: Any]]) -> Step {
        guard let opt = opts.first(where: { o in
            let id = o["id"] as? String ?? ""
            return want.ids.contains(id) || (want.category != nil && o["category"] as? String == want.category)
        }), let optId = opt["id"] as? String else { return .skip }
        let current = opt["currentValue"].map { "\($0)" } ?? ""
        let values = optionValues(opt)
        guard let value = want.values.first(where: { values.isEmpty || values.contains($0) }) else {
            return .unavailable(id: optId, current: current)
        }
        if current == value { return .skip }
        if let legacy = opt["_tapkiteLegacy"] as? String { return .legacy(id: optId, value: value, kind: legacy) }
        return .set(id: optId, value: value)
    }

    /// 老写法设成功以后的配置项。strict = 后台：只认服务端确实返回的模式
    static func afterLegacy(_ opts: [[String: Any]], id: String, value: String, kind: String, strict: Bool, reply result: Any) -> [[String: Any]] {
        var newOpts = opts
        if strict {
            // 即使是切模型也可能重置权限。清掉旧值，只保留服务端确实返回的模式。
            let reply = parse(result as? [String: Any] ?? [:])
            if let i = newOpts.firstIndex(where: { $0["category"] as? String == "mode" || $0["id"] as? String == "mode" }) {
                newOpts[i]["currentValue"] = confirmedMode(reply, reported: nil)
            }
        }
        if (!strict || kind != "mode"), let i = newOpts.firstIndex(where: { $0["id"] as? String == id }) {
            newOpts[i]["currentValue"] = value
        }
        return newOpts
    }

    /// session/set_config_option 设成功以后的配置项：回了整份就用它的；没回的，后台不能当成设好了
    static func afterSet(_ opts: [[String: Any]], strict: Bool, reply res: Any) -> [[String: Any]] {
        if let o = (res as? [String: Any])?["configOptions"] as? [[String: Any]] { return o }
        return strict ? [] : opts
    }

    static func optionValues(_ opt: [String: Any]) -> [String] {
        var out: [String] = []
        for o in opt["options"] as? [[String: Any]] ?? [] {
            if let v = o["value"] { out.append("\(v)") }
            for g in o["options"] as? [[String: Any]] ?? [] { if let v = g["value"] { out.append("\(v)") } }   // 分组形式
        }
        return out
    }

    static func value(_ opts: [[String: Any]], category: String, id: String? = nil) -> String? {
        let o = opts.first { $0["category"] as? String == category || (id != nil && $0["id"] as? String == id) }
        return o?["currentValue"].map { "\($0)" }
    }

    static func summarize(_ opts: [[String: Any]]) -> String {
        var parts: [String] = []
        if let m = value(opts, category: "model") { parts.append("模型 \(m)") }
        if let e = value(opts, category: "thought_level") { parts.append("推理强度 \(e)") }
        if let f = opts.first(where: { ($0["id"] as? String ?? "").contains("fast") })?["currentValue"] { parts.append("fast \(f)") }
        if let md = value(opts, category: "mode") { parts.append("模式 \(md)") }
        return parts.isEmpty ? "适配器默认配置" : parts.joined(separator: " · ")
    }

    /// 给用户看的「模型 · 强度」：模型用适配器给的显示名（如 Sonnet、GPT-6.1-Sol）
    static func displayLabel(_ opts: [[String: Any]], agent: RewriteAgent) -> String {
        var parts: [String] = []
        if let m = value(opts, category: "model") {
            let o = opts.first { $0["category"] as? String == "model" || $0["id"] as? String == "model" }
            let name = (o?["options"] as? [[String: Any]] ?? []).flatMap { g -> [[String: Any]] in (g["options"] as? [[String: Any]]) ?? [g] }
                .first { "\($0["value"] ?? "")" == m }?["name"] as? String
            parts.append(name ?? m)
        }
        if let e = value(opts, category: "thought_level") { parts.append(e) }
        return parts.joined(separator: " · ")
    }

    static func shortLabel(_ opts: [[String: Any]]) -> String {
        var model = value(opts, category: "model")
        // 有的后端模型的值不是给人看的（DeepSeek Harness 是一段 JSON：["deepseek-official","deepseek-v4-flash"]）：换成显示名
        if let m = model, m.hasPrefix("[") || m.hasPrefix("{") {
            let o = opts.first { $0["category"] as? String == "model" || $0["id"] as? String == "model" }
            model = (o?["options"] as? [[String: Any]] ?? []).flatMap { g -> [[String: Any]] in (g["options"] as? [[String: Any]]) ?? [g] }
                .first { "\($0["value"] ?? "")" == m }?["name"] as? String ?? m
        }
        return [model, value(opts, category: "thought_level")].compactMap { $0 }.joined(separator: " · ")
    }
}
