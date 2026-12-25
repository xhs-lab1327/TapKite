
// The file-private helpers above allow a preflight that REFUSES to call
// ACPRewriter if it would run anything but this test's stand-ins.
func requireOfflineAdapters() {
    let env = ProcessInfo.processInfo.environment
    guard let root = env["TAPKITE_PRACTICE_SANDBOX"], root.contains("/build/native14/practice/isolated-"),
          env["HOME"] == root, ACPEnvironment.home == root else {
        print("SKIP: HOME must be an isolated build directory")
        exit(2)
    }
    func validateAvailability(_ agent: RewriteAgent, expecting: Bool, practice: Bool = true) {
        var result: Bool?
        let check = practice ? ACPRewriter.checkPracticeAvailability : ACPRewriter.checkLocalService
        check(agent) { value in
            precondition(Thread.isMainThread)
            precondition(result == nil)
            result = (try? value.get()) != nil
        }
        precondition(result == nil, "availability check must be asynchronous")
        let end = Date().addingTimeInterval(5)
        while result == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard result == expecting,
              !FileManager.default.fileExists(atPath: root + "/wire.jsonl"),
              !FileManager.default.fileExists(atPath: root + "/Library/Application Support/TapKite/acp-workspace") else {
            print("FAIL: local availability check for \(agent)")
            exit(2)
        }
        print("PASS: local-only \(practice ? "practice" : "settings") availability \(agent) expected \(expecting) on main thread")
    }
    let bin = root + "/.local/bin/"
    let modules = root + "/.npm/_npx/offline/node_modules"
    for a in [RewriteAgent.codex, .claude] {
        let key = a == .codex ? "CODEX_PATH" : "CLAUDE_CODE_EXECUTABLE"
        guard env[key] == bin + a.rawValue else { exit(2) }
        for profile in [ACPProfile.rewrite, .agent, .unattended] {
            let launch = try! ACPEnvironment.prepare(agent: a, profile: profile, allowInstall: false, inspectCLI: true) { exit(2) }.get()
            precondition(launch.environment[key] == bin + a.rawValue)
            precondition(launch.cli == ACPRuntimeInfo(path: bin + a.rawValue, version: "0.177.3", bundled: false))
        }
        var clean = env
        let fallback = ACPEnvironment.adapterCLI(agent: a, paths: [], root: modules, inspect: false, environment: &clean)
        precondition(fallback.bundled && fallback.path.hasPrefix(modules + "/") && clean[key] == nil)
    }
    let alternate = bin + "second codex"
    func fakeVersion(_ v: String) {
        try! "#!/bin/sh\necho codex-cli \(v)\n".write(toFile: alternate, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: alternate)
    }
    let commands = [alternate, bin + "codex"]
    fakeVersion("0.99.0")
    precondition(ACPEnvironment.selectCLI(commands, inspect: true, environment: env).path == bin + "codex")
    fakeVersion("0.180.0")
    precondition(ACPEnvironment.selectCLI(commands, inspect: true, environment: env).path == alternate)
    fakeVersion("unknown")
    var explicit = env
    let unknown = ACPEnvironment.adapterCLI(agent: .codex, paths: [alternate], root: modules, inspect: true, environment: &explicit)
    precondition(!unknown.bundled && unknown.version == nil && explicit["CODEX_PATH"] == alternate)
    print("PASS: native CLI profiles, adapter fallback, version order and updates, unknown versions")
    let dirs = ["codex":"codex-acp", "claude":"claude-agent-acp"]
    for a in [RewriteAgent.codex,.claude] {
        let script = root + "/.npm/_npx/offline/node_modules/@agentclientprotocol/" + dirs[a.rawValue]! + "/adapter.cjs"
        guard let pkg = a.package,
              let node = ACPEnvironment.findNode(minMajor:pkg.minNodeMajor),
              ACPEnvironment.findAdapter(pkg,node:node)?.script == script else {
            print("SKIP: fixture mismatch, refusing to launch \(a)")
            exit(2)
        }
        // Temporarily hide only the local fixture. Never permit npm installs.
        let fm = FileManager.default
        try! fm.moveItem(atPath:script,toPath:script + ".disabled")
        if ACPEnvironment.findAdapter(pkg,node:node) == nil {
            validateAvailability(a, expecting:false)
            let spec = ACPEnvironment.prepare(agent:a,profile:.rewrite,allowInstall:false) {
                print("FAIL: unexpected install")
                exit(2)
            }
            if case .failure(.startFailed) = spec { print("PASS: missing \(a) adapter did not start install") }
            else { print("FAIL: missing \(a) adapter"); exit(2) }
        } else {
            print("SKIP: machine has a global \(a) adapter, will not launch it")
        }
        try! fm.moveItem(atPath:script + ".disabled",toPath:script)
        validateAvailability(a, expecting:true)
    }
    guard RewriteAgent.pi.executablePath == root + "/.local/bin/pi",
          ACPEnvironment.piBridgeScript() == env["TAPKITE_PI_BRIDGE"] else {
        print("SKIP: Pi path is not the offline fixture")
        exit(2)
    }
    validateAvailability(.pi, expecting:true)
    let prefs = UserDefaults.standard
    let original = prefs.volatileDomain(forName:UserDefaults.argumentDomain)
    prefs.setVolatileDomain(["agentCommand.pi": bin + "phi"], forName:UserDefaults.argumentDomain)
    let phi = try! ACPEnvironment.prepare(agent: .pi, profile: .agent, allowInstall: false, inspectCLI: true) { exit(2) }.get()
    precondition(phi.cli.path == bin + "phi" && phi.environment["PI_BIN"] == phi.cli.path)
    print("PASS: custom Phi path survives the Pi bridge")
    for agent in [RewriteAgent.agy, .kimi, .dsh] {
        let key = "agentCommand.\(agent.rawValue)"
        prefs.setVolatileDomain([key:root+"/.local/bin/nonexistent"], forName:UserDefaults.argumentDomain)
        validateAvailability(agent, expecting:false, practice:false)
        prefs.setVolatileDomain([key:root+"/.local/bin/pi"], forName:UserDefaults.argumentDomain)
        validateAvailability(agent, expecting:true, practice:false)
        validateAvailability(agent, expecting:false)
    }
    var pinned = original
    pinned["agentCommand.pi"] = bin + "pi"
    prefs.setVolatileDomain(pinned, forName:UserDefaults.argumentDomain)
    let selected = try! ACPEnvironment.prepare(agent: .pi, profile: .rewrite, allowInstall: false, inspectCLI: true) { exit(2) }.get()
    precondition(selected.environment["PI_BIN"] == bin + "pi" && selected.cli.version == "0.19.3")
    try! ACPEnvironment.validateNodeRefresh(root: root)
    ACPEnvironment.validateManualPreparation(root: root)
}

// Substitute only the cached Node path, in this short-lived test executable.
// The sandbox also prohibits npm/npx except our own stand-in.
extension ACPRewriter {
    static func makeDeletionTestClient() -> ACPRewriter { ACPRewriter() }
}

private extension ACPEnvironment {
    static func validateManualPreparation(root: String) {
        let fm = FileManager.default
        let bin = root + "/.local/bin"
        let marker = root + "/prepare-started"
        let queries = root + "/cache-queries"
        let mode = root + "/prepare-mode"
        let script = root + "/.npm/_npx/offline/node_modules/@agentclientprotocol/codex-acp/adapter.cjs"
        let original = nodeCache
        defer { nodeCache = original }
        let min = RewriteAgent.codex.package!.minNodeMajor
        guard let node = findNode(minMajor:min), fm.isExecutableFile(atPath:bin+"/npx") else {
            fatalError("No isolated Node installation fixture")
        }
        nodeCache[node.path]?.info = NodeInfo(path:bin+"/node",version:node.version,major:node.major)
        precondition(findNode(minMajor:min)?.path == bin+"/node")
        try! fm.moveItem(atPath:script,toPath:script + ".disabled")
        defer { try? fm.removeItem(atPath:script + ".disabled") }
        func waitFor(_ label:String, seconds:Double = 2, _ done: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !done() && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
            precondition(done(), "timeout " + label)
        }
        func mark(_ test:String) {
            try? fm.removeItem(atPath:marker)
            try! test.write(toFile:mode,atomically:true,encoding:.utf8)
        }
        let unexpected: (Result<Void, Error>) -> Void = { _ in fatalError("completion delivered after cancellation") }
        precondition(ACPRewriter.allowsAutomaticInstall)
        ACPRewriter.allowsAutomaticInstall = false
        defer { ACPRewriter.allowsAutomaticInstall = true }
        var failure = ""
        mark("disabled")
        ACPRewriter.shared.prewarm(agent:.codex) { result in
            if case .failure(let error) = result { failure = error.localizedDescription }
        }
        waitFor("disabled prewarm") { !failure.isEmpty }
        precondition(failure.contains("请在 AI 助手设置中准备本机服务") &&
                     !fm.fileExists(atPath:marker) && !fm.fileExists(atPath:queries))
        print("PASS: ordinary first-run prewarm cannot download a missing package")

        let gate = DispatchSemaphore(value:0)
        setupQueue.async { _ = gate.wait(timeout:.now()+1) }
        let queued = ACPRewriter.prepareLocalService(.codex,completion:unexpected)
        queued()
        gate.signal()
        setupQueue.sync {}
        precondition(!fm.fileExists(atPath:marker))
        print("PASS: cancelled while queued, no command launched")

        mark("probe-cancel")
        let probe = root + "/probe-started"
        let stopQuery = ACPRewriter.prepareLocalService(.codex, completion:unexpected)
        waitFor("cache probe started") { fm.fileExists(atPath:probe) }
        let queryPID = Int32(try! String(contentsOfFile:probe))!
        precondition(queryPID > 1 && kill(queryPID,0) == 0)
        stopQuery()
        waitFor("probe exit") { kill(queryPID,0) == -1 && errno == ESRCH }
        setupQueue.sync {}
        precondition(!fm.fileExists(atPath:marker))
        print("PASS: cancellation terminated the cache probe and prevented download")

        // 被动版本探测没有显式准备对象。超时必须回收本次测试启动的进程，不再等管道 EOF。
        try! fm.removeItem(atPath: probe)
        let start = ProcessInfo.processInfo.systemUptime
        let timeout = run(root + "/.local/bin/npm", ["config", "get", "cache"], env: nil, timeout: 0.65)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition(timeout.timedOut && elapsed < 3.2 && fm.fileExists(atPath: probe))
        let timedPID = Int32(try! String(contentsOfFile: probe))!
        waitFor("passive lookup stopped") { kill(timedPID, 0) == -1 && errno == ESRCH }
        precondition(!fm.fileExists(atPath:marker))
        print("PASS: unresponsive local command stopped without blocking later checks")

        mark("probe-failure")
        var probeFailed = false
        ACPRewriter.prepareLocalService(.codex) { result in
            if case .failure = result { probeFailed = true }
        }
        waitFor("probe error") { probeFailed }
        precondition(!fm.fileExists(atPath:marker))
        print("PASS: failed cache query did not trigger a download")

        mark("cancel")
        let stop = ACPRewriter.prepareLocalService(.codex,completion:unexpected)
        waitFor("installer started") { fm.fileExists(atPath:marker) }
        let pid = Int32(try! String(contentsOfFile:marker))!
        precondition(pid > 1 && kill(pid,0) == 0)
        stop()
        stop()
        waitFor("installer exit") { kill(pid,0) == -1 && errno == ESRCH }
        setupQueue.sync {}
        precondition(!fm.fileExists(atPath:script))
        print("PASS: cancelled a running installer ignoring SIGTERM, PID gone")

        mark("failure")
        var failed = false
        ACPRewriter.prepareLocalService(.codex) { result in
            precondition(Thread.isMainThread)
            if case .failure = result { failed = true }
        }
        waitFor("installer failure") { failed }
        precondition(fm.fileExists(atPath:marker) && !fm.fileExists(atPath:script))
        print("PASS: installer error returned on main thread without launching agent")

        mark("success")
        var ready = false
        ACPRewriter.prepareLocalService(.codex) { result in
            precondition(Thread.isMainThread)
            if case .success = result { ready = true }
        }
        waitFor("explicit preparation") { ready }
        precondition(fm.fileExists(atPath:marker) && fm.fileExists(atPath:script))
        let late = ACPRewriter.prepareLocalService(.codex, completion:unexpected)
        setupQueue.sync {}
        late()
        RunLoop.main.run(until:Date().addingTimeInterval(0.05))
        precondition(!fm.fileExists(atPath:root+"/wire.jsonl") &&
                     !fm.fileExists(atPath:root+"/Library/Application Support/TapKite/acp-workspace"))
        print("PASS: npm and npx same environment and cwd, no sessions, late callback suppressed")

        // A non-default cache supplied by npm config must not trigger another download.
        let normal = root + "/.npm"
        let custom = root + "/nonstandard-cache"
        try! fm.moveItem(atPath:normal,toPath:custom)
        defer { try! fm.moveItem(atPath:custom,toPath:normal) }
        try! fm.removeItem(atPath:queries)
        extraCacheDir = nil
        mark("do-not-install")
        func verifyCached(_ expected: Bool) {
            var found: Bool?
            ACPRewriter.checkLocalService(.codex) { result in found = (try? result.get()) != nil }
            waitFor("read-only cache lookup") { found != nil }
            precondition(found == expected && !fm.fileExists(atPath:queries))
        }
        verifyCached(false)
        ready = false
        ACPRewriter.prepareLocalService(.codex) { result in
            if case .success = result { ready = true }
        }
        waitFor("nonstandard cache lookup") { ready }
        precondition(fm.fileExists(atPath:queries) && !fm.fileExists(atPath:marker))
        try! fm.removeItem(atPath:queries)
        verifyCached(true)
        extraCacheDir = nil
        verifyCached(false)
        print("PASS: custom npm cache checked only on explicit request, no download, session-only cache path")
    }
}

// Two new processes see the same pre-existing npmrc. The sandbox blocks child commands.
func verifyColdCache(_ phase: String) throws {
    let env = ProcessInfo.processInfo.environment
    guard let root = env["TAPKITE_PRACTICE_SANDBOX"], root.contains("/build/native14/practice/isolated-"),
          root.hasSuffix("/cold"), env["HOME"] == root, root == ACPEnvironment.home else { exit(2) }
    let fm = FileManager.default
    let cache = root + "/private npm cache"
    let rc = root + "/.npmrc"
    let setting = "cache = \(cache)\n"
    let node = ACPEnvironment.NodeInfo(path: root + "/.local/bin/node", version: "v22.0.0", major: 22)
    for agent in [RewriteAgent.codex, .claude] {
        let pkg = agent.package!
        let expected = cache + "/_npx/offline/node_modules/" + pkg.name + "/adapter.cjs"
        precondition(ACPEnvironment.findAdapter(pkg, node: node)?.script == expected)
    }
    print("PASS: \(phase) process found Codex + Claude in a pre-existing private npmrc cache without npm or npx")
    guard phase == "restart" else { return }

    func unavailable(_ environment: [String:String] = [:]) {
        precondition(ACPEnvironment.findAdapter(RewriteAgent.codex.package!, node: node, environment: environment) == nil)
    }
    unavailable(["npm_config_userconfig":root + "/other"])
    unavailable(["NPM_CONFIG_CACHE":root + "/override"])
    for value in ["cache=relative", "cache=~/private npm cache", "cache=${HOME}/private npm cache",
                  setting + setting, setting + "cache = other", setting + "cache[]=other", setting + "CACHE=other",
                  "cache=\(cache);comment", "cache=\(root)/../cold/private npm cache",
                  "cache=\(root)/private npm cache\0/other", setting + String(repeating:"a", count:65536)] {
        try value.write(toFile:rc,atomically:true,encoding:.utf8)
        unavailable()
    }
    try setting.write(toFile:rc,atomically:true,encoding:.utf8)
    precondition(chmod(rc,0o622) == 0)
    unavailable()
    precondition(chmod(rc,0o600) == 0 && chmod(cache,0o755) == 0)
    unavailable()
    precondition(chmod(cache,0o700) == 0)
    let pkg = RewriteAgent.codex.package!
    let package = cache + "/_npx/offline/node_modules/" + pkg.name
    precondition(chmod(package,0o777) == 0)
    unavailable()
    precondition(chmod(package,0o755) == 0)
    for path in [rc, cache, package, package + "/adapter.cjs", package + "/package.json"] {
        try fm.moveItem(atPath:path,toPath:path + ".saved")
        try fm.createSymbolicLink(atPath:path,withDestinationPath:path + ".saved")
        unavailable()
        try fm.removeItem(atPath:path)
        try fm.moveItem(atPath:path + ".saved",toPath:path)
    }
    precondition(ACPEnvironment.findAdapter(pkg, node: node) != nil)
    let manifest = package + "/package.json"
    try #"{"version":"2.6.0","bin":"../codex-acp/adapter.cjs"}"#.write(toFile:manifest,atomically:true,encoding:.utf8)
    unavailable()
    print("PASS: overrides, ambiguous npmrc, permissions and symlinks all defer to explicit preparation")
}

private extension ACPEnvironment {
    static func validateNodeRefresh(root: String) throws {
        let fm = FileManager.default
        let path = root + "/test-node"
        let marker = root + "/node-probes"
        func install(_ name: String, _ version: Int, atomic: Bool = true) throws {
            let body = """
            #!/bin/sh
            [ "$1" = --version ] || exit 1
            printf . >> "$HOME/node-probes"
            [ ! -e "$HOME/probe-error" ] || exit 2
            echo v\(version).0.0
            """
            try body.write(toFile:name,atomically:atomic,encoding:.utf8)
            precondition(chmod(name,0o700) == 0)
        }
        func major() -> Int? { probeNode(path,preparation:nil)?.major }
        try install(path,18)
        precondition(major() == 18 && major() == 18 && fm.contents(atPath:marker)?.count == 1)
        try install(path,22)
        precondition(major() == 22)
        try install(path,23,atomic:false)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow:-60)],ofItemAtPath:path)
        precondition(major() == 23)
        try fm.removeItem(atPath:path)
        for version in [20,24] {
            let binary = path + "-\(version)"
            try install(binary,version)
            try fm.createSymbolicLink(atPath:path,withDestinationPath:binary)
            precondition(major() == version)
            try fm.removeItem(atPath:path)
        }
        try install(path,26)
        try Data().write(to:URL(fileURLWithPath:root + "/probe-error"))
        precondition(major() == nil)
        try fm.removeItem(atPath:root + "/probe-error")
        precondition(major() == 26 && fm.contents(atPath:marker)?.count == 7)
        print("PASS: Node cache reuses unchanged files, refreshes replacements and symlink targets, retries transient failures")
    }
}
