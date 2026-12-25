// SystemActions.swift — 系统级动作：调度中心、切换桌面、锁屏、截屏、音量、深浅色……
// 约定：
// - perform 可能在任意线程调用。发送按键、启动应用、执行外部进程等耗时操作不会阻塞主线程：
//   若在主线程调用这些动作，会先做同步预检查（权限、快捷键是否启用），再转到后台执行并立即返回。
// - 组合键发送器 sendChord 采用本机实测有效的写法：privateState 事件源、完整修饰键生命周期、
//   方向键保留原生分类位、post 到 .cghidEventTap、后台串行队列发送。
import Cocoa
import ApplicationServices
import Darwin

enum SystemActions {

    // MARK: - 常量

    /// 虚拟键码（ANSI 布局）
    enum Key {
        static let command: CGKeyCode = 55
        static let shift: CGKeyCode = 56
        static let option: CGKeyCode = 58
        static let control: CGKeyCode = 59
        static let leftArrow: CGKeyCode = 123
        static let rightArrow: CGKeyCode = 124
        static let downArrow: CGKeyCode = 125
        static let upArrow: CGKeyCode = 126
        static let n: CGKeyCode = 45
        static let t: CGKeyCode = 17
        static let w: CGKeyCode = 13
        static let r: CGKeyCode = 15
        static let q: CGKeyCode = 12
        /// 数字 1…9
        static let digits: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    }

    /// AppleSymbolicHotKeys 编号（注意：79 = 向左，81 = 向右；80/82 是另一种变体，不要用）
    enum HotKeyID {
        static let moveLeftSpace = 79
        static let moveRightSpace = 81
        /// 「切换到桌面 N」= 118 + (N - 1)，系统只提供 1…16
        static func desktop(_ n: Int) -> Int { 118 + n - 1 }
    }

    static let accessibilityHint = "需要「辅助功能」权限：请到 系统设置 › 隐私与安全性 › 辅助功能 中允许 TapKite"
    static let missionControlShortcutPlace = "系统设置 › 键盘 › 键盘快捷键 › 调度中心"
    static let automationHint = "没有控制「System Events」的权限：请到 系统设置 › 隐私与安全性 › 自动化 中允许 TapKite 控制 System Events"

    /// 可以「按下」的修饰键及其键码（按下顺序：⌃ ⌥ ⇧ ⌘；松开时逆序）
    static let pressableModifiers: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskControl, Key.control), (.maskAlternate, Key.option), (.maskShift, Key.shift), (.maskCommand, Key.command),
    ]
    static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    // MARK: - 入口

    static func perform(_ action: SystemAction) -> ExecResult {
        if Thread.isMainThread && runsInBackgroundWhenCalledOnMain(action) {
            // 主线程不阻塞：先做能同步完成的预检查，再到后台执行
            if let failure = precheck(action) { return failure }
            workQueue.async {
                let r = performNow(action)
                Log.info("[系统动作] \(action.title)（后台）→ \(r.success ? "成功" : "失败")：\(r.message)")
            }
            return .ok("正在\(action.title)")
        }
        return performNow(action)
    }

    /// 在后台执行，completion 回到主线程（供手势等主线程调用方使用）
    static func performAsync(_ action: SystemAction, completion: ((ExecResult) -> Void)? = nil) {
        workQueue.async {
            let r = performNow(action)
            if let completion { DispatchQueue.main.async { completion(r) } }
        }
    }

    private static let workQueue = DispatchQueue(label: "tapkite.system-actions", qos: .userInitiated)

    /// 在主线程被调用时需要转后台的动作（音量走 AppleScript，本身就要求主线程且很快；Dock 通知也很快）
    private static func runsInBackgroundWhenCalledOnMain(_ action: SystemAction) -> Bool {
        switch action {
        case .volumeUp, .volumeDown, .mute, .unmute, .setVolume: return false
        case .missionControl, .appExpose, .showDesktop: return coreDockSend == nil
        default: return true
        }
    }

    /// 能同步判断的失败（权限、快捷键未启用）
    static func precheck(_ action: SystemAction) -> ExecResult? {
        switch action {
        case .spaceLeft, .spaceRight:
            if !AXIsProcessTrusted() { return .fail(accessibilityHint) }
            let id = action == .spaceLeft ? HotKeyID.moveLeftSpace : HotKeyID.moveRightSpace
            if resolvedHotKey(id) == nil { return .fail(spaceShortcutDisabledMessage(left: action == .spaceLeft)) }
        case .space(let n):
            if n < 1 { return .fail("桌面编号要从 1 开始") }
            if !AXIsProcessTrusted() { return .fail(accessibilityHint) }
        case .lockScreen:
            if lockScreenImmediate == nil && !AXIsProcessTrusted() { return .fail(accessibilityHint) }
        default: break
        }
        return nil
    }

    private static func performNow(_ action: SystemAction) -> ExecResult {
        switch action {
        case .missionControl:
            // 与切换桌面同一套已实测可靠的方式：模拟系统快捷键；Dock 私有通知在 macOS 27 上不可靠，仅作兜底
            if let r = viaHotKey(32, done: "已打开调度中心") { return r }
            return dockOrApp("com.apple.expose.awake", fallbackApps: ["/System/Applications/Mission Control.app"], done: "已打开调度中心")
        case .appExpose:
            if let r = viaHotKey(33, done: "已显示当前应用的所有窗口") { return r }
            if postDockNotification("com.apple.expose.front.awake") { return .ok("已显示当前应用的所有窗口") }
            return .fail("无法打开应用窗口视图（系统没有提供 CoreDockSendNotification）")
        case .showDesktop:
            if postDockNotification("com.apple.showdesktop.awake") { return .ok("已显示桌面") }
            return .fail("无法显示桌面（系统没有提供 CoreDockSendNotification）")
        case .launchpad:
            return openLaunchpad()
        case .spaceLeft:
            return switchSpace(left: true)
        case .spaceRight:
            return switchSpace(left: false)
        case .space(let n):
            return switchToDesktop(n)
        case .lockScreen:
            return lockScreen()
        case .screenshot:
            return openApp(at: "/System/Applications/Utilities/Screenshot.app", name: "截屏", done: "已打开截屏工具")
        case .sleepDisplay:
            guard let r = runProcess("/usr/bin/pmset", ["displaysleepnow"], timeout: 5) else { return .fail("无法运行 pmset") }
            return r.status == 0 ? .ok("已关闭显示器") : .fail("关闭显示器失败：\(r.err.isEmpty ? "pmset 返回 \(r.status)" : r.err)")
        case .volumeUp, .volumeDown, .mute, .unmute, .setVolume:
            return volume(action)
        case .darkMode(let on):
            return setDarkMode(on)
        }
    }

    // MARK: - 组合键发送器

    /// 按键序列中的一步（纯数据，便于测试）
    struct KeyStep: Equatable {
        let keyCode: CGKeyCode
        let isDown: Bool
        let isModifier: Bool
        /// 在事件原生标志之上要「或」上的标志（修饰键状态 + 方向键等的原生分类位）
        let flags: CGEventFlags
        /// 发送本事件后等待的秒数
        let delayAfter: TimeInterval
    }

    enum ChordOutcome: Equatable {
        case sent
        case notTrusted
        case modifiersHeld(CGEventFlags)
        case eventCreationFailed

        var message: String {
            switch self {
            case .sent: return "已发送"
            case .notTrusted: return SystemActions.accessibilityHint
            case .modifiersHeld(let f): return "检测到你正按着 \(SystemActions.modifierSymbols(f)) 键，为避免误触已取消，请松开后再说一次"
            case .eventCreationFailed: return "无法构造键盘事件"
            }
        }
    }

    /// 某些键在硬件层面自带的分类位：方向键 = 数字小键盘 + Fn；Home/End/翻页/F 键等 = Fn
    static func nativeFlags(for keyCode: CGKeyCode) -> CGEventFlags {
        switch keyCode {
        case 123...126:
            return [.maskNumericPad, .maskSecondaryFn]
        case 114, 115, 116, 117, 119, 121,                                  // Help/Home/PgUp/⌦/End/PgDn
             122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,        // F1–F12
             105, 107, 113, 106, 64, 79, 80, 90:                            // F13–F20
            return [.maskSecondaryFn]
        default:
            return []
        }
    }

    /// 构造完整的组合键序列：修饰键依次按下 → 主键按下（等 100ms）→ 主键抬起 → 修饰键逆序抬起，其余间隔 50ms。
    /// flags 中不能「按下」的位（Fn、数字小键盘等）只或到主键事件上。
    static func chordPlan(keyCode: CGKeyCode, flags: CGEventFlags) -> [KeyStep] {
        let mods = pressableModifiers.filter { flags.contains($0.flag) }
        let extra = flags.subtracting(modifierMask)
        var steps: [KeyStep] = []
        var held: CGEventFlags = []
        for m in mods {
            held.insert(m.flag)
            steps.append(KeyStep(keyCode: m.keyCode, isDown: true, isModifier: true, flags: held, delayAfter: 0.05))
        }
        let mainFlags = held.union(extra).union(nativeFlags(for: keyCode))
        steps.append(KeyStep(keyCode: keyCode, isDown: true, isModifier: false, flags: mainFlags, delayAfter: 0.10))
        steps.append(KeyStep(keyCode: keyCode, isDown: false, isModifier: false, flags: mainFlags, delayAfter: mods.isEmpty ? 0 : 0.05))
        for (i, m) in mods.reversed().enumerated() {
            held.remove(m.flag)
            steps.append(KeyStep(keyCode: m.keyCode, isDown: false, isModifier: true, flags: held,
                                 delayAfter: i == mods.count - 1 ? 0 : 0.05))
        }
        return steps
    }

    /// 把序列变成 CGEvent（只构造，不发送）。事件原生标志会保留，再或上 step.flags。
    static func makeEvents(_ plan: [KeyStep], source: CGEventSource?) -> [CGEvent]? {
        var events: [CGEvent] = []
        for s in plan {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: s.keyCode, keyDown: s.isDown) else { return nil }
            e.flags = e.flags.union(s.flags)
            events.append(e)
        }
        return events
    }

    /// 组合键发送器（供 WindowManager 复用）：完整修饰键生命周期，后台串行发送，同步等待完成。
    /// 在主线程调用时不阻塞：预检查通过后异步发送并返回 true。
    @discardableResult
    static func sendChord(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        sendChordResult(keyCode: keyCode, flags: flags) == .sent
    }

    static func sendChordResult(keyCode: CGKeyCode, flags: CGEventFlags) -> ChordOutcome {
        guard AXIsProcessTrusted() else { return .notTrusted }
        let heldNow = CGEventSource.flagsState(.hidSystemState).intersection(modifierMask)
        if !heldNow.isEmpty { return .modifiersHeld(heldNow) }
        let plan = chordPlan(keyCode: keyCode, flags: flags)
        if DispatchQueue.getSpecific(key: keyQueueMarker) == true { return postPlan(plan) }
        if Thread.isMainThread {
            keyQueue.async {
                let r = postPlan(plan)
                if r != .sent { Log.info("[按键] 主线程发起的组合键未发送：\(r.message)") }
            }
            return .sent
        }
        return keyQueue.sync { postPlan(plan) }
    }

    private static let keyQueueMarker = DispatchSpecificKey<Bool>()
    private static let keyQueue: DispatchQueue = {
        let q = DispatchQueue(label: "tapkite.key-chords", qos: .userInteractive)
        q.setSpecific(key: keyQueueMarker, value: true)
        return q
    }()

    /// 在 keyQueue 上执行：发送前再确认一次用户没有按着修饰键；发送后轮询直到修饰键状态清零（最多约 200ms）
    private static func postPlan(_ plan: [KeyStep]) -> ChordOutcome {
        let heldNow = CGEventSource.flagsState(.hidSystemState).intersection(modifierMask)
        if !heldNow.isEmpty { return .modifiersHeld(heldNow) }
        guard let source = CGEventSource(stateID: .privateState),
              let events = makeEvents(plan, source: source) else { return .eventCreationFailed }
        for (e, step) in zip(events, plan) {
            e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)   // 标记为本工具合成，键盘检测会忽略
            e.post(tap: .cghidEventTap)
            if step.delayAfter > 0 { Thread.sleep(forTimeInterval: step.delayAfter) }
        }
        let pressed = plan.reduce(CGEventFlags()) { $0.union($1.flags) }.intersection(modifierMask)
        if !pressed.isEmpty {
            let deadline = Date().addingTimeInterval(0.2)
            while Date() < deadline {
                let hid = CGEventSource.flagsState(.hidSystemState).intersection(pressed)
                let session = CGEventSource.flagsState(.combinedSessionState).intersection(pressed)
                if hid.isEmpty && session.isEmpty { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        return .sent
    }

    static func modifierSymbols(_ f: CGEventFlags) -> String {
        var s = ""
        if f.contains(.maskControl) { s += "⌃" }
        if f.contains(.maskAlternate) { s += "⌥" }
        if f.contains(.maskShift) { s += "⇧" }
        if f.contains(.maskCommand) { s += "⌘" }
        return s.isEmpty ? "修饰" : s
    }

    // MARK: - 符号快捷键（AppleSymbolicHotKeys）

    /// 读取符号快捷键：enabled；若有 value.parameters = [ascii, keycode, modifierFlags] 则返回自定义键码与修饰
    static func symbolicHotKey(_ id: Int) -> (enabled: Bool, keyCode: CGKeyCode?, flags: CGEventFlags?) {
        parseSymbolicHotKey(id, in: readSymbolicHotKeys())
    }

    static func readSymbolicHotKeys() -> NSDictionary? {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)   // 避免读到本进程缓存的旧值
        return CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? NSDictionary
    }

    /// 系统默认值（条目缺失时使用）：79/81 默认启用 ⌃←/⌃→；118… 默认禁用 ⌃1…⌃9
    static func defaultSymbolicHotKey(_ id: Int) -> (enabled: Bool, keyCode: CGKeyCode, flags: CGEventFlags)? {
        switch id {
        case HotKeyID.moveLeftSpace: return (true, Key.leftArrow, .maskControl)
        case HotKeyID.moveRightSpace: return (true, Key.rightArrow, .maskControl)
        case 32: return (true, 126, .maskControl)   // 调度中心 ⌃↑
        case 33: return (true, 125, .maskControl)   // 应用程序窗口 ⌃↓
        case 118...126: return (false, Key.digits[id - 118], .maskControl)
        default: return nil
        }
    }

    /// 纯函数：从 AppleSymbolicHotKeys 字典解析某个条目（便于用伪造字典测试）
    static func parseSymbolicHotKey(_ id: Int, in hotkeys: NSDictionary?) -> (enabled: Bool, keyCode: CGKeyCode?, flags: CGEventFlags?) {
        let entryAny = hotkeys?[String(id)] ?? hotkeys?[NSNumber(value: id)]
        guard let entry = entryAny as? NSDictionary else {
            return (defaultSymbolicHotKey(id)?.enabled ?? false, nil, nil)
        }
        var enabled = boolValue(entry["enabled"]) ?? (defaultSymbolicHotKey(id)?.enabled ?? false)
        var keyCode: CGKeyCode?
        var flags: CGEventFlags?
        if let value = entry["value"] as? NSDictionary, let params = value["parameters"] as? NSArray, params.count >= 3,
           let kc = intValue(params[1]), let mods = intValue(params[2]) {
            if kc == 0xFFFF || kc < 0 {
                enabled = false            // 快捷键被清空（未分配按键）
            } else {
                keyCode = CGKeyCode(truncatingIfNeeded: kc)
                flags = CGEventFlags(rawValue: UInt64(truncatingIfNeeded: max(mods, 0)))
            }
        }
        return (enabled, keyCode, flags)
    }

    /// 启用时返回实际要发送的键码与修饰（自定义优先，其次系统默认）；被禁用或无法确定按键时返回 nil
    static func resolvedHotKey(_ id: Int, in hotkeys: NSDictionary?) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        let hk = parseSymbolicHotKey(id, in: hotkeys)
        guard hk.enabled else { return nil }
        let def = defaultSymbolicHotKey(id)
        guard let kc = hk.keyCode ?? def?.keyCode else { return nil }
        return (kc, hk.flags ?? def?.flags ?? [])
    }

    static func resolvedHotKey(_ id: Int) -> (keyCode: CGKeyCode, flags: CGEventFlags)? {
        resolvedHotKey(id, in: readSymbolicHotKeys())
    }

    private static func intValue(_ v: Any?) -> Int? {
        switch v {
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s)
        default: return nil
        }
    }

    private static func boolValue(_ v: Any?) -> Bool? {
        switch v {
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["1", "true", "yes"].contains(s.lowercased())
        default: return nil
        }
    }

    // MARK: - 桌面（Spaces）

    /// 当前显示器上的空间排列（含全屏应用空间；type 0 为普通桌面）
    struct SpaceLayout: Equatable {
        let ids: [UInt64]
        let types: [Int]
        let currentIndex: Int

        /// 普通桌面在 ids 中的下标（第 N 个桌面 = desktopIndices[N-1]）
        var desktopIndices: [Int] { types.indices.filter { types[$0] == 0 } }
        var desktopCount: Int { desktopIndices.count }
        /// 当前是第几个普通桌面（1 起；当前处于全屏空间时为 nil）
        var currentDesktopNumber: Int? { desktopIndices.firstIndex(of: currentIndex).map { $0 + 1 } }

        /// 切到第 n 个普通桌面需要的 ⌃←/⌃→ 次数（负数向左）；该桌面不存在返回 nil
        func steps(toDesktop n: Int) -> Int? {
            let d = desktopIndices
            guard n >= 1, n <= d.count else { return nil }
            return d[n - 1] - currentIndex
        }
    }

    /// 纯函数：解析 CGSCopyManagedDisplaySpaces 的返回值。优先选包含 activeSpace 的显示器。
    static func parseSpaces(_ displays: NSArray?, activeSpace: UInt64) -> SpaceLayout? {
        guard let displays = displays as? [NSDictionary], !displays.isEmpty else { return nil }
        func spaceID(_ d: NSDictionary?) -> UInt64? {
            guard let d else { return nil }
            if let n = d["ManagedSpaceID"] as? NSNumber { return n.uint64Value }
            if let n = d["id64"] as? NSNumber { return n.uint64Value }
            return nil
        }
        func layout(of display: NSDictionary) -> (ids: [UInt64], types: [Int], current: UInt64?) {
            let spaces = (display["Spaces"] as? [NSDictionary]) ?? []
            var ids: [UInt64] = [], types: [Int] = []
            for s in spaces {
                guard let id = spaceID(s) else { continue }
                ids.append(id)
                types.append((s["type"] as? NSNumber)?.intValue ?? 0)
            }
            return (ids, types, spaceID(display["Current Space"] as? NSDictionary))
        }
        let all = displays.map(layout(of:))
        let chosen = all.first { $0.ids.contains(activeSpace) }
            ?? all.first { $0.current == activeSpace }
            ?? all.first { !$0.ids.isEmpty }
        guard let c = chosen, !c.ids.isEmpty else { return nil }
        let idx = c.ids.firstIndex(of: activeSpace) ?? c.current.flatMap { c.ids.firstIndex(of: $0) }
        guard let i = idx else { return nil }
        return SpaceLayout(ids: c.ids, types: c.types, currentIndex: i)
    }

    /// 读取当前桌面排列（私有只读接口；取不到返回 nil）
    static func currentSpaceLayout() -> SpaceLayout? {
        guard let mainConn = cgsMainConnection, let active = cgsGetActiveSpace, let copy = cgsCopyManagedDisplaySpaces else { return nil }
        let cid = mainConn()
        let activeID = active(cid)
        guard let arr = copy(cid)?.takeRetainedValue() else { return nil }
        return parseSpaces(arr as NSArray, activeSpace: activeID)
    }

    private static func activeSpaceID() -> UInt64? {
        guard let mainConn = cgsMainConnection, let active = cgsGetActiveSpace else { return nil }
        return active(mainConn())
    }

    static func spaceShortcutDisabledMessage(left: Bool) -> String {
        "系统快捷键「\(left ? "向左" : "向右")移动一个空间」没有启用，请到 \(missionControlShortcutPlace) 中开启"
    }

    private static func switchSpace(left: Bool) -> ExecResult {
        guard AXIsProcessTrusted() else { return .fail(accessibilityHint) }
        guard let hk = resolvedHotKey(left ? HotKeyID.moveLeftSpace : HotKeyID.moveRightSpace) else {
            return .fail(spaceShortcutDisabledMessage(left: left))
        }
        if let layout = currentSpaceLayout() {
            if left && layout.currentIndex == 0 { return .fail("已经是最左边的桌面了") }
            if !left && layout.currentIndex == layout.ids.count - 1 { return .fail("已经是最右边的桌面了") }
        }
        let r = sendChordResult(keyCode: hk.keyCode, flags: hk.flags)
        return r == .sent ? .ok(left ? "已切换到左边的桌面" : "已切换到右边的桌面") : .fail(r.message)
    }

    private static func switchToDesktop(_ n: Int) -> ExecResult {
        guard n >= 1 else { return .fail("桌面编号要从 1 开始") }
        guard AXIsProcessTrusted() else { return .fail(accessibilityHint) }
        let layout = currentSpaceLayout()
        if let l = layout {
            if n > l.desktopCount { return .fail("现在只有 \(l.desktopCount) 个桌面，没有桌面 \(n)") }
            if l.currentDesktopNumber == n { return .ok("已经在桌面 \(n) 了") }
        }
        // 1) 系统「切换到桌面 N」快捷键已启用 → 直接发送
        if n <= 16, let hk = resolvedHotKey(HotKeyID.desktop(n)) {
            let r = sendChordResult(keyCode: hk.keyCode, flags: hk.flags)
            return r == .sent ? .ok("已切换到桌面 \(n)") : .fail(r.message)
        }
        // 2) 回退：算出需要几次 ⌃←/⌃→，逐次发送（间隔约 350ms）
        guard let l = layout, let delta = l.steps(toDesktop: n) else {
            return .fail("无法确定当前是第几个桌面。可以到 \(missionControlShortcutPlace) 中开启「切换到桌面 \(n)」后再试")
        }
        let left = delta < 0
        guard let hk = resolvedHotKey(left ? HotKeyID.moveLeftSpace : HotKeyID.moveRightSpace) else {
            return .fail("「切换到桌面 \(n)」和「\(left ? "向左" : "向右")移动一个空间」快捷键都没有启用，请到 \(missionControlShortcutPlace) 中开启")
        }
        for i in 0..<abs(delta) {
            if i > 0 { Thread.sleep(forTimeInterval: 0.35) }
            let r = sendChordResult(keyCode: hk.keyCode, flags: hk.flags)
            if r != .sent { return .fail(i == 0 ? r.message : "切换到一半被中断：\(r.message)") }
        }
        // 轻量确认：等动画结束后看看当前空间是不是目标
        let targetID = l.ids[l.desktopIndices[n - 1]]
        let deadline = Date().addingTimeInterval(1.0)
        while Date() < deadline {
            if activeSpaceID() == targetID { return .ok("已切换到桌面 \(n)") }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return .ok("已尝试切换到桌面 \(n)（系统可能还在播放切换动画）")
    }

    // MARK: - 私有符号（全部 dlsym 获取，取不到就走回退）

    private typealias CoreDockSendFn = @convention(c) (CFString, Int32) -> Void
    private typealias CGSMainConnFn = @convention(c) () -> Int32
    private typealias CGSActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias CGSCopySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias LockFn = @convention(c) () -> Int32

    private static func symbol<T>(_ name: String, in handle: UnsafeMutableRawPointer? = UnsafeMutableRawPointer(bitPattern: -2), as: T.Type) -> T? {
        guard let p = dlsym(handle, name) else { return nil }   // bitPattern -2 = RTLD_DEFAULT
        return unsafeBitCast(p, to: T.self)
    }

    private static let coreDockSend: CoreDockSendFn? = symbol("CoreDockSendNotification", as: CoreDockSendFn.self)
    private static let cgsMainConnection: CGSMainConnFn? = symbol("CGSMainConnectionID", as: CGSMainConnFn.self)
    private static let cgsGetActiveSpace: CGSActiveSpaceFn? = symbol("CGSGetActiveSpace", as: CGSActiveSpaceFn.self)
    private static let cgsCopyManagedDisplaySpaces: CGSCopySpacesFn? = symbol("CGSCopyManagedDisplaySpaces", as: CGSCopySpacesFn.self)
    private static let lockScreenImmediate: LockFn? = {
        if let f = symbol("SACLockScreenImmediate", as: LockFn.self) { return f }
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else { return nil }
        return symbol("SACLockScreenImmediate", in: h, as: LockFn.self)
    }()

    // MARK: - Dock / 启动台 / 锁屏

    private static func postDockNotification(_ name: String) -> Bool {
        guard let fn = coreDockSend else { return false }
        fn(name as CFString, 0)
        return true
    }

    /// 通过系统符号快捷键触发（快捷键被禁用或无权限时返回 nil，交给后续兜底）
    private static func viaHotKey(_ id: Int, done: String) -> ExecResult? {
        guard AXIsProcessTrusted(), let hk = resolvedHotKey(id) else { return nil }
        return sendChordResult(keyCode: hk.keyCode, flags: hk.flags) == .sent ? .ok(done) : nil
    }

    private static func dockOrApp(_ notification: String, fallbackApps: [String], done: String) -> ExecResult {
        if postDockNotification(notification) { return .ok(done) }
        guard let path = fallbackApps.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return .fail("系统没有提供可用的调用方式")
        }
        return openApp(at: path, name: (path as NSString).lastPathComponent, done: done)
    }

    /// macOS 26 起启动台被「应用程序」(Apps.app) 取代，Dock 的 launchpad 通知大概率已失效，所以优先打开 Apps.app
    private static func openLaunchpad() -> ExecResult {
        let apps = "/System/Applications/Apps.app"
        if FileManager.default.fileExists(atPath: apps) { return openApp(at: apps, name: "应用程序", done: "已打开应用程序") }
        if postDockNotification("com.apple.launchpad.toggle") { return .ok("已打开启动台") }
        let launchpad = "/System/Applications/Launchpad.app"
        if FileManager.default.fileExists(atPath: launchpad) { return openApp(at: launchpad, name: "启动台", done: "已打开启动台") }
        return .fail("没有找到启动台")
    }

    private static func lockScreen() -> ExecResult {
        if let lock = lockScreenImmediate {
            _ = lock()
            return .ok("已锁定屏幕")
        }
        let r = sendChordResult(keyCode: Key.q, flags: [.maskControl, .maskCommand])
        return r == .sent ? .ok("已锁定屏幕") : .fail(r.message)
    }

    // MARK: - 启动应用 / 外部进程

    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ v: T) { value = v }
    }

    /// 用 NSWorkspace 启动（或对已运行的应用发送「重新打开」）。非主线程时同步等待回调，最多 timeout 秒；主线程上不等待。
    static func launchApp(at url: URL, activate: Bool = true, timeout: TimeInterval = 5) -> (app: NSRunningApplication?, error: Error?, timedOut: Bool) {
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = activate
        if Thread.isMainThread {
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
                if let err { Log.info("[启动] \(url.lastPathComponent) 失败：\(err.localizedDescription)") }
            }
            return (nil, nil, false)
        }
        let sem = DispatchSemaphore(value: 0)
        let box = Box<(NSRunningApplication?, Error?)>((nil, nil))
        let lock = NSLock()
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, err in
            lock.lock(); box.value = (app, err); lock.unlock()
            sem.signal()
        }
        let timedOut = sem.wait(timeout: .now() + timeout) == .timedOut
        lock.lock(); defer { lock.unlock() }
        return (box.value.0, box.value.1, timedOut)
    }

    private static func openApp(at path: String, name: String, done: String) -> ExecResult {
        guard FileManager.default.fileExists(atPath: path) else { return .fail("没有找到「\(name)」") }
        let r = launchApp(at: URL(fileURLWithPath: path))
        if let e = r.error { return .fail("打开「\(name)」失败：\(e.localizedDescription)") }
        return .ok(done)
    }

    /// 运行外部程序并收集输出；超时会终止进程
    static func runProcess(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, out: String, err: String, timedOut: Bool)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let sem = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sem.signal() }
        do { try p.run() } catch {
            Log.info("[进程] 无法运行 \(path)：\(error.localizedDescription)")
            return nil
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return (-1, "", "超时", true)
        }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (p.terminationStatus, out.trimmingCharacters(in: .whitespacesAndNewlines),
                err.trimmingCharacters(in: .whitespacesAndNewlines), false)
    }

    // MARK: - 音量（NSAppleScript + Standard Additions，不需要自动化权限）

    /// 纯函数：各音量动作对应的脚本。脚本返回当前音量；-1 表示当前输出设备不支持调节音量。
    static func volumeScript(for action: SystemAction) -> String? {
        let guardMissing = "set v to output volume of (get volume settings)\nif v is missing value then return -1\n"
        let readBack = "return output volume of (get volume settings)"
        switch action {
        case .volumeUp:
            return guardMissing + "set v to v + 10\nif v > 100 then set v to 100\nset volume output volume v\nset volume output muted false\n" + readBack
        case .volumeDown:
            return guardMissing + "set v to v - 10\nif v < 0 then set v to 0\nset volume output volume v\n" + readBack
        case .mute:
            return "set volume output muted true\nreturn 0"
        case .unmute:
            return guardMissing + "set volume output muted false\n" + readBack
        case .setVolume(let x):
            let v = min(max(x, 0), 100)
            return guardMissing + "set volume output volume \(v)\n" + (v > 0 ? "set volume output muted false\n" : "") + readBack
        default:
            return nil
        }
    }

    private static func volume(_ action: SystemAction) -> ExecResult {
        guard let script = volumeScript(for: action) else { return .fail("不支持的音量操作") }
        let (value, error) = runAppleScriptReturningInt(script)
        if let error { return .fail("调节音量失败：\(error)") }
        if action == .mute { return .ok("已静音") }
        guard let v = value else { return .fail("调节音量失败：没有拿到当前音量") }
        if v < 0 { return .fail("当前输出设备不支持调节音量") }
        switch action {
        case .unmute: return .ok("已取消静音，当前音量 \(v)%")
        default: return .ok("音量已调到 \(v)%")
        }
    }

    /// NSAppleScript 只能在主线程使用：非主线程时同步切到主线程执行（脚本本身很快）
    private static func runAppleScriptReturningInt(_ source: String) -> (Int?, String?) {
        let body: @MainActor () -> (Int?, String?) = {
            guard let script = NSAppleScript(source: source) else { return (nil, "脚本无效") }
            var err: NSDictionary?
            let desc = script.executeAndReturnError(&err)
            if let err {
                let msg = (err[NSAppleScript.errorMessage] as? String) ?? "未知错误"
                let num = (err[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
                return (nil, "\(msg)（\(num)）")
            }
            return (Int(desc.int32Value), nil)
        }
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    // MARK: - 深浅色（System Events，首次会弹自动化授权）

    /// 纯函数：深浅色脚本（nil = 切换），脚本返回切换后的 dark mode 值
    static func darkModeScriptLines(_ on: Bool?) -> [String] {
        let value = on.map { $0 ? "true" : "false" } ?? "not dark mode"
        return [
            "tell application \"System Events\"",
            "tell appearance preferences",
            "set dark mode to \(value)",
            "return dark mode",
            "end tell",
            "end tell",
        ]
    }

    /// 用 osascript 子进程执行：首次的自动化授权弹窗会让 Apple Event 一直阻塞到用户点选，
    /// 放在子进程 + 后台线程里就不会卡住主线程（NSAppleScript 只能在主线程用）。
    private static func setDarkMode(_ on: Bool?) -> ExecResult {
        let args = darkModeScriptLines(on).flatMap { ["-e", $0] }
        guard let r = runProcess("/usr/bin/osascript", args, timeout: 60) else { return .fail("无法运行 osascript") }
        if r.timedOut { return .fail("等待「自动化」授权超时。\(automationHint)") }
        if r.status != 0 {
            if r.err.contains("-1743") || r.err.contains("-1744") || r.err.localizedCaseInsensitiveContains("not authorized")
                || r.err.contains("不允许") || r.err.contains("未获得授权") {
                return .fail(automationHint)
            }
            return .fail("切换外观失败：\(r.err.isEmpty ? "osascript 返回 \(r.status)" : r.err)")
        }
        switch r.out.lowercased() {
        case "true": return .ok("已切换到深色模式")
        case "false": return .ok("已切换到浅色模式")
        default: return .ok(on.map { $0 ? "已切换到深色模式" : "已切换到浅色模式" } ?? "已切换深浅色")
        }
    }
}
