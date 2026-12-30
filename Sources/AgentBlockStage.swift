import Cocoa

/// 各块怎么露出来、怎么收拢：弹出、贴到右上角 / 拿到手边时先藏着等胶囊落地、收回胶囊；露出来以后查一遍有没有哪块还看不见
final class AgentBlockStage {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    func animateIn() {
        shell.window.alphaValue = 0
        shell.window.orderFrontRegardless()
        SpaceGuard.ensureVisible(shell.window, "对话卡片")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AgentShellStyle.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            ctx.timingFunction = AIMotion.easeOut
            shell.window.animator().alphaValue = 1
        }
        // 兜底：动画若没推进（显示器休眠 / 锁屏），到时间直接显示
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.shell.isClosing, self.shell.window.alphaValue < 1 else { return }
            let shell = self.shell
            shell.window.alphaValue = 1
        }
        shell.shownAt = CACurrentMediaTime()
        guard !AgentShellStyle.reduceMotion, let layer = shell.root.layer else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: AgentCardShell.centeredScale(0.94, in: layer))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 340
        spring.damping = 26
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    func showWindows(hideBlocks: Bool) {
        guard !shell.isClosing else { return }
        resetDockAnimations()
        shell.window.alphaValue = 0
        shell.window.orderFrontRegardless()       // 不抢焦点（不成为 key）
        SpaceGuard.ensureVisible(shell.window, "对话卡片")
        shell.flush(animated: false)
        // 中间四块不管现在在不在列里都一起藏 / 露（见 blocksHidden）
        for b in allBlocks { b.alphaValue = hideBlocks ? 0 : 1 }
        blocksHidden = hideBlocks
        shell.rail.window.alphaValue = hideBlocks ? 0 : 1
        shell.window.alphaValue = 1
        shell.shownAt = CACurrentMediaTime()
        // 藏着等落地：落地的回调没来（飞行被打断之类）也不能一直藏着
        if hideBlocks {
            let at = shell.shownAt
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.shell.isClosing, self.blocksHidden, self.shell.shownAt == at, self.shell.window.isVisible else { return }
                Log.info("AI 卡片：各块藏着等胶囊落地，2 秒了还没露出来 → 直接露出来")
                self.revealBlocks(fast: true)
            }
        }
        shell.window.refreshShadow(settle: 0.3)
    }

    /// 减弱动态效果：不飞，150ms 淡入
    func fadeIn() {
        guard !shell.isClosing else { return }
        shell.window.alphaValue = 0
        shell.rail.window.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.reducedFade
            shell.window.animator().alphaValue = 1
            shell.rail.window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.shell.isClosing else { return }
            let shell = self.shell
            shell.window.alphaValue = 1
            shell.rail.window.alphaValue = 1
        }
    }

    /// 飞过来的胶囊落地了：问题胶囊露出来，其余各块依次出现（错开 45ms；换「下一个」时 28ms）
    func revealBlocks(fast: Bool) {
        guard !shell.isClosing, shell.window.isVisible else { return }
        blocksHidden = false
        shell.pill.alphaValue = 1
        // 藏着的这一会儿被拿出列的块（刚开了新一轮、回答块暂时不在）也要露出来：不然它重新排进来时还是透明的
        for b in [shell.detail, shell.history, shell.process, shell.conclusion] as [NSView] where !shell.midBlocks.contains(where: { $0 === b }) { b.alphaValue = 1 }
        let parts = ([shell.mainBlock, shell.pinBlock, shell.minBlock, shell.closeBlock] as [NSView]) + shell.midBlocks + ([shell.nextRow, shell.capsule] as [NSView])
        var i = 0
        for b in parts where !b.isHidden {
            b.alphaValue = 1
            AgentShellStyle.appear(b, delay: Double(i) * (fast ? 0.028 : AIMotion.stagger))
            i += 1
        }
        for b in parts where b.isHidden { b.alphaValue = 1 }
        if shell.rail.window.parent != nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.switchFast
                shell.rail.window.animator().alphaValue = 1
            }
        } else {
            shell.rail.window.alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.shell.isClosing, self.shell.rail.window.alphaValue < 1 else { return }
            let shell = self.shell
            shell.rail.window.alphaValue = 1
        }
        shell.window.refreshShadow(settle: 0.5)
        scheduleBlockAudit("展开后")
    }

    /// 收拢：各块往问题胶囊收（从下往上错开 26ms，200ms ease-in），卡片栏淡出；收完回调（窗口还在，调用方拿下来）
    func converge(_ done: @escaping () -> Void) {
        guard shell.window.isVisible, !shell.isClosing else { done(); return }
        var called = false
        let finish = { if !called { called = true; done() } }
        if AgentShellStyle.reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.reducedFade
                shell.window.animator().alphaValue = 0
                shell.rail.window.animator().alphaValue = 0
            }, completionHandler: finish)
            // 兜底：显示器休眠时动画不推进、完成回调不来
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.reducedFade + 0.1, execute: finish)
            return
        }
        convergedAt = CACurrentMediaTime()
        let pc = shell.window.convertToScreen(shell.pill.convert(shell.pill.bounds, to: nil))
        let order = ([shell.capsule, shell.nextRow] as [NSView]) + shell.midBlocks.reversed().map { $0 as NSView } + ([shell.closeBlock, shell.minBlock, shell.pinBlock, shell.mainBlock] as [NSView])
        var i = 0
        for b in order where !b.isHidden && b.window != nil {
            guard let l = AIMotion.layer(b) else { continue }
            let r = shell.window.convertToScreen(b.convert(b.bounds, to: nil))
            let dy = pc.midY - r.midY        // 屏幕坐标朝上；翻转的图层负数 = 往上
            let t = CABasicAnimation(keyPath: "transform.translation.y")
            t.toValue = -dy
            let o = CABasicAnimation(keyPath: "opacity")
            o.toValue = 0
            let sc = CABasicAnimation(keyPath: "transform.scale")
            sc.toValue = 0.92
            let g = CAAnimationGroup()
            g.animations = [t, o, sc]
            g.beginTime = CACurrentMediaTime() + Double(i) * AIMotion.collapseStagger
            g.duration = AIMotion.collapse
            g.timingFunction = AIMotion.easeIn
            g.fillMode = .both
            g.isRemovedOnCompletion = false
            l.add(g, forKey: "converge")
            i += 1
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.collapse
            shell.rail.window.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.collapse + Double(i) * AIMotion.collapseStagger + 0.02, execute: finish)
    }

    /// 收起来（收到右上角 / 归档 / 换「下一个」）：两个窗口都拿下来，各块的收拢动画清掉
    func hideWindows() {
        shell.window.removeChildWindow(shell.rail.window)
        shell.rail.window.orderOut(nil)
        shell.window.orderOut(nil)
        shell.lastRail = nil
        resetDockAnimations()
        shell.window.alphaValue = 1
        shell.rail.window.alphaValue = 1
    }

    private func resetDockAnimations() {
        // 中间那几块都清（不只是现在排着的 midBlocks）：收拢动画停在「透明」上不会自己拿掉，收起来以后换了一轮、
        // 结论块暂时不在列里的话就清不到它 —— 新回答到了它重新排进来，位置留着、人却是透明的（回答不见了）
        for b in allBlocks {
            b.layer?.removeAnimation(forKey: "converge")
            b.alphaValue = 1
        }
        blocksHidden = false
    }

    /// 各块先藏着、等飞过来的胶囊落地（showWindows(hideBlocks:) → revealBlocks）。这期间排进来的块跟着藏，落地时一起露
    var blocksHidden = false
    private var convergedAt: CFTimeInterval = 0
    private var auditQueued = false

    /// 中间一列所有的块（问题全文 / 往前几轮 / 过程 / 结论不管现在在不在列里都算）
    private var allBlocks: [NSView] {
        var seen = Set<ObjectIdentifier>()
        let all = ([shell.pill, shell.mainBlock, shell.pinBlock, shell.minBlock, shell.closeBlock, shell.nextRow, shell.capsule, shell.detail, shell.history, shell.process, shell.conclusion] as [NSView]) + shell.midBlocks
        return all.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private static func blockName(_ b: NSView, in s: AgentCardShell) -> String {
        if b === s.pill { return "问题胶囊" }
        if b === s.detail { return "问题全文" }
        if b === s.history { return "往前几轮" }
        if b === s.process { return "过程" }
        if b === s.conclusion { return "回答" }
        if b === s.capsule { return "输入胶囊" }
        if b === s.nextRow { return "下一个等你的" }
        return "圆钮"
    }

    /// 查一遍：排着的块有没有哪块是看不见的（透明、收拢动画停在透明上、没大小）。有就记一行日志并修好。
    /// 「回答不见了、位置还留着」这类问题出过两回，都是某条路把块留在了透明上；下次再有别的路，日志里能看到是哪块、什么状态
    func scheduleBlockAudit(_ why: String) {
        guard !auditQueued else { return }
        auditQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.auditQueued = false
            self.auditBlocks(why)
        }
    }

    private func auditBlocks(_ why: String) {
        // 藏着等落地、正在收拢、收着、在拖：这些时候透明是对的
        guard !shell.isClosing, shell.window.isVisible, !shell.hiddenOnShelf, !blocksHidden, shell.mover.drag == nil,
              CACurrentMediaTime() - convergedAt > 1.2 else { return }
        var bad: [String] = []
        let shown = ([shell.pill, shell.capsule] as [NSView]) + shell.midBlocks.map { $0 as NSView } + (shell.nextRowShown ? [shell.nextRow as NSView] : [])
        for b in shown where !b.isHidden {
            var why: [String] = []
            let stuck = b.layer?.animation(forKey: "converge") != nil
            if b.alphaValue < 0.99 { why.append("透明度 \(String(format: "%.2f", b.alphaValue))") }
            if stuck { why.append("收拢动画没清") }
            if let o = b.layer?.presentation()?.opacity, o < 0.5, b.alphaValue >= 0.99, !stuck, b.layer?.animation(forKey: "appear") == nil { why.append("图层透明度 \(String(format: "%.2f", o))") }
            if b.superview == nil { why.append("没在窗口里") }
            if b.frame.width < 4 || b.frame.height < 4 { why.append("大小 \(Int(b.frame.width))×\(Int(b.frame.height))") }
            guard !why.isEmpty else { continue }
            bad.append(Self.blockName(b, in: shell) + "（" + why.joined(separator: "、") + "）")
            b.layer?.removeAnimation(forKey: "converge")
            b.layer?.removeAnimation(forKey: "appear")
            b.alphaValue = 1
            b.layer?.opacity = 1
        }
        let r = shell.current
        // 有回答、回答块却没排进来
        if !r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, shell.conclusion.isHidden {
            bad.append("回答（有 \(r.conclusion.count) 字，块是隐藏的）")
            shell.conclusionKey = ""
        }
        guard !bad.isEmpty else { return }
        Log.info("AI 卡片：块看不见（\(why)；第 \(shell.rounds.count) 轮，\(shell.output.running ? "在跑" : "停着")，\(shell.compact ? "精简卡" : "完整卡")，\(shell.isDocked ? "右上角" : "手边")）→ \(bad.joined(separator: "；")) → 已露出来")
        shell.flush(animated: false)
    }

    /// 中间一列现在的样子（换「下一个」时这张缩回圆点用；毛玻璃离屏画不出来，换成深色底）
    func columnSnapshot() -> NSImage? {
        guard shell.window.isVisible else { return nil }
        let parts = ([shell.pill, shell.mainBlock, shell.pinBlock, shell.minBlock, shell.closeBlock] as [AIGlassBlock]) + shell.midBlocks + ([shell.nextRow, shell.capsule] as [AIGlassBlock])
        let shots: [(NSImage, NSRect)] = parts.compactMap { b in
            guard !b.isHidden, let img = b.snapshotImage() else { return nil }
            return (img, shell.window.convertToScreen(b.convert(b.bounds, to: nil)))
        }
        let col = ScreenGeometry.toNS(shell.colFrame)
        guard col.width > 0, col.height > 0 else { return nil }
        return NSImage(size: col.size, flipped: false) { _ in
            for (img, r) in shots { img.draw(in: r.offsetBy(dx: -col.minX, dy: -col.minY)) }
            return true
        }
    }
}
