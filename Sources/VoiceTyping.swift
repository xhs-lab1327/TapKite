// VoiceTyping.swift — 输入框语音输入：点进输入框 → 右侧出现小麦克风 → 说话 → 文字落在光标处
//
// 组成
// - TextInputProbe（本文件）：判断 AX 元素 / 屏幕点 / 当前焦点是否为可输入文本控件（排除密码框）。会做 AX 调用，必须在后台线程调用。
// - FocusTracker（FocusTracker.swift）：跟踪前台应用的焦点文本控件。AXObserver 通知（焦点/窗口变化）+ 0.5s 轮询兜底（滚动等无通知的位移），
//   焦点进出、控件移动/改变大小、用户开始打字时在主线程回调 onChange。
// - MicBubble（MicBubble.swift）：输入框右侧内缘的小麦克风按钮。不激活、不抢焦点（目标应用的光标保持不动），可触摸（随航）或鼠标点击。
// - TextInserter（TextInserter.swift）：把识别结果插入到目标控件光标处：① AX 设置选中文本（原生控件，读回验证）→ ② Unicode 键入 → ③ 剪贴板粘贴。
// - AppContextReader（AppContextReader.swift）：AI 手势时读长按处的场景；判断和文字整理在 VoiceTypingRules.swift、AppContext.swift。
//
// 线程约定
// - TextInputProbe / TextInserter 的同步方法会做 AX 调用（可能阻塞到超时），只在后台线程调用；*Async 版本自带后台队列，回调回主线程。
// - FocusTracker / MicBubble 的 API 只在主线程调用；它们内部把 AX 工作放到串行后台队列。
// - 所有新取得的 AX 元素都设置 0.4s 消息超时（AX 默认 6s，曾导致整体卡死）。
//
// 坐标：对外一律 CG 全局坐标（主屏左上角原点，y 向下），内部用 ScreenGeometry 转换。
// 隐私：不记录按键内容，也不把识别出的文字写进日志（只记长度与插入方式）。
import Cocoa
import ApplicationServices

// MARK: - 文本控件

/// 一个可输入的文本控件（在探测瞬间捕获）
struct TextFocus {
    let element: AXUIElement
    let pid: pid_t
    let bundleID: String?
    /// 控件的「可见部分」：已按所在滚动区域与窗口裁剪，CG 全局坐标。麦克风按钮据此摆放。
    var frame: CGRect
    let role: String
    let subrole: String?
    /// 是否位于网页内容（AXWebArea）中：Safari / Chrome / Electron 的网页输入框
    let isWebContent: Bool
    /// 控件自身 frame（未裁剪；放在滚动视图里的多行文本视图可能比可见区域大得多）
    var elementFrame: CGRect
    /// 探测时的选区 / 光标（UTF-16 偏移）。插入前若不得不重新聚焦，用它恢复光标，避免「聚焦即全选」吞掉原文。
    var selection: CFRange?
    /// 所在窗口
    let window: AXUIElement?
    /// 所在窗口的 CGWindowLevel（普通窗口为 0）；麦克风按钮至少比它高一层
    let windowLevel: Int
    /// 用于裁剪可见区域的祖先元素（滚动区域…… + 窗口）
    let clipElements: [AXUIElement]
    /// 网页里的终端（xterm.js：OpenCove、VS Code 等）：接收键盘的是光标处一个隐藏的辅助输入框，编辑按终端处理
    var isWebTerminal = false
    /// 办公软件里读不到内容的编辑区（表格的单元格区域、幻灯片）：不是文本控件，但点一下再打字就是在填格子 / 写文本框。
    /// 只能点选 + 键入 / 粘贴，读不到内容
    var isCanvas = false

    /// 是否为同一个 AX 元素
    func isSameElement(as other: TextFocus?) -> Bool {
        guard let o = other else { return false }
        return pid == o.pid && CFEqual(element, o.element)
    }

    var appName: String { NSRunningApplication(processIdentifier: pid)?.localizedName ?? "应用" }
    var summary: String { "\(isWebTerminal ? "终端" : isCanvas ? "编辑区" : subrole ?? role)\(isWebContent ? "(网页)" : "")·\(appName)" }
}

// MARK: - 文本控件探测

enum TextInputProbe {
    static let textRoles = TextInputRules.textRoles
    static let secureSubrole = TextInputRules.secureSubrole
    static let nonTextRoles = TextInputRules.nonTextRoles
    static let stopRoles = TextInputRules.stopRoles
    static let terminalBundleIDs = TextInputRules.terminalBundleIDs

    /// 办公软件的编辑区在辅助功能里不是文本控件，读不到里面的格子 / 文本框：bundle id → 命中的角色。
    /// Excel 的单元格区域是一整块 AXUnknown，PowerPoint 的幻灯片编辑区是 AXLayoutArea（文本框不出现在辅助功能里）
    static let officeCanvasRoles: [String: String] = ["com.microsoft.Excel": "AXUnknown", "com.microsoft.Powerpoint": "AXLayoutArea"]

    /// 探测用的串行后台队列（FocusTracker 与 *Async 方法共用）
    static let queue = DispatchQueue(label: "tapkite.voicetyping.probe", qos: .userInitiated)

    // MARK: 纯逻辑

    static func classify(_ t: TextTraits) -> TextInputKind { TextInputRules.classify(t) }
    static func clip(_ frame: CGRect, by clips: [CGRect]) -> CGRect { TextInputRules.clip(frame, by: clips) }
    static func isUsable(_ r: CGRect) -> Bool { TextInputRules.isUsable(r) }
    static func overlaps(_ pointed: String, _ selection: String) -> Bool { AppContextRules.overlaps(pointed, selection) }
    static func splitParagraph(_ s: String, at offset: Int) -> (before: String, paragraph: String, after: String) {
        AppContextRules.splitParagraph(s, at: offset)
    }

    // MARK: 公开探测（后台线程）

    /// 元素是否为可编辑文本（排除密码框）
    static func textFocus(of element: AXUIElement) -> TextFocus? {
        warnIfMain("textFocus(of:)")
        guard case .info(let info) = inspect(element), info.kind == .editable,
              case .focus(let f) = buildFocus(info) else { return nil }
        return f
    }

    /// 屏幕点（CG 坐标）处是否为可输入文本控件：命中元素起向上最多找 4 层父元素。
    /// 命中的是本应用自己的窗口（触控层、麦克风按钮）时，改为在其下方的应用窗口里命中。
    /// 没命中时依次：① 第三方应用稍等再测一次——Chromium / Electron 的命中测试先同步返回按包围盒估算的结果（层叠、浮层多时常错），
    /// 准确结果异步算好、下一次才拿得到；② 按在输入框外围的留白里（命中的是包着输入框的容器）；③ 该应用的焦点输入框正好框住这个点。
    static func textFocus(at point: CGPoint) -> TextFocus? {
        warnIfMain("textFocus(at:)")
        guard AXIsProcessTrusted(), var hit = hitTest(point) else { return nil }
        var trail: [ElementInfo?] = []
        if let f = textFocus(climbingFrom: hit, trail: &trail) { return f }
        guard let pid = hit.pid, pid != vtOwnPid else { return nil }
        if let f = officeCanvas(hit, pid: pid, at: point) {
            Log.diag("[语音输入] 长按在 \(f.appName) 的编辑区上，说完点一下按下的位置再键入")
            return f
        }
        let first = describe(trail)
        var again = ""
        if !(VoiceAX.bundleID(pid) ?? "com.apple.").hasPrefix("com.apple.") {
            usleep(150_000)
            if let h = hitTest(point) {
                trail = []
                if let f = textFocus(climbingFrom: h, trail: &trail) {
                    Log.diag("[语音输入] 长按处再测一次才命中输入框（第一次：\(first)）")
                    return f
                }
                hit = h
                again = "；再测：" + describe(trail)
            }
        }
        if let f = webTerminal(from: hit) {
            Log.diag("[语音输入] 长按在 \(f.summary) 上，输入交给 xterm 的辅助输入框")
            return f
        }
        if let f = textFocus(around: hit, at: point) {
            Log.diag("[语音输入] 长按在 \(f.summary) 外围的留白里，按输入框处理")
            return f
        }
        if let f = focusedText(pid: pid), f.frame.insetBy(dx: -4, dy: -4).contains(point) {
            Log.diag("[语音输入] 长按处命中不到输入框，改用应用当前焦点的 \(f.summary)（命中：\(first)）")
            return f
        }
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        Log.diag("[语音输入] 长按处没找到输入框 · \(app) (\(Int(point.x)),\(Int(point.y)))：\(first)\(again)")
        return nil
    }

    /// 办公软件的编辑区：读不到格子 / 文本框的位置，frame 取按下点周围约一个格子大小，提示框、麦克风按钮贴着它摆。
    /// 不和元素自己报的位置求交：Excel 报的单元格区域位置是偏的，按在格子上也常落在它外面（命中测试给的元素才可信）
    private static func officeCanvas(_ hit: AXUIElement, pid: pid_t, at p: CGPoint) -> TextFocus? {
        guard let b = VoiceAX.bundleID(pid), let role = officeCanvasRoles[b],
              case .info(let info) = inspect(hit), info.traits.role == role,
              case .ok(let box) = VoiceAX.readFrame(hit), box.width >= 200, box.height >= 120,
              case .focus(var f) = buildFocus(info) else { return nil }
        f.frame = CGRect(x: p.x - 40, y: p.y - 11, width: 80, height: 22)
        f.isCanvas = true
        f.selection = nil
        return f
    }

    /// 输入框外围的留白：例如聊天框只有已有文字的那几行是真正的可编辑区，下面整片空白属于外层容器。
    /// 命中的容器不大、里面恰好一个可输入控件、且该控件横向覆盖按下点 → 算按在这个输入框上
    private static func textFocus(around container: AXUIElement, at p: CGPoint) -> TextFocus? {
        guard let role = container.role, role == kAXGroupRole || role == kAXScrollAreaRole,
              case .ok(let box) = VoiceAX.readFrame(container), box.height <= 400, box.width <= 1600 else { return nil }
        var pending: [(AXUIElement, Int)] = [(container, 0)]
        var visited = 0
        var found: [ElementInfo] = []
        while !pending.isEmpty, visited < 80 {
            let (el, depth) = pending.removeFirst()
            visited += 1
            let (err, v) = VoiceAX.copy(el, [kAXRoleAttribute, "AXEditable", kAXChildrenAttribute])
            guard err == .success, let r = v[0].string else { continue }
            if depth > 0, textRoles.contains(r) || v[1].bool == true {
                if case .info(let info) = inspect(el), info.kind == .editable { found.append(info) }
                if found.count > 1 { return nil }   // 不止一个输入框：说不清是哪个
                continue
            }
            guard depth < 8, !nonTextRoles.contains(r) else { continue }
            for c in (v[2].value as? [AXUIElement]) ?? [] { pending.append((VoiceAX.timed(c), depth + 1)) }
        }
        guard let info = found.first, case .focus(let f) = buildFocus(info),
              p.x >= f.frame.minX - 8, p.x <= f.frame.maxX + 8 else { return nil }
        return f
    }

    /// 网页终端（xterm.js：OpenCove、VS Code 等）：画面是 canvas / 一行行文字，整片都不是输入框，
    /// 接收键盘的是光标处一个隐藏的小输入框。按在终端画面上 → 向上找到 .xterm 根，取里面的辅助输入框；
    /// 位置大小用整个终端（辅助输入框只有一个字符大，光标不在画面里时甚至是 0）
    private static func webTerminal(from hit: AXUIElement) -> TextFocus? {
        guard let root = xtermRoot(from: hit) else { return nil }
        // 辅助输入框在 .xterm-screen > .xterm-helpers 里；不进逐行渲染的文字层、读屏层（子元素很多）
        let skip: Set<String> = ["xterm-rows", "xterm-accessibility", "xterm-decoration-container"]
        var pending: [(AXUIElement, Int)] = [(root, 0)]
        var visited = 0
        while !pending.isEmpty, visited < 60 {
            let (el, depth) = pending.removeFirst()
            visited += 1
            let (err, v) = VoiceAX.copy(el, ["AXDOMClassList", kAXChildrenAttribute])
            guard err == .success else { continue }
            let cls = v[0].value as? [String] ?? []
            if cls.contains("xterm-helper-textarea") {
                guard case .info(let info) = inspect(el), info.kind == .editable,
                      case .focus(let f) = buildFocus(info, frameOf: root), f.isWebTerminal else { return nil }
                return f
            }
            guard depth < 5, skip.isDisjoint(with: cls) else { continue }
            for c in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VoiceAX.timed(c), depth + 1)) }
        }
        return nil
    }

    /// 命中元素往上最多 8 层里带 .xterm 的那个（xterm.js 终端的根）
    static func xtermRoot(from hit: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = hit
        for _ in 0..<8 {
            guard let c = cur, let r = c.role, !stopRoles.contains(r) else { return nil }
            if classList(c).contains("xterm") { return c }
            cur = VoiceAX.parent(c)
        }
        return nil
    }

    /// 从命中元素起向上最多找 4 层；trail 记下每层的判定（诊断用）
    private static func textFocus(climbingFrom hit: AXUIElement, trail: inout [ElementInfo?]) -> TextFocus? {
        var cur: AXUIElement? = hit
        for _ in 0...4 {
            guard let c = cur else { return nil }
            guard case .info(let info) = inspect(c) else { trail.append(nil); return nil }
            trail.append(info)
            switch info.kind {
            case .editable:
                if case .focus(let f) = buildFocus(info) { return f }
                return nil
            case .secure, .readOnly:
                return nil
            case .notText:
                if info.pid == vtOwnPid { return nil }
                if let r = info.traits.role, stopRoles.contains(r) { return nil }
                cur = VoiceAX.parent(c)
            }
        }
        return nil
    }

    /// 诊断用：每层「角色/子角色[判定] e可编辑 v值可设 s选区可设（1/0/- 未知）、frame、网页 class」，nil = 应用无响应
    private static func describe(_ chain: [ElementInfo?]) -> String {
        chain.map { $0.map(describe) ?? "(无响应)" }.joined(separator: " ← ")
    }

    private static func describe(_ info: ElementInfo) -> String {
        let t = info.traits
        func b(_ v: Bool?) -> String { v.map { $0 ? "1" : "0" } ?? "-" }
        var s = "\(t.role ?? "?")\(t.subrole.map { "/\($0)" } ?? "")[\(info.kind)] e\(b(t.editable))v\(b(t.valueSettable))s\(b(t.selectedTextSettable))"
        if case .ok(let r) = VoiceAX.readFrame(info.element) { s += " \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
        let cls = classList(info.element)
        if !cls.isEmpty { s += " ." + cls.prefix(3).joined(separator: ".") }
        return s
    }

    /// 当前前台应用的焦点文本控件
    static func focusedText() -> TextFocus? {
        warnIfMain("focusedText()")
        guard AXIsProcessTrusted() else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AX.systemWide, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        if case .focus(let f) = analyzeFocused(VoiceAX.timed(v as! AXUIElement)) { return f }
        return nil
    }

    /// 指定应用的焦点文本控件
    static func focusedText(pid: pid_t) -> TextFocus? {
        if case .focus(let f) = probeFocused(pid: pid, previous: nil) { return f }
        return nil
    }

    /// 后台探测屏幕点，结果回到主线程（供长按入口使用）
    static func textFocusAsync(at point: CGPoint, completion: @escaping (TextFocus?) -> Void) {
        queue.async {
            let f = textFocus(at: point)
            DispatchQueue.main.async { completion(f) }
        }
    }

    // MARK: 提前看一眼（一次按下多半要成为长按时）

    /// 刚提前看过的那一点和结果（只在 queue 上读写）
    private static var early: (point: CGPoint, at: TimeInterval, focus: TextFocus?)?

    /// 提前看这一点是不是输入框（后台），结果留给紧接着的 textFocusUsingEarly 用：
    /// 长按成立时不用再等这一趟（实测中位 230ms），胶囊和语音键都能早出来
    static func prefetchTextFocus(at point: CGPoint) {
        queue.async { early = (point, ProcessInfo.processInfo.systemUptime, textFocus(at: point)) }
    }

    /// 同 textFocus(at:)，但 1.5 秒内刚提前看过同一点、当时是输入框的，直接用那次的结果。在 queue 上调用。
    /// 提前看的那次说不是输入框的不算数：这时再看一遍（按下之后界面可能才变出输入框）
    static func textFocusUsingEarly(at point: CGPoint) -> TextFocus? {
        defer { early = nil }
        if let e = early, let f = e.focus, hypot(e.point.x - point.x, e.point.y - point.y) <= 3,
           ProcessInfo.processInfo.systemUptime - e.at < 1.5 { return f }
        return textFocus(at: point)
    }

    /// 后台探测当前焦点文本控件，结果回到主线程
    static func focusedTextAsync(completion: @escaping (TextFocus?) -> Void) {
        queue.async {
            let f = focusedText()
            DispatchQueue.main.async { completion(f) }
        }
    }

    /// AI 手势用：长按处的场景（后台线程）。见 AppContextReader
    static func appContext(at point: CGPoint, target: TextFocus?) -> AppContext? { AppContextReader.read(at: point, target: target) }

    // MARK: 内部

    private static var warnedMain = false
    static func warnIfMain(_ api: String) {
        guard Thread.isMainThread, !warnedMain else { return }
        warnedMain = true
        Log.info("[语音输入] ⚠️ TextInputProbe.\(api) 在主线程调用：AX 可能阻塞，请改到后台队列")
    }

    private struct ElementInfo {
        let element: AXUIElement
        let pid: pid_t
        let bundleID: String?
        let traits: TextTraits
        let kind: TextInputKind
    }

    private enum Inspection {
        case info(ElementInfo)
        case busy
        case gone
    }

    /// 读取元素特征并判定（1 次批量读取 + 最多 2 次「可设置」查询；明确不是文本的角色提前返回）
    private static func inspect(_ raw: AXUIElement) -> Inspection {
        let el = VoiceAX.timed(raw)
        guard let pid = el.pid else { return .gone }
        let bid = pid == vtOwnPid ? Bundle.main.bundleIdentifier : VoiceAX.bundleID(pid)
        let (err, v) = VoiceAX.copy(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, "AXEditable"])
        if err == .cannotComplete { return .busy }
        guard err == .success else { return .gone }
        var t = TextTraits(role: v[0].string, subrole: v[1].string, editable: v[3].bool, enabled: v[2].bool, bundleID: bid)
        if pid == vtOwnPid {   // 本应用自己的窗口一律不算
            return .info(ElementInfo(element: el, pid: pid, bundleID: bid, traits: t, kind: .notText))
        }
        let quick = classify(t)
        if quick == .secure || t.role == nil || nonTextRoles.contains(t.role!) || t.enabled == false {
            return .info(ElementInfo(element: el, pid: pid, bundleID: bid, traits: t, kind: quick))
        }
        t.valueSettable = VoiceAX.settable(el, kAXValueAttribute)
        t.selectedTextSettable = VoiceAX.settable(el, kAXSelectedTextAttribute)
        var kind = classify(t)
        if kind == .notText, t.valueSettable == true {
            // 只有 AXValue 可设置的非常规角色：仅当位于网页中才算输入框
            t.isWebContent = ancestry(of: el).isWeb
            kind = classify(t)
        }
        return .info(ElementInfo(element: el, pid: pid, bundleID: bid, traits: t, kind: kind))
    }

    private struct Ancestry {
        var isWeb = false
        var clips: [AXUIElement] = []
        var window: AXUIElement?
    }

    /// 一次向上遍历：是否在网页里、裁剪用的滚动区域、所在窗口
    private static func ancestry(of el: AXUIElement) -> Ancestry {
        var a = Ancestry()
        var cur = VoiceAX.parent(el)
        var depth = 0
        while let c = cur, depth < 48 {
            guard let r = c.role else { break }
            if r == "AXWebArea" { a.isWeb = true }
            else if r == kAXScrollAreaRole { a.clips.append(c) }
            else if r == kAXWindowRole { a.window = c; break }
            else if r == kAXApplicationRole { break }
            cur = VoiceAX.parent(c)
            depth += 1
        }
        if a.window == nil, let w = el.element(kAXWindowAttribute) { a.window = VoiceAX.timed(w) }
        if let w = a.window { a.clips.append(w) }
        return a
    }

    /// 由判定为可编辑的元素构造 TextFocus（含可见区域、窗口层级、当前选区）；box：改用这个元素的位置大小（网页终端用整个终端）
    private static func buildFocus(_ info: ElementInfo, frameOf box: AXUIElement? = nil) -> ProbeOutcome {
        var el = info.element
        var role = info.traits.role ?? ""
        var subrole = info.traits.subrole
        // 网页 contenteditable：命中的可能是内部节点，爬到可编辑根，让按钮贴着整个编辑框
        if !textRoles.contains(role) {
            for _ in 0..<8 {
                guard let p = VoiceAX.parent(el) else { break }
                let (err, v) = VoiceAX.copy(p, [kAXRoleAttribute, kAXSubroleAttribute, "AXEditable"])
                guard err == .success, let pr = v[0].string, v[2].bool == true,
                      !stopRoles.contains(pr), !nonTextRoles.contains(pr) else { break }
                el = p; role = pr; subrole = v[1].string
                if textRoles.contains(pr) { break }
            }
        }
        let anc = ancestry(of: el)
        let ef: CGRect
        switch VoiceAX.readFrame(box ?? el) {
        case .ok(let f): ef = f
        case .busy: return .unknown
        case .gone: return .none
        }
        var clipFrames: [CGRect] = []
        for c in anc.clips { if case .ok(let f) = VoiceAX.readFrame(c) { clipFrames.append(f) } }
        let visible = clip(ef, by: clipFrames)
        guard isUsable(visible) else { return .none }
        var level = 0
        if let w = anc.window, let wid = w.windowID, let l = VoiceAX.windowLayer(wid) { level = l }
        var f = TextFocus(element: el, pid: info.pid, bundleID: info.bundleID, frame: visible, role: role, subrole: subrole,
                          isWebContent: info.traits.isWebContent || anc.isWeb, elementFrame: ef,
                          selection: VoiceAX.selectedRange(el), window: anc.window, windowLevel: level, clipElements: anc.clips)
        if f.isWebContent { f.isWebTerminal = classList(el).contains("xterm-helper-textarea") }
        return .focus(f)
    }

    private static func classList(_ el: AXUIElement) -> [String] {
        VoiceAX.copy(el, ["AXDOMClassList"]).1.first?.value as? [String] ?? []
    }

    /// 焦点元素：自身不是文本时最多向上看 2 层（个别网页把焦点报在可编辑根的子节点上）
    private static func analyzeFocused(_ el: AXUIElement) -> ProbeOutcome {
        var cur: AXUIElement? = el
        for _ in 0...2 {
            guard let c = cur else { return .none }
            switch inspect(c) {
            case .busy: return .unknown
            case .gone: return .none
            case .info(let info):
                switch info.kind {
                case .editable: return buildFocus(info)
                case .secure, .readOnly: return .none
                case .notText:
                    if info.pid == vtOwnPid { return .none }
                    if let r = info.traits.role, stopRoles.contains(r) || nonTextRoles.contains(r) { return .none }
                    cur = VoiceAX.parent(c)
                }
            }
        }
        return .none
    }

    /// FocusTracker 用：同一元素只刷新位置（便宜），换了元素才完整判定
    static func probeFocused(pid: pid_t, previous: TextFocus?) -> ProbeOutcome {
        guard pid != vtOwnPid else { return .none }
        let (err, el) = VoiceAX.focusedElement(ofApp: pid)
        if err == .cannotComplete { return .unknown }
        guard let el else { return .none }
        if let p = previous, p.pid == pid, CFEqual(p.element, el) { return refresh(p) }
        return analyzeFocused(el)
    }

    /// 刷新已知控件的位置、可见区域与选区
    private static func refresh(_ p: TextFocus) -> ProbeOutcome {
        let ef: CGRect
        switch VoiceAX.readFrame(p.element) {
        case .ok(let f): ef = f
        case .busy: return .unknown
        case .gone: return .none
        }
        var clipFrames: [CGRect] = []
        for c in p.clipElements {
            switch VoiceAX.readFrame(c) {
            case .ok(let f): clipFrames.append(f)
            case .busy: return .unknown
            case .gone: return .none   // 所在滚动区域 / 窗口没了
            }
        }
        let visible = clip(ef, by: clipFrames)
        guard isUsable(visible) else { return .none }
        var n = p
        n.frame = visible
        n.elementFrame = ef
        n.selection = VoiceAX.selectedRange(p.element) ?? p.selection
        return .focus(n)
    }

    /// 屏幕点命中测试；命中本应用窗口（触控层 / 麦克风按钮）时，按前→后顺序在下方其他应用的窗口里命中。
    /// 逐个候选尝试：第三方透明覆盖窗口（不接收鼠标）命中不到具体元素，跳过即可。
    static func hitTest(_ p: CGPoint) -> AXUIElement? {
        var el: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(AX.systemWide, Float(p.x), Float(p.y), &el)
        if let e = el, e.pid != vtOwnPid { return VoiceAX.timed(e) }
        if err == .cannotComplete { return nil }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var tried = Set<pid_t>()
        for d in list {
            guard tried.count < 5 else { break }
            guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pid != vtOwnPid, !tried.contains(pid),
                  let bd = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let b = CGRect(x: bd["X"] ?? 0, y: bd["Y"] ?? 0, width: bd["Width"] ?? 0, height: bd["Height"] ?? 0)
            guard b.contains(p) else { continue }
            tried.insert(pid)
            var hit: AXUIElement?
            let e = AXUIElementCopyElementAtPosition(AX.app(pid), Float(p.x), Float(p.y), &hit)
            if e == .cannotComplete { return nil }   // 这个应用无响应：不要越过它去命中更下面的窗口
            guard e == .success, let hit else { continue }
            VoiceAX.timed(hit)
            if hit.role == kAXApplicationRole { continue }
            // 点不在这个应用的任何窗口里时，按应用命中会退回成它的菜单栏：BetterDisplay、ChatGPT 这类盖满整屏、
            // 不接收鼠标的透明浮层窗口就是这样（实测在屏幕任何位置都命中 AXMenuBar 0,0 屏宽x30）。
            // 不跳过的话，长按终端、AI 手势都会认成这个浮层应用（不是输入框、场景也错）。真的菜单栏窗口（层级 24/25）照常
            if let r = hit.role, r == kAXMenuBarRole || r == "AXMenuBarItem" {
                let layer = d[kCGWindowLayer as String] as? Int ?? 0
                if !(24...25).contains(layer) { continue }
            }
            return hit
        }
        return nil
    }
}
