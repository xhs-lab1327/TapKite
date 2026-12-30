// AICanvasInbox.swift — 画布里的页面发来的消息怎么收：报错、被拦的请求记下来；tapkite.act 只放行用户刚点过的（纯判断，时间从外面传）
import Foundation

/// 用户在画布里的一次操作：按下鼠标 / 按键算新的一次，松开还是同一次、只把时间往后续（按住久了再松手，照样是刚点过）
struct AICanvasGesture: Equatable {
    /// 第几次；0 = 还没碰过
    private(set) var id = 0
    private(set) var at: TimeInterval = -1

    mutating func began(at t: TimeInterval) { id += 1; at = t }
    mutating func ended(at t: TimeInterval) { if id > 0 { at = t } }
}

struct AICanvasInbox {
    /// 脚本报错（去重，按先后）：(消息, 行号)
    private(set) var errors: [(String, Int)] = []
    /// 被 CSP 拦掉的请求（去重）
    private(set) var blocked: [String] = []
    /// 页面调过哪些 tapkite.act（自检报告用；去重，最多记 32 个，一个最多 160 字）：页面循环调也不会一直占内存
    private(set) var acts: [String] = []
    private var consumedGesture = 0

    /// 收下一条以后要做的事
    enum Event: Equatable {
        /// 用户点过之后的 tapkite.act（还没查 bridge）
        case act(String)
        /// 页面自己调的（没有用户手势），被拦下
        case rejectedAct(String)
        /// 页面想开新窗口，已经拦下
        case navigation
    }

    /// live：卡片里显示的那份（自检时不执行）；gesture：用户最近一次在画布里点 / 按键
    mutating func receive(_ body: Any, live: Bool, mainFrame: Bool, gesture g: AICanvasGesture, now: TimeInterval) -> Event? {
        guard let b = body as? [String: Any], let t = b["t"] as? String else { return nil }
        switch t {
        case "err", "console":
            let msg = String((b["msg"] as? String ?? "Error").prefix(160))
            let line = (b["line"] as? NSNumber)?.intValue ?? 0
            if !errors.contains(where: { $0.0 == msg }) && errors.count < 8 { errors.append((msg, line)) }
        case "csp":
            let uri = String((b["uri"] as? String ?? "").prefix(160))
            let shown = uri.isEmpty || uri == "inline" || uri == "eval" ? "内联代码（\(b["dir"] as? String ?? "?")）" : uri
            if !blocked.contains(shown) && blocked.count < 8 { blocked.append(shown) }
        case "act":
            guard mainFrame, let id = b["id"] as? String else { return nil }
            let shown = String(id.prefix(160))
            if acts.count < 32, !acts.contains(shown) { acts.append(shown) }
            guard live else { return nil }
            // 只认用户刚在画布里点过 / 按过键之后的（1 秒内，按下到松开算一次、只放行一次）
            if g.id > consumedGesture, now - g.at <= 1.0 {
                consumedGesture = g.id
                return .act(id)
            } else {
                return .rejectedAct(id)
            }
        case "nav":
            return .navigation
        default:
            break
        }
        return nil
    }
}
