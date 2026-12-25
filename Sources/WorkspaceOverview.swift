// WorkspaceOverview.swift — 概览只读取已经存在的报告和记录，不创建新的 AI 任务。
import SwiftUI
import AppKit
import Speech
import AVFoundation

enum WorkspaceDigest {
    /// 统计、最近四项及「在记录中查看」使用同一个筛选。定时整理产生的对话不挤占人的最近对话。
    enum Activity: String {
        case personal = "对话", voice = "语音与指令", background = "后台记录"
        var kind: WorkspaceRecordKind {
            switch self {
            case .voice: return .voice
            case .personal: return .conversations
            case .background: return .background
            }
        }
        var unit: String { self == .personal ? "段" : "条" }
        var description: String {
            switch self {
            case .personal: return "按最后更新日统计普通对话，不含自动任务、后台整理、语音和指令"
            case .voice: return "按记录时间统计语音输入、AI 手势和指令"
            case .background: return "按最后更新日统计自动任务与后台整理产生的对话"
            }
        }
        static func scope(_ conversations: [ConversationRecord], _ voice: [VoiceRecord]) -> Self {
            if conversations.contains(where: { BackgroundRecordSource.of($0) == nil }) { return .personal }
            return voice.isEmpty ? .background : .voice
        }
    }
    struct Day: Identifiable, Equatable {
        let id: Date
        var count: Int
    }
    /// 重开的对话按最后更新日分组，与记录页一致。日界线使用日历，避免夏令时造成偏移。
    static func week(_ dates: [Date], now: Date, calendar: Calendar = .current) -> [Day] {
        let start = calendar.startOfDay(for: now)
        let counts = Dictionary(grouping: dates, by: calendar.startOfDay(for:))
        return (-6...0).compactMap { offset in
            guard let id = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Day(id: id, count: counts[id]?.count ?? 0)
        }
    }

    static func tracking(_ matters: [Matter]) -> [Matter] {
        matters.filter { $0.status != .done }.sorted {
            if $0.status.order != $1.status.order { return $0.status.order < $1.status.order }
            let a = $0.lastProgress ?? $0.updated ?? "", b = $1.lastProgress ?? $1.updated ?? ""
            if a != b { return a > b }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    static func detail(_ m: Matter) -> String {
        if m.status == .waiting, let wait = m.waitingOn, !wait.isEmpty { return "等待" + wait }
        let next = [m.next, m.stage, m.summary].first { !$0.isEmpty }
        return [m.status.label, next].compactMap { $0 }.joined(separator: " · ")
    }

    /// 概览右栏「星标对话」最多几行；有星标时「最近」让出这几行（两块加起来还是 4 行左右，和左边「在跟的事项」齐）
    static let starredRows = 2
    static func recentLimit(starred: Int) -> Int { max(2, 4 - min(starred, starredRows)) }

    /// 仅处理显示文本，保留原报告中的数字、单位和空格。
    static func keepUnitsTogether(_ text: String) -> String {
        text.replacing(#/(\d) +([KMGTPE]i?B|B)(?![A-Za-z])/#) { "\($0.1)\u{00A0}\($0.2)" }
    }

    struct Brief {
        let label: String
        let title: String
        let body: String
        var changes: [ReportMatterLine] = []
    }
    static func brief(_ report: ReportMeta, now: Date, calendar: Calendar = .current) -> Brief {
        let label: String
        if report.kind == .weekly { label = "最近周报 · " + DailyDisplay.reportTitle(report, calendar: calendar) }
        else if calendar.isDate(report.date, inSameDayAs: now) { label = "今日日报" }
        else { label = "最近日报 · " + DailyDisplay.reportTitle(report, calendar: calendar) }
        var seen = Set<String>()
        let changed = report.matters?.filter { !DailyDisplay.flat($0.change).isEmpty && seen.insert($0.id).inserted } ?? []
        let headline = report.headline.trimmingCharacters(in: .whitespacesAndNewlines)
        if !changed.isEmpty {
            if changed.count == 1 {
                return Brief(label: label, title: changed[0].title, body: changed[0].change)
            }
            return Brief(label: label, title: "\(changed.count) 件事项有进展", body: "",
                         changes: Array(changed.prefix(2)))
        }
        let detail = report.work?.first?.did ?? report.summary
        return Brief(label: label, title: headline.isEmpty ? "查看报告" : headline,
                     body: headline == detail ? "" : detail)
    }
}

struct WorkspaceOverview: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var history: History
    @ObservedObject var store: DailyStore
    @ObservedObject private var dream = MemoryDream.shared
    @State private var now = Date()
    @State private var selected: Date?
    @State private var hiddenMiss: UUID?
    @State private var copiedMiss: UUID?
    @State private var failedCopy: UUID?
    private typealias W = DS.Workspace

    private var report: ReportMeta? { store.reports.first { $0.kind == .daily } ?? store.reports.first }
    private var activity: WorkspaceDigest.Activity { .scope(history.conversations, history.voice) }
    private var hasRecords: Bool { !history.conversations.isEmpty || !history.voice.isEmpty }
    private var empty: Bool { !hasRecords && store.reports.isEmpty && store.matters.isEmpty }
    private var tracked: [Matter] { WorkspaceDigest.tracking(store.matters) }

    var body: some View {
        // 卡片、柱图与最近四项共享同一批已排序记录，切换日期时只筛这一次的快照。
        let rows = WorkspaceRecord.rows(conversations: history.conversations, voice: history.voice,
                                        filter: RecordFilter(kind: activity.kind))
        let days = WorkspaceDigest.week(rows.map(\.date), now: now)
        return GeometryReader { proxy in
            let edge = W.inset(proxy.size.width)
            let gap: CGFloat = proxy.size.width >= 800 ? 37 : 22
            let left = ((proxy.size.width - 2 * edge - gap) * 348 / 737).rounded()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    WorkspaceHeading("概览")
                    Spacer(minLength: 4)
                    if !empty { recovery }
                    Text(DailyDisplay.dayTitle(now, calendar: .current)).font(.system(size: 14))
                        .foregroundStyle(W.muted).fixedSize()
                }
                .padding(.horizontal, edge).padding(.top, W.top).padding(.bottom, W.headerGap)
                if empty { firstUse.padding(.horizontal, edge) }
                else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if let miss = latestMiss { recoveryRow(miss) }
                            HStack(alignment: .top, spacing: gap) {
                                if let report {
                                    summary(report).frame(width: hasRecords ? left : nil)
                                } else if let latest = rows.first {
                                    entryCard(latest).frame(width: left)
                                }
                                if hasRecords { chart(days) }
                            }
                            HStack(alignment: .top, spacing: gap) {
                                if !store.matters.isEmpty || report != nil {
                                    tracking.frame(width: hasRecords ? left : nil)
                                }
                                if hasRecords {
                                    let stars = selected == nil ? history.starred : []
                                    VStack(alignment: .leading, spacing: 22) {
                                        if !stars.isEmpty { starred(stars) }
                                        recent(rows, hiding: Set(stars.prefix(WorkspaceDigest.starredRows).map(\.id)),
                                               limit: WorkspaceDigest.recentLimit(starred: stars.count))
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, edge).padding(.bottom, 25)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { reload() }
        .onChange(of: m.shown) { _, _ in reload() }
        .onChange(of: dream.revision) { _, _ in reload() }
        .onChange(of: activity) { _, _ in selected = nil }
        .onChange(of: days) { _, values in
            if let selected, !values.contains(where: { $0.id == selected && $0.count > 0 }) { self.selected = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in reload() }
    }

    private func reload() {
        now = Date()
        store.reload()
    }
    private func show(_ selection: DailySelection) {
        DailyPageNavigator.shared.target = DailyTarget(selection: selection)
        m.navigate(.daily)
    }
    private var latestMiss: VoiceRecord? {
        guard let item = history.voice.first(where: { $0.kind == .dictation }), !item.ok,
              !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              item.id != hiddenMiss, Calendar.current.isDate(item.date, inSameDayAs: now) else { return nil }
        return item
    }

    @ViewBuilder private var recovery: some View {
        if !m.enabled {
            fix("恢复全局手势", symbol: "play.fill", navigates: false) { m.enabled = true }
        } else if m.missingRequired > 0 {
            let label = m.missingRequired > 1 ? "查看所需权限" : !m.axTrusted ? "开启辅助功能" :
                m.micStatus != .authorized ? "开启麦克风" : "开启语音识别"
            fix(label, symbol: "lock.open") { m.navigate(.permissions) }
        }
    }
    private func fix(_ text: String, symbol: String, navigates: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                Text(text)
                if navigates { chevron }
            }
            .font(W.control).foregroundStyle(W.accent).padding(.horizontal, 11).frame(height: 32)
            .background(W.selection, in: Capsule())
        }.buttonStyle(.plain)
    }
    private func recoveryRow(_ miss: VoiceRecord) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "mic.badge.xmark").foregroundStyle(W.accent)
            Text("听写内容写入失败").font(W.control)
            Text(miss.text).font(W.body).lineLimit(1).foregroundStyle(W.secondary)
            Spacer(minLength: 8)
            Button(copiedMiss == miss.id ? "已复制" : (failedCopy == miss.id ? "重试复制" : "复制文字")) {
                let success = m.copyRecordText(miss.text)
                failedCopy = success ? nil : miss.id
                if !m.preview { AccessibilityNotification.Announcement(success ? "已复制" : "复制失败，请重试").post() }
                guard success else { return }
                copiedMiss = miss.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if copiedMiss == miss.id { copiedMiss = nil }
                }
            }.buttonStyle(.dsSecondary).fixedSize().disabled(copiedMiss == miss.id)
            Button { hiddenMiss = miss.id } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(.plain).accessibilityLabel("收起提醒，保留语音记录")
        }
        .padding(.horizontal, 16).frame(height: 54).background(W.warm, in: RoundedRectangle(cornerRadius: 12))
    }

    private var missingPermissions: String {
        let missing = WorkspaceVoiceDraft.missing(mic: m.micStatus == .authorized, speech: m.speechStatus == .authorized)
        if missing.isEmpty { return "允许辅助功能后，就能用手势操作其他 App。" }
        return "语音输入需要" + missing + (m.axTrusted ? "权限。" : "，操作其他 App 还需要辅助功能。")
    }

    private var firstUse: some View {
        VStack(spacing: 14) {
            if !m.enabled || m.missingRequired > 0 {
                Image(systemName: !m.enabled ? "pause.circle" : "lock").font(.system(size: 30)).foregroundStyle(W.accent)
                Text(!m.enabled ? "全局手势已暂停" : "还需要开启权限")
                    .font(.system(size: 18, weight: .semibold))
                if m.enabled {
                    Text(missingPermissions)
                        .font(W.body).foregroundStyle(W.secondary)
                }
                recovery
                if m.enabled {
                    if m.micStatus == .authorized && m.speechStatus == .authorized {
                        Button("练习语音操作") { m.presentGuide(practice: true) }.buttonStyle(.dsSecondary)
                    } else {
                        Button("查看手势指南") { m.navigate(.guide) }.buttonStyle(.dsSecondary)
                    }
                }
            } else {
                Image(systemName: m.keepHistory ? "hand.tap" : "lock").font(.system(size: 30)).foregroundStyle(W.accent)
                Text(m.keepHistory ? "可以开始使用 TapKite 了" : "记录保存已关闭").font(.system(size: 18, weight: .semibold))
                if m.keepHistory && m.desktopEnabled && (m.mouseLongPress || m.trackpadLongPress) {
                    Text("在桌面空白处按住，说「打开日历」，再松手。").font(W.body).foregroundStyle(W.secondary)
                } else if !m.keepHistory {
                    Text("语音和新对话不会加入记录。").font(W.body).foregroundStyle(W.secondary)
                }
                HStack(spacing: 14) {
                    if m.keepHistory {
                        Button("练习语音操作") { m.presentGuide(practice: true) }.buttonStyle(.dsPrimary)
                        Button("调整手势设置") { m.navigate(.touch) }.buttonStyle(.dsSecondary)
                    } else {
                        Button("查看记录设置") { m.navigate(.general) }.buttonStyle(.dsSecondary)
                    }
                }
                .controlSize(.large).padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 80)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).frame(width: 12).accessibilityHidden(true)
    }
    private func summary(_ report: ReportMeta) -> some View {
        let brief = WorkspaceDigest.brief(report, now: now)
        return feature("doc.text", brief) { show(.report(report.kind, report.name)) }
    }
    private func entryCard(_ row: WorkspaceRecord) -> some View {
        let scope = activity
        return feature(row.symbol, recentBrief(row)) {
            m.showRecords(scope.kind, selection: row.id)
        }
    }
    private func recentBrief(_ row: WorkspaceRecord) -> WorkspaceDigest.Brief {
        let time = WorkspaceDates.relative(row.date, now: now) + " " + WorkspaceDates.clock.string(from: row.date)
        let label: String
        switch row {
        case .voice(let v):
            if latestMiss?.id == v.id {
                let app = v.app?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .init(label: "查看最近听写", title: app.isEmpty ? "听写内容写入失败" : app, body: time)
            }
            label = "查看最近的" + WorkspaceRecord.label(v.kind)
        case .conversation(let c):
            switch BackgroundRecordSource.of(c) {
            case .task: label = "查看最近的任务对话"
            case .report: label = "查看最近的整理对话"
            case nil: label = "查看最近的对话"
            }
        }
        return .init(label: label, title: row.title, body: time)
    }
    private func feature(_ symbol: String, _ brief: WorkspaceDigest.Brief, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: brief.changes.isEmpty ? 12 : 8) {
                HStack(spacing: 7) {
                    Image(systemName: symbol)
                    Text(brief.label).lineLimit(1)
                    chevron
                }.foregroundStyle(W.accent).font(.system(size: 15, weight: .semibold))
                Text(brief.title).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                if !brief.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(brief.changes, id: \.id) { change in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(DailyDisplay.flat(change.title)).fontWeight(.semibold)
                                    .lineLimit(1).frame(maxWidth: 100, alignment: .leading)
                                Text(WorkspaceDigest.keepUnitsTogether(DailyDisplay.flat(change.change))).foregroundStyle(W.secondary)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .font(.system(size: 14))
                            .help(change.title + " · " + change.change)
                        }
                    }
                } else if !brief.body.isEmpty {
                    Text(WorkspaceDigest.keepUnitsTogether(brief.body)).font(.system(size: 14)).lineLimit(3).lineSpacing(3)
                        .foregroundStyle(W.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 166, alignment: .leading)
            .background(W.panel, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(WorkspaceHoverStyle())
    }

    private func chart(_ items: [WorkspaceDigest.Day]) -> some View {
        let total = items.reduce(0) { $0 + $1.count }
        let peak = max(items.map(\.count).max() ?? 1, 1)
        let scope = activity
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(scope == .personal ? "按日期找对话" : scope.rawValue).font(W.section)
                Spacer()
                Text("近 7 天 · \(total) \(scope.unit)")
                    .foregroundStyle(W.secondary).font(.system(size: 14))
            }.accessibilityElement(children: .combine).accessibilityHint(scope.description).help(scope.description)
            HStack(spacing: 4) {
                ForEach(items) { day in
                    Button {
                        if day.count > 0 { selected = day.id == selected ? nil : day.id }
                    } label: {
                        VStack(spacing: 5) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 5)
                                .fill(day.id == selected ? W.accent : (day.count == 0 ? W.muted.opacity(0.60) : W.secondary))
                                .frame(width: 22, height: day.count == 0 ? 3 : max(5, 61 * CGFloat(day.count) / CGFloat(peak)))
                            Text(day.id == items.last?.id ? "今" : String(Calendar.current.component(.day, from: day.id)))
                                .font(W.caption).foregroundStyle(day.id == selected ? W.accent : W.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceHoverStyle())
                    .accessibilityRespondsToUserInteraction(day.count > 0)
                    .accessibilityLabel(WorkspaceDates.day.string(from: day.id) + "，\(day.count)" + scope.unit + scope.rawValue)
                    .accessibilityAddTraits(day.id == selected ? .isSelected : [])
                    .help("\(WorkspaceDates.day.string(from: day.id))　\(day.count) \(scope.unit)\n\(scope.description)")
                }
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 166, alignment: .leading)
        .background(W.panel, in: RoundedRectangle(cornerRadius: 18))
    }

    private func heading(_ name: String, more: String, clearDate: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).font(W.section).accessibilityAddTraits(.isHeader)
            if clearDate {
                Button { selected = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                        .foregroundStyle(W.muted).frame(width: 28, height: 30).contentShape(Rectangle())
                }.buttonStyle(WorkspaceHoverStyle()).help("清除日期筛选").accessibilityLabel("清除日期筛选")
            }
            Spacer(minLength: 0)
            Button(action: action) {
                HStack(spacing: 5) { Text(more); chevron }
                    .font(W.control).foregroundStyle(W.secondary)
                    .padding(.horizontal, 2).frame(height: 30).contentShape(Rectangle())
            }.buttonStyle(WorkspaceHoverStyle())
        }
        .padding(.bottom, 10)
    }

    private var tracking: some View {
        let matters = tracked
        return VStack(alignment: .leading, spacing: 0) {
            if let first = matters.first ?? store.matters.first {
                heading("在跟的事项", more: "查看全部") { show(.matter(first.id)) }
            } else { Text("在跟的事项").font(W.section).frame(height: 30, alignment: .leading) }
            if matters.isEmpty {
                Text("目前没有在跟的事项").font(W.body).foregroundStyle(W.secondary).padding(.vertical, 18)
            }
            ForEach(matters.prefix(4), id: \.id) { matter in
                matterRow(matter)
                    .overlay(alignment: .bottom) { if matter.id != matters.prefix(4).last?.id { line } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var line: some View { Rectangle().fill(W.line).frame(height: 1) }
    private func matterRow(_ matter: Matter) -> some View {
        let tone = matter.status == .active ? DS.Color.dynamic(light: 0xDE890F, dark: 0xF7B054) :
            (matter.status == .waiting ? DS.Color.info : W.muted.opacity(0.65))
        return Button { show(.matter(matter.id)) } label: {
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 10) {
                        Circle().fill(tone).frame(width: 8, height: 8).padding(.leading, 2)
                        Text(matter.title).font(W.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        if let value = matter.lastProgress ?? matter.updated {
                            Text(DailyDisplay.short(value)).font(W.caption).foregroundStyle(W.muted).fixedSize()
                        }
                    }
                    Text(WorkspaceDigest.detail(matter)).font(W.caption).foregroundStyle(W.secondary)
                        .lineLimit(1).padding(.leading, 20)
                }
                chevron.foregroundStyle(W.muted)
            }.frame(height: 61).padding(.trailing, 4).contentShape(Rectangle())
        }.buttonStyle(WorkspaceHoverStyle())
    }
    /// 星标对话：点一下直接接着聊（还开着的拿到手边，关掉了照记录重新打开），和菜单栏「星标对话」一样；更多的在记录页「星标」里
    private func starred(_ stars: [ConversationRecord]) -> some View {
        let shown = stars.prefix(WorkspaceDigest.starredRows)
        return VStack(spacing: 0) {
            heading("星标对话", more: stars.count > shown.count ? "全部 \(stars.count) 个" : "查看全部") {
                m.showRecords(.starred)
            }
            ForEach(shown) { c in
                let title = WorkspaceRecord.conversation(c).title
                Button { if !m.preview { Coordinator.shared.openConversation(c.id) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "star.fill").font(.system(size: 14)).frame(width: 18).foregroundStyle(W.accent)
                        Text(title).lineLimit(1).font(.system(size: 15, weight: .medium))
                        Spacer(minLength: 0)
                        Text(WorkspaceDates.relative(c.updated, compact: true, now: now))
                            .font(.system(size: 14)).foregroundStyle(W.muted).fixedSize()
                        Image(systemName: "arrowshape.turn.up.right").font(.system(size: 11, weight: .medium))
                            .frame(width: 14).foregroundStyle(W.muted).accessibilityHidden(true)
                    }
                    .padding(.trailing, 3).frame(height: 61).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle())
                .help("接着聊：" + title)
                .accessibilityLabel("接着聊：" + title)
                .contextMenu {
                    Button("在记录中查看") { m.showConversation(c.id, in: history) }
                    Button("取消星标") { history.setStarred(c.id, false) }
                }
                .overlay(alignment: .bottom) { if c.id != shown.last?.id { line } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recent(_ all: [WorkspaceRecord], hiding starred: Set<UUID> = [], limit: Int = 4) -> some View {
        let scope = activity
        let pool = starred.isEmpty ? all : all.filter { row in
            if case .conversation(let c) = row { return !starred.contains(c.id) }
            return true
        }
        let rows = (selected.map { day in pool.filter { Calendar.current.isDate($0.date, inSameDayAs: day) } } ?? pool).prefix(limit)
        let noun = scope.rawValue
        let title = selected.map { WorkspaceDates.brief.string(from: $0) + " 的" + noun } ?? "最近" + noun
        return VStack(spacing: 0) {
            heading(title, more: selected == nil ? "查看记录" : "在记录中查看", clearDate: selected != nil) {
                m.showRecords(scope.kind, day: selected)
            }
            ForEach(rows) { row in
                Button { m.showRecords(scope.kind, selection: row.id, day: selected) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: row.symbol).font(.system(size: 15)).frame(width: 18).foregroundStyle(W.secondary)
                        Text(row.title).lineLimit(1).font(.system(size: 15, weight: .medium))
                        Spacer(minLength: 0)
                        Text(selected == nil ? WorkspaceDates.relative(row.date, compact: true, now: now) : WorkspaceDates.clock.string(from: row.date))
                            .font(.system(size: 14)).foregroundStyle(W.muted).fixedSize()
                        chevron.foregroundStyle(W.muted)
                    }
                    .padding(.trailing, 3).frame(height: 61).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle())
                .overlay(alignment: .bottom) { if row.id != rows.last?.id { line } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
