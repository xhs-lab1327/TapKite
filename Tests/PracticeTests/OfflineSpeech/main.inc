
// Appended to SpeechEngine.swift in the offline harness to exercise its file-private types.
private var total = 0
private func verify(_ ok:Bool, _ name:String) {
    precondition(ok, name)
    total += 1
}

private let queue = DispatchQueue(label:"practice.offline-audio")
private let owner = SpeechEngine.makePracticeEngine()
private func makeTap(_ request:SFSpeechAudioBufferRecognitionRequest = .init()) -> SpeechTap {
    SpeechTap(sessionID:1, request:request, owner:owner, startedAt:CACurrentMediaTime())
}

// Resolve AVAudioEngine to the local double before going near the audio path.
AVAudioEngine.last = nil
for stage in ["queued", "create", "format", "install", "prepare", "start", "failed-start"] {
    let rig = AudioRig(queue:queue) { _ in }
    let request = SFSpeechAudioBufferRecognitionRequest()
    let tap = makeTap(request)
    AVAudioEngine.last = nil
    AVAudioEngine.failOnce = stage == "failed-start"
    let entered = DispatchSemaphore(value:0), resume = DispatchSemaphore(value:0)
    var events:[String] = []
    AVAudioEngine.fire = { event in
        if !events.contains(event), event == (stage == "failed-start" ? "start" : stage) {
            entered.signal()
            precondition(resume.wait(timeout:.now()+2) == .success)
        }
        events.append(event)
    }
    if stage == "queued" { tap.close() }
    queue.async { try! rig.start(tap) }
    if stage != "queued" {
        verify(entered.wait(timeout:.now()+2) == .success,"reached " + stage)
        tap.close()
        resume.signal()
    }
    queue.sync {}
    let engine = AVAudioEngine.last
    verify(tap.isClosed, "closed flag \(stage)")
    verify(engine?.isRunning != true && engine?.inputNode.installed != true, "no active engine or tap \(stage)")
    verify(events.filter { $0 == "start" }.count == (stage.hasSuffix("start") ? 1 : 0), "no late start/retry \(stage)")
    if stage == "queued" { verify(engine == nil, "no hardware initialization after cancellation") }
    let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    tap.handle(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:32)!)
    verify(request.buffers == 0, "closed input discards buffers")
    queue.sync { rig.shutdown() }
    print("PASS: cancellation at " + stage)
}

AVAudioEngine.fire = { _ in }
queue.sync {
    let rig = AudioRig(queue:queue) { _ in }
    let one = makeTap(), next = makeTap()
    rig.prewarm()
    verify(AVAudioEngine.last?.isRunning == false, "prewarm does not start")
    try! rig.start(one)
    let old = AVAudioEngine.last!
    verify(old.isRunning && old.inputNode.installed, "normal start")
    old.inputNode.format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
    verify(try! rig.restart(one,allowed:true) == .restarted, "device recovery while still recording")
    verify(!old.isRunning && AVAudioEngine.last?.isRunning == true, "old engine released")
    one.close()
    verify(try! rig.restart(one,allowed:true) == .unchanged, "no recovery after cancellation")
    verify(AVAudioEngine.last?.isRunning == false, "cancelled recovery closes old engine")
    AVAudioEngine.failOnce = true
    try! rig.start(next)
    rig.stop(one)
    verify(AVAudioEngine.last?.isRunning == true, "normal retry succeeds and late stop is scoped")
    rig.stop(next)
    verify(AVAudioEngine.last?.isRunning == false && AVAudioEngine.last?.inputNode.installed == false, "normal stop")
    rig.shutdown()
}
print("PASS: prewarm, device recovery, retry and release")

private let shared = SpeechEngine.shared
private func listen(_ engine:SpeechEngine) throws {
    try engine.start(localeID:"zh-CN", contextualStrings:[], autoEnd:false)
}
for (first,second) in [(owner,shared),(shared,owner)] {
    try! listen(first)
    let late = SFSpeechRecognizer.result
    do { try listen(second); verify(false,"concurrent microphone owner") }
    catch { verify(first.isRunning && !second.isRunning, "concurrent session rejected") }
    first.cancel()
    try! listen(second)
    late?(SFSpeechRecognitionResult(),nil)
    RunLoop.main.run(until:Date().addingTimeInterval(0.03))
    verify(!first.isRunning && second.isRunning, "stale result cannot stop other engine")
    second.cancel()
}
try! listen(owner)
SFSpeechRecognizer.result?(SFSpeechRecognitionResult(), nil)
RunLoop.main.run(until:Date().addingTimeInterval(0.03))
var text = ""
owner.finish(timeout:0.2) { text = $0 }
RunLoop.main.run(until:Date().addingTimeInterval(0.03))
verify(text == "TAPKITE_PRIVATE_SPEECH" && !owner.isRunning,"private speech can finish without logging its result")
print("PASS: shared and practice microphone exclusion, private transcript absent from logs")

private let syntheticError = NSError(domain:"offline", code:1)
for stage in ["timeout", "error", "empty", "final-error", "final", "early"] {
    try! listen(owner)
    let result = SFSpeechRecognizer.result!
    result(.init(isFinal:false), nil)
    if stage == "early" { result(.init("  最终文本  "), nil) }
    RunLoop.main.run(until:Date().addingTimeInterval(0.02))
    var best = "", delivered: [(String, Bool)] = []
    owner.finish(timeout:0.05) { best = $0 }
    owner.finishResult(timeout:0.05) { delivered.append(($0, $1)) }
    switch stage {
    case "error": result(nil, syntheticError)
    case "empty": result(.init(" \n "), nil)
    case "final-error": result(.init(), syntheticError)
    case "final": result(.init("  最终文本  "), nil)
    default: break
    }
    RunLoop.main.run(until:Date().addingTimeInterval(0.09))
    let valid = stage == "final" || stage == "early"
    verify(!owner.isRunning && delivered.count == 1, "finish exactly once " + stage)
    verify(best == (valid ? "最终文本" : "TAPKITE_PRIVATE_SPEECH") && delivered[0].0 == best,
           "legacy dictation and practice receive best available text " + stage)
    verify(delivered[0].1 == valid, "only a non-empty error-free final is confirmed " + stage)
    result(.init("迟到结果"), nil)
    RunLoop.main.run(until:Date().addingTimeInterval(0.01))
    verify(delivered.count == 1, "late result discarded " + stage)
}
print("PASS: final vs partial text on timeout, error, empty or early final and repeated finish")

// 提前开麦克风：声音先收着，接上会话时把开始前的一小段先送进识别；之后的直接送
private func pcm(_ frames: AVAudioFrameCount = 32) -> AVAudioPCMBuffer {
    let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!, frameCapacity: frames)!
    b.frameLength = frames
    return b
}
do {
    let early = SpeechTap(warmAt: CACurrentMediaTime())
    for _ in 0..<5 { early.handle(pcm()) }
    let request = SFSpeechAudioBufferRecognitionRequest()
    verify(request.buffers == 0 && early.sessionID == 0, "early microphone keeps sound to itself")
    let pre = early.bind(sessionID: 7, request: request, owner: owner, startedAt: CACurrentMediaTime(), preRoll: 0.5)
    verify(pre?.buffers == 5 && request.buffers == 5 && early.sessionID == 7, "binding sends the kept sound first")
    verify(abs((pre?.seconds ?? 0) - 5 * 32.0 / 16000) < 1e-9, "and reports how much")
    early.handle(pcm())
    verify(request.buffers == 6, "sound after binding goes straight to recognition")
    verify(early.bind(sessionID: 8, request: .init(), owner: owner, startedAt: CACurrentMediaTime(), preRoll: 0.5) == nil, "a tap binds once")

    let stale = SpeechTap(warmAt: CACurrentMediaTime())
    for _ in 0..<3 { stale.handle(pcm()) }
    let late = SFSpeechAudioBufferRecognitionRequest()
    let none = stale.bind(sessionID: 9, request: late, owner: owner, startedAt: CACurrentMediaTime() + 10, preRoll: 0.5)
    verify(none?.buffers == 0 && late.buffers == 0, "sound older than the pre-roll window is dropped")
    stale.handle(pcm())
    verify(late.buffers == 1, "but the tap is live")

    let closed = SpeechTap(warmAt: CACurrentMediaTime())
    closed.handle(pcm())
    closed.close()
    verify(closed.bind(sessionID: 10, request: .init(), owner: owner, startedAt: CACurrentMediaTime(), preRoll: 0.5) == nil,
           "a cancelled early microphone cannot be adopted")
}
print("PASS: early microphone keeps, binds, trims and refuses")

private let counter = NSLock()
private var fired: [String] = []
private func events(_ name: String) -> Int { counter.withLock { fired.filter { $0 == name }.count } }
private func pump(_ seconds: TimeInterval = 0.08) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
AVAudioEngine.fire = { name in counter.withLock { fired.append(name) } }
SpeechEngine.inputIsBluetooth = { false }

owner.warmUp()
pump()
verify(!owner.isWarming && events("start") == 0, "the practice engine never opens the microphone early")

shared.warmUp()
verify(shared.isWarming, "early microphone requested")
pump()
verify(shared.isWarming && events("start") == 1 && AVAudioEngine.last?.isRunning == true, "early microphone is running before any session")
shared.warmUp()
pump()
verify(events("start") == 1, "asking twice opens it once")
try! listen(shared)
pump()
verify(shared.isRunning && !shared.isWarming && events("start") == 1 && AVAudioEngine.last?.isRunning == true,
       "the session adopts the running microphone without restarting it")
shared.cancel()
pump()
verify(!shared.isRunning && AVAudioEngine.last?.isRunning == false, "cancelling the session stops the adopted microphone")

shared.warmUp()
pump()
shared.cancelWarm()
pump()
verify(!shared.isWarming && events("start") == 2 && AVAudioEngine.last?.isRunning == false, "an unused early microphone is closed")

shared.warmUp()
try! listen(shared)
pump(0.15)
verify(shared.isRunning && AVAudioEngine.last?.isRunning == true && events("start") == 3,
       "a session that starts while the early microphone is still starting keeps it")
shared.cancel()
pump()

SpeechEngine.warmLifetime = 0.1
shared.warmUp()
pump(0.25)
verify(!shared.isWarming && AVAudioEngine.last?.isRunning == false, "an early microphone nobody claimed closes itself")
SpeechEngine.warmLifetime = 2.5

let before = events("start")
SpeechEngine.inputIsBluetooth = { true }
shared.warmUp()
pump()
verify(!shared.isWarming && events("start") == before, "Bluetooth input is not opened early")
shared.warmUp()
try! listen(shared)
pump(0.15)
verify(shared.isRunning && events("start") == before + 1 && AVAudioEngine.last?.isRunning == true,
       "a session on Bluetooth still opens the microphone the usual way")
shared.cancel()
pump()
SpeechEngine.inputIsBluetooth = { false }
print("PASS: early microphone lifecycle, adoption, expiry and Bluetooth")

// 收尾多听一小段：tail 过了才停麦克风
try! listen(shared)
pump()
var tailed = "-"
shared.finish(timeout: 0.05, tail: 0.15) { tailed = $0 }
pump(0.06)
verify(shared.isRunning && AVAudioEngine.last?.isRunning == true && tailed == "-", "the microphone stays open during the tail")
pump(0.3)
verify(!shared.isRunning && AVAudioEngine.last?.isRunning == false && tailed != "-", "then it stops and the result is delivered")
try! listen(shared)
pump()
var cut = "-"
shared.finish(timeout: 0.05, tail: 0.3) { cut = $0 }
shared.cancel()
pump(0.4)
verify(cut == "-" && !shared.isRunning && AVAudioEngine.last?.isRunning == false, "cancelling during the tail delivers nothing and stops the microphone")
print("PASS: release tail keeps the microphone, then stops")
// 跟随系统时录系统默认的；选了麦克风就直接录它，不碰系统默认的那个
AVAudioEngine.fire = { _ in }
queue.sync {
    let rig = AudioRig(queue: queue) { _ in }
    func follow(_ id: UInt32) { AudioInputDevice.systemDefault = .init(id: id); AudioInputDevice.current = (.init(id: id), true) }
    func choose(_ id: UInt32) { AudioInputDevice.current = (.init(id: id), false) }
    func session(_ body: () -> Void) {
        let tap = makeTap()
        try! rig.start(tap)
        body()
        rig.stop(tap)
        verify(AVAudioEngine.last?.isRunning != true && AudioDeviceRecorder.last?.isRunning != true, "nothing keeps recording")
    }
    follow(1)
    var first: AVAudioEngine?
    session { first = AVAudioEngine.last; verify(first!.isRunning && AudioDeviceRecorder.last == nil, "following the system uses the engine") }
    session { verify(AVAudioEngine.last === first, "same device reuses the engine") }
    follow(2)
    session { verify(AVAudioEngine.last !== first, "a new system default gets a fresh engine even without a notification") }

    choose(3)
    AVAudioEngine.last = nil
    rig.prewarm()
    session { verify(AudioDeviceRecorder.last?.device.id == 3 && AudioDeviceRecorder.last!.isRunning, "a chosen microphone is recorded directly") }
    verify(AVAudioEngine.last == nil, "and the system default is never opened")
    AudioDeviceRecorder.refuse = true
    AudioInputDevice.systemDefault = .init(id: 5)
    session { verify(AVAudioEngine.last?.isRunning == true, "a microphone that will not open falls back to the system default") }
    AudioDeviceRecorder.refuse = false

    let tap = makeTap()
    try! rig.start(tap)
    let before = AudioDeviceRecorder.last!
    verify(try! rig.restart(tap, allowed: true) == .unchanged && before.isRunning, "a false alarm keeps recording")
    before.isCurrent = false
    verify(try! rig.restart(tap, allowed: true) == .restarted && !before.isRunning && AudioDeviceRecorder.last!.isRunning, "a changed format reopens it")
    follow(2)   // 录着录着拔了
    verify(try! rig.restart(tap, allowed: true) == .restarted && !AudioDeviceRecorder.last!.isRunning && AVAudioEngine.last!.isRunning,
           "unplugging the chosen microphone moves to the system default")
    choose(3)   // 又插回来了
    verify(try! rig.restart(tap, allowed: true) == .restarted && AudioDeviceRecorder.last!.isRunning && !AVAudioEngine.last!.isRunning,
           "plugging it back in returns to it")
    rig.stop(tap)

    let closed = makeTap()
    AVAudioEngine.fire = { if $0 == "record" { closed.close() } }
    try! rig.start(closed)
    AVAudioEngine.fire = { _ in }
    verify(!AudioDeviceRecorder.last!.isRunning, "cancelling while it opens closes it")
    rig.shutdown()
    AudioInputDevice.current = (nil, true)
    AudioInputDevice.systemDefault = nil
}
print("PASS: chosen microphone, changed default, refusal and unplugging")

// 多声道合成单声道
private func tone(_ channels: Int, _ gains: [Float], frames: Int = 4800, rate: Double = 48000, interleaved: Bool = false) -> AVAudioPCMBuffer {
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
    let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: interleaved, channelLayout: layout)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(frames))!
    b.frameLength = AVAudioFrameCount(frames)
    for c in 0..<channels { for i in 0..<frames {
        let v = gains[c] * sin(Float(i) * 2 * .pi * 440 / Float(rate))
        if interleaved { b.floatChannelData![0][i * channels + c] = v } else { b.floatChannelData![c][i] = v }
    } }
    return b
}
private func peak(_ b: AVAudioPCMBuffer) -> Float {
    (0..<Int(b.frameLength)).reduce(0) { max($0, abs(b.floatChannelData![0][$1])) }
}
for (channels, gains, name) in [(2, [0, 0.4], "second channel only"), (2, [0.4, 0.4], "both channels alike"), (4, [0, 0, 0.4, 0], "third of four"),
                                (8, [0.4, 0, 0, 0, 0, 0, 0, 0], "first of eight")] as [(Int, [Float], String)] {
    for interleaved in [false, true] {
        let request = SFSpeechAudioBufferRecognitionRequest(), tap = makeTap(request)
        let b = tone(channels, gains, interleaved: interleaved)
        tap.setInputFormat(b.format)
        tap.handle(b)
        verify(request.last?.format.channelCount == 1 && request.last?.frameLength == b.frameLength, "recognition gets one channel: " + name)
        verify(abs(peak(request.last!) - 0.4) < 0.01, "at the original loudness: " + name)
    }
}
do {
    var mixer = SpeechMonoMixer(), meter = SpeechLevelMeter()
    meter.configure(sampleRate: 48000)
    verify((meter.process(mixer.mix(tone(4, [0, 0, 0, 0.4]))).last ?? 0) > 0.5, "the level follows a voice on channel four")
    let one = pcm()
    verify(mixer.mix(one) === one, "a single channel passes through untouched")
    _ = mixer.mix(tone(2, [0.4, 0]))
    let moved = mixer.mix(tone(2, [0, 0.4]))
    let p = moved.floatChannelData![0]
    verify((1..<Int(moved.frameLength)).allSatisfy { abs(p[$0] - p[$0 - 1]) < 0.05 }, "moving to another channel does not click")
    let silent = mixer.mix(tone(2, [0, 0]))
    verify(peak(silent) == 0, "silence stays silent")
    // 会话中从双声道 48k 换到单声道 16k：仍按最初的单声道 48k 送
    let request = SFSpeechAudioBufferRecognitionRequest(), tap = makeTap(request)
    tap.setInputFormat(tone(2, [0.4, 0.4]).format)
    tap.handle(tone(2, [0.4, 0.4]))
    tap.setInputFormat(pcm().format)
    tap.handle(pcm(1600))
    verify(request.buffers == 2 && request.last?.format.sampleRate == 48000 && request.last?.format.channelCount == 1, "switching devices keeps one format")
}
print("PASS: multichannel input becomes one channel")
print("TOTAL \(total) offline audio checks · 0 failures")
