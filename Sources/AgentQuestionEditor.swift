import Cocoa

/// 修改 / 重说之前的某一句：输入框里换成那句话（原来写着的先收好），改完发出、取消放回来
final class AgentQuestionEditor {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    private(set) var editingIndex: Int?
    var revoicing = false
    var holdRevoice = false
    /// 改之前那句时，输入框里原来写着的（连句子里的小标签）：改完放回来
    var draftBeforeEdit = NSAttributedString()

    @discardableResult
    func beginEdit(_ index: Int, voice: Bool, hold: Bool = false) -> Bool {
        let shell = shell     // 办的过程中别让外壳先没了
        guard !shell.isClosing, shell.onEditMessage != nil, shell.rounds.indices.contains(index) else { return false }
        if editingIndex == nil { draftBeforeEdit = shell.capsule.draft }
        editingIndex = index
        revoicing = voice
        holdRevoice = hold
        if !voice {
            shell.capsule.setText(shell.rounds[index].question)
            shell.capsule.focus()
        }
        shell.flush(animated: true)
        return true
    }

    func revoiceTap(_ index: Int) {
        let shell = shell     // 办的过程中别让外壳先没了
        // 重说中再点一下 = 说完了（由语音那边结束并发送）
        if revoicing && editingIndex == index { shell.onFollowUpVoice?(); return }
        guard beginEdit(index, voice: true) else { return }
        shell.onFollowUpVoice?()
    }

    func revoiceHold(_ index: Int, down: Bool) {
        if down, !(revoicing && editingIndex == index), !beginEdit(index, voice: true, hold: true) { return }
        shell.onFollowUpVoiceHold?(down)
    }

    func submitEdit(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let k = editingIndex, !t.isEmpty else { return }
        endEdit(restoreDraft: true)
        shell.onEditMessage?(k, t)
    }

    /// 取消修改 / 重说：还在听的语音一并停掉，不发送
    func cancelEdit() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard editingIndex != nil else { return }
        if shell.listening { shell.onFollowUpVoiceCancel?() }
        endEdit(restoreDraft: true)
    }

    func endEdit(restoreDraft: Bool) {
        let wasText = editingIndex != nil && !revoicing
        editingIndex = nil
        revoicing = false
        holdRevoice = false
        if wasText { shell.capsule.setDraft(restoreDraft ? draftBeforeEdit : NSAttributedString()) }
        draftBeforeEdit = NSAttributedString()
        shell.flush(animated: true)
    }
}
