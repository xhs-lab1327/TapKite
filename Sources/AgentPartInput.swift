// AgentPartInput.swift — 追问栏：单行输入框 + 麦克风 + 发送
import Cocoa

final class AgentInputField: NSTextField {
    /// 文字变了（打字，或程序写入 / 清空）：发送按钮据此置灰
    var onChange: (() -> Void)?
    /// 只在用户自己改了字（打字、删、粘贴、撤销）时：先于 onChange
    var onEdit: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var stringValue: String {
        get { super.stringValue }
        set { super.stringValue = newValue; onChange?() }
    }
    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onEdit?()
        onChange?()
    }
    /// 句子里的小标签（附件字符）不当文件拖出去
    @objc func textView(_ view: NSTextView, draggedCell cell: NSTextAttachmentCellProtocol, in rect: NSRect, event: NSEvent, at charIndex: Int) {}

    /// 窗口里这一点落在句子里哪个小标签上（输入胶囊给）；点了一下哪个小标签
    var tokenAt: ((NSPoint) -> Int?)?
    var onTokenClick: ((Int) -> Void)?
    /// 刚在按下时报过的那一次（同一下点击，字段编辑器松手时还会再报一遍：不重复）
    private var reportedClick: Int?

    /// 点在小标签上：看它带了什么，不挪光标。没在编辑时点击先到这儿；正在编辑时到字段编辑器，由下面那个回调报回来
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, let id = tokenAt?(event.locationInWindow) {
            reportedClick = event.eventNumber
            onTokenClick?(id)
            return
        }
        super.mouseDown(with: event)
    }

    @objc func textView(_ view: NSTextView, clickedOn cell: NSTextAttachmentCellProtocol, in rect: NSRect, at charIndex: Int) {
        guard let w = window, let id = tokenAt?(w.mouseLocationOutsideOfEventStream) else { return }
        if let e = NSApp.currentEvent, e.eventNumber == reportedClick { return }
        onTokenClick?(id)
    }
}
