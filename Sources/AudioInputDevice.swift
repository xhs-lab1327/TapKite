// AudioInputDevice.swift — 用哪个麦克风（CoreAudio）
//
// 默认跟随系统的输入设备。在「设置 → 语音输入」里选了别的麦克风，就只有 TapKite 用它，不改系统的默认输入。
// 选中的那个不在（拔了、关了）时退回系统默认，插回来自动接着用。
import AVFoundation
import CoreAudio

struct AudioInputDevice: Equatable {
    let id: AudioDeviceID
    /// 拔插、重启后不变，设置里存它
    let uid: String
    let name: String
    let isBluetooth: Bool

    /// 这次该用哪个：选中的在就用它，否则系统默认。following = 跟着系统走（没选，或者选中的不在）
    static func choose(_ uid: String, from devices: [AudioInputDevice], systemDefault: AudioInputDevice?)
        -> (device: AudioInputDevice?, following: Bool) {
        if !uid.isEmpty, let picked = devices.first(where: { $0.uid == uid }) { return (picked, false) }
        return (systemDefault, true)
    }

    /// 按现在的设置该用哪个（录音前在音频队列上问）
    static var current: (device: AudioInputDevice?, following: Bool) {
        let uid = Settings.shared.microphoneUID
        return choose(uid, from: uid.isEmpty ? [] : all(), systemDefault: systemDefault)
    }

    static var systemDefault: AudioInputDevice? {
        let id: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) ?? 0
        return id == 0 ? nil : describe(id)
    }

    /// 能录音的设备，按名字排
    static func all() -> [AudioInputDevice] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size = UInt32(0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).filter(hasInput).compactMap(describe)
            // AVAudioEngine 自己会临时拼一个设备，只有本应用看得见，不是给人选的
            .filter { !$0.uid.hasPrefix("CADefaultDeviceAggregate") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 设备插拔、系统默认输入变化时在主线程回调。返回的东西释放后就不再回调
    static func observe(_ changed: @escaping () -> Void) -> AnyObject { Observer(changed) }

    private final class Observer {
        private let block: AudioObjectPropertyListenerBlock
        private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
        init(_ changed: @escaping () -> Void) {
            block = { _, _ in changed() }
            for selector in Self.watched {
                var address = AudioInputDevice.address(selector)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
            }
        }
        deinit {
            for selector in Self.watched {
                var address = AudioInputDevice.address(selector)
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
            }
        }
    }

    // MARK: - CoreAudio

    fileprivate static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = Self.address(selector), value = UInt32(0), size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = Self.address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        return read(id, kAudioDevicePropertyIsHidden) != 1
    }

    /// 设备现在的录音格式：全部输入声道，不交错的浮点。设备不在了返回 nil
    static func recordingFormat(_ id: AudioDeviceID) -> AVAudioFormat? {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return nil }
        let channels = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + $1.mNumberChannels }
        address = Self.address(kAudioDevicePropertyNominalSampleRate)
        var rate = Float64(0)
        size = UInt32(MemoryLayout<Float64>.size)
        guard channels > 0, AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr, rate > 0 else { return nil }
        guard channels > 2 else { return AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels) }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
    }

    private static func describe(_ id: AudioDeviceID) -> AudioInputDevice? {
        guard let uid = text(id, kAudioDevicePropertyDeviceUID) else { return nil }
        let transport = read(id, kAudioDevicePropertyTransportType)
        return AudioInputDevice(id: id, uid: uid, name: text(id, kAudioObjectPropertyName) ?? uid,
                                isBluetooth: transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
    }
}

/// 直接从指定的设备录音。
///
/// 不用 AVAudioEngine 换设备：它一建起来就先连系统默认的输入（蓝牙耳机会因此切到通话模式），再换过去要好几秒，
/// 格式还可能停在旧设备上，多路声卡只给第 1 路，按旧格式装 tap 会让整个应用崩溃（2026-12 实测）。
/// 除了 start 里传的两个回调，都在音频队列上用。
final class AudioDeviceRecorder {
    let device: AudioInputDevice
    /// 设备的全部声道，不交错的浮点
    let format: AVAudioFormat
    private var proc: AudioDeviceIOProcID?
    private let io = DispatchQueue(label: "tapkite.microphone.io", qos: .userInteractive)
    private var watching: (block: AudioObjectPropertyListenerBlock, queue: DispatchQueue)?
    private static let watched = [(kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
                                  (kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)]
    /// 攒够这么多帧再交出去（48k 下约 43 毫秒）
    private static let chunk = 2048

    init(_ device: AudioInputDevice) throws {
        guard let format = AudioInputDevice.recordingFormat(device.id) else {
            throw SpeechEngineError(message: "读不到「\(device.name)」的格式")
        }
        self.device = device
        self.format = format
    }

    deinit { stop() }

    var isRunning: Bool { proc != nil }
    /// 设备还在、格式没变
    var isCurrent: Bool { AudioInputDevice.recordingFormat(device.id)?.isEqual(format) == true }

    /// onBuffer 在录音线程上；onChange 在主线程上，设备拔了或格式变了时调用
    func start(onBuffer: @escaping (AVAudioPCMBuffer) -> Void, onChange: @escaping () -> Void) throws {
        stop()
        let format = format, channels = Int(format.channelCount)
        var filling: AVAudioPCMBuffer?
        var id: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&id, device.id, io) { _, input, _, _, _ in
            // 每个流一块，块里各声道交错排
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = list.first(where: { $0.mNumberChannels > 0 }) else { return }
            let frames = Int(first.mDataByteSize) / (Int(first.mNumberChannels) * MemoryLayout<Float>.size)
            guard frames > 0 else { return }
            if filling == nil || Int(filling!.frameLength) + frames > Int(filling!.frameCapacity) {
                if let full = filling, full.frameLength > 0 { onBuffer(full) }
                filling = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(Self.chunk, frames)))
            }
            guard let out = filling, let data = out.floatChannelData else { return }
            let at = Int(out.frameLength)
            var c = 0
            for b in list {
                let n = Int(b.mNumberChannels)
                let have = n > 0 && b.mData != nil ? min(frames, Int(b.mDataByteSize) / (n * MemoryLayout<Float>.size)) : 0
                for k in 0..<n where c + k < channels {
                    let to = data[c + k] + at
                    if have > 0, let from = b.mData?.assumingMemoryBound(to: Float.self) {
                        for i in 0..<have { to[i] = from[i * n + k] }
                    }
                    for i in have..<frames { to[i] = 0 }
                }
                c += n
            }
            while c < channels { for i in 0..<frames { data[c][at + i] = 0 }; c += 1 }
            out.frameLength = AVAudioFrameCount(at + frames)
            if out.frameLength >= out.frameCapacity { onBuffer(out); filling = nil }
        }
        guard status == noErr, let id else { throw SpeechEngineError(message: "打不开「\(device.name)」（\(status)）") }
        status = AudioDeviceStart(device.id, id)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(device.id, id)
            throw SpeechEngineError(message: "打不开「\(device.name)」（\(status)）")
        }
        proc = id
        let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        for (selector, scope) in Self.watched {
            var address = AudioInputDevice.address(selector, scope)
            AudioObjectAddPropertyListenerBlock(device.id, &address, .main, block)
        }
        watching = (block, .main)
    }

    func stop() {
        if let watching {
            for (selector, scope) in Self.watched {
                var address = AudioInputDevice.address(selector, scope)
                AudioObjectRemovePropertyListenerBlock(device.id, &address, watching.queue, watching.block)
            }
        }
        watching = nil
        guard let id = proc else { return }
        proc = nil
        AudioDeviceStop(device.id, id)
        AudioDeviceDestroyIOProcID(device.id, id)
    }
}
