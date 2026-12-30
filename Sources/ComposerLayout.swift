// ComposerLayout.swift — 字条的尺寸，和摆在哪、往哪边长的计算（纯计算，不碰界面）。测试见 Tests/ComposerTests
import Foundation
import CoreGraphics

enum ComposerMetrics {
    static let width: CGFloat = 520
    static let minHeight: CGFloat = 44
    static let radius: CGFloat = 22
    /// 画布四周的留白（投影、入场缩放）
    static let inset: CGFloat = 32
    static let canvasHeight: CGFloat = 680
    /// 离长按处多远
    static let gap: CGFloat = 24
    /// 至少留出这么高才往这边长
    static let room: CGFloat = 230
    /// 列表最矮也有这么高（再放不下就在里面滚）
    static let menuMin: CGFloat = 96
    static let fontSize: CGFloat = 15
    static let lineHeight: CGFloat = 20
    static let maxLines = 6
}

/// 画布放哪、字条往哪边长
enum ComposerPlacement {
    struct Spot: Equatable {
        /// 完整高度的画布：伸出屏幕没关系（透明的地方不接点击），伸到另一块屏幕上的那一截由 ComposerCanvasFit 裁掉
        var canvas: CGRect
        /// 字条顶边固定、往下长；否则底边固定、往上长
        var growDown: Bool
        /// 字条多宽
        var width: CGFloat
    }

    /// - 从胶囊切过来：底边接在胶囊的底边，往上长；
    /// - 长按在小输入框上：放在输入框下面（放不下放上面），不盖住它；
    /// - 其余：在长按处下面一点，往下长（上面的内容还看得见）；下面放不下就放到上面、往上长。
    static func spot(at p: CGPoint, capsule: CGRect?, avoid: CGRect?, visible vis: CGRect) -> Spot {
        let m = ComposerMetrics.self
        let width = max(260, min(m.width, vis.width - 24))
        var growDown = true
        var edge = p.y + m.gap
        var centerX = p.x
        if let c = capsule {
            growDown = false
            edge = c.maxY
            centerX = c.midX
        } else {
            var above = p.y - m.gap
            if let a = avoid, a.height <= 200 {
                edge = a.maxY + 10
                above = a.minY - 10
            }
            if vis.maxY - edge < m.room {
                growDown = false
                edge = above
            }
        }
        if growDown { edge = max(vis.minY + 4, min(edge, vis.maxY - m.room)) }
        else { edge = min(vis.maxY - 4, max(edge, vis.minY + m.room)) }

        let canvasW = width + 2 * m.inset
        var rect: CGRect
        if growDown {
            rect = CGRect(x: 0, y: edge - m.inset, width: canvasW, height: m.canvasHeight)
        } else {
            rect = CGRect(x: 0, y: edge + m.inset - m.canvasHeight, width: canvasW, height: m.canvasHeight)
        }
        rect.origin.x = min(max(centerX - canvasW / 2, vis.minX + 8 - m.inset), vis.maxX - 8 + m.inset - canvasW)
        return Spot(canvas: rect, growDown: growDown, width: width)
    }

    /// 长按处在字条宽度上的位置（0~1）：入场从这里长出来
    static func anchorX(_ p: CGPoint, canvas: CGRect, width: CGFloat) -> CGFloat {
        min(max((p.x - canvas.minX - ComposerMetrics.inset) / width, 0), 1)
    }

    /// 字条的外框：贴着画布的一头，留出四周的留白
    static func card(canvas: CGRect, growDown: Bool, width: CGFloat, height h: CGFloat) -> CGRect {
        let m = ComposerMetrics.self
        let y = growDown ? canvas.minY + m.inset : canvas.maxY - m.inset - h
        return CGRect(x: canvas.minX + m.inset, y: y, width: width, height: h)
    }

    /// 字条不动的那条边上 44pt 高的一条：发出后处理中的胶囊接在这里
    static func capsule(card f: CGRect, growDown: Bool) -> CGRect {
        let h = ComposerMetrics.minHeight
        return CGRect(x: f.minX, y: growDown ? f.minY : f.maxY - h, width: f.width, height: h)
    }

    /// 这一点是不是落在字条或它的列表上（画布其余的地方是透明的，不算）
    static func contains(_ p: CGPoint, card f: CGRect, canvas: CGRect, growDown: Bool, menuOpen: Bool) -> Bool {
        if f.insetBy(dx: -4, dy: -4).contains(p) { return true }
        // 列表开着：字条长过去的那一边、和字条一样宽的一条都算（列表多高没量，按整条算）
        guard menuOpen else { return false }
        let column = CGRect(x: f.minX, y: canvas.minY, width: f.width, height: canvas.height)
        return column.contains(p) && (growDown ? p.y >= f.maxY : p.y <= f.minY)
    }

    /// 字条长过去的那一边，屏幕上还剩多高给列表（太矮时列表里面滚）
    static func menuSpace(card f: CGRect, canvas: CGRect, growDown: Bool, visible vis: CGRect) -> CGFloat {
        let m = ComposerMetrics.self
        let room = (growDown ? vis.maxY - f.maxY : f.minY - vis.minY) - 8 - 12   // 8：和字条的间距；12：离屏幕边留一点
        let fits = canvas.height - 2 * m.inset - f.height - 8                     // 画布里放得下的
        return max(m.menuMin, min(room, fits))
    }

    /// 该往哪边长：这一边放不下像样的列表、另一边更宽敞，就换到另一边
    static func growsDown(now: Bool, card f: CGRect, visible vis: CGRect) -> Bool {
        let m = ComposerMetrics.self
        let below = vis.maxY - f.maxY, above = f.minY - vis.minY
        if now, below < m.room, above > below { return false }
        if !now, above < m.room, below > above { return true }
        return now
    }

    /// 换到另一边长：字条贴着画布的另一头，画布挪到让字条留在原处
    static func flipped(card f: CGRect, canvas: CGRect, growDown down: Bool) -> CGRect {
        let m = ComposerMetrics.self
        return CGRect(x: canvas.minX, y: down ? f.minY - m.inset : f.maxY + m.inset - m.canvasHeight, width: canvas.width, height: m.canvasHeight)
    }

    /// 拖着字条走：画布贴着字条的那一头（往下长是顶边，往上长是底边）最远能到哪。留在屏幕里：至少露出一截能再抓住
    static func clampDrag(_ near: CGPoint, growDown down: Bool, width: CGFloat, height: CGFloat, visible vis: CGRect) -> CGPoint {
        let m = ComposerMetrics.self
        let cardTop = down ? m.inset : -m.inset - height   // 字条顶边离那一头多远
        return CGPoint(x: min(max(near.x, vis.minX - m.inset - width + 80), vis.maxX - m.inset - 80),
                       y: min(max(near.y, vis.minY - cardTop), vis.maxY - cardTop - 30))
    }

    /// 输入框里 lines 行字要多高（1~6 行，再多在框里滚）
    static func textHeight(lines: Int) -> CGFloat {
        CGFloat(min(max(1, lines), ComposerMetrics.maxLines)) * ComposerMetrics.lineHeight
    }
}
