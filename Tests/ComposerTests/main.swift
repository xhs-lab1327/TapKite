// ComposerTests — 字条（AI 手势之后打字的那张小条）的纯逻辑：去向列表和左边那一小块、带上的东西的标签、
// 交给 Agent 的话里「另外指的几处」和附件、没发的草稿留多久、连按两下修饰键、快捷键设置怎么解读
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AgentRouter.swift Sources/ComposerModel.swift Sources/CarryModel.swift \
//     Sources/ComposerCarry.swift Sources/ComposerLayout.swift Tests/ComposerTests/main.swift -o build/composer-tests && ./build/composer-tests
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}

func section(_ title: String, _ body: () -> Void) {
    print("▸ \(title)")
    body()
}

let now = Date(timeIntervalSince1970: 1_800_000_000)
func cand(_ id: String, _ topic: String, last: String = "", ago: TimeInterval, main: Bool = false, bundle: String? = nil) -> RouteCandidate {
    RouteCandidate(id: id, topic: topic, lastQuestion: last, appName: nil, bundleID: bundle, windowTitle: nil,
                   lastActive: now.addingTimeInterval(-ago), isMain: main)
}
let notes = cand("a", "整理这周的访谈记录", last: "把第三场的要点也加进去", ago: 40, bundle: "com.apple.Notes")
let script = cand("b", "查一下发布脚本为什么失败", last: "看看最后二十行日志", ago: 200)
let old = cand("c", "对比两款显示器", last: "哪个更适合写代码", ago: 3600)
let all = [script, old, notes]

section("去向列表") {
    let rows = ComposerDestinations.rows(candidates: all, running: ["b"], field: nil, preview: nil)
    eq(rows.map(\.id), ["auto", "new", "c:a", "c:b", "c:c"], "自动、新对话，然后是对话（新的在前；一小时前的也列，自己选不受 5 分钟限制）")
    eq(rows[0].title, "自动判断", "第一行是自动判断")
    eq(rows[0].detail, nil, "不在输入框上、还没有判断：自动那行没有小字")
    eq(rows[2].title, "整理这周的访谈记录", "对话行是它的主题")
    eq(rows[2].detail, "把第三场的要点也加进去", "小字是最后一问")
    eq(rows[2].bundleID, "com.apple.Notes", "带着那次长按的应用（画图标）")
    eq(rows[3].detail, "正在做 · 这句当插话", "正在做的对话：说清楚发过去算插话")

    let onField = ComposerDestinations.rows(candidates: all, field: "备忘录", preview: nil)
    eq(onField.map(\.id), ["auto", "new", "rewrite", "c:a", "c:b", "c:c"], "按着输入框：多一行改写，排在对话前面")
    eq(onField[2].detail, "备忘录的输入框", "改写那行说是哪个应用的输入框")
    eq(onField[0].detail, "发出时判断是改写还是提问", "按着输入框时自动要等发出才判断")
    eq(ComposerDestinations.rows(candidates: [], field: "", preview: nil)[2].detail, nil, "不知道是哪个应用：改写那行不写小字")

    let guessNew = AgentRouter.decide(utterance: "帮我查一下明天的天气", scene: nil, candidates: [], now: now)
    eq(ComposerDestinations.rows(candidates: all, field: nil, preview: guessNew)[0].detail, "现在会新开一个对话", "自动的小字：此刻会新开")
    let guessA = AgentRouter.picked(.continue("a"), utterance: "")
    eq(ComposerDestinations.rows(candidates: all, field: nil, preview: guessA)[0].detail, "现在会接着「整理这周的访谈记录」", "自动的小字：此刻会接着哪个")

    let pinned = cand("m", "主会话", last: "今天的安排", ago: 7200, main: true)
    let withMain = ComposerDestinations.rows(candidates: all + [pinned], field: nil, preview: nil)
    eq(withMain[2].id, "c:m", "锁定的主会话排在对话的第一个")
    eq(withMain[2].detail, "主会话 · 今天的安排", "主会话那行标出来")

    let many = (0..<10).map { cand("x\($0)", "对话 \($0)", ago: Double($0) * 10) }
    eq(ComposerDestinations.rows(candidates: many, field: nil, preview: nil).count, 2 + ComposerDestinations.maxConversations, "对话最多列 6 个")
    // 行尾的快捷键
    eq(rows.map(\.key), [nil, "⌘N", nil, nil, nil], "右上角没有对话：只有新对话那行写着 ⌘N")
    let keyed = ComposerDestinations.rows(candidates: all, field: nil, preview: nil, numbered: ["c", "a"])
    eq(keyed.map(\.id), ["auto", "new", "c:a", "c:b", "c:c"], "写上快捷键不改列表的先后")
    eq(keyed.map(\.key), [nil, "⌘N", "⌘2", nil, "⌘1"], "右上角那一排从左往右数到的对话写 ⌘1、⌘2…，不在那一排的不写")
    let ids = many.map(\.id)
    eq(ComposerDestinations.rows(candidates: many, field: nil, preview: nil, numbered: ids.reversed()).compactMap(\.key),
       ["⌘N", "⌘9", "⌘8", "⌘7", "⌘6", "⌘5"], "数字只数到 9：第 10 个没有快捷键")
    // 星标对话：关着的也能选；已经开着的不重复列
    let star1 = cand("s1", "写周末徒步的攻略", last: "把交通那段再压短一点", ago: 86400)
    let star2 = cand("s2", "读书笔记", ago: 172800)
    let withStars = ComposerDestinations.rows(candidates: all, starred: [star1, notes, star2], field: nil, preview: nil)
    eq(withStars.map(\.id), ["auto", "new", "c:a", "c:b", "c:c", "c:s1", "c:s2"], "星标对话排在开着的对话后面，开着的那个不重复")
    eq(withStars[5].detail, "星标 · 把交通那段再压短一点", "星标那行标出来，带最后一问")
    eq(withStars[6].detail, "星标", "没有最后一问的只写星标")
    eq(withStars[5].symbol, ComposerDestinations.starSymbol, "星标那行画星")
    eq(withStars[5].destination, .conversation("s1"), "选它就是接着这份对话")
    let manyStars = (0..<9).map { cand("z\($0)", "星标 \($0)", ago: Double($0)) }
    eq(ComposerDestinations.rows(candidates: [], starred: manyStars, field: nil, preview: nil).count, 2 + ComposerDestinations.maxStarred, "星标最多列 4 个")
    eq(ComposerDestinations.valid(.conversation("s1"), candidates: all + [star1], hasField: false), .conversation("s1"), "选了星标对话：还在就不变")
    eq(ComposerDestinations.valid(.conversation("s1"), candidates: all, hasField: false), .auto, "取消了星标、也没开着：退回自动")
    check(ComposerDestinations.token(.conversation("s1"), candidates: all + [star1], preview: nil).text == "写周末徒步的攻略", "选了星标对话：左边写它的主题")
    let blank = cand("e", "  ", ago: 1)
    eq(ComposerDestinations.rows(candidates: [blank], field: nil, preview: nil)[2].title, "对话", "没有主题的对话也有名字")
}

section("左边那一小块") {
    let auto = ComposerDestinations.token(.auto, candidates: all, preview: nil)
    eq(auto, ComposerToken(text: "自动", guess: nil, symbol: "sparkles", picked: false), "默认：自动，淡的")
    let guessA = AgentRouter.picked(.continue("a"), utterance: "")
    eq(ComposerDestinations.token(.auto, candidates: all, preview: guessA).guess, "整理这周的访…", "自动、判断会接着某个对话：后面跟它的主题（截到 6 个字）")
    let guessNew = AgentRouter.picked(.new, utterance: "")
    eq(ComposerDestinations.token(.auto, candidates: all, preview: guessNew).guess, nil, "自动、判断是新开：不多写")
    eq(ComposerDestinations.token(.new, candidates: all, preview: guessA), ComposerToken(text: "新对话", guess: nil, symbol: "plus.bubble", picked: true),
       "选了新对话：实心，不显示自动的判断")
    eq(ComposerDestinations.token(.rewrite, candidates: all, preview: nil).text, "改写", "选了改写")
    let picked = ComposerDestinations.token(.conversation("b"), candidates: all, preview: nil)
    check(picked.picked && picked.text == "查一下发布脚本为…", "选了对话：它的主题（截到 8 个字）")
    eq(ComposerDestinations.token(.conversation("gone"), candidates: all, preview: nil).text, "自动", "选的对话不在了：显示自动")
}

section("选的去向还在不在") {
    eq(ComposerDestinations.valid(.conversation("a"), candidates: all, hasField: false), .conversation("a"), "对话还在：不变")
    eq(ComposerDestinations.valid(.conversation("gone"), candidates: all, hasField: false), .auto, "对话关了：退回自动")
    eq(ComposerDestinations.valid(.rewrite, candidates: all, hasField: true), .rewrite, "还按着输入框：改写不变")
    eq(ComposerDestinations.valid(.rewrite, candidates: all, hasField: false), .auto, "输入框那个标签去掉了：改写退回自动")
    eq(ComposerDestinations.valid(.new, candidates: [], hasField: false), .new, "新对话总是行")
    let rows = ComposerDestinations.rows(candidates: all, field: nil, preview: nil)
    eq(ComposerDestinations.step(rows, from: 0, by: 1), 1, "Tab：往下一行")
    eq(ComposerDestinations.step(rows, from: rows.count - 1, by: 1), 0, "到底绕回第一行")
    eq(ComposerDestinations.step(rows, from: 0, by: -1), rows.count - 1, "⇧Tab：从第一行绕到最后一行")
    eq(ComposerDestinations.step([], from: 3, by: 1), 0, "空列表不越界")
}

section("自己选的去向：不判断，话不动") {
    let d = AgentRouter.picked(.continue("a"), utterance: "  新开一个 帮我看看这个  ")
    eq(d.continueID, "a", "接着选的那个对话")
    eq(d.utterance, "新开一个 帮我看看这个", "「新开一个」这时只是话的一部分，不去掉")
    eq(d.label, "你选的 · 接着问", "卡片上标「你选的 · 接着问」")
    eq(d.reason, .picked, "原因是自己选的")
    check(!d.isUnsure && d.confidence == 1 && d.judge == .rule, "不算拿不准")
    let n = AgentRouter.picked(.new, utterance: "接着刚才的 再查一下")
    check(n.continueID == nil && n.label == nil && n.utterance == "接着刚才的 再查一下", "选了新对话：新开，话原样")
    eq(AgentRouter.carriedRow(d, scene: RouteScene(app: "Safari", bundleID: nil, windowTitle: "发布说明")), "你选的 · 接着问 · 带上了 Safari「发布说明」的内容",
       "过程块第一行照样写带上了哪里")
}

section("选去向的快捷键") {
    eq(ComposerDestinations.shortcut("n", numbered: []), .new, "⌘N：新对话（右上角有没有对话都行）")
    eq(ComposerDestinations.shortcut("1", numbered: ["c", "a"]), .conversation("c"), "⌘1：右上角那一排最左边的对话")
    eq(ComposerDestinations.shortcut("2", numbered: ["c", "a"]), .conversation("a"), "⌘2：从左往右数第二个")
    eq(ComposerDestinations.shortcut("3", numbered: ["c", "a"]), nil, "那个位置上没有对话：不选")
    eq(ComposerDestinations.shortcut("1", numbered: []), nil, "右上角没有对话：数字不选")
    eq(ComposerDestinations.shortcut("0", numbered: ["c"]), nil, "⌘0 不是")
    eq(ComposerDestinations.shortcut("v", numbered: ["c"]), nil, "别的键不是")
    let ten = (0..<10).map { "x\($0)" }
    eq(ComposerDestinations.shortcut("9", numbered: ten), .conversation("x8"), "最多数到 9")
    check(ComposerDestinations.isShortcut("n") && ComposerDestinations.isShortcut("1") && ComposerDestinations.isShortcut("9"), "n 和 1~9 是选去向的键")
    check(!ComposerDestinations.isShortcut("0") && !ComposerDestinations.isShortcut("v") && !ComposerDestinations.isShortcut("12")
          && !ComposerDestinations.isShortcut(""), "别的不是（⌘V、⌘0 照常）")
    eq(ComposerDestinations.numberKey(0), "⌘1", "第一个写成 ⌘1")
}

section("带上的东西：标签上的字") {
    eq(ComposerChips.title(ComposerSceneFacts(app: "Safari", selection: 120)), "Safari · 选中 120 字", "有选区：选中多少字")
    eq(ComposerChips.title(ComposerSceneFacts(app: "备忘录", selection: 30, field: 86)), "备忘录 · 输入框 86 字", "按着输入框：输入框优先")
    eq(ComposerChips.title(ComposerSceneFacts(app: "备忘录", field: 0)), "备忘录 · 输入框", "空的输入框")
    eq(ComposerChips.title(ComposerSceneFacts(app: "预览", pointed: 12, image: true)), "预览 · 一张图", "按着图片")
    eq(ComposerChips.title(ComposerSceneFacts(app: "Keynote", image: false)), "Keynote · 一块画面", "按着没有文字的画面")
    eq(ComposerChips.title(ComposerSceneFacts(app: "终端", terminal: true)), "终端 · 画面上的字", "终端")
    eq(ComposerChips.title(ComposerSceneFacts(app: "终端", terminal: true, terminalText: "$ ls\n a.txt  b.txt \n\n")), "终端 · 画面上的 13 字",
       "终端：只点了一下也写带了多少字（空白不算）")
    eq(ComposerChips.title(ComposerSceneFacts(app: "终端", terminal: true, terminalText: "  \n ")), "终端 · 画面上的字", "终端画面是空的：不写 0 字")
    eq(ComposerChips.title(ComposerSceneFacts(app: "终端", selection: 20, terminal: true, terminalText: "abc")), "终端 · 选中 20 字", "终端里选了字：写选中的")
    eq(ComposerChips.letters("a b\n\tc"), 3, "数字：空白不算")
    eq(ComposerChips.letters(" \n"), nil, "全是空白：没有")
    eq(ComposerChips.title(ComposerSceneFacts(app: "Safari", window: "发布说明", pointed: 45)), "Safari · 按住的 45 字", "手指下有字")
    eq(ComposerChips.title(ComposerSceneFacts(app: "访达", window: "下载")), "访达 · 窗口「下载」", "只有窗口：写明是窗口")
    eq(ComposerChips.title(ComposerSceneFacts(app: "Safari", window: "一个特别特别长的网页标题在这里")), "Safari · 窗口「一个特别特别长的网页…」", "窗口名太长截短（留 10 个字）")
    eq(ComposerChips.title(ComposerSceneFacts(app: "Claude", window: "claude")), "Claude", "窗口名就是应用名：不重复写")
    eq(ComposerChips.title(ComposerSceneFacts(app: "访达", selection: 0, pointed: 0)), "访达", "什么都没有：只写应用")
    eq(ComposerChips.title(path: "/tmp/a/shot-1.png", screenshot: true), "截图", "截的图叫截图")
    eq(ComposerChips.title(path: "/tmp/a/报告.pdf", screenshot: false), "报告.pdf", "文件写文件名")
    eq(ComposerChips.title(path: "/tmp/a/2026 年第四季度销售数据汇总（最终版）.xlsx", screenshot: false), "2026 年第四…）.xlsx", "文件名太长留头 8 个字、尾 6 个字")
    check(ComposerChips.isImage("/a/b.PNG") && ComposerChips.isImage("/a/b.heic") && !ComposerChips.isImage("/a/b.pdf"), "认图片看扩展名")
    eq(ComposerChips.defaultQuestion(count: 1), "看一下这个", "只贴了一样没打字：替你说一句")
    eq(ComposerChips.defaultQuestion(count: 3), "看一下这几个", "贴了几样")
    eq(ComposerChips.max, 8, "最多带 8 样")
}

section("点开标签：到底带了些什么") {
    eq(ComposerChips.detail(ComposerSceneFacts(app: "访达", window: "下载")),
       ["应用：访达", "窗口：「下载」", "只带了是哪个窗口，里面的内容没带", "AI 需要时会自己去读这个窗口", "想指定内容：先选中文字再唤起", "或者用字条右边的按钮指一处，点「＋」截一块屏幕"],
       "快捷键唤起、什么都没选：说清楚只带了是哪个窗口，以及怎么指定内容")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 12, url: "https://example.com/notes", selectionText: "新版日历下周一发布")),
       ["应用：Safari", "窗口：「发布说明」", "网页：https://example.com/notes", "选中的 12 个字：「新版日历下周一发布」"], "选了字：带着选中的原文")
    let long = String(repeating: "很长的一段选中的文字", count: 6)
    eq(ComposerChips.detail(ComposerSceneFacts(app: "预览", selection: long.count, selectionText: long)).last,
       "选中的 60 个字：「\(long.prefix(36))」后面还有 24 字", "原文太长：给开头一段，说后面还有多少字（不用省略号吊着）")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "微信", pointed: 8, image: true, pointedText: "张三 昨天 18:02")),
       ["应用：微信", "按住的那张图（截了下来）", "图旁边的 8 个字：「张三 昨天 18:02」"], "按着图：图截了下来，旁边的字只是旁边的")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "Safari", pointed: 45, pointedText: "这一段讲的是发布安排", around: true, links: 2)),
       ["应用：Safari", "按住的 45 个字：「这一段讲的是发布安排」", "它前面、后面紧挨着的文字", "那里的 2 个链接"], "按着一段字：还带了前后文和链接")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "备忘录", window: "便条", field: 86)),
       ["应用：备忘录", "窗口：「便条」", "输入框里的 86 个字（选「改写」改的就是它）"], "按着输入框")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "备忘录", field: 0)), ["应用：备忘录", "输入框（现在是空的）"], "空的输入框")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "终端", terminal: true)), ["应用：终端", "终端画面上的字（最后几十行）"], "终端")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "终端", terminal: true, terminalText: "\n$ ls\n a.txt  b.txt \n\n")),
       ["应用：终端", "终端画面上最后 2 行，13 个字"], "终端：有几行、多少字（头尾的空行不算）")
    eq(ComposerChips.detail(ComposerSceneFacts(app: "Keynote", image: false)), ["应用：Keynote", "按住的那块画面（截了下来）"], "没有文字的画面")
    let url = "https://example.com/" + String(repeating: "a", count: 80)
    eq(ComposerChips.detail(ComposerSceneFacts(app: "Safari", selection: 3, url: url, selectionText: "abc"))[1],
       "网页：\(url.prefix(60))（后面还有 40 个字符）", "网址太长：说后面还有多少")
    eq(ComposerChips.detail(path: "/tmp/a/shot.png", screenshot: true), ["截下来的一块屏幕", "/tmp/a/shot.png"], "截图")
    eq(ComposerChips.detail(path: "/tmp/a/图.jpg", screenshot: false), ["图片", "/tmp/a/图.jpg"], "贴的图")
    eq(ComposerChips.detail(path: "/tmp/a/报告.pdf", screenshot: false), ["文件", "/tmp/a/报告.pdf"], "文件给路径")
}

section("标签的预览：原文给多少") {
    let short = ComposerChips.opening("新版日历下周一发布")
    check(short.text == "新版日历下周一发布" && short.more == nil, "短的：整段给，不写还有多少")
    let long = String(repeating: "很长的一段选中的文字", count: 30)   // 300 字
    let cut = ComposerChips.opening(long)
    check(cut.text == String(long.prefix(240)) && cut.more == "后面还有 60 字", "一行太长：给开头 240 字，说后面还有多少（实际 \(cut.text.count) 字，\(cut.more ?? "无")）")
    let eight = (1...8).map { "第 \($0) 行" }.joined(separator: "\n")
    let six = ComposerChips.opening("\n\n" + eight + "  \n\n")
    check(six.text == (1...6).map { "第 \($0) 行" }.joined(separator: "\n") && six.more == "后面还有 10 字", "行太多：给开头 6 行；头尾的空行不算（实际 \(six.more ?? "无")）")
    let log = (1...38).map { "step \($0)" }.joined(separator: "\n")
    let end = ComposerChips.ending(log + "\n\n")
    check(end.text == (29...38).map { "step \($0)" }.joined(separator: "\n") && end.more == "前面还有 28 行", "终端：给最后 10 行，说前面还有多少行（实际 \(end.more ?? "无")）")
    let wide = ComposerChips.ending(String(repeating: "x", count: 500))
    check(wide.text.count == 420 && wide.more == "这一行前面还有 80 字", "终端一行特别长：给最后 420 字（实际 \(wide.more ?? "无")）")
    let few = ComposerChips.ending("a\nb")
    check(few.text == "a\nb" && few.more == nil, "终端只有两行：整段给")
}

section("标签的预览：带了什么") {
    let window = ComposerChips.preview(ComposerSceneFacts(app: "访达", window: "下载"))
    eq(window.title, "访达 · 窗口「下载」", "最上面是标签上的字")
    eq(window.meta, ["应用：访达", "窗口：「下载」"], "然后是哪个应用、哪个窗口")
    check(window.blocks.isEmpty, "只带了窗口：没有内容块")
    eq(window.notes, ["只带了是哪个窗口，里面的内容没带", "AI 需要时会自己去读这个窗口", "想指定内容：先选中文字再唤起", "或者用字条右边的按钮指一处，点「＋」截一块屏幕"],
       "说清楚只带了是哪个窗口，以及怎么指定内容")
    let sel = ComposerChips.preview(ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 9, url: "https://example.com/notes",
                                                       selectionText: "新版日历下周一发布", around: true, links: 2))
    eq(sel.meta, ["应用：Safari", "窗口：「发布说明」", "网页：https://example.com/notes"], "网页带着网址")
    eq(sel.blocks.map(\.label), ["选中的 9 个字"], "选了字：一块")
    eq(sel.blocks[0].text, "新版日历下周一发布", "给选中的原文")
    eq(sel.notes, ["还带了它前面、后面紧挨着的文字", "还带了那里的 2 个链接"], "顺带带上的写在最下面")
    let image = ComposerChips.preview(ComposerSceneFacts(app: "微信", pointed: 8, image: true, pointedText: "张三 昨天 18:02", imagePath: "/tmp/a/p.jpg"))
    eq(image.blocks.map(\.label), ["按住的那张图（截了下来）", "图旁边的 8 个字"], "按着图：图一块，旁边的字一块")
    eq(image.blocks[0].image, "/tmp/a/p.jpg", "图那一块给截下来的图")
    eq(image.blocks[1].text, "张三 昨天 18:02", "旁边的字给原文")
    let log = (1...38).map { "step \($0)" }.joined(separator: "\n")
    let term = ComposerChips.preview(ComposerSceneFacts(app: "终端", terminal: true, terminalText: log))
    eq(term.blocks.map(\.label), ["终端画面上最后 38 行，\(ComposerChips.letters(log) ?? 0) 个字"], "终端：有几行、多少字")
    check(term.blocks[0].mono && term.blocks[0].text?.hasSuffix("step 38") == true && term.blocks[0].more == "前面还有 28 行", "终端：等宽，给最后几行，说前面还有多少行")
    eq(ComposerChips.preview(ComposerSceneFacts(app: "终端", terminal: true)).blocks.map(\.label), ["终端画面上的字（最后几十行）"], "终端没给原文：只说带了画面上的字")
    let field = ComposerChips.preview(ComposerSceneFacts(app: "备忘录", field: 6, fieldText: "明天开会要带"))
    eq(field.blocks.map(\.label), ["输入框里的 6 个字（选「改写」改的就是它）"], "按着输入框")
    eq(field.blocks[0].text, "明天开会要带", "给输入框里的原文")
    eq(ComposerChips.preview(ComposerSceneFacts(app: "备忘录", field: 0)).blocks.map(\.label), ["输入框（现在是空的）"], "空的输入框")
    let both = ComposerChips.preview(ComposerSceneFacts(app: "Safari", selection: 3, pointed: 4, selectionText: "abc", pointedText: "defg"))
    eq(both.blocks.map(\.id), [0, 1], "几块各有编号")
    check(sel.plain.contains("应用：Safari") && sel.plain.contains("新版日历下周一发布") && sel.plain.contains("还带了那里的 2 个链接"), "写成纯文字：哪儿、原文、顺带的都在")

    let shot = ComposerChips.preview(path: "/tmp/a/shot-1.png", screenshot: true, bytes: 34_400)
    eq(shot.title, "截图", "截图")
    eq(shot.meta, ["大小：34 KB", "位置：/tmp/a"], "截图：多大、在哪")
    eq(shot.blocks.map(\.image), ["/tmp/a/shot-1.png"], "截图给看图")
    eq(shot.blocks[0].label, "截下来的一块屏幕", "说是截下来的")
    let pic = ComposerChips.preview(path: "/tmp/a/图.jpg", screenshot: false, bytes: nil)
    eq(pic.meta, ["图片：图.jpg", "位置：/tmp/a"], "贴的图：名字、在哪（查不到大小就不写）")
    eq(pic.blocks.map(\.image), ["/tmp/a/图.jpg"], "贴的图给看图")
    let pdf = ComposerChips.preview(path: "/tmp/a/2026 年第四季度销售数据汇总（最终版）.xlsx", screenshot: false, bytes: 1_240_000)
    eq(pdf.title, "2026 年第四季度销售数据汇总（最终版）.xlsx", "文件：名字写全（标签上截短了的在这里看全）")
    eq(pdf.meta, ["文件：2026 年第四季度销售数据汇总（最终版）.xlsx", "大小：1.2 MB", "位置：/tmp/a"], "文件：名字、多大、在哪")
    check(pdf.blocks.isEmpty, "文件没有图")
    eq(ComposerChips.size(812), "812 字节", "不到 1 KB")
    eq(ComposerChips.size(34_400), "34 KB", "KB")
    eq(ComposerChips.size(1_240_000), "1.2 MB", "MB")
}

section("指一处的那几句说明") {
    eq(ComposerPickHint.text(pickKey: "⌘⇧P", keys: nil), "点一下要带上的地方 · Esc 取消\n下次按 ⌘⇧P 可以直接开始指", "没设唤起的快捷键：只说 Esc 和 ⌘⇧P")
    let dbl = ComposerPickHint.keys(.doubleTap(ComposerHotkey.leftCommand), title: "连按两下左 ⌘")
    eq(dbl, ComposerPickHint.Keys(summon: "连按两下左 ⌘", cancel: "再按一下左 ⌘"), "连按两下修饰键：再连按两下是指一处，按一下是取消")
    eq(ComposerPickHint.text(pickKey: "⌘⇧P", keys: dbl),
       "点一下要带上的地方\nEsc 或者再按一下左 ⌘：不指了\n下次直接指：⌘⇧P，或在字条里连按两下左 ⌘", "说明里写上怎么取消、下次怎么直接开始")
    let combo = ComposerPickHint.keys(.combo(keyCode: 49, flags: 0), title: "⌃⌥Space")
    eq(combo, ComposerPickHint.Keys(summon: "按 ⌃⌥Space", cancel: "再按一次 ⌃⌥Space"), "组合键：再按一次是指一处，正在指时再按一次是取消")
    eq(ComposerPickHint.keys(.off, title: "关"), nil, "关着：不提")
}

section("画布别伸到另一块屏幕上") {
    // 外接屏在上（y 从 -1323 到 0），内建屏在下
    let upper = CGRect(x: -436, y: -1323, width: 2352, height: 1323), lower = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let low = CGRect(x: 101, y: -279, width: 584, height: 680)   // 字条开在外接屏底边附近、往下长：画布有 401 伸到了内建屏
    eq(ComposerCanvasFit.fit(low, growDown: true, home: upper, others: [lower], least: 124), CGRect(x: 101, y: -279, width: 584, height: 279),
       "往下长、底下是另一块屏幕：画布裁到这块屏幕的底边，顶边（贴着字条）不动")
    eq(ComposerCanvasFit.fit(low, growDown: true, home: upper, others: [], least: 124), low, "底下没有别的屏幕：伸出去没关系，不裁")
    eq(ComposerCanvasFit.fit(low, growDown: true, home: upper, others: [CGRect(x: 2000, y: 0, width: 1512, height: 982)], least: 124), low,
       "底下的屏幕不在画布正下方：不裁")
    let mid = CGRect(x: 101, y: -900, width: 584, height: 680)
    eq(ComposerCanvasFit.fit(mid, growDown: true, home: upper, others: [lower], least: 124), mid, "整张都在这块屏幕里：不动")
    let high = CGRect(x: 300, y: -400, width: 584, height: 680)  // 字条开在内建屏顶上、往上长：画布伸到了外接屏
    eq(ComposerCanvasFit.fit(high, growDown: false, home: lower, others: [upper], least: 124), CGRect(x: 300, y: 0, width: 584, height: 280),
       "往上长、上面是另一块屏幕：画布裁到这块屏幕的顶边，底边（贴着字条）不动")
    eq(ComposerCanvasFit.fit(CGRect(x: 101, y: -60, width: 584, height: 680), growDown: true, home: upper, others: [lower], least: 124).height, 124,
       "字条被拖到贴着底边：画布至少留放得下字条的高度")
}

section("交给 Agent 的话") {
    eq(ComposerPrompt.extraScenes([]), nil, "只指了一处：没有这一段")
    eq(ComposerPrompt.extraScenes(["应用：终端", "应用：Safari\n网页：https://example.com"]),
       "【另外指的第 2 处】\n应用：终端\n\n【另外指的第 3 处】\n应用：Safari\n网页：https://example.com", "另外指的几处从第 2 处数起，格式和当前场景一样")
    eq(ComposerPrompt.attachments([]), nil, "没有附件：没有这一段")
    eq(ComposerPrompt.attachments(["/tmp/a.png", "/tmp/b.pdf"]),
       "【用户贴进来的附件】（下面是路径；图片已经按编号先后直接附上，排在各处的截图后面，看不到再按路径读）\n- 附件 1：/tmp/a.png\n- 附件 2：/tmp/b.pdf", "附件编号、给路径")
    check(ComposerPrompt.mention(scene: 0, title: "Safari · 选中 120 字") == "〔当前场景：Safari · 选中 120 字〕", "句子里引用第一处：叫当前场景，和【当前场景】对上")
    check(ComposerPrompt.mention(scene: 1, title: "终端 · 画面上的字") == "〔第 2 处：终端 · 画面上的字〕", "句子里引用另外指的：编号和【另外指的第 2 处】对上")
    check(ComposerPrompt.mention(file: 0, title: "截图") == "〔附件 1：截图〕", "句子里引用附件：编号和附件列表对上")
    check(ComposerPrompt.mention(file: 1, title: "a〕b\nc.pdf") == "〔附件 2：a]b c.pdf〕", "名字里的括号、换行不会把标记弄断")
}

section("没发的草稿") {
    check(ComposerDraftRule.alive(keptAt: now, now: now.addingTimeInterval(599)), "10 分钟内还在")
    check(!ComposerDraftRule.alive(keptAt: now, now: now.addingTimeInterval(601)), "过了 10 分钟就没了")
    check(ComposerDraftRule.worthKeeping(text: "半句话", added: 0), "打了字：值得留")
    check(ComposerDraftRule.worthKeeping(text: "", added: 1), "没打字但自己加了东西：值得留")
    check(!ComposerDraftRule.worthKeeping(text: "  \n ", added: 0), "只有空白、只有长按自动带上的那一处：不留")
}

section("连按两下修饰键") {
    let rcmd = ComposerHotkey.leftCommand   // 默认的那个键
    func run(_ events: [(code: UInt16, down: Bool, others: Bool, t: TimeInterval)], interruptAfter: Int? = nil) -> [Bool] {
        var d = ModifierDoubleTap(keyCode: rcmd)
        var out: [Bool] = []
        for (i, e) in events.enumerated() {
            out.append(d.modifier(e.code, down: e.down, others: e.others, at: e.t))
            if interruptAfter == i { d.interrupted() }
        }
        return out
    }
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28)]),
       [false, false, false, true], "很快地按两下：第二下松开时成立")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08)]), [false, false], "只按一下不算")
    // 另外报告「干干净净地按了一下」：正在指一处时，再按一下这个键 = 不指了
    func taps(_ events: [(code: UInt16, down: Bool, others: Bool, t: TimeInterval)]) -> [ModifierDoubleTap.Tap] {
        var d = ModifierDoubleTap(keyCode: rcmd)
        return events.map { d.tap($0.code, down: $0.down, others: $0.others, at: $0.t) }
    }
    eq(taps([(rcmd, true, false, 0), (rcmd, false, false, 0.08)]), [.none, .single], "很快地按一下：松开时报一下")
    eq(taps([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28)]),
       [.none, .single, .none, .double], "连按两下：第一下报一下，第二下报连按两下")
    eq(taps([(rcmd, true, false, 0), (rcmd, false, false, 0.5)]), [.none, .none], "按住半秒才松：不算按了一下")
    eq(taps([(rcmd, true, false, 0), (56, true, true, 0.03), (56, false, false, 0.06), (rcmd, false, false, 0.09)]),
       [.none, .none, .none, .none], "中间夹了别的修饰键（⌘⇧…）：不算")
    eq(taps([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 1.0), (rcmd, false, false, 1.08)]),
       [.none, .single, .none, .single], "两下隔得久：各算一下")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.6), (rcmd, false, false, 0.68)]),
       [false, false, false, false], "两下隔得太久不算")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.5), (rcmd, true, false, 0.6), (rcmd, false, false, 0.68)]),
       [false, false, false, false], "第一下按得太久（像是按着等别的键）不算")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.7)]),
       [false, false, false, false], "第二下按住不放不算")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28)], interruptAfter: 0),
       [false, false, false, false], "按着它敲了别的键（⌘C）：这一下不算，再按一下也凑不成两下")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28)], interruptAfter: 1),
       [false, false, false, false], "两下之间夹了别的键 / 鼠标点击：不算")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (ComposerHotkey.rightOption, true, false, 0.12), (ComposerHotkey.rightOption, false, false, 0.16),
            (rcmd, true, false, 0.2), (rcmd, false, false, 0.28)]), [false, false, false, false, false, false], "两下之间夹了别的修饰键：不算")
    eq(run([(rcmd, true, true, 0), (rcmd, false, true, 0.08), (rcmd, true, true, 0.2), (rcmd, false, true, 0.28)]),
       [false, false, false, false], "同时按着别的修饰键（⇧⌘）：不算")
    eq(run([(54, true, false, 0), (54, false, false, 0.08), (54, true, false, 0.2), (54, false, false, 0.28)]),
       [false, false, false, false], "右 ⌘ 连按两下不算（只认设的那一个键）")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28),
            (rcmd, true, false, 0.4), (rcmd, false, false, 0.48)]), [false, false, false, true, false, false], "成立之后从头数：第三下不会再触发一次")
    eq(run([(rcmd, true, false, 0), (rcmd, false, false, 0.08), (rcmd, true, false, 0.2), (rcmd, false, false, 0.28),
            (rcmd, true, false, 0.4), (rcmd, false, false, 0.48), (rcmd, true, false, 0.6), (rcmd, false, false, 0.68)]).filter { $0 }.count, 2,
       "连按四下是两次")
}

section("快捷键设置怎么解读") {
    let isMod: (UInt16) -> Bool = { [54, 55, 56, 58, 59, 60, 61, 62, 63].contains($0) }
    eq(ComposerHotkey.resolve("lcmd", custom: nil, isModifier: isMod), .doubleTap(55), "默认：连按两下左 ⌘")
    eq(ComposerHotkey.resolve("rcmd", custom: nil, isModifier: isMod), .doubleTap(54), "右 ⌘")
    eq(ComposerHotkey.resolve("ropt", custom: nil, isModifier: isMod), .doubleTap(61), "右 ⌥")
    eq(ComposerHotkey.resolve("rshift", custom: nil, isModifier: isMod), .doubleTap(60), "右 ⇧")
    eq(ComposerHotkey.resolve("rctrl", custom: nil, isModifier: isMod), .doubleTap(62), "右 ⌃")
    eq(ComposerHotkey.resolve("off", custom: (54, 0), isModifier: isMod), .off, "关")
    eq(ComposerHotkey.resolve("custom", custom: nil, isModifier: isMod), .off, "选了自己录的但还没录：等于关")
    eq(ComposerHotkey.resolve("custom", custom: (58, 0), isModifier: isMod), .doubleTap(58), "录的是单独一个修饰键：连按两下它")
    eq(ComposerHotkey.resolve("custom", custom: (49, 0x80000 | 0x40000), isModifier: isMod), .combo(keyCode: 49, flags: 0x80000 | 0x40000), "录的是组合键：原样用")
    eq(ComposerHotkey.resolve("custom", custom: (49, 0), isModifier: isMod), .off, "不带修饰键的单个普通键会吞掉平时的输入：不收")
    eq(ComposerHotkey.resolve("没见过的", custom: (54, 0), isModifier: isMod), .off, "认不出的值：关")
    eq(ComposerHotkey.presets.map(\.title), ["连按两下左 ⌘", "连按两下右 ⌘", "连按两下右 ⌥", "连按两下右 ⇧", "连按两下右 ⌃"], "设置里列的五个：左 ⌘ 在最前")
}

section("字条带着哪些东西") {
    var c = ComposerCarry()
    let first = c.newID()
    c.autoSceneID = first
    c.scenes.append(.init(id: first, isField: true, pending: true, facts: ComposerSceneFacts(app: "备忘录", field: 6, fieldText: "今天的安排"), bundleID: "com.apple.Notes", payload: nil))
    eq(c.addedCount, 0, "打开时自动带上的那一处不算自己加的")
    eq(c.chips.map(\.kind), [.field], "上面那排先有输入框那一个")
    let inline = c.newID()
    c.scenes.append(.init(id: inline, isField: false, pending: true, facts: nil, bundleID: nil, payload: nil, inline: true))
    eq(c.carried, 1, "小标签还没插进输入框：不算带着")
    c.flying.insert(inline)
    eq(c.carried, 2, "光还在路上：算带着")
    c.flying.remove(inline); c.inText = [inline]
    eq(c.addedCount, 1, "插在句子里了：算自己加的一样")
    eq(c.look(inline), .init(title: ComposerChips.pendingTitle, bundleID: nil, symbol: "ellipsis", dim: true), "还没取到：小标签是灰的省略号")
    eq(c.mention(inline), nil, "还没取到的发不出去：没有编号")
    eq(c.finish(99, facts: nil, bundleID: nil, payload: nil), .unknown, "编号不认识：不理")
    eq(c.finish(first, facts: ComposerSceneFacts(app: "备忘录", field: 99, fieldText: "别的字"), bundleID: nil, payload: "输入框"), .updated, "输入框那一处取到了")
    eq(c.scenes[0].facts?.field, 6, "输入框标签上的字数还是打开时的")
    eq(c.finish(inline, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "网页"), .updated, "指的那一处取到了")
    eq(c.look(inline)?.bundleID, "com.apple.Safari", "取到之后小标签画那个应用的图标")
    eq(c.mention(inline), ComposerPrompt.mention(scene: 1, title: ComposerChips.title(ComposerSceneFacts(app: "Safari"))), "发出时按带着的先后编号")
    let shot = c.newID()
    c.files.append(.init(id: shot, path: "/tmp/a.png", screenshot: true))
    c.inText.insert(shot)
    eq(c.look(shot)?.symbol, "photo", "图片的小标签画照片图标")
    eq(c.mention(shot), ComposerPrompt.mention(file: 0, title: ComposerChips.title(path: "/tmp/a.png", screenshot: true)), "附件另外编号")
    eq(c.inlineIDs, [inline, shot], "句子里认得的小标签")

    let k = c.kept(text: "草稿", rich: nil, at: now)
    eq(k.scenes.map(\.id), [inline], "留草稿：输入框那一处不留")
    var back = ComposerCarry()
    back.restore(k) { _ in false }
    eq(back.scenes.map(\.id) + back.files.map(\.id), [inline], "拿回来：文件已经没了的不放")
    var gone = c
    eq(gone.finish(inline, facts: nil, bundleID: nil, payload: nil), .removed, "没取到：去掉这一处")
    c.inText.remove(shot)
    eq(c.liveFiles.count, 0, "小标签被删掉：不算带着")
    eq(c.files.count, 1, "但先留着，撤销能拿回来")
    check(c.newID() > shot, "编号一直往上数")
}

section("按了回车能不能发") {
    var c = ComposerCarry()
    eq(ComposerReadiness.check(wordless: true, carry: c, waited: 0), .nothing, "什么都没有：不发")
    eq(ComposerReadiness.check(wordless: false, carry: c, waited: 0), .send, "打了字：发")
    c.files = [.init(id: 1, path: "/tmp/a.png", screenshot: false)]
    c.inText = [1]
    eq(ComposerReadiness.check(wordless: true, carry: c, waited: 0), .send, "没打字但带了图：发")
    c.scenes = [.init(id: 2, isField: false, pending: true, facts: nil, bundleID: nil, payload: nil)]
    eq(ComposerReadiness.check(wordless: false, carry: c, waited: 19), .wait, "场景还没取完：等")
    eq(ComposerReadiness.check(wordless: false, carry: c, waited: 20), .send, "等满 20 次（1 秒）：照样发")
}

section("字条摆在哪") {
    let vis = CGRect(x: 0, y: 30, width: 1440, height: 870)
    let m = ComposerMetrics.self
    func card(_ s: ComposerPlacement.Spot) -> CGRect { ComposerPlacement.card(canvas: s.canvas, growDown: s.growDown, width: s.width, height: 44) }
    let mid = ComposerPlacement.spot(at: CGPoint(x: 700, y: 300), capsule: nil, avoid: nil, visible: vis)
    eq(card(mid), CGRect(x: 440, y: 324, width: 520, height: 44), "长按处下面 24pt，左右居中，往下长")
    let low = ComposerPlacement.spot(at: CGPoint(x: 700, y: 850), capsule: nil, avoid: nil, visible: vis)
    eq(low.growDown, false, "下面不够 230pt：放到上面、往上长")
    eq(card(low).maxY, 826, "底边在长按处上面 24pt")
    let cap = ComposerPlacement.spot(at: CGPoint(x: 700, y: 300), capsule: CGRect(x: 600, y: 700, width: 200, height: 44), avoid: nil, visible: vis)
    eq(card(cap).maxY, 744, "从胶囊切过来：底边接着胶囊的底边")
    let box = ComposerPlacement.spot(at: CGPoint(x: 700, y: 300), capsule: nil, avoid: CGRect(x: 600, y: 280, width: 300, height: 40), visible: vis)
    eq(card(box).minY, 330, "长按在小输入框上：让开它，隔 10pt")
    let edge = ComposerPlacement.spot(at: CGPoint(x: 5, y: 300), capsule: nil, avoid: nil, visible: vis)
    eq(card(edge).minX, 8, "贴着屏幕左边：留 8pt")
    eq(ComposerPlacement.spot(at: .zero, capsule: nil, avoid: nil, visible: CGRect(x: 0, y: 0, width: 200, height: 900)).width, 260, "屏幕再窄也有 260 宽")

    let f = card(mid)
    eq(ComposerPlacement.contains(CGPoint(x: f.minX - 3, y: f.midY), card: f, canvas: mid.canvas, growDown: true, menuOpen: false), true, "边上差 4pt 以内也算点中")
    eq(ComposerPlacement.contains(CGPoint(x: f.midX, y: f.maxY + 100), card: f, canvas: mid.canvas, growDown: true, menuOpen: false), false, "没开列表：下面是透明的，不算")
    eq(ComposerPlacement.contains(CGPoint(x: f.midX, y: f.maxY + 100), card: f, canvas: mid.canvas, growDown: true, menuOpen: true), true, "列表开着：下面那一条算")
    eq(ComposerPlacement.contains(CGPoint(x: f.midX, y: f.minY - 20), card: f, canvas: mid.canvas, growDown: true, menuOpen: true), false, "列表那一边之外不算")
    eq(ComposerPlacement.menuSpace(card: f, canvas: mid.canvas, growDown: true, visible: vis), 512, "列表能多高：屏幕剩的减掉间距")
    let bottom = CGRect(x: 440, y: 840, width: 520, height: 44)
    eq(ComposerPlacement.menuSpace(card: bottom, canvas: mid.canvas, growDown: true, visible: vis), m.menuMin, "再挤也有 96pt")
    eq(ComposerPlacement.growsDown(now: true, card: bottom, visible: vis), false, "下面放不下列表、上面宽敞：换到上面")
    eq(ComposerPlacement.growsDown(now: false, card: f, visible: vis), false, "上面够用就不换")
    let flipped = ComposerPlacement.flipped(card: bottom, canvas: mid.canvas, growDown: false)
    eq(ComposerPlacement.card(canvas: flipped, growDown: false, width: 520, height: 44), bottom, "换了一边长，字条还在原处")
    let far = ComposerPlacement.clampDrag(CGPoint(x: 9999, y: 9999), growDown: true, width: 520, height: 44, visible: vis)
    eq(far, CGPoint(x: 1440 - m.inset - 80, y: 900 - m.inset - 30), "拖到屏幕外：至少露出一截能再抓住")
    eq([0, 1, 3, 9].map { ComposerPlacement.textHeight(lines: $0) }, [20, 20, 60, 120], "输入框 1~6 行")
}

print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 项通过，\(failed) 项失败")
exit(failed == 0 ? 0 : 1)
