// ComposerSnapshots.swift — 字条的调试画面：各个状态离屏画成图、「汇聚 → 飞进字条」逐帧画成图（ComposerDemo 用）
import Cocoa
import SwiftUI

enum ComposerSnapshots {
    /// 把「汇聚 → 飞进字条」的动效停在各个时刻画成 PNG（真开一个离屏的窗口，图层的时间停住再一刻一刻往前拨）。
    /// rect：演截屏的那种（一块区域收拢）；否则演指一处（一点周围的光旋进来）
    static func flightFrames(to dir: URL, rect: Bool) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: 760, height: 420)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        window.contentView = host
        window.backgroundColor = NSColor(white: 0.12, alpha: 1)
        window.orderFrontRegardless()
        guard let root = host.layer else { return }
        root.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        // 画一条像字条的黑条当落点
        let note = CALayer()
        note.frame = CGRect(x: 380, y: 300, width: 340, height: 74)
        note.cornerRadius = 22
        note.backgroundColor = NSColor(white: 0.05, alpha: 1).cgColor
        note.borderColor = NSColor(white: 1, alpha: 0.18).cgColor
        note.borderWidth = 1
        root.addSublayer(note)
        let stage = CALayer()
        stage.frame = root.bounds
        stage.speed = 0
        root.addSublayer(stage)
        let base = 1.0
        let source: ComposerFlight.Source = rect ? .rect(CGRect(x: 60, y: 60, width: 250, height: 150)) : .point(CGPoint(x: 150, y: 120))
        let times = ComposerFlight.build(in: stage, from: source, to: CGPoint(x: 470, y: 350), base: base)
        let steps = stride(from: 0.0, through: times.end, by: 0.06).map { $0 }
        for (i, t) in steps.enumerated() {
            stage.timeOffset = base + t
            CATransaction.flush()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let ctx = NSGraphicsContext(bitmapImageRep: rep) else { continue }
            (root.presentation() ?? root).render(in: ctx.cgContext)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(String(format: "%@-%02d-%.2fs.png", rect ? "rect" : "point", i, t)))
        }
        print(String(format: "动效：落下 %.2fs，结束 %.2fs，画了 %d 帧", times.land, times.end, steps.count))
        window.orderOut(nil)
    }

    /// 离屏渲染字条的各个状态（不开窗口）：composer-dark.png / composer-light.png
    static func states(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        struct Shot {
            var label: String
            var text = ""
            var chips: [ComposerChip] = []
            var token = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
            var placeholder = "问点什么，或者让 AI 做件事"
            var parked = false
            var listening = false
            var menu: ComposerMenu?
            var growDown = true
            var picking = false
            var full = false
            /// 句子里的小标签：text 里写 ⟦0⟧⟦1⟧… 的地方画第几个
            var inline: [ComposerTokenCell] = []
        }
        let safari = "com.apple.Safari", notes = "com.apple.Notes", term = "com.apple.Terminal"
        let now = Date()
        let cands = [
            RouteCandidate(id: "a", topic: "整理这周的访谈记录", lastQuestion: "把第三场的要点也加进去", appName: "备忘录", bundleID: notes,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-40)),
            RouteCandidate(id: "b", topic: "查一下发布脚本为什么失败", lastQuestion: "看看最后二十行日志", appName: "终端", bundleID: term,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-200)),
            RouteCandidate(id: "c", topic: "对比两款显示器", lastQuestion: "哪个更适合写代码", appName: "Safari", bundleID: safari,
                           windowTitle: nil, lastActive: now.addingTimeInterval(-900)),
        ]
        let guess = AgentRouter.picked(.continue("a"), utterance: "")
        let stars = [RouteCandidate(id: "s", topic: "写周末徒步的攻略", lastQuestion: "把交通那段再压短一点", appName: nil, bundleID: nil,
                                    windowTitle: nil, lastActive: now.addingTimeInterval(-86400))]
        func rows(_ d: ComposerDestination, field: String?, selected: Int) -> ComposerMenu {
            let rs = ComposerDestinations.rows(candidates: cands, starred: stars, running: ["b"], field: field, preview: field == nil ? guess : nil,
                                               numbered: ["c", "b", "a"]).map {
                ComposerMenu.Row(id: $0.id, title: $0.title, detail: $0.detail, symbol: $0.symbol, icon: $0.bundleID.flatMap(ComposerIcons.app),
                                 checked: $0.destination == d, destination: $0.destination, trailing: $0.key)
            }
            return ComposerMenu(kind: .destinations, rows: rs, selected: selected, footer: ComposerDestinations.numberedHint)
        }
        let scene = ComposerChip(id: 1, kind: .scene, title: ComposerChips.title(ComposerSceneFacts(app: "Safari", selection: 120)), bundleID: safari)
        let field = ComposerChip(id: 1, kind: .field, title: ComposerChips.title(ComposerSceneFacts(app: "备忘录", field: 86)), bundleID: notes)
        let shot = ComposerTokenCell(id: 2, label: "截图", icon: nil, symbol: "photo", dim: false)
        let file = ComposerTokenCell(id: 3, label: ComposerChips.title(path: "/tmp/季度预算-修订版-最终.xlsx", screenshot: false), icon: nil, symbol: "doc", dim: false)
        let log = (1...38).map { "[\(String(format: "%02d", $0))] step \($0) of 38 … ok" }.joined(separator: "\n")
            + "\nerror: upload failed (exit 1)\n$ "
        let termFacts = ComposerSceneFacts(app: "终端", window: "release — zsh", terminal: true, terminalText: log)
        let pageFacts = ComposerSceneFacts(app: "Safari", window: "发布说明", selection: 120, url: "https://example.com/notes/release",
                                           selectionText: String(repeating: "新版日历下周一发布，周视图可以直接拖动改时间。", count: 5),
                                           around: true, links: 2)
        let second = ComposerTokenCell(id: 4, label: ComposerChips.title(termFacts), icon: ComposerIcons.app(term),
                                       symbol: "macwindow", dim: false)
        let looking = ComposerTokenCell(id: 5, label: ComposerChips.pendingTitle, icon: nil, symbol: "ellipsis", dim: true)
        let auto = ComposerToken(text: ComposerDestinations.autoTitle, guess: nil, symbol: "sparkles", picked: false)
        let shots: [Shot] = [
            Shot(label: "快捷键唤起，什么都没带"),
            Shot(label: "长按之后：带着长按处的内容", chips: [scene]),
            Shot(label: "自动此刻的判断：会接着哪个对话", text: "把第四场的也整理进去", chips: [scene],
                 token: ComposerDestinations.token(.auto, candidates: cands, preview: guess)),
            Shot(label: "写的时候带上的：插在句子里，指着它说", text: "把这段改得口语一点，\n顺便对一下⟦0⟧里的数字，\n和⟦1⟧对不上就告诉我，\n再看看⟦2⟧", chips: [scene],
                 inline: [shot, file, second]),
            Shot(label: "刚指了一处：还在看", text: "对比一下这里和⟦0⟧", chips: [scene], inline: [looking]),
            Shot(label: "自己选了去向", text: "看看最后二十行日志", chips: [scene],
                 token: ComposerDestinations.token(.conversation("b"), candidates: cands, preview: nil)),
            Shot(label: "按在输入框上：可以选改写", text: "改得正式一点", chips: [field],
                 token: ComposerDestinations.token(.rewrite, candidates: cands, preview: nil), placeholder: "要怎么改，或者问点什么"),
            Shot(label: "按 Tab：选去向", text: "看看最后二十行日志", chips: [field], token: auto, placeholder: "要怎么改，或者问点什么",
                 menu: rows(.auto, field: "备忘录", selected: 3)),
            Shot(label: "「＋」", chips: [scene], menu: ComposerMenu(kind: .add, rows: Composer.addRows(full: false), selected: 0, footer: Composer.addFooter)),
            Shot(label: "点一下标签：看它到底带了什么",
                 chips: [ComposerChip(id: 1, kind: .scene, title: ComposerChips.title(ComposerSceneFacts(app: "访达", window: "下载")), bundleID: "com.apple.finder")],
                 menu: ComposerMenu(kind: .info(1), rows: [], selected: 0, footer: nil,
                                    preview: ComposerChips.preview(ComposerSceneFacts(app: "访达", window: "下载")))),
            Shot(label: "鼠标停在句子里的小标签上：看它带了什么", text: "看看⟦0⟧里为什么失败", chips: [scene],
                 menu: ComposerMenu(kind: .info(4), rows: [], selected: 0, footer: nil, preview: ComposerChips.preview(termFacts)), inline: [second]),
            Shot(label: "选中的字、截下来的图也一样给看", text: "照⟦0⟧改", chips: [scene],
                 menu: ComposerMenu(kind: .info(1), rows: [], selected: 0, footer: nil, preview: ComposerChips.preview(pageFacts))),
            Shot(label: "「指一处」：等你点", text: "对比一下这两处", chips: [scene],
                 menu: ComposerMenu(kind: .hint, rows: [], selected: 0,
                                    footer: Composer.pickHint(ComposerPickHint.keys(.doubleTap(ComposerHotkey.leftCommand), title: "连按两下左 ⌘"))),
                 picking: true),
            Shot(label: "带满了：指一处变淡", text: "这几张里挑一张最清楚的\n⟦0⟧⟦1⟧⟦2⟧⟦3⟧\n⟦4⟧⟦5⟧⟦6⟧", chips: [scene],
                 full: true, inline: (0..<7).map { ComposerTokenCell(id: 10 + $0, label: "截图", icon: nil, symbol: "photo", dim: false) }),
            Shot(label: "点了别处：停着", text: "把这段照⟦0⟧改得口语一点", chips: [scene], parked: true, inline: [shot]),
            Shot(label: "在听（说的话直接进字条）", text: "把这段改得口语一点，再", chips: [scene], listening: true),
            Shot(label: "还没发的可以拿回来", chips: [scene], placeholder: Composer.placeholder(field: false, kept: true)),
        ]
        func view(_ s: Shot) -> some View {
            let m = ComposerMetrics.self
            let model = ComposerViewModel()
            model.token = s.token
            model.chips = s.chips
            model.hasText = !s.text.isEmpty
            model.canSend = !s.text.isEmpty
            model.placeholder = s.placeholder
            model.parked = s.parked
            model.listening = s.listening
            model.picking = s.picking
            model.full = s.full
            model.menu = s.menu
            model.shown = true
            model.growDown = s.growDown
            model.width = m.width
            let lines = max(1, s.text.components(separatedBy: "\n").count)
            model.textHeight = CGFloat(min(lines, m.maxLines)) * m.lineHeight
            // 一行拆成字和小标签（⟦n⟧）
            func pieces(_ line: String) -> [(text: String, token: ComposerTokenCell?)] {
                var out: [(text: String, token: ComposerTokenCell?)] = []
                var rest = Substring(line)
                while let open = rest.firstIndex(of: "⟦"), let close = rest[open...].firstIndex(of: "⟧") {
                    if open > rest.startIndex { out.append((String(rest[..<open]), nil)) }
                    if let n = Int(rest[rest.index(after: open)..<close]), s.inline.indices.contains(n) { out.append(("", s.inline[n])) }
                    rest = rest[rest.index(after: close)...]
                }
                if !rest.isEmpty { out.append((String(rest), nil)) }
                return out
            }
            let text = VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(s.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 0) {
                        ForEach(Array(pieces(line).enumerated()), id: \.offset) { _, piece in
                            if let token = piece.token {
                                Image(nsImage: token.rendered())
                            } else {
                                Text(piece.text).font(.system(size: m.fontSize, weight: .medium)).foregroundStyle(m.textColor).lineLimit(1)
                            }
                        }
                    }
                    .frame(height: m.lineHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            return ComposerStack(model: model, textHost: AnyView(text), actions: ComposerActions())
                .frame(width: m.width, alignment: .leading)
        }
        func write(_ img: CGImage?, _ file: URL) {
            guard let img else { return }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: file)
        }
        MainActor.assumeIsolated {
            for dark in [true, false] {
                let half = (shots.count + 1) / 2
                let sheet = HStack(alignment: .top, spacing: 56) {
                    ForEach(0..<2, id: \.self) { col in
                        VStack(alignment: .leading, spacing: 30) {
                            ForEach(Array(shots.enumerated()).filter { $0.offset / half == col }, id: \.offset) { _, s in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(s.label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    view(s)
                                }
                            }
                        }
                    }
                }
                .padding(48)
                .background(dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.93, green: 0.93, blue: 0.95))
                .environment(\.colorScheme, dark ? .dark : .light)
                let renderer = ImageRenderer(content: sheet)
                renderer.scale = 2
                write(renderer.cgImage, dir.appendingPathComponent("composer-\(dark ? "dark" : "light").png"))
            }
        }
    }
}
