// WorkspaceLookup.swift — 搜索期间建立本机快照。查询不写入偏好，不交给 AI。
import SwiftUI
import AppKit

enum WorkspaceIndex {
    enum Scope: String, CaseIterable {
        case all = "全部", matter = "事项", memory = "记忆", conversation = "对话", voice = "语音"
        case daily = "日报", weekly = "周报", task = "自动任务"
    }
    enum Link: Hashable {
        case matter(String), memory(MemoryPage.Selection), record(WorkspaceRecordID), task(UUID)
        case report(ReportKind, String, Int?)

        func open(_ m: SettingsModel) {
            switch self {
            case .matter(let id):
                DailyPageNavigator.shared.target = DailyTarget(selection: .matter(id))
                m.navigate(.daily)
            case .task(let id):
                // 在编辑草稿期间切换服务后，搜索任务也只打开详情，不弹出创建面板。
                m.resumeTaskAfterSettings = false
                TasksPageNavigator.shared.target = id
                m.navigate(.tasks)
            case .report(let kind, let name, let project):
                DailyPageNavigator.shared.target = DailyTarget(selection: .report(kind, name), projectIndex: project)
                m.navigate(.daily)
            case .memory(let item):
                MemoryPageNavigator.shared.target = nil
                MemoryPageNavigator.shared.selectedTarget = item
                m.navigate(.memory)
            case .record(let id):
                switch id {
                case .conversation: m.showRecords(.conversations, selection: id)
                case .voice: m.showRecords(.voice, selection: id)
                }
            }
        }
    }
    struct Entry: Identifiable {
        let id: Link
        let scope: Scope
        let symbol: String
        let title: String
        let when: String
        let terms: [String]
        var record: WorkspaceRecord? = nil
        var snippet: String?
        var label: String {
            if case .memory(.skill) = id { return "技能" }
            if case .conversation(let c) = record, let source = BackgroundRecordSource.of(c) {
                return source == .task ? "任务结果" : source.rawValue
            }
            return scope.rawValue
        }
        func matches(_ token: String) -> Bool {
            if title.localizedStandardContains(token) || scope.rawValue.contains(token) || label.contains(token) || when.contains(token) { return true }
            if record?.matches(token) == true { return true }
            return terms.contains { $0.localizedStandardContains(token) }
        }

        /// 只摘取可读文字。输入框上下文和工具调用仍参与原有匹配，不在列表里展开。
        func excerpt(for token: String) -> String? {
            func clip(_ text: String?) -> String? {
                guard let text, let hit = text.localizedStandardRange(of: token) else { return nil }
                let start = text.index(hit.lowerBound, offsetBy: -10, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(hit.upperBound, offsetBy: 26, limitedBy: text.endIndex) ?? text.endIndex
                let part = text[start..<end].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return (start > text.startIndex ? "…" : "") + part + (end < text.endIndex ? "…" : "")
            }
            if case .conversation(let c) = record {
                for (index, turn) in c.turns.enumerated() {
                    if let text = clip(WorkspaceRecord.turnText(turn, index: index)) ?? clip(turn.error) { return text }
                }
                if let detail = clip(c.agent) ?? clip(c.app) { return detail }
            }
            if case .voice(let v) = record,
               let text = clip(v.text) ?? clip(v.result) ?? clip(v.app) ?? clip(WorkspaceRecord.label(v.kind)) { return text }
            for term in terms {
                if let text = clip(term) { return text }
            }
            return nil
        }
    }
    struct Input {
        let reports: ReportStore
        let matters: MatterStore
        let memory: URL
        let skills: URL
        let drafts: URL
        let conversations: [ConversationRecord]
        let voice: [VoiceRecord]
        var tasks: [TapKiteTask] = []
    }

    /// 全文只读报告目录下正常的文件。索引不跟随软链接，不从卡片给出的任意路径载入内容。
    static func body(_ report: ReportMeta, store: ReportStore) -> String? {
        guard DailyDisplay.validReport(report.kind, report.name) else { return nil }
        return store.readMarkdown(report.kind, report.name)
    }
    static func load(_ input: Input, now: Date = Date(), calendar: Calendar = .current) -> [Entry] {
        var entries: [Entry] = []
        let items = DailyStore.load(reports: input.reports, matters: input.matters, dismissed: { [] })
        guard !Task.isCancelled else { return [] }
        for item in items.matters {
            let fields = [item.summary, item.status.label, item.stage, item.next, item.waitingOn ?? "",
                          item.problem, item.goal, item.approach, item.outcome, item.project ?? ""]
            entries.append(Entry(id: .matter(item.id), scope: .matter, symbol: SettingsPage.daily.icon,
                                 title: item.title, when: DailyDisplay.short(item.lastProgress ?? item.updated ?? ""),
                                 terms: fields + item.sources + item.progress.map(\.text)))
        }
        let memory = MemoryStore.load(dir: input.memory, skillsDir: input.skills, draftsDir: input.drafts, now: now, calendar: calendar)
        for item in memory.confirmed + memory.candidates {
            let badge = item.isCandidate ? "候选" : "已确认"
            let evidence = (item.keys + item.lineage).flatMap { memory.sources[$0] ?? [] }.compactMap { $0.origin?.excerpt }
            entries.append(Entry(id: .memory(.item(item.id)), scope: .memory, symbol: "brain", title: item.title, when: badge,
                                 terms: [item.text, item.summary, item.line, item.type, MemoryDisplay.categoryTitle(item)] + Array(item.evidenceTexts.values) + evidence))
        }
        for skill in memory.skills {
            entries.append(Entry(id: .memory(.skill(skill.id)), scope: .memory, symbol: "wand.and.stars", title: skill.name,
                                 when: skill.draft ? "技能草稿" : "技能", terms: [skill.text, skill.summary]))
        }
        guard !Task.isCancelled else { return [] }
        // 只索引任务定义，运行结果仍跟随已保存的对话。查找不访问脚本、调度器或额外文件。
        for task in input.tasks.reversed() {
            let definition = task.def
            let trigger = TasksDisplay.triggerShort(definition.trigger, now: now, calendar: calendar)
            let fields = [TasksDisplay.noteText(definition), definition.context?.app, trigger,
                          TasksDisplay.permission(definition.permission).tag]
            entries.append(Entry(id: .task(task.id), scope: .task, symbol: SettingsPage.tasks.icon,
                                 title: definition.utterance.trimmingCharacters(in: .whitespacesAndNewlines),
                                 when: definition.enabled ? trigger : "已停用", terms: fields.compactMap { $0 }))
        }
        for row in WorkspaceRecord.rows(conversations: input.conversations, voice: input.voice, filter: RecordFilter()) {
            let scope: Scope
            var terms = [WorkspaceDates.relative(row.date, now: now, calendar: calendar), WorkspaceDates.brief.string(from: row.date)]
            switch row {
            case .conversation(let c):
                scope = .conversation
                if let source = BackgroundRecordSource.of(c) { terms.append(source.rawValue) }
            case .voice: scope = .voice
            }
            entries.append(Entry(id: .record(row.id), scope: scope, symbol: row.symbol, title: row.title,
                when: WorkspaceDates.relative(row.date, compact: true, now: now, calendar: calendar),
                terms: terms, record: row))
        }
        for report in items.reports.sorted(by: { $0.date > $1.date }) {
            if Task.isCancelled { return [] }
            let markdown = body(report, store: input.reports)
            let day = DailyDisplay.reportTitle(report, calendar: calendar)
            let scope: Scope = report.kind == .daily ? .daily : .weekly
            let when = report.kind == .daily ? DailyDisplay.short(report.name) : day
            let headline = report.headline.isEmpty ? day : report.headline
            let terms = [day, report.name, report.summary, markdown ?? ""] + (report.work ?? []).map(\.did)
            entries.append(Entry(id: .report(report.kind, report.name, nil), scope: scope,
                                 symbol: report.kind == .daily ? "doc.text" : "calendar",
                                 title: headline, when: when, terms: terms))
            for (index, project) in DailyProjectsDisplay.rows(report, markdown: markdown).enumerated() {
                entries.append(Entry(id: .report(report.kind, report.name, index), scope: scope, symbol: "folder",
                                     title: project.name, when: when,
                                     terms: [day, report.name, "项目进展", "其它项目的进展", project.searchText]))
            }
        }
        var seen = Set<Link>()
        return entries.filter { seen.insert($0.id).inserted }
    }

    static func results(_ entries: [Entry], scope: Scope, query: String) -> [Entry] {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        if scope == .all && tokens.isEmpty {
            return Scope.allCases.dropFirst().flatMap { key in
                entries.lazy.filter { $0.scope == key }.prefix(key == .conversation ? 2 : 1)
            }
        }
        var byTitle: [Entry] = [], byBody: [Entry] = []
        for entry in entries {
            if Task.isCancelled { return [] }
            guard scope == .all || entry.scope == scope else { continue }
            if tokens.allSatisfy({ entry.title.localizedStandardContains($0) }) { byTitle.append(entry) }
            else if tokens.allSatisfy(entry.matches) {
                var match = entry
                for token in tokens where !entry.title.localizedStandardContains(token)
                    && !entry.label.contains(token) && !entry.when.contains(token) {
                    if let text = entry.excerpt(for: token) { match.snippet = text; break }
                }
                byBody.append(match)
            }
        }
        return byTitle + byBody
    }
}

@MainActor private final class LookupModel: ObservableObject {
    @Published private(set) var matches: [WorkspaceIndex.Entry] = []
    @Published private(set) var waiting = true
    @Published private(set) var cursor = 0
    @Published var query = "" { didSet { filter() } }
    @Published var scope = WorkspaceIndex.Scope.all { didSet { filter() } }
    private var entries: [WorkspaceIndex.Entry]?
    private var loadJob: Task<Void, Never>?
    private var filterJob: Task<Void, Never>?

    func begin(_ input: WorkspaceIndex.Input) {
        cancel()
        waiting = true
        loadJob = Task.detached(priority: .userInitiated) { [weak self] in
            let contents = WorkspaceIndex.load(input)
            guard !Task.isCancelled else { return }
            await self?.loaded(contents)
        }
    }
    func cancel() {
        loadJob?.cancel()
        filterJob?.cancel()
        entries = nil
    }
    private func loaded(_ value: [WorkspaceIndex.Entry]) {
        guard !Task.isCancelled else { return }
        entries = value
        filter()
    }
    private func filter() {
        guard let entries else { return }
        filterJob?.cancel()
        waiting = true
        let q = query, s = scope
        filterJob = Task.detached(priority: .userInitiated) { [weak self] in
            if !q.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard !Task.isCancelled else { return }
            let result = WorkspaceIndex.results(entries, scope: s, query: q)
            await self?.display(result, query: q, scope: s)
        }
    }
    private func display(_ value: [WorkspaceIndex.Entry], query: String, scope: WorkspaceIndex.Scope) {
        guard !Task.isCancelled, query == self.query, scope == self.scope else { return }
        matches = value
        cursor = 0
        waiting = false
    }
    func move(_ delta: Int) {
        guard !waiting, !matches.isEmpty else { return }
        cursor = (cursor + delta + matches.count) % matches.count
    }
}

struct WorkspaceLookup: View {
    @ObservedObject var m: SettingsModel
    let history: History
    @StateObject private var model = LookupModel()
    @State private var focusRequest = 0
    private typealias W = DS.Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "magnifyingglass").foregroundStyle(W.muted)
                LookupInput(query: $model.query, focusRequest: focusRequest,
                            move: model.move, submit: { choose(model.cursor) },
                            cancel: { m.showSearch = false })
                    .frame(height: 30)
                    .help("↑ ↓ 选择，回车打开，Esc 取消")
                Button("取消") { m.showSearch = false }.buttonStyle(.plain)
                    .font(W.body).foregroundStyle(W.secondary).keyboardShortcut(.cancelAction)
            }
            .font(.system(size: 17)).padding(.horizontal, 22).frame(height: 64)
            HStack(spacing: 4) {
                ForEach(WorkspaceIndex.Scope.allCases, id: \.self) { value in
                    let active = model.scope == value
                    Button { model.scope = value; focusRequest += 1 } label: {
                        Text(value.rawValue).font(.system(size: 14, weight: active ? .semibold : .regular))
                            .frame(width: value == .task ? 78 : 52, height: 32)
                            .background(active ? W.navSelection : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceHoverStyle(enabled: !active))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
                Spacer()
                if model.waiting { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 18).padding(.bottom, 12)
            Rectangle().fill(W.line).frame(height: 1)
            results
        }
        .frame(width: 624, height: 482, alignment: .topLeading)
        .foregroundStyle(W.ink).background(W.paper)
        .onAppear {
            let d = m.dailyStore, library = m.memoryStore
            model.begin(.init(reports: d.reportStore, matters: d.matterStore,
                              memory: library.dir, skills: library.skillsDir, drafts: library.draftsDir,
                              conversations: history.conversations, voice: history.voice, tasks: TaskStore.shared.tasks))
            focusRequest += 1
        }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder private var results: some View {
        if model.waiting {
            // 旧查询的列表不能继续占着新的输入框，尤其是第一条高亮结果。
            Spacer(minLength: 0)
        } else if model.matches.isEmpty {
            Text(model.query.isEmpty ? "还没有可以搜索的内容" : "没有匹配的内容，换个关键词试试")
                .font(W.body).foregroundStyle(W.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(model.matches.enumerated()), id: \.element.id) { index, item in
                            let active = index == model.cursor
                            resultRow(item, active: active)
                        }
                    }.padding(.horizontal, 9).padding(.vertical, 8)
                }
                .onChange(of: model.cursor) { _, i in
                    // 与 ForEach 用同一个业务 ID。不同查询的首行不能共用序号 0 的视图。
                    if model.matches.indices.contains(i) { proxy.scrollTo(model.matches[i].id) }
                }
            }
        }
    }
    private func resultRow(_ item: WorkspaceIndex.Entry, active: Bool) -> some View {
        Button { open(item.id) } label: {
            HStack(spacing: 10) {
                Group {
                    // 对话这一类：左边直接画首次触发时所在的应用（和记录页一样）
                    if let record = item.record { RecordLeadingIcon(record: record, size: 14) } else { Image(systemName: item.symbol) }
                }
                .frame(width: 18)
                .foregroundStyle(active ? W.accent : W.secondary)
                Text(item.label).font(W.control).foregroundStyle(W.muted)
                    .frame(width: 62, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlighted(item.title)).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    if let snippet = item.snippet {
                        Text(highlighted(snippet)).font(W.control).foregroundStyle(W.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let record = item.record { RecordSourceIcon(record: record) }
                Text(item.when).font(W.control).foregroundStyle(W.muted).lineLimit(1)
                    .frame(maxWidth: 174, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(W.muted)
            }
            .padding(.horizontal, 12).frame(minHeight: item.snippet == nil ? 44 : 61)
            .background(active ? W.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceHoverStyle(enabled: !active))
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(item.title)
    }
    private func highlighted(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        for token in model.query.split(whereSeparator: \.isWhitespace) {
            if let hit = text.localizedStandardRange(of: String(token)), let range = Range(hit, in: value) {
                value[range].foregroundColor = W.accent
            }
        }
        return value
    }
    private func choose(_ index: Int) {
        guard !model.waiting, model.matches.indices.contains(index) else { return }
        open(model.matches[index].id)
    }
    private func open(_ target: WorkspaceIndex.Link) {
        guard !model.waiting else { return }
        m.showSearch = false
        if case .record(.conversation(let id)) = target { m.showConversation(id, in: history) }
        else { target.open(m) }
    }
}

/// 只在自己的文本编辑器处理方向键。输入法候选、左右定位、选字和常用编辑快捷键仍交给系统。
private struct LookupInput: NSViewRepresentable {
    @Binding var query: String
    let focusRequest: Int
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var input: LookupInput
        var lastFocus: Int?
        init(_ input: LookupInput) { self.input = input }
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            input.query = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): input.move(1)
            case #selector(NSResponder.moveUp(_:)): input.move(-1)
            case #selector(NSResponder.insertNewline(_:)): input.submit()
            case #selector(NSResponder.cancelOperation(_:)): input.cancel()
            default: return false
            }
            return true
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: query)
        field.delegate = context.coordinator
        field.placeholderString = "搜索事项、记忆、对话、语音、日报、周报和自动任务"
        field.setAccessibilityLabel("搜索全部")
        field.setAccessibilityHelp("上下键选择，回车打开，Esc 取消")
        field.font = .systemFont(ofSize: 17)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.input = self
        if field.currentEditor() == nil && field.stringValue != query { field.stringValue = query }
        if context.coordinator.lastFocus != focusRequest {
            context.coordinator.lastFocus = focusRequest
            DispatchQueue.main.async { [weak field] in
                guard let field, field.currentEditor() == nil, let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
                }
            }
        }
    }
}
