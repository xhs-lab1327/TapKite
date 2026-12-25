// VoiceTyping.swift — 输入框语音输入：点进输入框 → 右侧出现小麦克风 → 说话 → 文字落在光标处
//
// 组成
// - TextInputProbe：判断 AX 元素 / 屏幕点 / 当前焦点是否为可输入文本控件（排除密码框）。会做 AX 调用，必须在后台线程调用。
// - FocusTracker：跟踪前台应用的焦点文本控件。AXObserver 通知（焦点/窗口变化）+ 0.5s 轮询兜底（滚动等无通知的位移），
//   焦点进出、控件移动/改变大小、用户开始打字时在主线程回调 onChange。
// - MicBubble：输入框右侧内缘的小麦克风按钮。不激活、不抢焦点（目标应用的光标保持不动），可触摸（随航）或鼠标点击。
// - TextInserter：把识别结果插入到目标控件光标处：① AX 设置选中文本（原生控件，读回验证）→ ② Unicode 键入 → ③ 剪贴板粘贴。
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
import Carbon
import QuartzCore

private let vtTrue: CFTypeRef = kCFBooleanTrue
private let vtOwnPid: pid_t = getpid()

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

/// 判定结果
enum TextInputKind: Equatable {
    case editable   // 可输入
    case secure     // 密码框（一律排除）
    case readOnly   // 文本控件但只读
    case notText
}

/// 判定所需的元素特征（纯数据，便于测试）。nil 表示「应用没有回答 / 不支持该查询」。
struct TextTraits {
    var role: String?
    var subrole: String? = nil
    /// AXEditable（网页元素提供）
    var editable: Bool? = nil
    /// AXValue 是否可设置
    var valueSettable: Bool? = nil
    /// AXSelectedText 是否可设置
    var selectedTextSettable: Bool? = nil
    var enabled: Bool? = nil
    var isWebContent = false
    var bundleID: String? = nil
}

// MARK: - AX 小工具（本文件内部）

fileprivate enum AXAttr {
    case value(CFTypeRef)
    case error(AXError)
    var value: CFTypeRef? { if case .value(let v) = self { return v }; return nil }
    var bool: Bool? { (value as? NSNumber)?.boolValue }
    var string: String? { value as? String }
}

fileprivate enum FrameRead {
    case ok(CGRect)
    case gone   // 元素已销毁 / 没有位置
    case busy   // 目标应用无响应（超时）
}

fileprivate enum ProbeOutcome {
    case focus(TextFocus)
    case none
    case unknown   // 目标应用暂时无响应：保持现状，不要因此收起按钮
}

fileprivate enum VT {
    static let elementTimeout: Float = 0.4

    @discardableResult
    static func timed(_ e: AXUIElement, _ t: Float = elementTimeout) -> AXUIElement {
        AXUIElementSetMessagingTimeout(e, t)
        return e
    }

    /// 一次 IPC 读取多个属性；每一项要么是值，要么是该项的错误。
    /// 个别应用（Java、老 Carbon）不支持批量读取：此时逐个读取。
    static func copy(_ el: AXUIElement, _ names: [String]) -> (AXError, [AXAttr]) {
        var out: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        if err != .success && err != .cannotComplete && err != .invalidUIElement {
            return copyOneByOne(el, names)
        }
        guard err == .success, let out else { return (err == .success ? .failure : err, []) }
        let arr = (out as NSArray) as [AnyObject]
        guard arr.count == names.count else { return (.failure, []) }
        return (.success, arr.map { v -> AXAttr in
            if CFGetTypeID(v) == AXValueGetTypeID() {
                let av = v as! AXValue
                if AXValueGetType(av) == .axError {
                    var e = AXError.failure
                    _ = AXValueGetValue(av, .axError, &e)
                    return .error(e)
                }
            }
            return .value(v)
        })
    }

    private static func copyOneByOne(_ el: AXUIElement, _ names: [String]) -> (AXError, [AXAttr]) {
        var out: [AXAttr] = []
        var anyValue = false
        for n in names {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(el, n as CFString, &v)
            if e == .cannotComplete { return (.cannotComplete, []) }
            if e == .invalidUIElement { return (.invalidUIElement, []) }
            if e == .success, let v { out.append(.value(v)); anyValue = true } else { out.append(.error(e)) }
        }
        return (anyValue ? .success : .failure, out)
    }

    static func settable(_ el: AXUIElement, _ name: String) -> Bool? {
        var b = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(el, name as CFString, &b) == .success else { return nil }
        return b.boolValue
    }

    static func parent(_ el: AXUIElement) -> AXUIElement? {
        el.element(kAXParentAttribute).map { timed($0) }
    }

    static func readFrame(_ el: AXUIElement) -> FrameRead {
        let (err, v) = copy(el, [kAXPositionAttribute, kAXSizeAttribute])
        if err == .cannotComplete { return .busy }
        guard err == .success, v.count == 2 else { return .gone }
        for a in v { if case .error(let e) = a { return e == .cannotComplete ? .busy : .gone } }
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = v[0].value, CFGetTypeID(pv) == AXValueGetTypeID(), AXValueGetValue(pv as! AXValue, .cgPoint, &p),
              let sv = v[1].value, CFGetTypeID(sv) == AXValueGetTypeID(), AXValueGetValue(sv as! AXValue, .cgSize, &s)
        else { return .gone }
        return .ok(CGRect(origin: p, size: s))
    }

    static func selectedRange(_ el: AXUIElement) -> CFRange? {
        guard let v = el.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange(location: 0, length: 0)
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }

    @discardableResult
    static func setSelectedRange(_ el: AXUIElement, _ r: CFRange) -> Bool {
        var r = r
        guard let v = AXValueCreate(.cfRange, &r) else { return false }
        return el.set(kAXSelectedTextRangeAttribute, v)
    }

    static func numberOfCharacters(_ el: AXUIElement) -> Int? {
        (el.rawAttribute(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
    }

    /// 应用的焦点元素：(错误码, 元素)
    static func focusedElement(ofApp pid: pid_t) -> (AXError, AXUIElement?) {
        var v: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AX.app(pid), kAXFocusedUIElementAttribute as CFString, &v)
        guard err == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return (err == .success ? .noValue : err, nil) }
        return (.success, timed(v as! AXUIElement))
    }

    static func windowLayer(_ wid: CGWindowID) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
              let d = list.first else { return nil }
        return d[kCGWindowLayer as String] as? Int
    }

    private static var bundleCache: [pid_t: String] = [:]
    private static let cacheLock = NSLock()
    static func bundleID(_ pid: pid_t) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let b = bundleCache[pid] { return b.isEmpty ? nil : b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundleCache[pid] = b ?? ""
        return b
    }
}

// MARK: - 文本控件探测

enum TextInputProbe {
    /// 规范的文本输入角色（AXSearchField 通常是 AXTextField 的子角色，这里也接受直接作为角色的情况）
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
    static let secureSubrole = "AXSecureTextField"
    /// 明确不是文本输入的角色（其中不少 AXValue 可设置：滑块、复选框、分段控件……）
    static let nonTextRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXRadioGroupRole, kAXSliderRole, kAXIncrementorRole,
        kAXScrollBarRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole,
        "AXMenuBarItem", kAXImageRole, kAXWindowRole, kAXSheetRole, kAXDrawerRole, kAXApplicationRole,
        kAXSplitterRole, kAXColorWellRole, kAXDisclosureTriangleRole, kAXTabGroupRole, kAXToolbarRole,
        kAXProgressIndicatorRole, kAXBusyIndicatorRole, kAXLevelIndicatorRole, kAXValueIndicatorRole,
        kAXRelevanceIndicatorRole, kAXRulerRole, kAXRulerMarkerRole, kAXGrowAreaRole, kAXHandleRole,
        "AXDockItem", "AXDateField", "AXTimeField", "AXSystemWide", "AXStepper",
    ]
    /// 向上查找时到这些角色就停止
    static let stopRoles: Set<String> = [kAXWindowRole, kAXSheetRole, kAXApplicationRole, "AXWebArea", kAXMenuBarRole, kAXMenuRole]
    /// 终端：主视图是只读的 AXTextArea，但用户确实在里面「打字」（插入走键入/粘贴）
    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
    ]

    /// 办公软件的编辑区在辅助功能里不是文本控件，读不到里面的格子 / 文本框：bundle id → 命中的角色。
    /// Excel 的单元格区域是一整块 AXUnknown，PowerPoint 的幻灯片编辑区是 AXLayoutArea（文本框不出现在辅助功能里）
    static let officeCanvasRoles: [String: String] = ["com.microsoft.Excel": "AXUnknown", "com.microsoft.Powerpoint": "AXLayoutArea"]

    /// 探测用的串行后台队列（FocusTracker 与 *Async 方法共用）
    static let queue = DispatchQueue(label: "tapkite.voicetyping.probe", qos: .userInitiated)

    // MARK: 纯逻辑

    /// 角色判定表
    static func classify(_ t: TextTraits) -> TextInputKind {
        guard let role = t.role, !role.isEmpty else { return .notText }
        if t.subrole == secureSubrole || role == secureSubrole { return .secure }
        if nonTextRoles.contains(role) { return .notText }
        if t.enabled == false { return .notText }
        let signals = [t.editable, t.valueSettable, t.selectedTextSettable]
        if textRoles.contains(role) {
            if signals.contains(where: { $0 == true }) { return .editable }
            if role == kAXTextAreaRole, let b = t.bundleID, terminalBundleIDs.contains(b) { return .editable }
            if signals.contains(where: { $0 == false }) { return .readOnly }
            return .editable   // 全部未知（应用没实现「可设置」查询）：宽松处理
        }
        // 其他角色（网页 contenteditable、自定义文本视图……）
        if t.editable == true || t.selectedTextSettable == true { return .editable }
        if t.valueSettable == true && t.isWebContent { return .editable }
        return .notText
    }

    /// 用祖先（滚动区域、窗口）的 frame 裁剪控件 frame，得到可见部分
    static func clip(_ frame: CGRect, by clips: [CGRect]) -> CGRect {
        var r = frame.standardized
        for c in clips where !c.isNull && c.width > 0 && c.height > 0 {
            r = r.intersection(c.standardized)
            if r.isNull { return .null }
        }
        return r
    }

    /// 可见部分是否足够放按钮
    static func isUsable(_ r: CGRect) -> Bool { !r.isNull && r.width >= 2 && r.height >= 2 }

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
        if !(VT.bundleID(pid) ?? "com.apple.").hasPrefix("com.apple.") {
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
        guard let b = VT.bundleID(pid), let role = officeCanvasRoles[b],
              case .info(let info) = inspect(hit), info.traits.role == role,
              case .ok(let box) = VT.readFrame(hit), box.width >= 200, box.height >= 120,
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
              case .ok(let box) = VT.readFrame(container), box.height <= 400, box.width <= 1600 else { return nil }
        var pending: [(AXUIElement, Int)] = [(container, 0)]
        var visited = 0
        var found: [ElementInfo] = []
        while !pending.isEmpty, visited < 80 {
            let (el, depth) = pending.removeFirst()
            visited += 1
            let (err, v) = VT.copy(el, [kAXRoleAttribute, "AXEditable", kAXChildrenAttribute])
            guard err == .success, let r = v[0].string else { continue }
            if depth > 0, textRoles.contains(r) || v[1].bool == true {
                if case .info(let info) = inspect(el), info.kind == .editable { found.append(info) }
                if found.count > 1 { return nil }   // 不止一个输入框：说不清是哪个
                continue
            }
            guard depth < 8, !nonTextRoles.contains(r) else { continue }
            for c in (v[2].value as? [AXUIElement]) ?? [] { pending.append((VT.timed(c), depth + 1)) }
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
            let (err, v) = VT.copy(el, ["AXDOMClassList", kAXChildrenAttribute])
            guard err == .success else { continue }
            let cls = v[0].value as? [String] ?? []
            if cls.contains("xterm-helper-textarea") {
                guard case .info(let info) = inspect(el), info.kind == .editable,
                      case .focus(let f) = buildFocus(info, frameOf: root), f.isWebTerminal else { return nil }
                return f
            }
            guard depth < 5, skip.isDisjoint(with: cls) else { continue }
            for c in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VT.timed(c), depth + 1)) }
        }
        return nil
    }

    /// 命中元素往上最多 8 层里带 .xterm 的那个（xterm.js 终端的根）
    private static func xtermRoot(from hit: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = hit
        for _ in 0..<8 {
            guard let c = cur, let r = c.role, !stopRoles.contains(r) else { return nil }
            if classList(c).contains("xterm") { return c }
            cur = VT.parent(c)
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
                cur = VT.parent(c)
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
        if case .ok(let r) = VT.readFrame(info.element) { s += " \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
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
        if case .focus(let f) = analyzeFocused(VT.timed(v as! AXUIElement)) { return f }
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

    // MARK: 内部

    private static var warnedMain = false
    private static func warnIfMain(_ api: String) {
        guard Thread.isMainThread, !warnedMain else { return }
        warnedMain = true
        Log.info("[语音输入] ⚠️ TextInputProbe.\(api) 在主线程调用：AX 可能阻塞，请改到后台队列")
    }

    fileprivate struct ElementInfo {
        let element: AXUIElement
        let pid: pid_t
        let bundleID: String?
        let traits: TextTraits
        let kind: TextInputKind
    }

    fileprivate enum Inspection {
        case info(ElementInfo)
        case busy
        case gone
    }

    /// 读取元素特征并判定（1 次批量读取 + 最多 2 次「可设置」查询；明确不是文本的角色提前返回）
    fileprivate static func inspect(_ raw: AXUIElement) -> Inspection {
        let el = VT.timed(raw)
        guard let pid = el.pid else { return .gone }
        let bid = pid == vtOwnPid ? Bundle.main.bundleIdentifier : VT.bundleID(pid)
        let (err, v) = VT.copy(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute, "AXEditable"])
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
        t.valueSettable = VT.settable(el, kAXValueAttribute)
        t.selectedTextSettable = VT.settable(el, kAXSelectedTextAttribute)
        var kind = classify(t)
        if kind == .notText, t.valueSettable == true {
            // 只有 AXValue 可设置的非常规角色：仅当位于网页中才算输入框
            t.isWebContent = ancestry(of: el).isWeb
            kind = classify(t)
        }
        return .info(ElementInfo(element: el, pid: pid, bundleID: bid, traits: t, kind: kind))
    }

    fileprivate struct Ancestry {
        var isWeb = false
        var clips: [AXUIElement] = []
        var window: AXUIElement?
    }

    /// 一次向上遍历：是否在网页里、裁剪用的滚动区域、所在窗口
    fileprivate static func ancestry(of el: AXUIElement) -> Ancestry {
        var a = Ancestry()
        var cur = VT.parent(el)
        var depth = 0
        while let c = cur, depth < 48 {
            guard let r = c.role else { break }
            if r == "AXWebArea" { a.isWeb = true }
            else if r == kAXScrollAreaRole { a.clips.append(c) }
            else if r == kAXWindowRole { a.window = c; break }
            else if r == kAXApplicationRole { break }
            cur = VT.parent(c)
            depth += 1
        }
        if a.window == nil, let w = el.element(kAXWindowAttribute) { a.window = VT.timed(w) }
        if let w = a.window { a.clips.append(w) }
        return a
    }

    /// 由判定为可编辑的元素构造 TextFocus（含可见区域、窗口层级、当前选区）；box：改用这个元素的位置大小（网页终端用整个终端）
    fileprivate static func buildFocus(_ info: ElementInfo, frameOf box: AXUIElement? = nil) -> ProbeOutcome {
        var el = info.element
        var role = info.traits.role ?? ""
        var subrole = info.traits.subrole
        // 网页 contenteditable：命中的可能是内部节点，爬到可编辑根，让按钮贴着整个编辑框
        if !textRoles.contains(role) {
            for _ in 0..<8 {
                guard let p = VT.parent(el) else { break }
                let (err, v) = VT.copy(p, [kAXRoleAttribute, kAXSubroleAttribute, "AXEditable"])
                guard err == .success, let pr = v[0].string, v[2].bool == true,
                      !stopRoles.contains(pr), !nonTextRoles.contains(pr) else { break }
                el = p; role = pr; subrole = v[1].string
                if textRoles.contains(pr) { break }
            }
        }
        let anc = ancestry(of: el)
        let ef: CGRect
        switch VT.readFrame(box ?? el) {
        case .ok(let f): ef = f
        case .busy: return .unknown
        case .gone: return .none
        }
        var clipFrames: [CGRect] = []
        for c in anc.clips { if case .ok(let f) = VT.readFrame(c) { clipFrames.append(f) } }
        let visible = clip(ef, by: clipFrames)
        guard isUsable(visible) else { return .none }
        var level = 0
        if let w = anc.window, let wid = w.windowID, let l = VT.windowLayer(wid) { level = l }
        var f = TextFocus(element: el, pid: info.pid, bundleID: info.bundleID, frame: visible, role: role, subrole: subrole,
                          isWebContent: info.traits.isWebContent || anc.isWeb, elementFrame: ef,
                          selection: VT.selectedRange(el), window: anc.window, windowLevel: level, clipElements: anc.clips)
        if f.isWebContent { f.isWebTerminal = classList(el).contains("xterm-helper-textarea") }
        return .focus(f)
    }

    fileprivate static func classList(_ el: AXUIElement) -> [String] {
        VT.copy(el, ["AXDOMClassList"]).1.first?.value as? [String] ?? []
    }

    /// 焦点元素：自身不是文本时最多向上看 2 层（个别网页把焦点报在可编辑根的子节点上）
    fileprivate static func analyzeFocused(_ el: AXUIElement) -> ProbeOutcome {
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
                    cur = VT.parent(c)
                }
            }
        }
        return .none
    }

    /// FocusTracker 用：同一元素只刷新位置（便宜），换了元素才完整判定
    fileprivate static func probeFocused(pid: pid_t, previous: TextFocus?) -> ProbeOutcome {
        guard pid != vtOwnPid else { return .none }
        let (err, el) = VT.focusedElement(ofApp: pid)
        if err == .cannotComplete { return .unknown }
        guard let el else { return .none }
        if let p = previous, p.pid == pid, CFEqual(p.element, el) { return refresh(p) }
        return analyzeFocused(el)
    }

    /// 刷新已知控件的位置、可见区域与选区
    fileprivate static func refresh(_ p: TextFocus) -> ProbeOutcome {
        let ef: CGRect
        switch VT.readFrame(p.element) {
        case .ok(let f): ef = f
        case .busy: return .unknown
        case .gone: return .none
        }
        var clipFrames: [CGRect] = []
        for c in p.clipElements {
            switch VT.readFrame(c) {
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
        n.selection = VT.selectedRange(p.element) ?? p.selection
        return .focus(n)
    }

    /// 屏幕点命中测试；命中本应用窗口（触控层 / 麦克风按钮）时，按前→后顺序在下方其他应用的窗口里命中。
    /// 逐个候选尝试：第三方透明覆盖窗口（不接收鼠标）命中不到具体元素，跳过即可。
    private static func hitTest(_ p: CGPoint) -> AXUIElement? {
        var el: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(AX.systemWide, Float(p.x), Float(p.y), &el)
        if let e = el, e.pid != vtOwnPid { return VT.timed(e) }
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
            VT.timed(hit)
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

// MARK: - AI 场景

/// 手指按住的图片（或没有文字的一块画面）的截图
struct PointedImage {
    /// JPEG 文件路径（Agent 的临时目录）
    let path: String
    /// 屏幕上的区域（CG 坐标）
    let frame: CGRect
    /// true：界面标明是图片；false：只是这块地方没有文字
    let isImage: Bool
    /// 按下处（CG 坐标）
    let finger: CGPoint
}

/// AI 手势时一起交给模型的场景：长按处的应用、窗口、网页、选中的文字、手指按住的内容、终端画面
struct AppContext {
    var app: String
    var bundleID: String?
    var windowTitle: String?
    var windowID: CGWindowID?
    var pageTitle: String?
    var url: String?
    var selection: String?
    /// 手指是不是按在选区上：true 时用户指的就是整段选中的文字（这时不取手指下的内容）；nil = 判断不了
    var fingerOnSelection: Bool?
    /// 手指按住的内容（按在输入框上、按在选区上时不取：输入框内容另外给，选区就是要的内容）
    var pointed: String?
    /// 用户指的内容（手指在选区上时是选区，否则是手指按住的内容）前面、后面紧挨着的文字：帮 Agent 理解上下文，被截断的一头带「……」
    var before: String?
    var after: String?
    /// 手指按住处的链接网址（里面的链接 + 外层整张卡片的链接；Electron 应用的文档卡片等）
    var links: [String] = []
    /// 手指按住的是图片 / 没有文字的画面：截下来的图（这时 pointed 是它周围的文字）
    var image: PointedImage?
    /// 终端画面上的文字（最后几十行）
    var terminal: String?

    /// 给快速判断（改写 / 提问）的简短场景
    var brief: String {
        var s = "在「\(app)」里" + (windowTitle.map { "，窗口「\($0)」" } ?? "")
        if let t = selection { s += "\n选中的文字：\(t.prefix(600))" }
        return s
    }

    /// 给 Agent 的完整场景
    var full: String {
        var lines = ["应用：\(app)" + (bundleID.map { "（\($0)）" } ?? "")]
        let win = [windowTitle.map { "「\($0)」" }, windowID.map { "窗口号 \($0)" }].compactMap { $0 }
        if !win.isEmpty { lines.append("窗口：" + win.joined(separator: "，")) }
        if let u = url { lines.append("网页：" + (pageTitle.map { "「\($0)」 " } ?? "") + u) }
        if let t = selection {
            let note = fingerOnSelection.map { $0 ? "（手指按在选区上）" : "（手指没按在选区上）" } ?? ""
            lines.append("\n【选中的文字\(note)】\n\(t)")
        }
        if let im = image {
            let f = im.frame
            lines.append(im.isImage ? "\n【手指按住的是一张图片】" : "\n【手指按住的地方没有文字（可能是图片、图表或画面）】")
            var shot = "截图：\(im.path)（屏幕区域 \(Int(f.minX)),\(Int(f.minY)) 大小 \(Int(f.width))×\(Int(f.height))）"
            if !im.isImage, f.width > 0, f.height > 0 {
                shot += "，手指在截图里从左数约 \(Int((im.finger.x - f.minX) / f.width * 100))%、从上数约 \(Int((im.finger.y - f.minY) / f.height * 100))% 处"
            }
            lines.append(shot)
            if let t = pointed { lines.append("\n【图片周围的文字（不是图片里的内容）】\n\(t)") }
        } else if let t = pointed {
            lines.append("\n【手指按住的内容】\n\(t)")
        }
        let anchor = fingerOnSelection == true ? "选区" : "手指按住处"
        if let t = before { lines.append("\n【\(anchor)前面的内容（上下文）】\n\(t)") }
        if let t = after { lines.append("\n【\(anchor)后面的内容（上下文）】\n\(t)") }
        if !links.isEmpty { lines.append("链接：" + links.joined(separator: "\n链接：")) }
        if let t = terminal { lines.append("\n【终端画面上的内容】\n\(t)") }
        return lines.joined(separator: "\n")
    }

    /// 日志用：只记有哪些、多长，不记内容
    var summary: String {
        var parts = [app]
        if let w = windowTitle { parts.append("窗口「\(w.prefix(30))」") }
        if url != nil { parts.append("网页") }
        if let t = selection { parts.append("选中 \(t.count) 字" + (fingerOnSelection.map { $0 ? "（手指在选区上）" : "（手指不在选区上）" } ?? "")) }
        if let im = image { parts.append(im.isImage ? "手指下是图片（已截图）" : "手指下没有文字（已截图）") }
        if let t = pointed { parts.append("手指下 \(t.count) 字") }
        if before != nil || after != nil { parts.append("前后文 \(before?.count ?? 0)+\(after?.count ?? 0) 字") }
        if !links.isEmpty { parts.append("链接 \(links.count) 个") }
        if let t = terminal { parts.append("终端 \(t.split(separator: "\n").count) 行") }
        return parts.joined(separator: " · ")
    }
}

extension TextInputProbe {
    /// AI 手势用：长按处的场景（后台线程）。target = 长按处的输入框：有就不取手指下的内容（输入框内容另外给），终端则取画面文字
    static func appContext(at point: CGPoint, target: TextFocus?) -> AppContext? {
        warnIfMain("appContext(at:)")
        guard AXIsProcessTrusted() else { return nil }
        let hit = hitTest(point)
        guard let pid = target?.pid ?? hit?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != vtOwnPid,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let here = hit.flatMap { $0.pid == pid ? $0 : nil }
        var c = AppContext(app: app.localizedName ?? "pid \(pid)", bundleID: app.bundleIdentifier)

        let window = target?.window ?? here?.element(kAXWindowAttribute).map { VT.timed($0) }
            ?? VT.timed(AX.app(pid)).element(kAXFocusedWindowAttribute).map { VT.timed($0) }
        if let w = window { c.windowTitle = vtText(w.title); c.windowID = w.windowID }

        // 网页：往上找到 AXWebArea，取网址和页面标题（Electron 应用自己的 file:// 之类不算）
        // 手指下没有东西可查（用键盘唤起的字条给的是屏幕外的点）：从键盘焦点所在的元素往上找
        let (_, focused) = VT.focusedElement(ofApp: pid)
        var web: AXUIElement?
        var cur = target?.element ?? here ?? focused
        for _ in 0..<60 {
            guard let el = cur, let r = el.role, r != kAXWindowRole, r != kAXApplicationRole else { break }
            if r == "AXWebArea" { web = el; break }
            cur = VT.parent(el)
        }
        if let w = web, let u = (w.rawAttribute("AXURL") as? NSURL)?.absoluteString, u.hasPrefix("http") {
            c.url = u
            c.pageTitle = vtText(w.title)
        }

        // 选中的文字：先问焦点元素（输入框、原生文本视图），网页正文里的选区用文本标记读；顺带取选区在屏幕上的范围
        var sel = focused.flatMap { $0.subrole == secureSubrole ? nil : vtText($0.string(kAXSelectedTextAttribute)) }
        // 选区从哪读到的：焦点元素里的字符范围，或网页里的文本标记范围（取前后文要回到同一处读）
        let focusedSel = sel == nil ? nil : focused.flatMap { el in VT.selectedRange(el).flatMap { $0.length > 0 ? (el, $0) : nil } }
        var webSel: (AXUIElement, CFTypeRef)?
        var selFrames = focusedSel.flatMap { selectionBounds($0.0, $0.1) }.map { [$0] } ?? []
        if let w = web, let range = w.rawAttribute("AXSelectedTextMarkerRange") {
            if sel == nil { sel = vtText(param(w, "AXStringForTextMarkerRange", range) as? String) }
            if sel != nil {
                webSel = (w, range)
                if let f = bounds(w, "AXBoundsForTextMarkerRange", range) { selFrames.append(f) }
            }
        }
        c.selection = sel.map { String($0.prefix(3000)) }

        if let t = target, t.isWebTerminal || terminalBundleIDs.contains(t.bundleID ?? "") {
            c.terminal = t.isWebTerminal ? here.flatMap(xtermText) : terminalText(t.element)
        } else if target == nil, let h = here {
            // 手指按在选区上：用户指的是整段选中的文字，不是手指下那一行。选区范围读不到时看手指下的文字在不在选区里
            let p = pointedText(h, at: point)
            if let s = sel {
                if !selFrames.isEmpty { c.fingerOnSelection = selFrames.contains { $0.insetBy(dx: -12, dy: -12).contains(point) } }
                else if let t = p?.text, Self.overlaps(t, s) { c.fingerOnSelection = true }
            }
            // 前后文：Agent 能看出用户指的这段在讲什么、要不要再往前后多读
            let deadline = CFAbsoluteTimeGetCurrent() + 0.4
            if c.fingerOnSelection == true {
                if let (w, r) = webSel { (c.before, c.after) = markerContext(w, r, deadline: deadline) }
                if c.before == nil, c.after == nil, let (el, r) = focusedSel { (c.before, c.after) = rangeContext(el, r) }
            } else {
                // 图片没有文字可读（往上找到的只是旁边的名字、时间、按钮）：先把它截下来
                if let wid = c.windowID, let (f, isImage) = imageUnder(h, at: point), let path = capture(f, windowID: wid) {
                    c.image = PointedImage(path: path, frame: f, isImage: isImage, finger: point)
                }
                c.pointed = p?.text
                if let el = p?.element {
                    c.before = neighborText(el, before: true, deadline: deadline)
                    c.after = neighborText(el, before: false, deadline: deadline)
                } else {
                    (c.before, c.after) = (p?.before, p?.after)
                }
            }
            c.links = p?.links ?? []
        }
        return c
    }

    /// 前后文各取多少字
    private static let contextChars = 800

    /// 文本控件里选区前后的文字
    private static func rangeContext(_ el: AXUIElement, _ r: CFRange) -> (String?, String?) {
        let n = VT.numberOfCharacters(el) ?? 0
        let b0 = max(0, r.location - contextChars), a0 = r.location + r.length
        let before = r.location > 0 ? vtText(string(of: el, in: CFRange(location: b0, length: r.location - b0))) : nil
        let after = n > a0 ? vtText(string(of: el, in: CFRange(location: a0, length: min(contextChars, n - a0)))) : nil
        return (before.map { b0 > 0 ? "……" + $0 : $0 }, after.map { a0 + contextChars < n ? $0 + "……" : $0 })
    }

    /// 网页选区前后的文字：起点所在元素里起点之前的那截，再加上前面的兄弟元素；终点那头同理
    private static func markerContext(_ web: AXUIElement, _ range: CFTypeRef, deadline: CFAbsoluteTime) -> (String?, String?) {
        guard CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else { return (nil, nil) }
        let r = range as! AXTextMarkerRange
        func side(_ m: AXTextMarker, before: Bool) -> String? {
            guard let v = param(web, "AXUIElementForTextMarker", m), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            let el = VT.timed(v as! AXUIElement)
            var near = ""
            if let w = param(web, "AXTextMarkerRangeForUIElement", el), CFGetTypeID(w) == AXTextMarkerRangeGetTypeID() {
                let whole = w as! AXTextMarkerRange
                let part = before ? AXTextMarkerRangeCreate(nil, AXTextMarkerRangeCopyStartMarker(whole), m)
                                  : AXTextMarkerRangeCreate(nil, m, AXTextMarkerRangeCopyEndMarker(whole))
                near = param(web, "AXStringForTextMarkerRange", part) as? String ?? ""
            }
            return neighborText(el, before: before, seed: near, deadline: deadline)
        }
        return (side(AXTextMarkerRangeCopyStartMarker(r), before: true), side(AXTextMarkerRangeCopyEndMarker(r), before: false))
    }

    /// 元素前面（或后面）紧挨着的文字：从同一层离它最近的兄弟往外取，这一层不够再往上一层，到网页 / 窗口为止。
    /// seed：元素自己里面挨着那头的一截（选区起点之前 / 终点之后）
    private static func neighborText(_ el: AXUIElement, before: Bool, seed: String = "", deadline: CFAbsoluteTime) -> String? {
        var parts: [String] = []   // 由近到远
        var total = 0
        func add(_ s: String) {
            guard let t = vtText(s) else { return }
            let piece = before ? String(t.suffix(contextChars - total)) : String(t.prefix(contextChars - total))
            parts.append(piece)
            total += piece.count
        }
        add(seed)
        var node = el
        climb: for _ in 0..<8 {
            guard total < contextChars, CFAbsoluteTimeGetCurrent() < deadline,
                  let parent = VT.parent(node), let role = parent.role, ![kAXWindowRole, kAXApplicationRole].contains(role) else { break }
            let kids = parent.children
            guard let i = kids.firstIndex(where: { CFEqual($0, node) }) else { break }
            for k in before ? Array(kids[..<i].reversed()) : Array(kids[(i + 1)...]) {
                guard total < contextChars else { break climb }
                guard CFAbsoluteTimeGetCurrent() < deadline else { break climb }
                add(collectText(VT.timed(k), budget: 40, maxChars: before ? 1500 : contextChars - total).text)
            }
            if stopRoles.contains(role) { break }
            node = parent
        }
        guard !parts.isEmpty else { return nil }
        let text = (before ? parts.reversed() : parts).joined(separator: "\n")
        guard total >= contextChars else { return text }
        return before ? "……" + text : text + "……"
    }

    private static func param(_ el: AXUIElement, _ attr: String, _ arg: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(el, attr as CFString, arg, &v) == .success ? v : nil
    }

    /// 文本控件里选区在屏幕上的范围（CG 坐标）
    private static func selectionBounds(_ el: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        return bounds(el, kAXBoundsForRangeParameterizedAttribute, arg)
    }

    /// 带参数读一个屏幕范围（选区、文本标记范围的外框）；读不到或是空的返回 nil
    private static func bounds(_ el: AXUIElement, _ attr: String, _ arg: CFTypeRef) -> CGRect? {
        guard let v = param(el, attr, arg), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var f = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &f), f.width > 1, f.height > 1 else { return nil }
        return f
    }

    /// 手指下的文字和选中的文字是不是同一处：一段包含另一段，或手指下文字的中间一截在选区里（忽略空白）
    static func overlaps(_ pointed: String, _ selection: String) -> Bool {
        let p = String(pointed.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        let s = String(selection.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard !p.isEmpty, s.count >= 2 else { return false }
        if s.contains(p) || p.contains(s) { return true }
        guard p.count > 24 else { return false }
        let mid = p.index(p.startIndex, offsetBy: (p.count - 24) / 2)
        return s.contains(p[mid..<p.index(mid, offsetBy: 24)])
    }

    /// 手指下是不是图片：命中元素本身或它下面几层里盖住按下处的 AXImage；
    /// 都没有时，命中元素自己一个字都没有也截（网页里用背景图、画布画的图不一定是 AXImage；幻灯片编辑区的文字也读不到）：
    /// 不太大就截整块，很大就截按下处周围一块
    private static func imageUnder(_ hit: AXUIElement, at p: CGPoint) -> (CGRect, Bool)? {
        var pending: [(AXUIElement, Int)] = [(hit, 0)]
        var visited = 0
        while !pending.isEmpty, visited < 60 {
            let (el, depth) = pending.removeFirst()
            visited += 1
            let (err, v) = VT.copy(el, [kAXRoleAttribute, kAXChildrenAttribute])
            guard err == .success else { continue }
            if v[0].string == kAXImageRole, case .ok(let f) = VT.readFrame(el), f.contains(p),
               f.width >= 40, f.height >= 40, f.width <= 1600, f.height <= 1200 {
                return (f, true)
            }
            guard depth < 4 else { continue }
            for k in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VT.timed(k), depth + 1)) }
        }
        guard case .ok(let f) = VT.readFrame(hit), f.contains(p), f.width >= 80, f.height >= 80,
              collectText(hit, budget: 60, maxChars: 1).text.isEmpty else { return nil }
        if f.width <= 1600, f.height <= 1000 { return (f, false) }
        let w = min(f.width, 1200), h = min(f.height, 800)
        let x = min(max(p.x - w / 2, f.minX), f.maxX - w), y = min(max(p.y - h / 2, f.minY), f.maxY - h)
        return (CGRect(x: x, y: y, width: w, height: h), false)
    }

    /// 截下窗口里的这块区域（只截目标窗口：不会带上本工具的光环和面板），存成 JPEG 放到 Agent 的临时目录。
    /// 没有屏幕录制权限时不截
    private static func capture(_ rect: CGRect, windowID: CGWindowID) -> String? {
        guard CGPreflightScreenCaptureAccess(),
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? NSDictionary, let win = CGRect(dictionaryRepresentation: b) else { return nil }
        let crop = rect.intersection(win)
        guard crop.width >= 20, crop.height >= 20 else { return nil }
        let dir = ACPRewriter.agentTempDir
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let whole = dir.appendingPathComponent("window-\(stamp).png")
        let out = dir.appendingPathComponent("pointed-\(stamp).jpg")
        defer { try? FileManager.default.removeItem(at: whole) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-t", "png", "-l", String(windowID), whole.path]
        do { try task.run() } catch { Log.info("[场景] 截图失败：\(error.localizedDescription)"); return nil }
        let deadline = Date().addingTimeInterval(3)
        while task.isRunning && Date() < deadline { usleep(20_000) }
        if task.isRunning { task.terminate(); Log.info("[场景] 截图超时"); return nil }
        guard task.terminationStatus == 0, let src = CGImageSourceCreateWithURL(whole as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let scale = CGFloat(img.width) / win.width
        let px = CGRect(x: (crop.minX - win.minX) * scale, y: (crop.minY - win.minY) * scale,
                        width: crop.width * scale, height: crop.height * scale).integral
        guard var part = img.cropping(to: px) else { return nil }
        // 长边超过 1568 像素模型那边也会缩小：先缩好，附在消息里的数据小一些
        let longest = max(part.width, part.height)
        if longest > 1568, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            let k = 1568 / Double(longest)
            let w = Int(Double(part.width) * k), h = Int(Double(part.height) * k)
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let r = ctx.makeImage() { part = r }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, part, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out.path : nil
    }

    /// 原生终端：画面上看得到的文字；读不到可见范围就取缓冲区最后一段
    private static func terminalText(_ el: AXUIElement) -> String? {
        var s: String?
        if let v = el.rawAttribute(kAXVisibleCharacterRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(v as! AXValue, .cfRange, &r), r.length > 0 { s = string(of: el, in: r) }
        }
        if s == nil, let n = VT.numberOfCharacters(el), n > 0 {
            s = string(of: el, in: CFRange(location: max(0, n - 6000), length: min(n, 6000)))
        }
        return s.flatMap { lastLines($0) }
    }

    /// xterm.js 终端：只有文字在 DOM 里时读得到（读屏模式的 .xterm-accessibility-tree，或 DOM 渲染的 .xterm-rows）；
    /// canvas / WebGL 渲染时画面只是图片
    private static func xtermText(_ hit: AXUIElement) -> String? {
        guard let root = xtermRoot(from: hit) else { return nil }
        var pending: [(AXUIElement, Int)] = [(root, 0)]
        var rowsBox: AXUIElement?
        while !pending.isEmpty, rowsBox == nil {
            let (el, depth) = pending.removeFirst()
            let (err, v) = VT.copy(el, ["AXDOMClassList", kAXChildrenAttribute])
            guard err == .success else { continue }
            let cls = v[0].value as? [String] ?? []
            if cls.contains("xterm-accessibility-tree") || cls.contains("xterm-rows") { rowsBox = el; break }
            guard depth < 3 else { continue }
            for k in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VT.timed(k), depth + 1)) }
        }
        guard let box = rowsBox else { return nil }
        let rows = box.children.suffix(80).map { collectText(VT.timed($0), budget: 30, maxChars: 400).text }
        return lastLines(rows.joined(separator: "\n"))
    }

    private struct Pointed {
        var text: String
        var links: [String]
        /// 取到文字的元素：前后文从它的兄弟取
        var element: AXUIElement?
        /// 大段文字控件里按下处那一段的前后文（同一个控件里直接取好）
        var before: String?
        var after: String?
    }

    /// 手指按住的内容：从命中元素往上，取第一个文字够多、又还没大到整片区域的元素里的文字；
    /// 顺带收集里面的链接和外层的链接（整张卡片是一个链接时，文字在链接里面）
    private static func pointedText(_ hit: AXUIElement, at p: CGPoint) -> Pointed? {
        var outer: [String] = []
        var up: AXUIElement? = hit
        for _ in 0..<10 {
            guard let el = up, let r = el.role, !stopRoles.contains(r) else { break }
            if r == "AXLink", let u = httpURL(el.rawAttribute(kAXURLAttribute)) { outer.append(u) }
            up = VT.parent(el)
        }
        // 大段文字的控件（只读文本视图等）：取按下处那一段，和它前后的文字
        if let n = VT.numberOfCharacters(hit), n > 2000 {
            return textAround(hit, at: p, count: n).map { Pointed(text: $0.text, links: outer, before: $0.before, after: $0.after) }
        }
        var el = hit
        var best = (text: "", links: [String]())
        var bestEl = hit
        for level in 0..<4 {
            if level > 0 {
                guard let up = VT.parent(el), let r = up.role, !stopRoles.contains(r) else { break }
                el = up
            }
            if case .ok(let f) = VT.readFrame(el), f.height > 480 || f.width * f.height > 640 * 360 { break }   // 再往上就是整块区域了
            let t = collectText(el, budget: 120, maxChars: 2000)
            if t.text.count > best.text.count { best = t; bestEl = el }
            if best.text.count >= 60 { break }
        }
        var seen = Set<String>()
        let links = (outer + best.links).filter { seen.insert($0).inserted }.prefix(5)
        return best.text.isEmpty ? nil : Pointed(text: best.text, links: Array(links), element: bestEl)
    }

    private static func httpURL(_ v: CFTypeRef?) -> String? {
        guard let u = (v as? URL)?.absoluteString, u.hasPrefix("http"), u.count <= 500 else { return nil }
        return u
    }

    /// 按文档顺序收集元素里的文字（最多 budget 个节点、maxChars 个字）和里面链接的网址；密码框跳过，图片用它的描述
    private static func collectText(_ root: AXUIElement, budget: Int, maxChars: Int) -> (text: String, links: [String]) {
        var parts: [String] = []
        var links: [String] = []
        var total = 0
        var left = budget
        func add(_ s: String) { parts.append(s); total += s.count }
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard left > 0, total < maxChars else { return }
            left -= 1
            let (err, v) = VT.copy(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                        kAXChildrenAttribute, kAXNumberOfCharactersAttribute, kAXURLAttribute])
            guard err == .success, v[1].string != secureSubrole else { return }
            let label = vtText(v[2].string) ?? vtText(v[3].string)
            if v[0].string == "AXLink", let u = httpURL(v[6].value) { links.append(u) }
            if v[0].string == kAXImageRole { if let d = label { add("[图片：\(d)]") }; return }
            let kids = (v[4].value as? [AXUIElement]) ?? []
            guard kids.isEmpty || depth >= 8 else { for k in kids { walk(VT.timed(k), depth + 1) }; return }
            // 叶子：取值（很长的只取开头），没有值就用标题 / 描述
            let n = (v[5].value as? NSNumber)?.intValue ?? 0
            let value = n > maxChars ? string(of: el, in: CFRange(location: 0, length: maxChars)) : el.string(kAXValueAttribute)
            if let s = vtText(value) ?? label { add(s) }
        }
        walk(root, 0)
        return (String(parts.joined(separator: " ").prefix(maxChars)), links)
    }

    /// 长文本里按下处所在的那一段，和它前后的文字（各约 contextChars 字）
    private static func textAround(_ el: AXUIElement, at p: CGPoint, count n: Int) -> (text: String, before: String?, after: String?)? {
        var pt = p
        guard let arg = AXValueCreate(.cgPoint, &pt) else { return nil }
        var rv: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXRangeForPositionParameterizedAttribute as CFString, arg, &rv) == .success,
              let rv, CFGetTypeID(rv) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &r) else { return nil }
        let span = 2 * contextChars + 600
        let start = max(0, min(r.location - contextChars - 300, n - span))
        let len = min(span, n - start)
        guard let s = string(of: el, in: CFRange(location: start, length: len)) else { return nil }
        let (b, t, a) = splitParagraph(s, at: r.location - start)
        guard let text = vtText(t) else { return nil }
        return (text, vtText(b).map { start > 0 ? "……" + $0 : $0 }, vtText(a).map { start + len < n ? $0 + "……" : $0 })
    }

    /// 把一段文字按 offset（UTF-16）所在的段落拆成：前面、这一段、后面。段落太长时只取 offset 前后各 400 字当「这一段」
    static func splitParagraph(_ s: String, at offset: Int) -> (before: String, paragraph: String, after: String) {
        let ns = s as NSString
        let o = min(max(0, offset), ns.length)
        var para = ns.paragraphRange(for: NSRange(location: min(o, max(0, ns.length - 1)), length: 0))
        if para.length > 800 {
            let lo = max(para.location, o - 400), hi = min(NSMaxRange(para), o + 400)
            para = NSRange(location: lo, length: hi - lo)
        }
        return (ns.substring(to: para.location), ns.substring(with: para), ns.substring(from: NSMaxRange(para)))
    }

    private static func string(of el: AXUIElement, in range: CFRange) -> String? {
        var r = range
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, arg, &v) == .success else { return nil }
        return v as? String
    }

    /// 最后 60 行、最多 4000 字（去掉末尾空行）
    private static func lastLines(_ s: String) -> String? {
        var lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        let out = String(lines.suffix(60).joined(separator: "\n").suffix(4000))
        return out.isEmpty ? nil : out
    }
}

/// 去掉首尾空白，空串当作没有
private func vtText(_ s: String?) -> String? {
    guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    return t
}

// MARK: - 焦点跟踪

final class FocusTracker {
    static let shared = FocusTracker()

    /// 主线程回调：焦点进入 / 离开可输入文本控件，或控件移动 / 改变大小（nil = 收起按钮）。
    /// 用户在键盘上打字后，同一控件会回调 nil（按钮收起），直到焦点换到别的控件或用鼠标再次点进该控件。
    var onChange: ((TextFocus?) -> Void)?
    /// 主线程回调：焦点在文本控件中时用户按下了键盘（不含本应用合成的按键；不提供按键内容）
    var onTyping: (() -> Void)?
    /// 打字时收起按钮（默认开）
    var hidesWhileTyping = true
    /// 为非 Apple 应用设置 AXManualAccessibility，让 Chrome / Electron 暴露网页里的输入框（每个进程只设一次）
    var enablesWebAccessibility = true

    /// 当前焦点文本控件（不论按钮是否因打字被收起）。主线程读取。
    private(set) var current: TextFocus?
    private(set) var isRunning = false

    private var lastEmitted: TextFocus?
    private var suppressed: AXUIElement?      // 因打字而收起按钮的控件
    private var frontPid: pid_t?
    private var frontBundleID: String?
    private var generation = 0
    private var probeInFlight = false
    private var probeAgain = false
    private var pollTimer: Timer?
    private var tick = 0
    private var wsObservers: [NSObjectProtocol] = []
    private var ncObservers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var monitorsInstalledTrusted = false
    private var observer: ObserverBox?
    private var observedWindow: AXUIElement?
    private var attaching = false
    private var lastAttachAttempt: TimeInterval = 0
    private var wokenPids = Set<pid_t>()      // 仅在 queue 上访问
    private var queue: DispatchQueue { TextInputProbe.queue }

    private final class ObserverBox {
        let obs: AXObserver
        let appEl: AXUIElement
        let pid: pid_t
        let source: CFRunLoopSource
        init(obs: AXObserver, appEl: AXUIElement, pid: pid_t, source: CFRunLoopSource) {
            self.obs = obs; self.appEl = appEl; self.pid = pid; self.source = source
        }
    }

    private static let appNotifications: [String] = [
        kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowMiniaturizedNotification,
        kAXApplicationHiddenNotification,
    ]
    private static let windowNotifications: [String] = [
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification, kAXResizedNotification,
        kAXUIElementDestroyedNotification,
    ]
    /// 只是位置变化的通知（拖动窗口时 60Hz 连发）：节流处理
    private static let geometryNotifications: Set<String> = [
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification, kAXResizedNotification,
    ]
    /// 两次探测的最小间隔（拖动 / 滚动 / 移动通知）
    private static let minProbeInterval: TimeInterval = 0.05
    private var lastProbeStart: TimeInterval = 0
    private var delayedProbeScheduled = false

    /// AXObserver 回调：在主 runloop 上执行，只做最少的事——请求一次后台探测
    private static let axCallback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue().axNotified(notification as String)
    }

    private init() {}

    // MARK: 启停（主线程）

    func start() {
        guard !isRunning else { return }
        isRunning = true
        generation += 1
        _ = AX.systemWide   // 触发全局 AX 超时设置
        let ws = NSWorkspace.shared.notificationCenter
        wsObservers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            self?.frontAppChanged(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        })
        wsObservers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.spaceChanged()
        })
        wsObservers.append(ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.processIdentifier == self.observer?.pid { self.detachObserver() }
            if app.processIdentifier == self.current?.pid { self.setCurrent(nil) }
        })
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            wsObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.requestProbe() })
        }
        ncObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.lastEmitted = nil          // 屏幕变化：强制重新摆放
            self.emitIfNeeded()
            self.requestProbe()
        })
        installMonitors()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollTick() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        frontAppChanged(NSWorkspace.shared.frontmostApplication)
        Log.info("[语音输入] 焦点跟踪已启动")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        generation += 1
        pollTimer?.invalidate(); pollTimer = nil
        wsObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        ncObservers.forEach { NotificationCenter.default.removeObserver($0) }
        wsObservers.removeAll(); ncObservers.removeAll()
        removeMonitors()
        detachObserver()
        suppressed = nil
        setCurrent(nil)
        Log.info("[语音输入] 焦点跟踪已停止")
    }

    /// 立即重新探测一次（例如调用方知道刚发生了一次点击）
    func refresh() { requestProbe() }

    /// 外部全局监听接入：用户按下了键盘（等同内部 keyDown 监听）
    func noteUserTyping() { userTyped() }

    /// 取消「打字收起」，按钮重新出现（例如长按输入框开始听写时）
    func clearTypingSuppression() {
        guard suppressed != nil else { return }
        suppressed = nil
        emitIfNeeded()
    }

    // MARK: 事件

    private func frontAppChanged(_ app: NSRunningApplication?) {
        guard isRunning else { return }
        generation += 1
        detachObserver()
        suppressed = nil
        frontPid = app?.processIdentifier
        frontBundleID = app?.bundleIdentifier
        setCurrent(nil)   // 切换应用时先收起，探测到新焦点再出现
        if let pid = frontPid, pid != vtOwnPid, app?.bundleIdentifier != Bundle.main.bundleIdentifier {
            attachObserver(pid: pid)
            requestProbe()
        }
    }

    private func spaceChanged() {
        guard isRunning else { return }
        generation += 1
        setCurrent(nil)
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.generation == g else { return }
            self.frontAppChanged(NSWorkspace.shared.frontmostApplication)
        }
    }

    private func axNotified(_ name: String) {
        guard isRunning else { return }
        if name == kAXApplicationHiddenNotification { setCurrent(nil); return }
        if Self.geometryNotifications.contains(name) {
            if current != nil { requestProbe(throttled: true) }   // 没有焦点控件时位置变化无关紧要
            return
        }
        requestProbe()
    }

    private func pollTick() {
        guard isRunning else { return }
        tick += 1
        if !monitorsInstalledTrusted && AX.isTrusted { removeMonitors(); installMonitors() }
        // 前台应用通知偶尔丢失：以实际前台应用为准
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != frontPid { frontAppChanged(front); return }
        if observer == nil, !attaching, let pid = frontPid, pid != vtOwnPid, AX.isTrusted,
           ProcessInfo.processInfo.systemUptime - lastAttachAttempt > 2 {
            attachObserver(pid: pid)
        }
        // 有焦点控件时每 0.5s 跟踪位置；没有时每 1s 兜底检查一次焦点
        if current != nil || tick % 2 == 0 { requestProbe() }
    }

    private func installMonitors() {
        monitorsInstalledTrusted = AX.isTrusted
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // 只判断是否为本应用合成的按键，不读取按键内容
            if let cg = e.cgEvent, EventSynth.isSynthetic(cg) { return }
            self?.userTyped()
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .scrollWheel]) { [weak self] e in
            self?.pointerEvent(e)
        }
    }

    private func removeMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil; mouseMonitor = nil
    }

    private func userTyped() {
        guard isRunning, let c = current else { return }
        onTyping?()
        guard hidesWhileTyping else { return }
        if let s = suppressed, CFEqual(s, c.element) { return }
        suppressed = c.element
        emitIfNeeded()
    }

    private func pointerEvent(_ e: NSEvent) {
        guard isRunning else { return }
        if e.type == .leftMouseDown, let c = current, suppressed != nil, let p = e.cgEvent?.location,
           c.frame.insetBy(dx: -4, dy: -4).contains(p) {
            suppressed = nil   // 用鼠标（或触控层转发的点击）再次点进该输入框：按钮重新出现
            emitIfNeeded()
        }
        if e.type == .leftMouseDown {
            requestProbe()                      // 点击可能换了焦点
        } else if current != nil {
            requestProbe(throttled: true)       // 拖动 / 滚动会移动控件
        }
    }

    // MARK: AXObserver

    private func attachObserver(pid: pid_t) {
        guard AX.isTrusted else { return }
        attaching = true
        lastAttachAttempt = ProcessInfo.processInfo.systemUptime
        let gen = generation
        let wake = enablesWebAccessibility && !(frontBundleID ?? "com.apple.").hasPrefix("com.apple.")
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        queue.async { [weak self] in
            guard let self else { return }
            let appEl = AX.app(pid)
            if wake, !self.wokenPids.contains(pid) {
                self.wokenPids.insert(pid)
                // Chromium / Electron：让网页内容暴露无障碍树（对其他应用是无害的空操作）
                _ = appEl.set("AXManualAccessibility", vtTrue)
            }
            var obs: AXObserver?
            guard AXObserverCreate(pid, FocusTracker.axCallback, &obs) == .success, let obs else {
                DispatchQueue.main.async { self.attaching = false }
                return
            }
            var added = 0
            for n in Self.appNotifications where AXObserverAddNotification(obs, appEl, n as CFString, refcon) == .success { added += 1 }
            let src = AXObserverGetRunLoopSource(obs)
            DispatchQueue.main.async {
                self.attaching = false
                guard gen == self.generation, self.isRunning, self.frontPid == pid, added > 0 else {
                    self.queue.async { for n in Self.appNotifications { AXObserverRemoveNotification(obs, appEl, n as CFString) } }
                    return
                }
                CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
                self.observer = ObserverBox(obs: obs, appEl: appEl, pid: pid, source: src)
                self.observedWindow = nil
                if let w = self.current?.window { self.observeWindow(w) }
            }
        }
    }

    private func detachObserver() {
        guard let o = observer else { return }
        observer = nil
        let win = observedWindow
        observedWindow = nil
        CFRunLoopRemoveSource(CFRunLoopGetMain(), o.source, .commonModes)
        queue.async {
            if let win { for n in Self.windowNotifications { AXObserverRemoveNotification(o.obs, win, n as CFString) } }
            for n in Self.appNotifications { AXObserverRemoveNotification(o.obs, o.appEl, n as CFString) }
        }
    }

    /// 焦点控件所在窗口的移动 / 缩放通知（部分应用只在窗口元素上发这些通知）
    private func observeWindow(_ w: AXUIElement?) {
        guard let o = observer else { return }
        if let w, let ow = observedWindow, CFEqual(w, ow) { return }
        if w == nil && observedWindow == nil { return }
        let old = observedWindow
        observedWindow = w
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        queue.async {
            if let old { for n in Self.windowNotifications { AXObserverRemoveNotification(o.obs, old, n as CFString) } }
            if let w { for n in Self.windowNotifications { _ = AXObserverAddNotification(o.obs, w, n as CFString, refcon) } }
        }
    }

    // MARK: 探测

    /// 请求一次后台探测。进行中时只记一笔「再来一次」（合并）；throttled 时与上次探测至少间隔 minProbeInterval。
    private func requestProbe(throttled: Bool = false) {
        guard isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if throttled {
            let wait = lastProbeStart + Self.minProbeInterval - now
            if wait > 0 {
                guard !delayedProbeScheduled else { return }
                delayedProbeScheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    self?.delayedProbeScheduled = false
                    self?.requestProbe()
                }
                return
            }
        }
        if probeInFlight { probeAgain = true; return }
        guard let pid = frontPid, pid != vtOwnPid else { setCurrent(nil); return }
        probeInFlight = true
        lastProbeStart = now
        let gen = generation
        let prev = current
        queue.async { [weak self] in
            let out: ProbeOutcome = AXIsProcessTrusted() ? TextInputProbe.probeFocused(pid: pid, previous: prev) : .none
            DispatchQueue.main.async {
                guard let self else { return }
                self.probeInFlight = false
                if gen == self.generation, self.isRunning { self.apply(out) }
                if self.probeAgain { self.probeAgain = false; self.requestProbe(throttled: true) }
            }
        }
    }

    private func apply(_ out: ProbeOutcome) {
        switch out {
        case .unknown:
            return
        case .none:
            setCurrent(nil)
        case .focus(let f):
            // 完全不在任何屏幕上（例如窗口被拖到屏幕外）
            if !NSScreen.screens.contains(where: { ScreenGeometry.toCG($0.frame).intersects(f.frame) }) { setCurrent(nil); return }
            setCurrent(f)
        }
    }

    private func setCurrent(_ f: TextFocus?) {
        let changedElement = !(f?.isSameElement(as: current) ?? (current == nil))
        if changedElement {
            if let s = suppressed, !(f.map { CFEqual($0.element, s) } ?? false) { suppressed = nil }
            if let f { Log.info("[语音输入] 焦点 → \(f.summary)") } else if current != nil { Log.info("[语音输入] 焦点离开文本控件") }
        }
        current = f
        if changedElement { observeWindow(f?.window) }
        emitIfNeeded()
    }

    private func emitIfNeeded() {
        var desired = current
        if let c = desired, let s = suppressed, CFEqual(c.element, s) { desired = nil }
        guard Self.shouldEmit(old: lastEmitted, new: desired) else { return }
        lastEmitted = desired
        onChange?(desired)
    }

    /// 是否需要回调：有无变化、换了控件，或位置 / 大小变化超过 0.5pt
    static func shouldEmit(old: TextFocus?, new: TextFocus?) -> Bool {
        switch (old, new) {
        case (nil, nil): return false
        case (nil, _), (_, nil): return true
        case (let o?, let n?):
            if !o.isSameElement(as: n) { return true }
            let a = o.frame, b = n.frame
            return abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5 || abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5
        }
    }
}

// MARK: - 麦克风按钮

final class MicBubble {
    static let shared = MicBubble()

    /// 主线程：用户点了按钮（触摸轻点或鼠标点击；已去抖）
    var onTap: (() -> Void)?

    /// 按钮直径
    static let diameter: CGFloat = 26
    /// 面板边长（= 命中区域；比按钮略大，便于手指点中，也给脉动环留空间）
    static let panelSide: CGFloat = 38
    /// 距控件右内缘
    static let innerInset: CGFloat = 4
    /// 多行文本区域：右下角内缩
    static let tallInset: CGFloat = 8
    /// 放到控件外侧时的间距
    static let outerGap: CGFloat = 6
    /// 超过这个高度视为多行文本区域：按钮放在右下角（像聊天输入框），而不是垂直居中
    static let tallThreshold: CGFloat = 60

    private(set) var isVisible = false
    /// 按钮此刻在屏幕上的位置（CG 坐标），不可见时 nil
    var frameCG: CGRect? { isVisible ? ScreenGeometry.toCG(panel.frame) : nil }
    private(set) var isListening = false
    /// 按钮当前对应的控件
    private(set) var focus: TextFocus?

    private lazy var panel = MicBubblePanel()
    private lazy var view: MicBubbleView = {
        let v = MicBubbleView(frame: NSRect(x: 0, y: 0, width: Self.panelSide, height: Self.panelSide))
        v.bubble = self
        return v
    }()
    private var token = 0
    private var lastTap: TimeInterval = 0
    private var installed = false

    private init() {}

    private func install() {
        guard !installed else { return }
        installed = true
        panel.contentView = view
    }

    /// 可选：启动时调用，提前创建面板，消除第一次出现的创建开销
    func prewarm() {
        install()
        guard !isVisible else { return }
        panel.alphaValue = 0
        panel.setFrame(NSRect(x: -10000, y: -10000, width: Self.panelSide, height: Self.panelSide), display: false)
        panel.orderFrontRegardless()
        view.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// 显示在输入框右侧内缘（多次调用 = 跟随控件移动）
    func show(for focus: TextFocus) {
        install()
        let screen = ScreenGeometry.screen(for: focus.frame)
        let visible = screen.map { ScreenGeometry.visibleFrameCG($0) } ?? .null
        let b = Self.bubbleFrame(for: focus.frame, screen: visible)
        let m = (Self.panelSide - Self.diameter) / 2
        let target = ScreenGeometry.toNS(b.insetBy(dx: -m, dy: -m))
        // 普通窗口里的输入框：按钮放在第 1 层（全屏触控层之下，三指有一根落在按钮上也能凑齐）；
        // 浮动面板等更高层窗口里的输入框：仍放在它上面一层，免得被挡住
        let lv = focus.windowLevel <= 0 ? 1 : min(focus.windowLevel + 1, NSWindow.Level.screenSaver.rawValue - 1)
        if panel.level.rawValue != lv { panel.level = NSWindow.Level(rawValue: lv) }

        let wasVisible = isVisible
        let sameField = self.focus?.isSameElement(as: focus) ?? false
        self.focus = focus
        token += 1   // 作废进行中的收起
        if panel.frame != target { panel.setFrame(target, display: false) }
        view.setBackingScale(screen?.backingScaleFactor ?? 2)
        isVisible = true
        if !wasVisible || !panel.isVisible {
            view.animateIn()
            panel.orderFrontRegardless()
        } else if !sameField {
            view.pop()
            panel.orderFrontRegardless()
        }
        SpaceGuard.ensureVisible(panel, "麦克风按钮")
        view.updateAccessibility(listening: isListening)
    }

    /// 聆听态：强调色底 + 声波图标 + 脉动环
    func setListening(_ on: Bool) {
        install()
        guard on != isListening else { return }
        isListening = on
        view.setListening(on)
        view.updateAccessibility(listening: on)
    }

    /// 输入电平 0...1（SpeechEngine.onLevel）：外圈光晕随音量起伏
    func update(level: Float) {
        guard isListening, isVisible else { return }
        view.setLevel(level)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        token += 1
        let t = token
        view.animateOut { [weak self] in
            guard let self, self.token == t else { return }
            self.panel.orderOut(nil)
        }
    }

    /// 触摸 / 鼠标点击（去抖：随航可能对同一次轻点同时给出触摸和模拟鼠标）
    fileprivate func handleTap(source: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard isVisible, now - lastTap > 0.45 else { return }
        lastTap = now
        Log.info("[语音输入] 麦克风按钮被点击（\(source)）")
        view.pop()
        onTap?()
    }

    /// 按钮位置（CG 坐标，大小 = diameter）。纯函数：
    /// - 普通单行输入框：右侧内缘、垂直居中；
    /// - 多行文本区域（高 > tallThreshold）：右下角内缩；
    /// - 控件太矮（< 18pt）或太窄（< 120pt）：放到控件右外侧；右外侧超出屏幕时放回控件内缘，控件小到放不下则放左外侧；
    /// - 最后限制在屏幕可用区域内并取整。visible 为 .null 时不限制。
    static func bubbleFrame(for fieldFrame: CGRect, screen visible: CGRect) -> CGRect {
        let d = diameter
        let f = fieldFrame.standardized
        let hasScreen = !visible.isNull && visible.width > d + 4 && visible.height > d + 4
        var x: CGFloat
        var y: CGFloat = f.midY - d / 2
        if f.height < 18 || f.width < 120 {
            x = f.maxX + outerGap
            if hasScreen && x + d > visible.maxX - 2 {
                x = f.maxX - innerInset - d
                if f.width < d + innerInset * 2 + 8 && f.minX - outerGap - d >= visible.minX + 2 {
                    x = f.minX - outerGap - d
                }
            }
        } else if f.height > tallThreshold {
            x = f.maxX - tallInset - d
            y = f.maxY - tallInset - d
        } else {
            x = f.maxX - innerInset - d
        }
        if hasScreen {
            x = min(max(x, visible.minX + 2), visible.maxX - 2 - d)
            y = min(max(y, visible.minY + 2), visible.maxY - 2 - d)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: d, height: d)
    }
}

/// 按钮面板：无边框、不激活（点它不会抢走目标应用的焦点和光标）、永不成为 key/main
fileprivate final class MicBubblePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: -10000, y: -10000, width: MicBubble.panelSide, height: MicBubble.panelSide),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        // alpha 必须 ≥ 0.01 才能接住随航触摸（实测 0 不行）；0.012 肉眼不可见
        backgroundColor = NSColor(white: 0.5, alpha: 0.012)
        hasShadow = false
        // 全屏触控层(2)之下：理由同回答卡片（三指有一根落在按钮上会凑不齐）；按钮上的轻点由全屏层转成鼠标点击
        level = NSWindow.Level(rawValue: 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        ignoresMouseEvents = false
        becomesKeyOnlyIfNeeded = true
        worksWhenModal = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 按钮视图：Core Animation 绘制；鼠标点击 + 触摸轻点识别
fileprivate final class MicBubbleView: NSView {
    weak var bubble: MicBubble?

    private let container = CALayer()   // 入场 / 退场 / 弹跳
    private let halo = CAShapeLayer()   // 电平光晕
    private let ring = CAShapeLayer()   // 聆听脉动环
    private let button = CALayer()      // 悬停 / 按下缩放
    private let disc = CAShapeLayer()
    private let icon = CALayer()

    private var listening = false
    private var hovering = false
    private var pressed = false
    private var mouseTracking = false
    private var scale: CGFloat = 2
    private var level: CGFloat = 0

    // 触摸状态：触摸进行中及结束后 0.6s 内的鼠标事件视为随航模拟，不当成真点击
    private(set) var touchActive = false
    private var lastTouchEnd: TimeInterval = 0
    var touchSuppressesMouse: Bool { touchActive || ProcessInfo.processInfo.systemUptime - lastTouchEnd < 0.6 }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        let d = MicBubble.diameter
        for l in [halo, ring] as [CAShapeLayer] {
            l.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            l.path = CGPath(ellipseIn: l.bounds, transform: nil)
            l.opacity = 0
        }
        halo.strokeColor = nil
        ring.fillColor = nil
        ring.lineWidth = 1.5
        button.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        disc.frame = button.bounds
        disc.path = CGPath(ellipseIn: disc.bounds.insetBy(dx: 0.25, dy: 0.25), transform: nil)
        disc.shadowPath = disc.path
        disc.lineWidth = 0.5
        disc.shadowOffset = CGSize(width: 0, height: -1)
        disc.shadowRadius = 3
        disc.shadowColor = NSColor.black.cgColor
        icon.contentsGravity = .center
        button.addSublayer(disc)
        button.addSublayer(icon)
        container.addSublayer(halo)
        container.addSublayer(ring)
        container.addSublayer(button)
        layer?.addSublayer(container)
        layoutLayers()
        addGestureRecognizer(MicTapRecognizer(owner: self))
        // 三指滑动有手指落在麦克风按钮上时，并入全屏层那组触摸一起识别（见 TouchHub）
        addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateAccessibility(listening: false)
        applyStyle(animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc private func systemColorsChanged() { applyStyle(animated: false) }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutLayers()
    }

    /// 所有图层以视图中心为锚（缩放动画围绕中心）；首次显示前 layout() 未必已执行，所以 init / 尺寸变化时也调用
    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.bounds = CGRect(origin: .zero, size: bounds.size)
        container.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let c = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        halo.position = c
        ring.position = c
        button.position = c
        icon.position = CGPoint(x: MicBubble.diameter / 2, y: MicBubble.diameter / 2)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle(animated: false)
    }

    func setBackingScale(_ s: CGFloat) {
        guard s != scale else { return }
        scale = s
        applyStyle(animated: false)
    }

    func updateAccessibility(listening: Bool) {
        setAccessibilityLabel(listening ? "结束语音输入" : "语音输入")
    }

    // MARK: 外观

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    private func accentColor() -> NSColor {
        var c = NSColor.systemBlue
        effectiveAppearance.performAsCurrentDrawingAppearance {
            c = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        return c
    }

    private func applyStyle(animated: Bool) {
        let dark = isDark
        let accent = accentColor()
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.2) } else { CATransaction.setDisableActions(true) }
        for l in [container, halo, ring, button, disc, icon] { l.contentsScale = scale }
        if listening {
            disc.fillColor = accent.cgColor
            disc.strokeColor = accent.blended(withFraction: 0.25, of: .black)?.cgColor ?? accent.cgColor
            disc.shadowOpacity = dark ? 0.55 : 0.3
        } else {
            disc.fillColor = dark ? NSColor(white: 0.22, alpha: 1).cgColor : NSColor(white: 1, alpha: 1).cgColor
            disc.strokeColor = hovering ? accent.withAlphaComponent(0.7).cgColor
                : (dark ? NSColor(white: 1, alpha: 0.16).cgColor : NSColor(white: 0, alpha: 0.14).cgColor)
            disc.shadowOpacity = dark ? 0.5 : 0.22
        }
        halo.fillColor = accent.withAlphaComponent(dark ? 0.32 : 0.24).cgColor
        ring.strokeColor = accent.withAlphaComponent(0.9).cgColor
        let (name, tint): (String, NSColor) = listening ? ("waveform", .white) : ("mic.fill", accent)
        if let img = Self.symbol(name, color: tint, pointSize: listening ? 12 : 12.5, scale: scale) {
            icon.contents = img.image
            icon.bounds = CGRect(origin: .zero, size: img.size)
        }
        CATransaction.commit()
    }

    private static var symbolCache: [String: (image: CGImage, size: CGSize)] = [:]

    /// SF Symbol 栅格化为 CGImage（颜色已解析，避免图层显示时外观不确定）；按名称 / 颜色 / 缩放缓存
    private static func symbol(_ name: String, color: NSColor, pointSize: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(name)|\(pointSize)|\(scale)|\(Int(rgb.redComponent * 255)),\(Int(rgb.greenComponent * 255)),\(Int(rgb.blueComponent * 255)),\(Int(rgb.alphaComponent * 255))"
        if let hit = symbolCache[key] { return hit }
        guard let made = renderSymbol(name, color: rgb, pointSize: pointSize, scale: scale) else { return nil }
        if symbolCache.count > 32 { symbolCache.removeAll() }
        symbolCache[key] = made
        return made
    }

    private static func renderSymbol(_ name: String, color: NSColor, pointSize: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return nil }
        let size = img.size
        let w = max(1, Int(ceil(size.width * scale))), h = max(1, Int(ceil(size.height * scale)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        return (cg, size)
    }

    // MARK: 动画

    func animateIn() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.removeAnimation(forKey: "out")
        container.opacity = 1
        container.transform = CATransform3DIdentity
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        container.add(fade, forKey: "in-fade")
        if !reduceMotion {
            let s = CASpringAnimation(keyPath: "transform.scale")
            s.fromValue = 0.55
            s.toValue = 1
            s.mass = 1
            s.stiffness = 340
            s.damping = 20
            s.duration = s.settlingDuration
            container.add(s, forKey: "in-scale")
        }
    }

    func animateOut(completion: @escaping () -> Void) {
        let fromOpacity = container.presentation()?.opacity ?? container.opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        CATransaction.setDisableActions(true)
        container.removeAnimation(forKey: "in-fade")
        container.removeAnimation(forKey: "in-scale")
        container.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = 0
        let group = CAAnimationGroup()
        if reduceMotion {
            group.animations = [fade]
        } else {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 1
            s.toValue = 0.7
            group.animations = [fade, s]
        }
        group.duration = 0.14
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        container.add(group, forKey: "out")
        CATransaction.commit()
    }

    /// 轻微弹跳：换到另一个输入框 / 被点击
    func pop() {
        guard !reduceMotion else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 0.84, 1.07, 1]
        a.keyTimes = [0, 0.3, 0.7, 1]
        a.duration = 0.28
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        button.add(a, forKey: "pop")
    }

    func setListening(_ on: Bool) {
        guard on != listening else { return }
        listening = on
        applyStyle(animated: true)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        halo.opacity = on ? 1 : 0
        halo.transform = CATransform3DIdentity
        CATransaction.commit()
        level = 0
        if on && !reduceMotion {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 1
            s.toValue = 1.42
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0.85
            o.toValue = 0
            let g = CAAnimationGroup()
            g.animations = [s, o]
            g.duration = 1.2
            g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(g, forKey: "pulse")
        } else {
            ring.removeAnimation(forKey: "pulse")
        }
    }

    func setLevel(_ raw: Float) {
        // 去掉底噪、放大说话区间（与 HUD 的电平映射一致）
        let target = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
        level += (target - level) * 0.5
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.1)
        let s = 1 + 0.4 * level
        halo.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    private func updateButtonScale() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(pressed ? 0.06 : 0.14)
        let s: CGFloat = pressed ? 0.9 : (hovering && !listening ? 1.07 : 1)
        button.transform = CATransform3DMakeScale(s, s, 1)
        CATransaction.commit()
    }

    func setPressed(_ on: Bool) {
        guard on != pressed else { return }
        pressed = on
        updateButtonScale()
    }

    // MARK: 触摸（由 MicTapRecognizer 驱动）

    func touchBegan() {
        touchActive = true
        setPressed(true)
    }

    func touchEnded() {
        touchActive = false
        lastTouchEnd = ProcessInfo.processInfo.systemUptime
        setPressed(false)
    }

    func touchTapped() { bubble?.handleTap(source: "触摸") }

    // MARK: 鼠标

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard !touchSuppressesMouse else { return }   // 随航触摸期间 AppKit 模拟出的鼠标事件
        mouseTracking = true
        setPressed(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard mouseTracking else { return }
        setPressed(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseTracking else { return }
        mouseTracking = false
        setPressed(false)
        guard !touchSuppressesMouse, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        bubble?.handleTap(source: "鼠标")
    }

    // 随航长按约 0.7s 时系统会模拟一次右键：一律忽略（也不弹菜单）
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        guard !touchActive else { return }
        hovering = true
        applyStyle(animated: true)
        updateButtonScale()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        applyStyle(animated: true)
        updateButtonScale()
    }
}

/// 单指轻点识别：只接随航直接触摸；按下 < 0.4s 且位移 < 10pt 视为点击
fileprivate final class MicTapRecognizer: NSGestureRecognizer {
    private weak var owner: MicBubbleView?
    private var start: CGPoint?
    private var startTime: TimeInterval = 0
    private var moved = false
    private var maxFingers = 0
    private static let maxDuration: TimeInterval = 0.4
    private static let maxMove: CGFloat = 10

    init(owner: MicBubbleView) {
        self.owner = owner
        super.init(target: nil, action: nil)
        allowedTouchTypes = [.direct]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func touchesBegan(with event: NSEvent) {
        guard let v = view else { return }
        maxFingers = max(maxFingers, event.touches(matching: .touching, in: v).count)
        if start == nil, let t = event.touches(matching: .began, in: v).first {
            start = t.location(in: nil)
            startTime = ProcessInfo.processInfo.systemUptime
            moved = false
            owner?.touchBegan()
        }
        if maxFingers > 1 { moved = true; owner?.setPressed(false) }
    }

    override func touchesMoved(with event: NSEvent) {
        guard let v = view, let s = start else { return }
        for t in event.touches(matching: .moved, in: v) {
            let p = t.location(in: nil)
            if hypot(p.x - s.x, p.y - s.y) > Self.maxMove { moved = true; owner?.setPressed(false) }
        }
    }

    override func touchesEnded(with event: NSEvent) {
        guard let v = view else { return }
        guard event.touches(matching: .touching, in: v).isEmpty else { return }   // 还有手指没抬起
        if let s = start, let t = event.touches(matching: .ended, in: v).first {
            let p = t.location(in: nil)
            if hypot(p.x - s.x, p.y - s.y) > Self.maxMove { moved = true }
        }
        let quick = ProcessInfo.processInfo.systemUptime - startTime < Self.maxDuration
        let isTap = start != nil && !moved && maxFingers == 1 && quick
        owner?.touchEnded()
        if isTap {
            state = .ended
            owner?.touchTapped()
        } else {
            state = .failed
        }
        clear()
    }

    override func touchesCancelled(with event: NSEvent) {
        if start != nil { owner?.touchEnded() }
        state = .failed
        clear()
    }

    // 鼠标事件不参与识别（交给视图的 mouseDown/mouseUp）
    override func mouseDown(with event: NSEvent) { if start == nil { state = .failed } }
    override func rightMouseDown(with event: NSEvent) { if start == nil { state = .failed } }

    override func reset() {
        // 被外部复位（手指并入了多指手势，见 TouchHub）：按钮的按下效果也要收回
        if start != nil { owner?.touchEnded() }
        super.reset()
        clear()
    }

    private func clear() {
        start = nil
        moved = false
        maxFingers = 0
    }
}

// MARK: - 剪贴板快照 / 恢复

/// 剪贴板完整快照：所有条目的所有类型（原样数据）
struct PasteboardSnapshot: Equatable {
    struct Entry: Equatable {
        let type: NSPasteboard.PasteboardType
        let data: Data
    }

    let items: [[Entry]]
    let changeCount: Int

    static func == (a: PasteboardSnapshot, b: PasteboardSnapshot) -> Bool { a.items == b.items }

    var isEmpty: Bool { items.allSatisfy { $0.isEmpty } }
    var byteCount: Int { items.reduce(0) { $0 + $1.reduce(0) { $0 + $1.data.count } } }

    static func capture(_ pb: NSPasteboard) -> PasteboardSnapshot {
        let count = pb.changeCount
        var items: [[Entry]] = []
        for item in pb.pasteboardItems ?? [] {
            var entries: [Entry] = []
            for t in item.types {
                if let d = item.data(forType: t) { entries.append(Entry(type: t, data: d)) }
            }
            if !entries.isEmpty { items.append(entries) }
        }
        return PasteboardSnapshot(items: items, changeCount: count)
    }

    /// 原样写回（快照为空则清空剪贴板）
    func restore(to pb: NSPasteboard) {
        pb.clearContents()
        let objects: [NSPasteboardItem] = items.compactMap { entries in
            guard !entries.isEmpty else { return nil }
            let it = NSPasteboardItem()
            for e in entries { it.setData(e.data, forType: e.type) }
            return it
        }
        if !objects.isEmpty { pb.writeObjects(objects) }
    }
}

/// 粘贴兜底时临时占用剪贴板、稍后恢复原内容。线程安全。
/// - 恢复前剪贴板若被别人改过（用户在这期间又复制了东西），不覆盖；
/// - 恢复前又发起了新的临时写入：沿用最初保存的原内容，由最后一次写入负责恢复。
final class ClipboardKeeper {
    static let general = ClipboardKeeper(pasteboard: .general)
    /// nspasteboard.org 约定：剪贴板管理器不记录这类临时内容
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")

    let pasteboard: NSPasteboard
    private let lock = NSLock()
    private var saved: PasteboardSnapshot?
    private var ourChangeCount: Int?
    private var token = 0

    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    var hasPendingRestore: Bool {
        lock.lock(); defer { lock.unlock() }
        return saved != nil
    }

    /// 保存原内容（必要时）并写入临时文字，返回本次写入的令牌
    @discardableResult
    func writeTemporary(_ text: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        if saved == nil || ourChangeCount != pasteboard.changeCount {
            saved = PasteboardSnapshot.capture(pasteboard)
        }
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: Self.transientType)
        item.setData(Data(), forType: Self.autoGeneratedType)
        pasteboard.writeObjects([item])
        ourChangeCount = pasteboard.changeCount
        token += 1
        return token
    }

    /// 恢复原内容。令牌不是最新（之后又有写入）或剪贴板已被别人改过时不恢复，返回是否真的写回了。
    @discardableResult
    func restore(token t: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard t == token, let s = saved else { return false }
        defer { saved = nil; ourChangeCount = nil }
        guard pasteboard.changeCount == ourChangeCount else { return false }
        s.restore(to: pasteboard)
        return true
    }

    /// 立即恢复挂起的原内容（例如退出前）
    @discardableResult
    func restoreNow() -> Bool {
        lock.lock()
        let t = token
        lock.unlock()
        return restore(token: t)
    }
}

// MARK: - 键盘状态（输入法 / ⌘V 键码）

struct KeyboardState: Equatable {
    /// 当前是输入法（拼音等）而不是纯键盘布局：此时合成的 Unicode 按键可能被输入法截走，改走粘贴
    var inputMethodActive: Bool
    /// 当前布局下按住 ⌘ 时产生「v」的键码（Dvorak 等布局不是 9）
    var pasteKeyCode: CGKeyCode
}

fileprivate enum KeyboardProbe {
    /// TIS 接口要求主线程：后台调用时转主线程查询，最多等 0.5s（超时按「输入法开启 + ANSI V」保守处理）
    static func current() -> KeyboardState {
        if Thread.isMainThread { return query() }
        final class Box { var value: KeyboardState? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            box.value = query()
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 0.5) == .success, let v = box.value else {
            return KeyboardState(inputMethodActive: true, pasteKeyCode: 9)
        }
        return v
    }

    private static func query() -> KeyboardState {
        var ime = false
        if let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceType) {
            let type = Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
            ime = type != (kTISTypeKeyboardLayout as String)
        }
        var code: CGKeyCode = 9
        if let lay = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let p = TISGetInputSourceProperty(lay, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue()
            if let c = keyCode(producing: "v", withCommand: true, layout: data) { code = c }
        }
        return KeyboardState(inputMethodActive: ime, pasteKeyCode: code)
    }

    private static func keyCode(producing ch: String, withCommand: Bool, layout data: CFData) -> CGKeyCode? {
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout -> CGKeyCode? in
            let kbType = UInt32(LMGetKbdType())
            let mods: UInt32 = withCommand ? UInt32((cmdKey >> 8) & 0xFF) : 0
            func translate(_ code: UInt16) -> String? {
                var dead: UInt32 = 0
                var len = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let st = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), mods, kbType,
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &len, &chars)
                guard st == noErr, len > 0 else { return nil }
                return String(utf16CodeUnits: chars, count: len).lowercased()
            }
            if translate(9) == ch { return 9 }
            for c in 0..<128 where c != 9 {
                if translate(UInt16(c)) == ch { return CGKeyCode(c) }
            }
            return nil
        }
    }
}

// MARK: - 文字插入

enum TextInserter {
    /// 这些应用对合成 Unicode 按键支持不好（远程桌面、虚拟机）：直接走粘贴
    static var forcePasteBundleIDs: Set<String> = [
        "com.microsoft.rdc.macos", "com.vmware.fusion", "com.parallels.desktop.console", "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBoxVM", "com.citrix.receiver.icaviewer.mac", "com.teamviewer.TeamViewer",
        "com.realvnc.vncviewer", "com.apple.ScreenSharing",
    ]
    /// 粘贴后多久恢复剪贴板
    static var clipboardRestoreDelay: TimeInterval = 0.6
    /// 一次键入事件最多携带的 UTF-16 单元数（系统上限 20）
    static let maxUnitsPerEvent = 16

    private static let insertLock = NSLock()
    private static let queue = DispatchQueue(label: "tapkite.voicetyping.insert", qos: .userInitiated)
    private static let restoreQueue = DispatchQueue(label: "tapkite.voicetyping.clipboard", qos: .utility)

    // MARK: 纯逻辑

    /// 去掉首尾空白
    static func prepare(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 键入用文本：换行 / 制表 → 空格（避免触发「发送」或切换焦点），去掉其他控制字符（如退格、Esc）
    static func typingSafe(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for s in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch s.value {
            case 0x0A, 0x0D, 0x09, 0x0B, 0x0C, 0x85, 0x2028, 0x2029: out.append(" ")
            case 0x00...0x1F, 0x7F: continue
            default: out.append(s)
            }
        }
        return String(out)
    }

    /// 按字符（字素簇）切分，每段 ≤ maxUTF16 个 UTF-16 单元，不拆开代理对与组合字符；
    /// 单个字素簇本身超长（极端组合序列）时才按 Unicode 标量拆（仍不拆代理对）。
    static func chunks(_ text: String, maxUTF16: Int = maxUnitsPerEvent) -> [String] {
        let limit = max(2, maxUTF16)
        var out: [String] = []
        var cur = ""
        var curLen = 0
        for ch in text {
            let n = ch.utf16.count
            if n > limit {
                if !cur.isEmpty { out.append(cur); cur = ""; curLen = 0 }
                var part = String.UnicodeScalarView()
                var partLen = 0
                for s in ch.unicodeScalars {
                    let l = s.utf16.count
                    if partLen + l > limit { out.append(String(part)); part = String.UnicodeScalarView(); partLen = 0 }
                    part.append(s)
                    partLen += l
                }
                if !part.isEmpty { out.append(String(part)) }
                continue
            }
            if curLen + n > limit { out.append(cur); cur = ""; curLen = 0 }
            cur.append(ch)
            curLen += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// 一个按键步骤
    struct KeyStroke: Equatable {
        let keyCode: CGKeyCode
        let down: Bool
        let flags: CGEventFlags
        let delayAfter: TimeInterval
    }

    /// ⌘V 的完整修饰键生命周期：⌘↓ →（50ms）V↓ →（100ms）V↑ →（50ms）⌘↑（与 SystemActions.chordPlan 一致）
    static func pastePlan(vKeyCode: CGKeyCode) -> [KeyStroke] {
        [
            KeyStroke(keyCode: 55, down: true, flags: .maskCommand, delayAfter: 0.05),
            KeyStroke(keyCode: vKeyCode, down: true, flags: .maskCommand, delayAfter: 0.10),
            KeyStroke(keyCode: vKeyCode, down: false, flags: .maskCommand, delayAfter: 0.05),
            KeyStroke(keyCode: 55, down: false, flags: [], delayAfter: 0),
        ]
    }

    /// 插入前后的文本状态（用于验证 AX 插入确实生效）
    struct TextState {
        var value: String?
        var count: Int?
        var selection: CFRange?
    }

    enum TextChange: Equatable { case changed, unchanged, unknown }

    /// 比较插入前后：优先比较完整文本；拿不到文本时比较字符数（插入长度恰好等于选区长度时无法判断）
    static func compare(_ before: TextState, _ after: TextState, expectedDelta: Int) -> TextChange {
        if let a = before.value, let b = after.value { return a == b ? .unchanged : .changed }
        if let a = before.count, let b = after.count {
            if a != b { return .changed }
            return expectedDelta == 0 ? .unknown : .unchanged
        }
        return .unknown
    }

    // MARK: 插入（后台线程同步执行）

    /// 把文字插入到目标控件光标处，返回是否成功与使用的方式：
    /// "ax"（AX 设置选中文本并读回验证）/ "ax-unverified"（设置成功但无法读回）/ "typing"（Unicode 键入）/ "paste"（剪贴板 + ⌘V），
    /// 失败时为 "failed:原因"（empty / no-accessibility / self / app-gone / target-gone / activate / modifiers-held / paste）。
    static func insert(_ text: String, into target: TextFocus) -> (ok: Bool, method: String) {
        insertLock.lock(); defer { insertLock.unlock() }
        let r = performInsert(text, into: target)
        Log.info("[语音输入] 插入 \(prepare(text).count) 字 → \(target.summary)：\(r.ok ? "✓" : "✗") \(r.method)")
        return r
    }

    /// 在内部串行队列执行插入，完成后回主线程
    static func insertAsync(_ text: String, into target: TextFocus, completion: ((Bool, String) -> Void)? = nil) {
        queue.async {
            let r = insert(text, into: target)
            DispatchQueue.main.async { completion?(r.ok, r.method) }
        }
    }

    private static func performInsert(_ raw: String, into target: TextFocus) -> (ok: Bool, method: String) {
        let text = prepare(raw)
        guard !text.isEmpty else { return (false, "failed:empty") }
        guard AXIsProcessTrusted() else { return (false, "failed:no-accessibility") }
        guard target.pid != vtOwnPid else { return (false, "failed:self") }
        guard let app = NSRunningApplication(processIdentifier: target.pid), !app.isTerminated else { return (false, "failed:app-gone") }
        if Thread.isMainThread { Log.info("[语音输入] ⚠️ TextInserter.insert 在主线程调用：可能卡住界面") }
        VT.timed(target.element)

        // ① 原生控件：直接设置选中文本（不动键盘、不动剪贴板）。必须是当前焦点，避免改到没有编辑会话的控件。
        var axTried = false
        if !target.isWebContent, !target.isCanvas, isFocused(target) {
            axTried = true
            switch insertViaAX(text, target) {
            case .verified: return (true, "ax")
            case .unverified: return (true, "ax-unverified")
            case .failed: break
            }
        }

        // 激活目标应用并确保焦点仍在目标控件
        let front = bringToFront(target)
        // 办公软件的编辑区刚在按下的位置点过，焦点已在格子 / 文本框里；再把焦点设给整块编辑区会退出文本编辑
        switch target.isCanvas ? FocusState.unverified : ensureFocused(target) {
        case .gone: return (false, "failed:target-gone")
        case .focused:
            if !axTried, !target.isWebContent, !target.isCanvas {
                switch insertViaAX(text, target) {
                case .verified: return (true, "ax")
                case .unverified: return (true, "ax-unverified")
                case .failed: break
                }
            }
        case .unverified:
            break
        }
        guard front else { return (false, "failed:activate") }   // 不在前台时按键会落到别的应用

        // ② Unicode 键入（当前是输入法时跳过：合成按键可能被拼音等输入法截走）
        let kb = KeyboardProbe.current()
        let forcePaste = target.bundleID.map { forcePasteBundleIDs.contains($0) } ?? false
        if !forcePaste, !kb.inputMethodActive {
            let typed = typingSafe(text)
            if !typed.isEmpty {
                switch typeText(typed) {
                case .sent: return (true, "typing")
                case .modifiersHeld: return (false, "failed:modifiers-held")
                case .failed: break
                }
            }
        }

        // ③ 剪贴板 + ⌘V，稍后恢复原剪贴板
        switch paste(text, vKeyCode: kb.pasteKeyCode) {
        case .sent: return (true, "paste")
        case .modifiersHeld: return (false, "failed:modifiers-held")
        case .failed: return (false, "failed:paste")
        }
    }

    // MARK: ① AX

    private enum AXInsert { case verified, unverified, failed }

    private static func readState(_ el: AXUIElement) -> TextState {
        let count = VT.numberOfCharacters(el)
        // 超长文档不整段读回（只比较字符数）
        let value = (count ?? 0) <= 200_000 ? el.string(kAXValueAttribute) : nil
        return TextState(value: value, count: count, selection: VT.selectedRange(el))
    }

    private static func insertViaAX(_ text: String, _ t: TextFocus) -> AXInsert {
        guard VT.settable(t.element, kAXSelectedTextAttribute) == true else { return .failed }
        let before = readState(t.element)
        let expectedDelta = text.utf16.count - (before.selection?.length ?? 0)
        // 大文档插入可能较慢：临时放宽超时，避免「其实插进去了却超时」导致后面重复插入
        AXUIElementSetMessagingTimeout(t.element, 1.5)
        let err = AXUIElementSetAttributeValue(t.element, kAXSelectedTextAttribute as CFString, text as CFString)
        AXUIElementSetMessagingTimeout(t.element, VT.elementTimeout)
        guard err == .success || err == .cannotComplete else { return .failed }
        let deadline = Date().addingTimeInterval(err == .cannotComplete ? 1.0 : 0.3)
        repeat {
            switch compare(before, readState(t.element), expectedDelta: expectedDelta) {
            case .changed: return .verified
            case .unknown: if err == .success { return .unverified }
            case .unchanged: break
            }
            Thread.sleep(forTimeInterval: 0.05)
        } while Date() < deadline
        Log.info("[语音输入] AX 设置选中文本后内容未变化，改用键入/粘贴")
        return .failed
    }

    private static func isFocused(_ t: TextFocus) -> Bool {
        let (_, f) = VT.focusedElement(ofApp: t.pid)
        return f.map { CFEqual($0, t.element) } ?? false
    }

    // MARK: 激活 / 聚焦

    private static func bringToFront(_ t: TextFocus) -> Bool {
        let appEl = AX.app(t.pid)
        if appEl.bool(kAXFrontmostAttribute) == true { return true }
        _ = appEl.set(kAXFrontmostAttribute, vtTrue)
        _ = NSRunningApplication(processIdentifier: t.pid)?.activate(options: [])
        if let w = t.window {
            VT.timed(w)
            _ = w.perform(kAXRaiseAction)
            _ = w.set(kAXMainAttribute, vtTrue)
        }
        let deadline = Date().addingTimeInterval(0.8)
        while Date() < deadline {
            if appEl.bool(kAXFrontmostAttribute) == true {
                Thread.sleep(forTimeInterval: 0.12)   // 等 key window 就位
                return true
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        return false
    }

    private enum FocusState { case focused, unverified, gone }

    private static func ensureFocused(_ t: TextFocus) -> FocusState {
        if case .gone = VT.readFrame(t.element) { return .gone }
        if isFocused(t) { return .focused }
        _ = t.element.set(kAXFocusedAttribute, vtTrue)
        Thread.sleep(forTimeInterval: 0.08)
        guard isFocused(t) else { return .unverified }
        // 很多控件获得焦点时会全选：恢复之前的光标，避免键入 / 粘贴覆盖原文
        if let count = VT.numberOfCharacters(t.element), count > 0,
           let sel = VT.selectedRange(t.element), sel.location == 0, sel.length >= count {
            var r = CFRange(location: count, length: 0)
            if let old = t.selection, old.location >= 0, old.length >= 0, old.location + old.length <= count { r = old }
            VT.setSelectedRange(t.element, r)
        }
        return .focused
    }

    // MARK: ② 键入 / ③ 粘贴

    private enum SendResult { case sent, modifiersHeld, failed }

    private static let modifierMask: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]

    /// 用户按着修饰键时合成按键会变成快捷键：最多等 timeout 秒让用户松开
    private static func waitForModifiersReleased(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if CGEventSource.flagsState(.hidSystemState).intersection(modifierMask).isEmpty { return true }
            Thread.sleep(forTimeInterval: 0.02)
        } while Date() < deadline
        return false
    }

    private static func typeText(_ text: String) -> SendResult {
        guard waitForModifiersReleased(timeout: 0.8) else { return .modifiersHeld }
        guard let src = CGEventSource(stateID: .privateState) else { return .failed }
        let stripped: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift, .maskSecondaryFn]
        // 先构造全部事件再发送：中途失败不会留下半截文字（否则兜底粘贴会重复）
        var pairs: [(CGEvent, CGEvent)] = []
        for chunk in chunks(text) {
            let units = Array(chunk.utf16)
            guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else { return .failed }
            for e in [down, up] {
                e.flags = e.flags.subtracting(stripped)
                units.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
            }
            pairs.append((down, up))
        }
        for (down, up) in pairs {
            down.post(tap: .cghidEventTap)
            usleep(2_000)
            up.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        return .sent
    }

    private static func paste(_ text: String, vKeyCode: CGKeyCode) -> SendResult {
        guard waitForModifiersReleased(timeout: 0.8) else { return .modifiersHeld }
        let keeper = ClipboardKeeper.general
        let token = keeper.writeTemporary(text)
        let r = sendChord(pastePlan(vKeyCode: vKeyCode))
        guard case .sent = r else {
            keeper.restore(token: token)
            return r
        }
        restoreQueue.asyncAfter(deadline: .now() + clipboardRestoreDelay) { keeper.restore(token: token) }
        return .sent
    }

    private static func sendChord(_ plan: [KeyStroke]) -> SendResult {
        guard let src = CGEventSource(stateID: .privateState) else { return .failed }
        var events: [CGEvent] = []
        for s in plan {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: s.keyCode, keyDown: s.down) else { return .failed }
            e.flags = e.flags.union(s.flags)
            e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
            events.append(e)
        }
        for (e, s) in zip(events, plan) {
            e.post(tap: .cghidEventTap)
            if s.delayAfter > 0 { Thread.sleep(forTimeInterval: s.delayAfter) }
        }
        // 等修饰键状态清零（最多 200ms），避免用户紧接着的真实按键被当成 ⌘ 组合
        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline {
            let hid = CGEventSource.flagsState(.hidSystemState).intersection(.maskCommand)
            let session = CGEventSource.flagsState(.combinedSessionState).intersection(.maskCommand)
            if hid.isEmpty && session.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return .sent
    }
}
