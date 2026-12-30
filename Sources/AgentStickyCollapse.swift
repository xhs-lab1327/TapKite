import Cocoa

/// 顶上那条「收起」：展开着的过程 / 往前 N 轮滚过了标题那行就露出来，点了收起那一块
final class AgentStickyCollapse {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    enum StickyKind { case process, history }
    /// 那条「收起」现在管的是哪一块（nil = 没露出来）
    private(set) var stickyKind: StickyKind?

    /// 过程 / 往前 N 轮的标题那行多高（滚过了这么多就算看不见标题了）
    static let stickyHeaderHeight: CGFloat = 40

    /// 按现在滚到哪决定露不露、管哪一块：展开着的过程 / 往前 N 轮，标题那行已经滚出了顶边、下面还有一大截在眼前
    func updateStickyBar() {
        var pick: (StickyKind, NSView, String)?
        if !shell.isClosing, !shell.stage.blocksHidden, shell.mover.drag == nil, shell.window.isVisible {
            let top = shell.midScroll.contentView.bounds.minY + M.gap
            func scrolledPast(_ b: NSView) -> Bool {
                b.frame.minY + Self.stickyHeaderHeight < top && b.frame.maxY > top + AgentStickyCollapseBar.height + 12
            }
            if shell.processContent.processShown(shell.current), shell.midBlocks.contains(where: { $0 === shell.process }), scrolledPast(shell.process) {
                pick = (.process, shell.process, shell.process.currentTitle.isEmpty ? "过程" : shell.process.currentTitle)
            } else if shell.historyOpen, shell.midBlocks.contains(where: { $0 === shell.history }), scrolledPast(shell.history) {
                pick = (.history, shell.history, "往前 \(shell.rounds.count - 1) 轮")
            }
        }
        guard let (kind, b, text) = pick else {
            if stickyKind != nil { stickyKind = nil; fadeSticky(in: false) }
            return
        }
        shell.stickyBar.setText(text)
        shell.stickyBar.frame = NSRect(x: shell.midScroll.frame.minX + b.frame.minX, y: shell.midScroll.frame.minY + M.gap,
                                 width: b.frame.width, height: AgentStickyCollapseBar.height)
        if stickyKind == nil { fadeSticky(in: true) }
        stickyKind = kind
    }

    private var stickyFade = 0

    private func fadeSticky(in show: Bool) {
        stickyFade += 1
        let g = stickyFade
        if show {
            shell.stickyBar.alphaValue = 0
            shell.stickyBar.isHidden = false
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AgentShellStyle.reduceMotion ? AIMotion.reducedFade : 0.15
            shell.stickyBar.animator().alphaValue = show ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self, self.stickyFade == g, !show else { return }
            let shell = self.shell
            shell.stickyBar.isHidden = true
        })
        shell.window.refreshShadow(settle: 0.2)
    }

    /// 点了顶上那条：收起那一块，滚回它的标题那行（块的顶边不会因为收起挪动：上面的块没变）
    func collapseSticky() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard let kind = stickyKind else { return }
        shell.touched()
        let b: NSView = kind == .process ? shell.process : shell.history
        let blockTop = b.frame.minY
        switch kind {
        case .process: shell.current.processOpen = false
        case .history: shell.historyOpen = false; shell.historyExpanded = nil
        }
        Log.info("AI 卡片：顶上那条「收起」→ 收起\(kind == .process ? "过程" : "往前 \(shell.rounds.count - 1) 轮")")
        stickyKind = nil
        fadeSticky(in: false)
        shell.flush(animated: true)
        let maxScroll = max(0, shell.midDoc.frame.height - shell.midScroll.contentView.bounds.height)
        shell.midScroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, blockTop - M.gap), maxScroll)))
        shell.midScroll.reflectScrolledClipView(shell.midScroll.contentView)
    }
}
