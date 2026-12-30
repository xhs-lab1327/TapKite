// 日报页的数据：日报 / 周报的清单、事项、点过「不用了」的；一份记录在这一页里的动静
import SwiftUI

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
