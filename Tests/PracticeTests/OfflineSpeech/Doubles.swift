// Shadows the framework entry points for this standalone executable only.
// No hardware input, real speech service, preferences, or system permissions.
import Cocoa
import AVFoundation
import Speech

enum Settings {
    static let shared = (localeID:"zh-CN", preferOnDevice:true)
}
enum Log {
    static func diag(_ message:String) { info(message) }
    static func info(_ message:String) { precondition(!message.contains("TAPKITE_PRIVATE_SPEECH")) }
}
enum AVCaptureDevice {
    static func authorizationStatus(for:AVMediaType) -> AVAuthorizationStatus { .authorized }
    static func requestAccess(for:AVMediaType, callback:(Bool)->Void) { fatalError("unexpected TCC") }
}
final class SFSpeechRecognizer {
    var queue = OperationQueue()
    var defaultTaskHint = SFSpeechRecognitionTaskHint.search
    let isAvailable = true
    let supportsOnDeviceRecognition = true
    static var result: ((SFSpeechRecognitionResult?, Error?) -> Void)?
    init?(locale:Locale) {}
    static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus { .authorized }
    static func requestAuthorization(_ callback:(SFSpeechRecognizerAuthorizationStatus)->Void) { fatalError("unexpected TCC") }
    func recognitionTask(with request:SFSpeechAudioBufferRecognitionRequest,
                         resultHandler:@escaping (SFSpeechRecognitionResult?,Error?)->Void) -> SFSpeechRecognitionTask {
        Self.result = resultHandler
        return SFSpeechRecognitionTask()
    }
}
struct SFSpeechRecognitionResult {
    struct Text { let formattedString:String }
    let bestTranscription: Text
    let isFinal: Bool
    init(_ text: String = "TAPKITE_PRIVATE_SPEECH", isFinal: Bool = true) {
        bestTranscription = Text(formattedString: text)
        self.isFinal = isFinal
    }
}
final class SFSpeechRecognitionTask {
    func cancel() {}
}
final class SFSpeechAudioBufferRecognitionRequest {
    var shouldReportPartialResults = true
    var requiresOnDeviceRecognition = true
    var addsPunctuation = true
    var taskHint = SFSpeechRecognitionTaskHint.search
    var contextualStrings:[String] = []
    var buffers = 0
    var last: AVAudioPCMBuffer?
    func endAudio() {}
    func append(_ buffer:AVAudioPCMBuffer) { buffers += 1; last = buffer }
}

struct AudioInputDevice: Equatable {
    let id: UInt32
    var isBluetooth = false
    /// 测试里换：现在该用哪个设备、是不是跟着系统走
    static var current: (device: AudioInputDevice?, following: Bool) = (nil, true)
    static var systemDefault: AudioInputDevice?
}
/// 直接录指定设备的替身
final class AudioDeviceRecorder {
    static var last: AudioDeviceRecorder?
    static var refuse = false
    let device: AudioInputDevice
    let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
    private(set) var isRunning = false
    var isCurrent = true
    init(_ device: AudioInputDevice) throws { self.device = device; Self.last = self }
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onChange: @escaping () -> Void) throws {
        if Self.refuse { throw SpeechEngineError(message: "synthetic device refused") }
        isRunning = true
        AVAudioEngine.fire("record")
    }
    func stop() { isRunning = false }
}
final class AVAudioInputNode {
    var format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    private(set) var installed = false
    func outputFormat(forBus:Int) -> AVAudioFormat {
        AVAudioEngine.fire("format")
        return format
    }
    func inputFormat(forBus:Int) -> AVAudioFormat { format }
    func removeTap(onBus:Int) { installed = false }
    func installTap(onBus:Int, bufferSize:Int, format:AVAudioFormat, block:(AVAudioPCMBuffer, AVAudioTime)->Void) {
        precondition(!installed)
        installed = true
        AVAudioEngine.fire("install")
    }
}
final class AVAudioEngine {
    static var fire: (String) -> Void = { _ in }
    static var last: AVAudioEngine?
    static var failOnce = false
    var inputNode = AVAudioInputNode()
    var isRunning = false
    init() { Self.last = self; Self.fire("create") }
    func prepare() { Self.fire("prepare") }
    func start() throws {
        Self.fire("start")
        if Self.failOnce {
            Self.failOnce = false
            throw SpeechEngineError(message:"synthetic device unavailable")
        }
        isRunning = true
    }
    func stop() { isRunning = false; Self.fire("stop") }
}
