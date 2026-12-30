// 后台整理写字用的几样：压成一行、引原话、日期的写法
import Foundation

enum DreamText {
    /// 这一轮的对话记录标题（来源账本里也记这一句）
    static func title(now: Date) -> String { "日报 · \(DreamDates.short(now))（\(DreamDates.weekday(now))）" }

    static let stampFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmm"; return f }()
    static let timeFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; return f }()
    static let shortFormatter: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()

    static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…（截断）" : s }

    /// 压成一行，超长截断。只用在三种地方：给模型看的材料和运行明细（排查用）、拿对话第一句当名字（全文就在那一件的「因为什么 / 你当时要的」里）、
    /// 链接上的名字（点了就是全文）。写进日报给人看的话不用它——用 whole（存全文）或 quote（引原话）
    static func line(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "…" : t
    }

    /// 压成一行、不截：写进日报的话（关键的话、今天的关键变化、做了什么、结果和收益……）都存全文，
    /// 长了由卡片和页面折起来、给「展开」，不在这里截成半句加一个点不开的省略号
    /// 卡片上的字、文档里一件一行的全文、开头那几行关键的话也都用它
    static func whole(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    }

    /// 引一段原话（你说的那句、助手最后的回答）最多引多少字：原话可能上千字（贴进来的文档），不整段搬进日报
    static let quoteLimit = 300

    /// 引一段原话：引得完的原样；引不完的引到 n 字，写明后面还有多少字（全文在那次对话里），不留一个点不开的「…」
    static func quote(_ s: String, _ n: Int = quoteLimit) -> String {
        let t = whole(s)
        return t.count > n ? String(t.prefix(n)) + "……（后面还有 \(t.count - n) 字）" : t
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
