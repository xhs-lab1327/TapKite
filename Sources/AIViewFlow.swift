// AIViewFlow.swift — 关系图积木的排版（纯函数，只依赖 Foundation + CoreGraphics 的几何类型，不碰 AppKit：协议测试也编它）
//
// Agent 只说节点和连线（AIViewFlow，解析在 AIViewSpec.swift），这里算每个节点的框、每条线的路径、标注和分组框的位置；
// 画在 AIViewFlowView.swift。量字交给调用方（AIFlowMetrics.measure）：界面用 NSAttributedString 量，测试用固定字宽，结果可复现。
//
// 对外 API
// - AIFlowLayout.make(flow, width:, metrics:) -> AIFlowLayout?    width 是积木的宽（约 348）；节点为空或宽度小得离谱时 nil（视图显示 alt）
//     nodes[i]：第 i 个节点的框（和 flow.nodes 同下标）；edges：每条线的折线（原来的起点 → 原来的终点，箭头画在最后一点）和标注的框；
//     groups：分组框和标题的位置；size：整张图的大小（宽 = width，内容居中）；direction：实际用的方向；notes：退而求其次的地方
// - AIFlowLayout.textHeights：节点里标题、小字各占多高（视图照这个画字，和排版量的一致）
//
// 做法：分层布局（Sugiyama 那一套，按 12 个节点的规模写得直白，不追求最优）
// 1. 去环：先从只出不进的节点、再按节点顺序深搜，回到栈上的边反过来参与分层（画的时候照原方向，箭头在原来的终点）
// 2. 分层：最长路径；只出不进的节点挪到紧挨着它最近的后继上面（半路汇进来的输入不会被拉到最顶上、拖一根长线）；
//    孤立节点：有分组的跟着组员，整组都孤立的一组占一层，其余放进节点最少的那层
// 3. 一层放不下（节点都缩到最窄还超宽）：挪一个到下一层，后继跟着往下推
// 4. 跨层的边在中间每层放一个虚节点：线从同层节点之间的空当穿过去，不穿框
// 5. 排序：重心法上下来回扫 + 相邻交换，留交叉最少的那次；同组的在每层挨着、组和组的左右顺序每层一样（框才不会交叉）
// 6. 横向：同层相邻的「至少隔多远」、分组框的左右边也当变量，全是差分约束；先靠左排一遍看放不放得下，
//    再逐个变量往邻居的加权平均挪（虚节点权重大，长线尽量直；回边权重很小，免得把主线拉歪；分组框每轮先松开再收紧，组员才挪得动），
//    挨紧的一串整块挪（单个挪不动时）；然后试着把差几十点就对齐的上下两个框对齐（总偏差变小才收），虚节点串拉成一条竖道，最后整体居中。
//    带标注的线：右边的邻居先让出标注的宽度（排不下就不留再排一遍）
// 7. 纵向：每层高 = 这层最高的节点（同层的框一样高）；层间距按这一段要几条横线（轨道）、有没有标注、分组框的边和标题来定
// 8. 连线：圆角折线。每段层间先竖下来、在自己的轨道上横过去、再竖进下一层；同一段里横线区间重叠、又不共起点也不共终点的分到不同轨道
//    （一条轨道要么是同一个口的分叉、要么是同一个口的汇合，虚线实线不共），轨道上下顺序取交叉最少的排列；
//    反向的边、和实线同口的虚线从节点中线偏右的口进出，不叠在一起；只有一条线的口滑到上下两个框重叠处，直着下去不出小台阶
// 9. 标注：在这条线经过的层间空当里挑位置（竖线旁边、横线底下），打分：压到别的线最重，离别的线比离自己的近（看不出是谁的）、
//    骑在分组框边上次之，再加上离起点的远近；层间距事先按标注的高度留够，所以标注不会落到节点框里
// dir: right 时整套在转置的坐标里算（层是列，o 轴是竖的）；横着放不下就改竖着画；分组让宽度放不下时去掉分组框（notes 里各记一句）
import Foundation
import CoreGraphics

/// 排版要量的几种字
enum AIFlowText { case title, sub, label, group }

/// 排版要的尺寸：量字的函数 + 几个间距（视图和测试共用一套常量）
struct AIFlowMetrics {
    /// 一段字在最大宽度 maxWidth 里折行后的大小（maxWidth = .greatestFiniteMagnitude 表示不折行）
    var measure: (String, AIFlowText, CGFloat) -> CGSize
    var nodePadX: CGFloat = 10
    var nodePadY: CGFloat = 7
    var subGap: CGFloat = 2
    var titleLines = 3
    var subLines = 2
    var minNodeW: CGFloat = 56
    var maxNodeW: CGFloat = 148
    /// 横着排时一列最宽（列多了放不下）
    var maxNodeWRight: CGFloat = 116
    /// 短标题（这么宽以内）不折行：四个字折成「订单服」「务」很难看，宁可把这一层拆成两层
    var noWrapW: CGFloat = 92
    var nodeGap: CGFloat = 14
    /// 穿过这一层的线和旁边的东西至少隔多远
    var laneGap: CGFloat = 9
    var minBand: CGFloat = 26
    var trackGap: CGFloat = 8
    /// 从节点出来到第一条轨道（留出圆角）
    var trackLead: CGFloat = 8
    var groupPad: CGFloat = 8
    var groupGap: CGFloat = 10
    var labelPadX: CGFloat = 4
    var labelPadY: CGFloat = 1.5
    var labelMaxW: CGFloat = 96
    var arrow: CGFloat = 6
    /// 反向的边（环上的回边）进出口离中线多远
    var backPort: CGFloat = 14

    init(measure: @escaping (String, AIFlowText, CGFloat) -> CGSize) { self.measure = measure }
}

/// 一张关系图的排版结果（坐标翻转：y 往下，原点在积木左上角）
struct AIFlowLayout: Equatable {
    struct Edge: Equatable {
        /// flow.edges 的下标
        var index: Int
        /// 原来的起点 → 原来的终点；相邻两点要么同 x 要么同 y（圆角折线），箭头画在最后一点
        var points: [CGPoint]
        var label: CGRect?
        var dashed: Bool
        /// 分层时反过来了（环上的回边）
        var reversed: Bool
    }
    struct Group: Equatable {
        var title: String
        var frame: CGRect
        var titleFrame: CGRect
        /// 标题躲不开穿过去的线（画的时候垫个底色）
        var titleOverLine: Bool
    }
    var size: CGSize
    var nodes: [CGRect]
    var edges: [Edge]
    var groups: [Group]
    var direction: AIViewFlow.Direction
    var notes: [String] = []

    /// 节点里标题、小字各占多高（内容宽 innerW；标题最多 3 行、小字最多 2 行）
    static func textHeights(_ n: AIViewFlow.Node, innerW: CGFloat, metrics m: AIFlowMetrics) -> (title: CGFloat, sub: CGFloat) {
        let w = max(10, innerW)
        // 最多几行的高：量「国\n国\n国」（行距只在行和行之间，不能拿一行的高去乘）
        func cap(_ k: AIFlowText, _ lines: Int) -> CGFloat {
            ceil(m.measure(Array(repeating: "国", count: max(1, lines)).joined(separator: "\n"), k, .greatestFiniteMagnitude).height)
        }
        let t = min(ceil(m.measure(n.title, .title, w).height), cap(.title, m.titleLines))
        guard let s = n.sub, !s.isEmpty else { return (t, 0) }
        return (t, min(ceil(m.measure(s, .sub, w).height), cap(.sub, m.subLines)))
    }

    static func make(_ flow: AIViewFlow, width: CGFloat, metrics: AIFlowMetrics) -> AIFlowLayout? {
        guard !flow.nodes.isEmpty, width >= 120 else { return nil }
        var notes: [String] = []
        var dir = flow.dir
        var groups = flow.nodes.contains { $0.group != nil }
        for _ in 0..<3 {
            if var r = FlowEngine(flow, width: width, m: metrics, dir: dir, groups: groups).run() {
                r.notes = notes + r.notes
                return r
            }
            if dir == .right { dir = .down; notes.append("横着放不下，改成竖着画"); continue }
            if groups { groups = false; notes.append("分组放不下，没画分组框"); continue }
            break
        }
        return nil
    }
}

// MARK: - 排版

/// 一次排版（一个方向、画不画分组）。坐标系：o 是同层排开的方向（竖排时是 x），r 是层的方向（竖排时是 y）
private final class FlowEngine {
    let flow: AIViewFlow
    let W: CGFloat
    let m: AIFlowMetrics
    let dir: AIViewFlow.Direction
    let useGroups: Bool
    let n: Int

    /// 去掉自环、重复以后参与排版的边：(起点, 终点, flow.edges 的下标)
    var E: [(a: Int, b: Int, idx: Int)] = []
    var rev: [Bool] = []
    var rank: [Int] = []
    var groupOf: [Int] = []
    var groupTitles: [String] = []

    // 节点尺寸：o 向（竖排时是宽）、r 向（竖排时是高）
    var natW: [CGFloat] = []
    var minW: [CGFloat] = []
    var nodeW: [CGFloat] = []

    // 层里的东西：真节点（下标 0..<n）、虚节点、分组占位
    struct Item { var node: Int; var edge: Int; var group: Int; var rank: Int; var size: CGFloat; var placeholder: Bool }
    var items: [Item] = []
    var layers: [[Int]] = []
    var chains: [[Int]] = []          // 每条边（E 的下标）从分层的起点到终点经过的 item
    var up: [[Int]] = [], down: [[Int]] = []
    var groupOrder: [Int] = []        // 组 → 左右顺序

    // 横向坐标
    var x: [CGFloat] = []             // item 的中心；之后是分组的左右边
    var gL: [Int] = [], gR: [Int] = []

    // 纵向
    var rowSize: [CGFloat] = []
    var rowStart: [CGFloat] = []
    var band: [CGFloat] = []
    var lead: CGFloat = 0, trail: CGFloat = 0

    var cache: [String: CGSize] = [:]

    init(_ flow: AIViewFlow, width: CGFloat, m: AIFlowMetrics, dir: AIViewFlow.Direction, groups: Bool) {
        self.flow = flow
        W = width
        self.m = m
        self.dir = dir
        useGroups = groups
        n = flow.nodes.count
    }

    func measure(_ s: String, _ k: AIFlowText, _ w: CGFloat) -> CGSize {
        let key = "\(k)|\(w > 1e5 ? -1 : Int(w * 2))|" + s
        if let c = cache[key] { return c }
        let r = m.measure(s, k, w)
        cache[key] = r
        return r
    }

    var down_: Bool { dir == .down }
    var oLimit: CGFloat { down_ ? W : 1e5 }

    // MARK: 入口

    func run() -> AIFlowLayout? {
        prepareEdges()
        breakCycles()
        assignRanks()
        prepareGroups()
        sizeNodes()
        if down_ { splitCrowdedLayers() }
        buildItems()
        order()
        if dir == .right {
            // 列宽先定（标注、分组的边也算进层间距）；横着放不下 → nil，外面改竖着画
            setRightColumns()
        }
        // 先给标注留出地方排；放不下就不留（标注照样找空当），再不行（分组让几层互相牵制）节点都缩到最窄，还不行外面去掉分组框
        if !(placeO(labelRoom: true) || placeO(labelRoom: false)) {
            guard useGroups, down_ else { return nil }
            nodeW = minW
            for i in items.indices where items[i].node >= 0 { items[i].size = nodeW[items[i].node] }
            guard placeO(labelRoom: false) else { return nil }
        }
        return finish()
    }

    // MARK: 1. 边、去环

    func prepareEdges() {
        var seen = Set<[Int]>()
        for (i, e) in flow.edges.enumerated() {
            guard e.from != e.to, flow.nodes.indices.contains(e.from), flow.nodes.indices.contains(e.to) else { continue }
            guard seen.insert([e.from, e.to]).inserted else { continue }
            E.append((e.from, e.to, i))
        }
        rev = Array(repeating: false, count: E.count)
    }

    /// 深搜：先从只出不进的节点（流程的入口）开始，再按节点顺序；回到栈上的边是回边，反过来参与分层
    func breakCycles() {
        var outs = Array(repeating: [Int](), count: n)
        var indeg = Array(repeating: 0, count: n)
        for (k, e) in E.enumerated() { outs[e.a].append(k); indeg[e.b] += 1 }
        var state = Array(repeating: 0, count: n)   // 0 没去过、1 在栈上、2 走完了
        func dfs(_ u: Int) {
            state[u] = 1
            for k in outs[u] {
                let v = E[k].b
                if state[v] == 1 { rev[k] = true } else if state[v] == 0 { dfs(v) }
            }
            state[u] = 2
        }
        for u in 0..<n where indeg[u] == 0 && state[u] == 0 { dfs(u) }
        for u in 0..<n where state[u] == 0 { dfs(u) }
    }

    /// 分层用的方向（回边反过来）
    func dag(_ k: Int) -> (a: Int, b: Int) { rev[k] ? (E[k].b, E[k].a) : (E[k].a, E[k].b) }

    // MARK: 2. 分层

    func assignRanks() {
        rank = Array(repeating: 0, count: n)
        var preds = Array(repeating: [Int](), count: n), succs = Array(repeating: [Int](), count: n)
        for k in E.indices { let (a, b) = dag(k); succs[a].append(b); preds[b].append(a) }
        // 拓扑序（Kahn）+ 最长路径
        var indeg = preds.map(\.count)
        var queue = (0..<n).filter { indeg[$0] == 0 }
        var topo: [Int] = []
        while !queue.isEmpty {
            let u = queue.removeFirst()
            topo.append(u)
            for v in succs[u] { indeg[v] -= 1; if indeg[v] == 0 { queue.append(v) } }
        }
        for u in topo { for v in succs[u] { rank[v] = max(rank[v], rank[u] + 1) } }
        // 只出不进的：挪到紧挨着最近的后继
        for u in topo.reversed() where preds[u].isEmpty && !succs[u].isEmpty {
            rank[u] = max(0, (succs[u].map { rank[$0] }.min() ?? 1) - 1)
        }
        // 孤立节点
        let isolated = (0..<n).filter { preds[$0].isEmpty && succs[$0].isEmpty }
        let connected = Set(0..<n).subtracting(isolated)
        func count(at r: Int) -> Int { connected.filter { rank[$0] == r }.count }
        var maxRank = connected.map { rank[$0] }.max() ?? -1
        var groupRow: [String: Int] = [:]
        var looseRow: Int?
        for u in isolated {
            if let g = flow.nodes[u].group, useGroups {
                let mates = connected.filter { flow.nodes[$0].group == g }
                if !mates.isEmpty {
                    // 跟着组员：组员所在的层里节点最少的那层
                    let ranks = Set(mates.map { rank[$0] })
                    rank[u] = ranks.min { count(at: $0) < count(at: $1) || (count(at: $0) == count(at: $1) && $0 < $1) }!
                    continue
                }
                // 整组都孤立：一组占一层（排在有连线的下面）
                if let r = groupRow[g] { rank[u] = r; continue }
                maxRank += 1
                groupRow[g] = maxRank
                rank[u] = maxRank
                continue
            }
            // 没分组的孤立节点：在流程下面单独一行（放在第一层旁边会被看成并列的起点）；整张图都没有连线时就从第一行排起
            if connected.isEmpty && groupRow.isEmpty { rank[u] = 0; continue }
            if looseRow == nil { maxRank += 1; looseRow = maxRank }
            rank[u] = looseRow!
        }
        let lo = rank.min() ?? 0
        rank = rank.map { $0 - lo }
    }

    /// 后继至少比前驱低一层（挪过节点以后）
    func pushDown() {
        for _ in 0..<(n + 1) {
            var changed = false
            for k in E.indices {
                let (a, b) = dag(k)
                if rank[b] < rank[a] + 1 { rank[b] = rank[a] + 1; changed = true }
            }
            if !changed { break }
        }
    }

    func prepareGroups() {
        groupOf = Array(repeating: -1, count: n)
        guard useGroups else { return }
        for (i, node) in flow.nodes.enumerated() {
            guard let g = node.group else { continue }
            if let k = groupTitles.firstIndex(of: g) { groupOf[i] = k } else { groupTitles.append(g); groupOf[i] = groupTitles.count - 1 }
        }
    }

    // MARK: 3. 节点尺寸、拆太挤的层

    func titleW(_ i: Int) -> CGFloat { ceil(measure(flow.nodes[i].title, .title, .greatestFiniteMagnitude).width) }

    func sizeNodes() {
        let maxW = down_ ? m.maxNodeW : m.maxNodeWRight
        natW = (0..<n).map { i in
            let tw = titleW(i)
            let sw = flow.nodes[i].sub.map { ceil(measure($0, .sub, .greatestFiniteMagnitude).width) } ?? 0
            return min(maxW, max(m.minNodeW, max(tw, sw) + m.nodePadX * 2))
        }
        minW = (0..<n).map { i in
            let tw = titleW(i) + m.nodePadX * 2
            // 短标题不折；长的最多折 3 行
            let w = tw <= m.noWrapW ? tw : max(84, ceil(titleW(i) / CGFloat(m.titleLines)) + m.nodePadX * 2 + 8)
            return min(natW[i], max(m.minNodeW, w))
        }
        nodeW = natW
    }

    /// 节点在宽 w 时的高
    func nodeH(_ i: Int, _ w: CGFloat) -> CGFloat {
        let t = AIFlowLayout.textHeights(flow.nodes[i], innerW: w - m.nodePadX * 2, metrics: m)
        return ceil(m.nodePadY * 2 + t.title + (t.sub > 0 ? m.subGap + t.sub : 0))
    }

    func groupTitleSize(_ g: Int) -> CGSize {
        let s = measure(groupTitles[g], .group, .greatestFiniteMagnitude)
        return CGSize(width: min(140, ceil(s.width)), height: ceil(s.height))
    }

    /// 这一层最窄要多宽（按顺序未知估：虚节点各占一条缝、每个组加两边的边距）
    func minLayerWidth(_ r: Int) -> CGFloat {
        let reals = (0..<n).filter { rank[$0] == r }
        var w = reals.reduce(0) { $0 + minW[$1] } + CGFloat(max(0, reals.count - 1)) * m.nodeGap
        var dummies = 0
        for k in E.indices { let (a, b) = dag(k); if rank[a] < r && r < rank[b] { dummies += 1 } }
        w += CGFloat(dummies) * (m.laneGap + 2)
        let gs = Set(reals.map { groupOf[$0] }.filter { $0 >= 0 })
        w += CGFloat(gs.count) * (m.groupPad * 2 + m.groupGap)
        return w
    }

    func splitCrowdedLayers() {
        var preds = Array(repeating: 0, count: n)
        for k in E.indices { preds[dag(k).b] += 1 }
        for _ in 0..<(n * 3) {
            let top = rank.max() ?? 0
            guard let r = (0...top).first(where: { minLayerWidth($0) > W }) else { break }
            let reals = (0..<n).filter { rank[$0] == r }
            guard reals.count > 1 else { break }
            // 先挪不靠上一层的（入口、孤立的），再挪入边少的；一样的挪后写的
            let pick = reals.max { a, b in (preds[a], -a) > (preds[b], -b) }!
            rank[pick] += 1
            pushDown()
        }
        // 每层的宽：太挤就把节点缩窄（折行），从最宽的先缩
        for r in 0...(rank.max() ?? 0) {
            let reals = (0..<n).filter { rank[$0] == r }
            var over = layerWidth(r) - W
            while over > 0.5 {
                guard let i = reals.filter({ nodeW[$0] > minW[$0] + 0.5 }).max(by: { nodeW[$0] < nodeW[$1] }) else { break }
                let cut = min(ceil(over), nodeW[i] - minW[i])
                nodeW[i] -= cut
                over -= cut
            }
        }
    }

    func layerWidth(_ r: Int) -> CGFloat {
        let reals = (0..<n).filter { rank[$0] == r }
        return minLayerWidth(r) - reals.reduce(0) { $0 + minW[$1] } + reals.reduce(0) { $0 + nodeW[$1] }
    }

    /// 横着排：每列一样宽（这一列最宽的节点），放不下就一起缩
    func setRightColumns() {
        let L = layers.count
        var col = (0..<L).map { r in layers[r].filter { items[$0].node >= 0 }.map { natW[items[$0].node] }.max() ?? 0 }
        let est = estimateBands().reduce(0, +) + lead + trail
        let total = col.reduce(0, +) + est
        if total > W {
            let room = W - est
            let shrinkable = col.reduce(0) { $0 + max(0, $1 - m.minNodeW) }
            let need = total - W
            if shrinkable > 0 && room > 0 {
                let k = min(1, need / shrinkable)
                col = col.map { $0 - max(0, $0 - m.minNodeW) * k }
            }
        }
        for r in 0..<L { for it in layers[r] where items[it].node >= 0 { nodeW[items[it].node] = floor(col[r]) } }
        // 节点在 o 向（竖着）的大小 = 高
        for i in items.indices where items[i].node >= 0 { items[i].size = nodeH(items[i].node, nodeW[items[i].node]) }
    }

    // MARK: 4. 层里的东西

    func buildItems() {
        let L = (rank.max() ?? 0) + 1
        items = (0..<n).map { i in
            Item(node: i, edge: -1, group: groupOf[i], rank: rank[i], size: down_ ? nodeW[i] : nodeH(i, nodeW[i]), placeholder: false)
        }
        chains = []
        for k in E.indices {
            let (a, b) = dag(k)
            var c = [a]
            let g = groupOf[a] >= 0 && groupOf[a] == groupOf[b] ? groupOf[a] : -1
            if rank[b] - rank[a] > 1 {
                for r in (rank[a] + 1)..<rank[b] {
                    items.append(Item(node: -1, edge: k, group: g, rank: r, size: 0, placeholder: false))
                    c.append(items.count - 1)
                }
            }
            c.append(b)
            chains.append(c)
        }
        // 分组跨的层里没有组员的：放个占位（分组框从这层穿过去，别的东西得在框外）
        for g in groupTitles.indices {
            let rs = items.filter { $0.group == g }.map(\.rank)
            guard let r0 = rs.min(), let r1 = rs.max() else { continue }
            for r in r0...r1 where !rs.contains(r) {
                items.append(Item(node: -1, edge: -1, group: g, rank: r, size: 0, placeholder: true))
            }
        }
        layers = Array(repeating: [], count: L)
        up = Array(repeating: [], count: items.count)
        down = Array(repeating: [], count: items.count)
        for c in chains { for j in 1..<c.count { down[c[j - 1]].append(c[j]); up[c[j]].append(c[j - 1]) } }
        // 起始顺序：真节点按写的顺序，虚节点按它那条边，占位放最后
        func key(_ i: Int) -> (Int, Int, Int) {
            let it = items[i]
            if it.node >= 0 { return (0, it.node, 0) }
            if it.placeholder { return (2, it.group, 0) }
            return (1, E[it.edge].a, E[it.edge].b)
        }
        for i in items.indices { layers[items[i].rank].append(i) }
        for r in 0..<L { layers[r].sort { key($0) < key($1) } }
        groupOrder = Array(groupTitles.indices)
        for r in 0..<L { layers[r] = groupify(layers[r]) }
    }

    // MARK: 5. 排序

    /// 同组的挨着放（组内保持现在的先后），组和组按 groupOrder；不在组里的留在原来大致的位置
    func groupify(_ layer: [Int]) -> [Int] {
        guard !groupTitles.isEmpty else { return layer }
        var units: [(key: Double, items: [Int], group: Int)] = []
        var members: [Int: [Int]] = [:]
        for (p, i) in layer.enumerated() {
            let g = items[i].group
            if g < 0 { units.append((Double(p), [i], -1)) } else { members[g, default: []].append(i) }
        }
        for (g, ms) in members {
            let ps = ms.compactMap { layer.firstIndex(of: $0) }
            units.append((Double(ps.reduce(0, +)) / Double(ps.count) + Double(g) * 1e-4, ms, g))
        }
        units.sort { $0.key < $1.key }
        // 组的位置按 groupOrder 重新分配
        let slots = units.indices.filter { units[$0].group >= 0 }
        let gs = slots.map { units[$0] }.sorted { groupOrder[$0.group] < groupOrder[$1.group] }
        for (s, u) in zip(slots, gs) { units[s] = u }
        return units.flatMap(\.items)
    }

    func positions() -> [Int] {
        var pos = Array(repeating: 0, count: items.count)
        for l in layers { for (p, i) in l.enumerated() { pos[i] = p } }
        return pos
    }

    func crossings() -> Int {
        let pos = positions()
        var total = 0
        for r in 0..<max(0, layers.count - 1) {
            var segs: [(Int, Int)] = []
            for i in layers[r] { for j in down[i] { segs.append((pos[i], pos[j])) } }
            for a in 0..<segs.count { for b in (a + 1)..<max(a + 1, segs.count) {
                if (segs[a].0 - segs[b].0) * (segs[a].1 - segs[b].1) < 0 { total += 1 }
            } }
        }
        return total
    }

    func order() {
        guard layers.count > 0 else { return }
        var best = layers, bestC = crossings()
        for iter in 0..<12 {
            if iter % 2 == 0 {
                for r in 1..<max(1, layers.count) { sortLayer(r, by: up, pos: positions()) }
            } else {
                for r in stride(from: layers.count - 2, through: 0, by: -1) { sortLayer(r, by: down, pos: positions()) }
            }
            transpose()
            updateGroupOrder()
            let c = crossings()
            if c < bestC { bestC = c; best = layers }
            if bestC == 0 { break }
        }
        layers = best
        // 排好以后组的顺序照最后的样子记下（横向约束要用）
        updateGroupOrder()
    }

    /// 按邻居的平均位置排；没有邻居的留在原来的格子里
    func sortLayer(_ r: Int, by nb: [[Int]], pos: [Int]) {
        let layer = layers[r]
        var movable: [(Double, Int)] = []
        var slots: [Int] = []
        var out = layer
        for (p, i) in layer.enumerated() where !nb[i].isEmpty {
            let b = Double(nb[i].reduce(0) { $0 + pos[$1] }) / Double(nb[i].count)
            movable.append((b + Double(p) * 1e-3, i))
            slots.append(p)
        }
        movable.sort { $0.0 < $1.0 }
        for (s, mv) in zip(slots, movable) { out[s] = mv.1 }
        layers[r] = groupify(out)
    }

    /// 相邻两个换一下交叉更少就换（同组的、或都不在组里的才换，免得把组拆开）
    func transpose() {
        for _ in 0..<4 {
            var improved = false
            for r in layers.indices {
                guard layers[r].count > 1 else { continue }
                for p in 0..<(layers[r].count - 1) {
                    let a = layers[r][p], b = layers[r][p + 1]
                    guard items[a].group == items[b].group else { continue }
                    let pos = positions()
                    func cross(_ l: Int, _ rgt: Int) -> Int {
                        var c = 0
                        for nb in [up, down] { for u in nb[l] { for v in nb[rgt] where pos[u] > pos[v] { c += 1 } } }
                        return c
                    }
                    if cross(b, a) < cross(a, b) { layers[r].swapAt(p, p + 1); improved = true }
                }
            }
            if !improved { break }
        }
    }

    func updateGroupOrder() {
        guard groupTitles.count > 1 else { return }
        var sum = Array(repeating: 0.0, count: groupTitles.count), cnt = Array(repeating: 0.0, count: groupTitles.count)
        for l in layers {
            for (p, i) in l.enumerated() where items[i].group >= 0 {
                sum[items[i].group] += Double(p) / Double(max(1, l.count - 1)); cnt[items[i].group] += 1
            }
        }
        let sorted = groupTitles.indices.sorted { a, b in
            let ka = cnt[a] > 0 ? sum[a] / cnt[a] : 0, kb = cnt[b] > 0 ? sum[b] / cnt[b] : 0
            return ka != kb ? ka < kb : groupOrder[a] < groupOrder[b]
        }
        for (k, g) in sorted.enumerated() { groupOrder[g] = k }
        for r in layers.indices { layers[r] = groupify(layers[r]) }
    }

    // MARK: 6. 横向（o 向）坐标：差分约束

    struct Con { var a: Int; var b: Int; var d: CGFloat }   // x[b] ≥ x[a] + d
    var cons: [Con] = []
    var lb: [CGFloat] = [], ub: [CGFloat] = []

    enum Kind { case node, dummy, groupEdge, groupInside }

    var groupPadOStart: CGFloat { down_ ? m.groupPad : m.groupPad + (groupTitles.isEmpty ? 0 : groupTitleSize(0).height) + 4 }
    var groupPadOEnd: CGFloat { m.groupPad }

    func placeO(labelRoom: Bool) -> Bool {
        let V = items.count + groupTitles.count * 2
        gL = groupTitles.indices.map { items.count + $0 * 2 }
        gR = groupTitles.indices.map { items.count + $0 * 2 + 1 }
        lb = Array(repeating: 0, count: V)
        ub = Array(repeating: oLimit, count: V)
        cons = []
        for layer in layers {
            var prev: (v: Int, off: CGFloat, kind: Kind)?
            var open = -1
            func emit(_ v: Int, _ leftOff: CGFloat, _ kind: Kind) {
                if let p = prev {
                    let gap: CGFloat
                    switch (p.kind, kind) {
                    case (.groupInside, _): gap = 0
                    case (.groupEdge, _), (_, .groupEdge): gap = m.groupGap
                    case (.dummy, _), (_, .dummy): gap = m.laneGap
                    default: gap = m.nodeGap
                    }
                    cons.append(Con(a: p.v, b: v, d: p.off + gap - leftOff))
                } else {
                    lb[v] = max(lb[v], -leftOff)
                }
            }
            func close(_ g: Int) {
                if let p = prev, p.kind == .groupInside, p.v == gL[g] { cons.append(Con(a: gL[g], b: gR[g], d: groupPadOStart + groupPadOEnd)) }
                else if let p = prev { cons.append(Con(a: p.v, b: gR[g], d: p.off + groupPadOEnd)) }
                prev = (gR[g], 0, .groupEdge)
            }
            for i in layer {
                let it = items[i]
                if it.group != open {
                    if open >= 0 { close(open) }
                    if it.group >= 0 { emit(gL[it.group], 0, .groupEdge); prev = (gL[it.group], groupPadOStart, .groupInside) }
                    open = it.group
                }
                if it.placeholder { continue }
                let kind: Kind = it.node >= 0 ? .node : .dummy
                emit(i, -it.size / 2, kind)
                prev = (i, it.size / 2, kind)
            }
            if open >= 0 { close(open) }
            if let p = prev { ub[p.v] = min(ub[p.v], oLimit - p.off) }
        }
        // 分组框至少放得下标题（竖排：标题在框顶上那条里，横着占宽）
        for g in groupTitles.indices {
            let need = down_ ? groupTitleSize(g).width + 16 : groupPadOStart + groupPadOEnd
            cons.append(Con(a: gL[g], b: gR[g], d: need))
        }
        // 组里面的连线带标注（竖排）：标注挨着竖线放在右边，框的右边要留出地方，不然标注只能跨在框线上或者跑到框外
        if down_ && !groupTitles.isEmpty {
            for (k, e) in E.enumerated() {
                guard let t = flow.edges[e.idx].label, !t.isEmpty, groupOf[e.a] >= 0, groupOf[e.a] == groupOf[e.b] else { continue }
                let c = chains[k], g = groupOf[e.a]
                let b = rev[k] ? c[c.count - 1] : c[1]
                let lw = ceil(measure(t, .label, m.labelMaxW).width) + m.labelPadX * 2
                cons.append(Con(a: b, b: gR[g], d: 5 + lw + 4))
            }
        }
        // 带标注的线（竖排）：标注挨着终点那头的竖线放在右边，右边的邻居让出标注的宽度，标注才不会夹在两条线中间分不清是谁的。
        // 几条线汇进同一个口的不留（标注放在起点那头、轨道上面；给起点那层留地方会把整层撑开、上下几层跟着错位）
        if labelRoom && down_ {
            for (k, e) in E.enumerated() {
                guard let t = flow.edges[e.idx].label, !t.isEmpty else { continue }
                let c = chains[k]
                let b = rev[k] ? c[c.count - 1] : c[1]
                // 回边的口是自己的（偏右那个），汇不汇合都挨着它放；正向的汇合不留
                if !rev[k] && chains.enumerated().contains(where: { j, cc in j != k && (cc.firstIndex(of: b) ?? 0) > 0 }) { continue }
                let anchor = b
                let seq = layers[items[anchor].rank].filter { !items[$0].placeholder }
                guard let p = seq.firstIndex(of: anchor), p + 1 < seq.count, items[seq[p + 1]].group == items[anchor].group else { continue }
                let next = seq[p + 1]
                let lw = ceil(measure(t, .label, m.labelMaxW).width) + m.labelPadX * 2
                let off = rev[k] && items[anchor].node >= 0 ? min(m.backPort, items[anchor].size / 4) : 0
                cons.append(Con(a: anchor, b: next, d: off + 5 + lw + 6 + items[next].size / 2))
            }
        }
        // 先靠左排一遍：放不下就失败（外面退而求其次）
        x = lb
        var changed = true
        for _ in 0...(V + 1) where changed {
            changed = false
            for c in cons where x[c.b] < x[c.a] + c.d - 1e-6 { x[c.b] = x[c.a] + c.d; changed = true }
        }
        if changed { return false }   // 约束成环（组的顺序乱了），不该发生
        for v in 0..<V where x[v] > ub[v] + 0.01 { return false }
        optimizeO(V)
        // 整体居中（竖排）/ 从 0 开始（横排）
        var lo = CGFloat.infinity, hi = -CGFloat.infinity
        for (i, it) in items.enumerated() where !it.placeholder { lo = min(lo, x[i] - it.size / 2); hi = max(hi, x[i] + it.size / 2) }
        for g in groupTitles.indices { lo = min(lo, x[gL[g]]); hi = max(hi, x[gR[g]]) }
        let shift = down_ ? (W - (hi - lo)) / 2 - lo : -lo
        for v in 0..<V { x[v] = snap(x[v] + shift) }
        return true
    }

    /// 逐个变量往邻居的加权平均挪（夹在约束允许的范围里）。分组框每轮先松开（组员挪得动）再收紧（框贴着组员）
    func optimizeO(_ V: Int) {
        var ins = Array(repeating: [Int](), count: V), outs = Array(repeating: [Int](), count: V)
        for (k, c) in cons.enumerated() { ins[c.b].append(k); outs[c.a].append(k) }
        func lo(_ v: Int) -> CGFloat { ins[v].reduce(lb[v]) { max($0, x[cons[$1].a] + cons[$1].d) } }
        func hi(_ v: Int) -> CGFloat { outs[v].reduce(ub[v]) { min($0, x[cons[$1].b] - cons[$1].d) } }
        let movable = items.indices.filter { !items[$0].placeholder }
        // 邻居的权重：虚节点之间 8、虚节点和真节点 2、真节点之间 1（长线尽量直）。回边那条链几乎不拉真节点
        // （主干先对齐成一列，回边跟着绕在旁边；拉多了主干会左右错开成锯齿），它自己的虚节点之间照样要直
        var nbW = Array(repeating: [Int: CGFloat](), count: items.count)
        for (k, c) in chains.enumerated() {
            for j in 1..<c.count {
                let a = c[j - 1], b = c[j]
                let da = items[a].node < 0, db = items[b].node < 0
                let w: CGFloat = da && db ? 8 : (da || db ? (rev[k] ? 0.05 : 2) : (rev[k] ? 0.1 : 1))
                nbW[a][b, default: 0] += w
                nbW[b][a, default: 0] += w
            }
        }
        // 排好序：每次求和的顺序一样，结果可复现
        let nbs = nbW.map { $0.sorted { $0.key < $1.key } }
        /// 想去哪、这股力多大
        func desire(_ v: Int) -> (CGFloat, CGFloat)? {
            var s: CGFloat = 0, w: CGFloat = 0
            for (u, k) in nbs[v] { s += k * x[u]; w += k }
            // 竖排时真节点都轻轻往中间拉一点：几块互不相连的（一条流程 + 下面一行孤立的）各自居中，不挤在左边；
            // 孤立的只有这一股力。虚节点不拉（回边的虚节点往中间挤会把主干推歪）；横排不拉（竖着没有边界）
            // 孤立的按宽度加权：一行宽窄不一的整体挪到中间时，按框（而不是中心点）居中
            if down_ && items[v].node >= 0 { let c: CGFloat = w == 0 ? items[v].size / 56 : 0.02; s += c * oLimit / 2; w += c }
            return w > 0 ? (s / w, w) : nil
        }
        // 同层直接相邻、中间没有分组框边的两个东西之间的「至少隔多远」
        var direct = [[Int]: CGFloat]()
        // 同一对之间可能有几条（间距、给标注留的地方），取最严的那条
        for c in cons where c.a < items.count && c.b < items.count { direct[[c.a, c.b]] = max(direct[[c.a, c.b]] ?? -.infinity, c.d) }
        let seqs = layers.map { $0.filter { !items[$0].placeholder } }
        // 一长串节点往邻居平均挪是扩散，收敛要「串长的平方」轮：每步多走一点（超松弛 1.6，夹在约束里不会出界），
        // 每轮很便宜，挪不动了就停
        for it in 0..<400 {
            for g in groupTitles.indices { x[gL[g]] = lo(gL[g]); x[gR[g]] = hi(gR[g]) }
            var moved: CGFloat = 0
            for v in (it % 2 == 0 ? movable : movable.reversed()) {
                guard let (d, _) = desire(v) else { continue }
                let a = lo(v), b = hi(v)
                let t = min(max(x[v] + 1.6 * (d - x[v]), a), max(a, b))
                moved = max(moved, abs(t - x[v]))
                x[v] = t
            }
            // 挤在一起的一串（彼此正好贴着）一个个挪会互相卡住（谁先占了中间另一个就只能靠边），整串按合力一起挪
            for seq in seqs where seq.count > 1 {
                var i = 0
                while i < seq.count {
                    var j = i
                    while j + 1 < seq.count, let d = direct[[seq[j], seq[j + 1]]], x[seq[j + 1]] - x[seq[j]] - d < 0.01 { j += 1 }
                    if j > i {
                        let run = Array(seq[i...j]), inRun = Set(run)
                        var f: CGFloat = 0, w: CGFloat = 0
                        for v in run { if let (d, k) = desire(v) { f += k * (d - x[v]); w += k } }
                        if w > 0 {
                            var sMin = -CGFloat.infinity, sMax = CGFloat.infinity
                            for v in run {
                                sMin = max(sMin, ins[v].filter { !inRun.contains(cons[$0].a) }.reduce(lb[v]) { max($0, x[cons[$1].a] + cons[$1].d) } - x[v])
                                sMax = min(sMax, outs[v].filter { !inRun.contains(cons[$0].b) }.reduce(ub[v]) { min($0, x[cons[$1].b] - cons[$1].d) } - x[v])
                            }
                            let s = min(max(f / w, min(0, sMin)), max(0, sMax))
                            if abs(s) > 1e-4 { for v in run { x[v] += s }; moved = max(moved, abs(s)) }
                        }
                    }
                    i = j + 1
                }
            }
            for g in groupTitles.indices { x[gL[g]] = hi(gL[g]); x[gR[g]] = lo(gR[g]) }
            if moved < 0.01 && it > 8 { break }
        }
        // 对齐：平方和最小是折中（两个上家的节点夹在中间，一排里只有一个上家的跟着偏），看着歪；
        // 每一排（贴在一起的一串，或者单个）在 64pt 以内挪一挪：能让更多的线变成直上直下、线的横向总偏差（绝对值）又没变大就挪，上下各扫一遍
        for pass in 0..<2 {
            for seq in (pass == 0 ? seqs : seqs.reversed()) where !seq.isEmpty {
                for g in groupTitles.indices { x[gL[g]] = lo(gL[g]); x[gR[g]] = hi(gR[g]) }
                var i = 0
                while i < seq.count {
                    var j = i
                    while j + 1 < seq.count, let d = direct[[seq[j], seq[j + 1]]], x[seq[j + 1]] - x[seq[j]] - d < 0.01 { j += 1 }
                    let run = Array(seq[i...j]), inRun = Set(run)
                    var sMin = -CGFloat.infinity, sMax = CGFloat.infinity
                    for v in run {
                        sMin = max(sMin, ins[v].filter { !inRun.contains(cons[$0].a) }.reduce(lb[v]) { max($0, x[cons[$1].a] + cons[$1].d) } - x[v])
                        sMax = min(sMax, outs[v].filter { !inRun.contains(cons[$0].b) }.reduce(ub[v]) { min($0, x[cons[$1].b] - cons[$1].d) } - x[v])
                    }
                    func aligned(_ s: CGFloat) -> CGFloat {
                        run.reduce(0) { acc, v in acc + nbs[v].filter { abs(x[$0.key] - x[v] - s) < 0.5 }.reduce(0) { $0 + $1.value } }
                    }
                    func spread(_ s: CGFloat) -> CGFloat {
                        run.reduce(0) { acc, v in acc + nbs[v].reduce(0) { $0 + $1.value * abs(x[$1.key] - x[v] - s) } }
                    }
                    let base = spread(0)
                    var best: (s: CGFloat, score: CGFloat, spread: CGFloat) = (0, aligned(0), base)
                    for v in run { for (u, _) in nbs[v] {
                        let s = x[u] - x[v]
                        guard abs(s) > 0.5, abs(s) <= 64, s >= sMin - 0.01, s <= sMax + 0.01 else { continue }
                        let sc = aligned(s), sp = spread(s)
                        // 总偏差得真的变小：一样大的不挪（对称的分叉挪了只是把一边拉直、另一边更斜）
                        guard sp < base - 0.5 else { continue }
                        if sc > best.score + 0.01 || (abs(sc - best.score) <= 0.01 && sc > 0 && sp < best.spread - 0.01) { best = (s, sc, sp) }
                    } }
                    if abs(best.s) > 0.01 { for v in run { x[v] += best.s } }
                    i = j + 1
                }
                for g in groupTitles.indices { x[gL[g]] = hi(gL[g]); x[gR[g]] = lo(gR[g]) }
            }
        }
        // 长线拉直：一条边中间的几个虚节点挑一个 x 排成一条竖线（约束允许的话），不留几点宽的小折
        for g in groupTitles.indices { x[gL[g]] = lo(gL[g]); x[gR[g]] = hi(gR[g]) }
        for c in chains where c.count > 3 {
            let ds = c.filter { items[$0].node < 0 }
            var bestT: CGFloat?, bestN = 0
            for t in Set(ds.map { x[$0] }).sorted() {
                let n = ds.filter { lo($0) - 0.01 <= t && t <= hi($0) + 0.01 }.count
                if n > bestN { bestN = n; bestT = t }
            }
            guard let t = bestT else { continue }
            for d in ds where lo(d) - 0.01 <= t && t <= hi(d) + 0.01 { x[d] = t }
        }
        for g in groupTitles.indices { x[gL[g]] = hi(gL[g]); x[gR[g]] = lo(gR[g]) }
    }

    // MARK: 7–9. 纵向、连线、标注

    /// 每段层间的一截：分层方向上从 a（第 r 层）到 b（第 r+1 层）
    struct Piece { var chain: Int; var a: Int; var b: Int; var oa: CGFloat; var ob: CGFloat; var track = -1
        var straight: Bool { abs(oa - ob) < 1.5 }
        var lo: CGFloat { min(oa, ob) }
        var hi: CGFloat { max(oa, ob) }
    }
    var pieces: [[Piece]] = []
    var trackCount: [Int] = []
    var labelBand: [Int: Int] = [:]     // E 的下标 → 标注放在哪段层间
    var labelSize: [Int: CGSize] = [:]  // 标注的大小（实际坐标里的宽高）

    /// 节点的进出口：回边从偏右（横排是偏下）的口进出
    func port(_ item: Int, chain k: Int) -> CGFloat {
        let it = items[item]
        guard it.node >= 0, offPort(item, chain: k) else { return x[item] }
        return x[item] + min(m.backPort, it.size / 4)
    }
    /// 这一头走偏右的口：回边；还有和实线同一个口进出的虚线（叠在实线上就看不出是虚的，比如几条实线汇进消息队列、另有一条虚线也进来）
    func offPort(_ item: Int, chain k: Int) -> Bool { rev[k] || dashedOff.contains([k, item]) }
    var dashedOff = Set<[Int]>()

    func groupRange(_ g: Int) -> (Int, Int)? {
        let rs = items.filter { $0.group == g }.map(\.rank)
        guard let a = rs.min(), let b = rs.max() else { return nil }
        return (a, b)
    }

    /// 分组框伸进层间的那一截（竖排：顶上多一条放标题）
    var groupPadRStart: CGFloat { down_ ? m.groupPad + (groupTitles.isEmpty ? 0 : groupTitleSize(0).height) + 4 : m.groupPad }
    var groupPadREnd: CGFloat { m.groupPad }

    func intrudeStart(_ r: Int) -> CGFloat { groupTitles.indices.contains { groupRange($0)?.0 == r } ? groupPadRStart : 0 }
    func intrudeEnd(_ r: Int) -> CGFloat { groupTitles.indices.contains { groupRange($0)?.1 == r } ? groupPadREnd : 0 }

    /// 标注在 r 向占多大（竖排：高；横排：宽）
    func labelR(_ s: CGSize) -> CGFloat { down_ ? s.height : s.width }
    func labelO(_ s: CGSize) -> CGFloat { down_ ? s.width : s.height }

    func prepareLabels() {
        for (k, e) in E.enumerated() {
            guard let t = flow.edges[e.idx].label, !t.isEmpty else { continue }
            let s = measure(t, .label, m.labelMaxW)
            labelSize[k] = CGSize(width: ceil(s.width) + m.labelPadX * 2, height: ceil(s.height) + m.labelPadY * 2)
            // 放在离原来起点最近的那段（回边是分层方向的最后一段）
            let c = chains[k]
            let first = items[c[0]].rank
            labelBand[k] = rev[k] ? items[c[c.count - 1]].rank - 1 : first
        }
    }

    /// 横排估层间距（还没排横向坐标，按每段都有一条轨道估）
    func estimateBands() -> [CGFloat] {
        prepareLabels()
        let L = layers.count
        lead = intrudeStart(0)
        trail = L > 0 ? intrudeEnd(L - 1) : 0
        return (0..<max(0, L - 1)).map { r in
            let lab = labelBand.filter { $0.value == r }.keys.map { labelR(labelSize[$0]!) }.max()
            let need = m.trackLead + (lab.map { $0 + 8 } ?? 0) + m.arrow + 6
            return max(m.minBand, need) + intrudeEnd(r) + intrudeStart(r + 1)
        }
    }

    func buildPieces() {
        let L = layers.count
        pieces = Array(repeating: [], count: max(0, L - 1))
        let dashed = { (k: Int) in self.flow.edges[self.E[k].idx].dashed }
        var solidAt = Set<[Int]>()   // [节点的 item, 0 出 / 1 进]
        for (k, c) in chains.enumerated() where !rev[k] && !dashed(k) { solidAt.insert([c[0], 0]); solidAt.insert([c[c.count - 1], 1]) }
        dashedOff = []
        // 只管跨一层的：跨好几层的中间那串是按节点中线排的，口挪开反而在末端多一个台阶、还压着实线
        for (k, c) in chains.enumerated() where !rev[k] && dashed(k) && c.count == 2 {
            if solidAt.contains([c[0], 0]) { dashedOff.insert([k, c[0]]) }
            if solidAt.contains([c[c.count - 1], 1]) { dashedOff.insert([k, c[c.count - 1]]) }
        }
        for (k, c) in chains.enumerated() {
            for j in 1..<c.count {
                let a = c[j - 1], b = c[j]
                pieces[items[a].rank].append(Piece(chain: k, a: a, b: b, oa: port(a, chain: k), ob: port(b, chain: k)))
            }
        }
        // 这一头的口只有这一条线（同一个口：正向的在中线、回边在偏右，分开数）：两个框横向有重叠就把口挪到重叠处直着下去，
        // 另一头是总线挪不了的，就只挪这一头去对准它——不出几点宽的小台阶。正向的口挪的时候躲开回边的口
        for r in pieces.indices {
            var outs = [[Int]: Int](), ins = [[Int]: Int]()
            var backA = Set<Int>(), backB = Set<Int>()
            for p in pieces[r] {
                let offA = offPort(p.a, chain: p.chain), offB = offPort(p.b, chain: p.chain)
                outs[[p.a, offA ? 1 : 0], default: 0] += 1
                ins[[p.b, offB ? 1 : 0], default: 0] += 1
                if offA { backA.insert(p.a) }
                if offB { backB.insert(p.b) }
            }
            for i in pieces[r].indices {
                let p = pieces[r][i]
                guard abs(p.oa - p.ob) >= 1.5 else { continue }
                // 偏右的口自己不挪（它本来就是为了和正向的实线错开）
                let canA = !offPort(p.a, chain: p.chain) && items[p.a].node >= 0 && outs[[p.a, 0]] == 1
                let canB = !offPort(p.b, chain: p.chain) && items[p.b].node >= 0 && ins[[p.b, 0]] == 1
                func range(_ it: Int, _ hasBack: Bool) -> (CGFloat, CGFloat) {
                    let l = x[it] - items[it].size / 2 + 10, h = x[it] + items[it].size / 2 - 10
                    return (l, hasBack ? min(h, x[it] + min(m.backPort, items[it].size / 4) - 5) : h)
                }
                let (a0, a1) = range(p.a, backA.contains(p.a)), (b0, b1) = range(p.b, backB.contains(p.b))
                if canA && canB, max(a0, b0) <= min(a1, b1) {
                    let t = min(max((x[p.a] + x[p.b]) / 2, max(a0, b0)), min(a1, b1))
                    pieces[r][i].oa = t; pieces[r][i].ob = t
                } else if canB && b0 <= p.oa && p.oa <= b1 {
                    pieces[r][i].ob = p.oa
                } else if canA && a0 <= p.ob && p.ob <= a1 {
                    pieces[r][i].oa = p.ob
                }
            }
            // 几条线共用的口（汇合 / 分叉）：其中一条差几点就直了，就把这个口整个挪过去对准它，免得出一个小钩子
            for key in ins.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) where ins[key]! > 1 && key[1] == 0 {
                let b = key[0]
                guard items[b].node >= 0 else { continue }
                let (b0, b1) = { () -> (CGFloat, CGFloat) in
                    let l = x[b] - items[b].size / 2 + 10, h = x[b] + items[b].size / 2 - 10
                    return (l, backB.contains(b) ? min(h, x[b] + min(m.backPort, items[b].size / 4) - 5) : h)
                }()
                let group = pieces[r].indices.filter { pieces[r][$0].b == b && !offPort(b, chain: pieces[r][$0].chain) }
                guard let near = group.filter({ abs(pieces[r][$0].oa - pieces[r][$0].ob) < 14 && b0 <= pieces[r][$0].oa && pieces[r][$0].oa <= b1 })
                        .min(by: { abs(pieces[r][$0].oa - pieces[r][$0].ob) < abs(pieces[r][$1].oa - pieces[r][$1].ob) }) else { continue }
                let t = pieces[r][near].oa
                for i in group { pieces[r][i].ob = t }
            }
            for key in outs.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) where outs[key]! > 1 && key[1] == 0 {
                let a = key[0]
                guard items[a].node >= 0 else { continue }
                let l = x[a] - items[a].size / 2 + 10, h0 = x[a] + items[a].size / 2 - 10
                let h = backA.contains(a) ? min(h0, x[a] + min(m.backPort, items[a].size / 4) - 5) : h0
                let group = pieces[r].indices.filter { pieces[r][$0].a == a && !offPort(a, chain: pieces[r][$0].chain) }
                guard let near = group.filter({ abs(pieces[r][$0].oa - pieces[r][$0].ob) < 14 && l <= pieces[r][$0].ob && pieces[r][$0].ob <= h })
                        .min(by: { abs(pieces[r][$0].oa - pieces[r][$0].ob) < abs(pieces[r][$1].oa - pieces[r][$1].ob) }) else { continue }
                let t = pieces[r][near].ob
                for i in group { pieces[r][i].oa = t }
            }
        }
        trackCount = Array(repeating: 0, count: pieces.count)
        for r in pieces.indices { assignTracks(r) }
    }

    /// 同一段里：横线区间重叠（或挨得太近）、又不共起点也不共终点的，分到不同轨道；轨道上下顺序取交叉最少的排列
    func assignTracks(_ r: Int) {
        let idx = pieces[r].indices.filter { !pieces[r][$0].straight }
        guard !idx.isEmpty else { return }
        func overlap(_ p: Piece, _ q: Piece) -> Bool { p.lo < q.hi + 6 && q.lo < p.hi + 6 }
        // 虚线和实线不共一条横线：叠在一起虚线看着就成了实线，分不清哪条是虚的
        func style(_ p: Piece) -> Bool { flow.edges[E[p.chain].idx].dashed }
        func sameTop(_ p: Piece, _ q: Piece) -> Bool { p.a == q.a && abs(p.oa - q.oa) < 0.5 && style(p) == style(q) }
        func sameBottom(_ p: Piece, _ q: Piece) -> Bool { p.b == q.b && abs(p.ob - q.ob) < 0.5 && style(p) == style(q) }
        // 一条轨道要么是同一个出口的总线（分叉），要么是同一个入口的总线（汇合），不能两样都有：
        // 不然 A 的分叉和汇进 B 的线连成一条横线，看起来像都连通了
        enum Bus { case none, fromTop, toBottom }
        // 共出口的放一起先排（更容易落在同一条轨道上）
        let sorted = idx.sorted { (pieces[r][$0].a, pieces[r][$0].lo) < (pieces[r][$1].a, pieces[r][$1].lo) }
        var tracks: [(members: [Int], bus: Bus)] = []
        for i in sorted {
            let q = pieces[r][i]
            var placed = false
            for t in tracks.indices {
                let ov = tracks[t].members.filter { overlap(pieces[r][$0], q) }
                if ov.isEmpty { tracks[t].members.append(i); placed = true; break }
                if tracks[t].bus != .toBottom && ov.allSatisfy({ sameTop(pieces[r][$0], q) })
                    && tracks[t].members.allSatisfy({ sameTop(pieces[r][$0], q) || !overlap(pieces[r][$0], q) }) {
                    tracks[t].members.append(i); tracks[t].bus = .fromTop; placed = true; break
                }
                if tracks[t].bus != .fromTop && ov.allSatisfy({ sameBottom(pieces[r][$0], q) }) {
                    tracks[t].members.append(i); tracks[t].bus = .toBottom; placed = true; break
                }
            }
            if !placed { tracks.append(([i], .none)) }
        }
        let tracksMembers = tracks.map(\.members)
        // 上下顺序：试所有排列（最多 5 条轨道），挑交叉最少的
        var bestPerm = Array(tracks.indices), bestC = Int.max
        func perms(_ a: [Int]) -> [[Int]] {
            if a.count <= 1 { return [a] }
            return a.indices.flatMap { i -> [[Int]] in var rest = a; let h = rest.remove(at: i); return perms(rest).map { [h] + $0 } }
        }
        let candidates = tracks.count <= 5 ? perms(Array(tracks.indices)) : [Array(tracks.indices)]
        for perm in candidates {
            var level = [Int: Int]()
            for (lv, t) in perm.enumerated() { for i in tracksMembers[t] { level[i] = lv } }
            // P 的上半截竖线（在 oa，从层底到 P 的轨道）穿过更高的 Q 的横线、下半截（在 ob）穿过更低的；直的线和顺序无关，不数
            var c = 0
            for p in idx { for q in idx where p != q {
                let P = pieces[r][p], Q = pieces[r][q], lp = level[p]!, lq = level[q]!
                if lq < lp && Q.lo + 0.5 < P.oa && P.oa < Q.hi - 0.5 { c += 1 }
                if lq > lp && Q.lo + 0.5 < P.ob && P.ob < Q.hi - 0.5 { c += 1 }
            } }
            if c < bestC { bestC = c; bestPerm = perm }
        }
        for (lv, t) in bestPerm.enumerated() { for i in tracksMembers[t] { pieces[r][i].track = lv } }
        trackCount[r] = tracks.count
    }

    func finish() -> AIFlowLayout? {
        let L = layers.count
        if labelSize.isEmpty && labelBand.isEmpty { prepareLabels() }
        buildPieces()
        // 每层的高（竖排）/ 宽（横排）：这层最大的节点
        rowSize = (0..<L).map { r in
            layers[r].filter { items[$0].node >= 0 }.map { i -> CGFloat in
                let node = items[i].node
                return down_ ? nodeH(node, nodeW[node]) : nodeW[node]
            }.max() ?? 0
        }
        lead = intrudeStart(0)
        trail = L > 0 ? intrudeEnd(L - 1) : 0
        // 标注放轨道下面（挨着终点那段竖线）还是上面（挨着起点那段）：终点的口是几条线共用的（汇合），放下面分不清是哪条的
        var labelTop: [Int: Bool] = [:]
        for (k, r) in labelBand where r >= 0 && r < pieces.count {
            guard let p = pieces[r].first(where: { $0.chain == k }) else { continue }
            let sharedEnd = pieces[r].contains { $0.chain != k && $0.b == p.b && abs($0.ob - p.ob) < 0.5 }
            let sharedStart = pieces[r].contains { $0.chain != k && $0.a == p.a && abs($0.oa - p.oa) < 0.5 }
            labelTop[k] = sharedEnd && !sharedStart
        }
        func room(_ r: Int, top: Bool) -> CGFloat {
            let ls = labelBand.filter { $0.value == r && (labelTop[$0.key] ?? false) == top }.keys.map { labelR(labelSize[$0]!) }
            return ls.max().map { $0 + 8 } ?? 0
        }
        let topRoom = (0..<max(0, L - 1)).map { room($0, top: true) }
        band = (0..<max(0, L - 1)).map { r in
            let k = trackCount[r]
            let need = topRoom[r] + m.trackLead + CGFloat(max(0, k - 1)) * m.trackGap + (k > 0 ? 4 : 0) + room(r, top: false) + m.arrow + 6
            return max(m.minBand, ceil(need)) + intrudeEnd(r) + intrudeStart(r + 1)
        }
        rowStart = []
        var r0 = lead
        for r in 0..<L { rowStart.append(r0); r0 += rowSize[r] + (r < L - 1 ? band[r] : 0) }
        let rTotal = r0 + trail
        if !down_ && rTotal > W + 0.5 { return nil }
        // 横排：整张图在宽度里居中
        let rShift: CGFloat = down_ ? 0 : (W - rTotal) / 2
        func rowEnd(_ r: Int) -> CGFloat { rowStart[r] + rowSize[r] }
        func freeStart(_ r: Int) -> CGFloat { rowEnd(r) + intrudeEnd(r) }
        func freeEnd(_ r: Int) -> CGFloat { rowStart[r + 1] - intrudeStart(r + 1) }
        func trackPos(_ r: Int, _ t: Int) -> CGFloat { freeStart(r) + topRoom[r] + m.trackLead + CGFloat(t) * m.trackGap }
        func pt(_ o: CGFloat, _ rr: CGFloat) -> CGPoint { down_ ? CGPoint(x: o, y: rr) : CGPoint(x: rr + rShift, y: o) }
        func rect(o0: CGFloat, o1: CGFloat, r0: CGFloat, r1: CGFloat) -> CGRect {
            down_ ? CGRect(x: o0, y: r0, width: o1 - o0, height: r1 - r0) : CGRect(x: r0 + rShift, y: o0, width: r1 - r0, height: o1 - o0)
        }

        // 节点框（同层一样高 / 同列一样宽，竖排时宽各自的）
        var frames = Array(repeating: CGRect.zero, count: n)
        for (i, it) in items.enumerated() where it.node >= 0 {
            let r = it.rank
            let o0 = x[i] - it.size / 2
            frames[it.node] = rect(o0: snap(o0), o1: snap(o0) + it.size, r0: rowStart[r], r1: rowEnd(r))
        }

        // 连线：从分层的起点往下（右）走；每段层间要么直下，要么竖 → 自己的轨道上横 → 竖；穿过虚节点那层是一段竖线
        var paths: [Int: [CGPoint]] = [:]
        var allSegs: [(CGPoint, CGPoint, Int)] = []
        for (k, c) in chains.enumerated() {
            let first = pieces[items[c[0]].rank].first { $0.chain == k && $0.a == c[0] }
            var ps: [(CGFloat, CGFloat)] = [(first?.oa ?? port(c[0], chain: k), rowEnd(items[c[0]].rank))]
            for j in 1..<c.count {
                let a = c[j - 1], b = c[j]
                let r = items[a].rank
                guard let p = pieces[r].first(where: { $0.chain == k && $0.a == a && $0.b == b }) else { continue }
                // 差不到一点的当直的（照上面的口走，免得出一个看不见的小台阶）
                let ob = p.straight ? ps[ps.count - 1].0 : p.ob
                if !p.straight {
                    let t = trackPos(r, max(0, p.track))
                    ps.append((p.oa, t)); ps.append((ob, t))
                }
                ps.append((ob, rowStart[r + 1]))
                if items[b].node < 0 { ps.append((ob, rowEnd(r + 1))) }
            }
            var pts = simplify(ps.map { pt($0.0, $0.1) })
            if rev[k] { pts.reverse() }
            paths[k] = pts
            for j in 1..<pts.count { allSegs.append((pts[j - 1], pts[j], k)) }
        }

        // 分组框
        var groups: [AIFlowLayout.Group] = []
        for g in groupTitles.indices {
            guard let (ra, rb) = groupRange(g) else { continue }
            let f = rect(o0: x[gL[g]], o1: x[gR[g]], r0: rowStart[ra] - groupPadRStart, r1: rowEnd(rb) + groupPadREnd)
            let ts = groupTitleSize(g)
            // 标题躲开穿过标题那条的竖线
            let strip = CGRect(x: f.minX + 8, y: f.minY + 3, width: max(0, f.width - 16), height: ts.height + 2)
            let crossX = allSegs.filter { s in
                abs(s.0.x - s.1.x) < 0.5 && min(s.0.y, s.1.y) < strip.maxY && max(s.0.y, s.1.y) > strip.minY && s.0.x > strip.minX - 4 && s.0.x < strip.maxX + 4
            }.map { $0.0.x }.sorted()
            let tw = min(ts.width, max(0, f.width - 16))
            var tx: CGFloat? = nil
            for cand in [f.minX + 8] + crossX.map({ $0 + 5 }) where cand + tw <= f.maxX - 8 + 0.5 {
                if !crossX.contains(where: { $0 > cand - 4 && $0 < cand + tw + 4 }) { tx = cand; break }
            }
            groups.append(AIFlowLayout.Group(title: groupTitles[g], frame: f,
                                             titleFrame: CGRect(x: tx ?? f.minX + 8, y: f.minY + 4, width: tw, height: ts.height),
                                             titleOverLine: tx == nil))
        }

        // 标注
        var labels: [Int: CGRect] = [:]
        var placed: [CGRect] = groups.map(\.titleFrame)
        let nodeRects = frames
        // 候选位置打分：压到别的线最糟（×100）；离别的线和离自己的线差不多近（分不清是谁的）其次（×20）；
        // 不在预定的那段层间 +4；同一段里按候选的先后。压到节点、别的标注、分组标题、跨在分组框边上的不要
        for k in E.indices {
            guard let sz = labelSize[k], let pref = labelBand[k], pref >= 0, pref < pieces.count else { continue }
            let lr = labelR(sz), lo = labelO(sz)
            let own = allSegs.filter { $0.2 == k }, others = allSegs.filter { $0.2 != k }
            var cands: [(o0: CGFloat, r0: CGFloat, penalty: CGFloat)] = []
            let bands = [pref] + pieces.indices.filter { r in r != pref && pieces[r].contains { $0.chain == k } }
            for r in bands {
                guard let p = pieces[r].first(where: { $0.chain == k }) else { continue }
                let extra: CGFloat = r == pref ? 0 : 4
                let top = r == pref && (labelTop[k] ?? false)
                // 轨道下面那一截（只有竖线）/ 轨道上面留出来的那一截的中间
                let lastTrack = trackCount[r] > 0 ? trackPos(r, trackCount[r] - 1) + 4 : freeStart(r) + topRoom[r]
                let regionEnd = freeEnd(r) - m.arrow - 2
                let (z0, z1) = top ? (freeStart(r) + 2, freeStart(r) + topRoom[r] - 2) : (lastTrack, regionEnd)
                let rr0 = max(z0, min((z0 + z1) / 2 - lr / 2, z1 - lr))
                let fits = z1 - z0 >= lr - 0.5
                let ob = top ? p.oa : (p.straight ? p.oa : p.ob)
                if fits {
                    // 竖排先放右边（从右边横过来的放左边）；横排先放线上面
                    let sides: [CGFloat] = down_ ? (!top && p.oa > ob + 0.5 ? [ob - 5 - lo, ob + 5] : [ob + 5, ob - 5 - lo]) : [ob - 4 - lo, ob + 4]
                    for (i, s) in sides.enumerated() { cands.append((s, rr0, extra + CGFloat(i))) }
                }
                // 贴在自己那段横线下面 / 压在它正中（垫底色压住线）：挨着竖线分不清是谁的时候
                if !p.straight && p.hi - p.lo >= lo + 6 {
                    let t = trackPos(r, max(0, p.track)), mid = (p.oa + p.ob) / 2 - lo / 2
                    cands.append((mid, t + 3, extra + 1.5))
                    cands.append((mid, t - lr / 2, extra + 2.5))
                }
                if r == pref && fits {
                    for step in 1...8 { let s = CGFloat(step) * 8; cands += [(ob + 5 + s, rr0, 3 + CGFloat(step)), (ob - 5 - lo - s, rr0, 3 + CGFloat(step))] }
                }
            }
            var best: (CGRect, CGFloat)?
            for c in cands {
                // 竖排不能出左右边；横排上面可以（最后整张图往下挪）
                guard c.o0 >= (down_ ? 0 : -lo - 8), c.o0 + lo <= oLimit else { continue }
                let f = rect(o0: c.o0, o1: c.o0 + lo, r0: c.r0, r1: c.r0 + lr)
                if nodeRects.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(f) }) { continue }
                if placed.contains(where: { $0.insetBy(dx: -2, dy: -2).intersects(f) }) { continue }
                // 跨在分组框线上：能躲就躲（比离自己的线老远强一点就行）
                let straddle = groups.contains { g in !g.frame.contains(f) && g.frame.intersects(f) && lineCrosses(g.frame, f) }
                let hits = others.filter { segHits($0.0, $0.1, f.insetBy(dx: -1, dy: -1)) }.count
                let mid = CGPoint(x: f.midX, y: f.midY)
                let dOwn = own.map { segDist(mid, $0.0, $0.1) }.min() ?? 0
                let dOther = others.map { segDist(mid, $0.0, $0.1) }.min() ?? .infinity
                // 离自己的线越远越不像它的标注
                let far = max(0, dOwn - (lo / 2 + 8)) * 0.5
                let score = CGFloat(hits) * 100 + (dOther < dOwn * 1.25 + 1 ? 20 : 0) + (straddle ? 12 : 0) + far + c.penalty
                if best == nil || score < best!.1 { best = (f, score) }
            }
            if let b = best { labels[k] = b.0; placed.append(b.0) }
        }

        var edges = E.indices.compactMap { k -> AIFlowLayout.Edge? in
            guard let ps = paths[k], ps.count >= 2 else { return nil }
            return AIFlowLayout.Edge(index: E[k].idx, points: ps, label: labels[k], dashed: flow.edges[E[k].idx].dashed, reversed: rev[k])
        }
        // 横排：标注可能放在第一行节点上面（y < 0），整张图往下挪；高度到最下面的东西为止
        var size = CGSize(width: W, height: ceil(rTotal))
        if !down_ {
            let all = frames + groups.map(\.frame) + labels.values
            let top = min(0, all.map(\.minY).min() ?? 0), bottom = all.map(\.maxY).max() ?? 0
            if top < 0 {
                let d = -top
                frames = frames.map { $0.offsetBy(dx: 0, dy: d) }
                groups = groups.map { var g = $0; g.frame = g.frame.offsetBy(dx: 0, dy: d); g.titleFrame = g.titleFrame.offsetBy(dx: 0, dy: d); return g }
                edges = edges.map { var e = $0; e.points = e.points.map { CGPoint(x: $0.x, y: $0.y + d) }; e.label = e.label?.offsetBy(dx: 0, dy: d); return e }
            }
            size.height = ceil(bottom - top)
        }
        return AIFlowLayout(size: size, nodes: frames, edges: edges, groups: groups, direction: dir)
    }

    func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }

    /// 去掉重复点和一条直线上的中间点
    func simplify(_ p: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for q in p {
            if let l = out.last, abs(l.x - q.x) < 0.01 && abs(l.y - q.y) < 0.01 { continue }
            if out.count >= 2 {
                let a = out[out.count - 2], b = out[out.count - 1]
                if (abs(a.x - b.x) < 0.01 && abs(b.x - q.x) < 0.01) || (abs(a.y - b.y) < 0.01 && abs(b.y - q.y) < 0.01) { out[out.count - 1] = q; continue }
            }
            out.append(q)
        }
        return out
    }

    /// 线段（横或竖）穿过矩形
    func segHits(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
        let s = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(0.01, abs(a.x - b.x)), height: max(0.01, abs(a.y - b.y)))
        return s.intersects(r)
    }

    /// 点到线段（横或竖）的距离
    func segDist(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let x = min(max(p.x, min(a.x, b.x)), max(a.x, b.x)), y = min(max(p.y, min(a.y, b.y)), max(a.y, b.y))
        return hypot(p.x - x, p.y - y)
    }

    /// 标注压在分组框的边上
    func lineCrosses(_ g: CGRect, _ f: CGRect) -> Bool {
        (f.minX < g.minX && f.maxX > g.minX) || (f.minX < g.maxX && f.maxX > g.maxX) || (f.minY < g.minY && f.maxY > g.minY) || (f.minY < g.maxY && f.maxY > g.maxY)
    }
}
