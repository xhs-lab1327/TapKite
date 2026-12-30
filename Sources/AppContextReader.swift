// AppContextReader.swift — AI 手势时读长按处的场景：应用、窗口、网页、选中的文字、手指按住的内容、图片截图、终端画面
// 会做 AX 调用，只在后台线程调用。读到的内容怎么写给模型看在 AppContext.swift
import Cocoa
import ApplicationServices

enum AppContextReader {
    /// AI 手势用：长按处的场景（后台线程）。target = 长按处的输入框：有就不取手指下的内容（输入框内容另外给），终端则取画面文字
    static func read(at point: CGPoint, target: TextFocus?) -> AppContext? {
        TextInputProbe.warnIfMain("appContext(at:)")
        guard AXIsProcessTrusted() else { return nil }
        let hit = TextInputProbe.hitTest(point)
        guard let pid = target?.pid ?? hit?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != vtOwnPid,
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let here = hit.flatMap { $0.pid == pid ? $0 : nil }
        var c = AppContext(app: app.localizedName ?? "pid \(pid)", bundleID: app.bundleIdentifier)

        let window = target?.window ?? here?.element(kAXWindowAttribute).map { VoiceAX.timed($0) }
            ?? VoiceAX.timed(AX.app(pid)).element(kAXFocusedWindowAttribute).map { VoiceAX.timed($0) }
        if let w = window { c.windowTitle = vtText(w.title); c.windowID = w.windowID }

        // 网页：往上找到 AXWebArea，取网址和页面标题（Electron 应用自己的 file:// 之类不算）
        // 手指下没有东西可查（用键盘唤起的字条给的是屏幕外的点）：从键盘焦点所在的元素往上找
        let (_, focused) = VoiceAX.focusedElement(ofApp: pid)
        var web: AXUIElement?
        var cur = target?.element ?? here ?? focused
        for _ in 0..<60 {
            guard let el = cur, let r = el.role, r != kAXWindowRole, r != kAXApplicationRole else { break }
            if r == "AXWebArea" { web = el; break }
            cur = VoiceAX.parent(el)
        }
        if let w = web, let u = (w.rawAttribute("AXURL") as? NSURL)?.absoluteString, u.hasPrefix("http") {
            c.url = u
            c.pageTitle = vtText(w.title)
        }

        // 选中的文字：先问焦点元素（输入框、原生文本视图），网页正文里的选区用文本标记读；顺带取选区在屏幕上的范围
        var sel = focused.flatMap { $0.subrole == TextInputProbe.secureSubrole ? nil : vtText($0.string(kAXSelectedTextAttribute)) }
        // 选区从哪读到的：焦点元素里的字符范围，或网页里的文本标记范围（取前后文要回到同一处读）
        let focusedSel = sel == nil ? nil : focused.flatMap { el in VoiceAX.selectedRange(el).flatMap { $0.length > 0 ? (el, $0) : nil } }
        var webSel: (AXUIElement, CFTypeRef)?
        var selFrames = focusedSel.flatMap { selectionBounds($0.0, $0.1) }.map { [$0] } ?? []
        if let w = web, let range = w.rawAttribute("AXSelectedTextMarkerRange") {
            if sel == nil { sel = vtText(param(w, "AXStringForTextMarkerRange", range) as? String) }
            if sel != nil {
                webSel = (w, range)
                if let f = bounds(w, "AXBoundsForTextMarkerRange", range) { selFrames.append(f) }
            }
        }
        c.selection = sel.map { String($0.prefix(3000)) }

        if let t = target, t.isWebTerminal || TextInputProbe.terminalBundleIDs.contains(t.bundleID ?? "") {
            c.terminal = t.isWebTerminal ? here.flatMap(xtermText) : terminalText(t.element)
        } else if target == nil, let h = here {
            // 手指按在选区上：用户指的是整段选中的文字，不是手指下那一行。选区范围读不到时看手指下的文字在不在选区里
            let p = pointedText(h, at: point)
            if let s = sel {
                if !selFrames.isEmpty { c.fingerOnSelection = selFrames.contains { $0.insetBy(dx: -12, dy: -12).contains(point) } }
                else if let t = p?.text, AppContextRules.overlaps(t, s) { c.fingerOnSelection = true }
            }
            // 前后文：Agent 能看出用户指的这段在讲什么、要不要再往前后多读
            let deadline = CFAbsoluteTimeGetCurrent() + 0.4
            if c.fingerOnSelection == true {
                if let (w, r) = webSel { (c.before, c.after) = markerContext(w, r, deadline: deadline) }
                if c.before == nil, c.after == nil, let (el, r) = focusedSel { (c.before, c.after) = rangeContext(el, r) }
            } else {
                // 图片没有文字可读（往上找到的只是旁边的名字、时间、按钮）：先把它截下来
                if let wid = c.windowID, let (f, isImage) = imageUnder(h, at: point), let path = capture(f, windowID: wid) {
                    c.image = PointedImage(path: path, frame: f, isImage: isImage, finger: point)
                }
                c.pointed = p?.text
                if let el = p?.element {
                    c.before = neighborText(el, before: true, deadline: deadline)
                    c.after = neighborText(el, before: false, deadline: deadline)
                } else {
                    (c.before, c.after) = (p?.before, p?.after)
                }
            }
            c.links = p?.links ?? []
        }
        return c
    }

    /// 前后文各取多少字
    private static let contextChars = 800

    /// 文本控件里选区前后的文字
    private static func rangeContext(_ el: AXUIElement, _ r: CFRange) -> (String?, String?) {
        let n = VoiceAX.numberOfCharacters(el) ?? 0
        let b0 = max(0, r.location - contextChars), a0 = r.location + r.length
        let before = r.location > 0 ? vtText(string(of: el, in: CFRange(location: b0, length: r.location - b0))) : nil
        let after = n > a0 ? vtText(string(of: el, in: CFRange(location: a0, length: min(contextChars, n - a0)))) : nil
        return (before.map { b0 > 0 ? "……" + $0 : $0 }, after.map { a0 + contextChars < n ? $0 + "……" : $0 })
    }

    /// 网页选区前后的文字：起点所在元素里起点之前的那截，再加上前面的兄弟元素；终点那头同理
    private static func markerContext(_ web: AXUIElement, _ range: CFTypeRef, deadline: CFAbsoluteTime) -> (String?, String?) {
        guard CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() else { return (nil, nil) }
        let r = range as! AXTextMarkerRange
        func side(_ m: AXTextMarker, before: Bool) -> String? {
            guard let v = param(web, "AXUIElementForTextMarker", m), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            let el = VoiceAX.timed(v as! AXUIElement)
            var near = ""
            if let w = param(web, "AXTextMarkerRangeForUIElement", el), CFGetTypeID(w) == AXTextMarkerRangeGetTypeID() {
                let whole = w as! AXTextMarkerRange
                let part = before ? AXTextMarkerRangeCreate(nil, AXTextMarkerRangeCopyStartMarker(whole), m)
                                  : AXTextMarkerRangeCreate(nil, m, AXTextMarkerRangeCopyEndMarker(whole))
                near = param(web, "AXStringForTextMarkerRange", part) as? String ?? ""
            }
            return neighborText(el, before: before, seed: near, deadline: deadline)
        }
        return (side(AXTextMarkerRangeCopyStartMarker(r), before: true), side(AXTextMarkerRangeCopyEndMarker(r), before: false))
    }

    /// 元素前面（或后面）紧挨着的文字：从同一层离它最近的兄弟往外取，这一层不够再往上一层，到网页 / 窗口为止。
    /// seed：元素自己里面挨着那头的一截（选区起点之前 / 终点之后）
    private static func neighborText(_ el: AXUIElement, before: Bool, seed: String = "", deadline: CFAbsoluteTime) -> String? {
        var parts: [String] = []   // 由近到远
        var total = 0
        func add(_ s: String) {
            guard let t = vtText(s) else { return }
            let piece = before ? String(t.suffix(contextChars - total)) : String(t.prefix(contextChars - total))
            parts.append(piece)
            total += piece.count
        }
        add(seed)
        var node = el
        climb: for _ in 0..<8 {
            guard total < contextChars, CFAbsoluteTimeGetCurrent() < deadline,
                  let parent = VoiceAX.parent(node), let role = parent.role, ![kAXWindowRole, kAXApplicationRole].contains(role) else { break }
            let kids = parent.children
            guard let i = kids.firstIndex(where: { CFEqual($0, node) }) else { break }
            for k in before ? Array(kids[..<i].reversed()) : Array(kids[(i + 1)...]) {
                guard total < contextChars else { break climb }
                guard CFAbsoluteTimeGetCurrent() < deadline else { break climb }
                add(collectText(VoiceAX.timed(k), budget: 40, maxChars: before ? 1500 : contextChars - total).text)
            }
            if TextInputProbe.stopRoles.contains(role) { break }
            node = parent
        }
        guard !parts.isEmpty else { return nil }
        let text = (before ? parts.reversed() : parts).joined(separator: "\n")
        guard total >= contextChars else { return text }
        return before ? "……" + text : text + "……"
    }

    private static func param(_ el: AXUIElement, _ attr: String, _ arg: CFTypeRef) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(el, attr as CFString, arg, &v) == .success ? v : nil
    }

    /// 文本控件里选区在屏幕上的范围（CG 坐标）
    private static func selectionBounds(_ el: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        return bounds(el, kAXBoundsForRangeParameterizedAttribute, arg)
    }

    /// 带参数读一个屏幕范围（选区、文本标记范围的外框）；读不到或是空的返回 nil
    private static func bounds(_ el: AXUIElement, _ attr: String, _ arg: CFTypeRef) -> CGRect? {
        guard let v = param(el, attr, arg), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var f = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &f), f.width > 1, f.height > 1 else { return nil }
        return f
    }

    /// 手指下是不是图片：命中元素本身或它下面几层里盖住按下处的 AXImage；
    /// 都没有时，命中元素自己一个字都没有也截（网页里用背景图、画布画的图不一定是 AXImage；幻灯片编辑区的文字也读不到）：
    /// 不太大就截整块，很大就截按下处周围一块
    private static func imageUnder(_ hit: AXUIElement, at p: CGPoint) -> (CGRect, Bool)? {
        var pending: [(AXUIElement, Int)] = [(hit, 0)]
        var visited = 0
        while !pending.isEmpty, visited < 60 {
            let (el, depth) = pending.removeFirst()
            visited += 1
            let (err, v) = VoiceAX.copy(el, [kAXRoleAttribute, kAXChildrenAttribute])
            guard err == .success else { continue }
            if v[0].string == kAXImageRole, case .ok(let f) = VoiceAX.readFrame(el), f.contains(p),
               f.width >= 40, f.height >= 40, f.width <= 1600, f.height <= 1200 {
                return (f, true)
            }
            guard depth < 4 else { continue }
            for k in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VoiceAX.timed(k), depth + 1)) }
        }
        guard case .ok(let f) = VoiceAX.readFrame(hit), f.contains(p), f.width >= 80, f.height >= 80,
              collectText(hit, budget: 60, maxChars: 1).text.isEmpty else { return nil }
        if f.width <= 1600, f.height <= 1000 { return (f, false) }
        let w = min(f.width, 1200), h = min(f.height, 800)
        let x = min(max(p.x - w / 2, f.minX), f.maxX - w), y = min(max(p.y - h / 2, f.minY), f.maxY - h)
        return (CGRect(x: x, y: y, width: w, height: h), false)
    }

    /// 截下窗口里的这块区域（只截目标窗口：不会带上本工具的光环和面板），存成 JPEG 放到 Agent 的临时目录。
    /// 没有屏幕录制权限时不截
    private static func capture(_ rect: CGRect, windowID: CGWindowID) -> String? {
        guard CGPreflightScreenCaptureAccess(),
              let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]])?.first,
              let b = info[kCGWindowBounds as String] as? NSDictionary, let win = CGRect(dictionaryRepresentation: b) else { return nil }
        let crop = rect.intersection(win)
        guard crop.width >= 20, crop.height >= 20 else { return nil }
        let dir = ACPRewriter.agentTempDir
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let whole = dir.appendingPathComponent("window-\(stamp).png")
        let out = dir.appendingPathComponent("pointed-\(stamp).jpg")
        defer { try? FileManager.default.removeItem(at: whole) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-o", "-t", "png", "-l", String(windowID), whole.path]
        do { try task.run() } catch { Log.info("[场景] 截图失败：\(error.localizedDescription)"); return nil }
        let deadline = Date().addingTimeInterval(3)
        while task.isRunning && Date() < deadline { usleep(20_000) }
        if task.isRunning { task.terminate(); Log.info("[场景] 截图超时"); return nil }
        guard task.terminationStatus == 0, let src = CGImageSourceCreateWithURL(whole as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let scale = CGFloat(img.width) / win.width
        let px = CGRect(x: (crop.minX - win.minX) * scale, y: (crop.minY - win.minY) * scale,
                        width: crop.width * scale, height: crop.height * scale).integral
        guard var part = img.cropping(to: px) else { return nil }
        // 长边超过 1568 像素模型那边也会缩小：先缩好，附在消息里的数据小一些
        let longest = max(part.width, part.height)
        if longest > 1568, let space = CGColorSpace(name: CGColorSpace.sRGB) {
            let k = 1568 / Double(longest)
            let w = Int(Double(part.width) * k), h = Int(Double(part.height) * k)
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                ctx.interpolationQuality = .high
                ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
                if let r = ctx.makeImage() { part = r }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, part, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out.path : nil
    }

    /// 原生终端：画面上看得到的文字；读不到可见范围就取缓冲区最后一段
    private static func terminalText(_ el: AXUIElement) -> String? {
        var s: String?
        if let v = el.rawAttribute(kAXVisibleCharacterRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(v as! AXValue, .cfRange, &r), r.length > 0 { s = string(of: el, in: r) }
        }
        if s == nil, let n = VoiceAX.numberOfCharacters(el), n > 0 {
            s = string(of: el, in: CFRange(location: max(0, n - 6000), length: min(n, 6000)))
        }
        return s.flatMap { lastLines($0) }
    }

    /// xterm.js 终端：只有文字在 DOM 里时读得到（读屏模式的 .xterm-accessibility-tree，或 DOM 渲染的 .xterm-rows）；
    /// canvas / WebGL 渲染时画面只是图片
    private static func xtermText(_ hit: AXUIElement) -> String? {
        guard let root = TextInputProbe.xtermRoot(from: hit) else { return nil }
        var pending: [(AXUIElement, Int)] = [(root, 0)]
        var rowsBox: AXUIElement?
        while !pending.isEmpty, rowsBox == nil {
            let (el, depth) = pending.removeFirst()
            let (err, v) = VoiceAX.copy(el, ["AXDOMClassList", kAXChildrenAttribute])
            guard err == .success else { continue }
            let cls = v[0].value as? [String] ?? []
            if cls.contains("xterm-accessibility-tree") || cls.contains("xterm-rows") { rowsBox = el; break }
            guard depth < 3 else { continue }
            for k in (v[1].value as? [AXUIElement]) ?? [] { pending.append((VoiceAX.timed(k), depth + 1)) }
        }
        guard let box = rowsBox else { return nil }
        let rows = box.children.suffix(80).map { collectText(VoiceAX.timed($0), budget: 30, maxChars: 400).text }
        return lastLines(rows.joined(separator: "\n"))
    }

    private struct Pointed {
        var text: String
        var links: [String]
        /// 取到文字的元素：前后文从它的兄弟取
        var element: AXUIElement?
        /// 大段文字控件里按下处那一段的前后文（同一个控件里直接取好）
        var before: String?
        var after: String?
    }

    /// 手指按住的内容：从命中元素往上，取第一个文字够多、又还没大到整片区域的元素里的文字；
    /// 顺带收集里面的链接和外层的链接（整张卡片是一个链接时，文字在链接里面）
    private static func pointedText(_ hit: AXUIElement, at p: CGPoint) -> Pointed? {
        var outer: [String] = []
        var up: AXUIElement? = hit
        for _ in 0..<10 {
            guard let el = up, let r = el.role, !TextInputProbe.stopRoles.contains(r) else { break }
            if r == "AXLink", let u = httpURL(el.rawAttribute(kAXURLAttribute)) { outer.append(u) }
            up = VoiceAX.parent(el)
        }
        // 大段文字的控件（只读文本视图等）：取按下处那一段，和它前后的文字
        if let n = VoiceAX.numberOfCharacters(hit), n > 2000 {
            return textAround(hit, at: p, count: n).map { Pointed(text: $0.text, links: outer, before: $0.before, after: $0.after) }
        }
        var el = hit
        var best = (text: "", links: [String]())
        var bestEl = hit
        for level in 0..<4 {
            if level > 0 {
                guard let up = VoiceAX.parent(el), let r = up.role, !TextInputProbe.stopRoles.contains(r) else { break }
                el = up
            }
            if case .ok(let f) = VoiceAX.readFrame(el), f.height > 480 || f.width * f.height > 640 * 360 { break }   // 再往上就是整块区域了
            let t = collectText(el, budget: 120, maxChars: 2000)
            if t.text.count > best.text.count { best = t; bestEl = el }
            if best.text.count >= 60 { break }
        }
        var seen = Set<String>()
        let links = (outer + best.links).filter { seen.insert($0).inserted }.prefix(5)
        return best.text.isEmpty ? nil : Pointed(text: best.text, links: Array(links), element: bestEl)
    }

    private static func httpURL(_ v: CFTypeRef?) -> String? {
        guard let u = (v as? URL)?.absoluteString, u.hasPrefix("http"), u.count <= 500 else { return nil }
        return u
    }

    /// 按文档顺序收集元素里的文字（最多 budget 个节点、maxChars 个字）和里面链接的网址；密码框跳过，图片用它的描述
    private static func collectText(_ root: AXUIElement, budget: Int, maxChars: Int) -> (text: String, links: [String]) {
        var parts: [String] = []
        var links: [String] = []
        var total = 0
        var left = budget
        func add(_ s: String) { parts.append(s); total += s.count }
        func walk(_ el: AXUIElement, _ depth: Int) {
            guard left > 0, total < maxChars else { return }
            left -= 1
            let (err, v) = VoiceAX.copy(el, [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                        kAXChildrenAttribute, kAXNumberOfCharactersAttribute, kAXURLAttribute])
            guard err == .success, v[1].string != TextInputProbe.secureSubrole else { return }
            let label = vtText(v[2].string) ?? vtText(v[3].string)
            if v[0].string == "AXLink", let u = httpURL(v[6].value) { links.append(u) }
            if v[0].string == kAXImageRole { if let d = label { add("[图片：\(d)]") }; return }
            let kids = (v[4].value as? [AXUIElement]) ?? []
            guard kids.isEmpty || depth >= 8 else { for k in kids { walk(VoiceAX.timed(k), depth + 1) }; return }
            // 叶子：取值（很长的只取开头），没有值就用标题 / 描述
            let n = (v[5].value as? NSNumber)?.intValue ?? 0
            let value = n > maxChars ? string(of: el, in: CFRange(location: 0, length: maxChars)) : el.string(kAXValueAttribute)
            if let s = vtText(value) ?? label { add(s) }
        }
        walk(root, 0)
        return (String(parts.joined(separator: " ").prefix(maxChars)), links)
    }

    /// 长文本里按下处所在的那一段，和它前后的文字（各约 contextChars 字）
    private static func textAround(_ el: AXUIElement, at p: CGPoint, count n: Int) -> (text: String, before: String?, after: String?)? {
        var pt = p
        guard let arg = AXValueCreate(.cgPoint, &pt) else { return nil }
        var rv: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXRangeForPositionParameterizedAttribute as CFString, arg, &rv) == .success,
              let rv, CFGetTypeID(rv) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &r) else { return nil }
        let span = 2 * contextChars + 600
        let start = max(0, min(r.location - contextChars - 300, n - span))
        let len = min(span, n - start)
        guard let s = string(of: el, in: CFRange(location: start, length: len)) else { return nil }
        let (b, t, a) = AppContextRules.splitParagraph(s, at: r.location - start)
        guard let text = vtText(t) else { return nil }
        return (text, vtText(b).map { start > 0 ? "……" + $0 : $0 }, vtText(a).map { start + len < n ? $0 + "……" : $0 })
    }

    private static func string(of el: AXUIElement, in range: CFRange) -> String? {
        var r = range
        guard let arg = AXValueCreate(.cfRange, &r) else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXStringForRangeParameterizedAttribute as CFString, arg, &v) == .success else { return nil }
        return v as? String
    }

    private static func lastLines(_ s: String) -> String? { AppContextRules.lastLines(s) }
}

/// 去掉首尾空白，空串当作没有
private func vtText(_ s: String?) -> String? { AppContextRules.text(s) }
