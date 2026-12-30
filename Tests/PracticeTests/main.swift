// See run.sh. Offline only: the controller, AppKit input view and renderer
// come from Sources, external services are replaced at the target boundary.
import AppKit
import SwiftUI

Conversations.host = ConversationDouble.shared
private var checks = 0
private var failures = 0
private let base = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/native14/practice")
private let native = base.appendingPathComponent("native")
private let motion = base.appendingPathComponent("motion")
private let scenes = PracticeScene.allCases
private let spoken = ["请把窗口靠左。","打开日历","周日一起去散步吧。","改得更礼貌","提取待办"]
private let replacement = "能请你把会议纪要发给我吗？谢谢！"
private let taskList = #"["周三前交付图标","周五完成验收","下周一发布新版日历"]"#

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    checks += 1
    if !cond() {
        failures += 1
        print("FAIL \(line) \(name)")
    }
}

func spin(_ seconds: TimeInterval) { RunLoop.main.run(until:Date().addingTimeInterval(seconds)) }
func suite(_ name: String,_ run: () -> Void) {
    let start = checks, failed = failures
    run()
    print("\(name) · \(checks-start) assertions · \(failures-failed) failures")
}

private func tests() {
    suite("输入框长按的偏好和可用条件") {
        for device in PracticeDevice.allCases {
            let model = SettingsModel()
            func block() -> GestureDisabled? { GestureDisabled.typingBlock(model, device: device) }
            model.voiceTyping = false
            model.fullscreenGestures = false
            for expected in [GestureDisabled.typing, .fullscreen] {
                let preview = GestureDisabled.reason(model, scene: .typing, device: device)
                check(block() == expected && block() == preview, "开关和预览指出相同的缺项")
                check(model.voiceTypingLongPress, "不清除已选择的输入框长按")
                preview?.enable(model)
                check(model.voiceTyping && model.fullscreenGestures == (expected == .fullscreen), "只补齐点选的条件")
            }
            check(block() == nil && GestureDisabled.reason(model, scene: .typing, device: device) == nil, "恢复后可直接试按")
            model.voiceTypingLongPress = false
            model.fullscreenGestures = false
            check(block() == nil && GestureDisabled.reason(model, scene: .typing, device: device) == .input, "未选时不提示补齐随航条件")
        }
    }
    suite("练习来源和跳过") {
        var returned = 0
        let full = OnboardingProgress(start:.intro)
        full.step = .practice
        full.endPractice { returned += 1 }
        check(returned==0 && full.step == .finish && full.completed.isEmpty,"完整引导跳过进入菜单说明，不捏造完成")
        for count in [0,scenes.count] {
            let single = OnboardingProgress(start:.practice)
            single.completed = Set(scenes.prefix(count))
            single.endPractice { returned += 1 }
            check(single.step != .finish && single.completed.count==count,"单练跳过和完成返回原入口")
        }
        check(returned==2,"两种单练返回各一次")
    }
    suite("练习口令的范围和保真度") {
        for (i,s) in scenes.enumerated() {
            check(s.accepts(spoken[i]),s.name)
            check(s.accepts(s.prompt),s.prompt)
            check(!s.accepts("\n \t 。！？"),"无内容")
            if s != .typing {
                for other in scenes where other != s { check(!s.accepts(other.prompt),"跨项 \(s) ← \(other)") }
                check(!s.accepts("不要"+s.prompt),"否定")
                check(!s.accepts(s.prompt+"，再关掉右边的窗口"),"复合动作")
                check(!s.accepts("帮我删除所有文档"),"拒绝外部动作")
            }
        }
        check(PracticeScene.rewrite.accepts("改的更礼貌"),"常见同音")
        check(PracticeScene.summary.accepts("帮我提取一下待办事项。"),"自然用语")
        check(PracticeScene.desktop.accepts("打开 Calendar"),"日历英文名")
        check(PracticeResult.validate("",for:.rewrite) == nil,"空改写")
        check(PracticeResult.validate(PracticeScene.draft,for:.rewrite) == nil,"原稿不算成功")
        check(PracticeResult.validate("我无法处理这项请求",for:.rewrite) == nil,"AI 拒答")
        check(PracticeResult.validate("抱歉，无法给您发送会议纪要。",for:.rewrite) == nil,"包含主题的拒答")
        check(PracticeResult.validate("会议纪要",for:.rewrite) == nil,"保留发送请求")
        check(PracticeResult.validate(#"["我不清楚"]"#,for:.summary) == nil,"未实际提取待办")
        check(PracticeResult.validate(#"["周一发布日历"]"#,for:.summary) == nil,"遗漏了图标交付和验收")
        check(PracticeResult.validate("{}",for:.summary) == nil,"错误结构")
        check(PracticeResult.validate(#"["一项","一项"]"#,for:.summary) == nil,"重复项")
        check(PracticeResult.validate("[]",for:.summary) == nil,"空待办")
        check(PracticeResult.validate(#"["https://example.org"]"#,for:.summary) == nil,"无外部链接")
        check(PracticeResult.validate(taskList,for:.summary) == .tasks(["周三前交付图标","周五完成验收","下周一发布新版日历"]),"按实际条目显示")
    }
    suite("最终识别与本地临时文本") {
        let session = PracticeSession(), progress = OnboardingProgress(start: .practice)
        let speech = SpeechEngine.latest!, calls = ACPRewriter.calls
        func submit(_ scene: PracticeScene, _ words: String, final: Bool) {
            session.press(scene, point: .zero, delay: 0.005, service: AIAgentSelector.effective) {
                progress.completed.insert($0)
            }
            spin(0.02)
            speech.onPartial?(scene.prompt)
            check(session.transcript == scene.prompt, "临时识别仍显示在练习中")
            session.release()
            speech.finishedResult?(words, final)
        }
        for s in scenes where s.ai {
            for (words, final) in [(s.prompt, false), (" \n ", true)] {
                submit(s, words, final: final)
                check(session.phase == .failed("只听到「\(s.prompt)」，请重新按住"), "缺少非空最终结果可重试")
                check(ACPRewriter.calls == calls && progress.completed.isEmpty, "临时或空白结果不外发、不通过")
            }
        }
        var returned = false
        progress.endPractice { returned = true }
        check(returned && progress.completed.isEmpty, "识别失败后可跳过，保留未完成状态")
        for s in scenes where !s.ai {
            session.cancel()
            submit(s, s.prompt, final: false)
            check(progress.completed.contains(s) && session.phase.result != nil, "本地练习保留临时文本兜底")
        }
        check(ACPRewriter.calls == calls, "本地识别不启动 AI")
    }
    suite("按住、松手和服务边界") {
        let session = PracticeSession(), progress = OnboardingProgress()
        let speech = SpeechEngine.latest!
        check(speech !== SpeechEngine.shared,"独立引擎")
        check(speech.starts == 0,"进入页不开麦")
        func down(_ scene: PracticeScene = .window,_ delay: TimeInterval = 0.005) {
            session.press(scene,point:.zero,delay:delay,service:AIAgentSelector.effective) { progress.completed.insert($0) }
        }
        func recognize(_ s: PracticeScene,_ words: String) {
            down(s); spin(0.021)
            speech.onLevel?(0.6)
            speech.onPartial?(words)
            check(session.phase == .listening && session.level == 0.6 && session.transcript == words,"真实反馈来自回调")
            session.release()
            check(!speech.isRunning && session.phase == .finishing,"松手关麦")
            speech.finished?(words)
        }
        down(.window,0.06); session.release(); spin(0.08)
        check(speech.starts == 0 && progress.completed.isEmpty,"短按不会录音或完成")
        down(.window,0.05); session.cancel(); spin(0.07)
        check(speech.starts == 0,"取消延迟录音")
        ConversationDouble.shared.isIdle = false
        down(); spin(0.02); check(!speech.isRunning && session.phase == .failed("请等当前语音操作结束后再试"),"全局会话正忙"); ConversationDouble.shared.isIdle = true
        Settings.shared.enabled = false
        down(); spin(0.02); check(!speech.isRunning && session.phase == .failed("全局手势已暂停，请恢复后再试"),"已暂停"); Settings.shared.enabled = true
        speech.isAuthorized = false
        down(); spin(0.02); check(!speech.isRunning,"权限撤销"); speech.isAuthorized = true
        speech.shouldFail = true
        down(); spin(0.02); check(!speech.isRunning && session.phase == .failed("测试错误"),"引擎启动失败"); speech.shouldFail = false
        recognize(.window,"靠右")
        check(session.phase.result == nil && progress.completed.isEmpty,"错误指令")
        recognize(.window,"")
        check(session.phase.result == nil && progress.completed.isEmpty,"空识别")
        down(); spin(0.02); speech.onError?("设备已断开")
        check(!speech.isRunning && session.phase == .failed("设备已断开"),"麦克风断开")
        down(); spin(0.02); speech.onPartial?("秘密")
        let old = speech.onPartial, oldAutoEnd = speech.onAutoEnd
        session.cancel()
        check(session.transcript.isEmpty && !speech.isRunning,"临时内容已清除")
        down(); spin(0.02); old?("迟到文本"); oldAutoEnd?()
        check(session.transcript.isEmpty && speech.isRunning,"迟到回调失效")
        session.release(); let staleFinish = speech.finished
        session.cancel()
        down(); spin(0.02); staleFinish?("靠左")
        check(progress.completed.isEmpty && speech.isRunning,"迟到最终结果失效")
        speech.onAutoEnd?()
        check(!speech.isRunning && session.phase == .failed("录音已中止，请重新按住"),"识别器提早结束不等于松手")
        session.cancel()
        AIAgentSelector.available = false
        down(.rewrite); spin(0.02); check(!speech.isRunning,"未连接 AI"); AIAgentSelector.available = true
        var usable = true
        func pressDuringChange() {
            session.press(.rewrite, point:.zero, delay:0.005, service:.codex, canUseAI:{ usable }) { _ in
                check(false, "不可用时意外完成 AI 练习")
            }
        }
        let priorStarts = speech.starts
        pressDuringChange()
        usable = false
        spin(0.02)
        check(!speech.isRunning && speech.starts == priorStarts, "按住后服务切换到预热不会收音")
        usable = true
        pressDuringChange()
        spin(0.02)
        session.release()
        usable = false
        speech.finished?("改得更礼貌")
        check(!speech.isRunning && ACPRewriter.calls == 0, "松手后确认启动失败，阻止迟到的识别结果外发")
        AIAgentSelector.effective = .kimi
        down(.summary); spin(0.02); check(!speech.isRunning,"未隔离的后端"); AIAgentSelector.effective = .codex
        recognize(.rewrite,"把桌面所有文件移到下载")
        check(ACPRewriter.calls == 0 && session.phase.result == nil,"非练习指令不发出")
        down(.rewrite); spin(0.02)
        speech.onPartial?("改得更礼貌"); speech.onAutoEnd?()
        check(session.phase == .awaitingRelease && ACPRewriter.calls==0,"识别提早完成不等于用户已松手")
        session.cancel()
        session.release()
        check(session.transcript.isEmpty && ACPRewriter.calls==0,"取消后松手不发送")
        down(.rewrite); spin(0.02)
        speech.onPartial?("改得更礼貌"); speech.onAutoEnd?()
        session.release()
        speech.finished?("改得。更礼貌！")
        check(session.phase == .processing && ACPRewriter.latest?.instruction=="改得更礼貌","仅在主动松手后发送口令文字")
        session.cancel()
        recognize(.rewrite,"改得更礼貌")
        let stale = ACPRewriter.latest!
        session.cancel(); stale.completion?(.success(replacement))
        check(stale.cancelled && progress.completed.isEmpty && session.transcript.isEmpty,"AI 请求作废")
        recognize(.summary,"提取待办")
        ACPRewriter.latest?.completion?(.success("not json"))
        check(session.phase.result == nil && progress.completed.isEmpty,"无效待办不算完成")
        recognize(.rewrite,"改得更礼貌")
        ACPRewriter.latest?.completion?(.failure(PracticeError()))
        check(session.phase.result == nil && progress.completed.isEmpty,"AI 失败不模拟结果")
        recognize(.rewrite,"改得更礼貌")
        AIAgentSelector.effective = .claude
        ACPRewriter.latest?.completion?(.success(replacement))
        check(session.phase.result == nil && progress.completed.isEmpty,"切换服务迟到回包")
        AIAgentSelector.effective = .codex
        recognize(.summary,"提取待办")
        ACPRewriter.latest?.completion?(.failure(ACPRewriteError.timeout(.codex,30)))
        check(session.phase == .failed("AI 响应超时，请重新练习"),"超时给出反馈")
        for (i,s) in scenes.enumerated() {
            session.cancel()
            recognize(s,spoken[i])
            check(speech.dictationMode == (s == .typing),"听写优化仅输入框")
            if s.ai {
                let client = ACPRewriter.latest!
                check(session.phase == .processing && !progress.completed.contains(s),"等待真实 AI")
                check(client.input == (s == .rewrite ? PracticeScene.draft : PracticeScene.mail),"只送明确的练习文本")
                check(client.instruction.hasPrefix(spoken[i]),"语音指令")
                check(client.service == .codex && client.timeout == 30,"后端和超时")
                client.completion?(.success(s == .rewrite ? replacement : taskList))
            }
            check(progress.completed.contains(s) && session.phase.result != nil,"练习 \(s)")
            if s == .typing { check(session.phase.result == .draft(spoken[i]),"听写保留原话") }
            if s == .rewrite {
                check(session.phase.result == .rewritten(replacement),"显示实际回包")
                session.undo(); check(session.phase.result == .undone,"撤销")
            }
            check(progress.next(after:s) == (i == scenes.count-1 ? nil : scenes[i+1]),"下一项")
        }
        session.cancel()
        check(SpeechEngine.shared.starts == 0,"不改共享引擎")

        // 打字这种用法：按够了出字条，不开麦克风；打完回车才交给 AI
        let typedProgress = OnboardingProgress()
        func hold(_ scene: PracticeScene) {
            session.cancel()
            session.press(scene, point:.zero, delay:0.005, service:.codex, typing:true) { typedProgress.completed.insert($0) }
        }
        let quiet = speech.starts, sentBefore = ACPRewriter.calls
        hold(.rewrite)
        check(session.phase == .holding && session.typed,"打字也要先按够")
        session.release()
        check(session.phase == .failed("再按久一点，等字条出来再松手"),"按得太短：提示等字条出来")
        hold(.rewrite); spin(0.02)
        check(session.phase == .typing && speech.starts == quiet && !speech.isRunning,"按够了出字条，不开麦克风")
        session.release()
        check(session.phase == .typing,"松手不结束：字条还在")
        session.submit("   ")
        check(session.phase == .typing && ACPRewriter.calls == sentBefore,"什么都没打按回车：接着打")
        session.submit("把桌面所有文件移到下载")
        check(session.phase == .failed("打的是「把桌面所有文件移到下载」，请试试「改得更礼貌」") && ACPRewriter.calls == sentBefore,"打的不是练习口令：不发出")
        hold(.rewrite); spin(0.02)
        session.submit("改得更礼貌")
        let typedClient = ACPRewriter.latest!
        check(session.phase == .processing && typedClient.input == PracticeScene.draft && typedClient.instruction.hasPrefix("改得更礼貌"),"打的口令和练习草稿交给 AI")
        typedClient.completion?(.success(replacement))
        check(session.phase.result == .rewritten(replacement) && typedProgress.completed == [.rewrite] && session.transcript == "改得更礼貌","打字完成练习")
        check(typedProgress.next(after:.rewrite,way:.type) == .summary,"打字只在 AI 的两个场景里找下一项")
        hold(.summary); spin(0.02)
        session.cancel()
        session.submit("提取待办")
        check(session.phase == .idle && ACPRewriter.latest === typedClient,"取消后回车不发送")
        hold(.summary); spin(0.02)
        session.submit("提取待办")
        ACPRewriter.latest!.completion?(.success(taskList))
        check(typedProgress.completed == [.rewrite,.summary] && typedProgress.next(after:.summary,way:.type) == nil,"两个场景都练完")
        // 打字只对 AI 的场景有意义：别的场景照旧是说话
        session.cancel()
        session.press(.window, point:.zero, delay:0.005, service:nil, typing:true) { _ in }
        spin(0.02)
        check(!session.typed && speech.isRunning,"窗口指令没有打字这种用法")
        session.cancel()
        AIAgentSelector.available = false
        hold(.rewrite); spin(0.02)
        check(session.phase == .failed("请先检查 AI 助手设置"),"打字同样先检查 AI 服务")
        AIAgentSelector.available = true
        check(SpeechEngine.shared.starts == 0,"打字不改共享引擎")
        check(PracticeScene.rewrite.instruction(.trackpad,way:.type) == "双指按住输入框，松手后打「改得更礼貌」回车","打字的改写标题")
        check(PracticeScene.summary.instruction(.mouse,way:.type) == "右键按住选中的文字，松手后打「提取待办」回车","打字的提取标题")
        check(PracticeScene.window.instruction(.trackpad,way:.type) == PracticeScene.window.instruction(.trackpad),"窗口指令的标题不随用法变")
        check(PracticeWay.type.scenes == [.rewrite,.summary] && PracticeWay.speak.scenes == PracticeScene.allCases,"打字只练 AI 的两个场景")
        check(PracticeWay(setting:"typing") == .type && PracticeWay(setting:"voice") == .speak && PracticeWay(setting:"") == .speak
              && PracticeWay.type.setting == "typing","和设置里存的字对应")
        // 示范动画：打字的按够了就松手，字一个一个出来，不画声波
        for compact in [false,true] {
            let layout = GestureLayout(scene:.rewrite,compact:compact,device:.trackpad,typing:true)
            let press = compact ? 1.0 : 1.13, speak = press + 0.5
            let holding = GesturePose.frame(.demo(0),at:press+0.2,layout:layout,delay:0.5,reduced:false)
            check(holding.ring != nil && !holding.typed,"打字示范：先按住")
            let mid = GesturePose.frame(.demo(0),at:speak+0.5,layout:layout,delay:0.5,reduced:false)
            check(mid.typed && mid.ring == nil && mid.level == nil && !mid.message.isEmpty && "改得更礼貌".hasPrefix(mid.message),"打字示范：松手后字一个一个出来（\(mid.message)）")
            let done = GesturePose.frame(.demo(0),at:speak+(compact ? 1.6 : 1.0),layout:layout,delay:0.5,reduced:false)
            check(done.message == (compact ? "改得更礼貌" : "回车") || done.message == "改得更礼貌","打字示范：打完")
            let end = GesturePose.frame(.demo(0),at:10,layout:layout,delay:0.5,reduced:true)
            check(end.progress == 1 && end.ring == nil && !end.typed,"打字示范：最后是结果")
            let voice = GesturePose.frame(.demo(0),at:speak+0.5,layout:GestureLayout(scene:.rewrite,compact:compact,device:.trackpad),delay:0.5,reduced:false)
            check(!voice.typed && voice.ring != nil && voice.level != nil,"说话示范照旧：按着说、有声波")
            let window = GesturePose.frame(.demo(0),at:speak+0.5,layout:GestureLayout(scene:.window,compact:compact,device:.trackpad,typing:true),delay:0.5,reduced:false)
            check(!window.typed && window.ring != nil,"窗口指令的示范不随用法变")
        }
    }
    suite("轨迹、热区、减弱动态和中断") {
        for scene in scenes {
            for device in PracticeDevice.allCases {
                for compact in [false,true] {
                    let layout = GestureLayout(scene:scene,compact:compact,device:device)
                    check(layout.target.contains(layout.marker),"热区 \(scene) \(device)")
                    check(layout.target.contains(layout.demoPoint),"演示落点 \(scene)")
                    check(CGRect(origin:.zero,size:layout.size).contains(layout.panel(progress:1)),"边界")
                    let start = GesturePose.frame(.demo(0),at:0,layout:layout,delay:0.5,reduced:true)
                    check(start.cursor == layout.demoPoint,"减弱动态光标不移动")
                    let end = GesturePose.frame(.demo(0),at:10,layout:layout,delay:0.5,reduced:true)
                    check(end.progress == 1 && end.ring == nil && end.cursor == nil,"最终状态")
                }
            }
        }
        let player = GesturePreviewPlayer(), layout = GestureLayout(scene:.window,compact:true,device:.mouse)
        let count = SpeechEngine.latest?.starts ?? 0, calls = ACPRewriter.calls
        func run(_ event: PracticeHold.Event, button: Bool = false) {
            player.handle(event,button:button,layout:layout,delay:0.15)
        }
        run(.down(.zero,.primary))
        check(player.feedback == "请按住窗口标题栏","错误位置")
        run(.down(layout.marker,.primary)); run(.up)
        check(player.feedback.hasPrefix("还差"),"短按")
        run(.down(layout.marker,.primary)); run(.movedAway); spin(0.18)
        check(player.feedback == "已取消","拖离")
        run(.down(nil,.primary),button:true); run(.up,button:true)
        check({ if case .demo = player.motion { return true }; return false }(),"轻点按钮看示范")
        run(.down(layout.marker,.primary)); spin(0.18)
        check(player.feedback.contains("已触发"),"触发")
        run(.up)
        check(player.feedback=="长按 0.15 秒 · 已触发","只反馈时长，不伪装完成语音操作")
        let summary = GestureLayout(scene:.summary,compact:true,device:.mouse)
        let demo = GesturePose.frame(.demo(0),at:3.5,layout:summary,delay:0.5,reduced:false)
        check(demo.message==PracticeScene.summary.prompt,"示范与练习口令一致")
        player.play(automatically:true,delay:0.5)
        player.interruptAutoPlay()
        check({ if case .hint = player.motion { return true }; return false }(),"鼠标移入中断")
        check(SpeechEngine.latest?.starts == count && ACPRewriter.calls == calls,"试按未调用语音或 AI")
    }
}

setvbuf(stdout,nil,_IOLBF,0)
let _ = InputHarnessApp.shared
NSApp.applicationIconImage = NSImage(contentsOfFile:"Resources/AppIcon.icns")
if CommandLine.arguments.contains("--test") { tests() }
if CommandLine.arguments.contains("--permission-actions") {
    suite("授权行与返回") { permissionActions(base.appendingPathComponent("permission-actions")) }
}

if CommandLine.arguments.contains("--render") { suite("原生快照") { renderPages(native,scenes:scenes,spoken:spoken,replacement:replacement,taskList:taskList) } }
if CommandLine.arguments.contains("--motion") { suite("原生动画") { captureMotion(motion) } }
if CommandLine.arguments.contains("--motion-small") {
    suite("小窗原生动画") { captureMotion(base.appendingPathComponent("motion-small"), height: 338) }
}
if CommandLine.arguments.contains("--motion-repeat") || CommandLine.arguments.contains("--motion-positions") {
    suite("末段浮点布局") { try! captureMotionPositions(base.appendingPathComponent("repeat")) }
}
if CommandLine.arguments.contains("--motion-repeat") {
    suite("两种尺寸交替取图") {
        for run in 1...5 {
            for (size, height) in [("standard", 361), ("small", 338)] {
                let output = base.appendingPathComponent("repeat/\(size)-\(run)")
                captureMotion(output, height: CGFloat(height), modes: ["forward"])
            }
        }
    }
}
if CommandLine.arguments.contains("--test") { suite("原生输入及取消") { localInputTests(native) } }
if CommandLine.arguments.contains("--test") { suite("预览隔离") { previewSafety(native) } }
if CommandLine.arguments.contains("--test") { suite("本机服务可用性") { practiceAvailabilityTests(native) } }
if CommandLine.arguments.contains("--timeout") { suite("实际计时") { timeoutTest() } }
if CommandLine.arguments.contains("--interaction") { suite("取消按钮与手感证据") { interactionEvidence(native) } }
if CommandLine.arguments.contains("--hidden") { suite("临时内容与重开") { hiddenPrivacy(native) } }
if CommandLine.arguments.contains("--fit") {
    suite("引导首屏、练习热区与小窗点击") {
        onboardingFit(base.appendingPathComponent("fit"), replacement:replacement, tasks:taskList)
    }
}
if CommandLine.arguments.contains("--recovery") {
    suite("服务启动失败与恢复后的输入时序") {
        recoveryEvidence(base.appendingPathComponent("recovery"))
    }
}
print("TOTAL \(checks) assertions · \(failures) failures")
if failures > 0 { exit(1) }
