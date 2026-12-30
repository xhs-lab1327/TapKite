// 会话文件一行一行地读（不整份载入），先在字节上筛行，再认目录
import Foundation
import Darwin

/// 一块一块地读 JSONL、找换行；比 maxLine 还长的行跳过（那种是整份请求的存档）
final class AgentLineReader {
    private let fd: Int32
    private var buf: UnsafeMutableRawPointer
    private var cap: Int
    private let maxLine: Int
    private(set) var bytesRead: UInt64 = 0
    private(set) var skippedLong = 0

    init?(path: String, from offset: UInt64, maxLine: Int, chunk: Int = 1 << 20) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        if offset > 0, lseek(fd, off_t(offset), SEEK_SET) < 0 { close(fd); return nil }
        self.fd = fd
        cap = max(4096, min(chunk, maxLine))
        buf = UnsafeMutableRawPointer.allocate(byteCount: cap, alignment: 8)
        self.maxLine = maxLine
        self.offset = offset
    }

    deinit {
        close(fd)
        buf.deallocate()
    }

    /// 下一行开头在文件里的位置（读完以后 = 最后一个完整行的末尾：下一轮从这里接着读）
    private(set) var offset: UInt64

    /// 每一个完整的行交给 body（返回 false 停下）；文件末尾没写完的那一行（没有换行）不交，offset 停在它前面。
    /// 到了 deadline 停下，返回 true = 是时间到了停的
    func forEachLine(deadline: Date, progress: Progress? = nil, _ body: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        var start = 0, end = 0
        var skipping = false
        var reads = 0
        while true {
            if start < end, let nl = memchr(buf + start, 0x0A, end - start) {
                let len = buf.distance(to: nl) - start
                if skipping {
                    skipping = false
                } else if !body(UnsafeRawBufferPointer(start: buf + start, count: len)) {
                    offset += UInt64(len + 1)
                    return false
                }
                offset += UInt64(len + 1)
                start += len + 1
                continue
            }
            // 这一块里没有换行了：挪到前面、再读一块
            if start > 0 {
                if end > start { memmove(buf, buf + start, end - start) }
                end -= start
                start = 0
            }
            if end == cap {
                if cap < maxLine {
                    let bigger = min(cap * 2, maxLine)
                    let nb = UnsafeMutableRawPointer.allocate(byteCount: bigger, alignment: 8)
                    nb.copyMemory(from: buf, byteCount: end)
                    buf.deallocate()
                    buf = nb
                    cap = bigger
                } else {
                    // 太长：这一行不要了，读到它的换行为止
                    if !skipping { skippedLong += 1 }
                    skipping = true
                    offset += UInt64(end)
                    end = 0
                }
            }
            reads += 1
            if reads % 8 == 0, Date() > deadline { return true }
            if progress?.isCancelled == true { return false }
            let n = Darwin.read(fd, buf + end, cap - end)
            if n <= 0 { return false }
            end += n
            bytesRead += UInt64(n)
        }
    }
}

/// 字节上找标记（不解析 JSON）
struct AgentNeedle {
    let bytes: [UInt8]
    init(_ s: String) { bytes = Array(s.utf8) }

    func found(in line: UnsafeRawBufferPointer) -> Bool {
        guard let base = line.baseAddress, line.count >= bytes.count else { return false }
        return bytes.withUnsafeBytes { n in memmem(base, line.count, n.baseAddress, n.count) != nil }
    }
}

/// 一行 → JSON 对象（不是对象的为 nil）
func agentJSON(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
    guard let base = line.baseAddress, line.count > 1 else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(bytes: base, count: line.count))) as? [String: Any]
}

/// 先检查目录，再决定这一行是否值得摘录。工具结果、非文字轮次也可能带有目录变化。
/// 只解码记录自己的 cwd 与 Codex payload.cwd，工具参数、工具输出里的同名字段不代表会话切换。
struct AgentSessionDirectories: Equatable {
    private(set) var paths: Set<String> = []
    private(set) var valid = true
    private static let cwd = AgentNeedle("\"cwd\"")
    private struct Location: Decodable { let cwd: String? }
    private struct CodexLocation: Decodable {
        let type: String?
        let cwd: String?
        let payload: Location?
    }

    static func isPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count < PATH_MAX && !path.contains("\0") && !path.contains("\n")
    }

    mutating func add(_ path: String?) {
        guard let path else { return }
        guard Self.isPath(path) else { valid = false; return }
        paths.insert(path)
        // 工作目录去重后再核对仓库。异常的大量目录不耗尽其它会话的时间预算。
        if paths.count > 32 { valid = false }
    }

    mutating func observe(_ line: UnsafeRawBufferPointer, codex: Bool) -> Bool {
        guard let bytes = line.baseAddress, Self.cwd.found(in: line) || (codex && CodexSessions.turnContext.found(in: line)) else { return true }
        do {
            // 同步解码小字段，避免复制可能含几 MB 工具输出的整行。data 不离开当前读取回调。
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: line.count, deallocator: .none)
            if codex {
                let location = try JSONDecoder().decode(CodexLocation.self, from: data)
                if location.type == "turn_context", location.payload?.cwd == nil { valid = false }
                add(location.cwd)
                add(location.payload?.cwd)
            } else {
                add(try JSONDecoder().decode(Location.self, from: data).cwd)
            }
        } catch { valid = false }
        return valid
    }
}
