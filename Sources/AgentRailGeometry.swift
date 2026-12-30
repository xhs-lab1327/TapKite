// AgentRailGeometry.swift — 卡片栏的纯几何：多宽，窗口四周留多少，放中间一列的哪边，边缘虚化到哪
import Foundation

/// 卡片栏放中间一列的哪边
enum AgentRailSide { case left, right }

enum AgentRailGeometry {
    /// 外面那列（一列时就是它）
    static let width: CGFloat = 380
    /// 窗口四周留给琥珀光晕的边（光晕画在块外约 20pt；阴影是窗口画的，不占这里）
    static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)

    // MARK: 放哪边（照审阅页 railFit）

    /// left：中间一列左边（CG）；fingerX：手指的位置；sticky：上次放的那边；setting：设置（auto / left / right）；
    /// shift：能不能把整张卡往里挪（用户拖过的不挪）；railWidth：卡片栏宽度。返回放哪边、中间一列挪到哪
    static func fit(visible vis: CGRect, left: CGFloat, column: CGFloat, fingerX: CGFloat?, sticky: AgentRailSide?, setting: String,
                    shift: Bool, railWidth: CGFloat) -> (side: AgentRailSide, left: CGFloat) {
        let need = railWidth + 10, m: CGFloat = 12
        func fits(_ s: AgentRailSide, _ l: CGFloat) -> Bool { s == .right ? l + column + need <= vis.maxX - m : l - need >= vis.minX + m }
        let want: AgentRailSide
        switch setting {
        case "left": want = .left
        case "right": want = .right
        default: want = sticky ?? ((fingerX.map { $0 > left + column / 2 } ?? false) ? .left : .right)
        }
        let other: AgentRailSide = want == .right ? .left : .right
        let l2 = want == .right ? vis.maxX - m - need - column : vis.minX + m + need
        let ok2 = l2 >= vis.minX + m && l2 + column <= vis.maxX - m
        if fits(want, left) { return (want, left) }
        if shift && ok2 && abs(l2 - left) <= 140 { return (want, l2) }
        if fits(other, left) { return (other, left) }
        if shift && ok2 { return (want, l2) }
        return (vis.maxX - left - column >= left - vis.minX ? .right : .left, left)
    }

    // MARK: 窗口

    /// 窗口的框（CG）。x：卡片栏左边；top：顶边；四周加上留给光晕的边
    static func window(x: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x - margin.left, y: top - margin.top, width: width + margin.left + margin.right, height: height + margin.top + margin.bottom)
    }

    /// 带动画变矮时窗口先不缩：左右没变就先罩住原来的和新的，动完再缩到 frame
    static func whileMoving(from old: CGRect, to frame: CGRect) -> CGRect {
        abs(old.minX - frame.minX) < 0.5 && abs(old.width - frame.width) < 0.5 ? old.union(frame) : frame
    }

    // MARK: 边缘虚化

    /// 滚动区里一块的边缘虚化（块自己的坐标；nil = 整块都看得清）。vis：滚动区看得见的那段；docHeight：内容总高；pad：上下留白（完全透明）
    static func fade(_ f: CGRect, visible vis: CGRect, docHeight: CGFloat, padTop: CGFloat, padBottom: CGFloat)
        -> (start: CGFloat, end: CGFloat, top: CGFloat, bottom: CGFloat)? {
        let scrollable = docHeight > vis.height + 1
        let s = vis.minY + padTop, e = vis.maxY - padBottom
        let ft: CGFloat = vis.minY > 1 ? 18 : 0
        let fb: CGFloat = vis.maxY < docHeight - 1 ? 34 : 0
        guard scrollable && f.height > 0 && !(f.minY >= s + ft - 0.5 && f.maxY <= e - fb + 0.5) else { return nil }
        return (s - f.minY, e - f.minY, ft, fb)
    }
}
