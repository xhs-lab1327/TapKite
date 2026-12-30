// HUDGlow.swift — 彩虹光环：Apple Intelligence 风格的流光（Metal，见 Glow.swift），环绕目标窗口或整个屏幕边缘
import Cocoa
import QuartzCore

final class HUDGlowOverlay {
    enum Target {
        /// 窗口帧（CG 坐标）：光环贴在窗口外沿
        case window(CGRect)
        /// 屏幕帧（CG 坐标）：光环沿屏幕四边往里发光
        case screen(CGRect)
    }

    /// 面板盖住目标所在的整块屏幕：换窗口、窗口 ↔ 整屏都只改着色器参数，平滑过渡
    let panel = HUDPanel()
    private let view = GlowView()
    private(set) var target: Target?
    private var screenFrame: CGRect = .null

    init() {
        panel.contentView = view
        view.onFinished = { [weak self] in
            guard let self, self.target == nil else { return }
            self.panel.orderOut(nil)
        }
    }

    /// 启动时编译着色器（几十毫秒），放到后台
    func prewarm() {
        DispatchQueue.global(qos: .utility).async { _ = GlowRenderer.shared }
    }

    /// origin：触点（CG 坐标），光从这里向外展开
    func show(_ t: Target, origin: CGPoint?) {
        let rect: CGRect
        var isScreen = false
        switch t {
        case .window(let f) where !Self.fillsScreen(f):
            rect = f
        case .window(let f):
            // 最大化 / 全屏的窗口：贴着窗口外沿的线会落到屏幕外，改成沿屏幕边缘
            rect = ScreenGeometry.screen(for: f).map { ScreenGeometry.toCG($0.frame) } ?? f
            isScreen = true
        case .screen(let f):
            rect = f
            isScreen = true
        }
        guard let screen = ScreenGeometry.screen(for: rect) ?? NSScreen.main else { return }
        let sf = ScreenGeometry.toCG(screen.frame)
        let local = rect.offsetBy(dx: -sf.minX, dy: -sf.minY)
        let shape = isScreen ? GlowAnimator.Shape.screen(local, corner: Self.cornerRadius(screen)) : .window(local)
        let now = CACurrentMediaTime()
        let fresh = target == nil || !panel.isVisible || sf != screenFrame || !view.isRunning
        target = t
        if fresh {
            screenFrame = sf
            panel.setFrame(screen.frame, display: false)
            let o = origin.flatMap { sf.contains($0) ? CGPoint(x: $0.x - sf.minX, y: $0.y - sf.minY) : nil }
                ?? CGPoint(x: local.midX, y: local.midY)
            view.animator.begin(shape, origin: o, now: now)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(panel, "彩虹光环")
            view.start()
        } else {
            view.animator.morph(to: shape, now: now)
        }
    }

    func hide(animated: Bool) {
        guard target != nil else { return }
        target = nil
        if animated, view.isRunning {
            view.animator.end(now: CACurrentMediaTime())   // 退场播完后 onFinished 收起面板
        } else {
            view.stop()
            panel.orderOut(nil)
        }
    }

    /// 说话音量（与光球同一套原始电平）：光晕变亮、火苗变大
    func setLevel(_ raw: Float) {
        guard target != nil else { return }
        view.animator.levelTarget = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
    }

    private static func fillsScreen(_ f: CGRect) -> Bool {
        guard let s = ScreenGeometry.screen(for: f) else { return false }
        let sf = ScreenGeometry.toCG(s.frame)
        let overlap = f.intersection(sf)
        return !overlap.isNull && overlap.width * overlap.height >= 0.9 * sf.width * sf.height
    }

    /// 内建屏（MacBook）四角是圆的，外接显示器是直角
    private static func cornerRadius(_ s: NSScreen?) -> CGFloat {
        guard let id = s?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return 0 }
        return CGDisplayIsBuiltin(id) != 0 ? 10 : 0
    }
}
