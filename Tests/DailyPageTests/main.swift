// DailyPageTests — 事项、日报和周报，从日报 / 周报的元信息、文档、事项和那份整理的对话记录算出要显示什么（DailyDisplay：三组的分组排序和折叠、
// 左栏的先后（在跟的事项 → 日报 → 周报）和打开时默认选中什么、每行的摘要和「要你动手 N 件」、最新一份没打开过的标记、14 天小图、顶部统计、
// 最上面的关键几行、文档分段和能点的文件、文档里的对话入口（记录在 / 不在）和点了归谁办、卡片分块、今天做了什么（按组、每件两行、点开四样和接着聊、
// 默认露最要紧的几件）、以前的日报的事项一件一行、运行明细、记录不在了的降级、driver 在与不在时各按钮能不能用、没接时写什么、
// 状态条几种样子（含从这一页点了「接着办」的那份）、事项的四段、
// 时间线排序和「核实」的标注、去哪看的链接、出现在哪几份里、空状态），事项改状态的写入口（MatterStore.setStatus：四段的新格式、
// 只有「背景」的旧格式都对）；一份记录在这一页里的卡片（DailyRecordModel）：凭记录取卡、点 tapkite:// 按钮写回记录、「看这件」在页里跳、
// 交回 Agent 的按钮和接着问交给假的 driver（照 RecordDriver 的做法：交出去的那一下记录就变了、开着的卡上发当场报在跑、
// 按记录重开的先报一下没在跑再跑起来、等太久不再挂着、跑完了只是在等你拍板时照样重画）、「接着办」（tapkite://resume/：照记录核对、
// 拼好那句话发给原来那份对话，接了 / 没接 / 不是那种 / 记录不在 / 正在办）、driver 为 nil、记录被删。
// 「防再次对不上」：用 DreamReportText 真的渲染日报和周报、DreamReportCards / DreamWeekly / MemoryDream.undoCard 真的出卡，
// 断言页面认得出每一段、每一件、关键几行、每一组卡片（那边改了格式，这一节先失败）；带「其它项目的进展」的日报和周报也一样。
// 其它项目的进展：页面这一节按元信息画（DailyProjectsDisplay）、设置（默认开、第一次发现都勾上、之后新出现的标「新」不自动勾，DailyAgentsModel 用假的发现）。
// DAILY_PAGE_EXPORT_SAMPLE_DIR 可将全部自造的存档、事项和对话导出到新的空目录，供完整窗口测试。
// DAILY_PAGE_INTERACTION_DIR 记录按钮、焦点、语音草稿、跳转和返回的运行时图片与时间戳。加 DAILY_PAGE_INTERACTION_DARK=1 测深色。
// 设置 DAILY_PAGE_SNAPSHOT_DIR=目录 时再把这一页按几种假数据离屏画成 PNG（空状态、日报第一屏、整页、今天做了什么点开一件、以前的日报事项卡点开、
// 点了「不用了」之后、要你接着办的几张卡里一张点了「不用了」（取消了的样子）一张点了「接着办」（在办的样子）、点了「接着办」之后、正在交给 Agent、正在办、在等你、记录不在了、周报、十来条进度的事项、四段、没交出去的那张卡、窄窗口，
// 其它项目的进展那一节、设置 · 其它项目的进展（开着 / 关着），
// 主要几种浅色深色各一份）。
// ⚠️ 日报、事项、对话记录都建在临时目录 / 内存里（AgentMemory.root 指过去），不碰 ~/tapkite 和真的对话记录；不开 Agent 会话、不调模型、
//   普通截图用未入窗的 NSHostingView。另可设 DAILY_PAGE_INTERACTION_DIR，用透明非激活离屏 NSPanel 做本进程交互检查。
//   mkdir -p build && swiftc -Onone -swift-version 5 -target arm64-apple-macos14.0 -framework Cocoa -framework SwiftUI -framework WebKit -framework MapKit \
//     Sources/Core.swift Sources/ACPClient.swift Sources/AgentRouter.swift Sources/AIAgentSelector.swift Sources/AICardModel.swift \
//     Sources/AIViewSpec.swift Sources/AIViewCard.swift Sources/AIViewFlow.swift Sources/AIViewFlowView.swift Sources/AICanvasSandbox.swift \
//     Sources/AICardViews.swift Sources/AICardProtocol.swift Sources/AgentMemory.swift Sources/MemoryEvidence.swift Sources/History.swift \
//     Sources/Matters.swift Sources/DreamGuard.swift Sources/DreamReport.swift Sources/MemoryDream.swift Sources/AgentSessions.swift Sources/DreamProjects.swift \
//     Sources/RecordConversations.swift Sources/DesignSystem.swift Sources/MarkdownText.swift Sources/Daily*.swift \
//     Tests/DailyPageTests/main.swift -o build/daily-page-tests \
//     && DAILY_PAGE_SNAPSHOT_DIR=/tmp/tapkite-daily-story/page ./build/daily-page-tests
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

/// 跑一会儿主线程（等 asyncAfter）
func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

// MARK: - 工具

/// 固定时区，结果不随跑测试的机器变
let sh: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return c
}()
// 文档、日报里的日期按 Calendar.current 算：时区也定死
NSTimeZone.default = sh.timeZone

func date(_ s: String) -> Date {
    let f = DateFormatter()
    f.calendar = sh; f.timeZone = sh.timeZone; f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = s.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
    return f.date(from: s)!
}

let now = date("2026-12-08 09:30")
let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-daily-page-\(UUID().uuidString.prefix(8))", isDirectory: true)
try? FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
AgentMemory.root = tmpRoot
MatterStore.shared = MatterStore(dir: tmpRoot.appendingPathComponent("matters"))
ReportStore.shared = ReportStore(root: tmpRoot)

/// 前 8 位各不相同（日报卡片的 id 取对话 id 的前 8 位）
func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "%08x-0000-4000-8000-%012d", n * 7919, n))! }

/// 假的 driver：记下发了什么，按设好的回答接 / 不接；每份记录现在的情况由测试设。
/// onSend：send 里面要做的事（真的 driver 交出去的那一下：隐藏消息写进记录、开着的卡当场报在跑）
final class FakeDriver: RecordConversationDriving {
    var sends: [(send: RecordSend, record: UUID, origin: RecordSendOrigin?)] = []
    var result: RecordSendResult = .accepted
    var activities: [UUID: RecordActivity] = [:]
    var reveals: [UUID] = []
    var onSend: ((RecordSend, UUID) -> Void)?
    var delayedDrafts = false
    func send(_ send: RecordSend, to record: UUID, from origin: RecordSendOrigin?) -> RecordSendResult {
        sends.append((send, record, origin))
        if case .accepted = result { onSend?(send, record) }
        if case .draft(let request) = send, result == .accepted, !delayedDrafts {
            return request.deliver(to: record) { _ in true }
        }
        return result
    }
    func activity(of record: UUID) -> RecordActivity? { activities[record] }
    func reveal(_ record: UUID) { reveals.append(record) }
    /// 照约定发通知
    func changed(_ record: UUID, _ a: RecordActivity?) {
        activities[record] = a
        NotificationCenter.default.post(name: RecordConversations.activityChanged, object: nil, userInfo: [RecordConversations.recordKey: record])
    }
}

/// 假的 tapkite:// 入口：「不用了」→ 不再提醒（能撤销），别的报去了别处
final class FakeLinks {
    var asked: [String] = []
    func perform(_ link: String, _ done: @escaping AICardLinks.Done) {
        asked.append(link)
        if let id = AICardProtocol.dismissID(fromLink: link) { done(.done(line: "不再提醒", settles: true, undo: AICardProtocol.undismissLink(id))) }
        else if AICardProtocol.undismissID(fromLink: link) != nil { done(.done(line: "会再提醒", settles: false, undo: nil)) }
        else { done(.navigated) }
    }
}

// MARK: - 假数据：事项（四段的新格式照 MatterFile.render 写；留一件只有「背景」的旧格式）

let history = History(dir: nil)
let reports = ReportStore(root: tmpRoot)
// 博客那件的相关对话：一份记录还在（能打开），一份不在了
let blogTalk: UUID = {
    let id = history.startConversation(agent: "Claude Code", app: "访达", scene: nil, fieldText: nil, question: "主题就用第二套，配色你给我几个选")!
    history.appendTurn(id, ConversationTurn(role: .assistant, text: "做了三套配色的预览图，你挑一套。"))
    return id
}()

let matterDir = tmpRoot.appendingPathComponent("matters", isDirectory: true)
let matters = MatterStore(dir: matterDir)

/// 一份对话记录：几句话（助手那句可以带卡片、可以是出错 / 停掉的）、卡片状态
func talk(_ app: String, _ turns: [(ConversationTurn.Role, String, [String], String?)], states: [String: AICardStateRecord]? = nil) -> UUID {
    let id = history.startConversation(agent: "Claude Code", app: app, scene: nil, fieldText: nil, question: turns[0].1)!
    for t in turns.dropFirst() {
        let raw = t.2.isEmpty ? nil : ([t.1] + t.2.map { "```tapkite\n" + $0 + "\n```" }).joined(separator: "\n\n")
        history.appendTurn(id, ConversationTurn(role: t.0, text: t.1, error: t.3, raw: raw))
    }
    if let states { history.setCardStates(id, states) }
    return id
}
func cardState(_ edit: (AICardState) -> Void) -> AICardStateRecord { let s = AICardState(); edit(s); return AICardStateRecord(s) }

let colorsCard = """
{"id":"colors","type":"choice","title":"挑一套配色","options":[{"title":"灰白","actions":[{"title":"用这套","do":"agent","style":"primary","say":"用灰白这套"}]},{"title":"米色","actions":[{"title":"用这套","do":"agent","style":"primary","say":"用米色这套"}]}]}
"""
let cleanCard = """
{"id":"clean","type":"confirm","title":"挪走这 23 个安装包？","kv":{"大小":"6.1 GB"},"actions":[{"title":"挪进废纸篓","do":"agent","style":"primary","say":"把清单里的安装包挪进废纸篓"},{"title":"先不","do":"local","style":"tertiary"}]}
"""
let backupCard = """
{"id":"backup","type":"confirm","title":"开始备份？","kv":{"照片":"312 张"},"actions":[{"title":"开始拷","do":"agent","style":"primary","say":"把照片拷到移动硬盘"},{"title":"不用了","do":"local","style":"tertiary"}]}
"""
// 去拍板：选项卡、确认卡还没按；接着办：交回没成功、做到一半断了；接着聊：说过回头再说、助手最后在问
let convBlog = talk("访达", [(.user, "主题就用第二套，配色你给我几个选", [], nil), (.assistant, "做了三套配色的预览图，你挑一套。", [colorsCard], nil)])
let convDownloads = talk("访达", [(.user, "超过一个月的安装包都删了吧", [], nil), (.assistant, "列出了 23 个，共 6.1 GB，你看一眼再挪。", [cleanCard], nil)])
let convHike = talk("信息", [(.user, "周六去爬山，找两条三四个小时的路线", [], nil), (.assistant, "找了两条，路程和交通都比较了。", [], nil),
                            (.user, "回头等朋友回了再定", [], nil), (.assistant, "好。", [], nil)])
let convPhotos = talk("照片", [(.user, "把这周末拍的照片备份一下", [], nil), (.assistant, "整理好了 312 张，确认一下我就拷。", [backupCard], nil)],
                      states: ["0/backup": cardState { $0.failed = "移动硬盘没接上"; $0.failedKey = "a0" }])
let convCoffee = talk("Safari", [(.user, "手冲用的豆子磨多粗合适", [], nil), (.assistant, "", [], "已停止")])
let convBalcony = talk("备忘录", [(.user, "阳台那盆绿萝该换盆了，提醒我买土", [], nil), (.assistant, "要买营养土和大一号的盆。周末提醒你？", [], nil)])
let convTranslate = talk("系统设置", [(.user, "翻译一下这段报错：The operation couldn't be completed", [], nil), (.assistant, "意思是「操作没能完成」，多半是权限不够。", [], nil)])
let convReading = uuid(8)
/// 今天做了什么里一份记录已经不在了的对话
let convPdfGone = uuid(98)

func progress(_ rows: [String]) -> [MatterProgress] {
    rows.map { MatterProgress(date: String($0.prefix(10)), text: String($0.dropFirst(11))) }
}

/// 四段的新格式（MatterFile.render 写，和 TapKite 自己写事项文件时一样）
func newMatter(_ id: String, _ title: String, summary: String, status: MatterStatus, stage: String = "", next: String = "", waitingOn: String? = nil,
               updated: String, done: String? = nil, story: [String], sources: [String] = [], conversations: [UUID] = [], progress rows: [String]) -> String {
    var m = Matter(id: id, title: title, summary: summary, status: status, stage: stage, next: next, waitingOn: waitingOn, updated: updated, doneOn: done)
    for (label, text) in zip(MatterStory.labels, story) { m.setStory(label, text) }
    m.sources = sources
    m.conversations = conversations
    m.progress = progress(rows)
    return MatterFile.render(m)
}

/// 以前的格式：讲法只有「背景」一段
func legacyMatter(_ front: [(String, String)], background: String, progress: [String]) -> String {
    var s = "---\n" + front.map { "\($0.0): \($0.1)" }.joined(separator: "\n") + "\n---\n\n"
    s += "## 背景\n\(background)\n\n## 去哪看最新情况\n\n## 相关对话\n\n## 进度\n" + progress.map { "- " + $0 }.joined(separator: "\n") + "\n"
    return s
}

let blogStory = ["原来的主题首页图片多、字小，手机上要 5 秒才打开，读者说看不清。",
                 "首页一屏看完，手机上两秒内打开，换完不丢旧文章的链接。",
                 "列了五套简洁主题，试装两套选了第二套；改导航栏和页脚，再挑配色、改首页模板。",
                 "首页加载从 5 秒降到 1.8 秒；配色还没选，首页模板没改，还没发布。"]

func writeMatters() {
    try? FileManager.default.createDirectory(at: matterDir, withIntermediateDirectories: true)
    let files: [String: String] = [
        "blog-theme": newMatter("blog-theme", "给博客换主题", summary: "原来的主题太花、手机上打开慢，换一套简洁的", status: .active,
                                stage: "主题定了第二套，在挑配色", next: "选一套配色，改首页模板", updated: "2026-12-07", story: blogStory,
                                sources: ["~/Projects/blog（git log 看最近的提交）", "https://example.com/blog/admin（博客后台的访问统计）"],
                                conversations: [blogTalk, uuid(99)],
                                progress: ["2026-11-20 你说想把博客换成简洁一点的主题",
                                           "2026-11-21 列了五套候选主题，你挑了两套",
                                           "2026-11-23 核实（09:10 看 ~/Projects/blog 的 git log）：还停在旧主题，没有新的提交",
                                           "2026-11-25 试装了第一套，手机上字太小",
                                           "2026-11-26 换第二套试，首页加载从 5 秒降到 1.8 秒",
                                           "2026-11-28 核实（08:40 看 博客后台的访问统计）：上周跳出率 71%",
                                           "2026-12-01 你说就用第二套",
                                           "2026-12-02 改了导航栏和页脚",
                                           "2026-12-03 把旧主题的自定义样式整理出来，挪了 4 处",
                                           "2026-12-04 核实（14:20 看 ~/Projects/blog 的 git log）：12/2 提交了导航栏和页脚的改动，还没推上去",
                                           "2026-12-06 做了三套配色的预览图",
                                           "2026-12-07 你说配色要再想想，先放着"]),
        "weekend-hike": newMatter("weekend-hike", "约朋友周末去爬山", summary: "周六和两个朋友去爬山，找一条三四个小时的路线", status: .waiting,
                                  stage: "找了两条路线", next: "定一条路线、发集合时间", waitingOn: "朋友回消息", updated: "2026-12-05",
                                  story: ["约了好几次都没定下来，这次说好周六去。", "周六定一条三四个小时的路线，大家都到。",
                                          "先找两条路线比较路程和交通，朋友回了再定、发集合时间。", "找了两条路线；还没定，在等朋友回消息。"],
                                  conversations: [convHike],
                                  progress: ["2026-12-04 你说周六去爬山，要三四个小时的路线", "2026-12-05 找了两条路线，比较了路程和交通，在等朋友回消息"]),
        "downloads": newMatter("downloads", "整理下载文件夹", summary: "下载文件夹堆了几个月的安装包，清一清", status: .active,
                               stage: "列出了 23 个旧安装包", next: "你确认清单后挪进废纸篓", updated: "2026-12-07",
                               story: ["下载文件夹 40 多 GB，大部分是装完就没用的安装包。", "超过一个月的安装包都清掉，腾出空间。",
                                       "先列清单给你看，确认后挪进废纸篓（不直接删）。", "列出了 23 个安装包，共 6.1 GB；还没挪。"],
                               sources: ["~/Downloads"], conversations: [convDownloads],
                               progress: ["2026-12-07 列出了超过一个月的 23 个安装包，共 6.1 GB"]),
        // 旧格式：只有「背景」——照样读成「遇到的问题」
        "photo-backup": legacyMatter([("title", "备份周末的照片"), ("summary", "周末拍的照片拷到移动硬盘"), ("status", "paused"),
                                      ("stage", "整理好了 312 张"), ("next", "接上硬盘接着拷"), ("updated", "2026-11-30")],
                                     background: "周末在山里拍了三百多张，手机快满了。", progress: ["2026-11-30 整理好了 312 张照片，硬盘没接上"]),
        // 四段都空着：退回那句摘要
        "reading-list": newMatter("reading-list", "整理读书清单", summary: "把今年想读的书列成一张表", status: .done, updated: "2026-12-07",
                                  done: "2026-12-07", story: ["", "", "", ""], conversations: [convReading],
                                  progress: ["2026-12-07 清单整理好了，一共 18 本"]),
    ]
    for (id, text) in files { try? text.write(to: matters.url(id), atomically: true, encoding: .utf8) }
    matters.writeIndex()
}
writeMatters()

// MARK: - 假数据：日报、周报、对话记录（新格式：关键的话、四段、今天的关键变化、这一轮整理、运行明细）

func todo(_ k: String, _ conv: UUID, _ title: String, matter: String? = nil, matterTitle: String? = nil, point: String = "", wanted: String,
          progress: String, stopped: String, resume: String, reviewed: Bool = true, since: String? = nil, hint: String? = nil, blocked: Bool = false,
          action: DreamNextAction = .chat) -> DreamTodo {
    DreamTodo(key: k, conversation: conv, title: title, matter: matter, matterTitle: matterTitle, point: point, wanted: wanted, progress: progress,
              stopped: stopped, resume: resume, reviewed: reviewed, since: since, started: date("2026-12-06 21:30"), hint: hint, blocked: blocked,
              action: action, ref: DreamConvRef(id: conv, started: date("2026-12-06 21:30"), opening: String(title.prefix(12)), exists: history.conversation(conv) != nil))
}

/// 今天做了什么的一件
func work(_ title: String, matter: String? = nil, matterTitle: String? = nil, why: String, did: String, choice: String? = nil, result: String? = nil,
          conv: UUID, at: String, opening: String, todo: Int? = nil, weight: Int, top: Bool = false) -> DreamWork {
    DreamWork(title: title, matter: matter, matterTitle: matterTitle, why: why, did: did, choice: choice, result: result,
              conversations: [DreamConvRef(id: conv, started: date(at), opening: opening, exists: history.conversation(conv) != nil)],
              todo: todo, weight: weight, top: top)
}

/// 一次对话的入口（记忆的改动依据的那次）
func ref(_ conv: UUID, at: String, _ opening: String, exists: Bool? = nil) -> DreamConvRef {
    DreamConvRef(id: conv, started: date(at), opening: opening, exists: exists ?? (history.conversation(conv) != nil))
}

/// 运行明细里会有的内部说法：不能出现在页面上给用户看的地方（只在默认收起的「运行明细」里）
let internalNote = "C4「把周末的照片拷到移动硬盘」：助手这次没交回判断，按对话记录列的"

/// 12/8 那份：要你接着办 6 件（卡上摊 4 件、一件交给助手没办成）、两件事项有进展（四段）、办完两件、一件在跟、一条记忆、一个技能草稿
func report1208() -> DailyReport {
    var r = DailyReport(name: "2026-12-08", date: date("2026-12-08 04:12"), headline: "「给博客换主题」配色出了三套，就差你选一套")
    r.todo = [
        todo("C1", convBlog, "给博客挑一套配色", matter: "blog-theme", matterTitle: "给博客换主题", point: "三套配色等你挑一套，挑了就能改首页模板",
             wanted: "12-06 21:30 你说：「主题就用第二套，配色你给我几个选」", progress: "做了三套配色的预览图，你还没选", stopped: "等你挑配色",
             resume: "回到那份对话，把选中的配色用到博客上", since: "12/6 起提过，之后没有新进展", action: .decide),
        todo("C2", convDownloads, "把下载文件夹里的旧安装包清掉", matter: "downloads", matterTitle: "整理下载文件夹", point: "23 个安装包、6.1 GB，看一眼清单就能挪走",
             wanted: "12-07 10:05 你说：「超过一个月的安装包都删了吧」", progress: "列出了 23 个安装包，共 6.1 GB，还没删",
             stopped: "删之前要你看一眼清单", resume: "你确认清单后挪进废纸篓", action: .decide),
        todo("C3", convPhotos, "把周末的照片拷到移动硬盘", matter: "photo-backup", matterTitle: "备份周末的照片", point: "点了「开始拷」没办成：移动硬盘没接上",
             wanted: "12-07 22:15 你说：「把这周末拍的照片备份一下」", progress: "整理好了 312 张照片",
             stopped: "你在卡片「开始备份？」上点了「开始拷」，没办成：移动硬盘没接上", resume: "接上硬盘后接着拷", reviewed: false, blocked: true,
             action: .resume),
        todo("C4", convHike, "定周末爬山的路线", matter: "weekend-hike", matterTitle: "约朋友周末去爬山", point: "两条路线等朋友回了再定",
             wanted: "12-05 19:40 你说：「周六去爬山，找两条三四个小时的路线」", progress: "找了两条路线，比较了路程和交通",
             stopped: "你说等朋友回了再定", resume: "朋友回了以后定一条，把集合时间发给大家"),
        todo("C5", convCoffee, "查手冲咖啡该用多粗的研磨度", point: "两家的建议查到了，还没整理", wanted: "12-06 08:20 你说：「手冲用的豆子磨多粗合适」",
             progress: "查了两家的建议，还没整理", stopped: "你出门了，对话停在一半", resume: "把两家的建议整理成一张表",
             hint: "可能已经在别处查到了；不用了就点「不用了」", action: .resume),
        todo("C6", convBalcony, "给阳台的花换盆", point: "要买的东西列好了，等你周末有空", wanted: "12-05 18:00 你说：「阳台那盆绿萝该换盆了，提醒我买土」",
             progress: "列了要买的东西", stopped: "等你周末有空", resume: "周末前提醒你买营养土和大一号的盆", reviewed: false),
    ]
    r.today = [
        DreamMatterToday(id: "blog-theme", title: "给博客换主题", summary: "原来的主题太花、手机上打开慢，换一套简洁的", status: .active,
                         change: "三套配色的预览图做好了，你说要再想想", problem: blogStory[0], goal: blogStory[1], approach: blogStory[2], outcome: blogStory[3],
                         changed: [MatterStory.outcome], outcomeBefore: "首页加载从 5 秒降到 1.8 秒；配色还没做",
                         entries: progress(["2026-12-06 做了三套配色的预览图", "2026-12-07 你说配色要再想想，先放着"]),
                         stage: "主题定了第二套，在挑配色", next: "选一套配色，改首页模板", todos: [1]),
        DreamMatterToday(id: "downloads", title: "整理下载文件夹", summary: "下载文件夹堆了几个月的安装包，清一清", status: .active,
                         change: "列出了 23 个旧安装包，共 6.1 GB，等你看清单",
                         problem: "下载文件夹 40 多 GB，大部分是装完就没用的安装包。", goal: "超过一个月的安装包都清掉，腾出空间。",
                         approach: "先列清单给你看，确认后挪进废纸篓（不直接删）。", outcome: "列出了 23 个安装包，共 6.1 GB；还没挪。",
                         changed: MatterStory.labels, entries: progress(["2026-12-07 列出了超过一个月的 23 个安装包，共 6.1 GB"]),
                         stage: "列出了 23 个旧安装包", next: "你确认清单后挪进废纸篓", created: true, todos: [2]),
    ]
    // 今天做了什么：三件和要你接着办的有关、一件办完的、一件只问了问、一件记录已经不在了（按 TapKite 的规矩分组：有要你接着办的在前、其它最后）
    let items = [
        work("做三套配色的预览图", matter: "blog-theme", matterTitle: "给博客换主题", why: "主题定了第二套，原来的配色太花",
             did: "做了灰白、米色、深蓝三套配色的预览图", choice: "先出预览图让你挑，不直接改线上的样式", result: "三套预览放在对话里，等你挑一套",
             conv: convBlog, at: "2026-12-07 20:40", opening: "主题就用第二套，配色你给…", todo: 1, weight: 7, top: true),
        work("列出该清的旧安装包", matter: "downloads", matterTitle: "整理下载文件夹", why: "下载文件夹 40 多 GB，大部分是装完就没用的安装包",
             did: "列出超过一个月的 23 个安装包，共 6.1 GB", choice: "只列清单、不直接删：删之前你看一眼", result: "确认后能腾出 6.1 GB",
             conv: convDownloads, at: "2026-12-07 10:05", opening: "超过一个月的安装包都删了吧", todo: 2, weight: 7, top: true),
        work("备份周末的照片", matter: "photo-backup", matterTitle: "备份周末的照片", why: "周末拍了 312 张，手机快满了", did: "整理好了 312 张，你点了「开始拷」",
             result: "没拷成：移动硬盘没接上", conv: convPhotos, at: "2026-12-07 22:15", opening: "把这周末拍的照片备份一下", todo: 3, weight: 6, top: true),
        work("翻译设置页的报错", why: "设置页弹了一段英文报错看不懂", did: "翻成了「操作没能完成」，说了多半是权限不够", result: "知道去「隐私与安全性」里打开权限就行",
             conv: convTranslate, at: "2026-12-07 15:10", opening: "翻译一下这段报错：The ope…", weight: 3),
        work("查手冲咖啡的研磨度", why: "07:20 你说：「手冲用的豆子磨多粗合适」", did: "查了两家的建议，还没整理就停了", conv: convCoffee, at: "2026-12-07 07:20",
             opening: "手冲用的豆子磨多粗合适", todo: 5, weight: 4),
        work("把这份 PDF 转成文字", why: "14:00 你说：「把这份 PDF 转成文字」", did: "助手最后说：「转好了，存在 ~/tapkite/work/notes.txt。」", conv: convPdfGone,
             at: "2026-12-07 14:00", opening: "把这份 PDF 转成文字", weight: 0),
    ]
    r.groups = MemoryDream.workGroups(items, today: r.today)
    r.done = [DreamDone(kind: .matter, title: "整理读书清单", matter: "reading-list", evidence: "12/7 的对话里你说清单整理好了，文件也在"),
              DreamDone(kind: .item, title: "翻译设置页的报错", evidence: "12-06 15:10 开始的那份对话里翻完了", ref: convTranslate)]
    r.tracking = [DreamTracking(id: "weekend-hike", title: "约朋友周末去爬山", status: .waiting, last: "2026-12-05", waitingOn: "朋友回消息",
                                next: "定一条路线", outcome: "找了两条路线；还没定，在等朋友回消息。")]
    // 记忆的改动：每条讲清改了什么、为什么、来自哪次对话（一条依据的记录还在、一条记录不在了、一条候选没说原因）
    r.memory = [DreamMemoryLine(file: "reply-style.md", change: "更新", what: "回复先说结论，三五句话说完", why: "12/7 你说「翻译太长了，三五句就够」",
                                title: "回复先说结论，三五句说完", conversations: [ref(convTranslate, at: "2026-12-07 15:10", "翻译一下这段报错：The ope…")],
                                evidence: "cases/2026-12-08-reply-style.md"),
                DreamMemoryLine(file: "prefs-download.md", change: "新记", what: "整理下载文件夹时截图单独放一个文件夹", why: "你说「截图也单独放一个文件夹」",
                                title: "下载文件夹按类型分", conversations: [ref(convPdfGone, at: "2026-12-06 21:30", "把下载文件夹按类型整理一下", exists: false)]),
                DreamMemoryLine(file: "tidy-desk", change: "进了候选", what: "周五下班前提醒整理桌面", why: "", title: "tidy-desk", candidate: true)]
    r.skills = [DreamSkill(name: "tidy-downloads", title: "存成技能：整理下载文件夹", body: "这周第 3 次整理下载文件夹了。采用以后说「整理下载」就照这几步做。",
                           trigger: "说「整理下载」「清一下下载文件夹」", scripts: "没有")]
    r.stats = DreamStats(digests: 6, memories: 1, mattersCreated: 1, mattersUpdated: 1, checks: 1, todo: 6, todoOnCards: 4, done: 2, touched: 2, tracking: 1)
    r.brief = ["读了 6 份新对话；去看了 1 件事项现在的样子", "记忆新增 1 条，事项新建 1 件、更新 1 件"]
    r.notes = ["读了 6 份新对话", "核实了 1 件（查看了 1 处）", internalNote, "C6「给阳台的花换盆」：助手这次没交回判断，照 12/7 写的", "没有对外做任何动作"]
    return r
}

/// 元信息：照后台整理落盘时那样（版本 3：关键的话、这一轮整理那几行、每件事项今天的关键变化、今天做了什么每件的四样和对话、
/// 要你接着办的进度 / 下一步 / 按钮）；没有 groups 的（以前的日报）不写 work，页面照以前的事项一件一行画
func meta(_ r: DailyReport, record: UUID?) -> ReportMeta {
    var m = ReportMeta(kind: .daily, name: r.name, date: r.date, conversation: record, session: nil, headline: r.headline,
                       summary: "要你接着办 \(r.todo.count) 件 · 今天做了 \(r.work.count) 件 · 办完 \(r.done.count) 件", stats: r.stats, notes: r.notes,
                       todo: r.todo.map { ReportTodoLine(title: $0.title, conversation: $0.conversation, matter: $0.matter, stopped: $0.stopped, point: $0.point,
                                                         progress: $0.progress, next: $0.resume, action: $0.action) },
                       done: r.done, touched: r.today.map(\.id))
    m.brief = r.brief
    m.matters = r.today.map { ReportMatterLine(id: $0.id, title: $0.title, change: $0.change, outcomeBefore: $0.outcomeBefore, outcome: $0.outcome, changed: $0.changed) }
    if !r.groups.isEmpty { m.work = r.work } else { m.version = 2 }
    m.projects = r.projects.isEmpty ? nil : r.projects
    return m
}

/// 那一轮对话记录里的回答：和后台整理落盘时一样（正文是开头那几行关键 + 文档在哪，后面是卡片，最后是整轮撤销）
func dreamAnswer(_ r: DailyReport, extraCards: [[String: Any]] = []) -> String {
    var cards = DreamReportCards.daily(r)
    if let i = cards.firstIndex(where: { ($0["id"] as? String) == DreamCardID.report }) { cards.insert(contentsOf: extraCards, at: i + 1) }
    var raw = MemoryDream.prose(r) + "\n\n" + cards.map(DreamReportCards.block).joined(separator: "\n\n")
    if let undo = MemoryDream.undoCard(base: "9f8e7d6", head: "a1b2c3d", files: r.memory.count, newDrafts: r.skills.map(\.name), counted: true) {
        raw += "\n\n" + undo
    }
    return raw
}

/// 存一份日报：文档 + 元信息；withRecord 时把卡片存成一份整理的对话记录（和后台整理落盘时一样），返回记录 id
@discardableResult
func saveDaily(_ r: DailyReport, withRecord: Bool, extraCards: [[String: Any]] = [], recordID: UUID? = nil) -> UUID? {
    var record: UUID? = recordID
    if withRecord, let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil,
                                                       question: "日报 · \(DreamDates.short(r.date))（\(DreamDates.weekday(r.date))）") {
        history.appendTurn(id, ConversationTurn(role: .assistant, text: r.headline, raw: dreamAnswer(r, extraCards: extraCards)))
        record = id
    }
    reports.save(markdown: DreamReportText.daily(r), meta: meta(r, record: record))
    return record
}

var nextConv = 100
func smallReport(_ name: String, _ at: String, headline: String, todo n: Int, done d: Int, touched: [String] = []) -> DailyReport {
    var r = DailyReport(name: name, date: date(at), headline: headline)
    r.todo = (0..<n).map { i in nextConv += 1; return todo("C\(i + 1)", uuid(nextConv), ["给博客挑一套配色", "定周末爬山的路线", "把下载文件夹里的旧安装包清掉"][i % 3],
                                     point: "等你回话", wanted: "你当时说的", progress: "做了一半", stopped: "等你回话", resume: "接着做") }
    r.done = (0..<d).map { i in DreamDone(kind: .item, title: "顺手办完的第 \(i + 1) 件", evidence: "在另一份对话里办完了") }
    let titles = ["blog-theme": "给博客换主题", "downloads": "整理下载文件夹", "weekend-hike": "约朋友周末去爬山"]
    r.today = touched.map { DreamMatterToday(id: $0, title: titles[$0] ?? $0, summary: "", status: .active, change: headline,
                                             outcome: "有了一点结果", entries: [MatterProgress(date: String(name.prefix(10)), text: headline)], stage: "", next: "") }
    r.stats = DreamStats(digests: 3, todo: n, done: d, touched: touched.count)
    r.brief = ["读了 3 份新对话"]
    r.notes = ["读了 3 份新对话"]
    return r
}

// 12/8（最新，有记录）、12/7（有记录，周报和它同一份）、12/6（记录被删了）、更早的几份
let r1208 = report1208()
let rec1208 = saveDaily(r1208, withRecord: true)!
let weekly: WeeklyReport = {
    var w = WeeklyReport(name: "2026-W49", start: date("2026-11-30"), end: date("2026-12-07"))
    var blog = WeeklyMatter(id: "blog-theme", title: "给博客换主题", summary: "原来的主题太花、手机上打开慢，换一套简洁的", status: .active,
                            entries: progress(["2026-12-01 你说就用第二套", "2026-12-06 做了三套配色的预览图"]), stage: "主题定了第二套，在挑配色",
                            next: "选一套配色", waitingOn: nil, problem: blogStory[0], goal: blogStory[1], approach: blogStory[2], outcome: blogStory[3])
    blog.outcomeFrom = "试装了第一套，手机上字太小"
    blog.days = progress(["2026-12-01 定了用第二套主题", "2026-12-03 导航栏和页脚改好了", "2026-12-06 配色出了三套预览"])
    var hike = WeeklyMatter(id: "weekend-hike", title: "约朋友周末去爬山", summary: "周六去爬山", status: .waiting, entries: progress(["2026-12-05 找了两条路线"]),
                            stage: "找了两条路线", next: "定路线", waitingOn: "朋友回消息", problem: "约了好几次都没定下来，这次说好周六去。",
                            goal: "周六定一条三四个小时的路线，大家都到。", approach: "先找两条路线比较，朋友回了再定。", outcome: "找了两条路线；还没定。")
    hike.newThisWeek = true
    w.matters = [blog, hike]
    w.done = [DreamDone(kind: .item, title: "制作博客配色预览图", evidence: "12/6 的日报记录了三套配色预览")]
    w.stuck = [WeeklyStuck(title: "约朋友周末去爬山", why: "在等：朋友回消息 · 上次进展 12/5", matter: "weekend-hike")]
    w.dailies = [("2026-12-05", "爬山路线找了两条"), ("2026-12-06", "博客配色出了三套预览")]
    return w
}()
var r1207 = smallReport("2026-12-07", "2026-12-07 04:08", headline: "博客的主题定了，下载文件夹列好了清单", todo: 3, done: 1, touched: ["blog-theme", "downloads"])
r1207.weekly = "2026-W49"
let rec1207 = saveDaily(r1207, withRecord: true, extraCards: DreamWeekly.cards(weekly))!
let weeklyMeta = ReportMeta(kind: .weekly, name: "2026-W49", date: date("2026-12-07 04:08"), conversation: rec1207, session: nil,
                            headline: "这一周 2 件事项有进展，办完 1 件，还卡着 1 件", summary: "周报 2026-W49",
                            stats: DreamStats(done: 1, touched: 2, stuck: 1, dailies: 2), notes: [], done: weekly.done)
reports.save(markdown: DreamReportText.weekly(weekly), meta: weeklyMeta)
let goneRecord = uuid(555)
saveDaily(smallReport("2026-12-06", "2026-12-06 04:20", headline: "博客配色出了三套预览", todo: 2, done: 1, touched: ["blog-theme"]), withRecord: false, recordID: goneRecord)
for (n, at, h, t, d) in [("2026-12-05", "2026-12-05 04:15", "爬山路线找了两条", 2, 0), ("2026-12-03", "2026-12-03 04:30", "导航栏和页脚改好了", 1, 2),
                         ("2026-12-02", "2026-12-02 04:05", "博客主题试了第二套", 1, 1), ("2026-12-01", "2026-12-01 04:40", "定了用第二套主题", 2, 0),
                         ("2026-11-30", "2026-11-30 04:11", "照片整理好了，硬盘没接上", 1, 1), ("2026-11-28", "2026-11-28 04:22", "列了五套候选主题", 1, 0)] {
    saveDaily(smallReport(n, at, headline: h, todo: t, done: d), withRecord: false)
}

let dreamOn = DailyPageDream(enabled: true, hour: 4, keepHistory: true, running: false, lastRun: date("2026-12-08 04:12"))
let allReports = reports.list().map(\.meta)
let allMatters = matters.list()

func bareReport() -> DailyReport { DailyReport(name: "2026-12-09", date: now, headline: "都收尾了") }

// MARK: - 0. 防再次对不上

section("防再次对不上：DreamReportText 真的渲染的日报（新格式），页面认得出每一段、每一件、关键几行") {
    let md = DreamReportText.daily(r1208)
    eq(DreamReportText.validate(md), [], "这份文档本身是对的")
    let secs = DailyDisplay.docSections(md, kind: .daily)
    eq(secs.filter { $0.layout == nil }.map(\.title), [], "没有认不出的段")
    eq(secs.compactMap(\.layout), DreamReportLayout.daily.filter { !$0.optional }, "段落和先后都是那边定的那一套（没有其它项目时那一段不出现）")
    for s in secs where s.layout?.counted == true { eq(s.items.count, s.count, "「\(s.title)」写了几件就认出几件") }
    eq(secs.first { $0.layout == DreamReportLayout.todo }?.items.map(\.title), r1208.todo.map(\.title), "要你接着办的：每件的标题")
    eq(secs.first { $0.layout == DreamReportLayout.today }?.items.map(\.title), r1208.work.map(\.title), "今天做了什么：每件的标题（按组排、组名不算一件）")
    eq(DreamReportLayout.groups(secs.first { $0.layout == DreamReportLayout.today }?.body.components(separatedBy: "\n") ?? []).map(\.title), r1208.groups.map(\.title), "组名认得出")
    let keys = DailyDisplay.keyLines(markdown: md, meta: meta(r1208, record: rec1208))
    let typed = DreamReportText.keyLines(r1208)
    eq(keys.count, typed.count, "关键几行：文档写了几行就认出几行")
    eq(keys.map { DreamReportLayout.keyLine($0.label, $0.text) }, typed, "每一行原样认回来（写法在同一处定）")
    // 一件都没有的那种日报（「没有要你接着办的」「都收尾了」）也认得
    var bare = DailyReport(name: "2026-12-09", date: now, headline: "都收尾了")
    bare.brief = ["没有新对话"]
    let bmd = DreamReportText.daily(bare)
    let bsecs = DailyDisplay.docSections(bmd, kind: .daily)
    check(bsecs.allSatisfy { $0.layout != nil } && bsecs.allSatisfy { $0.layout?.counted != true || $0.items.count == ($0.count ?? -1) }, "一件都没有：段都认得、件数都是 0")
    eq(DailyDisplay.keyLines(markdown: bmd, meta: meta(bare, record: nil)), [.init(label: "", text: "都收尾了：没有要你动手的，也没有在跟的事。")], "没有小标题的那一句照样认")
}

section("防再次对不上：周报（新格式）也一样") {
    let md = DreamReportText.weekly(weekly)
    eq(DreamReportText.validate(md, kind: .weekly), [], "这份周报本身是对的")
    let secs = DailyDisplay.docSections(md, kind: .weekly)
    eq(secs.compactMap(\.layout), DreamReportLayout.weekly.filter { !$0.optional }, "段都认得、先后一样（没有其它项目时那一段不出现）")
    for s in secs where s.layout?.counted == true { eq(s.items.count, s.count, "「\(s.title)」写了几件就认出几件") }
    eq(secs.first?.items.map(\.title), weekly.matters.map(\.title), "这一周的事项：每件的标题")
    eq(secs.last?.unit, "份", "这一周的日报论「份」")
    let keys = DailyDisplay.keyLines(markdown: md, meta: weeklyMeta)
    eq(keys.map { DreamReportLayout.keyLine($0.label, $0.text) }, DreamReportText.weeklyKeyLines(weekly), "关键几行原样认回来")
    eq(keys.map(\.label), [DreamReportLayout.Key.week, DreamReportLayout.Key.moved, DreamReportLayout.Key.stuck], "这一周 / 结果变化最大的 / 卡着的")
}

section("防再次对不上：整理出的每一张卡都归得进一组（要你接着办的 / 事项 / 整理改了什么 / 清单），没有落进「认不出」") {
    // 卡片照后台整理落盘时出（日报那组 + 周报那张 + 整轮撤销），从记录里取回来
    let x = DreamCards.extract(history.conversation(rec1207)!)
    let y = DreamCards.extract(history.conversation(rec1208)!)
    let all = x.cards + y.cards
    eq(all.filter { DailyDisplay.tier($0.id) == .unknown || DailyDisplay.tier($0.id) == .other }.map(\.id), [], "没有认不出的、也没有被当成后来接着办出来的")
    eq(Set(y.cards.map { DailyDisplay.tier($0.id) }), [.todo, .work, .review, .lists], "日报那组四块都有（今天做了什么那几张页面不画，按元信息画）")
    eq(y.cards.filter { DailyDisplay.tier($0.id) == .work }.map(\.title), r1208.workOnCards.map(\.title), "今天做了什么：最要紧的几件各一张")
    check(!y.cards.contains { DailyDisplay.tier($0.id) == .matters }, "不再一件事项一张")
    check(all.contains { $0.id == DreamCardID.weekly } && all.contains { $0.id == DreamCardID.undo }, "周报那张、整轮撤销那张都在（id 和那边定的一样）")
    eq(DailyDisplay.tier("dream-something-new"), .unknown, "那边以后加了新卡、这里没跟上：落进「认不出」（放在清单里，不丢），这一节会先报出来")
}

// MARK: - 1. 左栏：分组、排序、每行

section("左栏：日报 / 周报 / 事项三组；日报倒序、先列 7 份更早的折起来；事项在跟的在前、办完的折起来") {
    let g = DailyDisplay.groups(reports: allReports, matters: allMatters, unread: "2026-12-08", dismissed: [], calendar: sh)
    eq(g.dailies.map(\.name), ["2026-12-08", "2026-12-07", "2026-12-06", "2026-12-05", "2026-12-03", "2026-12-02", "2026-12-01"], "日报倒序，先列 7 份")
    eq(g.olderDailies.map(\.name), ["2026-11-30", "2026-11-28"], "更早的两份折起来")
    eq(g.weeklies.map(\.name), ["2026-W49"], "周报")
    eq(g.matters.map(\.id), ["blog-theme", "downloads", "weekend-hike", "photo-backup"], "进行中（最近有进展的在前）→ 等别人 → 搁置")
    eq(g.doneMatters.map(\.id), ["reading-list"], "办完的折在后面")
    eq(g.trackedCount, 3, "在跟的 3 件（搁置的不算）")
    eq(g.dailies.first?.unread, true, "最新一份没打开过：有标记")
    check(g.dailies.dropFirst().allSatisfy { !$0.unread }, "别的没有")
}

section("左栏的先后：在跟的事项 → 日报 → 周报（办完的事项折在事项那组最后）；打开时默认选中：没看过的最新日报，看过了选最要紧的那件在跟的事项") {
    eq(DailyDisplay.listOrder, [.matters, .dailies, .weeklies, .settings], "事项在日报、周报前面；设置（其它项目的进展）在最下面")
    let g = DailyDisplay.groups(reports: allReports, matters: allMatters, unread: "2026-12-08", dismissed: [], calendar: sh)
    let latest = DailyDisplay.latestDaily(allReports)
    eq(DailyDisplay.defaultSelection(g, unread: "2026-12-08", latest: latest), .report(.daily, "2026-12-08"), "最新一份没看过：选它")
    let seen = DailyDisplay.groups(reports: allReports, matters: allMatters, unread: nil, dismissed: [], calendar: sh)
    eq(DailyDisplay.defaultSelection(seen, unread: nil, latest: latest), .matter("blog-theme"),
       "看过了：最新那份里要你接着办的那件在跟的事项（进行中、最近有进展的在前）")
    var noTodo = latest; noTodo?.todo = []
    eq(DailyDisplay.defaultSelection(seen, unread: nil, latest: noTodo), .matter("blog-theme"), "最新那份没有要你接着办的：在跟的第一件")
    var onlyHike = latest; onlyHike?.todo = latest!.todo.filter { $0.matter == "weekend-hike" }
    eq(DailyDisplay.defaultSelection(seen, unread: nil, latest: onlyHike), .matter("weekend-hike"), "要你接着办的属于哪件就选哪件（等别人的也算在跟）")
    let none = DailyDisplay.groups(reports: allReports, matters: [], unread: nil, dismissed: [], calendar: sh)
    eq(DailyDisplay.defaultSelection(none, unread: nil, latest: latest), .report(.daily, "2026-12-08"), "没有在跟的事项：最新的日报")
    let paused = DailyDisplay.groups(reports: [], matters: allMatters.filter { $0.status == .paused || $0.status == .done }, unread: nil, dismissed: [], calendar: sh)
    eq(DailyDisplay.defaultSelection(paused, unread: nil, latest: nil), .matter("photo-backup"), "只有搁置 / 办完的事项：选第一件")
    eq(DailyDisplay.defaultSelection(DailyDisplay.groups(reports: [], matters: [], unread: nil, dismissed: [], calendar: sh), unread: nil, latest: nil), nil, "什么都没有")
}

section("每行三样：日期、一句摘要、「要你动手 N 件」（点过「不用了」的不算）") {
    let m = meta(r1208, record: rec1208)
    let row = DailyDisplay.reportRow(m, unread: false, dismissed: [], calendar: sh)
    eq(row.title, "12月8日 周二", "日期")
    eq(row.subtitle, r1208.headline, "一句摘要")
    eq(row.todo, 6, "要你动手 6 件")
    eq(DailyDisplay.todoBadge(row.todo), "要你动手 6 件", "右边写的")
    eq(DailyDisplay.reportRow(m, unread: false, dismissed: [convBlog, convCoffee], calendar: sh).todo, 4, "点过「不用了」的两件不算")
    eq(DailyDisplay.todoBadge(0), nil, "没有的不写")
    var second = m; second.name = "2026-12-08-2"
    eq(DailyDisplay.reportRow(second, unread: false, dismissed: [], calendar: sh).title, "12月8日 周二 · 第 2 份", "同一天第二份")
    eq(DailyDisplay.reportTitle(weeklyMeta, calendar: sh), "第 49 周 · 11/30 – 12/6", "周报：第几周、覆盖哪几天")
    eq(DailyDisplay.weekName(weeklyMeta, calendar: sh), "第 49 周的周报", "追问与返回用同一周报标题")
    eq(DailyDisplay.compactWeek(DailyDisplay.reportTitle(weeklyMeta, calendar: sh)), "第49周 11/30–12/6", "窄列周报整段日期")
    eq(DailyDisplay.compactWeek("第 52 周 · 12/25 – 12/31"), "第52周 12/25–12/31", "双位周与月日保留日期范围")
    eq(DailyDisplay.reportRow(weeklyMeta, unread: false, dismissed: [], calendar: sh).todo, 0, "周报不写要你动手")
    // 摘要长的不在这里截成半句（一行放不下由界面省略，鼠标停上去是全文）
    var longMeta = m
    longMeta.headline = "最要紧的是「把首页改成卡片样式」：改到一半停在挑配色，\n要你从三套里定一套；另外备份照片那件硬盘满了没拷完，等你腾出地方再接着拷"
    check(longMeta.headline.count > 60, "（构造）超过以前的 60 字")
    let longRow = DailyDisplay.reportRow(longMeta, unread: false, dismissed: [], calendar: sh)
    eq(longRow.subtitle, longMeta.headline.replacingOccurrences(of: "\n", with: " "), "长摘要：压成一行、全文")
    check(!longRow.subtitle.contains("…"), "不加省略号")
}

section("待办只在溢出时显式省略，滚到底收回渐隐") {
    let title = "🧑‍💻给博客设置配色"
    let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]
    func label(_ width: CGFloat?) -> String { DailyTitleButton.label(title, width: width, attributes: attr).string }
    eq(label(nil), title, "宽列不限制标题")
    eq(label(400), title, "内容短时完整保留")
    let narrow = NSAttributedString(string: "🧑‍💻给…", attributes: attr).size().width
    eq(label(narrow), "🧑‍💻给…", "组合字素不拆分、标题末有可见的省略号")
    let offset = DailyScrollOffset()
    let rect = NSRect(x: 0, y: 0, width: 382, height: 360)
    offset.update(visible: rect, document: rect)
    check(!offset.moreBelow, "一屏已读完时不淡化末行")
    offset.update(visible: rect, document: rect.insetBy(dx: 0, dy: -100))
    check(offset.moreBelow, "内容增高后渐隐提示有下文")
    offset.update(visible: rect.offsetBy(dx: 0, dy: 100), document: rect.insetBy(dx: 0, dy: -100))
    check(!offset.moreBelow && offset.scrolled, "滚至末行收回渐隐")
}

section("事项一行：状态 · 上次进展 · 下一步（等别人的写在等谁；办完的写哪天办完）") {
    func row(_ id: String) -> String { DailyDisplay.matterRow(allMatters.first { $0.id == id }!).subtitle }
    eq(row("blog-theme"), "进行中 · 12/7 · 下一步：选一套配色，改首页模板", "进行中")
    eq(row("weekend-hike"), "等别人 · 12/5 · 在等朋友回消息", "等别人")
    eq(row("photo-backup"), "搁置 · 11/30 · 下一步：接上硬盘接着拷", "搁置（旧格式的文件照样读）")
    eq(row("reading-list"), "办完 12/7", "办完的")
    var wordy = allMatters.first { $0.id == "blog-theme" }!
    wordy.next = "选一套配色、改首页模板，再把文章页的字体换成和首页一样的，最后在手机上从头到尾看一遍有没有挤在一起的地方，没问题再发布"
    let wordyRow = DailyDisplay.matterRow(wordy).subtitle
    check(wordyRow.count > 70 && wordyRow.hasSuffix("没问题再发布") && !wordyRow.contains("…"), "下一步写得长：不截成半句（一行放不下由界面省略）")
    eq(DailyDisplay.tone(.waiting), .info, "等别人是蓝的")
}

section("最新一份没打开过：没在这一页看过，而且是整理完还没弹出来的那份") {
    let m = meta(r1208, record: rec1208)
    eq(DailyDisplay.unread(latest: m, pending: rec1208, seen: []), "2026-12-08", "还没弹出来、没看过：有标记")
    eq(DailyDisplay.unread(latest: m, pending: rec1208, seen: ["2026-12-08"]), nil, "这一页看过了：没有")
    eq(DailyDisplay.unread(latest: m, pending: nil, seen: []), nil, "已经弹到右上角过：算看过")
    eq(DailyDisplay.unread(latest: meta(r1208, record: nil), pending: nil, seen: []), "2026-12-08", "没存记录的（没地方弹）：只认这一页")
    eq(DailyDisplay.unread(latest: weeklyMeta, pending: rec1207, seen: []), nil, "周报不标")
    eq(DailyDisplay.latestDaily(allReports)?.name, "2026-12-08", "最新一份日报")
}

// MARK: - 2. 顶部

section("顶部：14 天小图（每天有没有日报、办完几件）、在跟的事项按状态、要你接着办几件") {
    let days = DailyDisplay.strip(allReports, now: now, calendar: sh)
    eq(days.count, 14, "14 格")
    eq(days.last?.day, "2026-12-08", "最后一格是今天")
    eq(days.first?.day, "2026-11-25", "第一格是 13 天前")
    eq(days.filter(\.has).map { DailyDisplay.short($0.day) }, ["11/28", "11/30", "12/1", "12/2", "12/3", "12/5", "12/6", "12/7", "12/8"], "哪几天有日报（周报不算）")
    eq(days.last?.done, 2, "今天办完 2 件")
    eq(days.first { $0.day == "2026-12-03" }?.done, 2, "12/3 办完 2 件")
    eq(days.first { $0.day == "2026-12-04" }?.help, "12/4 · 没有日报", "没日报那天的说明")
    eq(days.last?.help, "12/8 · 有日报 · 办完 2 件", "有日报那天的说明")
    let o = DailyDisplay.overview(reports: allReports, matters: allMatters, dismissed: [convBlog], now: now, calendar: sh)
    eq([o.active, o.waiting, o.paused], [2, 1, 1], "进行中 2、等别人 1、搁置 1（办完的不算）")
    eq(o.todo, 5, "要你接着办：最新一份的 6 件，去掉点过「不用了」的 1 件")
    eq(o.todoFrom, "12/8", "来自哪天的日报")
    eq(o.reportDays, 9, "14 天里 9 天有日报")
    eq(DailyDisplay.dreamStatus(dreamOn, now: now, calendar: sh), "上次整理 今天 04:12", "上次整理的时间")
    var running = dreamOn; running.running = true
    eq(DailyDisplay.dreamStatus(running, now: now, calendar: sh), "正在整理…", "在整理")
    eq(DailyDisplay.dreamStatus(DailyPageDream(enabled: false), now: now, calendar: sh), "后台整理关着", "关着、没整理过")
}

section("空状态：一份日报都没有、也没有事项才整页换掉；说这是什么、什么时候有第一份、怎么手动来一次") {
    check(DailyDisplay.isEmpty(reports: [], matters: []), "都没有：空状态")
    check(!DailyDisplay.isEmpty(reports: [], matters: allMatters), "有事项还没日报：照常显示（左栏日报那组写一句）")
    check(!DailyDisplay.isEmpty(reports: allReports, matters: []), "有日报：照常显示")
    let on = DailyDisplay.emptyLines(dreamOn)
    eq(on.count, 3, "分别说明用途、计划与手动入口")
    check(on[1].contains(ReportScheduleCopy.catchUp) && DailyDisplay.dreamStatus(DailyPageDream(enabled: true), now: now, calendar: sh).contains(ReportScheduleCopy.catchUp), "空状态和首次悬停体现补做条件")
    check(["无对话或任务运行", "记忆和日报", "启动 TapKite", "唤醒 Mac", "至少 90 秒后", "已解锁", "无需等待空闲"].allSatisfy { on[1].contains($0) }, "按时和补做的条件完整")
    let changedPlan = DailyPageDream(enabled: true, hour: 9)
    check(DailyDisplay.emptyLines(changedPlan)[1] == ReportScheduleCopy.timing("每天 9:00 以后")
          && DailyDisplay.dreamStatus(changedPlan, now: now, calendar: sh) == DailyDisplay.emptyLines(changedPlan)[1],
          "日报空状态和悬停取用户的计划时间")
    check(on[0].contains("日报") && on[1].contains("4:00 以后") && on[2].contains("现在整理"), "这是什么 / 什么时候 / 怎么手动来")
    check(DailyDisplay.emptyLines(DailyPageDream(enabled: false))[1].contains("自动整理已关闭"), "整理关着：说去哪打开")
    let paused = DailyPageDream(enabled: true, keepHistory: false)
    check(DailyDisplay.emptyLines(paused)[1].contains(ReportScheduleCopy.paused) &&
          DailyDisplay.emptyLines(paused).contains(ReportScheduleCopy.manual), "暂停仅影响自动整理")
    check(DailyDisplay.dreamStatus(paused, now: now, calendar: sh).contains(ReportScheduleCopy.paused), "悬停不承诺暂停时运行")
    check(!DailyDisplay.emptyLines(DailyPageDream(enabled: false, keepHistory: false)).joined().contains("恢复整理"), "两个开关都关闭时不承诺自动恢复")
}

// MARK: - 3. 右栏 · 日报：关键几行、文档、卡片分块

section("最上面的关键几行：文档开头那几行的原文，小标题照它的说法；以前的日报没有这几行，按元信息凑") {
    let k = DailyDisplay.keyLines(markdown: DreamReportText.daily(r1208), meta: meta(r1208, record: rec1208))
    eq(k.map(\.label), ["要你动手", "今天最大的进展", "卡着的"], "三行，小标题用文档里的说法")
    check(k[0].text.hasPrefix("「给博客挑一套配色」") && k[0].text.contains("还有 3 件"), "要你动手：点名，放不下的说还有几件：\(k[0].text)")
    check(k[1].text.hasPrefix("「翻译设置页的报错」知道去「隐私与安全性」里打开权限就行（今天一共做了 6 件）"), "今天最大的进展：今天做成的那件（不是要你接着办的）说出结果：\(k[1].text)")
    check(k[2].text.contains("「把周末的照片拷到移动硬盘」") && k[2].text.contains("移动硬盘没接上") && k[2].text.contains("「约朋友周末去爬山」在等朋友回消息"),
          "卡着的：交给助手没办成的、在等别人的：\(k[2].text)")
    check(!k.contains { $0.label.contains("*") || $0.text.contains("**") }, "加粗记号不带进页面")
    // 以前的日报：开头是「> 结论」一句，段落叫「今天做了什么」「运行说明」
    let old = "# 日报 · 2026-12-02（周三）\n\n> 博客主题试了第二套\n\n## 要你接着办的（1 件）\n\n### 1. 给博客挑一套配色\n- 为什么停了：等你回话\n\n"
        + "## 今天做了什么（1 件）\n\n### 给博客换主题（进行中）\n- 12/2 试了第二套\n\n## 运行说明\n\n- 读了 3 份新对话\n"
    var oldMeta = meta(smallReport("2026-12-02", "2026-12-02 04:05", headline: "博客主题试了第二套", todo: 1, done: 0), record: nil)
    oldMeta.matters = nil; oldMeta.brief = nil; oldMeta.version = 1
    let ko = DailyDisplay.keyLines(markdown: old, meta: oldMeta)
    eq(ko, [.init(label: "要你动手", text: "给博客挑一套配色"), .init(label: "今天最大的进展", text: "「给博客换主题」有进展")], "旧日报：要你动手的照元信息、有进展的照那一段的小标题")
    eq(DailyDisplay.introNotes(old), ["博客主题试了第二套"], "旧日报开头那句结论：放在全文最上面")
    eq(DailyDisplay.docSections(old, kind: .daily).map { $0.layout?.anchor }, ["pending", "today", "run"], "旧名字的段照样认得、有锚")
    var oldWeekly = weeklyMeta; oldWeekly.version = 1
    eq(DailyDisplay.keyLines(markdown: "# 周报 · 2026-W48\n\n## 这一周的事项（0 件）\n", meta: oldWeekly), [.init(label: "", text: weeklyMeta.headline)], "旧周报：用那一句摘要")
}

section("文档按「## 」分段：件数、锚、明细；这一轮整理和运行明细是明细（运行明细只在元信息里，排查用）；提到的文件变成页里能点的") {
    let secs = DailyDisplay.docSections(DreamReportText.daily(r1208), kind: .daily)
    eq(secs.map(\.title), DreamReportText.dailySections, "六段，照新的先后")
    eq(secs.map(\.count), [6, 6, 2, 1, nil, nil], "件数")
    eq(secs.map(\.anchor), ["pending", "today", "done", "tracking", "memory", "run"], "锚（卡片上「还有 N 件」跳过来用）")
    eq(secs.map(\.isDetail), [false, false, false, false, true, true], "记忆的改动、这一轮整理算明细")
    eq(DailyDisplay.introNotes(DreamReportText.daily(r1208)), [], "新格式开头只有关键几行（已经在最上面了）")
    let run = secs.last!.body
    check(r1208.brief.allSatisfy(run.contains), "这一轮整理：那两三行人话")
    let notes = DailyDisplay.notesSection(meta(r1208, record: rec1208), id: secs.count)
    check(notes?.internalNotes == true && notes?.isDetail == true && notes?.title == "运行明细", "运行明细：接在最后、算明细")
    check(notes?.body.contains(internalNote) == true, "里面是元信息里的 notes")
    let visible = DreamReportText.daily(r1208) + DailyDisplay.keyLines(markdown: DreamReportText.daily(r1208), meta: meta(r1208, record: nil)).map(\.text).joined()
    check(!visible.contains("没交回判断") && !visible.contains("按对话记录列的") && !visible.contains("照 12/7 写的"), "内部说法只在运行明细里，文档和关键几行里没有")
    eq(DailyDisplay.notesSection(meta(bareReport(), record: nil), id: 0), nil, "没有运行明细：不加这一段")
    let linked = DailyDisplay.linkified("属于事项：给博客换主题（matters/blog-theme.md）；见 daily/2026-12-07.md、weekly/2026-W49.md，~/tapkite 下")
    check(linked.contains("[matters/blog-theme.md](tapkite://matter/blog-theme)"), "事项文件能点")
    check(linked.contains("[daily/2026-12-07.md](tapkite://daily/2026-12-07)") && linked.contains("[weekly/2026-W49.md](tapkite://weekly/2026-W49)"), "日报 / 周报能点")
    check(linked.contains("\\~/tapkite"), "~ 转义（不被当成删除线）")
    eq(DailyDisplay.target(fromLink: "tapkite://matter/blog-theme"), DailyTarget(selection: .matter("blog-theme")), "页里认得：事项")
    eq(DailyDisplay.target(fromLink: "tapkite://daily/2026-12-08#pending"), DailyTarget(selection: .report(.daily, "2026-12-08"), section: "pending"), "页里认得：日报的某一段")
    eq(DailyDisplay.target(fromLink: "tapkite://weekly/2026-W49"), DailyTarget(selection: .report(.weekly, "2026-W49")), "周报")
    eq(DailyDisplay.target(fromLink: "tapkite://dismiss/" + convBlog.uuidString), nil, "别的 tapkite:// 不归页里管")
    eq(DailyDisplay.target(fromLink: AICardProtocol.matterChatLink("blog-theme")), nil, "「接着聊这件」不在页里办（交给和右上角同一个入口：开新对话）")
    // 对话入口：文档里本来就是链接；那份记录现在不在了的换成一句话，不给点了打不开的链接
    let gone = uuid(321)
    let doc = "- 对话：12-07 20:40「配色」[接着聊](tapkite://conversation/\(convBlog.uuidString))；12-07 14:00「PDF」[接着聊](tapkite://conversation/\(gone.uuidString))"
    let l = DailyDisplay.linkified(doc, exists: { history.conversation($0) != nil })
    check(l.contains("「配色」[接着聊](tapkite://conversation/\(convBlog.uuidString))"), "记录在：能点")
    check(l.contains("「PDF」（那次对话的记录已经不在了）") && !l.contains(gone.uuidString), "记录不在了：不给链接，如实说")
    eq(DailyDisplay.linkified(doc), DailyDisplay.linkified(doc, exists: { _ in true }), "不查的时候原样")
    // 全文里点了链接归谁办
    eq(DailyDisplay.docLink("tapkite://matter/blog-theme"), .navigate(DailyTarget(selection: .matter("blog-theme"))), "事项：在页里跳")
    eq(DailyDisplay.docLink(AICardProtocol.resumeLink(convPhotos)), .resume(convPhotos), "接着办：走 DreamResume（起点是那张卡）")
    eq(DailyDisplay.docLink(AICardProtocol.conversationLink(convBlog)), .card(AICardProtocol.conversationLink(convBlog)), "打开对话 / 接着聊：交给和卡片同一个入口")
    eq(DailyDisplay.docLink(AICardProtocol.matterChatLink("blog-theme")), .card(AICardProtocol.matterChatLink("blog-theme")), "接着聊这件：同一个入口")
    eq(DailyDisplay.docLink("https://example.com/blog"), .system, "网址：交给系统")
    eq(DailyDisplay.runLine(meta(r1208, record: nil), calendar: sh), "04:12 整理 · 读了 6 份对话", "标题下面那行")
}

section("卡片分块：要你接着办的 / 接着办出来的 / 今天做了什么（不画卡，按元信息画）/ 以前的事项卡（一件一行）/ 整理改了什么 / 清单（收起）；周报只画周报那张") {
    eq(DailyDisplay.tier(DreamCardID.todo(convBlog)), .todo, "要你接着办的")
    eq(DailyDisplay.tier(DreamCardID.work(convBlog)), .work, "今天做了什么的卡")
    eq(DailyDisplay.tierTitle(.work, kind: .daily), DreamReportLayout.today.title, "和文档那一段同名")
    eq(DailyDisplay.tier(DreamCardID.matter("blog-theme")), .matters, "以前的事项卡")
    eq(DailyDisplay.tier(DreamCardID.skill("tidy-downloads")), .review, "技能草稿")
    eq(DailyDisplay.tier(DreamCardID.memory), .review, "记忆的改动")
    eq(DailyDisplay.tier(DreamCardID.undo), .review, "整轮撤销")
    for id in [DreamCardID.report, DreamCardID.weekly, DreamCardID.formerMatters, DreamCardID.done, DreamCardID.tracking] { eq(DailyDisplay.tier(id), .lists, "\(id) 是清单") }
    eq(DailyDisplay.tier("dream-memory-fix"), .review, "更正卡跟着原来那张")
    eq(DailyDisplay.tier(DreamCardID.matter("blog-theme") + "-fix2"), .matters, "更正卡 -fix2")
    eq(DailyDisplay.baseID("dream-matter-blog-theme-fix2"), "dream-matter-blog-theme", "更正卡 → 原来那张")
    eq(DailyDisplay.tier("blog-colors"), .other, "接着办出来的新卡")
    let x = DreamCards.extract(history.conversation(rec1207)!)
    eq(DailyDisplay.cards(for: .weekly, x.cards).map(\.id), [DreamCardID.weekly], "周报只画周报那张")
    check(DailyDisplay.cards(for: .daily, x.cards).count == x.cards.count, "日报全画")
    eq(DailyDisplay.moreTodo(meta(r1208, record: nil), onCards: 4), 2, "还有 2 件没上卡片")
    eq(DailyDisplay.tierTitle(.lists, kind: .weekly), "周报的卡片", "周报那块的名字")
    eq(DailyDisplay.tierTitle(.matters, kind: .daily), DreamReportLayout.today.title, "事项那块和文档那一段同名")
    // 以前的日报（一件事项一张卡）：一件一行：标题、今天的关键变化（元信息里的那句）、今天改写了哪几段
    let oldCards = AICardProtocol.split(["blog-theme": "给博客换主题", "downloads": "整理下载文件夹"].sorted { $0.key < $1.key }.map { id, title in
        "```tapkite\n{\"id\":\"dream-matter-\(id)\",\"type\":\"confirm\",\"need\":false,\"title\":\"\(title)\",\"kv\":[[\"今天\",\"x\"]],\"actions\":[{\"title\":\"接着聊这件\",\"do\":\"open\",\"style\":\"primary\",\"url\":\"tapkite://matter-chat/\(id)\"}]}\n```"
    }.joined(separator: "\n\n")).ops.compactMap { op -> AICard? in if case .put(let c) = op { return c } else { return nil } }
    let rows = DailyDisplay.matterRows(oldCards, meta: meta(r1208, record: rec1208))
    eq(rows.map(\.title), ["给博客换主题", "整理下载文件夹"], "两件")
    eq(rows.map(\.matter), ["blog-theme", "downloads"], "对得上事项")
    eq(rows.first?.change, "三套配色的预览图做好了，你说要再想想", "今天的关键变化")
    eq(rows.first?.changed, [MatterStory.outcome], "今天改写了「结果和收益」")
    eq(rows.map(\.tag), ["今天更新：结果和收益", "新记下的"], "标题旁边：今天改写了哪几段；这一轮新记下的不列四段（都是新写的）")
    var more = meta(r1208, record: nil)
    more.matters = (more.matters ?? []) + [ReportMatterLine(id: "x", title: "别的一件", change: "动了", outcomeBefore: nil, outcome: "", changed: [])]
    eq(DailyDisplay.moreMatters(more, onCards: 2), 1, "有进展的比卡上摊的多：还有 1 件在全文里")
    var older = more; older.matters = nil
    eq(DailyDisplay.moreMatters(older, onCards: 0), 0, "以前的日报没有一件一张的事项卡：不说")
}

section("今天做了什么（按元信息里每件的四样画）：按事项分组、其它最后；每件两行（做了什么、结果），点开多因为什么、为什么这么做和对话；默认只露最要紧的几件") {
    let m = meta(r1208, record: rec1208)
    let g = DailyDisplay.workGroups(m, matters: allMatters, exists: { history.conversation($0) != nil })!
    eq(g.map(\.title), ["给博客换主题", "整理下载文件夹", "备份周末的照片", "其它"], "按组：有要你接着办的在前（照那几件的先后），其它最后")
    eq(g.map(\.tag), ["进行中", "进行中", "搁置", nil], "组名旁边写事项现在的状态")
    eq(g.map { $0.rows.count }, [1, 1, 1, 3], "每组几件")
    let first = g[0].rows[0]
    eq(first.summary.map(\.label), ["做了什么", "结果和收益"], "收起时两行：做了什么、结果和收益")
    eq(first.detail.map(\.label), ["因为什么", "为什么这么做"], "点开多出来的：因为什么、为什么这么做")
    check(g.flatMap(\.rows).allSatisfy { $0.day == nil }, "同一工作日收起时不重复日期和时分")
    check(first.conversations.first?.label.hasPrefix("12-07 20:40") == true, "展开来源可查原始日期和时间")
    eq(first.todo, 1, "还没完：要你接着办的第 1 件")
    eq(first.conversations.map(\.exists), [true], "对话入口：记录在")
    let pdf = g[3].rows.first { $0.title == "把这份 PDF 转成文字" }!
    eq(pdf.conversations.map(\.exists), [false], "记录不在了：页面上不给「接着聊」")
    eq(pdf.summary.map(\.label), ["做了什么"], "没写结果的只一行")
    eq(g[3].rows.first { $0.title == "查手冲咖啡的研磨度" }?.detail.map(\.label), ["因为什么"], "没写取舍的不列那一行")
    let shown = DailyDisplay.visibleWork(g, showAll: false)
    eq(shown.map(\.title), ["给博客换主题", "整理下载文件夹", "备份周末的照片"], "默认只露最要紧的 3 件（一件都不露的组不显示）")
    let hidden = DailyDisplay.hiddenWork(g)
    eq(hidden.count, 3, "其余 3 件")
    check(["翻译设置页的报错", "查手冲咖啡的研磨度", "把这份 PDF"].allSatisfy(hidden.titles.contains), "收起来的是哪几件：\(hidden.titles)")
    check(!hidden.titles.contains("…"), "收起来的那几件的名字不在这里截（那一行点了就展开）")
    eq(DailyDisplay.visibleWork(g, showAll: true), g, "摊开：全露")
    eq(DailyDisplay.workGroups(meta(r1207, record: rec1207), matters: allMatters, exists: { _ in true }), nil, "以前的日报（元信息里没有每件的四样）：照以前的事项一件一行")
    eq(DailyDisplay.workGroups(weeklyMeta, matters: allMatters, exists: { _ in true }), nil, "周报不画这一块")
    var empty = m; empty.work = []
    eq(DailyDisplay.workGroups(empty, matters: allMatters, exists: { _ in true }), [], "今天没有新对话：空的（页面写一句）")
}

section("记录不在了的降级、driver 在与不在时各按钮能不能用、没接时写什么、状态条几种样子") {
    let m = meta(r1208, record: rec1208)
    eq(DailyDisplay.cardsState(m, recordExists: { _ in true }), .available, "记录在")
    eq(DailyDisplay.cardsState(m, recordExists: { _ in false }), .gone, "记录删了")
    eq(DailyDisplay.cardsState(meta(r1208, record: nil), recordExists: { _ in true }), .noRecord, "没存记录")
    eq(DailyDisplay.cardsMissingText(.gone), "这份的卡片不在了（对话记录被删了），内容都在下面的全文里", "记录删了写什么")
    check(DailyDisplay.cardsMissingText(.noRecord)?.contains("未保存对话记录") == true, "没存记录写什么")
    eq(DailyDisplay.cardsMissingText(.available), nil, "卡片能用不写")
    let on = DailyDisplay.availability(.available, driver: true, meta: m, calendar: sh)
    check(on.ask && on.agentButtons && !on.continueInShell, "driver 在：能接着问、交回 Agent 的按钮能点")
    eq(on.placeholder, "追问这份日报…", "占位文字：对这份日报的那次对话接着说")
    eq(DailyDisplay.availability(.available, driver: true, meta: weeklyMeta, calendar: sh).placeholder, "追问这份周报…", "周报的")
    let off = DailyDisplay.availability(.available, driver: false, meta: m, calendar: sh)
    check(!off.ask && !off.agentButtons && off.continueInShell, "driver 不在：输入框和交回 Agent 的不能用，给「到对话里继续」")
    let gone = DailyDisplay.availability(.gone, driver: true, meta: m, calendar: sh)
    check(!gone.ask && !gone.agentButtons && !gone.continueInShell && gone.placeholder.contains("找不到原对话"), "记录删了：都不能用（有 driver 也一样）")
    check(!DailyDisplay.availability(.noRecord, driver: true, meta: m, calendar: sh).ask, "没存记录：不能接着问")
    eq(DailyDisplay.refusalText("这份对话正在接回，稍等一下再发"), "发送失败：这份对话正在接回，稍等一下再发", "没接：写原因")
    eq(DailyDisplay.refusalText(" "), "发送失败：当前对话暂不可用", "没给原因")
    eq(DailyDisplay.statusBar(RecordActivity(running: true, step: "采用技能草稿", needsUser: false)), .running("正在处理：采用技能草稿"), "在办：哪一步")
    eq(DailyDisplay.statusBar(RecordActivity(running: true, step: nil, needsUser: false)), .running("正在处理…"), "在办、不知道哪一步")
    eq(DailyDisplay.statusBar(RecordActivity(running: true, step: "等你确认：读取下载文件夹", needsUser: true)), .waiting("需要在对话中确认"), "跑着等你（要确认权限）：去右上角")
    eq(DailyDisplay.statusBar(RecordActivity(running: false, step: "还有 1 件要你拍板", needsUser: true)), .waiting("有待确认的操作"),
       "跑完了等你拍板：卡片已经按记录画在这一页上")
    eq(DailyDisplay.statusBar(RecordActivity(running: false, step: "已完成", needsUser: false)), nil, "停了：不显示")
    eq(DailyDisplay.statusBar(nil), nil, "没开着的对话：不显示")
    eq(DailyDisplay.statusBar(nil, handingOff: true), .running("正在恢复对话…"), "刚交出去、还没跑起来")
    eq(DailyDisplay.statusBar(RecordActivity(running: false, step: "已完成", needsUser: false), handingOff: true), .running("正在恢复对话…"), "按记录重开、还没跑起来")
    // 从这一页点了「接着办」的那份对话（不是这份日报自己的那份）
    func resumed(_ a: RecordActivity?, handing: Bool = false) -> DailyDisplay.Resumed {
        DailyDisplay.Resumed(id: convPhotos, title: "把周末的照片拷到移动硬盘", activity: a, handingOff: handing)
    }
    eq(DailyDisplay.statusBar(nil, resumed: [resumed(nil, handing: true)]), .running("正在恢复「把周末的照片拷到移动硬盘」…"), "接着办：刚交出去")
    eq(DailyDisplay.statusBar(nil, resumed: [resumed(RecordActivity(running: true, step: "找移动硬盘", needsUser: false))]),
       .running("正在继续处理「把周末的照片拷到移动硬盘」：找移动硬盘"), "接着办：在办哪一步")
    eq(DailyDisplay.statusBar(nil, resumed: [resumed(RecordActivity(running: true, step: "等你确认", needsUser: true))]),
       .waiting("「把周末的照片拷到移动硬盘」需要在对话中确认"), "接着办：在等你")
    eq(DailyDisplay.statusBar(nil, resumed: [resumed(RecordActivity(running: false, step: "已完成", needsUser: false))]), nil, "接着办的办完了：不说")
    eq(DailyDisplay.statusBar(RecordActivity(running: true, step: "采用技能草稿", needsUser: false), resumed: [resumed(nil, handing: true)]),
       .running("正在处理：采用技能草稿"), "这份日报自己的那份在办：先说它")
}

// MARK: - 4. 右栏 · 事项

section("事项：「这是件什么事」走一个函数（四段，写了的才列；旧格式只有「背景」；都没写退回摘要）、现在 / 下一步 / 在等、时间线倒序、核实标明几点看了哪里") {
    let blog = allMatters.first { $0.id == "blog-theme" }!
    let story = DailyDisplay.matterStory(blog)
    eq(story.map(\.label), MatterStory.labels, "四段都写了：照固定的顺序（遇到的问题 → 想做到什么样 → 怎么做 → 结果和收益）")
    eq(story.map(\.text), blogStory, "每段的内容")
    let old = allMatters.first { $0.id == "photo-backup" }!
    eq(DailyDisplay.matterStory(old).map(\.label), ["遇到的问题"], "旧格式只有「背景」：读成「遇到的问题」一段，没写的三段不列空行")
    eq(DailyDisplay.matterStory(old).first?.text, "周末在山里拍了三百多张，手机快满了。", "那一段的内容是原来的背景")
    eq(DailyDisplay.matterStory(allMatters.first { $0.id == "reading-list" }!).map(\.label), ["这是件什么事"], "四段都没写的退回那句摘要")
    eq(DailyDisplay.matterFacts(blog).map(\.label), ["现在", "下一步"], "现在、下一步")
    eq(DailyDisplay.matterFacts(allMatters.first { $0.id == "weekend-hike" }!).map(\.label), ["现在", "下一步", "在等"], "等别人的写在等谁")
    eq(DailyDisplay.matterFacts(allMatters.first { $0.id == "reading-list" }!).map(\.text), ["12/7"], "办完的写哪天办完")
    let tl = DailyDisplay.timeline(blog)
    eq(tl.count, 12, "12 条")
    eq(tl.map(\.date), tl.map(\.date).sorted(by: >), "按日期倒序")
    eq(tl.first?.text, "你说配色要再想想，先放着", "最新的在最上面")
    eq(tl.filter { $0.check != nil }.count, 3, "三条是核实来的")
    let c = tl.first { $0.date == "2026-12-04" }!
    eq(c.checkLabel, "核实 · 14:20 看了 ~/Projects/blog 的 git log", "标明几点、看了哪里")
    eq(c.text, "12/2 提交了导航栏和页脚的改动，还没推上去", "看到了什么")
    eq(DailyDisplay.parseCheck("核实：没查到，仓库打不开"), DailyDisplay.CheckInfo(time: nil, place: nil, found: "没查到，仓库打不开"), "没写几点看哪里")
    eq(DailyDisplay.parseCheck("核实(9:05 看 看板)：卡在评审"), DailyDisplay.CheckInfo(time: "9:05", place: "看板", found: "卡在评审"), "半角括号")
    eq(DailyDisplay.parseCheck("选了第二套"), nil, "不是核实")
    // 同一天两条：后写的在前
    var same = blog; same.progress = [MatterProgress(date: "2026-12-07", text: "早上"), MatterProgress(date: "2026-12-07", text: "晚上")]
    eq(DailyDisplay.timeline(same).map(\.text), ["晚上", "早上"], "同一天：后写的在前")
}

section("事项：去哪看（网址、路径能点）、相关的对话、出现在哪几份里、能改成什么状态、接着聊这件的开场话") {
    eq(DailyDisplay.sourceLink("https://example.com/blog/admin（博客后台的访问统计）").target, .url(URL(string: "https://example.com/blog/admin")!), "网址到「（」为止")
    eq(DailyDisplay.sourceLink("~/Projects/blog（git log 看最近的提交）").target, .path(NSHomeDirectory() + "/Projects/blog"), "路径展开 ~")
    eq(DailyDisplay.sourceLink("家里的群（问一下）").target, nil, "只是说明：不能点")
    let ap = DailyDisplay.appearances("blog-theme", reports: allReports, calendar: sh)
    eq(ap.map(\.meta.name), ["2026-12-08", "2026-12-07", "2026-12-06"], "出现在哪几份（新的在前）")
    eq(ap.first?.how, "有进展 · 要你接着办：给博客挑一套配色", "在那一份里怎么出现的")
    eq(DailyDisplay.appearances("reading-list", reports: allReports, calendar: sh).first?.how, "办完了", "办完的那一份")
    eq(DailyDisplay.statusActions(.active).map(\.status), [.done, .paused], "进行中：办完 / 搁置")
    eq(DailyDisplay.statusActions(.paused).map(\.status), [.active, .done], "搁置：重新在跟 / 办完")
    eq(DailyDisplay.statusActions(.done).map(\.title), ["重新在跟"], "办完：重新在跟")
    let blog = allMatters.first { $0.id == "blog-theme" }!
    let p = DailyDisplay.discussPrompt(blog, path: "~/tapkite/matters/blog-theme.md")
    check(p.contains("「给博客换主题」") && p.contains("matters/blog-theme.md") && p.contains("想做到什么样：") && p.contains("不要执行操作"),
          "开场话：标题、文件、四段；说清这里不改事项文件")
    eq(MatterChat.matterID(in: p), "blog-theme", "开场话带着事项的标记：下一轮整理凭它归回这件（和卡片上「接着聊这件」同一段话）")
    let gone = DailyDisplay.conversationLine(uuid(99), record: nil, now: now, calendar: sh)
    check(!gone.open && gone.title.contains("不在了"), "记录不在了的对话：如实写、不能点")
    let here = DailyDisplay.conversationLine(rec1208, record: history.conversation(rec1208), now: now, calendar: sh)
    check(here.open && here.title.hasPrefix("日报"), "记录在的：第一句、能点")
}

// MARK: - 5. 事项改状态

section("事项改状态（MatterStore.setStatus）：只改 status / updated / done，进度末尾加一条，重新生成索引，提交一次；四段的新格式、只有「背景」的旧格式都对") {
    let dir = tmpRoot.appendingPathComponent("matters-status", isDirectory: true)
    let store = MatterStore(dir: dir)
    store.ensureLayout()
    let text = newMatter("balcony", "给阳台的花换盆", summary: "绿萝该换盆了", status: .active, stage: "列了要买的东西", updated: "2026-12-05",
                         story: ["阳台那盆绿萝根长出来了。", "换个大一号的盆，土换新的。", "先列要买的东西，周末买齐了换。", "还没有结果，东西还没买。"],
                         progress: ["2026-12-05 列了要买的东西：营养土、大一号的盆"])
    try? text.write(to: store.url("balcony"), atomically: true, encoding: .utf8)
    store.commit("加一件")
    let before = store.git(["rev-list", "--count", "HEAD"]).out
    check(store.setStatus("balcony", .done, today: "2026-12-08"), "标成办完了")
    let m = store.matter("balcony")!
    eq(m.status, .done, "状态")
    eq(m.doneOn, "2026-12-08", "办完的日期")
    eq(m.updated, "2026-12-08", "updated 写今天")
    eq(m.progress.last, MatterProgress(date: "2026-12-08", text: "在设置里标成「办完了」"), "进度末尾加一条")
    eq(m.title, "给阳台的花换盆", "标题没动")
    eq(m.storyLines.map(\.text), ["阳台那盆绿萝根长出来了。", "换个大一号的盆，土换新的。", "先列要买的东西，周末买齐了换。", "还没有结果，东西还没买。"], "四段一个字没动")
    eq(m.problems, [], "格式没坏（新格式改完还是新格式）")
    check((try? String(contentsOf: store.indexURL, encoding: .utf8))?.contains("## 办完了（1 件）") == true, "索引重新生成了")
    eq(Int(store.git(["rev-list", "--count", "HEAD"]).out), (Int(before) ?? 0) + 1, "提交了一次")
    eq(store.git(["log", "-1", "--format=%s"]).out, "设置页：「给阳台的花换盆」标成办完了", "提交信息")
    check(store.setStatus("balcony", .active, today: "2026-12-09"), "重新在跟")
    let back = store.matter("balcony")!
    check(back.status == .active && back.doneOn == nil, "办完的日期清掉")
    eq(back.progress.suffix(2).map(\.text), ["在设置里标成「办完了」", "在设置里标成「进行中」"], "进度只往后加")
    check(store.setStatus("balcony", .active, today: "2026-12-09"), "状态没变：什么都不做也算成")
    eq(store.matter("balcony")!.progress.count, back.progress.count, "没变就不加进度")
    check(!store.setStatus("nope", .done, today: "2026-12-09"), "事项不在：不成")
    check(!store.setStatus("../x", .done, today: "2026-12-09"), "名字不合规矩：不成")
    // 旧格式（只有「背景」）：改状态不动讲法、不添新的格式问题（「背景」留给下一轮整理改成四段）
    let legacy = legacyMatter([("title", "学做手冲"), ("summary", "在家冲咖啡"), ("status", "active"), ("updated", "2026-12-01")],
                              background: "想自己在家冲咖啡。", progress: ["2026-12-01 买了手冲壶"])
    try? legacy.write(to: store.url("coffee"), atomically: true, encoding: .utf8)
    let oldProblems = store.matter("coffee")!.problems
    check(store.setStatus("coffee", .paused, today: "2026-12-08"), "旧格式也能改")
    let lc = store.matter("coffee")!
    check(lc.status == .paused && lc.background == "想自己在家冲咖啡。" && lc.fromBackground, "状态改了，「背景」照旧（还是旧格式）")
    eq(lc.problems, oldProblems, "格式问题和改之前一样（没改坏）")
    eq(lc.progress.map(\.text), ["买了手冲壶", "在设置里标成「搁置」"], "进度末尾加一条")
    // 和 MatterFile.render 写出的往返：改完再读，除了状态那几样和进度末尾一条，别的都一样
    var expect = MatterFile.parse(text, id: "balcony")
    expect.status = .paused; expect.updated = "2026-12-08"; expect.progress.append(MatterProgress(date: "2026-12-08", text: "在设置里标成「搁置」"))
    eq(MatterFile.parse(MatterStore.settingStatus(text, .paused, today: "2026-12-08"), id: "balcony"), expect, "新格式：只动了该动的")
    // 纯函数：没有 frontmatter、没有进度一段、frontmatter 里写的是中文的键
    let bare = MatterStore.settingStatus("# 学做手冲\n\n## 背景\n想自己在家冲咖啡\n", .paused, today: "2026-12-08")
    let pm = MatterFile.parse(bare, id: "coffee")
    check(pm.status == .paused && pm.title == "学做手冲" && pm.progress.last?.text == "在设置里标成「搁置」", "没有 frontmatter：补一段，进度一段也补上")
    let zh = MatterStore.settingStatus("---\ntitle: 学做手冲\n状态: 进行中\n---\n\n## 进度\n- 2026-12-01 买了手冲壶\n\n## 附注\n别的\n", .done, today: "2026-12-08")
    check(zh.contains("status: done") && !zh.contains("状态: 进行中"), "中文的键也认得、换掉")
    check(zh.contains("- 2026-12-01 买了手冲壶\n- 2026-12-08 在设置里标成「办完了」\n\n## 附注"), "加在进度一段的末尾，不跑到后面那段里")
}

// MARK: - 6. 一份记录在这一页里：卡片、tapkite:// 按钮、交回 Agent、接着问（假的 driver）

section("凭记录取卡、分块；点 tapkite:// 按钮写回同一份记录、不重画；「看这件」「打开日报」在页里跳，「接着聊这件」交给外面") {
    let links = FakeLinks()
    var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { nil })
    src.linkPerform = links.perform
    let model = DailyRecordModel(meta: meta(r1208, record: rec1208), source: src)
    var went: [DailyTarget] = []
    model.navigate = { went.append($0) }
    eq(model.cardsState, .available, "记录在：卡片能用")
    eq(model.counts[.todo], 4, "要你接着办的 4 张")
    eq(model.counts[.work], 3, "今天做了什么的卡 3 张（页面不画，按元信息画）")
    eq(model.counts[.matters] ?? 0, 0, "不再有事项卡")
    eq(model.counts[.review], 3, "整理改了什么：技能草稿、记忆、整轮撤销")
    eq(model.counts[.lists], 3, "清单 3 张：日报入口、办完的、在跟的")
    eq(model.counts[.other] ?? 0, 0, "没有接着办出来的")
    eq(model.matterRows, [], "新的日报没有一件事项一张的卡")
    let todoID = DreamCardID.todo(convBlog)
    let todoCard = model.set!.card(todoID)!
    let v0 = model.version
    check(model.set!.press(todoID, key: "a1", action: todoCard.actions[1]), "「不用了」是页里能办的 tapkite:// 按钮")
    eq(links.asked, [AICardProtocol.dismissLink(convBlog)], "交给 tapkite:// 的入口办了一次")
    eq(history.conversation(rec1208)?.cardStates?["0/" + todoID]?.links?["a1"]?.kind, .settled, "写回了那份记录（键「0/卡片 id」）")
    eq(model.version, v0, "自己写回的不算记录变了：不重画")
    let blogCard = DreamCardID.work(convBlog)
    let card = model.set!.card(blogCard)!
    let look = card.actions.firstIndex { $0.title == "看这件" }!
    _ = model.set!.press(blogCard, key: "a\(look)", action: card.actions[look])
    eq(went.last, DailyTarget(selection: .matter("blog-theme")), "今天做的那件上「看这件」：在页里跳到那件事项")
    let chat = card.actions.firstIndex { $0.title == "接着聊" }!
    _ = model.set!.press(blogCard, key: "a\(chat)", action: card.actions[chat])
    eq(links.asked.last, AICardProtocol.conversationLink(convBlog), "「接着聊」：打开那次对话（交给和右上角同一个入口）")
    let tracking = model.set!.card(DreamCardID.tracking)!
    _ = model.set!.press(DreamCardID.tracking, key: "r0:0", action: tracking.rows[0].actions[0])
    eq(links.asked.last, AICardProtocol.matterChatLink("weekend-hike"), "在跟的一行「接着聊这件」：开新对话")
    let entry = model.set!.card(DreamCardID.report)!
    _ = model.set!.press(DreamCardID.report, key: "r0:0", action: entry.rows[0].actions[0])
    eq(went.last, DailyTarget(selection: .report(.daily, "2026-12-08"), section: DreamReportLayout.todo.anchor), "「还有 N 件」：跳到这一份的「要你接着办的」")
    // 撤销「不用了」，记录还原（别的场景要用没点过的）
    let undo = AICardAction(title: "撤销", kind: .open, url: AICardProtocol.undismissLink(convBlog), tapkite: .undoLink)
    _ = model.set!.press(todoID, key: "a1", action: undo)
    eq(history.conversation(rec1208)?.cardStates?["0/" + todoID], nil, "撤销了：记录里这张卡什么都没记了")
}

/// 一份卡少一些的整理记录（接着办一轮最多带 8 张卡到下一轮：卡多了技能草稿那张会掉出最后一轮，见后面一节）
func smallRecord() -> (id: UUID, meta: ReportMeta, report: DailyReport) {
    var small = DailyReport(name: "2026-12-08", date: date("2026-12-08 04:12"), headline: "整理下载文件夹那件要你确认")
    small.todo = [r1208.todo[1]]
    small.skills = r1208.skills
    small.memory = r1208.memory
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, ConversationTurn(role: .assistant, text: small.headline, raw: dreamAnswer(small)))
    return (id, meta(small, record: id), small)
}

/// 右上角那份对话办完一轮写回记录：用户那句（按钮的隐藏消息）、卡片状态、回答
func finishRound(_ id: UUID, skillDone: Bool) {
    let skillID = DreamCardID.skill("tidy-downloads")
    var states = history.conversation(id)?.cardStates ?? [:]
    if skillDone {
        states["1/" + skillID] = AICardStateRecord({ let s = AICardState(); s.done = ["a0"]; s.statusLine = "已采用，说「整理下载」就能用"; return s }())
        history.setCardStates(id, states)
    }
    history.appendTurn(id, ConversationTurn(role: .assistant, text: "采用了。", raw: "采用了。\n\n```tapkite\n{\"op\":\"status\",\"id\":\"\(skillID)\",\"ok\":true,\"line\":\"已采用，说「整理下载」就能用\"}\n```"))
}

section("交回 Agent 的按钮（driver 在，开着的卡上发）：send 之前就算在办，交出去那一下记录就变了也不重画；报在跑、在等你，跑完按记录重画") {
    let drv = FakeDriver()
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { drv })
    let (id, m, _) = smallRecord()
    let model = DailyRecordModel(meta: m, source: src)
    let skillID = DreamCardID.skill("tidy-downloads")
    let set = model.set!
    check(model.canHandOff && set.handOffAvailable, "driver 在：交回 Agent 的按钮能点")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff), nil, "一开始没在办")
    // 真的 driver：在开着的卡上发 = 按钮的隐藏消息先写进记录（History.recordChanged 在 send 返回之前就到）、当场刷新胶囊架报在跑
    let v0 = model.version
    drv.onSend = { _, rec in
        history.appendTurn(rec, ConversationTurn(role: .user, text: "【卡片操作】采用技能草稿 tidy-downloads"))
        drv.changed(rec, RecordActivity(running: true, step: "采用技能草稿", needsUser: false))
    }
    let adopt = set.card(skillID)!.actions[0]
    check(set.handOff(skillID, key: "a0", action: adopt), "点「采用」：交出去了")
    eq(drv.sends.count, 1, "send 调了一次")
    if case .action(let req)? = drv.sends.first?.send {
        check(req.card.id == skillID && req.key == "a0" && req.action.title == "采用" && req.conversation == id.uuidString, "发的是这张卡的这个按钮（够拼【卡片操作】）")
    } else { check(false, "发的是卡片动作") }
    eq(drv.sends.first?.record, id, "发给这份记录")
    check(drv.sends.first?.origin == nil, "不在窗口里（测试）：没有发起处，只飞一个圆点")
    check(model.pendingReload && model.version == v0, "send 里记录就变了：先记着、不重画（按钮不会还没办就不转了）")
    check(set.state(skillID)?.busy.contains("a0") == true, "接了：按钮在办")
    check(!model.activity.handingOff, "send 里已经报了在跑：不用再等")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff), .running("正在处理：采用技能草稿"), "状态条写哪一步")
    drv.changed(uuid(777), RecordActivity(running: true, step: "别的", needsUser: false))
    eq(DailyDisplay.statusBar(model.activity.activity), .running("正在处理：采用技能草稿"), "别的记录的通知不管")
    drv.changed(id, RecordActivity(running: true, step: "等你确认：读取下载文件夹", needsUser: true))
    eq(DailyDisplay.statusBar(model.activity.activity), .waiting("需要在对话中确认"), "跑着等你确认：去右上角")
    model.reveal(model.activity.status!.target)
    eq(drv.reveals, [id], "「去右上角看」：拿到手边")
    drv.changed(id, RecordActivity(running: true, step: "采用技能草稿", needsUser: false))
    finishRound(id, skillDone: true)
    check(model.pendingReload && model.version == v0, "还在跑时又写了一轮：照样先不重画")
    check(set.state(skillID)?.busy.contains("a0") == true, "按钮还在转")
    drv.changed(id, RecordActivity(running: false, step: "已完成", needsUser: false))
    eq(DailyDisplay.statusBar(model.activity.activity), nil, "跑完了：状态条收起")
    check(!model.pendingReload && model.version == v0 + 1, "跑完了：按记录重画一次")
    let st = model.set!.state(skillID)
    check(st?.busy.isEmpty == true && st?.done.contains("a0") == true, "重画后：不再在办，「采用」记成办过")
    eq(st?.statusLine, "已采用，说「整理下载」就能用", "回报的那句写在卡上")
    // 跑完了出了要拍板的卡（在等你、没在跑）：不算在办，记录变了照样重画，状态条说卡片就在下面
    drv.changed(id, RecordActivity(running: false, step: "还有 1 件要你拍板", needsUser: true))
    let v1 = model.version
    history.appendTurn(id, ConversationTurn(role: .user, text: "再说一句"))
    eq(model.version, v1 + 1, "只是在等你拍板：记录变了当场重画（要拍板的卡画在这一页上）")
    eq(DailyDisplay.statusBar(model.activity.activity), .waiting("有待确认的操作"), "状态条：看下面的卡片")
    drv.changed(id, nil)
    let v2 = model.version
    history.appendTurn(id, ConversationTurn(role: .assistant, text: "好的"))
    eq(model.version, v2 + 1, "没在办时记录变了：当场重画")
}

section("没开着的：按记录重开、接回会话要几秒，中间先报一下「没在跑」——一直算在交给 Agent，见它跑起来、跑完才重画") {
    let drv = FakeDriver()
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { drv })
    let (id, m, _) = smallRecord()
    let model = DailyRecordModel(meta: m, source: src)
    let skillID = DreamCardID.skill("tidy-downloads")
    let v0 = model.version
    check(model.set!.handOff(skillID, key: "a0", action: model.set!.card(skillID)!.actions[0]), "交出去了")
    check(model.activity.handingOff, "driver 还没报：在交给 Agent")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff), .running("正在恢复对话…"), "状态条：正在交给 Agent")
    // 重开的卡放上胶囊架、还在接回：先报一下（没在跑），重放记录时记录也写了一下
    drv.changed(id, RecordActivity(running: false, step: "", needsUser: false))
    history.appendTurn(id, ConversationTurn(role: .user, text: "【卡片操作】采用技能草稿 tidy-downloads"))
    check(model.activity.handingOff && model.pendingReload && model.version == v0, "报了「没在跑」也还在交给 Agent：记录变了先不重画")
    drv.changed(id, RecordActivity(running: true, step: "正在思考…", needsUser: false))
    check(!model.activity.handingOff && model.activity.busy, "跑起来了：照 driver 报的")
    finishRound(id, skillDone: true)
    drv.changed(id, RecordActivity(running: false, step: "完成了 · 点开看", needsUser: false))
    check(!model.pendingReload && model.version == v0 + 1, "跑完：按记录重画")
    eq(model.set!.state(skillID)?.done.contains("a0"), true, "「采用」记成办过")
}

section("交出去等太久没跑起来（接不上会话）：不再显示「正在交给 Agent」，记着的记录变化照样重画；没接的当场就不算在办") {
    let drv = FakeDriver()
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { drv })
    let (id, m, _) = smallRecord()
    let model = DailyRecordModel(meta: m, source: src)
    let saved = DailyActivity.handoffTimeout
    DailyActivity.handoffTimeout = 0.3
    let v0 = model.version
    let reading = DailyReading()
    reading.draft = "下载文件夹清单发我看看"
    check(model.ask(reading, origin: nil), "接着问：接了")
    check(model.activity.handingOff, "在交给 Agent")
    history.appendTurn(id, ConversationTurn(role: .user, text: "下载文件夹清单发我看看"))
    check(model.pendingReload && model.version == v0, "记录变了先记着")
    spin(0.6)
    check(!model.activity.handingOff, "等太久：不再挂着")
    check(!model.pendingReload && model.version == v0 + 1, "记着的那次重画了")
    DailyActivity.handoffTimeout = saved
    drv.result = .refused(RecordDriveRulesText.connecting)
    reading.draft = "再问一句"
    check(!model.ask(reading, origin: nil), "没接")
    check(!model.activity.handingOff && !model.activity.busy, "没接：当场不算在办")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff), nil, "状态条不出来")
}

/// 真的 driver 不接时的原因（RecordDriveRules 里的几句；这里不编那个文件，抄两句当假数据）
enum RecordDriveRulesText {
    static let connecting = "这份对话正在接回，稍等一下再发"
    static let missing = "找不到原对话"
}

section("对话里接着问了一句、那一轮只带过去 8 张：日报页照样一张不少（日报固定的家，没有换话题这回事）；点卡片按钮开的一轮全部带过去") {
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, history.conversation(rec1208)!.turns[1])
    let before = DreamCards.extract(history.conversation(id)!).cards.map(\.id)
    eq(before.count, 13, "这一份 13 张卡")
    // 你打字问了一句：右上角的对话卡片里那一轮最多带 8 张（留下的写「还有 N 张留在上一轮」），日报页不跟着少
    history.appendTurn(id, ConversationTurn(role: .user, text: "技能草稿那件再说说"))
    let rec = history.conversation(id)!
    eq(AICardReplay.replay(DreamCards.turns(rec), states: rec.cardStates ?? [:]).cards.count, AICardReplay.carryMax, "对话卡片里：你打字开的一轮只带 8 张")
    let after = DreamCards.extract(rec)
    eq(after.cards.map(\.id), before, "日报页：13 张一张不少、先后不变")
    check(after.cards.map(\.id).contains(DreamCardID.skill("tidy-downloads")) && after.cards.map(\.id).contains(DreamCardID.undo), "技能草稿、整轮撤销都还在")
    eq(after.rounds[DreamCardID.undo], 0, "留在第 0 轮的：写回也写第 0 轮")
    // 日报页上照样能点、点了写回记录：同一个 AICardSet、照那一轮写
    let model = DailyRecordModel(meta: meta(r1208, record: id), source: DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { nil }))
    eq(model.set?.cards.count, 13, "页面上 13 张")
    // 点卡片按钮另开的一轮（不是你打字说的）：没换话题，全部带过去 —— 对话卡片里的最后一轮也是 13 张
    let id2 = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id2, history.conversation(rec1208)!.turns[1])
    history.appendTurn(id2, ConversationTurn(role: .user, text: AICardReplay.actionLabel(card: "整理好了一条技能", action: "采用")))
    let rec2 = history.conversation(id2)!
    eq(AICardReplay.replay(DreamCards.turns(rec2), states: rec2.cardStates ?? [:]).cards.count, 13, "点卡片按钮开的一轮：对话卡片里 13 张全部带过去")
    eq(DreamCards.extract(rec2).cards.map(\.id), before, "日报页也一样")
}

section("没接（.refused）：原因写在那张卡下面（那个按钮变「重试」），不写回记录；再点接了就清掉") {
    let drv = FakeDriver()
    drv.result = .refused(RecordDriveRulesText.connecting)
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { drv })
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, history.conversation(rec1208)!.turns[1])
    let model = DailyRecordModel(meta: meta(r1208, record: id), source: src)
    let set = model.set!
    let undoAll = set.card(DreamCardID.undo)!.actions[0]
    check(!set.handOff(DreamCardID.undo, key: "a0", action: undoAll), "没接：handOff 报没交出去")
    eq(set.state(DreamCardID.undo)?.failed, "发送失败：" + RecordDriveRulesText.connecting, "原因写在那张卡下面")
    eq(set.state(DreamCardID.undo)?.failedKey, "a0", "那个按钮变琥珀「重试」")
    check(set.state(DreamCardID.undo)?.busy.isEmpty == true, "不在办")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff), nil, "状态条不出来")
    check(history.conversation(id)?.cardStates?["0/" + DreamCardID.undo]?.failed == nil, "原因不写回记录（下次在右上角打开不会还挂着）")
    eq(set.records[DreamCardID.undo]?.failed, nil, "存下的样子里也没有")
    drv.result = .accepted
    check(set.handOff(DreamCardID.undo, key: "a0", action: undoAll), "再点：接了")
    check(set.state(DreamCardID.undo)?.failed == nil && set.state(DreamCardID.undo)?.busy == ["a0"], "原因清掉、进在办")
    // 接着问
    drv.result = .refused(RecordDriveRulesText.missing)
    let reading = DailyReading()
    reading.draft = "再看看下载文件夹"
    check(!model.ask(reading, origin: nil), "接着问没接")
    eq(reading.askRefusal, "没发出去：" + RecordDriveRulesText.missing, "输入框下面写原因")
    drv.result = .accepted
    reading.draft = "  下载文件夹清单发我看看  "
    check(model.ask(reading, origin: nil), "接着问接了")
    eq(drv.sends.last?.send.pendingDraft?.original, "  下载文件夹清单发我看看  ", "提交时快照原文")
    check(reading.askRefusal == nil && reading.draft.isEmpty, "原因清掉，交付后清空")
    reading.draft = "   "
    check(!model.ask(reading, origin: nil), "空的不发")
}

section("日报追问只向已接通的原会话交付一次，改稿、离开、关闭、超时后拒绝迟到回调") {
    let drv = FakeDriver()
    drv.delayedDrafts = true
    let (id, report, _) = smallRecord()
    let model = DailyRecordModel(meta: report, source: DailyRecordSource(record: { history.conversation($0) }, driver: { drv }))
    let reading = DailyReading()
    var sent: [String] = []
    func submit(_ text: String) -> Bool { sent.append(text); return true }
    let text = "  这次做了什么？  "
    reading.draft = text
    func start() -> RecordDraft {
        let count = drv.sends.count
        check(model.ask(reading, origin: nil), "接受一次发送请求")
        check(!model.ask(reading, origin: nil) && drv.sends.count == count + 1, "重复回车只接收一次")
        check(reading.sending != nil && reading.draft == text, "建立卡片时保留原稿")
        return drv.sends.last!.send.pendingDraft!
    }
    let first = start()
    first.cancel("连接失败")
    check(reading.sending == nil && reading.draft == text && reading.askRefusal?.contains("连接失败") == true, "接回失败可重试")
    let second = start()
    first.deliver(to: id, send: submit)
    check(reading.sending === second && sent.isEmpty, "旧回调不能解除下一次发送锁")
    reading.draft = "新草稿"
    second.deliver(to: id, send: submit)
    check(reading.draft == "新草稿" && reading.sending == nil && sent.isEmpty, "改稿不会被吞掉")
    reading.draft = text
    second.deliver(to: id, send: submit)
    check(sent.isEmpty && reading.draft == text, "换回相同原文也不发")
    let switched = start()
    reading.leaveReport(id)
    switched.deliver(to: id, send: submit)
    check(sent.isEmpty && reading.draft == text && reading.sending == nil, "切走后不发送")
    let wrong = start()
    wrong.deliver(to: UUID(), send: submit)
    check(sent.isEmpty && reading.draft == text && reading.askRefusal != nil, "不能投给另一份对话")
    let stopped = start()
    stopped.deliver(to: id) { _ in false }
    check(reading.draft == text && reading.askRefusal != nil, "卡片不再有效时保留原稿")
    let saved = DailyActivity.handoffTimeout
    DailyActivity.handoffTimeout = 0.06
    let slow = start()
    DailyActivity.handoffTimeout = saved
    spin(0.16)
    slow.deliver(to: id, send: submit)
    check(sent.isEmpty && reading.draft == text && reading.sending == nil && reading.askRefusal?.contains("超时") == true, "超时解锁且迟到不发")
    let good = start()
    good.deliver(to: id, send: submit)
    check(reading.draft.isEmpty && sent == ["这次做了什么？"], "真正交付才清空，去掉首尾空格")
    reading.draft = text
    good.deliver(to: id, send: submit)
    check(reading.draft == text && sent.count == 1, "同一请求只能提交一次")
    let closed = start()
    reading.clearDraft()
    reading.draft = "关窗后重开"
    closed.deliver(to: id, send: submit)
    check(reading.draft == "关窗后重开" && sent.count == 1, "关窗撤销旧请求，重开后的草稿不受影响")
}

section("接着办（tapkite://resume/）：照记录核对是助手自己能接着做的那种，拼好那句话发给原来那份对话（从那张卡飞到右上角），状态条跟着说；别的情况说清楚为什么") {
    let drv = FakeDriver()
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { drv })
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, history.conversation(rec1208)!.turns[1])
    let model = DailyRecordModel(meta: meta(r1208, record: id), source: src)
    let photos = DreamCardID.todo(convPhotos)
    let card = model.set!.card(photos)!
    eq(card.actions.map(\.title), ["接着办", "打开对话", "不用了"], "交回没成功的那件：接着办 + 不起眼的打开对话 + 不用了")
    eq(model.set!.card(DreamCardID.todo(convBlog))?.actions.map(\.title), ["去拍板", "不用了"], "等拍板的那件：去拍板（打开那份对话）")
    eq(model.set!.card(DreamCardID.todo(convHike))?.actions.map(\.title), ["接着聊", "不用了"], "说过回头再定的那件：接着聊")
    // 点「接着办」：不走外面的入口，这一页自己交给 DreamResume
    check(model.set!.press(photos, key: "a0", action: card.actions[0]), "点了")
    eq(drv.sends.count, 1, "发了一次")
    eq(drv.sends.first?.record, convPhotos, "发给原来那份对话（不是日报那份）")
    check(drv.sends.first?.origin == nil, "不在窗口里（测试）：没有发起处，只飞一个圆点")
    if case .text(let t)? = drv.sends.first?.send {
        check(t.hasPrefix("接着办「把周末的照片拷到移动硬盘」——我在日报上点了「接着办」。\n上次停在：我在卡片「开始备份？」") && t.contains("没办成：移动硬盘没接上")
              && t.contains("做到了：整理好了 312 张照片。") && t.contains("接下来：接上硬盘后接着拷。") && t.hasSuffix("先停下来告诉我。"), "发的那句：\(t)")
    } else { check(false, "发的是一句看得见的话") }
    eq(model.set!.state(photos)?.links["a0"]?.line, DreamResume.handedOff, "按钮那里写：已在原对话中继续")
    eq(model.set!.state(photos)?.links["a0"]?.kind, .done, "不算了结（之后还能打开对话、点不用了）")
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff, resumed: model.activity.resumed),
       .running("正在恢复「把周末的照片拷到移动硬盘」…"), "状态条：正在把那件交给 Agent")
    drv.changed(convPhotos, RecordActivity(running: true, step: "找移动硬盘", needsUser: false))
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff, resumed: model.activity.resumed),
       .running("正在继续处理「把周末的照片拷到移动硬盘」：找移动硬盘"), "跑起来了：说在办哪一步")
    drv.changed(id, RecordActivity(running: false, step: "已完成", needsUser: false))
    let target = model.activity.status!.target
    eq(target, convPhotos, "日报本身仍打开但已空闲，状态条承载待办 ID")
    model.reveal(target)
    eq(drv.reveals.last, convPhotos, "「看过程」拿到手边的是接着办的那份")
    drv.changed(convPhotos, RecordActivity(running: false, step: "等待确认", needsUser: true))
    eq(model.activity.status?.target, convPhotos, "等待确认仍然指向待办")
    let reading = DailyReading()
    reading.draft = "追问这份日报"
    check(model.ask(reading, origin: nil) && drv.sends.last?.record == id, "底部追问仍指向日报")
    drv.changed(id, RecordActivity(running: true, step: "回答中", needsUser: false))
    check(!model.reveal(target) && drv.reveals == [convPhotos], "显示内容已变，旧按钮不得误开另一个会话")
    drv.changed(id, nil)
    drv.changed(convPhotos, nil)
    eq(DailyDisplay.statusBar(model.activity.activity, handingOff: model.activity.handingOff, resumed: model.activity.resumed), nil, "办完、关掉了：状态条收起")
    // 别的情况：说清楚为什么，不发
    func why(_ conv: UUID, driver: RecordConversationDriving? = drv) -> String? {
        if case .failed(let w) = DreamResume.perform(conv, line: nil, origin: nil, driver: driver, record: { history.conversation($0) }) { return w }
        return nil
    }
    let before = drv.sends.count
    check(why(convBlog)?.contains("确认操作") == true, "等拍板的：说去打开对话看那张卡")
    check(why(convBalcony)?.contains("补充信息") == true, "在等你发话的：说去打开对话接着聊")
    eq(why(uuid(97)), "找不到原对话", "记录不在了")
    check(why(convCoffee, driver: nil)?.contains("暂时无法在后台继续") == true, "没有 driver：说去打开对话")
    drv.activities[convCoffee] = RecordActivity(running: true, step: "在查", needsUser: false)
    check(why(convCoffee)?.contains("正在处理其他请求") == true, "那份对话正在处理：不插话")
    drv.activities[convCoffee] = nil
    let done = talk("Safari", [(.user, "把博客的旧链接列一下", [], nil), (.assistant, "", [], "已停止"), (.user, "接着列", [], nil), (.assistant, "列好了，一共 42 条。", [], nil)])
    check(why(done)?.contains("已有进展") == true, "日报写好以后已经接着办完了：照实说")
    eq(drv.sends.count, before, "这几种都没发")
    // driver 没接：原因写在按钮那里
    drv.result = .refused("这份对话正在接回，稍等一下再发")
    // 第 5 件没上卡片（文档里点「接着办」那一行）：同一个入口
    if case .failed(let w) = model.resume(convCoffee) { eq(w, "这份对话正在接回，稍等一下再发", "没接：照实说原因（按钮那里 / 页面顶上）") }
    else { check(false, "没接应该报没办成") }
    check(!model.activity.resumed.contains { $0.id == convCoffee }, "没接：状态条不说它")
    drv.result = .accepted
}

section("driver 为 nil：交回 Agent 的按钮灰的、交不出去，接着问不能用；tapkite:// 按钮照常") {
    let links = FakeLinks()
    var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { nil })
    src.linkPerform = links.perform
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, history.conversation(rec1208)!.turns[1])
    let model = DailyRecordModel(meta: meta(r1208, record: id), source: src)
    let set = model.set!
    let skillID = DreamCardID.skill("tidy-downloads")
    check(!model.canHandOff && !set.handOffAvailable, "没人接")
    check(!set.handOff(skillID, key: "a0", action: set.card(skillID)!.actions[0]), "交不出去")
    check(set.state(skillID)?.busy.isEmpty == true && set.state(skillID)?.failed == nil, "什么都不变")
    let reading = DailyReading()
    reading.draft = "问一句"
    check(!model.ask(reading, origin: nil), "接着问不能用")
    let todoID = DreamCardID.todo(convDownloads)
    check(set.press(todoID, key: "a1", action: set.card(todoID)!.actions[1]) && links.asked.count == 1, "「不用了」照常办")
    let v = model.view(.review)!
    check(v.view(for: skillID)?.canHandOff == false, "视图里「采用」画成灰的")
}

section("记录被删 / 没存记录：卡片区降级、不能接着问") {
    let src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { FakeDriver() })
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报")!
    history.appendTurn(id, history.conversation(rec1208)!.turns[1])
    let model = DailyRecordModel(meta: meta(r1208, record: id), source: src)
    eq(model.cardsState, .available, "先是能用的")
    history.deleteConversation(id)
    eq(model.cardsState, .gone, "记录删了：当场变成「不在了」")
    check(model.set == nil && model.counts.isEmpty && model.matterRows.isEmpty, "卡片拿掉")
    let reading = DailyReading()
    reading.draft = "问一句"
    check(!model.ask(reading, origin: nil), "不能接着问")
    let none = DailyRecordModel(meta: meta(r1208, record: nil), source: src)
    eq(none.cardsState, .noRecord, "没存记录")
    let gone = DailyRecordModel(meta: meta(r1208, record: goneRecord), source: src)
    eq(gone.cardsState, .gone, "记录 id 有、记录没了")
}

section("数据：清单倒序、看过的记下、改状态读回来") {
    var saved: [String] = []
    let store = DailyStore(reports: reports, matters: matters, live: false, dismissed: { [convCoffee] }, seen: (load: { ["2026-12-01"] }, save: { saved = $0 }))
    store.apply(DailyStore.load(reports: reports, matters: matters, dismissed: store.loadDismissed))
    eq(store.reports.first?.name, "2026-12-08", "最新的在前")
    eq(store.reports.count, 10, "9 份日报 + 1 份周报")
    eq(store.dismissed, [convCoffee], "点过「不用了」的")
    check(store.markdown(.daily, "2026-12-08")?.hasPrefix("# 日报") == true, "读文档")
    check(store.seen.contains("2026-12-01"), "读回看过的")
    store.markSeen("2026-12-08")
    eq(saved, ["2026-12-01", "2026-12-08"], "看过的存下来")
}

// MARK: - 6b. 其它项目的进展

/// 带「其它项目的进展」的那份日报（r1208 加上五个项目）和那一周的周报
func projectsFixture() -> [DreamProject] {
    [DreamProject(key: "P1", name: "blog", root: "/Users/me/Projects/blog", agents: ["Claude Code"], sessions: 2, rounds: 4,
                  started: date("2026-12-07 20:00"), ended: date("2026-12-07 23:32"),
                  did: "首页文章列表改成了卡片样式，标题换成宋体；在另一个分支上试了深色模式", stopped: "最后一轮你说「按钮再亮一点」，做到一半被你打断了",
                  delivery: "卡片样式在主分支上提交了；深色模式还在 dark-mode 分支上，没提交", matter: "blog-theme", matterTitle: "给博客换主题", cut: true),
     DreamProject(key: "P2", name: "hike-notes", root: "/Users/me/Projects/hike-notes", agents: ["Codex"], sessions: 1, rounds: 1,
                  started: date("2026-12-07 21:31"), ended: date("2026-12-07 21:35"),
                  did: "三条爬山路线整理成了一张表：路程、爬升、交通都在里面", stopped: "表格做好了，等你挑一条", delivery: "表格提交了"),
     DreamProject(key: "P3", name: "Downloads-tidy", root: "/Users/me/Downloads-tidy", agents: ["Codex"], sessions: 1, rounds: 1,
                  started: date("2026-12-07 21:01"), ended: date("2026-12-07 21:09"),
                  did: "下载文件夹按类型分成了 4 个文件夹，截图单独放了一个", stopped: "最后一轮你说「把下载文件夹按类型整理一下」，Agent 回完了"),
     DreamProject(key: "P4", name: "reading-list", root: "/Users/me/Projects/reading-list", agents: ["Claude Code", "Codex"], sessions: 2, rounds: 3,
                  started: date("2026-12-07 19:10"), ended: date("2026-12-07 19:40"),
                  did: "今年读过的 18 本书列成了清单，按月份排", stopped: "清单列好了，还差三本的读后感", delivery: "提了合并请求，在等评审"),
     DreamProject(key: "P5", name: "photo-sorter", root: "/Users/me/Projects/photo-sorter", agents: ["Claude Code"], sessions: 1, rounds: 1,
                  started: date("2026-12-07 18:00"), ended: date("2026-12-07 18:05"),
                  did: "你最后说：「按拍摄日期把照片分文件夹」，Agent 没有文字回复", stopped: "最后一轮你说「按拍摄日期把照片分文件夹」，Agent 没回完就停了", cut: true)]
}
let rP: DailyReport = {
    var r = r1208
    r.projects = projectsFixture()
    r.brief += ["另外看了 5 个项目里 Claude Code、Codex 的 7 份会话（只看你说的话和它最后的回复）", "另有 1 个项目有 Agent 活动，没算进来：「dotfiles」（在设置里勾上）"]
    return r
}()
let recP: UUID = {
    let id = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(id, ConversationTurn(role: .assistant, text: rP.headline, raw: dreamAnswer(rP)))
    return id
}()
let weeklyP: WeeklyReport = {
    var w = weekly
    w.projects = [WeeklyProject(name: "blog", root: "/Users/me/Projects/blog", agents: ["Claude Code"], sessions: 4,
                                days: [MatterProgress(date: "2026-12-05", text: "首页改成卡片样式"), MatterProgress(date: "2026-12-06", text: "深色模式合进了主分支")],
                                deliveries: [MatterProgress(date: "2026-12-05", text: "提了合并请求"), MatterProgress(date: "2026-12-06", text: "合了，还没发布")],
                                ended: date("2026-12-06 22:00"), stopped: "合了，还没发布", matterTitle: "给博客换主题"),
                  WeeklyProject(name: "hike-notes", root: "/Users/me/Projects/hike-notes", agents: ["Codex"], sessions: 1,
                                days: [MatterProgress(date: "2026-12-05", text: "三条路线整理成一张表")], ended: date("2026-12-05 21:35"), stopped: "等你挑一条")]
    return w
}()
let foundProjects = [AgentDiscoveredProject(root: NSHomeDirectory() + "/Projects/blog", name: "blog", agents: [AgentSessions.claudeCode], sessions: 9, last: date("2026-12-08 01:10")),
                     AgentDiscoveredProject(root: NSHomeDirectory() + "/Projects/hike-notes", name: "hike-notes", agents: [AgentSessions.codex], sessions: 3, last: date("2026-12-07 21:35")),
                     AgentDiscoveredProject(root: NSHomeDirectory() + "/Downloads-tidy", name: "Downloads-tidy", agents: [AgentSessions.codex, AgentSessions.claudeCode], sessions: 2,
                                            last: date("2026-12-06 21:09"))]
let newProject = AgentDiscoveredProject(root: NSHomeDirectory() + "/Projects/dotfiles", name: "dotfiles", agents: [AgentSessions.claudeCode], sessions: 1, last: date("2026-12-08 00:20"))

section("防再次对不上：带「其它项目的进展」的日报和周报，页面认得出那一段、每个项目；那张清单卡归进清单那组（页面不画，按元信息画）") {
    // 可有可无的两段都有（其它项目的进展、找过你的）：段落和先后就是那边定的整套
    var withInbox = rP
    withInbox.inboxScanned = true
    withInbox.inbox = [DreamInboxLine(who: "老周", at: "12-07 10:20", place: "读书会群", said: "下周的书单发群里了", need: "看一眼书单")]
    let md = DreamReportText.daily(withInbox)
    eq(DreamReportText.validate(md), [], "这份文档本身是对的")
    let secs = DailyDisplay.docSections(md, kind: .daily)
    eq(secs.compactMap(\.layout), DreamReportLayout.daily, "有这一段时：段落和先后就是那边定的整套")
    eq(DailyDisplay.docSections(DreamReportText.daily(rP), kind: .daily).compactMap(\.layout), DreamReportLayout.daily.filter { $0 != DreamReportLayout.inbox },
       "没查谁找过你的那一轮：少「找过你的」这一段，别的照旧")
    let inboxSection = secs.first { $0.layout == DreamReportLayout.inbox }
    eq(inboxSection?.count, 1, "找过你的：标题写了 1 条")
    check(inboxSection?.items.first?.title.hasPrefix("12-07 10:20 老周（读书会群）：下周的书单发群里了。等你：看一眼书单。") == true, "那一条认得出")
    eq(DailyDisplay.tier(DreamCardID.inbox), .projects, "找过你的那张卡页面也不画（这一节按元信息画）")
    // 定位入口：元信息里有找过你的才放
    var metaInbox = ReportMeta(kind: .daily, name: "2026-12-08", date: date("2026-12-08 04:00"), conversation: nil, session: nil, headline: "x", summary: "x", stats: DreamStats(), notes: [])
    eq(DailyReaderDocument(meta: metaInbox, markdown: md).jumps(meta: metaInbox, memory: false, legacyWork: false).map(\.title).contains("找过你"), false, "以前的日报（没有这一节）：不放定位入口")
    metaInbox.inbox = withInbox.inbox
    eq(DailyReaderDocument(meta: metaInbox, markdown: md).jumps(meta: metaInbox, memory: false, legacyWork: false).first?.id, DreamReportLayout.inbox.anchor, "有找过你的：定位入口排在最前")
    // 项目那一行带上等你定的
    var asking = rP.projects[0]
    asking.asks = ["什么时候合并首页那个改动"]
    var metaAsks = metaInbox
    metaAsks.projects = [asking]
    eq(DailyProjectsDisplay.rows(metaAsks).first?.asks, ["什么时候合并首页那个改动"], "项目那一行带上等你定的")
    check(DailyProjectsDisplay.rows(metaAsks).first?.searchText.contains("什么时候合并首页那个改动") == true, "搜得到")
    let ps = secs.first { $0.layout == DreamReportLayout.projects }
    eq(ps?.count, 5, "标题写了 5 个")
    eq(ps?.items.map(\.title), rP.projects.map(\.name), "每个项目认得出")
    eq(DreamReportLayout.projects.unit, "个", "论「个」")
    let cards = DreamReportCards.daily(rP)
    eq(cards.filter { ($0["id"] as? String) == DreamCardID.projects }.count, 1, "只出一张")
    eq(DailyDisplay.tier(DreamCardID.projects), .projects, "那张卡认得出（页面这一节按元信息画，那张不重复画）")
    let y = DreamCards.extract(history.conversation(recP)!)
    eq(Set(y.cards.map { DailyDisplay.tier($0.id) }), [.todo, .work, .review, .lists, .projects], "从记录里取回来的那组也认得")
    let wmd = DreamReportText.weekly(weeklyP)
    eq(DreamReportText.validate(wmd, kind: .weekly), [], "周报本身是对的")
    let wsecs = DailyDisplay.docSections(wmd, kind: .weekly)
    eq(wsecs.compactMap(\.layout), DreamReportLayout.weekly, "周报有这一段时：整套")
    eq(wsecs.first { $0.layout == DreamReportLayout.weekProjects }?.items.map(\.title), ["blog", "hike-notes"], "周报里每个项目认得出")
    check(!wmd.contains("提交：") && wmd.contains("- 交付：12/5 提了合并请求 → 12/6 合了，还没发布"), "周报写交付从哪走到哪，没有 TapKite 数的提交")
}

section("其它项目的进展：页面这一节按元信息画（名字 · 小字、做了什么、停在哪、交付、属于事项，没有按钮）；设置（默认开、第一次发现都勾上、之后新出现的标「新」不自动勾、勾选写回）") {
    let rows = DailyProjectsDisplay.rows(meta(rP, record: recP))
    eq(rows.map(\.name), ["blog", "hike-notes", "Downloads-tidy", "reading-list", "photo-sorter"], "一个项目一块，照日报的先后")
    eq(rows[0].delivery, "卡片样式在主分支上提交了；深色模式还在 dark-mode 分支上，没提交", "交付那一行")
    eq(rows[2].delivery, nil, "没写交付：不画那一行")
    eq(rows[0].matter, "blog-theme", "属于事项（能点进那件）")
    check(rows[0].cut && !rows[1].cut && rows[4].cut, "断在半路的：停在哪那一行用提醒的颜色")
    eq(rows[0].tags, "Claude Code · 2 份会话 · 12-07 20:00 – 23:32", "小字：Agent、几份会话、起止时间")
    eq(DailyProjectsDisplay.rows(meta(r1208, record: rec1208)), [], "没有这一节的日报：不画")
    eq(DailyProjectsDisplay.shownRows, 4, "默认露 4 个，其余收起")
    for on in [true, false] {
        let summary = DailyProjectsDisplay.summary(enabled: on)
        check(summary.count <= 42 && summary.filter { $0 == "。" }.count <= 2, "项目范围主说明短且不超过两句")
    }
    check(DailyProjectsDisplay.privacy.contains("只读核对所选项目") && DailyProjectsDisplay.privacy.contains("不附工具参数或输出")
          && !DailyProjectsDisplay.privacy.contains("一个字都不会"), "说清摘录和核对的范围，不承诺控制模型的所有行为")
    check(DailyProjectsDisplay.switchLabel.hasPrefix(DailyProjectsDisplay.title)
          && DailyProjectsDisplay.initialRule.contains("新增项目需手动勾选。"), "开关读出可见名，首次选择和后续规则分清")
    check(["中断", "本机路径", "分支", "在跟的事项"].allSatisfy { DailyProjectsDisplay.privacy.contains($0) }, "说明摘录中可能出现的信息及独立事项")
    check(["旧日报", "在跟的事项", "不再"].allSatisfy { DailyProjectsDisplay.off.contains($0) }, "关闭后不将历史内容和指定事项误报为停止")
    // 默认开启，用户明确关掉则不读。
    let initial = AgentSessionsConfig()
    check(initial.enabled && DailyProjectsDisplay.lists(initial), "默认开启，会自动找项目")
    check(DailyProjectsDisplay.listSubtitle(config: initial).contains("自动选择"), "未初始化时说明将自动选择")
    let off = initial.turningOff()
    eq(DailyProjectsDisplay.listSubtitle(config: off), "已关闭", "左栏小字：关着")
    let pOff = DailyProjectsDisplay.pane(config: off, discovered: foundProjects, fresh: [], calendar: sh)
    check(!pOff.enabled && !pOff.listed && pOff.projects.isEmpty && pOff.footnote == DailyProjectsDisplay.initialRule, "发现前关闭：不找、不列项目，说明打开以后会怎样")
    check(!DailyProjectsDisplay.lists(off), "发现前关闭：设置页一打开也不去读会话文件")
    // 第一次打开：找到的都勾上；去掉一个；之后新出现的标「新」、不自动勾；关了再开不动勾选
    var saved: [AgentSessionsConfig] = []
    let model = DailyAgentsModel(load: { AgentSessionsConfig() }, save: { saved.append($0) }, discover: { foundProjects }, clock: { now })
    model.apply(foundProjects)
    eq(saved.count, 1, "默认开，设置页第一次发现即保存勾选")
    check(model.fresh.isEmpty, "默认纳入的项目不标新")
    eq(model.config.projects, foundProjects.map(\.root), "第一次打开：找到的都勾上")
    eq(model.config.firstOn, now, "记下第一次打开的时间")
    model.setProject(foundProjects[1].root, false)
    check(!model.config.includes(project: foundProjects[1].root) && model.config.known.contains(foundProjects[1].root), "去掉一个：不算进来、记成见过（不再提）")
    model.apply(foundProjects + [newProject])
    eq(model.fresh, [newProject.root], "之后新出现的：标「新」")
    check(!model.config.includes(project: newProject.root) && model.config.known.contains(newProject.root), "新出现的不自动勾；列出来过就算见过")
    let pane = DailyProjectsDisplay.pane(config: model.config, discovered: model.discovered, fresh: model.fresh, calendar: sh)
    eq(pane.projects.map(\.on), [true, false, true, false], "勾选照设置")
    eq(pane.projects.map(\.isNew), [false, false, false, true], "「新」的那个")
    eq(pane.projects[0].path, "~/Projects/blog", "路径里主目录写成 ~")
    eq(pane.projects[2].detail, "Codex、Claude Code · 2 份会话 · 最近 12/6", "每个项目一行小字")
    model.setEnabled(false)
    check(!model.config.enabled, "关掉")
    check(DailyProjectsDisplay.pane(config: model.config, discovered: model.discovered, fresh: [], calendar: sh).listed, "打开过再关掉：照样列着（灰的），记得勾了哪些")
    model.setEnabled(true)
    eq(model.config.projects, [foundProjects[0].root, foundProjects[2].root], "再打开：不动勾选（新出现的也不自动勾）")
    model.setAgent(AgentSessions.codex, false)
    eq(model.config.agents, [AgentSessions.claudeCode], "去掉一种 Agent")
    let oneSource = DailyProjectsDisplay.pane(config: model.config, discovered: foundProjects, fresh: [], calendar: sh)
    eq(oneSource.projects[2].detail, "仅 Claude Code", "取消来源后不再误报混合会话总数")
    check(oneSource.projects.contains { $0.detail.contains("来源未选") }, "逐项目显示未选来源")
    eq(DailyProjectsDisplay.listSubtitle(config: model.config), "已选 2 个项目 · Claude Code", "左栏小字：几个项目、哪几种 Agent")
    eq(saved.last, model.config, "每一下都写回设置")
    let cancelled = DailyAgentsModel(load: { initial }, save: { _ in }, discover: { foundProjects }, clock: { now })
    cancelled.setEnabled(false)
    cancelled.refresh()
    check(!cancelled.discovering, "关闭时不发现项目")
    cancelled.apply(foundProjects)
    eq(cancelled.config, off, "发现途中关掉，完成回调不会再打开或勾项目")
    let savedOff = model.config.turningOff()
    let suspended = DailyProjectsDisplay.pane(config: savedOff, discovered: foundProjects, fresh: [], calendar: sh)
    check(suspended.selection.contains("已停用") && suspended.selection.contains("重新开启后生效") &&
          suspended.selection.contains("\(suspended.included) / \(suspended.projects.count)"), "停用后保留选择的含义明确")
    let restarting = DailyAgentsModel(load: { off }, save: { _ in }, discover: { [] }, clock: { now })
    restarting.setEnabled(true)
    eq(restarting.config.initialThrough, now, "关闭后首次从通用开启同样在发现前锁定范围")
    // 已打开的日报页接到后台首轮结果，不触发实际的会话发现。
    let suite = "tapkite-daily-agent-test-\(UUID().uuidString)"
    let temporary = UserDefaults(suiteName: suite)!
    AgentSessionsConfig.defaults = temporary
    defer { temporary.removePersistentDomain(forName: suite); AgentSessionsConfig.defaults = .standard }
    let shared = DailyAgentsModel.shared
    let seeded = AgentSessionsConfig.initializeForScan(foundProjects, now: now)
    eq(shared.config, seeded, "后台首先完成初始化，日报页同步拿到初始项目")
    shared.setProject(foundProjects[0].root, false)
    shared.apply(foundProjects + [newProject])
    eq(AgentSessionsConfig.load().projects, Array(foundProjects.map(\.root).dropFirst()), "后完成的设置页不覆盖范围或勾上新项目")
    let partial = DailyAgentsModel(load: { initial }, save: { _ in }, discover: { foundProjects }, clock: { now })
    partial.setAgent(AgentSessions.codex, false)
    partial.apply(foundProjects)
    eq(partial.config.projects, [foundProjects[0].root, foundProjects[2].root], "初次发现途中关闭 Codex，只勾 Claude Code 也有会话的项目")
    // 勾上了、这 14 天没有会话的：照样列出来（能去掉）
    var c = model.config; c.projects.append("/Users/me/old-site")
    eq(DailyProjectsDisplay.pane(config: c, discovered: foundProjects, fresh: [], calendar: sh).projects.last?.detail, "近 14 天没有会话", "勾上了但最近没会话的也列着")
}

/// 整窗离线验收也用这套样例。只写新目录，不触碰正在使用的对话、事项和设置。
/// 指定 DAILY_PAGE_EXPORT_SAMPLE_DIR 后，把 AgentMemory.root 指向导出的目录；
/// History(dir:) 使用其中的 extra/History。读回时继续注入隔离的配置和假 driver。
if let path = ProcessInfo.processInfo.environment["DAILY_PAGE_EXPORT_SAMPLE_DIR"], !path.isEmpty {
    section("导出隔离的整窗样例并从 History / ReportStore 读回") {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else {
                check(false, "请用新目录导出，避免覆盖已有文件")
                return
            }
            try fm.copyItem(at: matterDir, to: root.appendingPathComponent("matters"))
            let out = ReportStore(root: root)
            for listing in reports.list() {
                let m = listing.meta
                if m.name == rP.name {
                    _ = out.save(markdown: DreamReportText.daily(rP), meta: meta(rP, record: recP))
                } else if m.kind == .weekly {
                    _ = out.save(markdown: DreamReportText.weekly(weeklyP), meta: weeklyMeta)
                } else {
                    _ = out.save(markdown: try String(contentsOf: listing.markdownURL, encoding: .utf8), meta: m)
                }
            }
            let dir = root.appendingPathComponent("extra/History", isDirectory: true)
            let conv = dir.appendingPathComponent("conversations", isDirectory: true)
            try fm.createDirectory(at: conv, withIntermediateDirectories: true)
            let dates: [(UUID, String)] = [
                (recP, "2026-12-08 04:12"), (rec1207, "2026-12-07 04:08"),
                (blogTalk, "2026-12-06 21:30"), (convBlog, "2026-12-07 20:40"),
                (convDownloads, "2026-12-07 10:05"), (convPhotos, "2026-12-07 22:15"),
                (convHike, "2026-12-05 19:40"), (convCoffee, "2026-12-07 07:20"),
                (convBalcony, "2026-12-05 18:00"), (convTranslate, "2026-12-07 15:10")
            ]
            for (id, time) in dates {
                guard var record = history.conversation(id) else { check(false, "缺少样例记录"); continue }
                record.started = date(time)
                for i in record.turns.indices { record.turns[i].date = record.started.addingTimeInterval(Double(i)) }
                record.updated = record.turns.last?.date ?? record.started
                if id == rec1207 { record.turns[1].raw = dreamAnswer(r1207, extraCards: DreamWeekly.cards(weeklyP)) }
                try ReportStore.encoder.encode(record).write(to: conv.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
            }
            let stored = History(dir: dir)
            eq(stored.conversations.count, dates.count, "仅导出样例指定的对话，不带测试操作产生的中间记录")
            eq(out.list().count, 10, "九份日报和一份周报")
            eq(MatterStore(dir: root.appendingPathComponent("matters")).list().count, 5, "五件事项")
            eq(out.meta(.daily, rP.name)?.projects?.count, 5, "最新日报五个项目")
            eq(stored.conversation(recP)?.turns.count, 2, "最新日报可从同一份记录回放")
        } catch {
            check(false, "整窗测试数据导出失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 7. 离屏渲染

/// 主窗口 1060×680 时右页占 858×680；880 宽时右页 714，另保留 580×468 极窄样例。
func render<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) -> Bool {
    let v = view
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(DS.Color.accent)
        .environment(\.colorScheme, dark ? .dark : .light)
        // 不在窗口里没有显示刷新，动效走不动（淡入的卡片一直是透明的）：直接跳到终点
        .transaction { $0.disablesAnimations = true; $0.animation = nil }
    let host = NSHostingView(rootView: v)
    host.frame = CGRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    for _ in 0..<8 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    }
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
    host.cacheDisplay(in: host.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: url)) != nil
}

section("点了「不用了」：整张卡画成取消了的样子（只认 tapkite://dismiss/ 了结的；「再跑一次」「停用」那种了结、「已交给 Agent」都不算）；撤销了回到原样") {
    let blog = DreamCardID.todo(convBlog)
    let card = DreamCards.extract(history.conversation(rec1208)!).cards.first { $0.id == blog }!
    let acts = card.actions.enumerated().map { ("a\($0.offset)", $0.element) }
    let k = "a\(card.actions.count - 1)"
    eq(card.actions.last?.title, "不用了", "最后一个是「不用了」")
    let st = AICardState()
    check(!AICardView.dismissed(acts, st), "没点过：照常")
    st.links[k] = AICardLinkMark(kind: .settled, line: "不再提醒", undo: AICardProtocol.undismissLink(convBlog))
    check(AICardView.dismissed(acts, st), "点了「不用了」：整张卡取消了的样子")
    st.links[k] = AICardLinkMark(kind: .failed, line: "没记下")
    check(!AICardView.dismissed(acts, st), "「不用了」没办成：照常（按钮还能再点）")
    st.links[k] = nil
    check(!AICardView.dismissed(acts, st), "撤销了（链接的记号去掉）：回到原样")
    // 别的了结：自动任务卡上「再跑一次」→「已开始重跑」也是了结这件，但不是取消
    let rerun = AICardAction(title: "再跑一次", kind: .open, style: .primary, url: "tapkite://task-rerun/x")
    let other = AICardState(); other.links["a0"] = AICardLinkMark(kind: .settled, line: "已开始重跑")
    check(!AICardView.dismissed([("a0", rerun)], other), "「再跑一次」了结的：不画成取消")
    // 「接着办」交出去了：kind 是 done（不了结），不是取消
    let photos = DreamCards.extract(history.conversation(rec1208)!).cards.first { $0.id == DreamCardID.todo(convPhotos) }!
    let handed = AICardState(); handed.links["a0"] = AICardLinkMark(kind: .done, line: "已在原对话中继续")
    check(!AICardView.dismissed(photos.actions.enumerated().map { ("a\($0.offset)", $0.element) }, handed), "「已交给 Agent」：在办，不是取消")
    // 清单的一行同样认（rN:M 的键）
    let row = AICardState(); row.links["r2:1"] = AICardLinkMark(kind: .settled, line: "不再提醒")
    check(AICardView.dismissed([("r2:0", AICardAction(title: "接着办", kind: .open, style: .primary, url: AICardProtocol.resumeLink(convPhotos))),
                                ("r2:1", AICardAction(title: "不用了", kind: .open, style: .tertiary, url: AICardProtocol.dismissLink(convPhotos)))], row),
          "清单里点了「不用了」的那一行也是")
}

/// 页面开着（或者设置窗口关着、这一页还活着）的时候外面出了新日报：页面什么时候重读
final class ReloadDream: ObservableObject { @Published var dream = DailyPageDream() }
struct ReloadHost: View {
    @ObservedObject var box: ReloadDream
    let store: DailyStore
    let nav: DailyPageNavigator
    let agents = DailyAgentsModel(load: { AgentSessionsConfig().turningOff() }, save: { _ in }, discover: { [] })
    var body: some View { DailyPage(store: store, dream: box.dream, navigator: nav, agents: agents) }
}

section("概览刷新在途时打开刚生成的日报，过期清单不能改选旧报告") {
    _ = NSApplication.shared
    let root = tmpRoot.appendingPathComponent("reload-while-opening", isDirectory: true)
    let reports = ReportStore(root: root)
    func save(_ name: String) {
        let report = smallReport(name, "\(name) 04:10", headline: "这一天的", todo: 0, done: 1)
        _ = reports.save(markdown: "# 日报 · \(name)\n", meta: meta(report, record: nil))
    }
    let old = "2026-12-10", new = "2026-12-11"
    save(old)
    // loadDismissed 在文件枚举后运行，让两份不同的真实快照停在回到主线程之前。
    let captured = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    let resume = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    defer { resume.forEach { $0.signal() } }
    var step = 0  // 仅 DailyStore 的串行读取队列访问
    let store = DailyStore(reports: reports, matters: MatterStore(dir: root.appendingPathComponent("matters")), dismissed: {
        let n = step
        step += 1
        if captured.indices.contains(n) {
            captured[n].signal()
            _ = resume[n].wait(timeout: .now() + 5)
        }
        return []
    }, seen: (load: { [] }, save: { _ in }))
    store.reload()
    guard captured[0].wait(timeout: .now() + 3) == .success else { check(false, "未读到旧清单"); return }
    save(new)
    let nav = DailyPageNavigator()
    let target = DailySelection.report(.daily, new)
    nav.target = DailyTarget(selection: target)
    let host = NSHostingView(rootView: ReloadHost(box: ReloadDream(), store: store, nav: nav).frame(width: 720, height: 588))
    host.frame = CGRect(x: 0, y: 0, width: 720, height: 588)
    func waitUntil(_ ready: () -> Bool) {
        let end = Date().addingTimeInterval(3)
        while !ready() && Date() < end { host.layoutSubtreeIfNeeded(); spin(0.015) }
    }
    waitUntil { nav.target == nil && nav.route.selection == target }
    check(nav.target == nil && nav.route.selection == target, "进入日报页时已取得指定目标")
    resume[0].signal()
    var queued = false
    waitUntil { queued = captured[1].wait(timeout: .now()) == .success; return queued }
    check(queued, "切入日报触发了补读")
    host.layoutSubtreeIfNeeded()
    spin(0.15)
    eq(nav.route.selection, target, "不在补读间隙跳回旧日报")
    check(!store.seen.contains(old), "不误标旧日报为已读")
    resume[1].signal()
    waitUntil { store.reloadCount > 0 }
    host.layoutSubtreeIfNeeded()
    spin(0.15)
    eq(store.reports.map(\.name), [new, old], "最后一轮读到了两份归档")
    eq(nav.route.selection, target, "重读结束仍为点击的那份")
    eq(store.seen, Set([new]), "只标记实际打开的日报")
    eq(store.reloadCount, 1, "只发布一次有效刷新")
}

section("新日报出来以后页面重读：收尾时「不在跑了」先到、日报后落盘（12-11 那份没出现在设置页的原因），凭「又出了一份」、跳过来、上次整理的时间变了重读") {
    _ = NSApplication.shared
    let root = tmpRoot.appendingPathComponent("reload", isDirectory: true)
    let rs = ReportStore(root: root)
    func save(_ name: String) { _ = rs.save(markdown: "# 日报 · \(name)\n", meta: meta(smallReport(name, "\(name) 04:10", headline: "这一天的", todo: 0, done: 1), record: nil)) }
    save("2026-12-10")
    let store = DailyStore(reports: rs, matters: MatterStore(dir: root.appendingPathComponent("matters")), live: true, seen: (load: { [] }, save: { _ in }))
    let box = ReloadDream(), nav = DailyPageNavigator()
    let host = NSHostingView(rootView: ReloadHost(box: box, store: store, nav: nav).frame(width: 720, height: 588))
    host.frame = CGRect(x: 0, y: 0, width: 720, height: 588)
    func settle() { for _ in 0..<8 { host.layoutSubtreeIfNeeded(); spin(0.1) } }
    func names() -> [String] { store.reports.map(\.name) }
    settle()
    eq(names(), ["2026-12-10"], "打开时读一遍")
    // 整理收尾：先标成不在跑（页面这时候重读），日报过一会儿才落盘
    box.dream.running = true; settle()
    box.dream.running = false; settle()
    save("2026-12-11"); settle()
    eq(names(), ["2026-12-10"], "只看「不在跑了」：读早了，新日报不在列表里（所以不能只靠它）")
    box.dream.revision += 1; settle()
    eq(names(), ["2026-12-11", "2026-12-10"], "「又出了一份」：重读，新日报在了")
    // 从卡片上点「打开日报」跳过来：要看的那一份是刚出的，先重读
    save("2026-12-12")
    nav.target = DailyTarget(selection: .report(.daily, "2026-12-12")); settle()
    eq(names().first, "2026-12-12", "跳过来：重读，要看的那一份在列表里")
    check(nav.target == nil, "跳过来的那一下取走了")
    // 不开会话的那种整理不动 running：凭上次整理的时间变了重读
    save("2026-12-13")
    box.dream.lastRun = date("2026-12-13 04:10"); settle()
    eq(names().first, "2026-12-13", "上次整理的时间变了：重读")
    save("2026-12-14")
    nav.openLatestDaily(); settle()
    check(!nav.latestDailyRequested && nav.route.selection == .report(.daily, "2026-12-14"), "查看日报先重读再选最新，不能留在旧书签")
    nav.target = DailyTarget(selection: .report(.daily, "2026-12-10")); settle()
    eq(nav.route.selection, .report(.daily, "2026-12-10"), "明确指定旧日报仍能选择")
    nav.openLatestDaily(); settle()
    eq(nav.route.selection, .report(.daily, "2026-12-14"), "存档未变也消费查看最新日报请求")
}

section("原生阅读器的分栏、返回、项目定位和文档安全") {
    let g = DailyDisplay.groups(reports: allReports, matters: allMatters, unread: "2026-12-08", dismissed: [], calendar: sh)
    eq(DailyTab.allCases.map { $0.count(g) }, [4, 9, 1], "未办完含搁置，报告包括较早日期")
    var route = DailyRoute()
    let d = DailySelection.report(.daily, "2026-12-07")
    let w = DailySelection.report(.weekly, "2026-W49")
    route.open(d)
    route.open(.matter("blog-theme"), fromReport: true)
    eq(route.previousReport, d, "从阅读器打开事项可返回")
    route.switchTo(.weekly, groups: g, exists: { _ in true })
    eq(route.selection, w, "初次周报")
    eq(route.previousReport, nil, "主动换栏不保留跨栏返回")
    route.switchTo(.daily, groups: g, exists: { _ in true })
    eq(route.selection, d, "日报书签记住旧日报")
    route.switchTo(.daily, groups: g, exists: { _ in false })
    eq(route.selection, .report(.daily, "2026-12-08"), "原书签已删除回到同栏最新")
    route.open(.matter("blog-theme"))
    route.openLatestDaily([weeklyMeta])
    check(route.tab == .daily && route.selection == nil && route.explicitTab, "无日报时保持日报空态，不跳到周报或事项")
    route.openLatestDaily(allReports)
    eq(route.selection, .report(.daily, "2026-12-08"), "从其它标签查看最新日报")
    let m = meta(rP, record: recP)
    let doc = DailyReaderDocument(meta: m, markdown: DreamReportText.daily(rP))
    eq(doc.jumps(meta: m, memory: true, legacyWork: false).map(\.title), ["工作", "办完了", "项目", "记忆改动"], "当天仅非空入口")
    eq(doc.projects.count, rP.projects.count, "首层索引全部项目")
    eq(DailyDisplay.readerTitle(m, calendar: sh), "12月8日 整理", "报告头使用整理日")
    eq(DailyDisplay.workHeading(m, now: now, calendar: sh), "12月7日做了什么", "跨日整理使用工作日期，待办引用不参与")
    eq(DailyDisplay.workHeading(m, now: date("2026-12-07 10:00"), calendar: sh), "今天做了什么", "仅在工作当日显示今天")
    var mixed = m
    mixed.name = "2026-12-08-2"
    mixed.replaced = "2026-12-08"
    mixed.work?[0].conversations[0].updated = date("2026-12-08 00:09")
    eq(DailyDisplay.readerTitle(mixed, calendar: sh), "12月8日 重新整理 · 第 2 份", "替换与同日份次可辨")
    eq(DailyDisplay.workHeading(mixed, now: now, calendar: sh), "12/7–12/8 做了什么", "开始与最后活跃日期覆盖跨日对话")
    eq(DailyDisplay.workHeading(mixed, now: date("2027-01-02"), calendar: sh), "2026/12/7–2026/12/8 做了什么", "跨年回看保留年份")
    let grouped = DailyDisplay.workGroups(mixed, matters: [], calendar: sh, exists: { _ in true }) ?? []
    eq(grouped.first?.rows.first?.day, "12/7–12/8", "跨日工作标注覆盖日期，不显示时分")
    eq(grouped.last?.rows.last?.day, "12/7", "同份日报混有不同工作日时，行尾只显示必要日期")
    mixed.work = nil
    eq(DailyDisplay.workHeading(mixed, now: now, calendar: sh), "工作回顾", "缺少工作时间不推断工作日")
    check(doc.projects.allSatisfy { $0.summaryTime.isEmpty && $0.sourceDetail.contains($0.at) }, "日报项目同时收起日期和时分，详情保留来源和时段")
    eq(doc.projects[0].sourceDetail, "Claude Code · 2 份会话 · 12月7日 20:00 – 23:32", "展开后项目时间与工作来源用相同的日期格式")
    var old = doc.projects[0]
    old.tags = ""
    eq(old.sourceDetail, "12/7 23:32", "缺少来源时保留原日期和时刻")

    check(doc.projects.first?.searchText.contains("没提交") == true, "检索涵盖交付")
    check(!doc.projects.map(\.searchText).joined().contains("/Users/"), "检索文本不额外索引项目根路径")
    let chapters = ["projects": CGRect(x: 0, y: -122, width: 410, height: 209),
                    "memory": CGRect(x: 0, y: 106, width: 410, height: 143)]
    eq(DailyReaderDocument.activeSection(chapters, viewport: 395, end: 600), "projects", "中途跟随上沿章节")
    eq(DailyReaderDocument.activeSection(chapters, viewport: 395, end: 395), "memory", "最底部短章节仍能定位")
    eq(DailyReaderDocument.activeSection(chapters, viewport: 60, end: 395), "projects", "未显示的章节不高亮")
    var empty = m
    empty.projects = nil
    empty.done = []
    empty.work = nil
    let fallback = DailyReaderDocument(meta: empty, markdown: nil)
    eq(fallback.jumps(meta: empty, memory: false, legacyWork: false), [], "没有内容的顶部导航收起")
    eq(fallback.jumps(meta: empty, memory: false, legacyWork: true).map(\.id), [DreamReportLayout.today.anchor], "旧格式仍能定位真实卡片")
    check(fallback.exclusionNotice == nil && doc.exclusionNotice == nil && MemoryDream.projectExclusionNotice(0) == nil,
          "旧报告、无排除计数的普通日报不提示")
    var activity = AgentActivity(since: now.addingTimeInterval(-86_400), until: now)
    activity.stats.excluded[AgentScanStats.unverifiedProject] = 2
    empty.unverifiedProjectSessions = 2
    let omitted = DailyReaderDocument(meta: empty, markdown: nil)
    eq(omitted.jumps(meta: empty, memory: false, legacyWork: false).map(\.id), [DreamReportLayout.projects.anchor], "只有忽略原因也可直接定位")
    let reason = omitted.exclusionNotice ?? ""
    check(reason.contains("2 份会话") && reason.contains("不同项目") && !reason.contains("/") &&
          MemoryDream.projectNotes(activity).filter { $0 == reason }.count == 1, "归属不明的计数只说一次，不带路径，与明细相同")
    check(MemoryDream.projectLogLine(activity).contains("未计入 2 份"), "摘要日志给出匿名统计")
    let packed = try? JSONEncoder().encode(empty)
    let decoded = packed.flatMap { try? JSONDecoder().decode(ReportMeta.self, from: $0) }
    eq(decoded?.unverifiedProjectSessions, 2, "保存后仍能核对排除数")
    let raw = DreamReportText.weekly(weeklyP)
    let weeklyDoc = DailyReaderDocument(meta: weeklyMeta, markdown: raw)
    eq(weeklyDoc.jumps(meta: weeklyMeta, memory: true, legacyWork: false).map(\.title), ["办完了", "项目"], "周报只显示周报入口")
    eq(weeklyDoc.projects, DailyProjectsDisplay.rows(weeklyMeta, markdown: raw), "搜索和阅读器同序")
    eq(weeklyDoc.projects.map(\.name), ["blog", "hike-notes"], "两个来源项目")
    eq(weeklyDoc.projects.map(\.summaryTime), ["活跃 2 天", "活跃 1 天"], "周报摘要保留活跃天数")
    eq(weeklyDoc.projects.first?.days.map(\.label), ["12/5", "12/6"], "多日按天索引")
    eq(weeklyDoc.projects.last?.days.map(\.text), ["三条路线整理成一张表"], "单日简写")
    eq(weeklyDoc.projects.first?.delivery, "12/5 提了合并请求 → 12/6 合了，还没发布", "多日交付不改写")
    eq(weeklyDoc.projects.last?.stopped, "等你挑一条", "周报未交付项目停留位置")
    eq(weeklyDoc.projects.first?.matter, nil, "同名不可猜测事项 ID")
    eq(weeklyDoc.projects.first?.matterTitle, "给博客换主题", "存档保留原名")
    eq(weeklyDoc.weekMatters.map(\.target), [.matter("blog-theme"), .matter("weekend-hike")], "周报事项由路径与链接双重确认")
    eq(weeklyDoc.weekMatters.last?.summary, "找了两条路线；还没定。", "读取周末现状原文")
    eq(weeklyDoc.weekDailies.map(\.target), [.report(.daily, "2026-12-05"), .report(.daily, "2026-12-06")], "周报关联日报")
    let tampered = raw.replacingOccurrences(of: "tapkite://matter-chat/blog-theme", with: "tapkite://matter-chat/downloads")
        .replacingOccurrences(of: "daily/2026-12-06.md", with: "daily/../matters/2026-12-06.md")
    let changed = DailyReaderDocument(meta: weeklyMeta, markdown: tampered)
    eq(changed.weekMatters.first?.target, nil, "标题路径和链接的事项 ID 不同，禁用跳转")
    eq(changed.weekDailies.count, 1, "路径回退不生成导航")
    eq(weeklyDoc.weeklyPreview.last?.text, "约朋友周末去爬山：在等：朋友回消息 · 上次进展 12/5", "卡住原因采用本周存档")
    check(weeklyDoc.weeklyLead.first?.text.contains("周初") == true, "精简现状仍保存摘要原文")
    eq(weeklyDoc.weekMatters.first?.summary, "下一步 · 选一套配色", "最大变化已显示现状，事项行展示明确下一步")
    check(weeklyDoc.allowsCardLink(AICardProtocol.matterChatLink("blog-theme"), meta: weeklyMeta,
                                   matters: allMatters, exists: { _ in true }), "有稳定关联的讨论入口允许打开")
    check(!changed.allowsCardLink(AICardProtocol.matterChatLink("downloads"), meta: weeklyMeta,
                                  matters: allMatters, exists: { _ in true }), "改写的讨论入口不会开启无关事项对话")
    for raw in [AICardProtocol.dismissLink(convBlog), AICardProtocol.undismissLink(convBlog),
                "tapkite://task-rerun/a", "file:///Users/me/Downloads/x", "tapkite://matter-chat/../../x"] {
        check(!doc.allowsCardLink(raw, meta: m, matters: allMatters, exists: { _ in true }), "正文不能启动额外操作")
    }
    check(!doc.allowsCardLink(AICardProtocol.conversationLink(convBlog), meta: m,
                             matters: allMatters, exists: { _ in false }), "已删除的会话无可执行入口")
    let byDay = DailyDisplay.progressReports("blog-theme", reports: allReports)
    eq(byDay["2026-12-06"]?.name, "2026-12-06", "事项进度关联同一日报的稳定 ID")
    eq(byDay["2026-12-03"], nil, "同日期但无关联 ID，隐藏入口")
    var duplicate = m
    duplicate.name = "2026-12-08-2"
    eq(DailyDisplay.progressReports("blog-theme", reports: [m, duplicate])["2026-12-08"], nil, "同日多份有关日报不推测是哪一份")
    eq(DailyDisplay.progressReports("unrelated", reports: [m]), [:], "事项不存在时不生成入口")
    for name in ["../2026-12-06", "2026-12-06#todo", "2026-12-06/../../secret", "2026-W49"] {
        check(!DailyDisplay.validReport(.daily, name), "恶意或异类报告文件名不可用 \(name)")
    }
    eq(DailyReportText.stamp("07-01 20:30 原文"), "7月1日 20:30 原文", "显示时间")
    eq(DailyReportText.stamp("未记录时间"), "未记录时间", "旧值原样保留")
}

section("同一份存档的六件待办、完整对话 ID、忽略与撤销") {
    let copy = history.startConversation(agent: "Claude Code", app: "TapKite 测试", scene: nil, fieldText: nil, question: "测试日报")!
    history.appendTurn(copy, history.conversation(recP)!.turns[1])
    let links = FakeLinks(), driver = FakeDriver()
    let m = meta(rP, record: copy)
    let doc = DailyReaderDocument(meta: m, markdown: DreamReportText.daily(rP))
    let reading = DailyReading()
    var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { driver })
    src.linkPerform = links.perform
    let model = DailyRecordModel(meta: m, source: src)
    func items() -> [DailyAgendaItem] {
        DailyAgendaItem.items(model: model, matters: allMatters, document: doc.todo, dismissed: [], reading: reading)
    }
    let original = items()
    eq(original.map { $0.line.title }, m.todo.map(\.title), "完整保留所有标题")
    eq(original.compactMap(\.card).count, 4, "其中四件有操作卡")
    check(original[4].quote?.contains("手冲") == true, "无卡待办可从匹配的原文呈现引文")
    guard let first = original.first, let card = first.card else { check(false, "没有首张卡"); return }
    let forged = UUID(uuidString: convBlog.uuidString.prefix(8) + "-9999-4000-8888-123456789abc")!
    eq(DreamCardID.todo(convBlog), DreamCardID.todo(forged), "测试两个标识的短前缀确实相同")
    check(DailyAgendaItem.matching(card, conversation: forged) == nil, "短 ID 撞车时拒绝关联")
    check(first.closed == nil, "有待确认卡时可操作")
    for _ in 0..<2 {
        check(model.set?.press(card.id, key: "a1", action: card.actions[1]) == true, "可以忽略")
        eq(items().first?.closed, "已忽略", "状态立即成为已忽略")
        let undo = AICardAction(title: "撤销", kind: .open, url: AICardProtocol.undismissLink(convBlog), tapkite: .undoLink)
        check(model.set?.press(card.id, key: "a1", action: undo) == true, "可以撤销")
        reading.dismissals[convBlog] = false
        eq(items().first?.closed, nil, "撤销恢复可操作")
    }
    check(driver.sends.isEmpty, "忽略与撤销绝不发给 Agent")
}

section("听写草稿属于对应文档，取消和清空拒收晚到结果") {
    let nav = DailyPageNavigator()
    let date = DailySelection.report(.daily, "2026-12-08")
    let first = nav.reading(date, conversation: rec1208)
    first.draft = "只给第一份报告"
    let renewed = nav.reading(date, conversation: rec1207)
    check(renewed !== first && renewed.draft.isEmpty && nav.reading(date, conversation: rec1208).draft == first.draft,
          "同一天重新生成新记录，旧稿留在原记录")
    check(first.prepareSend(to: rec1207, timeout: 1, refused: {}) == nil, "即使读取状态过期也不能把旧稿交给同名新会话")
    check(renewed !== nav.reading(.report(.weekly, "2026-W49"), conversation: rec1207),
          "日报和周报即使共用一次会话，也各自保留草稿和阅读进度")
    let a = nav.reading(.report(.daily, "2026-12-08"))
    let b = nav.reading(.report(.weekly, "2026-W49"))
    var begin = 0, cancel = 0
    var done: ((Result<String, Error>) -> Void)?
    let voice: DailyReading.BeginVoice = { callback in
        begin += 1
        done = callback
        return { cancel += 1 }
    }
    a.draft = "原草稿"
    a.begin(voice)
    a.begin(voice)
    eq(begin, 1, "聆听时重复触发只启动一次")
    let late = done
    a.cancelVoice()
    a.cancelVoice()
    eq(cancel, 1, "重复取消只回收一次")
    check(a.voiceError == nil, "主动取消不报中断")
    a.begin(voice)
    late?(.success("上一段"))
    spin(0.04)
    check(a.listening && a.draft == "原草稿", "上一段晚到时继续聆听新一段")
    done?(.success("  第二段  "))
    spin(0.04)
    check(!a.listening && a.draft == "原草稿 第二段", "追加到可编辑草稿")
    eq(b.draft, "", "不写到另一份报告")
    a.begin { complete in
        complete(.failure(NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "麦克风权限未开启"])))
        return nil
    }
    spin(0.04)
    eq(a.voiceError, "麦克风权限未开启", "同步返回具体权限原因")
    a.begin { _ in nil }
    spin(0.04)
    check(!a.listening && a.voiceError != nil, "桥接无法启动时恢复按钮")
    b.draft = "周报草稿"
    b.begin(voice)
    let beforeSearch = done
    nav.cancelVoice()
    nav.cancelVoice()
    check(!b.listening && cancel == 2, "被搜索或最小化遮住时立即结束听写，重复通知只回收一次")
    beforeSearch?(.success("搜索期间不再转写"))
    spin(0.04)
    check(a.draft == "原草稿 第二段" && b.draft == "周报草稿", "中断听写保留每份文档的已有草稿并拒收晚到结果")
    eq(b.voiceError, "听写已中断，未填入本次内容", "只有发生中断的报告显示提醒")
    check(a.voiceError != b.voiceError, "不改动其它报告已有的错误")
    b.begin(voice)
    check(b.listening && b.voiceError == nil, "重新听写清除中断提示")
    nav.clearDrafts()
    done?(.success("离开后不应再出现"))
    spin(0.04)
    check(a.draft.isEmpty && b.draft.isEmpty && a.voiceError == nil && !b.listening, "关闭窗口取消并移除草稿和错误")
    eq(cancel, 3, "关闭时回收正在听写的会话")
}

/// 显示器休眠时，RunLoop 仍接收操作，但 SwiftUI 滚动动画没有帧可推进。
/// 只在没有显示刷新时为离屏交互窗口启用「减少动态效果」，不改系统设置。
private final class TestDisplayFrames: NSObject {
    private var ticks = 0
    @objc private func frame() { ticks += 1 }

    func available() -> Bool {
        guard let screen = NSScreen.main else {
            print("离屏交互 · 无可用显示器 · 减少动态效果")
            return false
        }
        let link = screen.displayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        spin(0.3)
        print("离屏交互 · 显示刷新 \(ticks) 帧 · \(ticks == 0 ? "减少动态效果" : "沿用当前动画设置")")
        return ticks > 0
    }
}

/// 在禁止激活、透明且位于屏外的本进程窗口里点击真实控件。绝不向系统事件队列或其它窗口发事件。
func exerciseReader(store: DailyStore, model: DailyAgentsModel, dir: URL, compact: Bool = false) {
    let daily = DailySelection.report(.daily, "2026-12-08"), week = DailySelection.report(.weekly, "2026-W49")
    let matter = DailySelection.matter("blog-theme")
    let nav = DailyPageNavigator(), driver = FakeDriver(), links = FakeLinks()
    let reading = nav.reading(daily, conversation: store.meta(.daily, "2026-12-08")?.conversation), story = nav.reading(matter)
    let weekReading = nav.reading(week, conversation: store.meta(.weekly, "2026-W49")?.conversation)
    var voiceCompletion: ((Result<String, Error>) -> Void)?
    var cancelled = 0, settings = 0
    var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { driver })
    src.linkPerform = links.perform
    let actions = DailyPageActions(source: src, openLocal: { _, _ in }, revealInFinder: { _ in }, openURL: { _ in },
                                   openProjectSettings: { settings += 1 }, beginVoice: { f in
        voiceCompletion = f
        return { cancelled += 1 }
    })
    let page = DailyPage(store: store, dream: dreamOn, actions: actions, navigator: nav, selection: daily,
                         unread: "2026-12-08", clock: { now }, calendar: sh, agents: model)
    let size = compact ? CGSize(width: 714, height: 600) : CGSize(width: 858, height: 680)
    let dark = ProcessInfo.processInfo.environment["DAILY_PAGE_INTERACTION_DARK"] == "1"
    let hasFrames = TestDisplayFrames().available()
    let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height)
        .transformEnvironment(\._accessibilityReduceMotion) { if !hasFrames { $0 = true } }
        .tint(DS.Color.accent).environment(\.colorScheme, dark ? .dark : .light))
    let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    host.frame = CGRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    panel.alphaValue = 0
    panel.contentView = host
    panel.orderBack(nil)
    defer { panel.orderOut(nil); panel.contentView = nil }
    let clock = ProcessInfo.processInfo
    let start = clock.systemUptime
    var trace = ["name,uptime_s,elapsed_s,scroll_pt,work_expanded,projects_expanded"]
    func snapshot(_ name: String) {
        host.layoutSubtreeIfNeeded()
        let t = clock.systemUptime
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { check(false, "离屏缓存不可用"); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        trace.append("\(name),\(t),\(t - start),\(reading.scroll.y),\(reading.work.count),\(reading.projects.count)")
        guard let png = rep.representation(using: .png, properties: [:]) else { check(false, "PNG 编码失败"); return }
        check((try? png.write(to: dir.appendingPathComponent(name + ".png"))) != nil, "保存 \(name)")
    }
    func click(_ x: CGFloat, _ y: CGFloat, frames: String? = nil) {
        let position = CGPoint(x: x, y: size.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: position, modifierFlags: [], timestamp: clock.systemUptime,
                                                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                pressure: type == .leftMouseDown ? 1 : 0), event.window === panel else {
                check(false, "跳过非本进程窗口事件"); return
            }
            NSApp.sendEvent(event)
            if type == .leftMouseDown { spin(0.025) }
        }
        if let prefix = frames {
            for i in 0..<4 {
                spin(0.012)
                snapshot("\(prefix)-\(i)")
            }
        }
        spin(0.23)
    }
    host.layoutSubtreeIfNeeded()
    spin(0.4)
    snapshot("01-start")
    eq(nav.route.selection, daily, "打开日报")
    check(!reading.agendaExpanded, "首屏压缩待办，默认直接展示工作结果")
    click(compact ? 373 : 407, 187)
    check(reading.agendaExpanded, "打开当前待办")
    snapshot("01a-agenda")
    func titleButtons(_ node: NSView) -> [DailyTitleButton.Control] {
        if let button = node as? DailyTitleButton.Control { return [button] }
        return node.subviews.flatMap(titleButtons)
    }
    func button(_ index: Int) -> DailyTitleButton.Control? {
        titleButtons(host).first { $0.tag == index && $0.window === panel }
    }
    func move(_ right: Bool, target: Int) {
        let chars = right ? "\u{f703}" : "\u{f702}"
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                            timestamp: clock.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                            characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                                            keyCode: right ? 124 : 123), event.window === panel,
              let responder = panel.firstResponder as? DailyTitleButton.Control else {
            check(false, "标题按钮缺键盘焦点"); return
        }
        responder.keyDown(with: event)
        spin(0.12)
        eq(reading.topic, target, "方向键到第 \(target + 1) 件")
        if let current = button(target), let clip = current.enclosingScrollView?.contentView {
            let bounds = current.convert(current.bounds, to: clip)
            print("键盘 目标=\(target) 焦点=\(panel.firstResponder === current) 视口=\(clip.bounds.minX)…\(clip.bounds.maxX) 按钮=\(bounds.minX)…\(bounds.maxX) AX=\(current.accessibilityLabel() ?? "")")
            check(panel.firstResponder === current, "切换后键盘焦点跟随")
            check(bounds.minX >= clip.bounds.minX - 1 && bounds.maxX <= clip.bounds.maxX + 1, "切换后所选标题完整进入视口")
        } else { check(false, "目标按钮不存在") }
    }
    eq(titleButtons(host).map(\.tag).sorted(), Array(0..<rP.todo.count), "每件只有一个实际标题按钮")
    check(reading.scroll.moreBelow, "正文下方仍有内容，滚动探针激活渐隐")
    let titles = titleButtons(host)
    check(Set(titles.map { $0.bounds.width }).count == 1, "溢出时每件分到等宽位置")
    check(titles.contains { $0.attributedTitle.string.hasSuffix("…") }, "超长题目可见尾部省略")
    for control in titles {
        eq(control.toolTip, rP.todo[control.tag].title, "悬停读取第 \(control.tag + 1) 件全文")
        check(control.attributedTitle.size().width <= control.bounds.width - 17.5, "第 \(control.tag + 1) 件文字没有越过左右边距")
    }
    for i in rP.todo.indices {
        eq(button(i)?.accessibilityLabel(), rP.todo[i].title, "辅助功能读取第 \(i + 1) 件完整标题")
        eq(button(i)?.accessibilityRole(), .button, "辅助功能识别按钮")
    }
    check(button(1)?.accessibilityPerformPress() == true, "辅助功能直接选择第二个待办")
    spin(0.13)
    eq(reading.topic, 1, "原生按钮切换待办")
    snapshot("02-second")
    if compact {
        guard let strip = button(1)?.enclosingScrollView,
              let first = button(0), let second = button(1),
              let body = strip.enclosingScrollView else {
            check(false, "小窗必须提供可滚动的标题行和正文"); return
        }
        check(abs(strip.contentView.bounds.width - first.bounds.width - second.bounds.width - 5) <= 1,
              "小窗扣除全部菜单后显示两个整格")
        for target in 2..<rP.todo.count { move(true, target: target) }
        snapshot("03-last")
        for target in (0..<rP.todo.count - 1).reversed() { move(false, target: target) }
        snapshot("04-first")
        let clip = body.contentView
        clip.scroll(to: CGPoint(x: 0, y: max(0, clip.documentRect.maxY - clip.bounds.height)))
        body.reflectScrolledClipView(clip)
        spin(0.28)
        check(reading.scroll.y > 200 && !reading.scroll.moreBelow, "正文滚到末尾，撤下短渐隐")
        snapshot("05-bottom")
        clip.scroll(to: .zero)
        body.reflectScrolledClipView(clip)
        spin(0.26)
        check(reading.scroll.y < 2 && reading.scroll.moreBelow, "滚回顶部，恢复短渐隐")
        snapshot("06-top")
        check((try? trace.joined(separator: "\n").write(to: dir.appendingPathComponent("trace.csv"), atomically: true, encoding: .utf8)) != nil,
              "保存小窗单调时钟记录")
        return
    }
    click(780, 216)
    snapshot("02a-menu")
    click(611, 397)
    snapshot("02b-picked")
    eq(reading.topic, 4, "完整菜单选择第五件")
    move(true, target: 5)
    snapshot("02c-last")
    for index in (0..<5).reversed() {
        move(false, target: index)
        if index == 2 { snapshot("02d-middle") }
    }
    snapshot("02e-first")
    eq(reading.topic, 0, "返回首个待办")
    reading.draft = "请问"
    spin(0.10)
    click(760, 635)
    check(reading.listening, "开始听写")
    snapshot("03-speaking")
    func askControl(_ node: NSView) -> NSTextField? {
        if let field = node as? NSTextField, field.delegate is DailyAskField.Coordinator { return field }
        for child in node.subviews { if let field = askControl(child) { return field } }
        return nil
    }
    if let field = askControl(host), let coordinator = field.delegate as? DailyAskField.Coordinator {
        check(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))),
              "回车按键由输入框处理")
        check(driver.sends.isEmpty && reading.listening && reading.draft == "请问", "听写期间回车也不能误发送")
    } else { check(false, "找不到实际输入框") }
    click(797, 635)
    check(driver.sends.isEmpty && reading.listening, "听写期间禁用发送")
    voiceCompletion?(.success("最后一次改动是什么"))
    spin(0.15)
    snapshot("04-dictated")
    check(!reading.listening && reading.draft == "请问 最后一次改动是什么" && driver.sends.isEmpty, "仅填入草稿")
    click(760, 635)
    click(227, 130)
    eq(nav.route.selection, week, "点击周报")
    voiceCompletion?(.success("晚到文字"))
    spin(0.08)
    check(!reading.listening && cancelled == 1 && reading.draft == "请问 最后一次改动是什么", "切换报告取消录音且拒绝晚到结果")
    snapshot("05-week")
    click(806, 187)
    check(weekReading.weeklyLeadExpanded, "展开周报摘要原文")
    snapshot("06-week-open")
    click(806, 187)
    check(!weekReading.weeklyLeadExpanded, "收起周报摘要")
    click(149, 130)
    eq(nav.route.selection, daily, "回到上次的日报")
    eq(reading.voiceError, "听写已中断，未填入本次内容", "切页后说明听写中断")
    snapshot("06a-interrupted")
    if let field = askControl(host), let coordinator = field.delegate as? DailyAskField.Coordinator {
        field.stringValue = "请问 最后一次改动是什么？"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        spin(0.15)
        check(reading.voiceError == nil && reading.draft.hasSuffix("？"), "第一次继续手动编辑清除中断提示")
    } else { check(false, "找不到恢复后的追问输入框") }
    snapshot("07-before-jump")
    click(588, 128, frames: "08-jump")
    snapshot("09-work")
    check(reading.scroll.y > 150, "跳到今天做了什么")
    click(405, 240)
    snapshot("10-open")
    check(reading.work.contains(0), "展开第一条工作")
    click(771, 370)
    eq(links.asked, [AICardProtocol.conversationLink(convBlog)], "工作来源只打开对应对话")
    links.asked.removeAll()
    let y = reading.scroll.y
    click(776, 211)
    snapshot("11-to-matter")
    eq(nav.route.selection, matter, "工作跳到关联事项")
    eq(nav.route.previousReport, daily, "记住来源页")
    click(352, 126)
    snapshot("12-return")
    eq(nav.route.selection, daily, "从事项返回日报")
    check(reading.work.contains(0), "返回保留工作展开态")
    check(y > 0 && abs(reading.scroll.y - y) <= 2, "行内滚动偏移恢复到 2pt 以内")
    click(405, 240)
    check(reading.work.isEmpty, "工作收起")
    snapshot("13-close")
    click(775, 168, frames: "13a-reverse")
    check(reading.scroll.y <= 2, "回到顶部反向滚动")
    snapshot("13b-top")
    click(630, 127)
    snapshot("13c-done")
    check(reading.scroll.y > y + 120, "顶部办完了锚点定位到归档证据")
    let original = store.matters
    if let i = original.firstIndex(where: { $0.id == "reading-list" }) {
        let archived = store.meta(.daily, "2026-12-08")?.done
        var reopened = original
        reopened[i].status = .active
        store.apply(.init(reports: store.reports, matters: reopened))
        spin(0.14)
        eq(store.meta(.daily, "2026-12-08")?.done, archived, "重新在跟不改当时的完成依据")
        snapshot("13d-reopened")
        store.apply(.init(reports: store.reports, matters: original))
        spin(0.14)
    } else { check(false, "未找到已完成事项样本") }
    click(775, 355)
    eq(settings, 1, "项目设置使用宿主的专属导航")
    nav.target = DailyTarget(selection: daily, projectIndex: 0)
    spin(0.35)
    snapshot("14-project")
    check(nav.target == nil && reading.projects.contains(0), "命中项目从搜索进入并展开")
    check(reading.scroll.y > y + 150, "定位到项目行")
    let projectY = reading.scroll.y
    click(478, 307)
    eq(nav.route.selection, matter, "项目里的稳定事项 ID 打开对应详情")
    snapshot("14a-matter")
    click(349, 126)
    eq(nav.route.selection, daily, "从项目事项返回原报告")
    check(abs(reading.scroll.y - projectY) <= 2 && reading.projects.contains(0), "保留展开项目及行内滚动位置")
    snapshot("14b-return")
    nav.target = DailyTarget(selection: week, projectIndex: 1)
    spin(0.35)
    snapshot("15-week-project")
    check(nav.route.selection == week && weekReading.projects.contains(1), "周报搜索结果按索引展开")
    click(152, 130)
    check(nav.route.selection == daily && reading.projects.contains(0) && abs(reading.scroll.y - projectY) <= 2, "切周报再返回日报保留项目")
    nav.target = DailyTarget(selection: daily, projectIndex: 4)
    spin(0.35)
    check(reading.projects.contains(4) && reading.scroll.y > projectY, "同份日报的另一条检索结果重新定位并展开")
    snapshot("15a-fifth")
    click(80, 130)
    eq(nav.route.selection, matter, "事项书签保留")
    snapshot("16-matter")
    check(story.checkDetails.isEmpty, "核实路径和时间默认收起")
    click(407, 515)
    check(story.checkDetails.count == 1, "可展开核实依据")
    snapshot("16a-proof")
    click(407, 515)
    check(story.checkDetails.isEmpty, "收起核实依据")
    click(791, 226)
    check(story.story.contains(0), "展开四段的第一段")
    snapshot("17-matter-open")
    click(791, 226)
    check(story.story.isEmpty, "收起第一段")
    click(765, 129)
    check(story.sources, "切换到决定与来源")
    snapshot("18-sources")
    click(785, 129)
    check(!story.sources, "返回进展")
    click(82, 446)
    check(nav.route.doneExpanded, "办完的列表展开")
    snapshot("19-finished")
    nav.target = DailyTarget(selection: daily, section: DreamReportLayout.todo.anchor)
    spin(0.35)
    snapshot("20-pending")
    click(760, 635)
    check(reading.listening, "准备退出时仍有语音会话")
    NotificationCenter.default.post(name: Notification.Name("tapkite.workspace.hidden"), object: nil)
    spin(0.1)
    check(!reading.draft.isEmpty && !reading.listening && cancelled == 2 && reading.voiceError != nil, "搜索与窗口遮挡中断听写，保留草稿")
    snapshot("20a-obscured")
    nav.clearDrafts()
    spin(0.1)
    check(reading.draft.isEmpty && !reading.listening && reading.voiceError == nil && cancelled == 2, "真正关窗时清除草稿与中断提示")
    check(driver.sends.isEmpty && links.asked.isEmpty && settings == 1, "浏览、展开与定位不调用额外动作、不向 Agent 发送内容")
    snapshot("21-hidden")
    func scrollList(_ node: NSView) -> NSScrollView? {
        if let scroll = node as? NSScrollView, abs(scroll.bounds.width - 229) < 1 { return scroll }
        for child in node.subviews { if let scroll = scrollList(child) { return scroll } }
        return nil
    }
    // 直接设置 NSClipView 可越过文档末端。先测真实可达的行内位置，再测越界会停在末端。
    for distance in [CGFloat(22), 7, 22, 27, 37] {
        guard let scroll = scrollList(host) else { check(false, "没有原生归档列表"); break }
        let clip = scroll.contentView
        var proposed = clip.bounds
        proposed.origin.y = distance
        let expected = clip.constrainBoundsRect(proposed).minY
        if distance <= 22 { check(expected == distance, "归档样例有足够的可滚动内容") }
        clip.scroll(to: proposed.origin)
        scroll.reflectScrolledClipView(clip)
        spin(0.12)
        check(nav.list(.daily).y >= expected - 2, "切换前已记住归档行内位置")
        click(228, 130)
        click(145, 130)
        let restored = scrollList(host)?.contentView.bounds.minY ?? -100
        check(expected > 0 && abs(expected - restored) <= 2,
              "归档列表恢复 \(distance) pt，目标 \(expected)，实际 \(restored)")
        if distance == 7 { snapshot("21a-list") }
    }
    nav.target = DailyTarget(selection: .report(.daily, "2026-12-06"))
    spin(0.3)
    check(askControl(host) == nil, "原会话已删除时没有输入框")
    snapshot("22-record-gone")
    nav.target = DailyTarget(selection: .report(.daily, "2026-12-05"))
    spin(0.3)
    check(askControl(host) == nil, "原会话未保存时没有输入框")
    snapshot("23-not-stored")
    nav.openLatestDaily()
    spin(0.3)
    check(nav.route.selection == daily && !nav.latestDailyRequested, "从其它报告可明确打开最新日报")
    check(askControl(host) != nil && reading.draft.isEmpty, "回到有效日报继续提问但不恢复关窗前的草稿")
    if let field = askControl(host), let coordinator = field.delegate as? DailyAskField.Coordinator {
        click(760, 635)
        coordinator.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        voiceCompletion?(.success("失焦之后"))
        spin(0.12)
        check(!reading.listening && reading.draft.isEmpty && reading.voiceError == "听写已中断，未填入本次内容", "输入框失焦中断且晚到结果作废")
        snapshot("24-blur")
    } else { check(false, "找不到新的追问输入框") }
    reading.draft = "这是一条只交给本地假 driver 的测试"
    spin(0.08)
    click(796, 635)
    check(driver.sends.count == 1 && driver.sends.first?.record == recP && reading.draft.isEmpty, "仅手动确认时发送给当前报告")
    check((try? trace.joined(separator: "\n").write(to: dir.appendingPathComponent("trace.csv"), atomically: true, encoding: .utf8)) != nil,
          "保存单调时钟记录")
}

let interactionDir = ProcessInfo.processInfo.environment["DAILY_PAGE_INTERACTION_DIR"]
func renderArchive(_ out: String) {
    let dir = URL(fileURLWithPath: out, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let normal = CGSize(width: 858, height: 680), tall = CGSize(width: 858, height: 1500), narrow = CGSize(width: 580, height: 468)
    let full = CGSize(width: 858, height: 2700)
    let links = FakeLinks()

    func store(empty: Bool = false) -> DailyStore {
        if empty {
            let root = tmpRoot.appendingPathComponent("empty", isDirectory: true)
            let s = DailyStore(reports: ReportStore(root: root), matters: MatterStore(dir: root.appendingPathComponent("matters")), live: false,
                               seen: (load: { [] }, save: { _ in }))
            s.apply(DailyStore.Snapshot())
            return s
        }
        let s = DailyStore(reports: reports, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
        s.apply(DailyStore.load(reports: reports, matters: matters, dismissed: { [] }))
        return s
    }
    func actions(_ driver: FakeDriver?) -> DailyPageActions {
        var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { driver })
        src.linkPerform = links.perform
        return DailyPageActions(source: src, pendingReport: { rec1208 }, beginVoice: { _ in { } })
    }
    /// 设置 · 其它项目的进展：假的（发现项目用造的清单，不读真的会话记录）
    func agentsModel(enabled: Bool) -> DailyAgentsModel {
        var c = AgentSessionsConfig().turningOff()
        if enabled {
            c = c.turningOn(discovered: foundProjects.map(\.root), now: now).setting(project: foundProjects[1].root, on: false)
        }
        return DailyAgentsModel(load: { c }, save: { _ in }, discover: { foundProjects + [newProject] }, clock: { now })
    }
    let agentsOn = agentsModel(enabled: true), agentsOff = agentsModel(enabled: false)
    agentsOn.apply(foundProjects + [newProject])
    agentsOff.apply(foundProjects + [newProject])
    // 带「其它项目的进展」的那份日报：单放一个目录（不动别的场景用的那些）
    let projReports = ReportStore(root: tmpRoot.appendingPathComponent("with-projects", isDirectory: true))
    projReports.save(markdown: DreamReportText.daily(rP), meta: meta(rP, record: recP))
    projReports.save(markdown: DreamReportText.weekly(weeklyP), meta: weeklyMeta)
    func projStore() -> DailyStore {
        let s = DailyStore(reports: projReports, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
        s.apply(DailyStore.load(reports: projReports, matters: matters, dismissed: { [] }))
        return s
    }
    let sample = ReportStore(root: tmpRoot.appendingPathComponent("all-reports", isDirectory: true))
    for listing in reports.list() {
        let m = listing.meta
        if m.name == rP.name {
            sample.save(markdown: DreamReportText.daily(rP), meta: meta(rP, record: recP))
        } else if m.kind == .weekly {
            sample.save(markdown: DreamReportText.weekly(weeklyP), meta: weeklyMeta)
        } else if let text = try? String(contentsOf: listing.markdownURL, encoding: .utf8) {
            sample.save(markdown: text, meta: m)
        }
    }
    func completeStore() -> DailyStore {
        let store = DailyStore(reports: sample, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
        store.apply(DailyStore.load(reports: sample, matters: matters, dismissed: { [] }))
        return store
    }
    if let dest = interactionDir, !dest.isEmpty {
        let path = URL(fileURLWithPath: dest, isDirectory: true)
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        section("真实原生按钮与分栏恢复") { exerciseReader(store: completeStore(), model: agentsOn, dir: path) }
        let small = path.appendingPathComponent("compact", isDirectory: true)
        try? FileManager.default.createDirectory(at: small, withIntermediateDirectories: true)
        section("小窗双列键盘与阅读区底缘") { exerciseReader(store: completeStore(), model: agentsOn, dir: small, compact: true) }
    }
    guard ProcessInfo.processInfo.environment["DAILY_PAGE_SNAPSHOT_DIR"] != nil else { return }
    func page(_ sel: DailySelection?, driver: FakeDriver? = nil, dream: DailyPageDream = dreamOn, target: DailyTarget? = nil, empty: Bool = false,
              agents: DailyAgentsModel? = nil, custom: DailyStore? = nil) -> DailyPage {
        let nav = DailyPageNavigator()
        nav.target = target
        return DailyPage(store: custom ?? store(empty: empty), dream: dream, actions: actions(driver), navigator: nav,
                         selection: sel, unread: "2026-12-08", clock: { now }, calendar: sh, agents: agents ?? agentsOn)
    }
    let d1208 = DailySelection.report(.daily, "2026-12-08")
    let skillID = DreamCardID.skill("tidy-downloads")
    var scenes: [(String, AnyView, CGSize, [Bool])] = []
    scenes.append(("empty", AnyView(page(nil, dream: DailyPageDream(enabled: true, hour: 4, keepHistory: true), empty: true)), normal, [false, true]))
    scenes.append(("empty-later", AnyView(page(nil, dream: DailyPageDream(enabled: true, hour: 9), empty: true)), normal, [false, true]))
    let idle = FakeDriver()
    let medium = CGSize(width: 714, height: 590)
    let w49 = DailySelection.report(.weekly, "2026-W49")
    let partialReports = ReportStore(root: tmpRoot.appendingPathComponent("project-scope", isDirectory: true))
    var partialMeta = meta(rP, record: nil)
    partialMeta.todo = []
    partialMeta.done = []
    partialMeta.work = []
    partialMeta.matters = []
    partialMeta.headline = "今天更新了博客配色和周末徒步路线。"
    partialMeta.projects = Array(rP.projects.prefix(2))
    partialMeta.unverifiedProjectSessions = 2
    partialMeta.notes = [MemoryDream.projectExclusionNotice(2)!]
    partialReports.save(markdown: partialMeta.headline, meta: partialMeta)
    let partialStore = DailyStore(reports: partialReports, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
    partialStore.apply(DailyStore.load(reports: partialReports, matters: matters, dismissed: { [] }))
    scenes.append(("unverified", AnyView(page(d1208, driver: idle, custom: partialStore)), medium, [false, true]))
    // 找过你的、项目里等你定的：按元信息画的两处
    let inboxReports = ReportStore(root: tmpRoot.appendingPathComponent("inbox-scope", isDirectory: true))
    var inboxMeta = partialMeta
    inboxMeta.unverifiedProjectSessions = nil
    inboxMeta.notes = []
    inboxMeta.headline = "小林等你回初稿的时间；博客首页的改动等你定什么时候合并。"
    inboxMeta.inbox = [DreamInboxLine(who: "小林", at: "12-07 15:38", place: "私聊", said: "周五能把初稿给我吗", need: "回他周五能不能交初稿", due: "周五"),
                       DreamInboxLine(who: "阿青", at: "12-07 16:02", place: "装修群", said: "报价单发你了，有三家可以比，最便宜的那家工期要多一周", need: "看一下报价单"),
                       DreamInboxLine(who: "老周", at: "12-07 10:20", place: "读书会群", said: "下周的书单发群里了，大家看看")]
    var askingProject = rP.projects[0]
    askingProject.asks = ["什么时候合并首页那个改动", "要不要发新版"]
    inboxMeta.projects = [askingProject, rP.projects[1]]
    inboxReports.save(markdown: inboxMeta.headline, meta: inboxMeta)
    let inboxStore = DailyStore(reports: inboxReports, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
    inboxStore.apply(DailyStore.load(reports: inboxReports, matters: matters, dismissed: { [] }))
    scenes.append(("inbox", AnyView(page(d1208, driver: idle, custom: inboxStore)), CGSize(width: 714, height: 760), [false, true]))
    scenes.append(("reader", AnyView(page(d1208, driver: idle, custom: completeStore())), normal, [false, true]))
    scenes.append(("week", AnyView(page(w49, driver: idle, custom: completeStore())), normal, [false, true]))
    scenes.append(("medium", AnyView(page(d1208, driver: idle, custom: completeStore())), medium, [false, true]))
    scenes.append(("medium-week", AnyView(page(w49, driver: idle, custom: completeStore())), medium, [false]))
    scenes.append(("medium-matter", AnyView(page(.matter("blog-theme"), driver: idle, custom: completeStore())), medium, [false]))
    scenes.append(("reader-tall", AnyView(page(d1208, driver: idle, custom: completeStore())), full, [false, true]))
    scenes.append(("week-tall", AnyView(page(w49, driver: idle, custom: completeStore())), tall, [false, true]))
    scenes.append(("daily", AnyView(page(d1208, driver: idle)), normal, [false, true]))
    scenes.append(("daily-tall", AnyView(page(d1208, driver: idle)), full, [false, true]))
    scenes.append(("daily-no-driver", AnyView(page(d1208, driver: nil)), tall, [false]))
    scenes.append(("daily-pending-section", AnyView(page(d1208, driver: idle, target: DailyTarget(selection: d1208, section: DreamReportLayout.todo.anchor))), full, [false]))
    scenes.append(("daily-today-section", AnyView(page(d1208, driver: idle, target: DailyTarget(selection: d1208, section: DreamReportLayout.today.anchor))), full, [false]))
    // 右栏单独画：今天做了什么点开一件、其余的也摊开（右栏在默认窗口里约 460 宽）
    let m1208 = meta(r1208, record: rec1208)
    scenes.append(("no-record", AnyView(page(.report(.daily, "2026-12-05"), driver: idle)), normal, [false, true]))
    scenes.append(("wide", AnyView(page(d1208, driver: idle, custom: completeStore())), CGSize(width: 1160, height: 840), [false, true]))
    func original(meta: ReportMeta, md: String?) -> DailyOriginal {
        DailyOriginal(meta: meta, markdown: md, url: reports.markdownURL(meta.kind, meta.name),
                      sections: DailyReaderDocument(meta: meta, markdown: md).sections,
                      anchor: nil, exists: { history.conversation($0) != nil }, onLink: { _ in .discarded }, reveal: { _ in })
    }
    let sheet = CGSize(width: 720, height: 540)
    scenes.append(("original", AnyView(original(meta: m1208, md: DreamReportText.daily(r1208))), sheet, [false, true]))
    scenes.append(("missing", AnyView(original(meta: m1208, md: nil)), sheet, [false]))
    scenes.append(("original-week", AnyView(original(meta: weeklyMeta, md: DreamReportText.weekly(weeklyP))), sheet, [false]))
    var mixed = rP
    mixed.todo[0].title = "Compare the preview and plan the next release · 保留英文旧链接与中文标题对齐"
    mixed.todo[0].point = "Check how the new theme presents long English headings, 文件名和混排的说明，然后再确认方案。"
    mixed.todo[0].wanted = "You asked to keep links working after the theme change, 并保留文章列表。"
    mixed.groups[0].items[0].title = "Review navigation changes before publication · 还需确认"
    mixed.groups[0].items[0].did = "Checked the preview of long titles in English, Japanese and Chinese with a long URL in the article body."
    let mixedID = history.startConversation(agent: "Claude Code", app: "TapKite 测试", scene: nil, fieldText: nil, question: "双语长文")!
    history.appendTurn(mixedID, ConversationTurn(role: .assistant, text: mixed.headline, raw: dreamAnswer(mixed)))
    let mixedReports = ReportStore(root: tmpRoot.appendingPathComponent("mixed", isDirectory: true))
    mixedReports.save(markdown: DreamReportText.daily(mixed), meta: meta(mixed, record: mixedID))
    func mixedPage() -> DailyPage {
        let s = DailyStore(reports: mixedReports, matters: matters, live: false, seen: (load: { [] }, save: { _ in }))
        s.apply(DailyStore.load(reports: mixedReports, matters: matters, dismissed: { [] }))
        return page(d1208, driver: idle, custom: s)
    }
    scenes.append(("mixed", AnyView(mixedPage()), normal, [false, true]))
    scenes.append(("mixed-medium", AnyView(mixedPage()), medium, [false, true]))
    scenes.append(("mixed-narrow", AnyView(mixedPage()), narrow, [false]))
    func sampleReading(open: Set<Int>) -> DailyReading {
        let reading = DailyReading()
        reading.work = open
        return reading
    }
    let openOne = DailyReportDetail(meta: m1208, markdown: DreamReportText.daily(r1208), markdownURL: reports.markdownURL(.daily, "2026-12-08"),
                                    latest: true, actions: actions(idle), calendar: sh, focusSection: .constant(nil), matters: allMatters,
                                    reading: sampleReading(open: [0]))
    scenes.append(("detail-work-open", AnyView(openOne), CGSize(width: 510, height: 1900), [false, true]))
    // 话写得长的一份：最上面的关键几行、今天做了什么收起时的两行、点开以后——都是全文，没有点不开的省略号
    var rLong = r1208
    let tail = "；另外把字体换成子集、去掉了两个没用的脚本，手机上首屏流量省了一半，线上还没发布，等周末合进主分支以后再看一眼真实的数字，到时候在这件事项里补一条"
    for g in rLong.groups.indices {
        for i in rLong.groups[g].items.indices {
            rLong.groups[g].items[i].did += tail
            if let r = rLong.groups[g].items[i].result { rLong.groups[g].items[i].result = r + tail }
        }
    }
    for i in rLong.today.indices where rLong.today[i].status == .waiting {
        rLong.today[i].waitingOn = (rLong.today[i].waitingOn ?? "朋友") + "（周四在群里说先问一下家里周末有没有别的安排，最晚周五中午给答复，到时候再定是周六还是周日）"
    }
    for i in rLong.tracking.indices where rLong.tracking[i].status == .waiting {
        rLong.tracking[i].waitingOn = (rLong.tracking[i].waitingOn ?? "朋友") + "（周四在群里说先问一下家里周末有没有别的安排，最晚周五中午给答复，到时候再定是周六还是周日）"
    }
    let mLong = meta(rLong, record: rec1208)
    func longDetail(open: Set<Int>) -> DailyReportDetail {
        DailyReportDetail(meta: mLong, markdown: DreamReportText.daily(rLong), markdownURL: reports.markdownURL(.daily, "2026-12-08"),
                          latest: true, actions: actions(idle), calendar: sh, focusSection: .constant(nil), matters: allMatters,
                          reading: sampleReading(open: open))
    }
    scenes.append(("detail-long", AnyView(longDetail(open: [])), CGSize(width: 510, height: 1700), [false]))
    scenes.append(("detail-long-open", AnyView(longDetail(open: [0])), CGSize(width: 510, height: 1900), [false, true]))
    // 点了「接着办」之后：按钮那里写「已在原对话中继续」，状态条说那份对话在办哪一步（记录用一份拷贝，不动别的场景的）
    let resumeDriver = FakeDriver()
    let resumeRec = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(resumeRec, history.conversation(rec1208)!.turns[1])
    let resumeMeta = meta(r1208, record: resumeRec)
    let resumeModel = DailyRecordModel(meta: resumeMeta, source: actions(resumeDriver).source)
    let photosID = DreamCardID.todo(convPhotos)
    _ = resumeModel.set?.press(photosID, key: "a0", action: resumeModel.set!.card(photosID)!.actions[0])
    resumeDriver.changed(convPhotos, RecordActivity(running: true, step: "找移动硬盘", needsUser: false))
    let resumedDetail = DailyReportDetail(meta: resumeMeta, markdown: DreamReportText.daily(r1208), markdownURL: reports.markdownURL(.daily, "2026-12-08"),
                                          latest: true, actions: actions(resumeDriver), calendar: sh, focusSection: .constant(nil), model: resumeModel,
                                          matters: allMatters)
    scenes.append(("resumed", AnyView(resumedDetail), CGSize(width: 510, height: 1300), [false, true]))
    // 正在交给 Agent：点了「采用」、driver 接了还没报在跑（按记录重开、接回会话那几秒）
    let handing = FakeDriver()
    let (handRec, handMeta, handReport) = smallRecord()
    let handModel = DailyRecordModel(meta: handMeta, source: actions(handing).source)
    _ = handModel.set?.handOff(skillID, key: "a0", action: handModel.set!.card(skillID)!.actions[0])
    let handingDetail = DailyReportDetail(meta: handMeta, markdown: DreamReportText.daily(handReport), markdownURL: reports.markdownURL(.daily, "2026-12-08"),
                                          latest: true, actions: actions(handing), calendar: sh, focusSection: .constant(nil), model: handModel)
    _ = handRec
    scenes.append(("handing-off", AnyView(handingDetail), CGSize(width: 510, height: 588), [false]))
    let running = FakeDriver()
    running.activities[rec1208] = RecordActivity(running: true, step: "采用技能草稿", needsUser: false)
    scenes.append(("running", AnyView(page(d1208, driver: running)), normal, [false, true]))
    let waiting = FakeDriver()
    waiting.activities[rec1208] = RecordActivity(running: true, step: "等你确认：读取下载文件夹", needsUser: true)
    scenes.append(("waiting", AnyView(page(d1208, driver: waiting)), normal, [false, true]))
    scenes.append(("record-gone", AnyView(page(.report(.daily, "2026-12-06"), driver: idle)), normal, [false, true]))
    scenes.append(("weekly", AnyView(page(.report(.weekly, "2026-W49"), driver: idle)), normal, [false, true]))
    scenes.append(("weekly-tall", AnyView(page(.report(.weekly, "2026-W49"), driver: idle)), tall, [false]))
    scenes.append(("matter", AnyView(page(.matter("blog-theme"), driver: idle)), tall, [false, true]))
    scenes.append(("matter-normal", AnyView(page(.matter("blog-theme"), driver: idle)), normal, [false, true]))
    scenes.append(("matter-legacy", AnyView(page(.matter("photo-backup"), driver: idle)), normal, [false]))
    scenes.append(("narrow", AnyView(page(d1208, driver: idle)), narrow, [false, true]))
    scenes.append(("narrow-matter", AnyView(page(.matter("weekend-hike"), driver: idle)), narrow, [false]))
    // 其它项目的进展：日报里那一节（跳到那一段）、整页；周报里那一段；设置开着 / 关着
    // 那一节单独画（右栏的宽度；离屏时跳到锚不会滚，单画看得清）：默认露 4 个、其余收起；全摊开
    func projectsOnly(showAll: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DailySection(title: DreamReportLayout.projects.title, trailing: "\(rP.projects.count) 个") {
                DailyProjectsSection(rows: DailyProjectsDisplay.rows(meta(rP, record: recP)), expanded: .constant(showAll ? Set(rP.projects.indices) : []), matters: allMatters)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    scenes.append(("projects-normal", AnyView(page(d1208, driver: idle, custom: projStore())), normal, [false, true]))
    scenes.append(("matter-hike", AnyView(page(.matter("weekend-hike"), driver: idle)), normal, [false, true]))
    scenes.append(("projects", AnyView(projectsOnly(showAll: false)), CGSize(width: 510, height: 760), [false, true]))
    scenes.append(("projects-all", AnyView(projectsOnly(showAll: true)), CGSize(width: 510, height: 900), [false]))
    scenes.append(("projects-tall", AnyView(page(d1208, driver: idle, custom: projStore())), CGSize(width: 858, height: 3000), [false, true]))
    scenes.append(("projects-weekly-tall", AnyView(page(.report(.weekly, "2026-W49"), driver: idle, custom: projStore())), CGSize(width: 858, height: 2400), [false]))
    scenes.append(("settings-agents-on", AnyView(page(.agents, driver: idle, agents: agentsOn)), normal, [false, true]))
    scenes.append(("settings-agents-off", AnyView(page(.agents, driver: idle, agents: agentsOff)), normal, [false, true]))
    scenes.append(("scope-on", AnyView(DailyAgentsSettings(model: agentsOn, calendar: sh, standalone: true)), normal, [false, true]))
    scenes.append(("scope-off", AnyView(DailyAgentsSettings(model: agentsOff, calendar: sh, standalone: true)), normal, [false, true]))

    // 没交出去的那张卡：照页面的分块画
    let refusedDriver = FakeDriver()
    refusedDriver.result = .refused(RecordDriveRulesText.connecting)
    let refusedModel = DailyRecordModel(meta: meta(r1208, record: rec1208),
                                        source: DailyRecordSource(record: { history.conversation($0) }, setCardStates: { _, _ in }, driver: { refusedDriver }))
    refusedModel.setWidth(400)
    _ = refusedModel.set?.handOff(skillID, key: "a0", action: refusedModel.set!.card(skillID)!.actions[0])
    let refusedView = VStack(alignment: .leading, spacing: 8) {
        Text("整理改了什么").font(DS.Font.captionStrong).foregroundStyle(DS.Color.text3)
        DailyCardStack(view: refusedModel.view(.review)).frame(width: 400, height: refusedModel.heights[.review] ?? 0, alignment: .topLeading)
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

    // 「这一轮办完 3 件」那张卡：一件一行、左边 1. 2. 3.（照页面清单那块画）
    var three = r1208
    three.done.append(DreamDone(kind: .notTodo, title: "随口问的天气", evidence: "只是问问，不用接着办"))
    let threeRec = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(threeRec, ConversationTurn(role: .assistant, text: three.headline, raw: dreamAnswer(three)))
    let threeModel = DailyRecordModel(meta: meta(three, record: threeRec), source: DailyRecordSource(record: { history.conversation($0) }, setCardStates: { _, _ in }, driver: { nil }))
    threeModel.setWidth(400)
    let listsView = VStack(alignment: .leading, spacing: 8) {
        Text("日报卡片上的清单").font(DS.Font.captionStrong).foregroundStyle(DS.Color.text3)
        DailyCardStack(view: threeModel.view(.lists)).frame(width: 400, height: threeModel.heights[.lists] ?? 0, alignment: .topLeading)
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

    let cancelDriver = FakeDriver()
    let cancelRec = history.startConversation(agent: "Claude Code", app: "TapKite 后台整理", scene: nil, fieldText: nil, question: "日报 · 12/8（周二）")!
    history.appendTurn(cancelRec, history.conversation(rec1208)!.turns[1])
    var cancelSrc = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { cancelDriver })
    cancelSrc.linkPerform = links.perform
    let cancelModel = DailyRecordModel(meta: meta(r1208, record: cancelRec), source: cancelSrc)
    cancelModel.setWidth(400)
    let downloadsID = DreamCardID.todo(convDownloads)
    check(cancelModel.set?.press(downloadsID, key: "a1", action: cancelModel.set!.card(downloadsID)!.actions[1]) == true, "下载那张点「不用了」")
    _ = cancelModel.set?.press(photosID, key: "a0", action: cancelModel.set!.card(photosID)!.actions[0])
    cancelDriver.changed(convPhotos, RecordActivity(running: true, step: "找移动硬盘", needsUser: false))
    let saved = history.conversation(cancelRec)?.cardStates ?? [:]
    check(saved.keys.contains { $0.hasSuffix(downloadsID) }, "「不用了」的样子跟着卡片状态写进那份记录（重画照记录）")
    let cancelView = VStack(alignment: .leading, spacing: 8) {
        Text("要你接着办的：第二张点了「不用了」、第三张点了「接着办」").font(DS.Font.captionStrong).foregroundStyle(DS.Color.text3)
        DailyCardStack(view: cancelModel.view(.todo)).frame(width: 400, height: cancelModel.heights[.todo] ?? 0, alignment: .topLeading)
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

    section("离屏渲染（写到 \(dir.path)）") {
        for dark in [false, true] {
            check(render(cancelView, size: CGSize(width: 510, height: 1400), dark: dark, to: dir.appendingPathComponent("daily-cards-dismissed-\(dark ? "dark" : "light").png")),
                  "写出 daily-cards-dismissed")
        }
        let filter = ProcessInfo.processInfo.environment["DAILY_PAGE_SCENES"]?.split(separator: ",").map(String.init)
        for (name, v, size, modes) in scenes where filter?.contains(name) != false {
            for dark in modes {
                let url = dir.appendingPathComponent("daily-\(name)-\(dark ? "dark" : "light").png")
                check(render(v, size: size, dark: dark, to: url), "写出 \(url.lastPathComponent)")
            }
        }
        // 点了「不用了」之后（别的都画完了再点：会写回那份记录）：经页面同一个模型点，页面按记录画出来
        do {
            var src = DailyRecordSource(record: { history.conversation($0) }, setCardStates: { history.setCardStates($0, $1) }, driver: { idle })
            src.linkPerform = links.perform
            let m = DailyRecordModel(meta: meta(r1208, record: rec1208), source: src)
            let todoID = DreamCardID.todo(convDownloads)
            _ = m.set?.press(todoID, key: "a1", action: m.set!.card(todoID)!.actions[1])
        }
        let afterDismiss = page(d1208, driver: idle)
        for dark in [false, true] {
            check(render(afterDismiss, size: tall, dark: dark, to: dir.appendingPathComponent("daily-dismissed-\(dark ? "dark" : "light").png")), "写出 daily-dismissed")
        }
        check(render(refusedView, size: CGSize(width: 510, height: 760), dark: false, to: dir.appendingPathComponent("daily-refused-light.png")), "写出 daily-refused")
        for dark in [false, true] {
            check(render(listsView, size: CGSize(width: 510, height: 640), dark: dark, to: dir.appendingPathComponent("daily-done-three-\(dark ? "dark" : "light").png")), "写出 daily-done-three")
        }
    }
}

if let out = ProcessInfo.processInfo.environment["DAILY_PAGE_SNAPSHOT_DIR"] ?? interactionDir, !out.isEmpty { renderArchive(out) }

try? FileManager.default.removeItem(at: tmpRoot)
print("\n\(failed == 0 ? "全部通过" : "有失败")：\(passed) 过 / \(failed) 失败")
exit(failed == 0 ? 0 : 1)
