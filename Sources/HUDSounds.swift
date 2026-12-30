// HUDSounds.swift — 浮层的提示音
import Cocoa

/// 提示音在自己的队列上播，不占主线程：开始放声音要等输出设备起来，蓝牙耳机上这一下要几百毫秒，
/// 在主线程上等的话，这期间的动画（光环、字条的光球）会卡，系统里所有鼠标按键事件也都在等本工具的事件 tap
final class HUDSoundPlayer {
    enum Cue: Hashable { case begin, success, failure }
    private var cache: [Cue: NSSound] = [:]
    private let queue = DispatchQueue(label: "app.tapkite.hud-sounds", qos: .userInteractive)

    init() {
        cache[.begin] = Self.load("Tink", volume: 0.45)
        cache[.success] = Self.load("Pop", volume: 0.6)
        cache[.failure] = Self.load("Funk", volume: 0.55)
    }

    private static func load(_ name: String, volume: Float) -> NSSound? {
        // 复制一份，避免修改系统共享实例的音量
        guard let s = NSSound(named: NSSound.Name(name))?.copy() as? NSSound else { return nil }
        s.volume = volume
        return s
    }

    func play(_ cue: Cue) {
        // 这几个 NSSound 建好之后只在这条队列上碰
        guard Settings.shared.playSounds, let s = cache[cue] else { return }
        queue.async {
            if s.isPlaying { s.stop() }
            s.play()
        }
    }
}
