// History.swift — 语音记录与 Agent 对话记录（存在本机 ~/Library/Application Support/TapKite/History）
import Foundation
import CryptoKit
import Darwin

/// 一次语音：输入框语音输入、AI 手势、桌面 / 窗口指令
struct VoiceRecord: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case dictation, ai, command }
    var id = UUID()
    var date = Date()
    var kind: Kind
    var text: String
    var app: String?
    var bundleID: String?
    /// 执行结果（「已输入」「已改写」「没听懂」……）
    var result: String
    var ok: Bool
    /// AI 手势接着问进了已有的对话：是哪份对话记录（新开的对话只记对话记录，不另记这一条）
    var conversation: UUID? = nil
    /// 接着问时这句带上的场景（应用、窗口、选中的文字……）与输入框内容：对话记录只存首问的场景，后面几句的在这里
    var scene: String? = nil
    var fieldText: String? = nil
}

extension VoiceRecord {
    /// 列表里左边画哪个应用的图标（同 ConversationRecord.iconBundleID）
    var iconBundleID: String? { RecordOrigin.iconBundleID(bundleID, scene: scene) }
}

enum RecordOrigin {
    /// 在桌面上触发的：应用是访达，场景里没有窗口那一行（场景的写法见 AppContext.full）。没存场景的旧记录按应用算
    static func iconBundleID(_ bundleID: String?, scene: String?) -> String? {
        guard let id = bundleID, !id.isEmpty else { return nil }
        if id == "com.apple.finder", let scene, !scene.contains("\n窗口：") { return nil }
        return id
    }
}

struct ConversationTurn: Codable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var role: Role
    var text: String
    var date = Date()
    /// 助手这一轮用过的工具（标题）
    var tools: [String] = []
    var error: String?
    /// 助手这一轮的原文：结论 + tapkite 块（text 是给人看的正文 + 卡片标题）。从记录重新打开时卡片照样出来；旧记录没有
    var raw: String? = nil
    /// 用户这一句是插话（上一段回答还在跑时说的，卡片上还是同一轮）：true / false 都记；旧记录没有（nil），按时间认（见 interjectionFlags）。
    /// 从记录重新打开时插话不另开一轮 —— 另开的话「你打字开的一轮最多带 8 张卡」，一轮里插了几句话，重开后卡片就只剩 8 张
    var interject: Bool? = nil
    /// 助手这一段还在跑、边跑边存的（History.stageTurn）：跑完 / 被插话时换成正式的一段。进程被直接结束（重装、崩溃）时留下的就是它
    var partial: Bool? = nil
}

extension ConversationRecord {
    /// 每一句是不是插话（下标同 turns；助手的那几条都是 false）。新记录照记下的；旧记录没记：被插话打断时「已有的回答」和「这句话」
    /// 是同一刻写进记录的（ConversationLog 先 commit 再 user），平常的一轮回答写在这一轮结束时、下一句话晚得多 —— 所以上一条是回答、
    /// 两条相差不到 1 秒、又是用户自己说的（notSaid：点卡片按钮另开的、Agent 自己开的一轮也是同一刻写的，不算），就是插话。
    /// 那段回答还得是真的跑过一会儿的（比它前面那句话晚 1 秒以上）：一口气写进去的几条（导入的、样例）时间都挤在一起，不算
    func interjectionFlags(notSaid: (String) -> Bool) -> [Bool] {
        turns.indices.map { i in
            let t = turns[i]
            guard t.role == .user, i > 0 else { return false }
            if let marked = t.interject { return marked }
            let prev = turns[i - 1]
            guard prev.role == .assistant, abs(t.date.timeIntervalSince(prev.date)) < 1, !notSaid(t.text),
                  let asked = turns[..<(i - 1)].last(where: { $0.role == .user }) else { return false }
            return prev.date.timeIntervalSince(asked.date) > 1
        }
    }

    /// 旧记录认出插话以后：把认出来的记到每一句上（以后不再猜），卡片状态的轮次跟着改。
    /// 卡片状态的键是「第几轮/卡片 id」。旧版重新打开时把每句插话都当成一轮，之后存下的键就是按「每句话一轮」数的 ——
    /// 键里最大的轮次不比按真的轮数出来的小，就是这种：照「那句话算在哪一轮」挪过去，同一张卡后面的算数。返回改没改
    mutating func adoptInterjections(notSaid: (String) -> Bool) -> Bool {
        guard turns.contains(where: { $0.role == .user && $0.interject == nil }) else { return false }
        let flags = interjectionFlags(notSaid: notSaid)
        // 每句话当时算第几轮（旧）→ 真的第几轮（新）
        var old = -1, new = -1, map: [Int: Int] = [:]
        for i in turns.indices where turns[i].role == .user {
            old += 1
            if !flags[i] || new < 0 { new += 1 }
            map[old] = new
            turns[i].interject = flags[i]
        }
        if flags.contains(true), let states = cardStates {
            let keyed: [(round: Int, id: String, rec: AICardStateRecord)] = states.compactMap { key, rec in
                let parts = key.split(separator: "/", maxSplits: 1)
                guard parts.count == 2, let r = Int(parts[0]) else { return nil }
                return (r, String(parts[1]), rec)
            }.sorted { ($0.round, $0.id) < ($1.round, $1.id) }
            if let top = keyed.last?.round, top > new {
                var moved: [String: AICardStateRecord] = [:]
                for k in keyed { moved["\(map[k.round] ?? min(k.round, new))/\(k.id)"] = k.rec }
                cardStates = moved
            }
        }
        return true
    }
}

/// 一次 Agent 对话（含追问）
struct ConversationRecord: Codable, Identifiable, Hashable {
    var id = UUID()
    var started = Date()
    var updated = Date()
    var agent: String
    var app: String?
    /// 首次触发对话的应用。续聊不重新取前台应用，不保存图标或应用路径。
    var bundleID: String? = nil
    /// 提问时附带的场景（应用、窗口、选中的文字……）与输入框内容
    var scene: String?
    var fieldText: String?
    var turns: [ConversationTurn] = []
    /// 卡片上做过的事（键「第几轮/卡片 id」，见 AgentCard.cardStateRecords）：重新打开时放回去
    var cardStates: [String: AICardStateRecord]? = nil
    /// 这次对话在哪个后端的哪个会话里（后端的 rawValue + 它那边的会话 id）：重新打开时凭它接回原来的会话；旧记录没有
    var backend: String? = nil
    var sessionId: String? = nil
    /// 列表里左边画哪个应用的图标：首次触发这份对话时所在的应用。在桌面上触发的不算应用（返回 nil：画默认的对话图标）
    var iconBundleID: String? { RecordOrigin.iconBundleID(originBundleID, scene: scene) }

    /// 星标（什么时候标的）：关掉以后还能在概览、菜单栏、任务面板里找回来接着聊；不受容量上限清理。只管找回，不改卡片在屏幕上的规矩
    var starred: Date? = nil

    var title: String { turns.first { $0.role == .user }?.text ?? "对话" }

    /// 旧版 AppContext.full 把标识写在首行。只认与 app 一致的固定前缀，避免误取选择文本或网页里的内容。
    var originBundleID: String? {
        if let bundleID, !bundleID.isEmpty { return bundleID }
        guard let app, !app.isEmpty, let scene else { return nil }
        let prefix = "应用：\(app)（"
        guard scene.hasPrefix(prefix) else { return nil }
        let header = scene.dropFirst(prefix.count).prefix { !$0.isNewline }
        guard header.last == "）" else { return nil }
        let value = header.dropLast()
        guard value.wholeMatch(of: #/[a-zA-Z0-9.-]+/#) != nil else { return nil }
        return String(value)
    }

    /// 继续对话时交给新会话的前情（最近的若干轮，太长的回答截断）
    var transcript: String {
        var parts: [String] = []
        if let s = scene { parts.append("【当时的场景】\n\(s)") }
        if let f = fieldText, !f.isEmpty { parts.append("【当时的输入框内容】\n\(f)") }
        for t in turns.suffix(20) {
            let body = t.text.count > 4000 ? String(t.text.prefix(4000)) + "…" : t.text
            parts.append("\(t.role == .user ? "用户" : "你")：\(body)")
        }
        return parts.joined(separator: "\n\n")
    }
}

/// 主线程使用
final class History: ObservableObject {
    static let shared = History(primary: true)

    /// 新的在前
    @Published private(set) var voice: [VoiceRecord] = []
    /// 最近更新的在前
    @Published private(set) var conversations: [ConversationRecord] = []

    static let maxVoice = 3000
    static let maxConversations = 300
    /// 不跟普通对话一起淘汰的记录（按 app 一栏认）：后台整理留下的日报对话——日报的卡片和卡片状态只在这份记录里，
    /// 被每天几十份普通对话挤出 300 条就只剩文档、卡片没了。数量另算（maxKept）。用户手动删除照常能删
    static let keptApps: Set<String> = ["TapKite 后台整理"]
    /// 这类记录最多留几份（超过了清最旧的；对应的日报文档和元信息不动，只是卡片不可用了）
    static let maxKept = 400

    /// 超过上限要清掉的：普通对话超过 maxConversations、留着的那类超过 maxKept，各清各的最旧的（按最后更新）。
    /// 标了星的不清、也不占名额（星标就是要以后找回来接着聊的，自动任务每天几十份不能把它挤掉）；用户手动删除照常能删。
    /// 纯函数（conversations 是最近更新的在前），测试直接调
    static func evictions(_ conversations: [ConversationRecord], max: Int = maxConversations, maxKept: Int = maxKept) -> [UUID] {
        let open = conversations.filter { $0.starred == nil }
        let kept = open.filter { keptApps.contains($0.app ?? "") }
        let normal = open.filter { !keptApps.contains($0.app ?? "") }
        return normal.dropFirst(max).map(\.id) + kept.dropFirst(maxKept).map(\.id)
    }

    /// 旧版每次 AI 手势交给 Agent 都另记一条「AI 手势」，和对话记录重复。载入时整理（纯函数，测试直接调）：
    /// - 那句是某份对话的第一句、时间对得上 → 和对话记录重复，drop；
    /// - 是某份对话后面的一句（接着问进了已有的对话）→ links 记下接进了哪份。
    /// 已经连着对话的、改写之类没交给 Agent 的、对不上的都不动
    static func aiGestureCleanup(_ voice: [VoiceRecord], _ conversations: [ConversationRecord]) -> (drop: Set<UUID>, links: [UUID: UUID]) {
        func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let candidates = voice.filter { $0.kind == .ai && $0.conversation == nil && $0.result.hasPrefix("交给 ") }
        guard !candidates.isEmpty else { return ([], [:]) }
        struct Said { let record: UUID; let first: Bool; let date: Date; let text: String }
        var said: [Said] = []
        for c in conversations {
            var first = true
            for t in c.turns where t.role == .user {
                said.append(Said(record: c.id, first: first, date: t.date, text: norm(t.text)))
                first = false
            }
        }
        // 交给 Agent 之前「新开一个」「接着刚才的」这类话会被去掉、发出去时还可能接上卡片下面的标注：前后缀对上也算
        func same(_ spoken: String, _ turn: String) -> Bool {
            if spoken == turn { return true }
            guard turn.count >= 4 else { return false }
            return spoken.hasSuffix(turn) || spoken.hasPrefix(turn) || turn.hasPrefix(spoken + "\n")
        }
        var drop = Set<UUID>(), links: [UUID: UUID] = [:]
        for v in candidates {
            let text = norm(v.text)
            // 先记这条、后开对话 / 发出去；重开关掉的对话要等接回会话，最多放宽到 5 分钟
            let hit = said.filter { s in
                let gap = s.date.timeIntervalSince(v.date)
                return gap >= -10 && gap <= 300 && same(text, s.text)
            }.min { abs($0.date.timeIntervalSince(v.date)) < abs($1.date.timeIntervalSince(v.date)) }
            guard let hit else { continue }
            if hit.first { drop.insert(v.id) } else { links[v.id] = hit.record }
        }
        return (drop, links)
    }

    /// 某一份对话记录变了（新建、多了一轮、卡片状态、截掉、会话、删掉），userInfo[recordKey] 是那份的 UUID；在主线程上同步发。
    /// 只凭记录显示的地方（设置里的日报页）按它重画：@Published 的 conversations 也会变，但哪一份都发、分不出是谁，页面里不在 SwiftUI 的那一层也接不到
    static let recordChanged = Notification.Name("tapkite.history.recordChanged")
    static let recordKey = "record"

    private let dir: URL?
    private let io = DispatchQueue(label: "tapkite.history", qos: .utility)
    private var pendingVoice: UUID?
    private var names: [UUID: String] = [:]
    private var sessionRevisions: [UUID: UUID] = [:]
    private let files: HistoryFiles?
    private let isPrimary: Bool
    @Published private(set) var storageIssue: String?

    static func historyDirectory(in support: URL) -> URL {
        support.appendingPathComponent("TapKite/History", isDirectory: true)
    }

    /// dir = nil：只在内存里（界面预览用）
    init(dir: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            .map(History.historyDirectory(in:)), primary: Bool = false) {
        self.dir = dir
        self.files = dir.map(HistoryFiles.init)
        self.isPrimary = primary
        load()
    }

    private var enabled: Bool { Settings.shared.keepHistory }

    // MARK: 语音

    func addVoice(_ r: VoiceRecord) {
        guard enabled, !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        voice.insert(r, at: 0)
        if voice.count > Self.maxVoice { voice.removeLast(voice.count - Self.maxVoice) }
        scheduleVoiceSave()
    }

    @discardableResult func deleteVoice(_ ids: Set<UUID>) -> Bool {
        let remaining = voice.filter { !ids.contains($0.id) }
        return remaining.count == voice.count || replaceVoice(remaining)
    }

    /// 接着问进了这份对话的 AI 手势记录
    func followUps(of id: UUID) -> [VoiceRecord] { voice.filter { $0.conversation == id } }

    // MARK: 对话

    /// 开始记一次对话，返回记录 id（不记录时返回 nil）
    func startConversation(agent: String, app: String?, bundleID: String? = nil, scene: String?, fieldText: String?, question: String) -> UUID? {
        guard enabled else { return nil }
        var c = ConversationRecord(agent: agent, app: app, bundleID: bundleID, scene: scene, fieldText: fieldText)
        c.turns.append(ConversationTurn(role: .user, text: question))
        conversations.insert(c, at: 0)
        let ids = Set(Self.evictions(conversations))
        if !ids.isEmpty {
            conversations.filter { ids.contains($0.id) }.forEach(forget)
            conversations.removeAll { ids.contains($0.id) }
            ids.forEach(removeFile)
        }
        save(c)
        return c.id
    }

    func appendTurn(_ id: UUID?, _ turn: ConversationTurn) {
        guard let id, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        var c = conversations.remove(at: i)
        // 末尾是边跑边存的那一段：正式的回答来了就换掉它；来的是用户的话（上次被直接结束、没等到跑完），那一段就此算数
        if let last = c.turns.last, last.role == .assistant, last.partial == true {
            if turn.role == .assistant { c.turns.removeLast() } else { c.turns[c.turns.count - 1].partial = nil }
        }
        c.turns.append(turn)
        c.updated = Date()
        conversations.insert(c, at: 0)   // 最近更新的排到最前
        save(c)
    }

    /// 正在跑的这一段回答边跑边存：末尾已经有一段在存的就换掉，没有就接在后面。不算「更新」（不改排序、不动更新时间：
    /// 接回会话时拿更新时间认这份记录有没有被别处动过）。进程被直接结束时，记录里留着的就是最后存的这一段
    func stageTurn(_ id: UUID?, _ turn: ConversationTurn) {
        guard let id, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        var t = turn
        t.partial = true
        if let last = conversations[i].turns.last, last.role == .assistant, last.partial == true {
            guard last.text != t.text || last.raw != t.raw || last.tools != t.tools else { return }
            t.date = last.date
            conversations[i].turns[conversations[i].turns.count - 1] = t
        } else {
            guard conversations[i].turns.last?.role == .user else { return }
            conversations[i].turns.append(t)
        }
        save(conversations[i])
    }

    /// 旧记录认出插话（见 ConversationRecord.adoptInterjections）：重新打开这份对话之前调一次，改了就存
    @discardableResult
    func adoptInterjections(_ id: UUID, notSaid: (String) -> Bool) -> ConversationRecord? {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return nil }
        if conversations[i].adoptInterjections(notSaid: notSaid) { save(conversations[i]) }
        return conversations[i]
    }

    func conversation(_ id: UUID) -> ConversationRecord? { conversations.first { $0.id == id } }

    /// 标了星的对话（最近更新的在前）
    var starred: [ConversationRecord] { conversations.filter { $0.starred != nil } }

    /// 标星 / 取消星标：只存这个，不算「更新」（不改排序）。记录不在了返回 false
    @discardableResult func setStarred(_ id: UUID, _ on: Bool) -> Bool {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return false }
        guard (conversations[i].starred != nil) != on else { return true }
        conversations[i].starred = on ? Date() : nil
        save(conversations[i])
        return true
    }

    /// 对话记录存在哪个目录（一份一个 <id>.json）：交给 Agent 去翻记录时告诉它在哪；只在内存里的为 nil
    var conversationsDir: URL? {
        guard let files, io.sync(execute: { files.validConversationFolder() }) else { return nil }
        return convDir
    }
    /// 一份对话记录的文件
    func recordURL(_ id: UUID) -> URL? {
        let file = fileName(id)
        guard let files, conversation(id) != nil, io.sync(execute: { files.valid(file) }) else { return nil }
        return convDir?.appendingPathComponent(file)
    }

    private func fileName(_ id: UUID) -> String { names[id] ?? "\(id.uuidString).json" }

    /// 卡片上做过的事变了：只存这个，不算「更新」（不改排序）
    func setCardStates(_ id: UUID?, _ states: [String: AICardStateRecord]) {
        guard let id, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        let v = states.isEmpty ? nil : states
        guard conversations[i].cardStates != v else { return }
        conversations[i].cardStates = v
        save(conversations[i])
    }

    /// 删掉第 userIndex 句用户的话（从 0 数）和它之后的所有轮次（用户改了那一句）
    func truncateConversation(_ id: UUID?, fromUserTurn userIndex: Int) {
        guard let id, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        var c = conversations[i]
        let users = c.turns.indices.filter { c.turns[$0].role == .user }
        guard users.indices.contains(userIndex) else { return }
        c.turns.removeSubrange(users[userIndex]...)
        c.updated = Date()
        conversations[i] = c
        save(c)
    }

    @discardableResult func deleteConversation(_ id: UUID) -> Bool {
        guard let entry = conversation(id) else { return true }
        if let files {
            let name = fileName(id)
            let failure = io.sync { files.persist(name, pending: false) { try files.remove(name) } }
            if let failure { storageIssue = failure.message; return false }
        }
        conversations.removeAll { $0.id == id }
        names[id] = nil
        sessionRevisions[id] = nil
        changed(id)
        forget(entry)
        // 接着问进这份对话的那几句（带着当时的场景）跟着一起删：删对话的人不会想留着里面的话
        let linked = Set(followUps(of: id).map(\.id))
        if !linked.isEmpty { deleteVoice(linked) }
        return true
    }

    private func changed(_ id: UUID) {
        NotificationCenter.default.post(name: Self.recordChanged, object: self, userInfo: [Self.recordKey: id])
    }

    /// 记录没了：它在后端那边留着的会话也该删（后端名、会话 id；App 启动时接上）
    var onForgetSession: ((String, String) -> Void)?
    private func forget(_ c: ConversationRecord) {
        if let b = c.backend, let s = c.sessionId { onForgetSession?(b, s) }
    }

    /// 主线程上的会话版本独立于卡片展开、已读等状态。即使先切到别的会话再切回也不能复用旧回调。
    struct SessionVersion: Equatable {
        let record: UUID
        let backend: String?
        let session: String?
        fileprivate let revision: UUID?
    }

    func sessionVersion(_ id: UUID) -> SessionVersion? {
        guard let entry = conversation(id) else { return nil }
        return SessionVersion(record: id, backend: entry.backend, session: entry.sessionId, revision: sessionRevisions[id])
    }

    /// 只有备用会话首次收到前情后才改绑定。核对打开时的旧绑定、发出时的对话版本和磁盘版本。
    /// 外部写入或删除冲突时保留内存里的原绑定，已读和卡片状态沿用最新版。
    func replaceSession(ifCurrent version: SessionVersion, updated: Date, backend: String, sessionId: String) -> Bool {
        guard !sessionId.isEmpty, version == sessionVersion(version.record),
              let i = conversations.firstIndex(where: { $0.id == version.record }), conversations[i].updated == updated else { return false }
        var entry = conversations[i]
        entry.backend = backend
        entry.sessionId = sessionId
        if let files {
            let file = fileName(entry.id)
            let problem = io.sync {
                files.persist(file, pending: false) {
                    try files.replace(file, data: Self.encoder.encode(entry), durable: true)
                }
            }
            if let problem { storageIssue = problem.message; return false }
        }
        sessionRevisions[entry.id] = UUID()
        conversations[i] = entry
        changed(entry.id)
        return true
    }

    /// 首次新建会话时记录它的服务和 ID。
    func setSession(_ id: UUID?, backend: String, sessionId: String) {
        guard let id, let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        guard conversations[i].backend != backend || conversations[i].sessionId != sessionId else { return }
        var entry = conversations[i]
        entry.backend = backend
        entry.sessionId = sessionId
        sessionRevisions[id] = UUID()
        conversations[i] = entry
        save(entry)
    }

    @discardableResult func clearVoice() -> Bool {
        voice.isEmpty || replaceVoice([])
    }

    /// 界面预览用的示例（只放内存）
    func loadSamples() {
        let now = Date()
        func ago(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }
        voice = [
            VoiceRecord(date: ago(2), kind: .dictation, text: "明天下午三点开会，记得带上周的数据", app: "微信", bundleID: "com.tencent.xinWeChat", result: "已输入", ok: true),
            VoiceRecord(date: ago(5), kind: .ai, text: "这段报错是什么意思", app: "OpenCove", bundleID: nil, result: "交给 Agent 回答", ok: true),
            VoiceRecord(date: ago(9), kind: .command, text: "靠左", app: "Safari 浏览器", bundleID: "com.apple.Safari", result: "已靠左", ok: true),
            VoiceRecord(date: ago(30), kind: .dictation, text: "把明天改成后天", app: "备忘录", bundleID: "com.apple.Notes", result: "已替换", ok: true),
            VoiceRecord(date: ago(64), kind: .command, text: "打开网易云", app: nil, bundleID: nil, result: "没听懂：打开网易云", ok: false),
            VoiceRecord(date: ago(60 * 26), kind: .ai, text: "改得礼貌一点", app: "飞书", bundleID: nil, result: "已改写", ok: true),
        ]
        var c = ConversationRecord(started: ago(5), updated: ago(3), agent: "Claude Code", app: "OpenCove",
                                   scene: "应用：OpenCove\n窗口：tapkite — 终端\n【终端画面上的内容】\nerror: cannot find 'Log' in scope", fieldText: nil)
        c.turns = [
            ConversationTurn(role: .user, text: "这段报错是什么意思", date: ago(5)),
            ConversationTurn(role: .assistant, text: "**结论：单独编译这个文件时找不到 `Log`。**\n\n`Log` 定义在 Core.swift 里，编辑器只分析了当前文件才会报这个错；用 build.sh 一起编译就没问题。\n\n- 实际构建：`./build.sh`\n- 编辑器提示可以忽略", date: ago(4), tools: ["读取 Core.swift", "搜索 Log 定义"]),
            ConversationTurn(role: .user, text: "那怎么让编辑器不报错", date: ago(4)),
            ConversationTurn(role: .assistant, text: "给项目生成一个 Package.swift，或者在编辑器里打开整个目录即可。", date: ago(3)),
        ]
        var d = ConversationRecord(started: ago(60 * 25), updated: ago(60 * 25), agent: "Claude Code", app: "Safari 浏览器", bundleID: "com.apple.Safari", scene: nil, fieldText: nil)
        d.turns = [
            ConversationTurn(role: .user, text: "帮我总结一下这个网页", date: ago(60 * 25)),
            ConversationTurn(role: .assistant, text: "", date: ago(60 * 25), tools: ["截取窗口"], error: "截图失败：没有屏幕录制权限"),
        ]
        conversations = [c, d]
    }

    // MARK: 存取

    private var convDir: URL? { dir?.appendingPathComponent("conversations", isDirectory: true) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func load() {
        guard let files else { return }
        voice = files.load("voice.json") { try Self.decoder.decode([VoiceRecord].self, from: $0) } ?? []
        conversations = files.conversationNames().sorted().compactMap { name -> ConversationRecord? in
            guard let id = UUID(uuidString: String(name.dropLast(5))), names[id] == nil else { return nil }
            return files.load(name) { data in
                let record = try Self.decoder.decode(ConversationRecord.self, from: data)
                guard record.id == id else { throw HistoryFiles.Failure.changed }
                names[id] = name
                return record
            }
        }.sorted { $0.updated > $1.updated }
        let cleanup = Self.aiGestureCleanup(voice, conversations)
        if !cleanup.drop.isEmpty || !cleanup.links.isEmpty {
            voice = voice.compactMap { v in
                if cleanup.drop.contains(v.id) { return nil }
                var v = v
                if let c = cleanup.links[v.id] { v.conversation = c }
                return v
            }
            Log.info("记录：清掉 \(cleanup.drop.count) 条和对话重复的 AI 手势，\(cleanup.links.count) 条接着问的连上对话")
            enqueue(voice, file: "voice.json")
        }
        if isPrimary, UserDefaults.standard.bool(forKey: Self.flushFailureKey) {
            storageIssue = "上次退出时有记录未能确认保存，请核对最近的内容。"
        }
    }

    private static let flushFailureKey = "historyLastFlushUnconfirmed"

    func dismissStorageIssue() {
        storageIssue = nil
        if isPrimary { UserDefaults.standard.removeObject(forKey: Self.flushFailureKey) }
    }

    private func scheduleVoiceSave() {
        guard files != nil, pendingVoice == nil else { return }
        let token = UUID()
        pendingVoice = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.pendingVoice == token else { return }
            self.pendingVoice = nil
            self.enqueue(self.voice, file: "voice.json")
        }
    }

    private func replaceVoice(_ updated: [VoiceRecord]) -> Bool {
        if let files {
            let failure = io.sync {
                files.persist("voice.json", pending: false) {
                    try files.replace("voice.json", data: Self.encoder.encode(updated), durable: true)
                }
            }
            if let failure { storageIssue = failure.message; return false }
        }
        // 主线程从快照到发布之间不会插入其它增量。已在 io 的写入先结束，未触发的整批已包含在 updated。
        pendingVoice = nil
        voice = updated
        return true
    }

    private func enqueue<T: Encodable>(_ value: T, file: String) {
        guard let files else { return }
        io.async { [weak self] in
            let error = files.persist(file, pending: true) {
                try files.replace(file, data: Self.encoder.encode(value), durable: false)
            }
            if let error { DispatchQueue.main.async { [weak self] in self?.storageIssue = error.message } }
        }
    }

    /// 不等待模型、网络或第三方进程。普通系统退出至多等两秒，异常留给再次打开记录页时说明。
    @discardableResult func flush(timeout: TimeInterval = 2) -> Bool {
        guard let files else { return true }
        if pendingVoice != nil {
            pendingVoice = nil
            enqueue(voice, file: "voice.json")
        }
        let result = DispatchSemaphore(value: 0)
        let completed = DispatchGroup()
        completed.enter()
        io.async {
            if files.unsaved.isEmpty { result.signal() }
            completed.leave()
        }
        let ok = completed.wait(timeout: .now() + timeout) == .success && result.wait(timeout: .now()) == .success
        if !ok {
            if isPrimary { UserDefaults.standard.set(true, forKey: Self.flushFailureKey) }
            Log.info("退出时未能确认所有本机记录已保存")
        }
        return ok
    }

    private func save(_ c: ConversationRecord) {
        enqueue(c, file: fileName(c.id))
        changed(c.id)
    }

    /// 只用于容量上限自动淘汰。明确的用户删除走上面的同步检查。
    private func removeFile(_ id: UUID) {
        sessionRevisions[id] = nil
        changed(id)
        guard let files else { return }
        let name = fileName(id)
        names[id] = nil
        io.async { [weak self] in
            if let error = files.persist(name, pending: true, { try files.remove(name) }) {
                DispatchQueue.main.async { [weak self] in self?.storageIssue = error.message }
            }
        }
    }
}

// 每个 History 一份，由它的串行 io 队列独占。显式删除、去抖的语音写入、
// 对话自动保存都会校验上次读到/写到的那个文件，不覆盖被外部替换的版本。
private final class HistoryFiles {
    enum Failure: Error {
        case changed, io, uncertain
        var message: String {
            switch self {
            case .changed: return "记录文件已被改动或移走。操作已停止，请重新打开 TapKite 核对。"
            case .io: return "本机记录没有保存成功。请检查磁盘空间和目录权限后重试。"
            case .uncertain: return "无法确认本机记录的保存结果，请重新打开 TapKite 核对。"
            }
        }
    }
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanos: Int
        init(_ s: stat) throws {
            guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1 else { throw Failure.changed }
            device = s.st_dev; inode = s.st_ino; size = s.st_size
            seconds = s.st_mtimespec.tv_sec; nanos = s.st_mtimespec.tv_nsec
        }
    }
    private struct Version: Equatable {
        let info: Identity
        let digest: SHA256.Digest
    }
    private let root: URL
    private var versions: [String: Version] = [:]
    private var folders: [String: (dev_t, ino_t)] = [:]
    private(set) var unsaved = Set<String>()
    private let folderFlags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC
    init(root: URL) { self.root = root.standardizedFileURL }

    /// Application Support 以下的应用目录、History、conversations 都逐级打开。
    private func withFolder<T>(_ file: String, create: Bool, _ body: (Int32) throws -> T) throws -> T {
        guard !file.isEmpty, !file.contains("/"), !file.utf8.contains(0), file != ".", file != ".." else { throw Failure.changed }
        let parent = root.deletingLastPathComponent()
        let base = parent.deletingLastPathComponent().resolvingSymlinksInPath()
        if create { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        var fd = Darwin.open(base.path, folderFlags)
        guard fd >= 0 else { throw Failure.io }
        defer { Darwin.close(fd) }
        let components = [parent.lastPathComponent, root.lastPathComponent] + (file == "voice.json" ? [] : ["conversations"])
        for child in components {
            guard !child.isEmpty, !child.contains("/"), child != ".", child != ".." else { throw Failure.changed }
            if create, mkdirat(fd, child, 0o700) != 0, errno != EEXIST { throw Failure.io }
            let next = openat(fd, child, folderFlags)
            guard next >= 0 else { throw Failure.changed }
            Darwin.close(fd)
            fd = next
        }
        var folder = stat()
        let type = file == "voice.json" ? "history" : "conversations"
        guard fstat(fd, &folder) == 0 else { throw Failure.io }
        let identity = (folder.st_dev, folder.st_ino)
        if let known = folders[type], identity != known { throw Failure.changed }
        folders[type] = identity
        return try body(fd)
    }

    func valid(_ file: String) -> Bool {
        guard let expected = versions[file], !unsaved.contains(file) else { return false }
        return (try? withFolder(file, create: false) { try snapshot($0, file)?.version == expected }) == true
    }

    func validConversationFolder() -> Bool {
        (try? withFolder("conversations", create: false) { _ in true }) == true
    }

    func conversationNames() -> [String] {
        (try? withFolder("conversations", create: false) { fd in
            let copy = dup(fd)
            guard copy >= 0 else { throw Failure.io }
            guard let stream = fdopendir(copy) else { Darwin.close(copy); throw Failure.io }
            defer { closedir(stream) }
            var names: [String] = []
            while let ptr = readdir(stream) {
                let name = withUnsafePointer(to: &ptr.pointee.d_name) {
                    String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }
                if name.hasSuffix(".json") { names.append(name) }
            }
            return names
        }) ?? []
    }

    private func identity(_ folder: Int32, _ file: String) throws -> Identity? {
        var s = stat()
        if fstatat(folder, file, &s, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw Failure.io
        }
        return try Identity(s)
    }

    private func snapshot(_ folder: Int32, _ file: String) throws -> (data: Data, version: Version)? {
        guard let original = try identity(folder, file) else { return nil }
        let fd = openat(folder, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.io }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, try Identity(s) == original else { throw Failure.changed }
        let data = try handle.readToEnd() ?? Data()
        guard data.count == original.size, try identity(folder, file) == original else { throw Failure.changed }
        return (data, Version(info: original, digest: SHA256.hash(data: data)))
    }

    func load<T>(_ file: String, decode: (Data) throws -> T) -> T? {
        try? withFolder(file, create: false) { folder -> T? in
            guard let item = try snapshot(folder, file) else { return nil }
            let value = try decode(item.data)
            versions[file] = item.version
            return value
        }
    }

    /// 同目录的临时文件，只有我们自己以 O_EXCL 建立的那一份可以在失败时清理。
    /// 新文件不覆盖同名外来记录。已提交但无法验证的结果单独提示，不声称删除成功。
    func replace(_ file: String, data: Data, durable: Bool) throws {
        try withFolder(file, create: true) { folder in
            let old = versions[file]
            guard try snapshot(folder, file)?.version == old else { throw Failure.changed }
            let tmp = ".tapkite-\(UUID().uuidString).tmp"
            let fd = openat(folder, tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw Failure.io }
            let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var committed = false
            defer {
                try? out.close()
                if !committed { unlinkat(folder, tmp, 0) }
            }
            try out.write(contentsOf: data)
            if durable, fsync(fd) != 0 { throw Failure.io }
            var s = stat()
            guard fstat(fd, &s) == 0 else { throw Failure.io }
            let fresh = try Identity(s)
            guard fresh.size == data.count, try identity(folder, tmp) == fresh,
                  try identity(folder, file) == old?.info else { throw Failure.changed }
            let flags = old == nil ? UInt32(RENAME_EXCL) : 0
            guard renameatx_np(folder, tmp, folder, file, flags) == 0 else { throw Failure.io }
            committed = true
            guard !durable || fsync(folder) == 0,
                  let check = try? identity(folder, file), check == fresh else { throw Failure.uncertain }
            let version = Version(info: fresh, digest: SHA256.hash(data: data))
            if durable, (try? snapshot(folder, file))?.version != version { throw Failure.uncertain }
            versions[file] = version
        }
    }

    func remove(_ file: String) throws {
        try withFolder(file, create: false) { folder in
            guard let old = versions[file], try snapshot(folder, file)?.version == old,
                  try identity(folder, file) == old.info else { throw Failure.changed }
            guard unlinkat(folder, file, 0) == 0 else { throw Failure.io }
            var s = stat()
            guard fsync(folder) == 0, fstatat(folder, file, &s, AT_SYMLINK_NOFOLLOW) == -1,
                  errno == ENOENT else { throw Failure.uncertain }
            versions[file] = nil
        }
    }

    func persist(_ file: String, pending: Bool, _ operation: () throws -> Void) -> Failure? {
        do {
            try operation()
            unsaved.remove(file)
            return nil
        } catch {
            if pending { unsaved.insert(file) }
            let problem = error as? Failure ?? .io
            Log.info("记录未写入：\(problem.message)")
            return problem
        }
    }
}
