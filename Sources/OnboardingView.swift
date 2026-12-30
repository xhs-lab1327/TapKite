import Cocoa
import SwiftUI
import AVFoundation
import Speech

struct PracticeDevicePicker: View {
    @Binding var device: PracticeDevice
    var compact = false

    var body: some View {
        Menu {
            ForEach(PracticeDevice.allCases,id:\.self) { option in
                Button { device = option } label: {
                    if device == option { Label(option.name,systemImage:"checkmark") }
                    else { Text(option.name) }
                }
            }
        } label: {
            HStack(spacing:7) {
                Image(systemName:device.symbol).font(.system(size:15))
                Text(device.name)
            }
            .font(.system(size:compact ? 13 : 14,weight:.medium))
            .padding(.horizontal,8)
            .frame(height:32)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .font(.system(size:compact ? 13 : 14,weight:.medium))
        .fixedSize()
        .foregroundStyle(compact ? DS.Workspace.secondary : DS.Lesson.muted)
        .accessibilityLabel(compact ? "演示设备" : "练习设备")
        .accessibilityValue(device.name)
    }
}

struct OnboardingButton: ButtonStyle {
    var primary = false
    var secondary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size:primary ? 15 : 14,weight:primary ? .semibold : .medium))
            .foregroundStyle(primary && enabled ? DS.Lesson.primaryInk : secondary ? DS.Lesson.green : DS.Lesson.copy)
            .padding(.horizontal,primary || secondary ? 19 : 10)
            .frame(height:42)
            .background(!enabled ? DS.Lesson.soft : primary ? DS.Lesson.primary : secondary || configuration.isPressed ? DS.Lesson.soft : .clear,
                        in:RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle())
            .opacity(enabled && configuration.isPressed ? 0.8 : 1)
    }
}

/// 600 至 680 点只收窄留白与桌面画布。控件、标题和练习目标保留原生字号和高度。
struct OnboardingLayout {
    let height: CGFloat

    func spacing(_ standard: CGFloat, _ short: CGFloat) -> CGFloat {
        let fraction = min(1, max(0, (height - 600) / 80))
        return (short + (standard - short) * fraction).rounded()
    }

    var header: CGFloat { spacing(62, 50) }
    var page: CGFloat { max(600, height) - header }
    var spectrum: CGFloat { spacing(185, 145) }

    func stage(_ scene: PracticeScene, _ device: PracticeDevice, way: PracticeWay = .speak) -> GestureLayout {
        GestureLayout(scene:scene, compact:false, device:device, lessonHeight:spacing(361, 338), typing:way == .type)
    }
}

struct OnboardingHeading: View {
    let text: String

    var body: some View {
        let title = Text(text).font(DS.Lesson.heading).tracking(-0.55)
        ViewThatFits(in:.horizontal) {
            title.lineLimit(1).fixedSize().frame(height:39)
            title.lineLimit(2).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)
        }
        .frame(width:742)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 顶栏保留系统窗口控件的位置。引导进度归主窗口，练习私有文本仅留在本页。
struct OnboardingView: View {
    @ObservedObject var m: GestureSettings
    let ai: () -> PracticeService
    @ObservedObject var progress: OnboardingProgress
    @Binding var scene: PracticeScene
    @Binding var device: PracticeDevice
    let finish: () -> Void
    let connectAI: () -> Void
    var openSettings: (() -> Void)? = nil
    /// 仅首次打开时由主窗口传入。单项练习和以后重温引导不重新询问。
    var reportOptions: AnyView? = nil
    var practiceReturnTitle = "返回"

    private typealias Style = DS.Lesson
    private var voiceReady: Bool { m.micStatus == .authorized && m.speechStatus == .authorized }
    /// 能不能开始练习：选了打字的不用麦克风和语音识别
    private var ready: Bool { m.way == .type || voiceReady }
    private var page: OnboardingStep {
        progress.visibleStep(voiceReady: ready)
    }

    var body: some View {
        GeometryReader { geometry in
            let fit = OnboardingLayout(height:geometry.size.height)
            VStack(spacing:0) {
                header(fit)
                ScrollView([.vertical,.horizontal]) {
                    Group {
                        switch page {
                        case .intro:
                            OnboardingIntro(fit:fit, device:device, delay:m.longPress, advance:{
                                progress.step = .way
                            }, reportOptions:reportOptions)
                        case .way:
                            OnboardingWayChoice(m:m, fit:fit, device:device, back:{ progress.step = .intro },
                                                advance:{ progress.step = .permissions })
                        case .permissions:
                            permissions(fit)
                        case .practice:
                            OnboardingPractice(m:m, ai:ai, progress:progress, scene:$scene, device:$device, fit:fit, connectAI:connectAI, skip:finish)
                        case .finish:
                            completion(fit)
                        }
                    }
                    .frame(width:max(780,geometry.size.width))
                    .frame(minHeight:fit.page,alignment:.top)
                    .background {
                        if page == .intro || page == .way || page == .practice {
                            RadialGradient(colors:[Style.glow,.clear],center:.center,startRadius:0,endRadius:490)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .background(Style.paper)
        .foregroundStyle(Style.ink)
        .onChange(of:ready,initial:true) { _,granted in
            // 权限恢复后留在列表，让用户决定是否还要设置可选项。
            let target = progress.visibleStep(voiceReady:granted)
            if target != progress.step { progress.step = target }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if !m.preview { m.refresh() }
        }
    }

    private func header(_ fit: OnboardingLayout) -> some View {
        HStack(spacing:7) {
            Image(nsImage:NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width:32,height:32)
                .accessibilityHidden(true)
            Text("TapKite").font(.system(size:15,weight:.semibold)).tracking(-0.3)
            Spacer()
            if page == .practice {
                // 练完一边可以换到另一边再试
                PracticeWayPicker(way:Binding(get:{ m.way },set:{ if !m.preview { m.way = $0 } }))
            }
            if page == .intro || page == .way || page == .practice {
                PracticeDevicePicker(device:$device)
            }
        }
        .padding(.leading,97).padding(.trailing,25)
        .frame(height:fit.header)
        .overlay(alignment:.bottom) { Rectangle().fill(Style.outline).frame(height:1) }
    }

    private var permissionTitle: String {
        if m.way == .type { return "打字不用开麦克风" }
        switch (m.micStatus == .authorized, m.speechStatus == .authorized) {
        case (false, false): return "允许麦克风和语音识别"
        case (false, true): return "允许使用麦克风"
        case (true, false): return "允许语音识别"
        case (true, true): return "语音权限已就绪"
        }
    }

    private func permissions(_ fit: OnboardingLayout) -> some View {
        VStack(spacing:0) {
            Text(permissionTitle).font(Style.heading).tracking(-0.7)
                .frame(height:40).padding(.bottom,fit.spacing(46,34)).accessibilityAddTraits(.isHeader)
            rule
            let typing = m.way == .type
            accessRow("mic", "麦克风", typing ? "想按住说话时再开" : "按住时听你说话", granted:m.micStatus == .authorized,
                      denied:m.micStatus == .denied, restricted:m.micStatus == .restricted, optional:typing,
                      action:PracticePermissions.requestMicrophone)
            rule
            accessRow("waveform", "语音识别", typing ? "想按住说话时再开" : "把语音转成文字，Apple 可能联网识别", granted:m.speechStatus == .authorized,
                      denied:m.speechStatus == .denied, restricted:m.speechStatus == .restricted, optional:typing,
                      action:PracticePermissions.requestSpeech)
            rule.padding(.top,17)
            accessRow("hand.raised", "辅助功能", typing ? "在其他 App 里按住、用快捷键打开字条时需要" : "在其他 App 中移动窗口或输入文字时需要",
                      granted:m.axTrusted,optional:true,external:true,
                      action:PracticePermissions.requestAccessibility)
            Spacer(minLength:20)
            HStack(spacing:18) {
                Button {
                    if progress.startedInPractice { finish() }
                    else { progress.step = .way }
                } label: {
                    Label(progress.startedInPractice ? practiceReturnTitle : "上一步", systemImage:"chevron.left")
                }
                .buttonStyle(OnboardingButton())
                Button {
                    guard ready else { return }
                    progress.step = .practice
                } label: {
                    HStack(spacing:6) {
                        if !ready {
                            Image(systemName:"lock.fill").font(.system(size:13)).accessibilityHidden(true)
                        }
                        Text("开始练习")
                    }
                    .frame(width:84)
                }
                .buttonStyle(OnboardingButton(primary:true))
                .disabled(!ready)
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("开始练习")
                .accessibilityHint(ready ? "进入练习桌面" : permissionTitle)
                .help(ready ? "进入练习桌面" : permissionTitle)
            }
        }
        .padding(.top,fit.spacing(63,44))
        .padding(.bottom,fit.spacing(70,37))
        .frame(width:652,height:min(fit.page,618))
    }

    private var rule: some View { Rectangle().fill(Style.outline).frame(height:1) }

    /// external：点了是去系统设置（辅助功能）；可选的麦克风 / 语音识别还是直接弹系统的允许框
    private func accessRow(_ icon: String, _ title: String, _ detail: String, granted: Bool,
                           denied: Bool = false, restricted: Bool = false, optional: Bool = false, external opens: Bool = false,
                           action: @escaping () -> Void) -> some View {
        let external = denied || restricted || opens
        let label = external ? "打开系统设置" : "允许"
        return HStack(spacing:18) {
            Image(systemName:icon).font(.system(size:21)).frame(width:24).foregroundStyle(Style.green)
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:10) {
                    Text(title).font(.system(size:16,weight:.semibold))
                    Text(optional ? "可选" : "必需")
                        .font(.system(size:13,weight:.medium))
                        .foregroundStyle(optional ? Style.muted : Style.green)
                }
                Text(restricted ? "受系统限制，请联系设备管理员" :
                     denied ? "在「隐私与安全性」中允许 TapKite 使用\(title)" : detail)
                    .font(.system(size:14))
                    .foregroundStyle(denied || restricted ? Style.action : Style.copy)
            }
            Spacer()
            if granted {
                Label("已允许",systemImage:"checkmark").foregroundStyle(Style.green)
                    .frame(width:158).accessibilityLabel("\(title)已允许")
            } else {
                Button { if !m.preview { action() } } label: {
                    HStack(spacing:7) {
                        Text(label)
                        if external { Image(systemName:"arrow.up.forward.square").font(.system(size:14)) }
                    }
                    .frame(width:120)
                }
                .buttonStyle(OnboardingButton(primary:!optional, secondary:optional))
                .accessibilityLabel("\(title) · \(label)")
            }
        }
        .frame(height:102)
    }

    private func completion(_ fit: OnboardingLayout) -> some View {
        VStack(spacing:0) {
            Text("随时从菜单栏打开 TapKite").font(Style.heading).tracking(-0.7).frame(height:40)
                .accessibilityAddTraits(.isHeader)
            let use = m.way == .type ? "按住打字" : "按住说话"
            Text(!m.enabled ? "要在其他应用里\(use)，请在通用设置中开启全局手势。" :
                    m.axTrusted ? (m.way == .type ? "关闭窗口后，仍可按住打字，或\(PracticeShortcut.title)。" : "关闭窗口后，仍可按住说话。")
                                : "要在其他应用里\(use)，请开启辅助功能。")
                .font(.system(size:16)).foregroundStyle(Style.copy)
                .frame(height:28).padding(.top,fit.spacing(11,7))
            OnboardingMenuPreview(finish:finish,openSettings:openSettings).padding(.top,fit.spacing(26,22))
            HStack(spacing:18) {
                // 暂停优先。进入通用设置由主窗口结束引导，系统授权则留在本页等待状态刷新。
                if !m.enabled {
                    if let openSettings {
                        Button("前往通用设置",action:openSettings)
                            .buttonStyle(OnboardingButton())
                            .accessibilityHint("完成引导并打开通用设置，保持暂停")
                    }
                } else if !m.axTrusted {
                    Button {
                        guard !m.preview, m.enabled, !m.axTrusted else { return }
                        PracticePermissions.requestAccessibility()
                    } label: {
                        HStack(spacing:6) {
                            Text("开启辅助功能")
                            Image(systemName:"arrow.up.right").accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(OnboardingButton())
                    .accessibilityLabel("打开系统设置中的辅助功能")
                    .accessibilityHint("授权后返回此页查看状态")
                }
                Button(action:finish) {
                    HStack(spacing:12) { Text("进入概览"); Image(systemName:"arrow.right").accessibilityHidden(true) }
                }
                .buttonStyle(OnboardingButton(primary:true))
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("进入概览")
            }
            .padding(.top,fit.spacing(29,23))
        }.padding(.top,fit.spacing(59,34))
    }
}

/// 「说话 / 打字」：交给 AI 时用哪种（就是设置里的「唤起后」）
struct PracticeWayPicker: View {
    @Binding var way: PracticeWay

    var body: some View {
        HStack(spacing:2) {
            ForEach(PracticeWay.allCases,id:\.self) { item in
                let active = way == item
                Button { way = item } label: {
                    Text(item.name).font(.system(size:14,weight:active ? .semibold : .medium))
                        .foregroundStyle(active ? DS.Lesson.ink : DS.Lesson.muted)
                        .padding(.horizontal,12).frame(height:28)
                        .background(active ? DS.Lesson.ink.opacity(0.075) : .clear,in:RoundedRectangle(cornerRadius:7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(2)
        .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(DS.Lesson.outline))
        .accessibilityElement(children:.contain).accessibilityLabel("交给 AI 时说话还是打字")
    }
}

/// 介绍之后先选一种用法：两边同时循环演同一件事（按住输入框让 AI 把话改得更礼貌），一边说、一边打字。
/// 选哪边，后面的权限和练习就按哪边来；之后随时能在设置里换
private struct OnboardingWayChoice: View {
    @ObservedObject var m: GestureSettings
    let fit: OnboardingLayout
    let device: PracticeDevice
    let back: () -> Void
    let advance: () -> Void
    @State private var motion = GestureMotion.still
    @Environment(\.accessibilityReduceMotion) private var reduced

    private typealias Style = DS.Lesson

    var body: some View {
        VStack(spacing:0) {
            OnboardingHeading(text:"你想怎么告诉它？").padding(.top,fit.spacing(40,26))
            Text("两种都能用，之后随时在设置里换。").font(.system(size:16)).foregroundStyle(Style.copy)
                .frame(height:26).padding(.top,fit.spacing(8,5))
            HStack(alignment:.top,spacing:16) {
                card(.speak,title:"按住说",detail:"说完松手就执行。要用麦克风。")
                card(.type,title:"按住打字",detail:"不用出声：打完按回车。\(PracticeShortcut.title) 也能直接开始。")
            }
            .padding(.top,fit.spacing(26,16))
            HStack(spacing:18) {
                Button(action:back) { Label("上一步",systemImage:"chevron.left") }.buttonStyle(OnboardingButton())
                Button(action:advance) {
                    HStack(spacing:12) {
                        Text("用\(m.way.name)继续")
                        Image(systemName:"arrow.right").accessibilityHidden(true)
                    }.frame(minWidth:104)
                }
                .buttonStyle(OnboardingButton(primary:true))
                .keyboardShortcut(.defaultAction)
            }
            .frame(height:44).padding(.top,fit.spacing(26,16))
        }
        .frame(maxWidth:.infinity)
        .task(id:reduced) {
            // 两边用同一个时钟循环播放；减弱动态时停在示范开头
            guard !reduced else { motion = .still; return }
            while !Task.isCancelled {
                let demo = GestureMotion.demo(CACurrentMediaTime())
                motion = demo
                try? await Task.sleep(for:.seconds(demo.duration(compact:true,delay:m.longPress) + 1.6))
            }
        }
    }

    private func card(_ way: PracticeWay, title: String, detail: String) -> some View {
        let selected = m.way == way
        let shape = RoundedRectangle(cornerRadius:18)
        return Button { if !m.preview { m.way = way } } label: {
            VStack(alignment:.leading,spacing:0) {
                GestureDemoStage(layout:GestureLayout(scene:.rewrite,compact:true,device:device,typing:way == .type),
                                 motion:motion,delay:m.longPress)
                    .accessibilityHidden(true)
                HStack(spacing:8) {
                    Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size:17)).foregroundStyle(selected ? Style.green : Style.muted)
                    Text(title).font(.system(size:17,weight:.semibold)).foregroundStyle(Style.ink)
                }
                .padding(.top,13)
                Text(detail).font(.system(size:14)).foregroundStyle(Style.copy)
                    .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                    .frame(height:38,alignment:.top).padding(.top,6)
            }
            .padding(12)
            .frame(width:381,alignment:.leading)
            .background(Style.panel,in:shape)
            .overlay(shape.strokeBorder(selected ? Style.green : Style.outline,lineWidth:selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)。\(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct OnboardingIntro: View {
    let fit: OnboardingLayout
    let device: PracticeDevice
    let delay: TimeInterval
    let advance: () -> Void
    let reportOptions: AnyView?
    @State private var replay = 0
    @State private var motion = GestureMotion.still
    @State private var ended = false

    var body: some View {
        VStack(spacing:0) {
            OnboardingHeading(text:"用声音操作你的 Mac")
                .padding(.top,reportOptions == nil ? fit.spacing(58,46) : fit.spacing(44,34))
            GestureDemoStage(layout:fit.stage(.window,device),motion:motion,delay:delay)
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("示范：按住备忘录标题栏，说「靠左」，松手后窗口移到左侧。")
                .overlay(alignment:.bottomTrailing) {
                    if ended {
                        Button { replay += 1 } label: {
                            Image(systemName:"arrow.clockwise")
                                .font(.system(size:18)).frame(width:36,height:36)
                                .background(DS.Lesson.badge,in:Circle())
                        }.buttonStyle(.plain).accessibilityLabel("重播示范").padding(14)
                    }
                }
                .shadow(color:.black.opacity(0.12),radius:16,y:10)
                .padding(.top,reportOptions == nil ? fit.spacing(31,22) : fit.spacing(20,10))
            if let reportOptions {
                reportOptions.frame(width:fit.stage(.window,device).size.width,height:56)
                    .padding(.top,fit.spacing(15,8))
            }
            Button(action:advance) {
                HStack(spacing:12) {
                    Text("继续")
                    Image(systemName:"arrow.right").accessibilityHidden(true)
                }.frame(minWidth:84)
            }
            .buttonStyle(OnboardingButton(primary:true))
            .keyboardShortcut(.defaultAction)
            .frame(height:44).padding(.top,reportOptions == nil ? fit.spacing(29,22) : fit.spacing(12,6))
        }
        .frame(maxWidth:.infinity)
        .background(alignment:.top) { OnboardingSpectrum(active:false).padding(.top,fit.spectrum) }
        .task(id:replay) {
            ended = false
            let demo = GestureMotion.demo(CACurrentMediaTime())
            motion = demo
            try? await Task.sleep(for:.seconds(demo.duration(compact:false,delay:delay)))
            if !Task.isCancelled { ended = true }
        }
    }
}

private struct OnboardingMenuPreview: View {
    let finish: () -> Void
    let openSettings: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment:.topTrailing) {
            GestureLandscape(tone:.sage)
                .overlay(Color.black.opacity(scheme == .dark ? 0.38 : 0))
            HStack(spacing:20) {
                Text("访达").bold()
                Spacer()
                DS.menuMark(size: 18).frame(width:39,height:28)
                    .background(.white.opacity(0.24),in:RoundedRectangle(cornerRadius:7))
                Text("9:41")
            }
            .font(DS.Workspace.body)
            .foregroundStyle(.white)
            .padding(.horizontal,20).frame(height:34)
            .background(DS.Lesson.rgb(0x122C26).opacity(0.44))
            .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text("TapKite").fontWeight(.semibold).padding(8)
                Button(action:finish) {
                    Label("打开主窗口",systemImage:"house")
                        .padding(.leading,10).frame(maxWidth:.infinity,minHeight:35,alignment:.leading)
                        .foregroundStyle(DS.Lesson.paper)
                        .background(DS.Lesson.green,in:RoundedRectangle(cornerRadius:8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let openSettings {
                    Button(action:openSettings) {
                        Label("设置…",systemImage:"gearshape")
                            .padding(.leading,10).frame(maxWidth:.infinity,minHeight:35,alignment:.leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(DS.Workspace.control).padding(11)
            .frame(width:218)
            .background(DS.Lesson.panel,in:RoundedRectangle(cornerRadius:12))
            .shadow(color:.black.opacity(0.18),radius:16,y:10)
            .padding(.trailing,69).padding(.top,39)
        }
        .frame(width:660,height:304)
        .clipShape(RoundedRectangle(cornerRadius:16))
    }
}
