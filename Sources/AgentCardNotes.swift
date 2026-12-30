import Cocoa

/// 卡片标注（长按 / 「说一下」/「改一下」/「都不合适？」：在卡片下面写，下次发话一起带上）
final class AgentCardNotes {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 卡片下面的标注（还没发出去的，按写的先后；一张卡一条）
    var notes: [(id: String, title: String, text: String)] = []
    /// 正开着标注输入框的那张卡；开始改之前记下的字（Esc 回到它；新开的是 nil，Esc 就去掉）
    private(set) var noteEditing: String?
    private var noteBefore: String?
    /// 刚发出去那句里标注了哪几张（takeNoteLines 记下，hiddenContext 写进隐藏前缀后清掉）
    var sentNotes: [(id: String, title: String)] = []

    /// 写了字的标注
    var filledNotes: [(id: String, title: String, text: String)] {
        notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 在这张卡下面开标注输入框（已经写过的接着改）；别的卡开着的输入框先记下
    func annotate(_ id: String) {
        guard !shell.isClosing, let c = shell.current.cards[id] else { return }
        shell.current.states[id]?.markSeen()
        if shell.editor.editingIndex != nil { shell.editor.endEdit(restoreDraft: true) }
        if let open = noteEditing, open != id { finishNote(open) }
        shell.touched()
        if let i = notes.firstIndex(where: { $0.id == id }) {
            noteBefore = notes[i].text
        } else {
            notes.append((id, c.title.isEmpty ? "这张卡" : c.title, ""))
            noteBefore = nil
        }
        noteEditing = id
        Log.info("AI 卡片：在「\(c.title)」下面写标注")
        shell.composer.refreshCapsule()
        shell.flush(animated: true)
        shell.rail.focusNote(id)
        // 刚排进来的那一块：窗口这一拍才排好位置，下一拍再拿一次键盘（第一次拿到了就什么也不变）
        DispatchQueue.main.async { [weak self] in
            guard let self, self.noteEditing == id, !self.shell.rail.isEditingNote else { return }
            let shell = self.shell
            shell.rail.focusNote(id)
        }
    }

    func noteEvent(_ id: String, _ ev: AgentNoteEvent) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        shell.touched()
        switch ev {
        case .changed(let t):
            notes[i].text = t
            shell.composer.refreshCapsule()
        case .commit(let t):
            notes[i].text = t
            finishNote(id)
            // 回车记下了：接着在输入胶囊里补一句（或者再去标注别的卡）
            shell.capsule.focus()
        case .edit:
            annotate(id)
        case .remove:
            notes.remove(at: i)
            if noteEditing == id { noteEditing = nil; noteBefore = nil }
            Log.info("AI 卡片：去掉了一条标注（还有 \(notes.count) 条）")
            shell.composer.refreshCapsule()
            shell.flush(animated: true)
        case .height:
            shell.scheduleFlush(animated: true)
        }
    }

    /// 写完这一条（回车、去写别的卡）：没写字的拿掉
    private func finishNote(_ id: String) {
        if noteEditing == id { noteEditing = nil; noteBefore = nil }
        if let i = notes.firstIndex(where: { $0.id == id }), notes[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes.remove(at: i)
        } else if let n = notes.first(where: { $0.id == id }) {
            Log.info("AI 卡片：「\(n.title)」的标注记下了（\(n.text.count) 字；一共 \(filledNotes.count) 条，下次发话一起带上）")
        }
        shell.composer.refreshCapsule()
        shell.flush(animated: true)
    }

    /// Esc：不写了 —— 改的是记下过的就回到原来的字，新开的就拿掉
    func cancelNote(_ id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { noteEditing = nil; return }
        if let before = noteBefore, !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes[i].text = before
        } else {
            notes.remove(at: i)
        }
        noteEditing = nil
        noteBefore = nil
        shell.composer.refreshCapsule()
        shell.flush(animated: true)
        shell.capsule.focus()
    }

    /// 输入胶囊小标签上的 ✕ / Esc：标注全去掉
    func clearNotes() {
        guard !notes.isEmpty else { return }
        notes.removeAll()
        noteEditing = nil
        noteBefore = nil
        Log.info("AI 卡片：标注全去掉了")
        shell.composer.refreshCapsule()
        shell.flush(animated: true)
    }

    /// 发话之前（打字、语音、长按接进来的都走这里，见 AgentConversations.say）：写了的标注变成「标注「标题」：…」几行（接在那句后面一起发），
    /// 然后清掉；没有标注是 nil。隐藏前缀里的 id 由 hiddenContext 写
    func takeNoteLines() -> String? {
        let list = filledNotes
        guard !list.isEmpty else { return nil }
        notes.removeAll()
        noteEditing = nil
        noteBefore = nil
        sentNotes = list.map { ($0.id, $0.title) }
        Log.info("AI 卡片：\(list.count) 条标注跟这句一起发（\(list.map(\.title).joined(separator: "、"))）")
        shell.composer.refreshCapsule()
        shell.flush(animated: true)
        return list.map { "标注「\($0.title)」：" + $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
    }

    /// 卡片栏里的标注（正在写的那条没写字也排出来：输入框要露着）
    var railNotes: [AgentRailNote] {
        notes.compactMap { n in
            let editing = noteEditing == n.id
            guard editing || !n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return AgentRailNote(id: n.id, title: n.title, text: n.text, editing: editing)
        }
    }
}
