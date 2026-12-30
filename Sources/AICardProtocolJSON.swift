// AICardProtocolJSON.swift — 宽容的 JSON：Agent 写的 tapkite 块先解析成 CardJSON，再交给 AICardParser
import Foundation

// MARK: - 宽容的 JSON

/// 自己解析 JSON：保留键的顺序（kv / preview 写成对象时按 Agent 写的顺序显示，JSONSerialization 会打乱），
/// 顺带收下 Agent 常见的小毛病：尾逗号、// 和 /* */ 注释、字符串里直接换行、单引号、键不加引号、几个值挨着写
enum CardJSON {
    case object([(key: String, value: CardJSON)])
    case array([CardJSON])
    case string(String)
    case number(Double, raw: String)
    case bool(Bool)
    case null

    /// 按键名取值：大小写、下划线、连字符都不管（status_warn = statusWarn）；null 当没写；几个别名按顺序找
    subscript(_ names: String...) -> CardJSON? {
        guard case .object(let pairs) = self else { return nil }
        for n in names {
            let k = Self.norm(n)
            guard let v = pairs.first(where: { Self.norm($0.key) == k })?.value else { continue }
            if case .null = v { continue }
            return v
        }
        return nil
    }

    /// 键名里混进来的空白、换行也不算（流式中间被插过空行的 "rows\n\n" 还认得出是 rows）
    static func norm(_ s: String) -> String { s.lowercased().filter { $0 != "_" && $0 != "-" && !$0.isWhitespace } }

    /// 字符串（去掉首尾空白，空的算没写）或数字的原文
    var text: String? {
        switch self {
        case .string(let s):
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        case .number(_, let raw): return raw
        default: return nil
        }
    }

    /// 数字，或字符串里的第一个数（"¥35.4 万" → 35.4，"1,280" → 1280）
    var number: Double? {
        switch self {
        case .number(let d, _): return d
        case .string(let s):
            let t = s.replacingOccurrences(of: ",", with: "")
            return t.range(of: "-?[0-9]+(\\.[0-9]+)?", options: .regularExpression).flatMap { Double(t[$0]) }
        default: return nil
        }
    }

    var flag: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let d, _): return d != 0
        case .string(let s):
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "y", "1", "是", "对": return true
            case "false", "no", "n", "0", "否", "不": return false
            default: return nil
            }
        default: return nil
        }
    }

    var list: [CardJSON]? { if case .array(let a) = self { return a } else { return nil } }

    var isObject: Bool { if case .object = self { return true } else { return false } }

    /// 转成 JSONSerialization 的样子（给 AIViewSpec.parse）：对象 → [String: Any]（不保序），所以 kv 写成对象时转成 [[键, 值]] 保住顺序
    func viewObject(parentKey: String? = nil) -> Any {
        switch self {
        case .object(let pairs):
            if let k = parentKey, ["kv", "fields", "pairs", "details", "facts"].contains(Self.norm(k)) {
                return pairs.map { [$0.key, $0.value.viewObject()] as [Any] }
            }
            var d: [String: Any] = [:]
            for p in pairs where d[p.key] == nil { d[p.key] = p.value.viewObject(parentKey: p.key) }
            return d
        case .array(let items): return items.map { $0.viewObject() }
        case .string(let s): return s
        case .number(let n, _): return NSNumber(value: n)
        case .bool(let b): return NSNumber(value: b)
        case .null: return NSNull()
        }
    }

    /// 紧凑的 JSON 文本（.invalid 里放原文用）
    var compact: String {
        switch self {
        case .object(let pairs): return "{" + pairs.map { Self.quote($0.key) + ":" + $0.value.compact }.joined(separator: ",") + "}"
        case .array(let items): return "[" + items.map(\.compact).joined(separator: ",") + "]"
        case .string(let s): return Self.quote(s)
        case .number(_, let raw): return raw
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}

struct CardJSONParser {
    private struct Failure: Error { let message: String }

    private let b: [UInt8]
    private var i = 0

    private init(_ text: String) { b = Array(text.utf8) }

    /// 解析整块：可能是一个值，也可能几个值挨着写（中间空白或逗号）。中途出错时返回已经解析出来的，和出错那段的原文
    static func parseAll(_ text: String) -> (values: [CardJSON], failure: (raw: String, message: String)?) {
        var p = CardJSONParser(text)
        var values: [CardJSON] = []
        p.skipSpace()
        while p.i < p.b.count {
            let start = p.i
            do {
                values.append(try p.value(depth: 0))
            } catch let f as Failure {
                return (values, (String(decoding: p.b[start...], as: UTF8.self), f.message))
            } catch {
                return (values, (String(decoding: p.b[start...], as: UTF8.self), "\(error)"))
            }
            p.skipSpace()
            while p.i < p.b.count, p.b[p.i] == UInt8(ascii: ",") { p.i += 1; p.skipSpace() }
        }
        return (values, nil)
    }

    private func fail(_ what: String) -> Failure {
        let line = b[..<min(i, b.count)].reduce(1) { $1 == 0x0A ? $0 + 1 : $0 }
        return Failure(message: "第 \(line) 行：\(what)")
    }

    private mutating func skipSpace() {
        while i < b.count {
            switch b[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            case 0xEF where i + 2 < b.count && b[i + 1] == 0xBB && b[i + 2] == 0xBF: i += 3   // BOM
            case UInt8(ascii: "/") where i + 1 < b.count && b[i + 1] == UInt8(ascii: "/"):
                while i < b.count, b[i] != 0x0A { i += 1 }
            case UInt8(ascii: "/") where i + 1 < b.count && b[i + 1] == UInt8(ascii: "*"):
                i += 2
                while i + 1 < b.count, !(b[i] == UInt8(ascii: "*") && b[i + 1] == UInt8(ascii: "/")) { i += 1 }
                i = min(i + 2, b.count)
            default: return
            }
        }
    }

    private mutating func value(depth: Int) throws -> CardJSON {
        guard depth < 64 else { throw fail("嵌套太深") }
        skipSpace()
        guard i < b.count else { throw fail("JSON 不完整") }
        switch b[i] {
        case UInt8(ascii: "{"): return try object(depth)
        case UInt8(ascii: "["): return try array(depth)
        case UInt8(ascii: "\""), UInt8(ascii: "'"): return .string(try string())
        case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "0")...UInt8(ascii: "9"): return try number()
        default:
            let w = word()
            switch w {
            case "": throw fail("看不懂的字符「\(String(decoding: b[i..<min(i + 4, b.count)], as: UTF8.self))」")
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: return .string(w)          // 没加引号的值（{"do": agent}）
            }
        }
    }

    private mutating func object(_ depth: Int) throws -> CardJSON {
        i += 1
        var pairs: [(key: String, value: CardJSON)] = []
        while true {
            skipSpace()
            guard i < b.count else { throw fail("缺少 }") }
            if b[i] == UInt8(ascii: "}") { i += 1; return .object(pairs) }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }          // 多余的逗号
            let key: String
            if b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") { key = try string() } else { key = word() }
            guard !key.isEmpty else { throw fail("这里应该是键名") }
            skipSpace()
            guard i < b.count, b[i] == UInt8(ascii: ":") else { throw fail("「\(key)」后面缺少冒号") }
            i += 1
            pairs.append((key, try value(depth: depth + 1)))
            skipSpace()
            guard i < b.count else { throw fail("缺少 }") }
            if b[i] == UInt8(ascii: ",") { i += 1 } else if b[i] != UInt8(ascii: "}") { throw fail("「\(key)」的值后面缺少逗号或 }") }
        }
    }

    private mutating func array(_ depth: Int) throws -> CardJSON {
        i += 1
        var items: [CardJSON] = []
        while true {
            skipSpace()
            guard i < b.count else { throw fail("缺少 ]") }
            if b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            if b[i] == UInt8(ascii: ",") { i += 1; continue }
            items.append(try value(depth: depth + 1))
            skipSpace()
            guard i < b.count else { throw fail("缺少 ]") }
            if b[i] == UInt8(ascii: ",") { i += 1 } else if b[i] != UInt8(ascii: "]") { throw fail("数组里缺少逗号或 ]") }
        }
    }

    private mutating func string() throws -> String {
        let q = b[i]
        i += 1
        var buf: [UInt8] = []
        while i < b.count {
            let c = b[i]
            i += 1
            if c == q { return String(decoding: buf, as: UTF8.self) }
            guard c == UInt8(ascii: "\\") else { buf.append(c); continue }   // 直接换行的也原样收下
            guard i < b.count else { break }
            let e = b[i]
            i += 1
            switch e {
            case UInt8(ascii: "n"): buf.append(0x0A)
            case UInt8(ascii: "t"): buf.append(0x09)
            case UInt8(ascii: "r"): buf.append(0x0D)
            case UInt8(ascii: "b"): buf.append(0x08)
            case UInt8(ascii: "f"): buf.append(0x0C)
            case UInt8(ascii: "u"):
                guard var v = hex4() else { throw fail("\\u 后面要有 4 位十六进制") }
                if (0xD800...0xDBFF).contains(v), i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                    let save = i
                    i += 2
                    if let lo = hex4(), (0xDC00...0xDFFF).contains(lo) { v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00) } else { i = save }
                }
                buf.append(contentsOf: Array(String(Character(Unicode.Scalar(v) ?? "\u{FFFD}")).utf8))
            default: buf.append(e)          // \" \\ \/ \' 和不认识的转义：照原样
            }
        }
        throw fail("字符串缺少结束的引号")
    }

    private mutating func hex4() -> UInt32? {
        guard i + 4 <= b.count, let v = UInt32(String(decoding: b[i..<i + 4], as: UTF8.self), radix: 16) else { return nil }
        i += 4
        return v
    }

    private mutating func number() throws -> CardJSON {
        let start = i
        i += 1
        while i < b.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b[i]) || [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"), UInt8(ascii: "+"), UInt8(ascii: "-")].contains(b[i]) { i += 1 }
        let raw = String(decoding: b[start..<i], as: UTF8.self)
        guard let d = Double(raw) else { throw fail("看不懂的数字「\(raw)」") }
        return .number(d, raw: raw.hasPrefix("+") ? String(raw.dropFirst()) : raw)
    }

    /// 不加引号的词：键名或 true / false / null
    private mutating func word() -> String {
        let start = i
        while i < b.count, b[i] >= 0x80 || b[i] == UInt8(ascii: "_") || b[i] == UInt8(ascii: "$") || b[i] == UInt8(ascii: "-")
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(b[i]) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(b[i])
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b[i]) { i += 1 }
        return String(decoding: b[start..<i], as: UTF8.self)
    }
}
