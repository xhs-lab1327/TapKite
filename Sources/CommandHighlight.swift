// CommandHighlight.swift — 说完一句指令，目标窗口的蓝框怎么办（纯函数）
import Foundation

enum CommandHighlight {
    enum HighlightEffect { case keep, hide, follow }

    /// 指令对目标窗口高亮的影响
    static func highlightEffect(of cmds: [Command]) -> HighlightEffect {
        var effect = HighlightEffect.keep
        for c in cmds {
            switch c {
            case .window(let a, nil):
                switch a {
                case .close, .minimize, .hideApp, .quitApp, .toggleFullScreen, .enterFullScreen, .exitFullScreen,
                     .newWindow, .newTab, .closeTab, .reload: return .hide
                default: effect = .follow
                }
            case .window(_, _?), .quitApp, .hideApp, .openApp: return .hide
            default: break
            }
        }
        return effect
    }
}
