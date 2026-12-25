// ComposerHotkey.swift — 用键盘唤起字条：监听「连按两下某个修饰键」或一个组合键（规矩和默认值在 ComposerModel.swift）
//
// - 连按两下修饰键：一个只听不拦的事件 tap（要辅助功能权限，TapKite 本来就有），按键的先后交给 ModifierDoubleTap 判断。
//   用事件 tap 而不是 NSEvent 的全局监听：⌘Tab、⌘Space 这类被系统快捷键吃掉的按键，全局监听看不到，
//   很快地按两次 ⌘Tab 会被看成「干干净净地连按了两下 ⌘」；事件 tap 看得到中间那个键。
//   只认真的键盘：本应用和别的进程合成的按键（比如替输入法按语音键）不算。
//   那个修饰键干干净净地按了一下（连按两下的第一下也算）另外报一声（onTap）：字条正在指一处时，再按一下 = 不指了。
// - 组合键：Carbon 的 RegisterEventHotKey（不需要权限；别的应用先占了同一个组合时可能收不到）。
// 所有 API 在主线程调用。
import Cocoa
import Carbon.HIToolbox

final class ComposerHotkeyMonitor {
    static let shared = ComposerHotkeyMonitor()

    /// 快捷键按下了（主线程）
    var onFire: (() -> Void)?
    /// 连按两下的那个修饰键干干净净地按了一下（主线程；连按两下的第一下也会报）：字条正在指一处时 = 不指了
    var onTap: (() -> Void)?
    /// 先问一句要不要拦下（返回 true = 这次不唤起真的字条）：引导里的打字练习在前面时，连按两下是给练习用的
    var intercept: (() -> Bool)?

    private var current: ComposerHotkey = .off
    /// 全局手势开着、有辅助功能权限时才装（权限是后来才给的：那时重新装一遍，之前装的监听收不到按键）
    private var active = false
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var detector: ModifierDoubleTap?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private init() {}

    /// 设置里现在选的那个
    static var configured: ComposerHotkey {
        let custom = Settings.shared.composerHotkeyCustom
        return ComposerHotkey.resolve(Settings.shared.composerHotkey, custom: custom.map { ($0.keyCode, $0.flags) },
                                      isModifier: { ExternalVoice.modifierFlag(for: $0) != nil })
    }

    /// 设置里显示的名字：「连按两下左 ⌘」「⌃⌥Space」「关」
    static func title(_ h: ComposerHotkey) -> String {
        switch h {
        case .off: return "关"
        case .doubleTap(let code):
            if let p = ComposerHotkey.presets.first(where: { $0.keyCode == code }) { return p.title }
            return "连按两下" + ExternalVoice.displayName(keyCode: code, flags: [])
        case .combo(let code, let flags):
            let f = CGEventFlags(rawValue: flags)
            var mods: NSEvent.ModifierFlags = []
            if f.contains(.maskControl) { mods.insert(.control) }
            if f.contains(.maskAlternate) { mods.insert(.option) }
            if f.contains(.maskShift) { mods.insert(.shift) }
            if f.contains(.maskCommand) { mods.insert(.command) }
            return ExternalVoice.displayName(keyCode: code, flags: mods)
        }
    }

    /// 按设置重新装一遍（设置改了之后调）
    func reload() { apply(active ? Self.configured : .off) }

    /// 全局手势开了 / 关了、辅助功能权限给了 / 收回了
    func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        reload()
    }

    private func apply(_ hotkey: ComposerHotkey) {
        guard hotkey != current else { return }
        teardown()
        current = hotkey
        switch hotkey {
        case .off:
            break
        case .doubleTap(let code):
            detector = ModifierDoubleTap(keyCode: code)
            installTap()
        case .combo(let code, let flags):
            registerCombo(code, flags)
        }
        Log.info("字条快捷键：\(Self.title(hotkey))")
    }

    private func teardown() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            if let src = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
            CFMachPortInvalidate(t)
        }
        tap = nil
        tapSource = nil
        detector = nil
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    }

    // MARK: 连按两下修饰键

    private func installTap() {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info { Unmanaged<ComposerHotkeyMonitor>.fromOpaque(info).takeUnretainedValue().handle(type, event) }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                                        callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.info("字条快捷键：事件 tap 没建成（没有辅助功能权限？）")
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        tapSource = src
    }

    /// 事件 tap 的回调（主线程的 run loop 上）
    private func handle(_ type: CGEventType, _ e: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            detector?.interrupted()
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return
        }
        guard detector != nil else { return }
        // 合成的按键不算：本应用发的带标记；别的进程发的带着它的进程号（真键盘是 0）
        if EventSynth.isSynthetic(e) || e.getIntegerValueField(.eventSourceUnixProcessID) != 0 { return }
        guard type == .flagsChanged else { detector?.interrupted(); return }
        let code = UInt16(truncatingIfNeeded: e.getIntegerValueField(.keyboardEventKeycode))
        guard let own = Self.flag(for: code) else { detector?.interrupted(); return }
        let held = e.flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl, .maskSecondaryFn])
        let tap = detector?.tap(code, down: held.contains(own), others: !held.subtracting(own).isEmpty,
                                at: Double(e.timestamp) / 1_000_000_000) ?? .none
        switch tap {
        case .double: DispatchQueue.main.async { [weak self] in self?.fire() }
        case .single: DispatchQueue.main.async { [weak self] in self?.onTap?() }
        case .none: break
        }
    }

    private func fire() {
        if intercept?() == true { return }
        onFire?()
    }

    private static func flag(for keyCode: UInt16) -> CGEventFlags? {
        switch keyCode {
        case 54, 55: return .maskCommand
        case 58, 61: return .maskAlternate
        case 56, 60: return .maskShift
        case 59, 62: return .maskControl
        case 63: return .maskSecondaryFn
        default: return nil
        }
    }

    // MARK: 组合键

    private func registerCombo(_ keyCode: UInt16, _ flags: UInt64) {
        if handlerRef == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { ComposerHotkeyMonitor.shared.fire() }
                return noErr
            }, 1, &spec, nil, &handlerRef)
        }
        let f = CGEventFlags(rawValue: flags)
        var mods: UInt32 = 0
        if f.contains(.maskCommand) { mods |= UInt32(cmdKey) }
        if f.contains(.maskAlternate) { mods |= UInt32(optionKey) }
        if f.contains(.maskShift) { mods |= UInt32(shiftKey) }
        if f.contains(.maskControl) { mods |= UInt32(controlKey) }
        let id = EventHotKeyID(signature: OSType(0x5450_4B43), id: 1)   // 'TPKC' (TapKite composer)
        let status = RegisterEventHotKey(UInt32(keyCode), mods, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { Log.info("字条快捷键：组合键没注册上（\(status)）") }
    }
}
