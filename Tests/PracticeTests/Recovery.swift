import Cocoa
import SwiftUI

// Capture only the product view hosted in our own nonactivating test window.
// The process has no real Settings, SpeechEngine, ACP adapter or permission API.
func recoveryEvidence(_ directory:URL) {
    let frames = directory.appendingPathComponent("frames")
    try! FileManager.default.createDirectory(at:frames,withIntermediateDirectories:true)
    let prior = (AIAgentSelector.effective,AIAgentSelector.available,ACPRewriter.availability)
    let aiCalls = ACPRewriter.calls, checks = ACPRewriter.availabilityChecks
    AIAgentSelector.effective = .codex
    AIAgentSelector.available = true
    typealias Reply = (Result<Void,Error>) -> Void
    var provide: Reply?
    ACPRewriter.availability = { agent, callback in
        check(agent == .codex && provide == nil,"只为当前服务检查一次")
        provide = callback
    }
    defer {
        (AIAgentSelector.effective,AIAgentSelector.available,ACPRewriter.availability) = prior
        SpeechEngine.observeStart = nil
        (NSApp as? InputHarnessApp)?.eventTarget = nil
    }

    let model = SettingsModel(), progress = OnboardingProgress(start:.practice)
    model.serviceStarting = true
    model.longPress = 0.5
    let layout = OnboardingLayout(height:600).stage(.rewrite,.mouse)
    let pointer = CGPoint(x:93+layout.marker.x,y:148+layout.marker.y)
    var settings = 0, skipped = 0, starts = 0, callbacks = 0
    var mark: ((String) -> Void)?
    let ui = OnboardingView(m:model,progress:progress,scene:.constant(.rewrite),device:.constant(.mouse),
                            finish:{ skipped += 1 },connectAI:{
        settings += 1
        mark?("settings.callback")
    })
    // Take the dark stills separately. The timed test follows a single window
    // and a single practice model throughout the retry.
    do {
        let sample = SettingsModel()
        sample.serviceStarting = true
        let page = OnboardingView(m:sample,progress:OnboardingProgress(start:.practice),
                                  scene:.constant(.rewrite),device:.constant(.mouse),finish:{},connectAI:{})
        let dark = Capture(page,directory,dark:true,width:880,height:600)
        dark.save("small-dark-local-starting")
        sample.serviceStartFailed = true
        sample.serviceStarting = false
        spin(0.1)
        dark.save("small-dark-local-start-failed")
        check(dark.surfaces.isEmpty && SpeechEngine.latest?.starts == 0,"深色小窗启动失败没有触发区")
    }
    let view = Capture(ui,frames,width:880,height:600)
    guard let speech = SpeechEngine.latest, let win = view.window as? TestWindow else {
        check(false,"创建独立练习面板"); return
    }
    view.openForClicks()
    check(win.alphaValue == 0 && win.frame.maxX < 0 && win.frame.maxY < 0,"不可见的屏外测试面板")
    let number = win.windowNumber
    var trace = [[String:Any]](), events = [[String:Any]]()
    var phase = "starting"
    let origin = CACurrentMediaTime()
    func elapsed() -> Double { CACurrentMediaTime()-origin }
    func snapshot(_ action:String) -> [String:Any] {
        ["t":elapsed(),"action":action,"phase":phase,"window":number,
         "surfaceCount":view.surfaces.count,"firstResponderIsSurface":win.firstResponder is PracticeHold.Surface,
         "serviceStarting":model.serviceStarting,"serviceStartFailed":model.serviceStartFailed,
         "settingsVisits":settings,"availabilityChecks":ACPRewriter.availabilityChecks-checks,
         "speechStarts":starts,"running":speech.isRunning,"mockPartials":callbacks,
         "modelCalls":ACPRewriter.calls-aiCalls,"completed":progress.completed.count]
    }
    mark = { events.append(snapshot($0)) }
    SpeechEngine.observeStart = { starts += 1; mark?("speech.start") }
    win.localInput = { event in
        let code:String
        switch event.type {
        case .keyDown: code = "key.down"
        case .keyUp: code = "key.up"
        case .leftMouseDown: code = "left.down"
        case .leftMouseUp: code = "left.up"
        case .rightMouseDown: code = "right.down"
        case .rightMouseUp: code = "right.up"
        default: return
        }
        var row = snapshot(code)
        row["source"] = "TestWindow.sendEvent"
        if event.type == .keyUp || event.type == .keyDown {
            row["keyCode"] = Int(event.keyCode)
        } else {
            let point = view.host.convert(event.locationInWindow,from:nil)
            row["x"] = point.x; row["y"] = point.y
        }
        events.append(row)
    }
    defer { win.localInput = nil; mark = nil }

    var safe = true
    func record() {
        let name = String(format:"frame-%04d",trace.count)
        var row = snapshot("frame")
        row["file"] = "frames/"+name+".png"
        if phase == "starting" || phase == "failed" || phase == "recheck" {
            safe = safe && view.surfaces.isEmpty && starts == 0 && !speech.isRunning
        }
        safe = safe && win.windowNumber == number && speech === SpeechEngine.latest &&
               ACPRewriter.calls == aiCalls && progress.completed.isEmpty && skipped == 0
        autoreleasepool { view.save(name) }
        trace.append(row)
    }
    // Use elapsed monotonic time, not the nominal frame rate, to drive capture.
    func show(_ duration:Double) {
        let end = elapsed()+duration
        while elapsed()<end {
            let next = min(end,elapsed()+1.0/20)
            record()
            spin(max(0.001,next-elapsed()))
        }
    }
    func key(_ code:UInt16, _ press:Bool) {
        let text = code == 49 ? " " : code == 36 ? "\r" : "\u{1b}"
        let event = NSEvent.keyEvent(with:press ? .keyDown : .keyUp,location:.zero,modifierFlags:[],
            timestamp:CACurrentMediaTime(),windowNumber:number,context:nil,characters:text,
            charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
        precondition(event.window === win)
        win.sendEvent(event)
    }
    func right(_ press:Bool) {
        win.sendEvent(view.mouse(press ? .rightMouseDown : .rightMouseUp,at:pointer))
    }
    func testBlocked() {
        let label = phase
        check(view.surfaces.isEmpty && provide == nil && !speech.isRunning,"\(label) 无练习输入层")
        for code:UInt16 in [49,36,0] {
            let start = elapsed()
            if code == 0 { right(true) } else { key(code,true) }
            show(model.longPress+0.11)
            if code == 0 { right(false) } else { key(code,false) }
            show(0.07)
            check(elapsed()-start > model.longPress && view.surfaces.isEmpty && !speech.isRunning &&
                  starts == 0 && settings == 0 && provide == nil,"\(label) 拒绝按住 \(code)，没有收音")
        }
    }

    show(0.18)
    testBlocked()
    model.serviceStartFailed = true
    model.serviceStarting = false
    phase = "failed"
    mark?("fixture.startFailed")
    show(0.21)
    testBlocked()
    mark?("settings.click")
    view.click(485,388) { show(0.13) }
    show(0.22)
    check(settings == 1 && model.serviceStartFailed && starts == 0 && provide == nil,"点击设置只发出一个跳转回调")
    // No fake settings screen. The test changes the same published values the
    // settings route would change on the user's explicit request and success.
    model.serviceStarting = true
    model.serviceStartFailed = false
    phase = "recheck"
    mark?("fixture.manualRetry")
    show(0.71)
    check(view.surfaces.isEmpty && starts == 0 && provide == nil,"手动重试仍保持静音")
    model.serviceStarting = false
    mark?("fixture.started")
    show(0.25)
    check(provide != nil && view.surfaces.isEmpty && starts == 0,"等待独立可用性复查时继续阻止输入")
    provide?(.success(()))
    provide = nil
    phase = "ready"
    mark?("fixture.available")
    show(0.92)
    check(view.surfaces.count == 1 && starts == 0 && !speech.isRunning &&
          ACPRewriter.availabilityChecks == checks+1,"复查成功后超过阈值仍不自动开始")
    guard let surface = view.surfaces.first else { check(false,"恢复后缺少原生练习输入层"); return }
    let rect = view.host.convert(surface.bounds,from:surface)
    check(rect == CGRect(x:93,y:148,width:695,height:338) && layout.target.contains(layout.marker),
          "阻止和恢复使用相同位置 \(rect)")
    phase = "hold"
    right(true)
    show(0.26)
    check(starts == 0 && !speech.isRunning,"主动按住尚未达到阈值")
    show(0.39)
    check(starts == 1 && speech.starts == 1 && speech.isRunning && speech.onPartial != nil,"主动按住后启动语音替身")
    phase = "listening"
    if let partial = speech.onPartial {
        callbacks += 1
        speech.onLevel?(0.6)
        partial(PracticeScene.rewrite.prompt)
        mark?("fixture.partial")
    }
    show(0.92)
    check(view.find(view.host,PracticeCancelPointer.Region.self) != nil && callbacks == 1,"收到替身回调并显示取消")
    key(53,true)
    key(53,false)
    right(false)
    phase = "cancelled"
    show(0.88)
    check(!speech.isRunning && starts == 1 && speech.onPartial == nil && speech.finished == nil &&
          view.find(view.host,PracticeCancelPointer.Region.self) == nil,"Esc 后松开不提交，取消收音且不再响应")
    check(safe && ACPRewriter.calls == aiCalls && settings == 1 && progress.completed.isEmpty,
          "全程无模型请求、错报完成或自动开始，始终为同一个测试窗口")
    mark?("verified.cancelled")
    func write(_ name:String,_ value:Any) {
        let data = try! JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.prettyPrinted])
        try! data.write(to:directory.appendingPathComponent(name))
    }
    write("trace.json",trace)
    write("events.json",events)
    write("window.json",["width":880,"height":600,"holdThreshold":model.longPress,"window":number,
                          "engine":"offline-double","model":"offline-double","source":"NSHostingView.cacheDisplay"])
    print("Recovery · \(trace.count) frames · \(events.count) events · \(String(format:"%.3f",elapsed())) s")
}
