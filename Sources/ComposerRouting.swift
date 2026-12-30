// ComposerRouting.swift — 字条发给谁：现在选的去向、上次问到的对话、去向列表。怎么判断在 ComposerDestinations（ComposerModel.swift）
import Cocoa

final class ComposerRouting {
    private(set) var destination: ComposerDestination = .auto
    private var last = Composer.Route()
    private var work: DispatchWorkItem?
    private var pickable: [RouteCandidate] { last.candidates + last.starred }

    func reset() { destination = .auto }
    func choose(_ d: ComposerDestination) { destination = d }

    /// 停一会儿没再变就重新问一次
    func schedule(_ refresh: @escaping () -> Void) {
        work?.cancel()
        let w = DispatchWorkItem(block: refresh)
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func cancelScheduled() { work?.cancel(); work = nil }

    /// 问到了有哪些对话、自动会去哪；选的去向不在了就退回自动。返回左边那一小块写什么
    func update(_ route: Composer.Route, hasField: Bool) -> ComposerToken {
        last = route
        destination = ComposerDestinations.valid(destination, candidates: pickable, hasField: hasField)
        return ComposerDestinations.token(destination, candidates: pickable, preview: last.preview)
    }

    /// 去向列表。field：还带着的那个输入框是哪个应用的
    func rows(field: String?) -> [ComposerMenu.Row] {
        ComposerDestinations.rows(candidates: last.candidates, starred: last.starred, running: last.running,
                                  field: field, preview: last.preview,
                                  numbered: last.numbered).map { r in
            ComposerMenu.Row(id: r.id, title: r.title, detail: r.detail, symbol: r.symbol, icon: r.bundleID.flatMap(ComposerIcons.app),
                             checked: r.destination == destination, destination: r.destination, trailing: r.key)
        }
    }

    /// 去向列表底下的一句：右上角有对话时说 ⌘1、⌘2… 是怎么数的
    var footer: String? { last.numbered.isEmpty ? nil : ComposerDestinations.numberedHint }

    /// ⌘N / ⌘1、⌘2… 选的是谁；那个位置上没有对话是 nil
    func shortcut(_ key: String, hasField: Bool) -> ComposerDestination? {
        guard let d = ComposerDestinations.shortcut(key, numbered: last.numbered),
              ComposerDestinations.valid(d, candidates: pickable, hasField: hasField) == d else { return nil }
        return d
    }
}
