// MemoryPageTests — 记忆的来源账本、证据检查和记忆页：
//   证据匹配（规范名、去掉类型前缀、标题、正文 / 候选行里写的、对不上、和别的记忆撞名）、「没有证据 N 条」；
//   记忆目录变化的识别（新增 / 改动 / 删除、只碰了一下不算、索引行、候选行、证据、技能草稿）；
//   归属（一个对话在跑、两个同时在跑、按工具调用认、没有对话在跑、同一份对话换过会话、时刻拿不准时）；
//   账本的读写、上限、清理；提交（有变化才提交、提交信息和账本里的提交号对得上、几个对话之一、来源不明、自动任务收尾补记录 id、
//   升级后第一次那批单独提交、git 不能用时照常记账）；撤销一次（成功、后来又改过撤不回去、撤销改动）；
//   后台整理期间不插提交、整理前快照不产生空提交、整理的计数和整轮撤销不受平时的提交影响；
//   来源显示的措辞（已知、分不清、TapKite 之外、记录不在了、推断、升进已确认）；整理结束时补记依据的对话、来源一行下面的依据；
//   日报卡上「看这条记忆」的键认哪一条（离屏那节验记忆页接住）；交给 Agent 的两句话。
// 设置 MEMORY_PAGE_SNAPSHOT_DIR=目录 时再把记忆页按几种假数据离屏画成 PNG（有来源有证据、没有证据、来源不明、改过三次、只看没有证据的、候选，浅色深色各一份）。
// 两份页面测试共用 TAPKITE_LIBRARY_FIXTURE_DIR=新目录，生成窗口测试的 memory、skills、tasks、history。已有目标目录不覆盖。
// ⚠️ 记忆目录一律建在临时目录里（AgentMemory.root 指过去，带临时 git 仓库），不碰 ~/tapkite；不开 Agent 会话、不开窗口、不截屏。
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI \
//     Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
//     Sources/AIViewSpec.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/MemoryEvidence.swift Sources/MemorySources.swift \
//     Sources/History.swift Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift Sources/MemoryDream.swift \
//     Sources/AgentSessions.swift Sources/DreamProjects.swift Sources/DesignSystem.swift Sources/MarkdownText.swift Sources/MemoryPage.swift \
//     Tests/MemoryPageTests/main.swift -o build/memory-page-tests && MEMORY_PAGE_SNAPSHOT_DIR=/tmp/tapkite-memory-page ./build/memory-page-tests
import Foundation
import AppKit
import SwiftUI

setvbuf(stdout, nil, _IOLBF, 0)
Log.toFile = false

var passed = 0
var failed = 0

func check(_ cond: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if cond() { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）") }
}

func eq<T: Equatable>(_ a: T, _ b: T, _ name: String, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  ✗ \(name)（第 \(line) 行）\n     实际：\(a)\n     期望：\(b)") }
}

func section(_ title: String, _ body: () -> Void) {
    let p0 = passed, f0 = failed
    body()
    print("\(failed == f0 ? "✓" : "✗") \(title)（\(passed - p0) 过 / \(failed - f0) 失败）")
}

// MARK: - 工具

let sh: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.calendar = sh
    f.timeZone = sh.timeZone
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = s.count > 16 ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

/// 2026-12-03 周四 10:24 当「现在」
let now = date("2026-12-03 10:24")

let tmpBase = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-memory-tests-\(UUID().uuidString.prefix(8))", isDirectory: true)

/// 新的一份 ~/tapkite（临时目录）：建好记忆目录和它的 git 仓库
@discardableResult
func freshRoot(_ name: String) -> URL {
    let r = tmpBase.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
    AgentMemory.root = r
    AgentMemory.ensureLayout()
    return r
}

var mem: URL { AgentMemory.memoryDir }

func write(_ rel: String, _ text: String, in dir: URL? = nil) {
    let u = (dir ?? mem).appendingPathComponent(rel)
    try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: u, atomically: true, encoding: .utf8)
}

func read(_ rel: String) -> String? { try? String(contentsOf: mem.appendingPathComponent(rel), encoding: .utf8) }
func remove(_ rel: String) { try? FileManager.default.removeItem(at: mem.appendingPathComponent(rel)) }
func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: mem.appendingPathComponent(rel).path) }

func head() -> String { AgentMemory.git("rev-parse", "--short", "HEAD").out }
func subject(_ rev: String = "HEAD") -> String { AgentMemory.git("log", "-1", "--format=%s", rev).out }
func commitCount() -> Int { Int(AgentMemory.git("rev-list", "--count", "HEAD").out) ?? -1 }
func clean() -> Bool { AgentMemory.git("status", "--porcelain").out.isEmpty }

/// 指定提交时间的 git（测试自己用：造带日期的历史）
func gitAt(_ dateISO: String, _ args: [String]) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", mem.path, "-c", "user.name=t", "-c", "user.email=t@localhost"] + args
    var env = ProcessInfo.processInfo.environment
    env["GIT_AUTHOR_DATE"] = dateISO
    env["GIT_COMMITTER_DATE"] = dateISO
    p.environment = env
    p.standardOutput = Pipe(); p.standardError = Pipe()
    try? p.run(); p.waitUntilExit()
}

/// 等主线程上的回调（撤销的结果在主线程上交回）
func spin(timeout: TimeInterval = 8, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return done()
}

/// 一个新的账本实例（同一份 ~/tapkite 换实例：上一个场景的轮次不会混进来；到点自动看目录的那一下推到测试结束之后）
func sources() -> MemorySources {
    let s = MemorySources()
    s.observeDelay = 3600
    return s
}

func entries() -> [MemorySourceEntry] { MemoryLedger.read(mem) }

/// 一轮对话：开始 → body 里写文件 → 停下
func turn(_ src: MemorySources, _ session: String, _ body: () -> Void) {
    src.activity(session: session, running: true, at: Date())
    body()
    src.activity(session: session, running: false, at: Date())
}

func conv(_ src: MemorySources, _ session: String, _ id: UUID, backend: String = "Claude Code") {
    src.describe(session: session, origin: MemorySourceOrigin(kind: .conversation, conversation: id, backend: backend), waitForSettle: false)
}

func memFile(_ name: String, type: String, _ body: String) -> String {
    "---\nname: \(name)\ndescription: \(body.prefix(20))\ntype: \(type)\n---\n\n\(body)\n"
}

// MARK: - 1. 证据

section("证据文件名：去掉日期前缀；第一行标题里的名字；写在文字里的 cases/…") {
    eq(MemoryEvidence.caseStem("2026-12-02-reply-style.md"), "reply-style", "规范的：日期-名字")
    eq(MemoryEvidence.caseStem("20261202-reply-style.md"), "reply-style", "日期不带横线")
    eq(MemoryEvidence.caseStem("2026-12-02_reply-style.md"), "reply-style", "下划线隔开")
    eq(MemoryEvidence.caseStem("reply-style.md"), "reply-style", "不带日期的原样")
    eq(MemoryEvidence.heading("# feedback-reply-style（新记，明确纠正）\n对话里用户说……"), "feedback-reply-style", "标题后面跟着括号")
    eq(MemoryEvidence.heading("\n## reply-style.md: 用户说要简短"), "reply-style", "二级标题、带 .md 和冒号")
    eq(MemoryEvidence.heading("用户说要简短\n# reply-style"), nil, "第一行不是标题的不认")
    eq(MemoryEvidence.refs(in: "- 回复语气：偏简短（证据 cases/2026-12-01-a.md、cases/2026-12-02-b.md，出现 2 次）"),
       ["2026-12-01-a.md", "2026-12-02-b.md"], "候选行里写的两份")
    eq(MemoryEvidence.refs(in: "证据见 `cases/2026-12-01-x.md`。"), ["2026-12-01-x.md"], "反引号包着的")
    eq(MemoryEvidence.refs(in: "没有写"), [], "没写")
}

typealias M = MemoryInventory.Memory
typealias C = MemoryInventory.Candidate
typealias K = MemoryInventory.CaseFile

func m(_ file: String, name: String? = nil, text: String = "") -> M {
    M(title: file, summary: "", file: file, line: "- [\(file)](\(file)) — x", exists: true, type: "feedback",
      name: name ?? String(file.dropLast(3)), text: text)
}

section("确认过的记忆认证据：规范名、去掉类型前缀、标题、正文里写的；对不上、撞名的不算") {
    var inv = MemoryInventory()
    inv.memories = [
        m("reply-style.md"),                                   // 0 规范名
        m("feedback-download-cleanup.md"),                     // 1 去掉 feedback- 前缀
        m("project-notes.md"),                                 // 2 带前缀照抄
        m("commit-style.md"),                                  // 3 证据文件名不同，标题是它
        m("user-profile.md", text: "---\nname: user-profile\n---\n证据：cases/2026-12-01-about.md\n"),  // 4 正文里写着（文件在）
        m("terminal-theme.md"),                                // 5 什么都没有
        m("feedback-tone.md"),                                 // 6 去掉前缀后带序号的第二份
        m("user-ab.md"),                                       // 7 去掉前缀只剩两个字母：不认
        m("notes.md"),                                         // 8 notes 的证据归它
        m("feedback-notes.md"),                                // 9 去掉前缀也是 notes：不能抢 8 的
        m("backup.md"),                                        // 10 backup-script 不是 backup 的
        m("todo.md", text: "证据在 cases/2026-12-05-gone.md"), // 11 写着的那份不在
    ]
    inv.cases = [
        K(name: "2026-12-02-reply-style.md", heading: "reply-style"),
        K(name: "2026-12-03-download-cleanup.md", heading: nil),
        K(name: "2026-12-01-project-notes.md", heading: nil),
        K(name: "2026-11-28-meeting.md", heading: "commit-style"),
        K(name: "2026-12-01-about.md", heading: nil),
        K(name: "2026-12-02-tone-2.md", heading: nil),
        K(name: "2026-12-02-ab.md", heading: nil),
        K(name: "2026-12-01-notes.md", heading: nil),
        K(name: "2026-12-02-backup-script.md", heading: nil),
    ]
    let r = MemoryEvidence.check(inv).memories
    eq(r[0].files, ["2026-12-02-reply-style.md"], "规范名")
    eq(r[1].files, ["2026-12-03-download-cleanup.md"], "去掉类型前缀的名字")
    eq(r[2].files, ["2026-12-01-project-notes.md"], "带前缀照抄的")
    eq(r[3].files, ["2026-11-28-meeting.md"], "第一行标题是这条记忆的名字")
    eq(r[4].files, ["2026-12-01-about.md"], "正文里写着的那份")
    check(!r[5].has, "对不上的算没有")
    eq(r[6].files, ["2026-12-02-tone-2.md"], "去掉前缀后带序号的第二份")
    check(!r[7].has, "去掉前缀只剩两个字母的不认（太容易撞）")
    eq(r[8].files, ["2026-12-01-notes.md"], "notes 的证据归 notes")
    check(!r[9].has, "feedback-notes 去掉前缀也是 notes：不抢别人的")
    check(!r[10].has, "backup-script 不是 backup 的证据（后面不是序号）")
    check(!r[11].has, "写着的那份不在：没有")
    eq(r[11].missing, ["cases/2026-12-05-gone.md"], "记下写的是哪份")
}

section("候选：先认候选行里写的；没写的按名字找；写了但不在的如实记下") {
    var inv = MemoryInventory()
    inv.candidates = [
        C(name: "文件命名", summary: "", line: "- 文件命名：截图文件名用日期开头（证据 cases/2026-12-02-file-naming.md，出现 1 次）", file: nil, text: ""),
        C(name: "终端主题", summary: "", line: "- 终端主题：偏好深色（证据 cases/2026-12-01-terminal.md，出现 1 次）", file: nil, text: ""),
        C(name: "周末不打扰", summary: "", line: "- 周末不打扰：周末只在要紧时提醒", file: nil, text: ""),
        C(name: "字体大小", summary: "", line: "- 字体大小：偏大", file: nil, text: ""),
    ]
    inv.cases = [K(name: "2026-12-02-file-naming.md", heading: nil), K(name: "2026-12-02-周末不打扰.md", heading: nil)]
    let r = MemoryEvidence.check(inv).candidates
    eq(r[0].files, ["2026-12-02-file-naming.md"], "候选行里写的那份在")
    check(!r[0].byName, "不是按名字找的")
    check(!r[1].has, "写的那份不在：没有证据")
    eq(r[1].missing, ["cases/2026-12-01-terminal.md"], "记下写的是哪份")
    eq(r[2].files, ["2026-12-02-周末不打扰.md"], "没写、按名字对上了")
    check(r[2].byName, "标明是按名字找的")
    check(!r[3].has && r[3].missing.isEmpty, "什么都没有")
}

section("「没有证据 N 条」：确认过的 + 候选，从真的目录里读") {
    freshRoot("evidence")
    write("MEMORY.md", "- [回复用中文、简短](reply-style.md) — 回复默认用中文\n- [下载文件夹每周五清一次](download-cleanup.md) — 超过 30 天的安装包挪走\n")
    write("reply-style.md", memFile("reply-style", type: "feedback", "回复默认用中文，先说结论。"))
    write("download-cleanup.md", memFile("download-cleanup", type: "user", "每周五把下载文件夹里超过 30 天的安装包挪进废纸篓。"))
    write("LEARNING.md", "- 终端主题：偏好深色（证据 cases/2026-12-01-terminal.md，出现 1 次）\n- 文件命名：截图用日期开头（证据 cases/2026-12-02-file-naming.md，出现 1 次）\n")
    write("cases/2026-12-02-reply-style.md", "# reply-style（新记）\n用户说：以后回复用中文。\n")
    write("cases/2026-12-02-file-naming.md", "# 文件命名\n用户把截图都改成了日期开头。\n")
    let inv = MemoryInventory.read(mem)
    eq(inv.memories.map(\.file), ["reply-style.md", "download-cleanup.md"], "读出两条记忆")
    eq(inv.memories.map(\.type), ["feedback", "user"], "frontmatter 的 type")
    eq(inv.candidates.map(\.name), ["终端主题", "文件命名"], "两条候选")
    eq(inv.cases.first { $0.name == "2026-12-02-reply-style.md" }?.heading, "reply-style", "证据文件的标题")
    eq(MemoryEvidence.missingCount(in: mem), 2, "一条记忆、一条候选没有证据")
    let snap = MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir, now: now, calendar: sh)
    eq(MemoryDisplay.missingCount(snap.confirmed) + MemoryDisplay.missingCount(snap.candidates), 2, "记忆页的统计卡用同一个数")
    eq(snap.confirmed.first?.evidenceTexts["2026-12-02-reply-style.md"], "# reply-style（新记）\n用户说：以后回复用中文。\n", "证据的内容读好了")
    eq(snap.caseCount, 2, "证据份数")
}

// MARK: - 2. 记忆目录的变化

section("看目录：没变时只比大小和时间；只碰了一下不算；新增 / 改动 / 删除、索引行、候选行、证据、技能草稿") {
    freshRoot("scan")
    write("MEMORY.md", "- [甲](a.md) — 一\n- [乙](b.md) — 二\n")
    write("a.md", "甲")
    write("b.md", "乙")
    write("d.md", "丁（还没进索引）")
    write("LEARNING.md", "- 语气：偏简短（证据 cases/x.md，出现 1 次）\n- 主题：深色（出现 1 次）\n")
    write("cases/2026-12-01-a.md", "证据")
    let t0 = Date()
    let s0 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: nil, now: t0)
    eq(s0.index, ["a.md": "- [甲](a.md) — 一", "b.md": "- [乙](b.md) — 二"], "索引按文件名拆好")
    eq(s0.candidates.keys.sorted(), ["主题", "语气"], "候选按名字拆好")
    let s1 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: s0, now: t0.addingTimeInterval(1))
    check(s1.sameStamps(s0), "什么都没动：大小和时间都一样（到此为止，不读内容）")
    Thread.sleep(forTimeInterval: 0.05)
    write("a.md", "甲")   // 内容一样，只是碰了一下
    let s2 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: s1, now: Date())
    check(!s2.sameStamps(s1), "碰过的文件时间变了")
    eq(MemoryScan.diff(s1, s2), [], "内容没变：不算改动")

    Thread.sleep(forTimeInterval: 0.05)
    write("MEMORY.md", "- [乙](b.md) — 二（改了一句）\n- [丙](c.md) — 三\n- [丁](d.md) — 四\n")
    remove("a.md")
    write("b.md", "乙，改过")
    write("c.md", "丙")
    write("LEARNING.md", "- 语气：偏简短（证据 cases/x.md、cases/y.md，出现 2 次）\n- 命名：日期开头（出现 1 次）\n")
    write("cases/2026-12-03-c.md", "丙的证据")
    write("tidy/SKILL.md", "---\nname: tidy\n---\n", in: AgentMemory.draftsDir)
    let s3 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: s2, now: Date())
    let d = MemoryScan.diff(s2, s3)
    func find(_ k: String) -> MemoryChange? { d.first { $0.key == k } }
    eq(d.map(\.key), ["mem:a.md", "mem:b.md", "mem:c.md", "mem:d.md", "cand:主题", "cand:命名", "cand:语气", "case:2026-12-03-c.md", "draft:tidy"],
       "记忆在前，再是候选、证据、技能草稿")
    eq(find("mem:a.md")?.change, .deleted, "删掉的记忆")
    eq(find("mem:a.md")?.paths, ["a.md", "MEMORY.md"], "文件和索引行一起")
    eq(find("mem:a.md")?.labels, ["删掉 a.md", "改了 MEMORY"], "提交信息里怎么说")
    eq(find("mem:b.md")?.change, .modified, "改了文件和索引里的那句")
    eq(find("mem:c.md")?.change, .added, "新增的记忆")
    eq(find("mem:d.md")?.change, .added, "文件早就在、这次进了索引：算新记下")
    eq(find("mem:d.md")?.paths, ["MEMORY.md"], "只有索引行变了")
    eq(find("cand:主题")?.change, .deleted, "删掉的候选")
    eq(find("cand:命名")?.change, .added, "新的候选")
    eq(find("cand:语气")?.change, .modified, "改了的候选")
    eq(find("cand:语气")?.labels, ["改了候选「语气」"], "候选怎么说")
    eq(find("case:2026-12-03-c.md")?.paths, ["cases/2026-12-03-c.md"], "证据")
    eq(find("draft:tidy")?.paths, [], "技能草稿不在记忆仓库里：只记账不提交")
    check(find("mem:c.md")?.time != nil && find("cand:语气")?.time != nil, "新写的文件、候选行都有时刻")
    eq(find("mem:c.md")?.time, s3.files["c.md"].map { Date(timeIntervalSince1970: $0.mtime) }, "记忆文件自己的时间优先（MEMORY.md 是共用的，可能是别人最后写的）")
    eq(find("mem:d.md")?.time, s3.files["MEMORY.md"].map { Date(timeIntervalSince1970: $0.mtime) }, "只有索引行变了：用 MEMORY.md 的时间")
    check(find("mem:a.md")?.time != nil, "删掉的拿目录的修改时间当时刻")
    check(find("mem:c.md")?.names.first == "c.md", "认是谁改的：先看具体的文件名")
    eq(s3.liveKeys.contains("mem:a.md"), false, "删掉的不在了")
    check(s3.liveKeys.isSuperset(of: ["mem:b.md", "cand:命名", "case:2026-12-03-c.md", "draft:tidy"]), "还在的键")
}

section("项目的现状（now/）：新增 / 改动 / 删除各记一处，键是 now:<文件>；不当成记忆、不碰索引") {
    freshRoot("scan-now")
    write("MEMORY.md", "- [博客](project-blog.md) — 仓库和文档\n")
    write("project-blog.md", "博客的档案")
    write("now/project-blog.md", "# 博客 · 现状\n## 现在到哪\n主题挑好了。\n")
    write("now/project-old.md", "# 旧项目 · 现状\n")
    let s0 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: nil, now: Date())
    eq(s0.files.keys.sorted(), ["LEARNING.md", "MEMORY.md", "now/project-blog.md", "now/project-old.md", "project-blog.md"], "看得到 now/ 下的文件")
    check(s0.liveKeys.isSuperset(of: ["now:project-blog.md", "now:project-old.md", "mem:project-blog.md"]) && !s0.liveKeys.contains("mem:now/project-blog.md"), "还在的键：现状是 now:，不是记忆")
    Thread.sleep(forTimeInterval: 0.05)
    write("now/project-blog.md", "# 博客 · 现状\n## 现在到哪\n主题换好了，等上线。\n")
    write("now/project-site.md", "# 官网 · 现状\n")
    remove("now/project-old.md")
    let s1 = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: s0, now: Date())
    let d = MemoryScan.diff(s0, s1)
    eq(d.map(\.key), ["now:project-blog.md", "now:project-old.md", "now:project-site.md"], "只有现状的三处；项目档案和索引没动")
    eq(d.map(\.change), [.modified, .deleted, .added], "改了、删了、新增")
    eq(d.first?.paths, ["now/project-blog.md"], "跟着提交的是 now/ 下那个文件")
    eq(d.map { $0.labels.first ?? "" }, ["改了现状 project-blog.md", "删掉现状 project-old.md", "新增现状 project-site.md"], "提交信息里怎么说")
    check(d.allSatisfy { $0.time != nil }, "都有时刻（删掉的拿 now/ 目录的修改时间）")
    let inv = MemoryInventory.read(mem)
    eq(inv.memories.compactMap(\.file), ["project-blog.md"], "记忆页的清单里没有现状")
    eq(MemoryEvidence.missingCount(in: mem), 1, "「没有证据」只数那条记忆，现状不要证据")
}

// MARK: - 3. 归属

func win(_ s: String, _ from: String, _ to: String?, conv: UUID? = nil, kind: MemorySourceOrigin.Kind = .conversation, ex: String? = nil,
         touched: [String] = []) -> MemoryWindow {
    MemoryWindow(session: s, origin: MemorySourceOrigin(kind: kind, conversation: conv, session: s, excerpt: ex),
                 start: date(from), end: to.map(date), touched: touched)
}

func change(_ key: String = "mem:reply-style.md", at: String?, names: [String] = ["reply-style.md", "MEMORY.md"]) -> MemoryChange {
    MemoryChange(key: key, change: .added, time: at.map(date), paths: ["reply-style.md", "MEMORY.md"], names: names, labels: [])
}

section("归属：一个对话在跑就是它；两个同时在跑看工具调用；分不清如实记；没有对话在跑是来源不明") {
    let a = UUID(), b = UUID()
    let since = date("2026-12-03 10:00")
    let t = now
    // 一个在跑
    let one = MemoryAttribute.attribute(change(at: "2026-12-03 10:05:30"), windows: [win("A", "2026-12-03 10:05", "2026-12-03 10:06", conv: a)], since: since, now: t)
    if case .single(let w, let byTool) = one { eq(w.session, "A", "就是它"); check(!byTool, "不靠工具调用") } else { check(false, "一个在跑：认得出（\(one)）") }
    // 那一刻已经停下了（宽 2 秒以外）
    eq(MemoryAttribute.attribute(change(at: "2026-12-03 10:07"), windows: [win("A", "2026-12-03 10:05", "2026-12-03 10:06", conv: a)], since: since, now: t),
       .unknown, "那一刻没有对话在跑：来源不明")
    // 停下后 1 秒内写的（会话那边停下到主线程收到之间）也算它
    if case .single = MemoryAttribute.attribute(change(at: "2026-12-03 10:06:01"), windows: [win("A", "2026-12-03 10:05", "2026-12-03 10:06", conv: a)], since: since, now: t) {
        passed += 1
    } else { check(false, "宽 2 秒") }
    // 还在跑（end 为 nil）
    if case .single = MemoryAttribute.attribute(change(at: "2026-12-03 10:20"), windows: [win("A", "2026-12-03 10:05", nil, conv: a)], since: since, now: t) {
        passed += 1
    } else { check(false, "还在跑的那一轮") }

    // 两个同时在跑，都没提到这个文件：分不清
    let both = [win("A", "2026-12-03 10:05", "2026-12-03 10:10", conv: a, ex: "以后回复都用中文"), win("B", "2026-12-03 10:04", "2026-12-03 10:12", conv: b, ex: "看看这个报错")]
    let amb = MemoryAttribute.attribute(change(at: "2026-12-03 10:08"), windows: both, since: since, now: t)
    if case .ambiguous(let ws) = amb { eq(Set(ws.map(\.session)), ["A", "B"], "两个之一") } else { check(false, "两个同时在跑：分不清（\(amb)）") }
    // 一个的工具调用里提到了这个文件
    var withTool = both
    withTool[1].touched = ["修改 ~/tapkite/memory/reply-style.md"]
    let tool = MemoryAttribute.attribute(change(at: "2026-12-03 10:08"), windows: withTool, since: since, now: t)
    if case .single(let w, let byTool) = tool { eq(w.session, "B", "提到这个文件的那个"); check(byTool, "记一笔是按工具调用认的") } else { check(false, "按工具调用认（\(tool)）") }
    // 两个都改了 MEMORY.md，只有一个提到具体的记忆文件：先看具体的名字
    withTool[0].touched = ["修改 ~/tapkite/memory/MEMORY.md"]
    withTool[1].touched = ["修改 ~/tapkite/memory/MEMORY.md", "修改 ~/tapkite/memory/reply-style.md"]
    if case .single(let w, _) = MemoryAttribute.attribute(change(at: "2026-12-03 10:08"), windows: withTool, since: since, now: t) {
        eq(w.session, "B", "具体的文件名优先")
    } else { check(false, "具体的文件名优先") }
    // 两个都提到了：在这两个里分不清
    withTool[0].touched = ["修改 ~/tapkite/memory/reply-style.md"]
    if case .ambiguous(let ws) = MemoryAttribute.attribute(change(at: "2026-12-03 10:08"), windows: withTool, since: since, now: t) {
        eq(ws.count, 2, "都提到了：还是两个之一")
    } else { check(false, "都提到了") }
    // my-reply-style.md 不算提到 reply-style.md
    check(!MemoryAttribute.mentions("修改 ~/tapkite/memory/my-reply-style.md", "reply-style.md"), "名字前面连着字母、横线的不算")
    check(MemoryAttribute.mentions("Edit /Users/x/tapkite/memory/reply-style.md", "reply-style.md"), "路径里的算")

    // 同一份对话记录前后换过会话（接不回来另开了一个）：算一个
    let same = [win("A1", "2026-12-03 10:05", "2026-12-03 10:06", conv: a, ex: "第一句"), win("A2", "2026-12-03 10:06", "2026-12-03 10:09", conv: a, ex: "第二句")]
    if case .single(let w, _) = MemoryAttribute.attribute(change(at: "2026-12-03 10:08"), windows: same, since: since, now: t) {
        eq(w.origin?.excerpt, "第二句", "取改动时刻落在里面的那一轮")
    } else { check(false, "同一份对话算一个") }

    // 时刻拿不准（mv 保留了原来的时间）：用上一次观察以来跑过的
    let interval = MemoryAttribute.attribute(change(at: nil), windows: [win("A", "2026-12-03 09:00", "2026-12-03 09:10", conv: a), win("B", "2026-12-03 10:05", "2026-12-03 10:06", conv: b)],
                                             since: since, now: t)
    if case .single(let w, _) = interval { eq(w.session, "B", "只有上一次观察以后跑过的那个") } else { check(false, "时刻拿不准（\(interval)）") }
    eq(MemoryAttribute.attribute(change(at: nil), windows: [], since: since, now: t), .unknown, "没有对话：来源不明")

    // 记成账本里的一条
    let e = MemoryAttribute.entry(change(at: "2026-12-03 10:08"), tool, now: t)
    eq(e.origin?.conversation, b, "记下对话记录 id")
    eq(e.origin?.session, "B", "记下后端的会话 id")
    eq(e.byTool, true, "按工具调用认的")
    let ea = MemoryAttribute.entry(change(at: "2026-12-03 10:08"), amb, now: t)
    check(ea.origin == nil && ea.candidates?.count == 2, "分不清的：记下那几个，不乱归")
    check(MemoryAttribute.entry(change(at: nil), .unknown, now: t).isUnknown, "来源不明")
    eq(MemoryAttribute.entry(change(at: nil), .unknown, now: t).at, t, "时刻拿不准的记观察到的时刻")
}

// MARK: - 4. 账本文件

func entry(_ key: String, _ change: MemoryChangeKind, _ at: String, kind: MemorySourceOrigin.Kind? = .conversation, conv: UUID? = nil,
           ex: String? = nil, backend: String? = "Claude Code", commit: String? = nil, base: String? = nil,
           candidates: [MemorySourceOrigin]? = nil, held: Bool? = nil, session: String? = nil) -> MemorySourceEntry {
    MemorySourceEntry(key: key, change: change, at: date(at),
                      origin: kind.map { MemorySourceOrigin(kind: $0, conversation: conv, backend: $0 == .settings ? nil : backend, session: session, excerpt: ex) },
                      candidates: candidates, commit: commit, base: base, held: held)
}

section("账本：一行一条追加，写坏的行跳过；清理：每条最多留 20 条（第一条留着）、删掉 30 天后清掉、总数有上限") {
    freshRoot("ledger")
    let a = entry("mem:a.md", .added, "2026-12-01 09:00", conv: UUID(), ex: "记一下", commit: "abc1234")
    let b = entry("cand:语气", .modified, "2026-12-02 09:00", kind: nil)
    MemoryLedger.append([a], mem)
    MemoryLedger.append([b], mem)
    eq(entries(), [a, b], "追加后读回来一样")
    // 追加到一半被打断的最后一行
    if let h = try? FileHandle(forWritingTo: MemoryLedger.url(mem)) { h.seekToEndOfFile(); h.write(Data("{\"key\":\"mem:x".utf8)); try? h.close() }
    eq(entries(), [a, b], "写坏的行跳过")
    MemoryLedger.append([a], mem)
    eq(entries().count, 2, "坏行后面接着追加：这一行和坏行粘在一起，也跳过（不会读出半条）")
    MemoryLedger.write([a, b], mem)
    eq(entries(), [a, b], "整份重写")
    check(MemoryLedger.url(mem).path.contains("/memory/.tapkite/"), "放在记忆目录的 .tapkite/ 下")

    // 清理
    var many: [MemorySourceEntry] = [entry("mem:a.md", .added, "2026-11-01 09:00", commit: "first")]
    for i in 0..<30 { many.append(entry("mem:a.md", .modified, "2026-11-\(String(format: "%02d", i % 28 + 1)) 10:\(String(format: "%02d", i))", commit: "c\(i)")) }
    let goneOld = entry("mem:old.md", .deleted, "2026-10-20 09:00")
    let goneNew = entry("mem:recent.md", .deleted, "2026-11-30 09:00")
    let kept = MemoryLedger.prune(many + [goneOld, goneNew], live: ["mem:a.md"], now: now)
    eq(kept.filter { $0.key == "mem:a.md" }.count, 20, "每条最多 20 条")
    eq(kept.first { $0.key == "mem:a.md" }?.commit, "first", "第一条（谁写下的）留着")
    eq(kept.filter { $0.key == "mem:a.md" }.last?.commit, "c29", "最新的留着")
    check(!kept.contains(goneOld), "删掉 30 天以上的清掉")
    check(kept.contains(goneNew), "刚删掉的先留着")
    let capped = MemoryLedger.prune((0..<50).map { entry("mem:k\($0).md", .added, "2026-12-01 09:00") } + [entry("mem:live.md", .added, "2026-11-01 09:00")],
                                    live: ["mem:live.md"], now: now, cap: 10)
    eq(capped.count, 10, "总数上限")
    check(capped.contains { $0.key == "mem:live.md" }, "超了先删不在了的，还在的留着")
}

// MARK: - 5. 提交和撤销（真的 git，临时仓库）

let convA = UUID(), convB = UUID(), convC = UUID(), convD = UUID()
var replyEntry: MemorySourceEntry?
var notesEntry: MemorySourceEntry?

section("升级后第一次：之前没提交的改动单独提交「升级前留下的改动（来源不明）」，不算到正在跑的对话头上；账本不进 git") {
    freshRoot("git")
    let initial = commitCount()
    // 升级前就有、一直没提交的
    write("MEMORY.md", "- [旧的一条](old-pref.md) — 之前对话里记的\n")
    write("old-pref.md", memFile("old-pref", type: "feedback", "表格用 Markdown 写。"))
    write("LEARNING.md", "- 终端主题：偏好深色（出现 1 次）\n")
    let src = sources()
    // 启动时碰巧有个对话在跑：那批改动不能算它的
    conv(src, "s0", convD)
    src.activity(session: "s0", running: true, at: Date().addingTimeInterval(-5))
    src.start()
    src.observeNow()
    src.activity(session: "s0", running: false, at: Date())
    eq(subject(), "升级前留下的改动（来源不明）", "单独提交一次")
    eq(subject("HEAD~1"), "来源账本不进 git", "补 .gitignore 那一行单独提交")
    eq(commitCount(), initial + 2, "就这两次")
    check(clean(), "都收进去了")
    eq(entries(), [], "那批改动不进账本（没人知道是谁写的），也没算到正在跑的对话头上")
    check((read(".gitignore") ?? "").contains(".tapkite/"), ".tapkite/ 写进了 .gitignore")
    check(!AgentMemory.git("ls-files").out.contains(".tapkite/"), "账本、上一次的样子都不进 git")
    // 再启动一次（换个实例），什么都没变：不提交
    let again = sources()
    again.start()
    again.observeNow()
    eq(commitCount(), initial + 2, "没变化不提交")
}

section("一轮对话改了记忆：提交一次，信息写来源和改了什么、带对话记录 id；账本记下同一个提交号；没变化不提交") {
    let src = sources()
    src.excerpt = { $0 == convA ? "以后回复都用中文，简短一点" : nil }
    conv(src, "sA", convA)
    let before = commitCount()
    turn(src, "sA") {
        write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [回复用中文、简短](reply-style.md) — 回复默认用中文，先说结论\n")
        write("reply-style.md", memFile("reply-style", type: "feedback", "回复默认用中文，先说结论，三五句话说完。"))
        write("cases/2026-12-03-reply-style.md", "# reply-style（新记，明确要求）\n用户说：以后回复都用中文，简短一点。\n")
    }
    src.observeNow()
    eq(commitCount(), before + 1, "提交了一次")
    eq(subject(), "对话：「以后回复都用中文，简短一点」（新增 reply-style.md、改了 MEMORY、新增证据 2026-12-03-reply-style.md）[对话 \(MemoryCommitMessage.shortID(convA))]",
       "提交信息：来源、那句话、改了什么、对话记录 id 的前 8 位")
    check(clean(), "这一轮的改动都收进去了")
    let es = entries()
    let e = es.first { $0.key == "mem:reply-style.md" }
    eq(e?.change, .added, "账本：新记下")
    eq(e?.origin?.conversation, convA, "账本：哪份对话记录")
    eq(e?.origin?.excerpt, "以后回复都用中文，简短一点", "账本：用户那一轮说的话")
    eq(e?.origin?.backend, "Claude Code", "账本：哪个后端")
    eq(e?.commit, head(), "账本里的提交号和那次提交对得上")
    eq(es.first { $0.key == "case:2026-12-03-reply-style.md" }?.commit, head(), "证据也记在同一次提交上")
    replyEntry = e
    // 没变化
    let n = commitCount(), c = es.count
    src.observeNow()
    eq(commitCount(), n, "没变化不提交")
    eq(entries().count, c, "没变化不记账")
    // 只是碰了一下
    Thread.sleep(forTimeInterval: 0.05)
    write("reply-style.md", read("reply-style.md") ?? "")
    src.observeNow()
    eq(commitCount(), n, "内容没变：不提交")
}

section("一轮对话改了项目的现状：照样提交一次、记账（键 now:<文件>）；不能当成一条记忆单独撤销") {
    let src = sources()
    src.excerpt = { $0 == convA ? "接着弄博客，主题换好了" : nil }
    conv(src, "sNow", convA)
    let before = commitCount()
    turn(src, "sNow") { write("now/project-blog.md", "# 博客 · 现状\n## 现在到哪\n主题换好了，等上线。（12-03）\n") }
    src.observeNow()
    eq(commitCount(), before + 1, "提交了一次")
    eq(subject(), "对话：「接着弄博客，主题换好了」（新增现状 project-blog.md）[对话 \(MemoryCommitMessage.shortID(convA))]", "提交信息里说是现状")
    check(clean(), "收进去了")
    let e = entries().first { $0.key == "now:project-blog.md" }
    eq(e?.change, .added, "账本记了一处")
    eq(e?.commit, head(), "提交号对得上")
    eq(e?.origin?.conversation, convA, "哪份对话")
    turn(src, "sNow") { write("now/project-blog.md", "# 博客 · 现状\n## 现在到哪\n上线了。（12-04）\n") }
    src.observeNow()
    eq(commitCount(), before + 2, "整份改写：又一次提交")
    eq(entries().filter { $0.key == "now:project-blog.md" }.map(\.change), [.added, .modified], "账本里两处")
}

section("两个对话同时在跑：分不清的提交信息写「这几个对话之一」；工具调用里提到了的认得出；没有对话在跑的写来源不明") {
    let src = sources()
    src.excerpt = { $0 == convB ? "把提交信息也改成中文" : $0 == convC ? "看看这个报错" : nil }
    conv(src, "sB", convB)
    conv(src, "sC", convC, backend: "Codex")
    src.activity(session: "sB", running: true, at: Date())
    src.activity(session: "sC", running: true, at: Date())
    write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [提交信息的写法](commit-style.md) — 提交信息用中文，一句话说清\n")
    write("commit-style.md", memFile("commit-style", type: "feedback", "提交信息用中文，一句话说清做了什么。"))
    src.activity(session: "sB", running: false, at: Date())
    src.activity(session: "sC", running: false, at: Date())
    src.observeNow()
    let s = subject()
    check(s.hasPrefix("这几个对话之一：「把提交信息也改成中文」/「看看这个报错」（新增 commit-style.md、改了 MEMORY）") || s.hasPrefix("这几个对话之一：「看看这个报错」/「把提交信息也改成中文」（新增 commit-style.md、改了 MEMORY）"),
          "分不清：如实写这几个对话之一（\(s)）")
    check(s.contains(MemoryCommitMessage.shortID(convB)) && s.contains(MemoryCommitMessage.shortID(convC)) && s.contains(" 或 "), "两个对话记录 id 都带上")
    let e = entries().last { $0.key == "mem:commit-style.md" }
    check(e?.origin == nil && Set((e?.candidates ?? []).compactMap(\.conversation)) == [convB, convC], "账本里也是这两个之一")
    eq(e?.commit, head(), "提交号对得上")

    // 工具调用里提到了：认得出
    let src2 = sources()
    src2.excerpt = { $0 == convB ? "再记一条：笔记都放在文稿里" : $0 == convC ? "这个报错怎么修" : nil }
    conv(src2, "sB2", convB)
    conv(src2, "sC2", convC)
    src2.activity(session: "sB2", running: true, at: Date())
    src2.activity(session: "sC2", running: true, at: Date())
    src2.tool(session: "sC2", title: "读取 Sources/main.swift", detail: nil)   // 没提到记忆目录的不留
    src2.tool(session: "sB2", title: "修改 ~/tapkite/memory/notes.md", detail: mem.appendingPathComponent("notes.md").path)
    write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [笔记放哪](notes.md) — 笔记都放在文稿的笔记文件夹\n")
    write("notes.md", memFile("notes", type: "reference", "笔记都放在文稿下面的笔记文件夹。"))
    src2.activity(session: "sB2", running: false, at: Date())
    src2.activity(session: "sC2", running: false, at: Date())
    src2.observeNow()
    eq(subject(), "对话：「再记一条：笔记都放在文稿里」（新增 notes.md、改了 MEMORY）[对话 \(MemoryCommitMessage.shortID(convB))]", "按工具调用认出是哪一个")
    let n = entries().last { $0.key == "mem:notes.md" }
    eq(n?.origin?.conversation, convB, "账本：认出来的那个")
    eq(n?.byTool, true, "账本：按工具调用认的")
    notesEntry = n

    // 没有对话在跑（手动改的）
    let src3 = sources()
    write("old-pref.md", memFile("old-pref", type: "feedback", "表格用 Markdown 写，列不要太多。"))
    src3.observeNow()
    eq(subject(), "来源不明：当时没有对话在跑（改了 old-pref.md）", "来源不明")
    check(entries().last { $0.key == "mem:old-pref.md" }?.isUnknown == true, "账本：来源不明")
}

section("撤销一次：只退回那一次对这条的改动（文件、索引行、那次一起写的证据），撤销也提交、进账本；后来又改过的撤不回去") {
    guard let e = replyEntry else { check(false, "前面记下的那条"); return }
    let src = sources()
    var out: MemoryRevert.Outcome?
    let others = read("commit-style.md")
    src.revert(e, title: "回复用中文、简短") { out = $0 }
    check(spin { out != nil }, "撤销有结果")
    eq(out?.paths.sorted(), ["MEMORY.md", "cases/2026-12-03-reply-style.md", "reply-style.md"], "动了哪几处")
    check(!exists("reply-style.md") && !exists("cases/2026-12-03-reply-style.md"), "文件和证据退回去了（那次是新增：删掉）")
    check(!(read("MEMORY.md") ?? "").contains("reply-style.md"), "索引里那一行去掉了")
    check((read("MEMORY.md") ?? "").contains("commit-style.md") && read("commit-style.md") == others, "别的记忆不动")
    src.observeNow()
    eq(subject(), "设置页：撤销 \(e.commit!) 对「回复用中文、简短」的改动（删掉 reply-style.md、改了 MEMORY、删掉证据 2026-12-03-reply-style.md）", "撤销本身也提交一次")
    let u = entries().last { $0.key == "mem:reply-style.md" }
    eq(u?.origin?.kind, .settings, "撤销进账本：设置页里的操作")
    eq(u?.change, .deleted, "账本：删掉")
    eq(u?.commit, head(), "账本：撤销那次的提交号")
    check(clean(), "提交干净")

    // 改动那一次也能撤：退回之前的内容
    let src2 = sources()
    src2.excerpt = { _ in "笔记改放到桌面的笔记文件夹" }
    conv(src2, "sD", convD)
    let old = read("notes.md")
    turn(src2, "sD") { write("notes.md", memFile("notes", type: "reference", "笔记改放到桌面的笔记文件夹。")) }
    src2.observeNow()
    guard let mod = entries().last(where: { $0.key == "mem:notes.md" }), mod.change == .modified else { check(false, "改动那一次进了账本"); return }

    // 写下那一次之后又改过：撤不回去，什么都不动
    guard let first = notesEntry else { check(false, "新增那一次"); return }
    let now1 = read("notes.md"), index1 = read("MEMORY.md"), headBefore = head()
    out = nil
    src2.revert(first, title: "笔记放哪") { out = $0 }
    check(spin { out != nil }, "有结果")
    eq(out, .conflict(["notes.md"]), "后来又改过：如实说哪里改过")
    eq(read("notes.md"), now1, "文件不动")
    eq(read("MEMORY.md"), index1, "索引也不动（有一处撤不回去就整个不动）")
    src2.observeNow()
    eq(head(), headBefore, "撤不回去不提交")

    // 改动那一次能撤：退回改之前的内容
    out = nil
    src2.revert(mod, title: "笔记放哪") { out = $0 }
    check(spin { out != nil }, "撤销改动有结果")
    eq(out?.paths, ["notes.md"], "只动了那个文件")
    eq(read("notes.md"), old, "退回改之前的内容")
    src2.observeNow()
    check(subject().hasPrefix("设置页：撤销 \(mod.commit!) 对「笔记放哪」的改动（改了 notes.md）"), "撤销那次的提交信息（\(subject())）")

    // 没有提交号的（git 不能用时记的）
    out = nil
    var noCommit = first; noCommit.commit = nil
    src2.revert(noCommit, title: "x") { out = $0 }
    check(spin { out != nil }, "有结果")
    if case .failed(let why)? = out { check(why.contains("没有提交号"), "没有提交号：说清楚") } else { check(false, "没有提交号的撤不了") }
}

section("自动任务：一轮停下时先不提交，收尾时补上对话记录 id 再提交；中途被别的对话的观察记下的，收尾时补上 id") {
    let src = sources()
    let taskConv = UUID()
    src.describe(session: "t1", origin: MemorySourceOrigin(kind: .task, backend: "Codex", excerpt: "每天早上九点看看下载文件夹有没有新的安装包"), waitForSettle: true)
    let before = commitCount()
    turn(src, "t1") {
        write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [安装包放哪](installers.md) — 装完的安装包挪进废纸篓\n")
        write("installers.md", memFile("installers", type: "user", "装完的安装包挪进废纸篓。"))
    }
    eq(commitCount(), before, "一轮停下时先不看（等收尾）")
    src.settle(session: "t1", conversation: taskConv)
    src.observeNow()
    eq(subject(), "自动任务：「每天早上九点看看下载文件夹有没有新的安装包」（新增 installers.md、改了 MEMORY）[对话 \(MemoryCommitMessage.shortID(taskConv))]",
       "收尾时提交，带上对话记录 id")
    eq(entries().last { $0.key == "mem:installers.md" }?.origin?.conversation, taskConv, "账本里也有")

    // 中途被别的对话的观察记下（那时还不知道对话记录 id）：收尾时补上
    let src2 = sources()
    let task2 = UUID()
    src2.describe(session: "t2", origin: MemorySourceOrigin(kind: .task, backend: "Codex", excerpt: "每周五清一次下载文件夹"), waitForSettle: true)
    src2.activity(session: "t2", running: true, at: Date())
    write("installers.md", memFile("installers", type: "user", "装完的安装包挪进废纸篓，留一份最新的。"))
    src2.observeNow()   // 别的对话停下时看的那一眼
    eq(subject(), "自动任务：「每周五清一次下载文件夹」（改了 installers.md）", "还不知道对话记录：先不带 id")
    eq(entries().last { $0.key == "mem:installers.md" }?.origin?.conversation, nil, "账本里先空着")
    src2.activity(session: "t2", running: false, at: Date())
    src2.settle(session: "t2", conversation: task2)
    src2.observeNow()
    eq(entries().last { $0.key == "mem:installers.md" }?.origin?.conversation, task2, "收尾时补上对话记录 id")
}

section("git 不能用、仓库坏了：照常记账，提交号空着，记忆照常读写") {
    let src = sources()
    conv(src, "sG", convA)
    AgentMemory.gitExecutable = "/nonexistent/git"
    turn(src, "sG") { write("no-git.md", memFile("no-git", type: "user", "没有 git 时写的。")) }
    src.observeNow()
    AgentMemory.gitExecutable = "/usr/bin/git"
    let e = entries().last { $0.key == "mem:no-git.md" }
    eq(e?.origin?.conversation, convA, "照常记账")
    eq(e?.commit, nil, "提交号空着")
    eq(read("no-git.md"), memFile("no-git", type: "user", "没有 git 时写的。"), "文件好好的")
    // 仓库坏了（.git 不见了）
    let git = mem.appendingPathComponent(".git"), moved = mem.appendingPathComponent(".git-moved")
    try? FileManager.default.moveItem(at: git, to: moved)
    turn(src, "sG") { write("no-repo.md", "仓库坏了时写的") }
    src.observeNow()
    try? FileManager.default.moveItem(at: moved, to: git)
    eq(entries().last { $0.key == "mem:no-repo.md" }?.commit, nil, "仓库坏了：照常记账，提交号空着")
    // git 好了：没提交上的那个后来又删了（既不在磁盘上、也没进过 git），不能拖累同一次里别的改动
    turn(src, "sG") {
        remove("no-git.md")
        write("after-git.md", "git 好了以后写的")
    }
    src.observeNow()
    check(subject().contains("新增 after-git.md"), "同一次里别的改动照常提交（\(subject())）")
    eq(entries().last { $0.key == "mem:after-git.md" }?.commit, head(), "提交号对得上")
    eq(entries().last { $0.key == "mem:no-git.md" }?.change, .deleted, "删掉那一下照常记账")
    // git 好了以后，这些留着的改动下次启动时收一次
    let again = sources()
    again.start()
    again.observeNow()
    eq(subject(), "之前没提交上的改动（来源不明）", "下次启动时收一次")
    check(clean(), "收干净了")
}

section("后台整理：开始前先把手上的改动提交掉；快照不产生空提交；整理期间不插提交；计数、整轮撤销不受平时的提交影响") {
    freshRoot("dream")
    let src = sources()
    src.start()
    src.observeNow()
    // 平时的一轮：自己提交
    src.excerpt = { _ in "记一下：周一上午不排会" }
    conv(src, "s1", convA)
    turn(src, "s1") {
        write("MEMORY.md", "- [周一上午不排会](no-monday-meetings.md) — 周一上午留给自己\n")
        write("no-monday-meetings.md", memFile("no-monday-meetings", type: "user", "周一上午不排会。"))
    }
    // 这一轮还没来得及看（一轮停下 1 秒后才看），整理就开始了：整理前先提交掉，不让快照扫进去
    let c0 = commitCount()
    src.dreamWillStart()
    eq(commitCount(), c0 + 1, "整理开始前：手上的改动先各自提交")
    check(subject().hasPrefix("对话：「记一下：周一上午不排会」"), "署的是那次对话（\(subject())）")
    let pre = commitCount()
    let snapshot = AgentMemory.commit("整理前快照 20261203-0400")
    eq(snapshot, nil, "没有未提交的改动：整理前快照不产生空提交")
    eq(commitCount(), pre, "提交数没变")
    let base = head()
    // 整理会话
    let dreamConv = UUID()
    src.describe(session: "d1", origin: MemorySourceOrigin(kind: .dream, backend: "Claude Code", session: "d1", excerpt: "后台整理 · 12/3：4 份对话"), waitForSettle: true)
    src.activity(session: "d1", running: true, at: Date())
    // 整理期间有个对话也改了记忆（整理的会话也开着：两个同时在跑，靠工具调用认）：照常记账，但不插提交
    conv(src, "s2", convB)
    src.excerpt = { _ in "以后会议纪要都放共享文件夹" }
    turn(src, "s2") {
        src.tool(session: "s2", title: "修改 ~/tapkite/memory/minutes.md", detail: mem.appendingPathComponent("minutes.md").path)
        write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [会议纪要放哪](minutes.md) — 共享文件夹\n")
        write("minutes.md", memFile("minutes", type: "reference", "会议纪要放共享文件夹。"))
    }
    src.observeNow()
    eq(head(), base, "整理期间不插提交")
    eq(entries().last { $0.key == "mem:minutes.md" }?.held, true, "那一处先挂着，等整理结束")
    eq(entries().last { $0.key == "mem:minutes.md" }?.origin?.conversation, convB, "照常记是哪个对话")
    // 整理自己改的：新增一条、改一条（它自己那几轮停下时也不提交）
    turn(src, "d1") {
        src.tool(session: "d1", title: "修改 ~/tapkite/memory/tone.md", detail: nil)
        src.tool(session: "d1", title: "修改 ~/tapkite/memory/no-monday-meetings.md", detail: nil)
        write("MEMORY.md", (read("MEMORY.md") ?? "") + "- [回复语气](tone.md) — 简短\n")
        write("tone.md", memFile("tone", type: "feedback", "回复简短。"))
        write("no-monday-meetings.md", memFile("no-monday-meetings", type: "user", "周一上午不排会，下午可以。"))
    }
    src.observeNow()
    eq(head(), base, "整理自己那几轮也不各自提交")
    src.activity(session: "d1", running: true, at: Date())
    src.tool(session: "d1", title: "写入 ~/tapkite/memory/cases/2026-12-03-tone.md", detail: nil)
    write("cases/2026-12-03-tone.md", "# tone\n这一轮整理里看到的。\n")
    src.activity(session: "d1", running: false, at: Date())
    // 整理收尾：它自己提交（TapKite 补提交），再报结束
    let headAfter = AgentMemory.commit("后台整理 20261203-0400（TapKite 补提交）")
    check(headAfter != nil, "整理后的那次提交")
    let basisAt = date("2026-12-02 16:58")
    src.dreamDidEnd(session: "d1", conversation: dreamConv, base: base, head: head(),
                    basis: ["mem:tone.md": [MemorySourceBasis(conversation: convA, at: basisAt, excerpt: "回复短一点")],
                            "mem:minutes.md": [MemorySourceBasis(conversation: convC, at: basisAt, excerpt: "不该补到别人头上")]])
    src.observeNow()
    eq(AgentMemory.git("rev-list", "--count", "\(base)..HEAD").out, "1", "整理前后之间只有整理自己的那一次提交")
    let es = entries()
    let tone = es.last { $0.key == "mem:tone.md" }
    eq(tone?.origin?.kind, .dream, "整理写的记成后台整理")
    eq(tone?.origin?.conversation, dreamConv, "补上整理记录 id")
    check(tone?.origin?.session?.hasPrefix("dream-") == true &&
          !es.contains { $0.origin?.session == "d1" || $0.candidates?.contains(where: { $0.session == "d1" }) == true },
          "整理证据用本机关联号，不把后端会话号写进来源或候选来源")
    eq(tone?.commit, head(), "整理期间的改动都记成整理后的那次提交")
    eq(tone?.base, base, "撤销时比的是整理前")
    eq(tone?.basis, [MemorySourceBasis(conversation: convA, at: basisAt, excerpt: "回复短一点")], "整理结束时补记：这条依据的是哪次对话")
    eq(es.last { $0.key == "mem:no-monday-meetings.md" && $0.origin?.kind == .dream }?.basis, nil, "日报里没给依据的：不补")
    eq(es.last { $0.key == "case:2026-12-03-tone.md" }?.commit, head(), "整理收尾时才看到的证据也记成那次")
    let minutes = es.last { $0.key == "mem:minutes.md" }
    eq(minutes?.commit, head(), "整理期间别的对话改的：也收在整理那次提交里（不插提交）")
    eq(minutes?.held, nil, "不再挂着")
    eq(minutes?.origin?.conversation, convB, "但来源照实记那个对话")
    eq(minutes?.basis, nil, "依据只补到整理自己写下的条目上（别的对话改的不动）")
    // 整理的计数：整理前后两次提交的差异（平时的提交不算进来）
    let counted = MemoryDream.memoryChanges(nameStatus: AgentMemory.git("-c", "core.quotePath=false", "diff", "--name-status", "-M", base, "HEAD").out)
    eq(counted.memories, 3, "改了 3 条：tone 新增、no-monday-meetings 改了、整理期间的 minutes（平时那次新增不算）")
    // 整轮撤销：只撤这一轮
    check(AgentMemory.git("revert", "--no-edit", "\(base)..\(head())").ok, "整轮撤销")
    check(!exists("tone.md") && !exists("minutes.md"), "这一轮的改动撤掉了")
    eq(read("no-monday-meetings.md"), memFile("no-monday-meetings", type: "user", "周一上午不排会。"), "平时那次提交的内容还在（只退回整理改的那一下）")
    // 整理结束后又照常提交
    src.observeNow()
    let src2 = sources()
    conv(src2, "s3", convC)
    turn(src2, "s3") { write("after.md", "整理之后写的") }
    src2.observeNow()
    check(subject().hasPrefix("对话"), "整理结束后照常提交（\(subject())）")
}

section("后台整理没跑起来（会话没建起来）：整理开始后看到的改动照常收进一次提交") {
    freshRoot("dream-failed")
    let src = sources()
    src.start(); src.observeNow()
    src.dreamWillStart()
    conv(src, "s1", convA)
    turn(src, "s1") { write("during.md", "整理没跑起来时写的") }
    src.observeNow()
    let base = head()
    src.dreamDidEnd(session: nil, conversation: nil, base: nil, head: nil)
    src.observeNow()
    check(head() != base, "收了一次")
    eq(subject(), "后台整理期间看到的改动（整理没正常结束）", "如实写")
    eq(entries().last { $0.key == "mem:during.md" }?.commit, head(), "提交号补上")
    eq(entries().last { $0.key == "mem:during.md" }?.held, nil, "不再挂着")
}

section("设置页的操作：删除当成设置页的一次操作提交、进账本") {
    freshRoot("settings")
    let shared = MemorySources.shared
    shared.observeDelay = 3600
    shared.start(); shared.observeNow()
    write("MEMORY.md", "- [下载文件夹每周五清一次](download-cleanup.md) — 超过 30 天的挪走\n")
    write("download-cleanup.md", memFile("download-cleanup", type: "user", "每周五清一次。"))
    shared.observeNow()   // 手动写的：来源不明
    let store = MemoryStore(live: false)
    store.apply(MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir, now: now, calendar: sh))
    guard let item = store.confirmed.first else { check(false, "读出那条"); return }
    store.delete(item)
    shared.observeNow()
    eq(subject(), "设置页：删除记忆「下载文件夹每周五清一次」（删掉 download-cleanup.md、改了 MEMORY）", "提交信息")
    eq(entries().last?.origin?.kind, .settings, "账本：设置页里的操作")
    eq(store.message, "已删除「下载文件夹每周五清一次」", "页面上说一句")
    check(!exists("download-cleanup.md"), "文件删了")
    guard let deletion = entries().last, deletion.change == .deleted else { check(false, "删除已经落盘"); return }
    let originalFile = mem.appendingPathComponent("download-cleanup.md")
    let foreignFile = AgentMemory.root.appendingPathComponent("foreign.md")
    write("foreign.md", "隔离测试内容", in: AgentMemory.root)
    try? FileManager.default.createSymbolicLink(at: originalFile, withDestinationURL: foreignFile)
    let indexAfterDelete = read("MEMORY.md")
    let rejected = MemoryRevert.revert(key: deletion.key, commit: deletion.commit ?? "", base: nil, dir: mem)
    check(rejected.paths.isEmpty && read("MEMORY.md") == indexAfterDelete, "撤销时新链接阻止整个恢复，索引保持不变")
    eq(try? String(contentsOf: foreignFile, encoding: .utf8), "隔离测试内容", "撤销不会写入链接另一端")
    try? FileManager.default.removeItem(at: originalFile)
    var reverted: MemoryRevert.Outcome?
    shared.revert(deletion, title: item.title) { reverted = $0 }
    check(spin { reverted != nil }, "撤销删除完成")
    eq(Set(reverted?.paths ?? []), Set(["MEMORY.md", "download-cleanup.md"]), "只还原原文和索引")
    eq(read("download-cleanup.md"), item.text, "删除后撤销保留原文")
    check(read("MEMORY.md")?.contains(item.line) == true, "删除后撤销还原原行")
    shared.observeNow()
    eq(entries().last?.change, .added, "撤销删除后的新增也落盘")
    let prior = MemoryDisplay.lifetime(item, sources: store.sources)
    store.apply(MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir))
    store.delete(item, lifetime: prior)
    check(store.messageIsWarning && exists("download-cleanup.md"), "内容完全一样，旧确认框也不能删除重建条目")
    write("LEARNING.md", "- tone：候选\n- keep：保留\n")
    write("tone.md", "同名正文仍然保留")
    shared.observeNow()
    store.apply(MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir))
    guard let candidate = store.candidates.first else { check(false, "候选存在"); return }
    store.delete(candidate)
    shared.observeNow()
    eq(read("LEARNING.md"), "- keep：保留\n", "候选仅删除本行")
    eq(read("tone.md"), "同名正文仍然保留", "不删除同名正文")
    eq(entries().last(where: { $0.key == "cand:tone" })?.change, .deleted, "候选删除事件已落盘")
}

section("记忆目录只读取可核实的原件，索引、候选、技能、证据、来源与扫描均不能借用库外内容") {
    let root = freshRoot("bounded")
    let fm = FileManager.default
    let other = root.appendingPathComponent("other", isDirectory: true)
    let text = "隔离样本的外部内容"
    write("foreign.md", text, in: other)
    write("SKILL.md", text, in: other)
    func link(_ at: URL, _ target: URL) {
        do { try fm.createSymbolicLink(at: at, withDestinationURL: target) }
        catch { check(false, "创建隔离样本链接 \(error)") }
    }
    func snap() -> MemoryStore.Snapshot {
        MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir)
    }
    let external = other.appendingPathComponent("foreign.md")
    write("MEMORY.md", "- [正常](safe.md) — 保留\n- [外部链接](jump.md) — 只读索引\n- [跨目录](../other/foreign.md)\n- [同卷别名](linked.md)\n- [索引本身](MEMORY.md)\n")
    write("safe.md", "正常内容，证据 cases/foreign.md")
    write("LEARNING.md", "- jump：链接\n- ../other/foreign：名称超出范围\n- ordinary：普通候选\n")
    link(mem.appendingPathComponent("jump.md"), external)
    link(mem.appendingPathComponent("cases/foreign.md"), external)
    try? fm.linkItem(at: external, to: mem.appendingPathComponent("linked.md"))
    link(AgentMemory.skillsDir.appendingPathComponent("out"), other)
    try? fm.createDirectory(at: AgentMemory.draftsDir.appendingPathComponent("invalid"), withIntermediateDirectories: true)
    link(AgentMemory.draftsDir.appendingPathComponent("invalid/SKILL.md"), external)
    write("normal/SKILL.md", "正常草稿", in: AgentMemory.draftsDir)
    let loaded = snap()
    eq(loaded.confirmed.count, 5, "保留索引上能看到的标题")
    eq(loaded.confirmed.first?.text, "正常内容，证据 cases/foreign.md", "正常原文可读")
    check(loaded.confirmed.dropFirst().allSatisfy { $0.unlinked && $0.file == nil && $0.text.isEmpty && $0.keys.isEmpty },
          "无效路径不提供原文、来源或文件操作")
    eq(loaded.candidates.map(\.unlinked), [true, true, false], "普通候选无单独文件仍可用")
    check(loaded.candidates.allSatisfy { $0.text.isEmpty }, "候选没有读取越界正文")
    eq(loaded.caseCount, 0, "证据链接不算有效证据")
    check(loaded.confirmed.allSatisfy { $0.evidenceTexts.isEmpty }, "不能把库外内容当作证据")
    eq(loaded.skills.map(\.name), ["normal"], "技能目录和 SKILL.md 都不跟链接")
    let scan = MemoryScan.take(memory: mem, skills: AgentMemory.skillsDir, drafts: AgentMemory.draftsDir, previous: nil, now: now)
    check(scan.files["jump.md"] == nil && scan.files["cases/foreign.md"] == nil, "扫描不跟随原文和证据链接")
    check(scan.index["../other/foreign.md"] == nil && scan.skills["skill:out"] == nil, "不把越界索引和链接技能收进扫描")
    let store = MemoryStore(live: false)
    store.apply(loaded)
    let originalIndex = read("MEMORY.md")
    for item in loaded.confirmed.dropFirst() {
        store.delete(item)
        check(store.messageIsWarning, "无法核实的原件不允许删除")
    }
    eq(read("MEMORY.md"), originalIndex, "未关联条目的索引完整保留")
    eq(try? String(contentsOf: external, encoding: .utf8), text, "外部原件未改动")
    // 在已显示之后替换草稿，随后只执行不触达系统废纸篓或外部目录的核实步骤。
    if let normal = loaded.skills.first {
        check(store.matches(normal), "草稿可核实")
        write("normal/SKILL.md", "更新草稿", in: AgentMemory.draftsDir)
        check(!store.matches(normal), "技能原文已变，拒绝旧动作")
    }
    try? fm.removeItem(at: mem.appendingPathComponent("cases"))
    link(mem.appendingPathComponent("cases"), other)
    eq(snap().caseCount, 0, "整个证据目录换成链接也不跟随")
    try? fm.removeItem(at: mem.appendingPathComponent("MEMORY.md"))
    write("index.md", "- [外部索引](foreign.md)\n", in: other)
    link(mem.appendingPathComponent("MEMORY.md"), other.appendingPathComponent("index.md"))
    check(snap().confirmed.isEmpty, "索引本身换成链接后不读取")
    link(mem.appendingPathComponent(".tapkite"), other)
    let event = entry("mem:safe.md", .added, "2026-12-01 12:00", conv: UUID())
    let outsideLedger = (MemoryLedger.line(event) ?? "") + "\n"
    write("sources.jsonl", outsideLedger, in: other)
    check(!MemoryLedger.append([event], mem), "来源位置无法核实时明确返回失败")
    MemoryLedger.write([], mem)
    MemoryLedger.writeScan(scan, mem)
    check(MemoryLedger.read(mem).isEmpty && MemoryLedger.readScan(mem) == nil, "账本目录不跟随链接")
    eq(try? String(contentsOf: other.appendingPathComponent("sources.jsonl"), encoding: .utf8), outsideLedger, "不修改链接另一端的账本")
    check(!fm.fileExists(atPath: other.appendingPathComponent("scan.json").path), "不在库外创建扫描文件")
}

section("删除事务校验原行和原文，索引失败、移除失败或并发修改都保留原件") {
    let root = freshRoot("delete-conflicts")
    let fm = FileManager.default
    let index = "- [我的偏好](pref.md) — 旧摘要\n- [另一条](other.md)\n"
    let body = "必须完整保留的正文\n"
    write("MEMORY.md", index)
    write("pref.md", body)
    write("other.md", "另一份正文")
    let store = MemoryStore(live: false)
    let initial = MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir)
    store.apply(initial)
    guard let item = store.confirmed.first else { check(false, "读出要删除的条目"); return }
    let live = MemoryStore(live: true)
    live.apply(initial)
    let state = MemoryDisplay.lifetime(item, sources: initial.sources)
    check(live.matches(item, lifetime: state), "确认前磁盘与快照相同")
    write("pref.md", "刚更新的偏好")
    check(!live.matches(item, lifetime: state), "原文变动，AI 预览也会失效")
    store.delete(item)
    check(store.messageIsWarning && read("pref.md") == "刚更新的偏好" && read("MEMORY.md") == index, "正文变更后不能删除")
    write("pref.md", body)
    let changed = index.replacingOccurrences(of: "旧摘要", with: "新摘要")
    write("MEMORY.md", changed)
    store.delete(item)
    check(store.messageIsWarning && read("pref.md") == body && read("MEMORY.md") == changed, "索引变动后两份文件保持不动")
    write("MEMORY.md", index + "- [重复指向](pref.md)\n")
    store.delete(item)
    check(store.messageIsWarning && read("pref.md") == body, "一个文件有多处索引时拒绝删除")
    for point in [MemoryFolder.Stage.staged, .written] {
        write("MEMORY.md", index)
        var reached = false
        store.delete(item) { stage in
            if stage == point {
                reached = true
                check(!exists("pref.md"), "原文已同目录暂存")
                eq(read("MEMORY.md"), point == .staged ? index : "- [另一条](other.md)\n", "移除前先更新索引")
                throw MemoryFolder.Failure.write
            }
        }
        check(reached && store.messageIsWarning, "模拟 \(point) 出错后明确报错")
        eq(read("pref.md"), body, "失败后原文已复原")
        eq(read("MEMORY.md"), index, "失败后索引已复原")
        check(((try? fm.contentsOfDirectory(atPath: mem.path)) ?? []).allSatisfy { !$0.hasPrefix(".tapkite-") }, "成功还原后不残留暂存")
    }
    store.delete(item) { stage in
        if stage == .staged { write("MEMORY.md", changed) }
    }
    check(store.messageIsWarning && read("pref.md") == body && read("MEMORY.md") == changed, "暂存后索引被更新，恢复原文并保留并发写入")
    write("MEMORY.md", index)
    write("outside.md", body, in: root)
    let outside = root.appendingPathComponent("outside.md")
    try? fm.removeItem(at: mem.appendingPathComponent("pref.md"))
    try? fm.createSymbolicLink(at: mem.appendingPathComponent("pref.md"), withDestinationURL: outside)
    store.delete(item)
    check(store.messageIsWarning && read("MEMORY.md") == index, "同内容换成链接也不能删")
    eq(try? String(contentsOf: outside, encoding: .utf8), body, "库外原件仍在")
    eq(read("other.md"), "另一份正文", "不连带修改另一份正文")
}

// MARK: - 6. 来源显示的措辞

section("来源一行：已知、分不清、TapKite 之外；记录不在了、没留记录、等整理结束；能打开、能撤销") {
    let c1 = UUID(), c2 = UUID(), gone = UUID(), d1 = UUID()
    let sources: [String: [MemorySourceEntry]] = ["mem:reply-style.md": [
        entry("mem:reply-style.md", .added, "2026-12-02 15:04", conv: c1, ex: "以后回复都用中文，简短一点", commit: "a1b2c3d"),
        entry("mem:reply-style.md", .modified, "2026-12-03 04:12", kind: .dream, conv: d1, ex: "后台整理 · 12/3：4 份对话", commit: "d4e5f6a", base: "c0ffee1"),
        entry("mem:reply-style.md", .modified, "2026-12-03 09:30", kind: nil, commit: "b7c8d9e",
              candidates: [MemorySourceOrigin(kind: .conversation, conversation: c2, excerpt: "把提交信息也改成中文"),
                           MemorySourceOrigin(kind: .conversation, conversation: gone, excerpt: "看看这个报错")]),
        entry("mem:reply-style.md", .modified, "2026-12-03 10:02", kind: nil, commit: "e1f2a3b"),
    ]]
    let rows = MemoryDisplay.sourceRows(sources, own: ["mem:reply-style.md"], now: now, calendar: sh, exists: { $0 != gone })
    eq(rows.map(\.title), ["对话 · 写下", "后台整理 · 改过", "两个对话之一 · 改过", "TapKite 之外 · 改过"], "按时间先后：写下、之后每一次改动")
    eq(rows.map(\.when), ["昨天 15:04", "今天 04:12", "今天 09:30", "今天 10:02"], "时间的说法")
    eq(rows[0].excerpt, "「以后回复都用中文，简短一点」", "用户当时说的那句加引号")
    eq(rows[0].meta, "Claude Code · 提交 a1b2c3d", "后端 · 提交号")
    eq(rows[0].conversation, c1, "那次对话还在：能打开")
    eq(rows[0].undo?.commit, "a1b2c3d", "有提交号：能撤销这一次")
    eq(rows[1].excerpt, "后台整理 · 12/3：4 份对话", "整理的说明不加引号")
    eq(rows[1].conversation, d1, "整理记录能打开")
    eq(rows[2].options.map(\.text), ["「把提交信息也改成中文」", "「看看这个报错」"], "分不清的：那几个各一行")
    eq(rows[2].options.map(\.conversation), [c2, nil], "记录不在了的那个不给点")
    check(rows[2].meta.hasPrefix("当时这几个同时在跑，分不清是哪一个"), "说清分不清")
    check(rows[3].meta.hasPrefix("当时没有对话在跑，TapKite 没看到是谁改的"), "TapKite 之外改的")
    check(rows[3].undo != nil, "TapKite 之外的改动有提交号也能撤")
    eq(MemoryDisplay.sourceTrailing(rows), "共 4 条 · 修改 3 次", "总数包含首次写下")
    eq(rows.map(\.sourceNote), [nil, nil, "来源待核对", "依据不可核实"], "有原对话、可核多条与无依据分开标记")
    let absent = MemoryDisplay.sourceRows(sources, own: ["mem:reply-style.md"], now: now, calendar: sh, exists: { _ in false })
    check(absent.allSatisfy { $0.sourceNote == "依据不可核实" }, "均未留原记录时不暗示能核对")
    eq(MemoryDisplay.sourceTrailing(Array(rows.prefix(1))), "共 1 条", "写下不算修改")
    eq(MemoryDisplay.sourceTrailing([]), "", "没有记录时不列计数")
    eq(rows[1].options, [], "旧的整理条目没有依据：不多一行")
    var based = sources
    based["mem:reply-style.md"]![1].basis = [MemorySourceBasis(conversation: c2, at: date("2026-12-02 16:58"), excerpt: "回复再短一点，三五句就行"),
                                             MemorySourceBasis(conversation: gone, at: date("2026-11-30 09:12"), excerpt: nil)]
    let rb = MemoryDisplay.sourceRows(based, own: ["mem:reply-style.md"], now: now, calendar: sh, exists: { $0 != gone })
    eq(rb[1].title, "后台整理 · 改过", "还是后台整理改的")
    eq(rb[1].options.map(\.text), ["依据 昨天 16:58 那次对话「回复再短一点，三五句就行」", "依据 11月30日 09:12 那次对话"], "依据的那几次对话各一行")
    eq(rb[1].options.map(\.conversation), [c2, nil], "记录还在的能点开，不在的不给点（显示「记录不在了」）")
    eq(rb[1].conversation, d1, "整行照旧打开那次整理的记录")
    // 账本里的新字段：旧的行读得出、新的行写得回
    let old = #"{"key":"mem:a.md","change":"added","at":786000000}"#
    eq((try? JSONDecoder().decode(MemorySourceEntry.self, from: Data(old.utf8)))?.basis, nil, "旧账本的行（没有依据）照样读")
    let round = try? JSONDecoder().decode(MemorySourceEntry.self, from: JSONEncoder().encode(based["mem:reply-style.md"]![1]))
    eq(round?.basis?.count, 2, "依据写得进、读得回")

    let more: [String: [MemorySourceEntry]] = ["mem:x.md": [
        entry("mem:x.md", .added, "2026-12-01 09:00", conv: gone, ex: "记一下", commit: "1111111"),
        entry("mem:x.md", .modified, "2026-12-02 09:00", kind: .task, conv: nil, ex: "每天早上九点看看仓库", backend: "Codex", commit: "2222222"),
        entry("mem:x.md", .modified, "2026-12-03 09:00", conv: nil, ex: "改一下"),
        entry("mem:x.md", .modified, "2026-12-03 10:00", conv: c1, ex: "再改", held: true),
    ]]
    let r2 = MemoryDisplay.sourceRows(more, own: ["mem:x.md"], now: now, calendar: sh, exists: { $0 != gone })
    eq(r2[0].meta, "Claude Code · 那次对话的记录已经不在了 · 提交 1111111", "记录不在了：如实写")
    eq(r2[0].conversation, nil, "不给点")
    eq(r2[0].when, "12月1日 09:00", "再早写日期")
    eq(r2[1].title, "自动任务 · 改过", "自动任务")
    eq(r2[1].meta, "Codex · 那次运行没有留对话记录 · 提交 2222222", "没留对话记录的那一轮")
    eq(r2[2].meta, "Claude Code · 那次没有存对话记录", "没开对话记录")
    eq(r2[2].undo, nil, "没有提交号：不能撤")
    eq(r2[3].meta, "Claude Code · 等后台整理结束一起提交", "整理期间挂着的")
    eq(r2[3].undo, nil, "挂着的不能撤")

    // 从候选升上来：候选那行删掉和记忆写下并成一行
    let promo: [String: [MemorySourceEntry]] = [
        "cand:tone": [entry("cand:tone", .added, "2026-12-01 09:00", conv: c1, ex: "回复短一点", commit: "aaaaaaa"),
                      entry("cand:tone", .deleted, "2026-12-03 09:00", conv: c2, ex: "把这条候选升进已确认", commit: "bbbbbbb")],
        "mem:tone.md": [entry("mem:tone.md", .added, "2026-12-03 09:00", conv: c2, ex: "把这条候选升进已确认", commit: "bbbbbbb")],
    ]
    let r3 = MemoryDisplay.sourceRows(promo, own: ["mem:tone.md"], lineage: ["cand:tone"], now: now, calendar: sh, exists: { _ in true })
    eq(r3.map(\.title), ["对话 · 记成候选", "对话 · 升进已确认"], "候选那一段在前，升上来那次并成一行")
    eq(r3[0].undo, nil, "候选那一段只列、不能单独撤")
    eq(r3[1].undo?.commit, "bbbbbbb", "升上来那次能撤")
    check(MemoryDisplay.knowsWriter(promo, own: ["mem:tone.md"], lineage: ["cand:tone"]), "知道最早是怎么写下的")
}

section("来源不明和推断：账本里没有写下那一次的如实说；git 历史里的线索标明是推断") {
    let onlyLater: [String: [MemorySourceEntry]] = ["mem:a.md": [entry("mem:a.md", .modified, "2026-12-03 09:00", conv: UUID())]]
    check(!MemoryDisplay.knowsWriter(onlyLater, own: ["mem:a.md"]), "只有改动、没有写下：不知道是谁写的")
    check(!MemoryDisplay.knowsWriter([:], own: ["mem:a.md"]), "没有记录：不知道")
    eq(MemoryDisplay.unknownDetail(hasLater: false),
       "TapKite 没看到它是哪次对话写的：可能是 TapKite 开始记来源之前写的，也可能是在 TapKite 之外写的（手动改的、别的程序写的）。", "没有记录")
    check(MemoryDisplay.unknownDetail(hasLater: true).contains("下面是之后看到的改动"), "有之后的改动")
    func g(_ s: String) -> MemoryGitFirst { MemoryGitFirst(commit: "abc1234", date: date("2026-12-01 04:00"), subject: s) }
    eq(MemoryDisplay.inferred(g("后台整理 20261201-0400"), now: now, calendar: sh), "推断：多半是12月1日的后台整理写下的（记忆仓库里最早出现在那次整理的提交 abc1234）。", "后台整理")
    check(MemoryDisplay.inferred(g("整理前快照 20261201-0400"), now: now, calendar: sh)?.hasPrefix("推断：12月1日后台整理之前就有了，是那之前的某次对话或手动写下的") == true, "整理前快照")
    check(MemoryDisplay.inferred(g("升级前留下的改动（来源不明）"), now: now, calendar: sh)?.hasPrefix("推断：TapKite 开始记来源之前写下、一直没提交") == true, "升级前的那批")
    check(MemoryDisplay.inferred(g("设置页：删除记忆「x」"), now: now, calendar: sh)?.hasPrefix("推断：12月1日在设置页里改的") == true, "设置页")
    eq(MemoryDisplay.inferred(g("add memory"), now: now, calendar: sh), "推断：记忆仓库里最早出现在 12月1日 04:00 的提交「add memory」（abc1234）。", "别的提交")
    eq(MemoryDisplay.inferred(g("初始化记忆"), now: now, calendar: sh), nil, "初始化那次不算线索")
    eq(MemoryDisplay.inferred(nil, now: now, calendar: sh), nil, "没有线索")

    // git 历史怎么读
    let log = "@abc1234\t2026-12-01T04:00:00+08:00\t整理前快照 20261201-0400\n\nproject-notes.md\ncases/2026-12-01-project-notes.md\n@def5678\t2026-12-02T15:00:00+08:00\t对话：「记一下」\n\nreply-style.md\nproject-notes.md\n"
    let first = MemoryGitHistory.firstAdded(log)
    eq(first["project-notes.md"]?.commit, "abc1234", "第一次出现的那次")
    eq(first["project-notes.md"]?.subject, "整理前快照 20261201-0400", "提交信息")
    eq(first["reply-style.md"]?.commit, "def5678", "后来才有的")
    let learn = "@aaa1111\t2026-12-01T04:00:00+08:00\t整理前快照\n\ndiff --git a/LEARNING.md b/LEARNING.md\n--- a/LEARNING.md\n+++ b/LEARNING.md\n@@ -0,0 +1 @@\n+- 语气：偏简短（出现 1 次）\n@bbb2222\t2026-12-02T04:00:00+08:00\t后台整理\n\n@@ -1 +1,2 @@\n-- 语气：偏简短（出现 1 次）\n+- 语气：偏简短（出现 2 次）\n+- 命名：日期开头（出现 1 次）\n"
    let fc = MemoryGitHistory.firstCandidates(learn)
    eq(fc["语气"]?.commit, "aaa1111", "候选第一次出现")
    eq(fc["命名"]?.commit, "bbb2222", "后来的候选")
}

// MARK: - 7. 交给 Agent 的两句话

func item(_ title: String, file: String?, candidate: Bool = false, line: String = "", keys: [String], missing: [String] = [], git: MemoryGitFirst? = nil) -> MemoryItem {
    MemoryItem(kind: candidate ? .candidate : .memory, title: title, summary: "", file: file, line: line, type: "user", text: "",
               evidence: MemoryEvidence.Result(files: [], missing: missing), keys: keys, gitFirst: git)
}

section("同名重建、候选晋升和技能采用，来源、日期和证据只取本次新增") {
    let old = UUID(), current = UUID(), promote = UUID()
    let m = "mem:tone.md", c = "cand:tone"
    let original = entry(m, .added, "2026-12-01 09:00", conv: old, ex: "旧的要求", commit: "0000001")
    let deleted = entry(m, .deleted, "2026-12-02 09:00", kind: .settings, commit: "0000002")
    let added = entry(m, .added, "2026-12-03 09:00", conv: current, ex: "新的要求", commit: "0000003")
    let git = MemoryGitFirst(commit: "0000001", date: original.at, subject: "旧提交的说明")
    var it = item("语气", file: "tone.md", keys: [m], git: git)
    it.lineage = [c]
    var sources = [m: [original, deleted, added]]
    func link() -> UUID? { MemoryDisplay.origin(it, sources: sources, exists: { _ in true })?.conversation }
    func prompt() -> String {
        MemoryDisplay.investigatePrompt(it, sources: sources, historyDir: nil, calendar: sh, now: now)
    }
    eq(link(), current, "新建的来源是本次新增")
    eq(MemoryDisplay.firstDate(it, sources: sources), added.at, "新建日期不借上一次")
    eq(MemoryDisplay.sourceRows(sources, own: [m], now: now, calendar: sh, exists: { _ in true }).count, 3, "原历史和撤销入口仍在")
    eq(MemoryDisplay.evidenceAction(sources, item: it, exists: { $0 == old }), .investigate, "新对话已删，旧对话在也不补证")
    check(prompt().contains("新的要求") && !prompt().contains("旧的要求") && !prompt().contains("旧提交"), "查找时排除旧原话和旧提交")
    eq(MemoryDisplay.writer(sources, item: it), added, "补证只传本次新增")
    sources[m] = [original, deleted, entry(m, .modified, "2026-12-03 09:00", conv: current)]
    eq(link(), nil, "重建时缺新增事件，不能链接")
    eq(MemoryDisplay.firstDate(it, sources: sources), nil, "修改时间不能当成新增时间")
    check(MemoryDisplay.origin(it, sources: sources, exists: { _ in true })?.text.contains("未关联") == true, "重建存疑明确未关联")
    check(!MemoryDisplay.knowsWriter(sources, own: [m]) && !prompt().contains("旧提交"), "查找不借用已删除的新增")
    sources[m] = [original, deleted]
    eq(link(), nil, "尚未收到重建事件，不误链")
    sources[m] = [original, added]
    eq(link(), nil, "缺少删除且多次新增，无法确认")

    let oldCandidate = entry(c, .added, "2026-12-01 11:00", conv: old)
    let removed = entry(c, .deleted, "2026-12-01 12:00", conv: old)
    let cand = entry(c, .added, "2026-12-02 12:00", conv: current, ex: "本次候选")
    let elevated = entry(c, .deleted, "2026-12-03 10:00", conv: promote, commit: "0000004")
    let confirmed = entry(m, .added, "2026-12-03 10:00", conv: promote, commit: "0000004")
    let candidate = item("语气", file: "tone.md", candidate: true, keys: [c, m])
    sources = [c: [oldCandidate, removed, cand], m: [original]]
    eq(MemoryDisplay.writer(sources, item: candidate), cand, "候选优先自己的本次记录，忽略同名旧正文")
    eq(link(), old, "同名但未晋升，不能借候选的来源")
    sources[m] = [original, deleted, confirmed]
    sources[c] = [oldCandidate, removed, cand, elevated, entry(c, .added, "2026-12-03 10:30", conv: old)]
    eq(link(), current, "晋升只延伸到本次候选，后续重建的同名候选不干扰")
    eq(MemoryDisplay.firstDate(it, sources: sources), cand.at, "晋升日期取本次候选")
    check(prompt().contains("本次候选") && !prompt().contains("旧提交"), "晋升后的 AI 线索不含前一轮候选")
    sources[c] = [oldCandidate, removed, elevated]
    eq(link(), nil, "本次候选新增缺失，不跨过删除")
    sources[c] = [oldCandidate, removed, cand, entry(c, .deleted, "2026-12-03 10:00", conv: old)]
    eq(link(), promote, "仅时间相同不能判断晋升")
    sources[c] = [oldCandidate, removed, cand, entry(c, .deleted, "2026-12-03 10:00", conv: promote)]
    eq(link(), current, "同轮同一来源的晋升也能核对")

    var skill = MemorySkill(name: "tone", summary: "", url: URL(fileURLWithPath: "/sample/tone"), draft: false)
    let sk = MemoryKey.skill(skill.name), dr = MemoryKey.draft(skill.name)
    func skillLink() -> UUID? { MemoryDisplay.origin(skill, sources: sources, exists: { _ in true })?.conversation }
    sources = [sk: [entry(sk, .added, "2026-12-01 09:00", conv: old), entry(sk, .deleted, "2026-12-01 19:00"),
                    entry(sk, .added, "2026-12-03 10:00", kind: .settings, ex: "采用技能")],
               dr: [entry(dr, .added, "2026-12-01 10:00", conv: old), entry(dr, .deleted, "2026-12-01 17:00"),
                    entry(dr, .added, "2026-12-02 10:00", conv: current), entry(dr, .deleted, "2026-12-03 10:00", kind: .settings, ex: "采用技能")]]
    eq(skillLink(), current, "采用的技能沿本次草稿追溯")
    skill = MemorySkill(name: "tone", summary: "", url: skill.url, draft: true)
    eq(skillLink(), nil, "旧草稿已删除，不借同名已采用技能")
    sources[dr]?.append(entry(dr, .added, "2026-12-03 11:00", conv: promote))
    eq(skillLink(), promote, "重建草稿只取新来源")
}

section("「让 Agent 补一份证据」：带上哪一条、TapKite 记下的来源（时间、那句话、对话记录 id 和文件）；照规则补，找不到依据如实说、建议删或降为候选") {
    let c1 = UUID()
    let it = item("下载文件夹每周五清一次", file: "download-cleanup.md", keys: ["mem:download-cleanup.md"])
    let w = entry("mem:download-cleanup.md", .added, "2026-12-02 15:04", conv: c1, ex: "下载文件夹每周五清一次，超过 30 天的安装包都挪走", commit: "abc1234")
    let p = MemoryDisplay.backfillPrompt(it, writer: w, recordPath: { "/tmp/history/conversations/\($0.uuidString).json" }, calendar: sh)
    for k in ["记忆 ~/tapkite/memory/download-cleanup.md（「下载文件夹每周五清一次」）没有证据", "~/tapkite/memory/cases/ 下找不到它的证据",
              "12月2日 15:04 在一次对话里写下的", "用户那一轮说的是「下载文件夹每周五清一次，超过 30 天的安装包都挪走」",
              "对话记录 \(c1.uuidString)", "/tmp/history/conversations/\(c1.uuidString).json", "照【记忆】的规则", "<那次对话的日期>-download-cleanup.md",
              "当时的情况、用户的原话、为什么这样记", "不要编", "就不要写证据", "建议删掉这条，或者降回 LEARNING.md 当候选", "等用户决定", "先别动记忆"] {
        check(p.contains(k), "有「\(k)」")
    }
    check(!p.contains("git 提交"), "不让它提交（TapKite 每轮自己提交）")
    // 候选
    let cand = item("终端主题", file: nil, candidate: true, line: "- 终端主题：偏好深色（证据 cases/2026-12-01-terminal.md，出现 1 次）", keys: ["cand:终端主题"],
                    missing: ["cases/2026-12-01-terminal.md"])
    let pc = MemoryDisplay.backfillPrompt(cand, writer: entry("cand:终端主题", .added, "2026-12-01 20:00", conv: c1, ex: "终端换成深色"), recordPath: { _ in nil }, calendar: sh)
    for k in ["~/tapkite/memory/LEARNING.md 里的候选「终端主题」没有证据", "写着证据在 cases/2026-12-01-terminal.md，但这个文件不在", "把候选行里的证据路径改成它",
              "<那次对话的日期>-终端主题.md", "建议删掉这条候选"] {
        check(pc.contains(k), "候选：有「\(k)」")
    }
    // 后台整理写下的
    let d1 = UUID()
    let pd = MemoryDisplay.backfillPrompt(it, writer: entry("mem:download-cleanup.md", .added, "2026-12-03 04:12", kind: .dream, conv: d1, ex: "后台整理 · 12/3"),
                                          recordPath: { "/h/\($0.uuidString).json" }, calendar: sh)
    check(pd.contains("12月3日 04:12 的后台整理写下的") && pd.contains("整理记录是对话记录 \(d1.uuidString)") && pd.contains("看整理记录里的卡片和说明"), "后台整理写下的：顺着整理记录去找")
    // 分不清的
    let c2 = UUID()
    let pa = MemoryDisplay.backfillPrompt(it, writer: entry("mem:download-cleanup.md", .added, "2026-12-02 15:04", kind: nil,
                                                            candidates: [MemorySourceOrigin(kind: .conversation, conversation: c1, excerpt: "清一下下载文件夹"),
                                                                         MemorySourceOrigin(kind: .conversation, conversation: c2, excerpt: "看看这个报错")]),
                                          recordPath: { "/h/\($0.uuidString).json" }, calendar: sh)
    check(pa.contains("当时有两个对话同时在跑，是其中之一") && pa.contains(c1.uuidString) && pa.contains(c2.uuidString) && pa.contains("先读这几份，认出是哪一次"), "分不清的：两份都给")
}

section("补证和查来源只在预览与确认时核对磁盘，原引用有变化时不能复用") {
    let first = UUID(), second = UUID()
    let a = MemorySourceOrigin(kind: .conversation, conversation: first)
    let b = MemorySourceOrigin(kind: .conversation, conversation: second)
    let direct = MemorySourceEntry(key: "mem:tone.md", change: .added, at: now, origin: a)
    let group = MemorySourceEntry(key: "mem:tone.md", change: .added, at: now, candidates: [a, b, a])
    var open = Set([first, second])
    var files = [first: "/fixture/a.json", second: "/fixture/b.json"]
    var folder: String? = "/fixture"
    var checks: [UUID] = [], scans = 0
    let actions = MemoryPageActions(conversationExists: { open.contains($0) },
        recordPath: { id in checks.append(id); return files[id] }, historyDir: "/cached",
        verifyHistoryDir: { scans += 1; return folder })
    check(checks.isEmpty && scans == 0, "构造页面操作时不访问文件")
    let preview = actions.reference(for: .backfill, writer: direct)
    eq(preview, .records([first: "/fixture/a.json"]), "只引原会话")
    eq(actions.reference(for: .backfill, writer: direct), preview, "发送前路径仍可核对")
    eq(checks, [first, first], "预览与确认分别核实")
    files[first] = nil
    eq(actions.reference(for: .backfill, writer: direct), nil, "会话在内存里，原文件已不可核实")
    files[first] = "/other/a.json"
    check(actions.reference(for: .backfill, writer: direct) != preview, "来源路径更换后不可复用预览")
    checks = []
    let all = actions.reference(for: .backfill, writer: group)
    eq(all, .records(files), "候选中的各个原始会话都核对")
    eq(checks, [first, second], "同一轮中的重复引用只核对一次")
    open.remove(second)
    eq(actions.reference(for: .backfill, writer: group), nil, "其中一份原对话移除即停止")
    let original = item("语气", file: "tone.md", keys: [group.key])
    eq(MemoryDisplay.evidenceAction([group.key: [group]], item: original, exists: open.contains),
       .investigate, "原始记录不全时提供查找来源入口，不能只读其中一份就补证")
    open.insert(second)
    files[second] = nil
    eq(actions.reference(for: .backfill, writer: group), nil, "其中一份对话文件无法核实即停止")
    eq(actions.reference(for: .backfill, writer: nil), nil, "缺失来源不能创建补证引用")
    eq(scans, 0, "确认文件时不额外遍历目录")
    let dir = actions.reference(for: .investigate, writer: nil)
    eq(dir, .directory("/fixture"), "查找来源预览使用动态核验的目录")
    eq(actions.reference(for: .investigate, writer: nil), dir, "发送时重新核实目录")
    eq(scans, 2, "两次独立核验")
    folder = nil
    eq(actions.reference(for: .investigate, writer: nil), nil, "目录失效，不能拿之前的路径替代")
    folder = "/other"
    check(actions.reference(for: .investigate, writer: nil) != dir, "不复用旧目录的预览")
    folder = "relative"
    eq(actions.verifiedDirectory(), nil, "不接受相对目录")
}

section("「让 Agent 查一下来源」：不知道是哪次写的；带上 git 线索；去哪查；只查不改；查到了问用户留不留，查不到直说") {
    let it = item("笔记项目", file: "project-notes.md", keys: ["mem:project-notes.md"],
                  git: MemoryGitFirst(commit: "abc1234", date: date("2026-12-01 04:00"), subject: "整理前快照 20261201-0400"))
    let p = MemoryDisplay.investigatePrompt(it, sources: [:], historyDir: "/tmp/history/conversations", calendar: sh, now: now)
    for k in ["记忆 ~/tapkite/memory/project-notes.md（「笔记项目」）没有证据，TapKite 也不知道它是哪次对话写下的",
              "线索：记忆仓库里它最早出现在 12月1日 04:00 的提交 abc1234「整理前快照 20261201-0400」", "只能说明在那之前就有了",
              "先只查、不改记忆", "git log --follow -p -- project-notes.md", "/tmp/history/conversations", "~/.claude/projects/", "~/.codex/sessions/",
              "再问用户是保留并照【记忆】的规则补一份证据，还是删掉", "用户说了再动手", "查不到就直说查不到、查过哪些地方，不要猜"] {
        check(p.contains(k), "有「\(k)」")
    }
    // 知道是哪次，但记录不在了
    let gone = UUID()
    let src: [String: [MemorySourceEntry]] = ["mem:project-notes.md": [entry("mem:project-notes.md", .added, "2026-12-02 15:04", conv: gone, ex: "记一下笔记仓库在哪",
                                                                            session: "sess-1234")]]
    let pg = MemoryDisplay.investigatePrompt(it, sources: src, historyDir: nil, calendar: sh, now: now)
    check(pg.contains("TapKite 记下它是 昨天 15:04 写下的（对话，用户那一轮说的是「记一下笔记仓库在哪」）") && pg.contains("但那次的对话记录已经不在了") && pg.contains("后端那边的会话 id 是 sess-1234"),
          "记录不在了：把知道的都给上")
    eq(MemoryDisplay.evidenceAction(src, item: it, exists: { $0 != gone }), .investigate, "写下那次的记录不在了：只能去查")
    let dream = entry("mem:project-notes.md", .added, "2026-12-02 15:04", kind: .dream, ex: "日报")
    let noLog = MemoryDisplay.investigatePrompt(it, sources: [dream.key: [dream]], historyDir: nil, calendar: sh, now: now)
    check(noLog.contains("后台整理") && !noLog.contains("用户那一轮说的是"), "不把整理摘要当作原话")
    check(noLog.contains("没有可核对的对话记录") && !noLog.contains("已经不在了"), "未保存不说成已删除")
    eq(MemoryDisplay.writerState([dream.key: [dream]], item: it, exists: { _ in true }), .noRecord, "从未保存与记录被移除分开")
    eq(MemoryDisplay.evidenceAction(src, item: it, exists: { _ in true }), .backfill, "记录还在：补证据")
    eq(MemoryDisplay.evidenceAction([:], item: it, exists: { _ in true }), .investigate, "不知道是哪次：去查")
    let candidate = item("终端主题", file: nil, candidate: true, keys: ["cand:终端主题"])
    check(MemoryDisplay.investigatePrompt(candidate, sources: [:], historyDir: nil, calendar: sh, now: now).contains("git log --follow -p -- LEARNING.md（找这条候选是哪次加进来的）"),
          "候选：去翻 LEARNING.md 的历史")
    // 没有证据时详情里的说明：知道 / 知道但记录不在了 / 不知道，三种说法不混
    eq(MemoryDisplay.writerState(src, item: it, exists: { _ in true }), .known, "知道、记录还在")
    eq(MemoryDisplay.writerState(src, item: it, exists: { $0 != gone }), .recordGone, "知道、记录不在了")
    eq(MemoryDisplay.writerState([:], item: it, exists: { _ in true }), .unknown, "不知道")
    let lines = MemoryDisplay.noEvidenceLines(it, state: .unknown)
    check(lines[0].hasPrefix("记忆规则要求每条记忆在 cases/ 里配一份证据") && lines[1].hasPrefix("TapKite 也不知道它是哪次对话写的"), "来源不明时的说明")
    check(MemoryDisplay.noEvidenceLines(it, state: .known)[1].hasPrefix("TapKite 记下了它是哪次写下的：可以让 Agent 照那次的对话记录补一份"), "来源已知时的说明")
    check(MemoryDisplay.noEvidenceLines(it, state: .recordGone)[1].hasPrefix("TapKite 记下了它是哪次写下的，但那次的对话记录已经不在了"), "记录不在了：不说成不知道")
    check(MemoryDisplay.noEvidenceLines(candidate, state: .unknown)[0].hasPrefix("记忆规则要求候选行里写明证据在哪"), "候选的说明")
}

// MARK: - 8. 离屏渲染

/// 假数据：一份记忆目录（带 git 历史，提交时间是固定的）和账本
func makePageData() -> (store: MemoryStore, records: [ConversationRecord], known: Set<UUID>, ids: [String: String]) {
    freshRoot("page")
    func iso(_ s: String) -> String { s + ":00+08:00" }
    // 12/1 那次整理前快照收进了笔记项目（没有账本记录：来源不明，推断）
    write("MEMORY.md", "- [笔记项目](project-notes.md) — 本地笔记仓库的位置和常用命令\n")
    write("project-notes.md", memFile("project-notes", type: "project", "笔记仓库在 ~/Documents/notes，用 `make serve` 本地预览，图片放 assets/ 下面。\n\n**Why:** 每次问笔记在哪都要重新找。\n\n**How to apply:** 提到笔记、知识库时先看这里。"))
    gitAt(iso("2026-12-01T04:00"), ["add", "-A"])
    gitAt(iso("2026-12-01T04:00"), ["commit", "-q", "-m", "整理前快照 20261201-0400"])
    write("MEMORY.md", (read("MEMORY.md") ?? "")
          + "- [回复用中文、简短](reply-style.md) — 回复默认用中文，先说结论，三五句话说完\n"
          + "- [下载文件夹每周五清一次](download-cleanup.md) — 每周五把下载文件夹里超过 30 天的安装包挪进废纸篓\n"
          + "- [提交信息的写法](commit-style.md) — 提交信息用中文，一句话说清做了什么\n")
    write("reply-style.md", memFile("reply-style", type: "feedback", "回复默认用中文，先说结论，三五句话说完；要展开的用列表。\n\n**Why:** 用户说长段落看不下去。\n\n**How to apply:** 所有回答，除非用户要详细的。"))
    write("download-cleanup.md", memFile("download-cleanup", type: "user", "每周五下午把下载文件夹里超过 30 天的 .dmg、.pkg 挪进废纸篓，别的文件不动。"))
    write("commit-style.md", memFile("commit-style", type: "feedback", "提交信息用中文，一句话说清做了什么；不写「修复问题」这种空话。\n\n**Why:** 用户回看历史时要一眼看懂。\n\n**How to apply:** 每次替用户提交时。"))
    write("cases/2026-12-02-reply-style.md", "# reply-style（新记，明确要求）\n12-02 15:04 的对话：用户说「以后回复都用中文，简短一点，别一大段」。\n为什么记：明确要求，以后都这样。\n")
    write("cases/2026-11-28-commit-style.md", "# commit-style（新记，明确纠正）\n11-28 的对话：替用户提交时写了英文，用户说「提交信息用中文，一句话说清」。\n为什么记：明确纠正。\n")
    write("LEARNING.md", "- 终端主题：偏好深色主题（证据 cases/2026-12-01-terminal-theme.md，出现 1 次）\n- 截图命名：截图文件名用日期开头（证据 cases/2026-12-02-screenshot-naming.md，出现 1 次）\n")
    write("cases/2026-12-01-terminal-theme.md", "# 终端主题\n12-01 的对话里把终端换成了深色主题。\n")
    write("tidy-downloads/SKILL.md", "---\nname: tidy-downloads\ndescription: 把下载文件夹里的安装包按时间清理\n---\n\n1. 列出超过 30 天的 .dmg、.pkg\n2. 挪进废纸篓\n", in: AgentMemory.draftsDir)
    gitAt(iso("2026-12-03T09:40"), ["add", "-A"])
    gitAt(iso("2026-12-03T09:40"), ["commit", "-q", "-m", "对话：「以后回复都用中文，简短一点」（新增 reply-style.md、改了 MEMORY）"])

    let c1 = UUID(), c2 = UUID(), c3 = UUID(), gone = UUID(), d1 = UUID(), c4 = UUID()
    var es: [MemorySourceEntry] = []
    // 回复用中文：写下（有证据）
    es.append(entry("mem:reply-style.md", .added, "2026-12-02 15:04", conv: c1, ex: "以后回复都用中文，简短一点，别一大段", commit: "3f9a2c1"))
    es.append(entry("case:2026-12-02-reply-style.md", .added, "2026-12-02 15:04", conv: c1, ex: "以后回复都用中文，简短一点，别一大段", commit: "3f9a2c1"))
    // 下载文件夹：写下了，但没留证据（来源已知）
    es.append(entry("mem:download-cleanup.md", .added, "2026-12-02 17:40", conv: c2, ex: "下载文件夹每周五清一次，超过 30 天的安装包都挪走", backend: "Codex", commit: "7b1e0d4"))
    // 提交信息：写下后改过三次（整理、两个之一、TapKite 之外）
    es.append(entry("mem:commit-style.md", .added, "2026-11-28 21:15", conv: c3, ex: "提交信息用中文，一句话说清", commit: "51c8e22"))
    var byDream = entry("mem:commit-style.md", .modified, "2026-12-03 04:12", kind: .dream, conv: d1, ex: "后台整理 · 12/3：4 份对话", commit: "9d0f6b3", base: "8a7e5c2")
    byDream.basis = [MemorySourceBasis(conversation: c4, at: date("2026-12-02 16:58"), excerpt: "提交信息别写「修复问题」这种空话")]
    es.append(byDream)
    es.append(entry("mem:commit-style.md", .modified, "2026-12-03 09:31", kind: nil, commit: "c2d4e6f",
                    candidates: [MemorySourceOrigin(kind: .conversation, conversation: c4, backend: "Claude Code", excerpt: "提交信息别写「修复问题」这种空话"),
                                 MemorySourceOrigin(kind: .conversation, conversation: gone, backend: "Codex", excerpt: "看看这个报错")]))
    es.append(entry("mem:commit-style.md", .modified, "2026-12-03 10:02", kind: nil, commit: "e5a1f70"))
    // 候选：截图命名（写了证据但文件不在）
    es.append(entry("cand:截图命名", .added, "2026-12-02 22:10", conv: gone, ex: "截图都改成日期开头吧", commit: "0aa31bd"))
    // 技能草稿
    es.append(entry("draft:tidy-downloads", .added, "2026-12-03 04:12", kind: .dream, conv: d1, ex: "后台整理 · 12/3：4 份对话"))
    MemoryLedger.write(es, mem)

    let store = MemoryStore(live: false)
    store.apply(MemoryStore.load(dir: mem, skillsDir: AgentMemory.skillsDir, draftsDir: AgentMemory.draftsDir, now: now, calendar: sh))
    var dream = ConversationRecord(started: date("2026-12-03 04:12"), updated: date("2026-12-03 04:31"), agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil)
    dream.id = d1
    dream.turns = [ConversationTurn(role: .user, text: "后台整理 · 12/3：4 份对话", date: date("2026-12-03 04:12")),
                   ConversationTurn(role: .assistant, text: "都收尾了，改了 1 条记忆，写了 1 个技能草稿。\n\n这次整理读了 4 份对话，改了 1 条记忆，写了 1 个技能草稿，没有对外做任何动作。另有 2 条记忆没有证据，在设置的记忆页里能看到。", date: date("2026-12-03 04:31"))]
    var ids: [String: String] = [:]
    for i in store.confirmed + store.candidates { ids[i.title] = i.id }
    return (store, [dream], [c1, c2, c3, c4, d1], ids)
}

/// 第十三轮记忆正文、候选和证据。与原生账本测试分开，所有标题都来自审阅样本。
func reviewMemoryStore(long: Bool = false) -> MemoryStore {
    let store = MemoryStore(live: false)
    var snapshot = MemoryStore.Snapshot()
    func add(_ name: String, _ title: String, _ body: String, _ created: String, _ source: String?,
             _ quote: String?, candidate: Bool = false, deleted: Bool = false) {
        let key = candidate ? "cand:" + title : "mem:" + name + ".md"
        let file = name + ".md"
        let evidence = quote.map { [file: $0] } ?? [:]
        let item = MemoryItem(kind: candidate ? .candidate : .memory, title: title,
                              summary: body, file: candidate ? nil : file, line: "- " + title,
                              type: "feedback", text: candidate ? "" : body,
                              evidence: MemoryEvidence.Result(files: Array(evidence.keys)),
                              evidenceTexts: evidence, keys: [key])
        if candidate { snapshot.candidates.append(item) } else { snapshot.confirmed.append(item) }
        let id: UUID? = source == nil || deleted || quote == nil ? nil : UUID()
        let kind: MemorySourceOrigin.Kind? = source == nil ? nil : (quote == nil ? .dream : .conversation)
        snapshot.sources[key] = [entry(key, .added, created, kind: kind, conv: id, ex: source)]
        snapshot.caseCount += evidence.count
    }
    add("blog", "博客正文优先考虑手机阅读", "排版先看手机上的字号和阅读体验。调整主题时保留旧文章的链接。", "2026-12-06 16:42",
        "对比博客模板和加载速度", "博客正文要先考虑手机阅读。第二套主题继续用，旧文章的链接都保留。")
    add("meeting", "会议纪要先写结论", "先写结论，再列行动项和负责人。", "2026-12-07 14:12",
        "整理评审会议纪要", "以后会议纪要先写结论，再列行动项和负责人。")
    add("digest", "周报按项目整理", "先列有变化的项目，最后附上尚未解决的问题。", "2026-11-28 12:00", nil, nil)
    add("reply-style", "回复先说结论，三五句说完", "先给出结论，尽量在三五句话内说完。", "2026-12-07 15:10",
        "翻译设置页的报错", "翻译太长了，三五句就够。")
    add("prefs-download", "下载文件夹按类型分", "整理下载文件夹时，把截图单独放一个文件夹。", "2026-12-06 21:30",
        "把下载文件夹按类型整理一下（原对话已删除）", "截图也单独放一个文件夹。", deleted: true)
    add("reader", "博客配图偏好低饱和度", "一篇文章的配图被要求调淡。是否适用于其他文章，仍待确认。", "2026-12-07 17:18",
        "博客配图怎么选", "这篇文章的配图颜色淡一点，别抢了正文。", candidate: true)
    add("tidy-desk", "周五下班前提醒整理桌面", "还没创建提醒。", "2026-12-08 04:12", "日报", nil, candidate: true)
    if long {
        for i in 1...24 {
            add("more-\(i)", "第 \(i) 条 · " + String(repeating: "文案较长的项目约定", count: 4),
                String(repeating: "材料来自测试，长段落也要能滚动读完。\n", count: 20), "2026-12-07 18:14",
                "检查长文本阅读", String(repeating: "项目页面需保留每次修改的依据。", count: 8))
        }
    }
    store.apply(snapshot)
    return store
}

section("分类顺序、同组顺序、缺省类型与搜索") {
    var items = [MemoryItem]()
    for (n, type) in ["feedback", "reference", "user", "project", "feedback", "", "future"].enumerated() {
        var row = item("条目" + String(n), file: nil, line: String(n), keys: [])
        row.type = type
        items.append(row)
    }
    let groups = MemoryDisplay.groups(items)
    eq(groups.map { $0.id.label.title }, ["关于你", "偏好与纠正", "项目", "引用", "其他"], "关于你与偏好独立")
    eq(groups.map { $0.items.count }, [1, 2, 1, 1, 2], "空类型和未知类型归其他")
    eq(groups.flatMap(\.items).map(\.line), ["2", "0", "4", "3", "1", "5", "6"], "键盘顺序与视觉顺序一致，同组保留索引顺序")
    let search = MemoryDisplay.Filter(query: "偏好 已确认", onlyMissing: true, calendar: sh, sources: [:])
    let filtered = MemoryDisplay.groups(items.filter(search.includes))
    eq(filtered.map { $0.id.label.title }, ["偏好与纠正"], "按分类名搜索可叠加缺证筛选，不展示空分类")
    eq(filtered.first?.items.count, 2, "筛选后数字只计匹配项")
    eq(MemoryDisplay.groups([]).count, 0, "空库不出现空标题")
    var candidate = items[2]
    candidate.kind = .candidate
    eq(MemoryDisplay.categoryTitle(candidate), "候选", "未确认时保留候选标识")
}

section("本页搜索覆盖标题、正文、原话、来源、日期和技能，且区分候选、已确认与缺证据") {
    let s = reviewMemoryStore()
    func hits(_ query: String, missing: Bool = false) -> [String] {
        let filter = MemoryDisplay.Filter(query: query, onlyMissing: missing, calendar: sh, sources: s.sources)
        return (s.confirmed + s.candidates).filter(filter.includes).map(\.title)
    }
    eq(hits("博客"), ["博客正文优先考虑手机阅读", "博客配图偏好低饱和度"], "分组内顺序不变")
    eq(hits("博客 主题 旧文章"), ["博客正文优先考虑手机阅读"], "所有词匹配，允许跨字段")
    eq(hits("低饱和度 抢了正文"), ["博客配图偏好低饱和度"], "证据原话")
    eq(hits("对比博客模板"), ["博客正文优先考虑手机阅读"], "来源")
    eq(hits("１２月７日 候选"), ["博客配图偏好低饱和度"], "全角与日期")
    eq(hits("  12 月 7 日   已确认 ").count, 2, "多空格和分词")
    eq(hits("候选", missing: true), ["周五下班前提醒整理桌面"], "缺证过滤叠加搜索")
    eq(hits("全部不匹配").count, 0, "无命中")
    let old = makePageData()
    let skillFilter = MemoryDisplay.Filter(query: "ＴＩＤＹ 草稿", onlyMissing: false, calendar: sh, sources: old.store.sources)
    eq(old.store.skills.filter(skillFilter.includes).map(\.name), ["tidy-downloads"], "技能支持大小写与宽度归一")
    let blog = s.confirmed[0]
    let basis = MemoryDisplay.origin(blog, sources: s.sources, exists: { _ in true })
    eq(basis?.text, "对比博客模板和加载速度", "来源摘要取原始写入")
    check(basis?.conversation != nil, "已留存的原对话")
    eq(MemoryDisplay.origin(blog, sources: s.sources, exists: { _ in false })?.conversation, nil, "原对话已删除")
    eq(MemoryDisplay.origin(s.confirmed[2], sources: s.sources, exists: { _ in true }), nil, "来源未知无伪造出处")
    eq(MemoryDisplay.dateLabel(MemoryDisplay.firstDate(blog, sources: s.sources), calendar: sh), "12 月 6 日", "日期取账本")
    eq(MemoryDisplay.dateLabel(nil, calendar: sh), "", "没有日期不捏造")
}

section("跳转等首次快照就绪再认领，区分技能、记忆和已移除项") {
    let nav = MemoryPageNavigator()
    nav.query = "会议"
    nav.target = "blog.md"
    nav.onlyMissing = true
    let loading = MemoryStore(live: true)
    eq(nav.resolve(in: loading), nil, "载入中暂不消耗")
    eq(nav.target, "blog.md", "载入中保留目标")
    let sample = reviewMemoryStore()
    loading.apply(.init(confirmed: sample.confirmed, candidates: sample.candidates))
    eq(nav.resolve(in: loading), .item(sample.confirmed[0].id), "收到真实条目后跳转")
    eq(nav.target, nil, "已处理的请求不重放")
    eq(nav.query, "", "显式跳转消除冲突搜索")
    check(!nav.onlyMissing, "显式跳转取消缺证过滤")
    let other = makePageData().store
    let destination = MemoryPage.Selection.skill(other.skills[0].id)
    nav.selectedTarget = destination
    eq(nav.resolve(in: other), destination, "全局搜索跳转技能")
    eq(nav.lastSelection, destination, "切页保存选择")
    nav.query = "项目"
    nav.selectedTarget = .item("不存在")
    eq(nav.resolve(in: other), nil, "不存在的目标不借用第一条")
    eq(nav.query, "项目", "不存在的目标不改原筛选")
    check(other.messageIsWarning, "移除后提供反馈")
}

section("记忆计划区分暂停、关闭、实际运行，保存计划不改变记录偏好") {
    var enabled = true, hour = 17
    var dream = MemoryPageDream(enabled: Binding(get: { enabled }, set: { enabled = $0 }),
                                hour: Binding(get: { hour }, set: { hour = $0 }),
                                lastRun: date("2026-12-03 04:31"), keepHistory: false)
    eq(dream.schedule, .paused, "关闭记录后即使计划仍开着也不自动整理")
    eq(dream.label(compact: false), "自动整理暂停 · 计划 17:00", "暂停时入口明确时刻是计划偏好")
    eq(dream.label(compact: true), "暂停 · 计划 17:00", "窄窗保留计划和暂停")
    eq(dream.status(now: now, calendar: sh), ReportScheduleCopy.paused, "上次整理时间不能掩盖暂停状态")
    check(!dream.schedule.active, "暂停时不显示已启用的运行标识")
    let feedback = dream.save(enabled: true, hour: 17)
    eq(feedback, dream.schedule.explanation, "保存后反馈与计划说明一致")
    check(feedback.contains(ReportScheduleCopy.paused) && feedback.contains(ReportScheduleCopy.resume), "说明原因与恢复方式")
    check(feedback.contains(ReportScheduleCopy.manual), "明确手动整理的范围")
    check(!feedback.contains("17:00") && !feedback.contains("每天"), "没有待执行时间承诺")
    check(enabled && !dream.keepHistory && hour == 17, "时间和两个独立开关都保留")
    let changed = dream.save(enabled: true, hour: 9)
    eq(dream.label(compact: false), "自动整理暂停 · 计划 09:00", "暂停时修改时间后入口同步")
    eq(dream.label(compact: true), "暂停 · 计划 09:00", "小窗时刻同步")
    check(!dream.keepHistory && enabled && hour == 9, "修改时刻不会解除暂停或更改记录偏好")
    check(changed.contains(ReportScheduleCopy.paused) && !changed.contains("以后整理"), "保存新时刻不承诺执行")
    _ = dream.save(enabled: true, hour: 17)
    dream.running = true
    eq(dream.label(compact: false), "正在整理…", "手动仍可运行")
    eq(dream.status(now: now, calendar: sh), "正在整理…", "统计显示实际运行状态")
    eq(dream.schedule, .paused, "本轮运行没有开启自动整理")
    dream.running = false
    let off = dream.save(enabled: false, hour: 17)
    eq(dream.schedule, .disabled, "两个偏好都关闭时如实显示已关闭")
    eq(dream.label(compact: false), ReportScheduleCopy.disabled, "关闭标题")
    eq(dream.status(now: now, calendar: sh), ReportScheduleCopy.disabled, "关闭时不显示历史时间")
    check(off.contains(ReportScheduleCopy.manual) && !off.contains(ReportScheduleCopy.resume), "关闭后不承诺恢复")
    dream.keepHistory = true
    eq(dream.schedule, .disabled, "重新保存记录也不会替用户打开自动整理")
    dream.keepHistory = false
    _ = dream.save(enabled: true, hour: 17)
    eq(dream.schedule, .paused, "仅修改计划，记录仍关闭")
    dream.keepHistory = true
    eq(dream.schedule, .daily(17), "恢复记录后沿用原时刻")
    check(dream.schedule.active, "恢复后计划才会生效")
    check(dream.schedule.explanation.contains(ReportScheduleCopy.catchUp) && dream.schedule.explanation.contains("空闲 10 分钟"), "计划同时说明正常和错过两种触发条件")
    check(dream.status(now: now, calendar: sh).hasPrefix("上次整理"), "可运行时保留上次时间")
    dream.lastRun = nil
    let saved = dream.save(enabled: true, hour: 9)
    eq(hour, 9, "修改时刻落到绑定")
    eq(saved, "每天 09:00 后空闲时整理", "有效的计划保存时显示时刻与空闲条件")
    eq(dream.status(now: now, calendar: sh), saved, "从未执行过时才用计划说明代替上次运行")
}

func render(_ page: some View, size: CGSize, dark: Bool, to url: URL) -> Bool {
    let v = page
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(DS.Color.accent)
        .environment(\.colorScheme, dark ? .dark : .light)
        // 不在窗口里没有显示刷新，动效走不动（淡入的卡片一直是透明的）：直接跳到终点
        .transaction { $0.disablesAnimations = true; $0.animation = nil }
    let host = NSHostingView(rootView: v)
    host.frame = CGRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    for _ in 0..<10 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: url)) != nil
}

section("记忆页的数据：读出来的条目、证据、账本、git 线索") {
    let d = makePageData()
    let s = d.store
    eq(s.confirmed.map(\.title), ["笔记项目", "回复用中文、简短", "下载文件夹每周五清一次", "提交信息的写法"], "四条记忆")
    eq(s.confirmed.map { $0.evidence.has }, [false, true, false, true], "哪几条有证据")
    eq(MemoryDisplay.missingCount(s.confirmed) + MemoryDisplay.missingCount(s.candidates), 3, "没有证据：两条记忆、一条候选")
    eq(s.confirmed.first?.gitFirst?.subject, "整理前快照 20261201-0400", "笔记项目的线索：最早出现在哪次提交")
    eq(s.sources["mem:commit-style.md"]?.count, 4, "提交信息那条：写下 + 改过三次")
    eq(s.skills.map(\.name), ["tidy-downloads"], "技能草稿")
    if let draft = s.skills.first {
        let source = MemoryDisplay.origin(draft, sources: s.sources, exists: { _ in true })
        eq(source?.conversation, s.sources["draft:tidy-downloads"]?.first?.origin?.conversation, "草稿直达写下它的对话")
        check(source?.conversation != nil, "原对话可用时显示草稿来源")
        eq(MemoryDisplay.origin(draft, sources: s.sources, exists: { _ in false })?.conversation, nil, "草稿来源删除时不再跳转")
        eq(MemoryDisplay.origin(draft, sources: [:], exists: { _ in true }), nil, "草稿来源未知时不虚构")
    }
}

section("日报卡上的「看这条记忆」：键（记忆文件名 / cand:候选名）→ 记忆页里那一条；地址来回；删掉了的、对不上的没有") {
    let d = makePageData()
    let s = d.store
    func find(_ k: String) -> MemoryItem? { MemoryDisplay.item(forKey: k, confirmed: s.confirmed, candidates: s.candidates) }
    eq(find("reply-style.md")?.title, "回复用中文、简短", "记忆文件名")
    eq(find("commit-style.md")?.id, d.ids["提交信息的写法"], "选中的就是记忆页里那一条（同一个 id）")
    eq(find("cand:截图命名")?.isCandidate, true, "候选按名字")
    eq(AICardProtocol.memoryKey(fromLink: AICardProtocol.memoryLink("cand:截图命名")).flatMap(find)?.title, "截图命名", "中文名的候选：地址编码来回还认得")
    eq(find("gone.md")?.title, nil, "删掉了的：没有")
    eq(find("截图命名")?.title, nil, "候选名不带 cand: 不会认成记忆")
    eq(find("cand:回复用中文、简短")?.title, nil, "记忆的标题不会认成候选")
    let nav = MemoryPageNavigator()
    nav.target = "cand:截图命名"
    eq(nav.target, "cand:截图命名", "导航先记下要选哪一条，记忆页接住以后清掉（离屏图那一节里验）")
}

if let out = ProcessInfo.processInfo.environment["MEMORY_PAGE_SNAPSHOT_DIR"], !out.isEmpty {
    let dir = URL(fileURLWithPath: out, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let d = makePageData()
    let dream = MemoryPageDream(enabled: .constant(true), hour: .constant(4), running: false, lastRun: date("2026-12-03 04:31"))
    let actions = MemoryPageActions(conversationExists: { d.known.contains($0) })
    // 内容区 858 × 680，另验长图和窄窗。
    let normal = CGSize(width: 858, height: 680), tall = CGSize(width: 858, height: 1000), narrow = CGSize(width: 580, height: 468)
    func page(_ title: String?, onlyMissing: Bool = false, skill: Bool = false, history: Bool = false) -> MemoryPage {
        var sel: MemoryPage.Selection?
        if let title, let id = d.ids[title] { sel = .item(id) }
        if skill, let s = d.store.skills.first { sel = .skill(s.id) }
        return MemoryPage(store: d.store, dream: dream, actions: actions, selection: sel, onlyMissing: onlyMissing,
                          clock: { now }, calendar: sh, navigator: MemoryPageNavigator(), showHistory: history)
    }
    let review = reviewMemoryStore(), longer = reviewMemoryStore(long: true)
    let sampleNow = date("2026-12-08 10:00")
    func sample(_ store: MemoryStore, item: MemoryItem?) -> MemoryPage {
        MemoryPage(store: store, dream: dream, actions: MemoryPageActions(), selection: item.map { .item($0.id) },
                   clock: { sampleNow }, calendar: sh, navigator: MemoryPageNavigator())
    }
    let home = sample(review, item: review.confirmed.first)
    let paused = MemoryPageDream(enabled: .constant(true), hour: .constant(17), lastRun: dream.lastRun, keepHistory: false)
    let disabled = MemoryPageDream(enabled: .constant(false), hour: .constant(17), keepHistory: false)
    section("自动整理弹层和保存反馈，独立核对记录开关及暗色和小窗") {
        let panel = CGSize(width: 330, height: 265)
        for (name, state, dark) in [("paused", paused, false), ("paused", paused, true),
                                    ("disabled", disabled, false), ("active", dream, false)] {
            let url = dir.appendingPathComponent("memory-schedule-\(name)-\(dark ? "dark" : "light").png")
            check(render(MemorySchedule(dream: state) { _, _ in }, size: panel, dark: dark, to: url), "写出 \(url.lastPathComponent)")
        }
        let feedback = reviewMemoryStore()
        feedback.say(paused.save(enabled: true, hour: 17))
        let saved = MemoryPage(store: feedback, dream: paused, clock: { sampleNow }, calendar: sh, navigator: MemoryPageNavigator())
        for dark in [false, true] {
            let url = dir.appendingPathComponent("memory-saved-paused-\(dark ? "dark" : "light").png")
            check(render(saved, size: normal, dark: dark, to: url), "写出 \(url.lastPathComponent)")
        }
        let small = MemoryPage(store: review, dream: paused, actions: MemoryPageActions(returnToReport: {}),
                               clock: { sampleNow }, calendar: sh, navigator: MemoryPageNavigator())
        let url = dir.appendingPathComponent("memory-paused-narrow-light.png")
        check(render(small, size: narrow, dark: false, to: url), "窄窗保留返回和暂停状态")
    }
    let search = MemoryPageNavigator(), noMatch = MemoryPageNavigator()
    search.query = "博客"
    noMatch.query = "未出现的内容"
    let searchPage = MemoryPage(store: review, dream: dream, clock: { sampleNow }, calendar: sh, navigator: search)
    let noMatchPage = MemoryPage(store: review, dream: dream, clock: { sampleNow }, calendar: sh, navigator: noMatch)
    let fromReport = MemoryPage(store: review, dream: MemoryPageDream(enabled: .constant(false), hour: .constant(4)),
                                actions: MemoryPageActions(returnToReport: {}), clock: { sampleNow }, calendar: sh, navigator: MemoryPageNavigator())
    let scenes: [(String, MemoryPage, CGSize, [Bool])] = [
        ("home", home, normal, [false, true]),
        ("tidy", sample(review, item: review.candidates.last), normal, [false, true]),
        ("digest", sample(review, item: review.confirmed[2]), normal, [false, true]),
        ("long", sample(longer, item: longer.confirmed[5]), normal, [false, true]),
        ("long-narrow", sample(longer, item: longer.confirmed[5]), narrow, [false]),
        ("empty", sample(MemoryStore(live: false), item: nil), normal, [false, true]),
        ("search", searchPage, normal, [false, true]),
        ("search-empty", noMatchPage, normal, [false]),
        ("home-narrow", home, CGSize(width: 714, height: 550), [false, true]),
        ("return-narrow", fromReport, CGSize(width: 714, height: 550), [false]),
        ("return-smallest", fromReport, narrow, [false]),
        ("history", page("提交信息的写法", history: true), tall, [false, true]),
        ("candidate", sample(review, item: review.candidates.first), normal, [false, true]),
        ("candidate-short", sample(review, item: review.candidates.first), narrow, [false]),
        ("candidate-thin", sample(review, item: review.candidates.first), CGSize(width: 580, height: 820), [false]),
        ("known-evidence", page("回复用中文、简短"), tall, [false, true]),
        ("no-evidence-known", page("下载文件夹每周五清一次"), normal, [false, true]),
        ("unknown-source", page("笔记项目"), tall, [false, true]),
        ("edited-thrice", page("提交信息的写法"), tall, [false, true]),
        ("edited-thrice-normal", page("提交信息的写法"), normal, [false]),
        ("only-missing", page("截图命名", onlyMissing: true), normal, [false, true]),
        ("candidate-narrow", page("截图命名"), narrow, [false]),
        ("skill-draft", page(nil, skill: true), normal, [false]),
    ]
    let nav = MemoryPageNavigator()
    nav.target = "commit-style.md"
    let fromDaily = MemoryPage(store: d.store, dream: dream, actions: actions, selection: nil, onlyMissing: true, clock: { now }, calendar: sh, navigator: nav)
    section("从日报点「看这条记忆」过来：记忆页选中那一条（只看没证据的开着、那条有证据时先关掉）") {
        let url = dir.appendingPathComponent("memory-from-daily-light.png")
        check(render(fromDaily, size: tall, dark: false, to: url), "写出 \(url.lastPathComponent)")
        eq(nav.target, nil, "记忆页接住了（清掉）")
    }
    section("离屏渲染（写到 \(dir.path)）") {
        for (name, p, size, modes) in scenes {
            for dark in modes {
                let url = dir.appendingPathComponent("memory-\(name)-\(dark ? "dark" : "light").png")
                check(render(p, size: size, dark: dark, to: url), "写出 \(url.lastPathComponent)")
            }
        }
    }
}

if let path = ProcessInfo.processInfo.environment["TAPKITE_LIBRARY_FIXTURE_DIR"], !path.isEmpty {
    section("导出原生记忆、技能和来源对话") {
        do {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let fm = FileManager.default
            let memory = root.appendingPathComponent("memory")
            let skills = root.appendingPathComponent("skills")
            let history = root.appendingPathComponent("history/conversations")
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try fm.createDirectory(at: memory, withIntermediateDirectories: false)
            try fm.createDirectory(at: skills, withIntermediateDirectories: false)
            try fm.createDirectory(at: history, withIntermediateDirectories: true)
            let sample = reviewMemoryStore()
            var index = "", candidates = ""
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            for item in sample.confirmed + sample.candidates {
                if let file = item.file {
                    index += "- [\(item.title)](\(file)) — \(item.summary)\n"
                    write(file, "---\nname: \(file.dropLast(3))\ntype: \(item.type)\n---\n\n\(item.text)\n", in: memory)
                } else {
                    candidates += "- \(item.title)：\(item.summary)\n"
                }
                for (file, data) in item.evidenceTexts {
                    write("cases/" + (item.isCandidate ? item.title + ".md" : file), data + "\n", in: memory)
                }
                if let source = sample.sources[item.keys[0]]?.first, let id = source.origin?.conversation {
                    var record = ConversationRecord(id: id, started: source.at, updated: source.at, agent: "Codex", app: "TapKite")
                    record.turns = [ConversationTurn(role: .user, text: item.evidenceTexts.values.first ?? item.title, date: source.at),
                                    ConversationTurn(role: .assistant, text: item.summary, date: source.at)]
                    try encoder.encode(record).write(to: history.appendingPathComponent("\(id.uuidString).json"), options: .withoutOverwriting)
                }
            }
            write("MEMORY.md", index, in: memory)
            write("LEARNING.md", candidates, in: memory)
            write("_drafts/tidy-downloads/SKILL.md", """
                ---
                name: tidy-downloads
                description: 按类型列出下载文件夹的内容
                ---

                按类型汇总下载文件夹中现有文件的数量。
                """, in: skills)
            MemoryLedger.write(sample.sources.values.flatMap { $0 }, memory)
            let loaded = MemoryStore.load(dir: memory, skillsDir: skills, draftsDir: skills.appendingPathComponent("_drafts"))
            eq(loaded.confirmed.count, 5, "已确认记忆")
            eq(loaded.candidates.count, 2, "待确认记忆")
            eq(loaded.skills.first?.name, "tidy-downloads", "技能草稿")
            eq((loaded.confirmed + loaded.candidates).filter(\.evidence.has).count, 5, "可读取证据")
            let records = History(dir: root.appendingPathComponent("history"))
            let ids = loaded.sources.values.compactMap { $0.first?.origin?.conversation }
            eq(ids.filter { records.conversation($0) != nil }.count, 4, "来源对话可打开")
        } catch { check(false, "导出失败 \(error)") }
    }
}

try? FileManager.default.removeItem(at: tmpBase)
print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
