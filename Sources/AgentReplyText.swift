import Foundation

/// 从 Agent 的回答里摘一句 / 一段出来给过程块、插话那行用（只看文字）
enum AgentReplyText {
    /// 插话的回复：整段（去掉 Markdown 的粗体记号，不截断；过程块里长的先折起来、点开看全文）
    static func replyText(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        return t.isEmpty ? nil : t
    }

    /// 第一句（到句号 / 问号 / 叹号 / 换行）；complete = 句子写完了才算
    static func firstSentence(_ text: String, complete: Bool) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        var out = ""
        for ch in t {
            if ch == "\n" { return out.isEmpty ? nil : clip(out) }
            out.append(ch)
            if "。！？!?；".contains(ch) { return clip(out) }
        }
        return complete ? nil : clip(out)
    }

    static func clip(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        return t.count > 60 ? String(t.prefix(60)) + "…" : t
    }

    /// 最后一句（到句号 / 问号 / 叹号 / 分号 / 换行为止的最后一段）
    static func lastSentence(_ text: String) -> String? {
        var parts: [String] = [], cur = ""
        for ch in text {
            if ch == "\n" { parts.append(cur); cur = ""; continue }
            cur.append(ch)
            if "。！？!?；".contains(ch) { parts.append(cur); cur = "" }
        }
        parts.append(cur)
        let last = parts.map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix("- ") || $0.hasPrefix("* ") ? String($0.dropFirst(2)) : $0 }
            .last { !$0.isEmpty && $0 != "---" }
        return last.map(clip)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
