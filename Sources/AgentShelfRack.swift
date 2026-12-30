// AgentShelfRack.swift — 胶囊架：每块屏幕一条（AgentShelfStrip），跟着人换屏幕，按现在的状态把胶囊 / 圆点排上去
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics

extension NSScreen {
    /// 这块屏幕的显示器编号（胶囊架按屏幕分条）
    var tapkiteDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

final class AgentShelfRack {
    private unowned let shelf: AgentShelf
    private var strips: [CGDirectDisplayID: AgentShelfStrip] = [:]
    /// 胶囊架在哪块屏幕：人在哪块就在哪块（指针在另一块屏幕上停 0.5 秒才换过去）。
    /// 原来按每个对话收起时所在的屏幕分条，人到了另一块屏幕、或者那块屏幕上换了桌面，就有的地方有、有的地方没有
    private(set) var activeDisplay: CGDirectDisplayID?
    private var pendingDisplay: (id: CGDirectDisplayID, since: CFTimeInterval)?

    init(shelf: AgentShelf) { self.shelf = shelf }

    private var connected: [CGDirectDisplayID] { NSScreen.screens.map(\.tapkiteDisplayID) }

    /// 人换到另一块屏幕上（停了 0.5 秒）：收着的都跟过去。正按着 / 拖着胶囊、有动画在走时先不换
    func followActiveScreen() {
        guard let p = AgentShelf.activePoint(), let d = ScreenGeometry.screen(containing: p)?.tapkiteDisplayID else { return }
        let now = CACurrentMediaTime()
        switch AgentShelfRules.follow(to: d, from: activeDisplay, screens: connected, pending: pendingDisplay, now: now,
                                      busy: shelf.drag.holdsDisplay || shelf.convs.contains(where: { $0.animBusy })) {
        case .stay:
            pendingDisplay = nil
        case .settle:
            activeDisplay = d
            pendingDisplay = nil
            shelf.relayout()
        case .arrive:
            pendingDisplay = (d, now)
        case .wait:
            break
        case .move:
            pendingDisplay = nil
            activeDisplay = d
            let n = shelf.shelved.count
            if n > 0 {
                if shelf.panels.display != d { shelf.closePanel() }
                Log.info("AI 卡片：换到另一块屏幕（\(AgentShelf.screen(display: d).localizedName)）→ 右上角的 \(n) 个跟过去")
                shelf.relayout()
            }
        }
    }

    func healHidden() { strips.values.forEach { $0.healHidden() } }

    private func display(for c: AgentCardShell) -> CGDirectDisplayID {
        AgentShelf.screen(display: AgentShelfRules.display(c.dock, active: activeDisplay, own: c.shelfDisplay, screens: connected)).tapkiteDisplayID
    }

    /// 按现在的状态排每块屏幕的胶囊架。hiding：先不露出来的（等飞过去的胶囊落地）；skip：要展开的那张（它的胶囊不排）
    func relayout(hiding: Set<ObjectIdentifier>, skip: ObjectIdentifier?, animated: Bool) {
        var byDisplay: [CGDirectDisplayID: [AgentCardShell]] = [:]
        for c in shelf.convs where !c.isClosing && (c.dock == .shelf || c.dock == .expanded) {
            let d = display(for: c)
            if c.shelfDisplay != d { c.shelfDisplay = d }
            byDisplay[d, default: []].append(c)
        }
        for (d, s) in strips where byDisplay[d] == nil {
            s.sortedKeys = []
            s.apply([], right: 0, vis: .zero, hiding: [], animated: animated)
        }
        for (d, list) in byDisplay {
            let strip = strips[d] ?? {
                let s = AgentShelfStrip(display: d)
                s.shelf = shelf
                strips[d] = s
                return s
            }()
            let vis = ScreenGeometry.visibleFrameCG(AgentShelf.screen(display: d))
            let ex = list.first { $0.dock == .expanded }
            let rest = shelf.ordered(list.filter { $0.dock == .shelf && ObjectIdentifier($0) != skip })
            strip.sortedKeys = rest.map(ObjectIdentifier.init)
            let amber = rest.map(shelf.isAmber)
            let plan = AgentShelfRules.rack(amber: amber, expanded: ex != nil)
            var entries: [AgentShelfStrip.Entry] = rest.prefix(plan.shown).enumerated().map { i, c in
                .init(kind: plan.lead && i == 0 ? .capsule : .dot, conv: c)
            }
            if plan.shown < rest.count {
                // 圆点最多 4 个：再多的收进「+N」（点开任务面板）
                entries.append(.init(kind: .more, conv: nil, count: rest.count - plan.shown, amber: amber.dropFirst(plan.shown).contains(true)))
            }
            var right = vis.maxX - SM.right
            if let ex {
                // 展开着的那张占了右上角：排在它（含卡片栏）左边
                let occ = ex.occupiedFrameCG
                right = min(right, occ.minX - SM.gap)
            }
            strip.apply(entries, right: right, vis: vis, hiding: hiding, animated: animated)
            for e in entries { if let c = e.conv, let it = strip.item(for: c) { it.update(conv: c, status: c.shelfStatus(), amber: shelf.isAmber(c)) } }
        }
    }

    /// 胶囊上的字、状态环（每 0.25 秒；变了才画）
    func refresh(force: Bool) {
        for s in strips.values {
            for it in s.liveItems {
                guard let c = it.conv, !c.isClosing else { continue }
                it.update(conv: c, status: c.shelfStatus(), amber: shelf.isAmber(c), force: force)
            }
            s.refreshMore { [weak shelf] cs in cs.contains { shelf?.isAmber($0) ?? false } }
        }
        // 顺序变了（谁变琥珀了、谁做完了）、打头那个该不该带字变了（停掉了 → 只留图标）：重排
        for (d, s) in strips {
            let list = shelf.ordered(shelf.shelved.filter { $0.shelfDisplay == d })
            let want = list.map(ObjectIdentifier.init)
            let ex = shelf.convs.contains { !$0.isClosing && $0.dock == .expanded && $0.shelfDisplay == d }
            let lead = AgentShelfRules.rack(amber: list.map(shelf.isAmber), expanded: ex).lead
            if want != s.sortedKeys || lead != (s.entries.first?.kind == .capsule) { shelf.relayout(); break }
        }
    }

    /// 展开着的那张排完了（大小变了）：右上角的圆点跟着让
    func expandedLayoutChanged(_ c: AgentCardShell) {
        guard c.dock == .expanded, let s = strip(for: c) else { return }
        let occ = c.occupiedFrameCG
        if abs(s.lastRight - min(ScreenGeometry.visibleFrameCG(AgentShelf.screen(display: c.shelfDisplay)).maxX - SM.right, occ.minX - SM.gap)) > 0.5 { shelf.relayout() }
    }

    /// 右上角那一排的对话，从左往右（眼睛看到的顺序）：有自己位置的胶囊 / 圆点（收进「+N」里的不算），右上角展开着的那张
    /// 在它们右边。字条里 ⌘1、⌘2… 数的就是这个
    var rowLeftToRight: [AgentCardShell] {
        var out: [(x: CGFloat, conv: AgentCardShell)] = []
        for s in strips.values {
            for it in s.liveItems {
                if let c = it.conv, !c.isClosing { out.append((s.rectCG(of: it).minX, c)) }
            }
        }
        if let ex = shelf.expanded, !out.contains(where: { $0.conv === ex }) { out.append((ex.occupiedFrameCG.minX, ex)) }
        return out.sorted { $0.x < $1.x }.map(\.conv)
    }

    /// 某点（CG）上的胶囊 / 圆点 / 「+N」
    func item(at p: CGPoint) -> AgentShelfItem? {
        for s in strips.values { if let it = s.item(at: p) { return it } }
        return nil
    }

    /// 某个对话的胶囊 / 圆点
    func item(for c: AgentCardShell) -> AgentShelfItem? {
        for s in strips.values { if let it = s.item(for: c) { return it } }
        return nil
    }

    /// 某个对话记着的那块屏幕上的胶囊架
    func strip(for c: AgentCardShell) -> AgentShelfStrip? { strip(on: c.shelfDisplay ?? 0) }
    func strip(on d: CGDirectDisplayID) -> AgentShelfStrip? { strips[d] }
    var all: [AgentShelfStrip] { Array(strips.values) }

    /// 这块胶囊在哪块屏幕（不知道是哪块胶囊：随便一条胶囊架所在的）
    func display(of it: AgentShelfItem?) -> CGDirectDisplayID? {
        it.flatMap { i in strips.first { $0.value.contains(i) }?.key } ?? strips.keys.first
    }
}
