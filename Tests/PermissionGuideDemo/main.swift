// PermissionGuideDemo — 权限引导条的演示：打开「系统设置」的某个隐私面板，把引导条贴上去。
// 不改任何权限：不管开没开都贴（演示程序自己的权限状态不算数），条上的应用是装好的那一份 TapKite
// （没装就用访达），能拖的那两项可以真的拖进列表试。「系统设置」窗口关了、或者按 Ctrl-C 退出。
//
//   build/permission-guide-demo [accessibility|screen|microphone|speech|automation|files]   默认 accessibility
//   build/permission-guide-demo snapshot <目录>     离屏把各个样子画成 PNG（不开窗口）
//
// 构建：
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/AXSupport.swift \
//   Sources/PermissionGuideModel.swift Sources/PermissionGuide.swift Tests/PermissionGuideDemo/main.swift -o build/permission-guide-demo
import Cocoa

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let installed = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/TapKite.app")
PermissionGuide.bundleURL = FileManager.default.fileExists(atPath: installed.path) ? installed
    : URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

let args = CommandLine.arguments
if args.count >= 3, args[1] == "snapshot" {
    PermissionGuide.snapshot(to: URL(fileURLWithPath: args[2], isDirectory: true))
    print("已写到 \(args[2])")
    exit(0)
}

let kinds: [String: PermissionGuideKind] = ["accessibility": .accessibility, "screen": .screenRecording, "microphone": .microphone,
                                            "speech": .speech, "automation": .automation, "files": .files]
let kind = kinds[args.count >= 2 ? args[1] : "accessibility"] ?? .accessibility
print("打开「系统设置」的 \(kind.rawValue)，贴上引导条（应用：\(PermissionGuide.appName)）。关掉「系统设置」的窗口就退出")
if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.rawValue)") { NSWorkspace.shared.open(u) }
PermissionGuide.shared.begin(anchor: kind.rawValue, demo: true)
// 引导结束了（窗口关了、点了返回、等太久）就退出
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
    if !PermissionGuide.shared.isActive { exit(0) }
}
app.run()
