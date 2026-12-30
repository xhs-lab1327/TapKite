// CardProtocolTests — AI 卡片协议的纯逻辑测试：解析 tapkite 块（含视图卡、关系图）、关系图排版（纯函数，假量字）、流式提取、隐藏消息（含【画布自检】）、账本、给 Agent 的说明、
// 清单里那一句（gist）、卡片夹三栏怎么分（AgentFolderSort）
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/AICardModel.swift Sources/AIViewSpec.swift Sources/AIViewFlow.swift Sources/AICardProtocol*.swift Sources/AICanvasReport.swift Sources/AICanvasInbox.swift Sources/AICanvasLook.swift Sources/AICardViewRules.swift Sources/AgentFolderModel.swift Tests/CardProtocolTests/main.swift -o build/card-protocol-tests && ./build/card-protocol-tests
// 卡片样例照审阅页 v3.5 的 EVT_SHARE / objReply / LIST_CARD / BUDGET_METRIC / DRAFT_REPLY / MEET_CHOICE / CONFIRM_MIA / DIFF_CARD
import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}

func section(_ title: String, _ body: () -> Void) {
    let p0 = passed, f0 = failed
    body()
    print("\(failed == f0 ? "✓" : "✗") \(title)（\(passed - p0) 过 / \(failed - f0) 失败）")
}

/// 解析一个块里的第 i 条 put
func card(_ json: String, _ i: Int = 0) -> AICard? {
    let ops = AICardProtocol.parseBlock(json)
    guard ops.indices.contains(i), case .put(let c) = ops[i] else { print("     （没解析出卡片：\(ops)）"); return nil }
    return c
}

func isInvalid(_ op: AICardOp?) -> Bool { if case .invalid? = op { return true } else { return false } }
func reason(_ op: AICardOp?) -> String { if case .invalid(_, let r)? = op { return r } else { return "" } }
func block(_ json: String) -> String { "```tapkite\n" + json + "\n```" }

// MARK: - 1. 八种卡片

section("事件卡（EVT_SHARE）") {
    let c = card("""
    {"id":"cal","type":"event","title":"日历","icon":"com.apple.iCal","note":"刚刚添加",
     "event":{"title":"设计分享会","month":"11月","day":"26","weekday":"周三","time":"19:30–21:00","place":"南山 LandMark Coffee"},
     "status":"已加到「个人」日历 · 提前 15 分钟提醒",
     "actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app","done":"已打开"},
                {"title":"撤销","do":"agent","style":"tertiary","say":"删掉日历事件「设计分享会」","busy":"撤销中…","done":"已撤销"}]}
    """)
    var want = AICard(id: "cal", type: .event, title: "日历")
    want.icon = "com.apple.iCal"
    want.note = "刚刚添加"
    want.event = AICardEvent(title: "设计分享会", month: "11月", day: "26", weekday: "周三", time: "19:30–21:00", place: "南山 LandMark Coffee")
    want.status = "已加到「个人」日历 · 提前 15 分钟提醒"
    want.actions = [AICardAction(title: "在日历打开", kind: .open, url: "/System/Applications/Calendar.app", done: "已打开"),
                    AICardAction(title: "撤销", kind: .agent, style: .tertiary, say: "删掉日历事件「设计分享会」", busy: "撤销中…", done: "已撤销")]
    eq(c, want, "逐字段一致")
    eq(c?.isDecision, false, "只有打开 / 撤销：结果卡")

    // 只写 date：月、日、星期由 TapKite 算；数字月份补「月」；事件字段直接写在卡片上也认
    let d = card(#"{"id":"cal2","type":"event","title":"设计分享会","date":"2026-11-26","time":"19:30–21:00","status_warn":"true","status":"已从日历删除"}"#)
    eq(d?.event, AICardEvent(title: "设计分享会", month: "11月", day: "26", weekday: "周四", time: "19:30–21:00"), "date → 11月 26 周四")
    eq(d?.statusWarn, true, "status_warn 写成字符串 \"true\"")
    let m = card(#"{"id":"cal3","type":"event","event":{"title":"周会","month":12,"day":1,"weekday":"周二"}}"#)
    eq(m?.event?.month, "12月", "月份写数字 → 12月")
    eq(m?.event?.day, "1", "日写数字 → \"1\"")
    eq(m?.title, "", "没写标题 → 空")
}

section("对象卡（objReply）+ 别名") {
    // label = title、acts = actions、t / k / cls / ok 是审阅页里的简写
    let c = card("""
    {"id":"reply","type":"object","label":"回复草稿","icon":"com.apple.mail","note":"已存进 Mail 草稿箱",
     "rows":[{"icon":"com.apple.mail","title":"Re: 本周设计分享会","sub":"给 Hanne · 「收到，我会准时到。」"}],
     "acts":[{"t":"发送给 Hanne","k":"agent","cls":"pri","say":"把草稿「Re: 本周设计分享会」发给 Hanne","busy":"发送中…","ok":"已发送"},
             {"title":"在 Mail 打开","do":"open","url":"message://"}]}
    """)
    eq(c?.title, "回复草稿", "label → title")
    eq(c?.rows, [AICardRow(icon: "com.apple.mail", title: "Re: 本周设计分享会", sub: "给 Hanne · 「收到，我会准时到。」")], "rows")
    eq(c?.actions.first, AICardAction(title: "发送给 Hanne", kind: .agent, style: .primary, say: "把草稿「Re: 本周设计分享会」发给 Hanne", busy: "发送中…", done: "已发送"), "acts / t / k / cls / ok")
    eq(c?.actions.last?.kind, .open, "第二个按钮 open")
    eq(c?.isDecision, true, "有主按钮等你按：决策卡")
    eq(c.map { $0.usesUp("a0", $0.actions[0]) }, true, "按了主按钮就用完")
    eq(c.map { $0.usesUp("a1", $0.actions[1]) }, false, "打开不算用完")
}

section("清单卡（LIST_CARD）：行内按钮") {
    let c = card("""
    {"id":"inbox","type":"list","title":"今天要回的 3 封","icon":"com.apple.mail","note":"按急迫程度排",
     "rows":[{"icon":"com.apple.mail","title":"Hanne · 本周设计分享会","sub":"建议：回复「会准时到」","actions":[{"title":"回复","do":"agent","busy":"起草中…","done":"草稿好了"}]},
             {"icon":"com.apple.iCal","title":"Leo · 下周评审时间","sub":"建议：约周二上午","actions":[{"title":"约时间","do":"agent","busy":"准备中…","done":"邀请好了"}]},
             {"icon":"com.apple.Preview","title":"Mia · 合同终稿.pdf","sub":"建议：转给法务看","actions":[{"title":"起草转发","do":"agent"}]}],
     "actions":[{"title":"都按建议来","do":"agent","primary":true,"busy":"处理中…","done":"3 份草稿都好了"}]}
    """)
    eq(c?.type, .list, "type")
    eq(c?.rows.count, 3, "3 行")
    eq(c?.rows[1].actions.first?.title, "约时间", "行内按钮")
    eq(c?.action(for: "r1:0")?.title, "约时间", "key r1:0 找到行内按钮")
    eq(c?.actions.first?.style, .primary, "\"primary\": true → 主按钮")
}

section("数字卡（BUDGET_METRIC）") {
    let c = card("""
    {"id":"over","type":"metric","title":"超预算","note":"Q4 预算 · 6 个项目里","big":3,"unit":"项","delta":"+14%","sub":"合计多花 ¥6.2 万",
     "bars":[{"label":"官网改版","base":30,"value":35.4,"display":"+18%"},
             {"t":"用户调研","base":"6","v":"6.5","d":"+8%"},
             ["展会物料", 8.3, "+4%"]]}
    """)
    eq(c?.big, "3", "big 写数字 → \"3\"")
    eq(c?.bars, [AICardBar(label: "官网改版", value: 35.4, base: 30, display: "+18%"),
                 AICardBar(label: "用户调研", value: 6.5, base: 6, display: "+8%"),
                 AICardBar(label: "展会物料", value: 8.3, display: "+4%")], "三种写法的条")
    let money = card(#"{"id":"m","type":"metric","bars":[{"label":"研发","value":"¥1,180.5 万"}]}"#)
    eq(money?.bars.first?.value, 1180.5, "字符串里取数（去掉 ¥ 和千分位）")
}

section("草稿卡（DRAFT_REPLY）") {
    let c = card("""
    {"id":"draft","type":"draft","title":"回复 Hanne","icon":"com.apple.mail","default_tone":"轻松",
     "tones":[{"name":"简短","text":"收到，周三见！需要带电脑吗？"},
              {"n":"正式","x":"Hanne 你好，邀请已收到，周三 19:30 我会准时参加。请问需要我带电脑过去吗？谢谢！"},
              {"name":"轻松","text":"Hi Hanne，收到～周三晚上我会准时到。需要我带电脑过去吗？"}]}
    """)
    eq(c?.tones.count, 3, "3 种语气")
    eq(c?.tones[1].name, "正式", "n / x 简写")
    eq(c?.defaultTone, 2, "default_tone 写语气名 → 下标")
    eq(card(#"{"id":"d","type":"draft","defaultTone":1,"tones":[{"name":"a","text":"1"},{"name":"b","text":"2"}]}"#)?.defaultTone, 1, "驼峰 defaultTone")
    eq(card(#"{"id":"d","type":"draft","default_tone":9,"tones":[{"name":"a","text":"1"}]}"#)?.defaultTone, 0, "越界 → 0")
    eq(card(#"{"id":"d","type":"draft","title":"纪要","text":"① 周三办了设计分享会"}"#)?.tones, [AICardTone(name: "", text: "① 周三办了设计分享会")], "只写 text → 一种语气")
}

section("选项卡（MEET_CHOICE）") {
    let c = card("""
    {"id":"meet","type":"choice","title":"挑一个时间","icon":"com.apple.iCal","note":"你和 Hanne 都空",
     "opts":[
      {"title":"周四 11/27 15:00–15:30","sub":"前后都没会，Hanne 下午在公司","rec":true,
       "preview":{"邀请":"聊聊设计工具 · 30 分钟","时间":"周四 11/27 15:00–15:30","给":"Hanne · 附 Zoom 链接"},
       "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","busy":"发送中…","done":"邀请已发出"},
                  {"title":"只加到我的日历","do":"local","done":"已加到你的日历"},
                  {"title":"改一下","do":"edit","style":"tertiary","icon":"pencil"}]},
      {"title":"周五 11/28 10:00–10:30","sub":"你 10:30 有站会，会比较赶",
       "preview":[["邀请","聊聊设计工具 · 30 分钟"],["时间","周五 11/28 10:00–10:30"]],
       "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary"}]},
      {"title":"周三 11/26 17:30–18:00","sub":"晚上有分享会，时间偏晚","preview":"邀请：聊聊设计工具\\n时间：周三 17:30",
       "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary"}]}],
     "none_hint":"都不合适？说一下你想要的"}
    """)
    eq(c?.options.count, 3, "opts → 3 个选项")
    eq(c?.options[0].recommended, true, "rec → 推荐")
    eq(c?.options[1].recommended, false, "其它不推荐")
    eq(c?.options[0].preview.map(\.key), ["邀请", "时间", "给"], "preview 写成对象：按写的顺序")
    eq(c?.options[1].preview.last, AICardKV(key: "时间", value: "周五 11/28 10:00–10:30"), "preview 写成 [键, 值]")
    eq(c?.options[2].preview, [AICardKV(key: "邀请", value: "聊聊设计工具"), AICardKV(key: "时间", value: "周三 17:30")], "preview 写成「键：值」几行")
    eq(c?.options[0].actions.map(\.kind), [.agent, .local, .edit], "按钮 kind")
    eq(c?.options[0].actions[2].icon, "pencil", "按钮 icon")
    eq(c?.noneHint, "都不合适？说一下你想要的", "none_hint")
    eq(c?.action(for: "o0:1")?.title, "只加到我的日历", "key o0:1")
    eq(c?.isDecision, true, "选项卡是决策卡")
}

section("确认卡（CONFIRM_MIA）") {
    let c = card("""
    {"id":"send-mia","type":"confirm","title":"要发出去了，确认一下","note":"Mail · 新邮件",
     "kv":{"收件人":"Mia","抄送":"Leo","主题":"City Cycling Guide"},
     "body":"Hi Mia, here’s the English version of the City Cycling Guide I mentioned…",
     "actions":[{"title":"发送给 Mia","do":"agent","style":"primary","say":"把邮件 City Cycling Guide 发给 Mia，抄送 Leo"},
                {"title":"先存草稿","do":"agent","say":"不发，存成草稿"},
                {"title":"不用了","do":"local","style":"tertiary"}]}
    """)
    eq(c?.kv, [AICardKV(key: "收件人", value: "Mia"), AICardKV(key: "抄送", value: "Leo"), AICardKV(key: "主题", value: "City Cycling Guide")], "kv 对象按顺序")
    check(c?.body?.hasPrefix("Hi Mia") == true, "body")
    eq(c?.isDecision, true, "确认卡是决策卡")
    // 审阅页 CONFIRM_EVT 的写法：rows 里放 [键, 值]
    let e = card(#"{"id":"new-evt","type":"confirm","title":"要在日历里新建这个事件","rows":[["提醒","提前 15 分钟"],["日历","个人"]],"diff":"收到。<ins>需要带电脑吗？</ins>"}"#)
    eq(e?.kv, [AICardKV(key: "提醒", value: "提前 15 分钟"), AICardKV(key: "日历", value: "个人")], "rows 里的 [键, 值] 算 kv")
    eq(e?.rows.count, 0, "不当成对象行")
    eq(e?.diff, [.same("收到。"), .ins("需要带电脑吗？")], "确认卡也能带 diff")
}

section("改动卡（DIFF_CARD）") {
    let c = card(#"{"id":"reply-diff","type":"diff","title":"改了回复草稿","note":"Re: 本周设计分享会","diff":"收到，我会准时到。<del>谢谢！</del><ins>需要我带电脑过去吗？</ins>","actions":[{"title":"撤销这处改动","do":"agent","style":"tertiary"}]}"#)
    eq(c?.diff, [.same("收到，我会准时到。"), .del("谢谢！"), .ins("需要我带电脑过去吗？")], "<del> / <ins>")
    eq(c?.isDecision, false, "只有撤销：结果卡")
}

// MARK: - 2. diff 标记

section("diff 标记") {
    let want: [AICardDiffSpan] = [.same("收到，我会准时到。"), .del("谢谢！"), .ins("需要我带电脑过去吗？")]
    eq(AICardProtocol.parseDiff("收到，我会准时到。<del>谢谢！</del><ins>需要我带电脑过去吗？</ins>"), want, "HTML 标记")
    eq(AICardProtocol.parseDiff("收到，我会准时到。[-谢谢！-]{+需要我带电脑过去吗？+}"), want, "[- -] {+ +} 标记")
    eq(AICardProtocol.parseDiff("A<DEL>b</DEL>c"), [.same("A"), .del("b"), .same("c")], "大小写不管")
    eq(AICardProtocol.parseDiff("<del>a</del><del>b</del>"), [.del("ab")], "相邻同类合并")
    eq(AICardProtocol.parseDiff("没闭合 <del>谢谢"), [.same("没闭合 <del>谢谢")], "没闭合的按原文")
    eq(AICardProtocol.parseDiff("数组 [-1, 2]"), [.same("数组 [-1, 2]")], "像 [-1 这种不是标记")
    eq(AICardProtocol.parseDiff(""), [], "空")
    eq(card(#"{"id":"x","type":"diff","diff":["保留",{"del":"删"},{"ins":"加"}]}"#)?.diff, [.same("保留"), .del("删"), .ins("加")], "diff 写成数组")
}

// MARK: - 3. 其它指令

section("tapkite_report 写法：卡片放在 card 里") {
    let c = card(#"{"op":"put","id":"fl","task":"wait","card":{"type":"choice","label":"去程航班","opts":[{"t":"MU5137 · 07:30 → 09:45 虹桥","s":"¥820","rec":true,"acts":[{"t":"订这班","k":"agent","cls":"pri"}]}]}}"#)
    eq(c?.id, "fl", "外层的 id")
    eq(c?.type, .choice, "card 里的 type")
    eq(c?.options.first?.sub, "¥820", "s → sub")
    eq(c?.options.first?.actions.first?.style, .primary, "cls: pri")
    eq(card(#"{"op":"update","id":"fl-fix","replaces":"fl","card":{"type":"confirm","title":"你订的航班改时间了"}}"#)?.replaces, "fl", "update 也是 put；外层 replaces")
}

section("一个块里几条指令（数组 / 每行一个对象）") {
    let ops = AICardProtocol.parseBlock("""
    [{"op":"plan","tasks":[{"id":"wx","title":"看天气"},{"id":"fl","title":"订机票"},["cal","查日历"]]},
     {"id":"wx","type":"object","title":"上海天气","rows":[{"title":"周三 小雨 12–17°C","sub":"带伞"}]},
     {"op":"drop","id":"cal","why":"组织者取消了周会"}]
    """)
    eq(ops.count, 3, "3 条")
    eq(ops.first, .plan([(id: "wx", title: "看天气"), (id: "fl", title: "订机票"), (id: "cal", title: "查日历")]), "plan（含 [id, 标题] 写法）")
    if case .put(let c)? = ops.dropFirst().first { eq(c.id, "wx", "第二条 put") } else { check(false, "第二条应是 put") }
    eq(ops.last, .drop(id: "cal", why: "组织者取消了周会"), "drop")

    let lines = AICardProtocol.parseBlock("""
    {"op":"status","id":"a1","ok":true,"line":"已转给王律师，抄送 Mia"}
    {"op":"status","id":"a2","ok":false,"line":"Leo 周二没空"}
    """)
    eq(lines, [.status(id: "a1", ok: true, line: "已转给王律师，抄送 Mia"), .status(id: "a2", ok: false, line: "Leo 周二没空")], "每行一个对象")
}

section("status / drop / plan 的各种写法") {
    eq(AICardProtocol.parseBlock(#"{"op":"status","id":"reply","ok":true,"line":"已发给 Hanne"}"#), [.status(id: "reply", ok: true, line: "已发给 Hanne")], "status 成功")
    eq(AICardProtocol.parseBlock(#"{"op":"status","id":"reply","ok":"false","line":"邮件服务器拒收"}"#), [.status(id: "reply", ok: false, line: "邮件服务器拒收")], "ok 写成字符串")
    eq(AICardProtocol.parseBlock(#"{"type":"status","items":[{"id":"a1","ok":true,"line":"已转给王律师，抄送 Mia"},{"id":"a3","error":"Mia 的邮箱满了"}]}"#),
       [.status(id: "a1", ok: true, line: "已转给王律师，抄送 Mia"), .status(id: "a3", ok: false, line: "Mia 的邮箱满了")], "审阅页写法：type status + items；只有 error → 失败")
    eq(AICardProtocol.parseBlock(#"{"op":"status","id":"inbox#r1:0","status":"done"}"#), [.status(id: "inbox#r1:0", ok: true, line: nil)], "status: done")
    eq(AICardProtocol.parseBlock(#"{"op":"drop","id":"cal"}"#), [.drop(id: "cal", why: nil)], "drop 不写原因")
    eq(AICardProtocol.parseBlock(#"{"op":"plan","tasks":["看天气","订酒店"]}"#), [.plan([(id: "1", title: "看天气"), (id: "2", title: "订酒店")])], "plan 只写标题")
}

section("宽容的 JSON") {
    let c = card("""
    {
      // Agent 偶尔会写注释
      id: "wx", "TYPE": "object", "Title": "上海天气",   /* 键不加引号、大小写不一 */
      "rows": [{"title": "周三 小雨", "sub": "第一行
    第二行",},],
      "statusWarn": 1,
    }
    """)
    eq(c?.id, "wx", "注释、不加引号的键、尾逗号")
    eq(c?.title, "上海天气", "键名大小写不管")
    eq(c?.rows.first?.sub, "第一行\n第二行", "字符串里直接换行")
    eq(c?.statusWarn, true, "驼峰 statusWarn、数字 1 当 true")
    eq(card(#"{'id':'x','type':'draft','tones':[{'name':'a','text':'it\'s'}]}"#)?.tones.first?.text, "it's", "单引号")
    eq(card(#"{"id":"x","type":"object","title":"上海 🌧","rows":[]}"#)?.title, "上海 🌧", "\\u 转义和代理对")
    eq(card(#"{"id":42,"type":"object","title":"数字 id"}"#)?.id, "42", "id 写数字")
    eq(card(#"{"id":"x","options":[{"title":"A"}]}"#)?.type, .choice, "没写 type：有 options → choice")
    eq(card(#"{"id":"x","bars":[{"label":"a","value":1}]}"#)?.type, .metric, "没写 type：有 bars → metric")
    eq(card(#"{"id":"x","type":"calendar","event":{"title":"周会"}}"#)?.type, .event, "type 别名 calendar → event")
    eq(card(#"{"id":"x","type":"object","title":"t","future_field":{"a":[1,2]},"actions":[{"title":"复制","text":"内容"},{"title":"看","url":"https://example.com"}]}"#)?.actions.map(\.kind), [.copy, .open], "不认识的字段忽略；没写 do 按内容猜")
}

section("看不懂的 → invalid") {
    let broken = AICardProtocol.parseBlock(#"{"id":"x","type":"object","title":"少了括号""#)
    check(isInvalid(broken.first), "JSON 坏了")
    check(reason(broken.first).contains("JSON"), "原因里说是 JSON 的问题：\(reason(broken.first))")
    let noId = AICardProtocol.parseBlock(#"{"type":"object","title":"没有 id"}"#)
    check(isInvalid(noId.first) && reason(noId.first).contains("id"), "缺 id")
    if case .invalid(let raw, _)? = noId.first { check(raw.contains("没有 id"), "raw 带原文") }
    check(isInvalid(AICardProtocol.parseBlock(#"{"id":"v","type":"view","title":"Q4 花钱节奏"}"#).first), "视图卡什么能画的都没有")
    check(isInvalid(AICardProtocol.parseBlock(#"{"id":"v","type":"chart3d","title":"不认识"}"#).first), "不认识的 type")
    check(isInvalid(AICardProtocol.parseBlock(#"{"id":"v","title":"什么都没有"}"#).first), "没写 type 也猜不出")
    check(isInvalid(AICardProtocol.parseBlock(#"{"op":"explode","id":"x"}"#).first), "不认识的 op")
    check(isInvalid(AICardProtocol.parseBlock(#"{"op":"plan","tasks":[]}"#).first), "plan 没有 tasks")
    check(isInvalid(AICardProtocol.parseBlock(#"{"op":"status","ok":true}"#).first), "status 缺 id")
    check(isInvalid(AICardProtocol.parseBlock(#"{"op":"drop"}"#).first), "drop 缺 id")
    check(isInvalid(AICardProtocol.parseBlock("   \n").first), "空块")
    check(isInvalid(AICardProtocol.parseBlock(#""只是一句话""#).first), "不是对象")
    // 每行一个对象，第二个坏了：第一个照收
    let half = AICardProtocol.parseBlock("{\"op\":\"drop\",\"id\":\"a\"}\n{\"op\":\"drop\",\"id\":")
    eq(half.first, .drop(id: "a", why: nil), "前面好的照收")
    check(half.count == 2 && isInvalid(half.last), "后面坏的 → invalid")
}


// MARK: - 视图卡（第 9 种）

let q4View = """
{"id":"q4","type":"view","title":"Q4 花钱节奏","icon":"com.apple.iWork.Numbers","note":"Numbers · Q4 预算","alt":"已花 86 万，照这个速度 12/16 花完预算",
 "blocks":[{"stats":[{"value":"86.0","unit":"万","label":"已花"},{"value":"124","unit":"万","label":"预算"}]},
  {"line":{"series":[{"name":"实际","points":[["2026-10-01",0],["2026-11-23",86]],"area":true}],"cap":124,"now":"2026-11-23","unit":"万"}},
  {"kv":{"负责人":"Mia","截止":"12/31","备注":"按周看"}}],
 "actions":[{"title":"打开表格","do":"open","url":"/System/Applications/Numbers.app"}]}
"""
let routeView = """
{"id":"route","type":"view","kind":"canvas","title":"骑行路线","height":224,"alt":"早高峰走滨海步道，14.2 km，约 52 分钟",
 "html":"<svg viewBox='0 0 348 224'><text x='10' y='20' fill='var(--fg)'>滨海步道</text></svg><script>document.querySelector('svg').onclick=()=>tapkite.act('save')</script>",
 "bridge":{"save":0},
 "actions":[{"title":"存到地图收藏","do":"agent","style":"primary","say":"把这条路线存到地图收藏"},{"title":"打开地图","do":"open","url":"https://maps.apple.com"}]}
"""

section("视图卡：积木") {
    let c = card(q4View)
    eq(c?.type, .view, "type: view")
    eq(c?.title, "Q4 花钱节奏", "标题")
    eq(c?.view?.blocks.map(\.name), ["stats", "line", "kv"], "积木按写的顺序")
    if case .kv(let kv)? = c?.view?.blocks.last { eq(kv.map(\.key), ["负责人", "截止", "备注"], "kv 写成对象：保住 Agent 写的顺序") } else { check(false, "kv 积木") }
    if case .line(let l)? = c?.view?.blocks[1] { eq(l.cap, 124, "折线的上限线"); eq(l.series.first?.area, true, "系列铺渐变") } else { check(false, "折线积木") }
    eq(c?.view?.alt, "已花 86 万，照这个速度 12/16 花完预算", "alt")
    eq(c?.plainText, "已花 86 万，照这个速度 12/16 花完预算", "复制 / 历史 / 朗读用 alt")
    eq(c?.actions.map(\.kind), [.open], "按钮照常解析")
    eq(c?.isDecision, false, "只有打开：结果卡")
    check(c?.view?.isCanvas == false, "不是画布")
    // 没写 type、带 blocks：猜成视图卡；不认识的 type 但带积木也算
    eq(card(#"{"id":"v2","title":"走势","blocks":[{"bar":[{"label":"研发","value":118,"base":110}]}]}"#)?.type, .view, "没写 type、带 blocks → 视图卡")
    eq(card(#"{"id":"v3","type":"chart3d","title":"走势","blocks":[{"kv":[["a","b"]]}]}"#)?.type, .view, "不认识的 type 但带积木 → 视图卡")
    eq(card(#"{"id":"v4","type":"visual","title":"只有一句","alt":"画不出来也有一句话"}"#)?.view?.blocks.count, 0, "只有 alt 也收（积木整块画不出来时显示 alt）")
    // tapkite_report 写法、JSON5
    eq(card(#"{"op":"put","id":"v5","card":{"type":"view","title":"x","blocks":[{"stats":[{"value":"1","label":"件"}]}]}}"#)?.view?.blocks.count, 1, "卡片放在 card 里也收")
    eq(card("{id:'v6', type:'view', title:'单引号', blocks:[{kv:[['a','b']]},], }")?.type, .view, "宽容写法（单引号、尾逗号、键不加引号）")
    // 主按钮不是打开：决策卡（同别的卡的规矩）
    let d = card(#"{"id":"v7","type":"view","title":"挑路线","blocks":[{"kv":[["a","b"]]}],"actions":[{"title":"就走这条","do":"agent","style":"primary"}]}"#)
    eq(d?.isDecision, true, "带主按钮（交回 Agent）：决策卡")
    let o = card(#"{"id":"v8","type":"view","title":"看地图","blocks":[{"kv":[["a","b"]]}],"actions":[{"title":"打开","do":"open","style":"primary","url":"https://maps.apple.com"}]}"#)
    eq(o?.isDecision, false, "主按钮只是打开：还是结果卡")
}

section("视图卡：画布") {
    let c = card(routeView)
    eq(c?.type, .view, "kind: canvas 也是视图卡")
    eq(c?.view?.canvas?.height, 224, "高度")
    eq(c?.view?.canvas?.bridge, ["save": 0], "bridge")
    eq(c?.view?.canvas?.actionKey(for: "save"), "a0", "桥：save → 第 0 个按钮的 key")
    eq(c?.view?.canvas?.actionKey(for: "delete"), nil, "没声明的 → nil")
    check(c?.view?.canvas?.html.contains("tapkite.act('save')") == true, "html 原样")
    eq(c?.view?.canvas?.checkKey.hasPrefix("224|"), true, "自检认的那一版：高度 + html")
    eq(c?.isDecision, true, "带主按钮（存到收藏）：决策卡")
    eq(c?.plainText, "早高峰走滨海步道，14.2 km，约 52 分钟", "画布的 alt")
    eq(card(#"{"id":"c2","kind":"canvas","title":"只写了 kind","html":"<b>hi</b>","alt":"一句"}"#)?.type, .view, "只写 kind: canvas")
    eq(card(#"{"id":"c3","title":"没写 type","html":"<svg></svg>","alt":"一句"}"#)?.view?.isCanvas, true, "没写 type、带 html → 画布")
    let tall = card(#"{"id":"c4","type":"view","kind":"canvas","height":600,"html":"<b>x</b>","alt":"y"}"#)
    eq(tall?.view?.canvas?.height, 320, "超高按 320")
    check(tall?.view?.issues.contains { $0.contains("320") } == true, "记一条 issue")
    let noAlt = card(#"{"id":"c5","type":"view","kind":"canvas","title":"缺 alt","html":"<b>x</b>"}"#)
    eq(noAlt?.view?.canvas?.alt, "缺 alt", "缺 alt：拿标题顶上（复制、历史要用）")
    check(noAlt?.view?.issues.contains { $0.contains("alt") } == true, "缺 alt 记一条 issue")
    // 流式：画布块收完才出
    let s = AICardStream()
    let text = "画好了：早高峰走滨海步道。\n```tapkite\n" + routeView + "\n```\n"
    let half = s.feed(String(text.prefix(text.count / 2)))
    check(half.ops.isEmpty && !half.prose.contains("svg"), "半截画布块不发、不露出来")
    let all = s.feed(text)
    check(all.ops.count == 1 && all.prose == "画好了：早高峰走滨海步道。", "收完发一次，正文干净")
    // 改动（刚更新 · 改了啥）
    var v2 = c!
    v2.view?.canvas?.html += "<!-- v2 -->"
    check(v2.changes(from: c!).contains { $0.key == "图" && $0.new == "画布换了新版" }, "只换了画布：改了啥写「画布换了新版」")
    v2.view?.alt = "平时走沙河"
    check(v2.changes(from: c!).contains { $0.key == "说明" && $0.new == "平时走沙河" }, "alt 改了：写新的说明")
}

// MARK: - 关系图（flow 积木）

/// 卡片 JSON → 第一块关系图（没有就 nil），连同解析时记下的 issues
func flowOf(_ json: String) -> (AIViewFlow?, [String]) {
    guard let s = AIViewSpec.parse(jsonString: json) else { return (nil, []) }
    for b in s.blocks { if case .flow(let f) = b { return (f, s.issues) } }
    return (nil, s.issues)
}

section("关系图：写法和别名") {
    let (f, issues) = flowOf(#"{"type":"view","title":"一句话怎么走","blocks":[{"flow":{"nodes":[{"id":"a","title":"按住说话","sub":"0.5 秒","tone":"amber","group":"本机"},{"id":"b","title":"判断意图"},{"id":"c","title":"交给 AI"}],"edges":[["a","b"],["b","c","不是指令"]],"dir":"down"}}]}"#)
    eq(f?.nodes.map(\.title), ["按住说话", "判断意图", "交给 AI"], "节点按写的顺序")
    eq(f?.nodes.first?.sub, "0.5 秒", "sub")
    eq(f?.nodes.first?.tone, .warn, "tone: amber → 琥珀")
    eq(f?.nodes.first?.group, "本机", "group")
    eq(f?.edges, [AIViewFlow.Edge(from: 0, to: 1), AIViewFlow.Edge(from: 1, to: 2, label: "不是指令")], "连线 [from, to] / [from, to, 标注]")
    eq(f?.dir, .down, "dir 默认竖着")
    eq(issues, [], "没有要记的问题")
    // 大小写、别名：Nodes / links / source、target / text；dir: LR
    let (g, _) = flowOf(#"{"title":"x","blocks":[{"type":"graph","Nodes":[{"key":"x","label":"下单"},{"name":"付款","status":"ok"}],"links":[{"source":"x","target":"付款","text":"成功","dashed":true}],"Direction":"LR"}]}"#)
    eq(g?.nodes.map(\.id), ["x", "付款"], "id 别名 key / name")
    eq(g?.nodes.last?.tone, .good, "status: ok → 绿")
    eq(g?.edges, [AIViewFlow.Edge(from: 0, to: 1, label: "成功", dashed: true)], "连线写成对象（source / target / text / dashed）")
    eq(g?.dir, .right, "dir: LR → 横着")
    // 字符串连线、虚线的几种写法、按标题连
    let (h, _) = flowOf(#"{"flow":{"nodes":[{"id":"o","title":"提交订单"},{"id":"p","title":"审批"},{"id":"q","title":"归档"}],"edges":["o -> p：金额大","p --> q",["提交订单","q","直接归档","dashed"]]}}"#)
    eq(h?.edges, [AIViewFlow.Edge(from: 0, to: 1, label: "金额大"), AIViewFlow.Edge(from: 1, to: 2, dashed: true), AIViewFlow.Edge(from: 0, to: 2, label: "直接归档", dashed: true)],
       "\"a -> b：标注\"、\"-->\" 虚线、第 4 项 dashed、端点写标题也认")
    // 只写连线：节点从连线里收；只写一串名字：一条直线；节点里写 to
    let (e1, _) = flowOf(#"{"flow":{"edges":[["按住说话","识别"],["识别","执行"]]}}"#)
    eq(e1?.nodes.map(\.title), ["按住说话", "识别", "执行"], "只写连线：节点按出现的顺序收")
    let (e2, _) = flowOf(#"{"flow":["填单","主管","财务","打款"]}"#)
    eq(e2?.edges.map { [$0.from, $0.to] }, [[0, 1], [1, 2], [2, 3]], "只写一串名字：一条直线")
    let (e3, _) = flowOf(#"{"flow":{"nodes":[{"id":"a","title":"收信","to":["b",{"to":"c","label":"垃圾"}]},{"id":"b","title":"回复"},{"id":"c","title":"删掉"}]}}"#)
    eq(e3?.edges, [AIViewFlow.Edge(from: 0, to: 1), AIViewFlow.Edge(from: 0, to: 2, label: "垃圾")], "节点里写 to")
    // 分组写在 groups 里（组 id → 标题）
    let (e4, _) = flowOf(#"{"flow":{"nodes":["a","b",{"id":"c","group":"cloud"}],"edges":[["a","b"],["b","c"]],"groups":[{"id":"local","title":"本机","nodes":["a","b"]},{"id":"cloud","title":"云端"}]}}"#)
    eq(e4?.nodes.map { $0.group ?? "-" }, ["本机", "本机", "云端"], "groups 列组员、节点写组 id：都换成组的标题")
    // 积木外面没包 flow、卡片顶上直接写 nodes / edges、type: flow 的卡
    eq(flowOf(#"{"title":"x","blocks":[{"nodes":["a","b"],"edges":[["a","b"]]}]}"#).0?.edges.count, 1, "积木没包一层 flow")
    eq(flowOf(#"{"title":"x","nodes":["a","b"],"edges":[["a","b"]]}"#).0?.nodes.count, 2, "卡片顶上直接写 nodes / edges")
    let c = card(#"{"id":"arch","type":"flow","title":"架构","nodes":[{"id":"a","title":"网关"},{"id":"b","title":"服务"}],"edges":[["a","b"]]}"#)
    eq(c?.type, .view, "type: flow 的卡当视图卡")
    eq(c?.view?.blocks.map(\.name), ["flow"], "里面是一块关系图")
    eq(card("{id:'f2', flow:{nodes:['a','b'], edges:[['a','b'],],},}")?.view?.blocks.map(\.name), ["flow"], "没写 type、带 flow（JSON5）→ 视图卡")
}

section("关系图：坏输入和上限") {
    // 连到不存在的节点、连到自己、重复 id、重复的线
    let (f, issues) = flowOf(#"{"flow":{"nodes":[{"id":"a","title":"甲"},{"id":"b","title":"乙"},{"id":"a","title":"重复的甲"}],"edges":[["a","b"],["a","zz"],["b","b"],["a","b","又写一遍"]]}}"#)
    eq(f?.nodes.map(\.title), ["甲", "乙"], "重复 id：只留第一个")
    eq(f?.edges, [AIViewFlow.Edge(from: 0, to: 1, label: "又写一遍")], "连到不存在的、连到自己的丢掉；重复的线合成一条（标注取写了的）")
    check(issues.contains { $0.contains("重复") && $0.contains("「a」") }, "重复 id 记进 issues：\(issues)")
    check(issues.contains { $0.contains("zz") && $0.contains("不存在") }, "连到不存在的节点记进 issues")
    check(issues.contains { $0.contains("连到自己") }, "连到自己的线记进 issues")
    // 空图：整块跳过（有 alt 时整张卡显示 alt）
    let empty = AIViewSpec.parse(jsonString: #"{"title":"空","alt":"填单 → 审批 → 打款","blocks":[{"flow":{"nodes":[],"edges":[]}}]}"#)
    check(empty?.blocks.isEmpty == true && empty?.alt != nil, "空图：这块不画，留着 alt")
    check(empty?.issues.contains { $0.contains("flow") } == true, "空图记一条 issue：\(empty?.issues ?? [])")
    check(AIViewSpec.parse(jsonString: #"{"title":"空","blocks":[{"flow":{"edges":[["a"]]}}]}"#) == nil, "什么都画不了、也没 alt → 整张卡 nil")
    // 超过 12 个节点：留前 12 个，连到后面的线一起不画，more 记着没画的
    let names = (1...15).map { "第\($0)步" }
    let json = "{\"flow\":{\"nodes\":[" + names.map { "\"\($0)\"" }.joined(separator: ",") + "],\"edges\":["
        + (1..<15).map { "[\"\(names[$0 - 1])\",\"\(names[$0])\"]" }.joined(separator: ",") + "]}}"
    let (big, bigIssues) = flowOf(json)
    eq(big?.nodes.count, AIViewSpec.maxFlowNodes, "只画前 12 个节点")
    eq(big?.more, 3, "还有 3 个没画")
    eq(big?.edges.count, 11, "连到后面的线不画（14 条留 11 条）")
    check(bigIssues.contains { $0.contains("15 个节点") && $0.contains("12") }, "超上限记进 issues：\(bigIssues)")
    // 连线超过 24 条、分组超过 4 个
    let manyNodes: [String] = (0..<12).map { i -> String in "{\"id\":\"n\(i)\",\"group\":\"g\(i % 6)\"}" }
    var manyEdges: [String] = []
    for i in 0..<12 { for j in (i + 1)..<12 { manyEdges.append("[\"n\(i)\",\"n\(j)\"]") } }
    let many = "{\"flow\":{\"nodes\":[" + manyNodes.joined(separator: ",") + "],\"edges\":[" + manyEdges.joined(separator: ",") + "]}}"
    let (m, mIssues) = flowOf(many)
    eq(m?.edges.count, AIViewSpec.maxFlowEdges, "连线只画前 24 条")
    eq(Set(m?.nodes.compactMap(\.group) ?? []).count, AIViewSpec.maxFlowGroups, "分组只画前 4 个框，其余的节点不进框")
    check(mIssues.contains { $0.contains("24") } && mIssues.contains { $0.contains("分组") }, "都记进 issues：\(mIssues)")
}

// 关系图排版用的假量字：汉字宽一个字号、ASCII 宽 0.55 个字号，行高 1.3 个字号，按宽度贪心折行（和字体无关、结果可复现）
func fakeMeasure(_ s: String, _ k: AIFlowText, _ w: CGFloat) -> CGSize {
    let size: CGFloat = k == .title ? 12 : 10.5
    var lines = 1, cur: CGFloat = 0, widest: CGFloat = 0
    for ch in s {
        if ch == "\n" { widest = max(widest, cur); cur = 0; lines += 1; continue }
        let cw = ch.isASCII ? size * 0.55 : size
        if cur + cw > w + 0.01 && cur > 0 { widest = max(widest, cur); cur = 0; lines += 1 }
        cur += cw
    }
    return CGSize(width: ceil(max(widest, cur)), height: CGFloat(lines) * ceil(size * 1.3))
}
let fakeMetrics = AIFlowMetrics(measure: fakeMeasure)

func segHits(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(0.01, abs(a.x - b.x)), height: max(0.01, abs(a.y - b.y))).intersects(r)
}
func onBorder(_ p: CGPoint, _ r: CGRect) -> Bool {
    guard r.insetBy(dx: -0.6, dy: -0.6).contains(p) else { return false }
    return abs(p.x - r.minX) < 0.6 || abs(p.x - r.maxX) < 0.6 || abs(p.y - r.minY) < 0.6 || abs(p.y - r.maxY) < 0.6
}

/// 排版的通用检查（不重叠、不出界、方向、横竖折线、线不穿框、标注不压节点、分组框包住自己的）；返回问题清单
func layoutProblems(_ f: AIViewFlow, _ l: AIFlowLayout, width W: CGFloat) -> [String] {
    var p: [String] = []
    if l.nodes.count != f.nodes.count { p.append("节点数 \(l.nodes.count) ≠ \(f.nodes.count)") }
    for (i, r) in l.nodes.enumerated() {
        if r.minX < -0.01 || r.maxX > W + 0.01 || r.minY < -0.01 || r.maxY > l.size.height + 0.01 { p.append("节点 \(i) 出界 \(r)") }
        for j in (i + 1)..<l.nodes.count where r.intersects(l.nodes[j]) { p.append("节点 \(i)、\(j) 压在一起") }
    }
    for e in l.edges {
        let fe = f.edges[e.index], a = l.nodes[fe.from], b = l.nodes[fe.to]
        let fwd = l.direction == .down ? b.minY >= a.maxY - 0.01 : b.minX >= a.maxX - 0.01
        let back = l.direction == .down ? a.minY >= b.maxY - 0.01 : a.minX >= b.maxX - 0.01
        if e.reversed ? !back : !fwd { p.append("边 \(e.index) 的层次方向不对") }
        for k in 1..<e.points.count where abs(e.points[k - 1].x - e.points[k].x) > 0.01 && abs(e.points[k - 1].y - e.points[k].y) > 0.01 { p.append("边 \(e.index) 有斜线") }
        if !onBorder(e.points[0], a) { p.append("边 \(e.index) 不是从起点框边出来的") }
        if !onBorder(e.points[e.points.count - 1], b) { p.append("边 \(e.index) 没连到终点框边") }
        for k in 1..<e.points.count {
            for (i, r) in l.nodes.enumerated() where segHits(e.points[k - 1], e.points[k], r.insetBy(dx: 1, dy: 1)) { p.append("边 \(e.index) 穿过节点 \(i)") }
        }
        if let lr = e.label {
            if let i = l.nodes.firstIndex(where: { $0.intersects(lr) }) { p.append("边 \(e.index) 的标注压到节点 \(i)") }
            if lr.minX < -0.01 || lr.maxX > W + 0.01 || lr.minY < -0.01 { p.append("边 \(e.index) 的标注出界") }
        } else if fe.label != nil { p.append("边 \(e.index) 的标注没放下") }
    }
    let labels = l.edges.compactMap(\.label)
    for i in labels.indices { for j in (i + 1)..<labels.count where labels[i].intersects(labels[j]) { p.append("两个标注压在一起") } }
    for g in l.groups {
        for (i, n) in f.nodes.enumerated() {
            if n.group == g.title { if !g.frame.contains(l.nodes[i]) { p.append("分组「\(g.title)」没包住节点 \(i)") } }
            else if g.frame.intersects(l.nodes[i]) { p.append("分组「\(g.title)」压到不是它的节点 \(i)") }
        }
        if g.frame.minX < -0.01 || g.frame.maxX > W + 0.01 { p.append("分组「\(g.title)」出界") }
        if !g.frame.contains(g.titleFrame) { p.append("分组「\(g.title)」的标题不在框里") }
    }
    for i in l.groups.indices { for j in (i + 1)..<l.groups.count where l.groups[i].frame.intersects(l.groups[j].frame) { p.append("两个分组框交叉") } }
    return p
}

/// 排版用的形状：(名字, JSON, 宽)
let flowShapes: [(String, String, CGFloat)] = [
    ("直线", #"{"flow":["按住说话","识别","判断意图","执行"]}"#, 348),
    ("分叉再汇合", #"{"flow":{"nodes":["提交","检查","自动通过","人工审核","归档"],"edges":[["提交","检查"],["检查","自动通过","金额小"],["检查","人工审核","金额大"],["自动通过","归档"],["人工审核","归档"]]}}"#, 348),
    ("一对多", #"{"flow":{"nodes":["网关","用户","订单","库存","支付","消息","搜索"],"edges":[["网关","用户"],["网关","订单"],["网关","库存"],["网关","支付"],["网关","消息"],["网关","搜索"]]}}"#, 348),
    ("多对一（带标注）", #"{"flow":{"nodes":["邮件","日历","提醒","今天要做的事"],"edges":[["邮件","今天要做的事","待回复"],["日历","今天要做的事","会议"],["提醒","今天要做的事","到期"]]}}"#, 348),
    ("带环", #"{"flow":{"nodes":["提交","主管","财务","打款","补材料"],"edges":[["提交","主管"],["主管","财务","通过"],["财务","打款"],["主管","补材料","退回"],["财务","补材料"],["补材料","提交","重新提交"]]}}"#, 348),
    ("两个互指", #"{"flow":{"nodes":["客户端","服务端"],"edges":[["客户端","服务端","请求"],["服务端","客户端","响应"]]}}"#, 348),
    ("带分组", #"{"flow":{"nodes":[{"id":"t","title":"触控层","group":"本机"},{"id":"s","title":"语音识别","group":"本机"},{"id":"r","title":"意图判断","group":"本机"},{"id":"x","title":"指令执行","group":"本机"},{"id":"a","title":"Agent","sub":"命令行","group":"AI"},{"id":"c","title":"卡片","group":"AI"}],"edges":[["t","s"],["s","r"],["r","x","指令"],["r","a","问题"],["a","c","tapkite 块"]]}}"#, 348),
    ("分层架构", #"{"flow":{"nodes":[{"id":"app","title":"App","group":"客户端"},{"id":"web","title":"网页","group":"客户端"},{"id":"gw","title":"网关","group":"服务"},{"id":"o","title":"订单服务","group":"服务"},{"id":"u","title":"用户服务","group":"服务"},{"id":"db","title":"数据库","group":"存储"},{"id":"mq","title":"消息队列","group":"存储"}],"edges":[["app","gw"],["web","gw"],["gw","o"],["gw","u"],["o","db"],["u","db"],["o","mq","下单事件","dashed"]]}}"#, 308),
    ("孤立节点", #"{"flow":{"nodes":["收到消息","写回复","发出去","备注：周末不回","草稿箱"],"edges":[["收到消息","写回复"],["写回复","发出去"]]}}"#, 348),
    ("12 个节点的宽图", #"{"flow":{"nodes":["总入口","一","二","三","四","五","六","七","八","九","十","十一"],"edges":[["总入口","一"],["总入口","二"],["总入口","三"],["总入口","四"],["总入口","五"],["总入口","六"],["总入口","七"],["总入口","八"],["总入口","九"],["总入口","十"],["总入口","十一"]]}}"#, 348),
    ("长标题", #"{"flow":{"nodes":[{"id":"a","title":"把用户在触控板上的长按识别成一次说话会话","sub":"手指停住 0.5 秒"},{"id":"b","title":"语音识别"},{"id":"c","title":"把识别出来的整句话交给意图判断，看是本地指令还是要问 AI 的问题"}],"edges":[["a","b"],["b","c","本地指令（打开、切换、排窗口）"]]}}"#, 348),
    ("12 个节点带回边和虚线", #"{"flow":{"nodes":["需求","设计","评审","前端","后端","接口","联调","测试","修复","验收","上线","复盘"],"edges":[["需求","设计"],["设计","评审"],["评审","设计","不过"],["评审","前端"],["评审","后端"],["后端","接口"],["前端","联调"],["接口","联调"],["联调","测试"],["测试","修复","有问题"],["修复","测试"],["测试","验收"],["验收","上线"],["上线","复盘"],["需求","复盘","dashed"]]}}"#, 348),
    ("横着（短）", #"{"flow":{"dir":"right","nodes":["说话","识别","执行"],"edges":[["说话","识别","0.5 秒"],["识别","执行"]]}}"#, 348),
    ("横着放不下", #"{"flow":{"dir":"right","nodes":["提交订单","检查库存","扣款","发货","签收","评价"],"edges":[["提交订单","检查库存"],["检查库存","扣款"],["扣款","发货"],["发货","签收"],["签收","评价"]]}}"#, 348),
    ("没有连线", #"{"flow":{"nodes":["日历","邮件","备忘录","提醒事项","照片","地图","音乐","天气"]}}"#, 308),
    ("一个节点", #"{"flow":{"nodes":["只有我"]}}"#, 348),
]

section("关系图排版：十几种形状都不重叠、不出界、线不穿框") {
    for (name, json, w) in flowShapes {
        guard let f = flowOf(json).0 else { check(false, "\(name)：解析失败"); continue }
        guard let l = AIFlowLayout.make(f, width: w, metrics: fakeMetrics) else { check(false, "\(name)：排不出来"); continue }
        let probs = layoutProblems(f, l, width: w)
        check(probs.isEmpty, "\(name)：\(probs.prefix(4).joined(separator: "；"))")
        check(l.size.width == w && l.size.height > 0, "\(name)：大小 \(l.size)")
        eq(AIFlowLayout.make(f, width: w, metrics: fakeMetrics), l, "\(name)：同样的输入排出来一样")
    }
}

section("关系图排版：分层、环、方向、退而求其次") {
    func lay(_ name: String) -> (AIViewFlow, AIFlowLayout)? {
        guard let s = flowShapes.first(where: { $0.0 == name }), let f = flowOf(s.1).0, let l = AIFlowLayout.make(f, width: s.2, metrics: fakeMetrics) else { return nil }
        return (f, l)
    }
    if let (_, l) = lay("直线") {
        eq(Set(l.nodes.map(\.midX)).count, 1, "直线：竖成一列（中线对齐）")
        check(zip(l.nodes, l.nodes.dropFirst()).allSatisfy { $0.maxY < $1.minY }, "直线：一层一个，从上往下")
        check(l.edges.allSatisfy { $0.points.count == 2 }, "直线：每条线都是直的")
    }
    if let (_, l) = lay("分叉再汇合") {
        check(abs(l.nodes[2].minY - l.nodes[3].minY) < 0.01 && l.nodes[4].minY > l.nodes[2].maxY, "分叉：两支在同一层，汇合点在下面")
        check(abs(l.nodes[1].midX - (l.nodes[2].midX + l.nodes[3].midX) / 2) < 1, "分叉：分叉点在两支正中")
    }
    if let (f, l) = lay("带环") {
        let back = l.edges.filter(\.reversed)
        eq(back.map { f.nodes[f.edges[$0.index].from].title }, ["补材料"], "带环：补材料 → 提交 这条反过来参与分层（只反一条）")
        if let e = back.first { check(onBorder(e.points.last!, l.nodes[0]) && e.points.last!.y == l.nodes[0].maxY, "带环：回边的箭头画在提交的底边上（照原方向）") }
        check(l.nodes[0].maxY < l.nodes[1].minY && l.nodes[1].maxY < l.nodes[2].minY, "带环：提交 → 主管 → 财务 照样从上往下")
    }
    if let (_, l) = lay("两个互指") {
        eq(l.edges.map(\.reversed), [false, true], "互指：第二条反过来")
        check(abs(l.edges[0].points[0].x - l.edges[1].points[0].x) >= 8, "互指：两条线错开，不叠在一起")
    }
    if let (_, l) = lay("12 个节点的宽图") {
        check(Set(l.nodes.dropFirst().map(\.minY)).count >= 2, "12 个节点的宽图：一层放不下的挪到下一层")
    }
    if let (_, l) = lay("孤立节点") {
        check(l.nodes[3].minY > l.nodes[2].maxY && abs(l.nodes[3].minY - l.nodes[4].minY) < 0.01, "孤立节点：在流程下面单独一行")
    }
    if let (_, l) = lay("横着（短）") {
        eq(l.direction, .right, "横着（短）：照写的横着排")
        check(l.nodes[0].maxX < l.nodes[1].minX && l.nodes[1].maxX < l.nodes[2].minX, "横着：从左往右")
    }
    if let (_, l) = lay("横着放不下") {
        eq(l.direction, .down, "横着放不下：改成竖着")
        check(l.notes.contains { $0.contains("横着放不下") }, "记一句：\(l.notes)")
    }
    if let (_, l) = lay("带分组") {
        eq(l.groups.map(\.title), ["本机", "AI"], "两个分组框")
    }
    if let (_, l) = lay("长标题") {
        check(l.nodes[0].height > l.nodes[1].height + 10 && l.nodes[0].width <= fakeMetrics.maxNodeW, "长标题：折行变高，宽不超过 \(Int(fakeMetrics.maxNodeW))")
    }
    // 宽度小得离谱、没有节点：nil（视图显示 alt / 字）
    check(AIFlowLayout.make(AIViewFlow(nodes: [AIViewFlow.Node(id: "a", title: "a")], edges: []), width: 80, metrics: fakeMetrics) == nil, "宽度不到 120：nil")
    check(AIFlowLayout.make(AIViewFlow(nodes: [], edges: []), width: 348, metrics: fakeMetrics) == nil, "没有节点：nil")
    // 12 个节点排一遍的用时（真字体的「排完画完」在 ViewCardGallery 里量）
    if let s = flowShapes.first(where: { $0.0 == "12 个节点带回边和虚线" }), let f = flowOf(s.1).0 {
        let t0 = Date()
        for _ in 0..<5 { _ = AIFlowLayout.make(f, width: 348, metrics: fakeMetrics) }
        let dt = Date().timeIntervalSince(t0) / 5
        check(dt < 0.1, "12 个节点带回边：排一遍 \(String(format: "%.1f", dt * 1000)) ms（< 100 ms）")
    }
}

section("一次回复最多 1 张画布") {
    let reply = ["两张图：", block(routeView), block(routeView.replacingOccurrences(of: "\"id\":\"route\"", with: "\"id\":\"route2\"")),
                 block(q4View), block(routeView)].joined(separator: "\n")
    let cards = AICardProtocol.split(reply).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
    eq(cards.map(\.id), ["route", "route2", "q4", "route"], "四个块（最后一个是 route 的更新）")
    var seen: [AICard] = []
    var limited: [String] = []
    for c in cards {
        if !seen.contains(where: { $0.id == c.id }) && AICardProtocol.canvasOverLimit(c, earlier: seen) { limited.append(c.id) }
        if !seen.contains(where: { $0.id == c.id }) { seen.append(c) }
    }
    eq(limited, ["route2"], "第二张画布只显示 alt；积木不算；同 id 再报是更新，不算")
    eq(AICardProtocol.maxCanvasesPerReply, 1, "设计：一次最多 1 张")
}

section("【画布自检】隐藏消息") {
    let c = card(routeView)!
    let report = "【画布自检】你发的画布在 348×224pt 的沙盒里跑了一遍，有 1 个问题：\n1. 脚本报错：stations is not defined（第 3 行） —— 看一下变量名和执行顺序\n改好后重新发这张视图卡（完整的 html，id 不变）。这是第 1 / 2 轮，2 轮都不行就不显示这张图。"
    let m = AICardProtocol.canvasFixMessage(card: c, report: report)
    check(m.hasPrefix(report), "报告原样带上（reportText(round:of:)）")
    check(m.contains("视图卡「骑行路线」（id: route）"), "说清是哪张、id")
    check(m.contains("同一个 id") && m.contains("完整 html") && m.contains("不要另写文字版"), "怎么回：同一个 id、完整 html、不写文字版")
    check(!m.contains("status"), "不等回报（不提 status）")
    let r = AICardProtocol.canvasRedrawMessage(card: c, reason: "自己检查了 2 轮还是不对（画出来是空白）。")
    check(r.hasPrefix("【画布自检】重画：视图卡「骑行路线」（id: route）的画布上次没画成（自己检查了 2 轮还是不对（画出来是空白））"), "再画一次：说清哪张、为什么（\(r.prefix(60))）")
    check(r.contains("再画一次") && r.contains("同一个 id"), "用户点了「再画一次」，同一个 id 重发")
    check(!AICardProtocol.canvasRedrawMessage(card: c, reason: nil).contains("（）"), "没写原因：不留空括号")
}

section("视图卡的账本：alt、一次最多 1 张画布") {
    let ledger = AICardLedger()
    let route = card(routeView)!
    var untitled = card(q4View)!
    untitled.title = ""
    let st1 = AICardState(), st2 = AICardState()
    st1.seenVersion = 1
    st2.canvasLimited = true
    let r = ledger.report([(route, st1), (untitled, st2)]) ?? ""
    check(r.contains("route「骑行路线」：看过"), "画布卡照常记看过（\(r)）")
    check(r.contains("q4「已花 86 万，照这个速…」"), "没标题：拿 alt 当名字（\(r)）")
    check(r.contains("一次最多 1 张画布"), "多出来的画布：告诉 Agent 一次最多 1 张")
    st1.canvasNote = "画布没画成"
    eq(ledger.report([(route, st1), (untitled, st2)]), "【卡片状态】route「骑行路线」：看过（画布没画成）。", "画布没画成也记进账本")
}

// MARK: - 4. 流式提取

let streamReply = """
好了：日历加上了，回复草稿也写好了。
```tapkite
{"op":"plan","tasks":[{"id":"cal","title":"加日历"},{"id":"reply","title":"写回复"}]}
```
日历这边：

```tapkite
{"id":"cal","type":"event","title":"日历","event":{"title":"设计分享会","date":"2026-11-26","time":"19:30–21:00"},
 "status":"已加到「个人」日历","actions":[{"title":"在日历打开","do":"open","url":"/System/Applications/Calendar.app"}]}
```

```tapkite
[{"id":"reply","type":"object","title":"回复草稿","rows":[{"title":"Re: 本周设计分享会","sub":"代码块写成 ``` 也没关系"}],
  "actions":[{"title":"发送给 Hanne","do":"agent","style":"primary","say":"把草稿发给 Hanne"}]}]
```
检查一下就能发。
"""
let streamProse = "好了：日历加上了，回复草稿也写好了。\n\n日历这边：\n\n检查一下就能发。"

section("逐字喂：正文里不出现半截块，指令在收尾 ``` 到的那一下各发一次") {
    let chars = Array(streamReply)
    // 收尾 ``` 最后一个字符的位置（这段回答里单独一行的 ``` 都是收尾）
    var closeAt: [Int] = []
    var offset = 0
    for line in streamReply.split(separator: "\n", omittingEmptySubsequences: false) {
        if line == "```" { closeAt.append(offset + line.count - 1) }
        offset += line.count + 1
    }
    eq(closeAt.count, 3, "样例里有 3 个块")
    let s = AICardStream()
    var got: [(step: Int, op: AICardOp)] = []
    var leaks: [String] = []
    var prose = ""
    for n in 1...chars.count {
        let r = s.feed(String(chars[0..<n]))
        prose = r.prose
        for op in r.ops { got.append((n - 1, op)) }
        for bad in ["`", "{", "}", "\"", "tapkite", "op", "id"] where r.prose.contains(bad) { leaks.append("第 \(n) 字：「\(bad)」→ \(r.prose.suffix(20))") }
    }
    eq(leaks.first, nil, "任何时候正文里都没有围栏 / JSON 碎片")
    eq(got.count, 3, "一共 3 条指令")
    eq(got.map(\.step), closeAt, "每条都在收尾 ``` 到的那一下发出")
    if got.count == 3 {
        eq(got[0].op, .plan([(id: "cal", title: "加日历"), (id: "reply", title: "写回复")]), "第 1 条 plan")
        if case .put(let c) = got[1].op { eq(c.event?.weekday, "周四", "第 2 条 event") } else { check(false, "第 2 条应是 put") }
        if case .put(let c) = got[2].op { eq(c.rows.first?.sub, "代码块写成 ``` 也没关系", "第 3 条：字符串里的 ``` 不打断") } else { check(false, "第 3 条应是 put") }
    }
    eq(prose, streamProse, "最后的正文")
    // 再喂同样的、更长的：不重发
    eq(s.feed(streamReply).ops.count, 0, "同样的全文再喂一次：不重发")
    eq(s.feed(streamReply + "\n还有一句").ops.count, 0, "更长的全文：不重发")
    eq(s.finish(streamReply + "\n还有一句").ops.count, 0, "finish：不重发")
}

section("随机分块喂：结果和一次喂完一样") {
    var rng = SystemRandomNumberGenerator()
    let chars = Array(streamReply)
    for _ in 0..<20 {
        let s = AICardStream()
        var n = 0
        var ops: [AICardOp] = []
        var last = ""
        while n < chars.count {
            n = min(chars.count, n + Int.random(in: 1...12, using: &rng))
            let r = s.feed(String(chars[0..<n]))
            ops += r.ops
            last = r.prose
        }
        if ops.count != 3 || last != streamProse { check(false, "分块喂出错：\(ops.count) 条，正文「\(last)」"); return }
    }
    check(true, "20 次随机分块都对")
}

section("末尾半个围栏藏起来；行内代码不藏") {
    let s = AICardStream()
    eq(s.feed("结论。\n`").prose, "结论。", "\"`\"")
    eq(s.feed("结论。\n``").prose, "结论。", "\"``\"")
    eq(s.feed("结论。\n```").prose, "结论。", "\"```\"")
    eq(s.feed("结论。\n```t").prose, "结论。", "\"```t\"")
    eq(s.feed("结论。\n```TA").prose, "结论。", "\"```TA\"（不分大小写）")
    eq(s.feed("结论。\n```tapkite").prose, "结论。", "\"```tapkite\"")
    eq(s.feed("结论。\n```tapkite\n{\"id\":").prose, "结论。", "没收完的块")
    let other = AICardStream()
    eq(other.feed("结论。\n```sw").prose, "结论。\n```sw", "```sw 不可能是 tapkite：照常显示")
    eq(other.feed("运行 `ls`").prose, "运行 `ls`", "行内代码收尾的 ` 不藏")
    eq(other.feed("好了：```t").prose, "好了：", "行尾的 ```t 也藏")
    eq(AICardStream().finish("结论。\n``").prose, "结论。\n``", "finish：末尾的 ` 不再藏")
}

section("卡片在旁边：引出卡片的冒号、不认识的 type") {
    let card = "```tapkite\n{\"id\":\"a\",\"type\":\"list\",\"title\":\"三件事\",\"rows\":[{\"title\":\"一\"}]}\n```"
    eq(AICardProtocol.split("要真正当成两套标准用，还需要补下面三件事：\n\n" + card).prose, "要真正当成两套标准用，还需要补下面三件事。", "卡片前那句以冒号收尾 → 句号")
    eq(AICardProtocol.split("Here are the three things to fix:\n" + card).prose, "Here are the three things to fix.", "英文冒号 → 句点")
    eq(AICardProtocol.split("时间：\n" + card).prose, "时间：", "太短的不是一句话：不动")
    eq(AICardProtocol.split("先看这个：\n" + card + "\n后面还有一句：没有卡片了").prose, "先看这个：\n\n后面还有一句：没有卡片了", "句子中间、后面没卡片的冒号不动")
    eq(AICardProtocol.split("没有卡片的回答，冒号照旧：").prose, "没有卡片的回答，冒号照旧：", "没有卡片：不动")
    let ops = AICardProtocol.parseBlock("{\"id\":\"where\",\"type\":\"table\",\"title\":\"各通道放在哪\",\"rows\":[{\"icon\":\"network\",\"title\":\"日志\",\"sub\":\"本机\"}]}")
    if case .put(let c)? = ops.first { eq(c.type, .object, "type 写成 table、带 rows → 按内容当对象卡"); eq(c.rows.count, 1, "行照收") } else { check(false, "type 不认识但内容认得出：不丢") }
    check(AICardProtocol.parseBlock("{\"id\":\"x\",\"type\":\"whatever\",\"title\":\"空的\"}").allSatisfy(isInvalid), "type 不认识、内容也猜不出 → 还是 invalid")
    do {
        var a = AICard(id: "std", type: .view, title: "新评分标准（10 分）")
        a.view = AIViewSpec.parse(["blocks": [["type": "kv", "items": [["版本", "1"]]]]])
        var b = AICard(id: "team", type: .list, title: "做成两套团队标准")
        b.actions = [AICardAction(title: "照这个改", kind: .agent, style: .primary)]
        let gone = AICardState(); gone.dropped = "不用了"
        eq(AICardLedger.inventory([(a, AICardState()), (b, AICardState()), (AICard(id: "old", type: .object, title: "旧的"), gone)]),
           "【卡片栏】现在摆着 2 张：std「新评分标准（10 分）」（view）、team「做成两套团队标准」（list，等用户拍板）。", "卡片栏清单：摆着的都列，撤回的不列")
        eq(AICardLedger.inventory([]), nil, "没有卡：不带")
        check(AICardProtocol.agentGuide.contains("【卡片栏】") && AICardProtocol.agentGuide.contains("用 drop 撤回"), "说明里讲了【卡片栏】：对一遍，过时的更新或撤回")
    }
    do {
        let ops = AICardProtocol.parseBlock("{\"id\":\"std\",\"type\":\"confirm\",\"title\":\"新评分标准\",\"kv\":{\"权重\":\"3:3:1\"},\"actions\":[{\"title\":\"还要改\",\"do\":\"edit\"}]}")
        if case .put(let c)? = ops.first {
            eq(c.actions.map(\.title), ["确认", "还要改"], "确认卡没有同意的按钮 → TapKite 补一个「确认」放最前面")
            check(c.actions.first?.style == .primary && c.actions.first?.kind == .agent && c.actions.first?.say?.contains("新评分标准") == true, "补的是 primary、交回 Agent、say 带标题")
        } else { check(false, "确认卡能解析") }
        let own = AICardProtocol.parseBlock("{\"id\":\"s\",\"type\":\"confirm\",\"title\":\"发吗\",\"actions\":[{\"title\":\"发送\",\"do\":\"agent\",\"style\":\"primary\",\"say\":\"发\"}]}")
        if case .put(let c)? = own.first { eq(c.actions.map(\.title), ["发送"], "自己带了 primary：不补") }
    }
    do {
        let ops = AICardProtocol.parseBlock("{\"id\":\"fix\",\"type\":\"list\",\"title\":\"要修的三处\",\n \"rows\n\n\":[{\"title\":\"全局锁堵塞\"},{\"title\":\"不重试\"}],\"need\":true}")
        if case .put(let c)? = ops.first { eq(c.rows.count, 2, "键名中间混进了换行（\"rows\\n\\n\"）：照样认得出行") } else { check(false, "键名带换行的卡能解析") }
    }
    do {
        let m = AICardProtocol.repairMessage([(id: "where", reason: "不认识的卡片类型「grid」", raw: "{\"id\":\"where\",\n\"type\":\"grid\"}"), (id: nil, reason: "卡片缺少 id", raw: "{\"type\":\"list\"}")])
        check(m.hasPrefix("【卡片没画出来】") && m.contains("2 个 tapkite 块") && m.contains("id: where，原因：不认识的卡片类型「grid」") && m.contains("2. 原因：卡片缺少 id"), "交回重写的消息：每块写 id、原因、原文开头")
        check(!m.contains("{\"id\":\"where\",\n"), "原文开头压成一行")
        check(AICardProtocol.agentGuide.contains("【卡片没画出来】"), "说明里讲了【卡片没画出来】")
    }
    check(AICardProtocol.agentGuide.contains("【卡片标注】") && AICardProtocol.agentGuide.contains("标注「标题」") && AICardProtocol.agentGuide.contains("没被标注的卡不要动"),
          "说明里讲了卡片标注：「标注「标题」：…」几行 +【卡片标注】给 id，只动被标注的卡")
    check(!AICardProtocol.agentGuide.contains("【引用卡片】"), "说明里不再讲【引用卡片】（换成了卡片标注）")
    check(AICardProtocol.agentGuide.contains("旁边单独的一栏") && AICardProtocol.agentGuide.contains("不要用冒号引出卡片"), "说明里讲了卡片在旁边、不用冒号引出")
}

section("其它代码块原样留在正文里") {
    let text = """
    看一下这段：
    ```swift
    let fence = "```"
    print(fence)
    ```
    然后是卡片：
    ```tapkite
    {"id":"snip","type":"draft","title":"代码片段","tones":[{"name":"原样","text":"let fence = \\"```\\""}]}
    ```
    结束。
    """
    let (prose, ops) = AICardProtocol.split(text)
    eq(prose, "看一下这段：\n```swift\nlet fence = \"```\"\nprint(fence)\n```\n然后是卡片。\n\n结束。", "swift 代码块一字不差（卡片前那句的冒号换成句号）")
    eq(ops.count, 1, "只有 1 张卡")
    if case .put(let c)? = ops.first { eq(c.tones.first?.text, "let fence = \"```\"", "JSON 字符串里的 ``` 照收") }

    let nested = """
    格式是这样的：
    ````markdown
    ```tapkite
    {"id":"demo","type":"object","title":"示例"}
    ```
    ````
    就这样。
    """
    let n = AICardProtocol.split(nested)
    eq(n.ops.count, 0, "````markdown 里的 ```tapkite 不算卡片")
    eq(n.prose, nested, "正文原样")

    let inCode = "```text\n```tapkite\n{\"id\":\"x\",\"type\":\"object\"}\n```\n后面"
    eq(AICardProtocol.split(inCode).ops.count, 0, "```text 里的 ```tapkite 不算（那行不能收尾）")
    eq(AICardProtocol.split("```TapKite  \n{\"op\":\"drop\",\"id\":\"x\"}\n```").ops, [.drop(id: "x", why: nil)], "```TapKite 加尾随空格也认")
    eq(AICardProtocol.split("```tapkite-card\n{}\n```").ops.count, 0, "```tapkite-card 不是")
    eq(AICardProtocol.split("用 ```code``` 这样写").prose, "用 ```code``` 这样写", "一行里成对的 ``` 是行内代码")
}

section("Agent 写得不规整时") {
    // ```tapkite 写在一行末尾
    let a = AICardProtocol.split("好了：```tapkite\n{\"op\":\"drop\",\"id\":\"cal\"}\n```\n后面的话")
    eq(a.ops, [.drop(id: "cal", why: nil)], "行尾的 ```tapkite")
    eq(a.prose, "好了：\n\n后面的话", "前半行留在正文")
    // 收尾的 ``` 紧跟在 JSON 后面
    let b = AICardStream()
    let glued = "```tapkite\n{\"op\":\"drop\",\"id\":\"cal\"}```"
    eq(b.feed(glued).ops, [.drop(id: "cal", why: nil)], "「}```」也算收尾")
    eq(b.feed(glued + "\n后面的话").prose, "后面的话", "后面的话照常显示")
    // 忘了写收尾：流式时藏着，finish 时照样解析
    let c = AICardStream()
    let open = "做完了。\n```tapkite\n{\"op\":\"drop\",\"id\":\"cal\"}\n"
    eq(c.feed(open).ops.count, 0, "没收尾：先不发")
    eq(c.feed(open).prose, "做完了。", "也不显示")
    let f = c.finish(open + "``")
    eq(f.ops, [.drop(id: "cal", why: nil)], "finish：末尾没收完的块照样解析（去掉半截 ``）")
    eq(f.prose, "做完了。", "finish 的正文")
    // 块写在最前面、连着两个块
    let d = AICardProtocol.split("```tapkite\n{\"op\":\"drop\",\"id\":\"a\"}\n```\n\n\n```tapkite\n{\"op\":\"drop\",\"id\":\"b\"}\n```\n\n\n结论在后面。\n")
    eq(d.ops.count, 2, "连着两个块")
    eq(d.prose, "结论在后面。", "开头的空行收掉")
    eq(AICardProtocol.split("第一段\n\n第二段\n").prose, "第一段\n\n第二段\n", "没有块：正文原样")
    eq(AICardProtocol.split("一\r\n```tapkite\r\n{\"op\":\"drop\",\"id\":\"crlf\"}\r\n```\r\n二").ops, [.drop(id: "crlf", why: nil)], "\\r\\n 换行")
}

section("插话后从头累计：当新的一段") {
    let s = AICardStream()
    let first = "先看日历。\n```tapkite\n{\"op\":\"drop\",\"id\":\"a\"}\n```\n"
    eq(s.feed(first).ops, [.drop(id: "a", why: nil)], "第一段的块")
    eq(s.feed(first).ops.count, 0, "同样的不重发")
    // 插话：这一段从头累计，新文本不以旧文本开头
    let second = "好，只看陆家嘴附近的。\n```tapkite\n{\"op\":\"drop\",\"id\":\"b\"}\n```"
    eq(s.feed("好，").ops.count, 0, "新的一段开头")
    eq(s.feed(second).ops, [.drop(id: "b", why: nil)], "新一段里的块照发")
    eq(s.feed(second + "\n```tapkite\n{\"op\":\"drop\",\"id\":\"c\"}\n```").ops, [.drop(id: "c", why: nil)], "接着来的块")
    eq(s.feed("好").prose, "好", "变短了：新的一段")
    // 和旧文本完全一样的一段重新来过：也算新的一段，再发一次（Agent 按 id 报，重复的 put 只是原地更新）
    s.reset()
    eq(s.feed(first).ops.count, 1, "reset 后从头数")
    // 后面接组合符号：按字符比会误判成新的一段
    let e = AICardStream()
    let base = "```tapkite\n{\"op\":\"drop\",\"id\":\"a\"}\n```\nCafe"
    eq(e.feed(base).ops.count, 1, "先发一次")
    eq(e.feed(base + "\u{301}").ops.count, 0, "接上组合重音（e → é）：不重发")
    eq(e.feed(base + "\u{301} 👨").ops.count, 0, "接上 emoji")
    eq(e.feed(base + "\u{301} 👨\u{200D}👩").ops.count, 0, "接上 emoji 连接符：不重发")
}

// MARK: - 5. 隐藏消息

let replyCard = card("""
{"id":"reply","type":"object","title":"回复草稿","rows":[{"title":"Re: 本周设计分享会","sub":"给 Hanne"}],
 "actions":[{"title":"发送给 Hanne","do":"agent","style":"primary","say":"把草稿「Re: 本周设计分享会」发给 Hanne。"},{"title":"在 Mail 打开","do":"open","url":"message://"}]}
""")!
let meetCard = card("""
{"id":"meet","type":"choice","title":"挑一个时间","options":[
 {"title":"周四 11/27 15:00–15:30","recommended":true,"preview":{"邀请":"聊聊设计工具 · 30 分钟","给":"Hanne"},
  "actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary","say":"给 Hanne 发周四 11/27 15:00–15:30 的邀请"},{"title":"只加到我的日历","do":"local"}]},
 {"title":"周五 11/28 10:00–10:30","preview":{"邀请":"聊聊设计工具 · 30 分钟","时间":"周五 10:00"},"actions":[{"title":"发邀请给 Hanne","do":"agent","style":"primary"}]}]}
""")!
let inboxCard = card("""
{"id":"inbox","type":"list","title":"今天要回的 3 封","rows":[
 {"title":"Hanne · 本周设计分享会","sub":"建议：回复「会准时到」","actions":[{"title":"回复","do":"agent"}]},
 {"title":"Leo · 下周评审时间","sub":"建议：约周二上午","actions":[{"title":"约时间","do":"agent"}]}],
 "actions":[{"title":"都按建议来","do":"agent","style":"primary","say":"3 封都按建议起草"}]}
""")!
let miaCard = card(#"{"id":"send-mia","type":"confirm","title":"要发出去了，确认一下","kv":{"收件人":"Mia","主题":"City Cycling Guide"},"actions":[{"title":"发送给 Mia","do":"allow","style":"primary"},{"title":"不用了","do":"deny","style":"tertiary"}]}"#)!

section("单个按钮的隐藏消息") {
    eq(AICardProtocol.actionMessage(card: replyCard, key: "a0", action: replyCard.actions[0]),
       "【卡片操作】用户在卡片「回复草稿」（id: reply）上点了「发送给 Hanne」：把草稿「Re: 本周设计分享会」发给 Hanne。请照做，做完用 status 报告 reply 的结果（一句话）。",
       "设计稿里的格式（say 末尾的句号不重复）")
    let pick = AICardProtocol.actionMessage(card: meetCard, key: "o0:0", action: meetCard.options[0].actions[0])
    check(pick.contains("选了「周四 11/27 15:00–15:30」，点了「发邀请给 Hanne」：给 Hanne 发"), "选项卡带上选的是哪个：\(pick)")
    check(pick.hasSuffix("做完用 status 报告 meet 的结果（一句话）。"), "回报 meet")
    let noSay = AICardProtocol.actionMessage(card: meetCard, key: "o1:0", action: meetCard.options[1].actions[0])
    check(noSay.contains("（卡片上写的：邀请 聊聊设计工具 · 30 分钟；时间 周五 10:00）"), "没写 say：带上选项的预览：\(noSay)")
    let row = AICardProtocol.actionMessage(card: inboxCard, key: "r1:0", action: inboxCard.rows[1].actions[0])
    check(row.contains("「Leo · 下周评审时间」这一行点了「约时间」（卡片上写的：建议：约周二上午）"), "行内按钮带上是哪一行：\(row)")
    check(row.contains("用 status 报告 inbox#r1:0"), "行内按钮回报 id 带上 key")
    let allow = AICardProtocol.actionMessage(card: miaCard, key: "a0", action: miaCard.actions[0])
    check(allow.contains("点了「发送给 Mia」（卡片上写的：收件人 Mia；主题 City Cycling Guide）") && allow.contains("请照做"), "确认卡允许：\(allow)")
    let deny = AICardProtocol.actionMessage(card: miaCard, key: "a1", action: miaCard.actions[1])
    check(deny.contains("不要做这件事") && !deny.contains("请照做"), "确认卡不用了：\(deny)")
    let extra = AICardProtocol.actionMessage(card: replyCard, key: "a0", action: replyCard.actions[0], extra: "用「正式」那版。")
    check(extra.contains("补充：用「正式」那版。请照做"), "extra：\(extra)")
    let local = AICardProtocol.actionMessage(card: meetCard, key: "o0:1", action: meetCard.options[0].actions[1])
    check(local.contains("不用你做什么"), "local：只告诉一声")
    eq(AICardProtocol.splitStatusTarget("inbox#r1:0").cardId, "inbox", "拆回报 id：卡片")
    eq(AICardProtocol.splitStatusTarget("inbox#r1:0").key, "r1:0", "拆回报 id：key")
    eq(AICardProtocol.splitStatusTarget("reply").key, nil, "没带 key")
    eq(AICardProtocol.statusTarget(cardId: "meet", key: "o0:0"), "meet", "选项按钮用卡片 id")
}

section("一起拍板的几件合成一条") {
    let msg = AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0]),
                                           (meetCard, "o0:0", meetCard.options[0].actions[0]),
                                           (inboxCard, "r1:0", inboxCard.rows[1].actions[0])])
    check(msg.hasPrefix("【卡片操作】用户一起拍板了 3 件：\n1. 「回复草稿」（id: reply）点了「发送给 Hanne」：把草稿"), "开头：\(msg)")
    check(msg.contains("\n2. 「挑一个时间」（id: meet）选了「周四 11/27 15:00–15:30」，点了「发邀请给 Hanne」"), "第 2 件")
    check(msg.contains("\n3. 「今天要回的 3 封」（id: inbox#r1:0）「Leo · 下周评审时间」这一行点了「约时间」"), "第 3 件用回报 id")
    check(msg.hasSuffix("每做完一件就用 status 报告对应 id 的结果（一句话），不用等全部做完；已经做过的不要重做。"), "结尾")
    eq(AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0])]),
       AICardProtocol.actionMessage(card: replyCard, key: "a0", action: replyCard.actions[0]), "只有一件 = 单条")
    let mixed = AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0]), (miaCard, "a1", miaCard.actions[1])])
    check(mixed.contains("（不同意，不要做）"), "里面有「不用了」的标出来")
    // 草稿换过语气：每件可以带补充的话
    let toned = AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0]), (meetCard, "o0:0", meetCard.options[0].actions[0])],
                                            extras: ["用的是「正式」那一版。", nil])
    check(toned.contains("\n1. 「回复草稿」（id: reply）点了「发送给 Hanne」：把草稿「Re: 本周设计分享会」发给 Hanne（补充：用的是「正式」那一版）"), "批量里带补充：\(toned)")
    let tl = toned.components(separatedBy: "\n")
    check(tl.count == 4 && tl[2].hasPrefix("2. 「挑一个时间」") && !tl[2].contains("补充"), "没补充的不带：\(tl.count > 2 ? tl[2] : toned)")
    eq(AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0])], extras: ["用「正式」那版。"]),
       AICardProtocol.actionMessage(card: replyCard, key: "a0", action: replyCard.actions[0], extra: "用「正式」那版。"), "一件带补充 = 单条带 extra")
    eq(AICardProtocol.batchMessage([(replyCard, "a0", replyCard.actions[0])], extras: ["  "]),
       AICardProtocol.actionMessage(card: replyCard, key: "a0", action: replyCard.actions[0]), "空白的补充不算")
}

section("没回报 / 没成功：自动重试问的那句") {
    eq(AICardProtocol.retryMessage([(miaCard, "a0", miaCard.actions[0])]),
       "【卡片操作】「要发出去了，确认一下」（id: send-mia，点的是「发送给 Mia」）做了吗？没做就做；做了就只回报 status。还在做（放到后台了、要等一阵）就回报 progress。回报要写在 tapkite 块里，只在文字里说不算。",
       "一件：问做了吗（带回报 id 和点的是哪个）")
    let row = AICardProtocol.retryMessage([(inboxCard, "r1:0", inboxCard.rows[1].actions[0])])
    check(row.contains("（id: inbox#r1:0，点的是「约时间」）做了吗？"), "行内按钮：回报 id 带上 key：\(row)")
    let two = AICardProtocol.retryMessage([(replyCard, "a0", replyCard.actions[0]), (meetCard, "o0:0", meetCard.options[0].actions[0])])
    eq(two, "【卡片操作】这几件做了吗？没做就做；做了就只回报 status（每件一个）：\n1. 「回复草稿」（id: reply，点的是「发送给 Hanne」）\n2. 「挑一个时间」（id: meet，点的是「发邀请给 Hanne」）\n还在做（放到后台了、要等一阵）就回报 progress。回报要写在 tapkite 块里，只在文字里说不算。",
       "几件同时到点：合成一条，每件一行")
    let noTitle = AICardProtocol.retryMessage([(card(#"{"id":"x","type":"object","title":"","actions":[{"title":"办","do":"agent","style":"primary"}]}"#)!, "a0",
                                                AICardAction(title: "办", kind: .agent))])
    eq(noTitle, "【卡片操作】（id: x，点的是「办」）做了吗？没做就做；做了就只回报 status。还在做（放到后台了、要等一阵）就回报 progress。回报要写在 tapkite 块里，只在文字里说不算。", "没标题：只写 id")
    check(!AICardProtocol.retryMessage([(replyCard, "a0", replyCard.actions[0])]).contains("请照做"), "重试不是再下一次命令：先问做了没有")
    check(AICardProtocol.agentGuide.contains("做了吗？") && AICardProtocol.agentGuide.contains("做过的不要再做，只回报 status"), "说明里讲了「做了吗？」怎么回")
}

// MARK: - 6. 账本

section("账本只报变了的") {
    let ledger = AICardLedger()
    let calCard = card(#"{"id":"cal","type":"event","title":"日历","event":{"title":"设计分享会"}}"#)!
    let cal = AICardState(), reply = AICardState(), meet = AICardState()
    cal.seenVersion = 1
    meet.seenVersion = 1
    meet.picked = (0, 0)
    meet.done = ["o0:0"]
    func cards() -> [(AICard, AICardState)] { [(calCard, cal), (replyCard, reply), (meetCard, meet)] }

    let r1 = ledger.report(cards())
    eq(r1, "【卡片状态】cal「日历」：看过；reply「回复草稿」：没看过；meet「挑一个时间」：选了「周四 11/27 15:00–15:30」→「发邀请给 Hanne」。", "第一次：全报")
    eq(ledger.report(cards()), nil, "没变化 → nil")

    reply.seenVersion = 1
    eq(ledger.report(cards()), "【卡片状态】reply「回复草稿」：看过。", "只报看过的那张")

    cal.version = 2
    eq(ledger.report(cards()), "【卡片状态】cal「日历」：看过 v1，v2 还没看。", "更新了还没看")
    cal.seenVersion = 2
    eq(ledger.report(cards()), "【卡片状态】cal「日历」：看过 v2。", "看过新版")

    reply.busy = ["a0"]
    eq(ledger.report(cards()), "【卡片状态】reply「回复草稿」：点了「发送给 Hanne」，在办。", "在办")
    reply.busy = []
    reply.failed = "邮件服务器拒收"
    eq(ledger.report(cards()), "【卡片状态】reply「回复草稿」：点了按钮，没成功（邮件服务器拒收）。", "没成功（AICardState 没记失败的是哪个按钮）")
    reply.failed = nil
    reply.done = ["a0"]
    reply.usedLine = "已发送"
    eq(ledger.report(cards()), "【卡片状态】reply「回复草稿」：点了「发送给 Hanne」（已发送）。", "办完")

    meet.stale = true
    eq(ledger.report(cards()), "【卡片状态】meet「挑一个时间」：已过时（当时选了「周四 11/27 15:00–15:30」）。", "已过时")
    cal.dropped = "组织者取消了周会"
    eq(ledger.report(cards()), "【卡片状态】cal「日历」：撤回了。", "撤回了")
    eq(ledger.report(cards()), nil, "再问一次没变化")

    ledger.reset()
    check(ledger.report(cards())?.contains("reply「回复草稿」") == true, "reset 后从头报")

    let local = AICardState()
    local.picked = (0, 1)
    local.done = ["o0:1"]
    eq(AICardLedger.describe(meetCard, local), "选了「周四 11/27 15:00–15:30」→「只加到我的日历」", "同一个选项点的不同按钮要分清")
    let one = AICardState()
    one.picked = (1, 0)
    eq(AICardLedger.describe(meetCard, one), "选了「周五 11/28 10:00–10:30」", "选项只有一个按钮：不重复写")

    // 忽略：不拍板、关掉 —— 下一轮告诉 Agent，别再催
    let ig = AICardState()
    ig.seenVersion = 1
    ig.ignored = true
    ig.usedLine = "忽略了"
    let l2 = AICardLedger()
    eq(l2.report([(meetCard, ig)]), "【卡片状态】meet「挑一个时间」：用户点了忽略（没拍板，这张关掉了；别再催，要做什么等用户说）。", "点了忽略")
    // 图片：一个路径 / 几个路径 / 带说明的对象；最多 4 张；只写了 images 也认得出是卡片
    eq(card(#"{"id":"p","type":"object","title":"图","image":"/tmp/a.png"}"#)?.images, [AICardImage(src: "/tmp/a.png")], "image 写一个路径")
    eq(card(#"{"id":"p","title":"图","images":["~/a.png",{"src":"/b.png","caption":"说明"},{"path":"/c.png","alt":"x"},"/d.png","/e.png"]}"#)?.images,
       [AICardImage(src: "~/a.png"), AICardImage(src: "/b.png", caption: "说明"), AICardImage(src: "/c.png", caption: "x"), AICardImage(src: "/d.png")], "images 混写，最多 4 张")
    check(AICardProtocol.agentGuide.contains("images"), "说明里讲了 images")
    // 关掉结果卡：不在卡片栏里了，也不进【卡片栏】清单
    let closedCal = card(#"{"id":"cal2","type":"event","title":"日历","event":{"title":"设计分享会"}}"#)!
    let cl = AICardState()
    cl.seenVersion = 1
    cl.ignored = true
    check(AICardLedger.describe(closedCal, cl).hasPrefix("用户关掉了这张卡"), "结果卡关掉了：账本里写「用户关掉了这张卡」（\(AICardLedger.describe(closedCal, cl))）")
    check(AICardLedger.inventory([(closedCal, cl)])?.contains("cal2") != true, "关掉了的结果卡不在【卡片栏】清单里")
    check(AICardProtocol.agentGuide.contains("忽略了"), "说明里讲了【卡片状态】会有「忽略了」")
}

section("决策卡上能按的都按完了") {
    // 「要你动手」：一行没按钮、一行的按钮交回 Agent；打开 / 复制不算能拍板的
    let todo = card(#"{"id":"todo","type":"list","title":"还没做","need":true,"rows":[{"title":"一条路径未覆盖"},{"title":"页面里的「要你定的」","actions":[{"title":"整理","do":"agent","say":"整理"},{"title":"打开","do":"open","url":"https://example.com"}]}]}"#)!
    eq(todo.decisionKeys, ["r1:0"], "能拍板的按钮：只有交回 Agent 的那个（打开不算）")
    let st = AICardState()
    check(!st.nothingLeft(on: todo), "还没按：不算")
    st.busy = ["r1:0"]
    check(!st.nothingLeft(on: todo), "在办：不算")
    st.busy = []
    st.done = ["r1:0"]
    check(st.nothingLeft(on: todo), "都做完了：没东西可按了，算拍过板")
    let empty = card(#"{"id":"e","type":"object","title":"要你动手","need":true,"rows":[{"title":"手测一下"}]}"#)!
    check(empty.decisionKeys.isEmpty && !AICardState().nothingLeft(on: empty), "一个能拍板的按钮都没有：不算（留着，能点「忽略」）")
    let rows2 = card(#"{"id":"r2","type":"list","title":"两件","need":true,"rows":[{"title":"a","actions":[{"title":"办 a","do":"agent"}]},{"title":"b","actions":[{"title":"办 b","do":"local"}]}]}"#)!
    let s2 = AICardState()
    s2.done = ["r0:0"]
    check(!s2.nothingLeft(on: rows2), "还有一件没按：不算")
    s2.done = ["r0:0", "r1:0"]
    check(s2.nothingLeft(on: rows2), "两件都按完了：算")
    check(meetCard.decisionKeys.count == meetCard.options.reduce(0) { $0 + $1.actions.filter { $0.kind == .agent || $0.kind == .local }.count }, "选项卡：每个选项里交回 / 本地的按钮都算")
}

// MARK: - 7. 给 Agent 的说明

section("agentGuide") {
    let g = AICardProtocol.agentGuide
    let cjk = g.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
    print("  · 共 \(g.count) 字符，其中汉字 \(cjk) 个")
    check((1000...2600).contains(cjk) && g.count < 5800, "篇幅：汉字 \(cjk)、总 \(g.count) 字符（例子是 JSON）")
    for k in ["```tapkite", "\"op\":\"drop\"", "\"op\":\"plan\"", "\"op\":\"status\"", "replaces", "need", "recommended",
              "【卡片状态】", "【卡片操作】", "agent", "open", "copy", "insert", "local", "primary", "confirm", "不要等全部做完", "要不要我",
              "每个选项带一个", "先别发", "不要写成文字里的编号列表"] {
        check(g.contains(k), "说明里有「\(k)」")
    }
    // 说明里的例子本身要能解析
    let (prose, ops) = AICardProtocol.split(g)
    let cards = ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
    eq(ops.filter(isInvalid).count, 0, "例子里没有解析失败的")
    eq(cards.map(\.type), [.choice, .confirm, .event], "三个例子：选项、确认、事件")
    eq(cards.map(\.isDecision), [true, true, false], "决策卡、决策卡、结果卡")
    eq(cards.first?.options.first?.recommended, true, "选项卡第一个是推荐的")
    eq(cards.last?.event?.weekday, "周四", "事件例子 date → 周四")
    check(!prose.contains("\"type\":"), "卡片例子都在块里")
    // 写在正文里的 drop / plan / status 例子也要能解析
    var inline = 0
    var rest = g[...]
    while let r = rest.range(of: #"\{"op":"[a-z]+"(?:[^{}]|\{[^{}]*\})*\}"#, options: .regularExpression) {
        let ops = AICardProtocol.parseBlock(String(rest[r]))
        check(!ops.isEmpty && ops.allSatisfy { !isInvalid($0) }, "内联例子能解析：\(rest[r])")
        inline += 1
        rest = rest[r.upperBound...]
    }
    eq(inline, 6, "drop / resolve / close / plan / status / progress 六个内联例子")
    eq(AICardProtocol.parseBlock("{\"op\":\"progress\",\"id\":\"rel\",\"line\":\"发布中，约 5 分钟\"}"), [.progress(id: "rel", line: "发布中，约 5 分钟")], "progress：还在做")
    eq(AICardProtocol.parseBlock("{\"op\":\"status\",\"id\":\"rel\",\"state\":\"in_progress\",\"line\":\"发布中\"}"), [.progress(id: "rel", line: "发布中")], "status 里写 in_progress：算进度")
    check(g.contains("\"op\":\"progress\"") && g.contains("只在文字里说"), "说明里讲了 progress、回报得写成指令")
    check(AICardProtocol.retryMessage([(AICard(id: "rel", type: .confirm, title: "发布"), "a0", AICardAction(title: "发", kind: .agent))]).contains("就回报 progress"), "「做了吗」里说了还在做就回 progress")
    eq(AICardProtocol.parseBlock("{\"op\":\"close\",\"id\":\"deploy\",\"line\":\"已上线\"}"), [.close(id: "deploy", line: "已上线")], "close：这件事结束了")
    do {
        let c = AICard(id: "deploy", type: .object, title: "发布进度"); let st = AICardState(); st.ended = true; st.usedLine = "已上线"
        eq(AICardLedger.inventory([(c, st)]), nil, "结束了的不在【卡片栏】清单里")
        eq(AICardLedger.describe(c, st), "已结束（收起来了）", "账本：已结束")
        let back = AICardState(); AICardStateRecord(st).apply(to: back)
        check(back.ended, "已结束记进记录、重新打开还在")
    }
    eq(AICardProtocol.parseBlock("{\"op\":\"resolve\",\"id\":\"meet\",\"pick\":2,\"line\":\"对话里定的：周五\"}"), [.resolve(id: "meet", pick: "2", line: "对话里定的：周五")], "resolve：对话里定的记到卡上")
    check(AICardProtocol.parseBlock("{\"op\":\"resolve\"}").allSatisfy(isInvalid), "resolve 缺 id → invalid")
    check(g.contains("卡片是存档"), "说明里讲了卡片是存档")
    check(g.contains("view 图"), "type 列表里有 view")
}

section("视图卡的说明（并在卡片说明后面）") {
    let v = AIViewSpec.agentGuide
    let all = AICardProtocol.agentGuide + "\n\n" + v
    let cjk = all.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
    print("  · 合起来 \(all.count) 字符，其中汉字 \(cjk) 个（视图卡 \(v.count) 字符）")
    // 关系图那次整段重写时定的上限：原来 1486（按源码算，每行前面 4 个空格），重写后不超过 1650
    let lines = v.split(separator: "\n", omittingEmptySubsequences: false).count
    // 合起来的上限：加 gist 那一行（清单里每张卡的一句话）时从 7300 放到 7360，视图卡那一段的上限不动
    check(v.count + lines * 4 <= 1650 && all.count < 7360, "篇幅：视图卡 \(v.count) 字符（按源码算 \(v.count + lines * 4) ≤ 1650）、合起来 \(all.count) 字符")
    for k in ["\"type\":\"view\"", "\"kind\":\"canvas\"", "blocks", "stats", "line", "bar", "table", "timeline", "kv", "map", "bridge",
              "tapkite.act(\"save\")", "alt", "一次回复最多 1 张", "【画布自检】", "同一个 id", "完整 html", "不要另写文字版", "能画就画", "320",
              "\"flow\"", "≤12 个节点", "group", "\"dir\":\"right\"", "谁调用谁", "由哪几部分组成", "分叉", "拆成总览和细节两张", "环套环"] {
        check(v.contains(k), "视图卡说明里有「\(k)」")
    }
    // 画布的例子里不再有流程图（流程、结构交给关系图）
    check(!v.contains("流程图"), "画布那句不再拿流程图举例")
    // 说明里的关系图例子本身能解析、能排出来
    if let r = v.range(of: #"\{"flow":.*?\]\]\}\}"#, options: .regularExpression) {
        let (f, issues) = flowOf("{\"blocks\":[" + String(v[r]) + "]}")
        eq(f?.nodes.map(\.title), ["按住说话", "判断意图", "交给 AI"], "说明里的关系图例子：三个节点")
        eq(f?.edges.last?.label, "不是指令", "说明里的关系图例子：带标注的线")
        eq(issues, [], "说明里的关系图例子：没有要记的问题")
        check(f.flatMap { AIFlowLayout.make($0, width: 348, metrics: fakeMetrics) }.map { layoutProblems(f!, $0, width: 348).isEmpty } == true, "说明里的关系图例子：排得出来、没问题")
    } else { check(false, "说明里找到关系图的例子") }
    check(AICardProtocol.agentGuide.contains("流程或结构") && AICardProtocol.agentGuide.contains("view 图（图表、流程、结构"), "卡片总则里「什么时候用」和 type 列表也提到流程、结构")
}

section("清单里那一句（gist）：Agent 写的优先，没写从卡片上取") {
    let g = card(#"{"id":"guests","type":"list","title":"嘉宾名单核对","gist":"外地 8 位：6 位确认，2 位没回","rows":[{"title":"林夏","sub":"确认"},{"title":"唐一苇","sub":"没回"}]}"#)
    eq(g?.gist, "外地 8 位：6 位确认，2 位没回", "gist 原样读进来")
    eq(g?.gistLine, "外地 8 位：6 位确认，2 位没回", "写了就用写的")
    eq(card(#"{"id":"a","type":"object","title":"预算","summary":"照这个速度会超 4%"}"#)?.gist, "照这个速度会超 4%", "写成 summary 也认")
    eq(card(#"{"id":"a","type":"object","title":"预算","gist":"   "}"#)?.gistLine, "", "只有空白：当没写；别的也没有时是空的，那一行只写标题")

    // 没写 gist：按 状态行 → 大数字 → 日程 → 小字 → 各行 → 选项 → 键值 → 正文 → 草稿 → 图的说明 取
    eq(card(#"{"id":"cal","type":"event","title":"日历","note":"刚刚添加","event":{"title":"设计分享会","month":"11月","day":"26","weekday":"周三","time":"19:30–21:00","place":"南山 LandMark Coffee"},"status":"已加到「个人」日历"}"#)?.gistLine, "已加到「个人」日历", "有状态行：用状态行")
    eq(card(#"{"id":"cal","type":"event","title":"日历","note":"刚刚添加","event":{"title":"设计分享会","month":"11月","day":"26","weekday":"周三","time":"19:30–21:00","place":"南山 LandMark Coffee"}}"#)?.gistLine, "11月26日 周三 19:30–21:00 · 南山 LandMark Coffee", "日程：日期时间 · 地点")
    eq(card(#"{"id":"over","type":"metric","title":"超预算","note":"Q4 预算","big":3,"unit":"项","delta":"+14%","sub":"合计多花 ¥6.2 万"}"#)?.gistLine, "3项 · +14% · 合计多花 ¥6.2 万", "数字卡：大数字 · 变化 · 说明")
    eq(card(#"{"id":"reply","type":"object","title":"回复草稿","note":"已存进 Mail 草稿箱","rows":[{"title":"Re: 分享会"}]}"#)?.gistLine, "已存进 Mail 草稿箱", "小字排在各行前面")
    eq(card(#"{"id":"inbox","type":"list","title":"今天要回的","rows":[{"title":"Hanne：分享会场地","sub":"今天 18:00 前"},{"title":"Mia：报销"},{"title":"IT：换电脑"}]}"#)?.gistLine, "Hanne：分享会场地 等 3 项", "几行：第一行 等 N 项")
    eq(card(#"{"id":"inbox","type":"list","title":"今天要回的","rows":[{"title":"Hanne：分享会场地","sub":"今天 18:00 前"}]}"#)?.gistLine, "Hanne：分享会场地 · 今天 18:00 前", "只有一行：标题 · 小字")
    eq(card(#"{"id":"meet","type":"choice","title":"挑一个时间","options":[{"title":"周四 15:00","actions":[{"title":"约这个","do":"agent","style":"primary"}]},{"title":"周五 10:00","actions":[{"title":"约这个","do":"agent","style":"primary"}]}]}"#)?.gistLine, "2 个选项：周四 15:00、周五 10:00", "选项卡：几个选项、各叫什么")
    eq(card(#"{"id":"send","type":"confirm","title":"确认一下","kv":{"收件人":"Mia","主题":"报销单","附件":"1 个"},"body":"正文不用看","actions":[{"title":"发送","do":"agent","style":"primary"}]}"#)?.gistLine, "收件人 Mia · 主题 报销单", "确认卡：前两条键值")
    eq(card(#"{"id":"send","type":"confirm","title":"确认一下","body":"Mia 你好，\n报销单已经填好了。附件是发票。","actions":[{"title":"发送","do":"agent","style":"primary"}]}"#)?.gistLine, "Mia 你好， 报销单已经填好了。", "正文：到第一个句号，换行并成空格")
    eq(card(#"{"id":"d","type":"draft","title":"回复 Hanne","tones":[{"name":"正式","text":"收到，我会准时到。需要我带电脑吗？"}]}"#)?.gistLine, "收到，我会准时到。", "草稿：第一句")
    eq(card(#"{"id":"q4","type":"view","title":"Q4 花钱节奏","alt":"已花 86 万，照这个速度 12/16 花完预算","blocks":[{"type":"stat","items":[{"label":"已花","value":"86 万"}]}]}"#)?.gistLine, "已花 86 万，照这个速度 12/16 花完预算", "视图卡：alt")

    // 一句话变了也算更新（清单里要标「有新版」），并且列在「改了啥」里
    var a = AICard(id: "g", type: .object, title: "嘉宾名单核对"); a.gist = "6 位确认，2 位没回"
    var b = a; b.gist = "7 位确认，1 位没回"
    check(a != b, "只改了一句话：也是改了")
    let ch = b.changes(from: a)
    eq(ch.map(\.key), ["一句话"], "改了啥：只有「一句话」一行")
    eq(ch.first?.new, "7 位确认，1 位没回", "新的那一句")
    check(AICardProtocol.agentGuide.contains("- gist：") && AICardProtocol.agentGuide.contains("每张卡都写"), "说明里教了 gist")
}

section("卡片夹：三栏怎么分（AgentFolderSort）") {
    typealias Item = AgentFolderSort.Item
    typealias Task = AgentFolderSort.Task
    func mk(_ json: String) -> AICard { card(json)! }
    let guests = mk(#"{"id":"guests","type":"list","title":"嘉宾名单核对","gist":"外地 8 位：6 位确认，2 位没回","rows":[{"title":"林夏","sub":"确认"}]}"#)
    let budget = mk(#"{"id":"budget","type":"metric","title":"预算","big":"+4%","sub":"照这个速度会超"}"#)
    let time = mk(#"{"id":"time","type":"choice","title":"定发布时间","options":[{"title":"10:00","actions":[{"title":"定 10:00","do":"agent","style":"primary"}]},{"title":"14:00","actions":[{"title":"定 14:00","do":"agent","style":"primary"}]}]}"#)
    let host = mk(#"{"id":"host","type":"choice","title":"选主持人","options":[{"title":"林夏","actions":[{"title":"选她","do":"agent","style":"primary","done":"选了林夏"}]}]}"#)
    let car = mk(#"{"id":"car","type":"object","title":"嘉宾交通安排","gist":"2 辆商务车"}"#)
    let flow = mk(#"{"id":"flow","type":"view","title":"当天流程（旧版）","alt":"按 10:00 排","blocks":[{"type":"stat","items":[{"label":"点","value":"9"}]}]}"#)
    let place = mk(#"{"id":"place","type":"object","title":"备选场地","gist":"云栖厅，150 人"}"#)
    let perm = mk(#"{"id":"perm","type":"confirm","title":"要运行一条命令","kv":{"命令":"ls"},"actions":[{"title":"允许一次","do":"agent","style":"primary"}]}"#)

    // 一张卡待在哪
    let fresh = AICardState()
    eq(AgentFolderSort.place(guests, fresh, used: false), .now, "结果卡：现状")
    eq(AgentFolderSort.place(time, fresh, used: false), .waiting, "没拍的决策卡：现状 · 等你拍板")
    eq(AgentFolderSort.place(time, fresh, used: true), .decided, "拍过板的：已完成 · 你拍板的")
    eq(AgentFolderSort.place(guests, fresh, used: false, permission: true), .waiting, "权限确认：等你拍板")
    let ended = AICardState(); ended.ended = true
    eq(AgentFolderSort.place(car, ended, used: false), .finished, "Agent 标了结束：已完成 · 办完的")
    let ignored = AICardState(); ignored.ignored = true
    eq(AgentFolderSort.place(guests, ignored, used: false), .closed, "你关掉的：已完成 · 你关掉的")
    let dropped = AICardState(); dropped.dropped = "流程重排"
    eq(AgentFolderSort.place(flow, dropped, used: false), .withdrawn, "撤回的：已完成 · 撤回的")
    let stale = AICardState(); stale.stale = true; stale.usedAt = Date()
    eq(AgentFolderSort.place(time, stale, used: true), .withdrawn, "拍过板又被更正的（已过时）：也在撤回的那一组")
    let droppedEnded = AICardState(); droppedEnded.dropped = "不要了"; droppedEnded.ended = true
    eq(AgentFolderSort.place(car, droppedEnded, used: false), .withdrawn, "撤回排在最前：撤回了的办完卡算撤回的")

    // 没点过哪一栏：有结果停「现状」，还没有停「计划」
    eq(AgentFolderSort.autoTab(plan: 3, now: 0, done: 0), .plan, "一轮开头只有计划：停在计划")
    eq(AgentFolderSort.autoTab(plan: 3, now: 1, done: 0), .now, "出了第一张：停在现状")
    eq(AgentFolderSort.autoTab(plan: 0, now: 0, done: 2), .done, "只剩了结的：停在已完成")
    eq(AgentFolderSort.autoTab(plan: 0, now: 0, done: 0), .now, "什么都没有：现状")

    // 一份完整的清单
    let sGuests = AICardState(); sGuests.arrivedLive = true                      // 这一轮跑着时到的、没看过
    let sBudget = AICardState(); sBudget.arrivedLive = true; sBudget.version = 3; sBudget.seenVersion = 3
    sBudget.archive(budget, at: nil); var b2 = budget; b2.big = "+3%"; sBudget.archive(b2, at: nil)
    let sTime = AICardState()
    let sHost = AICardState(); sHost.usedAt = Date(timeIntervalSinceNow: -10)
    let sPlace = AICardState()
    let items = [Item(id: "perm", card: perm, state: AICardState(), used: false, permission: true),
                 Item(id: "guests", card: guests, state: sGuests, used: false),
                 Item(id: "budget", card: budget, state: sBudget, used: false),
                 Item(id: "time", card: time, state: sTime, used: false),
                 Item(id: "host", card: host, state: sHost, used: true, doneLine: "选了林夏"),
                 Item(id: "car", card: car, state: ended, used: false, doneLine: "已结束 · 车订好了"),
                 Item(id: "old", card: guests, state: ignored, used: false, doneLine: "关掉了"),
                 Item(id: "flow", card: flow, state: dropped, used: false),
                 Item(id: "place", card: place, state: sPlace, used: false, earlier: true)]
    let tasks = [Task(id: "line", title: "直播线路测速", phase: .doing("")), Task(id: "seat", title: "座位图", phase: .queued)]

    let now = AgentFolderSort.list(picked: nil, tasks: tasks, planned: 6, items: items, reading: "budget")
    eq(now.tab, .now, "没点过、有结果：现状")
    eq([now.count(.plan), now.count(.now), now.count(.done)], [2, 5, 4], "三格的数：计划 2、现状 5、已完成 4（每件只在一栏里，加起来 = 11）")
    check(now.showsTabs && now.dots.isEmpty, "摆三格；正看着现状，不亮点")
    eq(now.groups.map(\.title), ["等你拍板 · 2", "这一轮 · 2", "之前几轮 · 1"], "现状三组：等你拍板的在最上面、之前几轮的在最后")
    eq(now.groups.map { $0.rows.map(\.id) }, [["perm", "time"], ["guests", "budget"], ["place"]], "各组里的行")
    let rowTime = now.rows.first { $0.id == "time" }!
    check(rowTime.lead == .waiting && rowTime.amber && rowTime.gist == "2 个选项：10:00、14:00", "等你拍板的那行：琥珀、写着有哪几个选项")
    let rowGuests = now.rows.first { $0.id == "guests" }!
    eq(rowGuests.marks, [.fresh("新")], "没看过的新卡：标「新」")
    eq(rowGuests.gist, "外地 8 位：6 位确认，2 位没回", "那一句用 Agent 写的 gist")
    let rowBudget = now.rows.first { $0.id == "budget" }!
    eq(rowBudget.marks, [.version(3)], "看过的第 3 版：只标版本")
    check(rowBudget.selected && !rowGuests.selected, "正读的那一行标着选中")
    eq(rowBudget.gist, "+4% · 照这个速度会超", "没写 gist：取大数字那一句")
    sBudget.version = 4
    eq(AgentFolderSort.list(picked: nil, tasks: [], planned: 0, items: items, reading: nil).rows.first { $0.id == "budget" }?.marks, [.version(3), .fresh("刚更新")], "看过以后又更新：标「刚更新」")
    sBudget.seenVersion = 4
    sBudget.busy = ["a0"]
    eq(AgentFolderSort.list(picked: nil, tasks: [], planned: 0, items: items, reading: nil).rows.first { $0.id == "budget" }?.marks, [.version(3), .working("在办")], "按了交回 Agent 的按钮、还在办：标「在办」")
    sBudget.busy = []

    let plan = AgentFolderSort.list(picked: .plan, tasks: tasks, planned: 6, items: items, reading: nil)
    eq(plan.tab, .plan, "点了计划：留在计划")
    eq(plan.tally, "一共 6 件：做出来 4 件，还有 2 件", "计划最上面那句")
    eq(plan.groups.map(\.title), ["正在做 · 1", "排着的 · 1"], "计划两组")
    check(plan.rows.allSatisfy { !$0.openable }, "还没出卡片的：不能点")
    check(plan.rows[0].lead == .spinner && plan.rows[0].gist == "正在做，还没出结果" && plan.rows[1].lead == .ring && plan.rows[1].gist == "排在后面", "正在做的转圈、排着的空心圈")
    eq(plan.dots, [.now], "现状里有没看过的：那一格亮蓝点")
    let over = AgentFolderSort.list(picked: .plan, tasks: [Task(id: "seat", title: "座位图", phase: .missed)], planned: 6, items: [], reading: nil)
    check(over.groups.map(\.title) == ["没做出来的 · 1"] && over.rows[0].gist == "这一轮没做出来", "跑完了还没出来的：写明没做出来")
    let allMade = AgentFolderSort.list(picked: .plan, tasks: [], planned: 6, items: items, reading: nil)
    check(allMade.tally == "一共 6 件，都做出来了" && allMade.groups.isEmpty && allMade.emptyLine == nil, "计划都做出来了：只剩那一句")
    let noPlan = AgentFolderSort.list(picked: .plan, tasks: [], planned: 0, items: items, reading: nil)
    check(noPlan.tally == nil && noPlan.emptyLine == "Agent 这一轮没有先列计划。" && noPlan.count(.plan) == 0, "Agent 没列计划：那一栏写明，数是 0")

    let done = AgentFolderSort.list(picked: .done, tasks: tasks, planned: 6, items: items, reading: nil)
    eq(done.groups.map(\.title), ["你拍板的 · 1", "办完的 · 1", "你关掉的 · 1", "撤回的 · 1 · 只能看"], "已完成四组")
    eq(done.rows.map(\.gist), ["选了林夏", "已结束 · 车订好了", "关掉了", "撤回了：流程重排"], "每行写着怎么了结的")
    check(done.rows[0].lead == .check(green: true) && done.rows[1].lead == .check(green: false) && done.rows[2].lead == .minus && done.rows[3].lead == .undo && done.rows[3].gone, "行首：绿勾 / 灰勾 / 减号 / 撤回；撤回的划线变淡")
    check(done.rows.allSatisfy(\.openable), "了结的都还能点开看：哪张都不凭空消失")

    // 只有一张卡、别的都没有：不摆三格
    let one = AgentFolderSort.list(picked: .plan, tasks: [], planned: 0, items: [Item(id: "guests", card: guests, state: AICardState(), used: false)], reading: nil)
    check(!one.showsTabs && one.tab == .now && one.groups.count == 1 && one.groups[0].title == nil, "只有一张卡：就是一行，不摆三格、不写组名")
    let two = AgentFolderSort.list(picked: nil, tasks: [], planned: 0, items: [Item(id: "guests", card: guests, state: AICardState(), used: false), Item(id: "budget", card: budget, state: AICardState(), used: false)], reading: nil)
    check(two.showsTabs && two.groups.count == 1 && two.groups[0].title == nil, "两张结果卡：摆三格；现状只有一组，不写组名")
    let empty = AgentFolderSort.list(picked: nil, tasks: [], planned: 0, items: [], reading: nil)
    check(empty.isEmpty, "什么都没有：空的（卡片夹不出现）")
    let onlyPlan = AgentFolderSort.list(picked: nil, tasks: tasks, planned: 2, items: [], reading: nil)
    check(!onlyPlan.isEmpty && onlyPlan.tab == .plan && onlyPlan.showsTabs, "只有计划：出现，停在计划")
    let nowEmpty = AgentFolderSort.list(picked: .now, tasks: tasks, planned: 2, items: [], reading: nil)
    eq(nowEmpty.emptyLine, "还没有结果，做出来的会放在这里。", "点了现状、还没有结果：写明")
}

section("一轮里插了话：从记录重放时还是同一轮（不按「新的一轮最多带 8 张」丢卡）") {
    func cardJSON(_ i: Int, _ note: String = "") -> String { #"{"id":"c\#(i)","type":"object","title":"结果 \#(i)","note":"\#(note)"}"# }
    func block(_ range: ClosedRange<Int>, _ note: String = "") -> String { "```tapkite\n[" + range.map { cardJSON($0, note) }.joined(separator: ",") + "]\n```" }
    // 外壳记下的每段回答 = 那一段的正文 + 这一轮到那时为止全部的 tapkite 块（累计的）
    let b1 = block(1...6), b2 = block(7...10), b3 = block(11...12)
    let raw1 = "先做了前 6 件。\n\n" + b1
    let raw2 = "又做了 4 件。\n\n" + b1 + "\n\n" + b2
    let raw3 = "都做完了。\n\n" + b1 + "\n\n" + b2 + "\n\n" + b3
    eq(AICardReplay.tapkiteBlocks(in: raw3), [b1, b2, b3], "原文里的 tapkite 块：整块原样")
    eq(AICardReplay.increment(raw2, after: raw1), "又做了 4 件。\n\n" + b2, "插话后那段回答：前面放过的块去掉，只留正文和新的块")
    eq(AICardReplay.increment(raw3, after: raw2), "都做完了。\n\n" + b3, "再插一句：又只留新的")
    eq(AICardReplay.increment(raw1, after: "没有块的一段"), raw1, "上一段没有块：原样")
    eq(AICardReplay.increment("换了话题。\n\n" + b3, after: raw2), "换了话题。\n\n" + b3, "开头就不一样的（不是累计的）：原样")
    eq(AICardReplay.increment(raw2, after: raw2), "又做了 4 件。", "和上一段的块一模一样：只剩正文")

    func turns(interject: Bool) -> [AICardReplay.Turn] {
        [.init(user: true, text: "把这 12 件都做了"), .init(user: false, text: raw1),
         .init(user: true, text: "第 3 件先放一放", interject: interject), .init(user: false, text: raw2),
         .init(user: true, text: "快一点", interject: interject), .init(user: false, text: raw3)]
    }
    // 没认出插话（以前就是这样）：每句话一轮，最后一轮里本来就有全部 12 张（累计的原文又放了一遍）
    let apart = AICardReplay.rounds(turns(interject: false), states: [:])
    eq(apart.count, 3, "没标插话：三句话三轮")
    // 这时再问一句：只带 8 张过去
    let apartNext = AICardReplay.rounds(turns(interject: false) + [.init(user: true, text: "然后呢")], states: [:])
    eq(apartNext.last?.allIDs.count, AICardReplay.carryMax, "没标插话、最后一段回答没存下来（进程被直接结束）再放回来：最后一轮只剩 8 张")
    // 认出了插话：还是一轮，12 张都在，每张只落了一次
    let one = AICardReplay.rounds(turns(interject: true), states: [:])
    eq(one.count, 1, "标了插话：还是一轮")
    eq(one[0].order, (1...12).map { "c\($0)" }, "12 张都在，先后照出的先后")
    check(one[0].states.values.allSatisfy { $0.version == 1 && $0.history.isEmpty }, "累计的原文里重复的块没有再落一遍：都还是第 1 版")
    // 最后一段回答没存下来（进程被直接结束时那一轮还在跑）：最后一句是插话、后面没有回答 —— 卡片照样全在
    let cut = AICardReplay.rounds(Array(turns(interject: true).dropLast()), states: [:])
    check(cut.count == 1 && cut[0].order.count == 10, "插话后面的回答没存下来：还是一轮，前面出的 10 张都在（\(cut[0].order.count)）")
    // 插话以后 Agent 把前面的一张更新了：照样认（新的一版）
    let upd = "改了第 2 件。\n\n" + b1 + "\n\n" + "```tapkite\n" + cardJSON(2, "改过") + "\n```"
    let changed = AICardReplay.rounds([.init(user: true, text: "做"), .init(user: false, text: raw1), .init(user: true, text: "第 2 件不对", interject: true), .init(user: false, text: upd)], states: [:])
    check(changed.count == 1 && changed[0].cards["c2"]?.note == "改过" && changed[0].states["c2"]?.version == 2, "插话后更新的那张：换成新的一版")
    // 状态按真的轮次放回去：一轮里拍过的板在第 0 轮
    let st = AICardState(); st.ended = true; st.usedLine = "办完了"
    let withState = AICardReplay.rounds(turns(interject: true), states: ["0/c12": AICardStateRecord(st)])
    eq(withState[0].states["c12"]?.ended, true, "卡片状态照「第 0 轮/卡片 id」放回去")
    // 插话之后你真的另开了一轮：这才按新一轮的规矩带卡
    let next = AICardReplay.rounds(turns(interject: true) + [.init(user: true, text: "换个话题")], states: [:])
    check(next.count == 2 && next[1].carried.count == AICardReplay.carryMax, "之后真的另开一轮：照旧最多带 8 张（\(next.last?.carried.count ?? -1)）")
}

section("卡片以前的几版（AICardState.history）") {
    var a = AICard(id: "wx", type: .object, title: "天气")
    a.note = "晴"
    var b = a; b.note = "多云"
    var c = a; c.note = "小雨"
    let st = AICardState()
    eq(st.versionCount, 1, "没更新过：第 1 版，没有以前的")
    let t1 = Date(timeIntervalSince1970: 1000), t2 = Date(timeIntervalSince1970: 2000)
    st.archive(a, at: t1)
    st.archive(a, at: t1)
    eq(st.history.count, 1, "和上一版一模一样的不重复记")
    st.archive(b, at: t2)
    eq(st.history.map { $0.card.note }, ["晴", "多云"], "旧的在前")
    eq(st.history.map(\.at), [t1, t2], "每一版记着当时到的时间")
    eq(st.versionCount, 3, "以前两版 + 现在这版 = 第 3 版")
    for i in 0..<(AICardState.maxHistory + 5) { var x = c; x.note = "第 \(i) 次"; st.archive(x, at: nil) }
    eq(st.history.count, AICardState.maxHistory, "最多留 \(AICardState.maxHistory) 版，更早的丢掉")
    eq(st.history.last?.card.note, "第 \(AICardState.maxHistory + 4) 次", "丢的是最早的")
}

// MARK: - 8. TapKite 自己办的按钮（tapkite://）

/// 后台整理汇报卡那样的清单：每行「接着办」「不用了」
let carryID = UUID(uuidString: "6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B")!
func carryCard(_ n: Int = 2, need: Bool = false) -> AICard {
    var c = AICard(id: "dream-pending", type: .list, title: "断在半路的")
    if need { c.need = true }
    c.rows = (0..<n).map { i in
        AICardRow(title: ["整理下载文件夹", "给博客换主题", "备份周末的照片"][i % 3], sub: nil, actions: [
            AICardAction(title: "接着办", kind: .open, url: "tapkite://conversation/" + carryID.uuidString),
            AICardAction(title: "不用了", kind: .open, style: .tertiary, url: "tapkite://dismiss/" + carryID.uuidString)])
    }
    return c
}
/// 假的入口：记下交过来的地址，按 reply 报结果；hold = 先不报（模拟要等一会儿才办完）
final class FakeLinks {
    var asked: [String] = []
    var reply: (String) -> AICardLinkOutcome = { _ in .navigated }
    var hold = false
    var held: [AICardLinks.Done] = []
    func perform(_ link: String, _ done: @escaping AICardLinks.Done) {
        asked.append(link)
        if hold { held.append(done) } else { done(reply(link)) }
    }
}
let dismissDone = AICardLinkOutcome.done(line: "不再提醒", settles: true, undo: "tapkite://undismiss/" + carryID.uuidString)

section("tapkite:// 地址分类") {
    for ok in ["tapkite://dismiss/x", "  TapKite://Conversation/abc/ ", "tapkite://task-run/1", "tapkite://daily/2026-12-08"] { check(AICardLinks.isLink(ok), "TapKite 自己办：\(ok)") }
    for no in ["https://example.com", "tapkite-demo://x", "/tmp/a.txt", "~/Desktop", "mailto:a@b.c", "", "   ", "dismiss/x"] { check(!AICardLinks.isLink(no), "不是：\(no)") }
    check(!AICardLinks.isLink(nil as String?), "nil 不是")
    check(AICardLinks.isLink(AICardAction(title: "不用了", kind: .open, url: "tapkite://dismiss/x")), "do: open + tapkite:// = TapKite 自己办的按钮")
    check(!AICardLinks.isLink(AICardAction(title: "不用了", kind: .agent, url: "tapkite://dismiss/x")), "不是 open 的不算（交回 Agent 的照旧交回）")
    eq(AICardLinks.row(of: "r2:1"), 2, "r2:1 是第 2 行")
    eq(AICardLinks.row(of: "a0"), nil, "卡片底部的不是行")
    eq(AICardLinks.row(of: "o1:0"), nil, "选项里的不是行")
    // 解析器读出来的汇报卡：「不用了」原样是 do: open 的 tapkite:// 按钮
    let parsed = card(#"{"id":"dream-pending","type":"list","title":"断在半路的","rows":[{"title":"整理下载文件夹","actions":[{"title":"接着办","do":"open","url":"tapkite://conversation/6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B"},{"title":"不用了","do":"open","style":"tertiary","url":"tapkite://dismiss/6F1E2B7A-3C4D-4E5F-8A9B-0C1D2E3F4A5B"}]}]}"#)!
    check(parsed.rows[0].actions.allSatisfy { AICardLinks.isLink($0) }, "解析出来的「接着办」「不用了」都是 TapKite 自己办的")
    eq(AICardProtocol.undismissID(fromLink: AICardProtocol.undismissLink(carryID)), carryID, "撤销地址解析回对话 id")
    eq(AICardProtocol.dismissID(fromLink: AICardProtocol.undismissLink(carryID)), nil, "撤销地址不会被当成「不用了」")
    eq(AICardProtocol.undismissID(fromLink: AICardProtocol.dismissLink(carryID)), nil, "「不用了」不会被当成撤销")
}

section("tapkite:// 地址的登记：按先后认、不认识的报没办成") {
    let links = AICardLinks()
    var order: [String] = []
    links.on(AICardProtocol.dismissID) { id, done in order.append("dismiss \(id == carryID)"); done(dismissDone) }
    links.on({ $0.hasPrefix("tapkite://") ? $0 : nil }) { raw, done in order.append("兜底 " + raw); done(.navigated) }
    var got: [AICardLinkOutcome] = []
    links.perform("  tapkite://dismiss/" + carryID.uuidString + " ") { got.append($0) }
    eq(order, ["dismiss true"], "先登记的先认（前后空白去掉）")
    eq(got, [dismissDone], "结果原样交回")
    links.perform("tapkite://daily/today") { got.append($0) }
    eq(order.last, "兜底 tapkite://daily/today", "前面的不认，后面的接")
    let empty = AICardLinks()
    empty.perform("tapkite://daily/today") { got.append($0) }
    eq(got.last, .failed("这个版本的 TapKite 不认识这个按钮"), "谁都不认：没办成，卡片上写原因")
}

section("tapkite:// 按钮的结果三态") {
    let c = carryCard()
    let fake = FakeLinks()
    func press(_ st: AICardState, _ key: String, _ a: AICardAction) -> Bool {
        AICardLinks.press(card: c, state: st, key: key, action: a, perform: fake.perform) { _ in }
    }
    // 只是去了别处：这一行不变
    let st = AICardState()
    check(press(st, "r0:0", c.rows[0].actions[0]), "「接着办」是 TapKite 自己办的：press 接了")
    eq(fake.asked, ["tapkite://conversation/" + carryID.uuidString], "交出去的是按钮上的地址")
    check(st.links.isEmpty && st.busy.isEmpty && !st.isDecided, "去了别处：什么都不记，不算拍板")
    check(press(st, "r0:0", c.rows[0].actions[0]) && fake.asked.count == 2, "导航的能反复点")
    // 没办成：记原因，还能再点；再点办成了原因去掉
    fake.reply = { _ in .failed("那份对话的记录已经不在了") }
    _ = press(st, "r1:0", c.rows[1].actions[0])
    eq(st.links["r1:0"], AICardLinkMark(kind: .failed, line: "那份对话的记录已经不在了"), "没办成：记下原因")
    check(!st.rowSettled(1) && !st.isDecided, "没办成：这一行不了结，不算拍板")
    fake.reply = { _ in .navigated }
    _ = press(st, "r1:0", c.rows[1].actions[0])
    check(st.links["r1:0"] == nil && fake.asked.count == 4, "再点一次：又交出去了，这回成了，原因去掉")
    // 办成、了结：这一行了结，带撤销地址
    fake.reply = { _ in dismissDone }
    _ = press(st, "r0:1", c.rows[0].actions[1])
    eq(st.links["r0:1"], AICardLinkMark(kind: .settled, line: "不再提醒", undo: "tapkite://undismiss/" + carryID.uuidString), "办成且了结：结果 + 撤销地址")
    check(st.rowSettled(0) && !st.rowSettled(1) && st.isDecided && st.isActed, "第 0 行了结了，第 1 行没有；算拍过板（Agent 再报这张不在你眼前改）")
    check(st.usedAt == nil, "清单里一行了结不算整张用完")
    // 办成、不了结：只是这个按钮换成结果
    let st2 = AICardState()
    fake.reply = { _ in .done(line: "已开始重跑", settles: false, undo: nil) }
    _ = press(st2, "r1:1", c.rows[1].actions[1])
    check(st2.links["r1:1"]?.kind == .done && !st2.rowSettled(1), "办成不了结：记结果，这一行不变淡")
    // 空的结果、空白撤销地址
    let st3 = AICardState()
    AICardLinks.apply(.done(line: "  ", settles: true, undo: "  "), card: c, state: st3, key: "r0:1")
    eq(st3.links["r0:1"], AICardLinkMark(kind: .settled, line: "好了"), "没写结果写「好了」，空白的撤销地址当没有")
    AICardLinks.apply(.failed(""), card: c, state: st3, key: "r1:0")
    eq(st3.links["r1:0"]?.line, "没办成", "没写原因写「没办成」")
    // 不是 tapkite:// 的按钮不归它管
    check(!AICardLinks.press(card: c, state: AICardState(), key: "a0", action: AICardAction(title: "发送", kind: .agent), perform: fake.perform) { _ in },
          "交回 Agent 的按钮：press 不接")
    check(!AICardLinks.press(card: c, state: AICardState(), key: "a0", action: AICardAction(title: "看看", kind: .open, url: "https://example.com"), perform: fake.perform) { _ in },
          "打开网址：press 不接（系统去开）")
}

section("tapkite:// 按钮连点不重复办") {
    let c = carryCard()
    let fake = FakeLinks()
    var changes: [AICardLinkOutcome?] = []
    let st = AICardState()
    func press() -> Bool { AICardLinks.press(card: c, state: st, key: "r0:1", action: c.rows[0].actions[1], perform: fake.perform) { changes.append($0) } }
    fake.hold = true
    check(press() && st.busy.contains("r0:1"), "交出去了还没办完：标在办（按钮转圈、不能按）")
    eq(changes.count, 1, "先报一次状态变了（在办）")
    check(changes.first.map { $0 == nil } == true, "在办那次没有结果")
    _ = press(); _ = press()
    eq(fake.asked.count, 1, "在办的时候再点两次：不再交")
    fake.held.first?(dismissDone)
    check(!st.busy.contains("r0:1") && st.links["r0:1"]?.kind == .settled, "办完：不在办了，记成了结")
    eq(changes.last.flatMap { $0 }, dismissDone, "再报一次（带结果）")
    fake.held.first?(.failed("晚到的第二次"))
    eq(st.links["r0:1"]?.kind, .settled, "上层重复报：只认第一次")
    fake.hold = false
    _ = press()
    eq(fake.asked.count, 1, "办成了的再点：不再办")
    // 存下来再放回去（重启后 / 重新打开）：也不会再办
    let back = AICardState()
    AICardStateRecord(st).apply(to: back)
    check(AICardLinks.press(card: c, state: back, key: "r0:1", action: c.rows[0].actions[1], perform: fake.perform) { _ in } && fake.asked.count == 1,
          "重新打开后再点：也不再办")
}

section("tapkite:// 按钮的撤销") {
    let c = carryCard()
    let fake = FakeLinks()
    let st = AICardState()
    fake.reply = { _ in dismissDone }
    _ = AICardLinks.press(card: c, state: st, key: "r0:1", action: c.rows[0].actions[1], perform: fake.perform) { _ in }
    let undo = AICardAction(title: "撤销", kind: .open, url: "tapkite://undismiss/" + carryID.uuidString, tapkite: .undoLink)
    // 撤销没成：照旧了结，写一句
    fake.reply = { _ in .failed("那份对话的记录已经不在了") }
    check(AICardLinks.press(card: c, state: st, key: "r0:1", action: undo, perform: fake.perform) { _ in }, "「撤销」也归 press 管")
    eq(fake.asked.last, "tapkite://undismiss/" + carryID.uuidString, "交出去的是记着的撤销地址")
    check(st.rowSettled(0) && st.links["r0:1"]?.undoFailed == "没能撤销：那份对话的记录已经不在了", "撤销没成：照旧了结，写「没能撤销：…」")
    // 再撤一次，成了：回到没办过的样子
    fake.reply = { _ in .done(line: "会再提醒", settles: false, undo: nil) }
    _ = AICardLinks.press(card: c, state: st, key: "r0:1", action: undo, perform: fake.perform) { _ in }
    check(st.links["r0:1"] == nil && !st.rowSettled(0) && !st.isDecided, "撤销成了：这一行回到原样，不算拍过板")
    // 撤销以后又能点「不用了」
    fake.reply = { _ in dismissDone }
    let n = fake.asked.count
    _ = AICardLinks.press(card: c, state: st, key: "r0:1", action: c.rows[0].actions[1], perform: fake.perform) { _ in }
    check(fake.asked.count == n + 1 && st.rowSettled(0), "撤销以后再点「不用了」：又办了一次")
    // 没有撤销地址的不撤；没办过的不撤
    let plain = AICardState()
    AICardLinks.apply(.done(line: "已停用", settles: true, undo: nil), card: c, state: plain, key: "r1:1")
    let m = fake.asked.count
    _ = AICardLinks.press(card: c, state: plain, key: "r1:1", action: undo, perform: fake.perform) { _ in }
    _ = AICardLinks.press(card: c, state: AICardState(), key: "r0:1", action: undo, perform: fake.perform) { _ in }
    check(fake.asked.count == m && plain.rowSettled(1), "没给撤销地址的、没办过的：「撤销」不交出去")
}

section("tapkite:// 按钮在决策卡上：卡片级的了结 = 拍了板；清单全了结 = 能按的都按完了") {
    var task = AICard(id: "task-failed", type: .confirm, title: "这条任务没跑成")
    task.actions = [AICardAction(title: "再跑一次", kind: .open, style: .primary, url: "tapkite://task-run/x"),
                    AICardAction(title: "停用这条任务", kind: .open, url: "tapkite://task-disable/x"),
                    AICardAction(title: "先不管", kind: .local, style: .tertiary)]
    let st = AICardState()
    let now = Date(timeIntervalSince1970: 5000)
    AICardLinks.apply(.done(line: "已停用", settles: true, undo: "tapkite://task-enable/x"), card: task, state: st, key: "a1", now: now)
    check(st.usedAt == now && st.usedLine == "已停用" && st.isDecided, "确认卡上「停用」办成：记成用完，「用过的」那行写「已停用」")
    AICardLinks.undone(.navigated, state: st, key: "a1")
    check(st.usedAt == nil && st.usedLine == nil && st.links.isEmpty, "撤销了：用完一起退回去")
    let st2 = AICardState()
    AICardLinks.apply(.done(line: "已开始重跑", settles: false, undo: nil), card: task, state: st2, key: "a0")
    check(st2.usedAt == nil && st2.isDecided, "办成不了结：不算用完（卡片照旧在）")
    var result = AICard(id: "r", type: .object, title: "结果卡")
    result.actions = [AICardAction(title: "停用", kind: .open, url: "tapkite://task-disable/x")]
    let st3 = AICardState()
    AICardLinks.apply(.done(line: "已停用", settles: true, undo: nil), card: result, state: st3, key: "a0")
    check(st3.usedAt == nil, "结果卡上的了结：不收走（结果卡本来就不会因为按了按钮收走）")
    // 清单（要你拍板的）：每行要么了结、要么能拍板的都按完了，才算按完
    let need = carryCard(2, need: true)
    let s = AICardState()
    check(!s.nothingLeft(on: need), "两行都没动：不算")
    AICardLinks.apply(dismissDone, card: need, state: s, key: "r0:1")
    check(!s.nothingLeft(on: need) && s.usedAt == nil, "了结一行：不算")
    AICardLinks.apply(dismissDone, card: need, state: s, key: "r1:1")
    check(s.nothingLeft(on: need), "两行都了结：算按完了（外壳 0.4 秒后收进「用过的」）")
    AICardLinks.apply(.failed("x"), card: need, state: s, key: "r1:0")
    check(s.nothingLeft(on: need), "了结了的那行另一个按钮没办成：不影响")
    // 一行了结、一行按了交回 Agent 的按钮
    var mixed = carryCard(2, need: true)
    mixed.rows[1].actions.insert(AICardAction(title: "回复", kind: .agent), at: 0)
    let s2 = AICardState()
    AICardLinks.apply(dismissDone, card: mixed, state: s2, key: "r0:1")
    check(!s2.nothingLeft(on: mixed), "另一行还有交回 Agent 的按钮没按：不算")
    s2.done = ["r1:0"]
    check(s2.nothingLeft(on: mixed), "那一行按完了：算")
    // 只有「接着办」的清单：导航不算拍板，永远不会「按完」
    var navOnly = carryCard(1, need: true)
    navOnly.rows[0].actions.removeLast()
    let s3 = AICardState()
    AICardLinks.apply(.navigated, card: navOnly, state: s3, key: "r0:0")
    check(!s3.nothingLeft(on: navOnly), "只有「接着办」：点了也不算按完")
}

section("tapkite:// 按钮的结果存进对话记录、放回来") {
    let c = carryCard(3)
    let st = AICardState()
    AICardLinks.apply(dismissDone, card: c, state: st, key: "r0:1")
    AICardLinks.apply(.failed("那份对话的记录已经不在了"), card: c, state: st, key: "r2:0")
    AICardLinks.apply(dismissDone, card: c, state: st, key: "r1:1")
    AICardLinks.undone(.failed("还是不行"), state: st, key: "r1:1")
    let rec = AICardStateRecord(st)
    check(!rec.isEmpty && rec.links?.count == 3, "有结果的状态要记")
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    let back = try? dec.decode([String: AICardStateRecord].self, from: try! enc.encode(["0/dream-pending": rec]))
    eq(back?["0/dream-pending"], rec, "JSON 往返（对话记录就这么存）")
    let restored = AICardState()
    back?["0/dream-pending"]?.apply(to: restored)
    eq(restored.links, st.links, "放回来：每个按钮的结果原样")
    check(restored.rowSettled(0) && restored.rowSettled(1) && !restored.rowSettled(2), "了结的两行还是了结的，没办成的那行不是")
    eq(restored.links["r1:1"]?.undoFailed, "没能撤销：还是不行", "撤销没成那句也在")
    check(restored.busy.isEmpty, "在办的不记")
    // 以前的记录没有这一栏：照常读
    let old = try? dec.decode(AICardStateRecord.self, from: Data(#"{"done":["a0"],"collapsed":true}"#.utf8))
    check(old?.links == nil && old?.done == ["a0"], "旧记录没有 links：照常读")
    let fresh = AICardState()
    old?.apply(to: fresh)
    check(fresh.links.isEmpty, "放回去是空的")
    check(AICardStateRecord(AICardState()).isEmpty, "什么都没做过：不记")
}

section("凭记录画的一组卡（AICardSet）：点、写回记录、同一份记录两处显示跟着变") {
    let conv = carryID.uuidString
    let c = carryCard(3)
    var skill = AICard(id: "dream-skill", type: .confirm, title: "存成一句话？")
    skill.actions = [AICardAction(title: "采用", kind: .agent, style: .primary)]
    // 对话记录里的卡片状态（键「第几轮/卡片 id」）：这张卡第 0 轮出来、带到第 1 轮（两份一样），另有一张别的卡
    var stored: [String: AICardStateRecord] = ["9/other": AICardStateRecord({ let s = AICardState(); s.collapsed = true; return s }())]
    let fakeA = FakeLinks(), fakeB = FakeLinks()
    fakeA.reply = { _ in dismissDone }
    let a = AICardSet(cards: [c, skill], records: [:], conversation: conv)
    let b = AICardSet(cards: [c, skill], records: [:], conversation: conv)
    let other = AICardSet(cards: [c], records: [:], conversation: UUID().uuidString)
    let loose = AICardSet(cards: [c])
    a.perform = fakeA.perform; b.perform = fakeB.perform
    var aChanged = 0, bChanged = 0, otherChanged = 0
    a.onChange = { aChanged += 1; stored = a.storing(into: stored, rounds: ["dream-pending": 1, "dream-skill": 0]) }
    b.onChange = { bChanged += 1 }
    other.onChange = { otherChanged += 1 }
    check(a.press("dream-pending", key: "r0:1", action: c.rows[0].actions[1]), "tapkite:// 按钮：AICardSet 接了")
    eq(fakeA.asked.count, 1, "A 交出去一次")
    check(a.state("dream-pending")?.rowSettled(0) == true, "A 记成了结")
    check(b.state("dream-pending")?.rowSettled(0) == true && bChanged == 1, "B（同一份记录另一处）当场跟上，并报一次变了")
    eq(fakeB.asked.count, 0, "B 没有再办一遍（只记结果）")
    check(other.state("dream-pending")?.links.isEmpty == true && otherChanged == 0, "别的记录不动")
    check(loose.state("dream-pending")?.links.isEmpty == true, "不属于记录的不动")
    check(aChanged == 2, "A 报两次：在办、办完")
    eq(stored["1/dream-pending"]?.links?["r0:1"]?.kind, .settled, "写回记录：记在这张卡那一轮")
    eq(stored["9/other"]?.collapsed, true, "别的卡的记录不动")
    // 按写回的记录重新取一组：还是了结的样子
    let c2 = AICardSet(cards: [c, skill], records: ["dream-pending": stored["1/dream-pending"]!], conversation: conv)
    check(c2.state("dream-pending")?.rowSettled(0) == true, "按写回的记录重新画：点过的那一行还是了结的")
    eq(c2.records["dream-pending"], a.records["dream-pending"], "两边记的一样")
    // B 那边撤销：A 跟上，A 写回记录
    fakeB.reply = { _ in .done(line: "会再提醒", settles: false, undo: nil) }
    let undo = AICardAction(title: "撤销", kind: .open, url: "tapkite://undismiss/" + conv, tapkite: .undoLink)
    check(b.press("dream-pending", key: "r0:1", action: undo), "B 点「撤销」")
    check(b.state("dream-pending")?.links.isEmpty == true && a.state("dream-pending")?.links.isEmpty == true, "两处都回到没点过")
    check(c2.state("dream-pending")?.links.isEmpty == true, "第三处（按记录重新取的那组）也跟上")
    check(stored["1/dream-pending"] == nil, "A 写回记录：这张卡什么都没记了，记录里去掉")
    // 交回 Agent 的按钮：没人接就交不出去；有人接，按钮在办；记录更新后不再算在办
    check(!a.press("dream-skill", key: "a0", action: skill.actions[0]), "交回 Agent 的不归 press 管")
    AICardSet.agentExit = nil
    check(!AICardSet.canHandOff && !a.handOff("dream-skill", key: "a0", action: skill.actions[0]) && a.state("dream-skill")?.busy.isEmpty == true,
          "没人接：交不出去，什么都不变")
    var reqs: [AICardAgentRequest] = []
    AICardSet.agentExit = { reqs.append($0); return true }
    check(a.handOff("dream-skill", key: "a0", action: skill.actions[0]) && a.state("dream-skill")?.busy == ["a0"], "有人接：按钮在办")
    check(reqs.first?.conversation == conv && reqs.first?.card.id == "dream-skill" && reqs.first?.key == "a0" && reqs.first?.action.title == "采用",
          "交出去的有记录 id、卡、按钮（够拼 actionMessage）")
    check(!a.handOff("dream-skill", key: "a0", action: skill.actions[0]) && reqs.count == 1, "在办的不再交")
    check(!a.handOff("dream-pending", key: "r0:1", action: c.rows[0].actions[1]), "tapkite:// 按钮不走这个出口")
    a.replace(cards: [c, skill], records: [:])
    check(a.state("dream-skill")?.busy.isEmpty == true, "记录更新了按记录重画：不再算在办")
    AICardSet.agentExit = nil
    check(AICardSet.needsAgent(skill.actions[0]) && !AICardSet.needsAgent(c.rows[0].actions[0])
          && !AICardSet.needsAgent(AICardAction(title: "复制", kind: .copy)) && !AICardSet.needsAgent(undo), "哪些按钮要交回 Agent")
    // 这一组自己的出口（设置里的日报页交给 driver）：现问有没有人接；没接的原因写在卡下面、不写回记录；再点接了就清掉
    let own = AICardSet(cards: [c, skill], records: [:], conversation: conv)
    var here = false, answer: String? = "这份对话正在办上一件事", asked: [AICardAgentRequest] = []
    own.exit = AICardSet.Exit(available: { here }, send: { asked.append($0); return answer })
    AICardSet.agentExit = { _ in true }
    check(!own.handOffAvailable && !own.handOff("dream-skill", key: "a0", action: skill.actions[0]) && asked.isEmpty,
          "自己的出口说没人接：不看全局的 agentExit，交不出去")
    AICardSet.agentExit = nil
    here = true
    check(own.handOffAvailable && !own.handOff("dream-skill", key: "a0", action: skill.actions[0]) && asked.count == 1, "有人接、但没接：报没交出去")
    check(own.state("dream-skill")?.failed == "这份对话正在办上一件事" && own.state("dream-skill")?.failedKey == "a0"
          && own.state("dream-skill")?.busy.isEmpty == true, "原因写在那张卡下面（那个按钮变「重试」），不在办")
    check(own.records["dream-skill"] == nil && own.storing(into: [:], rounds: ["dream-skill": 0])["0/dream-skill"] == nil, "原因不写回记录")
    answer = nil
    check(own.handOff("dream-skill", key: "a0", action: skill.actions[0]) && own.state("dream-skill")?.failed == nil
          && own.state("dream-skill")?.busy == ["a0"], "再点接了：原因清掉、进在办")
}

section("写回记录：带到下一轮的同一个状态几份一起改") {
    let same = AICardStateRecord({ let s = AICardState(); s.collapsed = true; return s }())
    let different = AICardStateRecord({ let s = AICardState(); s.done = ["a0"]; return s }())
    let st = AICardState(); st.collapsed = true
    AICardLinks.apply(dismissDone, card: carryCard(), state: st, key: "r0:1")
    let new = AICardStateRecord(st)
    let stored = ["0/dream-pending": same, "1/dream-pending": same, "2/dream-pending": same, "0/dream-pending-old": same, "3/x": different,
                  "4/dream-pending": different]
    let out = AICardStateRecord.storing(new, card: "dream-pending", round: 2, into: stored)
    eq(out["2/dream-pending"], new, "那一轮写新的")
    check(out["0/dream-pending"] == new && out["1/dream-pending"] == new, "和它记得一样的几轮（带过来的同一个状态）一起改")
    check(out["4/dream-pending"] == different, "记得不一样的（另一张同 id 的卡）不动")
    check(out["0/dream-pending-old"] == same && out["3/x"] == different, "别的卡不动")
    let cleared = AICardStateRecord.storing(AICardStateRecord(AICardState()), card: "dream-pending", round: 2, into: out)
    check(cleared["2/dream-pending"] == nil && cleared["0/dream-pending"] == nil && cleared["4/dream-pending"] == different, "什么都没记了：去掉")
    let fresh = AICardStateRecord.storing(new, card: "y", round: 1, into: [:])
    eq(fresh, ["1/y": new], "记录里还没有这张卡：新加一份")
}

print("\n— 照外壳的规矩重放一份记录（AICardReplay）：三轮、带更正卡 —")
do {
    // 和 AnswerDemo 里拿真的卡片外壳重放的是同一份记录（那边对照 railModel 的先后）
    let theme = #"{"id":"theme","type":"choice","title":"博客主题选哪个","options":[{"title":"浅色"},{"title":"深色"}]"#
    let turns: [AICardReplay.Turn] = [
        .init(user: true, text: "帮我整理下载文件夹，再给博客换个主题"),
        .init(user: false, text: "先列出来了。\n\n```tapkite\n" + #"""
        [{"id":"clean","type":"confirm","title":"删掉 30 个旧安装包？","actions":[{"title":"删掉","do":"agent","style":"primary"},{"title":"先留着","do":"agent"}]},
         {"id":"theme","type":"choice","title":"博客主题选哪个","options":[{"title":"浅色"},{"title":"深色"}]},
         {"id":"scan","type":"object","title":"下载文件夹","rows":[{"title":"共 412 个文件","sub":"3.2 GB"}]},
         {"id":"tmp","type":"object","title":"临时统计","rows":[{"title":"还在算"}]}]
        """# + "\n```\n\n```tapkite\n"
            + #"{"op":"resolve","id":"theme","pick":2,"line":"对话里定的：深色"}"# + "\n```\n\n```tapkite\n"
            + theme + #","body":"深色版缺代码高亮，要补"}"# + "\n```\n\n```tapkite\n"
            + #"{"op":"drop","id":"tmp","why":"算完了"}"# + "\n```\n\n```tapkite\n"
            + theme + #","body":"深色版缺代码高亮，补上了"}"# + "\n```"),
        // 第 1 轮进行中你点了「好」（交回 Agent：记在卡片状态里，原文里没有），Agent 照【卡片操作】说的报 status（不带按钮 key）、又更新了这张卡
        // → 当时在对话卡片里：拍过板，旧的过时、追加更正卡 weekend-fix
        .init(user: true, text: "主题我再想想，周末的安排先帮我盯着"),
        .init(user: false, text: "好，盯着。\n\n```tapkite\n" + #"""
        [{"id":"weekend","type":"confirm","title":"等朋友回消息确认周末的安排","body":"回了就提醒你","actions":[{"title":"好","do":"agent","style":"primary"}]},
         {"id":"scan","type":"object","title":"下载文件夹","rows":[{"title":"共 380 个文件","sub":"2.9 GB"}]},
         {"op":"status","id":"weekend","ok":true,"line":"已设好提醒"},
         {"id":"weekend","type":"confirm","title":"等朋友回消息确认周末的安排","body":"朋友回了：周六下午","actions":[{"title":"好","do":"agent","style":"primary"}]}]
        """# + "\n```"),
        .init(user: true, text: "深色吧"),
        .init(user: false, text: "换成深色了。\n\n```tapkite\n" + #"""
        [{"op":"resolve","id":"theme","pick":"深色","line":"对话里定的：深色"},
         {"op":"close","id":"scan","line":"整理完了"},
         {"id":"theme","type":"choice","title":"博客主题选哪个","body":"已换成深色","options":[{"title":"浅色"},{"title":"深色"}]},
         {"id":"backup","type":"confirm","title":"备份周末的照片？","actions":[{"title":"备份","do":"agent","style":"primary"}]},
         {"id":"note","type":"object","title":"这次清掉的","rows":[{"title":"旧安装包 30 个"}]}]
        """# + "\n```"),
    ]
    let used = AICardStateRecord({ let s = AICardState(); s.done = ["a0"]; s.usedAt = Date(timeIntervalSince1970: 1_800_000_000); s.usedLine = "已删掉"; return s }())
    let picked = AICardStateRecord({ let s = AICardState(); s.selected = 0; return s }())
    let folded = AICardStateRecord({ let s = AICardState(); s.collapsed = true; return s }())
    // 外壳记下的 weekend：按过「好」、用完了、被更正卡 weekend-fix 顶掉（那时这张卡上落过 1 次 put）
    func weekendRec(fix: Bool) -> AICardStateRecord {
        let s = AICardState()
        s.done = ["a0"]; s.usedAt = Date(timeIntervalSince1970: 1_800_000_100); s.usedLine = "已设好提醒"; s.statusLine = "已设好提醒"; s.stale = true
        if fix { s.fixedBy = ("weekend-fix", 1) }
        return AICardStateRecord(s)
    }
    let states = ["0/clean": used, "0/scan": folded, "0/theme-fix": picked, "1/theme-fix": picked, "1/weekend": weekendRec(fix: true), "2/note": folded]
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let rounds = AICardReplay.rounds(turns, states: states, now: now)
    check(rounds.count == 3, "三句用户的话 → 三轮")
    // 第 0 轮：在对话里定了主题之后 Agent 又更新 → 旧的过时、更正卡 theme-fix；之后再报 theme 是在改更正卡
    let r0 = rounds[0]
    eq(r0.order, ["clean", "theme", "scan", "tmp", "theme-fix"], "第 0 轮：更正卡追加在后面")
    check(r0.states["theme"]?.stale == true && r0.alias["theme"] == "theme-fix" && r0.cards["theme-fix"]?.replaces == "theme", "定过的旧卡过时，旧 id 指向更正卡")
    check(r0.cards["theme-fix"]?.body == "深色版缺代码高亮，补上了" && r0.states["theme-fix"]?.version == 2, "再报旧 id：原地改更正卡（版本 +1）")
    check(r0.states["tmp"]?.dropped == "算完了", "没拍过板的撤回：收进「用过的」")
    // 第 1 轮：拍过板的 clean 不带；没拍的 theme-fix、结果卡 scan 带过来（决策卡在前）；scan 同 id 再报 → 换掉带过来的那张
    let r1 = rounds[1]
    check(r1.cards["clean"] == nil, "拍过板的决策卡留在原来那轮")
    eq(r1.carried, ["theme-fix"], "带过来的：没拍的更正卡（scan 被同 id 的新卡换掉了）")
    eq(r1.order, ["weekend", "scan", "weekend-fix"], "一轮进行中点过按钮、又被更新的卡 → 照记录出更正卡 weekend-fix（以前原地换，重新打开后更正卡没了）")
    check(r1.states["weekend"]?.stale == true && r1.states["weekend"]?.done == ["a0"] && r1.alias["weekend"] == "weekend-fix", "点过的「好」放回来了，旧的过时、旧 id 指向更正卡")
    check(r1.cards["weekend"]?.body == "回了就提醒你" && r1.cards["weekend-fix"]?.body == "朋友回了：周六下午" && r1.cards["weekend-fix"]?.replaces == "weekend",
          "过时的那张还是拍板时那一版，新的内容在更正卡上（和关掉前一样）")
    check(r1.states["weekend-fix"]?.history.map(\.card.body) == ["回了就提醒你"], "更正卡翻得回拍板时那一版")
    check(r1.states["weekend"]?.fixedBy?.id == "weekend-fix" && r1.states["weekend"]?.fixedBy?.after == 1, "再记回去还是同一个「第几次 put 之后」")
    check(r1.states["scan"] !== r0.states["scan"] && r0.states["scan"]?.collapsed == true, "换掉的 scan 是新状态，旧的留在第 0 轮")
    // 第 2 轮：旧 id「theme」这一轮不再指更正卡（每轮各有各的），在对话里定的那句落空；同标题的新卡换掉带过来的 theme-fix
    let r2 = rounds[2]
    eq(r2.carried, ["weekend-fix", "scan"], "带过来的 theme-fix 被同标题的新卡换掉；weekend-fix、scan 还在")
    check(r2.states["theme-fix"] == nil && r2.order.first == "theme" && rounds[0].states["theme"]?.usedAt == now, "旧 id 的 resolve 找到的是第 0 轮过时的那张：不动")
    check(r2.states["scan"]?.ended == true && r2.states["scan"] === r1.states["scan"], "close：带过来的 scan 结束了（和上一轮是同一个状态）")
    let x = AICardReplay.replay(turns, states: states, now: now)
    // 卡片栏：没拍的决策卡（weekend-fix 你开口说过话、不叠；theme / backup 叠成一摞、确认类在前），再是结果卡；scan 结束了
    eq(x.cards.map(\.id), ["weekend-fix", "backup", "theme", "note"], "最后一轮卡片栏里的卡和先后")
    eq(x.rounds, ["weekend-fix": 2, "backup": 2, "theme": 2, "note": 2], "都记在第 2 轮")
    check(x.records["note"]?.collapsed == true && x.records["weekend-fix"]?.talked == true && x.records["theme"] == nil, "状态：记录里的放回、开口说过话的不再算等你；什么都没做过的不记")
    check(x.cards.first { $0.id == "theme" }?.body == "已换成深色", "取的是最后一版")
    // 外壳也用同一份判断
    check(AICardReplay.fixID("a", taken: { ["a-fix", "a-fix2"].contains($0) }) == "a-fix3" && AICardReplay.fixID("a", taken: { _ in false }) == "a-fix", "更正卡 id：-fix、-fix2……")
    let carriedOnly = AICardReplay.replay(Array(turns.prefix(3)), states: states, now: now)
    eq(carriedOnly.cards.map(\.id), ["theme-fix", "scan"], "停在第 1 轮开头：带过来的那两张（决策卡在前）")
    eq(carriedOnly.rounds, ["theme-fix": 1, "scan": 1], "带过来的卡记在新的一轮（写回时和前一轮记得一样的一起改）")
    check(carriedOnly.records["theme-fix"]?.selected == 0 && carriedOnly.records["scan"]?.collapsed == true, "带过来的卡状态照记录")
    eq(AICardReplay.replay([], states: [:]).cards.map(\.id), [], "空记录：没有卡")
    // 记录里只有回答（没有用户那句）：照样是第 0 轮
    eq(AICardReplay.replay([.init(user: false, text: "```tapkite\n" + #"{"id":"a","type":"object","title":"A"}"# + "\n```")], states: [:]).rounds, ["a": 0], "只有回答：第 0 轮")

    // 一轮进行中点过按钮又被更新的卡：旧记录（升级前写的，没记更正卡）照「拍过板、被顶掉的过时」推出来
    var old = states
    old["1/weekend"] = weekendRec(fix: false)
    let oldRounds = AICardReplay.rounds(turns, states: old, now: now)
    eq(oldRounds[1].order, ["weekend", "scan", "weekend-fix"], "旧记录：照样出更正卡")
    eq(AICardReplay.replay(turns, states: old, now: now).cards.map(\.id), x.cards.map(\.id), "旧记录重放出来的卡片栏和新记录一样")
    // 没有点过按钮的记录（这一轮没拍板）：照常原地换，不出更正卡
    var none = states
    none["1/weekend"] = nil
    let noneR1 = AICardReplay.rounds(turns, states: none, now: now)[1]
    check(noneR1.order == ["weekend", "scan"] && noneR1.cards["weekend"]?.body == "朋友回了：周六下午" && noneR1.states["weekend"]?.version == 2,
          "没拍过板：原地换（版本 +1），不出更正卡")
}

section("换轮带卡：你打字开的最多 8 张（留下的写明、能拿回来），点卡片按钮 / Agent 自己开的全部带过去；设置页的日报每一轮还在的都算") {
    // 卡多的一份（像日报：1 张要你拍板的 + 11 张结果卡，排在最后的几张正好是能撤销的那几张）
    let ids = (1...11).map { "r\($0)" }
    let report = "整理好了。\n\n```tapkite\n[" + ([#"{"id":"d1","type":"confirm","title":"D1","actions":[{"title":"好","do":"agent","style":"primary"}]}"#]
        + ids.map { #"{"id":""# + $0 + #"","type":"object","title":""# + $0.uppercased() + #"","rows":[{"title":"x"}]}"# }).joined(separator: ",") + "]\n```"
    let base: [AICardReplay.Turn] = [.init(user: true, text: "日报"), .init(user: false, text: report)]
    let all = ["d1"] + ids
    func carried(_ turns: [AICardReplay.Turn], states: [String: AICardStateRecord] = [:]) -> [String] { AICardReplay.rounds(turns, states: states).last?.carried ?? [] }

    // 你打字开的：最多 8 张，决策卡在前；留下的 4 张算得出来（卡片栏写「还有 4 张留在上一轮」）
    let typed = base + [.init(user: true, text: "第三件怎么回事")]
    eq(carried(typed), Array(all.prefix(AICardReplay.carryMax)), "你打字开的一轮：最多 8 张，决策卡在前")
    let tr = AICardReplay.rounds(typed, states: [:])
    eq(AICardReplay.leftBehind(tr[0].allIDs, card: { tr[0].cards[$0] }, state: { tr[0].states[$0] }, has: { tr[1].cards[$0] != nil }), ["r8", "r9", "r10", "r11"],
       "留在上一轮的 4 张（排在最后的那几张）")
    // 点卡片按钮另开的、Agent 自己开的：没换话题，全部带过去
    eq(carried(base + [.init(user: true, text: AICardReplay.actionLabel(card: "D1", action: "好"))]), all, "卡片上点按钮另开的一轮：12 张全部带过去")
    eq(carried(base + [.init(user: true, text: "后台的「整理照片」跑完了")]), all, "Agent 自己开的一轮（后台跑完了）：全部带过去")
    eq(carried(base + [.init(user: true, text: "后台任务有结果了")]), all, "后台任务有结果了：全部带过去")
    // 全部带也不带用过的、关掉的、撤回的
    var closed: [String: AICardStateRecord] = [:]
    closed["0/d1"] = AICardStateRecord({ let s = AICardState(); s.done = ["a0"]; s.usedAt = Date(timeIntervalSince1970: 1_800_000_000); return s }())
    closed["0/r2"] = AICardStateRecord({ let s = AICardState(); s.ignored = true; return s }())
    eq(carried(base + [.init(user: true, text: AICardReplay.actionLabel(card: "D1", action: "好"))], states: closed), ids.filter { $0 != "r2" },
       "全部带也不带拍过板的决策卡、关掉了的结果卡")

    // 拿回来：记录里记着拿回到第 1 轮 → 重放到第 1 轮开头照样带上，不占 8 张的名额；先后和点「拿回来」时一样
    let backRec = AICardStateRecord({ let s = AICardState(); s.broughtBack = [1]; return s }())
    var back: [String: AICardStateRecord] = [:]
    for id in ["r8", "r9", "r10", "r11"] { back["0/" + id] = backRec; back["1/" + id] = backRec }
    eq(carried(typed, states: back), Array(all.prefix(AICardReplay.carryMax)) + ["r8", "r9", "r10", "r11"], "拿回来的 4 张：开第 1 轮时就带上（排在带过来的后面）")
    let br = AICardReplay.rounds(typed, states: back)
    eq(AICardReplay.leftBehind(br[0].allIDs, card: { br[0].cards[$0] }, state: { br[0].states[$0] }, has: { br[1].cards[$0] != nil }), [], "拿回来以后：没有留下的了")
    check(br[1].states["r9"] === br[0].states["r9"], "拿回来的和上一轮是同一个状态")
    // 从更早的轮拿回来（设置页里按了一张早就没带过来的卡上的按钮）：第 1 轮没带 r9，第 2 轮开头照样从第 0 轮拿过来
    let twice = typed + [.init(user: false, text: "第三件是这样的。"), .init(user: true, text: "那第五件呢")]
    eq(Array(carried(twice, states: ["0/r9": AICardStateRecord({ let s = AICardState(); s.broughtBack = [2]; return s }())]).suffix(1)), ["r9"],
       "拿回到第 2 轮的 r9：从第 0 轮找过来")
    // 存取往返：拿回到第几轮跟着走；什么都没做过的照旧不记
    let rt = try? JSONDecoder().decode(AICardStateRecord.self, from: JSONEncoder().encode(backRec))
    check(rt == backRec && rt?.back == [1], "拿回到第几轮：存取往返")
    let st = AICardState(); backRec.apply(to: st)
    check(st.broughtBack == [1], "放回状态")
    AICardStateRecord(AICardState()).apply(to: st)
    check(st.broughtBack.isEmpty && AICardStateRecord(AICardState()).back == nil, "空的记录放回去就清掉")

    // 设置页的日报（collect）：在对话里接着问了一句、那一轮只带过去 8 张，日报页照样一张不少；同标题的新卡顶掉旧的（外壳换轮时也这么认）
    let answer = "第三件是这样的。\n\n```tapkite\n[" + #"{"id":"ans","type":"object","title":"第三件的来龙去脉","rows":[{"title":"y"}]}"# + ","
        + #"{"id":"r2new","type":"object","title":"R2","rows":[{"title":"新的"}]}"# + "]\n```"
    var rec: [String: AICardStateRecord] = [:]
    rec["0/r10"] = AICardStateRecord({ let s = AICardState(); s.collapsed = true; return s }())
    let asked = typed + [.init(user: false, text: answer)]
    let last = AICardReplay.replay(asked, states: rec)
    eq(last.cards.count, 9, "最后一轮的卡片栏：带过来的 7 张（r2 被同标题的新卡换掉）+ 新到的 2 张")
    let x = AICardReplay.collect(asked, states: rec)
    eq(x.cards.map(\.id), ["d1", "r1", "r3", "r4", "r5", "r6", "r7", "r8", "r9", "r10", "r11", "ans", "r2new"],
       "每一轮还在的都算：留在第 0 轮的 4 张也在，排在第一次出现的位置；被同标题顶掉的 r2 不算")
    eq(x.rounds["r9"], 0, "留在第 0 轮的：记在第 0 轮（写回也写那一轮）")
    eq(x.rounds["r1"], 1, "带过去的：记在最近出现的那一轮")
    eq(x.rounds["ans"], 1, "新到的：记在第 1 轮")
    eq(x.records["r10"]?.collapsed, true, "状态照记录")
    // 别的卡写着 replaces 它（之后才到的）：不算；同一轮里本来就同标题的两张、一张带过去一张留下：都算
    let replacing = typed + [.init(user: false, text: "```tapkite\n" + #"{"id":"r9b","type":"object","title":"新的第九件","replaces":"r9","rows":[{"title":"z"}]}"# + "\n```")]
    check(!AICardReplay.collect(replacing, states: [:]).cards.map(\.id).contains("r9"), "之后到的卡写着 replaces r9：r9 不算")
    let twins = "```tapkite\n[" + ((1...9).map { #"{"id":"t\#($0)","type":"object","title":"同名","rows":[{"title":"x"}]}"# }).joined(separator: ",") + "]\n```"
    eq(AICardReplay.collect([.init(user: true, text: "q"), .init(user: false, text: twins), .init(user: true, text: "再问")], states: [:]).cards.count, 9,
       "同一轮里同标题的 9 张、一张留在上一轮：9 张都算")
    // 只有一轮的记录：collect 和 replay 一样
    eq(AICardReplay.collect(base, states: rec).cards.map(\.id), AICardReplay.replay(base, states: rec).cards.map(\.id), "只有一轮：collect = replay")

    // 设置页按了交回 Agent 的按钮、对话没开着：按记录查那张卡（不在最后一轮的也找得到）
    check(AICardReplay.latest("r9", in: tr).map { $0.id == "r9" && $0.state === tr[0].states["r9"] } == true, "留在第 0 轮的 r9：找得到（第 0 轮那张）")
    check(AICardReplay.latest("r1", in: tr).map { $0.state === tr[1].states["r1"] } == true, "带过去的：取最近那轮的")
    check(AICardReplay.latest("nope", in: tr) == nil, "没有的：nil")
}

section("从记录重放：一轮里拍过板后又被更新的卡（更正卡）") {
    let v = { (body: String) in #"{"id":"cal","type":"confirm","title":"把周会挪到周四？","body":""# + body + #"","actions":[{"title":"挪","do":"agent","style":"primary"}]}"# }
    // 先原地更新了一次（你还没点），点了「挪」以后又更新：外壳在第 3 次 put 上出更正卡（记下「落过 2 次之后」）
    let turns: [AICardReplay.Turn] = [.init(user: true, text: "周会挪一下"),
                                      .init(user: false, text: "```tapkite\n[" + [v("看了日历"), v("周四下午都空"), v("挪好了，发了通知")].joined(separator: ",") + "]\n```")]
    func rec(after: Int?, fix: String = "cal-fix") -> [String: AICardStateRecord] {
        let s = AICardState(); s.done = ["a0"]; s.usedAt = Date(timeIntervalSince1970: 1_800_000_000); s.stale = true
        if let after { s.fixedBy = (fix, after) }
        return ["0/cal": AICardStateRecord(s)]
    }
    let r = AICardReplay.rounds(turns, states: rec(after: 2))[0]
    eq(r.order, ["cal", "cal-fix"], "更正卡出在记下的那一次 put 上")
    check(r.cards["cal"]?.body == "周四下午都空" && r.cards["cal-fix"]?.body == "挪好了，发了通知" && r.states["cal"]?.version == 2,
          "之前那次照常原地换（拍板前的事）；过时的是拍板时那一版")
    let r1 = AICardReplay.rounds(turns, states: rec(after: 1))[0]
    check(r1.cards["cal"]?.body == "看了日历" && r1.cards["cal-fix"]?.body == "挪好了，发了通知" && r1.states["cal-fix"]?.version == 2,
          "记的是第 1 次之后：第 2 次就出更正卡，第 3 次改的是更正卡")
    eq(AICardReplay.rounds(turns, states: rec(after: 2, fix: "cal-fix7"))[0].order, ["cal", "cal-fix7"], "更正卡的 id 照记的")
    // 旧记录：最后是拍过板、被顶掉的过时，但记录里有别的卡写着 replaces 它 → 那是 Agent 自己顶掉的，不推更正卡
    let replaced: [AICardReplay.Turn] = turns + [.init(user: false, text: "```tapkite\n" + #"{"id":"cal2","type":"object","title":"新的周会时间","replaces":"cal"}"# + "\n```")]
    let rr = AICardReplay.rounds(replaced, states: rec(after: nil))[0]
    check(rr.order == ["cal", "cal2"] && rr.cards["cal"]?.body == "挪好了，发了通知", "旧记录、被别的卡 replaces 顶掉的：不推更正卡（照常原地换）")
    // 撤回标的过时（有原因）不是更正卡
    let dropped = { () -> [String: AICardStateRecord] in
        let s = AICardState(); s.done = ["a0"]; s.stale = true; s.staleNote = "不用挪了"
        return ["0/cal": AICardStateRecord(s)]
    }()
    eq(AICardReplay.rounds(turns, states: dropped)[0].order, ["cal"], "撤回标的过时（写着原因）：不推更正卡")
    // 判断本身
    let s = AICardState(); s.stale = true; s.done = ["a0"]; s.fixedBy = ("x-fix", 3)
    let fixRec = AICardStateRecord(s)
    eq(AICardReplay.recordedFix(fixRec, id: "x", puts: 3, replaced: false, taken: { _ in false }), "x-fix", "记着的那一次：出")
    eq(AICardReplay.recordedFix(fixRec, id: "x", puts: 2, replaced: false, taken: { _ in false }), nil, "不是那一次：不出")
    eq(AICardReplay.recordedFix(fixRec, id: "x", puts: 3, replaced: false, taken: { $0 == "x-fix" }), "x-fix2", "记的 id 被占了：照常取下一个")
    eq(AICardReplay.recordedFix(nil, id: "x", puts: 1, replaced: false, taken: { _ in false }), nil, "没记录：不出")
    let plain = AICardState(); plain.stale = true
    eq(AICardReplay.recordedFix(AICardStateRecord(plain), id: "x", puts: 1, replaced: false, taken: { _ in false }), nil, "旧记录、过时但没拍过板：不推")
    // 记录存取：两样跟着走，没有更正卡的不多记
    let back = try? JSONDecoder().decode(AICardStateRecord.self, from: JSONEncoder().encode(fixRec))
    check(back == fixRec && back?.fixedBy == "x-fix" && back?.fixedAfter == 3, "存取往返")
    let applied = AICardState(); fixRec.apply(to: applied)
    check(applied.fixedBy?.id == "x-fix" && applied.fixedBy?.after == 3, "放回状态")
    AICardStateRecord(AICardState()).apply(to: applied)
    check(applied.fixedBy == nil && AICardStateRecord(AICardState()).isEmpty, "空的记录放回去就清掉；什么都没做过的照旧不记")
    eq(AICardReplay.replacedIDs(["```tapkite\n" + #"{"id":"b","type":"object","title":"B","replaces":"a"}"# + "\n```", "没有卡"]), ["a"], "写着 replaces 的 id")
}

section("TapKite 卡片和半截流式围栏") {
    let id = UUID()
    eq(AICardProtocol.conversationLink(id), "tapkite://conversation/\(id)", "只生成新链接")
    for tag in ["tapkite", "TapKite"] {
        let link = "\(tag)://conversation/\(id)"
        check(AICardLinks.isLink(link), "内部链接不交给浏览器")
        eq(AICardProtocol.conversationID(fromLink: link), id, "继续原对话")
        eq(AICardProtocol.conversationID(fromLink: link + "/extra"), nil, "仍然拒绝多余路径")
        let block = "```\(tag)\n{\"op\":\"drop\",\"id\":\"a\"}\n```"
        eq(AICardReplay.tapkiteBlocks(in: "前文\n" + block), [block], "回放时保留原块")
        for lead in ["", "完成。"] {
            let stream = AICardStream()
            for n in 0...tag.count {
                eq(stream.feed(lead + "```" + tag.prefix(n)).prose, lead, "隐藏正在生成的标签 \(tag.prefix(n))")
            }
            eq(stream.finish(lead + block).ops, [.drop(id: "a", why: nil)], "行首和行尾均能解析 \(tag)")
        }
        eq(AICardProtocol.split("```\(tag)ger\n{}\n```").ops.count, 0, "不误认相似标签")
    }
    check(!AICardLinks.isLink("tapkites://conversation/\(id)"), "外部协议不会被内部接管")
}

section("解析：没写年的日期按给的「现在」算") {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    func event(_ year: Int, _ date: String) -> AICardEvent? {
        let now = cal.date(from: DateComponents(year: year, month: 6, day: 15, hour: 12))!
        guard case .put(let c)? = AICardProtocol.parseBlock(#"{"id":"e","type":"event","title":"会","date":"\#(date)"}"#, now: now).first else { return nil }
        return c.event
    }
    eq(event(2026, "11-26")?.weekday, "周四", "2026 年的 11-26")
    eq(event(2027, "11-26")?.weekday, "周五", "2027 年的 11-26：同一句话，年不同星期不同")
    eq(event(2027, "2026-11-26")?.weekday, "周四", "写了年的照写的算")
    eq(event(2027, "2月29日"), AICardEvent(title: "会", month: "2月", day: "29", weekday: "周一"), "2 月 29 日没有这一天时照日历往后推")
    eq(event(2026, "13-40"), nil, "不像日期：没有日期卡的内容")
}

section("校验：是哪种卡、少了的补上") {
    func json(_ s: String) -> CardJSON { CardJSONParser.parseAll(s).values.first ?? .null }
    func kind(_ s: String) -> String {
        do { return try AICardCheck.type(of: json(s)).rawValue } catch let e as AICardCheck.Bad { return "✗ " + e.reason } catch { return "?" }
    }
    eq(kind(#"{"type":"event"}"#), "event", "写了认识的")
    eq(kind(#"{"type":"TODO"}"#), "list", "别名、大小写")
    eq(kind(#"{"type":"table","rows":[{"title":"a"}]}"#), "object", "不认识的 type：看内容猜")
    eq(kind(#"{"type":"poster","html":"<b>a</b>"}"#), "view", "不认识的 type 但带着画布")
    eq(kind(#"{"options":["a"]}"#), "choice", "没写 type：看内容猜")
    eq(kind(#"{"type":"poster"}"#), "✗ 不认识的卡片类型「poster」", "猜不出：说哪里不对")
    eq(kind(#"{"title":"a"}"#), "✗ 卡片缺少 type", "什么都没有")
    var c = AICard(id: "c", type: .confirm, title: "发邮件")
    c.actions = [AICardAction(title: "不用了", kind: .deny)]
    let done = AICardCheck.finished(c)
    eq(done.actions.map(\.title), ["确认", "不用了"], "确认卡没有能同意的按钮：补一个放最前面")
    eq(done.actions[0].say, "用户确认了「发邮件」：照卡片上写的做", "补的按钮交回去的话")
    c.actions = [AICardAction(title: "好", kind: .allow)]
    eq(AICardCheck.finished(c), c, "有「同意」的不补")
    var d = AICard(id: "d", type: .draft, title: "回复")
    d.tones = [AICardTone(name: "正式", text: "您好"), AICardTone(name: "轻松", text: "嗨")]
    d.defaultTone = 5
    eq(AICardCheck.finished(d).defaultTone, 0, "默认语气超出范围：第一种")
    d.defaultTone = 1
    eq(AICardCheck.finished(d), d, "在范围里的不动")
}

section("合并更新：put / drop / status / resolve / close 各自落到卡片上") {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    func round(_ ops: [AICardOp]) -> AICardReplay.Round {
        let r = AICardReplay.Round()
        AICardMerge.apply(ops, rounds: [r], now: now) { _, _, _ in nil }
        return r
    }
    var a = AICard(id: "a", type: .confirm, title: "发出去？")
    a.actions = [AICardAction(title: "再想想", kind: .local), AICardAction(title: "发", kind: .agent, style: .primary)]
    var a2 = a; a2.body = "改了一句"
    var pick = AICard(id: "p", type: .choice, title: "哪天")
    pick.options = [AICardOption(title: "周三"), AICardOption(title: "周四", actions: [AICardAction(title: "就这天", kind: .agent)])]
    let info = AICard(id: "i", type: .object, title: "结果")

    let r1 = round([.put(a), .put(a2)])
    eq(r1.order, ["a"], "没拍过板：原地换")
    check(r1.cards["a"] == a2 && r1.states["a"]?.version == 2 && r1.states["a"]?.history.map(\.card) == [a] && r1.states["a"]?.puts == 2, "记版本、留旧的、数 put")
    eq(r1.states["a"]?.updatedAt, now, "时间是给的那个")

    let r2 = round([.put(a), .status(id: "a", ok: true, line: " 发了 "), .put(a2)])
    eq(r2.states["a"]?.statusLine, "发了", "status：结果写上")
    eq(r2.order, ["a"], "回报不带按钮、没有在办的：不算拍过板，照样原地换")
    let r3 = round([.put(a), .status(id: "a#a1", ok: true, line: nil), .put(a2)])
    check(r3.states["a"]?.done == ["a1"] && r3.states["a"]?.stale == true, "status 带按钮：按过了；又来新版 → 旧的过时")
    check(r3.order == ["a", "a-fix"] && r3.alias["a"] == "a-fix" && r3.cards["a-fix"]?.replaces == "a", "追加更正卡，之后的旧 id 都算它")
    let r4 = round([.put(a), .status(id: "a#a1", ok: false, line: nil)])
    check(r4.states["a"]?.failed == "没成功" && r4.states["a"]?.failedKey == "a1", "没办成：记是哪个按钮、写没成功")

    eq(round([.put(info), .drop(id: "i", why: nil)]).states["i"]?.dropped, "不再需要", "drop：没写原因的补一句")
    let r5 = round([.put(a), .status(id: "a#a1", ok: true, line: nil), .drop(id: "a", why: "取消了")])
    check(r5.states["a"]?.dropped == nil && r5.states["a"]?.stale == true && r5.states["a"]?.staleNote == "取消了", "拍过板的撤回：只标过时")

    let r6 = round([.put(pick), .resolve(id: "p", pick: "2", line: nil)])
    check(r6.states["p"]?.picked?.option == 1 && r6.states["p"]?.done == ["o1:0"] && r6.states["p"]?.usedLine == "对话里定了" && r6.states["p"]?.usedAt == now, "resolve：按序号选、收进用过的")
    eq(round([.put(pick), .resolve(id: "p", pick: "周三", line: "定周三")]).states["p"]?.picked?.option, 0, "resolve：按标题选")
    eq(round([.put(a), .resolve(id: "a", pick: nil, line: nil)]).states["a"]?.done, ["a1"], "resolve：别的卡记主按钮按过")

    let r7 = round([.put(info), .close(id: "i", line: " "), .close(id: "i", line: "上线了")])
    check(r7.states["i"]?.ended == true && r7.states["i"]?.usedLine == nil, "close：结束了；已经结束的不再改")
    let r8 = round([.plan([(id: "x", title: "看天气")]), .progress(id: "a", line: "在做"), .invalid(raw: "", reason: ""), .drop(id: "没有", why: nil), .status(id: "没有", ok: true, line: nil)])
    check(r8.order.isEmpty && r8.states.isEmpty, "plan / progress / 看不懂的 / 没有这张卡的：什么都不动")
}

section("画布的桥：页面发来的消息收不收、tapkite.act 放不放行") {
    func act(_ id: String) -> [String: Any] { ["t": "act", "id": id] }
    var box = AICanvasInbox(), g = AICanvasGesture()
    g.ended(at: 100)
    eq(box.receive(act("go"), live: true, mainFrame: true, gesture: g, now: 100), .rejectedAct("go"), "用户没点过：页面自己调的，拦下")
    g.began(at: 98.9)
    eq(box.receive(act("go"), live: true, mainFrame: true, gesture: g, now: 100), .rejectedAct("go"), "点过已经超过 1 秒：拦下")
    g.ended(at: 99)
    eq(box.receive(act("go"), live: true, mainFrame: true, gesture: g, now: 100), .act("go"), "按得久、1 秒内刚松手：放行")
    eq(box.receive(act("go"), live: true, mainFrame: true, gesture: g, now: 100), .rejectedAct("go"), "一次点击只算一次")
    g.began(at: 99.5)
    eq(box.receive(act("go"), live: true, mainFrame: true, gesture: g, now: 100), .act("go"), "又点了一次：再放行")
    g.ended(at: 99.6)
    eq(box.receive(act("no"), live: true, mainFrame: true, gesture: g, now: 100), .rejectedAct("no"), "按下时放行过一个：同一次点击松手时再调别的按钮，拦下")
    g.began(at: 99.7)
    eq(box.receive(act("go"), live: true, mainFrame: false, gesture: g, now: 100), nil, "子框架里调的不收")
    eq(box.receive(act("go"), live: false, mainFrame: true, gesture: g, now: 100), nil, "自检时不执行")
    eq(box.acts, ["go", "no"], "主框架里调过哪几个都记着，同一个只记一次（自检报告用）")
    eq(box.receive(["t": "nav", "what": "open"], live: true, mainFrame: true, gesture: g, now: 100), .navigation, "开新窗口：记一次")
    for bad: Any in ["act", ["t": "eval", "id": "x"], ["id": "x"], ["t": "act"], ["t": "act", "id": 3]] {
        eq(box.receive(bad, live: true, mainFrame: true, gesture: g, now: 100), nil, "别的消息都不认：\(bad)")
    }
    eq(box.acts, ["go", "no"], "不认的不算调过")
    for i in 0..<500 { _ = box.receive(act("loop\(i % 100)"), live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1) }
    _ = box.receive(act(String(repeating: "x", count: 5000)), live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    eq(box.acts.count, 32, "页面循环调：最多记 32 个")
    var long = AICanvasInbox()
    _ = long.receive(act(String(repeating: "x", count: 5000)), live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    eq(long.acts.first?.count, 160, "一个最多记 160 字")
    g.began(at: 100)
    eq(box.receive(act("loop99"), live: true, mainFrame: true, gesture: g, now: 100), .act("loop99"), "记满了：用户点的照样放行")
    for i in 0..<12 {
        _ = box.receive(["t": i % 2 == 0 ? "err" : "console", "msg": "错 \(i)", "line": i], live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1)
        _ = box.receive(["t": "csp", "uri": "https://a.com/\(i)"], live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    }
    _ = box.receive(["t": "err", "msg": "错 0", "line": 9], live: false, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    check(box.errors.count == 8 && box.errors[0] == ("错 0", 0) && box.errors[3].1 == 3, "报错去重、最多记 8 条")
    eq(box.blocked.count, 8, "被拦的请求最多记 8 条")
    var csp = AICanvasInbox()
    _ = csp.receive(["t": "csp", "uri": "inline", "dir": "script-src"], live: true, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    _ = csp.receive(["t": "csp", "uri": String(repeating: "u", count: 500)], live: true, mainFrame: true, gesture: AICanvasGesture(), now: 1)
    check(csp.blocked[0] == "内联代码（script-src）" && csp.blocked[1].count == 160, "内联代码写是哪条；地址截到 160 字")
}

section("画布自检：量到的和截图上有没有问题") {
    let size = CGSize(width: 100, height: 50)
    func text(_ s: String, _ r: [Double], _ color: String = "rgb(255, 255, 255)", fs: Double = 12) -> [String: Any] {
        ["s": s, "r": [r.map { NSNumber(value: $0) }], "c": color, "o": 1, "fs": fs]
    }
    func page(_ texts: [[String: Any]] = [], sh: Double = 50, sw: Double = 100) -> AICanvasLook.Page {
        AICanvasLook.Page(["W": 100, "H": 50, "sh": sh, "sw": sw, "texts": texts, "chars": texts.count], size: size)
    }
    let run = AICanvasLook.runProblems(errors: [("x is not defined", 3), ("无行号", 0)], blocked: ["https://a.com"], called: ["go", "go", "ok"], declared: ["ok"])
    eq(run.map(\.detail), ["脚本报错：x is not defined（第 3 行）", "脚本报错：无行号", "请求被拦：https://a.com", "调了没声明的 tapkite.act('go')"], "跑的时候的问题：先后、去重")
    eq(run.map(\.kind), [.scriptError, .scriptError, .blocked, .undeclaredAct], "种类")
    eq(AICanvasLook.sizeProblems(page(sh: 58, sw: 102)), [], "超高 8pt、超宽 2pt 以内不算")
    eq(AICanvasLook.sizeProblems(page(sh: 59, sw: 103)).map(\.detail), ["超高：内容高 59pt，画布只有 50pt", "超宽：内容宽 103pt，画布只有 100pt"], "再多就报")
    let none = AICanvasLook.Page([:], size: size)
    check(none.W == 100 && none.H == 50 && none.sh == 50 && none.sw == 100 && none.texts.isEmpty && none.chars == 0, "没量到：按画布大小算")

    /// 画一张截图（左上角起的方块），合成在深色底上
    func shot(_ rects: [CGRect]) -> AICanvasPixels? {
        guard let ctx = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        for r in rects { ctx.fill(CGRect(x: r.minX, y: 50 - r.maxY, width: r.width, height: r.height)) }
        return ctx.makeImage().flatMap { AICanvasPixels($0, background: CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)) }
    }
    guard let blank = shot([]), let drawn = shot([CGRect(x: 60, y: 5, width: 20, height: 20)]) else { check(false, "截图造不出来"); return }
    func look(_ p: AICanvasLook.Page, _ px: AICanvasPixels, oversize: Bool = false) -> [AICanvasProblem.Kind] {
        AICanvasLook.lookProblems(p, px, scale: 1, oversize: oversize).map(\.kind)
    }
    eq(look(page(), blank), [.blank], "一片纯色：空白")
    eq(look(page(), drawn), [], "画了东西")
    eq(look(page([text("看得清", [5, 5, 30, 12])]), drawn), [], "深底白字")
    eq(look(page([text("看不清", [5, 5, 30, 12], "rgb(40, 40, 40)")]), drawn), [.lowContrast], "深底深字")
    eq(look(page([text("一", [5, 5, 30, 12]), text("二", [10, 8, 30, 12])]), drawn), [.textOverlap], "压在一起")
    eq(look(page([text("出去了", [80, 30, 30, 12])]), drawn), [.textClipped], "超出边缘")
    eq(look(page([text("出去了", [80, 30, 30, 12])]), drawn, oversize: true), [], "超宽已经报过：不重复")
    check(abs(AICanvasLook.contrast((1, 1, 1), (0, 0, 0)) - 21) < 0.01 && AICanvasLook.contrast((0.5, 0.5, 0.5), (0.5, 0.5, 0.5)) == 1, "对比度：黑白 21，同色 1")
    check(CanvasText.parse("rgba(255, 0, 0, 0.4)").map { $0 == (1, 0, 0, 0.4) } == true && CanvasText.parse("color(srgb 1 0.5 0 / 0.4)").map { $0 == (1, 0.5, 0, 0.4) } == true
          && CanvasText.parse("url(#g)") == nil, "颜色几种写法；渐变认不了")
}

section("卡片上的按钮此刻写什么、能不能按") {
    typealias R = AICardViewRules
    let id = UUID()
    let send = AICardAction(title: "发送", kind: .agent, style: .primary, busy: "发送中…", done: "已发送")
    let local = AICardAction(title: "先不发", kind: .local, style: .tertiary)
    let open = AICardAction(title: "打开", kind: .open, url: "message://", done: "已打开")
    let copy = AICardAction(title: "复制", kind: .copy, text: "x", done: "已复制")
    let resume = AICardAction(title: "接着办", kind: .open, style: .primary, url: AICardProtocol.resumeLink(id))
    let dismiss = AICardAction(title: "不用了", kind: .open, style: .tertiary, url: AICardProtocol.dismissLink(id))
    let nav = AICardAction(title: "打开对话", kind: .open, style: .tertiary, url: AICardProtocol.conversationLink(id))
    var c = AICard(id: "c", type: .list, title: "清单")
    c.actions = [send, local, open, copy]
    c.rows = [AICardRow(title: "一", actions: [resume, dismiss, nav]), AICardRow(title: "二", actions: [send])]
    func st(_ f: (AICardState) -> Void = { _ in }) -> AICardState { let s = AICardState(); f(s); return s }
    func face(_ key: String, _ s: AICardState, _ stage: R.Stage = .init()) -> AICardButtonFace { R.button(key, c.action(for: key)!, c, s, stage) }
    func link(_ kind: AICardLinkMark.Kind, undo: String? = nil, undoFailed: String? = nil) -> AICardLinkMark {
        AICardLinkMark(kind: kind, line: "结果", undo: undo, undoFailed: undoFailed)
    }

    eq(face("a0", st()), AICardButtonFace(look: .primary, shown: "发送", busy: false, enabled: true, dim: false), "没动过：主按钮、能按")
    eq(face("a1", st()).look, .tertiary, "只有字的")
    let busy = st { $0.busy = ["a0"] }
    eq(face("a0", busy), AICardButtonFace(look: .primary, shown: "发送中…", busy: true, enabled: false, dim: false), "在办：转圈、写在办什么、不能再按")
    check(!face("a1", busy).enabled && face("a2", busy).enabled && face("a3", busy).enabled, "卡片级的在办：别的按钮等着，打开 / 复制照样能按")
    check(!face("r1:0", busy).enabled, "卡片级的在办：行里的也等着")
    let rowBusy = st { $0.busy = ["r1:0"] }
    check(face("r0:0", rowBusy).enabled && !face("r1:0", rowBusy).enabled && !face("a0", rowBusy).enabled, "行里的在办：不挡别的行，挡卡片级的")
    let done = st { $0.done = ["a0", "a2", "a3"] }
    eq(face("a0", done), AICardButtonFace(look: .done, shown: "已发送", busy: false, enabled: false, dim: false), "办完了：写办好了什么、不能再按")
    check(face("a2", done).enabled && face("a3", done).enabled && face("a2", done).shown == "已打开", "打开 / 复制办完还能再按")
    eq(face("a2", st { $0.missing = ["a2"] }), AICardButtonFace(look: .normal, shown: "找不到了", busy: false, enabled: false, dim: true), "文件不在了")
    eq(face("a0", st(), .init(readOnly: true)), AICardButtonFace(look: .primary, shown: "发送", busy: false, enabled: false, dim: true), "只读：变灰、不能按")
    eq(face("a0", st(), .init(sessionless: true)), AICardButtonFace(look: .primary, shown: "发送", busy: false, enabled: false, dim: true, toolTip: "到对话里继续"), "没接着会话：交回 Agent 的灰掉")
    check(face("a0", st(), .init(sessionless: true, canHandOff: true)).enabled && face("a2", st(), .init(sessionless: true)).enabled, "有人接就能按；打开照常")

    let failed = st { $0.failed = "没连上"; $0.busy = ["a0"]; $0.failedKey = "a0" }
    eq(face("a0", failed), AICardButtonFace(look: .failed, shown: "重试", busy: false, enabled: true, dim: false), "没办成：重试、能按")
    eq(R.failedKey(c, st { $0.failed = "x" }, lastFired: "a1"), "a1", "不知道是哪个：最近按的那个")
    eq(R.failedKey(c, st { $0.failed = "x" }, lastFired: nil), "a0", "也没按过：底部的主按钮")
    eq(R.failedKey(c, st(), lastFired: "a1"), nil, "没失败")

    let linked = st { $0.links = ["r0:0": link(.done), "r0:1": link(.settled, undo: "tapkite://undo/1")] }
    eq(face("r0:0", linked).look, .handed, "接着办交出去了：在办的样子")
    eq(face("r0:1", linked), AICardButtonFace(look: .done, shown: "结果", busy: false, enabled: false, dim: false), "TapKite 自己办成的：写结果、不能再按")
    check(face("r0:0", st { $0.links = ["r0:0": link(.failed)] }).enabled, "TapKite 自己没办成：照旧能按")

    // 点了「不用了」
    let gone = st { $0.links = ["r0:1": link(.settled, undo: "tapkite://undo/1", undoFailed: "撤销没成")] }
    let row = R.row(0, c.rows[0], c, gone, .init())
    check(row.settled && row.buttons.map(\.key) == ["r0:0", "r0:2"], "了结了：那个按钮从右边拿掉")
    check(!row.buttons[0].face.enabled && row.buttons[0].face.dim && row.buttons[0].face.look == .tertiary, "取消了的行：接着办灰掉")
    check(row.buttons[1].face.enabled && !row.buttons[1].face.dim, "取消了的行：打开对话照旧能点")
    eq(row.notes.map(\.text), ["结果", "撤销没成"], "行里写结果和撤销没成的原因")
    check(row.notes[0].undo?.key == "r0:1" && !row.notes[0].failed && row.notes[1].failed && row.notes[1].undo == nil, "结果后面跟撤销")
    check(R.row(0, c.rows[0], c, gone, .init(readOnly: true)).notes[0].undo == nil, "只读：不给撤销")
    let broken = R.row(0, c.rows[0], c, st { $0.links = ["r0:0": link(.failed)] }, .init())
    check(broken.buttons.count == 3 && broken.notes == [.init(text: "结果", failed: true)] && !broken.settled, "没办成：按钮留着、行里写原因")
    check(R.dismissed([("a0", dismiss)], st { $0.links = ["a0": link(.settled)] }) && !R.dismissed([("a0", send)], st { $0.links = ["a0": link(.settled)] }), "只有「不用了」算取消")
    check(R.undo("a0", st { $0.links = ["a0": link(.done, undo: "u")] }, readOnly: false) != nil
          && R.undo("a0", st { $0.links = ["a0": link(.done)] }, readOnly: false) == nil
          && R.undo("a0", st { $0.links = ["a0": link(.done, undo: "u")]; $0.usedAt = Date() }, readOnly: false) == nil, "底部的撤销：能撤销、卡片没用完才给")
}

section("卡片标题旁的灰字、琥珀催不催、下面几行小字") {
    typealias R = AICardViewRules
    func st(_ f: (AICardState) -> Void = { _ in }) -> AICardState { let s = AICardState(); f(s); return s }
    var draft = AICard(id: "d", type: .draft, title: "草稿", note: "刚刚")
    draft.tones = [AICardTone(name: "正式", text: "a"), AICardTone(name: "", text: "b")]
    eq(R.note(draft, st(), canvasNote: nil, previousRound: false), "语气：正式", "草稿写语气")
    eq(R.note(draft, st { $0.tone = 1 }, canvasNote: nil, previousRound: false), "刚刚", "语气没名字：照旧")
    eq(R.toneIndex(draft, st { $0.tone = 9 }), nil, "没有这种语气")
    var pick = AICard(id: "c", type: .choice, title: "挑", note: "都空")
    pick.options = [AICardOption(title: "一", actions: [AICardAction(title: "发", kind: .agent)]), AICardOption(title: "二", recommended: true)]
    eq(R.note(pick, st { $0.picked = (0, 0) }, canvasNote: nil, previousRound: true), "上一轮 · 已执行", "拍过板、上一轮的")
    eq(R.note(pick, st { $0.talked = true }, canvasNote: nil, previousRound: false), "已在对话里说了", "直接在对话里说了")
    eq(R.note(AICard(id: "v", type: .view, title: "图"), st(), canvasNote: "在改", previousRound: false), "在改", "画布自检的进度")
    eq(R.note(AICard(id: "e", type: .event, title: "x"), st(), canvasNote: nil, previousRound: true), "上一轮", "本来没字")
    check(R.openOption(pick, st()) == 1 && R.openOption(pick, st { $0.selected = -1 }) == -1, "展开推荐的；都收起")
    let stopped = st { $0.picked = (0, 0); $0.failed = "停下了"; $0.failedKey = "o0:0" }
    eq(R.retryAfterPick(pick, stopped, .init())?.key, "o0:0", "拍过板没办成：补一个重试")
    check(R.retryAfterPick(pick, stopped, .init(readOnly: true)) == nil && R.retryAfterPick(pick, st { $0.failed = "x" }, .init()) == nil, "只读、没拍过板：不补")

    var ask = AICard(id: "q", type: .confirm, title: "发？")
    ask.actions = [AICardAction(title: "发", kind: .agent)]
    check(R.waits(ask, st(), .init()) && R.waits(ask, st(), .init(sessionless: true, canHandOff: true)), "等你拍板：琥珀")
    check(!R.waits(ask, st { $0.done = ["a0"] }, .init()) && !R.waits(ask, st { $0.busy = ["a0"] }, .init()) && !R.waits(ask, st { $0.stale = true }, .init())
          && !R.waits(ask, st { $0.talked = true }, .init()) && !R.waits(ask, st(), .init(readOnly: true)) && !R.waits(ask, st(), .init(sessionless: true))
          && !R.waits(pick, st(), .init()), "拍过、在办、过时、说过了、只读、没人接、不是确认卡：不催")
    check(R.canIgnore(st(), ignorable: true, readOnly: false) && !R.canIgnore(st(), ignorable: false, readOnly: false) && !R.canIgnore(st { $0.busy = ["a0"] }, ignorable: true, readOnly: false)
          && !R.canIgnore(st { $0.deckPending = "a0" }, ignorable: true, readOnly: false), "忽略：能忽略、没在办、没拍过才画")
    check(R.needsConversation(ask, st(), .init(sessionless: true)) && !R.needsConversation(ask, st(), .init(sessionless: true, canHandOff: true)) && !R.needsConversation(ask, st(), .init()), "没人接：到对话里继续")

    check(R.pending(st()) == nil && R.pending(st { $0.pendingDrop = "取消了" })?.text == "这张撤回了：取消了", "顶上一条：撤回")
    let two = R.pending(st { $0.pendingCard = ask; $0.pendingChanges = [("时间", "三", "周四"), ("地点", "a", "b")] })
    check(two?.text == "有更新：周四 等 2 处" && two?.action == "换上", "顶上一条：新版")
    eq(R.pending(st { $0.pendingCard = ask })?.text, "有更新：内容变了", "说不出哪变了")
    eq(R.linkFailures(st { $0.links = ["a1": AICardLinkMark(kind: .failed, line: "二"), "a0": AICardLinkMark(kind: .done, line: "成了", undoFailed: "一"), "r0:0": AICardLinkMark(kind: .failed, line: "行里的")] }),
       ["一", "二"], "没办成的原因：行里的不算，按先后")
    eq(R.retryNote(st { $0.retryNote = "2 秒后重试" }, readOnly: false), "2 秒后重试", "等着自动重试")
    check(R.retryNote(st { $0.retryNote = "x" }, readOnly: true) == nil && R.retryNote(st { $0.retryNote = "x"; $0.busy = ["a0"] }, readOnly: true) == "x"
          && R.retryNote(st { $0.retryNote = "x"; $0.failed = "y" }, readOnly: false) == nil, "只读的只在还在办时写；失败了写失败的原因")
    eq(R.failure(st { $0.failed = "没连上"; $0.retried = 3 }), "没连上 · 自动重试了 3 次", "失败的原因")
    check(R.failure(st { $0.failed = ""; }) == nil && R.failure(st { $0.failed = "x"; $0.stale = true }) == nil, "没原因、过时了：不写")
}

section("「用过的」一行写什么") {
    var c = AICard(id: "c", type: .choice, title: "挑")
    c.options = [AICardOption(title: "一", actions: [AICardAction(title: "发", kind: .agent, done: "发了")])]
    c.actions = [AICardAction(title: "记一笔", kind: .local)]
    func line(_ f: (AICardState) -> Void) -> String? { let s = AICardState(); f(s); return AIUsedItem(card: c, state: s).line }
    eq(line { $0.usedLine = "约了周四"; $0.picked = (0, 0) }, "约了周四", "写好的那句")
    eq(line { $0.picked = (0, 0) }, "发了", "拍的那一个")
    eq(line { $0.done = ["a0"] }, "记一笔", "按过的按钮")
    eq(line { $0.done = ["a0"]; $0.stale = true }, "记一笔 · 后来有更正", "过时了")
    eq(line { $0.stale = true; $0.staleNote = "取消了" }, "取消了", "过时的原因")
    check(line { $0.ignored = true } == "忽略了" || line { $0.ignored = true } == "关掉了", "忽略 / 关掉")
    eq(line { $0.usedLine = "约了"; $0.ended = true }, "已结束 · 约了", "结束了")
    eq(line { _ in }, nil, "什么都没有")
}

print(failed == 0 ? "\n全部通过：\(passed) 项" : "\n失败 \(failed) 项（通过 \(passed) 项）")
exit(failed == 0 ? 0 : 1)
