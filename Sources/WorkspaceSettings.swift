// WorkspaceSettings.swift — 只有手势相关设置带实时演示。复杂选项在独立表单里使用原有绑定。
import SwiftUI
import AppKit
import Speech
import AVFoundation

private typealias Palette = DS.Workspace
private let preferenceIconWidth: CGFloat = 19
private let preferenceGap: CGFloat = 14
private let preferenceTextInset = preferenceIconWidth + preferenceGap

private struct SettingsLayout<Content: View>: View {
    @ObservedObject var m: SettingsModel
    var page: SettingsPage
    var preview: PracticeScene?
    let controls: Content
    init(_ page: SettingsPage, m: SettingsModel, preview: PracticeScene? = nil, @ViewBuilder controls: () -> Content) {
        self.page = page
        self.m = m
        self.preview = preview
        self.controls = controls()
    }
    var body: some View {
        GeometryReader { proxy in
            let edge = Palette.inset(proxy.size.width)
            let gap: CGFloat = proxy.size.width >= 800 ? 37 : 22
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 16) {
                    WorkspaceHeading(page.title)
                    if page == .typing {
                        preferenceSwitch("启用语音输入", $m.voiceTyping)
                    }
                }
                .frame(height: 36)
                .padding(.bottom, Palette.headerGap)
                // 让滚动指示器落在两栏之间，保持滑块和开关原有的可用宽度。
                HStack(alignment: .top, spacing: gap - 12) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            controls
                        }
                        .font(Palette.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 12)
                        .padding(.bottom, page == .typing ? 16 : 26)
                    }
                    .scrollClipDisabled()
                    .frame(maxWidth: .infinity)
                    .clipped()
                    if let preview {
                        ScrollView {
                            GestureDemoCard(m: m, shown: m.shown, scene: preview, device: $m.device,
                                            typingSettings: page == .typing,
                                            chooseAI: page == .ai ? { m.guideScene = $0 } : nil)
                        }
                        .frame(width: 389)
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, edge)
            .padding(.top, Palette.top)
        }
    }
}

private var preferenceRule: some View { Rectangle().fill(Palette.line).frame(height: 1) }
private func preferenceSwitch(_ label: String, _ binding: Binding<Bool>) -> some View {
    Toggle(label, isOn: binding).toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
        .accessibilityLabel(label)
}

private struct PreferenceSegments<Value: Hashable>: View {
    let name: String
    let choices: [Value]
    @Binding var selection: Value
    var title: (Value) -> String
    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { value in
                let active = selection == value
                Button { selection = value } label: {
                    Text(title(value)).font(Palette.control)
                        .foregroundStyle(active ? Palette.accent : Palette.ink)
                        .padding(.horizontal, 13).frame(height: 32)
                        .background(active ? Palette.panel : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle(enabled: !active))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(4)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line).allowsHitTesting(false))
        .accessibilityElement(children: .contain).accessibilityLabel(name)
    }
}

struct HoldDurationSlider: View {
    @Binding var value: Double
    @Environment(\.colorSchemeContrast) private var contrast
    private static let range = 0.30...1.0
    private static let step = 0.05
    static func snap(_ v: Double) -> Double {
        let clamped = min(max(v, range.lowerBound), range.upperBound)
        return (clamped * 20).rounded() / 20
    }

    var body: some View {
        GeometryReader { g in
            let width = max(1, g.size.width - 20)
            let offset = width * (Self.snap(value) - Self.range.lowerBound) / (Self.range.upperBound - Self.range.lowerBound)
            ZStack(alignment: .leading) {
                Capsule().fill(DS.Color.dynamic(light: 0xDCDDE0, dark: 0x4C4E55)).frame(height: 5)
                    .overlay(alignment: .leading) {
                        Capsule().fill(contrast == .increased ? Palette.accent : DS.Color.dynamic(light: 0xE9A13D, dark: 0xF2B45E))
                            .frame(width: offset + 10)
                    }
                Circle().fill(.white)
                    .overlay(Circle().strokeBorder(contrast == .increased ? .black : .black.opacity(0.20), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    .frame(width: 20, height: 20).offset(x: offset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(TrackInput(value: $value).frame(width: g.size.width, height: g.size.height))
        }
        .frame(height: 36)
        .accessibilityRepresentation {
            Slider(value: $value, in: Self.range, step: Self.step) { Text("长按时长") }
                .accessibilityValue(String(format: "%.2f 秒", value))
        }
    }

    /// 让 AppKit 捕获轨道上的按下至松开，不与纵向滚动容器争夺 SwiftUI 拖动手势。
    private struct TrackInput: NSViewRepresentable {
        @Binding var value: Double
        func makeNSView(context: Context) -> Track { Track() }
        func updateNSView(_ view: Track, context: Context) { view.value = $value }

        final class Track: NSView {
            var value: Binding<Double>?
            override var acceptsFirstResponder: Bool { true }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 0, dy: 5) }
            override func drawFocusRingMask() {
                NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 9, yRadius: 9).fill()
            }
            override func mouseDown(with event: NSEvent) {
                window?.makeFirstResponder(self)
                adjust(event)
            }
            override func mouseDragged(with event: NSEvent) { adjust(event) }
            override func mouseUp(with event: NSEvent) { adjust(event) }
            private func adjust(_ event: NSEvent) {
                let x = convert(event.locationInWindow, from: nil).x
                let fraction = (x - 10) / max(1, bounds.width - 20)
                set(range.lowerBound + fraction * (range.upperBound - range.lowerBound))
            }
            override func keyDown(with event: NSEvent) {
                guard let current = value?.wrappedValue else { return super.keyDown(with: event) }
                switch event.keyCode {
                case 123, 125: set(current - step)
                case 124, 126: set(current + step)
                case 115: set(range.lowerBound)
                case 119: set(range.upperBound)
                default: super.keyDown(with: event)
                }
            }
            private func set(_ proposed: Double) {
                let next = snap(proposed)
                if next != value?.wrappedValue { value?.wrappedValue = next }
            }
        }
    }
}

private struct PreferenceRow<Trailing: View>: View {
    var symbol: String
    var title: String
    var subtitle: String?
    var height: CGFloat
    var trailing: Trailing

    init(_ symbol: String, _ title: String, _ subtitle: String? = nil, height: CGFloat = 68,
         @ViewBuilder trailing: () -> Trailing) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.height = height
        self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: preferenceGap) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Palette.accent)
                .frame(width: preferenceIconWidth).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Palette.body.weight(.medium))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(Palette.caption).foregroundStyle(Palette.secondary)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, height < 60 ? 5 : 11)
        .frame(minHeight: height, alignment: .leading)
        .overlay(alignment: .bottom) { preferenceRule }
    }
}

private struct PreferenceLink: View {
    var title: String
    var value: String?
    var action: () -> Void
    init(_ title: String, value: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Palette.body.weight(.medium))
                    if let value {
                        Text(value).font(Palette.caption).foregroundStyle(Palette.secondary).lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Palette.muted)
            }
            .padding(.vertical, 11).frame(minHeight: 46).contentShape(Rectangle())
        }.buttonStyle(WorkspaceHoverStyle())
    }
}

struct TouchPage: View {
    @ObservedObject var m: SettingsModel
    @State private var showMore = false
    var body: some View {
        SettingsLayout(.touch, m: m, preview: m.guideScene) {
            HStack {
                Text("长按时长").font(Palette.section)
                Spacer()
                Text(String(format: "%.2f 秒", m.longPress)).font(Palette.section.monospacedDigit())
                    .foregroundStyle(Palette.accent)
            }.frame(height: 24)
            HoldDurationSlider(value: $m.longPress).padding(.top, 9)
            HStack {
                Text("0.3 秒")
                Spacer()
                Text("1 秒")
            }.font(Palette.caption).foregroundStyle(Palette.muted).padding(.top, 4)
            Text("在哪些位置启用").font(Palette.section).padding(.top, 31).padding(.bottom, 10)
            choice(.window, "macwindow", "窗口标题栏", $m.headerEnabled)
            choice(.desktop, "desktopcomputer", "桌面空白处", $m.desktopEnabled)
            choice(.typing, "keyboard", "输入框", $m.voiceTypingLongPress)
            if let block = GestureDisabled.typingBlock(m, device: m.device) {
                PreferenceLink("设置输入框听写", value: block.reasonText) { m.navigate(.typing) }
                    .padding(.leading, preferenceTextInset)
            }
            preferenceRule.padding(.top, 14)
            DisclosureGroup(isExpanded: $showMore) {
                VStack(alignment: .leading, spacing: 12) {
                    groupToggle("触控板长按", $m.trackpadLongPress)
                    groupToggle("鼠标长按", $m.mouseLongPress)
                    groupToggle("Apple Pencil 长按", $m.pencilLongPress)
                    preferenceRule
                    groupToggle("在所有窗口上识别", $m.fullscreenGestures)
                    Text(GestureDisabled.windowGestureNotice)
                        .font(Palette.caption).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    groupToggle("三指手势", $m.gesturesEnabled)
                        .help("上滑打开调度中心，下滑查看应用窗口，左右滑切换桌面")
                    groupToggle("左右滑方向与触控板一致", $m.swipeInverted).disabled(!m.gesturesEnabled)
                    groupToggle("触摸时隐藏指针", $m.hideCursor)
                    if #available(macOS 26, *) {
                        Text("macOS 26 的随航不提供手指位置，长按请用 Apple Pencil。")
                            .font(Palette.caption).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.top, 14)
            } label: {
                Text("设备、随航与 Apple Pencil").font(Palette.control).foregroundStyle(Palette.secondary)
            }
            .padding(.top, 15)
        }
    }

    private func groupToggle(_ title: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Palette.body.weight(.medium))
            Spacer(minLength: 0)
            preferenceSwitch(title, value)
        }
    }
    private func choice(_ scene: PracticeScene, _ symbol: String, _ title: String, _ binding: Binding<Bool>) -> some View {
        let selected = scene == m.guideScene
        return HStack(spacing: 12) {
            Button { m.guideScene = scene } label: {
                HStack(spacing: 11) {
                    Image(systemName: symbol).font(.system(size: 15)).frame(width: 17)
                        .foregroundStyle(selected ? Palette.accent : Palette.secondary)
                    Text(title).font(Palette.body.weight(.medium))
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(height: 48).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceHoverStyle(enabled: !selected))
            .help("预览" + title + "长按")
            .accessibilityLabel("预览" + title).accessibilityAddTraits(selected ? .isSelected : [])
            preferenceSwitch("在\(title)启用长按", binding).padding(.trailing, 10)
        }
        .background(selected ? DS.Color.dynamic(light: 0xF4F2EF, dark: 0x343437) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }
}

struct TypingPage: View {
    @ObservedObject var m: SettingsModel
    @State private var editing = false
    @State private var showingCommands = false
    private var provider: String {
        if m.provider == "auto" { return "跟随输入法，当前为\(m.currentVoiceProvider)" }
        if m.provider == "custom" { return m.customTrigger?.display ?? "尚未录制快捷键" }
        return ExternalVoice.providers.first { $0.id == m.provider }?.name ?? "内置识别"
    }

    private var missingTapOptions: [String] {
        [m.voiceTyping ? nil : "语音输入", m.voiceTypingBubble ? nil : "显示麦克风按钮",
         m.fullscreenGestures ? nil : "在所有窗口上识别"].compactMap { $0 }
    }

    var body: some View {
        SettingsLayout(.typing, m: m, preview: .typing) {
            VStack(alignment: .leading, spacing: 0) {
                let block = GestureDisabled.typingBlock(m, device: m.device)
                let reason = block == .typing && !m.fullscreenGestures ? "需开启语音输入和全窗口识别" : block?.reasonText
                PreferenceRow("keyboard", "长按输入框听写", reason) {
                    preferenceSwitch("长按输入框听写", $m.voiceTypingLongPress)
                }
                PreferenceRow("mic", "显示麦克风按钮") {
                    preferenceSwitch("显示麦克风按钮", $m.voiceTypingBubble)
                }
            }
            // 仅开关呈现禁用态，恢复条件仍需保持可读。
            .disabled(!m.voiceTyping)
            PreferenceRow("cpu", "优先使用设备端识别", "设备不支持时会联网识别") {
                preferenceSwitch("优先使用设备端识别", $m.preferOnDevice)
                    .help("也用于桌面和窗口指令。设备不支持时会联网识别。")
            }
            PreferenceRow("waveform", "麦克风", m.microphoneNote) { microphoneMenu }
            PreferenceRow("macwindow.on.rectangle", "在所有窗口上识别", GestureDisabled.sidecarEffect) {
                preferenceSwitch("在所有窗口上识别", $m.fullscreenGestures)
                    .accessibilityHint(GestureDisabled.sidecarEffect)
            }
            PreferenceLink("听写引擎与快捷键", value: provider) { editing = true }
                .padding(.leading, preferenceTextInset)
                .disabled(!m.voiceTyping).opacity(m.voiceTyping ? 1 : 0.6)
            preferenceRule
            DisclosureGroup(isExpanded: $showingCommands) {
                VStack(alignment: .leading, spacing: 4) {
                    editingSwitch("识别编辑指令", $m.voiceRouting, available: m.voiceTyping)
                        .help("可说「删掉刚才那句」「换行」或「发送」。")
                    let missing = missingTapOptions
                    editingSwitch("随航双击发送", $m.doubleTapEnter, available: missing.isEmpty)
                    if !missing.isEmpty {
                        Text("需开启" + missing.joined(separator: "、")).font(Palette.caption).foregroundStyle(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // 单项可直接用上方对应的开关，多个条件缺失时才提供批量操作。
                    if missing.count > 1 {
                        HStack(spacing: 6) {
                            if !m.fullscreenGestures {
                                Text(GestureDisabled.sidecarEffect)
                                    .font(Palette.caption).foregroundStyle(Palette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Button("同时开启 \(missing.count) 项") {
                                if !m.voiceTyping { m.voiceTyping = true }
                                if !m.voiceTypingBubble { m.voiceTypingBubble = true }
                                if !m.fullscreenGestures { m.fullscreenGestures = true }
                            }
                            .buttonStyle(.dsSecondary).fixedSize()
                            .accessibilityLabel("同时开启" + missing.joined(separator: "、"))
                            .accessibilityHint(m.fullscreenGestures ? "" : GestureDisabled.sidecarEffect)
                            .accessibilityIdentifier("typing.restoreSidecar")
                        }
                    }
                }
                .padding(.leading, preferenceTextInset)
                .padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(!showingCommands && m.doubleTapEnter && !missingTapOptions.isEmpty
                     ? "编辑与发送 · 随航双击发送暂不可用" : "编辑与发送")
                    .font(Palette.control).foregroundStyle(Palette.secondary)
                    // macOS 的展开箭头与间隔已经占了 12 pt。
                    .padding(.leading, preferenceTextInset - 12)
            }.padding(.top, 16)
        }
        .onAppear { m.refreshTypingProvider(); m.watchMicrophones(true) }
        .onDisappear { m.watchMicrophones(false) }
        .sheet(isPresented: $editing) { VoiceConfiguration(m: m) }
    }

    private var microphoneMenu: some View {
        Menu {
            Picker("麦克风", selection: $m.microphone) {
                Text(m.systemMicrophone.isEmpty ? "跟随系统" : "跟随系统（\(m.systemMicrophone)）").tag("")
                ForEach(m.microphones, id: \.uid) { Text($0.name).tag($0.uid) }
                if m.microphoneMissing { Text(m.microphoneTitle + "（没连接）").tag(m.microphone) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(m.microphoneTitle).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: 190, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("麦克风").accessibilityValue(m.microphoneTitle)
        .accessibilityIdentifier("typing.microphone")
    }

    private func editingSwitch(_ name: String, _ binding: Binding<Bool>, available: Bool) -> some View {
        HStack(spacing: 8) {
            Text(name).font(Palette.body.weight(.medium))
            Spacer(minLength: 0)
            preferenceSwitch(name, binding).disabled(!available)
        }
    }
}

private struct VoiceConfiguration: View {
    @ObservedObject var m: SettingsModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            configurationHeader("听写引擎与快捷键") { dismiss() }
            Form {
                Section {
                    Picker("听写交给", selection: $m.provider) {
                        ForEach(ExternalVoice.providers) { p in Text(p.name).tag(p.id) }
                    }
                    if let note = ExternalVoice.providers.first(where: { $0.id == m.provider })?.note {
                        Text(note).font(Palette.caption).foregroundStyle(Palette.secondary)
                    }
                }
                if m.provider == "custom" {
                    Section {
                        LabeledContent("语音快捷键") {
                            Button(m.recording ? "请按下快捷键，Esc 取消" : (m.customTrigger?.display ?? "录制快捷键")) { m.record() }
                                .buttonStyle(.dsSecondary)
                        }
                        Picker("触发方式", selection: Binding(get: { m.customTrigger?.kind ?? .hold }, set: { k in
                            if var t = m.customTrigger { t.kind = k; m.customTrigger = t }
                        })) {
                            ForEach(VoiceTrigger.Kind.allCases, id: \.self) { k in
                                Text(VoiceTrigger(kind: k, keyCode: 0, flags: 0, display: "").kindTitle).tag(k)
                            }
                        }.disabled(m.customTrigger == nil)
                        Picker("使用前切换到", selection: $m.customSource) {
                            Text("不切换输入法").tag("")
                            ForEach(m.inputSources, id: \.id) { s in Text(s.name).tag(s.id) }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 580, height: m.provider == "custom" ? 385 : 250)
        .onChange(of: m.provider) { _, _ in m.stopRecordingShortcut() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in m.stopRecordingShortcut() }
        .onDisappear { m.stopRecordingShortcut() }
    }
}

private func configurationHeader(_ title: String, close: @escaping () -> Void) -> some View {
    HStack {
        Text(title).font(.system(size: 20, weight: .semibold))
        Spacer()
        Button("完成", action: close).buttonStyle(.dsSecondary).keyboardShortcut(.cancelAction)
    }.padding(.horizontal, 22).frame(height: 62)
}

/// 与 ACPAgentPrefs.modes 的请求顺序一致。切换服务只改变此处的展示，不能覆写原选项。
struct ForegroundPermission {
    let agent: RewriteAgent
    let preference: String

    var choices: [String] {
        switch agent {
        case .pi, .dsh: return []
        case .agy: return ["auto", "ask"]
        case .claude, .codex, .kimi: return ["auto", "ask", "full"]
        }
    }

    var selection: String { choices.contains(preference) ? preference : "auto" }

    var note: String {
        if choices.isEmpty {
            return "\(agent.displayName) 可能直接执行命令和修改文件，无法逐次确认。切回支持的服务会恢复原权限偏好。"
        }
        if agent == .agy && preference == "full" {
            return "此服务没有完全放行，当前请求自动模式。切回原服务仍保留原设置。"
        }
        switch selection {
        case "ask": return agent == .codex ? "请求只读模式，写文件等操作需获准。" : "请求服务在执行命令或改文件前询问。"
        case "full": return "可能直接执行命令或删除文件，请谨慎。"
        default: return "由服务判断哪些操作需要询问。"
        }
    }
}

private struct AgentRuntimeDetails: View {
    let agent: RewriteAgent
    @State private var active: [ACPRuntimeInfo] = []
    @State private var next: ACPRuntimeInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if active.isEmpty && next == nil {
                Text(agent.displayName + " 已就绪").font(Palette.control)
            }
            ForEach(active, id: \.self) { cli in row(cli, running: true) }
            if let next, !active.contains(next) { row(next, running: false) }
        }
        .task {
            let running = await ACPRewriter.runtimes(for: agent)
            guard !Task.isCancelled else { return }
            active = running
            let upcoming = await ACPRewriter.nextRuntime(for: agent)
            guard !Task.isCancelled else { return }
            next = upcoming
        }
    }

    private func row(_ cli: ACPRuntimeInfo, running: Bool) -> some View {
        let source = cli.bundled ? "备用" : "本机"
        let title = agent.direct == nil ? agent.displayName : (cli.path as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(title + " " + (cli.version ?? "版本未知")).font(Palette.control.weight(.medium))
                Text(running ? source + " · 使用中" : source + " · 下次启动")
                    .font(Palette.caption).foregroundStyle(Palette.secondary)
            }
            HStack(spacing: 8) {
                Text(verbatim: cli.path).lineLimit(1).truncationMode(.middle)
                    .font(Palette.caption).textSelection(.enabled).help(cli.path)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cli.path, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain).help("复制程序路径").accessibilityLabel("复制程序路径")
            }
            .foregroundStyle(Palette.secondary)
        }
    }
}

struct AIPage: View {
    @ObservedObject var m: SettingsModel
    @State private var sheet: Section?
    private enum Section: String, Identifiable {
        case agent = "模型与操作权限", cards = "卡片与补充说明"
        var id: Self { self }
    }

    private var gestures: Bool { m.aiTwoFinger || m.aiTapHold }
    private var agents: [RewriteAgent] {
        RewriteAgent.allCases.filter { $0.direct != nil && ($0.rawValue == m.rewriteAgent || (!m.preview && $0.executablePath != nil)) }
    }
    var body: some View {
        SettingsLayout(.ai, m: m, preview: m.guideScene) {
            PreferenceRow("hand.tap", "双指或右键长按", height: 55) {
                preferenceSwitch("双指或右键长按", $m.aiTwoFinger)
            }
            PreferenceRow("cursorarrow.click.2", "点一下再按住", height: 55) {
                preferenceSwitch("点一下再按住", $m.aiTapHold)
            }
            HStack(spacing: 10) {
                Text("唤起后").font(Palette.body.weight(.medium))
                Spacer(minLength: 0)
                PreferenceSegments(name: "唤起后", choices: ["voice", "typing"], selection: $m.aiInputMode) {
                    $0 == "voice" ? "说话" : "打字"
                }
                .help(m.aiInputMode == "typing" ? "回车发出，⇧回车换行，Tab 选发给谁，Esc 取消。点话筒可改用说话。" : "松开发出。点一下胶囊可改用打字。")
            }
            .disabled(!gestures).opacity(gestures ? 1 : 0.55)
            .padding(.top, 23).padding(.bottom, 19)
            preferenceRule
            HStack(spacing: 10) {
                Text("用键盘唤起打字").font(Palette.body.weight(.medium)).fixedSize()
                Spacer(minLength: 0)
                Button(m.recordingComposerHotkey ? "请按键，Esc 取消" : "录一个") { m.recordComposerHotkey() }
                    .buttonStyle(.dsSecondary)
                    .help("录一个自己的键：单独按一下某个修饰键 = 连按两下它；也可以录组合键。")
                Picker("用键盘唤起打字", selection: $m.composerHotkey) {
                    ForEach(ComposerHotkey.presets, id: \.id) { p in Text(p.title).tag(p.id) }
                    if let c = m.composerHotkeyCustom {
                        Text(ComposerHotkeyMonitor.title(ComposerHotkey.resolve("custom", custom: (c.keyCode, c.flags),
                                                                               isModifier: { ExternalVoice.modifierFlag(for: $0) != nil }))).tag("custom")
                    }
                    Text("关").tag("off")
                }
                .labelsHidden().frame(maxWidth: 172)
            }
            .help("不用手势，直接打开字条打字：光标在输入框里就对着这个输入框，否则对着前台窗口。")
            .padding(.top, 19).padding(.bottom, 19)
            preferenceRule
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("本机服务").font(Palette.body.weight(.medium)).fixedSize()
                    Spacer(minLength: 0)
                    Picker("本机服务", selection: $m.rewriteAgent) {
                        Text("自动").tag("auto")
                        Text("Claude Code").tag("claude")
                        Text("Codex").tag("codex")
                        ForEach(agents, id: \.self) { a in Text(a.displayName).tag(a.rawValue) }
                    }
                    .labelsHidden().frame(maxWidth: 172)
                }
                if m.agentReady && !m.preview {
                    AgentRuntimeDetails(agent: m.service.agent).id(m.service.agent)
                } else if !m.agentInfo.isEmpty {
                    Group {
                        if let deadline = m.warmDeadline, m.service.phase == .warming {
                            TimelineView(.periodic(from: .now, by: 1)) { time in
                                let seconds = max(0, Int(ceil(deadline.timeIntervalSince(time.date))))
                                let value = String(format: "%02d", seconds)
                                Text("正在启动 \(m.service.agent.displayName)，最多再等 \(value) 秒。\n就绪前 AI 手势不会收音或读取选区。")
                                    .monospacedDigit()
                            }
                        } else {
                            Text(m.agentInfo)
                        }
                    }
                    .font(Palette.caption)
                    .foregroundStyle(m.agentReady ? Palette.secondary : Palette.accent)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if m.service.canPrepare {
                    Button(m.service.phase == .failed ? "重新准备本机服务" : "准备本机服务", action: m.prepareService)
                        .buttonStyle(.dsSecondary)
                        .accessibilityIdentifier("service.prepare")
                } else if m.service.phase == .preparing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Button("取消准备", action: m.cancelServicePreparation)
                            .buttonStyle(.dsSecondary).accessibilityIdentifier("service.cancel")
                    }
                } else if case .blocked = m.service.phase {
                    Button("重新检查", action: m.retryService).buttonStyle(.dsSecondary)
                } else if m.service.phase == .startFailed {
                    Button("重新检查", action: m.retryService).buttonStyle(.dsSecondary)
                        .accessibilityIdentifier("service.retry")
                }
            }
            .padding(.vertical, 15)
            preferenceRule
            PreferenceLink(Section.agent.rawValue, value: m.modelSummary(m.modelAgent, fast: false)) { sheet = .agent }
            if m.modelAgent.unattendedMode == nil {
                Text("此服务可能直接执行命令和修改文件，不支持后台 AI 任务和自动整理。")
                    .font(Palette.control).foregroundStyle(Palette.accent)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
            }
            preferenceRule
            PreferenceLink(Section.cards.rawValue) { sheet = .cards }
            Button { m.navigate(.permissions) } label: {
                HStack(spacing: 6) {
                    Text("查看可选权限")
                    Image(systemName: "arrow.right")
                }.font(Palette.control).foregroundStyle(Palette.accent).frame(height: 34)
            }.buttonStyle(.plain).padding(.top, 6)
        }
        .sheet(item: $sheet) { section in
            VStack(spacing: 0) {
                configurationHeader(section.rawValue) { sheet = nil }
                Form {
                    if section == .agent { agentPreferences }
                    else { cardPreferences }
                }
                .formStyle(.grouped)
            }
            .frame(width: 632, height: 490)
        }
        .onAppear {
            guard !m.preview else { return }
            m.refreshAgent()
            m.refreshCatalogs()
            if ACPRewriter.allowsAutomaticInstall { ACPRewriter.shared.learnDirectOptions(maxAge: 30 * 60) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !m.preview else { return }
            _ = AIAgentSelector.detect(force: true)
            m.refreshAgent()
        }
    }

    @ViewBuilder private var agentPreferences: some View {
        let foreground = ForegroundPermission(agent: m.modelAgent, preference: m.agentPermission)
        SwiftUI.Section(m.modelAgent.displayName) {
            if m.modelAgent.direct != nil && (m.catalogs[m.modelAgent]?.models.isEmpty ?? true) {
                Text("首次使用此服务后，这里会显示它提供的模型和推理强度。")
                    .foregroundStyle(Palette.secondary)
            }
            ModelPickerRow(m: m, agent: m.modelAgent, fast: true)
            ModelPickerRow(m: m, agent: m.modelAgent, fast: false)
        }
        SwiftUI.Section {
            if foreground.choices.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label("此服务不支持权限确认", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Palette.accent).font(Palette.body.weight(.semibold))
                    Text(foreground.note)
                    Text("后台 AI 任务和自动整理不可用。")
                }
                .font(Palette.control).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker(selection: Binding(get: { foreground.selection }, set: { m.agentPermission = $0 })) {
                    Text("自动").tag("auto")
                    Text(m.modelAgent == .codex ? "受限执行" : "请求确认").tag("ask")
                    if foreground.choices.contains("full") { Text("完全放行").tag("full") }
                } label: {
                    Text("前台对话权限")
                    Text(foreground.note).foregroundStyle(foreground.selection == "full" ? Palette.accent : Palette.secondary)
                }
                Text("新建或接回对话时请求，实际权限以服务为准。后台 AI 任务和整理另行核对。")
                    .font(Palette.control).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent {
                Button("在访达中打开") {
                    AgentMemory.ensureLayout()
                    NSWorkspace.shared.open(AgentMemory.root)
                }.buttonStyle(.dsSecondary)
            } label: {
                Text("工作目录")
                Text("\(AgentMemory.displayRoot) 的 work 存放生成的文件，memory 存放记忆")
            }
        }
    }

    @ViewBuilder private var cardPreferences: some View {
        SwiftUI.Section {
            Picker(selection: $m.cardRailSide) {
                Text("自动").tag("auto")
                Text("左边").tag("left")
                Text("右边").tag("right")
            } label: {
                Text("卡片栏")
                Text("自动放在离手指远的一边")
            }
            Picker(selection: $m.cardFade) {
                Text("5 分钟").tag(5)
                Text("10 分钟").tag(10)
                Text("20 分钟").tag(20)
                Text("30 分钟").tag(30)
                Text("1 小时").tag(60)
                Text("从不").tag(0)
            } label: {
                Text("闲置后变淡")
                Text("未读的卡片不变淡")
            }
            Picker(selection: $m.cardArchive) {
                Text("30 分钟").tag(30)
                Text("1 小时").tag(60)
                Text("2 小时").tag(120)
                Text("从不").tag(0)
            } label: {
                Text("闲置后归档")
                Text("待确认或已钉住的卡片不会归档")
            }
        }
        SwiftUI.Section {
            TextField("补充说明", text: $m.agentNotes, prompt: Text("例如回答时附上出处，整理文件前列清单给我确认"), axis: .vertical)
                .lineLimit(3...10).labelsHidden()
        } header: {
            Text("给 AI 的补充说明")
        } footer: {
            Text("自动保存，从下次提问起生效。")
        }
    }
}

struct GeneralPage: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var dream = MemoryDream.shared
    @ObservedObject var updater = AppUpdater.shared
    @ObservedObject var projects: DailyAgentsModel
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"

    var body: some View {
        GeometryReader { geometry in
            general(height: geometry.size.height)
        }
        .onAppear { m.refreshLoginItem() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            m.refreshLoginItem()
        }
    }

    private func general(height: CGFloat) -> some View {
        // 带自动更新的包多一行：行高收一点，底部那一排仍留在窗口里
        let more = updater.available
        let compact = height < (more ? 760 : 650)
        let small = more && height < 650
        let row: CGFloat = small ? 54 : compact ? 63 : 74
        return SettingsLayout(.general, m: m) {
            PreferenceRow("sun.max", "外观", height: row) {
                PreferenceSegments(name: "外观", choices: WorkspaceAppearance.allCases, selection: $m.appearance) {
                    $0.title
                }
            }
            PreferenceRow("bolt", "启用全局手势", "关闭手势不会暂停日报整理和自动任务", height: row) {
                preferenceSwitch("启用全局手势", $m.enabled)
            }
            PreferenceRow("power", "登录 Mac 时启动", m.loginMessage, height: row) {
                if m.loginMessage != nil {
                    Button("打开登录项", action: m.loginItem.openSettings).buttonStyle(.dsSecondary).fixedSize()
                }
                preferenceSwitch("登录 Mac 时启动", $m.launchAtLogin)
            }
            PreferenceRow("speaker.wave.2", "聆听与执行提示音", height: row) {
                preferenceSwitch("聆听与执行提示音", $m.playSounds)
            }
            PreferenceRow("folder", DailyProjectsDisplay.title, DailyProjectsDisplay.summary(enabled: projects.config.enabled), height: small ? 72 : 88) {
                Button("选择项目") { m.navigate(.projects) }.buttonStyle(.dsSecondary).fixedSize()
                preferenceSwitch(DailyProjectsDisplay.switchLabel, Binding(get: { projects.config.enabled }, set: { projects.setEnabled($0) }))
                    .help(projects.config.enabled ? "关闭后，" + DailyProjectsDisplay.off : DailyProjectsDisplay.turnOnHelp)
            }
            PreferenceRow("clock.arrow.circlepath", "保存语音与对话记录",
                          historyHint, height: row) {
                preferenceSwitch("保存语音与对话记录", $m.keepHistory)
                    .help("关闭后，记录页不再新增语音和对话。续聊仍更新原记录，已有日志保留。")
            }
            if updater.available {
                PreferenceRow("arrow.down.circle", "自动更新", updater.note, height: row) {
                    Button(updater.buttonTitle, action: updater.act).buttonStyle(.dsSecondary).fixedSize()
                    preferenceSwitch("自动更新", $updater.automatic)
                }
            }
            HStack(spacing: 12) {
                Text("版本 \(Self.version)").font(Palette.caption).foregroundStyle(Palette.muted)
                Spacer()
                Button { m.showReportSettings = true } label: {
                    HStack(spacing: 4) {
                        Text("整理设置")
                        Image(systemName: "chevron.right").font(.system(size: 11))
                    }
                    .font(Palette.control).foregroundStyle(Palette.accent)
                    .padding(.horizontal, 6).frame(minHeight: 32).contentShape(Rectangle())
                }.buttonStyle(WorkspaceHoverStyle())
                Text("关闭窗口后仍在菜单栏运行").font(Palette.control).foregroundStyle(Palette.secondary)
                Button("退出 TapKite") { NSApp.terminate(nil) }.buttonStyle(.dsSecondary)
            }.padding(.vertical, compact ? 12 : 21)
        }
    }

    private var historyHint: String? {
        let next = !m.preview && dream.manualHistoryPaused
        if m.keepHistory { return next ? "从下一轮整理起保存对话。本轮仍只保存日报。" : nil }
        let note = next ? "重新开启后从下轮整理起保存，续聊仍更新原记录。" : "不保存新语音和新对话，续聊仍更新原记录。"
        return note + "\n任务运行信息、手动报告和记忆依据仍会保留，可能含摘要与路径。"
    }
}

/// 只在首次欢迎时出现。用户能在留在引导的同时看清、缩减或关闭自动整理范围。
struct FirstReportScope: View {
    @ObservedObject var m: SettingsModel
    @ObservedObject var projects: DailyAgentsModel
    @State private var showing = false

    static func summary(automatic: Bool, saving: Bool, config: AgentSessionsConfig) -> String {
        guard saving else { return automatic ? ReportScheduleCopy.paused : "记录保存与自动整理已关闭" }
        guard automatic else { return "自动整理已关闭。手动整理仍使用所选范围。" }
        let sources = AgentSessions.allAgents.filter(config.includes(agent:)).map(AgentSessions.name)
        guard config.enabled, !sources.isEmpty, config.firstOn == nil || !config.projects.isEmpty else {
            return "AI 将按计划整理 TapKite 对话和在跟的事项"
        }
        let names = sources.joined(separator: "、")
        let scope = config.firstOn == nil ? "近 14 天 \(names) 项目的" : "\(names) 所选 \(config.projects.count) 个项目的"
        return "AI 将按计划整理 TapKite 对话和\(scope)会话摘录"
    }
    private var summary: String {
        Self.summary(automatic: m.dreamEnabled, saving: m.keepHistory, config: projects.config)
    }

    var body: some View {
        HStack(spacing: 14) {
            Button { showing = true } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动整理日报和记忆").font(Palette.body.weight(.semibold))
                        Text(summary).font(Palette.caption).foregroundStyle(DS.Lesson.copy)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Text("调整范围").font(Palette.control)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    }.foregroundStyle(DS.Lesson.green)
                }
                .frame(height: 56).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("调整日报和记忆的整理范围")
            .accessibilityValue(summary)
            Toggle("自动整理日报和记忆", isOn: $m.dreamEnabled)
                .toggleStyle(WorkspaceSwitchStyle()).labelsHidden()
                .accessibilityLabel("自动整理日报和记忆")
                .disabled(!m.keepHistory)
        }
        .padding(.horizontal, 15)
        .background(DS.Lesson.soft, in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $showing) {
            ReportSettingsSheet(m: m, onboarding: true)
        }
    }
}

struct WorkspaceProjectsPage: View {
    @ObservedObject var m: SettingsModel
    var body: some View {
        DailyAgentsSettings(model: m.projects, standalone: true)
    }
}

struct PermissionsPage: View {
    @ObservedObject var m: SettingsModel
    @State private var optional = false
    @State private var applications = false
    private var granted: Int { m.automationTargets.filter { m.automation[$0.bundleID] == .granted }.count }
    private var missing: Int {
        (m.screenRecording == .granted ? 0 : 1) + (m.foldersState == .granted ? 0 : 1) + m.automationTargets.count - granted
    }

    var body: some View {
        SettingsLayout(.permissions, m: m) {
            required("mic", "麦克风", "在你按住说话时接收声音", m.micStatus == .authorized,
                     blocked: m.micStatus == .denied || m.micStatus == .restricted, action: PracticePermissions.requestMicrophone)
            required("waveform", "语音识别", "将声音转成文字，Apple 语音识别可能联网", m.speechStatus == .authorized,
                     blocked: m.speechStatus == .denied || m.speechStatus == .restricted, action: PracticePermissions.requestSpeech)
            required("accessibility", "辅助功能", "移动窗口、在其他 App 输入时需要", m.axTrusted,
                     blocked: false, action: PracticePermissions.requestAccessibility)
            DisclosureGroup(isExpanded: $optional) {
                extras
            } label: {
                HStack(spacing: 12) {
                    Text("AI 助手可选权限").font(Palette.section)
                    Spacer()
                    if missing > 0 {
                        Text("还有 \(missing) 项可授权").font(Palette.control).foregroundStyle(Palette.secondary)
                    }
                }.contentShape(Rectangle())
            }
            .padding(.top, 26)
            if !optional {
                Text("让 AI 查看窗口、读取文件夹或控制其它应用时，可分别授权。")
                    .font(Palette.caption).foregroundStyle(Palette.secondary).padding(.top, 13)
            }
        }
        .onAppear { if !m.preview { m.refreshAIPermissions() } }
    }

    private func required(_ icon: String, _ name: String, _ detail: String, _ allowed: Bool,
                          blocked: Bool, action: @escaping () -> Void) -> some View {
        PreferenceRow(icon, name, detail, height: 74) {
            if allowed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18)).foregroundStyle(DS.Lesson.green)
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(name + "已开启")
                    .help(name + "已开启")
            } else {
                Button(blocked ? "打开系统设置" : "授权", action: action)
                    .buttonStyle(.dsSecondary)
                    .accessibilityLabel((blocked ? "打开系统设置以开启" : "授权") + name)
            }
        }
    }

    private var extras: some View {
        VStack(alignment: .leading, spacing: 18) {
            PermissionRow(icon: .symbol("rectangle.dashed.badge.record"), title: "屏幕录制", detail: "让 AI 看到你正在看的窗口",
                          state: m.screenRecording == .granted ? .granted : .notDetermined) { m.requestScreenRecording() }
            PermissionRow(icon: .symbol("folder.fill"), title: "桌面、文稿和下载", detail: "让 AI 读取、整理这些文件夹里的文件",
                          state: m.foldersState) { m.requestFolders() }
            HStack(spacing: 12) {
                TintedIcon(symbol: "app.connected.to.app.below.fill", size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("控制其他应用").font(Palette.body.weight(.medium))
                    Text("读网页、填表格、写邮件草稿，每个应用分别授权。")
                        .font(Palette.caption).foregroundStyle(Palette.secondary)
                }
                Spacer()
                Text("\(granted)/\(m.automationTargets.count)").monospacedDigit().foregroundStyle(Palette.secondary)
                Button(m.requestingAllAutomation ? "正在请求授权…" : "逐个请求授权") { m.requestAllAutomation() }
                    .buttonStyle(.dsSecondary)
                    .disabled(m.requestingAllAutomation || granted == m.automationTargets.count)
            }
            DisclosureGroup("逐个查看", isExpanded: $applications) {
                VStack(spacing: 14) {
                    ForEach(m.automationTargets) { t in
                        PermissionRow(icon: .app(t.bundleID), title: t.name, detail: t.purpose,
                                      state: m.automation[t.bundleID] ?? .unknown) { m.requestAutomation(t) }
                    }
                }.padding(.top, 12)
            }
            Note("屏幕录制开启后如果仍无法截取窗口，重新打开一次 TapKite。")
        }.padding(.top, 20)
    }
}
