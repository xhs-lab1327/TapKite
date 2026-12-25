// 从定稿的墨锋图稿打包应用图标，并生成 DMG 窗口背景。
//   mkdir -p build && swiftc -O scripts/make-icon.swift -o build/make-icon && build/make-icon
//   build/make-icon --preview build/brand    另存母版、尺寸对照和安装背景
import AppKit
import ImageIO

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let art = root.appendingPathComponent("Artwork")
let resources = root.appendingPathComponent("Resources")
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
                                           CGFloat(hex & 255) / 255, a])!
}

func render(w: Int, h: Int, scale: CGFloat = 1, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, image, nil)
    precondition(CGImageDestinationFinalize(dst), "写入失败 \(url.path)")
}

// MARK: - ICNS
// 每个像素尺寸只存一份。16、32、64 的笔画和触点间距由小尺寸稿单独调整。
func iconFile(_ size: Int) -> URL { art.appendingPathComponent("AppIcon/icon-\(size).png") }

func icon(_ size: Int) -> CGImage {
    let file = iconFile(size)
    guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil), image.width == size, image.height == size
    else { fatalError("请检查图稿尺寸 \(file.path)") }
    return image
}

func chunk(_ type: String, _ payload: Data) -> Data {
    var bytes = Data(type.utf8)
    var size = UInt32(payload.count + 8).bigEndian
    withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
    bytes.append(payload)
    return bytes
}

// ic04 和 ic05 以预乘透明度的 ARGB 分平面存储。直接从 PNG 打包，避免小图标边缘二次预乘。
// 每个平面按 128 个原值一组编码，前缀 127 表示后续有 128 个字节。
func smallIcon(_ size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: srgb,
                        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
    ctx.draw(icon(size), in: CGRect(x: 0, y: 0, width: size, height: size))
    let pixel = ctx.data!.assumingMemoryBound(to: UInt8.self)
    var result = Data("ARGB".utf8)
    for channel in 0..<4 {
        for n in 0..<(size * size) {
            if n % 128 == 0 { result.append(127) }
            result.append(pixel[4 * n + channel])
        }
    }
    return result
}

func appIcon() -> Data {
    var payload = chunk("ic04", smallIcon(16)) + chunk("ic05", smallIcon(32))
    // 普通屏幕的 128 至 512 pt，以及 Retina 的 16 至 512 pt 直接使用 sRGB PNG。
    for (type, px) in [("ic07",128), ("ic08",256), ("ic09",512), ("ic11",32),
                       ("ic12",64), ("ic13",256), ("ic14",512), ("ic10",1024)] {
        _ = icon(px)
        payload.append(chunk(type, try! Data(contentsOf: iconFile(px))))
    }
    return chunk("icns", payload)
}

// MARK: - 安装窗口
// 左上角为原点，坐标与 build.sh 和 dmg-layout.swift 一致。图标名称处保持中亮度，兼顾黑字与白字。
let dmgAppX: CGFloat = 170, dmgAppsX: CGFloat = 470, dmgIconY: CGFloat = 190

func drawDMGBackground(scale: Int) -> CGImage {
    let width = 640, height = 400
    let wordmark = NSImage(contentsOf: art.appendingPathComponent("lockup-on-dark.svg"))!
    return render(w: width * scale, h: height * scale, scale: CGFloat(scale)) { ctx in
        let colors = [rgb(0x142A26), rgb(0x3E5751), rgb(0x687974), rgb(0x485F59)]
        let field = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: [0, 0.36, 0.68, 1])!
        ctx.drawLinearGradient(field, start: CGPoint(x: 0, y: height), end: .zero, options: [])

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let w: CGFloat = 214
        let h = w * wordmark.size.height / wordmark.size.width
        wordmark.draw(in: CGRect(x: 320 - w / 2, y: 341 - h / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()

        let y = CGFloat(height) - dmgIconY
        let x0 = dmgAppX + 93, x1 = dmgAppsX - 93
        ctx.setFillColor(rgb(0xFF7E27))
        ctx.fillEllipse(in: CGRect(x: x0 - 5, y: y - 5, width: 10, height: 10))
        ctx.setStrokeColor(rgb(0xFCFAF4, 0.96))
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: x0 + 16, y: y))
        ctx.addLine(to: CGPoint(x: x1 - 1, y: y))
        ctx.move(to: CGPoint(x: x1 - 13, y: y + 13))
        ctx.addLine(to: CGPoint(x: x1, y: y))
        ctx.addLine(to: CGPoint(x: x1 - 13, y: y - 13))
        ctx.strokePath()
    }
}

func previewStrip() -> CGImage {
    let sizes = [16, 32, 64, 128, 256]
    let pad = 24, width = sizes.reduce(0, +) + (sizes.count + 1) * pad
    return render(w: width, h: 960) { ctx in
        var top = 960
        for color in [rgb(0xF2F2F5), rgb(0x1E1E22)] {
            for (height, zoom) in [(304, 1), (176, 4)] {
                top -= height
                ctx.setFillColor(color)
                ctx.fill(CGRect(x: 0, y: top, width: width, height: height))
                var x = pad
                for px in sizes where zoom == 1 || px <= 32 {
                    let d = px * zoom
                    ctx.interpolationQuality = .none
                    ctx.draw(icon(px), in: CGRect(x: x, y: top + (height - d) / 2, width: d, height: d))
                    x += d + pad
                }
            }
        }
    }
}

func generate() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("tapkite-icon-\(UUID().uuidString)")
    try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    let bg1 = tmp.appendingPathComponent("dmg-background.png")
    let bg2 = tmp.appendingPathComponent("dmg-background@2x.png")
    let tiff = tmp.appendingPathComponent("dmg-background.tiff")
    writePNG(drawDMGBackground(scale: 1), to: bg1)
    writePNG(drawDMGBackground(scale: 2), to: bg2)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
    process.arguments = ["-cathidpicheck", bg1.path, bg2.path, "-out", tiff.path]
    try process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "tiffutil 失败")
    let data = appIcon()
    precondition(NSImage(data: data)?.representations.count == 10, "ICNS 尺寸不全")
    try data.write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
    try Data(contentsOf: tiff).write(to: resources.appendingPathComponent(tiff.lastPathComponent), options: .atomic)
    if let i = CommandLine.arguments.firstIndex(of: "--preview") {
        precondition(i+1 < CommandLine.arguments.count, "需要指定输出路径")
        let dir = URL(fileURLWithPath: CommandLine.arguments[i+1])
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in [iconFile(1024), bg1, bg2] {
            try Data(contentsOf: file).write(to: dir.appendingPathComponent(file.lastPathComponent), options: .atomic)
        }
        writePNG(previewStrip(), to: dir.appendingPathComponent("icon-sizes.png"))
    }
    print("✓ Resources/AppIcon.icns、Resources/dmg-background.tiff")
}

try generate()
