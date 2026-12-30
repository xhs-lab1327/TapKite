// AICardModel.swift — AI 卡片的数据模型：Agent 报上来的结构化卡片（结果卡 / 决策卡）和每张卡在 TapKite 这边的状态
//
// 设计稿：审阅页 v3.5（中间一列是对话，卡片放在旁边的卡片栏）。这里只有纯数据，不依赖界面：
// - AICard：Agent 用 ```tapkite 块（或 tapkite_report 工具）报上来的一张卡，按 id 原地更新
// - AICardAction：卡片上的按钮，点了谁来做（交回 Agent / TapKite 直接做）
// - AICardState：这张卡在 TapKite 这边做到哪一步了（选了哪个、按了哪个、用过了没、收起了没；边做边报的版本、看过没、
//   撤回 / 过时、正在操作时先不换的新版）
// - AICard.changes(from:)：和旧版比，界面上显示的字段改了哪些（「刚更新 · 改了啥」）
// - AICardVersion / AICardState.history：这张卡以前的几版（同 id 更新、换轮时同 id 换掉、拍过板后的更正卡都接着记），卡片底下「‹ 第 2 / 3 版 ›」翻着看
// - 第 9 种：视图卡（type: view，积木 / 画布），内容在 AICard.view（AIViewSpec，见 AIViewSpec.swift）；复制、历史、朗读用 plainText（alt）
// - TapKite 自己办的按钮（do: open 到 tapkite:// 地址）：AICardLinks（上层登记每种地址怎么办、谁画的卡片点了都走 press）、
//   AICardLinkOutcome（办成 / 没办成 / 只是去了别处）、AICardLinkMark（办过的结果，存在 AICardState.links，跟着对话记录存）、
//   AICardLinkEvent（同一份记录几处显示时，一处办完别处跟上）
// - AICardSet：凭一份对话记录的卡片和状态就能画、能点的一组卡（不用开对话卡片、不用接回会话：设置页里看日报 / 汇报），
//   点过写回记录（AICardStateRecord.storing）；要交回 Agent 的按钮交给 AICardSet.agentExit（这一轮没人接）
// 按钮的 key 和审阅页一致：卡片底部的按钮 "a<i>"，选项里的按钮 "o<i>:<j>"，列表行上的按钮 "r<i>:<j>"
import Foundation

/// 卡片种类
enum AICardType: String, CaseIterable {
    case event      // 日历事件：月 / 日 / 星期方块 + 标题、时间地点 + 状态行
    case object     // 一个或几个对象（邮件、文件、联系人…）：每行图标 + 标题 + 小字，可带行内按钮
    case list       // 清单（今天要回的 3 封）：同 object，行更紧凑
    case metric     // 数字 + 条形
    case draft      // 一段草稿文字（可换语气、复制、插入）
    case choice     // 几个选项挑一个（推荐的默认展开）
    case confirm    // 确认卡：要做的事说清楚，允许 / 不用了
    case diff       // 改了什么：删掉的划线、加上的高亮
    case view       // 视图卡：8 种画不清的可视化（积木 stats / line / bar / table / timeline / kv / map，或沙盒里的画布）
}

/// 按钮点了谁来做
enum AICardActionKind: String {
    case agent      // 交回 Agent：TapKite 发一条用户看不见的消息（say），这张卡转圈，直到 Agent 回报
    case open       // 打开 url（网址 / 文件路径 / 应用）：TapKite 直接做
    case copy       // 复制 text：TapKite 直接做
    case insert     // 插入到发起对话时的那个输入框：TapKite 直接做
    case local      // 只在本地记一笔（「先不转」「只加到我的日历」），下一次告诉 Agent
    case edit       // 在卡片下面写标注，随下一句发给 Agent（「改一下」）
    case allow      // 权限确认卡：允许（optionId 是 ACP 的权限选项）
    case deny       // 权限确认卡：拒绝
}

extension AICardActionKind {
    /// TapKite 本地做、做完卡片照旧留着的（打开、复制、插入）：不算拍板，按了不用完
    var isLocalTool: Bool { self == .open || self == .copy || self == .insert }
}

enum AICardActionStyle: String {
    case primary    // 白底主按钮
    case normal     // 灰底
    case tertiary   // 只有字（撤销、不用了）
}

struct AICardAction: Equatable {
    var title: String
    var kind: AICardActionKind
    var style: AICardActionStyle = .normal
    /// kind == .agent：发给 Agent 的话；没写就由 TapKite 拼「用户在卡片「标题」上点了「按钮」」
    var say: String?
    /// kind == .open
    var url: String?
    /// kind == .copy / .insert
    var text: String?
    /// 执行中按钮上的字（「发送中…」）；没写用「处理中…」
    var busy: String?
    /// 做完以后按钮上 / 「用过的」那一行写的字（「已发送」「约了 周四 15:00」）
    var done: String?
    /// SF Symbol 名（可选）
    var icon: String?
    /// kind == .allow / .deny：ACP 权限请求的 optionId
    var optionId: String?
    /// TapKite 自己加的按钮（草稿卡的「插入到 <App>」/「复制」/「撤销」，见 withInsertActions）；Agent 写的是 nil
    var tapkite: AICardTapKiteAction? = nil
}

/// TapKite 自己加在卡片上的按钮（Agent 不用写）
enum AICardTapKiteAction: Equatable {
    case insert     // 「插入到 <App>」；没有发起时的输入框就是「复制」
    case copy       // 有输入框时，插入旁边的「复制」
    case undo       // 插进去以后：「撤销」
    case undoLink   // TapKite 自己办的按钮（tapkite:// 地址）办成以后结果旁边的「撤销」：key 是原来那个按钮的，url 是上层给的撤销地址（见 AICardLinks）
}

/// 插入的结果（按钮上那一行）：插进去了（旁边「撤销」），或没插成、复制了（一会儿恢复）
struct AICardInserted: Equatable {
    /// 按的是哪个按钮
    var key: String
    /// 「已插入到 Mail」「已插入到 Mail 现在的输入框」「已复制，没找到能插入的地方」
    var line: String
    /// 插进去了：能撤销
    var undoable: Bool
}

struct AICardRow: Equatable {
    var icon: String?          // bundle id（com.apple.mail）或 SF Symbol
    var title: String
    var sub: String?
    var actions: [AICardAction] = []
}

/// 卡片里的一张图：src 是本机文件（绝对路径或 ~）、data: 内联，或 http(s) 网址（网址不自动下载，点一下才加载）
struct AICardImage: Equatable {
    var src: String
    var caption: String?
}

struct AICardEvent: Equatable {
    var title: String
    var month: String?         // 「11月」
    var day: String?           // 「26」
    var weekday: String?       // 「周三」
    var time: String?          // 「19:30–21:00」
    var place: String?         // 「南山 LandMark Coffee」
}

struct AICardBar: Equatable {
    var label: String
    var value: Double
    /// 有基准（预算）时画成「基准 + 超出部分」
    var base: Double?
    /// 右边显示的字（「+18%」）；没写就显示 value
    var display: String?
}

struct AICardOption: Equatable {
    var title: String
    var sub: String?
    var recommended = false
    /// 展开后选项里的小预览（几行 key: value）
    var preview: [AICardKV] = []
    var actions: [AICardAction] = []
}

struct AICardTone: Equatable {
    var name: String           // 「正式」「轻松」
    var text: String
}

struct AICardKV: Equatable {
    var key: String
    var value: String
}

/// diff：删掉的划线，加上的高亮
enum AICardDiffSpan: Equatable {
    case same(String)
    case del(String)
    case ins(String)
}

/// Agent 报上来的一张卡。同一个 id 再报 = 更新这张
struct AICard: Equatable {
    var id: String
    var type: AICardType
    var title: String
    var icon: String?
    var note: String?
    /// 这张卡说了什么，一句话（「外地 8 位：6 位确认，2 位没回」）：卡片收在清单里时，标题下面写的就是它。Agent 没写时用 gistLine 兜
    var gist: String?
    // event
    var event: AICardEvent?
    var status: String?                // event / object 下面的状态行（「已加到个人日历 · 提前 15 分钟提醒」）
    var statusWarn = false             // 状态行用琥珀色（「已从日历删除」）
    // object / list
    var rows: [AICardRow] = []
    // metric
    var big: String?
    var unit: String?
    var delta: String?
    var sub: String?
    var bars: [AICardBar] = []
    // draft
    var tones: [AICardTone] = []
    var defaultTone = 0
    // choice
    var options: [AICardOption] = []
    var noneHint: String?              // 「都不合适？说一下你想要的」
    // confirm
    var kv: [AICardKV] = []
    var body: String?
    // confirm / diff
    var diff: [AICardDiffSpan] = []
    // 通用
    /// 图片（标题下面、正文上面；最多 4 张）
    var images: [AICardImage] = []
    var actions: [AICardAction] = []
    /// Agent 显式标的「要你拍板」；nil = 按主按钮猜
    var need: Bool?
    /// 更正卡：替换哪张（旧的标「已过时」）
    var replaces: String?
    /// choice 拍板后标题旁的小字（「已出票」「已预订」）；没写用「已执行」
    var doneNote: String?
    /// view：积木或画布（AIViewSpec.parse 出来的）
    var view: AIViewSpec?

    /// 复制、历史、朗读、记录里用的一句：视图卡是 alt（没写就是标题），别的是标题
    var plainText: String { type == .view ? (view?.plainText ?? title) : title }

    /// 清单里标题下面那一句：Agent 写了 gist 就用它；没写就从卡片上最能代表结果的内容里取一句
    /// （状态行 → 大数字 → 日程的时间地点 → 小字 → 各行 → 选项 → 键值 → 正文 → 草稿 → 图的说明）。都没有时是空的，那一行只写标题
    var gistLine: String {
        func t(_ s: String?) -> String? {
            guard let x = s?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces), !x.isEmpty else { return nil }
            return x
        }
        func join(_ parts: [String?], _ sep: String = " · ") -> String? { t(parts.compactMap { t($0) }.joined(separator: sep)) }
        if let g = t(gist) { return g }
        if let s = t(status) { return s }
        if let b = t(big) { return join([b + (unit ?? ""), delta, sub]) ?? b }
        if let e = event, let line = join([join([(e.month ?? "") + (e.day.map { $0 + ((e.month ?? "").isEmpty ? "" : "日") } ?? ""), e.weekday, e.time], " "), e.place]) { return line }
        if let n = t(note) { return n }
        if let r = rows.first, let first = t(r.title) { return rows.count > 1 ? "\(first) 等 \(rows.count) 项" : (join([first, r.sub]) ?? first) }
        if !options.isEmpty { return "\(options.count) 个选项：" + options.compactMap { t($0.title) }.joined(separator: "、") }
        if let k = kv.first { return join(kv.prefix(2).map { $0.key + " " + $0.value }) ?? k.value }
        func sentence(_ s: String?) -> String? {
            guard let x = t(s) else { return nil }
            if let end = x.firstIndex(where: { "。！？!?".contains($0) }), x.distance(from: x.startIndex, to: end) >= 4 { return String(x[...end]) }
            return x
        }
        if let b = sentence(body) { return b }
        if tones.indices.contains(defaultTone), let d = sentence(tones[defaultTone].text) { return d }
        if !diff.isEmpty { return t(diff.map { span -> String in if case .ins(let x) = span { return x }; if case .same(let x) = span { return x }; return "" }.joined()) ?? "" }
        if type == .view, let a = t(view?.alt) { return a }
        return ""
    }

    /// 决策卡 = 要你动手的：选项、确认，以及有主按钮等你按的（「发送」「全部发送」）。
    /// 只有打开 / 撤销这种可做可不做的，是结果卡；草稿卡的「插入」「复制」是 TapKite 本地做、能反复按的，也不算
    var isDecision: Bool {
        if let need { return need }
        if type == .choice || type == .confirm { return true }
        return actions.contains { $0.style == .primary && !$0.kind.isLocalTool }
    }

    /// 能拍板的按钮（交回 Agent、本地记一笔、允许、拒绝）的 key；打开 / 复制 / 插入 / 改一下不算
    var decisionKeys: [String] {
        func ok(_ a: AICardAction) -> Bool { a.kind == .agent || a.kind == .local || a.kind == .allow || a.kind == .deny }
        var keys: [String] = []
        for (i, a) in actions.enumerated() where ok(a) { keys.append("a\(i)") }
        for (i, o) in options.enumerated() { for (j, a) in o.actions.enumerated() where ok(a) { keys.append("o\(i):\(j)") } }
        for (i, r) in rows.enumerated() { for (j, a) in r.actions.enumerated() where ok(a) { keys.append("r\(i):\(j)") } }
        return keys
    }

    /// 选项卡、确认卡按了会执行的按钮就用完了；其它决策卡按了主按钮用完（打开 / 复制 / 插入 / 改一下不算）
    func usesUp(_ key: String, _ action: AICardAction) -> Bool {
        guard isDecision, !action.kind.isLocalTool, action.kind != .edit else { return false }
        if type == .choice || type == .confirm { return true }
        return key.hasPrefix("a") && action.style == .primary
    }

    /// 按 key 找按钮："a<i>" / "o<i>:<j>" / "r<i>:<j>"
    func action(for key: String) -> AICardAction? {
        guard let head = key.first else { return nil }
        let parts = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        switch head {
        case "a": return parts.count == 1 && actions.indices.contains(parts[0]) ? actions[parts[0]] : nil
        case "o":
            guard parts.count == 2, options.indices.contains(parts[0]), options[parts[0]].actions.indices.contains(parts[1]) else { return nil }
            return options[parts[0]].actions[parts[1]]
        case "r":
            guard parts.count == 2, rows.indices.contains(parts[0]), rows[parts[0]].actions.indices.contains(parts[1]) else { return nil }
            return rows[parts[0]].actions[parts[1]]
        default: return nil
        }
    }
}

/// 一张卡在 TapKite 这边的状态（界面和账本都看它）
/// 一张卡以前的一版：Agent 同 id 更新过以后，旧的留在这里（卡片底下「‹ 第 2 / 3 版 ›」翻回去看，只读）
struct AICardVersion: Equatable {
    var card: AICard
    /// 那一版是什么时候到的（卡片右下角写的时间）
    var at: Date?
}

final class AICardState {
    /// choice：展开的是哪个选项（nil = 推荐的那个；-1 = 都收起）
    var selected: Int?
    /// choice：按了哪个选项里的哪个按钮
    var picked: (option: Int, action: Int)?
    /// 做完的按钮 key
    var done: Set<String> = []
    /// 正在执行的按钮 key（转圈）。清单里几行可以同时在办，所以是集合；卡片级的按钮在办时整张卡的按钮都不能再按
    var busy: Set<String> = []
    /// 「打开」的文件已经不在了的按钮 key：按钮写「找不到了」、不能按（外壳画卡片时和按下时各查一次）
    var missing: Set<String> = []
    /// 执行失败的原因和是哪个按钮（那个按钮变琥珀，给「重试」）
    var failed: String?
    var failedKey: String?
    /// Agent 回报后覆盖状态行
    var statusLine: String?
    var statusWarn = false
    /// draft：当前语气
    var tone: Int?
    /// 决策卡用完的时间和那一行字；用完 0.4 秒后飞进「用过的」
    var usedAt: Date?
    var usedLine: String?
    /// 单张收起（摊开模式下点标题那行）
    var collapsed = false
    /// 「收起」模式下单张展开
    var expanded = false
    /// 边做边报：这张卡的版本、你看过的版本、撤回原因、是否已过时
    var version = 1
    /// 这张卡最后一次到 / 更新的时间（卡片右下角「更新于 14:32」）；从记录重新打开时按那一轮的时间算
    var updatedAt: Date?
    var seenVersion = 0
    var dropped: String?
    var stale = false
    /// 刚更新：标「刚更新」，点开看改了什么（旧值 → 新值）
    var changes: [(key: String, old: String, new: String)] = []
    /// 这一轮还在跑时报上来的（左上角蓝点只给这种，和更新过、新版还没看的）
    var arrivedLive = false
    /// 撤回时你没看过、也不在眼前：直接拿掉，「用过的」里也没有这一行（账本里照样记「撤回了」）
    var removed = false
    /// 撤回时你没看过、也不在眼前（卡片夹里照样留在「已完成 · 撤回的」）：账本里告诉 Agent「用户没看过」
    var droppedUnseen = false
    /// 已过时的原因（拍过板以后又撤回：写撤回原因；被更正卡顶掉的不写，「用过的」那行写「后来有更正」）
    var staleNote: String?
    /// 你正在操作时报上来的新版 / 撤回：先不换，卡片顶上一条「有更新 · 换上」/「这张撤回了 · 收起」
    var pendingCard: AICard?
    var pendingChanges: [(key: String, old: String, new: String)] = []
    var pendingDrop: String?
    /// 你自己点开了某个选项（还没执行）：算「在操作」
    var userSelected = false
    /// 你按了旧版本的按钮、TapKite 先换上了新版：「改了啥」展开，上面一行请你看清再按一次
    var recheck = false
    /// 交回 Agent 的事没回报 / 报了没成功、正等着自动重试：按钮照样转圈，下面一行小字（「满房了 · 2 秒后自动重试」「自动重试第 1 次…」）
    var retryNote: String?
    /// 自动重试了几次还是不行（> 0 且 failed）：失败那行写上「自动重试了 N 次」，后面给「改一下」
    var retried = 0
    /// 一摞里点过「稍后」（回到最上面时标「稍后的」）
    var deferred = false
    /// 一摞里拍了板、还在 5 秒撤销期里（按的是哪个按钮）：撤销了就清掉，交出去以后转成 busy / done
    var deckPending: String?
    /// 视图卡的画布：自检通过过的几版（AICanvasSpec.checkKey）—— 再显示这几版（重建视图、用过的点开看、新版换上）不用再查
    var canvasPassed: Set<String> = []
    /// 一次回复最多 1 张画布：这张是多出来的，卡片上只显示 alt（账本里告诉 Agent）
    var canvasLimited = false
    /// 画布的结果（账本用）：「画布没画成」「新版画布没画成，还显示旧的」
    var canvasNote: String?
    /// 草稿插进发起时的输入框了（旁边「撤销」）/ 没插成、复制了（按钮上一行，一会儿恢复）；见 AICard.withInsertActions
    var inserted: AICardInserted?
    /// 决策卡你点了「忽略」：不拍板、直接关掉（什么都不发，进「用过的」写「忽略了」，下一轮账本告诉 Agent）
    var ignored = false
    /// 这张决策卡你看过、没按按钮，之后直接在对话里说了话（多半就是在回应它：都不满意、换个做法）：不再算「等你拍板」
    /// （右上角不再闪琥珀），卡还摆着，等 Agent 更新 / 记成定了 / 撤回；卡片换了新版就重新算
    var talked = false
    /// 这件事结束了（Agent 报的 close：办完了、上线了、不再跟了）：卡片变淡收进「用过的」，写「已结束 · 结果」，点开还能看原卡
    var ended = false
    /// 你点开这段对话时这张卡（这一版）已经摆着：收起来以后右上角不再为它闪琥珀（卡上照旧等你拍板、「还有 N 件要你拍板」照写）。
    /// 换了新版重新算
    var ackVersion = 0
    var acknowledged: Bool { ackVersion >= version }
    /// 这张卡以前的几版（旧的在前，不含现在这版）：同 id 更新、换轮时同 id / 同标题换掉、拍过板后的更正卡都接着记。
    /// 卡片底下「‹ 第 2 / 3 版 ›」翻回去看（只读）；最多留 maxHistory 版，更早的丢掉
    var history: [AICardVersion] = []
    static let maxHistory = 20
    /// TapKite 自己办的按钮（do: open 到 tapkite:// 地址）办过的结果：按钮 key → 结果（见 AICardLinks）。在办的不在这里，在 busy 里
    var links: [String: AICardLinkMark] = [:]
    /// 落在这张卡上的 put 有几次（新到的那次算 1；同 id 原地换、原样又报、先挂着的新版、关掉 / 撤回后又报上来的都算）。
    /// 外壳边做边报和从记录重放数的是同一样东西，拍过板后又被更新、出更正卡时记下「第几次之后」（fixedBy）
    var puts = 0
    /// 拍过板后又被更新、换成了更正卡：更正卡的 id、那时这张卡上落过几次 put。记进对话记录 ——
    /// 你在卡上点的按钮要到进下一轮之前才放回去，重放到同一次 put 时凭它照样出更正卡（AICardReplay.recordedFix），重新打开和关掉前一样
    var fixedBy: (id: String, after: Int)?
    /// 你把这张从更早的轮里拿回到了第几轮（卡片栏「还有 N 张留在上一轮 · 拿回来」；设置页里按了这张卡上交回 Agent 的按钮）。
    /// 你打字开的一轮最多带 carryMax 张，留下的这几张拿回来以后不占名额。记进对话记录：重放到这几轮的开头时照样带上（AICardReplay.backInto）
    var broughtBack: Set<Int> = []

    init() {}

    /// 换上新版之前把旧的这版记下来（at：旧版到的时间）。和上一版一模一样的不重复记
    func archive(_ old: AICard, at: Date?) {
        guard history.last?.card != old else { return }
        history.append(AICardVersion(card: old, at: at))
        if history.count > Self.maxHistory { history.removeFirst(history.count - Self.maxHistory) }
    }

    /// 卡片底下写的「第 n 版」里的 n：以前留下的几版 + 现在这版
    var versionCount: Int { history.count + 1 }

    /// 按过会执行的按钮（含 TapKite 自己办成了的 tapkite:// 按钮：「不用了」「停用」也是用户拍的板）
    var isDecided: Bool { picked != nil || !done.isEmpty || links.values.contains { $0.kind != .failed } }
    /// 能拍板的按钮都按完了（做完了 / 找不到了）：卡上没东西可按了，算拍过板。
    /// 一个能拍板的按钮都没有的不算（Agent 标了要你拍板、又没给按钮：留着等你看，或者点「忽略」）。
    /// 清单里了结了的那一行（点了「不用了」这类，见 rowSettled）算按完：行里别的按钮不用再按；带 tapkite:// 按钮、
    /// 又没有能拍板的按钮的行（「接着办」+「不用了」）要了结了才算按完 ——「接着办」只是去了别处，和打开一样不算拍板
    func nothingLeft(on c: AICard) -> Bool {
        func finished(_ k: String) -> Bool { done.contains(k) || missing.contains(k) }
        let keys = c.decisionKeys
        let cardKeys = keys.filter { !$0.hasPrefix("r") }
        var rows: [Int] = []
        for (i, r) in c.rows.enumerated() where r.actions.contains(where: { AICardLinks.isLink($0) }) || keys.contains(where: { AICardLinks.row(of: $0) == i }) {
            rows.append(i)
        }
        guard !cardKeys.isEmpty || !rows.isEmpty else { return false }
        return cardKeys.allSatisfy(finished) && rows.allSatisfy { i in
            if rowSettled(i) { return true }
            let mine = keys.filter { AICardLinks.row(of: $0) == i }
            return !mine.isEmpty && mine.allSatisfy(finished)
        }
    }
    /// 清单第 i 行了结了：行里有一个 TapKite 自己办的按钮办成了、而且是了结这件的（「不用了」）
    func rowSettled(_ i: Int) -> Bool {
        links.contains { $0.value.kind == .settled && AICardLinks.row(of: $0.key) == i }
    }
    /// 已拍板：按过会执行的按钮（在办、办完、用完飞走都算）
    var isActed: Bool { isDecided || !busy.isEmpty || usedAt != nil }
    var hasPending: Bool { pendingCard != nil || pendingDrop != nil }
    /// 左上角蓝点：这一轮跑着时报上来、还没看过的；或者更新过、新版还没看的
    var isUnseen: Bool { dropped == nil && !stale && seenVersion < version && (arrivedLive || version > 1) }
    /// 记成看过（点了、滑到了、翻到了、展开了、从进度 / 底边那条跳过来）；返回有没有变
    @discardableResult
    func markSeen() -> Bool {
        guard seenVersion < version else { return false }
        seenVersion = version
        return true
    }
}

// MARK: - 记下来的状态（对话记录里存，从记录重新打开时还原）

/// AICardState 里你做过的事：选了哪个、按完了哪些、忽略 / 稍后 / 收起、语气、撤回 / 过时、回报的状态行。
/// 在办的（busy）、撤销期里的、等着换上的新版不记：重新打开时会话是新的，那些已经接不上了
struct AICardStateRecord: Codable, Hashable {
    var selected: Int?
    var pickedOption: Int?
    var pickedAction: Int?
    var done: [String]?
    var missing: [String]?
    var tone: Int?
    var usedAt: Date?
    var usedLine: String?
    var collapsed: Bool?
    var expanded: Bool?
    var ignored: Bool?
    var ended: Bool?
    var talked: Bool?
    var deferred: Bool?
    var dropped: String?
    var removed: Bool?
    /// 旧记录没有这一样（那时没看过的只写在 removed 里）
    var droppedUnseen: Bool?
    var stale: Bool?
    var staleNote: String?
    var failed: String?
    var failedKey: String?
    var statusLine: String?
    var statusWarn: Bool?
    /// 点开对话时看过这一版（acknowledged）：重新打开时记成看过当时那一版
    var acked: Bool?
    /// TapKite 自己办的按钮办过的结果（「不用了」→ 不再提醒）：重新打开时那一行照旧是了结的样子，不会又变回能点的「不用了」
    var links: [String: AICardLinkMark]?
    /// 拍过板后又被更新、换成了更正卡：更正卡的 id 和那时这张卡上落过几次 put（AICardState.fixedBy）。
    /// 旧记录没有这两样：重放时照「最后是拍过板、被顶掉的过时」推（AICardReplay.recordedFix）
    var fixedBy: String?
    var fixedAfter: Int?
    /// 拿回到了第几轮（AICardState.broughtBack）
    var back: [Int]?

    init(_ s: AICardState) {
        selected = s.selected
        pickedOption = s.picked?.option
        pickedAction = s.picked?.action
        done = s.done.isEmpty ? nil : s.done.sorted()
        missing = s.missing.isEmpty ? nil : s.missing.sorted()
        tone = s.tone
        usedAt = s.usedAt
        usedLine = s.usedLine
        collapsed = s.collapsed ? true : nil
        expanded = s.expanded ? true : nil
        ignored = s.ignored ? true : nil
        ended = s.ended ? true : nil
        talked = s.talked ? true : nil
        deferred = s.deferred ? true : nil
        dropped = s.dropped
        removed = s.removed ? true : nil
        droppedUnseen = s.droppedUnseen ? true : nil
        stale = s.stale ? true : nil
        staleNote = s.staleNote
        failed = s.failed
        failedKey = s.failedKey
        statusLine = s.statusLine
        statusWarn = s.statusWarn ? true : nil
        acked = s.acknowledged ? true : nil
        links = s.links.isEmpty ? nil : s.links
        fixedBy = s.fixedBy?.id
        fixedAfter = s.fixedBy?.after
        back = s.broughtBack.isEmpty ? nil : s.broughtBack.sorted()
    }

    /// 什么都没做过（不用记）
    var isEmpty: Bool { self == AICardStateRecord(AICardState()) }

    func apply(to s: AICardState) {
        s.selected = selected
        if let o = pickedOption, let a = pickedAction { s.picked = (o, a) }
        s.done = Set(done ?? [])
        s.missing = Set(missing ?? [])
        s.tone = tone
        s.usedAt = usedAt
        s.usedLine = usedLine
        s.collapsed = collapsed ?? false
        s.expanded = expanded ?? false
        s.ignored = ignored ?? false
        s.ended = ended ?? false
        s.talked = talked ?? false
        s.deferred = deferred ?? false
        s.dropped = dropped
        s.removed = removed ?? false
        s.droppedUnseen = droppedUnseen ?? false
        s.stale = stale ?? false
        s.staleNote = staleNote
        s.failed = failed
        s.failedKey = failedKey
        s.statusLine = statusLine
        s.statusWarn = statusWarn ?? false
        if acked == true { s.ackVersion = s.version }
        s.links = links ?? [:]
        s.fixedBy = fixedBy.map { ($0, fixedAfter ?? 0) }
        s.broughtBack = Set(back ?? [])
    }
}

// MARK: - 改了啥（刚更新时点开看的那几行）

extension AICard {
    /// 和旧版比，界面上显示的字段改了哪些（旧值 → 新值）：标题、小字、清单里那一句、状态行、日程的日期 / 时间 / 地点、选项的标题 / 小字、
    /// 各行、大数字 / 变化 / 条形、键值 / 正文、草稿。都没变（只改了按钮之类）时给一行「内容有变化」
    func changes(from old: AICard) -> [(key: String, old: String, new: String)] {
        var out: [(key: String, old: String, new: String)] = []
        func cmp(_ key: String, _ a: String?, _ b: String?) {
            let x = (a ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let y = (b ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard x != y else { return }
            out.append((key, Self.clipChange(x), y.isEmpty ? "（去掉了）" : Self.clipChange(y)))
        }
        func joined(_ parts: [String?]) -> String { parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ") }
        cmp("标题", old.title, title)
        cmp("小字", old.note, note)
        cmp("一句话", old.gist, gist)
        cmp("状态", old.status, status)
        if old.event != nil || event != nil {
            let a = old.event, b = event
            cmp("日程", a?.title, b?.title)
            func date(_ e: AICardEvent?) -> String? {
                guard let e else { return nil }
                let md = (e.month ?? "") + (e.day.map { $0 + ((e.month ?? "").isEmpty ? "" : "日") } ?? "")
                return joined([md, e.weekday]).replacingOccurrences(of: " · ", with: " ")
            }
            cmp("日期", date(a), date(b))
            cmp("时间", a?.time, b?.time)
            cmp("地点", a?.place, b?.place)
        }
        for i in 0..<max(old.options.count, options.count) {
            let a = old.options.indices.contains(i) ? old.options[i] : nil
            let b = options.indices.contains(i) ? options[i] : nil
            cmp("选项 \(i + 1)", a?.title, b?.title)
            if a != nil && b != nil { cmp("选项 \(i + 1) 小字", a?.sub, b?.sub) }
        }
        for i in 0..<max(old.rows.count, rows.count) {
            let a = old.rows.indices.contains(i) ? old.rows[i] : nil
            let b = rows.indices.contains(i) ? rows[i] : nil
            cmp("第 \(i + 1) 行", a.map { joined([$0.title, $0.sub]) }, b.map { joined([$0.title, $0.sub]) })
        }
        cmp("数字", joined([old.big.map { $0 + (old.unit ?? "") }]), joined([big.map { $0 + (unit ?? "") }]))
        cmp("变化", old.delta, delta)
        if type == .metric || old.type == .metric { cmp("说明", old.sub, sub) }
        func bar(_ b: AICardBar) -> String { b.label + " " + (b.display ?? Self.number(b.value)) }
        for i in 0..<max(old.bars.count, bars.count) {
            cmp("条形 \(i + 1)", old.bars.indices.contains(i) ? bar(old.bars[i]) : nil, bars.indices.contains(i) ? bar(bars[i]) : nil)
        }
        var keys: [String] = old.kv.map(\.key)
        for k in kv.map(\.key) where !keys.contains(k) { keys.append(k) }
        for k in keys {
            cmp(k, old.kv.first { $0.key == k }.map { k + "：" + $0.value }, kv.first { $0.key == k }.map { k + "：" + $0.value })
        }
        cmp("正文", old.body, body)
        if old.view != nil || view != nil {
            cmp("说明", old.view?.alt, view?.alt)
            if old.view?.alt == view?.alt && (old.view?.blocks != view?.blocks || old.view?.canvas?.html != view?.canvas?.html) {
                out.append(("图", "", view?.isCanvas == true ? "画布换了新版" : "图里的数据有变化"))
            }
        }
        let toneA = old.tones.indices.contains(old.defaultTone) ? old.tones[old.defaultTone].text : nil
        let toneB = tones.indices.contains(defaultTone) ? tones[defaultTone].text : nil
        cmp("草稿", toneA, toneB)
        if out.isEmpty && old != self { out.append(("内容", "", "按钮或细节有变化")) }
        return out
    }

    private static func clipChange(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\n", with: " ")
        return t.count > 80 ? String(t.prefix(80)) + "…" : t
    }

    private static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}

// MARK: - 插入到发起时的输入框（审阅页 #insert）

extension AICard {
    /// 草稿里现在用的那段：选中的语气（没选过用默认的），没有语气写正文，再没有用 plainText
    func draftText(tone: Int?) -> String {
        let t = tone ?? defaultTone
        if tones.indices.contains(t) { return tones[t].text }
        if let f = tones.first { return f.text }
        return body ?? plainText
    }

    /// 按发起对话时有没有输入框，重写插入 / 复制按钮（显示前 TapKite 自己做，Agent 不用知道是在哪问的）。app = 那个输入框所在应用的名字，nil = 触发点不是输入框：
    /// - 所有 do: insert 的按钮：有输入框写「插入到 <App>」，没有写「复制」（按了就复制）
    /// - 草稿卡：没有插入按钮就在最后加一个（主按钮；卡上已有别的主按钮时是普通按钮）；没有输入框、又已经有复制按钮时不加；
    ///   有输入框、没有复制按钮时旁边再加「复制」
    /// - 插进去了（inserted.undoable）：按的那个写「已插入到 <App>」，旁边 TapKite 加的「复制」换成「撤销」（没有就加在最后）；
    ///   没插成、复制了：按的那个写「已复制，没找到能插入的地方」
    /// TapKite 加的按钮（tapkite != nil）都排在最后，Agent 自己的按钮 key 不变；再算一遍会先去掉上次加的，同样的输入结果一样
    func withInsertActions(target app: String?, inserted: AICardInserted?) -> AICard {
        var c = self
        func fix(_ a: inout AICardAction, key: String) {
            guard a.kind == .insert else { return }
            a.title = app.map { "插入到 " + $0 } ?? "复制"
            a.icon = app == nil ? "doc.on.doc" : "text.insert"
            a.busy = "插入中…"
            a.done = inserted?.key == key ? inserted?.line : (app == nil ? "已复制" : "已插入")
        }
        var acts = actions.filter { $0.tapkite == nil }
        for i in acts.indices { fix(&acts[i], key: "a\(i)") }
        for i in c.options.indices { for j in c.options[i].actions.indices { fix(&c.options[i].actions[j], key: "o\(i):\(j)") } }
        for i in c.rows.indices { for j in c.rows[i].actions.indices { fix(&c.rows[i].actions[j], key: "r\(i):\(j)") } }
        let undo = AICardAction(title: "撤销", kind: .insert, style: .tertiary, busy: "撤销中…", done: "已撤销", icon: "arrow.uturn.backward", tapkite: .undo)
        let undoable = inserted?.undoable == true
        var undoPlaced = false
        if type == .draft {
            let hasInsert = acts.contains { $0.kind == .insert }
            let hasCopy = acts.contains { $0.kind == .copy }
            if !hasInsert && (app != nil || !hasCopy) {
                let primary = !acts.contains { $0.style == .primary }
                var a = AICardAction(title: "", kind: .insert, style: primary ? .primary : .normal, tapkite: .insert)
                fix(&a, key: "a\(acts.count)")
                acts.append(a)
            }
            if app != nil && !hasCopy {
                if undoable { acts.append(undo); undoPlaced = true }
                else { acts.append(AICardAction(title: "复制", kind: .copy, done: "已复制", icon: "doc.on.doc", tapkite: .copy)) }
            }
        }
        if undoable && !undoPlaced { acts.append(undo) }
        c.actions = acts
        return c
    }
}

// MARK: - TapKite 自己办的按钮（do: open 到 tapkite:// 地址）

/// tapkite:// 按钮办得怎样：上层办完报回来（见 AICardLinks.on）
enum AICardLinkOutcome: Equatable {
    /// 只是去了别处（回到那份对话、打开日报）：这一行不变，按钮照旧能点
    case navigated
    /// 办成了。line：写在这一行 / 这个按钮上的一句（「不再提醒」「已停用」）；
    /// settles：了结了这件 —— 清单的这一行变淡、标题划掉；决策卡上卡片级的按钮 = 拍了板（和按了用完它的按钮一样收进「用过的」）；
    /// undo：撤销用的地址（同样交给上层办；nil = 不给撤销）
    case done(line: String, settles: Bool, undo: String?)
    /// 没办成：reason 写在这一行里（不变淡），按钮还能再点
    case failed(String)
}

/// 一个 tapkite:// 按钮办过的结果（AICardState.links，按按钮 key）。跟着卡片状态一起存（AICardStateRecord.links）：
/// 重新打开时照旧是办过的样子，办成了的不会再办一次
struct AICardLinkMark: Codable, Hashable {
    enum Kind: String, Codable {
        /// 办成了：按钮换成结果那句，这一行照旧
        case done
        /// 办成了、了结了这件：清单这一行变淡、标题划掉，结果那句写在行里
        case settled
        /// 没办成：line 是原因，按钮还能再点
        case failed
    }
    var kind: Kind
    /// 结果那句 / 没办成的原因
    var line: String
    /// 撤销用的地址（上层给的）；nil = 不能撤销
    var undo: String?
    /// 撤销没成的原因：这件照旧是办成的样子，结果下面写这句
    var undoFailed: String?

    init(kind: Kind, line: String, undo: String? = nil, undoFailed: String? = nil) {
        self.kind = kind
        self.line = line
        self.undo = undo
        self.undoFailed = undoFailed
    }
}

/// tapkite:// 地址谁来办、办完卡片上怎么变。以前这类按钮当成「被拒绝的地址」顺带被 main.swift 接走，办完卡片上不变样
/// （点了「不用了」看不出点上没有，有人连点两次）；现在是卡片认识的一类：
/// - 上层按地址登记（on）：main.swift 启动时登记「接着办」「不用了」「再跑一次」「停用这条任务」…；新加一种地址只在上层登记一条，
///   卡片这边（外壳、视图）不用改。run 办完调 done 报结果（可以晚点调，在主线程）；纯导航的（打开日报）报 .navigated，这一行不变
/// - 谁画的卡片（对话卡片、以后设置页里的日报）点了 tapkite:// 按钮都走 press：查重（在办的、办成了的不再办）、标在办、交给 perform、
///   按结果改这张卡的状态，状态变了回调 changed —— 调用方存起来、重画（结果怎么画在 AICardView）
/// 这个文件不依赖界面和后台整理 / 任务调度：卡片外壳、测试都能单独编
final class AICardLinks {
    static let shared = AICardLinks()
    typealias Done = (AICardLinkOutcome) -> Void
    /// 登记过的地址：认得出就给一个「办」的闭包，认不出 nil
    private var handlers: [(String) -> ((@escaping Done) -> Void)?] = []

    init() {}

    /// 协议名不分大小写
    static func acceptsScheme(_ scheme: String?) -> Bool { scheme?.lowercased() == "tapkite" }

    /// 是不是 TapKite 自己办的地址（tapkite://…；协议不分大小写，前后空白不算）
    static func isLink(_ raw: String?) -> Bool {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, let u = URL(string: t) else { return false }
        return acceptsScheme(u.scheme)
    }

    /// 按钮是不是 TapKite 自己办的（do: open + tapkite:// 地址）
    static func isLink(_ a: AICardAction) -> Bool { a.kind == .open && isLink(a.url) }

    /// "r2:1" → 2：清单第几行上的按钮；卡片底部、选项里的 nil
    static func row(of key: String) -> Int? {
        guard key.hasPrefix("r") else { return nil }
        return key.dropFirst().split(separator: ":").first.flatMap { Int($0) }
    }

    /// 登记一种地址：parse 认得出（比如 AICardProtocol.dismissID）就交给 run 办，办完调 done。按登记的先后认，先认出的办
    func on<T>(_ parse: @escaping (String) -> T?, _ run: @escaping (T, @escaping Done) -> Void) {
        handlers.append { raw in parse(raw).map { v in { done in run(v, done) } } }
    }

    /// 交给登记的那个去办；谁都不认 → 没办成（这个版本的 TapKite 不认识）
    func perform(_ link: String, _ done: @escaping Done) {
        let t = link.trimmingCharacters(in: .whitespacesAndNewlines)
        for h in handlers { if let run = h(t) { run(done); return } }
        done(.failed("这个版本的 TapKite 不认识这个按钮"))
    }

    /// 点了卡片上 TapKite 自己办的按钮（或它办成以后的「撤销」：action.tapkite == .undoLink，key 是原来那个按钮的）。
    /// 不是这两种返回 false（调用方照常办）。
    /// - 在办的不再交一次，办成了的不再办：连点两次只办一次；结果存在状态里，重新打开以后也一样
    /// - 交出去前标在办（busy 里有这个 key：按钮转圈、不能按）并 changed(nil)；办完按结果改状态、changed(结果)
    /// - 撤销：成了（done / navigated）这件回到没办过的样子；没成，这件照旧，结果下面写「没能撤销：原因」
    /// - sync：这张卡属于哪份对话记录、谁点的。给了就在办完后发 AICardLinks.changed，同一份记录别处显示着的跟上（见 AICardLinkEvent）
    @discardableResult
    static func press(card: AICard, state st: AICardState, key: String, action a: AICardAction,
                      sync: (conversation: String, origin: ObjectIdentifier)? = nil, now: @escaping () -> Date = { Date() },
                      perform: (String, @escaping Done) -> Void, changed: @escaping (AICardLinkOutcome?) -> Void) -> Bool {
        let undo = a.tapkite == .undoLink
        guard undo || isLink(a) else { return false }
        guard !st.busy.contains(key) else { return true }
        let link: String
        if undo {
            guard let m = st.links[key], m.kind != .failed, let u = m.undo else { return true }
            link = u
            st.links[key]?.undoFailed = nil
        } else {
            if let m = st.links[key], m.kind != .failed { return true }
            link = a.url ?? ""
        }
        st.busy.insert(key)
        st.markSeen()
        changed(nil)
        perform(link) { [weak st] outcome in
            // 报过一次就不再收（上层重复调 done 也只算一次）
            guard let st, st.busy.contains(key) else { return }
            st.busy.remove(key)
            if undo { undone(outcome, state: st, key: key) } else { apply(outcome, card: card, state: st, key: key, now: now()) }
            changed(outcome)
            if let s = sync {
                post(AICardLinkEvent(conversation: s.conversation, card: card.id, key: key, outcome: outcome, undo: undo, origin: s.origin))
            }
        }
        return true
    }

    // MARK: 同一份记录几处显示时跟着变

    /// 一处办完 / 撤销了一个 tapkite:// 按钮（userInfo["event"] 是 AICardLinkEvent），在主线程上同步发出
    static let changed = Notification.Name("tapkite.aicard.linkChanged")

    static func post(_ e: AICardLinkEvent) {
        NotificationCenter.default.post(name: changed, object: nil, userInfo: ["event": e])
    }

    /// 听同一份记录别处点的（conversation 每次现取：对话卡片的记录 id 是后来才有的；origin 自己发的不收）。
    /// 返回的令牌交给 NotificationCenter.default.removeObserver
    static func observe(conversation: @escaping () -> String?, origin: AnyObject, _ handler: @escaping (AICardLinkEvent) -> Void) -> NSObjectProtocol {
        let me = ObjectIdentifier(origin)
        return NotificationCenter.default.addObserver(forName: changed, object: nil, queue: nil) { n in
            guard let e = n.userInfo?["event"] as? AICardLinkEvent, e.origin != me, let c = conversation(), c == e.conversation else { return }
            handler(e)
        }
    }

    /// 办完的结果记进状态（press 用；单独拿出来好测）
    static func apply(_ o: AICardLinkOutcome, card c: AICard, state st: AICardState, key: String, now: Date = Date()) {
        switch o {
        case .navigated:
            if st.links[key]?.kind == .failed { st.links[key] = nil }      // 上次没办成的原因不再挂着
        case .failed(let why):
            let t = why.trimmingCharacters(in: .whitespacesAndNewlines)
            st.links[key] = AICardLinkMark(kind: .failed, line: t.isEmpty ? "没办成" : t)
        case .done(let line, let settles, let undo):
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let u = undo?.trimmingCharacters(in: .whitespacesAndNewlines)
            st.links[key] = AICardLinkMark(kind: settles ? .settled : .done, line: t.isEmpty ? "好了" : t, undo: u?.isEmpty == false ? u : nil)
            // 决策卡上卡片级 / 选项里的按钮了结了 = 拍了板：和按了用完它的按钮一样记成用完（对话卡片 0.4 秒后收进「用过的」）。
            // 清单里的一行了结了不算整张用完：别的行还要看，全了结了由 nothingLeft 算
            if settles, row(of: key) == nil, c.isDecision, st.usedAt == nil {
                if let p = optionPair(key) { st.picked = p }
                st.usedAt = now
                st.usedLine = t.isEmpty ? nil : t
            }
        }
    }

    /// 撤销的结果记进状态
    static func undone(_ o: AICardLinkOutcome, state st: AICardState, key: String) {
        switch o {
        case .navigated, .done:
            // 这件当时把决策卡记成用完了的，一起退回去
            if let m = st.links[key], row(of: key) == nil, st.usedAt != nil, st.usedLine == m.line {
                st.usedAt = nil
                st.usedLine = nil
                if optionPair(key) != nil { st.picked = nil }
            }
            st.links[key] = nil
        case .failed(let why):
            let t = why.trimmingCharacters(in: .whitespacesAndNewlines)
            st.links[key]?.undoFailed = "没能撤销：" + (t.isEmpty ? "没成功" : t)
        }
    }

    /// "o1:0" → (1, 0)
    private static func optionPair(_ key: String) -> (option: Int, action: Int)? {
        guard key.hasPrefix("o") else { return nil }
        let p = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }
}

/// 同一份对话记录可能同时在几处显示（汇报的对话卡片开着，设置页里也在看同一份）：一处点了 tapkite:// 按钮、办完了（或撤销了），
/// press 发一条带对话记录 id 的通知（AICardLinks.changed）；显示着同一份记录的别处把同一个结果记进自己那份状态 ——
/// 走同一个 apply / undone，结果一样 —— 当场重画，再照旧各自把状态存回那份记录（对话卡片照它的规矩去抖着存）。
/// 只同步 tapkite:// 按钮的结果：别的按钮要么交回 Agent（只在会话那一处办），要么只是这一处的样子（展开、收起）
struct AICardLinkEvent {
    /// 对话记录 id（History 里那份的 uuidString，对话卡片的 conversationKey）
    var conversation: String
    var card: String
    /// 按钮 key（撤销时是原来那个按钮的）
    var key: String
    var outcome: AICardLinkOutcome
    var undo: Bool
    /// 谁点的：自己发的不用再记一遍
    var origin: ObjectIdentifier

    /// 记进另一处的状态（那一处要是也正好在办同一个按钮，busy 留着，等它自己的结果）
    func apply(to st: AICardState, card c: AICard) {
        if undo { AICardLinks.undone(outcome, state: st, key: key) } else { AICardLinks.apply(outcome, card: c, state: st, key: key) }
    }
}

// MARK: - 一组卡片和它们的状态（不依赖对话卡片外壳和对话记录）

/// 只凭记录画的卡上点了要交回 Agent 的按钮（不是 tapkite://、打开、复制的）：交给上层的请求（见 AICardSet.agentExit）。
/// 生成交回 Agent 的隐藏消息要的都在这里（AICardProtocol.actionMessage(card:key:action:)）
struct AICardAgentRequest {
    /// 对话记录 id（History 里那份的 uuidString）；nil = 这组卡不是从对话记录来的
    var conversation: String?
    var card: AICard
    /// 按钮 key："a<i>" / "o<i>:<j>" / "r<i>:<j>"
    var key: String
    var action: AICardAction
}

/// 一组卡片和它们在 TapKite 这边的状态，凭一份对话记录就能画、能点，不用开对话卡片、不用接回 Agent 会话（设置页里看日报 / 汇报）。
/// 卡片和状态的唯一来源是对话记录：卡片从记录原文里取（另有取「最终生效的那组卡和状态」的函数），状态是记录里那份 cardStates，
/// 点过以后写回同一份（storing(into:rounds:)）。
/// - 画：每张卡一个 AICardView（或整组交给 AICardSetView），view.update(card: set.card(id)!, state: set.state(id)!)；onChange 时再 update
/// - 点，分两类交出去：
///   · TapKite 自己办的（tapkite:// 和它的「撤销」）：press —— 走 AICardLinks 同一个入口，结果记进状态、调 onChange；
///     conversation 设了的话还会发 AICardLinks.changed，同一份记录开着的对话卡片当场跟上，别处点的这里也跟上
///   · 要交回 Agent 的：handOff —— 交给 AICardSet.agentExit（上层：以后在后台接回这份记录原来的会话、把动作发过去）。
///     接了：按钮进「已交给 Agent，在办」（busy，和对话卡片里交回之后一个样子），等记录更新了重画；没人接（这一轮就是这样）：
///     这类按钮画成不能点，卡片底下一句「到对话里继续」（AICardView.sessionless）
///   · 打开、复制：TapKite 本地做，调用方照对话卡片的办法做（AgentCardShell.performOpen / 复制）
/// 对话卡片外壳一轮一轮自己管卡片和状态（记录里的键是「第几轮/卡片 id」），点 tapkite:// 按钮走的是同一个 AICardLinks.press、
/// 同一套 AICardState / AICardStateRecord、同一个 AICardView
final class AICardSet {
    private(set) var cards: [AICard]
    private var states: [String: AICardState] = [:]
    /// 这组卡来自哪份对话记录（History 里那份的 uuidString）：设了就和同一份记录别处的显示同步 tapkite:// 按钮的结果
    let conversation: String?
    /// 状态变了（点了、办完了、撤销了、别处点了跟上、restore 了）：写回记录、重画
    var onChange: (() -> Void)?
    /// tapkite:// 地址交给谁办（默认 AICardLinks.shared，和对话卡片同一个入口；测试换成假的）
    var perform: (String, @escaping AICardLinks.Done) -> Void = { AICardLinks.shared.perform($0, $1) }
    /// 要交回 Agent 的按钮交给谁：返回接没接。nil = 没人接（这一轮）：这类按钮不能点、写「到对话里继续」。
    /// 以后由上层设成「后台接回这份记录的会话、发 actionMessage」，对话以圆点待在右上角
    static var agentExit: ((AICardAgentRequest) -> Bool)?

    /// 这一组自己的出口（设置里的日报页：交给 RecordConversations.driver，要带上发起处在屏幕上的位置，没接时把原因写在那张卡下面）。
    /// 设了就不用 AICardSet.agentExit。available 每次画、每次点都现问：driver 是弱引用，可能后来才设上，也可能没了
    struct Exit {
        var available: () -> Bool
        /// 交出去。nil = 接了；否则是没接的原因（一句能给用户看的话）
        var send: (AICardAgentRequest) -> String?
    }
    var exit: Exit?
    /// 这一组现在有没有人接要交回 Agent 的按钮（视图按它把这类按钮画成能点 / 灰的）
    var handOffAvailable: Bool { exit.map { $0.available() } ?? Self.canHandOff }

    private var observer: NSObjectProtocol?
    /// 交给 Agent 了、还在办的按钮（卡片 id → key）：记录更新了（replace）就不再算在办
    private var handedOff: [String: Set<String>] = [:]
    /// 交出去没接的（卡片 id → key）：原因借 failed 画在那张卡下面（按钮变琥珀「重试」），但不写回记录 ——
    /// 「这份对话正在办上一件事」只是这一刻的情况，记进记录，下次在右上角重新打开时还挂着就不对了
    private var refused: [String: String] = [:]

    init(cards: [AICard], records: [String: AICardStateRecord] = [:], conversation: String? = nil) {
        self.cards = cards
        self.conversation = conversation
        for c in cards { states[c.id] = AICardState() }
        apply(records)
        if conversation != nil {
            observer = AICardLinks.observe(conversation: { [weak self] in self?.conversation }, origin: self) { [weak self] e in self?.receive(e) }
        }
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    func card(_ id: String) -> AICard? { cards.first { $0.id == id } }
    func state(_ id: String) -> AICardState? { states[id] }

    /// 换成新的一组卡和状态（这份记录更新了，比如交出去的那一轮做完了：按记录重画）：同 id 的状态对象留着（视图不用重建），
    /// 记下来的那些按 records 重新放；交给 Agent 的按钮不再算在办（结果在记录里了），正在办的 tapkite:// 按钮等它自己的结果
    func replace(cards new: [AICard], records: [String: AICardStateRecord]) {
        var next: [String: AICardState] = [:]
        for c in new {
            let st = states[c.id] ?? AICardState()
            AICardStateRecord(AICardState()).apply(to: st)
            st.busy.subtract(handedOff[c.id] ?? [])
            next[c.id] = st
        }
        handedOff.removeAll()
        refused.removeAll()
        cards = new
        states = next
        apply(records)
        onChange?()
    }

    /// 存下来的样子：卡片 id → 记录（什么都没做过的不记）
    var records: [String: AICardStateRecord] {
        var out: [String: AICardStateRecord] = [:]
        for c in cards {
            guard states[c.id] != nil else { continue }
            let r = record(c.id)
            if !r.isEmpty { out[c.id] = r }
        }
        return out
    }

    /// 一张卡要存下的样子：交出去没接的原因不存（见 refused）
    private func record(_ id: String) -> AICardStateRecord {
        var r = AICardStateRecord(states[id] ?? AICardState())
        if let k = refused[id], r.failedKey == k { r.failed = nil; r.failedKey = nil }
        return r
    }

    /// 写回对话记录的卡片状态（键「第几轮/卡片 id」）。rounds：每张卡在记录里是第几轮的（取出这组卡时知道）；不知道的卡不写
    func storing(into stored: [String: AICardStateRecord], rounds: [String: Int]) -> [String: AICardStateRecord] {
        var out = stored
        for c in cards {
            guard states[c.id] != nil, let r = rounds[c.id] else { continue }
            out = AICardStateRecord.storing(record(c.id), card: c.id, round: r, into: out)
        }
        return out
    }

    private func apply(_ records: [String: AICardStateRecord]) {
        for (id, r) in records { if let st = states[id] { r.apply(to: st) } }
    }

    /// 同一份记录别处点了 tapkite:// 按钮：同一个结果记进这里
    private func receive(_ e: AICardLinkEvent) {
        guard let c = card(e.card), let st = states[e.card] else { return }
        e.apply(to: st, card: c)
        onChange?()
    }

    /// TapKite 自己办的按钮（tapkite:// 和它的撤销）：在这里办（结果记进状态、调 onChange）返回 true；别的返回 false
    @discardableResult
    func press(_ id: String, key: String, action a: AICardAction) -> Bool {
        guard let c = card(id), let st = states[id] else { return false }
        let sync = conversation.map { (conversation: $0, origin: ObjectIdentifier(self)) }
        return AICardLinks.press(card: c, state: st, key: key, action: a, sync: sync, perform: perform) { [weak self] _ in self?.onChange?() }
    }

    /// 这个按钮要交回 Agent（不是 tapkite://、打开、复制）
    static func needsAgent(_ a: AICardAction) -> Bool { a.tapkite != .undoLink && a.kind != .open && a.kind != .copy }

    /// 只是去看、去拿的按钮：打开网址 / 文件 / 目录 / 应用、复制，和 tapkite:// 里纯导航的那几种（看对话、日报 / 周报、事项、记忆）。
    /// 它们什么都不改、按几次都一样，所以这张卡别的按钮在办（转圈）时照样能按；
    /// tapkite:// 里会办事的（接着办、不用了、停用任务……）和撤销不算，照旧等着
    static func looksOnly(_ a: AICardAction) -> Bool {
        if a.tapkite == .undoLink { return false }
        if a.kind == .copy { return true }
        guard a.kind == .open else { return false }
        guard AICardLinks.isLink(a) else { return true }
        return AICardProtocol.conversationID(fromLink: a.url) != nil || AICardProtocol.reportLink(fromLink: a.url) != nil
            || AICardProtocol.matterID(fromLink: a.url) != nil || AICardProtocol.memoryKey(fromLink: a.url) != nil
    }

    /// 有没有人接要交回 Agent 的按钮（没人接时视图把这类按钮画成不能点）
    static var canHandOff: Bool { agentExit != nil }

    /// 要交回 Agent 的按钮：交给这一组的 exit（没设就是 agentExit）。接了 → 这个按钮在办（busy），onChange；
    /// 没人接 → false，什么都不变；exit 说了不接的原因 → false，原因画在那张卡下面（那个按钮变琥珀「重试」），onChange
    @discardableResult
    func handOff(_ id: String, key: String, action a: AICardAction) -> Bool {
        guard Self.needsAgent(a), let c = card(id), let st = states[id], !st.busy.contains(key) else { return false }
        let req = AICardAgentRequest(conversation: conversation, card: c, key: key, action: a)
        if let e = exit {
            guard e.available() else { return false }
            if let why = e.send(req) {
                st.failed = why
                st.failedKey = key
                refused[id] = key
                onChange?()
                return false
            }
        } else {
            guard let x = Self.agentExit, x(req) else { return false }
        }
        if refused[id] != nil {
            refused[id] = nil
            st.failed = nil
            st.failedKey = nil
        }
        st.busy.insert(key)
        handedOff[id, default: []].insert(key)
        st.markSeen()
        onChange?()
        return true
    }
}

extension AICardStateRecord {
    /// 写回对话记录里的卡片状态（键「第几轮/卡片 id」，和对话卡片存的是同一份）：只凭记录画的那组卡（AICardSet）点过以后用。
    /// 这张卡记在第 round 轮（取出那组卡时知道是哪一轮的）。带到下一轮的卡每轮各记一份、本来是同一个状态：
    /// 和第 round 轮记得一样的那几份一起改，重新打开对话时不会有的轮新、有的轮旧。rec 什么都没记（isEmpty）就去掉
    static func storing(_ rec: AICardStateRecord, card id: String, round: Int, into states: [String: AICardStateRecord]) -> [String: AICardStateRecord] {
        var out = states
        let key = "\(round)/\(id)"
        let value: AICardStateRecord? = rec.isEmpty ? nil : rec
        if let old = states[key] {
            for (k, v) in states where k != key && v == old {
                let parts = k.split(separator: "/", maxSplits: 1)
                if parts.count == 2, String(parts[1]) == id { out[k] = value }
            }
        }
        out[key] = value
        return out
    }
}
