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
