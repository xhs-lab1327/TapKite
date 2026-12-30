import Cocoa
import UniformTypeIdentifiers

/// 卡片上「打开」的目标归哪类、真去打开（只开白名单里的，见设计稿「安全」）
enum AgentOpenRules {
    /// 「打开」按钮的目标归哪类：系统去打开的（网址、文件、应用）、TapKite 自己办的（tapkite://）、不打开的
    enum OpenTarget: Equatable {
        /// http / https 网址、mailto:、message:（邮件里的一封信）
        case web(URL)
        /// 存在的文件 / 文件夹
        case file(URL)
        /// 「应用程序」（/Applications、/System/Applications、~/Applications）里的应用
        case app(URL)
        /// 脚本、可执行文件、别处的应用、安装包等：不打开，只在访达里显示出来
        case reveal(URL)
        /// 文件已经不在了
        case missing(String)
        /// tapkite://…：不交给系统，是 TapKite 自己办的一件事（回到那份对话、不再提醒、停用任务…），交给 AICardLinks 登记的那个去办，
        /// 办完按结果改那一行（见 AICardLinks.press）
        case tapkite(String)
        /// 别的协议 / 看不懂：不打开
        case refused(String)
    }

    /// 真去办，办完报结果（演示 / 测试换成记一笔）：系统打开的报 .navigated（外壳不看）；tapkite:// 交给 AICardLinks.shared ——
    /// 上层（main.swift）在那里登记了每种地址怎么办，外壳不认识后台整理、任务调度这些
    static var performOpen: (OpenTarget, @escaping (AICardLinkOutcome) -> Void) -> Void = { t, done in
        switch t {
        case .web(let u), .file(let u), .app(let u): NSWorkspace.shared.open(u); done(.navigated)
        case .reveal(let u): NSWorkspace.shared.activateFileViewerSelecting([u]); done(.navigated)
        case .missing: done(.failed("找不到了"))
        case .refused: done(.failed("不打开这个地址"))
        case .tapkite(let link): AICardLinks.shared.perform(link, done)
        }
    }

    /// 是文件路径（/…、~/…、file://…）就给展开后的路径
    static func filePath(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if t.hasPrefix("/") || t.hasPrefix("~") { return (t as NSString).expandingTildeInPath }
        if t.lowercased().hasPrefix("file:") { return URL(string: t).map(\.path).flatMap { $0.isEmpty ? nil : $0 } ?? "" }
        return nil
    }

    static func classifyOpen(_ raw: String?) -> OpenTarget {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return .refused("") }
        if let p = filePath(t) {
            guard !p.isEmpty else { return .refused(t) }
            let url = URL(fileURLWithPath: p).standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing(url.path) }
            return classifyFile(url, isDir: isDir.boolValue)
        }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased() else {
            // 没写协议的网址（example.com/a）当 https
            if !t.contains(" "), let u = URL(string: "https://" + t), let h = u.host, h.contains(".") { return .web(u) }
            return .refused(t)
        }
        switch scheme {
        case "http", "https": return (u.host ?? "").isEmpty ? .refused(t) : .web(u)
        case "mailto", "message": return .web(u)
        case _ where AICardLinks.isLink(t): return .tapkite(t)
        default: return .refused(t)
        }
    }

    /// 能跑起来的东西（按扩展名）：脚本、终端 / 自动操作 / 快捷指令、安装包、插件、描述文件、指向别处的链接文件……
    private static let runnableExtensions: Set<String> = [
        "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "command", "tool", "terminal", "workflow", "action", "shortcut",
        "scpt", "scptd", "applescript", "py", "rb", "pl", "php", "js", "jar", "pkg", "mpkg", "prefpane", "saver",
        "qlgenerator", "mdimporter", "kext", "systemextension", "plugin", "bundle", "osax", "xpc", "dylib", "so",
        "mobileconfig", "configprofile", "webloc", "inetloc", "fileloc", "exe", "bat", "cmd", "ps1", "vbs",
    ]

    static func classifyFile(_ url: URL, isDir: Bool) -> OpenTarget {
        let real = url.resolvingSymlinksInPath()
        let p = real.path
        let ext = real.pathExtension.lowercased()
        let parents = real.pathComponents.dropLast().map { $0.lowercased() }
        if parents.contains(where: { $0.hasSuffix(".app") }) { return .reveal(real) }      // 应用包里面的东西
        if ext == "app" {
            let roots = ["/Applications/", "/System/Applications/", NSHomeDirectory() + "/Applications/"]
            return roots.contains { p.hasPrefix($0) } ? .app(real) : .reveal(real)
        }
        if runnableExtensions.contains(ext) { return .reveal(real) }
        if let type = try? real.resourceValues(forKeys: [.contentTypeKey]).contentType,
           [UTType.executable, .script, .shellScript, .unixExecutable, .applicationBundle].contains(where: { type.conforms(to: $0) }) {
            return .reveal(real)
        }
        if !isDir && ext.isEmpty && FileManager.default.isExecutableFile(atPath: p) { return .reveal(real) }
        return .file(real)
    }
}
