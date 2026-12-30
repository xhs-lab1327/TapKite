// EscKeyWatch.swift — 听的时候接住 esc
import Cocoa

final class EscKeyWatch {
    /// 听 / 收尾时接住 esc 的事件 tap（只在这时开着）
    private var escTap: CFMachPort?
    /// 这会儿按 esc 有东西可取消
    private let cancellable: () -> Bool
    /// 按了 esc（主线程，还在 tap 的回调里：只做马上要做的，其余排到后面）
    private let cancel: () -> Void

    init(cancellable: @escaping () -> Bool, cancel: @escaping () -> Void) {
        self.cancellable = cancellable
        self.cancel = cancel
    }

    /// 听的时候按 esc：取消，说过的话也不要。接住这次 esc，前台应用不会收到（不会顺带退出全屏、关掉对话框）
    func setEscWatch(_ on: Bool) {
        if on, !TouchLayer.shared.hasGlobalAccess() { return }
        if on, escTap == nil {
            let cb: CGEventTapCallBack = { _, type, ev, refcon in
                // 在监听线程上：听的这段时间，别的键一律当场放行，打字不等主线程。只有 esc 要问，问不到就先接住，主线程有空了照样取消
                let me = Unmanaged<EscKeyWatch>.fromOpaque(refcon!).takeUnretainedValue()
                let pass = Unmanaged.passUnretained(ev)
                guard type == .tapDisabledByTimeout || type == .tapDisabledByUserInput || ev.getIntegerValueField(.keyboardEventKeycode) == 53 else { return pass }
                let copy = ev.copy() ?? ev
                let q = MainQuestion()
                MainRelay.post {
                    q.begin()
                    _ = q.finish(me.handleKey(type, copy) != nil)
                }
                guard type == .keyDown else { return pass }
                if let a = q.wait(until: .now() + PointerGate.askLimit) { return a ? pass : nil }
                if case .answered(let a) = q.leave(delivered: false) { return a ? pass : nil }
                return nil
            }
            escTap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                       eventsOfInterest: 1 << CGEventMask(CGEventType.keyDown.rawValue),
                                       callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque())
            guard let t = escTap else { Log.info("esc 取消：创建事件 tap 失败"); return }
            TapThread.shared.add(t)
        }
        if let t = escTap { CGEvent.tapEnable(tap: t, enable: on) }
    }

    func handleKey(_ type: CGEventType, _ ev: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(ev)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard TouchLayer.shared.hasGlobalAccess() else {
                if let t = escTap { CFMachPortInvalidate(t); escTap = nil }
                TouchLayer.shared.stop(accessRevoked: true)
                return pass
            }
            if cancellable(), let t = escTap { CGEvent.tapEnable(tap: t, enable: true) }
            return pass
        }
        let mods: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard type == .keyDown, ev.getIntegerValueField(.keyboardEventKeycode) == 53, ev.flags.intersection(mods).isEmpty,
              !EventSynth.isSynthetic(ev), cancellable() else { return pass }
        cancel()
        return nil
    }

    /// 权限撤回了：拆掉
    func drop() {
        if let t = escTap { CFMachPortInvalidate(t); escTap = nil }
    }
}
