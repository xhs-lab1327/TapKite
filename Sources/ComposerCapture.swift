// ComposerCapture.swift — 从屏幕上带东西进字条：截一块屏幕、指一处、剪贴板里的图和文件
import Cocoa

/// 截一块屏幕：系统的十字框选（空格切换成选窗口，Esc 取消）。字条和对话卡片的输入胶囊都用这个
enum ComposerShot {
    static func tempFile(prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(prefix)-\(Int(Date().timeIntervalSince1970 * 1000)).png")
    }

    /// done（主线程）：截下的图（取消了是 nil）、截的是屏幕上哪一块（CG；量不出来是 nil）。返回 false = 没能开始
    @discardableResult
    static func run(done: @escaping (_ file: URL?, _ region: CGRect?) -> Void) -> Bool {
        let out = tempFile(prefix: "shot")
        // 系统的框选不告诉我们框了哪一块，它的鼠标事件也不经过别的应用（全局事件监听收不到）：
        // 自己隔一会儿看一眼左键是不是按着，记下最后一次按下、松开时鼠标在哪 —— 框选的起点和终点
        var pressed: NSPoint?, lifted: NSPoint?
        var down = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let watch = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            let now = CGEventSource.buttonState(.combinedSessionState, button: .left)
            if now, !down {
                pressed = NSEvent.mouseLocation
                lifted = nil
            } else if !now, down {
                lifted = NSEvent.mouseLocation
            }
            down = now
        }
        RunLoop.main.add(watch, forMode: .common)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", "-t", "png", out.path]
        task.terminationHandler = { _ in
            DispatchQueue.main.async {
                watch.invalidate()
                let released = lifted ?? NSEvent.mouseLocation
                let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
                guard size > 0 else { done(nil, nil); return }
                let region = capturedRegion(file: out, pressed: pressed, released: released)
                if let region {
                    Log.info("截屏：截的那一块 \(Int(region.minX)),\(Int(region.minY)) \(Int(region.width))x\(Int(region.height))\(pressed == nil ? "（没看到按下，按图的大小估的）" : "")")
                }
                done(out, region)
            }
        }
        do { try task.run() } catch {
            watch.invalidate()
            Log.info("截屏没能开始（\(error.localizedDescription)）")
            return false
        }
        return true
    }

    /// 刚才框的是屏幕上哪一块（CG）。图有多大是准的（像素 ÷ 屏幕倍数）；在哪儿靠按下、松开两点：
    /// - 拖出来的框：两点围成的那一块，和图的大小对得上就用它；
    /// - 点选窗口（按下、松开在同一处）、两点围成的和图的大小对不上、或者根本没看到按下：以那一点（两点的中间）为中心、
    ///   按图的大小估一块（位置不一定贴合，但动效总有个出处）。
    private static func capturedRegion(file: URL, pressed: NSPoint?, released: NSPoint) -> CGRect? {
        let b = ScreenGeometry.toCG(released)
        let a = pressed.map(ScreenGeometry.toCG) ?? b
        guard let rep = NSImageRep(contentsOf: file), rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        let screen = ScreenGeometry.screen(containing: a) ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let w = CGFloat(rep.pixelsWide) / scale, h = CGFloat(rep.pixelsHigh) / scale
        guard w >= 4, h >= 4 else { return nil }
        let dragged = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        if abs(dragged.width - w) <= max(6, w * 0.08), abs(dragged.height - h) <= max(6, h * 0.08) { return dragged }
        var r = CGRect(x: dragged.midX - w / 2, y: dragged.midY - h / 2, width: w, height: h)
        // 估出来的别跑到屏幕外面
        if let s = screen.map({ ScreenGeometry.toCG($0.frame) }) {
            r.origin.x = min(max(r.minX, s.minX), max(s.minX, s.maxX - w))
            r.origin.y = min(max(r.minY, s.minY), max(s.minY, s.maxY - h))
        }
        return r
    }
}

/// 「指一处」：每块屏幕上盖一层几乎透明的面板，接住下一次点击（这一下不落到下面的应用上），点的那一点交回去。
/// 在字条下面一层：点字条照常。右键 = 不指了。对话卡片的输入胶囊也用这个（卡片在它下面：点在卡片上 = 不指了，见 Coordinator）
final class ComposerPicker {
    var onPick: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?
    private var panels: [NSPanel] = []

    func begin() {
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = NSColor.black.withAlphaComponent(0.07)   // 屏幕暗一点点：看得出现在是在指
            panel.ignoresMouseEvents = false   // 明确设成 false：整块都接点击（默认会按透明度放行）
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            let view = ComposerPickView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onPick = { [weak self] p in self?.onPick?(p) }
            view.onCancel = { [weak self] in self?.onCancel?() }
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(panel, "字条的指一处")
            panels.append(panel)
        }
        NSCursor.crosshair.set()
    }

    func end() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        NSCursor.arrow.set()
    }
}

private final class ComposerPickView: NSView {
    var onPick: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onPick?(ScreenGeometry.toCG(NSEvent.mouseLocation)) }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }
}

/// 剪贴板里能当附件带上的东西
enum ComposerClipboard {
    /// 剪贴板里是文件（访达里复制的）或图片（截图、网页上复制的图）→ 它们的路径；是文字就返回 nil，照常粘贴
    static func attachments() -> [String]? {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map(\.path)
        }
        guard pb.availableType(from: [.png, .tiff]) != nil else { return nil }
        // 同时带着文字的（从文档里复制的一段带图的字）按文字粘贴；只有图、或者文字只是这张图的网址时才当图片
        let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard s.isEmpty || s.hasPrefix("http") || s.hasPrefix("file:") else { return nil }
        guard let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let f = ComposerShot.tempFile(prefix: "paste")
        guard (try? png.write(to: f)) != nil else { return nil }
        return [f.path]
    }
}
