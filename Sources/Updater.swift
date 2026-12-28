// Updater.swift — 自动更新
// 每天查一次有没有新版本，下载好以后等你不在用的时候换上、重新启动。更新本身由 Sparkle 做：查更新信息、核对签名、换文件；
// 这里只管一个开关、什么时候可以重启、设置页和菜单里怎么说。
// Sparkle 只编进正式打的包（build.sh 传 -D SPARKLE）。自己从源码编的没有它：不联网查更新，设置页和菜单里也不出现这些。
import Foundation
#if SPARKLE
import Sparkle
#endif

/// 现在能不能重启换新版本
struct UpdateMoment: Equatable {
    /// 多久没碰键盘、鼠标、触控板（秒）
    var idle: Double
    /// 手势、听写或指令正做到一半
    var voice = false
    /// 对话、后台整理、自动任务有在跑的，或者对话放到后台的命令还没跑完
    var working = false
    /// 有打了一半、没发出去的字：重启就没了
    var draft = false
    /// 首次引导走完了没有
    var ready = true

    static let idleNeeded: Double = 10 * 60

    func allows(after needed: Double = idleNeeded) -> Bool {
        ready && idle >= needed && !voice && !working && !draft
    }
}

/// 空闲时更新引起的重启：新版本起来后只待在菜单栏，不打开主窗口、不抢前台
enum UpdateRelaunch {
    private static let key = "updateRelaunchedAt"
    /// 换文件要不了这么久。过了还没启动，就是没换成，之后你自己打开时照常显示窗口
    static let validFor: TimeInterval = 5 * 60

    static func mark(_ defaults: UserDefaults = .standard, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: key)
        defaults.synchronize()   // 马上就要退出了
    }

    /// 启动时问一次，问完就清掉
    static func take(_ defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard let at = defaults.object(forKey: key) as? Double else { return false }
        defaults.removeObject(forKey: key)
        return (0...validFor).contains(now.timeIntervalSince1970 - at)
    }
}

final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    enum Phase: Equatable {
        case none
        /// 有新版本，但不能自己装上（没有写入权限等），要你点一下
        case found(String)
        /// 下载好了，等空闲时或退出时换上
        case ready(String)
    }

    /// 这一份带不带自动更新
    @Published private(set) var available = false
    @Published private(set) var phase = Phase.none
    /// 设置里的开关：关掉后不检查、不下载，只有点「检查更新」才联网
    @Published var automatic = true { didSet { if automatic != oldValue { applyAutomatic() } } }

    /// 由 main.swift 设好
    var moment: () -> UpdateMoment = { UpdateMoment(idle: 0) }

    var note: String? { Self.note(phase, automatic: automatic) }
    static func note(_ phase: Phase, automatic: Bool) -> String? {
        switch phase {
        case .none: return automatic ? "每天检查一次，空闲时装好" : nil
        case .found(let v): return "有新版本 \(v)"
        case .ready(let v): return automatic ? "\(v) 已下载，空闲时或退出时装好" : "\(v) 已下载，退出时装好"
        }
    }
    var buttonTitle: String {
        switch phase {
        case .none: return "检查更新"
        case .found: return "查看更新"
        case .ready: return "现在更新"
        }
    }
    /// 菜单栏里那一行。没有新版本就不出现
    var menuTitle: String? {
        switch phase {
        case .none: return nil
        case .found(let v): return "有新版本 \(v)…"
        case .ready(let v): return "重启并更新到 \(v)"
        }
    }

    /// 按钮和菜单共用的那一下
    func act() {
        if case .ready = phase { install(quietly: false) } else { check() }
    }

    /// 测试和截图用：不带 Sparkle 也能画出这一行
    func pretend(available: Bool, phase: Phase = .none) {
        self.available = available
        self.phase = phase
    }

#if SPARKLE
    private var controller: SPUStandardUpdaterController?
    private var installNow: (() -> Void)?
    private var timer: Timer?

    func start() {
        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        controller = c
        automatic = c.updater.automaticallyChecksForUpdates
        do { try c.updater.start() } catch {
            Log.info("自动更新：没启动起来（\(error.localizedDescription)）")
            return
        }
        available = true
    }

    private func applyAutomatic() {
        guard let u = controller?.updater, u.automaticallyChecksForUpdates != automatic else { return }
        u.automaticallyChecksForUpdates = automatic
        u.automaticallyDownloadsUpdates = automatic
        Log.info("自动更新：\(automatic ? "打开" : "关闭")")
    }

    private func check() { controller?.checkForUpdates(nil) }

    private func install(quietly: Bool) {
        guard let installNow else { return }
        if quietly { UpdateRelaunch.mark() }
        Log.info("自动更新：\(quietly ? "空闲了，" : "")重启换新版本")
        installNow()
    }

    private func waitForQuiet() {
        timer?.invalidate()
        // 想马上看到效果时：defaults write app.tapkite.mac updateIdleSeconds -float 5
        let custom = UserDefaults.standard.double(forKey: "updateIdleSeconds")
        let needed = custom > 0 ? custom : UpdateMoment.idleNeeded
        let t = Timer(timeInterval: min(60, needed), repeats: true) { [weak self] _ in
            guard let self, self.automatic, self.moment().allows(after: needed) else { return }
            self.install(quietly: true)
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }
#else
    func start() {}
    private func applyAutomatic() {}
    private func check() {}
    private func install(quietly: Bool) {}
#endif
}

#if SPARKLE
extension AppUpdater: SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    /// 自动下载好了。返回 true：什么时候重启由这里决定（不管怎样，退出时都会换上）
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        Log.info("自动更新：\(item.displayVersionString) 下载好了")
        installNow = immediateInstallationBlock
        phase = .ready(item.displayVersionString)
        waitForQuiet()
        return true
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        Log.info("自动更新：有新版本 \(item.displayVersionString)")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        if case .found = phase { phase = .none }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        // 1001：已经是最新；4007：你点了取消
        if e.domain == SUSparkleErrorDomain, [1001, 4007].contains(e.code) { return }
        Log.info("自动更新：没成（\(e.code) \(e.localizedDescription)）")
    }

    // 自己查到、又装不上的新版本不弹窗打断你，只在菜单栏和设置里说一声
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !state.userInitiated { phase = .found(update.displayVersionString) }
    }

    func standardUserDriverWillFinishUpdateSession() {
        if case .found = phase { phase = .none }
    }
}
#endif
