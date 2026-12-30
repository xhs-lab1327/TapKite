// AgentShelfRules.swift — 胶囊架的规矩：1 分钟规则、谁要找你、谁在前谁归档、下一个等你的是谁、放回时放哪、跟不跟着人换屏幕、怎么算拖怎么算划
//
// 都是纯函数：只看传进来的样子和时间，不碰卡片、窗口、现在几点。照着做的是 AgentShelf（和它的 AgentShelfRack / AgentShelfDrag）。
import CoreGraphics
import Foundation

enum AgentShelfRules {
    // MARK: 1 分钟规则

    /// 手边 / 右上角展开着的一张卡现在的样子
    struct Open {
        var visible = true, pinned = false, listening = false, carrying = false, dragging = false, animating = false
        var working = false, main = false
    }

    /// 计不计时。指针停在上面的也不计，那个由 AgentShelf.pointerOver 看
    static func counts(_ dock: AgentDock, _ c: Open) -> Bool {
        guard !c.pinned, !c.listening, !c.carrying, !c.dragging, !c.animating else { return false }
        switch dock {
        // 手边：在跑（或主会话）才计时；钉住的、正在说话 / 拖动的、看不见的不计
        case .float: return c.visible && (c.working || c.main)
        case .expanded: return true
        case .shelf, .archived: return false
        }
    }

    enum Timed: Equatable {
        /// 还没到点；快到了时带倒计时细线还剩多少（0–1）
        case waiting(countdown: CGFloat?)
        /// 满 1 分钟没碰：收走
        case overdue
        /// 在用工具、几秒没出新的回答：是长任务，不等 1 分钟
        case longTask
    }

    /// quiet：手边的卡在用工具、之后没出新的回答（这时不看 1 分钟，时间短，不出倒计时线）
    static func timed(quiet: Bool, now: CFTimeInterval, idleSince: CFTimeInterval, replyAt: CFTimeInterval, _ timing: AgentShelfTiming) -> Timed {
        if quiet { return now - max(idleSince, replyAt) >= timing.quickReply ? .longTask : .waiting(countdown: nil) }
        let left = timing.rule - (now - idleSince)
        if left <= 0 { return .overdue }
        return .waiting(countdown: left < timing.countdown ? CGFloat(left / timing.countdown) : nil)
    }

    // MARK: 变淡、归档

    /// 收着的很久没碰。keep：钉住的、主会话（都不变）；unseen：有没看过的（不变淡也不归档）；outstanding：没办完的（不归档）。
    /// fadeMinutes / archiveMinutes 是设置里的分钟数，0 = 从不；minute 是一「分钟」多少秒
    static func aging(untouched q: TimeInterval, keep: Bool, unseen: Bool, outstanding: Bool,
                      fadeMinutes: Int, archiveMinutes: Int, minute: TimeInterval) -> (stale: Bool, archive: Bool) {
        guard !keep, !unseen else { return (false, false) }
        return (fadeMinutes > 0 && q >= Double(fadeMinutes) * minute,
                archiveMinutes > 0 && q >= Double(archiveMinutes) * minute && !outstanding)
    }

    // MARK: 找你

    enum Attention: Equatable {
        case leave
        /// 不用找你了：下次再要找你算新的一次
        case clear
        /// 变成要找你的那一下
        case raise
    }

    /// 变成「要你确认 / 拍板 / 做完了没看」的那一下才找你。重启后正在放回的放好了再看；正在飞的落地后下一次再看
    static func attention(wants: Bool, flagged: Bool, flying: Bool, restoring: Bool) -> Attention {
        guard !restoring else { return .leave }
        guard wants else { return .clear }
        return flagged || flying ? .leave : .raise
    }

    enum Summon: Equatable { case none, restartClock, blink, expand }

    /// 怎么找：收着的，没别的展开着（occupied：有一张展开着，或任务面板开着）就原地展开精简卡，否则在圆点上闪琥珀；展开着的重新计时
    static func summon(_ dock: AgentDock, occupied: Bool) -> Summon {
        switch dock {
        case .expanded: return .restartClock
        case .shelf: return occupied ? .blink : .expand
        case .float, .archived: return .none
        }
    }

    /// 琥珀：收着、而且要你确认 / 拍板 / 有没成功的 / 做完了没看（重启后正在放回的先不算：回放时会被算成没看过）
    static func isAmber(_ dock: AgentDock, restoring: Bool, needsYou: Bool, working: Bool, seen: Bool) -> Bool {
        dock == .shelf && !restoring && (needsYou || (!working && !seen))
    }

    // MARK: 谁在前

    enum Rank: Int { case amber, running, quiet }
    static func rank(amber: Bool, working: Bool) -> Rank { amber ? .amber : working ? .running : .quiet }

    struct Standing {
        var rank: Rank
        /// 变成琥珀的时间
        var attnAt: CFTimeInterval
        var born: CFTimeInterval
    }

    /// 胶囊架的顺序：琥珀的在前（先到先排），然后在跑的（新的在前），然后做完看过的（新的在前）
    static func before(_ a: Standing, _ b: Standing) -> Bool {
        if a.rank != b.rank { return a.rank.rawValue < b.rank.rawValue }
        if a.rank == .amber, a.attnAt != b.attnAt { return a.attnAt < b.attnAt }
        return a.born > b.born
    }

    /// 排好以后怎么占位置（amber：从打头的起，各是不是琥珀；expanded：这块屏幕右上角有展开着的）。
    /// lead：打头那个是不是带字的胶囊 —— 最需要你的那个才是，做完看过的、只是在跑的排在最前也只留图标（指针停上去再展开看主题和这一步）。
    /// 在跑的彩虹环在转就看得出在跑 —— 几个对话一起跑时不再总有一条长胶囊占着右上角。
    /// shown：排得下几个。圆点最多 4 个，再多的收进「+N」；打头那个（没有展开着的时候）收成图标也不算在 4 个圆点里
    static func rack(amber: [Bool], expanded: Bool) -> (lead: Bool, shown: Int) {
        (!expanded && amber.first == true, min(amber.count, AgentShelfMetrics.maxDots + (expanded ? 0 : 1)))
    }

    struct Waiter {
        var topic: String
        var bundleID: String?
        var attnAt: CFTimeInterval
        var target: ObjectIdentifier
    }

    /// 展开着的完整卡：还有别的在等你 →「下一个等你的：主题 · 共 N 个」。waiters：除了它以外琥珀的；compact：它是精简卡（不显示）
    static func next(_ waiters: [Waiter], compact: Bool) -> AgentNextWaiting? {
        let line = waiters.sorted { $0.attnAt < $1.attnAt }
        guard !compact, let first = line.first else { return nil }
        return AgentNextWaiting(topic: first.topic, count: line.count, bundleIDs: line.prefix(3).map(\.bundleID), target: first.target)
    }

    // MARK: 点别处

    enum Outside: Equatable { case ignore, shelve, close }

    /// 点了别处（钉住的不到这里）。unfinished：还有没办完的，或者是主会话
    static func outside(_ dock: AgentDock, visible: Bool, unfinished: Bool, compact: Bool) -> Outside {
        switch dock {
        case .float: return !visible ? .ignore : unfinished ? .shelve : .close
        // 精简卡：点别处不会让它消失。
        // 从右上角点开的：点别处收回胶囊（不关掉，办没办完都一样）；只有放在屏幕中间、没钉住的才会点别处就没了
        case .expanded: return compact ? .ignore : .shelve
        case .shelf, .archived: return .ignore
        }
    }

    // MARK: 在哪块屏幕

    /// 收着的排在哪块屏幕：人在的那块（还没定 / 那块屏幕没了：它自己记的那块）；右上角展开着的就在它展开的那块。
    /// screens：现在接着的
    static func display(_ dock: AgentDock, active: CGDirectDisplayID?, own: CGDirectDisplayID?, screens: [CGDirectDisplayID]) -> CGDirectDisplayID? {
        if dock == .shelf, let active, screens.contains(active) { return active }
        return own
    }

    enum Follow: Equatable {
        case stay
        /// 还没定 / 原来那块屏幕没了：马上定在这块
        case settle
        /// 刚到另一块：开始等
        case arrive
        /// 还没停够，或者正按着 / 拖着胶囊、有动画在走
        case wait
        case move
    }

    /// 人换到另一块屏幕上（停了 0.5 秒）：收着的都跟过去
    static func follow(to d: CGDirectDisplayID, from current: CGDirectDisplayID?, screens: [CGDirectDisplayID],
                       pending: (id: CGDirectDisplayID, since: CFTimeInterval)?, now: CFTimeInterval, busy: Bool) -> Follow {
        guard let current, screens.contains(current) else { return .settle }
        guard d != current else { return .stay }
        guard let pending, pending.id == d else { return .arrive }
        return now - pending.since >= 0.5 && !busy ? .move : .wait
    }

    // MARK: 按、拖、划

    enum Pull: Equatable { case swipe, drag }

    /// 按着挪了 (dx, dy)：没过 6pt 还不算。往右划 = 移除；往左 / 往下拖 = 拿出来（按方向分开）
    static func pull(dx: CGFloat, dy: CGFloat) -> Pull? {
        guard hypot(dx, dy) > 6 else { return nil }
        return dx > 0 && abs(dy) < dx * 0.8 ? .swipe : .drag
    }

    /// 往右划了这么远再松手才移除，不够就弹回去
    static func swipedAway(_ dx: CGFloat) -> Bool { dx > 70 }

    /// 虚线框：屏幕右上角、宽 420 高 60（visible：那块屏幕的可见区，CG）
    static func zoneRect(visible v: CGRect) -> CGRect {
        CGRect(x: v.maxX - 6 - AgentShelfMetrics.zone.width, y: v.minY + AgentShelfMetrics.top - 8, width: AgentShelfMetrics.zone.width, height: AgentShelfMetrics.zone.height)
    }

    /// p 在虚线框附近（上面 64pt、右边 440pt 里）算拖进去了
    static func inZone(_ p: CGPoint, visible v: CGRect) -> Bool {
        p.y < v.minY + AgentShelfMetrics.top + 64 && p.x > v.maxX - 440
    }
}
