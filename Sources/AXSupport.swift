// AXSupport.swift — Accessibility 基础封装（所有模块共用）
// 约定：AX 调用可能阻塞（目标应用无响应时），调用方应尽量在后台队列执行；
// 本文件创建的元素都设置了消息超时，避免无限卡住。
import Cocoa
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 弹出系统「辅助功能」授权提示
    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static let systemWide: AXUIElement = {
        let e = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(e, 0.3)
        return e
    }()

    static func app(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 0.5)
        return e
    }

    /// 屏幕坐标（CG，左上角原点）处的 UI 元素
    static func element(at p: CGPoint) -> AXUIElement? {
        var el: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &el)
        return err == .success ? el : nil
    }

    /// 应用的当前窗口：焦点窗口 → 主窗口 → 第一个标准窗口
    static func focusedWindow(of pid: pid_t) -> AXUIElement? {
        let a = app(pid)
        if let w = a.element(kAXFocusedWindowAttribute) { return w }
        if let w = a.element(kAXMainWindowAttribute) { return w }
        return a.elements(kAXWindowsAttribute).first { $0.subrole == kAXStandardWindowSubrole }
            ?? a.elements(kAXWindowsAttribute).first
    }

    /// 估算窗口 Header（标题栏 + 工具栏/标签栏）高度。
    /// 依据：红绿灯按钮在 Header 中垂直居中，所以 Header 高 ≈ 2 × 关闭按钮中心到窗口顶边的距离。
    static func headerHeight(of window: AXUIElement, frame: CGRect) -> CGFloat {
        var h: CGFloat = 0
        // 关闭按钮位置必须落在窗口顶部区域内才可信（自绘标题栏的应用，如网易云音乐，会报告无效位置）
        if let close = window.element(kAXCloseButtonAttribute), let cf = close.frame, cf.height > 0,
           cf.midY > frame.minY, cf.midY < frame.minY + 60, cf.midX > frame.minX, cf.midX < frame.maxX {
            h = (cf.midY - frame.minY) * 2
        }
        let customChrome = h <= 0
        for c in window.children {
            guard let r = c.role, let f = c.frame else { continue }
            let top = f.minY - frame.minY
            if r == kAXToolbarRole, top < 40 { h = max(h, f.maxY - frame.minY) }
            // 紧贴标题栏下方的标签栏（终端、访达等）也算 Header
            if r == kAXTabGroupRole, top >= 0, top <= 64, f.height <= 44 { h = max(h, f.maxY - frame.minY) }
        }
        if customChrome && h <= 0 { h = 56 }   // 自绘标题栏：顶栏通常较高
        return min(max(h, 24), 96)
    }

    /// 由窗口元素构造 WindowTarget
    static func windowTarget(_ window: AXUIElement) -> WindowTarget? {
        guard let pid = window.pid, let frame = window.frame else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        return WindowTarget(element: window, pid: pid, windowID: window.windowID, frame: frame,
                            appName: app?.localizedName ?? "应用", bundleID: app?.bundleIdentifier)
    }
}

extension AXUIElement {
    func rawAttribute(_ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &v) == .success else { return nil }
        return v
    }

    func element(_ name: String) -> AXUIElement? {
        guard let v = rawAttribute(name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    func elements(_ name: String) -> [AXUIElement] {
        guard let v = rawAttribute(name), CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
        return (v as! [AnyObject]).compactMap { o in
            CFGetTypeID(o) == AXUIElementGetTypeID() ? (o as! AXUIElement) : nil
        }
    }

    func string(_ name: String) -> String? { rawAttribute(name) as? String }
    func bool(_ name: String) -> Bool? { (rawAttribute(name) as? NSNumber)?.boolValue }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }
    var title: String? { string(kAXTitleAttribute) }
    var parent: AXUIElement? { element(kAXParentAttribute) }
    var children: [AXUIElement] { elements(kAXChildrenAttribute) }

    var position: CGPoint? {
        guard let v = rawAttribute(kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    var size: CGSize? {
        guard let v = rawAttribute(kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    /// CG 全局坐标（左上角原点）
    var frame: CGRect? {
        guard let p = position, let s = size else { return nil }
        return CGRect(origin: p, size: s)
    }

    var pid: pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(self, &p) == .success ? p : nil
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return (_AXUIElementGetWindow(self, &id) == .success && id != 0) ? id : nil
    }

    @discardableResult
    func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, name as CFString, value) == .success
    }

    @discardableResult
    func setPosition(_ p: CGPoint) -> Bool {
        var p = p
        guard let v = AXValueCreate(.cgPoint, &p) else { return false }
        return set(kAXPositionAttribute, v)
    }

    @discardableResult
    func setSize(_ s: CGSize) -> Bool {
        var s = s
        guard let v = AXValueCreate(.cgSize, &s) else { return false }
        return set(kAXSizeAttribute, v)
    }

    @discardableResult
    func perform(_ action: String) -> Bool {
        AXUIElementPerformAction(self, action as CFString) == .success
    }

    /// 元素所在的窗口（自身是窗口则返回自身）
    var containingWindow: AXUIElement? {
        if role == kAXWindowRole { return self }
        if let w = element(kAXWindowAttribute) { return w }
        var cur = parent
        var depth = 0
        while let c = cur, depth < 40 {
            if c.role == kAXWindowRole { return c }
            cur = c.parent
            depth += 1
        }
        return nil
    }
}
