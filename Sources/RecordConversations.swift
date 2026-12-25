// RecordConversations.swift — 「只凭一份对话记录显示」的地方（设置里的日报 / 周报、整理记录）让那份对话在后台接着办事的约定
//
// 对话始终「住」在右上角那一套里（胶囊架上的一个圆点，做完 / 要你拍板时照现有规矩展开）；设置页只是同一份记录的另一个观看处：
// - 在页面里点了要交回 Agent 的按钮、或在页面底部接着问一句 → send：在后台接回这份记录原来的会话，把这句话发过去；
//   这份对话一开始办就以圆点出现在右上角（从 from 那块飞过去，沿用手边的卡收到右上角的那套动效），不弹出来；
// - 页面就地显示「正在办：哪一步」（activity），这一轮结束后对话记录更新了，页面按记录重画；
// - 中途要确认权限、要拍板的，照旧由右上角的圆点变琥珀、展开成真正的卡片，页面不用自己实现这些。
//
// 这个文件只有约定，不引用胶囊架、Coordinator 和页面：实现的一方在启动时把 driver 设上，显示的一方只认这里的类型。
// 没设 driver（测试、还没接上时）= 没人接：页面上这类按钮照旧是灰的，写「到对话里继续」。
import AppKit

/// 要发给那份对话的东西
enum RecordSend {
    /// 点了卡片上交回 Agent 的按钮（够拼出【卡片操作】那句隐藏消息）
    case action(AICardAgentRequest)
    /// 用户在页面里接着问的一句话
    case text(String)
    /// 输入框里的追问。排队接回会话时继续保留原稿，接通后才尝试提交一次。
    case draft(RecordDraft)

    var pendingDraft: RecordDraft? {
        if case .draft(let request) = self { return request }
        return nil
    }
}

/// 自动任务发回这份对话的一轮（去向是「发回建它的那份对话」的任务，UnattendedRun.originEvent）：不是用户说的。
/// 这份对话空着就作为新的一轮发；正在跑一轮时 interject = 插话（随它的下一步带进去，不中断；后端不支持插话的照样等），
/// 否则排着等它这一轮做完；没开着就照记录重开、接回会话后发
struct RecordEvent: Equatable {
    /// 对话里看得见的那一行（「自动任务有新情况：…」；记录里是一句「用户的话」，AICardReplay.notSaidByUser 按开头认）
    var question: String
    /// 发给 Agent 的全文
    var prompt: String
    var interject: Bool
}

enum RecordEventResult: Equatable {
    /// 作为新的一轮发了
    case round
    /// 插话发了
    case interjected
    /// 排着：那份对话正在跑一轮（或还在接回会话），空下来就发
    case queued
    /// 照记录重开了，接回会话后发
    case reopened
    /// 发不了，附一句原因
    case refused(String)
}

/// 发起处在屏幕上的样子：飞到右上角的动效从这里出发。rect 是屏幕坐标（CG：主屏左上角原点，y 向下），image 是那一块的截图（没有就只飞一个圆点）
struct RecordSendOrigin {
    var rect: CGRect
    var image: NSImage?
}

enum RecordSendResult: Equatable {
    /// 接了：已经在后台开始办，右上角有它的圆点
    case accepted
    /// 没接，附一句能给用户看的原因（「那份对话的记录已经不在了」「这份对话正在办上一件事」…）
    case refused(String)
}

/// 主线程使用。每次按发送键生成独立请求。即使改回同一段文字，旧回调也不能提交新稿。
final class RecordDraft {
    let record: UUID
    let original: String
    private let deadline: DispatchTime
    private var completion: ((RecordDraft, RecordSendResult) -> Void)?
    private static let expired = "连接超时，请重试"

    init(record: UUID, original: String, timeout: TimeInterval,
         completion: @escaping (RecordDraft, RecordSendResult) -> Void) {
        self.record = record
        self.original = original
        self.completion = completion
        deadline = .now() + timeout
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in self?.cancel(Self.expired) }
    }

    func cancel(_ reason: String) {
        let done = completion
        completion = nil
        done?(self, .refused(reason))
    }

    /// 在真正调用已连接会话的发送入口之前核销请求。先核销再发送，挡住同步通知导致的重入。
    @discardableResult
    func deliver(to id: UUID, send: (String) -> Bool) -> RecordSendResult {
        guard let done = completion else { return .refused("这次追问已结束") }
        completion = nil
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let result: RecordSendResult
        if id != record || text.isEmpty { result = .refused("对话或草稿已改变") }
        else if DispatchTime.now() >= deadline { result = .refused(Self.expired) }
        else { result = send(text) ? .accepted : .refused("未能接回对话，请重试") }
        done(self, result)
        return result
    }
}

/// 一份记录对应的对话现在的情况
struct RecordActivity: Equatable {
    /// 有一轮正在跑
    var running: Bool
    /// 当前这一步的一句话（和圆点展开成胶囊时写的那句一样）；nil = 只知道在跑
    var step: String?
    /// 在等用户（要确认权限、要拍板）：页面上提示「到右上角看一眼」
    var needsUser: Bool
}

protocol RecordConversationDriving: AnyObject {
    /// 在后台接回 record 这份记录的会话，把 send 发过去。主线程调用
    func send(_ send: RecordSend, to record: UUID, from origin: RecordSendOrigin?) -> RecordSendResult
    /// 这份记录对应的对话现在的情况；nil = 没有开着的对话（没在办任何事）
    func activity(of record: UUID) -> RecordActivity?
    /// 把这份记录的对话拿到手边（页面上「到对话里继续」「去右上角看」用）
    func reveal(_ record: UUID)
}

enum RecordConversations {
    /// 实现的一方（Coordinator 那边）启动时设上；nil = 没人接
    static weak var driver: RecordConversationDriving?
    /// 某份记录对应的对话的情况变了（开始跑、换了一步、停下、要你确认）。userInfo[recordKey] 是那份记录的 UUID；主线程上发
    static let activityChanged = Notification.Name("tapkite.record.activityChanged")
    static let recordKey = "record"
}
