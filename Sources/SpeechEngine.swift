// SpeechEngine.swift — 语音识别引擎（SFSpeechRecognizer + AVAudioEngine）
//
// 设计要点
// - 会话编号：每次 start 自增；识别结果、电平、错误、设备变化等所有异步回调都先回到主线程，
//   再校验编号，旧会话的一律丢弃（杜绝会话重叠导致的「串话」）。
// - 麦克风不常驻：AVAudioEngine 实例复用（省去每次创建 I/O 单元的开销），但只在会话期间
//   prepare/start，结束立即 stop，菜单栏橙色麦克风指示只在说话时亮。
// - 提前开麦克风（warmUp）：一次按下停了一小会儿没动、多半要成为长按时，调用方先让麦克风开起来收着声音（只留最近 1 秒，
//   不识别、不落盘）。会话开始时接着用这路声音：麦克风已经在跑，不用再等它启动；开始之前 preRoll 秒内的那一截也送去识别
//   （手指还没按够时长就开口的头几个字）。按下没成为长按 → cancelWarm；没人管也会在 warmLifetime 后自己关。
//   蓝牙耳机不提前开：一开麦克风就切到通话模式，正在放的音乐会变声。
// - 收尾多听一小段（finish 的 tail）：松手时最后一个字往往还在嘴边 / 还在路上，再收 tail 秒才停麦克风。
// - 音频引擎不在主线程上碰：苹果的音频框架偶尔会在 inputNode / start 里卡住不返回（遇到过设备
//   变化后在查硬件格式里原地打转好几分钟），在主线程上整个应用跟着卡死，事件 tap 也停了。
//   所以引擎只在一条串行队列（AudioLane）上用，start 不等麦克风：会话先开，麦克风起来了声音
//   才进来；启动失败和会话中途出错一样走 onError。audioStartTimeout 内没起来就放弃这次，
//   整条队列连同引擎扔掉换新的（卡住的线程收不回来），下次按换一台新引擎；再卡就直接提示。
// - taskHint 选 .search：指令是「打开微信」「窗口靠左」「搜索 xxx」这类短句，词汇开放（应用名、
//   搜索词），.search 正是为短查询优化的语言模型；.confirmation 面向「是/否/取消」类封闭小词表，
//   对应用名、搜索词识别不利；.dictation 面向长句听写，短句时延更高、更倾向补全句子。
// - 自动结束（点按模式）：首个非空 partial 之后文本 1.2s 不变即结束；若此刻仍检测到明显人声
//   （自适应噪声底的简易 VAD），最多再宽限 0.8s，避免把说到一半的话截断；一直没说话 6s 结束。
//   一次会话最长 60s；按住说话放宽到 180s（松手才结束，不该被掐断）。苹果的在线识别单次大约只能听 1 分钟，
//   超过后识别器自己会结束，已经识别出来的文字照样保留。
// - 所有公开方法要求在主线程调用，所有回调都在主线程触发。
import Cocoa
import Speech
import AVFoundation
import QuartzCore

/// 引擎抛出的错误，`localizedDescription` 即中文描述
struct SpeechEngineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class SpeechEngine {
    static let shared = SpeechEngine()

    /// 窗口内录音不覆盖全局语音入口的回调，也不把草稿写入诊断日志。
    static func makePracticeEngine() -> SpeechEngine { SpeechEngine(privateSession: true) }
    private let privateSession: Bool
    private static weak var recordingOwner: SpeechEngine?

    // MARK: - 回调（全部在主线程）

    /// 实时识别文本（仅在文本变化时回调）
    var onPartial: ((String) -> Void)?
    /// 输入电平 0...1，约 30Hz，已平滑
    var onLevel: ((Float) -> Void)?
    /// 检测到说完 / 超时 / 识别器提前结束；调用方随后应调用 finish
    var onAutoEnd: (() -> Void)?
    /// 会话中出错且没有任何可用文本（中文描述）；此时会话已自动结束，finish 会立即返回空串
    var onError: ((String) -> Void)?

    /// 是否有进行中的会话（含 finish 等待最终结果的阶段）
    var isRunning: Bool { session != nil }
    /// 听写模式（输入框语音输入）：加标点、按长句优化。由调用方在 start 前设置
    var dictationMode = false

    /// 最近一次会话中发生的错误（中文）。finish 返回空文本时可据此提示原因；每次 start 清空。
    private(set) var lastError: String?

    // MARK: - 可调参数

    /// 出现文本后，文本保持不变多久视为说完
    static let silenceAfterSpeech: TimeInterval = 1.2
    /// 文本已稳定但仍检测到人声时，最多额外宽限多久
    static let voiceGraceExtension: TimeInterval = 0.8
    /// 人声消失多久才算真的停了
    static let voiceQuietRequired: TimeInterval = 0.35
    /// 自动结束模式下一直没说话的超时
    static let noSpeechTimeout: TimeInterval = 6
    /// 会话安全上限（自动结束模式）
    static let safetyLimit: TimeInterval = 60
    /// 按住说话模式的安全上限：松手才结束，这里只防松手丢了麦克风一直开着
    static let holdSafetyLimit: TimeInterval = 180
    /// contextualStrings 上限
    static let maxContextualStrings = 100
    /// 会话开始时，最多把开始之前这么久的声音一起送去识别（提前开着麦克风时才有）
    static let preRoll: TimeInterval = 0.5
    /// 提前开的麦克风最多开这么久，没等来会话就关掉
    static var warmLifetime: TimeInterval = 2.5
    /// 要用的麦克风是不是蓝牙（在音频队列上问）。测试里换掉
    static var inputIsBluetooth: () -> Bool = { AudioInputDevice.current.device?.isBluetooth == true }
    /// 麦克风多久没启动起来算系统音频卡住（平时几十到几百毫秒；蓝牙耳机切通话模式要一两秒）
    static var audioStartTimeout: TimeInterval = 3
    static let audioHungRetryMessage = "麦克风没响应，再试一次"
    static let audioHungMessage = "麦克风一直没响应（系统音频卡住了），退出重开 TapKite 能恢复"
    /// 只给调试通道用：大于 0 时每次启动麦克风先在音频队列上卡这么久再失败，模拟系统音频卡住
    static var debugStartHang: TimeInterval = 0

    // MARK: - 内部状态（仅主线程访问）

    private var recognizers: [String: SFSpeechRecognizer] = [:]
    private let recognitionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "tapkite.speech.recognition"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()
    /// 当前的音频队列和引擎；卡住的换新的
    private var lane: AudioLane!
    private var laneCount = 0
    /// 扔掉了、还卡着没缓过来的队列数（最多一条：再卡说明是系统的问题，新引擎也只会再卡一个线程）
    private var stuckLanes = 0
    private var sessionCounter: UInt64 = 0
    private var session: SpeechSession?
    /// 提前开着的麦克风（还没有会话）
    private var warm: SpeechWarm?
    /// 本地识别出过资源/服务类错误的语言：本次运行期间改用在线识别（避免每次都失败）
    private var onDeviceUnavailable = Set<String>()

    private init(privateSession: Bool = false) {
        self.privateSession = privateSession
        lane = makeLane()
    }

    // MARK: - 授权

    /// 语音识别与麦克风是否都已允许
    var isAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// 依次请求语音识别、麦克风授权（已决定的不再弹窗）。completion 在主线程，返回是否都已允许
    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        requestSpeechAuthorization { [weak self] in
            self?.requestMicrophoneAuthorization {
                completion(self?.isAuthorized ?? false)
            }
        }
    }

    private func requestSpeechAuthorization(_ next: @escaping () -> Void) {
        guard SFSpeechRecognizer.authorizationStatus() == .notDetermined else {
            DispatchQueue.main.async(execute: next)
            return
        }
        SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async(execute: next) }
    }

    private func requestMicrophoneAuthorization(_ next: @escaping () -> Void) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else {
            DispatchQueue.main.async(execute: next)
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async(execute: next) }
    }

    /// 例如「语音识别：已允许；麦克风：未决定」
    var authorizationSummary: String {
        let speech: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = "已允许"
        case .denied: speech = "已拒绝"
        case .restricted: speech = "受限制"
        case .notDetermined: speech = "未决定"
        @unknown default: speech = "未知"
        }
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "已允许"
        case .denied: mic = "已拒绝"
        case .restricted: mic = "受限制"
        case .notDetermined: mic = "未决定"
        @unknown default: mic = "未知"
        }
        return "语音识别：\(speech)；麦克风：\(mic)"
    }

    private func checkAuthorization() throws {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            throw SpeechEngineError(message: "尚未授权语音识别，请先在菜单中完成授权")
        case .denied:
            throw SpeechEngineError(message: "语音识别权限已被拒绝，请在「系统设置 › 隐私与安全性 › 语音识别」中允许 TapKite")
        case .restricted:
            throw SpeechEngineError(message: "语音识别在这台 Mac 上受到限制")
        @unknown default:
            throw SpeechEngineError(message: "语音识别权限状态未知")
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            throw SpeechEngineError(message: "尚未授权麦克风，请先在菜单中完成授权")
        case .denied:
            throw SpeechEngineError(message: "麦克风权限已被拒绝，请在「系统设置 › 隐私与安全性 › 麦克风」中允许 TapKite")
        case .restricted:
            throw SpeechEngineError(message: "麦克风在这台 Mac 上受到限制")
        @unknown default:
            throw SpeechEngineError(message: "麦克风权限状态未知")
        }
    }

    // MARK: - 预热（可选）

    /// 授权完成后调用一次：提前创建识别器与音频引擎，缩短首次长按的启动延迟。
    /// 不会打开麦克风；未授权或会话进行中时什么也不做。
    func prewarm(localeID: String = Settings.shared.localeID) {
        guard isAuthorized, session == nil else { return }
        _ = recognizer(for: localeID)
        onAudio { $0.prewarm() }
    }

    // MARK: - 提前开麦克风

    /// 提前开着麦克风、还没等来会话
    var isWarming: Bool { warm != nil }

    /// 一次按下多半要成为长按：先把麦克风开起来收着声音，会话开始时接着用（见文件开头）。
    /// 没授权、已经有会话、已经开着、音频队列上有事卡着时什么也不做；蓝牙输入不开。
    func warmUp() {
        guard !privateSession, isAuthorized, session == nil, warm == nil else { return }
        if let busy = lane.busyFor, busy >= 0.5 { return }
        let t0 = CACurrentMediaTime()
        let tap = SpeechTap(warmAt: t0)
        warm = SpeechWarm(tap: tap)
        let bluetooth = Self.inputIsBluetooth
        onAudio({ rig -> Result<Bool, Error> in
            if bluetooth() { return .success(false) }
            return Result { try rig.start(tap); return true }
        }) { [weak self] result in self?.warmStarted(tap, result, since: t0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.warmLifetime) { [weak self] in
            guard let self, self.warm?.tap === tap else { return }
            Log.diag(String(format: "[语音] 提前开的麦克风 %.1f 秒没等来会话，关掉", Self.warmLifetime))
            self.cancelWarm()
        }
    }

    /// 按下没成为长按（或者这次交给输入法听写了）：关掉提前开的麦克风，收着的声音丢掉
    func cancelWarm() { dropWarm(rebuild: false) }

    private func dropWarm(rebuild: Bool) {
        guard let w = warm else { return }
        warm = nil
        w.tap.close()
        let tap = w.tap
        onAudio { $0.stop(tap, rebuild: rebuild) }
    }

    /// 提前开麦克风那一下在音频队列上做完了。这时它可能还等着会话，也可能已经被会话接手
    private func warmStarted(_ tap: SpeechTap, _ result: Result<Bool, Error>, since t0: CFTimeInterval) {
        var started = false
        switch result {
        case .success(let ok): started = ok
        case .failure(let error): Log.diag("[语音] 提前开麦克风没成：\(error.localizedDescription)")
        }
        if let w = warm, w.tap === tap {
            if started {
                w.running = true
                Log.diag(String(format: "[语音] 麦克风提前开好了 %.0fms", (CACurrentMediaTime() - t0) * 1000))
            } else {
                warm = nil
                tap.close()
            }
            return
        }
        guard let s = session, s.tap === tap, !s.audioStopped else { return }
        s.audioWatchdog?.cancel()
        s.audioWatchdog = nil
        if started {
            s.audioStarting = false
            Log.diag(String(format: "[语音] 会话 #%llu 接手的麦克风就绪（提前开了 %.0fms）", s.id, (CACurrentMediaTime() - t0) * 1000))
        } else {
            startAudio(s)   // 没提前开成（蓝牙 / 出错）：照平时的办法现开
        }
    }

    // MARK: - 会话

    /// 开始一次识别会话。autoEnd = true 为点按模式（静音自动结束）；false 为按住说话模式。
    /// 若已有会话（包括正在等待最终结果的会话），旧会话会被静默丢弃，其回调不再触发。
    func start(localeID: String, contextualStrings: [String], autoEnd: Bool) throws {
        if let owner = Self.recordingOwner, owner !== self, owner.isRunning {
            throw SpeechEngineError(message: "另一处正在听写，请先结束录音")
        }
        let t0 = CACurrentMediaTime()
        if let old = session {
            Log.info("[语音] 新会话开始，丢弃旧会话 #\(old.id)")
            teardown(old, cancelTask: true)
        }
        lastError = nil

        try checkAuthorization()
        guard let recognizer = recognizer(for: localeID) else {
            throw SpeechEngineError(message: "不支持「\(localeID)」的语音识别")
        }
        guard recognizer.isAvailable else {
            throw SpeechEngineError(message: recognizer.supportsOnDeviceRecognition
                ? "语音识别暂时不可用，请稍后再试"
                : "语音识别暂时不可用：在线识别需要网络连接")
        }
        // 音频队列上还有事卡着没返回（上次启动、预热、设备切换时重开）：换一条新的；已经换过还卡着就直接提示
        if let busy = lane.busyFor, busy >= Self.audioStartTimeout, !abandonLane() {
            throw SpeechEngineError(message: Self.audioHungMessage)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = Settings.shared.preferOnDevice && recognizer.supportsOnDeviceRecognition
            && !onDeviceUnavailable.contains(localeID)
        request.addsPunctuation = dictationMode
        request.taskHint = dictationMode ? .dictation : .search
        request.contextualStrings = Self.sanitize(contextualStrings)

        sessionCounter &+= 1
        let sid = sessionCounter
        var tap = SpeechTap(sessionID: sid, request: request, owner: self, startedAt: t0)
        // 提前开着麦克风：接着用它（开始之前 preRoll 秒内收下的声音先送进识别）
        var adopted: (running: Bool, buffers: Int, seconds: Double)?
        if let w = warm {
            if let pre = w.tap.bind(sessionID: sid, request: request, owner: self, startedAt: t0, preRoll: Self.preRoll) {
                warm = nil
                tap = w.tap
                adopted = (w.running, pre.buffers, pre.seconds)
            } else {
                dropWarm(rebuild: false)
            }
        }
        let s = SpeechSession(id: sid, request: request, tap: tap, autoEnd: autoEnd)
        s.localeID = localeID
        s.onDevice = request.requiresOnDeviceRecognition
        s.adoptedWarm = adopted != nil
        Self.recordingOwner = self
        session = s
        if let a = adopted {
            if !a.running { armAudioWatchdog(s) }   // 提前开的那一下还没做完：照样盯着它别卡死
            Log.info(String(format: "[语音] 会话 #%llu 用上了提前开的麦克风%@，开始前的 %.0fms 声音一起送去识别",
                            sid, a.running ? "" : "（还在启动）", a.seconds * 1000))
        } else {
            startAudio(s)
        }
        s.task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            // 回调在 recognitionQueue（后台）上：统一回主线程并校验会话编号
            DispatchQueue.main.async { self?.handle(result: result, error: error, sessionID: sid) }
        }
        startTicker(s)
        Log.info(String(format: "[语音] 会话 #%llu 开始（%@，%@，%@，上下文词 %ld 个，启动耗时 %.0fms）",
                        sid, localeID,
                        request.requiresOnDeviceRecognition ? "本地识别" : "在线识别",
                        autoEnd ? "自动结束" : "按住说话",
                        request.contextualStrings.count,
                        (CACurrentMediaTime() - t0) * 1000))
    }

    /// 会话进行中切换自动结束（例如长按触发后很快松手 → 切到自动结束）
    func setAutoEnd(_ on: Bool) {
        guard let s = session, s.finishCompletion == nil, s.autoEnd != on else { return }
        s.autoEnd = on
        if on { s.autoEndArmedAt = CACurrentMediaTime() }
        Log.info("[语音] 会话 #\(s.id) 切换为\(on ? "自动结束" : "按住说话")模式")
    }

    /// 停止录音并等待最终结果（最多 timeout 秒）。completion 只调用一次（主线程），返回最佳文本（可能为空）。
    /// 没有会话时下一轮主循环回调空串。
    /// tail：先再收这么久的声音才停麦克风（松手结束时用：最后一个字往往还没说完）
    func finish(timeout: TimeInterval, tail: TimeInterval = 0, completion: @escaping (String) -> Void) {
        finishResult(timeout: timeout, tail: tail) { text, _ in completion(text) }
    }

    /// 保留普通听写的临时文本兜底，同时区分识别器无错误返回的非空最终结果。
    func finishResult(timeout: TimeInterval, tail: TimeInterval = 0, completion: @escaping (_ text: String, _ isFinal: Bool) -> Void) {
        guard let s = session else {
            DispatchQueue.main.async { completion("", false) }
            return
        }
        if let previous = s.finishCompletion {
            // 重复调用 finish：两个 completion 都拿到同一份结果
            s.finishCompletion = { text, isFinal in previous(text, isFinal); completion(text, isFinal) }
            return
        }
        s.finishCompletion = completion
        s.ticker?.invalidate()
        s.ticker = nil
        let sid = s.id
        // 停麦克风，然后等最终结果（最多 timeout）
        let wrapUp = { [weak self] in
            guard let self, let s = self.session, s.id == sid, s.finishCompletion != nil else { return }
            self.stopAudio(s)
            if s.taskEnded {
                // 识别任务已经结束（最终结果 / 出错），直接交付
                DispatchQueue.main.async { [weak self] in
                    guard let self, let s = self.session, s.id == sid else { return }
                    self.completeFinish(s)
                }
                return
            }
            let work = DispatchWorkItem { [weak self] in
                guard let self, let s = self.session, s.id == sid else { return }
                Log.info("[语音] 会话 #\(sid) 等待最终结果超时，使用已有文本")
                self.completeFinish(s)
            }
            s.finishTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, timeout), execute: work)
        }
        // 麦克风已经停了、识别已经结束的不用再多听
        guard tail > 0, !s.audioStopped, !s.taskEnded else { wrapUp(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + tail, execute: wrapUp)
    }

    /// 立即取消，不回调结果
    func cancel() {
        guard let s = session else { return }
        teardown(s, cancelTask: true)
        Log.info("[语音] 会话 #\(s.id) 已取消")
    }

    // MARK: - 识别器

    private func recognizer(for localeID: String) -> SFSpeechRecognizer? {
        if let r = recognizers[localeID] { return r }
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else { return nil }
        r.queue = recognitionQueue
        r.defaultTaskHint = .search
        recognizers[localeID] = r
        return r
    }

    private static func sanitize(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in list {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty, seen.insert(s).inserted else { continue }
            out.append(s)
            if out.count >= maxContextualStrings { break }
        }
        return out
    }

    // MARK: - 音频

    private func makeLane() -> AudioLane {
        laneCount += 1
        return AudioLane(number: laneCount) { [weak self] sid in self?.engineConfigurationChanged(sessionID: sid) }
    }

    /// 把一件音频引擎上的事交给当前的音频队列，做完回主线程 done（不等）
    private func onAudio<T>(_ work: @escaping (AudioRig) -> T, done: ((T) -> Void)? = nil) {
        let lane = self.lane!
        lane.pending.append(CACurrentMediaTime())
        let rig = lane.rig
        lane.queue.async { [weak self] in
            let r = work(rig)
            DispatchQueue.main.async {
                if !lane.pending.isEmpty { lane.pending.removeFirst() }
                if lane.abandoned, lane.pending.isEmpty, !lane.recovered {
                    lane.recovered = true
                    self?.stuckLanes -= 1
                    Log.info(String(format: "[语音] 扔掉的音频队列 #%ld 缓过来了（扔掉后 %.0f 秒）", lane.number, CACurrentMediaTime() - lane.abandonedAt))
                }
                done?(r)
            }
        }
    }

    /// 当前音频队列卡住了：扔掉，换一条新队列、新引擎。卡住的那条什么时候缓过来，自己关引擎、释放。
    /// 已经扔过一条还卡着就不再换（返回 false）：再卡说明是系统音频的问题，新引擎也只会再卡一个线程。
    @discardableResult
    private func abandonLane() -> Bool {
        guard stuckLanes == 0 else { return false }
        let old = lane!
        if let w = warm {   // 提前开的麦克风在这条队列上：一起不要了（没被接手的话）
            warm = nil
            w.tap.close()
        }
        onAudio { $0.shutdown() }
        old.abandoned = true
        old.abandonedAt = CACurrentMediaTime()
        stuckLanes += 1
        lane = makeLane()
        Log.info(String(format: "[语音] 音频队列 #%ld 卡住了（%.1f 秒没返回），换一台新的音频引擎", old.number, old.busyFor ?? 0))
        return true
    }

    /// 给会话开麦克风，不等结果：起来了声音才进识别请求；启动失败走 audioFailed（和会话中途出错一样）。
    /// audioStartTimeout 内没起来（系统音频卡在里面）也当失败，并换掉这条音频队列。
    private func startAudio(_ s: SpeechSession) {
        let sid = s.id, tap = s.tap, t0 = CACurrentMediaTime(), hang = Self.debugStartHang
        let watchdog = armAudioWatchdog(s)
        onAudio({ rig in Result { try rig.start(tap, debugHang: hang) } }) { [weak self] result in
            watchdog.cancel()
            guard let self, let s = self.session, s.id == sid, !s.audioStopped else { return }
            s.audioStarting = false
            s.audioWatchdog = nil
            switch result {
            case .success:
                Log.diag(String(format: "[语音] 会话 #%llu 麦克风就绪 %.0fms", sid, (CACurrentMediaTime() - t0) * 1000))
            case .failure(let error):
                self.audioFailed(s, (error as? SpeechEngineError)?.message ?? "麦克风中断")
            }
        }
    }

    /// 麦克风还在启动：audioStartTimeout 内没起来就当系统音频卡住了，这次放弃、换一条音频队列
    @discardableResult
    private func armAudioWatchdog(_ s: SpeechSession) -> DispatchWorkItem {
        let sid = s.id
        s.audioStarting = true
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, let s = self.session, s.id == sid, s.audioStarting, !s.audioStopped else { return }
            Log.info(String(format: "[语音] 会话 #%llu 麦克风 %.0f 秒没启动起来（系统音频没响应）", sid, Self.audioStartTimeout))
            let fresh = self.stuckLanes == 0
            self.audioFailed(s, fresh ? Self.audioHungRetryMessage : Self.audioHungMessage)
            self.abandonLane()
        }
        s.audioWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.audioStartTimeout, execute: watchdog)
        return watchdog
    }

    /// 停止录音（幂等）：关闭 tap（之后到的声音一律丢弃）→ endAudio；引擎在音频队列上停
    private func stopAudio(_ s: SpeechSession) {
        guard !s.audioStopped else { return }
        s.audioStopped = true
        s.restartWork?.cancel()
        s.restartWork = nil
        s.audioWatchdog?.cancel()
        s.audioWatchdog = nil
        s.tap.close()
        let tap = s.tap
        onAudio { $0.stop(tap) }
        s.request.endAudio()
    }

    /// 录音中音频设备配置变了（AudioRig 只在有会话在录时报）
    private func engineConfigurationChanged(sessionID sid: UInt64) {
        // 提前开着、还没有会话（tap 的会话编号是 0）：这路不要了，下次按新设备重开
        if sid == 0, warm != nil {
            Log.diag("[语音] 提前开着麦克风时音频设备变了，关掉")
            dropWarm(rebuild: true)
            return
        }
        // 通知发出时还是提前开着的、到这儿已经被会话接手了：算这个会话的
        guard let s = session, s.id == sid || (sid == 0 && s.adoptedWarm), !s.audioStopped else { return }
        let current = s.id
        Log.info("[语音] 会话 #\(s.id) 中音频设备配置变化，准备重启录音")
        s.restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restartAudio(sessionID: current) }
        s.restartWork = work
        // 去抖：设备切换时通知往往连发多次
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func restartAudio(sessionID sid: UInt64) {
        guard let s = session, s.id == sid, !s.audioStopped else { return }
        s.restartWork = nil
        let tap = s.tap, allowed = s.restarts < 3
        onAudio({ rig in Result { try rig.restart(tap, allowed: allowed) } }) { [weak self] result in
            guard let self, let s = self.session, s.id == sid, !s.audioStopped else { return }
            switch result {
            case .success(.unchanged): break
            case .success(.restarted):
                s.restarts += 1
                Log.info("[语音] 会话 #\(sid) 已在新的输入设备上恢复录音")
            case .success(.tooMany):
                self.audioFailed(s, "音频输入设备反复变化，录音已停止")
            case .failure(let error):
                self.audioFailed(s, (error as? SpeechEngineError)?.message ?? "麦克风中断")
            }
        }
    }

    /// 录音无法继续：已有文本 → 走自动结束（finish 会立即返回已有文本）；否则报错并结束会话
    private func audioFailed(_ s: SpeechSession, _ message: String) {
        lastError = message
        Log.info("[语音] 会话 #\(s.id) 录音失败：\(message)")
        if !s.lastText.isEmpty {
            stopAudio(s)
            fireAutoEnd(s, reason: message)
        } else {
            teardown(s, cancelTask: true)
            onError?(message)
        }
    }

    // MARK: - 电平 / 自动结束

    fileprivate func deliverLevel(_ level: Float, sessionID: UInt64) {
        guard let s = session, s.id == sessionID, !s.audioStopped else { return }
        s.updateVoiceActivity(level, now: CACurrentMediaTime())
        onLevel?(level)
    }

    private func startTicker(_ s: SpeechSession) {
        let sid = s.id
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self, let s = self.session, s.id == sid else { timer.invalidate(); return }
            self.tick(s)
        }
        RunLoop.main.add(t, forMode: .common)  // 菜单追踪等模式下也要能触发
        s.ticker = t
    }

    private func tick(_ s: SpeechSession) {
        guard !s.autoEndFired, s.finishCompletion == nil, !s.audioStopped else { return }
        let now = CACurrentMediaTime()
        let limit = s.autoEnd ? Self.safetyLimit : Self.holdSafetyLimit
        if now - s.startedAt >= limit {
            fireAutoEnd(s, reason: "达到 \(Int(limit)) 秒上限")
            return
        }
        guard s.autoEnd else { return }
        let base = max(s.startedAt, s.autoEndArmedAt)
        let voiceQuiet = now - s.lastVoiceAt
        if s.lastText.isEmpty {
            let waited = now - base
            // 还在出声（识别结果可能滞后）就稍等，但最多多等 2s
            if (waited >= Self.noSpeechTimeout && voiceQuiet >= 0.8) || waited >= Self.noSpeechTimeout + 2 {
                fireAutoEnd(s, reason: "一直没有说话")
            }
        } else {
            let textQuiet = now - max(s.lastTextChangeAt, base)
            if textQuiet >= Self.silenceAfterSpeech
                && (voiceQuiet >= Self.voiceQuietRequired || textQuiet >= Self.silenceAfterSpeech + Self.voiceGraceExtension) {
                fireAutoEnd(s, reason: "文本 \(String(format: "%.1f", textQuiet))s 未变化")
            }
        }
    }

    private func fireAutoEnd(_ s: SpeechSession, reason: String) {
        guard !s.autoEndFired, session === s else { return }
        s.autoEndFired = true
        s.ticker?.invalidate()
        s.ticker = nil
        Log.info("[语音] 会话 #\(s.id) 自动结束：\(reason)")
        // 保险：调用方若迟迟不调 finish，3s 后先关掉麦克风（会话保留，finish 仍可取结果）
        let sid = s.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let s = self.session, s.id == sid, s.finishCompletion == nil, !s.audioStopped else { return }
            Log.info("[语音] 会话 #\(sid) 自动结束后未收到 finish，先停止录音")
            self.stopAudio(s)
        }
        onAutoEnd?()
    }

    // MARK: - 识别结果

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, sessionID: UInt64) {
        guard let s = session, s.id == sessionID else { return }  // 旧会话：丢弃
        if let result {
            let raw = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = s.merge(raw: raw, now: CACurrentMediaTime())
            if s.firstResultAt == nil {
                s.firstResultAt = CACurrentMediaTime()
                Log.diag(String(format: "[语音] 会话 #%llu 首个识别结果 %.0fms", s.id, (s.firstResultAt! - s.startedAt) * 1000))
            }
            if !text.isEmpty, text != s.lastText {
                s.lastText = text
                s.lastTextChangeAt = CACurrentMediaTime()
                onPartial?(text)
            }
            if result.isFinal {
                // 若同时报错或任务已因错误结束，仍可用 lastText 听写，但不能据此提交 AI 练习。
                if error == nil, !s.taskEnded { s.finalText = text }
                s.taskEnded = true
                if s.finishCompletion != nil {
                    completeFinish(s)
                } else {
                    // 识别器在 finish 之前就给出了最终结果（例如长时间停顿后自行收尾）
                    stopAudio(s)
                    fireAutoEnd(s, reason: "识别器提前给出最终结果")
                }
                return
            }
        }
        guard let error else { return }

        s.taskEnded = true
        let desc = Self.describe(error)
        Log.info("[语音] 会话 #\(s.id) 识别任务结束：\(Self.brief(error))")
        if s.onDevice, desc != nil, s.bestText.isEmpty, (error as NSError).domain == "kLSRErrorDomain" {
            onDeviceUnavailable.insert(s.localeID)
            Log.info("[语音] 本地识别不可用（\(s.localeID)），本次运行后续会话改用在线识别")
            // 还在录音（典型：系统听写关闭，开始即报 201）：本次会话直接改用在线识别重来，不让用户再按一次
            if s.finishCompletion == nil, restartOnline(s) { return }
        }
        if s.finishCompletion != nil {
            if let desc, s.bestText.isEmpty { lastError = desc }
            completeFinish(s)  // 已有 partial 时返回 partial
            return
        }
        guard let desc else { return }  // 取消类：只等 finish/cancel 收尾
        lastError = desc
        if !s.lastText.isEmpty || Self.isNoSpeech(error) {
            // 有文本，或只是「没听到说话」：按说完处理，finish 会立即返回已有文本
            stopAudio(s)
            fireAutoEnd(s, reason: desc)
        } else {
            teardown(s, cancelTask: false)
            onError?(desc)
        }
    }

    private func restartOnline(_ s: SpeechSession) -> Bool {
        let old = s.request
        teardown(s, cancelTask: false)
        let saved = dictationMode
        dictationMode = old.taskHint == .dictation
        defer { dictationMode = saved }
        do {
            try start(localeID: s.localeID, contextualStrings: old.contextualStrings, autoEnd: s.autoEnd)
            return true
        } catch {
            Log.info("[语音] 改用在线识别失败：\(error.localizedDescription)")
            return false
        }
    }

    private func completeFinish(_ s: SpeechSession) {
        guard let completion = s.finishCompletion else { return }
        s.finishCompletion = nil
        let text = s.bestText
        teardown(s, cancelTask: !s.taskEnded)
        Log.info(String(format: "[语音] 会话 #%llu 结束，结果「%@」（总时长 %.1fs）", s.id, privateSession ? "窗口内听写" : text, CACurrentMediaTime() - s.startedAt))
        completion(text, s.finalText?.isEmpty == false)
    }

    private func teardown(_ s: SpeechSession, cancelTask: Bool) {
        s.ticker?.invalidate()
        s.ticker = nil
        s.finishTimeout?.cancel()
        s.finishTimeout = nil
        s.restartWork?.cancel()
        s.restartWork = nil
        s.audioWatchdog?.cancel()
        s.audioWatchdog = nil
        stopAudio(s)
        if cancelTask { s.task?.cancel() }
        s.task = nil
        s.finishCompletion = nil
        if session === s { session = nil }
    }

    // MARK: - 错误描述

    private static func isNoSpeech(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110
    }

    private static func brief(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code) \(ns.localizedDescription)"
    }

    /// 把识别错误翻译成中文；返回 nil 表示「请求被取消」这类无需提示的情况
    static func describe(_ error: Error) -> String? {
        let ns = error as NSError
        switch ns.domain {
        case "kAFAssistantErrorDomain":
            switch ns.code {
            case 216: return nil                                   // 请求被取消
            case 1110: return "没有听到说话"
            case 1700: return "语音识别不可用，请确认已在「系统设置 › 键盘 › 听写」中开启听写"
            case 1101, 1107: return "与语音识别服务的连接中断，请重试"
            case 203: return "语音识别服务暂时不可用，请稍后重试"
            default: break
            }
        case "kLSRErrorDomain":
            switch ns.code {
            case 301: return nil                                   // 请求被取消
            case 201: return "本地语音识别不可用，请在「系统设置 › 键盘 › 听写」中开启听写"
            case 102: return "本地语音识别模型尚未就绪，请稍后再试或关闭「优先本地识别」"
            default: break
            }
        case NSURLErrorDomain:
            return "网络连接失败，在线语音识别不可用（可开启「优先本地识别」）"
        default:
            break
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSURLErrorDomain {
            return "网络连接失败，在线语音识别不可用（可开启「优先本地识别」）"
        }
        return "语音识别失败：\(ns.localizedDescription)（\(ns.domain) \(ns.code)）"
    }
}

// MARK: - 会话状态（主线程）

fileprivate final class SpeechSession {
    let id: UInt64
    let request: SFSpeechAudioBufferRecognitionRequest
    let tap: SpeechTap
    var task: SFSpeechRecognitionTask?
    var autoEnd: Bool
    var localeID = ""
    var onDevice = false
    let startedAt: CFTimeInterval
    var autoEndArmedAt: CFTimeInterval

    var lastText = ""
    var finalText: String?
    var lastTextChangeAt: CFTimeInterval = 0
    var firstResultAt: CFTimeInterval?

    // 简易人声检测：自适应噪声底（下降快、上升慢），电平明显高于噪声底即视为在说话
    var noiseFloor: Float = -1
    var lastVoiceAt: CFTimeInterval = 0

    var autoEndFired = false
    var audioStopped = false
    var taskEnded = false
    var restarts = 0

    var ticker: Timer?
    var finishCompletion: ((String, Bool) -> Void)?
    var finishTimeout: DispatchWorkItem?
    var restartWork: DispatchWorkItem?
    /// 麦克风还在启动（音频队列上的 start 没返回）
    var audioStarting = false
    var audioWatchdog: DispatchWorkItem?
    /// 用的是提前开着的那路麦克风
    var adoptedWarm = false

    init(id: UInt64, request: SFSpeechAudioBufferRecognitionRequest, tap: SpeechTap, autoEnd: Bool) {
        self.id = id
        self.request = request
        self.tap = tap
        self.autoEnd = autoEnd
        startedAt = tap.startedAt
        autoEndArmedAt = tap.startedAt
    }

    // 分段拼接：部分系统版本在停顿后会「另起一段」，新结果只含停顿后的内容
    private var committed = ""
    private var lastRaw = ""
    private var lastRawAt: CFTimeInterval = 0

    var bestText: String {
        if let f = finalText, !f.isEmpty { return f }
        return lastText
    }

    /// 把识别器的原始结果合并成完整文本。只有同时满足「停顿 ≥0.6s、与上一段没有公共前缀、
    /// 新文本不到上一段一半长、也不是上一段的子串」才认定为另起一段——正常的改写（如「达开」→「打开」）不会触发。
    func merge(raw: String, now: CFTimeInterval) -> String {
        guard !raw.isEmpty else { return "" }
        defer { lastRaw = raw; lastRawAt = now }
        if !committed.isEmpty && raw.hasPrefix(committed) {
            committed = ""          // 识别器自己把前文带回来了（例如最终结果是全文）
            return raw
        }
        if !lastRaw.isEmpty, now - lastRawAt >= 0.6,
           raw.first != lastRaw.first, raw.count * 2 <= lastRaw.count, !lastRaw.contains(raw) {
            committed = Self.join(committed, lastRaw)
        }
        return Self.join(committed, raw)
    }

    private static func join(_ a: String, _ b: String) -> String {
        guard let x = a.last, let y = b.first else { return a + b }
        // 拉丁文字之间补空格；中文直接拼接
        let needsSpace = x.isASCII && y.isASCII && (x.isLetter || x.isNumber) && (y.isLetter || y.isNumber)
        return needsSpace ? a + " " + b : a + b
    }

    func updateVoiceActivity(_ level: Float, now: CFTimeInterval) {
        if noiseFloor < 0 { noiseFloor = level; return }
        if level < noiseFloor {
            noiseFloor += (level - noiseFloor) * 0.3
        } else {
            noiseFloor += (level - noiseFloor) * 0.01   // 30Hz 下约 3s 的时间常数
        }
        if level > max(0.28, noiseFloor + 0.14) { lastVoiceAt = now }
    }
}

/// 提前开着的麦克风（主线程）
fileprivate final class SpeechWarm {
    let tap: SpeechTap
    /// 音频队列上那一下 start 已经做完、声音在进来了
    var running = false
    init(tap: SpeechTap) { self.tap = tap }
}

// MARK: - 音频引擎（只在自己那条串行队列上访问）

/// 一条音频队列和它上面的引擎。pending 等只在主线程访问。
fileprivate final class AudioLane {
    let number: Int
    let queue: DispatchQueue
    let rig: AudioRig
    /// 交给 queue 还没做完的事的提交时间（串行队列按顺序做完，先进先出）
    var pending: [CFTimeInterval] = []
    var abandoned = false
    var abandonedAt: CFTimeInterval = 0
    var recovered = false

    init(number: Int, onConfigurationChange: @escaping (UInt64) -> Void) {
        self.number = number
        queue = DispatchQueue(label: "tapkite.speech.audio.\(number)", qos: .userInitiated)
        rig = AudioRig(queue: queue, onConfigurationChange: onConfigurationChange)
    }

    /// 最早一件没做完的事已经等了多久；没有就是 nil
    var busyFor: TimeInterval? { pending.first.map { CACurrentMediaTime() - $0 } }
}

/// AVAudioEngine 的实际操作。除 init 外只在 queue 上调用。
fileprivate final class AudioRig {
    enum Restart { case unchanged, restarted, tooMany }

    private let queue: DispatchQueue
    /// 录音中设备配置变了（主线程回调，参数是正在录的会话编号）
    private let onConfigurationChange: (UInt64) -> Void
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var needsRebuild = false
    /// 现在这台引擎是照着哪个设备建的（引擎只录系统默认的）
    private var builtFor: AudioDeviceID?
    /// 在设置里选了麦克风时用它录，不经过引擎
    private var recorder: AudioDeviceRecorder?
    /// 正在录哪个设备
    private var recordingFrom: AudioDeviceID?
    /// 正在往里送声音的 tap；没在录时为 nil
    private var tap: SpeechTap?

    init(queue: DispatchQueue, onConfigurationChange: @escaping (UInt64) -> Void) {
        self.queue = queue
        self.onConfigurationChange = onConfigurationChange
    }

    deinit {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
    }

    /// 提前创建引擎、读一次输入格式（不开麦克风）
    func prewarm() {
        guard AudioInputDevice.current.following else { return }   // 选了麦克风：不碰系统默认的那个
        _ = engine(forceRebuild: false).inputNode.outputFormat(forBus: 0)
    }

    private func engine(forceRebuild: Bool) -> AVAudioEngine {
        // 引擎停着时换了默认输入或换了设置，不一定有通知：每次用之前自己核对一遍，免得还录着原来那个
        let device = AudioInputDevice.systemDefault?.id
        if let e = engine, !needsRebuild, !forceRebuild, builtFor == device { return e }
        release()
        let e = AVAudioEngine()
        builtFor = device
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: e, queue: nil
        ) { [weak self, weak e] _ in
            guard let self else { return }
            self.queue.async { if let e { self.configurationChanged(e) } }
        }
        engine = e
        needsRebuild = false
        return e
    }

    private func configurationChanged(_ e: AVAudioEngine) {
        guard e === engine else { return }
        // 空闲时设备变化：下次重建引擎，免得拿到过期的输入格式
        guard let tap else { needsRebuild = true; return }
        let sid = tap.sessionID, cb = onConfigurationChange
        DispatchQueue.main.async { cb(sid) }
    }

    /// 从设置里选的麦克风录。没选、或者打不开返回 false（改用系统默认的）
    private func startChosen(_ tap: SpeechTap) -> Bool {
        let (device, following) = AudioInputDevice.current
        guard !following, let device else { return false }
        do {
            let r = try AudioDeviceRecorder(device)
            tap.setInputFormat(r.format)
            guard !tap.isClosed else { return true }
            let changed = onConfigurationChange
            try r.start(onBuffer: { tap.handle($0) }, onChange: { changed(tap.sessionID) })
            guard !tap.isClosed else { r.stop(); return true }
            recorder = r
            recordingFrom = device.id
            self.tap = tap
            return true
        } catch {
            Log.info("[语音] 选中的麦克风用不了，改用系统默认：\((error as? SpeechEngineError)?.message ?? error.localizedDescription)")
            return false
        }
    }

    /// 安装 tap 并启动引擎；失败时重建引擎再试一次，仍失败则抛出中文错误
    func start(_ tap: SpeechTap, debugHang: TimeInterval = 0) throws {
        guard !tap.isClosed else { return }
        if debugHang > 0 {
            Thread.sleep(forTimeInterval: debugHang)
            throw SpeechEngineError(message: "调试：模拟系统音频卡住 \(debugHang) 秒")
        }
        if startChosen(tap) { return }
        var startError: Error?
        for attempt in 0..<2 {
            guard !tap.isClosed else { return }
            let e = engine(forceRebuild: attempt > 0)
            guard !tap.isClosed else { return }
            let input = e.inputNode
            input.removeTap(onBus: 0)   // 防御：残留的 tap 会让 installTap 直接崩溃
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                if attempt == 0 { continue }  // 引擎可能持有过期的设备信息，重建后再确认一次
                throw SpeechEngineError(message: "没有可用的麦克风（未检测到音频输入设备）")
            }
            guard input.formatMatchesHardware else {
                if attempt == 0 { continue }
                throw SpeechEngineError(message: "麦克风正在切换，请再试一次")
            }
            guard !tap.isClosed else { return }
            tap.setInputFormat(format)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                tap.handle(buffer)
            }
            // 设备切换时 prepare/start 都可能长时间阻塞。取消在主线程关闭 tap，
            // 所以不能持锁调用硬件。每次系统调用返回时重新核对，并立即拆除过期的输入。
            if !tap.isClosed { e.prepare() }
            do {
                if !tap.isClosed { try e.start() }
                guard !tap.isClosed else {
                    e.stop()
                    input.removeTap(onBus: 0)
                    return
                }
                self.tap = tap
                recordingFrom = builtFor
                return
            } catch {
                input.removeTap(onBus: 0)
                e.stop()
                needsRebuild = true
                guard !tap.isClosed else { return }
                startError = error
                Log.info("[语音] 启动音频引擎失败（第 \(attempt + 1) 次）：\(error)")
            }
        }
        throw SpeechEngineError(message: "无法启动麦克风：\(startError?.localizedDescription ?? "未知错误")")
    }

    /// 停止录音；只停这个 tap 自己开的（晚到的旧会话停止不碰新会话）。rebuild：设备变了，下次换一台新引擎
    func stop(_ tap: SpeechTap, rebuild: Bool = false) {
        guard self.tap === tap else { return }
        self.tap = nil
        recordingFrom = nil
        recorder?.stop()
        recorder = nil
        if rebuild { needsRebuild = true }
        guard let e = engine else { return }
        e.stop()
        e.inputNode.removeTap(onBus: 0)
    }

    /// 录音中设备变了：引擎还在跑、格式没变就是误报；否则换一台新引擎按新格式重装 tap
    /// （旧引擎可能还记着旧设备的格式，按它装 tap 会抛异常让整个应用崩溃）。
    /// 新设备格式不同也没关系：tap 内部会用 AVAudioConverter 转回本次识别请求的原始格式。
    func restart(_ tap: SpeechTap, allowed: Bool) throws -> Restart {
        guard self.tap === tap else { return .unchanged }   // 已经停了
        if tap.isClosed { stop(tap); return .unchanged }
        let wanted = AudioInputDevice.current.device?.id
        if let r = recorder {
            if r.isRunning, recordingFrom == wanted, r.isCurrent { return .unchanged }
        } else if let e = engine, e.isRunning, recordingFrom == wanted, let cur = tap.currentInputFormat,
           e.inputNode.outputFormat(forBus: 0).isSameStream(as: cur) {
            return .unchanged
        }
        stop(tap)
        guard !tap.isClosed else { return .unchanged }
        guard allowed else { return .tooMany }
        needsRebuild = true
        try start(tap)
        return self.tap === tap ? .restarted : .unchanged
    }

    /// 这条队列不用了：关掉引擎、释放
    func shutdown() {
        tap = nil
        release()
    }

    private func release() {
        recorder?.stop()
        recorder = nil
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        guard let e = engine else { return }
        engine = nil
        e.stop()
        e.inputNode.removeTap(onBus: 0)
    }
}

// MARK: - 音频 tap（在音频线程上运行，内部加锁）

fileprivate final class SpeechTap {
    private var _sessionID: UInt64
    private var _startedAt: CFTimeInterval
    /// nil = 提前开着、还没接上会话：声音先收在 ring 里
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private weak var owner: SpeechEngine?
    /// 提前开着时收下的声音（拷贝），只留最近 ringKeep 秒
    private var ring: [(at: CFTimeInterval, buffer: AVAudioPCMBuffer)] = []
    static let ringKeep: TimeInterval = 1

    private let lock = NSLock()
    private var closed = false
    private var targetFormat: AVAudioFormat?     // 本次识别请求的格式（首个输入格式合成单声道后）
    private var inputFormat: AVAudioFormat?
    private var mixer = SpeechMonoMixer()
    private var converter: AVAudioConverter?     // 会话中切换了输入设备且采样率不同时使用
    private var meter = SpeechLevelMeter()
    private var gotFirstBuffer = false

    init(sessionID: UInt64, request: SFSpeechAudioBufferRecognitionRequest, owner: SpeechEngine, startedAt: CFTimeInterval) {
        _sessionID = sessionID
        self.request = request
        self.owner = owner
        _startedAt = startedAt
    }

    /// 提前开麦克风用：还没有会话（编号 0），声音先收着，会话开始时 bind
    init(warmAt: CFTimeInterval) {
        _sessionID = 0
        request = nil
        owner = nil
        _startedAt = warmAt
    }

    var sessionID: UInt64 { lock.withLock { _sessionID } }
    var startedAt: CFTimeInterval { lock.withLock { _startedAt } }

    /// 接上会话（主线程）：收着的声音里不早于 startedAt - preRoll 的先送进识别，之后到的直接送。
    /// 返回先送进去了多少（已经关了 / 已经接过会话返回 nil）
    func bind(sessionID: UInt64, request: SFSpeechAudioBufferRecognitionRequest, owner: SpeechEngine, startedAt: CFTimeInterval,
              preRoll: TimeInterval) -> (buffers: Int, seconds: Double)? {
        lock.lock(); defer { lock.unlock() }
        guard !closed, self.request == nil else { return nil }
        var count = 0, seconds = 0.0
        for item in ring where item.at >= startedAt - preRoll {
            request.append(item.buffer)
            count += 1
            seconds += Double(item.buffer.frameLength) / max(item.buffer.format.sampleRate, 1)
        }
        ring = []
        self.request = request
        self.owner = owner
        _sessionID = sessionID
        _startedAt = startedAt
        return (count, seconds)
    }

    var currentInputFormat: AVAudioFormat? {
        lock.lock(); defer { lock.unlock() }
        return inputFormat
    }

    var isClosed: Bool { lock.withLock { closed } }

    /// 音频队列上调用（此时引擎已停止）
    func setInputFormat(_ f: AVAudioFormat) {
        lock.lock(); defer { lock.unlock() }
        inputFormat = f
        mixer = SpeechMonoMixer()
        meter.configure(sampleRate: f.sampleRate)
        let mono = SpeechMonoMixer.output(for: f)
        if let target = targetFormat {
            converter = mono.isSameStream(as: target) ? nil : AVAudioConverter(from: mono, to: target)
        } else {
            targetFormat = mono
            converter = nil
        }
    }

    /// 之后到达的缓冲一律丢弃（主线程调用，不等引擎停下）
    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }

    /// 音频线程
    func handle(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        if closed { lock.unlock(); return }
        let mono = mixer.mix(buffer)
        var out: AVAudioPCMBuffer? = mono
        if let conv = converter, let target = targetFormat { out = Self.convert(mono, with: conv, to: target) }
        guard let request else {
            // 提前开着、还没有会话：收着最近的一段（拷贝一份：引擎可能复用这块缓冲）
            if let out, let copy = Self.copy(out) {
                let now = CACurrentMediaTime()
                ring.append((now, copy))
                while let first = ring.first, now - first.at > Self.ringKeep { ring.removeFirst() }
            }
            lock.unlock()
            return
        }
        if let out { request.append(out) }
        let levels = meter.process(mono)
        let chunk = meter.chunkDuration
        let first = !gotFirstBuffer
        gotFirstBuffer = true
        let sid = _sessionID, startedAt = _startedAt
        lock.unlock()

        if first {
            let latency = (CACurrentMediaTime() - startedAt) * 1000
            DispatchQueue.main.async {
                Log.diag(String(format: "[语音] 会话 #%llu 首个音频缓冲 %.0fms（%ld 帧）", sid, latency, Int(buffer.frameLength)))
            }
        }
        // 一个大缓冲（macOS 上常见 100ms）会切出多个电平值：按时间错开投递，保持约 30Hz 的平滑节奏
        for (i, v) in levels.enumerated() {
            let deliver: () -> Void = { [weak owner] in owner?.deliverLevel(v, sessionID: sid) }
            if i == 0 {
                DispatchQueue.main.async(execute: deliver)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + chunk * Double(i), execute: deliver)
            }
        }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(buffer.frameLength, 1)) else { return nil }
        out.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(out.mutableAudioBufferList)
        for (a, b) in zip(from, to) {
            guard let src = a.mData, let dst = b.mData else { continue }
            memcpy(dst, src, Int(min(a.mDataByteSize, b.mDataByteSize)))
        }
        return out
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with conv: AVAudioConverter, to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = target.sampleRate / max(buffer.format.sampleRate, 1)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = conv.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow   // 流式转换：保留转换器内部状态
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0 else { return nil }
        return out
    }
}

// MARK: - 多声道合成单声道

/// 系统的在线识别实际只听单声道，或双声道的第 1 路：麦克风插在声卡的第 2 路，或者声卡有 4 路、8 路时一个字也出不来。
/// 所以送去识别前先合成一路。按各路的能量加权：只有一路有声音时音量不变，几路一样时也不会叠到爆音，空着的几路不添底噪。
struct SpeechMonoMixer {
    private var energy: [Double] = []
    private var weights: [Float] = []

    /// 合成后的格式。本来就是单声道、或者不是浮点（引擎给的都是浮点）时原样
    static func output(for f: AVAudioFormat) -> AVAudioFormat {
        guard f.channelCount > 1, f.commonFormat == .pcmFormatFloat32 else { return f }
        return AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: 1) ?? f
    }

    mutating func mix(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let format = Self.output(for: buffer.format)
        let frames = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
        guard format !== buffer.format, format.channelCount == 1, channels > 1, let data = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(buffer.frameLength, 1)), let mono = out.floatChannelData?[0]
        else { return buffer }
        out.frameLength = buffer.frameLength
        guard frames > 0 else { return out }
        let interleaved = buffer.format.isInterleaved, stride = buffer.stride
        func channel(_ c: Int) -> UnsafeMutablePointer<Float> { interleaved ? data[0] + c : data[c] }

        // 起声立刻跟上，停下来慢慢放（约半秒），免得字和字之间的空隙里来回换
        let keep = pow(0.5, Double(frames) / buffer.format.sampleRate / 0.25)
        if energy.count != channels { energy = Array(repeating: 0, count: channels) }
        for c in 0..<channels {
            let p = channel(c)
            var sum = 0.0
            for i in 0..<frames { let v = Double(p[i * stride]); sum += v * v }
            energy[c] = max(sum / Double(frames), energy[c] * keep)
        }
        let total = energy.reduce(0, +)
        let next = total > 0 ? energy.map { Float($0 / total) } : Array(repeating: 1 / Float(channels), count: channels)
        let from = weights.count == channels ? weights : next
        weights = next
        // 权重在 10 毫秒里渐变，不出咔哒声
        let ramp = min(frames, max(1, Int(buffer.format.sampleRate / 100)))
        for i in 0..<frames { mono[i] = 0 }
        for c in 0..<channels where from[c] > 0 || next[c] > 0 {
            let p = channel(c), a = from[c], b = next[c]
            for i in 0..<ramp { mono[i] += p[i * stride] * (a + (b - a) * Float(i) / Float(ramp)) }
            for i in ramp..<max(ramp, frames) { mono[i] += p[i * stride] * b }
        }
        return out
    }
}

// MARK: - 电平计（RMS → dB(-50…0) → 0…1，指数平滑，约 30Hz 一个值）

struct SpeechLevelMeter {
    private(set) var chunkFrames = 1600
    private(set) var chunkDuration: Double = 1.0 / 30
    private var sumSquares: Double = 0
    private var accumulated = 0
    private var smoothed: Float = 0

    mutating func configure(sampleRate: Double) {
        guard sampleRate > 0 else { return }
        chunkFrames = max(256, Int(sampleRate / 30))
        chunkDuration = Double(chunkFrames) / sampleRate
        sumSquares = 0
        accumulated = 0
    }

    mutating func process(_ buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return [] }
        let interleaved = buffer.format.isInterleaved
        let stride = buffer.stride
        var out: [Float] = []
        var i = 0
        while i < frames {
            let n = min(chunkFrames - accumulated, frames - i)
            var acc: Double = 0
            if let data = buffer.floatChannelData {
                for c in 0..<channels {
                    let p = interleaved ? data[0] : data[c]
                    for j in i..<(i + n) {
                        let v = Double(interleaved ? p[j * stride + c] : p[j * stride])
                        acc += v * v
                    }
                }
            } else if let data = buffer.int16ChannelData {
                for c in 0..<channels {
                    let p = interleaved ? data[0] : data[c]
                    for j in i..<(i + n) {
                        let v = Double(interleaved ? p[j * stride + c] : p[j * stride]) / 32768
                        acc += v * v
                    }
                }
            } else {
                return []
            }
            sumSquares += acc / Double(channels)
            accumulated += n
            i += n
            if accumulated >= chunkFrames {
                out.append(push(rms: (sumSquares / Double(accumulated)).squareRoot()))
                sumSquares = 0
                accumulated = 0
            }
        }
        return out
    }

    private mutating func push(rms: Double) -> Float {
        let db = 20 * log10(max(rms, 1e-7))
        let normalized = Float((min(max(db, -50), 0) + 50) / 50)
        // 起音快、释放慢，光球跟嘴型更「跟手」
        let k: Float = normalized > smoothed ? 0.55 : 0.2
        smoothed += (normalized - smoothed) * k
        return smoothed
    }
}

fileprivate extension AVAudioFormat {
    func isSameStream(as other: AVAudioFormat) -> Bool {
        sampleRate == other.sampleRate
            && channelCount == other.channelCount
            && commonFormat == other.commonFormat
            && isInterleaved == other.isInterleaved
    }
}

extension AVAudioInputNode {
    /// 装 tap 前确认格式和硬件对得上：设备刚切换时引擎可能还记着旧的采样率，
    /// 这时 installTap 抛的是 ObjC 异常，Swift 接不住，整个应用直接崩溃
    var formatMatchesHardware: Bool { outputFormat(forBus: 0).sampleRate == inputFormat(forBus: 0).sampleRate }
}
