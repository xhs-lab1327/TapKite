import Foundation

/// 输入胶囊长什么样要看的几件事
struct AgentCapsuleFacts {
    var listening = false
    var running = false
    var hasText = false
    /// 带着东西（图片、文件、指的地方）
    var carrying = false
    /// 正在指一处
    var picking = false
    /// 标注了哪几张卡（标题）
    var noted: [String] = []
    /// 正在改 / 重说第几句（从 0 数）
    var editing: Int?
    var revoicing = false
    var holdRevoice = false
    var rounds = 1
    var waitingPermission = false
    var pendingReplacement = false
}

/// 输入胶囊右端是什么、灰字写什么、上面那排小标签（纯函数）
enum AgentCapsuleRules {
    static func mode(_ f: AgentCapsuleFacts) -> AgentInputCapsule.Mode {
        f.listening ? .rec : f.hasText || f.carrying || !f.noted.isEmpty ? .send : f.running ? .stop : .mic
    }

    static func placeholder(_ f: AgentCapsuleFacts) -> String {
        if f.listening { return f.revoicing && f.holdRevoice ? "松开发送，滑开取消" : "正在听…" }
        if f.revoicing { return "说完再点一下发送" }
        if f.editing != nil { return "修改后发送…" }
        if f.picking { return AgentCarryBag.pickPlaceholder }
        if !f.noted.isEmpty { return "补一句一起发，或直接发送" }
        if f.carrying { return "说说要拿它做什么（直接发也行）" }
        if f.running { return "插话：按住说，或轻点输入" }
        if f.waitingPermission { return "或者直接说你想怎么做" }
        if f.pendingReplacement { return "原会话未接回，发送时将附上原记录" }
        return "接着问，或按住说话"
    }

    /// 输入框上面那排小标签：改之前那句时只有「修改这句」；否则标注了哪几张卡
    static func chips(_ f: AgentCapsuleFacts) -> [AgentInputCapsule.Chip] {
        if let k = f.editing {
            let which = k == f.rounds - 1 ? "这句" : "第 \(k + 1) 句"
            return [.init(key: "edit", text: f.revoicing ? "重说\(which)" : "修改\(which)", closeLabel: f.revoicing ? "取消重说" : "取消修改")]
        }
        guard !f.noted.isEmpty else { return [] }
        // 标注了哪几张卡：一张写标题，几张写「标注 2 张：A、B」（放不下省略，鼠标停上去看全的）
        let text = f.noted.count == 1 ? "标注「\(f.noted[0])」" : "标注 \(f.noted.count) 张：" + f.noted.joined(separator: "、")
        return [.init(key: "notes", text: text, symbol: "square.and.pencil", closeLabel: "去掉标注", tip: text)]
        // 带上的东西不在这一排：是句子里的小标签（syncTokens）
    }

    /// 只带了东西、一个字没写：替你说一句
    static func defaultText(count: Int, files: Bool) -> String {
        count > 1 ? (files ? "看一下这几个附件" : "看一下这几样") : (files ? "看一下这个" : "看一下这里")
    }
}
