// AICardViewMorph.swift — 一张卡里的动效：开合时各项从旧位置动到新位置、翻页、升上来、按钮弹一下
import Cocoa
import QuartzCore

/// 卡片开合、一摞里翻页、拍板时的动效：只给已经排好的几项加动画，不改卡片内容
enum AICardViewMorph {
    /// 重画之前的一项
    typealias Old = (key: String, view: AICItem, frame: NSRect)

    /// 新旧两次里认「同一项」：标题那行、第几个选项、其余按种类数第几个
    static func itemKey(_ it: AICItem, in list: [AICItem]) -> String {
        if it is AICHeaderItem { return "h" }
        if let o = it as? AICOptionItem { return "o\(o.index)" }
        let t = type(of: it)
        let n = list.prefix { $0 !== it }.filter { type(of: $0) == t }.count
        return "\(t)#\(n)"
    }

    /// 开合：认得出的项从原来的位置 / 大小动到新的（选项的底色跟着长高变矮），新出来的淡入，拿掉的原处淡出，换了朝向的箭头转半圈；
    /// 整张卡的高度由外面（卡片栏）带着玻璃一起动（AIMotion.animateFrame）
    /// now 已经按新的样子排好
    static func morph(_ now: [AICItem], from before: [Old], in contentView: NSView) {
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
    static func slide(_ items: [AICItem], direction d: CGFloat) {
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
    static func fade(_ items: [AICItem], delay: CFTimeInterval) {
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
    static func rise(_ items: [AICItem]) {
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
    static func bounce(key: String, in contentView: NSView) {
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

    private static func allSubviews(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(allSubviews) }
}
