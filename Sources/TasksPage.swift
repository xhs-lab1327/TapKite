// TasksPage.swift — 设置 · 自动任务：我让它盯着哪些事、定了哪些点；它每次跑得怎么样；现在有没有在跑；哪条没跑顺、要我处理
//
// 数据全从 TaskStore（定义、运行状态；运行记录、探针检查按任务取，顶部统计用它的 runStats，见 TasksPageRecords）和 TaskScheduler（正在跑的、排着的）来，界面不另存一份。
// 「从这些数据算出要显示什么」都在 TasksDisplay 里，是纯函数（TasksPageTests 直接测）；下面的视图拆成小块，只管摆；点开一条的右栏在 TaskDetailView。
// 这一页不碰 SettingsModel、Coordinator：要跳的页、要打开的对话、后台整理的状态由设置窗口传进来（TasksPageHost），
// 测试和离屏渲染只编任务那几层加设计系统就够。
// 由现有 AI 会话创建，支持语音或打字。这里只提供指引，不私自添加任务。
import SwiftUI

// MARK: - 页面

/// 要跳的页、要打开的对话：设置窗口给（这一页自己不认识 SettingsModel、Coordinator）
struct TasksPageActions {
    /// 点内置的「后台整理记忆」
    var openMemory: () -> Void = {}
    /// 打开那次运行存下的对话（放回屏幕上，和菜单栏「最近对话」一样）
    var openConversation: (UUID) -> Void = { _ in }
    /// 在对话记录页里看那次的对话
    var showConversation: (UUID) -> Void = { _ in }
    /// 对话记录还在不在（删掉了、当时没开记录的不给点）
    var conversationExists: (UUID) -> Bool = { _ in true }
    /// 只根据具体运行记录里的 UUID 读取正文。
    var conversation: (UUID) -> ConversationRecord? = { _ in nil }
    /// 进入现有的 AI 打字面板，不自动提交。
    var startTextTask: (() -> Void)? = nil
    var unsupportedService: String?
    var openService: (() -> Void)?
}

/// 全局搜索只指定详情页。任务可能在搜索期间被移除，显示时仍以当前清单为准。
final class TasksPageNavigator: ObservableObject {
    static let shared = TasksPageNavigator()
    @Published var target: UUID?
}

/// 标题和计划打开单个任务；结果和开关各自独立。总开关、统计和内置任务在「任务设置」中。
struct TasksPage: View {
    @ObservedObject var store: TaskStore
    @ObservedObject var scheduler: TaskScheduler
    @Binding var autoRun: Bool
    var dream: TasksDisplay.Dream
    var actions: TasksPageActions

    @ObservedObject private var navigator = TasksPageNavigator.shared
    @State private var selection: UUID?
    @State private var missingTask = false
    @State private var order: [UUID]
    @State private var expanded: Set<UUID>
    @State private var showingSettings = false
    @State private var showingCreation = false
    @State private var records = TasksPageRecords()
    @State private var pendingDelete: TapKiteTask?
    @State private var removalError: (task: TapKiteTask?, issue: TaskRemovalFailure)?

    static let recentRuns = 8

    init(store: TaskStore = .shared, scheduler: TaskScheduler = .shared, autoRun: Binding<Bool>, dream: TasksDisplay.Dream,
         actions: TasksPageActions = TasksPageActions(), selection: UUID? = nil, expanded: Set<UUID> = []) {
        self.store = store
        self.scheduler = scheduler
        self._autoRun = autoRun
        self.dream = dream
        self.actions = actions
        self._selection = State(initialValue: selection)
        self._expanded = State(initialValue: expanded)
        self._order = State(initialValue: TasksDisplay.order(store.tasks))
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            GeometryReader { geo in
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .frame(height: 36).padding(.top, DS.Workspace.top).padding(.bottom, DS.Workspace.headerGap)
                    serviceNotice
                    if let removalError { removalNotice(removalError.task, issue: removalError.issue) }
                    content(now: store.clock.now(), calendar: store.clock.calendar)
                }
                .padding(.horizontal, DS.Workspace.inset(geo.size.width))
                .padding(.bottom, 18)
            }
        }
        .foregroundStyle(DS.Workspace.ink)
        .background(DS.Workspace.paper)
        .frame(minWidth: 0, idealWidth: 858, maxWidth: .infinity, minHeight: 0, idealHeight: 680, maxHeight: .infinity, alignment: .top)
        .onAppear {
            reloadRecords()
            if let issue = store.removalIssue { removalError = (nil, issue) }
        }
        .onChange(of: store.tasks.map(\.id)) { _, ids in
            // 原地暂停和恢复不会跳走，只有任务增删时才重排。
            order = TasksDisplay.order(store.tasks)
            expanded.formIntersection(ids)
            if let selection, !ids.contains(selection) { self.selection = nil }
            reloadRecords()
        }
        .onChange(of: store.recordsVersion) { _, _ in reloadRecords() }
        .onChange(of: navigator.target, initial: true) { _, id in
            guard let id else { return }
            navigator.target = nil
            guard store.task(id) != nil else { missingTask = true; return }
            showingSettings = false
            selection = id
        }
        .alert("这条任务已不在清单中", isPresented: $missingTask) { Button("知道了") {} }
        .onChange(of: selection) { _, _ in records.reloadDetail(store, selection: selection) }
        .onChange(of: showingSettings) { _, visible in if visible { records.reloadStats(store) } }
        .confirmationDialog(pendingDelete.map { "将「\(TaskStore.clip($0.def.utterance, 24))」移到废纸篓？" } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { task in
            Button("移到废纸篓", role: .destructive) { delete(task) }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("移除后任务不再运行。任务目录中的运行记录、检查记录、探针脚本和其他文件会一起移到废纸篓。已保存的结果对话仍保留在「记录」中。")
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            WorkspaceHeading("自动任务")
            Spacer(minLength: 0)
            if selection != nil || showingSettings {
                Button {
                    selection = nil
                    showingSettings = false
                } label: {
                    Label("返回任务列表", systemImage: "chevron.left")
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("tasks.back")
            } else {
                Button {
                    if let start = actions.startTextTask { start() }
                    else { showingCreation = true }
                } label: {
                    Label("新建任务", systemImage: "plus").frame(minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityIdentifier("tasks.create")
                .popover(isPresented: $showingCreation, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("请 AI 新建任务").font(DS.Workspace.section)
                        Text("直接打字，告诉 AI 什么时候做、要做什么，无需麦克风。").font(DS.Workspace.body)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(TasksDisplay.emptyDetail).font(DS.Workspace.body)
                            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(DS.Workspace.ink)
                    .frame(width: 320, alignment: .leading).padding(20)
                }
                Button { showingSettings = true } label: {
                    Label("任务设置", systemImage: "slider.horizontal.3").frame(minHeight: 36).contentShape(Rectangle())
                }
                .help("允许在后台自动运行、近 7 天统计和内置任务")
                .accessibilityIdentifier("tasks.settings")
            }
        }
        .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
    }

    @ViewBuilder private func content(now: Date, calendar: Calendar) -> some View {
        if showingSettings {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("任务设置").font(DS.Workspace.section)
                    TasksOverview(overview: TasksDisplay.overview(tasks: store.tasks, stats: records.stats),
                                  statusLine: TasksDisplay.statusLine(autoRun: autoRun, tasks: store.tasks, now: now, calendar: calendar),
                                  startLabel: TasksDisplay.dayLabel(daysAgo: 6, now: now, calendar: calendar),
                                  autoRun: $autoRun)
                    Button(action: actions.openMemory) {
                        TaskBuiltinRow(builtin: TasksDisplay.dreamRow(dream, now: now, calendar: calendar), showTag: true)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let id = selection, let task = store.task(id) {
            detail(task, now: now, calendar: calendar)
        } else {
            if !autoRun {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle")
                    Text("已暂停后台自动运行").font(DS.Workspace.body)
                    Spacer()
                    Button("恢复自动运行") { autoRun = true }.buttonStyle(.dsSecondary)
                }
                .foregroundStyle(DS.Workspace.accent)
                .padding(12).background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 12)
            }
            if scheduler.current != nil || !scheduler.queue.isEmpty {
                activityBar.padding(.bottom, 12)
            }
            ScrollView {
                if TasksDisplay.isEmpty(store.tasks) {
                    Text("试着用 AI 手势说「每周五下午四点整理本周进展」。")
                        .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 22)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(order, id: \.self) { id in
                            if let task = store.task(id) {
                                card(task, now: now, calendar: calendar)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 服务提示不替代任务开关。条件脚本、后台 AI 和任务计划各有自己的运行条件。
    @ViewBuilder private var serviceNotice: some View {
        if let open = actions.openService, let notice = TasksDisplay.serviceNotice(unsupported: actions.unsupportedService, tasks: store.tasks) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
                    .accessibilityHidden(true)
                Text(notice.text)
                Spacer(minLength: 0)
                Button(notice.button, action: open)
                    .buttonStyle(.dsSecondary).fixedSize()
                    .accessibilityIdentifier("tasks.service")
            }
            .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
            .padding(.bottom, 14)
        }
    }

    private func card(_ task: TapKiteTask, now: Date, calendar: Calendar) -> some View {
        let id = task.id
        let row = TasksDisplay.cardSubtitle(task, now: now, calendar: calendar, running: isRunning(id),
                                            queued: isQueued(id), autoRun: autoRun)
        let status = TasksDisplay.status(task, running: isRunning(id))
        let result = TasksDisplay.lastResult(task, latest: records.latest[id], conversation: actions.conversation)
        return TaskListRow(task: task, subtitle: row, status: status, result: result, expanded: expanded.contains(id),
                           now: now, calendar: calendar, onDetail: { selection = id }, onToggle: { setEnabled(id, $0) },
                           onDisclose: {
                               if !expanded.insert(id).inserted { expanded.remove(id) }
                           }, onOpen: { conversation in
                               guard actions.conversation(conversation)?.id == conversation else { return }
                               actions.openConversation(conversation)
                           })
            .contextMenu {
                Button("详情和运行记录") { selection = id }
                Button("现在跑一次") { scheduler.runNow(id) }.disabled(isRunning(id) || isQueued(id))
                Button(task.def.enabled ? "暂停" : "恢复") { setEnabled(id, !task.def.enabled) }
                Divider()
                Button("移到废纸篓…", role: .destructive) { confirmRemoval(task) }
            }
    }

    private var activityBar: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let a = TasksDisplay.activity(current: scheduler.current, queue: scheduler.queue, tasks: store.tasks, now: store.clock.now()) {
                TaskActivityBar(activity: a, onStop: scheduler.current == nil ? nil : { scheduler.cancelCurrent() }) {
                    if let id = a.runningID, store.task(id) != nil { selection = id }
                }
            }
        }
    }

    private func detail(_ task: TapKiteTask, now: Date, calendar: Calendar) -> some View {
        let id = task.id
        let mine = records.runs.filter { $0.taskID == id }
        return TaskDetailView(task: task, now: now, calendar: calendar, autoRun: autoRun,
                              runs: Array(mine.prefix(Self.recentRuns)), totalRuns: mine.count,
                              checks: records.checks.filter { $0.taskID == id },
                              isRunning: isRunning(id), isQueued: isQueued(id),
                              loadScript: { [store] in Self.readScript(store, task) },
                              conversationExists: actions.conversationExists,
                              onRunNow: { scheduler.runNow(id) },
                              onStop: { scheduler.cancelCurrent() },
                              onSetEnabled: { setEnabled(id, $0) },
                              onSetThread: { t in store.edit(id, by: .user) { $0.thread = t } },
                              onSetBusy: { b in store.edit(id, by: .user) { $0.busy = b } },
                              onDelete: { confirmRemoval(task) },
                              onOpenConversation: actions.openConversation,
                              onShowConversation: actions.showConversation)
            .id(id)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func isRunning(_ id: UUID) -> Bool { scheduler.current?.taskID == id }
    private func isQueued(_ id: UUID) -> Bool { scheduler.queue.contains { $0.taskID == id } }

    private func setEnabled(_ id: UUID, _ on: Bool) {
        store.setEnabled(id, on, by: .user)
        if !on { scheduler.dequeue(id) }
    }

    private func confirmRemoval(_ task: TapKiteTask) {
        guard TasksDisplay.canRemove(task, running: isRunning(task.id)) else {
            removalError = (task, .running)
            return
        }
        pendingDelete = task
    }

    private func delete(_ task: TapKiteTask) {
        switch store.remove(task.id, by: .user, expected: task.def) {
        case .success:
            scheduler.dequeue(task.id)
            removalError = nil
            if selection == task.id { selection = nil }
        case .failure(let issue):
            removalError = (task, issue)
        }
    }

    private func removalNotice(_ task: TapKiteTask?, issue: TaskRemovalFailure) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(DS.Workspace.accent)
            Text((task.map { "未移除「\(TaskStore.clip($0.def.utterance, 14))」。" } ?? "") + issue.localizedDescription)
                .font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let url = store.removalLocation(task?.id) {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            if let task, let current = store.task(task.id), current.state.runningSince == nil {
                Button("重试…") { confirmRemoval(current) }
            }
            Button { removalError = nil } label: { Image(systemName: "xmark").frame(width: 28, height: 28) }
                .buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 12))
        .padding(.bottom, 12)
    }

    private func reloadRecords() {
        records.reload(store, selection: selection, withStats: showingSettings)
    }

    static func readScript(_ store: TaskStore, _ t: TapKiteTask) -> String? {
        guard let p = t.def.trigger.probe else { return nil }
        guard let url = store.scriptURL(t) else { return "（探针路径不在任务目录里：\(p.script)）" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "（探针脚本不在了：\(p.script)）"
    }
}

// MARK: - 小块

/// 顶部：任务构成（环形图）· 近 7 天运行（柱状图）· 做成率、没跑顺的条数和总开关
struct TasksOverview: View {
    let overview: TasksDisplay.Overview
    let statusLine: String
    let startLabel: String
    @Binding var autoRun: Bool

    /// 比这窄时柱状图剩不到 200：任务卡只留环形图（各组几条，左栏组标题上也写着）
    static let compactBelow: CGFloat = 656

    var body: some View {
        GeometryReader { geo in
            cards(compact: geo.size.width < Self.compactBelow)
        }
        .frame(height: 158)
    }

    private func cards(compact: Bool) -> some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            DSChartCard(title: "任务") {
                HStack(spacing: DS.Space.l) {
                    DSDonut(segments: [("定时", overview.timed, .accent), ("条件", overview.condition, .info)], centerLabel: "条启用", lineWidth: 10)
                        .frame(width: 76, height: 76)
                    if !compact {
                        DSLegend(items: [("定时", overview.timed, .accent), ("条件", overview.condition, .info), ("已停用", overview.disabled, .neutral)])
                    }
                }
            }
            .frame(width: compact ? 112 : 236)
            .dsAppear(0)

            DSChartCard(title: "近 7 天运行", trailing: TasksDisplay.runsTrailing(overview)) {
                DSBarChart(values: overview.daily, startLabel: startLabel, height: 74)
            }
            .frame(maxWidth: .infinity)
            .dsAppear(1)

            VStack(alignment: .leading, spacing: DS.Space.m) {
                HStack(alignment: .top, spacing: DS.Space.l) {
                    rate
                    // 口径本该是「上次有结果、你还没看」，底座还没记看没看过，先数没跑顺的（上次没成、探针出错）
                    DSStat(value: overview.attention, label: "没跑顺", tone: .warn)
                        .help("需要处理的、没跑成正在补救的、上次没成的、探针出错的条数")
                }
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    DSStatusDot(tone: autoRun ? .ok : .neutral)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                    Text(statusLine).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                        .animation(DS.Motion.quick, value: statusLine)
                }
                Spacer(minLength: 0)
                HStack(spacing: DS.Space.xs) {
                    Text("允许在后台自动运行").font(DS.Font.caption).foregroundStyle(DS.Color.text).lineLimit(1)
                    Spacer(minLength: 0)
                    Toggle("允许在后台自动运行", isOn: $autoRun).toggleStyle(.switch).labelsHidden().controlSize(.mini).tint(DS.Color.accent)
                }
                .help("关掉后到点不跑、条件满足也不跑，探针也不查；「现在跑一次」照样能用")
            }
            .frame(width: 196)
            .frame(maxHeight: .infinity, alignment: .top)
            .dsSurface(padding: DS.Space.l)
            .dsAppear(2)
        }
    }

    /// 做成率：没跑过写「–」，不写 0%
    private var rate: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                if let r = overview.okRate {
                    Text("\(r)").font(DS.Font.number()).foregroundStyle(r >= 90 ? DS.Color.ok : DS.Color.text)
                        .contentTransition(.numericText(value: Double(r)))
                        .animation(DS.Motion.gentle, value: r)
                    Text("%").font(DS.Font.captionStrong).foregroundStyle(DS.Color.text2)
                } else {
                    Text("–").font(DS.Font.number()).foregroundStyle(DS.Color.text3)
                }
            }
            Text("近 7 天做成").font(DS.Font.caption).foregroundStyle(DS.Color.text2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 只在运行或排队时出现。查看正在运行的任务与停止本次运行分别处理。
struct TaskActivityBar: View {
    let activity: TasksDisplay.Activity
    /// nil = 只是排着、没在跑，不给停
    var onStop: (() -> Void)?
    var onSelect: () -> Void = {}

    var body: some View {
        HStack(spacing: DS.Space.s) {
            DSStatusDot(tone: .accent, pulsing: activity.runningID != nil)
            Button(action: onSelect) {
                Text(activity.title).font(DS.Workspace.control).foregroundStyle(DS.Workspace.ink).lineLimit(1)
            }
            .buttonStyle(.plain).disabled(activity.runningID == nil)
            Text(activity.detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DS.Space.s)
            if let onStop {
                Button(action: onStop) { Label("停下", systemImage: "stop.fill") }
                    .buttonStyle(.dsSecondary)
                    .help("停下这一次（排着的不动；停下的不放回右上角）")
            }
        }
        .padding(.leading, DS.Space.m).padding(.trailing, DS.Space.xs + 2).padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(DS.Color.accentSoft))
    }
}

/// 三个互不嵌套的原生控件，点击开关不会同时打开详情或改变结果的展开状态。
private struct TaskListRow: View {
    let task: TapKiteTask
    let subtitle: String
    let status: TasksDisplay.Status
    let result: TasksDisplay.LastResult?
    let expanded: Bool
    let now: Date
    let calendar: Calendar
    let onDetail: () -> Void
    let onToggle: (Bool) -> Void
    let onDisclose: () -> Void
    let onOpen: (UUID) -> Void

    private var title: String { task.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var statusColor: Color {
        switch status.health {
        case .danger: return DS.Color.danger
        case .warn, .running: return DS.Workspace.accent
        case .off: return DS.Workspace.muted
        case .ok: return DS.Workspace.secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Workspace.rowGap) {
                Button(action: onDetail) {
                    HStack(spacing: DS.Workspace.rowGap) {
                        Image(systemName: task.def.trigger.isTimed ? "calendar" : "scope")
                            .font(.system(size: 14))
                            .foregroundStyle(DS.Workspace.accent)
                            .frame(width: DS.Workspace.icon).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(verbatim: title).font(DS.Workspace.section).tracking(0.4)
                                    .foregroundStyle(DS.Workspace.ink)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(DS.Workspace.secondary).accessibilityHidden(true)
                            }
                            .frame(minHeight: 24, alignment: .leading)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: subtitle).font(.system(size: 14)).monospacedDigit()
                                    .foregroundStyle(statusColor)
                                let readOnly = task.def.permission.level == .readOnly
                                Text(readOnly ? "只读" : "已授权")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(readOnly ? DS.Workspace.secondary : DS.Workspace.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background((readOnly ? DS.Workspace.muted : DS.Workspace.accent).opacity(0.10),
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                                    .help(TasksDisplay.permission(task.def.permission).detail)
                            }
                            .frame(minHeight: 23, alignment: .leading)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .help("查看任务详情和运行记录")
                .accessibilityHint("查看任务详情和运行记录")
                .accessibilityIdentifier("task.detail.\(task.id)")
                if status.needsReview {
                    Button(action: onDetail) {
                        HStack(spacing: 5) {
                            Text("查看原因").font(DS.Workspace.control)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                                .frame(width: 14).accessibilityHidden(true)
                        }
                        .foregroundStyle(DS.Workspace.accent)
                        .padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                    }
                    .fixedSize()
                    .accessibilityLabel("\(title)，查看原因")
                    .accessibilityIdentifier("task.issue.\(task.id)")
                }
                if result != nil {
                    Button(action: onDisclose) {
                        HStack(spacing: 5) {
                            Text("上次结果").font(DS.Workspace.control)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .medium)).frame(width: 14)
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(DS.Workspace.accent)
                        .padding(.horizontal, 9).frame(height: 34).contentShape(Rectangle())
                    }
                    .fixedSize()
                    .accessibilityLabel("\(title)，上次结果")
                    .accessibilityValue(expanded ? "已展开" : "已收起")
                    .accessibilityIdentifier("task.result.\(task.id)")
                }
                Toggle(title, isOn: Binding(get: { task.def.enabled }, set: onToggle))
                    .toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
                    // 轨道右边与结果正文齐，额外的四点只扩大点击区域。
                    .fixedSize().padding(.leading, 8).padding(.trailing, -4)
                    .help(task.def.enabled ? "暂停此任务" : "恢复此任务")
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("task.enabled.\(task.id)")
            }
            .padding(.vertical, 16)
            if let result, expanded {
                TaskResultView(result: result, date: TasksDisplay.resultTime(result.started, now: now, calendar: calendar),
                               onOpen: { onOpen(result.conversation) })
                    .padding(.leading, DS.Workspace.icon + DS.Workspace.rowGap)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DS.Workspace.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(DS.Workspace.line).allowsHitTesting(false))
    }
}

private struct TaskResultView: View {
    let result: TasksDisplay.LastResult
    let date: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(DS.Workspace.line).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: result.title).font(.system(size: 17, weight: .semibold)).tracking(0.4)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(date).font(.system(size: 14)).monospacedDigit().foregroundStyle(DS.Workspace.secondary).fixedSize()
            }
            .frame(minHeight: 25).padding(.top, 17).padding(.bottom, 15)
            Group {
                if let columns = result.columns {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                        ForEach(columns.indices, id: \.self) { i in
                            GridRow(alignment: .firstTextBaseline) {
                                Text(verbatim: columns[i].0).monospacedDigit().foregroundStyle(DS.Workspace.secondary)
                                    .gridColumnAlignment(.trailing)
                                Text(verbatim: columns[i].1).frame(minHeight: 22)
                            }
                        }
                    }
                } else {
                    Text(verbatim: result.text).lineSpacing(5)
                }
            }
            .textSelection(.enabled)
            .font(DS.Workspace.body)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 18).padding(.horizontal, 20)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))
            Button(action: onOpen) {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left").accessibilityHidden(true)
                    Text("打开原对话")
                    Image(systemName: "chevron.right").font(.system(size: 10)).accessibilityHidden(true)
                }
                .font(DS.Workspace.control)
                .foregroundStyle(DS.Workspace.accent)
                .frame(height: 33).contentShape(Rectangle())
            }
            .padding(.top, 8)
            .accessibilityIdentifier("task.open.\(result.conversation)")
        }
        .padding(.bottom, 14)
    }
}

/// 内置的那一行（后台整理记忆）：只读，点了去记忆页
struct TaskBuiltinRow: View {
    let builtin: TasksDisplay.Builtin
    /// 列表里组标题已经写了「内置」，空状态里没有组标题，自己带一个标签
    var showTag = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "moon.stars").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(builtin.health == .off ? DS.Color.text3 : builtin.health.tone.color).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Space.xs) {
                    Text(builtin.title).font(DS.Font.body).foregroundStyle(DS.Color.text).lineLimit(1)
                    if showTag { DSTag(text: "内置") }
                }
                Text(builtin.subtitle).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Color.text3)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 7)
        .dsHoverRow()
        .help(builtin.help)
    }
}
