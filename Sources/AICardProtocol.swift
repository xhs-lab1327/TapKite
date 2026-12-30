// AICardProtocol.swift — AI 卡片的协议：Agent 在回答里写 ```tapkite 块报卡片，TapKite 边收边解析
//
// 格式（agentGuide 教给 Agent 的就是这一套）：回答里单独成行的 ```tapkite … ``` 块，里面是一个 JSON 对象或对象数组：
// - put（不写 op 时默认）：一张卡，字段见 AICard（JSON 里用下划线：status_warn、default_tone、none_hint）
// - drop：撤回一张  {"op":"drop","id":"cal","why":"组织者取消了周会"}
// - plan：这一轮要做的几件  {"op":"plan","tasks":[{"id":"wx","title":"看天气"}]}
// - status：交回给 Agent 的事办完了  {"op":"status","id":"reply","ok":true,"line":"已发给 Hanne"}
// 解析是宽容的：不认识的字段忽略；下划线 / 驼峰 / 大小写算同一个键；数字可以写成字符串；label = title、opts = options、acts = actions；
// 审阅页里 tapkite_report 的写法（卡片放在 "card" 里、status 带 items）也收；JSON 的尾逗号、注释、字符串里直接换行、一块里每行一个对象都收。
// 缺 id、不认识的 type → .invalid（带原因，记日志用）。
// 视图卡（type: view，或没写 type 但带 blocks / canvas / html）：整张卡交给 AIViewSpec.parse（kv 写成对象时先转成数组，保住顺序）；
// 什么能画的都没有（没积木、没画布、没 alt）→ .invalid。
//
// - AICardStream：AgentEvent.message 给的是这一段回答的累计全文，一次次变长地来。每来一次 feed 一次：
//   返回去掉 tapkite 块的正文（没收完的块、末尾半个 ``` 也藏起来，不让半截 JSON 闪出来），和刚收完的块里的指令（每块只发一次）。
//   插话后这一段从头累计（新文本不再以旧文本开头）→ 当新的一段重新数。
// - agentGuide：追加进 Agent 系统提示的说明
// - actionMessage / batchMessage：用户点了交回 Agent 的按钮时 TapKite 发的隐藏消息（【卡片操作】）；
//   retryMessage：交回的事没回报 / 没成功时自动重试问的那句（「做了吗？没做就做；做了就只回报 status。」）
// - canvasFixMessage / canvasRedrawMessage：画布自检没过、用户点了「再画一次」时交回 Agent 的隐藏消息（【画布自检】；不等回报、不重试）
// - AICardLedger：下一轮开头带的【卡片状态】：用户看过哪些、选了什么，只报变化过的
// - conversationLink / conversationID：do: open 按钮上的 tapkite://conversation/<对话 id>，TapKite 打开那份对话拿到手边（汇报卡的「去拍板」「接着聊」「打开对话」）
// - resumeLink / resumeID：do: open 按钮上的 tapkite://resume/<对话 id>，TapKite 在后台接回那份对话、发一句接着做（汇报卡的「接着办」：第一个会让 Agent 动起来的 tapkite:// 动作）
// - dismissLink / dismissID：do: open 按钮上的 tapkite://dismiss/<对话 id>，TapKite 记下这件不再提醒（汇报卡的「不用了」）
// - taskRunLink / taskDisableLink：do: open 按钮上的 tapkite://task-run/<任务 id>、tapkite://task-disable/<任务 id>，自动任务没修好时那张汇报卡的「再跑一次」「停用这条任务」
// - dailyLink / weeklyLink / reportLink：tapkite://daily/<日期>#<锚>、tapkite://weekly/<2026-W49>，日报卡上的「打开日报」「打开周报」「还有 N 件」
// - matterLink / matterID：tapkite://matter/<事项 id>，日报卡上的「看这件」
// - matterChatLink / matterChatID：tapkite://matter-chat/<事项 id>，日报 / 周报卡上的「接着聊这件」（开新对话，开场话由 TapKite 拼好）
//
// 按职责分在几个文件里（都是纯函数或只管自己那点状态的小类型，不碰界面）：
// - AICardProtocol.swift          指令 AICardOp、解析的入口；要用当前时间的只在这里取，往下当参数传
// - AICardProtocolJSON.swift      宽容的 JSON（CardJSON）
// - AICardProtocolParser.swift    JSON → 指令和卡片（AICardParser）
// - AICardProtocolCheck.swift     校验：是哪种卡、缺什么算无效、补齐（AICardCheck）
// - AICardProtocolStream.swift    边收边拆（AICardStream）
// - AICardProtocolLinks.swift     TapKite 自己的 tapkite:// 地址
// - AICardProtocolMessages.swift  交回 Agent 的隐藏消息
// - AICardProtocolGuide.swift     给 Agent 的说明
// - AICardProtocolLedger.swift    账本（AICardLedger）
// - AICardProtocolReplay.swift    照记录重放（AICardReplay）
// - AICardProtocolMerge.swift     指令落到卡片上：put / drop / status / resolve / close（AICardMerge）
import Foundation

// MARK: - 指令

/// 一个 tapkite 块里的一条指令
enum AICardOp: Equatable {
    /// 新卡，或按 id 更新已有的卡
    case put(AICard)
    /// 撤回
    case drop(id: String, why: String?)
    /// 这一轮要做的几件（id 就是之后那张卡的 id）
    case plan([(id: String, title: String)])
    /// 交回 Agent 的事办完了。id 一般是卡片 id；行内按钮是「卡片 id#r<i>:<j>」（见 AICardProtocol.statusTarget）
    case status(id: String, ok: Bool, line: String?)
    /// 交回 Agent 的事还在做（放到后台了、要等一阵）：卡片接着转圈、写这一句，TapKite 不再问「做了吗」；做完再报 status
    case progress(id: String, line: String?)
    /// 用户没按卡片上的按钮、在对话里把这张决策卡定了（说了选哪个 / 同意 / 不要）：卡片记成拍过板，存档进「用过的」。
    /// pick：选项卡定的是哪个（从 1 数的序号或标题）；line：记在卡上的一句（「对话里定的：用 3:3:1」）
    case resolve(id: String, pick: String?, line: String?)
    /// 这件事结束了（办完、上线、不再跟）：卡片变淡收进「用过的」，写「已结束 · line」。和 drop 不一样：不是撤回，内容当时是对的
    case close(id: String, line: String?)
    /// 看不懂的：raw 是原文，reason 说哪里不对（记日志用，不给用户看）
    case invalid(raw: String, reason: String)

    static func == (a: AICardOp, b: AICardOp) -> Bool {
        switch (a, b) {
        case let (.put(x), .put(y)): return x == y
        case let (.drop(i, w), .drop(j, v)): return i == j && w == v
        case let (.plan(x), .plan(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.id == $1.id && $0.title == $1.title }
        case let (.status(i, o, l), .status(j, p, m)): return i == j && o == p && l == m
        case let (.resolve(i, o, l), .resolve(j, p, m)): return i == j && o == p && l == m
        case let (.progress(i, l), .progress(j, m)): return i == j && l == m
        case let (.close(i, l), .close(j, m)): return i == j && l == m
        case let (.invalid(r, s), .invalid(q, t)): return r == q && s == t
        default: return false
        }
    }
}

// MARK: - 协议

enum AICardProtocol {
    /// 卡片代码块的语言标签
    static let fenceTags = ["tapkite"]

    // MARK: 解析

    /// 解析一个 tapkite 块的内容（不含围栏）：一个对象、对象数组，或几个对象挨着写
    static func parseBlock(_ body: String, now: Date = Date()) -> [AICardOp] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [.invalid(raw: body, reason: "空的 tapkite 块")] }
        let (values, failure) = CardJSONParser.parseAll(text)
        var result: [AICardOp] = []
        for v in values {
            if case .array(let items) = v { result += items.flatMap { AICardParser.ops(from: $0, now: now) } } else { result += AICardParser.ops(from: v, now: now) }
        }
        if let failure { result.append(.invalid(raw: failure.raw, reason: "JSON 解析失败：" + failure.message)) }
        return result
    }

    /// 一次性拆开一段完整的回答（不是流式的时候用，比如翻历史）
    static func split(_ text: String) -> (prose: String, ops: [AICardOp]) { AICardStream().finish(text) }

    /// diff 标记 → 片段：<del>删掉的</del><ins>加上的</ins> 和 [-删掉的-]{+加上的+} 都认；没闭合的标记按原文
    static func parseDiff(_ s: String) -> [AICardDiffSpan] {
        let marks: [(open: String, close: String, ins: Bool)] = [("<del>", "</del>", false), ("<ins>", "</ins>", true),
                                                                  ("[-", "-]", false), ("{+", "+}", true)]
        var out: [AICardDiffSpan] = []
        var same = ""
        func push(_ span: AICardDiffSpan) {
            switch (out.last, span) {   // 相邻同类的并起来
            case let (.same(a)?, .same(b)): out[out.count - 1] = .same(a + b)
            case let (.del(a)?, .del(b)): out[out.count - 1] = .del(a + b)
            case let (.ins(a)?, .ins(b)): out[out.count - 1] = .ins(a + b)
            default: out.append(span)
            }
        }
        var i = s.startIndex
        scan: while i < s.endIndex {
            for m in marks {
                guard let open = s.range(of: m.open, options: [.anchored, .caseInsensitive], range: i..<s.endIndex),
                      let close = s.range(of: m.close, options: .caseInsensitive, range: open.upperBound..<s.endIndex) else { continue }
                if !same.isEmpty { push(.same(same)); same = "" }
                let inner = String(s[open.upperBound..<close.lowerBound])
                if !inner.isEmpty { push(m.ins ? .ins(inner) : .del(inner)) }
                i = close.upperBound
                continue scan
            }
            same.append(s[i])
            i = s.index(after: i)
        }
        if !same.isEmpty { push(.same(same)) }
        return out
    }

    /// 宽容地解析一段 JSON（后台整理交回的 daily.json 也用卡片这一套：尾逗号、注释、字符串里直接换行都收），
    /// 给 JSONSerialization 那样的值（字典、数组、字符串、NSNumber）；一个值都解析不出来为 nil
    static func looseJSON(_ text: String) -> Any? {
        let (values, _) = CardJSONParser.parseAll(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return values.first?.viewObject()
    }
}

// MARK: - 重放的入口（没给时间的按现在算）

extension AICardReplay {
    static func rounds(_ turns: [Turn], states records: [String: AICardStateRecord]) -> [Round] { rounds(turns, states: records, now: Date()) }
    static func replay(_ turns: [Turn], states records: [String: AICardStateRecord]) -> Result { replay(turns, states: records, now: Date()) }
    static func collect(_ turns: [Turn], states records: [String: AICardStateRecord]) -> Result { collect(turns, states: records, now: Date()) }
}
