// CarryCapture.swift — 对话卡片输入胶囊上的「指一处」「截一块屏幕」（盖在屏幕上的那层、光的动效、截屏都是字条那一套）
import Cocoa

/// 要带上东西的那张卡片。真的那个是 AgentCard（AppWiring 接上）
protocol CarryTarget: AnyObject {
    var isClosed: Bool { get }
    var carryFull: Bool { get }
    /// 新带上的东西在输入胶囊里落在哪（CG）；卡片没露着时是 nil
    var carryLanding: CGPoint? { get }
    func setPicking(_ on: Bool)
    func setCapturing(_ on: Bool)
    func beginCarriedScene(flying: Bool) -> Int?
    func revealCarried(_ id: Int)
    func finishCarriedScene(_ id: Int, title: String, preview: ComposerPreview?, payload: Any?)
    @discardableResult
    func addAttachments(_ paths: [String], screenshot: Bool) -> Int
}

final class CarryCapture {
    /// 一处取到的：标签上的字、预览和原样交回的场景
    struct Scene {
        let title: String
        let preview: ComposerPreview?
        let payload: Any?
        let summary: String
    }
    /// 取那一点的场景（后台，取好了回主线程）；没取到是 nil
    private let scene: (CGPoint, @escaping (Scene?) -> Void) -> Void
    /// 那一点落在回答卡片上
    private let onCard: (CGPoint) -> Bool
    /// 那一点放一圈波纹、所在窗口亮一下
    private let glow: (CGPoint) -> Void

    init(scene: @escaping (CGPoint, @escaping (Scene?) -> Void) -> Void, onCard: @escaping (CGPoint) -> Bool, glow: @escaping (CGPoint) -> Void) {
        self.scene = scene
        self.onCard = onCard
        self.glow = glow
    }

    /// 正在为哪张卡片指一处
    private var cardPick: (card: CarryTarget, picker: ComposerPicker)?

    /// 点了「指一处」：正在为这张卡指，再来一次（或 Esc）= 不指了
    func togglePick(_ card: CarryTarget) {
        let mine = cardPick?.card === card
        endCardPick()
        if !mine { beginCardPick(card) }
    }

    /// 卡片关了：正在为它指的不指了
    func ended(_ card: CarryTarget) {
        if cardPick?.card === card { endCardPick() }
    }

    /// 点了「截一块屏幕」
    func shoot(_ card: CarryTarget) {
        endCardPick()
        captureForCard(card)
    }

    /// 屏幕上盖一层接点击的面板（这一下不落到下面的应用上），点的那一点取场景：和长按取到的是同一套东西
    private func beginCardPick(_ card: CarryTarget) {
        guard Settings.shared.enabled, !card.isClosed, !card.carryFull else { return }
        let picker = ComposerPicker()
        picker.onPick = { [weak self, weak card] point in
            guard let self else { return }
            self.endCardPick()
            guard let card, !card.isClosed else { return }
            // 那层面板盖在卡片上面：点在卡片上（包括再点一下「指一处」）= 不指了
            guard !self.onCard(point) else { Log.info("AI 卡片：指一处，点在了卡片上 → 不指了"); return }
            self.addCardScene(card, at: point)
        }
        picker.onCancel = { [weak self] in self?.endCardPick() }
        cardPick = (card, picker)
        picker.begin()
        card.setPicking(true)
        Log.info("AI 卡片：指一处，等点一下")
    }

    private func endCardPick() {
        guard let p = cardPick else { return }
        cardPick = nil
        p.picker.end()
        p.card.setPicking(false)
    }

    /// 指的那一点：光从那里汇聚、飞进输入胶囊，落下了出一个小标签；场景取到了填上（没取到就去掉）
    private func addCardScene(_ card: CarryTarget, at point: CGPoint) {
        let landing = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : card.carryLanding
        guard let id = card.beginCarriedScene(flying: landing != nil) else {
            Log.info("AI 卡片：这会儿带不了（带满了，或者正在改之前那句），这一处没带上")
            return
        }
        glow(point)
        Log.info("AI 卡片：指一处 (\(Int(point.x)),\(Int(point.y)))")
        if let landing {
            ComposerFlight.play(from: .point(point), to: landing) { [weak card] in card?.revealCarried(id) }
        }
        scene(point) { [weak card] s in
            guard let card else { return }
            Log.info(s.map { "AI 卡片 · 指的那一处：\($0.summary)" } ?? "AI 卡片：指的那一处没取到东西")
            card.finishCarriedScene(id, title: s?.title ?? "", preview: s?.preview, payload: s?.payload)
        }
    }

    /// 系统的十字框选；截下的那一块的光收拢、飞进输入胶囊，落下了出一个「截图」小标签
    private func captureForCard(_ card: CarryTarget) {
        guard Settings.shared.enabled, !card.isClosed, !card.carryFull else { return }
        Log.info("AI 卡片：截一块屏幕")
        card.setCapturing(true)
        let started = ComposerShot.run { [weak card] file, region in
            card?.setCapturing(false)
            guard let card, !card.isClosed else { return }
            guard let file else { Log.info("AI 卡片：截屏取消了"); return }
            guard let region, let landing = card.carryLanding, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                card.addAttachments([file.path], screenshot: true)
                return
            }
            ComposerFlight.play(from: .rect(region), to: landing) { [weak card] in
                card?.addAttachments([file.path], screenshot: true)
            }
        }
        if !started { card.setCapturing(false) }
    }
}
