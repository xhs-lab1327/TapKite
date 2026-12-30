import SwiftUI
import Speech
import AVFoundation

enum GestureDemoMode { case settings, guide }

private extension PracticeScene {
    var demoName: String {
        switch self {
        case .window: return "移动窗口"
        case .rewrite: return "改写文字"
        case .summary: return "AI 操作 · " + prompt
        default: return name
        }
    }
    var demoTarget: String {
        switch self {
        case .rewrite: return "已有文字的输入框"
        case .summary: return "选区"
        default: return target
        }
    }
    var symbol: String {
        switch self {
        case .window: return "macwindow"
        case .desktop: return "desktopcomputer"
        case .typing: return "keyboard"
        case .rewrite: return "pencil"
        case .summary: return "sparkles"
        }
    }
}

/// 独立时长测试。只读单调时钟、当前目标和按键，不持有音频引擎或 AI 客户端。
final class GesturePreviewPlayer: ObservableObject {
    @Published private(set) var motion = GestureMotion.still
    @Published private(set) var feedback = ""
    private var work: DispatchWorkItem?
    private var automatic = false
    private var generation = 0

    func reset(animated: Bool = true) {
        generation &+= 1
        work?.cancel()
        work = nil
        automatic = false
        feedback = ""
        motion = .hint(animated ? CACurrentMediaTime() : 0)
    }

    func play(automatically: Bool, delay: TimeInterval) {
        reset()
        automatic = automatically
        motion = .demo(CACurrentMediaTime())
        after(5.10+delay) { $0.reset() }
    }

    func interruptAutoPlay() {
        if automatic { reset() }
    }

    private func after(_ delay: TimeInterval, _ action: @escaping (GesturePreviewPlayer) -> Void) {
        let id = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == id else { return }
            action(self)
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline:.now()+delay, execute:item)
    }

    private func show(_ text: String) {
        reset()
        feedback = text
        after(1.5) { $0.reset() }
    }

    func handle(_ event: PracticeHold.Event, button: Bool, layout: GestureLayout, delay: TimeInterval) {
        let confirmed = String(format:"长按 %.2f 秒 · 已触发",delay)
        switch event {
        case .down(let point,let input):
            if case .hold = motion { return }
            let scene = layout.scene
            if !button, let point, !layout.target.contains(point) { return show("请按住\(scene.target)") }
            if !button && scene.ai && input == .primary { return show("请\(layout.device.hold(ai:true))或按住空格键") }
            if !scene.ai && input == .secondary { return show("请用左键或单指按住") }
            reset()
            motion = .hold(CACurrentMediaTime(),button ? layout.marker : point ?? layout.marker)
            after(delay) { $0.feedback = confirmed }
        case .up:
            guard case .hold(let start,_) = motion else { return }
            let remaining = delay - (CACurrentMediaTime()-start)
            if remaining > 0 {
                if button { play(automatically:false,delay:delay) }
                else { show(String(format:"还差 %.2f 秒",ceil(remaining*100)/100)) }
                return
            }
            show(confirmed)
        case .movedAway, .cancel: show("已取消")
        case .inactive: reset(animated:false)
        }
    }
}

enum GestureDisabled: Equatable {
    static let sidecarEffect = "会替代随航的三指撤销和捏合拷贝"
    static let windowGestureNotice = "用于长按输入框和随航手势。" + sidecarEffect + "。"
    case paused, device(PracticeDevice), window, desktop, typing, input, fullscreen, ai

    static func reason(_ m: GestureSettings, scene: PracticeScene, device: PracticeDevice) -> Self? {
        guard m.enabled else { return .paused }
        guard device == .mouse ? m.mouseLongPress : m.trackpadLongPress else { return .device(device) }
        switch scene {
        case .window: return m.headerEnabled ? nil : .window
        case .desktop: return m.desktopEnabled ? nil : .desktop
        case .typing:
            if !m.voiceTyping { return .typing }
            if !m.voiceTypingLongPress { return .input }
            return m.fullscreenGestures ? nil : .fullscreen
        case .summary, .rewrite: return m.aiTwoFinger ? nil : .ai
        }
    }

    /// 偏好和可用性分开。只标出已选择、但语音输入页还需要补齐的条件。
    static func typingBlock(_ m: GestureSettings, device: PracticeDevice) -> Self? {
        guard m.voiceTypingLongPress, let block = reason(m, scene: .typing, device: device),
              block == .typing || block == .fullscreen else { return nil }
        return block
    }

    var reasonText: String {
        switch self {
        case .paused: return "全局手势已暂停"
        case .device(let device): return "\(device.name)长按已关闭"
        case .window: return "标题栏长按已关闭"
        case .desktop: return "桌面长按已关闭"
        case .typing: return "需开启语音输入"
        case .input: return "输入框长按已关闭"
        case .fullscreen: return "需开启「在所有窗口上识别」"
        case .ai: return "双指或右键长按已关闭"
        }
    }

    var action: String {
        switch self {
        case .paused: return "恢复全局手势"
        case .device(let device): return "启用\(device.name)长按"
        case .window: return "启用标题栏长按"
        case .desktop: return "启用桌面长按"
        case .typing: return "开启语音输入"
        case .input: return "启用输入框长按"
        case .fullscreen: return "开启「在所有窗口上识别」"
        case .ai: return "启用双指或右键长按"
        }
    }

    func enable(_ m: GestureSettings) {
        guard !m.preview else { return }
        switch self {
        case .paused: m.enabled = true
        case .device(.mouse): m.mouseLongPress = true
        case .device(.trackpad): m.trackpadLongPress = true
        case .window: m.headerEnabled = true
        case .desktop: m.desktopEnabled = true
        case .typing: m.voiceTyping = true
        case .input: m.voiceTypingLongPress = true
        case .fullscreen: m.fullscreenGestures = true
        case .ai: m.aiTwoFinger = true
        }
    }
}

struct GestureDemoCard: View {
    @ObservedObject var m: GestureSettings
    /// 主窗口打开过几次：再打开时示范从头演
    let shown: Int
    let scene: PracticeScene
    @Binding var device: PracticeDevice
    var mode: GestureDemoMode = .settings
    var typingSettings = false
    var chooseAI: ((PracticeScene) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var player = GesturePreviewPlayer()
    @State private var hovering = false

    private typealias W = DS.Workspace
    private var layout: GestureLayout { GestureLayout(scene:scene,compact:true,device:device,typing:m.way == .type) }
    private var disabled: GestureDisabled? { mode == .guide ? nil : .reason(m,scene:scene,device:device) }
    private var delay: TimeInterval { m.longPress }
    private var description: String {
        if disabled == .fullscreen { return GestureDisabled.sidecarEffect }
        if disabled == .typing && m.voiceTypingLongPress && !m.fullscreenGestures {
            return "还需开启「在所有窗口上识别」，会替代随航的三指撤销和捏合拷贝。"
        }
        return scene.instruction(device,way:m.way)
    }

    /// AI 的两种演示占用卡片标题栏，保持三页的练习目标在同一高度。
    @ViewBuilder private var previewTitle: some View {
        if let chooseAI {
            HStack(spacing: 2) {
                ForEach([PracticeScene.rewrite, .summary], id: \.self) { item in
                    let selected = scene == item
                    Button { chooseAI(item) } label: {
                        Text(item.name).font(W.control)
                            .foregroundStyle(selected ? W.accent : W.ink)
                            .frame(width: 86, height: 32)
                            .background(selected ? W.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("预览" + item.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("选择手势预览")
        } else {
            Text("手势预览").font(W.body.weight(.semibold))
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                previewTitle
                Spacer()
                PracticeDevicePicker(device:$device,compact:true)
            }
            .frame(height:32)
            preview.padding(.top,12)
            HStack {
                Text(typingSettings ? "长按输入框听写" : (scene.ai ? scene.name : scene.demoName))
                    .font(W.body.weight(.semibold))
                Spacer()
                if disabled == nil {
                    Button { player.play(automatically: false, delay: delay) } label: {
                        Label("播放示范", systemImage: "play.fill").font(W.control)
                            .foregroundStyle(W.accent).frame(height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(height: 30).padding(.top, 9)
            Text(description)
                .font(W.caption).foregroundStyle(W.muted)
                .lineLimit(2).minimumScaleFactor(0.94).frame(minHeight:23)
                .padding(.top,6)
            if let disabled {
                let firstStep = disabled == .typing && m.voiceTypingLongPress && !m.fullscreenGestures
                let prefix = typingSettings && (disabled == .typing || disabled == .fullscreen) ? (firstStep ? "先" : "为听写") : ""
                Button(prefix + disabled.action) { disabled.enable(m) }
                    .buttonStyle(.dsSecondary)
                    .frame(maxWidth: .infinity, minHeight: 41, alignment: .leading)
                    .accessibilityHint(disabled == .fullscreen ? GestureDisabled.sidecarEffect : disabled.reasonText)
                    .padding(.top, 17)
            } else {
                tryHold.padding(.top,17)
            }
        }
        .foregroundStyle(W.ink)
        .padding(16)
        .frame(width:389)
        .background(W.panel,in:RoundedRectangle(cornerRadius:18))
        .onHover { entered in
            hovering = entered
            if entered { player.interruptAutoPlay() }
        }
        .onAppear { start() }
        .onDisappear { player.reset(animated:false) }
        .onChange(of:shown) { _,_ in start() }
        .onChange(of:scene) { _,_ in start() }
        .onChange(of:device) { _,_ in start() }
        .onChange(of:m.aiInputMode) { _,_ in start() }   // 换了说话 / 打字：示范从头按新的演
        .onChange(of:reduced) { _,_ in start() }
        .onChange(of:delay) { _,_ in player.reset() }
        .onChange(of:disabled) { _,_ in player.reset() }
        .onReceive(NotificationCenter.default.publisher(for:.workspaceHidden)) { _ in player.reset(animated:false) }
    }

    private func start() {
        if !reduced && disabled == nil && !hovering {
            player.play(automatically:true,delay:delay)
        } else { player.reset() }
    }

    private var preview: some View {
        GestureDemoStage(layout:layout,motion:disabled == nil ? player.motion : .still,
                         delay:delay,feedback:player.feedback,feedbackStyle:.caption)
            .saturation(disabled == nil ? 1 : 0)
            .opacity(disabled == nil ? 1 : 0.55)
            .overlay {
                if disabled == nil {
                    PracticeHold(label:"按住\(scene.target)测试长按时长") {
                        player.handle($0,button:false,layout:layout,delay:delay)
                    }
                }
            }
    }

    private var tryHold: some View {
        Label("按住试试", systemImage: "hand.raised")
            .frame(maxWidth: .infinity, minHeight: 41)
            .overlay {
                PracticeHold(label:"轻点播放示范，按住测试长按时长") {
                    player.handle($0,button:true,layout:layout,delay:delay)
                }
            }
            .font(W.control)
            .background(W.paper,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(W.line,lineWidth:1).allowsHitTesting(false))
            .help("轻点播放示范，按住测试长按时长。")
    }
}

struct GestureGuidePage: View {
    @ObservedObject var m: GestureSettings
    let shown: Int
    @Binding var scene: PracticeScene
    @Binding var device: PracticeDevice
    let adjust: (PracticeScene) -> Void
    let practice: () -> Void
    private typealias W = DS.Workspace

    var body: some View {
        GeometryReader { proxy in
            let inset = W.inset(proxy.size.width)
            let narrow = proxy.size.width < 740 || proxy.size.height < 650
            ScrollView {
                VStack(alignment:.leading,spacing:0) {
                    HStack {
                        WorkspaceHeading("手势指南")
                        Spacer()
                        Button { adjust(scene) } label: {
                            HStack(spacing:9) {
                                Image(systemName:"slider.horizontal.3")
                                Text("调整手势设置")
                                Image(systemName:"chevron.right").font(.system(size:11))
                            }
                            .frame(minHeight:32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).font(W.control).foregroundStyle(W.secondary)
                    }
                    .padding(.bottom,W.headerGap)
                    if !narrow, let repair { repairRow(repair) }
                    HStack(alignment:.top,spacing:proxy.size.width < 810 ? 22 : 37) {
                        choices(compact: narrow)
                        GestureDemoCard(m:m,shown:shown,scene:scene,device:$device,mode:.guide)
                    }
                }
                .padding(.top,W.top)
                .padding(.horizontal,inset)
                .padding(.bottom,18)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(W.paper)
            .foregroundStyle(W.ink)
        }
    }

    private func choices(compact: Bool) -> some View {
        VStack(alignment:.leading,spacing:0) {
            let basic = device == .mouse ? "按住左键" : "单指按住"
            let ai = (device == .mouse ? "按住右键" : "双指按住")+" · AI"
            if compact {
                compactGroup(basic, [.window,.desktop,.typing])
                compactGroup(ai, [.rewrite,.summary]).padding(.top, 23)
            } else {
                group(basic, [.window,.desktop,.typing])
                group(ai, [.rewrite,.summary]).padding(.top,28)
            }
            Button(action:practice) {
                HStack(spacing:8) {
                    Image(systemName:"mic")
                    Text("练习语音操作")
                    Image(systemName:"arrow.right")
                }.frame(minHeight:36).contentShape(Rectangle())
            }
            .buttonStyle(.plain).font(W.section).foregroundStyle(W.accent)
            .padding(.top,26)
            if compact, let repair {
                VStack(alignment: .leading, spacing: 8) {
                    Label(repair.detail, systemImage: repair.icon).font(W.control)
                    Button(repair.title) { if !m.preview { repair.action() } }
                        .buttonStyle(.dsSecondary)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(W.selection, in: RoundedRectangle(cornerRadius: 12))
                .padding(.top, 18)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    /// 880 × 600 时保留右侧预览，左侧将五个目标压成两行。选中任一场景均无需再滚动。
    private func compactGroup(_ title: String, _ items: [PracticeScene]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(W.body.weight(.semibold))
            HStack(spacing: 4) {
                ForEach(items, id: \.self) { item in
                    let selected = scene == item
                    let block = GestureDisabled.reason(m, scene: item, device: device)
                    Button { scene = item } label: {
                        VStack(spacing: 7) {
                            Image(systemName: item.symbol).font(.system(size: 17)).frame(height: 20)
                            Text(item.ai ? item.name : item.demoName).font(W.control)
                        }
                        .foregroundStyle(selected ? W.accent : W.ink)
                        .frame(maxWidth: .infinity, minHeight: 68)
                        .background(selected ? W.selection : W.panel, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.demoName)
                    .accessibilityValue(block?.reasonText ?? item.demoTarget)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(block?.reasonText ?? item.instruction(device,way:m.way))
                }
            }
        }
    }

    private func group(_ name: String,_ items: [PracticeScene]) -> some View {
        VStack(alignment:.leading,spacing:0) {
            Text(name).font(W.body.weight(.semibold)).frame(height:22).padding(.top,3).padding(.bottom,11)
            ForEach(items,id:\.self) { item in
                let selected = item == scene
                let block = GestureDisabled.reason(m,scene:item,device:device)
                Button { scene = item } label: {
                    HStack(spacing:W.rowGap) {
                        Image(systemName:item.symbol).frame(width:W.icon)
                            .foregroundStyle(selected ? W.accent : W.muted)
                        Text(item.demoName).font(W.body.weight(selected ? .semibold : .medium))
                        Spacer(minLength:4)
                        Text(block == nil ? item.demoTarget : "仅演示").font(W.caption).foregroundStyle(W.muted)
                    }
                    .lineLimit(1).minimumScaleFactor(0.9)
                    .padding(.horizontal,W.rowInset)
                    .frame(maxWidth:.infinity,minHeight:56)
                    .background(selected ? W.selection : .clear,in:RoundedRectangle(cornerRadius:9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(block?.reasonText ?? item.instruction(device,way:m.way))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private typealias Repair = (icon:String, detail:String, title:String, action:()->Void)
    private var repair: Repair? {
        if !m.enabled { return ("pause.circle","全局手势已暂停","恢复全局手势",{ m.enabled = true }) }
        if m.micStatus != .authorized { return ("mic","麦克风未开启","开启麦克风",PracticePermissions.requestMicrophone) }
        if m.speechStatus != .authorized { return ("waveform","语音识别未开启","开启语音识别",PracticePermissions.requestSpeech) }
        if !m.axTrusted { return ("hand.raised","在其他 App 里使用需要辅助功能","开启辅助功能",PracticePermissions.requestAccessibility) }
        return nil
    }

    private func repairRow(_ repair: Repair) -> some View {
        HStack(spacing:12) {
            Image(systemName:repair.icon)
            Text(repair.detail).font(W.body.weight(.medium))
            Spacer()
            Button(repair.title) { if !m.preview { repair.action() } }.buttonStyle(.dsSecondary)
        }
        .padding(.horizontal,14)
        .frame(minHeight:52)
        .foregroundStyle(W.accent)
        .background(W.selection,in:RoundedRectangle(cornerRadius:12))
        .padding(.bottom,18)
    }
}
