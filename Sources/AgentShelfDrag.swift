// AgentShelfDrag.swift — 胶囊 / 圆点上的按、拖、划，卡片顶栏拖到右上角：从按下到松手的状态，跟着出来的虚线框和手指下的胶囊
import Cocoa

final class AgentShelfDrag {
    private unowned let shelf: AgentShelf
    private var press: Press?
    /// 正按着 / 拖着 / 划着某个胶囊（指针停着展开的这时不变）
    var isPressing: Bool { press != nil }
    private var longTimer: Timer?
    private(set) var zone: AgentShelfZone?
    private var ghost: AgentShelfDragGhost?
    /// 正按着 / 拖着胶囊、拖着卡片顶栏（虚线框露着）：胶囊架先不换屏幕。两个窗口用完只藏起来、留着下次用，不能看有没有建过
    var holdsDisplay: Bool { press != nil || zone?.isShown == true }

    init(shelf: AgentShelf) { self.shelf = shelf }

    // MARK: 卡片顶栏拖到右上角（虚线框）

    func pillMoved(_ c: AgentCardShell, to p: CGPoint) {
        let hot = Self.inZone(p)
        showZone(at: p, hot: hot, text: hot ? "松手 → 收回右上角" : "拖到这里 = 收回右上角", below: c.window)
    }

    /// 松手：在虚线框里返回 true
    func pillEnded(at p: CGPoint) -> Bool {
        let hot = Self.inZone(p)
        hideZone()
        return hot
    }

    static func inZone(_ p: CGPoint) -> Bool {
        guard let s = ScreenGeometry.screen(containing: p) else { return false }
        return AgentShelfRules.inZone(p, visible: ScreenGeometry.visibleFrameCG(s))
    }

    /// below：虚线框压在拖着的那张卡下面（拖胶囊时跟着手指的那块另有窗口，在最上面）
    private func showZone(at p: CGPoint, hot: Bool, text: String, below w: NSWindow? = nil) {
        guard let s = ScreenGeometry.screen(containing: p) ?? NSScreen.main else { return }
        let z = zone ?? AgentShelfZone()
        zone = z
        z.show(rect: AgentShelfRules.zoneRect(visible: ScreenGeometry.visibleFrameCG(s)), hot: hot, text: text, below: w)
    }

    private func hideZone() { zone?.hide() }

    // MARK: 胶囊 / 圆点上的按、拖、划

    private struct Press {
        enum Mode { case none, swipe, drag, held }
        weak var item: AgentShelfItem?
        weak var conv: AgentCardShell?
        let start: CGPoint
        var last: CGPoint
        var mode: Mode = .none
        var dx: CGFloat = 0
        var hot = false
        var off: CGPoint = .zero
        var image: NSImage?
        let touch: Bool
    }

    func pressBegan(_ it: AgentShelfItem, at p: CGPoint, touch: Bool) {
        guard shelf.enabled else { return }
        longTimer?.invalidate()
        press = Press(item: it, conv: it.conv, start: p, last: p, touch: touch)
        guard !touch else { return }      // 全屏层转来的长按走 touchHoldBegan
        let t = Timer(timeInterval: shelf.timing.longPress, repeats: false) { [weak self] _ in
            guard let self, var s = self.press, s.mode == .none, let it = s.item else { return }
            s.mode = .held
            self.press = s
            self.shelf.openPanel(from: it)
        }
        RunLoop.main.add(t, forMode: .common)
        longTimer = t
    }

    func pressMoved(to p: CGPoint) {
        guard var s = press, s.mode != .held, let it = s.item else { return }
        s.last = p
        let dx = p.x - s.start.x, dy = p.y - s.start.y
        if s.mode == .none, let pull = AgentShelfRules.pull(dx: dx, dy: dy) {
            longTimer?.invalidate()
            guard s.conv != nil else { press = s; return }       // 「+N」不能拖
            // 往右划 = 移除；往左 / 往下拖 = 拿出来（按方向分开）
            s.mode = pull == .swipe ? .swipe : .drag
            if s.mode == .drag {
                let r = it.screenRectCG
                s.off = CGPoint(x: min(p.x - r.minX, 34), y: p.y - r.minY)
                s.image = it.snapshotImage()
                it.lifted = true
                let g = ghost ?? AgentShelfDragGhost()
                ghost = g
                if let c = s.conv { g.show(conv: c, status: c.shelfStatus(), amber: shelf.isAmber(c), stale: c.stale) }
            }
        }
        switch s.mode {
        case .swipe:
            s.dx = max(0, dx)
            it.swipeOffset = s.dx
        case .drag:
            s.hot = Self.inZone(p)
            ghost?.move(to: CGPoint(x: p.x - s.off.x, y: p.y - s.off.y), hint: s.hot ? "松手 → 放回去" : "松手 → 变成独立窗口")
            showZone(at: p, hot: s.hot, text: "")
        default:
            break
        }
        press = s
    }

    /// 全屏层转来的触摸松手：没带位置，按最后挪到的地方算
    func touchEnded() { pressEnded(at: press?.last ?? .zero) }

    func pressEnded(at p: CGPoint) {
        longTimer?.invalidate()
        longTimer = nil
        guard let s = press else { return }
        press = nil
        guard let it = s.item else {
            // 拖着的时候胶囊没了（对话被关掉）：跟着出来的两样也收起来
            ghost?.hide()
            hideZone()
            return
        }
        switch s.mode {
        case .none:
            shelf.tap(it)
        case .held:
            break
        case .swipe:
            if AgentShelfRules.swipedAway(s.dx), let c = s.conv {
                Log.info("AI 卡片：往右划走「\(c.topic.prefix(20))」→ \(c.running ? "停止并移除" : "移除")")
                it.swipeAway { [weak shelf, weak c] in
                    guard let shelf, let c else { return }
                    shelf.remove(c, stop: true)
                }
            } else {
                it.swipeOffset = 0
            }
        case .drag:
            let from = ghost?.capsuleRectCG ?? it.screenRectCG
            ghost?.hide()
            hideZone()
            if s.hot || s.conv == nil {
                it.lifted = false
                it.land()
            } else if let c = s.conv {
                it.lifted = false
                it.alphaValue = 0
                shelf.dragOut(c, at: s.last, from: from, image: s.image)
            }
        }
    }
}
