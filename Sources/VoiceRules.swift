// VoiceRules.swift — 语音会话里的几条判断（纯函数）
import CoreGraphics
import Foundation

enum VoiceRules {
    /// 中文直接接上；前面以英文字母 / 标点结尾、后面以英文字母 / 数字开头时，中间加空格
    static func join(_ a: String, _ b: String) -> String {
        let b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = a.last else { return b }
        guard let first = b.first else { return a }
        let space = last.isASCII && !last.isWhitespace && first.isASCII && (first.isLetter || first.isNumber)
        return space ? a + " " + b : a + b
    }

    /// 说完后点哪里放光标：长按处；长按在输入框外围的留白里时，改点输入框里离它最近的位置（点留白不一定能聚焦输入框）
    static func clickPoint(_ p: CGPoint, in frame: CGRect) -> CGPoint {
        let r = frame.insetBy(dx: min(4, frame.width / 2), dy: min(3, frame.height / 2))
        return CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    /// 按住说话时该收到的松手丢了没有（随航偶尔丢失「抬起」）：说过话后停了一阵没有新内容，或一直没说话超过 8 秒，就当作已松手
    static func missedRelease(silent: Bool, idle: TimeInterval, dictation: Bool) -> Bool {
        let pause: TimeInterval = dictation ? 4 : 2.5
        return (!silent && idle > pause) || (silent && idle > 8)
    }
}
