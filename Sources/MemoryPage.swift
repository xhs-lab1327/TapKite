import SwiftUI

// MemoryPage.swift — 设置 · 记忆：后台整理的开关、~/tapkite/memory 里的记忆（已确认 / 候选）、~/tapkite/skills 里的技能（已采用 / 草稿）；
// 整理记录（日报、周报、事项）在「日报」页（DailyPage），这里只留一个入口。
// 每条记忆能看到它是哪次对话写下 / 改过的（来源账本，见 MemorySources），有没有证据（见 MemoryEvidence）、证据写了什么；
// 没有证据的在左栏标出来，详情里说清楚，给一个交给 Agent 的动作（来源已知：照那次的对话记录补证据；不明：去查来源）。
// 这里的删除、撤销都落到文件上，由来源账本当成设置页的一次操作提交 git，可以回滚。
// 要显示什么由 MemoryDisplay 的纯函数算；页面不认识 SettingsModel、Coordinator、MemoryDream，要跳的页、要打开的对话从 MemoryPageHost 交进来
// （测试能单独编、离屏画成 PNG）。

// MARK: - 页面

/// 要跳的页、要打开的对话、交给 Agent 的事：设置窗口给（这一页自己不认识 SettingsModel、Coordinator、MemoryDream）
struct MemoryPageActions {
    var runDream: () -> Void = {}
    /// 打开那次对话（放回屏幕上，和菜单栏「最近对话」一样）
    var openConversation: (UUID) -> Void = { _ in }
    /// 在对话记录页里看
    var showConversation: (UUID) -> Void = { _ in }
    /// 去「日报」页（整理记录、日报、周报、事项都在那里）
    var openDaily: () -> Void = {}
    /// 对话记录还在不在（删掉了、被挤出去了的不给点）
    var conversationExists: (UUID) -> Bool = { _ in true }
    /// 开一个对话交给 Agent（候选升级、补证据、查来源）
    var askAgent: (String) -> Void = { _ in }
    /// 一份对话记录的文件路径（交给 Agent 去读）
    var recordPath: (UUID) -> String? = { _ in nil }
    /// 对话记录的目录
    var historyDir: String? = nil
    /// 仅在用户准备查看或确认请求时读取，避免 SwiftUI 刷新页面时检查磁盘。
    var verifyHistoryDir: (() -> String?)? = nil
    var returnToReport: (() -> Void)? = nil
    var openReportSettings: (() -> Void)? = nil

    enum HistoryReference: Equatable {
        case records([UUID: String])
        case directory(String)

        var action: MemoryDisplay.EvidenceAction {
            switch self {
            case .records: return .backfill
            case .directory: return .investigate
            }
        }
    }

    func verifiedDirectory() -> String? {
        // 已提供动态验证时，失败不得退回之前缓存的路径。
        let path = verifyHistoryDir != nil ? verifyHistoryDir?() : historyDir
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return path
    }

    /// 预览和发送各核对一次。引了多份可能的记录时，不能只检查其中一份。
    func reference(for action: MemoryDisplay.EvidenceAction, writer: MemorySourceEntry?) -> HistoryReference? {
        switch action {
        case .investigate:
            return verifiedDirectory().map(HistoryReference.directory)
        case .backfill:
            guard let writer else { return nil }
            let origins = writer.origin.map { [$0] } ?? writer.candidates ?? []
            var paths: [UUID: String] = [:]
            for id in origins.compactMap(\.conversation) where paths[id] == nil {
                guard conversationExists(id), let path = recordPath(id), path.hasPrefix("/"),
                      !path.utf8.contains(0) else { return nil }
                paths[id] = path
            }
            return paths.isEmpty ? nil : .records(paths)
        }
    }
}

/// 日报「记忆的改动」那张卡上的「看这条记忆」（tapkite://memory/<键>）：先把设置窗口切到记忆页，再经它选中那一条（main.swift，照日报页的 DailyPageNavigator）
final class MemoryPageNavigator: ObservableObject {
    static let shared = MemoryPageNavigator()
    /// 记忆文件名（reply-style.md）或 cand:<候选名>；记忆页接住以后清掉
    @Published var target: String?
    @Published var selectedTarget: MemoryPage.Selection?
    @Published var query = ""
    var lastSelection: MemoryPage.Selection?
    var onlyMissing = false

    /// 只有快照可用后才取走请求。首次加载期间不能把「尚未读到」误认为「已删除」。
    func resolve(in store: MemoryStore) -> MemoryPage.Selection? {
        guard !store.live || (store.revision > 0 && !store.loading) else { return nil }
        let selected: MemoryPage.Selection?
        if let requested = selectedTarget {
            selectedTarget = nil
            target = nil
            switch requested {
            case .item(let id):
                selected = (store.confirmed + store.candidates).contains { $0.id == id } ? requested : nil
            case .skill(let id):
                selected = store.skills.contains { $0.id == id } ? requested : nil
            }
        } else if let key = target {
            target = nil
            selected = MemoryDisplay.item(forKey: key, confirmed: store.confirmed, candidates: store.candidates).map { .item($0.id) }
        } else {
            return nil
        }
        guard let selected else {
            store.say("没有找到这条记忆或技能，可能已经移除。", warning: true)
            return nil
        }
        query = ""
        onlyMissing = false
        lastSelection = selected
        return selected
    }
}

/// 后台整理的开关和状态
struct MemoryPageDream {
    var enabled: Binding<Bool>
    var hour: Binding<Int>
    var running = false
    var lastRun: Date?
    var keepHistory = true

    /// 保留用户的时间与开关偏好。是否会自动执行，还取决于记录保存。
    enum Schedule: Equatable {
        case disabled, paused, daily(Int)

        init(enabled: Bool, keepHistory: Bool, hour: Int) {
            if !enabled { self = .disabled }
            else if !keepHistory { self = .paused }
            else { self = .daily(hour) }
        }

        var status: String {
            switch self {
            case .disabled: return ReportScheduleCopy.disabled
            case .paused: return ReportScheduleCopy.paused
            case .daily(let hour): return String(format: "每天 %02d:00 后空闲时整理", hour)
            }
        }

        var explanation: String {
            switch self {
            case .daily: return ReportScheduleCopy.timing()
            case .paused: return status + "。" + ReportScheduleCopy.resume + ReportScheduleCopy.manual
            case .disabled: return status + "。" + ReportScheduleCopy.manual
            }
        }

        var active: Bool {
            if case .daily = self { return true }
            return false
        }
    }

    var schedule: Schedule { Schedule(enabled: enabled.wrappedValue, keepHistory: keepHistory, hour: hour.wrappedValue) }

    func label(compact: Bool) -> String {
        if running { return "正在整理…" }
        switch schedule {
        case .disabled: return compact ? "已关闭" : ReportScheduleCopy.disabled
        case .paused:
            let title = compact ? "暂停" : "自动整理暂停"
            return title + String(format: " · 计划 %02d:00", hour.wrappedValue)
        case .daily: return "后台整理"
        }
    }

    func status(now: Date, calendar: Calendar) -> String {
        if running { return "正在整理…" }
        guard schedule.active, let lastRun else { return schedule.status }
        return "上次整理 " + MemoryDisplay.when(lastRun, now: now, calendar: calendar)
    }

    func save(enabled on: Bool, hour h: Int) -> String {
        hour.wrappedValue = h
        enabled.wrappedValue = on
        let saved = Schedule(enabled: on, keepHistory: keepHistory, hour: h)
        return saved.active ? saved.status : saved.explanation
    }
}

/// 记忆、候选和技能共用本页筛选。左栏和右栏独立滚动，标题与搜索始终留在页顶。
struct MemoryPage: View {
    @ObservedObject var store: MemoryStore
    var dream: MemoryPageDream
    var actions: MemoryPageActions
    var clock: () -> Date
    var calendar: Calendar
    @ObservedObject private var navigator: MemoryPageNavigator
    @State private var selection: Selection?
    @State private var onlyMissing: Bool
    @State private var showHistory: Bool
    @State private var showDreamSettings = false
    @State private var beforeFilter: Selection?
    @State private var topRow: String?
    @State private var beforeFilterTop: String?
    @State private var showOverview = false
    @State private var pendingDelete: (item: MemoryItem, lifetime: MemoryDisplay.Lifetime)?
    @State private var pendingDiscard: MemorySkill?
    @State private var pendingUndo: (entry: MemorySourceEntry, title: String)?
    @State private var pendingRequest: Request?
    @State private var historyIssue: HistoryIssue?

    enum Selection: Hashable {
        case item(String), skill(String)

        // 与两个 ForEach 的原始 ID 一致，LazyVStack 才能定位尚未渲染的条目。
        var rowID: String {
            switch self {
            case .item(let id), .skill(let id): return id
            }
        }
    }
    private struct Request {
        let id = UUID()
        let item: MemoryItem
        let lifetime: MemoryDisplay.Lifetime
        let title: String
        let prompt: String
        var reference: MemoryPageActions.HistoryReference?
    }
    private struct HistoryIssue {
        let item: MemoryItem
        let directory: String?
        let retried: Bool
    }

    init(store: MemoryStore, dream: MemoryPageDream, actions: MemoryPageActions = MemoryPageActions(),
         selection: Selection? = nil, onlyMissing: Bool = false, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current,
         navigator: MemoryPageNavigator = .shared, showHistory: Bool = false) {
        self.store = store
        self.navigator = navigator
        self.dream = dream
        self.actions = actions
        self.clock = clock
        self.calendar = calendar
        self._selection = State(initialValue: selection ?? navigator.lastSelection)
        self._onlyMissing = State(initialValue: onlyMissing || navigator.onlyMissing)
        self._showHistory = State(initialValue: showHistory)
    }

    private var drafts: [MemorySkill] { store.skills.filter(\.draft) }
    private var missing: Int { MemoryDisplay.missingCount(store.confirmed) + MemoryDisplay.missingCount(store.candidates) }

    private struct Library {
        let groups: [MemoryDisplay.Group]
        let candidates: [MemoryItem]
        let skills: [MemorySkill]
        let ids: [Selection]
        init(store: MemoryStore, query: String, onlyMissing: Bool, calendar: Calendar) {
            let filter = MemoryDisplay.Filter(query: query, onlyMissing: onlyMissing, calendar: calendar, sources: store.sources)
            groups = MemoryDisplay.groups(store.confirmed.filter(filter.includes))
            candidates = store.candidates.filter(filter.includes)
            skills = store.skills.filter(filter.includes).sorted { $0.draft && !$1.draft }
            ids = (groups.flatMap(\.items) + candidates).map { .item($0.id) } + skills.map { .skill($0.id) }
        }
    }

    var body: some View {
        let library = Library(store: store, query: navigator.query, onlyMissing: onlyMissing, calendar: calendar)
        let selected = selection.flatMap { library.ids.contains($0) ? $0 : nil } ?? library.ids.first
        let page = GeometryReader { geo in
            let inset = DS.Workspace.inset(geo.size.width)
            let width = geo.size.width - 2 * inset
            VStack(alignment: .leading, spacing: 0) {
                header(width: width)
                    .frame(height: 36)
                    .padding(.top, DS.Workspace.top).padding(.bottom, DS.Workspace.headerGap)
                if let historyIssue { historyNotice(historyIssue) }
                else if let message = store.message { notice(message) }
                if showOverview {
                    overview.padding(.bottom, 16)
                }
                if store.live && store.revision == 0 {
                    ProgressView("正在读取记忆…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let selected {
                    HStack(alignment: .top, spacing: width < 720 ? 24 : 37) {
                        list(library, selected: selected, narrow: width < 730)
                            .frame(width: min(348, floor(width * 0.45)))
                        detail(selected).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    empty
                }
            }
            .padding(.horizontal, inset).padding(.bottom, 18)
        }
        .background(DS.Workspace.paper)
        .foregroundStyle(DS.Workspace.ink)
        .frame(minWidth: 0, idealWidth: 858, maxWidth: .infinity, minHeight: 0, idealHeight: 680, maxHeight: .infinity)
        .onAppear {
            store.reload()
            resolveNavigation()
        }
        .onChange(of: store.revision) { _, _ in
            dismissRemovedRequest()
            resolveNavigation()
        }
        .onChange(of: navigator.target) { _, target in if target != nil { resolveNavigation() } }
        .onChange(of: navigator.selectedTarget) { _, target in if target != nil { resolveNavigation() } }
        .onChange(of: dream.running) { _, running in if !running { store.reload() } }
        .onChange(of: store.message) { _, text in if text != nil { historyIssue = nil } }
        .onChange(of: selected) { old, id in
            if selection != id { showHistory = false }
            dismissRemovedRequest()
            if let old, store.message == nil {
                let missing: Bool
                switch old {
                case .item(let key): missing = !(store.confirmed + store.candidates).contains { $0.id == key }
                case .skill(let key): missing = !store.skills.contains { $0.id == key }
                }
                if missing { store.say("原条目已变化或移除，请查看最新列表。", warning: true) }
            }
            if let request = pendingRequest, id != .item(request.item.id) { pendingRequest = nil }
            if let issue = historyIssue, id != .item(issue.item.id) { historyIssue = nil }
            navigator.lastSelection = id
        }
        .onChange(of: onlyMissing) { _, value in navigator.onlyMissing = value }
        return confirmations(page)
    }

    // 三个确认框和它们的标题单独放：都接在 body 那一长串后面时，Swift 6.3（macOS 26 的命令行工具）推不出类型，编不过
    private var deleteTitle: String {
        guard let pending = pendingDelete else { return "" }
        return "删除「\(pending.item.title)」？"
    }
    private var discardTitle: String {
        guard let skill = pendingDiscard else { return "" }
        return "不要技能草稿「\(skill.name)」？"
    }
    private var undoTitle: String {
        guard let undo = pendingUndo else { return "" }
        let day: String = MemoryDisplay.day(undo.entry.at, calendar: calendar)
        return "撤销\(day)那次对「\(undo.title)」的改动？"
    }

    private func confirmations(_ page: some View) -> some View {
        page
        .confirmationDialog(deleteTitle,
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { pending in
            Button("删除", role: .destructive) { store.delete(pending.item, lifetime: pending.lifetime) }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("从记忆列表中移除这条内容。原对话会保留。")
        }
        .confirmationDialog(discardTitle,
                            isPresented: Binding(get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }),
                            presenting: pendingDiscard) { skill in
            Button("移到废纸篓", role: .destructive) { store.discard(skill) }
            Button("取消", role: .cancel) { pendingDiscard = nil }
        }
        .confirmationDialog(undoTitle,
                            isPresented: Binding(get: { pendingUndo != nil }, set: { if !$0 { pendingUndo = nil } }),
                            presenting: pendingUndo) { undo in
            Button("撤销这一次", role: .destructive) { store.undo(undo.entry, title: undo.title, calendar: calendar) }
            Button("取消", role: .cancel) { pendingUndo = nil }
        } message: { _ in
            Text("只退回那一次对这条记忆的改动，包括文件、索引行和一起写下的证据。后来又改过时会提示冲突。撤销本身也会记录一次。")
        }
    }

    private func resolveNavigation() {
        if let next = navigator.resolve(in: store) {
            beforeFilter = nil
            beforeFilterTop = nil
            onlyMissing = false
            select(next)
        }
    }

    private func dismissRemovedRequest() {
        guard let request = pendingRequest,
              !(store.confirmed + store.candidates).contains(where: { $0.id == request.item.id }) else { return }
        pendingRequest = nil
        store.say("原条目已变化或移除，请求未发送。", warning: true)
    }

    private func notice(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: store.messageIsWarning ? "exclamationmark.triangle" : "checkmark.circle")
            Text(verbatim: text).font(DS.Workspace.caption).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button { store.message = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .foregroundStyle(DS.Workspace.accent)
        .padding(.bottom, 12)
        .task(id: text) {
            guard !store.messageIsWarning else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled && store.message == text { store.message = nil }
        }
    }

    private func historyNotice(_ issue: HistoryIssue) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
            Text(issue.retried ? "仍未发送。请先确认记录目录和原文件已恢复，再重新核对。"
                               : "无法核实对话记录，未发送。请核对记录文件和目录。")
                .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let path = issue.directory {
                Button("在访达中显示") {
                    // 文件可能已被替换。只定位重新核实过的上级目录，不打开冲突文件。
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    guard actions.verifiedDirectory() == path, MemoryFolder(url) != nil else {
                        historyIssue = HistoryIssue(item: issue.item, directory: nil, retried: true)
                        return
                    }
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Button("重新核对") {
                let action = MemoryDisplay.evidenceAction(store.sources, item: issue.item, exists: actions.conversationExists)
                askEvidence(issue.item, action: action)
            }
            Button { historyIssue = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 12)
    }

    private func toggleEvidenceFilter() {
        if onlyMissing {
            onlyMissing = false
            if let beforeFilter { select(beforeFilter) }
            beforeFilter = nil
            if let row = beforeFilterTop {
                DispatchQueue.main.async { topRow = row }
            }
            beforeFilterTop = nil
        } else {
            beforeFilter = selection ?? navigator.lastSelection
            beforeFilterTop = topRow
            onlyMissing = true
        }
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: width < 710 ? 6 : 12) {
            WorkspaceHeading("记忆")
            if let back = actions.returnToReport {
                Button(action: back) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        if width >= 760 { Text("返回事项与日报") }
                    }
                }.fixedSize().accessibilityLabel("返回事项与日报").help("返回事项与日报")
            }
            Spacer(minLength: 0)
            Button {
                if let open = actions.openReportSettings { open() }
                else { showDreamSettings = true }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                    Text("整理设置")
                }
                .frame(height: 34).contentShape(Rectangle())
            }
            .fixedSize().accessibilityLabel("整理设置").help(dream.schedule.explanation)
            .accessibilityIdentifier("memory.schedule")
            .popover(isPresented: $showDreamSettings, arrowEdge: .bottom) {
                MemorySchedule(dream: dream) { enabled, hour in
                    let message = dream.save(enabled: enabled, hour: hour)
                    showDreamSettings = false
                    store.say(message)
                }
            }
            if missing > 0 || onlyMissing {
                Button(action: toggleEvidenceFilter) {
                    HStack(spacing: 5) {
                        Image(systemName: onlyMissing ? "xmark.circle.fill" : "line.3.horizontal.decrease.circle")
                        Text("缺少证据 \(missing)")
                    }
                    .padding(.horizontal, 9).frame(height: 31)
                    .foregroundStyle(onlyMissing ? DS.Workspace.accent : DS.Workspace.secondary)
                    .background(onlyMissing ? DS.Workspace.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DS.Workspace.line))
                }
                .fixedSize().accessibilityIdentifier("memory.missing")
                .accessibilityLabel(onlyMissing ? "清除缺少证据筛选" : "只看缺少证据的 \(missing) 条记忆")
                .accessibilityAddTraits(onlyMissing ? .isSelected : [])
            }
            Menu {
                Button(showOverview ? "收起统计" : "记忆统计") { showOverview.toggle() }
                Divider()
                Button("现在整理", action: actions.runDream).disabled(dream.running)
                Button("查看日报", action: actions.openDaily)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .medium))
                    .foregroundStyle(DS.Workspace.secondary).frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("更多记忆操作").help("统计与整理记录")
            WorkspaceSearchField(placeholder: "搜索记忆、来源或原话", text: $navigator.query)
        }
        .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
    }

    // MARK: 概览

    private var overview: some View {
        GeometryReader { geo in
            overviewCards(compact: geo.size.width < 620)
        }
        .frame(height: typeSegments.count > 5 ? 178 : 158)
    }

    private func overviewCards(compact: Bool) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            // 构成：环形图 + 图例（窄的时候只留环形图）
            DSChartCard(title: "记忆构成") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: typeSegments, centerLabel: "条记忆")
                        .frame(width: 88, height: 88)
                    if !compact { DSLegend(items: typeSegments, spacing: typeSegments.count > 4 ? 3 : DS.Space.s) }
                }
            }
            .frame(width: compact ? 122 : 248)
            .dsAppear(0)

            // 活跃：近 14 天柱状图
            DSChartCard(title: "近 14 天改动", trailing: "共 \(store.activity.reduce(0, +)) 处") {
                DSBarChart(values: store.activity, startLabel: dayLabel(daysAgo: store.activity.count - 1), height: 74)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)

            // 状态：证据、没有证据（点了只看这些）、草稿、整理
            VStack(alignment: .leading, spacing: DS.Space.m) {
                // 三个数各带一点内边距（「没有证据」选中时的底色不贴着旁边的数），整排往外挪回去，和下面的字左对齐
                HStack(spacing: 0) {
                    DSStat(value: store.caseCount, label: "证据")
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                    DSStat(value: missing, label: "没有证据", tone: .warn)
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                        .dsHoverRow(selected: onlyMissing)
                        .onTapGesture { if missing > 0 || onlyMissing { withAnimation(DS.Motion.snappy) { toggleEvidenceFilter() } } }
                        .help(onlyMissing ? "点一下显示全部" : missing > 0 ? "点一下只看没有证据的" : "每条记忆都有证据")
                    DSStat(value: drafts.count, label: "技能草稿", tone: .accent)
                        .padding(.horizontal, DS.Space.xs).padding(.vertical, 2)
                }
                .padding(.horizontal, -DS.Space.xs).padding(.vertical, -2)
                HStack(spacing: DS.Space.s) {
                    DSStatusDot(tone: dream.running ? .accent : (dream.schedule.active ? .ok : .neutral), pulsing: dream.running)
                    Text(dreamStatus).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(2)
                        .contentTransition(.opacity)
                        .animation(DS.Motion.quick, value: dreamStatus)
                }
                Spacer(minLength: 0)
                HStack(spacing: DS.Space.xs) {
                    Button("现在整理", action: actions.runDream).buttonStyle(.dsPrimary).disabled(dream.running)
                    Button("收起") { showOverview = false }.buttonStyle(.dsGhost)
                }
            }
            .frame(width: compact ? 196 : 216)
            .frame(maxHeight: .infinity, alignment: .top)
            .dsSurface(padding: DS.Space.l)
            .dsAppear(2)
        }
    }

    private var typeSegments: [(label: String, value: Int, tone: DS.Tone)] {
        // 统计始终覆盖全部记忆，左栏计数跟随搜索及缺证筛选。
        var segments = MemoryDisplay.groups(store.confirmed).map {
            ($0.id.label.title, $0.items.count, $0.id.label.tone)
        }
        if !store.candidates.isEmpty { segments.append(("候选", store.candidates.count, .neutral)) }
        return segments
    }

    private func dayLabel(daysAgo: Int) -> String {
        let d = calendar.date(byAdding: .day, value: -daysAgo, to: clock()) ?? clock()
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    private var dreamStatus: String {
        dream.status(now: clock(), calendar: calendar)
    }

    private func list(_ library: Library, selected: Selection, narrow: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("memory.first")
                    ForEach(library.groups) { group in
                        let label = group.id.label
                        groupTitle(label.title, symbol: label.symbol, tone: label.tone, count: group.items.count)
                            .padding(.top, group.id == library.groups.first?.id ? 0 : 20)
                        ForEach(group.items) { item in
                            memoryRow(item, selected: selected, narrow: narrow)
                        }
                    }
                    if !library.candidates.isEmpty {
                        groupTitle("候选记忆", symbol: "clock", tone: .neutral, count: library.candidates.count)
                            .padding(.top, library.groups.isEmpty ? 0 : 20)
                        ForEach(library.candidates) { item in
                            memoryRow(item, selected: selected, narrow: narrow)
                        }
                    }
                    if !library.skills.isEmpty {
                        groupTitle("技能", symbol: "wand.and.stars", tone: .neutral, count: library.skills.count)
                            .padding(.top, library.groups.isEmpty && library.candidates.isEmpty ? 0 : 20)
                        ForEach(library.skills) { skill in
                            let key = Selection.skill(skill.id)
                            MemoryListRow(title: skill.name, symbol: skill.draft ? "doc.badge.ellipsis" : "checkmark.seal",
                                          note: skill.draft ? "草稿" : "已采用", date: "", selected: selected == key) {
                                select(key)
                            }
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition(id: $topRow, anchor: .top)
            .onAppear {
                // 首次布局完成才有可滚动范围，深链到折叠线以下也要露出选中项。
                if selected != library.ids.first { DispatchQueue.main.async { proxy.scrollTo(selected.rowID) } }
            }
            .onChange(of: selected) { _, id in
                if id == library.ids.first { proxy.scrollTo("memory.first", anchor: .top) }
                else { proxy.scrollTo(id.rowID) }
            }
            .onChange(of: navigator.query) { _, _ in
                if selected == library.ids.first { proxy.scrollTo("memory.first", anchor: .top) }
                else { proxy.scrollTo(selected.rowID) }
            }
            .onMoveCommand { direction in
                guard let index = library.ids.firstIndex(of: selected) else { return }
                let next = index + (direction == .up ? -1 : direction == .down ? 1 : 0)
                if next != index && library.ids.indices.contains(next) { select(library.ids[next]) }
            }
        }
    }

    private func select(_ id: Selection) {
        pendingRequest = nil
        historyIssue = nil
        showHistory = false
        selection = id
        navigator.lastSelection = id
    }

    private func groupTitle(_ text: String, symbol: String, tone: DS.Tone, count: Int) -> some View {
        HStack(spacing: DS.Workspace.rowGap) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: DS.Workspace.icon).foregroundStyle(tone.color).accessibilityHidden(true)
            Text(text).font(DS.Workspace.section)
            Text(String(count)).font(DS.Workspace.control.monospacedDigit()).foregroundStyle(DS.Workspace.muted)
        }
        .frame(height: 22).padding(.bottom, 7)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func memoryRow(_ item: MemoryItem, selected: Selection, narrow: Bool) -> some View {
        let key = Selection.item(item.id)
        return MemoryListRow(title: item.title, symbol: item.isCandidate ? "clock" : "doc.text",
                             note: item.unlinked ? "未关联" : (item.evidence.has ? "" : "缺少证据"),
                             date: MemoryDisplay.dateLabel(MemoryDisplay.firstDate(item, sources: store.sources), calendar: calendar),
                             selected: selected == key, narrow: narrow) {
            select(key)
        }
        .contextMenu {
            Button("查看历史") { select(key); showHistory = true }
            if item.isCandidate && !item.unlinked { Button("确认并交给 AI…") { select(key); promote(item) } }
            if item.file != nil { Button("在访达中显示") { reveal(item) } }
            if !item.unlinked {
                Button("删除…", role: .destructive) { confirmDelete(item) }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if !navigator.query.isEmpty || onlyMissing {
            VStack(spacing: 10) {
                Text(navigator.query.isEmpty ? "每条记忆都有证据" : "没有匹配的记忆")
                    .font(DS.Workspace.body).foregroundStyle(DS.Workspace.muted)
                Button(navigator.query.isEmpty ? "显示全部" : "清除搜索") {
                    if navigator.query.isEmpty { toggleEvidenceFilter() } else { navigator.query = "" }
                }
                .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
            }
            .frame(maxWidth: 348).padding(.top, 34)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "brain.head.profile").font(.system(size: 28)).foregroundStyle(DS.Workspace.muted)
                Text("还没有记忆").font(.system(size: 18, weight: .semibold))
                Text("和 AI 助手对话后，可以在这里查看整理出的偏好和项目约定。")
                    .multilineTextAlignment(.center)
                    .font(DS.Workspace.body).lineSpacing(5).foregroundStyle(DS.Workspace.muted)
                    .frame(maxWidth: 330)
            }
            .frame(maxWidth: .infinity).padding(.top, 126)
        }
    }

    @ViewBuilder private func detail(_ selected: Selection) -> some View {
        if let request = pendingRequest, selected == .item(request.item.id) {
            requestPreview(request)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch selected {
                    case .item(let id):
                        if let item = (store.confirmed + store.candidates).first(where: { $0.id == id }) {
                            itemDetail(item)
                        }
                    case .skill(let id):
                        if let skill = store.skills.first(where: { $0.id == id }) {
                            skillDetail(skill)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 18))
            }
            .id(selected).id(showHistory)
        }
    }

    private func detailHeader(_ label: String, delete: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            Text(label).font(DS.Workspace.body.weight(.semibold)).foregroundStyle(DS.Workspace.ink)
            Spacer(minLength: 0)
            Button(showHistory ? "返回详情" : "历史") { showHistory.toggle() }
                .font(DS.Workspace.caption)
                .help("查看原文、来源和修改记录")
                .accessibilityIdentifier("memory.history")
            if let delete {
                Button(action: delete) {
                    Image(systemName: "trash").font(.system(size: 14)).frame(width: 32, height: 32)
                }
                .accessibilityLabel(label == "已确认" ? "删除记忆" : "删除" + label)
                .help(label == "已确认" ? "删除记忆" : "删除" + label)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(DS.Workspace.muted)
        .frame(height: 32).padding(.bottom, 12)
    }

    private func itemDetail(_ item: MemoryItem) -> some View {
        let origin = MemoryDisplay.origin(item, sources: store.sources, exists: actions.conversationExists)
        let sourceDate = MemoryDisplay.firstDate(item, sources: store.sources)
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(item.isCandidate ? "候选" : "已确认", delete: item.unlinked ? nil : { confirmDelete(item) })
            if showHistory {
                itemHistory(item)
            } else {
                article(item)
                if let origin {
                    HStack {
                        Text("来源").font(DS.Workspace.body.weight(.semibold))
                        Spacer()
                        Text(MemoryDisplay.dateLabel(sourceDate, calendar: calendar)).font(DS.Workspace.caption)
                            .monospacedDigit().foregroundStyle(DS.Workspace.muted)
                    }
                    .frame(height: 22).padding(.top, 18)
                    paragraph(origin.text).padding(.top, 6)
                }
                if !item.unlinked && (origin?.conversation != nil || !item.evidence.has || item.isCandidate) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { itemButtons(item, conversation: origin?.conversation) }
                        VStack(spacing: 10) { itemButtons(item, conversation: origin?.conversation) }
                    }
                    .padding(.top, 17)
                }
            }
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(verbatim: text).font(DS.Workspace.body).lineSpacing(7)
            .foregroundStyle(DS.Workspace.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 26, alignment: .leading)
            .textSelection(.enabled)
    }

    private func article(_ item: MemoryItem) -> some View {
        let body = MemoryDisplay.splitFrontmatter(item.text).body
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: item.title).font(.system(size: 17, weight: .semibold)).tracking(0.4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 27, alignment: .leading).textSelection(.enabled)
            if !body.isEmpty {
                MarkdownText(text: body.replacingOccurrences(of: "~", with: "\\~"))
                    .font(DS.Workspace.body).tracking(0.4).lineSpacing(7).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 20, alignment: .leading)
                    .padding(.trailing, 5)
                    .padding(.vertical, 3)
                    .padding(.top, 6)
            } else if !item.summary.isEmpty {
                paragraph(item.summary).padding(.top, 6)
            }
            if item.evidence.has {
                Text("证据").font(DS.Workspace.body.weight(.semibold))
                    .frame(height: 22).padding(.top, 22)
                if item.evidence.byName {
                    Text("按名称匹配，候选没有写明证据路径。").font(DS.Workspace.caption)
                        .foregroundStyle(DS.Workspace.secondary).padding(.top, 6)
                }
                ForEach(item.evidence.files, id: \.self) { file in
                    let evidence = item.evidenceTexts[file]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    MarkdownText(text: evidence.isEmpty ? "没有读到这份证据的正文。" : evidence.replacingOccurrences(of: "~", with: "\\~"))
                        .font(DS.Workspace.body).tracking(0.4).lineSpacing(7).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 3).padding(.leading, 15)
                        .overlay(alignment: .leading) { Rectangle().fill(DS.Color.accent).frame(width: 2) }
                        .padding(.top, 9).help("cases/" + file)
                }
            }
        }
        .padding(21)
        .frame(maxWidth: .infinity, minHeight: item.evidence.has ? 235 : 0, alignment: .topLeading)
        .background(DS.Workspace.paper, in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder private func itemButtons(_ item: MemoryItem, conversation: UUID?) -> some View {
        if let id = conversation {
            MemoryAction("打开原对话", symbol: "bubble.left") { openConversation(id) }
                .contextMenu { Button("在记录中查看") { actions.showConversation(id) } }
        }
        if !item.evidence.has {
            let action = MemoryDisplay.evidenceAction(store.sources, item: item, exists: actions.conversationExists)
            MemoryAction(action == .backfill ? "让 AI 补充证据" : "让 AI 查找来源", accent: true) {
                askEvidence(item, action: action)
            }
        } else if item.isCandidate {
            MemoryAction("确认并交给 AI", accent: true) { promote(item) }
        }
    }

    private func openConversation(_ id: UUID) {
        guard actions.conversationExists(id) else {
            store.say("找不到原对话。", warning: true)
            return
        }
        actions.openConversation(id)
    }

    private func confirmDelete(_ item: MemoryItem) {
        pendingDelete = (item, MemoryDisplay.lifetime(item, sources: store.sources))
    }

    private func reveal(_ item: MemoryItem) {
        guard let file = item.file, MemoryFolder.memoryName(file),
              (try? MemoryFolder(store.dir)?.data(file)) == Data(item.text.utf8) else {
            store.say("未关联，无法核实原文件。", warning: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([store.dir.appendingPathComponent(file)])
    }

    private func itemHistory(_ item: MemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: item.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            if !item.summary.isEmpty { paragraph(item.summary) }
            if item.unlinked {
                paragraph("未关联，无法核实原文件。请先核对索引和文件位置。")
            } else {
                history(own: item.keys, lineage: item.lineage, title: item.title,
                        life: MemoryDisplay.lifetime(item, sources: store.sources), first: item.gitFirst)
            }
            if !item.unlinked && !item.evidence.has {
                let state = MemoryDisplay.writerState(store.sources, item: item, exists: actions.conversationExists)
                MemoryNoticeBox(title: MemoryDisplay.noEvidenceTitle(item), lines: MemoryDisplay.noEvidenceLines(item, state: state))
            }
            if !item.unlinked && item.isCandidate {
                MemoryAction("确认并交给 AI", accent: true) { promote(item) }
            }
            if !item.text.isEmpty || !item.evidence.files.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 14) {
                        if !item.text.isEmpty {
                            MemoryDetailSection(title: "原文", trailing: MemoryDisplay.categoryTitle(item)) {
                                fileBody(item.text, file: item.file)
                            }
                        }
                        ForEach(item.evidence.files, id: \.self) { file in
                            MemoryDetailSection(title: "cases/" + file) {
                                fileBody(item.evidenceTexts[file] ?? "")
                            }
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("原文与文件").font(DS.Workspace.control)
                }
                .accessibilityIdentifier("memory.files")
            }
            if item.file != nil {
                MemoryAction("在访达中显示", symbol: "folder") { reveal(item) }
            }
        }
    }

    private func history(own: [String], lineage: [String], title: String,
                         life: MemoryDisplay.Lifetime, first: MemoryGitFirst? = nil) -> some View {
        let rows = MemoryDisplay.sourceRows(store.sources, own: own, lineage: lineage, now: clock(), calendar: calendar,
                                            exists: actions.conversationExists)
        return MemoryDetailSection(title: "来源与修改记录", trailing: MemoryDisplay.sourceTrailing(rows)) {
            VStack(alignment: .leading, spacing: 8) {
                if life.writer == nil {
                    MemoryUnknownSource(detail: life.uncertain ? "未关联，无法核实本次新增的来源。以下为同名条目的历史记录。" : MemoryDisplay.unknownDetail(hasLater: !rows.isEmpty),
                                        inferred: MemoryDisplay.inferred(life.clue(first), now: clock(), calendar: calendar))
                }
                ForEach(rows) { row in
                    MemorySourceRowView(row: row, onOpen: openConversation, onUndo: row.undo.map { entry in
                        { pendingUndo = (entry, title) }
                    })
                    .contextMenu {
                        if let id = row.conversation {
                            Button("打开原对话") { openConversation(id) }
                            Button("在记录中查看") { actions.showConversation(id) }
                        }
                        if let entry = row.undo { Button("撤销这一次…") { pendingUndo = (entry, title) } }
                    }
                }
            }
            .padding(.horizontal, -8)
        }
    }

    private func skillDetail(_ skill: MemorySkill) -> some View {
        let origin = MemoryDisplay.origin(skill, sources: store.sources, exists: actions.conversationExists)
        return VStack(alignment: .leading, spacing: 14) {
            detailHeader(skill.draft ? "技能草稿" : "已采用技能", delete: skill.draft ? { pendingDiscard = skill } : nil)
            Text(verbatim: skill.name).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            if showHistory {
                history(own: [], lineage: skill.keys, title: skill.name, life: MemoryDisplay.lifetime(skill, sources: store.sources))
            } else if !skill.summary.isEmpty {
                paragraph(skill.summary)
            }
            fileBody(skill.text)
            if !showHistory, let origin {
                VStack(alignment: .leading, spacing: 6) {
                    Text("来源").font(DS.Workspace.body.weight(.semibold))
                    paragraph(origin.text)
                }
                if let id = origin.conversation {
                    MemoryAction("打开原对话", symbol: "bubble.left") { openConversation(id) }
                        .contextMenu { Button("在记录中查看") { actions.showConversation(id) } }
                }
            }
            if skill.draft {
                Text("采用后会链接到 Claude、Codex 和 Pi 的技能目录。")
                    .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                MemoryAction("采用技能", accent: true) { store.adopt(skill) }
            }
            MemoryAction("在访达中显示", symbol: "folder") {
                guard store.matches(skill) else {
                    store.say("未关联，无法核实当前技能。", warning: true)
                    return
                }
                NSWorkspace.shared.activateFileViewerSelecting([skill.url])
            }
        }
    }

    /// 文件正文（去掉 frontmatter），底下一行文件名和改于哪天
    private func fileBody(_ text: String, file: String? = nil) -> some View {
        let (meta, body) = MemoryDisplay.splitFrontmatter(text)
        let info = [file, meta["modified"].map { "改于 " + String($0.prefix(10)) }].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            // ~/路径 里的 ~ 成对出现会被 Markdown 当成删除线：转义掉
            MarkdownText(text: body.isEmpty ? "（没有正文）" : body.replacingOccurrences(of: "~", with: "\\~"))
                .font(DS.Workspace.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !info.isEmpty {
                Text(info).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            }
        }
        .padding(DS.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(padding: DS.Space.m)
    }

    private func promote(_ item: MemoryItem) {
        historyIssue = nil
        pendingRequest = Request(item: item, lifetime: MemoryDisplay.lifetime(item, sources: store.sources), title: "将候选转为正式记忆",
            prompt: "把 \(AgentMemory.displayRoot)/memory/LEARNING.md 里的候选「\(item.title)」升进 MEMORY：按【记忆】的格式写成记忆文件（名字不变）、在 MEMORY.md 加一行索引、从 LEARNING.md 删掉那一行，在 cases/ 里记一份证据，写明是用户在设置页手动确认的。原行：\(item.line)")
    }

    private func askEvidence(_ item: MemoryItem, action: MemoryDisplay.EvidenceAction) {
        let life = MemoryDisplay.lifetime(item, sources: store.sources)
        guard (store.confirmed + store.candidates).contains(item), store.matches(item, lifetime: life) else {
            sourceChanged()
            return
        }
        guard let reference = actions.reference(for: action, writer: life.writer) else {
            recordChanged(item, action: action)
            return
        }
        historyIssue = nil
        store.message = nil
        switch reference {
        case .records(let paths):
            guard let writer = life.writer else { sourceChanged(); return }
            pendingRequest = Request(item: item, lifetime: life, title: "补充证据",
                prompt: MemoryDisplay.backfillPrompt(item, writer: writer, recordPath: { paths[$0] }, calendar: calendar),
                reference: reference)
        case .directory(let directory):
            pendingRequest = Request(item: item, lifetime: life, title: "查找来源",
                prompt: MemoryDisplay.investigatePrompt(item, sources: store.sources, historyDir: directory,
                                                        calendar: calendar, now: clock()),
                reference: reference)
        }
    }

    private func sourceChanged() {
        historyIssue = nil
        store.say("这条记忆或来源已经变化，请核对后再试。", warning: true)
        store.reload()
    }

    private func recordChanged(_ item: MemoryItem, action: MemoryDisplay.EvidenceAction) {
        let folder = action == .backfill ? actions.verifiedDirectory() : nil
        historyIssue = HistoryIssue(item: item, directory: folder, retried: historyIssue != nil)
        store.message = nil
    }

    private func requestPreview(_ request: Request) -> some View {
        MemoryRequestPreview(title: request.title, type: MemoryDisplay.categoryTitle(request.item),
                             text: request.prompt, cancel: { pendingRequest = nil }) {
            guard pendingRequest?.id == request.id else { return }
            pendingRequest = nil
            guard store.matches(request.item, lifetime: request.lifetime),
                  (store.confirmed + store.candidates).contains(request.item),
                  MemoryDisplay.lifetime(request.item, sources: store.sources) == request.lifetime else {
                sourceChanged()
                return
            }
            if let reference = request.reference {
                let current = MemoryDisplay.evidenceAction(store.sources, item: request.item, exists: actions.conversationExists)
                guard current == reference.action, actions.reference(for: current, writer: request.lifetime.writer) == reference else {
                    recordChanged(request.item, action: reference.action)
                    return
                }
            }
            actions.askAgent(request.prompt)
            store.say("已请求 AI 处理「\(request.item.title)」")
        }
        .id(request.id)
    }
}

private struct MemoryRequestPreview: View {
    let title: String
    let type: String
    let text: String
    let cancel: () -> Void
    let confirm: () -> Void
    @State private var position = Position.whole

    private enum Position { case whole, more, end }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("将发给 AI").font(.system(size: 17, weight: .semibold))
                Spacer()
                Text(type).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            }
            Text(title + " · 确认后会开启新对话。").font(DS.Workspace.control)
                .foregroundStyle(DS.Workspace.secondary)
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView {
                        Text(verbatim: text).font(DS.Workspace.body)
                            .textSelection(.enabled).lineSpacing(6)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.vertical, 3)
                            .background {
                                GeometryReader { body in
                                    let frame = body.frame(in: .named("memory.prompt"))
                                    let height = viewport.size.height + 1
                                    let edge: Position = frame.height <= height ? .whole : frame.maxY <= height ? .end : .more
                                    Color.clear.onChange(of: edge, initial: true) { _, value in position = value }
                                }
                            }
                            .id("prompt")
                    }
                    .coordinateSpace(name: "memory.prompt")
                    .scrollIndicators(.visible)
                    .mask {
                        VStack(spacing: 0) {
                            if position == .end {
                                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 20)
                            }
                            Color.black
                            if position == .more {
                                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 20)
                            }
                        }
                    }
                }
                .padding(.vertical, 13)
                .background(DS.Workspace.paper, in: RoundedRectangle(cornerRadius: 12))
                HStack(spacing: 8) {
                    if position != .whole {
                        Button(position == .end ? "返回开头" : "查看末尾") {
                            proxy.scrollTo("prompt", anchor: position == .end ? .top : .bottom)
                        }
                        .buttonStyle(.plain).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.accent)
                    }
                    Spacer(minLength: 0)
                    Button("取消", action: cancel).buttonStyle(.dsSecondary).keyboardShortcut(.cancelAction)
                    Button("确认交给 AI", action: confirm).buttonStyle(.dsPrimary)
                }
            }
        }
        .padding(16)
        .foregroundStyle(DS.Workspace.ink)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}
