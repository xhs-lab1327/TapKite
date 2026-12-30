// VoiceTypingTests — 输入框语音输入的纯逻辑测试
// ⚠️ 只做纯计算：不向任何应用输入文字、不发送键盘事件、不读写系统通用剪贴板（只用独立命名的 NSPasteboard）。
import Cocoa

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("❌ 失败：\(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("❌ 失败：\(name)（第 \(line) 行）\n   实际：\(a)\n   期望：\(b)") }
}

func R(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

// MARK: - 1. 麦克风按钮定位

let d = MicBubble.diameter
let mainVisible = R(0, 33, 1440, 867)          // 主屏可用区（去掉菜单栏）
let extVisible = R(-1920, -200, 1920, 1055)    // 左侧外接屏（负坐标）

// 普通单行输入框：右侧内缘 4pt、垂直居中
eq(MicBubble.bubbleFrame(for: R(100, 100, 300, 24), screen: mainVisible), R(370, 99, d, d), "普通输入框：右内缘、垂直居中")
// 高 30pt 的搜索框
eq(MicBubble.bubbleFrame(for: R(200, 300, 400, 30), screen: mainVisible), R(570, 302, d, d), "30pt 搜索框")
// 控件矮（< 18pt）：放到右外侧 6pt
eq(MicBubble.bubbleFrame(for: R(100, 100, 300, 16), screen: mainVisible), R(406, 95, d, d), "矮控件：右外侧")
// 控件窄（< 120pt）：放到右外侧
eq(MicBubble.bubbleFrame(for: R(100, 100, 100, 24), screen: mainVisible), R(206, 99, d, d), "窄控件：右外侧")
// 刚好 120 宽、18 高：仍在内侧
eq(MicBubble.bubbleFrame(for: R(100, 100, 120, 18), screen: mainVisible), R(190, 96, d, d), "边界 120×18：内侧")
// 多行文本区域：右下角内缩 8pt
eq(MicBubble.bubbleFrame(for: R(100, 100, 500, 300), screen: mainVisible), R(566, 366, d, d), "多行文本区：右下角")
// 窄控件贴屏幕右边缘：右外侧放不下 → 回到控件内缘
eq(MicBubble.bubbleFrame(for: R(1340, 100, 98, 24), screen: mainVisible), R(1408, 99, d, d), "窄控件贴右边缘：回内缘")
// 极小控件贴右边缘：内侧也放不下 → 左外侧
eq(MicBubble.bubbleFrame(for: R(1405, 100, 30, 16), screen: mainVisible), R(1373, 95, d, d), "极小控件贴右边缘：左外侧")
// 控件伸出屏幕右边：夹回屏幕内
eq(MicBubble.bubbleFrame(for: R(1300, 100, 400, 24), screen: mainVisible), R(1412, 99, d, d), "伸出右边缘：夹回屏幕")
// 控件贴着菜单栏（顶边被可用区挡住）：向下夹到可用区
eq(MicBubble.bubbleFrame(for: R(100, 10, 300, 24), screen: mainVisible), R(370, 35, d, d), "贴顶：夹到可用区")
// 贴底（程序坞上方）
eq(MicBubble.bubbleFrame(for: R(100, 890, 300, 24), screen: mainVisible), R(370, 872, d, d), "贴底：夹到可用区")
// 外接屏负坐标
eq(MicBubble.bubbleFrame(for: R(-500, 0, 300, 24), screen: extVisible), R(-230, -1, d, d), "外接屏负坐标")
// 没有屏幕信息：不夹取
eq(MicBubble.bubbleFrame(for: R(100, 100, 300, 24), screen: .null), R(370, 99, d, d), "无屏幕：不夹取")
// 非标准化矩形（负宽高）
eq(MicBubble.bubbleFrame(for: R(400, 124, -300, -24), screen: mainVisible), R(370, 99, d, d), "负宽高矩形先标准化")

// 性质：随机控件 → 结果尺寸固定、整数、落在可用区内
var rng = SystemRandomNumberGenerator()
var allInside = true, allIntegral = true, allSized = true
for _ in 0..<2000 {
    let w = CGFloat.random(in: 4...900, using: &rng), h = CGFloat.random(in: 4...500, using: &rng)
    let f = R(CGFloat.random(in: -100...1500, using: &rng), CGFloat.random(in: -50...950, using: &rng), w, h)
    let b = MicBubble.bubbleFrame(for: f, screen: mainVisible)
    if !mainVisible.contains(b) { allInside = false }
    if b.minX != b.minX.rounded() || b.minY != b.minY.rounded() { allIntegral = false }
    if b.width != d || b.height != d { allSized = false }
}
check(allInside, "随机控件：按钮始终在屏幕可用区内")
check(allIntegral, "随机控件：坐标为整数")
check(allSized, "随机控件：尺寸固定")

// 普通输入框：按钮完全在控件内部、垂直居中
for f in [R(50, 60, 200, 22), R(300, 400, 640, 36), R(10, 500, 121, 19)] {
    let b = MicBubble.bubbleFrame(for: f, screen: mainVisible)
    check(b.maxX <= f.maxX - MicBubble.innerInset + 0.5 && b.minX >= f.minX, "内侧放置：水平在控件内 \(f)")
    check(abs(b.midY - f.midY) <= 0.5, "内侧放置：垂直居中 \(f)")
}

// MARK: - 2. 文本分段

func assertChunks(_ text: String, _ name: String, line: Int = #line) {
    let cs = TextInserter.chunks(text)
    eq(cs.joined(), text, "\(name)：拼回原文", line: line)
    check(cs.allSatisfy { $0.utf16.count <= 16 && !$0.isEmpty }, "\(name)：每段 1…16 个 UTF-16 单元", line: line)
    // 没有在代理对中间切开（切开会产生替换字符，UTF-16 总长度或标量序列随之改变）
    eq(cs.reduce(0) { $0 + $1.utf16.count }, text.utf16.count, "\(name)：UTF-16 总长度守恒", line: line)
    eq(cs.flatMap { Array($0.unicodeScalars) }, Array(text.unicodeScalars), "\(name)：标量序列不变", line: line)
    // 字素簇都 ≤ 16 时：不拆字素簇（各段字符数之和 = 原文字符数）
    if text.allSatisfy({ $0.utf16.count <= 16 }) {
        eq(cs.reduce(0) { $0 + $1.count }, text.count, "\(name)：不拆字素簇", line: line)
    }
}

eq(TextInserter.chunks(""), [], "空串")
eq(TextInserter.chunks(String(repeating: "a", count: 40)).map { $0.utf16.count }, [16, 16, 8], "ASCII 40 → 16/16/8")
eq(TextInserter.chunks(String(repeating: "中", count: 16)).count, 1, "16 个汉字一段")
eq(TextInserter.chunks(String(repeating: "中", count: 17)).map { $0.count }, [16, 1], "17 个汉字 → 16 + 1")
eq(TextInserter.chunks(String(repeating: "😀", count: 10)).map { $0.count }, [8, 2], "emoji（代理对）每段 8 个")
// 15 个 ASCII + 1 个 emoji：emoji 不能被拆到两段
eq(TextInserter.chunks(String(repeating: "x", count: 15) + "😀").map { $0.utf16.count }, [15, 2], "emoji 不跨段")

let family = "👨‍👩‍👧‍👦"   // ZWJ 序列，11 个 UTF-16 单元
check(family.utf16.count == 11, "家庭 emoji 为 11 单元")
eq(TextInserter.chunks(family + family).map { $0 }, [family, family], "ZWJ 序列整体不拆")
let flags = "🇨🇳🇯🇵🇺🇸🇫🇷🇩🇪"   // 每面旗 4 单元
eq(TextInserter.chunks(flags), ["🇨🇳🇯🇵🇺🇸🇫🇷", "🇩🇪"], "国旗按对切分")
let combining = String(repeating: "e\u{301}", count: 10)   // 组合字符：每个字素 2 单元
eq(TextInserter.chunks(combining).map { $0.count }, [8, 2], "组合字符不拆")
let skin = String(repeating: "👍🏽", count: 5)   // 肤色修饰：4 单元
eq(TextInserter.chunks(skin).map { $0.count }, [4, 1], "肤色修饰 emoji 不拆")

assertChunks("今天天气不错，我们去公园散步吧！顺便买点水果🍎🍌，晚上回来做饭。", "中文 + emoji 混合")
assertChunks("Hello，世界 🌍! e\u{301}a\u{308} 👨‍👩‍👧‍👦 🇨🇳 OK", "多语种混合")
assertChunks(String(repeating: "𠀀", count: 9), "扩展 B 区汉字（代理对）")
// 超长字素簇（a + 20 个组合符）：按标量拆，但仍不产生孤立代理项
let zalgo = "a" + String(repeating: "\u{0301}", count: 20)
let zc = TextInserter.chunks(zalgo)
eq(zc.joined(), zalgo, "超长字素簇：拼回原文")
check(zc.allSatisfy { $0.utf16.count <= 16 }, "超长字素簇：每段 ≤ 16")
let zalgoEmoji = "😀" + String(repeating: "\u{1F3FB}", count: 9)  // 全是代理对的超长序列
let zec = TextInserter.chunks(zalgoEmoji)
eq(zec.joined(), zalgoEmoji, "超长代理对序列：拼回原文")
check(zec.allSatisfy { $0.utf16.count <= 16 && $0.utf16.count % 2 == 0 }, "超长代理对序列：不拆代理对")
// 自定义上限
eq(TextInserter.chunks("abcdef", maxUTF16: 4), ["abcd", "ef"], "自定义上限 4")

// 键入用文本清洗
eq(TextInserter.typingSafe("第一行\n第二行\r\n第三行\t结束"), "第一行 第二行 第三行 结束", "换行 / 制表 → 空格")
eq(TextInserter.typingSafe("a\u{8}b\u{1B}c\u{7F}d"), "abcd", "去掉退格 / Esc / DEL")
eq(TextInserter.typingSafe("你好 👋🏽"), "你好 👋🏽", "普通文本不变")
eq(TextInserter.prepare("  \n 你好。 \n"), "你好。", "首尾空白")

// MARK: - 3. ⌘V 按键序列

let plan = TextInserter.pastePlan(vKeyCode: 9)
eq(plan.map { $0.keyCode }, [55, 9, 9, 55], "⌘V：键码顺序")
eq(plan.map { $0.down }, [true, true, false, false], "⌘V：按下 / 抬起顺序")
eq(plan.map { $0.flags }, [.maskCommand, .maskCommand, .maskCommand, []], "⌘V：修饰位（⌘ 抬起时清零）")
eq(plan.map { $0.delayAfter }, [0.05, 0.10, 0.05, 0], "⌘V：间隔与 SystemActions.chordPlan 一致")
eq(TextInserter.pastePlan(vKeyCode: 47).map { $0.keyCode }, [55, 47, 47, 55], "⌘V：非 ANSI 布局键码")

// MARK: - 4. AX 插入验证逻辑

typealias TS = TextInserter.TextState
eq(TextInserter.compare(TS(value: "ab", count: 2), TS(value: "a你b", count: 3), expectedDelta: 1), .changed, "文本变化")
eq(TextInserter.compare(TS(value: "ab", count: 2), TS(value: "ab", count: 2), expectedDelta: 1), .unchanged, "文本未变")
eq(TextInserter.compare(TS(value: nil, count: 2), TS(value: nil, count: 5), expectedDelta: 3), .changed, "只有字数：变化")
eq(TextInserter.compare(TS(value: nil, count: 2), TS(value: nil, count: 2), expectedDelta: 3), .unchanged, "只有字数：未变")
eq(TextInserter.compare(TS(value: nil, count: 5), TS(value: nil, count: 5), expectedDelta: 0), .unknown, "等长替换选区：无法判断")
eq(TextInserter.compare(TS(), TS(), expectedDelta: 3), .unknown, "读不到：无法判断")

// MARK: - 5. 角色判定表

typealias T = TextTraits
let roleCases: [(TextTraits, TextInputKind, String)] = [
    (T(role: "AXTextField", valueSettable: true, selectedTextSettable: true), .editable, "原生单行输入框"),
    (T(role: "AXTextField", subrole: "AXSecureTextField", valueSettable: true), .secure, "密码框"),
    (T(role: "AXSecureTextField"), .secure, "密码框（作为角色）"),
    (T(role: "AXTextField", subrole: "AXSearchField"), .editable, "搜索框（未回答可设置查询 → 宽松）"),
    (T(role: "AXSearchField", valueSettable: true), .editable, "搜索框角色"),
    (T(role: "AXTextArea", valueSettable: true), .editable, "多行文本"),
    (T(role: "AXTextArea", valueSettable: false, selectedTextSettable: false), .readOnly, "只读文本视图"),
    (T(role: "AXTextArea", valueSettable: false, selectedTextSettable: false, bundleID: "com.apple.Terminal"), .editable, "终端"),
    (T(role: "AXTextArea", valueSettable: false, selectedTextSettable: false, bundleID: "com.googlecode.iterm2"), .editable, "iTerm2"),
    (T(role: "AXTextField", valueSettable: false, selectedTextSettable: false), .readOnly, "只读输入框（网页 readonly）"),
    (T(role: "AXTextField", valueSettable: true, enabled: false), .notText, "禁用的输入框"),
    (T(role: "AXComboBox", valueSettable: true), .editable, "可编辑组合框"),
    (T(role: "AXComboBox", valueSettable: false, selectedTextSettable: false), .readOnly, "不可编辑组合框"),
    (T(role: "AXStaticText", editable: true), .editable, "contenteditable 内文本"),
    (T(role: "AXGroup", editable: true), .editable, "contenteditable 根"),
    (T(role: "AXWebArea", editable: true), .editable, "designMode 文档"),
    (T(role: "AXGroup", selectedTextSettable: true), .editable, "自定义文本视图（AXSelectedText 可设置）"),
    (T(role: "AXGroup", valueSettable: true), .notText, "原生分组 AXValue 可设置：不算"),
    (T(role: "AXGroup", valueSettable: true, isWebContent: true), .editable, "网页元素 AXValue 可设置"),
    (T(role: "AXStaticText", valueSettable: false, selectedTextSettable: false), .notText, "普通标签"),
    (T(role: "AXSlider", valueSettable: true), .notText, "滑块"),
    (T(role: "AXCheckBox", valueSettable: true), .notText, "复选框"),
    (T(role: "AXRadioGroup", valueSettable: true), .notText, "分段控件"),
    (T(role: "AXIncrementor", valueSettable: true), .notText, "步进器"),
    (T(role: "AXPopUpButton", valueSettable: true), .notText, "弹出菜单"),
    (T(role: "AXTabGroup", valueSettable: true), .notText, "标签组"),
    (T(role: "AXDateField", valueSettable: true, selectedTextSettable: true), .notText, "日期选择"),
    (T(role: "AXButton", editable: true), .notText, "按钮（即使 AXEditable）"),
    (T(role: "AXWindow"), .notText, "窗口"),
    (T(role: nil), .notText, "没有角色"),
    (T(role: ""), .notText, "空角色"),
]
for (traits, expected, name) in roleCases {
    eq(TextInputProbe.classify(traits), expected, "角色判定：\(name)")
}
check(TextInputProbe.textRoles.isDisjoint(with: TextInputProbe.nonTextRoles), "文本角色与非文本角色不重叠")

// MARK: - 6. 可见区域裁剪

eq(TextInputProbe.clip(R(0, 0, 300, 2000), by: [R(0, 100, 400, 300), R(-10, 0, 500, 800)]), R(0, 100, 300, 300), "滚动区域裁剪多行文本")
check(TextInputProbe.clip(R(0, 0, 100, 20), by: [R(200, 200, 50, 50)]).isNull, "完全滚出可见区 → 空")
eq(TextInputProbe.clip(R(10, 10, 100, 20), by: []), R(10, 10, 100, 20), "无祖先不裁剪")
eq(TextInputProbe.clip(R(10, 10, 100, 20), by: [.null, R(0, 0, 0, 0)]), R(10, 10, 100, 20), "忽略无效裁剪框")
check(TextInputProbe.isUsable(R(0, 0, 100, 20)), "可用区域")
check(!TextInputProbe.isUsable(R(0, 0, 1, 20)), "1pt 宽的隐藏输入框不可用")
check(!TextInputProbe.isUsable(.null), "空区域不可用")

// MARK: - 7. 焦点回调判定

func focus(_ el: AXUIElement, _ f: CGRect, pid: pid_t = getpid()) -> TextFocus {
    TextFocus(element: el, pid: pid, bundleID: nil, frame: f, role: "AXTextField", subrole: nil, isWebContent: false,
              elementFrame: f, selection: nil, window: nil, windowLevel: 0, clipElements: [])
}
let elA = AXUIElementCreateApplication(getpid())
let elA2 = AXUIElementCreateApplication(getpid())
let elB = AXUIElementCreateApplication(1)
let fa = focus(elA, R(10, 10, 200, 24))
check(fa.isSameElement(as: focus(elA2, R(0, 0, 1, 1))), "同一元素（不同 AXUIElement 实例）")
check(!fa.isSameElement(as: focus(elB, R(10, 10, 200, 24))), "不同元素")
check(!fa.isSameElement(as: nil), "与 nil 比较")
check(!FocusTracker.shouldEmit(old: nil, new: nil), "nil → nil 不回调")
check(FocusTracker.shouldEmit(old: nil, new: fa), "出现 → 回调")
check(FocusTracker.shouldEmit(old: fa, new: nil), "消失 → 回调")
check(!FocusTracker.shouldEmit(old: fa, new: focus(elA2, R(10.3, 10, 200, 24))), "抖动 < 0.5pt 不回调")
check(FocusTracker.shouldEmit(old: fa, new: focus(elA, R(10, 40, 200, 24))), "移动 → 回调")
check(FocusTracker.shouldEmit(old: fa, new: focus(elA, R(10, 10, 260, 24))), "改变大小 → 回调")
check(FocusTracker.shouldEmit(old: fa, new: focus(elB, R(10, 10, 200, 24))), "换控件 → 回调")

// MARK: - 7b. 手指下的文字是否在选区里（读不到选区范围时的判断）

let selected = "What the logs showed: on every switch.\n\nWhy: after a week switch, the day pages are matched by date.\n\nFix: always jump."
check(TextInputProbe.overlaps("Why: after a week switch, the day pages are matched by date.", selected), "手指下的一段在多段选区里")
check(TextInputProbe.overlaps("Why:  after a week\nswitch, the day pages are matched by date.", selected), "忽略空白和换行")
check(TextInputProbe.overlaps("Why: after a week switch, the day pages are matched by date. [图片：截图]", selected), "两头多出一点：中间一截在选区里")
check(TextInputProbe.overlaps("翻译成英文：这一整段话都在这里", "这一整段"), "选中的是手指下那段里的几个字")
check(!TextInputProbe.overlaps("Package with the fix is ready for download here.", selected), "手指下是选区外的另一段")
check(!TextInputProbe.overlaps("", selected), "手指下没有文字")
check(!TextInputProbe.overlaps("一段话", "段"), "选区只有一个字不算")

// MARK: - 7c. 长文本里按下处那一段和前后文

let doc = "第一段。\n第二段，手指在这里。\n第三段。"
let sp = TextInputProbe.splitParagraph(doc, at: 8)
eq(sp.before, "第一段。\n", "前文：按下处之前的段落")
eq(sp.paragraph, "第二段，手指在这里。\n", "按下处所在的那一段")
eq(sp.after, "第三段。", "后文：按下处之后的段落")
let first = TextInputProbe.splitParagraph(doc, at: 0)
check(first.before.isEmpty && first.paragraph == "第一段。\n", "按在开头：没有前文")
let last = TextInputProbe.splitParagraph(doc, at: (doc as NSString).length)
check(last.paragraph == "第三段。" && last.after.isEmpty, "按在结尾（offset 等于长度）：最后一段，没有后文")
check(TextInputProbe.splitParagraph(doc, at: 999).paragraph == "第三段。", "offset 越界夹回结尾")
let long = String(repeating: "长", count: 2000)
let lp = TextInputProbe.splitParagraph(long, at: 1000)
eq(lp.paragraph.count, 800, "段落太长：只取按下处前后各 400 字")
eq(lp.before.count + lp.paragraph.count + lp.after.count, 2000, "拆开后一个字不少")
check(TextInputProbe.splitParagraph("", at: 0) == ("", "", ""), "空文本")

// MARK: - 7d. 终端画面取哪一截、AI 场景怎么写给模型看

eq(AppContextRules.text("  \n 有字 \t"), "有字", "去掉首尾空白")
check(AppContextRules.text(" \n\t ") == nil && AppContextRules.text(nil) == nil, "只有空白当作没有")
eq(AppContextRules.lastLines("一\r\n二\n  \n\n"), "一\n二", "终端画面：换行统一、末尾的空行去掉，中间的留着")
eq(AppContextRules.lastLines("一\n\n二"), "一\n\n二", "终端画面：中间的空行留着")
check(AppContextRules.lastLines("\n \n") == nil, "终端画面全是空行：当作没有")
eq(AppContextRules.lastLines((1...100).map(String.init).joined(separator: "\n"))?.components(separatedBy: "\n").first, "41", "终端画面：只要最后 60 行")
eq(AppContextRules.lastLines(String(repeating: "长", count: 5000))?.count, 4000, "终端画面：最多 4000 字")

do {
    var c = AppContext(app: "Safari", bundleID: "com.apple.Safari")
    eq(c.brief, "在「Safari」里", "简短场景：只有应用")
    eq(c.full, "应用：Safari（com.apple.Safari）", "完整场景：只有应用")
    c.windowTitle = "发布说明"
    c.windowID = 12
    c.pageTitle = "说明"
    c.url = "https://example.com"
    c.selection = "选中的一段"
    c.fingerOnSelection = true
    c.before = "前文"
    c.links = ["https://a.com", "https://b.com"]
    eq(c.brief, "在「Safari」里，窗口「发布说明」\n选中的文字：选中的一段", "简短场景：窗口和选中的字")
    eq(c.full, "应用：Safari（com.apple.Safari）\n窗口：「发布说明」，窗口号 12\n网页：「说明」 https://example.com\n"
        + "\n【选中的文字（手指按在选区上）】\n选中的一段\n\n【选区前面的内容（上下文）】\n前文\n链接：https://a.com\n链接：https://b.com", "完整场景：选区、前文、链接")
    check(!c.summary.contains("选中的一段") && c.summary.contains("选中 5 字（手指在选区上）") && c.summary.contains("前后文 2+0 字"), "日志里只写多长，不写内容")
    c.selection = nil
    c.fingerOnSelection = nil
    c.before = nil
    c.pointed = "图旁边的字"
    c.image = PointedImage(path: "/tmp/p.jpg", frame: R(100, 100, 200, 100), isImage: false, finger: CGPoint(x: 150, y: 175))
    check(c.full.contains("手指在截图里从左数约 25%、从上数约 75% 处") && c.full.contains("【图片周围的文字（不是图片里的内容）】\n图旁边的字"), "没有文字的一块画面：写明手指在截图的哪里")
    c.image = PointedImage(path: "/tmp/p.jpg", frame: R(100, 100, 200, 100), isImage: true, finger: CGPoint(x: 150, y: 175))
    check(c.full.contains("【手指按住的是一张图片】") && !c.full.contains("从左数"), "认得出是图片：不用写手指在哪")
}

// MARK: - 8. 剪贴板快照 / 恢复（独立命名剪贴板，不碰系统通用剪贴板）

let pbName = NSPasteboard.Name("app.tapkite.vt-tests.\(getpid())")
let pb = NSPasteboard(name: pbName)
let customType = NSPasteboard.PasteboardType("app.tapkite.test.custom")
let binary = Data((0..<4096).map { UInt8($0 % 251) })

func writeOriginal() {
    pb.clearContents()
    let i1 = NSPasteboardItem()
    i1.setString("原始文字 📋", forType: .string)
    i1.setData(Data("{\\rtf1 原始}".utf8), forType: .rtf)
    i1.setData(binary, forType: customType)
    let i2 = NSPasteboardItem()
    i2.setString("https://example.com/", forType: .URL)
    i2.setString("第二项", forType: .string)
    pb.writeObjects([i1, i2])
}

writeOriginal()
let snap = PasteboardSnapshot.capture(pb)
eq(snap.items.count, 2, "快照：条目数")
check(snap.items[0].contains { $0.type == customType && $0.data == binary }, "快照：自定义二进制类型")
check(snap.items[0].contains { $0.type == .rtf }, "快照：RTF")
check(snap.items[1].contains { $0.type == .URL }, "快照：第二项 URL")
check(snap.byteCount >= 4096, "快照：字节数")

pb.clearContents()
pb.setString("别的内容", forType: .string)
snap.restore(to: pb)
let again = PasteboardSnapshot.capture(pb)
eq(again, snap, "恢复后与原快照完全一致（全部条目、全部类型、原样数据）")
eq(pb.pasteboardItems?.first?.string(forType: .string), "原始文字 📋", "恢复后文字")
eq(pb.pasteboardItems?.last?.string(forType: .string), "第二项", "恢复后第二项")

// 空剪贴板快照 → 恢复为空
pb.clearContents()
let emptySnap = PasteboardSnapshot.capture(pb)
check(emptySnap.isEmpty, "空剪贴板快照")
pb.setString("临时", forType: .string)
emptySnap.restore(to: pb)
check((pb.pasteboardItems ?? []).isEmpty, "空快照恢复后剪贴板为空")

// ClipboardKeeper：临时写入 → 恢复原内容
writeOriginal()
let keeper = ClipboardKeeper(pasteboard: pb)
let t1 = keeper.writeTemporary("语音输入的文字")
eq(pb.string(forType: .string), "语音输入的文字", "临时写入")
check(pb.types?.contains(ClipboardKeeper.transientType) == true, "临时内容带 TransientType 标记")
check(pb.types?.contains(ClipboardKeeper.autoGeneratedType) == true, "临时内容带 AutoGeneratedType 标记")
check(keeper.hasPendingRestore, "有待恢复内容")
check(keeper.restore(token: t1), "恢复成功")
eq(PasteboardSnapshot.capture(pb), snap, "恢复为原内容")
check(!keeper.hasPendingRestore, "恢复后无待恢复内容")
check(!keeper.restore(token: t1), "重复恢复无效")

// 连续两次临时写入（第一次还没恢复）：旧令牌不恢复，新令牌恢复最初的原内容
writeOriginal()
let k1 = keeper.writeTemporary("第一句")
let k2 = keeper.writeTemporary("第二句")
check(!keeper.restore(token: k1), "旧令牌不恢复")
eq(pb.string(forType: .string), "第二句", "旧令牌不动剪贴板")
check(keeper.restore(token: k2), "新令牌恢复")
eq(PasteboardSnapshot.capture(pb), snap, "连续写入后恢复的是最初原内容（不是第一句）")

// 恢复前用户又复制了别的东西：不覆盖
writeOriginal()
let k3 = keeper.writeTemporary("语音")
pb.clearContents()
pb.setString("用户新复制的", forType: .string)
check(!keeper.restore(token: k3), "剪贴板被别人改过：不恢复")
eq(pb.string(forType: .string), "用户新复制的", "保留用户新复制的内容")
check(!keeper.hasPendingRestore, "放弃后无待恢复内容")

// 用户改过剪贴板之后再临时写入：以用户的新内容为原内容
let k4 = keeper.writeTemporary("再一句")
check(keeper.restore(token: k4), "再次恢复")
eq(pb.string(forType: .string), "用户新复制的", "原内容取自最新剪贴板")

// restoreNow
writeOriginal()
keeper.writeTemporary("马上恢复")
check(keeper.restoreNow(), "restoreNow 恢复")
eq(PasteboardSnapshot.capture(pb), snap, "restoreNow 恢复原内容")

pb.releaseGlobally()

// MARK: - 用哪个麦克风

do {
    let builtin = AudioInputDevice(id: 1, uid: "builtin", name: "内置", isBluetooth: false)
    let usb = AudioInputDevice(id: 2, uid: "usb", name: "USB", isBluetooth: false)
    let follow = AudioInputDevice.choose("", from: [builtin, usb], systemDefault: builtin)
    check(follow.device == builtin && follow.following, "没选麦克风：跟随系统")
    let picked = AudioInputDevice.choose("usb", from: [builtin, usb], systemDefault: builtin)
    check(picked.device == usb && !picked.following, "选了就用选中的")
    let gone = AudioInputDevice.choose("usb", from: [builtin], systemDefault: builtin)
    check(gone.device == builtin && gone.following, "选中的不在：退回系统默认")
    let none = AudioInputDevice.choose("usb", from: [], systemDefault: nil)
    check(none.device == nil && none.following, "一个麦克风都没有")
}

// MARK: - 语音会话里的几条判断（VoiceRules）

do {
    eq(VoiceRules.join("", " 再说话 "), "再说话", "前面没字：就是新说的")
    eq(VoiceRules.join("先打字", " \n"), "先打字", "没说话：原来的不变")
    eq(VoiceRules.join("先打字", "再说话"), "先打字再说话", "中文直接接上")
    eq(VoiceRules.join("send to", "Bob"), "send to Bob", "英文之间加空格")
    eq(VoiceRules.join("send to ", "Bob"), "send to Bob", "已经有空格就不再加")
    eq(VoiceRules.join("发给", "Bob"), "发给Bob", "中文后面接英文不加")
    let box = R(100, 100, 200, 40)
    eq(VoiceRules.clickPoint(CGPoint(x: 150, y: 120), in: box), CGPoint(x: 150, y: 120), "长按在框里：就点那里")
    eq(VoiceRules.clickPoint(CGPoint(x: 50, y: 200), in: box), CGPoint(x: 104, y: 137), "长按在留白里：点框里最近的位置")
    eq(VoiceRules.clickPoint(CGPoint(x: 0, y: 0), in: R(10, 10, 4, 2)), CGPoint(x: 12, y: 11), "框太小：点正中间")
    check(!VoiceRules.missedRelease(silent: true, idle: 8, dictation: false) && VoiceRules.missedRelease(silent: true, idle: 8.1, dictation: true),
          "一直没说话超过 8 秒：当作已松手")
    check(!VoiceRules.missedRelease(silent: false, idle: 2.5, dictation: false) && VoiceRules.missedRelease(silent: false, idle: 2.6, dictation: false),
          "说指令：2.5 秒没有新内容当作已松手")
    check(!VoiceRules.missedRelease(silent: false, idle: 4, dictation: true) && VoiceRules.missedRelease(silent: false, idle: 4.1, dictation: true),
          "语音输入：4 秒")
}

// MARK: - 结果

print("VoiceTypingTests：通过 \(passed)，失败 \(failed)")
exit(failed == 0 ? 0 : 1)
