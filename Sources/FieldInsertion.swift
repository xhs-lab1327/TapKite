// FieldInsertion.swift — 「插入到 <App>」在输入框里怎么做：还在不在、读全文、插进去、写回、⌘Z（先后和兜底在 AgentInsertFlow）
import Cocoa

enum FieldInsertion {
    /// 还在、还能编辑（窗口关了、页面跳了、变成只读 → 不在了）
    static func alive(_ f: TextFocus) -> Bool { TextInputProbe.textFocus(of: f.element) != nil }

    static func focused(_ f: TextFocus) -> TextFocus? { TextInputProbe.focusedText(pid: f.pid) }

    /// 现在在哪（插完再看一眼）
    static func frame(_ f: TextFocus) -> CGRect { (TextInputProbe.textFocus(of: f.element) ?? f).frame }

    static func insert(_ text: String, _ f: TextFocus) -> (ok: Bool, method: String) { TextInserter.insert(text, into: f) }

    static func prepare(_ text: String) -> String { TextInserter.prepare(text) }

    /// 只读原生输入框的全文（网页输入框写回会弄乱编辑器状态、终端写不回去：都只能 ⌘Z）；太长的不读
    static func read(_ f: TextFocus) -> String? {
        guard !f.isWebContent, !f.isCanvas, !f.isWebTerminal,
              !(f.bundleID.map(TextInputProbe.terminalBundleIDs.contains) ?? false) else { return nil }
        guard let v = f.element.string(kAXValueAttribute), v.utf16.count <= 200_000 else { return nil }
        return v
    }

    static func write(_ v: String, _ f: TextFocus) -> Bool {
        guard !f.isWebContent else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(f.element, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
              f.element.set(kAXValueAttribute, v as CFString) else { return false }
        return f.element.string(kAXValueAttribute) == v
    }

    static func undoKey(_ f: TextFocus) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: f.pid), !app.isTerminated else { return false }
        if !app.isActive {
            app.activate(options: [])
            let deadline = Date().addingTimeInterval(0.6)
            while !app.isActive && Date() < deadline { usleep(30_000) }
            usleep(80_000)
        }
        // 没切过去就不按：⌘Z 会落到别的应用上
        guard app.isActive else { return false }
        return SystemActions.sendChordResult(keyCode: 6, flags: .maskCommand) == .sent     // ⌘Z
    }
}
