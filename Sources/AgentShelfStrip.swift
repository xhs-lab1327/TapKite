// AgentShelfStrip.swift — 一块屏幕的胶囊架（一个透明窗口，横跨屏幕顶上；胶囊 / 圆点从右往左排）
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics

final class AgentShelfStrip {
    struct Entry {
        var kind: AgentShelfItem.Kind
        var conv: AgentCardShell?
        var count = 0
        var amber = false
    }

    let display: CGDirectDisplayID
    let window = AnswerWindow(clear: true)
    weak var shelf: AgentShelf? { didSet { more.shelf = shelf } }
    private let root = AgentShellFlipped()
    private var items: [ObjectIdentifier: AgentShelfItem] = [:]
    private let more = AgentShelfItem(kind: .more)
    private var moreConvs: [AgentCardShell] = []
    private var hidden: Set<ObjectIdentifier> = []
    /// 每个藏着的是什么时候开始藏的（兜底用，见 healHidden）
    private var hiddenSince: [ObjectIdentifier: CFTimeInterval] = [:]

    /// 兜底：藏着等飞行落地的胶囊 / 圆点，正常不到 1 秒就露出来。过了 3 秒还藏着（落地的回调没来、半路换了屏幕、
    /// 被别的动画打断…）就直接露出来 —— 不然它一直是透明的，右上角看着是空的，对话像丢了一样。记一行日志好查是哪条路漏的
    func healHidden() {
        guard !hidden.isEmpty else { return }
        let now = CACurrentMediaTime()
        for k in hidden {
            guard let since = hiddenSince[k] else { hiddenSince[k] = now; continue }
            guard now - since > 3, let it = items[k] else { continue }
            Log.info("AI 卡片：右上角「\(it.conv?.topic.prefix(20) ?? "")」藏了 \(String(format: "%.1f", now - since)) 秒还没露出来（动画中=\(it.conv?.animBusy ?? false)，透明度 \(it.alphaValue)）→ 直接露出来")
            it.conv?.animBusy = false
            show(it, fade: true)
        }
        hiddenSince = hiddenSince.filter { hidden.contains($0.key) }
    }
    private(set) var orderKeys: [ObjectIdentifier] = []
    /// 这条上收着的全部（含收进「+N」的），排好的顺序：变了就重排
    var sortedKeys: [ObjectIdentifier] = []
    private(set) var entries: [Entry] = []
    private(set) var lastRight: CGFloat = 0
    /// 窗口排到哪（CG；锁屏时窗口服务器不挪窗口，按这个算）
    private(set) var frameCG: CGRect = .zero

    init(display: CGDirectDisplayID) {
        self.display = display
        root.wantsLayer = true
        window.contentView = root
        // 这条窗口和屏幕一样宽、贴着菜单栏下沿，只有胶囊 / 圆点点得中：别处是各窗口的标题栏，指针长按照常认成下面那个窗口
        window.contentHit = { [weak self] p in self?.item(at: p) != nil }
        // 三指滑动有手指落在胶囊上时，并入全屏层那组触摸一起识别（见 TouchHub）
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    /// 排着的胶囊 / 圆点（不含「+N」）
    var liveItems: [AgentShelfItem] { entries.compactMap { e in e.conv.flatMap { items[ObjectIdentifier($0)] } } }
    /// 看得见的所有块（测试用：从右往左）
    var shownItems: [AgentShelfItem] { entries.compactMap { e in e.kind == .more ? more : e.conv.flatMap { items[ObjectIdentifier($0)] } } }
    var moreItem: AgentShelfItem? { entries.contains { $0.kind == .more } ? more : nil }

    func contains(_ it: AgentShelfItem) -> Bool { it === more || items.values.contains { $0 === it } }

    func item(for c: AgentCardShell) -> AgentShelfItem? {
        let k = ObjectIdentifier(c)
        guard entries.contains(where: { $0.conv.map(ObjectIdentifier.init) == k }) else { return nil }
        return items[k]
    }

    /// 某块排到的位置（CG；动画还在走时按终点算）
    func rectCG(of it: AgentShelfItem) -> CGRect {
        guard let w = it.targetFrame else { return it.screenRectCG }
        return CGRect(x: frameCG.minX + w.minX, y: frameCG.minY + w.minY, width: w.width, height: w.height)
    }

    func item(at p: CGPoint) -> AgentShelfItem? {
        guard window.isVisible, frameCG.contains(p) else { return nil }
        for it in shownItems where it.alphaValue > 0.1 && !it.isHidden {
            if rectCG(of: it).contains(p) { return it }
        }
        return nil
    }

    /// 排一遍：right = 最右边那块的右边（CG）；hiding 里的先不露出来（等飞过来的胶囊落地）
    func apply(_ list: [Entry], right: CGFloat, vis: CGRect, hiding: Set<ObjectIdentifier>, animated: Bool) {
        let anim = animated && !AgentShellStyle.reduceMotion && window.isVisible
        entries = list
        lastRight = right
        orderKeys = list.compactMap { $0.kind == .more ? nil : $0.conv.map(ObjectIdentifier.init) }
        // 只记有自己位置的（挤进「+N」的不记，不然以后排出来会一直藏着）
        hidden.formUnion(hiding.intersection(orderKeys))
        hidden.formIntersection(orderKeys)
        let nowH = CACurrentMediaTime()
        for k in hidden where hiddenSince[k] == nil { hiddenSince[k] = nowH }
        hiddenSince = hiddenSince.filter { hidden.contains($0.key) }
        if list.isEmpty {
            for (_, it) in items { it.removeFromSuperview() }
            items.removeAll()
            more.removeFromSuperview()
            stopMoves()
            clearHover()
            window.orderOut(nil)
            return
        }
        // 指针停着展开的那个不再是能展开的圆点了（成了胶囊 / 展开了 / 关了 / 等着落地）：不算了
        if let k = peekKey, hidden.contains(k) || !list.contains(where: { $0.kind == .dot && $0.conv.map(ObjectIdentifier.init) == k }) {
            peekKey = nil
            cancelIntent()
        }
        let m = SM.margin
        frameCG = CGRect(x: vis.minX - m.left, y: vis.minY + SM.top - m.top, width: vis.width + m.left + m.right, height: SM.height + m.top + m.bottom)
        let ns = ScreenGeometry.toNS(frameCG)
        if window.frame != ns { window.setFrame(ns, display: false) }
        root.frame = NSRect(origin: .zero, size: ns.size)
        var x = right - frameCG.minX
        var keep: Set<ObjectIdentifier> = []
        for e in list {
            let w = width(of: e)
            x -= w
            let f = NSRect(x: x, y: m.top, width: w, height: SM.height)
            x -= SM.gap
            let it: AgentShelfItem
            var fresh = false
            if e.kind == .more {
                it = more
                it.setMore(e.count, amber: e.amber)
                moreConvs = []
            } else if let c = e.conv {
                let k = ObjectIdentifier(c)
                keep.insert(k)
                if let old = items[k] { it = old } else {
                    it = AgentShelfItem(kind: e.kind)
                    it.shelf = shelf
                    it.onHover = { [weak self] in self?.hoverChanged(fromEvent: true) }
                    items[k] = it
                    fresh = true
                }
                it.conv = c
                it.setKind(e.kind)
                it.setPeek(k == peekKey, animated: anim)
            } else { continue }
            if it.superview !== root { root.addSubview(it); fresh = true }
            it.targetFrame = f
            let hide = e.conv.map { hidden.contains(ObjectIdentifier($0)) } ?? false
            if fresh || !anim {
                place(it, at: f)
                if hide { it.alphaValue = 0 }
                else if fresh && anim { it.appearPop() }
            } else {
                move(it, to: f, duration: AIMotion.morph, curve: AIMotion.soft)
            }
            if hide { it.alphaValue = 0 }
        }
        if !list.contains(where: { $0.kind == .more }), more.superview != nil { fadeOut(more) }
        for (k, it) in items where !keep.contains(k) {
            items[k] = nil
            hidden.remove(k)
            fadeOut(it)
        }
        if !window.isVisible { window.orderFrontRegardless() }
        SpaceGuard.ensureVisible(window, "右上角的胶囊架")
        window.refreshShadow(settle: anim ? 0.5 : 0)
    }

    /// 等飞过来的胶囊落地：露出来
    func show(_ it: AgentShelfItem, fade: Bool) {
        if let c = it.conv { hidden.remove(ObjectIdentifier(c)) }
        it.lifted = false
        it.swipeOffset = 0
        let target: CGFloat = it.conv?.stale == true ? 0.5 : 1
        if fade {
            // 减弱动态效果时也是 150ms 淡入
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.reducedFade
                it.animator().alphaValue = target
            }
        } else {
            it.alphaValue = target
        }
        window.refreshShadow(settle: 0.3)
    }

    /// 「+N」里有没有琥珀的（每次刷新看一眼）
    func refreshMore(_ anyAmber: ([AgentCardShell]) -> Bool) {
        guard let e = entries.first(where: { $0.kind == .more }) else { return }
        let hiddenConvs = (shelf?.shelved ?? []).filter { c in c.shelfDisplay == display && !orderKeys.contains(ObjectIdentifier(c)) }
        more.setMore(e.count, amber: anyAmber(hiddenConvs))
    }

    // MARK: 挪动：逐帧排（宽度、位置一起变；块里的圆角、描边、字每帧跟着重排，不会先跳到终点再裁）

    private struct Move {
        let item: AgentShelfItem
        let from: NSRect
        let to: NSRect
        let start: CFTimeInterval
        let duration: CFTimeInterval
        let curve: AgentShelfCurve
    }
    private var moves: [ObjectIdentifier: Move] = [:]
    private var moveTimer: Timer?
    /// 还有块在挪（测试用）
    var isMoving: Bool { !moves.isEmpty }

    /// 从现在画着的位置挪到 f（半路换了终点就从半路接着挪，不跳）
    private func move(_ it: AgentShelfItem, to f: NSRect, duration: CFTimeInterval, curve: CAMediaTimingFunction) {
        let k = ObjectIdentifier(it)
        if let m = moves[k], m.to == f { return }
        guard moves[k] != nil || it.frame != f else { return }
        moves[k] = Move(item: it, from: it.frame, to: f, start: CACurrentMediaTime(), duration: max(0.016, duration), curve: AgentShelfCurve(curve))
        guard moveTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.stepMoves() }
        RunLoop.main.add(t, forMode: .common)
        moveTimer = t
    }

    /// 直接放到 f（不动画；正在挪的停下）
    private func place(_ it: AgentShelfItem, at f: NSRect) {
        moves[ObjectIdentifier(it)] = nil
        if it.frame != f { it.frame = f }
    }

    private func stepMoves() {
        let now = CACurrentMediaTime()
        for (k, m) in moves {
            let p = (now - m.start) / m.duration
            guard p < 1 else {
                m.item.frame = m.to
                moves[k] = nil
                continue
            }
            let e = CGFloat(m.curve.value(p))
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
            m.item.frame = NSRect(x: mix(m.from.minX, m.to.minX), y: mix(m.from.minY, m.to.minY),
                                  width: max(0, mix(m.from.width, m.to.width)), height: max(0, mix(m.from.height, m.to.height)))
        }
        // 窗口服务器按内容算阴影：形状变了要重算
        window.refreshShadow()
        if moves.isEmpty { stopMoves() }
    }

    private func stopMoves() {
        for m in moves.values { m.item.frame = m.to }
        moves.removeAll()
        moveTimer?.invalidate()
        moveTimer = nil
    }

    // MARK: 指针停在圆点上：展开成带字的胶囊

    /// 指针停着展开的那个对话
    private(set) var peekKey: ObjectIdentifier?
    /// 在等意图延时的那一下（want = nil：等着收回）
    private var intent: (want: ObjectIdentifier?, timer: Timer)?
    /// 展开着（或在等）的时候每 0.1 秒看一眼指针：出了窗口没收到「离开」、指针被触摸藏起来、块被挪走了都能收回
    private var hoverPoll: Timer?
    private var lastPointer: CGPoint?

    /// 指针停着展开的那块（测试用）
    var peekedItem: AgentShelfItem? { peekKey.flatMap { items[$0] } }

    /// 一块占多宽：带字的胶囊、指针停着展开的圆点 248，其余 44
    private func width(of e: Entry) -> CGFloat {
        if e.kind == .capsule { return SM.capsule }
        if e.kind == .dot, let c = e.conv, ObjectIdentifier(c) == peekKey { return SM.capsule }
        return SM.dot
    }

    /// 指针下面能展开的圆点（按现在画着的位置，不按终点：你看到的是哪块就是哪块）
    private func peekable(at p: CGPoint?) -> ObjectIdentifier? {
        guard let p, window.isVisible, frameCG.contains(p) else { return nil }
        for e in entries where e.kind == .dot {
            guard let c = e.conv, !c.isClosing, c.dock == .shelf else { continue }
            let k = ObjectIdentifier(c)
            guard !hidden.contains(k), let it = items[k], it.superview === root, !it.isHidden, it.alphaValue > 0.1, !it.lifted, it.swipeOffset == 0 else { continue }
            let f = it.frame
            if CGRect(x: frameCG.minX + f.minX, y: frameCG.minY + f.minY, width: f.width, height: f.height).contains(p) { return k }
        }
        return nil
    }

    /// 指针进出 / 挪动（块上的跟踪区转来，fromEvent）或定时看一眼：过了意图延时还停在同一个上才换。
    /// 指针没动（圆点自己挪到了指针下面）不展开新的，只收
    func hoverChanged(fromEvent: Bool) {
        guard let shelf, shelf.enabled else { clearHover(); return }
        if shelf.isPressing { cancelIntent(); return }
        let p = AgentShelf.pointer()
        let moved = fromEvent && p != lastPointer
        if fromEvent { lastPointer = p }
        var want = peekable(at: p)
        if !moved, want != peekKey, !(intent.map { $0.want == want } ?? false) { want = nil }
        if want == peekKey { cancelIntent(); return }
        if let i = intent, i.want == want { return }
        cancelIntent()
        let t = Timer(timeInterval: want == nil ? shelf.timing.hoverLeave : shelf.timing.hoverIntent, repeats: false) { [weak self] _ in self?.commitHover() }
        RunLoop.main.add(t, forMode: .common)
        intent = (want, t)
        ensureHoverPoll()
    }

    private func commitHover() {
        guard let i = intent else { return }
        intent = nil
        guard let shelf, shelf.enabled, !shelf.isPressing else { return }
        let now = peekable(at: AgentShelf.pointer())
        if i.want == nil, now != nil, now == peekKey { return }        // 又回到展开着的那个上了
        if let w = i.want, now != w { hoverChanged(fromEvent: false); return }     // 等的这一会儿挪走了
        setPeek(i.want)
    }

    private func cancelIntent() {
        intent?.timer.invalidate()
        intent = nil
    }

    private func clearHover() {
        cancelIntent()
        peekKey = nil
        hoverPoll?.invalidate()
        hoverPoll = nil
    }

    private func ensureHoverPoll() {
        guard hoverPoll == nil, peekKey != nil || intent != nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.peekKey != nil || self.intent != nil else {
                self.hoverPoll?.invalidate()
                self.hoverPoll = nil
                return
            }
            self.hoverChanged(fromEvent: false)
        }
        RunLoop.main.add(t, forMode: .common)
        hoverPoll = t
    }

    /// 换展开的那个（nil = 都收回）：展开的往左长、右边不动，左边的跟着让；同一条曲线、同一个时长一起挪
    /// （从一个换到另一个时新展开的那个左边不动、正好盖住指针）。减弱动态效果：位置直接到、字 150ms 淡入淡出
    private func setPeek(_ k: ObjectIdentifier?) {
        guard k != peekKey else { return }
        peekKey = k
        let rm = AgentShellStyle.reduceMotion
        let anim = window.isVisible
        let dur = k != nil ? AIMotion.switchSlow : AIMotion.switchNormal
        var x = lastRight - frameCG.minX
        for e in entries {
            let w = width(of: e)
            x -= w
            let f = NSRect(x: x, y: SM.margin.top, width: w, height: SM.height)
            x -= SM.gap
            guard let it = e.kind == .more ? more : e.conv.flatMap({ items[ObjectIdentifier($0)] }) else { continue }
            let peek = e.conv.map { ObjectIdentifier($0) == k } ?? false
            let changed = peek != it.peeking
            it.setPeek(peek, animated: anim)
            it.targetFrame = f
            if rm || !anim {
                let jumped = it.frame.origin != f.origin
                place(it, at: f)
                // 减弱动态效果：挪了位置的旁边几块 150ms 淡入（不滑）
                if rm && anim && jumped && !changed, let l = AIMotion.layer(it) {
                    let a = CABasicAnimation(keyPath: "opacity")
                    a.fromValue = it.alphaValue * 0.35
                    a.toValue = it.alphaValue
                    a.duration = AIMotion.reducedFade
                    l.add(a, forKey: "peekFade")
                }
            } else {
                move(it, to: f, duration: dur, curve: AIMotion.easeOut)
            }
        }
        window.refreshShadow(settle: rm ? 0.05 : dur + 0.05)
        ensureHoverPoll()
    }

    private func fadeOut(_ it: AgentShelfItem) {
        guard !AgentShellStyle.reduceMotion, window.isVisible, it.alphaValue > 0.01 else { it.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AIMotion.switchNormal
            ctx.timingFunction = AIMotion.easeIn
            it.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak it] in
            guard let self, let it else { return }
            // 半路又排回来了就不拿掉
            if it === self.more ? !self.entries.contains(where: { $0.kind == .more }) : !self.items.values.contains(where: { $0 === it }) {
                it.removeFromSuperview()
            }
        })
    }
}

/// 三次贝塞尔缓动（和 CAMediaTimingFunction 同一条曲线；胶囊架逐帧排位置时自己算，过冲的弹簧曲线也照算）
fileprivate struct AgentShelfCurve {
    private let ax, bx, cx, ay, by, cy: Double

    init(_ f: CAMediaTimingFunction) {
        var p1: [Float] = [0, 0], p2: [Float] = [0, 0]
        f.getControlPoint(at: 1, values: &p1)
        f.getControlPoint(at: 2, values: &p2)
        cx = 3 * Double(p1[0]); bx = 3 * (Double(p2[0]) - Double(p1[0])) - cx; ax = 1 - cx - bx
        cy = 3 * Double(p1[1]); by = 3 * (Double(p2[1]) - Double(p1[1])) - cy; ay = 1 - cy - by
    }

    private func x(_ s: Double) -> Double { ((ax * s + bx) * s + cx) * s }

    /// 时间进度 t（0…1）→ 走了多少（弹簧曲线会略超过 1）
    func value(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        // 先牛顿法解 x(s) = t，不收敛再二分
        var s = t
        var ok = false
        for _ in 0..<8 {
            let e = x(s) - t
            if abs(e) < 1e-6 { ok = true; break }
            let d = (3 * ax * s + 2 * bx) * s + cx
            if abs(d) < 1e-6 { break }
            s -= e / d
        }
        if !ok || s < 0 || s > 1 {
            var lo = 0.0, hi = 1.0
            s = t
            for _ in 0..<32 {
                let v = x(s)
                if abs(v - t) < 1e-6 { break }
                if v < t { lo = s } else { hi = s }
                s = (lo + hi) / 2
            }
        }
        return ((ay * s + by) * s + cy) * s
    }
}
