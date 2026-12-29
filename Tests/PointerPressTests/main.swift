// PointerPressTests — 指针长按（Apple Pencil / 触控板 / 鼠标）哪些按下放行、哪些扣下、交还应用时补发了什么
// （Sources/TouchLayer.swift 的 handlePointerPress 一路）
// ⚠️ 不装事件 tap、不读真窗口、不发任何事件：按下点下面是什么用 testPointerHit 写死，补发的事件交给 EventSynth.testSink 记下，
//    硬件按键状态用 testButtonsDown 代替；日志只打到终端；设置放在参数域，不写进 TapKite 的偏好设置。不弹窗口，可以随时跑
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 $(ls Sources/*.swift | grep -v main.swift) \
//     Tests/PointerPressTests/main.swift -o build/pointer-press-tests && ./build/pointer-press-tests
import Cocoa

Log.toFile = false
let longPress = 0.3
UserDefaults.standard.setVolatileDomain([
    "enabled": true, "mouseLongPress": true, "trackpadLongPress": true, "pencilLongPress": true,
    "fullscreenGestures": true, "voiceTypingEnabled": true, "voiceTypingLongPress": true,
    "desktopEnabled": true, "headerEnabled": true, "aiGestureTapHold": true, "aiGestureTwoFinger": true,
    "longPressDuration": longPress, "moveTolerance": 12.0,
], forName: UserDefaults.argumentDomain)

var passed = 0
var failed = 0
var skipped = 0
/// 只有 GitHub 的检查打开：那边的虚拟机会整个停零点几秒，按零点几秒判断的结果就不作数。
/// 打开后，没过的检查如果那一段里真的量到了停顿，就算跳过并写出来；没量到停顿的照样算失败。
/// 发布前在本机跑的（scripts/release.sh）不打开，一项都不能少
let skipStalled = ProcessInfo.processInfo.environment["TAPKITE_TEST_SKIP_STALLED"] == "1"
let stallLimit = 30.0   // 毫秒
/// 每 5ms 醒一次，记下最多晚醒了多久
final class Heartbeat {
    private let lock = NSLock(), ended = DispatchSemaphore(value: 0)
    private var late = 0.0, stopping = false
    init() {
        let t = Thread { [self] in
            var last = DispatchTime.now().uptimeNanoseconds, end = false
            while !end {
                Thread.sleep(forTimeInterval: 0.005)
                let now = DispatchTime.now().uptimeNanoseconds
                lock.lock(); late = max(late, Double(now - last) / 1e6 - 5); end = stopping; lock.unlock()
                last = now
            }
            ended.signal()
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
    /// 到现在为止最多晚醒了多久；读完从头记
    func take() -> Double { lock.lock(); defer { late = 0; lock.unlock() }; return late }
    func stop() -> Double { lock.lock(); stopping = true; lock.unlock(); ended.wait(); return late }
}
let machine = Heartbeat()
var suspects: [String] = []
/// always：和停不停顿无关、什么时候都必须成立的，不许跳过
func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "", always: Bool = false, line: Int = #line) {
    if ok { passed += 1; return }
    let text = "\(name)（第 \(line) 行）\(detail())"
    if skipStalled && !always { suspects.append(text) } else { failed += 1; print("❌ 失败：\(text)") }
}
/// 一段结束：这一段里没过的，机器停顿过就跳过，没停顿就是失败
func settleSection() {
    let late = machine.take()
    for text in suspects {
        if late >= stallLimit { skipped += 1; print("⏭ 跳过（机器停顿了 \(Int(late))ms）：\(text)") }
        else { failed += 1; print("❌ 失败：\(text)") }
    }
    suspects = []
}
func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

final class Recorder: TouchLayerDelegate {
    var log: [String] = []
    func touchLayerLongPressBegan(at point: CGPoint, context: VoiceContext) { log.append("began") }
    func touchLayerAIBegan(at point: CGPoint) { log.append("ai") }
    func touchLayerLongPressEnded(at point: CGPoint) { log.append("ended") }
    func touchLayerLongPressCancelled() { log.append("cancelled") }
    func touchLayerSwipe(_ direction: SwipeDirection, fingers: Int) {}
}

let T = TouchLayer.shared
let rec = Recorder()
T.delegate = rec
var trusted = false
T.hasGlobalAccess = { trusted }
T.start()
check(!T.running && T.desktopSurfaces.isEmpty && T.headerSurfaces.isEmpty && T.overlaySurfaces.isEmpty,
      "未授权启动不安装触控层")
trusted = true
T.testBeginPointerPress()
T.testButtonsDown = true                        // 默认：按着的期间硬件也按着
T.testPointerHit = { p in p.x < 100 ? .desktop : .window(42) }   // x < 100 是桌面，其余是某个应用窗口的内容区
var posted: [CGEvent] = []
EventSynth.testSink = { posted.append($0) }
var probeCalls = 0
var probeAnswer = true
var probeDelay = 0.03
T.overlayContentLongPress = { _, done in
    probeCalls += 1
    let answer = probeAnswer
    DispatchQueue.main.asyncAfter(deadline: .now() + probeDelay) { done(answer) }
    return true
}

let pressureType = CGEventType(rawValue: 34)!
func mouse(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat) -> CGEvent {
    let button: CGMouseButton = type == .rightMouseDown || type == .rightMouseUp || type == .rightMouseDragged ? .right : .left
    let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: button)!
    e.setIntegerValueField(.eventSourceUnixProcessID, value: 0)   // 真实硬件事件
    e.setIntegerValueField(.mouseEventSubtype, value: 0)          // 鼠标
    e.flags = []   // 新建的事件会带上键盘此刻真的按着的修饰键：跑测试时有人在打字，就成了 ⇧ 点、⌘ 点
    return e
}
func pressure(_ x: CGFloat, _ y: CGFloat) -> CGEvent {
    let e = CGEvent(source: nil)!
    e.type = pressureType
    e.location = CGPoint(x: x, y: y)
    e.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return e
}
/// 喂一个事件，返回 true = 原样放行
@discardableResult
func feed(_ e: CGEvent) -> Bool { T.testFeedPointer(e.type, e) }
func down(_ x: CGFloat, _ y: CGFloat) -> Bool { feed(mouse(.leftMouseDown, x, y)) }
func up(_ x: CGFloat, _ y: CGFloat) -> Bool { feed(mouse(.leftMouseUp, x, y)) }
func drag(_ x: CGFloat, _ y: CGFloat) -> Bool { feed(mouse(.leftMouseDragged, x, y)) }
func press(_ x: CGFloat, _ y: CGFloat) -> Bool { feed(pressure(x, y)) }

func name(_ e: CGEvent) -> String {
    switch e.type {
    case .leftMouseDown: return "down"
    case .leftMouseUp: return "up"
    case .leftMouseDragged: return "drag"
    case .rightMouseDown: return "rdown"
    case .rightMouseUp: return "rup"
    default: return e.type.rawValue == 34 ? "P" : "type\(e.type.rawValue)"
    }
}
var postedNames: [String] { posted.map(name) }
func reset() { posted = []; rec.log = []; probeAnswer = true; probeDelay = 0.03; T.testButtonsDown = true }
/// 每段之间等过「点一下再按住」的窗口，免得下一段的按下被当成 AI 手势
func gap() { settleSection(); spin(0.5) }

// 喂进去的事件确实被当成真实硬件事件
check(mouse(.leftMouseDown, 1, 1).getIntegerValueField(.eventSourceUnixProcessID) == 0, "测试事件的来源进程是 0")

// ---- 1. 内容区点一下：直接放行，什么也不补发（访达里点文件立刻有反应）----
reset()
check(down(300, 300), "内容区按下直接交给应用")
check(up(300, 300), "内容区抬起直接交给应用")
spin(longPress + 0.15)
check(posted.isEmpty, "内容区点按不补发任何事件", "\(postedNames)")
check(probeCalls == 0 && rec.log.isEmpty, "点按不会去看是不是输入框", "probe=\(probeCalls) \(rec.log)")
gap()

// ---- 1b. 按下停了一小会儿没动：报「多半要成为长按」（上层趁长按成立前先看是不是输入框、先开麦克风）----
var intents: [PressIntent] = []
T.onPressIntent = { _, kind in intents.append(kind) }
let intentAt = TouchLayer.intentDelay(longPress: longPress)
check(intentAt > 0.1 && intentAt < longPress, "「多半要成为长按」比点一下久、比长按早", "\(intentAt)")
check(TouchLayer.intentDelay(longPress: 0.5) == 0.15 && TouchLayer.intentDelay(longPress: 1.2) == 0.15, "长按时长设得再长，也是按下 0.15 秒就报")
reset()
_ = down(300, 300)
_ = up(300, 300)
spin(intentAt + 0.08)
check(intents.isEmpty && !T.pressInFlight, "点一下不报", "\(intents)")
gap()
_ = down(500, 300)
_ = drag(540, 300)
spin(intentAt + 0.08)
check(intents.isEmpty && !T.pressInFlight, "按下就拖走不报", "\(intents)")
_ = up(540, 300)
gap()
_ = down(500, 300)
_ = drag(506, 300)
spin(intentAt + 0.08)
check(intents.isEmpty && T.pressInFlight, "按下后慢慢在挪（还没挪出长按的容差）：多半是要拖，不报", "\(intents)")
_ = up(506, 300)
gap()
// 下面两次查看各有自己的时间窗：报之前、报之后到长按成立前。机器忙起来会等过头，看到的就不是那一刻了，松手重来；
// 只按时间判断要不要重来，不看结果，所以该报没报、报早了照样会失败
var early: (intents: [PressIntent], inFlight: Bool)?, reported: (intents: [PressIntent], probes: Int)?
for _ in 0..<20 {
    reset()
    intents = []; probeCalls = 0
    let pressed = ProcessInfo.processInfo.systemUptime
    func held() -> TimeInterval { ProcessInfo.processInfo.systemUptime - pressed }
    _ = down(300, 300)
    spin(intentAt - 0.06)
    let first = (intents, T.pressInFlight)
    let onTime = held() < intentAt
    spin(0.1)
    let second = (intents, probeCalls)
    if onTime && held() < longPress { early = first; reported = second; break }
    _ = up(300, 300)
    spin(0.5)
}
check(early != nil, "机器太忙，20 次都没赶上长按成立前的那一刻")
check(early?.intents == [] && early?.inFlight == true, "刚按下还不报，但已经算有一次按下在等", "\(String(describing: early))")
check(reported?.intents == [.text] && reported?.probes == 0, "内容区按住没动：长按成立前先报一声（这时还没去问是不是输入框）", "\(String(describing: reported))")
spin(longPress)
check(probeCalls == 1 && T.pressInFlight, "长按成立后照常接管，按着的期间一直算在等")
_ = up(300, 300)
spin(0.05)
check(intents == [.text] && !T.pressInFlight, "松手后不再算；一次按下只报一次", "\(intents)")
probeCalls = 0
gap()
reset()
intents = []
_ = down(50, 100)
spin(intentAt + 0.05)
check(intents == [.command], "桌面按住没动：报的是说指令", "\(intents)")
spin(longPress)
check(rec.log == ["began"], "然后照常成为长按", "\(rec.log)")
_ = up(50, 100)
spin(0.05)
check(!T.pressInFlight, "松手后不再算")
intents = []
gap()

// ---- 2. 内容区按住拖动（选字、拖文件）：一路放行，挪开后不再等长按 ----
reset()
check(down(500, 300), "拖动：按下放行")
check(drag(505, 300), "拖动：小幅移动放行")
check(drag(530, 300), "拖动：挪开放行")
spin(longPress + 0.15)
check(probeCalls == 0, "挪开后到点也不接管")
check(up(530, 300), "拖动：抬起放行")
check(posted.isEmpty, "拖动不补发", "\(postedNames)")
gap()

// ---- 3. 内容区按下期间的压力事件直接放行 ----
reset()
check(down(1100, 600), "按下放行")
check(press(1100, 600), "内容区按着时的压力事件放行")
check(up(1100, 600), "抬起放行")
check(posted.isEmpty, "不补发", "\(postedNames)")
check(press(1100, 600), "没在按的压力事件放行")
gap()

// ---- 4. 桌面点一下（照旧扣住）：压力事件也扣下，松手和按下、拖动、抬起按原顺序一起补发 ----
reset()
check(!down(50, 100), "桌面按下扣住")
check(!press(50, 100) && !press(50, 100) && !press(50, 100), "扣着时的压力事件扣下")
check(!drag(52, 100), "扣着时的小幅移动扣下")
check(!press(52, 100), "扣着时的压力事件扣下（拖动之后）")
check(!up(52, 100), "扣着的抬起扣下")
check(postedNames == ["down", "P", "P", "P", "drag", "P", "up"], "按原顺序补发：按下、压力、拖动、压力、抬起", "\(postedNames)")
check(posted.allSatisfy { EventSynth.isSynthetic($0) }, "补发的都带本工具的标记")
check(posted.first?.location == CGPoint(x: 50, y: 100), "补发的按下在原处")
gap()

// ---- 5. 右键（AI 手势候选）快速松开：扣下的压力一起按原顺序补发，右键菜单照常 ----
reset()
check(!feed(mouse(.rightMouseDown, 700, 300)), "右键按下扣住")
check(!press(700, 300), "右键扣着时的压力扣下")
check(!feed(mouse(.rightMouseUp, 700, 300)), "右键抬起扣下")
check(postedNames == ["rdown", "P", "rup"], "右键按原顺序补发", "\(postedNames)")
gap()

// ---- 6. 双击内容区：第一下直接放行；第二下（「点一下再按住」的候选）扣住，松手补发 ----
reset()
check(down(900, 300) && up(900, 300), "双击第一下放行")
check(!down(900, 300), "双击第二下扣住（可能是点一下再按住）")
check(!press(900, 300), "第二下的压力扣下")
check(!up(900, 300), "第二下的抬起扣下")
check(postedNames == ["down", "P", "up"], "第二下按原顺序补发", "\(postedNames)")
gap()

// ---- 7. 内容区长按、是输入框：按下已经给了应用；接管后的拖动、压力扣下；松手时替应用补一个抬起（落在按下处）----
reset()
check(down(300, 600), "长按输入框：按下直接交给应用")
spin(longPress + 0.15)
check(probeCalls == 1, "到点去看是不是输入框", "probe=\(probeCalls)")
check(!drag(303, 601), "说话中的小幅移动扣下（不让应用选字）")
check(!press(303, 601), "说话中的压力扣下（不弹查询）")
check(!up(304, 602), "松手的抬起扣下")
check(postedNames == ["up"], "只替应用补一个抬起", "\(postedNames)")
check(posted.first?.location == CGPoint(x: 300, y: 600), "补的抬起落在按下处", "\(String(describing: posted.first?.location))")
check(rec.log == ["ended"], "说话随松手结束", "\(rec.log)")
gap()

// ---- 8. 内容区长按、不是输入框：交还时只补发扣下的拖动（不再补发按下），之后原样放行 ----
reset(); probeAnswer = false; probeDelay = 0.12
check(down(500, 600), "长按非输入框：按下直接交给应用")
spin(longPress + 0.03)
check(!drag(503, 600), "等结果时的小幅移动扣下")
spin(0.2)
check(postedNames == ["drag"], "不是输入框：补发扣下的拖动，不补发按下", "\(postedNames)")
check(drag(520, 600), "交还后拖动放行")
check(up(520, 600), "交还后抬起放行")
check(rec.log.isEmpty, "没开始说话", "\(rec.log)")
gap()

// ---- 9. 内容区长按、等结果时就挪开：按拖动算，扣下的拖动补发；结果回来作废 ----
reset(); probeDelay = 0.15
check(down(700, 600), "按下放行")
spin(longPress + 0.03)
check(!drag(705, 600), "等结果时小幅移动扣下")
check(!drag(720, 600), "挪开的这一下也先扣下、跟着补发")
check(postedNames == ["drag", "drag"], "挪开：按原顺序补发扣下的拖动", "\(postedNames)")
spin(0.25)
check(rec.log == ["cancelled"], "结果回来时这次已经交还：刚开始的听写作废", "\(rec.log)")
check(up(720, 600), "之后抬起放行")
check(postedNames == ["drag", "drag"], "没有多补", "\(postedNames)")
gap()

// ---- 10. 说话中滑开（超过 48pt）：取消，扣下的拖动补发给应用（应用还按着，接着选字），之后放行 ----
reset()
check(down(300, 800), "按下放行")
spin(longPress + 0.15)
check(!drag(305, 800), "说话中小幅移动扣下")
check(!drag(360, 800), "滑开")
check(rec.log == ["cancelled"], "滑开取消说话", "\(rec.log)")
check(postedNames == ["drag", "drag"], "扣下的拖动补发给应用", "\(postedNames)")
check(drag(370, 800) && up(370, 800), "之后放行")
gap()

// ---- 11. 等结果时已经松手，是输入框：抬起交给应用，说话结束 ----
reset(); probeDelay = 0.15
check(down(500, 800), "按下放行")
spin(longPress + 0.03)
check(!up(500, 800), "等结果时松手：抬起先扣下")
spin(0.25)
check(postedNames == ["up"], "是输入框：抬起交给应用", "\(postedNames)")
check(rec.log == ["ended"], "说话结束", "\(rec.log)")
gap()

// ---- 12. 等结果时已经松手，不是输入框：抬起照原样交给应用 ----
reset(); probeAnswer = false; probeDelay = 0.15
check(down(700, 800), "按下放行")
spin(longPress + 0.03)
check(!up(700, 800), "等结果时松手：抬起先扣下")
spin(0.25)
check(postedNames == ["up"], "不是输入框：抬起交给应用", "\(postedNames)")
check(rec.log.isEmpty, "没开始说话", "\(rec.log)")
gap()

// ---- 13. 按着时抬起丢了（硬件早已松开），到点：不接管 ----
reset()
let before13 = probeCalls
check(down(900, 600), "按下放行")
T.testButtonsDown = false
spin(longPress + 0.15)
check(probeCalls == before13, "硬件已经松开：到点不接管", "probe=\(probeCalls - before13)")
check(posted.isEmpty, "不补发", "\(postedNames)")
gap()

// ---- 14. 说话中抬起丢了、轮询发现已经松开：替应用补抬起，说话结束 ----
reset()
check(down(900, 800), "按下放行")
spin(longPress + 0.15)
T.testButtonsDown = false
spin(0.3)
check(postedNames == ["up"], "轮询发现松开：替应用补抬起", "\(postedNames)")
check(posted.first?.location == CGPoint(x: 900, y: 800), "补在按下处")
check(rec.log == ["ended"], "说话结束", "\(rec.log)")
gap()

// ---- 15. 说话中没收到抬起就来了新的按下：先替上一次补抬起，这次按下挪到后面补发（应用按顺序收到）----
reset()
check(down(1100, 300), "按下放行")
spin(longPress + 0.15)
check(!down(1300, 300), "新的按下先扣下")
check(postedNames == ["up", "down"], "先补上一次的抬起，再补这次的按下", "\(postedNames)")
check(posted.first?.location == CGPoint(x: 1100, y: 300) && posted.last?.location == CGPoint(x: 1300, y: 300), "各在各的位置")
check(rec.log == ["ended"], "上一次的说话结束", "\(rec.log)")
check(up(1300, 300), "这次的抬起放行")
gap()

// ---- 16. 桌面扣着的按下没收到抬起就来了新的按下：补发上一次的按下 + 抬起，这次按下跟在后面 ----
reset()
check(!down(50, 400), "桌面按下扣住")
check(!down(50, 600), "新的按下先扣下")
check(postedNames == ["down", "up", "down"], "上一次补成完整的点按，这次按下跟在后面", "\(postedNames)")
check(up(50, 600), "这次的抬起放行")
gap()

// ---- 17. 桌面长按说话（照旧扣住）：松手不补发，应用什么都没收到 ----
reset()
check(!down(50, 800), "桌面按下扣住")
check(!press(50, 800), "压力扣下")
spin(longPress + 0.1)
check(rec.log == ["began"], "桌面长按开始说话", "\(rec.log)")
check(!press(50, 800) && !up(50, 800), "说话中的压力、松手都扣下")
check(posted.isEmpty, "应用什么都没收到", "\(postedNames)")
check(rec.log == ["began", "ended"], "说话结束", "\(rec.log)")
gap()

// ---- 18. 桌面长按说话很久、压力事件攒了很多，再滑开转回拖动：补发的压力事件有上限，最后一个留着 ----
reset()
check(!down(50, 300), "桌面按下扣住")
spin(longPress + 0.1)
for i in 0..<1000 { press(50, 300 + CGFloat(i % 3)) }
press(51, 301)
check(!drag(50, 380), "滑开")
check(rec.log == ["began", "cancelled"], "滑开取消说话", "\(rec.log)")
let pCount = postedNames.filter { $0 == "P" }.count
check(postedNames.first == "down" && postedNames.last == "drag", "按下在前、滑开的拖动在后", "\(postedNames.prefix(2)) … \(postedNames.suffix(2))")
check(pCount < 1000 && pCount >= 590, "压力事件有上限", "P=\(pCount)")
check(posted[posted.count - 2].location == CGPoint(x: 51, y: 301), "最后一个压力事件留着", "\(posted[posted.count - 2].location)")
check(up(50, 380), "之后抬起放行")
gap()

// ---- 19. 输入框里选着字、按在这个输入框上：照旧扣住（长按选中的字 = 说话替换它，不能让应用把选区点没）----
reset()
T.contentPressNeedsHold = { p in p.y > 1000 }   // y > 1000 当成「选着字的输入框」
check(!down(300, 1100), "选着字的输入框：按下扣住")
check(!up(300, 1100), "抬起扣下")
check(postedNames == ["down", "up"], "只是点按：按下、抬起照原样补发", "\(postedNames)")
gap()
reset()
check(!down(600, 1100), "选着字的输入框：长按的按下扣住")
spin(longPress + 0.15)
check(rec.log.isEmpty && posted.isEmpty, "到点是输入框：开始说话，应用什么都没收到", "\(rec.log) \(postedNames)")
check(!up(600, 1100), "松手扣下")
check(posted.isEmpty, "选区留着：应用始终没收到这次按下", "\(postedNames)")
check(rec.log == ["ended"], "说话结束", "\(rec.log)")
T.contentPressNeedsHold = nil
gap()
reset()
check(down(300, 1100), "关掉后同一处直接放行")
check(up(300, 1100) && posted.isEmpty, "抬起放行、不补发")

// ---- 主线程卡住时：事件从监听线程那一头进来，不能拖住点按，应用收到的也得是完整的一次 ----
gap()
reset()
T.testWireGate()
let sinkLock = NSLock()
EventSynth.testSink = { e in sinkLock.lock(); posted.append(e); sinkLock.unlock() }
/// 应用实际收到的：放行的加上补发的，按先后
var app: [String] = []
func stamped(_ type: CGEventType, _ x: CGFloat, _ y: CGFloat) -> CGEvent {
    let e = mouse(type, x, y); e.timestamp = DispatchTime.now().uptimeNanoseconds; return e
}
/// 每个事件真正喂进去、和等到回话的时刻（秒）
var fedAt: [(sent: Double, answered: Double)] = []
/// 这一次喂的时候机器自己停顿了多久（毫秒）：旁边一个每 5ms 醒一次的线程、主线程开始卡和卡完，比说好的晚了多少
var hiccup = 0.0
/// 在监听线程上按顺序喂（at：相对开始的秒数），主线程从 stall.0 起卡 stall.1 秒；返回每个事件等回话的毫秒数
func feedGate(_ steps: [(at: Double, type: CGEventType, x: CGFloat, y: CGFloat)], stall: (Double, Double)?, settle: Double = 0.6) -> [Double] {
    var waits: [Double] = []
    app = []
    fedAt = []
    EventSynth.testSink = { e in sinkLock.lock(); posted.append(e); app.append(name(e)); sinkLock.unlock() }
    let beat = Heartbeat()
    var mainLate = 0.0
    let start = DispatchTime.now()
    let done = DispatchSemaphore(value: 0)
    let feeder = Thread {
        for s in steps {
            let due = start + s.at
            if due > .now() { Thread.sleep(forTimeInterval: Double(due.uptimeNanoseconds - DispatchTime.now().uptimeNanoseconds) / 1e9) }
            let e = stamped(s.type, s.x, s.y)
            let t0 = DispatchTime.now().uptimeNanoseconds
            let pass = T.testFeedGate(s.type, e)
            fedAt.append((Double(t0 - start.uptimeNanoseconds) / 1e9, Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9))
            waits.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            if pass { sinkLock.lock(); app.append(name(e)); sinkLock.unlock() }
        }
        done.signal()
    }
    feeder.qualityOfService = .userInteractive   // 和真的监听线程一样
    feeder.start()
    if let stall {
        spin(stall.0); Thread.sleep(forTimeInterval: stall.1)
        mainLate = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 - (stall.0 + stall.1) * 1000
    }
    let limit = Date().addingTimeInterval(10)
    while done.wait(timeout: .now()) != .success, Date() < limit { spin(0.01) }
    hiccup = max(beat.stop(), mainLate)
    spin(settle)
    return waits
}
/// 问一次最多 80ms，留些调度的余量
let maxWait = 160.0

/// 和 feedGate 一样，但机器自己停顿了的那次不算、重来（CI 的虚拟机会整个停零点几秒，这时等多久、先后顺序都不作数）。
/// 只看停没停（hiccup），不看结果，所以真等久了照样会失败
func steadyGate(_ steps: [(at: Double, type: CGEventType, x: CGFloat, y: CGFloat)], stall: (Double, Double)?, line: Int = #line) -> [Double] {
    let tries = skipStalled ? 5 : 20
    for _ in 0..<tries {
        let waits = feedGate(steps, stall: stall)
        if hiccup < stallLimit { return waits }
        spin(0.5); reset()
    }
    check(false, "机器太忙，\(tries) 次都没赶上一段不停顿的时间", line: line)
    return [0, 0]
}

var w = steadyGate([(0.05, .leftMouseDown, 300, 300), (0.1, .leftMouseUp, 300, 300)], stall: nil)
check(app == ["down", "up"] && w.max()! < 50, "主线程有空：内容区点按照常", "\(app) \(w)")
w = steadyGate([(0.05, .leftMouseDown, 50, 300), (0.1, .leftMouseUp, 50, 300)], stall: nil)
check(app == ["down", "up"] && posted.count == 2, "主线程有空：桌面点按扣下再补发，一次不多", "\(app)")
gap(); reset()

w = steadyGate([(0.1, .leftMouseDown, 300, 300), (0.25, .leftMouseUp, 300, 300), (0.3, .leftMouseDown, 300, 300), (0.4, .leftMouseUp, 300, 300),
              (0.5, .leftMouseDown, 50, 300), (0.6, .leftMouseUp, 50, 300)], stall: (0.05, 1.5))
check(app == ["down", "up", "down", "up", "down", "up"], "卡住 1.5 秒：三次点按应用都收到，不多不少", "\(app)")
check(w.max()! < maxWait, "卡住时一次点按最多耽误约 80ms", "\(w)")
check(w.dropFirst().max()! < 20, "知道主线程卡着以后，后面的点按不再等", "\(w)")
check(!T.pressInFlight && rec.log.isEmpty, "回过神来不把旧的点按当成长按", "\(rec.log)")
gap(); reset()

w = steadyGate([(0.02, .rightMouseDown, 700, 300), (0.2, .rightMouseUp, 700, 300)], stall: (0.08, 1.0))
check(app == ["rdown", "rup"], "右键扣着时主线程卡住：由监听线程补发，回过神来不再发第二遍", "\(app)")
check(w.max()! < maxWait && rec.log.isEmpty, "右键点按最多耽误约 80ms", "\(w) \(rec.log)")
gap(); reset()

var dragSteps: [(at: Double, type: CGEventType, x: CGFloat, y: CGFloat)] = [(0.02, .leftMouseDown, 50, 300)]
for i in 0..<20 { dragSteps.append((0.15 + Double(i) * 0.02, .leftMouseDragged, 50 + CGFloat(i) * 5, 300)) }
dragSteps.append((0.7, .leftMouseUp, 150, 300))
w = steadyGate(dragSteps, stall: (0.08, 1.0))
check(app.first == "down" && app.last == "up" && app.filter { $0 == "drag" }.count == 20 && app.count == 22, "扣着时卡住又在拖：按下、每一步拖动、抬起都到", "\(app)")
check(w.reduce(0, +) < maxWait + 60, "整段拖动只等一次", "\(w)")
gap(); reset()

w = steadyGate([(0.02, .leftMouseDown, 50, 300), (0.7, .leftMouseUp, 50, 300)], stall: (0.4, 1.0))
check(app.isEmpty && rec.log == ["began", "ended"], "说话中主线程卡住：应用始终没收到这次按下，松手照样结束", "\(app) \(rec.log)")
check(w.max()! < 50, "说话中松手不用等主线程", "\(w)")
gap(); reset()

T.testButtonsDown = true
w = steadyGate([(0.1, .leftMouseDown, 300, 300), (1.4, .leftMouseUp, 300, 300)], stall: (0.05, 0.4))
check(rec.log == ["ended"], "卡了 0.4 秒还按着：输入框的长按照样接上", "\(rec.log)")
check(app == ["down", "up"], "应用收到的是完整的一次点按", "\(app)")
gap(); reset()

// 监听线程等不及、要替主线程补发的那一刻，主线程恰好刚把同一个抬起也扣进去：只能发一次
do {
    let gate = PointerGate()
    var sent: [String] = [], claimed: Bool?
    gate.repost = { sent.append(name($0)) }
    gate.forget = { _ in }
    let d = stamped(.leftMouseDown, 50, 300), u = stamped(.leftMouseUp, 50, 300)
    func pending(_ events: [CGEvent]) -> PointerGate.Press { var p = PointerGate.Press(); p.id = 1; p.route = .pending; p.events = events; return p }
    gate.publish(pending([d]))
    gate.decide = { _, ev, _ in
        gate.publish(pending([d, ev.copy()!]))
        Thread.sleep(forTimeInterval: PointerGate.askLimit + 0.15)
        claimed = gate.claim(1)
        return false
    }
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread { _ = gate.handle(.leftMouseUp, u); done.signal() }
    let limit = Date().addingTimeInterval(5)
    while done.wait(timeout: .now()) != .success, Date() < limit { spin(0.01) }
    spin(0.05)
    check(claimed == false && sent == ["down", "up"], "主线程和监听线程撞上：按下、抬起各发一次", "\(sent) \(String(describing: claimed))", always: true)
}
gap(); reset()

// 随机的点按、拖动碰上随机的卡顿：每个键的按下和抬起必须一一对上，不重不漏
struct Dice: RandomNumberGenerator { var s: UInt64 = 20261224; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }
var dice = Dice()
var bad: [String] = []
var slowest = 0.0
for round in 0..<40 {
    var steps: [(at: Double, type: CGEventType, x: CGFloat, y: CGFloat)] = []
    var t = 0.01
    var ups = 0
    for _ in 0..<4 {
        let right = Int.random(in: 0..<3, using: &dice) == 0
        let x: CGFloat = Bool.random(using: &dice) ? 50 : 400
        steps.append((t, right ? .rightMouseDown : .leftMouseDown, x, 300))
        if Bool.random(using: &dice) { t += 0.02; steps.append((t, right ? .rightMouseDragged : .leftMouseDragged, x + 30, 300)) }
        t += Double.random(in: 0.01...0.1, using: &dice)
        steps.append((t, right ? .rightMouseUp : .leftMouseUp, x, 300)); ups += 1
        t += Double.random(in: 0.01...0.12, using: &dice)
    }
    let ws = feedGate(steps, stall: (Double.random(in: 0...0.3, using: &dice), Double.random(in: 0.02...0.5, using: &dice)), settle: 0.35)
    if hiccup < stallLimit { slowest = max(slowest, ws.max()!) }   // 机器自己停顿的那几轮不计时，对不对得上照查
    var held: Set<String> = []
    var ok = true
    for e in app {
        if e == "down" || e == "rdown" { ok = ok && held.insert(e).inserted }
        if e == "up" { ok = ok && held.remove("down") != nil }
        if e == "rup" { ok = ok && held.remove("rdown") != nil }
    }
    let n = app.filter { $0 == "up" || $0 == "rup" }.count
    // 机器停顿时，按下到抬起可能真的超过了长按时长：这次由本工具接管，应用不该收到。只有确实按了那么久的才许少
    // （算到抬起等到回话为止：正好停在抬起送到一半时，这里的硬件状态又写死成按着，醒来先到的是长按）
    var long = 0, since: [Bool: Double] = [:]
    for (s, at) in zip(steps, fedAt) {
        let right = s.type == .rightMouseDown || s.type == .rightMouseUp
        if s.type == .leftMouseDown || s.type == .rightMouseDown { since[right] = at.sent }
        else if s.type == .leftMouseUp || s.type == .rightMouseUp, at.answered - since[right]! >= longPress - 0.01 { long += 1 }
    }
    let taken = rec.log.filter { $0 == "began" || $0 == "ai" }.count
    if !ok || !held.isEmpty || n + taken != ups || taken > long || T.pressInFlight { bad.append("第 \(round) 轮 \(app) \(rec.log)，按够长按的 \(long) 次") }
    rec.log = []
}
check(bad.isEmpty, "随机卡顿 40 轮：按下抬起一一对上", bad.prefix(6).joined(separator: "\n"), always: true)
check(slowest < 300, "随机卡顿里最慢的一次点按", "\(slowest)ms")
print("主线程随机卡顿时，最慢的一次点按等了 \(Int(slowest))ms")
EventSynth.testSink = { posted.append($0) }

// 系统停用监听时先核对授权。只投递伪造事件，不创建真实 tap。
gap()
reset()
var revocations = 0
T.onAccessRevoked = { _ in
    revocations += 1
    T.stop(accessRevoked: true)
    T.start()   // 同步清理期间即使被嵌套调用也不能重装
}
check(!down(50, 100), "超时前桌面按下已扣住")
check(T.testFeedPointer(.tapDisabledByTimeout, mouse(.leftMouseDown, 50, 100)), "仍获授权的超时回调放行")
check(T.running && revocations == 0 && postedNames == ["down"] && up(50, 100), "授权仍在，交还暂扣的按下并放行抬起")
gap()
reset()
check(!feed(mouse(.rightMouseDown, 700, 300)), "AI 长按扣住右键")
spin(longPress + 0.1)
check(rec.log == ["ai"] && !T.aiPointerReleased, "按住期间可以等待异步探测")
T.testButtonsDown = false
check(T.aiPointerReleased, "抬起事件尚未处理，硬件状态已能阻止开麦")
trusted = false
check(T.testFeedPointer(.tapDisabledByUserInput, mouse(.rightMouseUp, 700, 300)), "撤权的停用回调放行")
check(!T.running && revocations == 1 && posted.isEmpty, "撤权同步关闭，不把 AI 长按重放成右键")
check(up(700, 300) && down(50, 100) && up(50, 100), "撤权后的真实点击由系统处理")
trusted = true
T.testBeginPointerPress()
reset()
check(!feed(mouse(.rightMouseDown, 700, 300)), "重新授权后可接管新按下")
trusted = false
_ = T.testFeedPointer(.tapDisabledByTimeout, mouse(.rightMouseDown, 700, 300))
spin(longPress + 0.1)
check(!T.running && revocations == 2 && posted.isEmpty && rec.log.isEmpty, "超时也要查授权，按住计时器不能复活")
T.testBeginPointerPress()
check(down(50, 100) && up(50, 100) && !T.running && revocations == 3 && posted.isEmpty,
      "尚未收到停用通知，首次按下也必须重新核对授权并放行")

settleSection()
if skipped > 0 { print("⏭ 机器太卡，跳过 \(skipped) 项计时检查，通过 \(passed) 项") }
print(failed == 0 ? (skipped == 0 ? "✅ 全部通过（\(passed) 项）" : "✅ 没有失败") : "共 \(failed) 项失败，\(passed) 项通过")
exit(failed == 0 ? 0 : 1)

// 设置窗口引用的应用控制器在 Sources/main.swift 里（这里不编进来）：放个空的
final class AppController {
    static let shared = AppController()
    func applyEnabled() {}
    func requestSpeechPermissions() {}
}
