// Measure only the test window. Events go to this process, never to the global event stream.
import Cocoa
import SwiftUI

extension Capture {
    func find<T:NSView>(_ root:NSView, _ type:T.Type) -> T? {
        if let result = root as? T { return result }
        return root.subviews.lazy.compactMap { self.find($0,type) }.first
    }

    func openForClicks() {
        (NSApp as? InputHarnessApp)?.eventTarget = window
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x:-10000,y:-10000))
        window.orderBack(nil)
        spin(0.08)
    }

    func mouse(_ type:NSEvent.EventType, at point:CGPoint, delay:Double = 0) -> NSEvent {
        let location = host.convert(point,to:nil)
        (window as! TestWindow).localPointer = location
        let event = NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:CACurrentMediaTime()+delay,
                                       windowNumber:window.windowNumber,context:nil,eventNumber:4,clickCount:1,
                                       pressure:type == .leftMouseUp || type == .rightMouseUp ? 0 : 1)!
        precondition(event.window === window && host.bounds.contains(point))
        return event
    }

    func click(_ x:CGFloat, _ y:CGFloat, whilePressed:(() -> Void)? = nil) {
        let point = CGPoint(x:x,y:y)
        let timeout = DispatchWorkItem { print("FAIL 窗口局部点击超时"); exit(3) }
        DispatchQueue.global().asyncAfter(deadline:.now()+4,execute:timeout)
        defer { timeout.cancel() }
        // Button tracking may consume the release synchronously. Queue it first,
        // but keep its timestamp after the press, then drain any leftover event.
        let down = mouse(.leftMouseDown,at:point)
        NSApp.postEvent(mouse(.leftMouseUp,at:point,delay:0.035),atStart:false)
        NSApp.sendEvent(down)
        whilePressed?()
        if let queued = NSApp.nextEvent(matching:.leftMouseUp,until:.distantPast,inMode:.default,dequeue:true),
           queued.window === window { NSApp.sendEvent(queued) }
        if whilePressed == nil { spin(0.20) }
    }

    func record(_ name:String, fallback:Bool = false) {
        save(name)
        guard let scroll = find(host,NSScrollView.self), let content = scroll.documentView else {
            check(false,"缺失引导滚动容器 \(name)"); return
        }
        let viewport = scroll.contentView.bounds
        let document = content.frame.size
        if fallback {
            check(document.height > viewport.height,"过矮的视口仍能滚动 \(name)")
        } else {
            check(document.width <= viewport.width + 0.5 && document.height <= viewport.height + 0.5 &&
                  abs(viewport.minX) < 0.5 && abs(viewport.minY) < 0.5,"完整首屏 \(name) \(viewport) \(document)")
        }
        var values:[String:CGRect] = ["window":host.bounds,"viewport":host.convert(scroll.bounds,from:scroll),
                                        "document":content.frame]
        if let area = surfaces.first {
            values["stage"] = host.convert(area.bounds,from:area)
        }
        if let cancel = find(host,PracticeCancelPointer.Region.self) {
            let r = host.convert(cancel.bounds,from:cancel)
            check(host.bounds.contains(r) && r.height >= 38 && r.minY > (values["stage"]?.maxY ?? 0),
                  "取消按钮独立可见 \(name) \(r)")
            values["cancel"] = r
        }
        let data = try! JSONEncoder().encode(values)
        try! data.write(to:directory.appendingPathComponent(name+".json"))
    }
}

func onboardingFit(_ path:URL, replacement:String, tasks:String) {
    let previous = AIAgentSelector.effective
    defer {
        AIAgentSelector.effective = previous
        (NSApp as? InputHarnessApp)?.eventTarget = nil
    }
    let scenes = PracticeScene.allCases
    func folder(_ name:String) -> URL {
        let directory = path.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        return directory
    }
    check(PracticeDevice.trackpad.hold(ai:true) == "双指按住","AI 目标提示使用双指按住")
    check(PracticeScene.rewrite.instruction(.trackpad) == "双指按住输入框，说「改得更礼貌」","改写标题完整")
    check(PracticeScene.summary.instruction(.trackpad) == "双指按住选中的文字，说「提取待办」","提取标题完整")
    for dark in [false,true] {
        let directory = folder(dark ? "dark" : "light")
        let m = SettingsModel()
        let state = OnboardingProgress()
        let layout = OnboardingLayout(height:600)
        var finished = 0
        var settings = 0
        func screen(_ progress:OnboardingProgress, _ scene:PracticeScene = .window) -> Capture {
            let view = OnboardingView(m:m,progress:progress,scene:.constant(scene),device:.constant(.trackpad),
                                      finish:{ finished += 1 },connectAI:{ settings += 1 },openSettings:{})
            let screen = Capture(view,directory,dark:dark,width:880,height:600)
            screen.openForClicks()
            return screen
        }
        m.axTrusted = false
        m.micStatus = .notDetermined
        m.speechStatus = .notDetermined
        let intro = screen(state)
        intro.record("intro-entry")
        spin(0.84)
        intro.record("intro")
        intro.click(440,540)
        check(state.step == .way && finished == 0,"小窗欢迎页居中继续进入选择用法")
        intro.record("way")
        // 默认选的是说话：回车继续
        let enter = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[], timestamp:CACurrentMediaTime(),
                                     windowNumber:intro.window.windowNumber, context:nil, characters:"\r",
                                     charactersIgnoringModifiers:"\r", isARepeat:false, keyCode:36)!
        _ = intro.window.performKeyEquivalent(with:enter)
        spin(0.18)
        check(state.step == .permissions && finished == 0,"选择用法页回车进入权限页")
        intro.record("permissions")
        m.micStatus = .denied
        m.speechStatus = .denied
        spin(0.08)
        intro.record("denied")
        intro.click(490,542)
        check(state.step == .permissions,"未授权时不能进入练习")
        m.micStatus = .authorized
        m.speechStatus = .authorized
        spin(0.08)
        intro.record("ready")
        intro.click(490,542)
        spin(0.18)
        check(state.step == .practice && SpeechEngine.latest?.starts == 0,"仅有两项语音权限即可进入，保持静音")
        intro.click(440,521)
        check(state.step == .finish,"当前首屏可以跳过练习")
        intro.record("finish-no-ax")
        m.axTrusted = true
        spin(0.08)
        intro.record("finish")
        intro.click(440,530)
        check(finished == 1,"首屏进入概览")
        intro.window.orderOut(nil)

        m.longPress = 0.1
        for (i,scene) in scenes.enumerated() {
            AIAgentSelector.effective = .codex
            let progress = OnboardingProgress(start:.practice)
            progress.completed = Set(scenes.prefix(i))
            let page = screen(progress,scene)
            let stage = layout.stage(scene,.trackpad)
            page.record("idle\(i)")
            guard let surface = page.surfaces.first, let speech = SpeechEngine.latest else {
                check(false,"练习入口 \(scene)"); continue
            }
            let rect = page.host.convert(surface.bounds,from:surface)
            check(abs(rect.midX-440) <= 1 && abs(rect.minY-148) <= 1 && rect.size == stage.size,
                  "桌面原生尺寸与居中位置 \(rect)")
            let point = CGPoint(x:rect.minX+stage.marker.x,y:rect.minY+stage.marker.y)
            func speak(_ suffix:String = "") {
                NSApp.sendEvent(page.mouse(scene.ai ? .rightMouseDown : .leftMouseDown,at:point))
                spin(0.15)
                check(speech.isRunning,"点击标记命中 \(scene) \(point)")
                speech.onLevel?(0.8)
                speech.onPartial?(scene.prompt)
                spin(0.06)
                if suffix.isEmpty { page.record("hold\(i)") }
                NSApp.sendEvent(page.mouse(scene.ai ? .rightMouseUp : .leftMouseUp,at:point))
                check(!speech.isRunning,"松手停止 \(scene)")
                speech.finished?(scene.prompt)
                spin(0.08)
            }
            speak()
            if scene.ai {
                page.record("waiting\(i)")
                if scene == .rewrite {
                    guard let pending = ACPRewriter.latest else { check(false,"进入等待"); continue }
                    page.click(440,520)
                    check(pending.cancelled && !progress.completed.contains(scene),"小窗取消按钮实际撤销 AI 请求")
                    page.record("cancel-after")
                    speak("失败")
                    ACPRewriter.latest?.completion?(.failure(PracticeError()))
                    spin(0.1)
                    page.record("error")
                    check(!progress.completed.contains(scene),"失败不会错误完成")
                    speak("再练")
                }
                ACPRewriter.latest?.completion?(.success(scene == .rewrite ? replacement : tasks))
            }
            spin(0.7)
            page.record("done\(i)")
            check(progress.completed.contains(scene),"小窗识别结果 \(scene)")
            if scene == .summary {
                page.click(500,520)
                check(finished == 2,"最后一步完成可点")
            }
        }
        m.preparingService = true
        let blocked = screen(OnboardingProgress(start:.practice),.rewrite)
        blocked.record("preparing")
        m.preparingService = false
        m.preparationFailed = true
        spin(0.08)
        blocked.record("failed")
        blocked.click(485,388)
        check(settings == 1 && blocked.surfaces.isEmpty,"小窗前往设置重试，不启动收音")
    }

    let sizes = folder("sizes")
    AIAgentSelector.effective = .pi
    let service = SettingsModel()
    service.rewriteAgent = "pi"
    for (w,h) in [(880,580),(880,600),(880,601),(880,620),(960,640),(1060,660),(880,679),(880,680),(1060,600),(1060,680),(1060,740)] {
        let width = CGFloat(w), height = CGFloat(h)
        let state = OnboardingProgress(start:.practice)
        let view = OnboardingView(m:service,progress:state,scene:.constant(.summary),device:.constant(.mouse),finish:{},connectAI:{})
        let screen = Capture(view,sizes,width:width,height:height)
        screen.record("pi-\(w)x\(h)",fallback:h < 600)
        let layout = OnboardingLayout(height:height).stage(.summary,.mouse)
        check(screen.surfaces.first?.bounds.size == layout.size,"鼠标练习画布 \(w)×\(h)")
        check(layout.target.contains(layout.marker) && CGRect(origin:.zero,size:layout.size).contains(layout.target),
              "高亮区和标记都在桌面内 \(w)×\(h)")
    }
    let progress = OnboardingProgress(start:.practice)
    let view = OnboardingView(m:service,progress:progress,scene:.constant(.summary),device:.constant(.mouse),finish:{},connectAI:{})
    let screen = Capture(view,sizes,width:880,height:680,resizable:true)
    guard let initial = screen.surfaces.first, let scroll = screen.find(screen.host,NSScrollView.self) else {
        check(false,"连续调整窗口的检查入口"); return
    }
    var report:[[String:CGFloat]] = []
    var last = initial.bounds.size
    for height in stride(from:CGFloat(680),through:600,by:-1) {
        screen.window.setContentSize(NSSize(width:880,height:height))
        spin(0.035)
        screen.host.layoutSubtreeIfNeeded()
        let frame = screen.host.convert(initial.bounds,from:initial)
        let expected = OnboardingLayout(height:height).stage(.summary,.mouse)
        guard let document = scroll.documentView else { check(false,"连续调整窗口的文档"); return }
        let viewport = scroll.contentView.bounds
        check(screen.host.bounds.height == height && screen.surfaces.first === initial &&
              frame.size == expected.size && frame.height <= last.height && frame.width <= last.width &&
              document.frame.height <= viewport.height + 0.5 && document.frame.width <= viewport.width + 0.5 &&
              viewport.origin == .zero && SpeechEngine.latest?.starts == 0,"整点尺寸变化 \(height) · \(frame)")
        report.append(["height":height,"stageWidth":frame.width,"stageHeight":frame.height,"stageY":frame.minY,
                       "viewportHeight":viewport.height,"documentHeight":document.frame.height])
        last = frame.size
    }
    try! JSONEncoder().encode(report).write(to:sizes.appendingPathComponent("resize.json"))
    for dark in [false,true] {
        for small in [false,true] {
            let variant = (small ? "small-" : "") + (dark ? "dark" : "light")
            completionControls(folder("end/"+variant),dark:dark,small:small)
        }
    }
}

private func completionControls(_ directory:URL, dark:Bool, small:Bool) {
    let model = SettingsModel()
    let progress = OnboardingProgress()
    progress.step = .finish
    let previous = AX.isTrusted
    AX.isTrusted = false
    model.axTrusted = false
    var requests = 0, overview = 0, general = 0
    var panes:[String] = []
    AX.onRequest = { requests += 1 }
    AIPermissions.onOpen = { panes.append($0) }
    model.onRefresh = { [weak model] in model?.axTrusted = AX.isTrusted }
    defer {
        AX.isTrusted = previous
        AX.onRequest = nil
        AIPermissions.onOpen = nil
        (NSApp as? InputHarnessApp)?.eventTarget = nil
    }
    let view = OnboardingView(m:model,progress:progress,scene:.constant(.window),device:.constant(.trackpad),
                              finish:{ overview += 1 },connectAI:{},openSettings:{ general += 1 })
    let cx:CGFloat = small ? 440 : 530
    let cy:CGFloat = small ? 529 : 580
    let screen = Capture(view,directory,dark:dark,width:cx*2,height:small ? 600 : 680)
    screen.openForClicks()
    func checkReturn() {
        let prior = (overview,general,requests,panes.count,model.enabled,model.axTrusted)
        let enter = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:CACurrentMediaTime(),
                                     windowNumber:screen.window.windowNumber,context:nil,characters:"\r",
                                     charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
        let handled = screen.window.performKeyEquivalent(with:enter)
        spin(0.18)
        check(handled && (overview-1,general,requests,panes.count,model.enabled,model.axTrusted) == prior,
              "回车始终进入概览，不会请求授权或恢复")
    }
    screen.record("missing")
    check(requests == 0 && panes.isEmpty,"进入结束页不请求授权")
    checkReturn()
    screen.click(cx-70,cy)
    check(requests == 1 && panes == ["Privacy_Accessibility"] && overview == 1 && general == 0,
          "只有手动点击才走辅助功能入口")

    func reactivate() {
        NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
        spin(0.12)
    }
    reactivate()
    check(!model.axTrusted && progress.step == .finish && overview == 1 && requests == 1,
          "返回仍未授权时不再次请求、不自动跳页")
    AX.isTrusted = true
    reactivate()
    screen.record("granted")
    check(model.axTrusted && progress.step == .finish && overview == 1 && requests == 1 && panes.count == 1,
          "系统设置返回后只刷新已授权状态")
    screen.click(cx,cy)
    check(overview == 2,"已授权时主操作居中")
    checkReturn()
    model.enabled = false
    spin(0.08)
    screen.record("paused")
    checkReturn()
    model.axTrusted = false
    AX.isTrusted = false
    spin(0.08)
    screen.record("paused-missing")
    screen.click(cx-70,cy)
    check(!model.enabled && general == 1 && requests == 1 && panes.count == 1,"暂停优先，前往通用设置且保持暂停")
    screen.click(cx+70,cy)
    check(overview == 5 && !model.enabled,"暂停后也能进入概览")
    let y:CGFloat = small ? 284 : 329
    screen.click(cx+110,y)
    check(overview == 6,"菜单示意图的主窗口入口")
    screen.click(cx+103,y+38)
    check(general == 2,"菜单示意图的设置入口")
    screen.click(cx+220,y)
    screen.click(cx+152,y+38)
    check(overview == 7 && general == 3,"演示菜单两行空白区均可点")
    checkReturn()
}

// Actual in-window buttons, isolated permission providers. Events stay in our application.
func permissionActions(_ directory: URL) {
    for dark in [false,true] {
        for small in [false,true] {
            let name = (small ? "small-" : "") + (dark ? "dark" : "light")
            let folder = directory.appendingPathComponent(name)
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let m = SettingsModel()
            let progress = OnboardingProgress()
            var requests = [String](), panes = [String](), finished = 0
            let previous = AX.isTrusted
            AX.isTrusted = false
            m.axTrusted = false
            AVCaptureDevice.state = .notDetermined
            SFSpeechRecognizer.state = .notDetermined
            m.micStatus = .notDetermined
            m.speechStatus = .notDetermined
            m.onRefresh = { [weak m] in
                m?.micStatus = AVCaptureDevice.state
                m?.speechStatus = SFSpeechRecognizer.state
            }
            AVCaptureDevice.request = { requests.append("microphone") }
            SFSpeechRecognizer.request = { requests.append("speech") }
            AIPermissions.onOpen = { panes.append($0) }
            defer {
                AX.isTrusted = previous
                AIPermissions.onOpen = nil
                AVCaptureDevice.request = nil
                SFSpeechRecognizer.request = nil
                AVCaptureDevice.state = .authorized
                SFSpeechRecognizer.state = .authorized
                (NSApp as? InputHarnessApp)?.eventTarget = nil
            }
            let view = OnboardingView(m:m,progress:progress,scene:.constant(.window),device:.constant(.trackpad),
                                      finish:{ finished += 1 },connectAI:{},openSettings:{})
            let cx: CGFloat = small ? 440 : 530
            let mic: CGFloat = small ? 220 : 263
            let next: CGFloat = small ? 542 : 589
            let screen = Capture(view,folder,dark:dark,width:cx*2,height:small ? 600 : 680)
            screen.openForClicks()
            func pressReturn() {
                let enter = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[], timestamp:CACurrentMediaTime(),
                                             windowNumber:screen.window.windowNumber, context:nil, characters:"\r",
                                             charactersIgnoringModifiers:"\r", isARepeat:false, keyCode:36)!
                _ = screen.window.performKeyEquivalent(with:enter)
                spin(0.18)
            }
            func refresh() {
                NotificationCenter.default.post(name:NSApplication.didBecomeActiveNotification,object:NSApp)
                spin(0.16)
            }
            pressReturn()
            check(progress.step == .way && finished == 0, "欢迎页回车先进入选择用法")
            pressReturn()
            check(progress.step == .permissions && m.way == .speak && finished == 0, "默认选的是说话，回车只进入权限设置")
            screen.click(2*cx-90,small ? 25 : 31)
            screen.click(cx+48,next)
            pressReturn()
            check(requests.isEmpty && panes.isEmpty && progress.step == .permissions && finished == 0,
                  "权限页右上角、开始练习、回车均不能跳过授权或代为申请")
            screen.click(cx+257,mic)
            check(requests == ["microphone"] && panes.isEmpty, "只请求麦克风")
            screen.click(cx+257,mic+103)
            check(requests == ["microphone","speech"] && panes.isEmpty, "语音识别单独请求")
            AVCaptureDevice.state = .denied
            SFSpeechRecognizer.state = .restricted
            refresh()
            screen.save("denied")
            screen.click(cx+257,mic)
            check(panes == ["Privacy_Microphone"] && requests.count == 2, "拒绝麦克风后只指向对应设置")
            screen.click(cx+257,mic+103)
            check(panes == ["Privacy_Microphone","Privacy_SpeechRecognition"] && requests.count == 2,
                  "受限语音识别只指向对应设置")
            AVCaptureDevice.state = .authorized
            SFSpeechRecognizer.state = .denied
            refresh()
            screen.click(cx+257,mic)
            screen.click(cx+48,next)
            check(progress.step == .permissions && requests.count == 2 && panes.count == 2, "只获准一项不能开始")
            screen.click(cx+257,mic+103)
            check(panes.count == 3 && panes.last == "Privacy_SpeechRecognition", "拒绝语音识别后只指向对应设置")
            SFSpeechRecognizer.state = .authorized
            refresh()
            check(progress.step == .permissions && finished == 0 && requests.count == 2 && panes.count == 3,
                  "恢复权限后不自动进入练习或重复申请")
            screen.save("ready")
            screen.click(cx+48,next)
            check(progress.step == .practice && finished == 0 && !m.axTrusted &&
                  !SpeechEngine.shared.isRunning && SpeechEngine.latest?.isRunning != true,
                  "未开辅助功能时仍能手动开始练习且不自动录音")
            progress.step = .finish
            spin(0.12)
            AVCaptureDevice.state = .denied
            refresh()
            pressReturn()
            check(progress.step == .permissions && finished == 0, "结束页撤销必要权限后不能用回车完成引导")
            screen.click(cx-60,next)
            check(progress.step == .way && finished == 0, "首次权限页上一步只回到选择用法")
            AVCaptureDevice.state = .authorized
            refresh()
            pressReturn()
            check(progress.step == .permissions && requests.count == 2, "已授权时继续仍能检查权限，不重复请求")
            pressReturn()
            check(progress.step == .practice && SpeechEngine.latest?.isRunning != true, "就绪时回车可进入练习，不会开麦")
            screen.window.orderOut(nil)
            m.micStatus = .denied
            let single = OnboardingProgress(start:.practice)
            let revisit = OnboardingView(m:m, progress:single, scene:.constant(.window), device:.constant(.trackpad),
                                         finish:{ finished += 1 }, connectAI:{}, practiceReturnTitle:"返回手势指南")
            let singleScreen = Capture(revisit,folder,dark:dark,width:cx*2,height:small ? 600 : 680)
            singleScreen.openForClicks()
            singleScreen.click(cx-60,next)
            check(finished == 1 && single.step == .permissions, "单练缺权限时可返回手势指南，不重走欢迎页")
            singleScreen.window.orderOut(nil)
            // 选了打字：没有麦克风权限也能开始练习，不会开麦
            m.aiInputMode = "typing"
            let typed = OnboardingProgress()
            typed.step = .permissions
            let typedView = OnboardingView(m:m, progress:typed, scene:.constant(.rewrite), device:.constant(.trackpad),
                                           finish:{ finished += 1 }, connectAI:{})
            let typedScreen = Capture(typedView,folder,dark:dark,width:cx*2,height:small ? 600 : 680)
            typedScreen.openForClicks()
            let starts = SpeechEngine.latest?.starts
            let enter = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[], timestamp:CACurrentMediaTime(),
                                         windowNumber:typedScreen.window.windowNumber, context:nil, characters:"\r",
                                         charactersIgnoringModifiers:"\r", isARepeat:false, keyCode:36)!
            _ = typedScreen.window.performKeyEquivalent(with:enter)
            spin(0.18)
            check(typed.step == .practice && m.micStatus == .denied && SpeechEngine.latest?.starts == starts,
                  "选了打字，没有麦克风权限也能开始练习，不会开麦")
            typedScreen.window.orderOut(nil)
            m.aiInputMode = "voice"
            print("permission-actions",name,requests,panes,progress.step)
        }
    }
}
