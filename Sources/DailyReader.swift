import SwiftUI
import AppKit

/// 正文只索引本份存档。卡片、目前的事项状态、当前会话是否仍存在由阅读时的模型补入。
struct DailyReaderDocument {
    let sections: [DailyDisplay.DocSection]
    let weekMatters: [DailyReportText.Entry]
    let weekDailies: [DailyReportText.Entry]
    let projects: [DailyProjectsDisplay.Row]
    let exclusionNotice: String?
    var hasProjectSection: Bool { !projects.isEmpty || exclusionNotice != nil }
    let weeklyLead: [DailyDisplay.KeyLine]
    let weeklyPreview: [DailyDisplay.KeyLine]
    let todo: DailyDisplay.DocSection?

    init(meta: ReportMeta, markdown: String?) {
        typealias L = DreamReportLayout
        exclusionNotice = meta.kind == .daily ? DreamProjectRules.projectExclusionNotice(meta.unverifiedProjectSessions) : nil
        let parts = DailyDisplay.docSections(markdown ?? "", kind: meta.kind)
        sections = parts + [DailyDisplay.notesSection(meta, id: parts.count)].compactMap { $0 }
        todo = parts.first { $0.layout == L.todo }
        if meta.kind == .weekly {
            let keys = DailyDisplay.keyLines(markdown: markdown ?? "", meta: meta)
            weekMatters = DailyReportText.weekMatters(parts.first { $0.layout == L.weekMatters }, lead: keys)
            weekDailies = DailyReportText.weekDailies(parts.first { $0.layout == L.weekDailies })
            projects = DailyProjectsDisplay.weeklyRows(parts.first { $0.layout == L.weekProjects })
            weeklyLead = keys.count > 1 ? keys.filter { $0.label != L.Key.week } : keys
            weeklyPreview = DailyReportText.weekLead(weeklyLead, stuck: parts.first { $0.layout == L.weekStuck })
        } else {
            weekMatters = []
            weekDailies = []
            projects = DailyProjectsDisplay.rows(meta)
            weeklyLead = []
            weeklyPreview = []
        }
    }

    struct Jump: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// 普通滚动跟随正文上沿。到底时末节可能无法贴顶，仍需选中它。
    static func activeSection(_ frames: [String: CGRect], viewport: CGFloat, end: CGFloat) -> String? {
        let visible = frames.filter { $0.value.maxY > 0 && $0.value.minY < viewport }
        let threshold: CGFloat = end <= viewport + 1 && end > 0 ? viewport : 26
        return visible.filter { $0.value.minY <= threshold }.max { $0.value.minY < $1.value.minY }?.key
            ?? visible.min { $0.value.minY < $1.value.minY }?.key
    }

    /// 手工改写的 Markdown 不得凭链接新建无关事项对话。日报核对元信息，周报核对生成器写入的路径和 ID。
    func allowsCardLink(_ raw: String, meta: ReportMeta, matters: [Matter], exists: (UUID) -> Bool) -> Bool {
        if let id = AICardProtocol.conversationID(fromLink: raw) { return exists(id) }
        if AICardProtocol.memoryKey(fromLink: raw) != nil { return true }
        guard let id = AICardProtocol.matterChatID(fromLink: raw), matters.contains(where: { $0.id == id }) else { return false }
        if meta.kind == .weekly { return weekMatters.contains { $0.target == .matter(id) } }
        return meta.touched.contains(id) || meta.work?.contains { $0.matter == id } == true ||
            meta.matters?.contains { $0.id == id } == true || meta.todo.contains { $0.matter == id }
    }

    /// 正文没有的模块不放定位入口。外部带锚链接仍能看旧格式文档的相应段落。
    func jumps(meta: ReportMeta, memory: Bool, legacyWork: Bool, workTitle: String = "工作") -> [Jump] {
        var result = [Jump]()
        if meta.kind == .daily, meta.inbox?.isEmpty == false { result.append(Jump(id: DreamReportLayout.inbox.anchor, title: "找过你")) }
        if meta.kind == .daily, meta.work?.isEmpty == false || legacyWork {
            result.append(Jump(id: DreamReportLayout.today.anchor, title: workTitle))
        }
        if !meta.done.isEmpty { result.append(Jump(id: DreamReportLayout.done.anchor, title: "办完了")) }
        if hasProjectSection { result.append(Jump(id: DreamReportLayout.projects.anchor, title: "项目")) }
        if meta.kind == .daily, memory { result.append(Jump(id: DreamReportLayout.memory.anchor, title: "记忆改动")) }
        return result
    }
}

/// 跳转和手动滚动都以正文中实际可见的章节为准，读取存档时的锚点名保持不变。
private struct DailySectionPositions: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static let content = "report-content"
    static let viewport = "report-viewport"
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func reportSection(_ id: String, in space: Namespace.ID) -> some View {
        background {
            GeometryReader { geo in
                Color.clear.preference(key: DailySectionPositions.self, value: [id: geo.frame(in: .named(space))])
            }
        }.id(id)
    }
}

struct DailyReportDetail: View {
    let meta: ReportMeta
    let markdown: String?
    let markdownURL: URL
    let latest: Bool
    let actions: DailyPageActions
    let calendar: Calendar
    @Binding var focusSection: String?
    @Binding var focusProject: Int?
    let navigate: (DailyTarget) -> Void
    let matters: [Matter]
    let onMessage: (String, Bool) -> Void
    let dismissals: Set<UUID>
    let onSettings: () -> Void
    let latestName: String?
    let footerInset: EdgeInsets
    let doc: DailyReaderDocument

    @StateObject private var model: DailyRecordModel
    @ObservedObject var reading: DailyReading
    @State private var openOriginal = false
    @State private var originalAnchor: String?
    @State private var openMatters: Set<String>
    @State private var askHeight: CGFloat = DailyAskField.lineHeight
    @State private var askAnchor = DailyAnchorHolder()
    private let clock: () -> Date
    @State private var today: Date
    @State private var activeSection: String?
    @Namespace private var viewport
    @State private var editing = false
    @State private var scrolled = false
    @State private var moreBelow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(meta: ReportMeta, markdown: String?, markdownURL: URL, latest: Bool = false,
         actions: DailyPageActions, calendar: Calendar, focusSection: Binding<String?>, clock: @escaping () -> Date = Date.init,
         navigate: @escaping (DailyTarget) -> Void = { _ in }, openMatters: Set<String> = [],
         model: DailyRecordModel? = nil, matters: [Matter] = [], onMessage: @escaping (String, Bool) -> Void = { _, _ in },
         reading: DailyReading = DailyReading(), focusProject: Binding<Int?> = .constant(nil),
         dismissals: Set<UUID> = [], onSettings: @escaping () -> Void = {}, latestName: String? = nil,
         footerInset: EdgeInsets = EdgeInsets()) {
        self.meta = meta
        self.markdown = markdown
        self.markdownURL = markdownURL
        self.latest = latest
        self.actions = actions
        self.calendar = calendar
        self.clock = clock
        self._today = State(initialValue: calendar.startOfDay(for: clock()))
        self._focusSection = focusSection
        self._focusProject = focusProject
        self.navigate = navigate
        self.matters = matters
        self.onMessage = onMessage
        self.reading = reading
        self.dismissals = dismissals
        self.onSettings = onSettings
        self.latestName = latestName
        self.footerInset = footerInset
        doc = DailyReaderDocument(meta: meta, markdown: markdown)
        self._model = StateObject(wrappedValue: model ?? DailyRecordModel(meta: meta, source: actions.source))
        self._openMatters = State(initialValue: openMatters)
    }

    private var memory: AICard? { model.set?.card(DreamCardID.memory) }
    private var workHeading: String { DailyDisplay.workHeading(meta, now: today, calendar: calendar) }
    private var jumps: [DailyReaderDocument.Jump] {
        doc.jumps(meta: meta, memory: memory?.rows.isEmpty == false, legacyWork: !model.matterRows.isEmpty,
                  workTitle: workHeading == DreamReportLayout.today.title ? workHeading : "工作")
    }

    var body: some View {
        GeometryReader { geo in
            let cardWidth = min(440, max(220, geo.size.width - 20))
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    header(proxy)
                    if let status = model.activity.status {
                        DailyStatusBar(bar: status.bar, onReveal: {
                            if !model.reveal(status.target) { onMessage("这份对话已变更或移除，请重新查看。", true) }
                        }).padding(.top, 8)
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: meta.kind == .daily ? 17 : 18) {
                            if meta.kind == .daily { daily(proxy, width: cardWidth) }
                            else { weekly }
                            if !meta.done.isEmpty {
                                DailySection(title: "办完了", trailing: "\(meta.done.count) 件") {
                                    DailyDoneSection(items: meta.done, matters: matters, exists: exists,
                                                     onMatter: openMatter, onChat: chat)
                                }
                                .reportSection(DreamReportLayout.done.anchor, in: viewport)
                            }
                            if doc.hasProjectSection { projectList(proxy) }
                            if meta.kind == .weekly, !doc.weekDailies.isEmpty {
                                DailySection(title: "本周日报") {
                                    DailyWeeklyRows(rows: doc.weekDailies, matters: matters, onSelect: select)
                                }
                                .id(DreamReportLayout.weekDailies.anchor)
                            }
                            if let memory, !memory.rows.isEmpty { changes(memory, proxy) }
                            remainingCards(width: cardWidth)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, meta.kind == .daily ? 12 : 14).padding(.bottom, 26)
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(key: DailySectionPositions.self,
                                                       value: [DailySectionPositions.content: geo.frame(in: .named(viewport))])
                            }
                        }
                        .id("report-top")
                        .background(DailyScrollProbe(offset: reading.scroll))
                    }
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: DailySectionPositions.self,
                                                   value: [DailySectionPositions.viewport: geo.frame(in: .local)])
                        }
                    }
                    .coordinateSpace(name: viewport)
                    .onPreferenceChange(DailySectionPositions.self) { positions in
                        var sections = positions
                        guard let height = sections.removeValue(forKey: DailySectionPositions.viewport)?.height,
                              let content = sections.removeValue(forKey: DailySectionPositions.content) else { return }
                        let id = DailyReaderDocument.activeSection(sections, viewport: height,
                                                                  end: content.minY < -1 ? content.maxY : .infinity)
                        if activeSection != id { activeSection = id }
                    }
                    .onReceive(reading.scroll.$scrolled.receive(on: RunLoop.main)) { scrolled = $0 }
                    .clipped()
                    .onReceive(reading.scroll.$moreBelow.receive(on: RunLoop.main)) { moreBelow = $0 }
                    .overlay(alignment: .bottom) {
                        if moreBelow {
                            LinearGradient(stops: [.init(color: DS.Workspace.paper.opacity(0), location: 0),
                                                   .init(color: DS.Workspace.paper, location: 0.9)],
                                           startPoint: .top, endPoint: .bottom).frame(height: 20).allowsHitTesting(false)
                        }
                    }
                    askBar(compact: geo.size.height < 510).background(DS.Workspace.paper)
                        .overlay(alignment: .top) { DailyRule().padding(footerInset) }
                }
                .onAppear {
                    model.navigate = navigate
                    model.openLocal = actions.openLocal
                    model.setWidth(cardWidth)
                    focus(proxy)
                }
                .onChange(of: cardWidth) { _, width in model.setWidth(width) }
                .onChange(of: focusSection) { _, _ in focus(proxy) }
                .onChange(of: focusProject) { _, _ in focus(proxy) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = calendar.startOfDay(for: clock())
        }
        .onDisappear { reading.leaveReport(meta.conversation) }
        .onChange(of: model.cardsState) { _, s in if s != .available { reading.clearDraft() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in reading.interruptVoice() }
        .sheet(isPresented: $openOriginal) {
            DailyOriginal(meta: meta, markdown: markdown, url: markdownURL, sections: doc.sections,
                          anchor: originalAnchor, exists: exists, onLink: link, reveal: actions.revealInFinder)
        }
    }

    private func select(_ selection: DailySelection) { navigate(DailyTarget(selection: selection)) }
    private func openMatter(_ id: String) { select(.matter(id)) }
    private func exists(_ id: UUID) -> Bool { actions.source.record(id) != nil }

    /// 纯导航。绝不在打开某段来源对话时调用 resume 或 ask。
    private func chat(_ id: UUID) {
        guard exists(id) else { onMessage(DreamReportLayout.convGone, true); return }
        actions.source.linkPerform(AICardProtocol.conversationLink(id)) { outcome in
            if case .failed(let reason) = outcome { onMessage(reason, true) }
        }
    }

    private func showOriginal(_ anchor: String? = nil) {
        reading.interruptVoice()
        originalAnchor = anchor
        openOriginal = true
    }

    private func link(_ url: URL) -> OpenURLAction.Result {
        switch DailyDisplay.docLink(url.absoluteString) {
        case .navigate(let target):
            openOriginal = false
            navigate(target)
        case .resume(let id):
            guard meta.todo.contains(where: { $0.conversation == id && $0.action == .resume }) else { return .discarded }
            openOriginal = false
            if case .failed(let why) = model.resume(id) { onMessage(why, true) }
        case .card(let raw):
            // Markdown 可以被手工修改。这里只放行归档生成器写出的来源链接。
            guard doc.allowsCardLink(raw, meta: meta, matters: matters, exists: exists) else { return .discarded }
            openOriginal = false
            actions.source.linkPerform(raw) { outcome in
                if case .failed(let why) = outcome { onMessage(why, true) }
            }
        case .system:
            guard ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
            actions.openURL(url)
        }
        return .handled
    }

    private func jump(_ key: String, _ proxy: ScrollViewProxy, anchor: UnitPoint? = .top) {
        if reduceMotion { proxy.scrollTo(key, anchor: anchor) }
        else { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(key, anchor: anchor) } }
    }

    private func focus(_ proxy: ScrollViewProxy) {
        if let project = focusProject {
            focusProject = nil
            guard doc.projects.indices.contains(project) else { onMessage("这份报告里没有该项目", true); return }
            reading.projects.insert(project)
            DispatchQueue.main.async { proxy.scrollTo(DailyProjectsSection.anchor(project), anchor: .top) }
        } else if let key = focusSection {
            focusSection = nil
            if jumps.contains(where: { $0.id == key }) || (key == DreamReportLayout.todo.anchor && !meta.todo.isEmpty)
                || (key == DreamReportLayout.weekMatters.anchor && !doc.weekMatters.isEmpty)
                || (key == DreamReportLayout.weekDailies.anchor && !doc.weekDailies.isEmpty) {
                if key == DreamReportLayout.todo.anchor { reading.agendaExpanded = true }
                DispatchQueue.main.async { proxy.scrollTo(key, anchor: .top) }
            } else if doc.sections.contains(where: { $0.anchor == key }) {
                DispatchQueue.main.async { showOriginal(key) }
            }
        }
    }

    private func header(_ proxy: ScrollViewProxy) -> some View {
        let title = DailyDisplay.readerTitle(meta, calendar: calendar)
        return HStack(spacing: 5) {
            Text(title).font(.system(size: 18, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .help(DailyDisplay.runLine(meta, calendar: calendar))
            Spacer(minLength: 0)
            if !jumps.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        ForEach(jumps) { section in
                            let active = activeSection == section.id
                            Button(section.title) { jump(section.id, proxy) }
                                .buttonStyle(.plain).font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(active ? DS.Workspace.accent : DS.Workspace.secondary)
                                .overlay(alignment: .bottom) {
                                    if active { Capsule().fill(DS.Workspace.accent).frame(height: 2).offset(y: 5) }
                                }
                                .accessibilityAddTraits(active ? .isSelected : [])
                                .accessibilityLabel("跳到" + section.title)
                        }
                    }
                    .fixedSize()
                    Menu("定位") {
                        ForEach(jumps) { section in
                            Button { jump(section.id, proxy) } label: {
                                if activeSection == section.id { Label(section.title, systemImage: "checkmark") }
                                else { Text(section.title) }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                .layoutPriority(-1)
            }
            Button { showOriginal() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text").font(DS.Workspace.caption)
                    Text("原文").font(DS.Workspace.control)
                }
                .foregroundStyle(DS.Workspace.secondary)
                .frame(width: 65, height: 31)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DS.Workspace.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("查看完整原文和运行明细")
        }
        .frame(minHeight: 31).padding(.bottom, 10)
        .overlay(alignment: .bottom) { DailyRule() }
    }

    @ViewBuilder private func daily(_ proxy: ScrollViewProxy, width: CGFloat) -> some View {
        let items = DailyAgendaItem.items(model: model, matters: matters, document: doc.todo,
                                          dismissed: dismissals, reading: reading)
        let groups = DailyDisplay.workGroups(meta, matters: matters, calendar: calendar, exists: exists) ?? []
        if items.isEmpty || groups.isEmpty && !latest {
            Text(meta.headline).font(DS.Workspace.section.weight(.regular))
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if !items.isEmpty {
            agenda(items).id(DreamReportLayout.todo.anchor).zIndex(1)
        }
        if !latest, let latestName {
            DailyActionLink(title: "回到最新日报") { select(.report(.daily, latestName)) }
        }
        // 找过你的：那一轮查了才有（查了、没人找也留一行，知道是看过的）
        if let inbox = meta.inbox { inboxList(inbox) }
        if !groups.isEmpty {
            let count = groups.reduce(0) { $0 + $1.rows.count }
            let later = Set(items.filter { $0.closed != nil }.map { $0.id + 1 })
            DailySection(title: workHeading, trailing: "\(count) 件") {
                DailyWorkSection(groups: groups, open: $reading.work, later: later, onChat: chat, onMatter: openMatter,
                                 onTodo: { number in
                                     guard number > 0, items.indices.contains(number - 1) else { showOriginal(DreamReportLayout.todo.anchor); return }
                                     reading.agendaExpanded = true
                                     reading.topic = number - 1
                                     jump(DreamReportLayout.todo.anchor, proxy)
                                 }, reveal: { index in
                                     DispatchQueue.main.async { proxy.scrollTo(DailyWorkSection.anchor(index)) }
                                 })
            } accessory: { topLink(proxy) }
            .reportSection(DreamReportLayout.today.anchor, in: viewport)
        } else if !model.matterRows.isEmpty { legacyMatters(width: width) }
    }

    @ViewBuilder private func agenda(_ items: [DailyAgendaItem]) -> some View {
        let actionable = latest && model.cardsState == .available
        let pending = items.filter { $0.closed == nil }
        let title = actionable ? (pending.isEmpty ? "已处理" : "当前待办") : "当时待办"
        if reading.agendaExpanded {
            DailySection(title: title) {
                if actionable {
                    DailyAgenda(items: items, reading: reading, model: model,
                                onMatter: openMatter, onChat: chat, onMessage: onMessage)
                } else {
                    ForEach(items) { item in
                        HStack {
                            Text(item.line.title).font(DS.Workspace.body)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            Spacer(minLength: 0)
                            if item.exists { DailyActionLink(title: "原对话") { chat(item.line.conversation) }.fixedSize() }
                            else { Text("原对话未留存").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).fixedSize() }
                        }.padding(.vertical, 6)
                        DailyRule()
                    }
                }
            } accessory: {
                Button { reading.agendaExpanded = false } label: {
                    Label("收起", systemImage: "chevron.up")
                        .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                }.buttonStyle(.plain).accessibilityLabel("收起待办")
            }
        } else if let item = pending.first(where: { $0.id == reading.topic }) ?? pending.first ?? items.first {
            HStack(spacing: 9) {
                Button {
                    if actionable { reading.topic = item.id }
                    reading.agendaExpanded = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        DailyChevron(open: false)
                        Text(title).font(DS.Workspace.control.weight(.semibold)).foregroundStyle(DS.Workspace.accent)
                            .fixedSize()
                        Text(item.line.title).font(DS.Workspace.body.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityValue("已收起")
                if actionable && items.count > 1 {
                    Menu("全部 \(items.count)") {
                        ForEach(items) { option in
                            Button(option.line.title + (option.closed.map { " · " + $0 } ?? "")) {
                                reading.topic = option.id
                                reading.agendaExpanded = true
                            }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                } else if items.count > 1 {
                    Text("\(items.count) 件").font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DailyPalette.cardLine).allowsHitTesting(false))
        }
    }

    @ViewBuilder private var weekly: some View {
        if !doc.weeklyLead.isEmpty {
            let expanded = reading.weeklyLeadExpanded
            let keys = expanded ? doc.weeklyLead : doc.weeklyPreview
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        if !key.label.isEmpty {
                            Text(key.label == DreamReportLayout.Key.moved ? "最大变化" : key.label)
                                .font(DS.Workspace.control.weight(.semibold)).foregroundStyle(DS.Workspace.secondary)
                                .frame(width: 58, alignment: .leading)
                        }
                        Text(key.text).font(DS.Workspace.body).lineSpacing(3)
                            .lineLimit(expanded ? nil : 2).help(key.text)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    }
                }
            }
            .padding(.trailing, 28).padding(.leading, 15).padding(.top, 7).padding(.bottom, 6)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) {
                Button { reading.weeklyLeadExpanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(DS.Workspace.caption)
                        .foregroundStyle(DS.Workspace.secondary).frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(expanded ? "收起摘要" : "展开原文")
                .accessibilityLabel(expanded ? "收起周报摘要" : "展开周报摘要原文")
            }
        }
        if !doc.weekMatters.isEmpty {
            DailySection(title: DreamReportLayout.weekMatters.title) {
                DailyWeeklyRows(rows: doc.weekMatters, matters: matters, onSelect: select)
            }
            .id(DreamReportLayout.weekMatters.anchor)
        }
    }

    /// 找过你的：一条一行——谁（在哪）、什么时候、说了什么；等你动手的那句用提醒的颜色；记成了事项的能点过去
    private func inboxList(_ items: [DreamInboxLine]) -> some View {
        let waiting = items.filter(\.waiting).count
        return DailySection(title: DreamReportLayout.inbox.title,
                            trailing: items.isEmpty ? "" : waiting > 0 ? "\(items.count) 条，\(waiting) 条等你" : "\(items.count) 条") {
            if items.isEmpty {
                Text("这段时间没有人找你。").font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.who + (item.place.isEmpty ? "" : " · " + item.place)).font(DS.Workspace.body.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if !item.at.isEmpty {
                                Text(item.at).font(DS.Workspace.caption.monospacedDigit()).foregroundStyle(DS.Workspace.muted).fixedSize()
                            }
                        }
                        Text(item.said).font(DS.Workspace.control.weight(.regular)).lineSpacing(3)
                            .foregroundStyle(DS.Workspace.secondary).fixedSize(horizontal: false, vertical: true)
                        if item.waiting {
                            Text("等你：" + item.need + (item.due.isEmpty ? "" : "（最晚 \(item.due)）"))
                                .font(DS.Workspace.control.weight(.medium)).foregroundStyle(DS.Color.warn)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let id = item.matter, let matter = matters.first(where: { $0.id == id }) {
                            DailyActionLink(title: "事项：" + matter.title) { openMatter(id) }
                        }
                    }
                    .textSelection(.enabled).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    DailyRule()
                }
            }
        }
        .reportSection(DreamReportLayout.inbox.anchor, in: viewport)
    }

    private func projectList(_ proxy: ScrollViewProxy) -> some View {
        let info = "\(doc.projects.count) 个"
        return DailySection(title: "项目进展", trailing: doc.projects.isEmpty ? "" : info) {
            if let note = doc.exclusionNotice {
                Text(note).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !doc.projects.isEmpty {
                DailyProjectsSection(rows: doc.projects, expanded: $reading.projects, matters: matters,
                                     onMatter: openMatter, reveal: { index in
                                         DispatchQueue.main.async { proxy.scrollTo(DailyProjectsSection.anchor(index)) }
                                     })
            }
        } accessory: {
            Button(action: onSettings) {
                Label("项目设置", systemImage: "slider.horizontal.3").font(DS.Workspace.control)
                    .foregroundStyle(DS.Workspace.accent)
            }.buttonStyle(.plain).fixedSize()
        }
        .reportSection(DreamReportLayout.projects.anchor, in: viewport)
    }

    @ViewBuilder private func topLink(_ proxy: ScrollViewProxy) -> some View {
        if scrolled {
            Button { jump("report-top", proxy) } label: {
                HStack(spacing: 5) { Text("回到顶部"); Image(systemName: "arrow.up") }
                    .font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
            }.buttonStyle(.plain)
        }
    }

    private func changes(_ card: AICard, _ proxy: ScrollViewProxy) -> some View {
        DailySection(title: DreamReportLayout.memory.title) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(card.rows.enumerated()), id: \.offset) { index, row in
                    let action = row.actions.first { AICardProtocol.memoryKey(fromLink: $0.url) != nil }
                    Button {
                        guard let a = action, let j = row.actions.firstIndex(of: a) else { return }
                        model.set?.press(card.id, key: "r\(index):\(j)", action: a)
                    } label: {
                        HStack(spacing: 10) {
                            Text(row.title).font(DS.Workspace.control).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if action != nil { DailyChevron(open: false) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 8)
                        .multilineTextAlignment(.leading).contentShape(Rectangle())
                    }
                    .disabled(action == nil).buttonStyle(.plain).help(row.sub ?? row.title)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))
        } accessory: { topLink(proxy) }
        .reportSection(DreamReportLayout.memory.anchor, in: viewport)
    }

    /// 原有的可执行卡片（含纠正卡、技能、逐条记忆撤销、整轮撤销）继续绑定同一个 AICardSet。
    /// 单卡和摘要以外的操作保留在这里，原始存档和卡片回放互不替代。
    @ViewBuilder private func remainingCards(width: CGFloat) -> some View {
        if model.cardsState == .available {
            if (model.counts[.other] ?? 0) > 0 {
                DailySection(title: DailyDisplay.tierTitle(.other, kind: meta.kind)) { stack(.other, width: width) }
            }
            ForEach([DailyDisplay.CardTier.review, .todo, .lists], id: \.self) { tier in
                if (model.counts[tier] ?? 0) > 0 {
                    let label = tier == .todo ? "待办卡片与操作记录" : (tier == .review ? "整理详情与撤销" : DailyDisplay.tierTitle(tier, kind: meta.kind))
                    DisclosureGroup(label) { stack(tier, width: width) }
                        .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                }
            }
        }
    }

    private func stack(_ tier: DailyDisplay.CardTier, width: CGFloat) -> some View {
        DailyCardStack(view: model.view(tier))
            .frame(width: width, height: model.heights[tier] ?? 0, alignment: .topLeading)
    }

    private func legacyMatters(width: CGFloat) -> some View {
        DailySection(title: DailyDisplay.tierTitle(.matters, kind: meta.kind)) {
            ForEach(model.matterRows) { row in
                let expanded = openMatters.contains(row.id)
                DailyMatterCardRow(row: row, open: expanded) {
                    if expanded { openMatters.remove(row.id) } else { openMatters.insert(row.id) }
                }
                if expanded {
                    DailyCardStack(view: model.cardView(row.id))
                        .frame(width: width - DailyRecordModel.nestedInset, height: model.cardHeights[row.id] ?? 0, alignment: .topLeading)
                }
            }
        }.reportSection(DreamReportLayout.today.anchor, in: viewport)
    }

    private func askBar(compact: Bool) -> some View {
        let minimized = compact && !editing && reading.draft.isEmpty && !reading.listening && reading.voiceError == nil
        let available = DailyDisplay.availability(model.cardsState, driver: model.canHandOff, meta: meta, calendar: calendar)
        let placeholder = meta.kind == .daily ? "追问 " + DailyDisplay.dayStamp(meta.date, calendar: calendar) + " 的日报…" :
            "追问" + DailyDisplay.weekName(meta, calendar: calendar) + "…"
        return VStack(alignment: .leading, spacing: 6) {
            if available.ask {
                HStack(spacing: 6) {
                    DailyAskField(text: $reading.draft, height: $askHeight, placeholder: placeholder,
                                  enabled: true, onSubmit: send,
                                  onBlur: { editing = false; reading.interruptVoice() }, onFocus: { editing = true })
                        .frame(height: askHeight)
                    if reading.listening {
                        Button("取消听写") { reading.cancelVoice() }
                            .buttonStyle(.plain).font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
                            .fixedSize().keyboardShortcut(.cancelAction)
                    } else {
                        Button {
                            if let begin = actions.beginVoice { reading.begin(begin) }
                        } label: {
                            Image(systemName: "mic").font(.system(size: 16))
                                .foregroundStyle(DS.Workspace.accent).frame(width: 28, height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(actions.beginVoice == nil || reading.sending != nil)
                        .accessibilityLabel("听写追问")
                        .help(actions.beginVoice == nil ? "当前无法使用语音输入" : "开始听写，说完后停顿。确认文字后再发送")
                    }
                    if !minimized { sendButton(note: available.note) }
                }
                .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, minimized ? 3 : 9)
                .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.Workspace.line).allowsHitTesting(false))
                .background(DailyAnchor(holder: askAnchor))
                if let problem = reading.voiceError ?? reading.askRefusal {
                    Text(problem).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack {
                    Text(available.placeholder).font(DS.Workspace.control)
                        .foregroundStyle(DS.Workspace.secondary).help(available.note)
                    Spacer(minLength: 0)
                    if available.continueInShell, let id = meta.conversation {
                        Button("打开原对话") { actions.continueConversation(id) }.buttonStyle(.dsSecondary)
                    }
                }
                .frame(minHeight: 40)
            }
        }
        .padding(.top, minimized ? 7 : 13).padding(.bottom, minimized ? 10 : 20)
    }

    private func sendButton(note: String) -> some View {
        Button(action: send) {
            Image(systemName: "arrow.up").font(.system(size: 15, weight: .medium))
                .foregroundStyle(canSend ? DS.Workspace.primaryInk : DS.Workspace.secondary)
                .frame(width: 30, height: 30)
                .background(canSend ? DS.Workspace.primaryFill : DS.Workspace.ink.opacity(0.04), in: Circle())
        }
        .buttonStyle(.plain).disabled(!canSend).help(note).accessibilityLabel("发送追问")
    }

    private var canSend: Bool {
        !reading.listening && reading.sending == nil && model.canHandOff && !reading.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        model.ask(reading, origin: DailyOrigin.of(askAnchor.view))
    }
}

/// 脱离实时卡片状态，直接读取本次生成的完整 Markdown。保持原来的分段、锚点和访达入口。
struct DailyOriginal: View {
    let meta: ReportMeta
    let markdown: String?
    let url: URL
    let sections: [DailyDisplay.DocSection]
    let anchor: String?
    let exists: (UUID) -> Bool
    let onLink: (URL) -> OpenURLAction.Result
    let reveal: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var open: Set<Int> = []

    private var visible: Set<Int> { Set(sections.filter { !$0.internalNotes }.map(\.id)) }
    private var allOpen: Bool { visible.isSubset(of: open) }
    private var introduction: String {
        guard let markdown else { return "" }
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return lines.prefix { !$0.hasPrefix("## ") }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Text(meta.kind == .daily ? "日报原文" : "周报原文").font(.system(size: 18, weight: .semibold))
                Spacer(minLength: 0)
                if !visible.isEmpty {
                    Button(allOpen ? "全部收起" : "全部展开") { open = allOpen ? [] : visible }
                        .buttonStyle(.plain)
                }
                Button("在访达中显示") { reveal(url) }.buttonStyle(.plain)
                Button("返回阅读") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .font(DS.Workspace.control)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if markdown == nil {
                            Text("文档不在了（\(url.path)）")
                        } else if !introduction.isEmpty {
                            MarkdownText(text: DailyDisplay.linkified(introduction, exists: exists))
                                .font(DS.Workspace.body)
                                .environment(\.openURL, OpenURLAction(handler: onLink))
                        }
                        if !sections.isEmpty {
                            DailyDocView(notes: [], sections: sections, open: $open, onLink: onLink, exists: exists)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
                }
                .onAppear {
                    open = visible
                    if let anchor, let section = sections.first(where: { $0.anchor == anchor }) {
                        DispatchQueue.main.async { proxy.scrollTo("doc-\(section.id)", anchor: .top) }
                    }
                }
            }
        }
        .padding(24).frame(minWidth: 520, idealWidth: 720, minHeight: 340, idealHeight: 540)
        .foregroundStyle(DS.Workspace.ink).background(DS.Workspace.paper)
    }
}
