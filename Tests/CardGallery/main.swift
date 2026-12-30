// CardGallery — AI 卡片视图的截图画廊与自检（视图卡在卡片里的样子另有一节：积木 / 画布 / 多出来的画布只显示 alt / 只读）
// 把审阅页里的示例卡片（约时间、日历、回复草稿、超预算、今天要回的 3 封、改动、草稿、航班、确认发信…）按几种状态排在彩色桌面上，
// 设置 CARD_GALLERY_DIR=目录 时写出 PNG；同时检查：380 / 340 宽时高度合理、每个按钮都能按无障碍标签找到且按下回调对的 key、
// 收起只剩一行、选项 / 语气 / 收起 / 长按 / 只读 / 执行中 / 「用过的」的回调。全部通过退出码 0。
// 最前面一节是 TapKite 自己办的按钮（tapkite://）：清单一行点了「不用了」/ 没办成 / 全了结 / 撤销中 / 撤销没成、卡片底部的；
// 再凭一份构造的对话记录（原文 + 卡片状态）画出一组卡（AICardSet + AICardSetView，不建对话卡片外壳、不接回会话）→ 点「不用了」→
// 写回记录 → 同一份记录另一处跟着变 → 按写回的记录重画 → 撤销；要交回 Agent 的按钮没人接 / 有人接；「正在办：…」。
// 设置 CARD_GALLERY_LINKS_ONLY=1 只跑这一节（全程离屏）就退出：后面有一节要把窗口排到屏幕外发鼠标事件。
//
// 离屏渲染（cacheDisplay）画不出毛玻璃（NSVisualEffectView 是灰底），也画不出 CALayer 阴影：截图里先把背景画好，
// 每个玻璃块的位置贴上同一张背景的模糊版（饱和度 ×1.8、模糊 20pt，和稿里 backdrop-filter 一样）+ 一层近似 hudWindow 的深灰、
// 再手画阴影，最后把隐藏了毛玻璃的卡片叠上去。真机上的材质以系统为准，这里只用来判断排版和颜色。
//
// mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework WebKit -framework MapKit \
//   Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift Sources/AICardViews.swift \
//   Sources/AICardProtocol*.swift Sources/DesignSystem.swift Tests/CardGallery/main.swift -o build/card-gallery && CARD_GALLERY_DIR=/tmp/card-gallery ./build/card-gallery
import Cocoa
import CoreImage

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    print((ok ? "✓ " : "✗ ") + what)
    if !ok { failures.append(what) }
}
let outDir = ProcessInfo.processInfo.environment["CARD_GALLERY_DIR"]
if let outDir { try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true) }

// MARK: - 示例卡片（照审阅页移植）

func openA(_ t: String, _ url: String) -> AICardAction {
    AICardAction(title: t, kind: .open, url: url, done: "已打开", icon: "arrow.up.right.square")
}

let evShare = AICardEvent(title: "设计分享会", month: "11月", day: "26", weekday: "周三", time: "19:30–21:00", place: "南山 LandMark Coffee")

func evtShare() -> AICard {
    var c = AICard(id: "evt", type: .event, title: "日历", icon: "com.apple.iCal", note: "刚刚添加")
    c.event = evShare
    c.status = "已加到「个人」日历 · 提前 15 分钟提醒"
    c.actions = [openA("在日历打开", "ical://"),
                 AICardAction(title: "撤销", kind: .agent, style: .tertiary, busy: "撤销中…", done: "已撤销")]
    return c
}

func evtInvite() -> AICard {
    var c = AICard(id: "inv", type: .event, title: "邀请已发出", icon: "com.apple.iCal", note: "刚刚发送")
    c.event = AICardEvent(title: "聊聊设计工具", month: "11月", day: "27", weekday: "周四", time: "15:00–15:30", place: "Zoom · 给 Hanne")
    c.status = "等 Hanne 接受"
    c.statusWarn = true
    c.actions = [openA("在日历打开", "ical://")]
    return c
}

func objReply(_ text: String = "收到，我会准时到。") -> AICard {
    var c = AICard(id: "reply", type: .object, title: "回复草稿", icon: "com.apple.mail", note: "已存进 Mail 草稿箱")
    c.rows = [AICardRow(icon: "com.apple.mail", title: "Re: 本周设计分享会", sub: "给 Hanne · 「\(text)」")]
    c.actions = [AICardAction(title: "发送给 Hanne", kind: .agent, style: .primary, busy: "发送中…", done: "已发送"),
                 openA("在 Mail 打开", "message://")]
    return c
}

func budgetMetric() -> AICard {
    var c = AICard(id: "budget", type: .metric, title: "超预算", icon: "chart.bar.xaxis", note: "Q4 预算 · 6 个项目里")
    c.big = "3"
    c.unit = "项"
    c.delta = "+14%"
    c.sub = "合计多花 ¥6.2 万"
    c.bars = [AICardBar(label: "官网改版", value: 35.4, base: 30, display: "+18%"),
              AICardBar(label: "用户调研", value: 6.5, base: 6, display: "+8%"),
              AICardBar(label: "展会物料", value: 8.3, base: 8, display: "+4%")]
    return c
}

func deptMetric() -> AICard {
    var c = AICard(id: "dept", type: .metric, title: "按部门汇总", icon: "chart.bar.xaxis", note: "Q4 预算 · 实际")
    c.big = "226.9"
    c.unit = "万"
    c.sub = "3 个部门 · 128 行"
    c.bars = [AICardBar(label: "研发", value: 118, display: "118.0"), AICardBar(label: "市场", value: 66.3), AICardBar(label: "设计", value: 42.6)]
    return c
}

func listCard() -> AICard {
    var c = AICard(id: "list", type: .list, title: "今天要回的 3 封", icon: "com.apple.mail", note: "按急迫程度排")
    c.rows = [AICardRow(icon: "com.apple.mail", title: "Hanne · 本周设计分享会", sub: "建议：回复「会准时到」",
                        actions: [AICardAction(title: "回复", kind: .agent, busy: "起草中…", done: "草稿好了")]),
              AICardRow(icon: "com.apple.iCal", title: "Leo · 下周评审时间", sub: "建议：约周二上午",
                        actions: [AICardAction(title: "约时间", kind: .agent, busy: "准备中…", done: "邀请好了")]),
              AICardRow(icon: "com.apple.Preview", title: "Mia · 合同终稿.pdf", sub: "建议：转给法务看",
                        actions: [AICardAction(title: "起草转发", kind: .agent, busy: "起草中…", done: "草稿好了")])]
    c.actions = [AICardAction(title: "都按建议来", kind: .agent, style: .primary, busy: "处理中…", done: "3 份草稿都好了")]
    return c
}

func objDrafts() -> AICard {
    var c = AICard(id: "drafts", type: .object, title: "3 封说明草稿", icon: "com.apple.mail", note: "已存进 Mail 草稿箱")
    let send = AICardAction(title: "发送", kind: .agent, busy: "发送中…", done: "已发送")
    c.rows = [AICardRow(icon: "com.apple.mail", title: "Leo · 官网改版", sub: "超出 5.4 万（+18%），请补一下原因", actions: [send]),
              AICardRow(icon: "com.apple.mail", title: "Hanne · 用户调研", sub: "超出 0.5 万（+8%），请补一下原因", actions: [send]),
              AICardRow(icon: "com.apple.mail", title: "Mia · 展会物料", sub: "超出 0.3 万（+4%），请补一下原因", actions: [send])]
    c.actions = [AICardAction(title: "全部发送", kind: .agent, style: .primary, busy: "发送中…", done: "3 封都发出去了"),
                 openA("在 Mail 打开", "message://")]
    return c
}

func diffCard() -> AICard {
    var c = AICard(id: "diff", type: .diff, title: "改了回复草稿", icon: "com.apple.mail", note: "Re: 本周设计分享会")
    c.diff = [.same("收到，我会准时到。"), .del("谢谢！"), .ins("需要我带电脑过去吗？")]
    c.actions = [openA("在 Mail 打开", "message://"),
                 AICardAction(title: "撤销这处改动", kind: .agent, style: .tertiary, busy: "撤销中…", done: "已撤销")]
    return c
}

func draftReply() -> AICard {
    var c = AICard(id: "draft", type: .draft, title: "回复 Hanne", icon: "com.apple.mail")
    c.tones = [AICardTone(name: "简短", text: "收到，周三见！需要带电脑吗？"),
               AICardTone(name: "正式", text: "Hanne 你好，邀请已收到，周三 19:30 我会准时参加。请问需要我带电脑过去吗？谢谢！"),
               AICardTone(name: "轻松", text: "Hi Hanne，收到～周三晚上我会准时到。需要我带电脑过去吗？")]
    c.defaultTone = 2
    c.actions = [AICardAction(title: "插入到 Mail", kind: .insert, style: .primary, icon: "text.insert"),
                 AICardAction(title: "复制", kind: .copy, done: "已复制", icon: "doc.on.doc"),
                 AICardAction(title: "改一下", kind: .edit, style: .tertiary, icon: "pencil")]
    return c
}

struct Slot { let d: String; let tm: String; let s: String; let rec: Bool }
let w1 = [Slot(d: "周四 11/27", tm: "15:00–15:30", s: "前后都没会，Hanne 下午在公司", rec: true),
          Slot(d: "周五 11/28", tm: "10:00–10:30", s: "你 10:30 有站会，会比较赶", rec: false),
          Slot(d: "周三 11/26", tm: "17:30–18:00", s: "晚上有分享会，时间偏晚", rec: false)]

func meetChoice() -> AICard {
    var c = AICard(id: "meet", type: .choice, title: "挑一个时间", icon: "com.apple.iCal", note: "你和 Hanne 都空")
    c.options = w1.map { w in
        let start = w.tm.components(separatedBy: "–").first ?? w.tm
        return AICardOption(title: "\(w.d) \(w.tm)", sub: w.s, recommended: w.rec,
                            preview: [AICardKV(key: "邀请", value: "聊聊设计工具 · 30 分钟"),
                                      AICardKV(key: "时间", value: "\(w.d) \(w.tm)"),
                                      AICardKV(key: "给", value: "Hanne · 附 Zoom 链接")],
                            actions: [AICardAction(title: "发邀请给 Hanne", kind: .agent, style: .primary, busy: "发送中…", done: "约了 \(w.d) \(start)"),
                                      AICardAction(title: "只加到我的日历", kind: .local, done: "加到日历：\(w.d)"),
                                      AICardAction(title: "改一下", kind: .edit, style: .tertiary, icon: "pencil")])
    }
    c.noneHint = "都不合适？说一下你想要的"
    return c
}

func flightChoice() -> AICard {
    var c = AICard(id: "fl", type: .choice, title: "去程航班", icon: "com.google.Chrome", note: "周三 · 深圳 → 上海")
    func book(_ p: String) -> [AICardAction] { [AICardAction(title: "订这班", kind: .agent, style: .primary, say: "订 \(p)", busy: "出票中…", done: "出票了 · \(p)")] }
    c.options = [AICardOption(title: "MU5137 · 07:30 → 09:45 虹桥", sub: "¥820 · 落地打车 40 分钟，10:30 前到客户", recommended: true, actions: book("MU5137")),
                 AICardOption(title: "CA1857 · 08:30 → 10:50 浦东", sub: "¥760 · 到客户要 11:40，会迟到", actions: book("CA1857")),
                 AICardOption(title: "FM9311 · 06:50 → 09:05 虹桥", sub: "¥690 · 要 5 点起", actions: book("FM9311"))]
    return c
}

func confirmMia() -> AICard {
    var c = AICard(id: "mia", type: .confirm, title: "要发出去了，确认一下", note: "Mail · 新邮件")
    c.kv = [AICardKV(key: "收件人", value: "Mia"), AICardKV(key: "主题", value: "City Cycling Guide")]
    c.body = "Hi Mia, here’s the English version of the City Cycling Guide I mentioned. Avoid main roads during the morning rush — the seaside path is the smoothest route…"
    c.actions = [AICardAction(title: "发送给 Mia", kind: .allow, style: .primary, busy: "发送中…", done: "已发送", optionId: "allow_once"),
                 AICardAction(title: "先存草稿", kind: .agent, busy: "存草稿中…", done: "存成草稿"),
                 AICardAction(title: "改一下", kind: .edit, style: .tertiary, icon: "pencil")]
    return c
}

func confirmEvt() -> AICard {
    var c = AICard(id: "cfevt", type: .confirm, title: "要在日历里新建这个事件", note: "日历 · 个人")
    c.event = evShare
    c.kv = [AICardKV(key: "提醒", value: "提前 15 分钟"), AICardKV(key: "日历", value: "个人")]
    c.actions = [AICardAction(title: "新建事件", kind: .allow, style: .primary, optionId: "allow_once"),
                 AICardAction(title: "改一下", kind: .edit, icon: "pencil"),
                 AICardAction(title: "不用了", kind: .deny, style: .tertiary, optionId: "reject_once")]
    return c
}

func confirmDiff() -> AICard {
    var c = AICard(id: "cfdiff", type: .confirm, title: "要改 Mail 里的回复草稿", note: "Re: 本周设计分享会")
    c.diff = [.same("收到，我会准时到。"), .ins("需要我带电脑过去吗？")]
    c.actions = [AICardAction(title: "改吧", kind: .allow, style: .primary), AICardAction(title: "不用了", kind: .deny, style: .tertiary)]
    return c
}

func flFix() -> AICard {
    var c = AICard(id: "fl-fix", type: .confirm, title: "你订的航班改时间了", note: "MU5137 · 航空公司通知")
    c.kv = [AICardKV(key: "原来", value: "07:30 起飞 · 09:45 到"), AICardKV(key: "现在", value: "08:15 起飞 · 10:30 到"),
            AICardKV(key: "影响", value: "到客户约 11:15，晚 45 分钟")]
    c.body = "FM9311（06:50 起飞）还有座，可以免费改签；或者就坐这班，我跟 Grace 说一声改到 11:30 见。"
    c.actions = [AICardAction(title: "免费改签 FM9311", kind: .agent, style: .primary, busy: "改签中…", done: "改签好了"),
                 AICardAction(title: "就这班，跟 Grace 说一声", kind: .agent, busy: "发消息中…", done: "已约到 11:30")]
    c.replaces = "fl"
    return c
}

func calClash() -> AICard {
    var c = AICard(id: "cal", type: .confirm, title: "周三的周会和行程撞了", note: "日历 · 周三 10:00")
    c.kv = [AICardKV(key: "周会", value: "周三 10:00–11:00 · 线上"), AICardKV(key: "建议", value: "挪到周四 10:00，大家都空")]
    c.actions = [AICardAction(title: "挪到周四", kind: .agent, style: .primary, busy: "挪动中…", done: "挪到周四了"),
                 AICardAction(title: "我在车上线上开", kind: .local, style: .tertiary, done: "保留，线上开")]
    return c
}

func hotelChoice() -> AICard {
    var c = AICard(id: "ht", type: .choice, title: "酒店 · 周三住一晚", icon: "com.google.Chrome", note: "离客户近的")
    let book = [AICardAction(title: "订这家", kind: .agent, style: .primary, busy: "预订中…", done: "订好了")]
    c.options = [AICardOption(title: "陆家嘴万怡 · ¥680", sub: "走路 5 分钟到客户 · 能提前寄存行李", recommended: true, actions: book),
                 AICardOption(title: "全季 · 浦东南路 · ¥420", sub: "地铁 2 站到客户 · 早餐一般", actions: book)]
    return c
}

let samples: [(String, () -> AICard)] = [
    ("约时间（选项）", meetChoice), ("日历事件", evtShare), ("回复草稿（对象）", { objReply() }), ("超预算（数字）", budgetMetric),
    ("今天要回的 3 封（清单）", listCard), ("改动", diffCard), ("草稿（语气）", draftReply), ("去程航班（选项）", flightChoice),
    ("确认发信", confirmMia), ("确认新建事件", confirmEvt), ("确认改草稿", confirmDiff), ("航班更正", flFix),
    ("按部门汇总", deptMetric), ("3 封说明草稿", objDrafts), ("邀请已发出", evtInvite), ("酒店", hotelChoice), ("日历撞了", calClash),
]

func st(_ f: (AICardState) -> Void = { _ in }) -> AICardState { let s = AICardState(); f(s); return s }

// MARK: - 视图工具

final class Flipped: NSView { override var isFlipped: Bool { true } }

func allViews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allViews) }
func axButtons(_ v: NSView, _ label: String) -> [NSView] {
    allViews(v).filter { $0.accessibilityRole() == .button && $0.accessibilityLabel() == label }
}

/// 卡片放进一个窗口（有窗口才有正确的外观、能收鼠标事件）
var hostWindows: [NSWindow] = []
func host(_ v: NSView) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
    let root = Flipped(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
    w.contentView = root
    root.addSubview(v)
    hostWindows.append(w)
    return w
}

func makeCard(_ c: AICard, _ s: AICardState, width: CGFloat = 380, mode: AICardView.Mode = .full,
              configure: (AICardView) -> Void = { _ in }) -> AICardView {
    let v = AICardView(width: width)
    v.mode = mode
    configure(v)
    v.update(card: c, state: s)
    v.frame = NSRect(x: 40, y: 40, width: width, height: v.fittingSize.height)
    v.layoutSubtreeIfNeeded()
    return v
}

func resize(_ v: AICardView) {
    v.frame.size.height = v.fittingSize.height
    v.layoutSubtreeIfNeeded()
}

// MARK: - 截图：彩色桌面 + 模拟毛玻璃

final class Desk: NSView {
    var whiteWindows: [NSRect] = []
    var blobs = true
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        NSGradient(starting: NSColor(srgbRed: 0x1d / 255, green: 0x23 / 255, blue: 0x32 / 255, alpha: 1),
                   ending: NSColor(srgbRed: 0x2a / 255, green: 0x21 / 255, blue: 0x31 / 255, alpha: 1))?.draw(in: b, angle: -45)
        NSGradient(starting: NSColor(srgbRed: 0x41 / 255, green: 0x56 / 255, blue: 0x7e / 255, alpha: 1), ending: .clear)?
            .draw(fromCenter: NSPoint(x: b.width * 0.12, y: 0), radius: 0, toCenter: NSPoint(x: b.width * 0.12, y: 0), radius: 760, options: [])
        NSGradient(starting: NSColor(srgbRed: 0x7a / 255, green: 0x4a / 255, blue: 0x63 / 255, alpha: 1), ending: .clear)?
            .draw(fromCenter: NSPoint(x: b.width, y: b.height), radius: 0, toCenter: NSPoint(x: b.width, y: b.height), radius: 700, options: [])
        if blobs {
            for (p, r, c) in [(NSPoint(x: b.width * 0.55, y: 160), 120.0, NSColor.systemOrange), (NSPoint(x: b.width * 0.85, y: b.height * 0.55), 150.0, NSColor.systemTeal),
                              (NSPoint(x: b.width * 0.25, y: b.height * 0.7), 110.0, NSColor.systemPink)] {
                c.withAlphaComponent(0.85).setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
            }
        }
        for r in whiteWindows {
            NSGraphicsContext.saveGraphicsState()
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.35)
            sh.shadowBlurRadius = 30
            sh.shadowOffset = NSSize(width: 0, height: -14)
            sh.set()
            NSColor(white: 0.97, alpha: 1).setFill()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).addClip()
            NSColor(white: 0.925, alpha: 1).setFill()
            NSRect(x: r.minX, y: r.minY, width: r.width, height: 36).fill()
            for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: r.minX + 12 + CGFloat(i) * 18, y: r.minY + 12, width: 11, height: 11)).fill()
            }
            let title = NSAttributedString(string: "本周设计分享会 — 收件箱", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor(white: 0.33, alpha: 1)])
            title.draw(at: NSPoint(x: r.minX + 80, y: r.minY + 10))
            let h = NSAttributedString(string: "本周设计分享会", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor(white: 0.13, alpha: 1)])
            h.draw(at: NSPoint(x: r.minX + 18, y: r.minY + 54))
            let body = NSAttributedString(string: "周三晚上 19:30 在南山 LandMark Coffee，三个主题，详见附件议程。来的话回我一声～",
                                          attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor(white: 0.13, alpha: 1)])
            body.draw(with: NSRect(x: r.minX + 18, y: r.minY + 84, width: r.width - 36, height: 60), options: [.usesLineFragmentOrigin])
            NSColor(white: 0.89, alpha: 1).setFill()
            var y = r.minY + 136
            while y < r.maxY - 20 {
                NSBezierPath(roundedRect: NSRect(x: r.minX + 18, y: y, width: (r.width - 36) * (y.truncatingRemainder(dividingBy: 3) < 1.5 ? 0.92 : 0.7), height: 8), xRadius: 4, yRadius: 4).fill()
                y += 22
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

func makeRep(_ size: NSSize) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    r.size = size
    return r
}

func glassBlocks(_ v: NSView) -> [AIGlassBlock] {
    (v as? AIGlassBlock).map { [$0] } ?? v.subviews.flatMap(glassBlocks)
}

/// 背景 → 每块贴模糊背景 + 深灰（近似 hudWindow）+ 阴影 → 叠上卡片（毛玻璃隐藏）
func snapshot(root: NSView, desk: NSView, name: String) {
    guard let outDir else { return }
    root.layoutSubtreeIfNeeded()
    let size = root.bounds.size
    let W = Int(size.width * 2), H = Int(size.height * 2)
    let bgRep = makeRep(size)
    desk.cacheDisplay(in: desk.bounds, to: bgRep)
    guard let bg = bgRep.cgImage else { return }
    let ci = CIImage(cgImage: bg)
    let blurred = ci.clampedToExtent()
        .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.8])
        .applyingGaussianBlur(sigma: 40)
        .cropped(to: ci.extent)
    let cictx = CIContext()
    guard let blur = cictx.createCGImage(blurred, from: ci.extent),
          let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    let full = CGRect(x: 0, y: 0, width: W, height: H)
    ctx.draw(bg, in: full)
    for blk in glassBlocks(root) where !blk.isHiddenOrHasHiddenAncestor {
        let r = blk.convert(blk.bounds, to: root)
        let rect = CGRect(x: r.minX * 2, y: (size.height - r.maxY) * 2, width: r.width * 2, height: r.height * 2)
        let rad = AIGlassBlock.cornerRadius * 2
        let path = CGPath(roundedRect: rect, cornerWidth: rad, cornerHeight: rad, transform: nil)
        if blk.castsShadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -28), blur: 56, color: NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 24, dy: 24), cornerWidth: rad - 16, cornerHeight: rad - 16, transform: nil))
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
        if blk.amber {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 44, color: NSColor(srgbRed: 1, green: 0.71, blue: 0.28, alpha: 0.6).cgColor)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.draw(blur, in: full)
        ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 0.5).cgColor)
        ctx.fill(rect)
        ctx.restoreGState()
    }
    let effects = allViews(root).compactMap { $0 as? NSVisualEffectView }
    effects.forEach { $0.isHidden = true }
    desk.isHidden = true
    let fg = makeRep(size)
    root.cacheDisplay(in: root.bounds, to: fg)
    desk.isHidden = false
    effects.forEach { $0.isHidden = false }
    if let f = fg.cgImage { ctx.draw(f, in: full) }
    guard let out = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else { return }
    let path = "\(outDir)/\(name).png"
    try? png.write(to: URL(fileURLWithPath: path))
    print("  → \(path)")
}

/// 一页：几列卡片，每张上面一行灰字说明
func scene(_ name: String, width: CGFloat, columns: [[(String, NSView)]], whiteWindows: (CGSize) -> [NSRect] = { _ in [] }, blobs: Bool = true) {
    let colW = width + 56
    var heights: [CGFloat] = []
    for col in columns {
        var y: CGFloat = 44
        for (_, v) in col { y += 22 + v.frame.height + 26 }
        heights.append(y)
    }
    let size = CGSize(width: CGFloat(columns.count) * colW + 40, height: (heights.max() ?? 400) + 10)
    let root = Flipped(frame: NSRect(origin: .zero, size: size))
    let desk = Desk(frame: root.bounds)
    desk.whiteWindows = whiteWindows(size)
    desk.blobs = blobs
    root.addSubview(desk)
    for (ci, col) in columns.enumerated() {
        var y: CGFloat = 44
        let x = 48 + CGFloat(ci) * colW
        for (cap, v) in col {
            let l = NSTextField(labelWithString: cap)
            l.font = .systemFont(ofSize: 12, weight: .medium)
            l.textColor = NSColor(white: 1, alpha: 0.85)
            l.sizeToFit()
            // 说明文字垫一块深色底：白色窗口上也看得见
            let pill = NSView(frame: NSRect(x: x, y: y - 2, width: l.frame.width + 12, height: 20))
            pill.wantsLayer = true
            pill.layer?.backgroundColor = NSColor(white: 0, alpha: 0.35).cgColor
            pill.layer?.cornerRadius = 10
            root.addSubview(pill)
            l.frame = NSRect(x: x + 6, y: y, width: l.frame.width, height: 16)
            root.addSubview(l)
            y += 22
            v.removeFromSuperview()
            v.frame.origin = NSPoint(x: x, y: y)
            root.addSubview(v)
            y += v.frame.height + 26
        }
    }
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = root
    hostWindows.append(w)
    snapshot(root: root, desk: desk, name: name)
}

/// 同一页画两遍：深色桌面、浅色（一大块白窗口在后面，外观浅色）
func sceneBoth(_ name: String, width: CGFloat, columns: [[(String, NSView)]]) {
    NSApp.appearance = NSAppearance(named: .darkAqua)
    scene(name + "-dark", width: width, columns: columns)
    NSApp.appearance = NSAppearance(named: .aqua)
    scene(name + "-light", width: width, columns: columns, whiteWindows: { s in [NSRect(x: 16, y: 16, width: s.width - 32, height: s.height - 32)] }, blobs: false)
    NSApp.appearance = nil
}

// MARK: - TapKite 自己办的按钮（tapkite://）：点完一行的样子；凭一份对话记录画出来、能点、写回、重画（全程离屏，不建对话卡片外壳）

print("— TapKite 自己办的按钮")
// 后台整理汇报卡那样的清单：每行「接着办」「不用了」。对话 id 是假的；地址交给这里在 AICardLinks 登记的假入口（不碰后台整理、对话记录）
let convA = UUID(uuidString: "6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B")!
let convB = UUID(uuidString: "0A1B2C3D-4E5F-4061-8273-94A5B6C7D8E9")!
let convC = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
var dismissCalls: [UUID] = [], undismissCalls: [UUID] = [], navCalls: [UUID] = []
AICardLinks.shared.on(AICardProtocol.conversationID) { id, done in
    navCalls.append(id)
    done(id == convC ? .failed("那份对话的记录已经不在了") : .navigated)
}
AICardLinks.shared.on(AICardProtocol.dismissID) { id, done in
    dismissCalls.append(id)
    done(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(id)))
}
AICardLinks.shared.on(AICardProtocol.undismissID) { id, done in
    undismissCalls.append(id)
    done(.done(line: "会再提醒", settles: false, undo: nil))
}
func carryRow(_ title: String, _ sub: String, _ id: UUID, icon: String) -> String {
    """
    {"title":"\(title)","sub":"\(sub)","icon":"\(icon)","actions":[{"title":"接着办","do":"open","url":"\(AICardProtocol.conversationLink(id))"},{"title":"不用了","do":"open","style":"tertiary","url":"\(AICardProtocol.dismissLink(id))"}]}
    """
}
/// 一份构造的对话记录：原文（结论 + tapkite 块）和卡片状态（键「第几轮/卡片 id」），就是对话记录里存的那两样
struct FakeRecord { var id: UUID; var raw: String; var cardStates: [String: AICardStateRecord] }
let reportRaw = """
整理好了：读了 6 份对话，还有 3 件没办完。

```tapkite
[{"id":"dream-pending","type":"list","title":"断在半路的","icon":"arrow.uturn.right","rows":[
  \(carryRow("整理下载文件夹", "做到一半断了 · 昨天提过", convA, icon: "folder")),
  \(carryRow("给博客换主题", "等你挑配色", convB, icon: "paintbrush")),
  \(carryRow("备份周末的照片", "发送没成功：硬盘没接上", convC, icon: "externaldrive"))]},
 {"id":"dream-skill","type":"confirm","title":"这周第 3 次整理下载文件夹，存成一句话？","need":false,"body":"采用以后说「整理下载」就照这几步做。",
  "actions":[{"title":"采用","do":"agent","style":"primary","done":"已采用"},{"title":"不要","do":"agent","style":"tertiary","done":"已删掉"}]}]
```
"""
/// 取「最终生效的那组卡和状态」：和设置页一样照卡片外壳的规矩重放这份记录（一问一答）
func cardsOf(_ rec: FakeRecord) -> AICardReplay.Result {
    AICardReplay.replay([.init(user: true, text: "后台整理"), .init(user: false, text: rec.raw)], states: rec.cardStates)
}
let report = cardsOf(FakeRecord(id: convA, raw: reportRaw, cardStates: [:]))
let pendingCard = report.cards.first { $0.id == "dream-pending" }!
check(report.cards.count == 2 && pendingCard.rows.count == 3, "构造的汇报记录解析出两张卡（清单 3 行 + 技能草稿）")
check(AICardLinks.isLink(pendingCard.rows[0].actions[1]) && !AICardLinks.isLink(AICardAction(title: "x", kind: .open, url: "https://example.com")),
      "「不用了」是 TapKite 自己办的按钮，网址不是")

do {
    // 几种状态（用同一个 apply 记结果，和点出来的一样）
    func linked(_ f: (AICardState) -> Void) -> AICardState { let s = AICardState(); f(s); return s }
    func done(_ s: AICardState, _ k: String) {
        AICardLinks.apply(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(convA)), card: pendingCard, state: s, key: k)
    }
    let fresh = makeCard(pendingCard, st())
    let one = makeCard(pendingCard, linked { done($0, "r0:1") })
    let failed = makeCard(pendingCard, linked { done($0, "r0:1"); AICardLinks.apply(.failed("那份对话的记录已经不在了"), card: pendingCard, state: $0, key: "r2:0") })
    let all = makeCard(pendingCard, linked { s in for i in 0..<3 { done(s, "r\(i):1") } })
    let undoing = makeCard(pendingCard, linked { done($0, "r0:1"); $0.busy.insert("r0:1") })
    let undoFail = makeCard(pendingCard, linked { done($0, "r0:1"); AICardLinks.undone(.failed("那份对话的记录已经不在了"), state: $0, key: "r0:1") })
    check(axButtons(fresh, "不用了").count == 3 && axButtons(one, "不用了").count == 2, "点了一行的「不用了」：那一行的按钮换成结果，别的行照旧")
    check(axButtons(one, "接着办").count == 3 && axButtons(one, "接着办").allSatisfy { ($0 as? NSControl)?.isEnabled ?? true }, "了结的那一行「接着办」还在、还能点")
    check(axButtons(one, "撤销").count == 1, "结果旁边一个「撤销」")
    check(axButtons(all, "不用了").isEmpty && axButtons(all, "撤销").count == 3, "全了结：三行都是结果 + 撤销")
    check(one.fittingSize.height > fresh.fittingSize.height && one.fittingSize.height - fresh.fittingSize.height < 30,
          "结果那句写在标题下面，那一行只高一点（\(Int(fresh.fittingSize.height)) → \(Int(one.fittingSize.height))）")
    // 卡片底部的 tapkite:// 按钮（自动任务汇报卡那样的确认卡）：办成写「✓ 已停用」、不能再按；没办成下面琥珀框
    var task = AICard(id: "task-failed", type: .confirm, title: "这条任务没跑成", icon: "exclamationmark.triangle")
    task.note = "两次都没跑成，修的那一轮也没跑起来"
    task.kv = [AICardKV(key: "任务", value: "每天早上整理下载文件夹"), AICardKV(key: "之后", value: "照常跑；再没跑成只记下、不来找你")]
    task.actions = [AICardAction(title: "再跑一次", kind: .open, style: .primary, url: "tapkite://task-run/" + convA.uuidString),
                    AICardAction(title: "停用这条任务", kind: .open, url: "tapkite://task-disable/" + convA.uuidString),
                    AICardAction(title: "先不管", kind: .local, style: .tertiary)]
    let taskOff = AICardState()
    AICardLinks.apply(.done(line: "已停用", settles: true, undo: nil), card: task, state: taskOff, key: "a1")
    check(taskOff.usedAt != nil && taskOff.usedLine == "已停用", "确认卡上「停用」办成 = 拍了板：记成用完（对话卡片收进「用过的」写「已停用」）")
    let taskOffView = makeCard(task, { let s = AICardState(); AICardLinks.apply(.done(line: "已停用", settles: true, undo: nil), card: task, state: s, key: "a1"); s.usedAt = nil; return s }())
    let taskFail = makeCard(task, { let s = AICardState(); AICardLinks.apply(.failed("这条任务已经不在了"), card: task, state: s, key: "a0"); return s }())
    check(axButtons(taskOffView, "停用这条任务").first.map { ($0.accessibilityValue() as? String) == "已停用" } == true, "卡片底部的按钮写结果（无障碍值是「已停用」）")
    sceneBoth("links-rows", width: 380, columns: [
        [("没点过", fresh), ("点了第一行的「不用了」", one), ("撤销中", undoing)],
        [("第三行「接着办」没办成（记录不在了）", failed), ("撤销没成", undoFail), ("三行都点了「不用了」", all)],
        [("卡片底部：「停用这条任务」办成（飞进用过的之前）", taskOffView), ("卡片底部：没办成", taskFail)],
    ])
}

do {
    // 凭一份对话记录画出来（AICardSet + AICardSetView，不建对话卡片外壳、不接回会话）→ 点「不用了」→ 写回记录 → 重画
    var record = FakeRecord(id: convA, raw: reportRaw, cardStates: [:])
    func open(_ rec: FakeRecord) -> (AICardSet, AICardSetView) {
        let x = cardsOf(rec)
        let set = AICardSet(cards: x.cards, records: x.records, conversation: rec.id.uuidString)
        let v = AICardSetView(set: set, width: 380)
        v.onStateChange = { record.cardStates = set.storing(into: record.cardStates, rounds: x.rounds) }
        return (set, v)
    }
    dismissCalls.removeAll()
    let (setA, viewA) = open(record)
    check(axButtons(viewA, "不用了").count == 3, "凭记录画出来：三行都有「不用了」")
    // 要交回 Agent 的（技能草稿的「采用」）：这一轮没人接 → 按钮灰的、不能点，卡片底下「到对话里继续」
    check(AICardSet.agentExit == nil && axButtons(viewA, "采用").first?.isAccessibilityEnabled() == false
          && allViews(viewA).contains { $0.accessibilityValue() as? String == "到对话里继续" }
          && !setA.handOff("dream-skill", key: "a0", action: AICardAction(title: "采用", kind: .agent)),
          "要交回 Agent 的「采用」没人接：灰的、写「到对话里继续」、交不出去")
    do {
        // 有人接了（以后：后台接回会话）：照常能点，点了按钮进「在办」
        var asked: [AICardAgentRequest] = []
        AICardSet.agentExit = { asked.append($0); return true }
        let x = cardsOf(record)
        let s = AICardSet(cards: x.cards, records: x.records, conversation: record.id.uuidString)
        let v = AICardSetView(set: s, width: 380)
        check(axButtons(v, "采用").first?.isAccessibilityEnabled() == true, "有人接：「采用」能点")
        _ = axButtons(v, "采用").first?.accessibilityPerformPress()
        check(asked.count == 1 && asked.first?.conversation == record.id.uuidString && asked.first?.card.id == "dream-skill" && asked.first?.key == "a0"
              && s.state("dream-skill")?.busy.contains("a0") == true, "点了交给出口（记录 id、卡、按钮），按钮进「在办」")
        s.replace(cards: x.cards, records: x.records)
        check(s.state("dream-skill")?.busy.isEmpty == true, "记录更新了按记录重画：不再算在办")
        AICardSet.agentExit = nil
    }
    let (setB, viewB) = open(record)          // 同一份记录在另一处也显示着
    let pressed = axButtons(viewA, "不用了").first?.accessibilityPerformPress() ?? false
    check(pressed && dismissCalls == [convA], "点第一行的「不用了」：交给同一个入口，办了一次")
    check(setA.state("dream-pending")?.links["r0:1"]?.kind == .settled && setA.state("dream-pending")?.rowSettled(0) == true, "状态里记成了结")
    check(record.cardStates["0/dream-pending"]?.links?["r0:1"]?.line == "不再提醒", "写回了这份记录的卡片状态（键「0/dream-pending」）")
    check(setB.state("dream-pending")?.links["r0:1"]?.kind == .settled && axButtons(viewB, "不用了").count == 2, "另一处显示着同一份记录：当场跟上（状态和视图）")
    // 连点：同一个按钮再点（视图还没换掉的旧按钮）也不再办
    _ = setA.press("dream-pending", key: "r0:1", action: pendingCard.rows[0].actions[1])
    check(dismissCalls == [convA], "连点两次只办一次")
    // 重画：用写回后的记录重新打开（模拟重启后 / 设置页再看一次）
    let (setC, viewC) = open(record)
    check(setC.state("dream-pending")?.rowSettled(0) == true && axButtons(viewC, "不用了").count == 2 && axButtons(viewC, "撤销").count == 1,
          "按写回的记录重新画：点过的那一行还是了结的样子，不会变回能点的「不用了」")
    _ = setC.press("dream-pending", key: "r0:1", action: pendingCard.rows[0].actions[1])
    check(dismissCalls == [convA], "重新打开后再点也不会再办")
    // 第三行的「接着办」：记录不在了 → 行里写原因，按钮还能点
    _ = axButtons(viewA, "接着办").last?.accessibilityPerformPress()
    check(setA.state("dream-pending")?.links["r2:0"]?.kind == .failed && setA.state("dream-pending")?.rowSettled(2) == false, "「接着办」没办成：那一行不了结，记下原因")
    check(axButtons(viewA, "接着办").last?.isAccessibilityEnabled() == true
          && allViews(viewA).contains { $0.accessibilityValue() as? String == "那份对话的记录已经不在了" }, "行里写原因，按钮还能再点")
    // 拍图：点之前（另开一份没点过的）、A 点过以后、B 跟着变、按记录重画
    let (_, fresh) = open(FakeRecord(id: UUID(), raw: reportRaw, cardStates: [:]))
    sceneBoth("links-record", width: 380, columns: [[("凭记录画：点之前", fresh)], [("A：点了第一行「不用了」、第三行「接着办」没办成", viewA)],
                                                  [("B：同一份记录另一处，跟着变", viewB)], [("按写回的记录重新画", viewC)]])
    // 撤销（B 那边点）：A、B 都回到没点过；写回记录
    undismissCalls.removeAll()
    let undone = axButtons(viewB, "撤销").first?.accessibilityPerformPress() ?? false
    check(undone && undismissCalls == [convA], "点「撤销」：交给同一个入口")
    check(setB.state("dream-pending")?.links["r0:1"] == nil && setA.state("dream-pending")?.links["r0:1"] == nil
          && axButtons(viewA, "不用了").count == 3, "撤销了：两处都回到能点的「不用了」")
    check(record.cardStates["0/dream-pending"]?.links?["r0:1"] == nil, "撤销也写回了记录")
    // 一轮在跑（交给 Agent 的那一步在办）：顶上一行「正在办：…」
    viewC.activity = AICardSetActivity(running: true, step: "采用技能草稿")
    check(viewC.subviews.contains { $0.accessibilityValue() as? String == "正在办：采用技能草稿" }, "有一轮在跑：顶上一行「正在办：采用技能草稿」")
    sceneBoth("links-activity", width: 380, columns: [[("这份记录有一轮在跑", viewC)]])
    viewC.activity = nil
}

// MARK: - 日报那几张：清单里长的小字折起来、给「展开全文」；做了的事是结果卡（键值，不琥珀）（全程离屏）

print("— 日报的清单和今天做的事")
do {
    let long1 = "同一份对话后面你放开了照片权限，导出完成、拷进移动硬盘，你说「好了，已经拷过去了」，助手报了成功（见 12-06 21:14 开始的那份对话「备份周末的照片」，最后一轮），之后没有新的要求；这一轮整理时又去看了一眼移动硬盘里的文件夹，照片和视频的张数都对得上，没有拷坏的"
    let long2 = "这份对话 12/09 15:23 已经把 7 个问题写成文档，当天下午的会也开了；中间几次说「回头」的配色方案、字体和首页布局，后来都在 12/09 那一轮里定了，文档里写着结论，链接也发给朋友了，朋友回了说看过了、没有要改的地方"
    let short = "12/9 办完：看了仓库的提交记录，三版提交都在"
    let doneRaw = """
    ```tapkite
    {"id":"dream-done","type":"object","icon":"checkmark.circle","title":"这一轮办完的","note":"3 件","rows":[
     {"icon":"1.circle","title":"备份周末的照片","sub":"\(long1)","actions":[{"title":"看依据","do":"open","url":"\(AICardProtocol.conversationLink(convA))"}]},
     {"icon":"2.circle","title":"给博客换主题并整理成文档","sub":"\(long2)","actions":[{"title":"看依据","do":"open","url":"\(AICardProtocol.conversationLink(convB))"}]},
     {"icon":"3.circle","title":"事项「给相册加对比视图」","sub":"\(short)","actions":[{"title":"看这件","do":"open","url":"tapkite://matter/album-compare"}]}]}
    ```
    """
    let workKV = #"[["因为什么","以前的主题在手机上字太小，周末要给朋友看"],["做了什么","换成新主题，改了首页布局和字体，写了一页说明"],["为什么这么做","按你说的先保证手机上好读，配色用你挑的那套"],["结果和收益","手机上首页一屏读完，加载快了一半；说明文档能直接发给朋友"]]"#
    let workObject = """
    ```tapkite
    {"id":"dream-work-1","type":"object","icon":"text.bubble","title":"给博客换主题并备好说明","note":"事项：给博客换主题 · 12-07 20:00","kv":\(workKV),
     "actions":[{"title":"接着聊 · 12-07 20:00","do":"open","style":"normal","url":"\(AICardProtocol.conversationLink(convA))"},
                {"title":"接着聊 · 12-09 14:59","do":"open","style":"normal","url":"\(AICardProtocol.conversationLink(convB))"},
                {"title":"看这件","do":"open","style":"tertiary","url":"tapkite://matter/blog-theme"}]}
    ```
    """
    let workConfirm = workObject.replacingOccurrences(of: #""type":"object""#, with: #""type":"confirm","need":false"#)
        .replacingOccurrences(of: #""style":"normal","url":"\#(AICardProtocol.conversationLink(convA))""#, with: #""style":"primary","url":"\#(AICardProtocol.conversationLink(convA))""#)
    func card(_ raw: String) -> AICard? { cardsOf(FakeRecord(id: UUID(), raw: raw, cardStates: [:])).cards.first }
    if let done = card(doneRaw), let work = card(workObject), let old = card(workConfirm) {
        let folded = makeCard(done, st())
        check(folded.rowFolded(0) == true && folded.rowFolded(1) == true, "长的小字折着（前两行）")
        check(folded.rowFolded(2) == nil, "短的那行放得下，不折、没有「展开全文」")
        check(axButtons(folded, "展开全文").filter { !$0.isHiddenOrHasHiddenAncestor }.count == 2, "折着的两行各一个「展开全文」")
        let h0 = folded.fittingSize.height
        let opened = makeCard(done, st())
        let pressed = axButtons(opened, "展开全文").first { !$0.isHiddenOrHasHiddenAncestor }?.accessibilityPerformPress() ?? false
        resize(opened)
        check(pressed && opened.rowFolded(0) == false && opened.rowFolded(1) == true, "点第一行的「展开全文」：只有那一行全露出来")
        check(opened.fittingSize.height > h0 + 20, "展开后卡片变高（\(Int(h0)) → \(Int(opened.fittingSize.height))）")
        check(axButtons(opened, "收起").filter { !$0.isHiddenOrHasHiddenAncestor }.count == 1, "展开的那行下面变成「收起」")
        let again = makeCard(done, st())
        again.toggleRowFold(0)
        again.toggleRowFold(0)
        resize(again)
        check(again.rowFolded(0) == true && abs(again.fittingSize.height - h0) < 1, "收起：回到折着的样子、一样高")
        // 今天做了的事：结果卡（键值那几行照画），没有琥珀点和描边、不是决策卡、没有白底主按钮
        let workView = makeCard(work, st())
        let oldView = makeCard(old, st())
        check(!work.isDecision && workView.showsKV && !workView.amber, "做了的事是结果卡：画出键值，不琥珀")
        check(oldView.amber, "（对照）以前写成确认卡：琥珀描边")
        check(axButtons(workView, "接着聊 · 12-07 20:00").count == 1 && axButtons(workView, "看这件").count == 1, "按钮照旧：接着聊、看这件")
        sceneBoth("report-fold", width: 380, columns: [
            [("清单：长的小字折着", folded), ("点了第一行「展开全文」", opened)],
            [("今天做了的事：结果卡（现在）", workView), ("以前：确认卡、琥珀（对照）", oldView)],
        ])
    } else {
        check(false, "构造的日报卡片解析得出来")
    }
}

do {
    // 卡片上一个按钮在办（转圈）时：只是去看、去拿的（打开目录 / 网址、复制、看对话）照样能按；
    // 要交回 Agent 的、tapkite:// 里会办事的（不用了）照旧等着——以前整张卡的按钮一起禁掉，「打开成图目录」点了没反应
    var c = AICard(id: "export", type: .object, title: "配图导出了", icon: "photo.on.rectangle", note: "9 张")
    c.actions = [AICardAction(title: "同步文档", kind: .agent, style: .primary, busy: "同步文档中…", done: "已同步"),
                 openA("打开成图目录", "file:///tmp"),
                 AICardAction(title: "撤销还原旧图", kind: .agent, style: .tertiary),
                 AICardAction(title: "复制路径", kind: .copy, text: "/tmp"),
                 openA("看对话", AICardProtocol.conversationLink(convA)),
                 openA("不用了", AICardProtocol.dismissLink(convA))]
    check(c.actions.map(AICardSet.looksOnly) == [false, true, false, true, true, false], "哪些按钮只是去看、去拿：打开目录、复制、看对话；交回 Agent 的、「不用了」不算")
    var undo = openA("撤销", AICardProtocol.conversationLink(convA)); undo.tapkite = .undoLink
    check(!AICardSet.looksOnly(undo) && AICardSet.looksOnly(openA("在日报里看", AICardProtocol.dailyLink("2026-12-08")))
          && AICardSet.looksOnly(openA("看这件", AICardProtocol.matterLink("blog-theme"))) && !AICardSet.looksOnly(openA("接着办", AICardProtocol.resumeLink(convA)))
          && !AICardSet.looksOnly(openA("接着聊这件", AICardProtocol.matterChatLink("blog-theme"))) && !AICardSet.looksOnly(AICardAction(title: "先不转", kind: .local)),
          "撤销、接着办、接着聊这件、本地记一笔都不算只是去看；看日报、看事项算")
    var got: [String] = []
    let v = makeCard(c, st { $0.busy = ["a0"] }) { $0.onAction = { k, _ in got.append(k) } }
    func press(_ t: String) -> Bool { axButtons(v, t).first?.accessibilityPerformPress() ?? false }
    check(!press("同步文档") && !press("撤销还原旧图") && !press("不用了") && got.isEmpty, "「同步文档」在办：它自己、别的要办事的按钮都按不动")
    check(press("打开成图目录") && press("复制路径") && press("看对话") && got == ["a1", "a3", "a4"], "在办时「打开成图目录」「复制路径」「看对话」照样能按")
    check(press("打开成图目录") && got.count == 4, "打开可以再按一次")
    // 清单一行在办：别的行、卡片底部只是去看的照样能按
    var l = AICard(id: "files", type: .list, title: "三份文件")
    l.rows = [AICardRow(title: "第一份", actions: [AICardAction(title: "发出去", kind: .agent), openA("打开", "file:///tmp/a")]),
              AICardRow(title: "第二份", actions: [AICardAction(title: "发出去", kind: .agent), openA("打开", "file:///tmp/b")])]
    l.actions = [AICardAction(title: "全部发出去", kind: .agent, style: .primary), openA("打开目录", "file:///tmp")]
    var rowGot: [String] = []
    let lv = makeCard(l, st { $0.busy = ["a0"] }) { $0.onAction = { k, _ in rowGot.append(k) } }
    let opens = axButtons(lv, "打开")
    check(opens.count == 2 && opens.allSatisfy { $0.accessibilityPerformPress() } && axButtons(lv, "打开目录").first?.accessibilityPerformPress() == true
          && Set(rowGot) == ["r0:1", "r1:1", "a1"], "卡片级的按钮在办：每一行的「打开」和底部的「打开目录」照样能按")
    check(axButtons(lv, "发出去").allSatisfy { !$0.accessibilityPerformPress() }, "卡片级的按钮在办：每一行要办事的照旧等着")
    // 没办成不会算到「打开」头上：在办的那个失败了，琥珀「重试」还是它
    let fs = st { $0.busy = ["a0"] }
    let fv = makeCard(c, fs) { $0.onAction = { _, _ in } }
    _ = axButtons(fv, "打开成图目录").first?.accessibilityPerformPress()
    fs.busy = []; fs.failed = "文档没连上"
    fv.update(card: c, state: fs)
    check((axButtons(fv, "同步文档").first?.accessibilityValue() as? String) == "重试" && (axButtons(fv, "打开成图目录").first?.accessibilityValue() as? String) != "重试",
          "在办时按过「打开」，后来没办成：「重试」落在主按钮上，不落在「打开」上")
}

if ProcessInfo.processInfo.environment["CARD_GALLERY_LINKS_ONLY"] != nil {
    // 只看 tapkite:// 按钮这一节：到这里为止都是离屏画（cacheDisplay，窗口不上屏）；后面有一节要把窗口排到屏幕外发鼠标事件，不跑
    print(failures.isEmpty ? "\n全部通过" : "\n✗ \(failures.count) 项失败：\n" + failures.map { "  - " + $0 }.joined(separator: "\n"))
    exit(failures.isEmpty ? 0 : 1)
}

// MARK: - 自检

print("— 高度（380 / 340）")
for (name, mk) in samples {
    for w in [CGFloat(380), 340] {
        let v = makeCard(mk(), st(), width: w)
        let h = v.fittingSize.height
        check(h > 40 && h <= 600, "\(name) @\(Int(w))：高度 \(Int(h))")
    }
}

print("— 每个按钮都能按标签找到，按下回调对的 key")
for (name, mk) in samples {
    let c = mk()
    // 每种「展开谁」各建一张：底部按钮、行内按钮在任何一张里都看得到；选项按钮要展开那一个
    let configs: [Int?] = c.options.isEmpty ? [nil] : Array(c.options.indices)
    for sel in configs {
        let s = st { $0.selected = sel }
        var got: [(String, AICardAction)] = []
        let v = makeCard(c, s) { $0.onAction = { got.append(($0, $1)) } }
        _ = host(v)
        var keys: [String] = []
        for (i, r) in c.rows.enumerated() { for j in r.actions.indices { keys.append("r\(i):\(j)") } }
        if let sel { for j in c.options[sel].actions.indices { keys.append("o\(sel):\(j)") } }
        if sel == nil || sel == 0 { for i in c.actions.indices { keys.append("a\(i)") } }
        var seen: [String: Int] = [:]
        for k in keys {
            guard let a = c.action(for: k) else { check(false, "\(name)：key \(k) 找不到按钮数据"); continue }
            let n = seen[a.title, default: 0]
            seen[a.title] = n + 1
            let found = axButtons(v, a.title)
            guard found.count > n else { check(false, "\(name)：找不到按钮「\(a.title)」（\(k)）"); continue }
            got.removeAll()
            let ok = found[n].accessibilityPerformPress()
            check(ok && got.count == 1 && got.first?.0 == k && got.first?.1 == a, "\(name)：「\(a.title)」→ \(k)")
        }
    }
}

print("— 收起只剩标题那行")
for (name, mk) in samples.prefix(8) {
    let full = makeCard(mk(), st())
    let col = makeCard(mk(), st(), mode: .collapsed)
    let h = col.fittingSize.height
    check(h == 42 && h < full.fittingSize.height, "\(name)：收起 \(Int(h))pt（整张 \(Int(full.fittingSize.height))）")
}


print("— 视图卡（第 9 种）放进卡片")
do {
    func viewCard(_ id: String, _ json: [String: Any], actions: [AICardAction] = []) -> AICard {
        var c = AICard(id: id, type: .view, title: json["title"] as? String ?? "")
        c.view = AIViewSpec.parse(json)
        c.actions = actions
        return c
    }
    let q4 = viewCard("q4", ["title": "Q4 花钱节奏", "alt": "已花 86 万，12/16 花完预算",
                             "blocks": [["stats": [["value": "86.0", "unit": "万", "label": "已花"], ["value": "124", "unit": "万", "label": "预算"]]],
                                        ["bar": [["label": "研发", "value": 118, "base": 110], ["label": "市场", "value": 64, "base": 70]]]]],
                      actions: [openA("打开表格", "/System/Applications/Numbers.app")])
    for w in [CGFloat(380), 340] {
        let v = makeCard(q4, st(), width: w)
        let h = v.fittingSize.height
        check(h > 150 && h < 420 && v.viewBlocksView.map { abs($0.width - (w - 32)) < 0.5 } == true, "积木卡 @\(Int(w))：高度 \(Int(h))，积木宽 \(Int(v.viewBlocksView?.width ?? 0))")
    }
    let col = makeCard(q4, st(), mode: .collapsed)
    check(col.fittingSize.height == 42, "积木卡收起只剩标题那行（\(Int(col.fittingSize.height))pt）")
    // 宽度切换：同一张卡从 380 换到 340，积木跟着重排
    let sw = makeCard(q4, st(), width: 380)
    let blocks = sw.viewBlocksView
    sw.width = 340
    sw.frame.size.width = 340
    resize(sw)
    check(sw.viewBlocksView === blocks && blocks.map { abs($0.width - 308) < 0.5 } == true, "380 → 340：同一个积木视图，跟着变窄")
    // 浅色模式：窗口是浅色的，卡片和积木照样是黑块
    let lw = host(sw)
    lw.appearance = NSAppearance(named: .aqua)
    check(blocks?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, "浅色模式下积木也是黑块（深色外观）")

    let canvasJSON: [String: Any] = ["title": "骑行路线", "kind": "canvas", "height": 200, "alt": "早高峰走滨海步道，14.2 km",
                                     "html": "<svg viewBox='0 0 348 200' width='100%' height='100%'><text x='12' y='24' fill='var(--fg)'>滨海步道</text></svg>"]
    let route = viewCard("route", canvasJSON)
    let cv = makeCard(route, st())
    _ = host(cv)
    check(cv.canvasView?.parksWhenHidden == true && cv.canvasView?.statusNote == "画好了，先自己看一眼", "画布卡：卡片里放画布（看不见时停网页进程），先自检")
    check(abs(cv.fittingSize.height - (13 + 20 + 10 + 200 + 14)) < 2, "画布卡的高度 = 标题那行 + 画布 200（\(Int(cv.fittingSize.height))）")
    let canvas = cv.canvasView
    cv.update(card: route, state: st { $0.collapsed = true })
    cv.mode = .collapsed
    check(cv.fittingSize.height == 42 && cv.canvasView === canvas && canvas?.superview?.superview == nil, "收起：只剩一行，画布还在（接着自检）但不在卡片里")
    cv.mode = .full
    check(cv.canvasView === canvas && canvas?.window != nil, "再展开：还是同一张画布（不重跑）")
    cv.tearDown()
    let limited = makeCard(route, st { $0.canvasLimited = true })
    check(limited.canvasView == nil && limited.viewBlocksView?.showsAlt == true, "一次回复多出来的画布：只显示 alt")
    let ro = makeCard(route, st(), mode: .readOnly)
    check(ro.canvasView == nil && ro.viewBlocksView?.showsAlt == true, "只读（用过的点开看）、没查过的画布：只显示 alt，不再自检")
    let ro2 = makeCard(route, st { $0.canvasPassed = [route.view!.canvas!.checkKey] }, mode: .readOnly)
    check(ro2.canvasView != nil && ro2.canvasView?.statusNote == nil, "只读、查过的：直接显示，不再自检")
    ro2.tearDown()
    check(cv.accessibilityLabel() == "骑行路线：早高峰走滨海步道，14.2 km", "朗读用 alt（\(cv.accessibilityLabel() ?? "")）")
}

print("— 交互回调")
do {
    var toggles = 0
    let v = makeCard(evtShare(), st()) { $0.onToggleCollapse = { toggles += 1 } }
    _ = host(v)
    let hb = allViews(v).first { $0.accessibilityRole() == .button && ($0.accessibilityLabel() ?? "").hasPrefix("收起「") }
    check(hb?.accessibilityPerformPress() == true && toggles == 1, "标题那行无障碍按下 → onToggleCollapse")
}
do {
    var sel: [Int] = []
    let c = meetChoice()
    let v = makeCard(c, st()) { $0.onSelectOption = { sel.append($0) } }
    _ = host(v)
    _ = axButtons(v, c.options[1].title).first?.accessibilityPerformPress()
    _ = axButtons(v, c.options[0].title).first?.accessibilityPerformPress()
    check(sel == [1, -1], "点第 2 个选项 → 1；再点展开着的推荐项 → -1（都收起），实际 \(sel)")
    var reopen = 0, none = 0
    let p = makeCard(c, st { $0.picked = (0, 0); $0.done = ["o0:0"] }) { $0.onReopen = { reopen += 1 } }
    _ = host(p)
    check(axButtons(p, "换一个（另外 2 个）").first?.accessibilityPerformPress() == true && reopen == 1, "拍过板：「换一个」→ onReopen")
    check(allViews(p).contains { ($0.accessibilityValue() as? String) == "约了 周四 11/27 15:00" }, "拍过板：选中那项写着 done 的字")
    let n = makeCard(c, st()) { $0.onNoneHint = { none += 1 } }
    _ = host(n)
    check(axButtons(n, "都不合适？说一下你想要的").first?.accessibilityPerformPress() == true && none == 1, "「都不合适？」→ onNoneHint")
}
do {
    var tones: [Int] = [], grew = 0
    let v = makeCard(draftReply(), st()) { $0.onTone = { tones.append($0) } }
    v.onHeightChange = { grew += 1 }
    _ = host(v)
    check(axButtons(v, "换个语气").first?.accessibilityPerformPress() == true && grew == 1, "「换个语气」→ 卡片自己展开语气列表、onHeightChange")
    check(axButtons(v, "换成正式").count == 1 && axButtons(v, "换成轻松").isEmpty, "语气列表里没有当前的「轻松」")
    _ = axButtons(v, "换成正式").first?.accessibilityPerformPress()
    check(tones == [1] && axButtons(v, "换个语气").count == 1, "选「正式」→ onTone(1)，列表收起")
}
do {
    var got = 0
    let c = confirmMia()
    let v = makeCard(c, st { $0.done = ["a0"] }, mode: .readOnly) { $0.onAction = { _, _ in got += 1 } }
    _ = host(v)
    let b = axButtons(v, "先存草稿").first
    check(b != nil && b?.accessibilityPerformPress() == false && got == 0, "只读：按钮在、按不动")
    check(!v.amber, "只读的确认卡不画琥珀")
    check(makeCard(c, st()).amber, "没拍板的确认卡画琥珀描边")
}
do {
    var got: [String] = []
    let c = objReply()
    let v = makeCard(c, st { $0.busy = ["a0"] }) { $0.onAction = { k, _ in got.append(k) } }
    _ = host(v)
    check(axButtons(v, "发送给 Hanne").first?.accessibilityPerformPress() == false, "执行中的按钮按不动（标签还是原名）")
    check(axButtons(v, "在 Mail 打开").first?.accessibilityPerformPress() == true && got == ["a1"], "执行中时「打开」照样能按（只是去看，不改东西）")
    got.removeAll()
    let d = makeCard(evtShare(), st { $0.done = ["a0", "a1"] }) { $0.onAction = { k, _ in got.append(k) } }
    _ = host(d)
    check(axButtons(d, "在日历打开").first?.accessibilityPerformPress() == true && got == ["a0"], "做完的「打开」还能再按")
    check(axButtons(d, "撤销").first?.accessibilityPerformPress() == false, "做完的「撤销」不能再按")
    got.removeAll()
    let f = makeCard(c, st { $0.failed = "Mail 没有响应" }) { $0.onAction = { k, _ in got.append(k) } }
    _ = host(f)
    let fb = axButtons(f, "发送给 Hanne").first
    check((fb?.accessibilityValue() as? String) == "重试" && fb?.accessibilityPerformPress() == true && got == ["a0"], "失败：主按钮变「重试」，按下再发 a0")
    check(axButtons(f, "改一下").isEmpty, "只是失败（没自动重试过）：没有「改一下」")
    // 交回 Agent 没回报 / 没成功、等着自动重试：按钮照样转圈，下面一行小字
    let rt = makeCard(c, st { $0.busy = ["a0"]; $0.retryNote = "Mail 没有响应 · 2 秒后自动重试" })
    _ = host(rt)
    check(rt.retryNoteText == "Mail 没有响应 · 2 秒后自动重试" && axButtons(rt, "发送给 Hanne").first?.accessibilityPerformPress() == false,
          "等着自动重试：按钮转圈按不动，下面一行「… · 2 秒后自动重试」")
    // 自动重试 3 次还不行：失败那行写上，后面「改一下」
    var fixed = 0
    got.removeAll()
    let out = makeCard(c, st { $0.failed = "Mail 没有响应"; $0.failedKey = "a0"; $0.retried = 3 }) { $0.onAction = { k, _ in got.append(k) }; $0.onFix = { fixed += 1 } }
    _ = host(out)
    check(allViews(out).contains { ($0.accessibilityValue() as? String) == "Mail 没有响应 · 自动重试了 3 次" }, "重试用完：失败那行「… · 自动重试了 3 次」")
    check(axButtons(out, "改一下").first?.accessibilityPerformPress() == true && fixed == 1, "「改一下」回调 onFix")
    check((axButtons(out, "发送给 Hanne").first?.accessibilityValue() as? String) == "重试" && axButtons(out, "发送给 Hanne").first?.accessibilityPerformPress() == true && got == ["a0"],
          "按钮还是琥珀「重试」，按下报 a0")
    // 一摞里拍了板：按钮弹一下（不重画、不丢点击）；下一张升上来
    let sub0 = out.contentView.subviews.first
    out.bounce(key: "a0")
    out.riseContentIn()
    check(out.contentView.subviews.first === sub0, "弹一下 / 升上来只是动画，不重建内容")
}
do {
    let c = meetChoice()
    let v = makeCard(c, st())
    let s = st()
    let sub0 = v.contentView.subviews.first
    v.update(card: c, state: s)
    check(v.contentView.subviews.first === sub0, "内容没变时 update 不重建")
    s.selected = 2
    v.update(card: c, state: s)
    check(v.contentView.subviews.first !== sub0, "状态变了才重建")
    // 外壳按另一个宽度量高度（摊成两列前算位置）：不能把现在的排版弄乱
    v.layoutSubtreeIfNeeded()
    let h340 = v.height(forWidth: 340)
    v.layoutSubtreeIfNeeded()
    let items = v.contentView.subviews
    check(h340 >= v.fittingSize.height && items.allSatisfy { abs($0.frame.width - v.contentView.bounds.width) < 0.5 },
          "按 340 量完（\(Int(h340))）再布局，内容还是按 380 排")
}

print("— 长按 / 点击（鼠标事件，随航触摸转过来的也是这样）")
func mouse(_ type: NSEvent.EventType, _ p: NSPoint, _ w: NSWindow) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
}
func spin(_ t: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
do {
    var longs = 0, toggles = 0, acts: [String] = []
    let v = makeCard(evtShare(), st()) {
        $0.onLongPress = { longs += 1 }
        $0.onToggleCollapse = { toggles += 1 }
        $0.onAction = { k, _ in acts.append(k) }
    }
    let w = host(v)
    // 没排进屏幕的窗口不派发 sendEvent：放到屏幕外、全透明再排进来
    w.alphaValue = 0
    w.setFrameOrigin(NSPoint(x: -3000, y: -3000))
    w.orderFrontRegardless()
    // 窗口坐标（左下角原点）
    func wp(_ p: NSPoint) -> NSPoint { v.convert(p, to: nil) }
    let headerPt = wp(NSPoint(x: 60, y: 22))        // 标题那行的字上
    let bodyPt = wp(NSPoint(x: 200, y: 70))         // 事件标题附近
    w.sendEvent(mouse(.leftMouseDown, headerPt, w)); spin(0.05); w.sendEvent(mouse(.leftMouseUp, headerPt, w))
    check(toggles == 1 && longs == 0, "点标题那行 → onToggleCollapse")
    w.sendEvent(mouse(.leftMouseDown, bodyPt, w)); spin(0.62); w.sendEvent(mouse(.leftMouseUp, bodyPt, w))
    check(longs == 1 && toggles == 1, "按住 0.6s → onLongPress，点击被吞掉")
    w.sendEvent(mouse(.leftMouseDown, headerPt, w)); spin(0.62); w.sendEvent(mouse(.leftMouseUp, headerPt, w))
    check(longs == 2 && toggles == 1, "在标题那行按住也算长按，不收起")
    w.sendEvent(mouse(.leftMouseDown, bodyPt, w))
    w.sendEvent(mouse(.leftMouseDragged, NSPoint(x: bodyPt.x + 20, y: bodyPt.y), w)); spin(0.62)
    w.sendEvent(mouse(.leftMouseUp, NSPoint(x: bodyPt.x + 20, y: bodyPt.y), w))
    check(longs == 2, "挪动超过 8pt 不算长按")
    if let b = axButtons(v, "在日历打开").first {
        let bp = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
        w.sendEvent(mouse(.leftMouseDown, bp, w)); spin(0.62); w.sendEvent(mouse(.leftMouseUp, bp, w))
        check(longs == 2 && acts == ["a0"], "按钮上按住不算长按，松开照常执行")
    } else { check(false, "找不到「在日历打开」") }
}

print("— 用过的")
do {
    let c = meetChoice()
    let s = st { $0.picked = (0, 0); $0.done = ["o0:0"] }
    let it = AIUsedItem(card: c, state: s)
    check(it.line == "约了 周四 11/27 15:00", "AIUsedItem 从选中的按钮取那一行字：\(it.line ?? "nil")")
    var opened: [String] = []
    let u = AIUsedSectionView(width: 380)
    u.onOpen = { opened.append($0) }
    u.update(items: [it, AIUsedItem(id: "cal", title: "周三的周会和行程撞了", dropped: "组织者把周三的周会取消了，不用挪"),
                     AIUsedItem(id: "fl", title: "去程航班", stale: true)])
    u.frame = NSRect(x: 0, y: 0, width: 380, height: u.fittingSize.height)
    _ = host(u)
    u.layoutSubtreeIfNeeded()
    check(abs(u.fittingSize.height - 3 * 32 - 29) < 6, "三行的高度 \(Int(u.fittingSize.height))")
    check(axButtons(u, "挑一个时间").first?.accessibilityPerformPress() == true && opened == ["meet"], "点一行 → onOpen(id)")
    check(axButtons(u, "周三的周会和行程撞了").isEmpty, "撤回了的那行不能点")
}

print("— 以前的几版")
/// 带两版历史的回复草稿（第 3 版是现在这张）
func versioned() -> (AICard, AICardState) {
    let s = st { $0.updatedAt = Date(); $0.version = 3 }
    s.archive(objReply("好的，我看一下时间。"), at: Date(timeIntervalSinceNow: -3600 * 3))
    s.archive(objReply("收到，我尽量准时。"), at: Date(timeIntervalSinceNow: -3600))
    return (objReply(), s)
}
do {
    let (c, s) = versioned()
    var heights = 0, acts: [String] = []
    let v = makeCard(c, s) { $0.onHeightChange = { heights += 1 }; $0.onAction = { k, _ in acts.append(k) } }
    _ = host(v)
    let texts = { allViews(v).compactMap { $0.accessibilityValue() as? String } }
    check(texts().contains { $0.hasPrefix("第 3 / 3 版 · 更新于") }, "右下角：第 3 / 3 版 · 更新于 …（\(texts().filter { $0.hasPrefix("第") })）")
    check(axButtons(v, "上一版").first?.isAccessibilityEnabled() == true && axButtons(v, "下一版").first?.isAccessibilityEnabled() == false,
          "现在这版：‹ 能按，› 到头了")
    check(axButtons(v, "上一版").first?.accessibilityPerformPress() == true, "按 ‹")
    resize(v)
    check(texts().contains { $0.hasPrefix("第 2 / 3 版") } && !axButtons(v, "回到最新").isEmpty, "翻到第 2 版：右下角第 2 / 3 版，顶上「回到最新」")
    check(texts().contains { $0.contains("收到，我尽量准时。") }, "画的是第 2 版的内容")
    check(axButtons(v, "发送给 Hanne").first?.isAccessibilityEnabled() == false, "旧版只读：按钮按不了")
    _ = axButtons(v, "上一版").first?.accessibilityPerformPress()
    resize(v)
    check(texts().contains { $0.hasPrefix("第 1 / 3 版") } && axButtons(v, "上一版").first?.isAccessibilityEnabled() == false, "第 1 版：‹ 到头了")
    _ = axButtons(v, "下一版").first?.accessibilityPerformPress()
    _ = axButtons(v, "下一版").first?.accessibilityPerformPress()
    resize(v)
    check(texts().contains { $0.hasPrefix("第 3 / 3 版") } && axButtons(v, "回到最新").isEmpty, "› 一直翻到现在这版：顶上那条没了")
    check(axButtons(v, "发送给 Hanne").first?.accessibilityPerformPress() == true && acts == ["a0"], "现在这版按钮照常能按")
    check(heights >= 4, "翻版本：每次都报高度变了，外壳重排（\(heights)）")
    // 没有以前的版本：照旧只写时间
    let plain = makeCard(objReply(), st { $0.updatedAt = Date() })
    check(axButtons(plain, "上一版").isEmpty, "没更新过：没有翻版本的箭头")
}

// MARK: - 画廊

print("— 画廊")
func column(_ w: CGFloat, _ list: [(String, AICard, AICardState, AICardView.Mode, (AICardView) -> Void)]) -> [(String, NSView)] {
    list.map { cap, c, s, m, f in (cap, makeCard(c, s, width: w, mode: m, configure: f) as NSView) }
}
let none: (AICardView) -> Void = { _ in }
for w in [CGFloat(380), 340] {
    scene("01-cards-\(Int(w))", width: w, columns: [
        column(w, [("约时间 · 推荐的默认展开", meetChoice(), st(), .full, none),
                   ("日历事件", evtShare(), st(), .full, none),
                   ("回复草稿（对象）", objReply(), st(), .full, none)]),
        column(w, [("超预算（数字 + 条）", budgetMetric(), st(), .full, none),
                   ("今天要回的 3 封（清单）", listCard(), st(), .full, none),
                   ("改动", diffCard(), st(), .full, none),
                   ("按部门汇总（无基准）", deptMetric(), st(), .full, none)]),
        column(w, [("草稿 · 语气", draftReply(), st(), .full, none),
                   ("确认发信（琥珀）", confirmMia(), st(), .full, none),
                   ("去程航班", flightChoice(), st(), .full, none)]),
        column(w, [("确认新建事件", confirmEvt(), st(), .full, none),
                   ("3 封说明草稿", objDrafts(), st(), .full, none),
                   ("邀请已发出（琥珀状态）", evtInvite(), st(), .full, none),
                   ("确认改草稿（diff）", confirmDiff(), st(), .full, none)]),
    ], whiteWindows: { _ in [NSRect(x: 20, y: 60, width: 300, height: 380)] })
}

var stateCols: [[(String, NSView)]] = []
do {
    let w: CGFloat = 380
    let draft = makeCard(draftReply(), st(), width: w)
    _ = axButtons(draft, "换个语气").first?.accessibilityPerformPress()
    resize(draft)
    let upd = makeCard(evtShare(), st { $0.changes = [(key: "提醒", old: "提前 15 分钟", new: "提前 30 分钟（19:00）")]; $0.statusLine = "提醒：提前 30 分钟（19:00）" }, width: w)
    _ = axButtons(upd, "刚更新 · 改了啥").first?.accessibilityPerformPress()
    resize(upd)
    stateCols = [
        column(w, [("选项 · 展开了第 2 个", meetChoice(), st { $0.selected = 1 }, .full, none),
                   ("选项 · 拍过板（换一个）", meetChoice(), st { $0.picked = (0, 0); $0.done = ["o0:0"] }, .full, none),
                   ("航班 · 订这班执行中", flightChoice(), st { $0.busy = ["o0:0"] }, .full, none)]),
        column(w, [("事件 · 撤销做完了（状态行琥珀）", evtShare(), st { $0.done = ["a1"]; $0.statusLine = "已从日历删除"; $0.statusWarn = true }, .full, none),
                   ("回复草稿 · 发送中", objReply(), st { $0.busy = ["a0"] }, .full, none),
                   ("回复草稿 · 失败", objReply(), st { $0.failed = "Mail 没有响应，草稿还在草稿箱里" }, .full, none),
                   ("回复草稿 · 等着自动重试", objReply(), st { $0.busy = ["a0"]; $0.retryNote = "Mail 没有响应 · 2 秒后自动重试" }, .full, none),
                   ("回复草稿 · 自动重试 3 次还不行", objReply(), st { $0.failed = "Mail 没有响应"; $0.failedKey = "a0"; $0.retried = 3 }, .full, none),
                   ("清单 · 第 1 行做完", listCard(), st { $0.done = ["r0:0"] }, .full, none)])
            + [("草稿 · 换个语气（列表打开）", draft as NSView)],
        column(w, [("收起 · 没看过（蓝点）", evtShare(), st(), .collapsed, { $0.unseen = true }),
                   ("收起 · 上一轮", objReply(), st(), .collapsed, { $0.previousRound = true }),
                   ("收起", budgetMetric(), st(), .collapsed, none),
                   ("收起 · 确认卡（不画琥珀）", confirmMia(), st(), .collapsed, none),
                   ("上一轮 · 没看过", evtInvite(), st(), .full, { $0.previousRound = true; $0.unseen = true })])
            + [("刚更新 · 点开看改了啥", upd as NSView)],
        column(w, [("已过时（选项都藏起来）", flightChoice(), st { $0.stale = true }, .full, none),
                   ("更正卡", flFix(), st(), .full, none),
                   ("只读（用过的点开看）", confirmMia(), st { $0.done = ["a0"] }, .readOnly, none),
                   ("撤回了", calClash(), st { $0.dropped = "组织者把周三的周会取消了，不用挪" }, .full, none)]),
    ]
    let used = AIUsedSectionView(width: w)
    used.update(items: [AIUsedItem(card: meetChoice(), state: st { $0.picked = (0, 0); $0.done = ["o0:0"] }),
                        AIUsedItem(id: "cal", title: "周三的周会和行程撞了", dropped: "组织者把周三的周会取消了，不用挪"),
                        AIUsedItem(id: "fl", title: "去程航班", stale: true),
                        AIUsedItem(id: "mia", title: "要发出去了，确认一下", line: "已发送")])
    used.openID = "mia"
    used.frame = NSRect(x: 0, y: 0, width: w, height: used.fittingSize.height)
    stateCols[3].append(("用过的 · 4（正常 / 撤回了 / 已过时 / 点开着）", used))
    let (vc, vs) = versioned()
    stateCols[0].append(("更新过两次（右下角翻版本）", makeCard(vc, vs, width: w)))
    let old = makeCard(vc, vs, width: w)
    _ = axButtons(old, "上一版").first?.accessibilityPerformPress()
    resize(old)
    stateCols[0].append(("翻到第 2 版（只读）", old))
    scene("02-states", width: w, columns: stateCols)
}

do {
    let w: CGFloat = 380
    let used = AIUsedSectionView(width: w)
    used.update(items: [AIUsedItem(card: meetChoice(), state: st { $0.picked = (0, 0); $0.done = ["o0:0"] })])
    used.frame = NSRect(x: 0, y: 0, width: w, height: used.fittingSize.height)
    scene("03-on-white", width: w, columns: [
        column(w, [("白色窗口上 · 事件", evtShare(), st(), .full, none),
                   ("白色窗口上 · 选项", hotelChoice(), st(), .full, none),
                   ("白色窗口上 · 确认", calClash(), st(), .full, none)]) + [("白色窗口上 · 用过的", used)],
        column(w, [("一半压在白色窗口上", objReply(), st(), .full, none),
                   ("一半压在白色窗口上 · 数字", budgetMetric(), st(), .full, none),
                   ("收起", listCard(), st(), .collapsed, none),
                   ("收起", diffCard(), st(), .collapsed, none)]),
    ], whiteWindows: { s in [NSRect(x: 0, y: 0, width: 700, height: s.height)] }, blobs: false)
}

// 内容很长：放不下就折行、卡片往下长（以前标题、每行的字、选项都是单行，长一点只剩省略号）
do {
    func longList() -> AICard {
        var c = AICard(id: "longlist", type: .list, title: "这周要处理的几件事，按紧急程度排好了，标题本身也写得特别长需要折行", icon: "com.apple.mail", note: "按急迫程度排")
        c.rows = [AICardRow(icon: "com.apple.mail", title: "Hanne · 本周设计分享会的场地、时间和要带的东西都改了一遍", sub: "建议：回复「会准时到」，顺便问一下新场地要不要提前登记访客、有没有投影仪的转接头",
                            actions: [AICardAction(title: "回复", kind: .agent, busy: "起草中…", done: "草稿好了")]),
                  AICardRow(icon: "com.apple.iCal", title: "Leo · 下周评审时间", sub: "建议：约周二上午",
                            actions: [AICardAction(title: "约周二上午十点的评审", kind: .agent), AICardAction(title: "改到周四下午再说", kind: .agent)]),
                  AICardRow(icon: "com.apple.Preview", title: "Mia · 合同终稿.pdf", sub: "没有按钮的一行：小字很长的时候也应该整段写出来，而不是只留前面十几个字加省略号")]
        return c
    }
    func longChoice() -> AICard {
        var c = AICard(id: "longchoice", type: .choice, title: "两种做法挑一个", icon: "com.google.Chrome", note: "都能在周五前做完")
        let go = [AICardAction(title: "就这么办", kind: .agent, style: .primary)]
        c.options = [AICardOption(title: "先把旧接口保留两周，新旧一起跑，观察没问题再下线旧的", sub: "稳，但这两周要同时维护两套；监控和告警也得各配一份，值班的人会多一些事情", recommended: true,
                                  preview: [AICardKV(key: "需要改动的服务和模块", value: "网关、订单、结算三个服务，各加一个开关"), AICardKV(key: "风险", value: "低")], actions: go),
                     AICardOption(title: "周五晚上直接切到新接口，旧的当场下线", sub: "快，只要一次发布；但出了问题只能整体回滚，周末要有人盯着，回滚大概需要二十分钟", actions: go)]
        c.noneHint = "都不合适？按住这里说一下你想要的做法，比如先切一部分流量看看"
        return c
    }
    func longConfirm() -> AICard {
        var c = AICard(id: "longconfirm", type: .confirm, title: "要把这封邮件发给整个项目组的四十多个人，确认一下内容和收件人", note: "Mail · 新邮件")
        c.kv = [AICardKV(key: "收件人和抄送的名单", value: "项目组全体（43 人）、抄送两位总监"), AICardKV(key: "主题", value: "下周一起切换到新的发布流程：需要每个人在周五前完成的三件事")]
        c.actions = [AICardAction(title: "发出去", kind: .agent, style: .primary), AICardAction(title: "不用了", kind: .local, style: .tertiary)]
        return c
    }
    func longMetric() -> AICard {
        var c = AICard(id: "longmetric", type: .metric, title: "超预算", icon: "chart.bar.xaxis", note: "Q4")
        c.big = "1,284,560.75"; c.unit = "元"; c.delta = "比上季度 +14.2%"
        c.sub = "合计多花的部分"
        c.bars = [AICardBar(label: "官网改版和落地页", value: 118, base: 100, display: "+18.5 万"), AICardBar(label: "用户调研", value: 108, base: 100, display: "+8%")]
        return c
    }
    func textsOf(_ v: NSView) -> [NSView] { allViews(v).filter { String(describing: type(of: $0)) == "AICText" } }
    for w in [CGFloat(380), 340] {
        let short = makeCard(listCard(), st(), width: w).fittingSize.height
        let list = makeCard(longList(), st(), width: w)
        check(list.fittingSize.height > short + 60, "清单 @\(Int(w))：字多了卡片往下长（\(Int(short)) → \(Int(list.fittingSize.height))）")
        for (name, v) in [("清单", list), ("选项", makeCard(longChoice(), st(), width: w)), ("确认", makeCard(longConfirm(), st(), width: w)),
                          ("数字", makeCard(longMetric(), st(), width: w))] {
            // 每段字的框都在卡片里面，而且高度够它折行后写完（3 行以内的不省略）
            let bad = textsOf(v).filter { t in
                let f = t.convert(t.bounds, to: v)
                return f.maxX > v.bounds.width - 10 || f.minX < 0 || f.maxY > v.bounds.height
            }
            check(bad.isEmpty, "\(name) @\(Int(w))：字都在卡片里面（\(bad.count) 处超出）")
        }
    }
    // 标题那行的「说一下」（小气泡）：设了回调才有，点了回调；收成一行、只读的没有
    do {
        var said = 0
        let v = makeCard(listCard(), st(), width: 380) { $0.onComment = { said += 1 } }
        let b = axButtons(v, "对「今天要回的 3 封」说一下")
        check(b.count == 1, "标题那行有「说一下」")
        _ = b.first?.accessibilityPerformPress()
        check(said == 1, "点「说一下」→ onComment")
        check(axButtons(makeCard(listCard(), st(), width: 380), "对「今天要回的 3 封」说一下").isEmpty, "没设回调：不画")
        check(axButtons(makeCard(listCard(), st(), width: 380, mode: .collapsed) { $0.onComment = {} }, "对「今天要回的 3 封」说一下").isEmpty, "收成一行：不画")
        check(axButtons(makeCard(listCard(), st(), width: 380, mode: .readOnly) { $0.onComment = {} }, "对「今天要回的 3 封」说一下").isEmpty, "只读：不画")
    }
    do {
        let plain = makeCard(objReply(), st(), width: 380).fittingSize.height
        let stamped = makeCard(objReply(), st { $0.updatedAt = Date(); $0.version = 2 }, width: 380)
        check(stamped.fittingSize.height > plain + 10 && stamped.fittingSize.height < plain + 30, "有更新时间的卡多一行小字（\(Int(plain)) → \(Int(stamped.fittingSize.height))）")
        check(allViews(stamped).contains { ($0.accessibilityValue() as? String) == "更新于 刚刚" }, "刚更新的写「更新于 刚刚」")
        let now = Date()
        check(AICardView.stamp(now.addingTimeInterval(-59), now: now) == "刚刚", "不到 1 分钟：刚刚")
        check(AICardView.stamp(now.addingTimeInterval(-125), now: now) == "2 分钟前", "半小时以内：N 分钟前")
        check(AICardView.stamp(now.addingTimeInterval(-29 * 60 - 50), now: now) == "29 分钟前", "29 分 50 秒：29 分钟前")
        let old = AICardView.stamp(now.addingTimeInterval(-31 * 60), now: now)
        check(old.contains(":") && !old.contains("前"), "超过半小时：写当时的时间（\(old)）")
        check(AICardView.stamp(Date(timeIntervalSince1970: 0)).contains("/"), "不是今天的带月日")
    }
    do {
        let ended = AIUsedItem(card: objReply(), state: st { $0.ended = true; $0.usedLine = "已发出" })
        check(ended.line == "已结束 · 已发出" && ended.ended, "用过的那一行：已结束 · 结果")
        check(AIUsedItem(card: objReply(), state: st { $0.ended = true }).line == "已结束", "没写结果：只写已结束")
    }
    let w: CGFloat = 380
    let collapsed = makeCard(longList(), st(), width: w, mode: .collapsed)
    check(collapsed.fittingSize.height < 50, "收成一行的卡标题还是一行（\(Int(collapsed.fittingSize.height))）")
    scene("04-long", width: w, columns: [
        column(w, [("清单 · 字很长", longList(), st(), .full, none), ("收起 · 标题很长", longList(), st(), .collapsed, none)]),
        column(w, [("选项 · 字很长", longChoice(), st(), .full, none), ("选项 · 拍过板", longChoice(), st { $0.picked = (0, 0); $0.done = ["o0:0"] }, .full, none)]),
        column(w, [("确认 · 字很长", longConfirm(), st(), .full, none), ("数字 · 很长", longMetric(), st(), .full, none),
                   ("带「说一下」+ 更新时间", listCard(), st { $0.updatedAt = Date(); $0.version = 2 }, .full, { $0.onComment = {} }),
                   ("决策卡：说一下 + 忽略", calClash(), st(), .full, { $0.onComment = {}; $0.ignorable = true })])
            + [("用过的：拍过板 / 已结束 / 忽略了", { () -> NSView in
                let u = AIUsedSectionView(width: w)
                u.update(items: [AIUsedItem(card: meetChoice(), state: st { $0.picked = (0, 0); $0.done = ["o0:0"] }),
                                 AIUsedItem(card: objReply(), state: st { $0.ended = true; $0.usedLine = "已发出" }),
                                 AIUsedItem(card: calClash(), state: st { $0.ignored = true })])
                u.frame = NSRect(x: 0, y: 0, width: w, height: u.fittingSize.height)
                return u
            }())],
    ])
    // 卡片里的图片：一张（按比例定高）、几张（两列）、找不到的文件、网上的图（不自动下载）
    do {
        func png(_ name: String, _ size: NSSize, _ color: NSColor) -> String {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill(); NSRect(origin: .zero, size: size).fill()
            NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: size.width * 0.3, y: size.height * 0.3, width: size.width * 0.4, height: size.height * 0.4)).fill()
            NSGraphicsContext.restoreGraphicsState()
            let path = NSTemporaryDirectory() + "tapkite-gallery-" + name + ".png"
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return path
        }
        let wide = png("wide", NSSize(width: 800, height: 400), .systemBlue), tall = png("tall", NSSize(width: 300, height: 900), .systemTeal)
        let missing = "/tmp/tapkite-gallery-no-such-file.png", remote = "https://example.com/a.png"
        for src in [wide, tall, missing] { _ = AICImageStore.get(src, then: {}) }
        spin(0.8)
        func imgCard(_ id: String, _ title: String, _ imgs: [AICardImage]) -> AICard {
            var c = AICard(id: id, type: .object, title: title, icon: "photo")
            c.images = imgs
            return c
        }
        let w: CGFloat = 380
        let one = makeCard(imgCard("i1", "一张", [AICardImage(src: wide)]), st(), width: w, mode: .full)
        let none = makeCard(imgCard("i0", "一张", []), st(), width: w, mode: .full)
        let dh = one.fittingSize.height - none.fittingSize.height
        check(dh > 120 && dh < 200, "一张 2:1 的图：按比例定高（多出 \(Int(dh))）")
        let tallCard = makeCard(imgCard("i2", "竖图", [AICardImage(src: tall)]), st(), width: w, mode: .full)
        check(tallCard.fittingSize.height - none.fittingSize.height < 256, "竖图最高 240（多出 \(Int(tallCard.fittingSize.height - none.fittingSize.height))）")
        let bad = makeCard(imgCard("i3", "找不到", [AICardImage(src: missing)]), st(), width: w, mode: .full)
        check(bad.fittingSize.height - none.fittingSize.height < 60, "找不到的文件：只占一行提示")
        if case .remote = AICImageStore.get(remote, then: {}) {} else { check(false, "网上的图不自动下载") }
        var withRows = listCard(); withRows.images = [AICardImage(src: wide), AICardImage(src: tall), AICardImage(src: wide)]
        let no: (AICardView) -> Void = { _ in }
        check(AIUsedItem(card: imgCard("r", "本周流量图", []), state: st { $0.ignored = true }).line == "关掉了", "关掉了的结果卡：用过的那行写「关掉了」")
        check(AIUsedItem(card: calClash(), state: st { $0.ignored = true }).line == "忽略了", "忽略了的决策卡：照旧写「忽略了」")
        scene("05-images", width: w, columns: [
            column(w, [("一张 + 说明", imgCard("a", "本周流量图", [AICardImage(src: wide, caption: "周三的峰值来自推送，其余几天平稳")]), st(), .full, no),
                       ("竖图（最高 240）", imgCard("b", "手机截图", [AICardImage(src: tall)]), st(), .full, no)]),
            column(w, [("三张 + 清单", withRows, st(), .full, no),
                       ("结果卡：关掉", imgCard("c", "两张", [AICardImage(src: wide), AICardImage(src: tall)]), st(), .full, { $0.ignorable = true })]),
            column(w, [("找不到的文件", imgCard("d", "找不到", [AICardImage(src: missing)]), st(), .full, no),
                       ("网上的图（点了才加载）", imgCard("e", "网上的图", [AICardImage(src: remote)]), st(), .full, no),
                       ("关掉了的结果卡点开：放回去", imgCard("r", "本周流量图", []), st { $0.ignored = true; $0.usedLine = "关掉了" }, .full, { $0.ignorable = true })])
                + [("用过的：关掉了", { () -> NSView in
                    let u = AIUsedSectionView(width: w)
                    u.update(items: [AIUsedItem(card: imgCard("r", "本周流量图", []), state: st { $0.ignored = true; $0.usedLine = "关掉了" })])
                    u.frame = NSRect(x: 0, y: 0, width: w, height: u.fittingSize.height)
                    return u
                }())],
        ])
    }
}

// MARK: - 长文字：都显示全，不打省略号
do {
    let long = "把华东大区直营门店周末晚高峰时段的线上订单按客单价从高到低排好，再发给负责这几家店的同事逐条确认"
    func tall(_ short: AICard, _ lng: AICard, _ what: String, by: CGFloat = 30) -> AICardView {
        let a = makeCard(short, st()), b = makeCard(lng, st())
        check(b.fittingSize.height >= a.fittingSize.height + by, "\(what)：折行显示全，卡片变高（\(Int(a.fittingSize.height)) → \(Int(b.fittingSize.height))）")
        return b
    }
    var shots: [(String, NSView)] = []
    // 列表：标题、小字不限行数；行里按钮的字太长也折行
    var l = listCard()
    l.rows[0].title = long + long
    l.rows[0].sub = long + long + long
    shots.append(("列表行", tall(listCard(), l, "列表行的标题和小字（原来最多 3 / 4 行）", by: 120)))
    var lb = listCard()
    lb.rows[0].actions[0].title = long
    shots.append(("行里的按钮", tall(listCard(), lb, "列表行里的长按钮", by: 14)))
    // 选项：收着的选项小字也写全
    var m = meetChoice()
    m.options[1].sub = long + long
    m.options[2].title = long + long
    shots.append(("选项", tall(meetChoice(), m, "收着的选项的标题和小字（原来 3 / 2 行）", by: 80)))
    // 数字卡的条形：名字折行
    var bm = budgetMetric()
    bm.bars[0].label = long
    shots.append(("条形", tall(budgetMetric(), bm, "数字卡条形的名字", by: 30)))
    // 卡片标题、右边的灰字、底下的按钮
    var t = budgetMetric()
    t.title = long + long + long
    shots.append(("标题", tall(budgetMetric(), t, "卡片标题（原来最多 3 行）", by: 60)))
    var n = budgetMetric()
    n.note = long
    shots.append(("灰字", tall(budgetMetric(), n, "标题右边的灰字", by: 30)))
    var btn = listCard()
    btn.actions[0].title = long
    shots.append(("按钮", tall(listCard(), btn, "比一行还宽的按钮", by: 10)))
    if outDir != nil {
        scene("long-text", width: 380, columns: [Array(shots.prefix(3)), Array(shots.dropFirst(3).prefix(2)), Array(shots.dropFirst(5))])
    }
}

if failures.isEmpty {
    print("\n全部通过")
    exit(0)
} else {
    print("\n✗ \(failures.count) 项失败：")
    failures.forEach { print("  - " + $0) }
    exit(1)
}
