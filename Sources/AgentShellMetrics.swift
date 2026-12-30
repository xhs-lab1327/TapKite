import Cocoa

// MARK: - 参数

enum AgentShellMetrics {
    static let column: CGFloat = 360
    /// 窗口四周留的透明边（确认卡的琥珀光晕画在块外约 20pt；阴影是窗口服务器画的，不占这里）
    static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)
    static let gap: CGFloat = 8
    static let row: CGFloat = 44
    static let circle: CGFloat = 36
    static let capsule: CGFloat = 48
    static let maxHeightRatio: CGFloat = 0.76
    static let gapToPoint: CGFloat = 24
    static let screenMargin: CGFloat = 12
    static let railGap: CGFloat = 10
    /// 决策卡用完多久飞进「用过的」
    static let usedDelay: TimeInterval = 0.4
}

/// 一摞和交回 Agent 的几个时间（照稿里 UNDO_MS / UNDO_MAX、0.3 秒翻页、2 / 5 / 10 秒重试；测试里调短）
struct AgentShellTiming: Equatable {
    /// 一摞里拍了板，多久后交出去（这段时间里能撤销）；5 秒内又拍了别的就重新计时，但从第一件算最多等 undoMax
    var undo: TimeInterval = 5
    var undoMax: TimeInterval = 15
    /// 按下到翻到下一张
    var flip: TimeInterval = 0.3
    /// 交回 Agent 没回报 / 报了没成功：第 1、2、3 次自动重试前各等多久（空 = 不自动重试，第一次就标琥珀）
    var retries: [TimeInterval] = [2, 5, 10]
    /// 指针停在卡上算「在操作」：最近这么久里在它上面动过（停着不动的、触摸藏起来的指针不算）
    var hoverHold: TimeInterval = 2
    /// 没插成、复制了：「已复制，没找到能插入的地方」挂多久再换回「插入到 <App>」
    var insertNote: TimeInterval = 3
}

/// 一摞里拍过板的一件：「处理过 N 件」里的一行
final class AgentDeckRow {
    typealias Phase = AgentProcessedModel.Phase
    let id: String
    let key: String
    let action: AICardAction
    /// 补充的话（草稿换过语气）
    let extra: String?
    var phase: Phase = .pending
    /// 翻走了（按下 0.3 秒后）：这之前它还在一摞最上面，「处理过」里还没有这一行
    var shown = false
    /// 重试时那一行的小字（「网络超时 · 2 秒后自动重试」「自动重试第 1 次…」）
    var note: String?

    init(id: String, key: String, action: AICardAction, extra: String?) {
        self.id = id
        self.key = key
        self.action = action
        self.extra = extra
    }
}
