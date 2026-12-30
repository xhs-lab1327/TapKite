import Cocoa

enum EventSynth {
    /// 本应用合成事件的标记（写入 eventSourceUserData），全局监听据此忽略
    static let marker: Int64 = 0x5450_4B54   // TPKT

    static func isSynthetic(_ e: CGEvent) -> Bool { e.getIntegerValueField(.eventSourceUserData) == marker }

    static func post(_ type: CGEventType, at p: CGPoint, button: CGMouseButton = .left, clickState: Int64 = 1) {
        let src = CGEventSource(stateID: .privateState)
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: clickState)
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        if let sink = testSink { sink(e); return }
        e.post(tap: .cghidEventTap)
    }

    /// 触控板式连续滚动（像素单位）。phase: 1 开始 2 变化 4 结束；momentum: 1 开始 2 继续 3 结束
    static func scroll(dx: Int32, dy: Int32, at p: CGPoint, phase: Int64, momentum: Int64 = 0) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.location = p
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    /// 触控板式捏合（gesture 事件，HID 类型 8 = 缩放）。phase: 1 开始 2 变化 4 结束
    static func magnify(_ delta: Double, at p: CGPoint, phase: Int64) {
        guard let e = CGEvent(source: nil), let t = CGEventType(rawValue: 29) else { return }
        e.type = t
        e.location = p
        e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)       // kCGEventGestureHIDType = Zoom
        e.setDoubleValueField(CGEventField(rawValue: 113)!, value: delta)    // 缩放增量
        e.setIntegerValueField(CGEventField(rawValue: 132)!, value: phase)   // 手势阶段
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    static func repost(_ e: CGEvent) {
        guard let c = e.copy() else { return }
        c.setIntegerValueField(.eventSourceUserData, value: marker)
        if let sink = testSink { sink(c); return }
        c.post(tap: .cghidEventTap)
    }

    /// 测试用（Tests/PointerPressTests）：设上后点按类的合成事件（post / repost）交给它，不真的发出去
    static var testSink: ((CGEvent) -> Void)?

    /// 其他进程里启用着、能拦截鼠标点击的主动事件 tap 所属的应用（例如输入法语音条开着时）
    static func foreignMouseTapOwners() -> [String] {
        var n: UInt32 = 0
        CGGetEventTapList(0, nil, &n)
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n))
        CGGetEventTapList(n, &taps, &n)
        let me = getpid()
        let names = taps.prefix(Int(n)).filter { $0.enabled && $0.options == .defaultTap && $0.eventsOfInterest & 0x1E != 0 && $0.tappingProcess != me }
            .map { NSRunningApplication(processIdentifier: $0.tappingProcess)?.localizedName ?? "进程 \($0.tappingProcess)" }
        return Set(names).sorted()
    }
}
