// AICardViewRules.swift — 卡片此刻显示什么、能不能点：只看卡片和状态，不碰界面（AICardView 照这里给的结果画）
//
// - AICardViewRules.button / cancelled / row：按钮写什么字、什么样子、能不能按；清单一行剩哪些按钮、下面几行小字
// - note / waits / canIgnore / pending / linkFailures / retryNote / failure…：标题旁的灰字、琥珀催不催、顶上那条、下面的小字
// - AIUsedItem：「用过的」里一行写什么
import Foundation

/// 按钮的样子：主按钮白底黑字 / 普通灰底 / 只有字；做完 ✓、失败琥珀「重试」、交出去了在办（蓝的 ↗：「已交给 Agent」）
enum AICardButtonLook { case primary, normal, tertiary, done, failed, handed }

/// 一个按钮此刻怎么画
struct AICardButtonFace: Equatable {
    var look: AICardButtonLook
    /// 现在显示的字（执行中 / 做完 / 重试）
    var shown: String
    /// 转圈
    var busy: Bool
    var enabled: Bool
    var dim: Bool
    var toolTip: String?
}

/// 清单 / 对象卡的一行此刻怎么画
struct AICardRowFace {
    struct Button: Equatable { var key: String; var action: AICardAction; var face: AICardButtonFace }
    /// 标题下面的一行小字：办成了的结果（mark 带着撤销地址时后面跟「撤销」）、没办成的原因
    struct Note: Equatable {
        var text: String
        var failed: Bool
        /// 能撤销的：原来那个按钮的 key 和办成的结果
        var undo: Undo?
        struct Undo: Equatable { var key: String; var mark: AICardLinkMark; var busy: Bool }
    }
    /// 了结了（点了「不用了」这类）：图标、标题、小字变淡，标题划掉
    var settled: Bool
    var buttons: [Button] = []
    var notes: [Note] = []
}

enum AICardViewRules {
    /// 卡片现在是怎么摆着的（和卡片、状态无关的那几样）
    struct Stage {
        /// 用过的点开看、翻到以前的一版：只能看
        var readOnly = false
        /// 最近按的那个按钮
        var lastFired: String?
        /// 只凭对话记录画、没接着 Agent 会话；canHandOff = 要交回 Agent 的按钮有人接
        var sessionless = false
        var canHandOff = false
    }

    // MARK: 按钮

    /// 失败的是哪个按钮：最近按的那个；不知道就当底部的主按钮
    static func failedKey(_ c: AICard, _ s: AICardState, lastFired: String?) -> String? {
        guard s.failed != nil else { return nil }
        if let k = s.failedKey ?? lastFired ?? s.busy.sorted().first { return k }
        return c.actions.firstIndex { $0.style == .primary }.map { "a\($0)" }
    }

    /// quiet：了结了的那一行里剩下的按钮（接着办）照样能按，但画成只有字的那种（和原来的「不用了」一样），不比变淡的那一行还亮
    static func button(_ key: String, _ a: AICardAction, _ c: AICard, _ s: AICardState, _ stage: Stage, quiet: Bool = false) -> AICardButtonFace {
        let ro = stage.readOnly     // 用过的点开看、翻到以前的一版：只能看
        let isBusy = s.busy.contains(key)
        let isDone = s.done.contains(key)
        let isFailed = failedKey(c, s, lastFired: stage.lastFired) == key
        let isMissing = s.missing.contains(key)
        // TapKite 自己办的（tapkite://）办成了：按钮换成结果那句（✓ 已停用），不能再按 —— 再按就办两次了
        let link = s.links[key].flatMap { $0.kind == .failed ? nil : $0 }
        // 只凭记录画、要交回 Agent 的没人接：灰的、不能按（卡片底下写「到对话里继续」）
        let offline = stage.sessionless && !stage.canHandOff && AICardSet.needsAgent(a)
        let look: AICardButtonLook
        let shown: String
        if isMissing {
            look = a.style == .primary ? .primary : a.style == .tertiary ? .tertiary : .normal
            shown = "找不到了"
        } else if isFailed {
            look = .failed
            shown = "重试"
        } else if isBusy {
            look = a.style == .primary ? .primary : a.style == .tertiary ? .tertiary : .normal
            shown = a.busy ?? "处理中…"
        } else if let link {
            // 「接着办」交出去了：那份对话在右上角接着办，画成在办的样子（蓝的 ↗），不是办完的 ✓、也不是取消
            look = link.kind == .done && AICardProtocol.resumeID(fromLink: a.url) != nil ? .handed : .done
            shown = link.line
        } else if isDone {
            look = .done
            shown = a.done ?? "好了"
        } else {
            look = quiet || a.style == .tertiary ? .tertiary : a.style == .primary ? .primary : .normal
            shown = a.title
        }
        let repeatable = (a.kind == .open && link == nil) || a.kind == .copy
        // 清单里每行的按钮各办各的：别的行在办不挡这一行；卡片级的按钮在办时整张卡都等着。
        // 只是去看、去拿的（打开目录 / 网址、复制、看对话）不改任何东西，别的按钮在办时照样能按——以前一起被禁掉，点了没反应
        let cardBusy = s.busy.contains { !$0.hasPrefix("r") }
        let free = AICardSet.looksOnly(a) ? !isBusy : key.hasPrefix("r") ? !cardBusy && !isBusy : s.busy.isEmpty
        let spent = link != nil || (isDone && !repeatable)
        return AICardButtonFace(look: look, shown: shown, busy: isBusy && !isFailed,
                                enabled: !ro && !isMissing && !offline && (isFailed || (free && !spent)),
                                dim: ro || isMissing || offline,
                                toolTip: offline ? "到对话里继续" : nil)
    }

    /// 「不用了」办成了：这几个按钮里有一个 tapkite://dismiss/ 的、而且了结了这件（「再跑一次」「停用」这类也了结，但不是取消，不算）
    static func dismissed(_ actions: [(key: String, action: AICardAction)], _ s: AICardState) -> Bool {
        actions.contains { s.links[$0.key]?.kind == .settled && AICardProtocol.dismissID(fromLink: $0.action.url) != nil }
    }

    /// 取消了的卡 / 行里别的按钮：只剩字、灰掉、不能按（接着办、去拍板都是，不再是白底的主按钮）；只有字的导航（不起眼的「打开对话」）
    /// 照旧能点、本来就淡；了结这件的那个按钮换成了结果那句（旁边的「撤销」另画，照旧能按）
    static func cancelled(_ key: String, _ a: AICardAction, _ c: AICard, _ s: AICardState, _ stage: Stage) -> AICardButtonFace {
        if let m = s.links[key], m.kind != .failed { return button(key, a, c, s, stage) }
        if a.kind == .open && a.style == .tertiary { return button(key, a, c, s, stage, quiet: true) }
        var b = button(key, a, c, s, stage, quiet: true)
        b.enabled = false
        b.dim = true
        b.toolTip = "已经点了「不用了」；要接着办先点「撤销」"
        return b
    }

    /// 卡片底部的按钮 TapKite 自己办成了、能撤销：后面跟一个「撤销」（和插入草稿以后旁边的「撤销」一个样子；卡片已经用完的不给）
    static func undo(_ key: String, _ s: AICardState, readOnly ro: Bool) -> AICardLinkMark? {
        guard let m = s.links[key], m.kind != .failed, m.undo != nil, !ro, s.usedAt == nil else { return nil }
        return m
    }

    /// 清单 / 对象卡的一行按状态怎么画：TapKite 自己办成的按钮从右边拿掉、换成行里的一句结果（能撤销的后面跟「撤销」），
    /// 了结了的那一行变淡、标题划掉；没办成的按钮照旧，行里写原因。别的按钮（接着办）照常
    static func row(_ i: Int, _ r: AICardRow, _ c: AICard, _ s: AICardState, _ stage: Stage) -> AICardRowFace {
        let ro = stage.readOnly
        let dismissedRow = dismissed(r.actions.enumerated().map { ("r\(i):\($0.offset)", $0.element) }, s)
        var out = AICardRowFace(settled: s.rowSettled(i))
        for (j, a) in r.actions.enumerated() {
            let key = "r\(i):\(j)"
            if let m = s.links[key], m.kind != .failed {
                let undo = m.undo != nil && !ro ? AICardRowFace.Note.Undo(key: key, mark: m, busy: s.busy.contains(key)) : nil
                out.notes.append(.init(text: m.line, failed: false, undo: undo))
                if let f = m.undoFailed { out.notes.append(.init(text: f, failed: true)) }
                continue
            }
            out.buttons.append(.init(key: key, action: a, face: dismissedRow ? cancelled(key, a, c, s, stage) : button(key, a, c, s, stage, quiet: out.settled)))
            if let m = s.links[key], m.kind == .failed { out.notes.append(.init(text: m.line, failed: true)) }
        }
        return out
    }

    // MARK: 标题那行

    /// 草稿卡现在是第几种语气（没有可选的 nil）
    static func toneIndex(_ c: AICard, _ s: AICardState) -> Int? {
        c.tones.indices.contains(s.tone ?? c.defaultTone) ? (s.tone ?? c.defaultTone) : nil
    }

    /// 标题右边的灰字。canvasNote：画布自检的进度（没有画布、在看以前的一版时 nil）
    static func note(_ c: AICard, _ s: AICardState, canvasNote: String?, previousRound: Bool) -> String? {
        var note = c.note
        if c.type == .draft, let t = toneIndex(c, s), !c.tones[t].name.isEmpty { note = "语气：" + c.tones[t].name }
        if c.type == .choice, s.picked != nil { note = c.doneNote ?? "已执行" }
        if c.type == .view, let n = canvasNote { note = n }
        // 你没按按钮、直接在对话里说了：卡还在，但不再催你（等 Agent 更新）
        if s.talked, !s.isDecided, !s.stale { note = "已在对话里说了" }
        if previousRound { note = "上一轮" + (note.map { $0.isEmpty ? "" : " · " + $0 } ?? "") }
        return note
    }

    /// 确认卡还等你拍板：琥珀描边。只凭记录画、交回 Agent 没人接：这里拍不了板，不用琥珀催（底下写「到对话里继续」）
    static func waits(_ c: AICard, _ s: AICardState, _ stage: Stage) -> Bool {
        c.type == .confirm && !stage.readOnly && !s.isDecided && s.busy.isEmpty && !s.stale && !s.talked && !(stage.sessionless && !stage.canHandOff)
    }

    /// 标题那行的「忽略」/ 关掉画不画
    static func canIgnore(_ s: AICardState, ignorable: Bool, readOnly ro: Bool) -> Bool {
        ignorable && !ro && s.busy.isEmpty && !s.stale && s.deckPending == nil
    }

    /// 顶上那条：撤回 →「这张撤回了：原因 · 收起」；新版 →「有更新：第一处新值（等 N 处）· 换上」
    static func pending(_ s: AICardState) -> (text: String, action: String)? {
        if let why = s.pendingDrop {
            return ("这张撤回了：" + why, "收起")
        } else if s.pendingCard != nil {
            let first = s.pendingChanges.first?.new ?? "内容变了"
            return ("有更新：" + first + (s.pendingChanges.count > 1 ? " 等 \(s.pendingChanges.count) 处" : ""), "换上")
        }
        return nil
    }

    // MARK: 按钮下面的几行小字

    /// TapKite 自己办的按钮（卡片底部、选项里的）没办成 / 撤销没成的原因；清单里那几行的写在行里
    static func linkFailures(_ s: AICardState) -> [String] {
        s.links.filter { AICardLinks.row(of: $0.key) == nil }.sorted { $0.key < $1.key }.compactMap { _, m -> String? in
            m.kind == .failed ? m.line : m.undoFailed
        }
    }

    /// 只凭记录画、要交回 Agent 的按钮没人接：那几个按钮是灰的，底下说一句去哪接着办
    static func needsConversation(_ c: AICard, _ s: AICardState, _ stage: Stage) -> Bool {
        stage.sessionless && !stage.canHandOff && !stage.readOnly && !s.stale
            && (c.actions + c.options.flatMap(\.actions) + c.rows.flatMap(\.actions)).contains(where: AICardSet.needsAgent)
    }

    /// 交回 Agent 的没回报 / 没成功、正等着自动重试，或者 Agent 报了进展（「还在做：…」）：按钮照样转圈，下面一行小字。
    /// 只读的原卡（「处理过」里点开看的）还在办时也写：那一行上写着新的进展，卡上不能还停在交出去那一刻
    static func retryNote(_ s: AICardState, readOnly ro: Bool) -> String? {
        guard let note = s.retryNote, !note.isEmpty, s.failed == nil, !s.stale, !ro || !s.busy.isEmpty else { return nil }
        return note
    }

    /// 失败的原因（按钮那行变琥珀「重试」，下面一行写为什么）
    static func failure(_ s: AICardState) -> String? {
        guard let why = s.failed, !why.isEmpty, !s.stale else { return nil }
        return s.retried > 0 ? why + " · 自动重试了 \(s.retried) 次" : why
    }

    /// 拍过板的选项卡不画按钮：没办成（停下了、没回报）时琥珀的「重试」没处放，只剩一行原因、什么都按不了 → 在原因下面补上那个按钮
    static func retryAfterPick(_ c: AICard, _ s: AICardState, _ stage: Stage) -> (key: String, action: AICardAction)? {
        guard c.type == .choice, s.picked != nil, !stage.readOnly, let k = failedKey(c, s, lastFired: stage.lastFired), let a = c.action(for: k) else { return nil }
        return (k, a)
    }

    /// 选项卡展开着哪个（-1 = 都收起）：你点过的，没点过就推荐的那个
    static func openOption(_ c: AICard, _ s: AICardState) -> Int {
        s.selected ?? c.options.firstIndex { $0.recommended } ?? 0
    }
}

// MARK: - 用过的

/// 「用过的」里的一行
struct AIUsedItem: Equatable {
    var id: String
    var title: String
    /// 用完那一行字（「约了 周四 11/27 15:00」）；没有就写「用过了」
    var line: String?
    /// 撤回原因：有 = 撤回了（不能点开）
    var dropped: String?
    var stale = false
    /// 你点了「忽略」的决策卡（行首不是绿 ✓，是灰的 –；照样能点开看）
    var ignored = false
    /// 这件事结束了（行首是灰的 ✓、标题变淡；照样能点开看原卡）
    var ended = false

    init(id: String, title: String, line: String? = nil, dropped: String? = nil, stale: Bool = false, ignored: Bool = false, ended: Bool = false) {
        self.ended = ended
        self.id = id
        self.title = title
        self.line = line
        self.dropped = dropped
        self.stale = stale
        self.ignored = ignored
    }

    /// 从卡片和状态取：那一行字 = usedLine，没有就用按过的按钮的 done
    init(card: AICard, state: AICardState) {
        var line = state.usedLine
        if line == nil, let p = state.picked, card.options.indices.contains(p.option),
           card.options[p.option].actions.indices.contains(p.action) {
            let a = card.options[p.option].actions[p.action]
            line = a.done ?? a.title
        }
        if line == nil, let k = state.done.sorted().first, let a = card.action(for: k) { line = a.done ?? a.title }
        // 已过时：被更正卡顶掉的写「后来有更正」（前面带上当时做了什么）；拍过板以后又撤回的写撤回原因
        if state.stale { line = state.staleNote ?? ((line.map { $0 + " · " } ?? "") + "后来有更正") }
        if state.ignored && !state.stale { line = card.isDecision ? "忽略了" : "关掉了" }
        if state.ended && !state.stale { line = "已结束" + (state.usedLine.map { $0.isEmpty || $0 == "已结束" ? "" : " · " + $0 } ?? "") }
        self.init(id: card.id, title: card.title, line: line, dropped: state.dropped, stale: state.stale, ignored: state.ignored, ended: state.ended)
    }
}
