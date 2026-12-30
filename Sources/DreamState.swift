// 整理状态（~/tapkite/.tapkite/dream-state.json：不在任何 git 仓库里，Agent 也写不到）
import Foundation

struct DreamState: Codable {
    /// 上一次正常结束（或者没东西可整理）的时间
    var lastRun: Date?
    /// 这个时间以后更新过的对话下次要整理
    var watermark: Date?
    /// 整理完了、等用户回来再打开的汇报（新的一份会取代还没看的旧的）
    var pendingReport: UUID?
    /// 没办完的事的记账（按对话 id）：列上过日报的、模型判断过的、用户点了「不用了」的
    var carry: [String: DreamCarryMark]?
    /// 在「办完的」里列过的事项（id → 哪天列的）：一件事只在它办完的那一份日报里出现一次
    var doneMatters: [String: Date]?
    /// 这一天没做成的几次
    var attempts: DreamAttempts?
    /// 出过的最后一份周报（2026-W49）
    var lastWeekly: String?
    /// 哪天补跑过（错过钟点后回来就整理、不等空闲的那一次，开始了会话才算；每天最多一次）
    var catchUp: String?
    /// 待看的汇报是补跑出来、你正用着电脑时先放在右上角的：等你离开过一次再回来才弹
    var pendingAfterAway: Bool?
    /// 其它项目的会话看到了哪一刻（下一轮从这里看起；没做成的那一轮不挪）
    var externalSince: Date?
    /// 「找过你的」看到了哪一刻（下一轮从这里看起）：只有这一轮真查了才挪。以前这一步靠模型自己想起来、看哪几天也由它定，
    /// 中间一轮没做成，那一天半的消息就再没人看过
    var inboxSince: Date?
    /// 日报里问过「留不留」的候选（只出现过一次、放了很久的）：一条只问一次
    var askedCandidates: [String]?
    /// 日报里建议过的自动任务（最近 TaskIdeaMark.keep 条）：建议过的不再提，用户没建就是不要
    var suggestedTasks: [DreamTaskIdeaMark]?
}

/// 建议过的一条自动任务
struct DreamTaskIdeaMark: Codable, Equatable {
    static let keep = 100
    var key: String
    var what: String
    var at: Date
}

enum DreamStateStore {
    /// 以前放在记忆目录里（.dream-state.json）：那里是 Agent 能写、能跑 git 的地方，整轮撤销、git 操作都可能把它带回旧的样子。
    /// 挪到 ~/tapkite/.tapkite/ 下面（权限只放行记忆、事项、日报、草稿、临时目录，Agent 写不到这里）；第一次读时搬过来
    static var stateURL: URL { AgentMemory.metadata(in: AgentMemory.root).appendingPathComponent("dream-state.json") }
    static var legacyStateURL: URL { AgentMemory.memoryDir.appendingPathComponent(".dream-state.json") }
    static let stateDecoder = JSONDecoder()
    static let stateEncoder = JSONEncoder()

    static func readState() -> DreamState {
        if let d = try? Data(contentsOf: stateURL), let s = try? stateDecoder.decode(DreamState.self, from: d) { return s }
        if let d = try? Data(contentsOf: legacyStateURL), let s = try? stateDecoder.decode(DreamState.self, from: d) {
            writeState(s)
            return s
        }
        return DreamState()
    }

    static func writeState(_ s: DreamState) {
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? stateEncoder.encode(s) { try? d.write(to: stateURL, options: .atomic) }
    }
}
