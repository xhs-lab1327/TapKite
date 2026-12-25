// SpaceGuardTests — 「所有桌面都在」的面板被钉在一个桌面上时补得回来（Core.swift 的 SpaceGuard）
//
// 2026-12-08：Agent 跑了 killall Dock 之后，当时收着的胶囊 / 光环面板被系统钉在了一个桌面上，换到别的桌面长按就看不见胶囊。
// 这里不重启程序坞：开一个看不见的面板（屏幕外、透明度 0.01），用私有接口把它从别的桌面拿掉、只留一个不是当前的桌面，
// 做出同样的状态，再看 ensureVisible（拿到前面时发现不在当前桌面）和 rejoinAll（程序坞重启后）能不能把它补回到所有桌面。
// 不写本机 TapKite 的日志。
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Tests/SpaceGuardTests/main.swift \
//   -o build/space-guard-tests && ./build/space-guard-tests
import Cocoa
@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopySpacesForWindows") func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSRemoveWindowsFromSpaces") func CGSRemoveWindowsFromSpaces(_ cid: Int32, _ wids: CFArray, _ spaces: CFArray)
@_silgen_name("CGSGetActiveSpace") func CGSGetActiveSpace(_ cid: Int32) -> UInt64
Log.toFile = false
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let cid = CGSMainConnectionID()
func spaces(_ w: NSWindow) -> [UInt64] { (CGSCopySpacesForWindows(cid, 7, [NSNumber(value: w.windowNumber)] as CFArray)?.takeRetainedValue() as? [NSNumber] ?? []).map { $0.uint64Value } }
func spin(_ s: Double = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
var failed = 0
func check(_ ok: Bool, _ s: String) { print(ok ? "✓" : "✗", s); if !ok { failed += 1 } }
func make() -> NSPanel {
    let p = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 20, height: 20), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    p.alphaValue = 0.01
    p.orderFrontRegardless(); spin()
    return p
}
func breakIt(_ p: NSPanel) -> Int {
    let all = spaces(p), active = CGSGetActiveSpace(cid)
    let keep = all.first { $0 != active } ?? active
    p.orderOut(nil)
    CGSRemoveWindowsFromSpaces(cid, [NSNumber(value: p.windowNumber)] as CFArray, all.filter { $0 != keep }.map { NSNumber(value: $0) } as CFArray)
    spin()
    return all.count
}
// 1. 拿到前面时发现不在当前桌面
let a = make()
let n = breakIt(a)
check(spaces(a).count == 1, "做出来了：只剩一个桌面 \(spaces(a))")
a.orderFrontRegardless()
let ok = SpaceGuard.ensureVisible(a, "测试面板")
check(!ok, "拿到前面时发现不在当前桌面：ensureVisible 报 false、开始修")
spin(0.4)
check(a.isOnActiveSpace && spaces(a).count == n, "修好了：在当前桌面，\(n) 个桌面都在 \(spaces(a))")
check(SpaceGuard.ensureVisible(a, "测试面板"), "好好的窗口：ensureVisible 什么都不做")
check(a.collectionBehavior.contains(.canJoinAllSpaces), "canJoinAllSpaces 加回来了")
a.orderOut(nil)
// 2. 程序坞重启后统一补（收着的窗口）
let b = make()
_ = breakIt(b)
SpaceGuard.rejoinAll()
spin(0.4)
check(spaces(b).count == n, "rejoinAll：收着的窗口也补回所有桌面 \(spaces(b))")
b.orderFrontRegardless(); spin(0.2)
check(b.isOnActiveSpace, "之后拿出来就在当前桌面")
b.orderOut(nil)
print(failed == 0 ? "全部通过" : "失败 \(failed) 项")
exit(failed == 0 ? 0 : 1)
