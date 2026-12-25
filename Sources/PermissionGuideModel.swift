// PermissionGuideModel.swift — 权限引导条的纯逻辑：哪个隐私面板要用户做什么、引导条贴在「系统设置」窗口的哪儿、
// 这一刻该不该露面。界面在 PermissionGuide.swift。
import Foundation
import CoreGraphics

/// 「系统设置 → 隐私与安全性」里的一项（rawValue 是打开那个面板用的锚点）
enum PermissionGuideKind: String, CaseIterable {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"
    case microphone = "Privacy_Microphone"
    case speech = "Privacy_SpeechRecognition"
    case automation = "Privacy_Automation"
    case files = "Privacy_FilesAndFolders"

    /// 这个面板的列表收拖进去的应用（拖进去 = 加上并打开）。其余几项只列出请求过的应用，只能拨开关
    var draggable: Bool { self == .accessibility || self == .screenRecording }

    /// 引导条上的那句话。app 两边的 ** 是加粗的记号
    func instruction(app: String) -> String {
        switch self {
        case .accessibility, .screenRecording: return "把 **\(app)** 拖进上面的列表"
        case .microphone, .speech: return "在上面的列表里打开 **\(app)** 右边的开关"
        case .automation: return "在上面的列表里展开 **\(app)**，打开要让它操作的应用"
        case .files: return "在上面的列表里展开 **\(app)**，打开桌面、文稿、下载"
        }
    }

    /// 能拖的那两项底下再补一句：已经在列表里的不用拖
    var note: String? { draggable ? "已经在列表里的话，打开它右边的开关就行" : nil }

    static func done(app: String) -> String { "已开启，回到 \(app)" }
}

enum PermissionGuideLayout {
    /// 离「系统设置」窗口的边多远
    static let margin: CGFloat = 12
    static let maxWidth: CGFloat = 640
    static let minWidth: CGFloat = 340

    static func height(draggable: Bool) -> CGFloat { draggable ? 124 : 60 }

    /// 引导条的位置（CG 坐标，y 向下）：贴在「系统设置」窗口里面的底边，靠右（内容那一侧），不出屏幕
    static func frame(settings w: CGRect, screen: CGRect, draggable: Bool) -> CGRect {
        let h = height(draggable: draggable)
        let width = min(maxWidth, max(minWidth, w.width - 2 * margin))
        var r = CGRect(x: w.maxX - margin - width, y: w.maxY - margin - h, width: width, height: h)
        // 窗口比引导条还窄：和窗口居中对齐
        if width > w.width - 2 * margin { r.origin.x = w.midX - width / 2 }
        r.origin.x = min(max(r.minX, screen.minX + 4), max(screen.minX + 4, screen.maxX - 4 - width))
        r.origin.y = min(max(r.minY, screen.minY + 4), max(screen.minY + 4, screen.maxY - 4 - h))
        return r
    }
}

enum PermissionGuideRule {
    /// 等「系统设置」的窗口出来最多等多久
    static let launchWait: TimeInterval = 12
    /// 一次引导最多开多久（人走开了不一直挂着）
    static let lifetime: TimeInterval = 5 * 60

    enum Front: Equatable { case settings, other }

    enum Step: Equatable {
        /// 还没看到「系统设置」的窗口：接着等
        case wait
        /// 贴在这个位置上（CG）
        case show(CGRect)
        /// 「系统设置」不在最前面：先藏起来，回来了再露面
        case hide
        /// 开好了：说一声，收起，回到本应用
        case done
        /// 不用再引导了（窗口关了、等太久）
        case end
    }

    /// granted：这一项查得到的话现在开了没有（查不到的传 false）；window：「系统设置」的窗口（CG）；
    /// seen：之前看到过它的窗口；elapsed：引导开始多久了
    static func step(kind: PermissionGuideKind, granted: Bool, window: CGRect?, screen: CGRect?, front: Front, seen: Bool,
                     elapsed: TimeInterval) -> Step {
        if granted { return .done }
        if elapsed > lifetime { return .end }
        guard let window else { return seen || elapsed > launchWait ? .end : .wait }
        guard front == .settings else { return .hide }
        return .show(PermissionGuideLayout.frame(settings: window, screen: screen ?? window, draggable: kind.draggable))
    }
}
