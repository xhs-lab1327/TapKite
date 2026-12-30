// ACPSpareSession.swift — 备用 session（预先建好，改写时直接用，省掉 session/new 的时间）
import Foundation

struct ACPSessionInfo {
    let id: String
    let signature: String
    let configSummary: String
    let createdAt: Date
    var fromSpare = false
}

/// 一条连接的备用 session：有没有、是不是正在建、谁在等它。只在 q 上使用
final class ACPSpareSession {
    private(set) var current: ACPSessionInfo?
    private(set) var creating = false
    private var waiters: [(Result<ACPSessionInfo, ACPRewriteError>) -> Void] = []
    private var replenishItem: DispatchWorkItem?
    private static let maxAge: TimeInterval = 30 * 60
    /// 正在退出：此刻还在创建中的备用 session 一建好就归档，不再保留
    var discardNew = false

    private let q: DispatchQueue
    /// 拥有它的连接（建 session、归档都经过它）
    private weak var conn: ACPAgentConnection?

    init(queue: DispatchQueue, conn: ACPAgentConnection) { q = queue; self.conn = conn }

    /// 拿一个可用 session：优先用备用的；正在建备用的就等它；否则现建。
    func acquire(prefs: ACPPrefs, timeout: TimeInterval, _ done: @escaping (Result<ACPSessionInfo, ACPRewriteError>) -> Void) {
        guard let conn else { return }
        cancelReplenish()
        let sig = prefs.signature(for: conn.agent)
        if var s = current {
            current = nil
            if s.signature == sig && Date().timeIntervalSince(s.createdAt) < Self.maxAge {
                s.fromSpare = true
                done(.success(s))
                return
            }
            conn.disposeSession(s.id)
        }
        if creating {
            waiters.append { [weak self, weak conn] r in
                guard let self, let conn else { return }
                switch r {
                case .success(var s) where s.signature == sig:
                    self.current = nil
                    s.fromSpare = true
                    done(.success(s))
                case .success(let s):
                    self.current = nil
                    conn.disposeSession(s.id)
                    conn.createSession(prefs: prefs, timeout: timeout, done)
                case .failure(let e):
                    done(.failure(e))
                }
            }
            return
        }
        conn.createSession(prefs: prefs, timeout: timeout, done)
    }

    /// 改写超时/取消后没用上的 session 留作备用
    func offer(_ s: ACPSessionInfo) {
        guard let conn else { return }
        if !conn.practice && !discardNew && current == nil && !creating { var x = s; x.fromSpare = false; current = x }
        else { conn.disposeSession(s.id) }
    }

    /// 预先建好下一个 session（连接已经就绪时才调）
    func replenish(prefs: ACPPrefs, _ done: @escaping (Result<ACPSessionInfo, ACPRewriteError>) -> Void) {
        guard let conn else { return }
        if let s = current {
            if s.signature == prefs.signature(for: conn.agent) { done(.success(s)); return }
            current = nil
            conn.disposeSession(s.id)
        }
        if creating { waiters.append(done); return }
        creating = true
        waiters.append(done)
        conn.createSession(prefs: prefs, timeout: 60) { [weak self, weak conn] r in
            guard let self, let conn else { return }
            self.creating = false
            if case .success(let s) = r {
                if self.discardNew { conn.disposeSession(s.id) } else { self.current = s }
            }
            conn.checkStopReady()
            let w = self.waiters
            self.waiters.removeAll()
            for cb in w { cb(r) }
        }
    }

    func scheduleReplenish(prefs: ACPPrefs) {
        replenishItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.conn?.replenishSpare(prefs: prefs) { _ in }
        }
        replenishItem = item
        q.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    func cancelReplenish() { replenishItem?.cancel(); replenishItem = nil }

    /// 拿走备用的（退出前归档用）
    func take() -> ACPSessionInfo? {
        defer { current = nil }
        return current
    }

    /// 进程没了：备用的、正在建的都作废。返回还在等的，由连接按自己的先后顺序告诉它们
    func reset() -> [(Result<ACPSessionInfo, ACPRewriteError>) -> Void] {
        current = nil
        creating = false
        defer { waiters.removeAll() }
        return waiters
    }
}
