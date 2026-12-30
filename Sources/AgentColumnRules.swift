import Foundation

/// 中间一列多宽、最高多高、点在哪条边上（纯函数；宽高记在设置里，读写在 AgentColumnSizer）
enum AgentColumnRules {
    enum Edge { case left, right, bottom }
    static let minWidth: CGFloat = 320
    static let maxWidth: CGFloat = 760
    /// 边框两边各多宽算「在边上」（手指比指针粗，触摸多给一点）
    static let edgeGrab: CGFloat = 6
    static let edgeTouch: CGFloat = 9
    /// 底边两头各让开多少（圆角那一段不算，免得和左右边框抢）
    static let bottomEdgeInset: CGFloat = 26
    /// 高度上限最矮多少（问题那一行 + 中间至少一截 + 输入胶囊）
    static let minHeight: CGFloat = 220

    /// 整列最高多高：拖过底边按拖到的（不超过这块屏幕放得下的），没拖过是可见高度的 76%
    static func heightLimit(cap: CGFloat?, visible vis: CGRect) -> CGFloat {
        let fit = floor(vis.height - 16)
        guard let cap else { return min(fit, floor(vis.height * AgentShellMetrics.maxHeightRatio)) }
        return min(fit, max(minHeight, cap))
    }

    /// 拖底边：不超过这块屏幕的底（room = 顶边到屏幕底还有多高）
    static func height(_ want: CGFloat, room: CGFloat) -> CGFloat {
        min(max(want, minHeight), max(minHeight, room)).rounded()
    }

    /// 改宽度：不超过 320–760，也不超过能放的宽（已经比能放的宽了就不再往宽里拖，但不会一碰就变窄；start = 开始拖时的宽度）
    static func width(_ want: CGFloat, room: CGFloat, from start: CGFloat) -> CGFloat {
        let hi = max(min(start, maxWidth), min(maxWidth, room))
        return min(max(want, minWidth), max(minWidth, hi)).rounded()
    }

    /// 点（CG）在哪条边框上：问题那一行下面，中间一列左右边各 edgeTouch 以内；输入胶囊下沿上下 edgeTouch 以内（两头让开圆角）。
    /// 右上角展开着的只有左边能拖（右边贴着屏幕）
    static func edge(at p: CGPoint, column col: CGRect, docked: Bool) -> Edge? {
        let slop = edgeTouch
        if abs(p.y - col.maxY) <= slop, p.x >= col.minX + bottomEdgeInset, p.x <= col.maxX - bottomEdgeInset { return .bottom }
        guard p.y >= col.minY + AgentShellMetrics.row + AgentShellMetrics.gap, p.y <= col.maxY else { return nil }
        if abs(p.x - col.minX) <= slop { return .left }
        if !docked, abs(p.x - col.maxX) <= slop { return .right }
        return nil
    }
}
