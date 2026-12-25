import Cocoa
import SwiftUI

/// 局部按住手势，覆盖练习桌面或预览按钮。只接收本窗口已分发的事件，
/// 不申请辅助功能或输入监控，不创建全局事件监听器，不向系统合成点击。
struct PracticeHold: NSViewRepresentable {
    enum Input: Equatable { case primary, secondary, keyboard(UInt16), accessibility }
    enum Event {
        case down(CGPoint?, Input)
        case up
        case cancel
        case movedAway
        case inactive
    }

    let label: String
    var keyboardFocus = false
    let receive: (Event) -> Void

    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.setAccessibilityElement(true)
        surface.setAccessibilityRole(.button)
        surface.setAccessibilityHelp("按住空格键或回车键，松开结束，Esc 取消。使用旁白时激活一次开始，再次激活结束。")
        surface.focusRingType = .exterior
        surface.initialFocus = keyboardFocus
        return surface
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.receive = receive
        view.setAccessibilityLabel(label)
    }

    final class Surface: NSView {
        var receive: ((Event) -> Void)?
        var initialFocus = false
        private var active: Input?
        private var physicalRight = false
        private var origin = CGPoint.zero
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
                center.addObserver(self, selector: #selector(deactivate), name: name, object: window)
            }
            for name in [NSApplication.willResignActiveNotification, NSApplication.willHideNotification, NSApplication.willTerminateNotification, .workspaceHidden] {
                center.addObserver(self, selector: #selector(deactivate), name: name, object: nil)
            }
            if initialFocus {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let window = self.window, self.initialFocus else { return }
                    window.makeFirstResponder(self)
                }
            }
        }

        @objc private func deactivate() {
            active = nil
            receive?(.inactive)
        }

        override func resignFirstResponder() -> Bool {
            if active != nil { cancelOperation(nil) }
            return super.resignFirstResponder()
        }
        override func cancelOperation(_ sender: Any?) {
            active = nil
            receive?(.cancel)
        }

        private func begin(_ input: Input, at point: CGPoint? = nil, right: Bool = false) {
            guard let window, window.isKeyWindow else { return }
            if let active {
                // 丢失抬起事件时，只允许同一物理按键重新开始，旧手势按取消处理。
                guard active == input && right == physicalRight else { return }
                cancelOperation(nil)
            }
            window.makeFirstResponder(self)
            active = input
            physicalRight = right
            origin = point ?? .zero
            receive?(.down(point, input))
        }

        private func end(_ input: Input) {
            guard active == input else { return }
            active = nil
            receive?(.up)
        }

        private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        private func drag(_ event: NSEvent) {
            guard (active == .primary || active == .secondary), (event.buttonNumber==1) == physicalRight else { return }
            let p = local(event)
            if hypot(p.x - origin.x, p.y - origin.y) > 12 {
                active = nil
                receive?(.movedAway)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .option, .shift]).isEmpty else { return }
            begin(event.modifierFlags.contains(.control) ? .secondary : .primary, at: local(event))
        }
        override func rightMouseDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .option, .shift]).isEmpty else { return }
            begin(.secondary, at: local(event),right:true)
        }
        override func mouseDragged(with event: NSEvent) { drag(event) }
        override func rightMouseDragged(with event: NSEvent) { drag(event) }
        override func mouseUp(with event: NSEvent) {
            guard !physicalRight else { return }
            drag(event)
            end(active == .secondary ? .secondary : .primary)
        }
        override func rightMouseUp(with event: NSEvent) {
            guard physicalRight else { return }
            drag(event)
            end(.secondary)
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { return cancelOperation(nil) }
            guard [36, 49, 76].contains(event.keyCode),
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            else { return super.keyDown(with: event) }
            if !event.isARepeat { begin(.keyboard(event.keyCode)) }
        }
        override func keyUp(with event: NSEvent) {
            guard active == .keyboard(event.keyCode) else { return super.keyUp(with: event) }
            end(.keyboard(event.keyCode))
        }
        override func accessibilityPerformPress() -> Bool {
            if active == .accessibility { end(.accessibility) } else { begin(.accessibility) }
            return true
        }
    }
}

/// 取消是录音期间唯一的按钮。用 AppKit 的光标矩形和跟踪区给出悬停反馈，
/// 不接管点击，按键、鼠标和旁白仍由原生 Button 处理。
struct PracticeCancelPointer: NSViewRepresentable {
    @Binding var hovered: Bool

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region,context: Context) {
        view.highlight = { hovered = $0 }
    }

    final class Region: NSView {
        var highlight: ((Bool) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds,cursor:.pointingHand)
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if trackingAreas.isEmpty {
                addTrackingArea(NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.inVisibleRect,.activeInKeyWindow],owner:self))
            }
        }
        override func mouseEntered(with event: NSEvent) { highlight?(true) }
        override func mouseExited(with event: NSEvent) { highlight?(false) }
    }
}
