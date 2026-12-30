import Cocoa

/// 输入胶囊里带上的东西：贴进来 / 截下来的图片和文件、指的地方。一样一个小标签，插在句子里光标处（和字条一样）
final class AgentCarryBag {
    private unowned let shell: AgentCardShell
    init(_ shell: AgentCardShell) { self.shell = shell }

    /// 输入胶囊里带着、还没发的一样东西（跟下一句话一起发出去）：贴进来 / 截下来的图片和文件（剪贴板里的图片先存成临时 PNG），
    /// 或者用「指一处」指的一处。一样一个小标签，插在输入框句子里光标处（和字条一样；在输入框里删掉它 = 不带）
    struct Carry {
        let id: Int
        var title: String
        var symbol: String
        /// 鼠标停在标签上 / 点一下看到的：这一样到底带了什么（还在看的没有）
        var preview: ComposerPreview?
        /// 图片 / 文件的路径（指的一处没有）
        var path: String?
        /// 指的那一处取到的东西（调用方的场景）
        var payload: Any?
        /// 还在看（「正在看这里…」）
        var pending = false
        /// 光球还在路上：落下了标签才出来
        var flying = false
    }
    enum CarryTool { case pick, shot }

    var carried: [Carry] = []
    var nextCarryID = 1
    static let carryMax = 8
    static let carryFullHelp = "已经带满 \(carryMax) 样了"
    static let carryPendingTitle = "正在看这里…"
    static let pickPlaceholder = "点一下要带上的地方，Esc 取消"
    var attachments: [String] { carried.compactMap(\.path) }
    var carryFull: Bool { carried.count >= Self.carryMax }
    /// 这会儿能往输入胶囊里带东西（改之前那句时不能：改的只是那句话）
    var canCarry: Bool { !shell.isClosing && !shell.compact && shell.editor.editingIndex == nil }

    private(set) var picking = false
    /// 正在为这张卡截一块屏幕
    var capturing = false
    /// 正在往输入胶囊里带东西（指一处等着点、截屏框选着）：这时在别处点的那一下是在指 / 在框，不是「点了别处」——
    /// 卡片不收起，也不算没碰（AgentShelf 的计时）
    var isCarrying: Bool { picking || capturing }

    func setPicking(_ on: Bool) {
        guard on != picking else { return }
        picking = on
        if on { shell.carryPreview.closePreview() }
        shell.composer.refreshCapsule()
        if on { shell.capsule.focus(keepCaret: true) }      // 键盘留在卡片上：Esc 不指了；光标留在原处，指的那一处就插在那儿
    }

    /// 返回 true = 这一下卡片收了（哪怕这会儿带不了）
    @discardableResult
    func requestCarry(_ tool: CarryTool) -> Bool {
        let shell = shell     // 办的过程中别让外壳先没了
        guard canCarry, shell.onCarryTool != nil else { return false }
        shell.touched()
        if tool == .pick, picking { shell.onCarryTool?(.pick); return true }      // 正在指：再来一次 = 不指了
        guard !shell.listening, !carryFull else { return true }
        shell.onCarryTool?(tool)
        return true
    }

    /// ⌘⇧P 指一处、⌘⇧S 截一块屏幕（和字条上的一样）
    func handleCarryShortcut(_ key: String) -> Bool {
        switch key {
        case "p": return requestCarry(.pick)
        case "s": return requestCarry(.shot)
        default: return false
        }
    }

    /// 新带上的东西落在哪（CG）：下一个小标签会出现的位置
    var carryLanding: CGPoint? {
        guard shell.window.isVisible, !shell.capsule.isHidden, shell.capsule.window === shell.window else { return nil }
        return ScreenGeometry.toCG(shell.window.convertPoint(toScreen: shell.capsule.carryLanding))
    }

    private static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"].contains((path as NSString).pathExtension.lowercased())
    }

    /// 带上图片 / 文件（已经带着的、带满了的不再加）。返回加了几个
    @discardableResult
    func addAttachments(_ paths: [String], screenshot: Bool = false) -> Int {
        guard canCarry else { return 0 }
        var added = 0
        for p in paths where !carried.contains(where: { $0.path == p }) && !carryFull {
            let image = Self.isImage(p)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int
            carried.append(Carry(id: nextCarryID, title: screenshot ? "截图" : (p as NSString).lastPathComponent,
                                 symbol: screenshot ? CarryTools.shotSymbol : image ? "photo" : "doc",
                                 preview: ComposerChips.preview(path: p, screenshot: screenshot, bytes: bytes), path: p))
            nextCarryID += 1
            added += 1
        }
        guard added > 0 else { return 0 }
        Log.info("AI 卡片：带上 \(added) 个\(screenshot ? "截图" : "附件")（现在 \(carried.count) 样）")
        shell.touched()
        shell.composer.refreshCapsule()
        return added
    }

    /// 指了一处：先占一个位置（「正在看这里…」），取到了用 finishCarriedScene 填上。flying：光球还在路上，落下（revealCarried）标签才出来
    func beginCarriedScene(flying: Bool) -> Int? {
        guard canCarry, !carryFull else { return nil }
        let id = nextCarryID
        nextCarryID += 1
        carried.append(Carry(id: id, title: Self.carryPendingTitle, symbol: "ellipsis", pending: true, flying: flying))
        shell.touched()
        shell.composer.refreshCapsule()
        return id
    }

    func revealCarried(_ id: Int) {
        guard let i = carried.firstIndex(where: { $0.id == id }), carried[i].flying else { return }
        carried[i].flying = false
        shell.composer.refreshCapsule()
    }

    /// 那一处取到了（payload 为 nil = 没取到：去掉）。标签已经被 ✕ 掉的不管
    func finishCarriedScene(_ id: Int, title: String, preview: ComposerPreview?, payload: Any?) {
        guard let i = carried.firstIndex(where: { $0.id == id }) else { return }
        guard let payload else {
            carried.remove(at: i)
            shell.composer.refreshCapsule()
            return
        }
        carried[i].pending = false
        carried[i].title = title
        carried[i].symbol = "macwindow"
        carried[i].preview = preview
        carried[i].payload = payload
        shell.composer.refreshCapsule()
    }

    /// 用户在输入框里删掉了（或剪走了）哪个小标签，就不带哪一样。光球还在路上的那一样标签还没出来，不算
    func tokensChanged() {
        let shell = shell     // 办的过程中别让外壳先没了
        guard shell.editor.editingIndex == nil else { return }
        let present = Set(shell.capsule.tokenIDs)
        let gone = carried.filter { !$0.flying && !present.contains($0.id) }.map(\.id)
        guard !gone.isEmpty else { return }
        carried.removeAll { gone.contains($0.id) }
        if let id = shell.carryPreview.previewID, gone.contains(id) { shell.carryPreview.closePreview() }
        Log.info("AI 卡片：输入框里删掉了 \(gone.count) 个小标签，不带了（现在带 \(carried.count) 样）")
    }

    /// 带着的每一样在输入框的句子里都有一个小标签：缺的插在光标处，对应的东西没了的去掉，字变了的跟着换。
    /// 改之前那句时输入框里放的是那句话，不摆（原来的那份连标签存在 draftBeforeEdit 里）
    func syncTokens() {
        guard shell.editor.editingIndex == nil else { return }
        let want = carried.filter { !$0.flying }
        for id in shell.capsule.tokenIDs where !want.contains(where: { $0.id == id }) { shell.capsule.removeToken(id) }
        for c in want {
            shell.capsule.insertToken(id: c.id, label: c.title, symbol: c.symbol, dim: c.pending)
        }
        if let id = shell.carryPreview.previewID, shell.carryPreview.preview(of: id) == nil { shell.carryPreview.closePreview() }      // 开着预览的那一样不带了
    }

    /// 输入框里的话：句子里的小标签换成〔当前场景：…〕〔第 2 处：…〕〔附件 1：…〕，编号和随这句发出去的各处、附件的先后对得上
    /// （takeCarried 给的顺序）。还在看的那一处这一句不带，句子里也不留它
    func composedText() -> String {
        let ready = carried.filter { !$0.pending }
        let scenes = ready.filter { $0.payload != nil }, files = ready.filter { $0.path != nil }
        return shell.capsule.text { id in
            if let i = scenes.firstIndex(where: { $0.id == id }) { return CarryTools.mention(scene: i, title: scenes[i].title) }
            if let j = files.firstIndex(where: { $0.id == id }) { return CarryTools.mention(file: j, title: files[j].title) }
            return nil
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 调用方发这句话之前取走（取过就清掉）：指的几处取到的东西（按带上的先后）和图片 / 文件的路径。
    /// 还在看的那一处先留着，跟下一句走
    func takeCarried() -> (scenes: [Any], files: [String]) {
        let ready = carried.filter { !$0.pending }
        guard !ready.isEmpty else { return ([], []) }
        carried.removeAll { !$0.pending }
        shell.composer.refreshCapsule()
        return (ready.compactMap(\.payload), ready.compactMap(\.path))
    }

    /// ⌘V：剪贴板里是文件（访达里复制的）或图片（截图、网页上复制的图）→ 收成附件；是文字就返回 false，照常粘贴
    func handlePasteShortcut() -> Bool {
        guard !shell.isClosing, !shell.compact, shell.editor.editingIndex == nil else { return false }
        let pb = NSPasteboard.general
        var paths: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            paths = urls.map(\.path)
        } else if pb.availableType(from: [.png, .tiff]) != nil {
            // 同时带着文字的（从文档里复制的一段带图的字）按文字粘贴；只有图、或者文字只是这张图的网址时才当图片
            let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard s.isEmpty || s.hasPrefix("http") || s.hasPrefix("file:") else { return false }
            guard let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return false }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-paste", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent("paste-\(Int(Date().timeIntervalSince1970))-\(carried.count + 1).png")
            guard (try? png.write(to: f)) != nil else { return false }
            paths = [f.path]
        }
        guard !paths.isEmpty else { return false }
        addAttachments(paths)
        shell.capsule.focus()
        return true
    }
}
