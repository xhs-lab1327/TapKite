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
}
