// TaskDetailView.swift — 自动任务页点开一条之后的右栏：什么时候跑、权限、结果放哪、探针、运行记录和底下的操作。只管摆，内容由 TasksDisplay 算。
import SwiftUI

extension TasksDisplay.Health {
    var tone: DS.Tone {
        switch self {
        case .ok: return .ok
        case .warn: return .warn
        case .danger: return .danger
        case .running: return .accent
        case .off: return .neutral
        }
    }
}

/// 右栏：那句话和上下文、什么时候跑、允许做到哪一步、探针（条件任务）、最近几次；底下一排操作
struct TaskDetailView: View {
    let task: TapKiteTask
    let now: Date
    let calendar: Calendar
    let autoRun: Bool
    /// 这条最近几次（新的在前）
    let runs: [TaskRunRecord]
    let totalRuns: Int
    /// 条件任务最近的探针检查（新的在前；不是条件任务的是空的）
    var checks: [TaskProbeCheck] = []
    let isRunning: Bool
    let isQueued: Bool
    var loadScript: () -> String? = { nil }
    var conversationExists: (UUID) -> Bool = { _ in true }
    var onRunNow: () -> Void = {}
    var onStop: () -> Void = {}
    var onSetEnabled: (Bool) -> Void = { _ in }
    var onSetThread: (TaskThread) -> Void = { _ in }
    var onSetBusy: (TaskBusy) -> Void = { _ in }
    var onDelete: () -> Void = {}
    var onOpenConversation: (UUID) -> Void = { _ in }
    var onShowConversation: (UUID) -> Void = { _ in }

    /// 探针脚本：出现时读一次，探针改了或又查了一次再读（不在 body 里读文件）
    @State private var script: String?

    private var status: TasksDisplay.Status { TasksDisplay.status(task, running: isRunning) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    header
                    if let n = TasksDisplay.notice(task, now: now, calendar: calendar, autoRun: autoRun, queued: isQueued, conversationExists: conversationExists) {
                        TaskNoticeBox(notice: n, onOpen: n.conversation.map { id in { onOpenConversation(id) } })
                    }
                    when
                    permission
                    thread
                    if let p = task.def.trigger.probe {
                        probe(p)
                        checkList
                    }
                    recent
                }
                .padding(DS.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            actions
                .padding(.horizontal, DS.Space.xl).padding(.vertical, DS.Space.m)
        }
        .onAppear { script = loadScript() }
        .onChange(of: task.def.trigger) { _, _ in script = loadScript() }
        .onChange(of: task.state.lastProbe) { _, _ in script = loadScript() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                DSTag(text: task.def.trigger.isTimed ? "定时" : "条件", tone: task.def.trigger.isTimed ? .accent : .info)
                if TasksDisplay.headerShowsStatus(task, health: status.health, running: isRunning) {
                    DSStatusDot(tone: status.health.tone, pulsing: status.health == .running)
                    Text(status.label).font(DS.Workspace.caption)
                        .foregroundStyle(status.health == .danger ? DS.Color.danger : DS.Workspace.secondary)
                }
            }
            Text(task.def.utterance.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Workspace.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            let origin = TasksDisplay.origin(task.def, now: now, calendar: calendar)
            if !origin.isEmpty { Text(origin).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted) }
            if let e = task.def.context?.excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !e.isEmpty {
                HStack(alignment: .top, spacing: DS.Space.s) {
                    RoundedRectangle(cornerRadius: 1).fill(DS.Color.hairline).frame(width: 2)
                    Text(e).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .help("说这句话时手指按着的地方")
            }
            if let note = TasksDisplay.noteText(task.def) {
                // 到点跑的那一轮看不到当时的屏幕，只靠这一句知道原话里「这个」指什么：写错了在这里一眼看得出
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                    Text("指的是").font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted).fixedSize()
                    Text(note).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .help("建任务时记下的说明：原话里「这个」「这里」指的是什么")
            }
        }
    }

    private var when: some View {
        let s = TasksDisplay.schedule(task, now: now, calendar: calendar, autoRun: autoRun)
        return TaskDetailSection(title: "什么时候跑") {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.main).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink)
                if !s.sub.isEmpty { Text(s.sub).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private var permission: some View {
        let p = TasksDisplay.permission(task.def.permission)
        return TaskDetailSection(title: "允许做到哪一步") {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                DSTag(text: p.tag, tone: task.def.permission.level == .readOnly ? .neutral : .accent)
                Text(p.detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(task.def.permission.level == .readOnly ?
                 "后台任务不使用前台的「完全放行」。TapKite 只能审核服务转交的请求。" :
                 "具体授权范围由任务指令约束。TapKite 只能审核服务转交的请求，不提供独立沙箱。")
                .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 有结果的一轮放进哪份对话：能在这里直接改（别的定义要对 Agent 说、在确认卡上点）
    private var thread: some View {
        TaskDetailSection(title: "结果放在哪") {
            Picker("结果放在哪", selection: Binding(get: { task.def.thread }, set: { if $0 != task.def.thread { onSetThread($0) } })) {
                ForEach(TasksDisplay.threadChoices(task), id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden().fixedSize()
            .accessibilityIdentifier("task-thread")
            Text(TasksDisplay.threadText(task))
                .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if task.def.thread == .origin, let origin = task.def.origin {
                HStack(spacing: 8) {
                    Text("那份对话正在忙时").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    Picker("那份对话正在忙时", selection: Binding(get: { task.def.busy }, set: { if $0 != task.def.busy { onSetBusy($0) } })) {
                        ForEach(TaskBusy.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize()
                    .accessibilityIdentifier("task-busy")
                }
                if conversationExists(origin) {
                    Button("打开那份对话") { onOpenConversation(origin) }
                        .buttonStyle(.link).font(DS.Workspace.caption)
                        .accessibilityIdentifier("task-origin-open")
                } else {
                    Text("那份对话的记录已经不在了：现在有结果会接在任务自己当天那份对话里。")
                        .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 探针本身：脚本、间隔、筛选标准
    private func probe(_ p: TaskProbe) -> some View {
        TaskDetailSection(title: "探针", trailing: p.script + " · 每" + TaskTrigger.interval(p.interval) + "查一次") {
            TaskProbeScript(text: script ?? "")
            Text(TasksDisplay.filterText(p)).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 探针最近十来次检查：命中的、出错的一条条列，连着没命中的折成一行
    private var checkList: some View {
        let rows = TasksDisplay.checkRows(checks, state: task.state, now: now, calendar: calendar)
        let streak = TasksDisplay.probeStreak(task.state)
        let currentErrors = TasksDisplay.currentErrors(task.state)
        return TaskDetailSection(title: "最近的检查", trailing: checks.count > 1 ? "留最近 \(checks.count) 次" : "") {
            if rows.isEmpty {
                Text(TasksDisplay.probeEmptyText(enabled: task.def.enabled, autoRun: autoRun)).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        switch row {
                        case .check(let c):
                            // 出错的：眼下还连着的那几次跟着连续出错的颜色，早先的标琥珀
                            TaskCheckRow(check: c, tone: Self.tone(c, current: i < currentErrors, streak: streak?.health))
                        case .quietRun(let n, let since):
                            TaskCheckFoldRow(text: TasksDisplay.quietRunText(count: n, since: since))
                        }
                    }
                }
                .padding(.horizontal, -DS.Space.s)   // 行自带的内边距和上面的字对齐
            }
            if let streak {
                Text(streak.text).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(streak.health.tone.color)
            }
        }
    }

    private static func tone(_ c: TasksDisplay.ProbeCheck, current: Bool, streak: TasksDisplay.Health?) -> DS.Tone {
        switch c.result {
        case .hit: return .info
        case .miss: return .ok
        case .error: return current ? (streak ?? .warn).tone : .warn
        }
    }

    /// 最近几次运行：有结果的（存了对话）能点开；「没有新情况」的只是一行轻的记录；没跑成的标出来，带最后的报错
    private var recent: some View {
        TaskDetailSection(title: "运行记录", trailing: totalRuns > 0 ? "共 \(totalRuns) 条记录" : "") {
            if runs.isEmpty {
                Text(task.def.trigger.isTimed ? "还没跑过，到点了会出现在这里" : "还没跑过，探针查到了会出现在这里")
                    .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                        let row = TasksDisplay.runRow(r, now: now, calendar: calendar, conversationExists: conversationExists)
                        if let id = row.conversation {
                            Button { onOpenConversation(id) } label: { TaskRunRowView(row: row) }
                                .buttonStyle(.plain).accessibilityHint("打开这次的对话")
                                .contextMenu {
                                    Button("打开这次的对话") { onOpenConversation(id) }
                                    Button("在对话记录里查看") { onShowConversation(id) }
                                }
                        } else {
                            TaskRunRowView(row: row)
                        }
                    }
                }
                .padding(.horizontal, -DS.Space.s)   // 行自带的内边距和上面的字对齐
            }
        }
    }

    private var actions: some View {
        HStack(spacing: DS.Space.s) {
            if isRunning {
                Button(action: onStop) { Label("停下", systemImage: "stop.fill") }.buttonStyle(.dsSecondary)
            } else {
                Button(action: onRunNow) { Label(isQueued ? "排着队…" : "现在跑一次", systemImage: "play.fill") }
                    .buttonStyle(.dsPrimary)
                    .disabled(isQueued)
                    .help(task.def.enabled ? "不等到点，现在就跑一次" : "停用着也能手动跑一次")
            }
            Button(task.def.enabled ? "停用" : "启用") { onSetEnabled(!task.def.enabled) }.buttonStyle(.dsSecondary)
            Spacer()
            Button("移到废纸篓…", action: onDelete).buttonStyle(.dsDestructive)
        }
    }
}

/// 详情最上面那块：需要处理（红）或者没跑成正在补救（琥珀）。说清为什么、接下来会怎样、怎么解除；汇报的对话还在就能点开
struct TaskNoticeBox: View {
    let notice: TasksDisplay.Notice
    var onOpen: (() -> Void)?

    var body: some View {
        let tone = notice.health.tone
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: notice.health == .danger ? "exclamationmark.octagon.fill" : "arrow.clockwise.circle.fill")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(tone.color)
                Text(notice.title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(tone.color)
                Spacer(minLength: DS.Space.s)
                if let onOpen {
                    Button("查看运行结果", action: onOpen).buttonStyle(.dsSecondary)
                }
            }
            ForEach(Array(notice.lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(tone.color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(tone.color.opacity(0.22)))
    }
}

/// 右栏的一节：小标题（右边可带一句）+ 内容
struct TaskDetailSection<Content: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(DS.Workspace.caption.weight(.semibold)).foregroundStyle(DS.Workspace.muted)
                Spacer(minLength: DS.Space.s)
                if !trailing.isEmpty { Text(trailing).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1) }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 探针脚本：等宽、只读、能选中复制；长了上下滚，宽了左右滚（脚本折行就看不懂了）
struct TaskProbeScript: View {
    let text: String
    static let maxHeight: CGFloat = 168

    var body: some View {
        let lines = max(1, text.components(separatedBy: "\n").count)
        ScrollView([.vertical, .horizontal]) {
            Text(text.isEmpty ? " " : text)
                .font(DS.Font.mono).foregroundStyle(DS.Workspace.ink)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize()
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // 短脚本不留一大块空白：按行数估高度，封顶
        .frame(height: min(Self.maxHeight, CGFloat(lines) * 16 + DS.Space.m * 2))
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).fill(DS.Color.surface))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(DS.Color.hairline))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
    }
}

/// 一次运行，按 RunRow.Kind 分三种：
/// - 有结果的（到过右上角）：两行，结果摘要在上、时间 · 原因 · 耗时在下；对话记录还在就能点开
/// - 没有新情况的：一行轻的记录，时间在前、摘要淡一级，不能点
/// - 没跑成的：琥珀的叹号，摘要在上，报错和时间在下；放回过右上角的（手动的、修探针的、修任务没修好的汇报）也能点开
/// 重试、修任务、修探针这几轮在时间后面带个标签
struct TaskRunRowView: View {
    let row: TasksDisplay.RunRow

    var body: some View {
        switch row.kind {
        case .result: result
        case .nothing: quiet
        case .failed: failure
        }
    }

    /// 时间 · 耗时，后面跟着标签（有的话）
    private var metaLine: some View {
        HStack(spacing: DS.Space.xs) {
            Text(row.meta).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(1)
            if let tag = row.tag { DSTag(text: tag, tone: tag == "重试" ? .neutral : .info) }
        }
    }

    private var result: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(DS.Color.ok)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.summary).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                metaLine
            }
            Spacer(minLength: DS.Space.s)
            openMark
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
        .modifier(RunRowHover(clickable: row.hasResult))
    }

    private var quiet: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Circle().fill(DS.Workspace.muted).frame(width: 5, height: 5)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                .frame(width: 14)
            Text(row.meta).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
            if let tag = row.tag { DSTag(text: tag, tone: tag == "重试" ? .neutral : .info).fixedSize() }
            Text(row.summary).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 4)
        .help("没有新情况，没打扰你：" + row.summary)
    }

    private var failure: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(DS.Workspace.accent)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.summary).font(DS.Workspace.body).foregroundStyle(DS.Workspace.ink).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let e = row.error {
                    Text(e).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.accent).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                metaLine
            }
            Spacer(minLength: DS.Space.s)
            openMark
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 6)
        .modifier(RunRowHover(clickable: row.hasResult))
    }

    @ViewBuilder private var openMark: some View {
        if row.hasResult {
            Image(systemName: "arrow.up.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
        }
    }
}

/// 能点开的行才有悬停底色和提示
private struct RunRowHover: ViewModifier {
    let clickable: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if clickable { content.dsHoverRow().help("打开这次的对话") } else { content }
    }
}

/// 折起来的一串没命中：「之前 23 次都没命中 · 今天 08:10 起」
struct TaskCheckFoldRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: "ellipsis").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                .frame(width: 14)
            Text(text).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 3)
    }
}

/// 探针的一次检查：状态点 · 什么时候 · 说了什么
struct TaskCheckRow: View {
    let check: TasksDisplay.ProbeCheck
    var tone: DS.Tone = .ok

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            DSStatusDot(tone: tone)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3.5 }
                .frame(width: 14)
            Text(check.when).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1).fixedSize()
            Text(check.note).font(DS.Workspace.caption)
                .foregroundStyle(check.failed ? tone.color : DS.Workspace.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.Space.s).padding(.vertical, 4)
    }
}
