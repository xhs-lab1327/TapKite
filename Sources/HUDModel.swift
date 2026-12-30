// HUDModel.swift — 浮层的数据：胶囊上现在写什么（HUDCardModel）、说话的音量和声纹历史（HUDLevelModel）
import Cocoa
import SwiftUI
import QuartzCore

final class HUDCardModel: ObservableObject {
    enum Phase: Equatable { case listening, processing, success, failure }
    enum Accessory: Equatable { case keyboard }

    @Published var phase: Phase = .listening
    @Published var ai = false
    @Published var title = ""               // 应用名
    @Published var icon: NSImage?           // 应用图标
    @Published var transcript = ""
    @Published var hint = ""
    @Published var hintProminent = false    // 提示盖过说的话（如「松开手指取消」）
    @Published var message = ""
    @Published var accessory: Accessory?    // 右端的小圆钮：AI 说话时「改用打字」

    @Published var shown = false        // 入场
    @Published var leaving = false      // 退场
    @Published var active = false       // 动画时钟是否运行（隐藏时暂停，不耗电）
    @Published var popToken = 0         // 结果弹入
    @Published var shakeToken = 0       // 失败轻摇

    @Published var cardWidth: CGFloat = 0
    @Published var textWidth: CGFloat = 150
    @Published var canvasSize: CGSize = .zero
    @Published var anchorTop = false
    @Published var anchorX: CGFloat = 0     // 触点在画布中的 x
    @Published var touchY: CGFloat = 0      // 触点在画布中的 y（向下）

    var isResult: Bool { phase == .success || phase == .failure }
    /// 还没说话：那行字是「应用图标 应用名 · 提示」，细一档、半透明
    var isPrompt: Bool { !isResult && transcript.isEmpty && !(hintProminent && !hint.isEmpty) }
    var showsIcon: Bool { isPrompt && icon != nil }

    /// 胶囊里唯一的一行字：结果 > 醒目提示 > 说的话 > 「应用名 · 提示」
    var line: String {
        if isResult { return message }
        if hintProminent, !hint.isEmpty { return hint }
        if !transcript.isEmpty { return transcript }
        return [title, hint].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// 电平：不走 @Published（避免 30Hz 触发整卡 diff），由点阵 / 柔光的 TimelineView 每帧读取并插值；
/// 另记最近 1.2 秒的历史，声纹每列显示过去某一刻的音量（从右往左滚）
final class HUDLevelModel {
    private var target: CGFloat = 0
    private var fast: CGFloat = 0
    private var slow: CGFloat = 0
    private var lastSample: CFTimeInterval = 0
    private var history: [(t: CFTimeInterval, v: CGFloat)] = []
    private var rim: (t: CFTimeInterval, angle: Double) = (0, -40)
    /// 当前状态从何时开始（✓ / ✕ 渐亮、描边变色都从这里算）
    private(set) var phaseAt: CFTimeInterval = 0
    /// 截图时把时钟停住
    private var frozen: CFTimeInterval?

    func now() -> CFTimeInterval { frozen ?? CACurrentMediaTime() }

    func set(_ raw: Float) {
        // 去掉底噪、放大说话区间：-44dB 以下视为安静，约 -14dB 满幅
        target = min(max((CGFloat(raw) - 0.12) / 0.6, 0), 1)
    }

    func reset() {
        target = 0
        fast = 0
        slow = 0
        history.removeAll(keepingCapacity: true)
    }

    func markPhase() { phaseAt = now() }

    /// 返回（快、慢）两路平滑值：快的进声纹历史，慢的给「是否在说话」和 AI 柔光的呼吸
    @discardableResult
    func sample() -> (fast: CGFloat, slow: CGFloat) {
        let now = now()
        let dt = lastSample == 0 ? 1.0 / 60 : min(0.1, max(0, now - lastSample))
        lastSample = now
        fast += (target - fast) * CGFloat(1 - exp(-dt / 0.07))
        slow += (target - slow) * CGFloat(1 - exp(-dt / 0.22))
        if now - (history.last?.t ?? 0) >= 1.0 / 90 {
            history.append((now, fast))
            if let i = history.firstIndex(where: { now - $0.t <= 1.2 }), i > 0 { history.removeFirst(i) }
        }
        return (fast, slow)
    }

    /// 过去某一刻的音量（线性插值；比最早的记录还早时为 0）
    func level(at t: CFTimeInterval) -> CGFloat {
        guard let last = history.last else { return 0 }
        if t >= last.t { return last.v }
        var i = history.count - 1
        while i > 0, history[i - 1].t > t { i -= 1 }
        guard i > 0 else { return 0 }
        let a = history[i - 1], b = history[i]
        return a.v + (b.v - a.v) * CGFloat((t - a.t) / max(b.t - a.t, 1e-6))
    }

    /// 描边 / 柔光的转角（度）：按时间积分，换速度时不跳
    func rimAngle(degreesPerSecond speed: Double) -> Double {
        let now = now()
        rim = (now, (rim.angle + speed * min(0.1, max(0, now - rim.t))).truncatingRemainder(dividingBy: 360))
        return rim.angle
    }

    /// 截图用：时钟停在 at；speech 这段时间在说话，照真实的平滑方式算出声纹历史和两路平滑值
    func simulate(at t: CFTimeInterval, speech: ClosedRange<CFTimeInterval>?, phaseAge: CFTimeInterval, rimAngle: Double) {
        frozen = t
        lastSample = t
        phaseAt = t - phaseAge
        rim = (t, rimAngle)
        fast = 0
        slow = 0
        history = []
        let dt = 1.0 / 90
        for u in stride(from: t - 2, through: t, by: dt) {
            let raw = speech?.contains(u) == true ? Self.speech(u) : 0
            fast += (raw - fast) * CGFloat(1 - exp(-dt / 0.07))
            slow += (raw - slow) * CGFloat(1 - exp(-dt / 0.22))
            if t - u <= 1.2 { history.append((u, fast)) }
        }
        target = fast
    }

    /// 像说话的音量起伏：一个个音节，偶尔停顿
    private static func speech(_ u: Double) -> CGFloat {
        let syllable = pow(abs(sin(u * .pi / 0.2 + 0.4)), 0.7)
        let gap = sin(u * 2.3) > -0.7 ? 1.0 : 0.15
        let raw = (0.42 + 0.4 * syllable * (0.6 + 0.4 * sin(u * 5.3 + 1))) * gap
        return CGFloat(min(max((raw - 0.12) / 0.6, 0), 1))
    }
}
