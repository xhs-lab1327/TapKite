// VoiceRouter.swift — 输入框语音的统一管道
// 语音（内置识别 / 豆包等输入法）→ 先落到本工具 → 判断意图 →
//   · 普通内容：插入目标输入框
//   · 编辑指令：清空、删掉刚才那句、删除 N 个字、撤销、换行、发送……（本地执行，即时）
//   · 改写：把 X 改成 Y（能本地替换就本地替换）、改得礼貌点、翻译成英文……（交给 ACP 改写后端）
// 输入法类引擎：让输入法把识别结果上屏到本工具的「暂存输入框」（不激活本应用的非激活面板），拿到文字后再路由。
import Cocoa

// MARK: - 暂存输入框

/// 能成为 key 但不激活本应用的面板（文档：nonactivatingPanel 可在不激活应用的情况下接收键盘输入）
final class StagingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class StagingInput: NSObject, NSTextFieldDelegate {
    static let shared = StagingInput()
    private var panel: StagingPanel?
    private var field: NSTextField?
    private var lastChange: TimeInterval = 0
    var onChange: ((String) -> Void)?

    private func ensure() {
        guard panel == nil else { return }
        let p = StagingPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 28),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false
        p.alphaValue = 0.01          // 几乎不可见：用户看到的是 HUD 卡片里的镜像文字
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        let f = NSTextField(frame: p.contentView!.bounds)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.delegate = self
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        p.contentView?.addSubview(f)
        panel = p
        field = f
    }

    /// 开始接收：面板放在 rect（CG 坐标）附近并成为 key，输入法的上屏会落到这里
    func begin(near rect: CGRect) {
        ensure()
        guard let p = panel, let f = field else { return }
        f.stringValue = ""
        let r = CGRect(x: rect.midX - 180, y: rect.maxY + 4, width: 360, height: 28)
        p.setFrame(ScreenGeometry.toNS(r), display: false)
        p.orderFrontRegardless()
        SpaceGuard.ensureVisible(p, "暂存输入框")
        p.makeKey()
        p.makeFirstResponder(f)
        lastChange = ProcessInfo.processInfo.systemUptime
    }

    /// 按语音键前再确认一次键盘焦点在这里
    func focus() {
        guard let p = panel, let f = field, p.isVisible else { return }
        if !p.isKeyWindow { p.makeKey() }
        if f.currentEditor() == nil { p.makeFirstResponder(f) }
    }

    var text: String { field?.stringValue ?? "" }
    var isKey: Bool { panel?.isKeyWindow ?? false }

    func controlTextDidChange(_ obj: Notification) {
        lastChange = ProcessInfo.processInfo.systemUptime
        onChange?(text)
    }

    /// 输入法还有没确认的文字（拼音组字、语音识别中带下划线的那段）
    var hasMarkedText: Bool { (field?.currentEditor() as? NSTextView)?.hasMarkedText() ?? false }

    /// 等输入法上屏稳定后回调。稳定 = 有文字、quiet 秒内没再变，而且输入法已经忙完：没有未确认的文字，busy 也返回 false
    /// （松手后语音条还开着：输入法在整理识别结果，整理完会把字换掉）。忙过之后再静 afterBusy 秒就算稳定；
    /// 没说话就松手 firstTextTimeout 秒后不再干等；最多等 maxWait 秒
    func waitForSettledText(quiet: TimeInterval = 0.7, afterBusy: TimeInterval = 0.4, maxWait: TimeInterval = 8,
                            firstTextTimeout: TimeInterval = 1.5, busy: (() -> Bool)? = nil, completion: @escaping (String) -> Void) {
        let start = ProcessInfo.processInfo.systemUptime
        let initial = text
        var seen = initial
        var changes = 0
        var lastBusy: TimeInterval?
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.text != seen { seen = self.text; changes += 1 }
            if self.hasMarkedText || busy?() == true { lastBusy = now }
            let idle = lastBusy.map { now - $0 >= afterBusy } ?? true
            let settled = !self.text.isEmpty && idle && now - self.lastChange >= (lastBusy == nil ? quiet : afterBusy)
            let nothing = self.text.isEmpty && idle && now - start >= firstTextTimeout   // 没说话就松手：不必干等
            let timeout = now - start >= maxWait
            guard settled || nothing || timeout else { return }
            t.invalidate()
            let ms = { (s: TimeInterval) in Int((s - start) * 1000) }
            Log.info("[语音输入] 上屏：松手后 \(ms(now))ms 取字（\(settled ? "稳定" : nothing ? "没有内容" : "等太久")）"
                     + (lastBusy.map { "；输入法忙到 \(ms($0))ms" } ?? "；输入法没在忙")
                     + "；松手后变了 \(changes) 次，\(initial.count) → \(self.text.count) 字")
            completion(self.text)
        }
        RunLoop.main.add(timer, forMode: .common)   // 按住卡片上的按钮时主线程在事件追踪模式
    }

    func end() {
        panel?.orderOut(nil)
        field?.stringValue = ""
    }
}

// MARK: - 意图

enum VoiceEdit: Equatable {
    case insert(String)
    case insertThenSend(String)
    case clearAll
    case deleteLastInsert
    case backspace(Int)
    case deleteLines(Int)
    case deleteWord
    case undo, redo
    case newline, send
    case selectAll, copy, cut, paste
    case moveToStart, moveToEnd
    case replace(from: String, to: String)
    case rewrite(instruction: String)
    case deleteSelection
    case replaceSelection(String)

    var title: String {
        switch self {
        case .insert: return "输入"
        case .insertThenSend: return "输入并发送"
        case .clearAll: return "清空"
        case .deleteLastInsert: return "删掉刚才那句"
        case .backspace(let n): return "删除 \(n) 个字"
        case .deleteLines(let n): return "删除 \(n) 行"
        case .deleteWord: return "删除一个词"
        case .undo: return "撤销"
        case .redo: return "重做"
        case .newline: return "换行"
        case .send: return "发送"
        case .selectAll: return "全选"
        case .copy: return "复制"
        case .cut: return "剪切"
        case .paste: return "粘贴"
        case .moveToStart: return "光标移到开头"
        case .moveToEnd: return "光标移到末尾"
        case .replace(let a, let b): return b.isEmpty ? "删除「\(a)」" : "把「\(a)」改成「\(b)」"
        case .rewrite(let i): return "改写：\(i)"
        case .deleteSelection: return "删除选中的文字"
        case .replaceSelection(let t): return "把选中的文字改成「\(t)」"
        }
    }
}

enum VoiceIntentParser {
    private static let trimSet = CharacterSet(charactersIn: " 　，。！？、,.!?;；：:「」\"'“”‘’\n\t")

    static func normalize(_ s: String) -> String { s.trimmingCharacters(in: trimSet) }

    private static func chineseNumber(_ s: String) -> Int? {
        if let n = Int(s) { return n }
        let map: [Character: Int] = ["一": 1, "两": 2, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]
        if s.count == 1, let c = s.first { return map[c] }
        if s.hasPrefix("十"), s.count == 2, let c = s.last, let v = map[c] { return 10 + v }
        if s.count == 2, s.hasSuffix("十"), let c = s.first, let v = map[c] { return v * 10 }
        return nil
    }

    private static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    /// 输入框里有选中的文字时，先看是不是针对选区的指令：「删除」「不要了」→ 删掉选区；「改成 X」→ 用 X 替换选区。
    /// 其余照常解析（普通内容输入本来就会替换选区）
    static func parse(_ raw: String, hasSelection: Bool) -> VoiceEdit {
        guard hasSelection else { return parse(raw) }
        let s = normalize(raw)
        let deleteWords: Set<String> = [
            "删除", "删掉", "删了", "删", "删去", "去掉", "去除", "拿掉", "清除", "不要了", "不要",
            "删除选中", "删掉选中", "删除选中的", "删掉选中的", "删除这些", "删掉这些", "删除这段", "删掉这段", "删除这句", "删掉这句",
            "删除这个", "删掉这个", "删除它", "删掉它", "把它删掉", "把这些删掉", "把这段删掉", "把这句删掉", "这些不要了", "这段不要了", "这句不要了",
        ]
        if deleteWords.contains(s) { return .deleteSelection }
        if let m = match(s, "^(?:把它|把这些|把这段|把这句|把这个|把选中的)?(?:改成|换成|替换成|替换为|改为)(.+)$") {
            let t = normalize(m[1])
            if !t.isEmpty { return .replaceSelection(t) }
        }
        return parse(raw)
    }

    static func parse(_ raw: String) -> VoiceEdit {
        let s = normalize(raw)
        guard !s.isEmpty else { return .insert("") }
        // 明确要输入原文：「输入 xxx」「打字 xxx」
        if let m = match(s, "^(?:输入|打字|打出)[:：\\s]*(.+)$") { return .insert(m[1]) }

        // 短句才可能是编辑指令（避免把正文里恰好出现的词当指令）
        if s.count <= 12 {
            let exact: [(VoiceEdit, [String])] = [
                (.clearAll, ["清空", "全部清空", "清空输入框", "清除", "全部删除", "删除全部", "删掉全部", "全删了", "全部删掉"]),
                (.deleteLastInsert, ["删掉刚才那句", "删除刚才那句", "删掉刚才的", "删除刚才的", "删掉上一句", "删除上一句", "撤回刚才那句", "刚才那句不要了", "删掉刚刚那句", "删掉这句"]),
                (.deleteWord, ["删除一个词", "删掉一个词", "删掉上一个词", "删除上一个词"]),
                (.undo, ["撤销", "撤回", "撤销一下", "撤销修改", "撤销改写"]),
                (.redo, ["重做", "恢复撤销"]),
                (.newline, ["换行", "另起一行", "换一行", "下一行"]),
                (.send, ["发送", "回车", "发出去", "发过去", "确定", "提交", "执行"]),
                (.selectAll, ["全选"]),
                (.copy, ["复制", "拷贝"]),
                (.cut, ["剪切"]),
                (.paste, ["粘贴"]),
                (.moveToStart, ["移到开头", "光标移到开头", "回到开头", "跳到开头", "移到最前面"]),
                (.moveToEnd, ["移到末尾", "光标移到末尾", "移到最后", "跳到最后", "回到末尾", "移到结尾"]),
            ]
            for (edit, words) in exact where words.contains(s) { return edit }
            if ["删掉一行", "删除一行", "删掉这一行", "删除这一行", "删掉最后一行", "删除最后一行", "删掉上一行", "删除上一行"].contains(s) { return .deleteLines(1) }
            if let m = match(s, "^(?:删除|删掉|删)(?:最后|上面)?([0-9一两二三四五六七八九十]+)行$"), let n = chineseNumber(m[1]) { return .deleteLines(min(n, 50)) }
            if let m = match(s, "^(?:删除|删掉|删|退格)(?:最后)?([0-9一两二三四五六七八九十]+)(?:个字|个字符|个|下|格)?$"),
               let n = chineseNumber(m[1]) { return .backspace(min(n, 200)) }
        }

        // 「……然后发送」「……并发送」
        if let m = match(s, "^(.+?)[，,\\s]*(?:然后|并且|并|再)(?:发送|发出去|回车)$"), !m[1].isEmpty { return .insertThenSend(normalize(m[1])) }

        // 把 X 删掉 / 删除 X / 去掉 X（= 把 X 改成空）
        if let m = match(s, "^(?:把|将)(.{1,24}?)(?:删除|删掉|删了|去掉|去除|删去|拿掉)$"), !m[1].isEmpty { return .replace(from: normalize(m[1]), to: "") }
        if let m = match(s, "^(?:删除|删掉|去掉|去除|删去|拿掉)(.{1,24})$"), !m[1].isEmpty { return .replace(from: normalize(m[1]), to: "") }

        // 把 X 改成 / 换成 / 替换成 Y
        if let m = match(s, "^(?:把|将)(.+?)(?:改成|换成|替换成|替换为|改为)(.+)$"), !m[1].isEmpty, !m[2].isEmpty {
            return .replace(from: normalize(m[1]), to: normalize(m[2]))
        }

        // 改写类：交给模型
        let rewriteCues = ["改得", "改成", "翻译成", "翻译为", "译成", "润色", "整理成", "整理为", "总结", "精简", "扩写", "缩写成", "改正", "纠正", "错别字",
                           "换个说法", "换种说法", "语气", "更礼貌", "礼貌一点", "正式一点", "口语一点", "简洁一点", "通顺", "改写", "重写", "列成", "分成"]
        let rewriteStarts = ["把", "将", "帮我", "请把", "请帮我", "翻译", "润色", "整理", "总结", "精简", "重写", "改写", "改得", "改成",
                             "换个说法", "换种说法", "纠正", "改正", "扩写", "缩短", "语气"]
        if s.count <= 40, rewriteStarts.contains(where: { s.hasPrefix($0) }), rewriteCues.contains(where: { s.contains($0) }) {
            return .rewrite(instruction: s)
        }
        return .insert(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - 执行

final class VoiceRouter {
    static let shared = VoiceRouter()

    /// 改写后端（由 ACP 模块接入）：(原文, 指令, 回调)
    var rewriteHandler: ((String, String, @escaping (Result<String, Error>) -> Void) -> Void)?

    private let queue = DispatchQueue(label: "tapkite.voice-router")
    /// 最近一次插入（用于「删掉刚才那句」与改写刚才的内容）
    private var lastInsert: (target: TextFocus, text: String, time: Date)?
    /// 本轮草稿：发送之前语音输入到同一个输入框的全部内容（终端等读不到内容的输入框靠它替换前文）
    private var draft: (target: TextFocus, text: String)?
    /// 用户手动打字 / 发送 / 清空后，草稿与输入框实际内容不再对应 → 作废
    func resetDraft() { queue.async { self.draft = nil } }

    /// 最近一次改写前的原文（用于「撤销」）
    private var lastRewrite: (target: TextFocus, original: String, time: Date)?

    private static let terminalBundles: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                                                        "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm"]

    private func isTerminal(_ t: TextFocus) -> Bool { t.isWebTerminal || (t.bundleID.map { Self.terminalBundles.contains($0) } ?? false) }

    /// 处理一句话。completion 在主线程：结果消息（成功/失败）
    /// allowAI = false（普通长按）：只做输入与确定性的本地编辑，绝不调用模型；
    /// 改写类说法与找不到原文的替换都按普通内容输入（例如对 Claude Code 说「把这个函数改得更简洁」）
    func handle(_ text: String, target: TextFocus, allowAI: Bool = false, completion: @escaping (ExecResult) -> Void) {
        // 表格 / 幻灯片的编辑区只照原样填入：「清空」「删除一行」这类编辑指令靠 ⌘A、⌘⇧← 等按键，在这里会清掉整张表 / 整页内容
        guard Settings.shared.voiceRouting, !target.isCanvas else { run(.insert(text), text: text, target: target, allowAI: allowAI, completion: completion); return }
        // 读一下输入框此刻有没有选中的文字（终端的选区在输出里，不算）
        queue.async {
            let selected = !self.isTerminal(target) && (self.selectedRange(of: target)?.length ?? 0) > 0
            let edit = VoiceIntentParser.parse(text, hasSelection: selected)
            DispatchQueue.main.async { self.run(edit, text: text, target: target, allowAI: allowAI, completion: completion) }
        }
    }

    private func run(_ parsed: VoiceEdit, text: String, target: TextFocus, allowAI: Bool, completion: @escaping (ExecResult) -> Void) {
        var edit = parsed
        if case .rewrite = edit, !allowAI { edit = .insert(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        Log.info("语音路由「\(text)」→ \(edit.title)")
        let title = edit.title
        let logResult: Bool = { if case .insert = edit { return false }; return true }()   // 插入自己有日志
        let done: (ExecResult) -> Void = { r in
            if logResult { Log.info("语音路由「\(title)」结果：\(r.success ? "✓" : "✗") \(r.message)") }
            DispatchQueue.main.async { completion(r) }
        }
        switch edit {
        case .insert(let t), .replaceSelection(let t):
            insert(t, target: target, done: done)   // 有选区时输入即替换
        case .insertThenSend(let t):
            insert(t, target: target) { r in
                guard r.success else { done(r); return }
                self.queue.asyncAfter(deadline: .now() + 0.15) { self.draft = nil; self.key(36); done(.ok("已输入并发送")) }
            }
        case .rewrite(let instruction):
            rewrite(instruction: instruction, target: target, done: done)
        case .replace(let a, let b):
            queue.async {
                // ① 能直接改输入框内容（原生/网页输入框）
                if !self.isTerminal(target), let v = self.value(of: target), v.contains(a),
                   self.setValue(v.replacingOccurrences(of: a, with: b), of: target) {
                    self.lastRewrite = (target, v, Date())
                    done(.ok("已把「\(a)」改成「\(b)」"))
                    return
                }
                // ①b 读得到但改不了（网页 / Electron 输入框）：全选后写入替换后的整段
                if !self.isTerminal(target), let v = self.value(of: target), v.contains(a) {
                    NSRunningApplication(processIdentifier: target.pid)?.activate()
                    usleep(60_000)
                    self.key(0, .maskCommand); usleep(60_000)
                    let (ok, method) = TextInserter.insert(v.replacingOccurrences(of: a, with: b), into: target)
                    if ok { self.lastRewrite = (target, v, Date()); self.draft = nil }
                    done(ok ? .ok("已把「\(a)」改成「\(b)」") : .fail("替换后没能写回输入框（\(method)）"))
                    return
                }
                // ①c 终端：读光标所在行，只从光标往回删到目标词开头，再贴回改好的尾巴（手打的内容也能改）
                if self.isTerminal(target), let line = self.terminalLineBeforeCursor(target), let r = line.range(of: a, options: .backwards) {
                    let tail = line[r.lowerBound...]
                    let newTail = b + String(line[r.upperBound...])
                    NSRunningApplication(processIdentifier: target.pid)?.activate()
                    usleep(60_000)
                    self.burst(51, count: tail.count)
                    var ok = true, method = "退格"
                    if !newTail.isEmpty { (ok, method) = TextInserter.insert(newTail, into: target) }
                    self.draft = nil
                    Log.info("终端按光标行替换：删 \(tail.count) 字，写回 \(newTail.count) 字")
                    done(ok ? .ok(b.isEmpty ? "已删除「\(a)」" : "已把「\(a)」改成「\(b)」") : .fail("替换后没能写回（\(method)）"))
                    return
                }
                // ② 在本轮草稿（发送前语音输入的全部内容）里替换：退格删掉草稿，再输入新版本（终端等）
                if let d = self.draft, d.target.isSameElement(as: target), d.text.contains(a) {
                    let replaced = d.text.replacingOccurrences(of: a, with: b)
                    NSRunningApplication(processIdentifier: target.pid)?.activate()
                    usleep(60_000)
                    self.burst(51, count: d.text.count)
                    let (ok, method) = TextInserter.insert(replaced, into: target)
                    if ok { self.draft = (target, replaced); self.lastInsert = (target, replaced, Date()) }
                    done(ok ? .ok(b.isEmpty ? "已删除「\(a)」" : "已把「\(a)」改成「\(b)」") : .fail("替换后没能写回输入框（\(method)）"))
                    return
                }
                // ③ 找不到原文：普通模式下当作内容输入；AI 模式交给模型理解
                if !allowAI {
                    DispatchQueue.main.async { self.insert(text.trimmingCharacters(in: .whitespacesAndNewlines), target: target, done: done) }
                    return
                }
                if self.rewriteHandler != nil {
                    DispatchQueue.main.async { self.rewrite(instruction: VoiceIntentParser.normalize(text), target: target, done: done) }
                } else {
                    done(.fail(self.isTerminal(target) ? "终端里只能修改这一轮（发送前）语音输入的内容，里面没有「\(a)」" : "输入框里没有找到「\(a)」"))
                }
            }
        default:
            queue.async { done(self.perform(edit, target: target)) }
        }
    }

    // MARK: 插入

    private func insert(_ t: String, target: TextFocus, done: @escaping (ExecResult) -> Void) {
        guard !t.isEmpty else { done(.fail("没听清，再说一次")); return }
        TextInserter.insertAsync(t, into: target) { [weak self] ok, method in
            if ok, let self {
                self.lastInsert = (target, t, Date())
                self.queue.async {
                    if let d = self.draft, d.target.isSameElement(as: target) { self.draft = (target, d.text + t) }
                    else { self.draft = (target, t) }
                }
            }
            Log.info("语音输入「\(t)」→ \(ok ? "✓" : "✗") \(method)")
            done(ok ? .ok("已输入") : .fail("没能输入到这个输入框（\(method)）"))
        }
    }

    // MARK: 本地编辑（后台队列同步执行）

    private func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        _ = SystemActions.sendChordResult(keyCode: code, flags: flags)
    }

    /// 快速连发同一个无修饰键（如退格）：每次 1.5ms，整段几乎瞬间完成，只删我们自己输入的那部分
    private func burst(_ code: CGKeyCode, count: Int) {
        guard count > 0 else { return }
        let src = CGEventSource(stateID: .privateState)
        for _ in 0..<count {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = []
                e.setIntegerValueField(.eventSourceUserData, value: EventSynth.marker)
                e.post(tap: .cghidEventTap)
            }
            usleep(1_500)
        }
        usleep(30_000)   // 让目标应用处理完再继续
    }

    private func value(of t: TextFocus) -> String? { t.element.string(kAXValueAttribute) }

    private func selectedRange(of t: TextFocus) -> CFRange? {
        guard let r = t.element.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(r as! AXValue, .cfRange, &range) ? range : nil
    }

    /// 终端：从提示符所在行到光标所在行共几行（Claude Code 的「❯」、框线、常见 shell 提示符）
    private func terminalInputLineCount(_ t: TextFocus) -> Int? {
        guard let v = value(of: t), let r = t.element.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &range) else { return nil }
        let ns = v as NSString
        let lines = ns.substring(to: max(0, min(range.location, ns.length))).components(separatedBy: "\n")
        let cur = lines.count - 1
        let box = CharacterSet(charactersIn: "─━═╭╮╰╯│┃ ")
        var i = cur
        while i >= max(0, cur - 60) {
            let l = lines[i]
            if l.contains("❯") || l.range(of: "[%$#] ", options: .regularExpression) != nil && i == cur { return cur - i + 1 }
            if l.contains("❯") { return cur - i + 1 }
            if i < cur, !l.isEmpty, l.unicodeScalars.allSatisfy({ box.contains($0) }) { return cur - i }
            i -= 1
        }
        return nil
    }

    /// AI 模式取原文：能读到输入框内容（非终端）就取整段；否则取本轮语音草稿
    func sourceTextForAI(_ t: TextFocus) -> (text: String, wholeField: Bool)? {
        queue.sync {
            if !isTerminal(t), let v = value(of: t), !v.isEmpty { return (v, true) }
            if let d = draft, d.target.isSameElement(as: t), !d.text.isEmpty { return (d.text, false) }
            if let li = lastInsert, li.target.isSameElement(as: t) { return (li.text, false) }
            return nil
        }
    }

    /// AI 改写结果写回
    func applyAIRewrite(_ out: String, source: (text: String, wholeField: Bool)?, target t: TextFocus, completion: @escaping (ExecResult) -> Void) {
        let done: (ExecResult) -> Void = { r in DispatchQueue.main.async { completion(r) } }
        queue.async {
            if let s = source { self.apply(rewritten: out, original: s.text, wholeField: s.wholeField, target: t, done: done) }
            else { self.insert(out, target: t, done: done) }   // 输入框原本是空的：直接写入
        }
    }

    /// 终端：光标所在行、光标之前的文字（Terminal.app 的文本区会报告光标位置）
    private func terminalLineBeforeCursor(_ t: TextFocus) -> String? {
        guard let v = value(of: t), let r = t.element.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(r as! AXValue, .cfRange, &range) else { return nil }
        let ns = v as NSString
        let loc = max(0, min(range.location, ns.length))
        let before = ns.substring(with: NSRange(location: 0, length: loc))
        return before.components(separatedBy: "\n").last
    }

    /// 直接改输入框的值。网页输入框一律不这样改（调用方改用 ⌘A / 退格 / 粘贴等按键）：
    /// Chromium 对 contenteditable 设值是在页面背后直接替换 DOM 文字，不发输入事件，
    /// 富文本编辑器（聊天软件的输入框等）的内部状态跟着错乱，之后粘贴没反应，要等编辑器重新同步才好
    private func setValue(_ v: String, of t: TextFocus) -> Bool {
        guard !t.isWebContent else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(t.element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue else { return false }
        guard t.element.set(kAXValueAttribute, v as CFString) else { return false }
        return value(of: t) == v
    }

    private func perform(_ e: VoiceEdit, target t: TextFocus) -> ExecResult {
        NSRunningApplication(processIdentifier: t.pid)?.activate()
        usleep(60_000)
        let term = isTerminal(t)
        switch e {
        case .clearAll:
            draft = nil
            if !term, let v = value(of: t), !v.isEmpty, setValue("", of: t) { lastRewrite = (t, v, Date()); return .ok("已清空") }
            if term {
                // ⌃U 只清当前行：逐行「清空本行 → 退格并到上一行」，行数从提示符数到光标；在输入开头多按退格不会删过头
                let n = terminalInputLineCount(t) ?? (1 + (draft?.text.filter { $0 == "\n" }.count ?? 0))
                for i in 0..<n {
                    key(32, .maskControl); usleep(20_000)
                    if i < n - 1 { burst(51, count: 1) }
                }
                return .ok(n > 1 ? "已清空 \(n) 行" : "已清空")
            }
            else { key(0, .maskCommand); usleep(40_000); key(51) }  // ⌘A + ⌫
            return .ok("已清空")
        case .deleteLastInsert:
            guard let li = lastInsert, li.target.isSameElement(as: t), Date().timeIntervalSince(li.time) < 600 else {
                return .fail("没有找到刚才输入的内容")
            }
            if !term, let v = value(of: t), v.hasSuffix(li.text), setValue(String(v.dropLast(li.text.count)), of: t) {
                lastInsert = nil
                return .ok("已删掉刚才那句")
            }
            burst(51, count: li.text.count)
            lastInsert = nil
            if let d = draft, d.text.hasSuffix(li.text) { draft = (d.target, String(d.text.dropLast(li.text.count))) } else { draft = nil }
            return .ok("已删掉刚才那句")
        case .deleteLines(let n):
            draft = nil
            if term {
                for _ in 0..<n { key(32, .maskControl); usleep(20_000); burst(51, count: 1) }
                return .ok("已删除 \(n) 行")
            }
            // 原生输入框：直接改内容（删掉光标所在行及其上方共 n 行）
            if let v = value(of: t), let r = t.element.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(r) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(r as! AXValue, .cfRange, &range) {
                    var lines = v.components(separatedBy: "\n")
                    let before = (v as NSString).substring(to: min(range.location, (v as NSString).length))
                    let cur = before.components(separatedBy: "\n").count - 1
                    let start = max(0, cur - n + 1)
                    lines.removeSubrange(start...min(cur, lines.count - 1))
                    if setValue(lines.joined(separator: "\n"), of: t) { lastRewrite = (t, v, Date()); return .ok("已删除 \(n) 行") }
                }
            }
            for _ in 0..<n { key(123, [.maskCommand, .maskShift]); usleep(30_000); key(51); usleep(20_000); key(51); usleep(20_000) }
            return .ok("已删除 \(n) 行")
        case .backspace(let n):
            burst(51, count: n)
            return .ok("已删除 \(n) 个字")
        case .deleteWord:
            if term { key(13, .maskControl) } else { key(51, .maskAlternate) }   // ⌃W / ⌥⌫
            return .ok("已删除一个词")
        case .undo:
            if let lr = lastRewrite, lr.target.isSameElement(as: t), Date().timeIntervalSince(lr.time) < 600, setValue(lr.original, of: t) {
                lastRewrite = nil
                return .ok("已恢复改写前的内容")
            }
            if term { return .fail("终端不支持撤销") }
            key(6, .maskCommand); return .ok("已撤销")
        case .redo:
            key(6, [.maskCommand, .maskShift]); return .ok("已重做")
        case .newline:
            key(36, .maskShift); return .ok("已换行")
        case .send:
            draft = nil
            key(36); return .ok("已发送")
        case .selectAll:
            key(0, .maskCommand); return .ok("已全选")
        case .copy:
            key(8, .maskCommand); return .ok("已复制")
        case .cut:
            key(7, .maskCommand); return .ok("已剪切")
        case .paste:
            key(9, .maskCommand); return .ok("已粘贴")
        case .moveToStart:
            if term { key(0, .maskControl) } else { key(126, .maskCommand) }   // ⌃A / ⌘↑
            return .ok("光标已移到开头")
        case .moveToEnd:
            if term { key(14, .maskControl) } else { key(125, .maskCommand) }  // ⌃E / ⌘↓
            return .ok("光标已移到末尾")
        case .deleteSelection:
            // 激活时选区可能丢了：按长按时记下的选区补回；还是没有就不按退格（否则会删掉光标前的一个字）
            if (selectedRange(of: t)?.length ?? 0) == 0, var r = t.selection, r.length > 0, let v = AXValueCreate(.cfRange, &r) {
                _ = t.element.set(kAXSelectedTextRangeAttribute, v)
                usleep(30_000)
            }
            guard (selectedRange(of: t)?.length ?? 0) > 0 else { return .fail("选中的文字已经取消选择，没有删除") }
            draft = nil
            key(51)
            return .ok("已删除选中的文字")
        default:
            return .fail("不支持的操作")
        }
    }

    // MARK: 改写（模型）

    private func rewrite(instruction: String, target t: TextFocus, done: @escaping (ExecResult) -> Void) {
        guard let handler = rewriteHandler else { done(.fail("改写模型（Codex / Claude Code）正在接入中，暂时只支持本地编辑指令")); return }
        queue.async {
            // 原文：能读到输入框内容（非终端）就改整段；否则改刚才语音输入的那一段
            let term = self.isTerminal(t)
            var source: String?
            var wholeField = false
            if !term, let v = self.value(of: t), !v.isEmpty { source = v; wholeField = true }
            else if let d = self.draft, d.target.isSameElement(as: t) { source = d.text }
            else if let li = self.lastInsert, li.target.isSameElement(as: t) { source = li.text }
            guard let src = source else {
                done(.fail("读不到输入框里的内容，无法改写"))
                return
            }
            DispatchQueue.main.async {
                HUDController.shared.setHint("正在改写…")
                handler(src, instruction) { result in
                    switch result {
                    case .failure(let e):
                        done(.fail("改写失败：\(e.localizedDescription)"))
                    case .success(let out):
                        self.queue.async { self.apply(rewritten: out, original: src, wholeField: wholeField, target: t, done: done) }
                    }
                }
            }
        }
    }

    private func apply(rewritten out: String, original: String, wholeField: Bool, target t: TextFocus, done: @escaping (ExecResult) -> Void) {
        if wholeField {
            if setValue(out, of: t) {
                lastRewrite = (t, original, Date())
                done(.ok("已改写"))
                return
            }
            // 设置不了值：全选后插入
            NSRunningApplication(processIdentifier: t.pid)?.activate()
            usleep(60_000)
            key(0, .maskCommand); usleep(50_000)
        } else {
            // 改写刚才那段：先删掉再插入
            NSRunningApplication(processIdentifier: t.pid)?.activate()
            usleep(60_000)
            burst(51, count: original.count)
        }
        let (ok, method) = TextInserter.insert(out, into: t)
        if ok {
            lastInsert = (t, out, Date())
            lastRewrite = wholeField ? (t, original, Date()) : nil
            draft = wholeField ? nil : (t, out)
        }
        done(ok ? .ok("已改写") : .fail("改写结果没能写回输入框（\(method)）"))
    }
}
