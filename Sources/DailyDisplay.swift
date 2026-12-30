// 日报页要显示什么（纯函数）
import Foundation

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
