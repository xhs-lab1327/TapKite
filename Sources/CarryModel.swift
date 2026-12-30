// 带给对话的东西：场景里有什么、标签上写什么字、预览给多少原文。字条和对话卡片共用
import Foundation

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
