// AnswerPanel.swift — AI 回答卡片（与 HUD 同一视觉语言：hudWindow 毛玻璃 + 细描边 + 系统强调色）与 Agent 卡片共用的部分
//
// 结构
// - AnswerPanel：管所有卡片（AnswerPanelCard）——点别处收起、全屏层转来的触摸（点在哪张卡上、拖动、长按）。
// - AnswerCardBase：一张卡片 = AnswerWindow（NSPanel，borderless + nonactivating，可成为 key）+ AnswerCardView（毛玻璃外壳 + 标题栏）。
//   负责位置（触点下方 24pt，放不下放上方，夹在屏幕可见区内）、钉住与拖动、出现/消失动画、ESC 与编辑快捷键。
// - AnswerCard：简单回答（show / update / finish / fail），正文是一段 Markdown。未钉住的会被新的 show 复用。
// - Agent 对话卡片（openAgentCard → AgentCard 句柄）在 AgentCardShell.swift：中间一列 + 卡片栏两个窗口。
//   AgentPart*.swift 和这几个文件里是它要用的零件：AnswerWindow、AnswerIconButton、AnswerMarkdown、过程里的思考 / 计划 / 工具行 / 提示行、
//   回答正文视图、追问输入框（AgentInputField）与 TouchHoldProxy。
// - 「点别处」：TouchLayer 调 handleOutsideInteraction；另外监听全局点击（其它应用）与本地点击（本应用其它窗口，
//   例如全屏触控层）。每张卡按自己的规矩办（outsideClicked）：简单卡片「未钉住且空闲」就收起；Agent 对话交给右上角的
//   胶囊架（AgentShelf.swift）：还有没办完的收到右上角，什么都没了才关闭（规矩关掉时照旧：运行中 / 待确认不收起）。
// - 右上角（AgentShelf）：Agent 对话收起来的胶囊 / 圆点、1 分钟规则、任务面板。全屏层转来的触摸先问它（胶囊架在最上面）。
// - Markdown：按行解析块级结构（标题 / 列表 / 任务列表 / 引用 / 代码块 / 表格 / 分隔线），行内用 AttributedString(markdown:)
//   的 inlineOnlyPreservingWhitespace；对流式输出（未闭合的代码块等）宽容。正文用 TextKit 1 的 NSTextView（NSTextBlock 画代码块 / 引用）。
// - 触摸：NSGestureRecognizer.allowedTouchTypes 只能是 [.direct]（含 .indirect 会抛 NSInternalInconsistencyException）。
// - 各部分的文件：AnswerWindow（窗口）、AnswerCardBase / AnswerCardView（基类和外壳）、AnswerSimpleCard（简单回答）、AnswerIconButton、
//   AnswerMarkdown / AnswerTable、AnswerStyle（尺寸和颜色）、AgentPart*（对话卡片的零件）。这里只管有哪些卡、点别处、转来的触摸。
// - 坐标：对外一律 CG 全局坐标（主屏左上角原点，y 向下）。所有 API 在主线程调用。
import Cocoa
import QuartzCore

/// AnswerPanel 管的一张卡片：简单回答卡（AnswerCardBase，一个窗口）和 Agent 对话卡（AgentCardShell，中间一列 + 卡片栏两个窗口）
protocol AnswerPanelCard: AnyObject {
    var isClosing: Bool { get }
    /// 没钉住、也不在忙：点别处就收起
    var isDismissable: Bool { get }
    /// 出现的时间（刚出现 0.3s 内不响应点别处）
    var shownAt: CFTimeInterval { get }
    var onClosed: ((AnswerPanelCard) -> Void)? { get set }
    var onStateChanged: ((AnswerPanelCard) -> Void)? { get set }
    /// 点（CG）落在卡片上：Agent 卡片只算块本身，块之间的缝、阴影不算
    func hits(_ p: CGPoint) -> Bool
    /// 点（CG）在拖动卡片的那块上（简单卡片的标题栏、Agent 卡片的问题胶囊）
    func onDragHandle(_ p: CGPoint) -> Bool
    func canTouchDrag(at p: CGPoint) -> Bool
    func touchDragBegan(at p: CGPoint)
    func touchDragMoved(to p: CGPoint)
    func touchDragEnded()
    /// 全屏层转来的长按：按住卡片上的按钮（语音），或直接触发卡片的长按。false = 不处理（全屏层改成按住鼠标）
    func touchHoldBegan(at p: CGPoint) -> Bool
    func touchHoldMoved(to p: CGPoint)
    func touchHoldEnded(at p: CGPoint)
    func close(animated: Bool)
    /// 点别处时要不要叫它（有要叫的才装全局 / 本地点击监听）
    var wantsOutsideClicks: Bool { get }
    /// 点在所有卡片外面：按自己的规矩收起 / 关闭 / 收到右上角（respectingGrace：刚出现 0.3 秒内不理，免得触发它的那一下把它关掉）
    func outsideClicked(respectingGrace: Bool)
    /// 要开新卡了：给它让位（简单卡片：空闲且没钉住就关；Agent 对话：手边那张有内容的收到右上角）
    func makeWay()
}

final class AnswerPanel {
    static let shared = AnswerPanel()

    private var cards: [AnswerPanelCard] = []
    /// 最近一次 show 的简单卡片：update / finish / fail 都作用于它（即使用户中途钉住了它）
    private weak var active: AnswerCard?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    /// 右上角：Agent 对话收起来的胶囊 / 圆点、1 分钟规则、任务面板
    private(set) lazy var shelf = AgentShelf(panel: self)

    private init() {}

    // MARK: - 公开 API（简单回答）

    /// 新开一张卡片（若当前有未钉住的卡片则复用/替换它；已钉住的、以及运行中的 Agent 卡片保留不动）
    func show(question: String, near point: CGPoint, agentName: String) {
        // 上一张卡片若已被钉住但还没收到结果，给它一个明确的结局，避免一直转圈
        if let prev = active, prev.isPinned { prev.settleAsInterrupted() }
        let reusable = cards.last { $0 is AnswerCard && $0.isDismissable } as? AnswerCard
        closeDismissable(except: reusable)
        let card = reusable ?? register(AnswerCard())
        active = card
        card.present(question: question, near: point)
        updateMonitors()
    }

    /// 流式更新（可能频繁调用），参数为目前累计的 Markdown 全文；内部约 20Hz 合并渲染
    func update(answer: String) { active?.setAnswer(answer, final: false) }

    /// 最终答案
    func finish(answer: String) { active?.setAnswer(answer, final: true) }

    func fail(_ message: String) { active?.setFailure(message) }

    /// 触控层/全局点击时调用：点在任何卡片外 → 每张卡按自己的规矩办（见 outsideClicked）；点在卡片内则忽略
    func handleOutsideInteraction(at point: CGPoint) {
        guard !contains(point) else { return }
        outside()
    }

    private func outside() {
        shelf.outsideClicked(respectingGrace: true)
        for c in cards { c.outsideClicked(respectingGrace: true) }
    }

    /// 收起所有未钉住的卡片（运行中 / 待确认权限的 Agent 卡片除外）
    func dismissUnpinned() { dismissUnpinned(respectingGrace: false) }

    var hasVisibleCard: Bool { cards.contains { !$0.isClosing } }

    /// 点（CG 坐标）落在哪张卡片上：nil = 不在卡片上；true = 在拖动卡片的那块上（简单卡片顶部那条、Agent 卡片的问题胶囊）
    func cardHit(at point: CGPoint) -> Bool? {
        guard let c = card(at: point) else { return nil }
        return c.onDragHandle(point)
    }

    // MARK: 全屏层转来的触摸（卡片在全屏层下面）

    private weak var touchDragCard: AnswerPanelCard?
    private weak var touchHoldCard: AnswerPanelCard?

    /// 一指拖动从拖动的那块开始：拖动卡片。返回 false = 不在可拖的地方（例如顶部的按钮上）
    func touchDragBegan(at p: CGPoint) -> Bool {
        guard let c = card(at: p), c.canTouchDrag(at: p) else { return false }
        (c as? AgentCardShell)?.touched()
        c.touchDragBegan(at: p)
        touchDragCard = c
        return true
    }
    func touchDragMoved(to p: CGPoint) { touchDragCard?.touchDragMoved(to: p) }
    func touchDragEnded() { touchDragCard?.touchDragEnded(); touchDragCard = nil }

    /// 长按落在卡片上可按住的按钮（如语音追问）上：按住开始；落在 AI 卡片上（不在按钮上）：直接触发它的长按（引用进输入框）。
    /// 返回 false = 都不是
    func touchHoldBegan(at p: CGPoint) -> Bool {
        (card(at: p) as? AgentCardShell)?.touched()
        guard let c = card(at: p), c.touchHoldBegan(at: p) else { return false }
        touchHoldCard = c
        return true
    }
    func touchHoldMoved(to p: CGPoint) { touchHoldCard?.touchHoldMoved(to: p) }
    func touchHoldEnded(at p: CGPoint) { touchHoldCard?.touchHoldEnded(at: p); touchHoldCard = nil }

    /// 点（CG 坐标）是否落在任一卡片上
    func contains(_ point: CGPoint) -> Bool { card(at: point) != nil }

    /// 胶囊架 / 任务面板在最上面，先看它们
    private func card(at p: CGPoint) -> AnswerPanelCard? {
        if shelf.hits(p) { return shelf }
        return cards.last { !$0.isClosing && $0.hits(p) }
    }

    // MARK: - 内部

    func register<C: AnswerPanelCard>(_ card: C) -> C {
        card.onClosed = { [weak self] c in
            guard let self else { return }
            self.cards.removeAll { $0 === c }
            if let s = c as? AgentCardShell { self.shelf.forget(s) }
            self.updateMonitors()
        }
        card.onStateChanged = { [weak self] c in
            guard let self else { return }
            if let s = c as? AgentCardShell { self.shelf.stateChanged(s) }
            self.updateMonitors()
        }
        cards.append(card)
        if let s = card as? AgentCardShell { shelf.adopt(s) }
        return card
    }

    /// 要开新卡了：别的卡让位（简单卡片空闲且没钉住就关；Agent 对话手边那张有内容的收到右上角，见 makeWay）
    func closeDismissable(except keep: AnswerPanelCard?) {
        for c in cards where c !== keep { c.makeWay() }
    }

    /// respectingGrace：卡片刚出现 0.3s 内不响应「点别处」，避免触发它的那次操作的尾巴把它立刻关掉
    private func dismissUnpinned(respectingGrace: Bool) {
        let now = CACurrentMediaTime()
        for c in cards where c.isDismissable {
            if respectingGrace && now - c.shownAt < 0.3 { continue }
            c.close(animated: true)
        }
    }

    private func outsideClick(at p: CGPoint) {
        guard hasVisibleCard || shelf.wantsOutsideClicks, !contains(p) else { return }
        outside()
    }

    /// 只在有「点别处要管」的卡片（或任务面板开着）时监听点击
    func updateMonitors() {
        let needed = cards.contains { $0.wantsOutsideClicks } || shelf.wantsOutsideClicks
        if needed, globalMonitor == nil {
            // 其它应用收到的点击
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
                let p = e.window == nil ? e.locationInWindow : NSEvent.mouseLocation
                self?.outsideClick(at: ScreenGeometry.toCG(p))
            }
            // 本应用其它窗口收到的点击（全屏触控层、设置窗口、菜单栏图标……）
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
                if !(e.window is AnswerWindow) {
                    let p = e.window.map { $0.convertPoint(toScreen: e.locationInWindow) } ?? NSEvent.mouseLocation
                    self?.outsideClick(at: ScreenGeometry.toCG(p))
                }
                return e
            }
        } else if !needed {
            if let m = globalMonitor { NSEvent.removeMonitor(m) }
            if let m = localMonitor { NSEvent.removeMonitor(m) }
            globalMonitor = nil
            localMonitor = nil
        }
    }
}
