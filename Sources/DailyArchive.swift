import SwiftUI
import AppKit

// 同一个导航器里每个标签有自己的选择与列表位置，每份报告有独立的展开状态和草稿。
// 不在后台常驻三个阅读器，以免重复订阅卡片、监听录音或同时写入同一份对话。

enum DailyTab: Int, CaseIterable {
    case matters, daily, weekly

    var title: String {
        switch self {
        case .matters: return "事项"
        case .daily: return "日报"
        case .weekly: return "周报"
        }
    }

    func count(_ g: DailyDisplay.Groups) -> Int {
        switch self {
        case .matters: return g.matters.count // 「搁置」仍是未办完的一件
        case .daily: return g.dailies.count + g.olderDailies.count
        case .weekly: return g.weeklies.count + g.olderWeeklies.count
        }
    }

    func first(_ g: DailyDisplay.Groups) -> DailySelection? {
        switch self {
        case .matters: return (g.matters.first ?? g.doneMatters.first).map { .matter($0.id) }
        case .daily: return g.dailies.first?.id
        case .weekly: return g.weeklies.first?.id
        }
    }
}

extension DailySelection {
    var tab: DailyTab {
        switch self {
        case .matter: return .matters
        case .report(.weekly, _): return .weekly
        case .report(.daily, _), .agents: return .daily
        }
    }
}

struct DailyRoute: Equatable {
    var tab: DailyTab = .daily
    var selection: DailySelection?
    var previousReport: DailySelection?
    var doneExpanded = false
    var bookmarks: [DailyTab: DailySelection] = [:]
    var explicitTab = false

    mutating func open(_ target: DailySelection?, fromReport: Bool = false) {
        if target != selection {
            if case .report? = selection, case .matter? = target, fromReport {
                previousReport = selection
            } else {
                previousReport = nil
            }
        }
        selection = target
        if let target, target != .agents { tab = target.tab; bookmarks[tab] = target }
    }

    mutating func switchTo(_ newTab: DailyTab, groups: DailyDisplay.Groups, exists: (DailySelection) -> Bool) {
        explicitTab = true
        tab = newTab
        previousReport = nil
        let saved = bookmarks[newTab].flatMap { exists($0) ? $0 : nil }
        open(saved ?? newTab.first(groups))
    }

    mutating func openLatestDaily(_ reports: [ReportMeta]) {
        explicitTab = true
        tab = .daily
        previousReport = nil
        bookmarks[.daily] = nil
        open(DailyDisplay.latestDaily(reports).map { .report(.daily, $0.name) })
    }
}

/// 已经识别的文字和手工编辑共用一份草稿。异步识别的后到结果只属于当次录音。
final class DailyReading: ObservableObject {
    typealias BeginVoice = (@escaping (Result<String, Error>) -> Void) -> (() -> Void)?

    let scroll = DailyScrollOffset()
    let sourcesScroll = DailyScrollOffset()
    @Published var sources = false
    @Published var story: Set<Int> = []
    @Published var checkDetails: Set<Int> = []
    @Published var weeklyLeadExpanded = false
    @Published var agendaExpanded = false
    @Published var topic: Int?
    @Published var work: Set<Int> = []
    @Published var projects: Set<Int> = []
    @Published var draft = "" {
        didSet {
            guard oldValue != draft else { return }
            if voiceError == Self.interrupted { voiceError = nil }
            if askRefusal != nil { askRefusal = nil }
            sending?.cancel("草稿有改动，请核对后重新发送")
        }
    }
    @Published private(set) var sending: RecordDraft?
    @Published private(set) var askRefusal: String?
    @Published var dismissals: [UUID: Bool] = [:]
    @Published var resumed: [UUID: String] = [:]
    @Published var pending: Set<UUID> = []
    @Published private(set) var listening = false
    @Published private(set) var voiceError: String?

    private var recording: UUID?
    private var stop: (() -> Void)?
    private let conversation: UUID?
    private static let interrupted = "听写已中断，未填入本次内容"

    init(conversation: UUID? = nil) { self.conversation = conversation }

    /// 提交只认这一份文档、这一次按键和这段原文。等待期间允许编辑，改稿会撤销旧请求。
    func prepareSend(to id: UUID, timeout: TimeInterval, refused: @escaping () -> Void) -> RecordDraft? {
        guard conversation == nil || conversation == id,
              !listening, sending == nil, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        askRefusal = nil
        voiceError = nil
        let request = RecordDraft(record: id, original: draft, timeout: timeout) { [weak self] request, result in
            guard let self, self.sending === request, request.record == id else { return }
            self.sending = nil
            switch result {
            case .accepted:
                if self.draft == request.original { self.clearDraft() }
            case .refused(let reason):
                self.askRefusal = "没发出去：" + reason
                refused()
            }
        }
        sending = request
        return request
    }

    func leaveReport(_ id: UUID?) {
        interruptVoice()
        if sending?.record == id { sending?.cancel("已离开这份报告，草稿已保留") }
    }

    func begin(_ start: BeginVoice) {
        guard !listening, sending == nil else { return }
        let id = UUID()
        recording = id
        listening = true
        voiceError = nil
        let cancel = start { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.recording == id else { return }
                self.recording = nil
                self.stop = nil
                self.listening = false
                switch result {
                case .success(let raw):
                    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty { self.voiceError = "没听清，请再试一次" }
                    else { self.draft += (self.draft.isEmpty ? "" : " ") + text }
                case .failure(let error): self.voiceError = error.localizedDescription
                }
            }
        }
        guard recording == id else { cancel?(); return }
        stop = cancel
        // 桥接也可能同步回调失败并返回 nil。先让更具体的权限/设备错误抵达。
        if cancel == nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.recording == id else { return }
                self.cancelVoice()
                self.voiceError = "暂时无法开始听写，请检查麦克风和语音识别权限"
            }
        }
    }

    func cancelVoice() {
        guard listening else { return }
        recording = nil
        listening = false
        let cancel = stop
        stop = nil
        cancel?()
    }

    func interruptVoice() {
        guard listening else { return }
        cancelVoice()
        voiceError = Self.interrupted
    }

    func clearDraft() {
        cancelVoice()
        sending?.cancel("已取消追问")
        if !draft.isEmpty { draft = "" }
        if voiceError != nil { voiceError = nil }
        if askRefusal != nil { askRefusal = nil }
    }

    deinit { sending?.cancel("已取消追问"); stop?() }
}

/// macOS 14 的 ScrollViewReader 只能滚到行。通过内容中的轻量 NSView 记录行内偏移，
/// 不轮询、不把每帧滚动回写成 SwiftUI 状态。只有首次挂载才恢复，不干扰手动滚动。
final class DailyScrollOffset {
    var y: CGFloat = 0 {
        didSet { if scrolled != (y > 90) { scrolled = y > 90 } }
    }
    @Published private(set) var scrolled = false
    @Published private(set) var moreBelow = false

    func update(visible: NSRect, document: NSRect) {
        guard visible.height > 0 else { return }
        y = max(0, visible.minY)
        let more = document.maxY > visible.maxY + 1
        if moreBelow != more { moreBelow = more }
    }
}

struct DailyScrollProbe: NSViewRepresentable {
    let offset: DailyScrollOffset

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.attach(offset) }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: NSView {
        private var current: DailyScrollOffset?
        private var observations: [NSObjectProtocol] = []

        func attach(_ offset: DailyScrollOffset) {
            guard current !== offset else { return }
            stop()
            current = offset
            DispatchQueue.main.async { [weak self] in
                guard let self, self.current === offset, let scroll = self.enclosingScrollView else { return }
                let clip = scroll.contentView
                if offset.y > 0 {
                    scroll.layoutSubtreeIfNeeded()
                    var rect = clip.bounds
                    rect.origin.y = offset.y
                    clip.scroll(to: clip.constrainBoundsRect(rect).origin)
                    scroll.reflectScrolledClipView(clip)
                }
                // NSClipView 在 SwiftUI 的 HostingScrollView 下发送 boundsDidChange，但不保证触发 KVO。
                clip.postsBoundsChangedNotifications = true
                let center = NotificationCenter.default
                func observe(_ name: Notification.Name, _ view: NSView) {
                    self.observations.append(center.addObserver(forName: name, object: view, queue: nil) { [weak clip] _ in
                        guard let clip else { return }
                        offset.update(visible: clip.bounds, document: clip.documentRect)
                    })
                }
                observe(NSView.boundsDidChangeNotification, clip)
                if let document = clip.documentView {
                    document.postsFrameChangedNotifications = true
                    observe(NSView.frameDidChangeNotification, document)
                }
                offset.update(visible: clip.bounds, document: clip.documentRect)
            }
        }

        func stop() {
            current = nil
            for observation in observations { NotificationCenter.default.removeObserver(observation) }
            observations.removeAll()
        }

        deinit { stop() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct DailyArchiveLayout {
    let width: CGFloat
    var wide: Bool { width >= 800 }
    var leading: CGFloat { width >= 680 ? DS.Workspace.inset(width) : 12 }
    var trailing: CGFloat { wide ? 27 : (width >= 680 ? 16 : 8) }
    var listWidth: CGFloat { wide ? 229 : (width >= 680 ? 202 : 176) }
    var listGap: CGFloat { wide ? 12 : 8 }
    var inset: CGFloat { wide ? 22 : 12 }
    var rightInset: CGFloat { wide ? 10 : 4 }
    var top: CGFloat { width >= 680 ? DS.Workspace.top : 24 }
    var titleBottom: CGFloat { width >= 680 ? DS.Workspace.headerGap : 16 }
}

struct DailyPage: View {
    @ObservedObject var store: DailyStore
    @ObservedObject var navigator: DailyPageNavigator
    let agents: DailyAgentsModel
    var dream: DailyPageDream
    let actions: DailyPageActions
    let clock: () -> Date
    let calendar: Calendar

    @State private var route: DailyRoute
    @State private var focusSection: String?
    @State private var focusProject: Int?
    @State private var listScroll: DailySelection?
    @State private var unread: String?
    @State private var feedback: String?
    @State private var feedbackID = 0
    @State private var manual = false

    init(store: DailyStore, dream: DailyPageDream, actions: DailyPageActions = DailyPageActions(), navigator: DailyPageNavigator = .shared,
         selection: DailySelection? = nil, unread: String? = nil, clock: @escaping () -> Date = { Date() }, calendar: Calendar = .current,
         agents: DailyAgentsModel = .shared) {
        self.store = store
        self.navigator = navigator
        self.agents = agents
        self.dream = dream
        self.actions = actions
        self.clock = clock
        self.calendar = calendar
        var route = navigator.route
        if let selection { route.open(selection) }
        self._route = State(initialValue: route)
        self._unread = State(initialValue: unread)
    }

    private var groups: DailyDisplay.Groups {
        DailyDisplay.groups(reports: store.reports, matters: store.matters, unread: unread, dismissed: store.dismissed, calendar: calendar)
    }

    var body: some View {
        GeometryReader { geo in
            let layout = DailyArchiveLayout(width: geo.size.width)
            VStack(spacing: 0) {
                header(layout)
                if let message = store.message {
                    HStack {
                        Image(systemName: store.messageIsWarning ? "exclamationmark.triangle" : "checkmark.circle")
                        Text(message).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("关闭") { store.message = nil }.buttonStyle(.plain)
                    }
                    .font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
                    .padding(.horizontal, layout.leading).padding(.bottom, 10)
                }
                if showsEmptyArchive {
                    empty
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        archive(groups, layout: layout)
                            .frame(width: layout.listWidth)
                            .padding(.trailing, layout.listGap)
                        Rectangle().fill(DS.Workspace.line).frame(width: 1)
                        detail(layout)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.leading, layout.inset).padding(.trailing, layout.rightInset)
                    }
                    .padding(.leading, layout.leading).padding(.trailing, layout.trailing)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .frame(minWidth: 0, idealWidth: 858, maxWidth: .infinity, minHeight: 0, idealHeight: 680, maxHeight: .infinity)
        .foregroundStyle(DS.Workspace.ink).background(DS.Workspace.paper)
        .onAppear {
            if navigator.latestDailyRequested { requestLatest() }
            else {
                store.reload()
                if let target = navigator.target { external(target) }
                else { restore() }
            }
        }
        .onChange(of: navigator.target) { _, t in
            if let t { store.reload(); external(t) }
        }
        .onChange(of: navigator.latestDailyRequested) { _, requested in if requested { requestLatest() } }
        .onChange(of: store.reloadCount) { _, _ in if navigator.latestDailyRequested { showLatest() } }
        .onChange(of: route) { old, next in
            if old.selection != next.selection, let previous = old.selection { navigator.leave(previous) }
            navigator.route = next
            markSeen()
        }
        .onChange(of: store.reports) { _, _ in restore() }
        .onChange(of: store.matters) { _, _ in restore() }
        .onChange(of: dream.running) { _, running in
            if !running {
                store.reload()
                if manual, dream.manualRunStoppedForScope {
                    // 整理服务已说明范围改变，不再将其提示为正常完成。
                    feedbackID += 1
                    feedback = nil
                    manual = false
                } else if manual { toast("本次整理已结束") }
            }
        }
        .onChange(of: dream.revision) { _, _ in
            store.reload()
            if manual { toast("报告已更新") }
        }
        .onChange(of: dream.lastRun) { _, _ in
            store.reload()
            if manual, !dream.running { toast("已检查") }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("tapkite.workspace.hidden"))) { _ in
            // 搜索、打开表单、窗口遮挡也会发出这个通知。只有主窗真正关闭时才清空草稿。
            navigator.cancelVoice()
        }
    }

    private func toast(_ text: String) {
        feedbackID += 1
        let id = feedbackID
        feedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard feedbackID == id else { return }
            feedback = nil
            if !dream.running { manual = false }
        }
    }

    private var showsEmptyArchive: Bool {
        DailyDisplay.isEmpty(reports: store.reports, matters: store.matters) && route.selection != .agents
    }

    private var scheduleNotice: String? {
        guard !showsEmptyArchive else { return nil }
        if !dream.enabled { return ReportScheduleCopy.disabled }
        return dream.keepHistory ? nil : ReportScheduleCopy.paused
    }

    private func header(_ layout: DailyArchiveLayout) -> some View {
        HStack(spacing: 12) {
            WorkspaceHeading("事项与日报")
            Spacer(minLength: 0)
            if !dream.running, let line = feedback ?? scheduleNotice {
                Text(line).font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary).lineLimit(1).help(line)
            }
            if let settings = actions.openReportSettings {
                Button(action: settings) {
                    Label("整理设置", systemImage: "slider.horizontal.3")
                        .font(DS.Workspace.control).frame(height: 35).contentShape(Rectangle())
                }
                .fixedSize().buttonStyle(.plain).foregroundStyle(DS.Workspace.secondary)
                .accessibilityIdentifier("daily.schedule")
            }
            Button {
                manual = true
                toast("已请求整理")
                actions.runDream()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles").foregroundStyle(DS.Workspace.accent)
                    Text(dream.running ? "整理中…" : "现在整理")
                }
                .font(DS.Workspace.control.weight(.medium))
                .frame(minWidth: 106, minHeight: 35)
                .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DS.Workspace.line))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(dream.running)
            .help(DailyDisplay.dreamStatus(dream, now: clock(), calendar: calendar))
        }
        .frame(height: 36)
        .padding(.horizontal, layout.leading).padding(.top, layout.top).padding(.bottom, layout.titleBottom)
    }

    private var empty: some View {
        VStack(spacing: 9) {
            Image(systemName: "doc.text").font(.system(size: 30)).foregroundStyle(DS.Workspace.muted)
            Text("还没有事项和日报").font(DS.Workspace.section)
            ForEach(DailyDisplay.emptyLines(dream), id: \.self) { line in
                Text(line).font(DS.Workspace.body).foregroundStyle(DS.Workspace.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            Button("项目设置", action: projectSettings).buttonStyle(.plain).foregroundStyle(DS.Workspace.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
    }

    private func exists(_ target: DailySelection) -> Bool {
        switch target {
        case .report(let kind, let name): return store.meta(kind, name) != nil
        case .matter(let id): return store.matter(id) != nil
        case .agents: return true
        }
    }

    private func restore() {
        guard !navigator.latestDailyRequested else { return }
        let latest = DailyDisplay.latestDaily(store.reports)
        if unread == nil { unread = DailyDisplay.unread(latest: latest, pending: actions.pendingReport(), seen: store.seen) }
        let g = groups
        if let current = route.selection {
            if !exists(current), !store.reports.isEmpty || !store.matters.isEmpty { route.open(route.tab.first(g)) }
        } else if route.bookmarks.isEmpty && !route.explicitTab {
            route.open(DailyDisplay.defaultSelection(g, unread: unread, latest: latest))
        } else { route.open(route.tab.first(g)) }
        if case .matter(let id) = route.selection, store.matter(id)?.status == .done { route.doneExpanded = true }
        navigator.route = route
        markSeen()
    }

    private func markSeen() {
        if case .report(.daily, let name)? = route.selection, store.meta(.daily, name) != nil { store.markSeen(name) }
    }

    private func external(_ t: DailyTarget) {
        navigator.target = nil
        open(t, fromReport: false)
    }

    private func requestLatest() {
        if store.live { store.reload() }
        else { showLatest() }
    }

    private func showLatest() {
        navigator.latestDailyRequested = false
        route.openLatestDaily(store.reports)
        focusSection = nil
        focusProject = nil
        listScroll = route.selection
        navigator.route = route
        markSeen()
    }

    private func open(_ t: DailyTarget, fromReport: Bool = true) {
        navigator.latestDailyRequested = false
        route.open(t.selection, fromReport: fromReport)
        if case .matter(let id) = t.selection, store.matter(id)?.status == .done { route.doneExpanded = true }
        focusSection = t.section
        focusProject = t.projectIndex
        if t.selection != .agents { listScroll = t.selection }
    }

    private func projectSettings() {
        if let show = actions.openProjectSettings { show() }
        else { route.open(.agents) }
    }

    private func archive(_ groups: DailyDisplay.Groups, layout: DailyArchiveLayout) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 1) {
                ForEach(DailyTab.allCases, id: \.self) { tab in
                    let selected = tab == route.tab
                    Button {
                        guard route.tab != tab || route.selection == .agents else { return }
                        navigator.latestDailyRequested = false
                        focusSection = nil
                        focusProject = nil
                        route.switchTo(tab, groups: groups, exists: exists)
                    } label: {
                        Text("\(tab.title) \(tab.count(groups))")
                            .font(DS.Workspace.control.weight(selected ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .foregroundStyle(selected ? DS.Workspace.ink : DS.Workspace.secondary)
                            .frame(maxWidth: .infinity, minHeight: 31)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 7).fill(DS.Workspace.paper)
                                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help("\(tab.title) \(tab.count(groups))")
                }
            }
            .padding(3)
            .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        switch route.tab {
                        case .matters:
                            Text("在跟的事项").font(DS.Workspace.body.weight(.semibold))
                                .frame(minHeight: 22).padding(.bottom, 7)
                            if groups.matters.isEmpty { hint("没有未完成的事项") }
                            ForEach(groups.matters) { matterRow($0) }
                            if !groups.doneMatters.isEmpty {
                                Button { route.doneExpanded.toggle() } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: route.doneExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10)).frame(width: 17)
                                        Text("办完的 \(groups.doneMatters.count) 件").font(DS.Workspace.control)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.leading, 12).frame(minHeight: 35)
                                    .foregroundStyle(DS.Workspace.muted).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).accessibilityValue(route.doneExpanded ? "已展开" : "已收起")
                                if route.doneExpanded { ForEach(groups.doneMatters) { matterRow($0) } }
                            }
                        case .daily:
                            if groups.dailies.isEmpty { hint("还没有日报") }
                            ForEach(groups.dailies + groups.olderDailies) { reportRow($0) }
                        case .weekly:
                            if groups.weeklies.isEmpty { hint("还没有周报") }
                            ForEach(groups.weeklies + groups.olderWeeklies) { reportRow($0) }
                        }
                    }
                    .padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(DailyScrollProbe(offset: navigator.list(route.tab)))
                }
                .id(route.tab)
                .onAppear { scrollList(proxy) }
                .onChange(of: listScroll) { _, _ in scrollList(proxy) }
            }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(DS.Workspace.control).foregroundStyle(DS.Workspace.muted).padding(.vertical, 8)
    }

    private func scrollList(_ proxy: ScrollViewProxy) {
        guard let target = listScroll else { return }
        DispatchQueue.main.async {
            guard listScroll == target else { return }
            proxy.scrollTo(target)
            listScroll = nil
        }
    }

    private func row<Icon: View>(_ key: DailySelection, title: String, subtitle: String, date: String? = nil, compactTitle: String? = nil,
                                 help: String, @ViewBuilder icon: () -> Icon) -> some View {
        let selected = route.selection == key
        return Button {
            navigator.latestDailyRequested = false
            focusSection = nil
            focusProject = nil
            route.open(key)
        } label: {
            HStack(alignment: .top, spacing: DS.Workspace.rowGap) {
                icon().frame(width: DS.Workspace.icon, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Group {
                            if let compactTitle {
                                ViewThatFits(in: .horizontal) {
                                    Text(title).lineLimit(1).fixedSize()
                                    Text(compactTitle).lineLimit(1).minimumScaleFactor(0.9)
                                }
                            } else {
                                Text(title).lineLimit(2)
                            }
                        }
                        .font(DS.Workspace.body.weight(.semibold))
                        .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.ink)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 22)
                        Spacer(minLength: 0)
                        if let date {
                            Text(date).font(DS.Workspace.caption.monospacedDigit())
                                .foregroundStyle(DS.Workspace.muted).fixedSize()
                        }
                    }
                    Text(subtitle).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                        .lineLimit(1).frame(minHeight: 20)
                }
            }
            .padding(.leading, DS.Workspace.rowInset).padding(.trailing, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 59, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(DailyRowStyle(selected: selected, selectionColor: DailyPalette.listSelection))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(help).id(key)
    }

    private func reportRow(_ r: DailyDisplay.ReportRow) -> some View {
        let title = r.title.replacingOccurrences(of: " 周 · ", with: " 周　")
        let help = [r.title, r.subtitle, r.unread ? "未读" : nil, DailyDisplay.todoBadge(r.todo)].compactMap { $0 }.joined(separator: " · ")
        let compact = r.kind == .weekly ? DailyDisplay.compactWeek(r.title) : nil
        return row(r.id, title: title, subtitle: r.subtitle, compactTitle: compact, help: help) {
            Image(systemName: r.kind == .daily ? "doc.text" : "calendar")
                .font(.system(size: 13))
                .foregroundStyle(route.selection == r.id || r.unread ? DS.Workspace.accent : DS.Workspace.muted)
        }
        .accessibilityHint(help)
    }

    private func matterRow(_ r: DailyDisplay.MatterRow) -> some View {
        let matter = store.matter(r.id)
        let date = (matter?.lastProgress ?? matter?.updated).map(DailyDisplay.short)
        var subtitle = r.status.label
        if r.status == .waiting, let waiting = matter?.waitingOn, !waiting.isEmpty { subtitle = "等" + waiting }
        else if r.status != .done, let next = matter?.next, !next.isEmpty { subtitle = DailyDisplay.flat(next) }
        return row(.matter(r.id), title: r.title, subtitle: subtitle, date: date, help: r.title + " · " + r.subtitle) {
            Circle().fill(DailyPalette.dot(r.status)).frame(width: 8, height: 8)
        }
    }

    @ViewBuilder private func detail(_ layout: DailyArchiveLayout) -> some View {
        Group {
            switch route.selection {
            case .report(let kind, let name):
                if let meta = store.meta(kind, name) {
                    let selection = DailySelection.report(kind, name)
                    let reading = navigator.reading(selection, conversation: meta.conversation)
                    DailyReportDetail(meta: meta, markdown: store.markdown(kind, name),
                                      markdownURL: store.reportStore.markdownURL(kind, name),
                                      latest: name == DailyDisplay.latestDaily(store.reports)?.name,
                                      actions: actions, calendar: calendar, focusSection: $focusSection, clock: clock,
                                      navigate: { open($0) }, matters: store.matters,
                                      onMessage: { store.say($0, warning: $1) },
                                      reading: reading, focusProject: $focusProject,
                                      dismissals: store.dismissed, onSettings: projectSettings,
                                      latestName: DailyDisplay.latestDaily(store.reports)?.name,
                                      footerInset: .init(top: 0, leading: -layout.inset, bottom: 0, trailing: -layout.rightInset))
                        .id(ObjectIdentifier(reading))
                } else { DSEmpty(symbol: "doc.text", title: "这一份不在了") }
            case .matter(let id):
                if let matter = store.matter(id) {
                    DailyMatterDetail(matter: matter, store: store, reading: navigator.reading(.matter(id)),
                                      previous: route.previousReport, actions: actions, calendar: calendar,
                                      now: clock(), dreamRunning: dream.running, layout: layout,
                                      navigate: { open($0) })
                } else { DSEmpty(symbol: "list.bullet.rectangle", title: "这件事项不在了") }
            case .agents: DailyAgentsSettings(model: agents, calendar: calendar)
            case nil: DSEmpty(symbol: "doc.text", title: "还没有\(route.tab.title)")
            }
        }
        .id(route.selection)
    }
}

enum DailyPalette {
    /// 按样稿的 sRGB 混色提前算好，避免窗口色彩空间改变透明叠加结果。
    /// 浅色为 13% #efa72d 加白色，深色为 13% #f0b34d 加 #191a1d。
    static let listSelection = DS.Color.dynamic(light: 0xFDF4E4, dark: 0x352E23)
    static let blue = DS.Color.dynamic(light: 0x106BBD, dark: 0x77BAFF)
    static let check = DS.Color.dynamic(light: 0x23754D, dark: 0x83D5A9)
    static let point = DS.Color.dynamic(light: 0xB5B7BC, dark: 0x868892)
    static let cardLine = DS.Color.dynamic(light: 0xEFD4AE, dark: 0xFFB547)
    static let cardButton = DS.Color.dynamic(light: 0x29292C, dark: 0xFFFFFF)
    static let cardInk = DS.Color.dynamic(light: 0xFFFFFF, dark: 0x24242A)

    static func dot(_ status: MatterStatus) -> Color {
        switch status {
        case .active: return DS.Color.dynamic(light: 0xDD8C0A, dark: 0xFFB547)
        case .waiting: return DS.Color.dynamic(light: 0x2986D5, dark: 0x77BAFF)
        case .paused, .done: return DS.Color.dynamic(light: 0x98999F, dark: 0xA2A2AA)
        }
    }
}

struct DailyRowStyle: ButtonStyle {
    var selected = false
    var selectionColor = DS.Workspace.selection
    var radius: CGFloat = 10
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(selected ? selectionColor : hovering || configuration.isPressed ? DS.Workspace.panel : .clear,
                        in: RoundedRectangle(cornerRadius: radius))
            .onHover { hovering = $0 }
    }
}
