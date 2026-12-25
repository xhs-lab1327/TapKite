import SwiftUI
import AppKit
import Combine

// DailyProjectsPage.swift — 设置 · 日报里「其它项目的进展」的两处：
// - 一份日报 / 周报里这一节（按元信息里每个项目画：名字、用了哪个 Agent、几份会话、起止时间，做了什么、停在哪、交付到哪一步、属于哪件事项）。
//   只汇报进度：没有「接着办 / 接着聊」，属于事项的那一行能点进那件事项（在页里跳）。
// - 「设置 · 其它项目的进展」：总开关（默认开）、算哪些 Agent、哪些项目。第一次发现时把近 14 天有会话的项目都列出来、默认勾上
//   （当场能去掉）；之后新出现的不自动算进来，列表里标「新」、日报「这一轮整理」里提一句；在这里看过、没勾的就算不要了，不再提。
// 要显示什么由 DailyProjectsDisplay 的纯函数算（DailyPageTests 测、离屏画图）；设置的读写、发现项目从 DailyAgentsModel 注入。

// MARK: - 要显示什么（纯函数）

enum DailyProjectsDisplay {
    /// 一个项目一行（一份日报里这一节）
    struct Row: Equatable, Identifiable {
        var id: String
        var name: String
        var tags: String
        var did: String
        var stopped: String
        /// 交付到哪一步（模型有依据才写）
        var delivery: String?
        var matter: String?
        var matterTitle: String?
        /// 最后一轮断在半路（停在哪那一行用提醒的颜色）
        var cut: Bool
        /// 等你定的事（Agent 把决定交回给你、你还没回的）
        var asks: [String] = []
        var at: String = ""
        var date: String = ""
        var days: [DailyDisplay.KeyLine] = []
        // 日报的时间和来源一起展开。周报的活跃天数属于进展摘要。
        var summaryTime: String { date.isEmpty ? at : "" }
        var sourceDetail: String {
            if tags.isEmpty { return [date, at].filter { !$0.isEmpty }.joined(separator: " ") }
            guard !date.isEmpty else { return tags }
            return tags.replacing(#/\d{2}-\d{2} (?=\d{2}:\d{2})/#) { DailyReportText.stamp(String($0.0)) }
        }
        var searchText: String {
            ([name, tags, at, date, did, stopped, delivery ?? "", matterTitle ?? ""] + asks + days.map { $0.label + " " + $0.text })
                .joined(separator: " ")
        }
    }

    /// 日报的事项关联只认元信息里的 ID。周报归档只存项目文字，不靠同名的目录或事项拼出关联。
    static func rows(_ m: ReportMeta, markdown: String? = nil) -> [Row] {
        if m.kind == .weekly {
            guard let markdown else { return [] }
            let section = DailyDisplay.docSections(markdown, kind: .weekly).first { $0.layout == DreamReportLayout.weekProjects }
            return weeklyRows(section)
        }
        return (m.projects ?? []).map { p in
            Row(id: p.root.isEmpty ? p.key : p.root, name: p.name, tags: p.tags, did: p.did, stopped: p.stopped,
                delivery: p.delivery, matter: p.matter, matterTitle: p.matterTitle, cut: p.cut, asks: p.asks ?? [],
                at: DailyDisplay.hm(p.ended, calendar: DreamDates.calendar), date: DreamDates.short(p.ended))
        }
    }

    static func weeklyRows(_ section: DailyDisplay.DocSection?) -> [Row] {
        guard let section, section.layout == DreamReportLayout.weekProjects else { return [] }
        typealias L = DreamReportLayout
        let headings = section.body.components(separatedBy: "\n").filter { $0.hasPrefix("### ") }
        return section.items.enumerated().compactMap { i, item in
            guard !item.title.isEmpty else { return nil }
            var tags = ""
            if headings.indices.contains(i), let start = headings[i].lastIndex(of: "（"), headings[i].hasSuffix("）") {
                tags = String(headings[i][start...].dropFirst().dropLast())
            }
            var days: [DailyDisplay.KeyLine] = []
            var stopped = ""
            var delivery: String?
            var matter: String?
            var inDays = false
            func addDay(_ raw: String) {
                let value = raw.trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { return }
                if let match = value.firstMatch(of: #/^(\d{1,2}\/\d{1,2})\s+(.+)/#) {
                    days.append(.init(label: String(match.1), text: String(match.2)))
                } else {
                    days.append(.init(label: L.projectDid, text: value))
                }
            }
            for line in item.lines {
                if line.hasPrefix("- "), let colon = line.firstIndex(of: "：") {
                    let key = String(line[..<colon].dropFirst(2))
                    let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    inDays = key == L.projectDid
                    switch key {
                    case L.projectDid: addDay(value)
                    case L.projectStopped: stopped = value
                    case L.projectDelivery: delivery = value
                    case L.projectMatter: matter = value
                    default: break
                    }
                } else if inDays, let match = line.firstMatch(of: #/^\s+\d+\.\s+(.+)/#) {
                    addDay(String(match.1))
                }
            }
            guard !days.isEmpty || !stopped.isEmpty || delivery != nil else { return nil }
            let dayCount = Set(days.map(\.label).filter { $0 != L.projectDid }).count
            let result = days.last?.text ?? delivery ?? stopped
            return Row(id: "weekly-\(i)", name: item.title, tags: tags, did: result, stopped: stopped,
                       delivery: delivery, matter: nil, matterTitle: matter, cut: false,
                       at: dayCount == 0 ? "" : "活跃 \(dayCount) 天", days: days)
        }
    }

    /// 只有右上角的项目清单卡限制条数。原生阅读器展示全部可展开的项目。
    static let shownRows = DreamReportLayout.projectRows

    // MARK: 设置

    struct AgentRow: Equatable, Identifiable {
        var id: String
        var name: String
        var on: Bool
    }

    struct ProjectRow: Equatable, Identifiable {
        var id: String
        var name: String
        /// 主目录换成 ~ 的路径
        var path: String
        var on: Bool
        /// 之前没见过（打开以后新出现的）：标「新」
        var isNew: Bool
        /// 「Claude Code · 5 份会话 · 最近 12/8」
        var detail: String
    }

    struct Pane: Equatable {
        var enabled: Bool
        var agents: [AgentRow]
        var projects: [ProjectRow]
        /// 勾上了几个
        var included: Int
        /// 列表下面的一句
        var footnote: String
        /// 关闭前已初始化的项目保留在列表中
        var listed: Bool
        var selection: String {
            guard !projects.isEmpty else { return "" }
            let count = "\(included) / \(projects.count)"
            return enabled ? "已选 \(count) 个" : "已停用，保留 \(count) 个项目，重新开启后生效"
        }
    }

    /// 这是什么、读什么不读什么
    static let title = "其他项目的进展"
    static func summary(enabled: Bool) -> String {
        enabled ? "AI 会摘录所选项目的会话，核对进展并写入日报和周报。" : "不再摘录项目会话，原有选择和报告会保留。"
    }
    static let switchLabel = title + "，会话摘要与项目核对"
    static let initialRule = "首次选近 14 天有会话的项目。新增项目需手动勾选。"
    static func selectionRule(_ config: AgentSessionsConfig, calendar: Calendar) -> String {
        guard let end = config.firstOn ?? config.initialThrough else { return initialRule }
        let parts = calendar.dateComponents([.year, .month, .day], from: end)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return initialRule }
        return "初选依据截至 \(year)/\(month)/\(day) 的 14 天会话。新增项目需手动勾选。"
    }
    static let separateSources = "「在跟的事项」指定的来源另行核对。"
    static let privacy = "AI 会收到所选会话中你的消息和每轮最后一段回复的摘录（含中断前的文字）。\n附项目名、时间、分支等，可能含本机路径，不附工具参数或输出。\nAI 可只读核对所选项目的提交、合并请求和发版，用于日报和周报。\n" + separateSources
    static let off = "不再为项目进展摘录会话或核对项目，周报仍可引用旧日报。\n" + separateSources
    static let turnOnHelp = "开启后，可摘录所选会话并核对项目。" + separateSources

    static func pretty(_ path: String, home: String = NSHomeDirectory()) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func short(_ d: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }

    /// 第一次发现前就关掉了，不列项目
    static func lists(_ config: AgentSessionsConfig) -> Bool { config.enabled || config.firstOn != nil }

    /// fresh：这一次打开设置时还没见过的项目（标「新」）
    static func pane(config: AgentSessionsConfig, discovered: [AgentDiscoveredProject], fresh: Set<String>, calendar: Calendar,
                     home: String = NSHomeDirectory()) -> Pane {
        let agents = AgentSessions.allAgents.map { AgentRow(id: $0, name: AgentSessions.name($0), on: config.includes(agent: $0)) }
        let listed = lists(config)
        var rows = (listed ? discovered : []).map { p in
            let selected = p.agents.filter(config.includes(agent:))
            let names = selected.map(AgentSessions.name).joined(separator: "、")
            let detail: String
            if selected.isEmpty {
                detail = p.agents.map(AgentSessions.name).joined(separator: "、") + " · 来源未选"
            } else if selected.count < p.agents.count {
                // 发现结果是所有来源合计，不把已关闭来源的会话数或日期算给另一个来源。
                detail = "仅 " + names
            } else {
                detail = names + " · \(p.sessions) 份会话 · 最近 " + short(p.last, calendar: calendar)
            }
            return ProjectRow(id: p.root, name: p.name, path: pretty(p.root, home: home), on: config.includes(project: p.root),
                              isNew: fresh.contains(p.root), detail: detail)
        }
        // 勾上了、这 14 天没有会话的：照样列在后面（能去掉）
        for r in config.projects where !discovered.contains(where: { $0.root == r }) {
            rows.append(ProjectRow(id: r, name: (r as NSString).lastPathComponent, path: pretty(r, home: home), on: true, isNew: false, detail: "近 14 天没有会话"))
        }
        let footnote = config.enabled || config.firstOn == nil
            ? selectionRule(config, calendar: calendar)
            : "重新打开后保留原来的选择，新出现的项目需要手动勾上。"
        return Pane(enabled: config.enabled, agents: agents, projects: rows, included: rows.filter(\.on).count, footnote: footnote, listed: listed)
    }

    /// 左栏那一行的小字
    static func listSubtitle(config: AgentSessionsConfig) -> String {
        guard config.enabled else { return "已关闭" }
        if config.firstOn == nil { return "首次自动选择近 14 天有会话的项目" }
        let agents = config.agents.map(AgentSessions.name).joined(separator: "、")
        return config.projects.isEmpty ? "未选择项目" : "已选 \(config.projects.count) 个项目" + (agents.isEmpty ? "" : " · " + agents)
    }
}

// MARK: - 设置的数据

/// 「其它项目的进展」的设置：读写（AgentSessionsConfig）、发现最近有会话的项目（只读会话文件开头，在后台）
final class DailyAgentsModel: ObservableObject {
    @Published private(set) var config: AgentSessionsConfig
    @Published private(set) var discovered: [AgentDiscoveredProject] = []
    /// 这一次打开时还没见过的项目（标「新」）
    @Published private(set) var fresh: Set<String> = []
    @Published private(set) var discovering = false
    private let saveConfig: (AgentSessionsConfig) -> Void
    private let findProjects: (Progress) -> [AgentDiscoveredProject]
    private var discovery: Progress?
    private let clock: () -> Date
    private let queue = DispatchQueue(label: "tapkite.daily-agents", qos: .userInitiated)

    static let shared: DailyAgentsModel = {
        let model = DailyAgentsModel(load: AgentSessionsConfig.load, save: AgentSessionsConfig.save, discoverWithProgress: { progress in
            let now = Date()
            let cutoff = AgentSessionsConfig.load().initialCutoff(at: now)
            return AgentScan.discover(sources: AgentSessions.sources(), exclusions: .standard(tapkiteRoots: [AgentMemory.realRoot, AgentMemory.root]),
                                      since: AgentScan.discoveryStart(cutoff ?? now), through: cutoff, progress: progress)
        })
        // 日报页可能早已打开，后台先完成初始化时同步更新，下一次点击不能写回旧范围。
        NotificationCenter.default.publisher(for: AgentSessionsConfig.initialized)
            .map { _ in AgentSessionsConfig.load() }.assign(to: &model.$config)
        return model
    }()

    convenience init(load: () -> AgentSessionsConfig, save: @escaping (AgentSessionsConfig) -> Void, discover: @escaping () -> [AgentDiscoveredProject],
                     clock: @escaping () -> Date = { Date() }) {
        self.init(load: load, save: save, discoverWithProgress: { _ in discover() }, clock: clock)
    }

    init(load: () -> AgentSessionsConfig, save: @escaping (AgentSessionsConfig) -> Void,
         discoverWithProgress: @escaping (Progress) -> [AgentDiscoveredProject], clock: @escaping () -> Date = { Date() }) {
        config = load()
        saveConfig = save
        findProjects = discoverWithProgress
        self.clock = clock
    }

    private func store(_ c: AgentSessionsConfig) {
        config = c
        saveConfig(c)
    }

    /// 暂停自动整理时只记截止点，不读任何项目。再次启动不会往后推移。
    func freezeInitialSelection() {
        let bounded = config.limitingInitialSelection(through: clock())
        if bounded != config { store(bounded) }
    }

    func prepareInitialSelection() {
        guard config.enabled, config.firstOn == nil else { return }
        refresh(showNewChoices: false)
    }

    /// 已确认范围只刷新候选项；从暂停恢复时，先按冻结时间初选，再列出可手选的新项目。
    func refresh(showNewChoices: Bool = true) {
        guard config.enabled, !discovering else { return }
        let needsLatest = showNewChoices && config.firstOn == nil && config.initialThrough != nil
        freezeInitialSelection()
        let token = Progress.discreteProgress(totalUnitCount: 1)
        discovery = token
        discovering = true
        let find = findProjects
        queue.async { [weak self] in
            guard !token.isCancelled else { return }
            let found = find(token)
            DispatchQueue.main.async {
                guard let self, self.discovery === token, !token.isCancelled else { return }
                self.discovery = nil
                self.apply(found)
                if needsLatest, self.config.firstOn != nil { self.refresh(showNewChoices: false) }
            }
        }
    }

    /// 换上找到的（测试直接调）
    func apply(_ found: [AgentDiscoveredProject]) {
        discovering = false
        discovered = found
        if config.enabled {
            if config.firstOn == nil {
                store(config.initialSelection(found, now: clock()))
                return
            }
            fresh.formUnion(found.map(\.root).filter { !config.known.contains($0) })
            let seen = config.seeing(found.map(\.root))
            if seen != config { store(seen) }
        }
    }

    /// 总开关：第一次打开时把找到的项目都勾上（找完再勾）
    func setEnabled(_ on: Bool) {
        guard on else {
            discovery?.cancel()
            discovery = nil
            discovering = false
            store(config.turningOff())
            return
        }
        var c = config
        c.enabled = true
        store(c)
        refresh()
    }

    func setAgent(_ id: String, _ on: Bool) { store(config.setting(agent: id, on: on)) }
    func setProject(_ root: String, _ on: Bool) { store(config.setting(project: root, on: on)) }
}

// MARK: - 归档内的项目

struct DailyProjectsSection: View {
    let rows: [DailyProjectsDisplay.Row]
    @Binding var expanded: Set<Int>
    var matters: [Matter] = []
    var onMatter: (String) -> Void = { _ in }
    var reveal: (Int) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { DailyRule() }
                project(row, index).id(Self.anchor(index))
            }
        }
        .padding(.horizontal, 16)
        .dailyBorder()
    }

    static func anchor(_ index: Int) -> String { "report-project-\(index)" }

    private func project(_ row: DailyProjectsDisplay.Row, _ index: Int) -> some View {
        let open = expanded.contains(index)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { expanded.remove(index) }
                else { expanded.insert(index); reveal(index) }
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    DailyChevron(open: open).frame(width: 14, height: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "folder").font(DS.Workspace.control)
                                .foregroundStyle(DS.Workspace.secondary)
                            Text(row.name).font(DS.Workspace.body.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if !row.asks.isEmpty {
                                Text("等你定 \(row.asks.count) 件").font(DS.Workspace.caption.weight(.medium))
                                    .foregroundStyle(DS.Color.warn)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                            }
                            if row.cut {
                                Text("已中断").font(DS.Workspace.caption.weight(.medium))
                                    .foregroundStyle(DS.Workspace.accent)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(DS.Workspace.selection, in: RoundedRectangle(cornerRadius: 5))
                                    .fixedSize()
                            }
                            if !row.summaryTime.isEmpty {
                                Text(row.summaryTime).font(DS.Workspace.caption.monospacedDigit())
                                    .foregroundStyle(DS.Workspace.muted)
                                    .frame(minWidth: row.days.isEmpty ? 49 : 68, alignment: .trailing).fixedSize()
                            }
                        }
                        .frame(minHeight: 22)
                        Text(row.did).font(DS.Workspace.control.weight(.regular))
                            .lineSpacing(3).foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 21)
                    }
                }
                .multilineTextAlignment(.leading).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(DailyRowStyle(radius: 7))
            .accessibilityValue(open ? "已展开" : "已收起")

            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(row.days.enumerated()), id: \.offset) { _, day in
                        fact(day.label, day.text, day: true)
                    }
                    if let delivery = row.delivery, !delivery.isEmpty { fact(DreamReportLayout.projectDelivery, delivery) }
                    ForEach(Array(row.asks.enumerated()), id: \.offset) { _, ask in fact(DreamReportLayout.projectAsks, ask) }
                    if !row.stopped.isEmpty { fact(row.cut ? "中断处" : "最后一轮", row.stopped) }
                    if let id = row.matter, let matter = matters.first(where: { $0.id == id }) {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text("事项").foregroundStyle(DS.Workspace.secondary).frame(width: 58, alignment: .leading)
                            DailyActionLink(title: matter.title) { onMatter(id) }
                        }
                    } else if let label = row.matterTitle, !label.isEmpty { fact("事项", label) }
                    if !row.sourceDetail.isEmpty {
                        Text(row.sourceDetail).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 3)
                    }
                }
                .font(DS.Workspace.control.weight(.regular))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 11)
                .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 10))
                .padding(.leading, 22).padding(.bottom, 12)
            }
        }
    }

    private func fact(_ label: String, _ text: String, day: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            HStack(spacing: 6) {
                if day { Circle().fill(DailyPalette.blue).frame(width: 6, height: 6) }
                Text(label).font(DS.Workspace.control.monospacedDigit()).foregroundStyle(DS.Workspace.secondary)
            }
            .frame(width: 58, alignment: .leading)
            Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 右栏：设置

struct DailyAgentsSettings: View {
    @ObservedObject var model: DailyAgentsModel
    var calendar: Calendar = .current
    var standalone = false
    var firstRun = false

    @State private var showData = false
    @State private var filter = ""
    private typealias W = DS.Workspace

    var body: some View {
        let pane = DailyProjectsDisplay.pane(config: model.config, discovered: model.discovered, fresh: model.fresh, calendar: calendar)
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    if standalone {
                        WorkspaceHeading(DailyProjectsDisplay.title)
                    } else {
                        Image(systemName: "folder").font(.system(size: 19, weight: .medium))
                            .foregroundStyle(W.accent).accessibilityHidden(true)
                        Text(DailyProjectsDisplay.title).font(W.section).accessibilityAddTraits(.isHeader)
                    }
                    Button { showData.toggle() } label: {
                        Image(systemName: "info.circle").font(.system(size: 15)).frame(width: 24, height: 30)
                    }
                    .buttonStyle(.plain).foregroundStyle(W.secondary)
                    .accessibilityLabel("数据范围").help("查看数据范围和项目选择规则")
                    .popover(isPresented: $showData) { details(pane) }
                    Spacer()
                    Toggle(DailyProjectsDisplay.switchLabel, isOn: Binding(get: { model.config.enabled }, set: model.setEnabled))
                        .labelsHidden().toggleStyle(WorkspaceSwitchStyle())
                        .accessibilityLabel(DailyProjectsDisplay.switchLabel)
                        .help(model.config.enabled ? "关闭项目进展，保留已有记录" : DailyProjectsDisplay.turnOnHelp)
                }
                Text(DailyProjectsDisplay.summary(enabled: pane.enabled))
                    .font(W.control.weight(.regular)).foregroundStyle(W.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if pane.listed {
                    HStack(spacing: 18) {
                        Text("会话来源").font(W.control).foregroundStyle(W.secondary)
                        ForEach(pane.agents) { agent in
                            Toggle(agent.name, isOn: Binding(get: { agent.on }, set: { model.setAgent(agent.id, $0) }))
                                .toggleStyle(.checkbox).font(W.control)
                        }
                        Spacer()
                    }
                    .frame(height: 48).disabled(!pane.enabled)
                    Divider()
                    projects(pane)
                }
            }
            .padding(.horizontal, firstRun ? 18 : W.inset(geo.size.width))
            .padding(.top, standalone ? W.top : (firstRun ? 6 : 20))
            .padding(.bottom, firstRun ? 10 : 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(W.ink)
        .onAppear { model.refresh() }
        .onChange(of: model.config.enabled) { _, _ in filter = "" }
    }

    private func details(_ pane: DailyProjectsDisplay.Pane) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("数据范围").font(W.section)
            Text(pane.enabled ? DailyProjectsDisplay.privacy : DailyProjectsDisplay.off)
            Divider()
            Text("初始选择").font(W.control)
            Text(pane.footnote)
        }
        .font(W.control.weight(.regular)).lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18).frame(width: 365)
    }

    private func projects(_ pane: DailyProjectsDisplay.Pane) -> some View {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = pane.projects.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) ||
            $0.path.localizedCaseInsensitiveContains(query) }
        let duplicates = Dictionary(grouping: pane.projects, by: \.name)
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text("选择项目").font(W.section).accessibilityAddTraits(.isHeader)
                Text("已选 \(pane.included) / \(pane.projects.count)").font(W.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(W.accent).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(W.selection, in: Capsule())
                Spacer()
                if pane.projects.count > 6 || !filter.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true)
                        TextField("搜索项目", text: $filter).textFieldStyle(.plain)
                        if !filter.isEmpty {
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).accessibilityLabel("清除项目搜索")
                        }
                    }
                    .font(W.caption).foregroundStyle(W.secondary)
                    .padding(.horizontal, 10).frame(width: 175, height: 28)
                    .background(W.panel, in: RoundedRectangle(cornerRadius: 8))
                }
            }.frame(height: 48)
            if rows.isEmpty {
                Text(!query.isEmpty ? "没有匹配的项目" : model.discovering ? "正在查找项目…" : "近 14 天没有找到项目会话")
                    .font(W.control).foregroundStyle(W.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            project(row, disambiguate: (duplicates[row.name]?.count ?? 0) > 1)
                            if row.id != rows.last?.id { Divider().padding(.leading, 38) }
                        }
                    }
                    .disabled(!pane.enabled)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: CGFloat(rows.count) * 46 + CGFloat(rows.filter { (duplicates[$0.name]?.count ?? 0) > 1 }.count) * 10)
                .background(W.panel, in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func project(_ row: DailyProjectsDisplay.ProjectRow, disambiguate: Bool) -> some View {
        Toggle(isOn: Binding(get: { row.on }, set: { model.setProject(row.id, $0) })) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(W.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if disambiguate {
                        Text(row.path).font(W.caption).foregroundStyle(W.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                if row.isNew { DSTag(text: "新", tone: .warn) }
                Spacer(minLength: 8)
                Text(row.detail).font(W.caption.monospacedDigit()).foregroundStyle(W.secondary)
                    .lineLimit(1).layoutPriority(-1)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox).help(row.path)
        .accessibilityLabel(row.name).accessibilityHint(row.path)
        .padding(.horizontal, 13).frame(minHeight: disambiguate ? 55 : 45)
    }
}
