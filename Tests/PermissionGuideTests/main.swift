// PermissionGuideTests — 权限引导条的纯逻辑：每个隐私面板要用户做什么、引导条贴在「系统设置」窗口的哪儿、什么时候露面
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/PermissionGuideModel.swift \
//     Tests/PermissionGuideTests/main.swift -o build/permission-guide-tests && ./build/permission-guide-tests
import Foundation
import CoreGraphics

setvbuf(stdout, nil, _IOLBF, 0)

var passed = 0, failed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1 } else { failed += 1 }
    print((ok ? "  ✓ " : "  ✗ ") + what)
}
func section(_ name: String, _ body: () -> Void) {
    print("\n" + name)
    body()
}

let app = "TapKite"

section("每个面板要做什么") {
    check(PermissionGuideKind(rawValue: "Privacy_Accessibility") == .accessibility, "辅助功能的锚点认得")
    check(PermissionGuideKind(rawValue: "Privacy_Nothing") == nil, "不认识的面板不引导")
    check(PermissionGuideKind.allCases.filter(\.draggable) == [.accessibility, .screenRecording], "能拖进列表的只有辅助功能、屏幕录制")
    check(PermissionGuideKind.accessibility.instruction(app: app) == "把 **TapKite** 拖进上面的列表", "能拖的：说拖进去")
    check(PermissionGuideKind.accessibility.note != nil && PermissionGuideKind.microphone.note == nil, "能拖的多一句「已经在列表里就打开开关」，只能拨开关的没有")
    check(PermissionGuideKind.microphone.instruction(app: app).contains("开关") && !PermissionGuideKind.microphone.instruction(app: app).contains("拖"),
          "麦克风：只能拨开关，不说拖")
    check(PermissionGuideKind.automation.instruction(app: app).contains("展开"), "自动化：要展开应用那一行")
    for k in PermissionGuideKind.allCases {
        check(k.instruction(app: app).contains("**\(app)**"), "\(k)：话里点了应用的名字")
    }
}

section("贴在哪") {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let settings = CGRect(x: 300, y: 120, width: 715, height: 640)
    let r = PermissionGuideLayout.frame(settings: settings, screen: screen, draggable: true)
    check(r.width == 640 && r.height == PermissionGuideLayout.height(draggable: true), "宽度封顶 640，高度按能不能拖")
    check(r.maxX == settings.maxX - 12 && r.maxY == settings.maxY - 12, "贴在窗口里面的右下，离边 12（实际 \(r)）")
    check(settings.contains(r), "整条都在窗口里面")
    let narrow = PermissionGuideLayout.frame(settings: CGRect(x: 300, y: 120, width: 500, height: 600), screen: screen, draggable: false)
    check(narrow.width == 476 && narrow.height == PermissionGuideLayout.height(draggable: false), "窗口窄：跟着窗口窄，只能拨开关的矮一些")
    let tiny = PermissionGuideLayout.frame(settings: CGRect(x: 600, y: 300, width: 300, height: 400), screen: screen, draggable: true)
    check(tiny.width == 340 && abs(tiny.midX - 750) < 0.5, "窗口比引导条还窄：保持最小宽度，和窗口居中")
    let off = PermissionGuideLayout.frame(settings: CGRect(x: 1200, y: 700, width: 715, height: 640), screen: screen, draggable: true)
    check(screen.contains(off), "窗口有一半在屏幕外：引导条留在屏幕里（实际 \(off)）")
}

section("什么时候露面") {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let win = CGRect(x: 300, y: 120, width: 715, height: 640)
    typealias R = PermissionGuideRule
    func step(granted: Bool = false, window: CGRect? = win, front: R.Front = .settings, seen: Bool = true, elapsed: TimeInterval = 3) -> R.Step {
        R.step(kind: .accessibility, granted: granted, window: window, screen: screen, front: front, seen: seen, elapsed: elapsed)
    }
    check(step(window: nil, seen: false, elapsed: 1) == .wait, "「系统设置」还没出来：等")
    check(step(window: nil, seen: false, elapsed: 13) == .end, "等了 12 秒还没出来：不引导了")
    if case .show(let r) = step() { check(win.contains(r), "窗口在最前面：贴上去") } else { check(false, "窗口在最前面：贴上去") }
    check(step(front: .other) == .hide, "切到了别的应用：先藏起来")
    check(step(window: nil, seen: true) == .end, "窗口关了：结束")
    check(step(granted: true) == .done, "开好了：收尾")
    check(step(granted: true, window: nil, front: .other) == .done, "开好了优先于别的情况")
    check(step(elapsed: 301) == .end, "挂了 5 分钟：结束")
}

print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 项通过，\(failed) 项失败")
exit(failed == 0 ? 0 : 1)
