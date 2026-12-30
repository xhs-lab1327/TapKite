// AICardViewSnap.swift — 判断卡片要不要重画
import Cocoa

/// 判断要不要重画：卡片、状态里界面用得到的、模式和几个标记
struct AICardSnap: Equatable {
    var card: AICard
    var selected: Int?
    var picked: [Int]
    var done: Set<String>
    var busy: Set<String>
    var missing: Set<String>
    var failed: String?
    var statusLine: String?
    var statusWarn: Bool
    var tone: Int?
    var dropped: String?
    var stale: Bool
    var changes: [String]
    var mode: AICardView.Mode
    var previousRound: Bool
    var collapsible: Bool
    var ignorable: Bool
    var tonesOpen: Bool
    var changesOpen: Bool
    var openRows: Set<Int>
    var lastFired: String?
    var pendingCard: AICard?
    var pendingLine: String?
    var pendingDrop: String?
    var recheck: Bool
    var retryNote: String?
    var retried: Int
    var canvasLimited: Bool
    var updatedAt: Date?
    var talked: Bool
    var canvasNote: String?
    var canvasBlockNote: String?
    var history: Int
    var viewing: Int?
    var links: [String: AICardLinkMark]
    var sessionless: Bool
    var canHandOff: Bool
}
