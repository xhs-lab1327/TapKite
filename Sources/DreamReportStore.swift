// 日报 / 周报的落盘与读取；一份对话记录里最终生效的那组卡片
import Foundation
import Darwin

final class ReportStore {
    static var shared = ReportStore()
    let root: URL

    init(root: URL = AgentMemory.root) { self.root = root }

    var dailyDir: URL { root.appendingPathComponent("daily", isDirectory: true) }
    var weeklyDir: URL { root.appendingPathComponent("weekly", isDirectory: true) }
    /// 打开日报时写的网页（不在任何 git 仓库里）
    var viewDir: URL { AgentMemory.metadata(in: root).appendingPathComponent("view", isDirectory: true) }

    func dir(_ kind: ReportKind) -> URL { kind == .daily ? dailyDir : weeklyDir }
    func markdownURL(_ kind: ReportKind, _ name: String) -> URL { dir(kind).appendingPathComponent(name + ".md") }
    func metaURL(_ kind: ReportKind, _ name: String) -> URL { dir(kind).appendingPathComponent(name + ".json") }

    /// 概览、全文查找、原文阅读和卡片跳转共用同一路径。只读当前报告目录内的普通文件。
    /// 指定根目录本身可以搬家，目录里的链接不能把读取引到另一份资料。
    private func readFile(_ kind: ReportKind, _ name: String, suffix: String) -> Data? {
        guard !name.isEmpty, !name.contains("/"), !name.utf8.contains(0) else { return nil }
        let folder = Darwin.open(dir(kind).path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return nil }
        defer { Darwin.close(folder) }
        let file = openat(folder, name + suffix, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return try? handle.readToEnd() ?? Data()
    }

    func readMarkdown(_ kind: ReportKind, _ name: String) -> String? {
        readFile(kind, name, suffix: ".md").flatMap { String(data: $0, encoding: .utf8) }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// 日报的名字：那天的日期；同一天已经有了就加 -2、-3
    func nextDailyName(for date: Date) -> String {
        let day = DreamDates.day(date)
        let fm = FileManager.default
        if !fm.fileExists(atPath: markdownURL(.daily, day).path) { return day }
        var n = 2
        while fm.fileExists(atPath: markdownURL(.daily, "\(day)-\(n)").path) { n += 1 }
        return "\(day)-\(n)"
    }

    /// 落盘：先校验文档结构（问题记日志，不拦：宁可出一份有瑕疵的，也不让用户什么都看不到），再写文档和元信息
    @discardableResult
    func save(markdown: String, meta: ReportMeta) -> [String] {
        let problems = DreamReportText.validate(markdown, kind: meta.kind)
        try? FileManager.default.createDirectory(at: dir(meta.kind), withIntermediateDirectories: true)
        try? markdown.write(to: markdownURL(meta.kind, meta.name), atomically: true, encoding: .utf8)
        if let data = try? Self.encoder.encode(meta) { try? data.write(to: metaURL(meta.kind, meta.name), options: .atomic) }
        return problems
    }

    /// 全部日报和周报，按日期倒序（同一天的周报排在日报后面）。recordExists：那份对话记录还在不在
    func list(recordExists: (UUID) -> Bool = { _ in false }) -> [ReportListing] {
        var out: [ReportListing] = []
        for kind in [ReportKind.daily, .weekly] {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir(kind).path)) ?? []).filter { $0.hasSuffix(".json") }
            for n in names {
                guard let meta = meta(kind, String(n.dropLast(5))) else { continue }
                out.append(ReportListing(meta: meta, markdownURL: markdownURL(kind, meta.name),
                                         cardsAvailable: meta.conversation.map(recordExists) ?? false))
            }
        }
        return out.sorted { a, b in
            if a.meta.date != b.meta.date { return a.meta.date > b.meta.date }
            if a.meta.kind != b.meta.kind { return a.meta.kind == .daily }
            return a.meta.name.compare(b.meta.name, options: .numeric) == .orderedDescending
        }
    }

    func meta(_ kind: ReportKind, _ name: String) -> ReportMeta? {
        guard let data = readFile(kind, name, suffix: ".json"),
              let meta = try? Self.decoder.decode(ReportMeta.self, from: data),
              meta.kind == kind, meta.name == name else { return nil }
        return meta
    }

    /// 读一份：文档 + 元信息
    func load(_ kind: ReportKind, _ name: String) -> (markdown: String, meta: ReportMeta)? {
        guard let meta = meta(kind, name), let md = readMarkdown(kind, name) else { return nil }
        return (md, meta)
    }

    /// 这一周（start ..< end）的日报元信息
    func metas(_ kind: ReportKind, from start: Date, to end: Date) -> [ReportMeta] {
        list().map(\.meta).filter { $0.kind == kind && $0.date >= start && $0.date < end }
    }

    /// 某一份的卡片：凭记录 id 去对话记录里取。没记录 id、记录不在了，如实返回「卡片不可用」
    static func cards(_ meta: ReportMeta, record: (UUID) -> ConversationRecord?) -> ReportCards {
        guard let id = meta.conversation else { return .unavailable("这一份没存对话记录（当时没开「保存语音与对话记录」），只有文档") }
        guard let rec = record(id) else { return .unavailable("那份对话记录已经不在了（删掉了），只有文档") }
        return .available(DreamCards.extract(rec))
    }

    /// 打开日报 / 周报 / 事项时写的网页：返回要打开的文件。anchor：跳到哪一段（卡片上「还有 N 件」→ pending）。
    /// 文件网址带 #锚 交给系统打开时锚会丢：带锚的另写一个只做跳转的小页
    func viewFile(kind: ReportKind, name: String, anchor: String? = nil) -> URL? {
        guard let md = readMarkdown(kind, name) else { return nil }
        return writeView(name: kind.rawValue + "-" + name, title: (kind == .daily ? "日报 " : "周报 ") + name, markdown: md, anchor: anchor)
    }

    func viewFile(matter id: String, in store: MatterStore) -> URL? {
        guard MatterFile.validID(id), let text = try? String(contentsOf: store.url(id), encoding: .utf8) else { return nil }
        let m = MatterFile.parse(text, id: id)
        // 事项文件开头的 frontmatter 换成几行字，网页里好读
        var md = "# \(m.title)\n\n"
        if !m.summary.isEmpty { md += "> \(m.summary)\n\n" }
        md += "- 状态：\(m.status.label)\n- 现在：\(m.stage.isEmpty ? "—" : m.stage)\n- 下一步：\(m.next.isEmpty ? "—" : m.next)\n"
        if let w = m.waitingOn, !w.isEmpty { md += "- 在等：\(w)\n" }
        if let c = m.nextCheck { md += "- 下次去看：\(c)\n" }
        if let p = m.project { md += "- 项目档案：\(p)\n" }
        var body = text
        if body.hasPrefix("---"), let r = body.range(of: "\n---", range: body.index(body.startIndex, offsetBy: 3)..<body.endIndex) {
            body = String(body[r.upperBound...])
        }
        md += "\n" + body
        return writeView(name: "matter-" + id, title: m.title, markdown: md, anchor: nil)
    }

    private func writeView(name: String, title: String, markdown: String, anchor: String?) -> URL? {
        try? FileManager.default.createDirectory(at: viewDir, withIntermediateDirectories: true)
        let page = viewDir.appendingPathComponent(name + ".html")
        guard (try? ReportHTML.page(title: title, markdown: markdown).write(to: page, atomically: true, encoding: .utf8)) != nil else { return nil }
        guard let a = anchor, a.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), !a.isEmpty else { return page }
        let jump = viewDir.appendingPathComponent(name + "--" + a + ".html")
        let html = "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"refresh\" content=\"0; url=\(page.lastPathComponent)#\(a)\"><a href=\"\(page.lastPathComponent)#\(a)\">打开</a>"
        return (try? html.write(to: jump, atomically: true, encoding: .utf8)) != nil ? jump : page
    }
}

enum DreamCards {
    /// 对话记录 → 重放用的几句，和 AgentConversations.continueConversation 喂给卡片外壳的一样：回答有原文（结论 + tapkite 块）用原文，
    /// 旧记录只有正文；出错的那句写「（出错：…）」
    static func turns(_ rec: ConversationRecord) -> [AICardReplay.Turn] {
        let interjected = rec.interjectionFlags(notSaid: AICardReplay.notSaidByUser)
        return rec.turns.enumerated().map { i, t in
            switch t.role {
            case .user: return AICardReplay.Turn(user: true, text: t.text, interject: interjected[i])
            case .assistant:
                let body = t.raw ?? t.text
                return AICardReplay.Turn(user: false, text: body.isEmpty ? t.error.map { "（出错：\($0)）" } ?? "" : body)
            }
        }
    }

    /// 给定一份对话记录：这份日报的全部卡片（按卡片栏的先后）+ 各自的状态 + 属于第几轮。不另写解析：照卡片外壳重新打开这份记录的
    /// 规矩重放（AICardReplay），卡片 id（含更正卡 id-fix）、状态和外壳的一样；设置页拿去建 AICardSet，写回状态用 rounds。
    /// 不只取最后一轮（AICardReplay.collect）：对话里接着问了一句、那一轮只带过去 8 张，设置页的日报照样一张不少
    static func extract(_ rec: ConversationRecord) -> AICardReplay.Result {
        AICardReplay.collect(turns(rec), states: rec.cardStates ?? [:])
    }
}
