// AICanvasReport.swift — 画布自检的报告：有哪些问题、发回 Agent 的话
import CoreGraphics
import Foundation

struct AICanvasProblem: Equatable {
    enum Kind: String, CaseIterable {
        case scriptError      // 脚本报错（window.onerror / 未处理的 Promise 拒绝 / console.error）
        case blocked          // 请求被 CSP 拦掉
        case overflow         // 超高 / 超宽
        case blank            // 截图几乎是一片纯色
        case lowContrast      // 文字和背景太接近
        case textOverlap      // 两段文字压在一起
        case textClipped      // 文字超出画布边缘
        case undeclaredAct    // 调了 bridge 里没有的 tapkite.act
        case hang             // 主线程卡住超过 1 秒
        case crashed          // 网页进程退出 / 加载失败
        case timeout          // 4 秒内没跑完

        /// 「在沙盒里跑一遍」查出来的（其余是「看一眼截图」查出来的）
        var isRunProblem: Bool { ![.blank, .lowContrast, .textOverlap, .textClipped].contains(self) }
    }
    var kind: Kind
    var detail: String
}

struct AICanvasReport {
    var problems: [AICanvasProblem] = []
    /// 截图（合成在画布底色上）；卡死、崩溃时没有
    var snapshot: CGImage?
    var snapshotPNG: Data?
    /// 画布大小（宽 × 声明的高）和内容实际的大小
    var size: CGSize = .zero
    var contentSize: CGSize = .zero
    var bytes = 0
    var duration: TimeInterval = 0
    /// 跑的时候调过的 tapkite.act（自检里不会执行）
    var acts: [String] = []
    /// 取消掉的导航 / 新窗口
    var blockedNavigations = 0

    var ok: Bool { problems.isEmpty }
    /// 出现过的问题种类（按先后，去重）
    var kinds: [AICanvasProblem.Kind] {
        var seen = Set<AICanvasProblem.Kind>()
        return problems.map(\.kind).filter { seen.insert($0).inserted }
    }
    /// 一句话：进度行和「图没画成」用
    var summary: String { problems.first.map { problems.count > 1 ? "\($0.detail) 等 \(problems.count) 处" : $0.detail } ?? "都对了" }

    /// 发回 Agent 的报告（中文、简短）。round = 这是第几轮改（nil = 不写轮数）
    func reportText(round: Int? = nil, of maxRounds: Int = 2) -> String {
        let w = Int(size.width), h = Int(size.height)
        guard !ok else { return "【画布自检】通过：在 \(w)×\(h)pt 的沙盒里跑了一遍，没报错、没超高、不是空白。" }
        var lines = ["【画布自检】你发的画布在 \(w)×\(h)pt 的沙盒里跑了一遍，有 \(problems.count) 个问题："]
        var hinted = Set<AICanvasProblem.Kind>()
        for (i, p) in problems.enumerated() {
            var s = "\(i + 1). \(p.detail)"
            if hinted.insert(p.kind).inserted { s += " —— " + Self.hint(p.kind) }
            lines.append(s)
        }
        var tail = "改好后重新发这张视图卡（完整的 html，id 不变）。"
        if let round { tail += "这是第 \(round) / \(maxRounds) 轮，\(maxRounds) 轮都不行就不显示这张图。" }
        lines.append(tail)
        return lines.joined(separator: "\n")
    }

    func reportText() -> String { reportText(round: nil) }

    static func hint(_ k: AICanvasProblem.Kind) -> String {
        switch k {
        case .scriptError: return "看一下变量名和执行顺序（脚本放在用到的元素后面）"
        case .blocked: return "画布不能联网：数据直接写进 html，图片用 data: 内联，不引用外部字体、脚本、样式"
        case .overflow: return "压缩内容或调大 height（最多 320）；宽度用 100% 或 viewBox 跟着画布走"
        case .blank: return "确认内容真的画出来了：别只在动画回调里画，别依赖外部资源"
        case .lowContrast: return "画布底是深色的，字用 var(--fg) / var(--fg2)，别用深色字"
        case .textOverlap: return "挪开其中一段，或者缩短文字"
        case .textClipped: return "留出边距，或者缩短文字"
        case .undeclaredAct: return "要么在 bridge 里声明它对应的动作，要么去掉这个调用"
        case .hang: return "去掉死循环或太重的计算"
        case .crashed: return "减少内存和计算量"
        case .timeout: return "减少计算量"
        }
    }
}
