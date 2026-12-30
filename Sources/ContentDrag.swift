// ContentDrag.swift — 手指在窗口内容区长按之后：拖动是拖拽，不动就松手是右键
import Cocoa

final class ContentDrag {
    private unowned let layer: TouchLayer
    init(layer: TouchLayer) { self.layer = layer }

    // MARK: 内容区长按：拖动 = 拖拽，不动松手 = 右键
    // 像 iPad 一样「按住拿起来再拖」：在访达窗口里拖文件、把安装包里的应用拖进「应用程序」、拖图片……
    // 一指直接滑动在窗口内容上是滚动，没有别的手势能拖东西（原生随航的手指也拖不了，只有 Pencil 可以）

    struct Hold {
        var start: CGPoint
        var last: CGPoint
        /// 已确认不是输入框（是输入框就走语音输入，不会到这里）
        var notText = false
        var dragging = false
        /// 手指已经抬起，等输入框判定结果出来再补右键
        var ended = false
    }
    var hold: Hold?

    /// 输入框判定：不是输入框
    func notText() {
        guard var h = hold else { return }
        layer.longPressSurface = nil   // 没有语音会话，抬手时不用通知协调器
        h.notText = true
        hold = h
        if h.ended { finish(at: h.last) }
        else if hypot(h.last.x - h.start.x, h.last.y - h.start.y) > 8 { moved(to: h.last) }
    }

    /// 返回 true：这次移动由内容区长按处理了
    @discardableResult
    func moved(to p: CGPoint) -> Bool {
        guard var h = hold else { return false }
        h.last = p
        hold = h
        guard h.notText else { return true }   // 还在判定是不是输入框
        if !h.dragging {
            guard hypot(p.x - h.start.x, p.y - h.start.y) > 8 else { return true }
            // 在长按的起点按下（拿起那里的东西），再拖到手指当前位置
            layer.surfaces.passThroughForSynthetic(at: h.start)
            CGWarpMouseCursorPosition(h.start)
            EventSynth.post(.leftMouseDown, at: h.start)
            h.dragging = true
            hold = h
            Log.info("内容区长按后拖动 (\(Int(h.start.x)),\(Int(h.start.y))) → 鼠标拖拽")
        }
        layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
        EventSynth.post(.leftMouseDragged, at: p)
        return true
    }

    /// 手指抬起：拖着的就放下；没动过的补一次右键
    func finish(at p: CGPoint) {
        guard let h = hold else { return }
        guard h.notText else {
            var e = h; e.ended = true; e.last = p; hold = e   // 等判定结果
            return
        }
        hold = nil
        layer.touchActive = false
        if h.dragging {
            layer.surfaces.lastSyntheticPost = ProcessInfo.processInfo.systemUptime
            EventSynth.post(.leftMouseUp, at: p)
            CursorHider.markMayBeRevealed()
            for d in [0.05, 0.12, 0.2, 0.3, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + d) { CursorHider.reassert() } }
            layer.rearmSoonAfterGesture()
        } else {
            layer.forwardRightClick(at: h.start)
        }
    }
}
