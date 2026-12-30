// 收尾前后 TapKite 自己数的、自己补的：提交记忆和事项、看前后差异、草稿目录、事项里写丢了的（碰磁盘和 git）
import Foundation

enum DreamInspector {
    /// 正常结束后 TapKite 自己数的：先提交记忆和事项（Agent 被告知不要提交），再看整理前后两次提交的差异（记忆）、目录前后（草稿）、
    /// 用过的工具（三类动作）、没有证据的记忆。测试照这个走一遍（临时目录里的记忆仓库）
    static func measure(stamp: String, base: String, drafts: [String: Date], before: [String: Matter], after: [String: Matter], matters: MatterStore,
                        uses: [DreamToolUse], scope: DreamScope, digests: Int, earlier: Int)
        -> (stats: DreamStats, memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, head: String) {
        AgentMemory.commit("后台整理 \(stamp)")
        let head = AgentMemory.git("rev-parse", "--short", "HEAD").out
        matters.writeIndex()
        matters.commit("后台整理 \(stamp)：" + DreamRunNotes.matterLine(MatterDelta.between(before, after)))
        var stats = DreamStats(digests: digests, earlier: earlier)
        var memoryFiles: [(status: String, path: String)] = []
        if !base.isEmpty, AgentMemory.git("cat-file", "-e", base).ok {
            let ns = AgentMemory.git("-c", "core.quotePath=false", "diff", "--name-status", "-M", base, "HEAD").out
            let m = DreamRunNotes.memoryChanges(nameStatus: ns)
            stats.memories = m.memories
            stats.files = m.files
            let learning = AgentMemory.git("diff", "--unified=0", base, "HEAD", "--", "LEARNING.md").out
            stats.candidates = DreamRunNotes.candidateChanges(learningDiff: learning)
            // 候选没有单独的文件：LEARNING.md 的差异按条拆开，每条记成 LEARNING.md#<名字>（日报里一条一行地讲）
            memoryFiles = DreamRunNotes.memoryFiles(nameStatus: ns) + DreamRunNotes.candidateFiles(learningDiff: learning)
        }
        let d = DreamRunNotes.draftChanges(before: drafts, after: draftSnapshot())
        stats.drafts = d.new + d.updated
        let acts = DreamActions.summarize(uses, scope: scope)
        stats.looks = acts.looks
        stats.outward = acts.outward
        stats.blocked = acts.blocked
        stats.unevidenced = MemoryEvidence.missingCount(in: AgentMemory.memoryDir)
        var info: [String: String] = [:]
        for n in stats.drafts { info[n] = draftDescription(n) }
        let undo = DreamRunNotes.undoCard(base: base, head: head, files: stats.files, newDrafts: d.new, counted: stats.memories != nil,
                                          displayRoot: AgentMemory.displayRoot)
        return (stats, memoryFiles, info, undo, head)
    }

    /// 整理收尾、提交之前 TapKite 补的两样，返回运行明细里的几行（不给用户看）：
    /// - 四段里这一轮被清空了的（整理前有字，整理后空了或整段没了）：沿用上一次的那一段写回去。提示语要求没结果也写「还没有结果」，
    ///   空着多半是 Agent 重写文件时丢了；讲法不该因为一次漏写倒退
    /// - 从「接着聊这件」开的对话（第一句带着事项 id 的标记）：没记进那件「相关对话」的补上，下一轮、设置页都认得出它属于哪件
    static func repairMatters(before: [String: Matter], fresh: [ConversationRecord], store: MatterStore) -> [String] {
        var notes: [String] = []
        let now = store.snapshot()
        for id in before.keys.sorted() {
            guard let old = before[id], let new = now[id] else { continue }
            for (i, label) in MatterStory.labels.enumerated() {
                let was = old.story(label).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !was.isEmpty, new.story(label).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                // 没有这一段就插在它后面那几段前面（顺序照格式）
                if store.setSection(id, label, was, before: Array(MatterFile.sections.dropFirst(i + 1))) {
                    notes.append("事项 \(id) 的「\(label)」这一轮被写丢了，沿用了上一次的")
                }
            }
        }
        for c in fresh {
            guard let id = DreamFactRules.chatMatter(c), now[id] != nil else { continue }
            if store.addConversation(id, c.id, line: String(DreamText.shortFormatter.string(from: c.started).prefix(5)) + "「接着聊这件」") {
                notes.append("「接着聊这件」开的对话（\(c.id.uuidString.prefix(8))）记进了事项 \(id) 的相关对话")
            }
        }
        return notes
    }

    /// daily.json 的 checks 里写到的事项（写了 .md 的去掉）记下今天核实过了，见 MatterStore.markChecked
    @discardableResult
    static func markChecked(_ names: [String], today: String, store: MatterStore) -> [String] {
        store.markChecked(names.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : $0 }, today: today)
    }

    /// 技能草稿目录下每份草稿最后一次修改的时间（草稿不在 git 里，靠前后比）
    static func draftSnapshot() -> [String: Date] {
        let fm = FileManager.default
        var out: [String: Date] = [:]
        let dirs = (try? fm.contentsOfDirectory(at: AgentMemory.draftsDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for d in dirs where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            var latest = Date.distantPast
            if let files = fm.enumerator(at: d, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for case let f as URL in files {
                    if let m = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m > latest { latest = m }
                }
            }
            out[d.lastPathComponent] = latest
        }
        return out
    }

    /// 草稿 SKILL.md 开头 frontmatter 里的 description（卡片上「采用以后…」那句的兜底）
    static func draftDescription(_ name: String) -> String {
        let text = (try? String(contentsOf: AgentMemory.draftsDir.appendingPathComponent(name).appendingPathComponent("SKILL.md"), encoding: .utf8)) ?? ""
        for row in text.split(separator: "\n").prefix(20) where row.hasPrefix("description:") {
            return row.dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }
}
