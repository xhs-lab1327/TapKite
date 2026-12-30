import Foundation

// MARK: - 插入到发起时的输入框（阶段 5b，审阅页 #insert）

/// 发起对话时手指下的输入框（长按落在可编辑的文本框上时有）：草稿卡的主按钮写「插入到 <app>」
struct AgentInsertTarget: Equatable {
    /// 输入框所在的应用（「Mail」）
    var app: String
    /// 输入框在屏幕上的位置（CG）：知道就让插入的文字往那儿飞
    var frame: CGRect?
}

/// 「插入到 <App>」的结果（AgentCard.onInsert 的回调；Coordinator 接到 VoiceTyping，测试里假装）
enum AgentInsertOutcome {
    /// 插进去了：app = 插到哪个应用；elsewhere = 原来的输入框不在了，插到了那个应用现在聚焦的输入框；
    /// undo = 撤销（恢复插入前的文本，做不到就对那个应用发 ⌘Z），回调成没成
    case inserted(app: String, elsewhere: Bool, undo: (@escaping (Bool) -> Void) -> Void)
    /// 没插成：外壳复制这段字，按钮上写「已复制，<why>」（nil = 没找到能插入的地方）
    case copied(String?)
}

/// 插回去在系统里怎么做（审阅页 #insert「其他说法」）：原来的输入框还在 → 插回去（激活原窗口、恢复光标由 insert 负责）；
/// 不在了（窗口关了、页面跳了）→ 插到那个应用现在聚焦的输入框；再没有 → 没找到（外壳复制、提示）。
/// 撤销：插之前读到了全文、之后又只多了插进去的那段 → 整段写回；否则对那个应用发 ⌘Z。
/// 这里只有先后和兜底（同步执行，调用方放在后台队列）；Coordinator 用 VoiceTyping 填这几个钩子，测试里换成假的
struct AgentInsertFlow<Field> {
    /// 这个输入框还在不在
    var alive: (Field) -> Bool
    /// 那个应用现在聚焦的输入框（原来的不在了时用；应用都不在了 = nil）
    var focused: (Field) -> Field?
    /// 插进去之前读一下全文（原生输入框；网页 / 终端 / 读不到 = nil，撤销就只能 ⌘Z）
    var read: (Field) -> String?
    /// 插进去：成没成、怎么插的（失败时 "failed:原因"，同 TextInserter）
    var insert: (String, Field) -> (ok: Bool, method: String)
    /// 写回插入前的全文
    var write: (String, Field) -> Bool
    /// 激活那个应用、发 ⌘Z
    var undoKey: (Field) -> Bool
    var appName: (Field) -> String

    enum Result {
        case inserted(field: Field, app: String, elsewhere: Bool, before: String?)
        case notFound
        case failed(String)
    }

    func run(_ text: String, origin: Field?) -> Result {
        guard let origin else { return .notFound }
        var field = origin, elsewhere = false
        if !alive(origin) {
            guard let f = focused(origin) else { return .notFound }
            field = f
            elsewhere = true
        }
        var before = read(field)
        var r = insert(text, field)
        // 插的时候才发现原来的不在了：再找一次那个应用现在聚焦的
        if !r.ok, !elsewhere, r.method.hasSuffix("target-gone"), let f = focused(origin) {
            field = f
            elsewhere = true
            before = read(f)
            r = insert(text, f)
        }
        if r.ok { return .inserted(field: field, app: appName(field), elsewhere: elsewhere, before: before) }
        return r.method.hasSuffix("target-gone") || r.method.hasSuffix("app-gone") ? .notFound : .failed(r.method)
    }

    /// 撤销：inserted 是插进去的那段（去掉首尾空白之后的）
    func undo(_ inserted: String, field: Field, before: String?) -> Bool {
        if let b = before, let cur = read(field) {
            if cur == b { return true }            // 已经没了（你自己删了 / 撤销了）
            if Self.canRestore(current: cur, before: b, inserted: inserted), write(b, field) { return true }
        }
        return undoKey(field)
    }

    /// 现在的全文是不是「插入前的 + 插进去的那段」：只多了那么长、插入点前后和原来一样（键入时换行会变成空格，所以只比长度和两头）。
    /// 之后又打了字 / 删了字就不整段写回（会把你后来改的弄丢），改发 ⌘Z
    static func canRestore(current: String, before: String, inserted: String) -> Bool {
        let c = Array(current.utf16), b = Array(before.utf16)
        let n = inserted.utf16.count
        guard n > 0, c.count == b.count + n else { return false }
        var p = 0
        while p < b.count && c[p] == b[p] { p += 1 }
        return Array(c[(p + n)...]) == Array(b[p...])
    }
}

/// 哪些话算「插进去」、哪些要求算写作类（只看文字）
enum AgentInsertPhrases {
    /// 「插进去」「就这么回」这类：去掉空白、标点和句末的语气词再比（不是这几句的照常发给 Agent）
    static func isInsertCommand(_ text: String) -> Bool {
        var t = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) }
            .map(String.init).joined()
        while let last = t.last, "吧啊呀哈了嘛呗".contains(last), t.count > 2 { t.removeLast() }
        if t.hasPrefix("帮我") || t.hasPrefix("直接") { t.removeFirst(2) }
        return insertPhrases.contains(t)
    }

    private static let insertPhrases: Set<String> = [
        "插进去", "插进来", "插回去", "插入", "插上", "插上去", "插到输入框", "插到输入框里", "插进输入框", "插进输入框里",
        "就这么回", "就这样回", "就这么回复", "就这样回复", "这么回", "就这么写", "就这样写", "就用这个回", "就这么发",
    ]

    /// 写作类要求（写 / 回 / 起草 / 翻译 / 改写…）：没用草稿卡时整段回答就算草稿（结论行给「插入到 <App>」）。
    /// 「谁写的」「写了什么」「写在哪」这种问写的内容的不算
    static func isWritingRequest(_ q: String) -> Bool {
        let t = q.lowercased()
        if t.range(of: #"写(?![的着了在过])"#, options: .regularExpression) != nil { return true }
        let words = ["回复", "回一下", "回个", "回封", "回条", "回句", "回他", "回她", "回它", "回信", "回邮件", "回消息", "帮我回", "替我回", "怎么回",
                     "起草", "草拟", "拟一", "拟个", "拟封", "翻译", "译成", "译为", "翻成", "改写", "重写", "润色", "缩写", "扩写",
                     "改短", "改简", "措辞"]
        if words.contains(where: { t.contains($0) }) { return true }
        return t.range(of: #"\b(write|reply|respond|draft|translate|rewrite|rephrase|polish|compose)\b"#, options: .regularExpression) != nil
    }
}
