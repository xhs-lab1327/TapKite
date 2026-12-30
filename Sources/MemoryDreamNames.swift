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
}
