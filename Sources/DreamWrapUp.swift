// 收尾怎么算（纯函数，测试直接调）：模型交回的 + 事项前后 + 记录 → 日报、元信息、要记的账
import Foundation

struct DreamWrapUpInput {
    var plan: DreamRoundPlan
    var name: String
    var output: String?
    var before: [String: Matter]
    var after: [String: Matter]
    /// TapKite 已经数好的（摘录、记忆、草稿、动作、没证据的记忆）
    var stats: DreamStats
    /// 记忆仓库这一轮改了的文件（git diff --name-status）
    var memoryFiles: [(status: String, path: String)] = []
    /// 这一轮新写 / 改过的技能草稿：名字 → SKILL.md 里的 description
    var drafts: [String: String] = [:]
    /// 在「办完的」里列过的事项
    var doneMatters: [String: Date] = [:]
    var replaced: DreamReplaced? = nil
    /// 对话记录还在不在（依据里写的对话 id 要是真的）
    var exists: (UUID) -> Bool = { _ in true }
    /// 找对话记录：依据写成「12-06 21:40 开始的那份对话「…」」给人看，不把 id 摆到日报和卡片上
    var record: (UUID) -> ConversationRecord? = { _ in nil }
    var budget = DreamBudget()
    /// 没开会话（只按事项文件写的那种）
    var withoutAgent = false
    /// 收尾时 TapKite 补过的（repairMatters 返回的），进运行明细
    var repairs: [String] = []
    /// 要用户知道的几句（写进文档末尾「这一轮整理」）：这一轮换了后端整理
    var remarks: [String] = []
}

/// 收尾时要看一眼磁盘的两样，由外面交进来
struct DreamWrapUpReads {
    /// 该收短的那一份现在多少字（文件没了是 0）
    var chars: (DreamTidyTarget) -> Int
    /// 记忆目录里这个文件写着什么（读不到是空的）
    var memory: (String) -> String
}

struct DreamWrapUpResult {
    var report: DailyReport
    var meta: ReportMeta
    /// 列上日报「要你接着办的」的
    var displayed: [DreamCarryItem]
    /// 只有字面线索、模型没认成要办的事的：这一轮不列，记一笔下一轮接着看（和 plan.held 一起交给 nextMarks）
    var held: [DreamCarryItem] = []
    /// 认了的判断
    var verdicts: [UUID: DreamCarryVerdict]
    var doneMatters: [String: Date]
    /// 模型交回的有问题的地方（也写进了运行说明）
    var problems: [String]
}

enum DreamWrapUp {
    /// 「找过你的」一份日报最多列几条（等你动手的排前面，多的不列，运行明细里记一笔）
    static let inboxLimit = 20

    /// 判断要不要认：办完了要有依据（真有的对话 id，或者写了在哪看到的）；「不用接着办」写了理由就认——
    /// 被停掉、出错、卡片没点只是线索，要不要接着办是判断（打个招呼就停了的对话，哪来的「另一份对话」可引）。
    /// 以前事实成立的一律要依据：模型判对了也被推翻，列上日报的全是用户随手点「不用了」的。
    /// 只有交给助手办、回报没办成的那种还要依据（用户多半以为办了，漏报的代价大）；「同一件」要指得上点过「不用了」的那件
    static func accept(_ it: DreamHandback.Item, item: DreamCarryItem, dismissed: [DreamDismissedRef], exists: (UUID) -> Bool) -> Bool {
        let ev = (it.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let referenced = it.evidenceConversation.map(exists) == true || !(it.evidenceWhere ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        switch it.verdict {
        case "done": return ev.count >= 4 && referenced
        case "not_todo": return ev.count >= 4 && (item.facts.failed.isEmpty || referenced)
        case "dismissed": return dismissed.contains { $0.key == it.sameAs }
        default: return false
        }
    }

    static func conclude(_ input: DreamWrapUpInput, reads: DreamWrapUpReads) -> DreamWrapUpResult {
        let plan = input.plan
        let out = DreamHandback.parse(input.withoutAgent ? "{}" : input.output)
        var problems = input.withoutAgent ? [] : out.problems
        let delta = MatterDelta.between(input.before, input.after)
        let sortedAfter = MatterStore.sorted(Array(input.after.values))
        /// 归到哪件事项：模型写的 → 那件的「相关对话」里有这份 → 这份是从那件「接着聊这件」开的
        func matterOf(_ id: String?, conv: ConversationRecord) -> (String, String)? {
            if let id, let m = input.after[id] { return (m.id, m.title) }
            if let m = sortedAfter.first(where: { $0.conversations.contains(conv.id) }) { return (m.id, m.title) }
            if let id = DreamFactRules.chatMatter(conv), let m = input.after[id] { return (m.id, m.title) }
            return nil
        }
        // 运行明细（只进元信息）：哪件是照上次写的、按记录列的，为什么；模型漏了什么、TapKite 补了什么
        var details: [String] = []
        // 要你接着办的，按三拨排：这一轮模型写了四样的 → 模型这次没交回、照上次写的（之后对话没动过）→ TapKite 按记录列的；每拨里照排好的先后。
        // 只有字面线索的（助手最后在问、「回头再说」），模型没认成要办的事、以前也没写过它：先收起来不列（常常只是客套），下一轮接着看
        var fresh: [DreamTodo] = [], carried: [DreamTodo] = [], byRecord: [DreamTodo] = []
        var displayed: [DreamCarryItem] = [], held: [DreamCarryItem] = [], done: [DreamDone] = []
        var verdicts: [UUID: DreamCarryVerdict] = [:]
        var counts = (done: 0, notTodo: 0, same: 0, unbacked: 0, missing: 0, held: 0)
        /// 模型这次没给出能用的四样：上次写的还作数就照它，不然按记录写。why 是为什么没用这次的（进运行明细），hint 是要用户知道的那句（用用户的话说）
        func fallback(_ it: DreamCarryItem, key: String, title: String? = nil, matter: String? = nil, why: String, hint: String? = nil) {
            let c = it.conv
            let since = it.shown.map { DreamCarryRules.carryLabel(shown: $0, now: plan.now) }
            if it.briefCurrent, let b = it.brief {
                let m = matterOf(matter ?? b.matter, conv: c)
                // 用户看到的：这件以前就列过、那份对话之后没动过（不说是谁写的、照哪天的）
                carried.append(DreamTodo(key: key, conversation: c.id, title: b.title, matter: m?.0, matterTitle: m?.1, point: b.point ?? b.stopped,
                                         wanted: b.wanted, progress: b.progress, stopped: b.stopped, resume: b.resume, reviewed: true,
                                         since: (since ?? "之前提过") + "，之后没有新进展", started: c.started, hint: hint, blocked: !it.facts.failed.isEmpty))
                details.append("\(key.isEmpty ? "" : key + " ")「\(b.title)」：\(why)，照 \(DreamDates.short(b.at)) 写的（之后这份对话没有新进展）")
                var kept = it; kept.brief = b
                displayed.append(kept)
                return
            }
            let first = c.turns.first { $0.role == .user }
            let lastAnswer = c.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose } ?? ""
            let m = matterOf(matter ?? it.brief?.matter, conv: c)
            let t = title ?? it.brief?.title ?? DreamText.line(MatterChat.plain(c.title), 30)
            byRecord.append(DreamTodo(key: key, conversation: c.id, title: t, matter: m?.0, matterTitle: m?.1, point: DreamWorkRules.keyLine(it.facts.stopLine),
                                      wanted: "\(DreamText.shortFormatter.string(from: first?.date ?? c.started)) 你说：「\(DreamText.quote(MatterChat.plain(first?.text ?? c.title)))」",
                                      progress: lastAnswer.isEmpty ? "还没有回答" : "助手最后说：「\(DreamText.quote(lastAnswer))」",
                                      stopped: it.facts.stopLine,
                                      resume: "",
                                      reviewed: false, since: since, started: c.started, hint: hint, blocked: !it.facts.failed.isEmpty))
            details.append("\(key.isEmpty ? "" : key + " ")「\(t)」：\(why)，按对话记录列的")
            displayed.append(it)
        }
        /// 只有字面线索、这次也没认成要办的：收起来
        func hold(_ it: DreamCarryItem) -> Bool {
            guard !it.facts.isOpen, !it.briefCurrent else { return false }
            held.append(it)
            counts.held += 1
            return true
        }
        for (key, it) in plan.keyed {
            guard let o = out.items[key] else {
                counts.missing += input.withoutAgent ? 0 : 1
                if !hold(it) { fallback(it, key: key, why: "助手这次没交回判断") }
                continue
            }
            if o.verdict == "open" {
                let m = matterOf(o.matter ?? it.brief?.matter, conv: it.conv)
                let first = it.conv.turns.first { $0.role == .user }
                var wanted = o.wanted ?? ""
                if let q = o.quote { wanted += (wanted.isEmpty ? "" : "（") + (o.quoteAt.map { "\($0) " } ?? "") + "你说：「\(q)」" + (wanted.isEmpty ? "" : "）") }
                if wanted.isEmpty { wanted = "\(DreamText.shortFormatter.string(from: first?.date ?? it.conv.started)) 你说：「\(DreamText.line(MatterChat.plain(first?.text ?? it.conv.title), 80))」" }
                let lastAnswer = it.conv.turns.last { $0.role == .assistant }.map { AICardProtocol.split($0.raw ?? $0.text).prose } ?? ""
                let stopped = o.stopped ?? it.facts.stopLine
                // 漏了哪样就按记录补那一样（不写「助手没写」）；漏了一句关键的话，先用「为什么停了」顶上
                var gaps: [String] = []
                if o.point == nil { gaps.append("point") }
                if o.progress == nil { gaps.append("progress") }
                if o.stopped == nil { gaps.append("stopped") }
                if o.resume == nil { gaps.append("resume") }
                let t = DreamTodo(key: key, conversation: it.conv.id, title: o.title ?? it.brief?.title ?? DreamText.line(MatterChat.plain(it.conv.title), 30), matter: m?.0, matterTitle: m?.1,
                                  point: o.point.map(DreamText.whole) ?? stopped, wanted: wanted,
                                  progress: o.progress ?? (lastAnswer.isEmpty ? "还没有回答" : "助手最后说：「\(DreamText.quote(lastAnswer))」"), stopped: stopped,
                                  resume: o.resume ?? "", reviewed: true,
                                  since: it.shown.map { DreamCarryRules.carryLabel(shown: $0, now: plan.now) }, started: it.conv.started, blocked: !it.facts.failed.isEmpty)
                if !gaps.isEmpty { details.append("\(key)「\(t.title)」：判断交回了，没写 \(gaps.joined(separator: "、"))，按记录补上") }
                fresh.append(t)
                var shown = it
                shown.brief = DreamCarryBrief(title: t.title, matter: t.matter, wanted: t.wanted, progress: t.progress, stopped: t.stopped, resume: t.resume, at: plan.now,
                                         point: t.point)
                displayed.append(shown)
                continue
            }
            guard accept(o, item: it, dismissed: plan.dismissed, exists: input.exists) else {
                let claim = DreamText.clip((o.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines), 40)
                switch o.verdict {
                case "done":
                    counts.unbacked += 1
                    if !hold(it) {
                        fallback(it, key: key, title: o.title, matter: o.matter,
                                 why: "助手说办完了" + (claim.isEmpty ? "" : "（「\(claim)」）") + "，但没指出是哪份对话、在哪看到的，不算",
                                 hint: "可能已经办完了；确实办完了就点「不用了」")
                    }
                case "not_todo":
                    counts.unbacked += 1
                    if !hold(it) {
                        fallback(it, key: key, title: o.title, matter: o.matter,
                                 why: "助手说不用接着办" + (claim.isEmpty ? "" : "（「\(claim)」）") + "，但" + (it.facts.failed.isEmpty ? "没写理由" : "那件是交给助手办、没办成的，没给依据") + "，不算",
                                 hint: "可能不用再办了；确定不用就点「不用了」")
                    }
                default:
                    counts.missing += 1
                    if !hold(it) { fallback(it, key: key, title: o.title, matter: o.matter, why: "助手交回的判断看不懂") }
                }
                continue
            }
            let title = o.title ?? it.brief?.title ?? DreamText.line(MatterChat.plain(it.conv.title), 30)
            let said = (o.evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 记账里留 id（以后查得到），日报和卡片上写成人看得懂的「哪天开始的哪份对话」，卡片上另给一个「看依据」
            var ledger = said, shown = said
            if let ref = o.evidenceConversation {
                ledger += "（对话 \(ref.uuidString)）"
                if let rc = input.record(ref) { shown += "（见 \(DreamText.shortFormatter.string(from: rc.started)) 开始的那份对话「\(DreamText.line(MatterChat.plain(rc.title), 24))」）" }
                else { shown += "（见另一份对话）" }
            } else if let w = o.evidenceWhere {
                ledger += "（在 \(w) 看到的）"; shown += "（在 \(w) 看到的）"
            }
            verdicts[it.conv.id] = DreamCarryVerdict(verdict: o.verdict, evidence: ledger)
            switch o.verdict {
            case "done":
                counts.done += 1
                done.append(DreamDone(kind: .item, title: title, matter: matterOf(o.matter, conv: it.conv)?.0, evidence: shown, conversation: it.conv.id,
                                      ref: o.evidenceConversation))
            case "not_todo":
                counts.notTodo += 1
                // 只有字面线索、从没列上过的（随口一提）不往日报里写，免得「办完的」里全是噪音
                if it.facts.isOpen || it.shown != nil {
                    done.append(DreamDone(kind: .notTodo, title: title, matter: nil, evidence: shown, conversation: it.conv.id, ref: o.evidenceConversation))
                }
            default:
                counts.same += 1
            }
        }
        // 细看的几件里，判断没用上、照旧列着的（照上次写的 / 按记录）：运行说明里分开数
        let keptCarried = carried.count, keptByRecord = byRecord.count
        for it in plan.overflow { fallback(it, key: "", why: "这次没细看（一晚最多细看 \(input.budget.reviewLimit) 件），下一轮接着看") }
        // 每件的按钮（接着办 / 去拍板 / 接着聊）按这份对话现在的事实定，对话入口带上记录在不在（不在了：文档里不写链接、卡上不放按钮）
        let carryItems = Dictionary((plan.reviewed + plan.overflow).map { ($0.conv.id, $0) }, uniquingKeysWith: { a, _ in a })
        let todo = (fresh + carried + byRecord).map { t -> DreamTodo in
            var t = t
            if let it = carryItems[t.conversation] {
                t.action = DreamFactRules.nextAction(it.facts)
                t.ref = DreamWorkRules.convRef(it.conv, exists: input.exists(it.conv.id))
            }
            return t
        }
        // 办完的事项：只在它办完的那一份日报里出现一次（记在 doneMatters 里）；又打开了的从账上去掉
        var ledger = input.doneMatters
        for id in delta.reopened { ledger[id] = nil }
        for m in MatterStore.sorted(Array(input.after.values)) where m.status == .done && ledger[m.id] == nil {
            let last = m.progress.last
            done.append(DreamDone(kind: .matter, title: m.title, matter: m.id,
                                  evidence: (m.doneOn.map { DreamDates.short($0) + " 办完" } ?? "办完了") + (last.map { "：" + $0.text } ?? "")))
            ledger[m.id] = plan.now
        }
        // 同一件只出现一次：归在这一轮办完的事项下面的那件，由事项那一行说（不然「办完的」里一件事写两行）
        let finished = Set(done.filter { $0.kind == .matter }.compactMap(\.matter))
        done.removeAll { $0.kind == .item && $0.matter.map(finished.contains) == true }
        // 今天做了什么：模型交回的每件（摘录编号换成对话）+ 没归进哪件的新对话各补一件；四样漏了的兜底不编、写成空话的当没写
        let work = DreamWorkRules.workItems(out.work, fresh: plan.fresh, todo: todo, after: input.after, exists: input.exists, limit: input.budget.workLimit,
                             matterOf: { matterOf($0, conv: $1) }, notes: &details, withoutAgent: input.withoutAgent,
                             trivial: Set(verdicts.filter { $0.value.verdict == "not_todo" }.map(\.key)))
        let workMatters = Set(work.compactMap(\.matter))
        // 其它项目的进展：摘录里的每个项目配上模型交回的那条（不在摘录里的丢掉、漏写的兜底、「停在哪」能凭记录定的 TapKite 定）
        let projects = DreamProjectRules.projectItems(out.projects, activity: plan.external, after: input.after, notes: &details)
        // 今天有进展的事项：今天有工作归到它的、新建的、或者事项里新添了不是核实的进度的（组头「现在 / 下一步」、元信息里周报要的整理前后）。
        // 只有核实的那几件（整理时去看了一眼）不算今天做的事：放进「在跟但今天没动的」，写一句看到了什么
        var today: [DreamMatterToday] = []
        var checkedOnly: [String: String] = [:]
        for m in sortedAfter {
            let added = delta.added[m.id] ?? []
            let created = delta.created.contains(m.id)
            guard !added.isEmpty || created || workMatters.contains(m.id) else { continue }
            if !created, !workMatters.contains(m.id), added.allSatisfy(\.isCheck), let last = added.last {
                checkedOnly[m.id] = last.text.range(of: "）：").map { String(last.text[$0.upperBound...]) } ?? last.text
                continue
            }
            var change = ""
            if let raw = out.matters[m.id] {
                let t = DreamText.whole(raw)
                if MatterStory.isVague(t) { details.append("事项「\(m.title)」今天的关键变化写成了空话（「\(DreamText.line(t, 60))」），没用") }
                else { change = t }
            }
            if change.isEmpty { change = DreamWorkRules.fallbackChange(added, created: created) }
            // 今天有对话归到它、事项文件却没改：组头的「现在 / 下一步」是改之前的样子，和下面今天做的可能对不上（整理漏改了），不写，只留入口
            let stale = !delta.touched.contains(m.id)
            if stale { details.append("事项「\(m.title)」今天有对话归到它，但事项文件没改，组头没写「现在 / 下一步」") }
            today.append(DreamMatterToday(id: m.id, title: m.title, summary: m.summary, status: m.status, change: change,
                                          problem: m.problem, goal: m.goal, approach: m.approach, outcome: m.outcome,
                                          changed: delta.story[m.id] ?? [], outcomeBefore: input.before[m.id]?.outcome,
                                          entries: added, stage: stale ? "" : m.stage, next: stale ? "" : m.next,
                                          waitingOn: stale ? nil : m.waitingOn, created: created))
        }
        // 核实了没看到变化的：进度里没加，「去看了一眼」照 checks 里交回的那条写
        for c in out.checks {
            let id = c.matter.hasSuffix(".md") ? String(c.matter.dropLast(3)) : c.matter
            let found = DreamText.whole(c.found)
            guard checkedOnly[id] == nil, !found.isEmpty, !today.contains(where: { $0.id == id }) else { continue }
            checkedOnly[id] = c.ok ? found : "没查到，" + found
        }
        for id in out.matters.keys.sorted() where !today.contains(where: { $0.id == id }) {
            details.append("交回了事项 \(id) 的关键变化，但它今天没有新进度，没用上")
        }
        // 事项那块指向「要你接着办的」里属于这件的（两处说的是同一件事，读的人知道去哪接着办）
        for (i, t) in todo.enumerated() {
            if let m = t.matter, let j = today.firstIndex(where: { $0.id == m }) { today[j].todos.append(i + 1) }
        }
        let groups = DreamWorkRules.workGroups(work, today: today)
        let todayIDs = Set(today.map(\.id))
        let tracking = sortedAfter.filter { $0.status.isTracked && !todayIDs.contains($0.id) }.map {
            DreamTracking(id: $0.id, title: $0.title, status: $0.status, last: $0.lastProgress, waitingOn: $0.waitingOn, next: $0.next, outcome: $0.outcome,
                          checked: checkedOnly[$0.id])
        }
        // 核实：交回的、事项真有的
        var checks: [DreamCheckLine] = []
        for c in out.checks {
            guard let m = input.after[c.matter] else { problems.append("核实里写的事项「\(c.matter)」不存在"); continue }
            checks.append(DreamCheckLine(matter: m.id, title: m.title, place: c.place, found: c.found, ok: c.ok))
        }
        // 到期的事项里这一轮没核实到的（追过了还没有）：照实写进「这一轮整理」，不让日报看起来像都看过了
        let unchecked = input.withoutAgent ? [] : DreamFinishRules.uncheckedDue(plan: plan, checks: out.checks.map(\.matter), after: input.after)
        // 找过你的：照模型交回的一条一条（谁、说了什么不能空；写的事项不存在的去掉那个名字；等你动手的排前面），最多 inboxLimit 条
        var inbox: [DreamInboxLine] = []
        for var m in (plan.inboxSince == nil ? [] : out.inbox?.items ?? []) {
            m.who = DreamText.line(m.who, 40); m.said = DreamText.whole(m.said); m.need = DreamText.whole(m.need); m.due = DreamText.whole(m.due); m.place = DreamText.whole(m.place); m.at = DreamText.whole(m.at)
            if let id = m.matter {
                if let x = input.after[id] { m.matterTitle = x.title } else { details.append("找过你的：\(m.who) 那条写的事项「\(id)」不存在，没写"); m.matter = nil }
            }
            inbox.append(m)
        }
        inbox = inbox.filter(\.waiting) + inbox.filter { !$0.waiting }
        if inbox.count > inboxLimit {
            details.append("找过你的：交回了 \(inbox.count) 条，只列前 \(inboxLimit) 条")
            inbox = Array(inbox.prefix(inboxLimit))
        }
        let inboxScanned = plan.inboxSince != nil && out.inbox?.scanned == true
        // 记忆的改动：git 差异里每一处（每个记忆文件、每条候选）都有一条，讲清改了什么、为什么、来自哪次对话；模型漏的 TapKite 补，多报的丢掉
        let tidied = input.withoutAgent ? [] : DreamTidyRules.tidyOutcome(plan.tidy, kept: out.tidyKept, budget: input.budget, chars: reads.chars)
        let memory = DreamRunNotes.memoryLines(out.memory, convs: out.memoryConvs, files: input.memoryFiles, fresh: plan.fresh, record: input.record,
                                      exists: input.exists, read: reads.memory, tidied: tidied, adopted: plan.sweep.adopted, notes: &details)
        details += DreamTidyRules.tidyNotes(tidied, sweep: plan.sweep, nowFiles: input.memoryFiles.filter { $0.path.hasPrefix(DreamTidyRules.nowPrefix) }.map(\.path))
        // 技能草稿：这一轮写了 / 改了的，每份一张；模型没写说明的用 SKILL.md 里的 description
        var skills: [DreamSkill] = []
        for name in input.drafts.keys.sorted() {
            if var s = out.skills[name] {
                if s.title.isEmpty { s.title = "新的技能草稿「\(name)」，存成一句话？" }
                skills.append(s)
            } else {
                skills.append(DreamSkill(name: name, title: "新的技能草稿「\(name)」，存成一句话？", body: input.drafts[name] ?? ""))
            }
        }
        // 自动任务的建议：模型写的过一道（没写全的、提过的、已经有的不要），不开会话的那种轮次没有
        let ideas = input.withoutAgent ? [] : DreamTidyRules.taskIdeas(out.taskIdeas, past: plan.pastIdeas, existing: plan.tasks, budget: input.budget, notes: &details)
        // 统计和运行说明
        var stats = input.stats
        stats.mattersCreated = delta.created.count
        stats.mattersUpdated = delta.updated.count
        stats.mattersDone = delta.finished.count
        stats.checks = Set(checks.map(\.matter)).count
        stats.todo = todo.count
        stats.todoOnCards = min(todo.count, input.budget.cardLimit)
        stats.done = done.count
        stats.touched = today.count
        stats.tracking = tracking.count
        var notes: [String] = []
        if input.withoutAgent {
            notes.append("上次整理以来没有新对话，也没有要判断或核实的事：这一份是 TapKite 按事项文件写的，没有开 Agent 会话")
        } else {
            notes.append(stats.digests > 0 ? "读了 \(stats.digests) 份新对话" + (stats.earlier > 0 ? "，另看了 \(stats.earlier) 份更早的对话（只用来判断没办完的事）" : "")
                         : "上次整理以来没有新对话" + (stats.earlier > 0 ? "，看了 \(stats.earlier) 份更早的对话（判断没办完的事）" : ""))
            notes.append(DreamRunNotes.memorySentence(stats))
            notes.append(stats.drafts.isEmpty ? "没写技能草稿" : "写了 \(stats.drafts.count) 个技能草稿：" + stats.drafts.joined(separator: "、"))
        }
        let mline = DreamRunNotes.matterLine(delta)
        notes.append("事项：" + mline + (input.after.isEmpty ? "" : "（现在共 \(input.after.count) 件，在跟的 \(input.after.values.filter { $0.status.isTracked }.count) 件）"))
        if !input.withoutAgent {
            var c = "核实了 \(stats.checks) 件事项（预算一晚 \(input.budget.maxChecks) 件）"
            if !checks.isEmpty { c += "：" + checks.map { "\($0.title ?? $0.matter)（\($0.ok ? "看了" : "没查到")）" }.joined(separator: "、") }
            notes.append(c)
            if !unchecked.isEmpty { notes.append("到期没核实到的事项 \(unchecked.count) 件：" + unchecked.map(\.id).joined(separator: "、")) }
            notes.append(inboxScanned ? "找过你的：查了，\(inbox.count) 条（\(inbox.filter(\.waiting).count) 条等你动手）"
                         : plan.inboxSince == nil ? "找过你的：设置里关了，没查"
                         : "找过你的：没查成" + ((out.inbox?.note).map { "（\(DreamText.whole($0))）" } ?? (out.inbox == nil ? "（没交回这一节）" : "")))
            if stats.looks.isEmpty {
                notes.append(stats.checks > 0 ? "这一轮没有去别处查看过（交回的核实可能是凭已有的记录写的）" : "这一轮没有去别处查看")
            } else {
                notes.append("只读地查看了 \(stats.looks.count) 处：" + stats.looks.prefix(8).joined(separator: "、") + (stats.looks.count > 8 ? "……" : ""))
            }
            var j = "没办完的事：细看了 \(plan.reviewed.count) 件"
            var parts: [String] = []
            if counts.done > 0 { parts.append("其实办完了 \(counts.done) 件") }
            if counts.notTodo > 0 { parts.append("不用接着办 \(counts.notTodo) 件") }
            if counts.same > 0 { parts.append("和点过「不用了」的是同一件 \(counts.same) 件") }
            if !parts.isEmpty { j += "（" + parts.joined(separator: "、") + "）" }
            if !plan.overflow.isEmpty { j += "，另有 \(plan.overflow.count) 件这次没细看、按记录列着" }
            if counts.unbacked > 0 { j += "；\(counts.unbacked) 件说办完了 / 不用接着办但没给依据，不算" }
            if counts.missing > 0 { j += "；\(counts.missing) 件没交回判断" }
            if counts.unbacked + counts.missing > 0 {
                var kept: [String] = []
                if keptCarried > 0 { kept.append("\(keptCarried) 件照上次写的") }
                if keptByRecord > 0 { kept.append("\(keptByRecord) 件按记录") }
                if !kept.isEmpty { j += "；照旧列着的：" + kept.joined(separator: "、") }
                if counts.held > 0 { j += "；\(counts.held) 件只是助手最后问了一句、或你说过「回头再说」，没认成要办的事，先不列，下一轮接着看" }
            }
            notes.append(j)
            notes.append(stats.outward.isEmpty ? "没有对外做任何动作"
                         : "有 \(stats.outward.count) 个动作可能对外或超出整理范围：" + stats.outward.prefix(4).joined(separator: "；") + (stats.outward.count > 4 ? "……" : ""))
            if !stats.blocked.isEmpty { notes.append("TapKite 拦下了 \(stats.blocked.count) 个超出范围的动作：" + stats.blocked.prefix(4).joined(separator: "；")) }
            if stats.unevidenced > 0 { notes.append("另有 \(stats.unevidenced) 条记忆没有证据，在设置的记忆页里能看到") }
        }
        let bad = input.after.values.filter { !$0.problems.isEmpty }.sorted { $0.id < $1.id }
        if !bad.isEmpty { notes.append("事项文件有格式问题：" + bad.prefix(6).map { "\($0.fileName)（\($0.problems.joined(separator: "、"))）" }.joined(separator: "；")) }
        if !problems.isEmpty { notes.append(problems.joined(separator: "；") + (out.items.isEmpty && !plan.reviewed.isEmpty ? "，没办完的事都按记录列出" : "")) }
        if let r = input.replaced { notes.append("这一份取代了 \(DreamDates.short(String(r.name.prefix(10)))) 的日报（还没打开）：那一份在 daily/\(r.name).md") }
        notes += DreamProjectRules.projectNotes(plan.external)
        notes += details + input.repairs
        // 文档末尾「这一轮整理」的两三行人话：读了几份、核实了几件、改了什么、有没有越界的动作（拦下的、可能对外的一定写出来）
        var brief: [String] = []
        if input.withoutAgent {
            brief.append("上次整理以来没有新对话，这一份只是把在跟的事列了一遍")
        } else {
            var a = stats.digests > 0 ? "读了 \(stats.digests) 份新对话" : "上次整理以来没有新对话"
            if stats.earlier > 0 { a += "，回看了 \(stats.earlier) 份更早的" }
            let missed = Set(checks.filter { !$0.ok }.map(\.matter)).count
            a += stats.checks > 0 ? "；去看了 \(stats.checks) 件事项现在的样子" + (missed > 0 ? "（\(missed) 件没查到）" : "") : "；这次没去看事项的最新情况"
            brief.append(a)
            // 在跟的事里这一轮没核实到的：点名（它们的「现在 / 下一步」还是上一次记的）
            if !unchecked.isEmpty {
                brief.append("有 \(unchecked.count) 件在跟的事这次没核实到，写的还是上次记的样子：" + unchecked.map { "「\($0.title)」" }.joined(separator: "、"))
            }
            // 找过你的：查了说从哪一刻看起、几条；没查成说原因
            if inboxScanned {
                let waiting = inbox.filter(\.waiting).count
                brief.append("看了 " + (plan.inboxSince.map { DreamDates.stamp($0) + " 以后" } ?? "这段时间") + "谁找过你：" + (inbox.isEmpty ? "没有" : "\(inbox.count) 条" + (waiting > 0 ? "，\(waiting) 条等你动手" : "，都不用你动手")))
            } else if plan.inboxSince != nil {
                brief.append("这次没查谁找过你" + ((out.inbox?.note).map { "：" + DreamText.whole($0) } ?? "") + "，下次从上次看到的地方接着查")
            }
            var b = [DreamRunNotes.memorySentence(stats), mline == "没有改动" ? "事项没改" : "事项" + mline]
            if !stats.drafts.isEmpty { b.append("写了 \(stats.drafts.count) 个技能草稿") }
            brief.append(b.joined(separator: "，"))
            var c: [String] = []
            // 和对话里那几句、卡片上说法一致：「有一步没让它做」「有一步可能碰到了整理以外的地方」（具体是哪一步写在后面，排查用）
            if !stats.blocked.isEmpty {
                c.append("有 \(stats.blocked.count) 步没让它做（超出了整理该做的事）：" + stats.blocked.prefix(2).joined(separator: "；") + (stats.blocked.count > 2 ? "；另外 \(stats.blocked.count - 2) 步见运行明细" : ""))
            }
            if !stats.outward.isEmpty {
                c.append("有 \(stats.outward.count) 步可能碰到了整理以外的地方：" + stats.outward.prefix(2).joined(separator: "；") + (stats.outward.count > 2 ? "；另外 \(stats.outward.count - 2) 步见运行明细" : ""))
            }
            brief.append(c.isEmpty ? "没有对外做任何动作" : c.joined(separator: "；"))
            if stats.unevidenced > 0 { brief.append("有 \(stats.unevidenced) 条记忆还说不出是从哪次对话来的，在「记忆」右上角点「缺少证据」能看到") }
            brief += DreamTidyRules.tidyBrief(tidied, sweep: plan.sweep)
        }
        // 其它项目：看了几个项目的几份会话；有活动、没算进来的新项目点名
        brief += DreamProjectRules.projectBrief(plan.external)
        brief += input.remarks
        // 一句话结论：模型写的（不带件数——件数 TapKite 算，免得和看到的对不上）；没写、写了件数的、混进英文过程话 / 路径的用 TapKite 自己的
        var headline = (out.headline ?? "").replacingOccurrences(of: "\n", with: " ")
        if !headline.isEmpty, let why = DreamSayRules.machineTalk(headline) {
            notes.append("一句话结论没用（\(why)）：\(DreamText.line(headline, 60))")
            headline = ""
        }
        if headline.isEmpty || headline.count > 120 || headline.firstMatch(of: #/\d+\s*件/#) != nil {
            if let first = todo.first { headline = "最要紧的是「\(first.title)」：\(first.point.isEmpty ? first.stopped : first.point)" }
            else if let w = work.filter({ $0.result != nil }).max(by: { $0.weight < $1.weight }), let r = w.result { headline = "「\(w.title)」" + r }
            else if let m = today.first { headline = "「\(m.title)」\(m.change)" + (today.count > 1 ? "，还有别的事项也动了" : "") }
            else if !done.isEmpty { headline = "没有要你接着办的，「\(done[0].title)」办完了" }
            else { headline = tracking.isEmpty ? "都收尾了" : "在跟的事今天都没动" }
        }
        var report = DailyReport(name: input.name, date: plan.now, headline: headline, today: today, todo: todo, done: done, tracking: tracking,
                                 memory: memory, checks: checks, skills: skills, stats: stats, brief: brief, notes: notes, replaced: input.replaced,
                                 weekly: nil, cardLimit: input.budget.cardLimit)
        report.groups = groups
        report.taskIdeas = ideas
        report.projects = projects
        report.inbox = inbox
        report.inboxScanned = inboxScanned
        report.inboxSince = plan.inboxSince
        // 对话卡片上那几句：模型写的过了把关才用，没过的原因只进运行明细（没写的不记：兜底照样是句子）
        if let raw = out.say {
            if let why = DreamSayRules.sayProblem(raw) { report.notes.append("对话里那几句没用模型写的（\(why)），用了 TapKite 按事实拼的：\(DreamText.line(raw, 60))") }
            else { report.say = raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        // 几件事揉成了一条（「A、B、C 等几件」）：不硬拆，照原样列，明细里记一笔
        for t in report.work.map(\.title) + todo.map(\.title) + done.map(\.title) where DreamSayRules.mergedTitle(t) {
            report.notes.append("「\(DreamText.line(t, 30))」像是几件事写成了一条，照原样列了")
        }
        let summary = "要你接着办 \(todo.count) 件 · 今天做了 \(report.work.count) 件 · 办完 \(done.count) 件"
        var meta = ReportMeta(kind: .daily, name: input.name, date: plan.now, conversation: nil, session: nil, headline: headline,
                              summary: summary, stats: stats, notes: report.notes, replaced: input.replaced?.name, weekly: nil,
                              todo: todo.map { ReportTodoLine(title: $0.title, conversation: $0.conversation, matter: $0.matter, stopped: $0.stopped, point: $0.point,
                                                              progress: $0.progress, next: $0.resume, action: $0.action) },
                              done: done, touched: today.map(\.id))
        meta.brief = brief
        meta.matters = today.map { ReportMatterLine(id: $0.id, title: $0.title, change: $0.change, outcomeBefore: $0.outcomeBefore, outcome: $0.outcome, changed: $0.changed) }
        meta.work = report.work
        meta.projects = projects.isEmpty ? nil : projects
        meta.inbox = inboxScanned || !inbox.isEmpty ? inbox : nil
        if let n = plan.external?.stats.excluded[AgentScanStats.unverifiedProject], n > 0 { meta.unverifiedProjectSessions = n }
        return DreamWrapUpResult(report: report, meta: meta, displayed: displayed, held: held, verdicts: verdicts, doneMatters: ledger, problems: problems)
    }
}
