import SwiftUI
import AppKit

/// 唯一仍待选择的卡片可沿用自己的简短标题。此按钮只打开原对话，绝不在这里代为选择。
struct DailyDecision {
    let title: String

    init?(record: ConversationRecord) {
        let facts = DreamFactRules.facts(record)
        guard DreamFactRules.nextAction(facts) == .decide else { return nil }
        let decisions = DreamCards.extract(record).cards.filter(\.isDecision)
        if decisions.count == 1, let only = decisions.first, only.type == .choice,
           facts.undecided.count == 1, facts.deferred.isEmpty, !only.title.isEmpty, only.title.count <= 8,
           !only.title.contains(where: \.isNewline) {
            title = only.title
        } else {
            title = DreamNextAction.decide.button
        }
    }
}

/// 文档里每件都有元信息，只有最前面几件有可回放的操作卡。卡片 ID 只有 8 位，
/// 必须再核对完整对话 UUID。未发卡的待办只使用元信息和现存对话，不从正文拼动作。
struct DailyAgendaItem: Identifiable {
    let id: Int
    let line: ReportTodoLine
    let card: AICard?
    let state: AICardState?
    let quote: String?
    let matter: Matter?
    let exists: Bool
    let dismissed: Bool
    let handedOff: String?
    let decision: DailyDecision?

    var closed: String? {
        if dismissed { return "已忽略" }
        if matter?.status == .done { return "事项已办完" }
        return handedOff
    }

    var summary: String {
        let values = [line.point, card?.kv.first { $0.key == "关键" }?.value, line.progress, line.stopped]
        return values.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    static func matching(_ card: AICard?, conversation: UUID) -> AICard? {
        guard let card, card.id == DreamCardID.todo(conversation), !card.actions.isEmpty,
              card.actions.allSatisfy({ action in
                  action.kind == .open && (AICardProtocol.conversationID(fromLink: action.url) == conversation ||
                      AICardProtocol.dismissID(fromLink: action.url) == conversation ||
                      AICardProtocol.resumeID(fromLink: action.url) == conversation)
              }) else { return nil }
        return card
    }

    static func items(model: DailyRecordModel, matters: [Matter], document: DailyDisplay.DocSection?,
                      dismissed: Set<UUID>, reading: DailyReading) -> [Self] {
        let originals = document?.items ?? []
        return model.meta.todo.enumerated().map { index, line in
            let id = line.conversation
            let card = matching(model.set?.card(DreamCardID.todo(id)), conversation: id)
            let state = card.flatMap { model.set?.state($0.id) }
            let matter = line.matter.flatMap { id in matters.first { $0.id == id } }
            let record = model.source.record(id)
            var quote = card?.kv.first { $0.key == "你当时要的" }?.value
            if quote == nil, originals.indices.contains(index), originals[index].title == line.title {
                quote = DailyReportText.field("你当时要的", in: originals[index].lines)
            }
            let links = state?.links ?? [:]
            let dismissedHere = links.values.contains { $0.kind == .settled && AICardProtocol.undismissID(fromLink: $0.undo) == id }
            let hidden = dismissedHere || (reading.dismissals[id] ?? dismissed.contains(id))
            let handed = links.values.first { $0.kind == .done }?.line ?? reading.resumed[id]
            let decision = line.action == .decide ? model.decision(id, record: record) : nil
            let decisionChanged = line.action == .decide && record != nil && decision == nil
            return Self(id: index, line: line, card: card, state: state, quote: quote,
                        matter: matter, exists: record != nil, dismissed: hidden,
                        handedOff: handed ?? (decisionChanged ? "原对话已没有待确认的卡片" : nil), decision: decision)
        }
    }
}

struct DailyAgenda: View {
    let items: [DailyAgendaItem]
    @ObservedObject var reading: DailyReading
    @ObservedObject var model: DailyRecordModel
    @FocusState private var menuFocus: Int?
    @State private var menu = false
    @State private var requested: Int?
    let onMatter: (String) -> Void
    let onChat: (UUID) -> Void
    let onMessage: (String, Bool) -> Void

    var body: some View {
        if let item = selected {
            VStack(alignment: .leading, spacing: 9) {
                topics(item)
                Group {
                    if let status = item.closed { resolved(item, status) }
                    else { card(item) }
                }
                .overlay {
                    if menu { Color.clear.contentShape(Rectangle()).onTapGesture { menu = false } }
                }
            }
            .overlay(alignment: .topTrailing) {
                if menu { picker(item).padding(.top, 36) }
            }
            .onReceive(reading.scroll.$scrolled.receive(on: RunLoop.main)) { if $0 { menu = false } }
        }
    }

    private var selected: DailyAgendaItem? {
        items.first { $0.id == reading.topic } ?? items.first { $0.closed == nil } ?? items.first
    }

    /// 宽度足够时直接显示全部。横向列表的两个入口（键盘和完整菜单）都指向同一索引。
    private func topics(_ item: DailyAgendaItem) -> some View {
        ViewThatFits(in: .horizontal) {
            topicsRow(item).fixedSize()
            HStack(spacing: 6) {
                GeometryReader { geo in
                    let width = geo.size.width
                    let count = min(items.count, width >= 396 ? 3 : 2)
                    let slot = max(1, floor((width - CGFloat(count - 1) * 5) / CGFloat(count) * 2) / 2)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            topicsRow(item, slot: slot).scrollTargetLayout()
                        }
                        .scrollIndicators(.hidden)
                        .scrollTargetBehavior(.viewAligned)
                        .onAppear { align(item, in: proxy, count: count) }
                        .onChange(of: item.id) { _, _ in align(item, in: proxy, count: count) }
                        .onChange(of: width) { _, _ in align(item, in: proxy, count: count) }
                    }
                }
                Button { menu.toggle() } label: {
                    HStack(spacing: 5) {
                        Text("全部 \(items.count)").font(DS.Workspace.control)
                        Image(systemName: menu ? "chevron.up" : "chevron.down").font(.system(size: 11))
                    }
                    .padding(.horizontal, 9).frame(height: 32)
                    .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(DS.Workspace.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize()
                .accessibilityLabel("全部待办，\(items.count) 件").accessibilityValue(menu ? "已展开" : "已收起")
                .help("显示全部待办，也可以横向滚动")
            }
        }
        .frame(height: 32)
    }

    // 对齐整项，双列时也避免居中后的两边各露出半个标题。
    private func align(_ item: DailyAgendaItem, in proxy: ScrollViewProxy, count: Int) {
        let first = max(0, min(item.id - (count - 1) / 2, items.count - count))
        proxy.scrollTo(first, anchor: .leading)
    }

    private func topicsRow(_ item: DailyAgendaItem, slot: CGFloat? = nil) -> some View {
        HStack(spacing: 5) {
            ForEach(items) { topic in
                let selected = topic.id == item.id
                DailyTitleButton(index: topic.id, title: topic.line.title, status: topic.closed, dismissed: topic.dismissed,
                                 selected: selected, slot: slot, requested: $requested, choose: choose)
                    .fixedSize().frame(height: 32).id(topic.id)
            }
        }
    }

    private func choose(_ index: Int) {
        guard items.indices.contains(index) else { return }
        reading.topic = index
        requested = index
        menu = false
    }

    /// 放在正文上方，展开与收起都不改变卡片高度。长标题和 VoiceOver 使用完整原文。
    private func picker(_ item: DailyAgendaItem) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { option in
                        let selected = option.id == item.id
                        Button { choose(option.id) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "checkmark").font(DS.Workspace.caption)
                                    .opacity(selected ? 1 : 0).frame(width: 16)
                                Text(option.line.title).font(DS.Workspace.control).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                if let status = option.closed {
                                    Text(status).font(DS.Workspace.caption).foregroundStyle(DS.Workspace.muted)
                                }
                            }
                            .foregroundStyle(selected ? DS.Workspace.accent : DS.Workspace.ink)
                            .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DailyRowStyle(selected: selected, radius: 7))
                        .focused($menuFocus, equals: option.id)
                        .accessibilityLabel(option.line.title).accessibilityAddTraits(selected ? .isSelected : [])
                        .id(option.id)
                    }
                }
            }
            .onAppear {
                menuFocus = item.id
                proxy.scrollTo(item.id)
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .escape, .return]) { key in
                if key.key == .escape { choose(item.id) }
                else if key.key == .return { choose(menuFocus ?? item.id) }
                else {
                    let next = (menuFocus ?? item.id) + (key.key == .upArrow ? -1 : 1)
                    if items.indices.contains(next) { menuFocus = next; proxy.scrollTo(next) }
                }
                return .handled
            }
        }
        .frame(maxWidth: 350)
        .frame(height: min(224, 34 * CGFloat(items.count)))
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 12).fill(DS.Workspace.paper)
                .shadow(color: .black.opacity(0.16), radius: 9, y: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.Workspace.line))
    }

    private func card(_ item: DailyAgendaItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(DailyPalette.dot(.active)).frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Text(item.line.title).font(.system(size: 17, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
                if let matter = item.matter {
                    DailyActionLink(title: "看事项", color: DS.Workspace.secondary) { onMatter(matter.id) }
                        .fixedSize().help(matter.title)
                }
            }
            .frame(minHeight: 26)
            if !item.summary.isEmpty {
                Text(item.summary).font(DS.Workspace.body).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(minHeight: 23).padding(.top, 8)
            }
            if let quote = item.quote, !quote.isEmpty {
                Text(DailyReportText.stamp(quote)).font(DS.Workspace.control.weight(.regular)).lineSpacing(3)
                    .foregroundStyle(DS.Workspace.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .frame(minHeight: 22).padding(.top, 6)
            }
            operations(item).padding(.top, 14)
            if let error = item.state?.links.values.first(where: { $0.kind == .failed }) {
                Text(error.line).font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Workspace.warm, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DailyPalette.cardLine).allowsHitTesting(false))
        .background(DailyAnchor(holder: model.actionAnchor))
    }

    @ViewBuilder private func operations(_ item: DailyAgendaItem) -> some View {
        let id = item.line.conversation
        if !item.exists {
            Text("原对话已删除").font(DS.Workspace.control).foregroundStyle(DS.Workspace.secondary)
        } else {
            HStack(spacing: 13) {
                if let card = item.card {
                    ForEach(Array(card.actions.enumerated()), id: \.offset) { i, action in
                        let key = "a\(i)"
                        let resume = AICardProtocol.resumeID(fromLink: action.url) == id
                        let busy = item.state?.busy.isEmpty == false
                        let isChat = AICardProtocol.conversationID(fromLink: action.url) == id
                        actionButton(resume ? "让 AI 继续执行" : isChat ? "打开原对话" : action.title, primary: resume || (!isChat && action.style == .primary), link: isChat) {
                            reading.topic = item.id
                            model.set?.press(card.id, key: key, action: action)
                        }
                        .disabled((busy && !AICardSet.looksOnly(action)) || (resume && !model.canHandOff))
                        .help(AICardProtocol.dismissID(fromLink: action.url) == id ? "不再提醒这件事，可以撤销" :
                              (resume ? DreamNextAction.resume.effect : item.line.action?.effect ?? action.title))
                    }
                } else {
                    if item.line.action == .resume, model.canHandOff {
                        actionButton("让 AI 继续执行", primary: true) {
                            reading.topic = item.id
                            switch model.resume(id) {
                            case .done(let line, _, _): reading.resumed[id] = line
                            case .failed(let reason): onMessage(reason, true)
                            case .navigated: break
                            }
                        }
                        .help(DreamNextAction.resume.effect)
                    }
                    actionButton("打开原对话", primary: false, link: true) { onChat(id) }
                    actionButton("不用了", primary: false) { changeDismissal(item, dismissed: true) }
                        .disabled(reading.pending.contains(id))
                }
            }
            .frame(minHeight: 31)
        }
    }

    @ViewBuilder private func actionButton(_ title: String, primary: Bool, link: Bool = false,
                                           action: @escaping () -> Void) -> some View {
        if link {
            DailyActionLink(title: title, action: action).fixedSize()
        } else if primary {
            Button(title, action: action).buttonStyle(.dsPrimary).fixedSize()
        } else {
            Button(title, action: action).buttonStyle(.plain).font(DS.Workspace.control)
                .foregroundStyle(DS.Workspace.secondary).fixedSize()
        }
    }

    private func resolved(_ item: DailyAgendaItem, _ status: String) -> some View {
        let id = item.line.conversation
        return VStack(alignment: .leading, spacing: 6) {
            Text(item.line.title).font(DS.Workspace.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: 10) {
                Text(status).font(DS.Workspace.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if item.dismissed {
                    DailyActionLink(title: "撤销", arrow: false) { changeDismissal(item, dismissed: false) }
                        .fixedSize().disabled(reading.pending.contains(id))
                }
                if item.exists {
                    DailyActionLink(title: "原对话") { onChat(id) }.fixedSize()
                }
            }
            if let error = item.state?.links.values.compactMap(\.undoFailed).first {
                Text(error).font(DS.Workspace.control).foregroundStyle(DS.Workspace.accent)
            }
            if let next = items.first(where: { $0.closed == nil }) {
                DailyRule()
                DailyActionLink(title: "下一件　" + next.line.title, color: DS.Workspace.secondary) { reading.topic = next.id }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(DS.Workspace.panel, in: RoundedRectangle(cornerRadius: 12))
    }

    private func changeDismissal(_ item: DailyAgendaItem, dismissed: Bool) {
        let id = item.line.conversation
        reading.topic = item.id
        if !dismissed, let card = item.card, let pair = item.state?.links.first(where: {
            $0.value.kind == .settled && AICardProtocol.undismissID(fromLink: $0.value.undo) == id
        }) {
            let undo = AICardAction(title: "撤销", kind: .open, url: pair.value.undo, tapkite: .undoLink)
            model.set?.press(card.id, key: pair.key, action: undo)
            if item.state?.links[pair.key] == nil { reading.dismissals[id] = false }
            return
        }
        guard reading.pending.insert(id).inserted else { return }
        let link = dismissed ? AICardProtocol.dismissLink(id) : AICardProtocol.undismissLink(id)
        model.source.linkPerform(link) { outcome in
            reading.pending.remove(id)
            switch outcome {
            case .done: reading.dismissals[id] = dismissed
            case .failed(let reason): onMessage(reason, true)
            case .navigated: break
            }
        }
    }
}

/// 原生按钮保留完整辅助功能标签，键盘移到下一件时让 ScrollViewReader 同步露出它。
struct DailyTitleButton: NSViewRepresentable {
    let index: Int
    let title: String
    let status: String?
    let dismissed: Bool
    let selected: Bool
    let slot: CGFloat?
    @Binding var requested: Int?
    let choose: (Int) -> Void
    @Environment(\.colorScheme) private var colorScheme

    final class Control: NSButton {
        var choose: ((Int) -> Void)?
        var selected = false
        var hover = false
        private var tracking: NSTrackingArea?
        override var acceptsFirstResponder: Bool { true }
        var slot: CGFloat? {
            didSet { if slot != oldValue { invalidateIntrinsicContentSize() } }
        }
        override var intrinsicContentSize: NSSize {
            NSSize(width: slot ?? (ceil(attributedTitle.size().width) + 18), height: 32)
        }
        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }

        @objc func press() { choose?(tag) }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled, choose != nil else { return false }
            press()
            return true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
        override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
            if selected || hover || isHighlighted {
                NSColor(selected ? DS.Workspace.selection : DS.Workspace.panel).setFill()
                path.fill()
            }
            let text = attributedTitle
            text.draw(at: CGPoint(x: 9, y: (bounds.height - text.size().height) / 2))
        }

        override func keyDown(with event: NSEvent) {
            switch event.specialKey {
            case .leftArrow: choose?(tag - 1)
            case .rightArrow: choose?(tag + 1)
            default: super.keyDown(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control()
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.focusRingType = .exterior
        button.target = button
        button.action = #selector(Control.press)
        return button
    }

    static func dismantleNSView(_ button: Control, coordinator: ()) {
        button.choose = nil
        button.target = nil
    }

    // 按当前字重测量，保留完整字素和显式省略号。工具提示、辅助功能与菜单始终使用原文。
    static func label(_ title: String, width: CGFloat?, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        func make(_ string: String) -> NSAttributedString { NSAttributedString(string: string, attributes: attributes) }
        let full = make(title)
        guard let width, full.size().width > width else { return full }
        var visible = ""
        for character in title {
            let candidate = visible + String(character)
            guard make(candidate + "…").size().width <= width else { break }
            visible = candidate
        }
        return make(visible + "…")
    }

    func updateNSView(_ button: Control, context: Context) {
        button.choose = choose
        button.tag = index
        button.toolTip = title
        button.selected = selected
        let prefix = status == nil ? "" : (dismissed ? "× " : "✓ ")
        button.slot = slot
        let text = Self.label(prefix + title, width: slot.map { $0 - 18 }, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: selected ? .semibold : .medium),
            .foregroundColor: NSColor(selected ? DS.Workspace.accent : DS.Workspace.secondary)
        ])
        if !button.attributedTitle.isEqual(to: text) {
            button.attributedTitle = text
            button.invalidateIntrinsicContentSize()
        }
        button.setAccessibilityLabel(title)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityValue(status ?? "待处理")
        button.setAccessibilityHelp("左右方向键切换待办")
        button.setAccessibilitySelected(selected)
        button.needsDisplay = true
        if requested == index {
            DispatchQueue.main.async { [weak button] in
                guard requested == index, let button, let window = button.window else { return }
                window.makeFirstResponder(button)
                requested = nil
            }
        }
    }
}
