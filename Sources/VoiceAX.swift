// VoiceAX.swift — 语音输入和场景读取共用的 AX 小工具：一次读多个属性、位置大小、选区、焦点元素。只在后台线程调用
import Cocoa
import ApplicationServices

let vtTrue: CFTypeRef = kCFBooleanTrue
let vtOwnPid: pid_t = getpid()

enum AXAttr {
    case value(CFTypeRef)
    case error(AXError)
    var value: CFTypeRef? { if case .value(let v) = self { return v }; return nil }
    var bool: Bool? { (value as? NSNumber)?.boolValue }
    var string: String? { value as? String }
}

enum FrameRead {
    case ok(CGRect)
    case gone   // 元素已销毁 / 没有位置
    case busy   // 目标应用无响应（超时）
}

enum ProbeOutcome {
    case focus(TextFocus)
    case none
    case unknown   // 目标应用暂时无响应：保持现状，不要因此收起按钮
}

enum VoiceAX {
    static let elementTimeout: Float = 0.4

    @discardableResult
    static func timed(_ e: AXUIElement, _ t: Float = elementTimeout) -> AXUIElement {
        AXUIElementSetMessagingTimeout(e, t)
        return e
    }

    /// 一次 IPC 读取多个属性；每一项要么是值，要么是该项的错误。
    /// 个别应用（Java、老 Carbon）不支持批量读取：此时逐个读取。
    static func copy(_ el: AXUIElement, _ names: [String]) -> (AXError, [AXAttr]) {
        var out: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(el, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        if err != .success && err != .cannotComplete && err != .invalidUIElement {
            return copyOneByOne(el, names)
        }
        guard err == .success, let out else { return (err == .success ? .failure : err, []) }
        let arr = (out as NSArray) as [AnyObject]
        guard arr.count == names.count else { return (.failure, []) }
        return (.success, arr.map { v -> AXAttr in
            if CFGetTypeID(v) == AXValueGetTypeID() {
                let av = v as! AXValue
                if AXValueGetType(av) == .axError {
                    var e = AXError.failure
                    _ = AXValueGetValue(av, .axError, &e)
                    return .error(e)
                }
            }
            return .value(v)
        })
    }

    private static func copyOneByOne(_ el: AXUIElement, _ names: [String]) -> (AXError, [AXAttr]) {
        var out: [AXAttr] = []
        var anyValue = false
        for n in names {
            var v: CFTypeRef?
            let e = AXUIElementCopyAttributeValue(el, n as CFString, &v)
            if e == .cannotComplete { return (.cannotComplete, []) }
            if e == .invalidUIElement { return (.invalidUIElement, []) }
            if e == .success, let v { out.append(.value(v)); anyValue = true } else { out.append(.error(e)) }
        }
        return (anyValue ? .success : .failure, out)
    }

    static func settable(_ el: AXUIElement, _ name: String) -> Bool? {
        var b = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(el, name as CFString, &b) == .success else { return nil }
        return b.boolValue
    }

    static func parent(_ el: AXUIElement) -> AXUIElement? {
        el.element(kAXParentAttribute).map { timed($0) }
    }

    static func readFrame(_ el: AXUIElement) -> FrameRead {
        let (err, v) = copy(el, [kAXPositionAttribute, kAXSizeAttribute])
        if err == .cannotComplete { return .busy }
        guard err == .success, v.count == 2 else { return .gone }
        for a in v { if case .error(let e) = a { return e == .cannotComplete ? .busy : .gone } }
        var p = CGPoint.zero, s = CGSize.zero
        guard let pv = v[0].value, CFGetTypeID(pv) == AXValueGetTypeID(), AXValueGetValue(pv as! AXValue, .cgPoint, &p),
              let sv = v[1].value, CFGetTypeID(sv) == AXValueGetTypeID(), AXValueGetValue(sv as! AXValue, .cgSize, &s)
        else { return .gone }
        return .ok(CGRect(origin: p, size: s))
    }

    static func selectedRange(_ el: AXUIElement) -> CFRange? {
        guard let v = el.rawAttribute(kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange(location: 0, length: 0)
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }

    @discardableResult
    static func setSelectedRange(_ el: AXUIElement, _ r: CFRange) -> Bool {
        var r = r
        guard let v = AXValueCreate(.cfRange, &r) else { return false }
        return el.set(kAXSelectedTextRangeAttribute, v)
    }

    static func numberOfCharacters(_ el: AXUIElement) -> Int? {
        (el.rawAttribute(kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
    }

    /// 应用的焦点元素：(错误码, 元素)
    static func focusedElement(ofApp pid: pid_t) -> (AXError, AXUIElement?) {
        var v: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AX.app(pid), kAXFocusedUIElementAttribute as CFString, &v)
        guard err == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return (err == .success ? .noValue : err, nil) }
        return (.success, timed(v as! AXUIElement))
    }

    static func windowLayer(_ wid: CGWindowID) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
              let d = list.first else { return nil }
        return d[kCGWindowLayer as String] as? Int
    }

    private static var bundleCache: [pid_t: String] = [:]
    private static let cacheLock = NSLock()
    static func bundleID(_ pid: pid_t) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let b = bundleCache[pid] { return b.isEmpty ? nil : b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        bundleCache[pid] = b ?? ""
        return b
    }
}
