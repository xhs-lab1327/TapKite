// DreamReport.swift — 日报 / 周报：每次后台整理产出一份完整的 Markdown 文档（自足，不看原对话也能懂每件事的前因后果），
// 和一份元信息（日期、类型、对应的对话记录 id、运行明细、统计、一句摘要）；卡片在那一轮的对话记录里（记录是卡片和卡片状态唯一的来源）。
//
// 讲法：先说关键、讲法固定、细节往后放（上一版写全了但太密，读完不知道关键是什么）——
// - 标题下面两三行：要你动手的是哪几件（点名）、今天最大的进展、卡着的；没有的那一项不写（keyLines）。
// - 段落按「要你做什么 → 今天做了什么 → 办完的 / 没动的 / 记忆 / 这一轮整理」排。
// - 「今天做了什么」每件是今天的一段工作（一两次对话），固定讲四样（DreamWorkStory：因为什么 → 做了什么 → 为什么这么做 → 结果和收益），
//   和事项的四段同一个思路、范围是「今天这一段」；按事项分组，不属于事项的归「其它」；每件下面是它的对话入口（一键接着聊）。
//   事项整体的四段不在日报里重复（以前每件事项整段抄一遍，是「密」的来源之一），组头只一行「现在到哪、下一步」，全貌点进事项看。
// - 要你接着办的每件：按钮按对话记录里的事实分成「接着办」（助手自己接着做）/「去拍板」/「接着聊」（DreamNextAction），
//   「点「…」：」那一行说的是那个按钮真会发生的事。
// - 给用户看的文档和卡片里不写内部说法（谁写的、照上次的、按记录的），那些只进元信息的运行明细；需要用户知道的不确定用用户的话说。
// - 对话入口写成 tapkite://conversation/<id> 的 Markdown 链接，看得见的字是「12-07 20:00「那句话的开头」接着聊」，id 不出现在看得见的字里；
//   那份记录渲染时已经不在了的不写链接，只写「那次对话的记录已经不在了」。
//
//   ~/tapkite/daily/2026-12-08.md     日报（同一天又整理了一次：2026-12-08-2.md）
//   ~/tapkite/daily/2026-12-08.json   元信息（ReportMeta）
//   ~/tapkite/weekly/2026-W49.md      周报（按覆盖的那一周的 ISO 周数起名；每周第一次整理成功时出上一周的）
//   ~/tapkite/weekly/2026-W49.json
//
// 文档和卡片都由 TapKite 按同一份数据（DailyReport / WeeklyReport）出：模型只交回判断和措辞（daily.json）、改事项文件，
// 件数、链接、哪件放上卡片、「还有 N 件」都是 TapKite 按实际显示的算——数字和看得到的东西对得上（落盘时 consistency 再对一遍）。
// 这里不依赖 AppKit：设置里之后的日报页从 ReportStore.list() 取清单、load() 取文档和元信息，卡片凭记录 id 去对话记录里取（DreamCards.extract）。
import Foundation

enum ReportKind: String, Codable { case daily, weekly }

/// 要你接着办的一件点了以后会怎样：TapKite 按对话记录里的事实判断（MemoryDream.nextAction），不靠模型。
/// 以前只有一个「接着办」，其实只是把那份对话打开拿到手边、什么都不发，卡上却写「助手从…接着改」，名不副实
enum DreamNextAction: String, Codable, Equatable, CaseIterable {
    /// 助手自己能往下做（上次被中途停掉、出错断了、交回没成功可以重试）：点了在后台接回那份对话原来的会话、发一句 TapKite 拼好的话，真的接着办
    case resume
    /// 要你先做决定（有没拍的板、点了「稍后」还没定的）：助手自己接不下去，打开那份对话、让那张卡在眼前
    case decide
    /// 在等你发话（你说过回头 / 明天再说、助手最后在问你）：打开那份对话
    case chat

    /// 按钮上的字
    var button: String {
        switch self {
        case .resume: return "接着办"
        case .decide: return "去拍板"
        case .chat: return "接着聊"
        }
    }

    /// 「点「接着办」：…」那一行的前半句：点了实际会发生什么（和按钮做的事一致）
    var effect: String {
        switch self {
        case .resume: return "助手回到原来那份对话自己接着做，右上角会出现它的圆点"
        case .decide: return "打开那份对话，那张卡就在眼前，你定了它接着做"
        case .chat: return "打开那份对话，你说一句它就接着"
        }
    }

    /// 文档、卡片上那一行的小标题：「点「接着办」」
    var field: String { "点「\(button)」" }

    /// 那一行的内容：前半句 + 接下来做什么（模型写的下一步；以前写成「回到那份对话，……」的去掉开头那半句，免得说两遍）
    func line(_ next: String) -> String {
        var n = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = n.firstMatch(of: #/^回到[^，。]*那份对话(接着说)?[，,]?\s*/#) { n = String(n[m.range.upperBound...]) }
        return n.isEmpty ? effect : effect + "：" + n
    }
}

/// 一次对话的入口（文档里一个链接、卡片上一个「接着聊」）
struct DreamConvRef: Codable, Equatable {
    var id: UUID
    /// 那份对话开始的时间
    var started: Date
    /// 那份对话第一句的开头（去掉「接着聊这件」的标记）
    var opening: String
    /// 渲染这一份时记录还在；不在了：文档里不写链接、卡片上不放按钮
    var exists: Bool = true
    /// 整理时那份对话最后一次有动静的时间（跨天接着聊的对话，开始在前一天、事情是这一天做的）；以前的日报没有
    var updated: Date? = nil

    /// 看得见的那几个字：「12-07 20:00「接着改博客首页…」」
    var label: String { DreamDates.stamp(started) + "「" + opening + "」" }
}

/// 「今天做了什么」的一件：今天的一段工作（通常是一次对话，也可能是同一件事的两三次），不管属不属于事项都讲。
/// 四样（DreamWorkStory）由模型写、TapKite 校验；漏了的兜底不编：「因为什么」用那次对话你的第一句话，「做了什么」用对话最后的结论，
/// 另外两样漏了就是 nil（不显示那一行，运行明细里记一笔）
struct DreamWork: Codable, Equatable {
    var title: String
    var matter: String? = nil
    var matterTitle: String? = nil
    /// 因为什么：当时的情况 / 起因
    var why: String
    /// 做了什么
    var did: String
    /// 为什么这么做：当时的取舍；nil = 没写
    var choice: String? = nil
    /// 结果和收益；nil = 没写
    var result: String? = nil
    /// 对应的对话（按时间）
    var conversations: [DreamConvRef] = []
    /// 「要你接着办的」里对应的第几件（从 1 数）
    var todo: Int? = nil
    /// 要紧的程度（TapKite 算：和要接着办的事有关、有结果、你花的时间多、属于事项）
    var weight = 0
    /// 卡片和页面上默认摊开的那几件
    var top = false
    /// 这一件的对话都被判断成「不用接着办」（打个招呼、试一下就停了）：照样列着，但不算进展、不摊开（以前的日报没有这一项）
    var trivial: Bool? = nil

    var started: Date? { conversations.map(\.started).min() }
    /// 最后一次有动静的时间：周报按它归到哪一周
    var last: Date? { conversations.map { $0.updated ?? $0.started }.max() }

    /// 按四样的固定先后，写了的才有（「为什么这么做」「结果和收益」没写的不列）
    var storyLines: [(label: String, text: String)] {
        var out = [(DreamWorkStory.why, why), (DreamWorkStory.did, did)]
        if let c = choice { out.append((DreamWorkStory.choice, c)) }
        if let r = result { out.append((DreamWorkStory.result, r)) }
        return out
    }
}

/// 「今天做了什么」的四样：和事项的四段（MatterStory）是同一个思路，范围是今天这一段工作。全产品（日报、周报、卡片、设置页）都用这一组词
enum DreamWorkStory {
    static let why = "因为什么"
    static let did = "做了什么"
    static let choice = "为什么这么做"
    static let result = MatterStory.outcome
    static let labels = [why, did, choice, result]
    /// 一定有的两样（另外两样漏了不显示）
    static let required = [why, did]

    /// 空话：写了等于没写（「推进中」「按需求完成」……），当作没写
    static let vagueWords: Set<String> = ["按需求完成", "按要求完成", "按需完成", "已经完成", "顺利完成", "完成任务", "按计划进行", "进展顺利",
                                          "持续跟进", "正常推进", "处理完毕", "已处理", "已解决", "没有取舍", "无取舍", "无特别取舍", "见对话", "同上"]

    static func isVague(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "。.！!…"))
        return MatterStory.isVague(t) || vagueWords.contains(t)
    }
}

/// 「今天做了什么」的一组：一件事项，或者「其它」（不属于在跟的事）
struct DreamWorkGroup: Equatable {
    /// 事项 id；nil = 其它
    var matter: String?
    var title: String
    var status: MatterStatus? = nil
    var created = false
    var stage: String = ""
    var next: String = ""
    var waitingOn: String? = nil
    var items: [DreamWork] = []
    /// 这件事项今天有进度、却没有哪件工作归到它（少见：只在事项文件里记了一条）：组头下面写这一句
    var note: String? = nil
}

/// 要你接着办的一件
struct DreamTodo: Codable, Equatable {
    /// 这一轮里的编号（C1、C2……；给模型判断的那几件）
    var key: String
    var conversation: UUID
    /// 这件事本身（动宾短语）
    var title: String
    var matter: String? = nil
    var matterTitle: String? = nil
    /// 一句关键的话：要你做什么、为什么（文档里标题下面那句、卡片第一行）
    var point: String = ""
    /// 你当时要的（含原话和时间）
    var wanted: String
    /// 做到了哪一步
    var progress: String
    /// 为什么停了
    var stopped: String
    /// 接下来做什么（模型写的下一步；空 = 没写）。「点「接着办」：」那一行由 action 的前半句 + 它拼成，接着办发给助手的那句话里也用它
    var resume: String
    /// 四样是模型写的（这一轮写的，或者照上次写的）；false = TapKite 按记录写的。只进运行明细，不给用户看
    var reviewed: Bool
    /// 「昨天提过」「12/5 起提过，之后没有新进展」；新出现的为 nil
    var since: String? = nil
    /// 那份对话开始的时间
    var started: Date? = nil
    /// 要用户知道的不确定，用用户的话说（「可能已经办完了，办完了就点「不用了」」）；多数为 nil
    var hint: String? = nil
    /// 交给助手办、没办成（TapKite 按记录知道的）：开头「卡着的」那行会点名
    var blocked = false
    /// 按钮：接着办 / 去拍板 / 接着聊（TapKite 按记录里的事实定的）
    var action: DreamNextAction = .chat
    /// 那份对话的入口（第一句的开头、记录在不在）
    var ref: DreamConvRef? = nil
}

/// 这一轮办完的一件
struct DreamDone: Codable, Equatable {
    enum Kind: String, Codable {
        /// 没办完的事，其实办完了（模型给了依据）
        case item
        /// 事项办完了
        case matter
        /// 判断不用接着办（随口一说 / 用户在别处说过不要了）
        case notTodo
    }
    var kind: Kind
    var title: String
    var matter: String? = nil
    /// 依据（给人看的：哪天开始的哪份对话、在哪看到的；不带 id）
    var evidence: String
    var conversation: UUID? = nil
    /// 依据所在的那份对话（卡片上「看依据」打开它）
    var ref: UUID? = nil
}

/// 今天有进展的一件事项
struct DreamMatterToday: Codable, Equatable {
    var id: String
    var title: String
    var summary: String
    var status: MatterStatus
    /// 今天的关键变化（一句话；模型写的，没写的 TapKite 用当天最后一条进度）
    var change: String = ""
    /// 四段讲法（MatterStory），整理后的样子
    var problem: String = ""
    var goal: String = ""
    var approach: String = ""
    var outcome: String = ""
    /// 今天改写了四段里的哪几段（文档里那几行标「今天更新」）
    var changed: [String] = []
    /// 整理前的「结果和收益」（周报算这一周从哪到哪）；新记下的为 nil
    var outcomeBefore: String? = nil
    /// 今天的记录（新添的进度：具体做了哪几步、核实看到了什么）
    var entries: [MatterProgress]
    var stage: String
    var next: String
    var waitingOn: String? = nil
    var created = false
    /// 「要你接着办的」里属于这件的是第几件（从 1 数）：下一步那行指过去，两处说的是同一件事
    var todos: [Int] = []

    func story(_ label: String) -> String {
        switch label {
        case MatterStory.problem: return problem
        case MatterStory.goal: return goal
        case MatterStory.approach: return approach
        case MatterStory.outcome: return outcome
        default: return ""
        }
    }
}

/// 在跟但今天没动的一件
struct DreamTracking: Codable, Equatable {
    var id: String
    var title: String
    var status: MatterStatus
    var last: String?
    var waitingOn: String? = nil
    var next: String = ""
    /// 现在的「结果和收益」
    var outcome: String = ""
    /// 今天没有对话、整理时只读地去看了一眼：看到了什么（不算「今天做了什么」——那是你做的事，这是整理去看的）
    var checked: String? = nil
}

/// 记忆的一处改动：改了什么、为什么、来自哪次对话（模型按条交回，TapKite 拿 git 差异核对：每处改动都有一条，漏了的按差异和证据文件补）
struct DreamMemoryLine: Codable, Equatable {
    /// 记忆文件名；候选是那一行的名字
    var file: String
    /// 新记 / 更新 / 从候选升上来 / 删除 / 进了候选……
    var change: String
    /// 内容上变了什么（一句话）
    var what: String
    /// 为什么：依据是你的哪句话、哪件事；空 = 没有说明原因
    var why: String
    /// 那条记忆的标题（记忆文件的 description / 候选的名字）；空 = 没读到
    var title: String = ""
    /// 依据的对话（模型按摘录编号交回的；没交回的从这一轮写的证据文件里认）
    var conversations: [DreamConvRef] = []
    /// 依据的对话里记录已经不在了的几份
    var goneConversations = 0
    /// 这一轮写的证据文件（cases/<日期>-<名字>.md）
    var evidence: String? = nil
    /// 候选（LEARNING.md 里的一行，没有单独的文件）
    var candidate = false

    /// 记忆页里这一条的键（tapkite://memory/<键>）
    var memoryKey: String { candidate ? "cand:" + file : file }
    /// 标题：没读到就用文件名
    var shownTitle: String { title.isEmpty ? file : title }
}

/// 「找过你的」里的一条：这段时间谁在哪说了什么、要不要你动手。整理那一轮用它自己装着的读消息的工具只读地查（TapKite 不连任何聊天、邮件服务），
/// 按条交回；要跟几天的由它记成事项，之后每天核实
struct DreamInboxLine: Codable, Equatable {
    /// 谁
    var who: String
    /// 什么时候（照消息的时间写的「MM-DD HH:mm」）
    var at: String = ""
    /// 在哪（哪个群、私聊、邮件）
    var place: String = ""
    /// 说了什么（一两句）
    var said: String
    /// 等你做什么（回话、办一件事）；空 = 只是知会
    var need: String = ""
    /// 最晚什么时候（对方给了期限才有）
    var due: String = ""
    /// 记成了哪件事项
    var matter: String? = nil
    var matterTitle: String? = nil

    /// 等你动手的
    var waiting: Bool { !need.isEmpty }
    /// 开头「要你动手」那行、卡片上怎么点这一条的名
    var label: String { "\(who)：\(waiting ? need : said)" }
}

struct DreamCheckLine: Codable, Equatable {
    var matter: String
    var title: String? = nil
    var place: String
    var found: String
    var ok: Bool
}

struct DreamSkill: Codable, Equatable {
    var name: String
    var title: String
    var body: String
    var trigger: String = ""
    var scripts: String = ""
}

/// 建议建的一条自动任务（后台整理看出来该交给 TapKite 自己盯着、现在却靠人记着的事）。日报里一张卡：做什么、什么时候、为什么，
/// 点「建这条任务」这份日报的对话在后台接着办——助手照 how 用 tapkite_task_create 提出来，TapKite 再放一张写着确切时间的确认卡，用户点了才建
struct DreamTaskIdea: Codable, Equatable {
    /// 英文短名（卡片 id、记下建议过用）
    var key: String
    /// 到时候做什么（一句）
    var what: String
    /// 什么时候 / 多久查一次、查哪里
    var when: String
    /// 为什么建议（引用户原话，或者哪件事项在等什么）
    var why: String
    /// 给建任务的那一轮看的：查哪里、用什么命令、路径、链接、相关的人
    var how: String = ""
}

/// 统计（日报、周报共用：用不上的是 0）
struct DreamStats: Codable, Equatable {
    var digests = 0
    var earlier = 0
    var memories: Int? = nil
    var candidates = 0
    var files = 0
    var drafts: [String] = []
    var mattersCreated = 0
    var mattersUpdated = 0
    var mattersDone = 0
    /// 核实了几件（模型交回、事项存在的）
    var checks = 0
    var looks: [String] = []
    var outward: [String] = []
    var blocked: [String] = []
    var unevidenced = 0
    var todo = 0
    var todoOnCards = 0
    var done = 0
    var touched = 0
    var tracking = 0
    /// 周报：还卡着的、这一周的日报份数
    var stuck = 0
    var dailies = 0
}

/// 取代了哪一份（上一份还没打开）
struct DreamReplaced: Codable, Equatable {
    var name: String
    var done: Int
}

/// 一份日报的全部内容（文档、卡片、元信息都从它出）
struct DailyReport: Equatable {
    var name: String
    var date: Date
    var headline: String
    /// 今天有进展的事项（组头的「现在 / 下一步」、元信息里周报要的「结果和收益」整理前后）
    var today: [DreamMatterToday] = []
    /// 今天做了什么：按组排好（事项在前、其它最后，组内按时间）
    var groups: [DreamWorkGroup] = []
    var todo: [DreamTodo] = []
    var done: [DreamDone] = []
    var tracking: [DreamTracking] = []
    var memory: [DreamMemoryLine] = []
    var checks: [DreamCheckLine] = []
    var skills: [DreamSkill] = []
    /// 建议建的自动任务（多数日子没有；最多 DreamBudget.taskIdeas 条）
    var taskIdeas: [DreamTaskIdea] = []
    var stats = DreamStats()
    /// 文档末尾「这一轮整理」的两三行人话（读了几份、核实了几件、有没有拦下什么）
    var brief: [String] = []
    /// 运行明细（一行一条，进元信息；设置页以后可以展开）：数字、哪件是照上次写的 / 按记录列的、模型漏了什么、补了什么
    var notes: [String] = []
    var replaced: DreamReplaced? = nil
    /// 这一轮还出了哪份周报
    var weekly: String? = nil
    /// 卡片上最多摊几件要你接着办的
    var cardLimit = 4
    /// 对话卡片上跟你说的那两三句话：模型写的、过了把关（MemoryDream.sayProblem）的；nil = TapKite 按事实拼（MemoryDream.fallbackSay）
    var say: String? = nil
    /// 其它项目的进展（按要紧的先后）；功能关着、没有外面的活动为空
    var projects: [DreamProject] = []
    /// 找过你的（等你动手的在前）；inboxScanned = 这一轮真去查了（查了、没人找也写这一节；没查成不写，原因在「这一轮整理」里）
    var inbox: [DreamInboxLine] = []
    var inboxScanned = false
    /// 从哪一刻看起的（「12-13 04:00 以后」）
    var inboxSince: Date? = nil

    /// 开头「要你动手」那行点的名：要你接着办的 → 找过你、等你动手的 → 其它项目里等你定的
    var hands: [String] {
        todo.map { "「\($0.title)」" } + inbox.filter(\.waiting).map { "「\(DreamText.whole($0.label))」" }
            + projects.flatMap { p in (p.asks ?? []).map { "「\(p.name)」里等你定：\(DreamText.whole($0))" } }
    }

    var onCards: [DreamTodo] { Array(todo.prefix(cardLimit)) }
    var moreCount: Int { max(0, todo.count - cardLimit) }
    /// 今天做了什么，按文档里的先后（组的先后、组内按时间）
    var work: [DreamWork] { groups.flatMap(\.items) }
    /// 卡片上摊开的那几件（最要紧的，DreamWork.top），按要紧的先后
    var workOnCards: [DreamWork] { work.filter(\.top).sorted { $0.weight != $1.weight ? $0.weight > $1.weight : ($0.started ?? .distantPast) < ($1.started ?? .distantPast) } }
    var moreWork: Int { max(0, work.count - workOnCards.count) }
}

/// 周报里的一件事项：这一周的四样（DreamWorkStory，和日报每件同一组词）——因为什么在推进、做了什么（概括，不是七天的流水）、
/// 关键的取舍、结果和收益从周初到周末；由这一周日报元信息里每件工作的四样和对话汇成（以前的日报没有这些的那几天少讲）
struct WeeklyMatter: Codable, Equatable {
    var id: String
    var title: String
    var summary: String
    var status: MatterStatus
    /// 这一周的进度
    var entries: [MatterProgress]
    var stage: String
    var next: String
    var waitingOn: String?
    var problem = ""
    var goal = ""
    var approach = ""
    var outcome = ""
    /// 周初的「结果和收益」（这一周第一份写到它的日报里、整理前的样子）。nil = 这一周才记下的，或者那几份日报没记
    var outcomeFrom: String? = nil
    /// 这一周才记下的这件
    var newThisWeek = false
    /// 这一周每天的关键变化（日报里记下的那句；以前的日报没有每件工作的四样时，「做了什么」用它）
    var days: [MatterProgress] = []
    /// 这一周为什么在推进：这一周第一件工作的「因为什么」（没有就是事项的「遇到的问题」）
    var why = ""
    /// 这一周做了什么：这一周每件工作的标题，一件一行（以前的日报没有每件工作的四样：那几天的关键变化）
    var didList: [String] = []
    /// 关键的取舍：这一周每件工作里不是「照你说的做」的那几句；nil = 没有可说的
    var choice: String? = nil
    /// 这一周和它有关的对话（最主要的几次）和还有几次
    var conversations: [DreamConvRef] = []
    var moreConversations = 0

    func story(_ label: String) -> String {
        switch label {
        case MatterStory.problem: return problem
        case MatterStory.goal: return goal
        case MatterStory.approach: return approach
        case MatterStory.outcome: return outcome
        default: return ""
        }
    }
}

/// 还卡着的一件（等别人的事项、要你接着办的事）
struct WeeklyStuck: Codable, Equatable {
    var title: String
    var why: String
    var matter: String? = nil
}

struct WeeklyReport: Equatable {
    var name: String
    /// 覆盖的那一周：周一 0 点到下周一 0 点
    var start: Date
    var end: Date
    var matters: [WeeklyMatter] = []
    /// 这一周没归到事项的零散的事（每件一行：做了什么、结果、对话）
    var other: [DreamWork] = []
    var done: [DreamDone] = []
    var stuck: [WeeklyStuck] = []
    var dailies: [(name: String, headline: String)] = []
    /// 其它项目这一周的进展
    var projects: [WeeklyProject] = []

    static func == (a: WeeklyReport, b: WeeklyReport) -> Bool {
        a.name == b.name && a.start == b.start && a.end == b.end && a.matters == b.matters && a.other == b.other && a.done == b.done && a.stuck == b.stuck
            && a.projects == b.projects
            && a.dailies.map(\.name) == b.dailies.map(\.name) && a.dailies.map(\.headline) == b.dailies.map(\.headline)
    }
}

// MARK: - 日期的说法

enum DreamDates {
    static var calendar: Calendar { Calendar.current }

    static func day(_ d: Date) -> String { DreamSchedule.dayString(d, calendar) }
    /// 12/8
    static func short(_ d: Date) -> String {
        let c = calendar.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }
    /// 「2026-12-08」→「12/8」
    static func short(_ s: String) -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return p.count >= 3 ? "\(p[1])/\(p[2])" : s
    }
    static func weekday(_ d: Date) -> String {
        ["周日", "周一", "周二", "周三", "周四", "周五", "周六"][calendar.component(.weekday, from: d) - 1]
    }
    static func stamp(_ d: Date) -> String {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)
    }
    /// 周一 0 点
    static func weekStart(_ d: Date) -> Date {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = calendar.timeZone
        return cal.date(from: cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)) ?? d
    }
    /// 2026-W49
    static func isoWeek(_ d: Date) -> String {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = calendar.timeZone
        let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: d)
        return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
    }
}

/// 要你接着办的一件（元信息里只留标题和对话：周报汇「还卡着的」、设置页列清单用）
struct ReportTodoLine: Codable, Equatable {
    var title: String
    var conversation: UUID
    var matter: String?
    var stopped: String
    /// 一句关键的话（以前的日报没有）
    var point: String? = nil
    /// 做到了哪一步、接下来做什么、按钮是哪种（以前的日报没有）：点「接着办」时 TapKite 拼发给助手的那句话用
    var progress: String? = nil
    var next: String? = nil
    var action: DreamNextAction? = nil
}

/// 今天有进展的一件事项（元信息里留一行：周报算「结果和收益」这一周从哪到哪、每天的变化，设置页列清单用）
struct ReportMatterLine: Codable, Equatable {
    var id: String
    var title: String
    /// 今天的关键变化
    var change: String
    /// 整理前的「结果和收益」；这一轮新记下的为 nil
    var outcomeBefore: String?
    /// 整理后的
    var outcome: String
    /// 今天改写了四段里的哪几段
    var changed: [String]
}

/// 一份日报 / 周报的元信息（和文档同名的 .json）。不存卡片、不存卡片状态：那些只在对话记录里
struct ReportMeta: Codable, Equatable {
    /// 2：多了 brief、matters（四段的讲法）；notes 从「印在文档里的运行说明」变成只在这里的运行明细。
    /// 3：多了 work（今天做了什么每件的四样和对话）、todo 每件的进度 / 下一步 / 按钮
    var version = 3
    var kind: ReportKind
    var name: String
    var date: Date
    /// 那一轮存下的对话记录（卡片在它里面）；没存成（没开「保存语音与对话记录」）为 nil
    var conversation: UUID?
    /// 后端那边的会话 id
    var session: String?
    var headline: String
    /// 一句摘要（列表里显示）
    var summary: String
    var stats: DreamStats
    /// 运行明细（一行一条）：数字、哪件是照上次写的 / 按记录列的、模型漏了什么、TapKite 补了什么。文档里只印 brief 那两三行，这些不给用户看，
    /// 设置页以后可以做成能展开的
    var notes: [String]
    var replaced: String? = nil
    var weekly: String? = nil
    var todo: [ReportTodoLine] = []
    var done: [DreamDone] = []
    var touched: [String] = []
    /// 文档末尾「这一轮整理」那两三行（以前的日报没有）
    var brief: [String]? = nil
    /// 今天有进展的事项，一件一行（以前的日报没有）
    var matters: [ReportMatterLine]? = nil
    /// 今天做了什么，每件的四样、对话 id、要不要默认摊开（按文档里的先后；版本 3 以前的日报没有）：周报凭它汇，设置页凭它画
    var work: [DreamWork]? = nil
    /// 其它项目的进展（功能关着、没有外面的活动、以前的日报为 nil）：周报凭它汇，设置页凭它画
    var projects: [DreamProject]? = nil
    /// 个数来自扫描器，不能让 AI 生成，旧日报不推断数目。
    var unverifiedProjectSessions: Int? = nil
    /// 找过你的（这一轮查了才有；查了、没人找是空数组；没查成、以前的日报为 nil）：设置页凭它画
    var inbox: [DreamInboxLine]? = nil
}

/// 设置页的清单里一行
struct ReportListing: Equatable {
    var meta: ReportMeta
    var markdownURL: URL
    /// 对应的对话记录还在（卡片能用）
    var cardsAvailable: Bool
}

/// 某一份的卡片：在对话记录里取；记录不在了就如实说
enum ReportCards: Equatable {
    case available(AICardReplay.Result)
    case unavailable(String)
}
