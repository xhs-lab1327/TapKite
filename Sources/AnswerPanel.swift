// AnswerPanel.swift — AI 回答卡片（与 HUD 同一视觉语言：hudWindow 毛玻璃 + 细描边 + 系统强调色）与 Agent 卡片共用的部分
//
// 结构
// - AnswerPanel：管所有卡片（AnswerPanelCard）——点别处收起、全屏层转来的触摸（点在哪张卡上、拖动、长按）。
// - AnswerCardBase：一张卡片 = AnswerWindow（NSPanel，borderless + nonactivating，可成为 key）+ AnswerCardView（毛玻璃外壳 + 标题栏）。
//   负责位置（触点下方 24pt，放不下放上方，夹在屏幕可见区内）、钉住与拖动、出现/消失动画、ESC 与编辑快捷键。
// - AnswerCard：简单回答（show / update / finish / fail），正文是一段 Markdown。未钉住的会被新的 show 复用。
// - Agent 对话卡片（openAgentCard → AgentCard 句柄）在 AgentCardShell.swift：中间一列 + 卡片栏两个窗口。
//   这里留着它要用的零件：AnswerWindow、AnswerIconButton、AnswerMarkdown、过程里的思考 / 计划 / 工具行 / 提示行、
//   回答正文视图、追问输入框（AgentInputField）与 TouchHoldProxy。
// - 「点别处」：TouchLayer 调 handleOutsideInteraction；另外监听全局点击（其它应用）与本地点击（本应用其它窗口，
//   例如全屏触控层）。每张卡按自己的规矩办（outsideClicked）：简单卡片「未钉住且空闲」就收起；Agent 对话交给右上角的
//   胶囊架（AgentShelf.swift）：还有没办完的收到右上角，什么都没了才关闭（规矩关掉时照旧：运行中 / 待确认不收起）。
// - 右上角（AgentShelf）：Agent 对话收起来的胶囊 / 圆点、1 分钟规则、任务面板。全屏层转来的触摸先问它（胶囊架在最上面）。
// - Markdown：按行解析块级结构（标题 / 列表 / 任务列表 / 引用 / 代码块 / 表格 / 分隔线），行内用 AttributedString(markdown:)
//   的 inlineOnlyPreservingWhitespace；对流式输出（未闭合的代码块等）宽容。正文用 TextKit 1 的 NSTextView（NSTextBlock 画代码块 / 引用）。
// - 触摸：NSGestureRecognizer.allowedTouchTypes 只能是 [.direct]（含 .indirect 会抛 NSInternalInconsistencyException）。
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

// MARK: - 参数

fileprivate enum AnswerMetrics {
    static let minWidth: CGFloat = 320
    static let proseWidth: CGFloat = 420       // 普通文字回答的宽度
    static let wideWidth: CGFloat = 520        // 含代码块 / 表格时最多放宽到
    static let headerHeight: CGFloat = 40
    static let cornerRadius: CGFloat = 18
    static let textInset = NSSize(width: 16, height: 12)
    static let loadingBodyHeight: CGFloat = 52
    static let gapToPoint: CGFloat = 24
    static let screenMargin: CGFloat = 8
    static let maxHeightRatio: CGFloat = 0.6
    static let buttonSize: CGFloat = 26
}

fileprivate extension NSView {
    /// 在本视图的外观下解析动态颜色（CALayer 只认 CGColor）
    func answerCG(_ color: NSColor) -> CGColor {
        var out = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }
}

fileprivate func answerDynamic(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    }
}

// MARK: - 窗口

/// 鼠标 / 触控板按住不动 = 按住说话的那块（追问输入框）：窗口先压着按下，按住到时长才算；中途松开、拖动了就原样交还（点一下、拖动选字照旧）
protocol MouseHoldProxy: AnyObject {
    func acceptsMouseHold(at windowPoint: NSPoint) -> Bool
    func mouseHoldBegan()
    func mouseHoldMoved(toScreen p: CGPoint)
    func mouseHoldEnded(atScreen p: CGPoint)
}

/// 卡片窗口收到的 Esc / ⌘ 快捷键交给谁
protocol AnswerWindowOwner: AnyObject {
    func handleEscape()
    func handleCopyShortcut()
    func close(animated: Bool)
    /// ⌘W（默认关闭；Agent 对话有没办完的时候收到右上角）
    func handleCloseShortcut()
    /// ⌘V 的图片 / 文件（必须写在协议里：只写在扩展里的话，经 AnswerWindowOwner? 调用时永远走扩展的默认 false）
    func handlePasteShortcut() -> Bool
    /// ⌘⇧P（指一处）/ ⌘⇧S（截一块屏幕）：key 是 "p" / "s"。同样要写在协议里
    func handleCarryShortcut(_ key: String) -> Bool
}

extension AnswerWindowOwner {
    func handleCloseShortcut() { close(animated: true) }
    /// ⌘V：剪贴板里是图片 / 文件时卡片自己收下（返回 true）；否则照常往输入框里粘贴文字
    func handlePasteShortcut() -> Bool { false }
    func handleCarryShortcut(_ key: String) -> Bool { false }
}

final class AnswerWindow: NSPanel {
    weak var owner: AnswerWindowOwner?
    /// 窗口收到点击 / 滚动 / 按键（Agent 对话算「碰了一下」：1 分钟规则从头算）
    var onInteraction: ((NSEvent) -> Void)?

    /// clear = 透明背景、不要窗口阴影（Agent 卡片：一块块玻璃各自画阴影，块之间的缝不接点击）
    init(clear: Bool = false) {
        unconstrained = clear
        super.init(contentRect: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 120),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // 普通窗口(0)之上、全屏触控层(2)之下：随航把一组几乎同时落下的手指整组交给第一根手指所在的窗口，
        // 卡片压在全屏层上面时，三指滑动有手指落在卡片上就凑不齐（落在另一个窗口上的手指被系统丢掉，实测）。
        // 放在下面后卡片上的触摸都由全屏层接住，再转成鼠标点击 / 滚动 / 拖动交给卡片（见 TouchLayer 的 ownWindowHit）
        level = NSWindow.Level(rawValue: 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        // 随航触摸只投递给 alpha ≥ 0.01 的窗口（与 TouchLayer 实测一致）；0.012 肉眼不可见。
        // 透明的：完全透明的地方点击穿透（块本身不透明，照样接得到）
        backgroundColor = clear ? .clear : NSColor(white: 0.5, alpha: 0.012)
        // 透明的（Agent 卡片的各块）：阴影交给窗口服务器按内容的不透明度算（块里不再画阴影，见 AIGlassBlock.castsShadow），
        // 块外面的像素保持完全透明，点击 / 随航轻点穿透到下面的应用；内容变了要 refreshShadow()
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false               // 拖动由标题栏手势处理（鼠标与触摸都支持）
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true   // 点按钮不抢键盘；点进正文选字 / 追问输入框才成为 key
        worksWhenModal = true
        isExcludedFromWindowsMenu = true
    }

    /// 暂时不接键盘（右上角自己展开的精简卡：没有输入框，也不能把用户正在别处打字的焦点抢过来。
    /// 之前当过 key 的窗口收起再显示时，AppKit 会顺手把它重新设成 key）
    var refusesKey = false
    /// 透明窗口里哪儿画着东西（CG 坐标）：只有那里点得中它，别处的点击被窗口服务器穿到下面的应用。
    /// 指针长按看按下点下面是什么时用（TouchLayer.pointerHit），和全屏层接触摸用的是同一套命中（AnswerPanel.cardHit）。
    /// nil = 整扇窗口都算点中（PointerContentWindow）
    var contentHit: ((CGPoint) -> Bool)?
    override var canBecomeKey: Bool { !refusesKey }
    override var canBecomeMain: Bool { false }

    /// 透明的（Agent 卡片的各块）外圈留了画阴影的透明边，位置由代码按可见区域算好：
    /// 系统默认会把顶边超过菜单栏的窗口整个往下推（右上角那排低了一截、贴顶的卡片和动效落点对不上），这里不让它推
    private let unconstrained: Bool
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        unconstrained ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    private var shadowGen = 0
    private var shadowQueued = false
    /// 内容变了（布局、动画、滚动）：下一轮把阴影按新的内容重算一次（同一轮里叫多次只算一次）；settle > 0 时动画走完再算一次
    func refreshShadow(settle: TimeInterval = 0) {
        if !shadowQueued {
            shadowQueued = true
            DispatchQueue.main.async { [weak self] in
                self?.shadowQueued = false
                self?.invalidateShadow()
            }
        }
        guard settle > 0 else { return }
        shadowGen += 1
        let g = shadowGen
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self, self.shadowGen == g else { return }
            self.invalidateShadow()
        }
    }

    // 按住说话：压着的按下、开始的位置、计时；按住到时长后由这块接管拖动 / 松开
    private var heldDown: NSEvent?
    private weak var holdProxy: MouseHoldProxy?
    private var holdActive = false
    private var holdTimer: Timer?
    static let mouseHoldDelay: TimeInterval = 0.45

    private var replaying = false
    private var holdWatch = 0

    /// 兜底：按住输入框说话时，松手的抬起会被输入法语音条的事件 tap 吞掉（和麦克风按钮上遇到的一样，见 AnswerIconButton.watchRelease），
    /// 这里收不到 leftMouseUp，就一直当你还按着 —— 说完松手不结束、不发送，要再点一下（那一下的抬起到了才结束）。
    /// 按住期间轮询硬件按键：松开了（连续两次）就按松手处理，再给系统补一个抬起
    private func watchHoldRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.holdActive, self.holdWatch == id else { return }
            let at = ScreenGeometry.toCG(NSEvent.mouseLocation)
            if CGEventSource.buttonState(.hidSystemState, button: .left) {
                self.holdProxy?.mouseHoldMoved(toScreen: at)      // 拖动事件也可能被吞：按指针位置判断滑开
                self.watchHoldRelease(id, sawDown: true)
                return
            }
            guard sawDown, upPolls >= 1 else { self.watchHoldRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            Log.diag("按住输入框说话：没收到抬起，按键已松开 → 按松手处理并补一个抬起")
            self.holdActive = false
            self.holdProxy?.mouseHoldEnded(atScreen: at)
            self.holdProxy = nil
            AnswerIconButton.releaseSwallowedMouseUp(until: ProcessInfo.processInfo.systemUptime + 1)
        }
    }

    /// 压着的按下原样交还（松开得早、拖动了）：把这次的事件放回队首，按下从应用那一层重新发一遍
    /// （应用那一层会做「点到输入框就成为 key」，直接交给窗口的话打不了字），后面的事件照常走
    private func releaseHeldDown(requeue next: NSEvent) {
        holdTimer?.invalidate()
        holdTimer = nil
        guard let down = heldDown else { return }
        heldDown = nil
        holdProxy = nil
        NSApp.postEvent(next, atStart: true)
        replaying = true
        NSApp.sendEvent(down)
        replaying = false
    }

    private func screenCG(_ e: NSEvent) -> CGPoint { ScreenGeometry.toCG(convertPoint(toScreen: e.locationInWindow)) }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown, .magnify:
            onInteraction?(event)
        default:
            break
        }
        // 鼠标 / 触控板按住输入框不动 = 按住说话
        if holdActive {
            switch event.type {
            case .leftMouseDragged: holdProxy?.mouseHoldMoved(toScreen: screenCG(event)); return
            case .leftMouseUp:
                holdActive = false
                holdProxy?.mouseHoldEnded(atScreen: screenCG(event))
                holdProxy = nil
                return
            default: break
            }
        } else if let down = heldDown {
            switch event.type {
            case .leftMouseDragged:
                let a = down.locationInWindow, b = event.locationInWindow
                if hypot(b.x - a.x, b.y - a.y) < 6 { return }
                releaseHeldDown(requeue: event)     // 拖动了：选字
                return
            case .leftMouseUp:
                releaseHeldDown(requeue: event)     // 点一下：输入框的跟踪循环会取到这次松开
                return
            default: break
            }
        } else if !replaying, event.type == .leftMouseDown, event.clickCount == 1, let root = contentView,
                  let hit = root.hitTest(event.locationInWindow) {
            var v: NSView? = hit
            while let cur = v, !(cur is MouseHoldProxy) { v = cur.superview }
            if let proxy = v as? MouseHoldProxy, proxy.acceptsMouseHold(at: event.locationInWindow) {
                heldDown = event
                holdProxy = proxy
                // 按下先压着，「点到就成为 key」得趁这次真实按下做：等松开再重发时窗口服务器可能已经不认了
                if !isKeyWindow { makeKey() }
                holdTimer = Timer.scheduledTimer(withTimeInterval: Self.mouseHoldDelay, repeats: false) { [weak self] _ in
                    guard let self, self.heldDown != nil, let p = self.holdProxy else { return }
                    self.heldDown = nil
                    self.holdTimer = nil
                    self.holdActive = true
                    p.mouseHoldBegan()
                    self.holdWatch += 1
                    self.watchHoldRelease(self.holdWatch)
                }
                RunLoop.main.add(holdTimer!, forMode: .common)
                return
            }
        }
        if event.type == .keyDown, let card = owner {
            if event.keyCode == 53 {                       // ESC
                card.handleEscape()
                return
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
                // 菜单栏应用没有「编辑」菜单，标准编辑快捷键要手动派发给第一响应者
                switch ch {
                case "w": card.handleCloseShortcut(); return
                case "c": card.handleCopyShortcut(); return
                case "v":
                    if card.handlePasteShortcut() { return }
                    if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return }
                case "x": if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self) { return }
                case "a": if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self) { return }
                default: break
                }
            }
            // 输入胶囊上的「指一处」「截一块屏幕」（和字条上的快捷键一样）
            if mods == [.command, .shift], let ch = event.charactersIgnoringModifiers?.lowercased(), ch == "p" || ch == "s",
               card.handleCarryShortcut(ch) { return }
        }
        super.sendEvent(event)
    }
}

// MARK: - 卡片基类：窗口、位置、钉住 / 拖动、动画、键盘

fileprivate class AnswerCardBase: NSObject, NSGestureRecognizerDelegate, AnswerPanelCard, AnswerWindowOwner {
    enum Placement {
        case below(CGPoint)     // 卡片顶边在触点下方 24pt，向下生长
        case above(CGPoint)     // 卡片底边在触点上方 24pt，向上生长
        case free(CGPoint)      // 被拖动过：左上角固定（CG）
    }

    let window = AnswerWindow()
    let chrome = AnswerCardView()
    var onClosed: ((AnswerPanelCard) -> Void)?
    var onStateChanged: ((AnswerPanelCard) -> Void)?

    private(set) var isPinned = false
    private(set) var isClosing = false
    var shownAt: CFTimeInterval = 0
    var placement: Placement = .below(.zero)
    private var drag: (startScreen: NSPoint, startOrigin: NSPoint)?

    /// 活跃（运行中 / 待确认）的卡片点别处不收起
    var isActive: Bool { false }
    var maxHeightRatio: CGFloat { AnswerMetrics.maxHeightRatio }
    var isDismissable: Bool { !isPinned && !isActive && !isClosing }
    var frameCG: CGRect { ScreenGeometry.toCG(window.frame) }
    /// 卡片顶部（拖动卡片的那条）的屏幕位置，CG 坐标
    var headerFrameCG: CGRect {
        let h = chrome.header
        return ScreenGeometry.toCG(window.convertToScreen(h.convert(h.bounds, to: nil)))
    }

    override init() {
        super.init()
        window.owner = self
        window.contentView = chrome
        let h = chrome.header
        h.copyButton.onTap = { [weak self] in self?.copyAll() }
        h.pinButton.onTap = { [weak self] in
            guard let self else { return }
            self.setPinned(!self.isPinned)
        }
        h.closeButton.onTap = { [weak self] in self?.close(animated: true) }
        let pan = NSPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [.direct]   // 注意：含 .indirect 会抛 NSInternalInconsistencyException
        pan.delegate = self
        h.addGestureRecognizer(pan)
        // 三指滑动有手指落在卡片上时，并入全屏层那组触摸一起识别（见 TouchHub）。挂在根视图上：
        // 随航的触摸交给手指下视图的整条父视图链上的识别器，落在正文、滚动区上的手指根视图也收得到
        chrome.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))
    }

    // MARK: AnswerPanelCard

    func hits(_ p: CGPoint) -> Bool { frameCG.contains(p) }
    func onDragHandle(_ p: CGPoint) -> Bool { headerFrameCG.contains(p) }
    var wantsOutsideClicks: Bool { isDismissable }
    func outsideClicked(respectingGrace: Bool) {
        guard isDismissable, !(respectingGrace && CACurrentMediaTime() - shownAt < 0.3) else { return }
        close(animated: true)
    }
    func makeWay() { if isDismissable { close(animated: true) } }

    private weak var heldButton: AnswerIconButton?

    func touchHoldBegan(at p: CGPoint) -> Bool {
        guard let t = holdButton(at: p) else { return false }
        t.button.touchHoldBegan(anchor: t.anchor)
        heldButton = t.button
        return true
    }
    func touchHoldMoved(to p: CGPoint) { heldButton?.touchHoldMoved(toScreen: p) }
    func touchHoldEnded(at p: CGPoint) { heldButton?.touchHoldEnded(atScreen: p); heldButton = nil }

    // MARK: 子类覆写点

    func copyAll() {}
    func willClose() {}
    /// 拖动结束、位置模式变化后重新布局（会夹回屏幕可见区）
    func placementDidChange() {}
    func handleEscape() { close(animated: true) }

    func notifyStateChanged() { onStateChanged?(self) }

    /// Cmd+C：第一响应者是有选中文字的文本视图 → 复制选中内容；否则复制整段答案
    func handleCopyShortcut() {
        if let tv = window.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
            tv.copy(nil)
        } else {
            copyAll()
        }
    }

    func setPinned(_ on: Bool) {
        guard on != isPinned else { return }
        isPinned = on
        chrome.pinned = on
        let b = chrome.header.pinButton
        b.isOn = on
        b.toolTip = on ? "取消钉住" : "钉住"
        b.setAccessibilityLabel(on ? "取消钉住" : "钉住")
        notifyStateChanged()
    }

    private var finalized = false

    func close(animated: Bool) {
        guard !isClosing else { return }
        isClosing = true
        willClose()
        chrome.shimmer.setRunning(false)
        let finalize = { [weak self] in
            guard let self, !self.finalized else { return }
            self.finalized = true
            self.window.orderOut(nil)
            self.chrome.layer?.removeAllAnimations()
            self.onClosed?(self)
        }
        guard animated else { finalize(); return }
        // 兜底：显示器休眠 / 锁屏时窗口动画不推进、完成回调不触发，到时间直接收尾
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finalize() }
        if let layer = chrome.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "transform")
            a.toValue = NSValue(caTransform3D: Self.centeredScale(0.97, in: layer))
            a.duration = 0.16
            a.timingFunction = CAMediaTimingFunction(name: .easeIn)
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            layer.add(a, forKey: "shrink")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { finalize() })
    }

    // MARK: 位置

    static func visibleFrame(containing p: CGPoint) -> CGRect {
        let screen = ScreenGeometry.screen(containing: p) ?? NSScreen.main ?? NSScreen.screens.first
        return screen.map { ScreenGeometry.visibleFrameCG($0) } ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    var currentVisibleFrame: CGRect {
        switch placement {
        case .below(let p), .above(let p):
            return Self.visibleFrame(containing: p)
        case .free:
            let s = ScreenGeometry.screen(for: frameCG) ?? NSScreen.main
            return s.map { ScreenGeometry.visibleFrameCG($0) } ?? frameCG
        }
    }

    /// 优先放在触点下方；下方放不下（且上方更宽裕）才放上方
    func placeNear(_ p: CGPoint, comfortableHeight: CGFloat) {
        let m = AnswerMetrics.self
        let vis = Self.visibleFrame(containing: p)
        let roomBelow = vis.maxY - m.screenMargin - (p.y + m.gapToPoint)
        let roomAbove = (p.y - m.gapToPoint) - (vis.minY + m.screenMargin)
        let want = min(comfortableHeight, vis.height * maxHeightRatio)
        placement = (roomBelow >= want || roomBelow >= roomAbove) ? .below(p) : .above(p)
    }

    func maxHeight(in vis: CGRect) -> CGFloat {
        max(AnswerMetrics.headerHeight + 80, floor(vis.height * maxHeightRatio))
    }

    /// 按位置模式摆放窗口并夹在屏幕可见区内
    func applyFrame(width: CGFloat, height: CGFloat) {
        let m = AnswerMetrics.self
        let vis = currentVisibleFrame
        var x: CGFloat, y: CGFloat
        switch placement {
        case .below(let p): x = p.x - width / 2; y = p.y + m.gapToPoint
        case .above(let p): x = p.x - width / 2; y = p.y - m.gapToPoint - height
        case .free(let topLeft): x = topLeft.x; y = topLeft.y
        }
        x = min(max(x, vis.minX + m.screenMargin), vis.maxX - m.screenMargin - width)
        y = min(max(y, vis.minY + m.screenMargin), vis.maxY - m.screenMargin - height)
        let frame = ScreenGeometry.toNS(CGRect(x: x, y: y, width: width, height: height))
        if frame != window.frame {
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }
        chrome.layoutSubtreeIfNeeded()
    }

    // MARK: 动画

    func animateIn() {
        chrome.layer?.removeAllAnimations()
        window.alphaValue = 0
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "回答卡片")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
        // 兜底：动画若没推进（显示器休眠 / 锁屏），到时间直接显示，绝不留下一张看不见的卡片
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isClosing, self.window.alphaValue < 1 else { return }
            self.window.alphaValue = 1
        }
        shownAt = CACurrentMediaTime()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = chrome.layer else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: Self.centeredScale(0.94, in: layer))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 340
        spring.damping = 26
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    /// 以图层中心为原点的缩放（AppKit 管理的图层 anchorPoint 不一定在中心）
    static func centeredScale(_ s: CGFloat, in layer: CALayer) -> CATransform3D {
        let b = layer.bounds
        let dx = b.width * (0.5 - layer.anchorPoint.x)
        let dy = b.height * (0.5 - layer.anchorPoint.y)
        var t = CATransform3DMakeTranslation(-dx, -dy, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
    }

    // MARK: 拖动（标题栏，鼠标与触摸都支持；拖动即自动钉住）

    func gestureRecognizerShouldBegin(_ g: NSGestureRecognizer) -> Bool {
        !chrome.header.isOnButton(g.location(in: chrome.header))
    }

    // MARK: 全屏层转来的触摸拖动（卡片在全屏层下面，触摸到不了上面的 pan 识别器；模拟鼠标拖动实测不稳）

    /// 点（CG）在卡片顶部、不在顶部按钮上：可以拖
    func canTouchDrag(at p: CGPoint) -> Bool {
        guard headerFrameCG.contains(p) else { return false }
        let h = chrome.header
        return !h.isOnButton(h.convert(window.convertPoint(fromScreen: ScreenGeometry.toNS(p)), from: nil))
    }

    func touchDragBegan(at p: CGPoint) {
        if !isPinned { setPinned(true) }
        drag = (ScreenGeometry.toNS(p), window.frame.origin)
    }

    func touchDragMoved(to p: CGPoint) {
        guard let d = drag else { return }
        let sp = ScreenGeometry.toNS(p)
        window.setFrameOrigin(NSPoint(x: d.startOrigin.x + sp.x - d.startScreen.x, y: d.startOrigin.y + sp.y - d.startScreen.y))
    }

    func touchDragEnded() {
        guard drag != nil else { return }
        drag = nil
        placement = .free(frameCG.origin)
        placementDidChange()
    }

    /// 点（CG）下面能「按住」的按钮（如语音追问；长按追问输入框也算按住麦克风），以及判断滑开用的范围（nil = 按钮自己）
    func holdButton(at p: CGPoint) -> (button: AnswerIconButton, anchor: NSView?)? {
        guard frameCG.contains(p), let root = window.contentView,
              let hit = root.hitTest(window.convertPoint(fromScreen: ScreenGeometry.toNS(p))) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if let b = cur as? AnswerIconButton, b.supportsTouchHold { return (b, nil) }
            if let proxy = cur as? TouchHoldProxy, let t = proxy.touchHoldTarget(for: hit) { return (t.button, t.anchor) }
            v = cur.superview
        }
        return nil
    }

    @objc private func handlePan(_ g: NSPanGestureRecognizer) {
        // 用屏幕坐标计算位移：窗口在移动，窗口坐标系里的位移会抖
        let screenPoint = window.convertPoint(toScreen: g.location(in: nil))
        switch g.state {
        case .began:
            if !isPinned { setPinned(true) }
            drag = (screenPoint, window.frame.origin)
        case .changed:
            guard let d = drag else { return }
            window.setFrameOrigin(NSPoint(x: d.startOrigin.x + screenPoint.x - d.startScreen.x,
                                          y: d.startOrigin.y + screenPoint.y - d.startScreen.y))
        case .ended, .cancelled, .failed:
            guard drag != nil else { return }
            drag = nil
            placement = .free(frameCG.origin)
            placementDidChange()
        default:
            break
        }
    }
}

// MARK: - 简单回答卡片

fileprivate final class AnswerCard: AnswerCardBase {
    enum Phase { case loading, streaming, done, failed }

    private let body = AnswerSimpleBody()
    private var question = ""
    private var answer = ""
    private var phase: Phase = .loading
    private var errorMessage: String?
    private var widthLatch: CGFloat = 0
    private var renderScheduled = false
    private var plainText = ""

    override init() {
        super.init()
        chrome.content = body
    }

    func present(question: String, near p: CGPoint) {
        self.question = question
        answer = ""
        plainText = ""
        errorMessage = nil
        phase = .loading
        widthLatch = 0
        renderScheduled = false

        chrome.header.setQuestion(question)
        body.loading.text = "正在思考"   // 卡片上不写是哪个 AI
        body.textView.textStorage?.setAttributedString(NSAttributedString())
        placeNear(p, comfortableHeight: 260)
        render()
        animateIn()
    }

    func setAnswer(_ text: String, final: Bool) {
        guard !isClosing else { return }
        answer = text
        if final {
            phase = .done
            render(allowShrink: true)
        } else {
            if phase == .loading || phase == .streaming { phase = .streaming }
            scheduleRender()
        }
    }

    func setFailure(_ message: String) {
        guard !isClosing else { return }
        errorMessage = message.isEmpty ? "出错了" : message
        phase = .failed
        render()
    }

    /// 被新的提问取代：还在等待的卡片给出明确结局
    func settleAsInterrupted() {
        switch phase {
        case .loading: setFailure("已被新的提问取代")
        case .streaming: phase = .done; render()
        default: break
        }
    }

    override func willClose() {
        body.loading.setAnimating(false)
    }

    override func copyAll() {
        let text = plainText.isEmpty ? answer : plainText
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        chrome.header.copyButton.flash(symbol: "checkmark", tint: .systemGreen)
    }

    override func placementDidChange() {
        relayout(allowShrink: false, wide: false, naturalWidth: 0)
    }

    // MARK: 渲染

    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.renderScheduled, !self.isClosing else { return }
            self.render()
        }
    }

    private func render(allowShrink: Bool = false) {
        renderScheduled = false
        let loading = phase == .loading
        body.showLoading(loading)
        chrome.shimmer.setRunning(phase == .loading || phase == .streaming)

        if !loading {
            let md = AnswerMarkdown.render(answer)
            let full = NSMutableAttributedString(attributedString: md.text)
            plainText = md.plain
            if phase == .done && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                full.append(AnswerMarkdown.note("（没有返回内容）"))
            }
            if phase == .failed, let msg = errorMessage {
                full.append(AnswerMarkdown.errorParagraph(msg, leadingBreak: full.length > 0))
            }
            let follow = phase == .streaming && isScrolledToBottom
            body.textView.textStorage?.setAttributedString(full)
            relayout(allowShrink: allowShrink, wide: md.wide, naturalWidth: md.naturalWidth)
            if follow { scrollToBottom() }
        } else {
            relayout(allowShrink: false, wide: false, naturalWidth: 0)
        }
    }

    private var isScrolledToBottom: Bool {
        let clip = body.scrollView.contentView
        return clip.bounds.maxY >= body.textView.frame.height - 16
    }

    private func scrollToBottom() {
        let clip = body.scrollView.contentView
        let y = max(0, body.textView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        body.scrollView.reflectScrolledClipView(clip)
    }

    private func relayout(allowShrink: Bool, wide: Bool, naturalWidth: CGFloat) {
        let m = AnswerMetrics.self
        let vis = currentVisibleFrame

        // 宽度：普通回答约 420，含代码 / 表格最多 520；短答案收尾时可以收窄（≥320）；流式过程中只增不减
        let headerWant = chrome.header.preferredWidth
        let bodyWant = naturalWidth > 0 ? naturalWidth + m.textInset.width * 2 + 6 : 0
        let screenMax = vis.width - m.screenMargin * 2
        var width: CGFloat
        switch phase {
        case .loading, .streaming: width = max(m.proseWidth, bodyWant)
        case .done, .failed: width = max(headerWant, bodyWant, m.minWidth)
        }
        width = min(width, wide ? m.wideWidth : m.proseWidth)
        if !allowShrink { width = max(width, widthLatch) }
        width = ceil(min(max(width, m.minWidth), screenMax))
        widthLatch = width

        // 高度：标题栏 + 正文，最多屏幕可见高度的 60%，超出滚动
        let bodyHeight = phase == .loading ? m.loadingBodyHeight : measureTextHeight(width: width)
        let height = ceil(min(m.headerHeight + bodyHeight, maxHeight(in: vis)))
        applyFrame(width: width, height: height)
        body.textView.sizeToFit()
    }

    private func measureTextHeight(width: CGFloat) -> CGFloat {
        let tv = body.textView
        tv.setFrameSize(NSSize(width: width, height: max(tv.frame.height, 1)))
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return 80 }
        tc.containerSize = NSSize(width: width - tv.textContainerInset.width * 2, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        return ceil(lm.usedRect(for: tc).height + tv.textContainerInset.height * 2)
    }
}

/// 简单回答的正文：可滚动 Markdown + 加载中占位
fileprivate final class AnswerSimpleBody: NSView {
    let scrollView = NSScrollView()
    let textView: NSTextView
    let loading = AnswerLoadingView()

    override var isFlipped: Bool { true }

    init() {
        textView = NSTextView(usingTextLayoutManager: false)   // TextKit 1：NSTextBlock 代码块 / 引用
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 80))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = AnswerMetrics.textInset
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.linkTextAttributes = AnswerCardView.linkAttributes

        AnswerCardView.configure(scrollView)
        scrollView.documentView = textView
        addSubview(scrollView)
        addSubview(loading)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func showLoading(_ on: Bool) {
        loading.isHidden = !on
        loading.setAnimating(on)
        scrollView.isHidden = on
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        loading.frame = bounds
    }
}

// MARK: - 卡片外壳视图：毛玻璃 + 标题栏 + 正文槽位 + 可选底栏

fileprivate final class AnswerCardView: NSView {
    let effect = NSVisualEffectView()
    let tint = NSView()
    let header = AnswerHeaderView()
    let separator = NSView()
    let shimmer = AnswerShimmerView()

    /// 正文（填满标题栏与底栏之间）
    var content: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let c = content { addSubview(c, positioned: .below, relativeTo: shimmer) }
            needsLayout = true
        }
    }
    /// 底栏（高度为 footerHeight，为 0 时隐藏）
    var footer: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let f = footer { addSubview(f, positioned: .below, relativeTo: shimmer) }
            needsLayout = true
        }
    }
    var footerHeight: CGFloat = 0 { didSet { needsLayout = true } }
    var pinned = false { didSet { updateColors() } }

    override var isFlipped: Bool { true }

    static let linkAttributes: [NSAttributedString.Key: Any] = [
        .foregroundColor: NSColor.linkColor,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand,
    ]

    static func configure(_ sv: NSScrollView) {
        sv.drawsBackground = false
        sv.contentView.drawsBackground = false
        sv.borderType = .noBorder
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.verticalScrollElasticity = .allowed
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: 120))
        wantsLayer = true
        layer?.cornerRadius = AnswerMetrics.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active          // 应用常驻后台，跟随激活状态会变成灰色材质
        effect.maskImage = Self.roundedMask(radius: AnswerMetrics.cornerRadius)
        addSubview(effect)

        tint.wantsLayer = true
        addSubview(tint)
        addSubview(header)
        separator.wantsLayer = true
        addSubview(separator)
        addSubview(shimmer)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        let h = AnswerMetrics.headerHeight
        effect.frame = bounds
        tint.frame = bounds
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        separator.frame = NSRect(x: 0, y: h - 0.5, width: bounds.width, height: 0.5)
        shimmer.frame = NSRect(x: 0, y: h - 1.5, width: bounds.width, height: 2)
        let fh = footer == nil ? 0 : footerHeight
        footer?.isHidden = fh <= 0
        footer?.frame = NSRect(x: 0, y: bounds.height - fh, width: bounds.width, height: fh)
        content?.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h - fh))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func updateColors() {
        // 与 HUD 卡片相同的配方：hudWindow 毛玻璃 + 半透明铺色 + 细描边；正文更长，铺色稍厚以保证可读
        tint.layer?.backgroundColor = answerCG(answerDynamic(light: NSColor.white.withAlphaComponent(0.5),
                                                             dark: NSColor.black.withAlphaComponent(0.2)))
        let border = pinned
            ? NSColor.controlAccentColor.withAlphaComponent(0.75)
            : answerDynamic(light: NSColor.black.withAlphaComponent(0.1), dark: NSColor.white.withAlphaComponent(0.14))
        layer?.borderColor = answerCG(border)
        layer?.borderWidth = pinned ? 1.5 : 1
        separator.layer?.backgroundColor = answerCG(NSColor.separatorColor)
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - 标题栏：图标 + 问题（单行省略）+ [停止] 复制 / 钉住 / 关闭

fileprivate final class AnswerHeaderView: NSView {
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    let stopButton = AnswerIconButton(symbol: "stop.circle.fill", label: "停止", pointSize: 15)
    let copyButton = AnswerIconButton(symbol: "doc.on.doc", label: "复制答案")
    let pinButton = AnswerIconButton(symbol: "pin", onSymbol: "pin.fill", label: "钉住")
    let closeButton = AnswerIconButton(symbol: "xmark", label: "关闭")
    private var buttons: [AnswerIconButton] { [stopButton, copyButton, pinButton, closeButton] }
    private var visibleButtons: [AnswerIconButton] { buttons.filter { !$0.isHidden } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.proseWidth, height: AnswerMetrics.headerHeight))
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "AI")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        icon.contentTintColor = .controlAccentColor
        addSubview(icon)

        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.isSelectable = false
        addSubview(label)

        stopButton.baseTint = .systemRed
        stopButton.isHidden = true
        buttons.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setQuestion(_ q: String) {
        let oneLine = q.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        label.stringValue = oneLine.isEmpty ? "AI 回答" : oneLine
        label.toolTip = q
        needsLayout = true
    }

    /// 标题栏想要的宽度（问题完整显示时）
    var preferredWidth: CGFloat {
        ceil(label.attributedStringValue.size().width) + 16 + 16 + 8
            + CGFloat(visibleButtons.count) * (AnswerMetrics.buttonSize + 2) + 8 + 10
    }

    func isOnButton(_ p: NSPoint) -> Bool { visibleButtons.contains { $0.frame.insetBy(dx: -2, dy: -2).contains(p) } }

    override func layout() {
        super.layout()
        let h = bounds.height
        let s = AnswerMetrics.buttonSize
        var x = bounds.width - 8 - s
        for b in visibleButtons.reversed() {
            b.frame = NSRect(x: x, y: (h - s) / 2, width: s, height: s)
            x -= s + 2
        }
        icon.frame = NSRect(x: 16, y: (h - 16) / 2, width: 16, height: 16)
        let labelX: CGFloat = 16 + 16 + 8
        let labelH = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: labelX, y: (h - labelH) / 2, width: max(0, x + s - 6 - labelX), height: labelH)
    }
}

/// 图标按钮：NSClickGestureRecognizer 同时接收鼠标点击与随航触摸点按
final class AnswerIconButton: NSView, NSGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    /// 按住：true = 按住到时长，false = 松开。设置后，点按要等确定不是按住才触发
    var onHold: ((Bool) -> Void)? { didSet { if onHold != nil { installHold() } } }
    /// 设置后支持「滑开取消」：按住后手指滑离按钮再松开，回调它而不是 onHold(false)
    var onHoldCancel: (() -> Void)?
    /// 按住时滑出 / 滑回取消范围（滑出时按钮变成红色 ✕）
    var onHoldOutside: ((Bool) -> Void)?
    var isOn = false { didSet { refresh() } }
    /// 打开时的颜色（图标与浅色底；默认强调色）
    var onColor: NSColor? { didSet { refresh() } }
    /// 常态图标颜色（默认次要文字色）
    var baseTint: NSColor? { didSet { refresh() } }
    /// 变暗且不响应（例如「正在停止…」）
    var dimmed = false { didSet { alphaValue = dimmed ? 0.4 : 1 } }
    /// 实心底色（Agent 卡片输入胶囊右端的 ↑ / ■：白底黑字）；nil = 透明底、悬停时浅色
    var fill: NSColor? { didSet { refresh() } }
    /// 打开时的实心底色（锁定了主会话的锚：白底黑字，和钉住的浅灰底分开）；nil = 打开时用 onColor 的浅色底
    var onFill: NSColor? { didSet { refresh() } }
    /// 自己画的图标（模板图，按 tint 上色；没有对应的 SF Symbol 时用，如锚）；设了就不用 symbol
    var templateImage: NSImage? { didSet { refresh() } }
    /// 图标右边的字（「修改」「重说」）；设了以后图标靠左
    var title: String? {
        didSet {
            titleLabel.stringValue = title ?? ""
            titleLabel.isHidden = title == nil
            needsLayout = true
        }
    }
    /// 带字时想要的宽度
    var preferredWidth: CGFloat {
        guard title != nil else { return bounds.width }
        return ceil(8 + 16 + 4 + titleLabel.intrinsicContentSize.width + 10)
    }

    private let imageView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var symbol: String
    private var onSymbol: String
    private var pointSize: CGFloat
    private var hovering = false
    private var flashSymbol: String?
    private var flashTint: NSColor?
    private var flashToken = 0
    private let click = NSClickGestureRecognizer()
    private var press: NSPressGestureRecognizer?
    private var holding = false
    private var holdID = 0
    private var holdOutside = false
    /// 离按钮多远算滑开
    private static let holdCancelReach: CGFloat = 40

    init(symbol: String, onSymbol: String? = nil, label: String, pointSize: CGFloat = 12) {
        self.symbol = symbol
        self.onSymbol = onSymbol ?? symbol
        self.pointSize = pointSize
        super.init(frame: NSRect(x: 0, y: 0, width: AnswerMetrics.buttonSize, height: AnswerMetrics.buttonSize))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        imageView.imageScaling = .scaleNone
        addSubview(imageView)
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.isHidden = true
        addSubview(titleLabel)
        toolTip = label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)

        click.target = self
        click.action = #selector(tapped(_:))
        click.allowedTouchTypes = [.direct]   // 鼠标点击不受此项影响；含 .indirect 会抛异常
        addGestureRecognizer(click)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() {
        super.layout()
        guard title != nil else { imageView.frame = bounds; return }
        imageView.frame = NSRect(x: 8, y: 0, width: 16, height: bounds.height)
        let h = ceil(titleLabel.intrinsicContentSize.height)
        titleLabel.frame = NSRect(x: 8 + 16 + 4, y: (bounds.height - h) / 2, width: max(0, bounds.width - 8 - 16 - 4 - 6), height: h)
    }

    /// 换图标（输入胶囊右端：麦克风 / ↑ / ■）
    func setSymbol(_ name: String, onSymbol: String? = nil, pointSize size: CGFloat? = nil) {
        symbol = name
        self.onSymbol = onSymbol ?? name
        if let size { pointSize = size }
        refresh()
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    override func accessibilityPerformPress() -> Bool {
        guard !dimmed else { return false }
        onTap?()
        return true
    }

    @objc private func tapped(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, !dimmed else { return }
        // 轻微按压反馈
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0.45
        a.toValue = 1
        a.duration = 0.2
        layer?.add(a, forKey: "press")
        onTap?()
    }

    private func installHold() {
        guard press == nil else { return }
        let p = NSPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        p.minimumPressDuration = 0.35
        p.allowableMovement = 20   // 笔尖按住时的轻微晃动
        p.allowedTouchTypes = [.direct]
        p.delegate = self
        addGestureRecognizer(p)
        press = p
        click.delegate = self
    }

    // MARK: 全屏层转来的触摸按住（卡片在全屏层下面）。模拟的按住鼠标这里的 NSPressGestureRecognizer 不认（实测），
    // 也不能靠 watchRelease 轮询硬件按键判断松手（模拟事件不改硬件状态）：开始、移动、松手都由全屏层直接告诉按钮

    var supportsTouchHold: Bool { onHold != nil && !dimmed }

    /// 触摸按住时判断「滑开取消」用的范围（长按输入框时是输入框）；nil = 按钮自己
    private weak var holdAnchor: NSView?
    /// 按下那一刻按钮（或长按的输入框）在屏幕上的位置：滑开按它算。按住期间卡片会挪（Agent 还在往下写、
    /// 卡片栏少了一张、录音时输入胶囊变样子），按钮跟着跑开，手指没动松手也被当成滑开、说的话就丢了
    private var holdRect: NSRect?

    private func captureHoldRect() {
        let v = holdAnchor ?? self
        holdRect = v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) }
    }

    func touchHoldBegan(anchor: NSView? = nil) {
        guard supportsTouchHold, !holding else { return }
        holding = true
        holdOutside = false
        holdAnchor = anchor
        captureHoldRect()
        holdID += 1   // 作废可能还在跑的 watchRelease
        onHold?(true)
    }

    func touchHoldMoved(toScreen p: CGPoint) {
        guard holding else { return }
        setHoldOutside(isOutside(screen: ScreenGeometry.toNS(p)))
    }

    func touchHoldEnded(atScreen p: CGPoint) {
        guard holding else { return }
        touchHoldMoved(toScreen: p)
        holdAnchor = nil
        endHold()
    }

    @objc private func pressed(_ g: NSPressGestureRecognizer) {
        switch g.state {
        case .began:
            guard !dimmed else { return }
            holding = true
            holdOutside = false
            holdAnchor = nil
            captureHoldRect()
            holdID += 1
            onHold?(true)
            watchRelease(holdID)
        case .changed:
            updateHoldOutside(g.location(in: self))
        case .ended, .cancelled, .failed:
            guard holding else { return }
            if g.state == .ended { updateHoldOutside(g.location(in: self)) }
            endHold()
        default:
            break
        }
    }

    /// p：自己坐标里的点
    private func updateHoldOutside(_ p: NSPoint) {
        guard let w = window else { return }
        setHoldOutside(isOutside(screen: w.convertPoint(toScreen: convert(p, to: nil))))
    }

    /// 屏幕上的点（NS）离按下时的位置超过 holdCancelReach 才算滑开
    private func isOutside(screen p: NSPoint) -> Bool {
        let r = Self.holdCancelReach
        guard let rect = holdRect else { return false }
        return !rect.insetBy(dx: -r, dy: -r).contains(p)
    }

    private func setHoldOutside(_ out: Bool) {
        guard holding, onHoldCancel != nil else { return }
        guard out != holdOutside else { return }
        holdOutside = out
        refresh()
        onHoldOutside?(out)
    }

    /// 松手：在按钮附近 = 结束（onHold(false)），滑开了 = 取消
    private func endHold() {
        holding = false
        holdRect = nil
        let cancel = holdOutside && onHoldCancel != nil
        holdOutside = false
        refresh()
        if cancel { onHoldCancel?() } else { onHold?(false) }
    }

    /// 兜底：松手的抬起可能被别的应用的事件 tap 吞掉（实测：输入法的语音条开着时），手势收不到结束，
    /// 主线程还一直停在事件追踪模式（普通 Timer 不走）。按住期间轮询硬件按键：松开了就当松手，复位手势，
    /// 给本应用补一个抬起（AppKit 的鼠标追踪还在等它），再给系统补一个（见 releaseSwallowedMouseUp）
    private func watchRelease(_ id: Int, sawDown: Bool = false, upPolls: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.holding, self.holdID == id else { return }
            if CGEventSource.buttonState(.hidSystemState, button: .left) {
                // 拖动事件也可能被吞：真按键按着时指针跟着走，按指针位置判断滑开（手指触摸不动指针，不能这样判断）
                if let w = self.window { self.updateHoldOutside(self.convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)) }
                self.watchRelease(id, sawDown: true)
                return
            }
            // 没见过按下状态（随航的笔不经硬件状态）就不判断；松开要连续两次才算
            guard sawDown, upPolls >= 1 else { self.watchRelease(id, sawDown: sawDown, upPolls: sawDown ? upPolls + 1 : 0); return }
            Log.diag("卡片按钮「\(self.accessibilityLabel() ?? "")」没收到抬起，按键已松开 → 按松手处理并补一个抬起")
            self.endHold()
            for g in [self.click, self.press].compactMap({ $0 }) { g.isEnabled = false; g.isEnabled = true }
            if let w = self.window,
               let up = NSEvent.mouseEvent(with: .leftMouseUp, location: w.convertPoint(fromScreen: NSEvent.mouseLocation), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 0) {
                NSApp.postEvent(up, atStart: false)   // 只进本应用的事件队列，不是全局事件
            }
            Self.releaseSwallowedMouseUp(until: ProcessInfo.processInfo.systemUptime + 1)
        }
    }

    /// 抬起是在系统事件流里被吞的，窗口服务器没看到：它仍当按键按着、这次点击归这张卡片，
    /// 下一次按下会被它丢掉（实测：滑开取消后第一次长按没反应，按下根本到不了卡片，抬起倒能到；
    /// 点一下卡片或再按一次才恢复）。等吞事件的 tap 撤掉（语音条关掉后约 0.1s），在指针当前位置
    /// 补一个真正的抬起让它收尾。期间用户又按下了就不补，免得打断这次按住
    static func releaseSwallowedMouseUp(until deadline: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard !CGEventSource.buttonState(.hidSystemState, button: .left) else {
                Log.diag("补系统抬起：用户已再次按下，不补")
                return
            }
            if !Coordinator.foreignMouseTapOwners().isEmpty, ProcessInfo.processInfo.systemUptime < deadline {
                releaseSwallowedMouseUp(until: deadline)
                return
            }
            Log.diag("卡片按钮的抬起被吞 → 给系统补一个抬起")
            EventSynth.post(.leftMouseUp, at: ScreenGeometry.toCG(NSEvent.mouseLocation))
        }
    }

    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRequireFailureOf other: NSGestureRecognizer) -> Bool {
        g === click && other === press
    }

    /// 临时换一个图标（例如复制成功显示 ✓），1.2s 后恢复
    func flash(symbol: String, tint: NSColor) {
        flashToken += 1
        let t = flashToken
        flashSymbol = symbol
        flashTint = tint
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.flashToken == t else { return }
            self.flashSymbol = nil
            self.flashTint = nil
            self.refresh()
        }
    }

    /// 脉动（例如追问语音进行中的麦克风）
    func setPulsing(_ on: Bool) {
        guard let layer else { return }
        if on {
            guard layer.animation(forKey: "pulse") == nil else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1
            a.toValue = 0.35
            a.duration = 0.6
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(a, forKey: "pulse")
        } else {
            layer.removeAnimation(forKey: "pulse")
        }
    }

    private func refresh() {
        let name = holdOutside ? "xmark" : flashSymbol ?? (isOn ? onSymbol : symbol)
        if let t = templateImage, !holdOutside, flashSymbol == nil {
            imageView.image = t
        } else {
            imageView.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        }
        let on = onColor ?? .controlAccentColor
        let tint = holdOutside ? .systemRed : flashTint ?? (isOn ? on : (baseTint ?? .secondaryLabelColor))
        imageView.contentTintColor = tint
        titleLabel.textColor = tint
        let bg: NSColor
        if let fill, !isOn {
            bg = hovering ? (fill.blended(withFraction: 0.1, of: .black) ?? fill) : fill
        } else if isOn, let f = onFill {
            bg = hovering ? (f.blended(withFraction: 0.08, of: .black) ?? f) : f
        } else if isOn {
            bg = on.withAlphaComponent(0.18)
        } else if hovering {
            bg = answerDynamic(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.white.withAlphaComponent(0.1))
        } else {
            bg = .clear
        }
        layer?.backgroundColor = answerCG(bg)
    }
}

// MARK: - 加载中：「xx 正在思考」+ 三个依次呼吸的圆点

fileprivate final class AnswerLoadingView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var dots: [CALayer] = []
    /// 文字左边距（简单卡片与正文对齐；Agent 时间线里为 0）
    var leftInset: CGFloat = AnswerMetrics.textInset.width { didSet { needsLayout = true } }
    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; needsLayout = true }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        addSubview(label)
        for _ in 0..<3 {
            let d = CALayer()
            d.cornerRadius = 2.5
            layer?.addSublayer(d)
            dots.append(d)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        let size = label.intrinsicContentSize
        let x = leftInset
        label.frame = NSRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, d) in dots.enumerated() {
            d.frame = CGRect(x: label.frame.maxX + 4 + CGFloat(i) * 9, y: bounds.height / 2 - 1, width: 5, height: 5)
            d.backgroundColor = answerCG(.controlAccentColor)
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setAnimating(_ on: Bool) {
        for (i, d) in dots.enumerated() {
            if on {
                guard d.animation(forKey: "breath") == nil else { continue }
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = 0.2
                a.toValue = 1
                a.duration = 0.45
                a.autoreverses = true
                a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                a.beginTime = CACurrentMediaTime() + Double(i) * 0.15
                a.fillMode = .backwards
                d.add(a, forKey: "breath")
            } else {
                d.removeAnimation(forKey: "breath")
            }
        }
    }
}

// MARK: - 流光：标题栏下沿一道横扫的强调色光带（加载 / 流式输出期间）

fileprivate final class AnswerShimmerView: NSView {
    private let gradient = CAGradientLayer()
    private var running = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.locations = [0, 0.15, 0.3]
        layer?.addSublayer(gradient)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        let accent = NSColor.controlAccentColor
        gradient.colors = [answerCG(accent.withAlphaComponent(0)), answerCG(accent.withAlphaComponent(0.9)), answerCG(accent.withAlphaComponent(0))]
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setRunning(_ on: Bool) {
        guard on != running else { return }
        running = on
        isHidden = !on
        if on {
            let a = CABasicAnimation(keyPath: "locations")
            a.fromValue = [-0.3, -0.15, 0.0]
            a.toValue = [1.0, 1.15, 1.3]
            a.duration = 1.3
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            gradient.add(a, forKey: "sweep")
        } else {
            gradient.removeAnimation(forKey: "sweep")
        }
    }
}

// MARK: - Markdown 表格

/// 回答里的表格：真的表格（NSTextTable，只有 TextKit 1 排得出来；回答正文都是 TextKit 1）。
/// NSTextTable 自带的自动布局不看内容、各列平分，所以列宽自己分，而且排版时拿到当时能用的宽度才算：
/// 放得下就按每列内容的宽度（不撑满整行）；放不下时，比平均宽度窄的列保持一行不折，
/// 剩下的宽度按内容多少分给长的列（各列折出来的行数差不多），格子里折行。
final class AnswerTable: NSTextTable {
    /// 每列内容不折行时的宽度（tableParagraphs 量好）
    var natural: [CGFloat] = []
    private let rows: Int
    private var fittedFor: CGFloat = -1
    private var widths: [CGFloat] = []
    /// 用到的格子（弱引用：格子强引用着表格，反过来会循环）
    private let cells = NSHashTable<NSTextTableBlock>.weakObjects()
    static let cellPadX: CGFloat = 7
    static let tablePadX: CGFloat = 3
    /// 长的列最窄（约 4 个字）
    static let minFlexWidth: CGFloat = 56

    init(columns: Int, rows: Int) {
        self.rows = rows
        super.init()
        numberOfColumns = columns
        layoutAlgorithm = .fixedLayoutAlgorithm
        collapsesBorders = true
        backgroundColor = AnswerMarkdown.blockBackground
        setWidth(5, type: .absoluteValueType, for: .margin, edge: .minY)
        setWidth(5, type: .absoluteValueType, for: .margin, edge: .maxY)
        setWidth(Self.tablePadX, type: .absoluteValueType, for: .padding, edge: .minX)
        setWidth(Self.tablePadX, type: .absoluteValueType, for: .padding, edge: .maxX)
        setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
        setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 第 row 行第 column 列的格子；表头下面一条细线，行与行之间更淡的细线
    func cell(row: Int, column: Int) -> NSTextTableBlock {
        let b = NSTextTableBlock(table: self, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        b.setWidth(Self.cellPadX, type: .absoluteValueType, for: .padding, edge: .minX)
        b.setWidth(Self.cellPadX, type: .absoluteValueType, for: .padding, edge: .maxX)
        b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .minY)
        b.setWidth(4, type: .absoluteValueType, for: .padding, edge: .maxY)
        if row == 0 && rows > 1 {
            b.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            b.setBorderColor(.separatorColor, for: .maxY)
        } else if row < rows - 1 {
            b.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .maxY)
            b.setBorderColor(NSColor.separatorColor.withAlphaComponent(0.5), for: .maxY)
        }
        cells.add(b)
        return b
    }

    override func rect(for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
                       textContainer: NSTextContainer, characterRange: NSRange) -> NSRect {
        cells.add(block)   // 段落样式被复制过的话，实际排版用的可能是另一份格子
        fit(rect.width)
        if block.startingColumn < widths.count {
            block.setValue(widths[block.startingColumn], type: .absoluteValueType, for: .width)
        }
        return super.rect(for: block, layoutAt: startingPoint, in: rect, textContainer: textContainer, characterRange: characterRange)
    }

    /// 按总宽分列宽，写到所有格子上（固定布局排一格时会读同一行别的格子的宽度，只改这一格会排乱）
    private func fit(_ total: CGFloat) {
        guard total != fittedFor, !natural.isEmpty else { return }
        fittedFor = total
        widths = Self.columnWidths(natural: natural,
                                   available: total - 2 * Self.tablePadX - 2 * Self.cellPadX * CGFloat(natural.count))
        for b in cells.allObjects where b.startingColumn < widths.count {
            b.setValue(widths[b.startingColumn], type: .absoluteValueType, for: .width)
        }
    }

    /// 列宽：放得下按内容。放不下时，窄于平均的列保持内容宽（反复算：去掉它们以后平均会变大），
    /// 其余的按内容宽按比例分剩下的，每列至少 minFlexWidth（内容本来更窄的按内容）；保底挤超了，从宽的列里按比例扣回来
    static func columnWidths(natural: [CGFloat], available: CGFloat) -> [CGFloat] {
        let n = natural.count
        let avail = max(0, available)
        if natural.reduce(0, +) <= avail { return natural }
        var fixed = Set<Int>()
        while true {
            let flex = (0..<n).filter { !fixed.contains($0) }
            guard !flex.isEmpty else { break }
            let fair = (avail - fixed.reduce(0) { $0 + natural[$1] }) / CGFloat(flex.count)
            let small = flex.filter { natural[$0] <= fair }
            if small.isEmpty { break }
            fixed.formUnion(small)
        }
        let flex = (0..<n).filter { !fixed.contains($0) }
        let rest = avail - fixed.reduce(0) { $0 + natural[$1] }
        let flexSum = max(1, flex.reduce(0) { $0 + natural[$1] })
        let floorW = { (i: Int) in min(natural[i], minFlexWidth) }
        var w = natural
        for i in flex { w[i] = max(floorW(i), floor(rest * natural[i] / flexSum)) }
        let over = w.reduce(0, +) - avail
        if over > 0 {
            let give = flex.reduce(0) { $0 + (w[$1] - floorW($1)) }
            if give > 0 { for i in flex { w[i] = max(floorW(i), w[i] - ceil(over * (w[i] - floorW(i)) / give)) } }
        }
        return w
    }
}

// MARK: - Markdown → NSAttributedString

enum AnswerMarkdown {
    struct Output {
        let text: NSAttributedString
        let plain: String          // 复制用纯文本（已去掉 Markdown 记号）
        let wide: Bool             // 含代码块 / 表格：允许更宽的卡片
        let naturalWidth: CGFloat  // 不折行时最宽一行的宽度
    }

    static let bodySize: CGFloat = 13.5
    static let codeSize: CGFloat = 12
    static let bodyLineSpacing: CGFloat = 3.5

    static let inlineCodeBackground = answerDynamic(light: NSColor.black.withAlphaComponent(0.07),
                                                    dark: NSColor.white.withAlphaComponent(0.12))
    static let blockBackground = answerDynamic(light: NSColor.black.withAlphaComponent(0.05),
                                               dark: NSColor.white.withAlphaComponent(0.08))

    private struct Paragraph {
        var text: NSMutableAttributedString
        var style: NSMutableParagraphStyle
        var plain: String?        // nil：复制的纯文本里不单独占一行（表格里除每行最后一格以外的格子）
        var inBlock: Bool
    }

    static func render(_ markdown: String) -> Output {
        var paras: [Paragraph] = []
        var wide = false
        var gap: CGFloat = 0
        var fence: (block: NSTextBlock, marker: String)?
        var quoteBlock: NSTextBlock?

        func push(_ text: NSMutableAttributedString, _ style: NSMutableParagraphStyle, plain: String?, inBlock: Bool = false, minGap: CGFloat = 0) {
            if !inBlock {
                style.paragraphSpacingBefore = paras.isEmpty ? 0 : max(gap, minGap, style.paragraphSpacingBefore)
            }
            gap = 0
            paras.append(Paragraph(text: text, style: style, plain: plain, inBlock: inBlock))
        }

        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let (indent, rest) = splitIndent(line)
            let trimmed = rest.trimmingCharacters(in: .whitespaces)

            // 代码块围栏（流式输出时可能没有闭合，余下内容都按代码显示）
            if let f = fence {
                if trimmed.hasPrefix(f.marker) && trimmed.allSatisfy({ String($0) == String(f.marker.first!) }) {
                    fence = nil
                    gap = 6
                } else {
                    let s = NSMutableAttributedString(string: line.isEmpty ? " " : line,
                                                      attributes: [.font: mono(codeSize), .foregroundColor: NSColor.labelColor])
                    let p = paragraphStyle(lineSpacing: 1.5)
                    p.textBlocks = [f.block]
                    push(s, p, plain: line, inBlock: true)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = (makeBlock(background: true, quote: false), String(trimmed.prefix(3)))
                quoteBlock = nil
                wide = true
                continue
            }
            if trimmed.isEmpty {
                gap = max(gap, 8)
                quoteBlock = nil
                continue
            }

            // 表格：先收集连续的表格行，排成真的表格（每格一段，列宽跟着卡片宽度分，见 AnswerTable）；对齐行（|---|:--:|）省略
            if trimmed.hasPrefix("|") {
                var rows: [[String]] = []
                var j = index - 1
                while j < lines.count {
                    let t = lines[j].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix("|") else { break }
                    if !isTableSeparator(t) { rows.append(tableCells(t)) }
                    j += 1
                }
                index = j
                for p in tableParagraphs(rows) { push(p.text, p.style, plain: p.plain, inBlock: true) }
                quoteBlock = nil
                wide = true
                continue
            }

            // 引用
            if trimmed.hasPrefix(">") {
                var content = Substring(trimmed)
                while content.first == ">" { content = content.dropFirst(); content = content.drop { $0 == " " } }
                if quoteBlock == nil { quoteBlock = makeBlock(background: false, quote: true) }
                let s = inline(String(content), font: .systemFont(ofSize: bodySize), color: .secondaryLabelColor)
                let p = paragraphStyle(lineSpacing: bodyLineSpacing)
                p.textBlocks = [quoteBlock!]
                push(s, p, plain: String(content), inBlock: true)
                continue
            }
            quoteBlock = nil

            // 分隔线
            if isRule(trimmed) {
                let s = NSMutableAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 2)])
                let p = paragraphStyle(lineSpacing: 0)
                p.textBlocks = [makeRuleBlock()]
                push(s, p, plain: "———", inBlock: true)
                continue
            }

            // 标题
            if let (level, content) = heading(trimmed) {
                let size: CGFloat = [17, 15.5, 14.5][min(level, 3) - 1]
                let s = inline(content, font: .systemFont(ofSize: size, weight: .bold), color: .labelColor)
                let p = paragraphStyle(lineSpacing: 2)
                p.paragraphSpacing = 2
                push(s, p, plain: content, minGap: 10)
                continue
            }

            // 列表（无序 / 有序 / 任务）
            if let item = listItem(trimmed) {
                let level = CGFloat(min(indent / 2, 4))
                var marker = item.ordered ?? ["•", "◦", "▪"][Int(level) % 3]
                var content = item.content
                if content.hasPrefix("[ ] ") { marker = "☐"; content = String(content.dropFirst(4)) }
                else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") { marker = "☑"; content = String(content.dropFirst(4)) }
                let font = NSFont.systemFont(ofSize: bodySize)
                // 有序列表至少按两位数字预留宽度，「9.」与「10.」的正文才能对齐
                let reserve = item.ordered == nil ? 14 : ceil(("00." as NSString).size(withAttributes: [.font: font]).width) + 6
                let markerWidth = max(reserve, ceil((marker as NSString).size(withAttributes: [.font: font]).width) + 6)
                let base = level * 16
                let p = paragraphStyle(lineSpacing: bodyLineSpacing)
                p.firstLineHeadIndent = base
                p.headIndent = base + markerWidth
                p.tabStops = [NSTextTab(textAlignment: .left, location: base + markerWidth)]
                let s = NSMutableAttributedString(string: marker + "\t", attributes: [
                    .font: font,
                    .foregroundColor: item.ordered == nil ? NSColor.secondaryLabelColor : NSColor.labelColor,
                ])
                s.append(inline(content, font: font, color: .labelColor))
                push(s, p, plain: marker + " " + content, minGap: 3)
                continue
            }

            // 普通段落：模型输出里的单个换行按换行显示（中文回答常这样排版）
            let s = inline(trimmed, font: .systemFont(ofSize: bodySize), color: .labelColor)
            push(s, paragraphStyle(lineSpacing: bodyLineSpacing), plain: trimmed, minGap: 3)
        }

        // 拼接：每段末尾的换行沿用该段的段落样式
        let out = NSMutableAttributedString()
        for (i, para) in paras.enumerated() {
            let t = para.text
            if i < paras.count - 1 {
                // 换行符只带字体：不继承行尾的行内代码底色 / 链接 / 删除线（否则底色会延伸到行末）
                let font = t.length > 0 ? t.attribute(.font, at: t.length - 1, effectiveRange: nil) : nil
                t.append(NSAttributedString(string: "\n", attributes: font.map { [.font: $0] } ?? [:]))
            }
            t.addAttribute(.paragraphStyle, value: para.style, range: NSRange(location: 0, length: t.length))
            out.append(t)
        }
        let natural = paras.isEmpty ? 0 : ceil(out.boundingRect(
            with: NSSize(width: 4000, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).width) + (wide ? 24 : 0)
        return Output(text: out, plain: paras.compactMap(\.plain).joined(separator: "\n"), wide: wide, naturalWidth: natural)
    }

    static func tableCells(_ row: String) -> [String] {
        var cells = row.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if row.hasSuffix("|"), cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    /// 表格：每格一段，排进一张 AnswerTable（列宽排版时按当时的宽度分，放不下格子里折行）；首行加粗。
    /// 复制的纯文本还是一行一行、格子之间用制表符隔开（只挂在每行最后一格上）
    static func tableParagraphs(_ rows: [[String]]) -> [(text: NSMutableAttributedString, style: NSMutableParagraphStyle, plain: String?)] {
        guard !rows.isEmpty else { return [] }
        let size: CGFloat = 12.5
        let bold = NSFont.systemFont(ofSize: size, weight: .semibold)
        let regular = NSFont.systemFont(ofSize: size)
        let columns = rows.map(\.count).max() ?? 0
        let table = AnswerTable(columns: columns, rows: rows.count)
        var natural = [CGFloat](repeating: 0, count: columns)
        var out: [(text: NSMutableAttributedString, style: NSMutableParagraphStyle, plain: String?)] = []
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                // 格子里的 <br> 换行（用行分隔符，不另起一段）
                let raw = c < row.count ? row[c] : ""
                let cell = raw.replacingOccurrences(of: "<br\\s*/?>", with: "\u{2028}", options: [.regularExpression, .caseInsensitive])
                let a = inline(cell, font: r == 0 ? bold : regular, color: .labelColor)
                if a.length == 0 { a.append(NSAttributedString(string: " ", attributes: [.font: regular])) }   // 空格子也要占一段，表格才排得齐
                natural[c] = max(natural[c], ceil(a.size().width) + 1)
                let p = paragraphStyle(lineSpacing: 2)
                p.textBlocks = [table.cell(row: r, column: c)]
                out.append((a, p, c == columns - 1 ? row.joined(separator: "\t") : nil))
            }
        }
        table.natural = natural
        return out
    }

    /// 渲染后的纯文字（行内记号已去掉）：表格每格是一段，同一行的格子用制表符连回一行，格子里的换行变空格
    static func flattened(_ s: NSAttributedString) -> String {
        let ns = s.string as NSString
        var lines: [String] = []
        var lastCell: NSTextTableBlock?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { sub, range, _, _ in
            let style = range.length > 0 ? s.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
            let cell = style?.textBlocks.last as? NSTextTableBlock
            let text = (sub ?? "").replacingOccurrences(of: "\u{2028}", with: " ")
            if let cell, let last = lastCell, last.table === cell.table, last.startingRow == cell.startingRow, !lines.isEmpty {
                lines[lines.count - 1] += "\t" + text
            } else {
                lines.append(text)
            }
            lastCell = cell
        }
        return lines.joined(separator: "\n")
    }

    /// 失败提示段落（红色）
    static func errorParagraph(_ message: String, leadingBreak: Bool) -> NSAttributedString {
        let p = paragraphStyle(lineSpacing: 2)
        p.paragraphSpacingBefore = leadingBreak ? 10 : 0
        return NSAttributedString(string: (leadingBreak ? "\n" : "") + "⚠︎ " + message, attributes: [
            .font: NSFont.systemFont(ofSize: bodySize, weight: .medium),
            .foregroundColor: NSColor.systemRed,
            .paragraphStyle: p,
        ])
    }

    static func note(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: bodySize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraphStyle(lineSpacing: 2),
        ])
    }

    // MARK: 行内

    static func inline(_ text: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    f = mono(max(font.pointSize - 1.5, 10))
                    attrs[.backgroundColor] = inlineCodeBackground
                }
                if intent.contains(.stronglyEmphasized) { f = bolder(f) }
                if intent.contains(.emphasized) { attrs[.obliqueness] = 0.16 }   // 中文字体没有斜体，用倾斜模拟
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            if let url = run.link { attrs[.link] = url }
            attrs[.font] = f
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    // MARK: 工具

    static func paragraphStyle(lineSpacing: CGFloat) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        p.lineBreakMode = .byWordWrapping
        return p
    }

    static func mono(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func bolder(_ f: NSFont) -> NSFont {
        f.fontDescriptor.symbolicTraits.contains(.monoSpace)
            ? .monospacedSystemFont(ofSize: f.pointSize, weight: .bold)
            : .systemFont(ofSize: f.pointSize, weight: .bold)
    }

    /// 代码块 / 表格（底色）或引用（左侧强调色竖线）
    static func makeBlock(background: Bool, quote: Bool) -> NSTextBlock {
        let b = NSTextBlock()
        b.setValue(100, type: .percentageValueType, for: .width)
        b.setWidth(5, type: .absoluteValueType, for: .margin, edge: .minY)
        b.setWidth(5, type: .absoluteValueType, for: .margin, edge: .maxY)
        if background {
            b.backgroundColor = blockBackground
            b.setWidth(10, type: .absoluteValueType, for: .padding)
            b.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minY)
            b.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxY)
        }
        if quote {
            b.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            b.setBorderColor(NSColor.controlAccentColor.withAlphaComponent(0.6), for: .minX)
            b.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        }
        return b
    }

    static func makeRuleBlock() -> NSTextBlock {
        let b = NSTextBlock()
        b.setValue(100, type: .percentageValueType, for: .width)
        b.setWidth(8, type: .absoluteValueType, for: .margin, edge: .minY)
        b.setWidth(6, type: .absoluteValueType, for: .margin, edge: .maxY)
        b.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
        b.setBorderColor(.separatorColor, for: .minY)
        return b
    }

    /// 前导缩进（制表符算 4 个空格）
    static func splitIndent(_ line: String) -> (Int, String) {
        var n = 0
        var idx = line.startIndex
        while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            n += line[idx] == "\t" ? 4 : 1
            idx = line.index(after: idx)
        }
        return (n, String(line[idx...]))
    }

    static func heading(_ s: String) -> (Int, String)? {
        let hashes = s.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = s.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        var content = rest.trimmingCharacters(in: .whitespaces)
        while content.hasSuffix("#") { content.removeLast() }   // 可选的结尾 #
        return (hashes, content.trimmingCharacters(in: .whitespaces))
    }

    static func listItem(_ s: String) -> (ordered: String?, content: String)? {
        if let f = s.first, "-*+".contains(f), s.dropFirst().first == " " {
            return (nil, String(s.dropFirst(2)))
        }
        let digits = s.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = s.dropFirst(digits.count)
        guard let d = after.first, d == "." || d == ")", after.dropFirst().first == " " else { return nil }
        return (digits + ".", String(after.dropFirst(2)))
    }

    static func isRule(_ s: String) -> Bool {
        let compact = s.filter { $0 != " " }
        guard compact.count >= 3, let c = compact.first, "-*_".contains(c) else { return false }
        return compact.allSatisfy { $0 == c }
    }

    static func isTableSeparator(_ s: String) -> Bool {
        s.contains("-") && s.allSatisfy { "|-: ".contains($0) }
    }
}

// MARK: - Agent 对话卡片用的零件（过程里的步骤、回答正文、输入框；外壳在 AgentCardShell.swift）

final class AgentFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 时间线条目基类：measure(width:) 负责排版子视图并返回高度
class AgentItemView: NSView {
    override var isFlipped: Bool { true }
    var gapBefore: CGFloat { 8 }
    func measure(width: CGFloat) -> CGFloat { 0 }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

func agentLabel(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                            wraps: Bool = true, selectable: Bool = false, mono: Bool = false) -> NSTextField {
    let f = wraps ? NSTextField(wrappingLabelWithString: "") : NSTextField(labelWithString: "")
    f.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    f.textColor = color
    f.isSelectable = selectable
    f.drawsBackground = false
    f.isBordered = false
    if !wraps {
        f.lineBreakMode = .byTruncatingTail
        f.maximumNumberOfLines = 1
    }
    return f
}

/// 文本框在给定宽度下的实际尺寸（与绘制一致）
func agentFit(_ f: NSTextField, width: CGFloat) -> NSSize {
    f.preferredMaxLayoutWidth = width
    let s = f.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 100_000)) ?? .zero
    return NSSize(width: ceil(min(s.width, width)), height: ceil(s.height))
}

func agentSymbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold) -> NSImage? {
    (NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "circle", accessibilityDescription: nil))?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight))
}

/// 点按切换（鼠标点击 + 随航触摸）
func agentAddTap(_ view: NSView, target: AnyObject, action: Selector) {
    let g = NSClickGestureRecognizer(target: target, action: action)
    g.allowedTouchTypes = [.direct]
    view.addGestureRecognizer(g)
}

// MARK: 思考摘要（灰色小字，默认只显示最后两行，点按展开 / 收起）

final class AgentThoughtView: AgentItemView {
    var text = "" { didSet { if text != oldValue { cache = nil } } }
    var onToggle: (() -> Void)?
    private var expanded = false
    private let icon = NSImageView()
    private let title = agentLabel(size: 11.5, weight: .semibold, color: .secondaryLabelColor, wraps: false)
    private let chevron = NSImageView()
    private let body = agentLabel(size: 12, color: .secondaryLabelColor)
    private var cache: (width: CGFloat, expanded: Bool, height: CGFloat)?

    init() {
        super.init(frame: .zero)
        icon.image = agentSymbol("brain", size: 11)
        icon.contentTintColor = .tertiaryLabelColor
        title.stringValue = "思考"
        chevron.contentTintColor = .tertiaryLabelColor
        [icon, title, chevron, body].forEach(addSubview)
        agentAddTap(self, target: self, action: #selector(toggle(_:)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("展开或收起思考")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc private func toggle(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        flip()
    }

    override func accessibilityPerformPress() -> Bool { flip(); return true }

    private func flip() {
        expanded.toggle()
        cache = nil
        onToggle?()
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let c = cache, c.width == width, c.expanded == expanded { return c.height }
        chevron.image = agentSymbol(expanded ? "chevron.down" : "chevron.right", size: 9)
        icon.frame = NSRect(x: 0, y: 1, width: 14, height: 14)
        let tw = agentFit(title, width: 200).width + 2
        title.frame = NSRect(x: 18, y: 0, width: tw, height: 16)
        chevron.frame = NSRect(x: 18 + tw + 4, y: 3, width: 10, height: 10)
        let bodyWidth = width - 18
        body.stringValue = expanded ? text : collapsedText(width: bodyWidth)
        let s = agentFit(body, width: bodyWidth)
        body.frame = NSRect(x: 18, y: 20, width: bodyWidth, height: s.height)
        let h = 20 + s.height
        cache = (width, expanded, h)
        return h
    }

    /// 只保留最后两行：先取最后两段，仍超过两行时从开头截掉，前面加「…」
    private func collapsedText(width: CGFloat) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return "" }
        func height(_ s: String) -> CGFloat {
            body.stringValue = s
            return agentFit(body, width: width).height
        }
        let oneLine = height("测")
        let limit = oneLine * 2 + oneLine * 0.5
        let tail = lines.suffix(2).joined(separator: "\n")
        let prefix = lines.count > 2 ? "…" : ""
        if height(prefix + tail) <= limit { return prefix + tail }
        let chars = Array(tail)
        var lo = 1, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if height("…" + String(chars.suffix(mid))) <= limit { lo = mid } else { hi = mid - 1 }
        }
        return "…" + String(chars.suffix(lo))
    }
}

// MARK: 计划（待办）

final class AgentPlanView: AgentItemView {
    var items: [(content: String, status: String)] = [] { didSet { rebuild() } }
    private let icon = NSImageView()
    private let title = agentLabel(size: 11.5, weight: .semibold, color: .secondaryLabelColor, wraps: false)
    private let list = agentLabel(size: 12.5)

    init() {
        super.init(frame: .zero)
        icon.image = agentSymbol("checklist", size: 11)
        icon.contentTintColor = .tertiaryLabelColor
        title.stringValue = "计划"
        [icon, title, list].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private func rebuild() {
        let font = NSFont.systemFont(ofSize: 12.5)
        let p = NSMutableParagraphStyle()
        p.headIndent = 18
        p.tabStops = [NSTextTab(textAlignment: .left, location: 18)]
        p.paragraphSpacing = 3
        let out = NSMutableAttributedString()
        for (i, item) in items.enumerated() {
            let (marker, markerColor, textColor): (String, NSColor, NSColor)
            switch item.status {
            case "completed", "done": (marker, markerColor, textColor) = ("✓", .systemGreen, .secondaryLabelColor)
            case "in_progress", "running": (marker, markerColor, textColor) = ("●", .controlAccentColor, .labelColor)
            default: (marker, markerColor, textColor) = ("○", .tertiaryLabelColor, .labelColor)
            }
            out.append(NSAttributedString(string: marker + "\t", attributes: [.font: font, .foregroundColor: markerColor]))
            out.append(NSAttributedString(string: item.content + (i < items.count - 1 ? "\n" : ""),
                                          attributes: [.font: font, .foregroundColor: textColor]))
        }
        out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
        list.attributedStringValue = out
    }

    override func measure(width: CGFloat) -> CGFloat {
        icon.frame = NSRect(x: 0, y: 1, width: 14, height: 14)
        title.frame = NSRect(x: 18, y: 0, width: width - 18, height: 16)
        let s = agentFit(list, width: width)
        list.frame = NSRect(x: 0, y: 21, width: width, height: s.height)
        return 21 + s.height
    }
}

// MARK: 工具行：图标 + 标题 + 状态（转圈 / ✓ / ✕），点按展开 detail 与 Agent 看到的图片

final class AgentToolRow: AgentItemView {
    let toolID: String
    var onToggle: (() -> Void)?
    private(set) var status = ""
    private var detail: String?
    private var images: [AgentToolImage] = []
    private var imageViews: [NSImageView] = []
    private var expanded = false { didSet { measured = nil } }
    /// 上次排的宽度和高度：内容、开合都没变就不再排（过程里几百个工具，卡片每动一下都全部重排、重新上图标要几十毫秒）
    private var measured: (width: CGFloat, height: CGFloat)?
    private let line = AgentFlippedView()
    private let icon = NSImageView()
    private let title = agentLabel(size: 12.5, wraps: false)
    private let spinner = AgentSpinner()
    private let statusIcon = NSImageView()
    private let chevron = NSImageView()
    private let detailBox = AgentFlippedView()
    private let detailLabel = agentLabel(size: 11, color: .secondaryLabelColor, selectable: true, mono: true)

    override var gapBefore: CGFloat { 4 }

    var isRunning: Bool { Self.isRunningStatus(status) }
    /// 这一步的标题（过程块折起来的那一行拼提示用）
    var titleText: String { title.stringValue }
    /// 标题一行放不下（中间省略了）：这一行也能点开，点开后标题整段折行写出来
    private var titleCut = false
    /// 测试用：标题现在是不是只露了一截（中间「…」）
    var titleTruncated: Bool { titleCut && !expanded }

    init(id: String) {
        toolID = id
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingMiddle
        [icon, title, spinner, statusIcon, chevron].forEach(line.addSubview)
        addSubview(line)
        detailBox.wantsLayer = true
        detailBox.layer?.cornerRadius = 6
        detailBox.addSubview(detailLabel)
        detailLabel.maximumNumberOfLines = 18
        detailLabel.lineBreakMode = .byTruncatingTail
        addSubview(detailBox)
        agentAddTap(line, target: self, action: #selector(toggle(_:)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    static func isRunningStatus(_ s: String) -> Bool {
        ["pending", "in_progress", "running", ""].contains(s)
    }

    func update(title t: String, kind: AgentToolKind, status s: String, detail d: String?, images imgs: [AgentToolImage]) {
        title.stringValue = t.isEmpty ? "工具" : t
        if imgs.map(\.key) != images.map(\.key) { setImages(imgs) }
        icon.image = agentSymbol(imageViews.isEmpty ? Self.symbol(for: kind) : "photo", size: 11.5)
        status = s
        detail = d?.trimmingCharacters(in: .whitespacesAndNewlines)
        measured = nil
        setAccessibilityLabel("\(title.stringValue)（\(s)）")
        refreshStatus()
    }

    func markInterrupted() {
        status = "cancelled"
        refreshStatus()
    }

    private func setImages(_ imgs: [AgentToolImage]) {
        images = imgs
        imageViews.forEach { $0.removeFromSuperview() }
        imageViews = imgs.enumerated().compactMap { i, img in
            let image: NSImage?
            switch img {
            case .file(let p): image = NSImage(contentsOfFile: p)
            case .data(let d, _): image = NSImage(data: d)
            }
            guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
            let v = NSImageView()
            v.image = image
            v.imageScaling = .scaleProportionallyUpOrDown
            v.wantsLayer = true
            v.layer?.cornerRadius = 6
            v.layer?.masksToBounds = true
            v.layer?.borderWidth = 0.5
            v.tag = i
            v.toolTip = "点按用「预览」打开原图"
            v.isHidden = true
            agentAddTap(v, target: self, action: #selector(openImage(_:)))
            addSubview(v)
            return v
        }
        updateColors()
    }

    /// 用「预览」打开：文件直接打开，工具结果里的图片数据先存到临时文件
    @objc private func openImage(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, let i = g.view?.tag, images.indices.contains(i) else { return }
        let url: URL
        switch images[i] {
        case .file(let p):
            url = URL(fileURLWithPath: p)
        case .data(let d, let mime):
            let ext = mime.split(separator: "/").last.map { $0 == "jpeg" ? "jpg" : String($0) } ?? "png"
            url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-image-\(toolID.prefix(12))-\(i).\(ext)")
            guard (try? d.write(to: url)) != nil else { return }
        }
        NSWorkspace.shared.open(url)
    }

    static func symbol(for kind: AgentToolKind) -> String {
        switch kind {
        case .search: return "magnifyingglass"
        case .fetch: return "globe"
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .execute: return "terminal"
        case .think: return "brain"
        default: return "wrench.and.screwdriver"
        }
    }

    private func refreshStatus() {
        let running = isRunning
        spinner.isHidden = !running
        spinner.setAnimating(running)
        statusIcon.isHidden = running
        switch status {
        case "completed", "success", "done":
            statusIcon.image = agentSymbol("checkmark.circle.fill", size: 12)
            statusIcon.contentTintColor = .systemGreen
        case "failed", "error":
            statusIcon.image = agentSymbol("xmark.circle.fill", size: 12)
            statusIcon.contentTintColor = .systemRed
        default:
            statusIcon.image = agentSymbol("minus.circle", size: 12)
            statusIcon.contentTintColor = .tertiaryLabelColor
        }
        icon.contentTintColor = running ? .controlAccentColor : .secondaryLabelColor
        title.textColor = running ? .labelColor : .secondaryLabelColor
    }

    @objc private func toggle(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        flip()
    }

    override func accessibilityPerformPress() -> Bool { flip(); return true }

    private func flip() {
        guard !(detail ?? "").isEmpty || !imageViews.isEmpty || titleCut else { return }
        expanded.toggle()
        onToggle?()
    }

    /// 测试用：和点这一行一样
    func toggleForTest() { flip() }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        detailBox.layer?.backgroundColor = answerCG(AnswerMarkdown.blockBackground)
        imageViews.forEach { $0.layer?.borderColor = answerCG(NSColor.separatorColor) }
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let m = measured, m.width == width { return m.height }
        let h = layoutRow(width: width)
        measured = (width, h)
        return h
    }

    private func layoutRow(width: CGFloat) -> CGFloat {
        let hasText = !(detail ?? "").isEmpty
        let media = hasText || !imageViews.isEmpty
        // 标题放不下就是被中间省略了：这一行照样能点开（点开后标题整段折行），不留点不开的「…」
        let natural = ceil(title.attributedStringValue.size().width) + 4
        titleCut = natural > max(0, width - 20 - 20 - (media ? 16 : 0))
        let hasDetail = media || titleCut
        var right = width
        chevron.isHidden = !hasDetail
        if hasDetail {
            chevron.image = agentSymbol(expanded ? "chevron.down" : "chevron.right", size: 9)
            chevron.contentTintColor = .tertiaryLabelColor
            chevron.frame = NSRect(x: right - 10, y: 6, width: 10, height: 10)
            right -= 16
        }
        spinner.frame = NSRect(x: right - 13, y: 4.5, width: 13, height: 13)
        statusIcon.frame = NSRect(x: right - 14, y: 4, width: 14, height: 14)
        right -= 20
        let tw = max(0, right - 20)
        var rowH: CGFloat = 22
        if expanded && titleCut {
            title.maximumNumberOfLines = 0
            title.lineBreakMode = .byCharWrapping
            title.cell?.wraps = true
            let th = agentFit(title, width: tw).height
            title.frame = NSRect(x: 20, y: 3, width: tw, height: th)
            rowH = max(22, th + 6)
        } else {
            title.maximumNumberOfLines = 1
            title.lineBreakMode = .byTruncatingMiddle
            title.cell?.wraps = false
            title.frame = NSRect(x: 20, y: 3, width: tw, height: 16)
        }
        line.frame = NSRect(x: 0, y: 0, width: width, height: rowH)
        icon.frame = NSRect(x: 0, y: 4, width: 14, height: 14)

        detailBox.isHidden = !(expanded && hasText)
        imageViews.forEach { $0.isHidden = !expanded }
        guard expanded, media else { return rowH }
        var y = rowH + 4
        if let d = detail, hasText {
            detailLabel.stringValue = d
            let s = agentFit(detailLabel, width: width - 20 - 16)
            detailBox.frame = NSRect(x: 20, y: y, width: width - 20, height: s.height + 12)
            detailLabel.frame = NSRect(x: 8, y: 6, width: width - 20 - 16, height: s.height)
            y += s.height + 12 + 6
        }
        // 图片按比例缩到卡片宽度、最高 260pt，不放大
        for v in imageViews {
            guard let size = v.image?.size else { continue }
            let k = min((width - 20) / size.width, 260 / size.height, 1)
            let w = floor(size.width * k), h = floor(size.height * k)
            v.frame = NSRect(x: 20, y: y, width: w, height: h)
            y += h + 6
        }
        return y - 6
    }
}

// MARK: 回答正文（Markdown，可选中复制）

final class AgentAnswerView: AgentItemView {
    private let textView = NSTextView(usingTextLayoutManager: false)
    private var cache: (width: CGFloat, height: CGFloat)?
    override var gapBefore: CGFloat { 10 }

    init() {
        super.init(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.linkTextAttributes = AnswerCardView.linkAttributes
        addSubview(textView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func setText(_ s: NSAttributedString) {
        textView.textStorage?.setAttributedString(s)
        cache = nil
    }

    override func measure(width: CGFloat) -> CGFloat {
        if let c = cache, c.width == width { return c.height }
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 0 }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height)
        textView.frame = NSRect(x: 0, y: 0, width: width, height: h)
        cache = (width, h)
        return h
    }
}

// MARK: 提示行（错误 / 权限处理结果）

final class AgentNoteView: AgentItemView {
    /// progress：Agent 动手前说的话（「我查一下明天两地的天气。」），记在过程里，不进结论；
    /// info：TapKite 自己记的一行（试跑结束之类，样子和 progress 一样，但不是 Agent 说的话）
    enum Style { case error, allowed, denied, progress, info }
    private let icon = NSImageView()
    private let label: NSTextField
    let style: Style
    var text: String { label.stringValue }

    init(style: Style, text: String) {
        self.style = style
        label = agentLabel(size: 12.5, weight: style == .error ? .medium : .regular,
                           color: style == .error ? .systemRed : .secondaryLabelColor, selectable: true)
        super.init(frame: .zero)
        switch style {
        case .progress, .info:
            icon.image = agentSymbol("text.bubble", size: 11.5, weight: .medium)
            icon.contentTintColor = .tertiaryLabelColor
        case .error:
            icon.image = agentSymbol("exclamationmark.triangle.fill", size: 12)
            icon.contentTintColor = .systemRed
        case .allowed:
            icon.image = agentSymbol("checkmark.shield.fill", size: 12)
            icon.contentTintColor = .systemGreen
        case .denied:
            icon.image = agentSymbol("xmark.shield.fill", size: 12)
            icon.contentTintColor = .secondaryLabelColor
        }
        label.stringValue = text
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 字建好就不变：同样的宽度不再量（过程里几百行，卡片每动一下都全部重量）
    private var measured: (width: CGFloat, height: CGFloat)?

    override func measure(width: CGFloat) -> CGFloat {
        if let m = measured, m.width == width { return m.height }
        icon.frame = NSRect(x: 0, y: 1, width: 16, height: 16)
        let s = agentFit(label, width: width - 22)
        label.frame = NSRect(x: 22, y: 0, width: width - 22, height: s.height)
        let h = max(18, s.height)
        measured = (width, h)
        return h
    }
}

// MARK: 转圈指示（CA，与 HUD 处理中光圈同一语言）

final class AgentSpinner: NSView {
    private let arc = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 1.8
        arc.lineCap = .round
        arc.strokeEnd = 0.72
        layer?.addSublayer(arc)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 13, height: 13)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.frame = bounds
        arc.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        arc.strokeColor = answerCG(.controlAccentColor)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    func setAnimating(_ on: Bool) {
        if on {
            guard arc.animation(forKey: "spin") == nil else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0
            a.toValue = -2 * Double.pi
            a.duration = 0.8
            a.repeatCount = .infinity
            arc.add(a, forKey: "spin")
        } else {
            arc.removeAnimation(forKey: "spin")
        }
    }
}

// MARK: 追问栏：单行输入框 + 麦克风 + 发送

final class AgentInputField: NSTextField {
    /// 文字变了（打字，或程序写入 / 清空）：发送按钮据此置灰
    var onChange: (() -> Void)?
    /// 只在用户自己改了字（打字、删、粘贴、撤销）时：先于 onChange
    var onEdit: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var stringValue: String {
        get { super.stringValue }
        set { super.stringValue = newValue; onChange?() }
    }
    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onEdit?()
        onChange?()
    }
    /// 句子里的小标签（附件字符）不当文件拖出去
    @objc func textView(_ view: NSTextView, draggedCell cell: NSTextAttachmentCellProtocol, in rect: NSRect, event: NSEvent, at charIndex: Int) {}

    /// 窗口里这一点落在句子里哪个小标签上（输入胶囊给）；点了一下哪个小标签
    var tokenAt: ((NSPoint) -> Int?)?
    var onTokenClick: ((Int) -> Void)?
    /// 刚在按下时报过的那一次（同一下点击，字段编辑器松手时还会再报一遍：不重复）
    private var reportedClick: Int?

    /// 点在小标签上：看它带了什么，不挪光标。没在编辑时点击先到这儿；正在编辑时到字段编辑器，由下面那个回调报回来
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let id = tokenAt?(event.locationInWindow) {
            reportedClick = event.eventNumber
            onTokenClick?(id)
            return
        }
        super.mouseDown(with: event)
    }

    @objc func textView(_ view: NSTextView, clickedOn cell: NSTextAttachmentCellProtocol, in rect: NSRect, at charIndex: Int) {
        guard let w = window, let id = tokenAt?(w.mouseLocationOutsideOfEventStream) else { return }
        if let e = NSApp.currentEvent, e.eventNumber == reportedClick { return }
        onTokenClick?(id)
    }
}

/// 长按落在这类视图里时，按住的是另一个按钮（追问输入框 → 麦克风按钮：长按输入框 = 按住说话）
protocol TouchHoldProxy: AnyObject {
    /// hit：手指下的视图；返回要按住的按钮，以及判断「滑开取消」用的范围
    func touchHoldTarget(for hit: NSView) -> (button: AnswerIconButton, anchor: NSView)?
}
