// FocusTracker.swift — 跟踪前台应用的焦点文本控件。AXObserver 通知（焦点/窗口变化）+ 0.5s 轮询兜底（滚动等无通知的位移）
// API 只在主线程调用；AX 工作在 TextInputProbe.queue 上
import Cocoa
import ApplicationServices

final class FocusTracker {
    static let shared = FocusTracker()

    /// 主线程回调：焦点进入 / 离开可输入文本控件，或控件移动 / 改变大小（nil = 收起按钮）。
    /// 用户在键盘上打字后，同一控件会回调 nil（按钮收起），直到焦点换到别的控件或用鼠标再次点进该控件。
    var onChange: ((TextFocus?) -> Void)?
    /// 主线程回调：焦点在文本控件中时用户按下了键盘（不含本应用合成的按键；不提供按键内容）
    var onTyping: (() -> Void)?
    /// 打字时收起按钮（默认开）
    var hidesWhileTyping = true
    /// 为非 Apple 应用设置 AXManualAccessibility，让 Chrome / Electron 暴露网页里的输入框（每个进程只设一次）
    var enablesWebAccessibility = true

    /// 当前焦点文本控件（不论按钮是否因打字被收起）。主线程读取。
    private(set) var current: TextFocus?
    private(set) var isRunning = false

    private var lastEmitted: TextFocus?
    private var suppressed: AXUIElement?      // 因打字而收起按钮的控件
    private var frontPid: pid_t?
    private var frontBundleID: String?
    private var generation = 0
    private var probeInFlight = false
    private var probeAgain = false
    private var pollTimer: Timer?
    private var tick = 0
    private var wsObservers: [NSObjectProtocol] = []
    private var ncObservers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var monitorsInstalledTrusted = false
    private var observer: ObserverBox?
    private var observedWindow: AXUIElement?
    private var attaching = false
    private var lastAttachAttempt: TimeInterval = 0
    private var wokenPids = Set<pid_t>()      // 仅在 queue 上访问
    private var queue: DispatchQueue { TextInputProbe.queue }

    private final class ObserverBox {
        let obs: AXObserver
        let appEl: AXUIElement
        let pid: pid_t
        let source: CFRunLoopSource
        init(obs: AXObserver, appEl: AXUIElement, pid: pid_t, source: CFRunLoopSource) {
            self.obs = obs; self.appEl = appEl; self.pid = pid; self.source = source
        }
    }

    private static let appNotifications: [String] = [
        kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowMiniaturizedNotification,
        kAXApplicationHiddenNotification,
    ]
    private static let windowNotifications: [String] = [
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification, kAXResizedNotification,
        kAXUIElementDestroyedNotification,
    ]
    /// 只是位置变化的通知（拖动窗口时 60Hz 连发）：节流处理
    private static let geometryNotifications: Set<String> = [
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification, kAXResizedNotification,
    ]
    /// 两次探测的最小间隔（拖动 / 滚动 / 移动通知）
    private static let minProbeInterval: TimeInterval = 0.05
    private var lastProbeStart: TimeInterval = 0
    private var delayedProbeScheduled = false

    /// AXObserver 回调：在主 runloop 上执行，只做最少的事——请求一次后台探测
    private static let axCallback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue().axNotified(notification as String)
    }

    private init() {}

    // MARK: 启停（主线程）

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation += 1
        _ = AX.systemWide   // 触发全局 AX 超时设置
        let ws = NSWorkspace.shared.notificationCenter
        wsObservers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            self?.frontAppChanged(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        })
        wsObservers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.spaceChanged()
        })
        wsObservers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.processIdentifier == self.observer?.pid { self.detachObserver() }
            if app.processIdentifier == self.current?.pid { self.setCurrent(nil) }
        })
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            wsObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.requestProbe() })
        }
        ncObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lastEmitted = nil          // 屏幕变化：强制重新摆放
            self.emitIfNeeded()
            self.requestProbe()
        })
        installMonitors()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollTick() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        frontAppChanged(NSWorkspace.shared.frontmostApplication)
        Log.info("[语音输入] 焦点跟踪已启动")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        generation += 1
        pollTimer?.invalidate(); pollTimer = nil
        wsObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        ncObservers.forEach { NotificationCenter.default.removeObserver($0) }
        wsObservers.removeAll(); ncObservers.removeAll()
        removeMonitors()
        detachObserver()
        suppressed = nil
        setCurrent(nil)
        Log.info("[语音输入] 焦点跟踪已停止")
    }

    /// 立即重新探测一次（例如调用方知道刚发生了一次点击）
    func refresh() { requestProbe() }

    /// 外部全局监听接入：用户按下了键盘（等同内部 keyDown 监听）
    func noteUserTyping() { userTyped() }

    /// 取消「打字收起」，按钮重新出现（例如长按输入框开始听写时）
    func clearTypingSuppression() {
        guard suppressed != nil else { return }
        suppressed = nil
        emitIfNeeded()
    }

    // MARK: 事件

    private func frontAppChanged(_ app: NSRunningApplication?) {
        guard isRunning else { return }
        generation += 1
        detachObserver()
        suppressed = nil
        frontPid = app?.processIdentifier
        frontBundleID = app?.bundleIdentifier
        setCurrent(nil)   // 切换应用时先收起，探测到新焦点再出现
        if let pid = frontPid, pid != vtOwnPid, app?.bundleIdentifier != Bundle.main.bundleIdentifier {
            attachObserver(pid: pid)
            requestProbe()
        }
    }

    private func spaceChanged() {
        guard isRunning else { return }
        generation += 1
        setCurrent(nil)
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.generation == g else { return }
            self.frontAppChanged(NSWorkspace.shared.frontmostApplication)
        }
    }

    private func axNotified(_ name: String) {
        guard isRunning else { return }
        if name == kAXApplicationHiddenNotification { setCurrent(nil); return }
        if Self.geometryNotifications.contains(name) {
            if current != nil { requestProbe(throttled: true) }   // 没有焦点控件时位置变化无关紧要
            return
        }
        requestProbe()
    }

    private func pollTick() {
        guard isRunning else { return }
        tick += 1
        if !monitorsInstalledTrusted && AX.isTrusted { removeMonitors(); installMonitors() }
        // 前台应用通知偶尔丢失：以实际前台应用为准
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != frontPid { frontAppChanged(front); return }
        if observer == nil, !attaching, let pid = frontPid, pid != vtOwnPid, AX.isTrusted,
           ProcessInfo.processInfo.systemUptime - lastAttachAttempt > 2 {
            attachObserver(pid: pid)
        }
        // 有焦点控件时每 0.5s 跟踪位置；没有时每 1s 兜底检查一次焦点
        if current != nil || tick % 2 == 0 { requestProbe() }
    }

    private func installMonitors() {
        monitorsInstalledTrusted = AX.isTrusted
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // 只判断是否为本应用合成的按键，不读取按键内容
            if let cg = e.cgEvent, EventSynth.isSynthetic(cg) { return }
            self?.userTyped()
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .scrollWheel]) { [weak self] e in
            self?.pointerEvent(e)
        }
    }

    private func removeMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil; mouseMonitor = nil
    }

    private func userTyped() {
        guard isRunning, let c = current else { return }
        onTyping?()
        guard hidesWhileTyping else { return }
        if let s = suppressed, CFEqual(s, c.element) { return }
        suppressed = c.element
        emitIfNeeded()
    }

    private func pointerEvent(_ e: NSEvent) {
        guard isRunning else { return }
        if e.type == .leftMouseDown, let c = current, suppressed != nil, let p = e.cgEvent?.location,
           c.frame.insetBy(dx: -4, dy: -4).contains(p) {
            suppressed = nil   // 用鼠标（或触控层转发的点击）再次点进该输入框：按钮重新出现
            emitIfNeeded()
        }
        if e.type == .leftMouseDown {
            requestProbe()                      // 点击可能换了焦点
        } else if current != nil {
            requestProbe(throttled: true)       // 拖动 / 滚动会移动控件
        }
    }

    // MARK: AXObserver

    private func attachObserver(pid: pid_t) {
        guard AX.isTrusted else { return }
        attaching = true
        lastAttachAttempt = ProcessInfo.processInfo.systemUptime
        let gen = generation
        let wake = enablesWebAccessibility && !(frontBundleID ?? "com.apple.").hasPrefix("com.apple.")
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        queue.async { [weak self] in
            guard let self else { return }
            let appEl = AX.app(pid)
            if wake, !self.wokenPids.contains(pid) {
                self.wokenPids.insert(pid)
                // Chromium / Electron：让网页内容暴露无障碍树（对其他应用是无害的空操作）
                _ = appEl.set("AXManualAccessibility", vtTrue)
            }
            var obs: AXObserver?
            guard AXObserverCreate(pid, FocusTracker.axCallback, &obs) == .success, let obs else {
                DispatchQueue.main.async { self.attaching = false }
                return
            }
            var added = 0
            for n in Self.appNotifications where AXObserverAddNotification(obs, appEl, n as CFString, refcon) == .success { added += 1 }
            let src = AXObserverGetRunLoopSource(obs)
            DispatchQueue.main.async {
                self.attaching = false
                guard gen == self.generation, self.isRunning, self.frontPid == pid, added > 0 else {
                    self.queue.async { for n in Self.appNotifications { AXObserverRemoveNotification(obs, appEl, n as CFString) } }
                    return
                }
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
                self.observer = ObserverBox(obs: obs, appEl: appEl, pid: pid, source: src)
                self.observedWindow = nil
                if let w = self.current?.window { self.observeWindow(w) }
            }
        }
    }

    private func detachObserver() {
        guard let o = observer else { return }
        observer = nil
        let win = observedWindow
        observedWindow = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), o.source, .commonModes)
        queue.async {
            if let win { for n in Self.windowNotifications { AXObserverRemoveNotification(o.obs, win, n as CFString) } }
            for n in Self.appNotifications { AXObserverRemoveNotification(o.obs, o.appEl, n as CFString) }
        }
    }

    /// 焦点控件所在窗口的移动 / 缩放通知（部分应用只在窗口元素上发这些通知）
    private func observeWindow(_ w: AXUIElement?) {
        guard let o = observer else { return }
        if let w, let ow = observedWindow, CFEqual(w, ow) { return }
        if w == nil && observedWindow == nil { return }
        let old = observedWindow
        observedWindow = w
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        queue.async {
            if let old { for n in Self.windowNotifications { AXObserverRemoveNotification(o.obs, old, n as CFString) } }
            if let w { for n in Self.windowNotifications { _ = AXObserverAddNotification(o.obs, w, n as CFString, refcon) } }
        }
    }

    // MARK: 探测

    /// 请求一次后台探测。进行中时只记一笔「再来一次」（合并）；throttled 时与上次探测至少间隔 minProbeInterval。
    private func requestProbe(throttled: Bool = false) {
        guard isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if throttled {
            let wait = lastProbeStart + Self.minProbeInterval - now
            if wait > 0 {
                guard !delayedProbeScheduled else { return }
                delayedProbeScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.delayedProbeScheduled = false
                    self?.requestProbe()
                }
                return
            }
        }
        if probeInFlight { probeAgain = true; return }
        guard let pid = frontPid, pid != vtOwnPid else { setCurrent(nil); return }
        probeInFlight = true
        lastProbeStart = now
        let gen = generation
        let prev = current
        queue.async { [weak self] in
            let out: ProbeOutcome = AXIsProcessTrusted() ? TextInputProbe.probeFocused(pid: pid, previous: prev) : .none
            DispatchQueue.main.async {
                guard let self else { return }
                self.probeInFlight = false
                if gen == self.generation, self.isRunning { self.apply(out) }
                if self.probeAgain { self.probeAgain = false; self.requestProbe(throttled: true) }
            }
        }
    }

    private func apply(_ out: ProbeOutcome) {
        switch out {
        case .unknown:
            return
        case .none:
            setCurrent(nil)
        case .focus(let f):
            // 完全不在任何屏幕上（例如窗口被拖到屏幕外）
            if !NSScreen.screens.contains(where: { ScreenGeometry.toCG($0.frame).intersects(f.frame) }) { setCurrent(nil); return }
            setCurrent(f)
        }
    }

    private func setCurrent(_ f: TextFocus?) {
        let changedElement = !(f?.isSameElement(as: current) ?? (current == nil))
        if changedElement {
            if let s = suppressed, !(f.map { CFEqual($0.element, s) } ?? false) { suppressed = nil }
            if let f { Log.info("[语音输入] 焦点 → \(f.summary)") } else if current != nil { Log.info("[语音输入] 焦点离开文本控件") }
        }
        current = f
        if changedElement { observeWindow(f?.window) }
        emitIfNeeded()
    }

    private func emitIfNeeded() {
        var desired = current
        if let c = desired, let s = suppressed, CFEqual(c.element, s) { desired = nil }
        guard Self.shouldEmit(old: lastEmitted, new: desired) else { return }
        lastEmitted = desired
        onChange?(desired)
    }

    /// 是否需要回调：有无变化、换了控件，或位置 / 大小变化超过 0.5pt
    static func shouldEmit(old: TextFocus?, new: TextFocus?) -> Bool {
        switch (old, new) {
        case (nil, nil): return false
        case (nil, _), (_, nil): return true
        case (let o?, let n?):
            if !o.isSameElement(as: n) { return true }
            let a = o.frame, b = n.frame
            return abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5 || abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5
        }
    }
}
