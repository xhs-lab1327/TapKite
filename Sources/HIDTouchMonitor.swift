// HIDTouchMonitor.swift — 在 HID 事件系统层只读观察随航数字化仪的原始触点
// 背景：随航触摸在 AppKit/Quartz 层只投递给被命中窗口的手势识别器，全局监听看不到；
// 但 hidutil 能列出随航虚拟数字化仪（UsagePage 0x0D / Usage 0x04）。若能在 HID 事件系统层读到手指坐标，
// 就能在任何应用上方识别三指手势，而不拦截一指/二指操作。
// 使用私有 API IOHIDEventSystemClient*（hidutil 同款），只读，不过滤、不修改事件。
import Foundation
import IOKit

private typealias HIDEventCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void

@_silgen_name("IOHIDEventSystemClientCreateWithType")
private func HIDClientCreateWithType(_ a: CFAllocator?, _ type: Int32, _ props: CFDictionary?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientRegisterEventCallback")
private func HIDClientRegisterEventCallback(_ c: AnyObject, _ cb: HIDEventCallback, _ target: UnsafeMutableRawPointer?, _ refcon: UnsafeMutableRawPointer?)
@_silgen_name("IOHIDEventSystemClientScheduleWithRunLoop")
private func HIDClientSchedule(_ c: AnyObject, _ rl: CFRunLoop, _ mode: CFString)
@_silgen_name("IOHIDEventSystemClientUnscheduleWithRunLoop")
private func HIDClientUnschedule(_ c: AnyObject, _ rl: CFRunLoop, _ mode: CFString)
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func HIDClientCopyServices(_ c: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func HIDServiceCopyProperty(_ s: UnsafeRawPointer, _ key: CFString) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetType")
private func HIDEventGetType(_ e: UnsafeRawPointer) -> UInt32
@_silgen_name("IOHIDEventGetFloatValue")
private func HIDEventGetFloat(_ e: UnsafeRawPointer, _ f: UInt32) -> Double
@_silgen_name("IOHIDEventGetIntegerValue")
private func HIDEventGetInt(_ e: UnsafeRawPointer, _ f: UInt32) -> Int
@_silgen_name("IOHIDEventGetChildren")
private func HIDEventGetChildren(_ e: UnsafeRawPointer) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDEventGetSenderID")
private func HIDEventGetSenderID(_ e: UnsafeRawPointer) -> UInt64

/// 数字化仪事件字段（IOHIDEventFieldBase(kIOHIDEventTypeDigitizer=11) + 序号）
enum DigField: UInt32 {
    case x = 0, y, z, buttonMask, type, index, identity, eventMask, range, touch, pressure
    var id: UInt32 { (11 << 16) | rawValue }
}

struct HIDFinger {
    let identity: Int
    let x: Double, y: Double     // 归一化 0…1（设备坐标）
    let touch: Bool
    let range: Bool
}

final class HIDTouchMonitor {
    static let shared = HIDTouchMonitor()

    /// 所有手指帧回调（主线程）：发送者 ID、手指列表
    var onFrame: ((UInt64, [HIDFinger]) -> Void)?

    private var clients: [(type: Int32, client: AnyObject)] = []
    private var probeUntil: TimeInterval = 0
    private var counts: [String: Int] = [:]
    private var lastLog: [Int32: TimeInterval] = [:]
    private var lastFingerCount: [Int32: Int] = [:]
    private(set) var receivingDigitizer = false

    // MARK: 探针

    /// 列出 HID 服务，并用多种客户端类型订阅事件，记录 seconds 秒内收到的数字化仪事件
    func probe(seconds: TimeInterval) {
        stop()
        counts = [:]
        probeUntil = ProcessInfo.processInfo.systemUptime + seconds
        Log.diag("HID 探针开始 \(Int(seconds))s")
        for t: Int32 in [1, 2, 4, 0, 3] {  // Monitor, Passive, Simple, Admin, RateControlled
            guard let c = HIDClientCreateWithType(kCFAllocatorDefault, t, nil)?.takeRetainedValue() else {
                Log.diag("HID 客户端类型 \(t)：创建失败"); continue
            }
            if t == 1, let arr = HIDClientCopyServices(c)?.takeRetainedValue() as? [AnyObject] {
                var lines: [String] = []
                for s in arr {
                    let p = UnsafeRawPointer(Unmanaged.passUnretained(s).toOpaque())
                    func prop(_ k: String) -> String { HIDServiceCopyProperty(p, k as CFString).map { "\($0.takeRetainedValue())" } ?? "-" }
                    let page = prop("PrimaryUsagePage"), usage = prop("PrimaryUsage")
                    if page == "13" { lines.append("服务 page=\(page) usage=\(usage) product=\(prop("Product")) transport=\(prop("Transport")) vendor=\(prop("VendorID")) productID=\(prop("ProductID"))") }
                }
                Log.diag("HID 数字化仪服务：\(lines.isEmpty ? "无" : "\n" + lines.joined(separator: "\n"))")
            }
            let refcon = UnsafeMutableRawPointer(bitPattern: Int(t) + 1)
            HIDClientRegisterEventCallback(c, { target, refcon, sender, event in
                guard let event else { return }
                let t = Int32(Int(bitPattern: refcon) - 1)
                HIDTouchMonitor.shared.handle(clientType: t, event: UnsafeRawPointer(event))
            }, nil, refcon)
            HIDClientSchedule(c, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            clients.append((t, c))
            Log.diag("HID 客户端类型 \(t)：已订阅")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            Log.diag("HID 探针结束：事件计数 \(self.counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
            self.stop()
        }
    }

    func stop() {
        for (_, c) in clients { HIDClientUnschedule(c, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) }
        clients.removeAll()
    }

    private func fingers(of e: UnsafeRawPointer) -> [HIDFinger] {
        var out: [HIDFinger] = []
        if let arr = HIDEventGetChildren(e)?.takeUnretainedValue() {
            for i in 0..<CFArrayGetCount(arr) {
                guard let raw = CFArrayGetValueAtIndex(arr, i) else { continue }
                let ch = UnsafeRawPointer(raw)
                guard HIDEventGetType(ch) == 11 else { continue }
                out.append(HIDFinger(identity: HIDEventGetInt(ch, DigField.identity.id),
                                     x: HIDEventGetFloat(ch, DigField.x.id), y: HIDEventGetFloat(ch, DigField.y.id),
                                     touch: HIDEventGetInt(ch, DigField.touch.id) != 0,
                                     range: HIDEventGetInt(ch, DigField.range.id) != 0))
            }
        }
        return out
    }

    private func handle(clientType t: Int32, event e: UnsafeRawPointer) {
        let type = HIDEventGetType(e)
        let now = ProcessInfo.processInfo.systemUptime
        let key = "c\(t)/type\(type)"
        counts[key, default: 0] += 1
        guard type == 11 else { return }       // 只关心数字化仪；其它类型只计数，不记录内容
        receivingDigitizer = true
        let fs = fingers(of: e)
        let touching = fs.filter { $0.touch }
        let sender = HIDEventGetSenderID(e)
        if now < probeUntil {
            let changed = lastFingerCount[t] != touching.count
            if changed || now - (lastLog[t] ?? 0) > 0.12 {
                lastLog[t] = now
                lastFingerCount[t] = touching.count
                let parent = String(format: "x=%.3f y=%.3f touch=%d range=%d mask=0x%x", HIDEventGetFloat(e, DigField.x.id), HIDEventGetFloat(e, DigField.y.id),
                                    HIDEventGetInt(e, DigField.touch.id), HIDEventGetInt(e, DigField.range.id), HIDEventGetInt(e, DigField.eventMask.id))
                let fl = fs.map { String(format: "#%d(%.3f,%.3f)%@", $0.identity, $0.x, $0.y, $0.touch ? "●" : "○") }.joined(separator: " ")
                Log.diag("HID c\(t) sender=0x\(String(sender, radix: 16)) 手指=\(touching.count)/\(fs.count) \(parent) \(fl)")
            }
        }
        if t == 1 || clients.count == 1 { onFrame?(sender, fs) }
    }
}
