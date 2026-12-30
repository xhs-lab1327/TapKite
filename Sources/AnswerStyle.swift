// AnswerStyle.swift — 卡片的尺寸和随深浅色变的颜色（简单回答卡片、按钮、Markdown、对话卡片的零件都用）
import Cocoa

enum AnswerMetrics {
    static let minWidth: CGFloat = 320
    static let proseWidth: CGFloat = 420       // 普通文字回答的宽度
    static let wideWidth: CGFloat = 520        // 含代码块 / 表格时最多放宽到
    static let headerHeight: CGFloat = 40
    static let cornerRadius: CGFloat = 18
    static let textInset = NSSize(width: 16, height: 12)
    static let loadingBodyHeight: CGFloat = 52
    static let gapToPoint: CGFloat = 24
    static let screenMargin: CGFloat = 8
    static let maxHeightRatio: CGFloat = 0.6
    static let buttonSize: CGFloat = 26
}

extension NSView {
    /// 在本视图的外观下解析动态颜色（CALayer 只认 CGColor）
    func answerCG(_ color: NSColor) -> CGColor {
        var out = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }
}

func answerDynamic(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
}
