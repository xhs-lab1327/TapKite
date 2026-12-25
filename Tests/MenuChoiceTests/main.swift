// MenuChoiceTests — 菜单里点了不收起的选项行（Sources/MenuChoice.swift）
//   mkdir -p build && swiftc -O -swift-version 5 -target arm64-apple-macos14.0 Sources/MenuChoice.swift \
//     Tests/MenuChoiceTests/main.swift -o build/menu-choice-tests && ./build/menu-choice-tests [截图目录]
// 默认只跑不开窗口的检查：行的尺寸和系统的行对不对得上（用系统菜单自己报的大小去比）、勾那一栏留没留出来、
// 菜单开着时就地更新、点一下的回调；给了目录就把几种样子离屏画成图。
//   ./build/menu-choice-tests live [截图目录]
// 真开两个菜单各半秒左右（在主屏幕右下角，不用碰鼠标键盘）：同样内容的系统行和自绘行一格一格比像素、比位置；
// 往自绘行上点一下看菜单还开着、勾挪过去；全都没勾的菜单里系统的行有没有跟着留出勾那一栏。
import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

var passed = 0
var failed = 0
func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}
/// 尺寸是在 Retina 屏上量的。只有普通屏（1×）时系统的勾窄 1 点，系统那一行也跟着窄 1 点：那种机器上（比如 CI）允许差 1
let slack: CGFloat = (NSScreen.screens.map(\.backingScaleFactor).max() ?? 1) >= 2 ? 0 : 1
func near(_ a: CGFloat, _ b: CGFloat, _ name: String, line: Int = #line) {
    if abs(a - b) <= slack { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行，允许差 \(slack)）\n     实际：\(a)\n     期望：\(b)") }
}
func section(_ title: String, _ body: () -> Void) { print("▸ \(title)"); body() }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

final class Target: NSObject {
    var picks: [String] = []
    @objc func act(_ sender: NSMenuItem) { picks.append(sender.title) }
    @objc func other(_ sender: NSMenuItem) {}
}
let target = Target()

func native(_ title: String, on: Bool = false, subtitle: String? = nil, action: Selector? = #selector(Target.act(_:))) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
    i.target = target
    i.state = on ? .on : .off
    if let subtitle, #available(macOS 14.4, *) { i.subtitle = subtitle }
    return i
}
var picked: [String] = []
func choice(_ title: String, on: Bool = false, subtitle: String? = nil, onPick: ((NSMenuItem) -> Void)? = nil) -> NSMenuItem {
    let i = native(title, on: on, subtitle: subtitle)
    MenuChoice.keepOpen(i, onPick: onPick ?? { picked.append($0.title) })
    return i
}
func menu(_ items: [NSMenuItem]) -> NSMenu { let m = NSMenu(); items.forEach(m.addItem); return m }
func row(_ i: NSMenuItem) -> MenuChoiceRow { i.view as! MenuChoiceRow }

let args = Array(CommandLine.arguments.dropFirst())
let live = args.first == "live"
let shots = (live ? args.dropFirst().first : args.first).map { URL(fileURLWithPath: $0, isDirectory: true) }
if let shots { try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true) }

func bitmap(_ v: NSView) -> NSBitmapImageRep? {
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
    v.cacheDisplay(in: v.bounds, to: rep)
    return rep
}
func save(_ rep: NSBitmapImageRep?, _ name: String) {
    guard let shots, let data = rep?.representation(using: .png, properties: [:]) else { return }
    try? data.write(to: shots.appendingPathComponent(name + ".png"))
}

guard MenuChoice.supported else {
    print("这版系统上不换成自绘的行（MenuChoice.supported = false），没有可查的")
    exit(0)
}

section("尺寸和系统的行一样（用系统菜单自己报的大小比）") {
    let one = menu([native("Codex")]).size, two = menu([native("Codex"), native("Codex")]).size
    eq(two.height - one.height, MenuChoice.rowHeight, "系统的一行高")
    let sub1 = menu([native("自动", subtitle: "有订阅时优先用它")]).size
    let sub2 = menu([native("自动", subtitle: "有订阅时优先用它"), native("自动", subtitle: "有订阅时优先用它")]).size
    eq(sub2.height - sub1.height, MenuChoice.subtitleRowHeight, "系统带小字的一行高")

    eq(menu([choice("Codex")]).size.height, one.height, "一行自绘的菜单和一行系统的一样高")
    eq(menu([choice("自动", subtitle: "有订阅时优先用它")]).size.height, sub1.height, "带小字的也一样高")

    // 宽度：系统的行打了勾（留出了勾那一栏）时多宽，自绘的行就多宽
    for t in ["Codex", "回答问题：很长的一个模型名字 · 推理强度中", "说话", "A"] {
        near(menu([choice(t, on: true)]).size.width, menu([native(t, on: true)]).size.width, "「\(t)」和系统打了勾的那一行一样宽")
    }
    near(menu([choice("自动", on: true, subtitle: "有订阅时优先用这一个后端")]).size.width,
       menu([native("自动", on: true, subtitle: "有订阅时优先用这一个后端")]).size.width, "小字比标题长：一样宽")
    near(menu([choice("一个比小字长得多的标题在这里", on: true, subtitle: "短")]).size.width,
       menu([native("一个比小字长得多的标题在这里", on: true, subtitle: "短")]).size.width, "标题比小字长：一样宽")
    eq(row(choice("Codex")).frame.height, MenuChoice.rowHeight, "没小字：24 高")
    eq(row(choice("自动", subtitle: "x")).frame.height, MenuChoice.subtitleRowHeight, "有小字：36 高")
    let late = choice("自动")
    if #available(macOS 14.4, *) { late.subtitle = "后来才加上的一行很长很长的小字" }
    MenuChoice.refit(late)
    eq(row(late).frame.height, MenuChoice.subtitleRowHeight, "后加小字再 refit：长高")
    near(menu([late]).size.width, menu([native("自动", on: true, subtitle: "后来才加上的一行很长很长的小字")]).size.width, "后加小字再 refit：按小字的宽")
    near(MenuChoice.checkImage?.size.width ?? 0, MenuChoice.checkSize.width, "勾的图宽 13")
    eq(MenuChoice.checkImage?.size.height, MenuChoice.checkSize.height, "勾的图高 11")
}

section("勾那一栏：没打过勾的菜单系统不留，先让它留出来") {
    let plain = menu([native("Codex")])
    let w0 = plain.size.width
    let checked = menu([native("Codex", on: true)]).size.width
    check(checked > w0, "系统的行：打了勾的比没打勾的宽（这版系统按需留那一栏）")
    MenuChoice.reserveStateColumn(plain)
    eq(plain.size.width, checked, "reserveStateColumn 之后没勾的也按有那一栏排")
    eq(plain.numberOfItems, 1, "探路的那一项拿掉了")
    plain.removeAllItems(); plain.addItem(native("Codex"))
    eq(plain.size.width, checked, "清空重建之后还留着")

    // 全都没勾：自绘的行按有那一栏画，上下系统的行得跟着留
    let sub = menu([.sectionHeader(title: "长按说话"), choice("桌面"), native("手势指南…")])
    let top = menu([native("打开主窗口")])
    let parent = native("触控与手势", action: nil); parent.submenu = sub; top.addItem(parent)
    let before = top.size.width
    MenuChoice.settle(top)
    eq(top.size.width, before, "settle：没有选项行的那一层不动")
    eq(sub.size.width, menu([.sectionHeader(title: "长按说话"), native("桌面", on: true), native("手势指南…")]).size.width, "settle：有选项行的那一层留出来了")
    eq(sub.numberOfItems, 3, "settle 不留下多余的项")
}

section("点一下：回调带着这一项，菜单的事交给调用的人") {
    picked = []
    let i = choice("Codex")
    let r = row(i)
    r.setFrameSize(NSSize(width: 200, height: 24))
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 24), styleMask: .borderless, backing: .buffered, defer: true)
    w.contentView?.addSubview(r)
    func up(_ p: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    }
    r.mouseUp(with: up(NSPoint(x: 100, y: 12)))
    eq(picked, ["Codex"], "在这一行上松手：算点了")
    r.mouseUp(with: up(NSPoint(x: 100, y: 60)))
    eq(picked, ["Codex"], "按住挪到行外再松手：不算")
    i.isEnabled = false
    r.mouseUp(with: up(NSPoint(x: 100, y: 12)))
    eq(picked, ["Codex"], "停用的项：不算")
    i.isEnabled = true
    check(r.accessibilityPerformPress(), "辅助功能的「按下」也走同一条路")
    eq(picked, ["Codex", "Codex"], "按下算一次")
    eq(r.accessibilityLabel(), "Codex", "辅助功能读得到标题")
    check(r.acceptsFirstMouse(for: nil), "菜单不在前台也接第一下点击")
    r.removeFromSuperview()

    weak var gone: NSMenuItem?
    autoreleasepool { let t = choice("临时"); gone = t; _ = t.view }
    check(gone == nil, "行不抓着它那一项：菜单丢掉后一起放掉")
}

section("菜单开着时更新：种类没变的就地改，变了的那一层整层换") {
    func build(backend: String, model: String, efforts: [String], effort: String) -> NSMenu {
        let models = menu([.sectionHeader(title: "模型"), choice("默认", on: model == "默认"), choice("大", on: model == "大"), choice("小", on: model == "小")])
        if !efforts.isEmpty {
            models.addItem(.separator()); models.addItem(.sectionHeader(title: "推理强度"))
            for e in efforts { models.addItem(choice(e, on: e == effort)) }
        }
        let modelItem = native("回答问题：\(model)\(efforts.isEmpty ? "" : " · \(effort)")", action: nil); modelItem.submenu = models
        let ai = menu([.sectionHeader(title: "AI 后端"), choice("甲", on: backend == "甲", subtitle: backend == "甲" ? nil : "未登录"), choice("乙", on: backend == "乙"),
                       .separator(), .sectionHeader(title: "\(backend) 模型"), modelItem, native("设置…")])
        let aiItem = native("AI 助手：\(backend)", action: nil); aiItem.submenu = ai
        return menu([native("打开主窗口"), choice("启用", on: true), .separator(), aiItem])
    }
    let liveMenu = build(backend: "甲", model: "默认", efforts: ["低", "中"], effort: "中")
    MenuChoice.settle(liveMenu)
    let aiItem = liveMenu.items[3], ai = aiItem.submenu!
    let modelItem = ai.items[5], models = modelItem.submenu!
    let a = ai.items[1], b = ai.items[2]
    let modelRows = models.items

    // 换后端：同一层的勾挪过去，上一级的标题、分组标题跟着变，下一级菜单还是原来那个对象
    MenuChoice.reconcile(liveMenu, build(backend: "乙", model: "默认", efforts: ["低", "中"], effort: "中"))
    check(liveMenu.items[3] === aiItem && aiItem.submenu === ai, "第一层和「AI 助手」的子菜单没换对象")
    check(ai.items[1] === a && ai.items[2] === b, "后端那几行没换对象（鼠标底下那一行不跳）")
    eq(a.state, .off, "原来的勾去掉"); eq(b.state, .on, "新的打上勾")
    eq(aiItem.title, "AI 助手：乙", "上一级的标题跟着变")
    eq(ai.items[4].title, "乙 模型", "分组标题跟着变")
    eq(MenuChoice.subtitle(a), "未登录", "小字跟着加上")
    eq(row(a).frame.height, MenuChoice.subtitleRowHeight, "加了小字的那一行长高")
    check(ai.items[5] === modelItem && modelItem.submenu === models, "模型那一项和它的子菜单没换对象")

    // 换推理强度：开着的那一层就地改，上一级的「回答问题：…」跟着变
    MenuChoice.reconcile(liveMenu, build(backend: "乙", model: "默认", efforts: ["低", "中"], effort: "低"))
    check(zip(models.items, modelRows).allSatisfy { $0 === $1 }, "模型子菜单的行都没换对象")
    eq(models.items.filter { $0.state == .on }.map(\.title), ["默认", "低"], "勾在新的强度上")
    eq(modelItem.title, "回答问题：默认 · 低", "上一级的那一行跟着变")
    eq(MenuChoice.subtitle(a), "未登录", "别处的不受影响")

    // 换成没有推理强度的模型：这一层行数变了，整层换掉，但菜单对象还是它（开着的不会关）
    MenuChoice.reconcile(liveMenu, build(backend: "乙", model: "小", efforts: [], effort: ""))
    check(modelItem.submenu === models, "行数变了：子菜单对象还是原来那个")
    eq(models.items.map(\.title), ["模型", "默认", "大", "小"], "换成新的那几行")
    eq(models.items.filter { $0.state == .on }.map(\.title), ["小"], "勾在新的模型上")
    check(models.items.allSatisfy { $0.menu === models }, "新的行都挂在这个菜单上")
    eq(modelItem.title, "回答问题：小", "上一级的那一行跟着变")
    check(ai.items[1] === a, "别的层不跟着换")

    // 再换回有推理强度的：又是整层换
    MenuChoice.reconcile(liveMenu, build(backend: "乙", model: "大", efforts: ["低", "中", "高"], effort: "高"))
    eq(models.items.map(\.title), ["模型", "默认", "大", "小", "", "推理强度", "低", "中", "高"], "行数又变了：整层换")
    eq(models.size.width, { let m = build(backend: "乙", model: "大", efforts: ["低", "中", "高"], effort: "高"); MenuChoice.settle(m); return m.items[3].submenu!.items[5].submenu!.size.width }(), "整层换了之后和新建的一样宽")

    // 同样的行数、同一位置换了种类（选项行 ↔ 系统行、动作不同）：也整层换，不把不相干的两行当成一行改
    let x = menu([choice("甲"), native("乙")]), keep = x.items
    MenuChoice.reconcile(x, menu([native("甲"), choice("乙")]))
    check(x.items[0] !== keep[0] && x.items[1].view is MenuChoiceRow, "选项行和系统行对调：整层换")
    let y = menu([native("甲")]), y0 = y.items[0]
    MenuChoice.reconcile(y, menu([native("甲", action: #selector(Target.other(_:)))]))
    check(y.items[0] !== y0, "动作不一样：整层换")
    let z = menu([native("甲"), .separator(), native("乙")]), z0 = z.items
    let image = NSImage(size: NSSize(width: 4, height: 4))
    let fresh = menu([native("甲二"), .separator(), native("乙")]); fresh.items[2].image = image; fresh.items[0].representedObject = "v"; fresh.items[0].toolTip = "全文"
    MenuChoice.reconcile(z, fresh)
    check(zip(z.items, z0).allSatisfy { $0 === $1 }, "系统行之间：就地改")
    eq(z.items[0].title, "甲二", "标题"); eq(z.items[0].representedObject as? String, "v", "带的值"); eq(z.items[0].toolTip, "全文", "悬停的全文")
    check(z.items[2].image === image, "图标")
}

section("画出来的位置") {
    let i = choice("Codex", on: true)
    let r = row(i); r.setFrameSize(NSSize(width: 160, height: 24))
    eq(r.checkRect, NSRect(x: 12, y: 7, width: 13, height: 11), "勾：左 12，竖直居中（系统的在一行 24 里离底 6）")
    eq(r.textRect, NSRect(x: 30, y: 4, width: 160 - 28 - 14 - 4, height: 16), "字：文本框左 28 再让 2，上下各 4")
    let s = row(choice("自动", on: true, subtitle: "小字")); s.setFrameSize(NSSize(width: 160, height: 36))
    eq(s.checkRect, NSRect(x: 12, y: 13, width: 13, height: 11), "带小字：勾还是竖直居中（系统的离底 12）")
    eq(s.textRect, NSRect(x: 30, y: 3, width: 160 - 28 - 14 - 4, height: 30), "带小字：文本框上下各 3")

    // 画一下：没勾的那一行勾的位置是空的，有勾的不空；选中时铺了底色
    func ink(_ rep: NSBitmapImageRep?, _ rect: NSRect) -> Int {
        guard let rep else { return -1 }
        let k = CGFloat(rep.pixelsWide) / rep.size.width
        var n = 0
        for py in Int(rect.minY * k)..<Int(rect.maxY * k) { for px in Int(rect.minX * k)..<Int(rect.maxX * k) where (rep.colorAt(x: px, y: py)?.alphaComponent ?? 0) > 0.2 { n += 1 } }
        return n
    }
    let on = bitmap(r); save(on, "row-checked")
    check(ink(on, r.checkRect) > 20, "打了勾：勾那里有东西")
    check(ink(on, r.textRect) > 50, "字画出来了")
    eq(ink(on, NSRect(x: 0, y: 0, width: 12, height: 24)), 0, "没选中：没有底色")
    let off = row(choice("Codex")); off.setFrameSize(NSSize(width: 160, height: 24))
    let offBits = bitmap(off); save(offBits, "row-unchecked")
    eq(ink(offBits, off.checkRect), 0, "没打勾：勾那里是空的")
    r.forceHighlight = true
    let lit = bitmap(r); save(lit, "row-highlighted")
    check(ink(lit, NSRect(x: 6, y: 2, width: 5, height: 20)) > 0, "选中：铺了底色")
    eq(ink(lit, NSRect(x: 0, y: 0, width: 4, height: 24)), 0, "选中的底色左边缩进 5")
    s.forceHighlight = true
    save(bitmap(s), "row-subtitle-highlighted")
    s.forceHighlight = nil
    save(bitmap(s), "row-subtitle")
}

// MARK: 真开菜单

func each(_ v: NSView, _ f: (NSView) -> Void) { f(v); v.subviews.forEach { each($0, f) } }
func named(_ v: NSView) -> String { String(describing: type(of: v)) }
/// 开着的菜单里每一行：这一行在窗口里的位置、文本框和勾的位置、是不是自绘的
struct LiveRow { var frame: NSRect; var text: NSRect?; var title: String; var check: NSRect?; var custom: MenuChoiceRow?; var view: NSView }
func liveRows() -> [LiveRow] {
    var out: [LiveRow] = []
    for w in NSApp.windows where w.isVisible {
        guard let c = w.contentView else { continue }
        each(c) { v in
            guard v is NSTableRowView else { return }
            var r = LiveRow(frame: v.convert(v.bounds, to: nil), text: nil, title: "", check: nil, custom: nil, view: v)
            // 行里的东西：x 从行的左边量，y 从行的上边往下量（和自绘行的翻转坐标一样）
            func inRow(_ s: NSView) -> NSRect {
                let f = s.convert(s.bounds, to: nil)
                return NSRect(x: f.minX - r.frame.minX, y: r.frame.maxY - f.maxY, width: f.width, height: f.height)
            }
            each(v) { s in
                if let t = s as? NSTextField, r.text == nil { r.text = inRow(s); r.title = t.stringValue }
                if s is NSImageView { r.check = inRow(s) }
                if let m = s as? MenuChoiceRow { r.custom = m; r.title = m.accessibilityLabel() ?? "" }
            }
            out.append(r)
        }
    }
    return out.sorted { $0.frame.maxY > $1.frame.maxY }
}
func highlightFrame() -> NSRect? {
    var f: NSRect?
    for w in NSApp.windows where w.isVisible { if let c = w.contentView { each(c) { if named($0) == "NSRootMenuWindowBackgroundView", !$0.isHidden { f = $0.convert($0.bounds, to: nil) } } } }
    return f
}
/// 两张同样大的图差多少：不一样的像素占的比例（每个通道差 0.12 以上才算）
func differ(_ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?) -> Double {
    guard let a, let b, a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return 1 }
    var n = 0
    for y in 0..<a.pixelsHigh { for x in 0..<a.pixelsWide {
        guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        let pa = p.alphaComponent, qa = q.alphaComponent
        if abs(p.redComponent * pa - q.redComponent * qa) > 0.12 || abs(p.greenComponent * pa - q.greenComponent * qa) > 0.12
            || abs(p.blueComponent * pa - q.blueComponent * qa) > 0.12 || abs(pa - qa) > 0.12 { n += 1 }
    } }
    return Double(n) / Double(a.pixelsWide * a.pixelsHigh)
}
/// 开着的菜单窗口合成出来的样子（只截自己这个进程的窗口，不用屏幕录制权限）
func windowShot(_ name: String? = nil) -> NSBitmapImageRep? {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
          let w = NSApp.windows.first(where: { $0.isVisible }) else { return nil }
    let capture = unsafeBitCast(sym, to: Capture.self)
    guard let img = capture(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(w.windowNumber),
                            CGWindowImageOption([.boundsIgnoreFraming, .bestResolution]).rawValue)?.takeRetainedValue() else { return nil }
    let rep = NSBitmapImageRep(cgImage: img)
    rep.size = w.frame.size
    if let name { save(rep, name) }
    return rep
}
/// 从窗口的图里把一行裁出来（frame 是这一行在窗口里的位置，从下往上量）
func crop(_ rep: NSBitmapImageRep?, _ frame: NSRect) -> NSBitmapImageRep? {
    guard let rep, let cg = rep.cgImage else { return nil }
    let k = CGFloat(rep.pixelsWide) / rep.size.width
    let box = CGRect(x: frame.minX * k, y: (rep.size.height - frame.maxY) * k, width: frame.width * k, height: frame.height * k)
    return cg.cropping(to: box).map { NSBitmapImageRep(cgImage: $0) }
}
func key(_ code: UInt16, _ ch: String) {
    guard let w = NSApp.windows.first(where: { $0.isVisible }) else { return }
    for t in [NSEvent.EventType.keyDown, .keyUp] {
        if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                    context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
    }
}
func click(_ v: NSView) {
    guard let w = v.window else { return }
    let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
    }
}
/// 开一个菜单，每 0.04 秒看一眼（菜单开着时主循环在菜单手里，只能靠定时器）；tick 说做完了、或者超时了就收起
func show(_ m: NSMenu, timeout: TimeInterval = 1.5, tick: @escaping (TimeInterval) -> Bool) {
    let began = Date()
    let timer = Timer(timeInterval: 0.04, repeats: true) { t in
        let now = Date().timeIntervalSince(began)
        if now < 0.12 { return }
        if tick(now) || now > timeout { t.invalidate(); m.cancelTracking() }
    }
    RunLoop.main.add(timer, forMode: .common)
    let scr = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
    m.popUp(positioning: nil, at: NSPoint(x: scr.maxX - 320, y: scr.minY + 320), in: nil)
    timer.invalidate()
}

if live {
    section("真开菜单：同样内容的系统行和自绘行，位置和像素") {
        var states = ["乙"]
        var m: NSMenu!
        func build() -> NSMenu {
            let onPick: (NSMenuItem) -> Void = { it in states = [it.title]; MenuChoice.reconcile(m, build()) }
            let sub = native("回答问题：Opus · 推理强度中", action: nil); sub.submenu = menu([native("x")])
            return menu([.sectionHeader(title: "AI 后端"),
                         native("自动", on: true, subtitle: "有订阅时优先用它"), choice("自动", on: true, subtitle: "有订阅时优先用它", onPick: onPick),
                         native("Codex"), choice("Codex", on: states == ["Codex"], onPick: onPick),
                         native("乙", on: true), choice("乙", on: states == ["乙"], onPick: onPick),
                         .separator(), sub, native("设置…")])
        }
        m = build()
        MenuChoice.settle(m)
        var stillOpenAfterClick = false, clickedRows: [LiveRow] = [], systemHighlightOnCustom: NSRect?
        var first: [LiveRow] = [], idle: NSBitmapImageRep?
        // 键盘一行一行往下走到第 4 项（自绘的 Codex）：每停一行等画完截一张，再走下一行；合成的按键偶尔丢，丢了补一下
        var at = -1, settled = false, lastKey = 0.0, litShots: [Int: NSBitmapImageRep] = [:], clickedAt: Double?
        show(m) { now in
            if first.isEmpty { first = liveRows(); idle = windowShot("live-window"); key(125, "\u{F701}"); lastKey = now; return false }
            if let c = clickedAt {
                guard now - c > 0.12 else { return false }
                stillOpenAfterClick = true; clickedRows = liveRows(); _ = windowShot("live-window-after-click")
                return true
            }
            let idx = m.highlightedItem.map { m.index(of: $0) } ?? -1
            if idx != at { at = idx; settled = false; return false }
            if idx >= 0, !settled {
                settled = true
                litShots[idx] = windowShot("live-window-highlighted-\(idx)")
                if idx == 4 {
                    systemHighlightOnCustom = highlightFrame()
                    if let c = liveRows()[4].custom { click(c) }
                    clickedAt = now
                } else { key(125, "\u{F701}"); lastKey = now }
                return false
            }
            if now - lastKey > 0.2 { key(125, "\u{F701}"); lastKey = now }
            return false
        }
        eq(first.count, 10, "十行都在")
        guard first.count == 10 else { return }
        for i in stride(from: 1, through: 5, by: 2) {
            let sys = first[i], mine = first[i + 1]
            eq(mine.frame.height, sys.frame.height, "「\(mine.title)」：行高一样")
            eq(mine.frame.width, sys.frame.width, "「\(mine.title)」：自绘的行铺满整行宽")
            if let t = sys.text, let c = mine.custom {
                // 系统的文本框（翻转成从上往下量）和自绘行的字：左边、上边一样
                eq(c.textRect.minX, t.minX + MenuChoice.textPad, "「\(mine.title)」：字的左边和系统的对齐")
                eq(c.textRect.minY, t.minY, "「\(mine.title)」：字的上边和系统的对齐")
                eq(c.textRect.height, t.height, "「\(mine.title)」：文本框一样高")
            } else { check(false, "「\(mine.title)」：系统行里没找到文本框") }
            if let k = sys.check, let c = mine.custom {
                eq(c.checkRect, k, "「\(mine.title)」：勾的位置和大小和系统的一样")
            }
        }
        // 合成出来的窗口里，同样内容的两行裁出来比
        func same(_ what: String, _ a: NSBitmapImageRep?, _ b: NSBitmapImageRep?, _ name: String) {
            save(a, "pair-\(name)-system"); save(b, "pair-\(name)-custom")
            let d = differ(a, b)
            print(String(format: "    %@：系统行和自绘行不一样的像素 %.2f%%", what, d * 100))
            check(d < 0.01, "\(what)：合成出来和系统的行一样（不一样的像素 < 1%）")
        }
        for i in stride(from: 1, through: 5, by: 2) {
            same("「\(first[i + 1].title)」", crop(idle, first[i].frame), crop(idle, first[i + 1].frame), "\(i)")
        }
        // 选中的样子：系统的 Codex 选中时那一行 和 自绘的 Codex 选中时那一行；带小字的一样
        check(litShots[3] != nil && litShots[4] != nil, "键盘走到了系统的 Codex 和自绘的 Codex，各截到一张")
        same("选中的「Codex」", crop(litShots[3], first[3].frame), crop(litShots[4], first[4].frame), "lit-codex")
        check(litShots[1] != nil && litShots[2] != nil, "也停过系统的「自动」和自绘的「自动」")
        same("选中的「自动」（带小字、有勾）", crop(litShots[1], first[1].frame), crop(litShots[2], first[2].frame), "lit-auto")
        check(first[3].check == nil && first[5].check != nil, "系统的行：没勾的没有勾图，有勾的有")
        eq(first[3].text?.minX, first[5].text?.minX, "系统的行：没勾的和有勾的字对齐（勾那一栏留着）")

        eq(at, 4, "键盘往下走：能停在自绘的行上")
        check(systemHighlightOnCustom == nil, "自绘的行选中时系统不画底色（得自己画）")
        check(stillOpenAfterClick, "在自绘的行上点一下：菜单还开着")
        eq(states, ["Codex"], "点的那一下到了回调")
        guard clickedRows.count == 10 else { check(false, "点完之后十行都还在"); return }
        check(zip(clickedRows, first).allSatisfy { $0.view === $1.view }, "点完之后各行的视图都没换（就地更新）")
        eq(m.items[4].state, .on, "勾挪到点的那一行"); eq(m.items[6].state, .off, "原来那一行的勾去掉")
        save(bitmap(clickedRows[4].view), "live-after-click-checked"); save(bitmap(clickedRows[6].view), "live-after-click-unchecked")
    }

    section("真开菜单：全都没勾时，系统的行也留着勾那一栏") {
        let m = menu([native("打开主窗口"), choice("启用全局手势"), .separator(), native("设置…")])
        MenuChoice.settle(m)
        var rows: [LiveRow] = []
        show(m) { _ in rows = liveRows(); _ = windowShot("live-window-all-off"); return true }
        eq(rows.count, 4, "四行都在")
        guard rows.count == 4 else { return }
        eq(rows[0].text?.minX, MenuChoice.textX, "系统的行：文本框从 28 起")
        eq(rows[3].text?.minX, MenuChoice.textX, "最后一行也是")
        eq(rows[1].custom?.textRect.minX, MenuChoice.textX + MenuChoice.textPad, "自绘的行：字和它们对齐")

        let bare = menu([native("打开主窗口"), native("设置…")])
        var bareRows: [LiveRow] = []
        show(bare) { _ in bareRows = liveRows(); return true }
        if let x = bareRows.first?.text?.minX {
            print("    （对照：从没打过勾的菜单里，系统的行文本框从 \(x) 起）")
            check(x < MenuChoice.textX, "对照：不先留的话系统的行靠左——所以要先留")
        }
    }
}

print(failed == 0 ? "全部通过：\(passed) 项" : "失败 \(failed) 项 / 通过 \(passed) 项")
exit(failed == 0 ? 0 : 1)
