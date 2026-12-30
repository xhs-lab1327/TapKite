// AICanvasSession.swift — 沙盒里的一个网页：配置、导航策略、看门狗、资源上限（规矩见 AICanvasSandbox.swift 开头）
import Cocoa
import WebKit
import Darwin

/// 画布用的 WKWebView：记下用户最近一次在里面点 / 按键的时间（tapkite.act 要靠它放行）；没有右键菜单；不收拖进来的东西
final class AICanvasWebView: WKWebView {
    private(set) var lastUserEvent: CFTimeInterval = -1
    /// 用户在画布里按下 / 拖 / 松开 / 按键（卡片拿来判断「在操作」、按下算看过）
    var onUserEvent: ((NSEvent.EventType) -> Void)?

    override func mouseDown(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.leftMouseDown); super.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.leftMouseUp); super.mouseUp(with: event) }
    override func mouseDragged(with event: NSEvent) { onUserEvent?(.leftMouseDragged); super.mouseDragged(with: event) }
    override func keyDown(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.keyDown); super.keyDown(with: event) }
    // 右键：不给网页（没有「重新载入」「查询」这些菜单项），交给卡片
    override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { nextResponder?.rightMouseUp(with: event) }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

/// 一个沙盒里的网页：配置、导航策略、桥、看门狗。卡片里的画布和自检各用一个
@preconcurrency @MainActor
final class AICanvasSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Mode { case live, check }

    let webView: AICanvasWebView
    let mode: Mode
    private(set) var blockedNavigations = 0
    /// 脚本报错（去重，按先后）：(消息, 行号)
    var errors: [(String, Int)] { inbox.errors }
    /// 被 CSP 拦掉的请求（去重）
    var blocked: [String] { inbox.blocked }
    /// 页面调过的所有 tapkite.act（自检报告用）
    var acts: [String] { inbox.acts }
    private(set) var loaded = false
    private(set) var stopped = false

    /// 用户点过之后的 tapkite.act（还没查 bridge）
    var onAct: ((String) -> Void)?
    /// 页面自己调的（没有用户手势），被拦下
    var onRejectedAct: ((String) -> Void)?
    var onLoaded: (() -> Void)?
    var onHang: (() -> Void)?
    var onTerminated: ((String) -> Void)?
    /// 每次探到主线程活着：内容高度
    var onPing: ((CGFloat) -> Void)?
    /// 内存 / CPU 超限（只在 live 且开了 monitorsResources 时）
    var onResourceLimit: ((String) -> Void)?
    var monitorsResources = false

    private var inbox = AICanvasInbox()
    private let proxy = AICanvasMessageProxy()
    private var initialAllowed = false
    private var initialResponseAllowed = false
    private var watchdog: Timer?
    private var pingID = 0
    private var pingSentAt: CFTimeInterval?
    private var cpuSamples: [(t: CFTimeInterval, cpu: Double)] = []
    private var lastResourceCheck: CFTimeInterval = 0

    init(frame: NSRect, mode: Mode) {
        self.mode = mode
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()          // 每个画布一个新的：没有 cookie、没有存储，也不和别的网页共用进程
        cfg.suppressesIncrementalRendering = false
        cfg.mediaTypesRequiringUserActionForPlayback = .all
        let prefs = cfg.preferences
        prefs.javaScriptCanOpenWindowsAutomatically = false
        prefs.isFraudulentWebsiteWarningEnabled = false   // 不去查安全浏览名单（也是联网）
        prefs.isElementFullscreenEnabled = false
        prefs.isTextInteractionEnabled = false
        // WebRTC 不归 CSP 管（STUN 能把数据带出去）：偏好里关掉（私有开关，没有就靠页面里删构造函数）
        if prefs.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) { prefs.setValue(false, forKey: "peerConnectionEnabled") }
        // 点链接时 WebKit 会在问导航策略之前先连上对方（预连接不过规则表）：关掉；再关 DNS 预取、各种预取（私有开关，没有就靠页面里拦链接点击）
        if prefs.responds(to: NSSelectorFromString("_setDNSPrefetchingEnabled:")) { prefs.setValue(false, forKey: "DNSPrefetchingEnabled") }
        Self.disableFeatures(prefs, ["LinkPreconnect", "LinkPreconnectEarlyHintsEnabled", "LinkPrefetchEnabled", "LinkDNSPrefetchEnabled", "SpeculationRulesPrefetchEnabled"])
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let uc = WKUserContentController()
        if let rules = AICanvasSandbox.ruleList { uc.add(rules) }
        uc.add(proxy, contentWorld: .page, name: "tapkite")
        uc.addUserScript(WKUserScript(source: AICanvasSandbox.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        if mode == .check {
            uc.addUserScript(WKUserScript(source: AICanvasSandbox.checkScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        cfg.userContentController = uc
        webView = AICanvasWebView(frame: frame, configuration: cfg)
        super.init()
        proxy.session = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.allowsLinkPreview = false
        if #available(macOS 13.3, *) { webView.isInspectable = false }
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) { webView.setValue(false, forKey: "drawsBackground") }
        webView.unregisterDraggedTypes()
        // 自检的窗口在屏幕外：不按遮挡判断可见性，动画帧照常跑（私有开关，没有就靠 checkScript 退回定时器）
        if mode == .check, webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
            webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
    }

    /// WebKit 的内部特性开关（私有接口；没有就什么也不做）
    private static let features: [NSObject] = {
        let cls: AnyObject = WKPreferences.self
        let sel = NSSelectorFromString("_features")
        guard cls.responds(to: sel), let list = cls.perform(sel)?.takeUnretainedValue() as? [NSObject] else { return [] }
        return list
    }()

    private static func disableFeatures(_ prefs: WKPreferences, _ keys: Set<String>) {
        let sel = NSSelectorFromString("_setEnabled:forFeature:")
        guard prefs.responds(to: sel), let imp = prefs.method(for: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let set = unsafeBitCast(imp, to: Fn.self)
        for f in features where keys.contains((f.value(forKey: "key") as? String) ?? "") { set(prefs, sel, false, f) }
    }

    /// 加载 Agent 写的 html（规则表没编好时拒绝：宁可不画也不放开网络）
    func load(_ html: String) {
        guard AICanvasSandbox.ruleList != nil else { onTerminated?("沙盒没准备好"); return }
        webView.loadHTMLString(AICanvasSandbox.document(html), baseURL: AICanvasSandbox.baseURL)
    }

    // MARK: 看门狗

    /// 每 0.25 秒用 evaluateJavaScript 探一下；上一次超过 1 秒没回应 = 卡死。live 模式只在看得见时探（看不见时网页可能被系统挂起）
    func startWatchdog() {
        watchdog?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated { if let self { self.tick() } else { t.invalidate() } }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private var visibleForWatchdog: Bool {
        if mode == .check { return true }
        guard let w = webView.window, !webView.isHiddenOrHasHiddenAncestor else { return false }
        return w.occlusionState.contains(.visible)
    }

    private func tick() {
        guard !stopped else { return }
        let now = CACurrentMediaTime()
        guard visibleForWatchdog else { pingSentAt = nil; return }
        if let sent = pingSentAt {
            if now - sent > AICanvasSandbox.hangLimit { hang() }
            return
        }
        pingID += 1
        let id = pingID
        pingSentAt = now
        webView.evaluateJavaScript(AICanvasSandbox.pingScript, in: nil, in: .defaultClient) { [weak self] r in
            guard let self, id == self.pingID else { return }
            self.pingSentAt = nil
            if case .success(let v) = r, let h = (v as? NSNumber)?.doubleValue { self.onPing?(CGFloat(h)) }
        }
        if monitorsResources && now - lastResourceCheck >= 1 { lastResourceCheck = now; checkResources(now) }
    }

    private func hang() {
        guard !stopped else { return }
        stop(kill: true)
        onHang?()
    }

    // MARK: 资源

    private var contentPID: pid_t? {
        guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let pid = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0, pid != getpid() else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, 256) > 0, String(cString: name).contains("WebContent") else { return nil }
        return pid
    }

    private static let timebase: Double = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return Double(tb.numer) / Double(tb.denom) }()

    private func checkResources(_ now: CFTimeInterval) {
        guard let pid = contentPID else { return }
        var info = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
        guard r == 0 else { return }
        if info.ri_phys_footprint > 600 * 1024 * 1024 { stop(kill: true); onResourceLimit?("画布占的内存太多"); return }
        let cpu = Double(info.ri_user_time + info.ri_system_time) * Self.timebase / 1e9
        cpuSamples.append((now, cpu))
        cpuSamples.removeAll { now - $0.t > 8.5 }
        if let first = cpuSamples.first, now - first.t >= 8, (cpu - first.cpu) / (now - first.t) > 0.95 {
            stop(kill: true)
            onResourceLimit?("画布一直占满 CPU")
        }
    }

    /// 停掉：kill = 杀掉网页进程（卡死的进程释放了也会一直空转，只能杀）
    func stop(kill: Bool) {
        guard !stopped else { return }
        stopped = true
        watchdog?.invalidate()
        watchdog = nil
        if kill {
            if webView.responds(to: NSSelectorFromString("_killWebContentProcess")) { webView.perform(NSSelectorFromString("_killWebContentProcess")) }
            if let pid = contentPID { Darwin.kill(pid, SIGKILL) }
        }
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    // MARK: 消息

    func receive(_ m: WKScriptMessage) {
        guard !stopped else { return }
        switch inbox.receive(m.body, live: mode == .live, mainFrame: m.frameInfo.isMainFrame, lastUserEvent: webView.lastUserEvent, now: CACurrentMediaTime()) {
        case .act(let id)?: onAct?(id)
        case .rejectedAct(let id)?: onRejectedAct?(id)
        case .navigation?:
            blockedNavigations += 1
            AICanvasSandbox.blockedNavigationsTotal += 1
        case nil: break
        }
    }

    // MARK: 导航：只放行第一次加载

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if !initialAllowed, action.targetFrame?.isMainFrame == true, action.request.url == AICanvasSandbox.baseURL {
            initialAllowed = true
            decisionHandler(.allow)
            return
        }
        blockedNavigations += 1
        AICanvasSandbox.blockedNavigationsTotal += 1
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if !initialResponseAllowed, response.isForMainFrame, response.response.url == AICanvasSandbox.baseURL {
            initialResponseAllowed = true
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        onLoaded?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !loaded && !stopped { onTerminated?("加载失败") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !loaded && !stopped { onTerminated?("加载失败") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !stopped else { return }
        stop(kill: false)
        onTerminated?("网页进程退出了")
    }

    // MARK: 不给弹窗、新窗口、选文件、摄像头

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        blockedNavigations += 1
        AICanvasSandbox.blockedNavigationsTotal += 1
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) { completionHandler() }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}
