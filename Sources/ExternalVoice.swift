// ExternalVoice.swift — 把「输入框语音输入」交给输入法 / 第三方听写工具
// 思路：聚焦目标输入框 →（需要时）切换到对应输入法 → 模拟它的语音快捷键，由输入法负责听写与上屏。
//   · 按住型（Typeless、Wispr Flow、微信输入法：按住 Fn）：开始=按下，结束=松开。长按触控时与手指同步。
//   · 单击型（自定义组合键）：开始/结束各按一次。
//   · 双击修饰键型（豆包输入法：双击左 ⌥；系统听写：按两下 Fn）：开始/结束各双击一次。
import Cocoa
import Carbon

extension VoiceTrigger {
    var isModifierOnly: Bool { ExternalVoice.modifierFlag(for: keyCode) != nil }
}

struct VoiceProvider: Identifiable, Equatable {
    let id: String
    let name: String
    /// 麦克风按钮用的快捷键
    let trigger: VoiceTrigger?
    /// 长按输入框用的快捷键（按住说话，与手指同步）；nil 则同 trigger
    var holdTrigger: VoiceTrigger? = nil
    /// 使用前需要切换到的输入源（nil = 不切换）
    var inputSourceID: String?
    let note: String
    /// 松手后才整理、一次性粘贴进来（Typeless、Wispr Flow 等听写工具）：说话时暂存框一直是空的，松手后要多等一会儿再判定「没说话」
    var pastesAfterRelease = false

    /// 松手后暂存框还空着，最多等多久就当作没说话
    var firstTextTimeout: TimeInterval { pastesAfterRelease ? 4 : 1.5 }

    func trigger(forHold hold: Bool) -> VoiceTrigger? { hold ? (holdTrigger ?? trigger) : trigger }

    var triggerSummary: String {
        guard let t = trigger else { return "" }
        if let h = holdTrigger, h != t { return "长按：\(h.display)；按钮：\(t.display)" }
        return t.display
    }
}

enum ExternalVoice {
    // MARK: 预设

    static let providers: [VoiceProvider] = [
        VoiceProvider(id: "auto", name: "自动（跟随当前输入法）", trigger: nil, inputSourceID: nil,
                      note: "豆包输入法交给豆包语音，微信输入法交给微信语音，其它用内置识别"),
        VoiceProvider(id: "builtin", name: "内置识别（苹果语音识别）", trigger: nil, inputSourceID: nil,
                      note: "苹果语音识别，自动加标点"),
        // 麦克风按钮也用按住 Fn（开始时按下、再点一下时松开）：实测点按右 ⌥ 能唤出语音条，但拿不到上屏文字
        VoiceProvider(id: "doubao", name: "豆包输入法", trigger: VoiceTrigger(kind: .hold, keyCode: 63, flags: 0, display: "按住 Fn"),
                      inputSourceID: "com.bytedance.inputmethod.doubaoime.pinyin",
                      note: "按住 Fn 交给豆包语音，需要时自动切到豆包输入法"),
        VoiceProvider(id: "wetype", name: "微信输入法", trigger: VoiceTrigger(kind: .hold, keyCode: 63, flags: 0, display: "按住 Fn"),
                      inputSourceID: nil, note: "按住 Fn 交给微信输入法的语音，不用切换输入法"),
        VoiceProvider(id: "typeless", name: "Typeless", trigger: VoiceTrigger(kind: .hold, keyCode: 63, flags: 0, display: "按住 Fn"),
                      inputSourceID: nil, note: "按住 Fn 交给 Typeless，松开后整理并粘贴", pastesAfterRelease: true),
        VoiceProvider(id: "wispr", name: "Wispr Flow", trigger: VoiceTrigger(kind: .hold, keyCode: 63, flags: 0, display: "按住 Fn"),
                      inputSourceID: nil, note: "按住 Fn 交给 Wispr Flow，松开后整理并粘贴", pastesAfterRelease: true),
        VoiceProvider(id: "system", name: "系统听写", trigger: VoiceTrigger(kind: .doubleTap, keyCode: 63, flags: 0, display: "按两下 Fn"),
                      inputSourceID: nil, note: "需在 系统设置 › 键盘 › 听写 中开启，快捷键设为「按两下 Fn」"),
        VoiceProvider(id: "custom", name: "自定义快捷键", trigger: nil, inputSourceID: nil,
                      note: "录制你的输入法或听写工具的语音快捷键"),
    ]

    /// 当前生效的提供方（自定义时用录制的快捷键与输入源）
    static var current: VoiceProvider {
        let id = Settings.shared.voiceTypingProvider
        if id == "auto" { return matchingCurrentInputSource() }
        guard let p = providers.first(where: { $0.id == id }) else { return matchingCurrentInputSource() }
        if p.id == "custom" {
            let src = Settings.shared.customVoiceInputSource
            // 不知道是哪种工具：按松手后才粘贴的来等，免得丢字
            return VoiceProvider(id: "custom", name: "自定义", trigger: Settings.shared.customVoiceTrigger,
                                 inputSourceID: src.isEmpty ? nil : src, note: p.note, pastesAfterRelease: true)
        }
        return p
    }

    static var usesExternal: Bool { current.id != "builtin" && current.trigger != nil }

    // MARK: 时间

    /// 松手结束时，语音键再按着这么久才松（内置识别是麦克风再开这么久）：松手那一下最后一个字往往还没说完
    static let releaseTail: TimeInterval = 0.25

    /// 暂存框成为 key 之后等多久再按语音键。输入法要认到暂存框这个新的输入位置才会把字送过来：
    /// 指针 / 手指长按触发的，键盘焦点要从别的应用挪到 TapKite，等 0.3 秒；刚切了输入法的也等 0.3 秒让切换生效；
    /// 其余的（点卡片上的麦克风，焦点本来就在 TapKite）0.08 秒。
    /// 0.3 不能缩：2026-12 试过长按也只等 0.08 秒，输入法照常听写，但认不到暂存框，字没处上屏
    /// （豆包自己提示「已复制」放进剪贴板），连着 5 次长按都没拿到字
    static func keyDelay(pointer: Bool, switchedInputSource: Bool) -> TimeInterval {
        pointer || switchedInputSource ? 0.3 : 0.08
    }

    /// 按当前输入法挑提供方：用户正在用哪个输入法就交给它的语音（已是当前输入法，不再切换）
    static func matchingCurrentInputSource() -> VoiceProvider {
        let cur = currentInputSourceID() ?? ""
        let id = cur.hasPrefix("com.bytedance.inputmethod.doubaoime") ? "doubao"
            : cur.hasPrefix("com.tencent.inputmethod.wetype") ? "wetype" : "builtin"
        var p = providers.first { $0.id == id }!
        p.inputSourceID = nil
        return p
    }

    // MARK: 修饰键

    /// 修饰键键码 → (标志位, 设备相关位)
    static func modifierFlag(for keyCode: UInt16) -> (CGEventFlags, UInt64)? {
        switch keyCode {
        case 55: return (.maskCommand, 0x08)        // 左 ⌘
        case 54: return (.maskCommand, 0x10)        // 右 ⌘
        case 56: return (.maskShift, 0x02)          // 左 ⇧
        case 60: return (.maskShift, 0x04)          // 右 ⇧
        case 58: return (.maskAlternate, 0x20)      // 左 ⌥
        case 61: return (.maskAlternate, 0x40)      // 右 ⌥
        case 59: return (.maskControl, 0x01)        // 左 ⌃
        case 62: return (.maskControl, 0x2000)      // 右 ⌃
        case 63: return (.maskSecondaryFn, 0)       // Fn / 🌐
        default: return nil
        }
    }

    // MARK: 按键合成（写入 EventSynth.marker，本工具自己的监听会忽略）

    private static let queue = DispatchQueue(label: "tapkite.external-voice")

    private static func post(_ e: CGEvent) {
        // 抬起事件和按下一起预建，实际投递时才计时。
        e.timestamp = DispatchTime.now().uptimeNanoseconds
        e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
        e.post(tap: .cghidEventTap)
    }

    private static func modifierEvent(_ keyCode: UInt16, down: Bool) -> CGEvent? {
        guard let (flag, device) = modifierFlag(for: keyCode) else { return nil }
        let src = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: down) else { return nil }
        e.type = .flagsChanged
        e.flags = down ? CGEventFlags(rawValue: flag.rawValue | device) : []
        return e
    }

    private static func keyEvent(_ keyCode: UInt16, down: Bool, flags: UInt64) -> CGEvent? {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: down) else { return nil }
        e.flags = CGEventFlags(rawValue: e.flags.rawValue | flags)
        return e
    }

    /// 组合键里包含的修饰键键码
    private static func modifierKeyCodes(in flags: UInt64) -> [UInt16] {
        let f = CGEventFlags(rawValue: flags)
        var out: [UInt16] = []
        if f.contains(.maskControl) { out.append(59) }
        if f.contains(.maskAlternate) { out.append(58) }
        if f.contains(.maskShift) { out.append(56) }
        if f.contains(.maskCommand) { out.append(55) }
        return out
    }

    /// 每轮听写独占一对启动 / 停止。未投递就取消时，一次切换键也不能发。
    final class Shortcut {
        private let trigger: VoiceTrigger
        private let lock = NSLock()
        private var posted: Keys?
        private var ended = false

        init(_ trigger: VoiceTrigger) { self.trigger = trigger }

        func start() {
            queue.async { [self] in
                guard let keys = Keys(trigger) else { return }
                // 只在第一条事件投递时持锁。取消若先到则什么都不发，否则必须发完整组再收尾。
                lock.lock()
                guard !ended, posted == nil else { lock.unlock(); return }
                post(keys.down[0])
                posted = keys
                lock.unlock()
                keys.send(trigger.kind, starting: true)
            }
        }

        /// true 表示已投递过启动事件，停止事件已在同一串行队列排好。
        /// after：停止事件晚这么久再发（松手结束时让输入法多听一小段）。等在同一条串行队列上：紧接着开始的下一轮排在它后面，先后不乱
        @discardableResult
        func stop(after tail: TimeInterval = 0, beforeRelease: () -> Void = {}) -> Bool {
            lock.lock()
            guard !ended else { lock.unlock(); return false }
            ended = true
            let keys = posted
            lock.unlock()
            guard let keys else { return false }
            beforeRelease()
            queue.async { [trigger] in
                if tail > 0 { usleep(useconds_t(tail * 1_000_000)) }
                keys.send(trigger.kind, starting: false)
            }
            return true
        }

        private struct Keys {
            let down: [CGEvent]
            let up: [CGEvent]

            init?(_ t: VoiceTrigger) {
                // 整组都能构造才发第一键，避免缺少抬起事件或只按下了部分修饰键。
                let modifiers = t.isModifierOnly ? [] : modifierKeyCodes(in: t.flags)
                var downs = [CGEvent](), ups = [CGEvent]()
                for key in modifiers + [t.keyCode] {
                    func event(_ down: Bool) -> CGEvent? {
                        modifierFlag(for: key) != nil ? modifierEvent(key, down: down)
                            : keyEvent(key, down: down, flags: t.flags)
                    }
                    guard let d = event(true), let u = event(false) else { return nil }
                    downs.append(d)
                    ups.append(u)
                }
                down = downs
                up = ups.reversed()
            }

            func send(_ kind: VoiceTrigger.Kind, starting: Bool) {
                func chord(_ events: [CGEvent], firstPosted: Bool = false) {
                    if !firstPosted { post(events[0]) }
                    for e in events.dropFirst() { usleep(15_000); post(e) }
                }
                if kind == .hold {
                    chord(starting ? down : up, firstPosted: starting)
                    return
                }
                chord(down, firstPosted: starting)
                usleep(60_000)
                chord(up)
                if kind == .doubleTap {
                    usleep(90_000)
                    chord(down)
                    usleep(60_000)
                    chord(up)
                }
            }
        }
    }

    // MARK: 输入源

    static func currentInputSourceID() -> String? {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return property(src, kTISPropertyInputSourceID)
    }

    private static func property(_ src: TISInputSource, _ key: CFString) -> String? {
        guard let p = TISGetInputSourceProperty(src, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    @discardableResult
    static func selectInputSource(_ id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource], let src = list.first else { return false }
        return TISSelectInputSource(src) == noErr
    }

    /// 已启用、可选中的键盘输入源（用于设置里选择）
    static func enabledInputSources() -> [(id: String, name: String)] {
        let filter = [kTISPropertyInputSourceIsSelectCapable as String: true,
                      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { s in
            guard let id = property(s, kTISPropertyInputSourceID) else { return nil }
            return (id, property(s, kTISPropertyLocalizedName) ?? id)
        }
    }

    // MARK: 显示

    static func displayName(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> String {
        if let m = modifierNames[keyCode] { return m }
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + (keyNames[keyCode] ?? "键\(keyCode)")
    }

    private static let modifierNames: [UInt16: String] = [
        55: "左 ⌘", 54: "右 ⌘", 56: "左 ⇧", 60: "右 ⇧", 58: "左 ⌥", 61: "右 ⌥", 59: "左 ⌃", 62: "右 ⌃", 63: "Fn",
    ]
    private static let keyNames: [UInt16: String] = {
        var m: [UInt16: String] = [49: "空格", 36: "↩", 48: "⇥", 53: "esc", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        let letters: [(UInt16, String)] = [(0, "A"), (11, "B"), (8, "C"), (2, "D"), (14, "E"), (3, "F"), (5, "G"), (4, "H"), (34, "I"), (38, "J"), (40, "K"), (37, "L"), (46, "M"),
                                           (45, "N"), (31, "O"), (35, "P"), (12, "Q"), (15, "R"), (1, "S"), (17, "T"), (32, "U"), (9, "V"), (13, "W"), (7, "X"), (16, "Y"), (6, "Z"),
                                           (29, "0"), (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"), (22, "6"), (26, "7"), (28, "8"), (25, "9")]
        for (k, v) in letters { m[k] = v }
        return m
    }()
}

// MARK: - 快捷键录制

/// 录制下一次按键：普通键（可带修饰）或单独按下又松开的修饰键（如 Fn、右 ⌥）
final class HotkeyRecorder {
    private var monitor: Any?
    private var pendingModifier: UInt16?
    var onRecorded: ((UInt16, UInt64, String) -> Void)?
    var onCancel: (() -> Void)?

    func start() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard let self else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                    self.stop()
                    self.onCancel?()
                    return nil
                }
                let mods = e.modifierFlags.intersection([.control, .option, .shift, .command])
                var cg: UInt64 = 0
                if mods.contains(.control) { cg |= CGEventFlags.maskControl.rawValue }
                if mods.contains(.option) { cg |= CGEventFlags.maskAlternate.rawValue }
                if mods.contains(.shift) { cg |= CGEventFlags.maskShift.rawValue }
                if mods.contains(.command) { cg |= CGEventFlags.maskCommand.rawValue }
                self.finish(e.keyCode, cg, ExternalVoice.displayName(keyCode: e.keyCode, flags: mods))
                return nil
            }
            // flagsChanged：修饰键按下 → 记下；随后松开且中间没有其它键 → 单独修饰键
            if ExternalVoice.modifierFlag(for: e.keyCode) != nil {
                let down: Bool
                switch e.keyCode {
                case 63: down = e.modifierFlags.contains(.function)
                case 55, 54: down = e.modifierFlags.contains(.command)
                case 56, 60: down = e.modifierFlags.contains(.shift)
                case 58, 61: down = e.modifierFlags.contains(.option)
                default: down = e.modifierFlags.contains(.control)
                }
                if down { self.pendingModifier = e.keyCode }
                else if self.pendingModifier == e.keyCode {
                    self.finish(e.keyCode, 0, ExternalVoice.displayName(keyCode: e.keyCode, flags: []))
                }
            }
            return e
        }
    }

    private func finish(_ code: UInt16, _ flags: UInt64, _ display: String) {
        stop()
        onRecorded?(code, flags, display)
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        pendingModifier = nil
    }
}
