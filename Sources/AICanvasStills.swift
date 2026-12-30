// AICanvasStills.swift — 画布的截图：合成在画布底色上、按内容和宽度缓存（停着时、飞进「用过的」时画它）
import Cocoa

@MainActor
enum AICanvasStills {
    private final class StillBox { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let stillCache: NSCache<NSString, StillBox> = { let c = NSCache<NSString, StillBox>(); c.countLimit = 24; return c }()
    private static func stillKey(_ s: AICanvasSpec, _ w: CGFloat) -> NSString { "\(Int(w))#\(s.checkKey.hashValue)" as NSString }
    static func cached(_ s: AICanvasSpec, _ w: CGFloat) -> CGImage? { stillCache.object(forKey: stillKey(s, w))?.image }
    static func cache(_ i: CGImage, _ s: AICanvasSpec, _ w: CGFloat) { stillCache.setObject(StillBox(i), forKey: stillKey(s, w)) }

    /// 截图合成在画布底色上（网页背景是透明的）
    static func composite(_ image: NSImage) -> CGImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 0, cg.height > 0,
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(AICanvasSandbox.background.cgColor)
        ctx.fill(r)
        ctx.draw(cg, in: r)
        return ctx.makeImage()
    }
}
