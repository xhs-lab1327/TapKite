// 文档 → 网页（只认日报、事项里用到的那几样写法）
import Foundation

enum ReportHTML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 行内：**粗体**、`代码`、网址；[字](tapkite://…) 浏览器里点不了（TapKite 自己的地址，系统不认），只留字
    static func inline(_ s: String) -> String {
        var t = escape(s)
        t = t.replacing(#/\[([^\]]+)\]\((tapkite:\/\/[^)\s]+)\)/#) { String($0.1) }
        // 正则写成字符串：字面量里的 *​/ 会被当成块注释的结尾
        if let bold = try? Regex("\\*\\*(.+?)\\*\\*", as: (Substring, Substring).self) {
            t = t.replacing(bold) { "<strong>\($0.1)</strong>" }
        }
        t = t.replacing(#/`([^`]+)`/#) { "<code>\($0.1)</code>" }
        t = t.replacing(#/(https?:\/\/[^\s<>（）「」，。]+)/#) { "<a href=\"\($0.1)\">\($0.1)</a>" }
        return t
    }

    static func page(title: String, markdown: String) -> String {
        var body = ""
        var listDepth = 0
        func closeLists(to depth: Int) { while listDepth > depth { body += "</ul>"; listDepth -= 1 } }
        var para: [String] = []
        func flushPara() { if !para.isEmpty { body += "<p>" + para.map(inline).joined(separator: "<br>") + "</p>\n"; para = [] } }
        for raw in markdown.components(separatedBy: "\n") {
            let indent = raw.prefix { $0 == " " }.count
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushPara(); closeLists(to: 0); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushPara()
                let depth = indent / 2 + 1
                while listDepth < depth { body += "<ul>"; listDepth += 1 }
                closeLists(to: depth)
                body += "<li>" + inline(String(line.dropFirst(2))) + "</li>\n"
                continue
            }
            closeLists(to: 0)
            if line.hasPrefix("### ") { flushPara(); body += "<h3>" + inline(String(line.dropFirst(4))) + "</h3>\n"; continue }
            if line.hasPrefix("## ") {
                flushPara()
                let t = String(line.dropFirst(3))
                let key = t.split(separator: "（").first.map(String.init) ?? t
                let id = DreamReportText.anchors[key].map { " id=\"\($0)\"" } ?? ""
                body += "<h2\(id)>" + inline(t) + "</h2>\n"
                continue
            }
            if line.hasPrefix("# ") { flushPara(); body += "<h1>" + inline(String(line.dropFirst(2))) + "</h1>\n"; continue }
            if line.hasPrefix("> ") { flushPara(); body += "<blockquote>" + inline(String(line.dropFirst(2))) + "</blockquote>\n"; continue }
            if line == "---" { flushPara(); body += "<hr>\n"; continue }
            para.append(line)
        }
        flushPara(); closeLists(to: 0)
        return """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(escape(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: 15px/1.7 -apple-system, "PingFang SC", sans-serif; max-width: 760px; margin: 40px auto; padding: 0 24px; }
        h1 { font-size: 24px; } h2 { font-size: 19px; margin-top: 34px; border-bottom: 1px solid rgba(128,128,128,.3); padding-bottom: 4px; }
        h3 { font-size: 16px; margin: 22px 0 6px; } ul { padding-left: 22px; margin: 4px 0; } li { margin: 2px 0; }
        blockquote { margin: 12px 0; padding: 8px 14px; border-left: 3px solid rgba(128,128,128,.5); background: rgba(128,128,128,.08); }
        code { font: 13px ui-monospace, Menlo, monospace; background: rgba(128,128,128,.15); padding: 1px 4px; border-radius: 4px; }
        </style></head><body>
        \(body)</body></html>
        """
    }
}
