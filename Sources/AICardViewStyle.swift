// AICardViewStyle.swift — 卡片的颜色、字体、文字和应用图标（颜色都从设计系统的 DSCard 取）
import Cocoa

// MARK: - 颜色、字体、文字

enum AIC {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor { DSCard.rgb(hex, a) }
    // 颜色都从设计系统的 DSCard 取（稿里的 t1 / t2 / t3；t2、t3 比稿里略亮：浅色背景上灰字也要看得清）
    static let t1 = DSCard.t1
    static let t2 = DSCard.t2
    static let t3 = DSCard.t3
    static let head = DSCard.head          // 标题那行的字
    static let hair = DSCard.hair
    static let green = DSCard.ok
    static let amber = DSCard.accent
    static let amberText = DSCard.accentText
    static let red = DSCard.danger
    static let redBar = DSCard.dangerBar
    static let blue = DSCard.info
    static let blueText = DSCard.infoText
    static let ink = DSCard.ink
    static let calRed = rgb(0xf2473d)
    static let rainbow: [NSColor] = [0xA85CF5, 0x3D87FF, 0x3FB0FF, 0x8A6CFF, 0xF57BD8, 0xFF5468, 0xFFA24D, 0xF57BD8].map { rgb($0) }

    /// 卡片里的按钮：32 高、16 圆角（稿里 .ic .btn）
    static let buttonHeight: CGFloat = 32

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSCard.font(size, weight) }
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSCard.digits(size, weight) }

    /// wrap = 换行（否则单行、尾部省略）；lineHeight = 多行的行高倍数（稿里的 line-height，换成行间距）
    static func text(_ s: String, _ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil,
                     kern: CGFloat = 0, strike: NSColor? = nil) -> NSAttributedString {
        // 单行的字里带换行会画成好几行、撑出框：压成一行
        let one = wrap || !s.contains(where: \.isNewline) ? s
            : s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return NSAttributedString(string: one, attributes: attrs(font, color, wrap: wrap, lineHeight: lineHeight, kern: kern, strike: strike))
    }

    static func attrs(_ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil,
                      kern: CGFloat = 0, strike: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        if wrap, let lh = lineHeight {
            p.lineSpacing = max(0, font.pointSize * lh - (font.ascender - font.descender + font.leading))
        }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if kern != 0 { a[.kern] = kern }
        if let strike {
            a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            a[.strikethroughColor] = strike
        }
        return a
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    /// 对齐到半点（2x 屏上就是整像素），字不发虚
    static func px(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
}

/// bundle id → 应用图标（缓存）；不是装着的应用返回 nil，交给 SF Symbol
enum AICIcons {
    static var apps: [String: NSImage] = [:]
    static var missing: Set<String> = []

    static func app(_ id: String) -> NSImage? {
        if let i = apps[id] { return i }
        guard id.contains("."), !missing.contains(id),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { missing.insert(id); return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        apps[id] = img
        return img
    }
}
