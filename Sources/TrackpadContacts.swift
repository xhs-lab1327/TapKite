// TrackpadContacts.swift — 触控板上此刻有哪些手指（私有框架 MultitouchSupport，运行时载入；载不到就当不知道）
//
// 触控板的「按下」靠压力：按住说话十几秒，手指一松劲，按键就弹起来了，手指却还搭在板上。
// 指针长按接管后用它分辨「按键弹起、手指还在」（接着听）和「真的抬手」（结束）。
// 只记每根手指的编号和是否碰着板，不记位置。
import Foundation

final class TrackpadContacts {
    static let shared = TrackpadContacts()

    /// 一根手指：哪块触控板 + 板上的编号（手指不离开板，编号就不变）
    struct Finger: Hashable { let device: UInt; let id: Int32 }

    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias SetCallback = @convention(c) (UnsafeMutableRawPointer?, Callback?) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias Family = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?) -> Int32

    private struct API {
        let createList: CreateList, register: SetCallback, start: Start
        let unregister: SetCallback?, stop: Stop?, family: Family?
    }
    private let api: API?

    // 主线程
    private var active = false
    private var devices: [UnsafeMutableRawPointer] = []
    private var lists: [CFArray] = []      // 设备对象一直留着：停掉后框架的线程可能还在回调，不能释放
    private var lastScan: TimeInterval = 0

    // 框架的线程写、主线程读：每块板最近一帧碰着板的手指
    private let lock = NSLock()
    private var frames: [UInt: (fingers: Set<Int32>, at: TimeInterval)] = [:]
    private var gotFrame = false           // 每次开始听只记一次「收到数据了」，日志里能看出框架在不在回调

    /// 最近一帧太久没更新就不算数（手指在板上时每秒上百帧；过时多半是设备断开或睡眠）
    private static let staleAfter: TimeInterval = 10

    private init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY) else {
            api = nil
            return
        }
        func sym<T>(_ name: String, _ type: T.Type) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: type) } }
        guard let c = sym("MTDeviceCreateList", CreateList.self), let r = sym("MTRegisterContactFrameCallback", SetCallback.self),
              let s = sym("MTDeviceStart", Start.self) else {
            api = nil
            return
        }
        api = API(createList: c, register: r, start: s, unregister: sym("MTUnregisterContactFrameCallback", SetCallback.self),
                  stop: sym("MTDeviceStop", Stop.self), family: sym("MTDeviceGetFamilyID", Family.self))
    }

    /// 跟着「触控板按住也算长按」开 / 关
    func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        if on { attach() } else { detach() }
    }

    /// 重新找一遍触控板（睡眠唤醒后框架可能不再回调；后来接上的妙控板也要重新找）
    func rescan() {
        guard active else { return }
        detach()
        attach()
    }

    /// 此刻碰着触控板的手指。nil = 不知道：框架不可用，或者刚才没收到触控板的数据
    func fingersNow() -> Set<Finger>? {
        guard api != nil, active else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        var out = Set<Finger>(), fresh = false
        lock.lock()
        for (d, f) in frames where now - f.at < 0.5 {
            fresh = true
            for id in f.fingers { out.insert(Finger(device: d, id: id)) }
        }
        lock.unlock()
        if !fresh, now - lastScan > 10 {
            // 正按着触控板却收不到数据：重新找一遍，下次就有了
            Log.diag("触控板手指：没收到数据，重新查找触控板")
            rescan()
        }
        return fresh && !out.isEmpty ? out : nil
    }

    /// 这些手指是不是都还碰着板
    func stillTouching(_ fingers: Set<Finger>) -> Bool {
        guard !fingers.isEmpty else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        return fingers.allSatisfy { f in
            guard let fr = frames[f.device], now - fr.at < Self.staleAfter else { return false }
            return fr.fingers.contains(f.id)
        }
    }

    private func attach() {
        guard let api, let raw = api.createList() else { return }
        let list = Unmanaged<CFArray>.fromOpaque(raw).takeRetainedValue()
        lists.append(list)
        for i in 0..<CFArrayGetCount(list) {
            guard let d = CFArrayGetValueAtIndex(list, i).map({ UnsafeMutableRawPointer(mutating: $0) }) else { continue }
            var family: Int32 = 0
            _ = api.family?(d, &family)
            if family == 112 || family == 113 { continue }   // 妙控鼠标的触摸面
            api.register(d, Self.callback)
            api.start(d, 0)
            devices.append(d)
        }
        lock.lock(); gotFrame = false; lock.unlock()
        lastScan = ProcessInfo.processInfo.systemUptime
        Log.diag("触控板手指：在听 \(devices.count) 块触控板")
    }

    private func detach() {
        if let api {
            for d in devices {
                api.unregister?(d, Self.callback)
                api.stop?(d)
            }
        }
        devices = []
        lock.lock(); frames = [:]; lock.unlock()
    }

    private func record(_ device: UInt, _ fingers: Set<Int32>, contacts: Int, states: () -> [Int32]) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        frames[device] = (fingers, now)
        let first = !gotFrame && contacts > 0
        if first { gotFrame = true }
        lock.unlock()
        // 第一帧有触点时记下原始状态值（3 刚碰到、4 按着…），日志里能看出框架在回调、字段也读对了
        if first {
            let st = states()
            DispatchQueue.main.async { Log.diag("触控板手指：收到触控板数据（\(contacts) 个触点，状态 \(st)，\(fingers.count) 根碰着板）") }
        }
    }

    /// 框架的线程上每帧回调一次（手指离开后还有最后一帧，里面没有碰着板的手指）
    private static let callback: Callback = { device, touches, count, _, _ in
        var fingers = Set<Int32>()
        let n = touches == nil ? 0 : max(Int(count), 0)
        func state(_ i: Int) -> Int32 { (touches! + i * 96).loadUnaligned(fromByteOffset: 20, as: Int32.self) }   // 每根手指 96 字节
        for i in 0..<n {
            let st = state(i)   // 1、2 靠近，3 刚碰到、4 按着，5 以后是在离开
            if st == 3 || st == 4 { fingers.insert((touches! + i * 96).loadUnaligned(fromByteOffset: 16, as: Int32.self)) }
        }
        TrackpadContacts.shared.record(UInt(bitPattern: device), fingers, contacts: n) { (0..<n).map(state) }
        return 0
    }
}
