// AgentProcessParts.swift — 过程块里的几种行：可能很长的一段字、折起来的一段工具调用、插话的回复
import Cocoa

fileprivate typealias S = AgentShellStyle

/// 过程块里一段可能很长的字（Agent 过程中说的话、插话的回复）：整段折行写出来；超过 limitLines 行时先只露前 foldLines 行
/// （最后一行末尾「…」），下面一小行「展开全文」—— 点这段字本身展开 / 收起，不留点不开的省略号
final class AgentFoldText: AgentShellTap {
    let textView = AgentShellText(wraps: true)
    /// 字上面一小行（「↪ 回你插的话」）；nil = 没有
    private let captionView = AgentShellText(wraps: true)
    private let hint = AgentShellText()
    private let hintIcon = AgentShellImage(symbol: "chevron.down", size: 8.5, weight: .semibold, color: AgentShellStyle.t3)
    let foldLines: Int
    let limitLines: Int
    /// 点开了（整段都露出来）
    var open = false
    /// 长到要折（只看行数，开没开都算）
    private(set) var foldable = false
    var onToggle: (() -> Void)?
    private var shown: (String, NSColor, CGFloat)?
    private var linesHeight: [Int: CGFloat] = [:]

    init(foldLines: Int, limitLines: Int) {
        self.foldLines = foldLines
        self.limitLines = max(foldLines, limitLines)
        super.init(label: nil)
        hoverColor = NSColor(white: 1, alpha: 0.04)
        pressColor = NSColor(white: 1, alpha: 0.07)
        pressScales = false
        layer?.cornerRadius = 6
        hint.isHidden = true
        hintIcon.isHidden = true
        captionView.isHidden = true
        [captionView, textView, hint, hintIcon].forEach(addSubview)
    }

    /// 字上面那一小行（nil = 不要；前面自己加 ↪）
    var caption: String? {
        didSet {
            guard caption != oldValue else { return }
            captionView.isHidden = caption == nil
            guard let s = caption else { return }
            let t = NSMutableAttributedString(attributedString: S.symbolText("arrow.turn.down.right", 10, S.t3, wrap: true, lineHeight: 1.35))
            t.append(S.text(" " + s, S.font(11.5), S.t3, wrap: true, lineHeight: 1.35))
            captionView.text = t
            captionView.setAccessibilityValue(s)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 换字（一样的就不动：流式输出时每 40ms 刷一次）
    func set(_ s: String, font: NSFont, color: NSColor, lineHeight: CGFloat) {
        if let o = shown, o.0 == s, o.1 == color, o.2 == font.pointSize { return }
        shown = (s, color, font.pointSize)
        textView.text = S.text(s, font, color, wrap: true, lineHeight: lineHeight)
        linesHeight = [:]
    }

    /// 现在只露了一截（测试用）
    var isCut: Bool { foldable && !open }
    var fullText: String { textView.text.string }

    /// 宽 w 时排好里面、返回高度
    func measure(_ w: CGFloat) -> CGFloat {
        var top: CGFloat = 0
        if !captionView.isHidden {
            let cs = captionView.size(w)
            captionView.frame = NSRect(x: 0, y: 0, width: w, height: cs.height)
            top = cs.height + 2
        }
        let full = textView.size(w)
        foldable = full.height > lines(limitLines) + 1
        let th = foldable && !open ? min(full.height, lines(foldLines)) : full.height
        textView.frame = NSRect(x: 0, y: top, width: w, height: th)
        var h = top + th
        hint.isHidden = !foldable
        hintIcon.isHidden = !foldable
        onPress = foldable ? { [weak self] in self?.flip() } : nil
        setAccessibilityElement(foldable)
        if foldable {
            setAccessibilityRole(.button)
            setAccessibilityLabel(open ? "收起这段" : "展开这段全文")
            hint.text = S.text(open ? "收起" : "展开全文", S.font(11.5), S.t3)
            hintIcon.image = S.symbol(open ? "chevron.up" : "chevron.down", 8.5, .semibold)
            let hs = hint.naturalSize
            hint.frame = NSRect(x: 0, y: h + 2, width: hs.width, height: hs.height)
            hintIcon.frame = NSRect(x: hs.width + 3, y: h + 2 + floor((hs.height - 10) / 2), width: 10, height: 10)
            h += 2 + hs.height
        }
        return h
    }

    /// n 行字有多高（按带汉字的一行量：汉字走 PingFang，比西文的行高高一截）
    private func lines(_ n: Int) -> CGFloat {
        if let v = linesHeight[n] { return v }
        guard textView.text.length > 0 else { return 0 }
        let attrs = textView.text.attributes(at: 0, effectiveRange: nil)
        let probe = NSAttributedString(string: Array(repeating: "国A", count: n).joined(separator: "\n"), attributes: attrs)
        let v = ceil(probe.boundingRect(with: CGSize(width: 1e4, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        linesHeight[n] = v
        return v
    }

    private func flip() {
        open.toggle()
        onToggle?()
    }
}

/// 过程块里折起来的一段工具调用：「› 12 步 · 读取 …、搜索：…」（一行，放不下尾部省略：点这一行就在下面展开这一段的每一步）；
/// 也用作一步下面「子任务 · 37 步 · 正在：…」那一行（那一步发起的子 Agent 做的每一步，点了在它下面展开）；
/// live = 这一轮还在跑时最下面那行：转圈 + 此刻这一步（整段折行，不省略）+ 右边「这一段 N 步」，下面一小行子任务在做什么
final class AgentRunLine: AgentShellTap {
    private let chevron = AgentShellImage(symbol: "chevron.right", size: 9, weight: .bold, color: AgentShellStyle.t3)
    private let label = AgentShellText()
    private let spinner: AgentShellSpinner?
    private let liveText = AgentShellText(wraps: true)
    private let liveSub = AgentShellText(wraps: true)
    private let count = AgentShellText()
    let live: Bool
    private(set) var open = false
    private(set) var steps = 0

    init(live: Bool = false) {
        self.live = live
        spinner = live ? AgentShellSpinner(side: 12) : nil
        super.init(label: "一段")
        hoverColor = NSColor(white: 1, alpha: 0.06)
        pressColor = NSColor(white: 1, alpha: 0.1)
        pressScales = false
        layer?.cornerRadius = 7
        addSubview(chevron)
        if let spinner {
            [spinner, liveText, liveSub, count].forEach(addSubview)
            liveSub.isHidden = true
        } else {
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 这一行写的字（测试用）
    var line: String {
        live ? liveText.text.string + (steps > 0 ? " · " + count.text.string : "") + (liveSub.isHidden ? "" : " / " + liveSub.text.string) : label.text.string
    }

    /// 折起来的一段：「12 步」（extra：「 · 2 个子任务」）+ 用到的前几样
    func setFold(steps n: Int, hint: String, open o: Bool, extra: String? = nil) {
        open = o
        steps = n
        let s = NSMutableAttributedString(attributedString: S.text("\(n) 步", S.font(12, .medium), S.t2))
        if let extra { s.append(S.text(" · " + extra, S.font(12), S.t2)) }
        if !hint.isEmpty { s.append(S.text(" · " + hint, S.font(12), S.t3)) }
        if !label.text.isEqual(to: s) { label.text = s }
        setAccessibilityLabel("\(n) 步" + (extra.map { "，" + $0 } ?? "") + (hint.isEmpty ? "" : "：" + hint))
        setAccessibilityHelp(o ? "收起这一段" : "展开这一段的每一步")
    }

    /// 一步下面那一行：它发起的子 Agent 做了几步；在做时写正在做的那一步，做完了写用到的前几样
    func setGroup(steps n: Int, now: String?, hint: String, open o: Bool) {
        open = o
        steps = n
        let s = NSMutableAttributedString(attributedString: S.text("子任务 · \(n) 步", S.font(12, .medium), S.t2))
        if let now { s.append(S.text(" · 正在：" + now, S.font(12), S.t3)) } else if !hint.isEmpty { s.append(S.text(" · " + hint, S.font(12), S.t3)) }
        if !label.text.isEqual(to: s) { label.text = s }
        setAccessibilityLabel("子任务 · \(n) 步" + (now.map { "，正在：" + $0 } ?? (hint.isEmpty ? "" : "：" + hint)))
        setAccessibilityHelp(o ? "收起子任务的每一步" : "展开子任务的每一步")
    }

    /// sub：标题下面一小行（这一步发起的子 Agent 在做什么），nil = 没有
    func setLive(_ title: String, steps n: Int, open o: Bool, sub: String? = nil) {
        open = o
        steps = n
        let t = S.text(title, S.font(12.5, .medium), S.t1, wrap: true, lineHeight: 1.35)
        if !liveText.text.isEqual(to: t) { liveText.text = t }
        let c = S.text("这一段 \(n) 步", S.font(12), S.t3)
        if !count.text.isEqual(to: c) { count.text = c }
        liveSub.isHidden = sub == nil
        if let sub {
            let st = S.text(sub, S.font(12), S.t3, wrap: true, lineHeight: 1.35)
            if !liveSub.text.isEqual(to: st) { liveSub.text = st }
        }
        setAccessibilityLabel("现在：" + title + (sub.map { "，" + $0 } ?? "") + (n > 0 ? "，这一段 \(n) 步" : ""))
        setAccessibilityHelp(n == 0 ? "" : o ? "收起这一段" : "展开这一段的每一步")
    }

    /// 宽 w 时排好里面、返回高度
    func measure(_ w: CGFloat) -> CGFloat {
        chevron.image = S.symbol(open ? "chevron.down" : "chevron.right", 9, .bold)
        guard live, let spinner else {
            let h: CGFloat = 24
            chevron.frame = NSRect(x: 4, y: 6, width: 12, height: 12)
            let ls = label.size(max(10, w - 22 - 8))
            label.frame = NSRect(x: 22, y: floor((h - ls.height) / 2), width: ls.width, height: ls.height)
            return h
        }
        chevron.isHidden = steps == 0
        count.isHidden = steps == 0
        let cs = count.isHidden ? .zero : count.naturalSize
        let right = w - 6 - (chevron.isHidden ? 0 : 16) - (count.isHidden ? 0 : cs.width + 8)
        let tw = max(10, right - 22)
        let ts = liveText.size(tw)
        var h = max(24, ts.height + 8)
        spinner.frame = NSRect(x: 4, y: 6, width: 12, height: 12)
        liveText.frame = NSRect(x: 22, y: ts.height + 8 > 24 ? 4 : floor((24 - ts.height) / 2), width: tw, height: ts.height)
        if !liveSub.isHidden {
            let ss = liveSub.size(max(10, w - 6 - 22))
            liveSub.frame = NSRect(x: 22, y: liveText.frame.maxY + 1, width: ss.width, height: ss.height)
            h = max(h, liveSub.frame.maxY + 4)
        }
        var x = w - 6
        if !chevron.isHidden { x -= 12; chevron.frame = NSRect(x: x, y: 6, width: 12, height: 12); x -= 4 }
        if !count.isHidden { count.frame = NSRect(x: x - cs.width, y: floor((24 - cs.height) / 2), width: cs.width, height: cs.height) }
        return h
    }
}

/// 插话下面那一行：↪ + Agent 接到这句以后说的第一段话（整段折行，长的先露 3 行、点这段展开）；还没回时转圈
final class AgentReplyRow: AgentShellFlipped {
    let lead: NSView
    let text: AgentFoldText
    init(lead: NSView, text: AgentFoldText) {
        self.lead = lead
        self.text = text
        super.init(frame: .zero)
        addSubview(lead)
        addSubview(text)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
}
