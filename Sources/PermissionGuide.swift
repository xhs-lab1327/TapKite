// PermissionGuide.swift — 权限引导条：打开了「系统设置」的某个隐私面板之后，在那个窗口的底边贴一条，
// 说清楚要做什么。辅助功能、屏幕录制这两项的列表收拖进去的应用：条上有一行本应用的图标，按住拖进列表就加上了，
// 不用在一长串应用里找。其余几项（麦克风、语音识别、自动化、文件夹）只能拨开关，条上只有一句话。
//
// - 「系统设置」的窗口在哪用窗口列表查（CGWindowList，不要辅助功能权限——要的正是它），窗口挪了跟着挪。
// - 只在「系统设置」在最前面时露面；切到别处先藏起来，回来了再出来；窗口关了、挂了 5 分钟就结束。
// - 开好了（查得到的那几项）：说一声，收起，回到本应用。
// 规则和位置的计算在 PermissionGuideModel.swift。
import Cocoa
import SwiftUI
import AVFoundation
import Speech

final class PermissionGuide {
    static let shared = PermissionGuide()
    static let settingsBundleID = "com.apple.systempreferences"

    private let model = PermissionGuideViewModel()
    private var panel: NSPanel?
    private var timer: Timer?
    private var kind: PermissionGuideKind?
    private var started = Date()
    private var seen = false
    private var ticks = 0
    private var granted = false
    private var finishing = false

    /// 引导的是哪个应用（它的名字、图标，拖进列表的也是它）。演示程序里换成装好的那一份
    static var bundleURL = Bundle.main.bundleURL
    /// 演示：不管开没开都引导（演示程序自己的权限状态不算数）
    private var demo = false

    static var appName: String {
        let info = Bundle(url: bundleURL)?.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? "TapKite"
    }

    static var appIcon: NSImage { NSWorkspace.shared.icon(forFile: bundleURL.path) }

    /// 刚打开了这个隐私面板（anchor：Privacy_Accessibility …）：等「系统设置」的窗口出来，贴上引导条
    func begin(anchor: String, demo: Bool = false) {
        guard let kind = PermissionGuideKind(rawValue: anchor), demo || !Self.isGranted(kind) else { return }
        end()
        self.demo = demo
        self.kind = kind
        started = Date()
        seen = false
        ticks = 0
        granted = false
        finishing = false
        model.kind = kind
        model.done = false
        Log.info("权限引导：\(kind)")
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 正在引导（等窗口、露着面、藏着都算）
    var isActive: Bool { timer != nil }

    /// 收起。back：把本应用叫回最前面（开好了、点了返回）
    func end(back: Bool = false) {
        timer?.invalidate()
        timer = nil
        kind = nil
        panel?.orderOut(nil)
        if back { NSApp.activate(ignoringOtherApps: true) }
    }

    private func tick() {
        guard let kind, !finishing else { return }
        ticks += 1
        // 藏着 / 还在等的时候不用每帧都查；开了没有每秒查几次就够
        let visible = panel?.isVisible ?? false
        guard visible || ticks % 6 == 0 else { return }
        if ticks % 8 == 0, !demo { granted = Self.isGranted(kind) }
        let window = Self.settingsWindow()
        if window != nil { seen = true }
        let front: PermissionGuideRule.Front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.settingsBundleID ? .settings : .other
        let screen = window.flatMap { ScreenGeometry.screen(for: $0) }.map(ScreenGeometry.visibleFrameCG)
        switch PermissionGuideRule.step(kind: kind, granted: granted, window: window, screen: screen, front: front, seen: seen,
                                        elapsed: Date().timeIntervalSince(started)) {
        case .wait:
            break
        case .hide:
            panel?.orderOut(nil)
        case .show(let frame):
            let p = ensurePanel()
            let target = ScreenGeometry.toNS(frame)
            if p.frame != target { p.setFrame(target, display: true) }
            if !p.isVisible { p.orderFrontRegardless() }
        case .done:
            finish()
        case .end:
            Log.info("权限引导：结束（\(kind)）")
            end()
        }
    }

    /// 开好了：条上换成「已开启」，稍等一下收起、回到本应用
    private func finish() {
        guard let kind else { return }
        Log.info("权限引导：\(kind) 已开启")
        guard panel?.isVisible == true else { end(); return }   // 没露着面（人在别处）：不打扰，也不抢到前面
        finishing = true
        withAnimation(.easeOut(duration: 0.2)) { model.done = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, self.finishing else { return }
            self.finishing = false
            self.end(back: true)
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 124), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.animationBehavior = .none
        // 毛玻璃的底，圆角；上面是 SwiftUI 的内容
        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = PermissionGuideView.radius
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        let host = NSHostingView(rootView: PermissionGuideView(model: model, solid: false) { [weak self] in
            Log.info("权限引导：点了返回")
            self?.end(back: true)
        })
        host.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glass.leadingAnchor), host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            host.topAnchor.constraint(equalTo: glass.topAnchor), host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        p.contentView = glass
        panel = p
        return p
    }

    /// 这一项现在开了没有（自动化、文件夹查不出来，算没开：引导条等人自己走开）
    static func isGranted(_ kind: PermissionGuideKind) -> Bool {
        switch kind {
        case .accessibility: return AX.isTrusted
        case .screenRecording: return CGPreflightScreenCaptureAccess()
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speech: return SFSpeechRecognizer.authorizationStatus() == .authorized
        case .automation, .files: return false
        }
    }

    /// 「系统设置」在屏幕上的主窗口（CG）；没开、最小化了为 nil
    private static func settingsWindow() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        var best: CGRect?
        for d in list {
            guard (d[kCGWindowOwnerPID as String] as? pid_t) == pid, (d[kCGWindowLayer as String] as? Int) == 0,
                  let b = d[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            if let a = d[kCGWindowAlpha as String] as? Double, a < 0.05 { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width >= 300, r.height >= 200 else { continue }
            if best.map({ r.width * r.height > $0.width * $0.height }) ?? true { best = r }
        }
        return best
    }

    // MARK: - 调试：截图

    /// 离屏把引导条的各个样子画成 permission-guide-dark.png / -light.png（底下垫一块假的设置窗口）
    static func snapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        MainActor.assumeIsolated {
            for dark in [true, false] {
                let sheet = VStack(alignment: .leading, spacing: 26) {
                    ForEach(Array(PermissionGuideKind.allCases.enumerated()), id: \.offset) { _, kind in
                        shot(kind, done: false)
                    }
                    shot(.accessibility, done: true)
                }
                .padding(36)
                .background(dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(white: 0.9))
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 2
                guard let img = renderer.cgImage else { continue }
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("permission-guide-\(dark ? "dark" : "light").png"))
            }
        }
    }

    @MainActor private static func shot(_ kind: PermissionGuideKind, done: Bool) -> some View {
        let m = PermissionGuideViewModel()
        m.kind = kind
        m.done = done
        let h = PermissionGuideLayout.height(draggable: kind.draggable)
        return VStack(alignment: .leading, spacing: 8) {
            Text(done ? "\(kind.rawValue)：开好了" : kind.rawValue).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .fixedSize()
            PermissionGuideView(model: m, solid: true) {}
                .frame(width: 560, height: h)
        }
    }
}

final class PermissionGuideViewModel: ObservableObject {
    @Published var kind: PermissionGuideKind = .accessibility
    @Published var done = false
}

struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuideViewModel
    /// 自己画一块不透明的底（离屏截图时没有毛玻璃）
    let solid: Bool
    let back: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var lifted = false

    static let radius: CGFloat = 18

    var body: some View {
        let app = PermissionGuide.appName
        HStack(alignment: .center, spacing: 12) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("回到 \(app)")
            .accessibilityLabel("回到 \(app)")
            if model.done {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(.green)
                    Text(PermissionGuideKind.done(app: app)).font(.system(size: 14, weight: .medium))
                }
                .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 9) {
                        // 往上指的箭头，轻轻上下动：做的事在上面的列表里
                        Image(systemName: "arrowshape.up.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .offset(y: lifted ? -3 : 1)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(instruction(app)).font(.system(size: 14, weight: .regular)).foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let note = model.kind.note {
                                Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if model.kind.draggable { PermissionGuideDragRow(name: app, live: !solid) }
                }
                .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if solid {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(scheme == .dark ? Color(white: 0.2) : Color(white: 0.95))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .onAppear {
            guard !reduced else { return }
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { lifted = true }
        }
    }

    /// 应用的名字加粗
    private func instruction(_ app: String) -> AttributedString {
        (try? AttributedString(markdown: model.kind.instruction(app: app))) ?? AttributedString(model.kind.instruction(app: app))
    }
}

/// 能拖的那一行：本应用的图标和名字。按住拖到上面的列表里
fileprivate struct PermissionGuideDragRow: View {
    let name: String
    /// 真的能拖（离屏截图时不接鼠标）
    let live: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: PermissionGuide.appIcon).resizable().interpolation(.high).frame(width: 30, height: 30)
            Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text("按住拖上去").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(scheme == .dark ? Color(white: 0.28) : Color.white))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .overlay { if live { PermissionGuideDragSource(name: name) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name)，按住拖到上面的列表里")
    }
}

/// 盖在那一行上接鼠标：拖起来的是本应用（.app 的文件地址），和从访达里拖一个应用出来一样
fileprivate struct PermissionGuideDragSource: NSViewRepresentable {
    let name: String
    func makeNSView(context: Context) -> PermissionGuideDragView { PermissionGuideDragView(name: name) }
    func updateNSView(_ view: PermissionGuideDragView, context: Context) {}
}

final class PermissionGuideDragView: NSView, NSDraggingSource {
    private let name: String
    private var down: NSEvent?
    private var dragging = false

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("不从归档里来") }

    /// 面板不是 key 也接第一下点击
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: dragging ? .closedHand : .openHand) }

    override func mouseDown(with event: NSEvent) { down = event }

    override func mouseUp(with event: NSEvent) { down = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down, !dragging else { return }
        let a = down.locationInWindow, b = event.locationInWindow
        guard hypot(a.x - b.x, a.y - b.y) > 3 else { return }
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: Self.payload)
        item.setDraggingFrame(bounds, contents: dragImage())
        Log.info("权限引导：开始拖 \(name)")
        beginDraggingSession(with: [item], event: down, source: self)
    }

    /// 拖的是什么：本应用的 .app
    static var payload: NSURL { PermissionGuide.bundleURL as NSURL }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        Log.info("权限引导：拖完了（\(operation == [] ? "没放下" : "放下了")）")
        dragging = false
        down = nil
        window?.invalidateCursorRects(for: self)
    }

    /// 跟着鼠标走的那张图：图标 + 名字
    private func dragImage() -> NSImage {
        let size = bounds.size
        let name = name
        return NSImage(size: size, flipped: false) { rect in
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).fill()
            PermissionGuide.appIcon.draw(in: NSRect(x: 10, y: rect.midY - 15, width: 30, height: 30))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.labelColor]
            let h = (name as NSString).size(withAttributes: attrs).height
            (name as NSString).draw(at: NSPoint(x: 50, y: rect.midY - h / 2), withAttributes: attrs)
            return true
        }
    }
}
