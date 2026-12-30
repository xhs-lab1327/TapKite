// ComposerStyle.swift — 字条的字体、颜色、动画、应用图标（尺寸在 ComposerLayout.swift）
import Cocoa
import SwiftUI

extension ComposerMetrics {
    static let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    static let fill = Color(white: 0.05)
    static let textColor = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let textNSColor = NSColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1)
    static let dimColor = Color(red: 0.92, green: 0.92, blue: 0.96).opacity(0.6)

    static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        return p
    }()
    static var textAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: textNSColor, .paragraphStyle: paragraph]
    }
}

enum ComposerAnim {
    static let appear = Animation.spring(response: 0.4, dampingFraction: 0.78)
    static let leave = Animation.easeOut(duration: 0.2)
    static let resize = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let state = Animation.spring(response: 0.34, dampingFraction: 0.84)
}

enum ComposerIcons {
    private static var cache: [String: NSImage] = [:]
    /// 应用图标（bundle id）先栅格化成小位图：渲染稳定
    static func app(_ bundleID: String) -> NSImage? {
        if let i = cache[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let side: CGFloat = 16, px = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        cache[bundleID] = out
        return out
    }
}

/// 和彩虹光环同一套颜色（Glow.swift），略提亮
enum ComposerLight {
    /// 绕一圈的彩虹（angle：起点从正上方顺时针转过的角度）
    static func gradient(_ angle: Double) -> AngularGradient {
        let colors = (GlowAnimator.palette + [GlowAnimator.palette[0]]).map {
            Color(red: Double($0.x) * 0.9 + 0.1, green: Double($0.y) * 0.9 + 0.1, blue: Double($0.z) * 0.9 + 0.1)
        }
        return AngularGradient(gradient: Gradient(colors: colors), center: .center, angle: .degrees(angle - 90))
    }
}

/// 一圈细彩边：打字时不动；在听时慢慢转；停着时换成一圈灰线
struct ComposerRim<S: InsettableShape>: View {
    let shape: S
    let quiet: Bool
    let turning: Bool

    var body: some View {
        ZStack {
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            if !quiet {
                if turning {
                    TimelineView(.animation) { t in
                        shape.strokeBorder(ComposerLight.gradient(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90), lineWidth: 1.5)
                    }
                } else {
                    shape.strokeBorder(ComposerLight.gradient(30), lineWidth: 1.2).opacity(0.7)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
