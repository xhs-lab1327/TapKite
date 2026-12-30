// ComposerDemo — 字条（AI 手势之后打字的那张小条）的演示：不请求任何权限、不连 Agent
//
//   build/composer-demo snapshot <目录>   离屏把各个状态画成 composer-dark.png / composer-light.png
//   build/composer-demo live              在鼠标处开一张真的字条：能打字、选去向、贴图、截屏；发出的内容打印出来，收起 3 秒后退出
//   build/composer-demo flight <目录>     把「汇聚 → 飞进字条」的动效逐帧画成图（指一处的、截屏的各一套）
//   build/composer-demo selftest [目录]   真开面板自己走一遍（不拿键盘焦点，按键直接送给输入框）：打字长高、带东西、Tab 选去向、
//                                         发出的内容、Esc 留草稿再拿回来、输入框上选改写、说话进字条；给了目录就把过程截成 PNG
//
// 构建：
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/Core.swift Sources/AXSupport.swift Sources/Glow.swift \
//   Sources/AgentRouter.swift Sources/ComposerModel.swift Sources/CarryModel.swift Sources/CarryPreview.swift Sources/Composer.swift Sources/ComposerWindow.swift \
//   Sources/ComposerLayout.swift Sources/ComposerInput.swift Sources/ComposerCarry.swift Sources/ComposerRouting.swift Sources/ComposerCapture.swift Sources/ComposerFlight.swift \
//   Sources/ComposerViews.swift Sources/ComposerMenuView.swift Sources/ComposerStyle.swift Sources/ComposerSnapshots.swift Tests/ComposerDemo/main.swift -o build/composer-demo
import Cocoa

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let args = CommandLine.arguments
if args.count >= 3, args[1] == "snapshot" {
    Composer.snapshot(to: URL(fileURLWithPath: args[2], isDirectory: true))
    print("已写到 \(args[2])")
    exit(0)
}

if args.count >= 3, args[1] == "flight" {
    // 把「汇聚 → 飞进字条」的动效逐帧画成图：指一处的、截屏的各一套
    let dir = URL(fileURLWithPath: args[2], isDirectory: true)
    Composer.debugFlightFrames(to: dir, rect: false)
    Composer.debugFlightFrames(to: dir, rect: true)
    exit(0)
}

if args.count >= 2, args[1] == "selftest" {
    runSelfTest(shots: args.count >= 3 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil)
    app.run()
}

let now = Date()
let candidates = [
    RouteCandidate(id: "a", topic: "整理这周的访谈记录", lastQuestion: "把第三场的要点也加进去", appName: "备忘录", bundleID: "com.apple.Notes",
                   windowTitle: nil, lastActive: now.addingTimeInterval(-40)),
    RouteCandidate(id: "b", topic: "查一下发布脚本为什么失败", lastQuestion: "看看最后二十行日志", appName: "终端", bundleID: "com.apple.Terminal",
                   windowTitle: nil, lastActive: now.addingTimeInterval(-200)),
]
let composer = Composer.shared
composer.route = { text, _, field, _ in
    let preview = field == nil ? AgentRouter.decide(utterance: text, scene: nil, candidates: candidates) : nil
    return Composer.Route(candidates: candidates, running: ["b"], preview: preview)
}
composer.submit = { d in
    print("发出：「\(d.text)」 去向=\(d.destination) 带了 \(d.scenes.count) 处、\(d.files.count) 个附件 \(d.files)")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { open() }
    return true
}
composer.startVoice = { typed in
    composer.setListening(true)
    var said = ""
    for (i, ch) in "这是说出来的一句话".enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 * Double(i + 1)) {
            said.append(ch)
            composer.showVoice(typed + said)
        }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { composer.endVoice(text: typed + said) }
    return true
}
composer.stopVoice = { composer.endVoice(text: nil) }
composer.cancelVoice = { composer.endVoice(text: nil) }
composer.pickScene = { p in
    print("指一处：(\(Int(p.x)),\(Int(p.y)))")
    guard let id = composer.beginScene(from: p) else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        composer.finishScene(id, facts: ComposerSceneFacts(app: "点的那里", pointed: 42), bundleID: nil, payload: "picked")
    }
}

func open() {
    let p = ScreenGeometry.toCG(NSEvent.mouseLocation)
    let first = composer.open(Composer.Request(point: p))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        composer.finishScene(first, facts: ComposerSceneFacts(app: "访达", window: "下载"), bundleID: "com.apple.finder", payload: "scene-1")
    }
    // 2 秒后像是又长按了一处
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        guard let id = composer.beginScene() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            composer.finishScene(id, facts: ComposerSceneFacts(app: "Safari", selection: 120), bundleID: "com.apple.Safari", payload: "scene-2")
        }
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { open() }
// 字条收起 3 秒后还没再打开就退出
var closedFor = 0
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
    closedFor = composer.isOpen ? 0 : closedFor + 1
    if closedFor >= 6 { exit(0) }
}
app.run()

// MARK: - selftest

func runSelfTest(shots: URL?) {
    var passed = 0, failed = 0
    func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1 }
        print((ok ? "  ✓ " : "  ✗ ") + what)
    }
    if let shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }
    func shot(_ name: String) { if let shots { Composer.shared.debugCapture(to: shots.appendingPathComponent(name + ".png")) } }

    let c = Composer.shared
    c.debugNoKey = true
    let t = Date()
    let cands = [
        RouteCandidate(id: "a", topic: "整理这周的访谈记录", lastQuestion: "把第三场的要点也加进去", appName: "备忘录", bundleID: "com.apple.Notes",
                       windowTitle: nil, lastActive: t.addingTimeInterval(-40)),
        RouteCandidate(id: "b", topic: "查一下发布脚本为什么失败", lastQuestion: "看看最后二十行日志", appName: "终端", bundleID: "com.apple.Terminal",
                       windowTitle: nil, lastActive: t.addingTimeInterval(-200)),
    ]
    /// 右上角那一排从左往右的对话（⌘1、⌘2… 数的是它）
    var numbered: [String] = []
    c.route = { text, _, field, _ in
        Composer.Route(candidates: cands, running: ["b"],
                       preview: field == nil ? AgentRouter.decide(utterance: text, scene: nil, candidates: cands, now: t) : nil, numbered: numbered)
    }
    var sent: [Composer.Draft] = []
    var accept = true
    c.submit = { d in if accept { sent.append(d) }; return accept }

    let vis = ScreenGeometry.visibleFrameCG(NSScreen.main ?? NSScreen.screens[0])
    let point = CGPoint(x: vis.minX + 380, y: vis.minY + 160)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("composer-selftest", isDirectory: true)
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let png = tmp.appendingPathComponent("图.png").path, doc = tmp.appendingPathComponent("季度预算-修订版-最终.xlsx").path
    FileManager.default.createFile(atPath: png, contents: Data([0x89, 0x50]))
    FileManager.default.createFile(atPath: doc, contents: Data([1]))

    var steps: [(String, () -> Void)] = []
    func step(_ name: String, _ body: @escaping () -> Void) { steps.append((name, body)) }
    let newline = #selector(NSResponder.insertNewline(_:)), tab = #selector(NSResponder.insertTab(_:))
    let esc = #selector(NSResponder.cancelOperation(_:)), up = #selector(NSResponder.moveUp(_:)), back = #selector(NSResponder.deleteBackward(_:))
    var first = 0
    var h1: CGFloat = 0, h3: CGFloat = 0

    step("打开，带着长按处") {
        first = c.open(Composer.Request(point: point))
        check(c.isOpen, "字条开着")
        check(c.debugChips == [ComposerChips.pendingTitle], "场景还在取：一个「正在看这里…」")
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari", selection: 120), bundleID: "com.apple.Safari", payload: "scene-1")
        check(c.debugChips == ["Safari · 选中 120 字"], "取到了换成场景标签")
        c.debugCommand(newline)
        check(c.isOpen && sent.isEmpty, "什么都没打按回车：不发，接着打")
    }
    step("打一行") {
        c.debugType("第一行")
        check(c.debugText == "第一行", "字进了输入框")
    }
    step("一行时的高度") {
        h1 = c.frame?.height ?? 0
        check(abs(h1 - 74) < 1.5, "一行字 + 一排标签：高 74（实际 \(h1)）")
        c.debugType("\n第二行\n第三行")
    }
    step("三行：长高两行") {
        h3 = c.frame?.height ?? 0
        check(abs(h3 - h1 - 40) < 1.5, "多两行，高了 40（实际 \(h3 - h1)）")
        let id = c.beginScene()
        check(id != nil && c.debugTokens == [ComposerChips.pendingTitle], "再带上一处：光标处先出「正在看这里…」的小标签（实际 \(c.debugTokens)）")
        c.finishScene(id ?? 0, facts: ComposerSceneFacts(app: "终端", terminal: true), bundleID: "com.apple.Terminal", payload: "scene-2")
        c.addFiles([png], screenshot: true)
        c.addFiles([doc])
        c.addFiles([doc])
        check(c.debugChips == ["Safari · 选中 120 字"], "上面那排只有长按的那一处（实际 \(c.debugChips)）")
        check(c.debugTokens == ["终端 · 画面上的字", "截图", "季度预算-修订版-最终.xlsx"], "写的时候带上的在句子里，按带上的先后，同一个文件不重复（实际 \(c.debugTokens)）")
    }
    step("小标签多了一行放不下：换行，再高一行") {
        let h = c.frame?.height ?? 0
        check(abs(h - h3 - 20) < 1.5, "三个小标签接在第三行后面放不下，换到第四行，高了 20（实际 \(h - h3)）")
        shot("1-多行-带了四样")
        c.debugCommand(tab)
        check(c.debugMenuOpen, "Tab：出去向列表")
        check(c.debugToken.text == "自动" && !c.debugToken.picked, "还没选：自动")
    }
    step("Tab 挪两行，回车选") {
        shot("2-去向列表")
        c.debugCommand(tab)
        c.debugCommand(tab)
        c.debugCommand(newline)
        check(!c.debugMenuOpen, "回车：列表收起")
        check(c.debugToken.picked && c.debugToken.text.hasPrefix("整理这周的访谈"), "去向 = 第一个对话（实际 \(c.debugToken.text)）")
        check(sent.isEmpty && c.isOpen, "选去向的回车不发出")
    }
    step("回车发出") {
        shot("3-选了去向")
        c.debugCommand(newline)
        check(sent.count == 1, "发出了一份")
        if let d = sent.first {
            check(d.text == "第一行\n第二行\n第三行〔第 2 处：终端 · 画面上的字〕〔附件 1：截图〕〔附件 2：季度预算-修订版-最终.xlsx〕",
                  "话是三行，小标签换成了带编号的标记（实际 \(d.text)）")
            check(d.destination == .conversation("a"), "去向是选的那个对话")
            check(d.scenes.count == 2 && d.scenes.first as? String == "scene-1", "带了两处，长按的那处在前")
            check(d.files == [png, doc], "带了两个附件")
            check(d.field == nil, "不在输入框上")
        }
    }
    step("发出后收起；再开一张，Esc 留草稿") {
        check(!c.isOpen, "发出后字条收起")
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "访达", window: "下载"), bundleID: "com.apple.finder", payload: "scene-3")
        c.debugType("没发的草稿")
        c.addFiles([png], screenshot: true)
        c.debugCommand(esc)
    }
    step("↑ 拿回来") {
        check(!c.isOpen, "Esc：收起")
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "scene-4")
        check(c.debugText.isEmpty, "新开的是空的")
        check(c.debugCommand(up), "↑：拿回刚才没发的")
        check(c.debugPlain == "没发的草稿〔附件 1：截图〕", "字回来了，句子里的截图还在原位（实际 \(c.debugPlain)）")
        check(c.debugChips == ["Safari", "访达 · 窗口「下载」"], "那次长按的地方也回来了，接在这次长按的后面（实际 \(c.debugChips)）")
        check(!c.debugCommand(up), "拿过一次就没有了")
        accept = false
        c.debugCommand(newline)
    }
    step("发不出去：字条留着") {
        check(c.isOpen && c.debugPlain == "没发的草稿〔附件 1：截图〕", "AI 服务没准备好时回车：字条和字都还在")
        accept = true
        c.debugCommand(esc)
    }
    step("按在输入框上：能选改写；去掉输入框标签退回自动") {
        first = c.open(Composer.Request(point: point, avoid: CGRect(x: point.x - 150, y: point.y - 30, width: 300, height: 30),
                                        field: Composer.Field(app: "备忘录", bundleID: "com.apple.Notes", chars: 86, payload: "field")))
        check(c.debugChips == ["备忘录 · 输入框 86 字"], "输入框标签马上就在（不用等场景）")
        c.finishScene(first, facts: nil, bundleID: nil, payload: "scene-5")
        check(c.debugChips == ["备忘录 · 输入框 86 字"], "场景到了标签不变")
        c.debugCommand(tab); c.debugCommand(tab); c.debugCommand(tab)
        c.debugCommand(newline)
        check(c.debugToken.text == "改写" && c.debugToken.picked, "第三行是改写（实际 \(c.debugToken.text)）")
    }
    step("退格去掉输入框") {
        shot("4-输入框上选了改写")
        check(c.debugCommand(back), "输入框空着按退格：去掉最后一个标签")
        check(c.debugChips.isEmpty, "标签没了")
        check(c.debugToken.text == "自动" && !c.debugToken.picked, "没有输入框了：改写退回自动")
        c.debugType("问一句")
        c.debugCommand(newline)
        check(sent.count == 2 && sent.last?.field == nil && sent.last?.destination == .auto && sent.last?.scenes.isEmpty == true,
              "发出：不带输入框、不带场景、去向自动")
    }
    step("第一处没取到，只自己加了一处：也算有内容") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: nil, bundleID: nil, payload: nil)
        check(c.debugChips.isEmpty, "长按处什么都没取到：那个标签去掉")
        let id = c.beginScene()
        c.finishScene(id ?? 0, facts: ComposerSceneFacts(app: "终端", terminal: true), bundleID: "com.apple.Terminal", payload: "added")
        c.debugCommand(esc)
    }
    step("自己加的那一处留在草稿里") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "s")
        check(c.debugCommand(up), "只加了一处、没打字的草稿也留着")
        check(c.debugChips == ["Safari"] && c.debugTokens == ["终端 · 画面上的字"], "那一处拿回来了（实际 \(c.debugChips) \(c.debugTokens)）")
        c.debugCommand(esc)
    }
    step("点一下标签：看它带了什么") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "访达", window: "下载"), bundleID: "com.apple.finder", payload: "s")
        check(c.debugChips == ["访达 · 窗口「下载」"], "只带了窗口：标签上写明是窗口")
        c.debugChipInfo(0)
        check(c.debugInfoText?.contains("只带了是哪个窗口，里面的内容没带") == true, "点开：说清楚只带了是哪个窗口（实际 \(c.debugInfoText ?? "无")）")
        c.debugType("问")
        check(c.debugInfoText == nil, "接着打字：说明收起")
        c.debugChipInfo(0)
        c.debugCommand(newline)
        check(sent.last?.text == "问", "说明开着时按回车：照常发出（它不是列表）")
    }
    step("指一处：点的那一点交出去取场景") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "s")
        var picked: CGPoint?
        c.pickScene = { p in
            picked = p
            if let id = c.beginScene() {
                c.finishScene(id, facts: ComposerSceneFacts(app: "预览", image: true), bundleID: "com.apple.Preview", payload: "picked")
            }
        }
        c.debugAdd()
        check(c.debugMenuTitles == ["指一处", "截一块屏幕"], "「＋」里两行：指一处、截一块屏幕（实际 \(c.debugMenuTitles)）")
        c.debugCommand(newline)
        check(c.debugPicking, "在「＋」里选指一处：和点话筒旁那个按钮一样，进了指一处")
        c.debugCommand(esc)
        c.debugBeginPick()
        check(c.debugPicking && c.debugMenuOpen, "进了指一处：屏幕上盖着接点击的面板，字条旁边有一句说明")
        check(c.debugMenuFooter?.contains(Composer.pickKey) == true, "那句说明里写着快捷键（实际 \(c.debugMenuFooter ?? "无")）")
        c.debugCommand(esc)
        check(!c.debugPicking && c.isOpen && !c.debugMenuOpen, "Esc：只是不指了，字条还在")
        c.debugBeginPick()
        c.debugBeginPick()
        check(!c.debugPicking && c.isOpen && !c.debugMenuOpen, "正在指的时候再点一下那个按钮：也是不指了")
        c.debugBeginPick()
        c.debugPick(at: CGPoint(x: 321, y: 123))
        check(!c.debugPicking, "点了一下：面板收起")
        check(picked == CGPoint(x: 321, y: 123), "点的那一点交了出去")
        check(c.debugChips == ["Safari"] && c.debugTokens == ["预览 · 一张图"], "那里加成了句子里的一个小标签（实际 \(c.debugChips) \(c.debugTokens)）")
        c.debugCommand(esc)
    }
    step("写的时候带上的：插在光标处，指着它说") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari", selection: 120), bundleID: "com.apple.Safari", payload: "here")
        let lone = c.beginScene()
        c.finishScene(lone ?? 0, facts: ComposerSceneFacts(app: "终端", terminal: true), bundleID: "com.apple.Terminal", payload: "there")
        let before = sent.count
        c.debugCommand(newline)
        check(sent.count == before && c.isOpen, "只带了一处、一个字没打：回车不发")
        c.debugCaret(0)
        c.debugType("对比")
        c.debugCaret(3)
        c.debugType("和")
        c.addFiles([png], screenshot: true)
        check(c.debugPlain == "对比〔第 2 处：终端 · 画面上的字〕和〔附件 1：截图〕", "小标签在打字的那个位置上（实际 \(c.debugPlain)）")
        c.debugCaret(0)
        c.addFiles([doc])
        check(c.debugPlain.hasPrefix("〔附件 2：季度预算-修订版-最终.xlsx〕对比"), "光标在最前面时带上的插在最前面，编号按带上的先后（实际 \(c.debugPlain)）")
        c.debugTokenInfo(1)
        check(c.debugInfoText?.contains("应用：终端") == true, "点一下句子里的小标签：看它带了什么（实际 \(c.debugInfoText ?? "无")）")
        c.debugTokenInfo(1)
    }
    step("删掉小标签 = 不带；撤销拿回来；说话时小标签留在原位") {
        shot("8-句子里的小标签")
        c.debugCaret(1)
        c.debugCommand(back)
        check(c.debugTokens == ["终端 · 画面上的字", "截图"], "退格删掉最前面的小标签：那个文件不带了（实际 \(c.debugTokens)）")
        check(c.debugPlain == "对比〔第 2 处：终端 · 画面上的字〕和〔附件 1：截图〕", "剩下的编号接着排（实际 \(c.debugPlain)）")
        c.debugUndo()
        check(c.debugTokens.count == 3 && c.debugPlain.contains("〔附件 2：季度预算-修订版-最终.xlsx〕"), "撤销：小标签和那个文件都回来了（实际 \(c.debugPlain)）")
        c.debugCaret(1)
        c.debugCommand(back)
        let typed = c.debugText
        c.setListening(true)
        c.showVoice(typed + "哪个更新")
        check(c.debugTokens == ["终端 · 画面上的字", "截图"] && c.debugPlain == "对比〔第 2 处：终端 · 画面上的字〕和〔附件 1：截图〕哪个更新",
              "说话时已打的那段带着小标签，说的话接在后面（实际 \(c.debugPlain)）")
        c.endVoice(text: typed + "哪个更新。")
        c.debugCommand(newline)
        check(sent.last?.text == "对比〔第 2 处：终端 · 画面上的字〕和〔附件 1：截图〕哪个更新。", "发出的话里是带编号的标记（实际 \(sent.last?.text ?? "无")）")
        check(sent.last?.scenes.count == 2 && sent.last?.files == [png], "带了两处、一张图；删掉的那个文件没带（实际 \(sent.last?.files ?? [])）")
    }
    step("去向列表放不下：在里面滚") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "s")
        check(c.debugMenuSpace > 200, "屏幕上空间够：列表能用的高度是屏幕上真有的（\(Int(c.debugMenuSpace))）")
        c.debugCommand(tab)
        c.debugMenuSpace = 120
    }
    step("滚动的列表：键盘挪到下面的行") {
        shot("6-列表放不下-顶上")
        c.debugCommand(tab); c.debugCommand(tab); c.debugCommand(tab)
    }
    step("滚动的列表：收尾") {
        shot("7-列表放不下-滚到下面")
        c.debugCommand(newline)
        check(c.debugToken.picked, "滚到下面的那一行照样能选（\(c.debugToken.text)）")
        c.debugCommand(esc)
    }
    step("说话进字条；带满 8 样") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "s")
        c.debugType("先打的")
        c.setListening(true)
        c.showVoice("先打的再说的")
        check(c.isListening && c.debugText == "先打的再说的", "在听：说的话接在已打的字后面")
        c.endVoice(text: "先打的，再说的。")
        check(!c.isListening && c.debugText == "先打的，再说的。", "说完：换上整句，回到打字")
        check(!c.debugFull, "没带满：指一处那个按钮是亮的")
        var n = 1
        while let id = c.beginScene() {
            c.finishScene(id, facts: ComposerSceneFacts(app: "应用\(n)"), bundleID: nil, payload: n)
            n += 1
        }
        check(c.debugChips.count + c.debugTokens.count == ComposerChips.max, "最多带 \(ComposerChips.max) 样（实际 \(c.debugChips.count + c.debugTokens.count)）")
        check(c.debugFull, "带满了：指一处那个按钮变淡")
        c.debugBeginPick()
        check(!c.debugPicking, "带满了再点指一处：不进去（字条晃一下）")
    }
    step("收尾") {
        shot("5-带满")
        c.debugCommand(esc)
    }
    step("鼠标停在标签上：出预览") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 9, selectionText: "新版日历下周一发布"),
                      bundleID: "com.apple.Safari", payload: "s")
        let id = c.beginScene()
        let log = (1...38).map { "step \($0)" }.joined(separator: "\n")
        c.finishScene(id ?? 0, facts: ComposerSceneFacts(app: "终端", terminal: true, terminalText: log), bundleID: "com.apple.Terminal", payload: "t")
        c.addFiles([png], screenshot: true)
        check(c.debugTokens.first == "终端 · 画面上的 \(ComposerChips.letters(log) ?? 0) 字", "只点了一下的终端：小标签上写着带了多少字（实际 \(c.debugTokens)）")
        c.debugHoverToken(0)
        check(c.debugInfo?.blocks.first?.text?.hasSuffix("step 38") == true && c.debugInfo?.blocks.first?.more == "前面还有 28 行",
              "鼠标停在句子里的小标签上：出预览，看得到终端最后几行（实际 \(c.debugInfoText ?? "无")）")
    }
    step("预览：挪开收起，点一下留着") {
        shot("9-停在小标签上的预览")
        c.debugHoverToken(nil)
        check(c.debugInfo == nil, "鼠标挪开：预览收起")
        c.debugHoverChip(0)
        check(c.debugInfo?.blocks.first?.text == "新版日历下周一发布", "停在上面那排的标签上：看得到选中的原文（实际 \(c.debugInfoText ?? "无")）")
        c.debugChipInfo(0)
        c.debugHoverChip(nil)
        check(c.debugInfo?.title == "Safari · 选中 9 字", "预览开着时点一下那个标签：留着，鼠标挪开也不收")
        c.debugHoverToken(1)
        check(c.debugInfo?.title == "Safari · 选中 9 字", "留着一个预览时，鼠标停在别的标签上不抢")
        c.debugChipInfo(0)
        check(c.debugInfo == nil, "再点一下：收起")
        c.debugTokenInfo(1)
        check(c.debugInfo?.title == "截图" && c.debugInfo?.blocks.first?.image == png, "点句子里的截图：给看那张图（实际 \(c.debugInfoText ?? "无")）")
        c.debugTokenInfo(1)
        c.debugCommand(tab)
        c.debugHoverToken(0)
        check(c.debugInfo == nil && c.debugMenuOpen, "去向列表开着：鼠标停在标签上不抢它的位置")
        c.debugCommand(esc)
        c.debugCommand(esc)
    }
    step("⌘N / ⌘1、⌘2…：直接选去向") {
        first = c.open(Composer.Request(point: point))
        c.finishScene(first, facts: ComposerSceneFacts(app: "Safari"), bundleID: "com.apple.Safari", payload: "s")
        check(c.debugShortcut("1") && !c.debugToken.picked, "右上角没有对话：⌘1 不选（字条晃一下）")
        numbered = ["b", "a"]
        check(c.debugShortcut("n") && c.debugToken.text == ComposerDestinations.newTitle && c.debugToken.picked, "⌘N：新对话（实际 \(c.debugToken.text)）")
        check(c.debugShortcut("1") && c.debugToken == ComposerDestinations.token(.conversation("b"), candidates: cands, preview: nil),
              "⌘1：右上角那一排最左边的对话（实际 \(c.debugToken.text)）")
        check(c.debugShortcut("2") && c.debugToken == ComposerDestinations.token(.conversation("a"), candidates: cands, preview: nil),
              "⌘2：从左往右数第二个（实际 \(c.debugToken.text)）")
        let shakes = c.debugShakes
        check(c.debugShortcut("3") && c.debugShakes == shakes + 1
              && c.debugToken == ComposerDestinations.token(.conversation("a"), candidates: cands, preview: nil), "⌘3：那个位置上没有对话，字条晃一下，去向不变")
        check(!c.debugShortcut("v"), "⌘V 不是选去向的键：照常粘贴")
        c.debugCommand(tab)
        check(c.debugMenuKeys == [nil, "⌘N", "⌘2", "⌘1"], "去向列表每行后面写着快捷键（实际 \(c.debugMenuKeys)）")
        check(c.debugMenuFooter == ComposerDestinations.numberedHint, "列表底下说数字是怎么数的")
        check(c.debugShortcut("n") && c.debugMenuOpen && c.debugToken.text == ComposerDestinations.newTitle, "列表开着时按 ⌘N：照样选上，列表不关")
    }
    step("正在写的时候再按一次唤起的快捷键：指一处") {
        shot("10-去向列表上的快捷键")
        c.debugCommand(esc)
        c.pickKeys = { ComposerPickHint.keys(.doubleTap(ComposerHotkey.leftCommand), title: "连按两下左 ⌘") }
        check(c.isActive && !c.isPicking, "正在写，没在指")
        c.pickFromHotkey()
        check(c.isPicking, "再按一次快捷键：进了指一处")
        check(c.debugMenuFooter?.contains("再按一下左 ⌘") == true && c.debugMenuFooter?.contains("连按两下左 ⌘") == true,
              "旁边的说明写着怎么取消、下次怎么直接开始（实际 \(c.debugMenuFooter ?? "无")）")
        c.cancelPick()
        check(!c.isPicking && !c.debugMenuOpen && c.isOpen, "那个键再按一下：不指了，字条还在")
        c.pickFromHotkey()
        c.debugCommand(esc)
        check(!c.isPicking && c.isOpen, "Esc 也是不指了")
        c.pickKeys = nil
    }
    step("快捷键选的去向：发出去") {
        c.debugType("问一句")
        c.debugCommand(newline)
        check(sent.last?.text == "问一句" && sent.last?.destination == .new, "发出去的去向是新对话（实际 \(String(describing: sent.last?.destination))）")
        numbered = []
    }
    step("两块屏幕上下排着：字条开在上面那块的底边附近，画布不伸到下面那块") {
        // 画布大半伸到下面那块屏幕上时，系统只在下面那块画这个窗口，字条就看不见了
        let frames = NSScreen.screens.map { ScreenGeometry.toCG($0.frame) }
        var pair: (upper: NSScreen, lower: CGRect)?
        for s in NSScreen.screens {
            let u = ScreenGeometry.toCG(s.frame)
            if let l = frames.first(where: { abs($0.minY - u.maxY) < 2 && min($0.maxX, u.maxX) - max($0.minX, u.minX) > 700 }) { pair = (s, l); break }
        }
        guard let pair else { print("  （没有上下排着的两块屏幕：这一步跳过）"); return }
        let u = ScreenGeometry.toCG(pair.upper.frame), uv = ScreenGeometry.visibleFrameCG(pair.upper)
        let x = (max(u.minX, pair.lower.minX) + min(u.maxX, pair.lower.maxX)) / 2
        _ = c.open(Composer.Request(point: CGPoint(x: x, y: uv.maxY - 280)))
        let canvas = c.debugCanvas
        check(canvas.maxY <= u.maxY + 0.5 && canvas.height >= 200, "画布停在上面那块屏幕的底边（实际 \(canvas)，屏幕 \(u)）")
        check(c.frame.map { u.contains($0) } ?? false, "字条整张在上面那块屏幕里（实际 \(String(describing: c.frame))）")
        check(c.debugScreen === pair.upper, "系统把这个窗口算在上面那块屏幕上（实际 \(c.debugScreen?.localizedName ?? "-")）")
        c.close(animated: false)
    }

    var i = 0
    Timer.scheduledTimer(withTimeInterval: 0.42, repeats: true) { timer in
        guard i < steps.count else {
            timer.invalidate()
            print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 项通过，\(failed) 项失败")
            exit(failed == 0 ? 0 : 1)
        }
        print("▸ " + steps[i].0)
        steps[i].1()
        i += 1
        // 一步 = 一次按键：送一个空事件走一遍事件循环。撤销是按事件分组的，只靠定时器的话上一步的修改和下一步的并成一组
        // （有没有别的事件正好进来看运气，撤销那几项就时过时不过）
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            NSApp.postEvent(e, atStart: false)
        }
    }
}
