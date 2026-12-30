// 后台整理的规则拆出去以后，MemoryDream 上原来的名字：照样能用，一句转给现在的主人。新代码直接找主人，这里只减不加
import Foundation

extension MemoryDream {
    typealias Facts = DreamFacts
    typealias CarryMark = DreamCarryMark
    typealias CarryBrief = DreamCarryBrief
    typealias CarryItem = DreamCarryItem
    typealias CarryVerdict = DreamCarryVerdict
    static let quoteLimit = DreamText.quoteLimit
    static func whole(_ s: String) -> String { DreamText.whole(s) }
    static func quote(_ s: String, _ n: Int = quoteLimit) -> String { DreamText.quote(s, n) }
    static func chatMatter(_ c: ConversationRecord) -> String? { DreamFactRules.chatMatter(c) }
    static func facts(_ c: ConversationRecord) -> Facts { DreamFactRules.facts(c) }
    static func nextAction(_ f: Facts) -> DreamNextAction { DreamFactRules.nextAction(f) }
    static func toAgentVoice(_ s: String) -> String { DreamFactRules.toAgentVoice(s) }
    static func resumeMessage(title: String, facts: Facts, line: ReportTodoLine?) -> String {
        DreamFactRules.resumeMessage(title: title, facts: facts, line: line)
    }
    static func isCurrent(_ m: CarryMark, _ c: ConversationRecord, _ f: Facts) -> Bool { DreamCarryRules.isCurrent(m, c, f) }
    static func openItems(_ all: [ConversationRecord], marks: [String: CarryMark], since: Date, now: Date) -> [CarryItem] {
        DreamCarryRules.openItems(all, marks: marks, since: since, now: now, skip: skipApps)
    }
    static func nextMarks(_ marks: [String: CarryMark], all: [ConversationRecord], displayed: [CarryItem], held: [CarryItem],
                          verdicts: [UUID: CarryVerdict], now: Date) -> [String: CarryMark] {
        DreamCarryRules.nextMarks(marks, all: all, displayed: displayed, held: held, verdicts: verdicts, now: now)
    }
    static func dismissing(_ marks: [String: CarryMark], _ c: ConversationRecord, now: Date) -> [String: CarryMark] {
        DreamCarryRules.dismissing(marks, c, now: now)
    }
    static func undismissing(_ marks: [String: CarryMark], _ id: UUID) -> [String: CarryMark] { DreamCarryRules.undismissing(marks, id) }
    static func carryLabel(shown: Date, now: Date) -> String { DreamCarryRules.carryLabel(shown: shown, now: now) }

    typealias State = DreamState
    typealias TaskIdeaMark = DreamTaskIdeaMark
    static var stateURL: URL { DreamStateStore.stateURL }
    static var legacyStateURL: URL { DreamStateStore.legacyStateURL }
    static var stateDecoder: JSONDecoder { DreamStateStore.stateDecoder }
    static var stateEncoder: JSONEncoder { DreamStateStore.stateEncoder }
    static func readState() -> State { DreamStateStore.readState() }
    static func writeState(_ s: State) { DreamStateStore.writeState(s) }

    typealias DismissedRef = DreamDismissedRef
    typealias DreamPlan = DreamRoundPlan
    typealias TidyTarget = DreamTidyTarget
    typealias TidyResult = DreamTidyResult
    typealias CandidateSweep = DreamCandidateSweep
    static func plan(all: [ConversationRecord], state st: State, matters: [Matter], now: Date, budget: DreamBudget,
                     reports: ReportStore?, external: AgentActivity? = nil, inbox: Bool = true) -> DreamPlan {
        DreamPlanRules.plan(all: all, state: st, matters: matters, now: now, budget: budget,
                            hadDaily: { !(reports?.metas(.daily, from: $0, to: $1).isEmpty ?? true) }, external: external, inbox: inbox, skip: skipApps)
    }
    static func pickAgent(preferred: RewriteAgent, failed: [String], candidates: [RewriteAgent] = [.claude, .codex],
                          usable: (RewriteAgent) -> Bool) -> RewriteAgent {
        DreamRunRules.pickAgent(preferred: preferred, failed: failed, candidates: candidates, usable: usable)
    }
    static func switchRemark(used: RewriteAgent, preferred: RewriteAgent?) -> String? { DreamRunRules.switchRemark(used: used, preferred: preferred) }
    static func failed(_ old: DreamAttempts?, why: String, preflight: Bool, now: Date, calendar: Calendar = .current, agent: String? = nil) -> DreamAttempts {
        DreamRunRules.failed(old, why: why, preflight: preflight, now: now, calendar: calendar, agent: agent)
    }
    static func ideaKey(_ raw: String, index: Int) -> String { DreamTidyRules.ideaKey(raw, index: index) }
    static func taskIdeas(_ raw: [DreamTaskIdea], past: [TaskIdeaMark], existing: [String], budget: DreamBudget, notes: inout [String]) -> [DreamTaskIdea] {
        DreamTidyRules.taskIdeas(raw, past: past, existing: existing, budget: budget, notes: &notes)
    }
    static func tidyTargets(dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [TidyTarget] { DreamMemoryFiles.tidyTargets(dir: dir, budget: budget) }
    static func candidateSweep(dir: URL = AgentMemory.memoryDir, asked: [String], now: Date, budget: DreamBudget) -> CandidateSweep {
        DreamMemoryFiles.candidateSweep(dir: dir, asked: asked, now: now, budget: budget)
    }
    static func tidyOutcome(_ targets: [TidyTarget], kept: [String: String], dir: URL = AgentMemory.memoryDir, budget: DreamBudget) -> [TidyResult] {
        DreamMemoryFiles.tidyOutcome(targets, kept: kept, dir: dir, budget: budget)
    }
    static func tidyNotes(_ results: [TidyResult], sweep: CandidateSweep, nowFiles: [String]) -> [String] {
        DreamTidyRules.tidyNotes(results, sweep: sweep, nowFiles: nowFiles)
    }
    static func tidyBrief(_ results: [TidyResult], sweep: CandidateSweep) -> [String] { DreamTidyRules.tidyBrief(results, sweep: sweep) }

    static let agentsFile = DreamLists.agentsFile
    static let tidyFile = DreamLists.tidyFile
    static func digest(_ c: ConversationRecord) -> String { DreamLists.digest(c) }
    static func weekIndex(_ all: [ConversationRecord], now: Date) -> String { DreamLists.weekIndex(all, now: now, skip: skipApps) }
    static func pendingList(_ plan: DreamPlan, files: [UUID: String]) -> String { DreamLists.pendingList(plan, files: files) }
    static func dueList(_ plan: DreamPlan) -> String { DreamLists.dueList(plan) }
    static func ideasList(_ plan: DreamPlan) -> String { DreamLists.ideasList(plan) }
    static func tidyList(_ plan: DreamPlan) -> String? { DreamLists.tidyList(plan).map(AgentMemory.located) }
    static func makeRunDirectory(stamp: String) throws -> URL { try DreamMaterials.makeRunDirectory(stamp: stamp) }
    static func discardAgentsFile(in dir: URL) { DreamMaterials.discardAgentsFile(in: dir) }
    static func prepare(_ plan: DreamPlan, dir: URL, all: [ConversationRecord]) -> (written: Int, earlier: Int, files: [UUID: String], agentsReady: Bool) {
        DreamMaterials.prepare(plan, dir: dir, all: all, skip: skipApps)
    }
    static func prompt(dir: String, plan: DreamPlan, budget: DreamBudget) -> String { DreamPrompt.prompt(dir: dir, plan: plan, budget: budget) }

    typealias DreamOutput = DreamHandback
    static func gaps(plan: DreamPlan, output: String?, after: [String: Matter], memoryDir: URL = AgentMemory.memoryDir,
                     budget: DreamBudget = DreamBudget()) -> [String] {
        DreamFinishRules.gaps(plan: plan, output: output, after: after, budget: budget, chars: DreamMemoryFiles.counter(memoryDir))
    }
    static func uncheckedDue(plan: DreamPlan, checks: [String], after: [String: Matter]) -> [Matter] {
        DreamFinishRules.uncheckedDue(plan: plan, checks: checks, after: after)
    }
    static func nudge(_ gaps: [String]) -> String { DreamFinishRules.nudge(gaps) }

    typealias DreamConcludeInput = DreamWrapUpInput
    typealias DreamConcludeResult = DreamWrapUpResult
    static let learningPrefix = DreamRunNotes.learningPrefix
    static func conclude(_ input: DreamConcludeInput) -> DreamConcludeResult { DreamWrapUp.conclude(input, reads: DreamMemoryFiles.reads()) }
    static func convRef(_ c: ConversationRecord, exists: Bool = true) -> DreamConvRef { DreamWorkRules.convRef(c, exists: exists) }
    static func digestIndex(_ raw: String, count: Int) -> Int? { DreamWorkRules.digestIndex(raw, count: count) }
    static func workItems(_ given: [DreamOutput.Work], fresh: [ConversationRecord], todo: [DreamTodo], after: [String: Matter],
                          exists: (UUID) -> Bool, limit: Int, matterOf: (String?, ConversationRecord) -> (String, String)?,
                          notes: inout [String], withoutAgent: Bool = false, trivial: Set<UUID> = []) -> [DreamWork] {
        DreamWorkRules.workItems(given, fresh: fresh, todo: todo, after: after, exists: exists, limit: limit, matterOf: matterOf,
                                 notes: &notes, withoutAgent: withoutAgent, trivial: trivial)
    }
    static func workGroups(_ work: [DreamWork], today: [DreamMatterToday]) -> [DreamWorkGroup] { DreamWorkRules.workGroups(work, today: today) }
    static func fallbackChange(_ added: [MatterProgress], created: Bool) -> String { DreamWorkRules.fallbackChange(added, created: created) }
    static func prose(_ r: DailyReport) -> String { DreamSayRules.prose(r) }
    static func fallbackSay(_ r: DailyReport) -> String { DreamSayRules.fallbackSay(r) }
    static func bestSentence(_ r: DailyReport) -> String? { DreamSayRules.bestSentence(r) }
    static func sayProblem(_ raw: String) -> String? { DreamSayRules.sayProblem(raw) }
    static func mergedTitle(_ t: String) -> Bool { DreamSayRules.mergedTitle(t) }
    static func memoryChanges(nameStatus: String) -> (memories: Int, files: Int) { DreamRunNotes.memoryChanges(nameStatus: nameStatus) }
    static func memoryFiles(nameStatus: String) -> [(status: String, path: String)] { DreamRunNotes.memoryFiles(nameStatus: nameStatus) }
    static func candidateChanges(learningDiff: String) -> Int { DreamRunNotes.candidateChanges(learningDiff: learningDiff) }
    static func candidateFiles(learningDiff: String) -> [(status: String, path: String)] { DreamRunNotes.candidateFiles(learningDiff: learningDiff) }
    static func memoryLines(_ given: [DreamMemoryLine], convs: [[String]], files: [(status: String, path: String)], fresh: [ConversationRecord],
                            record: (UUID) -> ConversationRecord?, exists: (UUID) -> Bool, dir: URL = AgentMemory.memoryDir,
                            tidied: [TidyResult] = [], adopted: [String] = [], notes: inout [String]) -> [DreamMemoryLine] {
        DreamRunNotes.memoryLines(given, convs: convs, files: files, fresh: fresh, record: record, exists: exists, read: DreamMemoryFiles.reader(dir),
                                  tidied: tidied, adopted: adopted, notes: &notes)
    }
    static func memoryName(_ url: URL) -> String? { DreamRunNotes.memoryName((try? String(contentsOf: url, encoding: .utf8)) ?? "") }
    static func ledgerBasis(_ lines: [DreamMemoryLine]) -> [String: [MemorySourceBasis]] { DreamRunNotes.ledgerBasis(lines) }
    static func draftChanges(before: [String: Date], after: [String: Date]) -> (new: [String], updated: [String]) {
        DreamRunNotes.draftChanges(before: before, after: after)
    }
    static func undoCard(base: String, head: String, files: Int, newDrafts: [String], counted: Bool) -> String? {
        DreamRunNotes.undoCard(base: base, head: head, files: files, newDrafts: newDrafts, counted: counted, displayRoot: AgentMemory.displayRoot)
    }
    static func runLine(_ s: DreamStats) -> String { DreamRunNotes.runLine(s) }
    static func deliveryProblem(_ s: String?) -> String? { DreamProjectRules.deliveryProblem(s) }
    static func projectItems(_ given: [DreamOutput.Project], activity: AgentActivity?, after: [String: Matter], notes: inout [String]) -> [DreamProject] {
        DreamProjectRules.projectItems(given, activity: activity, after: after, notes: &notes)
    }
    static func projectExclusionNotice(_ count: Int?) -> String? { DreamProjectRules.projectExclusionNotice(count) }
    static func projectNotes(_ a: AgentActivity?) -> [String] { DreamProjectRules.projectNotes(a) }
    static func projectLogLine(_ a: AgentActivity) -> String { DreamProjectRules.projectLogLine(a) }
    static func projectOffLimits(_ c: AgentSessionsConfig, skipped: [String] = [], matters: [Matter], home: String = NSHomeDirectory()) -> [String] {
        DreamProjectRules.projectOffLimits(c, skipped: skipped, matters: matters, home: home)
    }

    typealias DreamDelivery = DreamDelivered
    static func draftSnapshot() -> [String: Date] { DreamInspector.draftSnapshot() }
    static func repairMatters(before: [String: Matter], fresh: [ConversationRecord], store: MatterStore) -> [String] {
        DreamInspector.repairMatters(before: before, fresh: fresh, store: store)
    }
    @discardableResult
    static func markChecked(_ names: [String], today: String, store: MatterStore) -> [String] {
        DreamInspector.markChecked(names, today: today, store: store)
    }
    static func measure(stamp: String, base: String, drafts: [String: Date], before: [String: Matter], after: [String: Matter], matters: MatterStore,
                        uses: [DreamToolUse], scope: DreamScope, digests: Int, earlier: Int)
        -> (stats: DreamStats, memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, head: String) {
        DreamInspector.measure(stamp: stamp, base: base, drafts: drafts, before: before, after: after, matters: matters,
                               uses: uses, scope: scope, digests: digests, earlier: earlier)
    }
    static func deliver(plan: DreamPlan, output: String?, before: [String: Matter], after: [String: Matter], stats: DreamStats,
                        memoryFiles: [(status: String, path: String)], drafts: [String: String], undo: String?, session: String?,
                        agent: RewriteAgent?, state: State, history: History, store: ReportStore, budget: DreamBudget,
                        withoutAgent: Bool, now: Date, repairs: [String] = [], remarks: [String] = [],
                        beforeSave: () throws -> Bool) rethrows -> DreamDelivery {
        try DreamPublisher.deliver(plan: plan, output: output, before: before, after: after, stats: stats, memoryFiles: memoryFiles, drafts: drafts,
                                   undo: undo, session: session, agent: agent, state: state, history: history, store: store, budget: budget,
                                   withoutAgent: withoutAgent, now: now, repairs: repairs, remarks: remarks, beforeSave: beforeSave)
    }

    static func scope(privateDirectory: ACPPrivateDirectory, offLimits: [String] = []) -> DreamScope {
        DreamRound.scope(privateDirectory: privateDirectory, offLimits: offLimits)
    }
}
