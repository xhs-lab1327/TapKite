import SwiftUI
import AppKit
import Combine

// 事项、日报与周报共用的原生数据与操作层。DailyArchive 负责两栏导航，DailyReader /
// DailyMatter 负责阅读，DailyProjectsPage 负责其它项目的展示与范围设置。
// 报告内容取自生成时的文档和元信息。操作卡和状态仍来自同一份整理的对话记录；
// 选中、展开、追问草稿、滚动位置只存在本次主窗口导航里，不改写报告。
// 卡片交回、记录回放、链接和右上角的对话走原有同一条路，只有点击「接着办」才可能发送。

// MARK: - 选中的是哪一份 / 哪件

enum DailySelection: Hashable {
    case report(ReportKind, String)
    case matter(String)
    /// 设置 · 其它项目的进展
    case agents
}

/// 要这一页打开哪一份 / 哪件
struct DailyTarget: Equatable {
    var selection: DailySelection
    /// 日报里的哪一段（tapkite://daily/<名字>#pending 的锚）：展开那一段、滚过去
    var section: String? = nil
    /// 本地搜索结果在这份报告项目列表中的位置。外部链接不解析这个字段。
    var projectIndex: Int? = nil
}

/// 别处要这一页打开哪一份 / 哪件：右上角卡片上的「打开日报」「看这件」由 main.swift 交进来（先把设置窗口切到这一页）。
/// 页面出现时、target 变了时取走
final class DailyPageNavigator: ObservableObject {
    static let shared = DailyPageNavigator()
    @Published var target: DailyTarget? {
        didSet { if target != nil && latestDailyRequested { latestDailyRequested = false } }
    }
    @Published var latestDailyRequested = false
    var route = DailyRoute()
    // 同一日期可能重新生成；同一次整理的日报和周报又可能共用对话。两者都相同才是原稿。
    private struct ReadingKey: Hashable {
        let selection: DailySelection
        let conversation: UUID?
    }
    private var readings: [ReadingKey: DailyReading] = [:]
    private var lists: [DailyTab: DailyScrollOffset] = [:]

    func reading(_ selection: DailySelection, conversation: UUID? = nil) -> DailyReading {
        let key = ReadingKey(selection: selection, conversation: conversation)
        if let r = readings[key] { return r }
        let r = DailyReading(conversation: conversation)
        readings[key] = r
        return r
    }

    func leave(_ selection: DailySelection) {
        for (key, r) in readings where key.selection == selection { r.leaveReport(key.conversation) }
    }

    func list(_ tab: DailyTab) -> DailyScrollOffset {
        if let p = lists[tab] { return p }
        let p = DailyScrollOffset()
        lists[tab] = p
        return p
    }

    /// 「查看日报」明确指定日报标签。等页面读完最新存档再选，不影响「返回」保存的位置。
    func openLatestDaily() {
        target = nil
        latestDailyRequested = true
    }

    /// 搜索盖住页面、暂时看不到窗口时中断听写，保留已写下的追问。
    func cancelVoice() {
        for r in readings.values { r.interruptVoice() }
    }

    func clearDrafts() {
        for r in readings.values { r.clearDraft() }
    }

    var hasDraft: Bool { readings.values.contains { !$0.draft.isEmpty } }
}

/// 后台整理的开关和状态（和记忆页是同一份：MemoryDream）
struct DailyPageDream: Equatable {
    var enabled = true
    var hour = 4
    var keepHistory = true
    var running = false
    var lastRun: Date?
    /// 又出了一份日报 / 周报就变（MemoryDream.revision）：页面凭它重读
    var revision = 0
    var manualRunStoppedForScope = false
}

// MARK: - 要显示什么（纯函数）

enum DailyDisplay {
    /// 压成一行、超长截断：只给名字用（状态条、提示里的「某某」、对话链接上的第一句——点了就是全文）。
    /// 日报里的话、只占一行的列表行不用它：前者显示全文，后者交给界面自己省略（一行放不下才省，鼠标停上去看全文）
    static func clip(_ s: String, _ n: Int) -> String {
        let t = flat(s)
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 压成一行、不截
    static func flat(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: 时间

    static func weekday(_ d: Date, calendar: Calendar) -> String {
        ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][calendar.component(.weekday, from: d) - 1]
    }

    /// 12月8日 周二
    static func dayTitle(_ d: Date, calendar: Calendar) -> String {
        dayStamp(d, calendar: calendar) + " " + weekday(d, calendar: calendar)
    }

    static func hm(_ d: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// 今天 04:12 / 昨天 04:12 / 12月2日 04:12（不是今年的带年份）
    static func when(_ d: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: d), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "今天 " + hm(d, calendar: calendar)
        case 1: return "昨天 " + hm(d, calendar: calendar)
        default:
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            let md = "\(c.month ?? 0)月\(c.day ?? 0)日 " + hm(d, calendar: calendar)
            return c.year == calendar.component(.year, from: now) ? md : "\(c.year ?? 0)年" + md
        }
    }

    /// 「2026-12-08」→「12/8」
    static func short(_ day: String) -> String {
        let p = day.prefix(10).split(separator: "-").compactMap { Int($0) }
        return p.count >= 3 ? "\(p[1])/\(p[2])" : day
    }

    /// 「2026-W49」那一周的周一 0 点；认不出为 nil
    static func weekStart(_ name: String, calendar: Calendar) -> Date? {
        guard let m = name.wholeMatch(of: #/(\d{4})-W(\d{1,2})/#), let y = Int(m.1), let w = Int(m.2) else { return nil }
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        return iso.date(from: DateComponents(weekOfYear: w, yearForWeekOfYear: y))
    }

    /// 一份的标题：「12月8日 周二」（同一天第二份带「· 第 2 份」）/「第 49 周 · 12/1 – 12/7」
    static func reportTitle(_ m: ReportMeta, calendar: Calendar) -> String {
        switch m.kind {
        case .daily:
            var t = dayTitle(m.date, calendar: calendar)
            if m.name.count > 10, let n = Int(m.name.dropFirst(11)) { t += " · 第 \(n) 份" }
            return t
        case .weekly:
            let num = m.name.split(separator: "W").last.flatMap { Int($0) }.map { "第 \($0) 周" } ?? m.name
            guard let start = weekStart(m.name, calendar: calendar), let end = calendar.date(byAdding: .day, value: 6, to: start) else { return num }
            let a = calendar.dateComponents([.month, .day], from: start), b = calendar.dateComponents([.month, .day], from: end)
            return num + " · \(a.month ?? 0)/\(a.day ?? 0) – \(b.month ?? 0)/\(b.day ?? 0)"
        }
    }

    /// 列表按报告排序，正文区分整理日与工作的实际日期。一天有多份时保留序号。
    static func readerTitle(_ m: ReportMeta, calendar: Calendar) -> String {
        if m.kind == .weekly {
            return reportTitle(m, calendar: calendar).replacingOccurrences(of: " 周 · ", with: " 周　")
        }
        var title = dayStamp(m.date, calendar: calendar) + (m.replaced == nil ? " 整理" : " 重新整理")
        if m.name.count > 10, let n = Int(m.name.dropFirst(11)) { title += " · 第 \(n) 份" }
        return title
    }

    /// 只计算工作条目的时间范围。待办引用、项目时间和整理时间不参与。
    private static func workRange(_ work: [DreamWork]) -> ClosedRange<Date>? {
        guard let start = work.compactMap(\.started).min(),
              let end = work.compactMap(\.last).max() else { return nil }
        return start...max(start, end)
    }

    static func dayStamp(_ date: Date, calendar: Calendar, year: Int? = nil, compact: Bool = false) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let prefix = year == nil || c.year == year ? "" : "\(c.year ?? 0)" + (compact ? "/" : "年")
        if compact { return prefix + "\(c.month ?? 0)/\(c.day ?? 0)" }
        return prefix + "\(c.month ?? 0)月\(c.day ?? 0)日"
    }

    static func workHeading(_ m: ReportMeta, now: Date, calendar: Calendar) -> String {
        guard let range = workRange(m.work ?? []) else { return "工作回顾" }
        let year = calendar.component(.year, from: now)
        if calendar.isDate(range.lowerBound, inSameDayAs: range.upperBound) {
            if calendar.isDate(range.lowerBound, inSameDayAs: now) { return DreamReportLayout.today.title }
            return dayStamp(range.lowerBound, calendar: calendar, year: year) + "做了什么"
        }
        let start = dayStamp(range.lowerBound, calendar: calendar, year: year, compact: true)
        let end = dayStamp(range.upperBound, calendar: calendar, year: year, compact: true)
        return start + "–" + end + " 做了什么"
    }

    /// 追问和跨页返回共用简短标题，避开「第 N 周周报」的重复。
    static func weekName(_ meta: ReportMeta, calendar: Calendar) -> String {
        let week = reportTitle(meta, calendar: calendar).components(separatedBy: " · ").first ?? ""
        return week.isEmpty ? "周报" : week + "的周报"
    }

    /// 周报归档窄列使用同一组日期，避免周末日期单独换行。
    static func compactWeek(_ title: String) -> String {
        title.replacingOccurrences(of: "第 ", with: "第")
            .replacingOccurrences(of: " 周 · ", with: "周 ")
            .replacingOccurrences(of: " – ", with: "–")
    }

    // MARK: 左栏

    /// 一份里现在还要你动手的几件：元信息里列的，去掉后来点了「不用了」的
    static func todoLeft(_ m: ReportMeta, dismissed: Set<UUID>) -> Int {
        m.todo.filter { !dismissed.contains($0.conversation) }.count
    }

    struct ReportRow: Equatable, Identifiable {
        var id: DailySelection { .report(kind, name) }
        var kind: ReportKind
        var name: String
        var title: String
        /// 一句摘要（那一份的结论）
        var subtitle: String
        /// 要你动手几件（周报没有，0）
        var todo: Int
        /// 最新一份、你还没打开过
        var unread: Bool
        /// 最新一份日报（只有它的「要你动手」用琥珀色：旧的那几件多半已经接着列在新的里，或者办完了）
        var latest = false
    }

    /// 左栏一行只放三样：日期、一句摘要、「要你动手 N 件」
    static func reportRow(_ m: ReportMeta, unread: Bool, dismissed: Set<UUID>, calendar: Calendar) -> ReportRow {
        ReportRow(kind: m.kind, name: m.name, title: reportTitle(m, calendar: calendar), subtitle: flat(m.headline),
                  todo: m.kind == .daily ? todoLeft(m, dismissed: dismissed) : 0, unread: unread)
    }

    /// 「要你动手 3 件」；没有的不写
    static func todoBadge(_ n: Int) -> String? { n > 0 ? "要你动手 \(n) 件" : nil }

    struct MatterRow: Equatable, Identifiable {
        var id: String
        var title: String
        var status: MatterStatus
        /// 状态 · 上次进展 · 下一步（在等谁）
        var subtitle: String
    }

    static func matterRow(_ m: Matter) -> MatterRow {
        var parts = [m.status.label]
        if m.status == .done {
            if let d = m.doneOn { parts[0] = "办完 " + short(d) }
        } else {
            if let d = m.lastProgress ?? m.updated { parts.append(short(d)) }
            if m.status == .waiting, let w = m.waitingOn, !w.isEmpty { parts.append("在等" + w) }
            else if !m.next.isEmpty { parts.append("下一步：" + m.next) }
        }
        return MatterRow(id: m.id, title: m.title, status: m.status, subtitle: flat(parts.joined(separator: " · ")))
    }

    static func tone(_ s: MatterStatus) -> DS.Tone {
        switch s {
        case .active: return .accent
        case .waiting: return .info
        case .paused: return .neutral
        case .done: return .ok
        }
    }

    /// 日报、周报各先列几份，更早的折起来；事项办完的折起来
    static let dailyLimit = 7
    static let weeklyLimit = 3

    struct Groups: Equatable {
        var dailies: [ReportRow] = []
        var olderDailies: [ReportRow] = []
        var weeklies: [ReportRow] = []
        var olderWeeklies: [ReportRow] = []
        /// 在跟的（进行中、等别人）在前，搁置的跟在后面
        var matters: [MatterRow] = []
        var doneMatters: [MatterRow] = []
        var trackedCount: Int { matters.filter { $0.status.isTracked }.count }
    }

    /// reports：按日期倒序（ReportStore.list 的顺序）；unread：最新一份没打开过的那份的名字
    static func groups(reports: [ReportMeta], matters: [Matter], unread: String?, dismissed: Set<UUID>, calendar: Calendar) -> Groups {
        var g = Groups()
        let sorted = reports.sorted { $0.date > $1.date }
        var d = sorted.filter { $0.kind == .daily }.map { reportRow($0, unread: $0.name == unread, dismissed: dismissed, calendar: calendar) }
        if !d.isEmpty { d[0].latest = true }
        let w = sorted.filter { $0.kind == .weekly }.map { reportRow($0, unread: false, dismissed: dismissed, calendar: calendar) }
        g.dailies = Array(d.prefix(dailyLimit)); g.olderDailies = Array(d.dropFirst(dailyLimit))
        g.weeklies = Array(w.prefix(weeklyLimit)); g.olderWeeklies = Array(w.dropFirst(weeklyLimit))
        let ms = MatterStore.sorted(matters)
        g.matters = ms.filter { $0.status != .done }.map(matterRow)
        g.doneMatters = ms.filter { $0.status == .done }.map(matterRow)
        return g
    }

    /// 左栏的先后：在跟的事项最先（你在推进的事是主角，日报、周报是讲它们的），再日报、周报；办完的事项折在事项那组的最后；
    /// 最下面是设置（其它项目的进展：开不开、算哪些）
    enum ListGroup: CaseIterable { case matters, dailies, weeklies, settings }
    static let listOrder: [ListGroup] = [.matters, .dailies, .weeklies, .settings]

    /// 打开这一页默认选中什么：有没看过的最新日报就选它（刚整理出来、要你动手的在里面）；看过了选最要紧的那件在跟的事项
    /// （最新那份日报里有要你接着办的那件优先，再按事项的先后：进行中、最近有进展的在前）；都没有再退回最新的日报、周报、办完的事项
    static func defaultSelection(_ g: Groups, unread: String?, latest: ReportMeta?) -> DailySelection? {
        if let u = unread, let d = (g.dailies + g.olderDailies).first(where: { $0.name == u }) { return d.id }
        let tracked = g.matters.filter { $0.status.isTracked }
        let needed = Set(latest?.todo.compactMap(\.matter) ?? [])
        if let m = tracked.first(where: { needed.contains($0.id) }) ?? tracked.first { return .matter(m.id) }
        if let d = g.dailies.first { return d.id }
        if let w = g.weeklies.first { return w.id }
        if let m = g.matters.first ?? g.doneMatters.first { return .matter(m.id) }
        return nil
    }

    /// 最新一份日报没打开过：没在这一页看过，而且它是整理完还没弹出来的那份（弹到右上角过就算看过），没存记录的那份没地方弹、只认这一页
    static func unread(latest: ReportMeta?, pending: UUID?, seen: Set<String>) -> String? {
        guard let m = latest, m.kind == .daily, !seen.contains(m.name) else { return nil }
        if m.conversation == nil || m.conversation == pending { return m.name }
        return nil
    }

    static func latestDaily(_ reports: [ReportMeta]) -> ReportMeta? { reports.filter { $0.kind == .daily }.max { $0.date < $1.date } }

    // MARK: 顶部

    struct DayCell: Equatable {
        /// yyyy-MM-dd
        var day: String
        var has: Bool
        var done: Int
        var help: String
    }

    /// 最近 days 天每天有没有日报、那天的日报里办完了几件（最后一个是今天）
    static func strip(_ reports: [ReportMeta], now: Date, calendar: Calendar, days: Int = 14) -> [DayCell] {
        let today = calendar.startOfDay(for: now)
        var out: [DayCell] = []
        for i in stride(from: days - 1, through: 0, by: -1) {
            guard let d = calendar.date(byAdding: .day, value: -i, to: today) else { continue }
            let mine = reports.filter { $0.kind == .daily && calendar.isDate($0.date, inSameDayAs: d) }
            let done = mine.reduce(0) { $0 + $1.done.filter { $0.kind != .notTodo }.count }
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            let label = "\(c.month ?? 0)/\(c.day ?? 0)"
            out.append(DayCell(day: String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), has: !mine.isEmpty, done: done,
                               help: mine.isEmpty ? "\(label) · 没有日报" : "\(label) · 有日报" + (done > 0 ? " · 办完 \(done) 件" : "")))
        }
        return out
    }

    struct Overview: Equatable {
        var active = 0, waiting = 0, paused = 0
        /// 最新一份日报里还要你动手的
        var todo = 0
        /// 那一份是哪天的（「12/8」）；还没有日报为 nil
        var todoFrom: String?
        var days: [DayCell] = []
        var reportDays: Int { days.filter(\.has).count }
        var doneInDays: Int { days.reduce(0) { $0 + $1.done } }
    }

    static func overview(reports: [ReportMeta], matters: [Matter], dismissed: Set<UUID>, now: Date, calendar: Calendar) -> Overview {
        var o = Overview()
        o.active = matters.filter { $0.status == .active }.count
        o.waiting = matters.filter { $0.status == .waiting }.count
        o.paused = matters.filter { $0.status == .paused }.count
        if let l = latestDaily(reports) {
            o.todo = todoLeft(l, dismissed: dismissed)
            let c = calendar.dateComponents([.month, .day], from: l.date)
            o.todoFrom = "\(c.month ?? 0)/\(c.day ?? 0)"
        }
        o.days = strip(reports, now: now, calendar: calendar)
        return o
    }

    static func dreamStatus(_ d: DailyPageDream, now: Date, calendar: Calendar) -> String {
        if d.running { return "正在整理…" }
        if !d.keepHistory { return (d.enabled ? ReportScheduleCopy.paused : ReportScheduleCopy.disabled) + "。" + ReportScheduleCopy.manual }
        guard let last = d.lastRun else { return d.enabled ? ReportScheduleCopy.timing("每天 \(d.hour):00 以后") : "后台整理关着" }
        return "上次整理 " + when(last, now: now, calendar: calendar)
    }

    // MARK: 空状态

    /// 整页换成空状态：一份日报都没有，也没有在跟的事项（有事项但还没日报的照常显示，左栏日报那组写一句）
    static func isEmpty(reports: [ReportMeta], matters: [Matter]) -> Bool { reports.isEmpty && matters.isEmpty }

    static let emptyTitle = "还没有日报"

    /// 这是什么、什么时候会有第一份、怎么手动来一次
    static func emptyLines(_ d: DailyPageDream) -> [String] {
        var out = ["在日报里查看今天做了什么、哪些事还在跟进。"]
        if !d.keepHistory {
            out.append(d.enabled ? ReportScheduleCopy.paused + "。" + ReportScheduleCopy.resume : "记录保存与自动整理已关闭。")
            out.append(ReportScheduleCopy.manual)
            return out
        } else if d.enabled {
            out.append(ReportScheduleCopy.timing("每天 \(d.hour):00 以后"))
        } else {
            out.append("自动整理已关闭，可在「整理设置」中开启。")
        }
        out.append("也可以点右上角的「现在整理」。")
        return out
    }

    // MARK: 右栏 · 一份日报 / 周报：关键几行

    struct KeyLine: Equatable {
        var label: String
        var text: String
    }

    /// 最上面的两三行关键：就是文档开头那几行的原文，小标题照文档的说法（要你动手 / 今天最大的进展 / 卡着的；周报是这一周 / 结果变化最大的 / 卡着的）。
    /// 怎么写、怎么认都在 DreamReportLayout（文档按它写，这里按它认），这里不再认一遍格式。
    /// 以前的日报开头没有这几行：按元信息凑两行（要你动手的是哪几件、哪几件事项有进展），周报用那一句摘要
    static func keyLines(markdown: String, meta: ReportMeta) -> [KeyLine] {
        let given = DreamReportLayout.keyLines(markdown).map { KeyLine(label: $0.label, text: $0.text) }.filter { !$0.text.isEmpty }
        if !given.isEmpty { return given }
        typealias K = DreamReportLayout.Key
        if meta.kind == .weekly { return meta.headline.isEmpty ? [] : [KeyLine(label: "", text: meta.headline)] }
        let titles = meta.todo.map(\.title)
        var out = [KeyLine(label: K.todo, text: titles.isEmpty ? "没有，都收尾了" : listPhrase(titles, total: titles.count))]
        let touched = meta.matters?.map(\.title)
            ?? docSections(markdown, kind: .daily).first { $0.layout == DreamReportLayout.today }?.items.map(\.title) ?? []
        if let first = touched.first {
            out.append(KeyLine(label: K.best, text: "「\(flat(first))」有进展" + (touched.count > 1 ? "（另有 \(touched.count - 1) 件也有进展）" : "")))
        }
        return out
    }

    /// 「A、B」/「A、B 等 5 件」
    static func listPhrase(_ titles: [String], total: Int) -> String {
        let shown = titles.prefix(2).map { flat($0) }
        guard !shown.isEmpty else { return "\(total) 件" }
        return shown.joined(separator: "、") + (total > shown.count ? " 等 \(total) 件" : "")
    }

    // MARK: 文档：按「## 」分段

    struct DocSection: Equatable, Identifiable {
        var id: Int
        /// 文档里写的名字（件数去掉）
        var title: String
        var count: Int?
        /// 在 DreamReportLayout 里是哪一段；nil = 认不出（那边加了新的段、这里还没跟上：照样显示，测试会先报出来）
        var layout: DreamReportSection?
        var body: String
        /// 元信息里的运行明细（notes：哪件是照上次写的、模型漏了什么）——不是文档里的段，排查用，放在最后、默认收起
        var internalNotes = false

        /// 网页里的锚（pending、run……）：卡片上「还有 N 件」跳过来时按它找
        var anchor: String? { layout?.anchor }
        /// 标题旁边「6 件」「2 份」的量词
        var unit: String { layout?.unit ?? "件" }
        /// 这一段里的每一件（按 DreamReportLayout 里这一段的写法分）
        var items: [(title: String, lines: [String])] {
            DreamReportLayout.items(body.components(separatedBy: "\n"), items: layout?.items ?? .bullets)
        }
        /// 明细：这一轮整理、记忆的改动、运行明细——字淡一些
        var isDetail: Bool { internalNotes || (layout?.detail ?? false) }

        static func == (a: DocSection, b: DocSection) -> Bool {
            a.id == b.id && a.title == b.title && a.count == b.count && a.layout == b.layout && a.body == b.body && a.internalNotes == b.internalNotes
        }
    }

    /// 文档 → 一段一段（分段、件数照 DreamReportText.sections，哪一段照 DreamReportLayout）
    static func docSections(_ md: String, kind: ReportKind) -> [DocSection] {
        DreamReportText.sections(md.replacingOccurrences(of: "\r\n", with: "\n")).enumerated().map { i, s in
            DocSection(id: i, title: s.title, count: s.count, layout: DreamReportLayout.section(s.title, kind: kind),
                       body: s.body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// 运行明细（元信息里的 notes）：接在文档几段后面，默认收起；没有为 nil
    static func notesSection(_ m: ReportMeta, id: Int) -> DocSection? {
        let notes = m.notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !notes.isEmpty else { return nil }
        return DocSection(id: id, title: "运行明细", count: nil, layout: nil, body: notes.map { "- " + $0 }.joined(separator: "\n"), internalNotes: true)
    }

    /// 开头不是关键几行的那些（以前的日报开头是「> 结论」一句）
    static func introNotes(_ md: String) -> [String] { DreamReportLayout.introNotes(md) }

    /// 文档里提到的文件变成这一页里能点的：matters/<id>.md → 那件事项，daily/<名字>.md、weekly/<名字>.md → 那一份；
    /// 对话入口（[接着聊](tapkite://conversation/<id>)，文档里本来就是链接）那份记录现在已经不在了的：换成「（那次对话的记录已经不在了）」，不给点了点不开的链接；
    /// ~ 转义（~/路径 里的 ~ 成对出现会被 Markdown 当成删除线）
    static func linkified(_ md: String, exists: (UUID) -> Bool = { _ in true }) -> String {
        var t = md.replacingOccurrences(of: "~", with: "\\~")
        t = t.replacing(#/(matters)\/([a-z0-9\-]+)\.md/#) { "[matters/\($0.2).md](tapkite://matter/\($0.2))" }
        t = t.replacing(#/(daily|weekly)\/([0-9W\-]+)\.md/#) { "[\($0.1)/\($0.2).md](tapkite://\($0.1)/\($0.2))" }
        t = t.replacing(#/\[([^\]]+)\]\(tapkite:\/\/conversation\/([0-9A-Fa-f\-]{36})\)/#) { m in
            guard let id = UUID(uuidString: String(m.2)), !exists(id) else { return String(m.0) }
            return "（\(DreamReportLayout.convGone)）"
        }
        return t
    }

    /// 页面里点的地址认不认得出（tapkite://daily、tapkite://weekly、tapkite://matter）
    static func validReport(_ kind: ReportKind, _ name: String) -> Bool {
        AICardProtocol.reportLink(fromLink: "tapkite://\(kind.rawValue)/\(name)")?.name == name
    }

    static func target(fromLink raw: String) -> DailyTarget? {
        if let r = AICardProtocol.reportLink(fromLink: raw) {
            return DailyTarget(selection: .report(r.kind == "weekly" ? .weekly : .daily, r.name), section: r.section)
        }
        if let id = AICardProtocol.matterID(fromLink: raw) { return DailyTarget(selection: .matter(id)) }
        return nil
    }

    /// 全文里点的链接归谁办：这一页里的（事项、日报、周报）在页里跳；接着办（tapkite://resume/）走 DreamResume（起点是那张卡）；
    /// 别的 tapkite://（打开对话、接着聊、接着聊这件、不用了）交给和卡片同一个入口；网址交给系统
    enum DocLink: Equatable {
        case navigate(DailyTarget)
        case resume(UUID)
        case card(String)
        case system
    }

    static func docLink(_ raw: String) -> DocLink {
        if let t = target(fromLink: raw) { return .navigate(t) }
        guard AICardLinks.isLink(raw) else { return .system }
        if let id = AICardProtocol.resumeID(fromLink: raw) { return .resume(id) }
        return .card(raw)
    }

    /// 标题下面的一行：几点整理的、读了几份对话
    static func runLine(_ m: ReportMeta, calendar: Calendar) -> String {
        var parts = [hm(m.date, calendar: calendar) + " 整理"]
        if m.kind == .daily { parts.append(m.stats.digests > 0 ? "读了 \(m.stats.digests) 份对话" : "没有新对话") }
        else if m.stats.dailies > 0 { parts.append("汇了 \(m.stats.dailies) 份日报") }
        return parts.joined(separator: " · ")
    }

    // MARK: 右栏 · 卡片

    enum CardsState: Equatable {
        case available
        /// 当时没存对话记录（没开「保存语音与对话记录」）
        case noRecord
        /// 记录被删了 / 挤出去了
        case gone
    }

    static func cardsState(_ m: ReportMeta, recordExists: (UUID) -> Bool) -> CardsState {
        guard let id = m.conversation else { return .noRecord }
        return recordExists(id) ? .available : .gone
    }

    /// 卡片区那个位置写的一句（卡片能用为 nil）
    static func cardsMissingText(_ s: CardsState) -> String? {
        switch s {
        case .available: return nil
        case .noRecord: return "整理时未保存对话记录，可在下方查看全文。"
        case .gone: return "这份的卡片不在了（对话记录被删了），内容都在下面的全文里"
        }
    }

    /// 卡片分几块排（照显示的先后）：要你接着办的、后来接着办出来的、今天有进展的事项（一件一行，点开是那张卡）、
    /// 整理改了什么（技能草稿、记忆、整轮撤销），清单（日报入口、周报、办完的、在跟的）收起来。
    /// 哪张归哪块按 DreamCardID.group（卡片 id 的前缀在那边定）；unknown = 整理出的卡但认不出（那边加了新卡、这里还没跟上）：放进清单，不丢
    /// work：今天做了什么那几张卡——这一页按元信息里每件的四样画（全部都在、最要紧的几件摊开），不画这几张，免得一件说两遍
    enum CardTier: Int, CaseIterable, Hashable {
        case todo, other, work, matters, projects, review, lists, unknown
    }

    /// 更正卡（id-fix、id-fix2，卡片协议起的名字）→ 原来那张的 id
    static func baseID(_ id: String) -> String {
        id.range(of: #"-fix\d*$"#, options: .regularExpression).map { String(id[..<$0.lowerBound]) } ?? id
    }

    static func tier(_ id: String) -> CardTier {
        let base = baseID(id)
        guard DreamCardID.isDream(base) else { return .other }
        switch DreamCardID.group(base) {
        case .todo?: return .todo
        case .work?: return .work
        case .matter?: return .matters
        case .projects?: return .projects
        // 找过你的：这一页按元信息画（DailyReader），不画这张卡，和项目那张一样
        case .inbox?: return .projects
        case .review?: return .review
        case .lists?: return .lists
        case nil: return .unknown
        }
    }

    static func tierTitle(_ t: CardTier, kind: ReportKind) -> String {
        switch t {
        case .todo: return DreamReportLayout.todo.title
        case .other: return "接着办出来的"
        case .work: return DreamReportLayout.today.title
        case .matters: return DreamReportLayout.today.title
        case .projects: return DreamReportLayout.projects.title
        case .review: return "整理改了什么"
        case .lists, .unknown: return kind == .daily ? "日报卡片上的清单" : "周报的卡片"
        }
    }

    /// 周报和那天的日报是同一份整理记录：周报这里只画周报那张
    static func cards(for kind: ReportKind, _ cards: [AICard]) -> [AICard] {
        kind == .weekly ? cards.filter { baseID($0.id) == DreamCardID.weekly } : cards
    }

    /// 收起来的清单那一行：「3 张：日报入口、这一轮办完的……」
    static func listsSummary(_ cards: [AICard]) -> String {
        let names = cards.map { c -> String in
            switch baseID(c.id) {
            case DreamCardID.report: return "日报入口"
            case DreamCardID.weekly: return "周报"
            default: return c.title
            }
        }
        return flat("\(cards.count) 张：" + names.joined(separator: "、"))
    }

    /// 「今天有进展的事项」一件一行（点开是那张卡）：标题、今天的关键变化（元信息里那句；以前的日报没有就空着）、今天改写了哪几段
    struct MatterCardRow: Equatable, Identifiable {
        /// 那张卡的 id（更正卡算在原来那张下面）
        var id: String
        var matter: String?
        var title: String
        var change: String
        var changed: [String]
        /// 这一轮新记下的（元信息里整理前的「结果和收益」是 nil）：不列「今天更新了哪几段」（四段都是新写的）
        var isNew = false

        /// 标题旁边的小字：「新记下的」/「今天更新：结果和收益」
        var tag: String? {
            if isNew { return "新记下的" }
            return changed.isEmpty ? nil : "今天更新：" + changed.joined(separator: "、")
        }
    }

    static func matterRows(_ cards: [AICard], meta: ReportMeta) -> [MatterCardRow] {
        var seen = Set<String>()
        return cards.compactMap { c -> MatterCardRow? in
            let base = baseID(c.id)
            guard tier(base) == .matters, seen.insert(base).inserted else { return nil }
            let mid = DreamCardID.matterID(base)
            let line = meta.matters?.first { $0.id == mid }
            return MatterCardRow(id: base, matter: mid, title: c.title, change: line?.change ?? "", changed: line?.changed ?? [],
                                 isNew: line != nil && line?.outcomeBefore == nil)
        }
    }

    /// 有进展的事项比卡上摊的多：还有几件只在全文里（以前的日报没有一件一张的事项卡，不算）
    static func moreMatters(_ m: ReportMeta, onCards: Int) -> Int { max(0, (m.matters?.count ?? 0) - onCards) }

    /// 卡片上摊了几件、文档里还有几件没上卡片
    static func moreTodo(_ m: ReportMeta, onCards: Int) -> Int { max(0, m.todo.count - onCards) }

    // MARK: 右栏 · 今天做了什么（按元信息里每件的四样画，和文档、卡片出自同一份）

    /// 一次对话的入口：「12-07 20:00「开头」」+ 记录现在还在不在（不在了不给「接着聊」）
    struct WorkConv: Equatable, Identifiable {
        var id: UUID
        var label: String
        var exists: Bool
    }

    struct WorkRow: Equatable, Identifiable {
        /// 元信息里的第几件（文档里的先后）
        var id: Int
        var title: String
        /// 只有混合工作日需要逐行标注日期，时分与来源一起展开。
        var day: String?
        /// 收起时那两行：做了什么、结果和收益（结果没写的只一行）
        var summary: [KeyLine]
        /// 点开以后多出来的：因为什么、为什么这么做（没写的不列）
        var detail: [KeyLine]
        var conversations: [WorkConv]
        /// 还没完：要你接着办的第几件
        var todo: Int?
        /// 默认摊开（最要紧的几件）
        var top: Bool
    }

    struct WorkGroup: Equatable, Identifiable {
        var id: String { matter ?? DreamReportLayout.otherGroup }
        var matter: String?
        var title: String
        /// 组名旁边的小字：「进行中」「新记下的 · 进行中」
        var tag: String?
        var rows: [WorkRow]
    }

    /// 今天做了什么，按组（元信息里每件本来就是文档里的先后：事项一组一组、「其它」最后）；版本 3 以前的日报没有每件的四样，为 nil（页面照以前的事项一件一行画）。
    /// matters：组名旁边写这件事项现在的状态；exists：每次对话的记录现在还在不在
    static func workGroups(_ m: ReportMeta, matters: [Matter], calendar: Calendar = .current, exists: (UUID) -> Bool) -> [WorkGroup]? {
        guard m.kind == .daily, let work = m.work else { return nil }
        let mixed = workRange(work).map { !calendar.isDate($0.lowerBound, inSameDayAs: $0.upperBound) } ?? false
        func day(_ item: DreamWork) -> String? {
            guard mixed, let start = item.started, let end = item.last else { return nil }
            let first = dayStamp(start, calendar: calendar, compact: true)
            if calendar.isDate(start, inSameDayAs: end) { return first }
            return first + "–" + dayStamp(end, calendar: calendar, compact: true)
        }
        var out: [WorkGroup] = []
        for (i, w) in work.enumerated() {
            let row = WorkRow(id: i, title: w.title, day: day(w),
                              summary: [KeyLine(label: DreamWorkStory.did, text: w.did)] + (w.result.map { [KeyLine(label: DreamWorkStory.result, text: $0)] } ?? []),
                              detail: [KeyLine(label: DreamWorkStory.why, text: w.why)] + (w.choice.map { [KeyLine(label: DreamWorkStory.choice, text: $0)] } ?? []),
                              conversations: w.conversations.map { WorkConv(id: $0.id, label: $0.label, exists: exists($0.id)) },
                              todo: w.todo, top: w.top)
            if let g = out.last, g.matter == w.matter {
                out[out.count - 1].rows.append(row)
            } else {
                let mt = w.matter.flatMap { id in matters.first { $0.id == id } }
                out.append(WorkGroup(matter: w.matter, title: w.matter == nil ? DreamReportLayout.otherGroup : (w.matterTitle ?? mt?.title ?? w.matter!),
                                     tag: mt?.status.label, rows: [row]))
            }
        }
        return out
    }

    /// 默认只露最要紧的几件（showAll 时全露）：每组只留露出来的那几行，一行都不露的组不显示
    static func visibleWork(_ groups: [WorkGroup], showAll: Bool) -> [WorkGroup] {
        guard !showAll else { return groups }
        return groups.compactMap { g in
            var x = g
            x.rows = g.rows.filter(\.top)
            return x.rows.isEmpty ? nil : x
        }
    }

    /// 收起来的还有几件、是哪几件（「其余 4 件：A、B……」）
    static func hiddenWork(_ groups: [WorkGroup]) -> (count: Int, titles: String) {
        let rest = groups.flatMap(\.rows).filter { !$0.top }
        return (rest.count, flat(rest.map(\.title).joined(separator: "、")))
    }

    // MARK: 右栏 · 交回 Agent、接着问

    struct Availability: Equatable {
        /// 输入框能用
        var ask: Bool
        /// 要交回 Agent 的按钮能点
        var agentButtons: Bool
        /// 底部给「到对话里继续」（driver 不在、记录还在）
        var continueInShell: Bool
        var placeholder: String
        /// 输入框下面的一句
        var note: String
    }

    static func availability(_ s: CardsState, driver: Bool, meta m: ReportMeta, calendar: Calendar) -> Availability {
        let which = m.kind == .daily ? "日报" : "周报"
        switch s {
        case .gone:
            return Availability(ask: false, agentButtons: false, continueInShell: false, placeholder: "找不到原对话，无法继续提问",
                                note: "原对话已删除，仍可查看报告原文。")
        case .noRecord:
            return Availability(ask: false, agentButtons: false, continueInShell: false, placeholder: "整理时未保存对话，无法追问",
                                note: "整理时未保存对话记录，可查看全文。")
        case .available:
            if driver {
                return Availability(ask: true, agentButtons: true, continueInShell: false,
                                    placeholder: "追问这份\(which)…",
                                    note: "回车发送，Shift + 回车换行")
            }
            return Availability(ask: false, agentButtons: false, continueInShell: true, placeholder: "请在原对话中继续提问",
                                note: "打开整理这份报告的对话")
        }
    }

    /// 交回 Agent 没接：写在那张卡下面的一句
    static func refusalText(_ reason: String) -> String {
        let t = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return "发送失败：" + (t.isEmpty ? "当前对话暂不可用" : t)
    }

    /// 卡片区上面那一条
    enum StatusBar: Equatable {
        case running(String)
        case waiting(String)
    }

    /// 从这一页点了「接着办」的那几份对话（不是这份日报自己的那份）：现在怎样
    struct Resumed: Equatable {
        var id: UUID
        var title: String
        var activity: RecordActivity?
        /// 刚交出去、还没见它跑起来
        var handingOff: Bool
    }

    /// handingOff：刚交出去、driver 还没报在跑（按记录重开、接回会话要几秒）。
    /// resumed：这一页点了「接着办」的那几份对话（后点的在后）——这份日报自己的那份没在办时，状态条说它们（「正在继续处理「…」：哪一步」）
    static func statusBar(_ a: RecordActivity?, handingOff: Bool = false, resumed: [Resumed] = []) -> StatusBar? {
        if let a, a.needsUser {
            // 这一轮还在跑时等你的多半是要确认权限，只能去右上角；跑完了等你的是新出的要拍板的卡、没成功的交回：这一页已经按记录画出来了
            return .waiting(a.running ? "需要在对话中确认" : "有待确认的操作")
        }
        if let a, a.running {
            let step = a.step?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .running(step.isEmpty ? "正在处理…" : "正在处理：" + step)
        }
        if handingOff { return .running("正在恢复对话…") }
        for r in resumed.reversed() {
            let t = "「\(clip(r.title, 16))」"
            if let x = r.activity, x.needsUser { return .waiting(t + "需要在对话中确认") }
            if let x = r.activity, x.running {
                let step = x.step?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .running("正在继续处理" + t + (step.isEmpty ? "…" : "：" + step))
            }
            if r.handingOff { return .running("正在恢复" + t + "…") }
        }
        return nil
    }

    // MARK: 右栏 · 事项

    /// 「这是件什么事」那一块：几行，每行一个小标题 + 一两句话，放在详情最上面。
    /// 事项以后用固定的四段讲（遇到的问题 / 想解决到什么程度 / 怎么做的 / 结果和收益），合并后这里换成那四段，页面不用动；现在先用一句话摘要和背景
    static func matterStory(_ m: Matter) -> [(label: String, text: String)] {
        // 四段：遇到的问题 / 想做到什么样 / 怎么做 / 结果和收益（Matter.storyLines，和日报、卡片上同一组词）；写了的才列。
        // 旧格式只有「背景」的读进来是「遇到的问题」一段，下一轮整理会补齐另外三段。一段都没有时退回那句摘要
        let story = m.storyLines.map { (label: $0.label, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.text.isEmpty }
        if !story.isEmpty { return story }
        let s = m.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? [] : [("这是件什么事", s)]
    }

    /// 现在到哪、下一步、在等谁、下次去看（有的才列）
    static func matterFacts(_ m: Matter) -> [KeyLine] {
        var out: [KeyLine] = []
        if m.status == .done {
            out.append(KeyLine(label: "办完", text: m.doneOn.map(short) ?? "—"))
            if !m.stage.isEmpty { out.append(KeyLine(label: "最后", text: m.stage)) }
            return out
        }
        if !m.stage.isEmpty { out.append(KeyLine(label: "现在", text: m.stage)) }
        if !m.next.isEmpty { out.append(KeyLine(label: "下一步", text: m.next)) }
        if let w = m.waitingOn, !w.isEmpty { out.append(KeyLine(label: "在等", text: w)) }
        if let c = m.nextCheck { out.append(KeyLine(label: "下次去看", text: short(c))) }
        return out
    }

    /// 核实来的一条：几点、看了哪里、看到了什么
    struct CheckInfo: Equatable {
        var time: String?
        var place: String?
        var found: String
    }

    /// 「核实（14:20 看 仓库的提交记录）：昨天合了 2 个」→ (14:20, 仓库的提交记录, 昨天合了 2 个)；写法不规整的尽量认
    static func parseCheck(_ text: String) -> CheckInfo? {
        guard text.hasPrefix("核实") else { return nil }
        var rest = Substring(text.dropFirst(2))
        var time: String?, place: String?
        if rest.hasPrefix("（") || rest.hasPrefix("(") {
            let close = rest.firstIndex { $0 == "）" || $0 == ")" } ?? rest.endIndex
            var inner = rest[rest.index(after: rest.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            if let m = inner.firstMatch(of: #/^(\d{1,2}:\d{2})\s*/#) { time = String(m.1); inner = String(inner[m.range.upperBound...]) }
            if inner.hasPrefix("看") { inner = String(inner.dropFirst()).trimmingCharacters(in: .whitespaces) }
            place = inner.isEmpty ? nil : inner
            rest = close < rest.endIndex ? rest[rest.index(after: close)...] : ""
        }
        let found = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ：:"))
        return CheckInfo(time: time, place: place, found: found.isEmpty ? "（没写看到了什么）" : found)
    }

    struct TimelineEntry: Equatable, Identifiable {
        var id: Int
        var date: String
        /// 12/7
        var dateLabel: String
        var text: String
        var check: CheckInfo?
        /// 「核实 · 14:20 看了仓库的提交记录」
        var checkLabel: String? {
            guard let c = check else { return nil }
            var s = "核实"
            if let t = c.time { s += " · " + t }
            if let p = c.place { s += (c.time == nil ? " · " : " ") + "看了" + (p.first?.isASCII == true ? " " : "") + p }
            return s
        }
    }

    /// 进度按日期倒序（同一天里文件后写的在前：进度只往后加，后写的就是后发生的）
    static func timeline(_ m: Matter) -> [TimelineEntry] {
        m.progress.enumerated().map { i, p in
            TimelineEntry(id: i, date: p.date, dateLabel: short(p.date), text: p.isCheck ? (parseCheck(p.text)?.found ?? p.text) : p.text,
                          check: parseCheck(p.text))
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
    }

    /// 「去哪看」一行：能点的地址（网址、本地路径）和其余的说明
    struct SourceLink: Equatable {
        enum Target: Equatable { case url(URL), path(String) }
        var text: String
        var target: Target?
    }

    static func sourceLink(_ line: String) -> SourceLink {
        if let m = line.firstMatch(of: #/https?:\/\/[^\s<>（）「」，。、]+/#), let u = URL(string: String(m.0)) {
            return SourceLink(text: line, target: .url(u))
        }
        if let m = line.firstMatch(of: #/(~\/|\/)[^\s（）「」，。、:：]+/#) {
            return SourceLink(text: line, target: .path((String(m.0) as NSString).expandingTildeInPath))
        }
        return SourceLink(text: line, target: nil)
    }

    /// 它出现在哪几份日报 / 周报里（新的在前）、在那一份里是怎么出现的
    static func appearances(_ id: String, reports: [ReportMeta], calendar: Calendar) -> [(meta: ReportMeta, how: String)] {
        reports.sorted { $0.date > $1.date }.compactMap { r -> (meta: ReportMeta, how: String)? in
            var how: [String] = []
            if r.touched.contains(id) { how.append("有进展") }
            if r.done.contains(where: { $0.matter == id && $0.kind == .matter }) { how.append("办完了") }
            let todos = r.todo.filter { $0.matter == id }
            if !todos.isEmpty { how.append("要你接着办：" + todos.map { flat($0.title) }.joined(separator: "、")) }
            return how.isEmpty ? nil : (r, how.joined(separator: " · "))
        }
    }

    /// 能把它改成什么状态（按钮的字、改成的状态）
    static func statusActions(_ s: MatterStatus) -> [(title: String, status: MatterStatus)] {
        switch s {
        case .active, .waiting: return [("标成办完了", .done), ("先搁置", .paused)]
        case .paused: return [("重新在跟", .active), ("标成办完了", .done)]
        case .done: return [("重新在跟", .active)]
        }
    }

    /// 「接着聊这件」开对话时的第一句：和卡片上那个按钮（tapkite://matter-chat/…）是同一段话（MatterChat.opening）——
    /// 带着事项 id 的标记，下一轮整理凭它把这份对话归回这件事项
    static func discussPrompt(_ m: Matter, path: String) -> String { MatterChat.opening(m, file: path) }

    /// 相关的对话一行：那份的第一句、哪天；记录不在了的如实写、不能点
    static func conversationLine(_ id: UUID, record: ConversationRecord?, now: Date, calendar: Calendar) -> (title: String, meta: String, open: Bool) {
        // 不在了的不摆 id（看得见的字里不出现对话 id），如实写一句
        guard let r = record else { return (DreamReportLayout.convGone, "", false) }
        return (clip(MatterChat.plain(r.title), 40), when(r.started, now: now, calendar: calendar), true)
    }
}

// MARK: - 数据

/// 这一页的数据：日报 / 周报的清单、事项、点过「不用了」的；在后台读好（reload），测试里直接 load + apply
final class DailyStore: ObservableObject {
    struct Snapshot {
        var reports: [ReportMeta] = []
        var matters: [Matter] = []
        var dismissed: Set<UUID> = []
    }

    /// 按日期倒序
    @Published private(set) var reports: [ReportMeta] = []
    @Published private(set) var matters: [Matter] = []
    @Published private(set) var dismissed: Set<UUID> = []
    /// 在这一页看过的日报（名字）
    @Published private(set) var seen: Set<String> = []
    @Published var message: String?
    @Published var messageIsWarning = false

    let reportStore: ReportStore
    let matterStore: MatterStore
    let live: Bool
    /// 点过「不用了」的对话（后台整理的记账里读；任何线程）
    var loadDismissed: () -> Set<UUID>
    private let seenStore: (load: () -> [String], save: ([String]) -> Void)
    private let queue = DispatchQueue(label: "tapkite.daily-page", qos: .userInitiated)
    private var loading = false, again = false
    /// 读完全部排队的刷新才递增。无新报告时也要兑现显式的「查看日报」。
    @Published private(set) var reloadCount = 0
    /// 读过的文档（换了选中的、页面重画时不再读文件；reload 时清掉）
    private var docs: [String: String] = [:]
    static let seenKey = "dailyPageSeen"

    init(reports: ReportStore = .shared, matters: MatterStore = .shared, live: Bool = true, dismissed: @escaping () -> Set<UUID> = { [] },
         seen: (load: () -> [String], save: ([String]) -> Void) = (load: { UserDefaults.standard.stringArray(forKey: DailyStore.seenKey) ?? [] },
                                                                save: { UserDefaults.standard.set($0, forKey: DailyStore.seenKey) })) {
        reportStore = reports
        matterStore = matters
        self.live = live
        loadDismissed = dismissed
        seenStore = seen
        self.seen = Set(seen.load())
    }

    /// 后台读一遍（日报的元信息、事项文件、记账），读完在主线程换上；读着的时候又要读就读完再来一次
    func reload() {
        guard live else { return }
        if loading { again = true; return }
        loading = true
        let (r, m, d) = (reportStore, matterStore, loadDismissed)
        queue.async { [weak self] in
            let snap = Self.load(reports: r, matters: m, dismissed: d)
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                // 概览和日报共用清单。补读前不发布旧快照，否则阅读器会把刚打开的报告
                // 当作已经移除，改选并误标另一份为已读。
                if self.again {
                    self.again = false
                    self.reload()
                    return
                }
                withAnimation(DS.Motion.snappy) { self.apply(snap) }
                self.reloadCount += 1
            }
        }
    }

    static func load(reports: ReportStore, matters: MatterStore, dismissed: () -> Set<UUID>) -> Snapshot {
        var found: Set<DailySelection> = []
        let valid = reports.list().map(\.meta).filter { m in
            DailyDisplay.validReport(m.kind, m.name) && found.insert(.report(m.kind, m.name)).inserted
        }
        return Snapshot(reports: valid, matters: matters.list(), dismissed: dismissed())
    }

    /// 换上读好的
    func apply(_ s: Snapshot) {
        docs.removeAll()
        reports = s.reports.sorted { $0.date > $1.date }
        matters = s.matters
        dismissed = s.dismissed
    }

    /// 一份的文档（读过的不再读）；文件不在为 nil
    func markdown(_ kind: ReportKind, _ name: String) -> String? {
        guard DailyDisplay.validReport(kind, name) else { return nil }
        let key = kind.rawValue + "/" + name
        if let d = docs[key] { return d }
        guard let d = reportStore.readMarkdown(kind, name) else { return nil }
        docs[key] = d
        return d
    }

    func meta(_ kind: ReportKind, _ name: String) -> ReportMeta? { reports.first { $0.kind == kind && $0.name == name } }
    func matter(_ id: String) -> Matter? { matters.first { $0.id == id } }

    func markSeen(_ name: String) {
        guard !seen.contains(name) else { return }
        seen.insert(name)
        // 只留最近的一些：名字按日期起，字典序就是先后
        seenStore.save(Array(seen.sorted().suffix(120)))
    }

    /// 标成办完 / 搁置 / 重新在跟：直接改事项文件、提交（MatterStore.setStatus），读回来
    func setStatus(_ m: Matter, _ status: MatterStatus, today: String) {
        if matterStore.setStatus(m.id, status, today: today) {
            say("「\(DailyDisplay.clip(m.title, 20))」标成\(status.label)了（事项目录有 git 记录，改错了能找回）")
            if let fresh = matterStore.matter(m.id), let i = matters.firstIndex(where: { $0.id == m.id }) {
                withAnimation(DS.Motion.snappy) { matters[i] = fresh }
            }
            reload()
        } else {
            say("没改成：事项文件读不了或写不进去（\(matterStore.url(m.id).path)）", warning: true)
        }
    }

    func say(_ text: String, warning: Bool = false) {
        message = text
        messageIsWarning = warning
        Log.info("日报页：" + text)
    }
}

// MARK: - 一份记录在这一页里的动静（在办哪一步、在等你）

/// driver 报的「这份记录的对话现在怎样」，加上「刚交出去、还没见它跑起来」那一段（handingOff）。
/// 照 RecordDriver 的做法：
/// - 交出去的那一下记录就会变（按钮的隐藏消息、接着问的那句先写进记录），通知也可能在 send 返回之前就到 ——
///   所以在调 send 之前就进 handingOff，这期间记录变了先记着、不重画（不然交出去的按钮还没办就不转了）；
/// - 开着的卡上发，send 里就刷新了胶囊架、报了在跑；没开着的要按记录重开、接回会话，几秒以后才跑起来，中间可能先报一下「没在跑」——
///   handingOff 一直留到见过一次在跑（或在等你），最多 handoffTimeout 秒（接不上会话时右上角那张卡上有出错的那一行，这里不再挂着）；
/// - 「这一轮办完、记录写好」= 在跑变成不在跑（running 是外壳的 isWorking：这一轮、卡上在办的、等回报的都算）。只是在等你、没在跑
///   （跑完了出了要拍板的卡）不算在办：记录照样按新的重画，要拍板的卡就画在这一页上。从在办变成不在办时调 onSettled
final class DailyActivity: ObservableObject {
    let record: UUID?
    private let driver: () -> RecordConversationDriving?
    @Published private(set) var activity: RecordActivity?
    /// 刚交出去、还没见它跑起来
    @Published private(set) var handingOff = false
    var onSettled: (() -> Void)?
    private var handoffSerial = 0
    private var observer: NSObjectProtocol?
    /// 交出去以后最多等多久见它跑起来（按记录重开、接回会话一般几秒）
    static var handoffTimeout: TimeInterval = 30

    /// 从这一页点了「接着办」的那几份对话（日报里要你接着办的，不是这份日报自己的那份）：状态条也说它们在办什么。
    /// 和这份日报自己的那份分开记：它们办完了不用按记录重画这一页（那是别的记录）
    @Published private(set) var resumed: [DailyDisplay.Resumed] = []

    init(record: UUID?, driver: @escaping () -> RecordConversationDriving?) {
        self.record = record
        self.driver = driver
        activity = record.flatMap { driver()?.activity(of: $0) }
        observer = NotificationCenter.default.addObserver(forName: RecordConversations.activityChanged, object: nil, queue: nil) { [weak self] n in
            guard let self, let id = n.userInfo?[RecordConversations.recordKey] as? UUID else { return }
            if id == self.record { self.refresh() } else if self.resumed.contains(where: { $0.id == id }) { self.refreshResumed(id) }
        }
    }

    /// 点「接着办」交出去了：记下这份对话，等它跑起来（最多 handoffTimeout 秒），之后照 driver 报的说
    func trackResumed(_ id: UUID, title: String) {
        resumed.removeAll { $0.id == id }
        resumed.append(DailyDisplay.Resumed(id: id, title: title, activity: driver()?.activity(of: id), handingOff: true))
        refreshResumed(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.handoffTimeout) { [weak self] in
            guard let self, let i = self.resumed.firstIndex(where: { $0.id == id }), self.resumed[i].handingOff else { return }
            self.resumed[i].handingOff = false
        }
    }

    private func refreshResumed(_ id: UUID) {
        guard let i = resumed.firstIndex(where: { $0.id == id }) else { return }
        let a = driver()?.activity(of: id)
        resumed[i].activity = a
        if let a, a.running || a.needsUser { resumed[i].handingOff = false }
        // 跑起来过、现在关掉了（activity 没了）：不再说它
        if a == nil, !resumed[i].handingOff { resumed.remove(at: i) }
    }

    /// 展示文字和点击目标来自同一项。日报卡仅仅开着时，不能截走正在办理的待办。
    var status: (bar: DailyDisplay.StatusBar, target: UUID)? {
        if let record, let bar = DailyDisplay.statusBar(activity, handingOff: handingOff) { return (bar, record) }
        for item in resumed.reversed() {
            if let bar = DailyDisplay.statusBar(nil, resumed: [item]) { return (bar, item.id) }
        }
        return nil
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    /// 这一轮在办（记录变了先不重画）：刚交出去还没跑起来，或者在跑
    var busy: Bool { handingOff || (activity?.running ?? false) }

    /// 问一遍 driver 现在的样子。endingHandoff：不再等它跑起来（没接、等太久了）
    func refresh(endingHandoff: Bool = false) {
        let was = busy
        if endingHandoff { handingOff = false }
        activity = record.flatMap { driver()?.activity(of: $0) }
        if handingOff, let a = activity, a.running || a.needsUser { handingOff = false }
        if was && !busy { onSettled?() }
    }

    /// 要交出去了（调 send 之前）
    func beginHandoff() {
        handingOff = true
        handoffSerial += 1
        let serial = handoffSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.handoffTimeout) { [weak self] in
            guard let self, self.handingOff, self.handoffSerial == serial else { return }
            Log.info("日报页：交出去 \(Int(Self.handoffTimeout)) 秒还没见它跑起来，不再显示「正在交给 Agent」")
            self.refresh(endingHandoff: true)
        }
    }

    /// send 返回了：接了就再问一次现在的样子（开着的卡上发时已经在跑），没接就不算在办了
    func endHandoff(accepted: Bool) { refresh(endingHandoff: !accepted) }
}

// MARK: - 一份日报 / 周报的卡片

/// 拿记录、写回记录、交回 Agent：设置窗口给（测试换成临时的 History 和假的 driver）
struct DailyRecordSource {
    var record: (UUID) -> ConversationRecord? = { _ in nil }
    var setCardStates: (UUID, [String: AICardStateRecord]) -> Void = { _, _ in }
    var driver: () -> RecordConversationDriving? = { RecordConversations.driver }
    /// 页面里认不出的 tapkite:// 地址交给谁（默认和右上角的卡片同一个入口）
    var linkPerform: (String, @escaping AICardLinks.Done) -> Void = { AICardLinks.shared.perform($0, $1) }
}

/// 一份日报 / 周报在这一页里的卡片：凭记录取（AICardReplay）、按块分给几个 AICardSetView 画（事项卡一件一个，点开那一行才挂上去）、
/// 点过写回同一份记录；要交回 Agent 的按钮、接着问交给 driver；这一轮在办时记录变了先不重画（按钮还在转圈），办完了按记录重画
final class DailyRecordModel: ObservableObject {
    let meta: ReportMeta
    let source: DailyRecordSource
    let activity: DailyActivity
    @Published private(set) var cardsState: DailyDisplay.CardsState
    /// 每块画出来有多高（SwiftUI 按它留位置）
    @Published private(set) var heights: [DailyDisplay.CardTier: CGFloat] = [:]
    /// 每张事项卡画出来有多高（键是卡片 id）
    @Published private(set) var cardHeights: [String: CGFloat] = [:]
    /// 每块几张（认不出的算在清单里）
    @Published private(set) var counts: [DailyDisplay.CardTier: Int] = [:]
    /// 卡片重画过（测试、SwiftUI 跟着变）
    @Published private(set) var version = 0

    /// 「看这件」「打开日报」：在这一页里跳
    var navigate: (DailyTarget) -> Void = { _ in }
    let actionAnchor = DailyAnchorHolder()
    /// 打开、复制（网址、文件、草稿）
    var openLocal: (AICard, AICardAction) -> Void = { _, _ in }

    private(set) var set: AICardSet?
    private var views: [DailyDisplay.CardTier: AICardSetView] = [:]
    /// 事项卡：一张一个视图（原来那张和它的更正卡画在一起）
    private var cardViews: [String: AICardSetView] = [:]
    private var rounds: [String: Int] = [:]
    private(set) var width: CGFloat = 380
    /// 上次照记录画的那一刻（几轮、更新时间、卡片状态）和自己上次写回的卡片状态：记录变了是不是自己写的
    private struct Mark: Equatable { var turns: Int; var updated: Date; var states: [String: AICardStateRecord]? }
    private var decisions: [UUID: (mark: Mark, value: DailyDecision?)] = [:]
    private var loaded: Mark?
    private var written: [String: AICardStateRecord]?
    private(set) var pendingReload = false
    private var reloading = false
    private var observer: NSObjectProtocol?
    private var activitySink: AnyCancellable?

    init(meta: ReportMeta, source: DailyRecordSource) {
        self.meta = meta
        self.source = source
        activity = DailyActivity(record: meta.conversation, driver: source.driver)
        cardsState = DailyDisplay.cardsState(meta, recordExists: { source.record($0) != nil })
        // 页面只盯这一个对象：在办哪一步变了也要重画状态条
        activitySink = activity.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        activity.onSettled = { [weak self] in
            guard let self, self.pendingReload else { return }
            self.reload()
        }
        observer = NotificationCenter.default.addObserver(forName: History.recordChanged, object: nil, queue: nil) { [weak self] n in
            guard let self, let id = n.userInfo?[History.recordKey] as? UUID else { return }
            if id == self.meta.conversation { self.recordChanged() }
            else if self.meta.todo.contains(where: { $0.conversation == id }) {
                // 已经在原对话处理或删除的决定，不再显示为待确认。
                self.decisions[id] = nil
                self.objectWillChange.send()
            }
        }
        reload()
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    /// 输入追问不需要每敲一个字都重新解析所有关联对话。
    func decision(_ id: UUID, record: ConversationRecord?) -> DailyDecision? {
        guard let record else { return nil }
        let mark = Mark(turns: record.turns.count, updated: record.updated, states: record.cardStates)
        if let prior = decisions[id], prior.mark == mark { return prior.value }
        let decision = DailyDecision(record: record)
        decisions[id] = (mark, decision)
        return decision
    }

    /// 一块的视图（清单那块连认不出的一起画）；事项那块一张一个，用 cardView
    func view(_ t: DailyDisplay.CardTier) -> AICardSetView? { views[t == .unknown ? .lists : t] }
    func cardView(_ id: String) -> AICardSetView? { cardViews[id] }
    func cards(_ t: DailyDisplay.CardTier) -> [AICard] {
        set?.cards.filter { c in
            let x = DailyDisplay.tier(c.id)
            return x == t || (t == .lists && x == .unknown)
        } ?? []
    }
    /// 「今天有进展的事项」那几行
    var matterRows: [DailyDisplay.MatterCardRow] { DailyDisplay.matterRows(cards(.matters), meta: meta) }

    /// 要交回 Agent 的按钮能点、接着问能用：记录在、有人接
    var canHandOff: Bool { cardsState == .available && source.driver() != nil }

    /// 事项卡画在那一行下面、收在一个圆角框里：两边各让出这么多
    static let nestedInset = DS.Space.s * 2
    var nestedWidth: CGFloat { width - Self.nestedInset }

    func setWidth(_ w: CGFloat) {
        guard abs(w - width) > 0.5 else { return }
        width = w
        for v in views.values { v.width = w }
        for v in cardViews.values { v.width = nestedWidth }
        updateHeights()
    }

    /// 按记录重新取卡、重画（同 id 的状态对象和视图留着）
    func reload() {
        pendingReload = false
        guard let id = meta.conversation else { cardsState = .noRecord; tearDown(); return }
        guard let rec = source.record(id) else { cardsState = .gone; tearDown(); return }
        cardsState = .available
        let x = DreamCards.extract(rec)
        let cards = DailyDisplay.cards(for: meta.kind, x.cards)
        rounds = x.rounds
        loaded = Mark(turns: rec.turns.count, updated: rec.updated, states: rec.cardStates)
        written = rec.cardStates
        if let set {
            reloading = true
            set.replace(cards: cards, records: x.records)
            reloading = false
        } else {
            build(AICardSet(cards: cards, records: x.records, conversation: id.uuidString))
        }
        syncCardViews()
        updateHeights()
        version += 1
    }

    /// 一个只画某几张的视图：点击、交回、写回都走同一个 AICardSet
    private func makeView(_ s: AICardSet, width: CGFloat? = nil, include: @escaping (AICard) -> Bool) -> AICardSetView {
        let v = AICardSetView(set: s, width: width ?? self.width)
        v.include = include
        v.onLocal = { [weak self, weak s] id, _, a in
            guard let c = s?.card(id) else { return }
            self?.openLocal(c, a)
        }
        v.onHeightChange = { [weak self] in
            DispatchQueue.main.async { self?.updateHeights() }
        }
        return v
    }

    /// 事项卡一张一个视图：新出现的建上，没了的拿掉（在 reload 里建好，SwiftUI 画的时候只取不建）
    private func syncCardViews() {
        guard let s = set else { return }
        let ids = Set(matterRows.map(\.id))
        for (id, v) in cardViews where !ids.contains(id) { v.removeFromSuperview(); cardViews[id] = nil }
        for id in ids where cardViews[id] == nil {
            cardViews[id] = makeView(s, width: nestedWidth) { DailyDisplay.baseID($0.id) == id }
        }
    }

    private func build(_ s: AICardSet) {
        // 先接上写回记录，再建视图：视图会把 onChange 包一层（先调这里的、再重画自己）
        s.onChange = { [weak self] in
            guard let self, !self.reloading else { return }
            // SwiftUI 的单张待办卡也要跟上 AppKit 卡上的忽略、撤销和交回结果。
            self.objectWillChange.send()
            self.persist()
        }
        s.perform = { [weak self] link, done in
            guard let self else { done(.failed("这一页已经关了")); return }
            if let t = DailyDisplay.target(fromLink: link) {
                self.navigate(t)
                done(.navigated)
            } else if let id = AICardProtocol.resumeID(fromLink: link) {
                // 接着办：和右上角的汇报卡同一个 DreamResume.perform，起点用这张卡在屏幕上的位置和样子
                done(self.resume(id))
            } else {
                self.source.linkPerform(link, done)
            }
        }
        // 注意不能写成 self?.sendAction(req) ?? "…"：接了是 nil，会被 ?? 换成没接
        s.exit = AICardSet.Exit(available: { [weak self] in self?.canHandOff ?? false },
                                send: { [weak self] req in
                                    guard let self else { return "这一页已经关了" }
                                    return self.sendAction(req)
                                })
        set = s
        for t in [DailyDisplay.CardTier.todo, .other, .review, .lists] {
            views[t] = makeView(s) { c in
                let x = DailyDisplay.tier(c.id)
                return x == t || (t == .lists && x == .unknown)
            }
        }
    }

    private func tearDown() {
        for v in views.values { v.removeFromSuperview() }
        for v in cardViews.values { v.removeFromSuperview() }
        views.removeAll()
        cardViews.removeAll()
        set = nil
        heights = [:]
        cardHeights = [:]
        counts = [:]
        version += 1
    }

    private func updateHeights() {
        var h: [DailyDisplay.CardTier: CGFloat] = [:], n: [DailyDisplay.CardTier: Int] = [:]
        for (t, v) in views { h[t] = v.contentHeight }
        for c in set?.cards ?? [] {
            let t = DailyDisplay.tier(c.id)
            n[t == .unknown ? .lists : t, default: 0] += 1
        }
        let ch = cardViews.mapValues(\.contentHeight)
        if h != heights { heights = h }
        if ch != cardHeights { cardHeights = ch }
        if n != counts { counts = n }
    }

    /// 状态变了（点了、办完了、别处点了跟上）：写回记录。照记录重画那一下不写（什么都没做）
    private func persist() {
        guard !reloading, let id = meta.conversation, let set, let rec = source.record(id) else { return }
        let old = rec.cardStates ?? [:]
        let new = set.storing(into: old, rounds: rounds)
        guard new != old else { return }
        written = new.isEmpty ? nil : new
        source.setCardStates(id, new)
    }

    /// 记录变了：自己刚写回的不管；这一轮还在办先记着，办完了再按记录重画（不然交出去的按钮会在办完之前就不转了）
    private func recordChanged() {
        guard let id = meta.conversation else { return }
        guard let rec = source.record(id) else { reload(); return }
        let m = Mark(turns: rec.turns.count, updated: rec.updated, states: rec.cardStates)
        if m == loaded { return }
        if let l = loaded, m.turns == l.turns, m.updated == l.updated, m.states == written { loaded = m; return }
        if activity.busy { pendingReload = true; return }
        reload()
    }

    /// 要交回 Agent 的按钮：交给 driver（从那张卡出发飞到右上角）。nil = 接了；否则是写在那张卡下面的原因
    private func sendAction(_ req: AICardAgentRequest) -> String? {
        guard let id = meta.conversation, let d = source.driver() else { return DailyDisplay.refusalText("现在没法在这里交给 Agent") }
        let origin = DailyOrigin.of((Array(views.values) + Array(cardViews.values)).compactMap { $0.view(for: req.card.id) }.first)
        // send 之前就算在办：交出去的那一下记录就变了（隐藏消息先写进去），不能当成这一轮办完了去重画
        activity.beginHandoff()
        switch d.send(.action(req), to: id, from: origin) {
        case .accepted:
            activity.endHandoff(accepted: true)
            return nil
        case .refused(let why):
            activity.endHandoff(accepted: false)
            Log.info("日报页：「\(req.action.title)」没交出去：\(why)")
            return DailyDisplay.refusalText(why)
        }
    }

    /// 底部追问始终指向这份报告。driver 接手后可能仍需接回会话，发送成功由请求单独通知草稿。
    @discardableResult
    func ask(_ reading: DailyReading, origin: RecordSendOrigin?) -> Bool {
        guard cardsState == .available, let id = meta.conversation, let d = source.driver(),
              let request = reading.prepareSend(to: id, timeout: DailyActivity.handoffTimeout, refused: { [weak self] in
                  self?.activity.endHandoff(accepted: false)
              }) else { return false }
        activity.beginHandoff()
        switch d.send(.draft(request), to: id, from: origin) {
        case .accepted:
            activity.endHandoff(accepted: true)
            return true
        case .refused(let why):
            request.cancel(why)
            return false
        }
    }

    /// 点了「接着办」（要你接着办的那张卡上）：交给 DreamResume（照记录核对、拼那句话、driver 在后台接回那份对话发过去），
    /// 起点是那张卡；接了就让状态条也说那份对话在办什么
    func resume(_ id: UUID) -> AICardLinkOutcome {
        let line = meta.todo.first { $0.conversation == id }
        let origin = DailyOrigin.of(actionAnchor.view) ?? DailyOrigin.of(views[.todo]?.view(for: DreamCardID.todo(id)))
        let outcome = DreamResume.perform(id, line: line, origin: origin, driver: source.driver(), record: source.record)
        if case .done = outcome { activity.trackResumed(id, title: line?.title ?? source.record(id).map { MatterChat.plain($0.title) } ?? "那件事") }
        return outcome
    }

    @discardableResult
    func reveal(_ id: UUID) -> Bool {
        guard activity.status?.target == id, source.record(id) != nil, let driver = source.driver() else { return false }
        driver.reveal(id)
        return true
    }
}

// MARK: - 接着办（日报上的 tapkite://resume/：设置页和右上角的汇报卡同一个入口）

/// 点「接着办」：照记录再核对一遍它还是「助手自己能接着做」的那种（MemoryDream.nextAction），拼好那句话（MemoryDream.resumeMessage）
/// 交给 RecordConversations.driver —— 在后台接回那份对话原来的会话发过去，对话以圆点出现在右上角（从 origin 飞过去）。
/// 右上角弹出的汇报卡（main.swift 登记的 tapkite://resume/）和设置页里画的卡（DailyRecordModel）点了都走这里，行为一样，只是起点不同。
/// 这句话照样显示在那份对话里（和你自己回到那份对话说一句「接着办」完全一样：同一个会话、同一个权限档，不因为是从日报点的就放宽或收紧）。
/// 只在用户点的时候发生：后台整理那一轮不写卡片、不点卡片，也不碰 driver
enum DreamResume {
    /// 办成了：那一行写的字
    static let handedOff = "已在原对话中继续"

    static func perform(_ id: UUID, line: ReportTodoLine?, origin: RecordSendOrigin?, driver: RecordConversationDriving?,
                        record: (UUID) -> ConversationRecord?) -> AICardLinkOutcome {
        guard let rec = record(id) else { return .failed("找不到原对话") }
        guard let driver else { return .failed("暂时无法在后台继续，请打开原对话。") }
        if driver.activity(of: id)?.running == true { return .failed("原对话正在处理其他请求，请稍后再试。") }
        // 日报写好以后情况可能变了（你已经回去接着办过、又出了要拍板的卡）：照现在的记录定，说不了就照实说该点哪个
        let facts = DreamFactRules.facts(rec)
        switch DreamFactRules.nextAction(facts) {
        case .decide: return .failed("请打开原对话确认操作。")
        case .chat:
            // 只剩「回头再说」「助手最后在问」的：在等你发话；什么都不剩的：之后已经接着办完了
            return .failed(facts.hasHints ? "请打开原对话补充信息。" : "这项工作已有进展，请打开原对话查看。")
        case .resume: break
        }
        let text = DreamFactRules.resumeMessage(title: line?.title ?? MatterChat.plain(rec.title), facts: facts, line: line)
        switch driver.send(.text(text), to: id, from: origin) {
        case .accepted:
            Log.info("接着办（\(id.uuidString.prefix(8))）：交给 Agent 了")
            return .done(line: handedOff, settles: false, undo: nil)
        case .refused(let why):
            Log.info("接着办（\(id.uuidString.prefix(8))）：没交出去 —— \(why)")
            return .failed(why)
        }
    }

    /// 这份对话在最近哪份日报的「要你接着办的」里：那一行（标题、做到了哪一步、接下来做什么）；没有为 nil
    static func line(for id: UUID, in store: ReportStore) -> ReportTodoLine? {
        store.list().lazy.filter { $0.meta.kind == .daily }.compactMap { $0.meta.todo.first { $0.conversation == id } }.first
    }

    /// 右上角的卡片上点的：TapKite 这边拿不到那个按钮在屏幕上的位置，从点下去的地方（指针所在）飞一个圆点
    static func pointerOrigin() -> RecordSendOrigin {
        let p = NSEvent.mouseLocation
        return RecordSendOrigin(rect: ScreenGeometry.toCG(CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)), image: nil)
    }
}

/// 发起处在屏幕上的位置和样子（飞到右上角的动效从这里出发）：视图不在窗口里（离屏、测试）为 nil
enum DailyOrigin {
    static func of(_ v: NSView?) -> RecordSendOrigin? {
        guard let v, let w = v.window, let cv = w.contentView else { return nil }
        let inWindow = v.convert(v.bounds, to: nil)
        let rect = ScreenGeometry.toCG(w.convertToScreen(inWindow))
        let inContent = cv.convert(inWindow, from: nil)
        var image: NSImage?
        // 截整个窗口内容在这一块的样子（SwiftUI 画的底色、旁边的按钮都在里面），不是只截这个视图自己
        if inContent.width >= 1, inContent.height >= 1, let rep = cv.bitmapImageRepForCachingDisplay(in: inContent) {
            cv.cacheDisplay(in: inContent, to: rep)
            let img = NSImage(size: inContent.size)
            img.addRepresentation(rep)
            image = img
        }
        return RecordSendOrigin(rect: rect, image: image)
    }
}

/// 拿到 SwiftUI 里一块地方对应的 NSView（算它在屏幕上的位置、截图）
final class DailyAnchorHolder {
    weak var view: NSView?
}

struct DailyAnchor: NSViewRepresentable {
    let holder: DailyAnchorHolder
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        holder.view = v
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { holder.view = v }
}

// MARK: - 页面

/// 要跳的页、要打开的对话、交给 Agent 的事：设置窗口给（这一页自己不认识 SettingsModel、Coordinator、MemoryDream）
struct DailyPageActions {
    var runDream: () -> Void = {}
    /// 拿记录、写回记录、driver
    var source = DailyRecordSource()
    /// 打开那次对话（放回右上角，和菜单栏「最近对话」一样）
    var openConversation: (UUID) -> Void = { _ in }
    /// driver 不在时「到对话里继续」：在右上角接着那份对话聊
    var continueConversation: (UUID) -> Void = { _ in }
    /// 卡片上的打开、复制
    var openLocal: (AICard, AICardAction) -> Void = { c, a in DailyPageActions.defaultOpenLocal(c, a) }
    /// 「接着聊这件」：开一个新对话专门聊这件事项
    var discussMatter: (Matter) -> Void = { _ in }
    /// 整理完还没弹出来的那份记录（「没打开过」的依据之一）
    var pendingReport: () -> UUID? = { nil }
    var revealInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var openProjectSettings: (() -> Void)? = nil
    /// 开始听写；返回取消方法。成功只填本份报告的输入框，发送仍需用户确认。
    var beginVoice: DailyReading.BeginVoice? = nil
    var openReportSettings: (() -> Void)? = nil

    static func defaultOpenLocal(_ c: AICard, _ a: AICardAction) {
        switch a.kind {
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(a.text ?? c.body ?? c.title, forType: .string)
        default:
            guard let raw = a.url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            if raw.hasPrefix("/") || raw.hasPrefix("~") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)])
            } else if let u = URL(string: raw), ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(u)
            }
        }
    }
}

/// 今天有进展的一件事项（收起时的一行）：小箭头 · 标题 · 今天的关键变化；点了展开那张卡
struct DailyMatterCardRow: View {
    let row: DailyDisplay.MatterCardRow
    var open = false
    var onTap: () -> Void = {}

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Color.text3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 10)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                        Text(row.title).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text).lineLimit(1)
                        // 点开了：卡片头上自己写着，这一行只当收起的把手
                        if let tag = row.tag, !open {
                            Text(tag).font(DS.Font.caption).foregroundStyle(DS.Color.text3).lineLimit(1)
                        }
                    }
                    if !row.change.isEmpty && !open {
                        Text(row.change).font(DS.Font.caption).foregroundStyle(DS.Color.text2).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s + 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "已展开" : "已收起")
        .help(open ? "收起这张卡" : "展开这件的卡片：四段、下一步、接着聊这件")
    }
}

/// 后台卡片运行状态，提示和右上角会话同步。
struct DailyStatusBar: View {
    let bar: DailyDisplay.StatusBar
    var onReveal: () -> Void = {}

    var body: some View {
        HStack(spacing: DS.Space.s) {
            switch bar {
            case .running(let t):
                DSStatusDot(tone: .accent, pulsing: true)
                Text(t).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text).lineLimit(1)
                Spacer(minLength: DS.Space.s)
                Button("查看对话", action: onReveal).buttonStyle(.dsGhost)
            case .waiting(let t):
                Image(systemName: "hand.raised.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Color.warn)
                Text(t).font(DS.Font.bodyStrong).foregroundStyle(DS.Color.text).lineLimit(1)
                Spacer(minLength: DS.Space.s)
                Button("查看对话", action: onReveal).buttonStyle(.dsSecondary)
            }
        }
        .padding(.leading, DS.Space.m).padding(.trailing, DS.Space.xs + 2).padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
            .fill(bar.isWaiting ? DS.Color.warn.opacity(0.12) : DS.Color.accentSoft))
    }
}

extension DailyDisplay.StatusBar {
    var isWaiting: Bool { if case .waiting = self { return true } else { return false } }
}

/// 右栏的一节：小标题（右边可带一句、可放按钮）+ 内容
struct DailySection<Content: View, Accessory: View>: View {
    let title: String
    var trailing: String = ""
    @ViewBuilder let content: () -> Content
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(spacing: DS.Space.s) {
                Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Workspace.ink).accessibilityAddTraits(.isHeader)
                if !trailing.isEmpty { Text(trailing).font(DS.Workspace.control.weight(.regular)).foregroundStyle(DS.Workspace.muted).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: DS.Space.s)
                accessory()
            }
            .frame(minHeight: 26)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension DailySection where Accessory == EmptyView {
    init(title: String, trailing: String = "", @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: trailing, content: content, accessory: { EmptyView() })
    }
}

/// 只凭记录画的那几张卡（AppKit 的 AICardSetView 放进 SwiftUI）：视图归 DailyRecordModel 管，这里只是把它挂上去
struct DailyCardStack: NSViewRepresentable {
    let view: AICardSetView?

    func makeNSView(context: Context) -> NSView {
        let box = DailyFlipped()
        if let v = view { box.addSubview(v) }
        return box
    }

    func updateNSView(_ box: NSView, context: Context) {
        guard let v = view else { box.subviews.forEach { $0.removeFromSuperview() }; return }
        if v.superview !== box { box.subviews.forEach { $0.removeFromSuperview() }; box.addSubview(v) }
        v.setFrameOrigin(.zero)
    }
}

final class DailyFlipped: NSView {
    override var isFlipped: Bool { true }
}

/// 全文：开头的结论那句和说明，下面一段一段（默认收起；点开一段看全，能选中复制）
struct DailyDocView: View {
    let notes: [String]
    let sections: [DailyDisplay.DocSection]
    @Binding var open: Set<Int>
    var onLink: (URL) -> OpenURLAction.Result = { _ in .systemAction }
    /// 对话记录现在还在不在（不在了的对话入口不给链接）
    var exists: (UUID) -> Bool = { _ in true }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                        Text(MarkdownText.inline(DailyDisplay.linkified(n))).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s + 2)
                Divider().padding(.horizontal, DS.Space.m)
            }
            ForEach(sections) { s in
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        if open.contains(s.id) { open.remove(s.id) } else { open.insert(s.id) }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.Workspace.muted)
                                .rotationEffect(.degrees(open.contains(s.id) ? 90 : 0))
                                .frame(width: 10)
                            Text(s.title).font(s.isDetail ? DS.Workspace.body : DS.Workspace.body.weight(.semibold)).foregroundStyle(s.isDetail ? DS.Workspace.secondary : DS.Workspace.ink)
                            if let n = s.count {
                                Text("\(n) \(s.unit)").font(DS.Workspace.caption)
                                    .foregroundStyle(n > 0 && s.layout == DreamReportLayout.todo ? DS.Color.warn : DS.Workspace.muted)
                            }
                            if s.internalNotes { Text("排查用：这一轮怎么整理的").font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted).lineLimit(1) }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s + 1)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityValue(open.contains(s.id) ? "已展开" : "已收起")
                    if open.contains(s.id) {
                        MarkdownText(text: s.body.isEmpty ? "（这一段是空的）" : DailyDisplay.linkified(s.body, exists: exists))
                            .font(DS.Workspace.body)
                            .lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, DS.Space.m + 18).padding(.trailing, DS.Space.m).padding(.bottom, DS.Space.m)
                            .environment(\.openURL, OpenURLAction(handler: onLink))
                            .transition(.opacity)
                    }
                }
                .id("doc-\(s.id)")
                if s.id != sections.last?.id { Divider().padding(.horizontal, DS.Space.m) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).fill(DS.Workspace.paper))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).strokeBorder(DS.Workspace.line))
    }
}

/// 接着问的输入框：AppKit 的文本框（回车发送、⇧回车换行；打拼音时的回车归输入法，到不了这里），随字数长高，最多五行
struct DailyAskField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var placeholder: String
    var enabled: Bool
    var onSubmit: () -> Void
    var onBlur: () -> Void
    var onFocus: () -> Void = {}

    static let lineHeight: CGFloat = 21
    static let maxLines: CGFloat = 5

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 15)
        f.usesSingleLineMode = false
        f.cell?.wraps = true
        f.cell?.isScrollable = false
        f.lineBreakMode = .byWordWrapping
        f.maximumNumberOfLines = 0
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        f.delegate = context.coordinator
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        f.placeholderString = placeholder
        f.setAccessibilityLabel(placeholder)
        f.isEnabled = enabled
        f.isEditable = enabled
        context.coordinator.measure(f)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 240, height: height)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: DailyAskField
        init(_ p: DailyAskField) { parent = p }

        func controlTextDidBeginEditing(_ obj: Notification) { parent.onFocus() }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = f.stringValue
            measure(f)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onBlur()
        }

        /// 照现在的字（空的照占位文字）量一个同样设置的格子有多高
        func measure(_ f: NSTextField) {
            guard f.bounds.width > 10 else { return }
            let s = f.stringValue.isEmpty ? (f.placeholderString ?? " ") : f.stringValue
            let probe = NSTextFieldCell(textCell: s)
            probe.font = f.font
            probe.wraps = true
            let h = probe.cellSize(forBounds: NSRect(x: 0, y: 0, width: f.bounds.width, height: .greatestFiniteMagnitude)).height
            let clamped = min(DailyAskField.lineHeight * DailyAskField.maxLines, max(DailyAskField.lineHeight, ceil(h)))
            if abs(clamped - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = clamped }
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard sel == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            parent.onSubmit()
            return true
        }
    }
}
