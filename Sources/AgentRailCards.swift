// AgentRailCards.swift — 卡片栏里的卡片视图和卡片下面的标注：按卡片 id 各留一份，上面发生的事转成 AgentRailEvent
import Cocoa

final class AgentRailCards {
    var onEvent: ((AgentRailEvent) -> Void)?
    private(set) var views: [String: AICardView] = [:]
    /// 卡片下面的标注那几块（按卡片 id）
    private(set) var notes: [String: AgentCardNoteBlock] = [:]

    /// 这张卡的视图，没有就做一个。setUp：刚做出来时先设好的
    func card(_ id: String, setUp: (AICardView) -> Void = { _ in }) -> AICardView {
        if let old = views[id] { return old }
        let v = makeCard(id: id)
        setUp(v)
        views[id] = v
        return v
    }

    func note(_ id: String) -> AgentCardNoteBlock {
        if let old = notes[id] { return old }
        let b = makeNote(id: id)
        notes[id] = b
        return b
    }

    /// 只留这些卡，别的拿掉、画布停掉
    func keepCards(_ keep: (String, AICardView) -> Bool) {
        for (id, v) in views where !keep(id, v) {
            v.tearDown()          // 用过的、撤回的、换掉的：画布的网页进程停掉（飞走的截图上面已经拍好了）
            v.removeFromSuperview()
            views[id] = nil
        }
    }

    func keepNotes(_ live: Set<String>) {
        for (id, v) in notes where !live.contains(id) {
            v.removeFromSuperview()
            notes[id] = nil
        }
    }

    func makeCard(id: String) -> AICardView {
        let v = AICardView(width: AgentRailGeometry.width)
        v.onAction = { [weak self] key, a in self?.onEvent?(.action(id: id, key: key, action: a)) }
        v.onSelectOption = { [weak self] i in self?.onEvent?(.select(id: id, option: i)) }
        v.onReopen = { [weak self] in self?.onEvent?(.reopen(id: id)) }
        v.onNoneHint = { [weak self] in self?.onEvent?(.noneHint(id: id)) }
        v.onToggleCollapse = { [weak self] in self?.onEvent?(.toggleCollapse(id: id)) }
        v.onIgnore = { [weak self] in self?.onEvent?(.ignore(id: id)) }
        v.onTone = { [weak self] i in self?.onEvent?(.tone(id: id, index: i)) }
        v.onLongPress = { [weak self] in self?.onEvent?(.longPress(id: id)) }
        v.onComment = { [weak self] in self?.onEvent?(.longPress(id: id)) }       // 看得见的「说一下」= 长按：在卡片下面写标注
        v.onHeightChange = { [weak self] in self?.onEvent?(.heightChanged) }
        v.onTouch = { [weak self] in self?.onEvent?(.touched(id: id)) }
        v.onHover = { [weak self] inside in self?.onEvent?(.hover(id: id, inside: inside)) }
        v.onApplyPending = { [weak self] in self?.onEvent?(.applyPending(id: id)) }
        v.onFix = { [weak self] in self?.onEvent?(.fix(id: id)) }
        v.onPointerMove = { [weak self] in self?.onEvent?(.pointerMoved(id: id)) }
        v.onCanvas = { [weak self] e in self?.onEvent?(.canvas(id: id, event: e)) }
        return v
    }

    private func makeNote(id: String) -> AgentCardNoteBlock {
        let b = AgentCardNoteBlock()
        b.onEvent = { [weak self] e in self?.onEvent?(.note(id: id, event: e)) }
        return b
    }
}
