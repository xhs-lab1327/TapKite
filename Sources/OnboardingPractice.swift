import SwiftUI

/// 总览、指南、重温都进入此练习页。演示与试手感不创建此对象。
struct OnboardingPractice: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var progress: OnboardingProgress
    @Binding var scene: PracticeScene
    @Binding var device: PracticeDevice
    let fit: OnboardingLayout
    let connectAI: () -> Void
    let skip: () -> Void

    @StateObject private var session = PracticeSession()
    @State private var hint = GestureMotion.still
    @State private var service: RewriteAgent?
    private enum Readiness { case unavailable, checking, preparing, failed, startFailed, needsSetup, ready }
    @State private var readiness = Readiness.unavailable
    @State private var checkID = 0
    @State private var cancelHovered = false
    /// 字条上正在打的字（打字这种用法）
    @State private var draft = ""
    @State private var keyTap = ModifierDoubleTap(keyCode: PracticeShortcut.keyCode)
    @State private var keyMonitor: Any?

    private typealias Style = DS.Lesson
    /// 交给 AI 时是说还是打字；打字只用在 AI 的两个场景上
    private var way: PracticeWay { m.way }
    private var typing: Bool { way == .type && scene.ai }
    private var layout: GestureLayout { fit.stage(scene,device,way:way) }
    private var preparationStatus: Readiness? {
        if m.preparingService { return .preparing }
        if m.serviceStarting { return .checking }
        if m.serviceStartFailed { return .startFailed }
        return m.preparationFailed ? .failed : nil
    }
    private var blocked: Bool { !m.enabled || (scene.ai && (preparationStatus != nil || readiness != .ready)) }
    private var sample: String { scene == .rewrite ? "草稿" : "邮件选文" }
    private var title: String {
        if let result = session.phase.result { return result.title }
        if blocked { return scene == .summary ? "AI 提取待办" : scene.name }
        return scene.instruction(device,way:way)
    }

    private var motion: GestureMotion {
        switch session.phase {
        case .holding, .starting, .listening, .awaitingRelease: return .hold(session.startedAt,session.point)
        case .finishing, .typing, .processing: return .still
        case .done: return .result(session.startedAt)
        default: return hint
        }
    }

    private var feedback: String {
        switch session.phase {
        case .holding: return "保持按住"
        case .starting: return "正在开启麦克风…"
        case .listening: return session.transcript.isEmpty ? "请说话，说完松手" : session.transcript
        case .typing: return ""   // 这时舞台上是字条（note）
        case .awaitingRelease: return "已停止收音，松手继续"
        case .finishing: return "正在识别…"
        case .processing: return "\(service?.displayName ?? "AI") 正在\(scene == .rewrite ? "改写草稿" : "提取待办")…"
        case .failed(let reason): return reason
        default: return ""
        }
    }

    /// 反馈画成什么：还没按够是小字提示；在听、在处理、没成是真胶囊的对应样子
    private var feedbackStyle: GestureFeedback {
        switch session.phase {
        case .holding: return .caption
        case .finishing, .processing: return .processing
        case .failed: return .failure
        default: return .listening
        }
    }

    var body: some View {
        VStack(spacing:0) {
            OnboardingHeading(text:title).padding(.top,fit.spacing(30,10))
            tabs.padding(.top,fit.spacing(4,2))
            stage.padding(.top,fit.spacing(17,9))
            actions.frame(width:layout.size.width,height:44).padding(.top,fit.spacing(29,12))
            details.padding(.top,fit.spacing(9,5))
        }
        .frame(maxWidth:.infinity)
        .background(alignment:.top) { OnboardingSpectrum(active:session.phase == .listening).padding(.top,fit.spectrum) }
        .onAppear {
            // 选的是打字：只练 AI 的两个场景（换了场景会由下面的 onChange 重新开始）
            if !way.scenes.contains(scene) { scene = way.scenes[0] } else { reset() }
            watchKeys(true)
        }
        .onDisappear { checkID &+= 1; session.cancel(); watchKeys(false) }
        .onChange(of:m.aiInputMode) { _,_ in
            if !way.scenes.contains(scene) { scene = way.scenes[0] } else { reset() }
        }
        .onChange(of:scene) { _,_ in reset() }
        .onChange(of:device) { _,_ in reset() }
        .onChange(of:m.enabled) { _,_ in reset() }
        .onChange(of:m.rewriteAgent) { _,_ in reset() }
        .onChange(of:preparationStatus) { _,_ in
            if scene.ai { reset() }
        }
        .onChange(of:m.agentReady) { _, ready in
            // 设置页和本页分别异步检查本机组件。较晚到达的相同就绪结果不能打断已经开始的练习。
            if scene.ai && (m.preview || !ready || readiness == .needsSetup || readiness == .unavailable) { reset() }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if scene.ai { checkService() }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)) { _ in
            session.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for:.workspaceHidden)) { _ in session.cancel() }
        .onExitCommand { session.cancel() }
    }

    private var tabs: some View {
        HStack(spacing:6) {
            ForEach(Array(way.scenes.enumerated()),id:\.element) { i,item in
                let done = progress.completed.contains(item)
                let current = item == scene
                Button {
                    session.cancel()
                    if scene != item { scene = item } else { reset() }
                } label: {
                    HStack(spacing:7) {
                        Group {
                            if done { Image(systemName:"checkmark") }
                            else { Text("\(i+1)").monospacedDigit() }
                        }
                        .frame(width:15).font(DS.Workspace.caption)
                        .foregroundStyle(done || current ? Style.action : Style.muted)
                        Text(item.name).font(.system(size:14,weight:current ? .semibold : .medium))
                    }
                    .foregroundStyle(current ? Style.ink : Style.muted)
                    .padding(.horizontal,13).frame(height:32)
                    .background(current ? Style.ink.opacity(0.075) : .clear,in:RoundedRectangle(cornerRadius:8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.name)\(done ? "，已练过" : "")")
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }.frame(height:38)
    }

    private var stage: some View {
        GestureDemoStage(layout:layout,motion:motion,delay:m.longPress,result:session.phase.result,
                         feedback:feedback,feedbackStyle:feedbackStyle,inputLevel:session.phase == .listening ? session.level : nil,
                         covered:blocked,undo:session.undo)
            .shadow(color:.black.opacity(0.12),radius:16,y:10)
            .overlay(alignment:.top) {
                if let service, scene.ai && !blocked && session.phase.result == nil {
                    Label("\(typing ? "回车后将打的字" : "松手后将口令文字")和练习\(sample)发给 \(service.displayName)",systemImage:"arrow.up.right.circle")
                        .font(.system(size:15,weight:.medium))
                        .foregroundStyle(Style.ink)
                        .padding(.horizontal,14).frame(height:26)
                        .background(Style.panel,in:Capsule())
                        .padding(.top,fit.spacing(29,27))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if blocked { repair }
                else if session.phase == .typing {
                    // 字条出来了：键盘给它，按住的那层让开。改写：在上一条消息和草稿之间（不盖住要改的草稿）；提取待办：在邮件下面
                    note.position(x:layout.center.x,
                                  y:scene == .rewrite ? 214 + ((361 - layout.lessonHeight) * 0.18).rounded() : layout.size.height - 42)
                }
                else if session.phase.result == nil {
                    PracticeHold(label:typing ? "打字练习，\(scene.instruction(device,way:way))。按够了会出现输入的字条。"
                                              : "语音练习，\(scene.instruction(device))。按住后录音。", keyboardFocus:true,
                                 receive:handle)
                        .id(scene)
                }
            }
    }

    private var repairCopy: (heading:String, detail:String) {
        let name = service?.displayName ?? "AI"
        guard m.enabled else { return ("全局手势已暂停", "恢复后，TapKite 也会响应其他应用中的长按手势。") }
        guard service.map(ACPRewriter.supportsPractice) == true else {
            return ("\(name) 暂不支持练习", "可在设置中切换到 Codex、Claude Code 或 Pi。")
        }
        switch readiness {
        case .checking: return ("正在检查 \(name)", "可以先试试上方的「语音输入」。")
        case .preparing: return ("正在准备 \(name)", "如需取消，请打开「AI 助手设置」。")
        case .failed: return ("\(name) 准备失败", "请在「AI 助手设置」中重试。")
        case .startFailed: return ("\(name) 启动失败", "请在「AI 助手设置」中重新检查。")
        case .needsSetup: return ("先设置 \(name)", "请在「AI 助手设置」中准备本机服务。")
        default: return ("先连接 \(name)", "在「AI 助手设置」中连接后，即可开始练习。")
        }
    }

    private var repair: some View {
        let copy = repairCopy
        return VStack(spacing:14) {
            Image(systemName:m.enabled ? "sparkles" : "pause.circle")
                .font(.system(size:26)).foregroundStyle(Style.action)
            Text(copy.heading)
                .font(.system(size:21,weight:.semibold))
            Text(copy.detail)
                .font(DS.Workspace.body).foregroundStyle(Style.copy).multilineTextAlignment(.center)
            HStack(spacing:12) {
                Button("跳过练习",action:leave).buttonStyle(OnboardingButton())
                if m.enabled {
                    Button(readiness == .failed || readiness == .startFailed ? "前往设置重试" : "AI 助手设置",action:connectAI)
                        .buttonStyle(OnboardingButton(primary:true))
                } else {
                    Button("恢复全局手势") { if !m.preview { m.enabled = true } }.buttonStyle(OnboardingButton(primary:true))
                }
            }
        }
        .padding(20)
        .frame(width:420).frame(minHeight:232)
        .background(Style.panel,in:RoundedRectangle(cornerRadius:18))
        .shadow(color:.black.opacity(0.2),radius:18,y:10)
    }

    @ViewBuilder private var actions: some View {
        if blocked {
            EmptyView()
        } else if session.phase.result != nil {
            HStack(spacing:18) {
                Button(action:reset) { Label("再练一次",systemImage:"arrow.clockwise") }
                    .buttonStyle(OnboardingButton())
                if let next = progress.next(after:scene,way:way) {
                    Button { session.cancel(); scene = next } label: {
                        HStack(spacing:10) {
                            Text(next.ai ? "练习 \(next.name)" : "练习\(next.name)")
                            Image(systemName:"arrow.right").accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(OnboardingButton(primary:true))
                } else {
                    Button(action:leave) {
                        HStack(spacing:10) { Text("完成"); Image(systemName:"checkmark") }
                    }.buttonStyle(OnboardingButton(primary:true))
                }
            }
            .frame(maxWidth:.infinity)
            .overlay(alignment:.trailing) { if progress.next(after:scene,way:way) != nil { skipButton } }
        } else {
            HStack(spacing:18) {
                if session.phase.active {
                    Button { session.cancel() } label: {
                        HStack(spacing:7) {
                            Text("取消本次")
                            Text("Esc").font(.system(size:12,weight:.medium))
                                .padding(.horizontal,5).frame(height:20)
                                .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Style.edge))
                        }
                    }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PracticeCancelStyle(hovered:cancelHovered))
                    .background(PracticeCancelPointer(hovered:$cancelHovered))
                    .onDisappear { cancelHovered = false }
                } else if case .failed = session.phase {
                    skipButton
                    Button(action:reset) { Label("再练一次",systemImage:"arrow.clockwise") }
                        .buttonStyle(OnboardingButton())
                    if scene.ai {
                        Button("AI 助手设置") { session.cancel(); connectAI() }.buttonStyle(OnboardingButton())
                    }
                } else { skipButton }
            }
        }
    }

    private var skipButton: some View {
        Button("跳过练习",action:leave).buttonStyle(OnboardingButton())
    }

    private var details: some View {
        VStack(spacing:3) {
            if !blocked {
                if session.phase.result == nil && !session.phase.active {
                    Label(typing ? "也可以\(PracticeShortcut.title)，直接出字条" : "也可按住空格键或回车键说话",systemImage:"keyboard")
                } else if session.phase == .typing {
                    Text("打完按回车；Esc 取消")
                } else if !session.transcript.isEmpty && session.phase.result != nil {
                    Text(verbatim:"\(session.typed ? "打了" : "听到")「\(session.transcript)」").lineLimit(1).truncationMode(.middle)
                }
                if scene.ai, let service, session.phase.result == nil {
                    Text("\(service.displayName) 可能按其设置保留练习内容。")
                }
            }
        }
        .frame(maxWidth:742)
        .font(.system(size:14)).foregroundStyle(Style.copy)
    }

    private func checkService() {
        checkID &+= 1
        let current = checkID
        readiness = .unavailable
        guard scene.ai, m.enabled else { service = nil; return }
        if let preparationStatus {
            service = m.modelAgent
            readiness = preparationStatus
            return
        }
        if m.preview {
            service = m.modelAgent
            if m.agentReady && ACPRewriter.supportsPractice(m.modelAgent) { readiness = .ready }
            return
        }
        // 外部客户端登录后返回引导时，及时更新可用性，不等待登录缓存过期。
        if ["auto", "codex", "claude"].contains(m.rewriteAgent) { _ = AIAgentSelector.detect(force:true) }
        let agent = AIAgentSelector.effective
        service = agent
        guard ACPRewriter.supportsPractice(agent), AIAgentSelector.ready(agent) else { return }
        readiness = .checking
        // 练习也独立核对本机组件。检查超时后仍可前往设置重试或跳过，不能被晚到的成功解锁。
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard current == checkID, service == agent, readiness == .checking else { return }
            checkID &+= 1
            readiness = .startFailed
        }
        ACPRewriter.checkPracticeAvailability(agent) { result in
            guard current == checkID, service == agent else { return }
            switch result {
            case .success: readiness = .ready
            case .failure: readiness = .needsSetup
            }
        }
    }

    private func reset() {
        session.cancel()
        draft = ""
        hint = .hint(CACurrentMediaTime())
        checkService()
    }

    /// 练习里的字条：样子照真的那张（左边去向、中间打字），只收这一条练习口令，回车交给练习会话
    private var note: some View {
        PracticeNote(text:$draft,placeholder:"打「\(scene.prompt)」，回车") { session.submit(draft) }
            .onAppear { draft = "" }
    }

    /// 开始一次按住之后的那一段（鼠标 / 触控板按够了，或者连按两下 ⌘ 直接开始）
    private func begin(at point: CGPoint, delay: TimeInterval) {
        session.press(scene,point:point,delay:delay,service:service,typing:typing, canUseAI: { [weak m] in
            guard let m else { return false }
            return !m.serviceStarting && !m.serviceStartFailed && !m.preparingService && !m.preparationFailed
        }) { [weak progress] item in
            progress?.completed.insert(item)
        }
    }

    /// 打字这种用法：在练习窗口里连按两下左 ⌘ = 直接出字条（真的快捷键也是它；这里只听本窗口的按键，不需要任何权限）。
    /// 练习窗口在前面时把全局的那个快捷键拦下来，不让真的字条盖到练习上
    private func watchKeys(_ on: Bool) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        ComposerHotkeyMonitor.shared.intercept = nil
        guard on else { return }
        ComposerHotkeyMonitor.shared.intercept = { NSApp.isActive }
        keyTap = ModifierDoubleTap(keyCode:PracticeShortcut.keyCode)
        let own = PracticeShortcut.flag
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching:[.flagsChanged,.keyDown,.leftMouseDown,.rightMouseDown]) { e in
            guard e.type == .flagsChanged else { keyTap.interrupted(); return e }
            let held = e.modifierFlags.intersection([.command,.option,.shift,.control,.function])
            let fired = keyTap.modifier(e.keyCode,down:held.contains(own),others:!held.subtracting(own).isEmpty,at:e.timestamp)
            if fired, typing, !m.preview, !blocked, !session.phase.active, session.phase.result == nil {
                begin(at:layout.marker,delay:0.01)
            }
            return e
        }
    }

    private func leave() {
        session.cancel()
        progress.endPractice(returnToSource:skip)
    }

    private func handle(_ event: PracticeHold.Event) {
        guard !m.preview else { return }
        switch event {
        case .down(let point,let input):
            guard !blocked, !session.phase.active, session.phase.result == nil else { return }
            if let point, !layout.target.contains(point) { return session.cancel("请按住\(scene.target)") }
            if scene.ai && input == .primary {
                return session.cancel(device == .trackpad ? "请双指按住，或按住空格键" : "请按住鼠标右键")
            }
            if !scene.ai && input == .secondary { return session.cancel("请用左键或单指按住") }
            begin(at:point ?? layout.marker,delay:m.longPress)
        case .up: session.release()
        case .movedAway: session.cancel("已取消。请按住不动")
        case .inactive: session.cancel()
        case .cancel: session.cancel("已取消，可以重新按住")
        }
    }
}

/// 练习和引导里说的「连按两下哪个键」：设置里选的是连按某个修饰键就用它，否则（组合键 / 关了）在练习里用默认的左 ⌘
enum PracticeShortcut {
    static var keyCode: UInt16 {
        if case .doubleTap(let code) = ComposerHotkeyMonitor.configured { return code }
        return ComposerHotkey.leftCommand
    }
    static var title: String { ComposerHotkeyMonitor.title(.doubleTap(keyCode)) }
    static var flag: NSEvent.ModifierFlags {
        switch keyCode {
        case 58, 61: return .option
        case 56, 60: return .shift
        case 59, 62: return .control
        case 63: return .function
        default: return .command
        }
    }
}

/// 练习里的字条：照真的那张画（黑底、左边「自动」、一圈细彩边），只有一行输入
private struct PracticeNote: View {
    @Binding var text: String
    let placeholder: String
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let shape = Capsule()
        HStack(spacing:9) {
            HStack(spacing:4) {
                Image(systemName:"sparkles").font(.system(size:10.5,weight:.semibold))
                Text("自动").font(.system(size:13,weight:.semibold))
            }
            .foregroundStyle(Color.white.opacity(0.74))
            .padding(.horizontal,9).frame(height:28)
            .background(Color.white.opacity(0.07),in:Capsule())
            .accessibilityHidden(true)
            TextField("",text:$text,prompt:Text(placeholder).foregroundStyle(Color.white.opacity(0.5)))
                .textFieldStyle(.plain)
                .font(.system(size:15,weight:.medium))
                .foregroundStyle(Color(red:0.96,green:0.96,blue:0.97))
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("练习字条")
            Button(action:submit) {
                Image(systemName:"arrow.up").font(.system(size:12,weight:.bold))
                    .foregroundStyle(Color.black.opacity(0.86))
                    .frame(width:28,height:28)
                    .background(Color(red:0.96,green:0.96,blue:0.97).opacity(text.isEmpty ? 0.35 : 1),in:Circle())
            }
            .buttonStyle(.plain).disabled(text.isEmpty).accessibilityLabel("发出")
        }
        .padding(.horizontal,8)
        .frame(width:420,height:44)
        .background(Color(white:0.05),in:shape)
        .overlay(shape.strokeBorder(AngularGradient(colors:[0xA85CF5,0x3D87FF,0x3FB0FF,0x8A6CFF,0xF57BD8,0xFF5468,0xFFA24D,0xF57BD8,0xA85CF5].map(DS.Lesson.rgb),
                                                    center:.center,angle:.degrees(-60)),lineWidth:1.2).opacity(0.75))
        .shadow(color:.black.opacity(0.28),radius:12,y:8)
        .environment(\.colorScheme,.dark)
        .onAppear { focused = true }
    }
}

private struct PracticeCancelStyle: ButtonStyle {
    let hovered: Bool
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:9)
        return configuration.label
            .font(.system(size:14,weight:.medium)).foregroundStyle(DS.Lesson.ink)
            .padding(.horizontal,16).frame(height:38)
            .background(DS.Lesson.ink.opacity(configuration.isPressed ? 0.17 : hovered ? 0.10 : 0.045),in:shape)
            .overlay(shape.strokeBorder(DS.Lesson.ink.opacity(hovered ? 0.42 : 0.22),lineWidth:1))
            .contentShape(shape)
    }
}
