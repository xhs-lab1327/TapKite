// HUDStyle.swift — 胶囊的尺寸、颜色、字体、宽度算法和动画
import Cocoa
import SwiftUI

enum HUDMetrics {
    /// 胶囊：44pt 高的单行黑胶囊，左边点阵、右边一行字
    static let height: CGFloat = 44
    static let minWidth: CGFloat = 200
    static let maxWidth: CGFloat = 520
    static let widthStep: CGFloat = 24
    static let leadingPad: CGFloat = 15
    static let matrixSpacing: CGFloat = 11
    static let trailingPad: CGFloat = 20
    /// 右端的小圆钮（点胶囊改用打字）：和右端的圆头同心
    static let accessorySize: CGFloat = 24
    static let accessoryTrailingPad: CGFloat = 10
    /// 那行字在胶囊里的起点
    static var textX: CGFloat { leadingPad + HUDVoiceprint.size.width + matrixSpacing }
    static var chrome: CGFloat { chrome(accessory: false) }
    static func chrome(accessory: Bool) -> CGFloat {
        textX + (accessory ? matrixSpacing + accessorySize + accessoryTrailingPad : trailingPad)
    }

    static let canvasWidth: CGFloat = 600
    static let canvasHeight: CGFloat = 250
    static let canvasInset: CGFloat = 40       // 投影、AI 柔光、弹入缩放的留白
    static let desktopOffset: CGFloat = 70
    static let windowOffset: CGFloat = 70

    static let fontSize: CGFloat = 15
    static let iconSize: CGFloat = 14
    static let iconSpacing: CGFloat = 6
    static let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    /// 还没说话时的「应用名 · 提示」：细一档、半透明
    static let promptFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)

    static let fill = Color(white: 0.05)
    static let textColor = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let promptColor = Color(red: 0.92, green: 0.92, blue: 0.96).opacity(0.6)

    static func width(of s: String, font: NSFont) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        return (s as NSString).size(withAttributes: [.font: font]).width
    }

    /// 胶囊宽度（24pt 步进，夹在 200~520 与画布之间）与文本列宽度；allowShrink 为 false 时只增不减
    static func widths(for model: HUDCardModel, allowShrink: Bool) -> (card: CGFloat, text: CGFloat) {
        let chrome = chrome(accessory: model.accessory != nil)
        let maxCard = max(minWidth, min(maxWidth, model.canvasSize.width - 2 * canvasInset))
        let natural = width(of: model.line, font: model.isPrompt ? promptFont : font)
            + (model.showsIcon ? iconSize + iconSpacing : 0)
        var card = ceil((ceil(natural) + 6 + chrome) / widthStep) * widthStep
        card = min(max(card, minWidth), maxCard)
        if !allowShrink { card = max(card, model.cardWidth) }
        return (card, card - chrome)
    }
}

enum HUDAnim {
    static let appear = Animation.spring(response: 0.42, dampingFraction: 0.76)
    static let disappear = Animation.easeOut(duration: 0.22)
    static let resize = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let text = Animation.easeOut(duration: 0.18)
    static let state = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let result = Animation.spring(response: 0.38, dampingFraction: 0.7)
    static var none: Transaction {
        var t = Transaction()
        t.disablesAnimations = true
        return t
    }
}
