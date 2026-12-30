import Cocoa

/// 卡片夹：清单里摆什么、阅读区里正读哪张（等你拍板的自己点开一次，拍完让给下一张）；三栏怎么分在 AgentFolderSort
final class AgentFolderController {
    private typealias M = AgentShellMetrics
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 阅读区里正读的那张（nil = 没点开）
    private(set) var folderReading: String?
    /// 你关掉过阅读区的那几张：不再自己点开（权限确认、等你拍板的会自己点开一次）
    private var folderDismissed: Set<String> = []
    /// 阅读区里那张是在等你拍板时读着的：拍完、办好了就让给下一张等你的，没有就收起（和以前「用完飞进用过的」一样不留在眼前）；
    /// 从「已完成」里点开看的不算
    private var folderWasWaiting = false

    /// 卡片夹里的一张：在哪一轮、是不是眼前这一轮的（不是的只能看，点开时还活着的先拿回这一轮）
    private func folderLookup(_ id: String) -> (card: AICard, state: AICardState, current: Bool)? {
        let r = shell.current
        if let c = r.cards[id], let st = r.states[id] { return (c, st, true) }
        guard let o = shell.rounds.dropLast().last(where: { $0.cards[id] != nil }), let c = o.cards[id], let st = o.states[id] else { return nil }
        return (c, st, false)
    }

    private func folderUsed(_ st: AICardState, _ now: Date) -> Bool {
        st.busy.isEmpty && (st.usedAt.map { now.timeIntervalSince($0) >= M.usedDelay } ?? false)
    }

    /// 清单里摆什么：眼前这一轮的（权限确认、这一轮的、带过来的），再是更早几轮里这一轮没有的（同一个 id、同一个标题只留最新的一张）
    func folderItems() -> [AgentFolderSort.Item] {
        let r = shell.current
        let now = Date()
        var out: [AgentFolderSort.Item] = []
        var seen = Set<String>(), titles = Set<String>()
        func add(_ id: String, _ c: AICard, _ st: AICardState, permission: Bool, earlier: Bool) {
            guard seen.insert(id).inserted else { return }
            if !c.title.isEmpty { titles.insert(c.title) }
            let used = folderUsed(st, now)
            var it = AgentFolderSort.Item(id: id, card: c, state: st, used: used, permission: permission, earlier: earlier)
            if AgentFolderSort.place(c, st, used: used, permission: permission) != .now { it.doneLine = AIUsedItem(card: c, state: st).line }
            out.append(it)
        }
        let carried = Set(r.carried)
        for id in r.permIDs { if let c = r.cards[id], let st = r.states[id] { add(id, c, st, permission: true, earlier: false) } }
        for id in r.allIDs + r.rowCarried { if let c = r.cards[id], let st = r.states[id] { add(id, c, st, permission: false, earlier: carried.contains(id)) } }
        // 更早的几轮：从近到远；这一轮已经有的（带过来的、同一个 id 又报了的）、被后来同名的卡顶掉的不重复摆
        for o in shell.rounds.dropLast().reversed() {
            for id in o.allIDs {
                guard !seen.contains(id), !seen.contains(r.resolve(id)), let c = o.cards[id], let st = o.states[id] else { continue }
                if !c.title.isEmpty, titles.contains(c.title), AICardReplay.isLive(st) { seen.insert(id); continue }
                add(id, c, st, permission: false, earlier: true)
            }
        }
        return out
    }

    /// 计划里卡片还没出来的几件：这一轮还在跑时第一件算正在做、后面的排着；跑完了还没出来的写「没做出来」
    func folderTasks() -> [AgentFolderSort.Task] {
        let r = shell.current
        var first = true
        return r.cardPlan.compactMap { t in
            guard r.cards[r.resolve(t.id)] == nil else { return nil }
            defer { first = false }
            return AgentFolderSort.Task(id: t.id, title: t.title, phase: shell.output.running ? (first ? .doing("") : .queued) : .missed)
        }
    }

    func folderList() -> AgentFolderList {
        AgentFolderSort.list(picked: shell.current.folderTab, tasks: folderTasks(), planned: shell.current.cardPlan.count, items: folderItems(), reading: folderReading)
    }

    /// floor：点开时整块至少这么高（对话那一列的高度）
    func folderModel(floor: CGFloat) -> AgentFolderModel {
        let r = shell.current
        let now = Date()
        let items = folderItems()
        // 等你确认的权限、等你拍板的：没有别的在读时自己点开第一张（你关掉过的不再点开）
        if folderReading == nil {
            let waiting = items.filter { AgentFolderSort.place($0.card, $0.state, used: $0.used, permission: $0.permission) == .waiting && !folderDismissed.contains($0.id) }
            if let w = waiting.first(where: { $0.permission }) ?? waiting.first { folderReading = w.id; folderWasWaiting = true }
        }
        if let id = folderReading, folderLookup(id) == nil { folderReading = nil }
        func waitingNext() -> String? {
            let w = items.filter { AgentFolderSort.place($0.card, $0.state, used: $0.used, permission: $0.permission) == .waiting && !folderDismissed.contains($0.id) }
            return (w.first(where: { $0.permission }) ?? w.first)?.id
        }
        // 等你拍板时读着的那张拍完了：让给下一张等你的，没有就收起
        if let id = folderReading, let it = items.first(where: { $0.id == id }) {
            let place = AgentFolderSort.place(it.card, it.state, used: it.used, permission: it.permission)
            if place == .waiting { folderWasWaiting = true }
            else if folderWasWaiting {
                folderWasWaiting = false
                if place == .decided || place == .closed || place == .withdrawn { folderReading = waitingNext() }
            }
        }
        var m = AgentFolderModel()
        m.floor = floor
        m.list = AgentFolderSort.list(picked: r.folderTab, tasks: folderTasks(), planned: r.cardPlan.count, items: items, reading: folderReading)
        if let id = folderReading, let (c, st, mine) = folderLookup(id) {
            shell.opener.checkMissing(c, st)
            let perm = r.permIDs.contains(id)
            let place = AgentFolderSort.place(c, st, used: folderUsed(st, now), permission: perm)
            var mode: AICardView.Mode = .full
            var ignorable = false
            switch place {
            case .waiting:
                ignorable = mine && !perm && st.usedAt == nil && st.busy.isEmpty
                m.caption = "现状 · 等你拍板"
            case .now:
                // 结果卡标题那行的小「关掉」（一个 ×）这里先不放：紧挨着阅读区自己的关闭，两个 × 分不清
                m.caption = "现状"
            case .decided:
                mode = .readOnly
                m.caption = "已完成 · 你拍板的"
            case .finished:
                mode = .readOnly
                m.caption = "已完成 · 办完的"
            case .closed:
                // 你关掉 / 忽略的：点开照样能按，标题那行有「放回去」
                ignorable = mine && !st.ended && st.busy.isEmpty
                m.caption = "已完成 · 你关掉的"
            case .withdrawn:
                mode = .readOnly
                m.caption = "已完成 · 撤回的 · 只能看"
            }
            if !mine { mode = .readOnly; ignorable = false }
            m.reading = AgentRailEntry(id: id, card: c, state: st, mode: mode, previousRound: mine && r.carried.contains(id), unseen: false, ignorable: ignorable)
        }
        return m
    }

    /// 卡片夹时交给卡片栏的：清单 + 点开的那张，再加卡片下面的标注（跟在点开的那张下面；别的卡的标注开头写卡片标题）
    func folderRailModel(floor: CGFloat) -> AgentRailModel {
        var m = AgentRailModel()
        m.folder = folderModel(floor: floor)
        m.notes = shell.noteBook.railNotes
        return m
    }

    /// 在阅读区里读这一张：留在前面几轮、还活着的先拿回眼前这一轮（按钮才按得动）；算看过
    func openInFolder(_ id: String) {
        guard shell.folderMode, let found = folderLookup(id) else { return }
        if !found.current, AICardReplay.isLive(found.state) { shell.flow.bringBack([id]) }
        folderReading = id
        folderWasWaiting = false
        folderDismissed.remove(id)
        shell.live.notices.removeAll { $0.id == id }
        if found.state.markSeen() { shell.notifyStateChanged() }
        shell.flush(animated: true)
    }

    /// 眼前等你拍板的都当成你关过阅读区的（测试用：后面不再自己点开）
    func folderDismissAll() {
        folderDismissed.formUnion(folderItems().map(\.id))
        folderReading = nil
    }

    func closeFolderReading() {
        guard let id = folderReading else { return }
        folderReading = nil
        folderWasWaiting = false
        folderDismissed.insert(id)
        shell.flush(animated: true)
    }
}
