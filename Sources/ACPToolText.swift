// ACPToolText.swift — 工具调用的可读化：归哪一类、标题怎么写、输入输出摘要、认出 TapKite 自己的工具。纯规则
import Foundation

struct ACPToolText {
    /// 主目录：路径里换成 ~
    let home: String

    // MARK: TapKite 自己的工具

    /// TapKite 的画布预检工具：Claude 叫 mcp__tapkite__tapkite_canvas_preview（_meta 里带服务名），Codex 的标题是 mcp.tapkite.tapkite_canvas_preview
    static let canvasPreviewTool = "mcp__tapkite__tapkite_canvas_preview"
    static func isCanvasPreview(_ tc: [String: Any]) -> Bool {
        if let cc = (tc["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any], let name = cc["toolName"] as? String {
            let server = (cc["mcpServer"] as? [String: Any])?["name"] as? String
            return name == canvasPreviewTool && (server == nil || server == "tapkite")
        }
        let title = tc["title"] as? String
        return title == canvasPreviewTool || title == "mcp.tapkite.tapkite_canvas_preview"
    }

    /// TapKite 自己的本地工具（Claude：_meta 里 toolName = mcp__tapkite__…；Codex：标题 mcp.tapkite.…）：去掉前缀的工具名，不是为 nil
    static func tapkiteToolName(_ tc: [String: Any]) -> String? {
        if let cc = (tc["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any], let name = cc["toolName"] as? String {
            let server = (cc["mcpServer"] as? [String: Any])?["name"] as? String
            guard server == nil || server == "tapkite" else { return nil }
            return tapkiteToolName(title: name)
        }
        return tapkiteToolName(title: tc["title"] as? String ?? "")
    }

    static func tapkiteToolName(title: String) -> String? {
        for p in ["mcp__tapkite__", "mcp.tapkite."] where title.hasPrefix(p) && title.count > p.count { return String(title.dropFirst(p.count)) }
        return nil
    }

    // MARK: 会话更新里的文字

    /// 文字停在一个还没收尾的代码块里（``` 开了没关）
    static func insideFence(_ s: String) -> Bool {
        var open = false
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) where line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```") { open.toggle() }
        return open
    }

    static func text(of u: [String: Any]) -> String? {
        guard let c = u["content"] as? [String: Any], c["type"] as? String == "text" else { return nil }
        return c["text"] as? String
    }

    // MARK: 归类

    static func mapKind(_ k: String) -> AgentToolKind {
        switch k {
        case "search": return .search
        case "fetch": return .fetch
        case "read": return .read
        case "edit", "delete", "move": return .edit
        case "execute": return .execute
        case "think", "switch_mode": return .think
        default: return .other
        }
    }

    static func guessKind(input: [String: Any]?, title: String) -> AgentToolKind? {
        if let i = input {
            if i["query"] != nil || (i["action"] as? [String: Any])?["type"] as? String == "search" { return .search }
            if i["url"] != nil { return .fetch }
            if i["command"] != nil || i["cmd"] != nil { return .execute }
            if i["old_string"] != nil || i["new_string"] != nil || i["content"] != nil { return .edit }
            if i["file_path"] != nil || i["path"] != nil || i["notebook_path"] != nil { return .read }
            if i["pattern"] != nil { return .search }
        }
        let t = title.lowercased()
        if t.hasPrefix("web search") || t.hasPrefix("websearch") { return .search }
        if t.hasPrefix("open page") || t.hasPrefix("fetch") || t.hasPrefix("webfetch") { return .fetch }
        return nil
    }

    // MARK: 标题和摘要

    func tilde(_ p: String) -> String {
        p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    static func short(_ s: String, _ n: Int = 60) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    static func site(_ url: String) -> String {
        guard let u = URL(string: url), let host = u.host else { return short(url, 50) }
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = u.path.count > 1 ? short(u.path, 30) : ""
        return h + path
    }

    static func commandString(_ c: Any?) -> String? {
        if let s = c as? String { return s }
        if let a = c as? [String] {
            // Codex 常见 ["bash", "-lc", "ls -la"] → 只显示真正的命令
            if a.count >= 3, ["bash", "zsh", "sh", "/bin/bash", "/bin/zsh", "/bin/sh"].contains(a[0]), a[1].hasPrefix("-") { return a[2] }
            return a.joined(separator: " ")
        }
        return nil
    }

    /// writing：Claude 还在写这条调用（输入没写完）。命令、改动长的要写十几二十秒，这时还只有个占位标题，写「正在写…」，免得像是卡住了
    /// ownTitle：TapKite 自己的工具（去掉前缀的工具名、输入）在过程里怎么写；nil = 照原样显示工具名
    func title(kind: AgentToolKind, raw: String, input: [String: Any]?, locations: [String], writing: Bool = false,
               ownTitle: (String, [String: Any]?) -> String?) -> String {
        if let own = Self.tapkiteToolName(title: raw), let t = ownTitle(own, input) { return t }
        if let q = input?["query"] as? String, q.hasPrefix("select:") {
            return "加载工具：" + q.dropFirst(7).split(separator: ",").map(String.init).joined(separator: "、")
        }
        if let i = input {
            if let q = i["query"] as? String, !q.isEmpty { return "搜索：" + Self.short(q) }
            if let a = i["action"] as? [String: Any] {   // Codex 联网搜索
                if let q = a["query"] as? String, !q.isEmpty { return "搜索：" + Self.short(q) }
                if let qs = a["queries"] as? [String], !qs.isEmpty { return "搜索：" + Self.short(qs.joined(separator: "、")) }
                if let u = a["url"] as? String { return (a["type"] as? String == "findInPage" ? "页内查找 " : "打开 ") + Self.site(u) }
            }
            if let u = i["url"] as? String { return "打开 " + Self.site(u) }
            if let c = Self.commandString(i["command"] ?? i["cmd"]), !c.isEmpty { return "运行 " + Self.short(c) }
            if let p = (i["file_path"] ?? i["notebook_path"] ?? i["path"]) as? String {
                return (kind == .edit ? "修改 " : "读取 ") + tilde(p)
            }
            if let pat = i["pattern"] as? String { return "查找 " + Self.short(pat, 40) }
        }
        if raw.hasPrefix("Web search: ") { return "搜索：" + Self.short(String(raw.dropFirst(12))) }
        // Codex 解析出的只读命令：Read file '…' / List files in '…' / Search for '…' in …
        if let m = raw.firstMatch(of: #/^Read file '(.+)'$/#) { return "读取 " + tilde(String(m.1)) }
        if let m = raw.firstMatch(of: #/^List files in '(.+)'$/#) { return "列出 " + tilde(String(m.1)) }
        if raw == "List files" { return "列出文件" }
        if let m = raw.firstMatch(of: #/^Search for '(.+)' in (.+)$/#) { return "查找 " + Self.short(String(m.1), 40) + "（" + tilde(String(m.2)) + "）" }
        if let m = raw.firstMatch(of: #/^Search for '(.+)'$/#) { return "查找 " + Self.short(String(m.1), 40) }
        if let m = raw.firstMatch(of: #/^Search in '(.+)'$/#) { return "在 " + tilde(String(m.1)) + " 中查找" }
        if raw.hasPrefix("Open page: ") { return "打开 " + Self.site(String(raw.dropFirst(11))) }
        if raw.hasPrefix("Find in page") { return "页内查找" + Self.short(String(raw.dropFirst(12)), 50) }
        if let p = locations.first, kind == .read || kind == .edit { return (kind == .edit ? "修改 " : "读取 ") + tilde(p) }
        // 输入还没到时适配器给的占位标题（Terminal / Web search / Fetch / Preparing file… 等）换成中文
        let placeholders: Set<String> = ["Terminal", "Bash", "Web search", "WebSearch", "Fetch", "WebFetch", "Read", "Read File",
                                         "Edit", "Write", "Preparing file…", "Grep", "Glob", "Search", "ToolSearch", "Task", "Think"]
        // 命令先以标题到、输入晚一拍才到（声明了 asyncTasks 以后适配器是这个顺序）：标题就是命令本身，照样写「运行 …」，免得标题闪一下
        if !raw.isEmpty, !placeholders.contains(raw), kind == .execute, input?["command"] == nil { return "运行 " + Self.short(raw) }
        if !raw.isEmpty, !placeholders.contains(raw) { return Self.short(raw, 80) }
        switch kind {
        case .search: return "搜索"
        case .fetch: return "打开网页"
        case .read: return "读取文件"
        case .edit: return writing ? "正在写改动" : "修改文件"
        case .execute: return writing ? "正在写命令" : "运行命令"
        case .think: return "思考"
        case .other: return "工具调用"
        }
    }

    /// 输入摘要（给权限请求/进行中的工具看）：完整命令、文件路径、网址或搜索词
    func inputDetail(_ input: [String: Any]?) -> String? {
        guard let i = input else { return nil }
        if let c = Self.commandString(i["command"] ?? i["cmd"]), !c.isEmpty { return c }
        if let p = (i["file_path"] ?? i["notebook_path"] ?? i["path"]) as? String { return tilde(p) }
        if let u = i["url"] as? String { return u }
        if let q = i["query"] as? String { return q }
        return nil
    }

    /// 工具输出摘要：取 content 里的文字（或 diff 的路径），最多 300 字
    func outputText(_ content: Any?) -> String? {
        guard let items = content as? [[String: Any]], !items.isEmpty else { return nil }
        var parts: [String] = []
        for it in items {
            switch it["type"] as? String {
            case "content":
                if let c = it["content"] as? [String: Any], let t = c["text"] as? String { parts.append(t) }
            case "diff":
                if let p = it["path"] as? String { parts.append("修改 " + tilde(p)) }
            default:
                break
            }
        }
        let s = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }

    /// 工具结果里的图片（ACP image 块，base64）：就是模型看到的那张（读图片文件时可能已被缩小）
    static func outputImages(_ content: Any?) -> [AgentToolImage] {
        guard let items = content as? [[String: Any]] else { return [] }
        return items.compactMap { it in
            guard it["type"] as? String == "content", let c = it["content"] as? [String: Any], c["type"] as? String == "image",
                  let b64 = c["data"] as? String, let d = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
            return .data(d, mime: c["mimeType"] as? String ?? "image/png")
        }
    }

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp"]

    /// 读取的是图片文件：结果出来前先用文件本身。文件在不在由调用方看
    static func imageFile(input: [String: Any]?, locations: [String]) -> String? {
        guard let p = (input?["file_path"] ?? input?["path"]) as? String ?? locations.first,
              imageExtensions.contains((p as NSString).pathExtension.lowercased()) else { return nil }
        return p
    }
}
