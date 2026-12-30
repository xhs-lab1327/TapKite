// AICardViewStamp.swift — 卡片右下角一行小字：最后一次到 / 更新的时间，有以前的版本时翻版本
import Cocoa

/// 卡片右下角的时间（「更新于 14:32」）
final class AICStampItem: AICItem {
    private let label: AICText
    var text: String {
        get { label.text.string }
        set { label.text = AIC.text(newValue, AIC.digits(10.5), AIC.t3) }
    }
    init(_ text: String) {
        label = AICText(AIC.text(text, AIC.digits(10.5), AIC.t3))
        super.init(frame: .zero)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.naturalSize
        label.frame = NSRect(x: max(0, w - s.width), y: 0, width: min(s.width, w), height: s.height)
        return s.height
    }
}

/// 右下角那行（有以前的版本时）：「‹ 第 3 / 3 版 · 更新于 14:32 ›」——两边小箭头翻版本，到头的那边变淡、不能按
final class AICVersionItem: AICItem {
    let prev = AICTap(label: "上一版")
    let next = AICTap(label: "下一版")
    private let label: AICText
    var text: String {
        get { label.text.string }
        set { label.text = AIC.text(newValue, AIC.digits(10.5), AIC.t3); needsLayout = true }
    }
    init(_ text: String, canPrev: Bool, canNext: Bool, onPrev: @escaping () -> Void, onNext: @escaping () -> Void) {
        label = AICText(AIC.text(text, AIC.digits(10.5), AIC.t3))
        super.init(frame: .zero)
        for (t, sym, can, act, tip) in [(prev, "chevron.left", canPrev, onPrev, "看上一版"), (next, "chevron.right", canNext, onNext, "看下一版")] {
            t.layer?.cornerRadius = 10
            t.hoverColor = NSColor(white: 1, alpha: 0.08)
            t.pressColor = NSColor(white: 1, alpha: 0.14)
            t.toolTip = tip
            let i = AICImage(symbol: sym, size: 9, weight: .bold, color: can ? AIC.t2 : AIC.t3)
            i.frame = NSRect(x: 4, y: 3, width: 14, height: 14)
            t.addSubview(i)
            t.onPress = act
            t.enabled = can
            if !can { t.alphaValue = 0.35 }
            addSubview(t)
        }
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.naturalSize
        let h: CGFloat = 20
        next.frame = NSRect(x: w - 22 + 4, y: 0, width: 22, height: h)
        let lw = min(s.width, max(0, w - 2 * 22 - 8))
        label.frame = NSRect(x: next.frame.minX - 2 - lw, y: AIC.px((h - s.height) / 2), width: lw, height: s.height)
        prev.frame = NSRect(x: label.frame.minX - 2 - 22, y: 0, width: 22, height: h)
        return h
    }
}

/// 右下角那行小字（时间，或「‹ 第几版 ›」）自己跟着时间换字；还在半小时以内时每 20 秒看一眼要不要换字（只换这一行，不重画卡片）
final class AICStampLine {
    weak var card: AICardView?
    private var stampItem: AICStampItem?
    /// 现在这版、有以前的版本时右下角那行（时间跟着走：「3 分钟前」）
    private var versionItem: AICVersionItem?
    private var stampTimer: Timer?

    /// 重画时换上新的那一行（看以前的一版时两个都是 nil：时间不走）
    func show(stamp: AICStampItem? = nil, version: AICVersionItem? = nil) {
        stampItem = stamp
        versionItem = version
        scheduleStampTick()
    }

    /// 进了窗口接着走，出了窗口停
    func windowChanged() {
        if card?.window == nil { stampTimer?.invalidate(); stampTimer = nil } else { stampTick(); scheduleStampTick() }
    }

    private func scheduleStampTick() {
        stampTimer?.invalidate()
        stampTimer = nil
        guard stampItem != nil || versionItem != nil, card?.window != nil, let t = card?.state?.updatedAt, Date().timeIntervalSince(t) < AICardView.stampRelativeWindow + 30 else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.stampTick() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        stampTimer = timer
    }

    private func stampTick() {
        guard let st = card?.state, let t = st.updatedAt, card?.window != nil, stampItem != nil || versionItem != nil else { stampTimer?.invalidate(); stampTimer = nil; return }
        if let it = stampItem {
            let text = (st.version > 1 ? "更新于 " : "") + AICardView.stamp(t)
            if it.text != text {
                it.text = text
                it.frame.size.height = it.measure(it.frame.width)      // 靠右：字变了重新排一下位置（高度不变）
            }
        } else if let it = versionItem {
            let n = st.versionCount
            let text = AICardView.versionText(index: n - 1, of: n, at: t, updated: true)
            if it.text != text {
                it.text = text
                it.frame.size.height = it.measure(it.frame.width)
            }
        }
        if Date().timeIntervalSince(t) >= AICardView.stampRelativeWindow + 30 { stampTimer?.invalidate(); stampTimer = nil }
    }
}

extension AICardView {
    /// 「第 3 / 3 版 · 更新于 14:32」（第一版写「第 1 / 3 版 · 14:20」）
    static func versionText(index: Int, of n: Int, at t: Date?, updated: Bool, now: Date = Date()) -> String {
        "第 \(index + 1) / \(n) 版" + (t.map { " · " + (updated ? "更新于 " : "") + stamp($0, now: now) } ?? "")
    }

    private static let stampToday: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let stampOther: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f }()
    /// 半小时以内写「刚刚」「3 分钟前」（一眼看出新不新），更早的写当时的时间（今天的只写几点，别的日子带月日）
    static let stampRelativeWindow: TimeInterval = 30 * 60
    static func stamp(_ t: Date, now: Date = Date()) -> String {
        let age = now.timeIntervalSince(t)
        if age >= 0, age < stampRelativeWindow {
            let m = Int(age / 60)
            return m < 1 ? "刚刚" : "\(m) 分钟前"
        }
        return (Calendar.current.isDateInToday(t) ? stampToday : stampOther).string(from: t)
    }
}
