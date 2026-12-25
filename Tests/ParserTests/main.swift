// Tests/ParserTests/main.swift — 应用目录 + 中文指令解析的命令行测试（使用本机真实应用目录，不做任何桌面操作）
import Cocoa

// MARK: - 扫描

let catalog = AppCatalog.shared
let scanT0 = CFAbsoluteTimeGetCurrent()
catalog.reloadSync()
let scanMs = (CFAbsoluteTimeGetCurrent() - scanT0) * 1000
print("== 应用目录：\(catalog.entries.count) 个应用，扫描耗时 \(String(format: "%.1f", scanMs)) ms")
print("   默认浏览器：\(catalog.defaultBrowser.map { "\($0.displayName) (\($0.bundleID ?? "-"))" } ?? "无")")

let keyApps: [(String, String)] = [
    ("微信", "com.tencent.xinWeChat"), ("飞书", "com.electron.lark"), ("访达", "com.apple.finder"),
    ("系统设置", "com.apple.systempreferences"), ("网易云音乐", "com.netease.163music"), ("Chrome", "com.google.Chrome"),
    ("VS Code", "com.microsoft.VSCode"), ("调度中心", "com.apple.exposelauncher"), ("微信读书", "com.tencent.weread"),
    ("备忘录", "com.apple.Notes"), ("ChatGPT", "com.openai.codex"),
]
for (label, id) in keyApps {
    if let e = catalog.entry(bundleID: id) {
        print("   [\(label)] displayName=\(e.displayName)  names=\(e.names.joined(separator: " / "))")
    } else {
        print("   [\(label)] 未安装 (\(id))")
    }
}
print("   contextualStrings(30): \(catalog.contextualStrings(limit: 30).joined(separator: "、"))")

// MARK: - 断言工具

enum Exp {
    case open(String)
    case quit(String, Bool)
    case hide(String)
    case win(WindowAction, String?)
    case sys(SystemAction)
    case search(String)
    case url(String)
    case unresolved(String?)
    case unknown
}

let browserID = catalog.defaultBrowser?.bundleID ?? "?"

func appIs(_ e: AppEntry, _ key: String) -> Bool {
    if key == "@browser" { return e.bundleID == browserID }
    return e.bundleID?.lowercased() == key.lowercased() || e.displayName == key
}

func check(_ c: Command, _ e: Exp) -> Bool {
    switch (c, e) {
    case (.openApp(let a), .open(let k)): return appIs(a, k)
    case (.quitApp(let a, let f), .quit(let k, let ef)): return appIs(a, k) && f == ef
    case (.hideApp(let a), .hide(let k)): return appIs(a, k)
    case (.window(let w, let a), .win(let ew, let k)):
        guard w == ew else { return false }
        if let k { return a.map { appIs($0, k) } ?? false }
        return a == nil
    case (.system(let s), .sys(let es)): return s == es
    case (.webSearch(let q), .search(let eq)): return q == eq
    case (.openURL(let u), .url(let eu)): return u.absoluteString == eu
    case (.unresolved(_, let r), .unresolved(let sub)): return sub.map { r.contains($0) } ?? true
    case (.unknown, .unknown): return true
    default: return false
    }
}

func show(_ c: Command) -> String {
    switch c {
    case .openApp(let a): return "openApp(\(a.bundleID ?? a.displayName))"
    case .quitApp(let a, let f): return "quitApp(\(a.bundleID ?? a.displayName), force: \(f))"
    case .hideApp(let a): return "hideApp(\(a.bundleID ?? a.displayName))"
    case .window(let w, let a): return "window(.\(w.rawValue), app: \(a.map { $0.bundleID ?? $0.displayName } ?? "nil"))"
    case .system(let s): return "system(\(s))"
    case .webSearch(let q): return "webSearch(\(q))"
    case .openURL(let u): return "openURL(\(u.absoluteString))"
    case .unresolved(_, let r): return "unresolved(\(r))"
    case .unknown(let t): return "unknown(\(t))"
    }
}

func show(_ e: Exp) -> String {
    switch e {
    case .open(let k): return "openApp(\(k))"
    case .quit(let k, let f): return "quitApp(\(k), force: \(f))"
    case .hide(let k): return "hideApp(\(k))"
    case .win(let w, let k): return "window(.\(w.rawValue), app: \(k ?? "nil"))"
    case .sys(let s): return "system(\(s))"
    case .search(let q): return "webSearch(\(q))"
    case .url(let u): return "openURL(\(u))"
    case .unresolved(let s): return "unresolved(…\(s ?? "")…)"
    case .unknown: return "unknown"
    }
}

let parser = CommandParser()
var total = 0
var passed = 0
var allInputs: [(String, VoiceContextKind)] = []

func t(_ input: String, _ ctx: VoiceContextKind, _ exps: Exp...) {
    total += 1
    allInputs.append((input, ctx))
    let r = parser.parse(input, context: ctx)
    let ok = r.count == exps.count && zip(r, exps).allSatisfy { check($0, $1) }
    if ok {
        passed += 1
    } else {
        print("✗ [\(ctx.rawValue)] 「\(input)」")
        print("    期望: \(exps.map(show).joined(separator: " ; "))")
        print("    实际: \(r.map(show).joined(separator: " ; "))")
    }
}

func d(_ input: String, _ exps: Exp...) { t2(input, .desktop, exps) }
func w(_ input: String, _ exps: Exp...) { t2(input, .window, exps) }
/// 长按的是浏览器窗口
func b(_ input: String, _ exps: Exp...) { t2(input, .window, exps, tabbed: true) }
/// 长按的是全屏窗口的标题栏
func f(_ input: String, _ exps: Exp...) { t2(input, .window, exps, fullScreen: true) }
func t2(_ input: String, _ ctx: VoiceContextKind, _ exps: [Exp], tabbed: Bool = false, fullScreen: Bool = false) {
    total += 1
    allInputs.append((input, ctx))
    let r = parser.parse(input, context: ctx, tabbed: tabbed, fullScreen: fullScreen)
    let ok = r.count == exps.count && zip(r, exps).allSatisfy { check($0, $1) }
    if ok {
        passed += 1
    } else {
        print("✗ [\(ctx.rawValue)] 「\(input)」")
        print("    期望: \(exps.map(show).joined(separator: " ; "))")
        print("    实际: \(r.map(show).joined(separator: " ; "))")
    }
}

let WX = "com.tencent.xinWeChat", QQ = "com.tencent.qq", FS = "com.electron.lark", DD = "com.alibaba.DingTalkMac"
let WY = "com.netease.163music", TM = "com.tencent.meeting", QW = "com.tencent.WeWorkMac", WR = "com.tencent.weread"
let CH = "com.google.Chrome", ED = "com.microsoft.edgemac", VS = "com.microsoft.VSCode", DB = "com.bot.pc.doubao"
let GPT = "ChatGPT", SET = "com.apple.systempreferences", FD = "com.apple.finder", TERM = "com.apple.Terminal"
let NOTE = "com.apple.Notes"

print("\n== 解析用例")

// MARK: 打开应用
d("打开微信", .open(WX))
d("打开QQ", .open(QQ))
d("打开飞书", .open(FS))
d("启动钉钉", .open(DD))
d("打开网易云音乐", .open(WY))
d("打开网易云", .open(WY))
d("运行腾讯会议", .open(TM))
d("打开企业微信", .open(QW))
d("打开微信读书", .open(WR))
d("打开谷歌浏览器", .open(CH))
d("打开Chrome", .open(CH))
d("打开谷歌", .open(CH))
d("打开微软浏览器", .open(ED))
d("打开浏览器", .open("@browser"))
d("打开VS Code", .open(VS))
d("打开vscode", .open(VS))
d("打开 Visual Studio Code", .open(VS))
d("打开代码编辑器", .open(VS))
d("打开豆包", .open(DB))
d("打开ChatGPT", .open(GPT))
d("打开GPT", .open(GPT))
d("打开设置", .open(SET))
d("打开系统偏好设置", .open(SET))
d("打开终端", .open(TERM))
d("打开命令行", .open(TERM))
d("打开访达", .open(FD))
d("打开Finder", .open(FD))
d("打开文件管理器", .open(FD))
d("打开备忘录", .open(NOTE))
d("打开笔记", .open(NOTE))
d("打开短信", .open("com.apple.MobileSMS"))
d("打开相册", .open("com.apple.Photos"))
d("打开音乐", .open("com.apple.Music"))
d("打开日历", .open("com.apple.iCal"))
d("打开提醒事项", .open("com.apple.reminders"))
d("打开邮件", .open("com.apple.mail"))
d("打开地图", .open("com.apple.Maps"))
d("打开计算器", .open("com.apple.calculator"))
d("打开应用商店", .open("com.apple.AppStore"))
d("打开任务管理器", .open("com.apple.ActivityMonitor"))
d("打开活动监视器", .open("com.apple.ActivityMonitor"))
d("打开预览", .open("com.apple.Preview"))
d("打开文本编辑", .open("com.apple.TextEdit"))
d("打开word", .open("com.microsoft.Word"))
d("打开表格", .open("com.microsoft.Excel"))
d("打开Excel", .open("com.microsoft.Excel"))
d("打开PPT", .open("com.microsoft.Powerpoint"))
d("打开幻灯片", .open("com.microsoft.Powerpoint"))
d("打开百度网盘", .open("com.baidu.netdisk"))
d("打开阿里云盘", .open("com.alicloud.smartdrive"))
d("打开小红书", .open("com.xingin.discover"))
d("打开剪映", .open("com.lemon.lvpro"))
d("打开Xcode", .open("com.apple.dt.Xcode"))
d("打开天气", .open("com.apple.weather"))
d("打开微信app", .open(WX))
d("帮我打开一下微信吧", .open(WX))
d("请启动飞书", .open(FS))
d("能不能帮我打开钉钉", .open(DD))
d("切换到微信", .open(WX))
d("切到钉钉", .open(DD))
d("去微信", .open(WX))
d("开一下QQ", .open(QQ))
d("今天打开微信", .open(WX))
d("打开微信给张三发消息", .open(WX))
d("微信", .open(WX))
d("飞书吧", .open(FS))
w("Chrome", .open(CH))
w("打开微信", .open(WX))

// MARK: 同音 / 近音
d("打开威信", .open(WX))
d("打开非书", .open(FS))
d("打开顶顶", .open(DD))
d("打开起业微信", .open(QW))
d("打开企业威信", .open(QW))
d("打开网易云因乐", .open(WY))
d("打开网易匀音乐", .open(WY))
d("打开腾讯会义", .open(TM))
d("打开备望录", .open(NOTE))

// MARK: 退出 / 隐藏
d("关闭微信", .quit(WX, false))
d("退出飞书", .quit(FS, false))
d("关掉QQ", .quit(QQ, false))
d("把微信关掉", .quit(WX, false))
d("微信关了", .quit(WX, false))
d("微信退出", .quit(WX, false))
d("杀掉钉钉", .quit(DD, false))
d("干掉网易云音乐", .quit(WY, false))
d("结束腾讯会议", .quit(TM, false))
d("强制退出微信", .quit(WX, true))
d("强退飞书", .quit(FS, true))
d("把QQ强制关闭", .quit(QQ, true))
w("关闭微信", .quit(WX, false))
d("隐藏微信", .hide(WX))
d("把飞书藏起来", .hide(FS))

// MARK: 复合句
d("打开微信和QQ", .open(WX), .open(QQ))
d("打开微信、QQ和飞书", .open(WX), .open(QQ), .open(FS))
d("关闭微信然后打开飞书", .quit(WX, false), .open(FS))
d("把微信和QQ都关掉", .quit(WX, false), .quit(QQ, false))
d("关闭微信和QQ", .quit(WX, false), .quit(QQ, false))
d("关闭微信再打开飞书", .quit(WX, false), .open(FS))
d("打开微信然后放左边", .open(WX), .win(.leftHalf, WX))
d("打开飞书，然后锁屏", .open(FS), .sys(.lockScreen))
d("微信放左边，飞书放右边", .win(.leftHalf, WX), .win(.rightHalf, FS))
d("微信和QQ", .open(WX), .open(QQ))
d("打开 微信 QQ", .open(WX), .open(QQ))
d("静音然后锁屏", .sys(.mute), .sys(.lockScreen))
d("打开网易云音乐然后音量调到50", .open(WY), .sys(.setVolume(50)))
d("关闭微信再打开", .quit(WX, false), .open(WX))

// MARK: 应用 + 窗口动作
d("把微信放左边", .win(.leftHalf, WX))
d("微信靠右", .win(.rightHalf, WX))
d("微信最大化", .win(.maximize, WX))
d("让飞书全屏", .win(.enterFullScreen, FS))
d("把QQ移到另一个屏幕", .win(.nextDisplay, QQ))
d("把Chrome放到左上角", .win(.topLeft, CH))
d("关闭微信窗口", .win(.close, WX))
d("把钉钉最小化", .win(.minimize, DD))
d("Chrome新建标签页", .win(.newTab, CH))

// MARK: 窗口上下文
w("靠左", .win(.leftHalf, nil))
w("放右边", .win(.rightHalf, nil))
w("左半屏", .win(.leftHalf, nil))
w("右半边", .win(.rightHalf, nil))
w("上半屏", .win(.topHalf, nil))
w("靠下", .win(.bottomHalf, nil))
w("左上角", .win(.topLeft, nil))
w("右上", .win(.topRight, nil))
w("左下角", .win(.bottomLeft, nil))
w("右下角", .win(.bottomRight, nil))
w("左三分之一", .win(.leftThird, nil))
w("中间三分之一", .win(.centerThird, nil))
w("右三分之一", .win(.rightThird, nil))
w("左边三分之二", .win(.leftTwoThirds, nil))
w("右三分之二", .win(.rightTwoThirds, nil))
w("左1/3", .win(.leftThird, nil))
w("最大化", .win(.maximize, nil))
w("铺满", .win(.maximize, nil))
w("放大一点", .win(.maximize, nil))
w("全屏", .win(.enterFullScreen, nil))
w("退出全屏", .win(.exitFullScreen, nil))
w("取消全屏", .win(.exitFullScreen, nil))
w("切换全屏", .win(.toggleFullScreen, nil))
w("居中", .win(.center, nil))
w("放中间", .win(.center, nil))
w("还原", .win(.restore, nil))
w("变回去", .win(.restore, nil))
w("最小化", .win(.minimize, nil))
w("收起来", .win(.minimize, nil))
w("放到程序坞", .win(.minimize, nil))
w("关闭", .win(.close, nil))
w("关掉这个", .win(.close, nil))
w("关了", .win(.close, nil))
// 全屏窗口：只说「退出」（常被听成「退出去」）= 退出全屏；明说应用 / 程序，或别的退出说法，才退出应用
f("退出", .win(.exitFullScreen, nil))
f("退出去", .win(.exitFullScreen, nil))
f("退出全屏", .win(.exitFullScreen, nil))
f("全屏", .win(.enterFullScreen, nil))
f("退出应用", .win(.quitApp, nil))
f("退出程序", .win(.quitApp, nil))
f("结束", .win(.quitApp, nil))
f("强制退出", .win(.quitApp, nil))
w("退出去", .win(.quitApp, nil))
// 浏览器：只说「关闭」= 关闭标签页；明说窗口 / 应用 / 退出才关窗口、退出浏览器
b("关闭", .win(.closeTab, nil))
b("关掉这个", .win(.closeTab, nil))
b("关了它", .win(.closeTab, nil))
b("关闭窗口", .win(.close, nil))
b("把这个窗口关了", .win(.close, nil))
b("关闭应用", .win(.quitApp, nil))
b("退出", .win(.quitApp, nil))
b("关闭标签页", .win(.closeTab, nil))
w("退出", .win(.quitApp, nil))
w("退出这个应用", .win(.quitApp, nil))
w("隐藏", .win(.hideApp, nil))
w("移到另一个屏幕", .win(.nextDisplay, nil))
w("移到iPad", .win(.nextDisplay, nil))
w("换个屏幕", .win(.nextDisplay, nil))
w("新建窗口", .win(.newWindow, nil))
w("新标签页", .win(.newTab, nil))
w("关闭标签页", .win(.closeTab, nil))
w("刷新", .win(.reload, nil))
w("重新加载", .win(.reload, nil))
w("帮我把这个窗口放到左边", .win(.leftHalf, nil))
w("把它移到左边去", .win(.leftHalf, nil))
w("最大化然后打开微信", .win(.maximize, nil), .open(WX))
w("锁屏", .sys(.lockScreen))
w("打开深色模式", .sys(.darkMode(true)))
w("微信", .open(WX))

// MARK: 桌面上下文的裸窗口指令
d("最大化", .win(.maximize, nil))
d("靠左", .win(.leftHalf, nil))
d("关闭", .unresolved("要关闭哪个应用"))
d("退出", .unresolved("要退出哪个应用"))
d("关闭窗口", .win(.close, nil))
d("打开", .unresolved("要打开哪个应用"))

// MARK: 系统指令
d("打开调度中心", .sys(.missionControl))
d("调度中心", .sys(.missionControl))
d("显示所有窗口", .sys(.missionControl))
d("三指上滑", .sys(.missionControl))
d("应用窗口", .sys(.appExpose))
d("三指下滑", .sys(.appExpose))
d("显示桌面", .sys(.showDesktop))
d("回到桌面", .sys(.showDesktop))
d("启动台", .sys(.launchpad))
d("打开启动台", .sys(.launchpad))
d("所有应用", .sys(.launchpad))
d("左边的桌面", .sys(.spaceLeft))
d("上一个桌面", .sys(.spaceLeft))
d("往左切", .sys(.spaceLeft))
d("三指右滑", .sys(.spaceLeft))
d("切到右边", .sys(.spaceRight))
d("下一个桌面", .sys(.spaceRight))
d("三指左滑", .sys(.spaceRight))
d("切换到桌面2", .sys(.space(2)))
d("第三个桌面", .sys(.space(3)))
d("去桌面三", .sys(.space(3)))
d("切到第二个桌面", .sys(.space(2)))
d("锁屏", .sys(.lockScreen))
d("锁定屏幕", .sys(.lockScreen))
d("锁定电脑", .sys(.lockScreen))
d("截屏", .sys(.screenshot))
d("截个图", .sys(.screenshot))
d("屏幕截图", .sys(.screenshot))
d("关闭显示器", .sys(.sleepDisplay))
d("息屏", .sys(.sleepDisplay))
d("关屏幕", .sys(.sleepDisplay))

// MARK: 音量 / 外观
d("音量调大", .sys(.volumeUp))
d("大一点", .sys(.volumeUp))
d("大声点", .sys(.volumeUp))
d("调高", .sys(.volumeUp))
d("声音小一点", .sys(.volumeDown))
d("小声点", .sys(.volumeDown))
d("音量调小", .sys(.volumeDown))
d("静音", .sys(.mute))
d("取消静音", .sys(.unmute))
d("打开声音", .sys(.unmute))
d("音量调到50", .sys(.setVolume(50)))
d("音量百分之三十", .sys(.setVolume(30)))
d("音量五十", .sys(.setVolume(50)))
d("把音量调到二十", .sys(.setVolume(20)))
d("音量调到百分之七十五", .sys(.setVolume(75)))
d("把音量调到最大", .sys(.setVolume(100)))
d("音量调高到80", .sys(.setVolume(80)))
d("打开深色模式", .sys(.darkMode(true)))
d("深色模式", .sys(.darkMode(true)))
d("暗黑模式", .sys(.darkMode(true)))
d("夜间模式", .sys(.darkMode(true)))
d("关闭深色模式", .sys(.darkMode(false)))
d("浅色模式", .sys(.darkMode(false)))
d("日间模式", .sys(.darkMode(false)))
d("切换深色模式", .sys(.darkMode(nil)))
d("切换外观", .sys(.darkMode(nil)))
d("调亮一点屏幕", .unresolved("亮度"))

// MARK: 网页
d("搜索天气怎么样", .search("天气怎么样"))
d("搜索天气", .search("天气"))
d("搜一下周杰伦", .search("周杰伦"))
d("百度一下苹果发布会", .search("苹果发布会"))
d("谷歌一下swift concurrency", .search("swift concurrency"))
d("查一下明天的天气", .search("明天的天气"))
d("帮我查北京到上海的高铁", .search("北京到上海的高铁"))
d("搜索苹果和香蕉的区别", .search("苹果和香蕉的区别"))
d("搜索三天之后的天气", .search("三天之后的天气"))
d("搜索天气然后打开微信", .search("天气"), .open(WX))
d("打开github.com", .url("https://github.com"))
d("打开网站apple.com", .url("https://apple.com"))
d("打开www.baidu.cn", .url("https://www.baidu.cn"))
d("打开百度点com", .url("https://baidu.com"))
d("打开 github 点 com", .url("https://github.com"))
d("打开百度", .url("https://www.baidu.com"))
d("打开网站 B站", .url("https://www.bilibili.com"))

// MARK: 找不到 / 无法理解 / 误判防护
d("打开王者荣耀", .unresolved("王者荣耀"))
d("关闭王者荣耀", .unresolved("王者荣耀"))
d("打开QQ音乐", .unresolved("QQ音乐"))
d("打开猫和老鼠", .unresolved("猫和老鼠"))
d("打开蓝牙", .unresolved("蓝牙"))
d("今天天气不错", .unknown)
d("天气怎么样", .unknown)
d("你好", .unknown)
d("嗯", .unknown)
d("")
d("   ")
w("今天左边有人", .unknown)

// MARK: 补充：口语变体 / 同音陷阱 / 继承
d("打开放大器", .open("com.apple.Magnifier"))
d("放大", .win(.maximize, nil))
d("把访达放大", .win(.maximize, FD))
d("访达", .open(FD))
d("打开微信的朋友圈", .open(WX))
d("打开safari", .open("com.apple.Safari"))
d("关闭浏览器", .quit("@browser", false))
d("把浏览器放右边", .win(.rightHalf, "@browser"))
d("退出全部应用", .unresolved("要退出哪个应用"))
d("我想看看所有窗口", .sys(.missionControl))
d("回到上一个桌面", .sys(.spaceLeft))
d("切换到第一个桌面", .sys(.space(1)))
d("三号桌面", .sys(.space(3)))
d("切到右边的桌面", .sys(.spaceRight))
d("音量调到一百", .sys(.setVolume(100)))
d("声音太大了", .sys(.volumeDown))
d("打开微信然后最大化", .open(WX), .win(.maximize, WX))
d("打开微信并最大化", .open(WX), .win(.maximize, WX))
d("把微信和飞书都隐藏", .hide(WX), .hide(FS))
d("隐藏微信和QQ", .hide(WX), .hide(QQ))
w("强制退出", .win(.quitApp, nil))
d("强制退出", .unresolved("要退出哪个应用"))
d("退出微信读书", .quit(WR, false))
d("关闭企业微信", .quit(QW, false))
d("打开谷歌然后搜索天气", .open(CH), .search("天气"))
w("打开新标签页", .win(.newTab, nil))
w("打开新窗口", .win(.newWindow, nil))
d("关闭这个窗口", .win(.close, nil))
d("把这个窗口关了", .win(.close, nil))
d("隐藏", .win(.hideApp, nil))
d("打开设置然后切换到深色模式", .open(SET), .sys(.darkMode(true)))
d("微信放到右边去", .win(.rightHalf, WX))
d("微信窗口放右边", .win(.rightHalf, WX))
d("把飞书的窗口关掉", .win(.close, FS))
d("打开 Microsoft Word", .open("com.microsoft.Word"))
d("打开WPS", .open("com.kingsoft.wpsoffice.mac"))
d("打开向日葵", .open("com.oray.sunlogin.macclient"))
d("打开截屏", .sys(.screenshot))
d("关闭蓝牙", .unresolved("蓝牙"))
d("打开QQ和微信读书", .open(QQ), .open(WR))
d("open wechat", .open(WX))
d("我想听网易云", .open(WY))
d("看看日历", .open("com.apple.iCal"))
d("再次打开微信", .open(WX))
d("ＱＱ", .open(QQ))
d("打开微信。", .open(WX))
d("打开微信，谢谢", .open(WX))
d("嗯，打开微信", .open(WX))
w("全屏显示", .win(.enterFullScreen, nil))
w("关闭全屏", .win(.exitFullScreen, nil))
w("放到右下角", .win(.bottomRight, nil))
w("移到左边三分之一", .win(.leftThird, nil))
w("左边三分之一", .win(.leftThird, nil))
d("把微信放到桌面2", .unresolved("其他桌面"))
d("mission control", .sys(.missionControl))
d("app exposé", .sys(.appExpose))
d("看桌面", .sys(.showDesktop))
d("应用程序列表", .sys(.launchpad))
d("左边桌面", .sys(.spaceLeft))
d("前一个桌面", .sys(.spaceLeft))
d("向左切换", .sys(.spaceLeft))
d("往右切", .sys(.spaceRight))
d("截图", .sys(.screenshot))
d("小一点", .sys(.volumeDown))
d("进入微信", .open(WX))
w("左侧", .win(.leftHalf, nil))
w("左半边", .win(.leftHalf, nil))
w("上半部分", .win(.topHalf, nil))
w("下半屏", .win(.bottomHalf, nil))
w("左上", .win(.topLeft, nil))
w("右下", .win(.bottomRight, nil))
w("占满屏幕", .win(.maximize, nil))
w("撑满", .win(.maximize, nil))
w("进入全屏", .win(.enterFullScreen, nil))
w("复原", .win(.restore, nil))
w("恢复", .win(.restore, nil))
w("缩小", .win(.minimize, nil))
w("退出程序", .win(.quitApp, nil))
w("下一个屏幕", .win(.nextDisplay, nil))
w("移到外接显示器", .win(.nextDisplay, nil))
w("新标签", .win(.newTab, nil))
w("关闭标签", .win(.closeTab, nil))
w("关闭这个", .win(.close, nil))
w("关闭窗口", .win(.close, nil))
d("最小化", .win(.minimize, nil))
d("关掉", .unresolved("要关闭哪个应用"))

// MARK: 普通句子不应被误判为指令
let ordinary = ["我今天很开心", "明天会下雨吗", "这个东西多少钱", "你叫什么名字", "帮我写一封邮件", "给妈妈打电话",
                "提醒我明天开会", "现在几点了", "我饿了", "讲个笑话", "天气预报说明天有雨", "这首歌真好听",
                "我想买个手机", "股市今天涨了", "他在看书", "帮我翻译一下这句话", "今天的新闻有什么", "好的",
                "我想看故事", "手机没电了", "去吃饭吧", "表哥来了", "飞速发展", "信息量很大", "开会去", "这是什么"]
for s in ordinary { d(s, .unknown) }
// 同音陷阱：苹果自带应用的常用词名字不做 2 音节同音匹配
d("打开手机", .unresolved("手机"))
d("打开表哥", .unresolved("表哥"))

// MARK: 读音近似：识别器把英文应用名听岔（只用每台 Mac 都有的系统应用）
d("打开Safary", .open("com.apple.Safari"))
d("打开 Fainder", .open(FD))
d("关闭Safary", .quit("com.apple.Safari", false))
d("打开Zorblax", .unresolved("Zorblax"))
d("打开HD", .unresolved("HD"))

// 诊断：普通句与指令词里出现的「非精确」应用命中（仅打印，人工审阅同音误触）
do {
    var probes = ordinary + CommandParser.vocabulary
    probes += ["放大", "放大一点", "全屏截图", "左上角", "新建标签页", "关闭标签页", "移到另一个屏幕", "三指上滑", "大声点",
               "打开声音", "息屏", "启动台", "居中", "还原", "收起来", "刷新", "锁定屏幕", "回到桌面", "下一个桌面"]
    var hits: [String] = []
    for p in probes {
        let n = NormText(p)
        if let sm = catalog.findSpan(in: n), !sm.isExact {
            hits.append("「\(p)」→\(sm.match.entry.displayName)(\(sm.match.matchedName))")
        }
    }
    print("   [诊断] 同音命中 \(hits.count) 处：\(hits.joined(separator: "，"))")
}

print("\n== AppCatalog.match / find")
var mTotal = 0, mPassed = 0
func m(_ text: String, _ expect: String?) {
    mTotal += 1
    let r = catalog.match(text)
    let ok: Bool
    if let expect { ok = r.map { appIs($0.entry, expect) } ?? false } else { ok = r == nil }
    if ok { mPassed += 1 } else {
        print("✗ match(「\(text)」) 期望 \(expect ?? "nil") 实际 \(r.map { "\($0.entry.bundleID ?? $0.entry.displayName) score=\(String(format: "%.2f", $0.score)) via \($0.matchedName)" } ?? "nil")")
    }
}
m("微信", WX)
m("威信", WX)
m("非书", FS)
m("顶顶", DD)
m("vs code", VS)
m("VSCode", VS)
m("Ｖｓ　Ｃｏｄｅ", VS)
m("打开企业微信", QW)
m("微信读书", WR)
m("系统设置", SET)
m("访达", FD)
m("打开深色模式", nil)
m("搜索天气", nil)
m("今天天气不错", nil)
m("深色模式", nil)
m("最大化", nil)

func f(_ s: String, _ expectID: String, _ expectText: String) {
    mTotal += 1
    if let (am, r) = catalog.find(in: s), appIs(am.entry, expectID), String(s[r]) == expectText { mPassed += 1 }
    else {
        let got = catalog.find(in: s).map { "\($0.0.entry.bundleID ?? "-") 「\(String(s[$0.1]))」" } ?? "nil"
        print("✗ find(in:「\(s)」) 期望 \(expectID)「\(expectText)」 实际 \(got)")
    }
}
f("打开企业微信", QW, "企业微信")
f("打开微信读书", WR, "微信读书")
f("帮我打开威信吧", WX, "威信")
f("打开 VS Code 然后", VS, "VS Code")
f("把网易云音乐关掉", WY, "网易云音乐")

// MARK: - 性能

print("\n== 性能")
let reps = 20
var pt0 = CFAbsoluteTimeGetCurrent()
for _ in 0..<reps { for (s, c) in allInputs { _ = parser.parse(s, context: c) } }
let parseAvg = (CFAbsoluteTimeGetCurrent() - pt0) * 1000 / Double(reps * allInputs.count)
print("   parse 单句平均 \(String(format: "%.3f", parseAvg)) ms（\(allInputs.count) 句 × \(reps) 轮）")

let probes = ["打开威信", "打开企业微信然后把飞书放左边", "今天天气不错", "打开深色模式", "把网易云因乐关掉", "vs code"]
pt0 = CFAbsoluteTimeGetCurrent()
for _ in 0..<500 { for p in probes { _ = catalog.match(p); _ = catalog.find(in: p) } }
let matchAvg = (CFAbsoluteTimeGetCurrent() - pt0) * 1000 / Double(500 * probes.count * 2)
print("   match/find 单次平均 \(String(format: "%.3f", matchAvg)) ms（\(catalog.entries.count) 个应用）")

pt0 = CFAbsoluteTimeGetCurrent()
catalog.reloadSync()
print("   再次扫描（拼音已缓存）\(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - pt0) * 1000)) ms")

// 后台 reload + 并发读取的线程安全冒烟测试
let group = DispatchGroup()
for k in 0..<8 {
    DispatchQueue.global().async(group: group) {
        for _ in 0..<200 { _ = catalog.match(k % 2 == 0 ? "威信" : "飞书"); _ = catalog.entries.count }
    }
}
let sem = DispatchSemaphore(value: 0)
catalog.reload { sem.signal() }
group.wait()
// reload 的 completion 在主线程；命令行里手动转动主运行循环等待它
while sem.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
print("   并发读取 + 后台 reload：OK（\(catalog.entries.count) 个应用）")

print("\n== 汇总：解析 \(passed)/\(total)，目录匹配 \(mPassed)/\(mTotal)")
exit(passed == total && mPassed == mTotal ? 0 : 1)
