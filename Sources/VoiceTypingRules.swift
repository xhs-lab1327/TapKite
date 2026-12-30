// VoiceTypingRules.swift — 输入框语音输入的判断和文字整理（纯计算，不碰界面、不做 AX 调用）：
// 哪些元素算输入框、文字怎么整理和切段、插入前后有没有变、麦克风按钮摆在哪。测试见 Tests/VoiceTypingTests
import Foundation
import CoreGraphics
import ApplicationServices

// MARK: - 是不是输入框

/// 判定结果
enum TextInputKind: Equatable {
    case editable   // 可输入
    case secure     // 密码框（一律排除）
    case readOnly   // 文本控件但只读
    case notText
}

/// 判定所需的元素特征（纯数据，便于测试）。nil 表示「应用没有回答 / 不支持该查询」。
struct TextTraits {
    var role: String?
    var subrole: String? = nil
    /// AXEditable（网页元素提供）
    var editable: Bool? = nil
    /// AXValue 是否可设置
    var valueSettable: Bool? = nil
    /// AXSelectedText 是否可设置
    var selectedTextSettable: Bool? = nil
    var enabled: Bool? = nil
    var isWebContent = false
    var bundleID: String? = nil
}

enum TextInputRules {
    /// 规范的文本输入角色（AXSearchField 通常是 AXTextField 的子角色，这里也接受直接作为角色的情况）
    static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
    static let secureSubrole = "AXSecureTextField"
    /// 明确不是文本输入的角色（其中不少 AXValue 可设置：滑块、复选框、分段控件……）
    static let nonTextRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXRadioGroupRole, kAXSliderRole, kAXIncrementorRole,
        kAXScrollBarRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole,
        "AXMenuBarItem", kAXImageRole, kAXWindowRole, kAXSheetRole, kAXDrawerRole, kAXApplicationRole,
        kAXSplitterRole, kAXColorWellRole, kAXDisclosureTriangleRole, kAXTabGroupRole, kAXToolbarRole,
        kAXProgressIndicatorRole, kAXBusyIndicatorRole, kAXLevelIndicatorRole, kAXValueIndicatorRole,
        kAXRelevanceIndicatorRole, kAXRulerRole, kAXRulerMarkerRole, kAXGrowAreaRole, kAXHandleRole,
        "AXDockItem", "AXDateField", "AXTimeField", "AXSystemWide", "AXStepper",
    ]
    /// 向上查找时到这些角色就停止
    static let stopRoles: Set<String> = [kAXWindowRole, kAXSheetRole, kAXApplicationRole, "AXWebArea", kAXMenuBarRole, kAXMenuRole]
    /// 终端：主视图是只读的 AXTextArea，但用户确实在里面「打字」（插入走键入/粘贴）
    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby",
    ]

    /// 角色判定表
    static func classify(_ t: TextTraits) -> TextInputKind {
        guard let role = t.role, !role.isEmpty else { return .notText }
        if t.subrole == secureSubrole || role == secureSubrole { return .secure }
        if nonTextRoles.contains(role) { return .notText }
        if t.enabled == false { return .notText }
        let signals = [t.editable, t.valueSettable, t.selectedTextSettable]
        if textRoles.contains(role) {
            if signals.contains(where: { $0 == true }) { return .editable }
            if role == kAXTextAreaRole, let b = t.bundleID, terminalBundleIDs.contains(b) { return .editable }
            if signals.contains(where: { $0 == false }) { return .readOnly }
            return .editable   // 全部未知（应用没实现「可设置」查询）：宽松处理
        }
        // 其他角色（网页 contenteditable、自定义文本视图……）
        if t.editable == true || t.selectedTextSettable == true { return .editable }
        if t.valueSettable == true && t.isWebContent { return .editable }
        return .notText
    }

    /// 用祖先（滚动区域、窗口）的 frame 裁剪控件 frame，得到可见部分
    static func clip(_ frame: CGRect, by clips: [CGRect]) -> CGRect {
        var r = frame.standardized
        for c in clips where !c.isNull && c.width > 0 && c.height > 0 {
            r = r.intersection(c.standardized)
            if r.isNull { return .null }
        }
        return r
    }

    /// 可见部分是否足够放按钮
    static func isUsable(_ r: CGRect) -> Bool { !r.isNull && r.width >= 2 && r.height >= 2 }
}

// MARK: - 要插入的文字

enum TextInsertRules {
    /// 一次键入事件最多携带的 UTF-16 单元数（系统上限 20）
    static let maxUnitsPerEvent = 16

    /// 去掉首尾空白
    static func prepare(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 键入用文本：换行 / 制表 → 空格（避免触发「发送」或切换焦点），去掉其他控制字符（如退格、Esc）
    static func typingSafe(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for s in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch s.value {
            case 0x0A, 0x0D, 0x09, 0x0B, 0x0C, 0x85, 0x2028, 0x2029: out.append(" ")
            case 0x00...0x1F, 0x7F: continue
            default: out.append(s)
            }
        }
        return String(out)
    }

    /// 按字符（字素簇）切分，每段 ≤ maxUTF16 个 UTF-16 单元，不拆开代理对与组合字符；
    /// 单个字素簇本身超长（极端组合序列）时才按 Unicode 标量拆（仍不拆代理对）。
    static func chunks(_ text: String, maxUTF16: Int = maxUnitsPerEvent) -> [String] {
        let limit = max(2, maxUTF16)
        var out: [String] = []
        var cur = ""
        var curLen = 0
        for ch in text {
            let n = ch.utf16.count
            if n > limit {
                if !cur.isEmpty { out.append(cur); cur = ""; curLen = 0 }
                var part = String.UnicodeScalarView()
                var partLen = 0
                for s in ch.unicodeScalars {
                    let l = s.utf16.count
                    if partLen + l > limit { out.append(String(part)); part = String.UnicodeScalarView(); partLen = 0 }
                    part.append(s)
                    partLen += l
                }
                if !part.isEmpty { out.append(String(part)) }
                continue
            }
            if curLen + n > limit { out.append(cur); cur = ""; curLen = 0 }
            cur.append(ch)
            curLen += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// 一个按键步骤
    struct KeyStroke: Equatable {
        let keyCode: CGKeyCode
        let down: Bool
        let flags: CGEventFlags
        let delayAfter: TimeInterval
    }

    /// ⌘V 的完整修饰键生命周期：⌘↓ →（50ms）V↓ →（100ms）V↑ →（50ms）⌘↑（与 SystemActions.chordPlan 一致）
    static func pastePlan(vKeyCode: CGKeyCode) -> [KeyStroke] {
        [
            KeyStroke(keyCode: 55, down: true, flags: .maskCommand, delayAfter: 0.05),
            KeyStroke(keyCode: vKeyCode, down: true, flags: .maskCommand, delayAfter: 0.10),
            KeyStroke(keyCode: vKeyCode, down: false, flags: .maskCommand, delayAfter: 0.05),
            KeyStroke(keyCode: 55, down: false, flags: [], delayAfter: 0),
        ]
    }

    /// 插入前后的文本状态（用于验证 AX 插入确实生效）
    struct TextState {
        var value: String?
        var count: Int?
        var selection: CFRange?
    }

    enum TextChange: Equatable { case changed, unchanged, unknown }

    /// 比较插入前后：优先比较完整文本；拿不到文本时比较字符数（插入长度恰好等于选区长度时无法判断）
    static func compare(_ before: TextState, _ after: TextState, expectedDelta: Int) -> TextChange {
        if let a = before.value, let b = after.value { return a == b ? .unchanged : .changed }
        if let a = before.count, let b = after.count {
            if a != b { return .changed }
            return expectedDelta == 0 ? .unknown : .unchanged
        }
        return .unknown
    }
}

// MARK: - 麦克风按钮摆在哪

enum MicBubbleLayout {
    /// 按钮直径
    static let diameter: CGFloat = 26
    /// 距控件右内缘
    static let innerInset: CGFloat = 4
    /// 多行文本区域：右下角内缩
    static let tallInset: CGFloat = 8
    /// 放到控件外侧时的间距
    static let outerGap: CGFloat = 6
    /// 超过这个高度视为多行文本区域：按钮放在右下角（像聊天输入框），而不是垂直居中
    static let tallThreshold: CGFloat = 60

    /// 按钮位置（CG 坐标，大小 = diameter）。纯函数：
    /// - 普通单行输入框：右侧内缘、垂直居中；
    /// - 多行文本区域（高 > tallThreshold）：右下角内缩；
    /// - 控件太矮（< 18pt）或太窄（< 120pt）：放到控件右外侧；右外侧超出屏幕时放回控件内缘，控件小到放不下则放左外侧；
    /// - 最后限制在屏幕可用区域内并取整。visible 为 .null 时不限制。
    static func bubbleFrame(for fieldFrame: CGRect, screen visible: CGRect) -> CGRect {
        let d = diameter
        let f = fieldFrame.standardized
        let hasScreen = !visible.isNull && visible.width > d + 4 && visible.height > d + 4
        var x: CGFloat
        var y: CGFloat = f.midY - d / 2
        if f.height < 18 || f.width < 120 {
            x = f.maxX + outerGap
            if hasScreen && x + d > visible.maxX - 2 {
                x = f.maxX - innerInset - d
                if f.width < d + innerInset * 2 + 8 && f.minX - outerGap - d >= visible.minX + 2 {
                    x = f.minX - outerGap - d
                }
            }
        } else if f.height > tallThreshold {
            x = f.maxX - tallInset - d
            y = f.maxY - tallInset - d
        } else {
            x = f.maxX - innerInset - d
        }
        if hasScreen {
            x = min(max(x, visible.minX + 2), visible.maxX - 2 - d)
            y = min(max(y, visible.minY + 2), visible.maxY - 2 - d)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: d, height: d)
    }
}
