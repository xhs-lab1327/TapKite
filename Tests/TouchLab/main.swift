// TouchLab — 随航（Sidecar）触控路由实验
// 目的：在写正式触控层之前，用真实 iPad 触摸回答这些问题：
//   E1  ignoresMouseEvents = true 的窗口还能收到触摸吗？（能 → 触控层可以对鼠标完全透明）
//   E2  完全透明（alpha 0）的区域能收到触摸吗？几乎透明（alpha 0.01）呢？
//   E3  触摸会移动鼠标指针吗？
//   E4  其它应用里，触摸被 AppKit 模拟成的鼠标事件（轻点→单击、长按→右键）在全局事件监听里看得到吗？
//   E5  桌面层级（桌面图标之上、普通窗口之下）的窗口能收到触摸吗？三指手势呢？
// 所有结果写入 ~/Library/Logs/TapKite/diagnostics.log
import Cocoa

setvbuf(stderr, nil, _IONBF, 0)

// MARK: - 工具

func procName(_ pid: Int64) -> String {
    if pid <= 0 { return "-" }
    var buf = [CChar](repeating: 0, count: 256)
    proc_name(pid_t(pid), &buf, 256)
    let n = String(cString: buf)
    return n.isEmpty ? "pid\(pid)" : n
}

func fmt(_ p: CGPoint) -> String { "(\(Int(p.x)),\(Int(p.y)))" }

final class Stats {
    static var lines: [String: String] = [:]
    static var onChange: (() -> Void)?
    static func set(_ k: String, _ v: String) { lines[k] = v; onChange?() }
}

// MARK: - 区域视图

final class ZoneView: NSView {
    let zoneID: String
    let title: String
    let subtitle: String
    let color: NSColor
    let fillAlpha: CGFloat
    var flashAlpha: CGFloat = 0
    var touchCount = 0, mouseCount = 0, longPress = 0, swipes: [String] = []

    init(id: String, title: String, subtitle: String, color: NSColor, fillAlpha: CGFloat) {
        self.zoneID = id; self.title = title; self.subtitle = subtitle; self.color = color; self.fillAlpha = fillAlpha
        super.init(frame: .zero)
        allowedTouchTypes = [.direct, .indirect]
        wantsRestingTouches = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        color.withAlphaComponent(fillAlpha + flashAlpha).setFill()
        bounds.fill()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
        border.lineWidth = 3
        color.withAlphaComponent(0.95).setStroke()
        border.stroke()
        let t = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 18), .foregroundColor: color.blended(withFraction: 0.3, of: .labelColor) ?? color])
        t.draw(at: NSPoint(x: 12, y: bounds.height - 30))
        let s = NSAttributedString(string: subtitle, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
        s.draw(at: NSPoint(x: 12, y: bounds.height - 50))
        let st = "触摸 \(touchCount) · 鼠标 \(mouseCount) · 长按 \(longPress)" + (swipes.isEmpty ? "" : " · 三指 \(swipes.joined(separator: ","))")
        NSAttributedString(string: st, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor]).draw(at: NSPoint(x: 12, y: 10))
    }

    func flash() {
        flashAlpha = 0.45; needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.flashAlpha = 0; self.needsDisplay = true }
    }

    private func logMouse(_ name: String, _ e: NSEvent) {
        mouseCount += 1; needsDisplay = true
        Log.diag("[\(zoneID)] VIEW \(name) loc=\(fmt(ScreenGeometry.toCG(NSEvent.mouseLocation))) subtype=\(e.subtype.rawValue) click=\(e.clickCount) pressure=\(String(format: "%.2f", e.pressure))")
    }
    override func mouseDown(with e: NSEvent) { logMouse("mouseDown", e) }
    override func mouseUp(with e: NSEvent) { logMouse("mouseUp", e) }
    override func rightMouseDown(with e: NSEvent) { logMouse("rightMouseDown", e) }
    override func rightMouseUp(with e: NSEvent) { logMouse("rightMouseUp", e) }
    override func otherMouseDown(with e: NSEvent) { logMouse("otherMouseDown", e) }
    override func scrollWheel(with e: NSEvent) { Log.diag("[\(zoneID)] VIEW scroll dy=\(String(format: "%.1f", e.scrollingDeltaY)) phase=\(e.phase.rawValue)") }
    override func magnify(with e: NSEvent) { Log.diag("[\(zoneID)] VIEW magnify \(e.magnification)") }
    override func rotate(with e: NSEvent) { Log.diag("[\(zoneID)] VIEW rotate \(e.rotation)") }
    override func touchesBegan(with e: NSEvent) { Log.diag("[\(zoneID)] VIEW touchesBegan n=\(e.touches(matching: .began, in: self).count)") }
    override func touchesEnded(with e: NSEvent) { Log.diag("[\(zoneID)] VIEW touchesEnded") }
}

// MARK: - 触摸探针识别器

final class ProbeRecognizer: NSGestureRecognizer, NSGestureRecognizerDelegate {
    weak var zone: ZoneView?
    private var starts: [NSObject: (CGPoint, TimeInterval)] = [:]
    private var current: [NSObject: CGPoint] = [:]
    private var maxCount = 0
    private var maxMove: CGFloat = 0
    private var beganAt: TimeInterval = 0
    private var lpWork: DispatchWorkItem?
    private var swipeFired = false
    private var lastMoveLog: TimeInterval = 0

    init(zone: ZoneView) {
        self.zone = zone
        super.init(target: nil, action: nil)
        allowedTouchTypes = [.direct]
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    private var zid: String { zone?.zoneID ?? "?" }

    private func screenPoint(_ t: NSTouch) -> CGPoint {
        guard let v = view, let w = v.window else { return .zero }
        let pw = t.location(in: nil)
        return ScreenGeometry.toCG(w.convertPoint(toScreen: pw))
    }

    private func touches(_ e: NSEvent, _ phase: NSTouch.Phase) -> Set<NSTouch> {
        guard let v = view else { return [] }
        return e.touches(matching: phase, in: v)
    }

    override func touchesBegan(with event: NSEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        if starts.isEmpty { beganAt = now; maxCount = 0; maxMove = 0; swipeFired = false }
        for t in touches(event, .began) {
            let p = screenPoint(t)
            starts[t.identity as! NSObject] = (p, now)
            current[t.identity as! NSObject] = p
            Log.diag("[\(zid)] TOUCH began type=\(t.type == .direct ? "direct" : "indirect") at=\(fmt(p)) active=\(starts.count) cursor=\(fmt(ScreenGeometry.toCG(NSEvent.mouseLocation))) evType=\(event.type.rawValue) evSub=\(event.subtype.rawValue)")
        }
        maxCount = max(maxCount, starts.count)
        zone?.touchCount += 1; zone?.needsDisplay = true
        lpWork?.cancel()
        if starts.count == 1 {
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.starts.count == 1, self.maxMove < 12 else { return }
                self.zone?.longPress += 1; self.zone?.flash(); self.zone?.needsDisplay = true
                Log.diag("[\(self.zid)] ★ LONG PRESS 识别成功 (0.5s, 位移 \(Int(self.maxMove))pt)")
                NSSound(named: "Tink")?.play()
                if self.state == .possible { self.state = .began }
            }
            lpWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
        }
    }

    override func touchesMoved(with event: NSEvent) {
        for t in touches(event, .moved) {
            let id = t.identity as! NSObject
            let p = screenPoint(t)
            current[id] = p
            if let s = starts[id] { maxMove = max(maxMove, hypot(p.x - s.0.x, p.y - s.0.y)) }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMoveLog > 0.15 {
            lastMoveLog = now
            Log.diag("[\(zid)] TOUCH moved active=\(starts.count) maxMove=\(Int(maxMove)) cursor=\(fmt(ScreenGeometry.toCG(NSEvent.mouseLocation)))")
        }
        if starts.count >= 3 && !swipeFired {
            var dx: CGFloat = 0, dy: CGFloat = 0, n: CGFloat = 0
            for (id, s) in starts { if let c = current[id] { dx += c.x - s.0.x; dy += c.y - s.0.y; n += 1 } }
            if n > 0 { dx /= n; dy /= n }
            if max(abs(dx), abs(dy)) > 60 {
                swipeFired = true
                let dir = abs(dx) > abs(dy) ? (dx > 0 ? "右" : "左") : (dy > 0 ? "下" : "上")
                zone?.swipes.append(dir); zone?.flash(); zone?.needsDisplay = true
                Log.diag("[\(zid)] ★ \(starts.count) 指滑动：向\(dir) (dx=\(Int(dx)), dy=\(Int(dy)))")
                NSSound(named: "Pop")?.play()
            }
        }
    }

    override func touchesEnded(with event: NSEvent) {
        for t in touches(event, .ended) {
            let id = t.identity as! NSObject
            starts[id] = nil; current[id] = nil
        }
        if starts.isEmpty { finish("ended") }
    }

    override func touchesCancelled(with event: NSEvent) {
        Log.diag("[\(zid)] TOUCH cancelled")
        starts.removeAll(); current.removeAll()
        finish("cancelled")
    }

    private func finish(_ how: String) {
        lpWork?.cancel()
        let dur = ProcessInfo.processInfo.systemUptime - beganAt
        Log.diag("[\(zid)] TOUCH \(how) 汇总：时长 \(String(format: "%.2f", dur))s 最多 \(maxCount) 指 最大位移 \(Int(maxMove))pt")
        switch state {
        case .began, .changed: state = (how == "cancelled") ? .cancelled : .ended
        default: state = .failed
        }
    }

    override func mouseDown(with event: NSEvent) {
        Log.diag("[\(zid)] RECOGNIZER mouseDown subtype=\(event.subtype.rawValue)")
        state = .failed
    }
    override func rightMouseDown(with event: NSEvent) {
        Log.diag("[\(zid)] RECOGNIZER rightMouseDown subtype=\(event.subtype.rawValue)")
        state = .failed
    }

    func gestureRecognizer(_ g: NSGestureRecognizer, shouldReceive touch: NSTouch) -> Bool { true }
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        Log.diag("[\(zid)] delegate shouldAttempt(mouse) type=\(event.type.rawValue)")
        return true
    }
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool { true }
}

// MARK: - 面板

final class LabPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

func makePanel(frameCG: CGRect, level: NSWindow.Level) -> LabPanel {
    let p = LabPanel(contentRect: ScreenGeometry.toNS(frameCG), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = level
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    return p
}

// MARK: - 实验控制器

final class Lab: NSObject, NSApplicationDelegate {
    var panels: [LabPanel] = []
    var zones: [ZoneView] = []
    var info: NSTextField!
    var statusItem: NSStatusItem!
    var tap: CFMachPort?
    var lastCursor = CGPoint(x: -1, y: -1)
    var lastCursorLog: TimeInterval = 0
    var lastDragLog: TimeInterval = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.diag("==================== TouchLab 启动 ====================")
        Log.diag("系统 \(ProcessInfo.processInfo.operatingSystemVersionString) bundle=\(Bundle.main.bundleIdentifier ?? "-") AX=\(AXIsProcessTrusted()) listen=\(CGPreflightListenEventAccess())")
        for s in NSScreen.screens { Log.diag("屏幕 \(s.localizedName) frame=\(s.frame) visible=\(s.visibleFrame)") }

        setupStatusItem()
        buildZones()
        startCursorPolling()
        ensureTap()
        DispatchQueue.main.asyncAfter(deadline: .now() + 900) { Log.diag("15 分钟到，自动退出"); NSApp.terminate(nil) }
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "TapKite实验"
        let m = NSMenu()
        m.addItem(withTitle: "隐藏其他应用（露出桌面）", action: #selector(hideOthers), keyEquivalent: "").target = self
        m.addItem(withTitle: "打开实验日志", action: #selector(openLog), keyEquivalent: "").target = self
        m.addItem(withTitle: "请求辅助功能权限", action: #selector(askAX), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "结束实验", action: #selector(quit), keyEquivalent: "q").target = self
        statusItem.menu = m
    }
    @objc func hideOthers() { NSApp.hideOtherApplications(nil); Log.diag("已隐藏其他应用") }
    @objc func openLog() { NSWorkspace.shared.open(Log.diagLog) }
    @objc func askAX() { requestAX() }
    @objc func quit() { Log.diag("用户结束实验"); NSApp.terminate(nil) }

    func buildZones() {
        guard let screen = NSScreen.screens.first else { return }
        let vis = ScreenGeometry.visibleFrameCG(screen)
        let gap: CGFloat = 16
        let w = floor((vis.width - gap * 5) / 4)
        let h: CGFloat = 170
        let y1 = vis.minY + gap
        let specs: [(String, String, String, NSColor, CGFloat, Bool?)] = [
            ("A", "A 普通", "接收鼠标；半透明", .systemBlue, 0.30, false),
            ("B", "B 鼠标穿透", "ignoresMouseEvents=true", .systemOrange, 0.30, true),
            ("C", "C 全透明", "框内 alpha=0（长按框内空白）", .systemPink, 0.0, nil),
            ("D", "D 几乎透明", "框内 alpha=0.01", .systemGreen, 0.01, false),
        ]
        for (i, s) in specs.enumerated() {
            let f = CGRect(x: vis.minX + gap + CGFloat(i) * (w + gap), y: y1, width: w, height: h)
            let p = makePanel(frameCG: f, level: .floating)
            if let ig = s.5 { p.ignoresMouseEvents = ig }
            let z = ZoneView(id: s.0, title: s.1, subtitle: s.2, color: s.3, fillAlpha: s.4)
            p.contentView = z
            let r = ProbeRecognizer(zone: z)
            z.addGestureRecognizer(r)
            p.orderFrontRegardless()
            panels.append(p); zones.append(z)
        }
        // E：桌面层级（桌面图标之上、普通窗口之下）
        let y2 = y1 + h + gap
        let ew = floor((vis.width - gap * 3) / 2)
        let eh: CGFloat = 250
        let ef = CGRect(x: vis.minX + gap, y: y2, width: ew, height: eh)
        let ep = makePanel(frameCG: ef, level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1))
        ep.ignoresMouseEvents = false
        let ez = ZoneView(id: "E", title: "E 桌面层", subtitle: "长按 + 三指上/左/右滑（需露出桌面）", color: .systemPurple, fillAlpha: 0.25)
        ep.contentView = ez
        ez.addGestureRecognizer(ProbeRecognizer(zone: ez))
        ep.orderFrontRegardless()
        panels.append(ep); zones.append(ez)

        // 说明面板（不接收任何输入）
        let inf = CGRect(x: ef.maxX + gap, y: y2, width: ew, height: eh)
        let ip = makePanel(frameCG: inf, level: .floating)
        ip.ignoresMouseEvents = true
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: inf.size))
        bg.material = .hudWindow; bg.state = .active; bg.wantsLayer = true; bg.layer?.cornerRadius = 12
        let tf = NSTextField(wrappingLabelWithString: "")
        tf.frame = bg.bounds.insetBy(dx: 14, dy: 10)
        tf.font = .systemFont(ofSize: 13)
        tf.textColor = .labelColor
        bg.addSubview(tf)
        ip.contentView = bg
        ip.orderFrontRegardless()
        panels.append(ip)
        info = tf
        Stats.onChange = { [weak self] in self?.refreshInfo() }
        refreshInfo()
        Log.diag("区域已创建：A/B/C/D 浮动层，E 桌面层 level=\(ep.level.rawValue)")
    }

    func refreshInfo() {
        let steps = """
        全程别碰 Mac 的触控板和鼠标！在 iPad 下方空白桌面操作，每步之间停 3 秒：
        1. 手指轻点一下
        2. 手指长按 3 秒
        3. 手指按住拖动一段
        4. 三指左滑
        5. Apple Pencil 长按 3 秒
        做完点菜单栏「TapKite实验 › 结束实验」
        """
        let st = Stats.lines.sorted { $0.key < $1.key }.map { "• \($0.value)" }.joined(separator: "\n")
        info.stringValue = steps + "\n\n" + st
    }

    // E3：指针位置
    func startCursorPolling() {
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
            if p != self.lastCursor {
                let now = ProcessInfo.processInfo.systemUptime
                let jump = self.lastCursor.x >= 0 ? hypot(p.x - self.lastCursor.x, p.y - self.lastCursor.y) : 0
                if jump > 40 || now - self.lastCursorLog > 0.25 {
                    Log.diag("CURSOR \(jump > 40 ? "JUMP" : "move") → \(fmt(p)) (Δ\(Int(jump)))")
                    self.lastCursorLog = now
                }
                self.lastCursor = p
            }
        }
    }

    // E4：全局事件监听
    func requestAX() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func ensureTap() {
        if AXIsProcessTrusted() || CGPreflightListenEventAccess() {
            createTap()
        } else {
            Stats.set("0tap", "全局监听：等待「辅助功能」授权（授权后自动开启，无需重启）")
            requestAX()
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.createTap() }
            }
        }
    }

    func createTap() {
        var mask: CGEventMask = 0
        for t in [1, 2, 3, 4, 6, 7, 10, 18, 19, 20, 22, 25, 26, 27, 29, 30, 31, 32, 33, 34, 37] { mask |= (1 << CGEventMask(t)) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let cb: CGEventTapCallBack = { _, type, ev, refcon in
            let lab = Unmanaged<Lab>.fromOpaque(refcon!).takeUnretainedValue()
            lab.handleTap(type: type, ev: ev)
            return Unmanaged.passUnretained(ev)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: cb, userInfo: refcon) else {
            Stats.set("0tap", "全局监听：创建失败"); Log.diag("TAP 创建失败"); return
        }
        tap = t
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        Stats.set("0tap", "全局监听：已开启 ✓")
        Log.diag("TAP 已开启 AX=\(AXIsProcessTrusted()) listen=\(CGPreflightListenEventAccess())")
    }

    var lastGestureLog: TimeInterval = 0
    var touchDevices: [String: Int] = [:]

    func logGestureTouches(ty: Int, ev: CGEvent, now: TimeInterval) {
        guard let ns = NSEvent(cgEvent: ev) else { Log.diag("GESTURE type=\(ty) 无法转成 NSEvent"); return }
        let touches = ns.allTouches()
        let edge = touches.contains { [.began, .ended, .cancelled].contains($0.phase) }
        if !edge && now - lastGestureLog < 0.12 { return }
        lastGestureLog = now
        func ph(_ p: NSTouch.Phase) -> String {
            switch p { case .began: return "B"; case .moved: return "M"; case .stationary: return "S"; case .ended: return "E"; case .cancelled: return "C"; default: return "?" }
        }
        let parts = touches.sorted { "\($0.identity)" < "\($1.identity)" }.map { t -> String in
            let dev = t.device.map { "\(Unmanaged.passUnretained($0 as AnyObject).toOpaque())" } ?? "-"
            if t.type == .indirect {
                let n = t.normalizedPosition, sz = t.deviceSize
                touchDevices[dev] = Int(sz.width)
                return "\(ph(t.phase))(\(String(format: "%.3f,%.3f", n.x, n.y)) ind dev=\(dev) \(Int(sz.width))x\(Int(sz.height))\(t.isResting ? " rest" : ""))"
            }
            return "\(ph(t.phase))(direct dev=\(dev))"
        }
        Log.diag("GESTURE type=\(ty) ns=\(ns.type.rawValue) phase=\(ns.phase.rawValue) loc=\(fmt(ev.location)) n=\(touches.count) \(parts.joined(separator: " "))\(touches.isEmpty ? " RAW " + rawFields(ev) : "")")
    }

    /// 所有非零的 CGEvent 字段（含私有字段），用于找随航事件里有没有坐标、能否和触控板区分
    func rawFields(_ ev: CGEvent) -> String {
        var out: [String] = []
        for f in 0...255 {
            guard let field = CGEventField(rawValue: UInt32(f)) else { continue }
            let i = ev.getIntegerValueField(field), d = ev.getDoubleValueField(field)
            if i == 0 && d == 0 { continue }
            out.append(d == Double(i) ? "\(f)=\(i)" : "\(f)=\(i)/\(String(format: "%.3f", d))")
        }
        return out.joined(separator: " ")
    }

    func handleTap(type: CGEventType, ev: CGEvent) {
        let ty = type.rawValue
        if ty == CGEventType.tapDisabledByTimeout.rawValue || ty == CGEventType.tapDisabledByUserInput.rawValue {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            Log.diag("TAP 被禁用(\(ty))，已重新启用"); return
        }
        let now = ProcessInfo.processInfo.systemUptime
        // E6（macOS 26 随航）：手势类事件里是否带每根手指的数据
        if [18, 19, 20, 29, 30, 31, 37].contains(Int(ty)) { logGestureTouches(ty: Int(ty), ev: ev, now: now); return }
        // 随航三指手势可能被翻译成快捷键：只记带 ⌘/⌃/⌥ 的按键码，不记普通打字
        if ty == 10 {
            let fl = ev.flags
            if fl.contains(.maskCommand) || fl.contains(.maskControl) || fl.contains(.maskAlternate) {
                Log.diag("KEY 快捷键 keycode=\(ev.getIntegerValueField(.keyboardEventKeycode)) flags=0x\(String(fl.rawValue, radix: 16)) src=\(procName(ev.getIntegerValueField(.eventSourceUnixProcessID))) state=\(ev.getIntegerValueField(.eventSourceStateID))")
            }
            return
        }
        let isDrag = (ty == 6 || ty == 7 || ty == 27 || ty == 22)
        if isDrag && now - lastDragLog < 0.12 { return }
        if isDrag { lastDragLog = now }
        let src = ev.getIntegerValueField(.eventSourceUnixProcessID)
        let tgt = ev.getIntegerValueField(.eventTargetUnixProcessID)
        let win = ev.getIntegerValueField(CGEventField(rawValue: 91)!) // windowUnderMousePointer
        let win2 = ev.getIntegerValueField(CGEventField(rawValue: 92)!) // ...ThatCanHandleThisEvent
        var extra = ""
        if let ns = NSEvent(cgEvent: ev), [1, 2, 3, 4, 6, 7, 25, 26, 27].contains(Int(ty)) { extra = " nsSub=\(ns.subtype.rawValue)" }
        if ty == 22 { extra += " RAW " + rawFields(ev) }
        Log.diag("GLOBAL type=\(ty) loc=\(fmt(ev.location)) sub=\(ev.getIntegerValueField(.mouseEventSubtype)) click=\(ev.getIntegerValueField(.mouseEventClickState)) press=\(String(format: "%.2f", ev.getDoubleValueField(.mouseEventPressure))) src=\(src)[\(procName(src))] tgt=\(tgt)[\(procName(tgt))] win=\(win)/\(win2) state=\(ev.getIntegerValueField(.eventSourceStateID)) ud=\(ev.getIntegerValueField(.eventSourceUserData))\(extra)")
        if [1, 3].contains(Int(ty)) { Stats.set("1last", "最近全局按下：type=\(ty) 来源=\(procName(src)) 目标=\(procName(tgt))") }
    }
}

// MARK: - 自测：鼠标穿透时序（--selftest）
// 问题：触控层必须「接收鼠标」才能接住触摸。真鼠标点在触控层上时，
// 能否在全局事件 tap 回调里同步把触控层设为 ignoresMouseEvents，让这次点击落到下层窗口？
// 以及「先设穿透再发合成点击」需要多少延迟？

final class RecView: NSView {
    let name: String
    var events: [String] = []
    init(name: String, color: NSColor) { self.name = name; super.init(frame: .zero); wantsLayer = true; layer?.backgroundColor = color.cgColor }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { events.append("down") }
    override func mouseDragged(with e: NSEvent) { events.append("drag") }
    override func mouseUp(with e: NSEvent) { events.append("up") }
}

final class SelfTest: NSObject, NSApplicationDelegate {
    static let marker: Int64 = 0x7477_6e74  // 合成事件标记
    var target: LabPanel!, zone: LabPanel!
    var tv: RecView!, zv: RecView!
    var tap: CFMachPort?
    var disarmInTap = false
    var holdMode = false
    var held: [CGEvent] = []
    var holding = false
    var tapSawDownAt: TimeInterval = 0
    let rectCG = CGRect(x: 560, y: 420, width: 260, height: 160)
    var results: [String] = []
    var origCursor = CGPoint.zero

    func applicationDidFinishLaunching(_ n: Notification) {
        Log.diag("==================== SelfTest 启动 AX=\(AXIsProcessTrusted()) ====================")
        guard AXIsProcessTrusted() else { Log.diag("没有辅助功能权限，无法自测"); NSApp.terminate(nil); return }
        origCursor = ScreenGeometry.toCG(NSEvent.mouseLocation)
        target = makePanel(frameCG: rectCG, level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1))
        tv = RecView(name: "T", color: NSColor.systemTeal.withAlphaComponent(0.6)); target.contentView = tv
        target.ignoresMouseEvents = false
        target.orderFrontRegardless()
        zone = makePanel(frameCG: rectCG, level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2))
        zv = RecView(name: "Z", color: NSColor.systemPurple.withAlphaComponent(0.02)); zone.contentView = zv
        zone.ignoresMouseEvents = false
        zone.orderFrontRegardless()
        installTap()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.run() }
    }

    func installTap() {
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let cb: CGEventTapCallBack = { _, type, ev, refcon in
            let me = Unmanaged<SelfTest>.fromOpaque(refcon!).takeUnretainedValue()
            if ev.getIntegerValueField(.eventSourceUserData) == SelfTest.marker { return Unmanaged.passUnretained(ev) }
            if me.disarmInTap, type == .leftMouseDown, me.rectCG.contains(ev.location), !me.zone.ignoresMouseEvents {
                me.zone.ignoresMouseEvents = true
                CATransaction.flush()
                return Unmanaged.passUnretained(ev)
            }
            if me.holdMode {
                if type == .leftMouseDown, me.rectCG.contains(ev.location), !me.zone.ignoresMouseEvents {
                    // 截住：设穿透，等生效后按顺序重放
                    me.holding = true
                    me.held = [ev.copy()!]
                    me.zone.ignoresMouseEvents = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + me.replayDelay) { me.replay() }
                    return nil
                }
                if me.holding { me.held.append(ev.copy()!); return nil }
            }
            return Unmanaged.passUnretained(ev)
        }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: cb, userInfo: refcon)
        if let t = tap {
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            Log.diag("selftest: active tap OK")
        } else { Log.diag("selftest: active tap 创建失败") }
    }

    var replayDelay: Double = 0.05
    func replay() {
        for e in held { e.setIntegerValueField(.eventSourceUserData, value: SelfTest.marker); e.post(tap: .cghidEventTap) }
        Log.diag("selftest 重放 \(held.count) 个事件")
        held = []; holding = false
    }

    func post(_ type: CGEventType, _ p: CGPoint, marked: Bool, click: Int64 = 1) {
        let src = CGEventSource(stateID: .privateState)
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: click)
        if marked { e.setIntegerValueField(.eventSourceUserData, value: SelfTest.marker) }
        e.post(tap: .cghidEventTap)
    }

    func check(_ name: String, expect: String, after: Double = 0.35, next: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            let got = "Z=\(self.zv.events.joined(separator: ",")) T=\(self.tv.events.joined(separator: ","))"
            let pass = got == expect
            let line = "\(pass ? "✅" : "❌") \(name)：期望 [\(expect)] 实际 [\(got)]"
            self.results.append(line); Log.diag("selftest " + line)
            self.zv.events = []; self.tv.events = []
            next()
        }
    }

    // 依次执行的异步步骤
    var steps: [(@escaping () -> Void) -> Void] = []
    func runSteps() { guard !steps.isEmpty else { finish(); return }; let s = steps.removeFirst(); s { DispatchQueue.main.async { self.runSteps() } } }

    func clickResult(_ name: String, expect: String, _ done: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            let got = "Z=\(self.zv.events.joined(separator: ",")) T=\(self.tv.events.joined(separator: ","))"
            let line = "\(got == expect ? "✅" : "❌") \(name)：实际 [\(got)]"
            self.results.append(line); Log.diag("selftest " + line)
            self.zv.events = []; self.tv.events = []
            done()
        }
    }

    func setZone(ignore: Bool, flush: Bool) {
        zone.ignoresMouseEvents = ignore
        if flush { CATransaction.flush(); NSApp.windows.forEach { _ = $0.windowNumber } }
    }

    func run() {
        let c = CGPoint(x: rectCG.midX, y: rectCG.midY)
        // A. 穿透生效延迟：设 ignore=true 后等 d ms 再发合成点击
        for flush in [false, true] {
            for d in [0, 5, 10, 20, 35, 50, 80, 120, 200] {
                steps.append { done in
                    self.setZone(ignore: false, flush: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        self.setZone(ignore: true, flush: flush)
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(d) / 1000) {
                            self.post(.leftMouseDown, c, marked: true); self.post(.leftMouseUp, c, marked: true)
                            self.clickResult("A 穿透延迟 \(d)ms flush=\(flush)", expect: "Z= T=down,up", done)
                        }
                    }
                }
            }
        }
        // B. 恢复接收的生效延迟
        for d in [0, 10, 20, 50, 100] {
            steps.append { done in
                self.setZone(ignore: true, flush: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.setZone(ignore: false, flush: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(d) / 1000) {
                        self.post(.leftMouseDown, c, marked: true); self.post(.leftMouseUp, c, marked: true)
                        self.clickResult("B 恢复延迟 \(d)ms", expect: "Z=down,up T=", done)
                    }
                }
            }
        }
        // C. 截住-穿透-重放：tap 吞掉真鼠标按下，穿透生效后重放；真抬起 80ms 后到达
        steps.append { done in
            self.setZone(ignore: false, flush: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.holdMode = true
                self.post(.leftMouseDown, c, marked: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.post(.leftMouseUp, c, marked: false) }
                self.clickResult("C 截住重放（快速点击）", expect: "Z= T=down,up") { self.holdMode = false; done() }
            }
        }
        steps.append { done in
            self.setZone(ignore: false, flush: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.holdMode = true
                self.post(.leftMouseDown, c, marked: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    for i in 1...3 { self.post(.leftMouseDragged, CGPoint(x: c.x + CGFloat(i * 10), y: c.y), marked: false); usleep(20000) }
                    self.post(.leftMouseUp, CGPoint(x: c.x + 30, y: c.y), marked: false)
                }
                self.clickResult("C 截住重放（拖拽）", expect: "Z= T=down,drag,drag,drag,up") { self.holdMode = false; done() }
            }
        }
        steps.removeAll()
        for k in 1...5 {
            steps.append { done in
                self.setZone(ignore: false, flush: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    self.disarmInTap = true
                    self.post(.leftMouseDown, c, marked: false)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { self.post(.leftMouseUp, c, marked: false) }
                    self.clickResult("D tap内设穿透+flush 后直接放行 #\(k)", expect: "Z= T=down,up") { self.disarmInTap = false; done() }
                }
            }
        }
        runSteps()
    }

    func finish() {
        CGWarpMouseCursorPosition(origCursor)
        Log.diag("selftest 汇总：\n" + results.joined(separator: "\n"))
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--selftest") {
    let st = SelfTest()
    app.delegate = st
    app.run()
} else {
    let lab = Lab()
    app.delegate = lab
    app.run()
}
