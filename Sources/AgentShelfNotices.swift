// AgentShelfNotices.swift — 胶囊架下面的提示、点圆点时原窗口亮一下（什么时候该出由 AgentShelf 定）
import Cocoa

fileprivate typealias SM = AgentShelfMetrics

final class AgentShelfNotices {
    private var toastView: AgentShelfToast?
    /// 原窗口亮过的边框、出过的提示（按先后，测试用）
    private(set) var pingLog: [CGRect] = []
    private(set) var noticeLog: [String] = []

    /// 发起时那个窗口亮一下边框（知道它在哪才亮）
    func ping(_ c: AgentCardShell) {
        guard let id = c.originWindow, let f = AgentShelf.windowFrame(id), f.width >= 8, f.height >= 8 else { return }
        pingLog.append(f)
        AgentWindowPing.flash(f)
    }

    /// 胶囊架下面一条提示（默认 2.2 秒）
    func notice(_ text: String, display: CGDirectDisplayID?, duration: TimeInterval) {
        noticeLog.append(text)
        let t = toastView ?? AgentShelfToast()
        toastView = t
        let vis = ScreenGeometry.visibleFrameCG(AgentShelf.screen(display: display))
        t.show(text, right: vis.maxX - SM.right, top: vis.minY + SM.top + SM.height + 12, duration: duration)
    }

    /// 前两次从手边收走：告诉你东西去哪了、怎么拿回来 / 关掉（卡片上的「–」「✕」看得见，胶囊架上的点、划看不出来）
    func shelveHint(display: CGDirectDisplayID?) {
        guard let k = AgentShelf.shelveHintKey else { return }
        let n = UserDefaults.standard.integer(forKey: k)
        guard n < 2 else { return }
        UserDefaults.standard.set(n + 1, forKey: k)
        notice(AgentShelf.shelveHintText, display: display, duration: 5)
    }
}
