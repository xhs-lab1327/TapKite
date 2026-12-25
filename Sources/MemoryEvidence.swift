import Foundation
import Darwin

// MemoryEvidence.swift — 记忆目录里现在有什么（确认过的记忆、候选、证据文件），和每条有没有证据。
// 记忆规则要求每条记忆在 cases/<日期>-<名字>.md 配一份证据（哪次对话、用户怎么说的、为什么这样记），
// 候选行里写明证据在哪（`- 名字：一句话（证据 cases/…，出现 1 次）`）。Agent 有时会漏写，TapKite 在这里查出来：
// 设置的记忆页标出没有证据的，后台整理的汇报末尾报一句数（数是这里算的，不让模型数）。
//
// 匹配要保守，对不上就算没有。实际见过的证据文件名有两种：带类型前缀的照抄（project-x.md ↔ 2026-12-02-project-x.md），
// 也有去掉类型前缀的（feedback-x.md ↔ 2026-12-02-x.md）；证据文件第一行常写「# <记忆名>（…）」。所以认这几样：
//   1. 文件名去掉日期前缀后 = 记忆的文件名或 frontmatter 里的 name；
//   2. = 去掉类型前缀（user- / feedback- / project- / reference-）的名字，或者这个名字后面跟 -2 这样的序号
//      （这两种只在不和别的记忆、候选的名字撞上时才算，免得把别人的证据认成自己的）；
//   3. 证据文件第一行的标题是这条记忆的名字；
//   4. 记忆正文 / 候选行里写了 cases/… 而且那个文件在。
// 写了 cases/… 但文件不在的，算没有证据，并记下写的是哪个（页面上如实说）。

/// 目录句柄钉住一次操作的位置。索引中的名字只能是下一级，打开时也不跟随链接。
/// 单独区分「不存在」与「拒绝读取」，避免删除、撤销把无法核实的文件当成空内容。
final class MemoryFolder {
    enum Failure: LocalizedError {
        case inaccessible, changed, write, recovery(String)
        var errorDescription: String? {
            switch self {
            case .inaccessible: return "无法核实本地文件，请检查文件位置和权限。"
            case .changed: return "索引或原文已经变化，请核对最新内容后重试。"
            case .write: return "文件写入失败，请检查磁盘空间和权限。"
            case .recovery(let name): return "还原时遇到冲突，请保留并检查记忆目录中的 \(name)。"
            }
        }
    }

    private let fd: Int32
    private static let directoryFlags = O_DIRECTORY | O_RDONLY | O_CLOEXEC
    init?(_ root: URL) {
        guard root.isFileURL else { return nil }
        var path = root.path
        // 系统临时目录也会出现在隔离测试和迁移的本机资料中。
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
        guard !path.utf8.contains(0) else { return nil }
        let file = Darwin.open(path, Self.directoryFlags | O_NOFOLLOW_ANY)
        guard file >= 0 else { return nil }
        fd = file
    }
    private init(fd: Int32) { self.fd = fd }
    deinit { Darwin.close(fd) }

    static func component(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
    }

    static func memoryName(_ name: String) -> Bool {
        component(name) && !name.hasPrefix(".") && name.hasSuffix(".md")
            && !["memory.md", "learning.md"].contains(name.lowercased())
    }

    func child(_ name: String, create: Bool = false) -> MemoryFolder? {
        guard Self.component(name) else { return nil }
        if create, mkdirat(fd, name, 0o700) != 0 && errno != EEXIST { return nil }
        let handle = openat(fd, name, Self.directoryFlags | O_NOFOLLOW)
        return handle < 0 ? nil : MemoryFolder(fd: handle)
    }

    var names: [String] {
        let dir = openat(fd, ".", Self.directoryFlags)
        guard dir >= 0 else { return [] }
        guard let stream = fdopendir(dir) else { Darwin.close(dir); return [] }
        defer { closedir(stream) }
        var result: [String] = []
        while let entry = readdir(stream) {
            let count = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(count), encoding: .utf8) }
            if let name, !name.hasPrefix(".") { result.append(name) }
        }
        return result
    }

    func info(_ name: String? = nil) -> stat? {
        var v = stat()
        guard let name else { return fstat(fd, &v) == 0 ? v : nil }
        guard Self.component(name), fstatat(fd, name, &v, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return v
    }

    private func regular(_ name: String, flags: Int32) throws -> FileHandle? {
        guard Self.component(name) else { throw Failure.inaccessible }
        let file = openat(fd, name, flags | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        if file < 0 && errno == ENOENT { return nil }
        guard file >= 0 else { throw Failure.inaccessible }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(file, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
              metadata.st_nlink == 1 else { throw Failure.inaccessible }
        // Finder 别名本身是普通文件。只在已打开的句柄上检查 FinderInfo 中的 kIsAlias。
        var finder = [UInt8](repeating: 0, count: 32)
        if fgetxattr(file, "com.apple.FinderInfo", &finder, finder.count, 0, 0) >= 10,
           finder[8] & 0x80 != 0 { throw Failure.inaccessible }
        return handle
    }

    func data(_ name: String, limit: Int? = nil) throws -> Data? {
        guard let handle = try regular(name, flags: O_RDONLY) else { return nil }
        defer { try? handle.close() }
        if let limit { return try handle.read(upToCount: limit) ?? Data() }
        return try handle.readToEnd() ?? Data()
    }

    func text(_ name: String) throws -> String? {
        guard let bytes = try data(name) else { return nil }
        guard let text = String(data: bytes, encoding: .utf8) else { throw Failure.inaccessible }
        return text
    }

    func append(_ bytes: Data, to name: String) throws {
        guard let handle = try regular(name, flags: O_WRONLY | O_APPEND | O_CREAT) else { throw Failure.write }
        defer { try? handle.close() }
        try handle.write(contentsOf: bytes)
    }

    /// 同卷改名，不覆盖目标。用于暂存原文和冲突恢复。
    func move(_ name: String, to other: String) throws {
        guard Self.component(name), Self.component(other),
              renameatx_np(fd, name, fd, other, UInt32(RENAME_EXCL)) == 0 else { throw Failure.write }
    }

    func remove(_ name: String, matching expected: Data) throws {
        guard try data(name) == expected else { throw Failure.changed }
        guard unlinkat(fd, name, 0) == 0 else { throw Failure.write }
    }

    /// 交换前后都验证旧文件，期间换入的内容不能丢失。
    func replace(_ name: String, with bytes: Data, matching expected: Data?) throws {
        guard try data(name) == expected else { throw Failure.changed }
        let temp = ".tapkite-write-" + UUID().uuidString
        guard let handle = try regular(temp, flags: O_WRONLY | O_CREAT | O_EXCL) else { throw Failure.write }
        var keep = false
        defer { if !keep { unlinkat(fd, temp, 0) } }
        try handle.write(contentsOf: bytes)
        try handle.close()
        if expected == nil {
            try move(temp, to: name)
            return
        }
        func swap() -> Bool { renameatx_np(fd, temp, fd, name, UInt32(RENAME_SWAP)) == 0 }
        guard swap() else { throw Failure.write }
        guard (try? data(temp)) == expected else {
            guard swap() else { keep = true; throw Failure.recovery(temp) }
            throw Failure.changed
        }
    }

    struct Edit {
        let folder: MemoryFolder
        let name: String
        let before: Data?
        let after: Data?
    }

    /// 删除和撤销共用。先比对整个批次，删除的原件只在同目录改名，等索引及其他写入成功才移除。
    /// 磁盘操作中途失败，按相反顺序还原。冲突时不能用旧版本覆盖其他人刚写的内容。
    enum Stage { case staged, written }
    static func apply(_ edits: [Edit], check: (Stage) throws -> Void = { _ in }) throws {
        for e in edits {
            guard try e.folder.data(e.name) == e.before else { throw Failure.changed }
        }
        var staged: [(edit: Edit, temp: String)] = []
        var written: [Edit] = []
        do {
            for e in edits where e.after == nil && e.before != nil {
                let temp = ".tapkite-delete-" + UUID().uuidString
                try e.folder.move(e.name, to: temp)
                staged.append((e, temp))
                guard try e.folder.data(temp) == e.before else { throw Failure.changed }
            }
            try check(.staged)
            for e in edits {
                if let bytes = e.after {
                    try e.folder.replace(e.name, with: bytes, matching: e.before)
                    written.append(e)
                }
            }
            try check(.written)
            for e in edits {
                guard try e.folder.data(e.name) == e.after else { throw Failure.changed }
            }
            for (e, temp) in staged {
                if let old = e.before { try e.folder.remove(temp, matching: old) }
            }
        } catch {
            var conflict: String?
            for e in written.reversed() {
                do {
                    if let old = e.before { try e.folder.replace(e.name, with: old, matching: e.after) }
                    else if let new = e.after { try e.folder.remove(e.name, matching: new) }
                } catch { conflict = e.name }
            }
            for (e, temp) in staged.reversed() {
                do {
                    if e.folder.info(temp) != nil { try e.folder.move(temp, to: e.name) }
                    else if let old = e.before { try e.folder.replace(e.name, with: old, matching: nil) }
                } catch { conflict = temp }
            }
            if let conflict { throw Failure.recovery(conflict) }
            throw error
        }
    }
}

/// 记忆目录里现在有什么（读一遍文件，纯数据）
struct MemoryInventory: Equatable {
    struct Memory: Equatable {
        var title: String
        var summary: String
        /// 记忆文件名（相对记忆目录，如 reply-style.md）；索引行没写链接的为 nil
        var file: String?
        /// 索引里的原行
        var line: String
        var exists: Bool
        /// frontmatter 里的 type / name（读不到为空）
        var type: String
        var name: String
        /// 文件全文（没有文件为空）
        var text: String
        var unlinked = false
    }
    struct Candidate: Equatable {
        var name: String
        var summary: String
        /// LEARNING.md 里的原行
        var line: String
        /// 有自己的记忆文件（<名字>.md）时是它
        var file: String?
        var text: String
        var unlinked = false
    }
    struct CaseFile: Equatable {
        /// cases/ 下的文件名
        var name: String
        /// 第一行标题里的名字（「# feedback-x（新记）」→ feedback-x），小写
        var heading: String?
    }
    var memories: [Memory] = []
    var candidates: [Candidate] = []
    var cases: [CaseFile] = []

    static func read(_ dir: URL) -> MemoryInventory {
        var inv = MemoryInventory()
        guard let folder = MemoryFolder(dir) else { return inv }
        for line in lines(folder, "MEMORY.md") {
            let p = parseIndex(line)
            let file = p.file.flatMap { MemoryFolder.memoryName($0) ? $0 : nil }
            let text = file.flatMap { try? folder.text($0) }
            let meta = frontmatter(text ?? "")
            inv.memories.append(Memory(title: p.title, summary: p.summary, file: file, line: line, exists: text != nil,
                                       type: meta["type"] ?? "", name: meta["name"] ?? "", text: text ?? "",
                                       unlinked: p.file != nil && text == nil))
        }
        for line in lines(folder, "LEARNING.md") {
            let (name, summary) = parseLearning(line)
            let f = name + ".md"
            var unlinked = !MemoryFolder.memoryName(f)
            var text: String?
            if !unlinked {
                do { text = try folder.text(f) } catch { unlinked = true }
            }
            inv.candidates.append(Candidate(name: name, summary: summary, line: line, file: text == nil ? nil : f,
                                             text: text ?? "", unlinked: unlinked))
        }
        guard let cases = folder.child("cases") else { return inv }
        for n in cases.names.sorted() where n.hasSuffix(".md") {
            guard let data = try? cases.data(n, limit: 600) else { continue }
            inv.cases.append(CaseFile(name: n, heading: MemoryEvidence.heading(String(decoding: data, as: UTF8.self))))
        }
        return inv
    }

    static func lines(_ url: URL) -> [String] {
        guard let folder = MemoryFolder(url.deletingLastPathComponent()) else { return [] }
        return lines(folder, url.lastPathComponent)
    }

    static func lines(_ folder: MemoryFolder, _ file: String) -> [String] {
        ((try? folder.text(file)) ?? "").components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
    }

    /// `- [标题](文件.md) — 一句话`
    static func parseIndex(_ line: String) -> (title: String, file: String?, summary: String) {
        if let m = line.firstMatch(of: #/^\s*-\s*\[(.+?)\]\((.+?)\)\s*(?:—|–|-)?\s*(.*)$/#) {
            return (String(m.1), String(m.2), String(m.3))
        }
        return (String(line.drop { $0 == " " || $0 == "-" }), nil, "")
    }

    /// `- 名字：一句话（证据…）`；没有冒号的整行当名字
    static func parseLearning(_ line: String) -> (name: String, summary: String) {
        let body = String(line.trimmingCharacters(in: .whitespaces).dropFirst(2))
        if let r = body.range(of: "：") ?? body.range(of: ": ") {
            return (String(body[..<r.lowerBound]).trimmingCharacters(in: .whitespaces), String(body[r.upperBound...]))
        }
        return (body, "")
    }

    /// 开头 --- … --- 之间的 key: value
    static func frontmatter(_ text: String) -> [String: String] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("---") else { return [:] }
        let ls = t.components(separatedBy: "\n")
        guard let end = ls.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return [:] }
        var meta: [String: String] = [:]
        for l in ls[1..<end] {
            let parts = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[1].isEmpty { meta[parts[0]] = parts[1] }
        }
        return meta
    }
}

enum MemoryEvidence {
    struct Result: Equatable {
        /// 对上的证据文件（cases/ 下的文件名）
        var files: [String] = []
        /// 写了证据在哪、但那个文件不在（候选行、记忆正文里的 cases/…）
        var missing: [String] = []
        /// 候选行里没写证据在哪、按名字对上的
        var byName = false
        var has: Bool { !files.isEmpty }
    }

    static let typePrefixes = ["user-", "feedback-", "project-", "reference-"]

    /// 证据文件名去掉日期前缀和 .md：2026-12-02-reply-style.md → reply-style，20261202_x.md → x；不带日期的原样
    static func caseStem(_ file: String) -> String {
        let base = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
        if let m = base.firstMatch(of: #/^(?:\d{4}-\d{2}-\d{2}|\d{8})[-_](.+)$/#) { return String(m.1).lowercased() }
        return base.lowercased()
    }

    /// 一条记忆自己的名字：文件名（不带 .md）和 frontmatter 的 name，小写
    static func exactNames(file: String?, name: String) -> [String] {
        var out: [String] = []
        for n in [file.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 }, name] {
            guard let n = n?.trimmingCharacters(in: .whitespaces).lowercased(), !n.isEmpty, !out.contains(n) else { continue }
            out.append(n)
        }
        return out
    }

    /// 去掉类型前缀的名字（feedback-look-at-images → look-at-images）；剩下太短的不算（「user-a」去掉就只剩一个字母，太容易撞）
    static func looseNames(_ exact: [String]) -> [String] {
        var out: [String] = []
        for n in exact {
            for p in typePrefixes where n.hasPrefix(p) {
                let rest = String(n.dropFirst(p.count))
                if rest.count >= 3, !exact.contains(rest), !out.contains(rest) { out.append(rest) }
            }
        }
        return out
    }

    /// 文字里提到的 cases/… 文件（候选行的「证据 cases/a.md、cases/b.md」，记忆正文里的引用）
    static func refs(in text: String) -> [String] {
        var out: [String] = []
        for m in text.matches(of: #/cases/([^\s，,、；;）)」\]】`"'*]+?\.md)/#) {
            let n = String(m.1)
            if !out.contains(n) { out.append(n) }
        }
        return out
    }

    /// 证据文件第一行标题里的名字：「# feedback-x（新记，明确纠正）」→ feedback-x
    static func heading(_ text: String) -> String? {
        for raw in text.components(separatedBy: "\n").prefix(5) {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            guard t.hasPrefix("#") else { return nil }
            let rest = t.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            let stop = CharacterSet(charactersIn: " （(：:，,【[").union(.whitespaces)
            var token = String(rest.unicodeScalars.prefix { !stop.contains($0) }.map(Character.init))
            if token.hasSuffix(".md") { token = String(token.dropLast(3)) }
            token = token.trimmingCharacters(in: CharacterSet(charactersIn: "`*「」\"'"))
            return token.isEmpty ? nil : token.lowercased()
        }
        return nil
    }

    /// 按名字认证据。exact：这条自己的名字；claimed：别的记忆、候选的名字（去掉前缀、带序号的认法不能抢它们的）
    static func matchByName(exact: [String], cases: [MemoryInventory.CaseFile], claimed: Set<String>) -> [String] {
        let loose = looseNames(exact)
        var out: [String] = []
        for c in cases {
            let stem = caseStem(c.name)
            var hit = exact.contains(stem) || (c.heading.map(exact.contains) ?? false)
            if !hit, !claimed.contains(stem) {
                if loose.contains(stem) {
                    hit = true
                } else if let m = stem.firstMatch(of: #/^(.+)-(\d{1,2})$/#), (exact + loose).contains(String(m.1)) {
                    hit = true
                }
            }
            if hit { out.append(c.name) }
        }
        return out
    }

    /// 写在文字里的 cases/…：在的算证据，不在的记下来
    private static func byRefs(_ text: String, cases: [MemoryInventory.CaseFile]) -> (found: [String], missing: [String]) {
        let have = Set(cases.map(\.name))
        var found: [String] = [], missing: [String] = []
        for r in refs(in: text) {
            // 引用可能带子目录写法（cases/2026/x.md）：只认 cases/ 下直接的文件
            if have.contains(r) { found.append(r) } else { missing.append("cases/" + r) }
        }
        return (found, missing)
    }

    /// 每条确认过的记忆、每条候选有没有证据（顺序和 inventory 里一样）
    static func check(_ inv: MemoryInventory) -> (memories: [Result], candidates: [Result]) {
        let memNames = inv.memories.map { exactNames(file: $0.file, name: $0.name) }
        let candNames = inv.candidates.map { exactNames(file: $0.file ?? ($0.name.isEmpty ? nil : $0.name + ".md"), name: $0.name) }
        let all = Set((memNames + candNames).flatMap { $0 })
        var memories: [Result] = []
        for (i, m) in inv.memories.enumerated() {
            let own = Set(memNames[i])
            var r = Result()
            let refs = byRefs(m.text, cases: inv.cases)
            r.files = merge(refs.found, matchByName(exact: memNames[i], cases: inv.cases, claimed: all.subtracting(own)))
            r.missing = r.files.isEmpty ? refs.missing : []
            memories.append(r)
        }
        var candidates: [Result] = []
        for (i, c) in inv.candidates.enumerated() {
            let own = Set(candNames[i])
            var r = Result()
            // 规则要求候选行里写证据在哪：先认行里写的，没写（或写的不在）再按名字找
            let refs = byRefs(c.line + "\n" + c.text, cases: inv.cases)
            r.files = refs.found
            if r.files.isEmpty {
                r.files = matchByName(exact: candNames[i], cases: inv.cases, claimed: all.subtracting(own))
                r.byName = !r.files.isEmpty
            }
            r.missing = r.files.isEmpty ? refs.missing : []
            candidates.append(r)
        }
        return (memories, candidates)
    }

    private static func merge(_ a: [String], _ b: [String]) -> [String] {
        var out = a
        for x in b where !out.contains(x) { out.append(x) }
        return out
    }

    /// 没有证据的有几条（确认过的 + 候选）：记忆页的统计卡和后台整理的汇报都用这个数
    static func missingCount(_ inv: MemoryInventory) -> Int {
        let r = check(inv)
        return r.memories.filter { !$0.has }.count + r.candidates.filter { !$0.has }.count
    }

    static func missingCount(in dir: URL) -> Int { missingCount(MemoryInventory.read(dir)) }
}
