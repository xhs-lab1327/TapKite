import Cocoa

/// 拖问题胶囊挪卡片（拖动即钉住）；拖到右上角的虚线框里松手 = 收回胶囊
final class AgentCardDrag {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    var drag: (start: NSPoint, origin: NSPoint)?
    private var dragLast: NSPoint?

    func beginDrag(_ sp: NSPoint) {
        shell.touched()
        shell.shelf?.pillDragBegan(shell)      // 右上角展开着的：拖出来就是一张独立的卡
        if !shell.isPinned { shell.setPinned(true) }
        shell.userMoved = true
        if shell.spreadL0 != nil { shell.spreadDragged = true }
        drag = (sp, shell.window.frame.origin)
        dragLast = sp
    }

    func moveDrag(_ sp: NSPoint) {
        guard let d = drag else { return }
        dragLast = sp
        shell.window.setFrameOrigin(NSPoint(x: d.origin.x + sp.x - d.start.x, y: d.origin.y + sp.y - d.start.y))   // 卡片栏是子窗口，跟着走
        shell.shelf?.pillDragMoved(shell, to: ScreenGeometry.toCG(sp))     // 拖到右上角：虚线框
    }

    func endDrag() {
        guard drag != nil else { return }
        drag = nil
        let f = ScreenGeometry.toCG(shell.window.frame)
        let tl = CGPoint(x: f.minX + M.margin.left, y: f.minY + M.margin.top)
        shell.placement = .free(tl)
        shell.columnLeft = tl.x
        // 松手在右上角的虚线框里：收回胶囊、取消钉住
        if let p = dragLast, shell.shelf?.pillDragEnded(shell, at: ScreenGeometry.toCG(p)) == true { return }
        shell.flush(animated: false)
    }
}
