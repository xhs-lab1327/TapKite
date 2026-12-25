// ComposerModel.swift — 字条（AI 手势之后打字）的纯逻辑：去向、带上的东西、没发的草稿、连按修饰键唤起
//
// 字条 = 打字时的那张小条（面板和排版在 Composer.swift）：
// - 左边是去向：默认「自动」（发出时照「接着问还是新开」的规矩判断，见 AgentRouter），按 Tab 可以自己选；
//   ⌘N 直接选新对话，⌘1、⌘2… 选右上角那一排从左往右数第几个对话；
// - 上面一排是带上的东西：长按处的场景、之后再长按的别处、贴进来 / 截下来的图和文件，每个都能去掉；
//   鼠标停在标签上 / 点一下看它的预览（ComposerPreview：到底带了什么）；
// - 有内容时点别处只是停在原地，Esc 才丢；丢掉的 10 分钟内能拿回来。
// 这里只有判断和文字，不碰界面，ComposerTests 直接测。
import Foundation
import CoreGraphics

// MARK: - 去向

enum ComposerDestination: Equatable {
    /// 发出时再判断（在输入框上：改写还是提问也一起判断）
    case auto
    /// 新开一个对话
    case new
    /// 改写长按处输入框里的字（只在按着输入框时有）
    case rewrite
    /// 接着这个对话（RouteCandidate.id）
    case conversation(String)

    var isAuto: Bool { self == .auto }
}

/// 去向列表里的一行
struct ComposerDestinationRow: Equatable, Identifiable {
    var destination: ComposerDestination
    var title: String
    /// 第二行小字：最后一问、「正在做 · 这句当插话」、自动此刻的判断
    var detail: String?
    /// SF Symbol（对话行有应用图标时不用）
    var symbol: String
    /// 对话那次长按的应用：行首画它的图标
    var bundleID: String?
    /// 行尾写的快捷键：「⌘N」「⌘2」
    var key: String? = nil

    var id: String {
        switch destination {
        case .auto: return "auto"
        case .new: return "new"
        case .rewrite: return "rewrite"
        case .conversation(let id): return "c:" + id
        }
    }
}

/// 胶囊左边那一小块
struct ComposerToken: Equatable {
    var text: String
    /// 自动时跟在后面的小字：此刻判断会接着的那个对话（判断是新开时没有）
    var guess: String?
    var symbol: String
    /// 用户自己选的（画成实心的小块；自动是淡的）
    var picked: Bool
}

enum ComposerDestinations {
    /// 列表里最多列几个开着的对话、几个星标对话
    static let maxConversations = 6
    static let maxStarred = 4
    static let autoTitle = "自动"
    static let newTitle = "新对话"
    static let rewriteTitle = "改写"
    /// 选「新对话」的快捷键
    static let newKey = "⌘N"
    /// ⌘1、⌘2… 最多数到几
    static let maxNumbered = 9
    /// 去向列表底下的一句：数字是怎么数的（右上角有对话时才写）
    static let numberedHint = "⌘1、⌘2… 是右上角那一排从左往右数第几个"

    /// 第 n 个（从 0 数）的快捷键写成什么
    static func numberKey(_ n: Int) -> String { "⌘\(n + 1)" }

    /// 在字条里按了 ⌘ 加这个键（小写）：选哪个去向。n = 新对话；1~9 = 右上角那一排从左往右数第几个对话（numbered：它们的 id，
    /// 从左往右）。不是这几个键、那个位置上没有对话 → nil
    static func shortcut(_ key: String, numbered: [String]) -> ComposerDestination? {
        if key == "n" { return .new }
        guard key.count == 1, let n = Int(key), n >= 1, n <= min(maxNumbered, numbered.count) else { return nil }
        return .conversation(numbered[n - 1])
    }

    /// 这个键是不是选去向的快捷键（是的话，没有对应的对话也不交给输入框）
    static func isShortcut(_ key: String) -> Bool {
        key == "n" || (key.count == 1 && (Int(key).map { $0 >= 1 && $0 <= maxNumbered } ?? false))
    }

    /// 去向列表：自动、新对话、（按着输入框时）改写输入框、开着的对话（新的在前；锁定的主会话排第一）、星标对话
    /// - starred：标了星、现在没开着的对话（最近更新的在前）：选了会照记录重新打开、接着问。已经开着的不重复列
    /// - running：正在做的对话 id（发过去算插话）
    /// - preview：自动此刻的判断（nil = 这时判断不了：按着输入框、要等发出时问快速模型）
    /// - numbered：右上角那一排从左往右的对话 id：行尾写上 ⌘1、⌘2…（列表的先后不变）
    static func rows(candidates: [RouteCandidate], starred: [RouteCandidate] = [], running: Set<String> = [], field: String?,
                     preview: RouteDecision?, numbered: [String] = []) -> [ComposerDestinationRow] {
        func key(_ id: String) -> String? {
            numbered.prefix(maxNumbered).firstIndex(of: id).map(numberKey)
        }
        var out = [ComposerDestinationRow(destination: .auto, title: "自动判断",
                                          detail: autoDetail(preview, candidates: candidates, field: field), symbol: "sparkles")]
        out.append(ComposerDestinationRow(destination: .new, title: newTitle, detail: nil, symbol: "plus.bubble", key: newKey))
        if let field {
            out.append(ComposerDestinationRow(destination: .rewrite, title: "改写输入框里的字",
                                              detail: field.isEmpty ? nil : "\(field)的输入框", symbol: "pencil.line"))
        }
        for c in ordered(candidates).prefix(maxConversations) {
            var detail = AgentRouter.clip(c.lastQuestion, 26)
            if running.contains(c.id) { detail = "正在做 · 这句当插话" }
            else if c.isMain { detail = "主会话" + (detail.isEmpty ? "" : " · " + detail) }
            out.append(ComposerDestinationRow(destination: .conversation(c.id), title: topic(c, 18),
                                              detail: detail.isEmpty ? nil : detail, symbol: "bubble.left", bundleID: c.bundleID, key: key(c.id)))
        }
        let open = Set(candidates.map(\.id))
        for c in starred.filter({ !open.contains($0.id) }).prefix(maxStarred) {
            let last = AgentRouter.clip(c.lastQuestion, 22)
            out.append(ComposerDestinationRow(destination: .conversation(c.id), title: topic(c, 18),
                                              detail: last.isEmpty ? "星标" : "星标 · " + last, symbol: starSymbol))
        }
        return out
    }

    /// 星标对话那几行前面的图标
    static let starSymbol = "star.fill"

    /// 新的在前；锁定的主会话排第一
    static func ordered(_ candidates: [RouteCandidate]) -> [RouteCandidate] {
        candidates.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            return a.lastActive > b.lastActive
        }
    }

    /// 左边那一小块。candidates：能选的对话（开着的 + 星标的）。选的对话已经不在里面（关了、取消了星标）→ 退回自动
    static func token(_ d: ComposerDestination, candidates: [RouteCandidate], preview: RouteDecision?) -> ComposerToken {
        switch d {
        case .new:
            return ComposerToken(text: newTitle, guess: nil, symbol: "plus.bubble", picked: true)
        case .rewrite:
            return ComposerToken(text: rewriteTitle, guess: nil, symbol: "pencil.line", picked: true)
        case .conversation(let id):
            if let c = candidates.first(where: { $0.id == id }) {
                return ComposerToken(text: topic(c, 8), guess: nil, symbol: "arrow.turn.down.right", picked: true)
            }
            fallthrough
        case .auto:
            let guess = preview?.continueID.flatMap { id in candidates.first { $0.id == id } }.map { topic($0, 6) }
            return ComposerToken(text: autoTitle, guess: guess, symbol: "sparkles", picked: false)
        }
    }

    /// 选的去向还在不在（candidates：开着的 + 星标的）：对话关掉了、输入框那个标签去掉了 → 退回自动
    static func valid(_ d: ComposerDestination, candidates: [RouteCandidate], hasField: Bool) -> ComposerDestination {
        switch d {
        case .auto, .new: return d
        case .rewrite: return hasField ? d : .auto
        case .conversation(let id): return candidates.contains { $0.id == id } ? d : .auto
        }
    }

    /// Tab / ⇧Tab：在列表里往下 / 往上挪一行（到头绕回去）
    static func step(_ rows: [ComposerDestinationRow], from current: Int, by delta: Int) -> Int {
        guard !rows.isEmpty else { return 0 }
        return ((current + delta) % rows.count + rows.count) % rows.count
    }

    private static func topic(_ c: RouteCandidate, _ n: Int) -> String {
        let t = AgentRouter.clip(c.topic, n)
        return t.isEmpty ? "对话" : t
    }

    private static func autoDetail(_ preview: RouteDecision?, candidates: [RouteCandidate], field: String?) -> String? {
        guard let p = preview else { return field == nil ? nil : "发出时判断是改写还是提问" }
        guard let id = p.continueID, let c = candidates.first(where: { $0.id == id }) else { return "现在会新开一个对话" }
        return "现在会接着「\(topic(c, 14))」"
    }
}

// MARK: - 带上的东西

/// 字条上面那排小标签里的一个
struct ComposerChip: Equatable, Identifiable {
    enum Kind: Equatable {
        /// 长按处的场景（应用、窗口、选中的字、手指下的内容…）
        case scene
        /// 长按处的输入框（内容一起带上；去掉它 = 不改也不看这个输入框）
        case field
        /// 贴进来 / 截下来的图
        case image
        /// 贴进来 / 拖进来的文件
        case file
        /// 场景还在取
        case pending
    }
    var id: Int
    var kind: Kind
    var title: String
    /// 场景 / 输入框：那个应用（画图标）
    var bundleID: String?
    /// 图片 / 文件的路径
    var path: String?
    /// 点一下标签看到的：这一样到底带了些什么（一行一条）
    var detail: [String] = []
}

/// 场景里有什么（从 AppContext 摘出来的；标签上的字、点开看到的说明只看这些）
struct ComposerSceneFacts: Equatable {
    var app: String
    var window: String? = nil
    var selection: Int? = nil
    var pointed: Int? = nil
    /// 手指下是图片 / 没有文字的画面（已截图）：true = 界面标明是图片
    var image: Bool? = nil
    var terminal: Bool = false
    /// 长按在输入框上：输入框里有多少字
    var field: Int? = nil
    /// 网页地址
    var url: String? = nil
    /// 选中的文字 / 手指按住的内容的原文（点开标签时给开头一段看）
    var selectionText: String? = nil
    var pointedText: String? = nil
    /// 还带了它前面、后面紧挨着的文字
    var around: Bool = false
    /// 那里的链接有几个
    var links: Int = 0
    /// 终端画面上的字的原文（标签上写有多少字，预览里给最后几行看）
    var terminalText: String? = nil
    /// 输入框里的字的原文
    var fieldText: String? = nil
    /// 手指下那张图 / 那块画面截下来的文件
    var imagePath: String? = nil
}

/// 标签的预览：鼠标停在标签上、点一下标签看到的 —— 这一样到底带了什么（原文、图）
struct ComposerPreview: Equatable {
    /// 带上的一块内容
    struct Block: Equatable, Identifiable {
        var id: Int
        /// 这一块是什么：「选中的 120 个字」「终端画面上最后 38 行」
        var label: String
        /// 原文（已经截到放得下的长度）
        var text: String? = nil
        /// 用等宽字（终端画面）
        var mono = false
        /// 原文没给全：没显示的还有多少（「后面还有 84 字」「前面还有 31 行」）
        var more: String? = nil
        /// 图（截下来的那一块、贴进来的图片）的路径
        var image: String? = nil
    }
    /// 标签上的字（写全）
    var title: String
    /// 是哪儿：应用、窗口、网页；文件的路径、大小
    var meta: [String]
    var blocks: [Block] = []
    /// 最下面的小字：还顺带带了什么；只带了窗口时怎么指定内容
    var notes: [String] = []

    /// 写成一段纯文字（自测、无障碍读的是这个）
    var plain: String {
        var lines = [title] + meta
        for b in blocks {
            lines.append(b.label)
            if let t = b.text { lines.append(t) }
            if let i = b.image { lines.append(i) }
            if let m = b.more { lines.append(m) }
        }
        return (lines + notes).joined(separator: "\n")
    }
}

enum ComposerChips {
    /// 一张字条最多带几样（和卡片输入框的附件上限一样）
    static let max = 8
    static let pendingTitle = "正在看这里…"

    /// 场景标签上的字：「Safari · 选中 120 字」「备忘录 · 输入框 86 字」「微信 · 一张图」「终端 · 画面上的字」「访达 ·「下载」」
    static func title(_ f: ComposerSceneFacts) -> String {
        let app = AgentRouter.clip(f.app, 12)
        let what: String?
        if let n = f.field { what = n > 0 ? "输入框 \(n) 字" : "输入框" }
        else if let n = f.selection, n > 0 { what = "选中 \(n) 字" }
        else if let image = f.image { what = image ? "一张图" : "一块画面" }
        else if f.terminal { what = (letters(f.terminalText)).map { "画面上的 \($0) 字" } ?? "画面上的字" }
        else if let n = f.pointed, n > 0 { what = "按住的 \(n) 字" }
        else if let w = f.window.map({ AgentRouter.clip($0, 10) }), !w.isEmpty, w.caseInsensitiveCompare(app) != .orderedSame { what = "窗口「\(w)」" }
        else { what = nil }
        return what.map { app + " · " + $0 } ?? app
    }

    /// 点开场景标签看到的：到底带了些什么，一行一条。只带了「是哪个窗口」时说清楚里面的内容没带、怎么指定内容
    static func detail(_ f: ComposerSceneFacts) -> [String] {
        var lines = ["应用：\(f.app)"]
        if let w = f.window?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty { lines.append("窗口：「\(AgentRouter.clip(w, 40))」") }
        if let u = f.url, !u.isEmpty { lines.append("网页：\(head(u, 60))") }
        var content = false
        if let n = f.field {
            lines.append(n > 0 ? "输入框里的 \(n) 个字（选「改写」改的就是它）" : "输入框（现在是空的）")
            content = true
        }
        if let n = f.selection, n > 0 {
            lines.append("选中的 \(n) 个字" + quote(f.selectionText))
            content = true
        }
        if let image = f.image {
            lines.append(image ? "按住的那张图（截了下来）" : "按住的那块画面（截了下来）")
            content = true
        }
        if let n = f.pointed, n > 0 {
            lines.append((f.image == nil ? "按住的 \(n) 个字" : "图旁边的 \(n) 个字") + quote(f.pointedText))
            content = true
        }
        if f.terminal {
            if let t = f.terminalText, let n = letters(t) { lines.append("终端画面上最后 \(rows(t).count) 行，\(n) 个字") }
            else { lines.append("终端画面上的字（最后几十行）") }
            content = true
        }
        if f.around { lines.append("它前面、后面紧挨着的文字") }
        if f.links > 0 { lines.append("那里的 \(f.links) 个链接") }
        if !content {
            lines.append("只带了是哪个窗口，里面的内容没带")
            lines.append("AI 需要时会自己去读这个窗口")
            lines.append("想指定内容：先选中文字再唤起")
            lines.append("或者用字条右边的按钮指一处，点「＋」截一块屏幕")
        }
        return lines
    }

    /// 点开图片 / 文件标签看到的
    static func detail(path: String, screenshot: Bool) -> [String] {
        screenshot ? ["截下来的一块屏幕", path] : [isImage(path) ? "图片" : "文件", path]
    }

    /// 一段字里不算空白有多少个字（没有 = nil）
    static func letters(_ text: String?) -> Int? {
        guard let n = text?.unicodeScalars.filter({ !CharacterSet.whitespacesAndNewlines.contains($0) }).count, n > 0 else { return nil }
        return n
    }

    /// 掐掉头尾的空行之后的各行（行尾的空白不要）
    private static func rows(_ text: String) -> [String] {
        var lines = text.components(separatedBy: .newlines).map { line -> String in
            var l = Substring(line)
            while let c = l.last, c.isWhitespace { l.removeLast() }
            return String(l)
        }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// 预览里给看的开头一段：最多这么多行、这么多字；没给全的说后面还有多少字
    static func opening(_ text: String, lines maxLines: Int = 6, chars maxChars: Int = 240) -> (text: String, more: String?) {
        let all = rows(text)
        let total = all.reduce(0) { $0 + $1.count }
        var shown: [String] = []
        var used = 0
        for line in all {
            guard shown.count < maxLines, used < maxChars else { break }
            let piece = String(line.prefix(maxChars - used))
            shown.append(piece)
            used += piece.count
        }
        return (shown.joined(separator: "\n"), total > used ? "后面还有 \(total - used) 字" : nil)
    }

    /// 预览里给看的最后一段（终端：新的在下面）：最多这么多行、这么多字；没给全的说前面还有多少行
    static func ending(_ text: String, lines maxLines: Int = 10, chars maxChars: Int = 420) -> (text: String, more: String?) {
        let all = rows(text)
        var shown: [String] = []
        var used = 0
        var cut = 0
        for line in all.reversed() {
            guard shown.count < maxLines, used < maxChars else { break }
            let piece = String(line.suffix(maxChars - used))
            cut = line.count - piece.count
            shown.insert(piece, at: 0)
            used += piece.count
        }
        let hidden = all.count - shown.count
        let more = hidden > 0 ? "前面还有 \(hidden) 行" : cut > 0 ? "这一行前面还有 \(cut) 字" : nil
        return (shown.joined(separator: "\n"), more)
    }

    /// 场景标签的预览：是哪儿 + 带上的每一块（原文开头一段 / 终端最后几行 / 截下来的图）
    static func preview(_ f: ComposerSceneFacts) -> ComposerPreview {
        var meta = ["应用：\(f.app)"]
        if let w = f.window?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty { meta.append("窗口：「\(AgentRouter.clip(w, 40))」") }
        if let u = f.url, !u.isEmpty { meta.append("网页：\(head(u, 60))") }
        var blocks: [ComposerPreview.Block] = []
        func add(_ label: String, text: String? = nil, last: Bool = false, mono: Bool = false, image: String? = nil) {
            let t = text.flatMap { letters($0) == nil ? nil : $0 }
            let cut = t.map { last ? ending($0) : opening($0) }
            blocks.append(ComposerPreview.Block(id: blocks.count, label: label, text: cut?.text, mono: mono, more: cut?.more, image: image))
        }
        if let n = f.field {
            if n > 0 { add("输入框里的 \(n) 个字（选「改写」改的就是它）", text: f.fieldText) } else { add("输入框（现在是空的）") }
        }
        if let n = f.selection, n > 0 { add("选中的 \(n) 个字", text: f.selectionText) }
        if let image = f.image { add(image ? "按住的那张图（截了下来）" : "按住的那块画面（截了下来）", image: f.imagePath) }
        if let n = f.pointed, n > 0 { add(f.image == nil ? "按住的 \(n) 个字" : "图旁边的 \(n) 个字", text: f.pointedText) }
        if f.terminal {
            if let t = f.terminalText, let n = letters(t) {
                add("终端画面上最后 \(rows(t).count) 行，\(n) 个字", text: t, last: true, mono: true)
            } else {
                add("终端画面上的字（最后几十行）")
            }
        }
        var notes: [String] = []
        if f.around { notes.append("还带了它前面、后面紧挨着的文字") }
        if f.links > 0 { notes.append("还带了那里的 \(f.links) 个链接") }
        if blocks.isEmpty {
            notes += ["只带了是哪个窗口，里面的内容没带", "AI 需要时会自己去读这个窗口", "想指定内容：先选中文字再唤起",
                      "或者用字条右边的按钮指一处，点「＋」截一块屏幕"]
        }
        return ComposerPreview(title: title(f), meta: meta, blocks: blocks, notes: notes)
    }

    /// 图片 / 文件标签的预览：图片给看图；文件写名字、多大、在哪。bytes：文件多大（查不到传 nil）
    static func preview(path: String, screenshot: Bool, bytes: Int?) -> ComposerPreview {
        let name = (path as NSString).lastPathComponent
        var meta: [String] = []
        if !screenshot { meta.append((isImage(path) ? "图片：" : "文件：") + name) }
        if let b = bytes { meta.append("大小：" + size(b)) }
        meta.append("位置：" + ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
        var blocks: [ComposerPreview.Block] = []
        if screenshot || isImage(path) {
            blocks.append(ComposerPreview.Block(id: 0, label: screenshot ? "截下来的一块屏幕" : "这张图片", image: path))
        }
        return ComposerPreview(title: screenshot ? "截图" : name, meta: meta, blocks: blocks)
    }

    /// 文件大小写成人看的：「812 字节」「34 KB」「1.2 MB」
    static func size(_ bytes: Int) -> String {
        if bytes < 1000 { return "\(bytes) 字节" }
        if bytes < 1_000_000 { return "\(Int((Double(bytes) / 1000).rounded())) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }

    /// 原文开头一段：「…」；没给完的说还有多少字（不用省略号吊着）
    private static func quote(_ text: String?) -> String {
        guard let t = text?.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " "), !t.isEmpty else { return "" }
        let n = 36
        return t.count > n ? "：「\(t.prefix(n))」后面还有 \(t.count - n) 字" : "：「\(t)」"
    }

    private static func head(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)) + "（后面还有 \(s.count - n) 个字符）" : s
    }

    /// 图片 / 文件标签上的字：文件名（太长留头尾）；截的图叫「截图」
    static func title(path: String, screenshot: Bool) -> String {
        if screenshot { return "截图" }
        let name = (path as NSString).lastPathComponent
        guard name.count > 16 else { return name }
        return String(name.prefix(8)) + "…" + String(name.suffix(6))
    }

    static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"].contains((path as NSString).pathExtension.lowercased())
    }

    /// 只贴了东西没打字：替用户说一句（和卡片输入框一样）
    static func defaultQuestion(count: Int) -> String { count > 1 ? "看一下这几个" : "看一下这个" }
}

/// 字条所在的透明画布占哪一块（CG 坐标，y 向下）。画布比字条大得多（给列表、预览留地方），平时伸出屏幕也没关系；
/// 但伸出去的那一截落在另一块屏幕上时不行：一个窗口只画在占得多的那块屏幕上，画布大半伸到隔壁屏幕，字条这一截就不画了
/// （外接屏在上、字条开在它底边附近时就是这样：字条开着却看不见）。所以伸到别的屏幕上的那一截裁掉，贴着字条的那一头不动
enum ComposerCanvasFit {
    /// rect：画布想占的地方（完整高度）；growDown：字条贴着画布的顶边、往下长（否则贴着底边、往上长）；
    /// home：字条所在的屏幕；others：其余的屏幕；least：最少留多高
    static func fit(_ rect: CGRect, growDown: Bool, home: CGRect, others: [CGRect], least: CGFloat) -> CGRect {
        var r = rect
        if growDown, r.maxY > home.maxY {
            let over = CGRect(x: r.minX, y: home.maxY, width: r.width, height: r.maxY - home.maxY)
            if others.contains(where: { $0.intersects(over) }) { r.size.height = max(least, home.maxY - r.minY) }
        } else if !growDown, r.minY < home.minY {
            let over = CGRect(x: r.minX, y: r.minY, width: r.width, height: home.minY - r.minY)
            if others.contains(where: { $0.intersects(over) }) {
                let top = min(r.maxY - least, home.minY)
                r = CGRect(x: r.minX, y: top, width: r.width, height: r.maxY - top)
            }
        }
        return r
    }
}

/// 进了指一处，字条旁边的那两句：怎么做、怎么取消；下次怎么直接开始指
enum ComposerPickHint {
    /// 唤起字条的快捷键在这里怎么说：summon 是「在字条里再来一次就是指一处」的那个动作（「连按两下左 ⌘」「按 ⌃⌥Space」），
    /// cancel 是正在指时用它取消的动作（「再按一下左 ⌘」「再按一次 ⌃⌥Space」）
    struct Keys: Equatable {
        var summon: String
        var cancel: String
    }

    /// 按唤起字条的快捷键算出上面两句（没设快捷键 = nil）。title：这个快捷键在设置里的名字（「连按两下左 ⌘」「⌃⌥Space」）
    static func keys(_ hotkey: ComposerHotkey, title: String) -> Keys? {
        switch hotkey {
        case .off: return nil
        case .doubleTap:
            let key = title.hasPrefix("连按两下") ? String(title.dropFirst(4)) : title
            return Keys(summon: title, cancel: "再按一下" + key)
        case .combo: return Keys(summon: "按 " + title, cancel: "再按一次 " + title)
        }
    }

    static func text(pickKey: String, keys: Keys?) -> String {
        guard let k = keys else { return "点一下要带上的地方 · Esc 取消\n下次按 \(pickKey) 可以直接开始指" }
        return "点一下要带上的地方\nEsc 或者\(k.cancel)：不指了\n下次直接指：\(pickKey)，或在字条里\(k.summon)"
    }
}

// MARK: - 交给 Agent 的话

enum ComposerPrompt {
    /// 不止指了一处：第 2 处起接在【当前场景】后面，格式和它一样
    static func extraScenes(_ scenes: [String]) -> String? {
        guard !scenes.isEmpty else { return nil }
        return scenes.enumerated().map { "【另外指的第 \($0.offset + 2) 处】\n\($0.element)" }.joined(separator: "\n\n")
    }

    /// 贴进来的图片 / 文件：编上号、给路径（图片另外直接附上，顺序和编号一样，排在各处的截图后面）
    static func attachments(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        return "【用户贴进来的附件】（下面是路径；图片已经按编号先后直接附上，排在各处的截图后面，看不到再按路径读）\n"
            + files.enumerated().map { "- 附件 \($0.offset + 1)：\($0.element)" }.joined(separator: "\n")
    }

    /// 写在句子里的引用：用户在字条里打字时，带上的东西是插在句子那个位置的一个小标签；发出时换成这样一段字。
    /// 编号和上面两块对得上（第 1 处就是【当前场景】，第 N 处是【另外指的第 N 处】，附件 N 是附件列表里的第 N 个）；
    /// 冒号后面是标签上的字，给人看的
    /// （对话卡片的输入胶囊用的是 Core.swift 里 CarryTools.mention，写法要和这里一样：这个文件单独编进纯逻辑测试，引不到 Core）
    static func mention(scene index: Int, title: String) -> String {
        index == 0 ? "〔当前场景：\(clean(title))〕" : "〔第 \(index + 1) 处：\(clean(title))〕"
    }

    static func mention(file index: Int, title: String) -> String { "〔附件 \(index + 1)：\(clean(title))〕" }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "〔", with: "[").replacingOccurrences(of: "〕", with: "]").replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - 没发的草稿

enum ComposerDraftRule {
    /// Esc 丢掉的草稿留多久（下次唤起时按 ↑ 拿回来）
    static let keepFor: TimeInterval = 10 * 60
    /// 有内容的字条点了别处之后最多停多久（到点收起，草稿照样留着）
    static let parkFor: TimeInterval = 10 * 60

    static func alive(keptAt: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(keptAt) <= keepFor }

    /// 值不值得留：打了字，或者自己加了东西（只有长按带上的那一处不算）
    static func worthKeeping(text: String, added: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || added > 0
    }
}

// MARK: - 唤起的快捷键

/// 不用手势、直接用键盘唤起字条：默认连按两下左 ⌘（手最顺的那个键）。
/// 单独连按修饰键不占「修饰键 + 字母」那张表，不会和别的应用的组合键撞；也可以录一个组合键。
enum ComposerHotkey: Equatable {
    case off
    /// 连按两下某个修饰键（keyCode：55 左 ⌘、54 右 ⌘、61 右 ⌥、60 右 ⇧、62 右 ⌃ …）
    case doubleTap(UInt16)
    /// 组合键（flags：CGEventFlags 原始值）
    case combo(keyCode: UInt16, flags: UInt64)

    static let leftCommand: UInt16 = 55
    static let rightCommand: UInt16 = 54
    static let rightOption: UInt16 = 61
    static let rightShift: UInt16 = 60
    static let rightControl: UInt16 = 62

    /// 设置里存的字：off / lcmd / rcmd / ropt / rshift / rctrl / custom（custom 的键另存）
    static let presets: [(id: String, keyCode: UInt16, title: String)] = [
        ("lcmd", leftCommand, "连按两下左 ⌘"),
        ("rcmd", rightCommand, "连按两下右 ⌘"),
        ("ropt", rightOption, "连按两下右 ⌥"),
        ("rshift", rightShift, "连按两下右 ⇧"),
        ("rctrl", rightControl, "连按两下右 ⌃"),
    ]

    /// custom：录的是单独一个修饰键（flags 为 0、keyCode 是修饰键）→ 连按两下它；否则是组合键
    static func resolve(_ id: String, custom: (keyCode: UInt16, flags: UInt64)?, isModifier: (UInt16) -> Bool) -> ComposerHotkey {
        if let p = presets.first(where: { $0.id == id }) { return .doubleTap(p.keyCode) }
        guard id == "custom", let c = custom else { return .off }
        if c.flags == 0, isModifier(c.keyCode) { return .doubleTap(c.keyCode) }
        // 不带修饰键的单个普通键会吞掉平时的输入：不收
        return c.flags == 0 ? .off : .combo(keyCode: c.keyCode, flags: c.flags)
    }
}

/// 认「连按两下某个修饰键」：两下都是很快地按下又松开，中间不夹别的键、别的修饰键、鼠标点击。
/// 按着它敲字母（⌘C）、按住不放、两下隔得太久都不算。
struct ModifierDoubleTap {
    /// 一下从按下到松开最多多久
    static let maxHold: TimeInterval = 0.3
    /// 第一下松开到第二下按下最多隔多久
    static let maxGap: TimeInterval = 0.35

    let keyCode: UInt16
    private var downAt: TimeInterval?
    private var tappedAt: TimeInterval?

    init(keyCode: UInt16) { self.keyCode = keyCode }

    enum Tap: Equatable {
        case none
        /// 干干净净地按了一下（松开时）：可能是连按两下的第一下
        case single
        /// 连按两下成立（第二下松开时）
        case double
    }

    /// 修饰键按下 / 松开。others：这时还有别的修饰键按着。返回 true = 连按两下成立（在第二下松开时）
    mutating func modifier(_ code: UInt16, down: Bool, others: Bool, at t: TimeInterval) -> Bool {
        tap(code, down: down, others: others, at: t) == .double
    }

    /// 同上，另外报告「干干净净地按了一下」（正在指一处时，再按一下这个键 = 不指了）
    mutating func tap(_ code: UInt16, down: Bool, others: Bool, at t: TimeInterval) -> Tap {
        guard code == keyCode, !others else { reset(); return .none }
        if down {
            if let last = tappedAt, t - last > Self.maxGap { tappedAt = nil }
            downAt = t
            return .none
        }
        guard let d = downAt, t - d <= Self.maxHold else { reset(); return .none }
        downAt = nil
        if tappedAt != nil { reset(); return .double }
        tappedAt = t
        return .single
    }

    /// 中间按了别的键 / 点了鼠标：从头来
    mutating func interrupted() { reset() }

    private mutating func reset() {
        downAt = nil
        tappedAt = nil
    }
}
