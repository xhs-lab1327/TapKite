// Composer.swift — 字条：AI 手势之后打字用的那张小条（判断和文字在 ComposerModel.swift）
//
// 和说话的胶囊是两样东西：胶囊在「听」，字条是用户自己慢慢写的地方，所以没有声纹、不跟着按键跳，只有一圈静止的细彩边。
//
// 排版（黑底白字，和胶囊同一套颜色；宽度固定，最矮 44pt、两头圆角 22pt，内容多了往上或往下长）：
//   ┌──────────────────────────────────────────────────┐
//   │          [Safari · 选中 120 字 ✕] [截图 ✕]         │  带上的东西（有才出现）
//   │ ✦ 自动 ▾  把这段改得口语一点▏          ＋  ⌖  ↑  │  左：去向；中：字（1~6 行）；右：加东西、指一处、话筒 / 发出
//   └──────────────────────────────────────────────────┘
// - 指一处还能这样进：正在写的时候再按一次唤起字条的快捷键（默认连按两下左 ⌘；停着的字条是先回到字条）。正在指时 Esc、
//   那个修饰键再按一下（组合键是再按一次）都是不指了。
// - 去向：点左边那一小块或按 Tab 出列表，↑↓ / Tab 挪，回车选，Esc 收起。⌘N 直接选新对话；⌘1、⌘2… 选右上角那一排对话
//   从左往右数第几个（列表里每行后面写着）。
// - 写的时候新带上的东西（指的别处、截的图、贴的文件）是插在光标处的一个小标签（输入框里的附件字符，ComposerTokenCell）：
//   写句子时可以直接指着它说；删掉它 = 不带这一样；发出时换成〔第 2 处：…〕〔附件 1：…〕，编号和给 AI 的各块内容对得上。
//   打开时自动带上的那一处（长按处 / 前台窗口）在上面那排，它是默认的「这里」。
// - 带上的东西：长按处的场景自动在；⌘V 贴图 / 文件、拖文件进来；右边的「指一处」按钮、「＋」里也有（点一下屏幕上的某处，把那里带上，
//   和长按取到的东西一样）、截一块屏幕；字条开着时再长按别处也是把那里带上（Coordinator 调 beginScene / finishScene）；
//   每个标签可以 ✕ 掉，输入框空着时按退格去掉最后一个。
// - 回车发出，⇧回车换行，Esc 丢掉（10 分钟内下次打开按 ↑ 拿回来）。
// - 拖字条上没有字和按钮的地方（上下沿、标签那排的空处）可以把它挪开。
// - 有内容时点别处：停在原地变淡，点它接着写。空的直接收起（鼠标还按着时等松手再看：可能正在长按别处）。
// - 鼠标停在标签上（上面那排的、句子里的都一样；停 0.35 秒）：字条旁边出它的预览 —— 这一样到底带了什么（是哪个窗口、
//   选中的原文开头一段、终端最后几行、截下来的图；没给全的写明还有多少），挪开就收。点一下标签：预览留着，再点一下、
//   接着打字、Esc 收起。别的列表开着、留着另一个预览时，鼠标停出来的不抢它的位置。
// - 话筒：说的话直接进字条（接在已打的字后面），说完回到打字；录音和识别还是 Coordinator 管。
//
// 面板：一块固定大小的透明画布（能成为 key、不激活本应用，前台应用不变），字条和列表在画布里由 SwiftUI 排版和做动画，
// 不用每帧改窗口大小。画布透明的地方不接点击（系统按透明度放行）。输入框是 NSTextView（输入法、撤销、选区都是系统的）。
// 对外坐标是 CG 全局坐标；所有 API 在主线程调用。
import Cocoa
import SwiftUI
import UniformTypeIdentifiers

final class Composer: NSObject, NSTextViewDelegate {
    static let shared = Composer()

    /// 长按处的输入框
    struct Field {
        var app: String
        var bundleID: String?
        /// 输入框里现在有多少字
        var chars: Int
        /// 输入框里的字（预览里给开头一段看）
        var text: String? = nil
        /// 调用方的东西（TextFocus），发出时原样交回
        var payload: Any
    }

    struct Request {
        /// 长按处（快捷键唤起时是光标 / 窗口处）
        var point: CGPoint
        /// 从说话的胶囊切过来：接在胶囊的位置上（底边对齐，往上长）
        var capsule: CGRect? = nil
        /// 长按处的输入框的位置：别盖住它
        var avoid: CGRect? = nil
        var field: Field? = nil
        /// 已经说了的话
        var text = ""
        /// 调用方要记的东西（这次用的 AI 服务），发出时原样交回
        var owner: Any? = nil
    }

    /// 发出去的那一份
    struct Draft {
        var text: String
        var destination: ComposerDestination
        /// 还带着长按处的输入框：Field.payload
        var field: Any?
        /// 带上的各处（finishScene 给的 payload），按加的先后
        var scenes: [Any]
        /// 贴进来 / 截下来的图和文件
        var files: [String]
        var anchor: CGPoint
        var owner: Any?
    }

    /// 去向列表要的东西（调用方现算）
    struct Route {
        var candidates: [RouteCandidate] = []
        /// 标了星、现在没开着的对话：列表里能选（重新打开接着问），自动判断不考虑它们
        var starred: [RouteCandidate] = []
        var running: Set<String> = []
        var preview: RouteDecision? = nil
        /// 右上角那一排对话从左往右的 id：⌘1、⌘2… 选的就是它们
        var numbered: [String] = []
    }

    // MARK: 调用方接上

    /// 现在有哪些对话、自动会去哪（text：已经打的字；scene：第一处的 payload；field：还带着的输入框；
    /// extra：除了第一处还带了别的——另外指的地方、图、文件）
    var route: ((_ text: String, _ scene: Any?, _ field: Any?, _ extra: Bool) -> Route)?
    /// 回车：发出。返回 false = 这会儿发不了（AI 服务没准备好…），字条留着
    var submit: ((Draft) -> Bool)?
    /// 点了话筒（带上已打的字）。返回 false = 没能开始
    var startVoice: ((_ typed: String) -> Bool)?
    /// 在听时又点了话筒：说完了
    var stopVoice: (() -> Void)?
    /// 在听时按了 Esc：这一段不要了（已经打的字还在）
    var cancelVoice: (() -> Void)?
    /// 点了「指一处」之后在屏幕上点的那一点（CG）：调用方去取那里的场景（beginScene / finishScene）
    var pickScene: ((CGPoint) -> Void)?
    /// 唤起字条的快捷键现在怎么说（字条开着时再按一次是指一处，见 pickFromHotkey）：指一处的那句说明里写上。没设快捷键 = nil
    var pickKeys: (() -> ComposerPickHint.Keys?)?

    // MARK: 状态

    private let model = ComposerViewModel()
    private let panel = ComposerPanel()
    private let textView = ComposerTextView()
    private let scroll = NSScrollView()

    private struct SceneItem {
        let id: Int
        var isField: Bool
        var pending: Bool
        var facts: ComposerSceneFacts?
        var bundleID: String?
        var payload: Any?
        /// 写的时候另外带上的：是输入框里的一个小标签（在不在看 inText）；否则在上面那排
        var inline = false
    }
    /// 贴进来 / 截下来的图和文件：都是输入框里的小标签
    private struct FileItem {
        let id: Int
        let path: String
        let screenshot: Bool
    }
    private var request = Request(point: .zero)
    private var scenes: [SceneItem] = []
    private var files: [FileItem] = []
    private var destination: ComposerDestination = .auto
    private var lastRoute = Route()
    private var nextID = 1
    /// 打开时自动带上的那一处（长按处 / 前台窗口）的编号：它不算「自己加的东西」
    private var autoSceneID = 0
    private var generation = 0
    private var onScreen = false
    private var canvasRect: CGRect = .zero
    /// 截屏、说话时会暂时失去键盘焦点：不算「点了别处」
    private var suspended = false
    private var parkWork: DispatchWorkItem?
    private var routeWork: DispatchWorkItem?
    /// Esc 丢掉的那一份（10 分钟内 ↑ 拿回来）
    private var kept: (text: String, rich: NSAttributedString?, scenes: [SceneItem], files: [FileItem], at: Date)?
    /// 说话前已经打的字（没说成时放回去）
    private var typedBeforeVoice = ""
    /// 正在「指一处」：屏幕上盖着一层接下一次点击的面板
    private var picker: ComposerPicker?
    /// 光球还在路上的那几样：落下之前不出标签
    private var flying = Set<Int>()
    /// 输入框里现在有哪些小标签（编号）。小标签被删掉的那一样不算带着，但先留着：撤销能把它拿回来
    private var inText = Set<Int>()
    private var syncing = false
    /// 正在拖字条：按下时鼠标在哪（NS 坐标）、画布在哪（CG）
    private var dragStart: (mouse: NSPoint, canvas: CGPoint)?
    /// 鼠标停在标签上：等一下再出预览；挪开了：等一下再收
    private var hoverWork: DispatchWorkItem?
    /// 点了一下留住的那个预览（鼠标挪开也不收）；鼠标停出来的不记
    private var pinnedInfo: Int?

    private override init() {
        super.init()
        let host = ComposerHostingView(rootView: ComposerCanvas(model: model, textHost: AnyView(ComposerTextHost(scroll: scroll)),
                                                              actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        panel.onKey = { [weak self] key in self?.keyChanged(key) }
        panel.onShortcut = { [weak self] e in self?.handleShortcut(e) ?? false }
        panel.contentHit = { [weak self] p in self?.contains(p) ?? false }
        configureText()
    }

    private var actions: ComposerActions {
        ComposerActions(
            token: { [weak self] in self?.toggleMenu(.destinations) },
            add: { [weak self] in self?.toggleMenu(.add) },
            pick: { [weak self] in self?.togglePick() },
            mic: { [weak self] in self?.micTapped() },
            send: { [weak self] in self?.trySubmit() },
            removeChip: { [weak self] id in self?.removeChip(id) },
            chipInfo: { [weak self] id in self?.toggleChipInfo(id) },
            chipHover: { [weak self] id, inside in self?.hoverChip(inside ? id : nil) },
            drag: { [weak self] ended in self?.dragged(ended: ended) },
            pickRow: { [weak self] i in self?.pickMenuRow(i) },
            hoverRow: { [weak self] i in self?.hoverMenuRow(i) },
            drop: { [weak self] urls in self?.addFiles(urls.map(\.path)) })
    }

    // MARK: - 对外

    /// 字条在屏幕上（在写，或者停着）
    var isOpen: Bool { onScreen && !model.leaving }
    var isListening: Bool { model.listening }
    /// 调用方记在这张字条上的东西（这次用的 AI 服务）；服务换了，调用方会改记成新的
    var owner: Any? {
        get { request.owner }
        set { request.owner = newValue }
    }
    var anchor: CGPoint { request.point }
    /// 还带着的输入框（Field.payload）
    var field: Any? { scenes.contains { $0.isField } ? request.field?.payload : nil }

    /// 打开一张新的字条（已经有一张：换掉，原来的草稿留着可以拿回来）。返回第一处的编号：场景取到后用 finishScene 填上
    @discardableResult
    func open(_ r: Request) -> Int {
        if isOpen { keepDraft() }
        generation += 1
        parkWork?.cancel(); parkWork = nil
        routeWork?.cancel(); routeWork = nil
        request = r
        scenes = []
        files = []
        flying = []
        inText = []
        destination = .auto
        suspended = false
        typedBeforeVoice = ""
        textView.isEditable = true   // 上一张还在淡出时就开了新的：那时输入框是关着的
        let first = nextID
        nextID += 1
        autoSceneID = first
        var facts: ComposerSceneFacts?
        if let f = r.field { facts = ComposerSceneFacts(app: f.app, field: f.chars, fieldText: f.text) }
        scenes.append(SceneItem(id: first, isField: r.field != nil, pending: true, facts: facts, bundleID: r.field?.bundleID, payload: nil))

        setText(r.text)
        withTransaction(Self.still) {
            model.shown = false
            model.leaving = false
            model.parked = false
            model.listening = false
            model.menu = nil
            model.placeholder = placeholder
            model.shakeToken = 0
        }
        rebuildChips(animated: false)
        place()
        present()
        refreshRoute()
        focus()
        return first
    }

    /// 再带上一处：光标处插一个「正在看这里…」的小标签。返回编号；带满了返回 nil。
    /// from：指的 / 长按的那一点（CG）——光从那一点周围汇聚起来、飞到光标处，落下了小标签才出来（减弱动态时直接出）
    func beginScene(from point: CGPoint? = nil) -> Int? {
        guard isOpen, carried < ComposerChips.max else { return nil }
        let id = nextID
        nextID += 1
        scenes.append(SceneItem(id: id, isField: false, pending: true, facts: nil, bundleID: nil, payload: nil, inline: true))
        contentAdded()
        guard let point, let landing = landingPoint, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !debugNoKey else {
            insertToken(id)
            return id
        }
        flying.insert(id)
        syncFull()
        let g = generation
        ComposerFlight.play(from: .point(point), to: landing) { [weak self] in
            guard let self else { return }
            // 路上没取到东西的那一处已经去掉了：不出标签
            if self.generation == g, self.scenes.contains(where: { $0.id == id }) { self.insertToken(id) }
            self.flying.remove(id)
            self.syncFull()
        }
        return id
    }

    /// 新的小标签会落在哪（CG）：输入框里光标的位置
    private var landingPoint: CGPoint? {
        guard let f = frame else { return nil }
        guard textView.window != nil else { return CGPoint(x: f.midX, y: f.midY) }
        let caret = textView.firstRect(forCharacterRange: textView.selectedRange(), actualRange: nil)
        guard caret.origin.x.isFinite, caret.origin.y.isFinite, caret != .zero else { return CGPoint(x: f.midX, y: f.midY) }
        let p = ScreenGeometry.toCG(NSPoint(x: caret.minX + 12, y: caret.midY))
        // 光标滚出了输入框（字多了在里面滚）：落在字条上
        return f.insetBy(dx: -8, dy: -8).contains(p) ? p : CGPoint(x: f.midX, y: f.midY)
    }

    /// 场景取到了（payload 为 nil = 没取到：这个标签去掉；长按处的输入框那一个留着）
    func finishScene(_ id: Int, facts: ComposerSceneFacts?, bundleID: String?, payload: Any?) {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return }
        scenes[i].pending = false
        scenes[i].payload = payload
        if scenes[i].isField, var f = facts {
            // 长按处的输入框：标签上的字不变，点开看到的说明补上窗口、选区这些
            f.field = scenes[i].facts?.field ?? f.field
            f.fieldText = scenes[i].facts?.fieldText ?? f.fieldText
            scenes[i].facts = f
        }
        if !scenes[i].isField {
            guard payload != nil, let facts else {
                scenes.remove(at: i)
                removeToken(id)
                rebuildChips(animated: true)
                return
            }
            scenes[i].facts = facts
            scenes[i].bundleID = bundleID
        }
        rebuildChips(animated: true)
        refreshToken(id)
        scheduleRoute()
    }

    /// 贴进来 / 拖进来 / 截下来的图和文件：每样在光标处插一个小标签
    func addFiles(_ paths: [String], screenshot: Bool = false) {
        guard isOpen else { return }
        var added = 0
        for p in paths where !liveFiles.contains(where: { $0.path == p }) && carried < ComposerChips.max {
            files.removeAll { $0.path == p }   // 带过又删掉的：重新带一次
            files.append(FileItem(id: nextID, path: p, screenshot: screenshot))
            insertToken(nextID)
            nextID += 1
            added += 1
        }
        guard added > 0 else { if !paths.isEmpty { shake() }; return }
        Log.info("字条：带上 \(added) 个\(screenshot ? "截图" : "附件")（现在 \(carried) 样）")
        contentAdded()
    }

    /// 内置识别的最终结果比切换晚一点到：输入框里还是 old（用户没动过）就换成 new
    func replaceText(_ new: String, ifStill old: String) {
        guard isOpen, new != old, textView.string == old, !textView.hasMarkedText() else { return }
        setText(new, keepTokens: true)
    }

    /// 开始听了：说的话直接显示在字条里（这期间不能打字）
    func setListening(_ on: Bool) {
        guard isOpen, on != model.listening else { return }
        suspended = on
        textView.isEditable = !on
        // 在听时点字条不拿键盘焦点：交给输入法听写时，键盘焦点得留在暂存框上，字才上得了屏
        if on { panel.allowsKey = false }
        withAnimation(ComposerAnim.state) {
            model.listening = on
            model.parked = false
            model.menu = nil
        }
        if !on { focus() }
    }

    /// 在听时：已打的字 + 说到现在的话
    func showVoice(_ text: String) {
        guard isOpen, model.listening else { return }
        setText(text, keepTokens: true)
    }

    /// 说完了：换上整句（nil = 这一段不要了，换回说话前打的字），回到打字。
    /// settle：先等这么久再拿回键盘焦点（取消时输入法还在收尾，马上拿回来的话它丢掉的那段字会上屏到字条里）
    func endVoice(text: String?, settle: TimeInterval = 0) {
        guard isOpen else { return }
        setText(text ?? typedBeforeVoice, keepTokens: true)
        guard settle > 0, model.listening else { setListening(false); return }
        withAnimation(ComposerAnim.state) { model.listening = false }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self, self.generation == g, self.onScreen, !self.model.listening else { return }
            self.suspended = false
            self.textView.isEditable = true
            self.focus()
        }
    }

    /// 发出去的那句没办成（改写失败…）：留着，下次打开按 ↑ 拿回来
    func keep(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        kept = (text, nil, [], [], Date())
    }

    /// 这一点（CG）是不是落在字条或它的列表上（画布其余的地方是透明的，不算）
    func contains(_ p: CGPoint) -> Bool {
        guard isOpen, let f = frame else { return false }
        if f.insetBy(dx: -4, dy: -4).contains(p) { return true }
        // 列表开着：字条长过去的那一边、和字条一样宽的一条都算（列表多高没量，按整条算）
        guard model.menu != nil else { return false }
        let column = CGRect(x: f.minX, y: canvasRect.minY, width: f.width, height: canvasRect.height)
        return column.contains(p) && (model.growDown ? p.y >= f.maxY : p.y <= f.minY)
    }

    /// 收起（animated：淡出）。keep：草稿留着可以拿回来
    func close(keep: Bool = false, animated: Bool = true) {
        guard onScreen else { return }
        if keep { keepDraft() }
        generation += 1
        let g = generation
        parkWork?.cancel(); parkWork = nil
        routeWork?.cancel(); routeWork = nil
        textView.isEditable = false   // 淡出这一下还是 key：再按的键不收
        picker?.end()
        picker = nil
        guard animated else { finishClose(); return }
        withAnimation(ComposerAnim.leave) { model.leaving = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) { [weak self] in
            guard let self, self.generation == g else { return }
            self.finishClose()
        }
    }

    /// 字条在屏幕上的外框（CG）：发出后处理中的胶囊接在这里
    var frame: CGRect? {
        guard onScreen, canvasRect.width > 0 else { return nil }
        let m = ComposerMetrics.self
        let h = model.cardHeight
        let y = model.growDown ? canvasRect.minY + m.inset : canvasRect.maxY - m.inset - h
        return CGRect(x: canvasRect.minX + m.inset, y: y, width: model.width, height: h)
    }

    /// 字条不动的那条边上 44pt 高的一条（CG）：发出后处理中的胶囊接在这里
    var capsuleFrame: CGRect? {
        guard let f = frame else { return nil }
        let h = ComposerMetrics.minHeight
        return CGRect(x: f.minX, y: model.growDown ? f.minY : f.maxY - h, width: f.width, height: h)
    }

    /// 快捷键再按一次：回到字条接着写（停着的拿回键盘焦点）
    func activate() {
        guard isOpen, !model.listening else { return }
        focus()
    }

    /// 正在这张字条上写（键盘在它这儿，没停着）
    var isActive: Bool { isOpen && !model.parked && (panel.isKeyWindow || debugNoKey) }
    /// 正等着在屏幕上点一下（指一处）
    var isPicking: Bool { picker != nil }

    /// 正在写的时候又按了一次唤起的快捷键：进指一处（和点那个按钮一样；带满了字条晃一下）
    func pickFromHotkey() {
        guard isOpen, !model.listening, picker == nil else { return }
        beginPick()
    }

    /// 正在指的时候按了取消的键（唤起的那个修饰键再按一下 / 组合键再按一次）：不指了
    func cancelPick() { endPick() }

    // MARK: - 打开、收起

    private static var still: Transaction {
        var t = Transaction()
        t.disablesAnimations = true
        return t
    }

    private var placeholder: String {
        Self.placeholder(field: request.field != nil, kept: kept.map { ComposerDraftRule.alive(keptAt: $0.at) } ?? false)
    }

    /// 输入框空着时的那句话。要一行放得下（右边有三个按钮，位置不宽；放不下会被截成省略号）：
    /// 有没发的草稿能拿回来时只说这一件
    static func placeholder(field: Bool, kept: Bool) -> String {
        if kept { return "↑ 拿回刚才没发的，或者直接写" }
        return field ? "要怎么改，或者问点什么" : "问点什么，或者让 AI 做件事"
    }

    private func present() {
        panel.allowsKey = true
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        SpaceGuard.ensureVisible(panel, "字条")
        onScreen = true
        panel.contentView?.layoutSubtreeIfNeeded()
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            guard let self, self.generation == g, self.onScreen else { return }
            withAnimation(ComposerAnim.appear) { self.model.shown = true }
        }
    }

    private func finishClose() {
        picker?.end()
        picker = nil
        panel.allowsKey = false
        panel.orderOut(nil)
        onScreen = false
        suspended = false
        textView.isEditable = true
        withTransaction(Self.still) {
            model.shown = false
            model.leaving = false
            model.parked = false
            model.listening = false
            model.menu = nil
            model.chips = []
        }
        scenes = []
        files = []
        flying = []
        setText("")
    }

    /// 键盘焦点给输入框（不激活本应用）。没拿到就再试一次；还是拿不到就停着，点一下再写
    private func focus() {
        guard onScreen, !model.leaving, !model.listening, !debugNoKey else { return }
        panel.allowsKey = true
        panel.makeKey()
        panel.makeFirstResponder(textView)
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.generation == g, self.onScreen, !self.suspended, !self.panel.isKeyWindow else { return }
            Log.diag("字条：没拿到键盘焦点，再试一次")
            self.panel.makeKey()
            self.panel.makeFirstResponder(self.textView)
        }
    }

    /// 点了字条上的按钮之后：输入框接着拿键盘焦点
    private func refocus() {
        if panel.isKeyWindow { panel.makeFirstResponder(textView) } else { focus() }
    }

    private func keyChanged(_ key: Bool) {
        guard onScreen, !model.leaving else { return }
        parkWork?.cancel(); parkWork = nil
        if key {
            if model.parked { withAnimation(ComposerAnim.state) { model.parked = false } }
            panel.makeFirstResponder(textView)
            return
        }
        guard !suspended else { return }
        // 点了别处。稍等一下：自己切换时也会短暂失去 key
        let g = generation
        let settle = DispatchWorkItem { [weak self] in
            guard let self, self.generation == g, self.onScreen, !self.suspended, !self.panel.isKeyWindow else { return }
            guard self.worthKeeping else { self.leaveIfStillEmpty(g); return }
            withAnimation(ComposerAnim.state) {
                self.model.parked = true
                self.model.menu = nil
            }
            self.scheduleParkExpiry()
        }
        parkWork = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: settle)
    }

    /// 自己加了几样东西（打开时自动带上的那一处不算）
    private var addedCount: Int { liveScenes.filter { $0.id != autoSceneID }.count + liveFiles.count }

    /// 现在带着的各处 / 附件：小标签被删掉的不算（光球还在路上的算）
    private var liveScenes: [SceneItem] { scenes.filter { !$0.inline || flying.contains($0.id) || inText.contains($0.id) } }
    private var liveFiles: [FileItem] { files.filter { flying.contains($0.id) || inText.contains($0.id) } }
    /// 一共带了几样
    private var carried: Int { liveScenes.count + liveFiles.count }

    /// 有字，或者自己加了东西
    /// 收起后留着、按 ↑ 还能拿回来的那份没发的话还在不在
    var holdsDraft: Bool { kept.map { ComposerDraftRule.alive(keptAt: $0.at) } ?? false }

    private var worthKeeping: Bool { ComposerDraftRule.worthKeeping(text: textView.string, added: addedCount) }

    /// 空着点了别处：直接收起（一口气淡出，不先变暗再等）。鼠标还按着时先不收：可能正在长按别处、要把那里也带上，
    /// 等松手再看（那时带上了东西、或者字条拿回了键盘，就留着）
    private func leaveIfStillEmpty(_ g: Int) {
        guard generation == g, onScreen, !model.leaving, !panel.isKeyWindow, !suspended, !worthKeeping, picker == nil else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            let again = DispatchWorkItem { [weak self] in self?.leaveIfStillEmpty(g) }
            parkWork = again
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: again)
            return
        }
        Log.info("字条：空着点了别处，收起")
        close()
    }

    /// 停着时加了东西（再长按了一处）：不再等着「空的自己收起」，改成有内容的那种停法
    private func contentAdded() {
        if model.parked { scheduleParkExpiry() }
    }

    /// 有内容的字条停着：一直没回来就到点收起（草稿照样留着能拿回来），不让一张忘了的字条一直接着之后的长按
    private func scheduleParkExpiry() {
        parkWork?.cancel()
        let g = generation
        let expire = DispatchWorkItem { [weak self] in
            guard let self, self.generation == g, self.onScreen, self.model.parked, !self.suspended else { return }
            Log.info("字条：停了 \(Int(ComposerDraftRule.parkFor / 60)) 分钟没回来，收起（草稿留着）")
            self.close(keep: true)
        }
        parkWork = expire
        DispatchQueue.main.asyncAfter(deadline: .now() + ComposerDraftRule.parkFor, execute: expire)
    }

    private func keepDraft() {
        guard worthKeeping else { return }
        kept = (textView.string, textView.attributedString().copy() as? NSAttributedString,
                liveScenes.filter { !$0.isField && !$0.pending && $0.payload != nil }, liveFiles, Date())
    }

    /// ↑：把刚才没发的拿回来（字换上，带的东西接在后面）
    private func restoreKept() -> Bool {
        guard let k = kept, ComposerDraftRule.alive(keptAt: k.at), textView.string.isEmpty else { return false }
        kept = nil
        // 东西先放回来（编号不变，句子里的小标签认的是编号），再换上那段带着小标签的字；放不下、文件已经没了的，
        // 它的小标签在换字时自己去掉（syncTokens）
        var n = carried
        for s in k.scenes where n < ComposerChips.max {
            scenes.append(s)
            n += 1
        }
        for f in k.files where n < ComposerChips.max && FileManager.default.fileExists(atPath: f.path) {
            files.append(f)
            n += 1
        }
        if let rich = k.rich { setRich(rich) } else { setText(k.text) }
        model.placeholder = placeholder
        rebuildChips(animated: true)
        Log.info("字条：拿回刚才没发的（\(k.text.count) 字，\(k.scenes.count + k.files.count) 样东西）")
        return true
    }

    // MARK: - 发出、取消

    private func trySubmit(waited: Int = 0) {
        guard isOpen, !model.listening else { return }
        // 什么都没打（只有小标签不算打了字）：带了图 / 文件就替他问一句，否则接着打
        let wordless = bareText.isEmpty
        if wordless, liveFiles.isEmpty { return }
        // 场景还没取完（应用卡）：最多再等 1 秒
        if liveScenes.contains(where: { $0.pending }), waited < 20 {
            let g = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.generation == g else { return }
                self.trySubmit(waited: waited + 1)
            }
            return
        }
        refreshRoute()
        let text = wordless ? ComposerChips.defaultQuestion(count: liveFiles.count) : plainText().trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = Draft(text: text, destination: destination, field: field, scenes: liveScenes.compactMap(\.payload),
                          files: liveFiles.map(\.path), anchor: request.point, owner: request.owner)
        guard submit?(draft) ?? false else { shake(); return }
        kept = nil
        close()
    }

    private func cancel() {
        guard isOpen else { return }
        Log.info("字条：取消\(worthKeeping ? "（草稿留 10 分钟）" : "")")
        close(keep: true)
    }

    private func shake() { model.shakeToken += 1 }

    // MARK: - 去向

    private func scheduleRoute() {
        routeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refreshRoute() }
        routeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    /// 重新问一次有哪些对话、自动会去哪；选的去向不在了就退回自动
    private func refreshRoute() {
        routeWork?.cancel(); routeWork = nil
        guard onScreen else { return }
        lastRoute = route?(plainText(), liveScenes.first?.payload, field, addedCount > 0) ?? Route()
        let pickable = lastRoute.candidates + lastRoute.starred
        destination = ComposerDestinations.valid(destination, candidates: pickable, hasField: field != nil)
        let token = ComposerDestinations.token(destination, candidates: pickable, preview: lastRoute.preview)
        if token != model.token { withAnimation(ComposerAnim.state) { model.token = token } }
        if case .destinations = model.menu?.kind {
            model.menu?.rows = destinationRows
            model.menu?.footer = destinationFooter
        }
    }

    private var destinationRows: [ComposerMenu.Row] {
        ComposerDestinations.rows(candidates: lastRoute.candidates, starred: lastRoute.starred, running: lastRoute.running,
                                  field: field != nil ? request.field?.app : nil, preview: lastRoute.preview,
                                  numbered: lastRoute.numbered).map { r in
            ComposerMenu.Row(id: r.id, title: r.title, detail: r.detail, symbol: r.symbol, icon: r.bundleID.flatMap(ComposerIcons.app),
                             checked: r.destination == destination, destination: r.destination, trailing: r.key)
        }
    }

    /// 去向列表底下的一句：右上角有对话时说 ⌘1、⌘2… 是怎么数的
    private var destinationFooter: String? { lastRoute.numbered.isEmpty ? nil : ComposerDestinations.numberedHint }

    /// 在字条里按了 ⌘N / ⌘1、⌘2…：直接选去向（新对话 / 右上角那一排从左往右数第几个对话）。那个位置上没有对话：字条晃一下。
    /// 返回 false = 不是这几个键
    private func pickShortcut(_ key: String) -> Bool {
        guard ComposerDestinations.isShortcut(key) else { return false }
        guard isOpen, picker == nil else { return true }
        refreshRoute()
        guard let d = ComposerDestinations.shortcut(key, numbered: lastRoute.numbered),
              ComposerDestinations.valid(d, candidates: lastRoute.candidates + lastRoute.starred, hasField: field != nil) == d else {
            shake()
            return true
        }
        destination = d
        Log.info("字条：去向（⌘\(key.uppercased())）→ \(d)")
        refreshRoute()
        return true
    }

    private func toggleMenu(_ kind: ComposerMenu.Kind) {
        guard isOpen, !model.listening else { return }
        if model.menu?.kind == kind { closeMenu(); return }
        if model.menu == nil { reflow() }   // 列表要出来了：先看往哪边放得下
        switch kind {
        case .destinations:
            refreshRoute()
            let rows = destinationRows
            let sel = rows.firstIndex { $0.checked } ?? 0
            withAnimation(ComposerAnim.state) {
                model.menu = ComposerMenu(kind: .destinations, rows: rows, selected: sel, footer: destinationFooter)
            }
        case .add:
            withAnimation(ComposerAnim.state) {
                model.menu = ComposerMenu(kind: .add, rows: Self.addRows(full: carried >= ComposerChips.max),
                                          selected: 0, footer: Self.addFooter)
            }
        case .hint, .info:
            break   // 指一处的那句说明由 beginPick 开，标签的说明由 toggleChipInfo 开
        }
        refocus()
    }

    private func closeMenu() {
        hoverWork?.cancel(); hoverWork = nil
        pinnedInfo = nil
        guard model.menu != nil else { return }
        withAnimation(ComposerAnim.state) { model.menu = nil }
    }

    /// 鼠标移到列表的哪一行，哪一行亮（和 ↑↓ / Tab 挪的是同一个高亮）
    private func hoverMenuRow(_ index: Int) {
        guard var m = model.menu, m.rows.indices.contains(index), m.selected != index else { return }
        m.selected = index
        model.menu = m
    }

    private func stepMenu(_ delta: Int) {
        guard var m = model.menu, !m.rows.isEmpty else { return }
        m.selected = ((m.selected + delta) % m.rows.count + m.rows.count) % m.rows.count
        model.menu = m
    }

    private func pickMenuRow(_ index: Int? = nil) {
        guard let m = model.menu, let row = m.rows[safe: index ?? m.selected] else { return }
        closeMenu()
        switch m.kind {
        case .destinations:
            guard let d = row.destination else { return }
            destination = d
            Log.info("字条：去向 → \(row.id.hasPrefix("c:") ? "接着「\(row.title)」" : row.title)")
            refreshRoute()
        case .add:
            if row.id == "pick" { beginPick() } else { captureScreen() }
            return
        case .hint, .info:
            break
        }
        refocus()
    }

    /// 「＋」里的两行。指一处在话筒旁边也有一个按钮（最常用，少点一下）；这里留着是让人知道有这么个东西、快捷键是什么
    static func addRows(full: Bool) -> [ComposerMenu.Row] {
        return [
            ComposerMenu.Row(id: "pick", title: CarryTools.pickTitle, detail: full ? fullHelp : CarryTools.pickDetail,
                             symbol: pickSymbol, icon: nil, checked: false, destination: nil, trailing: pickKey),
            ComposerMenu.Row(id: "shot", title: CarryTools.shotTitle, detail: full ? fullHelp : CarryTools.shotDetail,
                             symbol: CarryTools.shotSymbol, icon: nil, checked: false, destination: nil, trailing: CarryTools.shotKey),
        ]
    }
    static let addFooter = "⌘V 贴图片或文件，也可以把文件拖进来\n在别处长按，也是把那里带上\n带上的会插在光标处，删掉它就是不带了"
    static let addHelp = "带上别的：指一处、截一块屏幕、图片、文件"
    static let pickKey = CarryTools.pickKey
    /// 「指一处」的图标（对话卡片的输入胶囊上也是这个，见 CarryTools）
    static let pickSymbol = CarryTools.pickSymbol
    /// 「指一处」那个按钮：鼠标停上去看到的说明（带满了就只说带满了）
    static func pickHelp(full: Bool) -> String {
        full ? fullHelp : "指一处：点一下屏幕上的东西，把它带上（\(pickKey)）"
    }
    static let fullHelp = "已经带满 \(ComposerChips.max) 样了"
    /// 进了指一处，字条旁边的那几句：怎么做、怎么取消，顺便说快捷键（下次不用找按钮）
    static func pickHint(_ keys: ComposerPickHint.Keys?) -> String { ComposerPickHint.text(pickKey: pickKey, keys: keys) }

    // MARK: - 指一处

    /// 屏幕上盖一层接点击的面板（这一下不落到下面的应用上），点的那一点交给调用方去取场景：和长按取到的是同一套东西
    private func beginPick() {
        guard isOpen, !model.listening, picker == nil else { return }
        guard carried < ComposerChips.max else { shake(); return }
        let p = ComposerPicker()
        p.onPick = { [weak self] point in
            guard let self else { return }
            self.endPick()
            Log.info("字条：指一处 (\(Int(point.x)),\(Int(point.y)))")
            self.pickScene?(point)
        }
        p.onCancel = { [weak self] in self?.endPick() }
        picker = p
        p.begin()
        // 字条旁边写一句怎么做（借列表的位置，只有一行说明），「指一处」那个按钮亮着
        withAnimation(ComposerAnim.state) {
            model.picking = true
            model.menu = ComposerMenu(kind: .hint, rows: [], selected: 0, footer: Self.pickHint(pickKeys?()))
        }
        refocus()   // 键盘留在字条上：Esc 取消
    }

    /// 点「指一处」那个按钮：没在指就开始，正在指就不指了
    private func togglePick() {
        if picker != nil { endPick() } else { beginPick() }
    }

    private func endPick() {
        guard let p = picker else { return }
        picker = nil
        p.end()
        withAnimation(ComposerAnim.state) { model.picking = false }
        closeMenu()
        refocus()
    }

    // MARK: - 带上的东西

    /// 上面那排：打开时自动带上的那一处（长按处的场景 / 输入框）。写的时候另外带上的在输入框里（小标签）
    private func rebuildChips(animated: Bool) {
        syncFull()
        var chips: [ComposerChip] = []
        for s in scenes where !s.inline {
            if s.isField, let f = s.facts {
                chips.append(ComposerChip(id: s.id, kind: .field, title: ComposerChips.title(f), bundleID: s.bundleID,
                                          detail: ComposerChips.detail(f)))
            } else if s.pending {
                chips.append(ComposerChip(id: s.id, kind: .pending, title: ComposerChips.pendingTitle))
            } else if let f = s.facts {
                chips.append(ComposerChip(id: s.id, kind: .scene, title: ComposerChips.title(f), bundleID: s.bundleID,
                                          detail: ComposerChips.detail(f)))
            }
        }
        guard chips != model.chips else { return }
        if animated { withAnimation(ComposerAnim.state) { model.chips = chips } }
        else { withTransaction(Self.still) { model.chips = chips } }
    }

    /// 带满了没有（还在飞、还在看的也算）：满了「指一处」那个按钮变淡
    private func syncFull() {
        let full = carried >= ComposerChips.max
        if full != model.full { model.full = full }
    }

    /// 这一样的预览：到底带了些什么（原文开头一段、终端最后几行、截下来的图）；还在看的没有
    private func preview(of id: Int) -> ComposerPreview? {
        if let s = scenes.first(where: { $0.id == id }) { return s.pending ? nil : s.facts.map(ComposerChips.preview) }
        if let f = files.first(where: { $0.id == id }) {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? Int
            return ComposerChips.preview(path: f.path, screenshot: f.screenshot, bytes: bytes)
        }
        return nil
    }

    /// 鼠标要在标签上停这么久才出预览（划过去不算）；挪开这么久才收（从一个标签挪到旁边一个是一次换过去）
    private static let hoverDelay: TimeInterval = 0.35
    private static let hoverLeave: TimeInterval = 0.15

    /// 字条旁边出这一样的预览（借列表的位置）。pinned：点出来的，鼠标挪开也留着
    private func showInfo(_ id: Int, pinned: Bool) {
        guard let p = preview(of: id) else { return }
        hoverWork?.cancel(); hoverWork = nil
        if model.menu == nil { reflow() }   // 预览要出来了：先看往哪边放得下
        pinnedInfo = pinned ? id : nil
        withAnimation(ComposerAnim.state) { model.menu = ComposerMenu(kind: .info(id), rows: [], selected: 0, footer: nil, preview: p) }
    }

    /// 别的东西占着列表的位置（去向、「＋」、指一处的那句、点出来留着的另一个预览）：鼠标停出来的预览不抢
    private var hoverBlocked: Bool {
        guard let m = model.menu else { return false }
        if case .info = m.kind { return pinnedInfo != nil }
        return true
    }

    /// 点了一下标签（上面那排的、句子里的都一样）：字条旁边出它的预览，留着；再点一下、接着打字、Esc 收起。
    /// 鼠标停出来的预览正开着：点一下 = 留着它
    private func toggleChipInfo(_ id: Int) {
        guard isOpen, picker == nil, preview(of: id) != nil else { return }
        hoverWork?.cancel(); hoverWork = nil
        if model.menu?.kind == .info(id) {
            if pinnedInfo == id { closeMenu() } else { pinnedInfo = id }
            refocus()
            return
        }
        showInfo(id, pinned: true)
        refocus()
    }

    /// 鼠标停在哪个标签上（上面那排的、句子里的都一样；nil = 挪开了）：停一下出预览，挪开就收。不拿键盘焦点
    private func hoverChip(_ id: Int?) {
        hoverWork?.cancel(); hoverWork = nil
        guard isOpen, picker == nil, !model.listening, dragStart == nil else { return }
        let work: DispatchWorkItem
        let delay: TimeInterval
        if let id {
            guard model.menu?.kind != .info(id), !hoverBlocked, preview(of: id) != nil else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, self.isOpen, self.picker == nil, !self.model.listening, !self.hoverBlocked else { return }
                self.showInfo(id, pinned: false)
            }
            delay = Self.hoverDelay
        } else {
            guard case .info = model.menu?.kind, pinnedInfo == nil else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, case .info = self.model.menu?.kind, self.pinnedInfo == nil else { return }
                self.closeMenu()
            }
            delay = Self.hoverLeave
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 去掉上面那排的一个标签
    private func removeChip(_ id: Int) {
        if model.menu?.kind == .info(id) { closeMenu() }
        guard let i = scenes.firstIndex(where: { $0.id == id && !$0.inline }) else { return }
        let s = scenes.remove(at: i)
        if s.isField { request.field = nil; model.placeholder = placeholder }
        rebuildChips(animated: true)
        refreshRoute()
        refocus()
    }

    // MARK: - 句子里的小标签

    /// 输入框里的小标签，按出现的先后
    private func tokens() -> [(id: Int, range: NSRange, cell: ComposerTokenCell)] {
        guard let storage = textView.textStorage else { return [] }
        var out: [(id: Int, range: NSRange, cell: ComposerTokenCell)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell else { return }
            out.append((cell.id, NSRange(location: range.location, length: 1), cell))
        }
        return out
    }

    /// 这一样的小标签该画成什么样
    private func tokenLook(_ id: Int) -> (title: String, icon: NSImage?, symbol: String, dim: Bool)? {
        if let s = scenes.first(where: { $0.id == id }) {
            guard !s.pending, let f = s.facts else { return (ComposerChips.pendingTitle, nil, "ellipsis", true) }
            return (ComposerChips.title(f), s.bundleID.flatMap(ComposerIcons.app), "macwindow", false)
        }
        if let f = files.first(where: { $0.id == id }) {
            return (ComposerChips.title(path: f.path, screenshot: f.screenshot), nil, ComposerChips.isImage(f.path) ? "photo" : "doc", false)
        }
        return nil
    }

    /// 在光标处插上这一样的小标签（选中了一段就替换掉；输入法正在组的字先上屏）。能撤销
    private func insertToken(_ id: Int) {
        guard let look = tokenLook(id), let storage = textView.textStorage else { return }
        if textView.hasMarkedText() {
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        }
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ComposerTokenCell(id: id, label: look.title, icon: look.icon, symbol: look.symbol, dim: look.dim)
        let piece = NSMutableAttributedString(attachment: attachment)
        piece.addAttributes(ComposerMetrics.textAttributes, range: NSRange(location: 0, length: piece.length))
        var range = textView.selectedRange()
        if range.location == NSNotFound || NSMaxRange(range) > storage.length { range = NSRange(location: storage.length, length: 0) }
        if textView.isEditable, textView.shouldChangeText(in: range, replacementString: piece.string) {
            storage.replaceCharacters(in: range, with: piece)
            textView.didChangeText()
        } else {
            storage.replaceCharacters(in: range, with: piece)
            textChanged(typed: false)
        }
        textView.setSelectedRange(NSRange(location: range.location + piece.length, length: 0))
        textView.typingAttributes = ComposerMetrics.textAttributes
        textView.scrollRangeToVisible(textView.selectedRange())
        syncFull()
    }

    /// 这一样没了（没取到东西）：句子里的小标签去掉
    private func removeToken(_ id: Int) {
        guard let storage = textView.textStorage, let t = tokens().first(where: { $0.id == id }) else { return }
        storage.replaceCharacters(in: t.range, with: "")
        textChanged(typed: false)
    }

    /// 这一样的内容变了（场景取到了）：小标签上的字、图标跟着换
    private func refreshToken(_ id: Int) {
        guard let storage = textView.textStorage, let look = tokenLook(id), let t = tokens().first(where: { $0.id == id }) else { return }
        t.cell.label = look.title
        t.cell.icon = look.icon
        t.cell.symbol = look.symbol
        t.cell.dim = look.dim
        storage.edited(.editedAttributes, range: t.range, changeInLength: 0)   // 宽度变了：重新排版
        textView.needsDisplay = true
        measure()
    }

    /// 字变了之后对一遍：不认识的对象字符去掉（从别处粘进来的、小标签被拖动弄丢了的、对应的东西已经没了的），
    /// 再看哪些小标签还在 —— 被删掉的那一样就不算带着了
    private func syncTokens() {
        guard !syncing, let storage = textView.textStorage else { return }
        syncing = true
        defer { syncing = false }
        if !textView.hasMarkedText() {
            let known = Set(scenes.filter(\.inline).map(\.id) + files.map(\.id))
            let text = storage.string as NSString
            var seen = Set<Int>()
            var strays: [NSRange] = []
            for i in 0..<text.length where text.character(at: i) == 0xFFFC {
                let cell = (storage.attribute(.attachment, at: i, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell
                if let cell, known.contains(cell.id), seen.insert(cell.id).inserted { continue }
                strays.append(NSRange(location: i, length: 1))
            }
            for r in strays.reversed() { storage.replaceCharacters(in: r, with: "") }
        }
        let now = Set(tokens().map(\.id))
        guard now != inText else { return }
        let gone = inText.subtracting(now)
        inText = now
        if case .info(let id) = model.menu?.kind, gone.contains(id) { closeMenu() }
        syncFull()
        scheduleRoute()
    }

    /// 输入框里的话（range：只要这一段），小标签换成〔第 2 处：…〕〔附件 1：…〕—— 编号和发出去的各处、附件的先后对得上
    private func plainText(in range: NSRange? = nil) -> String {
        guard let storage = textView.textStorage else { return textView.string }
        let whole = NSRange(location: 0, length: storage.length)
        let range = range.map { NSIntersectionRange($0, whole) } ?? whole
        let text = storage.string as NSString
        let places = liveScenes.filter { $0.payload != nil }, attached = liveFiles
        var out = ""
        var at = range.location
        for t in tokens() where NSLocationInRange(t.range.location, range) {
            out += text.substring(with: NSRange(location: at, length: t.range.location - at))
            if let i = places.firstIndex(where: { $0.id == t.id }), let f = places[i].facts {
                out += ComposerPrompt.mention(scene: i, title: ComposerChips.title(f))
            } else if let j = attached.firstIndex(where: { $0.id == t.id }) {
                out += ComposerPrompt.mention(file: j, title: ComposerChips.title(path: attached[j].path, screenshot: attached[j].screenshot))
            }
            at = NSMaxRange(t.range)
        }
        out += text.substring(with: NSRange(location: at, length: NSMaxRange(range) - at))
        return out.replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// 打的字（不算小标签）
    private var bareText: String {
        textView.string.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 小标签不当文件拖出去
    func textView(_ view: NSTextView, draggedCell cell: NSTextAttachmentCellProtocol, in rect: NSRect, event: NSEvent, at charIndex: Int) {}

    /// ⌘V：剪贴板里是文件（访达里复制的）或图片（截图、网页上复制的图）→ 带上；是文字就返回 false，照常粘贴
    private func pasteAttachments() -> Bool {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addFiles(urls.map(\.path))
            return true
        }
        guard pb.availableType(from: [.png, .tiff]) != nil else { return false }
        // 同时带着文字的（从文档里复制的一段带图的字）按文字粘贴；只有图、或者文字只是这张图的网址时才当图片
        let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard s.isEmpty || s.hasPrefix("http") || s.hasPrefix("file:") else { return false }
        guard let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return false }
        let f = Self.tempFile(prefix: "paste")
        guard (try? png.write(to: f)) != nil else { return false }
        addFiles([f.path])
        return true
    }

    fileprivate static func tempFile(prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(prefix)-\(Int(Date().timeIntervalSince1970 * 1000)).png")
    }

    /// 截一块屏幕：字条先让开，用系统的十字框选（空格切换成选窗口，Esc 取消），截完加成一个标签、回到打字
    private func captureScreen() {
        guard isOpen, !suspended, !model.listening else { return }
        if picker != nil { endPick() }   // 正等着指一处时改成截屏：先不指了
        guard carried < ComposerChips.max else { shake(); return }
        let g = generation
        suspended = true
        panel.orderOut(nil)
        let started = ComposerShot.run { [weak self] file, region in
            guard let self, self.generation == g, self.onScreen else { return }
            self.suspended = false
            self.panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(self.panel, "字条")
            self.focus()
            guard let file else { Log.info("字条：截屏取消了"); return }
            // 截下的那一块的光收拢、飞进字条，落下了再出标签（减弱动态、量不出那一块时直接出）
            guard let region, let landing = self.landingPoint, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !self.debugNoKey else {
                self.addFiles([file.path], screenshot: true)
                return
            }
            ComposerFlight.play(from: .rect(region), to: landing) { [weak self] in
                guard let self, self.generation == g else { return }
                self.addFiles([file.path], screenshot: true)
            }
        }
        if !started {
            suspended = false
            panel.orderFrontRegardless()
            focus()
        }
    }

    // MARK: - 说话

    private func micTapped() {
        guard isOpen else { return }
        if model.listening { stopVoice?(); return }
        typedBeforeVoice = textView.string
        closeMenu()
        guard startVoice?(typedBeforeVoice) ?? false else { shake(); return }
    }

    // MARK: - 输入框

    private func configureText() {
        let m = ComposerMetrics.self
        textView.delegate = self
        textView.isRichText = true   // 句子里的小标签是附件字符；能读进来的只有纯文字（ComposerTextView.readablePasteboardTypes）
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = m.font
        textView.textColor = m.textNSColor
        textView.insertionPointColor = .white
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.minSize = NSSize(width: 0, height: m.lineHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.defaultParagraphStyle = m.paragraph
        textView.typingAttributes = m.textAttributes
        textView.appearance = NSAppearance(named: .darkAqua)
        textView.onPaste = { [weak self] in self?.pasteAttachments() ?? false }
        textView.plain = { [weak self] range in self?.plainText(in: range) ?? "" }
        textView.onMarked = { [weak self] in self?.textChanged(typed: false) }
        textView.onTokenClick = { [weak self] id in self?.toggleChipInfo(id) }
        textView.onTokenHover = { [weak self] id in self?.hoverChip(id) }
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak self] _ in
            self?.measure()
        }
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.appearance = NSAppearance(named: .darkAqua)
    }

    /// 程序换字。keepTokens：新的字里的对象字符按先后对应原来的小标签，留在原位（说话时已打的那段带着小标签）
    private func setText(_ s: String, keepTokens: Bool = false) {
        guard textView.string != s else { textChanged(typed: false); return }
        guard keepTokens, s.contains("\u{FFFC}"), let storage = textView.textStorage else {
            textView.string = s
            textReplaced()
            return
        }
        var old = tokens().compactMap { storage.attribute(.attachment, at: $0.range.location, effectiveRange: nil) as? NSTextAttachment }
        let attrs = ComposerMetrics.textAttributes
        let out = NSMutableAttributedString()
        for (i, part) in s.components(separatedBy: "\u{FFFC}").enumerated() {
            if i > 0, !old.isEmpty {
                let piece = NSMutableAttributedString(attachment: old.removeFirst())
                piece.addAttributes(attrs, range: NSRange(location: 0, length: piece.length))
                out.append(piece)
            }
            out.append(NSAttributedString(string: part, attributes: attrs))
        }
        storage.setAttributedString(out)
        textReplaced()
    }

    /// 换上一段带着小标签的字（拿回没发的草稿）
    private func setRich(_ rich: NSAttributedString) {
        textView.textStorage?.setAttributedString(rich)
        textReplaced()
    }

    private func textReplaced() {
        textView.undoManager?.removeAllActions()   // 程序换的字不进撤销记录（否则 ⌘Z 会把上一张字条的修改撤到这张上）
        textView.typingAttributes = ComposerMetrics.textAttributes
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        textChanged(typed: false)
    }

    func textDidChange(_ notification: Notification) { textChanged(typed: true) }

    private func textChanged(typed: Bool) {
        syncTokens()
        let marked = textView.hasMarkedText()
        let has = !textView.string.isEmpty || marked
        if has != model.hasText { model.hasText = has }
        // 能发出：打了字，或者带了图 / 文件（只带了一处、一个字没打的不行）
        let send = marked || !bareText.isEmpty || !liveFiles.isEmpty
        if send != model.canSend { model.canSend = send }
        measure()
        guard typed else { return }
        closeMenu()
        scheduleRoute()
    }

    /// 字有几行 → 输入框多高（1~6 行，再多在框里滚）
    private func measure() {
        // 还没排版（宽度是 0）时量出来的行数不对：等 frame 变了再量
        guard let lm = textView.layoutManager, let tc = textView.textContainer, textView.bounds.width > 40 else { return }
        lm.ensureLayout(for: tc)
        let m = ComposerMetrics.self
        let lines = max(1, Int((lm.usedRect(for: tc).height / m.lineHeight).rounded()))
        let h = CGFloat(min(lines, m.maxLines)) * m.lineHeight
        guard h != model.textHeight else { return }
        if onScreen && model.shown { withAnimation(ComposerAnim.resize) { model.textHeight = h } }
        else { withTransaction(Self.still) { model.textHeight = h } }
    }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let menu = model.menu != nil
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if picker != nil { return true }
            // 开着的是列表：回车选一行；只是一段说明（标签带了什么）：收起，回车照常发出
            if let m = model.menu {
                if m.rows.isEmpty { closeMenu() } else { pickMenuRow(); return true }
            }
            // ⇧回车：换行（和卡片的输入框一样）
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
            trySubmit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if picker != nil { endPick() } else if menu { closeMenu() } else if model.listening { cancelVoice?() } else { cancel() }
            return true
        case #selector(NSResponder.insertTab(_:)):
            if case .destinations = model.menu?.kind { stepMenu(1) } else { toggleMenu(.destinations) }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            if case .destinations = model.menu?.kind { stepMenu(-1) } else { toggleMenu(.destinations) }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if menu { stepMenu(-1); return true }
            return restoreKept()
        case #selector(NSResponder.moveDown(_:)):
            if menu { stepMenu(1); return true }
            return false
        case #selector(NSResponder.deleteBackward(_:)):
            // 输入框空着按退格：去掉最后带上的那一样
            guard textView.string.isEmpty, !textView.hasMarkedText(), let last = model.chips.last else { return false }
            removeChip(last.id)
            return true
        default:
            return false
        }
    }

    /// 本应用不在前台，菜单里的编辑快捷键不起作用：手动派发给输入框
    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard isOpen, !model.listening, let ch = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        var action: Selector?
        switch (mods, ch) {
        case (.command, "v"): action = #selector(NSText.paste(_:))
        case (.command, "c"): action = #selector(NSText.copy(_:))
        case (.command, "x"): action = #selector(NSText.cut(_:))
        case (.command, "a"): action = #selector(NSText.selectAll(_:))
        case (.command, "z"): action = Selector(("undo:"))
        case ([.command, .shift], "z"): action = Selector(("redo:"))
        case ([.command, .shift], "s"): captureScreen(); return true
        case ([.command, .shift], "p"): beginPick(); return true
        case (.command, _) where pickShortcut(ch): return true   // ⌘N 新对话；⌘1、⌘2… 右上角那一排从左往右数
        default: break
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: textView, from: panel)
    }

    // MARK: - 拖动

    /// 拖字条上没有字和按钮的地方：整张字条（连同列表）跟着鼠标走。用屏幕上的鼠标位置算，不用手势自己的位移
    /// （窗口在跟着动，手势在窗口里的坐标会来回跳）。留在屏幕里：至少露出一截能再抓住
    private func dragged(ended: Bool) {
        guard isOpen else { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        let down = model.growDown
        guard let start = dragStart else {
            // 记画布贴着字条的那一头（往下长是顶边，往上长是底边）：另一头会按屏幕裁，拖的时候高度会变
            if !ended { dragStart = (mouse, CGPoint(x: canvasRect.minX, y: down ? canvasRect.minY : canvasRect.maxY)) }
            return
        }
        var near = CGPoint(x: start.canvas.x + (mouse.x - start.mouse.x), y: start.canvas.y - (mouse.y - start.mouse.y))
        let m = ComposerMetrics.self
        if let screen = ScreenGeometry.screen(containing: ScreenGeometry.toCG(mouse)) ?? NSScreen.main {
            let vis = ScreenGeometry.visibleFrameCG(screen)
            let cardTop = down ? m.inset : -m.inset - model.cardHeight   // 字条顶边离那一头多远
            near.x = min(max(near.x, vis.minX - m.inset - model.width + 80), vis.maxX - m.inset - 80)
            near.y = min(max(near.y, vis.minY - cardTop), vis.maxY - cardTop - 30)
        }
        setCanvas(fitCanvas(CGRect(x: near.x, y: down ? near.y : near.y - m.canvasHeight, width: canvasRect.width, height: m.canvasHeight),
                            growDown: down))
        updateMenuSpace()   // 开着的列表跟着变高变矮
        if ended {
            dragStart = nil
            reflow()
        }
    }

    // MARK: - 摆放

    /// 画布放哪、字条往哪边长：
    /// - 从胶囊切过来：底边接在胶囊的底边，往上长；
    /// - 长按在小输入框上：放在输入框下面（放不下放上面），不盖住它；
    /// - 其余：在长按处下面一点，往下长（上面的内容还看得见）；下面放不下就放到上面、往上长。
    private func place() {
        let m = ComposerMetrics.self
        let p = request.point
        guard let screen = ScreenGeometry.screen(containing: p) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let vis = ScreenGeometry.visibleFrameCG(screen)
        let width = max(260, min(m.width, vis.width - 24))
        var growDown = true
        var edge = p.y + m.gap
        var centerX = p.x
        if let c = request.capsule {
            growDown = false
            edge = c.maxY
            centerX = c.midX
        } else {
            var above = p.y - m.gap
            if let a = request.avoid, a.height <= 200 {
                edge = a.maxY + 10
                above = a.minY - 10
            }
            if vis.maxY - edge < m.room {
                growDown = false
                edge = above
            }
        }
        if growDown { edge = max(vis.minY + 4, min(edge, vis.maxY - m.room)) }
        else { edge = min(vis.maxY - 4, max(edge, vis.minY + m.room)) }

        let canvasW = width + 2 * m.inset
        var rect: CGRect
        // 画布先按完整高度算，伸出屏幕没关系（透明的地方不接点击），伸到另一块屏幕上的那一截裁掉（fitCanvas）；
        // 列表能多高另按屏幕上真有的空间算（updateMenuSpace）
        if growDown {
            rect = CGRect(x: 0, y: edge - m.inset, width: canvasW, height: m.canvasHeight)
        } else {
            rect = CGRect(x: 0, y: edge + m.inset - m.canvasHeight, width: canvasW, height: m.canvasHeight)
        }
        rect.origin.x = min(max(centerX - canvasW / 2, vis.minX + 8 - m.inset), vis.maxX - 8 + m.inset - canvasW)
        rect = fitCanvas(rect, growDown: growDown)
        canvasRect = rect
        withTransaction(Self.still) {
            model.canvasSize = rect.size
            model.width = width
            model.growDown = growDown
            model.anchorX = min(max((p.x - rect.minX - m.inset) / width, 0), 1)
        }
        panel.setFrame(ScreenGeometry.toNS(rect), display: false)
        updateMenuSpace()
    }

    /// 画布别伸到另一块屏幕上（ComposerCanvasFit）。ideal：完整高度的画布；字条所在的屏幕按它贴着画布的那一头找
    private func fitCanvas(_ ideal: CGRect, growDown: Bool) -> CGRect {
        let m = ComposerMetrics.self
        let near = CGPoint(x: ideal.midX, y: growDown ? ideal.minY + m.inset + 1 : ideal.maxY - m.inset - 1)
        guard let home = ScreenGeometry.screen(containing: near) ?? ScreenGeometry.screen(for: ideal) else { return ideal }
        let others = NSScreen.screens.filter { $0 !== home }.map { ScreenGeometry.toCG($0.frame) }
        return ComposerCanvasFit.fit(ideal, growDown: growDown, home: ScreenGeometry.toCG(home.frame), others: others,
                                  least: 2 * m.inset + 60)
    }

    /// 画布换个地方（字条开着时）：大小变了连内容一起重排，没变只挪位置
    private func setCanvas(_ rect: CGRect) {
        let resized = rect.size != canvasRect.size
        canvasRect = rect
        guard resized else { panel.setFrameOrigin(ScreenGeometry.toNS(rect).origin); return }
        withTransaction(Self.still) { model.canvasSize = rect.size }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setFrame(ScreenGeometry.toNS(rect), display: true)
    }

    /// 字条长过去的那一边，屏幕上还剩多高给列表（太矮时列表里面滚）
    private func updateMenuSpace() {
        let m = ComposerMetrics.self
        guard let f = frame, let screen = ScreenGeometry.screen(containing: CGPoint(x: f.midX, y: f.midY)) ?? NSScreen.main else { return }
        let vis = ScreenGeometry.visibleFrameCG(screen)
        let room = (model.growDown ? vis.maxY - f.maxY : f.minY - vis.minY) - 8 - 12   // 8：和字条的间距；12：离屏幕边留一点
        let fits = canvasRect.height - 2 * m.inset - f.height - 8                       // 画布里放得下的
        let space = max(m.menuMin, min(room, fits))
        if abs(space - model.menuSpace) > 0.5 { model.menuSpace = space }
    }

    /// 字条被拖到了别处、或者要开列表了：这一边放不下像样的列表、另一边更宽敞，就换到另一边长（字条在屏幕上不动）
    private func reflow() {
        let m = ComposerMetrics.self
        guard let f = frame, let screen = ScreenGeometry.screen(containing: CGPoint(x: f.midX, y: f.midY)) ?? NSScreen.main else { return }
        let vis = ScreenGeometry.visibleFrameCG(screen)
        let below = vis.maxY - f.maxY, above = f.minY - vis.minY
        var down = model.growDown
        if down, below < m.room, above > below { down = false } else if !down, above < m.room, below > above { down = true }
        if down != model.growDown {
            // 画布换个摆法：字条贴着画布的另一头，画布挪到让字条留在原处
            let ideal = CGRect(x: canvasRect.minX, y: down ? f.minY - m.inset : f.maxY + m.inset - m.canvasHeight,
                               width: canvasRect.width, height: m.canvasHeight)
            canvasRect = fitCanvas(ideal, growDown: down)
            withTransaction(Self.still) {
                model.growDown = down
                model.canvasSize = canvasRect.size
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.setFrame(ScreenGeometry.toNS(canvasRect), display: true)
        }
        updateMenuSpace()
    }

    // MARK: - 调试：不抢键盘焦点地走一遍（ComposerDemo selftest）

    /// true：打开时不拿键盘焦点（自测时不打断正在别处打字的人）；按键用 debugType / debugCommand 直接送给输入框
    var debugNoKey = false

    func debugType(_ s: String) {
        textView.insertText(s, replacementRange: textView.selectedRange())
    }

    /// 送一个编辑命令（insertNewline: / insertTab: / moveDown: / cancelOperation: / deleteBackward: …），和真按键走同一处
    @discardableResult
    func debugCommand(_ sel: Selector) -> Bool {
        let handled = textView(textView, doCommandBy: sel)
        if !handled { textView.doCommand(by: sel) }
        return handled
    }

    /// 自测：像是点了一下第 index 个标签
    func debugChipInfo(_ index: Int) { if model.chips.indices.contains(index) { toggleChipInfo(model.chips[index].id) } }
    var debugInfoText: String? { if case .info = model.menu?.kind { return model.menu?.preview?.plain } else { return nil } }
    var debugInfo: ComposerPreview? { if case .info = model.menu?.kind { return model.menu?.preview } else { return nil } }
    /// 自测：鼠标停在第 index 个标签 / 句子里第 index 个小标签上（nil = 挪开了）；停够了、挪开够了的那一下直接办
    func debugHoverChip(_ index: Int?) { hoverChip(index.flatMap { model.chips[safe: $0]?.id }); debugFinishHover() }
    func debugHoverToken(_ index: Int?) { hoverChip(index.flatMap { tokens()[safe: $0]?.id }); debugFinishHover() }
    private func debugFinishHover() {
        hoverWork?.perform()
        hoverWork?.cancel()
        hoverWork = nil
    }
    /// 自测：像是在字条里按了 ⌘ 加这个键（n / 1~9）
    @discardableResult
    func debugShortcut(_ key: String) -> Bool { pickShortcut(key) }
    var debugMenuKeys: [String?] { model.menu?.rows.map(\.trailing) ?? [] }
    var debugShakes: Int { model.shakeToken }

    /// 自测：像是点了「指一处」那个按钮 / 在屏幕上点了一下
    func debugBeginPick() { togglePick() }
    /// 自测：像是点了「＋」；列表里现在有哪几行、底下 / 旁边那句说明写的什么
    func debugAdd() { toggleMenu(.add) }
    var debugMenuTitles: [String] { model.menu?.rows.map(\.title) ?? [] }
    var debugMenuFooter: String? { model.menu?.footer }
    var debugFull: Bool { model.full }
    var debugPicking: Bool { picker != nil }
    func debugPick(at p: CGPoint) { picker?.onPick?(p) }

    /// 自测：画布（整个窗口）占的地方（CG）
    var debugCanvas: CGRect { canvasRect }
    /// 自测：系统把这个窗口算在哪块屏幕上
    var debugScreen: NSScreen? { panel.screen }
    /// 自测：把列表能用的高度压小（像字条贴着屏幕边那样）
    var debugMenuSpace: CGFloat {
        get { model.menuSpace }
        set { model.menuSpace = newValue }
    }

    var debugText: String { textView.string }
    /// 自测：句子里的小标签（按先后）上写的什么；整句写成纯文字（小标签换成〔…〕）；像是点了第 index 个小标签
    var debugTokens: [String] { tokens().map(\.cell.label) }
    var debugPlain: String { plainText() }
    func debugTokenInfo(_ index: Int) { if let t = tokens()[safe: index] { toggleChipInfo(t.id) } }
    /// 自测：光标挪到第 location 个字符前面
    func debugCaret(_ location: Int) { textView.setSelectedRange(NSRange(location: min(max(location, 0), (textView.string as NSString).length), length: 0)) }
    func debugUndo() { textView.undoManager?.undo() }
    var debugMenuOpen: Bool { model.menu != nil }
    var debugParked: Bool { model.parked }
    var debugChips: [String] { model.chips.map(\.title) }
    var debugToken: ComposerToken { model.token }

    /// 把「汇聚 → 飞进字条」的动效停在各个时刻画成 PNG（真开一个离屏的窗口，图层的时间停住再一刻一刻往前拨）。
    /// rect：演截屏的那种（一块区域收拢）；否则演指一处（一点周围的光旋进来）
    static func debugFlightFrames(to dir: URL, rect: Bool) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: 760, height: 420)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        window.contentView = host
        window.backgroundColor = NSColor(white: 0.12, alpha: 1)
        window.orderFrontRegardless()
        guard let root = host.layer else { return }
        root.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        // 画一条像字条的黑条当落点
        let note = CALayer()
        note.frame = CGRect(x: 380, y: 300, width: 340, height: 74)
        note.cornerRadius = 22
        note.backgroundColor = NSColor(white: 0.05, alpha: 1).cgColor
        note.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        note.borderWidth = 1
        root.addSublayer(note)
        let stage = CALayer()
        stage.frame = root.bounds
        stage.speed = 0
        root.addSublayer(stage)
        let base = 1.0
        let source: ComposerFlight.Source = rect ? .rect(CGRect(x: 60, y: 60, width: 250, height: 150)) : .point(CGPoint(x: 150, y: 120))
        let times = ComposerFlight.build(in: stage, from: source, to: CGPoint(x: 470, y: 350), base: base)
        let steps = stride(from: 0.0, through: times.end, by: 0.06).map { $0 }
        for (i, t) in steps.enumerated() {
            stage.timeOffset = base + t
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            (root.presentation() ?? root).render(in: ctx.cgContext)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(String(format: "%@-%02d-%.2fs.png", rect ? "rect" : "point", i, t)))
        }
        print(String(format: "动效：落下 %.2fs，结束 %.2fs，画了 %d 帧", times.land, times.end, steps.count))
        window.orderOut(nil)
    }

    /// 把面板现在的样子画成 PNG
    func debugCapture(to file: URL) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    // MARK: - 调试：截图

    /// 离屏渲染字条的各个状态（不开窗口）：composer-dark.png / composer-light.png
    static func snapshot(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        struct Shot {
            var label: String
            var text = ""
            var chips: [ComposerChip] = []
            var token = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
            var placeholder = "问点什么，或者让 AI 做件事"
            var parked = false
            var listening = false
            var menu: ComposerMenu?
            var growDown = true
            var picking = false
            var full = false
            /// 句子里的小标签：text 里写 ⟦0⟧⟦1⟧… 的地方画第几个
            var inline: [ComposerTokenCell] = []
        }
        let safari = "com.apple.Safari", notes = "com.apple.Notes", term = "com.apple.Terminal"
        let now = Date()
        let cands = [
            RouteCandidate(id: "a", topic: "整理这周的访谈记录", lastQuestion: "把第三场的要点也加进去", appName: "备忘录", bundleID: notes,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-40)),
            RouteCandidate(id: "b", topic: "查一下发布脚本为什么失败", lastQuestion: "看看最后二十行日志", appName: "终端", bundleID: term,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-200)),
            RouteCandidate(id: "c", topic: "对比两款显示器", lastQuestion: "哪个更适合写代码", appName: "Safari", bundleID: safari,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-900)),
        ]
        let guess = AgentRouter.picked(.continue("a"), utterance: "")
        let stars = [RouteCandidate(id: "s", topic: "写周末徒步的攻略", lastQuestion: "把交通那段再压短一点", appName: nil, bundleID: nil,
                                    windowTitle: nil, lastActive: now.addingTimeInterval(-86400))]
        func rows(_ d: ComposerDestination, field: String?, selected: Int) -> ComposerMenu {
            let rs = ComposerDestinations.rows(candidates: cands, starred: stars, running: ["b"], field: field, preview: field == nil ? guess : nil,
                                               numbered: ["c", "b", "a"]).map {
                ComposerMenu.Row(id: $0.id, title: $0.title, detail: $0.detail, symbol: $0.symbol, icon: $0.bundleID.flatMap(ComposerIcons.app),
                                 checked: $0.destination == d, destination: $0.destination, trailing: $0.key)
            }
            return ComposerMenu(kind: .destinations, rows: rs, selected: selected, footer: ComposerDestinations.numberedHint)
        }
        let scene = ComposerChip(id: 1, kind: .scene, title: ComposerChips.title(ComposerSceneFacts(app: "Safari", selection: 120)), bundleID: safari)
        let field = ComposerChip(id: 1, kind: .field, title: ComposerChips.title(ComposerSceneFacts(app: "备忘录", field: 86)), bundleID: notes)
        let shot = ComposerTokenCell(id: 2, label: "截图", icon: nil, symbol: "photo", dim: false)
        let file = ComposerTokenCell(id: 3, label: ComposerChips.title(path: "/tmp/季度预算-修订版-最终.xlsx", screenshot: false), icon: nil, symbol: "doc", dim: false)
        let log = (1...38).map { "[\(String(format: "%02d", $0))] step \($0) of 38 … ok" }.joined(separator: "\n")
            + "\nerror: upload failed (exit 1)\n$ "
        let termFacts = ComposerSceneFacts(app: "终端", window: "release — zsh", terminal: true, terminalText: log)
        let pageFacts = ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 120, url: "https://example.com/notes/release",
                                           selectionText: String(repeating: "新版日历下周一发布，周视图可以直接拖动改时间。", count: 5),
                                           around: true, links: 2)
        let second = ComposerTokenCell(id: 4, label: ComposerChips.title(termFacts), icon: ComposerIcons.app(term),
                                       symbol: "macwindow", dim: false)
        let looking = ComposerTokenCell(id: 5, label: ComposerChips.pendingTitle, icon: nil, symbol: "ellipsis", dim: true)
        let auto = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
        let shots: [Shot] = [
            Shot(label: "快捷键唤起，什么都没带"),
            Shot(label: "长按之后：带着长按处的内容", chips: [scene]),
            Shot(label: "自动此刻的判断：会接着哪个对话", text: "把第四场的也整理进去", chips: [scene],
                 token: ComposerDestinations.token(.auto, candidates: cands, preview: guess)),
            Shot(label: "写的时候带上的：插在句子里，指着它说", text: "把这段改得口语一点，\n顺便对一下⟦0⟧里的数字，\n和⟦1⟧对不上就告诉我，\n再看看⟦2⟧", chips: [scene],
                 inline: [shot, file, second]),
            Shot(label: "刚指了一处：还在看", text: "对比一下这里和⟦0⟧", chips: [scene], inline: [looking]),
            Shot(label: "自己选了去向", text: "看看最后二十行日志", chips: [scene],
                 token: ComposerDestinations.token(.conversation("b"), candidates: cands, preview: nil)),
            Shot(label: "按在输入框上：可以选改写", text: "改得正式一点", chips: [field],
                 token: ComposerDestinations.token(.rewrite, candidates: cands, preview: nil), placeholder: "要怎么改，或者问点什么"),
            Shot(label: "按 Tab：选去向", text: "看看最后二十行日志", chips: [field], token: auto, placeholder: "要怎么改，或者问点什么",
                 menu: rows(.auto, field: "备忘录", selected: 3)),
            Shot(label: "「＋」", chips: [scene], menu: ComposerMenu(kind: .add, rows: addRows(full: false), selected: 0, footer: addFooter)),
            Shot(label: "点一下标签：看它到底带了什么",
                 chips: [ComposerChip(id: 1, kind: .scene, title: ComposerChips.title(ComposerSceneFacts(app: "访达", window: "下载")), bundleID: "com.apple.finder")],
                 menu: ComposerMenu(kind: .info(1), rows: [], selected: 0, footer: nil,
                                    preview: ComposerChips.preview(ComposerSceneFacts(app: "访达", window: "下载")))),
            Shot(label: "鼠标停在句子里的小标签上：看它带了什么", text: "看看⟦0⟧里为什么失败", chips: [scene],
                 menu: ComposerMenu(kind: .info(4), rows: [], selected: 0, footer: nil, preview: ComposerChips.preview(termFacts)), inline: [second]),
            Shot(label: "选中的字、截下来的图也一样给看", text: "照⟦0⟧改", chips: [scene],
                 menu: ComposerMenu(kind: .info(1), rows: [], selected: 0, footer: nil, preview: ComposerChips.preview(pageFacts))),
            Shot(label: "「指一处」：等你点", text: "对比一下这两处", chips: [scene],
                 menu: ComposerMenu(kind: .hint, rows: [], selected: 0,
                                    footer: pickHint(ComposerPickHint.keys(.doubleTap(ComposerHotkey.leftCommand), title: "连按两下左 ⌘"))),
                 picking: true),
            Shot(label: "带满了：指一处变淡", text: "这几张里挑一张最清楚的\n⟦0⟧⟦1⟧⟦2⟧⟦3⟧\n⟦4⟧⟦5⟧⟦6⟧", chips: [scene],
                 full: true, inline: (0..<7).map { ComposerTokenCell(id: 10 + $0, label: "截图", icon: nil, symbol: "photo", dim: false) }),
            Shot(label: "点了别处：停着", text: "把这段照⟦0⟧改得口语一点", chips: [scene], parked: true, inline: [shot]),
            Shot(label: "在听（说的话直接进字条）", text: "把这段改得口语一点，再", chips: [scene], listening: true),
            Shot(label: "还没发的可以拿回来", chips: [scene], placeholder: placeholder(field: false, kept: true)),
        ]
        func view(_ s: Shot) -> some View {
            let m = ComposerMetrics.self
            let model = ComposerViewModel()
            model.token = s.token
            model.chips = s.chips
            model.hasText = !s.text.isEmpty
            model.canSend = !s.text.isEmpty
            model.placeholder = s.placeholder
            model.parked = s.parked
            model.listening = s.listening
            model.picking = s.picking
            model.full = s.full
            model.menu = s.menu
            model.shown = true
            model.growDown = s.growDown
            model.width = m.width
            let lines = max(1, s.text.components(separatedBy: "\n").count)
            model.textHeight = CGFloat(min(lines, m.maxLines)) * m.lineHeight
            // 一行拆成字和小标签（⟦n⟧）
            func pieces(_ line: String) -> [(text: String, token: ComposerTokenCell?)] {
                var out: [(text: String, token: ComposerTokenCell?)] = []
                var rest = Substring(line)
                while let open = rest.firstIndex(of: "⟦"), let close = rest[open...].firstIndex(of: "⟧") {
                    if open > rest.startIndex { out.append((String(rest[..<open]), nil)) }
                    if let n = Int(rest[rest.index(after: open)..<close]), s.inline.indices.contains(n) { out.append(("", s.inline[n])) }
                    rest = rest[rest.index(after: close)...]
                }
                if !rest.isEmpty { out.append((String(rest), nil)) }
                return out
            }
            let text = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(s.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        ForEach(Array(pieces(line).enumerated()), id: \.offset) { _, piece in
                            if let token = piece.token {
                                Image(nsImage: token.rendered())
                            } else {
                                Text(piece.text).font(.system(size: m.fontSize, weight: .medium)).foregroundStyle(m.textColor).lineLimit(1)
                            }
                        }
                    }
                    .frame(height: m.lineHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            return ComposerStack(model: model, textHost: AnyView(text), actions: ComposerActions())
                .frame(width: m.width, alignment: .leading)
        }
        func write(_ img: CGImage?, _ file: URL) {
            guard let img else { return }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
        }
        MainActor.assumeIsolated {
            for dark in [true, false] {
                let half = (shots.count + 1) / 2
                let sheet = HStack(alignment: .top, spacing: 56) {
                    ForEach(0..<2, id: \.self) { col in
                        VStack(alignment: .leading, spacing: 30) {
                            ForEach(Array(shots.enumerated()).filter { $0.offset / half == col }, id: \.offset) { _, s in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(s.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    view(s)
                                }
                            }
                        }
                    }
                }
                .padding(48)
                .background(dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.93, green: 0.93, blue: 0.95))
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 2
                write(renderer.cgImage, dir.appendingPathComponent("composer-\(dark ? "dark" : "light").png"))
            }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: - 参数

enum ComposerMetrics {
    static let width: CGFloat = 520
    static let minHeight: CGFloat = 44
    static let radius: CGFloat = 22
    /// 画布四周的留白（投影、入场缩放）
    static let inset: CGFloat = 32
    static let canvasHeight: CGFloat = 680
    /// 离长按处多远
    static let gap: CGFloat = 24
    /// 至少留出这么高才往这边长
    static let room: CGFloat = 230
    /// 列表最矮也有这么高（再放不下就在里面滚）
    static let menuMin: CGFloat = 96
    static let fontSize: CGFloat = 15
    static let lineHeight: CGFloat = 20
    static let maxLines = 6
    static let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    static let fill = Color(white: 0.05)
    static let textColor = Color(red: 0.96, green: 0.96, blue: 0.97)
    static let textNSColor = NSColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1)
    static let dimColor = Color(red: 0.92, green: 0.92, blue: 0.96).opacity(0.6)

    static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = lineHeight
        p.maximumLineHeight = lineHeight
        return p
    }()
    static var textAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: textNSColor, .paragraphStyle: paragraph]
    }
}

fileprivate enum ComposerAnim {
    static let appear = Animation.spring(response: 0.4, dampingFraction: 0.78)
    static let leave = Animation.easeOut(duration: 0.2)
    static let resize = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let state = Animation.spring(response: 0.34, dampingFraction: 0.84)
}

fileprivate enum ComposerIcons {
    private static var cache: [String: NSImage] = [:]
    /// 应用图标（bundle id）先栅格化成小位图：渲染稳定
    static func app(_ bundleID: String) -> NSImage? {
        if let i = cache[bundleID] { return i }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let side: CGFloat = 16, px = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        cache[bundleID] = out
        return out
    }
}

// MARK: - 面板、输入框

/// 能成为 key 但不激活本应用（前台应用不变）：键盘和输入法的字落在这里
fileprivate final class ComposerPanel: NSPanel, PointerContentWindow {
    var allowsKey = false
    /// 画布上只有字条和列表点得中（PointerContentWindow）
    var contentHit: ((CGPoint) -> Bool)?
    var onKey: ((Bool) -> Void)?
    var onShortcut: ((NSEvent) -> Bool)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        super.becomeKey()
        onKey?(true)
    }

    override func resignKey() {
        super.resignKey()
        onKey?(false)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.contains(.command), onShortcut?(event) == true { return }
        super.sendEvent(event)
    }
}

/// 指一处 / 再长按一处 / 截屏：光从那里汇聚起来，飞进字条。
/// - 汇聚：指的是一点 → 一圈彩色的光丝从周围旋进来，外面一圈彩虹细环转着收拢；截的是一块 → 那一块的边框亮起来、收拢，
///   边上的光丝一起往中心流；中心的光晕亮起来，长出一颗光球。
/// - 飞：光球沿一道弧线飞到字条上，后面拖着一条流光带（中间亮、外面一层柔光、最后一缕细丝，颜色沿彩虹流过去，
///   尾巴慢慢追上来收进字条），带子里夹几粒闪一下的光点。
/// - 落：落点轻轻亮一圈，标签在那里长出来。
/// 画在一块不接鼠标的透明面板上（只盖住起点到终点那一块），纯 Core Animation，飞完自己收掉。
/// 所有动画的起止都按 base（图层自己的时间）排，离屏逐帧取图时可以把时间停在任意一刻（Composer.debugFlightFrames）
enum ComposerFlight {
    enum Source {
        case point(CGPoint)
        case rect(CGRect)

        var bounds: CGRect {
            switch self {
            case .point(let p): return CGRect(origin: p, size: .zero)
            case .rect(let r): return r
            }
        }
    }

    /// landed：光球落到字条上的那一刻（这时出标签）
    static func play(from source: Source, to: CGPoint, landed: @escaping () -> Void) {
        let box = source.bounds.insetBy(dx: -84, dy: -84).union(CGRect(origin: to, size: .zero).insetBy(dx: -64, dy: -64))
        let panel = NSPanel(contentRect: ScreenGeometry.toNS(box), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let host = NSView(frame: NSRect(origin: .zero, size: box.size))
        host.wantsLayer = true
        panel.contentView = host
        guard let root = host.layer else { landed(); return }
        // 面板里的坐标：左下角原点（CG 的 y 向下，这里翻过来）
        func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - box.minX, y: box.maxY - p.y) }
        let from: Source
        switch source {
        case .point(let p): from = .point(local(p))
        case .rect(let r): from = .rect(CGRect(x: r.minX - box.minX, y: box.maxY - r.maxY, width: r.width, height: r.height))
        }
        panel.orderFrontRegardless()
        // 动画的起点时刻等这一轮事件处理完了再定：调用方接下来还要亮光环、把字条叫回来，这些要是慢了，
        // 现在就定的话开头那段（光汇聚）会被跳过去，看着像卡了一下
        let target = local(to)
        DispatchQueue.main.async {
            let times = build(in: root, from: from, to: target, base: root.convertTime(CACurrentMediaTime(), from: nil))
            DispatchQueue.main.asyncAfter(deadline: .now() + times.land) { landed() }
            DispatchQueue.main.asyncAfter(deadline: .now() + times.end + 0.05) { panel.orderOut(nil) }
        }
    }

    /// 彩虹上的一个颜色（p 每 +1 绕一圈）：和光环同一套颜色，略提亮
    private static func color(_ p: Double, alpha: CGFloat = 1) -> CGColor {
        let pal = GlowAnimator.palette
        let x = (p - floor(p)) * Double(pal.count)
        let i = Int(x) % pal.count, f = Float(x - floor(x)), s = f * f * (3 - 2 * f)
        let c = (pal[i] + (pal[(i + 1) % pal.count] - pal[i]) * s) * 0.88 + 0.12
        return NSColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: alpha).cgColor
    }

    private static var spectrum: [CGColor] { (0...8).map { color(Double($0) / 8) } }

    /// 一粒发光的东西
    private static func mote(size: CGSize, color c: CGColor, glow: CGFloat) -> CALayer {
        let l = CALayer()
        l.bounds = CGRect(origin: .zero, size: size)
        l.cornerRadius = min(size.width, size.height) / 2
        l.backgroundColor = c
        l.opacity = 0
        if glow > 0 {
            l.shadowColor = c
            l.shadowRadius = glow
            l.shadowOpacity = 1
            l.shadowOffset = .zero
        }
        return l
    }

    /// 一段带淡入淡出的沿路移动：streak 时顺着走向转（光丝）。begin / duration 是相对 base 的秒数
    private static func travel(_ layer: CALayer, along path: CGPath, base: CFTimeInterval, begin: Double, duration: Double,
                               timing: CAMediaTimingFunction, peak: Float, streak: Bool, keyTimes: [NSNumber]) {
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.calculationMode = .paced
        if streak { move.rotationMode = .rotateAuto }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, peak, peak, 0]
        fade.keyTimes = keyTimes
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.beginTime = base + begin
        group.duration = duration
        group.timingFunction = timing
        layer.add(group, forKey: "travel")
    }

    /// 在图层上排好整段动画（图层坐标：左下角原点）。返回光球落下、全部结束的时刻（相对 base 的秒数）
    @discardableResult
    static func build(in root: CALayer, from source: Source, to b: CGPoint, base: CFTimeInterval) -> (land: Double, end: Double) {
        let center = CGPoint(x: source.bounds.midX, y: source.bounds.midY)
        let gather = 0.42
        let dist = hypot(b.x - center.x, b.y - center.y)
        let fly = min(0.72, max(0.44, Double(dist) / 1500 + 0.38))
        let takeoff = gather - 0.04
        let land = takeoff + fly
        let easeIn = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.5)
        let glide = CAMediaTimingFunction(controlPoints: 0.55, 0, 0.18, 1)

        switch source {
        case .point: gatherAround(center, in: root, base: base, duration: gather, timing: easeIn)
        case .rect(let r): gatherFrame(r, in: root, base: base, duration: gather, timing: easeIn)
        }

        // 中心的光晕：汇聚时慢慢亮起来，起飞时散掉
        let bloom = CAGradientLayer()
        bloom.type = .radial
        bloom.colors = [NSColor.white.withAlphaComponent(0.85).cgColor, color(0.15, alpha: 0.35), color(0.15, alpha: 0)]
        bloom.locations = [0, 0.35, 1]
        bloom.startPoint = CGPoint(x: 0.5, y: 0.5)
        bloom.endPoint = CGPoint(x: 1, y: 1)
        bloom.bounds = CGRect(x: 0, y: 0, width: 76, height: 76)
        bloom.position = center
        bloom.opacity = 0
        root.addSublayer(bloom)
        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [0.2, 1, 0.5]
        swell.keyTimes = [0, 0.75, 1]
        let glowUp = CAKeyframeAnimation(keyPath: "opacity")
        glowUp.values = [0, 0.75, 0]
        glowUp.keyTimes = [0, 0.75, 1]
        let blooming = CAAnimationGroup()
        blooming.animations = [swell, glowUp]
        blooming.beginTime = base + 0.08
        blooming.duration = gather + 0.08
        bloom.add(blooming, forKey: "bloom")

        // ---------- 飞
        let lift = min(110, max(22, dist * 0.24))
        // 弧线拆成一小段一小段的直线：光球按路程匀着走（一整段曲线的话它是按曲线参数走的），和流光带的头才对得上
        let control = CGPoint(x: (center.x + b.x) / 2, y: max(center.y, b.y) + lift)
        let arc = CGMutablePath()
        arc.move(to: center)
        for k in 1...48 {
            let u = CGFloat(k) / 48, v = 1 - u
            arc.addLine(to: CGPoint(x: v * v * center.x + 2 * v * u * control.x + u * u * b.x,
                                    y: v * v * center.y + 2 * v * u * control.y + u * u * b.y))
        }

        // 流光带：沿着飞的那道弧线画，头跟着光球走、尾巴晚一点出发再慢慢追上来；颜色是铺在整块上的彩虹，被这条带子露出来。
        // 三层叠着：外面一层宽的柔光、中间一条亮的、最后拖一缕长长的细丝
        let rainbow = CAGradientLayer()
        rainbow.colors = (0...8).map { color(Double($0) / 8 * 0.9 + 0.05) }
        rainbow.startPoint = CGPoint(x: 0, y: 0)
        rainbow.endPoint = CGPoint(x: 1, y: 1)
        rainbow.frame = root.bounds
        let ribbons = CALayer()
        ribbons.frame = root.bounds
        rainbow.mask = ribbons
        root.addSublayer(rainbow)
        let strips: [(width: CGFloat, lag: Double, alpha: Float)] = [(11, 0.06, 0.34), (4.2, 0.1, 1), (1.6, 0.2, 0.75)]
        for strip in strips {
            let line = CAShapeLayer()
            line.frame = ribbons.bounds
            line.path = arc
            line.fillColor = nil
            line.strokeColor = NSColor.white.cgColor
            line.lineWidth = strip.width
            line.lineCap = .round
            line.opacity = strip.alpha
            line.strokeStart = 0
            line.strokeEnd = 0
            ribbons.addSublayer(line)
            for (key, lag) in [("strokeEnd", 0.0), ("strokeStart", strip.lag)] {
                let run = CABasicAnimation(keyPath: key)
                run.fromValue = 0
                run.toValue = 1
                run.beginTime = base + takeoff + lag
                run.duration = fly
                run.timingFunction = glide
                run.fillMode = .forwards
                run.isRemovedOnCompletion = false
                line.add(run, forKey: key)
            }
        }
        // 带子里夹几粒闪一下的光点
        for i in 1...7 {
            let f = Double(i) / 7
            let side = CGFloat(3.4 - 1.4 * f)
            let spark = mote(size: CGSize(width: side, height: side), color: NSColor.white.cgColor, glow: 3)
            root.addSublayer(spark)
            travel(spark, along: arc, base: base, begin: takeoff + 0.025 + f * 0.15, duration: fly, timing: glide, peak: Float(0.95 - 0.5 * f),
                   streak: false, keyTimes: [0, 0.1, 0.7, 1])
        }

        // 光球：彩虹的光晕，中间一点白
        let orb = CALayer()
        orb.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        orb.position = center
        orb.opacity = 0
        let halo = CAGradientLayer()
        halo.type = .conic
        halo.colors = spectrum
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 0.5, y: 0)
        halo.frame = orb.bounds
        halo.cornerRadius = 9
        halo.shadowColor = color(0.1)
        halo.shadowRadius = 12
        halo.shadowOpacity = 1
        halo.shadowOffset = .zero
        orb.addSublayer(halo)
        let core = CALayer()
        core.frame = orb.bounds.insetBy(dx: 4.5, dy: 4.5)
        core.cornerRadius = 4.5
        core.backgroundColor = NSColor.white.cgColor
        core.shadowColor = NSColor.white.cgColor
        core.shadowRadius = 6
        core.shadowOpacity = 1
        core.shadowOffset = .zero
        orb.addSublayer(core)
        root.addSublayer(orb)

        let born = gather - 0.2
        let life = land + 0.14 - born
        func at(_ t: Double) -> NSNumber { NSNumber(value: min(1, max(0, (t - born) / life))) }
        let shown = CAKeyframeAnimation(keyPath: "opacity")
        shown.values = [0, 1, 1, 0]
        shown.keyTimes = [0, at(gather - 0.06), at(land + 0.03), 1]
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [0.1, 1.45, 1.0, 0.82, 1.5, 0.2]
        pulse.keyTimes = [0, at(gather - 0.03), at(takeoff + 0.08), at(land - 0.02), at(land + 0.05), 1]
        let being = CAAnimationGroup()
        being.animations = [shown, pulse]
        being.beginTime = base + born
        being.duration = life
        orb.add(being, forKey: "being")
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = CGFloat.pi * 3
        turn.beginTime = base + born
        turn.duration = life
        halo.add(turn, forKey: "turn")
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = arc
        move.calculationMode = .paced
        move.beginTime = base + takeoff
        move.duration = fly
        move.timingFunction = glide
        move.fillMode = .forwards
        move.isRemovedOnCompletion = false
        orb.add(move, forKey: "fly")

        // ---------- 落：落点亮一圈
        let splash = CAShapeLayer()
        splash.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        splash.position = b
        splash.path = CGPath(ellipseIn: splash.bounds, transform: nil)
        splash.fillColor = nil
        splash.strokeColor = color(0.3)
        splash.lineWidth = 1.6
        splash.opacity = 0
        splash.shadowColor = NSColor.white.cgColor
        splash.shadowRadius = 5
        splash.shadowOpacity = 0.9
        splash.shadowOffset = .zero
        root.addSublayer(splash)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.6
        grow.toValue = 4
        let dim = CAKeyframeAnimation(keyPath: "opacity")
        dim.values = [0, 0.9, 0]
        dim.keyTimes = [0, 0.2, 1]
        let ripple = CAAnimationGroup()
        ripple.animations = [grow, dim]
        ripple.beginTime = base + land - 0.02
        ripple.duration = 0.3
        ripple.timingFunction = CAMediaTimingFunction(name: .easeOut)
        splash.add(ripple, forKey: "splash")

        return (land, land + 0.3)
    }

    /// 指的是一点：一圈光丝从周围旋进来（每根转大半圈、越走越快），外面一圈彩虹细环转着收拢
    private static func gatherAround(_ center: CGPoint, in root: CALayer, base: CFTimeInterval, duration: Double, timing: CAMediaTimingFunction) {
        let count = 22
        let radius: CGFloat = 62
        for i in 0..<count {
            let start = CGFloat(i) / CGFloat(count) * 2 * .pi + CGFloat(i % 3) * 0.13
            let reach = radius * (i % 3 == 0 ? 1 : i % 3 == 1 ? 0.8 : 0.62)
            let path = CGMutablePath()
            for k in 0...16 {
                let f = CGFloat(k) / 16
                let r = reach * pow(1 - f, 1.3)
                let a = start + f * 1.6 * .pi
                let p = CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
                if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            let streak = mote(size: CGSize(width: i % 3 == 0 ? 18 : 12, height: i % 3 == 0 ? 3 : 2.4), color: color(Double(i) / Double(count)), glow: 5)
            root.addSublayer(streak)
            travel(streak, along: path, base: base, begin: Double(i % 5) * 0.022, duration: duration - 0.1, timing: timing, peak: 1,
                   streak: true, keyTimes: [0, 0.18, 0.88, 1])
        }
        let ring = CAGradientLayer()
        ring.type = .conic
        ring.colors = spectrum
        ring.startPoint = CGPoint(x: 0.5, y: 0.5)
        ring.endPoint = CGPoint(x: 0.5, y: 0)
        ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        ring.position = center
        ring.opacity = 0
        let band = CAShapeLayer()
        band.frame = ring.bounds
        band.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 2, dy: 2), transform: nil)
        band.fillColor = nil
        band.strokeColor = NSColor.white.cgColor
        band.lineWidth = 1.8
        ring.mask = band
        root.addSublayer(ring)
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.08
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 1.5
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0.9, 0.8, 0]
        fade.keyTimes = [0, 0.22, 0.82, 1]
        let group = CAAnimationGroup()
        group.animations = [shrink, spin, fade]
        group.beginTime = base
        group.duration = duration
        group.timingFunction = timing
        ring.add(group, forKey: "gather")
    }

    /// 截的是一块：那一块的边框亮起来、收拢到中心；边上的光丝沿着弯路一起流过去
    private static func gatherFrame(_ r: CGRect, in root: CALayer, base: CFTimeInterval, duration: Double, timing: CAMediaTimingFunction) {
        let center = CGPoint(x: r.midX, y: r.midY)
        let frame = CAGradientLayer()
        frame.type = .conic
        frame.colors = spectrum
        frame.startPoint = CGPoint(x: 0.5, y: 0.5)
        frame.endPoint = CGPoint(x: 0.5, y: 0)
        frame.frame = r.insetBy(dx: -2, dy: -2)
        frame.opacity = 0
        let outline = CAShapeLayer()
        outline.frame = frame.bounds
        outline.path = CGPath(roundedRect: frame.bounds.insetBy(dx: 2, dy: 2), cornerWidth: 5, cornerHeight: 5, transform: nil)
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 2.5
        frame.mask = outline
        root.addSublayer(frame)
        let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
        shrink.values = [1, 1, 0.04]
        shrink.keyTimes = [0, 0.3, 1]
        shrink.timingFunctions = [CAMediaTimingFunction(name: .linear), timing]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 0.9, 0]
        fade.keyTimes = [0, 0.18, 0.82, 1]
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.beginTime = base
        group.duration = duration + 0.06
        frame.add(group, forKey: "gather")

        let count = 24
        let perimeter = 2 * (r.width + r.height)
        let sides: [(len: CGFloat, dx: CGFloat, dy: CGFloat)] = [(r.width, 1, 0), (r.height, 0, 1), (r.width, -1, 0), (r.height, 0, -1)]
        for i in 0..<count {
            // 沿边框均匀取点
            var d = perimeter * CGFloat(i) / CGFloat(count)
            var p = CGPoint(x: r.minX, y: r.minY)
            for side in sides {
                if d <= side.len {
                    p.x += side.dx * d
                    p.y += side.dy * d
                    break
                }
                p.x += side.dx * side.len
                p.y += side.dy * side.len
                d -= side.len
            }
            // 弯着进去：控制点 = 中点绕中心转一个角
            let mid = CGPoint(x: (p.x + center.x) / 2 - center.x, y: (p.y + center.y) / 2 - center.y)
            let turn: CGFloat = 0.9
            let control = CGPoint(x: center.x + mid.x * cos(turn) - mid.y * sin(turn), y: center.y + mid.x * sin(turn) + mid.y * cos(turn))
            let path = CGMutablePath()
            path.move(to: p)
            path.addQuadCurve(to: center, control: control)
            let streak = mote(size: CGSize(width: i % 2 == 0 ? 16 : 11, height: 2.6), color: color(Double(i) / Double(count)), glow: 5)
            root.addSublayer(streak)
            travel(streak, along: path, base: base, begin: 0.1 + Double(i % 5) * 0.018, duration: duration - 0.14, timing: timing, peak: 1,
                   streak: true, keyTimes: [0, 0.2, 0.86, 1])
        }
    }
}

/// 截一块屏幕：系统的十字框选（空格切换成选窗口，Esc 取消）。字条和对话卡片的输入胶囊都用这个
enum ComposerShot {
    /// done（主线程）：截下的图（取消了是 nil）、截的是屏幕上哪一块（CG；量不出来是 nil）。返回 false = 没能开始
    @discardableResult
    static func run(done: @escaping (_ file: URL?, _ region: CGRect?) -> Void) -> Bool {
        let out = Composer.tempFile(prefix: "shot")
        // 系统的框选不告诉我们框了哪一块，它的鼠标事件也不经过别的应用（全局事件监听收不到）：
        // 自己隔一会儿看一眼左键是不是按着，记下最后一次按下、松开时鼠标在哪 —— 框选的起点和终点
        var pressed: NSPoint?, lifted: NSPoint?
        var down = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let watch = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            let now = CGEventSource.buttonState(.combinedSessionState, button: .left)
            if now, !down {
                pressed = NSEvent.mouseLocation
                lifted = nil
            } else if !now, down {
                lifted = NSEvent.mouseLocation
            }
            down = now
        }
        RunLoop.main.add(watch, forMode: .common)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", "-t", "png", out.path]
        task.terminationHandler = { _ in
            DispatchQueue.main.async {
                watch.invalidate()
                let released = lifted ?? NSEvent.mouseLocation
                let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
                guard size > 0 else { done(nil, nil); return }
                let region = capturedRegion(file: out, pressed: pressed, released: released)
                if let region {
                    Log.info("截屏：截的那一块 \(Int(region.minX)),\(Int(region.minY)) \(Int(region.width))x\(Int(region.height))\(pressed == nil ? "（没看到按下，按图的大小估的）" : "")")
                }
                done(out, region)
            }
        }
        do { try task.run() } catch {
            watch.invalidate()
            Log.info("截屏没能开始（\(error.localizedDescription)）")
            return false
        }
        return true
    }

    /// 刚才框的是屏幕上哪一块（CG）。图有多大是准的（像素 ÷ 屏幕倍数）；在哪儿靠按下、松开两点：
    /// - 拖出来的框：两点围成的那一块，和图的大小对得上就用它；
    /// - 点选窗口（按下、松开在同一处）、两点围成的和图的大小对不上、或者根本没看到按下：以那一点（两点的中间）为中心、
    ///   按图的大小估一块（位置不一定贴合，但动效总有个出处）。
    private static func capturedRegion(file: URL, pressed: NSPoint?, released: NSPoint) -> CGRect? {
        let b = ScreenGeometry.toCG(released)
        let a = pressed.map(ScreenGeometry.toCG) ?? b
        guard let rep = NSImageRep(contentsOf: file), rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        let screen = ScreenGeometry.screen(containing: a) ?? NSScreen.main
        let scale = screen?.backingScaleFactor ?? 2
        let w = CGFloat(rep.pixelsWide) / scale, h = CGFloat(rep.pixelsHigh) / scale
        guard w >= 4, h >= 4 else { return nil }
        let dragged = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        if abs(dragged.width - w) <= max(6, w * 0.08), abs(dragged.height - h) <= max(6, h * 0.08) { return dragged }
        var r = CGRect(x: dragged.midX - w / 2, y: dragged.midY - h / 2, width: w, height: h)
        // 估出来的别跑到屏幕外面
        if let s = screen.map({ ScreenGeometry.toCG($0.frame) }) {
            r.origin.x = min(max(r.minX, s.minX), max(s.minX, s.maxX - w))
            r.origin.y = min(max(r.minY, s.minY), max(s.minY, s.maxY - h))
        }
        return r
    }
}

/// 「指一处」：每块屏幕上盖一层几乎透明的面板，接住下一次点击（这一下不落到下面的应用上），点的那一点交回去。
/// 在字条下面一层：点字条照常。右键 = 不指了。对话卡片的输入胶囊也用这个（卡片在它下面：点在卡片上 = 不指了，见 Coordinator）
final class ComposerPicker {
    var onPick: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?
    private var panels: [NSPanel] = []

    func begin() {
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = NSColor.black.withAlphaComponent(0.07)   // 屏幕暗一点点：看得出现在是在指
            panel.ignoresMouseEvents = false   // 明确设成 false：整块都接点击（默认会按透明度放行）
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            let view = ComposerPickView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onPick = { [weak self] p in self?.onPick?(p) }
            view.onCancel = { [weak self] in self?.onCancel?() }
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(panel, "字条的指一处")
            panels.append(panel)
        }
        NSCursor.crosshair.set()
    }

    func end() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        NSCursor.arrow.set()
    }
}

fileprivate final class ComposerPickView: NSView {
    var onPick: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onPick?(ScreenGeometry.toCG(NSEvent.mouseLocation)) }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }
}

/// 面板不是 key 时第一下点击也算数（在听时点话筒结束、停着时点 ✕）
fileprivate final class ComposerHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

fileprivate final class ComposerTextView: NSTextView {
    /// ⌘V 先问一句是不是图片 / 文件（是就收成附件）
    var onPaste: (() -> Bool)?
    /// 输入法正在组字的内容变了（这时 textDidChange 不一定来）
    var onMarked: (() -> Void)?

    /// 选中的那一段写成纯文字（小标签换成〔…〕）
    var plain: ((NSRange) -> String)?
    /// 点了一下句子里的小标签（它的编号）
    var onTokenClick: ((Int) -> Void)?
    /// 鼠标停在哪个小标签上（nil = 挪开了）
    var onTokenHover: ((Int?) -> Void)?
    private var hoverArea: NSTrackingArea?
    private var hovered: Int?

    /// 这一点（输入框自己的坐标）上的小标签
    func token(at p: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let origin = textContainerOrigin
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? ComposerTokenCell else { return }
            let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
            let box = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: origin.x, dy: origin.y)
            if box.contains(p) {
                found = cell.id
                stop.pointee = true
            }
        }
        return found
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        // 字条停着（不是 key）时也要知道鼠标在哪
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(a)
        hoverArea = a
    }

    private func hover(_ event: NSEvent) {
        let id = token(at: convert(event.locationInWindow, from: nil))
        if id != nil { NSCursor.pointingHand.set() }   // 小标签点得动：不是打字的那个光标
        guard id != hovered else { return }
        hovered = id
        onTokenHover?(id)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea === hoverArea, hovered != nil else { return }
        hovered = nil
        onTokenHover?(nil)
    }

    /// 按在小标签上：松手时还在它上面 = 点了它一下（不选中它、不把它拖走）；别处照常
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount == 1, let id = token(at: convert(event.locationInWindow, from: nil)) else {
            super.mouseDown(with: event)
            return
        }
        while let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            guard e.type == .leftMouseUp else { continue }
            if token(at: convert(e.locationInWindow, from: nil)) == id { onTokenClick?(id) }
            break
        }
    }

    /// 只读纯文字进来（粘贴、拖进来的带格式的字都按纯文字收）
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func paste(_ sender: Any?) {
        if onPaste?() == true { return }
        // 对象字符不收（别处复制来的小标签在这里只是个空位）
        guard let s = NSPasteboard.general.string(forType: .string)?.replacingOccurrences(of: "\u{FFFC}", with: ""), !s.isEmpty else { return }
        insertText(s, replacementRange: selectedRange())
    }

    override func copy(_ sender: Any?) { writeSelection() }

    override func cut(_ sender: Any?) {
        if writeSelection() { delete(sender) }
    }

    @discardableResult
    private func writeSelection() -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plain?(range) ?? (string as NSString).substring(with: range), forType: .string)
        return true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarked?()
    }

    override func unmarkText() {
        super.unmarkText()
        onMarked?()
    }
}

/// 句子里的小标签：带上的一样东西（另外指的一处、一张图、一个文件），在输入框里占一个字符的位置。
/// 样子和上面那排的标签一样（图标 + 字），矮一点，放得进 20pt 的行高里；点一下看它带了什么
fileprivate final class ComposerTokenCell: NSTextAttachmentCell {
    let id: Int
    /// 上面写的字（NSCell 自己有个 title，不用它）
    var label: String
    /// 应用图标；没有就画 symbol
    var icon: NSImage?
    var symbol: String
    /// 还在看（「正在看这里…」）：淡一些
    var dim: Bool

    static let height: CGFloat = 18
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    /// 字最宽这么多，再长截掉（点一下能看全）
    private static let maxTitle: CGFloat = 150
    /// 和两边的字隔开一点
    private static let margin: CGFloat = 2
    private static let iconSide: CGFloat = 13

    init(id: Int, label: String, icon: NSImage?, symbol: String, dim: Bool) {
        self.id = id
        self.label = label
        self.icon = icon
        self.symbol = symbol
        self.dim = dim
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError("ComposerTokenCell 不从归档里来") }

    /// NSCell 默认的复制是按位拷贝，Swift 的存储属性经不起：自己重新建一个
    override func copy(with zone: NSZone? = nil) -> Any {
        ComposerTokenCell(id: id, label: label, icon: icon, symbol: symbol, dim: dim)
    }

    private var titleWidth: CGFloat {
        min(ceil((label as NSString).size(withAttributes: [.font: Self.font]).width), Self.maxTitle)
    }

    override func cellSize() -> NSSize {
        NSSize(width: Self.margin * 2 + 6 + Self.iconSide + 4 + titleWidth + 7, height: Self.height)
    }

    /// 往基线下面沉一点：和旁边 15pt 的字上下居中
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -4) }

    override func wantsToTrackMouse() -> Bool { true }

    override func draw(withFrame frame: NSRect, in controlView: NSView?) {
        let pill = frame.insetBy(dx: Self.margin, dy: 0)
        NSColor.white.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
        let box = NSRect(x: pill.minX + 6, y: pill.midY - Self.iconSide / 2, width: Self.iconSide, height: Self.iconSide)
        if let icon {
            icon.draw(in: box, from: .zero, operation: .sourceOver, fraction: dim ? 0.5 : 1, respectFlipped: true,
                      hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
        } else {
            let config = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white.withAlphaComponent(dim ? 0.45 : 0.75)]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let size = glyph.size
                let k = min(1, box.width / max(size.width, 1), box.height / max(size.height, 1))
                let r = NSRect(x: box.midX - size.width * k / 2, y: box.midY - size.height * k / 2, width: size.width * k, height: size.height * k)
                glyph.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.white.withAlphaComponent(dim ? 0.5 : 0.9),
                                                    .paragraphStyle: style]
        let h = ceil(Self.font.ascender - Self.font.descender)
        let line = NSRect(x: box.maxX + 4, y: pill.midY - h / 2, width: titleWidth + 1, height: h)
        (label as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    /// 画成一张图（状态图里用，和输入框里画出来的是同一份）
    func rendered() -> NSImage {
        NSImage(size: cellSize(), flipped: true) { [self] rect in
            draw(withFrame: rect, in: nil)
            return true
        }
    }
}

fileprivate struct ComposerTextHost: NSViewRepresentable {
    let scroll: NSScrollView
    func makeNSView(context: Context) -> NSScrollView { scroll }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

// MARK: - SwiftUI

struct ComposerMenu: Equatable {
    /// add：「＋」里的两行；info：点开某个标签（它的编号），只有一段说明；hint：指一处时的那一句怎么做。add 和 hint 贴着右边那排按钮
    enum Kind: Equatable { case destinations, add, hint, info(Int) }
    struct Row: Equatable, Identifiable {
        var id: String
        var title: String
        var detail: String?
        var symbol: String
        var icon: NSImage?
        var checked: Bool
        var destination: ComposerDestination?
        /// 行尾的小字（快捷键）
        var trailing: String? = nil
    }
    var kind: Kind
    var rows: [Row]
    var selected: Int
    /// 列表底下的说明
    var footer: String?
    /// 说明上面的小标题
    var title: String? = nil
    /// info：这一样的预览（带了什么）
    var preview: ComposerPreview? = nil
    /// 贴着右边那排按钮（否则贴着左边的去向）
    var atButtons: Bool { kind == .add || kind == .hint }
}

final class ComposerViewModel: ObservableObject {
    @Published var token = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
    @Published var chips: [ComposerChip] = []
    @Published var hasText = false
    /// 能发出了（右边是发出按钮；否则是话筒）
    @Published var canSend = false
    @Published var placeholder = ""
    @Published var textHeight: CGFloat = ComposerMetrics.lineHeight
    @Published var parked = false
    @Published var listening = false
    /// 正等着在屏幕上点一下（指一处）
    @Published var picking = false
    /// 带满了：不能再指、再截
    @Published var full = false
    @Published var menu: ComposerMenu?
    @Published var shown = false
    @Published var leaving = false
    @Published var shakeToken = 0
    /// 正拖着文件悬在字条上
    @Published var dropping = false
    /// 列表最高能有多高（字条长过去的那一边屏幕上剩的空间）
    @Published var menuSpace: CGFloat = 480
    @Published var canvasSize: CGSize = .zero
    @Published var width: CGFloat = ComposerMetrics.width
    /// 字条顶边固定、往下长（列表在下面）；否则底边固定、往上长
    @Published var growDown = true
    /// 长按处在字条宽度上的位置（0~1）：入场从这里长出来
    @Published var anchorX: CGFloat = 0.5

    /// 字条现在多高（排版量出来的；不触发重画）
    var measuredHeight: CGFloat = ComposerMetrics.minHeight
    var cardHeight: CGFloat { max(measuredHeight, ComposerMetrics.minHeight) }
}

struct ComposerActions {
    var token: () -> Void = {}
    /// 点了「＋」
    var add: () -> Void = {}
    /// 点了「指一处」（正在指的时候再点一下 = 不指了）
    var pick: () -> Void = {}
    var mic: () -> Void = {}
    var send: () -> Void = {}
    var removeChip: (Int) -> Void = { _ in }
    /// 点了一下标签（看它带了什么）
    var chipInfo: (Int) -> Void = { _ in }
    /// 鼠标移到了上面那排的一个标签上（true）/ 挪开了（false）
    var chipHover: (Int, Bool) -> Void = { _, _ in }
    /// 在拖字条（false）/ 松手了（true）
    var drag: (Bool) -> Void = { _ in }
    var pickRow: (Int) -> Void = { _ in }
    /// 鼠标移到了列表的第几行
    var hoverRow: (Int) -> Void = { _ in }
    var drop: ([URL]) -> Void = { _ in }
}

/// 透明画布：把字条和列表放到位，做入场 / 退场
fileprivate struct ComposerCanvas: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = ComposerMetrics.self
        let visible = model.shown && !model.leaving
        let scale: CGFloat = model.leaving ? 0.97 : (model.shown ? 1 : (reduceMotion ? 0.98 : 0.6))
        ComposerStack(model: model, textHost: textHost, actions: actions)
            .frame(width: model.width, alignment: .leading)
            .keyframeAnimator(initialValue: CGFloat(0), trigger: model.shakeToken) { content, dx in   // 发不出去：轻摇一下
                content.offset(x: dx)
            } keyframes: { _ in
                LinearKeyframe(-7, duration: 0.05)
                LinearKeyframe(6, duration: 0.08)
                LinearKeyframe(-4, duration: 0.08)
                LinearKeyframe(2, duration: 0.07)
                LinearKeyframe(0, duration: 0.07)
            }
            .scaleEffect(scale, anchor: UnitPoint(x: model.anchorX, y: model.growDown ? 0 : 1))
            .opacity(visible ? 1 : 0)
            .onDrop(of: [UTType.fileURL], isTargeted: Binding(get: { model.dropping }, set: { model.dropping = $0 })) { providers in
                var urls: [URL] = []
                let group = DispatchGroup()
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { urls.append(url) } }
                        DispatchQueue.main.async { group.leave() }
                    }
                }
                group.notify(queue: .main) { actions.drop(urls) }
                return true
            }
            .padding(m.inset)
            .frame(width: max(model.canvasSize.width, 1), height: max(model.canvasSize.height, 1), alignment: model.growDown ? .top : .bottom)
            .environment(\.colorScheme, .dark)
    }
}

/// 字条 + 列表（列表在字条长过去的那一边）
struct ComposerStack: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.growDown, let menu = model.menu { list(menu) }
            ComposerCard(model: model, textHost: textHost, actions: actions)
            if model.growDown, let menu = model.menu { list(menu) }
        }
        .environment(\.colorScheme, .dark)
    }

    private func list(_ menu: ComposerMenu) -> some View {
        ComposerMenuView(menu: menu, space: model.menuSpace, pick: actions.pickRow, hover: actions.hoverRow)
            .frame(maxWidth: .infinity, alignment: menu.atButtons ? .trailing : .leading)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: menu.atButtons ? (model.growDown ? .topTrailing : .bottomTrailing)
                                                                                           : (model.growDown ? .topLeading : .bottomLeading))))
    }
}

/// 字条本体
struct ComposerCard: View {
    @ObservedObject var model: ComposerViewModel
    let textHost: AnyView
    let actions: ComposerActions
    @Environment(\.colorScheme) private var scheme
    static let chipHeight: CGFloat = 24
    /// 标签那排离顶边、离下面的字多远
    static let chipTop: CGFloat = 10
    static let chipGap: CGFloat = 8
    private static let button: CGFloat = 28

    var body: some View {
        let m = ComposerMetrics.self
        let shape = RoundedRectangle(cornerRadius: m.radius, style: .continuous)
        let pad = (m.minHeight - m.lineHeight) / 2
        let edge = (m.minHeight - Self.button) / 2
        VStack(alignment: .leading, spacing: 0) {
            if !model.chips.isEmpty {
                ComposerFlow(spacing: 6, lineSpacing: 6) {
                    ForEach(model.chips) { c in
                        ComposerChipView(chip: c, info: { actions.chipInfo(c.id) }, hover: { actions.chipHover(c.id, $0) }) { actions.removeChip(c.id) }
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .padding(.top, Self.chipTop)
                .padding(.horizontal, 2)
                .transition(.opacity)
            }
            HStack(alignment: .bottom, spacing: 9) {
                ComposerTokenView(token: model.token, action: actions.token)
                    .padding(.bottom, edge)
                ZStack(alignment: .topLeading) {
                    if !model.hasText {
                        Text(model.listening ? "在听，说完再点一下话筒" : model.placeholder)
                            .font(.system(size: m.fontSize, weight: .medium))
                            .foregroundStyle(m.dimColor)
                            .lineLimit(1)
                            .frame(height: m.lineHeight)
                            .allowsHitTesting(false)
                    }
                    textHost.opacity(model.listening ? 0.72 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: model.textHeight)
                .padding(.top, model.chips.isEmpty ? pad : Self.chipGap)
                .padding(.bottom, pad)
                HStack(spacing: 6) {
                    // 再带点什么：「＋」里是全的（指一处、截一块屏幕，还写着贴图、拖文件）；最常用的指一处另外摆一个在话筒旁边，
                    // 少点一下（在听的时候都收起来）
                    if !model.listening {
                        HStack(spacing: 2) {
                            ComposerToolButton(symbol: "plus", active: model.menu?.kind == .add, dimmed: false, help: Composer.addHelp, label: "带上别的", action: actions.add)
                            ComposerToolButton(symbol: Composer.pickSymbol, active: model.picking, dimmed: model.full,
                                               help: Composer.pickHelp(full: model.full), label: "指一处", action: actions.pick)
                        }
                    }
                    if model.listening {
                        ComposerRoundButton(symbol: "stop.fill", filled: true, tint: Color(red: 1, green: 0.27, blue: 0.23), help: "说完了", action: actions.mic)
                    } else if model.canSend {
                        ComposerRoundButton(symbol: "arrow.up", filled: true, help: "发出（回车）", action: actions.send)
                    } else {
                        ComposerRoundButton(symbol: "mic.fill", filled: false, help: "改用说话", action: actions.mic)
                    }
                }
                .padding(.bottom, edge)
            }
        }
        .padding(.horizontal, edge)
        .background(shape.fill(m.fill))
        .contentShape(shape)
        .gesture(DragGesture(minimumDistance: 3).onChanged { _ in actions.drag(false) }.onEnded { _ in actions.drag(true) })
        .background(GeometryReader { g in Color.clear.preference(key: ComposerHeightKey.self, value: g.size.height) })
        .onPreferenceChange(ComposerHeightKey.self) { model.measuredHeight = $0 }
        .overlay { ComposerRim(shape: shape, quiet: model.parked, turning: model.listening) }
        .overlay { if model.dropping { shape.strokeBorder(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])) } }
        .clipShape(shape)
        .background(
            shape.fill(Color.black.opacity(scheme == .dark ? 0.45 : 0.25))
                .padding(.horizontal, 8)
                .blur(radius: 14)
                .offset(y: 10)
        )
        .opacity(model.parked ? 0.62 : 1)
        .environment(\.colorScheme, .dark)
    }
}

fileprivate struct ComposerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// 标签一个接一个排，一行放不下就换行
fileprivate struct ComposerFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let size = v.sizeThatFits(.unspecified)
            let w = min(size.width, width)
            if x > 0, x + w > width {
                x = 0
                y += rowH + lineSpacing
                rowH = 0
            }
            frames.append(CGRect(x: x, y: y, width: w, height: size.height))
            x += w + spacing
            rowH = max(rowH, size.height)
        }
        return (frames, y + rowH)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? ComposerMetrics.width
        return CGSize(width: width, height: arrange(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(subviews, width: bounds.width).frames
        for (v, f) in zip(subviews, frames) {
            v.place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(width: f.width, height: f.height))
        }
    }
}

/// 左边那一小块：去向
fileprivate struct ComposerTokenView: View {
    let token: ComposerToken
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: token.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(token.picked ? AnyShapeStyle(Color.white) : AnyShapeStyle(ComposerLight.gradient(30)))
                Text(token.text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(token.picked ? 0.96 : 0.74))
                if let g = token.guess {
                    Text("· " + g)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .padding(.leading, 1)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(token.picked ? 0.16 : 0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("发给谁：Tab 选；\(ComposerDestinations.newKey) 新对话；⌘1、⌘2… 右上角那一排从左往右数第几个对话")
    }
}

fileprivate struct ComposerChipView: View {
    let chip: ComposerChip
    var info: () -> Void = {}
    /// 鼠标移到标签的字上（true）/ 挪开了（false）
    var hover: (Bool) -> Void = { _ in }
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            // 点标签上的字：看它到底带了什么
            Button(action: info) {
                HStack(spacing: 5) {
                    icon.frame(width: 14, height: 14)
                    Text(chip.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(chip.kind == .pending ? 0.5 : 0.86))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover(perform: hover)
            if chip.kind != .pending {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("不带这个")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, chip.kind == .pending ? 9 : 4)
        .frame(height: ComposerCard.chipHeight)
        .background(Capsule().fill(Color.white.opacity(0.1)))
        .fixedSize()
    }

    @ViewBuilder private var icon: some View {
        switch chip.kind {
        case .scene, .field:
            if let i = chip.bundleID.flatMap(ComposerIcons.app) {
                Image(nsImage: i).resizable().interpolation(.high)
            } else {
                Image(systemName: chip.kind == .field ? "character.cursor.ibeam" : "macwindow").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        case .image:
            Image(systemName: "photo").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.7))
        case .file:
            Image(systemName: "doc").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.white.opacity(0.7))
        case .pending:
            Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.45))
        }
    }
}

fileprivate struct ComposerRoundButton: View {
    let symbol: String
    let filled: Bool
    var tint: Color = Color(red: 0.96, green: 0.96, blue: 0.97)
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(filled ? Color.black.opacity(0.86) : Color.white.opacity(0.78))
                .frame(width: 28, height: 28)
                .background(Circle().fill(filled ? tint : Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 话筒旁边的小工具按钮（「＋」、指一处）：平时只有图标，不和话筒 / 发出抢；鼠标移上去垫一块底；
/// active（正等着你在屏幕上点）整个亮着；dimmed（带满了）变淡，点了字条晃一下
fileprivate struct ComposerToolButton: View {
    let symbol: String
    let active: Bool
    let dimmed: Bool
    let help: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Color.black.opacity(0.86) : Color.white.opacity(hovering && !dimmed ? 0.95 : 0.62))
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? Color(red: 0.96, green: 0.96, blue: 0.97) : Color.white.opacity(hovering && !dimmed ? 0.12 : 0)))
                .contentShape(Circle())
                .opacity(dimmed ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}

/// 和彩虹光环同一套颜色（Glow.swift），略提亮
fileprivate enum ComposerLight {
    /// 绕一圈的彩虹（angle：起点从正上方顺时针转过的角度）
    static func gradient(_ angle: Double) -> AngularGradient {
        let colors = (GlowAnimator.palette + [GlowAnimator.palette[0]]).map {
            Color(red: Double($0.x) * 0.9 + 0.1, green: Double($0.y) * 0.9 + 0.1, blue: Double($0.z) * 0.9 + 0.1)
        }
        return AngularGradient(gradient: Gradient(colors: colors), center: .center, angle: .degrees(angle - 90))
    }
}

/// 一圈细彩边：打字时不动；在听时慢慢转；停着时换成一圈灰线
fileprivate struct ComposerRim<S: InsettableShape>: View {
    let shape: S
    let quiet: Bool
    let turning: Bool

    var body: some View {
        ZStack {
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            if !quiet {
                if turning {
                    TimelineView(.animation) { t in
                        shape.strokeBorder(ComposerLight.gradient(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90), lineWidth: 1.5)
                    }
                } else {
                    shape.strokeBorder(ComposerLight.gradient(30), lineWidth: 1.2).opacity(0.7)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// 放在滚动内容里的一小块：找到包着它的 NSScrollView，滚动时报告滚到了哪（内容被推上去多少点）
fileprivate struct ComposerScrollProbe: NSViewRepresentable {
    let moved: (CGFloat) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.moved = moved }

    final class Probe: NSView {
        var moved: ((CGFloat) -> Void)?
        private weak var watched: NSClipView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            guard let clip = enclosingScrollView?.contentView, clip !== watched else { return }
            if let watched { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: watched) }
            watched = clip
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
            scrolled()
        }

        @objc private func scrolled() {
            guard let clip = watched else { return }
            moved?(clip.bounds.origin.y)
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

/// 去向 / 「＋」的列表；也用来放一段说明（标签带了什么、指一处怎么做）
fileprivate struct ComposerMenuView: View {
    let menu: ComposerMenu
    /// 最高能有多高：行多了放不下就在里面滚，上下边缘虚化提示还有
    var space: CGFloat = 480
    let pick: (Int) -> Void
    var hover: (Int) -> Void = { _ in }
    /// 滚到哪了（内容顶边相对列表顶边，往上滚是负的）
    @State private var offset: CGFloat = 0

    private static let rowGap: CGFloat = 2
    private static let pad: CGFloat = 6
    private static func rowHeight(_ row: ComposerMenu.Row) -> CGFloat { row.detail == nil ? 32 : 42 }
    /// 那几行本来要多高
    private var rowsHeight: CGFloat {
        menu.rows.reduce(0) { $0 + Self.rowHeight($1) } + Self.rowGap * CGFloat(max(0, menu.rows.count - 1))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        // 只有去向列表会长（开着的对话、星标对话）：超出能放的高度才包进滚动里
        let room = space - 2 * Self.pad
        let scrolls = menu.kind == .destinations && rowsHeight > room
        VStack(alignment: .leading, spacing: Self.rowGap) {
            if scrolls { scrolling(height: room) } else { rows }
            if let p = menu.preview {
                // 放得下就整块摆出来（有多高占多高）；太长（屏幕边上地方小）在里面滚
                ComposerCapHeight(max: room) {
                    ViewThatFits(in: .vertical) {
                        CarryPreviewView(preview: p)
                        ScrollView(.vertical, showsIndicators: true) { CarryPreviewView(preview: p) }
                    }
                }
            }
            if let t = menu.title {
                Text(t)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
            }
            if let f = menu.footer {
                // 列表底下的说明是淡的；只有说明（点开标签看带了什么）时它就是正文，亮一些
                Text(f)
                    .font(.system(size: menu.rows.isEmpty && menu.title != nil ? 12 : 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(menu.rows.isEmpty && menu.title != nil ? 0.86 : 0.45))
                    .lineSpacing(menu.rows.isEmpty && menu.title != nil ? 5 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.disabled)
                    .padding(.horizontal, 10)
                    .padding(.top, menu.title == nil ? 6 : 3)
                    .padding(.bottom, 4)
            }
        }
        .padding(Self.pad)
        .frame(width: menu.kind == .add ? 290 : menu.kind == .hint ? 300 : 330, alignment: .leading)
        .background(shape.fill(Color(white: 0.07)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .background(shape.fill(Color.black.opacity(0.35)).padding(.horizontal, 8).blur(radius: 14).offset(y: 10))
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            ForEach(Array(menu.rows.enumerated()), id: \.element.id) { i, row in
                Button { pick(i) } label: { rowView(row, selected: i == menu.selected) }
                    .buttonStyle(.plain)
                    .onHover { inside in if inside { hover(i) } }
                    .id(row.id)
            }
        }
    }

    /// 放不下：在里面滚。上面 / 下面还有没露出来的行时，那一头虚化；键盘挪高亮时把那一行滚进来
    private func scrolling(height: CGFloat) -> some View {
        let more = rowsHeight - height   // 一共能滚多远
        let fadeTop: CGFloat = offset < -1 ? 26 : 0
        let fadeBottom: CGFloat = offset > -more + 1 ? 26 : 0
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // 滚到哪了问底下的 NSScrollView（SwiftUI 这边量不到滚动中的位置）
                rows.background(ComposerScrollProbe { y in if abs(offset + y) > 0.5 { offset = -y } })
            }
            .onChange(of: menu.selected) { _, i in
                guard menu.rows.indices.contains(i) else { return }
                withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo(menu.rows[i].id, anchor: .center) }
            }
            .onAppear {
                if menu.rows.indices.contains(menu.selected) { proxy.scrollTo(menu.rows[menu.selected].id, anchor: .center) }
            }
        }
        .frame(height: height)
        .mask(
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: fadeTop)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fadeBottom)
            }
        )
        .animation(.easeOut(duration: 0.12), value: fadeTop)
        .animation(.easeOut(duration: 0.12), value: fadeBottom)
    }

    private func rowView(_ row: ComposerMenu.Row, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Group {
                if let i = row.icon {
                    Image(nsImage: i).resizable().interpolation(.high).frame(width: 16, height: 16)
                } else {
                    Image(systemName: row.symbol).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(row.symbol == ComposerDestinations.starSymbol ? Color(red: 1, green: 0.8, blue: 0.3) : Color.white.opacity(0.75))
                }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.white.opacity(0.94)).lineLimit(1)
                if let d = row.detail {
                    Text(d).font(.system(size: 11, weight: .regular)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let t = row.trailing {
                Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.42))
            }
            if row.checked {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: row.detail == nil ? 32 : 42)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(selected ? 0.11 : 0)))
        .contentShape(Rectangle())
    }
}

/// 里面的东西最高这么高：它要多高就占多高（不像 frame(maxHeight:) 那样有多少地方占多少）
fileprivate struct ComposerCapHeight: Layout {
    var max: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        return v.sizeThatFits(ProposedViewSize(width: proposal.width, height: max))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

