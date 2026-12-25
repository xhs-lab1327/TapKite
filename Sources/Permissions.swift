// Permissions.swift — AI 助手要用的系统权限：屏幕录制、自动化（Apple 事件）、文件夹
// Agent 是 TapKite 启动的子进程，系统把它的截图 / osascript / 读文件都算在本应用头上，
// 事先在设置里授权，就不会在任务做到一半时才弹窗（第一次截图也不会因此失败）。
import Cocoa
import CoreGraphics

enum AIPermissions {
    enum State: Equatable {
        case granted, denied, notDetermined
        /// 自动化：目标应用没在运行，查不到
        case unknown
    }

    // MARK: 屏幕录制

    static var screenRecording: State { CGPreflightScreenCaptureAccess() ? .granted : .notDetermined }

    /// 第一次调用会弹系统授权框；之后系统只认设置里的开关，打开隐私设置
    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { openPane("Privacy_ScreenCapture") }
    }

    // MARK: 自动化

    struct AutomationTarget: Identifiable, Hashable {
        let bundleID: String
        let name: String
        let purpose: String
        var id: String { bundleID }
    }

    /// 已安装的目标：系统事件、访达、浏览器、办公软件和常用的系统应用
    static var automationTargets: [AutomationTarget] {
        let all = [
            AutomationTarget(bundleID: "com.apple.systemevents", name: "系统事件", purpose: "读取前台应用、窗口，模拟按键"),
            AutomationTarget(bundleID: "com.apple.finder", name: "访达", purpose: "读取选中的文件、当前文件夹"),
            AutomationTarget(bundleID: "com.apple.Safari", name: "Safari 浏览器", purpose: "读取当前网页的地址与正文"),
            AutomationTarget(bundleID: "com.google.Chrome", name: "Google Chrome", purpose: "读取当前网页的地址与正文"),
            AutomationTarget(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge", purpose: "读取当前网页的地址与正文"),
            AutomationTarget(bundleID: "company.thebrowser.Browser", name: "Arc", purpose: "读取当前网页的地址与正文"),
            AutomationTarget(bundleID: "com.microsoft.Excel", name: "Microsoft Excel", purpose: "读写单元格，按语音指令求和、排序、填表"),
            AutomationTarget(bundleID: "com.microsoft.Powerpoint", name: "Microsoft PowerPoint", purpose: "读写幻灯片里的文字"),
            AutomationTarget(bundleID: "com.microsoft.Word", name: "Microsoft Word", purpose: "读写文稿内容"),
            AutomationTarget(bundleID: "com.apple.iWork.Numbers", name: "Numbers 表格", purpose: "读写单元格"),
            AutomationTarget(bundleID: "com.apple.iWork.Keynote", name: "Keynote 讲演", purpose: "读写幻灯片里的文字"),
            AutomationTarget(bundleID: "com.apple.iWork.Pages", name: "Pages 文稿", purpose: "读写文稿内容"),
            AutomationTarget(bundleID: "com.apple.mail", name: "邮件", purpose: "读取选中的邮件，写草稿"),
            AutomationTarget(bundleID: "com.apple.Notes", name: "备忘录", purpose: "查找、新建备忘录"),
            AutomationTarget(bundleID: "com.apple.iCal", name: "日历", purpose: "查看、添加日程"),
            AutomationTarget(bundleID: "com.apple.reminders", name: "提醒事项", purpose: "查看、添加提醒"),
        ]
        return all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }

    /// ask = true 时可能弹系统授权框并阻塞到用户选择：不要在主线程调用
    static func automation(_ bundleID: String, ask: Bool) -> State {
        var addr = AEAddressDesc()
        let created = bundleID.withCString { p in AECreateDesc(DescType(typeApplicationBundleID), p, strlen(p), &addr) }
        guard created == noErr else { return .unknown }
        defer { AEDisposeDesc(&addr) }
        switch AEDeterminePermissionToAutomateTarget(&addr, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown   // procNotFound：没在运行
        }
    }

    /// 目标没运行就先在后台打开（不激活），等它能接收 Apple 事件再请求授权，问完退出它；
    /// openPaneIfDenied：拒绝过的（系统不会再弹框）打开隐私设置
    static func requestAutomation(_ t: AutomationTarget, openPaneIfDenied: Bool = true, completion: @escaping (State) -> Void) {
        let ask = { (launched: NSRunningApplication?) in
            DispatchQueue.global(qos: .userInitiated).async {
                // 刚打开的应用（Office 要好几秒）还收不到 Apple 事件时查到的是「没在运行」：等一会儿再问
                var s = automation(t.bundleID, ask: true)
                let deadline = Date().addingTimeInterval(launched == nil ? 0 : 20)
                while s == .unknown, Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.5)
                    s = automation(t.bundleID, ask: true)
                }
                Log.info("自动化授权（\(t.name)）：\(s)")
                DispatchQueue.main.async {
                    launched?.terminate()
                    if s == .denied, openPaneIfDenied { openPane("Privacy_Automation") }
                    completion(s)
                }
            }
        }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: t.bundleID).isEmpty { ask(nil); return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: t.bundleID) else { completion(.unknown); return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.hides = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { app, _ in
            DispatchQueue.main.async {
                guard let app else { completion(.unknown); return }
                ask(app)
            }
        }
    }

    // MARK: 文件夹（桌面 / 文稿 / 下载）

    /// 系统没有不弹窗的查询接口：用户点过「授权」之后才去读目录判断（已决定的不会再弹）
    private static let foldersAskedKey = "aiFoldersAsked"
    static let folders: [(name: String, url: URL)] = {
        let fm = FileManager.default
        return [("桌面", .desktopDirectory), ("文稿", .documentDirectory), ("下载", .downloadsDirectory)]
            .compactMap { n, d in fm.urls(for: d, in: .userDomainMask).first.map { (n, $0) } }
    }()

    static var foldersState: State {
        guard UserDefaults.standard.bool(forKey: foldersAskedKey) else { return .notDetermined }
        return folders.allSatisfy(readable) ? .granted : .denied
    }

    /// 依次读三个文件夹，系统逐个弹框；会阻塞，不要在主线程调用
    static func requestFolders(completion: @escaping (State) -> Void) {
        let alreadyAsked = UserDefaults.standard.bool(forKey: foldersAskedKey)
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = folders.map(readable).allSatisfy { $0 }
            DispatchQueue.main.async {
                UserDefaults.standard.set(true, forKey: foldersAskedKey)
                if !ok, alreadyAsked { openPane("Privacy_FilesAndFolders") }
                completion(ok ? .granted : .denied)
            }
        }
    }

    private static func readable(_ f: (name: String, url: URL)) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: f.url.path)) != nil
    }

    /// 打开「系统设置」的这个隐私面板，并在那个窗口上贴引导条（要做什么；能拖的那两项可以直接把本应用拖进列表）
    static func openPane(_ anchor: String) {
        guard let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(u)
        PermissionGuide.shared.begin(anchor: anchor)
    }
}
