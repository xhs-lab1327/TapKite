// WorkspaceService.swift — 检查登录和本机依赖，只有明确点「准备」才允许新用户下载组件。
import Foundation

struct WorkspaceServiceProbe {
    typealias Reply = (Result<Void, Error>) -> Void
    typealias WarmReply = (RewriteAgent, Bool) -> Void
    var check: (RewriteAgent, @escaping Reply) -> Void
    var install: (RewriteAgent, @escaping Reply) -> () -> Void
    var warm: ((@escaping WarmReply) -> Void)?
    var rewarm: ((RewriteAgent, @escaping WarmReply) -> Void)?
    var warmTimeout: TimeInterval = 90

    static let local = Self(check: ACPRewriter.checkLocalService, install: ACPRewriter.prepareLocalService,
                            warm: { AIAgentSelector.prewarm(completed: $0) },
                            rewarm: { AIAgentSelector.prewarm(startingWith: $0, completed: $1) })
    static let preview = Self(check: { _, done in done(.success(())) },
                              install: { _, done in done(.failure(ACPRewriteError.cancelled)); return {} })
}

struct WorkspaceService: Equatable {
    enum Phase: Equatable {
        case idle, signedOut, checking, warming, startFailed, missing, preparing, failed, blocked(String), ready
    }
    let agent: RewriteAgent
    let phase: Phase

    var canPrepare: Bool { phase == .missing || phase == .failed }
    var hint: String {
        let name = agent.displayName
        switch phase {
        case .idle: return ""
        case .signedOut:
            return agent.direct == nil ? "\(name) 还没登录。\(agent.loginHint)" : "本机没找到 \(agent.commandName) 命令"
        case .checking: return "正在检查 \(name) 的本机组件…"
        case .warming: return "正在启动 \(name)，就绪前 AI 手势不会收音或读取选区。"
        case .startFailed: return "\(name) 启动未成功，请重新检查。\nAI 手势不会收音或读取选区。"
        case .missing: return "\(name) 已登录，本机组件尚未就绪。准备时会先检查缓存，缺少时联网下载。"
        case .preparing: return "正在准备 \(name)，完成前 AI 手势不会收音或读取选区。"
        case .failed: return "下载未完成，请检查网络后重试。"
        case .blocked(let reason): return reason
        case .ready:
            if agent.direct != nil { return "使用本机的 \(agent.commandName) 命令，模型和登录跟随它自己的配置。" }
            return "\(name) 已登录，本机服务已就绪"
        }
    }
    static func outcome(agent: RewriteAgent, result: Result<Void, Error>, installing: Bool) -> Self {
        guard case .failure(let error) = result else { return Self(agent: agent, phase: .ready) }
        let phase: Phase
        if case .nodeMissing(let minimum) = error as? ACPRewriteError {
            phase = .blocked("请先安装 Node.js \(minimum) 或更高版本，再重新检查。")
        } else if agent.direct != nil {
            phase = .blocked("请检查本机的 \(agent.commandName) 命令和运行环境。")
        } else {
            phase = installing ? .failed : .missing
        }
        return Self(agent: agent, phase: phase)
    }
}
