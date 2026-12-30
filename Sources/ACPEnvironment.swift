// ACPEnvironment.swift — 运行环境：找 node、找/下载适配器、拼子进程环境变量（只在 setupQueue 上调用）
import Foundation

/// 改写、前台对话、无人值守各用独立进程。后台从不自动安装适配器。
enum ACPProfile { case rewrite, agent, unattended }

struct ACPAdapterPackage {
    let name: String
    let version: String
    let requiredDeps: [String]
    let minNodeMajor: Int
}

extension RewriteAgent {
    var package: ACPAdapterPackage? {
        switch self {
        case .agy, .kimi, .dsh, .pi: return nil
        case .codex:
            return ACPAdapterPackage(name: "@agentclientprotocol/codex-acp", version: "2.6.0",
                                     requiredDeps: ["@openai/codex"], minNodeMajor: 20)
        case .claude:
            return ACPAdapterPackage(name: "@agentclientprotocol/claude-agent-acp", version: "0.107.0",
                                     requiredDeps: ["@anthropic-ai/claude-agent-sdk"], minNodeMajor: 22)
        }
    }
}

struct ACPRuntimeInfo: Hashable {
    let path: String
    let version: String?
    let bundled: Bool
}

struct ACPLaunchSpec {
    let cli: ACPRuntimeInfo
    let node: String
    let arguments: [String]
    let environment: [String: String]
    let summary: String
}

/// 只跟踪一次本机检查或手动准备过程中由我们启动的短命令。取消不能影响其他会话或此前安装的包。
final class ACPServicePreparation {
    private let lock = NSLock()
    private var stopped = false
    private var running: Process?
    var cancelled: Bool { lock.withLock { stopped } }
    // 以下字段只由 setupQueue 访问，探测失败时不直接跳到下载。
    var cacheQueryFailed = false

    func attach(_ process: Process) {
        let stopNow = lock.withLock {
            running = process
            return stopped
        }
        // 覆盖检查取消标志和 Process.run() 之间发生的取消。
        if stopNow { stop(process) }
    }

    func detach() { lock.withLock { running = nil } }

    func cancel() {
        let process: Process? = lock.withLock {
            guard !stopped else { return nil }
            stopped = true
            return running
        }
        if let process { stop(process) }
    }

    func stop(_ process: Process) {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        guard pid > 1 else { return }
        // npx 可能再拉起安装脚本。只有确认子进程自成进程组时才向该组发信号。
        func signal(_ value: Int32) {
            guard process.isRunning, process.processIdentifier == pid else { return }
            let ownGroup = getpgid(pid) == pid && getpgrp() != pid
            _ = kill(ownGroup ? -pid : pid, value)
        }
        signal(SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) { signal(SIGKILL) }
    }
}

enum ACPEnvironment {
    static let setupQueue = DispatchQueue(label: "tapkite.acp.setup", qos: .utility)
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    /// 空的临时工作目录（session 的 cwd；里面不放任何东西）
    static func workspaceURL() -> URL {
        let u = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/TapKite/acp-workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Codex 会话的精简配置（经 CODEX_CONFIG 传给 codex-acp，作为 thread/start 的 config 覆盖）：
    /// 关掉 MCP / 插件 / 联网搜索 / shell 等工具与相关说明，减少上下文（约 16k → 9k token），也避免副作用
    static let codexLeanConfig: [String: Any] = [
        "mcp_servers": [String: Any](),
        "web_search": "disabled",
        "project_doc_max_bytes": 0,
        "notify": [Any](),
        "history": ["persistence": "none"],
        "include_permissions_instructions": false,
        "include_environment_context": false,
        "include_apps_instructions": false,
        "include_collaboration_mode_instructions": false,
        "features": [
            "shell_tool": false, "unified_exec": false, "apps": false, "plugins": false,
            "computer_use": false, "browser_use": false, "browser_use_external": false, "in_app_browser": false,
            "image_generation": false, "view_image": false, "multi_agent": false, "goals": false,
            "skill_search": false, "tool_suggest": false, "sleep_tool": false, "hooks": false,
            "memories": false, "shell_snapshot": false, "js_repl": false,
        ],
    ]

    // MARK: 准备启动参数（必要时下载）

    static func prepare(agent: RewriteAgent, profile: ACPProfile, allowInstall: Bool = true,
                        preparation: ACPServicePreparation? = nil, inspectCLI: Bool = false,
                        onInstalling: () -> Void) -> Result<ACPLaunchSpec, ACPRewriteError> {
        // 自带 ACP 的命令行：直接起它（Node 写的要先找到 node，放进 PATH）
        if let d = agent.direct {
            let candidates = agent.localCommands()
            guard !candidates.isEmpty else { return .failure(.startFailed(agent, "本机没找到 \(agent.commandName) 命令")) }
            let node = findNode(minMajor: 18, preparation: preparation)
            if d.needsNode && node == nil { return .failure(.nodeMissing(minMajor: 18)) }
            var env = childEnvironment(agent: agent, node: node, profile: profile)
            let cli = selectCLI(candidates, inspect: inspectCLI, environment: env)
            let exe = cli.path
            let tag = (profile == .agent ? "[Agent] " : "") + (cli.version.map { "v\($0) · " } ?? "")
            if agent == .pi {
                // Pi 没有 ACP：起 node 跑转换脚本，脚本再按会话去起 pi --mode rpc
                guard let node, let bridge = piBridgeScript() else { return .failure(.startFailed(agent, "找不到 Pi 的转换脚本 pi-acp-bridge.mjs")) }
                env["PI_BIN"] = exe
                return .success(ACPLaunchSpec(cli: cli, node: node.path, arguments: [bridge], environment: env,
                                              summary: tag + "node \(node.version) · pi-acp-bridge → " + exe.replacingOccurrences(of: home, with: "~")))
            }
            let summary = tag + exe.replacingOccurrences(of: home, with: "~") + " " + d.args.joined(separator: " ")
            return .success(ACPLaunchSpec(cli: cli, node: exe, arguments: d.args, environment: env, summary: summary))
        }
        guard let pkg = agent.package else { return .failure(.startFailed(agent, "没有适配器")) }
        guard let node = findNode(minMajor: pkg.minNodeMajor, preparation: preparation) else { return .failure(.nodeMissing(minMajor: pkg.minNodeMajor)) }
        var adapter = findAdapter(pkg, node: node)
        // npm 与 npx 要使用同一套 PATH、配置环境和工作目录；目录也会决定是否采用项目的 .npmrc。
        let packageEnvironment = childEnvironment(agent: agent, node: node)
        if adapter == nil, allowInstall, let preparation {
            // 只有显式准备会在下载前运行 npm config。命令返回的位置只在本次运行有效。
            adapter = findAdapter(pkg, node: node, askNpm: true, preparation: preparation, environment: packageEnvironment)
            if preparation.cacheQueryFailed { return .failure(.adapterInstallFailed(agent, "未能检查 npm 缓存，请重新准备")) }
        }
        if adapter == nil {
            guard allowInstall else { return .failure(.startFailed(agent, "请在 AI 助手设置中准备本机服务")) }
            guard preparation?.cancelled != true else { return .failure(.cancelled) }
            onInstalling()
            if case .failure(let e) = install(agent, node: node, preparation: preparation, environment: packageEnvironment) { return .failure(e) }
            adapter = findAdapter(pkg, node: node, askNpm: preparation == nil, environment: packageEnvironment)
            if adapter == nil { return .failure(.adapterInstallFailed(agent, "下载完成但在 npm 缓存里找不到 \(pkg.name)")) }
        }
        guard let a = adapter else { return .failure(.startFailed(agent, "找不到适配器")) }
        var env = profile == .rewrite ? packageEnvironment : childEnvironment(agent: agent, node: node, profile: profile)
        let paths = agent.localCommands(nodeDir: (node.path as NSString).deletingLastPathComponent)
        let cli = adapterCLI(agent: agent, paths: paths, root: a.root, inspect: inspectCLI, environment: &env)
        var summary = (profile == .agent ? "[Agent] " : "") + "node \(node.version) · \(pkg.name)@\(a.version) · \(a.script.replacingOccurrences(of: home, with: "~"))"
        let path = cli.path.replacingOccurrences(of: home, with: "~")
        summary += " · \(agent.rawValue)=\(path) · \(cli.bundled ? "备用" : "本机") \(cli.version ?? "版本未知")"
        return .success(ACPLaunchSpec(cli: cli, node: node.path, arguments: [a.script], environment: env, summary: summary))
    }

    /// Pi 的转换脚本：应用包里的；没打包时（测试、直接跑编出来的二进制）用环境变量 TAPKITE_PI_BRIDGE 或当前目录下 Resources/ 里的
    static func piBridgeScript() -> String? {
        let fm = FileManager.default
        var c = [Bundle.main.path(forResource: "pi-acp-bridge", ofType: "mjs"), ProcessInfo.processInfo.environment["TAPKITE_PI_BRIDGE"]].compactMap { $0 }
        c.append(fm.currentDirectoryPath + "/Resources/pi-acp-bridge.mjs")
        return c.first { fm.fileExists(atPath: $0) }
    }

    // MARK: node

    struct NodeInfo { let path: String; let version: String; let major: Int }
    private struct NodeStamp: Equatable {
        let device: dev_t, inode: ino_t, size: off_t, seconds: Int, nanos: Int
        init?(_ path: String) {
            var s = stat()
            guard stat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
            device = s.st_dev; inode = s.st_ino; size = s.st_size
            seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec
        }
    }
    private static var nodeCache: [String: (stamp: NodeStamp, info: NodeInfo)] = [:]

    /// 升级 Node 常会原地替换可执行文件或改指符号链接。只缓存同一个文件的成功探测。
    private static func probeNode(_ path: String, preparation: ACPServicePreparation?) -> NodeInfo? {
        guard let stamp = NodeStamp(path) else { return nil }
        if let cached = nodeCache[path], stamp == cached.stamp { return cached.info }
        let r = run(path, ["--version"], env: nil, timeout: 10, preparation: preparation)
        let version = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preparation?.cancelled != true, r.code == 0, let major = parseVersion(version)?.first,
              major > 0, stamp == NodeStamp(path) else { return nil }
        let result = NodeInfo(path: path, version: version, major: major)
        nodeCache[path] = (stamp, result)
        return result
    }

    static func findNode(minMajor: Int, preparation: ACPServicePreparation? = nil) -> NodeInfo? {
        let fm = FileManager.default
        var candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node",
                          "\(home)/.local/bin/node", "/opt/local/bin/node"]
        // 版本管理器（nvm / fnm / asdf / mise）：新版本优先
        let managed: [(String, String)] = [
            ("\(home)/.nvm/versions/node", "bin/node"),
            ("\(home)/Library/Application Support/fnm/node-versions", "installation/bin/node"),
            ("\(home)/.local/share/fnm/node-versions", "installation/bin/node"),
            ("\(home)/.asdf/installs/nodejs", "bin/node"),
            ("\(home)/.local/share/mise/installs/node", "bin/node"),
        ]
        for (dir, sub) in managed {
            let vs = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
            let sorted = vs.sorted { compareVersions(parseVersion($0) ?? [0], parseVersion($1) ?? [0]) > 0 }
            candidates += sorted.map { "\(dir)/\($0)/\(sub)" }
        }
        for c in candidates where fm.isExecutableFile(atPath: c) {
            if preparation?.cancelled == true { return nil }
            if let info = probeNode(c, preparation: preparation), info.major >= minMajor { return info }
        }
        return nil
    }

    // MARK: 适配器

    struct AdapterInfo { let root: String; let script: String; let version: String }
    private static var extraCacheDir: String?

    /// 只处理当前用户 ~/.npmrc 里唯一、未展开的绝对 cache 路径。其它格式留给显式准备时的 npm。
    private enum UserCache {
        private static func trusted(_ s: stat) -> Bool { s.st_uid == geteuid() && s.st_mode & 0o022 == 0 }

        /// 配置、目录列表及包元数据都从已校验的描述符读，不跟随路径中任何链接。
        static func checked<T>(_ path: String, directory: Bool = false, _ body: (Int32, stat) -> T?) -> T? {
            let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | (directory ? O_DIRECTORY : 0))
            guard fd >= 0 else { return nil }
            defer { Darwin.close(fd) }
            var s = stat(), after = stat()
            guard fstat(fd, &s) == 0, trusted(s),
                  directory ? s.st_mode & S_IFMT == S_IFDIR : (s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1)
            else { return nil }
            // 缓存或包不能经过其它用户所有、或可被他人改写的子目录。
            var parent = home
            for component in path.dropFirst(home.count).split(separator: "/").dropLast() {
                parent += "/" + component
                var dir = stat()
                guard lstat(parent, &dir) == 0, trusted(dir), dir.st_mode & S_IFMT == S_IFDIR else { return nil }
            }
            guard let result = body(fd, s), lstat(path, &after) == 0,
                  s.st_dev == after.st_dev, s.st_ino == after.st_ino, s.st_mode == after.st_mode,
                  s.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
            else { return nil }
            return result
        }

        static func read(_ path: String, limit: Int) -> Data? {
            checked(path) { fd, s in
                guard s.st_size > 0 && s.st_size <= limit else { return nil }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                guard let bytes = try? file.read(upToCount: limit + 1), bytes.count == s.st_size else { return nil }
                return bytes
            }
        }

        static func roots() -> [String]? {
            guard checked(home, directory: true, { _, _ in true }) == true,
                  let data = read(home + "/.npmrc", limit: 65536), !data.contains(0) else { return nil }
            var directory: String?
            for raw in data.split(separator: 10) {
                let line = raw.drop { $0 == 32 || $0 == 9 }
                if let first = line.first, "[\"'".utf8.contains(first) { return nil }
                // 只把 cache 的值解码为字符串。混合大小写或重复的键均交给 npm 判断。
                guard line.prefix(5).elementsEqual("cache".utf8, by: { $0 | 0x20 == $1 }) else { continue }
                let rest = line.dropFirst(5).drop { $0 == 32 || $0 == 9 }
                guard line.starts(with: "cache".utf8), rest.first == UInt8(ascii: "="), directory == nil,
                      let value = String(bytes: rest.dropFirst(), encoding: .utf8) else { return nil }
                let path = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard path.hasPrefix(home + "/"), !path.contains(where: { $0.isNewline || "\"'$`\\#;~".contains($0) }),
                      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
                directory = path
            }
            guard let directory, checked(directory, directory: true, { _, s in s.st_mode & 0o077 == 0 }) == true else { return nil }
            let npx = directory + "/_npx"
            return checked(npx, directory: true) { fd, _ in
                let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
                guard copy >= 0 else { return nil }
                guard let stream = fdopendir(copy) else { Darwin.close(copy); return nil }
                defer { closedir(stream) }
                var roots: [String] = []
                while let entry = readdir(stream) {
                    let size = Int(entry.pointee.d_namlen)
                    let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(size), encoding: .utf8) }
                    if let name, !name.hasPrefix(".") { roots.append(npx + "/" + name + "/node_modules") }
                }
                return roots
            }
        }
    }

    static func findAdapter(_ pkg: ACPAdapterPackage, node: NodeInfo, askNpm: Bool = false,
                            preparation: ACPServicePreparation? = nil, environment: [String:String]? = nil) -> AdapterInfo? {
        let fm = FileManager.default
        var roots: [String] = []
        var cacheDirs = ["\(home)/.npm"]
        let env = environment ?? ProcessInfo.processInfo.environment
        if let c = env["npm_config_cache"] ?? env["NPM_CONFIG_CACHE"] { cacheDirs.insert(c, at: 0) }
        if askNpm && (extraCacheDir == nil || preparation != nil) {
            let npm = (node.path as NSString).deletingLastPathComponent + "/npm"
            if fm.isExecutableFile(atPath: npm) {
                let r = run(npm, ["config", "get", "cache"], env: env, timeout: 20,
                            cwd: NSTemporaryDirectory(), preparation: preparation)
                let dir = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
                if r.code == 0, dir.hasPrefix("/"), !dir.contains(where: \.isNewline) { extraCacheDir = dir }
                else { preparation?.cacheQueryFailed = true }
            } else {
                preparation?.cacheQueryFailed = true
            }
        }
        if let e = extraCacheDir { cacheDirs.append(e) }
        for c in cacheDirs {
            let npx = "\(c)/_npx"
            for h in (try? fm.contentsOfDirectory(atPath: npx)) ?? [] { roots.append("\(npx)/\(h)/node_modules") }
        }
        roots.append(((node.path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent + "/lib/node_modules")

        if let existing = adapter(pkg, in: roots, configured: false) { return existing }
        // 仅旧路径均未命中且没有环境覆盖时，才检查本人的私有缓存。
        guard !askNpm, !env.keys.contains(where: { ["npm_config_cache", "npm_config_userconfig"].contains($0.lowercased()) }),
              let configured = UserCache.roots() else { return nil }
        return adapter(pkg, in: configured, configured: true)
    }

    private static func adapter(_ pkg: ACPAdapterPackage, in roots: [String], configured: Bool) -> AdapterInfo? {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool {
            configured ? UserCache.checked(path) { _, _ in true } == true : fm.fileExists(atPath: path)
        }
        guard let want = parseVersion(pkg.version) else { return nil }
        var best: (AdapterInfo, [Int])?
        for root in roots {
            let dir = "\(root)/\(pkg.name)"
            let manifest = "\(dir)/package.json"
            guard let data = configured ? UserCache.read(manifest, limit: 1 << 20) : fm.contents(atPath: manifest),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let vs = json["version"] as? String, let v = parseVersion(vs) else { continue }
            // 同一大版本、不低于固定版本；依赖必须装全（中途中断的下载会缺）
            guard v.first == want.first, compareVersions(v, want) >= 0 else { continue }
            guard pkg.requiredDeps.allSatisfy({ exists("\(root)/\($0)/package.json") }) else { continue }
            var binRel: String?
            if let b = json["bin"] as? String { binRel = b }
            else if let b = json["bin"] as? [String: Any] { binRel = (b.values.first as? String) }
            binRel = binRel ?? json["main"] as? String
            guard let rel = binRel, !configured || (!rel.hasPrefix("/") && !rel.utf8.contains(0) && !rel.split(separator: "/").contains("..")) else { continue }
            let script = configured ? dir + "/" + rel : ((dir as NSString).appendingPathComponent(rel) as NSString).standardizingPath
            guard exists(script) else { continue }
            let info = AdapterInfo(root: root, script: script, version: vs)
            if compareVersions(v, want) == 0 { return info }   // 正好是固定版本：直接用
            if best == nil || compareVersions(v, best!.1) > 0 { best = (info, v) }
        }
        return best?.0
    }

    /// 用 npx 把固定版本下载进 npx 缓存（`npx --yes pkg@ver --version`，下载完立即退出）
    static func install(_ agent: RewriteAgent, node: NodeInfo, preparation: ACPServicePreparation?, environment: [String:String]) -> Result<Void, ACPRewriteError> {
        guard let pkg = agent.package else { return .failure(.adapterInstallFailed(agent, "没有适配器")) }
        let npx = (node.path as NSString).deletingLastPathComponent + "/npx"
        guard FileManager.default.isExecutableFile(atPath: npx) else {
            return .failure(.adapterInstallFailed(agent, "找不到 npx（\(npx)）"))
        }
        let t0 = Date()
        let r = run(npx, ["--yes", "\(pkg.name)@\(pkg.version)", "--version"],
                    env: environment, timeout: 15 * 60,
                    cwd: NSTemporaryDirectory(), preparation: preparation)
        guard preparation?.cancelled != true else { return .failure(.cancelled) }
        let secs = Int(Date().timeIntervalSince(t0))
        if r.timedOut { return .failure(.adapterInstallFailed(agent, "超过 15 分钟仍未完成，请检查网络")) }
        guard r.code == 0 else {
            let tail = r.err.split(separator: "\n").suffix(3).joined(separator: " | ")
            Log.info("[ACP] npx 下载 \(pkg.name) 失败（\(secs)s）：\(tail)")
            return .failure(.adapterInstallFailed(agent, tail.isEmpty ? "npx 退出码 \(r.code)" : String(tail.prefix(300))))
        }
        Log.info("[ACP] npx 下载 \(pkg.name)@\(pkg.version) 完成（\(secs)s）")
        return .success(())
    }

    // MARK: 子进程环境

    /// 只有实际启动和设置页查看版本会探测 CLI。文件替换后重新探测，探测失败仍尊重本机命令。
    private static var versions: [String: (NodeStamp, String)] = [:]
    private static func cliVersion(_ path: String, environment: [String: String]) -> String? {
        guard let stamp = NodeStamp(path) else { return nil }
        if let (old, version) = versions[path], stamp == old { return version }
        let result = run(path, ["--version"], env: environment, timeout: 2, cwd: NSTemporaryDirectory())
        guard result.code == 0, stamp == NodeStamp(path) else { return nil }
        let text = String((result.out.isEmpty ? result.err : result.out).prefix(256))
        guard let range = text.range(of: #"[0-9]+\.[0-9]+(?:\.[0-9]+)*(?:-[\w.-]+)?"#, options: .regularExpression) else { return nil }
        let version = String(text[range])
        versions[path] = (stamp, version)
        return version
    }

    static func selectCLI(_ paths: [String], inspect: Bool, environment: [String: String]) -> ACPRuntimeInfo {
        var best = ACPRuntimeInfo(path: paths[0], version: nil, bundled: false)
        guard inspect else { return best }
        for path in paths {
            guard let v = cliVersion(path, environment: environment) else { continue }
            if best.version == nil || compareVersions(parseVersion(v) ?? [], best.version.flatMap(parseVersion) ?? []) > 0 {
                best = ACPRuntimeInfo(path: path, version: v, bundled: false)
            }
        }
        return best
    }

    static func adapterCLI(agent: RewriteAgent, paths: [String], root: String, inspect: Bool,
                           environment env: inout [String: String]) -> ACPRuntimeInfo {
        let key = agent == .codex ? "CODEX_PATH" : "CLAUDE_CODE_EXECUTABLE"
        if !paths.isEmpty {
            let cli = selectCLI(paths, inspect: inspect, environment: env)
            env[key] = cli.path
            return cli
        }
        // 让适配器按自己的默认规则启动。只报告其 CLI 入口，不把适配器版本当作模型客户端版本。
        env.removeValue(forKey: key)
        let path = agent == .codex ? root + "/@openai/codex/bin/codex.js"
            : root + "/@anthropic-ai/claude-agent-sdk-darwin-arm64/claude"
        let version = inspect ? cliVersion(path, environment: env) : nil
        return ACPRuntimeInfo(path: path, version: version, bundled: true)
    }

    static func childEnvironment(agent: RewriteAgent, node: NodeInfo?, profile: ACPProfile = .rewrite) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // 若本进程本身跑在 Claude Code / Codex 里（例如开发时跑测试），去掉会让子进程以为自己是嵌套会话的变量
        let stripExact: Set<String> = ["CLAUDECODE", "CLAUDE_PID", "CLAUDE_EFFORT", "AI_AGENT", "CLAUDE_CODE_ENTRYPOINT",
                                       "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_SESSION_ATTENDED",
                                       "CLAUDE_CODE_MESSAGING_SOCKET", "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_EXECPATH",
                                       "CLAUDE_CODE_SSE_PORT", "CODEX_THREAD_ID", "CODEX_SANDBOX", "CODEX_SANDBOX_NETWORK_DISABLED"]
        for k in Array(env.keys) where stripExact.contains(k) || k.hasPrefix("CLAUDE_PLUGIN_") || k.hasPrefix("CODEX_COMPANION_") {
            env.removeValue(forKey: k)
        }
        // GUI 应用的 PATH 很短：node 所在目录放最前，再补常见目录
        let nodeDir = node.map { ($0.path as NSString).deletingLastPathComponent } ?? ""
        var parts = [nodeDir, "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        parts += (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        env["PATH"] = parts.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        if env["HOME"] == nil { env["HOME"] = home }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["NO_BROWSER"] = "1"          // 未登录时不要替用户打开浏览器
        env["NO_COLOR"] = "1"
        switch agent {
        case .codex:
            // 改写：精简配置；Agent：完全跟随 config.toml，只额外打开实时联网搜索
            let cfg: [String: Any] = profile == .rewrite ? codexLeanConfig : ["web_search": "live"]
            if let data = try? JSONSerialization.data(withJSONObject: cfg),
               let s = String(data: data, encoding: .utf8) { env["CODEX_CONFIG"] = s }
            // 只有普通前台对话按全局偏好启动。无人值守会话还会在模型配置完成后核对服务实际返回的模式。
            env["INITIAL_AGENT_MODE"] = profile == .agent ? ACPAgentPrefs.modes(.codex, Settings.shared.agentPermission)[0] : "read-only"
        case .claude:
            env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"   // 不发遥测/错误上报，不自动更新
            env["DISABLE_AUTOUPDATER"] = "1"
            env["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"   // 记忆统一用 ~/tapkite/memory（见 AgentMemory），不用 Claude 按目录分的那份
            // 一条命令默认最多等 30 秒（默认 2 分钟）就转到后台、把控制交回 Agent：卡住的 osascript 之类不会让用户干等；
            // 知道要跑很久的命令 Agent 可以自己给更长的超时
            env["BASH_DEFAULT_TIMEOUT_MS"] = "30000"
        case .agy, .kimi, .dsh, .pi:
            break
        }
        return env
    }

    // MARK: 工具

    struct RunResult { let code: Int32; let out: String; let err: String; let timedOut: Bool }

    /// 同步运行一个短命令并收集输出（只在后台队列调用）
    static func run(_ exe: String, _ args: [String], env: [String: String]?, timeout: TimeInterval, cwd: String? = nil,
                    preparation: ACPServicePreparation? = nil) -> RunResult {
        let cancelled = RunResult(code: -1, out: "", err: "", timedOut: false)
        if preparation?.cancelled == true { return cancelled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let e = env { p.environment = e }
        if let c = cwd { p.currentDirectoryURL = URL(fileURLWithPath: c) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        let lock = NSLock()
        var outData = Data(), errData = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { lock.lock(); outData.append(d); lock.unlock() }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil } else { lock.lock(); errData.append(d); if errData.count > 1 << 20 { errData.removeFirst(errData.count - (1 << 20)) }; lock.unlock() }
        }
        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sem.signal() }
        do { try p.run() } catch {
            return RunResult(code: -1, out: "", err: error.localizedDescription, timedOut: false)
        }
        preparation?.attach(p)
        defer { preparation?.detach() }
        var timedOut = false
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            // 被动检查也必须有超时上限，但它没有执行 npm 配置探测及下载的权限。
            (preparation ?? ACPServicePreparation()).stop(p)
            _ = sem.wait(timeout: .now() + 3)
        }
        // 把管道里剩下的读干净
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        if preparation?.cancelled == true { return cancelled }
        if timedOut { return RunResult(code: -1, out: "", err: "", timedOut: true) }
        // 若命令已退出但孙进程仍持有管道，不能为 EOF 阻塞整条服务检查队列。
        func remainder(_ stream: FileHandle) -> Data {
            let fd = stream.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else { return Data() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while data.count < 1 << 20 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                data.append(contentsOf: buffer.prefix(n))
            }
            return data
        }
        let restOut = remainder(out.fileHandleForReading)
        let restErr = remainder(err.fileHandleForReading)
        lock.lock()
        outData.append(restOut)
        errData.append(restErr)
        let o = String(decoding: outData, as: UTF8.self), e = String(decoding: errData, as: UTF8.self)
        lock.unlock()
        return RunResult(code: timedOut ? -1 : p.terminationStatus, out: o, err: e, timedOut: timedOut)
    }

    /// "v25.9.0" / "2.6.0" → [25, 9, 0]；预发布版（含 "-"）返回 nil
    static func parseVersion(_ s: String) -> [Int]? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("v") { t.removeFirst() }
        guard !t.contains("-"), !t.isEmpty else { return nil }
        let parts = t.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.map { $0! }
    }

    static func compareVersions(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}
