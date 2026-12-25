import AppKit
import SwiftUI

extension DailyDisplay {
    /// 进度行没有独立的会话 ID。只链接同日且明确记录这件事项有进展的唯一日报，绝不按标题猜原对话。
    static func progressReports(_ matter: String, reports: [ReportMeta]) -> [String: ReportMeta] {
        let linked = reports.filter { report in
            report.kind == .daily && validReport(.daily, report.name) &&
                (report.touched.contains(matter) || report.matters?.contains { $0.id == matter } == true)
        }
        return Dictionary(grouping: linked, by: { String($0.name.prefix(10)) })
            .compactMapValues { $0.count == 1 ? $0.first : nil }
    }
}

/// 事项详情读取目前的状态。报告中的交付记录和完成依据只作为来源，不写回历史文档。
struct DailyMatterDetail: View {
    let matter: Matter
    @ObservedObject var store: DailyStore
    @ObservedObject var reading: DailyReading
    let previous: DailySelection?
    let actions: DailyPageActions
    let calendar: Calendar
    let now: Date
    let dreamRunning: Bool
    let layout: DailyArchiveLayout
    let navigate: (DailyTarget) -> Void

    private var reports: [(meta: ReportMeta, how: String)] {
        DailyDisplay.appearances(matter.id, reports: store.reports, calendar: calendar)
    }

    /// 只把最新日报里明确属于这件事、当前对话中仍待决的卡片当作「去拍板」。
    private var decision: (id: UUID, title: String)? {
        guard matter.status == .active, let latest = DailyDisplay.latestDaily(store.reports) else { return nil }
        for item in latest.todo where item.matter == matter.id && item.action == .decide {
            if !store.dismissed.contains(item.conversation), let record = actions.source.record(item.conversation),
               let decision = DailyDecision(record: record) { return (item.conversation, decision.title) }
        }
        return nil
    }

    private var current: String {
        if matter.status == .done { return matter.doneOn.map { DailyDisplay.short($0) + " 办完" } ?? "" }
        if let person = matter.waitingOn, !person.isEmpty {
            return "等" + person + (matter.next.isEmpty ? "" : " · " + matter.next)
        }
        return matter.next.isEmpty ? matter.stage : matter.next
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let back = previous, case .report(let kind, let name) = back, let report = store.meta(kind, name) {
                        let title = kind == .daily ? DailyDisplay.dayStamp(report.date, calendar: calendar) + " 日报" :
                            DailyDisplay.weekName(report, calendar: calendar)
                        Button { navigate(DailyTarget(selection: back)) } label: {
                            Label("返回 " + title, systemImage: "chevron.left")
                                .font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
                                .frame(minHeight: 28)
                        }
                        .buttonStyle(.plain).padding(.bottom, 8)
                    }
                    header
                    if reading.sources { evidence }
                    else {
                        story
                        timeline
                        related
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 26)
                .background(DailyScrollProbe(offset: reading.sources ? reading.sourcesScroll : reading.scroll))
            }
            .id(reading.sources)
            DailyRule().padding(.leading, -layout.inset).padding(.trailing, -layout.rightInset)
            ViewThatFits(in: .horizontal) {
                actionRow(compact: false)
                actionRow(compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 13).padding(.bottom, 20)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(matter.title).font(.system(size: 18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                DailyActionLink(title: reading.sources ? "返回进展" : "决定与来源", color: DS.Workspace.secondary, arrow: !reading.sources) {
                    reading.sources.toggle()
                }.fixedSize()
            }
            .frame(minHeight: 32)
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Text(matter.status.label).font(DS.Workspace.caption.weight(.semibold))
                    .foregroundStyle(statusColor).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(statusBackground, in: Capsule()).fixedSize()
                Text(current).font(DS.Workspace.control.weight(.regular))
                    .foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if !reading.sources, let item = decision {
                    DailyActionLink(title: item.title) { openConversation(item.id) }
                        .fixedSize().help("回原对话 · " + item.title)
                }
            }
            .frame(minHeight: 31)
        }
        .padding(.bottom, 15)
    }

    private var statusColor: Color {
        switch matter.status {
        case .active: return DS.Workspace.accent
        case .waiting: return DailyPalette.blue
        case .paused: return DS.Workspace.secondary
        case .done: return DailyPalette.check
        }
    }
    private var statusBackground: Color {
        switch matter.status {
        case .active: return DS.Workspace.selection
        case .waiting, .done: return statusColor.opacity(0.11)
        case .paused: return DS.Workspace.panel
        }
    }

    @ViewBuilder private var story: some View {
        let lines = DailyDisplay.matterStory(matter)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    let expanded = reading.story.contains(index)
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(line.label).font(DS.Workspace.control.weight(.semibold))
                            .foregroundStyle(DS.Workspace.accent).frame(width: 86, alignment: .leading)
                        if line.label == MatterStory.outcome {
                            Text(line.text).font(DS.Workspace.body).lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else if expanded {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(line.text).font(DS.Workspace.body).lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button { reading.story.remove(index) } label: {
                                    Image(systemName: "chevron.up").font(DS.Workspace.caption).frame(width: 20, height: 23)
                                }.buttonStyle(.plain).accessibilityLabel("收起" + line.label)
                            }
                        } else {
                            ViewThatFits(in: .horizontal) {
                                Text(line.text).font(DS.Workspace.body).fixedSize().textSelection(.enabled)
                                Button { reading.story.insert(index) } label: {
                                    HStack(spacing: 7) {
                                        Text(line.text).font(DS.Workspace.body).lineLimit(1)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "chevron.down").font(DS.Workspace.caption)
                                            .foregroundStyle(DS.Workspace.muted).frame(width: 20, height: 23)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).help(line.text)
                                .accessibilityLabel(line.label + "，" + line.text).accessibilityHint("展开全文")
                            }
                            .frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.vertical, 17).padding(.horizontal, 18).dailyBorder()
        }
    }

    @ViewBuilder private var timeline: some View {
        let entries = DailyDisplay.timeline(matter)
        if !entries.isEmpty {
            let byDay = DailyDisplay.progressReports(matter.id, reports: store.reports)
            heading("进度")
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let last = index == entries.count - 1
                HStack(alignment: .top, spacing: 10) {
                    Text(entry.dateLabel).font(DS.Workspace.caption.monospacedDigit())
                        .foregroundStyle(DS.Workspace.muted).frame(width: 42, height: 22, alignment: .trailing)
                    ZStack {
                        Circle().fill(DS.Workspace.paper)
                        if entry.check != nil {
                            Circle().fill(DailyPalette.blue.opacity(0.12))
                            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DailyPalette.blue)
                        } else {
                            Circle().fill(DailyPalette.point).frame(width: 6, height: 6)
                        }
                    }
                    .frame(width: 22, height: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let check = entry.checkLabel {
                                let expanded = reading.checkDetails.contains(entry.id)
                                if entry.check?.time != nil || entry.check?.place != nil {
                                    Button {
                                        if expanded { reading.checkDetails.remove(entry.id) }
                                        else { reading.checkDetails.insert(entry.id) }
                                    } label: {
                                        HStack(spacing: 3) {
                                            Text("核实").font(DS.Workspace.control)
                                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 10))
                                        }
                                        .foregroundStyle(DailyPalette.blue).frame(minHeight: 22).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).fixedSize().help(check)
                                    .accessibilityLabel("核实依据").accessibilityValue(expanded ? "已展开" : "已收起")
                                } else {
                                    Text("核实").font(DS.Workspace.control).foregroundStyle(DailyPalette.blue).fixedSize()
                                }
                            }
                            Text(entry.text).font(DS.Workspace.control.weight(.regular)).lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 22).textSelection(.enabled)
                            if let report = byDay[entry.date] {
                                Button { navigate(DailyTarget(selection: .report(.daily, report.name))) } label: {
                                    Label("当日日报", systemImage: "doc.text").font(DS.Workspace.caption)
                                        .foregroundStyle(DS.Workspace.secondary)
                                }.buttonStyle(.plain).fixedSize()
                                    .accessibilityLabel("查看" + entry.dateLabel + "日报")
                            }
                        }
                        if reading.checkDetails.contains(entry.id), let check = entry.checkLabel {
                            Text(check).font(DS.Workspace.control.weight(.regular)).foregroundStyle(DS.Workspace.secondary)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, last ? 0 : 17)
                .background(alignment: .leading) {
                    if !last { Rectangle().fill(DS.Workspace.line).frame(width: 1).offset(x: 62.5, y: 11) }
                }
            }
        }
    }

    @ViewBuilder private var related: some View {
        if !matter.sources.isEmpty {
            heading("核对位置")
            sourceList
        }
        if !matter.conversations.isEmpty {
            heading("相关对话")
            conversationList
        }
        if !reports.isEmpty {
            heading("相关日报与周报")
            ForEach(Array(reports.enumerated()), id: \.offset) { _, a in
                let target = DailySelection.report(a.meta.kind, a.meta.name)
                let completed = a.meta.done.contains { $0.kind == .matter && $0.matter == matter.id }
                let title = DailyDisplay.reportTitle(a.meta, calendar: calendar) + (a.meta.kind == .daily ? " 日报" : " 周报")
                reference("doc.text", title, detail: a.how) {
                    navigate(DailyTarget(selection: target, section: completed ? DreamReportLayout.done.anchor : nil))
                }
            }
        }
        if !matter.problems.isEmpty {
            Text("事项文件里有 \(matter.problems.count) 处要补，下一轮整理会补上")
                .font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                .help(matter.problems.joined(separator: "\n")).padding(.top, 14)
        }
    }

    @ViewBuilder private var evidence: some View {
        let facts = DailyDisplay.matterFacts(matter)
        if !facts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(line.label).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                            .frame(width: 75, alignment: .leading)
                        Text(line.text).font(DS.Workspace.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }
            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
        }
        let evidence = reports.flatMap { report in report.meta.done.filter { $0.kind == .matter && $0.matter == matter.id } }
        if !evidence.isEmpty {
            heading("完成依据")
            ForEach(Array(evidence.enumerated()), id: \.offset) { _, item in
                Text(item.evidence).font(DS.Workspace.body).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).padding(.vertical, 4)
            }
        }
        related
        heading("事项文件")
        reference("folder", matter.fileName, detail: "在访达中显示") { actions.revealInFinder(store.matterStore.url(matter.id)) }
    }

    private var conversationList: some View {
        ForEach(Array(matter.conversations.enumerated()), id: \.offset) { _, id in
            let record = actions.source.record(id)
            if let record {
                let first = MatterChat.plain(record.title)
                reference("bubble.left", first, detail: DailyDisplay.when(record.started, now: now, calendar: calendar)) {
                    openConversation(id)
                }
            } else {
                Text(DreamReportLayout.convGone).font(DS.Workspace.control)
                    .foregroundStyle(DS.Workspace.muted).frame(minHeight: 35)
            }
        }
    }

    private var sourceList: some View {
        ForEach(Array(matter.sources.enumerated()), id: \.offset) { _, line in
            let link = DailyDisplay.sourceLink(line)
            if let target = link.target {
                switch target {
                case .url(let url): reference("globe", line) { actions.openURL(url) }
                case .path(let path):
                    reference("folder", line) {
                        var directory: ObjCBool = false
                        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory) else {
                            store.say("找不到 \(path)", warning: true); return
                        }
                        let url = URL(fileURLWithPath: path)
                        if directory.boolValue, !NSWorkspace.shared.isFilePackage(atPath: path) {
                            actions.openURL(url)
                        } else {
                            actions.revealInFinder(url)
                        }
                    }
                }
            } else {
                Text(line).font(DS.Workspace.body).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(DS.Workspace.section).frame(minHeight: 24)
            .accessibilityAddTraits(.isHeader).padding(.top, 20).padding(.bottom, 11)
    }

    private func reference(_ symbol: String, _ text: String, detail: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: symbol).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                    .frame(width: 16)
                Text(text).font(DS.Workspace.control.weight(.regular)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !detail.isEmpty {
                    Text(detail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                        .lineLimit(1).frame(maxWidth: 138, alignment: .trailing)
                }
                DailyChevron(open: false)
            }
            .multilineTextAlignment(.leading).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 35).contentShape(Rectangle())
        }
        .buttonStyle(DailyRowStyle(radius: 6)).help(text + (detail.isEmpty ? "" : " · " + detail))
    }

    private func openConversation(_ id: UUID) {
        guard actions.source.record(id) != nil else { store.say(DreamReportLayout.convGone, warning: true); return }
        actions.openConversation(id)
    }

    private func actionRow(compact: Bool) -> some View {
        HStack(spacing: 16) {
            Button { actions.discussMatter(matter) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "bubble.left")
                    Text("新对话 · 预览摘要…")
                }
            }
            .buttonStyle(.dsPrimary).fixedSize()
            .help("先预览，确认后才把摘要发送到新对话")
            .accessibilityIdentifier("matter.preview")
            Spacer(minLength: 0)
            if compact {
                Menu("改状态") { statusActions }.menuStyle(.borderlessButton).fixedSize()
                    .disabled(dreamRunning)
            } else { statusActions }
        }
    }

    private var statusActions: some View {
        ForEach(Array(DailyDisplay.statusActions(matter.status).enumerated()), id: \.offset) { _, action in
            let label = action.status == .active ? "恢复进行中" : action.status == .done ? "标成办完" : action.title
            Button {
                guard !dreamRunning else { return }
                store.setStatus(matter, action.status, today: DreamDates.day(now))
            } label: {
                Text(label).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                    .padding(.horizontal, 6).frame(minHeight: 35).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(dreamRunning).fixedSize()
            .help(dreamRunning ? "整理结束后才能修改" : "只修改事项当前状态，保留已生成的报告")
        }
    }
}
