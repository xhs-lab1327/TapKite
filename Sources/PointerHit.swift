// PointerHit.swift — 指针长按时「按下点下面是什么」的判断（纯计算，不读窗口、不发事件）
// PointerPressMonitor 取窗口列表后交给这里；测试见 Tests/PointerHitTests
import CoreGraphics

/// 包含按下点的一个窗口。mySurface：本工具的窗口在这一点上点不中（触控层、点不中的提示窗、透明窗口里没画东西的地方）
struct HitWindow { let id: CGWindowID; let pid: pid_t; let owner: String; let layer: Int; let bounds: CGRect; var mySurface = false }
/// 桌面 / 某个普通窗口 / 别的（菜单、程序坞、本工具的卡片…长按没事可做，直接放行）
enum PointerHit: Equatable {
    case desktop, window(CGWindowID), other(String)   // other 带原因，写进诊断日志

    /// hits：包含该点的窗口，前 → 后；screens：各屏幕（CG 坐标）；target：事件里系统算好的接收进程（0 = 没有）
    static func classify(at p: CGPoint, target: pid_t, me: pid_t, hits: [HitWindow], screens: [CGRect]) -> PointerHit {
        // 铺满整屏、或比屏幕还大的非普通层窗口多半是透明覆盖层（程序坞、显示器工具…），点击会从中穿过。
        // 实测 ChatGPT 的第 3 层透明窗口有时只盖住屏幕右边一大块（x=593 起、高 1867pt）：不能只认铺满整屏的
        let here = screens.first { $0.contains(p) }
        func isOverlay(_ w: HitWindow) -> Bool {
            guard w.layer != 0 else { return false }
            if screens.contains(where: { w.bounds.contains($0.insetBy(dx: 1, dy: 1)) }) { return true }
            guard let s = here else { return false }
            return w.bounds.width > s.width + 1 || w.bounds.height > s.height + 1   // 菜单、弹窗、浮动面板都不会比屏幕还大
        }
        func other(_ why: String, _ w: HitWindow) -> PointerHit {
            .other("\(why)：\(w.owner)#\(w.id) 第 \(w.layer) 层 \(Int(w.bounds.minX)),\(Int(w.bounds.minY)) \(Int(w.bounds.width))x\(Int(w.bounds.height))")
        }
        // 最上面是本工具的回答卡片、设置窗：交给它们。不激活的卡片收到的按下，事件里的接收进程是前台应用，
        // 不先看这里会被当成按在那个应用的窗口上，扣住到长按时长再交还（卡片上的按住手势因此晚一拍、松手还可能丢）
        if let top = hits.first(where: { !($0.pid == me && $0.mySurface) && !($0.pid != me && isOverlay($0)) }), top.pid == me {
            return other("本工具的窗口", top)
        }
        if target > 0, target != me {
            let mine = hits.filter { $0.pid == target }
            if let w = mine.first(where: { !isOverlay($0) }) { return w.layer == 0 ? .window(w.id) : other("非普通层", w) }
            if let w = mine.first { return other("只有覆盖层", w) }   // 点在程序坞之类上面
            // 访达桌面不在列表里：此处没有任何普通窗口才算桌面
            if let w = hits.first(where: { $0.layer == 0 && $0.pid != me }) { return other("接收进程 \(target) 在此没有窗口", w) }
            return .desktop
        }
        for w in hits {
            if w.pid == me {
                // 触控层与点不中的提示窗跳过；本工具的设置窗、回答卡片等照常交给它们
                if w.mySurface { continue }
                return other("本工具的窗口", w)
            }
            if isOverlay(w) { continue }
            return w.layer == 0 ? .window(w.id) : other("非普通层", w)
        }
        return .desktop
    }
}
