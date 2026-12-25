// 给挂载着的 DMG 卷写 .DS_Store：窗口大小、图标视图、背景图、图标位置。
// 直接写文件，不用访达脚本——打包时不会弹「控制访达」的自动化授权。
//   dmg-layout <卷路径> --window 640x400 --icon-size 128 --text-size 13 \
//              --background .background/background.tiff --item "TapKite.app=170,190" --item "Applications=470,190"
// 图标位置是图标中心，坐标原点在窗口内容区左上角。
//
// .DS_Store 格式：文件头 + buddy 分配器，目录里只有一棵 "DSDB" B 树；这里记录很少，整棵树就是一个叶子节点。
// 记录按文件名（不区分大小写）、再按四字符类型码排序。背景图同时写旧式 alias（icvp.backgroundImageAlias）
// 和书签（pBBk），新旧访达都认。
import Foundation

struct Record { let name: String; let code: String; let type: String; let payload: Data }

extension Data {
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func code(_ s: String) { precondition(s.utf8.count == 4); append(contentsOf: Array(s.utf8)) }
}

func blob(_ name: String, _ code: String, _ data: Data) -> Record {
    var p = Data(); p.u32(UInt32(data.count)); p.append(data)
    return Record(name: name, code: code, type: "blob", payload: p)
}

func long(_ name: String, _ code: String, _ v: UInt32) -> Record {
    var p = Data(); p.u32(v)
    return Record(name: name, code: code, type: "long", payload: p)
}

func fourCC(_ name: String, _ code: String, _ v: String) -> Record {
    var p = Data(); p.code(v)
    return Record(name: name, code: code, type: "type", payload: p)
}

func plist(_ obj: [String: Any]) -> Data {
    try! PropertyListSerialization.data(fromPropertyList: obj, format: .binary, options: 0)
}

/// 图标位置：x、y 各 4 字节，后面固定 6 个 0xFF + 2 个 0
func iloc(_ x: Int, _ y: Int) -> Data {
    var d = Data(); d.u32(UInt32(x)); d.u32(UInt32(y))
    d.append(contentsOf: [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0])
    return d
}

/// 旧式 alias 记录。生成它的 FSNewAlias 已废弃、Swift 里也看不到，只好从 CoreServices 里按符号取
func aliasRecord(_ path: String) -> Data? {
    guard let h = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY),
          let mk = dlsym(h, "FSPathMakeRef"), let na = dlsym(h, "FSNewAlias"), let gs = dlsym(h, "GetAliasSize")
    else { return nil }
    typealias MakeRef = @convention(c) (UnsafePointer<CChar>, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Int32
    typealias Handle = UnsafeMutablePointer<UnsafeMutableRawPointer?>
    typealias NewAlias = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer, UnsafeMutablePointer<Handle?>) -> Int16
    typealias AliasSize = @convention(c) (Handle) -> Int
    let ref = UnsafeMutableRawPointer.allocate(byteCount: 80, alignment: 8)     // FSRef：80 字节不透明结构
    defer { ref.deallocate() }
    guard unsafeBitCast(mk, to: MakeRef.self)(path, ref, nil) == 0 else { return nil }
    var handle: Handle? = nil
    guard unsafeBitCast(na, to: NewAlias.self)(nil, ref, &handle) == 0, let hd = handle, let bytes = hd.pointee else { return nil }
    return Data(bytes: bytes, count: unsafeBitCast(gs, to: AliasSize.self)(hd))
}

func encode(_ r: Record) -> Data {
    var d = Data()
    let name = Array(r.name.utf16)
    d.u32(UInt32(name.count))
    for c in name { d.append(UInt8(c >> 8)); d.append(UInt8(c & 0xFF)) }
    d.code(r.code); d.code(r.type); d.append(r.payload)
    return d
}

func dsStore(_ records: [Record]) -> Data {
    let sorted = records.sorted { a, b in
        let la = a.name.lowercased(), lb = b.name.lowercased()
        return la != lb ? la < lb : Array(a.code.utf8).lexicographicallyPrecedes(Array(b.code.utf8))
    }
    // 叶子节点：P = 0（叶子），记录数，记录
    var leaf = Data(); leaf.u32(0); leaf.u32(UInt32(sorted.count))
    for r in sorted { leaf.append(encode(r)) }
    precondition(leaf.count <= 0x1000, ".DS_Store 记录超过一个节点")

    // DSDB：根节点块号、内部层数、记录数、节点数、页大小
    var dsdb = Data()
    for v: UInt32 in [2, 0, UInt32(sorted.count), 1, 0x1000] { dsdb.u32(v) }

    // 块地址 = 偏移 | log2(大小)：0 号是簿记块自己（0x800，2^11），1 号 DSDB（0x20，2^5），2 号叶子（0x1000，2^12）。
    // 偏移从文件第 4 字节算起；0–0x20 是 buddy 文件头
    var root = Data(); root.u32(3); root.u32(0)
    let addrs: [UInt32] = [0x800 | 11, 0x20 | 5, 0x1000 | 12]
    for i in 0..<256 { root.u32(i < addrs.count ? addrs[i] : 0) }
    root.u32(1); root.append(4); root.code("DSDB"); root.u32(1)
    // 32 条空闲链表（2^0…2^31），记下没用到的伙伴块，整个地址空间按 2^31 算
    var free = [[UInt32]](repeating: [], count: 32)
    for k in 6...10 { free[k] = [1 << UInt32(k)] }
    for k in 13...30 { free[k] = [1 << UInt32(k)] }
    for list in free { root.u32(UInt32(list.count)); list.forEach { root.u32($0) } }
    precondition(root.count <= 0x800)

    var file = Data(count: 4 + 0x2000)
    func put(_ d: Data, at offset: Int) { file.replaceSubrange((4 + offset)..<(4 + offset + d.count), with: d) }
    file.replaceSubrange(0..<4, with: [0, 0, 0, 1])
    var header = Data(); header.code("Bud1"); header.u32(0x800); header.u32(0x800); header.u32(0x800)
    header.append(Data(count: 16))
    put(header, at: 0)
    put(dsdb, at: 0x20)
    put(root, at: 0x800)
    put(leaf, at: 0x1000)
    return file
}

// MARK: - 参数

var args = Array(CommandLine.arguments.dropFirst())
guard let volume = args.first, FileManager.default.fileExists(atPath: volume) else {
    FileHandle.standardError.write("用法：dmg-layout <卷路径> [--window WxH] [--icon-size N] [--text-size N] [--background 相对路径] [--item 名称=x,y]…\n".data(using: .utf8)!)
    exit(1)
}
args.removeFirst()
var window = (w: 640, h: 400), iconSize = 128.0, textSize = 13.0
var background: String? = nil
var items: [(String, Int, Int)] = []
while !args.isEmpty {
    let k = args.removeFirst(), v = args.isEmpty ? "" : args.removeFirst()
    switch k {
    case "--window":
        let p = v.split(separator: "x").compactMap { Int($0) }
        if p.count == 2 { window = (p[0], p[1]) }
    case "--icon-size": iconSize = Double(v) ?? iconSize
    case "--text-size": textSize = Double(v) ?? textSize
    case "--background": background = v
    case "--item":
        let parts = v.split(separator: "=", maxSplits: 1)
        let xy = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Int($0) } : []
        if xy.count == 2 { items.append((String(parts[0]), xy[0], xy[1])) }
    default: FileHandle.standardError.write("未知参数 \(k)\n".data(using: .utf8)!); exit(1)
    }
}

// 窗口放在屏幕偏上居中的位置；工具栏、侧边栏、状态栏都关掉
var records: [Record] = [
    blob(".", "bwsp", plist([
        "WindowBounds": "{{200, 140}, {\(window.w), \(window.h)}}",
        "ShowToolbar": false, "ShowSidebar": false, "ShowStatusBar": false, "ShowPathbar": false,
        "ShowTabView": false, "ContainerShowSidebar": false, "PreviewPaneVisibility": false, "SidebarWidth": 0,
    ])),
    long(".", "vSrn", 1),
    fourCC(".", "vstl", "icnv"),                                   // 打开时用图标视图（不跟随用户的默认视图）
]
var icvp: [String: Any] = [
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": iconSize, "textSize": textSize,
    "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false,
    "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    "backgroundType": 0, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
]
if let bg = background {
    let path = (volume as NSString).appendingPathComponent(bg)
    guard FileManager.default.fileExists(atPath: path) else {
        FileHandle.standardError.write("找不到背景图 \(path)\n".data(using: .utf8)!); exit(1)
    }
    icvp["backgroundType"] = 2
    if let alias = aliasRecord(path) { icvp["backgroundImageAlias"] = alias }
    if let bookmark = try? URL(fileURLWithPath: path).bookmarkData() { records.append(blob(".", "pBBk", bookmark)) }
}
records.append(blob(".", "icvp", plist(icvp)))
for (name, x, y) in items { records.append(blob(name, "Iloc", iloc(x, y))) }

let out = URL(fileURLWithPath: volume).appendingPathComponent(".DS_Store")
try! dsStore(records).write(to: out)
print("▸ 已写入 \(out.path)（\(records.count) 条记录）")
