// AgentRailLegacyPlan.swift — 卡片栏的旧排法（摊开 / 收起 / 摞起 / 两列）的纯规则：排出哪些块、什么顺序、各在哪、多高。
// 应用里已经是卡片夹（AgentFolder.swift），只有 AnswerDemo 还走这里；要删旧排法时，AgentRailLegacy*.swift 一起删
import Foundation

/// 结果卡怎么排：一列（含「收起」的一行行）/ 摞成一摞（第几张在最上面）/ 往里扩成两列
enum AgentRailLayout: Equatable { case list, pile(top: Int), two }

/// 列里的一块（卡片、标注按卡片 id 认）
enum AgentRailLegacyBlock: Equatable {
    case card(String)
    /// 一摞要你拍板的 / 它摊开时上面那一行「还有 N 件要你拍板 · 收起」
    case deck, deckSpread
    /// 「处理过 N 件」/ 点开看的那一行的原卡（只读）
    case processed, openRow
    /// 摞起的结果卡 / 两列时外面那列的「N 张结果卡摊在左边 · 收成一摞」
    case pile, spread
    case leftBehind
    /// 「用过的」一节 / 点开看的那张（只读）
    case used, openUsed
    /// 卡片下面的标注
    case note(String)
}

/// 外面那列（一列时就是它）、里面那列从上到下各排哪些块
struct AgentRailLegacyPlan: Equatable {
    struct Input {
        /// 权限确认卡 + 决策卡
        var top: [String] = []
        /// 一摞要你拍板的（最上面那张在前）；nil = 没有
        var deck: [String]?
        var deckSpread = false
        var results: [String] = []
        var layout = AgentRailLayout.list
        var processed = false
        var openRow = false
        var leftBehind = false
        var used = false
        var openUsed = false
        /// 写了标注的卡（按写的先后）
        var notes: [String] = []
    }

    private(set) var outer: [AgentRailLegacyBlock] = []
    private(set) var inner: [AgentRailLegacyBlock] = []
    /// 一摞（叠着时）最上面那张
    private(set) var deckTop: String?
    /// 摞起时最上面那张是结果卡里的第几张
    private(set) var pileIndex: Int?
    /// 卡片不在栏里、单独排着的标注
    private(set) var orphans: Set<String> = []

    init(_ m: Input) {
        outer = m.top.map { .card($0) }
        // 一摞要你拍板的：叠着（最上面那张 + 后面露边角）或摊开（全部整张）；下面是「处理过 N 件」
        if let d = m.deck, let first = d.first {
            if m.deckSpread {
                outer.append(.deckSpread)
                outer += d.map { .card($0) }
            } else {
                deckTop = first
                outer.append(.deck)
            }
        }
        if m.processed {
            outer.append(.processed)
            if m.openRow { outer.append(.openRow) }
        }
        var pileTop: String?
        switch m.layout {
        case .two:
            outer.append(.spread)
            inner = m.results.map { .card($0) }
        case .pile(let i):
            let k = min(max(0, i), m.results.count - 1)
            pileIndex = k
            pileTop = m.results[k]
            outer.append(.pile)
        case .list:
            outer += m.results.map { .card($0) }
        }
        // 留在上一轮的几张：跟在结果卡后面（两列时在外面那列）、「用过的」前面
        if m.leftBehind { outer.append(.leftBehind) }
        if m.used { outer.append(.used) }
        if m.openUsed { outer.append(.openUsed) }
        // 卡片下面的标注：跟在它那张卡后面（摞着的跟在那一摞后面）；卡片不在栏里的单独排在「用过的」前面
        for id in m.notes {
            func host(_ list: [AgentRailLegacyBlock]) -> Int? {
                if let i = list.firstIndex(of: .card(id)) { return i }
                if pileTop == id, let i = list.firstIndex(of: .pile) { return i }
                if deckTop == id, let i = list.firstIndex(of: .deck) { return i }
                return nil
            }
            if let i = host(inner) { inner.insert(.note(id), at: i + 1) }
            else if let i = host(outer) { outer.insert(.note(id), at: i + 1) }
            else {
                orphans.insert(id)
                outer.insert(.note(id), at: outer.firstIndex(of: .used) ?? outer.count)
            }
        }
    }

    /// 刚用完的决策卡：上一次在栏里（was）、现在不在（now）、进了「用过的」
    static func justUsed(_ used: [String], was: [String], now: [String]) -> [String] {
        used.filter { was.contains($0) && !now.contains($0) }
    }

    /// 结果卡那摞换了最上面那张：往后翻 1，往前翻 -1（原来那张不在了也算往后）
    static func pileTurn(from old: String, to k: Int, in ids: [String]) -> CGFloat {
        let oi = ids.firstIndex(of: old)
        return (oi.map { k > $0 } ?? true) ? 1 : -1
    }

    /// 要你拍板的那摞换了最上面那张。稍后 / 忽略：旧的那张掀开、塞回后面（1）；撤销回来的（旧的还在一摞里、新的是刚撤销的）反着来（-1）
    static func deckTurn(from old: String, to new: String, deck: [String], was: [String]) -> CGFloat {
        deck.contains(old) && !was.contains(new) ? -1 : 1
    }
}

/// 旧排法的尺寸和位置（块有多高由视图量好给进来）
enum AgentRailLegacyGeometry {
    private static let width = AgentRailGeometry.width
    private static let margin = AgentRailGeometry.margin
    /// 两列时里面那列
    static let innerWidth: CGFloat = 340
    static let columnGap: CGFloat = 8
    static var twoWidth: CGFloat { width + columnGap + innerWidth }
    static let headerHeight: CGFloat = 44
    static let noticeHeight: CGFloat = 42
    static let gap: CGFloat = 8

    /// 两列放得下吗（中间一列 + 间距 + 728）
    static func twoRoom(visible vis: CGRect, column: CGFloat) -> Bool {
        vis.width - 24 >= column + 10 + twoWidth
    }

    /// 一列块加上之间的缝多高
    static func column(_ heights: [CGFloat]) -> CGFloat {
        guard !heights.isEmpty else { return 0 }
        return heights.reduce(CGFloat(0), +) + CGFloat(heights.count - 1) * gap
    }

    /// 栏头 + 两列里高的那列 + 底边那条
    static func content(body: CGFloat, header: Bool, notice: Bool) -> CGFloat {
        var h = body
        if header { h = headerHeight + (body > 0 ? gap + body : 0) }
        if notice { h += (h > 0 ? gap : 0) + noticeHeight }
        return h
    }

    /// 两列：放右边时里面那列在左（挨着中间一列），放左边时在右
    static func columnX(two: Bool, side: AgentRailSide) -> (outer: CGFloat, inner: CGFloat) {
        guard two else { return (0, 0) }
        return side == .right ? (innerWidth + columnGap, 0) : (0, width + columnGap)
    }

    /// 滚动区从哪到哪：从栏头下面到底边那条上面；没有底边那条时到临时大框（shown）的底。off：真正的顶边在临时大框里往下多少
    static func body(off: CGFloat, frameHeight: CGFloat, shownHeight: CGFloat, header: Bool, notice: Bool) -> (top: CGFloat, bottom: CGFloat) {
        (off + (header ? headerHeight + gap : 0), notice ? off + frameHeight - (noticeHeight + gap) : shownHeight)
    }

    /// 各块在文档里排到哪（文档上面、左边留出窗口的边）
    static func frames(_ heights: [CGFloat], width w: CGFloat) -> [CGRect] {
        var y = margin.top
        return heights.map { h in
            defer { y += h + gap }
            return CGRect(x: margin.left, y: y, width: w, height: h)
        }
    }

    /// 一块露没露出来：在滚动区里露出 ≥ 60pt（或它的 60%）；没露出来时是不是在看得见的范围上面
    static func shown(_ f: CGRect, visible vis: CGRect) -> (visible: Bool, above: Bool) {
        let lo = vis.minY + margin.top, hi = vis.maxY - margin.bottom
        let overlap = min(f.maxY, hi) - max(f.minY, lo)
        let visible = f.height > 0 && overlap >= min(60, f.height * 0.6)
        return (visible, !visible && f.midY < lo)
    }

    /// 要看到这一块得滚到哪（已经整块看得见就是现在的位置）：在上面 → 顶边对齐（让开渐隐）；在下面 → 放得下就底边对齐，放不下顶边对齐
    static func revealY(_ f: CGRect, visible vis: CGRect, docHeight: CGFloat) -> CGFloat {
        let m = margin
        let fadeTop: CGFloat = 18, fadeBottom: CGFloat = 34
        let lo = vis.minY + m.top, hi = vis.maxY - m.bottom
        let room = hi - lo
        var y = vis.minY
        if f.minY < lo + (vis.minY > 1 ? fadeTop : 0) { y = f.minY - m.top - fadeTop }
        else if f.maxY > hi { y = f.height + fadeTop + fadeBottom <= room ? f.maxY + m.bottom + fadeBottom - vis.height : f.minY - m.top - fadeTop }
        let maxY = max(0, docHeight - vis.height)
        return min(max(0, y), maxY)
    }
}
