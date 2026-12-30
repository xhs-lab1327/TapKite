// AICardViewHeader.swift — 排版积木（卡片内容一项一项往下排）、标题那行、一排按钮
import Cocoa

// MARK: - 排版积木（卡片内容一项一项往下排）

class AICItem: AICFlipped {
    /// 和上一项的间距
    var gap: CGFloat = 0
    /// 按宽度 w 排好子视图，返回自己的高度
    func measure(_ w: CGFloat) -> CGFloat { 0 }
}

/// 从左往右排，放不下折行；返回总高度
func aicFlow(_ views: [NSView], widths: [CGFloat], heights: [CGFloat], in w: CGFloat, x0: CGFloat = 0,
                         gap: CGFloat = 6, lineGap: CGFloat = 6) -> CGFloat {
    guard !views.isEmpty else { return 0 }
    var x = x0, y: CGFloat = 0, lineH: CGFloat = 0
    for (i, v) in views.enumerated() {
        let vw = min(widths[i], w - x0), vh = heights[i]
        if x > x0 && x + vw > w { x = x0; y += lineH + lineGap; lineH = 0 }
        lineH = max(lineH, vh)
        v.frame = NSRect(x: x, y: y, width: vw, height: vh)
        x += vw + gap
    }
    // 同一行里高度不同的（「换成」那几个字）竖直居中
    var lineTop: CGFloat = -1, members: [NSView] = []
    func settle() {
        let h = members.map(\.frame.height).max() ?? 0
        for m in members { m.frame.origin.y = AIC.px(lineTop + (h - m.frame.height) / 2) }
    }
    for v in views {
        if v.frame.minY > lineTop + 0.5 || lineTop < 0 {
            if !members.isEmpty { settle() }
            members = []
            lineTop = v.frame.minY
        }
        members.append(v)
    }
    settle()
    return y + lineH
}

/// 标题那行：图标（或确认卡的琥珀点）+ 标题 + 小标签 + 右边灰字 + 收起箭头
final class AICHeaderItem: AICItem {
    static let rowHeight: CGFloat = 20
    private let lead: NSView?
    private let leadSide: CGFloat
    private let title: AICText
    private let badges: [AICBadge]
    private let note: AICText
    private let chevron: AICImage?
    /// 决策卡右上角的小「忽略」（只剩一张、照常展开时；不拍板，直接关掉）
    private let ignoreTap: AICTap?
    private let ignoreText: AICText?
    private var ignoreIsIcon = false
    /// 「说一下」：给这张卡写一句标注（哪里不对、想怎么改）——在卡片下面打开标注输入框，和长按卡片是同一件事，只是看得见
    private let commentTap: AICTap?
    var onToggle: (() -> Void)?
    /// 标题右边那个小按钮的样子：决策卡「忽略」、结果卡 ×（关掉）、忽略了 / 关掉了的点开后「放回去」
    enum IgnoreLook { case ignore, close, restore }

    /// chevron：nil = 不画；true = 朝上（展开着）；false = 朝下（收起了）；ignore：有 = 右边一个小「忽略」
    /// titleLines：1 = 收成一行的卡（标题、灰字都只占一行，展开了看全）；大于 1 = 展开着的，放不下就折行，不限行数
    /// cancelled：点了「不用了」的那张——琥珀点换成灰点、不发光，标题变淡、划掉，图标变淡
    init(icon: String?, dot: Bool, title: String, strong: Bool, badges: [AICBadge], note: String?, chevron: Bool?, titleLines: Int = 3,
         ignore: (() -> Void)? = nil, ignoreLook: IgnoreLook = .ignore, comment: (() -> Void)? = nil, cancelled: Bool = false) {
        if let comment {
            let t = AICTap(label: "对「\(title)」说一下")
            t.layer?.cornerRadius = 10
            t.hoverColor = NSColor(white: 1, alpha: 0.08)
            t.pressColor = NSColor(white: 1, alpha: 0.14)
            t.toolTip = "在这张卡下面写一句标注：哪里不对、想怎么改（长按卡片也一样）；下次发话时一起带上"
            t.setAccessibilityHelp("在这张卡下面打开标注输入框")
            t.onPress = comment
            let i = AICImage(symbol: "text.bubble", size: 11, weight: .medium, color: AIC.t3)
            i.frame = NSRect(x: 4, y: 3, width: 14, height: 14)
            t.addSubview(i)
            commentTap = t
        } else {
            commentTap = nil
        }
        if let ignore {
            let word = ignoreLook == .close ? "关掉" : ignoreLook == .restore ? "放回去" : "忽略"
            let t = AICTap(label: word + "「\(title)」")
            t.layer?.cornerRadius = 10
            t.hoverColor = NSColor(white: 1, alpha: 0.08)
            t.pressColor = NSColor(white: 1, alpha: 0.14)
            switch ignoreLook {
            case .ignore: t.toolTip = "不拍板，这张关掉（进「用过的」，Agent 下一轮会知道）"
            case .close: t.toolTip = "关掉这张（收进「用过的」，点开能放回来；Agent 下一轮会知道）"
            case .restore: t.toolTip = "放回卡片栏"
            }
            t.setAccessibilityHelp(t.toolTip)
            t.onPress = ignore
            // 关掉是一个 ×（和旁边的「说一下」图标、箭头一个样子）；忽略 / 放回去是字
            let l = AICText(ignoreLook == .close ? NSAttributedString() : AIC.text(word, AIC.font(11.5), ignoreLook == .restore ? AIC.t2 : AIC.t3))
            t.addSubview(l)
            if ignoreLook == .close {
                let x = AICImage(symbol: "xmark", size: 10, weight: .semibold, color: AIC.t3)
                x.frame = NSRect(x: 4, y: 3, width: 14, height: 14)
                t.addSubview(x)
                ignoreIsIcon = true
            }
            ignoreTap = t
            ignoreText = l
        } else {
            ignoreTap = nil
            ignoreText = nil
        }
        if dot {
            let d = AICFlipped(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
            d.wantsLayer = true
            d.layer?.backgroundColor = (cancelled ? AIC.t3 : AIC.amber).cgColor
            d.layer?.cornerRadius = 4
            d.layer?.shadowColor = AIC.amber.cgColor
            d.layer?.shadowOpacity = cancelled ? 0 : 1
            d.layer?.shadowRadius = 5
            d.layer?.shadowOffset = .zero
            lead = d
            leadSide = 8
        } else if let icon {
            lead = AICIconView(icon: icon, side: 16, boxed: false)
            if cancelled { lead?.alphaValue = AICRowsItem.settledAlpha }
            leadSide = 16
        } else {
            lead = nil
            leadSide = 0
        }
        let wrapTitle = titleLines > 1
        let strike = cancelled ? AIC.t3 : nil
        self.title = AICText(strong ? AIC.text(title, AIC.font(13.5, .semibold), cancelled ? AIC.t3 : AIC.t1, wrap: wrapTitle, lineHeight: 1.35, strike: strike)
                                    : AIC.text(title, AIC.font(12, .semibold), cancelled ? AIC.t3 : AIC.head, wrap: wrapTitle, lineHeight: 1.4, kern: 0.24, strike: strike),
                             wraps: wrapTitle)
        self.badges = badges
        self.note = AICText(AIC.text(note ?? "", AIC.font(11.5), AIC.t3, wrap: wrapTitle, lineHeight: 1.35), wraps: wrapTitle)
        self.chevron = chevron.map { AICImage(symbol: $0 ? "chevron.up" : "chevron.down", size: 10, weight: .semibold, color: AIC.t3) }
        super.init(frame: .zero)
        if let lead { addSubview(lead) }
        addSubview(self.title)
        badges.forEach(addSubview)
        addSubview(self.note)
        if let c = self.chevron { addSubview(c) }
        if let t = ignoreTap { addSubview(t) }
        if let t = commentTap { addSubview(t) }
        if let chevron {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel((chevron ? "收起「" : "展开「") + title + "」")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 收起箭头（开合时转半圈用）
    var chevronView: NSView? { chevron }

    override func accessibilityPerformPress() -> Bool {
        guard let onToggle else { return false }
        onToggle()
        return true
    }

    override func measure(_ w: CGFloat) -> CGFloat {
        let H = Self.rowHeight
        var x: CGFloat = 0
        if let lead {
            lead.frame = NSRect(x: 0, y: (H - leadSide) / 2, width: leadSide, height: leadSide)
            x = leadSide + 8
        }
        // 箭头 18 宽，右边超出 4（稿里 margin-right:-4px）
        var right = chevron == nil ? w : w - 14 - 4
        chevron?.frame = NSRect(x: w - 14, y: 1, width: 18, height: 18)
        if let t = ignoreTap, let l = ignoreText {
            let ls = l.naturalSize
            let tw = ignoreIsIcon ? 22 : ceil(ls.width) + 16
            t.frame = NSRect(x: right - tw + (chevron == nil ? 6 : 0), y: (H - 20) / 2, width: tw, height: 20)
            l.frame = NSRect(x: 8, y: AIC.px((20 - ls.height) / 2), width: ceil(ls.width), height: ls.height)
            right = t.frame.minX - 4
        }
        if let t = commentTap {
            t.frame = NSRect(x: right - 22 + (chevron == nil && ignoreTap == nil ? 4 : 0), y: (H - 20) / 2, width: 22, height: 20)
            right = t.frame.minX - 4
        }
        let bw = badges.reduce(CGFloat(0)) { $0 + $1.preferredWidth + 8 }
        let noteW = note.text.length == 0 ? 0 : note.naturalWidth
        // 右边的灰字最多占三成（标题能折行，不用再把灰字挤成几个字）
        let titleMax = max(40, right - x - bw - (noteW > 0 ? min(noteW, max(64, (right - x) * 0.3)) + 8 : 0))
        let ts = title.size(titleMax)
        // 标题折行时：图标、小标签、灰字、箭头都和第一行对齐，下面几行往下长
        let ty = AIC.px((H - title.firstLineHeight) / 2)
        title.frame = NSRect(x: x, y: ty, width: ts.width, height: ts.height)
        var total = max(H, ceil(ty + ts.height + ty))
        x += ts.width
        for b in badges {
            x += 8
            b.frame = NSRect(x: x, y: (H - b.height) / 2, width: b.preferredWidth, height: b.height)
            x += b.preferredWidth
        }
        let nx = x + 8, nw = right - nx
        note.isHidden = noteW == 0 || nw < 24
        if !note.isHidden {
            let ns = note.size(nw)
            let ny = AIC.px((H - note.firstLineHeight) / 2)
            note.frame = NSRect(x: right - ns.width, y: ny, width: ns.width, height: ns.height)
            total = max(total, ceil(ny + ns.height + ny))
        }
        return total
    }
}

/// 一排按钮（放不下折行）
final class AICButtonsItem: AICItem {
    let buttons: [AICButton]
    init(_ buttons: [AICButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        buttons.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
    override func measure(_ w: CGFloat) -> CGFloat {
        aicFlow(buttons, widths: buttons.map(\.preferredWidth), heights: buttons.map { $0.height(w) }, in: w)
    }
}
