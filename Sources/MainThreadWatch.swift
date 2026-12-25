// MainThreadWatch.swift — 诊断：主线程卡住多久、卡在哪
// 指针长按的主动事件 tap 跑在主线程上：主线程卡住时，系统里所有鼠标按键事件都在排队等本工具
// （访达里点了没反应，下一次点击时上一次的反应才出来）。后台线程每 100ms 敲一下主线程，超过 300ms 没回应就抓一次
// 主线程的调用栈；回应后把卡了多久和调用栈写进诊断日志。本工具自己的帧记成「TapKite+0x偏移」，用
//   atos -o ~/Applications/TapKite.app/Contents/MacOS/TapKite -l 0x100000000 <0x100000000+偏移>
// 还原成函数名。
import Foundation
import Darwin

final class MainThreadWatch {
    static let shared = MainThreadWatch()

    /// 卡多久才记（毫秒）
    static let logThresholdMs: Double = 250
    /// 卡到多久时抓调用栈（秒）
    static let sampleAfter: TimeInterval = 0.3

    private let q = DispatchQueue(label: "tapkite.mainwatch", qos: .userInitiated)
    private var mainThread: thread_t = 0
    private var stackTop: UInt = 0, stackBottom: UInt = 0   // 主线程栈的范围：顺着帧指针读时不越界
    private var started = false
    private var seq = 0                 // 只在 q 上读写
    private var sample: [UInt] = []     // 只在 q 上读写：这一次卡顿抓到的调用栈
    private let frames = UnsafeMutablePointer<UInt>.allocate(capacity: 64)   // 抓栈时主线程停着，期间不能分配内存

    private let lock = NSLock()
    private var lastStall: (end: TimeInterval, ms: Double) = (0, 0)

    /// 在主线程上调用
    func start() {
        guard !started else { return }
        started = true
        mainThread = mach_thread_self()
        let me = pthread_self()
        stackTop = UInt(bitPattern: pthread_get_stackaddr_np(me))
        stackBottom = stackTop - UInt(pthread_get_stacksize_np(me))
        q.async { self.ping() }
    }

    /// 最近 within 秒内主线程最长卡了多久（毫秒；正在卡的不算）
    func recentStallMs(within: TimeInterval) -> Double {
        lock.lock(); defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - lastStall.end <= within ? lastStall.ms : 0
    }

    private func ping() {
        seq += 1
        let id = seq
        sample = []
        let t0 = DispatchTime.now().uptimeNanoseconds
        DispatchQueue.main.async {
            let t1 = DispatchTime.now().uptimeNanoseconds
            self.q.async { self.answered(id, ms: Double(t1 - t0) / 1e6) }
        }
        q.asyncAfter(deadline: .now() + Self.sampleAfter) { [weak self] in
            guard let self, self.seq == id, self.sample.isEmpty else { return }
            self.sample = self.captureMainStack()
        }
    }

    private func answered(_ id: Int, ms: Double) {
        guard id == seq else { return }
        if ms >= Self.logThresholdMs {
            lock.lock(); lastStall = (ProcessInfo.processInfo.systemUptime, ms); lock.unlock()
            let stack = sample.isEmpty ? "（没抓到调用栈）" : "\n" + Self.symbolicate(sample)
            Log.diag("主线程卡了 \(Int(ms))ms（这期间系统里所有鼠标按键事件都在等本工具的事件 tap）\(stack)")
        }
        q.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.ping() }
    }

    /// 暂停主线程一下，顺着帧指针读出返回地址。主线程停着时只碰预先分配好的缓冲区（它可能正拿着 malloc 的锁）
    private func captureMainStack() -> [UInt] {
        guard mainThread != 0, stackTop > stackBottom else { return [] }
        let top = stackTop, bottom = stackBottom
        let mask: UInt = (1 << 47) - 1   // 去掉指针签名位
        var n = 0
        guard thread_suspend(mainThread) == KERN_SUCCESS else { return [] }
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(mainThread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count) }
        }
        if kr == KERN_SUCCESS {
            frames[0] = UInt(state.__pc) & mask; n = 1
            frames[1] = UInt(state.__lr) & mask; n = 2
            var fp = UInt(state.__fp)
            while n < 64, fp >= bottom, fp + 16 <= top, fp & 7 == 0 {
                let p = UnsafePointer<UInt>(bitPattern: fp)!
                let next = p[0], ret = p[1] & mask
                if ret == 0 { break }
                frames[n] = ret; n += 1
                if next <= fp { break }
                fp = next
            }
        }
        thread_resume(mainThread)
        return Array(UnsafeBufferPointer(start: frames, count: n))
    }

    private static func symbolicate(_ pcs: [UInt]) -> String {
        var lines: [String] = []
        var last = ""
        for pc in pcs {
            var info = Dl_info()
            var s: String
            if dladdr(UnsafeRawPointer(bitPattern: pc), &info) != 0, let f = info.dli_fname {
                let image = (String(cString: f) as NSString).lastPathComponent
                let base = UInt(bitPattern: info.dli_fbase)
                if image == "TapKite" {
                    s = "TapKite+0x" + String(pc - base, radix: 16) + (info.dli_sname.map { "  " + String(cString: $0) } ?? "")
                } else if let sym = info.dli_sname {
                    s = "\(image)  \(String(cString: sym))"
                } else {
                    s = "\(image)+0x" + String(pc - base, radix: 16)
                }
            } else {
                s = "0x" + String(pc, radix: 16)
            }
            if s == last { continue }
            last = s
            lines.append("    " + s)
        }
        return lines.joined(separator: "\n")
    }
}
