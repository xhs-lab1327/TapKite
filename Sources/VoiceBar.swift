// VoiceBar.swift — 输入法的语音条：按语音键之后新出现的、属于第三方应用的窗口
import Cocoa

enum VoiceBar {
    /// 屏幕上其它应用的窗口：窗口号 → 所属应用名
    static func onScreenWindowIDs() -> [CGWindowID: (name: String, pid: pid_t)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        let me = getpid()
        var out: [CGWindowID: (name: String, pid: pid_t)] = [:]
        for d in list {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me else { continue }
            out[id] = (d[kCGWindowOwnerName as String] as? String ?? "?", pid)
        }
        return out
    }

    /// 诊断：语音条所属进程装了哪些事件 tap（主动 tap 会吞掉点击 / 抬起）
    static func eventTapSummary(_ pids: Set<pid_t>) -> String {
        guard !pids.isEmpty else { return "" }
        var n: UInt32 = 0
        CGGetEventTapList(0, nil, &n)
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        CGGetEventTapList(n, &taps, &n)
        let mine = taps.prefix(Int(n)).filter { pids.contains($0.tappingProcess) && $0.enabled }
        guard !mine.isEmpty else { return "；语音条进程没有事件 tap" }
        let desc = mine.map { t -> String in
            let mouse = t.eventsOfInterest & 0x1E != 0   // 左右键按下 / 抬起
            return "\(t.options == .defaultTap ? "主动" : "监听")\(mouse ? "·含鼠标" : "")"
        }
        return "；语音条进程的事件 tap：\(desc.joined(separator: "、"))"
    }

    /// 语音条 = 新出现的、属于第三方应用的窗口（排除 WindowServer、控制中心的麦克风指示等系统窗口）
    static func voiceBarPIDs(_ fresh: [(name: String, pid: pid_t)]) -> Set<pid_t> {
        Set(fresh.filter { w in
            NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier.map { !$0.hasPrefix("com.apple.") } ?? false
        }.map(\.pid))
    }

    static func voiceBarVisible(pids: Set<pid_t>, before: Set<CGWindowID>) -> Bool {
        onScreenWindowIDs().contains { !before.contains($0.key) && pids.contains($0.value.pid) }
    }
}
