// TaskProbe.swift — 条件任务的探针：跑一次脚本、读它那一行 JSON；以及监视器要实现的协议
//
// 条件任务分三段：探针（本机脚本，按间隔跑，不花模型用量）→ 筛一道（可选，快速判断模型按一句标准判断值不值得处理）→
// 处理（开无人值守的 Agent 会话预处理，结果回到右上角等用户决定）。
// 这里只有「跑一次探针、解析输出」和协议；按间隔跑的监视循环、筛选那一步的模型调用、探针坏了告诉用户，在 TaskWatcher.swift。
//
// 探针的约定（创建任务时写给 Agent 的也是这几条）：
// - 脚本放在任务目录里（TaskProbe.script 是相对路径），工作目录就是任务目录；
// - 标准输出最后一行写 {"hit": true/false, "items": [...], "note": "..."}：hit 必填，items、note 可选；前面打别的调试行没关系；
// - 退出码非 0 算出错（连续出错次数记在 TaskState.probeErrors）；
// - 上次看到哪条（游标）脚本自己记，放在环境变量 TAPKITE_TASK_STATE 指的目录（任务目录下的 state/，不进 git）。
import Foundation

/// 探针跑一次的结果
enum TaskProbeOutcome: Equatable {
    /// 命中：新出现的东西（每项一行字：字符串原样，对象写成紧凑 JSON）
    case hit(items: [String], note: String?)
    case miss(note: String?)
    /// 出错：退出码非 0、输出不是约定的 JSON、超时、跑不起来
    case failed(String)

    var isError: Bool { if case .failed = self { return true } else { return false } }
}

enum TaskProbeOutput {
    /// 解析探针的输出。退出码非 0 直接算出错；否则取标准输出最后一个非空行当 JSON
    static func parse(stdout: String, exitCode: Int32, stderr: String = "") -> TaskProbeOutcome {
        guard exitCode == 0 else {
            let last = stderr.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            return .failed("退出码 \(exitCode)" + (last.isEmpty ? "" : "：" + clip(last)))
        }
        guard let line = stdout.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) else {
            return .failed("没有输出（约定最后一行写 {\"hit\": …}）")
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return .failed("最后一行不是 JSON 对象：" + clip(line))
        }
        guard let hitValue = obj["hit"] as? NSNumber, CFGetTypeID(hitValue) == CFBooleanGetTypeID() else {
            return .failed("缺少 hit（要写 true 或 false）：" + clip(line))
        }
        var items: [String] = []
        switch obj["items"] {
        case nil, is NSNull:
            break
        case let list as [Any]:
            items = list.map(render)
        default:
            return .failed("items 要是数组：" + clip(line))
        }
        let note: String? = {
            switch obj["note"] {
            case nil, is NSNull: return nil
            case let s as String: return s.isEmpty ? nil : s
            case let v?: return render(v)
            }
        }()
        return hitValue.boolValue ? .hit(items: items, note: note) : .miss(note: note)
    }

    /// 一项写成一行字：字符串原样，别的写成紧凑 JSON（键排好序，同一项每次写出来一样）
    static func render(_ v: Any) -> String {
        if let s = v as? String { return s }
        if v is NSNull { return "null" }
        if JSONSerialization.isValidJSONObject(v),
           let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: d, encoding: .utf8) { return s }
        // 数字、布尔这类顶层不能直接序列化：包一层再剥掉
        if let d = try? JSONSerialization.data(withJSONObject: [v], options: [.withoutEscapingSlashes]),
           let s = String(data: d, encoding: .utf8), s.count >= 2 { return String(s.dropFirst().dropLast()) }
        return "\(v)"
    }

    private static func clip(_ s: String, _ n: Int = 200) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
}

/// 跑一次探针（监视循环用；测试里换成假的）
protocol TaskProbeRunning: AnyObject {
    /// 在任务目录里跑一次这条任务的探针；completion 在主线程
    func run(_ task: TapKiteTask, store: TaskStore, completion: @escaping (TaskProbeOutcome) -> Void)
}

/// 用本机 shell 跑探针：脚本有执行权限就直接跑（看 #! 那一行），没有就交给 /bin/sh。超时结束它，算出错
final class ShellProbeRunner: TaskProbeRunning {
    var timeout: TimeInterval = 60
    private let q = DispatchQueue(label: "tapkite.tasks.probe", qos: .utility, attributes: .concurrent)

    func run(_ task: TapKiteTask, store: TaskStore, completion: @escaping (TaskProbeOutcome) -> Void) {
        guard let script = store.scriptURL(task) else {
            completion(.failed("不是条件任务，或者探针路径不在任务目录里"))
            return
        }
        let dir = store.taskDir(task.id), state = store.probeStateDir(task.id), id = task.id, timeout = self.timeout
        q.async {
            let r = Self.runSync(script: script, dir: dir, state: state, taskID: id, timeout: timeout)
            DispatchQueue.main.async { completion(r) }
        }
    }

    /// 试跑冻结此处生成的环境，正式探针仍使用当次启动时的进程环境。
    static func environment(directory: URL, taskID: UUID, state: URL? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // 从菜单栏启动的应用 PATH 很短：补上 Homebrew 的位置，探针里常用的 curl、jq、gh 才找得到
        env["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        env["TAPKITE_TASK_ID"] = taskID.uuidString
        env["TAPKITE_TASK_DIR"] = directory.path
        env["TAPKITE_TASK_STATE"] = (state ?? directory.appendingPathComponent("state", isDirectory: true)).path
        return env
    }

    static func runSync(script: URL, dir: URL, state: URL, taskID: UUID, timeout: TimeInterval) -> TaskProbeOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: script.path) else { return .failed("探针脚本不在了：\(script.lastPathComponent)") }
        let p = Process()
        if fm.isExecutableFile(atPath: script.path) {
            p.executableURL = script
        } else {
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = [script.path]
        }
        p.currentDirectoryURL = dir
        p.environment = environment(directory: dir, taskID: taskID, state: state)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return .failed("跑不起来：\(error.localizedDescription)") }
        // 两个管道同时读：只读一个、另一个写满了脚本会卡住
        var errData = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global(qos: .utility).async { errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        var timedOut = false
        let killer = DispatchWorkItem {
            guard p.isRunning else { return }
            timedOut = true
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        g.wait()
        if timedOut { return .failed("超过 \(Int(timeout)) 秒没跑完") }
        return TaskProbeOutput.parse(stdout: String(decoding: outData, as: UTF8.self), exitCode: p.terminationStatus,
                                 stderr: String(decoding: errData, as: UTF8.self))
    }
}

/// 仅供用户在确认卡上点了建 / 改之后的那一次试跑。普通任务仍使用 ShellProbeRunner.runSync。
/// 取消操作只设标记，创建、终止与回收进程在同一条工作队列里完成，避免定时器持有过期的 PID。
final class TaskTrialProcess {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func cancel() { lock.withLock { stopped = true } }

    /// 创建独立进程组，关闭无关文件描述符。只读取有限大小的标准输出，不向对话回显标准错误。
    func run(script: URL, executable: Bool, directory: URL, environment: [String: String], timeout: TimeInterval, deadline: DispatchTime) -> TaskProbeOutcome {
        let failure = TaskProbeOutcome.failed("无法启动本机检查，请检查解释器和执行权限")
        let output = Pipe()
        defer { output.fileHandleForReading.closeFile() }
        let fd = output.fileHandleForReading.fileDescriptor
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return failure }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return failure }
        defer { posix_spawn_file_actions_destroy(&actions) }

        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, directory.path) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, STDOUT_FILENO) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return failure }
        let command = executable ? [script.path] : ["/bin/sh", script.path]
        var args = command.map { strdup($0) }
        var env = environment.map { strdup($0.key + "=" + $0.value) }
        defer { for p in args { free(p) }; for p in env { free(p) } }
        guard !args.contains(nil), !env.contains(nil) else { return failure }
        args.append(nil)
        env.append(nil)
        var pid: pid_t = 0
        guard lock.withLock({
            !stopped && DispatchTime.now() < deadline &&
            posix_spawn(&pid, command[0], &actions, &attributes, &args, &env) == 0
        }), pid > 1 else { return failure }
        output.fileHandleForWriting.closeFile()

        // POSIX_SPAWN_SETPGROUP + 0 在执行脚本之前将子进程设为新组的组长。
        // WNOWAIT 保持组长的 PID 不被复用，清理完同组后代才 waitpid。绝不向父进程组发送信号。
        func ownsChild() -> Bool {
            var status = siginfo_t()
            while waitid(P_PID, id_t(pid), &status, WEXITED | WNOWAIT | WNOHANG) != 0 {
                if errno != EINTR { return false }
            }
            return true
        }
        defer {
            if ownsChild() {
                if pid > 1 && pid != getpgrp() && pid != getpid() { killpg(pid, SIGKILL) }
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR { }
            }
        }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            if cancelled { return .failed("试跑已取消") }
            if DispatchTime.now() >= deadline { return .failed("超过 \(Int(timeout.rounded(.up))) 秒没跑完") }
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT | WNOHANG) != 0 {
                if errno == EINTR { continue }
                return failure
            }
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                guard data.count + n <= 256 * 1024 else { return .failed("试跑输出过长，请缩短检查结果") }
                data.append(contentsOf: buffer.prefix(n))
                continue
            }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno != EAGAIN { return failure }
            if info.si_pid == pid {
                guard info.si_code == CLD_EXITED else { return .failed("检查脚本意外停止") }
                let outcome = TaskProbeOutput.parse(stdout: String(decoding: data, as: UTF8.self), exitCode: info.si_status)
                if case .failed(let reason) = outcome {
                    // 解析失败的诊断可能拼了脚本输出。只保留本地解析器写的分类。
                    return .failed(String(reason.prefix { $0 != "：" }))
                }
                return outcome
            }
            usleep(10_000)
        }
    }
}

/// 条件命中、过了筛选，交给调度器去跑的那一下。
/// Codable：那一次没跑成时条目记进运行状态（TaskRecovery.hit），重启后重试照样带上
struct TaskConditionHit: Codable, Equatable {
    /// 探针给的新东西（筛过的）
    var items: [String]
    var note: String?
    /// 任务带了筛选标准、但这一次没筛成（快速判断出错）的原因：没筛就交下来了，无人值守那一轮要先按标准自己判断一遍。nil = 筛过了或不用筛
    var unfiltered: String?

    init(items: [String] = [], note: String? = nil, unfiltered: String? = nil) {
        self.items = items
        self.note = note
        self.unfiltered = unfiltered
    }

    /// 两次命中并成一次（还没跑的那次又命中了）：条目按先后合起来、去掉重复，说明用新的。
    /// 不能只留新的：探针每次只报上次以来的新东西，前一次报的换掉就再也不会报了
    func merged(with later: TaskConditionHit) -> TaskConditionHit {
        var items = self.items
        for i in later.items where !items.contains(i) { items.append(i) }
        return TaskConditionHit(items: items, note: later.note ?? note, unfiltered: later.unfiltered ?? unfiltered)
    }
}

/// 条件任务的监视器（实现见 TaskWatcher.swift）。
/// 调度器在条件任务启用、新建、改了探针时调 watch，停用、删掉、改成按时间触发时调 unwatch（都在主线程）。
/// 实现的人负责：按 TaskProbe.interval 跑探针（TaskProbeRunning）→ store.recordProbe 记结果 → 命中了按 filter 筛一道 → 值得处理就调 fire。
/// 同一条任务再调 watch = 按新的定义重新开始
protocol TaskConditionWatcher: AnyObject {
    func watch(_ task: TapKiteTask, fire: @escaping (TaskConditionHit) -> Void)
    func unwatch(_ id: UUID)
}
