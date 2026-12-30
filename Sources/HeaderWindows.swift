// HeaderWindows.swift — 标题栏触控条的目标：扫描屏幕上的普通窗口、量标题栏多高、挪窗口
import Cocoa

struct HeaderWindowInfo {
    let windowID: CGWindowID
    let pid: pid_t
    let ownerName: String
    let bundleID: String?
    var bounds: CGRect          // CG 坐标
    var headerHeight: CGFloat
    var element: AXUIElement?
    /// 这是全屏窗口的标题栏（鼠标移到屏幕顶上时系统另开一个窗口画出来）：指令和光环对着这个全屏窗口，element 也是它的
    var fullScreenWindow: (id: CGWindowID, frame: CGRect)? = nil
    /// 全屏窗口本身（不是它的标题栏）：不放触控条，只留在命中列表里，全屏层据此认出手指下的是它
    var isFullScreenContent = false

    var headerRect: CGRect { CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: min(headerHeight, bounds.height)) }

    var target: WindowTarget? {
        guard let el = element else { return nil }
        return WindowTarget(element: el, pid: pid, windowID: fullScreenWindow?.id ?? windowID, frame: fullScreenWindow?.frame ?? bounds,
                            appName: ownerName, bundleID: bundleID, isFullScreen: fullScreenWindow != nil)
    }

    /// 在它的标题栏上说话，指令对着谁
    var context: VoiceContext {
        if let t = target { return .window(t) }
        // 没有 AX 元素（多半缺辅助功能权限）：仍触发，但只能执行应用级指令
        return .window(WindowTarget(element: AX.app(pid), pid: pid, windowID: fullScreenWindow?.id ?? windowID,
                                    frame: fullScreenWindow?.frame ?? bounds, appName: ownerName, bundleID: bundleID,
                                    isFullScreen: fullScreenWindow != nil))
    }

    /// 像全屏窗口：和屏幕 s 一样宽、一直到屏幕底。顶上可能让出菜单栏和标题栏（带刘海的屏幕、「全屏时始终显示菜单栏」）
    static func isFullScreenWindow(_ b: CGRect, on s: CGRect) -> Bool {
        abs(b.minX - s.minX) < 2 && abs(b.width - s.width) < 2 && abs(b.maxY - s.maxY) < 2
            && b.minY >= s.minY - 2 && b.minY <= s.minY + 120
    }

    /// 全屏窗口 full 的标题栏：系统另开的窗口，和它一样宽、在屏幕 s 顶上、不高，下沿碰到全屏窗口
    static func isFullScreenTitleBar(_ b: CGRect, of full: CGRect, on s: CGRect) -> Bool {
        abs(b.minX - full.minX) < 2 && abs(b.width - full.width) < 2
            && b.minY >= s.minY - 2 && b.minY <= s.minY + 60 && b.height < s.height / 3 && b.maxY >= full.minY - 2
    }
}

/// 在后台扫描窗口（TouchSurfaces 每 0.25 秒问一次）
enum HeaderScanner {
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.dock", "com.apple.WindowManager", "com.apple.notificationcenterui", "com.apple.controlcenter",
        "com.apple.wallpaper.agent", "com.apple.Spotlight", "com.apple.screencaptureui", "com.apple.loginwindow",
    ]
    private static var bundleCache: [pid_t: String?] = [:]

    /// 后台：扫描当前屏幕上的普通窗口，按前→后顺序返回（新窗口用 AX 计算 Header 高度）
    /// 返回（前→后的目标窗口, 每个窗口正上方紧挨着的窗口号）
    static func scanWindows(known: [CGWindowID: HeaderWindowInfo], myPid: pid_t, screenFrames: [CGRect]) -> ([HeaderWindowInfo], [CGWindowID: Int]) {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return ([], [:]) }
        var above: [CGWindowID: Int] = [:]
        var prevNumber: Int?
        for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let n = d[kCGWindowNumber as String] as? Int else { continue }
            if let pn = prevNumber { above[CGWindowID(n)] = pn }
            prevNumber = n
        }
        var out: [HeaderWindowInfo] = []
        var axWindowsByPid: [pid_t: [AXUIElement]] = [:]
        func bounds(_ d: [String: Any]) -> CGRect? {
            guard let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
        }
        func isScreenSized(_ b: CGRect) -> Bool {
            screenFrames.contains { abs($0.minX - b.minX) < 1 && abs($0.minY - b.minY) < 1 && abs($0.width - b.width) < 1 && abs($0.height - b.height) < 1 }
        }
        // 全屏窗口：自己不放触控条。它的标题栏由系统另开一个窗口画（鼠标移到屏幕顶上时出现，
        // 或「全屏时始终显示菜单栏」时一直在），要认出来，指令和光环对着全屏窗口
        let layer0 = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) != myPid }
        var titleBarOf: [CGWindowID: (id: CGWindowID, frame: CGRect)] = [:]   // 标题栏窗口 → 全屏窗口
        var fullScreenIDs = Set<CGWindowID>()
        for d in layer0 {
            guard let fid = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let f = bounds(d), let s = screenFrames.first(where: { HeaderWindowInfo.isFullScreenWindow(f, on: $0) }) else { continue }
            for t in layer0 where (t[kCGWindowOwnerPID as String] as? pid_t) == pid {
                guard let tid = t[kCGWindowNumber as String] as? CGWindowID, tid != fid, let tb = bounds(t),
                      HeaderWindowInfo.isFullScreenTitleBar(tb, of: f, on: s) else { continue }
                // 没贴满屏幕的可能只是最大化的窗口：问一下 AX 是不是真的全屏（认出来以后不再问）
                guard known[tid]?.fullScreenWindow?.id == fid || isScreenSized(f)
                        || findAX(wid: fid, pid: pid, cache: &axWindowsByPid)?.bool("AXFullScreen") == true else { continue }
                titleBarOf[tid] = (fid, f)
                fullScreenIDs.insert(fid)
            }
        }
        for d in layer0 {
            guard let wid = d[kCGWindowNumber as String] as? CGWindowID,
                  let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let b = bounds(d) else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let full = titleBarOf[wid]
            guard b.width >= 160, b.height >= 60 || full != nil else { continue }
            let bid: String?
            if let c = bundleCache[pid] { bid = c } else { bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier; bundleCache[pid] = bid }
            if let bid, excludedBundleIDs.contains(bid) { continue }
            let owner = d[kCGWindowOwnerName as String] as? String ?? "应用"

            // 全屏窗口本身：不放触控条（标题栏由系统另开的窗口画，见下），但要留在命中列表里——
            // 否则全屏层找不到手指下的窗口，长按全屏终端的内容区会被当成桌面
            if isScreenSized(b) || fullScreenIDs.contains(wid) {
                var info = known[wid].flatMap { $0.pid == pid && $0.isFullScreenContent ? $0 : nil }
                    ?? HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: 0,
                                        element: nil, isFullScreenContent: true)
                if info.element == nil { info.element = findAX(wid: wid, pid: pid, cache: &axWindowsByPid) }
                info.bounds = b
                info.headerHeight = 0
                out.append(info)
                continue
            }

            // 全屏窗口的标题栏：整条都是标题栏
            if let full {
                var info = known[wid].flatMap { $0.pid == pid && $0.fullScreenWindow?.id == full.id ? $0 : nil }
                    ?? HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: b.height,
                                        element: nil, fullScreenWindow: full)
                if info.element == nil { info.element = findAX(wid: full.id, pid: pid, cache: &axWindowsByPid) }
                info.bounds = b
                info.headerHeight = b.height
                info.fullScreenWindow = full
                out.append(info)
                continue
            }

            if var k = known[wid], k.pid == pid, k.fullScreenWindow == nil, !k.isFullScreenContent {
                if abs(k.bounds.width - b.width) > 0.5 || abs(k.bounds.height - b.height) > 0.5 || k.element == nil {
                    // 尺寸变化后重新测量 Header
                    if let el = k.element ?? findAX(wid: wid, pid: pid, cache: &axWindowsByPid) {
                        if isScaledThumbnail(el, b) { continue }
                        k.element = el
                        k.headerHeight = AX.headerHeight(of: el, frame: b)
                    }
                }
                k.bounds = b
                out.append(k)
            } else {
                let el = findAX(wid: wid, pid: pid, cache: &axWindowsByPid)
                if let el, let sr = el.subrole, sr != kAXStandardWindowSubrole, sr != kAXDialogSubrole { continue } // 跳过浮动面板、弹层等
                if let el, isScaledThumbnail(el, b) { continue }  // 台前调度侧边缩略图
                let hh = el.map { AX.headerHeight(of: $0, frame: b) } ?? 32
                out.append(HeaderWindowInfo(windowID: wid, pid: pid, ownerName: owner, bundleID: bid, bounds: b, headerHeight: hh, element: el))
            }
        }
        return (out, above)
    }

    /// 台前调度把窗口缩成侧边缩略图时，屏幕上的尺寸与 AX 报告的真实尺寸不一致
    private static func isScaledThumbnail(_ el: AXUIElement, _ b: CGRect) -> Bool {
        guard let af = el.frame else { return false }
        return abs(af.width - b.width) > max(8, b.width * 0.1) || abs(af.height - b.height) > max(8, b.height * 0.1)
    }

    private static func findAX(wid: CGWindowID, pid: pid_t, cache: inout [pid_t: [AXUIElement]]) -> AXUIElement? {
        guard AX.isTrusted else { return nil }
        if cache[pid] == nil { cache[pid] = AX.app(pid).elements(kAXWindowsAttribute) }
        guard let el = cache[pid]?.first(where: { $0.windowID == wid }) else { return nil }
        AXUIElementSetMessagingTimeout(el, 0.3)
        return el
    }
}

/// 拖标题栏时挪窗口：AX 一次只挪一下，挪的时候又来的位置只留最后一个
final class WindowMover {
    private let axQueue = DispatchQueue(label: "tapkite.touch.ax", qos: .userInteractive)
    private var pendingMove: CGPoint?
    private var moveInFlight = false

    func move(_ info: HeaderWindowInfo, to origin: CGPoint) {
        guard let el = info.element else { return }
        pendingMove = origin
        guard !moveInFlight else { return }
        moveInFlight = true
        axQueue.async { [weak self] in
            while true {
                var target: CGPoint?
                DispatchQueue.main.sync { target = self?.pendingMove; self?.pendingMove = nil }
                guard let t = target else { break }
                el.setPosition(t)
            }
            DispatchQueue.main.async { self?.moveInFlight = false }
        }
    }

    /// 还没挪的不挪了
    func cancel() { pendingMove = nil }
}
