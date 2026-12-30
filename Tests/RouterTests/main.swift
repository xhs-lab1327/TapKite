// 意图判断用例：正文不能被误判成指令
import Foundation

let cases: [(String, String)] = [
    ("清空。", "清空"), ("删掉刚才那句", "删掉刚才那句"), ("删除三个字", "删除 3 个字"), ("删掉5个字", "删除 5 个字"),
    ("撤销", "撤销"), ("换行。", "换行"), ("发送", "发送"), ("全选", "全选"),
    ("帮我看看这个报错然后发送", "输入并发送"), ("今天下午开会，并发送", "输入并发送"),
    ("把明天改成后天", "把「明天」改成「后天」"), ("将会议时间改为三点", "把「会议时间」改成「三点」"),
    ("把这段话翻译成英文", "改写：把这段话翻译成英文"), ("帮我把语气改得礼貌一点", "改写：帮我把语气改得礼貌一点"),
    ("润色一下", "改写：润色一下"), ("整理成三条要点", "改写：整理成三条要点"),
    // 正文：不应当成指令
    ("我今天把文件发送给客户了", "输入"), ("清空购物车之后再下单", "输入"), ("明天下午三点开会", "输入"),
    ("这个功能需要支持撤销和重做", "输入"), ("输入 清空", "输入"), ("你帮我看一下这段代码哪里有问题", "输入"),
    ("把门关上", "输入"),
]
var fail = 0
var total = 0
for (input, expect) in cases {
    let got = VoiceIntentParser.parse(input).title
    let ok = got == expect
    total += 1
    if !ok { fail += 1 }
    print("\(ok ? "✅" : "❌") 「\(input)」→ \(got)\(ok ? "" : "（期望 \(expect)）")")
}
for (input, expect) in [("把测试删掉", "删除「测试」"), ("删除最后那个逗号", "删除「最后那个逗号」"), ("去掉了", "删除「了」"), ("删除三个字", "删除 3 个字"), ("删掉刚才那句", "删掉刚才那句")] {
    let got = VoiceIntentParser.parse(input).title
    total += 1; if got != expect { fail += 1 }
    print("\(got == expect ? "✅" : "❌") 「\(input)」→ \(got)")
}
for (input, expect) in [("改得礼貌一点", "改写：改得礼貌一点"), ("翻译成英文", "改写：翻译成英文"), ("帮我润色一下", "改写：帮我润色一下"), ("换个说法", "改写：换个说法"),
                        ("帮我看一下这段代码哪里有问题", "输入"), ("改成正式一点的语气", "改写：改成正式一点的语气")] {
    let got = VoiceIntentParser.parse(input).title
    total += 1; if got != expect { fail += 1 }
    print("\(got == expect ? "✅" : "❌") 「\(input)」→ \(got)")
}
for (input, expect) in [("删掉一行", "删除 1 行"), ("删掉两行", "删除 2 行"), ("删除最后3行", "删除 3 行"), ("清空", "清空")] {
    let got = VoiceIntentParser.parse(input).title
    total += 1; if got != expect { fail += 1 }
    print("\(got == expect ? "✅" : "❌") 「\(input)」→ \(got)")
}
// 输入框里有选中的文字：「删除」「改成 X」针对选区；没有选区时照旧
for (input, sel, expect) in [("删除。", true, "删除选中的文字"), ("删掉", true, "删除选中的文字"), ("这段不要了", true, "删除选中的文字"),
                             ("改成后天", true, "把选中的文字改成「后天」"), ("把它换成明天下午", true, "把选中的文字改成「明天下午」"),
                             ("明天下午三点开会", true, "输入"), ("把明天改成后天", true, "把「明天」改成「后天」"), ("清空", true, "清空"),
                             ("删除", false, "输入"), ("清空", false, "清空"), ("改成后天", false, "改写：改成后天")] {
    let got = VoiceIntentParser.parse(input, hasSelection: sel).title
    total += 1; if got != expect { fail += 1 }
    print("\(got == expect ? "✅" : "❌") 「\(input)」\(sel ? "（有选区）" : "")→ \(got)")
}
print(fail == 0 ? "全部通过：\(total) 项" : "失败 \(fail) 项 / 共 \(total) 项")
exit(fail == 0 ? 0 : 1)
