import Cocoa

/// 收本工具浮窗上的手指
protocol FloatingTouchSink: AnyObject {
    func began(_ id: NSObject, at p: CGPoint, in w: NSWindow?)
    func moved(_ id: NSObject, to p: CGPoint)
    func ended(_ id: NSObject)
}

/// 装在浮窗的根视图上：把手指报给 TouchHub，自己不识别任何手势，也不妨碍浮窗原有的识别器
final class FloatingTouchReporter: NSGestureRecognizer, NSGestureRecognizerDelegate {
    /// 触控层开始工作时接上（TouchHub）；没开时手指不用报
    static weak var sink: FloatingTouchSink?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [.direct]
        delegate = self
        delaysPrimaryMouseButtonEvents = false
        delaysSecondaryMouseButtonEvents = false
        delaysOtherMouseButtonEvents = false
        delaysKeyEvents = false
        delaysMagnificationEvents = false
        delaysRotationEvents = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRecognizeSimultaneouslyWith other: NSGestureRecognizer) -> Bool { true }

    private func screenPoint(_ t: NSTouch) -> CGPoint {
        guard let w = view?.window else { return .zero }
        return ScreenGeometry.toCG(w.convertPoint(toScreen: t.location(in: nil)))
    }

    override func touchesBegan(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .began, in: v) { Self.sink?.began(t.identity as! NSObject, at: screenPoint(t), in: v.window) }
    }

    override func touchesMoved(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .moved, in: v) { Self.sink?.moved(t.identity as! NSObject, to: screenPoint(t)) }
    }

    override func touchesEnded(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .ended, in: v) { Self.sink?.ended(t.identity as! NSObject) }
        if event.touches(matching: .touching, in: v).isEmpty { state = .failed }
    }

    override func touchesCancelled(with event: NSEvent) {
        guard let v = view else { return }
        for t in event.touches(matching: .cancelled, in: v) { Self.sink?.ended(t.identity as! NSObject) }
        state = .failed
    }

    // 鼠标事件一概不管（不能让这个识别器挡住浮窗的鼠标点击）
    override func mouseDown(with event: NSEvent) { state = .failed }
    override func rightMouseDown(with event: NSEvent) { state = .failed }
}
