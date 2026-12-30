// AICardViewImages.swift — 卡片里的图片：读取、缓存、怎么排
import Cocoa

// MARK: 卡片里的图片

/// 图片的读取和缓存（只在主线程用）。本机文件、data: 内联的马上读（后台线程解码、缩到 1400px 以内）；
/// http(s) 的不自动下载（卡片是 Agent 写的，自动去取一个网址等于替它往外发请求），用户点了才取
enum AICImageStore {
    enum Entry { case loading, ready(CGImage), failed(String), remote }
    private static var entries: [String: Entry] = [:]
    private static var waiters: [String: [() -> Void]] = [:]
    static let maxBytes = 40 << 20

    static func isRemote(_ src: String) -> Bool { let l = src.lowercased(); return l.hasPrefix("http://") || l.hasPrefix("https://") }
    /// 本机文件的地址（~ 展开、file:// 去掉）；不是文件就 nil
    static func fileURL(_ src: String) -> URL? {
        if isRemote(src) || src.lowercased().hasPrefix("data:") { return nil }
        if src.lowercased().hasPrefix("file://") { return URL(string: src) }
        return URL(fileURLWithPath: (src as NSString).expandingTildeInPath)
    }

    private static func key(_ src: String) -> String {
        guard let u = fileURL(src) else { return src }
        // 同一个路径的文件重新生成了（Agent 又画了一版图表）：按修改时间算新的
        let m = (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return u.path + "|\(m)"
    }

    /// 现在的状态；还在读的话读完回调一次（then 在主线程）
    static func get(_ src: String, then: @escaping () -> Void) -> Entry {
        let k = key(src)
        if let e = entries[k] {
            if case .loading = e { waiters[k, default: []].append(then) }
            return e
        }
        if isRemote(src) { entries[k] = .remote; return .remote }
        start(src, key: k, then: then)
        return .loading
    }

    /// 网上的图：用户点了才下载
    static func loadRemote(_ src: String, then: @escaping () -> Void) {
        let k = key(src)
        if case .remote? = entries[k] { start(src, key: k, then: then) }
    }

    private static func start(_ src: String, key k: String, then: @escaping () -> Void) {
        if entries.count > 60 { entries = entries.filter { if case .loading = $0.value { return true } else { return false } } }
        entries[k] = .loading
        waiters[k, default: []].append(then)
        func finish(_ e: Entry) {
            DispatchQueue.main.async {
                entries[k] = e
                let w = waiters.removeValue(forKey: k) ?? []
                w.forEach { $0() }
            }
        }
        func decode(_ data: Data) {
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 1400]
            guard let s = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary), img.width > 0, img.height > 0 else { finish(.failed("不是能显示的图片")); return }
            finish(.ready(img))
        }
        if isRemote(src) {
            guard let u = URL(string: src) else { finish(.failed("网址不对")); return }
            var req = URLRequest(url: u, timeoutInterval: 20)
            req.setValue("image/*", forHTTPHeaderField: "Accept")
            URLSession.shared.dataTask(with: req) { data, _, err in
                guard let data, err == nil else { finish(.failed("没下载下来")); return }
                guard data.count <= maxBytes else { finish(.failed("图片太大")); return }
                decode(data)
            }.resume()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            if src.lowercased().hasPrefix("data:") {
                guard let comma = src.firstIndex(of: ","), src[..<comma].lowercased().contains("base64"),
                      let data = Data(base64Encoded: String(src[src.index(after: comma)...]), options: .ignoreUnknownCharacters) else { finish(.failed("内联的图片读不出来")); return }
                decode(data)
                return
            }
            guard let u = fileURL(src), FileManager.default.fileExists(atPath: u.path) else { finish(.failed("找不到文件")); return }
            let size = (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0
            guard size <= maxBytes else { finish(.failed("图片太大")); return }
            guard let data = try? Data(contentsOf: u) else { finish(.failed("读不了这个文件")); return }
            decode(data)
        }
    }
}

/// 卡片里的图：一张 = 整行宽、按比例定高（最高 240）；几张 = 两列小图（裁满）。点一下用系统的看图工具打开；
/// 网上的图先是一行「点一下加载」。读完高度会变：onLoaded 让卡片重排
final class AICImagesItem: AICItem {
    private let images: [AICardImage]
    private var cells: [AICTap] = []
    private var pictures: [CALayer] = []
    private var labels: [AICText] = []
    private var caption: AICText?
    private var states: [AICImageStore.Entry] = []

    init(_ images: [AICardImage], onLoaded: @escaping () -> Void) {
        self.images = images
        super.init(frame: .zero)
        let single = images.count == 1
        for im in images {
            let name = (im.src.lowercased().hasPrefix("data:") ? "图片" : (im.src as NSString).lastPathComponent)
            let t = AICTap(label: im.caption ?? name)
            t.layer?.cornerRadius = 10
            t.layer?.masksToBounds = true
            t.baseColor = NSColor(white: 0, alpha: 0.28)
            t.pressScales = false
            t.toolTip = im.caption ?? name
            let pic = CALayer()
            pic.contentsGravity = single ? .resizeAspect : .resizeAspectFill
            pic.masksToBounds = true
            t.layer?.addSublayer(pic)
            let l = AICText(NSAttributedString())
            t.addSubview(l)
            let st = AICImageStore.get(im.src, then: onLoaded)
            let src = im.src
            t.onPress = {
                switch AICImageStore.get(src, then: {}) {
                case .remote: AICImageStore.loadRemote(src, then: onLoaded); onLoaded()
                case .ready:
                    if let u = AICImageStore.fileURL(src) ?? (AICImageStore.isRemote(src) ? URL(string: src) : nil) { NSWorkspace.shared.open(u) }
                default: break
                }
            }
            switch st {
            case .ready(let img): pic.contents = img
            case .loading: l.text = AIC.text("加载中…", AIC.font(11.5), AIC.t3)
            case .remote: l.text = AIC.text("网上的图片 · 点一下加载", AIC.font(11.5), AIC.t2)
            case .failed(let why): l.text = AIC.text("图片没显示出来：\(why) · \(name)", AIC.font(11.5), AIC.amberText)
            }
            states.append(st)
            cells.append(t); pictures.append(pic); labels.append(l)
            addSubview(t)
        }
        if single, let c = images[0].caption, !c.isEmpty {
            let l = AICText(AIC.text(c, AIC.font(11.5), AIC.t3, wrap: true, lineHeight: 1.4), wraps: true)
            caption = l
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private func place(_ i: Int, _ f: NSRect) {
        cells[i].frame = f
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictures[i].frame = NSRect(origin: .zero, size: f.size)
        CATransaction.commit()
        let ls = labels[i].naturalSize
        let lw = min(ceil(ls.width), f.width - 16)
        labels[i].frame = NSRect(x: AIC.px((f.width - lw) / 2), y: AIC.px((f.height - ls.height) / 2), width: lw, height: ceil(ls.height))
    }

    override func measure(_ w: CGFloat) -> CGFloat {
        if images.count == 1 {
            var h: CGFloat
            switch states[0] {
            case .ready(let img): h = min(240, max(48, AIC.px(w * CGFloat(img.height) / CGFloat(img.width))))
            case .loading: h = 96
            default: h = 34
            }
            place(0, NSRect(x: 0, y: 0, width: w, height: h))
            if let c = caption {
                let ch = ceil(c.size(w).height)
                c.frame = NSRect(x: 0, y: h + 5, width: w, height: ch)
                h += 5 + ch
            }
            return h
        }
        let gap: CGFloat = 6
        let cw = AIC.px((w - gap) / 2), ch = AIC.px(cw * 0.72)
        for i in images.indices {
            place(i, NSRect(x: CGFloat(i % 2) * (cw + gap), y: CGFloat(i / 2) * (ch + gap), width: cw, height: ch))
        }
        let rows = CGFloat((images.count + 1) / 2)
        return rows * ch + (rows - 1) * gap
    }
}
