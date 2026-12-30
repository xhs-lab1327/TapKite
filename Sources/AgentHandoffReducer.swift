// AgentHandoffReducer.swift — 交回 Agent 的事怎么往下走：等回报、自动重试 3 次、标琥珀（纯函数，见 AgentHandoffState.swift）
import Foundation

enum AgentHandoffReducer {
    /// 报了「还在做」以后最多再等多久（过了还没报 status、也没在跑、后台也没东西 → 按没回报处理）
    static let inProgressMax: TimeInterval = 15 * 60
    /// 到点时后台还在跑：先不问，过这么久再看
    static let backgroundDelay: TimeInterval = 5
    /// 差这么一点也算到点（同时到点的几件合成一条）
    private static let slack: TimeInterval = 0.05

    static func reduce(_ s: inout AgentHandoffState, _ action: AgentHandoffAction, _ facts: AgentHandoffFacts) -> [AgentHandoffEffect] {
        switch action {
        case .handedOff(let cardId, let key, let a, let inDeck, let at):
            let h = AgentHandoff(id: s.nextID(), cardId: cardId, key: key, action: a, inDeck: inDeck, started: at)
            let before = s.items[h.target].map { drop($0, &s) } ?? []
            s.set(h)
            return before + retryTimer(s)

        case .reported(let target, let ok, let reason, let at):
            guard var h = s.items[target] else { return [] }
            if ok { return drop(h, &s) + retryTimer(s) }
            let why = reason ?? "没成功"
            if h.phase == .waiting { return fail(h, why, at, &s, facts) + retryTimer(s) }
            // 已经在等重试 / 已经标了琥珀：只换原因
            h.reason = why
            s.set(h)
            return h.phase == .failed ? [.card(h, .reason(why))] : []

        case .progressed(let target, let note, let at):
            guard var h = s.items[target] else { return [] }
            h.progressAt = at
            h.phase = .waiting
            h.tries = 0
            s.set(h)
            return [.card(h, .progress(note: note)),
                    .log("「\(facts.cards[h.cardId]?.title ?? h.cardId)」Agent 说还在做（\(note)）→ 接着等，不问「做了吗」"),
                    .startTimer(.progress(h.id), at: at + inProgressMax)]

        case .progressTimedOut(let id, let idle, let at):
            guard idle, let h = s.items.values.first(where: { $0.id == id }), h.phase == .waiting,
                  let since = h.progressAt, at - since >= inProgressMax - 1 else { return [] }
            return fail(h, "没回报", at, &s, facts) + retryTimer(s) + [.refresh]

        case .turnEnded(let stopped, let at):
            // 交回 Agent 的事：这一轮结束了还没回报 = 没确认，和报错一样 → 2 / 5 / 10 秒后自动问「做了吗」；停下了的不重试
            // 后台还有东西在跑（Agent 把活放到后台就停下了，跑完它会自己接着做、再回报）：这不算「没回报」，接着等；
            // 不然会连着问三次「做了吗」、标成没成功，而它其实正在做
            let waitBackground = facts.backgroundCount > 0 && !stopped
            var out: [AgentHandoffEffect] = []
            for h in s.sorted where h.phase == .waiting {
                if stopped { out += stop(h, &s, facts) } else if waitBackground || h.progressAt != nil { continue } else { out += fail(h, "没回报", at, &s, facts) }
            }
            if waitBackground, s.items.values.contains(where: { $0.phase == .waiting }) {
                out.append(.log("这一轮结束了、交回去的还没回报，但后台还在跑 \(facts.backgroundCount) 件 → 接着等，不问「做了吗」"))
            }
            return out + retryTimer(s)

        case .backgroundWentQuiet(let at):
            let waiting = s.sorted.filter { $0.phase == .waiting }
            guard !waiting.isEmpty else { return [] }
            return waiting.flatMap { fail($0, "没回报", at, &s, facts) } + retryTimer(s) + [.refresh]

        case .retryDue(let at):
            return askAgain(at, &s, facts)

        case .retryTapped(let target, let at):
            // 自动重试用完了以后：重新数 3 次，先问做了没有
            guard facts.connected, var h = s.items[target], let card = facts.cards[h.cardId] else { return [] }
            h.tries = 0
            h.phase = .waiting
            h.reason = nil
            h.started = at
            s.set(h)
            return [.card(h, .restarted), .log("「\(card.title)」点了「重试」→ 先问 Agent 做了没有")] + retryTimer(s) + [.ask([h]), .refresh]

        case .cardsChanged:
            // 交回去的那件不再等、不再重试（一摞里那一行当办完了，写原因）
            let before = s.items.count
            var out: [AgentHandoffEffect] = []
            for h in s.sorted {
                if let card = facts.cards[h.cardId] {
                    guard let why = card.withdrawn else { continue }
                    out.append(.card(h, .withdrawn(reason: why)))
                }
                out += drop(h, &s)
            }
            return s.items.count == before ? [] : out + retryTimer(s)

        case .acknowledged(let targets):
            for t in targets {
                guard var h = s.items[t] else { continue }
                h.acknowledged = true
                s.set(h)
            }
            return []

        case .closed:
            return [.cancelTimer(.retry)] + s.sorted.filter { $0.progressAt != nil }.map { .cancelTimer(.progress($0.id)) }
        }
    }

    /// 没回报（这一轮结束了）/ 报了没成功：还有次数就 2 / 5 / 10 秒后自动问「做了吗」（按钮 / 那一行照样转圈，一行小字）；
    /// 用完了标琥珀：单张卡按钮「重试」+「改一下」，一摞里那一行琥珀 +「重试」「改一下」
    private static func fail(_ was: AgentHandoff, _ reason: String, _ at: CFTimeInterval, _ s: inout AgentHandoffState,
                             _ facts: AgentHandoffFacts) -> [AgentHandoffEffect] {
        guard let card = facts.cards[was.cardId] else { return drop(was, &s) }
        var h = was
        h.reason = reason
        defer { s.set(h) }
        if h.tries < facts.retries.count {
            let w = facts.retries[h.tries]
            h.phase = .retry
            h.retryAt = at + w
            return [.card(h, .retryLater(note: reason + " · \(secs(w)) 秒后自动重试")),
                    .log("「\(card.title)」\(reason) → \(secs(w)) 秒后自动重试（第 \(h.tries + 1) 次）")]
        }
        h.phase = .failed
        h.acknowledged = false
        return [.card(h, .gaveUp(reason: reason, tries: h.tries)),
                .log("「\(card.title)」\(reason)" + (h.tries > 0 ? "，自动重试了 \(h.tries) 次还是不行" : "") + " → 标琥珀，等你决定")]
    }

    /// 停下了（■）：在等的不再重试 —— 单张卡按钮复原，一摞里那一行琥珀「停下了」
    private static func stop(_ was: AgentHandoff, _ s: inout AgentHandoffState, _ facts: AgentHandoffFacts) -> [AgentHandoffEffect] {
        guard facts.cards[was.cardId] != nil else { return drop(was, &s) }
        guard was.inDeck else { return [.card(was, .stopped)] + drop(was, &s) }
        var h = was
        h.phase = .failed
        h.reason = "停下了"
        s.set(h)
        return [.card(h, .stopped)]
    }

    /// 到点的自动重试：问 Agent「做了吗？没做就做；做了就只回报 status」（同时到点的几件合成一条）
    private static func askAgain(_ at: CFTimeInterval, _ s: inout AgentHandoffState, _ facts: AgentHandoffFacts) -> [AgentHandoffEffect] {
        let due = s.sorted.filter { $0.phase == .retry && $0.retryAt <= at + slack }
        if facts.backgroundCount > 0 {
            for var h in due {
                h.retryAt = at + backgroundDelay
                s.set(h)
            }
            return retryTimer(s)
        }
        var out: [AgentHandoffEffect] = [], items: [AgentHandoff] = []
        for var h in due {
            guard let card = facts.cards[h.cardId], card.withdrawn == nil else { out += drop(h, &s); continue }
            h.tries += 1
            h.phase = .waiting
            s.set(h)
            out.append(.card(h, .asked(note: "自动重试第 \(h.tries) 次…")))
            items.append(h)
        }
        var ask: [AgentHandoffEffect] = []
        if !items.isEmpty {
            if facts.connected {
                out.append(.log("自动重试 → 问 Agent「做了吗」（\(items.map { facts.cards[$0.cardId]?.title ?? "" }.joined(separator: "、"))）"))
                ask = [.ask(items)]
            } else {
                for h in items { out += fail(h, "还没连上 Agent", at, &s, facts) }
            }
        }
        // 先定时再发：发出去的那一下外面可能马上回来改状态、重新定时，不能再被这里的盖掉
        return out + retryTimer(s) + ask + [.refresh]
    }

    private static func drop(_ h: AgentHandoff, _ s: inout AgentHandoffState) -> [AgentHandoffEffect] {
        s.remove(h.target)
        return h.progressAt == nil ? [] : [.cancelTimer(.progress(h.id))]
    }

    /// 自动重试的定时跟着最早要问的那一件；没有要问的就取消
    private static func retryTimer(_ s: AgentHandoffState) -> [AgentHandoffEffect] {
        let next = s.items.values.filter { $0.phase == .retry }.map(\.retryAt).min()
        return [next.map { .startTimer(.retry, at: $0) } ?? .cancelTimer(.retry)]
    }

    /// 「2」「0.5」：重试提示里的秒数
    static func secs(_ t: TimeInterval) -> String {
        t >= 1 || t == 0 ? "\(Int(t.rounded()))" : String(format: "%.1f", t)
    }
}
