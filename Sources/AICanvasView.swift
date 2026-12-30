// AICanvasView.swift — 卡片里的画布：自检 → 淡入 / 交回去改 / 图没画成；看不见时停掉网页进程（用法见 AICanvasSandbox.swift 开头）
import Cocoa
import WebKit

/// 卡片里的画布：自检进度 → 淡入 / 「图没画成 · 再画一次」（见文件开头）
final class AICanvasView: NSView {
    enum State: Equatable {
        case idle
        case checking       // 自检中（显示进度）
        case waitingFix     // 有问题，交回 Agent 改了，等改好的版本
        case loadingLive    // 自检过了，卡片里的那份在加载
        case shown
        case failed(String)
    }

    private(set) var state: State = .idle { didSet { if state != oldValue { stateChanged(oldValue) } } }
    private(set) var spec: AICanvasSpec
    var width: CGFloat {
        didSet {
            guard width != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
            onHeightChange?()
            // 宽度变了（两列 340 ↔ 380）：网页跟着排，截图过一会儿重拍
            if state == .shown { scheduleStillRefresh(after: 0.5) }
        }
    }
    /// 自检不过时最多交回 Agent 改几轮
    var maxFixRounds = 2
    /// 已经交回去改了几轮
    private(set) var round = 0
    /// 等改好的版本最多等多久（点了「再画一次」之后转圈最多也转这么久）
    var fixTimeout: TimeInterval = 90
    /// 「画布」标签 + ⤢ 浮在画布右上角；false = 外壳自己把 accessory 放进标题那行
    var overlaysAccessory = true { didSet { needsLayout = true } }
    /// 最近一次自检的报告
    private(set) var lastReport: AICanvasReport?
    /// 看不见时（在一摞下面、卡片收成一行、用过的、窗口藏起来）不留网页进程：停掉，换成最后一张截图；
    /// 再看得见时用同一份（检查过的）html 重新载入，不再自检。卡片里的画布打开，单独用的（画廊、放大）不用
    var parksWhenHidden = false { didSet { scheduleParkCheck() } }
    /// 现在是停着的（显示截图，没有网页进程）
    private(set) var parked = false

    var onAct: ((String) -> Void)?
    var onBlockedAct: ((String) -> Void)?
    /// 自检有问题、还有轮数：外壳把 report.reportText(round:of:) 当隐藏消息发给 Agent（可以带上截图），拿到改好的版本后调 load(_:)
    var onNeedsFix: ((AICanvasReport, Int) -> Void)?
    var onShown: (() -> Void)?
    var onFailed: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onEnlarge: (() -> Void)?
    var onHeightChange: (() -> Void)?
    /// 用户在画布里按下 / 拖 / 松开 / 按键（外壳：在操作；按下算看过）
    var onInteract: ((NSEvent.EventType) -> Void)?
    /// 状态变了（标题那行的灰字跟着换）
    var onStateChange: (() -> Void)?

    /// 「画布」小标签 + ⤢（放大）
    let accessory = AICanvasAccessory()

    private let checks: Bool
    private let heightOverride: CGFloat?
    private let checkPanel = AICanvasCheckPanel()
    private let failPanel = AICanvasFailPanel()
    private let liveClip = AICanvasFlipped()
    /// 停着时 / 刚恢复还没载完时盖在上面的截图
    private let stillView = AICanvasStillView()
    private var live: AICanvasSession?
    /// 换新版时还在显示的旧网页（新的载完淡过去再停）
    private var outgoing: AICanvasSession?
    private var started = false
    private var halted = false
    private var generation = 0
    private var fixTimer: Timer?
    private var retryTimer: Timer?
    private var tallPings = 0
    private var parkGen = 0
    private var stillGen = 0
    private var lastStill: CGImage?
    private var windowObservers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// checks = false：不自检直接显示（Agent 已经用预览工具看过 / 放大看 / 这一版已经查过）
    init(spec: AICanvasSpec, width: CGFloat, checks: Bool = true, height: CGFloat? = nil) {
        self.spec = spec
        self.width = width
        self.checks = checks
        heightOverride = height
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height ?? spec.height))
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        liveClip.wantsLayer = true
        liveClip.layer?.cornerRadius = 14
        liveClip.layer?.cornerCurve = .continuous
        liveClip.layer?.masksToBounds = true
        liveClip.layer?.backgroundColor = AICanvasSandbox.background.cgColor
        liveClip.isHidden = true
        stillView.isHidden = true
        liveClip.addSubview(stillView)
        addSubview(checkPanel)
        addSubview(liveClip)
        addSubview(failPanel)
        addSubview(accessory)
        failPanel.isHidden = true
        accessory.onZoom = { [weak self] in self?.onEnlarge?() }
        failPanel.onRetry = { [weak self] in self?.retryPressed() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("画布：" + spec.alt)
        updateAccessory()
        if !checks, let s = AICanvasStills.cached(spec, width) { lastStill = s }
        // 放进来后下一轮开始（外壳可以先设好回调）
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit { windowObservers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// 画布高度（自检、显示时）
    var canvasHeight: CGFloat { heightOverride ?? spec.height }

    /// 给标题那行的灰字
    var statusNote: String? {
        switch state {
        case .checking, .idle: return checks ? "画好了，先自己看一眼" : nil
        case .waitingFix: return "有问题，在改…"
        case .loadingLive, .shown: return nil
        case .failed: return nil
        }
    }

    // MARK: 尺寸

    func height(forWidth w: CGFloat) -> CGFloat {
        if case .failed = state { return failPanel.height(forWidth: w) }
        return canvasHeight
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: height(forWidth: width)) }

    override func layout() {
        super.layout()
        let b = NSRect(x: 0, y: 0, width: bounds.width, height: canvasHeight)
        checkPanel.frame = b
        liveClip.frame = b
        live?.webView.frame = liveClip.bounds
        outgoing?.webView.frame = liveClip.bounds
        stillView.frame = liveClip.bounds
        failPanel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: failPanel.height(forWidth: bounds.width))
        let a = accessory.preferredSize
        if overlaysAccessory {
            accessory.frame = NSRect(x: bounds.width - a.width - 8, y: 8, width: a.width, height: a.height)
        }
    }

    // MARK: 流程

    /// 开始（init 之后会自己调一次；重复调没事）
    func start() {
        guard !started, !halted else { return }
        started = true
        if checks { runCheck(isFix: false) } else { showLive() }
    }

    /// 新版本：在等改好的版本时算下一轮；否则（整张换了 / 点了再画一次之后）从头来
    func load(_ newSpec: AICanvasSpec) {
        guard !halted else { return }
        let isFix = state == .waitingFix
        spec = newSpec
        setAccessibilityLabel("画布：" + newSpec.alt)
        started = true
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        failPanel.busy = false
        tearDownLive()
        if !isFix { round = 0 }
        if checks { runCheck(isFix: isFix) } else { showLive() }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 新版本已经在离屏查过了（checked = true）：不再自检。正显示着 → 旧的留着，新的载完淡过去；停着 → 换掉 html，露出来时再载；
    /// 别的状态（还在自检 / 等改 / 没画成）→ 直接显示新的。checked = false 同 load(_:)
    func load(_ newSpec: AICanvasSpec, checked: Bool) {
        guard checked else { load(newSpec); return }
        guard !halted else { return }
        let wasShown = state == .shown
        spec = newSpec
        setAccessibilityLabel("画布：" + newSpec.alt)
        started = true
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        failPanel.busy = false
        round = 0
        lastStill = AICanvasStills.cached(newSpec, width)
        if wasShown && parked {
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            scheduleParkCheck()
        } else if wasShown && live != nil {
            swapLive()
        } else {
            generation += 1
            tearDownLive()
            showLive()
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 外面判定失败（Agent 没回、出错）
    func fail(_ reason: String) {
        generation += 1
        fixTimer?.invalidate()
        tearDownLive()
        state = .failed(reason)
    }

    /// 停掉一切（卡片关掉、卡片从栏里拿掉时）：之后不会再载入网页
    func stop() {
        halted = true
        generation += 1
        parkGen += 1
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        tearDownLive()
    }

    private func retryPressed() {
        guard case .failed = state, !failPanel.busy else { return }
        failPanel.busy = true
        round = 0
        // Agent 一直没回：别一直转圈，过一会儿又能点
        retryTimer?.invalidate()
        let t = Timer(timeInterval: fixTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.failPanel.busy = false }
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
        onRetry?()
    }

    private var dwell: TimeInterval { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.2 : 0.55 }

    /// 自检：写好了 → 在沙盒里跑一遍 → 看一眼截图 → 都对了 / 交回去改 / 图没画成
    private func runCheck(isFix: Bool) {
        generation += 1
        let gen = generation
        state = .checking
        if !isFix { checkPanel.rows = [] }
        checkPanel.add(.init(.ok, isFix ? "改好了" : "写好了", AICanvasSandbox.describe(spec.html)))
        checkPanel.add(.init(.spin, "在沙盒里跑一遍"))
        let began = CACurrentMediaTime()
        let s = spec
        AICanvasSandbox.check(s, width: width) { [weak self] report in
            guard let self, gen == self.generation else { return }
            self.lastReport = report
            let wait = max(0, self.dwell - (CACurrentMediaTime() - began))
            self.after(wait, gen) { self.showRunResult(report, gen) }
        }
    }

    private func showRunResult(_ r: AICanvasReport, _ gen: Int) {
        let run = r.problems.filter { $0.kind.isRunProblem }
        if let p = run.first {
            checkPanel.replaceLast(.init(.warn, "在沙盒里跑一遍", run.count > 1 ? "\(p.detail) 等 \(run.count) 处" : p.detail))
        } else {
            checkPanel.replaceLast(.init(.ok, "在沙盒里跑一遍", "没报错 · 高 \(Int(r.contentSize.height.rounded()))pt 没超"))
        }
        checkPanel.add(.init(.spin, "看一眼截图"))
        after(dwell, gen) { self.showLookResult(r, gen) }
    }

    private func showLookResult(_ r: AICanvasReport, _ gen: Int) {
        let look = r.problems.filter { !$0.kind.isRunProblem }
        if r.snapshot == nil {
            checkPanel.replaceLast(.init(.warn, "看一眼截图", "没拿到截图"))
        } else if let p = look.first {
            checkPanel.replaceLast(.init(.warn, "看一眼截图", look.count > 1 ? "\(p.detail) 等 \(look.count) 处" : p.detail))
        } else {
            checkPanel.replaceLast(.init(.ok, "看一眼截图", "不是空白 · 字都看得清"))
        }
        if r.ok {
            checkPanel.add(.init(.ok, "都对了", "出图"))
            // 自检的截图就是卡片里会显示的样子：先记下（停着时、飞进「用过的」时画它）
            if let img = r.snapshot { lastStill = img; AICanvasStills.cache(img, spec, width) }
            after(0.25, gen) { self.showLive() }
        } else if round < maxFixRounds {
            round += 1
            checkPanel.add(.init(.warn, "发现 \(r.problems.count) 处问题", "交回去改 · 第 \(round) / \(maxFixRounds) 轮"))
            checkPanel.add(.init(.spin, "等它改好"))
            state = .waitingFix
            fixTimer?.invalidate()
            let t = Timer(timeInterval: fixTimeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state == .waitingFix, gen == self.generation else { return }
                    self.fail("没等到改好的版本")
                }
            }
            RunLoop.main.add(t, forMode: .common)
            fixTimer = t
            onNeedsFix?(r, round)
        } else {
            fail("自己检查了 \(maxFixRounds) 轮还是不对（\(r.problems.first?.detail ?? "")）")
        }
    }

    private func after(_ t: TimeInterval, _ gen: Int, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self, gen == self.generation else { return }
            f()
        }
    }

    /// 新开一个卡片里的网页（同一个沙盒）：看门狗、超高、内存 / CPU 盯着；loaded 时回调
    private func makeLive(_ gen: Int, loaded: @escaping (AICanvasSession) -> Void) -> AICanvasSession {
        let s = AICanvasSession(frame: liveClip.bounds, mode: .live)
        s.monitorsResources = true
        s.onAct = { [weak self] id in
            guard let self else { return }
            if self.spec.bridge[id] != nil { self.onAct?(id) } else { self.onBlockedAct?(id) }
        }
        s.onRejectedAct = { [weak self] id in self?.onBlockedAct?(id) }
        s.onLoaded = { [weak self, weak s] in
            self?.after(0.08, gen) { if let s { loaded(s) } }
        }
        s.onHang = { [weak self, weak s] in if self?.live === s { self?.fail("画布卡住了，已停掉") } }
        s.onTerminated = { [weak self, weak s] why in if self?.live === s { self?.fail("画布没跑起来（\(why)）") } }
        s.onResourceLimit = { [weak self, weak s] why in if self?.live === s { self?.fail(why + "，已停掉") } }
        s.onPing = { [weak self, weak s] h in
            guard let self, self.state == .shown, self.live === s else { return }
            // 显示后内容长得比画布高出一截（一直往里加东西）：停掉
            self.tallPings = h > self.canvasHeight + 24 ? self.tallPings + 1 : 0
            if self.tallPings >= 2 { self.live?.stop(kill: true); self.fail("画布超高了，已停掉") }
        }
        s.webView.onUserEvent = { [weak self] type in self?.userEvent(type) }
        s.webView.frame = liveClip.bounds
        s.webView.autoresizingMask = [.width, .height]
        liveClip.addSubview(s.webView, positioned: .below, relativeTo: stillView)
        s.load(spec.html)
        s.startWatchdog()
        return s
    }

    /// 卡片里的那份：同一个沙盒，载完淡入。卡片里的画布看不见时先不开网页（停着，显示自检的截图），露出来再载
    private func showLive() {
        generation += 1
        let gen = generation
        if parksWhenHidden && !isShowing {
            parked = true
            liveClip.isHidden = false
            liveClip.alphaValue = 1
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            stillView.isHidden = false
            stillView.alphaValue = 1
            state = .shown
            onShown?()
            return
        }
        // 没自检就显示的（这一版查过：重建的卡、用过的点开看）：有上次的截图就先盖着，网页载完再淡过去
        let fromStill = !checks && lastStill != nil
        state = .loadingLive
        if fromStill {
            liveClip.isHidden = false
            liveClip.alphaValue = 1
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            stillView.alphaValue = 1
            stillView.isHidden = false
        }
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            self.live = self.makeLive(gen) { [weak self] _ in self?.reveal(fromStill: fromStill) }
            self.liveClip.isHidden = false
            if !fromStill { self.liveClip.alphaValue = 0 }
        }
    }

    private func reveal(fromStill: Bool = false) {
        guard state == .loadingLive else { return }
        state = .shown
        liveClip.alphaValue = 1
        if fromStill {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                ctx.allowsImplicitAnimation = true
                stillView.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, !self.parked, !self.snapshotting else { return }
                self.stillView.isHidden = true
                self.stillView.alphaValue = 1
            })
            scheduleStillRefresh(after: 0.6)
            onShown?()
            scheduleParkCheck()
            return
        }
        stillView.isHidden = true
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let l = liveClip.layer {
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            var anims: [CAAnimation] = [o]
            if !reduce {
                let t = CABasicAnimation(keyPath: "transform")
                let b = liveClip.bounds
                var m = CATransform3DMakeTranslation(b.width * 0.01, b.height * 0.01, 0)
                m = CATransform3DScale(m, 0.98, 0.98, 1)
                t.fromValue = NSValue(caTransform3D: m)
                t.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anims.append(t)
            }
            let g = CAAnimationGroup()
            g.animations = anims
            g.duration = reduce ? 0.15 : 0.5
            g.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            l.add(g, forKey: "cvIn")
        }
        scheduleStillRefresh(after: 0.6)
        onShown?()
        scheduleParkCheck()
    }

    /// 换新版（已经查过）：旧的网页留着，新的在上面载完淡入，再停掉旧的
    private func swapLive() {
        generation += 1
        let gen = generation
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = live
        live = nil
        tallPings = 0
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            let s = self.makeLive(gen) { [weak self] s in
                guard let self, self.live === s else { return }
                let old = self.outgoing
                self.outgoing = nil
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.3
                    ctx.allowsImplicitAnimation = true
                    s.webView.animator().alphaValue = 1
                }, completionHandler: {
                    old?.stop(kill: false)
                    old?.webView.removeFromSuperview()
                })
                self.scheduleStillRefresh(after: 0.6)
                self.onShown?()
            }
            s.webView.alphaValue = 0
            self.live = s
        }
    }

    private func tearDownLive() {
        live?.stop(kill: false)
        live?.webView.removeFromSuperview()
        live = nil
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = nil
        liveClip.isHidden = true
        stillView.isHidden = true
        parked = false
        tallPings = 0
    }

    private func stateChanged(_ old: State) {
        let failed: Bool = { if case .failed = state { return true } else { return false } }()
        checkPanel.isHidden = failed || state == .shown
        checkPanel.animating = state == .checking || state == .waitingFix || state == .loadingLive
        failPanel.isHidden = !failed
        if case .failed(let why) = state {
            failPanel.reason = why
            failPanel.busy = false
            tearDownLive()
        }
        updateAccessory()
        let oldFailed: Bool = { if case .failed = old { return true } else { return false } }()
        if failed != oldFailed { invalidateIntrinsicContentSize(); needsLayout = true; onHeightChange?() }
        onStateChange?()
        if case .failed(let why) = state { onFailed?(why) }
    }

    private func updateAccessory() {
        accessory.showsZoom = state == .shown
        accessory.isHidden = overlaysAccessory && !(state == .shown || state == .checking || state == .waitingFix || state == .loadingLive)
        needsLayout = true
    }

    // MARK: 用户在画布里

    private func userEvent(_ type: NSEvent.EventType) {
        onInteract?(type)
        // 点过、拖过、按过键：画布的样子可能变了，截图过一会儿重拍
        if type == .leftMouseUp || type == .keyUp || type == .keyDown { scheduleStillRefresh(after: 0.35) }
    }

    // MARK: 截图（飞进「用过的」、停着时用）

    /// 现在画布上的样子（合成在画布底色上）；显示着的时候才有
    var still: CGImage? { state == .shown ? lastStill : nil }

    private var snapshotting = false
    /// 拍静态图（cacheDisplay 画不出网页）之前：把最后一张截图盖在网页上面，「画布」小标签照样在最上面；返回有没有盖
    @discardableResult
    func beginSnapshot() -> Bool {
        guard state == .shown, !parked, live != nil, let img = lastStill else { return false }
        snapshotting = true
        stillView.image = NSImage(cgImage: img, size: liveClip.bounds.size)
        stillView.alphaValue = 1
        stillView.isHidden = false
        return true
    }

    /// 拍完：拿掉盖上的截图
    func endSnapshot() {
        guard snapshotting else { return }
        snapshotting = false
        if !parked { stillView.isHidden = true }
    }

    private func scheduleStillRefresh(after t: TimeInterval) {
        stillGen += 1
        let g = stillGen
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self, g == self.stillGen else { return }
            self.refreshStill()
        }
    }

    /// 给卡片里的网页拍一张（看得见、载完了才拍）
    private func refreshStill() {
        guard state == .shown, !parked, let s = live, s.loaded, !s.stopped, s.webView.window != nil else { return }
        let cfg = WKSnapshotConfiguration()
        cfg.rect = s.webView.bounds
        let spec = self.spec, w = width
        s.webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self, let image, self.spec == spec, let cg = AICanvasStills.composite(image) else { return }
            self.lastStill = cg
            AICanvasStills.cache(cg, spec, w)
        }
    }

    // MARK: 看不见时停掉网页进程

    /// 在显示：在窗口里、窗口显示着、自己和上面都没藏起来
    private var isShowing: Bool {
        guard let w = window, w.isVisible, !isHiddenOrHasHiddenAncestor else { return false }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        if let w = window {
            for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.scheduleParkCheck() })
            }
        }
        scheduleParkCheck()
    }

    override func viewDidHide() { super.viewDidHide(); scheduleParkCheck() }
    override func viewDidUnhide() { super.viewDidUnhide(); scheduleParkCheck() }

    /// 看不见 0.6 秒以上才停（换列、摞里翻页时会先拿下来再放上去）；露出来马上恢复
    private func scheduleParkCheck() {
        guard parksWhenHidden, !halted else { return }
        parkGen += 1
        let g = parkGen
        DispatchQueue.main.asyncAfter(deadline: .now() + (isShowing ? 0 : 0.6)) { [weak self] in
            guard let self, g == self.parkGen else { return }
            self.applyParking()
        }
    }

    private func applyParking() {
        guard parksWhenHidden, !halted, state == .shown else { return }
        if isShowing { if parked { unpark() } } else if !parked && live != nil { park() }
    }

    /// 停：网页进程关掉，盖上最后一张截图（没有截图就是画布底色）
    private func park() {
        generation += 1
        live?.stop(kill: false)
        live?.webView.removeFromSuperview()
        live = nil
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = nil
        parked = true
        stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
        stillView.alphaValue = 1
        stillView.isHidden = false
        liveClip.isHidden = false
        liveClip.alphaValue = 1
    }

    /// 恢复：同一份 html 重新载入（不再自检），载完截图淡出
    private func unpark() {
        generation += 1
        let gen = generation
        parked = false
        stillView.image = stillView.image ?? lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
        stillView.isHidden = false
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            self.live = self.makeLive(gen) { [weak self] s in
                guard let self, self.live === s else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.2
                    ctx.allowsImplicitAnimation = true
                    self.stillView.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.parked else { return }
                    self.stillView.isHidden = true
                    self.stillView.alphaValue = 1
                })
                self.scheduleStillRefresh(after: 0.5)
            }
        }
    }

    // MARK: 放大 / 测试用

    /// 放大看：同一份内容、不再自检，桥照样指回这张卡
    func enlargedCopy(width: CGFloat, height: CGFloat) -> AICanvasView {
        let v = AICanvasView(spec: spec, width: width, checks: false, height: height)
        v.onAct = { [weak self] id in self?.onAct?(id) }
        v.onBlockedAct = { [weak self] id in self?.onBlockedAct?(id) }
        return v
    }

    /// 卡片里正在显示的网页（测试用）
    var liveWebView: AICanvasWebView? { live?.webView }
    /// 卡片里那份取消掉的导航 / 新窗口（测试用）
    var liveBlockedNavigations: Int { live?.blockedNavigations ?? 0 }
    /// 自检进度那几行（测试用）
    var progressLines: [String] { checkPanel.rows.map { $0.title + ($0.detail.map { " · " + $0 } ?? "") } }
    /// 「再画一次」按钮（测试用：模拟按下）
    func pressRetryForTesting() { retryPressed() }
    /// 「再画一次」在转圈（测试用）
    var retryBusy: Bool { failPanel.busy }
}
