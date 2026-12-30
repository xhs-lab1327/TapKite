// HUDDemo — 浮层 HUD 演示（约 12 秒）
// 桌面上下文聆听（模拟音量起伏 + 逐字出现的识别文本）→ 处理中 → 成功；
// 窗口上下文（高亮假窗口，含重复触发 / 先 begin 后 highlight 的时序）→ 失败；然后退出。
// 注意：不请求任何权限、不启动录音，只读取权限状态并验证 SpeechEngine 在无会话时的空操作。
//
// 构建运行：
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/AXSupport.swift \
//   Sources/SpeechEngine.swift Sources/HUD*.swift Sources/Glow.swift Tests/HUDDemo/main.swift -o build/hud-demo && ./build/hud-demo
import Cocoa

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let hud = HUDController.shared
let speech = SpeechEngine.shared
var failures: [String] = []
let t0 = Date()

func log(_ s: String) { print(String(format: "[%5.2fs] ", Date().timeIntervalSince(t0)) + s) }
/// 在演示开始后的绝对时刻 t 执行（零容差 Timer；asyncAfter 有系统 leeway，会让时间轴漂移）
func at(_ t: TimeInterval, _ block: @escaping () -> Void) {
    let timer = Timer(fire: t0.addingTimeInterval(t), interval: 0, repeats: false) { _ in block() }
    timer.tolerance = 0
    RunLoop.main.add(timer, forMode: .common)
}
func check(_ ok: Bool, _ what: String) {
    log((ok ? "✓ " : "✗ ") + what)
    if !ok { failures.append(what) }
}
/// 当前可见的 HUD 浮层窗口（statusBar 层级）
func hudWindows() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.level == .statusBar } }

// ---- 语音引擎：只做无副作用的检查 ----
log("权限状态：\(speech.authorizationSummary)")
check(!speech.isRunning, "SpeechEngine 初始无会话")
speech.cancel()   // 无会话时为空操作
speech.finish(timeout: 0) { text in check(text.isEmpty, "无会话时 finish 回调空串（主线程：\(Thread.isMainThread)）") }

hud.prewarm()

// ---- 模拟音量 ----
var speaking = false
var phase = 0.0
let levelTimer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
    phase += 1.0 / 30
    let v: Double = speaking
        ? 0.5 + 0.22 * sin(phase * 9) * sin(phase * 2.3) + Double.random(in: -0.08...0.08)
        : 0.08 + Double.random(in: 0...0.03)
    hud.update(level: Float(min(max(v, 0), 1)))
}
RunLoop.main.add(levelTimer, forMode: .common)

/// 逐字显示 transcript
func typeOut(_ text: String, from start: TimeInterval, interval: TimeInterval) {
    let chars = Array(text)
    for i in 1...chars.count {
        at(start + Double(i - 1) * interval) { hud.update(transcript: String(chars[0..<i])) }
    }
}

let screen = NSScreen.main ?? NSScreen.screens[0]
let vis = ScreenGeometry.visibleFrameCG(screen)
log("主屏可用区域（CG）：\(vis)")

// ---- 第一幕：桌面上下文 → 处理中 → 成功 ----
let finderIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
let desktopPoint = CGPoint(x: vis.midX - 160, y: vis.midY + 140)
at(0.3) {
    log("桌面长按 @ \(desktopPoint)")
    hud.beginListening(at: desktopPoint, context: .desktop, title: "桌面", icon: finderIcon, hint: "按住说话")
}
at(0.8) { speaking = true }
typeOut("打开微信并把窗口放到左边", from: 0.9, interval: 0.14)
at(1.5) {
    let ws = hudWindows()
    check(ws.count >= 1, "聆听胶囊已显示（可见浮层 \(ws.count) 个）")
    check(ws.allSatisfy { $0.ignoresMouseEvents && !$0.canBecomeKey && !$0.isOpaque }, "浮层不拦截鼠标、不能成为 key、透明")
    if let card = ws.first(where: { $0.frame.width >= 500 }) {
        let cg = ScreenGeometry.toCG(card.frame)
        check(cg.maxY <= desktopPoint.y - 70 + 40 + 1, "桌面胶囊位于触点上方（画布底 \(Int(cg.maxY)) ≤ 触点 \(Int(desktopPoint.y)) − 70 + 留白）")
        check(vis.contains(cg), "卡片画布在屏幕可用区域内")
    }
}
at(2.9) { speaking = false; hud.setHint("说完会自动结束") }
at(3.3) { log("处理中"); hud.showProcessing() }
at(4.0) { log("成功结果"); hud.showResult(.ok("已打开「微信」，窗口已靠左")) }
// 成功：停留 1.4s + 淡出 0.28s ≈ 5.7s 完全隐藏
at(6.0) { check(hudWindows().isEmpty, "成功结果约 1.4s 后自动淡出") }

// ---- 第二幕：窗口上下文（高亮假窗口）→ 失败 ----
let fakeWindow = CGRect(x: vis.minX + vis.width * 0.22, y: vis.minY + 90,
                        width: min(760, vis.width * 0.6), height: min(480, vis.height * 0.6))
let headerPoint = CGPoint(x: fakeWindow.minX + 280, y: fakeWindow.minY + 16)
at(6.1) {
    log("窗口标题栏长按 @ \(headerPoint)，先 begin 再 highlight，并模拟重复触发")
    hud.beginListening(at: headerPoint, context: .window, title: "访达", icon: finderIcon, hint: "按住说话")
    hud.beginListening(at: headerPoint, context: .window, title: "访达", icon: finderIcon, hint: "说完会自动结束")
}
at(6.14) { hud.highlight(windowFrame: fakeWindow) }
at(6.5) { speaking = true }
typeOut("关闭所有标签页", from: 6.7, interval: 0.15)
at(7.2) {
    let ws = hudWindows()
    check(ws.count >= 2, "窗口高亮 + 聆听胶囊均显示（可见浮层 \(ws.count) 个）")
    if let hl = ws.first(where: { abs($0.frame.width - (fakeWindow.width + 60)) < 1 }) {
        let cg = ScreenGeometry.toCG(hl.frame).insetBy(dx: 30, dy: 30)
        check(abs(cg.minX - fakeWindow.minX) < 1 && abs(cg.minY - fakeWindow.minY) < 1, "高亮与目标窗口对齐（CG 坐标换算正确）")
    } else {
        check(false, "找到与目标窗口同尺寸的高亮浮层")
    }
    if let card = ws.first(where: { $0.frame.width >= 500 && $0.frame.height <= 260 }) {
        let cg = ScreenGeometry.toCG(card.frame)
        check(cg.minY >= fakeWindow.minY + 70 - 40 - 1, "窗口胶囊位于标题栏下方（画布顶 \(Int(cg.minY)) ≥ 窗口顶 \(Int(fakeWindow.minY)) + 70 − 留白）")
    }
    check(NSApp.keyWindow == nil, "没有任何浮层成为 key window")
}
at(7.9) { speaking = false }
at(8.1) { log("处理中"); hud.showProcessing() }
at(8.7) { log("失败结果"); hud.showResult(.fail("「访达」不支持关闭所有标签页")) }
at(10.0) { check(hudWindows().count >= 1, "失败结果仍在显示（约 2.6s）") }

// ---- 收尾 ----（失败：停留 2.6s + 淡出 ≈ 11.6s 完全隐藏；HUD 内部 asyncAfter 可能有 ≤10% 的系统 leeway）
at(12.2) {
    levelTimer.invalidate()
    check(hudWindows().isEmpty, "失败结果自动淡出，高亮同时取消")
    check(!speech.isRunning, "演示全程未启动录音")
    log(failures.isEmpty ? "演示完成，全部检查通过" : "演示完成，失败 \(failures.count) 项：\(failures)")
    exit(failures.isEmpty ? 0 : 1)
}

app.run()
