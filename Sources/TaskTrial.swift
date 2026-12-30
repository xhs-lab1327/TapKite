// TaskTrial.swift — 条件任务的一次本机试跑要用的东西：定下来的脚本和环境、草稿目录、用户同意过哪几张卡。什么时候跑、跑完怎么办在 TaskTools。
import Foundation
import CryptoKit

/// 从用户点了确认到保存，只使用这份脚本和同一执行环境。摘要仅供本进程核对，
/// 不将环境变量、原脚本、会话上下文或探针输出写入日志或发回工具调用方。
struct TaskTrialPlan {
    let id = UUID()
    let key: String
    let signature: String
    let definition: TaskDefinition
    let previous: TaskDefinition?
    let script: String
    let fileName: String
    let directory: URL
    let destination: URL
    let environment: [String: String]
    let fingerprint: SHA256.Digest

    var executable: Bool { script.hasPrefix("#!") }
    var scriptURL: URL { directory.appendingPathComponent(fileName) }
    var state: URL { directory.appendingPathComponent("state", isDirectory: true) }
    var unsaved: String { previous == nil ? "没有创建任务" : "任务没改" }

    init?(key: String, signature: String, definition: TaskDefinition, previous: TaskDefinition?, script: String,
          caller: TaskToolCaller, drafts: URL, tasks: URL) {
        guard let fileName = definition.trigger.probe?.script, fileName == TaskToolArgs.scriptName(script) else { return nil }
        self.key = key
        self.signature = signature
        self.definition = definition
        self.previous = previous
        self.script = script
        self.fileName = fileName
        directory = drafts.appendingPathComponent(id.uuidString, isDirectory: true)
        destination = tasks.appendingPathComponent(definition.id.uuidString, isDirectory: true)
        environment = ShellProbeRunner.environment(directory: directory, taskID: definition.id)
        guard let hash = Self.hash(key, caller.context, definition, previous, script, directory, destination, environment)
            else { return nil }
        fingerprint = hash
    }

    func matches(_ context: TaskContext?, current: TaskDefinition?) -> Bool {
        guard current == previous else { return false }
        let env = ShellProbeRunner.environment(directory: directory, taskID: definition.id)
        return Self.hash(key, context, definition, current, script, directory, destination, env) == fingerprint
    }

    private static func hash(_ key: String, _ context: TaskContext?, _ proposed: TaskDefinition, _ old: TaskDefinition?,
                             _ script: String, _ directory: URL, _ destination: URL, _ env: [String: String]) -> SHA256.Digest? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let shebang = script.hasPrefix("#!") ? String(script.dropFirst(2).prefix { !$0.isNewline }) : "/bin/sh"
        let words = shebang.split(whereSeparator: \.isWhitespace).map(String.init)
        var interpreters = [String]()
        if let command = words.first {
            interpreters.append(fileIdentity(URL(fileURLWithPath: command)))
            if command == "/usr/bin/env", let name = words.dropFirst().first(where: { !$0.hasPrefix("-") && !$0.contains("=") }) {
                let search = (env["PATH"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
                if let selected = search.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
                    interpreters.append(fileIdentity(selected))
                }
            }
        }
        var previousVersion = ""
        if let oldName = old?.trigger.probe?.script {
            guard TaskStore.relativeScriptProblem(oldName) == nil else { return nil }
            let prior = destination.appendingPathComponent(oldName)
            if FileManager.default.fileExists(atPath: prior.path) {
                guard let bytes = safeScript(prior), prior.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().appendingPathComponent(oldName).path else { return nil }
                previousVersion = fileIdentity(prior) + SHA256.hash(data: bytes).description
            }
        }
        let locations = [directory.path, directory.deletingLastPathComponent().resolvingSymlinksInPath().path,
                         destination.resolvingSymlinksInPath().path, fileIdentity(destination), previousVersion]
        // 对 UTF-8 字节而非 Swift String 的规范等价性做比较。各字段以 JSON 独立编码以保留边界。
        do {
            let fields = try [encoder.encode(context), encoder.encode(proposed), encoder.encode(old),
                              encoder.encode(env), encoder.encode(interpreters), encoder.encode(locations),
                              Data(key.utf8), Data(script.utf8)]
            return try SHA256.hash(data: encoder.encode(fields))
        } catch { return nil }
    }

    static func fileIdentity(_ url: URL) -> String {
        var st = stat()
        let path = url.resolvingSymlinksInPath().path
        guard stat(path, &st) == 0 else { return path + "|missing" }
        if st.st_mode & S_IFMT == S_IFDIR { return "\(path)|\(st.st_dev)|\(st.st_ino)|\(st.st_mode)" }
        return "\(path)|\(st.st_dev)|\(st.st_ino)|\(st.st_mode)|\(st.st_mtimespec.tv_sec)|\(st.st_mtimespec.tv_nsec)"
    }

    static func safeScript(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size <= TaskToolArgs.maxScriptBytes else { return nil }
        return try? handle.read(upToCount: TaskToolArgs.maxScriptBytes + 1)
    }

    static func ordinaryDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    var draftIdentity: String {
        [directory, state, scriptURL].map(Self.fileIdentity).joined(separator: "\n")
    }

    /// 只有用户在确认卡上同意之后才创建。创建失败不接管或删除已有目录。
    func prepare(check: () throws -> Void) throws -> String {
        try check()
        let fm = FileManager.default, base = directory.deletingLastPathComponent()
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: attrs)
        guard Self.ordinaryDirectory(base) else { throw CocoaError(.fileWriteNoPermission) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: attrs)
        do {
            try fm.createDirectory(at: state, withIntermediateDirectories: false, attributes: attrs)
            if previous?.trigger.probe != nil {
                let seed = destination.appendingPathComponent("state", isDirectory: true)
                guard Self.ordinaryDirectory(destination) else { throw CocoaError(.fileReadNoPermission) }
                if fm.fileExists(atPath: seed.path) { try Self.copyContents(of: seed, to: state, check: check) }
            }
            try check()
            try Self.writeScript(script, to: scriptURL, replacing: false)
            return draftIdentity
        } catch {
            Self.removeDraft(directory)
            throw error
        }
    }

    func verifyDraft() -> Bool {
        Self.ordinaryDirectory(directory.deletingLastPathComponent()) && Self.ordinaryDirectory(directory) &&
        Self.ordinaryDirectory(state) && Self.safeScript(scriptURL) == Data(script.utf8) &&
        FileManager.default.isExecutableFile(atPath: scriptURL.path) == executable
    }

    /// 在同一目录把原文字节和执行权限都准备好，再一次性安装。
    static func writeScript(_ script: String, to url: URL, replacing: Bool) throws {
        let staging = url.deletingLastPathComponent().appendingPathComponent(".trial-" + UUID().uuidString)
        try Data(script.utf8).write(to: staging, options: .withoutOverwriting)
        defer { unlink(staging.path) }
        guard chmod(staging.path, script.hasPrefix("#!") ? 0o700 : 0o600) == 0,
              renamex_np(staging.path, url.path, replacing ? 0 : UInt32(RENAME_EXCL)) == 0
        else { throw CocoaError(.fileWriteNoPermission) }
    }

    /// 只复制本地普通游标文件。运行历史单独归 TapKite 管理，试跑不可读取或覆盖。
    static func copyContents(of src: URL, to dst: URL, check: () throws -> Void = {}) throws {
        let fm = FileManager.default
        guard ordinaryDirectory(src), ordinaryDirectory(dst) else { throw CocoaError(.fileReadNoPermission) }
        for item in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) where item.lastPathComponent.lowercased() != ".tapkite" {
            try check()
            let to = dst.appendingPathComponent(item.lastPathComponent)
            if ordinaryDirectory(item) {
                if !fm.fileExists(atPath: to.path) { try fm.createDirectory(at: to, withIntermediateDirectories: false) }
                try copyContents(of: item, to: to, check: check)
            } else {
                let fd = open(item.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
                let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? source.close() }
                var st = stat()
                guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1 else { throw CocoaError(.fileReadNoPermission) }
                let tmp = dst.appendingPathComponent(".copy-" + UUID().uuidString)
                let out = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard out >= 0 else { throw CocoaError(.fileWriteNoPermission) }
                let target = FileHandle(fileDescriptor: out, closeOnDealloc: true)
                defer { try? target.close(); unlink(tmp.path) }
                while let block = try source.read(upToCount: 256 * 1024), !block.isEmpty {
                    try check()
                    try target.write(contentsOf: block)
                }
                try target.close()
                guard rename(tmp.path, to.path) == 0 else { throw CocoaError(.fileWriteNoPermission) }
            }
        }
    }

    static func removeDraft(_ dir: URL) { try? FileManager.default.removeItem(at: dir) }
}

/// 用户在确认卡上同意过的（会话 + 卡上的内容）：到什么时候、试跑没通过还能不问再试几次
struct TaskConsents {
    private var given = [String: (expires: Date, left: Int)]()

    mutating func grant(_ k: String, until: Date, tries: Int) { given[k] = (until, tries) }

    /// 这张卡用户刚同意过、试跑没通过：再试一次不用问。用掉一次
    mutating func take(_ k: String, now: Date) -> Bool {
        given = given.filter { $0.value.expires > now }
        guard let c = given[k], c.left > 0 else { return false }
        given[k] = (c.expires, c.left - 1)
        return true
    }

    func left(_ k: String) -> Int { given[k]?.left ?? 0 }
    mutating func clear(_ k: String) { given[k] = nil }
}
