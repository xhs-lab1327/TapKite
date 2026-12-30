// AgentShelfPanel.swift — 任务面板的窗口和里面的行（开关、列哪些由 AgentShelfPanelHost 管）
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics
fileprivate typealias SS = AgentShellStyle

final class AgentTaskPanel {
    struct Row: Equatable {
        enum Kind: Equatable { case active, archived, starred, recent }
        var kind: Kind
        var key: ObjectIdentifier?
        var index: Int
        var title: String
        var sub: String
        var bundleID: String?
        var ring: AgentStatusRing.Ring
        var running: Bool
    }

    let window = AnswerWindow(clear: true)
    let block = AIGlassBlock()
    private let root = AgentShellFlipped()
    private let scroll = NSScrollView()
    private let doc = AgentShellFlipped()
    private(set) var isOpen = false
    private(set) var rows: (active: [Row], archived: [Row], starred: [Row], recent: [Row]) = ([], [], [], [])
    private var views: [NSView] = []
    private var rowViews: [AgentTaskRowView] = []
    private var place: (right: CGFloat, top: CGFloat, maxHeight: CGFloat) = (0, 0, 400)
    /// 窗口排到哪（CG）
    private(set) var frameCG: CGRect = .zero
    var onRow: ((ObjectIdentifier) -> Void)?
    var onStop: ((ObjectIdentifier) -> Void)?
    var onClose: ((ObjectIdentifier) -> Void)?
    var onRestore: ((ObjectIdentifier) -> Void)?
    var onReopen: ((Int) -> Void)?
    var onStarred: ((Int) -> Void)?
    private static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)

    init() {
        root.wantsLayer = true
        window.contentView = root
        window.contentHit = { [weak self] p in self.map { $0.isOpen && $0.blockRectCG.contains(p) } ?? false }
        block.insets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        block.feather = CGSize(width: 28, height: 22)
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .automatic
        scroll.documentView = doc
        block.contentView.addSubview(scroll)
        root.addSubview(block)
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
        block.setAccessibilityElement(true)
        block.setAccessibilityRole(.group)
        block.setAccessibilityLabel("AI 任务")
    }

    var blockRectCG: CGRect {
        guard isOpen else { return .zero }
        return ScreenGeometry.toCG(window.convertToScreen(block.convert(block.bounds, to: nil)))
    }

    func update(active: [Row], archived: [Row], starred: [Row] = [], recent: [Row]) {
        guard active != rows.active || archived != rows.archived || starred != rows.starred || recent != rows.recent else { return }
        // 只是小字变了（用了多久、这一步）：原地换字，不重建（正按着的那一行不会丢）
        func shape(_ r: Row) -> String { "\(r.kind)|\(r.key.map { "\($0.hashValue)" } ?? "-")|\(r.index)|\(r.title)|\(r.running)" }
        let all = active + archived + starred + recent
        let same = (active + archived + starred + recent).map(shape) == (rows.active + rows.archived + rows.starred + rows.recent).map(shape)
            && (active.count, archived.count, starred.count) == (rows.active.count, rows.archived.count, rows.starred.count)
        rows = (active, archived, starred, recent)
        if same && rowViews.count == all.count {
            for (v, r) in zip(rowViews, all) { v.set(r); v.needsLayout = true }
            return
        }
        rebuild()
        if isOpen { relayout() }
    }

    func open(right: CGFloat, top: CGFloat, maxHeight: CGFloat) {
        place = (right, top, maxHeight)
        relayout()
        isOpen = true
        window.alphaValue = 0
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "任务面板")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = SS.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.isOpen, self.window.alphaValue < 1 else { return }
            self.window.alphaValue = 1
        }
        if !SS.reduceMotion, let l = block.layer {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.94
            a.toValue = 1
            a.stiffness = 300
            a.damping = 22
            a.duration = a.settlingDuration
            l.add(a, forKey: "pop")
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = SS.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isOpen else { return }
            self.window.orderOut(nil)
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.window.orderOut(nil)
        }
    }

    private func rebuild() {
        views.forEach { $0.removeFromSuperview() }
        views = []
        rowViews = []
        let head = AgentShellText(SS.text("AI 任务", SS.font(14, .semibold), SS.t1))
        let count = AgentShellText(SS.text("\(rows.active.count) 个", SS.font(12), SS.t3))
        let hv = AgentShellFlipped()
        hv.addSubview(head)
        hv.addSubview(count)
        let hs = head.naturalSize, cs = count.naturalSize
        head.frame = NSRect(x: 10, y: 8, width: hs.width, height: hs.height)
        count.frame = NSRect(x: 10 + hs.width + 8, y: 8 + hs.height - cs.height - 1, width: cs.width, height: cs.height)
        hv.frame.size.height = 34
        views.append(hv)
        for r in rows.active { views.append(makeRow(r)) }
        if !rows.archived.isEmpty {
            views.append(section("已归档 · \(rows.archived.count)", right: "点一下放回右上角"))
            for r in rows.archived { views.append(makeRow(r)) }
        }
        if !rows.starred.isEmpty {
            views.append(section("星标 · \(rows.starred.count)", right: "点一下接着聊"))
            for r in rows.starred { views.append(makeRow(r)) }
        }
        if !rows.recent.isEmpty {
            views.append(section("最近", right: nil))
            for r in rows.recent { views.append(makeRow(r)) }
        }
        for v in views { doc.addSubview(v) }
    }

    private func section(_ t: String, right: String?) -> NSView {
        let v = AgentShellFlipped()
        let l = AgentShellText(SS.text(t, SS.font(11.5), SS.t3))
        v.addSubview(l)
        let s = l.naturalSize
        l.frame = NSRect(x: 10, y: 10, width: s.width, height: s.height)
        if let right {
            let r = AgentShellText(SS.text(right, SS.font(11), SS.t3))
            r.alphaValue = 0.8
            v.addSubview(r)
            r.identifier = NSUserInterfaceItemIdentifier("right")
        }
        v.frame.size.height = 28
        return v
    }

    private func makeRow(_ r: Row) -> NSView {
        let label: String
        switch r.kind {
        case .active: label = r.title
        case .archived: label = "放回：" + r.title
        case .starred: label = "接着聊：" + r.title
        case .recent: label = "重新打开：" + r.title
        }
        let row = AgentTaskRowView(label: label)
        row.layer?.cornerRadius = 14
        row.set(r)
        switch r.kind {
        case .active:
            if let k = r.key {
                row.onPress = { [weak self] in self?.onRow?(k) }
                row.trailing.onPress = { [weak self] in r.running ? self?.onStop?(k) : self?.onClose?(k) }
            }
        case .archived:
            if let k = r.key { row.onPress = { [weak self] in self?.onRestore?(k) } }
        case .starred:
            let i = r.index
            row.onPress = { [weak self] in self?.onStarred?(i) }
        case .recent:
            let i = r.index
            row.onPress = { [weak self] in self?.onReopen?(i) }
        }
        row.alphaValue = r.kind == .active ? 1 : r.kind == .starred ? 0.8 : r.kind == .archived ? 0.62 : 0.6
        row.frame.size.height = 48
        rowViews.append(row)
        return row
    }

    private func relayout() {
        let W = SM.panelWidth
        let inner = W - 16
        var y: CGFloat = 0
        for v in views {
            let h = v.frame.height
            v.frame = NSRect(x: 0, y: y, width: inner, height: h)
            if let r = v.subviews.first(where: { $0.identifier?.rawValue == "right" }) as? AgentShellText {
                let s = r.naturalSize
                r.frame = NSRect(x: inner - 10 - s.width, y: 11, width: s.width, height: s.height)
            }
            y += h
        }
        let content = y
        let maxInner = max(120, place.maxHeight - 16)
        let ih = min(content, maxInner)
        let bh = ih + 16
        let m = Self.margin
        frameCG = CGRect(x: place.right - W - m.left, y: place.top - m.top, width: W + m.left + m.right, height: bh + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        block.frame = NSRect(x: m.left, y: m.top, width: W, height: bh)
        block.layoutSubtreeIfNeeded()
        scroll.frame = block.contentView.bounds
        doc.frame = NSRect(x: 0, y: 0, width: inner, height: max(content, ih))
        window.refreshShadow()
    }
}

/// 任务面板里的一行：图标（带状态环）· 主题 / 小字 · 停止 / 关闭
fileprivate final class AgentTaskRowView: AgentShellTap {
    private let iconBox = AgentShellFlipped()
    private let icon = AgentShellImage()
    private let ring = AgentStatusRing()
    private let title = AgentShellText()
    private let sub = AgentShellText()
    let trailing = AgentShellTap(label: nil)
    private let trailingIcon = AgentShellImage(symbol: "xmark", size: 11, weight: .semibold, color: AgentShellStyle.t2)

    override init(label: String?) {
        super.init(label: label)
        iconBox.wantsLayer = true
        iconBox.layer?.backgroundColor = SS.rgb(0x1c1c1f).cgColor
        iconBox.layer?.cornerRadius = 17
        icon.wantsLayer = true
        icon.layer?.cornerRadius = 6
        icon.layer?.masksToBounds = true
        iconBox.addSubview(icon)
        iconBox.addSubview(ring)
        addSubview(iconBox)
        addSubview(title)
        addSubview(sub)
        trailing.layer?.cornerRadius = 13
        trailing.addSubview(trailingIcon)
        addSubview(trailing)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard frame.contains(point) else { return nil }
        let p = convert(point, from: superview)
        if !trailing.isHidden, trailing.frame.contains(p) { return trailing }
        return self
    }

    func set(_ r: AgentTaskPanel.Row) {
        if let b = r.bundleID, let img = SS.appIcon(b) { icon.image = img; icon.imageScaling = .scaleProportionallyUpOrDown }
        else { icon.image = SS.symbol("sparkles", 12, .semibold); icon.contentTintColor = .controlAccentColor; icon.imageScaling = .scaleNone }
        ring.ring = r.ring
        title.text = SS.text(r.title.isEmpty ? "对话" : r.title, SS.font(13, .medium), SS.t1)
        sub.text = SS.text(r.sub, SS.font(11.5), SS.t3)
        setAccessibilityValue(r.sub)
        trailing.isHidden = r.kind != .active
        if r.kind == .active {
            trailingIcon.image = SS.symbol(r.running ? "stop.fill" : "xmark", r.running ? 10 : 11, .semibold)
            trailing.setAccessibilityElement(true)
            trailing.setAccessibilityRole(.button)
            trailing.setAccessibilityLabel((r.running ? "停止：" : "关闭：") + r.title)
            trailing.toolTip = r.running ? "停止" : "关闭"
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconBox.frame = NSRect(x: 8, y: floor((h - 34) / 2), width: 34, height: 34)
        icon.frame = NSRect(x: 5, y: 5, width: 24, height: 24)
        if icon.imageScaling == .scaleProportionallyUpOrDown { icon.frame = icon.frame.insetBy(dx: -2, dy: -2) }
        ring.frame = iconBox.bounds
        let tw: CGFloat = trailing.isHidden ? 0 : 26 + 6
        trailing.frame = NSRect(x: bounds.width - 6 - 26, y: floor((h - 26) / 2), width: 26, height: 26)
        trailingIcon.frame = trailing.bounds
        let x: CGFloat = 8 + 34 + 10
        let w = max(0, bounds.width - x - 6 - tw)
        let ts = title.size(w), ss = sub.size(w)
        let y0 = floor((h - ts.height - ss.height) / 2)
        title.frame = NSRect(x: x, y: y0, width: ts.width, height: ts.height)
        sub.frame = NSRect(x: x, y: y0 + ts.height, width: ss.width, height: ss.height)
    }
}
