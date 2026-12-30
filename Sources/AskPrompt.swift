// AskPrompt.swift — 交给 Agent 的一问怎么写：场景、另外指的几处、附件、输入框内容各放哪，直接附上哪几张图。
// 纯函数：不看磁盘（文件还在不在由 exists 告诉）、不碰界面
import Foundation

struct AskPrompt {
    /// 另外指的几处、贴的附件怎么写：和字条里的编号对得上，由字条那边给（ComposerPrompt）
    let extraScenes: ([String]) -> String?
    let attachments: ([String]) -> String?

    /// carry：字条上另外指的几处（接在【当前场景】后面，格式一样）和贴的附件（给路径）
    func text(_ q: String, context: String?, scene: AskScene?, carry: AskCarry = AskCarry()) -> String {
        var parts: [String] = []
        if let s = scene { parts.append("【当前场景】\n\(s.full)") }
        if let more = extraScenes(carry.extras.map(\.full)) { parts.append(more) }
        if let c = context?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { parts.append("【用户正在编辑的输入框内容】\n\(c)") }
        if let files = attachments(carry.files) { parts.append(files) }
        guard !parts.isEmpty else { return q }
        return parts.joined(separator: "\n\n") + "\n\n【用户说的话】\n\(q)"
    }

    /// 对话记录里记的场景：第一处 + 另外指的几处
    func sceneRecord(_ scene: AskScene?, _ carry: AskCarry) -> String? {
        let parts = [scene?.full, extraScenes(carry.extras.map(\.full))].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// 随问题附上的手指下的截图 / 图片（会话收图片、文件还在时）
    static func shot(_ scene: AskScene?, acceptsImages: Bool, exists: (String) -> Bool) -> AskShot? {
        guard let img = scene?.shot, acceptsImages, exists(img.path) else { return nil }
        return img
    }

    static func isPicture(_ path: String) -> Bool { ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()) }

    /// 这一问直接附上的图：手指下的截图（第一处和另外指的几处）+ 贴进来 / 截下来的图片（会话收图片、文件还在时）
    static func images(scene: AskScene?, carry: AskCarry, acceptsImages: Bool, exists: (String) -> Bool) -> [String] {
        guard acceptsImages else { return [] }
        let shots = ([scene] + carry.extras).compactMap { $0?.shot?.path }
        let pasted = carry.files.filter(isPicture)
        return (shots + pasted).filter(exists)
    }

    static func routeScene(_ s: AskScene?) -> RouteScene? {
        s.map { RouteScene(app: $0.app, bundleID: $0.bundleID, windowTitle: $0.windowTitle, document: $0.url, pageTitle: $0.pageTitle,
                           text: $0.selection ?? $0.pointed) }
    }

    /// 带上的一处画成小标签、预览要的
    static func facts(_ s: AskScene) -> ComposerSceneFacts {
        ComposerSceneFacts(app: s.app, window: s.windowTitle ?? s.pageTitle, selection: s.selection?.count, pointed: s.pointed?.count,
                           image: s.shot?.isImage, terminal: s.terminal != nil, url: s.url, selectionText: s.selection, pointedText: s.pointed,
                           around: s.before != nil || s.after != nil, links: s.links.count, terminalText: s.terminal, imagePath: s.shot?.path)
    }

    /// Agent 自己开的那一轮，问题那行怎么写：「后台的「上传数据集」跑完了」（适配器给的是英文的一句）。
    /// 记录里它是一句「用户的话」，重放时靠这几种说法认出来不算你开口说了话（AICardReplay.notSaidByUser）：改说法要两边一起改
    static func autonomousQuestion(_ why: String) -> String {
        if let m = why.firstMatch(of: #/^Background command "(.+)" (completed|failed|was stopped|stopped|was killed|killed)(?: \(exit code (\d+)\))?/#) {
            let ok = m.2 == "completed" && (m.3.map { $0 == "0" } ?? true)
            return "后台的「\(m.1)」" + (ok ? "跑完了" : m.2 == "completed" || m.2 == "failed" ? "没跑成" + (m.3.map { "（退出码 \($0)）" } ?? "") : "被停掉了")
        }
        return "后台任务有结果了" + (why.isEmpty ? "" : "：" + why)
    }

    /// 重新打开一个被打断的对话时放的那张卡（TapKite 自己写的 tapkite 块，和 Agent 报的卡走同一条路）：「继续」交回 Agent，「不用了」只记一笔
    static func resumeMessage(question: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let card: [String: Any] = [
            "id": "tapkite-resume", "type": "confirm", "title": "上次没做完，接着做？", "icon": "arrow.clockwise",
            "body": q.count > 160 ? String(q.prefix(160)) + "…" : q,
            "actions": [
                ["title": "继续", "do": "agent", "style": "primary", "busy": "接着做…", "done": "接着做了",
                 "say": "用户最后说的那句你还没做完就被打断了（应用中途退出过）。先看已经做到哪一步，做过的不要重做，接着把它做完；做完照常回报这张卡的 status。"],
                ["title": "不用了", "do": "local", "style": "tertiary"],
            ],
        ]
        let json = (try? JSONSerialization.data(withJSONObject: card, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "上一次做到一半被打断了，这句还没有做完。\n\n```tapkite\n\(json)\n```"
    }
}
