// HUDSnapshots.swift — 调试：离屏渲染光环和胶囊，存成 PNG（不开窗口）
import Cocoa
import SwiftUI
import QuartzCore

// MARK: - 调试：光环截图

extension HUDController {
    /// 离屏渲染光环（窗口 / 整屏 × 深色 / 浅色背景）的几帧，存成 PNG（不启动触控层、不开窗口）
    static func glowSnapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let renderer = GlowRenderer.shared else { print("Metal 不可用"); return }
        let scale: CGFloat = 2
        for screenStyle in [false, true] {
            let size = screenStyle ? CGSize(width: 900, height: 560) : CGSize(width: 760, height: 520)
            let win = CGRect(x: 60, y: 60, width: size.width - 120, height: size.height - 120)
            let shape = screenStyle ? GlowAnimator.Shape.screen(CGRect(origin: .zero, size: size), corner: 10) : .window(win)
            let origin = CGPoint(x: size.width * 0.62, y: size.height * 0.55)
            let anim = GlowAnimator()
            anim.begin(shape, origin: origin, now: 0)
            var now: CFTimeInterval = 0
            for t in [0.12, 0.3, 0.55, 1.0, 1.8, 3.0] {
                while now < t { now += 1.0 / 60; anim.step(now: now) }
                // 1.8 秒那帧模拟正在说话
                anim.levelTarget = t >= 1.6 && t < 2.5 ? 0.8 : 0
                guard let glow = renderer.image(anim.uniforms(canvas: size, scale: scale, now: now),
                                                width: Int(size.width * scale), height: Int(size.height * scale)) else { continue }
                for (name, dark) in [("dark", true), ("light", false)] {
                    let w = Int(size.width * scale), h = Int(size.height * scale)
                    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                    ctx.setFillColor(dark ? CGColor(gray: 0.12, alpha: 1) : CGColor(gray: 0.93, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    if !screenStyle {
                        // CGContext 原点在左下；假窗口上下对称，不用翻转
                        let r = CGRect(x: win.minX * scale, y: win.minY * scale, width: win.width * scale, height: win.height * scale)
                        ctx.setFillColor(dark ? CGColor(gray: 0.2, alpha: 1) : .white)
                        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 16 * scale, cornerHeight: 16 * scale, transform: nil))
                        ctx.fillPath()
                    }
                    ctx.draw(glow, in: CGRect(x: 0, y: 0, width: w, height: h))
                    guard let img = ctx.makeImage() else { continue }
                    let file = dir.appendingPathComponent("\(screenStyle ? "screen" : "window")-\(name)-\(Int(t * 100)).png")
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
                }
            }
        }
        // 整屏（3024×1964 像素）入场过程与稳定后的每帧耗时
        let full = CGSize(width: 1512, height: 982)
        let anim = GlowAnimator()
        anim.begin(.screen(CGRect(origin: .zero, size: full), corner: 10), origin: CGPoint(x: 700, y: 500), now: 0)
        for (label, start) in [("入场", 0.0), ("稳定", 2.0)] {
            let frames = (0..<60).map { i -> [SIMD4<Float>] in
                let now = start + Double(i) / 60
                anim.step(now: now)
                return anim.uniforms(canvas: full, scale: 2, now: now)
            }
            print(String(format: "整屏%@：每帧 GPU %.2f ms", label, renderer.gpuMilliseconds(width: 3024, height: 1964, frames: frames)))
        }
    }
}

// MARK: - 调试：胶囊截图

extension HUDController {
    /// 离屏渲染胶囊（不开窗口、不碰麦克风）：
    /// - hud-dark.png / hud-light.png：语音输入 / AI 的各个状态
    /// - frames/：两种胶囊各走一遍「说话前 → 说话 → 处理中 → 完成」的逐帧画面（深色、浅色并排，30 帧/秒）
    static func hudSnapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let notes = rasterize(NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"))
        struct Shot {
            var label = ""
            var phase = HUDCardModel.Phase.listening
            var transcript = ""
            var message = ""
            var hint = "按住说话"
            var prominent = false
        }
        func said(_ ai: Bool) -> String { ai ? "帮我改得礼貌一点，再加一句谢谢" : "明天下午三点开会，记得带上周的数据" }
        func done(_ ai: Bool) -> String { ai ? "已改写 · 说「撤销」可恢复" : "已输入" }
        func shots(ai: Bool) -> [Shot] {
            let long = ai ? "帮我把这段话改得礼貌一点，再加一句谢谢，语气轻松一些，别太正式" : "明天下午三点在三楼大会议室开周会，记得带上周的销售数据和下季度的计划"
            return [
                Shot(label: "说话前"),
                Shot(label: "说话中", transcript: said(ai)),
                Shot(label: "说了很长一段", transcript: long),
                Shot(label: "滑开取消", transcript: said(ai), hint: "松开手指取消", prominent: true),
                Shot(label: "处理中", phase: .processing, transcript: said(ai), hint: "正在处理…"),
                Shot(label: "完成", phase: .success, transcript: said(ai), message: done(ai), hint: ""),
                Shot(label: "失败", phase: .failure, transcript: said(ai), message: ai ? "没有完成，再说一次" : "没听清，再说一次", hint: ""),
            ]
        }
        func capsule(ai: Bool, _ s: Shot, level: HUDLevelModel) -> AnyView {
            let model = HUDCardModel()
            model.ai = ai
            model.title = "备忘录"
            model.icon = notes
            model.phase = s.phase
            model.transcript = s.transcript
            model.message = s.message
            model.hint = s.hint
            model.hintProminent = s.prominent
            model.accessory = ai && !model.isResult && s.phase == .listening ? .keyboard : nil
            model.shown = true
            model.active = true
            model.canvasSize = CGSize(width: HUDMetrics.canvasWidth, height: HUDMetrics.canvasHeight)
            (model.cardWidth, model.textWidth) = HUDMetrics.widths(for: model, allowShrink: true)
            return AnyView(HUDCardView(model: model, level: level))
        }
        func write(_ img: CGImage?, _ file: URL) {
            guard let img else { return }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
        }

        MainActor.assumeIsolated {
            // 各个状态
            for dark in [true, false] {
                let sheet = HStack(alignment: .top, spacing: 40) {
                    ForEach([false, true], id: \.self) { ai in
                        VStack(alignment: .leading, spacing: 26) {
                            Text(ai ? "双指 · AI" : "单指 · 语音输入")
                                .font(.system(size: 13, weight: .semibold))
                            ForEach(Array(shots(ai: ai).enumerated()), id: \.offset) { _, s in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(s.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    capsule(ai: ai, s, level: {
                                        let level = HUDLevelModel()
                                        let t: CFTimeInterval = s.phase == .processing ? 1000.53 : 1000   // 处理中这一帧流光正扫到字中间
                                        level.simulate(at: t, speech: s.phase == .listening && !s.transcript.isEmpty ? (t - 5)...(t + 1) : nil,
                                                       phaseAge: s.phase == .processing ? 0.4 : 0.6, rimAngle: 30)
                                        return level
                                    }())
                                }
                            }
                        }
                        .frame(width: HUDMetrics.maxWidth, alignment: .leading)
                    }
                }
                .padding(48)
                .background(HUDSnapshotBackdrop(dark: dark))
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 2
                write(renderer.cgImage, dir.appendingPathComponent("hud-\(dark ? "dark" : "light").png"))
            }

            // 逐帧：说话前 → 说话（字一个个出来）→ 处理中 → 完成
            let frames = dir.appendingPathComponent("frames", isDirectory: true)
            try? FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            let fps = 30.0, speakAt = 0.9, releaseAt = 3.6, resultAt = 4.5, end = 6.0, t0 = 1000.0
            let panel = CGSize(width: HUDMetrics.maxWidth + 88, height: 236)
            let backdrops = [true, false].map { dark -> CGImage? in
                let r = ImageRenderer(content: HUDSnapshotBackdrop(dark: dark).frame(width: panel.width, height: panel.height).clipped())
                r.scale = 2
                return r.cgImage
            }
            for i in 0..<Int(end * fps) {
                let u = Double(i) / fps
                let phase: HUDCardModel.Phase = u < releaseAt ? .listening : u < resultAt ? .processing : .success
                let phaseStart = phase == .listening ? 0 : phase == .processing ? releaseAt : resultAt
                let angle = -40 + 90 * min(u, releaseAt) + 300 * min(max(u - releaseAt, 0), resultAt - releaseAt) + 90 * max(0, u - resultAt)
                let k = min(max((u - speakAt - 0.15) / (releaseAt - 0.3 - speakAt - 0.15), 0), 1)
                func shot(_ ai: Bool) -> Shot {
                    let text = said(ai)
                    return Shot(phase: phase, transcript: String(text.prefix(Int(ceil(k * Double(text.count))))),
                                message: done(ai), hint: phase == .processing ? "正在处理…" : "按住说话")
                }
                func level() -> HUDLevelModel {
                    let level = HUDLevelModel()
                    level.simulate(at: t0 + u, speech: (t0 + speakAt + 0.1)...(t0 + releaseAt - 0.15), phaseAge: u - phaseStart, rimAngle: angle)
                    return level
                }
                let frame = HStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { side in
                        VStack(alignment: .leading, spacing: 38) {
                            ForEach([false, true], id: \.self) { ai in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(ai ? "双指 · AI" : "单指 · 语音输入")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    capsule(ai: ai, shot(ai), level: level())
                                }
                            }
                        }
                        .padding(.horizontal, 44)
                        .frame(width: panel.width, height: panel.height, alignment: .leading)
                        .background { backdrops[side].map { Image(decorative: $0, scale: 2) } }
                        .environment(\.colorScheme, side == 0 ? .dark : .light)
                    }
                }
                let renderer = ImageRenderer(content: frame)
                renderer.scale = 2
                write(renderer.cgImage, frames.appendingPathComponent(String(format: "f-%04d.png", i)))
            }
        }
    }
}

/// 截图背景：像桌面一样带几团柔和的色块，好看出投影和柔光
fileprivate struct HUDSnapshotBackdrop: View {
    let dark: Bool

    var body: some View {
        ZStack {
            dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.93, green: 0.93, blue: 0.95)
            Circle().fill(Color(red: 0.24, green: 0.53, blue: 1).opacity(dark ? 0.22 : 0.16))
                .frame(width: 520, height: 520).blur(radius: 90).offset(x: -380, y: -260)
            Circle().fill(Color(red: 0.96, green: 0.48, blue: 0.85).opacity(dark ? 0.16 : 0.12))
                .frame(width: 460, height: 460).blur(radius: 90).offset(x: 420, y: 240)
            Circle().fill(Color(red: 1, green: 0.64, blue: 0.3).opacity(0.1))
                .frame(width: 380, height: 380).blur(radius: 80).offset(x: 360, y: -300)
        }
    }
}
