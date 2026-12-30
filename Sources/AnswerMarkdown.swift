// AnswerMarkdown.swift — Markdown → NSAttributedString
import Cocoa

enum AnswerMarkdown {
    struct Output {
        let text: NSAttributedString
        let plain: String          // 复制用纯文本（已去掉 Markdown 记号）
        let wide: Bool             // 含代码块 / 表格：允许更宽的卡片
        let naturalWidth: CGFloat  // 不折行时最宽一行的宽度
    }

    static let bodySize: CGFloat = 13.5
    static let codeSize: CGFloat = 12
    static let bodyLineSpacing: CGFloat = 3.5

    static let inlineCodeBackground = answerDynamic(light: NSColor.black.withAlphaComponent(0.07),
                                                    dark: NSColor.white.withAlphaComponent(0.12))
    static let blockBackground = answerDynamic(light: NSColor.black.withAlphaComponent(0.05),
                                               dark: NSColor.white.withAlphaComponent(0.08))

    private struct Paragraph {
        var text: NSMutableAttributedString
        var style: NSMutableParagraphStyle
        var plain: String?        // nil：复制的纯文本里不单独占一行（表格里除每行最后一格以外的格子）
        var inBlock: Bool
    }

    static func render(_ markdown: String) -> Output {
        var paras: [Paragraph] = []
        var wide = false
        var gap: CGFloat = 0
        var fence: (block: NSTextBlock, marker: String)?
        var quoteBlock: NSTextBlock?

        func push(_ text: NSMutableAttributedString, _ style: NSMutableParagraphStyle, plain: String?, inBlock: Bool = false, minGap: CGFloat = 0) {
            if !inBlock {
                style.paragraphSpacingBefore = paras.isEmpty ? 0 : max(gap, minGap, style.paragraphSpacingBefore)
            }
            gap = 0
            paras.append(Paragraph(text: text, style: style, plain: plain, inBlock: inBlock))
        }

        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let (indent, rest) = splitIndent(line)
            let trimmed = rest.trimmingCharacters(in: .whitespaces)

            // 代码块围栏（流式输出时可能没有闭合，余下内容都按代码显示）
            if let f = fence {
                if trimmed.hasPrefix(f.marker) && trimmed.allSatisfy({ String($0) == String(f.marker.first!) }) {
                    fence = nil
                    gap = 6
                } else {
                    let s = NSMutableAttributedString(string: line.isEmpty ? " " : line,
                                                      attributes: [.font: mono(codeSize), .foregroundColor: NSColor.labelColor])
                    let p = paragraphStyle(lineSpacing: 1.5)
                    p.textBlocks = [f.block]
                    push(s, p, plain: line, inBlock: true)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = (makeBlock(background: true, quote: false), String(trimmed.prefix(3)))
                quoteBlock = nil
                wide = true
                continue
            }
            if trimmed.isEmpty {
                gap = max(gap, 8)
                quoteBlock = nil
                continue
            }

            // 表格：先收集连续的表格行，排成真的表格（每格一段，列宽跟着卡片宽度分，见 AnswerTable）；对齐行（|---|:--:|）省略
            if trimmed.hasPrefix("|") {
                var rows: [[String]] = []
                var j = index - 1
                while j < lines.count {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix("|") else { break }
                    if !isTableSeparator(t) { rows.append(tableCells(t)) }
                    j += 1
                }
                index = j
                for p in tableParagraphs(rows) { push(p.text, p.style, plain: p.plain, inBlock: true) }
                quoteBlock = nil
                wide = true
                continue
            }

            // 引用
            if trimmed.hasPrefix(">") {
                var content = Substring(trimmed)
                while content.first == ">" { content = content.dropFirst(); content = content.drop { $0 == " " } }
                if quoteBlock == nil { quoteBlock = makeBlock(background: false, quote: true) }
                let s = inline(String(content), font: .systemFont(ofSize: bodySize), color: .secondaryLabelColor)
                let p = paragraphStyle(lineSpacing: bodyLineSpacing)
                p.textBlocks = [quoteBlock!]
                push(s, p, plain: String(content), inBlock: true)
                continue
            }
            quoteBlock = nil

            // 分隔线
            if isRule(trimmed) {
                let s = NSMutableAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 2)])
                let p = paragraphStyle(lineSpacing: 0)
                p.textBlocks = [makeRuleBlock()]
                push(s, p, plain: "———", inBlock: true)
                continue
            }

            // 标题
            if let (level, content) = heading(trimmed) {
                let size: CGFloat = [17, 15.5, 14.5][min(level, 3) - 1]
                let s = inline(content, font: .systemFont(ofSize: size, weight: .bold), color: .labelColor)
                let p = paragraphStyle(lineSpacing: 2)
                p.paragraphSpacing = 2
                push(s, p, plain: content, minGap: 10)
                continue
            }

            // 列表（无序 / 有序 / 任务）
            if let item = listItem(trimmed) {
                let level = CGFloat(min(indent / 2, 4))
                var marker = item.ordered ?? ["•", "◦", "▪"][Int(level) % 3]
                var content = item.content
                if content.hasPrefix("[ ] ") { marker = "☐"; content = String(content.dropFirst(4)) }
                else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") { marker = "☑"; content = String(content.dropFirst(4)) }
                let font = NSFont.systemFont(ofSize: bodySize)
                // 有序列表至少按两位数字预留宽度，「9.」与「10.」的正文才能对齐
                let reserve = item.ordered == nil ? 14 : ceil(("00." as NSString).size(withAttributes: [.font: font]).width) + 6
                let markerWidth = max(reserve, ceil((marker as NSString).size(withAttributes: [.font: font]).width) + 6)
                let base = level * 16
                let p = paragraphStyle(lineSpacing: bodyLineSpacing)
                p.firstLineHeadIndent = base
                p.headIndent = base + markerWidth
                p.tabStops = [NSTextTab(textAlignment: .left, location: base + markerWidth)]
                let s = NSMutableAttributedString(string: marker + "\t", attributes: [
                    .font: font,
                    .foregroundColor: item.ordered == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
                ])
                s.append(inline(content, font: font, color: .labelColor))
                push(s, p, plain: marker + " " + content, minGap: 3)
                continue
            }

            // 普通段落：模型输出里的单个换行按换行显示（中文回答常这样排版）
            let s = inline(trimmed, font: .systemFont(ofSize: bodySize), color: .labelColor)
            push(s, paragraphStyle(lineSpacing: bodyLineSpacing), plain: trimmed, minGap: 3)
        }

        // 拼接：每段末尾的换行沿用该段的段落样式
        let out = NSMutableAttributedString()
        for (i, para) in paras.enumerated() {
            let t = para.text
            if i < paras.count - 1 {
                // 换行符只带字体：不继承行尾的行内代码底色 / 链接 / 删除线（否则底色会延伸到行末）
                let font = t.length > 0 ? t.attribute(.font, at: t.length - 1, effectiveRange: nil) : nil
                t.append(NSAttributedString(string: "\n", attributes: font.map { [.font: $0] } ?? [:]))
            }
            t.addAttribute(.paragraphStyle, value: para.style, range: NSRange(location: 0, length: t.length))
            out.append(t)
        }
        let natural = paras.isEmpty ? 0 : ceil(out.boundingRect(
            with: NSSize(width: 4000, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).width) + (wide ? 24 : 0)
        return Output(text: out, plain: paras.compactMap(\.plain).joined(separator: "\n"), wide: wide, naturalWidth: natural)
    }

    static func tableCells(_ row: String) -> [String] {
        var cells = row.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if row.hasSuffix("|"), cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    /// 表格：每格一段，排进一张 AnswerTable（列宽排版时按当时的宽度分，放不下格子里折行）；首行加粗。
    /// 复制的纯文本还是一行一行、格子之间用制表符隔开（只挂在每行最后一格上）
    static func tableParagraphs(_ rows: [[String]]) -> [(text: NSMutableAttributedString, style: NSMutableParagraphStyle, plain: String?)] {
        guard !rows.isEmpty else { return [] }
        let size: CGFloat = 12.5
        let bold = NSFont.systemFont(ofSize: size, weight: .semibold)
        let regular = NSFont.systemFont(ofSize: size)
        let columns = rows.map(\.count).max() ?? 0
        let table = AnswerTable(columns: columns, rows: rows.count)
        var natural = [CGFloat](repeating: 0, count: columns)
        var out: [(text: NSMutableAttributedString, style: NSMutableParagraphStyle, plain: String?)] = []
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                // 格子里的 <br> 换行（用行分隔符，不另起一段）
                let raw = c < row.count ? row[c] : ""
                let cell = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\u{2028}", options: [.regularExpression, .caseInsensitive])
                let a = inline(cell, font: r == 0 ? bold : regular, color: .labelColor)
                if a.length == 0 { a.append(NSAttributedString(string: " ", attributes: [.font: regular])) }   // 空格子也要占一段，表格才排得齐
                natural[c] = max(natural[c], ceil(a.size().width) + 1)
                let p = paragraphStyle(lineSpacing: 2)
                p.textBlocks = [table.cell(row: r, column: c)]
                out.append((a, p, c == columns - 1 ? row.joined(separator: "\t") : nil))
            }
        }
        table.natural = natural
        return out
    }

    /// 渲染后的纯文字（行内记号已去掉）：表格每格是一段，同一行的格子用制表符连回一行，格子里的换行变空格
    static func flattened(_ s: NSAttributedString) -> String {
        let ns = s.string as NSString
        var lines: [String] = []
        var lastCell: NSTextTableBlock?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { sub, range, _, _ in
            let style = range.length > 0 ? s.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
            let cell = style?.textBlocks.last as? NSTextTableBlock
            let text = (sub ?? "").replacingOccurrences(of: "\u{2028}", with: " ")
            if let cell, let last = lastCell, last.table === cell.table, last.startingRow == cell.startingRow, !lines.isEmpty {
                lines[lines.count - 1] += "\t" + text
            } else {
                lines.append(text)
            }
            lastCell = cell
        }
        return lines.joined(separator: "\n")
    }

    /// 失败提示段落（红色）
    static func errorParagraph(_ message: String, leadingBreak: Bool) -> NSAttributedString {
        let p = paragraphStyle(lineSpacing: 2)
        p.paragraphSpacingBefore = leadingBreak ? 10 : 0
        return NSAttributedString(string: (leadingBreak ? "\n" : "") + "⚠︎ " + message, attributes: [
            .font: NSFont.systemFont(ofSize: bodySize, weight: .medium),
            .foregroundColor: NSColor.systemRed,
            .paragraphStyle: p,
        ])
    }

    static func note(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: bodySize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraphStyle(lineSpacing: 2),
        ])
    }

    // MARK: 行内

    static func inline(_ text: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    f = mono(max(font.pointSize - 1.5, 10))
                    attrs[.backgroundColor] = inlineCodeBackground
                }
                if intent.contains(.stronglyEmphasized) { f = bolder(f) }
                if intent.contains(.emphasized) { attrs[.obliqueness] = 0.16 }   // 中文字体没有斜体，用倾斜模拟
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let url = run.link { attrs[.link] = url }
            attrs[.font] = f
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    // MARK: 工具

    static func paragraphStyle(lineSpacing: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        p.lineBreakMode = .byWordWrapping
        return p
    }

    static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func bolder(_ f: NSFont) -> NSFont {
        f.fontDescriptor.symbolicTraits.contains(.monoSpace)
            ? .monospacedSystemFont(ofSize: f.pointSize, weight: .bold)
            : .systemFont(ofSize: f.pointSize, weight: .bold)
    }

    /// 代码块 / 表格（底色）或引用（左侧强调色竖线）
    static func makeBlock(background: Bool, quote: Bool) -> NSTextBlock {
        let b = NSTextBlock()
        b.setValue(100, type: .percentageValueType, for: .width)
        b.setWidth(5, type: .absoluteValueType, for: .margin, edge: .minY)
        b.setWidth(5, type: .absoluteValueType, for: .margin, edge: .maxY)
        if background {
            b.backgroundColor = blockBackground
            b.setWidth(10, type: .absoluteValueType, for: .padding)
            b.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minY)
            b.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxY)
        }
        if quote {
            b.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            b.setBorderColor(NSColor.controlAccentColor.withAlphaComponent(0.6), for: .minX)
            b.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        }
        return b
    }

    static func makeRuleBlock() -> NSTextBlock {
        let b = NSTextBlock()
        b.setValue(100, type: .percentageValueType, for: .width)
        b.setWidth(8, type: .absoluteValueType, for: .margin, edge: .minY)
        b.setWidth(6, type: .absoluteValueType, for: .margin, edge: .maxY)
        b.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        b.setBorderColor(.separatorColor, for: .minY)
        return b
    }

    /// 前导缩进（制表符算 4 个空格）
    static func splitIndent(_ line: String) -> (Int, String) {
        var n = 0
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            n += line[idx] == "\t" ? 4 : 1
            idx = line.index(after: idx)
        }
        return (n, String(line[idx...]))
    }

    static func heading(_ s: String) -> (Int, String)? {
        let hashes = s.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = s.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var content = rest.trimmingCharacters(in: .whitespaces)
        while content.hasSuffix("#") { content.removeLast() }   // 可选的结尾 #
        return (hashes, content.trimmingCharacters(in: .whitespaces))
    }

    static func listItem(_ s: String) -> (ordered: String?, content: String)? {
        if let f = s.first, "-*+".contains(f), s.dropFirst().first == " " {
            return (nil, String(s.dropFirst(2)))
        }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = s.dropFirst(digits.count)
        guard let d = after.first, d == "." || d == ")", after.dropFirst().first == " " else { return nil }
        return (digits + ".", String(after.dropFirst(2)))
    }

    static func isRule(_ s: String) -> Bool {
        let compact = s.filter { $0 != " " }
        guard compact.count >= 3, let c = compact.first, "-*_".contains(c) else { return false }
        return compact.allSatisfy { $0 == c }
    }

    static func isTableSeparator(_ s: String) -> Bool {
        s.contains("-") && s.allSatisfy { "|-: ".contains($0) }
    }
}
