// TouchSurfaces.swift — 触控层铺在屏幕上的那些透明窗口：桌面层、标题栏触控条、全屏层
// 摆放、跟着窗口走、什么时候接触摸、什么时候穿透给下面的应用。手势怎么办在 TouchLayer
import Cocoa

final class TouchSurfaces {
    private unowned let layer: TouchLayer
    init(layer: TouchLayer) { self.layer = layer }

    private(set) var desktopSurfaces: [CGDirectDisplayID: TouchSurface] = [:]
    private(set) var headerSurfaces: [CGWindowID: TouchSurface] = [:]
    private(set) var overlaySurfaces: [CGDirectDisplayID: TouchSurface] = [:]
    /// 全屏层让开到这个时刻（模拟转发一次后，接下来的操作原生直达应用）
    var overlayPassUntil: TimeInterval = 0
    private var overlayEnabled: Bool { Settings.shared.fullscreenGestures }
    var headerInfos: [CGWindowID: HeaderWindowInfo] = [:]
    private var lastZOrder: [CGWindowID] = []
    /// 每次启动加一：停过再启动，之前问的窗口列表作废
    var generation = 0
    var armed = true
    var lastSyntheticPost: TimeInterval = 0
    private let pollQueue = DispatchQueue(label: "tapkite.header.poll", qos: .userInitiated)
    private var pollInFlight = false

    /// 重建全部触控窗口（新窗口 + 新识别器，清掉 AppKit 里可能卡住的手势状态）
    func rebuildAll() {
        rebuildDesktopSurfaces()
        headerSurfaces.values.forEach { $0.orderOut(nil) }
        headerSurfaces.removeAll()
        headerInfos.removeAll()
        lastZOrder = []
        pollHeaders(force: true)
    }

    /// 触控层停了：先让开命中区域并断开手势识别器。窗口移除引起的回调不能复活旧的按住手势
    func tearDown() {
        setArmed(false)
        for surfaces in [desktopSurfaces, headerSurfaces, overlaySurfaces] {
            for surface in surfaces.values {
                surface.layer_ = nil
                surface.orderOut(nil)
            }
        }
        desktopSurfaces.removeAll(); headerSurfaces.removeAll(); headerInfos.removeAll(); overlaySurfaces.removeAll()
        lastZOrder.removeAll()
    }

    /// 正在拖的窗口挪到了新地方：触控条先跟过去
    func follow(_ info: HeaderWindowInfo) {
        headerSurfaces[info.windowID]?.setFrameCG(info.headerRect)
        headerInfos[info.windowID] = info
    }

    // MARK: 桌面触控层

    func rebuildDesktopSurfaces() {
        rebuildOverlaySurfaces()
        desktopSurfaces.values.forEach { $0.orderOut(nil) }
        desktopSurfaces.removeAll()
        guard layer.running, Settings.shared.desktopEnabled else { return }
        for s in NSScreen.screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let surf = TouchSurface(kind: .desktop(screenID: id), frameCG: ScreenGeometry.toCG(s.frame), layer: layer)
            surf.ignoresMouseEvents = !armed
            surf.orderFrontRegardless()
            desktopSurfaces[id] = surf
        }
    }

    private func rebuildOverlaySurfaces() {
        overlaySurfaces.values.forEach { $0.orderOut(nil) }
        overlaySurfaces.removeAll()
        guard layer.running, overlayEnabled else { return }
        for s in NSScreen.screens {
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let surf = TouchSurface(kind: .overlay(screenID: id), frameCG: ScreenGeometry.toCG(s.frame), layer: layer)
            surf.ignoresMouseEvents = !overlayShouldArm
            surf.orderFrontRegardless()
            overlaySurfaces[id] = surf
        }
        Log.info("全屏手势层：\(overlaySurfaces.count) 块")
    }

    private var overlayShouldArm: Bool { armed && ProcessInfo.processInfo.systemUptime >= overlayPassUntil }

    // MARK: 标题栏触控条

    func pollHeaders(force: Bool = false) {
        guard layer.running else { return }
        guard Settings.shared.headerEnabled else {
            if !headerSurfaces.isEmpty { headerSurfaces.values.forEach { $0.orderOut(nil) }; headerSurfaces.removeAll(); headerInfos.removeAll() }
            return
        }
        if pollInFlight { return }
        pollInFlight = true
        let known = headerInfos
        let current = generation
        let myPid = getpid()
        let screens = NSScreen.screens.map { ScreenGeometry.toCG($0.frame) }
        pollQueue.async { [weak self] in
            let (result, above) = HeaderScanner.scanWindows(known: known, myPid: myPid, screenFrames: screens)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pollInFlight = false
                guard current == self.generation else { return }
                self.applyHeaders(result, above: above, force: force)
            }
        }
    }

    private func applyHeaders(_ infos: [HeaderWindowInfo], above: [CGWindowID: Int], force: Bool) {
        guard layer.running, Settings.shared.headerEnabled else { return }
        var seen = Set<CGWindowID>()
        var created = false
        for info in infos {
            // 正在拖动的窗口由拖动逻辑实时维护
            if let dw = layer.dragWindow, dw.info.windowID == info.windowID { seen.insert(info.windowID); continue }
            seen.insert(info.windowID)
            headerInfos[info.windowID] = info
            if info.isFullScreenContent {
                // 全屏窗口不放触控条；刚进全屏的窗口把原来的触控条撤掉（语音会话中的保留到结束）
                if let s = headerSurfaces[info.windowID], layer.longPressSurface !== s {
                    s.orderOut(nil)
                    headerSurfaces[info.windowID] = nil
                }
                continue
            }
            if let s = headerSurfaces[info.windowID] {
                s.setFrameCG(info.headerRect)
            } else {
                let s = TouchSurface(kind: .header(windowID: info.windowID), frameCG: info.headerRect, layer: layer)
                s.ignoresMouseEvents = !armed
                headerSurfaces[info.windowID] = s
                created = true
            }
        }
        for (wid, s) in headerSurfaces where !seen.contains(wid) {
            if layer.longPressSurface === s { continue }  // 语音会话中的保留
            s.orderOut(nil)
            headerSurfaces[wid] = nil
            headerInfos[wid] = nil
        }
        // 层级：每条触控条紧贴其窗口之上
        let order = infos.map { $0.windowID }
        // 目标窗口被激活/点击后会跳到触控条之上：只要触控条不再紧贴在目标窗口正上方就重排
        let misplaced = infos.contains { info in
            guard let s = headerSurfaces[info.windowID] else { return false }
            return above[info.windowID] != s.windowNumber
        }
        if force || created || misplaced || order != lastZOrder {
            lastZOrder = order
            for info in infos.reversed() {
                headerSurfaces[info.windowID]?.order(.above, relativeTo: Int(info.windowID))
            }
        }
    }

    // MARK: 接收触摸 / 穿透

    /// 全屏层：指针活动时 / 模拟转发后的让开窗口内保持穿透
    func syncOverlayArming() {
        guard !overlaySurfaces.isEmpty else { return }
        var want = overlayShouldArm
        // 有键按着（应用正在拖动 / 跟踪鼠标）：全屏层先别接管，免得这次的抬起落到全屏层上，应用一直等抬起
        // 最多比原定时刻晚 3s：万一按键状态被别的程序卡在「按着」，全屏层也不会一直不接管（那样触摸就失灵了）
        if want, overlaySurfaces.values.contains(where: { $0.ignoresMouseEvents }),
           ProcessInfo.processInfo.systemUptime - overlayPassUntil < 3,
           CGEventSource.buttonState(.combinedSessionState, button: .left) || CGEventSource.buttonState(.combinedSessionState, button: .right) {
            want = false
        }
        var changed = false
        for s in overlaySurfaces.values where s.ignoresMouseEvents == want { s.ignoresMouseEvents = !want; changed = true }
        if changed { CATransaction.flush() }
    }

    func setArmed(_ on: Bool) {
        guard armed != on, !on || layer.running else { return }
        if on, !layer.hasGlobalAccess() { layer.stop(accessRevoked: true); return }
        armed = on
        for s in desktopSurfaces.values { s.ignoresMouseEvents = !on }
        for s in headerSurfaces.values { s.ignoresMouseEvents = !on }
        let ov = overlayShouldArm
        for s in overlaySurfaces.values { s.ignoresMouseEvents = !ov }
        CATransaction.flush()   // flush 后窗口服务器还要几毫秒才生效：紧接着发合成事件的用 passThroughForSynthetic(at:) 等它
    }

    /// 让合成事件穿透到下层：所有触控层切穿透，稍后自动恢复。
    /// at：马上要在这一点发合成事件。切穿透要等窗口服务器生效才作数：实测随航屏上要 5～8ms，
    /// 在那之前发出的点击仍落在触控层上，被当成本工具自己的合成事件丢掉（桌面上双击文件夹打不开）。
    /// 所以要确认这一点已经命中不到本工具的触控层再返回（最多等 80ms）
    func passThroughForSynthetic(at p: CGPoint? = nil) {
        lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        setArmed(false)
        if let p { waitForPassThrough(at: p) }
    }

    func waitForPassThrough(at p: CGPoint) {
        let passing = (Array(desktopSurfaces.values) + Array(headerSurfaces.values) + Array(overlaySurfaces.values)).filter { $0.ignoresMouseEvents }
        let mine = Set(passing.map { $0.windowNumber })
        guard !mine.isEmpty else { return }
        let ns = ScreenGeometry.toNS(p)
        let t0 = ProcessInfo.processInfo.systemUptime
        while mine.contains(NSWindow.windowNumber(at: ns, belowWindowWithWindowNumber: 0)) {
            if ProcessInfo.processInfo.systemUptime - t0 > 0.08 {
                Log.diag("触控层切穿透 80ms 仍未生效 (\(Int(p.x)),\(Int(p.y)))，照常发出")
                return
            }
            usleep(1000)
        }
    }

    // MARK: 这一点下面是什么

    /// 全屏层在 p 处认成的窗口（最前面包含该点的窗口；nil = 桌面）
    func overlayWindow(at p: CGPoint) -> HeaderWindowInfo? {
        lastZOrder.compactMap { headerInfos[$0] }.first { $0.bounds.contains(p) }
    }

    func header(of surface: TouchSurface?) -> HeaderWindowInfo? {
        guard let wid = surface?.headerWindowID else { return nil }
        return headerInfos[wid]
    }

    /// 全屏层上这一点下面没有任何普通窗口（只有桌面图标、墙纸）。程序坞、菜单栏、控制中心在全屏层之上，触摸落不到这里，不用管
    func isDesktop(at p: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        let me = getpid()
        for d in list where (d[kCGWindowLayer as String] as? Int) == 0 {
            guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            if CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0).contains(p) { return false }
        }
        return true
    }

    /// 这一点是不是访达窗口里的一个条目（图标视图里的图标或它下面的文件名；安装包窗口也是）。
    /// 是的话一指拖动就直接拖它（拖文件、把应用拖进「应用程序」），在空白处才滚动。
    /// 实测命中：图标 → AXImage（标题是文件名）；文件名 → AXGroup（父元素是图标视图 AXList）；空白 → AXList/AXCollectionList
    func finderItem(at p: CGPoint) -> Bool {
        guard let info = overlayWindow(at: p), info.bundleID == "com.apple.finder" else { return false }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AX.app(info.pid), Float(p.x), Float(p.y), &hit) == .success, let el = hit else { return false }
        switch el.role {
        case kAXImageRole:
            return true
        case kAXGroupRole:
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success, let par = parent,
                  CFGetTypeID(par) == AXUIElementGetTypeID() else { return false }
            return (par as! AXUIElement).role == kAXListRole
        default:
            return false
        }
    }
}
