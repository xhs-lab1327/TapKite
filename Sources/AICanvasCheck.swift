// AICanvasCheck.swift — 画布自检的一次运行：离屏跑、量、截图（查出什么问题见 AICanvasLook）
import Cocoa
import WebKit

/// 离屏跑一遍：屏幕外的无边框窗口里放一个沙盒网页，载完等一会儿（脚本、动画跑起来）→ 量 → 截图 → 分析
@MainActor
final class AICanvasCheck {
    private static var running: [AICanvasCheck] = []
    static let settle: TimeInterval = 0.35
    static let timeout: TimeInterval = 4

    private let html: String
    private let size: CGSize
    private let declared: Set<String>
    private let completion: (AICanvasReport) -> Void
    private var session: AICanvasSession?
    private var window: NSWindow?
    private var report = AICanvasReport()
    private var t0 = CACurrentMediaTime()
    private var finished = false

    init(html: String, size: CGSize, declared: Set<String>, completion: @escaping (AICanvasReport) -> Void) {
        self.html = html
        self.size = size
        self.declared = declared
        self.completion = completion
        report.size = size
        report.bytes = html.utf8.count
    }

    func start() {
        Self.running.append(self)
        t0 = CACurrentMediaTime()
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self else { return }
            guard ok else { self.add(.crashed, "沙盒没准备好（规则表编译失败）"); self.finish(); return }
            self.run()
        }
    }

    private func run() {
        let w = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height), styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.sharingType = .none
        w.isExcludedFromWindowsMenu = true
        w.collectionBehavior = [.transient, .ignoresCycle]
        let s = AICanvasSession(frame: NSRect(origin: .zero, size: size), mode: .check)
        w.contentView = s.webView
        w.orderFrontRegardless()
        window = w
        session = s
        s.onLoaded = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { self?.measure() }
        }
        s.onHang = { [weak self] in
            self?.add(.hang, "脚本卡住超过 1 秒，已停掉")
            self?.finish()
        }
        s.onTerminated = { [weak self] why in
            self?.add(.crashed, "画布没跑起来（\(why)）")
            self?.finish()
        }
        s.load(html)
        s.startWatchdog()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            guard let self, !self.finished else { return }
            self.add(.timeout, "\(Int(Self.timeout)) 秒内没跑完")
            self.finish()
        }
    }

    private func add(_ k: AICanvasProblem.Kind, _ detail: String) {
        report.problems.append(AICanvasProblem(kind: k, detail: detail))
    }

    private func measure() {
        guard !finished, let s = session, !s.stopped else { return }
        s.webView.evaluateJavaScript(AICanvasSandbox.measureScript, in: nil, in: .defaultClient) { [weak self] r in
            guard let self, !self.finished else { return }
            var m: [String: Any] = [:]
            if case .success(let v) = r, let str = v as? String, let d = str.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { m = obj }
            self.snapshot(m)
        }
    }

    private func snapshot(_ m: [String: Any]) {
        guard let s = session else { return }
        let cfg = WKSnapshotConfiguration()
        cfg.rect = NSRect(origin: .zero, size: size)
        s.webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self, !self.finished else { return }
            self.analyze(m, image)
            self.finish()
        }
    }

    // MARK: 分析

    private func analyze(_ m: [String: Any], _ image: NSImage?) {
        guard let s = session else { return }
        report.problems += AICanvasLook.runProblems(errors: s.errors, blocked: s.blocked, called: s.acts + AICanvasSandbox.staticActIDs(html), declared: declared)
        report.acts = s.acts
        report.blockedNavigations = s.blockedNavigations
        // 大小
        let page = AICanvasLook.Page(m, size: size)
        report.contentSize = CGSize(width: page.sw, height: page.sh)
        let oversize = AICanvasLook.sizeProblems(page)
        report.problems += oversize
        // 截图
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        guard let px = AICanvasPixels(cg, background: AICanvasSandbox.background.cgColor) else { return }
        report.snapshot = px.image
        report.snapshotPNG = px.image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        report.problems += AICanvasLook.lookProblems(page, px, scale: CGFloat(px.width) / max(1, size.width), oversize: !oversize.isEmpty)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        report.duration = CACurrentMediaTime() - t0
        if let s = session, !s.stopped { s.stop(kill: false) }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        session = nil
        let r = report
        let done = completion
        Self.running.removeAll { $0 === self }
        done(r)
    }
}
