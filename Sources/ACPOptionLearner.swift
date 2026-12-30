// ACPOptionLearner.swift — 提前学好自带命令行的那几个后端可选的模型
import Foundation

/// 一个一个来地问，自己排队。状态只在 ACP 队列上读写
final class ACPOptionLearner {
    private let q: DispatchQueue
    private var queue: [RewriteAgent] = []
    private var busy = false
    /// 正在问的那个连接：要留着它到进程停掉为止（收尾那一步只弱引用它，不留着的话进程没人去停）
    private var conn: ACPAgentConnection?

    init(queue: DispatchQueue) { q = queue }

    /// 在 q 上调（见 ACPRewriter.learnDirectOptions）
    func learn(maxAge: TimeInterval, agents: [RewriteAgent]?) {
        for a in agents ?? RewriteAgent.installedDirect where a.direct != nil && a.executablePath != nil {
            if let at = ACPOptionStore.learnedAt(a), Date().timeIntervalSince(at) < maxAge { continue }
            if !queue.contains(a) { queue.append(a) }
        }
        next()
    }

    private func next() {
        guard !busy, !queue.isEmpty else { return }
        let agent = queue.removeFirst()
        busy = true
        let t0 = Date()
        let asked = ACPAgentConnection(agent: agent, profile: .agent, queue: q) { _ in }
        conn = asked
        let finish: (String) -> Void = { [weak self] what in
            Log.info("[ACP] \(agent.displayName) 可选的模型：\(what)（\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
            asked.gracefulStop(grace: 3) {
                self?.q.async { self?.conn = nil; self?.busy = false; self?.next() }
            }
        }
        asked.ensureReady(waitForInstall: false) { r in
            if case .failure(let e) = r { finish("没学到，\(e.localizedDescription)"); return }
            asked.learnOptions { r in
                switch r {
                case .success(let n): finish("学到 \(n) 个")
                case .failure(let e): finish("没学到，\(e.localizedDescription)")
                }
            }
        }
    }
}
