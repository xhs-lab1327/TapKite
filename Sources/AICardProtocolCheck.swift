// AICardProtocolCheck.swift — 卡片的校验：是哪种卡、哪些不能用（→ .invalid）、少了的补上、一次回复几张画布
import Foundation

enum AICardCheck {
    /// 这张卡不能用：reason 说哪里不对
    struct Bad: Error { let reason: String }

    /// 是哪种卡；认不出、猜不出就抛 Bad
    static func type(of o: CardJSON) throws -> AICardType {
        if let t = o["type", "kind"]?.text {
            // 不认识的 type 但带着积木 / 画布：当视图卡（{"type":"chart","blocks":[…]}）
            // 别的不认识的 type（实际遇到过 "table" + rows）：看内容猜，猜得出就照画，不把整张卡丢掉
            guard let known = cardType(t) ?? (hasViewContent(o) ? .view : nil) ?? guessType(o) else { throw AICardCheck.Bad(reason: "不认识的卡片类型「\(t)」") }
            return known
        } else if let guessed = guessType(o) {
            return guessed
        } else {
            throw AICardCheck.Bad(reason: "卡片缺少 type")
        }
    }

    /// 字段都收完以后补齐（视图卡不走这里）
    static func finished(_ card: AICard) -> AICard {
        var c = card
        if !c.tones.indices.contains(c.defaultTone) { c.defaultTone = 0 }
        // 确认卡得有一个能按下去「确认」的按钮：Agent 有时只给了「还要改」「不用了」，用户想同意却没处按 → TapKite 补一个放最前面
        if c.type == .confirm, !c.actions.contains(where: { $0.style == .primary || $0.kind == .allow }) {
            let t = c.title.isEmpty ? "这张确认卡" : "「\(c.title)」"
            c.actions.insert(AICardAction(title: "确认", kind: .agent, style: .primary, say: "用户确认了\(t)：照卡片上写的做", busy: "处理中…", done: "已确认"), at: 0)
        }
        return c
    }

    private static func cardType(_ s: String) -> AICardType? {
        let t = s.lowercased()
        if let known = AICardType(rawValue: t) { return known }
        switch t {
        case "calendar", "cal", "schedule": return .event
        case "objects", "file", "files", "mail", "email": return .object
        case "todo", "todos", "checklist": return .list
        case "number", "numbers", "stat", "stats", "chart": return .metric
        case "text", "reply": return .draft
        case "options", "pick", "choose": return .choice
        case "confirmation", "approve", "approval": return .confirm
        case "change", "changes", "patch": return .diff
        case "visual", "viz", "visualization", "graph", "canvas", "blocks", "views", "flow", "flowchart", "diagram", "dag": return .view
        default: return nil
        }
    }

    /// 带着积木 / 画布（视图卡的内容）
    private static func hasViewContent(_ o: CardJSON) -> Bool {
        if o["blocks", "components"]?.list != nil { return true }
        if o["canvas"]?.isObject == true { return true }
        // 关系图：{"flow": {...}}，或者 nodes / edges 直接写在卡片上
        if o["flow", "flowchart", "diagram"] != nil || o["nodes"]?.list != nil || o["edges"]?.list != nil { return true }
        return o["html", "svg"]?.text != nil
    }

    /// 没写 type：看内容猜
    private static func guessType(_ o: CardJSON) -> AICardType? {
        if hasViewContent(o) { return .view }
        if o["options", "opts", "choices"] != nil { return .choice }
        if o["event", "ev", "date"] != nil { return .event }
        if o["bars", "big"] != nil { return .metric }
        if o["tones"] != nil { return .draft }
        if o["diff"] != nil { return .diff }
        if o["kv"] != nil { return .confirm }
        if o["rows", "items"] != nil { return .object }
        if o["images", "image"] != nil { return .object }
        return nil
    }
}

extension AICardProtocol {
    /// 一次回复最多几张画布（设计：1 张；多的只显示 alt，账本里告诉 Agent）
    static let maxCanvasesPerReply = 1

    /// 这张新到的卡是不是多出来的画布：earlier = 这一段回答里已经到了的卡（按先后；同 id 的是更新，不算）
    static func canvasOverLimit(_ c: AICard, earlier: [AICard]) -> Bool {
        guard c.view?.isCanvas == true else { return false }
        return earlier.filter { $0.id != c.id && $0.view?.isCanvas == true }.count >= maxCanvasesPerReply
    }
}
