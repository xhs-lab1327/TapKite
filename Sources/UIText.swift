// UIText.swift — 命令行：按文档顺序读出某个窗口界面上的文字（给 Agent 用）
//   TapKite --ui-text [--window <窗口号> | --app <应用名或 bundle id> | --pid <进程号>]
//                          [--all] [--find <关键词|关键词>] [--from <行号>] [--max <字数>] [--frames] [--links]
//   TapKite --list-windows
// 带参数运行都走这里（--ui-text 可省）；不认识的参数打印用法退出，不会去启动常驻界面。
// 默认只读画面上看得到的部分（和截图看到的一样多，通常一两千字）；--all 读整个窗口（网页 / Electron 应用里滚出画面的也有），
// 每次最多 --max 字（默认 6000），按结尾提示用 --from 接着读；--find 只列出包含关键词的行（带行号，前后各一行）。
// 输入框、按钮、勾选框带标记，焦点所在的输入框标「焦点」。
// Agent 是本应用启动的子进程，它再运行本程序时辅助功能权限算在本应用头上，所以能读别的应用的界面。
import Cocoa
import ApplicationServices

enum UIText {
    static func main(_ args: [String]) -> Int32 {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if args.contains("--help") || args.contains("-h") { print(usage); return 0 }
        // 不认识的参数、缺值的参数：打印用法退出（不要猜）
        var i = 0
        while i < args.count {
            let a = args[i]
            if valueFlags.contains(a) {
                guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { fail("\(a) 后面要跟一个值\n\n" + usage); return 2 }
                i += 2
            } else if switchFlags.contains(a) {
                i += 1
            } else {
                fail("不认识的参数：\(a)\n\n" + usage)
                return 2
            }
        }
        guard AXIsProcessTrusted() else {
            fail("没有辅助功能权限：这个命令要由 TapKite 启动的 Agent 运行（或给当前终端开辅助功能权限）")
            return 1
        }
        if args.contains("--list-windows") { listWindows(); return 0 }

        let target: (pid: pid_t, window: AXUIElement)
        switch resolve(window: value("--window"), app: value("--app"), pid: value("--pid")) {
        case .success(let t): target = t
        case .failure(let e): fail(e.message); return 2
        }
        let keywords = value("--find").map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty } } ?? []
        let visibleOnly = !args.contains("--all") && keywords.isEmpty
        let maxChars = value("--max").flatMap(Int.init).map { max(500, $0) } ?? 6000
        let from = max(1, value("--from").flatMap(Int.init) ?? 1)
        let frames = args.contains("--frames")
        let links = args.contains("--links")

        let appEl = element(AXUIElementCreateApplication(target.pid), timeout: 2)
        let running = NSRunningApplication(processIdentifier: target.pid)
        let woke = wake(appEl, bundleID: running?.bundleIdentifier)
        func read() -> Walker {
            var w = Walker(frames: frames, links: links, focused: appEl.element(kAXFocusedUIElementAttribute),
                           clip: visibleOnly ? target.window.frame : nil)
            w.walk(target.window)
            return w
        }
        var w = read()
        // Chromium / Electron 刚打开无障碍树时是异步建的，第一次可能只有骨架
        for _ in 0..<2 where woke && w.textCount < 40 {
            usleep(700_000)
            w = read()
        }
        let lines = w.lines

        var head = "应用：\(running?.localizedName ?? "进程 \(target.pid)")"
        if let b = running?.bundleIdentifier { head += "（\(b)）" }
        head += "\n窗口：「\(target.window.title ?? "")」"
        if let id = target.window.windowID { head += " 窗口号 \(id)" }
        if frames, let f = target.window.frame { head += " {\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))}" }
        print(head + "\n")

        if !keywords.isEmpty {
            printMatches(lines, keywords: keywords, from: from, maxChars: maxChars)
        } else {
            // 从 from 行起，攒够 maxChars 字为止（至少一行）
            var end = from - 1
            var used = 0
            while end < lines.count, used == 0 || used + lines[end].count <= maxChars {
                used += lines[end].count + 1
                end += 1
            }
            if from <= lines.count { print(lines[(from - 1)..<end].joined(separator: "\n")) }
            if end < lines.count {
                print("\n（第 \(from)–\(end) 行，共 \(lines.count) 行。接着读：同样的参数加 --from \(end + 1)）")
            }
        }
        if w.hitLimit { print("（窗口内容太多，只读到第 \(lines.count) 行）") }
        if visibleOnly && w.offscreen > 0 {
            print("（只列出了画面上看得到的部分。画面外还有 \(w.offscreen) 块内容：加 --all 读整个窗口，或 --find 关键词 只看相关的行）")
        }
        if w.textCount == 0 { print("（这个窗口没有可读的文字：可能是画布 / 图片渲染的内容，需要截图看）") }
        return 0
    }

    private static let valueFlags: Set<String> = ["--window", "--app", "--pid", "--find", "--from", "--max"]
    private static let switchFlags: Set<String> = ["--ui-text", "--list-windows", "--all", "--frames", "--links"]
    private static let usage = """
    用法：TapKite --ui-text [--window <窗口号> | --app <应用名或 bundle id> | --pid <进程号>]
                              [--all] [--find <关键词|关键词>] [--from <行号>] [--max <字数>] [--frames] [--links]
          TapKite --list-windows
    默认只读画面上看得到的文字；--all 读整个窗口，--find 只看包含关键词的行，--from 接着上次读，
    --frames 给可操作的元素附上屏幕坐标，--links 给链接附上网址。
    """

    /// 包含任一关键词的行，带行号（和 --all 的行号一致），前后各带一行
    private static func printMatches(_ lines: [String], keywords: [String], from: Int, maxChars: Int) {
        let hits = lines.indices.filter { i in i + 1 >= from && keywords.contains { lines[i].lowercased().contains($0) } }
        guard !hits.isEmpty else { print("（没有包含「\(keywords.joined(separator: "」「"))」的行，共 \(lines.count) 行）"); return }
        var shown = Set<Int>()
        var used = 0
        var last = -2
        for (n, h) in hits.enumerated() {
            let range = max(0, h - 1)...min(lines.count - 1, h + 1)
            let chunk = range.filter { !shown.contains($0) }
            let size = chunk.reduce(0) { $0 + lines[$1].count + 8 }
            if used > 0, used + size > maxChars {
                print("\n（还有 \(hits.count - n) 处匹配没列出。接着看：同样的参数加 --from \(h + 1)）")
                return
            }
            if let first = chunk.first, first > last + 1, last >= 0 { print("--") }
            for i in chunk { print("\(i + 1): \(lines[i])"); shown.insert(i); last = i }
            used += size
        }
    }

    private struct Failure: Error { let message: String }

    private static func resolve(window: String?, app: String?, pid: String?) -> Result<(pid: pid_t, window: AXUIElement), Failure> {
        if let s = window {
            guard let id = CGWindowID(s),
                  let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
                  let p = info[kCGWindowOwnerPID as String] as? pid_t else { return .failure(Failure(message: "找不到窗口号 \(s)")) }
            let appEl = element(AXUIElementCreateApplication(p), timeout: 2)
            guard let w = appEl.elements(kAXWindowsAttribute).first(where: { $0.windowID == id }) else {
                return .failure(Failure(message: "窗口 \(s) 已关闭，或不在当前桌面上"))
            }
            return .success((p, element(w)))
        }
        let p: pid_t
        if let s = pid {
            guard let n = pid_t(s) else { return .failure(Failure(message: "进程号不对：\(s)")) }
            p = n
        } else if let s = app {
            let key = s.lowercased()
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
            guard let a = apps.first(where: { $0.bundleIdentifier?.lowercased() == key || $0.localizedName?.lowercased() == key })
                    ?? apps.first(where: { ($0.localizedName?.lowercased().contains(key) ?? false) }) else {
                return .failure(Failure(message: "没有在运行的应用：\(s)（用 --list-windows 看有哪些窗口）"))
            }
            p = a.processIdentifier
        } else {
            guard let a = NSWorkspace.shared.frontmostApplication else { return .failure(Failure(message: "没有前台应用")) }
            p = a.processIdentifier
        }
        let appEl = element(AXUIElementCreateApplication(p), timeout: 2)
        guard let w = appEl.element(kAXFocusedWindowAttribute) ?? appEl.element(kAXMainWindowAttribute)
                ?? appEl.elements(kAXWindowsAttribute).first else {
            return .failure(Failure(message: "这个应用没有窗口（或不在当前桌面上）"))
        }
        return .success((p, element(w)))
    }

    /// 各应用当前桌面上的窗口：窗口号、应用、标题（前台应用排最前）
    private static func listWindows() {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .sorted { ($0.processIdentifier == front ? 0 : 1) < ($1.processIdentifier == front ? 0 : 1) }
        print("窗口号\t应用\t标题")
        for a in apps {
            let appEl = element(AXUIElementCreateApplication(a.processIdentifier), timeout: 0.5)
            for w in appEl.elements(kAXWindowsAttribute) {
                guard let id = w.windowID else { continue }
                let mark = a.processIdentifier == front ? "（前台）" : ""
                print("\(id)\t\(a.localizedName ?? "?")\(mark)\t\(w.title ?? "")")
            }
        }
    }

    /// Chromium / Electron 默认不暴露网页内容，设 AXManualAccessibility 打开（对其他应用是空操作）
    private static func wake(_ appEl: AXUIElement, bundleID: String?) -> Bool {
        guard !(bundleID ?? "com.apple.").hasPrefix("com.apple.") else { return false }
        if (appEl.rawAttribute("AXManualAccessibility") as? NSNumber)?.boolValue == true { return false }
        return appEl.set("AXManualAccessibility", kCFBooleanTrue)
    }

    fileprivate static func element(_ e: AXUIElement, timeout: Float = 1) -> AXUIElement {
        AXUIElementSetMessagingTimeout(e, timeout)
        return e
    }

    private static func fail(_ s: String) {
        FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    }
}

/// 深度优先走一遍元素树：行内的文字拼成一行，遇到分块的容器换行。
/// clip ≠ nil 时只读画面上看得到的：整块在可见区域外的子树直接跳过（长网页也很快）
private struct Walker {
    let frames: Bool
    let links: Bool
    let focused: AXUIElement?
    let clip: CGRect?
    private(set) var lines: [String] = []
    /// 跳过的画面外子树
    private(set) var offscreen = 0
    /// 碰到了节点数 / 字数 / 时间上限
    private(set) var hitLimit = false
    private(set) var textCount = 0

    private var line = ""
    private var total = 0
    private var nodes = 0
    private let maxTotal = 400_000
    private let maxNodes = 40_000
    private let deadline = Date().addingTimeInterval(12)

    init(frames: Bool, links: Bool, focused: AXUIElement?, clip: CGRect?) {
        self.frames = frames
        self.links = links
        self.focused = focused
        self.clip = clip
    }

    private static let attrs = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                kAXValueAttribute, kAXChildrenAttribute, kAXPlaceholderValueAttribute,
                                kAXPositionAttribute, kAXSizeAttribute, kAXNumberOfCharactersAttribute, kAXURLAttribute]
    private static let textInputs: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let buttons: Set<String> = [kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXDisclosureTriangleRole]
    private static let skipRoles: Set<String> = [kAXScrollBarRole, kAXValueIndicatorRole, kAXSplitterRole, kAXGrowAreaRole,
                                                 kAXMenuBarRole, kAXMenuRole, kAXBusyIndicatorRole, kAXProgressIndicatorRole]
    private static let windowButtons: Set<String> = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
                                                     kAXFullScreenButtonSubrole]
    /// 行内元素：文字接在当前行后面
    private static let inlineRoles: Set<String> = ["AXLink", kAXStaticTextRole, kAXImageRole]
    /// 会裁剪子元素的容器：可见区域收窄到它们的范围
    private static let clipRoles: Set<String> = [kAXScrollAreaRole, "AXWebArea"]

    mutating func walk(_ el: AXUIElement) {
        walk(el, depth: 0, clip: clip)
        flush()
    }

    private mutating func walk(_ el: AXUIElement, depth: Int, clip: CGRect?) {
        if total + line.count >= maxTotal || nodes >= maxNodes || Date() > deadline { hitLimit = true; return }
        nodes += 1
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, Self.attrs as CFArray, [], &raw) == .success,
              let v = raw as? [AnyObject], v.count == Self.attrs.count else { return }
        func str(_ i: Int) -> String? {
            guard let s = v[i] as? String else { return nil }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let role = str(0) ?? "", subrole = str(1)
        if Self.skipRoles.contains(role) { return }
        var clip = clip
        let rect = Self.rect(v)
        let kids: [AXUIElement] = (v[5] as? [AnyObject])?.compactMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? UIText.element($0 as! AXUIElement) : nil
        } ?? []
        if let c = clip, let r = rect {
            if r.width > 1, r.height > 1 {
                guard r.intersects(c) else { offscreen += 1; return }
                if Self.clipRoles.contains(role) { clip = r.intersection(c) }
            } else if kids.isEmpty, r.origin != .zero || r.size != .zero {
                // Chromium 把滚出视口的内容报成贴在滚动容器边上、高或宽为 0~1 的框
                offscreen += 1
                return
            }
        }
        let label = str(2) ?? str(3)

        if subrole == kAXSecureTextFieldSubrole { block("[密码框]"); return }
        if Self.textInputs.contains(role) {
            var s = "[输入框" + (isFocused(el) ? "（焦点）" : "")
            if let l = label { s += "：\(l)" }
            if let p = str(6) { s += " 占位「\(p)」" }
            s += "]" + frame(rect)
            if let text = inputText(el, value: str(4), count: (v[9] as? NSNumber)?.intValue ?? 0) { s += " " + text }
            block(s)
            return
        }
        if Self.buttons.contains(role) {
            guard subrole.map({ !Self.windowButtons.contains($0) }) ?? true else { return }
            if let n = label ?? str(4) ?? shortText(kids) { append("[按钮：\(n)]" + frame(rect)) }
            return
        }
        if role == kAXCheckBoxRole || role == kAXRadioButtonRole {
            let on = (v[4] as? NSNumber)?.intValue ?? 0 != 0
            let name = label ?? shortText(kids) ?? ""
            append(role == kAXRadioButtonRole ? "\(on ? "(●)" : "(○)") \(name)" + frame(rect)
                                              : "\(on ? "[☑" : "[☐") \(name)]" + frame(rect))
            return
        }
        if role == kAXImageRole {
            if let l = label { append("[图片：\(l)]") }
            return
        }
        if role == "AXHeading" {
            flush()
            line = "# "
            if kids.isEmpty, let t = label ?? str(4) { append(t) }
            for k in kids { walk(k, depth: depth + 1, clip: clip) }
            flush()
            return
        }
        // --links：链接后面附上网址（只要 http(s)，应用内部的 file:// 之类没用）
        let url = links && role == "AXLink" ? (v[10] as? URL).map(\.absoluteString).flatMap { $0.hasPrefix("http") ? " <\($0)>" : nil } ?? "" : ""
        if kids.isEmpty || depth > 120 {
            // 叶子：文字取值，没有就用标题 / 描述
            if let t = str(4) ?? label { append(t + (role == "AXLink" || Self.debugRects ? frame(rect) : "") + url) }
            else if !url.isEmpty { append(url.trimmingCharacters(in: .whitespaces)) }
            return
        }
        // 容器：链接这类行内元素接着当前行，其余分块换行
        let isInline = Self.inlineRoles.contains(role)
        if !isInline { flush() }
        for k in kids { walk(k, depth: depth + 1, clip: clip) }
        if !url.isEmpty { line += url }
        if !isInline { flush() }
    }

    /// 输入框内容：只读可见部分时，很长的文本（文档、代码编辑器）只取画面上那一段
    private func inputText(_ el: AXUIElement, value: String?, count: Int) -> String? {
        guard clip != nil, count > 1500 else { return value }
        guard let rv = el.rawAttribute(kAXVisibleCharacterRangeAttribute), CFGetTypeID(rv) == AXValueGetTypeID() else { return value }
        var r = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &r), r.length > 0, let arg = AXValueCreate(.cfRange, &r) else { return value }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, arg, &out) == .success,
              let s = out as? String else { return value }
        return "（共 \(count) 字，下面是画面上的部分）\n" + s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isFocused(_ el: AXUIElement) -> Bool {
        guard let f = focused else { return false }
        return CFEqual(f, el)
    }

    /// 按钮、勾选框没有标题时取里面的文字（只看几层）
    private func shortText(_ kids: [AXUIElement]) -> String? {
        var out: [String] = []
        var left = 12
        func dig(_ els: [AXUIElement], _ depth: Int) {
            for e in els where left > 0 {
                left -= 1
                if let s = (e.string(kAXValueAttribute) ?? e.title ?? e.string(kAXDescriptionAttribute))?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { out.append(s); continue }
                if depth < 3 { dig(e.children, depth + 1) }
            }
        }
        dig(kids, 0)
        let s = out.joined(separator: " ")
        return s.isEmpty ? nil : String(s.prefix(80))
    }

    private static func rect(_ v: [AnyObject]) -> CGRect? {
        guard CFGetTypeID(v[7]) == AXValueGetTypeID(), CFGetTypeID(v[8]) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(v[7] as! AXValue, .cgPoint, &p), AXValueGetValue(v[8] as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }

    /// --frames：可操作的元素后面附上屏幕坐标（左上角原点）{x,y,宽,高}
    private static let debugRects = ProcessInfo.processInfo.environment["TAPKITE_UITEXT_RECTS"] != nil   // 调试：每段文字都带坐标

    private func frame(_ r: CGRect?) -> String {
        guard frames || Self.debugRects, let r else { return "" }
        return " {\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))}"
    }

    private mutating func append(_ s: String) {
        if !line.isEmpty, line != "# ", !line.hasSuffix(" ") { line += " " }
        line += s
        textCount += s.count
    }

    private mutating func block(_ s: String) {
        flush()
        lines.append(s)
        total += s.count + 1
        textCount += s.count
    }

    private mutating func flush() {
        let t = line.trimmingCharacters(in: .whitespaces)
        line = ""
        guard !t.isEmpty, t != "#" else { return }
        lines.append(t)
        total += t.count + 1
    }
}
