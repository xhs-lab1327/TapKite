// AICanvasLook.swift — 画布自检：量到的东西和截图上有没有问题（纯判断，不碰网页）
import CoreGraphics
import Foundation

enum AICanvasLook {
    /// 页面里量到的（measureScript 的结果；没量到的按画布大小算）
    struct Page {
        /// 画布大小、内容实际的大小
        var W: CGFloat, H: CGFloat, sh: CGFloat, sw: CGFloat
        var texts: [CanvasText]
        var chars: Int

        init(_ m: [String: Any], size: CGSize) {
            W = (m["W"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? size.width
            H = (m["H"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? size.height
            sh = (m["sh"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? H
            sw = (m["sw"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? W
            texts = (m["texts"] as? [[String: Any]] ?? []).compactMap(CanvasText.init)
            chars = (m["chars"] as? NSNumber)?.intValue ?? 0
        }
    }

    /// 跑的时候：报错、被拦的请求、tapkite.act。called：跑的时候调过的和源码里写死的
    static func runProblems(errors: [(String, Int)], blocked: [String], called: [String], declared: Set<String>) -> [AICanvasProblem] {
        var out: [AICanvasProblem] = []
        for (msg, line) in errors.prefix(3) { out.append(AICanvasProblem(kind: .scriptError, detail: "脚本报错：\(msg)" + (line > 0 ? "（第 \(line) 行）" : ""))) }
        for u in blocked.prefix(3) { out.append(AICanvasProblem(kind: .blocked, detail: "请求被拦：\(u)")) }
        var undeclared: [String] = []
        for id in called where !declared.contains(id) && !undeclared.contains(id) { undeclared.append(id) }
        for id in undeclared.prefix(3) { out.append(AICanvasProblem(kind: .undeclaredAct, detail: "调了没声明的 tapkite.act('\(id)')")) }
        return out
    }

    /// 超高 / 超宽
    static func sizeProblems(_ page: Page) -> [AICanvasProblem] {
        var out: [AICanvasProblem] = []
        // 超出 8pt 以内不算：100% 高的行内 svg 下面有 4pt 基线空隙，看不见；真被裁掉的字下面「超出边缘」会查
        if page.sh > page.H + 8 { out.append(AICanvasProblem(kind: .overflow, detail: "超高：内容高 \(Int(page.sh.rounded()))pt，画布只有 \(Int(page.H))pt")) }
        if page.sw > page.W + 2 { out.append(AICanvasProblem(kind: .overflow, detail: "超宽：内容宽 \(Int(page.sw.rounded()))pt，画布只有 \(Int(page.W))pt")) }
        return out
    }

    /// 看截图：空白、看不清、压在一起、超出边缘。oversize：超高 / 超宽已经报过了
    static func lookProblems(_ page: Page, _ px: AICanvasPixels, scale: CGFloat, oversize: Bool) -> [AICanvasProblem] {
        var out: [AICanvasProblem] = []
        // 空白：几乎一片纯色
        let diff = px.nonDominantFraction()
        if diff < 0.0004 || (diff < 0.002 && page.chars == 0) { out.append(AICanvasProblem(kind: .blank, detail: "画出来是空白")) }
        // 文字看不清：字的颜色 vs 字周围一圈的颜色
        var low: [(String, Double)] = []
        for t in page.texts {
            guard let fg = t.color, let r = t.rects.first, let bg = px.ringMedian(r, scale: scale) else { continue }
            let a = fg.a * t.opacity
            let shown = (fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a))
            let ratio = contrast(shown, (bg.r, bg.g, bg.b))
            if ratio < (t.fontSize >= 18 ? 2.0 : 2.5) { low.append((t.text, ratio)) }
        }
        for (s, r) in low.sorted(by: { $0.1 < $1.1 }).prefix(3) { out.append(AICanvasProblem(kind: .lowContrast, detail: "「\(s)」看不清（对比度 \(String(format: "%.1f", r)):1）")) }
        // 文字压在一起
        var overlaps = 0
        outer: for i in page.texts.indices {
            for j in page.texts.indices where j > i {
                for a in page.texts[i].rects { for b in page.texts[j].rects {
                    let x = a.intersection(b)
                    guard !x.isNull, x.width >= 3, x.height >= 3 else { continue }
                    if x.width * x.height >= 0.3 * min(a.width * a.height, b.width * b.height) {
                        out.append(AICanvasProblem(kind: .textOverlap, detail: "「\(page.texts[i].text)」和「\(page.texts[j].text)」压在一起"))
                        overlaps += 1
                        if overlaps >= 3 { break outer }
                        continue outer
                    }
                } }
            }
        }
        // 文字超出边缘（超高 / 超宽已经报了就不重复）
        if !oversize {
            let view = CGRect(x: 0, y: 0, width: page.W, height: page.H)
            var clipped = 0
            for t in page.texts where clipped < 3 {
                if t.rects.contains(where: { $0.intersects(view) && ($0.minX < -2 || $0.maxX > page.W + 2 || $0.minY < -2 || $0.maxY > page.H + 2) }) {
                    out.append(AICanvasProblem(kind: .textClipped, detail: "「\(t.text)」超出了画布边缘"))
                    clipped += 1
                }
            }
        }
        return out
    }

    /// WCAG 对比度
    static func contrast(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func lum(_ c: (Double, Double, Double)) -> Double { 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2) }
        let la = lum(a), lb = lum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

/// 自检量到的一段字
struct CanvasText {
    var text: String
    var rects: [CGRect]
    var color: (r: Double, g: Double, b: Double, a: Double)?
    var opacity: Double
    var fontSize: Double

    init?(_ d: [String: Any]) {
        guard let s = d["s"] as? String, let rs = d["r"] as? [[NSNumber]] else { return nil }
        text = s
        rects = rs.compactMap { r in r.count == 4 ? CGRect(x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue, height: r[3].doubleValue) : nil }
        opacity = (d["o"] as? NSNumber)?.doubleValue ?? 1
        fontSize = (d["fs"] as? NSNumber)?.doubleValue ?? 12
        color = (d["c"] as? String).flatMap(Self.parse)
        if rects.isEmpty { return nil }
    }

    /// rgb(1, 2, 3) / rgba(1, 2, 3, 0.4) / rgb(1 2 3 / 0.4) / color(srgb 1 1 1 / 0.4)；渐变（url(#…)）、none 认不了
    static func parse(_ s: String) -> (Double, Double, Double, Double)? {
        let t = s.lowercased()
        let nums = t.split(whereSeparator: { !($0.isNumber || $0 == "." || $0 == "-") }).compactMap { Double($0) }
        if t.hasPrefix("rgb"), nums.count >= 3 { return (nums[0] / 255, nums[1] / 255, nums[2] / 255, nums.count > 3 ? nums[3] : 1) }
        if t.hasPrefix("color(srgb"), nums.count >= 3 { return (nums[0], nums[1], nums[2], nums.count > 3 ? nums[3] : 1) }
        return nil
    }
}

/// 截图合成在画布底色上之后的像素（RGBA8，第 0 行是顶上）
struct AICanvasPixels {
    let width: Int, height: Int
    let data: [UInt8]
    let image: CGImage?

    init?(_ cg: CGImage, background: CGColor) {
        width = cg.width
        height = cg.height
        guard width > 0, height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(background)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let p = ctx.data else { return nil }
        data = Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        image = ctx.makeImage()
    }

    /// 和最多的那种颜色差得明显的像素占多少
    func nonDominantFraction() -> Double {
        var bins = [Int](repeating: 0, count: 4096)
        var sums = [(Int, Int, Int)](repeating: (0, 0, 0), count: 4096)
        var i = 0
        while i < data.count {
            let k = Int(data[i] >> 4) << 8 | Int(data[i + 1] >> 4) << 4 | Int(data[i + 2] >> 4)
            bins[k] += 1
            sums[k].0 += Int(data[i]); sums[k].1 += Int(data[i + 1]); sums[k].2 += Int(data[i + 2])
            i += 4
        }
        guard let mode = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[mode] > 0 else { return 1 }
        let n = bins[mode]
        let (r, g, b) = (sums[mode].0 / n, sums[mode].1 / n, sums[mode].2 / n)
        var diff = 0
        i = 0
        while i < data.count {
            if abs(Int(data[i]) - r) > 14 || abs(Int(data[i + 1]) - g) > 14 || abs(Int(data[i + 2]) - b) > 14 { diff += 1 }
            i += 4
        }
        return Double(diff) / Double(width * height)
    }

    /// 字框外面一圈（往外 1…4pt）的中位色（0…1）
    func ringMedian(_ r: CGRect, scale: CGFloat) -> (r: Double, g: Double, b: Double)? {
        let outer = r.insetBy(dx: -4, dy: -4), inner = r.insetBy(dx: -1, dy: -1)
        let x0 = max(0, Int((outer.minX * scale).rounded(.down))), x1 = min(width - 1, Int((outer.maxX * scale).rounded(.up)))
        let y0 = max(0, Int((outer.minY * scale).rounded(.down))), y1 = min(height - 1, Int((outer.maxY * scale).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        var hr = [Int](repeating: 0, count: 256), hg = hr, hb = hr
        var n = 0
        let ix0 = inner.minX * scale, ix1 = inner.maxX * scale, iy0 = inner.minY * scale, iy1 = inner.maxY * scale
        let step = max(1, Int(scale / 2))
        for y in stride(from: y0, through: y1, by: step) {
            for x in stride(from: x0, through: x1, by: step) {
                let fx = CGFloat(x) + 0.5, fy = CGFloat(y) + 0.5
                if fx > ix0 && fx < ix1 && fy > iy0 && fy < iy1 { continue }
                let i = (y * width + x) * 4
                hr[Int(data[i])] += 1; hg[Int(data[i + 1])] += 1; hb[Int(data[i + 2])] += 1
                n += 1
            }
        }
        guard n >= 8 else { return nil }
        func median(_ h: [Int]) -> Double {
            var acc = 0
            for (v, c) in h.enumerated() { acc += c; if acc * 2 >= n { return Double(v) / 255 } }
            return 1
        }
        return (median(hr), median(hg), median(hb))
    }
}
