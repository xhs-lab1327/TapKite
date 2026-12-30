// MicLevelMonitor.swift — 只听音量的麦克风（交给输入法听写时给胶囊的声纹用）
//
// 交给豆包等输入法听写时，录音和识别都在输入法里，TapKite 自己没开麦克风，胶囊的声纹就一直不动。
// 这里另开一路麦克风，只算音量：不录音、不识别、不留任何声音。
// 只在已经授权麦克风时才开：没授权就不开，免得这时候弹授权框打断输入法。
// 音频引擎的启动、停止都在自己的串行队列上，不耽误主线程按语音键。
import AVFoundation

final class MicLevelMonitor {
    static let shared = MicLevelMonitor()

    /// 输入电平 0...1，约 30Hz，已平滑（主线程；刻度和 SpeechEngine.onLevel 一样）
    var onLevel: ((Float) -> Void)?

    private let queue = DispatchQueue(label: "tapkite.mic-level", qos: .userInitiated)
    // 只在 queue 上访问
    private var engine: AVAudioEngine?
    /// 在设置里选了麦克风时用它听，不经过引擎
    private var recorder: AudioDeviceRecorder?
    private var observer: NSObjectProtocol?
    private var restarts = 0
    // 主线程：每次开 / 关加一，旧引擎晚到的电平一律丢弃
    private var generation: UInt64 = 0
    private var running = false

    func start() {
        guard !running else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            Log.diag("音量监听：没有麦克风权限，不开")
            return
        }
        running = true
        generation &+= 1
        let gen = generation
        queue.async { self.startEngine(gen) }
    }

    func stop() {
        guard running else { return }
        running = false
        generation &+= 1
        queue.async { self.stopEngine() }
    }

    // MARK: - 音频引擎（queue 上）

    private func startEngine(_ gen: UInt64, restarts n: Int = 0) {
        stopEngine()
        restarts = n
        if startChosen(gen) { return }
        let e = AVAudioEngine()
        engine = e
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self, weak e] _ in
            // 输入设备变了（换了麦克风、蓝牙耳机切到通话模式…）：按新格式重新装 tap。通知常连发，稍等一下
            self?.queue.asyncAfter(deadline: .now() + 0.15) { if let e { self?.restart(e, gen) } }
        }
        if !install(e, gen) { stopEngine() }
    }

    private func startChosen(_ gen: UInt64) -> Bool {
        let (device, following) = AudioInputDevice.current
        guard !following, let device, let r = try? AudioDeviceRecorder(device) else { return false }
        do {
            try r.start(onBuffer: listener(r.format, gen)) { [weak self, weak r] in
                self?.queue.asyncAfter(deadline: .now() + 0.15) {
                    guard let self, let r, r === self.recorder, !r.isCurrent else { return }
                    self.again(gen)
                }
            }
        } catch { return false }   // 打不开：用系统默认的
        recorder = r
        return true
    }

    private func restart(_ e: AVAudioEngine, _ gen: UInt64) {
        guard e === engine, !e.isRunning else { return }
        again(gen)
    }

    private func again(_ gen: UInt64) {
        guard restarts < 3 else {
            stopEngine()
            DispatchQueue.main.async { Log.diag("音量监听：输入设备反复变化，先不听了") }
            return
        }
        // 换一台新引擎：旧引擎可能还记着旧设备的格式，按它装 tap 会抛异常让整个应用崩溃
        startEngine(gen, restarts: restarts + 1)
    }

    private func install(_ e: AVAudioEngine, _ gen: UInt64) -> Bool {
        let input = e.inputNode
        input.removeTap(onBus: 0)   // 残留的 tap 会让 installTap 直接崩溃
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, input.formatMatchesHardware else {
            DispatchQueue.main.async { Log.diag("音量监听：没有可用的麦克风") }
            return false
        }
        let listen = listener(format, gen)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in listen(buffer) }
        e.prepare()
        do {
            try e.start()
            return true
        } catch {
            input.removeTap(onBus: 0)
            DispatchQueue.main.async { Log.diag("音量监听：麦克风启动失败：\(error.localizedDescription)") }
            return false
        }
    }

    /// 算音量，投递到主线程
    private func listener(_ format: AVAudioFormat, _ gen: UInt64) -> (AVAudioPCMBuffer) -> Void {
        var mixer = SpeechMonoMixer(), meter = SpeechLevelMeter()
        meter.configure(sampleRate: format.sampleRate)
        return { [weak self] buffer in
            let levels = meter.process(mixer.mix(buffer))
            let chunk = meter.chunkDuration
            // 一个大缓冲（常见 100ms）切出多个电平：按时间错开投递，和识别时一样约 30Hz
            for (i, v) in levels.enumerated() {
                let deliver = { [weak self] in
                    guard let self, self.running, self.generation == gen else { return }
                    self.onLevel?(v)
                }
                if i == 0 {
                    DispatchQueue.main.async(execute: deliver)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + chunk * Double(i), execute: deliver)
                }
            }
        }
    }

    private func stopEngine() {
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
