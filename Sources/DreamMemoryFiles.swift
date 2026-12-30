// 整理时读记忆目录：挑出写长了的、该清的候选，做完再数一遍（怎么判断见 DreamTidy.swift）
import Foundation

enum DreamMemoryFiles {
    /// 记忆目录里写长了的：记忆文件超过 AgentMemory.fileLimit 字、现状超过 nowLimit 字；超得最多的排前面，一晚最多 tidyFiles 份
    static func tidyTargets(dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [DreamTidyTarget] {
        guard let folder = MemoryFolder(dir) else { return [] }
        var out: [DreamTidyTarget] = []
        func scan(_ f: MemoryFolder, prefix: String, limit: Int) {
            for name in f.names where MemoryFolder.memoryName(name) {
                guard let text = (try? f.text(name)) ?? nil, text.count > limit else { continue }
                out.append(DreamTidyTarget(file: prefix + name, chars: text.count, limit: limit))
            }
        }
        scan(folder, prefix: "", limit: AgentMemory.fileLimit)
        if let now = folder.child(AgentMemory.nowFolder) { scan(now, prefix: DreamTidyRules.nowPrefix, limit: AgentMemory.nowLimit) }
        out.sort { a, b in
            let x = Double(a.chars) / Double(a.limit), y = Double(b.chars) / Double(b.limit)
            return x != y ? x > y : a.file < b.file
        }
        return Array(out.prefix(max(0, budget.tidyFiles)))
    }

    /// 候选里该清的。asked：日报里已经问过的（不再问）
    static func candidateSweep(dir: URL = AgentMemory.memoryDir, asked: [String], now: Date, budget: DreamBudget) -> DreamCandidateSweep {
        guard let folder = MemoryFolder(dir) else { return DreamCandidateSweep() }
        var out = DreamCandidateSweep()
        let cutoff = DreamDates.day(now.addingTimeInterval(-Double(budget.staleCandidateDays) * 86400))
        for line in MemoryInventory.lines(folder, "LEARNING.md") {
            let p = MemoryInventory.parseLearning(line)
            guard !p.name.isEmpty else { continue }
            if p.summary.contains("已采用为技能") || p.summary.contains("已采用成技能") { out.adopted.append(p.name); continue }
            guard p.summary.contains("出现 1 次") || p.summary.contains("出现1次"), !asked.contains(p.name) else { continue }
            // 证据文件名开头的日期：最近一次出现是哪天
            let days = p.summary.matches(of: #/cases\/(\d{4}-\d{2}-\d{2})/#).map { String($0.1) }
            if let last = days.max(), last < cutoff { out.stale.append(p.name) }
        }
        return out
    }

    /// 做完以后数一遍：每一份现在多少字、算不算收短了
    static func tidyOutcome(_ targets: [DreamTidyTarget], kept: [String: String], dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [DreamTidyResult] {
        DreamTidyRules.tidyOutcome(targets, kept: kept, budget: budget, chars: counter(dir))
    }

    /// 这一份现在多少字（文件没了是 0）。目录到第一次要数时才打开
    static func counter(_ dir: URL = AgentMemory.memoryDir) -> (DreamTidyTarget) -> Int {
        var opened: MemoryFolder??
        return { t in
            let folder: MemoryFolder?
            if let known = opened { folder = known } else { folder = MemoryFolder(dir); opened = .some(folder) }
            let name = (t.file as NSString).lastPathComponent
            let home = t.isNow ? folder?.child(AgentMemory.nowFolder) : folder
            return (((try? home?.text(name)) ?? nil) ?? "").count
        }
    }

    /// 记忆目录里这个文件写着什么（读不到是空的）
    static func reader(_ dir: URL = AgentMemory.memoryDir) -> (String) -> String {
        { (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)) ?? "" }
    }

    /// 收尾要看的两样
    static func reads() -> DreamWrapUpReads { DreamWrapUpReads(chars: counter(), memory: reader()) }
}
