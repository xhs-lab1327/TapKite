// AgentShelfItem.swift — 胶囊架上的一块：带字的胶囊 / 圆点 / 「+N」
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

final class AgentShelfItem: AIGlassBlock {
    enum Kind: Equatable { case capsule, dot, more }
    private(set) var kind: Kind
    weak var conv: AgentCardShell?
    weak var shelf: AgentShelf?
    private let icon = NSImageView()
    private let titleText = AgentShellText()
    private let lineText = AgentShellText()
    private let indText = AgentShellText()
    private let plusText = AgentShellText()
    private let badge = AgentShellFlipped()
    private let badgeText = AgentShellText()
    private let check = AgentShellFlipped()
    let ring = AgentStatusRing()
    private(set) var topic = ""
    private(set) var status = AgentShelfStatus(line: "", ind: "")
    private(set) var count = 0
    private(set) var isStale = false
    private(set) var showsMain = false
    private(set) var showsCheck = false
    private var iconKey: String?
    /// 指针停在圆点上：临时展开成带字的胶囊（宽度由胶囊架逐帧排，这里管字、绿勾的淡入淡出）
    private(set) var peeking = false
    /// 现在露着字（带字的胶囊，或指针停着展开的圆点）
    var showsText: Bool { kind == .capsule || peeking }
    /// 指针进出 / 挪动（胶囊架接着：意图延时后再展开 / 收起）
    var onHover: (() -> Void)?
    /// 拖起来了：原位只留一个淡影
    var lifted = false { didSet { updateAlpha() } }
    /// 往右划了多远（跟着手指走、越来越淡）
    var swipeOffset: CGFloat = 0 {
        didSet {
            layer?.setAffineTransform(CGAffineTransform(translationX: swipeOffset, y: 0))
            updateAlpha()
        }
    }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: kind == .capsule ? SM.capsule : SM.dot, height: SM.height))
        radius = 22
        insets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        feather = kind == .capsule ? CGSize(width: 20, height: 12) : CGSize(width: 11, height: 11)
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 7
        icon.layer?.cornerCurve = .continuous
        icon.layer?.masksToBounds = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        contentView.addSubview(icon)
        for t in [titleText, lineText, indText, plusText] { contentView.addSubview(t) }
        check.wantsLayer = true
        check.layer?.backgroundColor = SS.green.cgColor
        check.layer?.cornerRadius = 7
        let ck = AgentShellImage(symbol: "checkmark", size: 7.5, weight: .heavy, color: SS.ink)
        ck.frame = NSRect(x: 0, y: 0, width: 14, height: 14)
        check.addSubview(ck)
        check.isHidden = true
        addSubview(ring)
        addSubview(check)
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.white.cgColor
        badge.layer?.cornerRadius = 7
        badge.layer?.shadowColor = NSColor.black.cgColor
        badge.layer?.shadowOpacity = 0.35
        badge.layer?.shadowRadius = 3
        badge.layer?.shadowOffset = CGSize(width: 0, height: -2)
        badgeText.text = SS.text("主", .systemFont(ofSize: 9, weight: .bold), SS.ink)
        badge.addSubview(badgeText)
        badge.isHidden = true
        addSubview(badge)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // 指针停上去展开：胶囊架的窗口是不激活的面板、应用常驻后台，要 activeAlways 才收得到
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        applyKind(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) && alphaValue > 0.05 ? self : nil
    }

    /// 屏幕上的位置（CG）
    var screenRectCG: CGRect {
        guard let w = window else { return .zero }
        return ScreenGeometry.toCG(w.convertToScreen(convert(bounds, to: nil)))
    }

    func setKind(_ k: Kind) {
        guard k != kind else { return }
        kind = k
        if kind != .dot { peeking = false }
        applyKind(animated: true)
    }

    /// 指针停着展开 / 收起（只有圆点会展开；宽度胶囊架排）
    func setPeek(_ on: Bool, animated: Bool) {
        let on = on && kind == .dot
        guard on != peeking else { return }
        peeking = on
        applyKind(animated: animated, peek: true)
        updateAlpha()
    }

    /// peek：指针停着展开 / 收起 —— 展开时字跟着变宽淡入（260ms），收起时先很快淡掉（200ms ease-out，宽度还在收）；
    /// 减弱动态效果时都是 150ms。换形状（胶囊 ↔ 圆点）照旧 200ms，减弱动态效果时直接换
    private func applyKind(animated: Bool, peek: Bool = false) {
        let txt = showsText
        feather = txt ? CGSize(width: 20, height: 12) : CGSize(width: 11, height: 11)
        let dur: CFTimeInterval = !animated ? 0
            : SS.reduceMotion ? (peek ? AIMotion.reducedFade : 0)
            : peek ? (txt ? AIMotion.switchNormal : AIMotion.collapse) : AIMotion.switchFast
        fade([titleText, lineText, indText], to: txt ? 1 : 0, duration: dur)
        plusText.isHidden = kind != .more
        icon.isHidden = kind == .more
        updateCheck(duration: dur)
        needsLayout = true
    }

    private func fade(_ views: [NSView], to a: CGFloat, duration: CFTimeInterval) {
        guard duration > 0, window != nil else { views.forEach { $0.alphaValue = a }; return }
        views.forEach { _ = AIMotion.layer($0) }      // 图层还没建时动画会悄悄没了
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = AIMotion.easeOut
            for v in views { v.animator().alphaValue = a }
        }
    }

    /// 按对话的状态换字 / 环 / 记号（没变就不动）
    func update(conv c: AgentCardShell, status s: AgentShelfStatus, amber: Bool, force: Bool = false) {
        let key = c.bundleID ?? ""
        if key != iconKey {
            iconKey = key
            if let b = c.bundleID, let img = SS.appIcon(b) {
                icon.image = img
                icon.imageScaling = .scaleProportionallyUpOrDown
                icon.contentTintColor = nil
                icon.layer?.backgroundColor = nil
            } else {
                icon.image = SS.symbol("sparkles", 13, .semibold)
                icon.imageScaling = .scaleNone
                icon.contentTintColor = .controlAccentColor
                icon.layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
            }
            needsLayout = true
        }
        let t = c.topic
        if t != topic || force {
            topic = t
            titleText.text = SS.text(t.isEmpty ? "对话" : t, SS.font(13, .medium), SS.t1)
            setAccessibilityLabel(t.isEmpty ? "对话" : t)
            needsLayout = true
        }
        if s != status || force {
            let changedLine = s.line != status.line && !status.line.isEmpty
            status = s
            lineText.text = SS.text(s.line, SS.font(11.5), SS.t2)
            let tone: NSColor = s.tone == .amber ? SS.amber : s.tone == .green ? SS.green : s.tone == .blue ? SS.rgb(0x6cc4ff) : SS.t2
            indText.text = SS.text(s.ind, .monospacedDigitSystemFont(ofSize: 11, weight: .medium), tone)
            setAccessibilityValue(s.line)
            toolTip = (t.isEmpty ? "对话" : t) + " · " + s.line
            if changedLine && showsText && !SS.reduceMotion {
                // 这一步换了：新的字从下面滚上来
                lineText.wantsLayer = true
                let tr = CATransition()
                tr.type = .push
                tr.subtype = .fromTop       // 翻转的图层：从下面上来
                tr.duration = AIMotion.switchNormal
                tr.timingFunction = AIMotion.easeOut
                AIMotion.layer(lineText)?.add(tr, forKey: "tick")
            }
            needsLayout = true
        }
        let r: AgentStatusRing.Ring = amber ? .amber : (c.isWorking ? .run : .none)
        ring.ring = r
        if force { ring.update() }
        ring.dashed = c.stale
        if c.stale != isStale { isStale = c.stale; updateAlpha() }
        if c.isMain != showsMain { showsMain = c.isMain; badge.isHidden = !showsMain; needsLayout = true }
        let ck = r == .none && s.tone == .green
        if ck != showsCheck { showsCheck = ck; updateCheck() }
    }

    /// 「+N」：还有几个、里面有没有琥珀的
    func setMore(_ n: Int, amber: Bool) {
        if n != count {
            count = n
            setAccessibilityLabel("还有 \(n) 个对话")
            toolTip = "还有 \(n) 个，点开任务面板"
            needsLayout = true
        }
        plusText.text = SS.text("+\(n)", SS.font(12.5, .semibold), amber ? SS.amber : SS.t1)
        ring.ring = amber ? .amber : .none
    }

    /// 右下角绿勾：圆点才有；指针停着展开时淡掉（右边是「✓」那行字）
    private func updateCheck(duration: CFTimeInterval = 0) {
        check.isHidden = !(showsCheck && kind == .dot)
        fade([check], to: peeking ? 0 : 1, duration: check.isHidden ? 0 : duration)
    }
    /// 绿勾露着（测试用）
    var checkShown: Bool { !check.isHidden && check.alphaValue > 0.5 }
    /// 字露着（测试用：主题那行的不透明度）
    var textAlpha: CGFloat { titleText.alphaValue }

    private func updateAlpha() {
        // 变淡的：指针停上去时亮一点（稿里 .cap.stale:hover）
        var a: CGFloat = lifted ? 0.25 : isStale ? (peeking ? 0.9 : 0.5) : 1
        if swipeOffset > 0 { a = min(a, max(0.15, 1 - swipeOffset / 140)) }
        alphaValue = a
    }

    override func layoutContent() {
        let b = contentView.bounds
        let h = b.height
        // 圆点（44 宽）居中正好也是 10：展开 / 收起的半路图标贴着左边跟着走，不跳
        icon.frame = NSRect(x: min(10, floor((b.width - 24) / 2)), y: floor((h - 24) / 2), width: 24, height: 24)
        // macOS 应用图标四周有透明边：画大一点
        if icon.imageScaling == .scaleProportionallyUpOrDown { icon.frame = icon.frame.insetBy(dx: -2.5, dy: -2.5) }
        let ps = plusText.naturalSize
        plusText.frame = NSRect(x: floor((b.width - ps.width) / 2), y: floor((h - ps.height) / 2), width: ps.width, height: ps.height)
        // 胶囊：图标 · 主题 / 这一步 · 记号（圆点、展开收起的半路照样排在胶囊的宽度里，跟着左边走、被圆角裁掉：
        // 往左展开时字像从右边抽出来，不会半路换行 / 换省略号）
        let W = SM.capsule
        let isz = indText.naturalSize
        let ix = W - 14 - isz.width
        indText.frame = NSRect(x: ix, y: floor((h - isz.height) / 2), width: isz.width, height: isz.height)
        let lx: CGFloat = 44
        let lw = max(0, (isz.width > 0 ? ix - 10 : W - 14) - lx)
        let ts = titleText.size(lw), ls = lineText.size(lw)
        let total = ts.height + ls.height
        let y0 = floor((h - total) / 2)
        titleText.frame = NSRect(x: lx, y: y0, width: ts.width, height: ts.height)
        lineText.frame = NSRect(x: lx, y: y0 + ts.height, width: ls.width, height: ls.height)
    }

    override func layout() {
        super.layout()
        ring.frame = bounds
        ring.radius = 22
        check.frame = NSRect(x: bounds.width - 13, y: bounds.height - 13, width: 14, height: 14)
        let bs = badgeText.naturalSize
        badge.frame = NSRect(x: -4, y: -6, width: bs.width + 8, height: 14)
        badgeText.frame = NSRect(x: 4, y: floor((14 - bs.height) / 2), width: bs.width, height: bs.height)
    }

    // MARK: 按、拖、划（鼠标；全屏层转来的触摸走 AgentShelf.touchDrag*）

    private func cg(_ e: NSEvent) -> CGPoint {
        guard let w = window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: e.locationInWindow))
    }
    override func mouseDown(with event: NSEvent) { shelf?.drag.pressBegan(self, at: cg(event), touch: false) }
    override func mouseDragged(with event: NSEvent) { shelf?.drag.pressMoved(to: cg(event)) }
    override func mouseUp(with event: NSEvent) { shelf?.drag.pressEnded(at: cg(event)) }
    override func accessibilityPerformPress() -> Bool { shelf?.tap(self); return shelf != nil }
    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseExited(with event: NSEvent) { onHover?() }
    override func mouseMoved(with event: NSEvent) { onHover?() }

    // MARK: 动效

    /// 落地 / 被点到：弹一下
    func land() {
        guard let l = layer, !SS.reduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 1.14
        a.toValue = 1
        a.stiffness = 260
        a.damping = 16
        a.duration = a.settlingDuration
        l.add(a, forKey: "land")
    }

    /// 在圆点上闪一下（另一张开着时这张要你看）
    func pop() {
        guard let l = layer, !SS.reduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.scale")
        a.fromValue = 1.25
        a.toValue = 1
        a.stiffness = 300
        a.damping = 12
        a.duration = a.settlingDuration
        l.add(a, forKey: "pop")
    }

    /// 划走：往右滑出去、淡掉
    func swipeAway(_ done: @escaping () -> Void) {
        guard !SS.reduceMotion, let l = layer else { alphaValue = 0; done(); return }
        let t = CABasicAnimation(keyPath: "transform.translation.x")
        t.fromValue = swipeOffset
        t.toValue = 220
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = alphaValue
        o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [t, o]
        g.duration = 0.24
        g.timingFunction = AIMotion.easeIn
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        l.add(g, forKey: "swipe")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
            self?.alphaValue = 0
            self?.layer?.removeAnimation(forKey: "swipe")
            done()
        }
    }
}

private var targetFrameKey = 0
extension AgentShelfItem {
    /// 排到的位置（窗口里；动画还在走时 frame 是中间值）
    var targetFrame: NSRect? {
        get { objc_getAssociatedObject(self, &targetFrameKey) as? NSRect }
        set { objc_setAssociatedObject(self, &targetFrameKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 新出现：从小放大、淡入
    func appearPop() {
        guard let l = layer else { return }
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = 1
        let s = CASpringAnimation(keyPath: "transform.scale")
        s.fromValue = 0.6
        s.toValue = 1
        s.stiffness = 260
        s.damping = 18
        let g = CAAnimationGroup()
        g.animations = [o, s]
        g.duration = AIMotion.appear
        l.add(g, forKey: "appear")
    }
}
