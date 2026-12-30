// TextInserter.swift — 把识别结果插入到目标控件光标处：① AX 设置选中文本（原生控件，读回验证）→ ② Unicode 键入 → ③ 剪贴板粘贴。
// 同步方法会做 AX 调用（可能阻塞到超时），只在后台线程调用；文字怎么整理、怎么切段在 TextInsertRules（VoiceTypingRules.swift）
import Cocoa
import ApplicationServices
import Carbon

// MARK: - 键盘状态（输入法 / ⌘V 键码）

struct KeyboardState: Equatable {
    /// 当前是输入法（拼音等）而不是纯键盘布局：此时合成的 Unicode 按键可能被输入法截走，改走粘贴
    var inputMethodActive: Bool
    /// 当前布局下按住 ⌘ 时产生「v」的键码（Dvorak 等布局不是 9）
    var pasteKeyCode: CGKeyCode
}

fileprivate enum KeyboardProbe {
    /// TIS 接口要求主线程：后台调用时转主线程查询，最多等 0.5s（超时按「输入法开启 + ANSI V」保守处理）
    static func current() -> KeyboardState {
        if Thread.isMainThread { return query() }
        final class Box { var value: KeyboardState? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            box.value = query()
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 0.5) == .success, let v = box.value else {
            return KeyboardState(inputMethodActive: true, pasteKeyCode: 9)
        }
        return v
    }

    private static func query() -> KeyboardState {
        var ime = false
        if let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceType) {
            let type = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
            ime = type != (kTISTypeKeyboardLayout as String)
        }
        var code: CGKeyCode = 9
        if let lay = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let p = TISGetInputSourceProperty(lay, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue()
            if let c = keyCode(producing: "v", withCommand: true, layout: data) { code = c }
        }
        return KeyboardState(inputMethodActive: ime, pasteKeyCode: code)
    }

    private static func keyCode(producing ch: String, withCommand: Bool, layout data: CFData) -> CGKeyCode? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout -> CGKeyCode? in
            let kbType = UInt32(LMGetKbdType())
            let mods: UInt32 = withCommand ? UInt32((cmdKey >> 8) & 0xFF) : 0
            func translate(_ code: UInt16) -> String? {
                var dead: UInt32 = 0
                var len = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let st = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), mods, kbType,
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &len, &chars)
                guard st == noErr, len > 0 else { return nil }
                return String(utf16CodeUnits: chars, count: len).lowercased()
            }
            if translate(9) == ch { return 9 }
            for c in 0..<128 where c != 9 {
                if translate(UInt16(c)) == ch { return CGKeyCode(c) }
            }
            return nil
        }
    }
}

// MARK: - 文字插入

enum TextInserter {
    /// 这些应用对合成 Unicode 按键支持不好（远程桌面、虚拟机）：直接走粘贴
    static var forcePasteBundleIDs: Set<String> = [
        "com.microsoft.rdc.macos", "com.vmware.fusion", "com.parallels.desktop.console", "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBoxVM", "com.citrix.receiver.icaviewer.mac", "com.teamviewer.TeamViewer",
        "com.realvnc.vncviewer", "com.apple.ScreenSharing",
    ]
    /// 粘贴后多久恢复剪贴板
    static var clipboardRestoreDelay: TimeInterval = 0.6

    private static let insertLock = NSLock()
    private static let queue = DispatchQueue(label: "tapkite.voicetyping.insert", qos: .userInitiated)
    private static let restoreQueue = DispatchQueue(label: "tapkite.voicetyping.clipboard", qos: .utility)

    // MARK: 纯逻辑（TextInsertRules）

    typealias KeyStroke = TextInsertRules.KeyStroke
    typealias TextState = TextInsertRules.TextState
    typealias TextChange = TextInsertRules.TextChange

    static func prepare(_ text: String) -> String { TextInsertRules.prepare(text) }
    static func typingSafe(_ text: String) -> String { TextInsertRules.typingSafe(text) }
    static func chunks(_ text: String, maxUTF16: Int = TextInsertRules.maxUnitsPerEvent) -> [String] { TextInsertRules.chunks(text, maxUTF16: maxUTF16) }
    static func pastePlan(vKeyCode: CGKeyCode) -> [KeyStroke] { TextInsertRules.pastePlan(vKeyCode: vKeyCode) }
    static func compare(_ before: TextState, _ after: TextState, expectedDelta: Int) -> TextChange {
        TextInsertRules.compare(before, after, expectedDelta: expectedDelta)
    }

    // MARK: 插入（后台线程同步执行）

    /// 把文字插入到目标控件光标处，返回是否成功与使用的方式：
    /// "ax"（AX 设置选中文本并读回验证）/ "ax-unverified"（设置成功但无法读回）/ "typing"（Unicode 键入）/ "paste"（剪贴板 + ⌘V），
    /// 失败时为 "failed:原因"（empty / no-accessibility / self / app-gone / target-gone / activate / modifiers-held / paste）。
    static func insert(_ text: String, into target: TextFocus) -> (ok: Bool, method: String) {
        insertLock.lock(); defer { insertLock.unlock() }
        let r = performInsert(text, into: target)
        Log.info("[语音输入] 插入 \(prepare(text).count) 字 → \(target.summary)：\(r.ok ? "✓" : "✗") \(r.method)")
        return r
    }

    /// 在内部串行队列执行插入，完成后回主线程
    static func insertAsync(_ text: String, into target: TextFocus, completion: ((Bool, String) -> Void)? = nil) {
        queue.async {
            let r = insert(text, into: target)
            DispatchQueue.main.async { completion?(r.ok, r.method) }
        }
    }

    private static func performInsert(_ raw: String, into target: TextFocus) -> (ok: Bool, method: String) {
        let text = prepare(raw)
        guard !text.isEmpty else { return (false, "failed:empty") }
        guard AXIsProcessTrusted() else { return (false, "failed:no-accessibility") }
        guard target.pid != vtOwnPid else { return (false, "failed:self") }
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { return (false, "failed:app-gone") }
        if Thread.isMainThread { Log.info("[语音输入] ⚠️ TextInserter.insert 在主线程调用：可能卡住界面") }
        VoiceAX.timed(target.element)

        // ① 原生控件：直接设置选中文本（不动键盘、不动剪贴板）。必须是当前焦点，避免改到没有编辑会话的控件。
        var axTried = false
        if !target.isWebContent, !target.isCanvas, isFocused(target) {
            axTried = true
            switch insertViaAX(text, target) {
            case .verified: return (true, "ax")
            case .unverified: return (true, "ax-unverified")
            case .failed: break
            }
        }

        // 激活目标应用并确保焦点仍在目标控件
        let front = bringToFront(target)
        // 办公软件的编辑区刚在按下的位置点过，焦点已在格子 / 文本框里；再把焦点设给整块编辑区会退出文本编辑
        switch target.isCanvas ? FocusState.unverified : ensureFocused(target) {
        case .gone: return (false, "failed:target-gone")
        case .focused:
            if !axTried, !target.isWebContent, !target.isCanvas {
                switch insertViaAX(text, target) {
                case .verified: return (true, "ax")
                case .unverified: return (true, "ax-unverified")
                case .failed: break
                }
            }
        case .unverified:
            break
        }
        guard front else { return (false, "failed:activate") }   // 不在前台时按键会落到别的应用

        // ② Unicode 键入（当前是输入法时跳过：合成按键可能被拼音等输入法截走）
        let kb = KeyboardProbe.current()
        let forcePaste = target.bundleID.map { forcePasteBundleIDs.contains($0) } ?? false
        if !forcePaste, !kb.inputMethodActive {
            let typed = typingSafe(text)
            if !typed.isEmpty {
                switch typeText(typed) {
                case .sent: return (true, "typing")
                case .modifiersHeld: return (false, "failed:modifiers-held")
                case .failed: break
                }
            }
        }

        // ③ 剪贴板 + ⌘V，稍后恢复原剪贴板
        switch paste(text, vKeyCode: kb.pasteKeyCode) {
        case .sent: return (true, "paste")
        case .modifiersHeld: return (false, "failed:modifiers-held")
        case .failed: return (false, "failed:paste")
        }
    }

    // MARK: ① AX

    private enum AXInsert { case verified, unverified, failed }

    private static func readState(_ el: AXUIElement) -> TextState {
        let count = VoiceAX.numberOfCharacters(el)
        // 超长文档不整段读回（只比较字符数）
        let value = (count ?? 0) <= 200_000 ? el.string(kAXValueAttribute) : nil
        return TextState(value: value, count: count, selection: VoiceAX.selectedRange(el))
    }

    private static func insertViaAX(_ text: String, _ t: TextFocus) -> AXInsert {
        guard VoiceAX.settable(t.element, kAXSelectedTextAttribute) == true else { return .failed }
        let before = readState(t.element)
        let expectedDelta = text.utf16.count - (before.selection?.length ?? 0)
        // 大文档插入可能较慢：临时放宽超时，避免「其实插进去了却超时」导致后面重复插入
        AXUIElementSetMessagingTimeout(t.element, 1.5)
        let err = AXUIElementSetAttributeValue(t.element, kAXSelectedTextAttribute as CFString, text as CFString)
        AXUIElementSetMessagingTimeout(t.element, VoiceAX.elementTimeout)
        guard err == .success || err == .cannotComplete else { return .failed }
        let deadline = Date().addingTimeInterval(err == .cannotComplete ? 1.0 : 0.3)
        repeat {
            switch compare(before, readState(t.element), expectedDelta: expectedDelta) {
            case .changed: return .verified
            case .unknown: if err == .success { return .unverified }
            case .unchanged: break
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        Log.info("[语音输入] AX 设置选中文本后内容未变化，改用键入/粘贴")
        return .failed
    }

    private static func isFocused(_ t: TextFocus) -> Bool {
        let (_, f) = VoiceAX.focusedElement(ofApp: t.pid)
        return f.map { CFEqual($0, t.element) } ?? false
    }

    // MARK: 激活 / 聚焦

    private static func bringToFront(_ t: TextFocus) -> Bool {
        let appEl = AX.app(t.pid)
        if appEl.bool(kAXFrontmostAttribute) == true { return true }
        _ = appEl.set(kAXFrontmostAttribute, vtTrue)
        _ = NSRunningApplication(processIdentifier: t.pid)?.activate(options: [])
        if let w = t.window {
            VoiceAX.timed(w)
            _ = w.perform(kAXRaiseAction)
            _ = w.set(kAXMainAttribute, vtTrue)
        }
        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline {
            if appEl.bool(kAXFrontmostAttribute) == true {
                Thread.sleep(forTimeInterval: 0.12)   // 等 key window 就位
                return true
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        return false
    }

    private enum FocusState { case focused, unverified, gone }

    private static func ensureFocused(_ t: TextFocus) -> FocusState {
        if case .gone = VoiceAX.readFrame(t.element) { return .gone }
        if isFocused(t) { return .focused }
        _ = t.element.set(kAXFocusedAttribute, vtTrue)
        Thread.sleep(forTimeInterval: 0.08)
        guard isFocused(t) else { return .unverified }
        // 很多控件获得焦点时会全选：恢复之前的光标，避免键入 / 粘贴覆盖原文
        if let count = VoiceAX.numberOfCharacters(t.element), count > 0,
           let sel = VoiceAX.selectedRange(t.element), sel.location == 0, sel.length >= count {
            var r = CFRange(location: count, length: 0)
            if let old = t.selection, old.location >= 0, old.length >= 0, old.location + old.length <= count { r = old }
            VoiceAX.setSelectedRange(t.element, r)
        }
        return .focused
    }

    // MARK: ② 键入 / ③ 粘贴

    private enum SendResult { case sent, modifiersHeld, failed }

    private static let modifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    /// 用户按着修饰键时合成按键会变成快捷键：最多等 timeout 秒让用户松开
    private static func waitForModifiersReleased(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if CGEventSource.flagsState(.hidSystemState).intersection(modifierMask).isEmpty { return true }
            Thread.sleep(forTimeInterval: 0.02)
        } while Date() < deadline
        return false
    }

    private static func typeText(_ text: String) -> SendResult {
        guard waitForModifiersReleased(timeout: 0.8) else { return .modifiersHeld }
        guard let src = CGEventSource(stateID: .privateState) else { return .failed }
        let stripped: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift, .maskSecondaryFn]
        // 先构造全部事件再发送：中途失败不会留下半截文字（否则兜底粘贴会重复）
        var pairs: [(CGEvent, CGEvent)] = []
        for chunk in chunks(text) {
            let units = Array(chunk.utf16)
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else { return .failed }
            for e in [down, up] {
                e.flags = e.flags.subtracting(stripped)
                units.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
            }
            pairs.append((down, up))
        }
        for (down, up) in pairs {
            down.post(tap: .cghidEventTap)
            usleep(2_000)
            up.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        return .sent
    }

    private static func paste(_ text: String, vKeyCode: CGKeyCode) -> SendResult {
        guard waitForModifiersReleased(timeout: 0.8) else { return .modifiersHeld }
        let keeper = ClipboardKeeper.general
        let token = keeper.writeTemporary(text)
        let r = sendChord(pastePlan(vKeyCode: vKeyCode))
        guard case .sent = r else {
            keeper.restore(token: token)
            return r
        }
        restoreQueue.asyncAfter(deadline: .now() + clipboardRestoreDelay) { keeper.restore(token: token) }
        return .sent
    }

    private static func sendChord(_ plan: [KeyStroke]) -> SendResult {
        guard let src = CGEventSource(stateID: .privateState) else { return .failed }
        var events: [CGEvent] = []
        for s in plan {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: s.keyCode, keyDown: s.down) else { return .failed }
            e.flags = e.flags.union(s.flags)
            e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
            events.append(e)
        }
        for (e, s) in zip(events, plan) {
            e.post(tap: .cghidEventTap)
            if s.delayAfter > 0 { Thread.sleep(forTimeInterval: s.delayAfter) }
        }
        // 等修饰键状态清零（最多 200ms），避免用户紧接着的真实按键被当成 ⌘ 组合
        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline {
            let hid = CGEventSource.flagsState(.hidSystemState).intersection(.maskCommand)
            let session = CGEventSource.flagsState(.combinedSessionState).intersection(.maskCommand)
            if hid.isEmpty && session.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return .sent
    }
}
