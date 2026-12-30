// ACPProcessExit.swift — 适配器进程退出的情况，和它留下来还在跑某个会话的子进程
import Foundation

/// Agent 适配器进程退出的情况。会话据此写失效原因；接着问时据此接回原来的会话
struct ACPProcessExit {
    let code: Int32
    let signaled: Bool
    /// 适配器的进程组（TapKite 起的进程自成一组）：它给各个会话开的子进程（Claude Code 的 claude）也在这一组。
    /// 适配器被强制结束时这些子进程来不及跟着退出：空闲的读到输入断了马上走，忙着的会把手上那一轮做完才走
    let pgid: pid_t
    /// TapKite 自己换的：启动时用的命令行被升级换掉了（ACPAgentConnection.recycleIfReplaced）。会话照样能接回，但不算出错
    var replaced = false

    var why: String {
        if replaced { return "由 TapKite 换了新的（命令行升级了）" }
        guard signaled else { return "退出码 \(code)" }
        // 信号 9 拦不住也来不及收尾：多半是系统或安全软件强制结束的（遇到过 Defender 的行为检测把整条进程链杀掉），或者手动 kill -9
        return code == SIGKILL ? "被强制结束（信号 9，多半是系统或安全软件）" : "被信号 \(code) 终止"
    }

    /// 还在跑这个会话的子进程（命令行里 --session-id / --resume 带的是这个会话的 id）
    func survivors(of sessionId: String) -> [pid_t] {
        guard pgid > 0 else { return [] }
        var buf = [pid_t](repeating: 0, count: 512)
        let r = buf.withUnsafeMutableBytes { proc_listpgrppids(pgid, $0.baseAddress, Int32($0.count)) }
        guard r > 0 else { return [] }
        // 返回值实测是个数；按字节数算的老系统多读到的是 0，一起滤掉
        return buf.prefix(min(Int(r), buf.count)).filter { pid in
            pid > 0 && pid != getpid()
                && ACPProcessExit.arguments(of: pid)?.contains { $0 == sessionId || $0.hasSuffix("=" + sessionId) } == true
        }
    }

    /// 进程的命令行参数（第一项是程序本身，同 argv）；读不到为 nil
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: Int(argmax))
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        size = buf.count
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        // 排法：argc、可执行文件路径、补齐用的若干 \0，然后是 argc 个 \0 结尾的参数（再往后是环境变量）
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }
}
