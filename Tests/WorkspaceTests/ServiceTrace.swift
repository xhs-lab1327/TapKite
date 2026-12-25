// 逐帧取当前测试窗口的像素，依赖项和登录均为离线替身。所有鼠标事件仅投递给本进程的窗口。
import AppKit

extension WorkspaceChecks {
    static func serviceTrace(_ appearance: NSAppearance?, dest: URL) throws {
        let app = NSApp as! WorkspaceCheckApplication
        var probes = [WorkspaceServiceProbe.Reply]()
        var installs = [WorkspaceServiceProbe.Reply]()
        var starts = [WorkspaceServiceProbe.WarmReply]()
        let service = WorkspaceServiceProbe(check: { _, reply in probes.append(reply) },
            install: { _, reply in installs.append(reply); return {} },
            warm: { starts.append($0) })
        let m = SettingsModel(preview: true, serviceProbe: service)
        m.navigate(.ai)
        let w = SettingsWindowController.makeWindow(model: m, history: History(dir: nil), create: WorkspaceOffscreenWindow.make)
        w.appearance = appearance
        w.setContentSize(NSSize(width: 1060, height: 680))
        w.setFrameOrigin(NSPoint(x: -6440, y: -6340))
        w.orderBack(nil)
        app.eventWindow = w
        defer { app.eventWindow = nil; w.orderOut(nil) }
        let input = Input(w: w, m: m, app: app)
        let folder = dest.appendingPathComponent("trace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var events = [[String: Any]](), frames = [[String: Any]]()
        let zero = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { (ProcessInfo.processInfo.systemUptime - zero) }
        func event(_ action: String) {
            events.append(["t": elapsed(), "action": action, "hint": m.agentInfo,
                           "ready": m.canUseCurrentService, "probes": probes.count, "installs": installs.count,
                           "starts": starts.count])
        }
        func record(_ duration: Double) throws {
            let until = elapsed() + duration
            repeat {
                let tick = elapsed()
                pump(0.03)
                let name = String(format: "frame-%04d", frames.count)
                let stamp = elapsed()
                try save(w, to: folder, name: name)
                frames.append(["t": stamp, "file": name + ".png", "ready": m.canUseCurrentService, "hint": m.agentInfo])
                if tick + 0.10 > elapsed() { pump(max(0.001, tick + 0.10 - elapsed())) }
            } while elapsed() < until
        }
        m.rewriteAgent = "codex"
        m.refreshAgent(.codex, signedIn: true)
        event("开始本机检查，模拟组件未响应")
        try record(3.35)
        check(m.agentInfo.contains("超时") && !m.canUseCurrentService && probes.count == 1, "三秒后本机检查超时")
        probes.first?(.success(()))
        check(m.agentInfo.contains("超时") && !m.canUseCurrentService, "旧回复不解除超时")
        event("第一轮检查迟到，仍未就绪")
        try record(1)
        input.click(281, 389)
        check(m.service.phase == .checking && probes.count == 2, "点击重查本机组件")
        event("点击重新检查，未启动服务或下载")
        try record(0.64)
        probes.last?(.failure(ACPRewriteError.startFailed(.codex, "缺少组件")))
        check(m.service.phase == .missing && m.service.canPrepare && installs.isEmpty, "准备依赖明确同意")
        event("本机检查返回缺少组件")
        try record(1.7)
        input.click(302, 406)
        check(m.service.phase == .preparing && installs.count == 1, "点击准备本机服务")
        event("点击准备本机服务，使用本机替身")
        try record(1.1)
        installs.last?(.success(()))
        check(m.agentReady, "替身准备成功")
        event("组件准备完毕")
        try record(1.0)
        m.warmExistingService()
        event("模拟已有安装的启动预热")
        try record(1.0)
        starts.last?(.codex, false)
        probes.last?(.success(()))
        check(!m.canUseCurrentService && m.service.phase == .startFailed, "文件齐全但未启动，保持阻断")
        event("启动失败，文件检查成功，AI 手势仍禁用")
        try record(1.9)
        // 启动失败时会另起一行说明仍然禁用的手势，按钮位于第二行下方。
        input.click(281, 405)
        check(m.service.phase == .warming && starts.count == 2, "点击启动失败后的重新检查")
        event("点击重新检查，重新启动服务替身")
        try record(0.96)
        starts.last?(.codex, true)
        check(!m.canUseCurrentService && m.service.phase == .checking, "就绪前仍有组件检查")
        event("启动成功，等待本机组件复核")
        try record(0.74)
        probes.last?(.success(()))
        check(m.canUseCurrentService && m.service.phase == .ready, "两项通过后才允许 AI 手势")
        event("复核通过，等待用户下一次手势")
        try record(1.35)
        let trace: [String: Any] = ["events": events, "frames": frames, "duration": elapsed(),
                                     "window": [1060, 680], "scale": w.backingScaleFactor,
                                     "source": "离屏 AppKit 窗口，窗口内输入，登录、检查、准备与启动使用离线替身"]
        try JSONSerialization.data(withJSONObject: trace, options: [.prettyPrinted, .sortedKeys])
            .write(to: dest.appendingPathComponent("events.json"))
    }
}
