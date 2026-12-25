// CommandParser.swift — 中文语音指令解析（规则式）
//
// 流程：预处理 → 按强分隔（标点 / 然后 / 接着…）切段 → 段内按弱分隔（和 / 跟 / 再 / 、/ 空格…）试切分
//      （两边都能独立成指令才切）→ 每个小片依次尝试：网址 → 搜索 → 系统指令 → 应用(+动作) → 无应用的动作
//      → 跨片继承（「打开微信和QQ」「把微信和QQ都关掉」「打开微信然后放左边」）→ 按上下文落成 Command。
//
// 中文数字只在数字语境中转换（音量 / 第N个桌面 / 桌面N / 百分之N），不做全局替换，避免把「百度网盘」变成「100度网盘」。
import Foundation

// MARK: - 短语表

/// 短语表：按首字符建倒排；scan 时全局「最长优先、互不重叠」地找出所有短语
struct PhraseTable<V> {
    struct Hit {
        let start: Int
        let end: Int
        let value: V
        var length: Int { end - start }
    }

    private var byFirst: [UInt32: [([UInt32], V)]] = [:]
    private(set) var phrases: [String] = []

    init(_ pairs: [(String, V)]) {
        var seen = Set<String>()
        for (s, v) in pairs {
            let p = NormText(s).scalars
            guard let f = p.first else { continue }
            guard seen.insert(NormText.string(p)).inserted else { continue }   // 同一短语先出现者优先
            byFirst[f, default: []].append((p, v))
            phrases.append(s)
        }
        for k in Array(byFirst.keys) { byFirst[k]!.sort { $0.0.count > $1.0.count } }
    }

    func scan(_ s: [UInt32], _ lo: Int = 0, _ hi: Int? = nil) -> [Hit] {
        let hi = hi ?? s.count
        guard lo < hi else { return [] }
        var all: [Hit] = []
        for i in lo..<hi {
            guard let list = byFirst[s[i]] else { continue }
            for (p, v) in list {
                let L = p.count
                if i + L > hi { continue }
                var ok = true
                var k = 1
                while k < L { if s[i + k] != p[k] { ok = false; break }; k += 1 }
                if ok { all.append(Hit(start: i, end: i + L, value: v)) }
            }
        }
        if all.count <= 1 { return all }
        all.sort { $0.length != $1.length ? $0.length > $1.length : $0.start < $1.start }
        var used = [Bool](repeating: false, count: hi - lo)
        var chosen: [Hit] = []
        for h in all {
            var free = true
            for x in h.start..<h.end where used[x - lo] { free = false; break }
            if !free { continue }
            for x in h.start..<h.end { used[x - lo] = true }
            chosen.append(h)
        }
        return chosen.sorted { $0.start < $1.start }
    }

    /// 整段恰好是表中某个短语
    func whole(_ s: [UInt32]) -> V? {
        guard let f = s.first, let list = byFirst[f] else { return nil }
        return list.first(where: { $0.0 == s })?.1
    }
}

/// 抽取结果：命中的短语 + 去掉短语与填充词后剩下的「实义」字符下标
private struct Extraction<V> {
    var hits: [PhraseTable<V>.Hit]
    var leftover: [Int]
}

private func extract<V>(_ s: [UInt32], _ lo: Int, _ hi: Int, _ table: PhraseTable<V>, _ fillers: PhraseTable<Bool>) -> Extraction<V> {
    guard lo < hi else { return Extraction(hits: [], leftover: []) }
    let hits = table.scan(s, lo, hi)
    var covered = [Bool](repeating: false, count: hi - lo)
    for h in hits { for x in h.start..<h.end { covered[x - lo] = true } }
    var x = lo
    while x < hi {
        if covered[x - lo] { x += 1; continue }
        var y = x
        while y < hi && !covered[y - lo] { y += 1 }
        for f in fillers.scan(s, x, y) { for z in f.start..<f.end { covered[z - lo] = true } }
        x = y
    }
    return Extraction(hits: hits, leftover: (lo..<hi).filter { !covered[$0 - lo] })
}

// MARK: - 词典

private enum Act: Equatable {
    case open, close, quit, forceQuit, hide
    case win(WindowAction)
}

private enum Lex {
    static let open = ["打开", "打开一下", "启动", "运行", "开启", "开", "切换到", "切换至", "切到", "换到", "进入", "去",
                       "回到", "跳到", "转到", "显示", "激活", "调出", "呼出", "唤起", "叫出", "用", "看看", "看", "听",
                       "open", "launch", "start"]
    static let close = ["关闭", "关掉", "关了", "关上", "关", "关闭这个", "关掉这个", "关了这个", "关了它", "关掉它", "关闭它", "close"]
    static let quit = ["退出", "退出应用", "退出程序", "退出软件", "退出这个应用", "退出这个程序", "退出当前应用", "退了", "退掉",
                       "结束", "结束程序", "结束应用", "结束进程", "杀掉", "杀死", "杀了", "干掉", "停掉",
                       "关闭应用", "关闭程序", "关闭软件", "关掉应用", "关掉程序", "关闭这个应用", "关掉这个应用", "关闭这个程序", "quit"]
    static let force = ["强制退出", "强制关闭", "强行退出", "强行关闭", "强退", "强关", "强制结束", "强杀", "强制杀掉",
                        "强制关掉", "强制退出应用", "强制退出这个应用", "forcequit"]
    static let hide = ["隐藏", "隐藏起来", "藏起来", "藏起", "藏一下", "隐藏应用", "隐藏这个应用", "隐藏程序", "hide"]
    static let explicitClose = ["关闭窗口", "关掉窗口", "关了窗口", "关窗口", "关闭这个窗口", "关掉这个窗口", "关了这个窗口",
                                "关闭当前窗口", "关掉当前窗口", "关闭此窗口"]

    static let window: [(WindowAction, [String])] = [
        (.leftHalf, ["靠左", "左边", "放左边", "放到左边", "放在左边", "移到左边", "移到左侧", "挪到左边", "左半屏", "左半边",
                     "左半部分", "左半", "左侧", "左分屏", "往左放", "贴左边", "靠左边", "靠左侧", "左边半屏", "切到左边", "去左边", "左边一半"]),
        (.rightHalf, ["靠右", "右边", "放右边", "放到右边", "放在右边", "移到右边", "移到右侧", "挪到右边", "右半屏", "右半边",
                      "右半部分", "右半", "右侧", "右分屏", "往右放", "贴右边", "靠右边", "靠右侧", "右边半屏", "切到右边", "去右边", "右边一半"]),
        (.topHalf, ["靠上", "上半屏", "上半部分", "上半边", "上半", "上边", "上面", "放上面", "放到上面", "移到上面", "顶部",
                    "上方", "靠上边", "放到顶部", "上半部"]),
        (.bottomHalf, ["靠下", "下半屏", "下半部分", "下半边", "下半", "下边", "下面", "放下面", "放到下面", "移到下面", "底部",
                       "下方", "靠下边", "放到底部", "下半部"]),
        (.topLeft, ["左上角", "左上", "左上方", "左上边"]),
        (.topRight, ["右上角", "右上", "右上方", "右上边"]),
        (.bottomLeft, ["左下角", "左下", "左下方", "左下边"]),
        (.bottomRight, ["右下角", "右下", "右下方", "右下边"]),
        (.leftThird, ["左三分之一", "左边三分之一", "左侧三分之一", "左边的三分之一", "左侧的三分之一"]),
        (.centerThird, ["中间三分之一", "中间的三分之一", "居中三分之一", "中央三分之一"]),
        (.rightThird, ["右三分之一", "右边三分之一", "右侧三分之一", "右边的三分之一", "右侧的三分之一"]),
        (.leftTwoThirds, ["左三分之二", "左边三分之二", "左侧三分之二", "左边的三分之二", "左侧的三分之二"]),
        (.rightTwoThirds, ["右三分之二", "右边三分之二", "右侧三分之二", "右边的三分之二", "右侧的三分之二"]),
        (.maximize, ["最大化", "铺满", "铺满屏幕", "放大", "撑满", "撑满屏幕", "占满屏幕", "占满", "充满屏幕", "填满屏幕", "填满",
                     "最大", "变大", "放到最大", "全部铺满", "铺满整个屏幕", "占满整个屏幕", "maximize"]),
        (.enterFullScreen, ["全屏", "进入全屏", "全屏显示", "全屏模式", "fullscreen"]),
        (.exitFullScreen, ["退出全屏", "取消全屏", "关闭全屏", "关掉全屏", "离开全屏", "退出全屏模式", "不要全屏", "别全屏"]),
        (.toggleFullScreen, ["切换全屏"]),
        (.center, ["居中", "放中间", "放到中间", "放在中间", "移到中间", "中间", "屏幕中间", "居中显示", "正中间", "中央", "center"]),
        (.restore, ["还原", "恢复", "复原", "变回去", "恢复原样", "恢复原状", "还原窗口", "恢复原来的大小", "原来的大小",
                    "回到原来的位置", "恢复原来的位置", "撤销", "变回原样", "restore"]),
        (.minimize, ["最小化", "缩小", "收起来", "收起", "放到程序坞", "收到程序坞", "放到dock", "缩到程序坞", "藏到程序坞",
                     "最小化窗口", "minimize"]),
        (.nextDisplay, ["移到另一个屏幕", "另一个屏幕", "另一块屏幕", "另一个显示器", "另一块显示器", "下一个屏幕", "下一块屏幕",
                        "下一个显示器", "换个屏幕", "换一个屏幕", "换屏幕", "外接显示器", "外接屏幕", "外屏", "副屏", "ipad",
                        "其他屏幕", "其它屏幕", "别的屏幕", "移到外接显示器", "移到ipad", "第二块屏幕", "第二个屏幕", "扩展屏",
                        "另外一个屏幕", "另外一块屏幕", "另一边屏幕"]),
        (.newWindow, ["新建窗口", "新窗口", "打开新窗口", "开个新窗口", "开新窗口", "新开窗口", "新开一个窗口", "新建一个窗口",
                      "打开一个新窗口", "开一个新窗口"]),
        (.newTab, ["新标签", "新标签页", "新建标签", "新建标签页", "打开新标签页", "打开新标签", "新开标签页", "新的标签页",
                   "开个新标签", "开个新标签页", "新建页面", "新开一个标签页", "打开一个新标签页", "新建一个标签页"]),
        (.closeTab, ["关闭标签", "关闭标签页", "关掉标签", "关掉标签页", "关闭这个标签页", "关闭当前标签页", "关闭当前页面",
                     "关掉这个标签页", "关掉当前标签页", "关闭这个标签", "关了标签页", "关闭网页", "关掉网页"]),
        (.reload, ["刷新", "重新加载", "刷新页面", "重载", "重新载入", "刷新网页", "刷新一下", "reload", "refresh"]),
    ]

    private static func windowPairs() -> [(String, Act)] {
        var out: [(String, Act)] = []
        for p in explicitClose { out.append((p, .win(.close))) }
        for (a, ps) in window { for p in ps { out.append((p, .win(a))) } }
        return out
    }

    /// 有应用名时：关闭/关掉（.close）落地为退出应用；句中带「窗口」时改为关闭该应用的窗口
    static let appTable: PhraseTable<Act> = {
        var pairs = windowPairs()
        pairs += force.map { ($0, .forceQuit) }
        pairs += quit.map { ($0, .quit) }
        pairs += close.map { ($0, .close) }
        pairs += hide.map { ($0, .hide) }
        pairs += open.map { ($0, .open) }
        return PhraseTable(pairs)
    }()

    /// 无应用名时：关闭 → 关闭（窗口 / 需追问），退出 → 退出（窗口所属应用 / 需追问）
    static let bareTable: PhraseTable<Act> = {
        var pairs = windowPairs()
        pairs += force.map { ($0, .forceQuit) }
        pairs += quit.map { ($0, .quit) }
        pairs += close.map { ($0, .close) }
        pairs += hide.map { ($0, .hide) }
        pairs += open.map { ($0, .open) }
        return PhraseTable(pairs)
    }()

    /// 剩余文本中可忽略的虚词 / 指代词 / 语气词
    static let fillerWords = [
        "把", "将", "让", "给", "的", "得", "这个", "那个", "这", "那", "当前", "此", "它", "他", "她", "窗口", "应用", "应用程序",
        "程序", "软件", "app", "都", "全都", "去", "来", "到", "上", "点", "一点", "一些", "些", "全部", "所有", "一起", "也",
        "就", "先", "再", "吧", "了", "呗", "啊", "呀", "呢", "哦", "吗", "嘛", "啦", "还有", "和", "跟", "以及", "及", "并",
        "请你", "请", "帮我", "帮忙", "帮", "给我", "麻烦你", "麻烦", "一下", "下", "谢谢你", "谢谢", "现在", "马上", "立刻",
        "立即", "赶紧", "快点", "我", "我要", "我想", "我想要", "你", "您", "再次", "然后", "接着", "里", "中", "个", "一个",
        "过去", "过来", "好吗", "可以吗", "行吗", "能不能", "可不可以", "嗯", "呃", "那就", "客户端",
    ]
    static let fillers = PhraseTable(fillerWords.map { ($0, true) })

    /// 「打开 + 应用」后允许跟随的从句起始字（「打开微信给张三发消息」仍视为打开微信）
    static let clauseStarters: Set<UInt32> = Set("给跟和看查发找搜听播放里中上的并来去帮把用打写聊问登进输选".unicodeScalars.map { $0.value })

    // 系统指令短语
    static let system: [(SystemAction, [String])] = [
        (.missionControl, ["调度中心", "任务控制", "显示所有窗口", "所有窗口", "missioncontrol", "三指上滑", "三指向上滑",
                           "多任务", "多任务视图", "任务视图", "窗口概览", "全部窗口", "显示全部窗口"]),
        (.appExpose, ["应用窗口", "应用程序窗口", "应用的所有窗口", "这个应用的所有窗口", "程序窗口", "appexpose", "appexposé",
                      "应用exposé", "应用expose", "三指下滑", "三指向下滑", "当前应用的窗口", "应用的全部窗口"]),
        (.showDesktop, ["显示桌面", "回到桌面", "看桌面", "返回桌面", "查看桌面", "桌面", "去桌面", "露出桌面", "回桌面", "切到桌面",
                        "切换到桌面", "showdesktop"]),
        (.launchpad, ["启动台", "所有应用", "所有的应用", "全部应用", "应用程序列表", "应用列表", "所有程序", "所有应用程序",
                      "launchpad", "应用程序库", "app库", "应用库", "五指捏合", "全部的应用"]),
        (.spaceLeft, ["左边的桌面", "左边桌面", "左侧桌面", "左侧的桌面", "上一个桌面", "前一个桌面", "往左切", "往左切换", "向左切",
                      "向左切换", "切到左边", "切换到左边", "三指右滑", "三指向右滑", "左边的空间", "上一个空间", "左一个桌面",
                      "上个桌面", "前一个空间"]),
        (.spaceRight, ["右边的桌面", "右边桌面", "右侧桌面", "右侧的桌面", "下一个桌面", "后一个桌面", "往右切", "往右切换", "向右切",
                       "向右切换", "切到右边", "切换到右边", "三指左滑", "三指向左滑", "右边的空间", "下一个空间", "右一个桌面",
                       "下个桌面", "后一个空间"]),
        (.lockScreen, ["锁屏", "锁定屏幕", "锁定电脑", "锁住屏幕", "锁上屏幕", "锁屏幕", "锁电脑", "锁定", "锁上电脑", "锁住电脑",
                       "锁机", "锁定mac", "锁上", "lockscreen"]),
        (.screenshot, ["截屏", "截图", "屏幕截图", "截个图", "截个屏", "截一张图", "截张图", "拍个截图", "屏幕快照", "抓图",
                       "全屏截图", "截一张屏", "screenshot"]),
        (.sleepDisplay, ["关闭显示器", "息屏", "熄屏", "关屏幕", "关闭屏幕", "关掉屏幕", "关屏", "关掉显示器", "屏幕关掉",
                         "显示器关掉", "显示器睡眠", "显示器休眠", "让显示器睡眠", "关显示器", "黑屏", "屏幕关了", "关了屏幕",
                         "屏幕休眠", "让屏幕休眠"]),
    ]
    static let systemTable: PhraseTable<SystemAction> = {
        var pairs: [(String, SystemAction)] = []
        for (a, ps) in system { for p in ps { pairs.append((p, a)) } }
        return PhraseTable(pairs)
    }()
    static let systemFillers = PhraseTable((fillerWords + [
        "打开", "开启", "开", "进入", "显示", "切换到", "切到", "回到", "返回", "看", "看看", "查看", "调出", "呼出", "执行",
        "进行", "来个", "来", "启动", "电脑", "mac", "一下",
    ]).map { ($0, true) })

    // 搜索前缀（小写），长的在前
    static let searchPrefixes: [String] = [
        "在网上搜索一下", "在网上搜索", "在网上搜一下", "在网上搜", "在网上查一下", "在网上查",
        "上网搜索一下", "上网搜索", "上网搜一下", "上网搜", "上网查一下", "上网查",
        "网上搜索一下", "网上搜索", "网上搜一下", "网上搜", "网上查一下", "网上查",
        "用百度搜索一下", "用百度搜索", "用百度搜一下", "用百度搜", "用百度查一下", "用百度查",
        "在百度上搜索", "在百度上搜", "在百度搜索", "在百度搜", "百度一下", "百度搜索一下", "百度搜索", "百度搜一下", "百度搜",
        "用谷歌搜索一下", "用谷歌搜索", "用谷歌搜一下", "用谷歌搜", "在谷歌上搜", "谷歌一下", "谷歌搜索一下", "谷歌搜索", "谷歌搜",
        "用google搜索", "用google搜", "google一下", "google搜索", "google搜",
        "搜索一下", "搜索下", "搜一搜", "搜一下", "搜下", "搜搜", "搜索", "搜",
        "查一下", "查一查", "查下", "查查", "查询一下", "查询", "查找一下", "查找", "查",
        "search for", "search", "google",
    ].sorted { $0.count > $1.count }

    static let politePrefixes = ["请你", "请", "帮我", "帮忙", "麻烦你", "麻烦", "给我", "能不能", "可不可以", "你", "我想要",
                                 "我想", "我要", "可以", "那就", "就", "再"]

    // 全局填充词（只用于系统 / 无应用路径；应用路径在原文上找应用名，不受影响）
    static let anywhereFillers = ["请你", "请", "帮我", "帮忙", "麻烦你", "麻烦", "给我", "一下", "谢谢你", "谢谢", "好吗", "好不好",
                                  "可以吗", "行吗", "行不行", "能不能", "可不可以", "能否", "我想要", "我想", "我要", "嗯", "呃",
                                  "唉", "哎", "嘿", "喂", "您"]
    static let leadingFillers = ["那就", "那么", "那个", "那", "就", "现在", "马上", "立刻", "立即", "赶紧", "快点", "先", "再次",
                                 "再", "然后", "接着", "并且", "还有", "和", "以及", "并", "也", "你"]
    static let trailingFillers = ["了吗", "好了", "就行", "就好", "吧", "啊", "呀", "呢", "哦", "吗", "嘛", "喔", "哈", "啦"]

    // 强分隔（无条件切分）与弱分隔（两边都能独立成指令才切）
    static let strongWords = ["然后再", "然后", "接着再", "接着", "紧接着", "之后再", "之后", "随后", "并且", "接下来", "同时", "顺便"]
    static let strongPunct: Set<Character> = [",", ";", "!", "?", "。", "…", "\n", "，", "；", "！", "？"]
    static let weakWords = ["以及", "还有", "加上", "和", "跟", "与", "及", "再", "并", "、", " "]

    // 网站
    static let tlds: Set<String> = ["com", "cn", "net", "org", "io", "dev", "ai", "app", "co", "me", "tv", "cc", "edu", "gov",
                                    "info", "xyz", "top", "so", "sh", "im", "ly", "gg", "fm", "us", "uk", "jp", "hk", "tw",
                                    "de", "fr", "ru", "site", "online", "tech", "store", "blog", "wiki", "link", "vip", "club",
                                    "pro", "page", "cloud", "design", "live", "news", "fun", "icu", "ink", "run", "tools", "work"]
    /// 域名里的中文标签（「百度点com」→ baidu.com），未收录的用拼音
    static let siteLabels: [String: String] = [
        "百度": "baidu", "淘宝": "taobao", "天猫": "tmall", "京东": "jd", "知乎": "zhihu", "微博": "weibo", "哔哩哔哩": "bilibili",
        "b站": "bilibili", "豆瓣": "douban", "谷歌": "google", "网易": "163", "新浪": "sina", "腾讯": "qq", "必应": "bing",
        "苹果": "apple", "微软": "microsoft", "亚马逊": "amazon", "小米": "mi", "华为": "huawei", "抖音": "douyin",
        "优酷": "youku", "爱奇艺": "iqiyi", "携程": "ctrip", "美团": "meituan", "拼多多": "pinduoduo", "油管": "youtube",
    ]
    /// 「打开 + 站点名」在没有同名应用时直接打开网站
    static let knownSites: [String: String] = [
        "百度": "www.baidu.com", "淘宝": "www.taobao.com", "天猫": "www.tmall.com", "京东": "www.jd.com", "知乎": "www.zhihu.com",
        "微博": "weibo.com", "哔哩哔哩": "www.bilibili.com", "b站": "www.bilibili.com", "豆瓣": "www.douban.com",
        "github": "github.com", "gitee": "gitee.com", "youtube": "www.youtube.com", "油管": "www.youtube.com", "推特": "x.com",
        "twitter": "x.com", "必应": "www.bing.com", "bing": "www.bing.com", "维基百科": "zh.wikipedia.org",
        "wikipedia": "zh.wikipedia.org", "亚马逊": "www.amazon.cn", "网易": "www.163.com", "新浪": "www.sina.com.cn",
        "谷歌": "www.google.com", "google": "www.google.com", "csdn": "www.csdn.net", "stackoverflow": "stackoverflow.com",
        "掘金": "juejin.cn", "v2ex": "www.v2ex.com", "chatgpt网页版": "chatgpt.com",
    ]

    /// 暂不支持的系统开关（给出明确提示，而不是「没有找到应用」）
    static let unsupportedToggles = ["蓝牙", "wifi", "无线网", "无线网络", "勿扰", "勿扰模式", "专注模式", "夜览", "飞行模式", "热点"]
}

// MARK: - 中文数字

private enum CNum {
    static let digit: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
                                          "六": 6, "七": 7, "八": 8, "九": 9]

    static func isCN(_ c: Character) -> Bool { digit[c] != nil || c == "十" || c == "百" || c == "千" }

    /// 从 i 开始读一个数字（阿拉伯或中文），返回 (值, 结束下标)
    static func read(_ cs: [Character], _ i: Int) -> (Int, Int)? {
        guard i >= 0, i < cs.count else { return nil }
        if cs[i].isASCII, cs[i].isNumber {
            var j = i, v = 0
            while j < cs.count, cs[j].isASCII, let d = cs[j].wholeNumberValue { v = min(v * 10 + d, 1_000_000); j += 1 }
            return (v, j)
        }
        var j = i
        while j < cs.count && isCN(cs[j]) { j += 1 }
        guard j > i, let v = value(Array(cs[i..<j])) else { return nil }
        return (v, j)
    }

    static func value(_ run: [Character]) -> Int? {
        if !run.contains(where: { $0 == "十" || $0 == "百" || $0 == "千" }) {
            var v = 0                                     // 逐位读：「一零零」→100，「五」→5
            for c in run { guard let d = digit[c] else { return nil }; v = v * 10 + d }
            return v
        }
        var section = 0, num = 0
        for c in run {
            if let d = digit[c] { num = d }
            else if c == "十" { section += (num == 0 ? 1 : num) * 10; num = 0 }
            else if c == "百" { section += (num == 0 ? 1 : num) * 100; num = 0 }
            else if c == "千" { section += (num == 0 ? 1 : num) * 1000; num = 0 }
        }
        return section + num
    }

    static func hasAt(_ cs: [Character], _ i: Int, _ w: String) -> Bool {
        let ws = Array(w)
        guard i >= 0, i + ws.count <= cs.count else { return false }
        for k in 0..<ws.count where cs[i + k] != ws[k] { return false }
        return true
    }

    /// 紧跟在某个标记词之后的数字（中间可夹「百分之」）
    static func after(_ cs: [Character], markers: [String]) -> Int? {
        for m in markers {
            let mc = Array(m)
            var i = 0
            while i + mc.count <= cs.count {
                if hasAt(cs, i, m) {
                    var p = i + mc.count
                    if hasAt(cs, p, "百分之") { p += 3 }
                    if let (v, _) = read(cs, p) { return v }
                }
                i += 1
            }
        }
        return nil
    }
}

// MARK: - 解析中间结果

private enum Piece {
    case empty
    case cmd(Command)
    case app(AppEntry)
    case appActs(AppEntry, [Act])
    case act(Act, text: String, explicitWindow: Bool, mentionsThis: Bool)
    case unknown(String)

    var isEmpty: Bool { if case .empty = self { return true }; return false }
    var isValid: Bool {
        switch self {
        case .empty, .unknown: return false
        default: return true
        }
    }
    /// 能独立成为一条指令（用于决定搜索词后面的内容是否要并回搜索词）
    var isStrong: Bool {
        switch self {
        case .cmd, .appActs, .act: return true
        default: return false
        }
    }
    var isSearchOrURL: Bool {
        if case .cmd(let c) = self {
            switch c {
            case .webSearch, .openURL: return true
            default: return false
            }
        }
        return false
    }
}

private extension Command {
    var isUnknown: Bool { if case .unknown = self { return true }; return false }
}

/// 单次 parse 的缓存（弱分隔试切分时同一片段会被反复解析）
private final class ParseMemo {
    var pieces: [String: [Piece]] = [:]
    var segments: [String: [Piece]] = [:]
}

// MARK: - CommandParser

final class CommandParser {
    let catalog: AppCatalog

    init(catalog: AppCatalog = .shared) {
        self.catalog = catalog
    }

    /// 指令关键词（供语音识别 contextualStrings 使用）。按价值排序：调用方可能只取前 N 个，
    /// 所以专有 / 易错的说法在前，「打开」「关闭」这类识别器本来就不会错的常用词放最后。
    static let vocabulary: [String] = [
        "调度中心", "启动台", "显示桌面", "应用窗口", "最大化", "最小化", "全屏", "退出全屏", "居中", "还原",
        "靠左", "靠右", "左半屏", "右半屏", "左上角", "右上角", "左下角", "右下角", "深色模式", "浅色模式",
        "静音", "取消静音", "锁屏", "截屏", "强制退出", "上一个桌面", "下一个桌面", "移到另一个屏幕", "新标签页", "关闭标签页",
        "左三分之一", "中间三分之一", "右三分之一", "左三分之二", "右三分之二", "上半屏", "下半屏", "新建窗口", "刷新",
        "左边的桌面", "右边的桌面", "关闭显示器", "音量调大", "音量调小", "百度一下", "搜索",
        "打开", "关闭", "退出", "隐藏", "切换到",
    ]

    /// 把一句识别文本解析成若干条指令（支持复合句）。
    /// tabbed：长按的是浏览器窗口——只说「关闭」「关掉这个」指关闭当前标签页（说「关闭窗口」「关闭应用」「退出」才关窗口 / 退出）
    /// fullScreen：长按的是全屏窗口——只说「退出」（包括常被听成的「退出去」）指退出全屏（说「退出应用」或应用名才退出应用）
    func parse(_ text: String, context: VoiceContextKind, tabbed: Bool = false, fullScreen: Bool = false) -> [Command] {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pre = Self.preclean(original)
        guard !pre.isEmpty else { return [] }
        let memo = ParseMemo()
        let segs = Self.strongSegments(pre)

        var pieces: [Piece] = []
        var i = 0
        while i < segs.count {
            var segText = segs[i].text
            var ps = parseSegment(segText, memo)
            if ps.count == 1, case .cmd(.webSearch) = ps[0] {
                // 搜索词里可能含「之后」「，」：后面的片段不能独立成指令时并回搜索词
                var j = i + 1
                var merged = false
                while j < segs.count {
                    let next = parseSegment(segs[j].text, memo)
                    if next.allSatisfy({ $0.isEmpty }) { j += 1; continue }
                    if next.contains(where: { $0.isStrong }) { break }
                    segText += segs[j].sep + segs[j].text
                    merged = true
                    j += 1
                }
                if merged { ps = parseSegment(segText, memo) }
                pieces += ps
                i = j
            } else {
                pieces += ps
                i += 1
            }
        }

        var cmds = resolve(pieces, context, tabbed: tabbed, fullScreen: fullScreen)
        if cmds.contains(where: { !$0.isUnknown }) { cmds.removeAll { $0.isUnknown } }
        if cmds.isEmpty || cmds.allSatisfy({ $0.isUnknown }) { return [.unknown(original)] }
        return cmds
    }

    // MARK: 预处理与切分

    private static func preclean(_ s: String) -> String {
        var view = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            var v = u.value
            if v >= 0xFF01 && v <= 0xFF5E { v -= 0xFEE0 }     // 全角 ASCII → 半角（含 ，！？；：）
            if v == 0x3000 { v = 0x20 }
            if let x = Unicode.Scalar(v) { view.append(x) }
        }
        var t = String(view)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        // 「左1/3」「右边2/3」→ 中文
        t = t.replacingOccurrences(of: "1/3", with: "三分之一").replacingOccurrences(of: "2/3", with: "三分之二")
        t = t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".。!！?？,，;；…、")))
        return t
    }

    private static func strongSegments(_ s: String) -> [(sep: String, text: String)] {
        let cs = Array(s)
        var out: [(String, String)] = []
        var cur = ""
        var sep = ""
        var i = 0
        let words = Lex.strongWords.map { Array($0) }
        outer: while i < cs.count {
            if Lex.strongPunct.contains(cs[i]) {
                out.append((sep, cur)); cur = ""; sep = String(cs[i]); i += 1
                continue
            }
            if !cur.trimmingCharacters(in: .whitespaces).isEmpty {
                for w in words where i + w.count <= cs.count && Array(cs[i..<(i + w.count)]) == w {
                    out.append((sep, cur)); cur = ""; sep = String(w); i += w.count
                    continue outer
                }
            }
            cur.append(cs[i]); i += 1
        }
        out.append((sep, cur))
        return out.compactMap { p in
            let t = p.1.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : (p.0, t)
        }
    }

    /// 段内按弱分隔（和 / 跟 / 再 / 、/ 空格…）试切：左右两边都能独立成指令才切，且不切在应用名内部
    private func parseSegment(_ seg: String, _ memo: ParseMemo) -> [Piece] {
        let s = seg.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return [] }
        if let m = memo.segments[s] { return m }
        let whole = parsePiece(s, memo)
        var result = whole
        if !(whole.count == 1 && whole[0].isSearchOrURL) {
            let n = NormText(s)
            let protected = catalog.exactSpans(in: n).compactMap { n.originalRange($0) }
            let cs = Array(s.indices)
            search: for (k, idx) in cs.enumerated() where k > 0 {
                for w in Lex.weakWords {
                    guard s[idx...].hasPrefix(w) else { continue }
                    let end = s.index(idx, offsetBy: w.count)
                    if protected.contains(where: { $0.lowerBound < end && idx < $0.upperBound }) { continue }
                    let left = String(s[..<idx]).trimmingCharacters(in: .whitespaces)
                    let right = String(s[end...]).trimmingCharacters(in: .whitespaces)
                    guard !left.isEmpty, !right.isEmpty else { continue }
                    let lp = parsePiece(left, memo)
                    guard !lp.isEmpty, lp.allSatisfy({ $0.isValid }), !lp.contains(where: { $0.isSearchOrURL }) else { continue }
                    let rp = parseSegment(right, memo)
                    guard !rp.isEmpty, rp.allSatisfy({ $0.isValid }) else { continue }
                    result = lp + rp
                    break search
                }
            }
        }
        memo.segments[s] = result
        return result
    }

    private static func stripFillers(_ s: String) -> String {
        var t = s
        for f in Lex.anywhereFillers { t = t.replacingOccurrences(of: f, with: "") }
        t = t.trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for f in Lex.leadingFillers where t.hasPrefix(f) && t.count > f.count {
                t.removeFirst(f.count); changed = true; break
            }
            for f in Lex.trailingFillers where t.hasSuffix(f) && t.count > f.count {
                t.removeLast(f.count); changed = true; break
            }
            t = t.trimmingCharacters(in: .whitespaces)
        }
        if Lex.trailingFillers.contains(t) || Lex.leadingFillers.contains(t) { return "" }
        return t
    }

    // MARK: 单片解析

    private func parsePiece(_ s0: String, _ memo: ParseMemo) -> [Piece] {
        let raw = s0.trimmingCharacters(in: .whitespaces)
        if let m = memo.pieces[raw] { return m }
        let r = parsePieceUncached(raw)
        memo.pieces[raw] = r
        return r
    }

    private func parsePieceUncached(_ raw: String) -> [Piece] {
        let clean = Self.stripFillers(raw)
        let cn = NormText(clean)
        if cn.isEmpty { return [.empty] }

        // 1. 网址
        if let u = Self.parseURL(clean) { return [.cmd(.openURL(u))] }

        // 2. 搜索（整句恰好是应用名时不当作搜索，如「搜狗」）
        let rn = NormText(raw)
        if let q = Self.parseSearch(raw), !isWholeAppName(rn) { return [.cmd(.webSearch(q))] }

        // 3. 系统指令（优先于应用：「打开调度中心」是系统指令，不是打开 Mission Control.app）
        if let c = parseSystem(cn, clean) { return [.cmd(c)] }

        // 4. 应用（+ 动作）
        if let p = parseWithApp(rn) { return p }

        // 5. 没有应用名的动作
        return parseBare(cn, clean)
    }

    private func isWholeAppName(_ n: NormText) -> Bool {
        guard let sm = catalog.findSpan(in: n) else { return false }
        return sm.isExact && sm.span == 0..<n.count
    }

    // MARK: 网址

    private static func parseURL(_ clean: String) -> URL? {
        var t = clean.lowercased().filter { !$0.isWhitespace }
        t = spokenDots(t)
        let hasSiteWord = ["网站", "网址", "网页", "链接", "官网"].contains { t.contains($0) }
        let prefixes = ["打开网站", "打开网址", "打开网页", "打开链接", "打开官网", "访问网站", "访问网址", "访问", "进入网站", "进入",
                        "去网站", "浏览", "前往", "跳转到", "转到", "打开", "去", "上", "open", "网站", "网址", "网页", "链接"]
        var changed = true
        while changed {
            changed = false
            for p in prefixes where t.hasPrefix(p) && t.count > p.count { t.removeFirst(p.count); changed = true; break }
            for p in ["的网站", "的官网", "网站", "官网", "网页", "首页", "吧"] where t.hasSuffix(p) && t.count > p.count {
                t.removeLast(p.count); changed = true; break
            }
        }
        if let u = domainURL(t) { return u }
        if hasSiteWord, !t.isEmpty {
            if let host = Lex.knownSites[t] { return URL(string: "https://" + host) }
            if t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) { return URL(string: "https://\(t).com") }
            if t.unicodeScalars.allSatisfy({ Pinyin.isHan($0.value) }), t.count <= 6 {
                return URL(string: "https://www.\(Pinyin.latinize(t)).com")
            }
        }
        return nil
    }

    /// 语音里的「点」：「百度点com」→「百度.com」、「www点apple点com」
    private static func spokenDots(_ t: String) -> String {
        let cs = Array(t)
        guard cs.contains("点") else { return t }
        var out = ""
        for (i, c) in cs.enumerated() {
            if c == "点", i > 0, i + 1 < cs.count, cs[i + 1].isASCII, cs[i + 1].isLetter || cs[i + 1].isNumber {
                var j = i + 1
                var run = ""
                while j < cs.count, cs[j].isASCII, cs[j].isLetter || cs[j].isNumber { run.append(cs[j]); j += 1 }
                let prevASCII = cs[i - 1].isASCII && (cs[i - 1].isLetter || cs[i - 1].isNumber)
                if prevASCII || Lex.tlds.contains(run) || run == "www" { out.append("."); continue }
            }
            out.append(c)
        }
        return out
    }

    private static func domainURL(_ t: String) -> URL? {
        var body = t
        var scheme = "https://"
        for s in ["https://", "http://"] where body.hasPrefix(s) { scheme = s; body.removeFirst(s.count) }
        let host: String
        let path: String
        if let slash = body.firstIndex(of: "/") { host = String(body[..<slash]); path = String(body[slash...]) }
        else { host = body; path = "" }
        var labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }), let tld = labels.last, Lex.tlds.contains(tld) else { return nil }
        labels = labels.map { l in
            if l.unicodeScalars.contains(where: { Pinyin.isHan($0.value) }) { return Lex.siteLabels[l] ?? Pinyin.latinize(l) }
            return l
        }
        guard labels.allSatisfy({ l in !l.isEmpty && l.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return nil }
        return URL(string: scheme + labels.joined(separator: ".") + path)
    }

    // MARK: 搜索

    private static func parseSearch(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for p in Lex.politePrefixes where t.hasPrefix(p) && t.count > p.count {
                t.removeFirst(p.count); changed = true
                t = t.trimmingCharacters(in: .whitespaces)
                break
            }
        }
        let lower = t.lowercased()
        for p in Lex.searchPrefixes where lower.hasPrefix(p) {
            if p == "查" && (lower.hasPrefix("查看") || lower.hasPrefix("查杀")) { return nil }
            let q = cleanQuery(String(t.dropFirst(p.count)))
            return q.isEmpty ? nil : q
        }
        return nil
    }

    private static func cleanQuery(_ q0: String) -> String {
        let punct = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var q = q0.trimmingCharacters(in: punct)
        var changed = true
        while changed {
            changed = false
            for p in ["一下关于", "一下", "关于", "下"] where q.hasPrefix(p) && q.count > p.count {
                q.removeFirst(p.count); changed = true; break
            }
            for p in ["谢谢你", "谢谢", "一下", "吧", "啊", "呀", "呢", "哦", "嘛"] where q.hasSuffix(p) && q.count > p.count {
                q.removeLast(p.count); changed = true; break
            }
            q = q.trimmingCharacters(in: punct)
        }
        return q
    }

    // MARK: 系统指令

    private enum DarkIntent { case on, off, toggle }

    private func parseSystem(_ cn: NormText, _ clean: String) -> Command? {
        let c = cn.string
        func has(_ ws: [String]) -> Bool { ws.contains { c.contains($0) } }

        if has(["亮度", "调亮", "调暗", "屏幕亮一点", "屏幕暗一点"]) {
            return .unresolved(text: clean, reason: "暂不支持调节屏幕亮度")
        }
        if c.contains("桌面") && has(["移到", "放到", "挪到", "扔到", "移动到", "拖到", "放在"]) {
            return .unresolved(text: clean, reason: "暂不支持把窗口移到其他桌面")
        }
        if let v = parseVolume(c) { return .system(v) }
        if let d = parseDark(c) {
            switch d {
            case .on: return .system(.darkMode(true))
            case .off: return .system(.darkMode(false))
            case .toggle: return .system(.darkMode(nil))
            }
        }
        if let n = parseSpaceNumber(c), (1...16).contains(n) { return .system(.space(n)) }

        let ex = extract(cn.scalars, 0, cn.count, Lex.systemTable, Lex.systemFillers)
        guard let best = ex.hits.max(by: { $0.length < $1.length }), ex.leftover.count <= 1 else { return nil }
        return .system(best.value)
    }

    private func parseVolume(_ c: String) -> SystemAction? {
        func has(_ ws: [String]) -> Bool { ws.contains { c.contains($0) } }
        let cs = Array(c)
        let hasVol = has(["音量", "声音", "音响", "声量", "喇叭"])

        if has(["取消静音", "解除静音", "关闭静音", "关掉静音", "退出静音", "不要静音", "别静音"]) { return .unmute }
        if c.contains("静音") { return .mute }

        if hasVol {
            if has(["打开声音", "开启声音", "恢复声音", "声音打开", "声音恢复", "把声音打开", "放出声音", "开声音"]) { return .unmute }
            if has(["关闭声音", "关掉声音", "声音关掉", "声音关了", "把声音关", "关声音", "声音关闭", "关了声音"]) { return .mute }
            if let v = CNum.after(cs, markers: ["百分之"]) { return .setVolume(min(max(v, 0), 100)) }
            if let v = CNum.after(cs, markers: ["调到", "调成", "调至", "设为", "设置为", "设成", "设置到", "变成", "改成", "到", "成", "为", "至"]) {
                return .setVolume(min(max(v, 0), 100))
            }
            if has(["最大", "最响", "调满", "拉满", "开满"]) { return .setVolume(100) }
            if has(["最小", "最低"]) { return .setVolume(0) }
            if c.contains("一半") { return .setVolume(50) }
            if has(["太大", "太吵", "太响", "太高"]) { return .volumeDown }
            if has(["太小", "太低", "太轻", "听不见", "听不清"]) { return .volumeUp }
            if has(["调大", "调高", "增大", "提高", "加大", "大一点", "大点", "大声", "高一点", "大些", "增加", "升高", "调响", "响一点"]) {
                return .volumeUp
            }
            if has(["调小", "调低", "减小", "降低", "减少", "小一点", "小点", "小声", "低一点", "小些", "轻一点", "调轻"]) {
                return .volumeDown
            }
            if let v = CNum.after(cs, markers: ["音量", "声音", "声量"]) { return .setVolume(min(max(v, 0), 100)) }
            if has(["加", "大", "高", "响"]) { return .volumeUp }
            if has(["减", "小", "低", "轻"]) { return .volumeDown }
            return nil
        }
        // 不带「音量」的口语：整句必须就是这些说法（避免「放大一点」被当成音量）
        let ups: Set<String> = ["大声点", "大声一点", "大声些", "大一点", "大点声", "大点", "调大", "调高", "调大点", "调大一点",
                                "调高一点", "响一点", "大声", "再大点", "再大一点", "再大声点", "再大声一点", "大声一些", "调高点"]
        let downs: Set<String> = ["小声点", "小声一点", "小声些", "小一点", "小点声", "小点", "调小", "调低", "调小点", "调小一点",
                                  "调低一点", "轻一点", "小声", "再小点", "再小一点", "再小声点", "再小声一点", "小声一些", "调低点", "轻点"]
        if ups.contains(c) { return .volumeUp }
        if downs.contains(c) { return .volumeDown }
        return nil
    }

    private func parseDark(_ c: String) -> DarkIntent? {
        func has(_ ws: [String]) -> Bool { ws.contains { c.contains($0) } }
        if has(["切换外观", "切换深浅色", "切换深浅模式", "切换主题", "外观切换", "深浅色切换", "切换明暗", "切换深色浅色", "切换黑白主题"]) {
            return .toggle
        }
        let dark = has(["深色", "暗黑", "黑暗模式", "夜间", "暗色", "黑色模式", "黑色主题", "黑夜模式", "darkmode"])
        let light = has(["浅色", "日间", "白天模式", "亮色", "明亮模式", "白色模式", "白色主题", "lightmode"])
        guard dark || light else { return nil }
        let off = has(["关闭", "关掉", "关了", "退出", "取消", "关上", "不要", "禁用", "停用", "关"])
        let explicit = has(["切换到", "切到", "换到", "换成", "改成", "切换为", "切换成", "设为", "设置为", "变成", "进入", "打开",
                            "开启", "启用", "使用", "用"])
        let toggle = c.contains("切换") && !explicit && !off
        if toggle { return .toggle }
        if dark && !light { return off ? .off : .on }
        if light && !dark { return off ? .on : .off }
        return nil
    }

    private func parseSpaceNumber(_ c: String) -> Int? {
        let cs = Array(c)
        // 「第N个桌面」「第N桌面」「第N个空间」
        for i in cs.indices where cs[i] == "第" {
            if let (v, j) = CNum.read(cs, i + 1) {
                var k = j
                if k < cs.count && (cs[k] == "个" || cs[k] == "号") { k += 1 }
                if CNum.hasAt(cs, k, "桌面") || CNum.hasAt(cs, k, "空间") { return v }
            }
        }
        // 「桌面N」「桌面N号」「空间N」
        for i in cs.indices where CNum.hasAt(cs, i, "桌面") || CNum.hasAt(cs, i, "空间") {
            if let (v, _) = CNum.read(cs, i + 2) { return v }
        }
        // 「N号桌面」
        for i in cs.indices where CNum.hasAt(cs, i, "号桌面") {
            var s = i
            while s > 0 && (CNum.isCN(cs[s - 1]) || (cs[s - 1].isASCII && cs[s - 1].isNumber)) { s -= 1 }
            if s < i, let (v, _) = CNum.read(cs, s) { return v }
        }
        return nil
    }

    // MARK: 应用 + 动作

    private func parseWithApp(_ rn: NormText) -> [Piece]? {
        guard let sm = catalog.findSpan(in: rn) else { return nil }
        let m = sm.match, span = sm.span
        // 同音匹配不能吃掉指令短语：「放大」(fang da) 与「访达」同音，但这里是窗口指令
        if !sm.isExact {
            let overlapsCommand = Lex.bareTable.scan(rn.scalars).contains { $0.start < span.upperBound && span.lowerBound < $0.end }
                || Lex.systemTable.scan(rn.scalars).contains { $0.start < span.upperBound && span.lowerBound < $0.end }
            if overlapsCommand { return nil }
        }
        let a = span.lowerBound, b = span.upperBound
        let eb = extract(rn.scalars, 0, a, Lex.appTable, Lex.fillers)
        let ea = extract(rn.scalars, b, rn.count, Lex.appTable, Lex.fillers)
        var hits = eb.hits + ea.hits
        // 一字动词（去 / 开 / 用 / 看）在有其它动作时只是虚词：「把微信移到左边去」
        if hits.contains(where: { $0.value != .open }) {
            hits.removeAll { $0.value == .open && $0.length == 1 }
        }
        let lb = eb.leftover, la = ea.leftover
        var acts = hits.map { $0.value }
        // 「关闭微信窗口」「把飞书的窗口关掉」：关闭该应用的窗口，而不是退出应用
        if acts.contains(.close) && rn.string.contains("窗口") {
            acts = acts.map { $0 == .close ? .win(.close) : $0 }
        }

        if acts.isEmpty {
            return (lb.isEmpty && la.isEmpty) ? [.app(m.entry)] : nil
        }
        let verbAdjBefore: Bool = {
            guard let last = eb.hits.last else { return false }
            return !lb.contains { $0 >= last.end }
        }()
        let verbAdjAfter: Bool = {
            guard let first = ea.hits.first else { return false }
            return !la.contains { $0 < first.start }
        }()
        let openBefore = eb.hits.contains { $0.value == .open } && verbAdjBefore
        let trailingOK = la.isEmpty || (b < rn.count && (rn.gapBefore[b] || Lex.clauseStarters.contains(rn.scalars[b])))

        var ok = false
        if lb.isEmpty && la.isEmpty { ok = true }
        else if la.isEmpty && (verbAdjBefore || verbAdjAfter) { ok = true }      // 「今天打开微信」
        else if openBefore && trailingOK { ok = true }                           // 「打开微信给张三发消息」
        else if lb.count + la.count <= 1 { ok = true }
        guard ok else { return nil }
        return [.appActs(m.entry, acts)]
    }

    // MARK: 没有应用名的动作

    private func parseBare(_ cn: NormText, _ clean: String) -> [Piece] {
        let c = cn.string
        if let t = Lex.unsupportedToggles.first(where: { c.contains($0) }) {
            return [.cmd(.unresolved(text: clean, reason: "暂不支持「\(t)」开关"))]
        }
        let ex = extract(cn.scalars, 0, cn.count, Lex.bareTable, Lex.fillers)
        var hits = ex.hits
        guard !hits.isEmpty else { return [.unknown(clean)] }
        if hits.contains(where: { $0.value != .open }) { hits.removeAll { $0.value == .open } }
        // 只有单字「打开」类动词（去 / 开 / 看 / 用 / 听）且没有宾语时不成指令：「开会去」「去」
        if hits.allSatisfy({ $0.value == .open && $0.length == 1 }) { return [.unknown(clean)] }
        // 同一动作重复出现只保留一次
        var seenActs: [Act] = []
        hits = hits.filter { h in
            if seenActs.contains(h.value) { return false }
            seenActs.append(h.value); return true
        }
        let explicitWindow = c.contains("窗口")
        let mentionsThis = ["这个", "当前", "它", "这", "此"].contains { c.contains($0) }

        if ex.leftover.count <= 1 {
            // 动词后面的单字宾语：识别器把很短的英文应用名听成了一个同音汉字，按读音找
            if let i = ex.leftover.first, !mentionsThis, i >= (hits.map(\.end).max() ?? cn.count),
               hits.contains(where: { $0.length >= 2 }), let m = catalog.soundAlike(cn.original(i..<(i + 1))) {
                return [.appActs(m.entry, hits.map { $0.value })]
            }
            return hits.map { .act($0.value, text: clean, explicitWindow: explicitWindow, mentionsThis: mentionsThis) }
        }
        // 「动词 + 未知对象」：打开王者荣耀 / 把王者荣耀关掉 / 把王者荣耀放左边
        guard let lo = ex.leftover.first, let hi = ex.leftover.last.map({ $0 + 1 }) else { return [.unknown(clean)] }
        guard hits.allSatisfy({ $0.end <= lo || $0.start >= hi }) else { return [.unknown(clean)] }
        // 单字动词（听 / 看 / 用 / 去 / 开 / 关）太弱，不足以断定「要操作一个应用」：「这首歌真好听」「去吃饭」
        guard ex.hits.contains(where: { $0.length >= 2 }) else { return [.unknown(clean)] }
        let object = cn.original(lo..<hi).trimmingCharacters(in: .whitespaces)
        let objKey = NormText(object).string
        if ex.hits.contains(where: { $0.value == .open }) {
            for k in [objKey, String(objKey.replacingOccurrences(of: "官网", with: "").replacingOccurrences(of: "网站", with: ""))] {
                if let host = Lex.knownSites[k], let u = URL(string: "https://" + host) { return [.cmd(.openURL(u))] }
            }
        }
        // 识别器把应用名听岔了（「打开 Safary」「打开 Fainder」）：按读音找最接近的应用
        if let m = catalog.soundAlike(object) {
            return [.appActs(m.entry, hits.map { $0.value })]
        }
        // 即使对象里含有已安装应用的名字（「QQ音乐」含 QQ），整体也不是该应用——如实告知找不到
        return [.cmd(.unresolved(text: clean, reason: "没有找到应用「\(object)」"))]
    }

    // MARK: 跨片继承与落地

    private func resolve(_ pieces: [Piece], _ ctx: VoiceContextKind, tabbed: Bool, fullScreen: Bool) -> [Command] {
        let ps = pieces.filter { !$0.isEmpty }
        var out: [Command] = []
        var lastApp: AppEntry? = nil
        var lastActs: [Act]? = nil
        var i = 0

        func lookahead(_ from: Int) -> [Act]? {
            var j = from
            while j < ps.count {
                switch ps[j] {
                case .app: j += 1; continue
                case .appActs(_, let acts): return acts
                default: return nil
                }
            }
            return nil
        }

        while i < ps.count {
            switch ps[i] {
            case .empty:
                break
            case .cmd(let c):
                out.append(c)
            case .unknown(let t):
                out.append(.unknown(t))
            case .appActs(let a, let acts):
                out += emit(a, acts)
                lastApp = a
                lastActs = acts
            case .app(let a):
                if let acts = lastActs {
                    out += emit(a, acts)
                } else if let acts = lookahead(i + 1) {
                    out += emit(a, acts)
                } else if i + 1 < ps.count, case .act(let act, _, _, let this) = ps[i + 1], !this {
                    out += emit(a, [act])
                    lastActs = [act]
                    i += 1
                } else {
                    out.append(.openApp(a))
                }
                lastApp = a
            case .act(let act, let text, let explicitWindow, let this):
                // 上一个应用已被退出 / 隐藏时，只继承「打开」（「关闭微信再打开」= 重启），窗口动作不再指向它
                let lastWasGone = lastActs.map { $0.contains(where: { [.quit, .forceQuit, .hide, .close].contains($0) }) } ?? false
                if let a = lastApp, !this, !lastWasGone || act == .open {
                    out += emit(a, [act])
                    lastActs = [act]
                } else if i + 1 < ps.count, case .app(let a) = ps[i + 1] {
                    out += emit(a, [act])
                    lastApp = a
                    lastActs = [act]
                    i += 1
                } else {
                    out.append(contextual(act, text: text, explicitWindow: explicitWindow, ctx, tabbed: tabbed, fullScreen: fullScreen))
                }
            }
            i += 1
        }
        return out
    }

    private func emit(_ a: AppEntry, _ acts: [Act]) -> [Command] {
        var out: [Command] = []
        var seen = Set<String>()
        for act in acts {
            let c: Command
            switch act {
            case .open: c = .openApp(a)
            case .close, .quit, .win(.quitApp): c = .quitApp(a, force: false)
            case .forceQuit: c = .quitApp(a, force: true)
            case .hide, .win(.hideApp): c = .hideApp(a)
            case .win(let w): c = .window(w, app: a)
            }
            if seen.insert(c.summary).inserted { out.append(c) }
        }
        // 同时有「打开」和「退出」这类矛盾动作时以最后一个为准
        return out
    }

    private func contextual(_ act: Act, text: String, explicitWindow: Bool, _ ctx: VoiceContextKind, tabbed: Bool, fullScreen: Bool) -> Command {
        switch act {
        case .open:
            return .unresolved(text: text, reason: "要打开哪个应用？请说「打开」+应用名")
        case .close:
            if ctx == .window && tabbed && !explicitWindow { return .window(.closeTab, app: nil) }
            if ctx == .window || explicitWindow { return .window(.close, app: nil) }
            return .unresolved(text: text, reason: "要关闭哪个应用？请说「关闭」+应用名")
        case .quit, .forceQuit, .win(.quitApp):
            // 全屏窗口上只说「退出」：多半是退出全屏。退出应用丢掉的东西找不回来，退出全屏随时能再进
            if ctx == .window, fullScreen, act == .quit, text.contains("退"),
               !["应用", "程序", "软件", "进程", "app"].contains(where: { text.lowercased().contains($0) }) {
                return .window(.exitFullScreen, app: nil)
            }
            if ctx == .window { return .window(.quitApp, app: nil) }
            return .unresolved(text: text, reason: "要退出哪个应用？请说「退出」+应用名")
        case .hide:
            return .window(.hideApp, app: nil)
        case .win(let w):
            return .window(w, app: nil)
        }
    }
}
