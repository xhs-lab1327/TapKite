// CursorHider.swift — 用手指时藏起鼠标指针；设置窗口接收事件的区域（都走窗口服务器的私有接口）
import Cocoa

// MARK: - 触控时隐藏鼠标指针（像 iPad：用手指时没有指针，碰到鼠标/触控板立即出现）

@_silgen_name("CGSMainConnectionID") func TapKite_CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetConnectionProperty") private func TapKite_CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32
// 窗口的事件形状（只在这块区域里接收鼠标 / 触摸）：全屏层在惯性滚动时于指针处开一个小洞，滚动事件从洞里落到下面的应用
@_silgen_name("CGSNewRegionWithRect") private func TapKite_CGSNewRegionWithRect(_ rect: UnsafePointer<CGRect>, _ out: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("CGSDiffRegion") private func TapKite_CGSDiffRegion(_ a: OpaquePointer, _ b: OpaquePointer, _ out: UnsafeMutablePointer<OpaquePointer?>) -> Int32
@_silgen_name("CGSSetWindowEventShape") private func TapKite_CGSSetWindowEventShape(_ cid: Int32, _ wid: Int32, _ region: OpaquePointer) -> Int32
@_silgen_name("CGSRegionRelease") private func TapKite_CGSRegionRelease(_ region: OpaquePointer) -> Int32

/// 设置窗口接收事件的区域（窗口坐标，左上角原点）：整个窗口去掉 hole；hole 为 nil 恢复整个窗口
@discardableResult
func setWindowEventShape(_ window: NSWindow, hole: CGRect?) -> Bool {
    let size = window.frame.size
    var full = CGRect(origin: .zero, size: size)
    var fullRegion: OpaquePointer?
    guard TapKite_CGSNewRegionWithRect(&full, &fullRegion) == 0, let fr = fullRegion else { return false }
    defer { _ = TapKite_CGSRegionRelease(fr) }
    var shape = fr
    var diffRegion: OpaquePointer?
    if var h = hole {
        var holeRegion: OpaquePointer?
        guard TapKite_CGSNewRegionWithRect(&h, &holeRegion) == 0, let hr = holeRegion else { return false }
        defer { _ = TapKite_CGSRegionRelease(hr) }
        guard TapKite_CGSDiffRegion(fr, hr, &diffRegion) == 0, let d = diffRegion else { return false }
        shape = d
    }
    defer { if let d = diffRegion { _ = TapKite_CGSRegionRelease(d) } }
    let cid = TapKite_CGSMainConnectionID()
    return TapKite_CGSSetWindowEventShape(cid, Int32(window.windowNumber), shape) == 0
}

enum CursorHider {
    private static var hidden = false
    private static var allowed = false

    /// 做过可能让指针重新露出来的操作（模拟拖放、点击、滚动）：系统 / 前台应用会把指针显示出来，
    /// 本工具却还以为它藏着。实测拖放文件后指针一直露着，直到切换桌面空间时重新确认隐藏才消失。
    /// 这种状态读不出来（CGCursorIsVisible 只反映本应用自己的隐藏计数），只能在这些操作之后主动重新确认
    private static var mayBeRevealed = false
    static func markMayBeRevealed() { mayBeRevealed = true }

    static func hide() {
        guard Settings.shared.hideCursorOnTouch else { return }
        if hidden {
            if mayBeRevealed { mayBeRevealed = false; reassert() }
            return
        }
        mayBeRevealed = false
        if !allowed {
            // 默认只有前台应用能隐藏指针；允许本应用在后台隐藏
            let cid = TapKite_CGSMainConnectionID()
            _ = TapKite_CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            allowed = true
        }
        CGDisplayHideCursor(CGMainDisplayID())
        hidden = true
    }

    static var isHidden: Bool { hidden }

    static func show(reason: String = "") {
        guard hidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        hidden = false
        if !reason.isEmpty { Log.info("显示指针：\(reason)") }
    }

    /// 前台应用切换等情况下系统可能重置指针状态：在触控模式中重新确认隐藏
    static func reassert() {
        guard hidden else { return }
        let cid = TapKite_CGSMainConnectionID()
        _ = TapKite_CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        CGDisplayShowCursor(CGMainDisplayID())
        CGDisplayHideCursor(CGMainDisplayID())
    }
}
