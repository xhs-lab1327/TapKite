// AgentShelfPanelHost.swift — 任务面板：开、关、列哪些行、点了一行做什么；「最近」关掉的和标了星的也记在这里
import Cocoa
import QuartzCore

fileprivate typealias SM = AgentShelfMetrics

/// 「最近」关掉的一次对话
final class AgentShelfRecent {
    let topic: String
    let bundleID: String?
    let closedAt: CFTimeInterval
    let reopen: (() -> Void)?
    /// 对话记录的 id（AgentCardShell.conversationKey）：长按接着问一个关掉不久的对话时，按它从「最近」里拿掉
    let key: String?
    init(topic: String, bundleID: String?, closedAt: CFTimeInterval, reopen: (() -> Void)?, key: String? = nil) {
        self.topic = topic
        self.bundleID = bundleID
        self.closedAt = closedAt
        self.reopen = reopen
        self.key = key
    }
}

final class AgentShelfPanelHost {
    private unowned let shelf: AgentShelf
    private(set) var panel: AgentTaskPanel?
    /// 任务面板开在哪块屏幕的胶囊架下面
    private(set) var display: CGDirectDisplayID?
    /// 「最近」关掉的（新的在前，最多 5 个）
    private(set) var recent: [AgentShelfRecent] = []
    /// 标了星的对话（调用方按记录给，最近更新的在前）；面板「星标」一节列其中没开着的
    var starredRecords: (() -> [AgentShelfStarred])?
    /// 面板里点了星标的一行：按记录打开（和菜单栏「星标对话」同一个入口）
    var onOpenStarred: ((UUID) -> Void)?
    /// 面板上现在列着的星标（行号 → 记录）
    private var panelStarred: [UUID] = []

    init(shelf: AgentShelf) { self.shelf = shelf }

    var isOpen: Bool { panel?.isOpen == true }

    /// 卡片关掉了：问过话的都进「最近」
    func remember(_ c: AgentCardShell) {
        if !c.topic.isEmpty || c.hasContent {
            if let k = c.conversationKey { recent.removeAll { $0.key == k } }      // 同一个对话关了又开、又关：只留最新的一行
            recent.insert(AgentShelfRecent(topic: c.topic, bundleID: c.bundleID, closedAt: AgentShelf.now(), reopen: c.reopenHandler, key: c.conversationKey), at: 0)
            if recent.count > SM.recentMax { recent.removeLast(recent.count - SM.recentMax) }
        }
    }

    /// 长按接着问一个关掉不久的对话（在手边重新打开了）：从「最近」里拿掉
    func dropRecent(key: String) {
        recent.removeAll { $0.key == key }
        refresh()
    }

    func open(from it: AgentShelfItem? = nil) {
        guard shelf.enabled else { return }
        if let ex = shelf.expanded, !ex.animBusy, !ex.isPinned { shelf.shelve(ex, unpin: false) }     // 展开着的先收回去（钉住的不动）
        let d = shelf.rack.display(of: it) ?? NSScreen.main?.tapkiteDisplayID ?? 0
        display = d
        let p = panel ?? makePanel()
        panel = p
        refresh(force: true)
        let vis = ScreenGeometry.visibleFrameCG(AgentShelf.screen(display: d))
        p.open(right: vis.maxX - SM.right, top: vis.minY + SM.top + SM.height + 10, maxHeight: floor(vis.height * 0.72))
        Log.info("AI 卡片：打开任务面板")
        shelf.panel?.updateMonitors()
    }

    func close() {
        guard let p = panel, p.isOpen else { return }
        p.close()
        shelf.panel?.updateMonitors()
    }

    private func makePanel() -> AgentTaskPanel {
        let p = AgentTaskPanel()
        p.onRow = { [weak self] k in self?.rowTapped(k) }
        p.onStop = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            Log.info("AI 卡片：任务面板里停止「\(c.topic.prefix(20))」")
            c.requestStop()
            self.refresh()
        }
        p.onClose = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            self.shelf.remove(c, stop: true)
        }
        p.onRestore = { [weak self] k in
            guard let self, let c = self.conv(k) else { return }
            self.close()
            self.shelf.unarchive(c)
        }
        p.onStarred = { [weak self] i in
            guard let self, self.panelStarred.indices.contains(i) else { return }
            let id = self.panelStarred[i]
            self.close()
            Log.info("AI 卡片：从「星标」打开一个对话")
            self.onOpenStarred?(id)
        }
        p.onReopen = { [weak self] i in
            guard let self, self.recent.indices.contains(i) else { return }
            let r = self.recent.remove(at: i)
            self.close()
            Log.info("AI 卡片：从「最近」重新打开「\(r.topic.prefix(20))」")
            r.reopen?()
        }
        return p
    }

    private func conv(_ k: ObjectIdentifier) -> AgentCardShell? { shelf.convs.first { ObjectIdentifier($0) == k && !$0.isClosing } }

    private func rowTapped(_ k: ObjectIdentifier) {
        guard let c = conv(k) else { return }
        close()
        shelf.ping(c)
        switch c.dock {
        case .shelf: shelf.expand(c, auto: false)
        case .float, .expanded: c.window.orderFrontRegardless()
        case .archived: shelf.unarchive(c)
        }
    }

    /// 面板里的行：所有对话（不含归档），已归档，星标（标了星、没开着的），最近（已经在「星标」里的不重复列）
    func refresh(force: Bool = false) {
        guard let p = panel, p.isOpen || force else { return }
        let now = AgentShelf.now()
        func ring(_ c: AgentCardShell) -> AgentStatusRing.Ring { !c.restoring && (shelf.isAmber(c) || c.needsYou) ? .amber : c.isWorking ? .run : .none }
        func age(_ t: CFTimeInterval) -> String { AgentShellStyle.duration(max(1, now - t)) }
        let act = shelf.convs.filter { !$0.isClosing && $0.dock != .archived }.map { c -> AgentTaskPanel.Row in
            let s = c.shelfStatus()
            let sub = (c.isMain ? "主会话 · " : "") + (c.stale ? "很久没碰 · " : "") + s.line + " · " + age(c.born)
            return .init(kind: .active, key: ObjectIdentifier(c), index: 0, title: c.topic, sub: sub, bundleID: c.bundleID, ring: ring(c), running: c.running)
        }
        let arch = shelf.archived.map { c in
            AgentTaskPanel.Row(kind: .archived, key: ObjectIdentifier(c), index: 0, title: c.topic, sub: "已归档 · " + c.shelfStatus().line, bundleID: c.bundleID, ring: .none, running: false)
        }
        let open = Set(shelf.convs.filter { !$0.isClosing }.compactMap(\.conversationKey))
        let stars = Array((starredRecords?() ?? []).filter { !open.contains($0.id.uuidString) }.prefix(SM.starredMax))
        panelStarred = stars.map(\.id)
        let starKeys = Set(stars.map(\.id.uuidString))
        let star = stars.enumerated().map { i, r in
            AgentTaskPanel.Row(kind: .starred, key: nil, index: i, title: r.topic,
                               sub: "星标 · " + AgentShellStyle.duration(max(1, Date().timeIntervalSince(r.updated))) + "前更新",
                               bundleID: r.bundleID, ring: .none, running: false)
        }
        let rec = recent.enumerated().filter { !starKeys.contains($0.element.key ?? "") }.map { i, r in
            AgentTaskPanel.Row(kind: .recent, key: nil, index: i, title: r.topic, sub: "已关闭 · " + age(r.closedAt) + "前", bundleID: r.bundleID, ring: .none, running: false)
        }
        p.update(active: act, archived: arch, starred: star, recent: rec)
    }
}
