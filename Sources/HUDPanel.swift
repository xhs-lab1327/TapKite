// HUDPanel.swift — 浮层的面板：胶囊、波纹、光环共用的（HUDPanel），和 AI 说话时盖在胶囊上接点击的（HUDInputPanel）
import Cocoa

/// 所有浮层共用：无边框、不激活、不拦截鼠标/触摸、透明、不成为 key/main window
final class HUDPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// AI 说话时盖在胶囊正上方、和胶囊一样大的透明小面板（比胶囊高一层，胶囊的面板会被反复提到最前）：
/// 整个胶囊是点击区，点一下改用打字。不成为 key，不抢键盘焦点。胶囊本身（底色、描边、声纹、小圆钮的图标）还是画布面板画的
final class HUDInputPanel: NSPanel {
    private let switcher = HUDClickView()
    var onSwitch: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = false   // 明确设成 false：整块都接点击（默认会按透明度放行，透明的点击区就点不中）
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        contentView = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        switcher.toolTip = "改用打字"
        switcher.onClick = { [weak self] in self?.onSwitch?() }
        contentView?.addSubview(switcher)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// AI 说话时：整个胶囊可点（frame 是胶囊外框，NS 坐标）
    func showSwitcher(_ frame: NSRect) {
        if self.frame != frame { setFrame(frame, display: false) }
        contentView?.frame = NSRect(origin: .zero, size: frame.size)
        switcher.frame = NSRect(origin: .zero, size: frame.size)
        alphaValue = 1
        if !isVisible { orderFrontRegardless() }
        SpaceGuard.ensureVisible(self, "AI 胶囊的点击区")
    }

    func hide() {
        if isVisible { orderOut(nil) }
    }
}

/// 只接点击的透明视图（所在面板不是 key 时，第一下也算数）
fileprivate final class HUDClickView: NSView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
