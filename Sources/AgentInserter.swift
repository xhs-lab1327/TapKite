// AgentInserter.swift — 插入到发起时的输入框（阶段 5b，审阅页 #insert；先后和兜底的规矩在 AgentInsertFlow，怎么读写输入框由语音那边给，见 FieldInsertion）
import Foundation

final class AgentInserter<Field> {
    /// 插入 / 撤销在这条队列上做（AX 调用会阻塞；TextInserter 自己也有锁，和语音输入不会同时插）
    private let insertQueue = DispatchQueue(label: "tapkite.agent-insert", qos: .userInitiated)
    private let insertFlow: AgentInsertFlow<Field>
    /// 插进去以后那个输入框现在在哪、日志里怎么写、实际插进去的是哪段字
    private let frame: (Field) -> CGRect
    private let summary: (Field) -> String
    private let prepare: (String) -> String

    init(flow: AgentInsertFlow<Field>, frame: @escaping (Field) -> CGRect, summary: @escaping (Field) -> String, prepare: @escaping (String) -> String) {
        insertFlow = flow
        self.frame = frame
        self.summary = summary
        self.prepare = prepare
    }

    /// 卡片上点了「插入到 <App>」：按 AgentInsertFlow 插回去（后台），插进去了原输入框亮一下边框（AX 给不了插进去那段字的位置，高亮整个框）
    func insertFromCard(_ text: String, origin: Field?, done: @escaping (AgentInsertOutcome) -> Void) {
        let flow = insertFlow, frame = frame, summary = summary, prepare = prepare, insertQueue = insertQueue
        insertQueue.async {
            let r = flow.run(text, origin: origin)
            var ring: CGRect?
            if case .inserted(let f, _, _, _) = r { ring = frame(f) }
            DispatchQueue.main.async {
                switch r {
                case .inserted(let f, let app, let elsewhere, let before):
                    Log.info("插入到 \(app)：\(elsewhere ? "原来的输入框不在了 → 插到它现在聚焦的输入框" : "插回发起时的输入框")（\(summary(f))，插入前的全文\(before == nil ? "读不到，撤销用 ⌘Z" : "记下了")）")
                    if let ring, ring.width > 2, ring.height > 2 { AgentWindowPing.flash(ring) }
                    let inserted = prepare(text)
                    done(.inserted(app: app, elsewhere: elsewhere, undo: { finish in
                        insertQueue.async {
                            let ok = flow.undo(inserted, field: f, before: before)
                            DispatchQueue.main.async {
                                Log.info("撤销插入（\(app)）：\(ok ? "✓" : "✗")")
                                finish(ok)
                            }
                        }
                    }))
                case .notFound:
                    Log.info("插入：\(origin == nil ? "发起时不在输入框上" : "原来的输入框不在了，那个应用也没有聚焦的输入框") → 复制")
                    done(.copied(nil))
                case .failed(let why):
                    Log.info("插入没成（\(why)）→ 复制")
                    done(.copied(why.hasSuffix("modifiers-held") ? "松开按着的键再试" : "没能插进去"))
                }
            }
        }
    }
}
