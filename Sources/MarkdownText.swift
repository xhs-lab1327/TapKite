import SwiftUI

// 设置窗口里显示 Markdown 的地方（对话记录、记忆页）共用；单独一个文件，记忆页的离屏测试不用把整个设置窗口编进去

/// 简单的 Markdown：标题、代码块、列表，行内样式交给 AttributedString
struct MarkdownText: View {
    let text: String

    private enum Block { case heading(String, Int), code(String), para(String) }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        var code: [String]?
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: "\n"))); para = [] } }
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            if t.isEmpty { flush(); continue }
            if let m = t.firstIndex(where: { $0 != "#" }), t.hasPrefix("#"), t[m] == " " {
                flush()
                out.append(.heading(String(t[m...]).trimmingCharacters(in: .whitespaces), t.distance(from: t.startIndex, to: m)))
                continue
            }
            if t.hasPrefix("- ") || t.hasPrefix("* ") {
                // 缩进的子项（日报里「- 今天：」下面那几条）缩进一格、换个小圈，不和上一级排成一列
                let nested = line.prefix { $0 == " " || $0 == "\t" }.count >= 2
                para.append((nested ? "\u{2003}◦ " : "• ") + t.dropFirst(2))
            } else {
                para.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let s, let level):
                    Text(Self.inline(s)).font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                case .code(let s):
                    Text(s).font(.system(.callout, design: .monospaced))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.05)))
                case .para(let s):
                    Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textSelection(.enabled)
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
