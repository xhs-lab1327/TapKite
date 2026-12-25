// AIViewSpec.swift — 视图卡（第 9 种卡）的数据、宽容解析和给 Agent 的说明（只依赖 Foundation：协议测试也编它）
//
// 设计稿：审阅页 v3.3「视图卡：积木优先，画布兜底；能画就画」。视图在 AIViewCard.swift（积木）和 AICanvasSandbox.swift（画布）。
//
// 对外 API
// - AIViewSpec：一张视图卡
//     title / icon / note / alt     alt = 复制、历史、朗读用的文字；积木整块画不出来时显示它（画布画不出来不显示，见设计）
//     blocks                        积木（按顺序画）；canvas 不为 nil 时是画布卡，blocks 为空
//     canvas: AICanvasSpec?         html、height（120…320）、alt、bridge（act id → 卡片 actions 的下标）；checkKey = 自检认的那一版
//     issues                        解析时跳过 / 截掉的东西（记日志、也可以告诉 Agent），不影响显示
//     static parse(_ json: [String: Any]) -> AIViewSpec?        卡片 JSON（不管有没有 "type":"view"）；什么内容都没有时 nil
//     static parse(jsonString:) -> AIViewSpec?                   同上，收 JSON5（注释、尾逗号、单引号、键不加引号）
//     static agentGuide                                          视图卡的写法（追加在 AICardProtocol.agentGuide 后面）
//   解析是宽容的（同 AICardProtocol）：下划线 / 驼峰 / 大小写算同一个键，数字可以写成字符串，常见别名都收（见各 parse 函数）。
//   注意：经过 [String: Any] 的对象不保序，所以有顺序的东西（kv、表格、系列）请写成数组；写成对象也收，只是顺序按字典
//   （从 tapkite 块进来的 kv 对象由 AICardProtocol 先转成数组，保住 Agent 写的顺序）。
// - AIViewBlock：stats（1–3 个指标）/ line（折线：多条系列、上限线、「今天」、标注点、末端标签）/ bar（≤5 根，可带基准画超出）/
//               table（≤4 列，先露 8 行，多的写「还有 N 行」、点一下展开，最多留 60 行）/ timeline（先后、日程）/ kv（键值）/ map（地点）/
//               flow（关系图：≤12 个节点和它们之间的连线，可分组；排版在 AIViewFlow.swift，画在 AIViewFlowView.swift）
// - AIViewColor：Agent 写的颜色（"#3FB0FF" / "rgba(…)" / blue、amber…），界面那边转成 NSColor
// - AIViewSpec.format(_:decimals:)：数字的显示（解析和视图共用）
import Foundation

// MARK: - 数据

/// 一张视图卡
struct AIViewSpec: Equatable {
    var title: String
    var icon: String?
    var note: String?
    /// 复制、历史、朗读用；积木整块画不出来时显示
    var alt: String?
    var blocks: [AIViewBlock] = []
    var canvas: AICanvasSpec?
    /// 解析时跳过 / 截掉的（不认识的积木、超过上限的项、画布缺 alt…）
    var issues: [String] = []

    var isCanvas: Bool { canvas != nil }
    /// 有东西可画（积木至少一块、画布有 html，或者至少有 alt）
    var hasContent: Bool { canvas != nil || !blocks.isEmpty || !(alt ?? "").isEmpty }
}

/// 画布：Agent 写的一段 HTML / SVG（可以带脚本），在沙盒里跑
struct AICanvasSpec: Equatable {
    static let minHeight: CGFloat = 120
    static let maxHeight: CGFloat = 320
    static let defaultHeight: CGFloat = 220

    var html: String
    /// 卡片里的高度（120…320）；宽度等于卡片内容宽
    var height: CGFloat = AICanvasSpec.defaultHeight
    /// 必填：画不出来时复制、历史、朗读用（卡片上不显示）
    var alt: String
    /// 画布里 tapkite.act(id) 能调用的动作：id → 卡片 actions 的下标
    var bridge: [String: Int] = [:]

    init(html: String, height: CGFloat = AICanvasSpec.defaultHeight, alt: String, bridge: [String: Int] = [:]) {
        self.html = html
        self.height = min(Self.maxHeight, max(Self.minHeight, height))
        self.alt = alt
        self.bridge = bridge
    }

    /// 自检认的「这一版」：html 和高度一样就不用再查（外壳记在 AICardState.canvasPassed 里）
    var checkKey: String { "\(Int(height))|" + html }

    /// act id → 卡片按钮的 key（"a<i>"，和 AICardView.onAction 的 key 一样）；没声明返回 nil
    func actionKey(for id: String) -> String? { bridge[id].map { "a\($0)" } }

    /// act id → 卡片里声明过的动作（下标越界也算没声明）
    func action(for id: String, in actions: [AICardAction]) -> AICardAction? {
        guard let i = bridge[id], actions.indices.contains(i) else { return nil }
        return actions[i]
    }
}

/// 一块积木
enum AIViewBlock: Equatable {
    case stats([AIViewStat])
    case line(AIViewLine)
    case bar([AICardBar])
    case table(AIViewTable)
    case timeline([AIViewEvent])
    case kv([AICardKV])
    case map(AIViewMap)
    case flow(AIViewFlow)

    var name: String {
        switch self {
        case .stats: return "stats"
        case .line: return "line"
        case .bar: return "bar"
        case .table: return "table"
        case .timeline: return "timeline"
        case .kv: return "kv"
        case .map: return "map"
        case .flow: return "flow"
        }
    }
}

/// 指标卡里的一格
struct AIViewStat: Equatable {
    enum Tone: Equatable { case normal, warn, good, bad }
    var value: String
    var unit: String?
    var label: String
    var tone: Tone = .normal
}

/// 折线：x 可以是数字、日期（"2026-11-23"）或类别（"一月"）；日期内部按 1970-01-01 起的天数存
struct AIViewLine: Equatable {
    enum Axis: Equatable { case number, date, category([String]) }
    struct Point: Equatable { var x: Double; var y: Double }
    struct Series: Equatable {
        var name: String
        var points: [Point]
        var color: AIViewColor?
        /// nil = 实线；[2, 4] 点线；[5, 4] 虚线
        var dash: [CGFloat]?
        /// 线下面铺一层渐变
        var area = false
        /// 末端标签（「149」）；nil = 不写
        var endLabel: String?
        var width: CGFloat?
    }
    struct Tick: Equatable { var x: Double; var label: String }
    /// 标注点（「12/16 花完」）：琥珀色圆点 + 上面一行字；y 为 nil 时取第一条覆盖到 x 的系列上的值
    struct Mark: Equatable { var x: Double; var y: Double?; var label: String }

    var series: [Series] = []
    var axis: Axis = .number
    /// 写了就用写的；空 = 自动（日期：每月 1 号「10 月」，跨度短就「11/23」）
    var ticks: [Tick] = []
    /// 上限线（琥珀虚线 + 右边「上限 124」）
    var cap: Double?
    var capLabel: String?
    /// 「今天」那条竖线
    var now: Double?
    var nowLabel: String?
    var marks: [Mark] = []
    /// 数值的单位（悬停时写在数后面：「86.0 万」）
    var unit: String?
    var yMin: Double?
    var yMax: Double?
    /// 图例右边的灰字；nil = 自动（「悬停看每天」/「悬停看数值」），"" = 不写
    var hint: String?
    /// 数据里最多几位小数（悬停时按这个写）
    var decimals = 0
}

struct AIViewTable: Equatable {
    enum Align: Equatable { case left, right, center }
    var columns: [String]
    var rows: [[String]]
    /// 每列对齐（nil = 自动：全是数字的列靠右）
    var align: [Align?] = []
    /// 前 8 行之外还有几行（显示「还有 N 行」）
    var more = 0
    /// 前 8 行之外的那些行（点「还有 N 行」展开；总共最多留 maxTableRows 行，再多的不留）
    var hidden: [[String]] = []
}

struct AIViewEvent: Equatable {
    enum State: Equatable { case normal, done, now }
    var time: String?
    var title: String
    var sub: String?
    var state: State = .normal
}

struct AIViewMap: Equatable {
    struct Place: Equatable {
        var lat: Double
        var lon: Double
        var title: String
        var sub: String?
    }
    var places: [Place]
}

/// 关系图：Agent 只说节点和连线（谁调用谁、流程在哪分叉、由哪几部分组成），坐标、连线、折行都由 TapKite 排
struct AIViewFlow: Equatable {
    enum Direction: Equatable { case down, right }
    struct Node: Equatable {
        var id: String
        var title: String
        var sub: String?
        var tone: AIViewStat.Tone = .normal
        /// 同组的画进一个带标题的框（这几个属于同一层 / 同一个模块）
        var group: String?
    }
    struct Edge: Equatable {
        /// nodes 的下标（解析时已经对上了号；连到不存在的节点的线不会进来）
        var from: Int
        var to: Int
        var label: String?
        var dashed = false
    }
    var nodes: [Node]
    var edges: [Edge]
    var dir: Direction = .down
    /// 超过上限没画的节点数（图下写「还有 N 个没画」）
    var more = 0
}

/// Agent 写的颜色（0…1 的 sRGB）："#3FB0FF" / "#3fb" / "#3FB0FF80" / "rgba(255,181,71,.7)" / blue、amber、gray…
struct AIViewColor: Equatable {
    var r: Double, g: Double, b: Double, a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    init(hex: UInt32, a: Double = 1) {
        self.init(r: Double((hex >> 16) & 0xff) / 255, g: Double((hex >> 8) & 0xff) / 255, b: Double(hex & 0xff) / 255, a: a)
    }

    static func parse(_ s: String) -> AIViewColor? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        switch t {
        case "blue", "primary", "accent", "actual": return AIViewColor(hex: 0x3fb0ff)
        case "amber", "orange", "yellow", "warn", "warning": return AIViewColor(hex: 0xffb547)
        case "gray", "grey", "white", "muted", "secondary", "neutral": return AIViewColor(r: 1, g: 1, b: 1, a: 0.4)
        case "green", "ok", "good": return AIViewColor(hex: 0x7ee2a0)
        case "red", "bad", "danger": return AIViewColor(hex: 0xff6b5b)
        case "purple", "violet": return AIViewColor(hex: 0xa85cf5)
        case "pink": return AIViewColor(hex: 0xf57bd8)
        case "teal", "cyan": return AIViewColor(hex: 0x5ad8e6)
        default: break
        }
        if t.hasPrefix("#") {
            var h = String(t.dropFirst())
            if h.count == 3 || h.count == 4 { h = h.map { "\($0)\($0)" }.joined() }
            guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
            let hasA = h.count == 8
            return AIViewColor(hex: UInt32(hasA ? v >> 8 : v), a: hasA ? Double(v & 0xff) / 255 : 1)
        }
        if t.hasPrefix("rgb") {
            let n = t.split(whereSeparator: { !($0.isNumber || $0 == ".") }).compactMap { Double($0) }
            guard n.count >= 3 else { return nil }
            return AIViewColor(r: n[0] / 255, g: n[1] / 255, b: n[2] / 255, a: n.count > 3 ? n[3] : 1)
        }
        return nil
    }
}

extension AIViewSpec {
    /// 数字的显示：decimals = nil 时整数不带小数、否则最多 2 位（去掉末尾的 0）
    static func format(_ v: Double, decimals: Int?) -> String {
        if let d = decimals { return String(format: "%.\(max(0, d))f", v) }
        if v == v.rounded() && abs(v) < 1e15 { return String(Int(v)) }
        var s = String(format: "%.2f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// 复制、历史、朗读用的一句：alt，没写就是标题
    var plainText: String {
        let a = (alt ?? canvas?.alt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return a.isEmpty ? title : a
    }
}

// MARK: - 给 Agent 的说明

extension AIViewSpec {
    /// 视图卡的写法（追加进 Agent 的说明；和 AICardProtocol.agentGuide 同一套 ```tapkite 块）
    static let agentGuide = """
    视图卡（type: "view"）：能画就画。有数字对比、走势、先后、位置，或要讲清步骤的走向和分支、谁调用谁、由哪几部分组成的，画出来，别写成一段字；结论照样先在正文写一两句（不列点；数字、分析放进图的标注或 note）。
    - 积木（优先）：{"type":"view","id":…,"title":…,"alt":"一句话说清图","blocks":[…]}，按顺序画：
      {"stats":[{"value":"86.0","unit":"万","label":"已花","tone":"warn"}]}（1–3 个）；
      {"line":{"series":[{"name":"实际","points":[["2026-10-01",0],…],"area":true},{"name":"预测","points":[…],"dotted":true,"end":"149"}],"cap":124,"now":"2026-11-23","marks":[{"x":"2026-12-16","label":"12/16 花完"}]}}；
      {"bar":[{"label":"研发","value":118,"base":110}]}（≤5 根，base 是预算，超出标红）；{"table":{"columns":[…],"rows":[[…]]}}（≤4 列）；
      {"timeline":[{"time":"10:30","title":"客户拜访","now":true}]}（只有先后）；{"kv":[["键","值"]]}；{"map":{"points":[{"lat":22.51,"lon":113.94,"title":"海岸城"}]}}；
      {"flow":{"nodes":[{"id":"a","title":"按住说话"},{"id":"b","title":"判断意图"},{"id":"c","title":"交给 AI"}],"edges":[["a","b"],["b","c","不是指令"]]}}（关系图：有分叉、汇合、回环、层级时用，TapKite 排版连线；≤12 个节点，多了拆成总览和细节两张；可加 sub、tone，同层 / 同模块写同一个 group 圈成框，"dir":"right" 横排）。
    - 画布（积木画不了才用：路线、平面图、示意图这类不规则的，或环套环的复杂关系；一次回复最多 1 张，多的只显示 alt）：{"type":"view","kind":"canvas","title":…,"height":224,"alt":"必填","html":"<svg…>…</svg><script>…</script>","bridge":{"save":0},"actions":[…]}。
      html 自包含、可带脚本；宽等于卡片宽（约 348pt，用 100% 或 viewBox），高 ≤ 320；不能联网（不引用外部字体 / 脚本 / 样式）；照片、截图用卡片的 images，别内联成 data:；
      背景透明、底色深，字用 var(--fg) / var(--fg2) / var(--fg3)，强调色 var(--amber) / var(--ok) / var(--blue)；
      画布里只能调 tapkite.act("save")：用户点了才算，效果同点那个按钮，id 要写进 bridge（值是 actions 的下标）。
    - alt 必填：复制、历史、朗读用，卡片上不显示；图没画成时靠结论那句和别的卡说清，不要另写文字版。
    - 【画布自检】：沙盒查出了问题（或用户点了「再画一次」）。照着改，只重发那张卡的 tapkite 块（同一个 id、完整 html），文字回一句就够。
    """
}

// MARK: - 宽容解析

extension AIViewSpec {
    static let maxStats = 3
    static let maxBars = 5
    static let maxColumns = 4
    static let maxRows = 8
    /// 表格展开后最多几行
    static let maxTableRows = 60
    static let maxEvents = 6
    static let maxPlaces = 8
    /// 关系图：卡片宽 348pt，12 个节点竖着排已经要点开看全；再多就该拆成两张
    static let maxFlowNodes = 12
    static let maxFlowEdges = 24
    static let maxFlowGroups = 4

    /// 卡片 JSON → 视图卡；什么内容都没有（没积木、没画布、没 alt）时 nil
    static func parse(_ json: [String: Any]) -> AIViewSpec? {
        var o = VJ(json)!
        // {"view": {...}} 或 tapkite_report 的 {"card": {...}}：里面的字段合并上来
        for k in ["view", "card"] {
            if let inner = o[k]?.dict { var m = json; m.removeValue(forKey: k); inner.forEach { m[$0.key] = $0.value }; o = VJ(m)! }
        }
        var spec = AIViewSpec(title: o["title", "label", "name", "heading"]?.text ?? "")
        spec.icon = o["icon", "app", "ic"]?.text
        spec.note = o["note", "subtitle", "sub"]?.text
        spec.alt = o["alt", "alt_text", "text_alt", "summary", "fallback"]?.text

        // 画布：kind 写了 canvas，或者有 html / svg
        let kind = o["kind", "mode", "view_kind"]?.text?.lowercased()
        let cv = o["canvas"].flatMap { $0.dict != nil ? $0 : nil }
        let html = cv?["html", "svg", "content", "source"]?.text ?? o["html", "svg"]?.text
            ?? (kind == "canvas" ? o["content", "source", "body"]?.text : nil)
        if let html {
            var h = (cv?["height", "h"] ?? o["height", "h"])?.number.map { CGFloat($0) } ?? AICanvasSpec.defaultHeight
            if h > AICanvasSpec.maxHeight { spec.issues.append("画布高 \(Int(h))pt，超过 320，按 320 画"); h = AICanvasSpec.maxHeight }
            let alt = cv?["alt", "alt_text"]?.text ?? spec.alt
            if alt == nil { spec.issues.append("画布缺少 alt（复制、历史、朗读都要用）") }
            var bridge: [String: Int] = [:]
            for (id, i) in parseBridge(cv?["bridge", "acts", "actions_map"] ?? o["bridge", "acts_map", "actions_map"]) { bridge[id] = i }
            spec.canvas = AICanvasSpec(html: html, height: h, alt: alt ?? spec.title, bridge: bridge)
            if spec.alt == nil { spec.alt = alt }
            return spec
        }
        if kind == "canvas" { spec.issues.append("画布缺少 html") }

        // 积木：blocks 数组；没写就看顶上直接写的 stats / line / …（字典不保序，按常见顺序排）
        if let list = o["blocks", "items", "components", "parts", "body"]?.list {
            for b in list { if let blk = block(b, &spec.issues) { spec.blocks.append(blk) } }
        } else {
            for name in ["stats", "line", "bar", "flow", "table", "timeline", "map", "kv"] {
                guard let (key, payload) = topLevelBlock(o, name) else { continue }
                if let blk = block(name: key, payload, &spec.issues) { spec.blocks.append(blk) }
            }
            // 关系图的 nodes / edges 直接写在卡片上（没包一层 flow）
            if !spec.blocks.contains(where: { $0.name == "flow" }), o["nodes"]?.list != nil || o["edges", "links"]?.list != nil,
               let blk = block(name: "flow", o, &spec.issues) { spec.blocks.append(blk) }
        }
        return spec.hasContent ? spec : nil
    }

    /// JSON 文本（收 JSON5：注释、尾逗号、单引号、键不加引号）
    static func parse(jsonString: String) -> AIViewSpec? {
        guard let data = jsonString.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .fragmentsAllowed]),
              let dict = obj as? [String: Any] else { return nil }
        return parse(dict)
    }

    // MARK: 积木

    private static let blockAliases: [String: String] = [
        "stats": "stats", "stat": "stats", "metrics": "stats", "kpi": "stats", "kpis": "stats", "numbers": "stats", "tiles": "stats",
        "line": "line", "chart": "line", "trend": "line", "linechart": "line", "series": "line", "area": "line",
        "bar": "bar", "bars": "bar", "barchart": "bar", "compare": "bar",
        "table": "table", "grid": "table",
        "timeline": "timeline", "agenda": "timeline", "schedule": "timeline", "events": "timeline", "steps": "timeline", "itinerary": "timeline",
        "kv": "kv", "fields": "kv", "pairs": "kv", "details": "kv", "facts": "kv",
        "map": "map", "places": "map", "pins": "map", "locations": "map",
        "flow": "flow", "flowchart": "flow", "graph": "flow", "diagram": "flow", "dag": "flow", "arch": "flow", "architecture": "flow",
        "network": "flow", "relations": "flow",
    ]

    private static func topLevelBlock(_ o: VJ, _ name: String) -> (String, VJ)? {
        guard let d = o.dict else { return nil }
        for (k, v) in d where blockAliases[VJ.norm(k)] == name && !["series", "items", "steps"].contains(VJ.norm(k)) {
            if let j = VJ(v) { return (name, j) }
        }
        return nil
    }

    /// 一块：{"stats": [...]}（审阅页的写法）或 {"type": "stats", "items": [...]} / {"type": "line", "series": [...]}
    private static func block(_ b: VJ, _ issues: inout [String]) -> AIViewBlock? {
        if let t = b["type", "kind", "block", "component", "view"]?.text {
            let payload = b[t] ?? b["data", "items", "value"] ?? b
            return block(name: t, payload, &issues)
        }
        guard let d = b.dict else { issues.append("跳过一块看不懂的积木"); return nil }
        // 认得的键放前面（{"line": {...}, "note": "..."} 这种多带了字段的也行）
        if let (k, v) = d.first(where: { blockAliases[VJ.norm($0.key)] != nil }), let j = VJ(v) { return block(name: k, j, &issues) }
        // 关系图没包一层：{"nodes": [...], "edges": [...]}
        if b["nodes"]?.list != nil || b["edges", "links"]?.list != nil { return block(name: "flow", b, &issues) }
        issues.append("跳过不认识的积木「\(d.keys.sorted().joined(separator: "、"))」")
        return nil
    }

    private static func block(name: String, _ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        guard let kind = blockAliases[VJ.norm(name)] else { issues.append("跳过不认识的积木「\(name)」"); return nil }
        let r: AIViewBlock?
        switch kind {
        case "stats": r = stats(p, &issues)
        case "line": r = line(p, &issues)
        case "bar": r = bars(p, &issues)
        case "table": r = table(p, &issues)
        case "timeline": r = timeline(p, &issues)
        case "kv": r = kvBlock(p)
        case "map": r = map(p, &issues)
        case "flow": r = flow(p, &issues)
        default: r = nil
        }
        if r == nil { issues.append("积木「\(name)」里没有能画的内容，跳过") }
        return r
    }

    private static func stats(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        let list = p.list ?? p["items", "stats", "data"]?.list ?? (p.dict != nil ? [p] : [])
        var out: [AIViewStat] = []
        for s in list {
            if let pair = s.list, pair.count >= 2, let v = pair[0].text {
                out.append(AIViewStat(value: v, unit: nil, label: pair[1].text ?? "")); continue
            }
            guard let v = s["value", "v", "big", "number", "num", "val"]?.text else { continue }
            var st = AIViewStat(value: v, unit: s["unit", "u", "suffix"]?.text,
                                label: s["label", "t", "title", "name", "caption", "desc", "sub", "text"]?.text ?? "")
            st.tone = tone(s["tone", "color", "status", "level"]?.text)
            if s["warn", "amber", "alert"]?.flag == true { st.tone = .warn }
            out.append(st)
        }
        if out.count > maxStats { issues.append("stats 有 \(out.count) 个，只画前 \(maxStats) 个"); out = Array(out.prefix(maxStats)) }
        return out.isEmpty ? nil : .stats(out)
    }

    private static func tone(_ s: String?) -> AIViewStat.Tone {
        switch s?.lowercased() {
        case "warn", "warning", "amber", "orange", "yellow", "caution": return .warn
        case "good", "ok", "green", "success", "positive", "up": return .good
        case "bad", "red", "danger", "error", "negative", "down", "alert": return .bad
        default: return .normal
        }
    }

    private static func bars(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        let list = p.list ?? p["bars", "items", "data", "rows"]?.list ?? []
        var out: [AICardBar] = []
        for b in list {
            if let pair = b.list, pair.count >= 2, let label = pair[0].text, let v = pair[1].number {
                out.append(AICardBar(label: label, value: v, display: pair.count > 2 ? pair[2].text : nil)); continue
            }
            guard let label = b["label", "t", "title", "name", "k", "key"]?.text, let v = b["value", "v", "val", "amount", "n"]?.number else { continue }
            out.append(AICardBar(label: label, value: v, base: b["base", "budget", "target", "plan", "limit"]?.number,
                                 display: b["display", "d", "text", "show", "shown"]?.text))
        }
        if out.count > maxBars { issues.append("bar 有 \(out.count) 根，只画前 \(maxBars) 根"); out = Array(out.prefix(maxBars)) }
        return out.isEmpty ? nil : .bar(out)
    }

    private static func table(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        var cols = (p["columns", "cols", "header", "headers", "head", "th"]?.list ?? []).map { $0.text ?? $0["title", "label", "name"]?.text ?? "" }
        var rowsJ = p["rows", "data", "body", "items", "tr"]?.list ?? p.list ?? []
        // [[表头…], [行…]]：第一行当表头
        if cols.isEmpty, let first = rowsJ.first?.list { cols = first.map { $0.text ?? "" }; rowsJ.removeFirst() }
        // 行写成对象：没表头就用第一行的键（字典不保序：按键名排）
        if cols.isEmpty, let d = rowsJ.first?.dict { cols = d.keys.sorted() }
        guard !cols.isEmpty else { return nil }
        var rows: [[String]] = rowsJ.compactMap { r in
            if let l = r.list { return l.map { $0.text ?? "" } }
            if r.dict != nil { return cols.map { r[$0]?.text ?? "" } }
            return nil
        }
        if cols.count > maxColumns {
            issues.append("table 有 \(cols.count) 列，只画前 \(maxColumns) 列")
            cols = Array(cols.prefix(maxColumns))
        }
        rows = rows.map { r in (0..<cols.count).map { $0 < r.count ? r[$0] : "" } }
        var t = AIViewTable(columns: cols, rows: rows)
        if rows.count > maxRows {
            t.more = rows.count - maxRows
            t.rows = Array(rows.prefix(maxRows))
            t.hidden = Array(rows[maxRows..<min(rows.count, maxTableRows)])
        }
        if let al = p["align", "aligns"]?.list {
            t.align = al.prefix(cols.count).map { a in
                switch a.text?.lowercased() { case "right", "r", "end": return .right; case "center", "c", "middle": return .center; case "left", "l", "start": return .left; default: return nil }
            }
        }
        return .table(t)
    }

    private static func timeline(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        let list = p.list ?? p["items", "events", "steps", "data"]?.list ?? []
        var out: [AIViewEvent] = []
        for e in list {
            if let l = e.list, l.count >= 2, let title = l[1].text {
                out.append(AIViewEvent(time: l[0].text, title: title, sub: l.count > 2 ? l[2].text : nil)); continue
            }
            if let s = e.text { out.append(AIViewEvent(time: nil, title: s)); continue }
            guard let title = e["title", "label", "name", "text", "event", "what"]?.text else { continue }
            var ev = AIViewEvent(time: e["time", "t", "at", "when", "date", "start"]?.text, title: title,
                                 sub: e["sub", "s", "detail", "desc", "note", "place", "where", "who"]?.text)
            switch e["state", "status"]?.text?.lowercased() {
            case "done", "past", "finished", "completed": ev.state = .done
            case "now", "current", "active", "ongoing", "next": ev.state = .now
            default: break
            }
            if e["done", "past"]?.flag == true { ev.state = .done }
            if e["now", "current", "active"]?.flag == true { ev.state = .now }
            out.append(ev)
        }
        if out.count > maxEvents { issues.append("timeline 有 \(out.count) 项，只画前 \(maxEvents) 项"); out = Array(out.prefix(maxEvents)) }
        return out.isEmpty ? nil : .timeline(out)
    }

    /// [[键, 值]]、[{key, value}]、{键: 值}（不保序）、"键：值\n键：值"
    private static func kvBlock(_ p: VJ) -> AIViewBlock? {
        func line(_ s: String) -> AICardKV? {
            guard let sep = s.firstIndex(where: { $0 == "：" || $0 == ":" }) else { return nil }
            return AICardKV(key: s[..<sep].trimmingCharacters(in: .whitespaces), value: s[s.index(after: sep)...].trimmingCharacters(in: .whitespaces))
        }
        var out: [AICardKV] = []
        if let l = p.list ?? p["items", "pairs", "rows"]?.list {
            for e in l {
                if let pair = e.list, pair.count >= 2, let k = pair[0].text, let v = pair[1].text { out.append(AICardKV(key: k, value: v)) }
                else if let k = e["key", "k", "label", "name", "title"]?.text, let v = e["value", "v", "text"]?.text { out.append(AICardKV(key: k, value: v)) }
                else if let s = e.text, let kv = line(s) { out.append(kv) }
            }
        } else if let d = p.dict {
            out = d.keys.sorted().compactMap { k in VJ(d[k]).flatMap { $0.text }.map { AICardKV(key: k, value: $0) } }
        } else if let s = p.text {
            out = s.split(separator: "\n").compactMap { line(String($0)) }
        }
        return out.isEmpty ? nil : .kv(out)
    }

    private static func map(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        let list = p.list ?? p["points", "places", "pins", "markers", "items", "locations"]?.list ?? []
        var out: [AIViewMap.Place] = []
        for m in list {
            guard let lat = m["lat", "latitude", "y"]?.number, let lon = m["lon", "lng", "long", "longitude", "x"]?.number,
                  (-90...90).contains(lat), (-180...180).contains(lon) else { continue }
            out.append(AIViewMap.Place(lat: lat, lon: lon, title: m["title", "name", "label", "t"]?.text ?? "",
                                       sub: m["sub", "s", "detail", "desc", "note"]?.text))
        }
        if out.count > maxPlaces { issues.append("map 有 \(out.count) 个点，只画前 \(maxPlaces) 个"); out = Array(out.prefix(maxPlaces)) }
        return out.isEmpty ? nil : .map(AIViewMap(places: out))
    }

    // MARK: 关系图

    /// {"nodes":[{"id","title","sub","tone","group"}],"edges":[["a","b"],["b","c","标注"]],"dir":"down"}。也收：
    /// 节点写成字符串 / [id, 标题, 小字] / {id: 标题}（不保序）；节点里写 "to": [...]；连线写成对象 {from, to, label, dashed} 或 "a -> b：标注"；
    /// 只写一串名字 ["a","b","c"] = 一条直线；只写连线时节点从连线里收；groups: [{"title","nodes":[…]}] 或 {组名: [id…]}。
    /// 连到不存在的节点的线、连到自己的线、重复的 id 丢掉并记进 issues；超过 12 个节点只画前 12 个（more 记着没画的个数）
    private static func flow(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        var nodesJ: [VJ] = [], edgesJ: [VJ] = [], chain = false
        if let l = p.list {
            if l.allSatisfy({ ($0.list?.count ?? 0) >= 2 || ($0.text.flatMap(arrowEdge) != nil && $0.v is String) }) { edgesJ = l }
            else { nodesJ = l; chain = l.allSatisfy { $0.v is String } }
        } else {
            let nj = p["nodes", "items", "boxes", "vertices", "steps", "chain", "path", "sequence"]
            if let d = nj?.dict {
                // {"a": "按住说话", "b": {"title": …}}：字典不保序，按键名排
                nodesJ = d.keys.sorted().compactMap { k in
                    guard let v = VJ(d[k]) else { return nil }
                    if v.dict != nil { var m = v.dict!; if VJ(m)?["id", "key"] == nil { m["id"] = k }; return VJ(m) }
                    return VJ(["id": k, "title": v.text ?? k])
                }
            } else {
                nodesJ = nj?.list ?? []
                // 只写了一串名字、又没写连线（steps / chain 这种）：一条直线
                chain = p["edges", "links", "arrows", "connections", "relations"] == nil && p["steps", "chain", "path", "sequence"]?.list != nil
                    && nodesJ.allSatisfy { $0.v is String }
            }
            edgesJ = p["edges", "links", "arrows", "connections", "relations", "lines"]?.list ?? []
        }

        // 分组：flow 上写的 groups（组 id → 标题、组员）
        var groupTitle: [String: String] = [:], memberGroup: [String: String] = [:]
        let gj = p["groups", "clusters", "layers", "lanes", "modules"]
        func addGroup(_ key: String, _ title: String, _ members: [VJ]) {
            groupTitle[key] = title
            for m in members { if let id = m.text, memberGroup[id] == nil { memberGroup[id] = title } }
        }
        if let l = gj?.list {
            for g in l {
                guard let key = g["id", "key", "title", "name", "label"]?.text else { continue }
                addGroup(key, g["title", "label", "name"]?.text ?? key, g["nodes", "members", "items", "children", "ids"]?.list ?? [])
            }
        } else if let d = gj?.dict {
            for k in d.keys.sorted() { addGroup(k, k, VJ(d[k])?.list ?? []) }
        }

        // 节点
        var nodes: [AIViewFlow.Node] = []
        var seen = Set<String>()
        var inline: [(from: String, j: VJ)] = []
        for j in nodesJ {
            var n: AIViewFlow.Node
            if let s = j.text, j.v is String { n = AIViewFlow.Node(id: s, title: s) }
            else if let l = j.list, let id = l.first?.text {
                n = AIViewFlow.Node(id: id, title: l.count > 1 ? l[1].text ?? id : id, sub: l.count > 2 ? l[2].text : nil)
            } else if j.dict != nil {
                let id = j["id", "key", "name", "node"]?.text, title = j["title", "label", "t", "text", "name", "caption"]?.text
                guard let key = id ?? title else { issues.append("关系图里有个节点没写 id 和标题，跳过"); continue }
                n = AIViewFlow.Node(id: key, title: title ?? key, sub: j["sub", "s", "subtitle", "detail", "desc", "note"]?.text)
                n.tone = tone(j["tone", "color", "status", "level", "state"]?.text)
                if j["warn", "amber", "alert", "highlight"]?.flag == true { n.tone = .warn }
                n.group = j["group", "g", "layer", "lane", "cluster", "module", "zone", "in"]?.text
                if let to = j["to", "next", "targets", "children", "out", "outs", "then"] { inline.append((key, to)) }
            } else { continue }
            if seen.contains(n.id) { issues.append("关系图里节点 id「\(n.id)」重复，只留第一个"); continue }
            seen.insert(n.id)
            if let g = n.group { n.group = groupTitle[g] ?? g } else { n.group = memberGroup[n.id] }
            nodes.append(n)
        }

        // 连线（先收成「起点名、终点名」，再对号）
        var raw: [(a: String, b: String, label: String?, dashed: Bool)] = edgesJ.compactMap(edge)
        if edgesJ.count > raw.count { issues.append("关系图里有 \(edgesJ.count - raw.count) 条连线看不懂，跳过") }
        for (from, j) in inline {
            for t in j.list ?? [j] {
                if let s = t.text, t.v is String { raw.append((from, s, nil, false)) }
                else if let l = t.list, let s = l.first?.text { raw.append((from, s, l.count > 1 ? l[1].text : nil, false)) }
                else if let s = t["to", "id", "target", "node"]?.text {
                    raw.append((from, s, t["label", "text", "l", "note", "title"]?.text, t["dashed", "dash", "dotted"]?.flag == true))
                }
            }
        }
        if chain, raw.isEmpty, nodes.count > 1 { for i in 1..<nodes.count { raw.append((nodes[i - 1].id, nodes[i].id, nil, false)) } }
        // 没写节点、只写了连线：节点从连线里收（按出现的顺序）
        let declared = !nodes.isEmpty
        if !declared {
            for e in raw { for id in [e.a, e.b] where !seen.contains(id) { seen.insert(id); nodes.append(AIViewFlow.Node(id: id, title: id)) } }
        }
        func index(_ name: String) -> Int? {
            if let i = nodes.firstIndex(where: { $0.id == name }) { return i }
            let low = name.lowercased()
            return nodes.firstIndex { $0.id.lowercased() == low } ?? nodes.firstIndex { $0.title == name }
        }
        var edges: [AIViewFlow.Edge] = []
        for e in raw {
            guard let a = index(e.a), let b = index(e.b) else {
                let missing = index(e.a) == nil ? e.a : e.b
                issues.append("关系图的连线「\(e.a) → \(e.b)」连到不存在的节点「\(missing)」，没画")
                continue
            }
            if a == b { issues.append("关系图里「\(nodes[a].title)」连到自己的线没画"); continue }
            // 同一对节点同一个方向写了两次：只画一条（标注取写了的那条）
            if let k = edges.firstIndex(where: { $0.from == a && $0.to == b }) {
                if edges[k].label == nil { edges[k].label = e.label }
                continue
            }
            edges.append(AIViewFlow.Edge(from: a, to: b, label: e.label, dashed: e.dashed))
        }
        guard !nodes.isEmpty else { return nil }

        // 上限：节点按写的顺序留前 12 个，连到后面的线一起不画；连线留前 24 条；分组留前 4 个
        var flow = AIViewFlow(nodes: nodes, edges: edges)
        if nodes.count > maxFlowNodes {
            flow.more = nodes.count - maxFlowNodes
            flow.nodes = Array(nodes.prefix(maxFlowNodes))
            flow.edges = edges.filter { $0.from < maxFlowNodes && $0.to < maxFlowNodes }
            let cut = edges.count - flow.edges.count
            issues.append("flow 有 \(nodes.count) 个节点，只画前 \(maxFlowNodes) 个" + (cut > 0 ? "（连到后面的 \(cut) 条线也没画）" : ""))
        }
        if flow.edges.count > maxFlowEdges {
            issues.append("flow 有 \(flow.edges.count) 条连线，只画前 \(maxFlowEdges) 条")
            flow.edges = Array(flow.edges.prefix(maxFlowEdges))
        }
        var groups: [String] = []
        for n in flow.nodes { if let g = n.group, !groups.contains(g) { groups.append(g) } }
        if groups.count > maxFlowGroups {
            issues.append("flow 有 \(groups.count) 个分组，只画前 \(maxFlowGroups) 个框")
            let keep = Set(groups.prefix(maxFlowGroups))
            for i in flow.nodes.indices where flow.nodes[i].group.map({ !keep.contains($0) }) == true { flow.nodes[i].group = nil }
        }
        let d = p["dir", "direction", "layout", "orient", "orientation", "rankdir"]?.text?.lowercased()
        if let d, ["right", "lr", "rl", "horizontal", "h", "row", "x", "across", "横", "横向", "横着", "左右", "从左到右", "→"].contains(d) { flow.dir = .right }
        return .flow(flow)
    }

    /// 连线：[a, b] / [a, b, "标注"] / [a, b, "标注", "dashed"] / {from, to, label, dashed} / "a -> b：标注"（"-->" 是虚线）
    private static func edge(_ j: VJ) -> (a: String, b: String, label: String?, dashed: Bool)? {
        let dashWords: Set<String> = ["dashed", "dash", "dotted", "dot", "optional", "async", "weak", "虚线"]
        if let l = j.list, l.count >= 2, let a = l[0].text, let b = l[1].text {
            var label: String?, dashed = false
            for e in l.dropFirst(2) {
                if let n = e.v as? NSNumber, n.isBool { dashed = n.boolValue }
                else if let t = e.text { if dashWords.contains(t.lowercased()) { dashed = true } else if label == nil { label = t } }
                else if e.dict != nil {
                    label = label ?? e["label", "text", "l"]?.text
                    if e["dashed", "dash", "dotted"]?.flag == true { dashed = true }
                }
            }
            return (a, b, label, dashed)
        }
        if let s = j.text, j.v is String { return arrowEdge(s) }
        guard j.dict != nil, let a = j["from", "source", "src", "start", "a", "f"]?.text, let b = j["to", "target", "dst", "dest", "end", "b"]?.text else { return nil }
        let style = j["style", "line", "kind", "type"]?.text?.lowercased()
        let dashed = j["dashed", "dash", "dotted", "optional", "weak", "async"]?.flag == true || style.map { dashWords.contains($0) } == true
        return (a, b, j["label", "text", "l", "note", "title", "name", "desc"]?.text, dashed)
    }

    /// "a -> b" / "a → b" / "a => b" / "a --> b"（虚线）/ 后面跟「：标注」
    private static func arrowEdge(_ s: String) -> (a: String, b: String, label: String?, dashed: Bool)? {
        for (tok, dashed) in [("-->", true), ("..>", true), ("->", false), ("=>", false), ("→", false), ("⇒", false), ("⟶", false)] {
            guard let r = s.range(of: tok) else { continue }
            let a = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            var rest = s[r.upperBound...]
            var label: String?
            if let c = rest.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                label = rest[rest.index(after: c)...].trimmingCharacters(in: .whitespaces)
                rest = rest[..<c]
            }
            let b = rest.trimmingCharacters(in: .whitespaces)
            guard !a.isEmpty, !b.isEmpty else { return nil }
            return (a, b, label?.isEmpty == false ? label : nil, dashed)
        }
        return nil
    }

    // MARK: 折线

    private static func line(_ p: VJ, _ issues: inout [String]) -> AIViewBlock? {
        // 系列：series 数组 / {名字: 点} / 直接写 points
        var rawSeries: [(VJ?, VJ)] = []   // (系列对象, 点)
        if let l = p["series", "lines", "datasets"]?.list {
            for s in l {
                if let pts = s["points", "pts", "data", "values", "y", "ys"] { rawSeries.append((s, pts)) }
                else if s.list != nil { rawSeries.append((nil, s)) }
            }
        } else if let d = p["series", "lines"]?.dict {
            for k in d.keys.sorted() { if let v = VJ(d[k]) { rawSeries.append((VJ(["name": k]), v)) } }
        } else if let pts = p["points", "pts", "data", "values"] {
            rawSeries.append((p, pts))
        } else if p.list != nil {
            rawSeries.append((nil, p))
        }
        guard !rawSeries.isEmpty else { return nil }

        // x 的标签（类别轴）
        let xj = p["x", "x_axis", "xaxis"]
        let labels = (p["labels", "x_labels", "categories", "xs"]?.list ?? xj?.list ?? xj?["labels", "categories"]?.list ?? []).compactMap(\.text)

        // 先把所有 x 收齐，判断是数字、日期还是类别
        var rawPts: [[(VJ?, Double)]] = []
        for (_, pj) in rawSeries {
            var pts: [(VJ?, Double)] = []
            if let l = pj.list {
                for (i, e) in l.enumerated() {
                    if let pair = e.list, pair.count >= 2, let y = pair[1].number { pts.append((pair[0], y)) }
                    else if let y = e["y", "v", "value", "val"]?.number { pts.append((e["x", "t", "d", "date", "day", "time", "label", "k"], y)) }
                    else if let y = e.number { pts.append((VJ(Double(i)), y)) }
                }
            } else if let d = pj.dict {
                for (k, v) in d { if let y = VJ(v)?.number { pts.append((VJ(k), y)) } }
            }
            rawPts.append(pts)
        }
        var axis = AIViewLine.Axis.number
        // 写成字符串、又不是纯数字的 x：全是日期 → 日期轴，否则类别轴
        let xTexts = rawPts.joined().compactMap { $0.0 }.filter { j in (j.v as? String).map { Double($0.trimmingCharacters(in: .whitespaces)) == nil } ?? false }
        if xj?["type"]?.text?.lowercased() == "date" || p["x_type", "xtype"]?.text?.lowercased() == "date" { axis = .date }
        if !xTexts.isEmpty { axis = xTexts.allSatisfy({ $0.text.flatMap(dayNumber) != nil }) ? .date : .category([]) }
        var cats = labels
        func xValue(_ j: VJ?) -> Double? {
            guard let j else { return nil }
            switch axis {
            case .date: return j.text.flatMap(dayNumber) ?? j.number
            case .number: return j.number
            case .category:
                if let n = j.v as? NSNumber, !n.isBool { return n.doubleValue }
                guard let t = j.text else { return nil }
                if let i = cats.firstIndex(of: t) { return Double(i) }
                cats.append(t)
                return Double(cats.count - 1)
            }
        }
        if case .category = axis {} else if !labels.isEmpty && xTexts.isEmpty && rawPts.joined().allSatisfy({ $0.0?.v is NSNumber }) {
            axis = .category(labels)   // 纯数组 + labels：类别轴
        }

        var line = AIViewLine()
        var decimals = 0
        for (n, (sj, _)) in rawSeries.enumerated() {
            var pts = rawPts[n].compactMap { e in xValue(e.0).map { AIViewLine.Point(x: $0, y: e.1) } }
            if pts.isEmpty { continue }
            if case .category = axis {} else { pts.sort { $0.x < $1.x } }
            for p in pts { decimals = max(decimals, decimalPlaces(p.y)) }
            var s = AIViewLine.Series(name: sj?["name", "label", "title", "t"]?.text ?? (rawSeries.count == 1 ? "" : "系列 \(n + 1)"), points: pts)
            s.color = sj?["color", "colour", "stroke", "c"]?.text.flatMap(AIViewColor.parse)
            let style = sj?["style", "line_style", "linestyle"]?.text?.lowercased()
            if let d = sj?["dash"]?.text, d.contains(where: { $0 == " " || $0 == "," }) {
                let parts = d.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }.map { CGFloat($0) }
                if parts.count >= 2 { s.dash = parts }
            } else if sj?["dotted"]?.flag == true || style == "dotted" || style == "dot" || sj?["projection", "forecast", "projected"]?.flag == true {
                s.dash = [2, 4]
            } else if sj?["dashed", "dash"]?.flag == true || style == "dashed" || style == "dash" {
                s.dash = [5, 4]
            }
            s.area = sj?["area", "fill", "filled"]?.flag ?? false
            // 末端标签：写字就用字；true = 写最后一个数
            if let e = sj?["end", "end_label", "label_end", "tail"] {
                let yes = (e.v as? NSNumber).map { $0.isBool && $0.boolValue } ?? ["true", "yes"].contains((e.v as? String)?.lowercased() ?? "")
                if yes { s.endLabel = AIViewSpec.format(pts.last!.y, decimals: nil) }
                else if !((e.v as? NSNumber)?.isBool ?? false), let t = e.text { s.endLabel = t }
            }
            s.width = sj?["width", "w", "stroke_width"]?.number.map { CGFloat($0) }
            line.series.append(s)
        }
        guard !line.series.isEmpty else { return nil }
        if case .category = axis { axis = .category(cats) }
        line.axis = axis
        line.decimals = min(2, decimals)

        // 刻度：[[x, "10 月"]] / [{x, label}] / ["一月", …]（类别轴）
        for t in p["ticks", "x_ticks"]?.list ?? xj?["ticks"]?.list ?? [] {
            if let pair = t.list, pair.count >= 2, let x = xValue(pair[0]), let l = pair[1].text { line.ticks.append(.init(x: x, label: l)) }
            else if let x = xValue(t["x", "d", "at", "date"]), let l = t["label", "t", "text"]?.text { line.ticks.append(.init(x: x, label: l)) }
        }
        // 上限线
        if let c = p["cap", "limit", "budget", "target", "ceiling", "threshold", "max_line", "goal"] {
            if let v = c.number, c.dict == nil { line.cap = v } else { line.cap = c["value", "v", "y"]?.number; line.capLabel = c["label", "t", "text", "name"]?.text }
        }
        // 「今天」
        if let nj = p["now", "today", "current", "marker", "cursor"] {
            if nj.dict != nil { line.now = xValue(nj["x", "d", "at", "date", "value"]); line.nowLabel = nj["label", "t", "text"]?.text }
            else if nj.flag == true, case .date = axis { line.now = floor(Date().timeIntervalSince1970 / 86400) }
            else { line.now = xValue(nj) }
        }
        // 标注点
        let mj = p["marks", "mark", "hit", "hits", "annotations", "annotation", "points_of_interest", "callouts"]
        for m in mj?.list ?? (mj.map { [$0] } ?? []) {
            guard let x = xValue(m["x", "d", "at", "date"]), let l = m["label", "t", "text", "title"]?.text else { continue }
            line.marks.append(.init(x: x, y: m["y", "v", "value"]?.number, label: l))
        }
        line.unit = p["unit", "y_unit", "u", "suffix"]?.text
        let yj = p["y", "y_axis", "yaxis"]
        line.yMin = p["y_min", "ymin", "min"]?.number ?? yj?["min"]?.number
        line.yMax = p["y_max", "ymax", "max"]?.number ?? yj?["max"]?.number
        if let h = p["hint", "legend_hint"] { line.hint = h.text ?? "" }
        if line.series.count > 5 { issues.append("line 有 \(line.series.count) 条系列，只画前 5 条"); line.series = Array(line.series.prefix(5)) }
        return .line(line)
    }

    /// 日期 → 1970-01-01（UTC）起的天数：2026-11-23 / 2026/11/23 10:00 / 2026-11-23T10:00:00Z / 11-23 / 11/23 / 11月23日 / 2026-11
    static func dayNumber(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.contains(where: { "-/.月年".contains($0) }), t.first?.isNumber == true else { return nil }
        let n = t.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).compactMap { Int($0) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var c = DateComponents()
        if n.count >= 2, n[0] > 31 {
            c.year = n[0]; c.month = n[1]; c.day = n.count >= 3 ? n[2] : 1
            if n.count >= 5 { c.hour = n[3]; c.minute = n[4] }
        } else if n.count >= 2, t.contains(where: { "-/月".contains($0) }) {
            c.year = cal.component(.year, from: Date()); c.month = n[0]; c.day = n[1]
            if n.count >= 4 { c.hour = n[2]; c.minute = n[3] }
        } else { return nil }
        guard let m = c.month, (1...12).contains(m), let d = c.day, (1...31).contains(d), let date = cal.date(from: c) else { return nil }
        return date.timeIntervalSince1970 / 86400
    }

    private static func decimalPlaces(_ v: Double) -> Int {
        for d in 0...2 { let k = pow(10, Double(d)); if abs(v * k - (v * k).rounded()) < 1e-6 { return d } }
        return 2
    }

    /// bridge：{"save": 0} / {"save": "a0"} / {"save": "0"} / ["save", "open"]（按顺序对第 0、1 个动作）/ [{"id": "save", "action": 0}]
    private static func parseBridge(_ j: VJ?) -> [(String, Int)] {
        guard let j else { return [] }
        func index(_ v: VJ?) -> Int? {
            guard let v else { return nil }
            if let n = v.v as? NSNumber, !n.isBool { return n.intValue >= 0 ? n.intValue : nil }
            guard var s = v.text?.lowercased() else { return nil }
            if s.hasPrefix("a") { s.removeFirst() }
            return Int(s).flatMap { $0 >= 0 ? $0 : nil }
        }
        if let d = j.dict { return d.compactMap { k, v in index(VJ(v)).map { (k, $0) } } }
        if let l = j.list {
            return l.enumerated().compactMap { i, e in
                if let id = e.text, e.v is String { return (id, i) }
                if let id = e["id", "act", "name"]?.text, let a = index(e["action", "index", "to", "a"]) { return (id, a) }
                return nil
            }
        }
        return []
    }
}

/// 宽容地从 JSONSerialization 的结果里取值：键名不管大小写、下划线、连字符；NSNull 当没写；几个别名按顺序找
fileprivate struct VJ {
    let v: Any
    init?(_ v: Any?) {
        guard let v, !(v is NSNull) else { return nil }
        self.v = v
    }

    static func norm(_ s: String) -> String { s.lowercased().filter { $0 != "_" && $0 != "-" && $0 != " " } }

    var dict: [String: Any]? { v as? [String: Any] }
    var list: [VJ]? { (v as? [Any])?.compactMap { VJ($0) } }

    subscript(_ names: String...) -> VJ? {
        guard let d = dict else { return nil }
        for n in names {
            let k = Self.norm(n)
            if let hit = d.first(where: { Self.norm($0.key) == k }), let j = VJ(hit.value) { return j }
        }
        return nil
    }

    /// 字符串（去掉首尾空白，空的算没写）或数字的文字
    var text: String? {
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let n = v as? NSNumber, !n.isBool { return AIViewSpec.format(n.doubleValue, decimals: nil) }
        return nil
    }

    /// 数字，或字符串里的第一个数（"¥35.4 万" → 35.4，"1,280" → 1280）
    var number: Double? {
        if let n = v as? NSNumber { return n.isBool ? nil : n.doubleValue }
        guard let s = v as? String else { return nil }
        let t = s.replacingOccurrences(of: ",", with: "")
        return t.range(of: "-?[0-9]+(\\.[0-9]+)?", options: .regularExpression).flatMap { Double(t[$0]) }
    }

    var flag: Bool? {
        if let n = v as? NSNumber { return n.boolValue }
        guard let s = v as? String else { return nil }
        switch s.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "y", "1", "是", "对": return true
        case "false", "no", "n", "0", "否", "不": return false
        default: return nil
        }
    }
}

fileprivate extension NSNumber {
    var isBool: Bool { CFGetTypeID(self) == CFBooleanGetTypeID() }
}
