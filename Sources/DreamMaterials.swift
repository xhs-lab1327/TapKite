// 这一轮的临时目录：建目录、把清单写进去、收走别的项目的摘录
import Foundation

enum DreamMaterials {
    /// 同一秒重试也不共用目录，避免混入上一轮的 agents.md 或 daily.json。
    static func makeRunDirectory(stamp: String) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tapkite-dream-\(stamp)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return dir
    }

    /// 只清理本轮创建的摘录，保留其它材料；不递归删除目录。
    static func discardAgentsFile(in dir: URL) {
        let path = dir.appendingPathComponent(DreamLists.agentsFile).path
        if unlink(path) != 0 && errno != ENOENT { Log.info("后台整理：未能移除本轮其它项目摘录") }
    }

    /// 这一轮的材料写进临时目录：新对话的摘录 NN.md、要细看的没办完的事所在的更早的对话 earlier/NN.md、pending.md、due.md、week.md。
    /// 返回写出来的摘录数（运行说明里「读了几份」）
    static func prepare(_ plan: DreamRoundPlan, dir: URL, all: [ConversationRecord], skip: Set<String>) -> (written: Int, earlier: Int, files: [UUID: String], agentsReady: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var written = 0, earlier = 0
        var files: [UUID: String] = [:]
        for (i, c) in plan.fresh.enumerated() {
            let name = String(format: "%02d.md", i + 1)
            if (try? DreamLists.digest(c).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)) != nil { written += 1 }
            files[c.id] = name
        }
        let old = plan.reviewed.filter { files[$0.conv.id] == nil }
        if !old.isEmpty { try? fm.createDirectory(at: dir.appendingPathComponent("earlier"), withIntermediateDirectories: true) }
        for (i, it) in old.enumerated() {
            let name = String(format: "earlier/%02d.md", i + 1)
            if (try? DreamLists.digest(it.conv).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)) != nil { earlier += 1 }
            files[it.conv.id] = name
        }
        try? DreamLists.pendingList(plan, files: files).write(to: dir.appendingPathComponent("pending.md"), atomically: true, encoding: .utf8)
        try? DreamLists.dueList(plan).write(to: dir.appendingPathComponent("due.md"), atomically: true, encoding: .utf8)
        try? DreamLists.weekIndex(all, now: plan.now, skip: skip).write(to: dir.appendingPathComponent("week.md"), atomically: true, encoding: .utf8)
        if let t = DreamLists.tidyList(plan) { try? AgentMemory.located(t).write(to: dir.appendingPathComponent(DreamLists.tidyFile), atomically: true, encoding: .utf8) }
        try? DreamLists.ideasList(plan).write(to: dir.appendingPathComponent(DreamLists.ideasFile), atomically: true, encoding: .utf8)
        // 其它项目的摘录：TapKite 摘好放这里（整理那一轮不去读那些会话、不进那些目录）；没有活动不写这个文件
        var agentsReady = true
        if let e = plan.external, !e.isEmpty {
            agentsReady = fm.createFile(atPath: dir.appendingPathComponent(DreamLists.agentsFile).path, contents: Data(AgentScan.file(e).utf8),
                                        attributes: [.posixPermissions: 0o600])
        }
        return (written, earlier, files, agentsReady)
    }
}
