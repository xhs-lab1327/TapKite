// ComposerCarry.swift — 字条带着哪些东西：各处场景、贴进来 / 截下来的图和文件，哪些还算带着、标签上写什么（纯计算）
// 句子里的小标签怎么画、怎么插在 ComposerInput.swift；测试见 Tests/ComposerTests
import Foundation
import CoreGraphics

struct ComposerCarry {
    struct SceneItem {
        let id: Int
        var isField: Bool
        var pending: Bool
        var facts: ComposerSceneFacts?
        var bundleID: String?
        var payload: Any?
        /// 写的时候另外带上的：是输入框里的一个小标签（在不在看 inText）；否则在上面那排
        var inline = false
    }
    /// 贴进来 / 截下来的图和文件：都是输入框里的小标签
    struct FileItem {
        let id: Int
        let path: String
        let screenshot: Bool
    }
    /// 小标签该画成什么样（bundleID：画这个应用的图标，没有就画 symbol）
    struct Look: Equatable {
        var title: String
        var bundleID: String?
        var symbol: String
        var dim: Bool
    }
    /// Esc 丢掉的那一份（10 分钟内 ↑ 拿回来）
    struct Kept {
        var text: String
        var rich: NSAttributedString?
        var scenes: [SceneItem] = []
        var files: [FileItem] = []
        var at: Date
    }

    var scenes: [SceneItem] = []
    var files: [FileItem] = []
    /// 打开时自动带上的那一处（长按处 / 前台窗口）的编号：它不算「自己加的东西」
    var autoSceneID = 0
    /// 光球还在路上的那几样：落下之前不出标签
    var flying = Set<Int>()
    /// 输入框里现在有哪些小标签（编号）。小标签被删掉的那一样不算带着，但先留着：撤销能把它拿回来
    var inText = Set<Int>()
    private var nextID = 1

    /// 下一样东西的编号（一直往上数，换了一张字条也不重用）
    mutating func newID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    /// 自己加了几样东西（打开时自动带上的那一处不算）
    var addedCount: Int { liveScenes.filter { $0.id != autoSceneID }.count + liveFiles.count }

    /// 现在带着的各处 / 附件：小标签被删掉的不算（光球还在路上的算）
    var liveScenes: [SceneItem] { scenes.filter { !$0.inline || flying.contains($0.id) || inText.contains($0.id) } }
    var liveFiles: [FileItem] { files.filter { flying.contains($0.id) || inText.contains($0.id) } }
    /// 一共带了几样
    var carried: Int { liveScenes.count + liveFiles.count }
    /// 带满了没有（还在飞、还在看的也算）
    var isFull: Bool { carried >= ComposerChips.max }
    /// 认得的小标签（编号）：别的对象字符要去掉
    var inlineIDs: Set<Int> { Set(scenes.filter(\.inline).map(\.id) + files.map(\.id)) }

    /// 场景取到了（payload 为 nil = 没取到：这个标签去掉；长按处的输入框那一个留着）
    enum Finished: Equatable { case unknown, removed, updated }
    mutating func finish(_ id: Int, facts: ComposerSceneFacts?, bundleID: String?, payload: Any?) -> Finished {
        guard let i = scenes.firstIndex(where: { $0.id == id }) else { return .unknown }
        scenes[i].pending = false
        scenes[i].payload = payload
        if scenes[i].isField, var f = facts {
            // 长按处的输入框：标签上的字不变，点开看到的说明补上窗口、选区这些
            f.field = scenes[i].facts?.field ?? f.field
            f.fieldText = scenes[i].facts?.fieldText ?? f.fieldText
            scenes[i].facts = f
        }
        if !scenes[i].isField {
            guard payload != nil, let facts else {
                scenes.remove(at: i)
                return .removed
            }
            scenes[i].facts = facts
            scenes[i].bundleID = bundleID
        }
        return .updated
    }

    /// 上面那排：打开时自动带上的那一处（长按处的场景 / 输入框）。写的时候另外带上的在输入框里（小标签）
    var chips: [ComposerChip] {
        var chips: [ComposerChip] = []
        for s in scenes where !s.inline {
            if s.isField, let f = s.facts {
                chips.append(ComposerChip(id: s.id, kind: .field, title: ComposerChips.title(f), bundleID: s.bundleID,
                                          detail: ComposerChips.detail(f)))
            } else if s.pending {
                chips.append(ComposerChip(id: s.id, kind: .pending, title: ComposerChips.pendingTitle))
            } else if let f = s.facts {
                chips.append(ComposerChip(id: s.id, kind: .scene, title: ComposerChips.title(f), bundleID: s.bundleID,
                                          detail: ComposerChips.detail(f)))
            }
        }
        return chips
    }

    /// 这一样的预览：到底带了些什么（原文开头一段、终端最后几行、截下来的图）；还在看的没有。bytes：这个文件多大
    func preview(of id: Int, bytes: (_ path: String) -> Int?) -> ComposerPreview? {
        if let s = scenes.first(where: { $0.id == id }) { return s.pending ? nil : s.facts.map(ComposerChips.preview) }
        if let f = files.first(where: { $0.id == id }) {
            return ComposerChips.preview(path: f.path, screenshot: f.screenshot, bytes: bytes(f.path))
        }
        return nil
    }

    /// 这一样的小标签该画成什么样
    func look(_ id: Int) -> Look? {
        if let s = scenes.first(where: { $0.id == id }) {
            guard !s.pending, let f = s.facts else { return Look(title: ComposerChips.pendingTitle, symbol: "ellipsis", dim: true) }
            return Look(title: ComposerChips.title(f), bundleID: s.bundleID, symbol: "macwindow", dim: false)
        }
        if let f = files.first(where: { $0.id == id }) {
            return Look(title: ComposerChips.title(path: f.path, screenshot: f.screenshot), symbol: ComposerChips.isImage(f.path) ? "photo" : "doc", dim: false)
        }
        return nil
    }

    /// 发出时小标签换成的那几个字：〔第 2 处：…〕〔附件 1：…〕—— 编号和发出去的各处、附件的先后对得上
    func mention(_ id: Int) -> String? {
        let places = liveScenes.filter { $0.payload != nil }, attached = liveFiles
        if let i = places.firstIndex(where: { $0.id == id }), let f = places[i].facts {
            return ComposerPrompt.mention(scene: i, title: ComposerChips.title(f))
        }
        if let j = attached.firstIndex(where: { $0.id == id }) {
            return ComposerPrompt.mention(file: j, title: ComposerChips.title(path: attached[j].path, screenshot: attached[j].screenshot))
        }
        return nil
    }

    // MARK: 没发的草稿

    /// 收起时留下来的那一份（输入框那一处、还没取到的不留）
    func kept(text: String, rich: NSAttributedString?, at now: Date) -> Kept {
        Kept(text: text, rich: rich, scenes: liveScenes.filter { !$0.isField && !$0.pending && $0.payload != nil }, files: liveFiles, at: now)
    }

    /// 东西放回来（编号不变，句子里的小标签认的是编号）；放不下、文件已经没了的不放
    mutating func restore(_ k: Kept, fileExists: (String) -> Bool) {
        var n = carried
        for s in k.scenes where n < ComposerChips.max {
            scenes.append(s)
            n += 1
        }
        for f in k.files where n < ComposerChips.max && fileExists(f.path) {
            files.append(f)
            n += 1
        }
    }
}

/// 按了回车能不能发
enum ComposerReadiness: Equatable {
    /// 什么都没打、也没带图和文件：不发，接着打
    case nothing
    /// 场景还没取完（应用卡）：等一会儿再看
    case wait
    case send

    /// 每次等多久、最多等几次（一共 1 秒）
    static let waitStep: TimeInterval = 0.05
    static let waitSteps = 20

    static func check(wordless: Bool, carry: ComposerCarry, waited: Int) -> ComposerReadiness {
        // 什么都没打（只有小标签不算打了字）：带了图 / 文件就替他问一句，否则接着打
        if wordless, carry.liveFiles.isEmpty { return .nothing }
        // 场景还没取完（应用卡）：最多再等 1 秒
        if carry.liveScenes.contains(where: { $0.pending }), waited < waitSteps { return .wait }
        return .send
    }
}
