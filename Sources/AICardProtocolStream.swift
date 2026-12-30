// AICardProtocolStream.swift — 流式提取：累计全文 → 去掉 tapkite 块的正文 + 刚收完的块里的指令
import Foundation

/// 边收边拆：feed 累计全文 → 去掉 tapkite 块的正文 + 刚收完的块里的指令。只在主线程（或同一个队列）上用
final class AICardStream {
    /// 上一次的全文
    private var last = ""
    /// 这一段里已经发出指令的完整块数
    private var emitted = 0

    init() {}

    /// 流式中途：没收完的块、末尾半个围栏都藏起来，不发指令
    func feed(_ fullText: String) -> (prose: String, ops: [AICardOp]) { run(fullText, final: false) }

    /// 这一轮结束时最后来一次：Agent 忘了写收尾的 ``` 时，末尾那块也照样解析；末尾的 ` 不再藏
    func finish(_ fullText: String) -> (prose: String, ops: [AICardOp]) { run(fullText, final: true) }

    func reset() { last = ""; emitted = 0 }

    private func run(_ text: String, final: Bool) -> (prose: String, ops: [AICardOp]) {
        // 按字节比：按字符比时，后面接上的组合符号（é 的重音、emoji 的连接符）会让旧文本「不是前缀」，误判成新的一段
        if !text.utf8.starts(with: last.utf8) { emitted = 0 }
        last = text
        let scan = CardScan(text, final: final)
        var ops: [AICardOp] = []
        if scan.blocks.count > emitted {
            for b in scan.blocks[emitted...] { ops += AICardProtocol.parseBlock(b) }
            emitted = scan.blocks.count
        }
        return (scan.prose, ops)
    }
}

/// 把全文切成正文和 tapkite 块。只认 ```tapkite 开头的块（行首；也收「好了：```tapkite」这种写在行尾的），
/// 收尾是单独一行的 ```（也收紧跟在 JSON 后面的「}```」）；其它代码块原样留在正文里，里面的 ```tapkite 也不算
struct CardScan {
    private(set) var blocks: [String] = []
    private(set) var prose = ""

    private enum Mode {
        case prose
        case code(fence: Character, count: Int)
        case card(start: String.Index, count: Int, head: String, body: String.Index)
    }

    init(_ text: String, final: Bool) {
        var hidden: [Range<String.Index>] = []
        var mode = Mode.prose
        var at = text.startIndex
        while at < text.endIndex {
            // 按字节找换行：比按字符（字素簇）快得多；"\r\n" 的 "\r" 留在行尾，判断围栏时会去掉
            let nl = text.utf8[at...].firstIndex(of: 0x0A)
            let end = nl ?? text.endIndex
            let next = nl.map { text.utf8.index(after: $0) } ?? text.endIndex
            let line = text[at..<end]
            switch mode {
            case .prose:
                if let f = Self.fence(line) {
                    if let head = f.cardHead {
                        mode = .card(start: at, count: f.count, head: head, body: next)
                    } else if nl == nil, !final, f.char == "`", AICardProtocol.fenceTags.contains(where: { $0.hasPrefix(f.info.lowercased()) }) {
                        hidden.append(at..<end)                       // 末尾的 "```" / "```t"：可能正要写成 ```tapkite
                    } else {
                        mode = .code(fence: f.char, count: f.count)
                    }
                } else if let inline = Self.trailingCardFence(line) {
                    mode = .card(start: inline.start, count: inline.count, head: "", body: next)
                } else if nl == nil, !final, let start = Self.partialFence(line) {
                    hidden.append(start..<end)                        // 末尾半个围栏："``"、"好了：```t"
                }
            case .code(let ch, let n):
                if Self.isClosing(line, ch, n) { mode = .prose }
            case .card(let start, let n, let head, let body):
                var cut: String.Index?
                if Self.isClosing(line, "`", n) { cut = at } else if let c = Self.gluedClosing(line, n) { cut = c }
                if let cut {
                    blocks.append(Self.join(head, text[body..<max(body, cut)]))
                    hidden.append(start..<next)
                    mode = .prose
                }
            }
            at = next
        }
        if case .card(let start, _, let head, let body) = mode {
            hidden.append(start..<text.endIndex)                      // 还没收完的块：整块藏起来
            if final {
                let lines = text[body...].split(separator: "\n", omittingEmptySubsequences: false)
                let kept = lines.reversed().drop { $0.allSatisfy { $0 == "`" || $0.isWhitespace } }.reversed()
                blocks.append(Self.join(head, Substring(kept.joined(separator: "\n"))))
            }
        }
        prose = Self.stitch(text, hidden)
    }

    private static func join(_ head: String, _ body: Substring) -> String {
        head.isEmpty ? String(body) : head + "\n" + body
    }

    private struct Fence {
        let char: Character
        let count: Int
        let info: String
        /// ```tapkite 的块：返回写在同一行 tapkite 后面的内容（一般是空的）；不是 tapkite 块返回 nil
        var cardHead: String? {
            guard char == "`" else { return nil }
            let lower = info.lowercased()
            guard let tag = AICardProtocol.fenceTags.first(where: { lower.hasPrefix($0) }) else { return nil }
            let rest = info.dropFirst(tag.count)
            guard rest.first.map({ $0.isWhitespace || $0 == "{" || $0 == "[" }) ?? true else { return nil }
            return rest.trimmingCharacters(in: .whitespaces)
        }
    }

    static func startsCard(_ line: Substring) -> Bool { fence(line)?.cardHead != nil }

    /// 行首的围栏（``` 或 ~~~，至少 3 个；``` 的说明里不能再有 `，否则是行内代码）
    private static func fence(_ line: Substring) -> Fence? {
        let s = line.drop { $0 == " " || $0 == "\t" }
        guard let c = s.first, c == "`" || c == "~" else { return nil }
        let count = s.prefix { $0 == c }.count
        guard count >= 3 else { return nil }
        let info = s.dropFirst(count).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
        if c == "`", info.contains("`") { return nil }
        return Fence(char: c, count: count, info: info)
    }

    /// 收尾：整行只有 ≥ n 个同样的围栏字符
    private static func isClosing(_ line: Substring, _ ch: Character, _ n: Int) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r")))
        return t.count >= n && t.allSatisfy { $0 == ch }
    }

    /// 「}```」：收尾的 ``` 紧跟在 JSON 后面（前面是 } 或 ]，合法 JSON 里这不会出现在字符串中间）
    private static func gluedClosing(_ line: Substring, _ n: Int) -> String.Index? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        let ticks = t.prefix { $0 == "`" }.count
        guard ticks >= n, let last = t.dropFirst(ticks).first(where: { !$0.isWhitespace }), last == "}" || last == "]" else { return nil }
        return t.dropFirst(ticks).startIndex.base     // 反向视图的位置 → 正向：``` 开始的地方
    }

    /// 写在行尾的 ```tapkite（「好了：```tapkite」）：返回 ``` 开始的位置和个数
    private static func trailingCardFence(_ line: Substring) -> (start: String.Index, count: Int)? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        guard let tag = AICardProtocol.fenceTags.first(where: {
            String(t.prefix($0.count).reversed()).lowercased() == $0
        }) else { return nil }
        let before = t.dropFirst(tag.count)
        let ticks = before.prefix { $0 == "`" }.count
        guard ticks >= 3 else { return nil }
        return (before.dropFirst(ticks).startIndex.base, ticks)
    }

    private static let partialTags = Set(AICardProtocol.fenceTags.flatMap { tag in
        (0..<tag.count).map { String(tag.prefix($0).reversed()) }
    })

    /// 末尾还在打的半个围栏：整行是 1~3 个 `，或者行尾是 ``` 加任一标签的前缀。返回要藏的起点
    private static func partialFence(_ line: Substring) -> String.Index? {
        let t = line.reversed().drop { $0 == " " || $0 == "\t" || $0 == "\r" }
        for tail in partialTags where String(t.prefix(tail.count)).lowercased() == tail {
            let ticks = t.dropFirst(tail.count).prefix { $0 == "`" }.count
            guard ticks > 0 else { continue }
            let rest = t.dropFirst(tail.count + ticks)
            let wholeLine = rest.allSatisfy { $0 == " " || $0 == "\t" }
            if ticks >= 3 || (wholeLine && tail.isEmpty) { return wholeLine ? line.startIndex : rest.startIndex.base }
        }
        return nil
    }

    /// 去掉藏起来的几段，接缝处的空行收成一个
    private static func stitch(_ text: String, _ hidden: [Range<String.Index>]) -> String {
        guard let first = hidden.first else { return text }
        var out = String(text[..<first.lowerBound])
        softenLeadIn(&out)
        var cursor = first.upperBound
        func add(_ seg: Substring) {
            // 去掉开头的空行（保留第一行有字那行的缩进）
            guard let firstChar = seg.firstIndex(where: { !$0.isWhitespace }) else { return }
            let lineStart = seg[..<firstChar].lastIndex(of: "\n").map { seg.index(after: $0) } ?? seg.startIndex
            trimTrailing(&out)
            if !out.isEmpty { out += "\n\n" }
            out += seg[lineStart...]
        }
        for r in hidden.dropFirst() {
            add(text[cursor..<r.lowerBound])
            softenLeadIn(&out)
            cursor = r.upperBound
        }
        add(text[cursor...])
        trimTrailing(&out)
        return out
    }

    /// 卡片块前面那句话用冒号收尾（「还要补下面三件事：」）：卡片不在这句话下面，在旁边那一栏，冒号后面什么都没有 → 换成句号
    private static func softenLeadIn(_ s: inout String) {
        trimTrailing(&s)
        guard let c = s.last, c == "：" || c == ":" else { return }
        // 「时间：」「http:」这种不是一句话的不动：冒号前面得是一句正经的话（那一行至少 6 个字）
        let line = s[(s.lastIndex(of: "\n").map { s.index(after: $0) } ?? s.startIndex)...]
        guard line.count >= 6 else { return }
        s.removeLast()
        s += c == "：" ? "。" : "."
    }

    private static func trimTrailing(_ s: inout String) {
        while let c = s.last, c.isWhitespace { s.removeLast() }
    }
}
