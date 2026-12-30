// AskDispatch.swift — 说给 AI 的一句（或字条在输入框上发出的一句）是改写还是提问，提问交给哪份对话
import Cocoa

final class AskDispatch {
    struct Spoken {
        let text: String
        /// 对着的输入框；nil = 不在输入框上
        let field: AskField?
        /// 输入框里的原文（读不到是 nil）
        let fieldText: String?
        let scene: AskScene?
        let carry: AskCarry
        /// 字条上自己选了「改写」
        let forceRewrite: Bool
        let anchor: CGPoint
        let agent: AIService
        /// 第几段（日志用）
        let sid: Int
    }
    /// 语音和手势那边要跟着做的
    struct Steps {
        /// 这一句还算数：没取消、没开新的一段、服务没换（不算数的顺便取消掉）
        let valid: () -> Bool
        /// 语音这一段到此为止，回到空闲
        let finish: () -> Void
        /// 不算数了：只收尾，别的都不动
        let abandon: () -> Void
        /// 没办成：话留着
        let lost: () -> Void
        /// 改好了：写回输入框
        let applyRewrite: (String) -> Void
    }

    private let asks: AgentAsks
    private let hud: HUDController

    init(asks: AgentAsks, hud: HUDController) { self.asks = asks; self.hud = hud }

    /// AI：不在输入框 → 直接交给完整能力的 Agent；在输入框 → 先用快速模型判断「改写」还是「提问」（顺便判断接着哪个对话问）。
    /// 提问时按「接着问还是新开」（AgentRouter）决定进哪个对话：不在输入框里用本地规则；在输入框里用快速判断回的 route，没回 / 失败用本地规则
    func run(_ s: Spoken, _ steps: Steps) {
        let text = s.text, scene = s.scene, carry = s.carry, anchor = s.anchor, agent = s.agent, sid = s.sid, source = s.fieldText
        let finish = steps.finish, lost = steps.lost, applyRewrite = steps.applyRewrite
        guard let target = s.field else {
            let d = asks.routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ Agent（\(agent.displayName)）· \(d.summary)")
            hud.dismiss(animated: true)
            finish()
            asks.ask(d, AgentAsk(question: d.utterance, context: nil, scene: scene, anchor: anchor, agent: agent, spoken: text, carry: carry))
            return
        }
        // 字条上自己选了「改写」、输入框里有字：不判断，直接改（输入框是空的就照常判断，由模型来写）
        if s.forceRewrite, let src = source, !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hud.showProcessing()
            Log.info("AI #\(sid)：「\(text)」→ 选的是改写，不判断（输入框原文 \(src.count) 字）")
            ACPRewriter.shared.rewrite(text: src, instruction: text, agent: agent, timeout: 45) { [weak self] r in
                guard let self else { return }
                guard steps.valid() else { steps.abandon(); return }
                switch r {
                case .success(let out): applyRewrite(out)
                case .failure(let e):
                    finish()
                    lost()
                    Log.info("AI #\(sid)：改写没成（\(e.localizedDescription)）")
                    self.hud.showResult(.fail("没改成，再试一次"))
                }
            }
            return
        }
        // 一看就是在问（问句、没有改写类的说法）：不等快速模型（它要读整段输入框，长的要好几秒），本地判断去向，直接交给 Agent
        if !s.forceRewrite, AgentRouter.localIntent(text) == .question {
            finish()
            let d = asks.routeDecision(text, scene: scene, hint: nil)
            Log.info("AI #\(sid)：「\(text)」→ 一看就是在问，不等快速判断 · \(d.summary)")
            hud.dismiss(animated: true)
            asks.ask(d, AgentAsk(question: d.utterance, context: source, scene: scene, anchor: anchor, agent: agent, origin: target,
                            spoken: text, carry: carry))
            return
        }
        hud.showProcessing()
        // 规则定不了去向时，同一次调用顺便判断接着哪个对话（候选给编号、主题、最后一问、应用和窗口）；
        // 是提问就不等回答正文（反正交给完整的 Agent），mode 和 route 一到就收。输入框很长时只给开头和结尾，判断出要改写再带全文问一次
        let judge = AgentRouter.candidatesToJudge(utterance: text, candidates: asks.routeCandidates(), main: asks.mainKey)
        let excerpt = source.flatMap { AgentRouter.classifyExcerpt($0) }
        guard steps.valid() else { steps.abandon(); return }
        Log.info("AI #\(sid)：「\(text)」→ 判断改写/提问（输入框原文 \(source?.count ?? 0) 字\(excerpt == nil ? "" : "，只给节选")\(judge.isEmpty ? "" : "；顺便判断接着哪个对话，\(judge.count) 个候选")）")
        ACPRewriter.shared.respondRouted(utterance: text, fieldText: excerpt ?? source ?? "", scene: scene?.brief, candidates: judge,
                                         agent: agent, timeout: 30, finishEarly: true, modeOnly: excerpt != nil) { [weak self] result in
            guard let self else { return }
            guard steps.valid() else { steps.abandon(); return }
            var hint: RouteHint?
            switch result {
            case .success(let r):
                if case .rewrite(let out) = r.reply {
                    guard excerpt != nil, out.isEmpty else { applyRewrite(out); return }
                    // 节选判断出要改写：带全文再问一次（这次要它写出改好的全文）
                    Log.info("AI #\(sid)：节选判断是改写 → 带全文改写")
                    guard steps.valid() else { steps.abandon(); return }
                    ACPRewriter.shared.respond(utterance: text, fieldText: source ?? "", scene: scene?.brief, agent: agent, timeout: 45) { r2 in
                        guard steps.valid() else { steps.abandon(); return }
                        switch r2 {
                        case .success(.rewrite(let full)): applyRewrite(full)
                        case .success(.answer), .failure:
                            finish()
                            lost()
                            self.hud.showResult(.fail("没改成，再说一次试试"))
                        }
                    }
                    return
                }
                finish()
                hint = r.route
                if !judge.isEmpty && hint == nil { Log.info("AI #\(sid)：快速判断没回能用的 route → 本地判断接着问还是新开") }
            case .failure(let e):
                finish()
                Log.info("AI #\(sid)：快速判断没成（\(e.localizedDescription)）→ 当提问，本地判断接着问还是新开")
            }
            // 提问：交给完整能力的 Agent（能联网、读文件、多步执行），输入框内容作为上下文
            let d = self.asks.routeDecision(text, scene: scene, hint: hint)
            Log.info("AI #\(sid)：接着问还是新开 → \(d.summary)")
            self.hud.dismiss(animated: true)
            // 长按落在输入框上：记下它（草稿卡上「插入到 <App>」插回这里）
            self.asks.ask(d, AgentAsk(question: d.utterance, context: source, scene: scene, anchor: anchor, agent: agent, origin: target,
                                 spoken: text, carry: carry))
        }
    }
}
