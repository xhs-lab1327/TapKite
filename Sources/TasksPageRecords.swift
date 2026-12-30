// TasksPageRecords.swift — 自动任务页从 TaskStore 读出来的记录：近 7 天统计、每条的最近一次、点开那条的运行和检查。
import Foundation

struct TasksPageRecords {
    private(set) var stats = TaskRunStats()
    private(set) var latest: [UUID: TaskRunRecord] = [:]
    /// 只有点开的那条
    private(set) var runs: [TaskRunRecord] = []
    private(set) var checks: [TaskProbeCheck] = []

    /// 统计要翻所有记录，「任务设置」开着才算
    mutating func reload(_ store: TaskStore, selection: UUID?, withStats: Bool) {
        latest = Dictionary(uniqueKeysWithValues: store.tasks.compactMap { task in
            store.runs(for: task.id, limit: 1).first.map { (task.id, $0) }
        })
        if withStats { reloadStats(store) }
        reloadDetail(store, selection: selection)
    }

    mutating func reloadStats(_ store: TaskStore) { stats = store.runStats(days: 7) }

    mutating func reloadDetail(_ store: TaskStore, selection: UUID?) {
        guard let id = selection, let task = store.task(id) else { runs = []; checks = []; return }
        runs = store.runs(for: id, limit: store.runCap)
        checks = task.def.trigger.probe != nil ? store.checks(for: id, limit: store.checkCap) : []
    }
}
