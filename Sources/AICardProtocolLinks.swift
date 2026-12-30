// AICardProtocolLinks.swift — TapKite 自己的 tapkite:// 地址：写出来、认回去（没有状态）
import Foundation

extension AICardProtocol {
    /// 「打开那份对话」：do: open 的按钮写这个地址，TapKite 不交给系统去开，而是把那份对话拿到手边（和菜单栏「最近对话」同一个入口）。
    /// 后台整理的汇报卡上「去拍板」「接着聊」「打开对话」、日报里每件的对话入口都是它：只打开、什么都不发。走 open 而不是另加一种按钮：
    /// open 本来就是 TapKite 直接做、不交回 Agent，正合适；卡片外壳认出 tapkite:// 交给 AICardLinks，main.swift 在那里登记了这几种地址怎么办
    static func conversationLink(_ id: UUID) -> String { "tapkite://conversation/" + id.uuidString }

    /// tapkite://conversation/<对话 id> → 对话 id；别的地址 nil（协议、host 不分大小写，末尾多个 / 也认）
    static func conversationID(fromLink raw: String?) -> UUID? { linkID(raw, host: "conversation") }

    /// 「接着办」：汇报卡上助手自己能往下做的那几件（上次被停掉、出错断了、交回没成功）。和 conversation 不同，这是第一个会让 Agent 动起来的
    /// tapkite:// 动作：main.swift 认出来，在后台接回那份对话原来的会话、发一句 TapKite 拼好的话（RecordConversations.driver），对话以圆点出现在右上角。
    /// 只在用户点的时候发生（后台整理那一轮不写卡片、也不点卡片）
    static func resumeLink(_ id: UUID) -> String { "tapkite://resume/" + id.uuidString }

    /// tapkite://resume/<对话 id> → 对话 id；别的地址 nil（规矩和 conversationID 一样，两种地址互不认错）
    static func resumeID(fromLink raw: String?) -> UUID? { linkID(raw, host: "resume") }

    /// 「不用了」：汇报卡上每件没收尾的事除了「接着办」还有这个，用户说这件不用再提醒。照「接着办」的路子走 do: open，
    /// main.swift 认出来交给 MemoryDream.dismiss 记下（记在整理状态里，不进记忆的 git）；那份对话之后有了新进展会再列出来
    static func dismissLink(_ id: UUID) -> String { "tapkite://dismiss/" + id.uuidString }

    /// tapkite://dismiss/<对话 id> → 对话 id；别的地址 nil（规矩和 conversationID 一样）
    static func dismissID(fromLink raw: String?) -> UUID? { linkID(raw, host: "dismiss") }

    /// 「再跑一次」「停用这条任务」：自动任务两次没跑成、Agent 也没修好时那张汇报卡上的两个按钮（TaskNotice.taskReportCard）。
    /// 照「接着办」的路子走 do: open，main.swift 认出来交给 TaskScheduler.handleCardLink，TapKite 直接做，不经 Agent
    static func taskRunLink(_ id: UUID) -> String { "tapkite://task-run/" + id.uuidString }
    static func taskRunID(fromLink raw: String?) -> UUID? { linkID(raw, host: "task-run") }
    static func taskDisableLink(_ id: UUID) -> String { "tapkite://task-disable/" + id.uuidString }
    static func taskDisableID(fromLink raw: String?) -> UUID? { linkID(raw, host: "task-disable") }

    private static func linkID(_ raw: String?, host: String) -> UUID? {
        guard let p = linkPart(raw, host: host) else { return nil }
        return UUID(uuidString: p.0)
    }

    /// tapkite://<host>/<第一段>#<锚> → (第一段, 锚)；协议、host 不分大小写，末尾多个 / 也认
    private static func linkPart(_ raw: String?, host: String) -> (String, String?)? {
        // 路径只能有一段（解码后的 %2F 也算分隔：tapkite://matter/a%2Fb 不认）
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), let u = URL(string: t),
              AICardLinks.acceptsScheme(u.scheme), u.host?.lowercased() == host else { return nil }
        let segs = u.path.split(separator: "/")
        guard segs.count == 1, let first = segs.first else { return nil }
        return (String(first), u.fragment.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// 「打开日报 / 周报」：日报卡上的按钮写 tapkite://daily/<名字>（2026-12-08，同一天第二份 2026-12-08-2）、tapkite://weekly/<名字>（2026-W49），
    /// 后面可以带 #锚 跳到那一段（「还有 N 件」→ #pending）。照「接着办」的路子走 do: open，main.swift 认出来把文档画成网页打开
    static func dailyLink(_ name: String, section: String? = nil) -> String { "tapkite://daily/" + name + (section.map { "#" + $0 } ?? "") }
    static func weeklyLink(_ name: String) -> String { "tapkite://weekly/" + name }

    /// tapkite://daily/… 或 tapkite://weekly/… → 哪一种（"daily" / "weekly"）、名字、锚；名字不像日报 / 周报的不认
    static func reportLink(fromLink raw: String?) -> (kind: String, name: String, section: String?)? {
        if let p = linkPart(raw, host: "daily"), p.0.wholeMatch(of: #/\d{4}-\d{2}-\d{2}(-\d{1,3})?/#) != nil { return ("daily", p.0, p.1) }
        if let p = linkPart(raw, host: "weekly"), p.0.wholeMatch(of: #/\d{4}-W\d{2}/#) != nil { return ("weekly", p.0, p.1) }
        return nil
    }

    /// 「看这件」：日报卡上一件事项的按钮写 tapkite://matter/<事项 id>（~/tapkite/matters/<id>.md 的文件名），main.swift 认出来打开那件事项
    static func matterLink(_ id: String) -> String { "tapkite://matter/" + id }

    /// 「看这条记忆」：日报「记忆的改动」那张卡上每一行，tapkite://memory/<记忆文件名>（候选写 cand:<名字>，百分号编码）。
    /// main.swift 认出来打开设置的记忆页、选中这一条（MemoryPageNavigator）；纯导航
    static func memoryLink(_ key: String) -> String {
        "tapkite://memory/" + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? key)
    }

    /// tapkite://memory/<键> → 键（记忆文件名「reply-style.md」或「cand:名字」）；别的不认
    static func memoryKey(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "memory"), !p.0.isEmpty, !p.0.contains("..") else { return nil }
        return p.0.removingPercentEncoding ?? p.0
    }

    /// tapkite://matter/<事项 id> → 事项 id（小写字母、数字、连字符；别的不认）
    static func matterID(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "matter"), p.0.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,59}/#) != nil else { return nil }
        return p.0
    }

    /// 「接着聊这件」：日报 / 周报卡上一件事项的按钮写 tapkite://matter-chat/<事项 id>，main.swift 认出来开一个新的对话，
    /// 第一句由 TapKite 拼好（这件事的四段、现在到哪、下一步、事项文件在哪，见 MatterChat）。和「看这件」分开两种地址：一个打开文件看，一个接着办
    static func matterChatLink(_ id: String) -> String { "tapkite://matter-chat/" + id }

    /// tapkite://matter-chat/<事项 id> → 事项 id（规矩和 matterID 一样；tapkite://matter/… 不会被认成这个）
    static func matterChatID(fromLink raw: String?) -> String? {
        guard let p = linkPart(raw, host: "matter-chat"), p.0.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,59}/#) != nil else { return nil }
        return p.0
    }

    // MARK: TapKite 自己给的撤销地址

    /// 「不用了」点错了的撤销：tapkite://undismiss/<对话 id>。不写在 Agent 的卡上 ——「不用了」办成以后由 main.swift 作为撤销地址交给卡片
    /// （AICardLinkOutcome.done 的 undo），用户点那一行的「撤销」时再交回 main.swift，去掉 MemoryDream 里这件的「不再提醒」
    static func undismissLink(_ id: UUID) -> String { "tapkite://undismiss/" + id.uuidString }
    static func undismissID(fromLink raw: String?) -> UUID? { linkID(raw, host: "undismiss") }
}
