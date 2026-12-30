import Cocoa

/// 拖左右边框改宽度、拖底边改高度（鼠标在边上那条 AgentResizeEdge 上拖；全屏层转来的触摸走 touchDragBegan）；
/// 双击回到默认。新开的卡用上次拖到的，规则在 AgentColumnRules
final class AgentColumnSizer {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 中间一列多宽（拖左右边框改；新开的卡用上次拖到的宽度）
    private(set) var columnWidth = AgentColumnSizer.preferredColumnWidth
    /// 中间一列最高多高（拖底边改；nil = 默认，屏幕可见高度的 76%；新开的卡用上次拖到的）
    private(set) var heightCap: CGFloat? = AgentColumnSizer.preferredColumnHeight
    /// 正在拖边框改宽度 / 拖底边改高度：哪边、起点（CG）、开始时的宽度 / 高度和左右边
    var resize: (edge: ResizeEdge, startX: CGFloat, startY: CGFloat, width: CGFloat, height: CGFloat, left: CGFloat, right: CGFloat)?
    let leftEdge = AgentResizeEdge(), rightEdge = AgentResizeEdge(), bottomEdge = AgentResizeEdge(horizontal: true)

    typealias ResizeEdge = AgentColumnRules.Edge

    /// 新开的卡多宽：上次拖到的宽度（没拖过 = 360）
    static var preferredColumnWidth: CGFloat {
        let w = CGFloat(Settings.shared.aiCardColumnWidth)
        return w > 0 ? min(max(w, AgentColumnRules.minWidth), AgentColumnRules.maxWidth) : M.column
    }

    /// 新开的卡的高度上限：上次拖到的（没拖过 = nil，按屏幕可见高度的 76%）
    static var preferredColumnHeight: CGFloat? {
        let h = CGFloat(Settings.shared.aiCardColumnHeight)
        return h > 0 ? max(h, AgentColumnRules.minHeight) : nil
    }

    /// 点（CG）在哪条边框上：问题那一行下面，中间一列左右边各 edgeTouch 以内；输入胶囊下沿上下 edgeTouch 以内（两头让开圆角）。
    /// 右上角展开着的只有左边能拖（右边贴着屏幕）
    func resizeEdge(at p: CGPoint) -> ResizeEdge? {
        guard shell.window.isVisible, !shell.isClosing, !shell.stage.blocksHidden, shell.colFrame.width > 0, shell.mover.drag == nil else { return nil }
        return AgentColumnRules.edge(at: p, column: shell.colFrame, docked: shell.isDocked)
    }

    /// 边框那几条跟着中间一列放（窗口坐标；问题那一行不算，那里是拖动卡片和三个圆钮）
    func placeResizeEdges() {
        let win = ScreenGeometry.toCG(shell.window.frame), col = shell.colFrame, g = AgentColumnRules.edgeGrab
        let top = col.minY + M.row + M.gap - win.minY
        let h = max(0, col.maxY - win.minY - top)
        leftEdge.frame = NSRect(x: col.minX - win.minX - g, y: top, width: 2 * g, height: h)
        rightEdge.frame = NSRect(x: col.maxX - win.minX - g, y: top, width: 2 * g, height: h)
        rightEdge.isHidden = shell.isDocked
        let inset = AgentColumnRules.bottomEdgeInset
        bottomEdge.frame = NSRect(x: col.minX - win.minX + inset, y: col.maxY - win.minY - g, width: max(0, col.width - 2 * inset), height: 2 * g)
    }

    private func edgeView(_ e: ResizeEdge) -> AgentResizeEdge {
        switch e {
        case .left: return leftEdge
        case .right: return rightEdge
        case .bottom: return bottomEdge
        }
    }

    func beginResize(_ e: ResizeEdge, at p: CGPoint) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard resize == nil, shell.mover.drag == nil else { return }
        shell.touched()
        resize = (e, p.x, p.y, columnWidth, shell.colFrame.height, shell.colFrame.minX, shell.colFrame.maxX)
        shell.userMoved = true                            // 卡片栏放不下时也不再自己挪这一列
        if shell.spreadL0 != nil { shell.spreadDragged = true } // 两列收回一列时不回到原来的位置
        edgeView(e).setActive(true, at: p)
    }

    func moveResize(to p: CGPoint) {
        guard let r = resize else { return }
        if r.edge == .bottom {
            setHeightCap(r.height + p.y - r.startY)
        } else {
            let dx = p.x - r.startX
            setColumnWidth(r.edge == .right ? r.width + dx : r.width - dx, keeping: r.edge == .right ? .left : .right,
                           left: r.left, right: r.right, from: r.width)
        }
        edgeView(r.edge).setActive(true, at: p)
    }

    func endResize() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard let r = resize else { return }
        resize = nil
        leftEdge.setActive(false, at: nil)
        rightEdge.setActive(false, at: nil)
        bottomEdge.setActive(false, at: nil)
        if r.edge == .bottom {
            guard let cap = heightCap, cap != r.height else { return }
            Settings.shared.aiCardColumnHeight = Double(cap)
            Log.info("AI 卡片：拖底边改高度上限 → \(Int(cap))pt（这会儿 \(Int(shell.colFrame.height))pt；新开的卡也用这个上限）")
            shell.flush(animated: false)
            return
        }
        guard columnWidth != r.width else { return }
        Settings.shared.aiCardColumnWidth = Double(columnWidth)
        Log.info("AI 卡片：拖边框改宽度 \(Int(r.width)) → \(Int(columnWidth))pt（新开的卡也用这个宽度）")
        shell.flush(animated: false)
    }

    /// 拖底边：顶边不动，上限跟着手指 / 指针（内容没那么高时卡片照旧按内容高，上限先记着）。不超过这块屏幕的底
    private func setHeightCap(_ want: CGFloat) {
        let vis = shell.visibleFrame
        let top = shell.colFrame.minY
        let room = vis.maxY - 8 - top
        let h = AgentColumnRules.height(want, room: room)
        guard h != heightCap else { return }
        heightCap = h
        // 顶边钉住：放在触点上方的（底边贴着触点）改成按左上角放，不然一变高顶边就往上跑
        if !shell.isDocked {
            shell.columnLeft = shell.colFrame.minX
            shell.placement = .free(CGPoint(x: shell.colFrame.minX, y: top))
        }
        shell.layout(animated: false)
    }

    /// 双击底边：高度上限回到默认（屏幕可见高度的 76%），新开的卡也回到默认
    func resetColumnHeight() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard resize == nil, heightCap != nil else { return }
        shell.touched()
        heightCap = nil
        Settings.shared.aiCardColumnHeight = 0
        Log.info("AI 卡片：双击底边 → 高度上限回到默认（屏幕可见高度的 \(Int(M.maxHeightRatio * 100))%）")
        shell.flush(animated: true)
    }

    /// 双击边框：回到默认的 360（另一边不动），新开的卡也回到默认
    func resetColumnWidth(keeping fixed: ResizeEdge) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard resize == nil, columnWidth != M.column else { return }
        shell.touched()
        shell.userMoved = true
        if shell.spreadL0 != nil { shell.spreadDragged = true }
        setColumnWidth(M.column, keeping: fixed, left: shell.colFrame.minX, right: shell.colFrame.maxX, from: columnWidth)
        Settings.shared.aiCardColumnWidth = 0
        Log.info("AI 卡片：双击边框 → 宽度回到 \(Int(M.column))pt")
    }

    /// 改宽度：fixed 那一边不动；不超过 320–760，也不把卡片栏挤出屏幕（已经比能放的宽了就不再往宽里拖，但不会一碰就变窄）
    private func setColumnWidth(_ want: CGFloat, keeping fixed: ResizeEdge, left: CGFloat, right: CGFloat, from start: CGFloat) {
        let vis = shell.visibleFrame
        let railNeed: CGFloat = shell.lastRail != nil ? M.railGap + shell.rail.currentWidth : 0
        let room: CGFloat
        if fixed == .left {
            room = vis.maxX - M.screenMargin - (shell.railSide == .right ? railNeed : 0) - left
        } else {
            room = right - (vis.minX + M.screenMargin) - (shell.railSide == .left ? railNeed : 0)
        }
        let w = AgentColumnRules.width(want, room: room, from: start)
        guard w != columnWidth else { return }
        columnWidth = w
        if !shell.isDocked {                              // 右上角展开着的：右边贴着屏幕，左边跟着宽度走（layout 里算）
            let l = fixed == .left ? left : right - w
            shell.columnLeft = l
            if case .free(let tl) = shell.placement { shell.placement = .free(CGPoint(x: l, y: tl.y)) }
        }
        shell.layout(animated: false)
    }
}
