// AICardViewBody.swift — 正文怎么往下排：每种卡一个 fill，各在自己的文件里
import Cocoa

/// 画一张卡的正文要知道的：卡片、状态、卡片自己管的几样小状态，和点了以后报给谁（卡片给，都不攥住卡片）
struct AICardBodyContext {
    let card: AICard
    let state: AICardState
    /// 用过的点开看、翻到以前的一版：只能看
    let readOnly: Bool
    /// 在看以前的一版
    let oldVersion: Bool
    let tonesOpen: Bool
    /// 清单里灰字展开着的那几行
    let openRows: Set<Int>
    /// 按状态做好的按钮（样子和能不能按见 AICardViewRules.button）
    let button: (_ key: String, _ action: AICardAction) -> AICButton
    let row: (Int, AICardRow) -> AICRowLook
    let onFold: (Int) -> Void
    let setTonesOpen: (Bool) -> Void
    let onTone: (Int) -> Void
    let onSelectOption: (Int) -> Void
    let onReopen: () -> Void
    let onNoneHint: () -> Void
}

/// 正文一项一项往下排：每一项和上一项的间距；next = 下一项该隔多远
struct AICardBody {
    private(set) var items: [(item: AICItem, gap: CGFloat)] = []
    var next: CGFloat

    mutating func add(_ item: AICItem, gap: CGFloat) { items.append((item, gap)) }

    /// 按卡片种类摆正文（视图卡的正文归 AICViewHost）
    mutating func fill(_ x: AICardBodyContext) {
        switch x.card.type {
        case .event: AICEventBody.fill(&self, x)
        case .object, .list: AICRowsBody.fill(&self, x)
        case .metric: AICMetricBody.fill(&self, x)
        case .draft: AICDraftBody.fill(&self, x)
        case .choice: AICChoiceBody.fill(&self, x)
        case .confirm: AICConfirmBody.fill(&self, x)
        case .diff: AICDiffBody.fill(&self, x)
        case .view: break
        }
    }
}
