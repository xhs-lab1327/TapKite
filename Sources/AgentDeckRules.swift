import Foundation

/// 一摞里怎么排、待发的一批什么时候交出去（纯函数）
enum AgentDeckRules {
    /// 一摞里现在有哪几张（最上面的在前）：不能进的拿掉，新来的放进去 —— 确认类排在前面（但不顶掉最上面那张），别的放最后
    static func order(_ queue: [String], eligible: [String], isConfirm: (String) -> Bool) -> [String] {
        var out = queue.filter { eligible.contains($0) }
        let fresh = eligible.filter { !out.contains($0) }
        for id in fresh where isConfirm(id) {
            let after = out.lastIndex(where: isConfirm).map { $0 + 1 } ?? 0
            out.insert(id, at: min(out.isEmpty ? 0 : max(1, after), out.count))
        }
        return out + fresh.filter { !isConfirm($0) }
    }

    /// 又拍了一件：撤销期重新计时，但从第一件算最多等 undoMax；window = 从现在起还有多久
    static func undoWindow(first: TimeInterval, now: TimeInterval, timing: AgentShellTiming) -> (due: TimeInterval, window: TimeInterval) {
        let due = min(now + timing.undo, first + timing.undoMax)
        return (due, max(0.05, due - now))
    }
}
