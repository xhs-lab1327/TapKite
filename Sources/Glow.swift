// Glow.swift — Apple Intelligence 风格的流光（Metal 着色器）
//
// 思路（参考 Siri 光效的公开分析）：
// - 颜色：几个色点在目标矩形里各自沿李萨如曲线漂移，每个像素按到各色点的距离加权混色，
//   所以颜色是一团团流动、互相融合的，而不是整圈匀速旋转。
// - 形状：圆角矩形的有向距离场。亮线贴着边，光晕向内 / 向外衰减；光晕的距离再被 3D 噪声扭曲，
//   边缘像火苗一样起伏。
// - 动画：入场时从触点向外展开、线条先涨粗再回弹、流速和亮度先冲高再回落；说话时随音量变亮、火苗变大；
//   退场淡出。时间曲线都在 CPU 上算好，着色器只管画一帧。
// - 着色器源码运行时编译（不依赖 Metal 工具链），首次约几十毫秒，启动预热时完成。
import Cocoa
import Metal
import QuartzCore

// MARK: - 动画状态（CPU）

final class GlowAnimator {
    /// 光环形状（视图坐标，点，左上原点）
    struct Shape: Equatable {
        var rect: CGRect
        var corner: CGFloat
        var line: CGFloat
        var glowIn: CGFloat
        var glowOut: CGFloat
        var flameIn: CGFloat
        var flameOut: CGFloat
        /// 入场时扫过画面的那道淡光的亮度（只在整屏模式用）
        var wash: CGFloat

        func lerp(_ o: Shape, _ t: CGFloat) -> Shape {
            func m(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * t }
            return Shape(rect: CGRect(x: m(rect.minX, o.rect.minX), y: m(rect.minY, o.rect.minY),
                                      width: m(rect.width, o.rect.width), height: m(rect.height, o.rect.height)),
                         corner: m(corner, o.corner), line: m(line, o.line), glowIn: m(glowIn, o.glowIn),
                         glowOut: m(glowOut, o.glowOut), flameIn: m(flameIn, o.flameIn), flameOut: m(flameOut, o.flameOut),
                         wash: m(wash, o.wash))
        }

        /// 环绕窗口：亮线贴在窗口外沿，光晕和火苗往外，只往里渗一点
        static func window(_ r: CGRect) -> Shape {
            let line: CGFloat = 1.5
            return Shape(rect: r.insetBy(dx: -line / 2, dy: -line / 2), corner: 16 + line / 2, line: line,
                         glowIn: 5, glowOut: 26, flameIn: 3, flameOut: 18, wash: 0)
        }

        /// 沿屏幕四边：亮线压在屏幕边上，光晕和火苗往里
        static func screen(_ r: CGRect, corner: CGFloat) -> Shape {
            let line: CGFloat = 3
            return Shape(rect: r.insetBy(dx: line / 2, dy: line / 2), corner: max(corner - line / 2, 0), line: line,
                         glowIn: 44, glowOut: 0, flameIn: 40, flameOut: 0, wash: 0.06)
        }
    }

    /// Apple Intelligence 的色系，排成一条首尾相接的色带：相邻的颜色才会互相过渡，
    /// 不会出现蓝 + 橙混成灰、或两种对比色硬接在一起
    static let palette: [SIMD3<Float>] = ["A85CF5", "3D87FF", "3FB0FF", "8A6CFF", "F57BD8", "FF5468", "FFA24D", "F57BD8"].map { hex in
        let v = UInt32(hex, radix: 16) ?? 0
        return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }

    private(set) var from: Shape?
    private(set) var to: Shape?
    private var morphStart: CFTimeInterval = 0
    private static let morphDuration: CFTimeInterval = 0.3

    private var shownAt: CFTimeInterval = 0
    private var hiddenAt: CFTimeInterval?
    private var origin = CGPoint.zero
    private var lastStep: CFTimeInterval?
    /// 颜色时钟、噪声时钟：按帧累加，变速时不跳
    private var colorClock: Float = 0
    private var noiseClock: Float = 0
    private var energy: CGFloat = 0
    var levelTarget: CGFloat = 0
    var reduceMotion = false

    static let outroDuration: CFTimeInterval = 0.4

    /// 从 origin（视图坐标）展开
    func begin(_ shape: Shape, origin: CGPoint, now: CFTimeInterval) {
        from = nil
        to = shape
        self.origin = origin
        shownAt = now
        hiddenAt = nil
        lastStep = nil
        energy = 0
        levelTarget = 0
        // 每次从不同的颜色布局开始
        colorClock = Float.random(in: 0...60)
        noiseClock = Float.random(in: 0...60)
    }

    /// 已显示时换目标（窗口移动、窗口 ↔ 整屏）：平滑过渡
    func morph(to shape: Shape, now: CFTimeInterval) {
        guard shape != to else { return }
        from = current(now)
        to = shape
        morphStart = now
    }

    func end(now: CFTimeInterval) {
        if hiddenAt == nil { hiddenAt = now }
    }

    func finished(_ now: CFTimeInterval) -> Bool {
        guard let h = hiddenAt else { return false }
        return now - h >= Self.outroDuration
    }

    func step(now: CFTimeInterval) {
        let dt = Float(min(max(now - (lastStep ?? now), 0), 0.1))
        lastStep = now
        let k = 1 - exp(-CGFloat(dt) * 10)
        energy += (levelTarget - energy) * k
        guard !reduceMotion else { return }
        let t = Float(now - shownAt)
        // 入场：先快速流动再慢下来；说话时流得快一些
        let burst = 2.6 * exp(-t * 1.8)
        colorClock += dt * (1 + burst + 1.4 * Float(energy))
        noiseClock += dt * 0.9 * (1 + 1.6 * exp(-t * 1.5) + 1.2 * Float(energy))
    }

    private func current(_ now: CFTimeInterval) -> Shape? {
        guard let to else { return nil }
        guard let from else { return to }
        let p = min(max((now - morphStart) / Self.morphDuration, 0), 1)
        if p >= 1 { self.from = nil; return to }
        let e = CGFloat(p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2)
        return from.lerp(to, e)
    }

    /// 着色器的 uniform：6 组参数 + 8 个颜色，全是 float4
    func uniforms(canvas: CGSize, scale: CGFloat, now: CFTimeInterval) -> [SIMD4<Float>] {
        guard var s = current(now) else { return [] }
        let t = CGFloat(now - shownAt)
        var alpha: CGFloat = 1
        var brightness: CGFloat = 1
        var revealRadius: CGFloat = .greatestFiniteMagnitude
        var wash: CGFloat = 0

        if !reduceMotion {
            // 线条：0 → 1，略微冲过头再回来
            let p = min(t / 0.55, 1)
            let grow = 1 + 2.7 * pow(p - 1, 3) + 1.7 * pow(p - 1, 2)   // easeOutBack
            // 光晕：入场时涌出来，再回落
            let surge = 1 + 0.6 * exp(-t * 2.6) * (1 - exp(-t * 14))
            let flame = 1 + 1.0 * exp(-t * 1.4)
            s.line *= max(grow, 0) * (1 + 0.8 * exp(-t * 3))
            s.glowIn *= surge * (1 + 0.45 * energy)
            s.glowOut *= surge * (1 + 0.45 * energy)
            s.flameIn *= flame * (1 + 0.9 * energy)
            s.flameOut *= flame * (1 + 0.9 * energy)
            brightness = 1 + 0.2 * exp(-t * 3) + 0.08 * energy
            // 从触点向外展开：到矩形最远角的距离用 0.7 秒走完
            let far = [CGPoint(x: s.rect.minX, y: s.rect.minY), CGPoint(x: s.rect.maxX, y: s.rect.minY),
                       CGPoint(x: s.rect.minX, y: s.rect.maxY), CGPoint(x: s.rect.maxX, y: s.rect.maxY)]
                .map { hypot($0.x - origin.x, $0.y - origin.y) }.max() ?? 0
            let rp = min(t / 0.7, 1)
            if rp < 1 { revealRadius = (far + 160) * (1 - pow(1 - rp, 3)) }
            wash = s.wash * (1 - rp)
        } else {
            alpha = min(t / 0.25, 1)
        }
        if let h = hiddenAt {
            let p = min(CGFloat(now - h) / CGFloat(Self.outroDuration), 1)
            alpha *= 1 - p * p
            s.glowIn *= 1 - 0.3 * p
            s.glowOut *= 1 - 0.3 * p
        }

        func f(_ v: CGFloat) -> Float { Float(v) }
        var u: [SIMD4<Float>] = [
            SIMD4(f(canvas.width), f(canvas.height), f(scale), noiseClock),
            SIMD4(f(s.rect.minX), f(s.rect.minY), f(s.rect.maxX), f(s.rect.maxY)),
            SIMD4(f(s.corner), f(s.line), f(s.glowIn), f(s.glowOut)),
            SIMD4(f(s.flameIn), f(s.flameOut), f(alpha), f(brightness)),
            SIMD4(f(origin.x), f(origin.y), f(min(revealRadius, 1e6)), f(wash)),
            SIMD4(Float(min(Self.palette.count, 8)), 1.08, colorClock, 0),
        ]
        for i in 0..<8 {
            let col = i < Self.palette.count ? Self.palette[i] : .zero
            u.append(SIMD4(col, 1))
        }
        return u
    }
}

// MARK: - 渲染

final class GlowRenderer {
    /// nil：没有 Metal（不会在 Apple 芯片上发生）或着色器编译失败
    static let shared: GlowRenderer? = GlowRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: Self.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "glowVertex")
            desc.fragmentFunction = lib.makeFunction(name: "glowFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            Log.info("光环着色器编译失败：\(error.localizedDescription)")
            return nil
        }
        self.device = device
        self.queue = queue
    }

    private func encode(_ u: [SIMD4<Float>], into texture: MTLTexture, buffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if !u.isEmpty {
            enc.setRenderPipelineState(pipeline)
            u.withUnsafeBytes { enc.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
    }

    func draw(_ u: [SIMD4<Float>], in layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        encode(u, into: drawable.texture, buffer: buffer)
        buffer.present(drawable)
        buffer.commit()
    }

    /// 调试：在一张固定的纹理上画 n 帧，返回平均 GPU 耗时（毫秒）
    func gpuMilliseconds(width: Int, height: Int, frames: [[SIMD4<Float>]]) -> Double {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc), !frames.isEmpty else { return 0 }
        var total = 0.0
        for u in frames {
            guard let buffer = queue.makeCommandBuffer() else { continue }
            encode(u, into: tex, buffer: buffer)
            buffer.commit()
            buffer.waitUntilCompleted()
            total += buffer.gpuEndTime - buffer.gpuStartTime
        }
        return total * 1000 / Double(frames.count)
    }

    /// 离屏渲染成预乘 alpha 的 BGRA 图（调试截图用）
    func image(_ u: [SIMD4<Float>], width: Int, height: Int) -> CGImage? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc), let buffer = queue.makeCommandBuffer() else { return nil }
        encode(u, into: tex, buffer: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        tex.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 canvas;   // 宽、高（点）、每点像素、噪声时钟
        float4 rect;     // 目标矩形 minX minY maxX maxY（点，左上原点）
        float4 shape;    // 圆角、亮线宽、向内光晕、向外光晕
        float4 look;     // 向内火苗、向外火苗、整体透明度、亮度
        float4 reveal;   // 展开原点 x y、展开半径、扫光亮度
        float4 misc;     // 颜色数、饱和度、颜色时钟
        float4 colors[8];
    };

    struct VOut { float4 pos [[position]]; };

    vertex VOut glowVertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    static float3 hash3(float3 p) {
        p = fract(p * float3(0.1031, 0.1030, 0.0973));
        p += dot(p, p.yxz + 33.33);
        return fract((p.xxy + p.yxx) * p.zyx) * 2.0 - 1.0;
    }

    static float gnoise(float3 p) {
        float3 i = floor(p);
        float3 f = fract(p);
        float3 u = f * f * (3.0 - 2.0 * f);
        float n000 = dot(hash3(i), f);
        float n100 = dot(hash3(i + float3(1, 0, 0)), f - float3(1, 0, 0));
        float n010 = dot(hash3(i + float3(0, 1, 0)), f - float3(0, 1, 0));
        float n110 = dot(hash3(i + float3(1, 1, 0)), f - float3(1, 1, 0));
        float n001 = dot(hash3(i + float3(0, 0, 1)), f - float3(0, 0, 1));
        float n101 = dot(hash3(i + float3(1, 0, 1)), f - float3(1, 0, 1));
        float n011 = dot(hash3(i + float3(0, 1, 1)), f - float3(0, 1, 1));
        float n111 = dot(hash3(i + float3(1, 1, 1)), f - float3(1, 1, 1));
        return mix(mix(mix(n000, n100, u.x), mix(n010, n110, u.x), u.y),
                   mix(mix(n001, n101, u.x), mix(n011, n111, u.x), u.y), u.z);
    }

    static float sdRoundRect(float2 p, float2 h, float r) {
        float2 q = abs(p) - h + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    fragment float4 glowFragment(VOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float scale = u.canvas.z;
        float2 p = in.pos.xy / scale;
        float2 c = (u.rect.xy + u.rect.zw) * 0.5;
        float2 h = max((u.rect.zw - u.rect.xy) * 0.5, float2(1.0));
        float corner = min(u.shape.x, min(h.x, h.y));
        float line = u.shape.y;
        float d = sdRoundRect(p - c, h, corner);          // 外正内负
        bool outside = d > 0.0;
        float reach = outside ? u.shape.w : u.shape.z;
        float flame = outside ? u.look.y : u.look.x;
        float a = abs(d);

        float revealR = u.reveal.z;
        float distO = length(p - u.reveal.xy);
        float washPeak = u.reveal.w;
        bool washing = washPeak > 0.001 && revealR < 1e5;
        if (a > line + reach * 2.6 + flame && !washing) return float4(0.0);

        // 噪声：沿边缓慢起伏、随时间流动（低频为主，叠一层弱的高频）
        float t = u.canvas.w;
        float n = gnoise(float3(p / 300.0, t)) * 0.7 + gnoise(float3(p / 130.0 + 17.0, t * 1.6)) * 0.3;
        float n01 = clamp(n * 1.2 + 0.5, 0.0, 1.0);

        // 亮线贴着真实的边；光晕不切成一条实心带，而是让衰减长度随噪声伸缩，边缘像呼吸的波浪。
        // 向内的光用大圆角的距离场量，角上的等距线是圆的，不会出现对角线接缝
        float px = 1.0 / scale;
        float coreM = 1.0 - smoothstep(line * 0.5 - px, line * 0.5 + px, a);
        float glow = 0.0;
        if (reach > 0.01) {
            float ag = outside ? a : abs(sdRoundRect(p - c, h, min(max(corner, reach * 1.4), min(h.x, h.y))));
            float aw = max(ag - line * 0.5, 0.0);
            float r = max(reach + flame * (n01 - 0.35), reach * 0.35);
            float g1 = exp(-aw / (r * 0.24));
            float g2 = exp(-(aw * aw) / (r * r) * 1.7);
            glow = (g1 * 0.2 + g2 * 0.24) * mix(0.55, 1.45, n01);   // 亮度也跟着噪声起伏：一段亮一段暗地流过去
        }
        // 淡而透：亮线和光晕都是半透明的，叠加按「透光」算（1 − 两者都挡住的部分），不会叠成实心
        float mask = 1.0 - (1.0 - coreM * 0.5) * (1.0 - glow);

        // 入场：从触点往外展开，波前上带一道淡淡的扫光
        if (revealR < 1e5) {
            float soft = 120.0;
            mask *= smoothstep(revealR + soft, revealR - soft, distO);
            if (washing) {
                float x = (distO - revealR + 20.0) / 90.0;
                float w = washPeak * exp(-x * x) * (0.6 + 0.6 * n01);
                mask = max(mask, w);
            }
        }
        mask *= u.look.z;
        if (mask < 0.002) return float4(0.0);

        // 颜色：算出每个像素在色带上的位置再查色。位置 = 绕中心的角度（正好一圈一条色带，首尾接得上）
        // + 低频噪声（颜色一团团地伸缩、来回涌动）+ 缓慢漂移
        int count = max(min(int(u.misc.x), 8), 1);
        float tc = u.misc.z;
        float2 q = (p - c) / h;
        float band = atan2(q.y, q.x) / 6.2831853 + tc * 0.06
            + 0.3 * gnoise(float3(p / 450.0, tc * 0.3))
            + 0.07 * gnoise(float3(p / 180.0 + 31.0, tc * 0.5));
        float x = fract(band) * float(count);
        int i0 = int(floor(x)) % count;
        int i1 = (i0 + 1) % count;
        float3 col = mix(u.colors[i0].rgb, u.colors[i1].rgb, smoothstep(0.0, 1.0, fract(x)));
        float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
        col = clamp(mix(float3(luma), col, u.misc.y), 0.0, 1.0);
        col = mix(col, float3(1.0), 0.1);                // 略微提亮成粉彩，透一些
        col = min(col * u.look.w, 1.0);
        // 抖动：很淡的大面积渐变在 8 位色深下会出现一圈圈色带
        float dither = (fract(sin(dot(in.pos.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;
        return float4(col * mask + dither * step(0.004, mask), mask);
    }
    """
}

// MARK: - 视图

/// CAMetalLayer 做底，跟着屏幕刷新逐帧画；动画结束（退场完）自己停下
final class GlowView: NSView {
    let animator = GlowAnimator()
    /// 退场动画播完
    var onFinished: (() -> Void)?
    private var link: CADisplayLink?
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var isFlipped: Bool { true }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = MTLCreateSystemDefaultDevice()   // 与渲染器同一个设备；不在这里触发着色器编译
        l.pixelFormat = .bgra8Unorm
        l.isOpaque = false
        l.framebufferOnly = true
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        l.backgroundColor = .clear
        return l
    }

    var isRunning: Bool { link != nil }

    func start() {
        animator.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        updateDrawableSize()
        guard link == nil, GlowRenderer.shared != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
        render(now: CACurrentMediaTime())
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        render(now: now)
        if animator.finished(now) {
            stop()
            onFinished?()
        }
    }

    private func render(now: CFTimeInterval) {
        guard let r = GlowRenderer.shared, bounds.width > 1, bounds.height > 1 else { return }
        animator.step(now: now)
        r.draw(animator.uniforms(canvas: bounds.size, scale: metalLayer.contentsScale, now: now), in: metalLayer)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
    }
}
