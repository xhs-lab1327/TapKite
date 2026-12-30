// ComposerSession.swift — 字条从打开到发出：在哪开、带上哪几处、去向列表、回车发给谁、快捷键再按一次怎么办（面板在 Composer.swift，规矩在 ComposerModel.swift）
import Cocoa

/// 字条要语音和手势那边做的几样
protocol ComposerSessionHost: AnyObject {
    /// 现在能用的 AI 服务；手势、授权、服务有一样没准备好就是 nil
    func readyAIService() -> AIService?
    /// 那一点所在的窗口
    func windowFrame(at p: CGPoint) -> CGRect?
    /// 发出前点哪里把光标放回输入框（不用点就是 nil）
    func returnClickPoint(_ target: VoiceField?, at p: CGPoint?) -> CGPoint?
    /// 上一句还在处理（改写、判断）
    var isProcessing: Bool { get }
    /// 第几段语音（快捷键唤起时看期间有没有开始别的）
    var voiceSession: Int { get }
    /// 正在听的那一段不要了；还在处理的不动它
    func dropListening()
    /// 按着输入框发出的一句：是改写还是提问要问快速模型，处理中的胶囊接在 spot
    func processNote(_ text: String, target: VoiceField, scene: VoiceScene?, carry: AskCarry, rewrite: Bool, anchor: CGPoint, agent: AIService,
                     spot: CGRect?, click: CGPoint?)
}

final class ComposerSession {
    private unowned let host: ComposerSessionHost
    private let desk: AskDesk
    private let composer: Composer
    /// 用到才取：提示浮层一建就会开窗口，别提前
    private let makeHUD: () -> HUDController
    private var hud: HUDController { makeHUD() }

    /// 字条记着的：这次用的 AI 服务；发出前在哪点一下把光标放回长按处的输入框
    struct ComposerOwner {
        let agent: AIService
        let click: CGPoint?
    }

    /// 字条的第一处场景从哪来
    enum ComposerSceneSource {
        /// 现取长按处的
        case probe(CGPoint)
        /// 说话时已经取好了
        case ready(VoiceScene?)
        /// 快捷键唤起，没有手指：取前台窗口和选区
        case front
    }

    /// 正在指一处时，唤起字条的那个修饰键按了一下把它取消了：什么时候。紧跟着的第二下（习惯性地连按了两下）不再进指一处
    private var pickTapCancelledAt: Date?

    init(host: ComposerSessionHost, desk: AskDesk, composer: Composer, hud: @autoclosure @escaping () -> HUDController) {
        self.host = host
        self.desk = desk
        self.composer = composer
        makeHUD = hud
    }

    /// 接上字条面板（话筒那几样是语音的事，由 Coordinator 接）
    func connect() {
        composer.pickKeys = {
            let h = ComposerHotkeyMonitor.configured
            return ComposerPickHint.keys(h, title: ComposerHotkeyMonitor.title(h))
        }
        composer.route = { [weak self] text, scene, field, extra in
            self?.composerRoute(text, scene: scene as? VoiceScene, field: field != nil, extra: extra) ?? Composer.Route()
        }
        composer.submit = { [weak self] d in self?.submitComposer(d) ?? false }
        // 字条上的「指一处」：点的那一点和长按一样取场景
        composer.pickScene = { [weak self] p in self?.addComposerScene(at: p) }
    }

    /// 开一张字条。字条不属于语音会话：松手、之后别的长按和语音都不影响它，发出时才回到 handleAI / ask
    /// pressed：是手指 / 指针长按出来的（放波纹；按着输入框时发出前在长按处点一下把光标放回去）。
    /// 快捷键唤起的不是：光标本来就在输入框里，点一下反而会把它挪走、把选区点没
    func openComposer(target: VoiceField?, at point: CGPoint, agent: AIService, text: String = "", capsule: CGRect? = nil,
                              scene source: ComposerSceneSource, pressed: Bool = true, ripple: Bool = true) {
        guard Settings.shared.enabled else { return }
        let field = target.map { t -> Composer.Field in
            let text = VoiceProbe.text(of: t)
            return Composer.Field(app: t.appName, bundleID: t.bundleID, chars: text?.count ?? 0, text: text, payload: t)
        }
        let owner = ComposerOwner(agent: agent, click: pressed ? host.returnClickPoint(target, at: point) : nil)
        // 按着输入框时不接在胶囊的位置上：那里会盖住输入框
        let id = composer.open(Composer.Request(point: point, capsule: target == nil ? capsule : nil, avoid: target?.frame,
                                                field: field, text: text, owner: owner))
        let center = target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) } ?? point
        hud.flashGlow(at: point, windowFrame: host.windowFrame(at: center), ripple: ripple)
        Log.info("字条：打开（\(target?.summary ?? "无输入框")\(text.isEmpty ? "" : "，已有 \(text.count) 字")）")
        switch source {
        case .ready(let s):
            finishComposerScene(id, s)
        case .probe(let p):
            VoiceProbe.scene(at: p, target: target) { [weak self] s in self?.finishComposerScene(id, s) }
        case .front:
            // 给一个屏幕外的点：手指下什么都没有，只取应用、窗口和选中的文字
            VoiceProbe.scene(at: CGPoint(x: -20000, y: -20000), target: target) { [weak self] s in self?.finishComposerScene(id, s) }
        }
    }

    private func finishComposerScene(_ id: Int, _ s: VoiceScene?) {
        if let s { Log.info("字条 · 场景：\(s.summary)") }
        composer.finishScene(id, facts: s.map({ $0.facts }), bundleID: s?.bundleID, payload: s)
    }

    /// 字条开着时再长按别处：把那里也带上
    func addComposerScene(at point: CGPoint) {
        guard let id = composer.beginScene(from: point) else {
            Log.info("字条：已经带满 \(ComposerChips.max) 样，这一处没带上")
            hud.showResult(.fail("字条已经带满 \(ComposerChips.max) 样了"))
            return
        }
        hud.flashGlow(at: point, windowFrame: host.windowFrame(at: point), ripple: true)
        composer.activate()   // 停着的字条亮回来、拿回键盘：看得见加上了，接着就能写
        Log.info("字条：再带上一处 (\(Int(point.x)),\(Int(point.y)))")
        VoiceProbe.extraScene(at: point) { [weak self] s in self?.finishComposerScene(id, s) }
    }

    /// 字条的去向列表：现在有哪些对话、哪些正在做、自动此刻会去哪
    private func composerRoute(_ text: String, scene: VoiceScene?, field: Bool, extra: Bool) -> Composer.Route {
        let d = desk.destinations(text, scene: scene, field: field, extra: extra)
        return Composer.Route(candidates: d.candidates, starred: d.starred, running: d.running, preview: d.preview, numbered: d.numbered)
    }

    /// 字条回车：发出。返回 false = 这会儿发不了（字条留着）
    func submitComposer(_ d: Composer.Draft) -> Bool {
        guard let agent = host.readyAIService() else {
            Log.info("字条：AI 服务还没准备好，先不发")
            return false
        }
        // 字条是在另一个 AI 服务下写的（期间换了服务，或者自动退到了另一个）：不悄悄发给新的。
        // 说一声、把字条改记成现在的服务，再按一次回车才发
        if let owner = d.owner as? ComposerOwner, owner.agent != agent {
            Log.info("字条：AI 服务换成了 \(agent.displayName)，先不发，等再按一次回车")
            composer.owner = ComposerOwner(agent: agent, click: owner.click)
            hud.showResult(.fail("AI 服务换成了 \(agent.displayName)，再按一次回车发给它"))
            return false
        }
        let target = d.field as? VoiceField
        let scenes = d.scenes.compactMap { $0 as? VoiceScene }
        let scene = scenes.first
        let carry = AskCarry(extras: Array(scenes.dropFirst()), files: d.files)
        Log.info("字条发出：「\(d.text.prefix(60))」· 去向 \(d.destination) · 带了 \(scenes.count) 处、\(d.files.count) 个附件")
        // 不在输入框上、或者自己选了去哪个对话：不用问快速模型，直接交给 Agent。
        // 按着输入框但还带了别的东西（另外指的地方、图、文件）也交给 Agent：改写用的快速模型只看得到输入框里的字，
        // 「照截图改」它改不了；Agent 看得到，改好的做成草稿卡，点「插入到 <App>」放回输入框
        let hasCarry = !carry.extras.isEmpty || !carry.files.isEmpty
        let direct: RouteDecision?
        switch d.destination {
        case .new: direct = AgentRouter.picked(.new, utterance: d.text)
        case .conversation(let id): direct = AgentRouter.picked(.continue(id), utterance: d.text)
        case .auto, .rewrite: direct = target == nil || hasCarry ? desk.decide(d.text, scene: scene) : nil
        }
        if let dec = direct {
            let source = target.flatMap { VoiceProbe.text(of: $0) }
            Log.info("字条：→ Agent（\(agent.displayName)）· \(dec.summary)")
            desk.ask(dec, AgentAsk(question: dec.utterance, context: source, scene: scene, anchor: d.anchor, agent: agent, origin: target,
                              spoken: d.text, carry: carry))
            return true
        }
        guard let target else { return false }
        // 上一句（改写 / 判断）还在处理：这一句先不发，不然会把它顶掉、什么结果都没有
        guard !host.isProcessing else {
            Log.info("字条：上一句还在处理，这一句先不发")
            return false
        }
        // 按着输入框（自动 / 改写）：是改写还是提问要问快速模型。处理中的胶囊接在字条的位置上，之后和说完松手走同一条路
        let spot = composer.capsuleFrame
        composer.close(animated: false)   // 马上让开：下面要在输入框里点一下把光标放回去
        host.processNote(d.text, target: target, scene: scene, carry: carry, rewrite: d.destination == .rewrite, anchor: d.anchor, agent: agent,
                         spot: spot, click: (d.owner as? ComposerOwner)?.click)
        return true
    }

    /// 字条开着时又按了一次唤起的快捷键：停着的 → 回到字条接着写；正在写 → 指一处；正在指 → 不指了
    private func summonAgain() {
        if composer.isPicking {
            Log.info("字条：再按一次快捷键 → 不指了")
            composer.cancelPick()
            return
        }
        if let t = pickTapCancelledAt, Date().timeIntervalSince(t) < 0.6 { pickTapCancelledAt = nil; return }
        guard composer.isActive else { composer.activate(); return }
        Log.info("字条：再按一次快捷键 → 指一处")
        composer.pickFromHotkey()
    }

    /// 唤起字条的那个修饰键干干净净地按了一下（连按两下的第一下也会来）：字条正在指一处 → 不指了
    func composerHotkeyTapped() {
        guard composer.isOpen, composer.isPicking else { return }
        Log.info("字条：按了一下快捷键的那个键 → 不指了")
        pickTapCancelledAt = Date()
        composer.cancelPick()
    }

    /// 快捷键唤起（不用手势）：光标在某个输入框里 → 对着这个输入框（能改写）；否则对着前台窗口。
    /// 字条已经开着 → 停着的回到字条接着写，正在写的进指一处，正在指的不指了（summonAgain）
    func summonComposer() {
        guard Settings.shared.enabled else { return }
        if composer.isOpen { summonAgain(); return }
        guard let agent = host.readyAIService() else { return }
        // 正在听的那一段不要了；还在处理的（改写、判断）不动它，让它办完
        host.dropListening()
        let sid = host.voiceSession
        VoiceProbe.focusedField { [weak self] focus in
            DispatchQueue.main.async {
                guard let self, sid == self.host.voiceSession, !self.composer.isOpen, Settings.shared.enabled else { return }
                // 表格 / 幻灯片的编辑区、本工具自己的输入框不当输入框
                let me = getpid()
                let focus = focus.flatMap { $0.isCanvas || $0.pid == me ? nil : $0 }
                Log.info("字条：快捷键唤起")
                self.openComposer(target: focus, at: Self.summonPoint(focus), agent: agent, scene: .front, pressed: false, ripple: false)
            }
        }
    }

    /// 快捷键唤起时字条出现在哪：小输入框的下沿；大的编辑区里中间偏下；没有输入框就在前台窗口（没有窗口就鼠标所在屏幕）中间偏上
    private static func summonPoint(_ focus: VoiceField?) -> CGPoint {
        if let f = focus?.frame, f.width > 2, f.height > 2 {
            return CGPoint(x: f.midX, y: f.height <= 200 ? f.maxY : f.minY + f.height * 0.55)
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid(),
           let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for d in list where (d[kCGWindowLayer as String] as? Int) == 0 && (d[kCGWindowOwnerPID as String] as? pid_t) == pid {
                guard let bd = d[kCGWindowBounds as String] as? [String: CGFloat], let w = bd["Width"], let h = bd["Height"],
                      w >= 120, h >= 80 else { continue }
                return CGPoint(x: (bd["X"] ?? 0) + w / 2, y: (bd["Y"] ?? 0) + h * 0.3)
            }
        }
        let mouse = ScreenGeometry.toCG(NSEvent.mouseLocation)
        guard let s = ScreenGeometry.screen(containing: mouse) ?? NSScreen.main else { return mouse }
        let vis = ScreenGeometry.visibleFrameCG(s)
        return CGPoint(x: vis.midX, y: vis.minY + vis.height * 0.3)
    }
}
