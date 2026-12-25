// AppCatalog.swift — 应用目录：扫描已安装应用，收集中英文名称与别名，并提供可靠的名称匹配
//
// 匹配分三层（分数递减）：
//   1. 精确 / 子串：归一化（去空白标点、小写、全角转半角）后，名称出现在文本中即命中，最长名称优先；
//   2. 拼音同音：把汉字转成无声调拼音音节，在音节层面做连续子序列匹配，容忍「威信→微信」「非书→飞书」；
//   3. 近音：≥3 音节的名称允许 1 个音节的近音差异（zh/z、ch/c、sh/s、n/l、ing/in、eng/en、ang/an）。
//
// 线程安全：索引是构建后不再修改的快照（CatalogIndex），替换时用 NSLock 保护；匹配在快照上无锁进行。
// 性能：名称的归一化结果与拼音音节在构建索引时预计算，并按首字符 / 首音节建倒排表，单次匹配通常 < 0.1ms。
import Cocoa

struct AppMatch {
    let entry: AppEntry
    let score: Double
    let matchedName: String
}

// MARK: - 文本归一化

/// 归一化文本：小写、全角转半角、去掉空白与标点。
/// 每个归一化字符都记录它在原文中的范围，便于把匹配结果映射回原句（供解析器剥离）。
struct NormText {
    let source: String
    private(set) var scalars: [UInt32] = []
    private(set) var ranges: [Range<String.Index>] = []
    /// 该字符与前一个保留字符之间是否夹着被删掉的空白 / 标点（用于英文单词边界判断）
    private(set) var gapBefore: [Bool] = []

    init(_ s: String) {
        source = s
        var gap = false
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(after: i)
            var kept = false
            for u in s[i].unicodeScalars {
                if let v = NormText.fold(u.value) {
                    scalars.append(v)
                    ranges.append(i..<j)
                    gapBefore.append(gap)
                    gap = false
                    kept = true
                }
            }
            if !kept { gap = true }
            i = j
        }
    }

    /// 单个标量的归一化：全角→半角、大写→小写；空白 / 标点 / 符号返回 nil（被丢弃）
    static func fold(_ v0: UInt32) -> UInt32? {
        var v = v0
        if v >= 0xFF01 && v <= 0xFF5E { v -= 0xFEE0 }          // 全角 ASCII → 半角
        if v < 0x80 {
            if v >= 0x41 && v <= 0x5A { return v + 32 }          // A-Z → a-z
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) { return v }
            return nil
        }
        guard let u = Unicode.Scalar(v) else { return nil }
        let p = u.properties
        guard p.isAlphabetic || p.numericType == .decimal else { return nil }
        if p.isUppercase {
            let l = p.lowercaseMapping.unicodeScalars
            if l.count == 1, let f = l.first { return f.value }
        }
        return v
    }

    var count: Int { scalars.count }
    var isEmpty: Bool { scalars.isEmpty }
    /// 归一化后的字符串
    var string: String { NormText.string(scalars[...]) }

    static func string<C: Collection>(_ c: C) -> String where C.Element == UInt32 {
        var view = String.UnicodeScalarView()
        for v in c { if let u = Unicode.Scalar(v) { view.append(u) } }
        return String(view)
    }

    /// 归一化区间对应的原文范围（包含区间内部被删掉的空白 / 标点）
    func originalRange(_ r: Range<Int>) -> Range<String.Index>? {
        guard !r.isEmpty, r.lowerBound >= 0, r.upperBound <= ranges.count else { return nil }
        return ranges[r.lowerBound].lowerBound..<ranges[r.upperBound - 1].upperBound
    }

    /// 归一化区间对应的原文（保留大小写与内部空格）
    func original(_ r: Range<Int>) -> String {
        guard let rr = originalRange(r) else { return "" }
        return String(source[rr])
    }

    static func isLatinAlnum(_ v: UInt32) -> Bool {
        (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39)
    }
}

// MARK: - 拼音

enum Pinyin {
    private static let lock = NSLock()
    private static var cache: [UInt32: String] = [:]

    static func isHan(_ v: UInt32) -> Bool {
        (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF) ||
        (v >= 0x20000 && v <= 0x2A6DF) || (v >= 0xF900 && v <= 0xFAFF)
    }

    /// 单个字符的无声调拼音（小写），带缓存。非汉字字母（假名等）同样走 ICU 转写。
    static func syllable(_ v: UInt32) -> String {
        lock.lock()
        if let s = cache[v] { lock.unlock(); return s }
        lock.unlock()
        var r = ""
        if let u = Unicode.Scalar(v) {
            let ms = NSMutableString(string: String(Character(u)))
            CFStringTransform(ms, nil, kCFStringTransformToLatin, false)
            CFStringTransform(ms, nil, kCFStringTransformStripCombiningMarks, false)
            r = (ms as String).lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        if r.isEmpty { r = "#\(v)" }
        lock.lock(); cache[v] = r; lock.unlock()
        return r
    }

    /// 近音归一：zh→z、ch→c、sh→s、n→l（声母），ing→in、eng→en、ang→an（韵母）
    static func fuzzy(_ s0: String) -> String {
        var s = s0
        if s.hasPrefix("zh") { s = "z" + s.dropFirst(2) }
        else if s.hasPrefix("ch") { s = "c" + s.dropFirst(2) }
        else if s.hasPrefix("sh") { s = "s" + s.dropFirst(2) }
        else if s.hasPrefix("n") && s.count > 1 && !s.hasPrefix("ng") { s = "l" + s.dropFirst() }
        if s.hasSuffix("ing") { s = s.dropLast(3) + "in" }
        else if s.hasSuffix("eng") { s = s.dropLast(3) + "en" }
        else if s.hasSuffix("ang") { s = s.dropLast(3) + "an" }
        return s
    }

    /// 整段文本转连续拼音（无空格），用于把中文站点名转成域名（如「小米」→ xiaomi）
    static func latinize(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            if isHan(u.value) { out += syllable(u.value) }
            else if let f = NormText.fold(u.value), NormText.isLatinAlnum(f), let us = Unicode.Scalar(f) { out.unicodeScalars.append(us) }
        }
        return out
    }

    /// 文本的拼音单元：每个汉字一个音节；连续的英文/数字合成一个 token
    struct Unit { let text: String; let start: Int; let end: Int }

    static func units(_ n: NormText, _ lo: Int = 0, _ hi: Int? = nil) -> [Unit] {
        let hi = hi ?? n.count
        var out: [Unit] = []
        var i = lo
        while i < hi {
            let v = n.scalars[i]
            if NormText.isLatinAlnum(v) {
                var j = i + 1
                while j < hi && NormText.isLatinAlnum(n.scalars[j]) { j += 1 }
                out.append(Unit(text: NormText.string(n.scalars[i..<j]), start: i, end: j))
                i = j
            } else {
                out.append(Unit(text: syllable(v), start: i, end: i + 1))
                i += 1
            }
        }
        return out
    }
}

// MARK: - 读音键（识别器把应用名听岔时的兜底匹配）

/// 读音键：英文单词按简化的发音规则归一（igh → ai、c 在 e/i/y 前读 s……），汉字转无声调拼音；
/// 再不分清浊（d/t、b/p、g/k、z/s）、合并连续重复的字母。
/// 例如「Safari」「Safary」读音键相同，「Finder」「Fainder」只差一步；汉字「派」与英文「pi」读音键相同
struct SoundKey {
    let key: [UInt8]
    let latinOnly: Bool
    let hanOnly: Bool

    init(_ s: String) {
        let n = NormText(s)
        var raw = ""
        var word = ""
        var latin = false, han = false, other = false
        func flush() { if !word.isEmpty { raw += Self.english(word); word = "" } }
        for i in 0..<n.count {
            let v = n.scalars[i]
            if NormText.isLatinAlnum(v), let u = Unicode.Scalar(v) {
                if n.gapBefore[i] { flush() }
                word.unicodeScalars.append(u)
                latin = true
            } else {
                flush()
                if Pinyin.isHan(v) { raw += Pinyin.syllable(v); han = true } else { other = true }
            }
        }
        flush()
        var k: [UInt8] = []
        for c0 in raw.utf8 {
            var c = c0
            switch c {
            case UInt8(ascii: "d"): c = UInt8(ascii: "t")
            case UInt8(ascii: "b"): c = UInt8(ascii: "p")
            case UInt8(ascii: "g"): c = UInt8(ascii: "k")
            case UInt8(ascii: "z"): c = UInt8(ascii: "s")
            default: break
            }
            if k.last != c { k.append(c) }
        }
        key = k
        latinOnly = latin && !han && !other
        hanOnly = han && !latin && !other
    }

    /// 单个英文单词的简化读音
    private static func english(_ w0: String) -> String {
        var w = Array(w0)
        // 单音节、以 i 结尾的短词读 /aɪ/：pi、chi
        if (2...3).contains(w.count), w.last == "i", !w.dropLast().contains(where: { "aeiouy".contains($0) }) {
            w.removeLast(); w += ["a", "i"]
        }
        var s = String(w)
        for (a, b) in [("igh", "ai"), ("ph", "f"), ("ck", "k"), ("qu", "kw"), ("x", "ks")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        w = Array(s)
        var out = ""
        for (i, ch) in w.enumerated() {
            if ch == "c" { out.append(i + 1 < w.count && "eiy".contains(w[i + 1]) ? "s" : "k") }
            else if ch == "y" && i > 0 { out.append("i") }   // 非词首的 y 是元音
            else { out.append(ch) }
        }
        return out
    }

    private static func isVowel(_ c: UInt8) -> Bool { "aeiou".utf8.contains(c) }

    /// 相似度 = 1 − 编辑距离 / 较长者长度；元音之间互换只算半步（Rat / Red）
    static func similarity(_ a: [UInt8], _ b: [UInt8]) -> Double {
        if a == b { return 1 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = (0...b.count).map(Double.init)
        var cur = prev
        for i in 1...a.count {
            cur[0] = Double(i)
            for j in 1...b.count {
                let sub: Double = a[i - 1] == b[j - 1] ? 0 : (isVowel(a[i - 1]) && isVowel(b[j - 1]) ? 0.5 : 1)
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + sub)
            }
            swap(&prev, &cur)
        }
        return 1 - prev[b.count] / Double(max(a.count, b.count))
    }
}

// MARK: - 别名表（只对已安装的应用生效，按 bundleID 关联；ids 都没装时按 fallback 名称找）

private struct AliasGroup {
    let names: [String]
    let ids: [String]
    var fallback: [String] = []
    /// 普通词别名（文档 / 表格 / 浏览器…）：不参与 2 音节同音匹配，避免「表哥」→ Excel
    var generic = false
}

/// "@defaultBrowser" 表示「当前默认浏览器」，匹配时动态解析
private let kDefaultBrowserID = "@defaultBrowser"

private let aliasGroups: [AliasGroup] = [
    AliasGroup(names: ["浏览器", "默认浏览器", "网页浏览器", "上网"], ids: [kDefaultBrowserID], generic: true),
    AliasGroup(names: ["谷歌", "谷歌浏览器", "chrome", "chrome浏览器", "google浏览器", "google chrome"], ids: ["com.google.Chrome"]),
    AliasGroup(names: ["微软浏览器", "edge", "edge浏览器", "微软edge", "microsoft edge"], ids: ["com.microsoft.edgemac"]),
    AliasGroup(names: ["safari", "safari浏览器", "苹果浏览器"], ids: ["com.apple.Safari"]),
    AliasGroup(names: ["火狐", "火狐浏览器", "firefox"], ids: ["org.mozilla.firefox"]),
    AliasGroup(names: ["网易云", "云音乐", "网易云音乐"], ids: ["com.netease.163music"]),
    AliasGroup(names: ["飞书", "lark", "feishu"], ids: ["com.electron.lark", "com.bytedance.lark.Feishu"], fallback: ["飞书", "lark", "feishu"]),
    AliasGroup(names: ["钉钉", "dingtalk"], ids: ["com.alibaba.DingTalkMac"]),
    AliasGroup(names: ["企业微信", "企微", "wecom"], ids: ["com.tencent.WeWorkMac"]),
    AliasGroup(names: ["微信", "wechat"], ids: ["com.tencent.xinWeChat"]),
    AliasGroup(names: ["qq", "腾讯qq"], ids: ["com.tencent.qq"]),
    AliasGroup(names: ["腾讯会议", "voov"], ids: ["com.tencent.meeting"]),
    AliasGroup(names: ["豆包"], ids: ["com.bot.pc.doubao"], fallback: ["豆包", "doubao"]),
    AliasGroup(names: ["微信读书"], ids: ["com.tencent.weread"]),
    AliasGroup(names: ["小红书"], ids: ["com.xingin.discover"]),
    AliasGroup(names: ["设置", "系统设置", "偏好设置", "系统偏好设置", "系统偏好", "电脑设置"], ids: ["com.apple.systempreferences"]),
    AliasGroup(names: ["终端", "命令行", "终端机", "terminal"], ids: ["com.apple.Terminal"]),
    AliasGroup(names: ["访达", "finder", "文件管理器", "资源管理器"], ids: ["com.apple.finder"]),
    AliasGroup(names: ["备忘录", "笔记", "苹果备忘录"], ids: ["com.apple.Notes"]),
    AliasGroup(names: ["短信", "信息", "imessage"], ids: ["com.apple.MobileSMS"]),
    AliasGroup(names: ["相册", "照片", "图库", "相片"], ids: ["com.apple.Photos"]),
    AliasGroup(names: ["音乐", "苹果音乐", "apple music"], ids: ["com.apple.Music"]),
    AliasGroup(names: ["日历", "日程表"], ids: ["com.apple.iCal"]),
    AliasGroup(names: ["提醒事项", "待办事项"], ids: ["com.apple.reminders"]),
    AliasGroup(names: ["邮件", "邮箱", "苹果邮件"], ids: ["com.apple.mail"]),
    AliasGroup(names: ["地图", "苹果地图"], ids: ["com.apple.Maps"]),
    AliasGroup(names: ["计算器"], ids: ["com.apple.calculator"]),
    AliasGroup(names: ["应用商店", "app store", "苹果商店", "应用市场"], ids: ["com.apple.AppStore"]),
    AliasGroup(names: ["活动监视器", "任务管理器", "活动监视"], ids: ["com.apple.ActivityMonitor"]),
    AliasGroup(names: ["预览"], ids: ["com.apple.Preview"]),
    AliasGroup(names: ["文本编辑", "记事本", "文本编辑器"], ids: ["com.apple.TextEdit"]),
    AliasGroup(names: ["通讯录", "联系人"], ids: ["com.apple.AddressBook"]),
    AliasGroup(names: ["时钟", "闹钟"], ids: ["com.apple.clock"]),
    AliasGroup(names: ["语音备忘录", "录音机"], ids: ["com.apple.VoiceMemos"]),
    AliasGroup(names: ["钥匙串", "钥匙串访问"], ids: ["com.apple.keychainaccess"]),
    AliasGroup(names: ["vscode", "vs code", "visual studio code", "代码编辑器"],
               ids: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.visualstudio.code.oss"], generic: true),
    AliasGroup(names: ["word", "文档", "微软word", "word文档"], ids: ["com.microsoft.Word"], generic: true),
    AliasGroup(names: ["excel", "表格", "电子表格"], ids: ["com.microsoft.Excel"], generic: true),
    AliasGroup(names: ["ppt", "幻灯片", "powerpoint", "演示文稿"], ids: ["com.microsoft.Powerpoint"], generic: true),
    AliasGroup(names: ["百度网盘", "百度云", "百度云盘"], ids: ["com.baidu.netdisk", "com.baidu.BaiduNetdisk-mac"]),
    AliasGroup(names: ["阿里云盘", "阿里网盘"], ids: ["com.alicloud.smartdrive"]),
    AliasGroup(names: ["gpt", "chatgpt", "chat gpt"], ids: ["com.openai.chat"], fallback: ["chatgpt"]),
    AliasGroup(names: ["wps", "金山wps"], ids: ["com.kingsoft.wpsoffice.mac"]),
    AliasGroup(names: ["向日葵", "向日葵远程控制"], ids: ["com.oray.sunlogin.macclient"]),
    AliasGroup(names: ["剪映"], ids: ["com.lemon.lvpro"]),
]

/// 不能单独作为应用名的泛词（例如 macOS 27 的 Apps.app 中文名就叫「App」，会让「微信app」误命中）
private let nameStoplist: Set<String> = [
    "app", "apps", "应用", "程序", "应用程序", "软件", "application", "launcher", "helper", "agent", "客户端", "工具",
]

/// 可从名称末尾剥离、生成派生名的后缀（「剪映专业版」→「剪映」）
private let derivableSuffixes = ["专业版", "国际版", "桌面版", "电脑版", "客户端", "mac版", "苹果版", " for mac", " for macos", " desktop"]

// MARK: - 索引快照

final class CatalogIndex {
    struct NameRec {
        let raw: String
        let norm: [UInt32]
        let key: String
        /// 条目下标；-1 表示「默认浏览器」（匹配时动态解析）
        let entry: Int
        /// 名称来源权重：官方名 / 本地化名 / 别名 1.0，派生名 0.85
        let weight: Double
        /// 拼音音节 ID（仅含汉字且 ≥2 个单元的名称；否则为空）
        let syl: [Int]
        let fsyl: [Int]
        let latinHead: Bool
        let latinTail: Bool
    }

    let entries: [AppEntry]
    /// 条目权重：普通应用 1.0；LSUIElement/LSBackgroundOnly 0.9；CoreServices/Applications 0.95
    let entryWeight: [Double]
    let isUser: [Bool]
    let isRunning: [Bool]
    let names: [NameRec]
    let byFirst: [UInt32: [Int]]
    let byKey: [String: [Int]]
    let sylID: [String: Int]
    let fuzzyID: [String: Int]
    let bySyl: [Int: [Int]]
    let byFuzzy: [Int: [Int]]
    let byPath: [String: Int]
    let byBundleID: [String: Int]
    let installedAliases: [String]
    /// 每个条目的正式名称（本地化名、Finder 名、Info.plist 名；不含别名、派生名）
    let officialNames: [[String]]
    let buildSeconds: Double

    static let empty = CatalogIndex(raws: [], buildSeconds: 0)

    fileprivate init(raws: [RawApp], buildSeconds: Double) {
        self.buildSeconds = buildSeconds
        var entries: [AppEntry] = []
        var weights: [Double] = []
        var user: [Bool] = []
        var running: [Bool] = []
        var byPath: [String: Int] = [:]
        var byBundle: [String: Int] = [:]
        for r in raws {
            let i = entries.count
            entries.append(r.entry)
            weights.append(r.weight)
            user.append(r.isUser)
            running.append(r.isRunning)
            byPath[r.canonicalPath] = i
            byPath[r.entry.bundleURL.standardizedFileURL.path] = i
            if let id = r.entry.bundleID?.lowercased(), byBundle[id] == nil { byBundle[id] = i }
        }

        // 每个条目的（名称, 权重, 是否普通词别名）列表；别名稍后并入
        var perEntry: [[(String, Double, Bool)]] = raws.map { r in r.names.map { ($0.0, $0.1, false) } }
        var browserAliases: [String] = []
        var installedAliases: [String] = []
        for g in aliasGroups {
            if g.ids.contains(kDefaultBrowserID) {
                browserAliases += g.names
                installedAliases += g.names
                continue
            }
            var target: Int? = nil
            for id in g.ids { if let i = byBundle[id.lowercased()] { target = i; break } }
            if target == nil && !g.fallback.isEmpty {
                let fb = Set(g.fallback.map { NormText($0).string })
                target = raws.firstIndex { r in r.names.contains { fb.contains(NormText($0.0).string) } }
            }
            guard let t = target else { continue }
            for n in g.names { perEntry[t].append((n, 1.0, g.generic)) }
            installedAliases += g.names
        }

        // 生成名称记录 + 拼音
        var recs: [NameRec] = []
        var sylID: [String: Int] = [:]
        var fuzzyID: [String: Int] = [:]
        func intern(_ s: String, _ d: inout [String: Int]) -> Int {
            if let i = d[s] { return i }
            let i = d.count; d[s] = i; return i
        }
        /// shortPinyin：2 音节名称是否参与同音匹配。苹果自带应用（股市 / 手记 / 天气…）和普通词别名（文档 / 表格）
        /// 都是常用词，识别器很少听错，反而容易被「故事」「手机」之类同音词误触发，因此只对品牌名开放。
        func addName(_ raw: String, entry: Int, weight: Double, shortPinyin: Bool, seen: inout [String: Int]) {
            let n = NormText(raw)
            guard !n.isEmpty else { return }
            let key = n.string
            if nameStoplist.contains(key) { return }
            if let old = seen[key] {
                // 同一条目重复名称：保留较高权重（记录本身不可变，直接替换）
                if recs[old].weight < weight {
                    let o = recs[old]
                    recs[old] = NameRec(raw: o.raw, norm: o.norm, key: o.key, entry: o.entry, weight: weight,
                                        syl: o.syl, fsyl: o.fsyl, latinHead: o.latinHead, latinTail: o.latinTail)
                }
                return
            }
            var syl: [Int] = []
            var fsyl: [Int] = []
            if n.scalars.contains(where: Pinyin.isHan) {
                let us = Pinyin.units(n)
                if us.count >= 3 || (us.count == 2 && shortPinyin) {
                    syl = us.map { intern($0.text, &sylID) }
                    fsyl = us.map { intern(Pinyin.fuzzy($0.text), &fuzzyID) }
                }
            }
            seen[key] = recs.count
            recs.append(NameRec(raw: raw.trimmingCharacters(in: .whitespacesAndNewlines), norm: n.scalars, key: key,
                                entry: entry, weight: weight, syl: syl, fsyl: fsyl,
                                latinHead: NormText.isLatinAlnum(n.scalars.first!),
                                latinTail: NormText.isLatinAlnum(n.scalars.last!)))
        }
        for (i, list) in perEntry.enumerated() {
            var seen: [String: Int] = [:]
            let isApple = entries[i].bundleID?.lowercased().hasPrefix("com.apple.") ?? false
            for (raw, w, generic) in list {
                addName(raw, entry: i, weight: w, shortPinyin: !isApple && !generic, seen: &seen)
            }
        }
        do {
            var seen: [String: Int] = [:]
            for raw in browserAliases { addName(raw, entry: -1, weight: 1.0, shortPinyin: false, seen: &seen) }
        }

        // 回填 AppEntry.names（含别名、派生名）
        var namesOf: [[String]] = Array(repeating: [], count: entries.count)
        for r in recs where r.entry >= 0 { namesOf[r.entry].append(r.raw) }
        for i in entries.indices {
            let e = entries[i]
            var ns = [e.displayName]
            for n in namesOf[i] where !ns.contains(n) { ns.append(n) }
            entries[i] = AppEntry(displayName: e.displayName, bundleURL: e.bundleURL, bundleID: e.bundleID, names: ns)
        }

        var byFirst: [UInt32: [Int]] = [:]
        var byKey: [String: [Int]] = [:]
        var bySyl: [Int: [Int]] = [:]
        var byFuzzy: [Int: [Int]] = [:]
        for (i, r) in recs.enumerated() {
            byFirst[r.norm[0], default: []].append(i)
            byKey[r.key, default: []].append(i)
            if !r.syl.isEmpty {
                bySyl[r.syl[0], default: []].append(i)
                if r.syl.count >= 3 {
                    // 近音允许任一音节有差异：首音节用近音 ID 建索引即可覆盖
                    byFuzzy[r.fsyl[0], default: []].append(i)
                }
            }
        }

        self.entries = entries
        self.entryWeight = weights
        self.isUser = user
        self.isRunning = running
        self.names = recs
        self.byFirst = byFirst
        self.byKey = byKey
        self.sylID = sylID
        self.fuzzyID = fuzzyID
        self.bySyl = bySyl
        self.byFuzzy = byFuzzy
        self.byPath = byPath
        self.byBundleID = byBundle
        var seenAlias = Set<String>()
        self.installedAliases = installedAliases.filter { seenAlias.insert($0).inserted }
        self.officialNames = raws.map { r in r.names.filter { $0.1 >= 1 }.map { $0.0 } }
    }
}

// MARK: - 扫描

fileprivate struct RawApp {
    var entry: AppEntry
    var canonicalPath: String
    var names: [(String, Double)]
    var weight: Double
    var isUser: Bool
    var isRunning: Bool
}

private enum Scanner {
    static let fm = FileManager.default

    static func canonicalPath(_ u: URL) -> String {
        u.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { Pinyin.isHan($0.value) }
    }

    /// 收集目录下的 .app（不进入 .app 内部，因此不会收进嵌套的 helper）
    static func collect(_ dir: String, depth: Int, into out: inout [String]) {
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for name in items.sorted() where !name.hasPrefix(".") {
            let p = (dir as NSString).appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { continue }
            if name.lowercased().hasSuffix(".app") {
                out.append(p)
            } else if depth > 1 {
                collect(p, depth: depth - 1, into: &out)
            }
        }
    }

    static func bool(_ v: Any?) -> Bool {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        if let s = v as? String { return ["1", "yes", "true"].contains(s.lowercased()) }
        return false
    }

    /// 定位 Info.plist 与资源目录：兼容 macOS 布局（Contents/）与 iOS/iPad 包装布局（WrappedBundle / Wrapper/*.app）
    static func locate(_ url: URL) -> (info: URL, resources: URL)? {
        let contents = url.appendingPathComponent("Contents/Info.plist")
        if fm.fileExists(atPath: contents.path) {
            return (contents, url.appendingPathComponent("Contents/Resources"))
        }
        let wrapped = url.appendingPathComponent("WrappedBundle")
        if fm.fileExists(atPath: wrapped.path) {
            let inner = wrapped.resolvingSymlinksInPath()
            return (inner.appendingPathComponent("Info.plist"), inner)
        }
        let wrapper = url.appendingPathComponent("Wrapper")
        if let items = try? fm.contentsOfDirectory(atPath: wrapper.path),
           let app = items.first(where: { $0.lowercased().hasSuffix(".app") }) {
            let inner = wrapper.appendingPathComponent(app)
            return (inner.appendingPathComponent("Info.plist"), inner)
        }
        let flat = url.appendingPathComponent("Info.plist")
        if fm.fileExists(atPath: flat.path) { return (flat, url) }
        return nil
    }

    static let zhLprojs = ["zh-Hans", "zh_CN", "zh-CN", "zh_Hans", "zh-Hans-CN", "zh_SG", "zh"]
    static let zhLoctableKeys = ["zh_CN~mac", "zh_CN", "zh-Hans", "zh_Hans", "zh-CN", "zh-Hans-CN", "zh"]

    /// 中文本地化名：各 zh lproj 的 InfoPlist.strings + Resources/InfoPlist.loctable
    static func chineseNames(resources: URL) -> [String] {
        var out: [String] = []
        func take(_ d: NSDictionary?) {
            guard let d else { return }
            for k in ["CFBundleDisplayName", "CFBundleName"] {
                if let s = d[k] as? String { out.append(s) }
            }
        }
        for l in zhLprojs {
            let u = resources.appendingPathComponent("\(l).lproj/InfoPlist.strings")
            if fm.fileExists(atPath: u.path) { take(NSDictionary(contentsOf: u)) }
        }
        let lt = resources.appendingPathComponent("InfoPlist.loctable")
        if fm.fileExists(atPath: lt.path), let d = NSDictionary(contentsOf: lt) {
            for k in zhLoctableKeys { take(d[k] as? NSDictionary) }
        }
        return out
    }

    static func clean(_ s: String?) -> String? {
        guard var t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if t.contains("$(") || t.contains("${") { return nil }       // 未展开的构建变量
        if t.lowercased().hasSuffix(".app") { t = String(t.dropLast(4)) }
        return t.isEmpty ? nil : t
    }

    /// 读取一个 .app 的名称与属性
    static func read(_ url: URL, weight: Double, isUser: Bool) -> RawApp? {
        guard let loc = locate(url) else { return nil }
        let info = (NSDictionary(contentsOf: loc.info) as? [String: Any]) ?? [:]
        let bundleID = info["CFBundleIdentifier"] as? String
        let zh = chineseNames(resources: loc.resources).compactMap(clean)
        let fsName = clean(fm.displayName(atPath: url.path))
        let dispName = clean(info["CFBundleDisplayName"] as? String)
        let bundleName = clean(info["CFBundleName"] as? String)
        let fileName = clean(url.deletingPathExtension().lastPathComponent)

        // displayName：优先中文（本地化名 → Finder 显示名 → Info.plist），否则 Finder 显示名
        let ordered = zh + [fsName, dispName, bundleName, fileName].compactMap { $0 }
        guard !ordered.isEmpty else { return nil }
        let display = ordered.first(where: containsHan)
            ?? fsName ?? dispName ?? bundleName ?? fileName ?? ordered[0]

        var names: [(String, Double)] = []
        for n in ordered { names.append((n, 1.0)) }
        // 派生名：中英混排按空格拆分（「Keynote 讲演」→ Keynote / 讲演）；剥离「专业版」等后缀
        for n in ordered {
            if containsHan(n) && n.unicodeScalars.contains(where: { NormText.isLatinAlnum($0.value) }) {
                for part in n.split(whereSeparator: { $0.isWhitespace }) where part.count >= 2 && part.count < n.count {
                    names.append((String(part), 0.85))
                }
            }
            let lower = n.lowercased()
            for suf in derivableSuffixes where lower.hasSuffix(suf) && lower.count > suf.count + 1 {
                let base = String(n.dropLast(suf.count)).trimmingCharacters(in: .whitespaces)
                if base.count >= 2 { names.append((base, 0.85)) }
            }
        }

        var w = weight
        if bool(info["LSUIElement"]) || bool(info["LSBackgroundOnly"]) { w = min(w, 0.9) }
        let entry = AppEntry(displayName: display, bundleURL: url, bundleID: bundleID, names: [])
        return RawApp(entry: entry, canonicalPath: canonicalPath(url), names: names, weight: w,
                      isUser: isUser, isRunning: false)
    }

    /// 完整扫描
    static func scanAll() -> [RawApp] {
        var plan: [(String, Double, Bool)] = []          // (路径, 权重, 是否用户应用)
        func add(_ dir: String, _ depth: Int, _ w: Double, _ user: Bool) {
            var list: [String] = []
            collect(dir, depth: depth, into: &list)
            plan += list.map { ($0, w, user) }
        }
        add("/Applications", 2, 1.0, true)
        add(fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path, 2, 1.0, true)
        add("/System/Applications", 2, 1.0, false)
        add("/System/Library/CoreServices/Applications", 1, 0.95, false)
        plan.append(("/System/Library/CoreServices/Finder.app", 1.0, false))

        var seenPath = Set<String>()
        var seenID = Set<String>()
        var raws: [RawApp] = []
        func accept(_ r: RawApp) -> Bool {
            if seenPath.contains(r.canonicalPath) { return false }
            if let id = r.entry.bundleID?.lowercased(), seenID.contains(id) { return false }
            seenPath.insert(r.canonicalPath)
            if let id = r.entry.bundleID?.lowercased() { seenID.insert(id) }
            return true
        }
        for (p, w, user) in plan {
            let u = URL(fileURLWithPath: p)
            if seenPath.contains(canonicalPath(u)) { continue }
            if let r = read(u, weight: w, isUser: user), accept(r) { raws.append(r) }
        }

        // 并入正在运行的 regular 应用（可能装在非常规位置）；同时标记运行状态
        var runningPaths = Set<String>()
        var runningIDs = Set<String>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let u = app.bundleURL else { continue }
            let comps = u.standardizedFileURL.pathComponents.dropLast()
            if comps.contains(where: { $0.lowercased().hasSuffix(".app") }) { continue }   // 嵌在其它 .app 里的 helper
            runningPaths.insert(canonicalPath(u))
            if let id = app.bundleIdentifier?.lowercased() { runningIDs.insert(id) }
            if seenPath.contains(canonicalPath(u)) { continue }
            if let id = app.bundleIdentifier?.lowercased(), seenID.contains(id) { continue }
            if var r = read(u, weight: 1.0, isUser: true), accept(r) {
                r.isRunning = true
                raws.append(r)
            }
        }
        for i in raws.indices {
            if runningPaths.contains(raws[i].canonicalPath) { raws[i].isRunning = true }
            if let id = raws[i].entry.bundleID?.lowercased(), runningIDs.contains(id) { raws[i].isRunning = true }
        }
        return raws
    }
}

// MARK: - AppCatalog

final class AppCatalog {
    static let shared = AppCatalog()

    private let lock = NSLock()
    private var index: CatalogIndex = .empty
    private let scanQueue = DispatchQueue(label: "tapkite.appcatalog.scan", qos: .utility)
    private var browserCache: (at: CFAbsoluteTime, entry: AppEntry?)?

    init() {}

    // MARK: 扫描

    /// 后台扫描，线程安全地替换条目；completion 在主线程
    func reload(completion: (() -> Void)? = nil) {
        scanQueue.async { [weak self] in
            guard let self else { return }
            self.reloadSync()
            if let completion { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// 同步扫描（启动时 / 测试用）
    func reloadSync() {
        let t0 = CFAbsoluteTimeGetCurrent()
        let raws = Scanner.scanAll()
        let idx = CatalogIndex(raws: raws, buildSeconds: CFAbsoluteTimeGetCurrent() - t0)
        lock.lock()
        index = idx
        browserCache = nil
        lock.unlock()
    }

    private var snapshot: CatalogIndex {
        lock.lock(); defer { lock.unlock() }
        return index
    }

    /// 线程安全
    var entries: [AppEntry] { snapshot.entries }

    /// 上次扫描耗时（秒），诊断用
    var lastScanSeconds: Double { snapshot.buildSeconds }

    func entry(bundleID: String) -> AppEntry? {
        let s = snapshot
        return s.byBundleID[bundleID.lowercased()].map { s.entries[$0] }
    }

    // MARK: 默认浏览器

    var defaultBrowser: AppEntry? {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if let c = browserCache, now - c.at < 10 { lock.unlock(); return c.entry }
        lock.unlock()
        var result: AppEntry? = nil
        if let probe = URL(string: "https://www.apple.com"),
           let url = NSWorkspace.shared.urlForApplication(toOpen: probe) {
            let s = snapshot
            if let i = s.byPath[Scanner.canonicalPath(url)] ?? s.byPath[url.standardizedFileURL.path] {
                result = s.entries[i]
            } else if let id = Bundle(url: url)?.bundleIdentifier, let i = s.byBundleID[id.lowercased()] {
                result = s.entries[i]
            } else if let r = Scanner.read(url, weight: 1.0, isUser: true) {
                let names = r.names.map { $0.0 }
                result = AppEntry(displayName: r.entry.displayName, bundleURL: url, bundleID: r.entry.bundleID, names: names)
            }
        }
        lock.lock(); browserCache = (now, result); lock.unlock()
        return result
    }

    // MARK: 匹配

    /// 匹配候选（归一化下标区间）
    struct Candidate {
        let name: Int
        let start: Int
        let end: Int
        /// 0 = 精确/子串，1 = 拼音同音，2 = 近音
        let kind: Int
        let weight: Double
    }

    private static func better(_ a: Candidate, than b: Candidate?) -> Bool {
        guard let b else { return true }
        let la = a.end - a.start, lb = b.end - b.start
        if la != lb { return la > lb }
        if a.weight != b.weight { return a.weight > b.weight }
        return a.start < b.start
    }

    private func resolve(_ s: CatalogIndex, _ rec: CatalogIndex.NameRec, browser: AppEntry?) -> AppEntry? {
        rec.entry < 0 ? browser : s.entries[rec.entry]
    }

    /// 精确 / 子串候选（全部）
    private func exactCandidates(_ s: CatalogIndex, _ n: NormText, _ lo: Int, _ hi: Int, browser: AppEntry?) -> [Candidate] {
        var out: [Candidate] = []
        guard lo < hi else { return out }
        for i in lo..<hi {
            guard let list = s.byFirst[n.scalars[i]] else { continue }
            for ni in list {
                let rec = s.names[ni]
                let L = rec.norm.count
                if L < 2 || i + L > hi { continue }
                var ok = true
                var k = 1
                while k < L { if n.scalars[i + k] != rec.norm[k] { ok = false; break }; k += 1 }
                if !ok { continue }
                // 英文名要求单词边界：「password」里不能命中「word」
                if rec.latinHead && i > lo && NormText.isLatinAlnum(n.scalars[i - 1]) && !n.gapBefore[i] { continue }
                if rec.latinTail && i + L < hi && NormText.isLatinAlnum(n.scalars[i + L]) && !n.gapBefore[i + L] { continue }
                if rec.entry < 0 && browser == nil { continue }
                let w = rec.entry < 0 ? rec.weight : rec.weight * s.entryWeight[rec.entry]
                out.append(Candidate(name: ni, start: i, end: i + L, kind: 0, weight: w))
            }
        }
        return out
    }

    /// 拼音同音 / 近音候选中最好的一个
    private func pinyinCandidate(_ s: CatalogIndex, _ n: NormText, _ lo: Int, _ hi: Int, browser: AppEntry?) -> (Candidate?, Candidate?) {
        guard lo < hi, n.scalars[lo..<hi].contains(where: Pinyin.isHan) else { return (nil, nil) }
        let us = Pinyin.units(n, lo, hi)
        let ids = us.map { s.sylID[$0.text] ?? -1 }
        let fids = us.map { s.fuzzyID[Pinyin.fuzzy($0.text)] ?? -1 }
        var bestP: Candidate? = nil
        var bestF: Candidate? = nil
        for u in 0..<us.count {
            if ids[u] >= 0, let list = s.bySyl[ids[u]] {
                for ni in list {
                    let rec = s.names[ni]
                    let k = rec.syl.count
                    if u + k > us.count { continue }
                    var ok = true
                    for j in 1..<k where ids[u + j] != rec.syl[j] { ok = false; break }
                    if !ok { continue }
                    if rec.entry < 0 && browser == nil { continue }
                    let w = rec.entry < 0 ? rec.weight : rec.weight * s.entryWeight[rec.entry]
                    let c = Candidate(name: ni, start: us[u].start, end: us[u + k - 1].end, kind: 1, weight: w)
                    if Self.better(c, than: bestP) { bestP = c }
                }
            }
            if fids[u] >= 0, let list = s.byFuzzy[fids[u]] {
                for ni in list {
                    let rec = s.names[ni]
                    let k = rec.syl.count
                    if u + k > us.count { continue }
                    var diff = 0
                    var ok = true
                    for j in 0..<k {
                        if ids[u + j] == rec.syl[j] { continue }
                        if fids[u + j] >= 0 && fids[u + j] == rec.fsyl[j] { diff += 1; if diff > 1 { ok = false; break } }
                        else { ok = false; break }
                    }
                    if !ok || diff != 1 { continue }
                    if rec.entry < 0 && browser == nil { continue }
                    let w = rec.entry < 0 ? rec.weight : rec.weight * s.entryWeight[rec.entry]
                    let c = Candidate(name: ni, start: us[u].start, end: us[u + k - 1].end, kind: 2, weight: w)
                    if Self.better(c, than: bestF) { bestF = c }
                }
            }
        }
        return (bestP, bestF)
    }

    /// 在归一化文本的 [lo, hi) 中找最可能被提及的应用。
    /// 规则：精确子串最长优先；拼音候选只有在「覆盖精确候选且更长」时才胜出（「起业微信」→企业微信），
    /// 没有精确候选时取拼音同音，再没有才取近音。
    func bestCandidate(in n: NormText, _ lo: Int = 0, _ hi: Int? = nil, allowPinyin: Bool = true) -> (Candidate, AppEntry, CatalogIndex.NameRec)? {
        let s = snapshot
        let hi = hi ?? n.count
        guard lo < hi, !s.names.isEmpty else { return nil }
        let browser = needsBrowser(s, n, lo, hi) ? defaultBrowser : nil
        var bestE: Candidate? = nil
        for c in exactCandidates(s, n, lo, hi, browser: browser) where Self.better(c, than: bestE) { bestE = c }
        var chosen = bestE
        if allowPinyin {
            let (p, f) = pinyinCandidate(s, n, lo, hi, browser: browser)
            for alt in [p, f].compactMap({ $0 }) {
                if let e = chosen {
                    // 拼音候选覆盖精确候选且更长：「起业微信」→企业微信、「网易云因乐」→网易云音乐（吃掉整个名字）
                    if alt.start <= e.start && alt.end >= e.end && alt.end - alt.start > e.end - e.start {
                        chosen = alt
                    }
                } else {
                    chosen = alt
                }
            }
        }
        guard let c = chosen else { return nil }
        let rec = s.names[c.name]
        guard let e = resolve(s, rec, browser: browser) else { return nil }
        return (c, e, rec)
    }

    /// 文本里是否可能出现默认浏览器别名（避免每次匹配都查询 LaunchServices）
    private func needsBrowser(_ s: CatalogIndex, _ n: NormText, _ lo: Int, _ hi: Int) -> Bool {
        let str = NormText.string(n.scalars[lo..<hi])
        return str.contains("浏览器") || str.contains("上网")
    }

    /// 所有精确命中的应用名区间（解析器用来避免在应用名内部切分复合句，如「和平精英」）
    func exactSpans(in n: NormText) -> [Range<Int>] {
        let s = snapshot
        return exactCandidates(s, n, 0, n.count, browser: nil).map { $0.start..<$0.end }
    }

    private static func score(kind: Int, whole: Bool, weight: Double, coverage: Double = 1) -> Double {
        let base: Double
        switch kind {
        case 0: base = whole ? 1.0 : 0.9
        case 1: base = 0.75
        default: base = 0.6
        }
        return min(1, base * weight) * coverage
    }

    /// 在整句中查找被提及的应用，返回匹配及其在句中的范围（供解析器剥离），最长匹配优先
    func find(in sentence: String) -> (AppMatch, Range<String.Index>)? {
        let n = NormText(sentence)
        guard let (c, e, rec) = bestCandidate(in: n), let r = n.originalRange(c.start..<c.end) else { return nil }
        let whole = c.start == 0 && c.end == n.count
        return (AppMatch(entry: e, score: Self.score(kind: c.kind, whole: whole, weight: c.weight), matchedName: rec.raw), r)
    }

    /// 解析器内部用的匹配结果：归一化区间 + 匹配方式
    struct SpanMatch {
        let match: AppMatch
        let span: Range<Int>
        /// 0 = 精确/子串，1 = 拼音同音，2 = 近音
        let kind: Int
        var isExact: Bool { kind == 0 }
    }

    /// 解析器内部用：返回归一化区间与匹配方式
    func findSpan(in n: NormText, _ lo: Int = 0, _ hi: Int? = nil) -> SpanMatch? {
        guard let (c, e, rec) = bestCandidate(in: n, lo, hi) else { return nil }
        let whole = c.start == lo && c.end == (hi ?? n.count)
        let m = AppMatch(entry: e, score: Self.score(kind: c.kind, whole: whole, weight: c.weight), matchedName: rec.raw)
        return SpanMatch(match: m, span: c.start..<c.end, kind: c.kind)
    }

    /// 匹配时可从片段两端剥离的动词 / 语气词（让 match 既能接受整句也能接受片段）
    private static let edgeWords: [[UInt32]] = [
        "强制退出", "打开一下", "切换到", "切换至", "帮我打开", "给我打开", "打开", "启动", "运行", "开启", "关闭", "关掉",
        "退出", "隐藏", "切到", "进入", "回到", "请", "帮我", "给我", "麻烦", "把", "去", "开", "用",
    ].map { NormText($0).scalars }.sorted { $0.count > $1.count }
    private static let tailWords: [[UInt32]] = [
        "一下", "应用程序", "应用", "软件", "程序", "客户端", "app", "吧", "啊", "呀", "呢", "关掉", "关了", "退出", "打开",
    ].map { NormText($0).scalars }.sorted { $0.count > $1.count }

    private static func stripEdges(_ n: NormText) -> Range<Int> {
        var lo = 0, hi = n.count
        var changed = true
        while changed && lo < hi {
            changed = false
            for w in edgeWords where hi - lo > w.count && Array(n.scalars[lo..<(lo + w.count)]) == w {
                lo += w.count; changed = true; break
            }
            for w in tailWords where hi - lo > w.count && Array(n.scalars[(hi - w.count)..<hi]) == w {
                hi -= w.count; changed = true; break
            }
        }
        return lo..<hi
    }

    /// 从一段文本（可能是整句或已剥离动词的片段）中找最可能指代的应用。
    /// 带阈值：应用名需覆盖剥离动词后片段的大部分（精确 ≥60%，拼音 ≥75%），
    /// 因此「搜索天气」「打开深色模式」不会命中任何应用。
    func match(_ text: String) -> AppMatch? {
        let n = NormText(text)
        guard !n.isEmpty else { return nil }
        let s = snapshot
        let r = Self.stripEdges(n)
        // 1. 整段精确相等
        for range in [0..<n.count, r] where !range.isEmpty {
            let key = NormText.string(n.scalars[range])
            if let list = s.byKey[key] {
                let browser = list.contains(where: { s.names[$0].entry < 0 }) ? defaultBrowser : nil
                var best: (Double, Int)? = nil
                for ni in list {
                    let rec = s.names[ni]
                    if rec.entry < 0 && browser == nil { continue }
                    let w = rec.entry < 0 ? rec.weight : rec.weight * s.entryWeight[rec.entry]
                    if best == nil || w > best!.0 { best = (w, ni) }
                }
                if let (w, ni) = best, let e = resolve(s, s.names[ni], browser: browser) {
                    return AppMatch(entry: e, score: Self.score(kind: 0, whole: true, weight: w), matchedName: s.names[ni].raw)
                }
            }
        }
        // 2. 片段内子串 / 拼音，按覆盖率设阈值
        guard !r.isEmpty, let (c, e, rec) = bestCandidate(in: n, r.lowerBound, r.upperBound) else { return nil }
        let coverage = Double(c.end - c.start) / Double(r.count)
        let threshold: Double = c.kind == 0 ? 0.6 : (c.kind == 1 ? 0.75 : 0.8)
        guard coverage >= threshold else { return nil }
        return AppMatch(entry: e, score: Self.score(kind: c.kind, whole: coverage >= 0.999, weight: c.weight, coverage: coverage),
                        matchedName: rec.raw)
    }

    // MARK: 语音识别词表

    /// 给语音识别器的上下文词表（最常用应用名 + 别名），最多 limit 个
    func contextualStrings(limit: Int) -> [String] {
        let s = snapshot
        var out: [String] = []
        var seen = Set<String>()
        func add(_ x: String) {
            guard out.count < limit else { return }
            let t = x.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 2, seen.insert(t.lowercased()).inserted else { return }
            out.append(t)
        }
        // 调用方通常只取前几十个，所以把识别器最容易听错的放前面：
        // 1. 正在运行的应用；英文名应用还有别的正式名字时一并加上（Finder 名和 Info.plist 显示名不同的应用）
        for i in s.entries.indices where s.isRunning[i] { add(s.entries[i].displayName) }
        for i in s.entries.indices where s.isRunning[i] && !Scanner.containsHan(s.entries[i].displayName) {
            for n in s.officialNames[i] where !Scanner.containsHan(n) { add(n) }
        }
        // 2. 用户安装的中文名应用（飞书、钉钉、豆包……品牌名最容易被听成同音字）
        for i in s.entries.indices where s.isUser[i] && s.entryWeight[i] >= 1 && Scanner.containsHan(s.entries[i].displayName) {
            add(s.entries[i].displayName)
        }
        // 3. 已安装应用的中文别名（网易云、企业微信……）
        for a in s.installedAliases where Scanner.containsHan(a) { add(a) }
        // 4. 用户安装的英文名应用
        for i in s.entries.indices where s.isUser[i] && s.entryWeight[i] >= 1 { add(s.entries[i].displayName) }
        // 5. 系统应用
        for i in s.entries.indices where !s.isUser[i] && s.entryWeight[i] >= 1 { add(s.entries[i].displayName) }
        // 6. 其余（菜单栏工具、英文别名）
        for i in s.entries.indices { add(s.entries[i].displayName) }
        for a in s.installedAliases { add(a) }
        return out
    }

    // MARK: 读音近似

    /// 按读音找最接近的应用：其它方式都没找到时的兜底。识别器常把英文应用名听成读音相近的英文词、
    /// 拆开的单词或同音汉字。
    /// 两边都是英文时比读音键的编辑距离；汉字 ↔ 英文只认读音完全相同；两边都是汉字的交给拼音匹配，这里不管。
    /// 只在前台应用 / 正在运行的应用里找，不碰后台助手
    func soundAlike(_ text: String) -> AppMatch? {
        let q = SoundKey(text)
        guard q.key.count >= 2, q.latinOnly || q.hanOnly else { return nil }
        let s = snapshot
        var best: (sim: Double, running: Bool, weight: Double, rec: Int)? = nil
        for (ni, rec) in s.names.enumerated() where rec.entry >= 0 {
            let e = rec.entry
            guard s.isRunning[e] || s.entryWeight[e] >= 0.95 else { continue }
            let k = SoundKey(rec.raw)
            guard k.key.count >= 2 else { continue }
            let sim: Double
            if q.latinOnly && k.latinOnly {
                guard q.key[0] == k.key[0] else { continue }   // 开头的音一般不会听错，不同的视为另一个词
                sim = SoundKey.similarity(q.key, k.key)
                let len = max(q.key.count, k.key.count)
                guard sim == 1 || (len >= 4 && sim >= 0.75) || (len >= 7 && sim >= 0.7) else { continue }
            } else if (q.latinOnly && k.hanOnly) || (q.hanOnly && k.latinOnly) {
                guard q.key == k.key else { continue }
                sim = 1
            } else {
                continue
            }
            let c = (sim: sim, running: s.isRunning[e], weight: rec.weight * s.entryWeight[e], rec: ni)
            if let b = best, (b.sim, b.running ? 1 : 0, b.weight) >= (c.sim, c.running ? 1 : 0, c.weight) { continue }
            best = c
        }
        guard let b = best else { return nil }
        let rec = s.names[b.rec]
        return AppMatch(entry: s.entries[rec.entry], score: 0.6 * b.sim, matchedName: rec.raw)
    }
}
