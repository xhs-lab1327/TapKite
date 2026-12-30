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
import Darwin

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
        todo.map { "「\($0.title)」" } + inbox.filter(\.waiting).map { "「\(oneLine($0.label))」" }
            + projects.flatMap { p in (p.asks ?? []).map { "「\(p.name)」里等你定：\(oneLine($0))" } }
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

/// 压成一行、不截：卡片上的字、文档里一件一行的全文、开头那几行关键的话都用它（长的由卡片和页面折起来、给「展开全文」，
/// 不在这里截成半句加一个点不开的省略号）
private func oneLine(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
}

// MARK: - 结构：有哪几段、各叫什么、锚是什么、一件怎么写（文档按它写，设置页按它认）

/// 日报 / 周报里的一段。段落的名字、先后、锚、一件怎么写只在这里定一次：文档（DreamReportText）、卡片上的「在日报里看」、
/// 设置里的日报页（DailyPage）都从这里取——以前页面自己又写了一遍段落名和每件的写法，这边一改讲法就对不上
struct DreamReportSection: Equatable {
    enum Items: Equatable {
        /// 每件一个「### 1. 标题」，下面几行「- 名字：内容」（要你接着办的）
        case numbered
        /// 每件一个「### 标题（状态）」，下面几行（事项）
        case tagged
        /// 按组排：每组一个「### 组名（…）」，组里每件一个「#### 标题」，下面几行（今天做了什么）。
        /// 以前的日报这一段每件是「### 标题（状态）」、没有「#### 」：照 tagged 认
        case grouped
        /// 每件一行「- 」（办完的、在跟的、还卡着的、这一周的日报、记忆的改动）
        case bullets
        /// 不按件（这一轮整理）
        case none
    }
    let title: String
    /// 网页、页面里跳到这一段用（tapkite://daily/<名字>#pending）
    let anchor: String
    let items: Items
    /// 标题里写件数时的量词（「## 要你接着办的（3 件）」「（2 份）」）；nil = 不写件数
    let unit: String?
    /// 明细：页面上排在后面、默认收起、字淡一些（记忆的改动、这一轮整理）
    let detail: Bool
    /// 以前的日报里这一段叫什么（旧日报照样认得、照样有锚）
    var formerly: [String] = []
    /// 可有可无的一段：有内容才写（其它项目的进展：功能关着、这一轮没有外面的活动就没有这一段，不写空段）；校验不要求有
    var optional = false

    var counted: Bool { unit != nil }
    var names: [String] { [title] + formerly }

    /// 「## 」后面那一截：「要你接着办的（3 件）」；不写件数的段只有名字
    func heading(_ count: Int) -> String { unit.map { "\(title)（\(count) \($0)）" } ?? title }
}

enum DreamReportLayout {
    // 日报：用户最先要知道「要我做什么」，其次「今天做了什么、因为什么、得到了什么」；办完的、没动的、记忆、这一轮整理往后放
    static let todo = DreamReportSection(title: "要你接着办的", anchor: "pending", items: .numbered, unit: "件", detail: false)
    /// 今天做了什么：按事项分组，每件四样 + 对话入口。上一版这一段叫「今天有进展的事项」（每件事项整段四段），再早叫「今天做了什么」（每件事项一组流水）
    static let today = DreamReportSection(title: "今天做了什么", anchor: "today", items: .grouped, unit: "件", detail: false, formerly: ["今天有进展的事项"])
    /// 其它项目的进展：用户在别的项目里用其它 Agent 做了什么、停在哪（DreamProjects.swift）。放在「今天做了什么」后面——都是今天做了的事，
    /// 这一段是你在 TapKite 外面做的；只汇报、不要你动手，排在办完的 / 在跟的（TapKite 记的事项账）前面。功能关着、没有外面的活动就没有这一段
    static let projects = DreamReportSection(title: "其它项目的进展", anchor: "projects", items: .tagged, unit: "个", detail: false, optional: true)
    static let done = DreamReportSection(title: "这一轮办完的", anchor: "done", items: .bullets, unit: "件", detail: false)
    static let tracking = DreamReportSection(title: "在跟但今天没动的", anchor: "tracking", items: .bullets, unit: "件", detail: false)
    static let memory = DreamReportSection(title: "记忆的改动", anchor: "memory", items: .bullets, unit: nil, detail: true)
    static let run = DreamReportSection(title: "这一轮整理", anchor: "run", items: .none, unit: nil, detail: true, formerly: ["运行说明"])
    /// 找过你的：上次看到的那一刻以后，谁 @ 了你、私聊里问了你还没回（整理那一轮只读地查的）。排在「要你接着办的」后面——都是要你动手的；
    /// 这一轮没查成（没有能读消息的工具、没登录）就没有这一段
    static let inbox = DreamReportSection(title: "找过你的", anchor: "inbox", items: .bullets, unit: "条", detail: false, optional: true)
    static let daily = [todo, inbox, today, projects, done, tracking, memory, run]
    /// 卡片上最多列几条找过你的（多的写「还有 N 条在日报里」）
    static let inboxRows = 5

    // 周报：在跟的事项这一周的四样排最前，零散的事合成一段
    static let weekMatters = DreamReportSection(title: "这一周的事项", anchor: "matters", items: .tagged, unit: "件", detail: false)
    static let weekOther = DreamReportSection(title: "零散的事", anchor: "other", items: .bullets, unit: "件", detail: false)
    /// 其它项目这一周的进展（每天做了什么合起来、提交加起来）；没有就没有这一段
    static let weekProjects = DreamReportSection(title: "其它项目的进展", anchor: "projects", items: .tagged, unit: "个", detail: false, optional: true)
    static let weekDone = DreamReportSection(title: "这一周办完的", anchor: "done", items: .bullets, unit: "件", detail: false)
    static let weekStuck = DreamReportSection(title: "还卡着的", anchor: "stuck", items: .bullets, unit: "件", detail: false)
    static let weekDailies = DreamReportSection(title: "这一周的日报", anchor: "dailies", items: .bullets, unit: "份", detail: false)
    static let weekly = [weekMatters, weekOther, weekProjects, weekDone, weekStuck, weekDailies]

    static func sections(_ kind: ReportKind) -> [DreamReportSection] { kind == .daily ? daily : weekly }

    /// 「## 」标题（件数去掉以后）是哪一段：现在的名字和以前的都认；认不出为 nil
    static func section(_ title: String, kind: ReportKind) -> DreamReportSection? {
        sections(kind).first { $0.names.contains(title) }
    }

    // MARK: 一件

    /// 要你接着办的一件的小标题（不带「### 」）：「1. 标题」
    static func numberedHeading(_ n: Int, _ title: String) -> String { "\(n). \(title)" }

    /// 几件事的清单一件一行（不把几件用顿号、分号接成一句）：两件以上带序号「1. 」，只有一件不编号「- 」。文档里的清单都走这里
    static func listLine(_ i: Int, of n: Int, _ text: String) -> String { n > 1 ? "\(i + 1). \(text)" : "- \(text)" }
    /// 小标题前的序号（今天做了什么每件「#### 1. 标题」、周报每件事项「### 1. 标题（状态）」）：两件以上才编
    static func numbered(_ i: Int, of n: Int, _ title: String) -> String { n > 1 ? "\(i + 1). \(title)" : title }
    /// 卡片清单行左边的序号：图标的位置放 1.circle、2.circle……（行和行对齐，标题还是原来的字）；只有一件、超过 50 件不放
    static func rowNumber(_ i: Int, of n: Int) -> String? { n > 1 && i < 50 ? "\(i + 1).circle" : nil }
    /// 清单行开头的序号去掉（「1. 」「12. 」）
    static func stripNumber(_ s: String) -> String {
        s.firstMatch(of: #/^\d+\.\s+/#).map { String(s[$0.range.upperBound...]) } ?? s
    }
    /// 事项的小标题：「标题（进行中 · 新记下的）」
    static func taggedHeading(_ title: String, _ tags: String) -> String { "\(title)（\(tags)）" }
    /// 以前的日报里事项那件下面第一行「今天：…」的小标题（卡片上同一个字）
    static let todayLabel = "今天"

    /// 「今天做了什么」一组的小标题（不带「### 」）：「给博客换主题（事项 · 进行中）」；不属于事项的那组叫「其它」
    static let otherGroup = "其它"
    static func groupHeading(_ title: String, tags: String?) -> String { tags.map { "\(title)（\($0)）" } ?? title }
    /// 组里一件的小标题前缀
    static let workMark = "#### "
    /// 每件下面那一行对话入口的小标题（「- 对话：…」）
    static let convField = "对话"
    /// 对话入口上那个链接的字
    static let chatLink = "接着聊"
    static let openLink = "打开对话"
    /// 记忆改动的依据那次对话的链接字
    static let memoryConvLink = "看那次对话"
    /// 记录已经不在了的那次对话：不写链接，写这一句
    static let convGone = "那次对话的记录已经不在了"

    /// 一次对话的入口（文档里）：在的写「12-07 20:00「开头」[接着聊](tapkite://conversation/<id>)」，不在了写「12-07 20:00「开头」（那次对话的记录已经不在了）」。
    /// 看得见的字里没有 id；在访达、别的编辑器里打开，链接点不了，字照样读得通
    static func convEntry(_ r: DreamConvRef, link: String = chatLink) -> String {
        r.exists ? "\(r.label)[\(link)](\(AICardProtocol.conversationLink(r.id)))" : "\(r.label)（\(convGone)）"
    }

    /// 小标题（「### 」后面那一截）→ 这件事的标题：按这一段的写法去掉前面的「1. 」或后面的「（状态）」
    static func itemTitle(_ heading: String, items: DreamReportSection.Items) -> String {
        var t = heading.trimmingCharacters(in: .whitespaces)
        switch items {
        case .numbered, .grouped:
            // 今天做了什么每件「#### 1. 标题」：标题里本来就可能带括号（「订 12/12 的酒店（离车站近）」），只去序号
            if let m = t.firstMatch(of: #/^\d+\.\s*/#) { t = String(t[m.range.upperBound...]) }
        case .tagged:
            if let m = t.firstMatch(of: #/^\d+\.\s+/#) { t = String(t[m.range.upperBound...]) }
            if t.hasSuffix("）"), let open = t.lastIndex(of: "（") { t = String(t[..<open]) }
        case .bullets, .none:
            break
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    /// 一段正文里的每一件（标题 + 下面几行）：小标题的按「### 」分（按组排的按「#### 」分，组头那几行不算哪一件），
    /// 一行一件的每个「- 」「1. 」开头的行是一件（缩进的子项不算）；不按件的段为空
    static func items(_ body: [String], items style: DreamReportSection.Items) -> [(title: String, lines: [String])] {
        var out: [(title: String, lines: [String])] = []
        switch style {
        case .numbered, .tagged:
            for l in body {
                if l.hasPrefix("### ") { out.append((itemTitle(String(l.dropFirst(4)), items: style), [])) }
                else if !out.isEmpty { out[out.count - 1].lines.append(l) }
            }
        case .grouped:
            // 以前的日报这一段每件是「### 标题（状态）」：没有「#### 」的照那种认
            guard body.contains(where: { $0.hasPrefix(workMark) }) else { return items(body, items: .tagged) }
            var inItem = false
            for l in body {
                if l.hasPrefix(workMark) { out.append((itemTitle(String(l.dropFirst(workMark.count)), items: .grouped), [])); inItem = true }
                else if l.hasPrefix("### ") { inItem = false }
                else if inItem { out[out.count - 1].lines.append(l) }
            }
        case .bullets:
            // 一件一行：「- 」（只有一件）或「1. 」（两件以上）；缩进的子项不算
            for l in body {
                if l.hasPrefix("- ") { out.append((String(l.dropFirst(2)), [])) }
                else if l.firstMatch(of: #/^\d+\.\s/#) != nil { out.append((stripNumber(l), [])) }
            }
        case .none:
            break
        }
        return out
    }

    /// 按组排的一段：每组（组名、组头那几行、组里每件的标题）。不是按组写的（以前的日报）为空
    static func groups(_ body: [String]) -> [(title: String, head: [String], items: [String])] {
        guard body.contains(where: { $0.hasPrefix(workMark) }) else { return [] }
        var out: [(title: String, head: [String], items: [String])] = []
        var inItem = false
        for l in body {
            if l.hasPrefix(workMark) {
                if out.isEmpty { out.append(("", [], [])) }
                out[out.count - 1].items.append(itemTitle(String(l.dropFirst(workMark.count)), items: .grouped)); inItem = true
            } else if l.hasPrefix("### ") {
                out.append((itemTitle(String(l.dropFirst(4)), items: .tagged), [], [])); inItem = false
            } else if !inItem, !out.isEmpty, !l.trimmingCharacters(in: .whitespaces).isEmpty {
                out[out.count - 1].head.append(l)
            }
        }
        return out
    }

    // MARK: 开头的关键几行

    /// 标题下面那几行的小标题（「- **要你动手**：…」）
    enum Key {
        static let todo = "要你动手"
        static let best = "今天最大的进展"
        static let stuck = "卡着的"
        static let week = "这一周"
        static let moved = "结果变化最大的"
    }

    /// 关键的一行（不带「- 」）：小标题加粗
    static func keyLine(_ label: String, _ text: String) -> String { "**\(label)**：\(text)" }

    /// 标题和第一段「## 」之间的几行（去掉空行和「# 」标题）
    static func intro(_ md: String) -> [String] {
        var out: [String] = []
        for line in md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("## ") { break }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("# ") { continue }
            out.append(t)
        }
        return out
    }

    /// 文档开头的关键几行 →（小标题，内容）；没有小标题的那种（「都收尾了：……」）小标题是空的。以前的日报开头没有这几行，返回空
    static func keyLines(_ md: String) -> [(label: String, text: String)] {
        intro(md).compactMap { l -> (label: String, text: String)? in
            guard l.hasPrefix("- ") else { return nil }
            let t = String(l.dropFirst(2))
            if t.hasPrefix("**"), let close = t.range(of: "**：", range: t.index(t.startIndex, offsetBy: 2)..<t.endIndex) {
                return (String(t[t.index(t.startIndex, offsetBy: 2)..<close.lowerBound]), String(t[close.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
            return ("", t.trimmingCharacters(in: .whitespaces))
        }
    }

    /// 开头不是关键几行的那些（以前的日报开头是「> 结论」一句）：给人看的字
    static func introNotes(_ md: String) -> [String] {
        intro(md).filter { !$0.hasPrefix("- ") }.map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : $0 }
    }
}

/// 整理出的卡片的 id：卡片（DreamReportCards / DreamWeekly / MemoryDream.undoCard）、落盘时的核对（consistency）、设置页的分组都认这一组
enum DreamCardID {
    static let todoPrefix = "dream-todo-"
    /// 今天做了什么的一件（最要紧的几件各一张）：dream-work-<第一次对话 id 的前 8 位>
    static let workPrefix = "dream-work-"
    /// 以前的日报里今天有进展的事项（每件一张四段的卡）；现在的日报不再出
    static let matterPrefix = "dream-matter-"
    static let skillPrefix = "dream-skill-"
    /// 建议建的一条自动任务：dream-task-<短名>
    static let taskPrefix = "dream-task-"
    static let report = "dream-report"
    static let done = "dream-done"
    static let tracking = "dream-tracking"
    /// 其它项目的进展（一张清单卡，没有按钮）
    static let projects = "dream-projects"
    /// 找过你的（一张清单卡，没有按钮）
    static let inbox = "dream-inbox"
    static let memory = "dream-memory"
    static let weekly = "dream-weekly"
    /// 「这一轮整理」那张整轮撤销（MemoryDream.undoCard）
    static let undo = "dream-undo"
    /// 以前的日报里列「今天有进展的事项」的那一张清单（现在每件一张 dream-matter-<事项 id>）
    static let formerMatters = "dream-matters"

    /// 要你接着办的一件：对话 id 的前 8 位
    static func todo(_ conversation: UUID) -> String { todoPrefix + String(conversation.uuidString.prefix(8)).lowercased() }
    static func work(_ conversation: UUID) -> String { workPrefix + String(conversation.uuidString.prefix(8)).lowercased() }
    static func matter(_ id: String) -> String { matterPrefix + id }
    static func skill(_ name: String) -> String { skillPrefix + name }
    static func task(_ key: String) -> String { taskPrefix + key }
    /// 事项卡 → 事项 id；不是事项卡为 nil
    static func matterID(_ card: String) -> String? { card.hasPrefix(matterPrefix) ? String(card.dropFirst(matterPrefix.count)) : nil }

    /// 是不是整理出的卡（不是的：之后接着办出来的）
    static func isDream(_ id: String) -> Bool { id.hasPrefix("dream-") }

    enum Group: Equatable {
        /// 要你接着办的
        case todo
        /// 今天做了什么（最要紧的几件各一张；设置页按元信息里的每件画，不画这几张）
        case work
        /// 以前的日报里今天有进展的事项（每件一张）
        case matter
        /// 其它项目的进展（设置页按元信息画，不画这张）
        case projects
        /// 找过你的（设置页按元信息画，不画这张）
        case inbox
        /// 整理改了什么：技能草稿、记忆、整轮撤销
        case review
        /// 清单：日报入口、周报、办完的、在跟的
        case lists
    }

    /// 一张整理出的卡归哪一组；不是整理出的、或者认不出的为 nil
    static func group(_ id: String) -> Group? {
        if id.hasPrefix(todoPrefix) { return .todo }
        if id.hasPrefix(workPrefix) { return .work }
        if id.hasPrefix(matterPrefix) { return .matter }
        if id == projects { return .projects }
        if id == inbox { return .inbox }
        if id.hasPrefix(skillPrefix) || id.hasPrefix(taskPrefix) || id == memory || id == undo { return .review }
        if [report, done, tracking, weekly, formerMatters].contains(id) { return .lists }
        return nil
    }
}

// MARK: - 文档

enum DreamReportText {
    /// 日报各段的先后（段落的名字、先后、锚都在 DreamReportLayout 里定）
    static let dailySections = DreamReportLayout.daily.filter { !$0.optional }.map(\.title)
    /// 标题里带件数的几段（「## 要你接着办的（3 件）」）：件数要和下面列的对得上
    static let countedDaily = DreamReportLayout.daily.filter(\.counted).map(\.title)
    static let weeklySections = DreamReportLayout.weekly.filter { !$0.optional }.map(\.title)
    /// 要你接着办的每件都写的三样；第四样「点「接着办 / 去拍板 / 接着聊」」随按钮变（DreamNextAction.field）
    static let todoFields = ["你当时要的", "做到了哪一步", "为什么停了"]
    /// 每段在网页里的锚（卡片上「还有 N 件」点开日报的对应位置：tapkite://daily/<名字>#pending）；旧名字的段落（以前的日报）照样有锚
    static let anchors: [String: String] = Dictionary((DreamReportLayout.daily + DreamReportLayout.weekly).flatMap { s in s.names.map { ($0, s.anchor) } },
                                                      uniquingKeysWith: { a, _ in a })
    /// 补上句号（已经有句末标点的不补）
    static func sentence(_ s: String) -> String {
        guard let last = s.last, !"。！？.!?…）)".contains(last) else { return s }
        return s + "。"
    }

    // MARK: 开头的关键几行

    /// 标题下面两三行，说完这一份最要紧的：要你动手的是哪几件（点名）、今天最大的进展、卡着的。没有的那一项不写；三样都没有写一句「没事」
    static func keyLines(_ r: DailyReport) -> [String] {
        typealias K = DreamReportLayout.Key
        var out: [String] = []
        let hands = r.hands
        if !hands.isEmpty {
            out.append(DreamReportLayout.keyLine(K.todo, hands.prefix(3).joined(separator: "、")
                                                 + (hands.count > 3 ? "，还有 \(hands.count - 3) 件" : "")))
        }
        if let best = biggest(r) { out.append(DreamReportLayout.keyLine(K.best, best)) }
        let stuck = stuckLines(r)
        if !stuck.isEmpty { out.append(DreamReportLayout.keyLine(K.stuck, stuck.joined(separator: "；"))) }
        if out.isEmpty {
            out.append(r.tracking.isEmpty ? "都收尾了：没有要你动手的，也没有在跟的事。" : "没有要你动手的；在跟的 \(r.tracking.count) 件今天都没动。")
        }
        return out
    }

    /// 今天最大的进展：今天办完的事项 > 今天做的事里有结果、又不用你接着办的最要紧那件（说出结果）> 以前那种按事项的说法；
    /// 今天什么都没做、但有办完的事，说办完了哪件
    static func biggest(_ r: DailyReport) -> String? {
        let n = r.work.count
        let more = n > 1 ? "（今天一共做了 \(n) 件）" : ""
        func finished(_ m: DreamMatterToday) -> String {
            // 结果优先用今天那件的「结果和收益」，没有就用事项今天的关键变化（都是写好的话，不另编）
            let w = r.work.first { $0.matter == m.id && $0.result != nil }
            let why = w?.result ?? (m.change.isEmpty ? nil : m.change)
            return "「\(m.title)」办完了" + (why.map { "：" + oneLine($0) } ?? "") + more
        }
        // 今天办完的事项里，你今天动过手的（有对话归到它）排最前；只是整理时核实到别人办完了的，排在你自己做出结果的事后面——
        // 以前不分，「最大的进展」成了一件你没参与、别人回了句话的事
        let ended = r.today.filter { $0.status == .done }
        if let m = ended.first(where: { m in r.work.contains { $0.matter == m.id } }) { return finished(m) }
        let done = r.work.filter { $0.result != nil && $0.todo == nil && $0.trivial != true }
        if let w = done.max(by: { ($0.weight, -($0.started ?? .distantPast).timeIntervalSince1970) < ($1.weight, -($1.started ?? .distantPast).timeIntervalSince1970) }),
           let res = w.result {
            return "「\(w.title)」" + oneLine(res) + more
        }
        if let m = ended.first { return finished(m) }
        func rank(_ m: DreamMatterToday) -> Int {
            if m.changed.contains(MatterStory.outcome) { return 1 }
            if m.entries.contains(where: { !$0.isCheck }) { return 2 }
            return 3
        }
        if let m = r.today.enumerated().min(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) })?.element {
            let change = m.change.isEmpty ? "有进展" : m.change
            return "「\(m.title)」" + change + (r.today.count > 1 ? "（另有 \(r.today.count - 1) 件也有进展）" : "")
        }
        let doneItems = r.done.filter { $0.kind != .notTodo }
        guard let d = doneItems.first else { return nil }
        return "「\(d.title)」办完了" + (doneItems.count > 1 ? "（一共办完 \(doneItems.count) 件）" : "")
    }

    /// 卡着的：交给助手办没办成的（说原因）、在等别人的事项（说等谁），最多点名 3 件
    static func stuckLines(_ r: DailyReport) -> [String] {
        var out: [String] = []
        for t in r.todo where t.blocked {
            // 模型写了关键的话就用它；没写（关键的话就是「为什么停了」那句）从「没办成」截起，前面怎么点的按钮这里不用说
            var why = t.point
            if why.isEmpty || why == t.stopped { why = t.stopped.range(of: "没办成").map { String(t.stopped[$0.lowerBound...]) } ?? t.stopped }
            out.append("「\(t.title)」" + oneLine(why))
        }
        let waiting = r.today.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) } + r.tracking.filter { $0.status == .waiting }.map { ($0.title, $0.waitingOn) }
        for (title, w) in waiting { out.append("「\(title)」" + ((w ?? "").isEmpty ? "在等别人" : "在等" + oneLine(w!))) }
        return out.count > 3 ? Array(out.prefix(3)) + ["还有 \(out.count - 3) 件"] : out
    }

    // MARK: 日报

    static func daily(_ r: DailyReport) -> String {
        var out = "# 日报 · \(DreamDates.day(r.date))（\(DreamDates.weekday(r.date))）\n\n"
        for l in keyLines(r) { out += "- \(l)\n" }
        out += "\n"
        let groupIDs = Set(r.groups.compactMap(\.matter))
        typealias L = DreamReportLayout

        out += "## \(L.todo.heading(r.todo.count))\n\n"
        if r.todo.isEmpty { out += "没有要你接着办的。\n\n" }
        for (i, t) in r.todo.enumerated() {
            out += "### \(L.numberedHeading(i + 1, t.title))\n"
            if !t.point.isEmpty { out += t.point + "\n" }
            out += "- 你当时要的：\(t.wanted)\n"
            out += "- 做到了哪一步：\(t.progress)\n"
            out += "- 为什么停了：\(t.stopped)\n"
            // 按钮是哪一个、点了真会怎样（TapKite 按记录定的按钮，和卡片上的一致）
            out += "- \(t.action.field)：\(t.action.line(t.resume))\n"
            if let m = t.matter { out += "- 属于事项：\(t.matterTitle ?? m)" + (groupIDs.contains(m) ? "（今天做的见下面）" : "（matters/\(m).md）") + "\n" }
            if let h = t.hint { out += "- 提醒：\(h)\n" }
            // 那份对话的入口：不起眼的「打开对话」（去拍板、接着聊本来就是打开它；接着办是在后台办，想自己看也能打开）
            let entry = t.ref.map { L.convEntry($0, link: L.openLink) } ?? (t.started.map { DreamDates.stamp($0) + " 开始的那份" } ?? "那份对话")
            out += "- \(L.convField)：" + entry + (t.since.map { " · \($0)" } ?? "") + "\n\n"
        }

        // 找过你的：这一轮真去查了才有这一段（查了、没人找也写一句，知道是看过的）
        out += inboxSection(r)

        // 今天做了什么：按事项分组（事项在前、其它最后，组内按时间），每件四样 + 对话入口；事项整体的四段不重复，组头一行「现在 / 下一步」
        out += "## \(L.today.heading(r.work.count))\n\n"
        if r.groups.isEmpty { out += "今天没有新的对话。\n\n" }
        var workIndex = 0
        for g in r.groups {
            if let m = g.matter {
                var tags = ["事项"]
                if g.created { tags.append("新记下的") }
                if let s = g.status { tags.append(s.label) }
                out += "### \(L.groupHeading(g.title, tags: tags.joined(separator: " · ")))\n"
                var head: [String] = []
                if !g.stage.isEmpty { head.append("现在：\(g.stage)") }
                if g.status != .done {
                    if !g.next.isEmpty { head.append("下一步：\(g.next)") }
                    if let w = g.waitingOn, !w.isEmpty { head.append("在等：\(w)") }
                }
                let entry = "matters/\(m).md · [接着聊这件](\(AICardProtocol.matterChatLink(m)))"
                out += (head.isEmpty ? entry : head.joined(separator: "；") + "（\(entry)）") + "\n"
                if let n = g.note { out += "今天事项里记了一条：\(n)\n" }
                out += "\n"
            } else {
                out += "### \(L.groupHeading(L.otherGroup, tags: nil))\n\n"
            }
            for w in g.items {
                out += L.workMark + L.numbered(workIndex, of: r.work.count, w.title) + "\n"
                workIndex += 1
                for (label, text) in w.storyLines { out += "- \(label)：\(text)\n" }
                var conv = w.conversations.map { L.convEntry($0) }.joined(separator: "；")
                if let n = w.todo { conv += " · 还没完，见「\(L.todo.title)」第 \(n) 件" }
                out += "- \(L.convField)：\(conv)\n\n"
            }
        }

        // 其它项目的进展：只汇报（做了什么、停在哪、git 照事实），没有按钮；没有就不写这一段
        out += DreamProjectsText.daily(r.projects)

        out += "## \(L.done.heading(r.done.count))\n\n"
        if r.done.isEmpty { out += "这一轮没有新办完的。\n\n" }
        for (i, d) in r.done.enumerated() {
            let text: String
            switch d.kind {
            case .item: text = "\(d.title)：\(d.evidence)"
            case .matter: text = "事项「\(d.title)」办完了：\(d.evidence)"
            case .notTodo: text = "\(d.title)（判断不用接着办）：\(d.evidence)"
            }
            out += L.listLine(i, of: r.done.count, text) + "\n"
        }
        if !r.done.isEmpty { out += "\n" }

        out += "## \(L.tracking.heading(r.tracking.count))\n\n"
        if r.tracking.isEmpty { out += "没有别的在跟的事项。\n\n" }
        for (i, t) in r.tracking.enumerated() {
            // 几样之间用句号隔开：结果和收益那句里常有自己的分号
            var parts = ["\(MatterStory.outcome)：" + (t.outcome.isEmpty ? "还没有结果" : oneLine(t.outcome))]
            if !t.next.isEmpty { parts.append("下一步：\(t.next)") }
            if let w = t.waitingOn, !w.isEmpty { parts.append("在等：\(w)") }
            if let c = t.checked, !c.isEmpty { parts.append("整理时去看了一眼：\(oneLine(c))") }
            out += L.listLine(i, of: r.tracking.count, "\(t.title)（\(t.status.label) · " + (t.last.map { "上次进展 " + DreamDates.short($0) } ?? "还没有进展") + "）："
                + parts.map(sentence).joined() + "（matters/\(t.id).md）") + "\n"
        }
        if !r.tracking.isEmpty { out += "\n" }

        out += "## \(L.memory.title)\n\n"
        if r.memory.isEmpty { out += (r.stats.memories == nil ? "没数出来（找不到整理前的提交）。" : "记忆没有改动。") + "\n\n" }
        for (i, m) in r.memory.enumerated() {
            // 改了什么 · 为什么（你的原话）· 来自哪次对话（链接）· 证据文件
            // 每一截都以句号收住（「（出现 1 次）」「（reply-style.md）」这种括号结尾的也补）
            func end(_ s: String) -> String { s.last.map { "。！？.!?…".contains($0) } == true ? s : s + "。" }
            let head = "\(m.change)「\(m.shownTitle)」" + (m.candidate ? (m.change.contains("候选") ? "" : "（候选）") : m.title.isEmpty ? "" : "（\(m.file)）")
            var t = end(head + (m.what.isEmpty ? "" : "：\(m.what)")) + "为什么：" + end(m.why.isEmpty ? "没有说明原因" : m.why)
            let convs = m.conversations.map { L.convEntry($0, link: L.memoryConvLink) }
            if !convs.isEmpty || m.goneConversations > 0 {
                let gone = m.goneConversations
                t += "来自：" + convs.joined(separator: "；") + (gone == 0 ? "" : convs.isEmpty ? "\(gone) 次对话，记录都已经不在了" : "；另有 \(gone) 次对话的记录已经不在了")
            }
            if let e = m.evidence { t += "（证据：\(e)）" }
            out += L.listLine(i, of: r.memory.count, t) + "\n"
        }
        if !r.memory.isEmpty { out += "\n" }

        // 这一轮整理：两三行人话；完整的明细在元信息（daily/<名字>.json 的 notes）里
        out += "## \(L.run.title)\n\n"
        for n in r.brief { out += "- \(n)\n" }
        if let w = r.weekly { out += "- 这一轮还出了上一周的周报：weekly/\(w).md\n" }
        if let p = r.replaced {
            out += "- \(DreamDates.short(String(p.name.prefix(10)))) 那份日报你还没打开，那里要你接着办的都接着列在这里了"
                + (p.done > 0 ? "；那一份里办完的 \(p.done) 件见 daily/\(p.name).md" : "") + "\n"
        }
        return out
    }

    /// 「找过你的」一条写成一行：什么时候、谁（在哪）：说了什么。等你：做什么（最晚什么时候）。已记成事项「…」
    static func inboxLine(_ m: DreamInboxLine) -> String {
        var t = [m.at, m.who].filter { !$0.isEmpty }.joined(separator: " ") + (m.place.isEmpty ? "" : "（\(oneLine(m.place))）") + "：" + sentence(oneLine(m.said))
        // 「等你：做什么（最晚什么时候）。」——括号结尾的也收一个句号（后面还接着「已记成事项」）
        if m.waiting { t += "等你：" + oneLine(m.need).trimmingCharacters(in: CharacterSet(charactersIn: "。 ")) + (m.due.isEmpty ? "" : "（最晚 \(oneLine(m.due))）") + "。" }
        if let id = m.matter { t += "已记成事项「\(m.matterTitle ?? id)」（matters/\(id).md）。" }
        return t
    }

    /// 日报里「找过你的」这一节（这一轮没查成为空串：文档里不出现空段）
    static func inboxSection(_ r: DailyReport) -> String {
        guard r.inboxScanned || !r.inbox.isEmpty else { return "" }
        typealias L = DreamReportLayout
        let out = "## \(L.inbox.heading(r.inbox.count))\n\n"
        if r.inbox.isEmpty {
            return out + (r.inboxSince.map { DreamDates.stamp($0) + " 以后" } ?? "这段时间") + "没有人找你。\n\n"
        }
        return out + r.inbox.enumerated().map { L.listLine($0.offset, of: r.inbox.count, inboxLine($0.element)) + "\n" }.joined() + "\n"
    }

    /// 四段，按讲的先后；空着的照用户读得懂的写（问题没写用那一句「这是件什么事」，结果没写是「还没有结果」，别的「还没写」），不写「事项里没写」这类话
    static func storyLines(problem: String, goal: String, approach: String, outcome: String, summary: String = "") -> [(String, String)] {
        func one(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ") }
        return [(MatterStory.problem, one(problem).isEmpty ? (one(summary).isEmpty ? "还没写" : one(summary)) : one(problem)),
                (MatterStory.goal, one(goal).isEmpty ? "还没写" : one(goal)),
                (MatterStory.approach, one(approach).isEmpty ? "还没写" : one(approach)),
                (MatterStory.outcome, one(outcome).isEmpty ? "还没有结果" : one(outcome))]
    }

    /// 周报里一件的「结果和收益」：周初 → 现在（这一周没变的、这一周才记下的各自说清）
    static func weeklyOutcome(_ m: WeeklyMatter) -> String {
        let now = m.outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "还没有结果" : m.outcome.replacingOccurrences(of: "\n", with: " ")
        if m.newThisWeek { return "这一周才记下这件，现在「\(now)」" }
        guard let from = m.outcomeFrom else { return now }
        let f = from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "还没有结果" : from.replacingOccurrences(of: "\n", with: " ")
        return f == now ? "这一周没变：\(now)" : "周初「\(f)」→ 现在「\(now)」"
    }

    // MARK: 周报

    /// 周报开头几行：这一周的数、结果变化最大的那件、卡着的
    static func weeklyKeyLines(_ w: WeeklyReport) -> [String] {
        typealias K = DreamReportLayout.Key
        var out = [DreamReportLayout.keyLine(K.week, "\(w.matters.count) 件事项有进展" + (w.other.isEmpty ? "" : "、另有 \(w.other.count) 件零散的事")
                                             + "，办完 \(w.done.count) 件，还卡着 \(w.stuck.count) 件")]
        let moved = w.matters.filter { m in !m.newThisWeek && m.outcomeFrom != nil && weeklyOutcome(m).hasPrefix("周初") }
        if let m = moved.first(where: { $0.status == .done }) ?? moved.first {
            out.append(DreamReportLayout.keyLine(K.moved, "「\(m.title)」" + weeklyOutcome(m)))
        }
        if !w.stuck.isEmpty {
            out.append(DreamReportLayout.keyLine(K.stuck, w.stuck.prefix(3).map { "「\($0.title)」" }.joined(separator: "、") + (w.stuck.count > 3 ? "，还有 \(w.stuck.count - 3) 件" : "")))
        }
        return out
    }

    static func weekly(_ w: WeeklyReport) -> String {
        typealias L = DreamReportLayout
        let last = w.end.addingTimeInterval(-86400)
        var out = "# 周报 · \(w.name)（\(DreamDates.short(w.start)) – \(DreamDates.short(last))）\n\n"
        for l in weeklyKeyLines(w) { out += "- \(l)\n" }
        out += "\n"
        // 每件事项这一周的四样（和日报每件同一组词）：因为什么在推进、做了什么（概括）、关键的取舍、结果和收益从周初到周末；
        // 下面是这一周和它有关的对话（最主要的几次）、接着聊这件
        out += "## \(L.weekMatters.heading(w.matters.count))\n\n"
        if w.matters.isEmpty { out += "这一周没有事项有进展。\n\n" }
        for (mi, m) in w.matters.enumerated() {
            out += "### \(L.numbered(mi, of: w.matters.count, L.taggedHeading(m.title, m.status.label)))\n"
            out += "- \(DreamWorkStory.why)：\(m.why.isEmpty ? (m.summary.isEmpty ? "还没写" : m.summary) : m.why)\n"
            // 做了哪些：一件一行带序号（只有一件就写在同一行）
            if m.didList.count > 1 {
                out += "- \(DreamWorkStory.did)：\n"
                for (i, d) in m.didList.prefix(DreamWeekly.didLimit).enumerated() { out += "  \(i + 1). \(d)\n" }
                if m.didList.count > DreamWeekly.didLimit { out += "  还有 \(m.didList.count - DreamWeekly.didLimit) 件，在每天的日报里\n" }
            } else {
                out += "- \(DreamWorkStory.did)：\(m.didList.first ?? "这一周没有对话，只在事项里记了进度")\n"
            }
            if let c = m.choice { out += "- \(DreamWorkStory.choice)：\(c)\n" }
            out += "- \(DreamWorkStory.result)：\(weeklyOutcome(m))\n"
            if m.status != .done {
                var next = m.next
                if let w = m.waitingOn, !w.isEmpty { next += (next.isEmpty ? "" : "；") + "在等：\(w)" }
                if !next.isEmpty { out += "- 下一步：\(next)\n" }
            }
            var conv = m.conversations.map { L.convEntry($0) }
            if m.moreConversations > 0 { conv.append("还有 \(m.moreConversations) 次") }
            out += "- \(L.convField)：" + (conv.isEmpty ? "" : conv.joined(separator: "；") + " ")
                + "（matters/\(m.id).md · [接着聊这件](\(AICardProtocol.matterChatLink(m.id)))）\n\n"
        }
        // 零散的事：没归到事项的，一件一行（做了什么：结果，对话入口），文档里全列
        out += "## \(L.weekOther.heading(w.other.count))\n\n"
        if w.other.isEmpty { out += "这一周没有别的零散的事。\n\n" }
        for (i, x) in w.other.enumerated() {
            let res = x.result ?? x.did
            out += L.listLine(i, of: w.other.count, "\(x.title)：\(oneLine(res))" + (x.conversations.isEmpty ? "" : "（" + x.conversations.map { L.convEntry($0) }.joined(separator: "；") + "）")) + "\n"
        }
        if !w.other.isEmpty { out += "\n" }
        out += DreamProjectsText.weeklySection(w.projects)
        out += "## \(L.weekDone.heading(w.done.count))\n\n"
        if w.done.isEmpty { out += "这一周没有办完的。\n\n" }
        for (i, d) in w.done.enumerated() { out += L.listLine(i, of: w.done.count, (d.kind == .matter ? "事项「\(d.title)」" : d.title) + "：\(d.evidence)") + "\n" }
        if !w.done.isEmpty { out += "\n" }
        out += "## \(L.weekStuck.heading(w.stuck.count))\n\n"
        if w.stuck.isEmpty { out += "没有卡着的。\n\n" }
        for (i, s) in w.stuck.enumerated() { out += L.listLine(i, of: w.stuck.count, "\(s.title)：\(s.why)") + "\n" }
        if !w.stuck.isEmpty { out += "\n" }
        out += "## \(L.weekDailies.heading(w.dailies.count))\n\n"
        if w.dailies.isEmpty { out += "这一周没有日报。\n" }
        for (i, d) in w.dailies.enumerated() { out += L.listLine(i, of: w.dailies.count, "\(DreamDates.short(String(d.name.prefix(10)))) \(d.headline)（daily/\(d.name).md）") + "\n" }
        return out
    }

    // MARK: 校验

    struct Section {
        var title: String
        var count: Int?
        var body: [String]
    }

    /// 按「## 」拆段；标题里的「（N 件）」「（N 份）」取出来
    static func sections(_ md: String) -> [Section] {
        var out: [Section] = []
        for line in md.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                var t = String(line.dropFirst(3))
                var n: Int?
                if let open = t.lastIndex(of: "（"), t.hasSuffix("）") {
                    let inner = t[t.index(after: open)..<t.index(before: t.endIndex)]
                    n = Int(inner.split(separator: " ").first ?? "")
                    t = String(t[..<open])
                }
                out.append(Section(title: t.trimmingCharacters(in: .whitespaces), count: n, body: []))
            } else if !out.isEmpty {
                out[out.count - 1].body.append(line)
            }
        }
        return out
    }

    /// 文档的结构对不对：必需的段落都在、件数对得上列出来的、要你接着办的每件四样都写了（第四样是哪个按钮都行）、
    /// 今天做了什么每件都有「因为什么」「做了什么」和对话入口、周报每件事项有这一周的因为什么 / 做了什么 / 结果和收益。返回问题（空 = 没问题）
    static func validate(_ md: String, kind: ReportKind = .daily) -> [String] {
        var problems: [String] = []
        let head = kind == .daily ? "# 日报" : "# 周报"
        if !md.hasPrefix(head) { problems.append("开头不是「\(head)」") }
        let secs = sections(md)
        let required = kind == .daily ? dailySections : weeklySections
        for name in required where !secs.contains(where: { $0.title == name }) { problems.append("缺「\(name)」一段") }
        for s in secs {
            guard let layout = DreamReportLayout.sections(kind).first(where: { $0.title == s.title }), layout.counted else { continue }
            guard let n = s.count else { problems.append("「\(s.title)」标题里没写件数"); continue }
            let listed = DreamReportLayout.items(s.body, items: layout.items).count
            if listed != n { problems.append("「\(s.title)」写着 \(n) 件，列了 \(listed) 件") }
        }
        typealias L = DreamReportLayout
        /// 一段里每件的几行（第一行是小标题）：按组排的那段按「#### 」分，别的按「### 」
        func blocks(_ name: String, mark: String = "### ") -> [[String]] {
            var out: [[String]] = []
            var inItem = false
            for l in secs.first(where: { $0.title == name })?.body ?? [] {
                if l.hasPrefix(mark) { out.append([l]); inItem = true }
                else if l.hasPrefix("### ") || l.hasPrefix("#### ") { inItem = false }
                else if inItem { out[out.count - 1].append(l) }
            }
            return out
        }
        func has(_ b: [String], _ f: String) -> Bool {
            guard let i = b.firstIndex(where: { $0.hasPrefix("- \(f)：") }) else { return false }
            // 写在同一行；或者「- 做了什么：」下面一件一行（缩进的「1. 」）
            return b[i].count > f.count + 3 || (i + 1 < b.count && b[i + 1].hasPrefix("  ") && b[i + 1].trimmingCharacters(in: .whitespaces).count > 2)
        }
        func require(_ name: String, _ fields: [String], mark: String = "### ") {
            for b in blocks(name, mark: mark) {
                for f in fields where !has(b, f) { problems.append("「\(b[0].dropFirst(mark.count))」没写「\(f)」") }
            }
        }
        if kind == .daily {
            require(L.todo.title, todoFields)
            for b in blocks(L.todo.title) where !DreamNextAction.allCases.contains(where: { has(b, $0.field) }) {
                problems.append("「\(b[0].dropFirst(4))」没写点了按钮会怎样")
            }
            // 今天做了什么：每件一定有「因为什么」「做了什么」（兜底也有）和对话入口；另外两样漏了不写那一行，不算错
            require(L.today.title, DreamWorkStory.required + [L.convField], mark: L.workMark)
            // 其它项目的进展（有这一段时）：每个项目都有做了什么、停在哪
            require(L.projects.title, [L.projectDid, L.projectStopped])
        } else {
            require(L.weekMatters.title, [DreamWorkStory.why, DreamWorkStory.did, DreamWorkStory.result])
            require(L.weekProjects.title, [L.projectDid, L.projectStopped])
        }
        return problems
    }

    /// 文档和卡片说的是不是同一批事、数字一不一致（落盘那一刻拿这一轮的卡片对一遍）。返回问题（空 = 一致）
    static func consistency(_ md: String, cards: [AICard]) -> [String] {
        typealias L = DreamReportLayout
        var problems: [String] = []
        let secs = sections(md)
        func sec(_ s: DreamReportSection) -> Section? { secs.first { $0.title == s.title } }
        let todoTitles = L.items(sec(L.todo)?.body ?? [], items: L.todo.items).map(\.title)
        let todoN = sec(L.todo)?.count ?? 0
        let todoCards = cards.filter { $0.id.hasPrefix(DreamCardID.todoPrefix) }
        if todoCards.count > todoN { problems.append("卡上摊了 \(todoCards.count) 件要你接着办的，文档里只有 \(todoN) 件") }
        for (i, c) in todoCards.enumerated() {
            if i >= todoTitles.count || todoTitles[i] != c.title { problems.append("卡片「\(c.title)」和文档里第 \(i + 1) 件对不上") }
        }
        // 「还有 N 件」：卡上没摊的，文档里都列着（日报入口那一类那一行的小字「先列 4 件，还有 2 件在日报里」）
        func more(_ prefix: String) -> Int {
            guard let row = cards.first(where: { $0.id == DreamCardID.report })?.rows.first(where: { $0.title.hasPrefix(prefix) }),
                  let m = (row.sub ?? "").firstMatch(of: #/还有 (\d+) 件在日报里/#) else { return 0 }
            return Int(m.1) ?? 0
        }
        let moreTodo = more("要你接着办")
        if moreTodo != todoN - todoCards.count { problems.append("卡上写还有 \(moreTodo) 件，文档里还有 \(todoN - todoCards.count) 件没上卡") }
        // 今天做了什么：最要紧的几件各一张卡（每张都是文档里的某一件），多的在日报入口上写「还有 N 件今天做的事」
        let workTitles = L.items(sec(L.today)?.body ?? [], items: L.today.items).map(\.title)
        let workCards = cards.filter { $0.id.hasPrefix(DreamCardID.workPrefix) }
        for c in workCards where !workTitles.contains(c.title) { problems.append("卡片「\(c.title)」不在文档的「\(L.today.title)」里") }
        let moreWork = more("今天做了")
        let todayN = sec(L.today)?.count ?? 0
        if workCards.count + moreWork != todayN { problems.append("「\(L.today.title)」文档里 \(todayN) 件，卡上 \(workCards.count) 张、写着还有 \(moreWork) 件") }
        if cards.contains(where: { $0.id.hasPrefix(DreamCardID.matterPrefix) }) { problems.append("还出了以前那种一件事项一张的卡") }
        // 今天做了什么那几张卡上的对话入口：每个「接着聊」都指向一份对话（tapkite://conversation/）
        for c in workCards where !c.actions.contains(where: { AICardProtocol.conversationID(fromLink: $0.url) != nil || AICardProtocol.matterID(fromLink: $0.url) != nil || AICardProtocol.reportLink(fromLink: $0.url) != nil }) {
            problems.append("卡片「\(c.title)」没有对话入口")
        }
        // 其它项目的进展：卡上列的 + 「还有 N 个在日报里」= 文档里的个数；卡上没有按钮
        let projectsN = sec(L.projects)?.count ?? 0
        let projectsCard = cards.first { $0.id == DreamCardID.projects }
        let projectRows = projectsCard?.rows.count ?? 0
        let projectMore = (projectsCard?.note ?? "").firstMatch(of: #/还有 (\d+) 个在日报里/#).flatMap { Int($0.1) } ?? 0
        if projectRows + projectMore != projectsN { problems.append("「\(L.projects.title)」文档里 \(projectsN) 个，卡上 \(projectRows) 行、写着还有 \(projectMore) 个") }
        if let c = projectsCard, !c.actions.isEmpty || c.rows.contains(where: { !$0.actions.isEmpty }) { problems.append("「\(L.projects.title)」卡上不该有按钮") }
        let projectTitles = L.items(sec(L.projects)?.body ?? [], items: L.projects.items).map(\.title)
        for r in projectsCard?.rows ?? [] where !projectTitles.contains(r.title) { problems.append("卡上的项目「\(r.title)」不在文档的「\(L.projects.title)」里") }
        // 找过你的：卡上列的 + 「还有 N 条在日报里」= 文档里的条数；卡上没有按钮
        let inboxN = sec(L.inbox)?.count ?? 0
        let inboxCard = cards.first { $0.id == DreamCardID.inbox }
        let inboxMore = (inboxCard?.note ?? "").firstMatch(of: #/还有 (\d+) 条在日报里/#).flatMap { Int($0.1) } ?? 0
        if (inboxCard?.rows.count ?? 0) + inboxMore != inboxN { problems.append("「\(L.inbox.title)」文档里 \(inboxN) 条，卡上 \(inboxCard?.rows.count ?? 0) 行、写着还有 \(inboxMore) 条") }
        if let c = inboxCard, !c.actions.isEmpty || c.rows.contains(where: { !$0.actions.isEmpty }) { problems.append("「\(L.inbox.title)」卡上不该有按钮") }
        let pairs: [(DreamReportSection, String)] = [(L.done, DreamCardID.done), (L.tracking, DreamCardID.tracking)]
        for (s, id) in pairs {
            let n = sec(s)?.count ?? 0
            let rows = cards.first { $0.id == id }?.rows.count ?? 0
            if n != rows { problems.append("「\(s.title)」文档里 \(n) 件，卡上 \(rows) 件") }
        }
        return problems
    }

    /// 文档和元信息说的是不是同一批事（周报凭元信息汇、设置页凭元信息画）：要你接着办的、今天做了什么（件数和每件的标题、先后）、办完的件数
    static func consistency(_ md: String, meta: ReportMeta) -> [String] {
        typealias L = DreamReportLayout
        var problems: [String] = []
        let secs = sections(md)
        func titles(_ s: DreamReportSection) -> [String] { L.items(secs.first { $0.title == s.title }?.body ?? [], items: s.items).map(\.title) }
        if titles(L.todo) != meta.todo.map(\.title) { problems.append("「\(L.todo.title)」文档和元信息对不上") }
        if let work = meta.work, titles(L.today) != work.map(\.title) { problems.append("「\(L.today.title)」文档 \(titles(L.today).count) 件，元信息 \(work.count) 件，或者先后不一样") }
        let done = secs.first { $0.title == L.done.title }?.count ?? 0
        if done != meta.done.count { problems.append("「\(L.done.title)」文档 \(done) 件，元信息 \(meta.done.count) 件") }
        return problems
    }
}

// MARK: - 卡片（TapKite 写，和文档出自同一份数据）

enum DreamReportCards {
    static func json(_ card: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func block(_ card: [String: Any]) -> String { "```tapkite\n" + json(card) + "\n```" }

    /// 一件事项的两个按钮（清单里的一行）：接着聊这件（开新对话，开场话 TapKite 拼好）、看这件（打开事项文件）
    static func matterActions(_ id: String) -> [[String: Any]] {
        [["title": "预览摘要并新建对话…", "do": "open", "style": "normal", "url": AICardProtocol.matterChatLink(id)],
         ["title": "看这件", "do": "open", "style": "tertiary", "url": AICardProtocol.matterLink(id)]]
    }

    /// 「记忆的改动」那张卡最多列几条
    static let memoryLimit = 5

    /// 记忆改动的一行：标题是那条记忆，小字「改了什么 · 为什么」；看那次对话（依据的那份记录还在才有）、看这条记忆（记忆页里选中它）、撤销
    static func memoryRow(_ m: DreamMemoryLine, _ i: Int, of n: Int) -> [String: Any] {
        var sub = m.change + (m.what.isEmpty ? "" : "：" + m.what) + " · " + (m.why.isEmpty ? "没有说明原因" : m.why)
        let live = m.conversations.first(where: \.exists)
        if live == nil, m.goneConversations > 0 || m.conversations.contains(where: { !$0.exists }) { sub += " · 那次对话的记录已经不在了" }
        var actions: [[String: Any]] = []
        if let c = live { actions.append(["title": DreamReportLayout.memoryConvLink, "do": "open", "url": AICardProtocol.conversationLink(c.id)]) }
        if !m.change.contains("删") { actions.append(["title": "看这条记忆", "do": "open", "style": "tertiary", "url": AICardProtocol.memoryLink(m.memoryKey)]) }
        actions.append(["title": "撤销", "do": "agent", "style": "tertiary", "done": "已撤销",
                        "say": "撤销后台整理对" + (m.candidate ? "候选「\(m.file)」" : "记忆 \(m.file) ") + "的改动"])
        var row: [String: Any] = ["title": oneLine(m.shownTitle) + (m.candidate ? "（候选）" : ""), "sub": oneLine(sub), "actions": actions]
        if let num = DreamReportLayout.rowNumber(i, of: n) { row["icon"] = num }
        return row
    }

    /// 要你接着办的一件的按钮，按 TapKite 按记录定的那种分：
    /// - 接着办（tapkite://resume/<对话 id>：在后台接回那份对话、发一句接着做）+ 不起眼的「打开对话」+「不用了」
    /// - 去拍板 / 接着聊（tapkite://conversation/<对话 id>：打开那份对话拿到手边）+「不用了」
    /// 那份对话的记录已经不在了：没有接着办 / 打开的按钮可点（点了也接不上），只留「不用了」——确认卡没有主按钮时协议会补一个「确认」，所以「不用了」当主按钮
    static func todoActions(_ t: DreamTodo) -> [[String: Any]] {
        let dismiss: [String: Any] = ["title": "不用了", "do": "open", "style": "tertiary", "url": AICardProtocol.dismissLink(t.conversation), "done": "已不再提醒"]
        guard t.ref?.exists ?? true else { var d = dismiss; d["style"] = "primary"; return [d] }
        switch t.action {
        case .resume:
            return [["title": t.action.button, "do": "open", "style": "primary", "url": AICardProtocol.resumeLink(t.conversation)],
                    ["title": DreamReportLayout.openLink, "do": "open", "style": "tertiary", "url": AICardProtocol.conversationLink(t.conversation)],
                    dismiss]
        case .decide, .chat:
            return [["title": t.action.button, "do": "open", "style": "primary", "url": AICardProtocol.conversationLink(t.conversation)], dismiss]
        }
    }

    /// 今天做了什么的一件：每次对话一个「接着聊」（一次叫「接着聊」，几次的带时间，最多 3 个；记录不在了的不放），属于事项的再给「看这件」；
    /// 对话都不在了、又不属于事项的，给「在日报里看」。这张是报告（结果卡），按钮都只是去看、去聊，没有白底的主按钮
    static func workActions(_ w: DreamWork, report name: String) -> [[String: Any]] {
        let live = w.conversations.filter(\.exists)
        var out: [[String: Any]] = live.prefix(3).map { c in
            ["title": live.count == 1 ? DreamReportLayout.chatLink : "\(DreamReportLayout.chatLink) · \(DreamDates.stamp(c.started))", "do": "open",
             "style": "normal", "url": AICardProtocol.conversationLink(c.id)]
        }
        if let m = w.matter { out.append(["title": "看这件", "do": "open", "style": out.isEmpty ? "normal" : "tertiary", "url": AICardProtocol.matterLink(m)]) }
        if out.isEmpty { out.append(["title": "在日报里看", "do": "open", "style": "normal", "url": AICardProtocol.dailyLink(name, section: DreamReportLayout.today.anchor)]) }
        return out
    }

    /// 找过你的：一张清单卡，一条一行（谁 · 在哪；小字是什么时候、说了什么、等你做什么），不放按钮；多了只列前几条，其余写「还有 N 条在日报里」
    static func inboxCard(_ items: [DreamInboxLine]) -> [String: Any]? {
        guard !items.isEmpty else { return nil }
        let shown = Array(items.prefix(DreamReportLayout.inboxRows))
        let rows: [[String: Any]] = shown.enumerated().map { i, m in
            var sub = [m.at, oneLine(m.said)].filter { !$0.isEmpty }.joined(separator: " · ")
            if m.waiting { sub += " · 等你：" + oneLine(m.need) + (m.due.isEmpty ? "" : "（最晚 \(oneLine(m.due))）") }
            if let id = m.matter { sub += " · 已记成事项「\(m.matterTitle ?? id)」" }
            var row: [String: Any] = ["title": m.who + (m.place.isEmpty ? "" : "（\(oneLine(m.place))）"), "sub": sub]
            if let n = DreamReportLayout.rowNumber(i, of: shown.count) { row["icon"] = n }
            return row
        }
        let more = items.count - shown.count
        return ["id": DreamCardID.inbox, "type": "list", "icon": "bubble.left.and.bubble.right", "title": DreamReportLayout.inbox.title,
                "note": more > 0 ? "先列 \(shown.count) 条，还有 \(more) 条在日报里" : "\(items.count) 条", "rows": rows]
    }

    /// 点了「建这条任务」交回助手的那句话：让它照这条建议用 tapkite_task_create 提出来（建不建还是 TapKite 的确认卡说了算）。
    /// 那一轮看不到整理时读的那些对话，做什么、什么时候、依据、怎么查都写在这里
    static func taskIdeaSay(_ t: DreamTaskIdea) -> String {
        var s = "建一条自动任务：用 tapkite_task_create 提出来（要盯着条件的写探针脚本；这条任务和这份日报的对话无关，thread 不用写）。"
        s += "做什么：\(t.what)。什么时候：\(t.when)。为什么：\(t.why)。"
        if !t.how.isEmpty { s += "怎么查：\(t.how)。" }
        return s + "提出以后 TapKite 会放一张确认卡，写着确切的做什么、什么时候，用户点了才建：一句话请他去点。写不出能跑通的探针就直说卡在哪，不要建一条永远不会命中的任务。"
    }

    /// 日报的一组卡片，按显示的先后（要用户动手的在最上面）：要你接着办的每件一张（最多 cardLimit 张）→ 日报入口（件数、「还有 N 件」、打开日报 / 周报）
    /// → 今天做了什么最要紧的几件各一张（四样 + 接着聊）→ 办完的 → 在跟的 → 技能草稿 → 建议建的自动任务 → 记忆的改动。「这一轮整理」那张撤销卡由调用方接在后面
    static func daily(_ r: DailyReport) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for t in r.onCards {
            var note: [String] = []
            if let m = t.matterTitle ?? t.matter { note.append("事项：" + m) }
            if let s = t.since { note.append(s) }
            // 先一句关键的话，再是四样；第四样是哪个按钮、点了会怎样（和底部的按钮一致）
            var kv: [[String]] = t.point.isEmpty ? [] : [["关键", oneLine(t.point)]]
            kv += [["你当时要的", oneLine(t.wanted)], ["做到哪一步", oneLine(t.progress)],
                   ["为什么停了", oneLine(t.stopped)], [t.action.field, oneLine(t.action.line(t.resume))]]
            if let h = t.hint { kv.append(["提醒", oneLine(h)]) }
            if let ref = t.ref, !ref.exists { kv.append(["对话", DreamReportLayout.convGone]) }
            var card: [String: Any] = [
                "id": DreamCardID.todo(t.conversation), "type": "confirm", "need": false,
                "icon": "arrow.uturn.forward", "title": t.title, "kv": kv, "actions": todoActions(t),
            ]
            if !note.isEmpty { card["note"] = note.joined(separator: " · ") }
            out.append(card)
        }
        // 日报入口：每一类只报数和最要紧的一件（具体的在上下那几张卡里一件一行），不把几件的标题用顿号接成一句；
        // 卡上放不下的写清「先列 4 件，还有 2 件在日报里」，点了跳到那一段
        func first(_ titles: [String], _ n: Int) -> String { titles.first.map { "「\(oneLine($0))」" + (n > 1 ? "等 \(n) 件" : "") } ?? "" }
        func more(_ shown: Int, _ rest: Int) -> String { "先列 \(shown) 件，还有 \(rest) 件在日报里" }
        var rows: [[String: Any]] = []
        var todoRow: [String: Any] = ["title": r.todo.isEmpty ? "没有要你接着办的" : "要你接着办 \(r.todo.count) 件",
                                      "sub": r.todo.isEmpty ? "都收尾了" : r.moreCount > 0 ? more(r.onCards.count, r.moreCount) : "最要紧的是" + first(r.todo.map(\.title), 1)]
        if r.moreCount > 0 { todoRow["actions"] = [["title": "在日报里看", "do": "open", "url": AICardProtocol.dailyLink(r.name, section: DreamReportLayout.todo.anchor)]] }
        rows.append(todoRow)
        let work = r.work
        var workRow: [String: Any] = ["title": "今天做了 \(work.count) 件",
                                      "sub": work.isEmpty ? "今天没有新的对话" : r.moreWork > 0 ? more(r.workOnCards.count, r.moreWork) : "最要紧的是" + first(r.workOnCards.map(\.title), 1)]
        if r.moreWork > 0 { workRow["actions"] = [["title": "在日报里看", "do": "open", "url": AICardProtocol.dailyLink(r.name, section: DreamReportLayout.today.anchor)]] }
        rows.append(workRow)
        rows.append(["title": "这一轮办完 \(r.done.count) 件", "sub": r.done.isEmpty ? "没有" : first(r.done.map(\.title), r.done.count)])
        rows.append(["title": "在跟、今天没动 \(r.tracking.count) 件", "sub": r.tracking.isEmpty ? "没有" : first(r.tracking.map(\.title), r.tracking.count)])
        // 找过你的：这一轮查了才有这一行
        if r.inboxScanned || !r.inbox.isEmpty {
            let waiting = r.inbox.filter(\.waiting).count
            rows.append(["title": "找过你的 \(r.inbox.count) 条", "sub": r.inbox.isEmpty ? "没有" : waiting > 0 ? "\(waiting) 条等你回话或动手" : "都只是知会，不用你动手"])
        }
        var actions: [[String: Any]] = [["title": "打开日报", "do": "open", "style": "primary", "url": AICardProtocol.dailyLink(r.name)]]
        if let w = r.weekly { actions.append(["title": "打开周报", "do": "open", "url": AICardProtocol.weeklyLink(w)]) }
        out.append(["id": DreamCardID.report, "type": "object", "icon": "doc.text", "title": "日报 · \(DreamDates.short(r.date))（\(DreamDates.weekday(r.date))）",
                    "rows": rows, "actions": actions])
        if let c = inboxCard(r.inbox) { out.append(c) }
        // 今天做了什么：最要紧的几件各一张（四样 + 那几次对话的「接着聊」）；属于哪件事项、几点的写在标题旁。
        // 做了的事只是报告：结果卡（object 带键值），不是确认卡——没有琥珀点和描边、不等你拍板；还没完的那部分在「要你接着办的」那张里
        var ids = Set<String>()
        for w in r.workOnCards {
            var note: [String] = []
            if let m = w.matterTitle ?? w.matter { note.append("事项：" + m) }
            if let s = w.started { note.append(DreamDates.stamp(s)) }
            if let n = w.todo { note.append("还没完，见要你接着办的第 \(n) 件") }
            let kv = w.storyLines.map { [$0.label, oneLine($0.text)] }
            // id 按第一次对话起（两件共用一次对话时后一件加序号，不撞）
            var id = w.conversations.first.map { DreamCardID.work($0.id) } ?? DreamCardID.workPrefix + "\(ids.count + 1)"
            if ids.contains(id) { id += "-\(ids.count + 1)" }
            ids.insert(id)
            out.append(["id": id, "type": "object", "icon": "text.bubble", "title": w.title,
                        "note": note.joined(separator: " · "), "kv": kv, "actions": workActions(w, report: r.name)])
        }
        // 其它项目的进展：一张清单卡，一个项目一行，不放按钮（只汇报）
        if let c = DreamProjectsText.card(r.projects) { out.append(c) }
        if !r.done.isEmpty {
            out.append(["id": DreamCardID.done, "type": "object", "icon": "checkmark.circle", "title": "这一轮办完的", "note": "\(r.done.count) 件",
                        "rows": r.done.enumerated().map { i, d -> [String: Any] in
                            var row: [String: Any] = ["title": d.kind == .matter ? "事项「\(d.title)」" : d.title,
                                                      "sub": oneLine((d.kind == .notTodo ? "不用接着办：" : "") + d.evidence)]
                            if let n = DreamReportLayout.rowNumber(i, of: r.done.count) { row["icon"] = n }
                            // 依据在另一份对话里：点开看（判断错了一眼就看得出）
                            if let ref = d.ref { row["actions"] = [["title": "看依据", "do": "open", "url": AICardProtocol.conversationLink(ref)]] }
                            // 判断不用接着办的：判断错了，点开那份对话接着说一句就行（对话有了新的一轮，下一轮照新的重新看）
                            else if d.kind == .notTodo, let c = d.conversation { row["actions"] = [["title": DreamReportLayout.openLink, "do": "open", "url": AICardProtocol.conversationLink(c)]] }
                            else if let m = d.matter, d.kind == .matter { row["actions"] = [["title": "看这件", "do": "open", "url": AICardProtocol.matterLink(m)]] }
                            return row
                        }])
        }
        if !r.tracking.isEmpty {
            out.append(["id": DreamCardID.tracking, "type": "list", "icon": "clock", "title": "在跟、今天没动的",
                        "rows": r.tracking.enumerated().map { i, t -> [String: Any] in
                            var sub = "结果：" + (t.outcome.isEmpty ? "还没有结果" : t.outcome)
                            if let w = t.waitingOn, !w.isEmpty { sub += " · 在等" + w }
                            if let c = t.checked, !c.isEmpty { sub += " · 去看了一眼：" + c }
                            sub += " · " + (t.last.map { "上次进展 " + DreamDates.short($0) } ?? "还没有进展")
                            var row: [String: Any] = ["title": t.title, "sub": oneLine(sub), "actions": matterActions(t.id)]
                            if let n = DreamReportLayout.rowNumber(i, of: r.tracking.count) { row["icon"] = n }
                            return row
                        }])
        }
        for s in r.skills {
            out.append(["id": DreamCardID.skill(s.name), "type": "confirm", "need": false, "title": s.title, "body": s.body,
                        "kv": [["触发场景", s.trigger.isEmpty ? "—" : s.trigger], ["包含的脚本", s.scripts.isEmpty ? "没有" : s.scripts]],
                        "actions": [["title": "采用", "do": "agent", "style": "primary", "done": "已采用",
                                     "say": "采用技能草稿 \(s.name)：\(AgentMemory.adoptSkillSteps(s.name))"],
                                    ["title": "不要", "do": "agent", "style": "tertiary", "done": "已删掉", "say": "删掉技能草稿 \(s.name)"]]])
        }
        for t in r.taskIdeas {
            out.append(["id": DreamCardID.task(t.key), "type": "confirm", "need": false, "icon": "clock.arrow.circlepath",
                        "title": "这件事交给自动任务盯着？", "body": t.why,
                        "kv": [["做什么", t.what], ["什么时候", t.when]],
                        // 只有一个按钮：不想建就不点，这条建议只提这一次（State.suggestedTasks），不用再点一下「不用」
                        "actions": [["title": "建这条任务", "do": "agent", "style": "primary", "busy": "在准备…", "done": "提出来了", "say": taskIdeaSay(t)]]])
        }
        if !r.memory.isEmpty {
            let shown = Array(r.memory.prefix(memoryLimit))
            var card: [String: Any] = ["id": DreamCardID.memory, "type": "list", "icon": "brain", "title": "记忆的改动",
                                       "rows": shown.enumerated().map { i, m -> [String: Any] in memoryRow(m, i, of: shown.count) }]
            // 标题旁的条数和行数一致；放不下的写清先列几条、还有几条在日报里
            card["note"] = r.memory.count > memoryLimit ? "先列 \(memoryLimit) 条，还有 \(r.memory.count - memoryLimit) 条在日报里" : "\(r.memory.count) 条"
            out.append(card)
        }
        return out
    }
}

// MARK: - 周报

enum DreamWeekly {
    /// 这一周的对话最多列几次（多的写「还有 N 次」）
    static let conversationLimit = 3
    /// 每件事项「做了什么」最多列几件（多的写「还有 N 件，在每天的日报里」）
    static let didLimit = 6

    /// 「照你说的做」这一类的取舍：一周里每件都这么写，汇成周报时不算「关键的取舍」
    static func plainChoice(_ s: String) -> Bool {
        ["按你说的", "照你说的", "直接做了", "你定的", "你说的直接"].contains { s.contains($0) }
    }

    /// 由这一周的日报（元信息里每件工作的四样和对话、办完的、要你接着办的）和事项（这一周的进度）汇成。TapKite 自己汇（不再问模型）：
    /// 因为什么 = 这一周第一件工作的起因；做了什么 = 这一周每件工作的标题（概括，不是七天的流水）；取舍 = 不是「照你说的做」的那几句；
    /// 结果和收益 = 周初 → 现在；对话 = 最要紧的几次（记录现在还在不在由 exists 现查）。以前的日报没有每件工作的四样：那几天按「今天的关键变化」少讲。
    /// open：现在还要你接着办的（最近一份日报的）；dailies：这一周的日报元信息；
    /// extra：出周报的这一轮自己的日报里每件工作（周一凌晨那份日报讲的是周日的事，它的日期已经在下一周了）
    static func build(name: String, start: Date, end: Date, matters: [Matter], dailies: [ReportMeta], open: [ReportTodoLine],
                      exists: (UUID) -> Bool = { _ in true }, extra: [DreamWork] = [], extraProjects: [DreamProject] = []) -> WeeklyReport {
        let from = DreamDates.day(start), to = DreamDates.day(end)
        var w = WeeklyReport(name: name, start: start, end: end)
        let days = dailies.filter { $0.kind == .daily && $0.date >= start && $0.date < end }.sorted { $0.date < $1.date }
        let known = Set(matters.map(\.id))
        // 这一周每件工作：按事情是哪天做的（对话最后有动静的时间）算哪一周——凌晨的日报讲的是前一天的事：周一那份里周日的事归上一周，
        // 下周一那份里周日的事归这一周；按日报的先后；对话的「记录在不在」按现在的
        func inWeek(_ x: DreamWork) -> Bool { x.last.map { $0 >= start && $0 < end } ?? true }
        let works: [DreamWork] = (days.flatMap { $0.work ?? [] } + extra).filter(inWeek).map { x in
            var y = x
            y.conversations = x.conversations.map { var c = $0; c.exists = exists(c.id); return c }
            return y
        }
        for m in MatterStore.sorted(matters) {
            let entries = m.progress.filter { $0.date >= from && $0.date < to }
            let mine = works.filter { $0.matter == m.id }
            guard !entries.isEmpty || !mine.isEmpty else { continue }
            var wm = WeeklyMatter(id: m.id, title: m.title, summary: m.summary, status: m.status, entries: entries,
                                  stage: m.stage, next: m.next, waitingOn: m.waitingOn,
                                  problem: m.problem, goal: m.goal, approach: m.approach, outcome: m.outcome)
            wm.why = mine.first?.why ?? (m.problem.isEmpty ? m.summary : m.problem)
            var titles: [String] = []
            for x in mine where !titles.contains(x.title) { titles.append(x.title) }
            wm.didList = titles
            var choices: [String] = []
            for c in mine.compactMap(\.choice) where !plainChoice(c) && !choices.contains(c) { choices.append(c) }
            wm.choice = choices.isEmpty ? (mine.contains { $0.choice != nil } ? "都是照你说的直接做的" : nil) : choices.prefix(2).joined(separator: "；")
            // 对话：记录还在的、最要紧的几件工作的对话在前（不在了的点不开，排在「还有 N 次」里），列出来的按时间排
            var refs: [(DreamConvRef, Int)] = []
            for x in mine { for c in x.conversations where !refs.contains(where: { $0.0.id == c.id }) { refs.append((c, x.weight)) } }
            let ranked = refs.sorted { a, b in
                a.0.exists != b.0.exists ? a.0.exists : a.1 != b.1 ? a.1 > b.1 : a.0.started < b.0.started
            }.map(\.0)
            wm.conversations = Array(ranked.prefix(conversationLimit)).sorted { $0.started < $1.started }
            wm.moreConversations = max(0, ranked.count - conversationLimit)
            // 这一周「结果和收益」从哪到哪：这一周第一份写到它的日报里、整理前的样子（那天新记下的就是这一周才有的）；
            // 每天的变化是那几份日报里记下的「今天的关键变化」
            let lines = days.flatMap { d in (d.matters ?? []).filter { $0.id == m.id }.map { (d.date, $0) } }
            if let first = lines.first?.1 {
                if let before = first.outcomeBefore { wm.outcomeFrom = before } else { wm.newThisWeek = true }
            } else if let created = m.created, created >= from, created < to {
                wm.newThisWeek = true
            }
            wm.days = lines.filter { !$0.1.change.isEmpty }.map { MatterProgress(date: DreamDates.day($0.0), text: $0.1.change) }
            // 最后一份日报之后才发生的（周末的事，周一这一轮才记下）：还没有哪份日报总结过，用那几条进度
            if let lastDay = wm.days.last?.date {
                wm.days += entries.filter { $0.date > lastDay && !$0.isCheck }
            }
            // 以前的日报没有每件工作的四样：「做了什么」用那几天的关键变化（再没有就是这一周的进度），少讲但不报错
            if wm.didList.isEmpty {
                let said = (wm.days.isEmpty ? entries.filter { !$0.isCheck } : wm.days).map(\.text)
                wm.didList = said.suffix(didLimit).map(oneLine)
            }
            w.matters.append(wm)
        }
        // 零散的事：没归到事项的（或那件事项已经不在了的），同一件只列一次
        var seenOther = Set<String>()
        for x in works where x.matter.map({ !known.contains($0) }) ?? true {
            let key = x.title + (x.conversations.first?.id.uuidString ?? "")
            if seenOther.insert(key).inserted { w.other.append(x) }
        }
        var seen = Set<String>()
        for d in days.flatMap(\.done) where seen.insert(d.kind.rawValue + d.title).inserted && d.kind != .notTodo { w.done.append(d) }
        for m in matters where m.status == .waiting {
            w.stuck.append(WeeklyStuck(title: m.title, why: "在等：" + (m.waitingOn ?? "（没写在等谁）") + (m.lastProgress.map { " · 上次进展 " + DreamDates.short($0) } ?? ""), matter: m.id))
        }
        for t in open { w.stuck.append(WeeklyStuck(title: t.title, why: "要你接着办：" + t.stopped, matter: t.matter)) }
        w.dailies = days.map { ($0.name, $0.headline) }
        // 其它项目：这一周每份日报里的那几条 + 出周报的这一轮自己的，按项目合起来
        w.projects = DreamProjectsText.weekly(dailies: days, extra: extraProjects, start: start, end: end)
        return w
    }

    /// 周报卡上最多列几件事项（每件一行：这一周的结果从哪到哪、「接着聊这件」）
    static let matterRows = 4

    static func cards(_ w: WeeklyReport) -> [[String: Any]] {
        let listed = Array(w.matters.prefix(matterRows))
        var rows: [[String: Any]] = listed.enumerated().map { i, m in
            // 做了哪些只报最要紧的一件和件数（一件一行的在周报里）
            let did = m.didList.first.map { "做了：「\(oneLine($0))」" + (m.didList.count > 1 ? "等 \(m.didList.count) 件" : "") + " · " } ?? ""
            var row: [String: Any] = ["title": m.title, "sub": oneLine(did + "结果：" + DreamReportText.weeklyOutcome(m)),
                                      "actions": [DreamReportCards.matterActions(m.id)[0]]]
            if let n = DreamReportLayout.rowNumber(i, of: listed.count) { row["icon"] = n }
            return row
        }
        if w.matters.count > matterRows {
            rows.append(["title": "还有 \(w.matters.count - matterRows) 件事项有进展", "sub": oneLine(w.matters.dropFirst(matterRows).map(\.title).joined(separator: "、"))])
        }
        if w.matters.isEmpty { rows.append(["title": "这一周没有事项有进展", "sub": "—"]) }
        if !w.other.isEmpty {
            rows.append(["title": "零散的事 \(w.other.count) 件", "sub": oneLine(w.other.map(\.title).joined(separator: "、")),
                         "actions": [["title": "在周报里看", "do": "open", "url": AICardProtocol.weeklyLink(w.name) + "#" + DreamReportLayout.weekOther.anchor]]])
        }
        // 其它项目：只报个数、哪几个，最要紧那个交付到了哪（没有按钮）；没有就不写这一行
        if !w.projects.isEmpty {
            let lead = w.projects.first { !$0.deliveries.isEmpty }.map { " · \($0.name)：\($0.deliveries.last!.text)" } ?? ""
            rows.append(["title": "其它项目 \(w.projects.count) 个有进展",
                         "sub": oneLine(w.projects.prefix(3).map(\.name).joined(separator: "、") + (w.projects.count > 3 ? " 等" : "") + lead)])
        }
        rows.append(["title": "这一周办完 \(w.done.count) 件", "sub": w.done.isEmpty ? "没有" : oneLine(w.done.map(\.title).joined(separator: "、"))])
        rows.append(["title": "还卡着 \(w.stuck.count) 件", "sub": w.stuck.isEmpty ? "没有" : oneLine(w.stuck.map(\.title).joined(separator: "、"))])
        return [["id": DreamCardID.weekly, "type": "object", "icon": "calendar", "title": "周报 · \(w.name)", "rows": rows,
                 "actions": [["title": "打开周报", "do": "open", "style": "primary", "url": AICardProtocol.weeklyLink(w.name)]]]]
    }
}

// MARK: - 落盘与读取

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

final class ReportStore {
    static var shared = ReportStore()
    let root: URL

    init(root: URL = AgentMemory.root) { self.root = root }

    var dailyDir: URL { root.appendingPathComponent("daily", isDirectory: true) }
    var weeklyDir: URL { root.appendingPathComponent("weekly", isDirectory: true) }
    /// 打开日报时写的网页（不在任何 git 仓库里）
    var viewDir: URL { AgentMemory.metadata(in: root).appendingPathComponent("view", isDirectory: true) }

    func dir(_ kind: ReportKind) -> URL { kind == .daily ? dailyDir : weeklyDir }
    func markdownURL(_ kind: ReportKind, _ name: String) -> URL { dir(kind).appendingPathComponent(name + ".md") }
    func metaURL(_ kind: ReportKind, _ name: String) -> URL { dir(kind).appendingPathComponent(name + ".json") }

    /// 概览、全文查找、原文阅读和卡片跳转共用同一路径。只读当前报告目录内的普通文件。
    /// 指定根目录本身可以搬家，目录里的链接不能把读取引到另一份资料。
    private func readFile(_ kind: ReportKind, _ name: String, suffix: String) -> Data? {
        guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0) else { return nil }
        let folder = Darwin.open(dir(kind).path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        defer { Darwin.close(folder) }
        let file = openat(folder, name + suffix, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    func readMarkdown(_ kind: ReportKind, _ name: String) -> String? {
        readFile(kind, name, suffix: ".md").flatMap { String(data: $0, encoding: .utf8) }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// 日报的名字：那天的日期；同一天已经有了就加 -2、-3
    func nextDailyName(for date: Date) -> String {
        let day = DreamDates.day(date)
        let fm = FileManager.default
        if !fm.fileExists(atPath: markdownURL(.daily, day).path) { return day }
        var n = 2
        while fm.fileExists(atPath: markdownURL(.daily, "\(day)-\(n)").path) { n += 1 }
        return "\(day)-\(n)"
    }

    /// 落盘：先校验文档结构（问题记日志，不拦：宁可出一份有瑕疵的，也不让用户什么都看不到），再写文档和元信息
    @discardableResult
    func save(markdown: String, meta: ReportMeta) -> [String] {
        let problems = DreamReportText.validate(markdown, kind: meta.kind)
        try? FileManager.default.createDirectory(at: dir(meta.kind), withIntermediateDirectories: true)
        try? markdown.write(to: markdownURL(meta.kind, meta.name), atomically: true, encoding: .utf8)
        if let data = try? Self.encoder.encode(meta) { try? data.write(to: metaURL(meta.kind, meta.name), options: .atomic) }
        return problems
    }

    /// 全部日报和周报，按日期倒序（同一天的周报排在日报后面）。recordExists：那份对话记录还在不在
    func list(recordExists: (UUID) -> Bool = { _ in false }) -> [ReportListing] {
        var out: [ReportListing] = []
        for kind in [ReportKind.daily, .weekly] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir(kind).path)) ?? []).filter { $0.hasSuffix(".json") }
            for n in names {
                guard let meta = meta(kind, String(n.dropLast(5))) else { continue }
                out.append(ReportListing(meta: meta, markdownURL: markdownURL(kind, meta.name),
                                         cardsAvailable: meta.conversation.map(recordExists) ?? false))
            }
        }
        return out.sorted { a, b in
            if a.meta.date != b.meta.date { return a.meta.date > b.meta.date }
            if a.meta.kind != b.meta.kind { return a.meta.kind == .daily }
            return a.meta.name.compare(b.meta.name, options: .numeric) == .orderedDescending
        }
    }

    func meta(_ kind: ReportKind, _ name: String) -> ReportMeta? {
        guard let data = readFile(kind, name, suffix: ".json"),
              let meta = try? Self.decoder.decode(ReportMeta.self, from: data),
              meta.kind == kind, meta.name == name else { return nil }
        return meta
    }

    /// 读一份：文档 + 元信息
    func load(_ kind: ReportKind, _ name: String) -> (markdown: String, meta: ReportMeta)? {
        guard let meta = meta(kind, name), let md = readMarkdown(kind, name) else { return nil }
        return (md, meta)
    }

    /// 这一周（start ..< end）的日报元信息
    func metas(_ kind: ReportKind, from start: Date, to end: Date) -> [ReportMeta] {
        list().map(\.meta).filter { $0.kind == kind && $0.date >= start && $0.date < end }
    }

    /// 某一份的卡片：凭记录 id 去对话记录里取。没记录 id、记录不在了，如实返回「卡片不可用」
    static func cards(_ meta: ReportMeta, record: (UUID) -> ConversationRecord?) -> ReportCards {
        guard let id = meta.conversation else { return .unavailable("这一份没存对话记录（当时没开「保存语音与对话记录」），只有文档") }
        guard let rec = record(id) else { return .unavailable("那份对话记录已经不在了（删掉了），只有文档") }
        return .available(DreamCards.extract(rec))
    }

    /// 打开日报 / 周报 / 事项时写的网页：返回要打开的文件。anchor：跳到哪一段（卡片上「还有 N 件」→ pending）。
    /// 文件网址带 #锚 交给系统打开时锚会丢：带锚的另写一个只做跳转的小页
    func viewFile(kind: ReportKind, name: String, anchor: String? = nil) -> URL? {
        guard let md = readMarkdown(kind, name) else { return nil }
        return writeView(name: kind.rawValue + "-" + name, title: (kind == .daily ? "日报 " : "周报 ") + name, markdown: md, anchor: anchor)
    }

    func viewFile(matter id: String, in store: MatterStore) -> URL? {
        guard MatterFile.validID(id), let text = try? String(contentsOf: store.url(id), encoding: .utf8) else { return nil }
        let m = MatterFile.parse(text, id: id)
        // 事项文件开头的 frontmatter 换成几行字，网页里好读
        var md = "# \(m.title)\n\n"
        if !m.summary.isEmpty { md += "> \(m.summary)\n\n" }
        md += "- 状态：\(m.status.label)\n- 现在：\(m.stage.isEmpty ? "—" : m.stage)\n- 下一步：\(m.next.isEmpty ? "—" : m.next)\n"
        if let w = m.waitingOn, !w.isEmpty { md += "- 在等：\(w)\n" }
        if let c = m.nextCheck { md += "- 下次去看：\(c)\n" }
        if let p = m.project { md += "- 项目档案：\(p)\n" }
        var body = text
        if body.hasPrefix("---"), let r = body.range(of: "\n---", range: body.index(body.startIndex, offsetBy: 3)..<body.endIndex) {
            body = String(body[r.upperBound...])
        }
        md += "\n" + body
        return writeView(name: "matter-" + id, title: m.title, markdown: md, anchor: nil)
    }

    private func writeView(name: String, title: String, markdown: String, anchor: String?) -> URL? {
        try? FileManager.default.createDirectory(at: viewDir, withIntermediateDirectories: true)
        let page = viewDir.appendingPathComponent(name + ".html")
        guard (try? ReportHTML.page(title: title, markdown: markdown).write(to: page, atomically: true, encoding: .utf8)) != nil else { return nil }
        guard let a = anchor, a.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), !a.isEmpty else { return page }
        let jump = viewDir.appendingPathComponent(name + "--" + a + ".html")
        let html = "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0; url=\(page.lastPathComponent)#\(a)\"><a href=\"\(page.lastPathComponent)#\(a)\">打开</a>"
        return (try? html.write(to: jump, atomically: true, encoding: .utf8)) != nil ? jump : page
    }
}

// MARK: - 文档 → 网页（只认日报、事项里用到的那几样写法）

enum ReportHTML {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 行内：**粗体**、`代码`、网址；[字](tapkite://…) 浏览器里点不了（TapKite 自己的地址，系统不认），只留字
    static func inline(_ s: String) -> String {
        var t = escape(s)
        t = t.replacing(#/\[([^\]]+)\]\((tapkite:\/\/[^)\s]+)\)/#) { String($0.1) }
        // 正则写成字符串：字面量里的 *​/ 会被当成块注释的结尾
        if let bold = try? Regex("\\*\\*(.+?)\\*\\*", as: (Substring, Substring).self) {
            t = t.replacing(bold) { "<strong>\($0.1)</strong>" }
        }
        t = t.replacing(#/`([^`]+)`/#) { "<code>\($0.1)</code>" }
        t = t.replacing(#/(https?:\/\/[^\s<>（）「」，。]+)/#) { "<a href=\"\($0.1)\">\($0.1)</a>" }
        return t
    }

    static func page(title: String, markdown: String) -> String {
        var body = ""
        var listDepth = 0
        func closeLists(to depth: Int) { while listDepth > depth { body += "</ul>"; listDepth -= 1 } }
        var para: [String] = []
        func flushPara() { if !para.isEmpty { body += "<p>" + para.map(inline).joined(separator: "<br>") + "</p>\n"; para = [] } }
        for raw in markdown.components(separatedBy: "\n") {
            let indent = raw.prefix { $0 == " " }.count
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushPara(); closeLists(to: 0); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushPara()
                let depth = indent / 2 + 1
                while listDepth < depth { body += "<ul>"; listDepth += 1 }
                closeLists(to: depth)
                body += "<li>" + inline(String(line.dropFirst(2))) + "</li>\n"
                continue
            }
            closeLists(to: 0)
            if line.hasPrefix("### ") { flushPara(); body += "<h3>" + inline(String(line.dropFirst(4))) + "</h3>\n"; continue }
            if line.hasPrefix("## ") {
                flushPara()
                let t = String(line.dropFirst(3))
                let key = t.split(separator: "（").first.map(String.init) ?? t
                let id = DreamReportText.anchors[key].map { " id=\"\($0)\"" } ?? ""
                body += "<h2\(id)>" + inline(t) + "</h2>\n"
                continue
            }
            if line.hasPrefix("# ") { flushPara(); body += "<h1>" + inline(String(line.dropFirst(2))) + "</h1>\n"; continue }
            if line.hasPrefix("> ") { flushPara(); body += "<blockquote>" + inline(String(line.dropFirst(2))) + "</blockquote>\n"; continue }
            if line == "---" { flushPara(); body += "<hr>\n"; continue }
            para.append(line)
        }
        flushPara(); closeLists(to: 0)
        return """
        <!doctype html>
        <html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
        <title>\(escape(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: 15px/1.7 -apple-system, "PingFang SC", sans-serif; max-width: 760px; margin: 40px auto; padding: 0 24px; }
        h1 { font-size: 24px; } h2 { font-size: 19px; margin-top: 34px; border-bottom: 1px solid rgba(128,128,128,.3); padding-bottom: 4px; }
        h3 { font-size: 16px; margin: 22px 0 6px; } ul { padding-left: 22px; margin: 4px 0; } li { margin: 2px 0; }
        blockquote { margin: 12px 0; padding: 8px 14px; border-left: 3px solid rgba(128,128,128,.5); background: rgba(128,128,128,.08); }
        code { font: 13px ui-monospace, Menlo, monospace; background: rgba(128,128,128,.15); padding: 1px 4px; border-radius: 4px; }
        </style></head><body>
        \(body)</body></html>
        """
    }
}

// MARK: - 一份对话记录里最终生效的那组卡片

enum DreamCards {
    /// 对话记录 → 重放用的几句，和 AgentConversations.continueConversation 喂给卡片外壳的一样：回答有原文（结论 + tapkite 块）用原文，
    /// 旧记录只有正文；出错的那句写「（出错：…）」
    static func turns(_ rec: ConversationRecord) -> [AICardReplay.Turn] {
        let interjected = rec.interjectionFlags(notSaid: AICardReplay.notSaidByUser)
        return rec.turns.enumerated().map { i, t in
            switch t.role {
            case .user: return AICardReplay.Turn(user: true, text: t.text, interject: interjected[i])
            case .assistant:
                let body = t.raw ?? t.text
                return AICardReplay.Turn(user: false, text: body.isEmpty ? t.error.map { "（出错：\($0)）" } ?? "" : body)
            }
        }
    }

    /// 给定一份对话记录：这份日报的全部卡片（按卡片栏的先后）+ 各自的状态 + 属于第几轮。不另写解析：照卡片外壳重新打开这份记录的
    /// 规矩重放（AICardReplay），卡片 id（含更正卡 id-fix）、状态和外壳的一样；设置页拿去建 AICardSet，写回状态用 rounds。
    /// 不只取最后一轮（AICardReplay.collect）：对话里接着问了一句、那一轮只带过去 8 张，设置页的日报照样一张不少
    static func extract(_ rec: ConversationRecord) -> AICardReplay.Result {
        AICardReplay.collect(turns(rec), states: rec.cardStates ?? [:])
    }
}
