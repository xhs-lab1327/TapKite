// Core.swift — 共享类型与基础设施
// ⚠️ 所有模块都依赖本文件定义的类型。修改公共类型时必须同步所有调用方。
import Cocoa
import ApplicationServices

// MARK: - 语音上下文

enum VoiceContextKind: String {
    case desktop   // 长按桌面触发
    case window    // 长按窗口 Header 触发
}

/// 被长按的目标窗口（在触发瞬间捕获，整个语音会话期间不重新绑定）
struct WindowTarget {
    let element: AXUIElement
    let pid: pid_t
    let windowID: CGWindowID?
    /// 全局坐标，左上角原点（与 CoreGraphics / Accessibility 一致）
    var frame: CGRect
    let appName: String
    let bundleID: String?
    /// 长按的是全屏窗口的标题栏（鼠标移到屏幕顶上时系统画出来的那条）
    var isFullScreen = false

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }

    /// 浏览器：系统里登记为能打开 https 网址的应用（Safari、Chrome、Arc……不用写死列表）
    var isBrowser: Bool {
        guard let mine = app?.bundleURL?.standardizedFileURL, let probe = URL(string: "https://www.apple.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).contains { $0.standardizedFileURL == mine }
    }
}

enum VoiceContext {
    case desktop
    case window(WindowTarget)

    var kind: VoiceContextKind {
        switch self {
        case .desktop: return .desktop
        case .window: return .window
        }
    }

    var windowTarget: WindowTarget? {
        if case .window(let w) = self { return w }
        return nil
    }
}

// MARK: - 应用条目

struct AppEntry: Hashable {
    /// 界面显示名（优先中文本地化名，如「微信」「访达」）
    let displayName: String
    let bundleURL: URL
    let bundleID: String?
    /// 所有可用于匹配的名称：本地化名、英文名、文件名、别名……
    let names: [String]

    static func == (a: AppEntry, b: AppEntry) -> Bool { a.bundleURL.standardizedFileURL.path == b.bundleURL.standardizedFileURL.path }
    func hash(into h: inout Hasher) { h.combine(bundleURL.standardizedFileURL.path) }

    /// 正在运行的实例（同 bundleID 优先，其次按路径）
    var runningInstances: [NSRunningApplication] {
        let path = bundleURL.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.filter { app in
            if let id = bundleID, let aid = app.bundleIdentifier, id == aid { return true }
            return app.bundleURL?.standardizedFileURL.path == path
        }
    }
}

// MARK: - 指令

enum WindowAction: String, CaseIterable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case maximize        // 铺满可用区域（非原生全屏）
    case center          // 居中（保持大小）
    case restore         // 还原到本工具上次调整前的位置
    case toggleFullScreen   // 切换全屏
    case enterFullScreen
    case exitFullScreen
    case minimize
    case close           // 关闭窗口（按窗口关闭按钮，保存提示交给应用）
    case hideApp
    case quitApp
    case nextDisplay     // 移到下一块屏幕
    case newWindow, newTab, closeTab, reload

    var title: String {
        switch self {
        case .leftHalf: return "靠左"
        case .rightHalf: return "靠右"
        case .topHalf: return "靠上"
        case .bottomHalf: return "靠下"
        case .topLeft: return "左上角"
        case .topRight: return "右上角"
        case .bottomLeft: return "左下角"
        case .bottomRight: return "右下角"
        case .leftThird: return "左三分之一"
        case .centerThird: return "中间三分之一"
        case .rightThird: return "右三分之一"
        case .leftTwoThirds: return "左三分之二"
        case .rightTwoThirds: return "右三分之二"
        case .maximize: return "最大化"
        case .center: return "居中"
        case .restore: return "还原"
        case .toggleFullScreen: return "切换全屏"
        case .enterFullScreen: return "全屏"
        case .exitFullScreen: return "退出全屏"
        case .minimize: return "最小化"
        case .close: return "关闭窗口"
        case .hideApp: return "隐藏应用"
        case .quitApp: return "退出应用"
        case .nextDisplay: return "移到另一块屏幕"
        case .newWindow: return "新建窗口"
        case .newTab: return "新建标签页"
        case .closeTab: return "关闭标签页"
        case .reload: return "刷新"
        }
    }
}

enum SystemAction: Equatable {
    case missionControl          // 调度中心（≈ 三指上滑）
    case appExpose               // 应用窗口（≈ 三指下滑）
    case showDesktop
    case launchpad               // 启动台 / 应用程序
    case spaceLeft, spaceRight   // 切换到左/右边的桌面（≈ 三指右滑/左滑）
    case space(Int)              // 切换到第 N 个桌面
    case lockScreen
    case screenshot
    case sleepDisplay
    case volumeUp, volumeDown, mute, unmute
    case setVolume(Int)          // 0...100
    case darkMode(Bool?)         // nil = 切换

    var title: String {
        switch self {
        case .missionControl: return "调度中心"
        case .appExpose: return "应用窗口"
        case .showDesktop: return "显示桌面"
        case .launchpad: return "启动台"
        case .spaceLeft: return "切换到左边的桌面"
        case .spaceRight: return "切换到右边的桌面"
        case .space(let n): return "切换到桌面 \(n)"
        case .lockScreen: return "锁定屏幕"
        case .screenshot: return "截屏"
        case .sleepDisplay: return "关闭显示器"
        case .volumeUp: return "调高音量"
        case .volumeDown: return "调低音量"
        case .mute: return "静音"
        case .unmute: return "取消静音"
        case .setVolume(let v): return "音量 \(v)%"
        case .darkMode(let on):
            if let on = on { return on ? "深色模式" : "浅色模式" }
            return "切换深浅色"
        }
    }
}

enum Command {
    case openApp(AppEntry)                         // 打开 / 切换到应用
    case quitApp(AppEntry, force: Bool)            // 退出应用
    case hideApp(AppEntry)                         // 隐藏应用
    case window(WindowAction, app: AppEntry?)      // app == nil → 作用于上下文窗口（桌面上下文则为前台窗口）
    case system(SystemAction)
    case webSearch(String)
    case openURL(URL)
    case unresolved(text: String, reason: String)  // 能看懂意图但无法执行，例如「没有找到应用 xx」
    case unknown(String)                           // 完全没听懂

    var summary: String {
        switch self {
        case .openApp(let a): return "打开「\(a.displayName)」"
        case .quitApp(let a, let force): return (force ? "强制退出「" : "退出「") + a.displayName + "」"
        case .hideApp(let a): return "隐藏「\(a.displayName)」"
        case .window(let act, let app): return (app.map { "「\($0.displayName)」" } ?? "窗口") + act.title
        case .system(let s): return s.title
        case .webSearch(let q): return "搜索「\(q)」"
        case .openURL(let u): return "打开 \(u.absoluteString)"
        case .unresolved(_, let reason): return reason
        case .unknown(let t): return "没听懂：\(t)"
        }
    }
}

struct ExecResult {
    let success: Bool
    let message: String
    static func ok(_ m: String) -> ExecResult { ExecResult(success: true, message: m) }
    static func fail(_ m: String) -> ExecResult { ExecResult(success: false, message: m) }
}

// MARK: - 本工具的透明窗口里哪儿点得中

/// 透明的大窗口（回答卡片的各块、字条的画布）只有画着东西的地方点得中，别处的点击被窗口服务器穿到下面的应用。
/// 指针长按看「按下点下面是什么」时（TouchLayer.pointerHit）按这个算：没画东西的地方当它不存在
protocol PointerContentWindow: AnyObject {
    /// 这一点（CG 坐标）是不是落在画着东西的地方；nil = 整扇窗口都算点中
    var contentHit: ((CGPoint) -> Bool)? { get }
}

// MARK: - 外部听写快捷键（数据定义；按键合成见 ExternalVoice.swift）

struct VoiceTrigger: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case hold        // 按住说话
        case tap         // 按一下开始，再按一下结束
        case doubleTap   // 双击（修饰键）开始，再双击结束
    }
    var kind: Kind
    var keyCode: UInt16
    /// 组合键的修饰（仅非修饰键时使用），CGEventFlags 原始值
    var flags: UInt64
    var display: String


    var kindTitle: String {
        switch kind {
        case .hold: return "按住说话"
        case .tap: return "按一下开始，再按一下结束"
        case .doubleTap: return "双击开始，再双击结束"
        }
    }
}

// MARK: - 设置

/// 关闭记录保存会暂停自动整理，但不修改用户原来的整理计划。
enum ReportScheduleCopy {
    static let paused = "记录保存已关闭，自动整理暂停"
    static let disabled = "自动整理已关闭"
    static let manual = "手动整理仅处理已有记录、事项和所选项目。"
    static let resume = "打开记录保存后自动恢复整理。"
    static let catchUp = "错过时，启动 TapKite 或唤醒 Mac 至少 90 秒后，若已解锁且无对话或任务运行，可补做，无需等待空闲。"

    static func timing(_ prefix: String = "到点后") -> String {
        prefix + "，Mac 空闲 10 分钟且无对话或任务运行时整理记忆和日报。\n" + catchUp
    }
}

final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "enabled": true,
            "longPressDuration": 0.5,
            "moveTolerance": 12.0,
            "localeID": "zh-CN",
            "preferOnDevice": true,
            "microphoneUID": "",
            "microphoneName": "",
            "playSounds": true,
            "desktopEnabled": true,
            "headerEnabled": true,
            "gesturesEnabled": true,
            "agentPermission": "auto",
            "pencilLongPress": true,
            "trackpadLongPress": true,
            "mouseLongPress": true,
            "swipeInverted": false,
            "fullscreenGestures": true,
            "voiceTypingEnabled": true,
            "voiceTypingBubble": true,
            "voiceTypingLongPress": true,
            "voiceTypingProvider": "auto",
            "customVoiceInputSource": "",
            "doubleTapEnter": true,
            "voiceRouting": true,
            "hideCursorOnTouch": true,
            "aiGestureTwoFinger": true,
            "aiGestureTapHold": true,
            "aiInputMode": "voice",
            "composerHotkey": "lcmd",
            "rewriteAgent": "auto",
            // AI 模型（空 = 默认）：快速判断 / 改写用小模型；Agent 默认跟随 Claude Code 自己的设置，
            // Codex 留空时执行用 Astra 6.3 / high，快速判断和改写用最新的 Luna / low（见 ACPModelKeys）
            "rewriteClaudeModel": "haiku",
            "rewriteClaudeEffort": "low",
            "rewriteCodexModel": "",
            "rewriteCodexEffort": "low",
            "agentClaudeModel": "",
            "agentClaudeEffort": "",
            "agentCodexModel": "",
            "agentCodexEffort": "",
            "searchURLTemplate": "https://www.google.com/search?q=%@",
            "keepHistory": true,
            "dreamEnabled": true,
            "dreamHour": 4,
            "dreamInbox": true,
            "tasksAutoRun": true,
        ])
    }

    /// 三指左滑默认「切到左边的桌面」（用户在旧 MVP 中明确的对应关系）；打开后与触控板自然方向一致
    /// 全屏手势层（实验）：三指手势在任何位置可用；一指/二指由我们模拟转发（非原生）
    var fullscreenGestures: Bool { get { d.bool(forKey: "fullscreenGestures") } set { d.set(newValue, forKey: "fullscreenGestures") } }

    /// 输入框语音输入总开关
    var voiceTypingEnabled: Bool { get { d.bool(forKey: "voiceTypingEnabled") } set { d.set(newValue, forKey: "voiceTypingEnabled") } }
    /// 点进输入框时显示麦克风按钮
    var voiceTypingBubble: Bool { get { d.bool(forKey: "voiceTypingBubble") } set { d.set(newValue, forKey: "voiceTypingBubble") } }
    /// 长按输入框直接语音输入（需全屏手势层才能接到内容区的长按）
    var voiceTypingLongPress: Bool { get { d.bool(forKey: "voiceTypingLongPress") } set { d.set(newValue, forKey: "voiceTypingLongPress") } }

    /// 输入框语音输入由谁来听写：auto（跟随当前输入法）/ builtin / doubao / wetype / typeless / wispr / system / custom
    var voiceTypingProvider: String { get { d.string(forKey: "voiceTypingProvider") ?? "auto" } set { d.set(newValue, forKey: "voiceTypingProvider") } }
    /// 自定义语音快捷键
    var customVoiceTrigger: VoiceTrigger? {
        get { d.data(forKey: "customVoiceTrigger").flatMap { try? JSONDecoder().decode(VoiceTrigger.self, from: $0) } }
        set { d.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "customVoiceTrigger") }
    }
    /// 自定义：使用前切换到的输入源（空 = 不切换）
    var customVoiceInputSource: String { get { d.string(forKey: "customVoiceInputSource") ?? "" } set { d.set(newValue, forKey: "customVoiceInputSource") } }
    /// 在正在输入的输入框里单指双击 = 回车
    var doubleTapEnter: Bool { get { d.bool(forKey: "doubleTapEnter") } set { d.set(newValue, forKey: "doubleTapEnter") } }

    /// 语音先经过本工具判断：编辑指令本地执行、改写交给模型、其余照常输入
    var voiceRouting: Bool { get { d.bool(forKey: "voiceRouting") } set { d.set(newValue, forKey: "voiceRouting") } }
    /// AI 后端：auto（Claude Code 有订阅就用它，否则 Codex）/ claude / codex
    var rewriteAgent: String { get { d.string(forKey: "rewriteAgent") ?? "codex" } set { d.set(newValue, forKey: "rewriteAgent") } }
    /// 回答问题（Agent）的权限：ask 每次询问 / auto 自动判断（常规操作直接执行，危险操作才问）/ full 完全放行
    var agentPermission: String { get { d.string(forKey: "agentPermission") ?? "auto" } set { d.set(newValue, forKey: "agentPermission") } }
    /// 附加在 Agent 系统提示后面的补充说明（用户自己写：应用和工具的对应、习惯等）
    var agentNotes: String { get { d.string(forKey: "agentNotes") ?? "" } set { d.set(newValue, forKey: "agentNotes") } }

    // AI 卡片（设置 · AI 卡片）：0 = 从不 / 不自动
    /// 收在右上角多久没碰就变淡（分钟，默认 1 小时；里面有没看过的不变淡）
    var aiCardFadeMinutes: Int { get { d.object(forKey: "aiCardFadeMinutes") as? Int ?? 60 } set { d.set(newValue, forKey: "aiCardFadeMinutes") } }
    /// 多久没碰就收进任务面板（分钟，默认 2 小时；等你拍板的、钉住的不归档）
    var aiCardArchiveMinutes: Int { get { d.object(forKey: "aiCardArchiveMinutes") as? Int ?? 120 } set { d.set(newValue, forKey: "aiCardArchiveMinutes") } }
    /// 卡片栏放在对话的哪一边：auto（离手指远的那边）/ left / right
    var aiCardRailSide: String { get { d.string(forKey: "aiCardRailSide") ?? "auto" } set { d.set(newValue, forKey: "aiCardRailSide") } }
    /// 对话那一列多宽（pt；拖卡片左右边框改，新开的卡用上次拖到的宽度；0 = 默认 360）
    var aiCardColumnWidth: Double { get { d.double(forKey: "aiCardColumnWidth") } set { d.set(newValue, forKey: "aiCardColumnWidth") } }
    /// Agent 对话卡片中间一列最高多高（拖底边改；0 = 默认，屏幕可见高度的 76%）
    var aiCardColumnHeight: Double { get { d.double(forKey: "aiCardColumnHeight") } set { d.set(newValue, forKey: "aiCardColumnHeight") } }
    /// 能更新的结果卡几张以上自动摞起来（卡片夹之前那种排法用的；设置里已经没有这一项，见 AgentCardShell.usesFolder）
    var aiCardPileThreshold: Int { get { d.object(forKey: "aiCardPileThreshold") as? Int ?? 3 } set { d.set(newValue, forKey: "aiCardPileThreshold") } }

    /// 后台整理（见 MemoryDream）：每天 dreamHour 点以后、第一次空闲 10 分钟时整理最近的对话
    var dreamEnabled: Bool { get { d.bool(forKey: "dreamEnabled") } set { d.set(newValue, forKey: "dreamEnabled") } }
    var dreamHour: Int { get { d.object(forKey: "dreamHour") as? Int ?? 4 } set { d.set(newValue, forKey: "dreamHour") } }
    /// 整理时看谁找过你（用已装的能读消息的技能只读地查 @ 你的、私聊里等你回的；见 MemoryDream 第 4 步）。关了那一步不查、日报里没有「找过你的」
    var dreamInbox: Bool { get { d.object(forKey: "dreamInbox") as? Bool ?? true } set { d.set(newValue, forKey: "dreamInbox") } }

    /// 定时 / 条件任务允许在后台自动运行（见 TaskScheduler.autoRun）：关掉后到点不跑、条件命中不跑、探针也不查，「现在跑一次」照样能用
    var tasksAutoRun: Bool { get { d.bool(forKey: "tasksAutoRun") } set { d.set(newValue, forKey: "tasksAutoRun") } }

    /// 在本机保存语音记录与 Agent 对话记录
    var keepHistory: Bool {
        get { d.bool(forKey: "keepHistory") }
        set {
            d.set(newValue, forKey: "keepHistory")
            if !newValue { Log.invalidatePendingWrites() }
        }
    }

    /// 用手指操作时隐藏鼠标指针，碰到鼠标/触控板再显示
    var hideCursorOnTouch: Bool { get { d.bool(forKey: "hideCursorOnTouch") } set { d.set(newValue, forKey: "hideCursorOnTouch") } }

    /// AI 手势：双指长按
    var aiGestureTwoFinger: Bool { get { d.bool(forKey: "aiGestureTwoFinger") } set { d.set(newValue, forKey: "aiGestureTwoFinger") } }
    /// AI 手势：点一下再长按
    var aiGestureTapHold: Bool { get { d.bool(forKey: "aiGestureTapHold") } set { d.set(newValue, forKey: "aiGestureTapHold") } }
    /// AI 手势之后：voice 说话 / typing 打字（说话时点一下胶囊改用打字；打字的字条上点话筒改用说话）
    var aiInputMode: String { get { d.string(forKey: "aiInputMode") ?? "voice" } set { d.set(newValue, forKey: "aiInputMode") } }
    /// 用键盘唤起字条（不用手势）：off / lcmd 连按两下左 ⌘（默认）/ rcmd / ropt / rshift / rctrl / custom（见 ComposerHotkey）
    var composerHotkey: String { get { d.string(forKey: "composerHotkey") ?? "lcmd" } set { d.set(newValue, forKey: "composerHotkey") } }
    /// custom 时录下的键：单独一个修饰键 = 连按两下它；否则是组合键
    var composerHotkeyCustom: VoiceTrigger? {
        get { d.data(forKey: "composerHotkeyCustom").flatMap { try? JSONDecoder().decode(VoiceTrigger.self, from: $0) } }
        set { d.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "composerHotkeyCustom") }
    }

    var swipeInverted: Bool { get { d.bool(forKey: "swipeInverted") } set { d.set(newValue, forKey: "swipeInverted") } }

    var enabled: Bool { get { d.bool(forKey: "enabled") } set { d.set(newValue, forKey: "enabled") } }
    var longPressDuration: Double { get { d.double(forKey: "longPressDuration") } set { d.set(newValue, forKey: "longPressDuration") } }
    /// 长按判定期间允许的手指漂移（点）
    var moveTolerance: Double { get { d.double(forKey: "moveTolerance") } set { d.set(newValue, forKey: "moveTolerance") } }
    var localeID: String { get { d.string(forKey: "localeID") ?? "zh-CN" } set { d.set(newValue, forKey: "localeID") } }
    var preferOnDevice: Bool { get { d.bool(forKey: "preferOnDevice") } set { d.set(newValue, forKey: "preferOnDevice") } }
    /// 用哪个麦克风（设备的 UID），空 = 跟随系统。名字一起存着：没连接时设置里还能写出是哪个
    var microphoneUID: String { get { d.string(forKey: "microphoneUID") ?? "" } set { d.set(newValue, forKey: "microphoneUID") } }
    var microphoneName: String { get { d.string(forKey: "microphoneName") ?? "" } set { d.set(newValue, forKey: "microphoneName") } }
    var playSounds: Bool { get { d.bool(forKey: "playSounds") } set { d.set(newValue, forKey: "playSounds") } }
    /// 长按桌面触发语音
    var desktopEnabled: Bool { get { d.bool(forKey: "desktopEnabled") } set { d.set(newValue, forKey: "desktopEnabled") } }
    /// 长按窗口 Header 触发语音
    var headerEnabled: Bool { get { d.bool(forKey: "headerEnabled") } set { d.set(newValue, forKey: "headerEnabled") } }
    /// 在触控层上识别三指手势（上滑=调度中心，左右滑=切换桌面）
    var gesturesEnabled: Bool { get { d.bool(forKey: "gesturesEnabled") } set { d.set(newValue, forKey: "gesturesEnabled") } }
    /// 用 Apple Pencil / 触控板 / 鼠标按住不动也算长按（macOS 26 的随航不再提供手指位置，靠 Apple Pencil）
    var pencilLongPress: Bool { get { d.bool(forKey: "pencilLongPress") } set { d.set(newValue, forKey: "pencilLongPress") } }
    var trackpadLongPress: Bool { get { d.bool(forKey: "trackpadLongPress") } set { d.set(newValue, forKey: "trackpadLongPress") } }
    var mouseLongPress: Bool { get { d.bool(forKey: "mouseLongPress") } set { d.set(newValue, forKey: "mouseLongPress") } }
    /// 网页搜索模板，%@ 会被替换为 URL 编码后的关键词
    var searchURLTemplate: String { get { d.string(forKey: "searchURLTemplate") ?? "https://www.google.com/search?q=%@" } set { d.set(newValue, forKey: "searchURLTemplate") } }
}

// MARK: - 日志

enum Log {
    static let dir: URL = {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/TapKite", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let appLog = dir.appendingPathComponent("app.log")
    static let diagLog = dir.appendingPathComponent("diagnostics.log")

    private static let q = DispatchQueue(label: "tapkite.log")
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    /// 只有从应用包里跑的才写进本机 TapKite 的日志；测试、探针这些单独编出来的程序默认只打到终端。
    /// 原来默认写、要测试自己记得关：有的测试没关，它们构造的假数据（「后台整理：日报 daily/2026-12-14.md…」「任务：…」）
    /// 就混进了用户的 app.log，查真实问题时很容易看岔
    static var toFile = Bundle.main.bundleIdentifier != nil

    // 关掉后，即便在写盘或处理适配器输出前又打开了，也不能补写旧队列里的正文。
    private static let lock = NSLock()
    private static var generation: UInt64 = 0
    fileprivate static func invalidatePendingWrites() { lock.withLock { generation &+= 1 } }
    static var historyGeneration: UInt64? {
        let current = lock.withLock { generation }
        return Settings.shared.keepHistory ? current : nil
    }

    static func info(_ s: String) { write(s, to: appLog) }
    static func diag(_ s: String) { write(s, to: diagLog) }

    private static func write(_ s: String, to destination: @autoclosure () -> URL) {
        guard let stamp = historyGeneration else { return }
        let line = Data("\(fmt.string(from: Date())) \(s)\n".utf8)
        guard stamp == historyGeneration else { return }
        try? FileHandle.standardError.write(contentsOf: line)
        guard toFile else { return }
        let url = destination()
        q.async {
            guard stamp == historyGeneration else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                guard (try? h.seekToEnd()) != nil, stamp == historyGeneration else { return }
                try? h.write(contentsOf: line)
            } else {
                try? line.write(to: url, options: .withoutOverwriting)
            }
        }
    }
}

// MARK: - 所有桌面都在的窗口：被钉在一个桌面上时补回来

/// 设了 canJoinAllSpaces 的面板（胶囊、光环、卡片、胶囊架…）本该在每个桌面都在。程序坞（管桌面的进程）重启时，
/// 当时收着（orderOut）的这种窗口会被系统钉在当时那一个桌面上：之后在别的桌面再拿到前面，窗口「在前面」却看不见。
/// 2026-12-08 实测：Agent 跑了 killall Dock 之后单指 / 双指长按都不出胶囊 —— 胶囊的面板只剩桌面 7，当前是 505；
/// 当时开着的卡片窗口不受影响（四个桌面都在）。
/// 修法也是实测的：把 canJoinAllSpaces 去掉、等一拍再加回来（同一拍里去掉又加回来、或者原样再设一遍，AppKit 看没变就不发给系统）；
/// 收着的窗口这样修也管用，下次拿出来就在。
enum SpaceGuard {
    /// 拿到前面之后调：这个窗口不在当前桌面（被钉在别的桌面上了）就修，修好马上再拿到前面。返回 false = 刚才不在、正在修
    @discardableResult
    static func ensureVisible(_ w: NSWindow, _ name: String) -> Bool {
        guard w.isVisible, w.collectionBehavior.contains(.canJoinAllSpaces), !w.isOnActiveSpace else { return true }
        let key = ObjectIdentifier(w)
        let now = Date()
        if now.timeIntervalSince(lastLogged[key] ?? .distantPast) > 60 {
            lastLogged[key] = now
            Log.info("\(name)：拿到前面了却不在当前桌面（被钉在别的桌面上了，多半是程序坞重启过）→ 重新设成所有桌面都在")
        }
        rejoin(w) { if w.isVisible { w.orderFrontRegardless() } }
        return false
    }

    /// 去掉 canJoinAllSpaces，下一拍加回来（then 在加回来之后调）
    static func rejoin(_ w: NSWindow, then: (() -> Void)? = nil) {
        guard w.collectionBehavior.contains(.canJoinAllSpaces) else { return }
        w.collectionBehavior.remove(.canJoinAllSpaces)
        DispatchQueue.main.async {
            w.collectionBehavior.insert(.canJoinAllSpaces)
            then?()
        }
    }

    /// 程序坞重启后：本应用所有该在每个桌面的窗口（收着的也算）都重新设一遍。程序坞起来后要一会儿才把桌面排好，过 2 秒、6 秒各来一次。
    /// 认重启看程序坞的进程号变没变（跟着正在运行的应用列表走；程序坞不是普通应用，「应用启动了」的通知不一定有它）
    static func watchDockRestarts() {
        guard appsObservation == nil else { return }
        dockPID = currentDockPID()
        appsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { _, _ in
            DispatchQueue.main.async { checkDock() }
        }
    }

    private static func currentDockPID() -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    private static func checkDock() {
        // 程序坞刚退出、还没起来：记着旧的进程号，等新的起来再比
        guard let pid = currentDockPID(), pid != dockPID else { return }
        let restarted = dockPID != nil
        dockPID = pid
        guard restarted else { return }
        Log.info("程序坞重启了（进程 \(pid)）→ 稍后把所有桌面都在的窗口重新设一遍（收着的那些会被钉在一个桌面上）")
        for delay in [2.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { rejoinAll() }
        }
    }

    static func rejoinAll() {
        let ws = NSApp.windows.filter { $0.collectionBehavior.contains(.canJoinAllSpaces) }
        for w in ws { rejoin(w) }
        Log.info("所有桌面都在的窗口重新设了一遍：\(ws.count) 个")
    }

    private static var lastLogged: [ObjectIdentifier: Date] = [:]
    private static var appsObservation: NSKeyValueObservation?
    private static var dockPID: pid_t?
}

// MARK: - 屏幕坐标换算
// AppKit(NSScreen/NSWindow)：左下角原点，y 向上。
// CoreGraphics/Accessibility/CGEvent：主屏左上角原点，y 向下。

enum ScreenGeometry {
    /// 主屏（菜单栏所在屏，即 screens[0]）高度
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toCG(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    static func toNS(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }
    static func toCG(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
    static func toNS(_ p: CGPoint) -> NSPoint { NSPoint(x: p.x, y: primaryHeight - p.y) }

    static func screen(containing p: CGPoint) -> NSScreen? {
        NSScreen.screens.first { toCG($0.frame).contains(p) }
    }

    /// 与矩形相交面积最大的屏幕
    static func screen(for r: CGRect) -> NSScreen? {
        var best: (NSScreen, CGFloat)?
        for s in NSScreen.screens {
            let i = toCG(s.frame).intersection(r)
            let area = i.isNull ? 0 : i.width * i.height
            if area > (best?.1 ?? -1) { best = (s, area) }
        }
        return best?.0 ?? NSScreen.main
    }

    /// 屏幕可用区域（去掉菜单栏、程序坞），CG 坐标
    static func visibleFrameCG(_ s: NSScreen) -> CGRect { toCG(s.visibleFrame) }
}

/// 「指一处」「截一块屏幕」在界面上的样子：字条和对话卡片的输入胶囊用同一套图标、快捷键
enum CarryTools {
    /// 鼠标点一下、光从四周聚过来（和点下去的动效是一个意思）
    static let pickSymbol = "cursorarrow.rays"
    static let pickKey = "⌘⇧P"
    static let pickTitle = "指一处"
    static let pickDetail = "点一下屏幕上的东西，把它带上"
    static let shotSymbol = "camera.viewfinder"
    static let shotKey = "⌘⇧S"
    static let shotTitle = "截一块屏幕"
    static let shotDetail = "框选一块，截完自己加上"

    /// 写在句子里的引用（字条、对话卡片的输入胶囊一样；字条那边的在 ComposerPrompt.mention，两处写法要一样）：带上的东西是插在句子那个位置的一个小标签，发出时换成这样一段字。
    /// 编号和随这句发出去的各块对得上（第 1 处就是【当前场景】，第 N 处是【另外指的第 N 处】，附件 N 是附件列表里的第 N 个）；
    /// 冒号后面是标签上的字，给人看的
    static func mention(scene index: Int, title: String) -> String {
        index == 0 ? "〔当前场景：\(clean(title))〕" : "〔第 \(index + 1) 处：\(clean(title))〕"
    }

    static func mention(file index: Int, title: String) -> String { "〔附件 \(index + 1)：\(clean(title))〕" }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "〔", with: "[").replacingOccurrences(of: "〕", with: "]").replacingOccurrences(of: "\n", with: " ")
    }
}
