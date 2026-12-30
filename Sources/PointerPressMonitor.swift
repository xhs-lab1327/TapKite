// PointerPressMonitor.swift — 指针长按（Apple Pencil / 触控板 / 鼠标）：扣住或旁听按下，按住不动就接管，不是长按的交还应用
// 多久、多远算什么在 PressRules（TouchGestureRules.swift）；监听线程那一头在 PointerGate.swift
//
// macOS 26 的随航不再把手指位置交给应用，但 Apple Pencil 仍是普通鼠标事件（子类型 1，带压力）。
// 主动 tap 先扣住左键按下：很快抬起 → 原样补发点击；移动 → 补发按下与途经的拖动；
// 按住不动到长按时长 → 本工具接管直到抬起（桌面 / 标题栏说话、输入框语音输入、点一下再按住 = AI）。
// 右键（触控板双指按下、鼠标右键）按住不动 = AI；很快松开照常右键。
// 只扣住「长按会有事可做」的按下：菜单、程序坞、本工具自己的界面等一律直接放行。
// 窗口内容区的按下也不扣（只有长按在输入框上才有事做）：直接交给应用，点文件、拖动、选字都和没装本工具一样跟手；
// 按住不动到长按时长、手下是输入框才接管说话，松手时替应用补上抬起（就是在那儿点了一下，光标落在按下处）。
// 例外：输入框里选着字、按在这个输入框上时照旧扣住（contentPressNeedsHold），长按选中的字是要说话替换它。
// 以前内容区也扣住，按下要等抬起才补发，访达里点文件没有即时反馈（再丢了压力事件，要等下一次点击才有反应）。
import Cocoa

final class PointerPressMonitor {
    private unowned let layer: TouchLayer
    init(layer: TouchLayer) { self.layer = layer }

    enum PointerSource: String {
        case pencil = "Apple Pencil", trackpad = "触控板", mouse = "鼠标"
        init(subtype: Int64) {
            switch subtype {
            case 1: self = .pencil      // tabletPoint：随航 Apple Pencil、数位板
            case 3: self = .trackpad    // touch：触控板轻点 / 按压
            default: self = .mouse
            }
        }
        var enabled: Bool {
            switch self {
            case .pencil: return Settings.shared.pencilLongPress
            case .trackpad: return Settings.shared.trackpadLongPress
            case .mouse: return Settings.shared.mouseLongPress
            }
        }
    }

    private enum PressAction { case voice(VoiceContext), textField, ai }

    private struct PointerPress {
        // watching：按下没扣住、已经交给应用（窗口内容区的普通点按），只在旁边看是不是按住不动的长按
        // discarded：取消了，余下的拖动与抬起都吞掉、不交还
        enum Phase { case pending, watching, owned, passing, discarded }
        let id: Int
        let source: PointerSource
        let right: Bool             // 右键：按住 = AI
        let start: CGPoint
        let hit: PointerHit
        let ai: Bool
        var events: [CGEvent]       // 扣住的按下、压力、拖动（及已发生的抬起），交还时按原顺序补发
        var phase: Phase = .pending
        /// 按下没扣住、应用已经收到（watching 起头的）：交还时不补发按下；接管说话后，松手时替应用补一个抬起
        var downDelivered = false
        var started = false         // 已开始语音 / AI 会话
        var probing = false         // 已交给输入框探测，等结果
        var ended = false           // 抬起已发生（在 events 末尾）
        var ownedAt: TimeInterval = 0
        var buttonSeen = false      // 轮询看到过硬件按键按着（触控板、鼠标）：松手能可靠发现
        var fingers: Set<TrackpadContacts.Finger> = []   // 触控板：接管时碰着板的手指
        var heldByFinger = false    // 触控板按键已弹起、手指还在板上：接着听，抬手或滑开才结束
        var heldAt = CGPoint.zero   // 按键弹起那一刻的指针位置：之后手指滑开去点别处也算松手
        var downStamp: CGEventTimestamp = 0   // 按下事件的时间戳：之后出现的抬起（哪怕没经过本 tap）都属于这一次
        var reach: CGFloat = 0      // 按下之后离按下处最远挪到过多远
        var button: Int64 { right ? 1 : 0 }

        /// 扣下一个事件，交还时补发。触控板的压力事件也要扣下、按原顺序补发：只补发按下和抬起、丢掉中间的压力，
        /// 访达文件列表里靠压力推进的「用力点按」手势识别器会一直等着，再点一下才有反应。
        /// 按住说话几十秒能攒下几千个压力事件：扣下的超过 holdLimit 个以后，连续的压力事件只留最后一个。
        /// （不能借 NSEvent 看压力级别来合并：压力类型的事件转 NSEvent 会抛异常，在 tap 回调里就是闪退）
        mutating func hold(_ ev: CGEvent) {
            let c = ev.copy() ?? ev
            if events.count >= Self.holdLimit, ev.type.rawValue == 34, let last = events.last, last.type.rawValue == 34 {
                events[events.count - 1] = c
            } else {
                events.append(c)
            }
        }
        static let holdLimit = 600
    }
    var pressTap: CFMachPort?
    private var pressTapFailed = false
    /// 测试用（调试钩子 hwpid）：把这个进程合成的鼠标事件当成真实硬件事件；-1 = 关闭
    var debugHardwarePid: pid_t = -1
    /// 真实硬件事件（来源进程 0）；调试时也接受指定测试进程合成的事件
    private func isHardwareEvent(_ ev: CGEvent) -> Bool {
        let pid = ev.getIntegerValueField(.eventSourceUnixProcessID)
        return pid == 0 || (debugHardwarePid > 0 && pid == Int64(debugHardwarePid) && UserDefaults.standard.bool(forKey: "debugHooks"))
    }
    /// 主动 tap 在自己的线程上回话，状态都在主线程（见 PointerGate.swift）
    private let gate = PointerGate()
    private var pressStored: PointerPress?
    /// 眼下这次按下。每次改动都公布给监听线程；主线程没空时它可能已经替我们交还了扣着的按下，读的时候先对上
    private var press: PointerPress? {
        get {
            if let pr = pressStored, pr.phase == .pending, gate.isTaken(pr.id) { settleTaken() }
            return pressStored
        }
        set {
            pressStored = newValue
            var p = PointerGate.Press()
            if let pr = newValue {
                p.id = pr.id
                p.button = pr.button
                p.byFinger = pr.heldByFinger
                switch pr.phase {
                case .pending: p.route = .pending; p.events = pr.events
                case .watching, .passing: p.route = .flowing
                case .owned, .discarded: p.route = .held
                }
            }
            gate.publish(p)
        }
    }
    /// 监听线程已经把扣着的按下补发给了应用：这里只记成「应用自己收着」，不再发第二遍
    private func settleTaken() {
        guard var pr = pressStored else { return }
        // 抬起也已经由它发了：这次到此为止。留着的话，下一次按下会以为没收到抬起，又给应用补一个
        if pr.ended { press = nil; return }
        pr.events = []
        pr.phase = .passing
        pr.downDelivered = true
        press = pr
    }
    private var pressSeq = 0
    /// 被动监听按真实投递顺序看到的每个键的最后状态（含本工具补发的、本 tap 被系统停用时直接放行的）；键：0 左 1 右
    private var observedButton: [Int64: (down: Bool, time: TimeInterval, at: CGPoint, hardware: Bool, pencil: Bool)] = [:]
    /// 每个键最近一次被看到的抬起的事件时间戳
    private var observedUpStamp: [Int64: CGEventTimestamp] = [:]
    /// 每个键最近一次被看到拖动的时刻
    private var observedDragTime: [Int64: TimeInterval] = [:]

    /// 被动监听（会话末尾）看到的每一个鼠标按下 / 抬起 / 拖动
    func noteObservedMouse(_ type: CGEventType, _ ev: CGEvent) {
        let now = ProcessInfo.processInfo.systemUptime
        switch type {
        case .leftMouseDown, .rightMouseDown:
            // 真实硬件按下：之后硬件按键状态「按着」才可信（合成事件也会改动硬件层的按键状态）
            let hw = !EventSynth.isSynthetic(ev) && ev.getIntegerValueField(.eventSourceUnixProcessID) == 0
            let pencil = ev.getIntegerValueField(.mouseEventSubtype) == 1   // 随航 Apple Pencil：按着不经硬件按键状态
            observedButton[type == .leftMouseDown ? 0 : 1] = (true, now, ev.location, hw, pencil)
        case .leftMouseUp, .rightMouseUp:
            let b: Int64 = type == .leftMouseUp ? 0 : 1
            observedButton[b] = (false, now, ev.location, false, false)
            observedUpStamp[b] = max(observedUpStamp[b] ?? 0, ev.timestamp)
        case .leftMouseDragged, .rightMouseDragged:
            observedDragTime[type == .leftMouseDragged ? 0 : 1] = now
        default:
            break
        }
    }

    /// 这次按下之后已经出现过抬起，只是没经过本 tap（被系统直接放行了）
    private func upPassedBy(_ pr: PointerPress) -> Bool {
        guard pr.downStamp > 0 else { return false }
        return max(observedUpStamp[pr.button] ?? 0, gate.passedUp(pr.button) ?? 0) > pr.downStamp
    }

    /// 硬件层此刻有没有键按着。触控板只有一个物理按键，双指按下是驱动转成的右键：左右任一按着都算
    private func hardwareButtonDown() -> Bool {
        if let t = testButtonsDown { return t }
        return CGEventSource.buttonState(.hidSystemState, button: .left) || CGEventSource.buttonState(.hidSystemState, button: .right)
    }

    // 测试用（Tests/PointerPressTests）：不装事件 tap、不读真窗口、不发事件，直接喂事件看哪些放行、哪些扣下、交还时补发了什么
    /// 按下点下面是什么（代替读真窗口列表）
    var testPointerHit: ((CGPoint) -> PointerHit)?
    /// 硬件按键此刻按没按着（代替读真的硬件状态；nil = 读真的）
    var testButtonsDown: Bool?
    /// 喂一个指针事件给指针长按的 tap 回调；返回 true = 原样放行
    func testFeedPointer(_ type: CGEventType, _ ev: CGEvent) -> Bool {
        handlePointerPress(type, ev).map { $0.takeUnretainedValue() === ev } ?? false
    }

    /// 从别的线程喂给监听线程那一头（主线程可以正卡着）；返回 true = 放行
    func testWireGate() { wireGate() }
    func testFeedGate(_ type: CGEventType, _ ev: CGEvent) -> Bool { gate.handle(type, ev) }

    /// 这次按下的键其实已经松开了（主线程忙、tap 超时时，抬起事件会被丢掉，谁都收不到）。
    /// 随航的 Apple Pencil 不经硬件按键状态，不能这样判断；触控板双指按下是驱动转成的右键，左右任一按着都算没松
    private func releasedPhysically(_ pr: PointerPress) -> Bool {
        guard pr.source != .pencil else { return false }
        return !hardwareButtonDown()
    }

    /// 这次按下已经结束了，只是本 tap 没收到抬起
    private func endedUnseen(_ pr: PointerPress) -> Bool { !pr.ended && (upPassedBy(pr) || releasedPhysically(pr)) }

    /// 探测回调可能早于排队中的抬起事件，开麦前再核对一次硬件。随航手指的抬起由识别器通知。
    var aiPointerReleased: Bool {
        guard let pr = press, pr.ai, pr.phase == .owned, !pr.heldByFinger else { return false }
        return pr.ended || endedUnseen(pr)
    }

    /// 兜底：应用只收到按下、等不到抬起时会一直卡在跟踪鼠标里（Safari 地址栏点不动、打不了字）。
    /// 1) 指针长按扣着的这次按下，抬起已被系统直接放行 → 按已抬起收尾
    /// 2) 某个键最后投递的是按下，已超过 2s，期间没拖动、硬件也没按着、没有触摸或指针长按在进行 → 补一个抬起
    func healStuckButtons(now: TimeInterval) {
        if let pr = press, pr.phase == .pending || pr.phase == .watching || pr.phase == .passing ? endedUnseen(pr) : (!pr.ended && upPassedBy(pr)) {
            let at = ScreenGeometry.toCG(NSEvent.mouseLocation)
            switch pr.phase {
            case .pending:
                releasePress()   // 会一并补上抬起，交还成一次完整的点按
            case .watching:
                press = nil      // 应用自己收着这次按下：没什么要补的（真卡住了由下面的通用检查补抬起）
            case .owned:
                if !holdsByFinger() {
                    Log.info("\(pr.source.rawValue) 的抬起没经过本工具（已被系统直接放行）→ 按松手处理")
                    ownedPressEnded(CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                                            mouseCursorPosition: at, mouseButton: pr.right ? .right : .left), at: at)
                }
            case .passing, .discarded:
                press = nil      // 应用若还停在按下状态，由下面的通用检查补抬起
            }
        }
        guard press == nil, !layer.touchActive, !layer.touchInProgress, layer.dragWindow == nil else { return }
        // Apple Pencil 按着看不出来（不经硬件按键状态）：笔静止按住多给些时间，免得把用户的按住当成落单
        for (b, o) in observedButton where o.down && now - o.time > PressRules.stuckAfter(pencil: o.pencil) {
            let button: CGMouseButton = b == 0 ? .left : .right
            // 真的按着：最后那次按下来自硬件（或是转发出去、用户还按着的真鼠标），而且硬件层也按着
            if (o.hardware || layer.forwardedDownButtons.contains(b)) && CGEventSource.buttonState(.hidSystemState, button: button) { continue }
            if let d = observedDragTime[b], now - d < PressRules.dragGrace { continue }                   // 正在拖
            Log.info("补发抬起：\(b == 0 ? "左" : "右")键按下 \(String(format: "%.1f", now - o.time))s 没配上抬起（应用会一直等抬起、打不了字）→ 补一个 @(\(Int(o.at.x)),\(Int(o.at.y)))")
            observedButton[b] = (false, now, o.at, false, false)   // 先记上，避免重复补
            layer.forwardedDownButtons.remove(b)
            layer.surfaces.passThroughForSynthetic(at: o.at)
            EventSynth.post(b == 0 ? .leftMouseUp : .rightMouseUp, at: o.at, button: button)
        }
    }
    private var lastPointerDown: (time: TimeInterval, point: CGPoint)?
    /// 协调器还在按住说话（会话已经结束的按下，抬手前不再「接着听」）
    var holdSessionActive: (() -> Bool)?

    /// 当前这次按住说话松手能可靠发现（触控板 / 鼠标能轮询到按键状态，或手指还搭在触控板上）：
    /// 协调器不必再靠「一会儿没有新内容」去猜用户是不是已经松手
    var holdReleaseTracked: Bool { press.map { $0.phase == .owned && ($0.buttonSeen || $0.heldByFinger) } ?? false }

    /// 还有一次按下在等着成为长按，或者已经成了长按还没松手
    var inFlight: Bool {
        if let pr = press, !pr.ended, pr.phase == .pending || pr.phase == .watching || pr.phase == .owned { return true }
        return false
    }
    /// 正接管着一次按下
    var owning: Bool { press?.phase == .owned }

    /// 会话已经结束（超时、输入法自己收了…）：手指还搭在触控板上的那次按住不用等抬手了，之后的点按照常交给应用
    func endFingerHold() {
        if let pr = press, pr.heldByFinger { press = nil; completeDeliveredClick(pr, up: nil) }
    }

    /// 监听被系统停用过：手上这次按下交还应用、不再管它
    func handBack() {
        releasePress()
        press = nil
    }

    /// 权限丢失时不重放扣下的点击。应用收到过按下的，物理抬起可原生直达；
    /// 若抬起已经被扣下，仅在系统仍允许投递时补齐。其余捕获按取消处理。
    func accessRevoked() {
        let captured = press
        press = nil
        if let pr = captured, pr.downDelivered, !upPassedBy(pr),
           pr.ended || pr.heldByFinger || endedUnseen(pr), CGPreflightPostEventAccess() {
            completeDeliveredClick(pr, up: nil)
        }
    }

    /// 触控层停了：看到过的按下、抬起都不作数了
    func forget() {
        lastPointerDown = nil
        observedButton.removeAll(); observedUpStamp.removeAll(); observedDragTime.removeAll()
    }

    /// 按设置安装 / 移除扣住按下的主动 tap（需要辅助功能权限）
    func syncPointerLongPress() {
        let s = Settings.shared
        let want = layer.running && (s.pencilLongPress || s.trackpadLongPress || s.mouseLongPress)
        TrackpadContacts.shared.setActive(want && s.trackpadLongPress)
        if !want {
            guard let t = pressTap else { return }
            releasePress(); press = nil
            CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t)
            pressTap = nil
            Log.info("指针长按：已关闭")
            return
        }
        guard pressTap == nil, layer.hasGlobalAccess() else { return }
        var mask: CGEventMask = 0
        for t in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp] {
            mask |= 1 << CGEventMask(t.rawValue)
        }
        mask |= 1 << 33 | 1 << 34   // 快速查看 / 压力（用力按 = 查询，终端里会把字词框出来）
        let cb: CGEventTapCallBack = { _, type, ev, refcon in
            // 这里在监听线程上：只碰 gate，别的状态都归主线程
            let me = Unmanaged<PointerPressMonitor>.fromOpaque(refcon!).takeUnretainedValue()
            let pass = Unmanaged.passUnretained(ev)
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                // 停用期间事件都直接到应用，不耽误谁。先核对授权再恢复，等主线程有空
                MainRelay.post { me.layer.recoverPointerTap(active: true) }
                return pass
            }
            // 只管真实硬件事件：本工具补发的、其它应用合成的（自动化工具等）一律放行
            guard !EventSynth.isSynthetic(ev), me.isHardwareEvent(ev) else { return pass }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let r = me.gate.handle(type, ev)
            me.notePressTapTiming(type, ev, startedNs: t0)
            return r ? pass : nil
        }
        wireGate()
        pressTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: mask, callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let t = pressTap else {
            if !pressTapFailed { pressTapFailed = true; Log.info("指针长按：创建事件 tap 失败") }
            return
        }
        TapThread.shared.add(t)
        CGEvent.tapEnable(tap: t, enable: true)
        let on = [PointerSource.pencil, .trackpad, .mouse].filter { $0.enabled }.map { $0.rawValue }
        Log.info("指针长按：已启用（\(on.joined(separator: "、"))）")
    }

    private func wireGate() {
        gate.decide = { [unowned self] type, ev, delivered in
            trackLostUp(type, ev)
            return handlePointerPress(type, ev, delivered: delivered, age: (Self.eventAgeMs(ev, nowNs: DispatchTime.now().uptimeNanoseconds) ?? 0) / 1000) != nil
        }
        gate.forget = { [unowned self] ev in
            // 扣下的回话晚了，按下已经放行给应用
            if let pr = press, pr.phase == .pending, pr.downStamp == ev.timestamp { press = nil }
        }
    }

    // MARK: 诊断：按键事件到本 tap 晚了多久、处理多久，抬起有没有到
    // 这个 tap 在自己的线程上（PointerGate.swift），等主线程最多 80ms（已经在处理的 250ms），主线程卡住也不会拖住别的应用。
    // 抬起没经过本 tap 的，应用多半也没收到，会一直等抬起（再点一下才有反应）

    /// 本 tap 看到的、还没配上抬起的硬件按下；键：0 左 1 右
    private var tapSeenDown: [Int64: (time: TimeInterval, at: CGPoint, source: PointerSource, upPolls: Int)] = [:]

    fileprivate func notePressTapTiming(_ type: CGEventType, _ ev: CGEvent, startedNs t0: UInt64) {
        let isDown = type == .leftMouseDown || type == .rightMouseDown
        guard isDown || type == .leftMouseUp || type == .rightMouseUp, !EventSynth.isSynthetic(ev), isHardwareEvent(ev) else { return }
        let spent = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let late = Self.eventAgeMs(ev, nowNs: t0)
        if (late ?? 0) > 100 || spent > 30 {
            let what = (type == .leftMouseDown || type == .leftMouseUp ? "左键" : "右键") + (isDown ? "按下" : "抬起")
            Log.diag("指针 tap：\(what) (\(Int(ev.location.x)),\(Int(ev.location.y))) 到本工具时已经过了 \(late.map { "\(Int($0))ms" } ?? "?")，等本工具回话 \(Int(spent))ms")
        }
    }

    /// 主线程上：记下按下，配上抬起就划掉（checkLostUps 查没配上的）
    private func trackLostUp(_ type: CGEventType, _ ev: CGEvent) {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            tapSeenDown[type == .leftMouseDown ? 0 : 1] = (ProcessInfo.processInfo.systemUptime, ev.location, PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)), 0)
        case .leftMouseUp, .rightMouseUp:
            tapSeenDown[type == .leftMouseUp ? 0 : 1] = nil
        default: break
        }
    }

    /// 事件发生到 nowNs（开机以来的纳秒，不含睡眠）过了多少毫秒。事件时间戳有的系统是纳秒、有的是 mach 时钟：两种都认
    static func eventAgeMs(_ ev: CGEvent, nowNs: UInt64) -> Double? {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return PressRules.ageMs(stamp: ev.timestamp, nowNs: nowNs, numer: tb.numer, denom: tb.denom)
    }

    /// 每 0.2s：本 tap 看到了按下、硬件已经松开（连续两次），抬起却始终没到本 tap → 记下来
    func checkLostUps(now: TimeInterval) {
        guard !tapSeenDown.isEmpty else { return }
        for (b, d) in tapSeenDown where d.source != .pencil {   // 随航的笔不经硬件按键状态
            if hardwareButtonDown() { tapSeenDown[b]?.upPolls = 0; continue }
            if d.upPolls < 1 { tapSeenDown[b]?.upPolls = d.upPolls + 1; continue }
            tapSeenDown[b] = nil
            let stall = MainThreadWatch.shared.recentStallMs(within: now - d.time + 1)
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "-"
            Log.diag("抬起没到本工具的 tap：\(b == 0 ? "左" : "右")键（\(d.source.rawValue)）按下 (\(Int(d.at.x)),\(Int(d.at.y))) 已 \(Int((now - d.time) * 1000))ms、硬件早已松开；"
                     + "前台=\(front)\(stall > 0 ? "，期间主线程卡过 \(Int(stall))ms" : "")\(press.map { "，指针长按状态 \($0.phase)" } ?? "")")
        }
    }

    /// 主线程上决定一个事件：nil = 扣下。delivered：应用已经收到它了（主线程没空时监听线程先放行的），只更新状态、扣不住了。
    /// age：事件发生到现在过了多少秒（主线程卡过就不是 0）
    private func handlePointerPress(_ type: CGEventType, _ ev: CGEvent, delivered: () -> Bool = { false }, age: TimeInterval = 0) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(ev)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            layer.recoverPointerTap(active: true)
            return pass
        }
        // 只管真实硬件事件：本工具补发的、其它应用合成的（自动化工具等）一律放行
        guard !EventSynth.isSynthetic(ev), isHardwareEvent(ev) else { return pass }
        if type == .leftMouseDown || type == .rightMouseDown {
            guard layer.running else { return pass }
            guard layer.hasGlobalAccess() else { layer.stop(accessRevoked: true); return pass }
        }
        let p = ev.location
        let now = ProcessInfo.processInfo.systemUptime - age
        if type.rawValue == 33 || type.rawValue == 34 {
            // 扣着按下期间的压力 / 快速查看：一样扣下，交还应用时按原顺序补发（hold 里有为什么）。
            // 接管说话的这次按下不交还，用力按也就不会让应用弹「查询」
            guard var pr = press, pr.phase == .pending || pr.phase == .owned || pr.phase == .discarded else { return pass }
            if pr.phase != .discarded, !delivered() { pr.hold(ev); press = pr }
            return nil
        }
        // 手指还搭在触控板上、接着听的这次按住：途中又按下去的拖动、抬起都算它的
        if press?.heldByFinger == true, type != .leftMouseDown, type != .rightMouseDown { return nil }
        switch type {
        case .leftMouseDown, .rightMouseDown:
            // 按住说话时手指一直没离开触控板，只是又按了一下（按键先前弹起过，或抬起事件丢了）：还算这一次
            if PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)) == .trackpad, holdsByFinger() { return nil }
            if finishStalePress() {
                // 刚替上一次补发的抬起（等）排在这次按下后面：这次按下也挪到它们后面补发，应用才按顺序收到。这次不再看长按
                if !delivered() { EventSynth.repost(ev) }
                return nil
            }
            guard PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)).enabled else { return pass }
            if type == .leftMouseDown { lastPointerDown = (now, p) }
            return beginPress(ev, right: type == .rightMouseDown, delivered: delivered(), age: age) ? nil : pass
        case .leftMouseDragged, .rightMouseDragged:
            guard var pr = press, pr.phase != .passing, pr.right == (type == .rightMouseDragged) else { return pass }
            let moved = hypot(p.x - pr.start.x, p.y - pr.start.y)
            let tolerance = CGFloat(Settings.shared.moveTolerance)
            if moved > pr.reach { pr.reach = moved; press = pr }
            if pr.phase == .watching {
                if moved > tolerance { press = nil }   // 是拖动 / 选字：应用一直跟着，不用再等长按
                return pass
            }
            if pr.phase == .discarded { return nil }
            if !delivered() { pr.hold(ev) }
            press = pr
            // 应用已经收到按下的（内容区）：还没开始说话（正在看是不是输入框）就挪开，和扣着时一样按拖动算
            let cancelReach = pr.downDelivered && !pr.started ? tolerance : PressRules.ownedCancelReach(heldFor: now - pr.ownedAt)
            if pr.phase == .pending, moved > tolerance {
                Log.diag("\(pr.source.rawValue) 按下后移动 \(Int(moved))pt → 当作拖动交还应用")
                releasePress()   // 是拖动：按下与途经的拖动原样补发
            } else if pr.phase == .owned, moved > cancelReach {
                if pr.right {
                    // 右键（触控板双指按下）按住后滑开 = 取消 AI。不把右键按下 + 拖动补发给应用：那会弹出右键菜单，松手还可能点中菜单项
                    Log.info("\(pr.source.rawValue) 右键按住后滑开 → 取消，这次按下不交还应用")
                    discardPress()
                } else {
                    Log.info("\(pr.source.rawValue) 长按后移动 → 取消，转回拖动")
                    releasePress()   // 例如按住标题栏后想拖窗口
                }
            }
            return nil
        case .leftMouseUp, .rightMouseUp:
            // 记下点按：「点一下再按住」= AI
            if type == .leftMouseUp {
                if let d = lastPointerDown, PressRules.isTap(held: now - d.time, from: d.point, to: p) {
                    layer.lastTap = (now, d.point, Int(ev.getIntegerValueField(.mouseEventClickState)))
                }
                lastPointerDown = nil
            }
            guard var pr = press, pr.right == (type == .rightMouseUp) else { return pass }
            switch pr.phase {
            case .watching, .passing:
                press = nil
                return pass
            case .discarded:
                press = nil
                return nil
            case .pending:
                if !delivered() { pr.hold(ev) }
                pr.ended = true
                press = pr
                releasePress()   // 只是点按：补发按下 + 抬起
                return nil
            case .owned:
                if holdsByFinger() { return nil }   // 按键弹起了，手指还在板上：接着听
                ownedPressEnded(delivered() ? nil : ev, at: p)
                return nil
            }
        default:
            return pass
        }
    }

    /// 新的按下来了，上一次却没收到抬起（抬起事件丢了）：当作已抬起收尾。
    /// 不能把旧的按下原样补发给应用：没有配对的抬起，应用会以为一直按着（终端里随指针拖选文字）
    /// 返回 true：替上一次给应用补发了事件（排在正在处理的这次按下后面，调用方要把这次按下也挪到它们后面）
    private func finishStalePress() -> Bool {
        guard let pr = press else { return false }
        let at = pr.events.last?.location ?? pr.start
        let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                         mouseCursorPosition: at, mouseButton: pr.right ? .right : .left)
        Log.diag("\(pr.source.rawValue) 新的按下到来，上一次没收到抬起（\(pr.phase)）→ 按抬起收尾")
        var posted = false
        switch pr.phase {
        case .owned:
            // 还在看是不是输入框的这次就此作废（结果回来时已经对不上）：应用收到过按下的，补上抬起
            if pr.probing { layer.touchActive = false }
            posted = pr.probing ? completeDeliveredClick(pr, up: up) : ownedPressEnded(up, at: at)
        case .pending:
            if let up { press?.events.append(up) }
            press?.ended = true
            releasePress()   // 补成完整的一次点按
            posted = true
        case .passing:
            if let up { layer.surfaces.passThroughForSynthetic(at: at); EventSynth.repost(up); posted = true }   // 应用已收到按下：补上抬起
        case .watching, .discarded:
            break   // 应用自己收着那次按下 / 应用什么都没收到，不用补
        }
        press = nil
        return posted
    }

    /// 接管中的按下抬起了。返回 true：替应用补发了抬起
    @discardableResult
    private func ownedPressEnded(_ up: CGEvent?, at p: CGPoint) -> Bool {
        guard var pr = press, pr.phase == .owned else { return false }
        if pr.probing {   // 还在判断是不是输入框：结果回来再处理
            if let up { pr.events.append(up.copy() ?? up) }
            pr.ended = true
            press = pr
            return false
        }
        press = nil
        layer.touchActive = false
        let posted = completeDeliveredClick(pr, up: up)
        if pr.started { layer.delegate?.touchLayerLongPressEnded(at: p) }
        return posted
    }

    /// 应用收到过按下的这次（内容区没扣住的按下）就此结束、余下的不再交给应用：替它补一个抬起，落在按下处
    /// （应用那边就是在那儿点了一下，输入框就此点进去，光标落在按下处）。抬起已经从旁边直接到了应用的不补。返回是否补发了
    @discardableResult
    private func completeDeliveredClick(_ pr: PointerPress, up: CGEvent?) -> Bool {
        guard pr.downDelivered, !upPassedBy(pr),
              let u = up?.copy() ?? CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pr.start, mouseButton: .left)
        else { return false }
        u.type = pr.right ? .rightMouseUp : .leftMouseUp
        u.location = pr.start
        layer.surfaces.passThroughForSynthetic(at: pr.start)
        EventSynth.repost(u)
        return true
    }

    /// 兜底：接管期间轮询硬件按键状态。抬起事件偶尔到不了这里（实测：交给输入法语音时），否则要再点一下才结束
    private func watchRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let pr = self.press, pr.id == id, pr.phase == .owned, !pr.ended else { return }
            // 触控板只有一个物理按键，双指按下是驱动转成的右键：左右任一按着都算没松开
            if self.hardwareButtonDown() {
                if !pr.buttonSeen { self.press?.buttonSeen = true }
                self.watchRelease(id, sawDown: true); return
            }
            // 没见过按下状态（例如随航的笔不经硬件状态）就不判断；松开要连续两次才算
            guard sawDown, upPolls >= 1 else { self.watchRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            if self.holdsByFinger() { self.watchRelease(id, sawDown: true, upPolls: upPolls); return }
            let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
            Log.info(pr.heldByFinger ? "触控板上的手指抬起或滑开了 → 结束" : "\(pr.source.rawValue) 没收到抬起事件，但按键已松开 → 按抬起处理")
            let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: p, mouseButton: pr.right ? .right : .left)
            self.ownedPressEnded(up, at: p)
        }
    }

    /// 触控板按住说话中按键弹起了：按久了手指一松劲，压力不够按键就会弹起，手指却还搭在板上。
    /// 按住超过 4 秒、接管时碰着板的手指都还在 → 不算松手，接着听；抬手或手指滑开（指针移出 40pt）才结束。
    /// 刚按下不久就松开的照旧当松手（很快松开 = 说完自动结束；短指令说完就松）
    private func holdsByFinger() -> Bool {
        guard var pr = press, pr.phase == .owned, pr.started, pr.source == .trackpad,
              holdSessionActive?() == true, TrackpadContacts.shared.stillTouching(pr.fingers) else { return false }
        let at = NSEvent.mouseLocation
        if pr.heldByFinger { return hypot(at.x - pr.heldAt.x, at.y - pr.heldAt.y) <= PressRules.fingerSlid }
        guard ProcessInfo.processInfo.systemUptime - pr.ownedAt >= PressRules.fingerHoldAfter else { return false }
        pr.heldByFinger = true
        pr.heldAt = at
        press = pr
        Log.info("触控板按键弹起了，手指还在板上 → 接着听，抬手或滑开才结束")
        return true
    }

    private func beginPress(_ ev: CGEvent, right: Bool, delivered: Bool, age: TimeInterval) -> Bool {
        guard layer.running, Settings.shared.enabled else { return false }
        // 带修饰键的点击（⌘ 点、⇧ 点、⌃ 点 = 右键…）照常
        guard ev.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate]).isEmpty else { return false }
        let p = ev.location
        let now = ProcessInfo.processInfo.systemUptime
        let hit = testPointerHit?(p) ?? pointerHit(at: p, target: pid_t(ev.getIntegerValueField(.eventTargetUnixProcessID)))
        let ai = right ? Settings.shared.aiGestureTwoFinger
            : Settings.shared.aiGestureTapHold && (layer.lastTap.map { PressRules.isTapHold(since: now - $0.time, from: $0.point, to: p) } ?? false)
        guard let action = pressAction(hit, at: p, ai: ai, right: right), let down = ev.copy() else {
            Log.diag("\(right ? "右键" : "左键")按下 (\(Int(p.x)),\(Int(p.y))) 不接管：\(hit)")
            return false
        }
        // 窗口内容区：不扣住，按下直接交给应用，只在旁边看是不是长按（见本节开头）
        var watch = false
        if case .textField = action, layer.contentPressNeedsHold?(p) != true { watch = true }
        // 主线程没空时已经放行了：要扣住才行的（标题栏、桌面、AI、选着字的输入框）这次就当普通点按
        if delivered, !watch { return false }
        pressSeq += 1
        let id = pressSeq
        var pr = PointerPress(id: id, source: PointerSource(subtype: ev.getIntegerValueField(.mouseEventSubtype)), right: right,
                              start: p, hit: hit, ai: ai, events: watch ? [] : [down], downStamp: ev.timestamp)
        if watch { pr.phase = .watching; pr.downDelivered = true }
        press = pr
        layer.pointerActivity()   // 扣住的事件到不了被动监听：这里同样让触控层切穿透
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delivered ? 0.05 : 0, Settings.shared.longPressDuration - age)) { [weak self] in self?.pressTimerFired(id) }
        let intent: PressIntent
        switch action {
        case .ai: intent = .ai
        case .voice: intent = .command
        case .textField: intent = .text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + TouchRules.intentDelay(longPress: Settings.shared.longPressDuration)) { [weak self] in
            self?.pressIntentFired(id, intent)
        }
        return !watch
    }

    /// 按下停了一小会儿还没动、没松：多半要成为长按，让上层先准备着（看是不是输入框、先开麦克风）
    private func pressIntentFired(_ id: Int, _ intent: PressIntent) {
        guard let pr = press, pr.id == id, pr.phase == .pending || pr.phase == .watching, !pr.ended, !endedUnseen(pr) else { return }
        // 已经在慢慢挪了（还没挪出长按的容差）：多半是要拖 / 选字，不为它提前去问应用、开麦克风
        guard pr.reach <= PressRules.intentReach else { return }
        layer.onPressIntent?(pr.start, intent)
    }
    private func pressAction(_ hit: PointerHit, at p: CGPoint, ai: Bool, right: Bool) -> PressAction? {
        if case .other = hit { return nil }
        if ai { return .ai }
        if right { return nil }
        switch hit {
        case .desktop:
            return Settings.shared.desktopEnabled ? .voice(.desktop) : nil
        case .window(let wid):
            if Settings.shared.headerEnabled, let info = layer.surfaces.headerInfos[wid], info.headerRect.contains(p) { return .voice(info.context) }
            // 内容区与手指一致：需开启「在所有窗口上方识别」与「长按输入框直接语音输入」
            let s = Settings.shared
            return s.fullscreenGestures && s.voiceTypingEnabled && s.voiceTypingLongPress && layer.overlayContentLongPress != nil ? .textField : nil
        case .other:
            return nil
        }
    }

    /// 按住不动到长按时长：本工具接管
    private func pressTimerFired(_ id: Int) {
        guard var pr = press, pr.id == id, pr.phase == .pending || pr.phase == .watching else { return }
        if pr.phase == .pending, !gate.claim(id) { settleTaken(); return }
        let watching = pr.phase == .watching
        // 其实早松手了（抬起没经过本 tap）：不是长按，交还成一次点按（应用自己收着的就不用管了）
        if endedUnseen(pr) { if watching { press = nil } else { releasePress() }; return }
        let p = pr.start
        guard let action = pressAction(pr.hit, at: p, ai: pr.ai, right: pr.right) else {
            if watching { press = nil } else { releasePress() }
            return
        }
        // 应用已经收到按下：只有输入框能这样接管（标题栏、桌面要在按下时就扣住；设置刚好改了之类的）
        if watching { guard case .textField = action else { press = nil; return } }
        pr.phase = .owned
        pr.ownedAt = ProcessInfo.processInfo.systemUptime
        if pr.source == .trackpad {
            pr.fingers = TrackpadContacts.shared.fingersNow() ?? []
            Log.diag("触控板长按：接管时 \(pr.fingers.count) 根手指碰着板\(pr.fingers.isEmpty ? "（拿不到手指数据，按键弹起就算松手）" : "")")
        }
        layer.touchActive = true
        layer.touchSince = ProcessInfo.processInfo.systemUptime
        layer.touchDown(at: p)
        switch action {
        case .ai:
            pr.started = true
            press = pr
            layer.lastTap = nil
            let how = !pr.right ? "点一下再按住" : pr.source == .trackpad ? "双指按下不放" : "右键按住"
            Log.info("AI 手势：\(pr.source.rawValue) \(how) (\(Int(p.x)),\(Int(p.y)))")
            layer.delegate?.touchLayerAIBegan(at: p)
        case .voice(let context):
            pr.started = true
            press = pr
            Log.info("\(pr.source.rawValue) 长按 (\(Int(p.x)),\(Int(p.y))) → \(context.kind == .desktop ? "桌面" : "标题栏")")
            layer.delegate?.touchLayerLongPressBegan(at: p, context: context)
        case .textField:
            pr.probing = true
            press = pr
            let handled = layer.overlayContentLongPress?(p) { [weak self] isText in self?.textProbeAnswered(id, isText) } ?? false
            if !handled { press?.probing = false; releasePress() }
        }
        if let pr = press, pr.id == id, pr.phase == .owned { watchRelease(id) }
    }

    private func textProbeAnswered(_ id: Int, _ isText: Bool) {
        guard var pr = press, pr.id == id, pr.probing else {
            if isText { layer.delegate?.touchLayerLongPressCancelled() }   // 这次按下已交还给应用：刚开始的听写作废
            return
        }
        pr.probing = false
        guard isText else {
            Log.diag("\(pr.source.rawValue) 长按处不是输入框 → 交还应用")
            press = pr
            releasePress()   // 不是输入框：原样交还给应用
            return
        }
        Log.info("\(pr.source.rawValue) 长按输入框 → 语音输入")
        pr.started = true
        if pr.ended {
            press = nil
            layer.touchActive = false
            // 等结果时已经松手（抬起扣着）：应用收到过按下的，把抬起交给它
            completeDeliveredClick(pr, up: pr.events.last { $0.type == .leftMouseUp || $0.type == .rightMouseUp })
            layer.delegate?.touchLayerLongPressEnded(at: pr.events.last?.location ?? pr.start)
        } else {
            press = pr
        }
    }

    /// 把这次按下交还给应用：扣住的事件按原顺序补发（含已发生的抬起），之后的直接放行
    private func releasePress() {
        guard var pr = press, pr.phase == .pending || pr.phase == .owned else { return }
        if pr.phase == .pending, !gate.claim(pr.id) { settleTaken(); return }
        if pr.heldByFinger { discardPress(); press = nil; return }   // 按键早已弹起：再补发按下，应用会以为一直按着
        if pr.phase == .owned {
            layer.touchActive = false
            if pr.started { layer.delegate?.touchLayerLongPressCancelled() }
        }
        // 抬起已经发生，只是没经过本 tap（主线程忙时 tap 超时被系统停用，抬起被直接放行给了应用）：
        // 只补发按下，应用会一直等抬起（Safari 地址栏就此卡在跟踪鼠标里、打不了字）→ 补成完整的一次
        if endedUnseen(pr) {
            // 应用收到过按下、抬起也从旁边直接到了应用的，不用再补
            if !(pr.downDelivered && upPassedBy(pr)),
               let up = CGEvent(mouseEventSource: nil, mouseType: pr.right ? .rightMouseUp : .leftMouseUp,
                                mouseCursorPosition: pr.events.last?.location ?? pr.start, mouseButton: pr.right ? .right : .left) {
                Log.info("\(pr.source.rawValue) 的抬起没经过本工具（被系统放行或丢掉了，按键已松开）→ 交还时一并补上抬起")
                pr.events.append(up)
                pr.ended = true
            } else if pr.downDelivered {
                pr.ended = true
            }
        }
        if !pr.events.isEmpty {   // 应用收到过按下的，可能一个也没扣下
            layer.surfaces.passThroughForSynthetic(at: pr.events.first?.location ?? pr.start)
            pr.events.forEach { EventSynth.repost($0) }
        }
        pr.events = []
        pr.phase = .passing
        pr.started = false
        pr.probing = false
        press = pr.ended ? nil : pr
    }

    /// 取消接管中的按下且不交还应用：扣住的事件丢掉，余下的拖动与抬起也吞掉（应用从头到尾没见过这次按下；
    /// 内容区没扣住、应用收到过按下的，替它补上抬起就此了结）
    private func discardPress() {
        guard var pr = press, pr.phase == .owned else { return }
        layer.touchActive = false
        if pr.started { layer.delegate?.touchLayerLongPressCancelled() }
        completeDeliveredClick(pr, up: nil)
        pr.events = []
        pr.phase = .discarded
        pr.started = false
        pr.probing = false
        press = pr.ended ? nil : pr
    }

    /// 按下点下面是什么。事件里带着系统算好的接收进程（已越过点不中的透明层）：优先找该进程在此处的窗口；
    /// 落在本工具的触控层上（还没切穿透）时才按窗口层级自己推断
    private func pointerHit(at p: CGPoint, target: pid_t) -> PointerHit {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return .other("读不到窗口列表") }
        let me = getpid()
        let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
        var hits: [HitWindow] = []   // 包含该点的窗口，前 → 后
        for d in list {
            guard let id = d[kCGWindowNumber as String] as? CGWindowID, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let b = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
            guard b.contains(p) else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let layer = d[kCGWindowLayer as String] as? Int ?? 0
            if layer >= cursorLevel { continue }   // 指针本身
            // 本工具的触控层、点不中的提示窗，和透明窗口里没画东西的地方：点击穿到下面的应用。
            // 右上角胶囊架那条窗口和屏幕一样宽、贴着菜单栏下沿，只按窗口范围算的话，各窗口的标题栏（Safari 的工具栏）整条都被它挡住
            let surface = pid == me && NSApp.window(withWindowNumber: Int(id)).map { w in
                w is TouchSurface || w.ignoresMouseEvents || (w as? PointerContentWindow)?.contentHit.map { !$0(p) } == true
            } == true
            hits.append(HitWindow(id: id, pid: pid, owner: d[kCGWindowOwnerName as String] as? String ?? "?", layer: layer, bounds: b, mySurface: surface))
        }
        return PointerHit.classify(at: p, target: target, me: me, hits: hits, screens: NSScreen.screens.map { ScreenGeometry.toCG($0.frame) })
    }
}
