// ACPOptionCatalog.swift — 某个后端可选的模型和推理强度：从适配器给的 configOptions、Codex 的本地缓存里解析，合并、排序、挑最新的
import Foundation

/// 希望 session 生效的一个配置项：按 id 或 category 匹配 configOptions；values 按优先顺序，取第一个可选的
typealias ACPDesiredOption = (ids: [String], category: String?, values: [String])

/// 一个可选值（来自适配器的 configOptions，或 Codex 的本地模型缓存）
struct ACPChoice: Codable, Hashable {
    var value: String
    var name: String
    var detail: String?
}

/// 某个后端可选的模型，以及每个模型可选的推理强度（不同模型的可选强度不同）
struct ACPOptionCatalog: Codable, Equatable {
    var models: [ACPChoice] = []
    var efforts: [String: [ACPChoice]] = [:]
    /// 不指定模型（跟随本地配置）时 Agent 会话实际用的模型值
    var followModel: String?

    /// 某个模型可选的强度；model 为空表示「跟随」→ 用实际跟随的模型；都不知道就取所有已知强度的并集
    func efforts(for model: String) -> [ACPChoice] {
        let m = model.isEmpty ? (followModel ?? "") : model
        if let e = efforts[m], !e.isEmpty { return e }
        var seen = Set<String>(), out: [ACPChoice] = []
        for k in efforts.keys.sorted() { for c in efforts[k] ?? [] where seen.insert(c.value).inserted { out.append(c) } }
        if out.isEmpty {
            out = ["low", "medium", "high", "xhigh", "max"].map { ACPChoice(value: $0, name: $0, detail: nil) }
        }
        let order = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
        return out.sorted { (order.firstIndex(of: $0.value) ?? 99) < (order.firstIndex(of: $1.value) ?? 99) }
    }

    func modelName(_ value: String) -> String? { models.first { $0.value == value }?.name }

    /// 某个系列里版本最新的模型（gpt-<版本>-<系列>）：gpt-6.1-terra > gpt-6-terra > gpt-5.6-terra
    func latest(_ family: String) -> String? {
        let found = models.compactMap { m -> (value: String, version: [Int])? in
            let p = m.value.lowercased().split(separator: "-")
            guard p.count == 3, p[0] == "gpt", p[2] == family else { return nil }
            let v = p[1].split(separator: ".").map { Int($0) }
            guard !v.isEmpty, !v.contains(nil) else { return nil }
            return (m.value, v.compactMap { $0 })
        }
        return found.max { $0.version.lexicographicallyPrecedes($1.version) }?.value
    }

    /// 可选项里管模型的那一条；没有就没什么好记的
    static func modelOption(_ opts: [[String: Any]]) -> [String: Any]? {
        opts.first(where: { $0["category"] as? String == "model" || $0["id"] as? String == "model" })
    }

    /// 并入一次 configOptions；isFollow = 这是 Agent 会话刚建好、还没改任何配置时的状态（当前模型即「跟随」的模型）
    mutating func learn(_ opts: [[String: Any]], isFollow: Bool = false) {
        guard let mOpt = Self.modelOption(opts) else { return }
        let current = mOpt["currentValue"].map { "\($0)" } ?? ""
        let found = Self.choices(mOpt)
        let eOpt = opts.first { o in
            let id = o["id"] as? String ?? ""
            return o["category"] as? String == "thought_level" || id == "effort" || id == "reasoning_effort"
        }
        if !found.isEmpty { models = found }
        if let eOpt, !current.isEmpty {
            let es = Self.choices(eOpt)
            efforts[current] = es.isEmpty ? nil : es
        }
        if isFollow, !current.isEmpty { followModel = current }
    }

    static func choices(_ opt: [String: Any]) -> [ACPChoice] {
        var out: [ACPChoice] = []
        func add(_ o: [String: Any]) {
            guard let v = o["value"] else { return }
            let value = "\(v)"
            let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? value
            out.append(ACPChoice(value: value, name: name, detail: o["description"] as? String))
        }
        for o in opt["options"] as? [[String: Any]] ?? [] {
            if let g = o["options"] as? [[String: Any]] { g.forEach(add) } else { add(o) }   // 分组形式
        }
        return out
    }

    /// 缺的用兜底的补上：没学到模型就用兜底的模型，没学到强度的那几个模型用兜底的强度
    mutating func fill(from fb: ACPOptionCatalog) {
        if models.isEmpty { models = fb.models }
        for (m, e) in fb.efforts where efforts[m] == nil { efforts[m] = e }
    }
}

extension ACPOptionCatalog {
    /// Codex CLI 自己维护的模型列表缓存（只取可见的）
    init(codexCache json: Any) {
        let list = (json as? [String: Any])?["models"] as? [[String: Any]] ?? (json as? [[String: Any]] ?? [])
        for m in list where (m["visibility"] as? String ?? "list") == "list" {
            guard let slug = m["slug"] as? String ?? m["id"] as? String else { continue }
            models.append(ACPChoice(value: slug, name: m["display_name"] as? String ?? slug, detail: m["description"] as? String))
            let levels = (m["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { l -> ACPChoice? in
                guard let e = l["effort"] as? String else { return nil }
                return ACPChoice(value: e, name: e, detail: l["description"] as? String)
            }
            if !levels.isEmpty { efforts[slug] = levels }
        }
    }
}
