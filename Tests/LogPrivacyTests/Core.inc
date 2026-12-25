
// 和实际 Log 同文件编译，确定性地把写盘延后到「关闭 → 重新打开」之后。
extension Log {
    static func drain() { q.sync {} }
    static func pause() { q.suspend() }
    static func resume() { q.resume() }
}

// cfprefsd 会在不同 HOME 间共享进程名相同的偏好。让实际的 Settings 只写内存域。
extension Settings {
    private enum UserDefaults {
        static let standard = VolatileDefaults()
    }
    private final class VolatileDefaults: Foundation.UserDefaults {
        override func set(_ value: Bool, forKey key: String) {
            removeVolatileDomain(forName: Foundation.UserDefaults.argumentDomain)
            setVolatileDomain([key: value], forName: Foundation.UserDefaults.argumentDomain)
        }
    }
}
