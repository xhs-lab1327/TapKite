// AgentCapsuleRules.swift — 输入胶囊的纯规则：右端的钮是什么、长什么样，「＋」和「指一处」亮不亮，各样摆在哪，发出去的话怎么拼
import Foundation

/// 右端那个钮此刻是什么：空着是麦克风，有字是 ↑，运行中是 ■，正在听是说完了发送
enum AgentCapsuleMode {
    case mic, send, stop, rec

    /// hasContent：打了字、带着东西或者写了标注（有东西能发，运行中也是发送 = 插话）
    static func now(listening: Bool, hasContent: Bool, running: Bool) -> AgentCapsuleMode {
        listening ? .rec : hasContent ? .send : running ? .stop : .mic
    }
}

/// 右端那个钮长什么样
struct AgentCapsuleButton: Equatable {
    var symbol: String
    var pointSize: CGFloat
    /// 白底深色图标（发送、停止）；麦克风是淡淡一层底
    var solid: Bool
    var label: String
    var help: String
    var dimmed: Bool
    var pulsing: Bool

    init(_ m: AgentCapsuleMode, running: Bool, stopping: Bool, canSubmit: Bool) {
        solid = m != .mic
        pointSize = m == .stop ? 12 : 15
        switch m {
        case .mic:
            symbol = "mic.fill"
            label = "语音追问"
            help = "语音追问：点一下开始，或按住说话、松开发送（滑开取消）"
        case .send:
            symbol = "arrow.up"
            label = "发送"
            help = !canSubmit ? "请等待对话连接后再发送" : running ? "插话：Agent 马上看到，不用等它做完" : "发送"
        case .stop:
            symbol = "stop.fill"
            label = "停止"
            help = stopping ? "正在停止…" : "停止（按住可以插话）"
        case .rec:
            symbol = "arrow.up"
            label = "结束语音追问"
            help = "说完了，发送"
        }
        dimmed = (m == .stop && stopping) || (m == .send && !canSubmit)
        pulsing = m == .rec
    }
}

/// 「＋」和「指一处」亮不亮、鼠标停上去写什么
struct AgentCapsuleTools: Equatable {
    var addDimmed: Bool
    var pickDimmed: Bool
    var addHelp: String
    var pickHelp: String
    var pickLabel: String

    /// full：带满了（变淡，点了没用）；picking：正在指（「指一处」亮着，再点一下不指了）；busy：这会儿带不了（正在听）
    init(full: Bool, picking: Bool, busy: Bool, fullHelp: String) {
        addDimmed = full || busy
        pickDimmed = (full || busy) && !picking
        addHelp = full ? fullHelp : "带上别的：指一处、截一块屏幕；图片和文件用 ⌘V 贴进来"
        pickHelp = picking ? "不指了（Esc）" : full ? fullHelp : "\(CarryTools.pickTitle)：\(CarryTools.pickDetail)（\(CarryTools.pickKey)）"
        pickLabel = picking ? "不指了" : CarryTools.pickTitle
    }
}

/// 输入胶囊里各样摆在哪（字和小标签有多大由视图量好给进来）
enum AgentCapsuleLayout {
    static let morphSide: CGFloat = 36
    static let toolSide: CGFloat = 28
    static let chipHeight: CGFloat = 26
    /// 小标签那一排：离顶边、左右两边多远，标签之间、两排之间隔多少，最下面一排离输入框的字多远
    private static let chipTop: CGFloat = 9
    private static let chipInset: CGFloat = 10
    private static let chipGap: CGFloat = 6
    private static let chipRowGap: CGFloat = 4
    private static let chipToText: CGFloat = 7

    /// 输入框左右：右边让开右端的钮和「＋」「指一处」
    static func field(width: CGFloat, tools: Bool) -> (x: CGFloat, w: CGFloat) {
        let x: CGFloat = 18
        let right = tools ? width - 6 - morphSide - 4 - 2 * toolSide - 2 - 6 : width - 6 - morphSide - 8
        return (x, max(0, right - x))
    }

    /// 一个标签最宽多少（一整排）
    static func chipLimit(width: CGFloat) -> CGFloat { max(chipInset + 60, width - chipInset) - chipInset }

    /// 小标签一个个往右排，放不下折到下一排（一个标签最宽一整排）
    static func chips(_ widths: [CGFloat], width: CGFloat) -> [CGRect] {
        let x0 = chipInset, maxX = max(x0 + 60, width - chipInset)
        var x = x0, y = chipTop
        return widths.map { w in
            if x > x0, x + w > maxX {
                x = x0
                y += chipHeight + chipRowGap
            }
            defer { x += w + chipGap }
            return CGRect(x: x, y: y, width: w, height: chipHeight)
        }
    }

    /// 有小标签时，输入框（和整个胶囊）比没有时往下多出多少。textTop：没有标签时第一行的顶边
    static func chipExtra(_ chips: [CGRect], textTop: CGFloat) -> CGFloat {
        guard let last = chips.last else { return 0 }
        return max(0, ceil(last.maxY + chipToText - textTop))
    }

    /// 胶囊要多高：一行是 48pt（row），多一行长一行；有小标签再加上那一排
    static func height(text: CGFloat, line: CGFloat, row: CGFloat, chipExtra: CGFloat) -> CGFloat {
        max(row, ceil(text + row - line)) + chipExtra
    }

    /// 输入框里的话，小标签（各占一个字，at 是第几个）换成 mention 给的那段字（给 nil 的去掉）
    static func spoken(_ s: String, tokens: [(id: Int, at: Int)], mention: (Int) -> String?) -> String {
        let s = s as NSString
        var out = "", at = 0
        for t in tokens {
            out += s.substring(with: NSRange(location: at, length: t.at - at))
            out += mention(t.id) ?? ""
            at = t.at + 1
        }
        out += s.substring(from: at)
        return out.replacingOccurrences(of: "\u{FFFC}", with: "")
    }
}
