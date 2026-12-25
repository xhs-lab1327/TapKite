import Foundation

// Omit live Keychain/account, log file and user settings access from this build.
enum AIAgentSelector { static let effective = RewriteAgent.codex }
final class Settings {
    static let shared = Settings()
    let keepHistory = true
    let agentPermission = "full"
    let agentNotes = "unrelated user preferences must never reach practice"
}
enum Log {
    static let historyGeneration: UInt64? = 0
    private static let lock = NSLock()
    private static var lines: [String] = []
    static var messages: [String] { lock.withLock { lines } }
    static func diag(_ message: String) { info(message) }
    static func info(_ message: String) {
        // Used to test diagnostics redaction. All inputs in the target are synthetic.
        if message.contains("TAPKITE_PRACTICE_SECRET") {
            print("FAIL: provider output leaked to a practice log")
            exit(2)
        }
        lock.withLock { lines.append(message) }
        print(message)
    }
}
