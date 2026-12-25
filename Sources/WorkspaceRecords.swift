// WorkspaceRecords.swift — 统一阅读本机已有的两种记录，保留各自的 ID、生命周期和删除语义。
import AppKit
import SwiftUI

enum WorkspaceRecordKind: String, CaseIterable {
    case all = "全部", conversations = "对话", voice = "语音与指令", background = "后台记录", starred = "星标"

    static func forConversation(_ conversation: ConversationRecord) -> Self {
        BackgroundRecordSource.of(conversation) == nil ? .conversations : .background
    }
}

enum WorkspaceRecordID: Hashable {
    case conversation(UUID), voice(UUID)
}

enum BackgroundRecordSource: String, CaseIterable {
    case report = "后台整理", task = "自动任务"
    static func of(_ record: ConversationRecord) -> Self? {
        if record.app == UnattendedRun.appName { return .task }
        return History.keptApps.contains(record.app ?? "") ? .report : nil
    }
}

enum WorkspaceRecord: Identifiable {
    case conversation(ConversationRecord), voice(VoiceRecord)

    var id: WorkspaceRecordID {
        switch self {
        case .conversation(let c): return .conversation(c.id)
        case .voice(let v): return .voice(v.id)
        }
    }
    var date: Date {
        switch self {
        case .conversation(let c): return c.updated
        case .voice(let v): return v.date
        }
    }
    var originBundleID: String? {
        switch self {
        case .conversation(let c): return c.originBundleID
        case .voice(let v): return v.bundleID
        }
    }
    var originApp: String? {
        switch self {
        case .conversation(let c): return c.app
        case .voice(let v): return v.app
        }
    }
    /// 对话（AI 手势接着问的那一句也算对话）：左边的图标直接画首次触发时所在的应用；在桌面上触发的、没有应用的画默认的对话图标。
    /// 别的记录（语音输入、窗口指令）左边还是类型图标，返回 nil
    var leadingAppBundleID: String? {
        guard failureWithoutText == nil else { return nil }
        switch self {
        case .conversation(let c): return c.iconBundleID
        case .voice(let v): return v.kind == .ai ? v.iconBundleID : nil
        }
    }
    /// 是对话这一类（左边已经画了来源应用，右边不再重复画一遍）
    var isConversationKind: Bool {
        switch self {
        case .conversation: return true
        case .voice(let v): return v.kind == .ai
        }
    }
    /// 识别没有留下文字时只能展示失败原因，不能冒充听写正文或提供空复制。
    var failureWithoutText: String? {
        guard case .voice(let v) = self, !v.ok, v.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return v.result.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first.map(String.init)
            ?? (v.kind == .dictation ? "没有识别到文字" : "没有执行结果")
    }
    var title: String {
        if let failureWithoutText { return failureWithoutText }
        let value: String
        switch self {
        case .conversation(let c): value = Self.firstLineWithoutMarker(c.title)
        case .voice(let v): value = v.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return value.split(whereSeparator: \.isNewline).first.map(String.init) ?? "无文字"
    }
    var symbol: String {
        if failureWithoutText != nil { return "exclamationmark.circle" }
        switch self {
        case .conversation: return "bubble.left"
        case .voice(let v):
            switch v.kind {
            case .dictation: return "mic"
            case .command: return v.app == nil ? "desktopcomputer" : "macwindow"
            case .ai: return "bubble.left"   // AI 手势也是对话的一种：没有来源应用时和对话用同一个图标
            }
        }
    }
    var recoverableText: String? {
        guard case .voice(let voice) = self, voice.kind == .dictation, !voice.ok,
              !voice.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return voice.text
    }
    var warning: String? {
        switch self {
        case .conversation(let c): return c.turns.last?.error == nil ? nil : "回答出错"
        case .voice(let v): return v.ok || failureWithoutText != nil ? nil : (v.kind == .dictation ? "写入失败" : "未成功")
        }
    }
    /// 旧记录没有单独的事项字段。仅剥掉 MatterChat.opening 开场模板第一行末尾的系统标记。
    private static func firstLineWithoutMarker(_ text: String) -> String {
        guard text.hasPrefix("接着聊「"), let end = text.firstIndex(of: "\n"),
              let id = MatterChat.matterID(in: String(text[..<end])),
              text[..<end].hasSuffix("」这件事" + MatterChat.marker(id)),
              text.contains("\n事项文件：") else { return text }
        return String(text[..<end].dropLast(MatterChat.marker(id).count)) + text[end...]
    }
    static func turnText(_ turn: ConversationTurn, index: Int) -> String {
        index == 0 && turn.role == .user ? firstLineWithoutMarker(turn.text) : turn.text
    }
    static func plainText(_ c: ConversationRecord) -> String {
        c.turns.enumerated().map { index, turn in
            let body = turnText(turn, index: index)
            return "\(turn.role == .user ? "我" : c.agent)：\(body)\(turn.error.map { "\n（出错：\($0)）" } ?? "")"
        }.joined(separator: "\n\n")
    }
    func matches(_ q: String) -> Bool {
        if q.isEmpty { return true }
        func hit(_ s: String?) -> Bool { s?.localizedStandardContains(q) ?? false }
        switch self {
        case .conversation(let c):
            return hit(c.app) || hit(c.agent) || hit(c.scene) || hit(c.fieldText)
                || c.turns.contains { hit($0.text) || hit($0.error) || $0.tools.contains(where: hit) }
        case .voice(let v):
            return hit(v.text) || hit(v.app) || hit(v.result) || hit(warning) || hit(Self.label(v.kind)) || hit(v.scene) || hit(v.fieldText)
        }
    }
    static func label(_ type: VoiceRecord.Kind) -> String {
        switch type {
        case .dictation: return "语音输入"
        case .ai: return "AI 手势"
        case .command: return "指令"
        }
    }
    static func rows(conversations: [ConversationRecord], voice: [VoiceRecord], filter: RecordFilter,
                     calendar: Calendar = .current) -> [WorkspaceRecord] {
        let q = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        func keep(_ row: WorkspaceRecord) -> Bool {
            if let day = filter.day, !calendar.isDate(row.date, inSameDayAs: day) { return false }
            return row.matches(q)
        }
        var rows: [WorkspaceRecord] = []
        if filter.kind != .voice {
            rows += conversations.lazy.filter { record in
                let source = BackgroundRecordSource.of(record)
                if filter.kind == .starred { return record.starred != nil }
                if filter.kind == .conversations { return source == nil }
                if filter.kind == .background { return source != nil && (filter.source == nil || source == filter.source) }
                return true
            }.map(Self.conversation).filter(keep)
        }
        if filter.kind == .all || filter.kind == .voice {
            rows += voice.lazy.filter { filter.type == nil || filter.type == $0.kind }.map(Self.voice).filter(keep)
        }
        return rows.sorted { $0.date > $1.date }
    }
}

/// 记录左边的图标：对话这一类画首次触发时所在的应用（桌面上触发的、找不到应用的画默认的对话图标），别的画类型图标
struct RecordLeadingIcon: View {
    let record: WorkspaceRecord
    var size: CGFloat = 15

    var body: some View {
        if let id = record.leadingAppBundleID, let icon = AgentShellStyle.appIcon(id) {
            Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
                .frame(width: size + 4, height: size + 4)
                .help(record.originApp.map { "在 \($0) 中触发" } ?? "触发应用")
        } else {
            Image(systemName: record.symbol).font(.system(size: size))
        }
    }
}

/// 来源图标仅作补充（语音输入、窗口指令）：对话这一类左边已经是来源应用，不再重复。
struct RecordSourceIcon: View {
    let record: WorkspaceRecord

    var body: some View {
        if !record.isConversationKind, let id = record.originBundleID, !id.isEmpty, let icon = AgentShellStyle.appIcon(id) {
            let hint = record.originApp.map { "在 \($0) 中触发" } ?? "触发应用"
            Image(nsImage: icon).renderingMode(.original).resizable()
                .scaledToFit().frame(width: 18, height: 18)
                .help(hint).accessibilityLabel(hint)
        }
    }
}

struct RecordFilter: Equatable {
    var kind: WorkspaceRecordKind = .all
    var type: VoiceRecord.Kind?
    var query = ""
    var day: Date?
    var source: BackgroundRecordSource?
    var isFiltered: Bool { day != nil || type != nil || source != nil || !query.isEmpty }
}

final class WorkspaceRecordsState: ObservableObject {
    @Published var filter = RecordFilter()
    @Published var selection: WorkspaceRecordID?

    func open(_ kind: WorkspaceRecordKind, selection: WorkspaceRecordID? = nil, day: Date? = nil) {
        filter = RecordFilter(kind: kind, day: day)
        self.selection = selection
    }
    func filterBy(_ type: VoiceRecord.Kind) {
        guard filter.kind == .all || filter.kind == .voice else { return }
        switchKind(.voice)
        filter.type = type
    }
    func filterBy(_ source: BackgroundRecordSource) {
        guard filter.kind == .all || filter.kind == .background else { return }
        switchKind(.background)
        filter.source = source
    }
    func switchKind(_ kind: WorkspaceRecordKind) {
        filter.kind = kind
        filter.type = nil
        filter.source = nil
        selection = nil
    }
}

enum WorkspaceDates {
    static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = format
        return f
    }
    static let clock = formatter("HH:mm")
    static let brief = formatter("M/d")
    static let day = formatter("M 月 d 日")
    static let full = formatter("yyyy 年 M 月 d 日")
    static func relative(_ d: Date, compact: Bool = false, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(d, inSameDayAs: now) { return compact ? clock.string(from: d) : "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: yesterday) { return "昨天" }
        if compact { return brief.string(from: d) }
        return (calendar.isDate(d, equalTo: now, toGranularity: .year) ? day : full).string(from: d)
    }
}

/// 用现有数组的不可变快照查全文。每次只发布仍对应当前过滤条件的结果。
private final class RecordSearch: ObservableObject {
    struct Group: Identifiable {
        let id: Date
        var rows: [WorkspaceRecord]
    }
    @Published private(set) var groups: [Group] = []
    @Published private(set) var pending = true
    private var job: Task<Void, Never>?
    private var generation = 0
    func cancel() {
        generation += 1
        job?.cancel()
        job = nil
    }
    func update(_ history: History, _ filter: RecordFilter) {
        cancel()
        pending = true
        let conversations = history.conversations, voice = history.voice, id = generation
        job = Task.detached(priority: .userInitiated) { [weak self] in
            if !filter.query.isEmpty { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled else { return }
            let calendar = Calendar.current
            let rows = WorkspaceRecord.rows(conversations: conversations, voice: voice, filter: filter, calendar: calendar)
            var groups: [Group] = []
            for row in rows {
                if Task.isCancelled { return }
                let date = calendar.startOfDay(for: row.date)
                if groups.last?.id == date { groups[groups.count - 1].rows.append(row) }
                else { groups.append(Group(id: date, rows: [row])) }
            }
            await self?.finish(groups, id: id)
        }
    }
    @MainActor private func finish(_ groups: [Group], id: Int) {
        guard generation == id else { return }
        self.groups = groups
        pending = false
    }
}

struct WorkspaceRecords: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var history: History
    @ObservedObject var state: WorkspaceRecordsState
    @StateObject private var search = RecordSearch()
    @State private var stats = false
    @State private var actionError: String?
    @State private var removal: Removal?
    @State private var copied: WorkspaceRecordID?
    @State private var hovered: WorkspaceRecordID?
    private typealias W = DS.Workspace
    private enum Removal {
        case one(WorkspaceRecordID), allVoice
        var title: String {
            switch self {
            case .one(.conversation): return "删除这段对话？"
            case .one(.voice): return "删除这条语音记录？"
            case .allVoice: return "清空全部语音记录？"
            }
        }
        func detail(in history: History) -> String {
            switch self {
            case .one(.conversation(let id)):
                let n = history.followUps(of: id).count
                let linked = n > 0 ? "接着问进这段对话的 \(n) 条 AI 手势记录也会一起删除。" : ""
                if let record = history.conversation(id), BackgroundRecordSource.of(record) == .report {
                    return "报告文档会保留，原卡片和追问将不可用。" + linked + "永久删除本机记录，不进废纸篓。AI 服务仍可能保留会话。失败时会提示重试。"
                }
                if let record = history.conversation(id), BackgroundRecordSource.of(record) == .task {
                    return "自动任务和运行日志会保留，不能再从任务打开这段对话。" + linked + "永久删除本机记录，不进废纸篓。AI 服务仍可能保留会话。失败时会提示重试。"
                }
                return linked + "永久删除本机记录，不进废纸篓。AI 服务仍可能保留会话。失败时会提示重试。"
            case .one(.voice), .allVoice: return "永久删除本机语音记录，不进废纸篓。对话记录不受影响。若使用过在线服务，服务方留存的内容不会随之删除。"
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let edge = W.inset(proxy.size.width)
            VStack(alignment: .leading, spacing: 0) {
                header(compact: proxy.size.width < 800)
                    .padding(.horizontal, edge)
                    .padding(.top, W.top)
                    .padding(.bottom, W.headerGap)
                if let problem = actionError ?? history.storageIssue {
                    HStack(spacing: 12) {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(W.control).foregroundStyle(W.accent).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("知道了") {
                            if actionError != nil { actionError = nil } else { history.dismissStorageIssue() }
                        }.fixedSize()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(W.warm, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, edge).padding(.bottom, 10)
                }
                if let selection = state.selection {
                    detail(selection).padding(.horizontal, edge).padding(.bottom, 16)
                } else {
                    list(edge: edge)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { refresh() }
        .onDisappear { search.cancel() }
        .onChange(of: state.filter) { _, _ in refresh() }
        .onChange(of: state.selection) { _, _ in copied = nil; actionError = nil }
        .onReceive(history.objectWillChange) { _ in DispatchQueue.main.async { refresh() } }
        .confirmationDialog(removal?.title ?? "", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } }), titleVisibility: .visible, presenting: removal) { action in
            Button("删除", role: .destructive) { delete(action) }
            Button("取消", role: .cancel) { }
        } message: { action in Text(action.detail(in: history)) }
        .sheet(isPresented: $stats) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("本机使用统计").font(.title2.bold())
                    Spacer()
                    Button("完成") { stats = false }.keyboardShortcut(.cancelAction)
                }
                UsageOverview(history: history)
                if !history.conversations.isEmpty { ConversationStatsBand(history: history).padding(.horizontal, -16) }
                if !history.voice.isEmpty { VoiceStatsBand(history: history).padding(.horizontal, -16) }
            }
            .padding(24).frame(width: 780)
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 7 : 13) {
            if state.selection != nil {
                Button { state.selection = nil } label: { Label("返回记录", systemImage: "chevron.left") }
                    .buttonStyle(.plain).font(W.section).keyboardShortcut(.cancelAction)
                Spacer()
            } else {
                WorkspaceHeading("记录")
                HStack(spacing: 2) {
                    ForEach(WorkspaceRecordKind.allCases, id: \.self) { kind in
                        let active = kind == state.filter.kind
                        Button { state.switchKind(kind) } label: {
                            Text(kind.rawValue).font(.system(size: 13, weight: active ? .medium : .regular))
                                .foregroundStyle(active ? W.ink : W.secondary)
                                .frame(width: kind == .voice ? (compact ? 86 : 94) : kind == .background ? (compact ? 73 : 82) : (compact ? 45 : 56), height: 28)
                                .background(active ? W.paper : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WorkspaceHoverStyle(enabled: !active))
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(4).background(W.panel, in: RoundedRectangle(cornerRadius: 9))
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    if ![.conversations, .starred].contains(state.filter.kind) || state.filter.day != nil { filterMenu }
                    Menu {
                        Button("使用统计") { stats = true }
                        Divider()
                        Toggle("保存语音与对话记录", isOn: $m.keepHistory)
                        Button("清空语音记录…", role: .destructive) { removal = .allVoice }.disabled(history.voice.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.system(size: 19, weight: .medium))
                            .foregroundStyle(W.secondary).frame(width: 32, height: 32).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("更多记录选项").help("使用统计、保存设置、清空语音记录")
                }
                WorkspaceSearchField(placeholder: "搜索标题、正文或应用", text: $state.filter.query)
            }
        }
        .frame(height: 36)
    }

    private var filterMenu: some View {
        let active = state.filter.type != nil || state.filter.source != nil || state.filter.day != nil
        return Menu {
            if state.filter.kind == .all || state.filter.kind == .background {
                Section("后台来源") {
                    ForEach(BackgroundRecordSource.allCases, id: \.self) { source in
                        Button { state.filterBy(source) } label: {
                            if state.filter.source == source { Label(source.rawValue, systemImage: "checkmark") }
                            else { Text(source.rawValue) }
                        }
                    }
                }
            }
            if state.filter.kind == .all || state.filter.kind == .voice {
                Section("语音类型") {
                    ForEach([VoiceRecord.Kind.dictation, .ai, .command], id: \.self) { kind in
                        Button { state.filterBy(kind) } label: {
                            if state.filter.type == kind { Label(WorkspaceRecord.label(kind), systemImage: "checkmark") }
                            else { Text(WorkspaceRecord.label(kind)) }
                        }
                    }
                }
            }
            if active {
                Divider()
                Button("清除筛选") { state.filter.source = nil; state.filter.type = nil; state.filter.day = nil }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle" + (active ? ".fill" : ""))
                .font(.system(size: 19, weight: .medium)).foregroundStyle(active ? W.accent : W.secondary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(active ? "更改筛选" : "筛选记录").help("按后台来源或语音类型筛选")
    }

    private func list(edge: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id("start")
                    if state.filter.day != nil || state.filter.type != nil || state.filter.source != nil || !m.keepHistory {
                        HStack(spacing: 10) {
                            if let date = state.filter.day {
                                token(WorkspaceDates.day.string(from: date)) { state.filter.day = nil }
                            }
                            if let type = state.filter.type {
                                token(WorkspaceRecord.label(type)) { state.filter.type = nil }
                            }
                            if let origin = state.filter.source {
                                token(origin.rawValue) { state.filter.source = nil }
                            }
                            if !m.keepHistory {
                                Text("新语音和新对话不保存，继续已有对话仍会更新原记录。")
                                    .font(W.control).foregroundStyle(W.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("开启记录保存") { m.keepHistory = true }
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    if search.groups.isEmpty && !search.pending {
                        empty
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(search.groups) { group in
                                Text(WorkspaceDates.relative(group.id))
                                    .font(.system(size: 15, weight: .semibold))
                                    .accessibilityAddTraits(.isHeader)
                                    .frame(height: 28)
                                    .padding(.top, group.id == search.groups.first?.id ? 0 : 26)
                                ForEach(group.rows) { row in
                                    recordRow(row).id(row.id)
                                        .overlay(alignment: .bottom) { Rectangle().fill(W.line).frame(height: 1) }
                                }
                            }
                        }
                        .allowsHitTesting(!search.pending)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, edge).padding(.bottom, 32)
            }
            .onChange(of: state.filter) { _, _ in scroll.scrollTo("start", anchor: .top) }
            .onAppear {
                if let id = lastOpened { DispatchQueue.main.async { scroll.scrollTo(id, anchor: .center) } }
            }
        }
    }
    @State private var lastOpened: WorkspaceRecordID?
    private func token(_ label: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack { Text(label); Image(systemName: "xmark") }.font(W.caption)
                .padding(.horizontal, 10).frame(height: 28).foregroundStyle(W.accent)
                .background(W.selection, in: Capsule())
        }.buttonStyle(.plain).accessibilityLabel("取消筛选，" + label)
    }
    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 26)).foregroundStyle(W.muted)
            Text(state.filter.isFiltered ? "没有找到匹配的记录" : state.filter.kind == .starred ? "还没有星标对话" :
                    "还没有\(state.filter.kind == .all ? "" : state.filter.kind.rawValue)记录").font(W.section)
            if state.filter.isFiltered {
                Button("清除筛选") { state.open(.all) }
            } else if state.filter.kind == .starred {
                Text("点对话卡片问题右端的星，或在这里的对话上右键「加星标」。关掉以后能从菜单栏和概览找回来接着聊。")
                    .foregroundStyle(W.secondary).font(W.control).multilineTextAlignment(.center).frame(maxWidth: 420)
            } else if m.keepHistory {
                Text("在输入框里说过的话、指令和 AI 对话会保存在这台 Mac 上。")
                    .foregroundStyle(W.secondary).font(W.control)
            }
        }.frame(maxWidth: .infinity, minHeight: 290)
    }

    private func recordRow(_ row: WorkspaceRecord) -> some View {
        var conversation: ConversationRecord?
        if case .conversation(let c) = row { conversation = c }
        return HStack(spacing: W.rowGap) {
            Button {
                lastOpened = row.id
                state.selection = row.id
            } label: {
                HStack(spacing: W.rowGap) {
                    RecordLeadingIcon(record: row).foregroundStyle(W.secondary)
                        .frame(width: W.icon).accessibilityHidden(true)
                    Text(row.title).font(W.body.weight(.medium)).lineLimit(1)
                        .foregroundStyle(row.failureWithoutText == nil ? W.ink : W.secondary)
                        .help("查看" + row.title)
                    Spacer(minLength: 6)
                    if case .conversation(let c) = row, let source = BackgroundRecordSource.of(c), state.filter.source == nil {
                        Text(source.rawValue).font(W.caption).foregroundStyle(W.muted).fixedSize()
                    }
                    if case .voice(let v) = row, v.conversation != nil {
                        Text("接着问").font(W.caption).foregroundStyle(W.muted).fixedSize()
                            .help("这句接进了已有的对话，点开看是哪一个")
                    }
                    if let warning = row.warning {
                        Label(warning, systemImage: "exclamationmark.circle").font(W.control).foregroundStyle(W.accent).fixedSize()
                    }
                    if row.recoverableText == nil && conversation == nil { recordTime(row) }
                }
                .frame(height: 52).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let c = conversation {
                // 星标在时间前面：标了的一直看得见，没标的悬停时出现
                starToggle(c, visible: c.starred != nil || hovered == row.id)
                Button {
                    lastOpened = row.id
                    state.selection = row.id
                } label: {
                    HStack(spacing: W.rowGap) { recordTime(row) }.frame(height: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHidden(true)
            }
            if let text = row.recoverableText {
                Button {
                    copy(text, id: row.id)
                } label: {
                    Label(copied == row.id ? "已复制" : "复制", systemImage: copied == row.id ? "checkmark" : "doc.on.doc")
                        .font(W.control).foregroundStyle(W.accent)
                        .frame(minWidth: 70, minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle())
                .help("复制未能填入的原文")
                .accessibilityLabel(copied == row.id ? "已复制，可再次复制原文" : "复制未能填入的原文")
                Button {
                    lastOpened = row.id
                    state.selection = row.id
                } label: {
                    HStack(spacing: W.rowGap) { recordTime(row) }.frame(height: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("查看未填入的语音记录")
            }
        }
        .padding(.horizontal, W.rowInset)
        .background(hovered == row.id ? W.ink.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .onHover { over in
            if over { hovered = row.id } else if hovered == row.id { hovered = nil }
        }
        .contextMenu {
            switch row {
            case .conversation(let c):
                Button(m.keepHistory ? "继续对话" : "继续对话并更新原记录") {
                    if !m.preview { Coordinator.shared.continueConversation(c.id) }
                }
                Button(c.starred == nil ? "加星标" : "取消星标") { history.setStarred(c.id, c.starred == nil) }
                Button("复制全文") { copy(WorkspaceRecord.plainText(c), id: row.id) }
            case .voice(let v):
                if let id = v.conversation, history.conversation(id) != nil {
                    Button("查看接进的对话") { lastOpened = row.id; state.selection = .conversation(id) }
                }
                if !v.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("复制文字") { copy(v.text, id: row.id) }
                }
            }
            Divider()
            Button("删除…", role: .destructive) { removal = .one(row.id) }
        }
    }

    /// 对话行、详情里的星标：标了实心，点一下切换（关掉以后能从菜单栏、概览、任务面板找回来）
    private func starToggle(_ c: ConversationRecord, visible: Bool = true) -> some View {
        let on = c.starred != nil
        return Button { history.setStarred(c.id, !on) } label: {
            Image(systemName: on ? "star.fill" : "star").font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? W.accent : W.muted)
                .frame(width: 28, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceHoverStyle())
        .opacity(visible ? 1 : 0).allowsHitTesting(visible)
        .help(on ? "取消星标" : "加星标：关掉以后也能在菜单栏、概览里找回来")
        .accessibilityLabel(on ? "取消星标" : "加星标")
    }

    @ViewBuilder private func recordTime(_ row: WorkspaceRecord) -> some View {
        RecordSourceIcon(record: row)
        Text(WorkspaceDates.clock.string(from: row.date)).font(W.control.monospacedDigit())
            .foregroundStyle(W.muted).frame(width: 56, alignment: .trailing)
        Image(systemName: "chevron.right").font(.system(size: 11)).frame(width: 16).foregroundStyle(W.muted)
    }

    @ViewBuilder private func detail(_ id: WorkspaceRecordID) -> some View {
        switch id {
        case .conversation(let uuid):
            if let c = history.conversation(uuid) {
                ConversationDetail(c: c).id(id)
                detailActions(id, text: WorkspaceRecord.plainText(c))
            } else { unavailable }
        case .voice(let uuid):
            if let v = history.voice.first(where: { $0.id == uuid }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            Label(WorkspaceRecord.label(v.kind), systemImage: WorkspaceRecord.voice(v).symbol)
                                .font(W.section)
                            // 详情顶上照旧画来源应用（列表里对话这一类是画在左边的）
                            if let id = v.bundleID, !id.isEmpty, let icon = AgentShellStyle.appIcon(id) {
                                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit().frame(width: 18, height: 18)
                            }
                            if let app = v.app { Text(app).font(W.control).foregroundStyle(W.secondary).lineLimit(1) }
                            Spacer()
                            Text(WorkspaceDates.full.string(from: v.date) + "  " + WorkspaceDates.clock.string(from: v.date))
                                .font(.system(size: 13)).foregroundStyle(W.secondary).fixedSize()
                        }
                        if !v.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(v.text).font(.system(size: 16)).lineSpacing(4).textSelection(.enabled)
                        }
                        if let id = v.conversation {
                            followUpLink(v, to: id)
                        } else {
                            Label(v.result, systemImage: v.ok ? "checkmark.circle" : "exclamationmark.circle")
                                .font(W.control).foregroundStyle(v.ok ? W.secondary : W.accent).textSelection(.enabled)
                        }
                        if let s = v.scene, !s.isEmpty { RecordContextDisclosure(title: "提问时的场景", text: s) }
                        if let f = v.fieldText, !f.isEmpty { RecordContextDisclosure(title: "当时输入框里的内容", text: f) }
                    }
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(W.panel, in: RoundedRectangle(cornerRadius: 14))
                }
                detailActions(id, text: v.text)
            } else { unavailable }
        }
    }

    /// 接着问的 AI 手势：这句交给了哪份对话（点一下看那份对话；不在了照实说）
    @ViewBuilder private func followUpLink(_ v: VoiceRecord, to id: UUID) -> some View {
        if let c = history.conversation(id) {
            Button { state.selection = .conversation(id) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.right")
                    Text(v.result == "接着问主会话" ? "接进主会话" : "接进了对话").foregroundStyle(W.secondary)
                    Text("「" + WorkspaceRecord.conversation(c).title + "」").fontWeight(.medium).lineLimit(1)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                }
                .font(W.control).foregroundStyle(W.accent).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceHoverStyle())
            .help("查看这份对话（\(c.agent)）")
        } else {
            Label("接进的那份对话已不在记录里", systemImage: "arrowshape.turn.up.right")
                .font(W.control).foregroundStyle(W.secondary)
        }
    }

    private func detailActions(_ id: WorkspaceRecordID, text: String) -> some View {
        HStack(spacing: 16) {
            if case .conversation(let uuid) = id {
                Button {
                    if !m.preview { Coordinator.shared.continueConversation(uuid) }
                } label: {
                    Label("继续对话", systemImage: "arrowshape.turn.up.right")
                        .foregroundStyle(W.accent).frame(height: 38).contentShape(Rectangle())
                }
                if let c = history.conversation(uuid) {
                    let on = c.starred != nil
                    Button { history.setStarred(uuid, !on) } label: {
                        Label(on ? "已星标" : "加星标", systemImage: on ? "star.fill" : "star")
                            .frame(minWidth: 74, minHeight: 38).contentShape(Rectangle())
                    }
                    .foregroundStyle(on ? W.accent : W.secondary)
                    .help(on ? "点一下取消星标" : "加星标：关掉以后也能在菜单栏、概览里找回来")
                    .accessibilityLabel(on ? "取消星标" : "加星标")
                }
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button { copy(text, id: id) } label: {
                    Label(copied == id ? "已复制" : "复制全文", systemImage: copied == id ? "checkmark" : "doc.on.doc")
                        .frame(minWidth: 86, minHeight: 38).contentShape(Rectangle())
                }
            }
            if !m.keepHistory, case .conversation = id {
                Text("继续对话会更新原记录").font(W.caption).foregroundStyle(W.secondary)
            }
            Spacer()
            Button { removal = .one(id) } label: {
                Label("删除…", systemImage: "trash").frame(width: 78, height: 38).contentShape(Rectangle())
            }
            .accessibilityIdentifier("record.remove")
        }
        .buttonStyle(WorkspaceHoverStyle()).font(W.control).foregroundStyle(W.secondary)
        .padding(.top, 8).padding(.horizontal, 10)
        .overlay(alignment: .top) { Divider() }
    }

    private var unavailable: some View {
        ContentUnavailableView("记录已移除", systemImage: "clock.badge.exclamationmark")
    }
    private func refresh() { search.update(history, state.filter) }
    private func copy(_ text: String, id: WorkspaceRecordID) {
        guard m.copyRecordText(text) else { actionError = "未能复制文字，请重试。"; return }
        copied = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == id { copied = nil } }
    }
    private func delete(_ action: Removal) {
        switch action {
        case .one(let id):
            switch id {
            case .conversation(let uuid):
                if let activity = RecordConversations.driver?.activity(of: uuid), activity.running || activity.needsUser {
                    actionError = "这段对话还在进行，请先停止或完成它，再删除记录。"
                    return
                }
                guard history.deleteConversation(uuid) else { return }
            case .voice(let uuid):
                guard history.deleteVoice([uuid]) else { return }
            }
            if state.selection == id { state.selection = nil }
        case .allVoice: history.clearVoice()
        }
    }
}
