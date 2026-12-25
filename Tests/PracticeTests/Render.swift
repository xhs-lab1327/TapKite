import Cocoa
import SwiftUI

// In-process event target for an otherwise background-only test harness.
final class InputHarnessApp: NSApplication {
    weak var eventTarget: NSWindow?
    override var keyWindow: NSWindow? { eventTarget ?? super.keyWindow }
    override var isActive: Bool { eventTarget != nil || super.isActive }
}

// Nonactivating test panel. The only ordered panels are transparent, far
// outside the desktop and receive NSEvents strictly within this process.
final class TestWindow: NSPanel {
    var localInput: ((NSEvent) -> Void)?
    override func sendEvent(_ event:NSEvent) {
        if let localInput, event.window === self { localInput(event) }
        super.sendEvent(event)
    }
    override var isKeyWindow: Bool { true }
    override var backingScaleFactor: CGFloat { 1 }
    var localPointer = NSPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { localPointer }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class Capture {
    let host: NSHostingView<AnyView>
    let view: NSView
    let window: NSWindow
    let directory: URL
    init<V: View>(_ ui: V, _ path: URL, dark: Bool = false, width: CGFloat = 1060, height: CGFloat = 680, resizable: Bool = false) {
        directory = path
        let bounds = NSRect(x:0,y:0,width:width,height:height)
        window = TestWindow(contentRect:bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        let scheme = dark ? ColorScheme.dark : .light
        host = NSHostingView(rootView:AnyView(ui.frame(width:resizable ? nil : width,height:resizable ? nil : height)
            .environment(\.colorScheme,scheme)
            .environment(\.locale,Locale(identifier:"zh_CN"))))
        host.sizingOptions = []
        host.frame = bounds
        window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        view = host
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        spin(0.07)
    }
    func image() -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        let r = host.bounds
        let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(r.width),pixelsHigh:Int(r.height),
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        rep.size = r.size
        host.cacheDisplay(in:r,to:rep)
        return rep
    }
    func save(_ name: String) {
        try! image().representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(name+".png"))
        if directory.lastPathComponent == "native" {
            let areas = surfaces.map { surface -> [String:CGFloat] in
                let r = host.convert(surface.bounds,from:surface)
                return ["x":r.minX,"y":host.isFlipped ? r.minY : host.bounds.height-r.maxY,
                        "width":r.width,"height":r.height]
            }
            let info: [String:Any] = ["width":host.bounds.width,"height":host.bounds.height,
                                      "scale":window.backingScaleFactor,"targets":areas]
            let data = try! JSONSerialization.data(withJSONObject:info,options:[.prettyPrinted,.sortedKeys])
            try! data.write(to:directory.appendingPathComponent(name+".json"))
        }
    }
    var surfaces: [PracticeHold.Surface] {
        func collect(_ view: NSView) -> [PracticeHold.Surface] {
            if let s = view as? PracticeHold.Surface { return [s] }
            return view.subviews.flatMap(collect)
        }
        return collect(host)
    }
    deinit {
        NotificationCenter.default.post(name:NSWindow.willCloseNotification,object:window)
        if window.isVisible { window.orderOut(nil) }
        window.contentView = nil
    }
}

func renderPages(_ path: URL, scenes: [PracticeScene], spoken: [String], replacement: String, taskList: String) {
    for dark in [false,true] {
        let prefix = dark ? "dark-" : "light-"
        let m = SettingsModel()
        func page(_ step: OnboardingStep, scene: PracticeScene = .window, device: PracticeDevice = .trackpad, count: Int = 0) -> Capture {
            let progress = OnboardingProgress(start:step)
            progress.completed = Set(scenes.prefix(count))
            let view = OnboardingView(m:m,progress:progress,scene:.constant(scene),device:.constant(device),finish:{},connectAI:{},openSettings:{})
            return Capture(view,path,dark:dark)
        }

        m.micStatus = .notDetermined; m.speechStatus = .notDetermined; m.axTrusted = false
        let intro = page(.intro)
        intro.save(prefix+"intro-entry")
        spin(0.93)
        intro.save(prefix+"intro")
        page(.permissions).save(prefix+"permissions")
        m.micStatus = .denied; m.speechStatus = .authorized
        page(.permissions).save(prefix+"denied")
        page(.practice).save(prefix+"denied-replay")
        m.micStatus = .authorized
        page(.permissions).save(prefix+"authorized")

        // 选择用法（两边同时演）；选了打字之后的权限页和练习页
        let way = page(.way)
        spin(2.6)
        way.save(prefix+"way-speak")
        m.aiInputMode = "typing"
        spin(0.12)
        way.save(prefix+"way-type")
        m.micStatus = .notDetermined; m.speechStatus = .notDetermined
        page(.permissions).save(prefix+"permissions-type")
        m.micStatus = .authorized; m.speechStatus = .authorized
        let typed = page(.practice,scene:.rewrite)
        typed.save(prefix+"type-idle")
        typed.surfaces.first?.receive?(.down(nil,.keyboard(49)))
        spin(0.75)
        typed.save(prefix+"type-note")
        check(SpeechEngine.latest?.isRunning != true,"打字练习按够了不开麦克风")
        typed.surfaces.first?.receive?(.cancel)
        m.aiInputMode = "voice"

        for (i,scene) in scenes.enumerated() {
            let screen = page(.practice,scene:scene,count:i)
            let speech = SpeechEngine.latest!
            screen.save(prefix+"idle\(i)")
            check(speech.starts == 0, "进入练习页不开麦")
            check(screen.surfaces.count == 1,"一个手势区 \(scene)")
            guard let surface = screen.surfaces.first else { continue }
            check(surface.bounds.size == CGSize(width:742,height:361),"手势区大小 \(surface.bounds)")
            let point = GestureLayout(scene:scene,compact:false,device:.trackpad).marker
            surface.receive?(.down(point,scene.ai ? .secondary : .primary))
            spin(0.56)
            check(speech.isRunning,"练习录音状态 \(scene)")
            speech.onLevel?(0.65)
            let words = scene == .typing ? scene.prompt : spoken[i]
            speech.onPartial?(words)
            spin(0.05)
            screen.save(prefix+"hold\(i)")
            surface.receive?(.up)
            check(!speech.isRunning,"松开后停止 \(scene)")
            speech.finished?(words)
            if scene.ai {
                spin(0.06)
                screen.save(prefix+"waiting\(i)")
                ACPRewriter.latest?.completion?(.success(scene == .rewrite ? replacement : taskList))
            }
            spin(0.67)
            screen.save(prefix+"done\(i)")
            check(screen.surfaces.isEmpty,"完成后不再接收语音 \(scene)")
        }
        page(.finish,count:5).save(prefix+"finish-no-ax")
        m.axTrusted = true
        page(.finish,count:5).save(prefix+"finish")
        m.axTrusted = false
        page(.practice,scene:.rewrite,device:.mouse).save(prefix+"mouse")
        AIAgentSelector.available = false
        let offline = page(.practice,scene:.summary,count:4)
        check(offline.surfaces.isEmpty,"未配置时不开麦")
        offline.save(prefix+"offline")
        AIAgentSelector.available = true
        AIAgentSelector.effective = .kimi
        let unsupported = page(.practice,scene:.summary,count:4)
        check(unsupported.surfaces.isEmpty,"未隔离时不开麦")
        unsupported.save(prefix+"unsupported")
        AIAgentSelector.effective = .codex

        let guide = GestureGuidePage(m:m,scene:.constant(.window),device:.constant(.trackpad),adjust:{ _ in },practice:{})
        Capture(guide,path,dark:dark,width:858).save(prefix+"guide-repair")
        m.axTrusted = true
        let guideScreen = Capture(guide,path,dark:dark,width:858)
        spin(0.80)
        guideScreen.save(prefix+"guide")
        let taskGuide = GestureGuidePage(m:m,scene:.constant(.summary),device:.constant(.trackpad),adjust:{ _ in },practice:{})
        let taskScreen = Capture(taskGuide,path,dark:dark,width:858)
        taskScreen.save(prefix+"guide-tasks")
        for item in [PracticeScene.window, .typing] {
            let compact = GestureGuidePage(m:m,scene:.constant(item),device:.constant(.trackpad),adjust:{ _ in },practice:{})
            let narrow = Capture(compact,path,dark:dark,width:714,height:600)
            narrow.save(prefix+(item == .window ? "narrow" : "narrow-typing"))
            check(narrow.surfaces.count == 2 && narrow.surfaces.allSatisfy {
                narrow.host.bounds.contains(narrow.host.convert($0.bounds, from: $0))
            }, "880 × 600 首屏完整显示示范与试按入口")
        }
        for (i,scene) in scenes.enumerated() {
            let card = GestureDemoCard(m:m,scene:scene,device:.constant(.trackpad))
            let screen = Capture(card,path,dark:dark,width:389,height:434)
            let name = prefix+(i==0 ? "settings" : "settings\(i)")
            screen.surfaces.first?.receive?(.inactive)
            spin(0.05)
            screen.save(name)
            if i==0 {
                guard let button = screen.surfaces.first(where:{ $0.bounds.height < 100 }) else { check(false,"预览试按按钮"); continue }
                button.receive?(.down(nil,.primary))
                spin(0.56)
                screen.save(name+"-hold")
                button.receive?(.up)
                spin(0.08)
                screen.save(name+"-release")
            }
        }
        spin(2.67)
        taskScreen.save(prefix+"guide-task-result")
        m.headerEnabled = false
        let disabled = GestureDemoCard(m:m,scene:.window,device:.constant(.trackpad))
        let blocked = Capture(disabled,path,dark:dark,width:389,height:434)
        blocked.save(prefix+"disabled")
        check(blocked.surfaces.isEmpty,"已停用预览没有按压入口")
    }
}


private final class Playback: ObservableObject {
    @Published var action = GestureMotion.still
}
private struct MotionHarness: View {
    @ObservedObject var playback: Playback
    let layout: GestureLayout
    let reduced: Bool
    var body: some View {
        GestureDemoStage(layout:layout,motion:playback.action,delay:0.5,reduceAnimation:reduced)
            .background(DS.Lesson.paper)
    }
}

func captureMotion(_ path: URL, height: CGFloat = 361,
                   modes: [String] = ["forward", "reduced", "interrupt", "compact"]) {
    let manager = FileManager.default
    let directory = path
    struct Entry: Codable { let index: Int, t: Double, file: String }
    for mode in modes {
        let target = directory.appendingPathComponent(mode)
        try! manager.createDirectory(at:target,withIntermediateDirectories:true)
        let playback = Playback()
        let layout = GestureLayout(scene:.window,compact:mode=="compact",device:.trackpad,lessonHeight:height)
        let harness = MotionHarness(playback:playback,layout:layout,reduced:mode=="reduced")
        let capture = Capture(harness,target,width:layout.size.width,height:layout.size.height)
        _ = capture.image()
        var entries = [Entry]()
        var next = 0.0
        let rate = mode=="forward" ? 45.0 : mode=="reduced" ? 12.0 : 25.0
        let duration = mode=="compact" ? 4.85 : mode=="interrupt" ? 6.25 : 4.25
        let start = CACurrentMediaTime()
        playback.action = .demo(start)
        var interrupted = 0.0, replay = 0.0
        while CACurrentMediaTime()-start <= duration {
            spin(max(0.002,next-(CACurrentMediaTime()-start)))
            let timestamp = CACurrentMediaTime()-start
            if mode=="interrupt" && timestamp>1.50 && interrupted==0 {
                interrupted = timestamp; playback.action = .hint(start+timestamp)
            } else if mode=="interrupt" && timestamp>2.05 && replay==0 {
                replay = timestamp; playback.action = .demo(start+timestamp)
            }
            let file = String(format:"frame-%04d",entries.count)
            autoreleasepool { capture.save(file) }
            entries.append(Entry(index:entries.count,t:timestamp,file:file+".png"))
            next = max(next+1/rate,timestamp)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try! encoder.encode(entries).write(to:target.appendingPathComponent("trace.json"))
        try! encoder.encode(["interrupted":interrupted,"replay":replay]).write(to:target.appendingPathComponent("events.json"))
        check(entries.count>Int(duration*8),"\(mode) 捕获完整序列")
        print("\(mode) · \(entries.count) native frames · \(String(format:"%.3f",entries.last?.t ?? 0)) s")
    }
}

/// 补查 1× 取图无法分辨的亚像素尾段。只记录生产布局，不替代逐帧取图和实际时钟测量。
func captureMotionPositions(_ path: URL) throws {
    struct Position: Codable { let t: Double, x: Double }
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
    for (name, height) in [("standard", 361), ("small", 338)] {
        let layout = GestureLayout(scene: .window, compact: false, device: .trackpad,
                                   lessonHeight: CGFloat(height))
        let positions = (3100...3900).map { tick -> Position in
            let t = Double(tick) / 1000
            let pose = GesturePose.frame(.demo(0), at: t, layout: layout, delay: 0.5, reduced: false)
            return Position(t: t, x: layout.panel(progress: pose.progress).minX)
        }
        check(positions[0].x > positions[positions.count-1].x, "浮点布局向左移动 \(name)")
        try JSONEncoder().encode(positions).write(to: path.appendingPathComponent("\(name).json"))
    }
}


private final class PageState: ObservableObject {
    @Published var scene = PracticeScene.window
    @Published var device = PracticeDevice.mouse
}
private struct InteractiveHost: View {
    @ObservedObject var state: PageState
    let settings: SettingsModel
    let progress: OnboardingProgress
    var connectAI: () -> Void = {}
    var body: some View {
        OnboardingView(m:settings,progress:progress,scene:$state.scene,device:$state.device,finish:{},connectAI:connectAI)
    }
}

func localInputTests(_ path: URL) {
    let state = PageState(), m = SettingsModel(), progress = OnboardingProgress(start:.practice)
    let view = InteractiveHost(state:state,settings:m,progress:progress)
    m.longPress = 0.03
    let screen = Capture(view,path)
    guard let windowArea = screen.surfaces.first else { check(false,"找不到手势区"); return }
    let speech = SpeechEngine.latest!
    let window = screen.window
    var layout: GestureLayout { GestureLayout(scene:state.scene,compact:false,device:state.device) }

    func mouse(_ surface: PracticeHold.Surface,_ type: NSEvent.EventType,_ flags: NSEvent.ModifierFlags = [],_ point: CGPoint? = nil) {
        let p = surface.convert(point ?? layout.marker,to:nil)
        let e = NSEvent.mouseEvent(with:type,location:p,modifierFlags:flags,timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,
                                   context:nil,eventNumber:1,clickCount:1,pressure:1)!
        switch type {
        case .leftMouseDown: surface.mouseDown(with:e)
        case .leftMouseUp: surface.mouseUp(with:e)
        case .leftMouseDragged: surface.mouseDragged(with:e)
        case .rightMouseDown: surface.rightMouseDown(with:e)
        case .rightMouseUp: surface.rightMouseUp(with:e)
        default: break
        }
    }
    func key(_ surface: PracticeHold.Surface,_ code: UInt16,_ down: Bool = true, repeated: Bool = false) {
        let text = code==53 ? "\u{1b}" : code==49 ? " " : "\r"
        let e = NSEvent.keyEvent(with:down ? .keyDown : .keyUp,location:.zero,modifierFlags:[],timestamp:CACurrentMediaTime(),
            windowNumber:window.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:repeated,keyCode:code)!
        if down { surface.keyDown(with:e) } else { surface.keyUp(with:e) }
    }
    func assertListening(_ reason:String) {
        spin(0.061)
        check(speech.isRunning,reason)
        speech.onPartial?("临时内容")
    }

    check(window.firstResponder === windowArea,"空格练习可直接开始")
    let point = windowArea.convert(layout.marker,to:nil)
    let hit = screen.view.hitTest(screen.view.superview!.convert(point,from:nil))
    check(hit === windowArea,"点击热区到达 NSView")
    mouse(windowArea,.leftMouseDown,[],.zero)
    spin(0.05)
    check(speech.starts==0,"点在桌面非标题处")
    mouse(windowArea,.leftMouseUp,[],.zero)
    mouse(windowArea,.rightMouseDown); spin(0.05)
    check(speech.starts==0,"窗口不接受右键")
    mouse(windowArea,.rightMouseUp)
    mouse(windowArea,.leftMouseDown)
    assertListening("点击标题栏")
    mouse(windowArea,.leftMouseDragged,[],CGPoint(x:point.x+80,y:point.y))
    check(!speech.isRunning,"拖离时关麦")
    mouse(windowArea,.leftMouseUp)
    key(windowArea,49)
    assertListening("按住空格")
    let started = speech.starts
    key(windowArea,49,repeated:true); spin(0.05)
    check(speech.starts==started && speech.isRunning,"按键重复不重启")
    key(windowArea,53)
    check(!speech.isRunning,"Esc 立即取消")
    key(windowArea,49,false)
    check(windowArea.accessibilityPerformPress(),"旁白按下")
    assertListening("旁白启动")
    check(windowArea.accessibilityPerformPress() && !speech.isRunning,"旁白第二次结束")
    let pending = speech.finished
    for name in [NSWindow.didResignKeyNotification, .workspaceHidden, NSWindow.willMiniaturizeNotification, NSWindow.willCloseNotification] {
        key(windowArea,53)
        key(windowArea,36)
        assertListening("按住回车 \(name)")
        NotificationCenter.default.post(name:name,object:window)
        check(!speech.isRunning,"失焦、隐藏和关闭关麦 \(name)")
        key(windowArea,36,false)
    }
    pending?("靠左")
    check(progress.completed.isEmpty,"失焦后上次结果失效")
    mouse(windowArea,.leftMouseDown)
    assertListening("切换前正在录音")
    state.scene = .rewrite
    spin(0.1)
    check(!speech.isRunning,"切换场景关麦")
    guard let ai = screen.surfaces.first else { check(false,"切换 AI 热区"); return }
    mouse(ai,.leftMouseDown); spin(0.05)
    check(!speech.isRunning,"AI 需右键")
    mouse(ai,.leftMouseUp)
    mouse(ai,.rightMouseDown)
    assertListening("按住鼠标右键")
    mouse(ai,.leftMouseUp)
    check(speech.isRunning,"其他按钮抬起不结束按住")
    mouse(ai,.rightMouseUp)
    check(!speech.isRunning,"右键抬起关麦")
    speech.finished?("改得更礼貌")
    let service = ACPRewriter.latest!
    NotificationCenter.default.post(name:NSWindow.didResignKeyNotification,object:window)
    check(service.cancelled,"切窗后 AI 任务取消")
    service.completion?(.success("请把会议纪要发给我。"))
    check(progress.completed.isEmpty,"取消 AI 不修改内容")
    mouse(ai,.leftMouseDown,.control)
    assertListening("Control+左键兼容触控板")
    state.device = .trackpad
    spin(0.09)
    check(!speech.isRunning,"切换设备关麦")
    mouse(ai,.leftMouseUp)
    guard let rechecked = screen.surfaces.first else { check(false,"切换设备后重新检查可用性"); return }
    key(rechecked,49)
    assertListening("准备撤销权限")
    m.speechStatus = .denied
    spin(0.08)
    check(!speech.isRunning && screen.surfaces.isEmpty,"权限失效关麦")
    m.speechStatus = .authorized
    spin(0.08)
    check(!speech.isRunning && screen.surfaces.isEmpty && progress.step == .permissions,"恢复权限仍允许配置辅助功能")
    progress.step = .practice
    spin(0.08)
    check(screen.surfaces.count==1,"主动开始后回到练习")
    guard let active = screen.surfaces.first else { return }
    let currentEngine = SpeechEngine.latest!
    key(active,49)
    spin(0.07)
    check(currentEngine.isRunning,"权限恢复后可重新按住")
    progress.step = .intro
    spin(0.1)
    check(!currentEngine.isRunning && progress.completed.isEmpty,"退回演示关麦")
}


func previewSafety(_ path: URL) {
    let state = PageState(), m = SettingsModel(preview:true), progress = OnboardingProgress(start:.practice)
    state.scene = .summary
    m.rewriteAgent = "pi"
    m.longPress = 0.02
    AIAgentSelector.available = false
    defer { AIAgentSelector.available = true }
    let calls = ACPRewriter.calls, checks = ACPRewriter.availabilityChecks
    let view = InteractiveHost(state:state,settings:m,progress:progress)
    let screen = Capture(view,path)
    check(screen.surfaces.count==1,"预览只使用预置的服务状态")
    let engine = SpeechEngine.latest
    screen.surfaces.first?.receive?(.down(nil,.keyboard(49)))
    spin(0.07)
    check(engine?.starts==0,"预览不可录音")
    screen.surfaces.first?.receive?(.up)
    check(ACPRewriter.calls==calls,"预览不可调用模型")
    screen.save("light-preview-pi")
    m.agentReady = false
    spin(0.07)
    check(screen.surfaces.isEmpty,"预览关闭服务")
    check(ACPRewriter.availabilityChecks == checks,"预览不访问本机服务")
}

func practiceAvailabilityTests(_ path: URL) {
    let state = PageState(), m = SettingsModel(), progress = OnboardingProgress(start:.practice)
    m.agentReady = false
    m.longPress = 0.02
    state.scene = .rewrite
    typealias Reply = (Result<Void, Error>) -> Void
    var pending: [Reply] = []
    let calls = ACPRewriter.calls
    ACPRewriter.availability = { _, result in pending.append(result) }
    defer { ACPRewriter.availability = nil }
    let screen = Capture(InteractiveHost(state:state,settings:m,progress:progress),path)
    let engine = SpeechEngine.latest
    guard pending.count == 1 else { check(false,"就绪检查次数"); return }
    check(screen.surfaces.isEmpty,"检查期间禁止录音")
    screen.save("light-local-check")
    state.scene = .summary
    spin(0.08)
    guard pending.count == 2 else { check(false,"切换后重新检查"); return }
    pending[0](.success(()))
    spin(0.08)
    check(screen.surfaces.isEmpty,"迟到的可用反馈不能开启新场景")
    pending[1](.failure(PracticeError()))
    spin(0.08)
    check(screen.surfaces.isEmpty,"缺本机适配器时禁止录音")
    screen.save("light-local-setup")
    state.scene = .rewrite
    spin(0.08)
    guard pending.count == 3 else { check(false,"重新进入练习复查服务"); return }
    pending[2](.success(()))
    spin(0.08)
    check(screen.surfaces.count == 1,"准备好本机服务后才可手动按住")
    check(ACPRewriter.calls == calls && engine?.starts == 0,"检查不会自动启动录音或调用模型")
    screen.surfaces.first?.receive?(.down(nil,.keyboard(49)))
    spin(0.07)
    m.agentReady = true
    spin(0.07)
    check(engine?.isRunning == true && pending.count == 3,"设置页迟到的同一就绪结果不中断练习")
    m.agentReady = false
    spin(0.07)
    check(engine?.isRunning == false && screen.surfaces.isEmpty,"服务失效立即关麦并重新检查")
}

func timeoutTest() {
    let recording = PracticeSession()
    let speech = SpeechEngine.latest!
    let finishing = PracticeSession()
    let pending = SpeechEngine.latest!
    let processing = PracticeSession()
    let waiting = SpeechEngine.latest!
    let none: (PracticeScene)->Void = { _ in check(false,"超时不能成功") }
    recording.press(.window,point:.zero,delay:0.01,service:nil,onSuccess:none)
    finishing.press(.window,point:.zero,delay:0.01,service:nil,onSuccess:none)
    processing.press(.rewrite,point:.zero,delay:0.01,service:.codex,onSuccess:none)
    spin(0.1)
    check(speech.isRunning && pending.isRunning && waiting.isRunning,"离线超时测试已启动")
    finishing.release()
    processing.release()
    waiting.finished?("改得更礼貌")
    let service = ACPRewriter.latest!
    spin(5.2)
    check(finishing.phase == .failed("识别超时，请再试一次") && !pending.isRunning,"最终识别未返回")
    pending.finished?("靠左")
    spin(15.2)
    check(recording.phase == .failed("录音已超时，请重新按住") && !speech.isRunning,"20s 自动关麦")
    spin(12.2)
    check(processing.phase == .failed("AI 响应超时，请稍后再试") && service.cancelled,"32s 无回包自动关闭会话")
    service.completion?(.success("请发送会议纪要。谢谢。"))
    check(processing.phase.result==nil && processing.transcript.isEmpty,"超时忽略迟到回包")
}


func interactionEvidence(_ path:URL) {
    for dark in [false,true] {
        let prefix = dark ? "dark-" : "light-"
        let m = SettingsModel()
        let gesture = GestureDemoCard(m:m,scene:.window,device:.constant(.trackpad))
        let preview = Capture(gesture,path,dark:dark,width:389,height:434)
        guard let button = preview.surfaces.first(where:{ $0.bounds.height<80 }) else { check(false,"手感入口"); return }
        let start = CACurrentMediaTime()
        button.receive?(.down(nil,.primary))
        for ms in [100,200,350,450,550] {
            spin(max(0.001,start+Double(ms)/1000-CACurrentMediaTime()))
            print("Preview \(prefix)\(ms) · \(String(format:"%.1f",1000*(CACurrentMediaTime()-start))) ms")
            preview.save(prefix+"settings-\(ms)ms")
        }
        button.receive?(.up)
        spin(0.06)
        preview.save(prefix+"settings-post")
        let state = PageState(), progress = OnboardingProgress(start:.practice)
        state.scene = .rewrite
        state.device = .trackpad
        progress.completed = [.window,.desktop,.typing]
        var settingsVisits = 0
        let host = InteractiveHost(state:state,settings:m,progress:progress,connectAI:{ settingsVisits += 1 })
        let screen = Capture(host,path,dark:dark)
        (NSApp as? InputHarnessApp)?.eventTarget = screen.window
        screen.window.alphaValue = 0
        screen.window.setFrameOrigin(NSPoint(x:-10000,y:-10000))
        screen.window.orderBack(nil)
        spin(0.08)
        guard let surface = screen.surfaces.first, let speech = SpeechEngine.latest else {
            check(false,"语音练习入口")
            return
        }
        surface.receive?(.down(nil,.keyboard(49)))
        spin(0.55)
        speech.onLevel?(0.8)
        speech.onPartial?("改得更礼貌")
        spin(0.05)
        surface.receive?(.up)
        speech.finished?("改得更礼貌")
        spin(0.05)
        let ai = ACPRewriter.latest!
        check(!ai.cancelled,"等待真实取消点击")
        func event(_ type:NSEvent.EventType) -> NSEvent {
            let p = screen.host.convert(NSPoint(x:530,y:602),to:nil)
            return NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:CACurrentMediaTime(),windowNumber:screen.window.windowNumber,
                                      context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseDown ? 1 : 0)!
        }
        screen.window.acceptsMouseMovedEvents = true
        screen.save(prefix+"cancel-default")
        (screen.window as! TestWindow).localPointer = event(.mouseMoved).locationInWindow
        let location = event(.mouseMoved).locationInWindow
        print("Own panel is key: \(NSApp.keyWindow === screen.window), active: \(NSApp.isActive)")
        let entered = NSEvent.enterExitEvent(with:.mouseEntered, location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
            windowNumber:screen.window.windowNumber,context:nil,eventNumber:0,trackingNumber:0,userData:nil)!
        func region(_ v:NSView) -> PracticeCancelPointer.Region? {
            if let match = v as? PracticeCancelPointer.Region { return match }
            return v.subviews.lazy.compactMap(region).first
        }
        guard let buttonRegion = region(screen.host) else { check(false,"找不到取消按钮"); return }
        buttonRegion.updateTrackingAreas()
        check(buttonRegion.bounds.contains(buttonRegion.convert(location,from:nil)) && !buttonRegion.trackingAreas.isEmpty,
              "悬停点命中取消按钮的实际跟踪区域")
        // This transparent, offscreen panel never receives tracking events from
        // WindowServer. Send mouseEntered only to the actual target region.
        buttonRegion.mouseEntered(with:entered)
        spin(0.09)
        screen.save(prefix+"cancel-hover")
        let down = event(.leftMouseDown)
        let up = event(.leftMouseUp)
        (screen.window as! TestWindow).localPointer = down.locationInWindow
        let local = screen.host.superview!.convert(down.locationInWindow,from:nil)
        let hit = screen.host.hitTest(local)
        print("Delivering local cancel event \(down.locationInWindow) in \(screen.window.windowNumber), local event bound \(down.window === screen.window), hit \(String(describing:hit.map { type(of:$0) }))")
        let timeout = DispatchWorkItem { print("FAIL local cancel event timeout"); exit(3) }
        DispatchQueue.global().asyncAfter(deadline:.now()+4,execute:timeout)
        precondition(up.window === screen.window && down.window === screen.window)
        let raised = Timer(timeInterval:0.10,repeats:false) { _ in
            screen.save(prefix+"cancel-down")
            NSApp.postEvent(event(.leftMouseUp),atStart:false)
        }
        raised.fireDate = Date().addingTimeInterval(0.10)
        RunLoop.main.add(raised,forMode:.common)
        NSApp.sendEvent(down)
        spin(0.14)
        if let queued = NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.default,dequeue:true),
           queued.window === screen.window { NSApp.sendEvent(queued) }
        spin(0.12)
        timeout.cancel()
        check(ai.cancelled,"点击唯一取消按钮立即撤销请求")
        ai.completion?(.success("可以麻烦您把会议纪要发给我吗？谢谢！"))
        spin(0.13)
        check(!progress.completed.contains(.rewrite),"点击取消后迟到回调不推进")
        check(region(screen.host)==nil,"空闲态没有取消按钮")
        screen.save(prefix+"cancel-after")
        let checks = ACPRewriter.availabilityChecks, recordings = speech.starts
        m.preparingService = true
        spin(0.12)
        screen.save(prefix+"local-preparing")
        check(screen.surfaces.isEmpty && ACPRewriter.availabilityChecks == checks,"准备中不录音也不重复检查")
        let actionPoint = screen.host.convert(NSPoint(x:580,y:430),to:nil)
        func setupEvent(_ type:NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:actionPoint,modifierFlags:[],timestamp:CACurrentMediaTime(),
                               windowNumber:screen.window.windowNumber,context:nil,eventNumber:2,clickCount:1,
                               pressure:type == .leftMouseDown ? 1 : 0)!
        }
        func clickSettings() {
            (screen.window as! TestWindow).localPointer = actionPoint
            NSApp.postEvent(setupEvent(.leftMouseUp),atStart:false)
            NSApp.sendEvent(setupEvent(.leftMouseDown))
            spin(0.1)
            if let queued = NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.default,dequeue:true),
               queued.window === screen.window { NSApp.sendEvent(queued) }
            spin(0.08)
        }
        clickSettings()
        check(settingsVisits==1 && m.preparingService,"准备中可前往 AI 设置，由用户决定是否取消")
        m.preparationFailed = true
        m.preparingService = false
        spin(0.12)
        screen.save(prefix+"local-failed")
        check(screen.surfaces.isEmpty && ACPRewriter.availabilityChecks == checks,"准备失败时禁止收音和自动重试")
        clickSettings()
        check(settingsVisits==2 && m.preparationFailed,"点击前往设置重试不自行触发下载")
        m.serviceStarting = true
        m.preparationFailed = false
        spin(0.12)
        screen.save(prefix+"local-starting")
        check(screen.surfaces.isEmpty && ACPRewriter.availabilityChecks == checks, "预热时没有练习触发区")
        m.serviceStartFailed = true
        m.serviceStarting = false
        spin(0.12)
        screen.save(prefix+"local-start-failed")
        check(screen.surfaces.isEmpty && ACPRewriter.availabilityChecks == checks, "已知启动失败，练习不会因本机文件齐全变成就绪")
        clickSettings()
        check(settingsVisits==3 && speech.starts==recordings, "启动失败可前往 AI 设置重试，不会录音")
        m.preparingService = true
        m.serviceStartFailed = false
        spin(0.12)
        check(screen.surfaces.isEmpty && speech.starts==recordings && ACPRewriter.availabilityChecks == checks,
              "在设置里重新准备，练习不录音不重复检查")
        m.preparingService = false
        spin(0.11)
        check(screen.surfaces.count==1 && speech.starts==recordings && ACPRewriter.availabilityChecks==checks+1,
              "准备结束自动复查，等待用户手动开始练习")
        (NSApp as? InputHarnessApp)?.eventTarget = nil
    }
}


func hiddenPrivacy(_ path:URL) {
    let replacement = "能请你把会议纪要发给我吗？谢谢！"
    let tasks = #"["周三前交付图标","周五完成验收","下周一发布新版日历"]"#
    let hidden = { NotificationCenter.default.post(name:.workspaceHidden,object:nil); spin(0.09) }
    let m = SettingsModel()
    m.longPress = 0.02
    func press(_ view:Capture) {
        view.surfaces.first?.receive?(.down(nil,.keyboard(49)))
        spin(0.06)
        SpeechEngine.latest?.onPartial?("本次临时内容")
    }
    for scene in [PracticeScene.typing,.rewrite,.summary] {
        let state = PageState(), progress = OnboardingProgress(start:.practice)
        state.scene = scene
        state.device = .trackpad
        var page:Capture? = Capture(InteractiveHost(state:state,settings:m,progress:progress),path)
        let speech = SpeechEngine.latest!
        page?.surfaces.first?.receive?(.down(nil,.keyboard(49)))
        hidden()
        check(speech.starts==0,"关窗排队时尚未开始收音")
        press(page!)
        check(speech.isRunning,"关窗前收音")
        hidden()
        check(!speech.isRunning && speech.onPartial==nil && speech.onLevel==nil && speech.onAutoEnd==nil && speech.onError==nil,
              "窗口隐藏直接清理收音及回调")
        press(page!)
        page?.surfaces.first?.receive?(.up)
        let stale = speech.finished
        hidden()
        let calls = ACPRewriter.calls
        stale?(scene.prompt)
        check(progress.completed.isEmpty && calls==ACPRewriter.calls,"关窗后识别结果不生效")
        if scene.ai {
            press(page!)
            page?.surfaces.first?.receive?(.up)
            speech.finished?(scene.prompt)
            let service = ACPRewriter.latest!
            hidden()
            check(service.cancelled,"关窗后 AI 取消")
            service.completion?(.success(scene == .rewrite ? replacement : tasks))
            check(progress.completed.isEmpty,"关窗后无 AI 回写")
        }
        press(page!)
        page?.surfaces.first?.receive?(.up)
        speech.finished?(scene == .typing ? "本次临时草稿" : scene.prompt)
        if scene.ai { ACPRewriter.latest?.completion?(.success(scene == .rewrite ? replacement : tasks)) }
        spin(0.7)
        check(progress.completed==[scene] && page?.surfaces.isEmpty==true,"临时结果已显示")
        hidden()
        check(page?.surfaces.count==1 && !speech.isRunning,"隐藏时卸载临时结果且恢复未按住态")
        page?.save("hidden-\(scene.rawValue)")
        let step = progress.step, device = state.device, lesson = state.scene
        page = nil
        let restored = PageState(), nextProgress = OnboardingProgress(start:step)
        restored.scene = lesson
        restored.device = device
        let fresh = Capture(InteractiveHost(state:restored,settings:m,progress:nextProgress),path)
        let current = SpeechEngine.latest!
        check(current !== speech && current.starts==0 && fresh.surfaces.count==1 && nextProgress.completed.isEmpty,"只用页面、设备、场景重开")
        check(restored.scene == scene && restored.device == .trackpad && nextProgress.step == .practice,"重开到同一练习")
        fresh.save("reopen-\(scene.rawValue)")
        press(fresh)
        check(current.isRunning,"重开可主动重试")
        hidden()
    }
}
