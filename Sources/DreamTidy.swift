// 收拾：写成流水账的记忆、太长的现状、该清的候选；自动任务的建议。这里只有判断和措辞，读文件的在 DreamMemoryFiles.swift
//
// 记忆只增不减会坏：项目档案连着几天被会话一条条往后加，包号、合并请求到哪了都写进去，同一件事留着三个说法。
// 两头治：会话里此刻的进度有地方放（现状 now/<项目>.md，规则在 AgentMemory.rules）；夜里 TapKite 按字数挑出写长了的，
// 让模型整份重写（进度挪去现状、被取代的只留最新、重复的合并），做完 TapKite 再数一遍字数——没动的追一句，
// 收短了的在日报「记忆的改动」里写「收短」和从多少字到多少字（照旧能撤销）。候选：采用成技能的那一行去掉；
// 只出现过一次、放了两周的在日报里问一句留不留（一条只问一次）。
import Foundation

/// 该收短的一份
struct DreamTidyTarget: Equatable {
    /// 相对记忆目录：project-x.md / now/project-x.md
    var file: String
    /// 整理前多少字
    var chars: Int
    /// 要收到多少字以内
    var limit: Int
    var isNow: Bool { file.hasPrefix(DreamTidyRules.nowPrefix) }
}

/// 做完以后这一份怎么样了
struct DreamTidyResult: Equatable {
    enum State: Equatable {
        /// 收短了（到上限以内，或者至少短了 DreamBudget.tidyShrink）；文件删掉了也算
        case done
        /// 没收短，但说了为什么留着
        case kept(String)
        /// 没动、也没说
        case untouched
    }
    var target: DreamTidyTarget
    /// 现在多少字（文件没了是 0）
    var chars: Int
    var state: State
}

struct DreamCandidateSweep: Equatable {
    /// 已经采用成技能的：那一行该去掉了
    var adopted: [String] = []
    /// 只出现过一次、放了很久的
    var stale: [String] = []
}

enum DreamTidyRules {
    static let tidyVerb = "收短"
    /// 现状文件相对记忆目录的前缀
    static let nowPrefix = AgentMemory.nowFolder + "/"

    /// 做完以后数一遍：每一份现在多少字、算不算收短了。chars：现在多少字（文件没了是 0）
    static func tidyOutcome(_ targets: [DreamTidyTarget], kept: [String: String], budget: DreamBudget, chars: (DreamTidyTarget) -> Int) -> [DreamTidyResult] {
        guard !targets.isEmpty else { return [] }
        return targets.map { t in
            let name = (t.file as NSString).lastPathComponent
            let chars = chars(t)
            if chars <= t.limit || Double(chars) <= Double(t.chars) * (1 - budget.tidyShrink) { return DreamTidyResult(target: t, chars: chars, state: .done) }
            let why = kept[t.file] ?? kept[name] ?? kept[(name as NSString).deletingPathExtension]
            if let why, !why.trimmingCharacters(in: .whitespaces).isEmpty { return DreamTidyResult(target: t, chars: chars, state: .kept(DreamText.whole(why))) }
            return DreamTidyResult(target: t, chars: chars, state: .untouched)
        }
    }

    /// 运行明细里的几行：每一份收得怎么样、现状改了哪几份、候选
    static func tidyNotes(_ results: [DreamTidyResult], sweep: DreamCandidateSweep, nowFiles: [String]) -> [String] {
        var out: [String] = []
        for r in results {
            switch r.state {
            case .done: out.append("收拾：\(r.target.file) 从 \(r.target.chars) 字收到 \(r.chars) 字")
            case .kept(let why): out.append("收拾：\(r.target.file) 还是 \(r.chars) 字（上限 \(r.target.limit)），留着的原因：\(why)")
            case .untouched: out.append("收拾：\(r.target.file) 还是 \(r.chars) 字（上限 \(r.target.limit)），这一轮没收短，下一轮接着挑")
            }
        }
        if !nowFiles.isEmpty { out.append("现状这一轮动了 \(nowFiles.count) 份：" + nowFiles.sorted().prefix(6).joined(separator: "、")) }
        if !sweep.adopted.isEmpty { out.append("候选里已经采用成技能的 \(sweep.adopted.count) 条让它去掉：" + sweep.adopted.joined(separator: "、")) }
        if !sweep.stale.isEmpty { out.append("候选里只出现过一次、放了很久的 \(sweep.stale.count) 条，在日报里问了留不留：" + sweep.stale.joined(separator: "、")) }
        return out
    }

    /// 日报「这一轮整理」里的一两行：收短了几份（没收下来的点名）、有几条候选等你定
    static func tidyBrief(_ results: [DreamTidyResult], sweep: DreamCandidateSweep) -> [String] {
        var out: [String] = []
        let done = results.filter { $0.state == .done && !$0.target.isNow }.count
        let left = results.filter { $0.state == .untouched && !$0.target.isNow }
        var a: [String] = []
        if done > 0 { a.append("把 \(done) 条写得太长的记忆收短了（进度挪去现状，过时和重复的删了；在「记忆的改动」里能撤销）") }
        if !left.isEmpty { a.append("还有 \(left.count) 条太长、这次没收下来：" + left.map { "\($0.target.file)（\($0.chars) 字）" }.joined(separator: "、")) }
        if !a.isEmpty { out.append(a.joined(separator: "；")) }
        if !sweep.stale.isEmpty {
            out.append("候选里有 \(sweep.stale.count) 条只出现过一次、放了很久没再遇到：" + sweep.stale.prefix(5).map { "「\($0)」" }.joined(separator: "、")
                       + (sweep.stale.count > 5 ? " 等" : "") + "。留不留在「记忆」页的候选里定（升进记忆或删掉），这里只问这一次")
        }
        return out
    }

    // MARK: 自动任务的建议

    /// 短名只留小写字母、数字和连字符（当卡片 id 用）；什么都不剩就按序号给一个
    static func ideaKey(_ raw: String, index: Int) -> String {
        let s = raw.lowercased().map { c -> Character in c.isASCII && (c.isLetter || c.isNumber) ? c : "-" }
        let k = String(s).split(separator: "-").joined(separator: "-")
        return k.isEmpty ? "idea-\(index + 1)" : String(k.prefix(40))
    }

    /// 模型交回的建议过一道：没写全的（做什么、什么时候、为什么缺一样）不要；之前建议过的（同一个短名，或者做什么一字不差）不要；
    /// 已经有一条一样的任务不要；同一轮重复的只留一条；最多 budget.taskIdeas 条。不要的每条在运行明细里记一行为什么
    static func taskIdeas(_ raw: [DreamTaskIdea], past: [DreamTaskIdeaMark], existing: [String], budget: DreamBudget, notes: inout [String]) -> [DreamTaskIdea] {
        func norm(_ s: String) -> String { s.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased() }
        let pastKeys = Set(past.map(\.key)), pastWhat = Set(past.map { norm($0.what) })
        let have = existing.map(norm)
        var out: [DreamTaskIdea] = [], seen = Set<String>()
        for (i, r) in raw.enumerated() {
            var t = r
            t.what = DreamText.oneLine(t.what); t.when = DreamText.oneLine(t.when); t.why = DreamText.oneLine(t.why); t.how = DreamText.oneLine(t.how)
            t.key = ideaKey(t.key, index: i)
            let name = t.what.isEmpty ? t.key : "「\(t.what)」"
            if t.what.isEmpty || t.when.isEmpty || t.why.isEmpty { notes.append("建议的自动任务\(name)没写全（做什么、什么时候、为什么要齐），没放进日报"); continue }
            if pastKeys.contains(t.key) || pastWhat.contains(norm(t.what)) { notes.append("建议的自动任务\(name)之前提过，不再提"); continue }
            if have.contains(where: { $0.hasPrefix(norm(t.what)) }) { notes.append("建议的自动任务\(name)已经有一条一样的任务，不再提"); continue }
            guard seen.insert(t.key).inserted, seen.insert(norm(t.what)).inserted else { continue }
            if out.count >= budget.taskIdeas { notes.append("建议的自动任务一晚最多 \(budget.taskIdeas) 条，\(name)这次没放进日报（没记成提过，之后还可以提）"); continue }
            out.append(t)
        }
        if !out.isEmpty { notes.append("建议了 \(out.count) 条自动任务：" + out.map(\.what).joined(separator: "；")) }
        return out
    }
}
