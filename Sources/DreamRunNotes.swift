// 运行说明（TapKite 自己数，不让模型报）：记忆、候选、草稿改了什么，怎么说（纯函数，读文件的由外面交进来）
import Foundation

enum DreamRunNotes {
    static func matterLine(_ d: MatterDelta) -> String {
        var p: [String] = []
        if !d.created.isEmpty { p.append("新建 \(d.created.count) 件") }
        if !d.updated.isEmpty { p.append("更新 \(d.updated.count) 件") }
        if !d.finished.isEmpty { p.append("办完 \(d.finished.count) 件") }
        if !d.removed.isEmpty { p.append("删了 \(d.removed.count) 件") }
        return p.isEmpty ? "没有改动" : p.joined(separator: "、")
    }

    static func memorySentence(_ s: DreamStats) -> String {
        switch (s.memories, s.candidates) {
        case (nil, _): return "记忆改了几条没数出来（找不到整理前的提交）"
        case (0?, 0): return "记忆没改"
        case (0?, let c): return "记了 \(c) 条候选，确认过的记忆没改"
        case (let n?, 0): return "改了 \(n) 条记忆"
        case (let n?, let c): return "改了 \(n) 条记忆、\(c) 条候选"
        }
    }

    /// `git diff --name-status -M <整理前> HEAD` → 改了几条记忆、几个文件
    static func memoryChanges(nameStatus: String) -> (memories: Int, files: Int) {
        let rows = memoryFiles(nameStatus: nameStatus)
        let memories = rows.filter { r in
            !(r.path.hasPrefix("cases/") || r.path.hasPrefix(DreamTidyRules.nowPrefix) || r.path == "MEMORY.md" || r.path == "LEARNING.md") && r.path.hasSuffix(".md")
                && !(r.path as NSString).lastPathComponent.hasPrefix(".")
        }.count
        return (memories, rows.count)
    }

    /// 同上，一行一个文件（状态、路径；改名的按新名字）
    static func memoryFiles(nameStatus: String) -> [(status: String, path: String)] {
        nameStatus.split(separator: "\n").compactMap { row in
            let cols = row.split(separator: "\t").map(String.init)
            guard cols.count >= 2 else { return nil }
            return (cols[0], cols[cols.count - 1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        }
    }

    /// `git diff --unified=0 <整理前> HEAD -- LEARNING.md` → 动了几条候选（「- 名字：一句话」，增删改按名字去重）
    static func candidateChanges(learningDiff: String) -> Int {
        var names = Set<String>()
        for raw in learningDiff.split(separator: "\n") {
            guard let sign = raw.first, sign == "+" || sign == "-", !raw.hasPrefix("+++"), !raw.hasPrefix("---") else { continue }
            let body = raw.dropFirst().trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("- ") || body.hasPrefix("* ") else { continue }
            let name = body.dropFirst(2).split(whereSeparator: { $0 == "：" || $0 == ":" }).first?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { names.insert(name) }
        }
        return names.count
    }

    /// 同上，按条：每条候选是新进来的、改了的、还是去掉了的（LEARNING.md#<名字>）
    static func candidateFiles(learningDiff: String) -> [(status: String, path: String)] {
        var added: [String] = [], removed: [String] = []
        for raw in learningDiff.split(separator: "\n") {
            guard let sign = raw.first, sign == "+" || sign == "-", !raw.hasPrefix("+++"), !raw.hasPrefix("---") else { continue }
            let body = raw.dropFirst().trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("- ") || body.hasPrefix("* ") else { continue }
            let name = body.dropFirst(2).split(whereSeparator: { $0 == "：" || $0 == ":" }).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { continue }
            if sign == "+" { if !added.contains(name) { added.append(name) } } else if !removed.contains(name) { removed.append(name) }
        }
        return added.map { (removed.contains($0) ? "M" : "A", learningPrefix + $0) } + removed.filter { !added.contains($0) }.map { ("D", learningPrefix + $0) }
    }

    /// 候选在改动清单里的写法：LEARNING.md#<名字>
    static let learningPrefix = "LEARNING.md#"

    /// 记忆的改动，按 git 差异核对：每个改过的记忆文件、每条候选都有一条。模型交回的按文件名 / 候选名对上（依据的对话：摘录编号 → 那份对话）；
    /// 漏了的 TapKite 补：改了什么按差异写（新记 / 更新 / 删除 / 进了候选），为什么、来自哪次从这一轮写的证据文件里取（你的原话、对话 id），
    /// 都没有就是「没有说明原因」；为什么写成空话（「根据对话更新」）的当没写。候选去掉、同名的记忆文件新建的合成一条「从候选升上来」；
    /// 差异里没有的（多报的）丢掉。补了什么、丢了什么记进 notes。
    /// read：记忆目录里这个文件写着什么（读不到是空的）
    static func memoryLines(_ given: [DreamMemoryLine], convs: [[String]], files: [(status: String, path: String)], fresh: [ConversationRecord],
                            record: (UUID) -> ConversationRecord?, exists: (UUID) -> Bool, read: (String) -> String,
                            tidied: [DreamTidyResult] = [], adopted: [String] = [], notes: inout [String]) -> [DreamMemoryLine] {
        func stem(_ f: String) -> String { ((f as NSString).lastPathComponent as NSString).deletingPathExtension }
        // 这一轮收短了的（不是现状）：文件 → 从多少字到多少字
        let shortened = Dictionary(tidied.filter { $0.state == .done && !$0.target.isNow }.map { ($0.target.file, $0) }, uniquingKeysWith: { a, _ in a })
        // 现状（now/）不是记忆：不在「记忆的改动」里一条条讲
        let memFiles = files.filter { f in
            f.path.hasSuffix(".md") && !f.path.hasPrefix("cases/") && !f.path.hasPrefix(DreamTidyRules.nowPrefix) && f.path != "MEMORY.md" && f.path != "LEARNING.md"
                && !(f.path as NSString).lastPathComponent.hasPrefix(".") && !f.path.hasPrefix(learningPrefix)
        }
        let cands = files.filter { $0.path.hasPrefix(learningPrefix) }.map { (status: $0.status, name: String($0.path.dropFirst(learningPrefix.count))) }
        let cases = files.filter { $0.path.hasPrefix("cases/") && !$0.status.hasPrefix("D") }.map(\.path)
        var used = Set<Int>()
        func model(_ match: (DreamMemoryLine) -> Bool) -> (line: DreamMemoryLine, convs: [String])? {
            guard let i = given.indices.first(where: { !used.contains($0) && match(given[$0]) }) else { return nil }
            used.insert(i)
            return (given[i], i < convs.count ? convs[i] : [])
        }
        /// 同一个文件模型交回了几条（收短一条、又补了两句一条）：合成一条，改了什么、为什么都接在一起，不把后面的当成多报的丢掉
        func models(_ match: (DreamMemoryLine) -> Bool) -> (line: DreamMemoryLine, convs: [String])? {
            guard var first = model(match) else { return nil }
            while let more = model(match) {
                func join(_ a: String, _ b: String) -> String {
                    let x = a.trimmingCharacters(in: .whitespacesAndNewlines), y = b.trimmingCharacters(in: .whitespacesAndNewlines)
                    if y.isEmpty || x.contains(y) { return x }
                    return x.isEmpty ? y : x.trimmingCharacters(in: CharacterSet(charactersIn: "。；;")) + "；" + y
                }
                first.line.what = join(first.line.what, more.line.what)
                first.line.why = join(first.line.why, more.line.why)
                if first.line.change.trimmingCharacters(in: .whitespaces).isEmpty { first.line.change = more.line.change }
                for c in more.convs where !first.convs.contains(c) { first.convs.append(c) }
            }
            return first
        }
        /// own：这处改动是 TapKite 自己让做的（收短、去掉已经采用成技能的候选），原因 TapKite 说得清——模型没写为什么、没写来自哪次对话都不算漏
        func fill(_ l: inout DreamMemoryLine, _ g: (line: DreamMemoryLine, convs: [String])?, name: String, label: String, own: String? = nil) {
            l.evidence = cases.first { stem($0) == name || stem($0).hasSuffix("-" + name) }
            let text = l.evidence.map(read) ?? ""
            var gaps: [String] = []
            let why = g?.line.why.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !why.isEmpty, !DreamWorkStory.isVague(why), !why.hasPrefix("根据对话"), !why.hasPrefix("根据最近") { l.why = DreamText.whole(why) }
            else if let t = shortened[l.file] {
                // 收短的不是哪次对话的事：原因 TapKite 自己说得清，不算漏写
                l.why = "写到 \(t.target.chars) 字了，里面混着进度和被后来取代的说法"
                return
            } else if let own {
                l.why = own
                return
            } else {
                l.why = evidenceQuote(text).map { "你说「\(DreamText.quote($0))」" } ?? ""
                if g != nil { gaps.append(why.isEmpty ? "为什么" : "为什么（写成了空话）") }
            }
            var ids: [UUID] = []
            for raw in g?.convs ?? [] { if let k = DreamWorkRules.digestIndex(raw, count: fresh.count), !ids.contains(fresh[k].id) { ids.append(fresh[k].id) } }
            if ids.isEmpty {
                if g != nil, own == nil, shortened[l.file] == nil { gaps.append("来自哪次对话") }
                for m in text.matches(of: #/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/#) {
                    if let id = UUID(uuidString: String(m.0)), !ids.contains(id) { ids.append(id) }
                }
            }
            for id in ids {
                if let c = record(id) { l.conversations.append(DreamWorkRules.convRef(c, exists: exists(id))) } else { l.goneConversations += 1 }
            }
            let who = "记忆的改动：" + label + (label.hasSuffix("」") ? "" : " ")
            if g == nil { notes.append(who + "整理时没交代，按改动" + (l.evidence == nil ? "补了一条（没有证据文件，没有说明原因）" : "和证据文件补了一条")) }
            else if !gaps.isEmpty { notes.append(who + "没写" + gaps.joined(separator: "、") + (l.evidence == nil ? "，也没有证据文件" : "，从证据文件里补了")) }
        }
        var out: [DreamMemoryLine] = []
        // 从候选升上来的：候选那一行删了、同一轮新记了一条记忆，两边对得上——文件名就是候选的名字，或者新文件 frontmatter 里的 name 是它
        // （候选的名字是中文、文件名是英文短名时只能靠 name 认；以前认不出，日报里多出一行「候选去掉了…为什么：没有说明原因」）
        let gone = Set(cands.filter { $0.status.hasPrefix("D") }.map(\.name))
        var promoted = Set<String>(), promotedCands = Set<String>()
        for f in memFiles where f.status.hasPrefix("A") {
            let name = stem(f.path)
            let declared = memoryName(read(f.path))
            if let c = [name, declared ?? ""].first(where: gone.contains) { promoted.insert(name); promotedCands.insert(c) }
        }
        for f in memFiles {
            let name = stem(f.path)
            let g = models { $0.file == f.path || f.path.hasSuffix("/" + $0.file) || $0.file == name }
            let verb = promoted.contains(name) ? "从候选升上来" : f.status.hasPrefix("A") ? "新记" : f.status.hasPrefix("D") ? "删除" : "更新"
            let said = g?.line.change.trimmingCharacters(in: .whitespaces) ?? ""
            var l = DreamMemoryLine(file: f.path, change: said.isEmpty || said == "改了" || promoted.contains(name) ? verb : said, what: g?.line.what ?? "", why: "")
            if let t = shortened[f.path], !f.status.hasPrefix("A"), !f.status.hasPrefix("D") {
                l.change = DreamTidyRules.tidyVerb
                let size = "从 \(t.target.chars) 字收到 \(t.chars) 字"
                // 字数 TapKite 数过了写在后面：模型自己估的那半句（「7728 字收到约 2500 字：」）去掉，不然一句里两个对不上的数
                l.what = l.what.replacing(#/^\s*(?:从\s*)?(?:约\s*)?\d+\s*字(?:收|缩|减|压)短?到了?\s*(?:约|大约|大概)?\s*\d+\s*字(?:以内|左右)?\s*[：:，,；;。]?\s*/#, with: "")
                l.what = l.what.isEmpty ? size + "：进度挪去了现状，过时和重复的删了" : DreamText.whole(l.what) + "（\(size)）"
            }
            l.title = memoryTitle(read(f.path)) ?? ""
            fill(&l, g, name: name, label: f.path)
            out.append(l)
        }
        for c in cands where !(c.status.hasPrefix("D") && promotedCands.contains(c.name)) {
            var g = model { $0.file == c.name || $0.file == c.name + ".md" || ($0.change.contains("候选") && $0.file.hasPrefix(c.name)) }
            // 已经采用成技能、TapKite 让去掉的那几行：原因不用模型交代
            let own = c.status.hasPrefix("D") && adopted.contains(c.name) ? "已经采用成技能了，候选里不用再留" : nil
            // 模型把几条候选合成一条交代在「LEARNING.md」名下的：按里面提到的名字认，一条能管好几条候选（只取它的为什么）
            if g == nil, let i = given.indices.first(where: { stem(given[$0].file) == "LEARNING" && (given[$0].what + given[$0].why).contains(c.name) }) {
                used.insert(i)
                if own == nil { g = (DreamMemoryLine(file: c.name, change: "", what: "", why: given[i].why), i < convs.count ? convs[i] : []) }
            }
            let verb = c.status.hasPrefix("A") ? "进了候选" : c.status.hasPrefix("D") ? "候选去掉了" : "候选改了"
            var l = DreamMemoryLine(file: c.name, change: verb, what: g?.line.what ?? "", why: "", title: c.name, candidate: true)
            if l.what.isEmpty { l.what = candidateText(read("LEARNING.md"), c.name) ?? "" }
            fill(&l, g, name: c.name, label: "候选「\(c.name)」", own: own)
            out.append(l)
        }
        for (i, g) in given.enumerated() where !used.contains(i) {
            notes.append("记忆的改动：交回了「\(g.file)」的一条，这一轮的改动里没有它，没用上")
        }
        return out
    }

    /// 日报「记忆的改动」→ 来源账本的补记：账本的键（mem:<文件> / cand:<名字>）→ 依据的那几次对话（记录后来不在了的也记，页面上如实说）
    static func ledgerBasis(_ lines: [DreamMemoryLine]) -> [String: [MemorySourceBasis]] {
        var out: [String: [MemorySourceBasis]] = [:]
        for m in lines where !m.conversations.isEmpty {
            out[(m.candidate ? "cand:" : "mem:") + m.file] = m.conversations.map { MemorySourceBasis(conversation: $0.id, at: $0.started, excerpt: $0.opening) }
        }
        return out
    }

    /// 记忆文件 frontmatter 里的 description（没有就 name）
    static func memoryTitle(_ text: String) -> String? {
        var name: String?
        for row in text.split(separator: "\n").prefix(12) {
            if row.hasPrefix("description:") { let t = row.dropFirst(12).trimmingCharacters(in: .whitespaces); if !t.isEmpty { return t } }
            if row.hasPrefix("name:") { name = row.dropFirst(5).trimmingCharacters(in: .whitespaces) }
        }
        return name
    }

    /// 记忆文件 frontmatter 里的 name（候选升成正式记忆时，候选的名字写在这里）
    static func memoryName(_ text: String) -> String? {
        for row in text.split(separator: "\n").prefix(12) where row.hasPrefix("name:") {
            let t = row.dropFirst(5).trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        return nil
    }

    /// LEARNING.md 里那条候选「- 名字：一句话」的那一句
    static func candidateText(_ text: String, _ name: String) -> String? {
        for row in text.split(separator: "\n") {
            let b = row.trimmingCharacters(in: .whitespaces)
            guard b.hasPrefix("- ") || b.hasPrefix("* ") else { continue }
            let parts = b.dropFirst(2).split(maxSplits: 1, whereSeparator: { $0 == "：" || $0 == ":" })
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == name { return DreamText.whole(String(parts[1])) }
        }
        return nil
    }

    /// 证据文件里你的原话：「用户说「…」」「原话：「…」」里的那一句
    static func evidenceQuote(_ text: String) -> String? {
        text.firstMatch(of: #/(?:说|原话)[：:]?\s*「([^」]{2,})」/#).map { String($0.1) }
    }

    static func draftChanges(before: [String: Date], after: [String: Date]) -> (new: [String], updated: [String]) {
        let new = after.keys.filter { before[$0] == nil }.sorted()
        let updated = after.keys.filter { k in before[k].map { after[k]! > $0 } ?? false }.sorted()
        return (new, updated)
    }

    /// 「这一轮整理」那张卡：提交号、改了几个文件，「整轮撤销」交回同一个会话（只撤这一轮的提交，之后别的改动不动）。
    /// 记忆没改、也没新建草稿的不出；counted = false（找不到整理前的提交）也不出：撤不回去
    static func undoCard(base: String, head: String, files: Int, newDrafts: [String], counted: Bool, displayRoot: String) -> String? {
        guard counted, files > 0 || !newDrafts.isEmpty else { return nil }
        var say = files > 0 ? "撤销这次后台整理：在 \(displayRoot)/memory 里 git revert --no-edit \(base)..\(head)（只撤这一轮的提交，不要 reset）" : "撤销这次后台整理"
        if !newDrafts.isEmpty { say += (files > 0 ? "，并" : "：") + "删掉这次新建的技能草稿 " + newDrafts.joined(separator: "、") + "（\(displayRoot)/skills/_drafts 下）" }
        // 给人看的说改了什么、点了会怎样；提交号只在交给 Agent 的那句话里（卡片上念提交号是机器腔）
        let drafts = newDrafts.isEmpty ? "" : "新建了技能草稿「" + newDrafts.joined(separator: "」「") + "」"
        let row: [String: Any] = ["title": files > 0 ? "这一轮改了 \(files) 个记忆文件" + (drafts.isEmpty ? "" : "，" + drafts) : drafts,
                                  "sub": "点「整轮撤销」退回整理前的样子，只撤这一轮"]
        let card: [String: Any] = [
            "id": "dream-undo", "type": "object", "title": "这一轮整理", "icon": "arrow.uturn.backward",
            "rows": [row],
            "actions": [["title": "整轮撤销", "do": "agent", "style": "tertiary", "say": say, "busy": "撤销中…", "done": "已撤销"]],
        ]
        return DreamReportCards.block(card)
    }

    /// 对话记录最后那一行：读了几份、改了几条、事项、核实、草稿、有没有对外的动作；有没有证据的记忆，后面再说一句在哪能看到
    static func runLine(_ s: DreamStats) -> String {
        var parts = [s.digests > 0 ? "这次整理读了 \(s.digests) 份对话" : "这次整理没有新对话", memorySentence(s)]
        var m: [String] = []
        if s.mattersCreated > 0 { m.append("新建 \(s.mattersCreated) 件") }
        if s.mattersUpdated > 0 { m.append("更新 \(s.mattersUpdated) 件") }
        parts.append(m.isEmpty ? "事项没改" : "事项" + m.joined(separator: "、"))
        parts.append("核实了 \(s.checks) 件" + (s.looks.isEmpty ? "" : "（查看了 \(s.looks.count) 处）"))
        parts.append(s.drafts.isEmpty ? "没写技能草稿" : "写了 \(s.drafts.count) 个技能草稿")
        if s.outward.isEmpty {
            parts.append("没有对外做任何动作")
        } else {
            parts.append("有 \(s.outward.count) 个动作可能对外或超出整理范围：" + s.outward.prefix(3).joined(separator: "；") + (s.outward.count > 3 ? "……" : ""))
        }
        if !s.blocked.isEmpty { parts.append("拦下了 \(s.blocked.count) 个超出范围的动作") }
        let line = parts.joined(separator: "，") + "。"
        return s.unevidenced > 0 ? line + "另有 \(s.unevidenced) 条记忆没有证据，在设置的记忆页里能看到。" : line
    }
}
