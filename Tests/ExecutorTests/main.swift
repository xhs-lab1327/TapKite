// ExecutorTests — 窗口几何 / 快捷键解析 / 按键序列构造 / 桌面计算 / 执行器纯逻辑 单元测试
// ⚠️ 只做纯计算：不移动/关闭任何窗口、不 post 任何键盘事件、不切桌面、不改音量和外观。
import Cocoa

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, file: String = #file, line: Int = #line) {
    if cond() {
        passed += 1
    } else {
        failed += 1
        print("❌ 失败：\(name)（第 \(line) 行）")
    }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b {
        passed += 1
    } else {
        failed += 1
        print("❌ 失败：\(name)（第 \(line) 行）\n   实际：\(a)\n   期望：\(b)")
    }
}

func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

let mainVisible = R(0, 33, 1415, 923)
let extVisible = R(1470, -200, 1920, 1055)
let anyCurrent = R(100, 100, 800, 600)

// MARK: - 1. 布局目标矩形

let mainExpected: [WindowAction: CGRect] = [
    .leftHalf: R(0, 33, 708, 923), .rightHalf: R(708, 33, 707, 923),
    .topHalf: R(0, 33, 1415, 462), .bottomHalf: R(0, 495, 1415, 461),
    .topLeft: R(0, 33, 708, 462), .topRight: R(708, 33, 707, 462),
    .bottomLeft: R(0, 495, 708, 461), .bottomRight: R(708, 495, 707, 461),
    .leftThird: R(0, 33, 472, 923), .centerThird: R(472, 33, 471, 923), .rightThird: R(943, 33, 472, 923),
    .leftTwoThirds: R(0, 33, 943, 923), .rightTwoThirds: R(472, 33, 943, 923),
    .maximize: R(0, 33, 1415, 923),
    .center: R(308, 195, 800, 600),
]
let extExpected: [WindowAction: CGRect] = [
    .leftHalf: R(1470, -200, 960, 1055), .rightHalf: R(2430, -200, 960, 1055),
    .topHalf: R(1470, -200, 1920, 528), .bottomHalf: R(1470, 328, 1920, 527),
    .topLeft: R(1470, -200, 960, 528), .topRight: R(2430, -200, 960, 528),
    .bottomLeft: R(1470, 328, 960, 527), .bottomRight: R(2430, 328, 960, 527),
    .leftThird: R(1470, -200, 640, 1055), .centerThird: R(2110, -200, 640, 1055), .rightThird: R(2750, -200, 640, 1055),
    .leftTwoThirds: R(1470, -200, 1280, 1055), .rightTwoThirds: R(2110, -200, 1280, 1055),
    .maximize: R(1470, -200, 1920, 1055),
]

for (visible, expected, label) in [(mainVisible, mainExpected, "主屏"), (extVisible, extExpected, "外接屏")] {
    for (action, rect) in expected {
        eq(WindowManager.targetFrame(for: action, current: anyCurrent, visible: visible), rect, "\(label) \(action.rawValue)")
    }
    // 所有布局动作：整数、非空、落在可用区内
    for action in WindowAction.allCases where WindowManager.isLayoutAction(action) {
        guard let r = WindowManager.targetFrame(for: action, current: anyCurrent, visible: visible) else {
            check(false, "\(label) \(action.rawValue) 应有目标矩形"); continue
        }
        check(r.minX == r.minX.rounded() && r.minY == r.minY.rounded() && r.width == r.width.rounded() && r.height == r.height.rounded(),
              "\(label) \(action.rawValue) 取整")
        check(r.width > 0 && r.height > 0, "\(label) \(action.rawValue) 非空")
        check(visible.contains(r), "\(label) \(action.rawValue) 在可用区内")
    }
    // 相邻区域无缝、无重叠
    func t(_ a: WindowAction) -> CGRect { WindowManager.targetFrame(for: a, current: anyCurrent, visible: visible)! }
    eq(t(.leftHalf).maxX, t(.rightHalf).minX, "\(label) 左右半屏相接")
    eq(t(.topHalf).maxY, t(.bottomHalf).minY, "\(label) 上下半屏相接")
    eq(t(.leftThird).maxX, t(.centerThird).minX, "\(label) 左/中三分相接")
    eq(t(.centerThird).maxX, t(.rightThird).minX, "\(label) 中/右三分相接")
    eq(t(.leftTwoThirds).maxX, t(.rightThird).minX, "\(label) 左三分之二 + 右三分之一 = 全宽")
    eq(t(.leftThird).maxX, t(.rightTwoThirds).minX, "\(label) 左三分之一 + 右三分之二 = 全宽")
    eq(t(.topLeft).union(t(.bottomRight)), t(.maximize), "\(label) 四角覆盖全屏")
}
check(WindowManager.isLayoutAction(.leftHalf) && !WindowManager.isLayoutAction(.restore), "isLayoutAction")
eq(WindowAction.allCases.filter(WindowManager.isLayoutAction).count, 15, "布局类动作共 15 个")

// 非布局动作没有目标矩形
for action in WindowAction.allCases where !WindowManager.isLayoutAction(action) {
    check(WindowManager.targetFrame(for: action, current: anyCurrent, visible: mainVisible) == nil, "\(action.rawValue) 无目标矩形")
}

// MARK: - 2. 居中与裁剪

eq(WindowManager.targetFrame(for: .center, current: R(100, 100, 800, 600), visible: mainVisible), R(308, 195, 800, 600), "居中保持尺寸")
eq(WindowManager.targetFrame(for: .center, current: R(0, 0, 2000, 1200), visible: mainVisible), R(0, 33, 1415, 923), "居中：宽高都超出 → 裁剪为可用区")
eq(WindowManager.targetFrame(for: .center, current: R(10, 10, 1000, 1500), visible: mainVisible), R(208, 33, 1000, 923), "居中：仅高度超出 → 只裁剪高度")
eq(WindowManager.targetFrame(for: .center, current: R(0, 0, 800.4, 600.6), visible: mainVisible), R(308, 194, 800, 601), "居中：小数尺寸取整")
eq(WindowManager.targetFrame(for: .center, current: R(1600, 0, 800, 600), visible: extVisible), R(2030, 28, 800, 600), "外接屏居中（负 y）")

// 固定尺寸窗口的摆放：在目标区内居中，超出时夹回可用区
eq(WindowManager.placement(size: CGSize(width: 500, height: 400), in: R(0, 33, 708, 923), visible: mainVisible), R(104, 295, 500, 400), "固定尺寸：在左半屏内居中")
eq(WindowManager.placement(size: CGSize(width: 900, height: 400), in: R(708, 33, 707, 923), visible: mainVisible), R(515, 295, 900, 400), "固定尺寸：太宽 → 贴右边")
eq(WindowManager.placement(size: CGSize(width: 900, height: 2000), in: R(0, 33, 708, 923), visible: mainVisible), R(0, 33, 900, 2000), "固定尺寸：太高 → 贴顶")

// 换屏：保持相对位置和比例
eq(WindowManager.relocate(R(0, 33, 708, 923), from: mainVisible, to: extVisible), R(1470, -200, 961, 1055), "左半屏 → 外接屏")
eq(WindowManager.relocate(R(100, 100, 800, 600), from: mainVisible, to: extVisible), R(1606, -123, 1085, 685), "普通窗口 → 外接屏")
eq(WindowManager.relocate(R(1606, -123, 1085, 685), from: extVisible, to: mainVisible), R(100, 100, 800, 600), "外接屏 → 主屏（往返）")
eq(WindowManager.relocate(R(-50, 500, 2000, 800), from: mainVisible, to: extVisible), R(1470, -59, 1920, 914), "越界窗口换屏后夹回可用区")

let screensFull = [R(0, 0, 1470, 956), R(1470, -200, 1920, 1080)]
eq(WindowManager.screenIndex(for: R(100, 100, 10, 10), among: screensFull), 0, "所在屏幕：主屏")
eq(WindowManager.screenIndex(for: R(1400, 0, 200, 200), among: screensFull), 1, "所在屏幕：跨屏取相交面积大者")
eq(WindowManager.screenIndex(for: R(1500, 0, 500, 500), among: screensFull), 1, "所在屏幕：外接屏")

check(WindowManager.isClose(R(0, 0, 100, 100), R(2, -2, 98, 102)), "isClose 容差 2")
check(!WindowManager.isClose(R(0, 0, 100, 100), R(3, 0, 100, 100)), "isClose 超出容差")

eq(WindowManager.phrase(for: .leftHalf), "靠左", "提示短语：靠左")
eq(WindowManager.phrase(for: .topLeft), "移到左上角", "提示短语：左上角")
eq(WindowManager.phrase(for: .leftThird), "放到左三分之一", "提示短语：三分之一")

// MARK: - 3. 还原记录

eq(WindowManager.restoreKey(windowID: 123, pid: 42, title: "无所谓"), "wid:123", "还原键：优先 windowID")
eq(WindowManager.restoreKey(windowID: nil, pid: 42, title: "文稿 1"), "pid:42:文稿 1", "还原键：pid + 标题")
eq(WindowManager.restoreKey(windowID: nil, pid: 42, title: nil), "pid:42:", "还原键：无标题")

do {
    var store = WindowManager.RestoreStore()
    let a = R(100, 100, 800, 600), b = R(0, 33, 708, 923), c = R(708, 33, 707, 923), d = R(300, 300, 500, 500)
    store.willChange(key: "wid:1", current: a)
    store.didApply(key: "wid:1", frame: b)
    eq(store.original(for: "wid:1"), a, "首次调整记录原位置")
    store.willChange(key: "wid:1", current: R(1, 34, 707, 922))   // 仍在本工具放置的位置（容差内）
    store.didApply(key: "wid:1", frame: c)
    eq(store.original(for: "wid:1"), a, "连续调整保留最初位置")
    store.willChange(key: "wid:1", current: d)                      // 用户手动挪过
    eq(store.original(for: "wid:1"), d, "手动挪动后以新位置为准")
    store.remove("wid:1")
    check(store.original(for: "wid:1") == nil, "还原后清除记录")
    check(store.original(for: "wid:999") == nil, "没有记录 → nil（执行器返回「没有可以还原的位置」）")

    var small = WindowManager.RestoreStore(capacity: 3)
    for i in 1...4 { small.willChange(key: "k\(i)", current: R(CGFloat(i), 0, 10, 10)) }
    check(small.original(for: "k1") == nil && small.original(for: "k4") != nil && small.records.count == 3, "记录数量上限，淘汰最早的")
}

// MARK: - 4. 前台窗口候选

do {
    let selfPID = ProcessInfo.processInfo.processIdentifier
    func info(_ pid: Int32, _ wid: UInt32, layer: Int = 0, alpha: Double = 1, w: CGFloat = 800, h: CGFloat = 600) -> [String: Any] {
        [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: wid),
         kCGWindowLayer as String: NSNumber(value: layer), kCGWindowAlpha as String: NSNumber(value: alpha),
         kCGWindowBounds as String: R(0, 0, w, h).dictionaryRepresentation]
    }
    let infos = [info(1, 10, layer: 25), info(selfPID, 11), info(2, 12, w: 10, h: 10), info(3, 13, alpha: 0), info(500, 77), info(600, 88)]
    let picked = WindowManager.frontWindowCandidates(from: infos, excludingPID: selfPID)
    eq(picked.map { "\($0.pid):\($0.windowID)" }, ["500:77", "600:88"], "前台窗口候选：跳过菜单栏层/本进程/过小/透明窗口，保持前后顺序")
}

// MARK: - 5. 符号快捷键解析（伪造字典）

do {
    let fake: NSDictionary = [
        "79": ["enabled": 1],
        "80": ["enabled": 1],
        "81": ["enabled": true, "value": ["parameters": [65535, 124, 262144], "type": "standard"]],
        "118": ["enabled": 0, "value": ["parameters": [49, 18, 262144], "type": "standard"]],
        "119": ["enabled": 1, "value": ["parameters": [50, 19, 262144], "type": "standard"]],
        "120": ["enabled": true, "value": ["parameters": [65535, 65535, 0], "type": "standard"]],
        "121": ["enabled": "1"],
    ]
    let h79 = SystemActions.parseSymbolicHotKey(79, in: fake)
    check(h79.enabled && h79.keyCode == nil && h79.flags == nil, "79 启用且无自定义参数")
    let r79 = SystemActions.resolvedHotKey(79, in: fake)
    check(r79?.keyCode == 123 && r79?.flags == .maskControl, "79 = 向左 → 默认 ⌃←（键码 123）")
    let h81 = SystemActions.parseSymbolicHotKey(81, in: fake)
    check(h81.enabled && h81.keyCode == 124 && h81.flags == .maskControl, "81 = 向右，解析自定义参数 [65535,124,0x40000]")
    check(SystemActions.resolvedHotKey(118, in: fake) == nil, "118 被禁用 → 不发送")
    let r119 = SystemActions.resolvedHotKey(119, in: fake)
    check(r119?.keyCode == 19 && r119?.flags == .maskControl, "119（桌面 2）启用 → ⌃2")
    check(!SystemActions.parseSymbolicHotKey(120, in: fake).enabled, "键码 65535（未分配）视为未启用")
    check(SystemActions.parseSymbolicHotKey(121, in: fake).enabled, "enabled 为字符串 \"1\" 也能解析")
    check(SystemActions.resolvedHotKey(121, in: fake)?.keyCode == 21, "121（桌面 4）启用但无参数 → 默认 ⌃4（键码 21）")

    // 条目缺失 → 系统默认值
    check(SystemActions.parseSymbolicHotKey(79, in: nil).enabled, "无字典：79 默认启用")
    check(SystemActions.resolvedHotKey(81, in: nil)?.keyCode == 124, "无字典：81 默认 ⌃→")
    check(!SystemActions.parseSymbolicHotKey(118, in: nil).enabled, "无字典：118 默认禁用")
    check(!SystemActions.parseSymbolicHotKey(82, in: [:]).enabled, "未知条目默认禁用")

    let disabledLeft: NSDictionary = ["79": ["enabled": 0]]
    check(SystemActions.resolvedHotKey(79, in: disabledLeft) == nil, "79 被禁用 → nil")

    // 数字键
    let numberKeyed: NSDictionary = [NSNumber(value: 81): ["enabled": 1, "value": ["parameters": [65535, 124, 8650752]]]]
    let r81fn = SystemActions.resolvedHotKey(81, in: numberKeyed)
    check(r81fn?.flags.contains(.maskControl) == true && r81fn?.flags.contains(.maskSecondaryFn) == true, "NSNumber 键 + 0x840000（⌃ + Fn）")

    // ⌃ + Fn 的组合：只按下 ⌃，Fn 只作为主键的标志位
    let planFn = SystemActions.chordPlan(keyCode: 124, flags: CGEventFlags(rawValue: 8650752))
    eq(planFn.filter(\.isModifier).map(\.keyCode), [59, 59], "⌃+Fn：只按下/抬起 Control")
    check(planFn[1].flags.contains(.maskSecondaryFn) && planFn[1].flags.contains(.maskControl), "⌃+Fn：主键带 Fn 与 ⌃")
}

// MARK: - 6. 按键序列构造（只构造不 post）

do {
    // ⌃→
    let plan = SystemActions.chordPlan(keyCode: 124, flags: .maskControl)
    eq(plan.map(\.keyCode), [59, 124, 124, 59], "⌃→ 序列键码：⌃按下 → →按下 → →抬起 → ⌃抬起")
    eq(plan.map(\.isDown), [true, true, false, false], "⌃→ 序列按下/抬起顺序")
    eq(plan.map(\.delayAfter), [0.05, 0.10, 0.05, 0], "⌃→ 时序：keyDown 后 100ms，其余 50ms")
    check(plan.first!.isModifier && plan.first!.isDown && plan.last!.isModifier && !plan.last!.isDown, "修饰键先按后放")
    check(plan[1].flags.contains([.maskControl, .maskNumericPad, .maskSecondaryFn]), "方向键 flags = ⌃ | 数字小键盘 | Fn")
    check(plan[3].flags.intersection(SystemActions.modifierMask).isEmpty, "最后的 ⌃ 抬起事件不再带修饰位")

    let source = CGEventSource(stateID: .privateState)
    if let events = SystemActions.makeEvents(plan, source: source) {
        eq(events.map(\.type), [.flagsChanged, .keyDown, .keyUp, .flagsChanged], "⌃→ 事件类型（修饰键为 flagsChanged）")
        eq(events.map { CGKeyCode($0.getIntegerValueField(.keyboardEventKeycode)) }, [59, 124, 124, 59], "⌃→ 事件键码")
        check(events[0].flags.contains(.maskControl), "⌃ 按下事件含 control")
        for i in [1, 2] {
            check(events[i].flags.contains(.maskControl), "方向键事件 \(i) 含 control")
            check(events[i].flags.contains(.maskNumericPad) && events[i].flags.contains(.maskSecondaryFn), "方向键事件 \(i) 保留原生分类位")
        }
        check(!events[3].flags.contains(.maskControl), "⌃ 抬起事件不含 control")
    } else {
        check(false, "构造 CGEvent 失败")
    }

    // ⌃← 同理
    let left = SystemActions.makeEvents(SystemActions.chordPlan(keyCode: 123, flags: .maskControl), source: source)
    check(left?[1].flags.contains([.maskControl, .maskNumericPad, .maskSecondaryFn]) == true && left?[1].type == .keyDown, "⌃← 方向键事件")

    // ⌘N：普通字母键不带数字小键盘/Fn 位
    let cmdN = SystemActions.chordPlan(keyCode: SystemActions.Key.n, flags: .maskCommand)
    eq(cmdN.map(\.keyCode), [55, 45, 45, 55], "⌘N 序列")
    eq(cmdN[1].flags, .maskCommand, "⌘N 主键 flags 只有 ⌘")
    let cmdNEvents = SystemActions.makeEvents(cmdN, source: source)
    check(cmdNEvents?[1].flags.contains(.maskCommand) == true && cmdNEvents?[1].flags.contains(.maskNumericPad) == false, "⌘N 事件 flags")

    // ⌃⌘Q：多修饰键按 ⌃ ⌘ 顺序按下、逆序抬起，且标志逐步累积/释放
    let lock = SystemActions.chordPlan(keyCode: SystemActions.Key.q, flags: [.maskCommand, .maskControl])
    eq(lock.map(\.keyCode), [59, 55, 12, 12, 55, 59], "⌃⌘Q 序列")
    eq(lock.map(\.isDown), [true, true, true, false, false, false], "⌃⌘Q 按下/抬起")
    eq(lock[0].flags, .maskControl, "⌃ 按下时只有 ⌃")
    eq(lock[1].flags, [.maskControl, .maskCommand], "⌘ 按下时 ⌃⌘")
    eq(lock[4].flags, .maskControl, "⌘ 抬起后剩 ⌃")
    eq(lock[5].flags, [], "全部抬起")
    eq(lock.map(\.delayAfter), [0.05, 0.05, 0.10, 0.05, 0.05, 0], "⌃⌘Q 时序")

    // 无修饰键
    let bare = SystemActions.chordPlan(keyCode: 36, flags: [])
    eq(bare.map(\.isDown), [true, false], "无修饰键：只有按下/抬起")
    eq(bare.map(\.delayAfter), [0.10, 0], "无修饰键时序")

    eq(SystemActions.nativeFlags(for: 125), [.maskNumericPad, .maskSecondaryFn], "↓ 原生分类位")
    eq(SystemActions.nativeFlags(for: 122), .maskSecondaryFn, "F1 原生 Fn 位")
    eq(SystemActions.nativeFlags(for: 45), [], "字母键无原生分类位")
    eq(SystemActions.modifierSymbols([.maskControl, .maskCommand]), "⌃⌘", "修饰键符号")
    check(SystemActions.ChordOutcome.modifiersHeld(.maskShift).message.contains("⇧"), "修饰键被按住的提示")
}

// MARK: - 7. 桌面（Spaces）计算（伪造 CGSCopyManagedDisplaySpaces 结果）

do {
    func space(_ id: UInt64, _ type: Int) -> NSDictionary { ["ManagedSpaceID": NSNumber(value: id), "id64": NSNumber(value: id), "type": NSNumber(value: type)] }
    let display: NSDictionary = [
        "Display Identifier": "Main",
        "Current Space": space(3, 0),
        "Spaces": [space(3, 0), space(809, 4), space(12, 0), space(15, 0)],
    ]
    let l1 = SystemActions.parseSpaces([display], activeSpace: 3)
    eq(l1?.ids, [3, 809, 12, 15], "空间列表（含全屏空间）")
    eq(l1?.currentIndex, 0, "当前空间下标")
    eq(l1?.desktopCount, 3, "普通桌面数（type 0）")
    eq(l1?.currentDesktopNumber, 1, "当前是桌面 1")
    eq(l1?.steps(toDesktop: 3), 3, "桌面 1 → 桌面 3 需要右移 3 次（跨过全屏空间）")
    eq(l1?.steps(toDesktop: 2), 2, "桌面 1 → 桌面 2")
    check(l1?.steps(toDesktop: 4) == nil && l1?.steps(toDesktop: 0) == nil, "不存在的桌面 → nil")

    let l2 = SystemActions.parseSpaces([display], activeSpace: 12)
    eq(l2?.currentDesktopNumber, 2, "当前是桌面 2")
    eq(l2?.steps(toDesktop: 1), -2, "桌面 2 → 桌面 1 需要左移 2 次")

    let l3 = SystemActions.parseSpaces([display], activeSpace: 809)
    check(l3?.currentIndex == 1 && l3?.currentDesktopNumber == nil, "处于全屏空间时没有桌面序号")

    let second: NSDictionary = ["Current Space": space(20, 0), "Spaces": [space(20, 0), space(21, 0)]]
    let l4 = SystemActions.parseSpaces([display, second], activeSpace: 21)
    check(l4?.ids == [20, 21] && l4?.currentIndex == 1, "多显示器：选包含活动空间的显示器")

    let l5 = SystemActions.parseSpaces([display], activeSpace: 9999)
    eq(l5?.currentIndex, 0, "活动空间不在列表里 → 用 Current Space")
    check(SystemActions.parseSpaces(nil, activeSpace: 3) == nil && SystemActions.parseSpaces([], activeSpace: 3) == nil, "空数据 → nil")
}

// MARK: - 8. 执行器纯逻辑

do {
    let tpl = "https://www.google.com/search?q=%@"
    eq(CommandExecutor.searchURL(template: tpl, query: " 天气 北京 ")?.absoluteString,
       "https://www.google.com/search?q=%E5%A4%A9%E6%B0%94%20%E5%8C%97%E4%BA%AC", "搜索：中文与空格编码")
    eq(CommandExecutor.searchURL(template: tpl, query: "a&b=c+d?#")?.absoluteString,
       "https://www.google.com/search?q=a%26b%3Dc%2Bd%3F%23", "搜索：特殊字符编码")
    check(CommandExecutor.searchURL(template: tpl, query: "   ") == nil, "搜索：空关键词 → nil")
    eq(CommandExecutor.searchURL(template: "https://www.bing.com/search?q=", query: "swift")?.absoluteString,
       "https://www.bing.com/search?q=swift", "搜索：模板没有 %@ 时追加")

    let m0 = CommandExecutor.merge([])
    check(!m0.success && m0.message == "没有可以执行的指令", "合并：空")
    let m1 = CommandExecutor.merge([.ok("已打开「微信」")])
    check(m1.success && m1.message == "已打开「微信」", "合并：单条原样返回")
    let m2 = CommandExecutor.merge([.ok("已打开「微信」"), .ok("已将「微信」靠左")])
    check(m2.success && m2.message == "已打开「微信」；已将「微信」靠左", "合并：两条成功")
    let m3 = CommandExecutor.merge([.ok("已静音"), .fail("没有找到应用 xx")], skipped: 1)
    check(!m3.success && m3.message == "已静音；没有找到应用 xx；后面 1 条指令没有执行", "合并：中途失败")
}

// MARK: - 8b. 全屏窗口的标题栏（鼠标移到屏幕顶上时系统另开的那条窗口）

do {
    let scr = R(0, 0, 1512, 982), scr2 = R(-412, 982, 2304, 1296)
    let full = scr, below = R(0, 69, 1512, 913)   // 自动隐藏菜单栏 / 始终显示菜单栏（让出刘海和标题栏）
    check(HeaderWindowInfo.isFullScreenWindow(full, on: scr), "全屏窗口：和屏幕一样大")
    check(HeaderWindowInfo.isFullScreenWindow(below, on: scr), "全屏窗口：顶上让出菜单栏和标题栏")
    check(!HeaderWindowInfo.isFullScreenWindow(R(0, 33, 1512, 870), on: scr), "不是全屏窗口：没到屏幕底")
    check(!HeaderWindowInfo.isFullScreenWindow(R(0, 400, 1512, 582), on: scr), "不是全屏窗口：顶上空太多")
    check(HeaderWindowInfo.isFullScreenTitleBar(R(0, 0, 1512, 52), of: full, on: scr), "全屏标题栏：贴屏幕顶、和屏幕一样宽")
    check(HeaderWindowInfo.isFullScreenTitleBar(R(0, 24, 1512, 28), of: full, on: scr), "全屏标题栏：在菜单栏下面")
    check(HeaderWindowInfo.isFullScreenTitleBar(R(0, 33, 1512, 68), of: below, on: scr), "全屏标题栏：始终显示菜单栏，压着全屏窗口顶")
    check(HeaderWindowInfo.isFullScreenTitleBar(R(-412, 982, 2304, 70), of: scr2, on: scr2), "全屏标题栏：另一块屏幕")
    check(!HeaderWindowInfo.isFullScreenTitleBar(R(0, 0, 900, 52), of: full, on: scr), "不是：没有屏幕宽")
    check(!HeaderWindowInfo.isFullScreenTitleBar(R(0, 300, 1512, 52), of: full, on: scr), "不是：不在屏幕顶")
    check(!HeaderWindowInfo.isFullScreenTitleBar(R(0, 0, 1512, 600), of: full, on: scr), "不是：太高，是普通窗口")
    check(!HeaderWindowInfo.isFullScreenTitleBar(R(0, 0, 1512, 30), of: R(0, 100, 1512, 882), on: scr), "不是：和窗口之间隔着空")
}

// MARK: - 9. AppleScript 只编译不执行

do {
    let volumeActions: [SystemAction] = [.volumeUp, .volumeDown, .mute, .unmute, .setVolume(50), .setVolume(0), .setVolume(150)]
    for a in volumeActions {
        guard let src = SystemActions.volumeScript(for: a) else { check(false, "\(a.title) 有脚本"); continue }
        var err: NSDictionary?
        let ok = NSAppleScript(source: src)?.compileAndReturnError(&err) ?? false
        check(ok, "音量脚本可编译：\(a.title) \(err.map { "\($0)" } ?? "")")
    }
    check(SystemActions.volumeScript(for: .setVolume(150))!.contains("output volume 100"), "音量上限 100")
    check(SystemActions.volumeScript(for: .setVolume(-5))!.contains("output volume 0"), "音量下限 0")
    check(SystemActions.volumeScript(for: .lockScreen) == nil, "非音量动作无脚本")
    eq(SystemActions.darkModeScriptLines(true)[2], "set dark mode to true", "深色脚本")
    eq(SystemActions.darkModeScriptLines(nil)[2], "set dark mode to not dark mode", "切换脚本")
    check(SystemActions.precheck(.space(0))?.success == false, "桌面编号 0 → 预检查失败")
}

// 说完一句指令，目标窗口的蓝框怎么办
do {
    let effect = CommandHighlight.highlightEffect
    let app = AppEntry(displayName: "测试", bundleURL: URL(fileURLWithPath: "/tmp/测试.app"), bundleID: nil, names: ["测试"])
    eq(effect([]), .keep, "没有动窗口：不动")
    eq(effect([.system(.mute), .webSearch("天气")]), .keep, "系统动作：不动")
    eq(effect([.window(.leftHalf, app: nil)]), .follow, "挪窗口：跟过去")
    for a in [WindowAction.close, .minimize, .hideApp, .quitApp, .toggleFullScreen, .newTab, .reload] {
        eq(effect([.window(a, app: nil)]), .hide, "\(a.title)：马上收起")
    }
    eq(effect([.window(.leftHalf, app: app)]), .hide, "动的是别的应用：收起")
    eq(effect([.window(.leftHalf, app: nil), .openApp(app)]), .hide, "连着几句里有要收起的：收起")
}

print("\n通过 \(passed) 项，失败 \(failed) 项")
exit(failed == 0 ? 0 : 1)
