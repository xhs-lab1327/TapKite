import Foundation

/// TapKite 自己的记忆：不靠各引擎自带的（Claude 的 auto memory 按启动目录分、Codex 的是后台提炼的全局库、Pi 没有），
/// 换引擎、换会话都读写同一份。分层参照 Phi 的 Project Memory：确认过的进 MEMORY，候选进 LEARNING，证据进 cases。
///
///   ~/tapkite/                 Agent 的启动目录（cwd）
///   ~/tapkite/work/            用户要它生成、需要留下来的文件
///   ~/tapkite/memory/          记忆（独立 git 仓库：每一轮对话有改动就提交一次，后台整理前后各一次，可回滚）
///     .tapkite/                来源账本（哪条记忆是哪次对话写的，见 MemorySources），不进 git、不给 Agent
///     MEMORY.md            确认过的记忆索引，一条一行，每次开会话整份注入
///     <名字>.md            一条记忆一个文件
///     LEARNING.md          候选：第一次出现、推断出来的，不注入；再出现或用户确认后升进 MEMORY
///     cases/               证据：哪次对话、用户怎么说的、为什么这样记
///     now/                 现状：连着几天在做的项目此刻的样子（一个项目一份，和项目档案同名），会话里随时改写；不进索引
///   ~/tapkite/skills/          采用了的技能（SKILL.md + 脚本），软链接给 Claude / Codex / Pi
///   ~/tapkite/skills/_drafts/  后台整理打包出来、还没采用的技能草稿
///   ~/tapkite/AGENTS.md        同样的规则写一份兜底（Codex / Pi 会自己读）
enum AgentMemory {
    /// 工作目录默认是 ~/tapkite。那里已经是一份源码仓库（或别人的目录）时，改用应用数据目录里的 Workspace。
    static func workspace(in home: URL) -> URL {
        let current = home.appendingPathComponent("tapkite", isDirectory: true)
        let alternate = home.appendingPathComponent("Library/Application Support/TapKite/Workspace", isDirectory: true)
        let fm = FileManager.default
        func initialized(_ url: URL) -> Bool {
            ["memory/MEMORY.md", "tasks/tasks.json", ".tapkite/dream-state.json"]
                .contains { fm.fileExists(atPath: url.appendingPathComponent($0).path) }
        }
        // 默认卷上 ~/TapKite 与 ~/tapkite 同名。避免在检出的源码中生成 AGENTS.md。
        let checkout = fm.fileExists(atPath: current.appendingPathComponent(".git").path)
        if !checkout && initialized(current) { return current }
        if initialized(alternate) { return alternate }
        if checkout || fm.fileExists(atPath: current.appendingPathComponent("AGENTS.md").path) { return alternate }
        return current
    }

    static let realRoot = workspace(in: FileManager.default.homeDirectoryForCurrentUser)
    static let isApp = Bundle.main.bundleIdentifier == "app.tapkite.mac"
    /// 测试和探针可能调用真实 Agent，默认把记忆隔离在临时目录，避免覆盖用户的正式记忆。
    static var root: URL = isApp ? realRoot
        : URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tapkite-sandbox-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    static var workDir: URL { root.appendingPathComponent("work", isDirectory: true) }
    static var memoryDir: URL { root.appendingPathComponent("memory", isDirectory: true) }
    static var skillsDir: URL { root.appendingPathComponent("skills", isDirectory: true) }
    static var draftsDir: URL { skillsDir.appendingPathComponent("_drafts", isDirectory: true) }

    /// 用户看到的是实际用的工作目录。测试里交给引擎的说明只指向临时目录。
    static var displayRoot: String {
        root == realRoot ? (realRoot.path as NSString).abbreviatingWithTildeInPath : "~/tapkite"
    }

    /// TapKite 自己的记录放在各目录下的 .tapkite 里（整理状态、来源账本、任务的运行记录）
    static func metadata(in parent: URL, suffix: String = "") -> URL {
        parent.appendingPathComponent(".tapkite" + suffix, isDirectory: true)
    }

    /// 所有交给 Agent 的系统提示（ACPRewriter.agentInstructions）和 AGENTS.md 都过这一道
    static func located(_ text: String) -> String {
        text.replacingOccurrences(of: "~/tapkite", with: root == realRoot ? displayRoot : root.path)
    }
    static var indexURL: URL { memoryDir.appendingPathComponent("MEMORY.md") }

    /// 索引最多注入这么多（超出的截掉并提示 Agent 去整理）
    static let indexLimit = 8000
    /// 一条记忆（主要是项目档案）写到多长算写成了流水账：规则里说、后台整理照它挑出来收短（MemoryDream.tidyTargets）
    static let fileLimit = 3000
    /// 一份现状最多多长
    static let nowLimit = 1500
    /// 现状：连着几天在做的项目此刻的样子（now/<和项目档案同名>.md）。会话里随时改，不进索引、不要证据，
    /// 后台整理拿它当事项进度的依据，并把稳定下来的升进档案
    static let nowFolder = "now"
    static var nowDir: URL { memoryDir.appendingPathComponent(nowFolder, isDirectory: true) }

    /// 采用一份技能草稿要做的事（汇报卡的按钮、规则里都用这一句）
    static func adoptSkillSteps(_ name: String) -> String {
        "把 \(displayRoot)/skills/_drafts/\(name) 移到 \(displayRoot)/skills/\(name)，再在 ~/.claude/skills、~/.codex/skills、~/.pi/agent/skills 下各建一个名为 \(name) 指向它的软链接（目录不存在就建，已有同名的先告诉我、不要覆盖）"
    }

    static let rules = """
    【记忆】你有一份跨会话、跨引擎共用的记忆，在 ~/tapkite/memory/。不管你是哪个 Agent，都只用这一份，不要用你自带的记忆功能（Claude 的 auto memory、Codex 的 memories 等）。
    - 结构：一条记忆一个文件（~/tapkite/memory/<短英文名>.md），开头写 frontmatter（name、description、type: user | feedback | project | reference），正文写这条事实；feedback / project 后面加 **Why:** 和 **How to apply:** 两行。MEMORY.md 是确认过的记忆的索引，一条一行：`- [标题](文件名.md) — 一句话`，不写正文。
    - 分层：用户明确要你记住的、明确纠正你的、同一件事第二次出现的，直接记进 MEMORY；第一次出现、靠推断的偏好，先记进 LEARNING.md（一条一行：`- <名字>：一句话（证据 cases/…，出现 1 次）`），不要当成定论。记的时候在 cases/<日期>-<名字>.md 写一份证据：当时的情况、用户怎么说的、为什么这样记。
    - 什么时候记：用户说「记住…」，或者你得知了以后用得上、又不能从文件或代码里直接看出来的东西：用户是谁、偏好、对你的纠正、约束、外部资源的位置。相对日期写成绝对日期。
    - 记内容还是记引用：先问「源头改了，这条记忆会不会跟着变错」。会，就只记引用（type: reference）：它是什么、路径或链接、什么时候该去看、上次确认的日期，不抄内容（项目代码和说明、线上文档、需求单、日历、群里的文件都属于这种）。没有源头的才记内容：偏好和纠正、对话里定下的决定和原因、谁负责什么。
    - 项目档案：每个项目一条 reference 记忆（project-<名字>.md）：本地路径、仓库、主要文档链接、负责人、相关群、上次确认日期；碰到新项目就建，发现路径或链接失效就更新。档案只留几周都不会变的，不写版本号、包号、合并请求到哪了、今天做了什么；别写成流水账，超过 \(fileLimit) 字就该删改了。
    - 现状：连着几天在做的项目，此刻的样子写在 ~/tapkite/memory/now/<和项目档案同名>.md，给下一个接手的会话看。固定几段：`## 现在到哪`（一两句）、`## 现在算数的版本`（包号、提交、环境、地址）、`## 正在做 / 停在哪`、`## 在等谁`、`## 这几天定下、还没进档案的`、`## 细节去哪看`；一行一件，行末写日期。变了就改那一行：整份改写、不往后加，过时的删掉，不超过 \(nowLimit) 字。它不进 MEMORY.md 的索引、不用写证据；档案最后留一行「现状看 now/<名字>.md」。接手一个项目先读档案、再读它，做完一段、要停下来之前把它改对。
    - 边界：源头难找的（埋在群聊里的文档等），记引用并写一句怎么找到的。源头过时、和用户最新说的不一致的，按用户最新说的记，标注「源头未更新」，并提醒用户去更新源头。整个团队都该遵守的规则，建议用户写进项目仓库的 AGENTS.md，记忆里不替它存。在变的进度不进记忆：有看板的记看板在哪，没有的写进这个项目的现状。
    - 事项：正在推进的事（进度、下一步、在等谁）在 ~/tapkite/matters/，由后台整理维护，你只读不改；问到某件事到哪了、要接着做时先看 INDEX.md 再读那件。
    - 不记：只跟这一次对话有关的、代码和 git 里已经有的、能直接查到的、密码和密钥。一次选择不等于稳定偏好。
    - 用户纠正你的做法时，想一下换个项目还成不成立：成立就单独记成一条 feedback，不要只写进那个项目的档案。
    - 记之前先看有没有已经写过的，有就改那个文件，不要重复；发现记错了就删掉文件，并从索引里去掉那一行。写完文件记得更新 MEMORY.md，要回复用户之前就写完，不要只说「我记住了」。
    - 用的时候：下面附的是 MEMORY.md 当前内容；某一条相关时再去读那个文件。记忆是写下那时的情况，提到的文件、命令先确认还在再用。
    - 技能：~/tapkite/skills/ 里是用户采用过的技能（SKILL.md + 脚本），做对应的事先看有没有现成的。~/tapkite/skills/_drafts/ 是还没采用的草稿，用户没让你用就别用。用户说采用某份草稿时：\(adoptSkillSteps("<名字>"))。
    启动目录是 ~/tapkite/；用户要你生成、需要留下来的文件放 ~/tapkite/work/，不要直接放在 ~/tapkite/ 下面。
    """

    /// 追加进 system prompt 的那段：规则 + MEMORY.md 当前内容
    static func guide() -> String {
        ensureLayout()
        var index = (try? String(contentsOf: indexURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if index.count > indexLimit {
            index = String(index.prefix(indexLimit)) + "\n…（索引太长，后面截掉了：请合并、删掉过时的条目）"
        }
        return located(rules) + "\n\nMEMORY.md 当前内容：\n" + (index.isEmpty ? "（还没有记忆）" : index)
    }

    /// 建好目录、空索引、git 仓库和兜底的 AGENTS.md（已有的不覆盖）
    static func ensureLayout() {
        let fm = FileManager.default
        for d in [root, workDir, memoryDir, memoryDir.appendingPathComponent("cases", isDirectory: true), skillsDir, draftsDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: indexURL.path) { try? "".write(to: indexURL, atomically: true, encoding: .utf8) }
        let learning = memoryDir.appendingPathComponent("LEARNING.md")
        if !fm.fileExists(atPath: learning.path) { try? "".write(to: learning, atomically: true, encoding: .utf8) }
        let agents = root.appendingPathComponent("AGENTS.md")
        // 规则改了就跟着更新（这个文件由 TapKite 生成，不要手改）
        let agentsText = located("# TapKite Agent 规则（TapKite 自动生成，改了会被覆盖）\n\n" + rules + "\n\n每次开始前先读 ~/tapkite/memory/MEMORY.md。\n")
        if (try? String(contentsOf: agents, encoding: .utf8)) != agentsText {
            try? agentsText.write(to: agents, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: memoryDir.appendingPathComponent(".git").path) {
            git("init", "-q")
            // 从不带 .git 的备份恢复时，首次提交前就排除已有的来源账本。
            for name in ledgerFolders where fm.fileExists(atPath: memoryDir.appendingPathComponent(name).path) {
                ignore(name + "/")
            }
            commit("初始化记忆")
        }
    }

    // MARK: git（记忆目录是独立仓库：每一轮对话有改动就提交一次（见 MemorySources），后台整理前后各一次，出错可以回滚）

    /// 测试里换成不存在的路径，模拟没有 git
    static var gitExecutable = "/usr/bin/git"
    /// 记忆仓库的 git 一次只跑一组：来源账本在后台队列上提交，后台整理、设置页在主线程上提交，
    /// 两边撞上会抢 index.lock，一边失败；一组（add → status → commit）中间被另一边插进来还会把别人的改动扫进自己的提交
    private static let gitLock = NSRecursiveLock()
    static func withGit<T>(_ body: () -> T) -> T {
        gitLock.lock(); defer { gitLock.unlock() }
        return body()
    }

    @discardableResult
    static func git(_ args: String...) -> (ok: Bool, out: String) { git(args) }

    @discardableResult
    static func git(_ args: [String]) -> (ok: Bool, out: String) {
        let r = gitRaw(args)
        return (r.ok, r.out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 原样的输出（不去首尾空白）：拿文件某个版本的内容（git show <提交>:<路径>）和磁盘上的比时要一字不差
    static func gitRaw(_ args: [String]) -> (ok: Bool, out: String) {
        withGit {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: gitExecutable)
            p.arguments = ["-C", memoryDir.path, "-c", "user.name=TapKite", "-c", "user.email=tapkite@localhost"] + args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = Pipe()
            do { try p.run() } catch { return (false, "") }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus == 0, String(data: data, encoding: .utf8) ?? "")
        }
    }

    /// git 现在能不能用：nil = 能；否则一句能给用户看的原因。/usr/bin/git 是 Xcode 的转发壳，Xcode 更新以后没同意许可、
    /// 命令行工具不在了的时候，每一条 git 命令都直接失败——记忆、事项提交不上，整理前后比不出改了什么，也没法撤销
    /// （12-11 早上就是这样：Xcode 08:35 更新过，11:10 那一轮整理两个仓库都没提交上，日志里只有一句「找不到整理前的提交」）
    static func gitProblem() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gitExecutable)
        p.arguments = ["--version"]
        let err = Pipe()
        p.standardOutput = Pipe()
        p.standardError = err
        do { try p.run() } catch { return "git 用不了（启动不了 \(gitExecutable)）" }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus != 0 else { return nil }
        return gitProblem(stderr: String(data: data, encoding: .utf8) ?? "")
    }

    /// git 失败时说的那句（纯函数）：认得出的两种给出怎么办，认不出的带上它自己说的第一行
    static func gitProblem(stderr: String) -> String {
        let low = stderr.lowercased()
        if low.contains("license") { return "git 用不了：Xcode 更新后还没同意许可（在终端里运行 sudo xcodebuild -license，或者打开一次 Xcode）" }
        if low.contains("invalid active developer path") || low.contains("xcode-select") {
            return "git 用不了：命令行开发工具不在了（在终端里运行 xcode-select --install）"
        }
        let first = stderr.split(separator: "\n").first.map { String($0.prefix(80)) } ?? ""
        return first.isEmpty ? "git 用不了" : "git 用不了（\(first)）"
    }

    /// 有改动就提交一次，返回提交号（没改动返回 nil）
    @discardableResult
    static func commit(_ message: String) -> String? {
        withGit {
            git("add", "-A")
            guard !git("status", "--porcelain").out.isEmpty else { return nil }
            guard git("commit", "-q", "-m", message).ok else {
                Log.info("记忆：有改动但没提交上（\(gitProblem() ?? "git 本身能用，原因不明")）：\(message)")
                return nil
            }
            return git("rev-parse", "--short", "HEAD").out
        }
    }

    /// 只提交这几个路径（相对记忆目录）：一轮对话结束时只收这一轮看到的改动，不把别处没看到的扫进来。
    /// 返回提交号；这几个路径没有改动（或者已经被别的提交收走了）、git 不能用时返回 nil
    @discardableResult
    static func commit(_ message: String, paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        return withGit {
            // 一个一个加：有一个既不在磁盘上、也没进过 git（写了又删、中间没提交上）时，一起加会整个失败
            for p in paths { git(["add", "-A", "--", p]) }
            // 真进了暂存区的才提交（和 HEAD 比没差别的不算）；一个都没有就是没东西可提交
            let staged = git(["-c", "core.quotePath=false", "diff", "--cached", "--name-only", "--"] + paths).out
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            guard !staged.isEmpty else { return nil }
            guard git(["commit", "-q", "-m", message, "--"] + staged).ok else { return nil }
            return git("rev-parse", "--short", "HEAD").out
        }
    }

    static let ledgerFolders = [".tapkite"]

    /// 不进 git 的文件（整理状态、来源账本）：.gitignore 里没有这一行就补上，之前被提交过的从索引里拿掉（文件留着）。
    /// .gitignore 可能是后来才有的（Agent 也能写记忆目录），每次启动查一遍
    static func ignore(_ entry: String) {
        let url = memoryDir.appendingPathComponent(".gitignore")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard !text.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == entry }) else { return }
        let sep = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        try? (text + sep + entry + "\n").write(to: url, atomically: true, encoding: .utf8)
        git("rm", "-r", "--cached", "-q", "--ignore-unmatch", entry.hasSuffix("/") ? String(entry.dropLast()) : entry)
    }
}

// MARK: - 一条记忆是哪次对话写下的（来源账本 MemorySources 用到的公共部分）

/// 记忆的一处改动是谁做的。TapKite 自己看到的事实：哪个会话在那段时间里跑着、它是哪份对话记录的，不靠 Agent 在文件里自报
struct MemorySourceOrigin: Codable, Equatable, Hashable {
    enum Kind: String, Codable {
        /// 用户发起的对话（长按、卡片里接着说、设置页交给 Agent 的事）
        case conversation
        /// 后台整理
        case dream
        /// 定时 / 条件任务的无人值守运行
        case task
        /// 设置页里 TapKite 自己做的（删除、采用技能、撤销一次改动）
        case settings
    }
    var kind: Kind
    /// 对话记录 id（后台整理、自动任务跑完才建记录，收尾时补上；不留记录的为 nil）
    var conversation: UUID? = nil
    /// 哪个后端（显示名）
    var backend: String? = nil
    /// 会话关联号。新建的后台整理只存本地编号，正常对话仍可保留后端会话 id。
    var session: String? = nil
    /// 用户当时说的那句话（任务：任务那句话；设置页：做了什么；后台整理：整理记录的标题），截短的
    var excerpt: String? = nil
}

/// 后台整理改的一条记忆依据的是哪次对话：整理结束时照日报「记忆的改动」那一条补记进账本（只有后台整理的条目有）
struct MemorySourceBasis: Codable, Equatable {
    /// 那次对话的记录 id（记录后来可能不在了）
    var conversation: UUID
    /// 那次对话开始的时刻
    var at: Date
    /// 那次对话里你的第一句话（截短的）
    var excerpt: String? = nil
}

/// 开 Agent 会话的地方在这里报一声：这个会话是谁开的、什么时候收尾。账本那一层（MemorySources）只在应用里接上（main.swift），
/// 后台整理、无人值守的测试不用把它一起编进去
enum MemorySourceHooks {
    /// 会话建好了、要发第一句之前：这个会话是谁开的。waitForSettle：收尾时才知道对话记录 id（后台整理、自动任务），
    /// 这一轮结束时先不提交，等 settle
    static var describe: (_ session: String, _ origin: MemorySourceOrigin, _ waitForSettle: Bool) -> Void = { _, _, _ in }
    /// 后台整理、自动任务收尾了（conversation：存下的对话记录 id，没存为 nil）
    static var settle: (_ session: String, _ conversation: UUID?) -> Void = { _, _ in }
    /// 后台整理开始前（整理前快照之前）：先把手上的改动记账、各自提交，之后整理结束前不再插别的提交
    static var dreamWillStart: () -> Void = {}
    /// 后台整理结束（成没成都调；没建起会话 session 为 nil）：这一轮的提交范围 base..head（没有为 nil），整理记录 id，
    /// 每条记忆依据的对话（账本的键 mem:<文件> / cand:<名字> → 那几次对话；没正常结束的为空）
    static var dreamDidEnd: (_ session: String?, _ conversation: UUID?, _ base: String?, _ head: String?, _ basis: [String: [MemorySourceBasis]]) -> Void = { _, _, _, _, _ in }
}
