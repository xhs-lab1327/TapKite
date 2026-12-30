// ComposerModel.swift — 字条（AI 手势之后打字）的纯逻辑：去向、带上的东西、没发的草稿、连按修饰键唤起
//
// 字条 = 打字时的那张小条（面板和排版在 Composer.swift）：
// - 左边是去向：默认「自动」（发出时照「接着问还是新开」的规矩判断，见 AgentRouter），按 Tab 可以自己选；
//   ⌘N 直接选新对话，⌘1、⌘2… 选右上角那一排从左往右数第几个对话；
// - 上面一排是带上的东西：长按处的场景、之后再长按的别处、贴进来 / 截下来的图和文件，每个都能去掉；
//   鼠标停在标签上 / 点一下看它的预览（ComposerPreview：到底带了什么）；
// - 有内容时点别处只是停在原地，Esc 才丢；丢掉的 10 分钟内能拿回来。
// 这里只有判断和文字，不碰界面，ComposerTests 直接测。
import Foundation
import CoreGraphics

// MARK: - 去向

enum ComposerDestination: Equatable {
    /// 发出时再判断（在输入框上：改写还是提问也一起判断）
    case auto
    /// 新开一个对话
    case new
    /// 改写长按处输入框里的字（只在按着输入框时有）
    case rewrite
    /// 接着这个对话（RouteCandidate.id）
    case conversation(String)

    var isAuto: Bool { self == .auto }
}

/// 去向列表里的一行
struct ComposerDestinationRow: Equatable, Identifiable {
    var destination: ComposerDestination
    var title: String
    /// 第二行小字：最后一问、「正在做 · 这句当插话」、自动此刻的判断
    var detail: String?
    /// SF Symbol（对话行有应用图标时不用）
    var symbol: String
    /// 对话那次长按的应用：行首画它的图标
    var bundleID: String?
    /// 行尾写的快捷键：「⌘N」「⌘2」
    var key: String? = nil

    var id: String {
        switch destination {
        case .auto: return "auto"
        case .new: return "new"
        case .rewrite: return "rewrite"
        case .conversation(let id): return "c:" + id
        }
    }
}

/// 胶囊左边那一小块
struct ComposerToken: Equatable {
    var text: String
    /// 自动时跟在后面的小字：此刻判断会接着的那个对话（判断是新开时没有）
    var guess: String?
    var symbol: String
    /// 用户自己选的（画成实心的小块；自动是淡的）
    var picked: Bool
}

enum ComposerDestinations {
    /// 列表里最多列几个开着的对话、几个星标对话
    static let maxConversations = 6
    static let maxStarred = 4
    static let autoTitle = "自动"
    static let newTitle = "新对话"
    static let rewriteTitle = "改写"
    /// 选「新对话」的快捷键
    static let newKey = "⌘N"
    /// ⌘1、⌘2… 最多数到几
    static let maxNumbered = 9
    /// 去向列表底下的一句：数字是怎么数的（右上角有对话时才写）
    static let numberedHint = "⌘1、⌘2… 是右上角那一排从左往右数第几个"

    /// 第 n 个（从 0 数）的快捷键写成什么
    static func numberKey(_ n: Int) -> String { "⌘\(n + 1)" }

    /// 在字条里按了 ⌘ 加这个键（小写）：选哪个去向。n = 新对话；1~9 = 右上角那一排从左往右数第几个对话（numbered：它们的 id，
    /// 从左往右）。不是这几个键、那个位置上没有对话 → nil
    static func shortcut(_ key: String, numbered: [String]) -> ComposerDestination? {
        if key == "n" { return .new }
        guard key.count == 1, let n = Int(key), n >= 1, n <= min(maxNumbered, numbered.count) else { return nil }
        return .conversation(numbered[n - 1])
    }

    /// 这个键是不是选去向的快捷键（是的话，没有对应的对话也不交给输入框）
    static func isShortcut(_ key: String) -> Bool {
        key == "n" || (key.count == 1 && (Int(key).map { $0 >= 1 && $0 <= maxNumbered } ?? false))
    }

    /// 去向列表：自动、新对话、（按着输入框时）改写输入框、开着的对话（新的在前；锁定的主会话排第一）、星标对话
    /// - starred：标了星、现在没开着的对话（最近更新的在前）：选了会照记录重新打开、接着问。已经开着的不重复列
    /// - running：正在做的对话 id（发过去算插话）
    /// - preview：自动此刻的判断（nil = 这时判断不了：按着输入框、要等发出时问快速模型）
    /// - numbered：右上角那一排从左往右的对话 id：行尾写上 ⌘1、⌘2…（列表的先后不变）
    static func rows(candidates: [RouteCandidate], starred: [RouteCandidate] = [], running: Set<String> = [], field: String?,
                     preview: RouteDecision?, numbered: [String] = []) -> [ComposerDestinationRow] {
        func key(_ id: String) -> String? {
            numbered.prefix(maxNumbered).firstIndex(of: id).map(numberKey)
        }
        var out = [ComposerDestinationRow(destination: .auto, title: "自动判断",
                                          detail: autoDetail(preview, candidates: candidates, field: field), symbol: "sparkles")]
        out.append(ComposerDestinationRow(destination: .new, title: newTitle, detail: nil, symbol: "plus.bubble", key: newKey))
        if let field {
            out.append(ComposerDestinationRow(destination: .rewrite, title: "改写输入框里的字",
                                              detail: field.isEmpty ? nil : "\(field)的输入框", symbol: "pencil.line"))
        }
        for c in ordered(candidates).prefix(maxConversations) {
            var detail = AgentRouter.clip(c.lastQuestion, 26)
            if running.contains(c.id) { detail = "正在做 · 这句当插话" }
            else if c.isMain { detail = "主会话" + (detail.isEmpty ? "" : " · " + detail) }
            out.append(ComposerDestinationRow(destination: .conversation(c.id), title: topic(c, 18),
                                              detail: detail.isEmpty ? nil : detail, symbol: "bubble.left", bundleID: c.bundleID, key: key(c.id)))
        }
        let open = Set(candidates.map(\.id))
        for c in starred.filter({ !open.contains($0.id) }).prefix(maxStarred) {
            let last = AgentRouter.clip(c.lastQuestion, 22)
            out.append(ComposerDestinationRow(destination: .conversation(c.id), title: topic(c, 18),
                                              detail: last.isEmpty ? "星标" : "星标 · " + last, symbol: starSymbol))
        }
        return out
    }

    /// 星标对话那几行前面的图标
    static let starSymbol = "star.fill"

    /// 新的在前；锁定的主会话排第一
    static func ordered(_ candidates: [RouteCandidate]) -> [RouteCandidate] {
        candidates.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            return a.lastActive > b.lastActive
        }
    }

    /// 左边那一小块。candidates：能选的对话（开着的 + 星标的）。选的对话已经不在里面（关了、取消了星标）→ 退回自动
    static func token(_ d: ComposerDestination, candidates: [RouteCandidate], preview: RouteDecision?) -> ComposerToken {
        switch d {
        case .new:
            return ComposerToken(text: newTitle, guess: nil, symbol: "plus.bubble", picked: true)
        case .rewrite:
            return ComposerToken(text: rewriteTitle, guess: nil, symbol: "pencil.line", picked: true)
        case .conversation(let id):
            if let c = candidates.first(where: { $0.id == id }) {
                return ComposerToken(text: topic(c, 8), guess: nil, symbol: "arrow.turn.down.right", picked: true)
            }
            fallthrough
        case .auto:
            let guess = preview?.continueID.flatMap { id in candidates.first { $0.id == id } }.map { topic($0, 6) }
            return ComposerToken(text: autoTitle, guess: guess, symbol: "sparkles", picked: false)
        }
    }

    /// 选的去向还在不在（candidates：开着的 + 星标的）：对话关掉了、输入框那个标签去掉了 → 退回自动
    static func valid(_ d: ComposerDestination, candidates: [RouteCandidate], hasField: Bool) -> ComposerDestination {
        switch d {
        case .auto, .new: return d
        case .rewrite: return hasField ? d : .auto
        case .conversation(let id): return candidates.contains { $0.id == id } ? d : .auto
        }
    }

    /// Tab / ⇧Tab：在列表里往下 / 往上挪一行（到头绕回去）
    static func step(_ rows: [ComposerDestinationRow], from current: Int, by delta: Int) -> Int {
        guard !rows.isEmpty else { return 0 }
        return ((current + delta) % rows.count + rows.count) % rows.count
    }

    private static func topic(_ c: RouteCandidate, _ n: Int) -> String {
        let t = AgentRouter.clip(c.topic, n)
        return t.isEmpty ? "对话" : t
    }

    private static func autoDetail(_ preview: RouteDecision?, candidates: [RouteCandidate], field: String?) -> String? {
        guard let p = preview else { return field == nil ? nil : "发出时判断是改写还是提问" }
        guard let id = p.continueID, let c = candidates.first(where: { $0.id == id }) else { return "现在会新开一个对话" }
        return "现在会接着「\(topic(c, 14))」"
    }
}

// MARK: - 带上的东西

/// 字条上面那排小标签里的一个
struct ComposerChip: Equatable, Identifiable {
    enum Kind: Equatable {
        /// 长按处的场景（应用、窗口、选中的字、手指下的内容…）
        case scene
        /// 长按处的输入框（内容一起带上；去掉它 = 不改也不看这个输入框）
        case field
        /// 贴进来 / 截下来的图
        case image
        /// 贴进来 / 拖进来的文件
        case file
        /// 场景还在取
        case pending
    }
    var id: Int
    var kind: Kind
    var title: String
    /// 场景 / 输入框：那个应用（画图标）
    var bundleID: String?
    /// 图片 / 文件的路径
    var path: String?
    /// 点一下标签看到的：这一样到底带了些什么（一行一条）
    var detail: [String] = []
}

/// 字条所在的透明画布占哪一块（CG 坐标，y 向下）。画布比字条大得多（给列表、预览留地方），平时伸出屏幕也没关系；
/// 但伸出去的那一截落在另一块屏幕上时不行：一个窗口只画在占得多的那块屏幕上，画布大半伸到隔壁屏幕，字条这一截就不画了
/// （外接屏在上、字条开在它底边附近时就是这样：字条开着却看不见）。所以伸到别的屏幕上的那一截裁掉，贴着字条的那一头不动
enum ComposerCanvasFit {
    /// rect：画布想占的地方（完整高度）；growDown：字条贴着画布的顶边、往下长（否则贴着底边、往上长）；
    /// home：字条所在的屏幕；others：其余的屏幕；least：最少留多高
    static func fit(_ rect: CGRect, growDown: Bool, home: CGRect, others: [CGRect], least: CGFloat) -> CGRect {
        var r = rect
        if growDown, r.maxY > home.maxY {
            let over = CGRect(x: r.minX, y: home.maxY, width: r.width, height: r.maxY - home.maxY)
            if others.contains(where: { $0.intersects(over) }) { r.size.height = max(least, home.maxY - r.minY) }
        } else if !growDown, r.minY < home.minY {
            let over = CGRect(x: r.minX, y: r.minY, width: r.width, height: home.minY - r.minY)
            if others.contains(where: { $0.intersects(over) }) {
                let top = min(r.maxY - least, home.minY)
                r = CGRect(x: r.minX, y: top, width: r.width, height: r.maxY - top)
            }
        }
        return r
    }
}

/// 进了指一处，字条旁边的那两句：怎么做、怎么取消；下次怎么直接开始指
enum ComposerPickHint {
    /// 唤起字条的快捷键在这里怎么说：summon 是「在字条里再来一次就是指一处」的那个动作（「连按两下左 ⌘」「按 ⌃⌥Space」），
    /// cancel 是正在指时用它取消的动作（「再按一下左 ⌘」「再按一次 ⌃⌥Space」）
    struct Keys: Equatable {
        var summon: String
        var cancel: String
    }

    /// 按唤起字条的快捷键算出上面两句（没设快捷键 = nil）。title：这个快捷键在设置里的名字（「连按两下左 ⌘」「⌃⌥Space」）
    static func keys(_ hotkey: ComposerHotkey, title: String) -> Keys? {
        switch hotkey {
        case .off: return nil
        case .doubleTap:
            let key = title.hasPrefix("连按两下") ? String(title.dropFirst(4)) : title
            return Keys(summon: title, cancel: "再按一下" + key)
        case .combo: return Keys(summon: "按 " + title, cancel: "再按一次 " + title)
        }
    }

    static func text(pickKey: String, keys: Keys?) -> String {
        guard let k = keys else { return "点一下要带上的地方 · Esc 取消\n下次按 \(pickKey) 可以直接开始指" }
        return "点一下要带上的地方\nEsc 或者\(k.cancel)：不指了\n下次直接指：\(pickKey)，或在字条里\(k.summon)"
    }
}

// MARK: - 交给 Agent 的话

enum ComposerPrompt {
    /// 不止指了一处：第 2 处起接在【当前场景】后面，格式和它一样
    static func extraScenes(_ scenes: [String]) -> String? {
        guard !scenes.isEmpty else { return nil }
        return scenes.enumerated().map { "【另外指的第 \($0.offset + 2) 处】\n\($0.element)" }.joined(separator: "\n\n")
    }

    /// 贴进来的图片 / 文件：编上号、给路径（图片另外直接附上，顺序和编号一样，排在各处的截图后面）
    static func attachments(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        return "【用户贴进来的附件】（下面是路径；图片已经按编号先后直接附上，排在各处的截图后面，看不到再按路径读）\n"
            + files.enumerated().map { "- 附件 \($0.offset + 1)：\($0.element)" }.joined(separator: "\n")
    }

    /// 写在句子里的引用：用户在字条里打字时，带上的东西是插在句子那个位置的一个小标签；发出时换成这样一段字。
    /// 编号和上面两块对得上（第 1 处就是【当前场景】，第 N 处是【另外指的第 N 处】，附件 N 是附件列表里的第 N 个）；
    /// 冒号后面是标签上的字，给人看的
    /// （对话卡片的输入胶囊用的是 Core.swift 里 CarryTools.mention，写法要和这里一样：这个文件单独编进纯逻辑测试，引不到 Core）
    static func mention(scene index: Int, title: String) -> String {
        index == 0 ? "〔当前场景：\(clean(title))〕" : "〔第 \(index + 1) 处：\(clean(title))〕"
    }

    static func mention(file index: Int, title: String) -> String { "〔附件 \(index + 1)：\(clean(title))〕" }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "〔", with: "[").replacingOccurrences(of: "〕", with: "]").replacingOccurrences(of: "\n", with: " ")
    }
}

// MARK: - 没发的草稿

enum ComposerDraftRule {
    /// Esc 丢掉的草稿留多久（下次唤起时按 ↑ 拿回来）
    static let keepFor: TimeInterval = 10 * 60
    /// 有内容的字条点了别处之后最多停多久（到点收起，草稿照样留着）
    static let parkFor: TimeInterval = 10 * 60

    static func alive(keptAt: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(keptAt) <= keepFor }

    /// 值不值得留：打了字，或者自己加了东西（只有长按带上的那一处不算）
    static func worthKeeping(text: String, added: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || added > 0
    }
}

// MARK: - 唤起的快捷键

/// 不用手势、直接用键盘唤起字条：默认连按两下左 ⌘（手最顺的那个键）。
/// 单独连按修饰键不占「修饰键 + 字母」那张表，不会和别的应用的组合键撞；也可以录一个组合键。
enum ComposerHotkey: Equatable {
    case off
    /// 连按两下某个修饰键（keyCode：55 左 ⌘、54 右 ⌘、61 右 ⌥、60 右 ⇧、62 右 ⌃ …）
    case doubleTap(UInt16)
    /// 组合键（flags：CGEventFlags 原始值）
    case combo(keyCode: UInt16, flags: UInt64)

    static let leftCommand: UInt16 = 55
    static let rightCommand: UInt16 = 54
    static let rightOption: UInt16 = 61
    static let rightShift: UInt16 = 60
    static let rightControl: UInt16 = 62

    /// 设置里存的字：off / lcmd / rcmd / ropt / rshift / rctrl / custom（custom 的键另存）
    static let presets: [(id: String, keyCode: UInt16, title: String)] = [
        ("lcmd", leftCommand, "连按两下左 ⌘"),
        ("rcmd", rightCommand, "连按两下右 ⌘"),
        ("ropt", rightOption, "连按两下右 ⌥"),
        ("rshift", rightShift, "连按两下右 ⇧"),
        ("rctrl", rightControl, "连按两下右 ⌃"),
    ]

    /// custom：录的是单独一个修饰键（flags 为 0、keyCode 是修饰键）→ 连按两下它；否则是组合键
    static func resolve(_ id: String, custom: (keyCode: UInt16, flags: UInt64)?, isModifier: (UInt16) -> Bool) -> ComposerHotkey {
        if let p = presets.first(where: { $0.id == id }) { return .doubleTap(p.keyCode) }
        guard id == "custom", let c = custom else { return .off }
        if c.flags == 0, isModifier(c.keyCode) { return .doubleTap(c.keyCode) }
        // 不带修饰键的单个普通键会吞掉平时的输入：不收
        return c.flags == 0 ? .off : .combo(keyCode: c.keyCode, flags: c.flags)
    }
}

/// 认「连按两下某个修饰键」：两下都是很快地按下又松开，中间不夹别的键、别的修饰键、鼠标点击。
/// 按着它敲字母（⌘C）、按住不放、两下隔得太久都不算。
struct ModifierDoubleTap {
    /// 一下从按下到松开最多多久
    static let maxHold: TimeInterval = 0.3
    /// 第一下松开到第二下按下最多隔多久
    static let maxGap: TimeInterval = 0.35

    let keyCode: UInt16
    private var downAt: TimeInterval?
    private var tappedAt: TimeInterval?

    init(keyCode: UInt16) { self.keyCode = keyCode }

    enum Tap: Equatable {
        case none
        /// 干干净净地按了一下（松开时）：可能是连按两下的第一下
        case single
        /// 连按两下成立（第二下松开时）
        case double
    }

    /// 修饰键按下 / 松开。others：这时还有别的修饰键按着。返回 true = 连按两下成立（在第二下松开时）
    mutating func modifier(_ code: UInt16, down: Bool, others: Bool, at t: TimeInterval) -> Bool {
        tap(code, down: down, others: others, at: t) == .double
    }

    /// 同上，另外报告「干干净净地按了一下」（正在指一处时，再按一下这个键 = 不指了）
    mutating func tap(_ code: UInt16, down: Bool, others: Bool, at t: TimeInterval) -> Tap {
        guard code == keyCode, !others else { reset(); return .none }
        if down {
            if let last = tappedAt, t - last > Self.maxGap { tappedAt = nil }
            downAt = t
            return .none
        }
        guard let d = downAt, t - d <= Self.maxHold else { reset(); return .none }
        downAt = nil
        if tappedAt != nil { reset(); return .double }
        tappedAt = t
        return .single
    }

    /// 中间按了别的键 / 点了鼠标：从头来
    mutating func interrupted() { reset() }

    private mutating func reset() {
        downAt = nil
        tappedAt = nil
    }
}
