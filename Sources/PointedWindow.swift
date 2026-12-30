// PointedWindow.swift — 手指下是哪个窗口
import Cocoa

enum PointedWindow {
    /// 某点下最上层的普通应用窗口（CG 坐标；不含本应用和桌面）
    static func appWindow(at p: CGPoint) -> (frame: CGRect, pid: pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = getpid()
        let wins: [(frame: CGRect, pid: pid_t)] = list.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0, let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { return nil }
            return (CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0), pid)
        }
        let screen = ScreenGeometry.screen(containing: p).map { ScreenGeometry.toCG($0.frame) }
        for w in wins where w.frame.contains(p) {
            // 全屏窗口的标题栏（系统另开的那条窗口）：算作底下的全屏窗口
            if let s = screen, let full = wins.first(where: {
                $0.pid == w.pid && $0.frame != w.frame && HeaderWindowInfo.isFullScreenWindow($0.frame, on: s)
                    && HeaderWindowInfo.isFullScreenTitleBar(w.frame, of: $0.frame, on: s)
            }) { return full }
            if w.frame.width >= 120, w.frame.height >= 80 { return w }
        }
        return nil
    }
}
