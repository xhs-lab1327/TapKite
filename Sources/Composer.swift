// Composer.swift — 字条：AI 手势之后打字用的那张小条（判断和文字在 ComposerModel.swift）
// 这个文件只管把几块接起来：什么时候开、停、收，按了什么键、点了什么怎么办。窗口在 ComposerWindow（摆哪在 ComposerLayout），
// 输入框和句子里的小标签在 ComposerInput，带着哪些东西在 ComposerCarry，去向在 ComposerRouting，截屏 / 指一处 / 剪贴板在 ComposerCapture，
// 画面在 ComposerViews、ComposerMenuView（字体颜色在 ComposerStyle），飞进字条的光在 ComposerFlight，离屏截图在 ComposerSnapshots。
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

final class Composer {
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

    private let model: ComposerViewModel
    private let window: ComposerWindow
    private let input: ComposerInput
    private let routing = ComposerRouting()
    private var carry = ComposerCarry()
    private var request = Request(point: .zero)
    private var generation = 0
    /// 截屏、说话时会暂时失去键盘焦点：不算「点了别处」
    private var suspended = false
    private var parkWork: DispatchWorkItem?
    /// Esc 丢掉的那一份（10 分钟内 ↑ 拿回来）
    private var kept: ComposerCarry.Kept?
    /// 说话前已经打的字（没说成时放回去）
    private var typedBeforeVoice = ""
    /// 正在「指一处」：屏幕上盖着一层接下一次点击的面板
    private var picker: ComposerPicker?
    /// 鼠标停在标签上：等一下再出预览；挪开了：等一下再收
    private var hoverWork: DispatchWorkItem?
    /// 点了一下留住的那个预览（鼠标挪开也不收）；鼠标停出来的不记
    private var pinnedInfo: Int?

    private init() {
        let model = ComposerViewModel()
        self.model = model
        window = ComposerWindow(model: model)
        input = ComposerInput(model: model)
        let host = ComposerHostingView(rootView: ComposerCanvas(model: model, textHost: AnyView(ComposerTextHost(scroll: input.scroll)),
                                                              actions: actions))
        host.sizingOptions = []
        window.panel.contentView = host
        window.panel.onKey = { [weak self] key in self?.keyChanged(key) }
        window.panel.onShortcut = { [weak self] e in self?.handleShortcut(e) ?? false }
        window.panel.contentHit = { [weak self] p in self?.contains(p) ?? false }
        input.carry = { [weak self] in self?.carry ?? ComposerCarry() }
        input.onScreen = { [weak self] in self?.window.onScreen ?? false }
        input.onTokens = { [weak self] now in self?.tokensChanged(now) }
        input.onTyped = { [weak self] in
            self?.closeMenu()
            self?.scheduleRoute()
        }
        input.onCommand = { [weak self] sel in self?.command(sel) ?? false }
        input.onPaste = { [weak self] in self?.pasteAttachments() ?? false }
        input.onTokenClick = { [weak self] id in self?.toggleChipInfo(id) }
        input.onTokenHover = { [weak self] id in self?.hoverChip(id) }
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
            drag: { [weak self] ended in self?.window.dragged(ended: ended) },
            pickRow: { [weak self] i in self?.pickMenuRow(i) },
            hoverRow: { [weak self] i in self?.hoverMenuRow(i) },
            drop: { [weak self] urls in self?.addFiles(urls.map(\.path)) })
    }

    // MARK: - 对外

    /// 字条在屏幕上（在写，或者停着）
    var isOpen: Bool { window.isOpen }
    var isListening: Bool { model.listening }
    /// 调用方记在这张字条上的东西（这次用的 AI 服务）；服务换了，调用方会改记成新的
    var owner: Any? {
        get { request.owner }
        set { request.owner = newValue }
    }
    var anchor: CGPoint { request.point }
    /// 还带着的输入框（Field.payload）
    var field: Any? { carry.scenes.contains { $0.isField } ? request.field?.payload : nil }

    /// 打开一张新的字条（已经有一张：换掉，原来的草稿留着可以拿回来）。返回第一处的编号：场景取到后用 finishScene 填上
    @discardableResult
    func open(_ r: Request) -> Int {
        if isOpen { keepDraft() }
        generation += 1
        parkWork?.cancel(); parkWork = nil
        routing.cancelScheduled()
        request = r
        carry.scenes = []
        carry.files = []
        carry.flying = []
        carry.inText = []
        routing.reset()
        suspended = false
        typedBeforeVoice = ""
        input.textView.isEditable = true   // 上一张还在淡出时就开了新的：那时输入框是关着的
        let first = carry.newID()
        carry.autoSceneID = first
        var facts: ComposerSceneFacts?
        if let f = r.field { facts = ComposerSceneFacts(app: f.app, field: f.chars, fieldText: f.text) }
        carry.scenes.append(.init(id: first, isField: r.field != nil, pending: true, facts: facts, bundleID: r.field?.bundleID, payload: nil))

        input.setText(r.text)
        withTransaction(ComposerWindow.still) {
            model.shown = false
            model.leaving = false
            model.parked = false
            model.listening = false
            model.menu = nil
            model.placeholder = placeholder
            model.shakeToken = 0
        }
        rebuildChips(animated: false)
        window.place(at: request.point, capsule: request.capsule, avoid: request.avoid)
        present()
        refreshRoute()
        focus()
        return first
    }

    /// 再带上一处：光标处插一个「正在看这里…」的小标签。返回编号；带满了返回 nil。
    /// from：指的 / 长按的那一点（CG）——光从那一点周围汇聚起来、飞到光标处，落下了小标签才出来（减弱动态时直接出）
    func beginScene(from point: CGPoint? = nil) -> Int? {
        guard isOpen, !carry.isFull else { return nil }
        let id = carry.newID()
        carry.scenes.append(.init(id: id, isField: false, pending: true, facts: nil, bundleID: nil, payload: nil, inline: true))
        contentAdded()
        guard let point, let landing = landingPoint, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !debugNoKey else {
            insertToken(id)
            return id
        }
        carry.flying.insert(id)
        syncFull()
        let g = generation
        ComposerFlight.play(from: .point(point), to: landing) { [weak self] in
            guard let self else { return }
            // 路上没取到东西的那一处已经去掉了：不出标签
            if self.generation == g, self.carry.scenes.contains(where: { $0.id == id }) { self.insertToken(id) }
            self.carry.flying.remove(id)
            self.syncFull()
        }
        return id
    }

    /// 新的小标签会落在哪（CG）：输入框里光标的位置
    private var landingPoint: CGPoint? {
        guard let f = frame else { return nil }
        guard let p = input.caret else { return CGPoint(x: f.midX, y: f.midY) }
        // 光标滚出了输入框（字多了在里面滚）：落在字条上
        return f.insetBy(dx: -8, dy: -8).contains(p) ? p : CGPoint(x: f.midX, y: f.midY)
    }

    /// 场景取到了（payload 为 nil = 没取到：这个标签去掉；长按处的输入框那一个留着）
    func finishScene(_ id: Int, facts: ComposerSceneFacts?, bundleID: String?, payload: Any?) {
        switch carry.finish(id, facts: facts, bundleID: bundleID, payload: payload) {
        case .unknown: return
        case .removed:
            input.removeToken(id)
            rebuildChips(animated: true)
            return
        case .updated: break
        }
        rebuildChips(animated: true)
        input.refreshToken(id)
        scheduleRoute()
    }

    /// 贴进来 / 拖进来 / 截下来的图和文件：每样在光标处插一个小标签
    func addFiles(_ paths: [String], screenshot: Bool = false) {
        guard isOpen else { return }
        var added = 0
        for p in paths where !carry.liveFiles.contains(where: { $0.path == p }) && !carry.isFull {
            carry.files.removeAll { $0.path == p }   // 带过又删掉的：重新带一次
            let id = carry.newID()
            carry.files.append(.init(id: id, path: p, screenshot: screenshot))
            insertToken(id)
            added += 1
        }
        guard added > 0 else { if !paths.isEmpty { shake() }; return }
        Log.info("字条：带上 \(added) 个\(screenshot ? "截图" : "附件")（现在 \(carry.carried) 样）")
        contentAdded()
    }

    /// 内置识别的最终结果比切换晚一点到：输入框里还是 old（用户没动过）就换成 new
    func replaceText(_ new: String, ifStill old: String) {
        guard isOpen, new != old, input.textView.string == old, !input.textView.hasMarkedText() else { return }
        input.setText(new, keepTokens: true)
    }

    /// 开始听了：说的话直接显示在字条里（这期间不能打字）
    func setListening(_ on: Bool) {
        guard isOpen, on != model.listening else { return }
        suspended = on
        input.textView.isEditable = !on
        // 在听时点字条不拿键盘焦点：交给输入法听写时，键盘焦点得留在暂存框上，字才上得了屏
        if on { window.panel.allowsKey = false }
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
        input.setText(text, keepTokens: true)
    }

    /// 说完了：换上整句（nil = 这一段不要了，换回说话前打的字），回到打字。
    /// settle：先等这么久再拿回键盘焦点（取消时输入法还在收尾，马上拿回来的话它丢掉的那段字会上屏到字条里）
    func endVoice(text: String?, settle: TimeInterval = 0) {
        guard isOpen else { return }
        input.setText(text ?? typedBeforeVoice, keepTokens: true)
        guard settle > 0, model.listening else { setListening(false); return }
        withAnimation(ComposerAnim.state) { model.listening = false }
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self, self.generation == g, self.window.onScreen, !self.model.listening else { return }
            self.suspended = false
            self.input.textView.isEditable = true
            self.focus()
        }
    }

    /// 发出去的那句没办成（改写失败…）：留着，下次打开按 ↑ 拿回来
    func keep(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        kept = ComposerCarry.Kept(text: text, at: Date())
    }

    /// 这一点（CG）是不是落在字条或它的列表上（画布其余的地方是透明的，不算）
    func contains(_ p: CGPoint) -> Bool { window.contains(p) }

    /// 收起（animated：淡出）。keep：草稿留着可以拿回来
    func close(keep: Bool = false, animated: Bool = true) {
        guard window.onScreen else { return }
        if keep { keepDraft() }
        generation += 1
        let g = generation
        parkWork?.cancel(); parkWork = nil
        routing.cancelScheduled()
        input.textView.isEditable = false   // 淡出这一下还是 key：再按的键不收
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
    var frame: CGRect? { window.frame }

    /// 字条不动的那条边上 44pt 高的一条（CG）：发出后处理中的胶囊接在这里
    var capsuleFrame: CGRect? { window.capsuleFrame }

    /// 快捷键再按一次：回到字条接着写（停着的拿回键盘焦点）
    func activate() {
        guard isOpen, !model.listening else { return }
        focus()
    }

    /// 正在这张字条上写（键盘在它这儿，没停着）
    var isActive: Bool { isOpen && !model.parked && (window.panel.isKeyWindow || debugNoKey) }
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
        window.show()
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            guard let self, self.generation == g, self.window.onScreen else { return }
            withAnimation(ComposerAnim.appear) { self.model.shown = true }
        }
    }

    private func finishClose() {
        picker?.end()
        picker = nil
        window.hide()
        suspended = false
        input.textView.isEditable = true
        withTransaction(ComposerWindow.still) {
            model.shown = false
            model.leaving = false
            model.parked = false
            model.listening = false
            model.menu = nil
            model.chips = []
        }
        carry.scenes = []
        carry.files = []
        carry.flying = []
        input.setText("")
    }

    /// 键盘焦点给输入框（不激活本应用）。没拿到就再试一次；还是拿不到就停着，点一下再写
    private func focus() {
        guard window.onScreen, !model.leaving, !model.listening, !debugNoKey else { return }
        window.panel.allowsKey = true
        window.panel.makeKey()
        window.panel.makeFirstResponder(input.textView)
        let g = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.generation == g, self.window.onScreen, !self.suspended, !self.window.panel.isKeyWindow else { return }
            Log.diag("字条：没拿到键盘焦点，再试一次")
            self.window.panel.makeKey()
            self.window.panel.makeFirstResponder(self.input.textView)
        }
    }

    /// 点了字条上的按钮之后：输入框接着拿键盘焦点
    private func refocus() {
        if window.panel.isKeyWindow { window.panel.makeFirstResponder(input.textView) } else { focus() }
    }

    private func keyChanged(_ key: Bool) {
        guard window.onScreen, !model.leaving else { return }
        parkWork?.cancel(); parkWork = nil
        if key {
            if model.parked { withAnimation(ComposerAnim.state) { model.parked = false } }
            window.panel.makeFirstResponder(input.textView)
            return
        }
        guard !suspended else { return }
        // 点了别处。稍等一下：自己切换时也会短暂失去 key
        let g = generation
        let settle = DispatchWorkItem { [weak self] in
            guard let self, self.generation == g, self.window.onScreen, !self.suspended, !self.window.panel.isKeyWindow else { return }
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

    /// 有字，或者自己加了东西
    /// 收起后留着、按 ↑ 还能拿回来的那份没发的话还在不在
    var holdsDraft: Bool { kept.map { ComposerDraftRule.alive(keptAt: $0.at) } ?? false }

    private var worthKeeping: Bool { ComposerDraftRule.worthKeeping(text: input.textView.string, added: carry.addedCount) }

    /// 空着点了别处：直接收起（一口气淡出，不先变暗再等）。鼠标还按着时先不收：可能正在长按别处、要把那里也带上，
    /// 等松手再看（那时带上了东西、或者字条拿回了键盘，就留着）
    private func leaveIfStillEmpty(_ g: Int) {
        guard generation == g, window.onScreen, !model.leaving, !window.panel.isKeyWindow, !suspended, !worthKeeping, picker == nil else { return }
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
            guard let self, self.generation == g, self.window.onScreen, self.model.parked, !self.suspended else { return }
            Log.info("字条：停了 \(Int(ComposerDraftRule.parkFor / 60)) 分钟没回来，收起（草稿留着）")
            self.close(keep: true)
        }
        parkWork = expire
        DispatchQueue.main.asyncAfter(deadline: .now() + ComposerDraftRule.parkFor, execute: expire)
    }

    private func keepDraft() {
        guard worthKeeping else { return }
        kept = carry.kept(text: input.textView.string, rich: input.textView.attributedString().copy() as? NSAttributedString, at: Date())
    }

    /// ↑：把刚才没发的拿回来（字换上，带的东西接在后面）
    private func restoreKept() -> Bool {
        guard let k = kept, ComposerDraftRule.alive(keptAt: k.at), input.textView.string.isEmpty else { return false }
        kept = nil
        // 东西先放回来（编号不变，句子里的小标签认的是编号），再换上那段带着小标签的字；放不下、文件已经没了的，
        // 它的小标签在换字时自己去掉（syncTokens）
        carry.restore(k) { FileManager.default.fileExists(atPath: $0) }
        if let rich = k.rich { input.setRich(rich) } else { input.setText(k.text) }
        model.placeholder = placeholder
        rebuildChips(animated: true)
        Log.info("字条：拿回刚才没发的（\(k.text.count) 字，\(k.scenes.count + k.files.count) 样东西）")
        return true
    }

    // MARK: - 发出、取消

    private func trySubmit(waited: Int = 0) {
        guard isOpen, !model.listening else { return }
        let wordless = input.bareText.isEmpty
        switch ComposerReadiness.check(wordless: wordless, carry: carry, waited: waited) {
        case .nothing: return
        case .wait:
            let g = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + ComposerReadiness.waitStep) { [weak self] in
                guard let self, self.generation == g else { return }
                self.trySubmit(waited: waited + 1)
            }
            return
        case .send: break
        }
        refreshRoute()
        let text = wordless ? ComposerChips.defaultQuestion(count: carry.liveFiles.count) : input.plainText().trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = Draft(text: text, destination: routing.destination, field: field, scenes: carry.liveScenes.compactMap(\.payload),
                          files: carry.liveFiles.map(\.path), anchor: request.point, owner: request.owner)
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

    private func scheduleRoute() { routing.schedule { [weak self] in self?.refreshRoute() } }

    /// 重新问一次有哪些对话、自动会去哪；选的去向不在了就退回自动
    private func refreshRoute() {
        routing.cancelScheduled()
        guard window.onScreen else { return }
        let token = routing.update(route?(input.plainText(), carry.liveScenes.first?.payload, field, carry.addedCount > 0) ?? Route(), hasField: field != nil)
        if token != model.token { withAnimation(ComposerAnim.state) { model.token = token } }
        if case .destinations = model.menu?.kind {
            model.menu?.rows = destinationRows
            model.menu?.footer = routing.footer
        }
    }

    private var destinationRows: [ComposerMenu.Row] { routing.rows(field: field != nil ? request.field?.app : nil) }

    /// 在字条里按了 ⌘N / ⌘1、⌘2…：直接选去向（新对话 / 右上角那一排从左往右数第几个对话）。那个位置上没有对话：字条晃一下。
    /// 返回 false = 不是这几个键
    private func pickShortcut(_ key: String) -> Bool {
        guard ComposerDestinations.isShortcut(key) else { return false }
        guard isOpen, picker == nil else { return true }
        refreshRoute()
        guard let d = routing.shortcut(key, hasField: field != nil) else {
            shake()
            return true
        }
        routing.choose(d)
        Log.info("字条：去向（⌘\(key.uppercased())）→ \(d)")
        refreshRoute()
        return true
    }

    private func toggleMenu(_ kind: ComposerMenu.Kind) {
        guard isOpen, !model.listening else { return }
        if model.menu?.kind == kind { closeMenu(); return }
        if model.menu == nil { window.reflow() }   // 列表要出来了：先看往哪边放得下
        switch kind {
        case .destinations:
            refreshRoute()
            let rows = destinationRows
            let sel = rows.firstIndex { $0.checked } ?? 0
            withAnimation(ComposerAnim.state) {
                model.menu = ComposerMenu(kind: .destinations, rows: rows, selected: sel, footer: routing.footer)
            }
        case .add:
            withAnimation(ComposerAnim.state) {
                model.menu = ComposerMenu(kind: .add, rows: Self.addRows(full: carry.isFull),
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
            routing.choose(d)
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
        guard !carry.isFull else { shake(); return }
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
        let chips = carry.chips
        guard chips != model.chips else { return }
        if animated { withAnimation(ComposerAnim.state) { model.chips = chips } }
        else { withTransaction(ComposerWindow.still) { model.chips = chips } }
    }

    /// 带满了没有（还在飞、还在看的也算）：满了「指一处」那个按钮变淡
    private func syncFull() {
        let full = carry.isFull
        if full != model.full { model.full = full }
    }

    /// 这一样的预览（ComposerCarry.preview）
    private func preview(of id: Int) -> ComposerPreview? {
        carry.preview(of: id) { path in (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int }
    }

    /// 鼠标要在标签上停这么久才出预览（划过去不算）；挪开这么久才收（从一个标签挪到旁边一个是一次换过去）
    private static let hoverDelay: TimeInterval = 0.35
    private static let hoverLeave: TimeInterval = 0.15

    /// 字条旁边出这一样的预览（借列表的位置）。pinned：点出来的，鼠标挪开也留着
    private func showInfo(_ id: Int, pinned: Bool) {
        guard let p = preview(of: id) else { return }
        hoverWork?.cancel(); hoverWork = nil
        if model.menu == nil { window.reflow() }   // 预览要出来了：先看往哪边放得下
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
        guard isOpen, picker == nil, !model.listening, !window.isDragging else { return }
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
        guard let i = carry.scenes.firstIndex(where: { $0.id == id && !$0.inline }) else { return }
        let s = carry.scenes.remove(at: i)
        if s.isField { request.field = nil; model.placeholder = placeholder }
        rebuildChips(animated: true)
        refreshRoute()
        refocus()
    }

    private func insertToken(_ id: Int) {
        if input.insertToken(id) { syncFull() }
    }

    /// 输入框里的小标签变了：被删掉的那一样就不算带着了
    private func tokensChanged(_ now: Set<Int>) {
        guard now != carry.inText else { return }
        let gone = carry.inText.subtracting(now)
        carry.inText = now
        if case .info(let id) = model.menu?.kind, gone.contains(id) { closeMenu() }
        syncFull()
        scheduleRoute()
    }

    /// ⌘V：剪贴板里是文件（访达里复制的）或图片（截图、网页上复制的图）→ 带上；是文字就返回 false，照常粘贴
    private func pasteAttachments() -> Bool {
        guard let paths = ComposerClipboard.attachments() else { return false }
        addFiles(paths)
        return true
    }

    /// 截一块屏幕：字条先让开，用系统的十字框选（空格切换成选窗口，Esc 取消），截完加成一个标签、回到打字
    private func captureScreen() {
        guard isOpen, !suspended, !model.listening else { return }
        if picker != nil { endPick() }   // 正等着指一处时改成截屏：先不指了
        guard !carry.isFull else { shake(); return }
        let g = generation
        suspended = true
        window.panel.orderOut(nil)
        let started = ComposerShot.run { [weak self] file, region in
            guard let self, self.generation == g, self.window.onScreen else { return }
            self.suspended = false
            self.window.panel.orderFrontRegardless()
            SpaceGuard.ensureVisible(self.window.panel, "字条")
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
            window.panel.orderFrontRegardless()
            focus()
        }
    }

    // MARK: - 说话

    private func micTapped() {
        guard isOpen else { return }
        if model.listening { stopVoice?(); return }
        typedBeforeVoice = input.textView.string
        closeMenu()
        guard startVoice?(typedBeforeVoice) ?? false else { shake(); return }
    }

    // MARK: - 按键

    /// 输入框里的编辑命令
    private func command(_ sel: Selector) -> Bool {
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
            guard input.textView.string.isEmpty, !input.textView.hasMarkedText(), let last = model.chips.last else { return false }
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
        return NSApp.sendAction(action, to: input.textView, from: window.panel)
    }

    // MARK: - 调试：不抢键盘焦点地走一遍（ComposerDemo selftest）

    /// true：打开时不拿键盘焦点（自测时不打断正在别处打字的人）；按键用 debugType / debugCommand 直接送给输入框
    var debugNoKey = false

    func debugType(_ s: String) {
        input.textView.insertText(s, replacementRange: input.textView.selectedRange())
    }

    /// 送一个编辑命令（insertNewline: / insertTab: / moveDown: / cancelOperation: / deleteBackward: …），和真按键走同一处
    @discardableResult
    func debugCommand(_ sel: Selector) -> Bool {
        let handled = command(sel)
        if !handled { input.textView.doCommand(by: sel) }
        return handled
    }

    /// 自测：像是点了一下第 index 个标签
    func debugChipInfo(_ index: Int) { if model.chips.indices.contains(index) { toggleChipInfo(model.chips[index].id) } }
    var debugInfoText: String? { if case .info = model.menu?.kind { return model.menu?.preview?.plain } else { return nil } }
    var debugInfo: ComposerPreview? { if case .info = model.menu?.kind { return model.menu?.preview } else { return nil } }
    /// 自测：鼠标停在第 index 个标签 / 句子里第 index 个小标签上（nil = 挪开了）；停够了、挪开够了的那一下直接办
    func debugHoverChip(_ index: Int?) { hoverChip(index.flatMap { model.chips[safe: $0]?.id }); debugFinishHover() }
    func debugHoverToken(_ index: Int?) { hoverChip(index.flatMap { input.tokens()[safe: $0]?.id }); debugFinishHover() }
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
    var debugCanvas: CGRect { window.canvasRect }
    /// 自测：系统把这个窗口算在哪块屏幕上
    var debugScreen: NSScreen? { window.panel.screen }
    /// 自测：把列表能用的高度压小（像字条贴着屏幕边那样）
    var debugMenuSpace: CGFloat {
        get { model.menuSpace }
        set { model.menuSpace = newValue }
    }

    var debugText: String { input.textView.string }
    /// 自测：句子里的小标签（按先后）上写的什么；整句写成纯文字（小标签换成〔…〕）；像是点了第 index 个小标签
    var debugTokens: [String] { input.tokens().map(\.cell.label) }
    var debugPlain: String { input.plainText() }
    func debugTokenInfo(_ index: Int) { if let t = input.tokens()[safe: index] { toggleChipInfo(t.id) } }
    /// 自测：光标挪到第 location 个字符前面
    func debugCaret(_ location: Int) { input.textView.setSelectedRange(NSRange(location: min(max(location, 0), (input.textView.string as NSString).length), length: 0)) }
    func debugUndo() { input.textView.undoManager?.undo() }
    var debugMenuOpen: Bool { model.menu != nil }
    var debugParked: Bool { model.parked }
    var debugChips: [String] { model.chips.map(\.title) }
    var debugToken: ComposerToken { model.token }
    static func debugFlightFrames(to dir: URL, rect: Bool) { ComposerSnapshots.flightFrames(to: dir, rect: rect) }

    /// 把面板现在的样子画成 PNG
    func debugCapture(to file: URL) {
        guard let v = window.panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    /// 离屏渲染字条的各个状态（不开窗口）：composer-dark.png / composer-light.png
    static func snapshot(to dir: URL) { ComposerSnapshots.states(to: dir) }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
