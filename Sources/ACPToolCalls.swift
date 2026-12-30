// ACPToolCalls.swift — 一轮里的工具调用：合并边写边报的更新，认出被插话打断、作废了的。纯规则，不记日志、不发事件
import Foundation

/// Claude Code 的工具调用是边写边报的：开头只报个工具名（命令、要写的内容还在一个字一个字地写，写完一个字段补报一次已经写完的那几个），
/// 整条写完才补报完整的输入、交去执行。插话会打断 Claude 正在写的东西：写到一半的那条就此作废、不会执行，
/// 可适配器要等整轮结束才把它报成失败 —— 这期间卡片上那一行一直转圈，结束时又成了一个红叉。
/// 这里记每条调用写完了没有，认出被插话打断、作废了的。只用于 Claude Code（适配器 claude-agent-acp 的报法，见 complete）
struct ToolDrafts {
    /// 一次工具调用的更新怎么处理
    enum Disposition: Equatable {
        /// 照常合并、显示
        case show
        /// 这条没写完就被收掉了（整轮结束 / 停下时适配器补报的失败）：没执行过，从过程里拿掉
        case drop
        /// 已经拿掉的那条又来了收尾的失败：不用管
        case ignore
        /// 已经拿掉的那条又有了进展：判断错了、它其实写完了在跑，放回来
        case revive
    }

    private struct Draft {
        /// 第一次出现时的序号（和插话的序号比先后）
        let seq: Int
        /// 子 Agent 里的调用：和这一层正在写什么无关
        let nested: Bool
    }

    /// 还没写完的调用
    private var writing: [String: Draft] = [:]
    private var seen: Set<String> = []
    private(set) var dropped: Set<String> = []
    private var seq = 0
    /// 最近一次插话送出时的序号（0 = 这一轮还没插过话）
    private var steerSeq = 0

    /// Claude 还在写这条（输入没写完）
    func isWriting(_ id: String) -> Bool { writing[id] != nil }

    /// 插话送出去了：这一刻还在写的调用，等 Claude 接着往下时就知道写不完了
    mutating func steered() {
        seq += 1
        steerSeq = seq
    }

    /// Claude 写出了新的文字 / 思考（不是被插话打断的那段话剩下的片段）：返回认定作废的调用
    mutating func movedOn(_ u: [String: Any]) -> [String] {
        Self.nested(u) ? [] : abandon()
    }

    /// 一次 tool_call / tool_call_update，或者权限请求里带的调用（permission）。
    /// 返回因为这条（新的一条调用开始了）认定作废的那几条，和这条本身怎么处理
    mutating func update(_ u: [String: Any], permission: Bool = false) -> (abandoned: [String], this: Disposition) {
        guard let id = u["toolCallId"].map({ "\($0)" }) else { return ([], .show) }
        let status = u["status"] as? String
        let closing = status == "failed" || status == "cancelled"
        let nested = Self.nested(u)
        if dropped.contains(id) {
            if closing { return ([], .ignore) }
            dropped.remove(id)
            if !Self.complete(u, permission: permission) {
                seq += 1
                writing[id] = Draft(seq: seq, nested: nested)
            }
            return ([], .revive)
        }
        if seen.insert(id).inserted {
            seq += 1
            // 新的一条调用开始了：前一条在这之前一定已经写完（Claude Code 一条写完就报完整的、交去执行，再写下一条），
            // 还没写完的就是被插话打断、放下了的
            let abandoned = nested ? [] : abandon()
            if !closing, !Self.complete(u, permission: permission) { writing[id] = Draft(seq: seq, nested: nested) }
            return (abandoned, .show)
        }
        guard writing[id] != nil else { return ([], .show) }
        if closing {
            // 没写完就收掉了：适配器在一轮结束 / 停下时补报的「这条没执行」
            writing[id] = nil
            dropped.insert(id)
            return ([], .drop)
        }
        if Self.complete(u, permission: permission) { writing[id] = nil }
        return ([], .show)
    }

    /// 插话前就在写、到现在还没写完的（这一层的）：作废
    private mutating func abandon() -> [String] {
        guard steerSeq > 0 else { return [] }
        let ids = writing.filter { !$0.value.nested && $0.value.seq < steerSeq }.map(\.key).sorted()
        for id in ids {
            writing[id] = nil
            dropped.insert(id)
        }
        return ids
    }

    /// 这次更新说明输入写完了：开始跑了 / 有结果了；第一次报就带着完整输入（权限请求先报的、回放）；
    /// 完整的那次补报（带 content；写到一半时补报的只有写完的几个字段，不带 content）；来问权限了（交去执行以后才会问）
    static func complete(_ u: [String: Any], permission: Bool) -> Bool {
        if permission { return true }
        if let s = u["status"] as? String, s == "in_progress" || s == "completed" { return true }
        switch u["sessionUpdate"] as? String {
        case "tool_call": return !((u["rawInput"] as? [String: Any]) ?? [:]).isEmpty
        case "tool_call_update": return u["content"] != nil
        default: return false
        }
    }

    /// 子 Agent 里的（_meta.claudeCode.parentToolUseId）
    static func nested(_ u: [String: Any]) -> Bool { parent(u) != nil }

    /// 子 Agent 里的：发起那个子 Agent 的那次调用的 id（_meta.claudeCode.parentToolUseId）；主 Agent 自己的 = nil
    static func parent(_ u: [String: Any]) -> String? {
        guard let p = ((u["_meta"] as? [String: Any])?["claudeCode"] as? [String: Any])?["parentToolUseId"], !(p is NSNull) else { return nil }
        let s = "\(p)"
        return s.isEmpty ? nil : s
    }
}

/// 一轮里的工具调用。更新进来，返回要告诉用户的变化；记日志、发事件由会话做
struct ACPToolCalls {
    struct State {
        var rawTitle = ""
        var title = ""
        var kind: AgentToolKind = .other
        var kindKnown = false
        var status = "pending"
        var input: [String: Any]?
        var detail: String?
        var images: [AgentToolImage] = []
        var dreamTargets: ACPDreamTargets? = nil
        /// 子 Agent 里的调用：发起它的那次调用的 id（适配器后来的更新有时不再带，记下第一次带的）
        var parent: String?
    }

    /// 过程里要补记的变化（按先后）
    enum Change: Equatable {
        /// 作废的调用：从过程里拿掉（卡片上删掉那一行、不算一步）
        case dropped(id: String, title: String, why: String)
        /// 拿掉的那条又有了进展：放回来
        case revived(title: String)
    }

    private(set) var items: [String: State] = [:]
    private(set) var count = 0
    /// Claude Code：哪条调用还没写完、哪条被插话打断作废了（见 ToolDrafts）
    private var drafts = ToolDrafts()
    /// 作废、从过程里拿掉了的调用：万一判断错了、它其实在跑，放回来时接着用
    private var droppedItems: [String: State] = [:]
    /// TapKite 自己的工具（画布预检）的调用 id：过程里只记成一行「先自己看一眼画布」
    private var own: Set<String> = []

    /// 工具调用边写边报、插话会打断写到一半的那条（Claude Code 的适配器）
    let tracksDrafts: Bool
    let unattended: Bool
    let text: ACPToolText
    let fileExists: (String) -> Bool
    let ownTitle: (String, [String: Any]?) -> String?

    init(tracksDrafts: Bool, unattended: Bool, text: ACPToolText,
         fileExists: @escaping (String) -> Bool, ownTitle: @escaping (String, [String: Any]?) -> String?) {
        self.tracksDrafts = tracksDrafts; self.unattended = unattended; self.text = text
        self.fileExists = fileExists; self.ownTitle = ownTitle
    }

    /// 还有没跑完的
    var anyRunning: Bool { items.values.contains { $0.status == "pending" || $0.status == "in_progress" } }

    /// 新的一轮：从头记
    mutating func startOver() {
        items.removeAll(); own.removeAll(); count = 0
        drafts = ToolDrafts(); droppedItems.removeAll()
    }

    /// 插话送出去了
    mutating func steered() { if tracksDrafts { drafts.steered() } }

    /// 这条是 TapKite 自己的画布预检（权限先问到的时候，还没见过这次调用）
    mutating func markOwn(_ id: String) { own.insert(id) }

    /// 一次 tool_call / tool_call_update（或权限请求里的 toolCall，permission）：Claude Code 先看有没有被插话打断、作废了的，
    /// 再合并；返回要发出的变化和事件。splitsText = 主 Agent 的两段文字之间隔了这次工具调用
    mutating func update(_ u: [String: Any], permission: Bool = false) -> (changes: [Change], event: AgentEvent?, splitsText: Bool) {
        guard tracksDrafts, let id = u["toolCallId"].map({ "\($0)" }) else {
            let r = upsert(u)
            return ([], r.event, r.splitsText)
        }
        let r = drafts.update(u, permission: permission)
        var changes = r.abandoned.compactMap { drop($0, why: "插话时还没写完，Claude 放下了，没执行") }
        switch r.this {
        case .show:
            break
        case .drop:
            if let c = drop(id, why: "没写完这一轮就收了，没执行") { changes.append(c) }
            return (changes, nil, false)
        case .ignore:
            return (changes, nil, false)
        case .revive:
            if let st = droppedItems.removeValue(forKey: id) {
                items[id] = st
                count += 1
                changes.append(.revived(title: st.title))
            }
        }
        let merged = upsert(u)
        return (changes, merged.event, merged.splitsText)
    }

    /// Claude 写出了新的文字 / 思考：插话前写到一半的调用不会再写完了
    mutating func movedOn(_ u: [String: Any]) -> [Change] {
        guard tracksDrafts else { return [] }
        return drafts.movedOn(u).compactMap { drop($0, why: "插话时还没写完，Claude 放下了，没执行") }
    }

    private mutating func drop(_ id: String, why: String) -> Change? {
        guard let st = items.removeValue(forKey: id) else { return nil }
        droppedItems[id] = st
        count -= 1
        return .dropped(id: id, title: st.title, why: why)
    }

    /// 合并一次 tool_call / tool_call_update（或权限请求里的 toolCall），返回要发出的事件
    private mutating func upsert(_ u: [String: Any]) -> (event: AgentEvent?, splitsText: Bool) {
        guard let id = u["toolCallId"].map({ "\($0)" }) else { return (nil, false) }
        // TapKite 自己的画布预检：过程里只记一行「先自己看一眼画布」（不当成命令显示），照样算一次工具调用（之前的话归过程）
        if !unattended, own.contains(id) || ACPToolText.isCanvasPreview(u) {
            if own.insert(id).inserted { count += 1 }
            var st = items[id] ?? State()
            if let s = u["status"] as? String { st.status = s }
            if st.parent == nil { st.parent = ToolDrafts.parent(u) }
            st.kind = .think
            // 还没完成 = Agent 还在一个字一个字地写画布（html 长的要一两分钟），TapKite 这边真正检查不到 1 秒：
            // 这段时间写「正在写画布…」，不然看着像是「看一眼」卡住了
            st.title = st.status == "completed" || st.status == "failed" ? "先自己看一眼画布" : "正在写画布…（内容多会久一点）"
            // 展开看：自检报告（【画布自检】通过 / 有 N 个问题…），不带 html 和截图
            if let d = text.outputText(u["content"]) { st.detail = d }
            items[id] = st
            return (.toolCall(id: id, title: st.title, kind: .think, status: st.status, detail: st.detail, images: [], parent: st.parent), st.parent == nil)
        }
        var st = items[id] ?? State()
        if unattended {
            if st.dreamTargets == nil { st.dreamTargets = ACPDreamTargets() }
            st.dreamTargets?.collect(u)
        }
        // 只有新开始的工具调用才算「两段文字之间隔了工具」。早先那个工具晚到的更新（放到后台的命令跑完了、输出补进来）
        // 可能正好落在一句话、一个卡片块写到一半的时候，不能因此在中间插空行
        let isNewTool = items[id] == nil
        if items[id] == nil { count += 1 }
        if st.parent == nil { st.parent = ToolDrafts.parent(u) }
        if let k = u["kind"] as? String { st.kind = ACPToolText.mapKind(k); st.kindKnown = true }
        if let t = u["title"] as? String, !t.isEmpty { st.rawTitle = t }
        if let i = u["rawInput"] as? [String: Any], !i.isEmpty { st.input = i }
        if let s = u["status"] as? String { st.status = s }
        if !st.kindKnown || st.kind == .other, let guess = ACPToolText.guessKind(input: st.input, title: st.rawTitle) { st.kind = guess }
        // Claude 的 ToolSearch（按需加载工具，query 形如 "select:WebSearch,WebFetch"）只是内部准备，归为「思考」
        if st.rawTitle == "ToolSearch" || ((st.input?["query"] as? String)?.hasPrefix("select:") ?? false) { st.kind = .think }
        // 带搜索词、不带网址的一律算「搜索」（Claude 把 WebSearch 标成 fetch）
        else if st.input?["query"] != nil, st.input?["url"] == nil, st.kind == .fetch { st.kind = .search }
        let locations = (u["locations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        st.title = text.title(kind: st.kind, raw: st.rawTitle, input: st.input, locations: locations,
                              writing: tracksDrafts && drafts.isWriting(id), ownTitle: ownTitle)
        if let d = text.outputText(u["content"]) { st.detail = d }
        else if st.detail == nil { st.detail = text.inputDetail(st.input) }
        let seen = ACPToolText.outputImages(u["content"])
        if !seen.isEmpty { st.images = seen }
        else if st.images.isEmpty, st.kind == .read, let p = ACPToolText.imageFile(input: st.input, locations: locations), fileExists(p) { st.images = [.file(p)] }
        items[id] = st
        // 子 Agent 里开始的调用不算「主 Agent 两段文字之间隔了工具」（发起子 Agent 的那次调用已经算过）
        return (.toolCall(id: id, title: st.title, kind: st.kind, status: st.status, detail: st.detail, images: st.images, parent: st.parent),
                isNewTool && st.parent == nil)
    }

    /// 权限请求给用户看的那句详情
    func permissionDetail(_ id: String) -> String? {
        text.inputDetail(items[id]?.input) ?? items[id]?.detail
    }

    /// 无人值守审批用的类别。展示会把一部分 fetch 改写成搜索、把加载工具归入思考，审批要保留原权限级别。
    func reviewKind(_ id: String, shown: AgentToolKind) -> AgentToolKind {
        guard let tool = items[id] else { return shown }
        if tool.input?["command"] != nil || tool.input?["cmd"] != nil { return .execute }
        if let raw = tool.dreamTargets?.requestedKind {
            let declared = ACPToolText.mapKind(raw)
            if declared == .edit || declared == .execute || declared == .fetch { return declared }
        }
        return shown
    }
}
