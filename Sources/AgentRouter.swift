// AgentRouter.swift — 「接着问还是新开」
// 在别的窗口又长按了一次，这句话该进哪个对话？按审阅页 #route 的规则表依次判断，先命中的算：
//   1. 说了「新开一个」                → 新对话（本地规则；交给 Agent 的话去掉这几个字）
//   2. 说了「接着刚才的」              → 最近那个对话（本地规则；不受 5 分钟限制，调用方只传还开着的卡片）
//   3. 锁定了主会话                    → 主会话（不用判断；说「新开一个」才另开，见 1）
//   4. 最近 5 分钟没有对话             → 新对话（没有候选，不用判断）
//   5. 快速判断（AI 模式那次 respond 顺便多回的 route 字段；只有长按落在输入框里才有这次调用）：
//        continue 且 confidence ≥ 0.7 → 很确定，接过去；continue 但没那么确定 → 也接过去，标「拿不准」；
//        new → 新对话；超时 → 新对话
//   6. 没有快速判断（长按不在输入框里，或它没回 / 回错了 route 字段）→ 本地启发式（不调模型，几毫秒）
// 候选：AnswerPanel 里最近 5 分钟碰过的对话（还有 5 分钟内关掉、还在「最近」里的），最多 4 个（锁定的主会话总在里面），最近的在前；
//       每个只带主题、最后一问、发起的应用和窗口（不给全文，判断才快）。
// 提前收（earlyAnswer）：输入框里那次调用流式回来的 JSON 里 mode 已经是 answer、给了候选时 route 那几个字段也到齐了 →
//       不等回答正文（提问一律交给完整的 Agent，正文本来就丢掉），省下的时间比多判断一下花的还多；rewrite 照样等全文。
//
// 本地启发式：每个候选单独打分，取最高分（同分取最近的）
//   同一个应用（bundleID，没有就比应用名）                    +0.15  浏览器、聊天这类什么都干的应用多，单凭它不接
//   同一个窗口 / 文档（窗口标题去掉「已编辑」，或网址）      +0.35  5 分钟内又在同一份东西上长按，多半是同一件事
//   这句话和候选的主题、最后一问、窗口标题有共同的实词      ≥2 个 +0.45，1 个 +0.20
//   眼前的场景（窗口标题、网页标题、选中 / 按住的开头一段）
//     和候选的主题、最后一问有共同的实词（不重复算上一条；同窗口时不看标题）  ≥2 个 +0.25，1 个 +0.10（两条合计最多 +0.5）
//   接续词：「刚才」「上面」「继续」「也」「再」「还有」「顺便」「加进去」「它」「那个 / 那份 / 那几」…
//     （远指的「那」多半说的是之前聊过的东西）                最近的那个候选 +0.25，其它候选 +0.10
//   近指词：「这个」「这篇」「这几」…                        +0.08  长按本来就指着手指下的东西，
//     「总结一下这篇」的「这篇」多半是眼前这篇，单独不算接着问；和别的信号凑在一起才起作用
//   实词：中文取相邻两个汉字（去掉带虚词的，和「一下」「总结」「今天」这类哪儿都有的）；英文取单词
//         （去停用词；3 个字母以上，或带数字，如 Q4）。
// 判定：最高分 ≥ 0.6 且比第二名高出 0.15 以上 → 很确定；≥ 0.25 → 拿不准，也接（设计：接错了有「改成新对话」兜底）；
//       更低 → 无关，新开。没有任何正面信号时不会接：「同一个应用」加「近指词」也只有 0.23，到不了 0.25。
// 只用 Foundation：不依赖 AX / AppKit，测试能单独编译（场景由调用方从 AppContext 摘出来，见 RouteScene）。
import Foundation

// MARK: - 类型

/// 一个可以接着问的对话（AnswerPanel 里的一张 Agent 卡片）。只带判断用得着的摘要，不带全文
struct RouteCandidate: Equatable {
    /// 卡片 / 对话的标识（调用方自己定，例如 History 的对话 UUID）
    var id: String
    /// 主题：卡片胶囊上的标题（没有就用首问）
    var topic: String
    /// 最后一问
    var lastQuestion: String
    /// 发起的应用
    var appName: String?
    var bundleID: String?
    /// 发起时的窗口标题
    var windowTitle: String?
    /// 发起时的网址 / 文档路径（有就比窗口标题准）
    var document: String? = nil
    /// 最后一次活动（发问、收到回答、用户碰过）
    var lastActive: Date
    /// 锁定的主会话
    var isMain: Bool = false
}

/// 这次长按的场景（调用方从 AppContext 摘出来）
struct RouteScene: Equatable {
    var app: String?
    var bundleID: String?
    var windowTitle: String?
    /// 网址 / 文档路径
    var document: String? = nil
    /// 网页标题
    var pageTitle: String? = nil
    /// 选中的文字 / 手指按住的内容（只取开头一段参与比对）
    var text: String? = nil
}

/// 快速判断（AI 模式那次 respond）顺便回来的路由
enum RouteHint: Equatable {
    case new(confidence: Double?)
    /// id 已经换成候选的真实 id（提示词里用的是 c1、c2…）
    case `continue`(id: String, confidence: Double?)
    /// 快速判断没按时回来：按设计当新开，不等
    case timedOut

    /// 日志用
    var summary: String {
        func c(_ v: Double?) -> String { v.map { String(format: " %.2f", $0) } ?? "" }
        switch self {
        case .new(let v): return "route new" + c(v)
        case .continue(let id, let v): return "route continue \(id.prefix(12))" + c(v)
        case .timedOut: return "route 超时"
        }
    }
}

/// 一次长按的去向
struct RouteDecision: Equatable {
    enum Target: Equatable {
        case new
        case `continue`(String)
    }
    enum Reason: String {
        case explicitNew        // 说了「新开一个」
        case explicitContinue   // 说了「接着刚才的」
        case main               // 锁定了主会话
        case noCandidates       // 最近 5 分钟没有对话
        case judgedSure         // 判断：很确定是同一件事
        case judgedUnsure       // 判断：拿不准，也接
        case unrelated          // 判断：无关
        case timeout            // 快速判断超时
        case picked             // 用户在字条上自己选的去向（不判断）
    }
    /// 谁定的：本地规则 / 快速判断（模型）/ 本地启发式
    enum Judge: String { case rule, llm, local }

    var target: Target
    /// 0–1：接着问时是「是同一件事」的把握，新开时是「是另一件事」的把握（规则命中为 1）
    var confidence: Double
    var reason: Reason
    var judge: Judge
    /// 交给 Agent 的话：去掉了「新开一个」「接着刚才的」这类路由用语（只说了这几个字时保持原话）
    var utterance: String
    /// 本地启发式的打分依据（日志用）
    var signals: [String] = []

    var continueID: String? {
        if case .continue(let id) = target { return id }
        return nil
    }
    var isUnsure: Bool { reason == .judgedUnsure }

    /// 卡片顶上的标签：接着问 →「接着问」；拿不准 →「拿不准 · 先接着问」；锁定的主会话 →「主会话 · 接着问」；
    /// 字条上自己选的 →「你选的 · 接着问」；新开 → nil
    var label: String? {
        guard continueID != nil else { return nil }
        if reason == .main { return AgentRouter.mainLabel }
        if reason == .picked { return AgentRouter.pickedLabel }
        return isUnsure ? AgentRouter.unsureLabel : AgentRouter.continueLabel
    }

    /// 日志用一行
    var summary: String {
        let to: String
        switch target {
        case .new: to = "新开"
        case .continue(let id): to = "接着 \(id.prefix(12))"
        }
        let sig = signals.isEmpty ? "" : "（\(signals.joined(separator: "，"))）"
        return "\(to) · \(reason.rawValue) · \(judge.rawValue) " + String(format: "%.2f", confidence) + sig
    }
}

// MARK: - 判断

enum AgentRouter {
    /// 候选：最近多久碰过的对话
    static let window: TimeInterval = 5 * 60
    /// 候选最多几个
    static let maxCandidates = 4
    /// 快速判断：confidence 到这个数算很确定
    static let llmSure = 0.7
    /// 本地启发式：很确定 / 拿不准的分数线，很确定时比第二名至少高出多少
    static let localSure = 0.6
    static let localUnsure = 0.25
    static let localMargin = 0.15

    static let continueLabel = "接着问"
    static let unsureLabel = "拿不准 · 先接着问"
    static let mainLabel = "主会话 · 接着问"
    static let pickedLabel = "你选的 · 接着问"
    /// 卡片上把接错的一轮拆出来的按钮
    static let splitTitle = "改成新对话"

    /// 按规则表依次判断这句话去哪。
    /// - candidates：还开着的对话卡片（不用先筛，5 分钟 / 最多 4 个在这里做；「接着刚才的」不受 5 分钟限制）
    /// - main：锁定的主会话 id（nil 时看候选里有没有 isMain；卡片关掉了、不在 candidates 里就不算）
    /// - llmHint：快速判断回来的 route；nil = 没有这次判断（长按不在输入框里）或它没回 / 回错了 → 本地启发式
    static func decide(utterance: String, scene: RouteScene?, candidates: [RouteCandidate],
                       main: String? = nil, llmHint: RouteHint? = nil, now: Date = Date()) -> RouteDecision {
        let said = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit = explicitRoute(said)
        let ask = explicit.map { $0.rest.isEmpty ? said : $0.rest } ?? said
        func make(_ t: RouteDecision.Target, _ c: Double, _ r: RouteDecision.Reason, _ j: RouteDecision.Judge,
                  _ sig: [String] = []) -> RouteDecision {
            RouteDecision(target: t, confidence: c, reason: r, judge: j, utterance: ask, signals: sig)
        }
        // 1. 说了「新开一个」
        if explicit?.kind == .new { return make(.new, 1, .explicitNew, .rule) }
        // 2. 说了「接着刚才的」：最近那个（还开着的）对话
        if explicit?.kind == .continue {
            guard let latest = candidates.max(by: { $0.lastActive < $1.lastActive }) else {
                return make(.new, 1, .noCandidates, .rule)
            }
            return make(.continue(latest.id), 1, .explicitContinue, .rule)
        }
        // 3. 锁定了主会话
        if let m = main ?? candidates.first(where: { $0.isMain })?.id, candidates.contains(where: { $0.id == m }) {
            return make(.continue(m), 1, .main, .rule)
        }
        // 4. 最近 5 分钟没有对话
        let pool = filter(candidates, now: now)
        guard !pool.isEmpty else { return make(.new, 1, .noCandidates, .rule) }
        // 5. 快速判断
        switch llmHint {
        case .timedOut?:
            return make(.new, 0.5, .timeout, .llm)
        case .new(let c)?:
            return make(.new, c ?? 0.7, .unrelated, .llm)
        case .continue(let id, let c)? where pool.contains(where: { $0.id == id }):
            let v = c ?? 0.5
            return make(.continue(id), v, v >= llmSure ? .judgedSure : .judgedUnsure, .llm)
        default:
            break
        }
        // 6. 本地启发式
        let j = judgeLocally(utterance: ask, scene: scene, candidates: pool)
        switch j.verdict {
        case .sure, .unsure:
            guard let best = j.best else { break }
            return make(.continue(best.id), min(j.score, 0.95), j.verdict == .sure ? .judgedSure : .judgedUnsure, .local, j.signals)
        case .unrelated:
            break
        }
        return make(.new, max(0.05, 1 - j.score), .unrelated, .local, j.signals)
    }

    /// 字条上自己选了去向：不判断，话也不动（「新开一个」这类说法这时只是话的一部分）
    static func picked(_ target: RouteDecision.Target, utterance: String) -> RouteDecision {
        RouteDecision(target: target, confidence: 1, reason: .picked, judge: .rule,
                      utterance: utterance.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 快速判断要带上的候选：规则已经能定（说了「新开一个」「接着刚才的」、锁定了主会话、没有候选）时为空，
    /// 这时 respondRouted 的提示词和原来一样，不让模型白判断；否则是筛好的候选（顺序即提示词里的编号）
    static func candidatesToJudge(utterance: String, candidates: [RouteCandidate], main: String? = nil,
                                  now: Date = Date()) -> [RouteCandidate] {
        if explicitRoute(utterance.trimmingCharacters(in: .whitespacesAndNewlines)) != nil { return [] }
        if let m = main ?? candidates.first(where: { $0.isMain })?.id, candidates.contains(where: { $0.id == m }) { return [] }
        return filter(candidates, now: now)
    }

    /// 候选筛选：最近 5 分钟碰过的，最多 4 个，最近的在前；锁定的主会话不看时间、总在里面（挤掉最旧的）
    static func filter(_ all: [RouteCandidate], now: Date = Date(), main: String? = nil,
                       window: TimeInterval = AgentRouter.window, limit: Int = AgentRouter.maxCandidates) -> [RouteCandidate] {
        var seen = Set<String>()
        let sorted = all.sorted { $0.lastActive > $1.lastActive }.filter { seen.insert($0.id).inserted }
        let isMain = { (c: RouteCandidate) in c.isMain || c.id == main }
        var out = sorted.filter { isMain($0) || now.timeIntervalSince($0.lastActive) <= window }
        guard out.count > limit, limit > 0 else { return out }
        // 超出时从最旧的非主会话开始去掉
        while out.count > limit, let i = out.lastIndex(where: { !isMain($0) }) { out.remove(at: i) }
        return Array(out.prefix(limit))
    }

    // MARK: 本地规则：「新开一个」「接着刚才的」

    enum Explicit: Equatable { case new, `continue` }

    /// 本地规则：这句话开头或结尾说了「新开一个」「接着刚才的」这类话。
    /// 返回去掉这几个字后的话（只说了这几个字时为空）。「新开一个标签页」这类是在让 Agent 干活，不算
    static func explicitRoute(_ utterance: String) -> (kind: Explicit, rest: String)? {
        let s = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        for p in phrases {   // 「别接着刚才的」也含「接着刚才的」：新开的规则排在前面
            if let rest = matchPrefix(p, s) ?? matchSuffix(p, s) { return (p.kind, rest) }
        }
        return nil
    }

    private enum Boundary {
        case none       // 本身就说清楚了（带「对话」「会话」）：后面直接跟话也算
        case strict     // 后面必须是标点或结尾：「接着刚才的，……」算，「接着刚才的把……」交给判断
        case bareNew    // 「新开一个」：后面跟标点、结尾或要求都算，跟「标签页」「窗口」这类东西不算
    }
    private struct Phrase {
        let kind: Explicit
        let core: String
        let boundary: Boundary
        /// 放在句尾时前面可以不隔开（「……天气新开一个对话」）；其余的前面要有标点或空格，免得吃掉「帮我在 Safari 里新开一个」
        var looseSuffix = false
    }

    private static let sepChars = "，,。．.、；;：:！!？?…~～—"
    private static let sepClass = "[\(sepChars)\\s]"
    /// 句首可以带的口头语 / 客气话
    private static let lead = "(?:(?:好的?|嗯|那|那就|算了|行)[，,\\s]*)*(?:我想|我要|帮我|给我|请|麻烦你?|我们)?"
    private static let tail = "(?:吧|啊|呀|哈|哦|嘛|了)?"
    private static let back = "(?:刚才|刚刚|上一个|上个|之前|前面|上面|原来)"

    private static let phrases: [Phrase] = [
        // 新开（先查：「别接着刚才的」里也有「接着刚才的」）
        Phrase(kind: .new, core: "(?:不要|别|不用)再?(?:接着|继续)(?:\(back)(?:那个|的)?)?(?:对话|会话)", boundary: .none),
        Phrase(kind: .new, core: "(?:不要|别|不用)再?(?:接着|继续)\(back)(?:那个|的)?问?", boundary: .strict),
        Phrase(kind: .new, core: "(?:新开|另开|重新开|重开|单独开)(?:一个|个|一轮)?(?:新的?)?(?:对话|会话|聊天)", boundary: .none, looseSuffix: true),
        Phrase(kind: .new, core: "开(?:一个|个)?新的?(?:对话|会话|聊天)", boundary: .none, looseSuffix: true),
        Phrase(kind: .new, core: "新的?(?:对话|会话)(?!框)", boundary: .none),
        Phrase(kind: .new, core: "(?:换|另起)(?:一个|个)?新的?(?:对话|会话|话题)", boundary: .none),
        Phrase(kind: .new, core: "(?i:(?:start |open )?(?:a )?new (?:conversation|chat|thread))", boundary: .none),
        Phrase(kind: .new, core: "(?:新开|另开|重新开|重开|单独开)(?:一个|个)", boundary: .bareNew),
        // 接着问
        Phrase(kind: .continue, core: "(?:接着|继续|回到)\(back)(?:那个|的)?(?:对话|会话)里?", boundary: .none, looseSuffix: true),
        Phrase(kind: .continue, core: "(?:同一个|刚才那个)(?:对话|会话)里?", boundary: .none),
        Phrase(kind: .continue, core: "(?i:continue (?:the )?(?:last|previous)(?: one| conversation| chat)?|(?:in )?(?:the )?same (?:conversation|chat|thread))", boundary: .none),
        Phrase(kind: .continue, core: "(?:接着|继续|回到)\(back)(?:那个|的)?(?:话题|问题)?(?:问|说|聊)?", boundary: .strict),
        Phrase(kind: .continue, core: "还是(?:刚才|刚刚|上一个|上个)那个(?:话题|问题)?", boundary: .strict),
        Phrase(kind: .continue, core: "(?:接着|继续)(?:问|聊|说)?", boundary: .strict),
    ]

    /// 「新开一个」后面跟着这些：是在让 Agent 开一个东西，不是开新对话
    private static let openables = ["标签", "窗口", "页面", "网页", "文件", "文档", "表格", "表", "终端", "项目", "笔记", "备忘",
                                    "邮件", "日程", "提醒", "会议", "浏览器", "应用", "程序", "账号", "群", "频道", "分支", "进程",
                                    "目录", "文件夹", "工作表", "幻灯片", "演示", "画布", "tab", "window"]

    private static var regexCache: [String: NSRegularExpression] = [:]
    private static let regexLock = NSLock()
    private static func regex(_ pattern: String) -> NSRegularExpression {
        regexLock.lock(); defer { regexLock.unlock() }
        if let r = regexCache[pattern] { return r }
        let r = try! NSRegularExpression(pattern: pattern)
        regexCache[pattern] = r
        return r
    }

    private static func matchPrefix(_ p: Phrase, _ s: String) -> String? {
        let ns = s as NSString
        let re = regex("^[\(sepChars)\\s]*" + lead + "(?:" + p.core + ")" + tail)
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let after = ns.substring(from: m.range.location + m.range.length)
        let rest = trimSeparators(after)
        switch p.boundary {
        case .none:
            break
        case .strict:
            guard after.isEmpty || after.first.map(isSeparator) == true else { return nil }
        case .bareNew:
            if after.first.map(isPunctuation) == true || rest.isEmpty { break }
            var head = after.trimmingCharacters(in: .whitespaces).lowercased()
            if head.first.map({ $0.isASCII && ($0.isLetter || $0.isNumber) }) == true { return nil }   // 「新开一个 Safari 窗口」
            for w in ["新的", "新", "空白的", "空白", "空的"] where head.hasPrefix(w) { head.removeFirst(w.count); break }
            if openables.contains(where: { head.hasPrefix($0) }) { return nil }
        }
        return rest
    }

    private static func matchSuffix(_ p: Phrase, _ s: String) -> String? {
        let ns = s as NSString
        let before = p.looseSuffix ? "(?:\(sepClass)" + lead + ")?" : "(?:^|\(sepClass))" + lead
        let re = regex(before + "(?:" + p.core + ")" + tail + "[\(sepChars)\\s]*$")
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return trimSeparators(ns.substring(to: m.range.location))
    }

    private static func isPunctuation(_ c: Character) -> Bool { sepChars.contains(c) }
    private static func isSeparator(_ c: Character) -> Bool { isPunctuation(c) || c.isWhitespace }
    private static func trimSeparators(_ s: String) -> String {
        var t = Substring(s)
        while let c = t.first, isSeparator(c) { t.removeFirst() }
        while let c = t.last, c != "？", c != "?", c != "。", isSeparator(c) { t.removeLast() }
        return String(t)
    }

    // MARK: 本地启发式

    enum Verdict: String { case sure, unsure, unrelated }

    struct LocalJudgment {
        var verdict: Verdict
        /// 得分最高的候选（全是 0 分时为 nil）
        var best: RouteCandidate?
        var score: Double
        var signals: [String]
    }

    /// 本地启发式（打分规则见文件头）。candidates 是筛好的候选，最近的在前（不是也没关系，这里再排一次）
    static func judgeLocally(utterance: String, scene: RouteScene?, candidates: [RouteCandidate]) -> LocalJudgment {
        let pool = candidates.sorted { $0.lastActive > $1.lastActive }
        guard !pool.isEmpty else { return LocalJudgment(verdict: .unrelated, best: nil, score: 0, signals: []) }
        let said = utterance.lowercased()
        let saidGrams = grams(said)
        let titleGrams = grams([scene?.windowTitle, scene?.pageTitle].compactMap { $0 }.joined(separator: " ")).subtracting(saidGrams)
        let textGrams = grams(String((scene?.text ?? "").prefix(200))).subtracting(saidGrams)
        let cont = marker(in: said, continueMarkers, continueMarkersEN)
        let near = marker(in: said, proximalMarkers, proximalMarkersEN)

        var scored: [(c: RouteCandidate, score: Double, signals: [String])] = []
        for (i, c) in pool.enumerated() {
            var s = 0.0
            var sig: [String] = []
            let app = sameApp(scene, c)
            if app { s += 0.15; sig.append("同应用") }
            let window = (app || (scene?.bundleID == nil && scene?.app == nil)) && sameWindow(scene, c)
            if window { s += 0.35; sig.append("同窗口") }
            let topic = grams([c.topic, c.lastQuestion].joined(separator: " ").lowercased())
            let u = saidGrams.intersection(topic.union(grams((c.windowTitle ?? "").lowercased())))
            // 同一个窗口时窗口标题已经算过一次，只看选中 / 按住的内容
            let v = (window ? textGrams : titleGrams.union(textGrams)).intersection(topic).subtracting(u)
            var content = u.count >= 2 ? 0.45 : u.count == 1 ? 0.2 : 0
            content += v.count >= 2 ? 0.25 : v.count == 1 ? 0.1 : 0
            if content > 0 {
                s += min(content, 0.5)
                if !u.isEmpty { sig.append("同词「\(u.sorted().prefix(3).joined(separator: "、"))」") }
                if !v.isEmpty { sig.append("场景同词「\(v.sorted().prefix(3).joined(separator: "、"))」") }
            }
            if let w = cont { s += i == 0 ? 0.25 : 0.1; sig.append("接续词「\(w)」") }
            if let w = near { s += 0.08; sig.append("近指词「\(w)」") }
            scored.append((c, s, sig))
        }
        // 最高分；同分取最近的（pool 最近的在前，只在严格更高时换）
        var bestIndex = 0
        for i in scored.indices where scored[i].score > scored[bestIndex].score { bestIndex = i }
        let best = scored[bestIndex]
        let second = scored.enumerated().filter { $0.offset != bestIndex }.map(\.element.score).max() ?? 0
        let verdict: Verdict
        if best.score >= localSure && best.score - second >= localMargin { verdict = .sure }
        else if best.score >= localUnsure { verdict = .unsure }
        else { verdict = .unrelated }
        return LocalJudgment(verdict: verdict, best: best.score > 0 ? best.c : nil, score: best.score, signals: best.signals)
    }

    private static func sameApp(_ scene: RouteScene?, _ c: RouteCandidate) -> Bool {
        guard let scene else { return false }
        if let a = scene.bundleID?.lowercased(), let b = c.bundleID?.lowercased(), !a.isEmpty, !b.isEmpty { return a == b }
        if let a = scene.app?.lowercased(), let b = c.appName?.lowercased(), !a.isEmpty { return a == b }
        return false
    }

    private static func sameWindow(_ scene: RouteScene?, _ c: RouteCandidate) -> Bool {
        guard let scene else { return false }
        if let a = normDocument(scene.document), let b = normDocument(c.document) { return a == b }
        guard let a = normTitle(scene.windowTitle), let b = normTitle(c.windowTitle) else { return false }
        return a == b
    }

    /// 窗口标题：去掉「— 已编辑」这类后缀；「未命名」这类不算
    static func normTitle(_ t: String?) -> String? {
        guard var s = t?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return nil }
        for suffix in ["— 已编辑", "- 已编辑", "— edited", "- edited", "（已编辑）", "(edited)"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        let generic: Set<String> = ["", "untitled", "未命名", "无标题", "新标签页", "new tab"]
        return generic.contains(s) ? nil : s
    }

    private static func normDocument(_ d: String?) -> String? {
        guard var s = d?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return nil }
        if let h = s.firstIndex(of: "#") { s = String(s[..<h]) }
        while s.hasSuffix("/") { s.removeLast() }
        return s.isEmpty ? nil : s
    }

    // MARK: 实词、接续词

    /// 实词集合：中文取相邻两个汉字（去掉带虚词的、哪儿都有的），英文取单词（去停用词；3 个字母以上或带数字）
    static func grams(_ s: String) -> Set<String> {
        var out = Set<String>()
        var run: [Character] = []
        var word = ""
        func flushRun() {
            if run.count >= 2 {
                for i in 0..<(run.count - 1) where !stopChars.contains(run[i]) && !stopChars.contains(run[i + 1]) {
                    let g = String([run[i], run[i + 1]])
                    if !stopGrams.contains(g) { out.insert(g) }
                }
            }
            run.removeAll()
        }
        func flushWord() {
            defer { word = "" }
            guard !word.isEmpty, !englishStop.contains(word) else { return }
            let hasDigit = word.contains { $0.isNumber }
            guard hasDigit || word.count >= 3 else { return }
            var w = word
            if !hasDigit, w.count > 4, w.hasSuffix("s"), !w.hasSuffix("ss") { w.removeLast() }   // reports → report
            out.insert(w)
        }
        for ch in s.lowercased() {
            if isCJK(ch) { flushWord(); run.append(ch) }
            else if ch.isASCII, ch.isLetter || ch.isNumber { flushRun(); word.append(ch) }
            else { flushRun(); flushWord() }
        }
        flushRun()
        flushWord()
        return out
    }

    private static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value, c.unicodeScalars.count == 1 else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }

    /// 句子里出现的第一个标记词（中文按子串；英文按整词 / 词组）
    private static func marker(in said: String, _ zh: [String], _ en: [String]) -> String? {
        var s = said
        for x in markerExclusions { s = s.replacingOccurrences(of: x, with: " ") }
        if let w = zh.first(where: { s.contains($0) }) { return w }
        let words = " " + s.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).joined(separator: " ") + " "
        return en.first { words.contains(" \($0) ") }
    }

    private static let continueMarkers = ["刚才", "刚刚", "上面", "前面", "之前", "上一", "继续", "接着", "顺便", "另外", "还有",
                                          "同样", "一起", "加进", "加到", "加上", "放进", "补上", "补充", "再", "也", "它",
                                          "那个", "那篇", "那份", "那段", "那些", "那几", "那张", "那条", "那封", "那里", "那边"]
    private static let continueMarkersEN = ["also", "too", "again", "continue", "previous", "earlier", "above", "same", "as well",
                                            "that one", "those", "add it", "add these", "add this"]
    /// 不算接续的：「也许」「再见」「还有多久」「其它」
    private static let markerExclusions = ["也许", "也就是", "再见", "还有多", "其它"]
    private static let proximalMarkers = ["这个", "这篇", "这份", "这段", "这些", "这几", "这张", "这条", "这封", "这里", "这儿",
                                          "这是", "这句", "这页", "这一"]
    private static let proximalMarkersEN = ["this", "these", "here"]

    private static let stopChars: Set<Character> = Set("的了吗呢吧啊呀哦嘛么我你您他她它这那是在和与或也就都把被给让帮个一有没不着过再还又很太更最得啥哪谁咋之其及而并于对向从为")
    private static let stopGrams: Set<String> = [
        "总结", "解释", "翻译", "分析", "看看", "看下", "查查", "查下", "告诉", "如何", "可以", "能否", "问题", "内容", "东西",
        "事情", "情况", "现在", "然后", "顺便", "另外", "加进", "进去", "加上", "加到", "放进", "继续", "接着", "刚才", "刚刚",
        "上面", "前面", "下面", "后面", "里面", "窗口", "页面", "网页", "文件", "应用", "麻烦", "谢谢", "请问", "时候", "知道",
        "觉得", "需要", "应该", "能够", "比较", "已经", "正在", "如果", "但是", "所以", "那样", "怎样", "生成", "整理", "修改",
        "改成", "改下", "改改", "弄下", "处理", "说说", "说下", "讲讲", "讲下", "回答", "发送", "打开", "关闭", "搜索", "查询",
        "查找", "介绍", "简单", "详细", "具体", "主要", "部分", "全部", "大概", "意思", "列出", "出来", "起来", "上去", "下来",
        "进来", "过来", "回来", "多少", "当前", "目前", "今天", "明天", "昨天", "写下", "看到", "数字", "补充", "补上", "同样",
    ]
    private static let englishStop: Set<String> = [
        "the", "and", "for", "from", "with", "about", "into", "this", "that", "these", "those", "its", "are", "was", "were",
        "been", "does", "did", "can", "could", "would", "should", "will", "shall", "may", "might", "must", "mine", "you", "your",
        "our", "they", "them", "their", "his", "her", "what", "which", "who", "whom", "whose", "how", "why", "when", "where",
        "please", "help", "just", "also", "too", "add", "more", "some", "any", "all", "summarize", "summary", "explain",
        "translate", "tell", "show", "give", "make", "get", "let", "check", "look", "see", "find", "write", "list", "new", "one",
        "two", "not", "yes", "okay", "hey", "than", "then", "there", "here", "thanks", "thank", "out", "over", "again", "same",
        "continue", "previous", "earlier", "above", "page", "window", "file", "app", "today", "tomorrow", "yesterday",
    ]

    // MARK: 快速判断：提示词里的候选、解析 route 字段

    /// 提示词里候选的编号（c1、c2…），和 candidates 的顺序一致
    static func alias(_ index: Int) -> String { "c\(index + 1)" }

    /// 快速判断要多回的路由字段：JSON 格式行、规则、候选列表。没有候选时为 nil（提示词和原来完全一样）。
    /// 每个候选一行：编号｜主题｜最后一问｜应用 · 窗口｜多久前；各段截短，不给全文
    static func promptSection(_ candidates: [RouteCandidate], now: Date = Date()) -> (format: String, rules: String, list: String)? {
        guard !candidates.isEmpty else { return nil }
        let format = #"{"mode": "rewrite" 或 "answer", "route": "continue" 或 "new", "id": "c2" 这样的编号或 "", "confidence": 0.8, "text": "……"}"#
        let rules = """
        - 另外判断这句话该接着用户最近的哪个对话问（见「最近的对话」，每行：编号｜主题｜最后一问｜在哪儿问的｜多久前）。只在 mode 为 "answer" 时写 route、id、confidence（"rewrite" 时省略）：
          route：这句话提到了某个对话里的东西（如「刚才那份纪要」）、要往它的结果里加东西、接着它追问，或者和它是同一件事，写 "continue"；拿不准也写 "continue"；明显是另一件事才写 "new"。只判断该在哪个对话里接着聊，不用管内容和那个对话合不合得来。
          id：route 为 "continue" 时写那个对话的编号（只能从列表里选）；为 "new" 时写 ""。
          confidence：0–1 的小数，你对 route 有多确定。
        """
        var lines = [routeMarker]
        for (i, c) in candidates.enumerated() {
            let place = [clip(c.appName ?? "", 16), clip(normTitleForDisplay(c.windowTitle), 24)].filter { !$0.isEmpty }.joined(separator: " · ")
            let topic = clip(c.topic, 30)
            let last = clip(c.lastQuestion, 60)
            lines.append([alias(i), topic.isEmpty ? last : topic, last, place.isEmpty ? "—" : place, age(c.lastActive, now: now)]
                .joined(separator: "｜"))
        }
        return (format, rules, lines.joined(separator: "\n"))
    }

    /// 候选列表的分隔标记（和 ACPRewriter 的标记同一种写法）
    static let routeMarker = "=====最近的对话====="

    /// 解析模型输出里的 route / id / confidence：去代码块、容忍 JSON 前后的多余文字；JSON 不合法时按字段宽松提取。
    /// route 认不出、continue 的 id 缺了或不在候选里 → nil（当作没有快速判断，走本地启发式）。
    /// id 可以是编号（c1、1、#1）或候选的真实 id；confidence 超出 0–1 时：10–100 当百分数，其余截到 0–1
    static func parseHint(_ raw: String, candidates: [RouteCandidate]) -> RouteHint? {
        guard !candidates.isEmpty else { return nil }
        let ws = CharacterSet.whitespacesAndNewlines
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: ws)
        if let open = s.range(of: "```") {   // ```json … ```
            var inner = String(s[open.upperBound...])
            if let nl = inner.firstIndex(of: "\n"), !inner[..<nl].contains("{") { inner = String(inner[inner.index(after: nl)...]) }
            if let close = inner.range(of: "```", options: .backwards) { inner = String(inner[..<close.lowerBound]) }
            if inner.contains("{") { s = inner.trimmingCharacters(in: ws) }
        }
        var route: String?, idValue: String?, conf: Double?
        if let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b,
           let obj = (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any] {
            route = obj["route"] as? String
            if let v = obj["id"] as? String { idValue = v } else if let n = obj["id"] as? NSNumber { idValue = n.stringValue }
            if let n = obj["confidence"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { conf = n.doubleValue }
            else if let t = obj["confidence"] as? String { conf = Double(t.trimmingCharacters(in: ws)) }
        } else {
            route = field(s, #""route"\s*:\s*"([^"]*)""#)
            idValue = field(s, #""id"\s*:\s*"([^"]*)""#) ?? field(s, #""id"\s*:\s*(\d+)"#)
            conf = field(s, #""confidence"\s*:\s*"?(-?[0-9]*\.?[0-9]+)"#).flatMap(Double.init)
        }
        let c = conf.flatMap(normConfidence)
        switch route?.trimmingCharacters(in: ws).lowercased() {
        case "new", "新开", "新对话":
            return .new(confidence: c)
        case "continue", "接着", "接着问", "same":
            guard let id = idValue.flatMap({ resolve($0, candidates) }) else { return nil }
            return .continue(id: id, confidence: c)
        default:
            return nil
        }
    }

    private static func field(_ s: String, _ pattern: String) -> String? {
        let ns = s as NSString
        guard let m = regex(pattern).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1,
              m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// 编号 / 真实 id → 候选的真实 id
    private static func resolve(_ raw: String, _ candidates: [RouteCandidate]) -> String? {
        let v = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "[]#【】")))
        guard !v.isEmpty else { return nil }
        if let c = candidates.first(where: { $0.id == v }) { return c.id }
        var n = v.lowercased()
        if n.hasPrefix("c") { n.removeFirst() }
        guard let i = Int(n), candidates.indices.contains(i - 1) else { return nil }
        return candidates[i - 1].id
    }

    private static func normConfidence(_ v: Double) -> Double? {
        guard v.isFinite else { return nil }
        if v >= 10 && v <= 100 { return v / 100 }   // 写成了百分数：85 → 0.85
        return min(max(v, 0), 1)
    }

    // MARK: 提前收：输入框里那次调用拿到 mode = answer 和 route 就收

    /// 能提前收了：是 answer（回答正文 TapKite 用不上：提问一律交给完整的 Agent），给了候选时 route 那几个字段也到齐了
    struct EarlyAnswer: Equatable {
        /// 没给候选、route 认不出（id 不在候选里等）时为 nil，和 parseHint 一样
        var route: RouteHint?
    }

    /// 流式输出（可能还没写完的 JSON）现在能不能收：
    /// - mode 还没写完 → 等；是 rewrite（而且在输入框里）→ 等全文（要用改写后的正文）；
    /// - 是 answer、没给候选 → 现在就收；
    /// - 给了候选：route 写完了，而且 id、confidence 都写完了（数字后面跟了逗号 / 括号 / 空白才算），
    ///   或者已经写到后面别的字段（text）了（缺的当没写）→ 收；route 还没出现就等（模型可能把 route 写在 text 后面）。
    /// fieldAvailable = false（不在输入框里）时没有 rewrite，写了也当 answer（和 parseAIReply 一样）
    static func earlyAnswer(_ partial: String, candidates: [RouteCandidate], fieldAvailable: Bool = true) -> EarlyAnswer? {
        let fields = scanFields(partial)
        guard let m = fields.first(where: { $0.key == "mode" }), m.done,
              let mode = m.string?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if fieldAvailable && ["rewrite", "edit", "改写"].contains(mode) { return nil }
        guard !candidates.isEmpty else { return EarlyAnswer(route: nil) }
        guard let ri = fields.firstIndex(where: { $0.key == "route" }), fields[ri].done else { return nil }
        let done = { (k: String) in fields.contains { $0.key == k && $0.done } }
        let movedOn = fields[(ri + 1)...].contains { $0.key != "id" && $0.key != "confidence" }
        guard (done("id") && done("confidence")) || movedOn else { return nil }
        // 拼回一个小 JSON 交给 parseHint：编号换回真实 id、confidence 归一，规矩只写一遍
        var obj: [String: Any] = ["route": fields[ri].string ?? ""]
        if let f = fields.first(where: { $0.key == "id" && $0.done }) { obj["id"] = f.string ?? f.raw ?? "" }
        if let f = fields.first(where: { $0.key == "confidence" && $0.done }) {
            if let s = f.string { obj["confidence"] = s } else if let v = f.raw.flatMap(Double.init) { obj["confidence"] = v }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj), let json = String(data: data, encoding: .utf8) else { return nil }
        return EarlyAnswer(route: parseHint(json, candidates: candidates))
    }

    /// 流式 JSON 顶层的一个字段：字符串值（string，写完了 done）或别的值（raw：数字 / true / null…，后面跟了逗号、括号、空白才算写完）
    struct PartialField: Equatable {
        var key: String
        var string: String?
        var raw: String?
        var done: Bool
    }

    /// 宽松扫描（可能没写完的）JSON 对象的顶层字段，按出现的先后：从第一个「{」起（前面的 ```json 之类不管），
    /// 处理转义（含 \uXXXX）；遇到没写完的值就停在那里（它也算一个没写完的字段）；嵌套的对象 / 数组整个跳过（raw 为空）
    static func scanFields(_ s: String) -> [PartialField] {
        let c = Array(s.unicodeScalars)
        guard let brace = c.firstIndex(of: "{") else { return [] }
        var i = brace + 1
        var out: [PartialField] = []
        func isSpace(_ x: Unicode.Scalar) -> Bool { x == " " || x == "\n" || x == "\r" || x == "\t" }
        while i < c.count {
            while i < c.count, isSpace(c[i]) || c[i] == "," { i += 1 }
            guard i < c.count, c[i] != "}" else { break }
            guard c[i] == "\"" else { i += 1; continue }
            guard let key = readString(c, &i) else { break }
            while i < c.count, isSpace(c[i]) { i += 1 }
            guard i < c.count else { break }
            guard c[i] == ":" else { continue }
            i += 1
            while i < c.count, isSpace(c[i]) { i += 1 }
            guard i < c.count else { out.append(PartialField(key: key, done: false)); break }
            if c[i] == "\"" {
                let start = i
                if let v = readString(c, &i) {
                    out.append(PartialField(key: key, string: v, done: true))
                } else {
                    i = start
                    out.append(PartialField(key: key, done: false))
                    break
                }
            } else if c[i] == "{" || c[i] == "[" {
                var depth = 0
                var closed = false
                while i < c.count {
                    if c[i] == "\"" { guard readString(c, &i) != nil else { break }; continue }
                    if c[i] == "{" || c[i] == "[" { depth += 1 }
                    if c[i] == "}" || c[i] == "]" { depth -= 1; if depth == 0 { i += 1; closed = true; break } }
                    i += 1
                }
                out.append(PartialField(key: key, done: closed))
                if !closed { break }
            } else {
                var v = String.UnicodeScalarView()
                while i < c.count, c[i] != ",", c[i] != "}", !isSpace(c[i]) { v.append(c[i]); i += 1 }
                out.append(PartialField(key: key, raw: String(v), done: i < c.count))
            }
        }
        return out
    }

    /// 读一个 JSON 字符串：进入时 c[i] 是开头的引号；写完了返回内容、i 指向闭合引号之后；没写完（含转义没到齐）返回 nil
    private static func readString(_ c: [Unicode.Scalar], _ i: inout Int) -> String? {
        var out = String.UnicodeScalarView()
        var j = i + 1
        while j < c.count {
            let ch = c[j]
            if ch == "\"" { i = j + 1; return String(out) }
            guard ch == "\\" else { out.append(ch); j += 1; continue }
            guard j + 1 < c.count else { return nil }
            switch c[j + 1] {
            case "n": out.append("\n"); j += 2
            case "t": out.append("\t"); j += 2
            case "r": out.append("\r"); j += 2
            case "b", "f": j += 2
            case "u":
                guard j + 6 <= c.count, let v = UInt32(String(String.UnicodeScalarView(c[(j + 2)..<(j + 6)])), radix: 16) else { return nil }
                if let sc = Unicode.Scalar(v) { out.append(sc) }     // 代理对的半边：丢掉（这里只看 mode / route / id）
                j += 6
            default: out.append(c[j + 1]); j += 2
            }
        }
        return nil
    }

    // MARK: 卡片上的字、「改成新对话」

    /// 过程块第一行：「接着问 · 带上了 Numbers「Q4 预算」的内容」（拿不准时前面是「拿不准 · 先接着问」）
    static func carriedRow(_ d: RouteDecision, scene: RouteScene?) -> String? {
        guard let p = carriedParts(d, scene: scene) else { return nil }
        return carriedText(label: p.label, place: p.place)
    }

    /// 「带上了」后面接的地方 + 「的内容」：光写「Numbers · Q4 预算」看不出是应用和窗口，Agent 也叫 Claude 时更分不清
    static func carriedText(label: String, place: String?) -> String {
        place.map { label + carriedLead + $0 + carriedTail } ?? label
    }
    static let carriedLead = " · 带上了 "
    static let carriedTail = "的内容"

    /// 同 carriedRow，分开给：标签（「拿不准 · 先接着问」）和带上的地方（「Numbers「Q4 预算」」/「访达 窗口」，没有应用和窗口时 nil）。
    /// 卡片上标签的第一段要上色（接着问 绿 / 拿不准 琥珀 / 主会话 白），所以分开
    static func carriedParts(_ d: RouteDecision, scene: RouteScene?) -> (label: String, place: String?)? {
        guard let label = d.label else { return nil }
        let app = scene?.app.map { clip($0, 16) }.flatMap { $0.isEmpty ? nil : $0 }
        var title = scene.map { clip(normTitleForDisplay($0.windowTitle ?? $0.pageTitle), 24) } ?? ""
        // 窗口标题就是应用名（Claude 的窗口就叫「Claude」）：不重复写
        if let app, title.caseInsensitiveCompare(app) == .orderedSame { title = "" }
        let place: String?
        switch (app, title.isEmpty) {
        case (let a?, false): place = "\(a)「\(title)」"
        case (let a?, true): place = "\(a) 窗口"
        case (nil, false): place = "「\(title)」"
        case (nil, true): place = nil
        }
        return (label, place)
    }

    /// 「改成新对话」之后，原对话下一轮开头带的一句（ACP 没有回滚接口：TapKite 截掉自己的记录，再这样告诉 Agent）
    static func discardNote(question: String) -> String {
        "【刚才那一轮作废】用户把刚才那句「\(clip(question, 80))」改到新对话里问了：刚才那一轮作废，别接着说，之后也不要参考那一轮的问题和你的回答。"
    }

    /// 截短成一行：合并空白和换行，超长加「…」
    static func clip(_ s: String, _ n: Int) -> String {
        let one = s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    private static func normTitleForDisplay(_ t: String?) -> String {
        guard var s = t?.trimmingCharacters(in: .whitespacesAndNewlines) else { return "" }
        for suffix in ["— 已编辑", "- 已编辑", "— Edited", "- Edited"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func age(_ t: Date, now: Date) -> String {
        let s = now.timeIntervalSince(t)
        return s < 60 ? "刚刚" : "\(Int(s / 60)) 分钟前"
    }
}

// MARK: - 输入框里长按：先不问模型能不能定下「改写」还是「提问」

extension AgentRouter {
    /// 本地先看一眼说的话：明显是在问（带问句的说法、没有改写类的动词）→ 直接交给 Agent，不等快速模型（它读整段输入框要好几秒）；
    /// 有改写类的说法、或者看不出来 → 还是问快速模型
    enum Intent: Equatable { case question, unsure }

    /// 改输入框内容的说法（出现任何一个都交给快速模型判断）
    static let editWords = ["改", "润色", "翻译", "译成", "精简", "缩短", "扩写", "续写", "纠错", "删", "去掉", "加上", "加一",
                            "补上", "补充", "换成", "替换", "写成", "整理", "重写", "写一", "帮我写", "起草", "格式", "排版", "调整",
                            "优化", "填", "清空", "插入", "回复", "回一下", "rewrite", "translate", "polish", "fix"]
    /// 在问的说法
    static let questionWords = ["？", "?", "吗", "呢", "什么", "啥", "怎么", "为什么", "为啥", "哪", "谁", "几", "多少", "是不是",
                                "有没有", "能不能", "可不可以", "查", "搜", "找", "看看", "解释", "讲讲", "说说", "介绍", "总结", "意思"]

    static func localIntent(_ utterance: String) -> Intent {
        let s = utterance.lowercased()
        if editWords.contains(where: { s.contains($0) }) { return .unsure }
        return questionWords.contains(where: { s.contains($0) }) ? .question : .unsure
    }

    /// 交给快速模型判断时输入框太长（读整段要好几秒）：只给开头和结尾，判断够用；真要改写再带全文问一次
    static let classifyLimit = 2400
    static func classifyExcerpt(_ text: String) -> String? {
        guard text.count > classifyLimit else { return nil }
        let head = text.prefix(1400), tail = text.suffix(600)
        return head + "\n……（中间省略 \(text.count - head.count - tail.count) 字）……\n" + tail
    }
}
