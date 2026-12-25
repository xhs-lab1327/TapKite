// AICardViews.swift — AI 卡片的原生视图：玻璃块容器、8 种卡片、收成一行、「用过的」一节
//
// 设计稿：审阅页 v3.5（卡片栏 380pt 宽，两列时里面那列 340pt；浅色模式也用黑块）。这里只画「一块」和它的交互回调，
// 卡片栏、摞、两列、窗口都在外壳里做。所有 API 在主线程调用；坐标一律翻转（左上角原点）。
//
// 对外 API
// - AIGlassBlock：所有黑块共用的容器（卡片栏和中间一列都用）
//     contentView            放内容的地方（翻转坐标），已按 insets 缩进；默认上下 13、左右 16
//     amber / dimmed         确认卡：琥珀描边 + 光晕（变成 true 时呼吸两下）/ 内容变淡
//     feather                以前是黑色往四周羽化的距离；现在黑色铺满整块（coreAlpha），不再影响画面
//     castsShadow            块下面的阴影（画在 bounds 外约 20pt，宿主窗口要留边）；放进自己画阴影的透明窗口（hasShadow）后自动不画，
//                            块外面的像素保持完全透明好让点击穿透（drawsDropShadow / drawsGlow：实际画没画，测试用）
//     measureContent         给内容宽度、返回内容高度；fittingHeight(forWidth:) 用它（没设就用 contentView.fittingSize）
//     flash(_:)              亮一下（更新了 / 长按引用时）
//     radius                 圆角（默认 22；36pt 的圆钮 18、48pt 的输入胶囊 24）
//     fade                   滚动区边缘虚化（块自己坐标里还看得见的范围 + 两头渐隐的长度）：毛玻璃用 maskImage、其余用渐变遮罩，
//                            不给滚动容器加遮罩（遮罩加在祖先图层上，里面的毛玻璃不一定跟着变）
//     snapshotImage()        飞进「用过的」时用的静态图（离屏画不出毛玻璃：换成深色底；画布卡拍之前盖上画布自己的截图）
// - AICardView: AIGlassBlock —— 画一张 AICard + AICardState（9 种：8 种 + 视图卡）
//     视图卡：正文是积木（AIViewBlocksView）或画布（AICanvasView，自己开始自检；看不见时停掉网页进程、显示截图）。同一张卡重画时
//            正文这一项不换（画布不重跑）；新版画布在 state.canvasPassed 里（外壳在离屏查过）→ 不再自检、载完淡过去，否则走自检；
//            state.canvasLimited（一次回复多出来的画布）只显示 alt；只读（用过的点开看）且没查过的也只显示 alt。
//            标题那行的灰字在自检时换成「画好了，先自己看一眼」/「有问题，在改…」；画布想做没声明的事 → 下面一行「已拦住…」3 秒。
//            onCanvas(.needsFix / .act / .blocked / .retry / .enlarge / .shown / .failed / .interact)；canvasView、tearDown()（停掉画布）
//     init(width:)、width     宽度（380 / 340）；高度看 fittingSize / intrinsicContentSize（外壳自己设 frame）
//     update(card:state:)    重画；卡片、状态、模式都没变时直接返回，可以频繁调用
//     performLongPress(atWindowPoint:)  全屏层转来的长按：不再等 0.48 秒，直接按长按处理（按在按钮、选项上返回 false）
//     mode                   .full 整张 / .collapsed 只留标题那行（箭头朝下）/ .readOnly 用过的卡点开看（按钮变灰、不能点）
//     previousRound / unseen 状态里没有的两个标记：note 前加「上一轮 · 」/ 左上角蓝点（外壳按 state.isUnseen 设；只换点不重画，
//                            点一下卡片上的按钮就算看过，按下时重画会把这次点击弄丢；滚动区边缘虚化时点跟着变淡）
//     state.pendingCard / pendingDrop  顶上一条「有更新：… · 换上」/「这张撤回了：… · 收起」（点了回调 onApplyPending）
//     state.recheck          你按了旧版本的按钮、外壳先换上了新版：「改了啥」摊开，第一行请你再按一次
//     headerAccessory        标题那行上面再加的一行（摞起来时外壳放「摞着 i / n」那行，高 headerAccessoryHeight，下面空 11）
//     slideContentIn(direction:)  摞里翻页：内容（不含 headerAccessory）带方向滑进来、淡入
//     riseContentIn()        一摞要你拍板的：下一张从下面升上来；bounce(key:) 按下的按钮弹一下（拍了板，0.3 秒后翻走）
//     state.retryNote        交回 Agent 的没回报 / 没成功、等着自动重试：按钮照样转圈，下面一行小字（「满房了 · 2 秒后自动重试」）
//     state.retried          自动重试了 N 次还不行：失败那行写「· 自动重试了 N 次」，下面「改一下」（回调 onFix）
//     state.missing          「打开」的文件不在了的按钮：写「找不到了」、变灰、不能按
//     state.links            TapKite 自己办的按钮（tapkite://）办过的结果（AICardLinks）：清单里的一行 —— 办成的按钮从右边拿掉，标题下面一行
//                            「✓ 不再提醒 · 撤销」，了结了的那一行图标 / 标题 / 小字变淡、标题划掉，别的按钮（接着办）照常；
//                            没办成按钮照旧，行里琥珀一行原因。卡片底部的按钮：写「✓ 已停用」、不能再按，能撤销的旁边「撤销」，
//                            没办成下面琥珀框。「撤销」也走 onAction（key 是原来那个按钮的，action.tapkite == .undoLink）
//     sessionless / canHandOff  只凭对话记录画、没接着会话（AICardSet）：要交回 Agent 的按钮没人接时变灰、底下「到对话里继续」
//     state.history          以前的几版（Agent 同 id 更新过）：右下角那行变成「‹ 第 3 / 3 版 · 更新于 14:32 ›」，‹ 翻回去看旧版——
//                            只读（按钮变灰、不能点），顶上一条「在看第 2 / 3 版 · 回到最新」；翻版本是卡片自己的事，不报给外壳（只报 onHeightChange）
//     collapsible            标题那行右边画不画收起箭头（默认画；readOnly 不画）
//     回调（只报告，不改 state；外壳改完 state 再 update）：
//       onAction(key, action)    按了按钮；key 同模型："a<i>" / "o<i>:<j>" / "r<i>:<j>"
//       onSelectOption(i)        点了选项标题那行：传新的 selected（再点已展开的那个 = -1，都收起）
//       onReopen                 选项卡拍过板后点「换一个」
//       onNoneHint               选项卡最后一行「都不合适？…」
//       onToggleCollapse         点了标题那行（收起 ↔ 展开；收起时点哪都算）
//       onTone(i)                草稿卡换成第 i 种语气（「换个语气」列表是卡片自己开合的）
//       onLongPress              按住 ≥0.48s、没挪动 >8pt（按钮、选项那行、小标签上除外）；这次点击被吞掉
//       onHeightChange           卡片自己改了高度（语气列表、「改了啥」展开收起）：外壳重新排
//       onTouch                  点了这张（任何地方，按钮 / 选项 / 小标签也算；点标题那行收起展开、摞起那行不算）：外壳记成看过
//       onHover(inside)          指针进出这张（hovering 是现在在不在上面）：外壳据此判断「在操作」
//       onApplyPending           点了顶上那条「换上」/「收起」
//       onFix                    点了「改一下」（自动重试了 3 次还不行时）
//       onPointerMove            指针在这张上挪动（最多 0.2 秒一次）：停着不动的指针不算在操作
// - AICardSetView —— 一组卡竖着排，只拿 AICardSet（凭一份对话记录的卡片和状态）来画、把点击交出去：tapkite:// 走 AICardSet.press，
//     要交回 Agent 的走 AICardSet.handOff（agentExit，这一轮没人接），打开 / 复制交 onLocal；activity：顶上一行「正在办：…」
// - AIUsedItem / AIUsedRowView / AIUsedSectionView: AIGlassBlock —— 卡片栏底下「用过的 · N」
//     AIUsedItem(card:state:)    从卡片和状态取标题、那一行字（usedLine → 按过的按钮的 done）、撤回原因、已过时
//     AIUsedSectionView.update(items:)、openID（正点开看原卡的那行，箭头朝上）、onOpen(id)（点一行看原卡，外壳用 .readOnly 打开）
//     rowRect(for:)（飞进来的落点）、flashRow(_:)（那一行绿一下）
//
// 视觉规格照审阅页 CSS（.blk / .ic / .ich / .btn / .ev / .evd / .mt2 / .bar2 / .draft / .opt / .cfr / .df / .obj / .ddl / .ddr / .lvt / .nwd），1px = 1pt。
// 按钮、选项行、小标签都是自己画的 NSView：mouseDown / mouseUp 自己处理（随航触摸转过来的也是鼠标事件），
// accessibilityPerformPress 走同一个回调。不用 NSGestureRecognizer（要加的话 allowedTouchTypes 只能是 [.direct]）。
import Cocoa
import QuartzCore

// MARK: - 颜色、字体、文字

fileprivate enum AIC {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor { DSCard.rgb(hex, a) }
    // 颜色都从设计系统的 DSCard 取（稿里的 t1 / t2 / t3；t2、t3 比稿里略亮：浅色背景上灰字也要看得清）
    static let t1 = DSCard.t1
    static let t2 = DSCard.t2
    static let t3 = DSCard.t3
    static let head = DSCard.head          // 标题那行的字
    static let hair = DSCard.hair
    static let green = DSCard.ok
    static let amber = DSCard.accent
    static let amberText = DSCard.accentText
    static let red = DSCard.danger
    static let redBar = DSCard.dangerBar
    static let blue = DSCard.info
    static let blueText = DSCard.infoText
    static let ink = DSCard.ink
    static let calRed = rgb(0xf2473d)
    static let rainbow: [NSColor] = [0xA85CF5, 0x3D87FF, 0x3FB0FF, 0x8A6CFF, 0xF57BD8, 0xFF5468, 0xFFA24D, 0xF57BD8].map { rgb($0) }

    /// 卡片里的按钮：32 高、16 圆角（稿里 .ic .btn）
    static let buttonHeight: CGFloat = 32

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSCard.font(size, weight) }
    static func digits(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { DSCard.digits(size, weight) }

    /// wrap = 换行（否则单行、尾部省略）；lineHeight = 多行的行高倍数（稿里的 line-height，换成行间距）
    static func text(_ s: String, _ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil,
                     kern: CGFloat = 0, strike: NSColor? = nil) -> NSAttributedString {
        // 单行的字里带换行会画成好几行、撑出框：压成一行
        let one = wrap || !s.contains(where: \.isNewline) ? s
            : s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return NSAttributedString(string: one, attributes: attrs(font, color, wrap: wrap, lineHeight: lineHeight, kern: kern, strike: strike))
    }

    static func attrs(_ font: NSFont, _ color: NSColor, wrap: Bool = false, lineHeight: CGFloat? = nil,
                      kern: CGFloat = 0, strike: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
        if wrap, let lh = lineHeight {
            p.lineSpacing = max(0, font.pointSize * lh - (font.ascender - font.descender + font.leading))
        }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if kern != 0 { a[.kern] = kern }
        if let strike {
            a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            a[.strikethroughColor] = strike
        }
        return a
    }

    static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    /// 对齐到半点（2x 屏上就是整像素），字不发虚
    static func px(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
}

/// bundle id → 应用图标（缓存）；不是装着的应用返回 nil，交给 SF Symbol
fileprivate enum AICIcons {
    static var apps: [String: NSImage] = [:]
    static var missing: Set<String> = []

    static func app(_ id: String) -> NSImage? {
        if let i = apps[id] { return i }
        guard id.contains("."), !missing.contains(id),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { missing.insert(id); return nil }
        let img = NSWorkspace.shared.icon(forFile: url.path)
        apps[id] = img
        return img
    }
}

// MARK: - 动效节奏（审阅页 #motion「一套节奏用到底」）

/// 卡片、中间一列、卡片栏、右上角胶囊架共用的几档时长和曲线（这几个文件里的动效都从这里取，不各写各的数）：
/// - 按压：按下 80ms 缩到 93%（整行宽的 98%），松开 320ms 弹簧弹回 —— 能点的都这样
/// - 小切换 200–340ms ease-out：图标互换、文字滚动、换语气、颜色、渐隐
/// - 块出现 440ms 弹簧，依次错开 45ms；高度 / 位置变化 340ms ease-out；收拢 200ms ease-in，从下往上错开 26ms
/// - 形变 / 飞行 480–760ms 弹簧、轻微过冲：卡片 ↔ 胶囊、飞到右上角、旧问题掉进历史
/// - 状态循环：流光 3.2 秒一圈，琥珀 1.5 秒一呼一吸
/// - 减弱动态效果：位移、缩放、飞行换成 150ms 淡入淡出，流光停住（静止的彩虹描边），琥珀常亮。
///   reduceMotion 每次现读；会一直转的（流光、琥珀）听 changed 通知马上换（系统设置变了、测试里改 override 都发）
enum AIMotion {
    static let pressDown: CFTimeInterval = 0.08
    static let pressUp: CFTimeInterval = 0.32
    static let pressScale: CGFloat = 0.93
    /// 整行宽的（选项那行、历史行、问题胶囊）只缩到 98%
    static let pressScaleWide: CGFloat = 0.98
    /// 小切换：快的（渐隐、颜色）/ 一般（文字滚动、图标互换）/ 慢的（问题换一句）
    static let switchFast: CFTimeInterval = 0.2
    static let switchNormal: CFTimeInterval = 0.26
    static let switchSlow: CFTimeInterval = 0.34
    static let appear: CFTimeInterval = 0.44
    static let stagger: CFTimeInterval = 0.045
    static let resize: CFTimeInterval = 0.34
    static let collapse: CFTimeInterval = 0.2
    static let collapseStagger: CFTimeInterval = 0.026
    /// 形变 / 飞行：短的（原地变形、胶囊长成卡）/ 一般 / 沿弧线飞远的
    static let morph: CFTimeInterval = 0.48
    static let flight: CFTimeInterval = 0.56
    static let flightLong: CFTimeInterval = 0.76
    static let shimmerPeriod: CFTimeInterval = 3.2
    static let amberBreath: CFTimeInterval = 1.5
    static let reducedFade: CFTimeInterval = 0.15

    /// 要加动画的那个视图的图层：卡片里的小视图是跟着上层「隐式」有图层的，刚放进窗口（换卡、摞里翻页）时图层还没建，
    /// 动画加不上去、整个动效悄悄没了 —— 这里没有就先让它自己带图层
    static func layer(_ v: NSView) -> CALayer? {
        if v.layer == nil { v.wantsLayer = true }
        return v.layer
    }
    /// 亮一下（更新了、引用了）的光圈淡掉 / 一行绿一下
    static let flash: CFTimeInterval = 1.5
    static let flashRow: CFTimeInterval = 1.1

    // 曲线（照稿里的 EZ）
    static var easeOut: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1) }
    static var easeIn: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.55, 0, 0.75, 0.2) }
    static var easeInOut: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1) }
    /// 弹簧（贝塞尔近似，轻微过冲）：NSAnimationContext / CABasicAnimation 用
    static var spring: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.34, 1.32, 0.44, 1) }
    /// 软一点的弹簧（胶囊架里挪位置）
    static var soft: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.3, 1.12, 0.4, 1) }

    /// 真的弹簧（阻尼 22、刚度 260，稿里「原生怎么做顺」），时长截到 duration（这时已经停稳）
    static func springAnimation(_ keyPath: String, duration: CFTimeInterval) -> CASpringAnimation {
        let a = CASpringAnimation(keyPath: keyPath)
        a.damping = 22
        a.stiffness = 260
        a.mass = 1
        a.duration = min(duration, a.settlingDuration)
        return a
    }

    /// 测试里强制（nil = 跟系统）；改了会发 changed
    static var reduceMotionOverride: Bool? {
        didSet { if reduceMotionOverride != oldValue { NotificationCenter.default.post(name: changed, object: nil) } }
    }
    static var reduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// 「减弱动态效果」变了（在 NotificationCenter.default 上发；第一次 observe 时开始转发系统的通知）
    static let changed = Notification.Name("tapkite.aimotion.reduceMotionChanged")
    private static var forwarding: NSObjectProtocol?

    /// 听「减弱动态效果」的变化（主线程回调）；返回的令牌交给 NotificationCenter.default.removeObserver
    static func observe(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        if forwarding == nil {
            forwarding = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                                           object: nil, queue: .main) { _ in
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }
        return NotificationCenter.default.addObserver(forName: changed, object: nil, queue: .main) { _ in handler() }
    }

    /// 绕图层中心缩放（视图的图层锚点在左下 / 左上角）
    static func centered(_ s: CGFloat, in layer: CALayer) -> CATransform3D {
        let b = layer.bounds
        let dx = b.width * (0.5 - layer.anchorPoint.x)
        let dy = b.height * (0.5 - layer.anchorPoint.y)
        var t = CATransform3DMakeTranslation(-dx, -dy, 0)
        t = CATransform3DConcat(t, CATransform3DMakeScale(s, s, 1))
        return CATransform3DConcat(t, CATransform3DMakeTranslation(dx, dy, 0))
    }

    /// 按压：按下 80ms 缩小，松开 320ms 弹簧弹回（只加动画、不改图层的 transform；减弱动态效果时不缩）
    static func press(_ layer: CALayer?, down: Bool, scale: CGFloat? = nil) {
        guard let l = layer else { return }
        if reduceMotion { l.removeAnimation(forKey: "press"); return }
        let k = scale ?? (l.bounds.width > 160 ? pressScaleWide : pressScale)
        let small = NSValue(caTransform3D: centered(k, in: l))
        if down {
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            a.toValue = small
            a.duration = pressDown
            a.timingFunction = easeOut
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            l.add(a, forKey: "press")
        } else {
            guard l.animation(forKey: "press") != nil else { return }
            let from = l.presentation()?.transform ?? CATransform3DIdentity
            let a = springAnimation("transform", duration: pressUp)
            a.fromValue = NSValue(caTransform3D: CATransform3DIsIdentity(from) ? centered(k, in: l) : from)
            a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            l.add(a, forKey: "press")
        }
    }
}

// MARK: - 基础视图

fileprivate class AICFlipped: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 只画、不接点击的一层（阴影、亮一下的描边）：盖在内容上面也不能吞掉按钮 / 输入框的点击
fileprivate final class AICPassThrough: AICFlipped {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 自己画的文字：大小好量、不吃点击（点击交给外面的行 / 卡片）
fileprivate final class AICText: AICFlipped {
    var text: NSAttributedString {
        didSet { sizes.removeAll(); natural = nil; needsDisplay = true; setAccessibilityValue(text.string) }
    }
    /// true = 换行；false = 单行尾部省略
    let wraps: Bool
    private var sizes: [CGFloat: CGSize] = [:]
    private var natural: CGSize?

    init(_ text: NSAttributedString = NSAttributedString(), wraps: Bool = false) {
        self.text = text
        self.wraps = wraps
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text.string)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var naturalSize: CGSize {
        if let natural { return natural }
        let r = text.boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let s = CGSize(width: ceil(r.width), height: ceil(r.height))
        natural = s
        return s
    }
    var naturalWidth: CGFloat { naturalSize.width }

    /// 最宽 w 时的大小（单行 = 实际宽度但不超过 w；换行 = 按 w 折行后的高度）
    func size(_ w: CGFloat) -> CGSize {
        let w = max(1, w)
        if !wraps { let n = naturalSize; return CGSize(width: min(n.width, w), height: n.height) }
        if let s = sizes[w] { return s }
        let r = text.boundingRect(with: CGSize(width: w, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading])
        // 不设行数上限：卡片里的字都是要看的，放不下就往下长（卡片栏自己能滚）
        let s = CGSize(width: min(ceil(r.width), w), height: ceil(r.height))
        sizes[w] = s
        return s
    }

    /// 第一行的高度（多行时别的东西和第一行对齐）
    var firstLineHeight: CGFloat {
        guard wraps, text.length > 0 else { return naturalSize.height }
        return ceil(text.attributedSubstring(from: NSRange(location: 0, length: 1))
            .boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// n 行字的高度（和 size(_:) 同一种量法、同样的字体和行距；中文字的行比西文高，按中文量）。
    /// 框只给这么高时，draw 画满 n 行、最后一行尾部省略
    func linesHeight(_ n: Int) -> CGFloat {
        guard text.length > 0, n > 0 else { return 0 }
        let probe = NSAttributedString(string: Array(repeating: "国A", count: n).joined(separator: "\n"), attributes: text.attributes(at: 0, effectiveRange: nil))
        return ceil(probe.boundingRect(with: CGSize(width: 1e5, height: 1e5), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    override func draw(_ dirtyRect: NSRect) {
        text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

fileprivate final class AICImage: NSImageView {
    convenience init(symbol: String, size: CGFloat, weight: NSFont.Weight = .medium, color: NSColor) {
        self.init(frame: .zero)
        image = AIC.symbol(symbol, size, weight)
        imageScaling = .scaleNone
        contentTintColor = color
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 应用图标或 SF Symbol。boxed = 列表行里那种：符号放进一个浅色圆角方块
fileprivate final class AICIconView: AICFlipped {
    private let image = AICImage(frame: .zero)
    private let isApp: Bool
    private let side: CGFloat

    init(icon: String?, side: CGFloat, boxed: Bool, tint: NSColor = AIC.head) {
        self.side = side
        let app = icon.flatMap { AICIcons.app($0) }
        isApp = app != nil
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        addSubview(image)
        if let app {
            image.image = app
            image.imageScaling = .scaleProportionallyUpOrDown
        } else {
            let name = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "app.dashed"
            image.image = AIC.symbol(name, boxed ? side * 0.5 : side * 0.78, .medium)
            image.imageScaling = .scaleNone
            image.contentTintColor = boxed ? AIC.t1 : tint
            if boxed {
                layer?.backgroundColor = NSColor(white: 1, alpha: 0.11).cgColor
                layer?.cornerRadius = side * 0.28
                layer?.cornerCurve = .continuous
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        // macOS 应用图标四周留了约 10% 的透明边：画大一点，看上去和稿里的圆角方块一样大
        image.frame = isApp ? bounds.insetBy(dx: -side * 0.11, dy: -side * 0.11) : bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 转圈：彩虹色的细环（稿里的 .spin）
fileprivate final class AICSpinner: AICFlipped {
    private let ring = CALayer()

    init(side: CGFloat = 13) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        ring.frame = bounds
        let n = AIC.rainbow.count
        let c = CGPoint(x: side / 2, y: side / 2)
        for i in 0..<n {
            let s = CAShapeLayer()
            let p = CGMutablePath()
            p.addArc(center: c, radius: side / 2 - 1, startAngle: .pi * 2 * CGFloat(i) / CGFloat(n),
                     endAngle: .pi * 2 * CGFloat(i + 1) / CGFloat(n) + 0.06, clockwise: false)
            s.path = p
            s.strokeColor = AIC.rainbow[i].cgColor
            s.fillColor = nil
            s.lineWidth = 2
            ring.addSublayer(s)
        }
        layer?.addSublayer(ring)
        spin()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); spin() }

    private func spin() {
        guard ring.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = Double.pi * 2
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        ring.add(a, forKey: "spin")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 能按的一块：按下变色、缩一下（AIMotion.press），在里面松开才算；没设 onPress 时不吃点击（交给卡片，长按照常）
fileprivate class AICTap: AICFlipped {
    var onPress: (() -> Void)?
    var enabled = true { didSet { setAccessibilityEnabled(enabled); updateLook() } }
    var baseColor: NSColor = .clear { didSet { updateLook() } }
    var hoverColor: NSColor? { didSet { updateLook() } }
    var pressColor: NSColor? { didSet { updateLook() } }
    /// 按下缩到多少（nil = 按宽度：小的 93%、整行 98%）；pressScales = false 时不缩（只变色）
    var pressScale: CGFloat?
    var pressScales = true
    private(set) var pressed = false {
        didSet {
            guard pressed != oldValue else { return }
            updateLook()
            if pressScales { AIMotion.press(layer, down: pressed, scale: pressScale) }
        }
    }
    private var hovering = false { didSet { if hovering != oldValue { updateLook() } } }
    private var tracking = false

    init(label: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        if let label {
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(label)
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func updateLook() {
        let c: NSColor
        if pressed { c = pressColor ?? hoverColor ?? baseColor }
        else if hovering && enabled && onPress != nil { c = hoverColor ?? baseColor }
        else { c = baseColor }
        layer?.backgroundColor = c.cgColor
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard onPress != nil else { super.mouseDown(with: event); return }
        // 卡片上的按钮 / 选项 / 小标签自己接按下：也告诉卡片「点了这张」（算看过）
        enclosingCard?.reportTouch()
        guard enabled else { return }
        tracking = true
        pressed = true
    }

    private var enclosingCard: AICardView? {
        var v = superview
        while let cur = v {
            if let c = cur as? AICardView { return c }
            v = cur.superview
        }
        return nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard tracking else { if onPress == nil { super.mouseDragged(with: event) }; return }
        pressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard tracking else { if onPress == nil { super.mouseUp(with: event) }; return }
        tracking = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        guard inside, enabled else { return }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled, let onPress else { return false }
        onPress()
        return true
    }
}

/// 卡片上的按钮：主按钮白底黑字 / 普通灰底 / 只有字；执行中转圈、做完 ✓、失败琥珀「重试」、交出去了在办（蓝的 ↗：「已交给 Agent」）
fileprivate final class AICButton: AICTap {
    enum Look { case primary, normal, tertiary, done, failed, handed }

    let preferredWidth: CGFloat
    private let label: AICText
    private let lead: NSView?
    var dim = false { didSet { alphaValue = dim ? 0.5 : (busy ? 0.9 : 1) } }
    /// 卡片上按钮的 key（"a0" / "o1:0" / "r2:0"）：外壳要它弹一下时按 key 找
    var key: String?
    private let busy: Bool

    /// title = 无障碍标签（按钮本来的名字）；shown = 现在显示的字（执行中 / 做完 / 重试）
    init(title: String, shown: String, symbol: String?, look: Look, busy: Bool) {
        self.busy = busy
        let fg: NSColor
        switch look {
        case .primary: fg = AIC.ink
        case .normal: fg = AIC.t1
        case .tertiary: fg = AIC.t2
        case .done: fg = AIC.green
        case .failed: fg = AIC.amber
        case .handed: fg = AIC.blueText
        }
        let oneLine = shown.split(whereSeparator: \.isNewline).joined(separator: " ")
        label = AICText(AIC.text(oneLine, AIC.font(12.5, .medium), fg, wrap: true, lineHeight: 1.3), wraps: true)
        if busy {
            lead = AICSpinner()
        } else {
            let name = look == .done ? "checkmark" : look == .failed ? "arrow.clockwise" : look == .handed ? "arrow.up.forward" : symbol
            lead = name.map { AICImage(symbol: $0, size: 11.5, weight: look == .done ? .bold : .medium, color: fg) }
        }
        preferredWidth = ceil(13 + (lead == nil ? 0 : 19) + label.naturalWidth + 13)
        super.init(label: title)
        layer?.cornerRadius = AIC.buttonHeight / 2
        if let lead { addSubview(lead) }
        addSubview(label)
        switch look {
        case .primary: baseColor = .white; hoverColor = NSColor(white: 0.9, alpha: 1); pressColor = NSColor(white: 0.78, alpha: 1)
        case .normal: baseColor = NSColor(white: 1, alpha: 0.1); hoverColor = NSColor(white: 1, alpha: 0.16); pressColor = NSColor(white: 1, alpha: 0.22)
        case .tertiary: hoverColor = NSColor(white: 1, alpha: 0.07); pressColor = NSColor(white: 1, alpha: 0.12)
        case .done: baseColor = AIC.green.withAlphaComponent(0.15)
        case .handed: baseColor = AIC.blue.withAlphaComponent(0.15)
        case .failed: baseColor = AIC.amber.withAlphaComponent(0.15); hoverColor = AIC.amber.withAlphaComponent(0.22); pressColor = AIC.amber.withAlphaComponent(0.3)
        }
        if busy { alphaValue = 0.9 }
        if shown != title { setAccessibilityValue(shown) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宽 w 时要多高：字一行放得下就是普通按钮的高度；放不下（比整行还宽）折行，按钮跟着变高
    func height(_ w: CGFloat) -> CGFloat {
        guard w < preferredWidth - 0.5 else { return AIC.buttonHeight }
        return max(AIC.buttonHeight, label.size(w - 13 - (lead == nil ? 0 : 19) - 13).height + 12)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 13
        if let lead {
            lead.frame = NSRect(x: x, y: AIC.px((bounds.height - 13) / 2), width: 13, height: 13)
            x += 19
        }
        let s = label.size(bounds.width - x - 13)
        label.frame = NSRect(x: x, y: AIC.px((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }
}

/// 标题旁的小标签：刚更新（蓝）/ 更正（琥珀）/ 已过时、撤回了（描边灰）/ 推荐（渐变）
fileprivate final class AICBadge: AICTap {
    enum Kind { case update, fix, outline, recommend }
    let preferredWidth: CGFloat
    let height: CGFloat
    private let label: AICText
    private var gradient: CAGradientLayer?

    init(_ text: String, _ kind: Kind) {
        let fg: NSColor
        let font: NSFont
        switch kind {
        case .update: fg = AIC.blueText; font = AIC.font(10.5, .medium)
        case .fix: fg = AIC.ink; font = AIC.font(10.5, .semibold)
        case .outline: fg = AIC.t3; font = AIC.font(10.5, .medium)
        case .recommend: fg = AIC.rgb(0x1a1033); font = AIC.font(10.5, .bold)
        }
        label = AICText(AIC.text(text, font, fg))
        preferredWidth = ceil(label.naturalWidth + 14)
        height = kind == .recommend ? 17 : 18
        super.init(label: nil)
        layer?.cornerRadius = height / 2
        switch kind {
        case .update: baseColor = AIC.blue.withAlphaComponent(0.2); hoverColor = AIC.blue.withAlphaComponent(0.3)
        case .fix: baseColor = AIC.amber
        case .outline:
            layer?.borderWidth = 1
            layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        case .recommend:
            let g = CAGradientLayer()
            g.colors = [AIC.rgb(0xd6c3ff).cgColor, AIC.rgb(0xa9d4ff).cgColor]
            g.startPoint = CGPoint(x: 0, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 0.5)
            g.cornerRadius = height / 2
            layer?.addSublayer(g)
            gradient = g
        }
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(text)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 能点的（「刚更新 · 改了啥」）当按钮报给无障碍
    func makeButton(_ action: @escaping () -> Void) {
        onPress = action
        setAccessibilityRole(.button)
        setAccessibilityLabel(label.text.string)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient?.frame = bounds
        CATransaction.commit()
        let s = label.naturalSize
        label.frame = NSRect(x: AIC.px((bounds.width - s.width) / 2), y: AIC.px((bounds.height - s.height) / 2), width: s.width, height: s.height)
    }
}

// MARK: - 玻璃块

/// 所有黑块的容器：玻璃（macOS 26 起是系统的液态玻璃，之前是毛玻璃）+ 铺满整块的深色（coreAlpha，一直到边、不化开）+ 细描边 + 阴影。
/// 字的底处处一样黑（深色桌面、白色窗口上都一样清楚）；玻璃只在描边那一圈高光和透进来的一点底色里看得出
/// 滚动区边缘虚化：start / end 是块自己坐标里（翻转，顶上是 0）还看得见的范围，往里 topLen / bottomLen 从透明渐变到不透明
struct AIBlockFade: Equatable {
    var start: CGFloat
    var end: CGFloat
    var topLen: CGFloat
    var bottomLen: CGFloat
}

class AIGlassBlock: NSView {
    static let cornerRadius: CGFloat = 22

    /// 放内容的地方（翻转坐标），frame 已按 insets 缩进
    let contentView: NSView = AICFlipped()
    /// 圆角（高度不到 2 倍时按一半画，胶囊 / 圆钮）
    var radius: CGFloat = AIGlassBlock.cornerRadius {
        didSet {
            guard radius != oldValue else { return }
            clip.layer?.cornerRadius = radius
            rim.radius = radius
            if fade == nil { (backdrop as? NSVisualEffectView)?.maskImage = Self.roundedMask(radius: radius) }
            needsLayout = true
        }
    }
    /// 滚动区边缘虚化（nil = 不虚化）
    var fade: AIBlockFade? { didSet { if fade != oldValue { applyFade() } } }
    var insets = NSEdgeInsets(top: 13, left: 16, bottom: 13, right: 16) {
        didSet { needsLayout = true; invalidateIntrinsicContentSize() }
    }
    /// 以前是深色核心边缘化开的距离；现在黑色铺满整块，这个值不再影响画面（各处还在设，留着不动）
    var feather = CGSize(width: 24, height: 18) { didSet { if feather != oldValue { updateCore() } } }
    /// 确认卡：琥珀描边 + 光晕；变成 true 时呼吸两下
    var amber = false {
        didSet {
            guard amber != oldValue else { return }
            rim.amber = amber
            updateGlowPlacement()
            updateShadowLayers()
            if amber { pulseGlow() } else { glow.removeAllAnimations() }
        }
    }
    var dimmed = false { didSet { contentView.alphaValue = dimmed ? 0.45 : 1 } }
    /// 不画自己的玻璃、底色、描边、阴影和光晕，只剩内容：住在别的玻璃块里的时候用（卡片夹的阅读区里那张卡）
    var chromeless = false {
        didSet {
            guard chromeless != oldValue else { return }
            for v in [glassHost, tint, core, rim] as [NSView] { v.isHidden = chromeless }
            updateGlowPlacement()
            updateShadowLayers()
        }
    }
    /// 块下面的阴影（和琥珀光晕一样画在 bounds 外，宿主窗口要留约 20pt 的边）。
    /// 放进「自己画阴影」的透明窗口（!isOpaque && hasShadow，窗口服务器按内容的不透明度算阴影）后自动不画：
    /// 块外面留下半透明的阴影像素会把点击吃掉（完全透明的地方点击才穿透）；琥珀光晕照样画在块里
    var castsShadow = true { didSet { updateShadowLayers() } }
    /// 给内容宽度、返回内容高度
    var measureContent: ((CGFloat) -> CGFloat)?

    private let shadowView = AICPassThrough()
    private let dropShadow = CALayer()
    private let glow = CALayer()
    private let shadowMask = CAShapeLayer()
    private let clip = AICFlipped()
    /// 玻璃：macOS 26 起是系统的液态玻璃（NSGlassEffectView，深色外观），之前是毛玻璃（hudWindow）
    private let backdrop: NSView = AIGlassBlock.makeBackdrop()
    /// 只装着玻璃的一层：边缘虚化的遮罩挂在这里
    private let glassHost = AICPassThrough()
    /// 玻璃上面的几层（底色、深色核心、内容、描边）：边缘虚化时整体加渐变遮罩
    private let body = AICFlipped()
    private let tint = AICFlipped()
    private let core = AICFlipped()
    private let rim = AICRim()
    private let flashView = AICPassThrough()

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)     // 浅色模式也是黑块
        wantsLayer = true
        layer?.masksToBounds = false

        // 阴影 / 光晕：只画在块外面（块里面是半透明玻璃，不能被阴影压暗）
        shadowView.wantsLayer = true
        shadowView.layer?.masksToBounds = false
        shadowMask.fillRule = .evenOdd
        shadowView.layer?.mask = shadowMask
        for l in [dropShadow, glow] {
            l.shadowOffset = .zero
            shadowView.layer?.addSublayer(l)
        }
        dropShadow.shadowColor = NSColor.black.cgColor
        dropShadow.shadowOpacity = 0.55
        dropShadow.shadowRadius = 16
        dropShadow.shadowOffset = CGSize(width: 0, height: 14)   // 翻转坐标：正数朝下
        glow.shadowColor = AIC.amber.cgColor
        glow.shadowOpacity = 0.55
        glow.shadowRadius = 13
        glow.isHidden = true
        addSubview(shadowView)

        clip.wantsLayer = true
        clip.layer?.cornerRadius = Self.cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        addSubview(clip)

        (backdrop as? NSVisualEffectView)?.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        glassHost.wantsLayer = true
        glassHost.addSubview(backdrop)
        clip.addSubview(glassHost)

        body.wantsLayer = true
        clip.addSubview(body)
        tint.wantsLayer = true
        // 液态玻璃不整块压灰（边上那圈要透成透明的玻璃，压了就半透不透）；毛玻璃偏灰，压深一些
        tint.layer?.backgroundColor = NSColor(srgbRed: 26 / 255, green: 26 / 255, blue: 31 / 255, alpha: Self.liquid ? 0 : 0.34).cgColor
        body.addSubview(tint)

        core.wantsLayer = true
        core.layer?.contentsGravity = .resize
        body.addSubview(core)
        updateCore()

        innerGlowView.wantsLayer = true
        innerGlowView.isHidden = true
        innerGlow.fillColor = nil
        innerGlow.strokeColor = AIC.amber.withAlphaComponent(0.9).cgColor
        innerGlow.lineWidth = 3
        innerGlow.shadowColor = AIC.amber.cgColor
        innerGlow.shadowOpacity = 0.75
        innerGlow.shadowRadius = 9
        innerGlow.shadowOffset = .zero
        innerGlowView.layer?.addSublayer(innerGlow)
        body.addSubview(innerGlowView)        // 在内容下面、被圆角裁着：只剩往里的那一半光
        body.addSubview(contentView)
        body.addSubview(rim)
        flashView.wantsLayer = true
        flashView.layer?.masksToBounds = false
        addSubview(flashView)
    }

    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 380, height: 60)) }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宿主窗口自己画阴影：块里不再画（见 castsShadow）
    private(set) var windowDrawsShadow = false

    /// 琥珀光晕画在哪。平时画在块外面一圈；放进「自己画阴影」的透明窗口后改画在块里面贴着边的一圈 ——
    /// 窗口服务器按内容的不透明度算阴影，块外面那圈半透明的琥珀也算内容，它的外沿会多出一道黑边（像卡片外面又套了一圈细线）
    private let innerGlowView = AICPassThrough()
    private let innerGlow = CAShapeLayer()
    private func updateGlowPlacement() {
        glow.isHidden = !amber || windowDrawsShadow || chromeless
        innerGlowView.isHidden = !amber || !windowDrawsShadow || chromeless
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let w = window.map { !$0.isOpaque && $0.hasShadow } ?? false
        if w != windowDrawsShadow { windowDrawsShadow = w; updateGlowPlacement(); updateShadowLayers() }
    }

    /// 块里真的画出来的阴影 / 光晕（测试用）：边缘虚化时都不画
    var drawsDropShadow: Bool { castsShadow && !windowDrawsShadow && fade == nil && !chromeless }
    var drawsGlow: Bool { amber && fade == nil && !chromeless }

    private func updateShadowLayers() {
        dropShadow.isHidden = !(castsShadow && !windowDrawsShadow)
        // 半截露在外面（边缘虚化）的块不画阴影 / 光晕：会画到滚动区外面去
        shadowView.isHidden = chromeless || fade != nil || (dropShadow.isHidden && glow.isHidden)
    }

    /// 宽度 w 时整块的高度
    func fittingHeight(forWidth w: CGFloat) -> CGFloat {
        let inner = max(0, w - insets.left - insets.right)
        let h = measureContent?(inner) ?? contentView.fittingSize.height
        // 量的时候顺手排了子视图：量的宽度和现在不一样，下一轮布局要按真实宽度重排
        if abs(inner - contentView.bounds.width) > 0.5 { needsLayout = true }
        return ceil(insets.top + h + insets.bottom)
    }

    /// 实际画的圆角：不超过短边的一半
    private var drawnRadius: CGFloat { max(0, min(radius, bounds.width / 2, bounds.height / 2)) }

    override func layout() {
        super.layout()
        let b = bounds
        let r = drawnRadius
        shadowView.frame = b
        clip.frame = b
        clip.layer?.cornerRadius = r
        layoutGlass(b)
        if #available(macOS 26.0, *), let g = backdrop as? NSGlassEffectView { g.cornerRadius = r }
        body.frame = b
        tint.frame = b
        core.frame = b
        rim.frame = b
        flashView.frame = b
        innerGlowView.frame = b
        contentView.frame = NSRect(x: insets.left, y: insets.top, width: max(0, b.width - insets.left - insets.right),
                                   height: max(0, b.height - insets.top - insets.bottom))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = CGPath(roundedRect: b, cornerWidth: r, cornerHeight: r, transform: nil)
        dropShadow.frame = b
        // 阴影往里收 12pt（小圆钮收不了那么多）；圆角不能超过短边的一半（CGPath 会断言）
        let sr = b.insetBy(dx: min(12, max(0, b.width / 2 - 2)), dy: min(12, max(0, b.height / 2 - 2)))
        let sc = max(0, min(r - 8, sr.width / 2, sr.height / 2))
        dropShadow.shadowPath = CGPath(roundedRect: sr, cornerWidth: sc, cornerHeight: sc, transform: nil)
        glow.frame = b
        glow.shadowPath = shape
        innerGlow.frame = b
        innerGlow.path = shape
        let m = CGMutablePath()
        m.addRect(b.insetBy(dx: -80, dy: -80))
        m.addPath(shape)
        shadowMask.frame = b
        shadowMask.path = m
        CATransaction.commit()
        if fade != nil { applyFade() }
        updateCore()
        layoutContent()
    }

    // MARK: 玻璃跟着高度动画

    private var glassSize: CGSize = .zero
    /// 玻璃要长高时多留的一截（下次再长一点不用再改玻璃的大小）
    private static let glassHeadroom: CGFloat = 160
    /// 高度动画走到什么时候（之前深色核心按新旧里小的做）
    private var resizeUntil: CFTimeInterval = 0
    private var resizeGen = 0

    /// 液态玻璃一改大小就要重新取样：改的那几帧发亮，也跟不上高度动画（缩的时候直接跳到终点、长的时候落在后面）。
    /// 所以玻璃只长不缩，要长的时候多留一截；多出来的被外面带圆角的裁切挡住，高度动画只动裁切
    private func layoutGlass(_ b: NSRect) {
        let ctx = NSAnimationContext.current
        if ctx.allowsImplicitAnimation, ctx.duration > 0, coreSize.width > 0, coreSize != b.size {
            let now = CACurrentMediaTime()
            resizeUntil = max(resizeUntil, now + ctx.duration)
            resizeGen += 1
            let gen = resizeGen
            DispatchQueue.main.asyncAfter(deadline: .now() + (resizeUntil - now) + 0.03) { [weak self] in
                guard let self, self.resizeGen == gen else { return }
                self.resizeUntil = 0
                self.updateCore()
            }
        }
        guard Self.liquid else {
            glassHost.frame = b         // 毛玻璃跟得上动画，照常跟着走
            backdrop.frame = b
            glassSize = b.size
            return
        }
        guard fade == nil else { setGlass(b.size); return }
        var g = glassSize
        if abs(g.width - b.width) > 0.5 { g = CGSize(width: b.width, height: 0) }
        if g.height < b.height { g.height = b.height + Self.glassHeadroom }
        setGlass(g)
    }

    private func setGlass(_ size: CGSize) {
        let f = NSRect(origin: .zero, size: size)
        guard glassHost.frame != f || backdrop.frame != f else { return }
        // 不跟着外面的动画走：玻璃的大小一次到位（只长不缩时多出来的本来就看不见）
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0
            c.allowsImplicitAnimation = false
            glassHost.frame = f
            backdrop.frame = f
        }
        glassSize = size
    }

    // MARK: 边缘虚化

    private var fadedSize: CGSize = .zero

    private func applyFade() {
        guard let f = fade, bounds.height > 0, bounds.width > 0 else {
            body.layer?.mask = nil
            backdropFade(nil)
            updateShadowLayers()
            fadedSize = .zero
            return
        }
        updateShadowLayers()
        let h = bounds.height
        // 渐变停靠点要单调：两头的渐隐互相挤的时候各让一半
        var s = f.start, e = f.end
        if e < s { e = s }
        var a = s + max(0, f.topLen), z = e - max(0, f.bottomLen)
        if z < a { let mid = (a + z) / 2; a = mid; z = mid }
        s = min(s, a); e = max(e, z)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max(y / h, 0), 1))) }
        let g = (body.layer?.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = bounds
        let clear = NSColor.clear.cgColor, black = NSColor.black.cgColor
        g.colors = [clear, clear, black, black, clear, clear]
        g.locations = [0, u(s), u(a), u(z), u(e), 1]
        // 翻转视图的图层也是翻转的：单位坐标 y = 0 在顶上
        g.startPoint = CGPoint(x: 0.5, y: 0)
        g.endPoint = CGPoint(x: 0.5, y: 1)
        body.layer?.mask = g
        CATransaction.commit()
        backdropFade((s, a, z, e))
        fadedSize = bounds.size
    }

    /// 毛玻璃的遮罩：圆角矩形 × 竖直方向的渐隐（y 从顶上量）
    private static func fadedMask(size: CGSize, radius: CGFloat, start: CGFloat, top: CGFloat, bottom: CGFloat, end: CGFloat) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
            let h = max(1, rect.height)
            func u(_ y: CGFloat) -> CGFloat { min(max(y / h, 0), 1) }
            let colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor) as CFArray
            let locs: [CGFloat] = [0, u(start), u(top), u(bottom), u(end), 1]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
            }
            return true
        }
    }

    // MARK: 静态图

    /// 这一块现在的样子（飞进「用过的」的动画用）：离屏画不出毛玻璃，换成接近的深色底
    func snapshotImage() -> NSImage? {
        let b = bounds
        guard b.width > 0, b.height > 0, let rep = bitmapImageRepForCachingDisplay(in: b) else { return nil }
        let hid = (backdrop.isHidden, shadowView.isHidden, flashView.isHidden)
        // 先藏着等落地的（胶囊架上 alpha 0 的那个）也要拍出样子来：alpha 0 时拍出来是全透明的
        let alpha = alphaValue
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdrop.isHidden = true
        shadowView.isHidden = true
        flashView.isHidden = true
        alphaValue = 1
        cacheDisplay(in: b, to: rep)
        (backdrop.isHidden, shadowView.isHidden, flashView.isHidden) = hid
        alphaValue = alpha
        CATransaction.commit()
        let r = drawnRadius
        return NSImage(size: b.size, flipped: false) { rect in
            NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 35 / 255, alpha: 0.94).setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            // 叠在深色底上（rep.draw(in:) 是整块覆盖，深色底就白画了）
            rep.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            return true
        }
    }

    /// 子类在这里排 contentView 里的东西（contentView.frame 已经设好）
    func layoutContent() {}

    /// 亮一下：描边 + 光晕 1.5 秒淡掉（更新了用蓝色，长按引用用白色）
    func flash(_ color: NSColor = NSColor(white: 1, alpha: 0.95)) {
        guard let host = flashView.layer else { return }
        let f = CALayer()
        f.frame = bounds
        f.cornerRadius = drawnRadius
        f.cornerCurve = .continuous
        f.borderWidth = 1.5
        f.borderColor = color.cgColor
        f.shadowColor = color.cgColor
        f.shadowOpacity = 0.7
        f.shadowRadius = 13
        f.shadowOffset = .zero
        f.opacity = 0
        host.addSublayer(f)
        CATransaction.begin()
        CATransaction.setCompletionBlock { f.removeFromSuperlayer() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = AIMotion.reduceMotion ? 0.4 : AIMotion.flash       // 减弱动态效果：照稿里 400ms
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.6, 1)
        f.add(a, forKey: "flash")
        CATransaction.commit()
    }

    /// 琥珀光呼吸两下（一呼一吸 1.5 秒）；减弱动态效果时常亮不呼吸
    private func pulseGlow() {
        guard !AIMotion.reduceMotion else { return }
        let a = CABasicAnimation(keyPath: "shadowOpacity")
        a.fromValue = 0.55
        a.toValue = 0.85
        a.duration = AIMotion.amberBreath / 2
        a.autoreverses = true
        a.repeatCount = 2
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(a, forKey: "pulse")
        let ia = CABasicAnimation(keyPath: "shadowOpacity")
        ia.fromValue = 0.75
        ia.toValue = 1
        ia.duration = AIMotion.amberBreath / 2
        ia.autoreverses = true
        ia.repeatCount = 2
        ia.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        innerGlow.add(ia, forKey: "pulse")
        let b = CABasicAnimation(keyPath: "shadowRadius")
        b.fromValue = 13
        b.toValue = 17
        b.duration = AIMotion.amberBreath / 2
        b.autoreverses = true
        b.repeatCount = 2
        b.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(b, forKey: "pulseR")
    }

    // MARK: 玻璃和核心

    /// 用不用系统的液态玻璃（macOS 26 起）
    static var liquid: Bool { if #available(macOS 26.0, *) { return true } else { return false } }

    private static func makeBackdrop() -> NSView {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView()
            g.cornerRadius = cornerRadius
            g.style = .regular                                // 磨砂的玻璃：透进来的那一点是糊开的底色，不是后面窗口里一个个清楚的字
            g.appearance = NSAppearance(named: .darkAqua)    // 深色的玻璃：白字压在上面看得清
            g.contentView = NSView()
            return g
        }
        let e = NSVisualEffectView()
        e.material = .hudWindow
        e.blendingMode = .behindWindow
        e.state = .active              // 应用常驻后台，跟随激活状态会变成灰色材质
        return e
    }

    /// 玻璃那层的边缘虚化：毛玻璃用 maskImage；液态玻璃用图层渐变遮罩（nil = 不虚化，只按圆角裁）
    private func backdropFade(_ f: (start: CGFloat, top: CGFloat, bottom: CGFloat, end: CGFloat)?) {
        if let e = backdrop as? NSVisualEffectView {
            e.maskImage = f.map { Self.fadedMask(size: bounds.size, radius: drawnRadius, start: $0.start, top: $0.top, bottom: $0.bottom, end: $0.end) }
                ?? Self.roundedMask(radius: radius)
            return
        }
        // 液态玻璃自己的图层上挂遮罩不起作用（玻璃照样画满）：挂在它外面那层（只装着玻璃）上
        guard let f, let l = glassHost.layer else { glassHost.layer?.mask = nil; return }
        if Self.liquid { setGlass(bounds.size) }    // 渐隐按块的高度算：玻璃不能留多出来的那截
        let h = max(1, bounds.height)
        func u(_ y: CGFloat) -> NSNumber { NSNumber(value: Double(min(max(y / h, 0), 1))) }
        let g = (l.mask as? CAGradientLayer) ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        g.frame = l.bounds
        g.colors = [NSColor.clear, .clear, .black, .black, .clear, .clear].map(\.cgColor)
        g.locations = [0, u(f.start), u(f.top), u(f.bottom), u(f.end), 1]
        let flipped = glassHost.isFlipped
        g.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        g.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        l.mask = g
        CATransaction.commit()
    }

    private var coreKey = ""

    /// 深色核心：圆角矩形（往里缩一点）高斯模糊化开，四角跟着块的圆角走；九宫格拉伸（太小的块按实际大小画）
    private var coreSize: CGSize = .zero

    private func updateCore() {
        var b = bounds
        // 高度动画中按新旧里小的那个做：九宫格的边角两头都放得下（大的边角塞进小的高度会被压扁、发灰）；动画完了再按最终的做
        if CACurrentMediaTime() < resizeUntil, coreSize.width > 2 {
            b.size = CGSize(width: min(b.width, coreSize.width), height: min(b.height, coreSize.height))
        }
        guard b.width > 2, b.height > 2 else { return }
        coreSize = b.size
        let r = max(0, min(radius, b.width / 2, b.height / 2))
        // 整块铺满的深色（不再往边上化开）：以前中间一块黑、外面一圈透明玻璃，字贴着化开的那一段，后面是浅色窗口时
        // 字的底一半黑一半透，黑块在玻璃里又像另套了一个形状（试过矩形、羽化 24 / 12pt，过渡都别扭）。
        // 现在黑一直铺到边，玻璃只剩描边的高光和透进来的一点点底色；blur / edge 留着是给九宫格算边角用的
        let blur: CGFloat = 0, edge: CGFloat = 0
        let reach = r + blur * 1.5 + edge
        let capX = min(ceil(reach), floor(b.width / 2) - 1), capY = min(ceil(reach), floor(b.height / 2) - 1)
        let key = "\(r)|\(blur)|\(edge)|\(capX)|\(capY)"
        guard key != coreKey else { return }
        coreKey = key
        let size = CGSize(width: capX * 2 + 2, height: capY * 2 + 2)
        guard let img = Self.coreImage(size: size, radius: r, edge: edge, blur: blur) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        core.layer?.contents = img
        core.layer?.contentsScale = 2
        core.layer?.contentsCenter = CGRect(x: capX / size.width, y: capY / size.height, width: 2 / size.width, height: 2 / size.height)
        CATransaction.commit()
    }

    /// 黑块有多实：0.92 = 基本全黑，后面再亮也只透出一点点（白窗口上是深灰，不发白），字的底处处一样
    static let coreAlpha: CGFloat = 0.92

    // 深色核心：rgba(17,17,19,coreAlpha) 的圆角矩形；blur > 0 时再高斯模糊（现在不用）
    private static var coreCache: [String: CGImage] = [:]
    private static func coreImage(size: CGSize, radius: CGFloat, edge: CGFloat, blur: CGFloat) -> CGImage? {
        let key = "\(size.width)x\(size.height)|\(radius)|\(edge)|\(blur)"
        if let c = coreCache[key] { return c }
        let scale: CGFloat = 2
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: edge, dy: edge)
        let cr = max(0, min(radius - edge, rect.width / 2, rect.height / 2))
        ctx.setFillColor(CGColor(srgbRed: 17 / 255, green: 17 / 255, blue: 19 / 255, alpha: coreAlpha))
        if rect.width > 0, rect.height > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: cr, cornerHeight: cr, transform: nil))
            ctx.fillPath()
        }
        guard let sharp = ctx.makeImage() else { return nil }
        if blur <= 0 {
            if coreCache.count > 400 { coreCache.removeAll() }
            coreCache[key] = sharp
            return sharp
        }
        let ci = CIImage(cgImage: sharp)
        let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale / 2)).cropped(to: ci.extent)
        let img = coreContext.createCGImage(blurred, from: ci.extent)
        if coreCache.count > 400 { coreCache.removeAll() }
        coreCache[key] = img
        return img
    }
    private static let coreContext = CIContext(options: [.useSoftwareRenderer: false])

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// 描边 + 顶部 1px 高光（稿里 inset 0 1px 0 rgba(255,255,255,.17)）；琥珀时描边换成 1.5px 琥珀
fileprivate final class AICRim: AICFlipped {
    var amber = false { didSet { needsDisplay = true } }
    var radius = AIGlassBlock.cornerRadius { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = max(0, min(radius, bounds.width / 2, bounds.height / 2))
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).addClip()
        let hl = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        hl.append(NSBezierPath(roundedRect: bounds.offsetBy(dx: 0, dy: 1), xRadius: r, yRadius: r))
        hl.windingRule = .evenOdd
        NSColor(white: 1, alpha: 0.17).setFill()
        hl.fill()
        NSGraphicsContext.restoreGraphicsState()

        let bw: CGFloat = amber ? 1.5 : 1
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: bw / 2, dy: bw / 2), xRadius: r - bw / 2, yRadius: r - bw / 2)
        p.lineWidth = bw
        (amber ? AIC.amber : NSColor(white: 1, alpha: 0.12)).setStroke()
        p.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - 排版积木（卡片内容一项一项往下排）

fileprivate class AICItem: AICFlipped {
    /// 和上一项的间距
    var gap: CGFloat = 0
    /// 按宽度 w 排好子视图，返回自己的高度
    func measure(_ w: CGFloat) -> CGFloat { 0 }
}

/// 从左往右排，放不下折行；返回总高度
fileprivate func aicFlow(_ views: [NSView], widths: [CGFloat], heights: [CGFloat], in w: CGFloat, x0: CGFloat = 0,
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
fileprivate final class AICHeaderItem: AICItem {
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
fileprivate final class AICButtonsItem: AICItem {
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

/// 白色日期方块：红色月份条 + 日 + 星期
fileprivate final class AICDateTile: AICFlipped {
    private let face = AICFlipped()
    private let bar = AICFlipped()
    private let month: AICText
    private let day: AICText
    private let week: AICText

    init(_ e: AICardEvent) {
        month = AICText(AIC.text(e.month ?? "", AIC.font(10, .bold), .white))
        day = AICText(AIC.text(e.day ?? "", AIC.font(25, .semibold), AIC.ink, kern: -0.5))
        week = AICText(AIC.text(e.weekday ?? "", AIC.font(9.5), AIC.rgb(0x8a8a8e)))
        super.init(frame: NSRect(x: 0, y: 0, width: 54, height: 58))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.45
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        layer?.shadowPath = CGPath(roundedRect: CGRect(x: 4, y: 6, width: 46, height: 50), cornerWidth: 12, cornerHeight: 12, transform: nil)
        face.wantsLayer = true
        face.layer?.backgroundColor = NSColor.white.cgColor
        face.layer?.cornerRadius = 13
        face.layer?.cornerCurve = .continuous
        face.layer?.masksToBounds = true
        bar.wantsLayer = true
        bar.layer?.backgroundColor = AIC.calRed.cgColor
        addSubview(face)
        face.addSubview(bar)
        bar.addSubview(month)
        face.addSubview(day)
        face.addSubview(week)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue([e.month, e.day, e.weekday].compactMap { $0 }.joined(separator: " "))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func layout() {
        super.layout()
        face.frame = bounds
        bar.frame = NSRect(x: 0, y: 0, width: 54, height: 16)
        func center(_ t: AICText, _ top: CGFloat, _ lineH: CGFloat) {
            let s = t.naturalSize
            t.frame = NSRect(x: AIC.px((54 - s.width) / 2), y: AIC.px(top + (lineH - s.height) / 2), width: s.width, height: s.height)
        }
        center(month, 0, 16)
        center(day, 16, 27)
        center(week, 43, 12)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 日期方块 + 标题 + 时间地点
fileprivate final class AICEventItem: AICItem {
    private let tile: AICDateTile
    private let title: AICText
    private let sub: AICText

    init(_ e: AICardEvent) {
        tile = AICDateTile(e)
        title = AICText(AIC.text(e.title, AIC.font(16, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, kern: -0.16), wraps: true)
        let s = [e.time, e.place].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        sub = AICText(AIC.text(s, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.42), wraps: true)
        super.init(frame: .zero)
        addSubview(tile)
        addSubview(title)
        addSubview(sub)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tw = max(40, w - 68)
        let ts = title.size(tw)
        let ss = sub.text.length == 0 ? .zero : sub.size(tw)
        let gap: CGFloat = ss.height > 0 ? 3 : 0
        let textH = ts.height + gap + ss.height
        let H = max(58, textH)
        tile.frame = NSRect(x: 0, y: AIC.px((H - 58) / 2), width: 54, height: 58)
        let y0 = AIC.px((H - textH) / 2)
        title.frame = NSRect(x: 68, y: y0, width: tw, height: ts.height)
        sub.frame = NSRect(x: 68, y: y0 + ts.height + gap, width: tw, height: ss.height)
        return H
    }
}

/// 状态行：绿色 ✓（做好了）或琥珀点（要留意）+ 一句话
fileprivate final class AICStatusItem: AICItem {
    private let mark: NSView
    private let label: AICText

    init(_ text: String, warn: Bool) {
        if warn {
            let d = AICFlipped(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
            d.wantsLayer = true
            d.layer?.backgroundColor = AIC.amber.cgColor
            d.layer?.cornerRadius = 3.5
            d.layer?.shadowColor = AIC.amber.cgColor
            d.layer?.shadowOpacity = 1
            d.layer?.shadowRadius = 4
            d.layer?.shadowOffset = .zero
            mark = d
        } else {
            mark = AICImage(symbol: "checkmark", size: 10.5, weight: .semibold, color: AIC.green)
        }
        label = AICText(AIC.text(text, AIC.font(12), warn ? AIC.amber : AIC.green, wrap: true, lineHeight: 1.45), wraps: true)
        super.init(frame: .zero)
        addSubview(mark)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.size(w - 19)
        label.frame = NSRect(x: 19, y: 0, width: w - 19, height: s.height)
        let firstLine: CGFloat = min(s.height, 16)
        if mark is AICImage {
            mark.frame = NSRect(x: 0, y: AIC.px((firstLine - 13) / 2), width: 13, height: 13)
        } else {
            mark.frame = NSRect(x: 3, y: AIC.px((firstLine - 7) / 2), width: 7, height: 7)
        }
        return s.height
    }
}

/// 清单 / 对象卡的一行要怎么画（卡片按状态算好，见 AICardView.rowLook）
fileprivate struct AICRowLook {
    var row: AICardRow
    var buttons: [AICButton]
    /// 了结了（点了「不用了」这类）：图标、标题、小字变淡，标题划掉
    var settled = false
    /// 标题下面的几行小字：TapKite 自己办成了的结果（✓ 不再提醒 · 撤销）、没办成的原因
    var notes: [AICRowNote] = []
}

/// 清单一行里的一行小字（审阅页的状态行缩在行里）：TapKite 自己办的按钮办成了 —— 绿 ✓ + 结果，能撤销的后面跟一个小「撤销」
/// （和标题那行的「忽略」「放回去」一个样子：只有字，悬停浅底）；没办成 —— 琥珀点 + 原因。不跟着这一行变淡：了结了的行里它最清楚
fileprivate final class AICRowNote: AICFlipped {
    enum Kind { case done, failed }
    private let mark: NSView
    private let label: AICText
    private let undoTap: AICTap?
    private let undoText: AICText?

    init(_ text: String, kind: Kind, undo: (() -> Void)? = nil, undoBusy: Bool = false) {
        if kind == .failed {
            let d = AICFlipped(frame: NSRect(x: 0, y: 0, width: 6, height: 6))
            d.wantsLayer = true
            d.layer?.backgroundColor = AIC.amber.cgColor
            d.layer?.cornerRadius = 3
            mark = d
        } else {
            mark = AICImage(symbol: "checkmark", size: 10, weight: .semibold, color: AIC.green)
        }
        label = AICText(AIC.text(text, AIC.font(12), kind == .failed ? AIC.amberText : AIC.green, wrap: true, lineHeight: 1.4), wraps: true)
        if let undo {
            let t = AICTap(label: "撤销")
            t.layer?.cornerRadius = 10
            t.hoverColor = NSColor(white: 1, alpha: 0.08)
            t.pressColor = NSColor(white: 1, alpha: 0.14)
            t.onPress = undo
            t.enabled = !undoBusy
            t.toolTip = "撤销这一下"
            let l = AICText(AIC.text(undoBusy ? "撤销中…" : "撤销", AIC.font(11.5), AIC.t2))
            t.addSubview(l)
            undoTap = t
            undoText = l
        } else {
            undoTap = nil
            undoText = nil
        }
        super.init(frame: .zero)
        addSubview(mark)
        addSubview(label)
        if let undoTap { addSubview(undoTap) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 宽 w 时排好、返回高度（「撤销」跟在第一行字后面）
    func measure(_ w: CGFloat) -> CGFloat {
        let tx: CGFloat = 16
        let uw = undoText.map { ceil($0.naturalWidth) + 14 } ?? 0
        let ls = label.size(max(20, w - tx - (uw > 0 ? uw + 4 : 0)))
        label.frame = NSRect(x: tx, y: 0, width: ls.width, height: ls.height)
        let first = min(ls.height, label.firstLineHeight + 3)
        if mark is AICImage {
            mark.frame = NSRect(x: 0, y: AIC.px((first - 12) / 2), width: 12, height: 12)
        } else {
            mark.frame = NSRect(x: 3, y: AIC.px((first - 6) / 2), width: 6, height: 6)
        }
        if let t = undoTap, let l = undoText {
            let s = l.naturalSize
            t.frame = NSRect(x: label.frame.maxX + 4, y: AIC.px((first - 20) / 2), width: uw, height: 20)
            l.frame = NSRect(x: 7, y: AIC.px((20 - s.height) / 2), width: ceil(s.width), height: s.height)
        }
        return max(ls.height, undoTap == nil ? 0 : 18)
    }
}

/// 对象 / 清单：每行图标 + 粗标题 + 灰字 + 右边的行内按钮，行之间细线；TapKite 自己办成的写在标题下面，了结了的那一行变淡、标题划掉。
/// 灰字超过 foldOver 行时先露 foldTo 行（尾部省略），下面一个「展开全文」，点了全露出来、变成「收起」（展开着哪几行卡片自己记着）
fileprivate final class AICRowsItem: AICItem {
    private struct Row {
        let icon: AICIconView; let title: AICText; let sub: AICText?; let buttons: [AICButton]; let notes: [AICRowNote]; let line: NSView?
        /// 灰字下面的「展开全文 / 收起」（有灰字的行都备着，放得下就藏起来）
        let fold: AICTap?; let foldLabel: AICText?; let open: Bool
    }
    private var rows: [Row] = []
    /// 了结了的行：图标、标题、小字的透明度（和「已过时」那几项一样淡）
    static let settledAlpha: CGFloat = 0.42
    /// 灰字超过 4 行才折，折起来露 3 行（只多一行的不折：折了反而要多点一下）
    static let foldOver = 4, foldTo = 3
    private static let foldH: CGFloat = 20

    /// 第 i 行的灰字是不是折着（测试用：nil = 这一行不用折）
    func folded(_ i: Int) -> Bool? {
        guard rows.indices.contains(i), let f = rows[i].fold, !f.isHidden else { return nil }
        return !rows[i].open
    }

    /// open：展开着的那几行；onFold：点了第几行的「展开全文 / 收起」
    init(_ data: [AICRowLook], open: Set<Int> = [], onFold: ((Int) -> Void)? = nil) {
        super.init(frame: .zero)
        for (i, d) in data.enumerated() {
            let r = d.row
            let line: NSView? = i == 0 ? nil : {
                let v = AICFlipped()
                v.wantsLayer = true
                v.layer?.backgroundColor = AIC.hair.cgColor
                return v
            }()
            let title = AIC.text(r.title, AIC.font(13.5, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, strike: d.settled ? AIC.t1 : nil)
            let sub = r.sub.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.38), wraps: true) }
            let isOpen = open.contains(i)
            var fold: AICTap?, foldLabel: AICText?
            if sub != nil {
                let t = AICTap(label: isOpen ? "收起" : "展开全文")
                t.layer?.cornerRadius = 10
                t.hoverColor = NSColor(white: 1, alpha: 0.06)
                t.pressColor = NSColor(white: 1, alpha: 0.12)
                t.onPress = onFold.map { f in { f(i) } }
                t.isHidden = true
                let s = NSMutableAttributedString(attributedString: AIC.text(isOpen ? "收起" : "展开全文", AIC.font(11.5, .medium), AIC.t2))
                s.append(AIC.text(isOpen ? "  ⌃" : "  ⌄", AIC.font(11.5, .medium), AIC.t3))
                let l = AICText(s)
                t.addSubview(l)
                fold = t
                foldLabel = l
            }
            let row = Row(icon: AICIconView(icon: r.icon, side: 32, boxed: true), title: AICText(title, wraps: true), sub: sub,
                          buttons: d.buttons, notes: d.notes, line: line, fold: fold, foldLabel: foldLabel, open: isOpen)
            if let line { addSubview(line) }
            addSubview(row.icon)
            addSubview(row.title)
            if let s = row.sub { addSubview(s) }
            if let f = row.fold { addSubview(f) }
            d.buttons.forEach(addSubview)
            d.notes.forEach(addSubview)
            if d.settled {
                for v in [row.icon, row.title, row.sub].compactMap({ $0 as NSView? }) { v.alphaValue = Self.settledAlpha }
                row.title.setAccessibilityValue(r.title + "（已了结）")
            }
            rows.append(row)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for r in rows {
            if let line = r.line { line.frame = NSRect(x: 0, y: y, width: w, height: 1); y += 1 }
            var bx = w
            for b in r.buttons.reversed() { bx -= min(b.preferredWidth, w * 0.5); bx -= 6 }
            let tx: CGFloat = 45
            // 按钮把字挤得太窄（剩不到 130pt，而字本来比这宽），或者小字在按钮旁边被挤成三行以上、用整行的宽度能少折几行：
            // 按钮挪到字下面单独一行，字用整行的宽度
            let inlineW = bx + 6 - 11 - tx
            let wantW = max(r.title.naturalWidth, r.sub?.naturalWidth ?? 0)
            var cramped = false
            if let s = r.sub, inlineW >= 130 {
                let one = s.naturalSize.height, squeezed = s.size(inlineW).height
                cramped = squeezed > one * 2.5 && s.size(w - tx).height < squeezed
            }
            let stacked = !r.buttons.isEmpty && wantW > inlineW && (inlineW < 130 || cramped)
            let tw = max(40, r.buttons.isEmpty || stacked ? w - tx : inlineW)
            let ts = r.title.size(tw)
            var ss = r.sub?.size(tw) ?? .zero
            // 灰字太长：折到 foldTo 行，下面「展开全文」；展开着的全露、下面「收起」
            let long = r.sub.map { ss.height > $0.linesHeight(Self.foldOver) + 1 } ?? false
            if long, !r.open, let s = r.sub { ss.height = min(ss.height, s.linesHeight(Self.foldTo)) }
            r.fold?.isHidden = !long
            let foldH = long ? Self.foldH : 0
            let btnH = r.buttons.map { $0.height(min($0.preferredWidth, w * 0.5)) }.max() ?? 0
            // 结果 / 原因那几行在标题、小字下面：已经低过右边的按钮（按钮和标题那行对齐）就用整行的宽度，不在按钮旁边挤成两行
            let baseH = ts.height + (r.sub == nil ? 0 : 2 + ss.height) + foldH
            let nw = stacked || r.buttons.isEmpty || baseH + 4 >= btnH - 7 ? w - tx : tw
            let noteHs = r.notes.map { $0.measure(nw) }
            let textH = baseH + noteHs.reduce(0) { $0 + 4 + $1 }
            // 标题、小字下面接着办成的结果 / 没办成的原因
            func placeText(_ ty: CGFloat) {
                r.title.frame = NSRect(x: tx, y: ty, width: ts.width, height: ts.height)
                var ny = ty + ts.height
                if let s = r.sub { s.frame = NSRect(x: tx, y: ny + 2, width: ss.width, height: ss.height); ny += 2 + ss.height }
                if long, let f = r.fold, let l = r.foldLabel {
                    // 字左边和灰字对齐，点的区域往左右各多出一点
                    let ls = l.naturalSize
                    f.frame = NSRect(x: tx - 6, y: ny + 1, width: ceil(ls.width) + 12, height: Self.foldH - 1)
                    l.frame = NSRect(x: 6, y: AIC.px((Self.foldH - 1 - ls.height) / 2), width: ceil(ls.width), height: ls.height)
                    ny += foldH
                }
                for (n, h) in zip(r.notes, noteHs) {
                    n.frame = NSRect(x: tx, y: ny + 4, width: nw, height: h)
                    ny += 4 + h
                }
            }
            if stacked {
                let top = y + 7
                r.icon.frame = NSRect(x: 1, y: top + (textH < 32 ? AIC.px((max(34, textH) - 32) / 2) : 1), width: 32, height: 32)
                placeText(top + AIC.px((max(34, textH) - textH) / 2))
                let by = top + max(34, textH) + 8
                let fh = aicFlow(r.buttons, widths: r.buttons.map(\.preferredWidth), heights: r.buttons.map { $0.height(w - tx) }, in: w - tx)
                for b in r.buttons { b.frame.origin.x += tx; b.frame.origin.y += by }
                y = by + fh + 9
                continue
            }
            let rowH = max(34, textH, btnH) + 14
            // 字有好几行时图标靠上（和头两行对齐），不悬在中间
            r.icon.frame = NSRect(x: 1, y: y + (textH > 40 ? 8 : AIC.px((rowH - 32) / 2)), width: 32, height: 32)
            placeText(y + AIC.px((rowH - textH) / 2))
            var x = w
            for b in r.buttons.reversed() {
                let bw = min(b.preferredWidth, w * 0.5)
                x -= bw
                let bh = b.height(bw)
                // 标题下面多了结果那几行时，按钮和标题那行对齐，不悬在整行中间
                let by = r.notes.isEmpty ? y + AIC.px((rowH - bh) / 2) : r.title.frame.minY + AIC.px((min(ts.height, 40) - bh) / 2)
                b.frame = NSRect(x: x, y: max(y + 7, by), width: bw, height: bh)
                x -= 6
            }
            y += rowH
        }
        return y
    }
}

/// 数字：大数字 + 单位 + 红色变化 + 小字 + 条形（有基准的画成基准 + 红色超出部分）
fileprivate final class AICMetricItem: AICItem {
    private let big: AICText
    private let bigFont = AIC.digits(34, .semibold)
    private let delta: NSView?
    private let deltaLabel: AICText?
    private let sub: AICText?
    private let bars: [AICBarRow]

    init(_ c: AICard) {
        let s = NSMutableAttributedString(string: c.big ?? "", attributes: [.font: bigFont, .foregroundColor: AIC.t1, .kern: -0.68])
        if let u = c.unit, !u.isEmpty {
            if s.length > 0 { s.addAttribute(.kern, value: 3, range: NSRange(location: s.length - 1, length: 1)) }
            s.append(NSAttributedString(string: u, attributes: [.font: AIC.font(15, .semibold), .foregroundColor: AIC.t1]))
        }
        big = AICText(s)
        if let d = c.delta, !d.isEmpty {
            let v = AICFlipped()
            v.wantsLayer = true
            v.layer?.backgroundColor = AIC.rgb(0xff5a46, 0.15).cgColor
            v.layer?.cornerRadius = 6
            let l = AICText(AIC.text(d, AIC.font(12, .semibold), AIC.red))
            v.addSubview(l)
            delta = v
            deltaLabel = l
        } else {
            delta = nil
            deltaLabel = nil
        }
        sub = c.sub.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.45), wraps: true) }
        let maxV = c.bars.map(\.value).max() ?? 1
        bars = c.bars.map { AICBarRow($0, maxValue: maxV) }
        super.init(frame: .zero)
        addSubview(big)
        if let delta { addSubview(delta) }
        if let sub { addSubview(sub) }
        bars.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let bs = big.size(w)
        big.frame = NSRect(x: 0, y: 0, width: bs.width, height: bs.height)
        let baseline = ceil(bigFont.ascender)
        var deltaBelow: CGFloat = 0
        if let delta, let deltaLabel {
            let ls = deltaLabel.size(w - 12)
            let dw = ls.width + 12
            // 和大数字基线对齐（稿里 align-items: baseline）；数字太长、旁边放不下就挪到数字下面一行
            let pillBaseline = (20 - ls.height) / 2 + AIC.font(12, .semibold).ascender
            if bs.width + 9 + dw <= w {
                delta.frame = NSRect(x: bs.width + 9, y: AIC.px(baseline - pillBaseline), width: dw, height: 20)
            } else {
                delta.frame = NSRect(x: 0, y: bs.height - 3, width: dw, height: 20)
                deltaBelow = 22
            }
            deltaLabel.frame = NSRect(x: 6, y: AIC.px((20 - ls.height) / 2), width: ls.width, height: ls.height)
        }
        // 稿里大数字 line-height 1.05：自然行高下面多出来的那点收回来
        var y = bs.height - 5 + deltaBelow
        if let sub {
            let ss = sub.size(w)
            sub.frame = NSRect(x: 0, y: y + 2, width: w, height: ss.height)
            y += 2 + ss.height
        }
        if !bars.isEmpty {
            y += 13
            // 名字、数字两列按最长的那个留（稿里固定 62 / 46，长一点的名字就只剩省略号），条至少留三成
            let lw = min(max(62, ceil(bars.map(\.labelNatural).max() ?? 0)), floor(w * 0.4))
            let vw = min(max(46, ceil(bars.map(\.valueNatural).max() ?? 0)), floor(w * 0.3))
            for (i, b) in bars.enumerated() {
                b.labelW = lw
                b.valueW = vw
                if i > 0 { y += 8 }
                let bh = b.rowHeight(labelWidth: lw)
                b.frame = NSRect(x: 0, y: y, width: w, height: bh)
                b.needsLayout = true
                y += bh
            }
        }
        return y
    }
}

fileprivate final class AICBarRow: AICFlipped {
    private let label: AICText
    private let value: AICText
    private let track = AICFlipped()
    private let fill = AICFlipped()
    private let over = AICFlipped()
    private let bar: AICardBar
    private let maxValue: Double
    /// 左边名字、右边数字那两列的宽度（一张卡里几行取一样的：按最长的那个算，见 AICMetricItem）
    var labelW: CGFloat = 62 { didSet { needsLayout = true } }
    var valueW: CGFloat = 46 { didSet { needsLayout = true } }
    var labelNatural: CGFloat { label.naturalWidth }
    var valueNatural: CGFloat { value.naturalWidth }
    /// 名字那列宽 w 时这一行要多高（名字放不下折行）
    func rowHeight(labelWidth w: CGFloat) -> CGFloat { max(20, label.size(w).height + 2) }

    init(_ b: AICardBar, maxValue: Double) {
        bar = b
        self.maxValue = maxValue
        label = AICText(AIC.text(b.label, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.25), wraps: true)
        let shown = b.display ?? Self.format(b.value)
        let isOver = (b.base.map { b.value > $0 }) ?? false
        value = AICText(AIC.text(shown, AIC.digits(12, .semibold), isOver ? AIC.red : AIC.t1))
        super.init(frame: .zero)
        track.wantsLayer = true
        track.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        track.layer?.cornerRadius = 4
        track.layer?.masksToBounds = true
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        fill.layer?.cornerRadius = 4
        over.wantsLayer = true
        over.layer?.backgroundColor = AIC.redBar.cgColor
        over.layer?.cornerRadius = 4
        over.layer?.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        over.layer?.shadowColor = AIC.redBar.cgColor
        over.layer?.shadowOpacity = 0.6
        over.layer?.shadowRadius = 4
        over.layer?.shadowOffset = .zero
        track.addSubview(fill)
        track.addSubview(over)
        addSubview(label)
        addSubview(track)
        addSubview(value)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue("\(b.label) \(shown)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    static func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        let ls = label.size(labelW)
        label.frame = NSRect(x: 0, y: AIC.px((h - ls.height) / 2), width: ls.width, height: ls.height)
        let vs = value.size(valueW)
        value.frame = NSRect(x: w - vs.width, y: AIC.px((h - vs.height) / 2), width: vs.width, height: vs.height)
        let tx: CGFloat = labelW + 9, tw = max(10, w - labelW - valueW - 18)
        track.frame = NSRect(x: tx, y: AIC.px((h - 8) / 2), width: tw, height: 8)
        if let base = bar.base, base > 0 {
            // 基准占 1/1.3，超出部分按比例接在后面
            let k = 1.3
            let baseW = tw / CGFloat(k)
            if bar.value >= base {
                let ow = min(tw - baseW, tw * CGFloat((bar.value / base - 1) / k))
                fill.frame = NSRect(x: 0, y: 0, width: baseW, height: 8)
                over.frame = NSRect(x: baseW, y: 0, width: max(0, ow), height: 8)
                over.isHidden = ow <= 0
            } else {
                fill.frame = NSRect(x: 0, y: 0, width: baseW * CGFloat(bar.value / base), height: 8)
                over.isHidden = true
            }
        } else {
            fill.frame = NSRect(x: 0, y: 0, width: tw * CGFloat(maxValue > 0 ? bar.value / maxValue : 0), height: 8)
            over.isHidden = true
        }
    }
}

/// 有底色的一段字：草稿框、确认卡正文、改动、「改了啥」
// MARK: 卡片里的图片

/// 图片的读取和缓存（只在主线程用）。本机文件、data: 内联的马上读（后台线程解码、缩到 1400px 以内）；
/// http(s) 的不自动下载（卡片是 Agent 写的，自动去取一个网址等于替它往外发请求），用户点了才取
enum AICImageStore {
    enum Entry { case loading, ready(CGImage), failed(String), remote }
    private static var entries: [String: Entry] = [:]
    private static var waiters: [String: [() -> Void]] = [:]
    static let maxBytes = 40 << 20

    static func isRemote(_ src: String) -> Bool { let l = src.lowercased(); return l.hasPrefix("http://") || l.hasPrefix("https://") }
    /// 本机文件的地址（~ 展开、file:// 去掉）；不是文件就 nil
    static func fileURL(_ src: String) -> URL? {
        if isRemote(src) || src.lowercased().hasPrefix("data:") { return nil }
        if src.lowercased().hasPrefix("file://") { return URL(string: src) }
        return URL(fileURLWithPath: (src as NSString).expandingTildeInPath)
    }

    private static func key(_ src: String) -> String {
        guard let u = fileURL(src) else { return src }
        // 同一个路径的文件重新生成了（Agent 又画了一版图表）：按修改时间算新的
        let m = (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return u.path + "|\(m)"
    }

    /// 现在的状态；还在读的话读完回调一次（then 在主线程）
    static func get(_ src: String, then: @escaping () -> Void) -> Entry {
        let k = key(src)
        if let e = entries[k] {
            if case .loading = e { waiters[k, default: []].append(then) }
            return e
        }
        if isRemote(src) { entries[k] = .remote; return .remote }
        start(src, key: k, then: then)
        return .loading
    }

    /// 网上的图：用户点了才下载
    static func loadRemote(_ src: String, then: @escaping () -> Void) {
        let k = key(src)
        if case .remote? = entries[k] { start(src, key: k, then: then) }
    }

    private static func start(_ src: String, key k: String, then: @escaping () -> Void) {
        if entries.count > 60 { entries = entries.filter { if case .loading = $0.value { return true } else { return false } } }
        entries[k] = .loading
        waiters[k, default: []].append(then)
        func finish(_ e: Entry) {
            DispatchQueue.main.async {
                entries[k] = e
                let w = waiters.removeValue(forKey: k) ?? []
                w.forEach { $0() }
            }
        }
        func decode(_ data: Data) {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 1400]
            guard let s = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary), img.width > 0, img.height > 0 else { finish(.failed("不是能显示的图片")); return }
            finish(.ready(img))
        }
        if isRemote(src) {
            guard let u = URL(string: src) else { finish(.failed("网址不对")); return }
            var req = URLRequest(url: u, timeoutInterval: 20)
            req.setValue("image/*", forHTTPHeaderField: "Accept")
            URLSession.shared.dataTask(with: req) { data, _, err in
                guard let data, err == nil else { finish(.failed("没下载下来")); return }
                guard data.count <= maxBytes else { finish(.failed("图片太大")); return }
                decode(data)
            }.resume()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if src.lowercased().hasPrefix("data:") {
                guard let comma = src.firstIndex(of: ","), src[..<comma].lowercased().contains("base64"),
                      let data = Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters) else { finish(.failed("内联的图片读不出来")); return }
                decode(data)
                return
            }
            guard let u = fileURL(src), FileManager.default.fileExists(atPath: u.path) else { finish(.failed("找不到文件")); return }
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            guard size <= maxBytes else { finish(.failed("图片太大")); return }
            guard let data = try? Data(contentsOf: u) else { finish(.failed("读不了这个文件")); return }
            decode(data)
        }
    }
}

/// 卡片里的图：一张 = 整行宽、按比例定高（最高 240）；几张 = 两列小图（裁满）。点一下用系统的看图工具打开；
/// 网上的图先是一行「点一下加载」。读完高度会变：onLoaded 让卡片重排
fileprivate final class AICImagesItem: AICItem {
    private let images: [AICardImage]
    private var cells: [AICTap] = []
    private var pictures: [CALayer] = []
    private var labels: [AICText] = []
    private var caption: AICText?
    private var states: [AICImageStore.Entry] = []

    init(_ images: [AICardImage], onLoaded: @escaping () -> Void) {
        self.images = images
        super.init(frame: .zero)
        let single = images.count == 1
        for im in images {
            let name = (im.src.lowercased().hasPrefix("data:") ? "图片" : (im.src as NSString).lastPathComponent)
            let t = AICTap(label: im.caption ?? name)
            t.layer?.cornerRadius = 10
            t.layer?.masksToBounds = true
            t.baseColor = NSColor(white: 0, alpha: 0.28)
            t.pressScales = false
            t.toolTip = im.caption ?? name
            let pic = CALayer()
            pic.contentsGravity = single ? .resizeAspect : .resizeAspectFill
            pic.masksToBounds = true
            t.layer?.addSublayer(pic)
            let l = AICText(NSAttributedString())
            t.addSubview(l)
            let st = AICImageStore.get(im.src, then: onLoaded)
            let src = im.src
            t.onPress = {
                switch AICImageStore.get(src, then: {}) {
                case .remote: AICImageStore.loadRemote(src, then: onLoaded); onLoaded()
                case .ready:
                    if let u = AICImageStore.fileURL(src) ?? (AICImageStore.isRemote(src) ? URL(string: src) : nil) { NSWorkspace.shared.open(u) }
                default: break
                }
            }
            switch st {
            case .ready(let img): pic.contents = img
            case .loading: l.text = AIC.text("加载中…", AIC.font(11.5), AIC.t3)
            case .remote: l.text = AIC.text("网上的图片 · 点一下加载", AIC.font(11.5), AIC.t2)
            case .failed(let why): l.text = AIC.text("图片没显示出来：\(why) · \(name)", AIC.font(11.5), AIC.amberText)
            }
            states.append(st)
            cells.append(t); pictures.append(pic); labels.append(l)
            addSubview(t)
        }
        if single, let c = images[0].caption, !c.isEmpty {
            let l = AICText(AIC.text(c, AIC.font(11.5), AIC.t3, wrap: true, lineHeight: 1.4), wraps: true)
            caption = l
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private func place(_ i: Int, _ f: NSRect) {
        cells[i].frame = f
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictures[i].frame = NSRect(origin: .zero, size: f.size)
        CATransaction.commit()
        let ls = labels[i].naturalSize
        let lw = min(ceil(ls.width), f.width - 16)
        labels[i].frame = NSRect(x: AIC.px((f.width - lw) / 2), y: AIC.px((f.height - ls.height) / 2), width: lw, height: ceil(ls.height))
    }

    override func measure(_ w: CGFloat) -> CGFloat {
        if images.count == 1 {
            var h: CGFloat
            switch states[0] {
            case .ready(let img): h = min(240, max(48, AIC.px(w * CGFloat(img.height) / CGFloat(img.width))))
            case .loading: h = 96
            default: h = 34
            }
            place(0, NSRect(x: 0, y: 0, width: w, height: h))
            if let c = caption {
                let ch = ceil(c.size(w).height)
                c.frame = NSRect(x: 0, y: h + 5, width: w, height: ch)
                h += 5 + ch
            }
            return h
        }
        let gap: CGFloat = 6
        let cw = AIC.px((w - gap) / 2), ch = AIC.px(cw * 0.72)
        for i in images.indices {
            place(i, NSRect(x: CGFloat(i % 2) * (cw + gap), y: CGFloat(i / 2) * (ch + gap), width: cw, height: ch))
        }
        let rows = CGFloat((images.count + 1) / 2)
        return rows * ch + (rows - 1) * gap
    }
}

fileprivate final class AICBoxItem: AICItem {
    enum Style { case draft, dark, update, fail }
    private let label: AICText
    private let pad: NSEdgeInsets
    private let icon: AICImage?

    init(_ text: NSAttributedString, style: Style) {
        label = AICText(text, wraps: true)
        switch style {
        case .draft: pad = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        case .dark: pad = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        case .update: pad = NSEdgeInsets(top: 6, left: 9, bottom: 6, right: 9)
        case .fail: pad = NSEdgeInsets(top: 8, left: 32, bottom: 8, right: 12)
        }
        icon = style == .fail ? AICImage(symbol: "exclamationmark.triangle.fill", size: 11, weight: .medium, color: AIC.amber) : nil
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        switch style {
        case .draft:
            layer?.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = AIC.hair.cgColor
            layer?.cornerRadius = 14
        case .dark:
            layer?.backgroundColor = NSColor(white: 0, alpha: 0.28).cgColor
            layer?.cornerRadius = 12
        case .update:
            layer?.backgroundColor = AIC.blue.withAlphaComponent(0.08).cgColor
            layer?.cornerRadius = 10
        case .fail:
            layer?.backgroundColor = AIC.amber.withAlphaComponent(0.08).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = AIC.amber.withAlphaComponent(0.28).cgColor
            layer?.cornerRadius = 12
        }
        addSubview(label)
        if let icon { addSubview(icon) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tw = max(20, w - pad.left - pad.right)
        let s = label.size(tw)
        label.frame = NSRect(x: pad.left, y: pad.top, width: tw, height: s.height)
        icon?.frame = NSRect(x: 12, y: pad.top + 1, width: 14, height: 14)
        return ceil(pad.top + s.height + pad.bottom)
    }
}

/// 一排小胶囊（草稿卡：换个语气 / 换成 …）
fileprivate final class AICChipsItem: AICItem {
    private let views: [NSView]
    private let sizes: [CGSize]

    init(leading: String?, chips: [AICTap]) {
        var v: [NSView] = [], s: [CGSize] = []
        if let leading {
            let l = AICText(AIC.text(leading, AIC.font(12), AIC.t3))
            v.append(l)
            s.append(CGSize(width: l.naturalWidth + 2, height: l.naturalSize.height))
        }
        for c in chips {
            v.append(c)
            s.append(c.frame.size)
        }
        views = v
        sizes = s
        super.init(frame: .zero)
        v.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        aicFlow(views, widths: sizes.map(\.width), heights: sizes.map(\.height), in: w)
    }

    /// 描边小胶囊；frame.size 就是它要的大小
    static func chip(_ text: String?, symbol: String? = nil, strong: Bool, label: String) -> AICTap {
        let t = AICTap(label: label)
        let fg = strong ? AIC.t1 : AIC.t2
        var w: CGFloat = 0
        if let text {
            let l = AICText(AIC.text(text, AIC.font(12), fg))
            let s = l.naturalSize
            l.frame = NSRect(x: 10, y: AIC.px((24 - s.height) / 2), width: s.width, height: s.height)
            t.addSubview(l)
            w = s.width + 20
        } else if let symbol {
            let i = AICImage(symbol: symbol, size: 9, weight: .semibold, color: fg)
            i.frame = NSRect(x: 7, y: 6, width: 12, height: 12)
            t.addSubview(i)
            w = 26
        }
        t.frame = NSRect(x: 0, y: 0, width: ceil(w), height: 24)
        t.layer?.cornerRadius = 12
        t.layer?.borderWidth = 1
        t.layer?.borderColor = NSColor(white: 1, alpha: strong ? 0.24 : 0.15).cgColor
        t.hoverColor = NSColor(white: 1, alpha: 0.06)
        t.pressColor = NSColor(white: 1, alpha: 0.12)
        return t
    }
}

/// 选项卡的一个选项：编号圆 + 标题 + 小字 + 推荐 + 箭头；展开后预览 + 按钮。picked = 拍过板的那一个（绿 ✓）
fileprivate final class AICOptionItem: AICItem {
    private let head: AICTap
    private let num = AICFlipped()
    private let numLabel: NSView
    private let title: AICText
    private let sub: AICText?
    private let recTag: AICBadge?
    private let chevron: AICImage?
    private let preview: AICPreviewBox?
    private let buttons: [AICButton]
    /// 第几个选项、展开着没有（开合动效按这个认新旧）
    let index: Int
    let open: Bool
    /// 箭头（开合时转半圈）
    var chevronView: NSView? { chevron }
    /// 展开时新出来的：预览、按钮（淡入）
    var openParts: [NSView] { (preview.map { [$0] } ?? []) + buttons }

    init(index: Int, option o: AICardOption, open: Bool, picked: String?, buttons: [AICButton], onTap: (() -> Void)?) {
        self.index = index
        self.open = open && picked == nil
        head = AICTap(label: picked == nil ? o.title : nil)
        if picked != nil {
            numLabel = AICImage(symbol: "checkmark", size: 10.5, weight: .bold, color: AIC.green)
        } else {
            numLabel = AICText(AIC.text("\(index + 1)", AIC.font(12, .semibold), open ? AIC.ink : AIC.t1))
        }
        title = AICText(AIC.text(o.title, AIC.font(14, .semibold), AIC.t1, wrap: true, lineHeight: 1.3, kern: -0.07), wraps: true)
        let subText = picked ?? o.sub
        // 小字：收起、展开都全写出来（截掉了就没法比较几个选项）
        sub = subText.flatMap { $0.isEmpty ? nil : AICText(AIC.text($0, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.38),
                                                           wraps: true) }
        recTag = o.recommended && picked == nil ? AICBadge("推荐", .recommend) : nil
        chevron = picked == nil ? AICImage(symbol: open ? "chevron.up" : "chevron.down", size: 11, weight: .semibold, color: AIC.t3) : nil
        preview = self.open && !o.preview.isEmpty ? AICPreviewBox(o.preview) : nil
        self.buttons = self.open ? buttons : []
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true          // 展开 / 收起时底色跟着长高变矮，按钮不露到外面
        layer?.backgroundColor = NSColor(white: 1, alpha: self.open ? 0.085 : 0.045).cgColor
        head.layer?.cornerRadius = 16
        if picked == nil {
            head.onPress = onTap
            head.hoverColor = NSColor(white: 1, alpha: 0.03)
            head.pressColor = NSColor(white: 1, alpha: 0.06)
            head.setAccessibilityValue(open ? "已展开" : "收起")
        }
        num.wantsLayer = true
        num.layer?.cornerRadius = 11
        num.layer?.backgroundColor = (picked != nil ? AIC.green.withAlphaComponent(0.18) : open ? NSColor.white : NSColor(white: 1, alpha: 0.1)).cgColor
        num.addSubview(numLabel)
        addSubview(head)
        head.addSubview(num)
        head.addSubview(title)
        if let sub { head.addSubview(sub) }
        if let recTag { head.addSubview(recTag) }
        if let chevron { head.addSubview(chevron) }
        if let preview { addSubview(preview) }
        self.buttons.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let tx: CGFloat = 44
        var right = w - 12
        if let chevron { chevron.frame = NSRect(x: right - 15, y: 0, width: 15, height: 15); right -= 15 + 10 }
        if let recTag { right -= recTag.preferredWidth + 10 }
        let tw = max(40, right - tx)
        let ts = title.size(tw)
        let ss = sub?.size(tw) ?? .zero
        let textH = ts.height + (sub == nil ? 0 : 1 + ss.height)
        let headH = max(22, textH) + 20
        head.frame = NSRect(x: 0, y: 0, width: w, height: headH)
        let ty = AIC.px((headH - textH) / 2)
        title.frame = NSRect(x: tx, y: ty, width: ts.width, height: ts.height)
        sub?.frame = NSRect(x: tx, y: ty + ts.height + 1, width: ss.width, height: ss.height)
        // 编号、推荐、箭头和标题第一行对齐
        let firstMid = ty + min(ts.height, title.firstLineHeight) / 2
        num.frame = NSRect(x: 12, y: AIC.px(firstMid - 11), width: 22, height: 22)
        let ns = (numLabel as? AICText)?.naturalSize ?? CGSize(width: 13, height: 13)
        numLabel.frame = NSRect(x: AIC.px((22 - ns.width) / 2), y: AIC.px((22 - ns.height) / 2), width: ns.width, height: ns.height)
        if let recTag {
            recTag.frame = NSRect(x: right + 10, y: AIC.px(firstMid - recTag.height / 2), width: recTag.preferredWidth, height: recTag.height)
        }
        if let chevron { chevron.frame.origin.y = AIC.px(firstMid - 7.5) }
        guard open else { return headH }
        var y = headH
        let bw = w - tx - 12
        if let preview {
            let ph = preview.measure(bw)
            preview.frame = NSRect(x: tx, y: y, width: bw, height: ph)
            y += ph + 10
        }
        if !buttons.isEmpty {
            let fh = aicFlow(buttons, widths: buttons.map(\.preferredWidth), heights: buttons.map { $0.height(bw) }, in: bw)
            for b in buttons { b.frame.origin.x += tx; b.frame.origin.y += y }
            y += fh
        } else if preview != nil {
            y -= 10
        }
        return y + 12
    }
}

/// 选项展开后的小预览：几行 key  value（稿里 .oprev）
fileprivate final class AICPreviewBox: AICFlipped {
    private let keys: [AICText]
    private let values: [AICText]
    private let keyW: CGFloat

    init(_ kv: [AICardKV]) {
        keys = kv.map { AICText(AIC.text($0.key, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.45), wraps: true) }
        values = kv.map { AICText(AIC.text($0.value, AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.45), wraps: true) }
        keyW = max(28, keys.map(\.naturalWidth).max() ?? 0)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0, alpha: 0.26).cgColor
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        keys.forEach(addSubview)
        values.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 9
        // 左边那列最多占四成：太长的 key 自己折行，不把右边的值挤没
        let keyW = min(self.keyW, max(28, floor((w - 32) * 0.4)))
        let vx = 11 + keyW + 10, vw = max(20, w - vx - 11)
        for (i, k) in keys.enumerated() {
            if i > 0 { y += 4 }
            let ks = k.size(keyW), vs = values[i].size(vw)
            k.frame = NSRect(x: 11, y: y, width: ks.width, height: ks.height)
            values[i].frame = NSRect(x: vx, y: y, width: vw, height: vs.height)
            y += max(ks.height, vs.height)
        }
        return y + 9
    }
}

/// 一行能点的小字：「都不合适？说一下你想要的」「换一个（另外 2 个）」
fileprivate final class AICLinkItem: AICItem {
    private let tap: AICTap
    private let icon: AICImage
    private let label: AICText

    init(symbol: String, text: String, onTap: (() -> Void)?) {
        tap = AICTap(label: text)
        icon = AICImage(symbol: symbol, size: 11, weight: .medium, color: AIC.t3)
        label = AICText(AIC.text(text, AIC.font(12.5), AIC.t3, wrap: true, lineHeight: 1.4), wraps: true)
        super.init(frame: .zero)
        tap.onPress = onTap
        tap.layer?.cornerRadius = 10
        tap.hoverColor = NSColor(white: 1, alpha: 0.04)
        tap.pressColor = NSColor(white: 1, alpha: 0.08)
        addSubview(tap)
        tap.addSubview(icon)
        tap.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var enabled: Bool {
        get { tap.enabled }
        set { tap.enabled = newValue; tap.alphaValue = newValue ? 1 : 0.5 }
    }

    override func measure(_ w: CGFloat) -> CGFloat {
        let ls = label.size(w - 12 - 19 - 4)
        let H = max(18, ls.height) + 4
        // 稿里 padding 10px 12px 0：上面 10 留给间距，点的区域上下各多 2
        tap.frame = NSRect(x: 0, y: 8, width: min(w, 12 + 19 + ls.width + 12), height: H)
        icon.frame = NSRect(x: 12, y: AIC.px((min(H, 22) - 13) / 2), width: 13, height: 13)
        label.frame = NSRect(x: 31, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        return 8 + H
    }
}

/// 确认卡里的几行 key：value（稿里 .cfr）
fileprivate final class AICKVItem: AICItem {
    private let keys: [AICText]
    private let values: [AICText]
    private let keyW: CGFloat

    init(_ kv: [AICardKV]) {
        keys = kv.map { AICText(AIC.text($0.key, AIC.font(12.5), AIC.t3, wrap: true, lineHeight: 1.45), wraps: true) }
        values = kv.map { AICText(AIC.text($0.value, AIC.font(12.5, .medium), AIC.t1, wrap: true, lineHeight: 1.45), wraps: true) }
        keyW = min(96, max(44, keys.map(\.naturalWidth).max() ?? 0))
        super.init(frame: .zero)
        keys.forEach(addSubview)
        values.forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        let vx = keyW + 10, vw = max(20, w - vx)
        for (i, k) in keys.enumerated() {
            if i > 0 { y += 4 }
            let ks = k.size(keyW), vs = values[i].size(vw)
            k.frame = NSRect(x: 0, y: y, width: ks.width, height: ks.height)
            values[i].frame = NSRect(x: vx, y: y, width: vw, height: vs.height)
            y += max(ks.height, vs.height)
        }
        return y
    }
}

/// 卡片右下角的时间（「更新于 14:32」）
fileprivate final class AICStampItem: AICItem {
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
fileprivate final class AICVersionItem: AICItem {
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

/// 撤回了：小标签 + 划掉的标题 + 原因
/// 你正在操作时报上来的新版 / 撤回：卡片顶上一条（稿里 .upbar）——蓝点 + 「有更新：…」/「这张撤回了：…」+ 白底「换上」/「收起」；整条都能点
fileprivate final class AICUpdateBarItem: AICItem {
    let tap: AICTap
    private let dot = AICFlipped()
    private let label: AICText
    private let pill = AICFlipped()
    private let pillText: AICText

    init(text: String, action: String, onTap: @escaping () -> Void) {
        tap = AICTap(label: action)
        label = AICText(AIC.text(text, AIC.font(12), AIC.blueText, wrap: true, lineHeight: 1.4), wraps: true)
        pillText = AICText(AIC.text(action, AIC.font(11.5, .semibold), AIC.ink))
        super.init(frame: .zero)
        tap.onPress = onTap
        tap.layer?.cornerRadius = 12
        tap.layer?.borderWidth = 1
        tap.layer?.borderColor = AIC.blue.withAlphaComponent(0.32).cgColor
        tap.baseColor = AIC.blue.withAlphaComponent(0.13)
        tap.hoverColor = AIC.blue.withAlphaComponent(0.2)
        tap.pressColor = AIC.blue.withAlphaComponent(0.26)
        tap.setAccessibilityValue(text)
        dot.wantsLayer = true
        dot.layer?.backgroundColor = AIC.blue.cgColor
        dot.layer?.cornerRadius = 3
        dot.layer?.shadowColor = AIC.blue.cgColor
        dot.layer?.shadowOpacity = 0.9
        dot.layer?.shadowRadius = 3
        dot.layer?.shadowOffset = .zero
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.white.cgColor
        addSubview(tap)
        [dot, label, pill].forEach(tap.addSubview)
        pill.addSubview(pillText)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var text: String { label.text.string }

    override func measure(_ w: CGFloat) -> CGFloat {
        let ps = pillText.naturalSize
        let pw = ceil(ps.width) + 22, ph: CGFloat = 22
        let lx: CGFloat = 10 + 6 + 8
        let ls = label.size(max(40, w - lx - 8 - pw - 6))
        let H = max(34, ceil(ls.height) + 12)
        tap.frame = NSRect(x: 0, y: 0, width: w, height: H)
        dot.frame = NSRect(x: 10, y: AIC.px((H - 6) / 2), width: 6, height: 6)
        label.frame = NSRect(x: lx, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        pill.frame = NSRect(x: w - 6 - pw, y: AIC.px((H - ph) / 2), width: pw, height: ph)
        pill.layer?.cornerRadius = ph / 2
        pillText.frame = NSRect(x: 11, y: AIC.px((ph - ps.height) / 2), width: ceil(ps.width), height: ps.height)
        return H
    }
}

/// 一行小字（自动重试：「满房了 · 2 秒后自动重试」）：前面一个小图标
fileprivate final class AICNoteItem: AICItem {
    private let icon: AICImage
    private let label: AICText

    init(_ text: String, symbol: String, color: NSColor) {
        icon = AICImage(symbol: symbol, size: 10, weight: .semibold, color: color)
        label = AICText(AIC.text(text, AIC.font(12), color, wrap: true, lineHeight: 1.4), wraps: true)
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    var text: String { label.text.string }

    override func measure(_ w: CGFloat) -> CGFloat {
        let s = label.size(max(20, w - 18))
        label.frame = NSRect(x: 18, y: 0, width: max(20, w - 18), height: s.height)
        icon.frame = NSRect(x: 2, y: AIC.px((min(s.height, 17) - 12) / 2), width: 12, height: 12)
        return s.height
    }
}

fileprivate final class AICDropItem: AICItem {
    private let dropTag = AICBadge("撤回了", .outline)
    private let title: AICText
    private let why: AICText

    init(title: String, why: String) {
        self.title = AICText(AIC.text(title, AIC.font(12.5, .medium), AIC.t2, wrap: true, lineHeight: 1.35, strike: NSColor(white: 1, alpha: 0.4)), wraps: true)
        self.why = AICText(AIC.text(why, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.35), wraps: true)
        super.init(frame: .zero)
        addSubview(dropTag)
        addSubview(self.title)
        addSubview(self.why)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let H: CGFloat = 20
        dropTag.frame = NSRect(x: 0, y: 1, width: dropTag.preferredWidth, height: dropTag.height)
        var x = dropTag.preferredWidth + 8
        let hasWhy = why.text.length > 0
        // 一行放得下：标题、原因并排；放不下：标题折行，原因挪到标题下面（都显示全）
        if title.naturalWidth + (hasWhy ? 8 + why.naturalWidth : 0) <= w - x {
            let ts = title.size(w - x)
            title.frame = NSRect(x: x, y: AIC.px((H - ts.height) / 2), width: ts.width, height: ts.height)
            x += ts.width + 8
            let ws = why.size(max(1, w - x))
            why.frame = NSRect(x: x, y: AIC.px((H - ws.height) / 2), width: ws.width, height: ws.height)
            return H
        }
        let tw = max(40, w - x)
        let ts = title.size(tw)
        let ty = AIC.px((H - title.firstLineHeight) / 2)
        title.frame = NSRect(x: x, y: ty, width: ts.width, height: ts.height)
        var y = ty + ts.height
        if hasWhy {
            let ws = why.size(tw)
            why.frame = NSRect(x: x, y: y + 2, width: ws.width, height: ws.height)
            y += 2 + ws.height
        }
        return max(H, ceil(y + ty))
    }
}

/// 视图卡的正文：积木（AIViewBlocksView）或画布（AICanvasView）；宽度跟着卡片
fileprivate final class AICViewItem: AICItem {
    let body: NSView
    var blocks: [AIViewBlock] = []
    var alt: String?

    init(_ body: NSView) {
        self.body = body
        super.init(frame: .zero)
        addSubview(body)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func measure(_ w: CGFloat) -> CGFloat {
        let h: CGFloat
        if let b = body as? AIViewBlocksView {
            if abs(b.width - w) > 0.5 { b.width = w }
            h = b.height(forWidth: w)
        } else if let c = body as? AICanvasView {
            if abs(c.width - w) > 0.5 { c.width = w }
            h = c.height(forWidth: w)
        } else {
            h = 0
        }
        body.frame = NSRect(x: 0, y: 0, width: w, height: h)
        return h
    }
}

// MARK: - 一张卡

/// 一张 AI 卡片：AICard + AICardState 画成原生视图（见文件开头的 API 说明）
final class AICardView: AIGlassBlock {
    enum Mode: Equatable {
        case full        // 整张
        case collapsed   // 只留标题那行（箭头朝下）
        case readOnly    // 用过的卡点开看：按钮变灰、不能点
    }

    static let longPressDelay: TimeInterval = 0.48
    static let longPressSlop: CGFloat = 8

    var width: CGFloat {
        didSet { if width != oldValue { heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    var mode: Mode = .full { didSet { refresh() } }
    /// 上一轮留下来的卡：note 前加「上一轮 · 」
    var previousRound = false { didSet { refresh() } }
    /// 没看过：左上角蓝点（只换点，不重画内容：点一下卡片上的按钮就算看过，按下时重画会把这次点击弄丢）
    var unseen = false { didSet { if unseen != oldValue { updateDot(fade: oldValue && !unseen) } } }
    /// 标题那行右边画不画收起箭头
    var collapsible = true { didSet { refresh() } }
    /// 撤回了的不收成一行，留着原样（只读）、最上面写撤回了和原因：卡片夹的阅读区用（哪张卡都还能点开看）
    var keepsWithdrawn = false { didSet { if keepsWithdrawn != oldValue { snap = nil; refresh() } } }
    /// 标题那行右边一个小「忽略」（要你拍板、单独排着的决策卡：不拍板直接关掉）
    var ignorable = false { didSet { if ignorable != oldValue { refresh() } } }
    /// 标题那行上面再加的一行（摞起来时外壳放「摞着 i / n ⌄ · 小圆点 · ‹ ›」）：视图自己处理点击，长按 / 收起不算它
    var headerAccessory: NSView? {
        didSet {
            guard headerAccessory !== oldValue else { return }
            if let o = oldValue, o.superview === contentView { o.removeFromSuperview() }   // 可能已经挪到别的卡上了
            if let a = headerAccessory { contentView.addSubview(a) }
            heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true
        }
    }
    var headerAccessoryHeight: CGFloat = 31 {
        didSet { if headerAccessoryHeight != oldValue { heights.removeAll(); invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    static let headerAccessoryGap: CGFloat = 11
    /// 内容从多往下开始（有 headerAccessory 时）
    private var accessoryOffset: CGFloat { headerAccessory == nil ? 0 : headerAccessoryHeight + Self.headerAccessoryGap }

    var onAction: ((String, AICardAction) -> Void)?
    var onSelectOption: ((Int) -> Void)?
    var onReopen: (() -> Void)?
    var onNoneHint: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    /// 点了标题那行的「忽略」
    var onIgnore: (() -> Void)?
    var onTone: ((Int) -> Void)?
    /// 点了标题那行的「说一下」（小气泡）：外壳在这张卡下面开标注输入框。设了才画；只读、收成一行、撤回了的不画
    var onComment: (() -> Void)? { didSet { if (onComment == nil) != (oldValue == nil) { snap = nil; refresh() } } }
    var onLongPress: (() -> Void)?
    var onHeightChange: (() -> Void)?
    /// 点了这张（卡片上任何地方，按钮、选项、小标签也算；点标题那行收起 / 展开、摞起那行不算）：外壳记成看过
    var onTouch: (() -> Void)?
    /// 指针进出这张（在操作：外壳不在指针底下换内容）
    var onHover: ((Bool) -> Void)?
    /// 点了顶上「有更新 · 换上」/「这张撤回了 · 收起」那条
    var onApplyPending: (() -> Void)?
    /// 自动重试了 3 次还是不行，点了失败那行后面的「改一下」（外壳在卡片下面开标注输入框）
    var onFix: (() -> Void)?
    /// 指针在这张上挪动（最多 0.2 秒报一次）：外壳据此判断指针是不是真的「在操作」，停着不动的不算
    var onPointerMove: (() -> Void)?
    /// 视图卡的画布：自检要交回 Agent 改、画布里点了声明过的动作、拦下了没声明的、再画一次、放大、查过显示了、没画成
    enum CanvasEvent {
        case needsFix(AICanvasReport, round: Int)
        case act(String)
        case blocked(String)
        case retry
        case enlarge
        case shown(AICanvasSpec)
        case failed(String)
        /// 用户在画布里按下 / 拖 / 松开 / 按键（随航触摸转来的也算：指针藏着也是在操作）
        case interact
    }
    var onCanvas: ((CanvasEvent) -> Void)?
    /// 指针现在在这张上
    private(set) var hovering = false
    private var lastMoveReport: CFTimeInterval = 0

    private(set) var card: AICard?
    private(set) var state: AICardState?

    // 卡片自己管的小状态
    private var tonesOpen = false
    private var changesOpen = false
    /// 清单里灰字折着的，展开了哪几行（第几行）
    private var openRows: Set<Int> = []
    /// 正在看以前的哪一版（state.history 的下标；nil = 现在这版）
    private var viewing: Int?
    private var lastFired: String?

    private var items: [AICItem] = []
    private weak var header: AICHeaderItem?
    /// 视图卡的正文（积木 / 画布）：重画时不换
    private var viewItem: AICViewItem?
    /// 画布想做没声明的事：下面一行「已拦住…」（3 秒）
    private var canvasBlockNote: String?
    private var blockNoteGen = 0
    private var canvasRefreshQueued = false
    private let unseenDot = AICFlipped()
    private var snap: Snap?
    private var heights: [CGFloat: CGFloat] = [:]

    // 长按
    private var downAt: NSPoint?
    private var longTimer: Timer?
    private var longFired = false

    /// 判断要不要重画：卡片、状态里界面用得到的、模式和几个标记
    private struct Snap: Equatable {
        var card: AICard
        var selected: Int?
        var picked: [Int]
        var done: Set<String>
        var busy: Set<String>
        var missing: Set<String>
        var failed: String?
        var statusLine: String?
        var statusWarn: Bool
        var tone: Int?
        var dropped: String?
        var stale: Bool
        var changes: [String]
        var mode: Mode
        var previousRound: Bool
        var collapsible: Bool
        var ignorable: Bool
        var tonesOpen: Bool
        var changesOpen: Bool
        var openRows: Set<Int>
        var lastFired: String?
        var pendingCard: AICard?
        var pendingLine: String?
        var pendingDrop: String?
        var recheck: Bool
        var retryNote: String?
        var retried: Int
        var canvasLimited: Bool
        var updatedAt: Date?
        var talked: Bool
        var canvasNote: String?
        var canvasBlockNote: String?
        var history: Int
        var viewing: Int?
        var links: [String: AICardLinkMark]
        var sessionless: Bool
        var canHandOff: Bool
    }

    /// 只凭对话记录画、没接着 Agent 会话（设置页里看日报 / 汇报，见 AICardSet）：要交回 Agent 的按钮（AICardSet.needsAgent）
    /// 有人接（canHandOff）就照常能点、点了交出去；没人接就画成灰的、不能点，卡片底下一句「到对话里继续」。
    /// TapKite 自己办的（tapkite://）、打开、复制照常。对话卡片里是 false
    var sessionless = false { didSet { if sessionless != oldValue { refresh() } } }
    var canHandOff = false { didSet { if canHandOff != oldValue { refresh() } } }

    init(width: CGFloat = 380) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        measureContent = { [weak self] w in self?.layoutItems(w) ?? 0 }
        unseenDot.wantsLayer = true
        unseenDot.layer?.backgroundColor = AIC.blue.cgColor
        unseenDot.layer?.cornerRadius = 3
        unseenDot.layer?.shadowColor = AIC.blue.cgColor
        unseenDot.layer?.shadowOpacity = 0.9
        unseenDot.layer?.shadowRadius = 4
        unseenDot.layer?.shadowOffset = .zero
        unseenDot.isHidden = true
        addSubview(unseenDot)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 重画这张卡；内容没变时直接返回
    func update(card: AICard, state: AICardState) {
        self.card = card
        self.state = state
        if state.changes.isEmpty { changesOpen = false }
        refresh()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: height(forWidth: width)) }
    override var fittingSize: NSSize { intrinsicContentSize }

    func height(forWidth w: CGFloat) -> CGFloat {
        if let h = heights[w] { return h }
        let h = fittingHeight(forWidth: w)
        heights[w] = h
        return h
    }

    /// 排内容用的宽度。卡片还没拿到大小（刚放进一摞、窗口还没排、正从右上角展开）时 contentView 的宽度是 0：
    /// 照 0 排的话标题三个字一行、图标甩到卡片外面，之后要是没再排一遍就一直是那样 → 这时按卡片该有的宽度排
    private var contentWidth: CGFloat {
        let w = contentView.bounds.width
        return w > 40 ? w : max(40, width - insets.left - insets.right)
    }

    override func layoutContent() {
        _ = layoutItems(contentWidth)
        // 蓝点和标题那行对齐（顶上有「有更新」那条时跟着往下）
        let mid = header.map { contentView.frame.minY + $0.frame.minY + AICHeaderItem.rowHeight / 2 } ?? insets.top + accessoryOffset + AICHeaderItem.rowHeight / 2
        unseenDot.frame = NSRect(x: 5, y: AIC.px(mid - 3), width: 6, height: 6)
        fadeDot()
    }

    /// 蓝点不在内容图层里，滚动区边缘虚化的遮罩盖不到它：跟着同一条渐隐算透明度（卡片滚出去时点不留在外面）
    override var fade: AIBlockFade? { didSet { fadeDot() } }

    private func fadeDot() {
        guard let f = fade else { unseenDot.alphaValue = 1; return }
        let y = unseenDot.frame.midY
        let top = f.topLen > 0 ? (y - f.start) / f.topLen : (y >= f.start ? 1 : 0)
        let bottom = f.bottomLen > 0 ? (f.end - y) / f.bottomLen : (y <= f.end ? 1 : 0)
        unseenDot.alphaValue = max(0, min(1, top)) * max(0, min(1, bottom))
    }

    // MARK: 重画

    private func refresh() {
        guard let card, let state else { return }
        let s = Snap(card: card, selected: state.selected, picked: state.picked.map { [$0.option, $0.action] } ?? [],
                     done: state.done, busy: state.busy, missing: state.missing, failed: state.failed, statusLine: state.statusLine,
                     statusWarn: state.statusWarn, tone: state.tone, dropped: state.dropped, stale: state.stale,
                     changes: state.changes.map { "\($0.key)\u{1}\($0.old)\u{1}\($0.new)" }, mode: mode,
                     previousRound: previousRound, collapsible: collapsible, ignorable: ignorable,
                     tonesOpen: tonesOpen, changesOpen: changesOpen, openRows: openRows, lastFired: state.failed == nil ? nil : lastFired,
                     pendingCard: state.pendingCard, pendingLine: state.pendingChanges.first?.new, pendingDrop: state.pendingDrop,
                     recheck: state.recheck, retryNote: state.retryNote, retried: state.retried,
                     canvasLimited: state.canvasLimited, updatedAt: state.updatedAt, talked: state.talked, canvasNote: canvasView?.statusNote, canvasBlockNote: canvasBlockNote,
                     history: state.history.count, viewing: viewing, links: state.links, sessionless: sessionless, canHandOff: canHandOff)
        guard s != snap else { return }
        // 收起 / 展开、点开另一个选项、语气列表、「改了啥」：在窗口里看得见时带开合动效
        let morph = snap.map { o in
            o.mode != s.mode || o.selected != s.selected || o.tonesOpen != s.tonesOpen || o.changesOpen != s.changesOpen || o.viewing != s.viewing
                || o.openRows != s.openRows
        } ?? false
        let animate = morph && window?.isVisible == true && bounds.height > 0 && s.dropped == nil
        snap = s
        let before = animate ? items.map { (key: itemKey($0, in: items), view: $0, frame: $0.frame) } : []
        keepOldItems = animate
        rebuild(card, state)
        keepOldItems = false
        heights.removeAll()
        invalidateIntrinsicContentSize()
        needsLayout = true
        if animate { morphItems(from: before) }
        let plain = card.plainText
        setAccessibilityLabel(card.type == .view && plain != card.title ? card.title + "：" + plain : card.title)
    }

    // MARK: 开合动效

    /// 重画时先别拿掉旧的几项（开合动效要拍它们的静态图）
    private var keepOldItems = false

    /// 新旧两次里认「同一项」：标题那行、第几个选项、其余按种类数第几个
    private func itemKey(_ it: AICItem, in list: [AICItem]) -> String {
        if it is AICHeaderItem { return "h" }
        if let o = it as? AICOptionItem { return "o\(o.index)" }
        let t = type(of: it)
        let n = list.prefix { $0 !== it }.filter { type(of: $0) == t }.count
        return "\(t)#\(n)"
    }

    /// 开合：认得出的项从原来的位置 / 大小动到新的（选项的底色跟着长高变矮），新出来的淡入，拿掉的原处淡出，换了朝向的箭头转半圈；
    /// 整张卡的高度由外面（卡片栏）带着玻璃一起动（AIMotion.animateFrame）
    private func morphItems(from before: [(key: String, view: AICItem, frame: NSRect)]) {
        _ = layoutItems(contentWidth)
        let now = items
        var old: [String: (view: AICItem, frame: NSRect)] = [:]
        for b in before { old[b.key] = (b.view, b.frame) }
        var matched = Set<ObjectIdentifier>()
        for it in now {
            let key = itemKey(it, in: now)
            guard let o = old[key] else { AIMotion.fadeIn(it); continue }
            matched.insert(ObjectIdentifier(o.view))
            AIMotion.move(it, from: o.frame)
            if let h = it as? AICHeaderItem, let oh = o.view as? AICHeaderItem, let c = h.chevronView,
               oh.accessibilityLabel()?.hasPrefix("收起") != h.accessibilityLabel()?.hasPrefix("收起") {
                AIMotion.flipChevron(c)
            }
            if let op = it as? AICOptionItem, let oo = o.view as? AICOptionItem, op.open != oo.open {
                if let c = op.chevronView { AIMotion.flipChevron(c) }
                if op.open { op.openParts.forEach { AIMotion.fadeIn($0) } }
                // 收起的那个选项：原来的预览、按钮在它里面原处淡出（跟着底色变矮被裁掉）
                else { for part in oo.openParts { if let img = AIMotion.snapshot(part) { AIMotion.fadeOut(img, frame: part.frame, in: op) } } }
            }
        }
        // 没认出来的旧项：原处淡出（同一个视图沿用的不算）
        let gone = before.map(\.view).filter { v in !matched.contains(ObjectIdentifier(v)) && !now.contains { $0 === v } }
        AIMotion.fadeOut(gone, in: contentView)
        for b in before where b.view.superview === contentView && !now.contains(where: { $0 === b.view }) { b.view.removeFromSuperview() }
    }

    /// 摞起来翻页：内容（不含 headerAccessory）从旁边滑进来、淡入（d = 1 从右边，-1 从左边；照稿里 pileAnim）
    func slideContentIn(direction d: CGFloat) {
        let reduce = AIMotion.reduceMotion
        for it in items {
            guard let l = AIMotion.layer(it) else { continue }
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            var anims: [CAAnimation] = [o]
            if !reduce {
                let t = CABasicAnimation(keyPath: "transform")
                var m = CATransform3DMakeTranslation(d * 26, 0, 0)
                m = CATransform3DScale(m, 0.96, 0.96, 1)
                t.fromValue = NSValue(caTransform3D: m)
                t.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anims.append(t)
            }
            let g = CAAnimationGroup()
            g.animations = anims
            g.duration = reduce ? AIMotion.reducedFade : AIMotion.appear
            g.timingFunction = AIMotion.spring   // 稿里的 spring，回弹一点
            g.fillMode = .backwards
            l.add(g, forKey: "pileFlip")
        }
    }

    /// 一摞里翻页、下一张升上来：整张卡在动（AgentPileView.flip），内容（不含 headerAccessory）晚一点淡进来
    func fadeContentIn(delay: CFTimeInterval) {
        let reduce = AIMotion.reduceMotion
        for it in items {
            guard let l = AIMotion.layer(it) else { continue }
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            o.duration = reduce ? AIMotion.reducedFade : AIMotion.switchNormal
            o.timingFunction = AIMotion.easeOut
            o.beginTime = CACurrentMediaTime() + delay
            o.fillMode = .backwards
            l.add(o, forKey: "pileFlip")
        }
    }

    /// 一摞里下一张升上来：内容（不含 headerAccessory）从下面往上、略放大、淡入（照稿里 deckAnim：26pt、0.94，按「块出现」那一档回弹）
    func riseContentIn() {
        let reduce = AIMotion.reduceMotion
        for it in items {
            guard let l = AIMotion.layer(it) else { continue }
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            var anims: [CAAnimation] = [o]
            if !reduce {
                let t = CABasicAnimation(keyPath: "transform")
                var m = CATransform3DMakeTranslation(0, 26, 0)      // 翻转的图层：正数 = 往下
                m = CATransform3DScale(m, 0.94, 0.94, 1)
                t.fromValue = NSValue(caTransform3D: m)
                t.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anims.append(t)
            }
            let g = CAAnimationGroup()
            g.animations = anims
            g.duration = reduce ? AIMotion.reducedFade : AIMotion.appear
            g.timingFunction = AIMotion.spring
            g.fillMode = .backwards
            l.add(g, forKey: "deckRise")
        }
    }

    /// 按下的那个按钮轻轻弹一下（一摞里拍板：0.3 秒后翻到下一张）；减弱动态效果时不弹
    func bounce(key: String) {
        guard !AIMotion.reduceMotion,
              let b = allSubviews(contentView).compactMap({ $0 as? AICButton }).first(where: { $0.key == key }), let l = AIMotion.layer(b) else { return }
        let w = l.bounds.width, h = l.bounds.height
        func scaled(_ k: CGFloat) -> CATransform3D {
            // 绕按钮中心缩放（视图的图层锚点在角上）
            var t = CATransform3DMakeTranslation(w / 2, h / 2, 0)
            t = CATransform3DScale(t, k, k, 1)
            return CATransform3DTranslate(t, -w / 2, -h / 2, 0)
        }
        let a = CASpringAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: scaled(0.9))
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.stiffness = 420
        a.damping = 14
        a.duration = min(0.6, a.settlingDuration)
        l.add(a, forKey: "bounce")
    }

    private func allSubviews(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(allSubviews) }

    /// 自己改了高度（语气列表、「改了啥」）：重画并告诉外壳
    private func localChange(_ change: () -> Void) {
        change()
        refresh()
        onHeightChange?()
    }

    private func add(_ item: AICItem, gap: CGFloat) {
        item.gap = gap
        items.append(item)
        if item.superview !== contentView { contentView.addSubview(item) }
    }

    private func layoutItems(_ w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        if let a = headerAccessory {
            a.frame = NSRect(x: 0, y: 0, width: w, height: headerAccessoryHeight)
            y = accessoryOffset
        }
        for (i, it) in items.enumerated() {
            if i > 0 { y += it.gap }
            let h = it.measure(w)
            it.frame = NSRect(x: 0, y: y, width: w, height: h)
            y += h
        }
        return y
    }

    /// 翻到以前的某一版（nil = 回到现在这版）
    private func showVersion(_ i: Int?) {
        guard let s = state else { return }
        let want = i.flatMap { s.history.indices.contains($0) ? $0 : nil }
        guard want != viewing else { return }
        localChange { viewing = want }
        onTouch?()
    }

    private func rebuild(_ c: AICard, _ s: AICardState) {
        // 在看以前的一版：照那一版当时的样子画（只读，状态是空的 —— 拍板、按过的按钮都是现在这版的事）
        if let i = viewing, s.history.indices.contains(i), s.dropped == nil, mode != .collapsed {
            let v = s.history[i]
            let old = AICardState()
            old.updatedAt = v.at
            build(v.card, old, readOnly: true, version: (i, s))
        } else {
            viewing = nil
            build(c, s, readOnly: mode == .readOnly, version: nil)
        }
    }

    /// version：在看以前的一版时是（第几版的下标，现在这张卡的状态）
    private func build(_ c: AICard, _ s: AICardState, readOnly ro: Bool, version: (index: Int, latest: AICardState)?) {
        if !keepOldItems { for it in items where it !== viewItem { it.removeFromSuperview() } }
        items.removeAll()
        defer { if let v = viewItem, !items.contains(where: { $0 === v }) { v.removeFromSuperview() } }

        // 撤回了：收成一行。卡片夹的阅读区里（keepsWithdrawn）留着原样给你对照：最上面一行「撤回了 + 原因」，下面照旧画（只读）
        if let why = s.dropped {
            if !keepsWithdrawn {
                insets = NSEdgeInsets(top: 11, left: 14, bottom: 11, right: 14)
                feather = CGSize(width: 20, height: 12)
                amber = false
                updateDot(fade: false)
                add(AICDropItem(title: c.title, why: why), gap: 0)
                return
            }
            add(AICDropItem(title: "", why: why.isEmpty ? "Agent 撤回了这一张，下面是原样" : why), gap: 0)
        }

        let collapsed = mode == .collapsed
        let confirm = c.type == .confirm
        feather = CGSize(width: 24, height: 18)
        insets = collapsed ? NSEdgeInsets(top: 11, left: 16, bottom: 11, right: 16) : NSEdgeInsets(top: 13, left: 16, bottom: 14, right: 16)
        // 只凭记录画、交回 Agent 没人接：这里拍不了板，不用琥珀催（底下写「到对话里继续」）
        amber = confirm && !collapsed && !ro && !s.isDecided && s.busy.isEmpty && !s.stale && !s.talked && !(sessionless && !canHandOff)
        updateDot(fade: false)

        // 标题那行
        var badges: [AICBadge] = []
        if s.stale { badges.append(AICBadge("已过时", .outline)) }
        if c.replaces != nil && !s.stale { badges.append(AICBadge("更正", .fix)) }
        if !s.changes.isEmpty && !s.stale && !collapsed {
            let b = AICBadge(changesOpen ? "刚更新" : "刚更新 · 改了啥", .update)
            b.makeButton { [weak self] in self?.localChange { self?.changesOpen.toggle() } }
            badges.append(b)
        } else if !s.changes.isEmpty && !s.stale {
            badges.append(AICBadge("刚更新", .update))
        }
        // 你正在操作时报上来的新版 / 撤回：顶上一条，点了才换
        var headerGap: CGFloat = 0
        if let v = version {
            // 在看以前的一版：顶上一条「在看第 2 / 3 版 · 回到最新」
            let when = v.latest.history[v.index].at.map { "（\(Self.stamp($0))）" } ?? ""
            add(AICUpdateBarItem(text: "在看第 \(v.index + 1) / \(v.latest.versionCount) 版\(when)，只能看", action: "回到最新") { [weak self] in
                self?.showVersion(nil)
            }, gap: 0)
            headerGap = 10
        } else if !ro && !s.stale, let bar = pendingBar(s) {
            add(bar, gap: 0)
            headerGap = 10
        }
        if s.dropped != nil { headerGap = 10 }
        var note = c.note
        let toneIndex = c.tones.indices.contains(s.tone ?? c.defaultTone) ? (s.tone ?? c.defaultTone) : nil
        if c.type == .draft, let t = toneIndex, !c.tones[t].name.isEmpty { note = "语气：" + c.tones[t].name }
        if c.type == .choice, s.picked != nil { note = c.doneNote ?? "已执行" }
        // 视图卡：正文先备好（收成一行时画布也照样自检，露出来再显示）；自检时标题旁写进度
        let body = c.type == .view ? (version != nil ? oldViewBody(c) : viewBody(c, s)) : nil
        if c.type == .view, version == nil, let n = canvasView?.statusNote, body != nil { note = n }
        // 你没按按钮、直接在对话里说了：卡还在，但不再催你（等 Agent 更新）
        if s.talked, !s.isDecided, !s.stale { note = "已在对话里说了" }
        if previousRound { note = "上一轮" + (note.map { $0.isEmpty ? "" : " · " + $0 } ?? "") }
        let canIgnore = ignorable && !ro && s.busy.isEmpty && !s.stale && s.deckPending == nil
        // 点了「不用了」（tapkite://dismiss/ 办成了）：整张卡画成取消了的样子；撤销了就回到原样（状态在记录里，重画照记录）
        let cancelled = !s.stale && Self.dismissed(c.actions.enumerated().map { ("a\($0.offset)", $0.element) }, s)
        let h = AICHeaderItem(icon: confirm ? nil : c.icon, dot: confirm, title: c.title, strong: confirm && !collapsed,
                              badges: badges, note: note, chevron: collapsible && !ro ? !collapsed : nil,
                              titleLines: collapsed ? 1 : 3, ignore: canIgnore ? { [weak self] in self?.onIgnore?() } : nil, ignoreLook: s.ignored ? .restore : c.isDecision ? .ignore : .close,
                              comment: onComment != nil && !ro && !collapsed ? { [weak self] in self?.onComment?() } : nil, cancelled: cancelled)
        h.onToggle = collapsible && !ro ? { [weak self] in self?.onToggleCollapse?() } : nil
        header = h
        add(h, gap: headerGap)
        if collapsed { return }

        var next: CGFloat = confirm ? 11 : 10      // 标题那行和下面的间距
        if (changesOpen || s.recheck) && (!s.changes.isEmpty || s.recheck) && !s.stale {
            let t = NSMutableAttributedString()
            if s.recheck {
                // 你按的是旧版本的按钮：先换上了新版，看清改了啥再按一次
                t.append(AIC.text("这张刚更新了，看一下改了啥，再按一次", AIC.font(12, .semibold), AIC.blueText, wrap: true, lineHeight: 1.45))
            }
            for (i, ch) in s.changes.enumerated() {
                if i > 0 || s.recheck { t.append(NSAttributedString(string: "\n")) }
                if !ch.old.isEmpty {
                    t.append(AIC.text(ch.old, AIC.font(12), AIC.t3, wrap: true, lineHeight: 1.45, strike: AIC.t3))
                    t.append(AIC.text("  →  ", AIC.font(12), AIC.t2, wrap: true, lineHeight: 1.45))
                }
                t.append(AIC.text(ch.new, AIC.font(12, .medium), AIC.blueText, wrap: true, lineHeight: 1.45))
            }
            add(AICBoxItem(t, style: .update), gap: 7)
            next = 10
        }
        let bodyStart = items.count

        // 图片：标题下面、正文上面；读完（高度会变）重排一次
        if !c.images.isEmpty {
            add(AICImagesItem(c.images) { [weak self] in self?.queueCanvasRefresh() }, gap: next)
            next = 10
        }

        // 正文
        switch c.type {
        case .event:
            if let e = c.event { add(AICEventItem(e), gap: next); next = 11 }
        case .object, .list:
            if !c.rows.isEmpty {
                add(AICRowsItem(c.rows.enumerated().map { i, r in rowLook(i, r, c, s) }, open: openRows) { [weak self] i in
                    self?.localChange { self?.openRows.formSymmetricDifference([i]) }
                }, gap: next - 3)
                next = 5
            }
            // 只报结果、一件事分几样讲的（日报里「今天做了什么」的一件：因为什么、做了什么…）：键值和正文照确认卡的样子画，
            // 但它是结果卡——没有琥珀点和描边，不用拍板
            if !c.kv.isEmpty { add(AICKVItem(c.kv), gap: c.rows.isEmpty ? next : 10); next = 11 }
            if let b = c.body, !b.isEmpty {
                add(AICBoxItem(AIC.text(b, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.6), style: .dark), gap: c.rows.isEmpty && c.kv.isEmpty ? next : 10)
                next = 11
            }
        case .metric:
            add(AICMetricItem(c), gap: next)
            next = 11
        case .draft:
            let text = toneIndex.map { c.tones[$0].text } ?? c.body ?? ""
            add(AICBoxItem(AIC.text(text, AIC.font(13.5), AIC.t1, wrap: true, lineHeight: 1.6), style: .draft), gap: next)
            next = 11
            if c.tones.count > 1 {
                let canUse = !ro && s.busy.isEmpty && !s.stale
                var chips: [AICTap] = []
                if tonesOpen {
                    for (i, t) in c.tones.enumerated() where i != toneIndex {
                        let chip = AICChipsItem.chip(t.name, strong: true, label: "换成" + t.name)
                        chip.onPress = { [weak self] in
                            self?.localChange { self?.tonesOpen = false }
                            self?.onTone?(i)
                        }
                        chips.append(chip)
                    }
                    let x = AICChipsItem.chip(nil, symbol: "xmark", strong: false, label: "不换了")
                    x.onPress = { [weak self] in self?.localChange { self?.tonesOpen = false } }
                    chips.append(x)
                } else {
                    let chip = AICChipsItem.chip("换个语气", strong: true, label: "换个语气")
                    chip.onPress = { [weak self] in self?.localChange { self?.tonesOpen = true } }
                    chips.append(chip)
                }
                chips.forEach { $0.enabled = canUse; if ro { $0.alphaValue = 0.5 } }
                add(AICChipsItem(leading: tonesOpen ? "换成" : nil, chips: chips), gap: 10)
            }
        case .choice:
            if let p = s.picked, c.options.indices.contains(p.option) {
                let o = c.options[p.option]
                let a = o.actions.indices.contains(p.action) ? o.actions[p.action] : nil
                add(AICOptionItem(index: p.option, option: o, open: false, picked: a?.done ?? a?.title ?? "已选", buttons: [], onTap: nil),
                    gap: next + 6)
                if c.options.count > 1 {
                    let l = AICLinkItem(symbol: "arrow.clockwise", text: "换一个（另外 \(c.options.count - 1) 个）") { [weak self] in self?.onReopen?() }
                    l.enabled = !ro && !s.stale
                    add(l, gap: 0)
                }
            } else {
                let rec = c.options.firstIndex { $0.recommended } ?? 0
                let sel = s.selected ?? rec
                for (i, o) in c.options.enumerated() {
                    let open = i == sel
                    let buttons = open && !s.stale ? o.actions.enumerated().map { j, a in button("o\(i):\(j)", a, c, s) } : []
                    // 以前的一版：选项点不开（展开哪个是现在这版的事）
                    let item = AICOptionItem(index: i, option: o, open: open, picked: nil, buttons: buttons, onTap: version != nil ? nil : { [weak self] in
                        self?.onSelectOption?(open ? -1 : i)
                    })
                    add(item, gap: i == 0 ? next + 6 : 6)
                }
                if let hint = c.noneHint, !hint.isEmpty, !s.stale {
                    let l = AICLinkItem(symbol: "mic", text: hint) { [weak self] in self?.onNoneHint?() }
                    l.enabled = !ro
                    add(l, gap: 0)
                }
            }
            next = 12
        case .confirm:
            var above = false
            if let e = c.event { add(AICEventItem(e), gap: next); above = true }
            if !c.kv.isEmpty { add(AICKVItem(c.kv), gap: above ? 10 : next); above = true }
            if let b = c.body, !b.isEmpty {
                add(AICBoxItem(AIC.text(b, AIC.font(12.5), AIC.t2, wrap: true, lineHeight: 1.6), style: .dark), gap: above ? 10 : next)
                above = true
            }
            if !c.diff.isEmpty { add(AICBoxItem(diffText(c.diff), style: .dark), gap: above ? 10 : next) }
            next = 11
        case .diff:
            add(AICBoxItem(diffText(c.diff), style: .dark), gap: next)
            next = 11
        case .view:
            if let b = body { add(b, gap: next); next = 11 }
            if let n = canvasBlockNote {
                add(AICNoteItem(n, symbol: "hand.raised", color: AIC.amberText), gap: 8)
                next = 11
            }
        }

        // 状态行（Agent 回报后的覆盖它）
        if c.type != .choice && c.type != .confirm, let line = s.statusLine ?? c.status, !line.isEmpty {
            add(AICStatusItem(line, warn: s.statusLine != nil ? s.statusWarn : c.statusWarn), gap: next)
            next = 11
        }

        // 取消了的卡：正文和状态行变淡（按钮各管各的：撤销照旧亮着）
        if cancelled { for it in items[bodyStart...] { it.alphaValue = AICRowsItem.settledAlpha } }

        // 底部按钮（TapKite 自己办成了、能撤销的，后面跟一个「撤销」：和插入草稿以后旁边的「撤销」一个样子；卡片已经用完的不给）
        if !c.actions.isEmpty && !s.stale {
            var bs: [AICButton] = []
            for (i, a) in c.actions.enumerated() {
                let key = "a\(i)"
                bs.append(cancelled ? cancelledButton(key, a, c, s) : button(key, a, c, s))
                if let m = s.links[key], m.kind != .failed, m.undo != nil, !ro, viewing == nil, s.usedAt == nil {
                    let u = AICButton(title: "撤销", shown: s.busy.contains(key) ? "撤销中…" : "撤销", symbol: "arrow.uturn.backward", look: .tertiary, busy: s.busy.contains(key))
                    u.enabled = !s.busy.contains(key)
                    u.onPress = { [weak self] in self?.fireUndo(key, m) }
                    bs.append(u)
                }
            }
            add(AICButtonsItem(bs), gap: next + 1)
        }

        // TapKite 自己办的按钮（卡片底部、选项里的）没办成 / 撤销没成：和交回 Agent 没办成一样，下面一个琥珀框写原因（按钮照旧能再点）。
        // 清单里那几行的写在行里
        let linkFails = s.links.filter { AICardLinks.row(of: $0.key) == nil }.sorted { $0.key < $1.key }.compactMap { _, m -> String? in
            m.kind == .failed ? m.line : m.undoFailed
        }
        if !linkFails.isEmpty, !s.stale, version == nil {
            add(AICBoxItem(AIC.text(linkFails.joined(separator: "\n"), AIC.font(12), AIC.amberText, wrap: true, lineHeight: 1.45), style: .fail), gap: 10)
        }

        // 只凭记录画、要交回 Agent 的按钮没人接：那几个按钮是灰的，这里说一句去哪接着办
        if sessionless, !canHandOff, !ro, !s.stale, (c.actions + c.options.flatMap(\.actions) + c.rows.flatMap(\.actions)).contains(where: AICardSet.needsAgent) {
            add(AICNoteItem("到对话里继续", symbol: "bubble.left", color: AIC.t3), gap: 9)
        }

        // 交回 Agent 的没回报 / 没成功、正等着自动重试，或者 Agent 报了进展（「还在做：…」）：按钮照样转圈，下面一行小字。
        // 只读的原卡（「处理过」里点开看的）还在办时也写：那一行上写着新的进展，卡上不能还停在交出去那一刻
        if let note = s.retryNote, !note.isEmpty, s.failed == nil, !s.stale, !ro || !s.busy.isEmpty {
            add(AICNoteItem(note, symbol: "arrow.clockwise", color: AIC.amberText), gap: 9)
        }

        // 失败的原因（按钮那行变琥珀「重试」，下面一行写为什么）；自动重试了 3 次还不行的，后面给「改一下」
        if let why = s.failed, !why.isEmpty, !s.stale {
            let text = s.retried > 0 ? why + " · 自动重试了 \(s.retried) 次" : why
            add(AICBoxItem(AIC.text(text, AIC.font(12), AIC.amberText, wrap: true, lineHeight: 1.45), style: .fail), gap: 10)
            // 拍过板的选项卡不画按钮：没办成（停下了、没回报）时琥珀的「重试」没处放，只剩一行原因、什么都按不了 → 在原因下面补上那个按钮
            if c.type == .choice, s.picked != nil, !ro, let k = failedKey(c, s), let a = c.action(for: k) {
                add(AICButtonsItem([button(k, a, c, s)]), gap: 8)
            }
            if s.retried > 0 && !ro {
                let fix = AICButton(title: "改一下", shown: "改一下", symbol: "pencil", look: .normal, busy: false)
                fix.onPress = { [weak self] in self?.onFix?() }
                add(AICButtonsItem([fix]), gap: 8)
            }
        }

        // 右下角一行小字：最后一次到 / 更新的时间（今天的只写几点，别的日子带月日）；有以前的版本时两边是翻版本的小箭头
        stampItem = nil
        versionItem = nil
        if let v = version {
            let n = v.latest.versionCount
            let it = AICVersionItem(Self.versionText(index: v.index, of: n, at: s.updatedAt, updated: v.index > 0),
                                    canPrev: v.index > 0, canNext: true,
                                    onPrev: { [weak self] in self?.showVersion(v.index - 1) },
                                    onNext: { [weak self] in self?.showVersion(v.index + 1 < v.latest.history.count ? v.index + 1 : nil) })
            add(it, gap: 7)
        } else if !s.history.isEmpty {
            let n = s.versionCount
            let it = AICVersionItem(Self.versionText(index: n - 1, of: n, at: s.updatedAt, updated: true),
                                    canPrev: true, canNext: false,
                                    onPrev: { [weak self] in self?.showVersion(s.history.count - 1) }, onNext: {})
            add(it, gap: 7)
            versionItem = it
        } else if let t = s.updatedAt {
            let it = AICStampItem((s.version > 1 ? "更新于 " : "") + Self.stamp(t))
            add(it, gap: 7)
            stampItem = it
        }
        scheduleStampTick()

        if s.stale { for it in items[bodyStart...] { it.alphaValue = 0.42 } }
    }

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

    /// 右下角那行时间；还在半小时以内时每 20 秒看一眼要不要换字（只换这一行，不重画卡片）
    private var stampItem: AICStampItem?
    /// 现在这版、有以前的版本时右下角那行（时间跟着走：「3 分钟前」）
    private var versionItem: AICVersionItem?
    private var stampTimer: Timer?

    private func scheduleStampTick() {
        stampTimer?.invalidate()
        stampTimer = nil
        guard stampItem != nil || versionItem != nil, window != nil, let t = state?.updatedAt, Date().timeIntervalSince(t) < Self.stampRelativeWindow + 30 else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.stampTick() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        stampTimer = timer
    }

    private func stampTick() {
        guard let st = state, let t = st.updatedAt, window != nil, stampItem != nil || versionItem != nil else { stampTimer?.invalidate(); stampTimer = nil; return }
        if let it = stampItem {
            let text = (st.version > 1 ? "更新于 " : "") + Self.stamp(t)
            if it.text != text {
                it.text = text
                it.frame.size.height = it.measure(it.frame.width)      // 靠右：字变了重新排一下位置（高度不变）
            }
        } else if let it = versionItem {
            let n = st.versionCount
            let text = Self.versionText(index: n - 1, of: n, at: t, updated: true)
            if it.text != text {
                it.text = text
                it.frame.size.height = it.measure(it.frame.width)
            }
        }
        if Date().timeIntervalSince(t) >= Self.stampRelativeWindow + 30 { stampTimer?.invalidate(); stampTimer = nil }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stampTimer?.invalidate(); stampTimer = nil } else { stampTick(); scheduleStampTick() }
    }

    // MARK: 视图卡

    /// 视图卡的正文：积木 / 画布 / 只显示 alt（一次回复多出来的画布；只读且没查过的画布）。同一种就沿用（画布不重跑），换了新版交给它自己换
    private func viewBody(_ c: AICard, _ s: AICardState) -> AICViewItem? {
        guard let v = c.view else { return nil }
        let w = max(40, width - 32)
        if let cv = v.canvas, !s.canvasLimited, mode != .readOnly || s.canvasPassed.contains(cv.checkKey) {
            let passed = s.canvasPassed.contains(cv.checkKey)
            if let item = viewItem, let canvas = item.body as? AICanvasView {
                if canvas.spec != cv { canvas.load(cv, checked: passed) }
                return item
            }
            dropViewItem()
            let canvas = AICanvasView(spec: cv, width: w, checks: !passed)
            canvas.parksWhenHidden = true
            wire(canvas)
            viewItem = AICViewItem(canvas)
            return viewItem
        }
        let blocks = v.canvas != nil ? [] : v.blocks
        let alt = v.canvas != nil ? v.plainText : v.alt
        if let item = viewItem, let b = item.body as? AIViewBlocksView {
            if item.blocks != blocks || item.alt != alt { b.update(blocks: blocks, alt: alt); item.blocks = blocks; item.alt = alt }
            return item
        }
        dropViewItem()
        let bv = AIViewBlocksView(blocks: blocks, alt: alt, width: w)
        // 表格「还有 N 行」展开 / 收起：卡片跟着变高
        bv.onHeightChange = { [weak self] in self?.onTouch?(); self?.queueCanvasRefresh() }
        let item = AICViewItem(bv)
        item.blocks = blocks
        item.alt = alt
        viewItem = item
        return item
    }

    /// 以前那一版视图卡的正文：另做一份（不碰现在这版的 viewItem，画布不停、回来不重跑）；画布只显示 alt（旧版没查过）
    private func oldViewBody(_ c: AICard) -> AICViewItem? {
        guard let v = c.view else { return nil }
        let blocks = v.canvas != nil ? [] : v.blocks
        let alt = v.canvas != nil ? v.plainText : v.alt
        let bv = AIViewBlocksView(blocks: blocks, alt: alt, width: max(40, width - 32))
        bv.onHeightChange = { [weak self] in self?.queueCanvasRefresh() }
        let item = AICViewItem(bv)
        item.blocks = blocks
        item.alt = alt
        return item
    }

    private func dropViewItem() {
        (viewItem?.body as? AICanvasView)?.stop()
        viewItem?.removeFromSuperview()
        viewItem = nil
    }

    private func wire(_ canvas: AICanvasView) {
        canvas.onNeedsFix = { [weak self] r, round in self?.onCanvas?(.needsFix(r, round: round)) }
        canvas.onAct = { [weak self] id in
            guard let self else { return }
            // 用过的点开看（只读）、已过时的：画布里的按钮不再执行
            if self.mode == .readOnly || self.state?.stale == true || self.state?.dropped != nil {
                self.showCanvasNote("这张只能看了，画布里的按钮不再执行")
                return
            }
            self.onCanvas?(.act(id))
        }
        canvas.onBlockedAct = { [weak self, weak canvas] id in
            let declared = canvas?.spec.bridge[id] != nil
            self?.showCanvasNote(declared ? "已拦住：不是你点的，画布自己调了「\(id)」" : "已拦住：画布想做卡片里没声明的事（\(id)）")
            self?.onCanvas?(.blocked(id))
        }
        canvas.onRetry = { [weak self] in self?.onCanvas?(.retry) }
        canvas.onEnlarge = { [weak self] in self?.onCanvas?(.enlarge) }
        canvas.onShown = { [weak self, weak canvas] in if let canvas { self?.onCanvas?(.shown(canvas.spec)) } }
        canvas.onFailed = { [weak self] why in self?.onCanvas?(.failed(why)) }
        // 自检进度 / 没画成：标题旁的灰字、高度跟着变（下一轮再重画：可能正在重画里面）
        canvas.onStateChange = { [weak self] in self?.queueCanvasRefresh() }
        canvas.onHeightChange = { [weak self] in self?.queueCanvasRefresh() }
        // 在画布里按下 = 点了这张（看过）；按、拖、松开 = 指针在动（在操作）
        canvas.onInteract = { [weak self] type in
            guard let self else { return }
            if type == .leftMouseDown { self.onTouch?() }
            self.lastMoveReport = CACurrentMediaTime()
            self.onPointerMove?()
            self.onCanvas?(.interact)
        }
    }

    private func queueCanvasRefresh() {
        guard !canvasRefreshQueued else { return }
        canvasRefreshQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.canvasRefreshQueued = false
            self.snap = nil
            self.refresh()
            self.onHeightChange?()
        }
    }

    /// 画布下面一行小字（3 秒后收起）
    private func showCanvasNote(_ text: String) {
        let same = canvasBlockNote == text          // 页面一直调：只把收起的时间往后推，不反复重排
        canvasBlockNote = text
        blockNoteGen += 1
        let g = blockNoteGen
        if !same { refresh(); onHeightChange?() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.blockNoteGen == g else { return }
            self.canvasBlockNote = nil
            self.refresh()
            self.onHeightChange?()
        }
    }

    /// 视图卡的画布（没有 / 只显示 alt 时 nil）
    var canvasView: AICanvasView? { viewItem?.body as? AICanvasView }
    /// 视图卡的积木（测试用）
    var viewBlocksView: AIViewBlocksView? { viewItem?.body as? AIViewBlocksView }
    /// 画布下面那行「已拦住…」（测试用）
    var canvasNoteText: String? { canvasBlockNote }

    /// 停掉画布（卡片从栏里拿掉、关卡片时）
    func tearDown() { (viewItem?.body as? AICanvasView)?.stop() }

    /// 飞进「用过的」的静态图：cacheDisplay 画不出画布的网页（在另一个进程里画）→ 拍之前把画布最后一张截图盖上去
    override func snapshotImage() -> NSImage? {
        let c = viewItem?.superview === contentView ? canvasView : nil
        let covered = c?.beginSnapshot() ?? false
        defer { if covered { c?.endSnapshot() } }
        return super.snapshotImage()
    }

    /// 失败的是哪个按钮：最近按的那个；不知道就当底部的主按钮
    private func failedKey(_ c: AICard, _ s: AICardState) -> String? {
        guard s.failed != nil else { return nil }
        if let k = s.failedKey ?? lastFired ?? s.busy.sorted().first { return k }
        return c.actions.firstIndex { $0.style == .primary }.map { "a\($0)" }
    }

    /// quiet：了结了的那一行里剩下的按钮（接着办）照样能按，但画成只有字的那种（和原来的「不用了」一样），不比变淡的那一行还亮
    private func button(_ key: String, _ a: AICardAction, _ c: AICard, _ s: AICardState, quiet: Bool = false) -> AICButton {
        let ro = mode == .readOnly || viewing != nil     // 用过的点开看、翻到以前的一版：只能看
        let isBusy = s.busy.contains(key)
        let isDone = s.done.contains(key)
        let isFailed = failedKey(c, s) == key
        let isMissing = s.missing.contains(key)
        // TapKite 自己办的（tapkite://）办成了：按钮换成结果那句（✓ 已停用），不能再按 —— 再按就办两次了
        let link = s.links[key].flatMap { $0.kind == .failed ? nil : $0 }
        // 只凭记录画、要交回 Agent 的没人接：灰的、不能按（卡片底下写「到对话里继续」）
        let offline = sessionless && !canHandOff && AICardSet.needsAgent(a)
        let look: AICButton.Look
        let shown: String
        if isMissing {
            look = a.style == .primary ? .primary : a.style == .tertiary ? .tertiary : .normal
            shown = "找不到了"
        } else if isFailed {
            look = .failed
            shown = "重试"
        } else if isBusy {
            look = a.style == .primary ? .primary : a.style == .tertiary ? .tertiary : .normal
            shown = a.busy ?? "处理中…"
        } else if let link {
            // 「接着办」交出去了：那份对话在右上角接着办，画成在办的样子（蓝的 ↗），不是办完的 ✓、也不是取消
            look = link.kind == .done && AICardProtocol.resumeID(fromLink: a.url) != nil ? .handed : .done
            shown = link.line
        } else if isDone {
            look = .done
            shown = a.done ?? "好了"
        } else {
            look = quiet || a.style == .tertiary ? .tertiary : a.style == .primary ? .primary : .normal
            shown = a.title
        }
        let b = AICButton(title: a.title, shown: shown, symbol: a.icon, look: look, busy: isBusy && !isFailed)
        b.key = key
        let repeatable = (a.kind == .open && link == nil) || a.kind == .copy
        // 清单里每行的按钮各办各的：别的行在办不挡这一行；卡片级的按钮在办时整张卡都等着。
        // 只是去看、去拿的（打开目录 / 网址、复制、看对话）不改任何东西，别的按钮在办时照样能按——以前一起被禁掉，点了没反应
        let cardBusy = s.busy.contains { !$0.hasPrefix("r") }
        let free = AICardSet.looksOnly(a) ? !isBusy : key.hasPrefix("r") ? !cardBusy && !isBusy : s.busy.isEmpty
        let spent = link != nil || (isDone && !repeatable)
        b.enabled = !ro && !isMissing && !offline && (isFailed || (free && !spent))
        b.dim = ro || isMissing || offline
        if offline { b.toolTip = "到对话里继续" }
        b.onPress = { [weak self] in self?.fire(key) }
        return b
    }

    private func fire(_ key: String) {
        guard let card, let a = card.action(for: key) else { return }
        // 「失败的是哪个按钮」认最近按的那个：只是去看的不算（在办的那个没办成，不能算到「打开目录」头上）
        if !AICardSet.looksOnly(a) { lastFired = key }
        onAction?(key, a)
    }

    /// 点了 TapKite 自己办成的那件旁边的「撤销」：交出去的还是原来那个按钮的 key，带上撤销地址（外壳 / AICardSet 交给 AICardLinks）
    private func fireUndo(_ key: String, _ m: AICardLinkMark) {
        guard let u = m.undo else { return }
        onAction?(key, AICardAction(title: "撤销", kind: .open, style: .tertiary, url: u, busy: "撤销中…", done: "已撤销",
                                    icon: "arrow.uturn.backward", tapkite: .undoLink))
    }

    /// 清单 / 对象卡的一行按状态怎么画：TapKite 自己办成的按钮从右边拿掉、换成行里的一句结果（能撤销的后面跟「撤销」），
    /// 了结了的那一行变淡、标题划掉；没办成的按钮照旧，行里写原因。别的按钮（接着办）照常
    private func rowLook(_ i: Int, _ r: AICardRow, _ c: AICard, _ s: AICardState) -> AICRowLook {
        let ro = mode == .readOnly || viewing != nil
        let settled = s.rowSettled(i)
        let dismissedRow = Self.dismissed(r.actions.enumerated().map { ("r\(i):\($0.offset)", $0.element) }, s)
        var buttons: [AICButton] = [], notes: [AICRowNote] = []
        for (j, a) in r.actions.enumerated() {
            let key = "r\(i):\(j)"
            if let m = s.links[key], m.kind != .failed {
                let undo: (() -> Void)? = m.undo != nil && !ro ? { [weak self] in self?.fireUndo(key, m) } : nil
                notes.append(AICRowNote(m.line, kind: .done, undo: undo, undoBusy: s.busy.contains(key)))
                if let f = m.undoFailed { notes.append(AICRowNote(f, kind: .failed)) }
                continue
            }
            buttons.append(dismissedRow ? cancelledButton(key, a, c, s) : button(key, a, c, s, quiet: settled))
            if let m = s.links[key], m.kind == .failed { notes.append(AICRowNote(m.line, kind: .failed)) }
        }
        return AICRowLook(row: r, buttons: buttons, settled: settled, notes: notes)
    }

    /// 「不用了」办成了：这几个按钮里有一个 tapkite://dismiss/ 的、而且了结了这件（「再跑一次」「停用」这类也了结，但不是取消，不算）
    static func dismissed(_ actions: [(key: String, action: AICardAction)], _ s: AICardState) -> Bool {
        actions.contains { s.links[$0.key]?.kind == .settled && AICardProtocol.dismissID(fromLink: $0.action.url) != nil }
    }

    /// 取消了的卡 / 行里别的按钮：只剩字、灰掉、不能按（接着办、去拍板都是，不再是白底的主按钮）；只有字的导航（不起眼的「打开对话」）
    /// 照旧能点、本来就淡；了结这件的那个按钮换成了结果那句（旁边的「撤销」另画，照旧能按）
    private func cancelledButton(_ key: String, _ a: AICardAction, _ c: AICard, _ s: AICardState) -> AICButton {
        if let m = s.links[key], m.kind != .failed { return button(key, a, c, s) }
        if a.kind == .open && a.style == .tertiary { return button(key, a, c, s, quiet: true) }
        let b = button(key, a, c, s, quiet: true)
        b.enabled = false
        b.dim = true
        b.toolTip = "已经点了「不用了」；要接着办先点「撤销」"
        return b
    }

    /// 顶上那条：撤回 →「这张撤回了：原因 · 收起」；新版 →「有更新：第一处新值（等 N 处）· 换上」
    private func pendingBar(_ s: AICardState) -> AICUpdateBarItem? {
        let text: String, action: String
        if let why = s.pendingDrop {
            text = "这张撤回了：" + why
            action = "收起"
        } else if s.pendingCard != nil {
            let first = s.pendingChanges.first?.new ?? "内容变了"
            text = "有更新：" + first + (s.pendingChanges.count > 1 ? " 等 \(s.pendingChanges.count) 处" : "")
            action = "换上"
        } else {
            return nil
        }
        return AICUpdateBarItem(text: text, action: action) { [weak self] in self?.onApplyPending?() }
    }

    /// 蓝点：没看过、没撤回、没过时才有；看过时散开淡掉（照稿里 lvAnim）
    private func updateDot(fade: Bool) {
        let show = unseen && state?.dropped == nil && state?.stale != true
        if !show && fade && !unseenDot.isHidden && !AIMotion.reduceMotion, let host = layer {
            let d = CALayer()
            d.frame = unseenDot.frame
            d.backgroundColor = AIC.blue.cgColor
            d.cornerRadius = 3
            d.shadowColor = AIC.blue.cgColor
            d.shadowOpacity = 0.9
            d.shadowRadius = 4
            d.shadowOffset = .zero
            d.opacity = 0
            host.addSublayer(d)
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 1
            o.toValue = 0
            let sc = CABasicAnimation(keyPath: "transform.scale")
            sc.fromValue = 1
            sc.toValue = 2.4
            let g = CAAnimationGroup()
            g.animations = [o, sc]
            g.duration = 0.56
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setCompletionBlock { d.removeFromSuperlayer() }
            d.add(g, forKey: "seen")
            CATransaction.commit()
        }
        unseenDot.isHidden = !show
    }

    /// 左上角蓝点现在看不看得见（测试用）
    var showsUnseenDot: Bool { !unseenDot.isHidden }

    /// 顶上那条现在写的字（测试用；没有时 nil）
    var pendingBarText: String? { items.compactMap { $0 as? AICUpdateBarItem }.first?.text }

    /// 卡片上的按钮 / 选项 / 小标签被按下（它们自己接 mouseDown）
    fileprivate func reportTouch() { onTouch?() }

    override func mouseEntered(with event: NSEvent) {
        guard !hovering else { return }
        hovering = true
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard hovering else { return }
        hovering = false
        onHover?(false)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let now = CACurrentMediaTime()
        guard now - lastMoveReport >= 0.2 else { return }
        lastMoveReport = now
        onPointerMove?()
    }

    /// 自动重试那行小字（测试用；没有时 nil）
    var retryNoteText: String? { items.compactMap { $0 as? AICNoteItem }.first?.text }

    /// 清单第 i 行的灰字是不是折着（测试用：nil = 放得下、不用折）
    func rowFolded(_ i: Int) -> Bool? {
        _ = layoutItems(contentWidth)
        return items.compactMap { $0 as? AICRowsItem }.first?.folded(i)
    }
    /// 点清单第 i 行的「展开全文 / 收起」（测试用）
    func toggleRowFold(_ i: Int) { localChange { openRows.formSymmetricDifference([i]) } }
    /// 画了键值那几行（测试用）
    var showsKV: Bool { items.contains { $0 is AICKVItem } }

    private func diffText(_ spans: [AICardDiffSpan]) -> NSAttributedString {
        let t = NSMutableAttributedString()
        let f = AIC.font(12.5)
        for sp in spans {
            switch sp {
            case .same(let s): t.append(AIC.text(s, f, AIC.t2, wrap: true, lineHeight: 1.65))
            case .del(let s): t.append(AIC.text(s, f, AIC.red, wrap: true, lineHeight: 1.65, strike: AIC.red.withAlphaComponent(0.6)))
            case .ins(let s):
                var a = AIC.attrs(f, AIC.green, wrap: true, lineHeight: 1.65)
                a[.backgroundColor] = AIC.green.withAlphaComponent(0.13)
                t.append(NSAttributedString(string: s, attributes: a))
            }
        }
        return t
    }

    // MARK: 点击与长按（随航触摸转过来的也是鼠标事件）

    override func mouseDown(with event: NSEvent) {
        downAt = convert(event.locationInWindow, from: nil)
        // 点在卡片上（标题那行是收起 / 展开、摞起那行是翻页，不算）= 看过
        if let p = downAt, !headerHit(p), !accessoryHit(p) { onTouch?() }
        longFired = false
        longTimer?.invalidate()
        let t = Timer(timeInterval: Self.longPressDelay, repeats: false) { [weak self] _ in self?.longPressTimerFired() }
        RunLoop.main.add(t, forMode: .common)
        longTimer = t
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downAt else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - d.x, p.y - d.y) > Self.longPressSlop {
            longTimer?.invalidate()
            longTimer = nil
            downAt = nil       // 挪开了：既不算长按也不算点击
        }
    }

    override func mouseUp(with event: NSEvent) {
        longTimer?.invalidate()
        longTimer = nil
        let start = downAt
        downAt = nil
        if longFired { longFired = false; return }      // 长按已经触发：这次点击吞掉
        guard start != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if headerHit(p) { onToggleCollapse?() }
    }

    private func longPressTimerFired() {
        longTimer = nil
        guard downAt != nil, onLongPress != nil else { return }
        longFired = true
        flash()
        onLongPress?()
    }

    /// 全屏层转来的长按（随航触摸）：全屏层已经等过一次长按，这里不再等 0.48 秒，直接按长按处理。
    /// 点在按钮、选项那行、小标签上（这些自己处理按下）返回 false
    func performLongPress(atWindowPoint wp: NSPoint) -> Bool {
        guard onLongPress != nil, state?.dropped == nil, let sv = superview else { return false }
        guard let hit = hitTest(sv.convert(wp, from: nil)) else { return false }
        var v: NSView? = hit
        while let cur = v, cur !== self {
            if let t = cur as? AICTap, t.onPress != nil { return false }
            if cur === headerAccessory { return false }
            v = cur.superview
        }
        longTimer?.invalidate()
        longTimer = nil
        downAt = nil
        flash()
        onLongPress?()
        return true
    }

    /// 点在 headerAccessory（摞起那行）上
    private func accessoryHit(_ p: NSPoint) -> Bool {
        guard let a = headerAccessory, a.superview != nil else { return false }
        return a.convert(a.bounds, to: self).contains(p)
    }

    /// 点在标题那行上（收起时整张都算）
    private func headerHit(_ p: NSPoint) -> Bool {
        guard collapsible, mode != .readOnly, state?.dropped == nil, bounds.contains(p) else { return false }
        let top = insets.top + accessoryOffset
        if headerAccessory != nil && p.y < top - 4 { return false }
        if mode == .collapsed { return true }
        // 标题那行（顶上有「有更新」那条时它在下面）
        if let h = header, h.superview != nil {
            let hf = h.convert(h.bounds, to: self)
            return p.y >= hf.minY - 4 && p.y <= hf.maxY + 6
        }
        return p.y <= top + AICHeaderItem.rowHeight + 6
    }
}

// MARK: - 一组卡（只凭对话记录画：不用开对话卡片、不用接回会话）

/// 这份对话记录现在有一轮在跑（交给 Agent 的那一步在办）：一组卡顶上一行转圈 +「正在办：…」。数据从哪来由上层定
struct AICardSetActivity: Equatable {
    var running: Bool
    /// 当前这一步的一句话（「采用技能草稿」）；nil = 只写「正在办」
    var step: String?
}

/// 一组卡竖着排：只拿 AICardSet 的卡片和状态来画、把点击交出去（设置页里看日报 / 汇报；离屏测试）。
/// - TapKite 自己办的（tapkite:// 和「撤销」）：AICardSet.press —— 和对话卡片同一个入口，办完状态变了这里重画；
///   同一份记录在别处（开着的对话卡片）点了，AICardSet 收到通知，这里也重画
/// - 要交回 Agent 的：AICardSet.handOff → 这一组的 exit（设置里的日报页交给 RecordConversations.driver）或 AICardSet.agentExit；
///   接了按钮转圈「在办」，没接的原因写在那张卡下面；没人接时这类按钮是灰的、卡片底下「到对话里继续」（AICardView.sessionless）
/// - 打开、复制：onLocal（上层照对话卡片的办法做：AgentCardShell.classifyOpen / performOpen、复制）
/// - 状态变了要写回对话记录：接 onStateChange（AICardSet.storing(into:rounds:) → History.setCardStates）。
///   这个视图接管了 set.onChange（原来设的照样调）
/// - activity：这份记录有一轮在跑时顶上一行「正在办：…」；记录更新了，上层调 set.replace(cards:records:)，这里跟着重画
final class AICardSetView: NSView {
    let cards: AICardSet
    /// 宽度能改（设置页的右栏随窗口变宽变窄）：每张卡跟着改、重新排
    var width: CGFloat {
        didSet {
            guard width != oldValue else { return }
            for v in views.values { v.width = width }
            updateActivity()
            layoutCards()
        }
    }
    /// 只画这组里的哪几张（nil = 全画）。同一个 AICardSet 可以分给几个视图各画一部分（设置页按「要你接着办的 / 整理改了什么 / 清单」分开排），
    /// 状态、点击、写回还是同一份
    var include: ((AICard) -> Bool)? { didSet { reload() } }
    var spacing: CGFloat = 12 { didSet { if spacing != oldValue { layoutCards() } } }
    var activity: AICardSetActivity? { didSet { if activity != oldValue { reload() } } }
    var onLocal: ((_ card: String, _ key: String, _ action: AICardAction) -> Void)?
    var onStateChange: (() -> Void)?
    var onHeightChange: (() -> Void)?
    private var views: [String: AICardView] = [:]
    private var activityBlock: AIGlassBlock?
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    init(set: AICardSet, width: CGFloat = 380) {
        cards = set
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        let prev = set.onChange
        set.onChange = { [weak self] in
            prev?()
            self?.reload()
            self?.onStateChange?()
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 一张卡的视图（测试用）
    func view(for id: String) -> AICardView? { views[id] }

    /// 按 AICardSet 现在的卡片和状态重画（卡片没变的视图留着，只 update）
    func reload() {
        let shown = self.shown
        let ids = Set(shown.map(\.id))
        for (id, v) in views where !ids.contains(id) { v.tearDown(); v.removeFromSuperview(); views[id] = nil }
        let canHandOff = cards.handOffAvailable
        for c in shown {
            guard let st = cards.state(c.id) else { continue }
            let v = views[c.id] ?? make(c.id)
            v.sessionless = true
            v.canHandOff = canHandOff
            v.update(card: c, state: st)
        }
        updateActivity()
        layoutCards()
    }

    /// 这个视图画的那几张（按 AICardSet 的先后）
    var shown: [AICard] { include.map { f in cards.cards.filter(f) } ?? cards.cards }

    private func make(_ id: String) -> AICardView {
        let v = AICardView(width: width)
        v.collapsible = false
        v.onAction = { [weak self] key, a in self?.tap(id, key, a) }
        v.onHeightChange = { [weak self] in self?.layoutCards() }
        addSubview(v)
        views[id] = v
        return v
    }

    private func tap(_ id: String, _ key: String, _ a: AICardAction) {
        if cards.press(id, key: key, action: a) { return }
        if AICardSet.needsAgent(a) { cards.handOff(id, key: key, action: a); return }
        onLocal?(id, key, a)
    }

    private func updateActivity() {
        guard let a = activity, a.running else {
            activityBlock?.removeFromSuperview()
            activityBlock = nil
            return
        }
        let b = activityBlock ?? AIGlassBlock(frame: NSRect(x: 0, y: 0, width: width, height: 38))
        b.insets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        b.radius = 19
        b.contentView.subviews.forEach { $0.removeFromSuperview() }
        let spin = AICSpinner()
        spin.frame = NSRect(x: 0, y: 2.5, width: 13, height: 13)
        let text = AICText(AIC.text("正在办" + (a.step.map { "：" + $0 } ?? ""), AIC.font(12.5, .medium), AIC.t2))
        let s = text.naturalSize
        text.frame = NSRect(x: 21, y: AIC.px((18 - s.height) / 2), width: min(s.width, width - 28 - 21), height: s.height)
        b.contentView.addSubview(spin)
        b.contentView.addSubview(text)
        b.setAccessibilityElement(true)
        b.setAccessibilityRole(.staticText)
        b.setAccessibilityValue(text.text.string)
        if b.superview == nil { addSubview(b) }
        activityBlock = b
    }

    private func layoutCards() {
        var y: CGFloat = 0
        if let b = activityBlock {
            b.frame = NSRect(x: 0, y: 0, width: width, height: 38)
            y = 38 + spacing
        }
        for c in shown {
            guard let v = views[c.id] else { continue }
            let h = v.fittingSize.height
            v.frame = NSRect(x: 0, y: y, width: width, height: h)
            y += h + spacing
        }
        let total = max(0, y - spacing)
        let changed = total != contentHeight
        contentHeight = total
        setFrameSize(NSSize(width: width, height: total))
        invalidateIntrinsicContentSize()
        if changed { onHeightChange?() }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: contentHeight) }
}

// MARK: - 用过的

/// 「用过的」里的一行
struct AIUsedItem: Equatable {
    var id: String
    var title: String
    /// 用完那一行字（「约了 周四 11/27 15:00」）；没有就写「用过了」
    var line: String?
    /// 撤回原因：有 = 撤回了（不能点开）
    var dropped: String?
    var stale = false
    /// 你点了「忽略」的决策卡（行首不是绿 ✓，是灰的 –；照样能点开看）
    var ignored = false
    /// 这件事结束了（行首是灰的 ✓、标题变淡；照样能点开看原卡）
    var ended = false

    init(id: String, title: String, line: String? = nil, dropped: String? = nil, stale: Bool = false, ignored: Bool = false, ended: Bool = false) {
        self.ended = ended
        self.id = id
        self.title = title
        self.line = line
        self.dropped = dropped
        self.stale = stale
        self.ignored = ignored
    }

    /// 从卡片和状态取：那一行字 = usedLine，没有就用按过的按钮的 done
    init(card: AICard, state: AICardState) {
        var line = state.usedLine
        if line == nil, let p = state.picked, card.options.indices.contains(p.option),
           card.options[p.option].actions.indices.contains(p.action) {
            let a = card.options[p.option].actions[p.action]
            line = a.done ?? a.title
        }
        if line == nil, let k = state.done.sorted().first, let a = card.action(for: k) { line = a.done ?? a.title }
        // 已过时：被更正卡顶掉的写「后来有更正」（前面带上当时做了什么）；拍过板以后又撤回的写撤回原因
        if state.stale { line = state.staleNote ?? ((line.map { $0 + " · " } ?? "") + "后来有更正") }
        if state.ignored && !state.stale { line = card.isDecision ? "忽略了" : "关掉了" }
        if state.ended && !state.stale { line = "已结束" + (state.usedLine.map { $0.isEmpty || $0 == "已结束" ? "" : " · " + $0 } ?? "") }
        self.init(id: card.id, title: card.title, line: line, dropped: state.dropped, stale: state.stale, ignored: state.ignored, ended: state.ended)
    }
}

/// 「用过的」里的一行：✓ + 标题 + 那一行字 + 箭头（点开看原卡）；撤回了的不能点
final class AIUsedRowView: NSView {
    static let height: CGFloat = 32
    var onPress: (() -> Void)? { didSet { tap.onPress = item.dropped == nil ? onPress : nil } }
    let item: AIUsedItem
    /// 原卡正点开着：箭头朝上
    var isOpen = false { didSet { if isOpen != oldValue { chevron?.image = AIC.symbol(isOpen ? "chevron.up" : "chevron.down", 11, .semibold) } } }

    private let tap: AICTap
    private let lead: NSView
    private let title: AICText
    private let staleTag: AICBadge?
    private let line: AICText
    private let chevron: AICImage?

    override var isFlipped: Bool { true }

    init(item: AIUsedItem) {
        self.item = item
        let dropped = item.dropped != nil
        tap = AICTap(label: dropped ? nil : item.title)
        if dropped {
            lead = AICBadge("撤回了", .outline)
        } else {
            let c = AICFlipped()
            c.wantsLayer = true
            c.layer?.cornerRadius = 9
            c.layer?.backgroundColor = (item.ignored || item.ended ? NSColor(white: 1, alpha: 0.1) : AIC.green.withAlphaComponent(0.16)).cgColor
            let ck = item.ignored ? AICImage(symbol: "minus", size: 8.5, weight: .bold, color: AIC.t2)
                : AICImage(symbol: "checkmark", size: 8.5, weight: .bold, color: item.ended ? AIC.t2 : AIC.green)
            ck.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
            c.addSubview(ck)
            lead = c
        }
        title = AICText(dropped ? AIC.text(item.title, AIC.font(12.5, .medium), AIC.t2, strike: NSColor(white: 1, alpha: 0.4))
                                : AIC.text(item.title, AIC.font(12.5, .medium), item.ended ? AIC.t2 : AIC.t1))
        staleTag = item.stale && !dropped ? AICBadge("已过时", .outline) : nil
        let text = item.dropped ?? item.line ?? (item.stale ? "后来有更正" : "用过了")
        line = AICText(AIC.text(text, AIC.font(12.5), AIC.t3))
        chevron = dropped ? nil : AICImage(symbol: "chevron.down", size: 11, weight: .semibold, color: AIC.t3)
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: Self.height))
        tap.layer?.cornerRadius = 12
        tap.hoverColor = NSColor(white: 1, alpha: 0.05)
        tap.pressColor = NSColor(white: 1, alpha: 0.09)
        if !dropped { tap.setAccessibilityValue(line.text.string) }
        addSubview(tap)
        tap.addSubview(lead)
        tap.addSubview(title)
        if let staleTag { tap.addSubview(staleTag) }
        tap.addSubview(line)
        if let chevron { tap.addSubview(chevron) }
        if dropped {
            tap.setAccessibilityElement(true)
            tap.setAccessibilityRole(.staticText)
            tap.setAccessibilityValue("撤回了 \(item.title) \(text)")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 绿一下（飞进来落地；减弱动态效果时代替飞的动画）
    func flashGreen() {
        let a = CABasicAnimation(keyPath: "backgroundColor")
        a.fromValue = AIC.green.withAlphaComponent(0.22).cgColor
        a.toValue = NSColor.clear.cgColor
        a.duration = AIMotion.flashRow
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        AIMotion.layer(tap)?.add(a, forKey: "flash")
    }

    override func layout() {
        super.layout()
        tap.frame = bounds
        let H = bounds.height, w = bounds.width
        var x: CGFloat = 8
        if let b = lead as? AICBadge {
            b.frame = NSRect(x: x, y: AIC.px((H - b.height) / 2), width: b.preferredWidth, height: b.height)
            x += b.preferredWidth + 9
        } else {
            lead.frame = NSRect(x: x, y: AIC.px((H - 18) / 2), width: 18, height: 18)
            x += 18 + 9
        }
        let right = chevron == nil ? w - 8 : w - 8 - 15 - 9
        chevron?.frame = NSRect(x: w - 8 - 15, y: AIC.px((H - 15) / 2), width: 15, height: 15)
        let ts = title.size(max(40, (w - 16) * 0.48))
        title.frame = NSRect(x: x, y: AIC.px((H - ts.height) / 2), width: ts.width, height: ts.height)
        x += ts.width + 9
        if let staleTag {
            staleTag.frame = NSRect(x: x - 2, y: AIC.px((H - staleTag.height) / 2), width: staleTag.preferredWidth, height: staleTag.height)
            x += staleTag.preferredWidth + 7
        }
        let ls = line.size(max(0, right - x))
        line.frame = NSRect(x: x, y: AIC.px((H - ls.height) / 2), width: ls.width, height: ls.height)
        line.isHidden = right - x < 16
    }
}

/// 卡片栏底下的「用过的 · N」：一次性的卡用完收成一行
final class AIUsedSectionView: AIGlassBlock {
    var width: CGFloat {
        didSet { if width != oldValue { invalidateIntrinsicContentSize(); needsLayout = true } }
    }
    /// 点一行：看原卡（只读）
    var onOpen: ((String) -> Void)?
    /// 正点开看原卡的那一行
    var openID: String? { didSet { rows.forEach { $0.isOpen = $0.item.id == openID } } }
    private(set) var items: [AIUsedItem] = []

    private let head = AICText()
    private var rows: [AIUsedRowView] = []

    init(width: CGFloat = 380) {
        self.width = width
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        insets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        feather = CGSize(width: 20, height: 12)
        contentView.addSubview(head)
        measureContent = { [weak self] w in self?.layoutRows(w) ?? 0 }
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel("用过的")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func update(items: [AIUsedItem]) {
        guard items != self.items || head.text.length == 0 else { return }
        self.items = items
        rows.forEach { $0.removeFromSuperview() }
        head.text = AIC.text("用过的 · \(items.count)", AIC.font(11.5), AIC.t3)
        rows = items.map { it in
            let r = AIUsedRowView(item: it)
            r.isOpen = it.id == openID
            r.onPress = { [weak self] in self?.onOpen?(it.id) }
            contentView.addSubview(r)
            return r
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: fittingHeight(forWidth: width)) }
    override var fittingSize: NSSize { intrinsicContentSize }

    override func layoutContent() { _ = layoutRows(contentView.bounds.width) }

    /// 某一行在本块坐标里的位置（飞进来的落点）
    func rowRect(for id: String) -> NSRect? {
        guard let r = rows.first(where: { $0.item.id == id }) else { return nil }
        return convert(r.frame, from: contentView)
    }

    /// 那一行绿一下
    func flashRow(_ id: String) { rows.first { $0.item.id == id }?.flashGreen() }

    private func layoutRows(_ w: CGFloat) -> CGFloat {
        let hs = head.naturalSize
        head.frame = NSRect(x: 8, y: 2, width: min(hs.width, w - 16), height: hs.height)
        var y = 2 + hs.height + 3
        for r in rows {
            r.frame = NSRect(x: 0, y: y, width: w, height: AIUsedRowView.height)
            y += AIUsedRowView.height
        }
        return y
    }
}

// MARK: - 开合（卡片收起 / 展开、选项展开、往前 N 轮、过程块）

/// 审阅页 #motion：高度 / 位置 340ms ease-out，新出来的内容淡入、收起的内容淡出，箭头转半圈；减弱动态效果：只淡入淡出（150ms），不挪不转
extension AIMotion {
    /// 块换位置 / 高度：340ms ease-out。在动画里当场排一遍块里的几层（毛玻璃、黑色核心、描边、内容区），玻璃跟着块一起长高 / 变矮；
    /// 块里的内容先按最终位置排好（新出来的东西不会从左上角长出来），玻璃没长到的地方裁掉 —— 和网页里 overflow:hidden 的高度过渡一样。
    /// 只设 frame（不在动画里排子视图）的话，系统只动块本身的图层，里面几层一下子就是新高度：展开时直接盖住下面的块，看着就是一跳
    static func animateFrame(_ v: NSView, to f: NSRect, duration: CFTimeInterval = resize) {
        if let g = v as? AIGlassBlock, abs(g.frame.width - f.width) < 0.5 { g.layoutContent() }
        let resized = v.frame.size != f.size
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = easeOut
            ctx.allowsImplicitAnimation = true
            v.frame = f
            if resized { v.needsLayout = true }
            v.layoutSubtreeIfNeeded()
        }
    }

    /// 块里的一项从旧位置 / 大小动到现在的（现在的已经排好；340ms ease-out）
    static func move(_ v: NSView, from old: NSRect) {
        let new = v.frame
        guard old != new, !reduceMotion, layer(v) != nil else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            ctx.allowsImplicitAnimation = false
            v.frame = old
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = resize
            ctx.timingFunction = easeOut
            ctx.allowsImplicitAnimation = true
            v.frame = new
        }
    }

    /// 展开时新出来的内容淡入（等高度先动一点）
    static func fadeIn(_ v: NSView, delay: CFTimeInterval = 0.06) {
        guard let l = layer(v) else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = reduceMotion ? reducedFade : switchNormal
        a.timingFunction = easeOut
        a.beginTime = CACurrentMediaTime() + (reduceMotion ? 0 : delay)
        a.fillMode = .backwards
        l.add(a, forKey: "openFade")
    }

    /// 收起时拿掉的内容：原处留一张它的静态图淡出（块变矮时被玻璃裁掉），真的视图马上拿掉
    /// （静态图不接点击、读屏不念，收起后马上找按钮也找不到旧的）
    /// within：只有露在这一块里（host 的坐标，一般是滚动区露出来的那一块）的才留静态图、也只拍露出来的那一截；
    /// 看不见的不拍（几百行的列表每行拍一张要几百毫秒）。remove = false：真的视图留着，调用方自己藏起来下次再用
    static func fadeOut(_ views: [NSView], in host: NSView, within visible: NSRect? = nil, remove: Bool = true) {
        for v in views {
            defer { if remove { v.removeFromSuperview() } }
            guard v.superview === host, v.frame.width > 0, v.frame.height > 0, !v.isHidden, v.alphaValue > 0.01 else { continue }
            var part = v.frame
            if let visible {
                part = v.frame.intersection(visible)
                guard !part.isNull, part.width > 0, part.height > 0 else { continue }
            }
            guard let img = snapshot(v, rect: v.convert(part, from: host)) else { continue }
            fadeOut(img, frame: part, in: host, above: v)
        }
    }

    /// 视图现在的样子：按图层已经画好的内容拍（cacheDisplay 在点击处理里重画会拍出空白）；没有图层时才用 cacheDisplay。
    /// rect：只拍这一块（视图自己的坐标）
    static func snapshot(_ v: NSView, rect: NSRect? = nil) -> NSImage? {
        let b = v.bounds
        let r = (rect ?? b).intersection(b)
        guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
        let scale = v.window?.backingScaleFactor ?? 2
        if let l = v.layer, let ctx = CGContext(data: nil, width: Int(ceil(r.width * scale)), height: Int(ceil(r.height * scale)), bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.scaleBy(x: scale, y: scale)
            // 只拍 r：整张图里 r 那一块挪到位图原点（top = r 的上边离整张图上边多远）
            let top = v.isFlipped ? r.minY - b.minY : b.maxY - r.maxY
            ctx.translateBy(x: b.minX - r.minX, y: r.height + top - b.height)
            // 翻转的视图：图层里 y 朝下，位图 y 朝上
            if v.isFlipped && !l.isGeometryFlipped { ctx.translateBy(x: 0, y: b.height); ctx.scaleBy(x: 1, y: -1) }
            l.render(in: ctx)
            if let cg = ctx.makeImage() { return NSImage(cgImage: cg, size: r.size) }
        }
        guard let rep = v.bitmapImageRepForCachingDisplay(in: r) else { return nil }
        v.cacheDisplay(in: r, to: rep)
        let img = NSImage(size: r.size)
        img.addRepresentation(rep)
        return img
    }

    /// 一张静态图放在 host 里 frame 处淡出，淡完拿掉（拿掉的整块用它自己的 snapshotImage）
    static func fadeOut(_ img: NSImage, frame: NSRect, in host: NSView, above: NSView? = nil) {
        let ghost = AIGhostView(frame: frame)
        ghost.image = img
        if let above, above.superview === host { host.addSubview(ghost, positioned: .above, relativeTo: above) } else { host.addSubview(ghost) }
        guard let l = layer(ghost) else { ghost.removeFromSuperview(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { ghost.removeFromSuperview() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 1
        a.toValue = 0
        a.duration = reduceMotion ? reducedFade : collapse
        a.timingFunction = easeIn
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        l.add(a, forKey: "closeFade")
        CATransaction.commit()
        // 兜底：显示器休眠时动画不推进
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { ghost.removeFromSuperview() }
    }

    /// 绕图层中心转 deg 度（视图的图层锚点在角上，和 centered 一样按锚点换算）
    static func rotated(_ deg: CGFloat, in l: CALayer) -> CATransform3D {
        let b = l.bounds
        let dx = b.width * (0.5 - l.anchorPoint.x), dy = b.height * (0.5 - l.anchorPoint.y)
        var t = CATransform3DMakeTranslation(dx, dy, 0)
        t = CATransform3DRotate(t, deg * .pi / 180, 0, 0, 1)
        return CATransform3DTranslate(t, -dx, -dy, 0)
    }

    /// 换了朝向的箭头从旧的朝向转半圈过来
    static func flipChevron(_ v: NSView) {
        guard !reduceMotion, v.bounds.width > 0, let l = layer(v) else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: rotated(180, in: l))
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = switchSlow
        a.timingFunction = easeOut
        l.add(a, forKey: "chevronFlip")
    }
}

/// 收起时留在原处淡出的静态图：不接点击、读屏不念。
/// 图直接放在图层的 contents 上（不用 NSImageView：它里面还有一层要排，刚放上去就碰上外面带动画的排版时会从 0 大小长出来，看着像没有）
final class AIGhostView: NSView {
    var image: NSImage? {
        didSet {
            layer?.contents = image.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        }
    }
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resize
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
