import Cocoa

/// 输入胶囊里小标签的预览：鼠标停一下 / 点一下，看这一样到底带了什么
final class AgentCarryPreview {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 鼠标要在小标签上停这么久才出预览（划过去不算）；挪开这么久才收（挪到旁边一个、挪进浮窗里都不算挪开）
    static let previewDelay: TimeInterval = 0.35
    static let previewLeave: TimeInterval = 0.15
    private let previewPanel = CarryPreviewPanel()
    /// 开着的是哪一样的预览；pinned：点出来的，鼠标挪开也留着
    private(set) var previewID: Int?
    private(set) var previewPinned = false
    private var previewWork: DispatchWorkItem?
    private var previewWatch: Timer?
    private var hoveredToken: Int?
    private var mouseInPreview = false
    /// 开着的预览写的什么（自测用）
    var previewText: String? { previewID.flatMap(preview(of:))?.plain }
    /// 自测：卡片的窗口没显示也照走一遍（只是不真把浮窗开出来）
    var previewHeadless = false
    private var previewCanShow: Bool { (shell.window.isVisible || previewHeadless) && shell.capsule.window === shell.window && !shell.capsule.isHidden }
    /// 预览浮窗占的地方（CG 坐标）：算卡片的一部分，点在上面不是「点了别处」
    var previewRectCG: CGRect? { previewID == nil ? nil : previewPanel.frame.map { ScreenGeometry.toCG($0) } }

    func preview(of id: Int) -> ComposerPreview? { shell.bag.carried.first { $0.id == id && !$0.pending && !$0.flying }?.preview }

    /// 鼠标停到了哪个小标签上（nil = 挪开了）：停一下出预览，挪开就收。点出来留着的那个不被停出来的顶掉
    func hoverToken(_ id: Int?) {
        let shell = shell     // 办的过程中别让外壳先没了
        hoveredToken = id
        previewWork?.cancel(); previewWork = nil
        guard !shell.isClosing, !shell.compact, !shell.bag.isCarrying else { return }
        let work: DispatchWorkItem
        if let id {
            guard previewID != id, !previewPinned, preview(of: id) != nil else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredToken == id, !self.previewPinned, !self.shell.bag.isCarrying else { return }
                self.showPreview(id, pinned: false)
            }
            // 已经开着一个：挪到旁边那个是换过去，不用再等那么久
            DispatchQueue.main.asyncAfter(deadline: .now() + (previewID == nil ? Self.previewDelay : Self.previewLeave), execute: work)
        } else {
            guard previewID != nil, !previewPinned else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredToken == nil, !self.mouseInPreview, !self.previewPinned else { return }
                self.closePreview()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewLeave, execute: work)
        }
        previewWork = work
    }

    /// 点了一下小标签：出它的预览，留着；再点一下收起。鼠标停出来的预览正开着：点一下 = 留着它
    func clickToken(_ id: Int) {
        let shell = shell     // 办的过程中别让外壳先没了
        guard !shell.isClosing, !shell.compact, preview(of: id) != nil else { return }
        shell.touched()
        previewWork?.cancel(); previewWork = nil
        if previewID == id {
            if previewPinned { closePreview() } else { previewPinned = true }
            return
        }
        showPreview(id, pinned: true)
    }

    private func showPreview(_ id: Int, pinned: Bool) {
        guard let p = preview(of: id), let token = shell.capsule.tokenRect(id), previewCanShow else { return }
        previewID = id
        previewPinned = pinned
        previewPanel.onHover = { [weak self] inside in
            guard let self else { return }
            self.mouseInPreview = inside
            if !inside, self.hoveredToken == nil { self.hoverToken(nil) }
        }
        presentPreview(p, token)
        if pinned { Log.info("AI 卡片：点开小标签看带了什么（\(p.title.prefix(20))）") }
        // 开着的时候看着点：卡片收起 / 藏了、那个小标签没了就收；带的内容变了、句子换行了就跟着换
        previewWatch?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkPreview() }
        RunLoop.main.add(t, forMode: .common)
        previewWatch = t
    }

    private func checkPreview() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard let id = previewID else { previewWatch?.invalidate(); previewWatch = nil; return }
        guard !shell.isClosing, !shell.compact, previewCanShow, let p = preview(of: id), let token = shell.capsule.tokenRect(id) else {
            closePreview()
            return
        }
        presentPreview(p, token)
    }

    private func presentPreview(_ p: ComposerPreview, _ token: NSRect) {
        guard shell.window.isVisible else { return }
        previewPanel.show(p, anchor: shell.window.convertToScreen(token),
                          capsule: shell.window.convertToScreen(shell.capsule.convert(shell.capsule.bounds, to: nil)), parent: shell.window)
    }

    /// 收起预览（接着打字、发出去、Esc、那一样不带了、卡片收起）
    func closePreview() {
        previewWork?.cancel(); previewWork = nil
        previewWatch?.invalidate(); previewWatch = nil
        guard previewID != nil else { return }
        previewID = nil
        previewPinned = false
        mouseInPreview = false
        previewPanel.hide()
    }
}
