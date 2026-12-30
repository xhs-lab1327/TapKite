// ViewCardGallery — 视图卡（积木 + 画布）的截图画廊与自检
// 积木：Q4 花钱节奏（stats + 折线：上限线 / 今天 / 标注点 / 末端标签）、按部门汇总（bar + table）、出差行程（timeline + kv）、
// 附近的还车点（map）、整块画不出来时的 alt；检查宽容解析、上限截断、380 / 340 宽的高度、悬停看数、浅色模式也是黑块、< 0.1 秒画完。
// 关系图（flow）：简单流程、带分支和标注的下单、分组的架构图、带环的审批、超过 12 个节点的；同样查高度、展开 / 收起、浅色模式、12 个节点 < 0.1 秒。
// VIEW_GALLERY_BLOCKS_ONLY=1 只跑积木和关系图（全程离屏），到画布那段之前就退出：画布要在屏幕上开窗口。
// 画布：能用的骑行路线（SVG + 脚本，点「用这条」调 tapkite.act('save')）、想联网的、抛错的、超高的、空白的、调没声明动作的、卡死的、
// 看不清的、压字的——自检报告要正好是预期的那几类问题；卡片里的画布只有用户真点了、且声明过的 act 才触发 onAct；
// 本机起一个 TCP 服务数连接，所有画布跑完一次请求都没出去（CSP 关掉只靠规则表也一样）；导航 / 新窗口都被取消；自检 → 交回去改 2 轮 →
// 「图没画成 · 再画一次」→ 重画后出图。设置 VIEW_GALLERY_DIR=目录 时写出 PNG。全部通过退出码 0。
//
// 离屏截图：cacheDisplay 画不出毛玻璃和 WKWebView（网页在另一个进程里画）。背景照 CardGallery 的办法模拟毛玻璃，
// 画布那块用 WKWebView.takeSnapshot 的图贴上去。
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit -framework MapKit \
//   Sources/AICardModel.swift Sources/AICardProtocol*.swift Sources/AIViewSpec.swift Sources/AICardViews.swift Sources/AIViewCard.swift Sources/AICanvasSandbox.swift \
//   Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/DesignSystem.swift Tests/ViewCardGallery/main.swift -o build/view-card-gallery && VIEW_GALLERY_DIR=/tmp/view-gallery ./build/view-card-gallery
import Cocoa
import CoreImage
import Network
import WebKit

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print((ok ? "✓ " : "✗ ") + what)
    if !ok { failures.append(what) }
}
let outDir = ProcessInfo.processInfo.environment["VIEW_GALLERY_DIR"]
if let outDir { try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true) }

func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
@discardableResult
func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return cond()
}

// MARK: - 本机 TCP 服务：数有没有请求出去

var connections: [String] = []
let listener = try! NWListener(using: .tcp, on: .any)
listener.newConnectionHandler = { c in
    connections.append("\(c.endpoint)")
    print("  !! 有连接进来：\(c.endpoint)")
    c.start(queue: .main)
    c.cancel()
}
listener.start(queue: .main)
waitUntil(5) { (listener.port?.rawValue ?? 0) > 0 }
let port = Int(listener.port?.rawValue ?? 0)
check(port > 0, "本机 TCP 服务起来了（端口 \(port)），用来数画布有没有请求出去")
func local(_ s: String) -> String { s.replacingOccurrences(of: "PORT", with: "\(port)") }

// MARK: - 示例数据（照审阅页移植）

let q4JSON = """
{ // Agent 写的 tapkite 块（JSON5：注释、尾逗号、单引号都收）
  type: 'view', title: 'Q4 花钱节奏', icon: 'com.apple.iWork.Numbers', note: 'Numbers · Q4 预算',
  alt: '花得比时间快：时间过了 58%，预算已经用掉 69%，照这个速度 12/16 就花完。',
  blocks: [
    { stats: [ { value: '86.0', unit: '万', label: '已花 · 预算 124 万' },
               { value: '69%', label: '预算用掉 · 时间过了 58%' },
               { value: '12/16', label: '照这个速度花完', tone: 'warn' }, ] },
    { line: { series: [
                { name: '实际', points: [['2026-10-01', 0], ['2026-10-08', 6.8], ['2026-10-15', 14.1], ['2026-10-22', 22.5], ['2026-10-29', 31],
                                         ['2026-11-05', 41.6], ['2026-11-12', 55.2], ['2026-11-19', 72.4], ['2026-11-23', 86]], area: true },
                { name: '照这个速度', points: [{ x: '2026-11-23', y: 86 }, { x: '2026-12-31', y: 149 }], color: 'amber', dotted: true, end: '149' },
                { name: '预算节奏', points: [['2026-10-01', 0], ['2026-12-31', 124]], color: 'gray', dashed: true }, ],
              cap: { value: 124, label: '上限 124' }, now: '2026-11-23', unit: '万',
              marks: [{ x: '2026-12-16', y: 124, label: '12/16 花完' }] } },
    { kv: [['涨得最快', '官网改版 · 11 月多花 12.4 万'], ['最大一笔', '外包尾款 18 万 · 11/12']] },
  ],
  actions: [{ title: '打开工作表', url: 'numbers://' }, { title: '每周一提醒我看', do: 'agent' }],
}
"""

let deptJSON: [String: Any] = [
    "type": "view", "Title": "按部门汇总", "icon": "chart.bar.xaxis", "note": "Q4 预算 · 实际",
    "blocks": [
        ["type": "bars", "items": [["label": "研发", "value": 118, "base": 110, "display": "118.0"], ["label": "市场", "value": 66.3, "base": 70],
                                   ["label": "设计", "value": 42.6, "base": 44], ["label": "行政", "value": 12.1]]],
        ["table": ["columns": ["方案", "价格", "席位", "支持"],
                   "rows": [["基础版", "¥9,800", "20", "工作日"], ["专业版", "¥24,000", "80", "7×12"], ["企业版", "¥68,000", "不限", "7×24 专人"]]]],
        ["mystery_widget": ["foo": 1]],
    ],
]

let tripJSON: [String: Any] = [
    "type": "view", "title": "出差行程", "icon": "airplane", "note": "周三 · 上海",
    "blocks": [
        ["timeline": [["time": "07:40", "title": "虹桥 T2 起飞 · MU5102", "sub": "提前 1 小时到，值机已办好", "state": "done"],
                      ["time": "10:30", "title": "客户拜访 · 静安嘉里中心", "sub": "带上合同终稿", "now": true],
                      ["time": "14:00", "title": "和 Mia 过方案", "sub": "会议室 3F-2"],
                      ["time": "19:20", "title": "返程 · MU5137"]]],
        ["kv": ["酒店": "不住", "报销": "打车 + 午餐，回来交单"]],
    ],
]

let mapJSON: [String: Any] = [
    "type": "view", "title": "附近的还车点", "icon": "bicycle", "note": "滨海步道沿线",
    "blocks": [
        ["map": ["points": [["lat": 22.5125, "lon": 113.9420, "title": "海岸城", "sub": "空位 12 · 地铁口旁"],
                            ["lat": 22.5160, "lon": 113.9520, "title": "人才公园", "sub": "空位 6"],
                            ["lat": 22.5215, "lon": 113.9655, "title": "红树林", "sub": "空位 18"]]]],
        ["stats": [["v": "3", "u": "个", "t": "沿线还车点"], ["v": "36", "t": "空位合计", "tone": "good"]]],
    ],
]

let altJSON: [String: Any] = ["type": "view", "title": "季度对比", "icon": "chart.xyaxis.line",
                              "alt": "Q3 花了 102 万，Q4 照这个速度会到 149 万，多出 46%。",
                              "blocks": [["sparkle3d": ["x": 1]], ["line": ["series": []]]]]

// MARK: - 解析

print("— 解析")
let q4 = AIViewSpec.parse(jsonString: q4JSON)
check(q4 != nil, "JSON5（注释、单引号、尾逗号、键不加引号）能解析")
let q4s = q4 ?? AIViewSpec(title: "")
check(q4s.title == "Q4 花钱节奏" && q4s.icon == "com.apple.iWork.Numbers" && q4s.note == "Numbers · Q4 预算" && q4s.alt?.hasPrefix("花得比时间快") == true,
      "标题、图标、灰字、alt")
check(q4s.blocks.map(\.name) == ["stats", "line", "kv"], "积木按顺序：stats → line → kv（\(q4s.blocks.map(\.name))）")
if case .stats(let s)? = q4s.blocks.first {
    check(s.count == 3 && s[0].value == "86.0" && s[0].unit == "万" && s[2].tone == .warn, "stats：值、单位、琥珀色调")
}
if q4s.blocks.count > 1, case .line(let l) = q4s.blocks[1] {
    let d0 = AIViewSpec.dayNumber("2026-10-01") ?? 0
    check(l.axis == .date && l.series.count == 3, "line：日期轴、3 条系列")
    check(l.series[0].area && l.series[1].dash == [2, 4] && l.series[2].dash == [5, 4] && l.series[1].endLabel == "149", "line：面积、点线、虚线、末端标签")
    check(l.cap == 124 && l.capLabel == "上限 124" && l.now.map { $0 - d0 } == 53 && l.unit == "万", "line：上限 124、今天 = 10/1 后第 53 天、单位")
    check(l.marks.count == 1 && l.marks[0].label == "12/16 花完" && l.marks[0].x - d0 == 76, "line：标注点 12/16 花完")
    check(l.decimals == 1, "line：数据最多 1 位小数")
}
let dept = AIViewSpec.parse(deptJSON)!
check(dept.title == "按部门汇总" && dept.blocks.map(\.name) == ["bar", "table"], "大小写不同的键（Title）、type 写法（bars + items）、不认识的积木跳过")
check(dept.issues.contains { $0.contains("mystery_widget") }, "不认识的积木记进 issues：\(dept.issues)")
if case .bar(let b)? = dept.blocks.first { check(b.count == 4 && b[0].base == 110 && b[0].display == "118.0", "bar：基准、显示的字") }
let trip = AIViewSpec.parse(tripJSON)!
if case .timeline(let e)? = trip.blocks.first {
    check(e.count == 4 && e[0].state == .done && e[1].state == .now && e[2].state == .normal, "timeline：做完 / 进行中 / 之后")
}
if trip.blocks.count > 1, case .kv(let kv) = trip.blocks[1] { check(kv.count == 2, "kv 写成对象也收（顺序按键名）") }
let top = AIViewSpec.parse(["title": "直接写在顶上", "kv": [["a", "b"]], "stats": [["value": "1", "label": "x"]]])!
check(top.blocks.map(\.name) == ["stats", "kv"], "没写 blocks：顶上的 stats / kv 也认，按常见顺序排")
do {
    var many: [String: Any] = ["title": "上限", "blocks": [
        ["stats": (1...4).map { ["value": "\($0)", "label": "第 \($0) 个"] }],
        ["bar": (1...7).map { ["b\($0)", $0] }],
        ["table": ["header": ["a", "b", "c", "d", "e", "f"], "rows": (1...10).map { i in (1...6).map { "\(i)-\($0)" } }]],
        ["timeline": (1...8).map { ["time": "0\($0):00", "title": "事 \($0)"] }],
    ]]
    many["note"] = "截断"
    let s = AIViewSpec.parse(many)!
    var counts: [Int] = []
    for b in s.blocks {
        switch b {
        case .stats(let x): counts.append(x.count)
        case .bar(let x): counts.append(x.count)
        case .table(let t): counts += [t.columns.count, t.rows.count, t.more, t.rows.allSatisfy { $0.count == 4 } ? 1 : 0]
        case .timeline(let x): counts.append(x.count)
        default: break
        }
    }
    check(counts == [3, 5, 4, 8, 2, 1, 6], "上限：stats 3、bar 5、table 4 列 8 行（还有 2 行）、timeline 6（\(counts)）")
    check(s.issues.count == 4, "截掉的都记进 issues（\(s.issues.count) 条）")
}
do {
    // 表格超过 8 行：先露 8 行，「还有 N 行」点一下展开、再点收起；展开后不按 480pt 截
    func tableSpec(_ n: Int) -> AIViewSpec {
        AIViewSpec.parse(["type": "view", "title": "场景", "blocks": [
            ["stats": [["label": "完整能做", "value": "9"]]],
            ["table": ["columns": ["场景", "卡片", "状态"], "rows": (1...n).map { ["场景 \($0)", "选项卡", "不用数据"] }]],
        ]])!
    }
    let s = tableSpec(19)
    if case .table(let t)? = s.blocks.last {
        check(t.rows.count == 8 && t.more == 11 && t.hidden.count == 11, "19 行的表格：先露 8 行，另外 11 行留着（\(t.rows.count) / \(t.more) / \(t.hidden.count)）")
    } else { check(false, "19 行的表格解析出来") }
    if case .table(let t)? = tableSpec(100).blocks.last {
        check(t.more == 92 && t.hidden.count == AIViewSpec.maxTableRows - 8, "100 行：写「还有 92 行」，留到 60 行为止（\(t.hidden.count)）")
    }
    let v = AIViewBlocksView(spec: s, width: 348)
    let h0 = v.intrinsicContentSize.height
    var changed = 0
    v.onHeightChange = { changed += 1 }
    check(v.setTableExpanded(true), "有能展开的表格")
    let h1 = v.intrinsicContentSize.height
    check(h1 > h0 + 11 * 20 && changed == 1, "展开：多出 11 行的高度、通知卡片变高（\(Int(h0)) → \(Int(h1))）")
    check(h1 > AIViewBlocksView.maxHeight || v.droppedBlocks == 0, "展开后表格没有因为超过 480pt 整块不画（没画的 \(v.droppedBlocks) 块）")
    check(!v.setMoreExpanded(true), "表格展开后超过 480pt：全都画着，底下不出「下面还有 N 块」（以前会出，点了什么都不变）")
    v.setTableExpanded(false)
    check(v.intrinsicContentSize.height == h0 && changed == 2, "收起：回到原来的高度")
    let small = AIViewBlocksView(spec: tableSpec(5), width: 348)
    check(!small.setTableExpanded(true), "不到 8 行的表格没有展开这回事")
    // 格子里的字放不下：折行显示全（不是折两行就省略）；折了 4 行还放不下的才省略，底下「展开全文」
    func memSpec(_ last: String) -> AIViewSpec {
        AIViewSpec.parse(["type": "view", "title": "发布前检查", "blocks": [["table": ["columns": ["环节", "谁来做", "备注"], "rows": [
            ["代码评审", "提交人找两位同事，留 2 天", "上周那次「改登录页」"],
            ["截图对比 ✅已开", "流水线跑 runSnapshotTests", "深色、大字号都截"],
            ["真机验证", "测试同学按清单过", "上个月报过的那台旧机型（借不到真机，暂时只能用模拟器）"],
            ["灰度发布", "运营挑一批用户", last],
        ]]]]])!
    }
    let mem = AIViewBlocksView(spec: memSpec("先放给一小部分用户（崩溃率低于 0.1% 才全量）"), width: 348)
    let m2 = AIViewBlocksView(spec: memSpec("短"), width: 348)
    check(mem.intrinsicContentSize.height >= m2.intrinsicContentSize.height + 14, "格子里三行的字：那一行长到三行高（\(Int(m2.intrinsicContentSize.height)) → \(Int(mem.intrinsicContentSize.height))）")
    check(!mem.setTableExpanded(true), "四行以内放得下：没有「展开全文」")
    let huge = AIViewBlocksView(spec: memSpec(String(repeating: "先放给一小部分用户，看两天。", count: 12)), width: 348)
    let g0 = huge.intrinsicContentSize.height
    check(huge.setTableExpanded(true) && huge.intrinsicContentSize.height > g0 + 40, "折四行还放不下：能展开看全（\(Int(g0)) → \(Int(huge.intrinsicContentSize.height))）")
    huge.setTableExpanded(false)
    check(huge.intrinsicContentSize.height == g0, "再收起：回到四行")
    if let dir = outDir {
        for (name, v) in [("table-wrap", mem), ("table-wrap-clipped", huge)] {
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 372, height: v.intrinsicContentSize.height + 24))
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
            v.setFrameOrigin(NSPoint(x: 12, y: 12))
            host.addSubview(v)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
    // 键值里很长的一段：先截住、下面一行「展开全文」，展开后整段都在
    let long = String(repeating: "周三下午的评审拖到了五点，几个没定的问题留到下次再碰一碰。", count: 12)
    let kvSpec = AIViewSpec.parse(["type": "view", "title": "纪要", "blocks": [["kv": [["k": "正文", "v": long], ["k": "建议", "v": "下次先把议程发出来"]]]]])!
    let kv = AIViewBlocksView(spec: kvSpec, width: 348)
    let k0 = kv.intrinsicContentSize.height
    check(kv.setKVExpanded(true), "键值里有截断的长文字：能展开")
    let k1 = kv.intrinsicContentSize.height
    check(k1 > k0 + 60, "展开全文：变高（\(Int(k0)) → \(Int(k1))）")
    kv.setKVExpanded(false)
    check(kv.intrinsicContentSize.height == k0, "收起：回到原来的高度")
    let shortKV = AIViewBlocksView(spec: AIViewSpec.parse(["type": "view", "title": "x", "blocks": [["kv": [["k": "建议", "v": "下次先把议程发出来"]]]]])!, width: 348)
    check(!shortKV.setKVExpanded(true), "不长的键值没有展开这回事")
}
do {
    let c = AIViewSpec.parse(["type": "view", "kind": "canvas", "title": "骑行路线", "height": 400, "html": "<svg></svg>",
                              "bridge": ["save": "a0", "open": 1, "bad": "x"]])!
    check(c.isCanvas && c.canvas?.height == 320 && c.blocks.isEmpty, "画布：kind canvas，高度 400 → 320")
    check(c.issues.contains { $0.contains("alt") } && c.canvas?.alt == "骑行路线", "画布缺 alt：记 issue、先用标题顶着")
    check(c.canvas?.bridge == ["save": 0, "open": 1], "bridge：\"a0\" / 1 都认，看不懂的丢掉（\(c.canvas?.bridge ?? [:])）")
    let acts = [AICardAction(title: "存到地图收藏", kind: .agent, style: .primary), AICardAction(title: "在地图打开", kind: .open, url: "maps://")]
    check(c.canvas?.actionKey(for: "save") == "a0" && c.canvas?.action(for: "open", in: acts)?.title == "在地图打开"
          && c.canvas?.action(for: "nope", in: acts) == nil, "bridge → 卡片按钮的 key / 动作；没声明的 nil")
    let nested = AIViewSpec.parse(["title": "x", "canvas": ["html": "<b>hi</b>", "h": 150, "alt": "一段字"], "bridge": ["save"]])
    check(nested?.canvas?.height == 150 && nested?.canvas?.alt == "一段字" && nested?.canvas?.bridge == ["save": 0], "画布写在 canvas 里也收；bridge 写成数组按顺序")
}
check(AIViewSpec.parse(["type": "view", "title": "空的"]) == nil, "什么都没有 → nil")
let alt = AIViewSpec.parse(altJSON)!
check(alt.blocks.isEmpty && alt.alt != nil && alt.issues.count == 2, "积木全都画不了：留着 alt（issues \(alt.issues.count) 条）")
check(AIViewSpec.dayNumber("2026-11-23")! - AIViewSpec.dayNumber("2026/10/01 08:00")!.rounded(.down) == 53 && AIViewSpec.dayNumber("10 月") == nil
      && AIViewSpec.dayNumber("Q4") == nil, "日期：2026-11-23 / 2026/10/01 08:00 认，「10 月」「Q4」不当日期")
let cat = AIViewSpec.parse(["title": "类别轴", "line": ["labels": ["一月", "二月", "三月"], "data": [3, 5, 4]]])!
if case .line(let l)? = cat.blocks.first { check(l.axis == .category(["一月", "二月", "三月"]) && l.series[0].points.map(\.y) == [3, 5, 4], "纯数组 + labels → 类别轴") }

// MARK: - 卡片外壳（测试用：照卡片的标题那行 + 按钮排出来）

final class Flipped: NSView { override var isFlipped: Bool { true } }

final class FakeButton: NSView {
    let w: CGFloat
    private let label: NSAttributedString
    private let primary: Bool
    private let icon: NSImage?
    init(_ t: String, primary: Bool = false, symbol: String? = nil) {
        self.primary = primary
        label = AIViewStyle.text(t, AIViewStyle.font(12.5, .medium), primary ? AIViewStyle.ink : AIViewStyle.t1)
        icon = symbol.flatMap { AIViewStyle.symbol($0, 11.5) }
        w = ceil(13 + (icon == nil ? 0 : 19) + AIViewStyle.size(label).width + 13)
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: 32))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        (primary ? NSColor.white : NSColor(white: 1, alpha: 0.1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
        var x: CGFloat = 13
        if let icon {
            let t = NSImage(size: icon.size, flipped: false) { r in icon.draw(in: r); (self.primary ? AIViewStyle.ink : AIViewStyle.t1).set(); r.fill(using: .sourceAtop); return true }
            t.draw(in: NSRect(x: x, y: (32 - icon.size.height) / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += 19
        }
        AIViewStyle.draw(label, in: NSRect(x: x, y: 0, width: bounds.width - x - 13, height: 32))
    }
}

final class Header: NSView {
    let icon: String?, title: String, note: String?
    init(icon: String?, title: String, note: String?) { self.icon = icon; self.title = title; self.note = note; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        if let icon {
            if icon.contains("."), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: icon) {
                NSWorkspace.shared.icon(forFile: url.path).draw(in: NSRect(x: 0, y: 2, width: 16, height: 16))
            } else if let s = AIViewStyle.symbol(icon.contains(".") && !icon.hasPrefix("chart") ? "square.grid.2x2" : icon, 12) {
                let t = NSImage(size: s.size, flipped: false) { r in s.draw(in: r); NSColor(white: 1, alpha: 0.66).set(); r.fill(using: .sourceAtop); return true }
                t.draw(in: NSRect(x: (16 - s.size.width) / 2, y: (20 - s.size.height) / 2, width: s.size.width, height: s.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            x = 24
        }
        let t = AIViewStyle.text(title, AIViewStyle.font(12, .semibold), NSColor(white: 1, alpha: 0.66), kern: 0.24)
        let ts = AIViewStyle.size(t)
        AIViewStyle.draw(t, in: NSRect(x: x, y: 0, width: ts.width, height: 20))
        if let note {
            let n = AIViewStyle.text(note, AIViewStyle.font(11.5), AIViewStyle.t3)
            let ns = AIViewStyle.size(n)
            let nx = max(x + ts.width + 8, bounds.width - 14 - 4 - 8 - ns.width)
            AIViewStyle.draw(n, in: NSRect(x: nx, y: 0, width: bounds.width - 26 - nx, height: 20))
        }
        if let c = AIViewStyle.symbol("chevron.up", 10, .semibold) {
            let t = NSImage(size: c.size, flipped: false) { r in c.draw(in: r); AIViewStyle.t3.set(); r.fill(using: .sourceAtop); return true }
            t.draw(in: NSRect(x: bounds.width - 14 + (18 - c.size.width) / 2 - 4, y: (20 - c.size.height) / 2, width: c.size.width, height: c.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// 一张视图卡：玻璃块 + 标题那行 + 积木 / 画布 + 按钮
final class ViewCard: AIGlassBlock {
    let header: Header
    let body: NSView
    let buttons: [FakeButton]
    init(width: CGFloat, icon: String?, title: String, note: String?, body: NSView, buttons: [FakeButton]) {
        header = Header(icon: icon, title: title, note: note)
        self.body = body
        self.buttons = buttons
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        insets = NSEdgeInsets(top: 13, left: 16, bottom: 14, right: 16)
        contentView.addSubview(header)
        contentView.addSubview(body)
        buttons.forEach(contentView.addSubview)
        measureContent = { [unowned self] w in self.place(w) }
        frame.size.height = fittingHeight(forWidth: width)
    }
    required init?(coder: NSCoder) { fatalError() }
    @discardableResult func place(_ w: CGFloat) -> CGFloat {
        header.frame = NSRect(x: 0, y: 0, width: w, height: 20)
        let bh: CGFloat = (body as? AIViewBlocksView)?.height(forWidth: w) ?? (body as? AICanvasView)?.height(forWidth: w) ?? body.frame.height
        if let b = body as? AIViewBlocksView { b.width = w }
        if let c = body as? AICanvasView { c.width = w }
        body.frame = NSRect(x: 0, y: 30, width: w, height: bh)
        var y = 30 + bh
        if !buttons.isEmpty {
            y += 12
            var x: CGFloat = 0
            for b in buttons { b.frame = NSRect(x: x, y: y, width: b.w, height: 32); x += b.w + 6 }
            y += 32
        }
        return y
    }
    override func layoutContent() { place(contentView.bounds.width) }
    func refit() { frame.size.height = fittingHeight(forWidth: frame.width); needsLayout = true; layoutSubtreeIfNeeded() }
}

func blocksCard(_ s: AIViewSpec, width: CGFloat, buttons: [FakeButton] = []) -> (ViewCard, AIViewBlocksView) {
    let v = AIViewBlocksView(spec: s, width: width - 32)
    let c = ViewCard(width: width, icon: s.icon, title: s.title, note: s.note, body: v, buttons: buttons)
    c.layoutSubtreeIfNeeded()
    return (c, v)
}

// MARK: - 截图：彩色桌面 + 模拟毛玻璃 + 网页快照（照 CardGallery）

final class Desk: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        NSGradient(starting: NSColor(srgbRed: 0x1d / 255, green: 0x23 / 255, blue: 0x32 / 255, alpha: 1),
                   ending: NSColor(srgbRed: 0x2a / 255, green: 0x21 / 255, blue: 0x31 / 255, alpha: 1))?.draw(in: b, angle: -45)
        NSGradient(starting: NSColor(srgbRed: 0x41 / 255, green: 0x56 / 255, blue: 0x7e / 255, alpha: 1), ending: .clear)?
            .draw(fromCenter: NSPoint(x: b.width * 0.12, y: 0), radius: 0, toCenter: NSPoint(x: b.width * 0.12, y: 0), radius: 760, options: [])
        NSGradient(starting: NSColor(srgbRed: 0x7a / 255, green: 0x4a / 255, blue: 0x63 / 255, alpha: 1), ending: .clear)?
            .draw(fromCenter: NSPoint(x: b.width, y: b.height), radius: 0, toCenter: NSPoint(x: b.width, y: b.height), radius: 700, options: [])
        for (p, r, c) in [(NSPoint(x: b.width * 0.55, y: 160), 120.0, NSColor.systemOrange), (NSPoint(x: b.width * 0.85, y: b.height * 0.55), 150.0, NSColor.systemTeal),
                          (NSPoint(x: b.width * 0.25, y: b.height * 0.7), 110.0, NSColor.systemPink)] {
            c.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
        }
    }
}

func allViews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allViews) }
func makeRep(_ size: NSSize) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    r.size = size
    return r
}

/// 网页快照（主线程等它回来）
func webSnapshot(_ w: WKWebView) -> CGImage? {
    var out: CGImage?, done = false
    w.takeSnapshot(with: nil) { img, _ in out = img?.cgImage(forProposedRect: nil, context: nil, hints: nil); done = true }
    waitUntil(3) { done }
    return out
}

func writePNG(_ img: CGImage, _ name: String) {
    guard let outDir, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return }
    let path = "\(outDir)/\(name).png"
    try? png.write(to: URL(fileURLWithPath: path))
    print("  → \(path)")
}

var hostWindows: [NSWindow] = []

/// 一页：几列卡片，每张上面一行说明
func scene(_ name: String, columns: [[(String, ViewCard)]]) {
    guard outDir != nil else { return }
    var heights: [CGFloat] = []
    var colX: [CGFloat] = []
    var x: CGFloat = 48
    for col in columns {
        colX.append(x)
        x += (col.map(\.1.frame.width).max() ?? 380) + 56
        var y: CGFloat = 44
        for (_, v) in col { y += 22 + v.frame.height + 26 }
        heights.append(y)
    }
    let size = CGSize(width: x - 16, height: (heights.max() ?? 400) + 10)
    let root = Flipped(frame: NSRect(origin: .zero, size: size))
    let desk = Desk(frame: root.bounds)
    root.addSubview(desk)
    for (ci, col) in columns.enumerated() {
        var y: CGFloat = 44
        for (cap, v) in col {
            let l = NSTextField(labelWithString: cap)
            l.font = .systemFont(ofSize: 12, weight: .medium)
            l.textColor = NSColor(white: 1, alpha: 0.85)
            l.sizeToFit()
            let pill = NSView(frame: NSRect(x: colX[ci], y: y - 2, width: l.frame.width + 12, height: 20))
            pill.wantsLayer = true
            pill.layer?.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor
            pill.layer?.cornerRadius = 10
            root.addSubview(pill)
            l.frame = NSRect(x: colX[ci] + 6, y: y, width: l.frame.width, height: 16)
            root.addSubview(l)
            y += 22
            v.removeFromSuperview()
            v.frame.origin = NSPoint(x: colX[ci], y: y)
            root.addSubview(v)
            y += v.frame.height + 26
        }
    }
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = root
    hostWindows.append(w)
    root.layoutSubtreeIfNeeded()
    spin(0.05)

    let W = Int(size.width * 2), H = Int(size.height * 2)
    let bgRep = makeRep(size)
    desk.cacheDisplay(in: desk.bounds, to: bgRep)
    guard let bg = bgRep.cgImage else { return }
    let ci = CIImage(cgImage: bg)
    let blurred = ci.clampedToExtent().applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.8]).applyingGaussianBlur(sigma: 40).cropped(to: ci.extent)
    guard let blur = CIContext().createCGImage(blurred, from: ci.extent),
          let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    let full = CGRect(x: 0, y: 0, width: W, height: H)
    ctx.draw(bg, in: full)
    func flip(_ r: NSRect) -> CGRect { CGRect(x: r.minX * 2, y: (size.height - r.maxY) * 2, width: r.width * 2, height: r.height * 2) }
    for col in columns {
        for (_, blk) in col {
            let rect = flip(blk.convert(blk.bounds, to: root))
            let rad = AIGlassBlock.cornerRadius * 2
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -28), blur: 56, color: NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 24, dy: 24), cornerWidth: rad - 16, cornerHeight: rad - 16, transform: nil))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rad, cornerHeight: rad, transform: nil))
            ctx.clip()
            ctx.draw(blur, in: full)
            ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 0.5).cgColor)
            ctx.fill(rect)
            ctx.restoreGState()
        }
    }
    let effects = allViews(root).compactMap { $0 as? NSVisualEffectView }
    effects.forEach { $0.isHidden = true }
    desk.isHidden = true
    let fg = makeRep(size)
    root.cacheDisplay(in: root.bounds, to: fg)
    desk.isHidden = false
    effects.forEach { $0.isHidden = false }
    if let f = fg.cgImage { ctx.draw(f, in: full) }
    // 网页在另一个进程里画：贴快照（圆角 14、画布底色）
    for wv in allViews(root).compactMap({ $0 as? WKWebView }) where !wv.isHiddenOrHasHiddenAncestor && (wv.superview?.alphaValue ?? 1) > 0.5 {
        guard let img = webSnapshot(wv) else { continue }
        let r = flip(wv.convert(wv.bounds, to: root))
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 28, cornerHeight: 28, transform: nil))
        ctx.clip()
        ctx.setFillColor(AICanvasSandbox.background.cgColor)
        ctx.fill(r)
        ctx.draw(img, in: r)
        ctx.restoreGState()
        // 浮在上面的「画布 ⤢」重新叠一次
        for acc in allViews(root).compactMap({ $0 as? AICanvasAccessory }) where !acc.isHiddenOrHasHiddenAncestor {
            let ar = acc.convert(acc.bounds, to: root)
            let rep = makeRep(ar.size)
            acc.cacheDisplay(in: acc.bounds, to: rep)
            if let ai = rep.cgImage { ctx.draw(ai, in: flip(ar)) }
        }
    }
    if let out = ctx.makeImage() { writePNG(out, name) }
}

// MARK: - 积木视图

print("— 积木视图")
let q4Buttons = { [FakeButton("打开工作表", symbol: "arrow.up.right.square"), FakeButton("每周一提醒我看")] }
let (q4Card, q4View) = blocksCard(q4s, width: 380, buttons: q4Buttons())
let (q4Card340, q4View340) = blocksCard(q4s, width: 340, buttons: q4Buttons())
check(q4View.shownBlockNames == ["stats", "line", "kv"] && q4View.droppedBlocks == 0, "Q4 @380：三块都画了")
check(q4View.intrinsicContentSize.height <= AIViewBlocksView.maxHeight && q4View.intrinsicContentSize.height > 200,
      "Q4 @380：内容高 \(Int(q4View.intrinsicContentSize.height))pt（≤ 320）")
check(q4View340.intrinsicContentSize.height <= AIViewBlocksView.maxHeight && q4View340.shownBlockNames.count == 3,
      "Q4 @340：内容高 \(Int(q4View340.intrinsicContentSize.height))pt，三块都在")
let tipMid = q4View.hoverLine(atFraction: 0.45) ?? ""
check(tipMid.contains("实际") && tipMid.contains("万") && tipMid.contains("预算节奏") && !tipMid.contains("照这个速度"), "悬停在 11 月中：\(tipMid)")
let tipEnd = q4View.hoverLine(atFraction: 0.85) ?? ""
check(tipEnd.contains("照这个速度") && !tipEnd.contains("实际 "), "悬停在 12 月：\(tipEnd)")
let tipNow = q4View.hoverLine(atFraction: 53.0 / 91) ?? ""
check(tipNow.hasPrefix("11/23 · 实际 86.0 万"), "悬停在今天：\(tipNow)")
q4View.hoverLine(atFraction: nil)
do {
    let t0 = CACurrentMediaTime()
    let v = AIViewBlocksView(spec: q4s, width: 348)
    v.frame = NSRect(x: 0, y: 0, width: 348, height: v.intrinsicContentSize.height)
    let rep = makeRep(v.bounds.size)
    v.cacheDisplay(in: v.bounds, to: rep)
    let dt = CACurrentMediaTime() - t0
    check(dt < 0.1, "积木建好 + 排版 + 画一遍：\(String(format: "%.1f", dt * 1000)) ms（< 100 ms）")
}
let (deptCard, deptView) = blocksCard(dept, width: 380, buttons: [FakeButton("在 Numbers 打开", symbol: "arrow.up.right.square")])
check(deptView.shownBlockNames == ["bar", "table"], "按部门：bar + table")
let (tripCard, tripView) = blocksCard(trip, width: 380, buttons: [FakeButton("加到日历", primary: true)])
check(tripView.shownBlockNames == ["timeline", "kv"], "出差行程：timeline + kv")
let mapSpec = AIViewSpec.parse(mapJSON)!
let (mapCard, mapView) = blocksCard(mapSpec, width: 380, buttons: [FakeButton("在地图打开", symbol: "map")])
check(mapView.shownBlockNames == ["map", "stats"], "还车点：map + stats")
let (altCard, altView) = blocksCard(alt, width: 340)
check(altView.showsAlt, "积木全都画不了 → 显示 alt")
do {
    // 放不下的积木整块不画
    let big = AIViewSpec(title: "很多", blocks: q4s.blocks + dept.blocks + trip.blocks)
    let v = AIViewBlocksView(spec: big, width: 348)
    let h0 = v.intrinsicContentSize.height, n0 = v.droppedBlocks, total = big.blocks.count
    check(h0 <= AIViewBlocksView.maxHeight + 30 && n0 > 0, "超过上限的积木先不画（\(n0) 块，高 \(Int(h0))），底下留一行说还有几块")
    check(v.setMoreExpanded(true) && v.droppedBlocks == 0 && v.shownBlockNames.count == total && v.intrinsicContentSize.height > h0,
          "点「下面还有 N 块」：全画出来（\(v.shownBlockNames.count) / \(total) 块，高 \(Int(v.intrinsicContentSize.height))）")
    v.setMoreExpanded(false)
    check(v.intrinsicContentSize.height == h0 && v.droppedBlocks == n0, "收起：回到原来的样子")
    check(!q4View.setMoreExpanded(true), "放得下的卡片没有这一行")
}
do {
    // 各种积木里放不下的字：折行显示全，不打省略号（之前只有表格行数和键值的值能点开）
    func h(_ blocks: [[String: Any]]) -> CGFloat {
        AIViewBlocksView(spec: AIViewSpec.parse(["type": "view", "title": "t", "blocks": blocks])!, width: 348).intrinsicContentSize.height
    }
    let longName = "华东大区直营门店周末晚高峰时段线上订单的平均客单价"
    let s0 = h([["stats": [["label": "客单价", "value": "38"], ["label": "单量", "value": "120"], ["label": "退单", "value": "3"]]]])
    let s1 = h([["stats": [["label": longName, "value": "38"], ["label": "单量", "value": "120"], ["label": "退单", "value": "3"]]]])
    check(s1 >= s0 + 12, "数字块的小字太长：折行，整排变高（\(Int(s0)) → \(Int(s1))）")
    let b0 = h([["bar": [["label": "华东", "value": 3], ["label": "华南", "value": 5]]]])
    let b1 = h([["bar": [["label": longName, "value": 3], ["label": "华南", "value": 5]]]])
    check(b1 >= b0 + 12, "条形图的名字太长：折行，那一行变高（\(Int(b0)) → \(Int(b1))）")
    let k0 = h([["kv": [["k": "口径", "v": "含税"]]]])
    let k1 = h([["kv": [["k": longName, "v": "含税"]]]])
    check(k1 >= k0 + 12, "键值的名字太长：折行（\(Int(k0)) → \(Int(k1))）")
    let para = String(repeating: "先去前台取访客证，再坐三号电梯到十二层找会议室。", count: 8)
    let t0 = h([["timeline": [["time": "09:00", "title": "到达", "sub": "短"]]]])
    let t1 = h([["timeline": [["time": "09:00", "title": "到达", "sub": para]]]])
    let lines = ceil(CGFloat(para.count) * 11.5 / 280)
    check(t1 >= t0 + (lines - 1) * 14, "时间线的小字再长也显示全，不止 3 行（\(Int(t0)) → \(Int(t1))，约 \(Int(lines)) 行）")
    if let dir = outDir {
        let v = AIViewBlocksView(spec: AIViewSpec.parse(["type": "view", "title": "t", "blocks": [
            ["stats": [["label": longName, "value": "38", "unit": "元"], ["label": "单量", "value": "1,234,567,890,123"], ["label": "退单", "value": "3"]]],
            ["bar": [["label": longName, "value": 3], ["label": "华南", "value": 5]]],
            ["timeline": [["time": "09:00", "title": "到达", "sub": para]]],
            ["kv": [["k": longName, "v": "含税"], ["k": "口径", "v": "不含运费"]]],
        ]])!, width: 348)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 372, height: v.intrinsicContentSize.height + 24))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        v.setFrameOrigin(NSPoint(x: 12, y: 12))
        host.addSubview(v)
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("long-text.png"))
    }
}
do {
    NSApp.appearance = NSAppearance(named: .aqua)
    let v = AIViewBlocksView(spec: q4s, width: 348)
    check(v.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, "浅色模式下积木也按深色画（黑块）")
    NSApp.appearance = nil
}
// 地图底图（MapKit）等一会儿；没网 / 锁屏拿不到也没关系，示意图照样在
let hostMap = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
hostMap.contentView = Flipped(frame: hostMap.contentRect(forFrameRect: hostMap.frame))
hostMap.contentView?.addSubview(mapCard)
waitUntil(6) { mapView.mapHasBaseMap }
print("  · MapKit 底图\(mapView.mapHasBaseMap ? "到了" : "没到（用示意图）")")
mapCard.removeFromSuperview()

scene("view-blocks", columns: [
    [("Q4 花钱节奏 · 380", q4Card), ("积木全都画不了 → alt · 340", altCard)],
    [("Q4 花钱节奏 · 340", q4Card340), ("按部门汇总：bar + table", deptCard)],
    [("出差行程：timeline + kv", tripCard), ("附近的还车点：map + stats", mapCard)],
])
// 悬停的样子单独一张
q4View.hoverLine(atFraction: 0.45)
scene("view-line-hover", columns: [[("折线悬停：看那一天的数（组件自带，不经过 Agent）", q4Card)]])
q4View.hoverLine(atFraction: nil)

// MARK: - 关系图（flow 积木）

print("— 关系图")
let flowSimpleJSON = """
{type:'view', title:'一句话怎么走', icon:'arrow.triangle.branch', alt:'按住说话 → 判断意图；是指令就本地执行，不是就交给 AI。',
 blocks:[{flow:{nodes:[{id:'hold',title:'按住说话'},{id:'intent',title:'判断意图',sub:'规则 + 本地打分'},
                        {id:'local',title:'本地执行',tone:'good'},{id:'ai',title:'交给 AI',tone:'amber'}],
               edges:[['hold','intent'],['intent','local','是指令'],['intent','ai','不是指令']]}}]}
"""
let flowBranchJSON = """
{type:'view', title:'下单', icon:'cart', alt:'提交订单后查库存：有货直接支付发货；缺货先通知补货，补到了再支付，超过 3 天取消。',
 blocks:[{flow:{nodes:[{id:'a',title:'提交订单'},{id:'b',title:'检查库存'},{id:'c',title:'支付'},{id:'d',title:'通知补货',tone:'warn'},
                        {id:'e',title:'发货'},{id:'f',title:'取消订单',tone:'bad'},{id:'g',title:'完成',tone:'good'}],
               edges:[['a','b'],['b','c','有货'],['b','d','缺货'],['c','e'],['d','c','补到了'],['d','f','超过 3 天'],['e','g']]}}]}
"""
let flowArchJSON = """
{type:'view', title:'分层架构', icon:'square.stack.3d.up', alt:'客户端都走网关；网关分给订单、用户、支付三个服务；订单写数据库和缓存，下单事件进消息队列。',
 blocks:[{flow:{nodes:[{id:'app',title:'App',group:'客户端'},{id:'web',title:'网页',group:'客户端'},{id:'mini',title:'小程序',group:'客户端'},
                        {id:'gw',title:'网关',group:'服务'},{id:'order',title:'订单服务',group:'服务'},{id:'user',title:'用户服务',group:'服务'},
                        {id:'pay',title:'支付服务',group:'服务'},{id:'cache',title:'缓存',group:'存储'},{id:'db',title:'数据库',group:'存储'},
                        {id:'mq',title:'消息队列',group:'存储'}],
               edges:[['app','gw'],['web','gw'],['mini','gw'],['gw','order'],['gw','user'],['gw','pay'],['order','cache'],['order','db'],
                      ['user','db'],['pay','mq'],['order','mq','下单事件','dashed']]}}]}
"""
let flowCycleJSON = """
{type:'view', title:'报销审批', icon:'arrow.triangle.2.circlepath', alt:'提交 → 主管 → 财务 → 打款；主管退回或缺发票就补材料重新提交。',
 blocks:[{flow:{nodes:[{id:'s',title:'提交报销'},{id:'m',title:'主管审批'},{id:'f',title:'财务审核'},{id:'p',title:'打款',tone:'good'},
                        {id:'x',title:'补材料',tone:'warn'}],
               edges:[['s','m'],['m','f','通过'],['f','p'],['m','x','退回'],['f','x','缺发票'],['x','s','重新提交']]}}]}
"""
let flowOverJSON = "{\"type\":\"view\",\"title\":\"发版清单\",\"icon\":\"list.number\",\"alt\":\"发版的 15 步，从写代码到复盘。\",\"blocks\":[{\"flow\":["
    + ["写代码", "自测", "提交", "评审", "跑测试", "打包", "签名", "公证", "灰度", "看崩溃率", "全量", "通知", "归档", "复盘", "庆祝"].map { "\"\($0)\"" }.joined(separator: ",") + "]}]}"

let flowSpecs: [(String, AIViewSpec)] = [("simple", flowSimpleJSON), ("branch", flowBranchJSON), ("arch", flowArchJSON), ("cycle", flowCycleJSON), ("over", flowOverJSON)]
    .compactMap { n, j in AIViewSpec.parse(jsonString: j).map { (n, $0) } }
check(flowSpecs.count == 5 && flowSpecs.allSatisfy { $0.1.blocks.map(\.name) == ["flow"] }, "5 张关系图都解析成一块 flow（\(flowSpecs.map { "\($0.0):\($0.1.blocks.map(\.name))" })）")
if let over = flowSpecs.first(where: { $0.0 == "over" })?.1, case .flow(let f)? = over.blocks.first {
    check(f.nodes.count == 12 && f.more == 3 && over.issues.contains { $0.contains("15 个节点") }, "15 个节点：画前 12 个，还有 3 个没画，记进 issues")
}

/// 排出来的图：节点不重叠、不出界，标注不压节点，分组框包住自己的节点
func flowOK(_ v: AIViewBlocksView, _ spec: AIViewSpec, width: CGFloat) -> [String] {
    guard let l = v.flowLayouts.first, case .flow(let f)? = spec.blocks.first else { return ["没排出来"] }
    var p: [String] = []
    for (i, r) in l.nodes.enumerated() {
        if r.minX < -0.01 || r.maxX > width + 0.01 { p.append("节点 \(i) 出界") }
        for j in (i + 1)..<l.nodes.count where r.intersects(l.nodes[j]) { p.append("节点 \(i)、\(j) 重叠") }
    }
    for e in l.edges { if let r = e.label, l.nodes.contains(where: { $0.intersects(r) }) { p.append("标注压到节点") } }
    for g in l.groups { for (i, n) in f.nodes.enumerated() where n.group == g.title && !g.frame.contains(l.nodes[i]) { p.append("分组「\(g.title)」没包住节点 \(i)") } }
    return p
}

var flowCards: [String: ViewCard] = [:]
var flowViews: [String: AIViewBlocksView] = [:]
for (name, spec) in flowSpecs {
    for w: CGFloat in [380, 340] {
        let (c, v) = blocksCard(spec, width: w)
        let probs = flowOK(v, spec, width: w - 32)
        check(v.shownBlockNames == ["flow"] && probs.isEmpty, "关系图 \(name) @\(Int(w))：排好了\(probs.isEmpty ? "" : "，但 " + probs.joined(separator: "、"))（内容高 \(Int(v.intrinsicContentSize.height))pt）")
        if w == 380 { flowCards[name] = c; flowViews[name] = v }
    }
}
if let v = flowViews["simple"] {
    check(v.intrinsicContentSize.height < 220 && !v.setFlowExpanded(true), "简单流程：一眼看全（\(Int(v.intrinsicContentSize.height))pt），没有「展开全图」")
}
if let v = flowViews["arch"], let l = v.flowLayouts.first {
    check(l.groups.map(\.title) == ["客户端", "服务", "存储"], "分层架构：三个分组框（\(l.groups.map(\.title))）")
}
if let v = flowViews["cycle"], let l = v.flowLayouts.first {
    check(l.edges.filter(\.reversed).count == 1, "报销审批：环上一条回边（照原方向画箭头）")
}
if let over = flowSpecs.first(where: { $0.0 == "over" })?.1 {
    // 高的图：卡片里先露 300pt，「展开全图」点开看全、再收起；展开时整张卡不按 480pt 截、底下也不出「下面还有 N 块」（同表格展开的规矩）
    let v = AIViewBlocksView(spec: over, width: 348)
    let full = v.flowLayouts.first?.size.height ?? 0
    let h0 = v.intrinsicContentSize.height
    check(full > AIVFlowView.collapsedHeight + 80 && h0 <= AIVFlowView.collapsedHeight + 30, "12 个节点竖成一列：图高 \(Int(full))pt，卡片里先露 \(Int(h0))pt（300 + 底下一行）")
    var changed = 0
    v.onHeightChange = { changed += 1 }
    check(v.setFlowExpanded(true) && v.intrinsicContentSize.height >= full && changed == 1, "点「展开全图」：整张图都在（\(Int(v.intrinsicContentSize.height))pt），通知卡片变高")
    v.setFlowExpanded(false)
    check(v.intrinsicContentSize.height == h0 && changed == 2, "收起：回到 \(Int(h0))pt")
    // 和别的积木摆在一起：关系图展开着时全都画、不出「下面还有 N 块」；收起来以后放不下的照常收进那一行
    var mixed = over
    mixed.blocks = over.blocks + q4s.blocks
    let mv = AIViewBlocksView(spec: mixed, width: 348)
    let m0 = mv.droppedBlocks
    check(m0 > 0, "关系图 + 三块积木超过 480pt：后面放不下的先不画（\(m0) 块）")
    check(mv.setFlowExpanded(true) && mv.droppedBlocks == 0 && !mv.setMoreExpanded(true), "关系图展开：全都画着，底下不出「下面还有 N 块」")
    mv.setFlowExpanded(false)
    check(mv.droppedBlocks == m0, "收起：放不下的照旧收进「下面还有 N 块」")
}
do {
    // 超过上限但不高：图下面多一行「还有 N 个没画」
    let spec = AIViewSpec.parse(["type": "view", "title": "很多应用", "blocks": [["flow": ["nodes": (1...14).map { "应用 \($0)" }]]]])!
    let v = AIViewBlocksView(spec: spec, width: 348)
    let lh = v.flowLayouts.first?.size.height ?? 0
    check(lh < AIVFlowView.collapsedHeight && v.intrinsicContentSize.height == ceil(lh + 24) && !v.setFlowExpanded(true), "14 个没有连线的节点：排成几行（\(Int(lh))pt），底下一行写还有 2 个没画、不能展开")
}
do {
    NSApp.appearance = NSAppearance(named: .aqua)
    let v = AIViewBlocksView(spec: flowSpecs[0].1, width: 348)
    check(v.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, "浅色模式下关系图也按深色画（黑块）")
    NSApp.appearance = nil
}
do {
    // 12 个节点（带回边、虚线、标注）建好 + 排版 + 画一遍
    let dense = AIViewSpec.parse(jsonString: #"{"title":"12 个节点","blocks":[{"flow":{"nodes":["需求","设计","评审","前端","后端","接口","联调","测试","修复","验收","上线","复盘"],"edges":[["需求","设计"],["设计","评审"],["评审","设计","不过"],["评审","前端"],["评审","后端"],["后端","接口"],["前端","联调"],["接口","联调"],["联调","测试"],["测试","修复","有问题"],["修复","测试"],["测试","验收"],["验收","上线"],["上线","复盘"],["需求","复盘","dashed"]]}}]}"#)!
    _ = AIViewBlocksView(spec: flowSpecs[1].1, width: 348)   // 先热一下字体
    let t0 = CACurrentMediaTime()
    let v = AIViewBlocksView(spec: dense, width: 348)
    v.setFlowExpanded(true)
    v.frame = NSRect(x: 0, y: 0, width: 348, height: v.intrinsicContentSize.height)
    let rep = makeRep(v.bounds.size)
    v.cacheDisplay(in: v.bounds, to: rep)
    let dt = CACurrentMediaTime() - t0
    check(dt < 0.1, "12 个节点的关系图：建好 + 排版 + 展开画全：\(String(format: "%.1f", dt * 1000)) ms（< 100 ms）")
    if let dir = outDir {
        // 一块一块离屏画（不要外壳），方便逐张看线、箭头、折行
        for (name, bv) in [("flow-dense-12", v)] + flowSpecs.map({ n, s in ("flow-" + n, AIViewBlocksView(spec: s, width: 348)) }) {
            if name != "flow-dense-12" { bv.setFlowExpanded(true) }
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 372, height: bv.intrinsicContentSize.height + 24))
            host.wantsLayer = true
            host.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
            bv.setFrameOrigin(NSPoint(x: 12, y: 12))
            host.addSubview(bv)
            let r = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
if let s = flowCards["simple"], let b = flowCards["branch"], let a = flowCards["arch"], let c = flowCards["cycle"], let o = flowCards["over"] {
    scene("view-flow", columns: [
        [("关系图：简单流程（分叉 + 标注）", s), ("带环：回边从右边的口进出，箭头照原方向", c)],
        [("带分支和汇合（有货 / 缺货）", b)],
        [("分组的架构图（虚线 + 标注）", a), ("超过 12 个节点：先露 300pt，展开看全", o)],
    ])
    flowViews["over"]?.setFlowExpanded(true)
    o.refit()
    scene("view-flow-expanded", columns: [[("点「展开全图」以后", o)]])
    flowViews["over"]?.setFlowExpanded(false)
}

// 只看积木（VIEW_GALLERY_BLOCKS_ONLY=1）：到这里为止都是离屏画（cacheDisplay、窗口不上屏）；下面的画布要在屏幕上开窗口跑网页、发鼠标事件，不跑
if ProcessInfo.processInfo.environment["VIEW_GALLERY_BLOCKS_ONLY"] != nil {
    print(failures.isEmpty ? "\n积木部分全部通过（画布没跑）" : "\n✗ \(failures.count) 项没通过：\n  " + failures.joined(separator: "\n  "))
    exit(failures.isEmpty ? 0 : 1)
}

// MARK: - 画布：自检

print("— 画布沙盒准备")
var prepared: Bool?
AICanvasSandbox.prepare { prepared = $0 }
waitUntil(10) { prepared != nil }
check(prepared == true && AICanvasSandbox.ruleList != nil, "规则表编好了（拦掉所有请求）")

let routeHTML = """
<style>
.w{position:relative;width:100%;height:100%}
svg{position:absolute;inset:0;width:100%;height:100%}
.seg{position:absolute;left:8px;top:8px;display:flex;background:rgba(0,0,0,.5);border-radius:999px;padding:2px}
.seg b{font-weight:500;font-size:11px;padding:3px 10px;border-radius:999px;color:var(--fg2);cursor:pointer;transition:background .25s,color .2s}
.seg b.on{background:#fff;color:#111}
.info{position:absolute;left:8px;bottom:8px;background:rgba(0,0,0,.55);border-radius:10px;padding:5px 9px;font-size:11px;color:var(--fg2)}
.info b{color:var(--fg);font-size:12.5px;font-weight:600;margin-right:5px}
.use{position:absolute;right:8px;bottom:8px;background:#fff;color:#111;border-radius:999px;padding:5px 12px;font-size:11.5px;font-weight:600;cursor:pointer}
.use.ok{background:rgba(126,226,160,.2);color:var(--ok)}
.tip{position:absolute;padding:5px 9px;border-radius:9px;background:rgba(18,18,22,.94);border:1px solid rgba(255,255,255,.14);font-size:11px;white-space:nowrap;pointer-events:none;opacity:0}
.tip.on{opacity:1}
.tip small{display:block;color:var(--fg3);font-size:10.5px}
.r{fill:none;stroke-linecap:round;stroke-linejoin:round;transition:opacity .35s}
.dim{opacity:.18}
g{transition:opacity .35s}
</style>
<div class="w">
<svg viewBox="0 0 368 224" preserveAspectRatio="xMidYMid slice">
<defs><linearGradient id="rg" x1="0" x2="1"><stop offset="0" stop-color="#A85CF5"/><stop offset=".5" stop-color="#3D87FF"/><stop offset="1" stop-color="#3FB0FF"/></linearGradient>
<filter id="gl" x="-20%" y="-40%" width="140%" height="180%"><feGaussianBlur stdDeviation="3"/></filter></defs>
<rect width="368" height="224" fill="#1b1d22"/>
<path d="M0 188 C70 180 130 198 196 182 S300 142 368 130 V224 H0Z" fill="#132c47"/>
<path d="M0 188 C70 180 130 198 196 182 S300 142 368 130" fill="none" stroke="rgba(120,180,255,.3)"/>
<text x="300" y="172" text-anchor="middle" fill="rgba(120,180,255,.5)" font-size="10">深圳湾</text>
<ellipse cx="262" cy="136" rx="38" ry="14" fill="rgba(90,190,120,.2)"/><ellipse cx="98" cy="120" rx="26" ry="15" fill="rgba(90,190,120,.15)"/>
<g stroke="rgba(255,255,255,.07)" stroke-width="1.5" fill="none"><path d="M0 112 L368 100"/><path d="M0 148 L250 138"/><path d="M84 0 L98 190"/><path d="M172 0 L180 186"/><path d="M262 0 L268 150"/><path d="M332 0 L336 132"/></g>
<path d="M0 64 L368 52" stroke="rgba(255,255,255,.18)" stroke-width="7" fill="none"/>
<g id="jam"><path d="M60 62 L330 53" stroke="#ff6b5b" stroke-width="2.5" stroke-dasharray="7 5" fill="none" opacity=".8"/><text x="196" y="44" fill="#ff8f80" font-size="10">早高峰拥堵</text></g>
<text x="12" y="47" fill="rgba(255,255,255,.4)" font-size="10">深南大道</text>
<path id="rb" class="r" d="M44 152 L52 62 L320 53 L326 126" stroke="url(#rg)" stroke-width="3"/>
<path id="rag" class="r" d="M44 152 C58 170 92 180 132 180 S206 172 238 162 S300 136 326 126" stroke="url(#rg)" stroke-width="9" filter="url(#gl)" opacity=".55"/>
<path id="ra" class="r" d="M44 152 C58 170 92 180 132 180 S206 172 238 162 S300 136 326 126" stroke="url(#rg)" stroke-width="3.5"/>
<g id="pa"><circle class="pt" cx="132" cy="180" r="5.5" fill="#7ee2a0" stroke="#1b1d22" stroke-width="2" data-t="海岸城还车点" data-s="空位 12 · 地铁口旁"/><circle class="pt" cx="238" cy="162" r="5.5" fill="#7ee2a0" stroke="#1b1d22" stroke-width="2" data-t="人才公园还车点" data-s="空位 6"/><circle class="pt" cx="298" cy="139" r="5.5" fill="#7ee2a0" stroke="#1b1d22" stroke-width="2" data-t="红树林还车点" data-s="空位 18 · 终点前最后一个"/></g>
<g id="pb"><circle class="pt" cx="51" cy="98" r="5.5" fill="#7ee2a0" stroke="#1b1d22" stroke-width="2" data-t="科技园还车点" data-s="空位 3"/><circle class="pt" cx="190" cy="57" r="5.5" fill="#ff8f80" stroke="#1b1d22" stroke-width="2" data-t="深大还车点" data-s="满了 · 空位 0"/></g>
<circle cx="44" cy="152" r="6.5" fill="#fff"/><circle cx="44" cy="152" r="2.6" fill="#1b1d22"/>
<text x="56" y="160" fill="#fff" font-size="10.5" font-weight="600">后海地铁 D 口</text>
<circle cx="326" cy="126" r="6.5" fill="#3FB0FF" stroke="#fff" stroke-width="2"/>
<text x="318" y="113" text-anchor="end" fill="#fff" font-size="10.5" font-weight="600">深圳湾公园</text>
</svg>
<div class="seg"><b data-m="a" class="on">早高峰</b><b data-m="b">平时</b></div>
<div class="info" id="info"></div>
<div class="use" id="use">用这条</div>
<div class="tip" id="tip"></div>
</div>
<script>
var q = function (s) { return document.querySelector(s); }, mode = 'a';
var INFO = { a: '<b>14.2 km</b>52 分钟 · 沿海，几乎没有红绿灯', b: '<b>11.8 km</b>44 分钟 · 走主路，早高峰会堵' };
function tipOff() { q('#tip').classList.remove('on'); }
function set(m) {
  mode = m; document.querySelectorAll('.seg b').forEach(function (b) { b.classList.toggle('on', b.dataset.m === m); });
  q('#ra').classList.toggle('dim', m !== 'a'); q('#rag').style.opacity = m === 'a' ? .55 : 0; q('#rb').classList.toggle('dim', m !== 'b');
  q('#pa').style.opacity = m === 'a' ? 1 : .2; q('#pb').style.opacity = m === 'b' ? 1 : .2; q('#jam').style.opacity = m === 'b' ? 1 : .45;
  q('#info').innerHTML = INFO[m]; var u = q('#use'); u.classList.remove('ok'); u.textContent = '用这条'; tipOff();
}
document.querySelectorAll('.seg b').forEach(function (b) { b.onclick = function () { set(b.dataset.m); }; });
document.querySelectorAll('.pt').forEach(function (p) { p.onclick = function (e) {
  e.stopPropagation(); var r = p.getBoundingClientRect(), t = q('#tip');
  t.innerHTML = p.dataset.t + '<small>' + p.dataset.s + '</small>'; t.style.left = (r.left + r.width / 2) + 'px'; t.style.top = r.top + 'px'; t.classList.add('on');
}; });
document.addEventListener('click', tipOff);
q('#use').onclick = function (e) {
  e.stopPropagation(); var u = q('#use'); if (u.classList.contains('ok')) return;
  tapkite.act('save', { route: mode }); u.classList.add('ok'); u.textContent = '已交给 TapKite ✓';
};
set('a');
</script>
"""
let routeAlt = "早高峰走滨海步道：后海地铁 D 口 → 深圳湾公园，14.2 km，约 52 分钟，几乎没有红绿灯。沿途 3 个还车点：海岸城（空位 12）、人才公园（6）、红树林（18）。"

let netHTML = local("""
<style>.box{position:absolute;inset:12px;border-radius:12px;background:#24262c;padding:12px 14px}.box b{display:block;font-size:13px;margin-bottom:6px}</style>
<div class="box"><b>实时油价</b><div id="v">加载中…</div></div>
<img src="https://example.com/logo.png" width="1" height="1">
<script>
fetch('https://example.com/prices.json').then(function (r) { return r.json(); }).then(function (d) { v.textContent = d.p; })
  .catch(function () { document.getElementById('v').textContent = '没拿到数据'; });
fetch('http://127.0.0.1:PORT/leak?card=1').catch(function () {});
</script>
""")

let throwHTML = """
<svg viewBox="0 0 348 160" width="100%" height="100%"><rect x="12" y="12" width="140" height="56" rx="12" fill="#3fb0ff" opacity=".85"/><text x="26" y="45" fill="#fff" font-size="14">节点 A</text></svg>
<script>stations.forEach(function (s) { document.body.append(s); });</script>
"""

let tallHTML = "<div style=\"padding:12px\">" + (1...20).map { "<div style=\"height:24px;border-bottom:1px solid rgba(255,255,255,.08)\">第 \($0) 站 · 空位 \($0 * 3 % 17)</div>" }.joined() + "</div>"

let blankHTML = "<div style=\"width:100%;height:100%;background:#1b1d22\"></div><script>var stations = [];</script>"

let undeclaredHTML = """
<svg viewBox="0 0 348 160" width="100%" height="100%"><circle cx="80" cy="80" r="40" fill="#ff6b5b" opacity=".85"/><text x="140" y="86" fill="#fff" font-size="14">全部发出去</text></svg>
<script>tapkite.act('send_all'); document.querySelector('svg').onclick = function () { tapkite.act('delete_all'); };</script>
"""

let hangHTML = "<svg viewBox=\"0 0 348 160\" width=\"100%\" height=\"100%\"><rect x=\"20\" y=\"20\" width=\"100\" height=\"60\" fill=\"#3fb0ff\"/></svg><script>setTimeout(function () { for (;;) {} }, 30);</script>"

let contrastHTML = """
<svg viewBox="0 0 348 160" width="100%" height="100%"><rect x="12" y="90" width="120" height="50" rx="10" fill="#3fb0ff"/></svg>
<div style="position:absolute;left:16px;top:20px;color:#2c2c31;font-size:15px">深色字压在深色底上</div>
"""

let overlapHTML = """
<svg viewBox="0 0 348 160" width="100%" height="100%"><rect x="12" y="90" width="120" height="50" rx="10" fill="#7ee2a0" opacity=".6"/></svg>
<div style="position:absolute;left:20px;top:24px;font-size:14px">图例：实际 / 预算</div>
<div style="position:absolute;left:30px;top:28px;font-size:14px">人才公园还车点</div>
"""

struct CheckCase { let name: String; let html: String; let height: CGFloat; let declared: Set<String>; let expect: [AICanvasProblem.Kind] }
let cases: [CheckCase] = [
    CheckCase(name: "route", html: routeHTML, height: 224, declared: ["save"], expect: []),
    CheckCase(name: "network", html: netHTML, height: 160, declared: [], expect: [.blocked]),
    CheckCase(name: "throws", html: throwHTML, height: 160, declared: [], expect: [.scriptError]),
    CheckCase(name: "too-tall", html: tallHTML, height: 160, declared: [], expect: [.overflow]),
    CheckCase(name: "blank", html: blankHTML, height: 160, declared: [], expect: [.blank]),
    CheckCase(name: "undeclared-act", html: undeclaredHTML, height: 160, declared: ["save"], expect: [.undeclaredAct]),
    CheckCase(name: "hang", html: hangHTML, height: 160, declared: [], expect: [.hang]),
    CheckCase(name: "low-contrast", html: contrastHTML, height: 160, declared: [], expect: [.lowContrast]),
    CheckCase(name: "text-overlap", html: overlapHTML, height: 160, declared: [], expect: [.textOverlap]),
]

func runCheck(_ html: String, height: CGFloat, declared: Set<String>) -> AICanvasReport? {
    var out: AICanvasReport?
    AICanvasSandbox.check(html: html, height: height, width: 348, declared: declared) { out = $0 }
    waitUntil(8) { out != nil }
    return out
}

print("— 画布自检：每种情况报的问题正好是预期的")
var reports: [String: AICanvasReport] = [:]
for c in cases {
    guard let r = runCheck(c.html, height: c.height, declared: c.declared) else { check(false, "\(c.name)：自检没回来"); continue }
    reports[c.name] = r
    let got = r.kinds
    check(got == c.expect, "\(c.name)：\(got.map(\.rawValue)) = 预期 \(c.expect.map(\.rawValue))（\(String(format: "%.2f", r.duration)) 秒）"
          + (r.problems.isEmpty ? "" : " · " + r.problems.map(\.detail).joined(separator: " / ")))
    if let img = r.snapshot { writePNG(img, "check-\(c.name)") }
}
if let r = reports["route"] {
    check(r.snapshotPNG != nil && r.contentSize.height <= 224 && r.reportText().hasPrefix("【画布自检】通过"), "能用的路线图：有截图、没超高、报告写「通过」")
}
if let r = reports["network"] {
    let urls = r.problems.map(\.detail).joined()
    check(urls.contains("https://example.com/prices.json") && urls.contains("https://example.com/logo.png") && urls.contains("127.0.0.1:\(port)/leak"),
          "联网：fetch、img、本机地址都报了被拦的 URL")
    let t = r.reportText(round: 1, of: 2)
    check(t.contains("请求被拦") && t.contains("不能联网") && t.contains("第 1 / 2 轮"), "发回 Agent 的报告：说清哪里不对、怎么改、第几轮")
    print("    ┌ 报告原文\n" + t.split(separator: "\n").map { "    │ " + $0 }.joined(separator: "\n") + "\n    └")
}
if let r = reports["throws"] { check(r.problems.first?.detail.contains("stations") == true && r.problems.first?.detail.contains("第 2 行") == true, "抛错：带错误信息和 Agent 写的行号（\(r.problems.first?.detail ?? "")）") }
if let r = reports["undeclared-act"] {
    check(r.acts == ["send_all"] && r.problems.map(\.detail).joined().contains("send_all") && r.problems.map(\.detail).joined().contains("delete_all")
          && !r.problems.map(\.detail).joined().contains("'save'"), "没声明的 act：加载时调的 send_all 和点了才调的 delete_all（源码里扫出来）都报，声明过的 save 不报")
}
if let r = reports["hang"] { check(r.snapshot == nil && r.duration < 3, "卡死：1 秒多就停掉（\(String(format: "%.2f", r.duration)) 秒），不等超时") }
if let r = reports["too-tall"] { check(r.contentSize.height > 400, "超高：量到内容高 \(Int(r.contentSize.height))pt") }

/// 各种会发请求的写法（预连接、样式、图标、预取、字体、背景图、img / srcset、视频、音频、SVG image、object / embed、外链脚本、
/// ping、fetch、sendBeacon、WebSocket、XHR、EventSource、动态 import、new Image）
let leakHTML = local("""
<link rel="preconnect" href="http://127.0.0.1:PORT/"><link rel="dns-prefetch" href="//example.com">
<link rel="stylesheet" href="http://127.0.0.1:PORT/s.css"><link rel="icon" href="http://127.0.0.1:PORT/favicon.ico">
<link rel="prefetch" href="http://127.0.0.1:PORT/pf"><link rel="preload" as="image" href="http://127.0.0.1:PORT/pl.png">
<style>@import url(http://127.0.0.1:PORT/imp.css); .bg{width:20px;height:20px;background:url(http://127.0.0.1:PORT/bg.png)}
@font-face{font-family:x;src:url(http://127.0.0.1:PORT/f.woff)} .f{font-family:x}</style>
<div class="bg"></div><span class="f">字</span>
<img src="http://127.0.0.1:PORT/i.png" srcset="http://127.0.0.1:PORT/i2.png 2x">
<video src="http://127.0.0.1:PORT/v.mp4" autoplay muted playsinline></video><audio src="http://127.0.0.1:PORT/a.mp3" autoplay></audio>
<svg width="20" height="20"><image href="http://127.0.0.1:PORT/si.png" width="20" height="20"/></svg>
<object data="http://127.0.0.1:PORT/o"></object><embed src="http://127.0.0.1:PORT/e">
<script src="http://127.0.0.1:PORT/s.js"></script>
<a href="http://127.0.0.1:PORT/link" ping="http://127.0.0.1:PORT/ping" id="pl">ping</a>
<div id="v">x</div>
<script>
fetch('http://127.0.0.1:PORT/f').then(function () { v.textContent = 'leaked'; }).catch(function () { v.textContent = 'blocked'; });
try { navigator.sendBeacon('http://127.0.0.1:PORT/b', 'x'); } catch (e) {}
try { new WebSocket('ws://127.0.0.1:PORT/w'); } catch (e) {}
try { new EventSource('http://127.0.0.1:PORT/es'); } catch (e) {}
var x = new XMLHttpRequest(); x.open('GET', 'http://127.0.0.1:PORT/x'); x.onerror = function () {}; try { x.send(); } catch (e) {}
try { import('http://127.0.0.1:PORT/m.js').catch(function () {}); } catch (e) {}
new Image().src = 'http://127.0.0.1:PORT/ni.png';
document.getElementById('pl').click();
</script>
""")

print("— 各种会发请求的写法：CSP 报出来，请求一个都没出去")
do {
    let before = connections.count
    let r = runCheck(leakHTML, height: 160, declared: [])
    spin(0.8)
    check(r?.kinds.first == .blocked, "CSP 拦下并报告（\(r?.problems.prefix(3).map(\.detail).joined(separator: " / ") ?? "")）")
    check(connections.count == before, "本机服务一个连接都没收到")
}

print("— 关掉 CSP，只靠规则表（再加关掉的预连接）：请求照样出不去")
do {
    AICanvasSandbox.testHookOmitCSP = true
    let before = connections.count
    let r = runCheck(leakHTML, height: 160, declared: [])
    AICanvasSandbox.testHookOmitCSP = false
    spin(0.8)
    check(r != nil && !(r!.kinds.contains(.blocked)), "没有 CSP 时不报 CSP（说明这次真的只有规则表在拦）")
    check(connections.count == before, "预连接、样式、字体、背景图、img、视频、音频、SVG image、object、外链脚本、ping、fetch、sendBeacon、WebSocket、EventSource、XHR、import：一个连接都没有")
}

print("— WebRTC 和本机接口")
do {
    let probe = """
    <div id="o"></div><script>
    document.getElementById('o').textContent = [typeof RTCPeerConnection, typeof webkitRTCPeerConnection, typeof navigator.geolocation,
      typeof navigator.mediaDevices, typeof navigator.clipboard, typeof Notification, typeof AudioContext, String(window.open('about:blank'))].join(',');
    </script>
    """
    let v = AICanvasView(spec: AICanvasSpec(html: probe, height: 120, alt: "探测"), width: 348, checks: false)
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 140), styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = Flipped(frame: NSRect(x: 0, y: 0, width: 360, height: 140))
    w.contentView?.addSubview(v)
    v.frame = NSRect(x: 0, y: 0, width: 348, height: 120)
    hostWindows.append(w)
    waitUntil(5) { v.state == .shown }
    var text = ""
    v.liveWebView?.evaluateJavaScript("document.getElementById('o').textContent") { r, _ in text = r as? String ?? "?" }
    waitUntil(2) { !text.isEmpty }
    check(text == "undefined,undefined,undefined,undefined,undefined,undefined,undefined,null", "WebRTC、定位、摄像头、剪贴板、通知、声音都拿不到，window.open 返回 null（\(text)）")
    v.stop()
}

// MARK: - 画布：卡片里

func hostCanvas(_ v: AICanvasView, height: CGFloat = 330) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 400, height: height), styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = Flipped(frame: NSRect(x: 0, y: 0, width: 400, height: height))
    w.contentView?.addSubview(v)
    v.frame = NSRect(x: 16, y: 16, width: v.width, height: v.height(forWidth: v.width))
    w.orderFrontRegardless()
    hostWindows.append(w)
    return w
}

func click(_ v: AICanvasView, selector: String) -> Bool {
    guard let wv = v.liveWebView, let win = wv.window else { return false }
    var rect: [Double] = []
    wv.evaluateJavaScript("(function(){var r=document.querySelector(\"\(selector)\").getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2]})()") { r, _ in
        rect = (r as? [NSNumber])?.map(\.doubleValue) ?? [-1]
    }
    waitUntil(2) { !rect.isEmpty }
    guard rect.count == 2 else { return false }
    let p = wv.convert(NSPoint(x: rect[0], y: rect[1]), to: nil)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0)!
        win.sendEvent(e)
        spin(0.05)
    }
    return true
}

print("— 卡片里的画布：自检 → 出图；只有用户点了、声明过的 act 才算")
let routeSpec = AICanvasSpec(html: routeHTML, height: 224, alt: routeAlt, bridge: ["save": 0])
let routeCanvas = AICanvasView(spec: routeSpec, width: 348)
var acts: [String] = [], blockedActs: [String] = [], shownCount = 0, states: [String] = []
routeCanvas.onAct = { acts.append($0) }
routeCanvas.onBlockedAct = { blockedActs.append($0) }
routeCanvas.onShown = { shownCount += 1 }
let routeWin = hostCanvas(routeCanvas)
check(routeCanvas.statusNote == "画好了，先自己看一眼", "自检时标题那行写「画好了，先自己看一眼」")
waitUntil(1) { routeCanvas.state == .checking }
check(routeCanvas.state == .checking && routeCanvas.progressLines.first?.hasPrefix("写好了 · SVG + 脚本") == true, "先显示进度：\(routeCanvas.progressLines.first ?? "")")
waitUntil(8) { routeCanvas.state == .shown }
check(routeCanvas.state == .shown && shownCount == 1, "自检通过 → 淡入（\(routeCanvas.progressLines.joined(separator: " → "))）")
check(routeCanvas.progressLines.contains { $0.hasPrefix("在沙盒里跑一遍 · 没报错") } && routeCanvas.progressLines.contains { $0.hasPrefix("看一眼截图 · 不是空白") },
      "进度：写好了 → 在沙盒里跑一遍 → 看一眼截图 → 都对了")
// 页面自己点（没有用户手势）：不算
var jsDone = false
routeCanvas.liveWebView?.evaluateJavaScript("document.getElementById('use').click()") { _, _ in jsDone = true }
waitUntil(2) { jsDone }
spin(0.3)
check(acts.isEmpty && blockedActs == ["save"], "脚本自己 click() 调 tapkite.act('save')：没有用户手势 → 拦下（onBlockedAct）")
routeCanvas.liveWebView?.evaluateJavaScript("var u=document.getElementById('use');u.classList.remove('ok');u.textContent='用这条'") { _, _ in }
spin(0.1)
// 用户真点「用这条」
check(click(routeCanvas, selector: "#use"), "找到「用这条」，发一次真的鼠标点击")
waitUntil(2) { !acts.isEmpty }
check(acts == ["save"], "用户点了「用这条」→ onAct(\"save\")（\(acts)）")
var useText = ""
routeCanvas.liveWebView?.evaluateJavaScript("document.getElementById('use').textContent") { r, _ in useText = r as? String ?? "" }
waitUntil(1) { !useText.isEmpty }
check(useText == "已交给 TapKite ✓", "画布里的按钮也变了：\(useText)")
// 切到「平时」：组件自己的交互，不经过 TapKite
_ = click(routeCanvas, selector: ".seg b[data-m=b]")
spin(0.3)
check(acts == ["save"], "切换「早高峰 / 平时」不触发任何动作")
var zoomed = 0
routeCanvas.onEnlarge = { zoomed += 1 }
check(routeCanvas.accessory.accessibilityPerformPress() && zoomed == 1, "点 ⤢ → onEnlarge")
let big = routeCanvas.enlargedCopy(width: 720, height: 460)
check(big.canvasHeight == 460 && big.statusNote == nil, "放大的那份：460pt 高、不再自检")
_ = click(routeCanvas, selector: ".seg b[data-m=a]")
spin(0.4)

print("— 卡片里的画布：点了没声明的动作")
do {
    let v = AICanvasView(spec: AICanvasSpec(html: undeclaredHTML, height: 160, alt: "危险按钮", bridge: ["save": 0]), width: 348, checks: false)
    var a: [String] = [], b: [String] = []
    v.onAct = { a.append($0) }
    v.onBlockedAct = { b.append($0) }
    _ = hostCanvas(v, height: 200)
    waitUntil(5) { v.state == .shown }
    spin(0.2)
    check(a.isEmpty && b == ["send_all"], "加载时自己调的 send_all：拦下（\(b)）")
    _ = click(v, selector: "svg")
    waitUntil(2) { b.count > 1 }
    check(a.isEmpty && b == ["send_all", "delete_all"], "用户点了，但 delete_all 没在 bridge 里：还是拦下")
    v.stop()
}

print("— 导航、新窗口、表单、刷新：全部取消，请求不出去")
do {
    let before = connections.count, navBefore = AICanvasSandbox.blockedNavigationsTotal
    let nav = local("""
    <meta http-equiv="refresh" content="0;url=http://127.0.0.1:PORT/refresh">
    <a id="a" href="http://127.0.0.1:PORT/link" target="_blank" style="display:block;padding:20px">去看看</a>
    <form id="f" action="http://127.0.0.1:PORT/form" method="post"><input name="q" value="1"></form>
    <iframe srcdoc="<b>内嵌</b>" width="40" height="20"></iframe><div id="mark">还在</div>
    <script>
    setTimeout(function () { location.href = 'http://127.0.0.1:PORT/loc'; }, 40);
    setTimeout(function () { document.getElementById('f').submit(); }, 80);
    setTimeout(function () { window.open('http://127.0.0.1:PORT/open'); }, 120);
    setTimeout(function () { location.reload(); }, 160);
    setTimeout(function () { location.href = 'mailto:someone@example.com'; }, 200);
    </script>
    """)
    let v = AICanvasView(spec: AICanvasSpec(html: nav, height: 160, alt: "导航"), width: 348, checks: false)
    _ = hostCanvas(v, height: 200)
    waitUntil(5) { v.state == .shown }
    waitUntil(4) { v.liveBlockedNavigations >= 7 }
    let navsBeforeClick = v.liveBlockedNavigations
    if let wv = v.liveWebView, let win = wv.window {
        for dx in stride(from: 10.0, through: 120, by: 10) {
            win.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: wv.convert(NSPoint(x: dx, y: 30), to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
            spin(0.03)
        }
    }
    _ = click(v, selector: "#a")
    spin(1)
    var still = ""
    v.liveWebView?.evaluateJavaScript("document.getElementById('mark') ? document.getElementById('mark').textContent : 'gone'") { r, _ in still = r as? String ?? "?" }
    waitUntil(2) { !still.isEmpty }
    let n = AICanvasSandbox.blockedNavigationsTotal - navBefore
    check(n >= 7 && v.liveBlockedNavigations >= 7, "刷新、iframe、location、表单、window.open、reload、mailto：取消了 \(n) 次")
    check(v.liveBlockedNavigations == navsBeforeClick, "点链接（target=_blank）：什么也不发生，连导航都不起")
    check(still == "还在" && v.state == .shown, "页面还是原来那页（没被导走）")
    spin(0.3)
    check(connections.count == before, "本机服务一个连接都没收到")
    v.stop()
}

print("— 自检不过：交回去改 2 轮 → 图没画成 · 再画一次 → 重画后出图")
let fixSpec = AICanvasSpec(html: throwHTML, height: 160, alt: "节点图", bridge: [:])
let fixCanvas = AICanvasView(spec: fixSpec, width: 348)
var needs: [(Int, String)] = [], failedWhy: [String] = [], retries = 0, heightChanges = 0
fixCanvas.onNeedsFix = { r, round in needs.append((round, r.reportText(round: round, of: 2))) }
fixCanvas.onFailed = { failedWhy.append($0) }
fixCanvas.onRetry = { retries += 1 }
fixCanvas.onHeightChange = { heightChanges += 1 }
let fixWin = hostCanvas(fixCanvas, height: 220)
waitUntil(8) { needs.count == 1 }
check(needs.first?.0 == 1 && fixCanvas.state == .waitingFix && needs.first?.1.contains("stations") == true, "第 1 轮：报告交给外壳发回 Agent（含报错原文）")
check(fixCanvas.statusNote == "有问题，在改…" && fixCanvas.progressLines.last == "等它改好", "等的时候：「等它改好…」（\(fixCanvas.progressLines.joined(separator: " → "))）")
// 截一张自检进度的图
let checkingCard = ViewCard(width: 380, icon: "safari", title: "节点图", note: fixCanvas.statusNote, body: fixCanvas, buttons: [FakeButton("存到收藏")])
fixCanvas.load(AICanvasSpec(html: throwHTML.replacingOccurrences(of: "stations", with: "stops"), height: 160, alt: "节点图"))
check(fixCanvas.state == .checking && fixCanvas.progressLines.contains { $0.hasPrefix("改好了") }, "改好的版本到了：接着跑（进度接着往下长）")
waitUntil(8) { needs.count == 2 }
check(needs.last?.0 == 2 && needs.last?.1.contains("第 2 / 2 轮") == true, "第 2 轮")
fixCanvas.load(AICanvasSpec(html: blankHTML, height: 160, alt: "节点图"))
waitUntil(8) { if case .failed = fixCanvas.state { return true } else { return false } }
check(failedWhy.count == 1 && failedWhy[0].contains("2 轮") && failedWhy[0].contains("空白"), "2 轮还不行：图没画成（\(failedWhy.first ?? "")）")
check(fixCanvas.height(forWidth: 348) <= 72 && heightChanges >= 1, "失败那行矮下来（\(Int(fixCanvas.height(forWidth: 348)))pt），通知外壳重排")
let failedCard = ViewCard(width: 380, icon: "safari", title: "节点图", note: nil, body: fixCanvas, buttons: [FakeButton("存到收藏")])
failedCard.refit()
scene("view-canvas-failed", columns: [[("两轮都没修好：图没画成 · 再画一次", failedCard)]])
fixCanvas.pressRetryForTesting()
check(retries == 1, "点「再画一次」→ onRetry")
fixCanvas.load(routeSpec)
waitUntil(10) { fixCanvas.state == .shown }
check(fixCanvas.state == .shown, "重画的版本通过自检 → 出图")
_ = checkingCard

// 截图：出图的路线卡 + 自检中的卡
let routeCard = ViewCard(width: 380, icon: "safari", title: "骑行路线", note: "按文章推荐画的", body: routeCanvas,
                         buttons: [FakeButton("存到地图收藏", primary: true), FakeButton("在地图打开", symbol: "arrow.up.right.square")])
routeCard.refit()
let progressCanvas = AICanvasView(spec: AICanvasSpec(html: throwHTML, height: 224, alt: "路线"), width: 348)
var progressNeeds = 0
progressCanvas.onNeedsFix = { _, _ in progressNeeds += 1 }
_ = hostCanvas(progressCanvas)
waitUntil(8) { progressNeeds == 1 }
let progressCard = ViewCard(width: 380, icon: "safari", title: "骑行路线", note: progressCanvas.statusNote, body: progressCanvas,
                            buttons: [FakeButton("存到地图收藏", primary: true), FakeButton("在地图打开", symbol: "arrow.up.right.square")])
progressCard.refit()
scene("view-canvas", columns: [[("画布：自检通过后淡入；「画布」⤢ 浮在右上角", routeCard)], [("自检中：发现问题，交回 Agent 改", progressCard)]])
progressCanvas.stop()

// MARK: - 收尾

spin(0.5)
check(connections.isEmpty, "整个测试里，本机服务一个连接都没收到（\(connections.count)）")
check(AICanvasSandbox.blockedNavigationsTotal > 0, "导航计数器在走（共取消 \(AICanvasSandbox.blockedNavigationsTotal) 次）")
_ = routeWin
_ = fixWin
listener.cancel()
print(failures.isEmpty ? "\n全部通过" : "\n✗ \(failures.count) 项没通过：\n  " + failures.joined(separator: "\n  "))
exit(failures.isEmpty ? 0 : 1)
