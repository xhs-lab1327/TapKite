// AICardViewSet.swift — 一组卡竖着排：只凭对话记录画，不用开对话卡片
import Cocoa

// MARK: - 一组卡（只凭对话记录画：不用开对话卡片、不用接回会话）

/// 这份对话记录现在有一轮在跑（交给 Agent 的那一步在办）：一组卡顶上一行转圈 +「正在办：…」。数据从哪来由上层定
struct AICardSetActivity: Equatable {
    var running: Bool
    /// 当前这一步的一句话（「采用技能草稿」）；nil = 只写「正在办」
    var step: String?
}

/// 一组卡竖着排：只拿 AICardSet 的卡片和状态来画、把点击交出去（设置页里看日报 / 汇报；离屏测试）。
/// - TapKite 自己办的（tapkite:// 和「撤销」）：AICardSet.press —— 和对话卡片同一个入口，办完状态变了这里重画；
///   同一份记录在别处（开着的对话卡片）点了，AICardSet 收到通知，这里也重画
/// - 要交回 Agent 的：AICardSet.handOff → 这一组的 exit（设置里的日报页交给 RecordConversations.driver）或 AICardSet.agentExit；
///   接了按钮转圈「在办」，没接的原因写在那张卡下面；没人接时这类按钮是灰的、卡片底下「到对话里继续」（AICardView.sessionless）
/// - 打开、复制：onLocal（上层照对话卡片的办法做：AgentCardShell.classifyOpen / performOpen、复制）
/// - 状态变了要写回对话记录：接 onStateChange（AICardSet.storing(into:rounds:) → History.setCardStates）。
///   这个视图接管了 set.onChange（原来设的照样调）
/// - activity：这份记录有一轮在跑时顶上一行「正在办：…」；记录更新了，上层调 set.replace(cards:records:)，这里跟着重画
final class AICardSetView: NSView {
    let cards: AICardSet
    /// 宽度能改（设置页的右栏随窗口变宽变窄）：每张卡跟着改、重新排
    var width: CGFloat {
        didSet {
            guard width != oldValue else { return }
            for v in views.values { v.width = width }
            updateActivity()
            layoutCards()
        }
    }
    /// 只画这组里的哪几张（nil = 全画）。同一个 AICardSet 可以分给几个视图各画一部分（设置页按「要你接着办的 / 整理改了什么 / 清单」分开排），
    /// 状态、点击、写回还是同一份
    var include: ((AICard) -> Bool)? { didSet { reload() } }
    var spacing: CGFloat = 12 { didSet { if spacing != oldValue { layoutCards() } } }
    var activity: AICardSetActivity? { didSet { if activity != oldValue { reload() } } }
    var onLocal: ((_ card: String, _ key: String, _ action: AICardAction) -> Void)?
    var onStateChange: (() -> Void)?
    var onHeightChange: (() -> Void)?
    private var views: [String: AICardView] = [:]
    private var activityBlock: AIGlassBlock?
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(set: AICardSet, width: CGFloat = 380) {
        cards = set
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        let prev = set.onChange
        set.onChange = { [weak self] in
            prev?()
            self?.reload()
            self?.onStateChange?()
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 一张卡的视图（测试用）
    func view(for id: String) -> AICardView? { views[id] }

    /// 按 AICardSet 现在的卡片和状态重画（卡片没变的视图留着，只 update）
    func reload() {
        let shown = self.shown
        let ids = Set(shown.map(\.id))
        for (id, v) in views where !ids.contains(id) { v.tearDown(); v.removeFromSuperview(); views[id] = nil }
        let canHandOff = cards.handOffAvailable
        for c in shown {
            guard let st = cards.state(c.id) else { continue }
            let v = views[c.id] ?? make(c.id)
            v.sessionless = true
            v.canHandOff = canHandOff
            v.update(card: c, state: st)
        }
        updateActivity()
        layoutCards()
    }

    /// 这个视图画的那几张（按 AICardSet 的先后）
    var shown: [AICard] { include.map { f in cards.cards.filter(f) } ?? cards.cards }

    private func make(_ id: String) -> AICardView {
        let v = AICardView(width: width)
        v.collapsible = false
        v.onAction = { [weak self] key, a in self?.tap(id, key, a) }
        v.onHeightChange = { [weak self] in self?.layoutCards() }
        addSubview(v)
        views[id] = v
        return v
    }

    private func tap(_ id: String, _ key: String, _ a: AICardAction) {
        if cards.press(id, key: key, action: a) { return }
        if AICardSet.needsAgent(a) { cards.handOff(id, key: key, action: a); return }
        onLocal?(id, key, a)
    }

    private func updateActivity() {
        guard let a = activity, a.running else {
            activityBlock?.removeFromSuperview()
            activityBlock = nil
            return
        }
        let b = activityBlock ?? AIGlassBlock(frame: NSRect(x: 0, y: 0, width: width, height: 38))
        b.insets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        b.radius = 19
        b.contentView.subviews.forEach { $0.removeFromSuperview() }
        let spin = AICSpinner()
        spin.frame = NSRect(x: 0, y: 2.5, width: 13, height: 13)
        let text = AICText(AIC.text("正在办" + (a.step.map { "：" + $0 } ?? ""), AIC.font(12.5, .medium), AIC.t2))
        let s = text.naturalSize
        text.frame = NSRect(x: 21, y: AIC.px((18 - s.height) / 2), width: min(s.width, width - 28 - 21), height: s.height)
        b.contentView.addSubview(spin)
        b.contentView.addSubview(text)
        b.setAccessibilityElement(true)
        b.setAccessibilityRole(.staticText)
        b.setAccessibilityValue(text.text.string)
        if b.superview == nil { addSubview(b) }
        activityBlock = b
    }

    private func layoutCards() {
        var y: CGFloat = 0
        if let b = activityBlock {
            b.frame = NSRect(x: 0, y: 0, width: width, height: 38)
            y = 38 + spacing
        }
        for c in shown {
            guard let v = views[c.id] else { continue }
            let h = v.fittingSize.height
            v.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h + spacing
        }
        let total = max(0, y - spacing)
        let changed = total != contentHeight
        contentHeight = total
        setFrameSize(NSSize(width: width, height: total))
        invalidateIntrinsicContentSize()
        if changed { onHeightChange?() }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: contentHeight) }
}
