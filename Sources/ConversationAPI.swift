import CoreGraphics
import Foundation

/// 对话给别的功能用的公开接口。实现是 Coordinator，启动时由 AppWiring 接上
protocol ConversationHost: AnyObject {
    /// 没在听、没在处理手势
    var isIdle: Bool { get }
    /// 开一份新对话问这句
    func askAgent(_ q: String)
    /// 把这份对话打开拿到手边
    func openConversation(_ id: UUID)
    /// 照记录接着这份对话
    func resumeConversation(_ id: UUID)
}

enum Conversations {
    static weak var host: ConversationHost?

    static var isIdle: Bool { connected?.isIdle ?? true }
    static func ask(_ q: String) { connected?.askAgent(q) }
    static func open(_ id: UUID) { connected?.openConversation(id) }
    static func resume(_ id: UUID) { connected?.resumeConversation(id) }

    private static var connected: ConversationHost? {
        if host == nil { Log.info("对话还没接上（AppWiring.connect 没有跑）") }
        return host
    }
}

// MARK: - 交给 Agent 的一问

/// 这一问交给哪个 AI 服务。别的功能只拿来比对、显示名字、原样交回
typealias AIService = RewriteAgent

/// 手指下截下来的图：文件路径；isImage = 界面标明是图片（否则只是这块地方没有文字）
struct AskShot {
    let path: String
    let isImage: Bool
}

/// 一问是在哪说的：长按处的应用、窗口、选中的文字、手指按住的内容。
/// 真的那个是语音那边取的 AppContext（AppWiring 接上），对话这边只读
protocol AskScene {
    var app: String { get }
    var bundleID: String? { get }
    var windowTitle: String? { get }
    var windowID: CGWindowID? { get }
    var pageTitle: String? { get }
    var url: String? { get }
    var selection: String? { get }
    var fingerOnSelection: Bool? { get }
    var pointed: String? { get }
    var before: String? { get }
    var after: String? { get }
    var links: [String] { get }
    var terminal: String? { get }
    var shot: AskShot? { get }
    /// 给快速判断的简短场景 / 给 Agent 的完整场景 / 日志用
    var brief: String { get }
    var full: String { get }
    var summary: String { get }
}

extension AskScene {
    /// 画成小标签、预览要的
    var facts: ComposerSceneFacts { AskPrompt.facts(self) }
}

/// 发起时手指下的输入框（草稿插回这里）。真的那个是语音那边的 TextFocus
protocol AskField {
    var appName: String { get }
    var bundleID: String? { get }
    var frame: CGRect { get }
}

/// 一次长按交给 Agent 的：说的话（去掉了「新开一个」这类路由用语）、输入框内容、场景、长按的位置
struct AgentAsk {
    let question: String
    let context: String?
    let scene: AskScene?
    let anchor: CGPoint
    let agent: AIService
    /// 长按落在可编辑的输入框上：那个输入框（草稿插回去）
    var origin: AskField? = nil
    /// AI 手势说的原话（去掉「新开一个」之类之前）；接着问进已有对话时记进语音记录。nil = 不是 AI 手势来的
    var spoken: String? = nil
    /// 接着问记下的那条 AI 手势记录（「改成新对话」时删掉）
    var record: UUID? = nil
    /// 字条上另外带的东西
    var carry = AskCarry()

    /// 再带上几处、几个附件（接在已有的后面；没有当前场景时第一处顶上）
    func adding(scenes: [AskScene], files: [String]) -> AgentAsk {
        var more = scenes
        let first = scene ?? (more.isEmpty ? nil : more.removeFirst())
        var out = AgentAsk(question: question, context: context, scene: first, anchor: anchor, agent: agent, origin: origin,
                           spoken: spoken, record: record, carry: carry)
        out.carry.extras += more
        out.carry.files += files.filter { !carry.files.contains($0) }
        return out
    }
}

/// 字条发出的一问除了第一处场景还带着的：另外指的几处、贴进来 / 截下来的图和文件
struct AskCarry {
    var extras: [AskScene] = []
    var files: [String] = []
}

/// 一问能去哪：现在有哪些对话、哪些正在做、自动此刻会去哪（字条的去向列表用）
struct AskDestinations {
    var candidates: [RouteCandidate] = []
    /// 标了星、现在没开着的对话
    var starred: [RouteCandidate] = []
    var running: Set<String> = []
    var preview: RouteDecision?
    /// 右上角那一排对话从左往右的 id
    var numbered: [String] = []
}

/// 接着问还是新开、交给 Agent
protocol AskDesk: AnyObject {
    /// known：现在就说得出会去哪（否则不给 preview）
    func destinations(_ text: String, scene: AskScene?, field: Bool, extra: Bool) -> AskDestinations
    /// 本地判断去向
    func decide(_ text: String, scene: AskScene?) -> RouteDecision
    /// 按判断的去向发出这一问
    func ask(_ d: RouteDecision, _ a: AgentAsk)
}

/// 卡片上的麦克风（语音追问）
enum FollowUpVoiceEvent {
    /// 点了一下
    case tap
    /// 按住 / 松开
    case hold(Bool)
    /// 按住时滑出 / 滑回取消范围
    case outside(Bool)
    /// 不要了（Esc、滑开松手、卡片关了）
    case cancel
}
