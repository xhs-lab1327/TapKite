// AICardViewCanvas.swift — 视图卡的正文：积木或画布，画布的回调怎么转给卡片
import Cocoa
import QuartzCore

/// 视图卡的正文：积木（AIViewBlocksView）或画布（AICanvasView）；宽度跟着卡片
final class AICViewItem: AICItem {
    let body: NSView
    var blocks: [AIViewBlock] = []
    var alt: String?

    init(_ body: NSView) {
        self.body = body
        super.init(frame: .zero)
        addSubview(body)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let h: CGFloat
        if let b = body as? AIViewBlocksView {
            if abs(b.width - w) > 0.5 { b.width = w }
            h = b.height(forWidth: w)
        } else if let c = body as? AICanvasView {
            if abs(c.width - w) > 0.5 { c.width = w }
            h = c.height(forWidth: w)
        } else {
            h = 0
        }
        body.frame = NSRect(x: 0, y: 0, width: w, height: h)
        return h
    }
}

/// 视图卡的正文归它管：积木 / 画布沿用还是换、画布的回调转给卡片、画布下面那行「已拦住…」
final class AICViewHost {
    weak var card: AICardView?
    /// 视图卡的正文（积木 / 画布）：重画时不换
    private(set) var viewItem: AICViewItem?
    /// 画布想做没声明的事：下面一行「已拦住…」（3 秒）
    private(set) var canvasBlockNote: String?
    private var blockNoteGen = 0

    /// 视图卡的画布（没有 / 只显示 alt 时 nil）
    var canvasView: AICanvasView? { viewItem?.body as? AICanvasView }

    private var width: CGFloat { max(40, (card?.width ?? 0) - 32) }

    /// 停掉画布（卡片从栏里拿掉、关卡片时）
    func stop() { canvasView?.stop() }

    /// 视图卡的正文：积木 / 画布 / 只显示 alt（一次回复多出来的画布；只读且没查过的画布）。同一种就沿用（画布不重跑），换了新版交给它自己换
    func viewBody(_ c: AICard, _ s: AICardState) -> AICViewItem? {
        guard let v = c.view else { return nil }
        let w = width
        if let cv = v.canvas, !s.canvasLimited, card?.mode != .readOnly || s.canvasPassed.contains(cv.checkKey) {
            let passed = s.canvasPassed.contains(cv.checkKey)
            if let item = viewItem, let canvas = item.body as? AICanvasView {
                if canvas.spec != cv { canvas.load(cv, checked: passed) }
                return item
            }
            dropViewItem()
            let canvas = AICanvasView(spec: cv, width: w, checks: !passed)
            canvas.parksWhenHidden = true
            wire(canvas)
            viewItem = AICViewItem(canvas)
            return viewItem
        }
        let blocks = v.canvas != nil ? [] : v.blocks
        let alt = v.canvas != nil ? v.plainText : v.alt
        if let item = viewItem, let b = item.body as? AIViewBlocksView {
            if item.blocks != blocks || item.alt != alt { b.update(blocks: blocks, alt: alt); item.blocks = blocks; item.alt = alt }
            return item
        }
        dropViewItem()
        let bv = AIViewBlocksView(blocks: blocks, alt: alt, width: w)
        // 表格「还有 N 行」展开 / 收起：卡片跟着变高
        bv.onHeightChange = { [weak self] in self?.card?.onTouch?(); self?.card?.queueCanvasRefresh() }
        let item = AICViewItem(bv)
        item.blocks = blocks
        item.alt = alt
        viewItem = item
        return item
    }

    /// 以前那一版视图卡的正文：另做一份（不碰现在这版的 viewItem，画布不停、回来不重跑）；画布只显示 alt（旧版没查过）
    func oldViewBody(_ c: AICard) -> AICViewItem? {
        guard let v = c.view else { return nil }
        let blocks = v.canvas != nil ? [] : v.blocks
        let alt = v.canvas != nil ? v.plainText : v.alt
        let bv = AIViewBlocksView(blocks: blocks, alt: alt, width: width)
        bv.onHeightChange = { [weak self] in self?.card?.queueCanvasRefresh() }
        let item = AICViewItem(bv)
        item.blocks = blocks
        item.alt = alt
        return item
    }

    private func dropViewItem() {
        (viewItem?.body as? AICanvasView)?.stop()
        viewItem?.removeFromSuperview()
        viewItem = nil
    }

    private func wire(_ canvas: AICanvasView) {
        canvas.onNeedsFix = { [weak self] r, round in self?.card?.onCanvas?(.needsFix(r, round: round)) }
        canvas.onAct = { [weak self] id in
            guard let self, let card = self.card else { return }
            // 用过的点开看（只读）、已过时的：画布里的按钮不再执行
            if card.mode == .readOnly || card.state?.stale == true || card.state?.dropped != nil {
                self.showCanvasNote("这张只能看了，画布里的按钮不再执行")
                return
            }
            card.onCanvas?(.act(id))
        }
        canvas.onBlockedAct = { [weak self, weak canvas] id in
            let declared = canvas?.spec.bridge[id] != nil
            self?.showCanvasNote(declared ? "已拦住：不是你点的，画布自己调了「\(id)」" : "已拦住：画布想做卡片里没声明的事（\(id)）")
            self?.card?.onCanvas?(.blocked(id))
        }
        canvas.onRetry = { [weak self] in self?.card?.onCanvas?(.retry) }
        canvas.onEnlarge = { [weak self] in self?.card?.onCanvas?(.enlarge) }
        canvas.onShown = { [weak self, weak canvas] in if let canvas { self?.card?.onCanvas?(.shown(canvas.spec)) } }
        canvas.onFailed = { [weak self] why in self?.card?.onCanvas?(.failed(why)) }
        // 自检进度 / 没画成：标题旁的灰字、高度跟着变（下一轮再重画：可能正在重画里面）
        canvas.onStateChange = { [weak self] in self?.card?.queueCanvasRefresh() }
        canvas.onHeightChange = { [weak self] in self?.card?.queueCanvasRefresh() }
        // 在画布里按下 = 点了这张（看过）；按、拖、松开 = 指针在动（在操作）
        canvas.onInteract = { [weak self] type in
            guard let card = self?.card else { return }
            if type == .leftMouseDown { card.onTouch?() }
            card.reportCanvasMove()
            card.onCanvas?(.interact)
        }
    }

    /// 画布下面一行小字（3 秒后收起）
    private func showCanvasNote(_ text: String) {
        let same = canvasBlockNote == text          // 页面一直调：只把收起的时间往后推，不反复重排
        canvasBlockNote = text
        blockNoteGen += 1
        let g = blockNoteGen
        if !same { card?.localChange {} }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.blockNoteGen == g else { return }
            if let card = self.card { card.localChange { self.canvasBlockNote = nil } } else { self.canvasBlockNote = nil }
        }
    }
}
