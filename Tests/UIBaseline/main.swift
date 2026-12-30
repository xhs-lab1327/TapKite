// UIBaseline — 界面基准：把应用现在用的主要界面在内存里搭出来，导出成文字，和 Baseline/ 里的比，差在哪个界面哪一行就报哪一行。
// 界面被误改（少了按钮、换了字、挪了位置）时这里会没过；有意改的，更新基准：
//   scripts/test.sh UIBaseline --update      再在提交说明里单独写一行「界面调整：改了什么」（scripts/guard.py 会查）
//
// 每行一个控件：缩进是层级，后面是角色、文字、值、位置和大小（取整，左上角是 0,0）、能不能点。
//   按钮「选择项目」 670,341 76×28 可点
// 图标写名字。不写类名、不写颜色：拆文件、改名不算界面变了；颜色和图片这里看不出来。
//
// 都从应用真正的入口搭（主窗口 SettingsWindowController.makeWindow、对话 AnswerPanel.openAgentCard、字条 Composer.open），
// 不自己拼旧控件：入口换了界面，这里跟着换。窗口建了但不显示（显示窗口的那几个方法换成了空的）。
//
// 固定下来的：时间（Date() 换成 2026-12-08 10:00）、时区、语言、24 小时制、浅色、减弱动态效果、滚动条样式、屏幕大小和倍率、
// 装了哪些应用、权限状态、主目录（空的临时目录）。系统版本固定不了：基准记着在哪个系统上录的（Baseline/系统.txt），
// 换了系统，文字、角色、层级、能不能点照样要一样，只容许 sameBox、sameItem 里写明的那几种不同。
//
// 环境变量：TAPKITE_UI_UPDATE=1 更新基准；TAPKITE_UI_OUT=目录 只导出到那里、不比；TAPKITE_UI_ONLY=名字 只搭名字里带它的界面；
// TAPKITE_UI_LOOSE=1 在录基准的系统上也按换了系统那样比。
import Cocoa
import SwiftUI

setvbuf(stdout, nil, _IONBF, 0)
var passed = 0, failed = 0

// MARK: - 固定环境

// 语言和时区要在进程起来之前就定好：带着固定的参数把自己重新起一遍
let fixedArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-AppleICUForce24HourTime", "1", "-AppleFirstWeekday", "{gregorian=2;}",
                      "-AppleShowScrollBars", "WhenScrolling", "-NSTableViewDefaultSizeMode", "2", "-NSTreatUnknownArgumentsAsOpen", "NO"]
let environment = ProcessInfo.processInfo.environment
guard CommandLine.arguments.count > 1 else { print("✗ 缺参数：基准目录（用 scripts/test.sh UIBaseline 跑）"); exit(2) }
guard ["/private/tmp/", "/tmp/"].contains(where: NSHomeDirectory().hasPrefix) else { print("✗ 要在空的临时主目录里跑，免得读写真的记录（用 scripts/test.sh UIBaseline 跑）"); exit(2) }
if CommandLine.arguments.count == 2 {
    setenv("TZ", "Asia/Shanghai", 1)
    var argv = ([CommandLine.arguments[0], CommandLine.arguments[1]] + fixedArguments).map { strdup($0) } + [nil]
    execv(Bundle.main.executablePath!, &argv)
    print("✗ 没能重新启动自己"); exit(2)
}
let baselineDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
if environment["TAPKITE_UI_UPDATE"] == "1" { try? FileManager.default.createDirectory(at: baselineDir, withIntermediateDirectories: true) }

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "Asia/Shanghai")
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}
let fixedNow = date("2026-12-08 10:00")

// 源码里直接写 Date() 的有几十处。链接时让它们用这里的同名函数，时间就停在 fixedNow；系统自己的计时不受影响
@_silgen_name("$s10Foundation4DateVACycfC") func fixedDateInit() -> Date { fixedNow }
@_silgen_name("$s10Foundation4DateV3nowACvgZ") func fixedDateNow() -> Date { fixedNow }
@_silgen_name("$s10Foundation8CalendarV13isDateInTodayySbAA0D0VF") func fixedIsToday(_ d: Date) -> Bool {
    Calendar.current.isDate(d, inSameDayAs: fixedNow)
}

/// 换掉一个系统方法的实现
func replace(_ type: AnyClass, _ selector: String, isClass: Bool = false, with block: Any) {
    guard let m = isClass ? class_getClassMethod(type, Selector(selector)) : class_getInstanceMethod(type, Selector(selector)) else {
        print("✗ 这个系统上没有 \(type).\(selector)，界面基准固定不了它"); exit(2)
    }
    method_setImplementation(m, imp_implementationWithBlock(block))
}
// 不开窗口：窗口照建照排，但永远不显示、不拿键盘焦点
for s in ["orderFront:", "orderBack:", "makeKeyAndOrderFront:"] { replace(NSWindow.self, s, with: { _, _ in } as @convention(block) (NSWindow, Any?) -> Void) }
for s in ["orderFrontRegardless", "makeKeyWindow", "makeMainWindow"] { replace(NSWindow.self, s, with: { _ in } as @convention(block) (NSWindow) -> Void) }
replace(NSWindow.self, "orderWindow:relativeTo:", with: { _, _, _ in } as @convention(block) (NSWindow, Int, Int) -> Void)
replace(NSWindow.self, "addChildWindow:ordered:", with: { _, _, _ in } as @convention(block) (NSWindow, NSWindow, Int) -> Void)
// 屏幕固定成 1440×900、2 倍
replace(NSScreen.self, "frame", with: { _ in NSRect(x: 0, y: 0, width: 1440, height: 900) } as @convention(block) (NSScreen) -> NSRect)
replace(NSScreen.self, "visibleFrame", with: { _ in NSRect(x: 0, y: 0, width: 1440, height: 875) } as @convention(block) (NSScreen) -> NSRect)
replace(NSScreen.self, "safeAreaInsets", with: { _ in NSEdgeInsets() } as @convention(block) (NSScreen) -> NSEdgeInsets)     // 没有刘海
for s in ["auxiliaryTopLeftArea", "auxiliaryTopRightArea"] { replace(NSScreen.self, s, with: { _ in .zero } as @convention(block) (NSScreen) -> NSRect) }
for c in [NSScreen.self, NSWindow.self] as [AnyClass] { replace(c, "backingScaleFactor", with: { _ in 2 } as @convention(block) (AnyObject) -> CGFloat) }
// 系统的辅助功能开关、滚动条
replace(NSWorkspace.self, "accessibilityDisplayShouldReduceMotion", with: { _ in true } as @convention(block) (NSWorkspace) -> Bool)
for s in ["accessibilityDisplayShouldReduceTransparency", "accessibilityDisplayShouldIncreaseContrast", "accessibilityDisplayShouldDifferentiateWithoutColor"] {
    replace(NSWorkspace.self, s, with: { _ in false } as @convention(block) (NSWorkspace) -> Bool)
}
replace(NSScroller.self, "preferredScrollerStyle", isClass: true, with: { _ in NSScroller.Style.overlay.rawValue } as @convention(block) (AnyClass) -> Int)
// 装了哪些应用：只认系统自带的这几个（不管装在哪，图标大小都一样）
let knownApps: Set<String> = ["com.apple.systemevents", "com.apple.finder", "com.apple.Safari", "com.apple.mail", "com.apple.Notes", "com.apple.iCal", "com.apple.reminders", "com.apple.Terminal"]
replace(NSWorkspace.self, "URLForApplicationWithBundleIdentifier:", with: { _, id in
    knownApps.contains(id as String) ? NSURL(fileURLWithPath: "/System/Library/CoreServices/Finder.app") : nil
} as @convention(block) (NSWorkspace, NSString) -> NSURL?)

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
NSApp.appearance = NSAppearance(named: .aqua)
// SwiftUI 平时不建辅助功能的那棵树，有读屏软件连上来才建；这里当作连上了，从那棵树上读控件
NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
Log.toFile = false

func spin(_ seconds: Double = 0.02) { CFRunLoopRunInMode(.defaultMode, seconds, false) }
@discardableResult func wait(_ what: String, _ done: () -> Bool) -> Bool {
    let limit = CFAbsoluteTimeGetCurrent() + 8
    while !done() {
        guard CFAbsoluteTimeGetCurrent() < limit else { print("✗ 等不到：\(what)"); failed += 1; return false }
        spin()
    }
    return true
}

// MARK: - 导出成文字

struct Item: Equatable {
    var depth: Int
    var role: String
    /// 「文字」和 =值
    var text: String
    var frame: CGRect
    var click: String

    var key: String { String(repeating: "  ", count: depth) + role + text + (click.isEmpty ? "" : " " + click) }
    var line: String {
        String(repeating: "  ", count: depth) + "\(role)\(text) \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))" + (click.isEmpty ? "" : " " + click)
    }
    /// 从基准文件的一行读回来
    init?(line: String) {
        guard let m = line.wholeMatch(of: #/( *)(\S+?)((?:「.*」)?(?:＝.*?)?) (-?\d+),(-?\d+) (\d+)×(\d+)(?: (可点|不可点))?/#) else { return nil }
        depth = m.1.count / 2; role = String(m.2); text = String(m.3); click = String(m.8 ?? "")
        frame = CGRect(x: Int(m.4)!, y: Int(m.5)!, width: Int(m.6)!, height: Int(m.7)!)
    }
    init(depth: Int, role: String, text: String, frame: CGRect, click: String) {
        self.depth = depth; self.role = role; self.text = text; self.frame = frame; self.click = click
    }
}

let roleNames: [String: String] = [
    "AXButton": "按钮", "AXStaticText": "文字", "AXHeading": "标题", "AXCheckBox": "开关", "AXSlider": "滑块", "AXPopUpButton": "下拉菜单",
    "AXMenuButton": "菜单按钮", "AXTextField": "输入框", "AXTextArea": "输入框", "AXRadioButton": "单选", "AXRadioGroup": "单选组", "AXImage": "图",
    "AXGroup": "组", "AXScrollArea": "滚动区", "AXDisclosureTriangle": "展开", "AXProgressIndicator": "进度", "AXBusyIndicator": "转圈",
    "AXLink": "链接", "AXTabGroup": "分栏", "AXList": "列表", "AXTable": "表格", "AXOutline": "列表", "AXRow": "行", "AXCell": "格", "AXIncrementor": "步进"]
let clickableRoles: Set<String> = ["按钮", "开关", "滑块", "下拉菜单", "菜单按钮", "输入框", "单选", "展开", "链接", "步进"]
let skippedRoles: Set<String> = ["AXScrollBar", "AXWindow", "AXUnknown", "AXSplitter"]

func tidy(_ s: String) -> String {
    s.replacingOccurrences(of: "/private" + NSHomeDirectory(), with: "~").replacingOccurrences(of: NSHomeDirectory(), with: "~").replacingOccurrences(of: "\u{FFFC}", with: "▢").replacingOccurrences(of: "\u{00A0}", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).joined(separator: "⏎")
}
/// 没起名字的图标按钮，系统会念图标自带的说明（英文的，各版本系统写法不一样）：换成图标的名字
let symbolLabels: [String: String] = {
    var out: [String: String] = [:]
    for name in ["ellipsis", "line.3.horizontal.decrease.circle", "rectangle.bottomthird.inset.filled", "computermouse"] {
        if let d = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.accessibilityDescription, d.allSatisfy(\.isASCII) { out[tidy(d)] = "图标 " + name }
    }
    return out
}()
func plain(_ v: Any??) -> String {
    guard let v = v ?? nil else { return "" }
    if let s = v as? String { return tidy(s) }
    if let s = v as? NSAttributedString { return tidy(s.string) }
    if let n = v as? NSNumber { return String(format: "%g", n.doubleValue) }
    return ""
}

let headingDescription = plain(NSAccessibility.Role(rawValue: "AXHeading").description(with: nil))

struct Dumper {
    let window: NSWindow
    /// 从这块开始算 0,0
    let origin: CGPoint
    var items: [Item] = []

    init(_ root: NSView) {
        window = root.window!
        let r = root.convert(root.bounds, to: nil)
        origin = CGPoint(x: r.minX, y: r.maxY)
        root.layoutSubtreeIfNeeded()
        view(root, 0, from: root)
    }

    /// 窗口坐标（左下角起）→ 这块的左上角起，取整
    func place(_ r: CGRect) -> CGRect {
        func n(_ v: CGFloat) -> CGFloat { (v + 0.5).rounded(.down) }
        return CGRect(x: n(r.minX - origin.x), y: n(origin.y - r.maxY), width: n(r.width), height: n(r.height))
    }

    mutating func add(_ depth: Int, _ role: String, _ label: String, _ value: String, _ frame: CGRect, enabled: Bool, hit: Bool = true, selected: Bool = false) -> Bool {
        let interactive = clickableRoles.contains(role)
        if label.isEmpty, value.isEmpty, !interactive, role != "滚动区", role != "转圈", role != "图" { return false }
        guard frame.width >= 1, frame.height >= 1 else { return false }
        // 文字只有一份时不分标签和值：同一句话在不同控件上放的地方不一样
        var text = label.isEmpty ? (value.isEmpty ? "" : (interactive ? "＝\(value)" : "「\(value)」")) : "「\(label)」"
        if !label.isEmpty, !value.isEmpty, value != label { text += "＝\(value)" }
        if selected { text += text.contains("＝") ? "，选中" : "＝选中" }
        items.append(Item(depth: depth, role: role, text: text, frame: frame, click: interactive ? (enabled && hit ? "可点" : "不可点") : ""))
        return true
    }

    /// AppKit 的视图：按视图一层层走。没有文字也不能点的容器不写出来，里面的提上来一级
    mutating func view(_ v: NSView, _ depth: Int, from root: NSView) {
        guard !v.isHidden, v.alphaValue > 0.01, !(v is NSScroller), !(v is NSVisualEffectView) else { return }
        let nodes = v.accessibilityChildren() ?? []
        if v !== root || !nodes.isEmpty, nodes.contains(where: { !($0 is NSView) && !($0 is NSCell) }), String(describing: type(of: v)).contains("Hosting") {
            for n in nodes { node(n, depth) }     // SwiftUI 的界面：读辅助功能的树
            return
        }
        var deeper = depth
        if let image = v as? NSImageView, image.accessibilityRole() != .button {
            if let name = symbol(image) { _ = add(depth, "图", name, "", place(v.convert(v.bounds, to: nil)), enabled: true) }
            return
        }
        let raw = v.accessibilityRole()?.rawValue ?? ""
        let role = v is NSTextView ? "输入框" : roleNames[raw] ?? raw
        if !raw.isEmpty, !skippedRoles.contains(raw), v.isAccessibilityElement() || !(v.accessibilityLabel() ?? "").isEmpty || v is NSScrollView || v is NSTextView {
            let field = v as? NSTextField, text = v as? NSTextView
            let label = plain(v.accessibilityLabel()).isEmpty ? plain(field?.placeholderAttributedString ?? field?.placeholderString) : plain(v.accessibilityLabel())
            let value = text.map { plain($0.string) } ?? plain(v.accessibilityValue())
            let isStatic = field.map { !$0.isEditable } ?? false
            if add(depth, isStatic ? "文字" : role, label, value, place(v.convert(v.bounds, to: nil)),
                   enabled: usable(v), hit: reachable(v, root), selected: v.isAccessibilitySelected()) { deeper += 1 }
        }
        for s in v.subviews { view(s, deeper, from: root) }
    }

    /// 图标是哪个（SF Symbol 的名字；应用图标不分是哪个应用）
    func symbol(_ v: NSImageView) -> String? {
        guard let image = v.image else { return nil }
        return image.description.firstMatch(of: #/symbol = ([\w.]+)/#).map { String($0.1) } ?? "图片"
    }

    /// 没停用、也接上了动作。自己画的按钮（AgentShellTap、AICTap 这些）停没停用、点了做什么记在自己的 enabled / onPress 里
    func usable(_ v: NSView) -> Bool {
        if let c = v as? NSControl { return c.isEnabled }
        var mirror: Mirror? = Mirror(reflecting: v)
        while let m = mirror {
            for c in m.children {
                if c.label == "enabled", let on = c.value as? Bool, !on { return false }
                if c.label == "onPress", case let o = Mirror(reflecting: c.value), o.displayStyle == .optional, o.children.isEmpty { return false }
            }
            mirror = m.superclassMirror
        }
        return true
    }

    /// 真的点得到：从所在的那一层往下找点击落在谁身上，被别的控件盖住就不算
    func reachable(_ v: NSView, _ root: NSView) -> Bool {
        var top = v
        while top !== root, let up = top.superview {
            top = up
            if (up.superview as? NSClipView)?.documentView === up { break }
        }
        guard let parent = top.superview else { return true }
        guard let hit = top.hitTest(parent.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), from: v)) else { return false }
        return hit === v || hit.isDescendant(of: v)
    }

    /// 按一下 SwiftUI 里叫这个名字的控件（展开折起来的一段用）
    static func press(_ label: String, in v: NSView) -> Bool {
        func find(_ e: Any) -> Bool {
            let a = e as AnyObject
            if let o = e as? NSObject, !(e is NSView), o.responds(to: Selector(("accessibilityLabel"))),
               plain(o.perform(Selector(("accessibilityLabel")))?.takeUnretainedValue()).hasPrefix(label), a.accessibilityPerformPress?() == true { return true }
            return ((a.accessibilityChildren?() ?? nil) ?? []).contains(where: find)
        }
        return find(v)
    }

    /// SwiftUI 的节点
    mutating func node(_ e: Any, _ depth: Int) {
        let a = e as AnyObject
        let raw = (a.accessibilityRole?() ?? nil)?.rawValue ?? ""
        guard !skippedRoles.contains(raw) else { return }
        var frame = a.accessibilityFrame?() ?? .zero
        frame.origin.x -= window.frame.minX
        frame.origin.y -= window.frame.minY
        // 有的标签其实是带格式的字（声明成 String，直接取会崩），按对象取
        func read(_ selector: String) -> String {
            guard let o = e as? NSObject, o.responds(to: Selector(selector)) else { return "" }
            return plain(o.perform(Selector(selector))?.takeUnretainedValue())
        }
        // 菜单按钮：代码里起的名字，macOS 26 放在 label；27 挪到了 title，label 里换成了图标自带的说明。title 有字就用它
        let names = raw == "AXMenuButton" ? ["accessibilityTitle", "accessibilityLabel"] : ["accessibilityLabel", "accessibilityTitle", "accessibilityPlaceholderValue"]
        let label = names.lazy.map(read).first { !$0.isEmpty }.map { symbolLabels[$0] ?? $0 } ?? ""
        var value = read("accessibilityValue")
        if let t = e as? NSTextView { value = plain(t.string) }
        // 能选中的标题（.textSelection + .isHeader）：26 上角色是标题；27 上角色成了文字，只有角色说明还写着标题
        let role = raw == "AXStaticText" && read("accessibilityRoleDescription") == headingDescription ? "标题" : roleNames[raw] ?? raw
        let written = add(depth, role, label, value, place(frame), enabled: e is NSTextView || a.isAccessibilityEnabled?() ?? false,
                          selected: a.isAccessibilitySelected?() ?? false)
        let own = items.count
        for c in (a.accessibilityChildren?() ?? nil) ?? [] { node(c, depth + (written ? 1 : 0)) }
        // 能选中的文字，27 上外面多包一层，同一句话、同一个位置出现两遍；26 上只有一遍。写一遍
        if written, items.count == own + 1, items[own].role == "文字", items[own].text == items[own - 1].text, items[own].frame == items[own - 1].frame { items.removeLast() }
    }
}
/// 导出一块界面：排到不再变了为止（连着 6 次、至少 0.12 秒一样）
func dump(_ root: NSView, skip: (Item) -> Bool = { _ in false }) -> [Item] {
    var last: [Item] = [], same = 0
    let limit = CFAbsoluteTimeGetCurrent() + 5
    while CFAbsoluteTimeGetCurrent() < limit {
        root.window?.contentView?.layoutSubtreeIfNeeded()
        spin()
        let now = Dumper(root).items
        same = now == last && !now.isEmpty ? same + 1 : 0
        last = now
        if same == 5 { return trimmed(last, skip) }
    }
    print("✗ 一直在变，停不下来"); failed += 1
    return trimmed(last, skip)
}
/// 去掉不要的一块（连它里面的）
func trimmed(_ items: [Item], _ skip: (Item) -> Bool) -> [Item] {
    var out: [Item] = [], cut: Int?
    for i in items {
        if let c = cut { if i.depth > c { continue }; cut = nil }
        if skip(i) { cut = i.depth } else { out.append(i) }
    }
    return out
}

// MARK: - 和基准比

let updating = environment["TAPKITE_UI_UPDATE"] == "1"
let outDir = environment["TAPKITE_UI_OUT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
let only = environment["TAPKITE_UI_ONLY"] ?? ""
@_silgen_name("dyld_get_program_sdk_version") func programSDK() -> UInt32
let os = ProcessInfo.processInfo.operatingSystemVersion
let system = "macOS \(os.majorVersion).\(os.minorVersion)，SDK \(programSDK() >> 16)"
let systemFile = baselineDir.appendingPathComponent("系统.txt")
let recordedOn = (try? String(contentsOf: systemFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
let loose = environment["TAPKITE_UI_LOOSE"] == "1" || recordedOn != system
/// 换了系统时只容许这几种不同，都是在 macOS 26.5 上实测到的，别的一样严格：
/// 1. 引号这些标点的字距变了，带标点的文字和标题宽度差到 4 点，居中的跟着横着差到 2 点。竖的位置、高度、控件的大小没有差别，只留 1 点取整的余量
/// 2. 同一个图标，27 的图标库改了名字（mic → microphone）
/// 3. SwiftUI 里没起名字的图标，27 念它的中文说明，26 念图标的名字：两边没法对应，只比有没有、在哪
func sameBox(_ a: CGRect, _ b: CGRect, _ shift: CGPoint, _ role: String) -> Bool {
    guard loose else { return a == b }
    /// 在原处附近，或者跟着上一行一起挪的，都算没动
    func near(_ d: CGFloat, _ shift: CGFloat, _ most: CGFloat) -> Bool { min(abs(d), abs(d - shift)) <= most }
    return near(b.minX - a.minX, shift.x, 2) && near(b.minY - a.minY, shift.y, 1) && abs(a.height - b.height) <= 1
        && abs(a.width - b.width) <= (role == "文字" || role == "标题" ? 4 : 1)
}
func sameItem(_ a: Item, _ b: Item) -> Bool {
    if a.key == b.key { return true }
    guard loose, a.role == "图", b.role == "图", a.depth == b.depth else { return false }
    func isName(_ s: String) -> Bool { s.contains("「") && s.allSatisfy { $0.isASCII || "「」".contains($0) } }
    func renamed(_ s: String) -> String {
        [("microphone", "mic"), ("document", "doc"), ("text.doc", "doc.text"), ("pointer.arrow", "cursorarrow")].reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
    if isName(a.text), isName(b.text) { return renamed(a.text) == renamed(b.text) }
    return isName(b.text) && a.text.hasSuffix("」")      // 基准（27 上录的）是中文说明，这台念的是图标名字
}
var written: Set<String> = []

/// 一块界面和它的基准：name 是文件名，title 是给人看的名字
func compare(_ name: String, _ title: String, _ items: [Item]) {
    guard !items.isEmpty else { print("✗ \(title)：一个控件都没导出来"); failed += 1; return }
    let text = "# \(title)\n" + items.map(\.line).joined(separator: "\n") + "\n"
    written.insert(name + ".txt")
    let file = (outDir ?? baselineDir).appendingPathComponent(name + ".txt")
    if updating || outDir != nil {
        if (try? String(contentsOf: file, encoding: .utf8)) != text {
            do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { print("✗ 写不了 \(file.path)：\(error.localizedDescription)"); failed += 1; return }
            print("  写了 \(title)（\(name).txt，\(items.count) 行）")
        }
        passed += 1
        return
    }
    guard let saved = try? String(contentsOf: file, encoding: .utf8) else { print("✗ \(title)：还没有基准（\(name).txt）"); failed += 1; return }
    let problems = differences(saved.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().dropLast().map(String.init), items)
    if problems.isEmpty { passed += 1; return }
    failed += 1
    print("✗ \(title)（Tests/UIBaseline/Baseline/\(name).txt）有 \(problems.count) 处和基准不一样：")
    for p in problems { print("    " + p) }
}

func differences(_ lines: [String], _ now: [Item]) -> [String] {
    var old: [Item] = []
    for (i, l) in lines.enumerated() {
        guard let item = Item(line: l) else { return ["第 \(i + 2) 行读不懂：\(l)"] }
        old.append(item)
    }
    func at(_ i: Int) -> String { "第 \(i + 2) 行" }     // 文件第 1 行是标题
    func box(_ f: CGRect) -> String { "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))" }
    var gone: Set<Int> = [], new: Set<Int> = []
    for c in now.difference(from: old, by: sameItem) {
        switch c {
        case .remove(let i, _, _): gone.insert(i)
        case .insert(let i, _, _): new.insert(i)
        }
    }
    var out: [String] = [], moved: [(i: Int, from: CGRect, to: CGRect)] = []
    var shift = CGPoint.zero      // 上一行一共挪了多少
    func flushMoved() {
        // 上面多了、少了、变高了，下面的会跟着一起挪：合成一条
        var k = 0
        while k < moved.count {
            let (i, a, b) = moved[k], d = CGPoint(x: b.minX - a.minX, y: b.minY - a.minY)
            var n = k + 1
            while n < moved.count, moved[n].i == moved[n - 1].i + 1, moved[n].from.size == moved[n].to.size, a.size == b.size,
                  moved[n].to.minX - moved[n].from.minX == d.x, moved[n].to.minY - moved[n].from.minY == d.y { n += 1 }
            let name = old[i].role + old[i].text
            if n - k >= 3 { out.append("第 \(i + 2)–\(moved[n - 1].i + 2) 行 一起挪了（横 \(Int(d.x))，竖 \(Int(d.y))），从\(name)起") }
            else { for m in moved[k..<n] { out.append("\(at(m.i)) 位置或大小变了：\(old[m.i].role)\(old[m.i].text)  基准 \(box(m.from)) → 现在 \(box(m.to))") } }
            k = n
        }
        moved = []
    }
    var i = 0, j = 0
    while i < old.count || j < now.count {
        if gone.contains(i) || new.contains(j) {
            flushMoved()
            var a: [Int] = [], b: [Int] = []
            while gone.contains(i) { a.append(i); i += 1 }
            while new.contains(j) { b.append(j); j += 1 }
            if a.count == b.count {
                for (x, y) in zip(a, b) {
                    out.append("\(at(x)) 变了：基准 \(old[x].line.trimmingCharacters(in: .whitespaces))\n" + String(repeating: " ", count: 10)
                        + "→ 现在 \(now[y].line.trimmingCharacters(in: .whitespaces))" + (old[x].depth == now[y].depth ? "" : "（层级也变了）"))
                }
            } else {
                for x in a { out.append("\(at(x)) 少了：\(old[x].line.trimmingCharacters(in: .whitespaces))") }
                for y in b { out.append("\(i > 0 ? at(i - 1) + "后面" : "最前面") 多了：\(now[y].line.trimmingCharacters(in: .whitespaces))") }
            }
            continue
        }
        let a = old[i].frame, b = now[j].frame
        let d = CGPoint(x: b.minX - a.minX, y: b.minY - a.minY)
        if !sameBox(a, b, shift, old[i].role) { moved.append((i, a, b)) }
        shift = d
        i += 1; j += 1
    }
    flushMoved()
    return out
}

func surface(_ name: String, _ title: String, _ build: () -> [Item]) {
    guard only.isEmpty || name.contains(only) else { return }
    compare(name, title, build())
}

// MARK: - 对话：中间一列、卡片夹、各种卡片

/// 9 种卡各一张（写法照给 Agent 的说明 AICardProtocol.agentGuide）
let cards: [(id: String, title: String, json: String)] = [
    ("meet", "选项卡 choice", #"""
        {"id":"meet","type":"choice","title":"挑一个时间","icon":"calendar","note":"你和小林都空","gist":"周四下午最宽松",
         "options":[{"title":"周四 15:00–15:30","sub":"前后都没会","recommended":true,"preview":{"邀请":"聊聊设计工具 · 30 分钟","给":"小林"},
           "actions":[{"title":"发邀请给小林","do":"agent","style":"primary","say":"发周四的邀请"},{"title":"只加到我的日历","do":"local"}]},
          {"title":"周五 10:00–10:30","sub":"10:30 有站会，会比较赶","actions":[{"title":"发邀请给小林","do":"agent","style":"primary","say":"发周五的邀请"}]}],
         "none_hint":"都不合适？说一下你想要的"}
        """#),
    ("send", "确认卡 confirm", #"""
        {"id":"send","type":"confirm","title":"要发出去了，确认一下","icon":"envelope","note":"邮件 · 新邮件","gist":"发给小夏的骑行指南",
         "kv":{"收件人":"小夏","主题":"城市骑行指南"},"body":"小夏你好，这是上次说的骑行指南。早高峰避开主路，走滨海步道最顺。",
         "actions":[{"title":"发送给小夏","do":"agent","style":"primary","say":"把邮件发给小夏"},{"title":"先存草稿","do":"agent","say":"存草稿"},{"title":"不用了","do":"local","style":"tertiary"}]}
        """#),
    ("cal", "日程卡 event", #"""
        {"id":"cal","type":"event","title":"日历","icon":"calendar","note":"刚刚添加","gist":"周三晚上的设计分享会",
         "event":{"title":"设计分享会","date":"2026-12-09","time":"19:30–21:00","place":"云栖厅"},"status":"已加到「个人」日历 · 提前 15 分钟提醒",
         "actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app"},{"title":"撤销","do":"agent","style":"tertiary","say":"删掉刚建的日程"}]}
        """#),
    ("mail", "对象卡 object", #"""
        {"id":"mail","type":"object","title":"回复草稿","icon":"envelope","note":"已存进草稿箱","gist":"回小林：会准时到",
         "rows":[{"icon":"envelope","title":"Re: 本周设计分享会","sub":"给小林 · 「收到，我会准时到。」"}],
         "actions":[{"title":"在邮件打开","do":"open","url":"https://example.com/mail"}]}
        """#),
    ("todo", "清单卡 list", #"""
        {"id":"todo","type":"list","title":"今天要回的 3 封","icon":"tray","note":"按急迫程度排","gist":"3 封都写好了建议",
         "rows":[{"icon":"envelope","title":"小林 · 本周设计分享会","sub":"建议：回复「会准时到」","actions":[{"title":"回复","do":"agent","say":"回复小林"}]},
          {"icon":"calendar","title":"小周 · 下周评审时间","sub":"建议：约周二上午","actions":[{"title":"约时间","do":"agent","say":"约小周"}]},
          {"icon":"doc","title":"小夏 · 合同终稿.pdf","sub":"建议：转给法务看","actions":[{"title":"起草转发","do":"agent","say":"起草转发"}]}],
         "actions":[{"title":"都按建议来","do":"agent","style":"primary","say":"都按建议来"}]}
        """#),
    ("budget", "数字卡 metric", #"""
        {"id":"budget","type":"metric","title":"超预算","icon":"chart.bar.xaxis","note":"Q4 预算 · 6 个项目里","gist":"3 个项目超了，合计 6.2 万",
         "big":"3","unit":"项","delta":"+14%","sub":"合计多花 6.2 万",
         "bars":[{"label":"官网改版","value":35.4,"base":30,"display":"+18%"},{"label":"用户调研","value":6.5,"base":6,"display":"+8%"},{"label":"展会物料","value":8.3,"base":8,"display":"+4%"}]}
        """#),
    ("draft", "草稿卡 draft", #"""
        {"id":"draft","type":"draft","title":"回复小林","icon":"square.and.pencil","gist":"三种语气，默认轻松的",
         "tones":[{"name":"简短","text":"收到，周三见！需要带电脑吗？"},{"name":"正式","text":"小林你好，邀请已收到，周三 19:30 我会准时参加。请问需要我带电脑过去吗？谢谢！"}]}
        """#),
    ("change", "改动卡 diff", #"""
        {"id":"change","type":"diff","title":"改了回复草稿","icon":"envelope","note":"Re: 本周设计分享会","gist":"多问了一句要不要带电脑",
         "diff":"收到，我会准时到。<del>谢谢！</del><ins>需要我带电脑过去吗？</ins>",
         "actions":[{"title":"撤销这处改动","do":"agent","style":"tertiary","say":"撤销"}]}
        """#),
    ("chart", "视图卡 view", #"""
        {"id":"chart","type":"view","title":"Q4 花钱节奏","icon":"chart.xyaxis.line","note":"Q4 预算","alt":"花得比时间快，照这个速度 12 月中花完","gist":"照这个速度 12 月中花完",
         "blocks":[{"stats":[{"value":"86.0","unit":"万","label":"已花"},{"value":"149","unit":"万","label":"预计花到","tone":"warn"}]},
          {"line":{"series":[{"name":"实际","points":[["2026-10-01",0],["2026-11-01",40],["2026-11-23",86]],"area":true}],"cap":124}},
          {"bar":[{"label":"研发","value":118,"base":110},{"label":"市场","value":66.3}]},
          {"table":{"columns":["部门","预算","实际"],"rows":[["研发","110","118"],["市场","70","66.3"]]}}]}
        """#),
    ("steps", "视图卡 view-flow", #"""
        {"id":"steps","type":"view","title":"一句话怎么走","icon":"point.3.connected.trianglepath.dotted","alt":"按住说话，判断意图，再交给 AI 或直接执行","gist":"三步，两条岔路",
         "blocks":[{"flow":{"nodes":[{"id":"a","title":"按住说话"},{"id":"b","title":"判断意图"},{"id":"c","title":"交给 AI"},{"id":"d","title":"直接执行"}],
            "edges":[["a","b"],["b","c","不是指令"],["b","d","是指令"]]}},
          {"timeline":[{"time":"10:30","title":"客户拜访","now":true},{"time":"14:00","title":"评审会"}]},{"kv":[["口径","含税"],["更新","今天"]]}]}
        """#),
]
func block(_ json: String) -> String { "```tapkite\n\(json)\n```\n" }

AppWiring.connect(applyEnabled: {})
AgentShelf.pointer = { nil }
AgentShelf.activePoint = { nil }
AgentShelf.openListKey = nil
AgentShelf.shelveHintKey = nil

let chat = AnswerPanel.shared.openAgentCard(question: "把发布会前要理的几件事排一下", near: CGPoint(x: 1000, y: 120), agentName: "Codex", appBundleID: "com.apple.Notes")
chat.starred = false
chat.onFollowUp = { _ in }
chat.onStop = {}
chat.onEditMessage = { _, _ in }
chat.onCardAction = { _ in }
chat.onFollowUpVoice = {}
chat.setModelInfo("Astra 6.3 · 中")
let shell = chat.impl
func column() -> [Item] { shell.flush(animated: false); return dump(shell.window.contentView!) }
func folder() -> [Item] { shell.flush(animated: false); return dump(shell.rail.folder.listBlock) }

surface("chat-running", "对话 · 正在跑") {
    chat.setRunning(true)
    chat.setThought("先看名单，再核预算")
    chat.upsertTool(id: "t1", title: "读取 嘉宾名单.xlsx", kind: .read, status: "completed", detail: nil)
    chat.upsertTool(id: "t2", title: "搜索 场地报价", kind: .search, status: "in_progress", detail: nil)
    return column()
}
let plan = block(#"{"op":"plan","tasks":["# + cards.map { #"{"id":"\#($0.id)","title":"\#($0.id == "hall" ? "场地" : $0.title)"}"# }.joined(separator: ",") + #",{"id":"hall","title":"定场地"}]}"#)
surface("folder-plan", "卡片夹 · 计划") {
    chat.setMessage("我先把要理的几件列出来。\n" + plan)
    return folder()
}
chat.setRunning(true)
chat.setMessage("我先把要理的几件列出来。\n" + plan + cards.map { block($0.json) }.joined() + "都理好了，两件要你拍板，都在旁边的卡片里。")
chat.upsertTool(id: "t2", title: "搜索 场地报价", kind: .search, status: "completed", detail: nil)
chat.setRunning(false)
surface("chat-done", "对话 · 答完了") { column() }
surface("folder-now", "卡片夹 · 现状") { folder() }
for c in cards {
    surface("card-\(c.title.split(separator: " ")[1])", "卡片夹里点开 · \(c.title)") {
        shell.flush(animated: false)
        if shell.rail.folder.readingID != c.id { shell.rail.folder.onEvent?(.pick(id: c.id)) }     // 要你拍板的会自己点开
        shell.flush(animated: false)
        guard shell.rail.folder.readingID == c.id else { print("✗ 点「\(c.title)」那一行没点开（现在读的是 \(shell.rail.folder.readingID ?? "没有")）"); return [] }
        return dump(shell.rail.folder.readBlock)
    }
}

surface("folder-done", "卡片夹 · 已完成") {
    chat.appendUser("分享会取消了，草稿直接发")
    chat.setRunning(true)
    chat.setMessage("日程撤掉了，草稿发出去了。\n" + block(#"[{"op":"close","id":"mail","line":"已发给小林"},{"op":"drop","id":"cal","why":"分享会取消了"}]"#))
    chat.setRunning(false)
    shell.flush(animated: false)
    shell.rail.folder.onEvent?(.tab(.done))
    return folder()
}
surface("chat-second-round", "对话 · 第二轮，前一轮收着") { column() }
surface("card-permission", "卡片夹里点开 · TapKite 自己问的确认") {
    chat.appendUser("每天早上九点看看有没有新反馈")
    chat.setRunning(true)
    chat.setMessage("好，我提一条任务，你在旁边的卡片上点一下确认。")
    chat.askPermission(title: "新建自动任务", detail: nil, options: [(id: "allow_once", name: "建这条任务", kind: "allow_once"), (id: "reject_once", name: "不建", kind: "reject_once")],
                       outlivesRound: true, rows: [(key: "做什么", value: "看看有没有新反馈"), (key: "什么时候", value: "每天 09:00")]) { _ in }
    shell.flush(animated: false)
    return shell.rail.folder.readingID == nil ? [] : dump(shell.rail.folder.readBlock)
}
chat.close()

// MARK: - 主窗口：概览、日报、记忆、记录、任务、设置各页

let history = History(dir: nil)
history.loadSamples()
let model = SettingsModel(preview: true)
model.axTrusted = true
model.micStatus = .authorized
model.speechStatus = .authorized
model.touchStatus = "运行中"
model.screenRecording = .notDetermined
model.inputSources = [(id: "com.apple.inputmethod.SCIM.ITABC", name: "简体拼音")]
model.memoryStore = sampleMemory()
model.projects = DailyAgentsModel(load: { AgentSessionsConfig() }, save: { _ in }, discover: { [] })
let window = SettingsWindowController.makeWindow(model: model, history: history, create: WorkspaceOffscreenWindow.make)
window.setContentSize(NSSize(width: 1060, height: 680))
let main = window.contentView!
let navigation: (Item) -> Bool = { $0.text == "「主导航」" || $0.text == "「设置导航」" }
/// 一页的内容（不带侧栏，侧栏单独一份）
func page(_ p: SettingsPage, open: [String] = []) -> [Item] {
    model.navigate(p)
    for label in open {
        _ = dump(main)
        guard Dumper.press(label, in: main) else { print("✗ 找不到能展开的「\(label)」"); failed += 1; return [] }
    }
    return dump(main, skip: navigation)
}

func sampleMemory() -> MemoryStore {
    let store = MemoryStore(live: false)
    var s = MemoryStore.Snapshot()
    func add(_ name: String, _ title: String, _ body: String, _ type: String, _ at: String, quote: String?, candidate: Bool = false) {
        let key = candidate ? "cand:" + title : "mem:" + name + ".md", file = name + ".md"
        let item = MemoryItem(kind: candidate ? .candidate : .memory, title: title, summary: body, file: candidate ? nil : file, line: "- " + title, type: type,
                              text: candidate ? "" : body, evidence: MemoryEvidence.Result(files: quote == nil ? [] : [file]),
                              evidenceTexts: quote.map { [file: $0] } ?? [:], keys: [key])
        if candidate { s.candidates.append(item) } else { s.confirmed.append(item) }
        s.sources[key] = [MemorySourceEntry(key: key, change: .added, at: date(at),
                                            origin: MemorySourceOrigin(kind: quote == nil ? .dream : .conversation, conversation: nil, backend: "Codex", session: nil, excerpt: quote),
                                            candidates: nil, commit: nil, base: nil, held: nil)]
        s.caseCount += quote == nil ? 0 : 1
    }
    add("reply-style", "回复先说结论", "先给出结论，尽量在三五句话内说完。", "feedback", "2026-12-07 15:10", quote: "翻译太长了，三五句就够。")
    add("blog", "博客优先考虑手机阅读", "排版先看手机上的字号。换主题时保留旧文章的链接。", "project", "2026-12-06 16:42", quote: "博客正文要先考虑手机阅读。")
    add("digest", "周报按项目整理", "先列有变化的项目，最后附上没解决的问题。", "user", "2026-11-28 12:00", quote: nil)
    add("reader", "配图偏好低饱和度", "一篇文章的配图被要求调淡，是否都适用仍待确认。", "feedback", "2026-12-07 17:18", quote: "配图颜色淡一点。", candidate: true)
    s.skills = [MemorySkill(name: "tidy-downloads", summary: "把下载文件夹里的安装包按时间清理", url: URL(fileURLWithPath: "/skills/tidy-downloads"), draft: true, text: "1. 列出超过 30 天的安装包")]
    store.apply(s)
    return store
}

/// 日报和事项：写进（临时主目录里的）日报目录，页面照常从那里读
func writeReports() {
    var m = Matter(id: "blog-theme", title: "给博客换主题", summary: "原来的主题太花，换一套简洁的", status: .active, stage: "在挑配色", next: "选一套配色", updated: "2026-12-08")
    m.problem = "手机上打开慢，正文字太小。"; m.goal = "手机上一屏能读完一段。"; m.approach = "换第二套主题，保留旧链接。"; m.outcome = "配色出了三套预览。"
    let hike = Matter(id: "weekend-hike", title: "约朋友周末去爬山", summary: "周六去", status: .waiting, stage: "找了两条路线", next: "定路线", waitingOn: "朋友回消息", updated: "2026-12-07")
    try? FileManager.default.createDirectory(at: MatterStore.shared.dir, withIntermediateDirectories: true)
    for x in [m, hike] { try? MatterFile.render(x).write(to: MatterStore.shared.url(x.id), atomically: true, encoding: .utf8) }
    for (name, headline) in [("2026-12-08", "博客配色出了三套，等你选"), ("2026-12-07", "下载文件夹整理完了")] {
        var r = ReportMeta(kind: .daily, name: name, date: date(name + " 04:10"), conversation: nil, session: nil, headline: headline,
                           summary: "要你接着办 1 件 · 办完 1 件", stats: DreamStats(digests: 3, todo: 1, done: 1, touched: 1), notes: [])
        r.todo = [ReportTodoLine(title: "给博客挑一套配色", conversation: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!, matter: "blog-theme", stopped: "等你回话", point: "三套里选一套", progress: "出了三套预览", next: "接着做", action: nil)]
        r.done = [DreamDone(kind: .item, title: "清掉旧安装包", evidence: "一共 12 个")]
        r.brief = ["读了 3 份新对话"]
        _ = ReportStore.shared.save(markdown: "# 日报 · \(name)\n\n\(headline)\n", meta: r)
    }
}
writeReports()
model.dailyStore.reload()
wait("日报读完") { !model.dailyStore.reports.isEmpty && model.dailyStore.matters.count == 2 }

let tasks = TaskStore.shared
func addTask(_ what: String, _ trigger: TaskTrigger, last: String, ok: Bool, _ summary: String, next: String) -> UUID {
    let id = tasks.add(TaskDefinition(utterance: what, context: nil, trigger: trigger, permission: .readOnly, created: date("2026-11-20 09:00")), by: .user)!.id
    tasks.updateState(id) { s in s.lastRun = date(last); s.lastOK = ok; s.lastSummary = summary; s.nextRun = date(next) }
    tasks.appendRun(TaskRunRecord(taskID: id, started: date(last), duration: 60, ok: ok, summary: summary, reason: "定时", conversation: nil, outcome: .result))
    return id
}

surface("sidebar-main", "主窗口侧栏 · 主导航") { model.navigate(.overview); return dump(main).section("主导航") }
surface("sidebar-settings", "主窗口侧栏 · 设置导航") { model.navigate(.general); return dump(main).section("设置导航") }
surface("overview", "概览") { page(.overview) }
/// 事项与日报：点名要看哪一份，等它把清单重新读完（没点名时先选中谁，看两份清单谁先到）
func daily(_ selection: DailySelection) -> [Item] {
    let read = model.dailyStore.reloadCount
    DailyPageNavigator.shared.target = DailyTarget(selection: selection)
    model.navigate(.overview)
    model.navigate(.daily)
    _ = dump(main)
    guard wait("日报重新读完", { model.dailyStore.reloadCount > read }) else { return [] }
    return dump(main, skip: navigation)
}
surface("daily-matter", "事项与日报 · 一件事") { daily(.matter("blog-theme")) }
surface("daily-report", "事项与日报 · 一份日报") { daily(.report(.daily, "2026-12-08")) }
surface("memory", "记忆") { page(.memory) }
surface("records", "记录") { page(.records) }
surface("tasks-empty", "自动任务 · 还没有任务") { page(.tasks) }
let weekly = addTask("整理下周的评审议程", .weekly(weekdays: [5], hour: 16, minute: 0), last: "2026-12-04 16:00", ok: true, "下周设计评审议程", next: "2026-12-11 16:00")
_ = addTask("每天早上九点看看仓库有没有新反馈", .daily(hour: 9, minute: 0), last: "2026-12-08 09:00", ok: false, "没跑完：网络断了", next: "2026-12-09 09:00")
surface("tasks", "自动任务") { model.navigate(.overview); return page(.tasks) }
surface("guide", "手势指南") { page(.guide) }
surface("settings-touch", "设置 · 长按手势（全展开）") { page(.touch, open: ["设备、随航"]) }
surface("settings-typing", "设置 · 语音输入（全展开）") { page(.typing, open: ["编辑与发送"]) }
surface("settings-ai", "设置 · AI 助手") { page(.ai) }
surface("settings-permissions", "设置 · 权限（全展开）") { page(.permissions, open: ["AI 助手可选权限", "逐个查看"]) }
surface("settings-general", "设置 · 通用") { page(.general) }
surface("settings-projects", "设置 · 其他项目") { page(.projects) }
model.navigate(.overview)

// 弹出来的几张：主窗口里是 .sheet，单独放进一个窗口里看
func sheet(_ view: some View, _ size: NSSize) -> [Item] {
    let w = WorkspaceOffscreenWindow.make(NSHostingController(rootView: view.environment(\.colorScheme, .light)))
    w.styleMask = [.borderless]
    w.setContentSize(size)
    return dump(w.contentView!)
}
surface("sheet-search", "搜索全部") { sheet(WorkspaceLookup(m: model, history: history), NSSize(width: 640, height: 460)) }
surface("sheet-report-settings", "整理设置") { sheet(ReportSettingsSheet(m: model), NSSize(width: 690, height: 588)) }
surface("sheet-new-task", "新建任务") {
    model.navigate(.tasks)
    model.refreshAgent(model.modelAgent, signedIn: true)
    model.taskDraft = "每周五下午四点整理下周的评审议程"
    defer { model.taskDraft = "" }
    return sheet(WorkspaceTaskComposer(m: model), NSSize(width: 490, height: 260))
}

// MARK: - 新手引导

func guide(_ step: OnboardingStep, practice: Bool = false) -> [Item] {
    if model.onboarding == nil { model.presentGuide(practice: practice) }
    model.onboarding!.step = step
    return dump(main)
}
surface("guide-intro", "新手引导 · 开头") { guide(.intro) }
surface("guide-way", "新手引导 · 说话还是打字") { guide(.way) }
surface("guide-permissions", "新手引导 · 权限") {
    model.micStatus = .notDetermined; model.speechStatus = .denied
    defer { model.micStatus = .authorized; model.speechStatus = .authorized }
    return guide(.permissions)
}
for (scene, name) in [(PracticeScene.window, "窗口"), (.desktop, "桌面"), (.typing, "输入框"), (.rewrite, "改写"), (.summary, "总结")] {
    surface("guide-practice-\(scene.rawValue)", "新手引导 · 练习 · \(name)") {
        model.guideScene = scene
        return guide(.practice)
    }
}
surface("guide-finish", "新手引导 · 完成") { guide(.finish) }
model.onboarding = nil

// MARK: - 字条（打字框）

let composer = Composer.shared
composer.debugNoKey = true
let candidates = [RouteCandidate(id: "a", topic: "整理这周的访谈记录", lastQuestion: "把第三场的要点也加进去", appName: "备忘录", bundleID: "com.apple.Notes",
                                 windowTitle: nil, lastActive: fixedNow.addingTimeInterval(-40)),
                  RouteCandidate(id: "b", topic: "查一下发布脚本为什么失败", lastQuestion: "看看最后二十行日志", appName: "终端", bundleID: "com.apple.Terminal",
                                 windowTitle: nil, lastActive: fixedNow.addingTimeInterval(-200))]
composer.route = { _, _, _, _ in Composer.Route(candidates: candidates, running: ["b"], preview: nil, numbered: ["b", "a"]) }
composer.submit = { _ in true }
composer.pickKeys = { nil }
let first = composer.open(Composer.Request(point: CGPoint(x: 720, y: 200)))
let note = NSApp.windows.first { String(describing: type(of: $0)) == "ComposerPanel" }!.contentView!
surface("composer-empty", "字条 · 刚打开") { spin(0.5); return dump(note) }     // 等打开时那一下位移走完
composer.finishScene(first, facts: ComposerSceneFacts(app: "Safari", selection: 120), bundleID: "com.apple.Safari", payload: "scene")
composer.debugType("把这段改得口语一点")
surface("composer-typed", "字条 · 写了字、带着选中的内容") { dump(note) }
surface("composer-destinations", "字条 · 选去向") { composer.debugCommand(#selector(NSResponder.insertTab(_:))); return dump(note) }
composer.debugCommand(#selector(NSResponder.cancelOperation(_:)))
surface("composer-add", "字条 · 「＋」") { composer.debugAdd(); return dump(note) }
composer.debugAdd()
surface("composer-listening", "字条 · 在听") { composer.setListening(true); return dump(note) }

// MARK: - 收尾

if only.isEmpty {
    let extra = ((try? FileManager.default.contentsOfDirectory(atPath: baselineDir.path)) ?? []).filter { $0.hasSuffix(".txt") && $0 != "系统.txt" && !written.contains($0) }.sorted()
    for f in extra where outDir == nil {
        if updating { try? FileManager.default.removeItem(at: baselineDir.appendingPathComponent(f)); print("  删了 \(f)（没有这个界面了）") }
        else { failed += 1; print("✗ 有基准、没有搭出来的界面：\(f)") }
    }
}
if NSApp.windows.contains(where: \.isVisible) { failed += 1; print("✗ 有窗口真的显示出来了") }
if updating, failed == 0 { try? (system + "\n").write(to: systemFile, atomically: true, encoding: .utf8) }
else if !updating, outDir == nil, loose { print("  基准是在「\(recordedOn)」上录的，这台是「\(system)」：文字、角色、层级、能不能点照样要一样，只容许文字宽度差 4 点、横着差 2 点，和图标库自己改的名字") }
if failed > 0, !updating {
    print("""
    ✗ 没过：\(failed) 处（过了 \(passed) 个界面）
    不是有意改的：照上面的行改回去。有意改的：
      scripts/test.sh UIBaseline --update
    看一眼 git diff Tests/UIBaseline/Baseline 对不对，和界面改动放在同一个提交里，提交说明单独写一行「界面调整：改了什么」
    """)
    exit(1)
}
print("全部通过：\(passed) 项")
exit(failed == 0 ? 0 : 1)

extension [Item] {
    /// 只要叫这个名字的那一块
    func section(_ label: String) -> [Item] {
        guard let i = firstIndex(where: { $0.text == "「\(label)」" }) else { return [] }
        return [self[i]] + self[(i + 1)...].prefix { $0.depth > self[i].depth }
    }
}
