// AppContext.swift — AI 手势时一起交给模型的场景：有哪些内容、怎么写成给模型看的文字，和取文字时的整理（纯计算）
// 从屏幕上读这些内容的在 AppContextReader.swift；测试见 Tests/VoiceTypingTests
import Foundation
import CoreGraphics

/// 手指按住的图片（或没有文字的一块画面）的截图
struct PointedImage {
    /// JPEG 文件路径（Agent 的临时目录）
    let path: String
    /// 屏幕上的区域（CG 坐标）
    let frame: CGRect
    /// true：界面标明是图片；false：只是这块地方没有文字
    let isImage: Bool
    /// 按下处（CG 坐标）
    let finger: CGPoint
}

/// AI 手势时一起交给模型的场景：长按处的应用、窗口、网页、选中的文字、手指按住的内容、终端画面
struct AppContext {
    var app: String
    var bundleID: String?
    var windowTitle: String?
    var windowID: CGWindowID?
    var pageTitle: String?
    var url: String?
    var selection: String?
    /// 手指是不是按在选区上：true 时用户指的就是整段选中的文字（这时不取手指下的内容）；nil = 判断不了
    var fingerOnSelection: Bool?
    /// 手指按住的内容（按在输入框上、按在选区上时不取：输入框内容另外给，选区就是要的内容）
    var pointed: String?
    /// 用户指的内容（手指在选区上时是选区，否则是手指按住的内容）前面、后面紧挨着的文字：帮 Agent 理解上下文，被截断的一头带「……」
    var before: String?
    var after: String?
    /// 手指按住处的链接网址（里面的链接 + 外层整张卡片的链接；Electron 应用的文档卡片等）
    var links: [String] = []
    /// 手指按住的是图片 / 没有文字的画面：截下来的图（这时 pointed 是它周围的文字）
    var image: PointedImage?
    /// 终端画面上的文字（最后几十行）
    var terminal: String?

    /// 给快速判断（改写 / 提问）的简短场景
    var brief: String {
        var s = "在「\(app)」里" + (windowTitle.map { "，窗口「\($0)」" } ?? "")
        if let t = selection { s += "\n选中的文字：\(t.prefix(600))" }
        return s
    }

    /// 给 Agent 的完整场景
    var full: String {
        var lines = ["应用：\(app)" + (bundleID.map { "（\($0)）" } ?? "")]
        let win = [windowTitle.map { "「\($0)」" }, windowID.map { "窗口号 \($0)" }].compactMap { $0 }
        if !win.isEmpty { lines.append("窗口：" + win.joined(separator: "，")) }
        if let u = url { lines.append("网页：" + (pageTitle.map { "「\($0)」 " } ?? "") + u) }
        if let t = selection {
            let note = fingerOnSelection.map { $0 ? "（手指按在选区上）" : "（手指没按在选区上）" } ?? ""
            lines.append("\n【选中的文字\(note)】\n\(t)")
        }
        if let im = image {
            let f = im.frame
            lines.append(im.isImage ? "\n【手指按住的是一张图片】" : "\n【手指按住的地方没有文字（可能是图片、图表或画面）】")
            var shot = "截图：\(im.path)（屏幕区域 \(Int(f.minX)),\(Int(f.minY)) 大小 \(Int(f.width))×\(Int(f.height))）"
            if !im.isImage, f.width > 0, f.height > 0 {
                shot += "，手指在截图里从左数约 \(Int((im.finger.x - f.minX) / f.width * 100))%、从上数约 \(Int((im.finger.y - f.minY) / f.height * 100))% 处"
            }
            lines.append(shot)
            if let t = pointed { lines.append("\n【图片周围的文字（不是图片里的内容）】\n\(t)") }
        } else if let t = pointed {
            lines.append("\n【手指按住的内容】\n\(t)")
        }
        let anchor = fingerOnSelection == true ? "选区" : "手指按住处"
        if let t = before { lines.append("\n【\(anchor)前面的内容（上下文）】\n\(t)") }
        if let t = after { lines.append("\n【\(anchor)后面的内容（上下文）】\n\(t)") }
        if !links.isEmpty { lines.append("链接：" + links.joined(separator: "\n链接：")) }
        if let t = terminal { lines.append("\n【终端画面上的内容】\n\(t)") }
        return lines.joined(separator: "\n")
    }

    /// 日志用：只记有哪些、多长，不记内容
    var summary: String {
        var parts = [app]
        if let w = windowTitle { parts.append("窗口「\(w.prefix(30))」") }
        if url != nil { parts.append("网页") }
        if let t = selection { parts.append("选中 \(t.count) 字" + (fingerOnSelection.map { $0 ? "（手指在选区上）" : "（手指不在选区上）" } ?? "")) }
        if let im = image { parts.append(im.isImage ? "手指下是图片（已截图）" : "手指下没有文字（已截图）") }
        if let t = pointed { parts.append("手指下 \(t.count) 字") }
        if before != nil || after != nil { parts.append("前后文 \(before?.count ?? 0)+\(after?.count ?? 0) 字") }
        if !links.isEmpty { parts.append("链接 \(links.count) 个") }
        if let t = terminal { parts.append("终端 \(t.split(separator: "\n").count) 行") }
        return parts.joined(separator: " · ")
    }
}

enum AppContextRules {
    /// 手指下的文字和选中的文字是不是同一处：一段包含另一段，或手指下文字的中间一截在选区里（忽略空白）
    static func overlaps(_ pointed: String, _ selection: String) -> Bool {
        let p = String(pointed.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        let s = String(selection.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard !p.isEmpty, s.count >= 2 else { return false }
        if s.contains(p) || p.contains(s) { return true }
        guard p.count > 24 else { return false }
        let mid = p.index(p.startIndex, offsetBy: (p.count - 24) / 2)
        return s.contains(p[mid..<p.index(mid, offsetBy: 24)])
    }

    /// 把一段文字按 offset（UTF-16）所在的段落拆成：前面、这一段、后面。段落太长时只取 offset 前后各 400 字当「这一段」
    static func splitParagraph(_ s: String, at offset: Int) -> (before: String, paragraph: String, after: String) {
        let ns = s as NSString
        let o = min(max(0, offset), ns.length)
        var para = ns.paragraphRange(for: NSRange(location: min(o, max(0, ns.length - 1)), length: 0))
        if para.length > 800 {
            let lo = max(para.location, o - 400), hi = min(NSMaxRange(para), o + 400)
            para = NSRange(location: lo, length: hi - lo)
        }
        return (ns.substring(to: para.location), ns.substring(with: para), ns.substring(from: NSMaxRange(para)))
    }

    /// 最后 60 行、最多 4000 字（去掉末尾空行）
    static func lastLines(_ s: String) -> String? {
        var lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let l = lines.last, l.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        let out = String(lines.suffix(60).joined(separator: "\n").suffix(4000))
        return out.isEmpty ? nil : out
    }

    /// 去掉首尾空白，空串当作没有
    static func text(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
