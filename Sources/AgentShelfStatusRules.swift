import Foundation

/// 胶囊下面那行字要看的几件事
struct AgentShelfStatusFacts {
    /// 单张卡上点的、交回 Agent 在办的：按钮在办时写的字（没在跑时才有）
    var handingOff: String?
    /// 等你确认的那张权限卡的标题；trialRunning = 它是试跑中的那张（只能取消）
    var permission: String?
    var trialRunning = false
    var running = false
    /// 计划：一共几件、做完几件
    var plan: (total: Int, done: Int)?
    /// 过程块标题上写的这一步
    var step = ""
    var stopped = false
    /// 「后台还在跑 2 件：上传数据集 等」
    var background: String?
    /// 自动重试也没成功的、还没拍的板；new… = 你点开看过以后才有的
    var failed = 0
    var newFailed = 0
    var undecided = 0
    var newUndecided = 0
    /// 一摞里交出去在做的、还没交出去的那一批有几件
    var inBackground = 0
    var queued: Int?
    var busyCards = false
    var failedRound = false
    var seen = true
    /// 有没看过的卡
    var unseen = false

    init(running: Bool = false, stopped: Bool = false, background: String? = nil, seen: Bool = true) {
        self.running = running
        self.stopped = stopped
        self.background = background
        self.seen = seen
    }
}

/// 胶囊下面那行字（实时的这一步）和右边的小记号（照稿里 capStatus / capInd；纯函数）
enum AgentShelfStatusRules {
    static func status(_ f: AgentShelfStatusFacts) -> AgentShelfStatus {
        if let line = f.handingOff { return .init(line: line, ind: "…") }
        if let title = f.permission {
            if f.trialRunning { return .init(line: title, ind: "…") }
            return .init(line: "等你确认：" + title, ind: "!", tone: .amber)
        }
        if f.running {
            return .init(line: f.step.isEmpty ? "正在思考…" : f.step, ind: f.plan.map { "\($0.done)/\($0.total)" } ?? "")
        }
        if f.stopped { return .init(line: "已停止", ind: "") }
        if let b = f.background { return .init(line: b + " · 跑完会接着做", ind: "…") }
        // 点开看过的照样写出来，只是不再琥珀
        if f.failed > 0 { return .init(line: "\(f.failed) 件没成功 · 点开看", ind: "!", tone: f.newFailed > 0 ? .amber : .plain) }
        let bg = f.inBackground, u = f.undecided
        if u > 0 { return .init(line: "还有 \(u) 件要你拍板" + (bg > 0 ? " · 后台在做 \(bg) 件" : ""), ind: "\(u)", tone: f.newUndecided > 0 ? .amber : .plain) }
        if let n = f.queued { return .init(line: "马上交出去 \(n) 件", ind: "…") }
        if bg > 0 || f.busyCards { return .init(line: "后台在处理 \(max(bg, 1)) 件", ind: "…") }
        if f.failedRound { return .init(line: "出错了 · 点开看", ind: "!", tone: f.seen ? .plain : .amber) }
        return f.seen ? .init(line: "已完成", ind: "✓", tone: f.unseen ? .blue : .green) : .init(line: "完成了 · 点开看", ind: "●", tone: .amber)
    }
}
