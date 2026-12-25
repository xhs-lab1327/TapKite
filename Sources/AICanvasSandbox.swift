// AICanvasSandbox.swift — 视图卡的画布：WKWebView 沙盒、出图前的自检、卡片里的画布视图
//
// 设计稿：审阅页 v3.3「画布的沙盒」「画布：出图前自己先看一眼」。积木拼不出来的（路线示意、平面图这类不规则的；流程、结构有关系图积木）Agent 写一段
// 自包含的 HTML / SVG，可以带脚本；TapKite 放进沙盒里跑，出图前先在离屏的同一个沙盒里跑一遍、看一眼截图，有问题把报告交回 Agent 改，
// 最多 2 轮，都不行就显示「图没画成 · 再画一次」（不再拿 alt 顶上，alt 只给复制、历史和朗读）。
//
// 沙盒（卡片里显示的和自检用的是同一套，见 AICanvasSession）
// - 不能联网：注入 CSP（default-src 'none'; style-src/script-src 'unsafe-inline'; img-src data:），再加一个 WKContentRuleList 拦掉所有请求
//   （CSP 之外的也拦：预连接、ping…）；关掉 DNS 预取；WebRTC（CSP 管不到）在偏好设置里关掉，页面里也删掉构造函数
// - 碰不到本机：每个画布一个新的非持久化 WKWebsiteDataStore；不注入任何本机接口；定位、摄像头、剪贴板、通知、打印、声音等接口删掉；
//   弹窗（alert / 选文件）直接取消；没有右键菜单；不收拖进来的东西
// - 跳不走：decidePolicyFor 只放行第一次主框架加载，之后的导航、子框架、新窗口一律取消（计数）；点链接直接不起作用
//   （WebKit 点链接时会在问导航策略之前先预连接对方，这条连接不过规则表：关掉 LinkPreconnect 特性，页面里再拦一道）
// - 能做的事只有一件：window.tapkite.act(id)。id 必须在卡片的 bridge 里，而且要在用户刚在画布里点过 / 按过键之后（1 秒内、一次点击只算一次），
//   页面自己调的不算 → 回调 onAct(id)，外壳按 bridge 找到卡片动作，照样走白名单和确认卡
// - 主线程卡住超过 1 秒（定时用 evaluateJavaScript 探一下，没回应）就停掉（杀掉网页进程）；显示后内容超高、内存或 CPU 超限也停掉
//
// 对外 API
// - AICanvasSandbox.prepare(_:)          编译规则表（异步，只编一次；之后的画布会等它）。App 启动时调一次可以省掉第一张画布的等待
// - AICanvasSandbox.check(html:height:width:declared:completion:)   离屏跑一遍，返回 AICanvasReport（主线程回调）
//     declared = bridge 里声明的 act id；报告里有：脚本报错、被拦的请求、超高 / 超宽、空白、文字看不清、文字压在一起 / 超出边缘、
//     调了没声明的 tapkite.act、卡死、崩溃，再加一张截图（PNG，合成在画布底色上，就是用户会看到的样子）
// - AICanvasReport.reportText(round:of:)  中文、简短，有问题时当隐藏消息发回 Agent 让它改；ok 时也能用
// - AICanvasView(spec:width:checks:)：卡片里的画布。放进窗口后自己开始：自检（进度「写好了 → 在沙盒里跑一遍 → 看一眼截图 …」）→
//     通过了淡入 / 有问题 onNeedsFix(报告, 第几轮) 交给外壳发回 Agent，外壳拿到改好的版本调 load(_:) → … → 2 轮还不行显示「图没画成 · 再画一次」。
//     onAct(id)（声明过的、用户点的）/ onBlockedAct(id) / onRetry（点了再画一次）/ onEnlarge（点了 ⤢）/ onShown / onFailed(原因) / onHeightChange
//     accessory：「画布」小标签 + ⤢；默认浮在画布右上角（overlaysAccessory = false 时外壳自己把它放进标题那行）
//     statusNote：给标题那行的灰字（「画好了，先自己看一眼」…）；onStateChange（灰字跟着换）、onInteract（用户在画布里按下 / 拖 / 松开 / 按键）
//     load(_:checked: true)：这一版外壳已经在离屏查过 → 不再自检；正显示着就旧的留着、新的载完淡过去
//     parksWhenHidden：看不见（在一摞下面、卡片收成一行、用过的、窗口藏起来）0.6 秒以上就停掉网页进程、盖上最后一张截图（parked），
//       露出来再用同一份 html 载入（不再自检）。still：最后一张截图（自检的 / 显示后拍的，合成在画布底色上）；
//       beginSnapshot() / endSnapshot()：离屏 cacheDisplay 画不出网页，拍静态图前后把截图盖上 / 拿掉（飞进「用过的」用）
//     stop()：停掉一切，之后不再载入（卡片拿掉、关卡片时）
//     enlargedCopy(width:height:)：放大看用的同一份画布（不再自检，桥照样指回这张卡）
import Cocoa
import WebKit
import Darwin

// MARK: - 自检报告

struct AICanvasProblem: Equatable {
    enum Kind: String, CaseIterable {
        case scriptError      // 脚本报错（window.onerror / 未处理的 Promise 拒绝 / console.error）
        case blocked          // 请求被 CSP 拦掉
        case overflow         // 超高 / 超宽
        case blank            // 截图几乎是一片纯色
        case lowContrast      // 文字和背景太接近
        case textOverlap      // 两段文字压在一起
        case textClipped      // 文字超出画布边缘
        case undeclaredAct    // 调了 bridge 里没有的 tapkite.act
        case hang             // 主线程卡住超过 1 秒
        case crashed          // 网页进程退出 / 加载失败
        case timeout          // 4 秒内没跑完

        /// 「在沙盒里跑一遍」查出来的（其余是「看一眼截图」查出来的）
        var isRunProblem: Bool { ![.blank, .lowContrast, .textOverlap, .textClipped].contains(self) }
    }
    var kind: Kind
    var detail: String
}

struct AICanvasReport {
    var problems: [AICanvasProblem] = []
    /// 截图（合成在画布底色上）；卡死、崩溃时没有
    var snapshot: CGImage?
    var snapshotPNG: Data?
    /// 画布大小（宽 × 声明的高）和内容实际的大小
    var size: CGSize = .zero
    var contentSize: CGSize = .zero
    var bytes = 0
    var duration: TimeInterval = 0
    /// 跑的时候调过的 tapkite.act（自检里不会执行）
    var acts: [String] = []
    /// 取消掉的导航 / 新窗口
    var blockedNavigations = 0

    var ok: Bool { problems.isEmpty }
    /// 出现过的问题种类（按先后，去重）
    var kinds: [AICanvasProblem.Kind] {
        var seen = Set<AICanvasProblem.Kind>()
        return problems.map(\.kind).filter { seen.insert($0).inserted }
    }
    /// 一句话：进度行和「图没画成」用
    var summary: String { problems.first.map { problems.count > 1 ? "\($0.detail) 等 \(problems.count) 处" : $0.detail } ?? "都对了" }

    /// 发回 Agent 的报告（中文、简短）。round = 这是第几轮改（nil = 不写轮数）
    func reportText(round: Int? = nil, of maxRounds: Int = 2) -> String {
        let w = Int(size.width), h = Int(size.height)
        guard !ok else { return "【画布自检】通过：在 \(w)×\(h)pt 的沙盒里跑了一遍，没报错、没超高、不是空白。" }
        var lines = ["【画布自检】你发的画布在 \(w)×\(h)pt 的沙盒里跑了一遍，有 \(problems.count) 个问题："]
        var hinted = Set<AICanvasProblem.Kind>()
        for (i, p) in problems.enumerated() {
            var s = "\(i + 1). \(p.detail)"
            if hinted.insert(p.kind).inserted { s += " —— " + Self.hint(p.kind) }
            lines.append(s)
        }
        var tail = "改好后重新发这张视图卡（完整的 html，id 不变）。"
        if let round { tail += "这是第 \(round) / \(maxRounds) 轮，\(maxRounds) 轮都不行就不显示这张图。" }
        lines.append(tail)
        return lines.joined(separator: "\n")
    }

    func reportText() -> String { reportText(round: nil) }

    static func hint(_ k: AICanvasProblem.Kind) -> String {
        switch k {
        case .scriptError: return "看一下变量名和执行顺序（脚本放在用到的元素后面）"
        case .blocked: return "画布不能联网：数据直接写进 html，图片用 data: 内联，不引用外部字体、脚本、样式"
        case .overflow: return "压缩内容或调大 height（最多 320）；宽度用 100% 或 viewBox 跟着画布走"
        case .blank: return "确认内容真的画出来了：别只在动画回调里画，别依赖外部资源"
        case .lowContrast: return "画布底是深色的，字用 var(--fg) / var(--fg2)，别用深色字"
        case .textOverlap: return "挪开其中一段，或者缩短文字"
        case .textClipped: return "留出边距，或者缩短文字"
        case .undeclaredAct: return "要么在 bridge 里声明它对应的动作，要么去掉这个调用"
        case .hang: return "去掉死循环或太重的计算"
        case .crashed: return "减少内存和计算量"
        case .timeout: return "减少计算量"
        }
    }
}

// MARK: - 沙盒

@preconcurrency @MainActor
enum AICanvasSandbox {
    static let csp = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:"
    /// 画布的底色（卡片里画布那块的颜色，稿里 .cvw）：截图合成在它上面
    static let background = AIViewStyle.rgb(0x1b1d22)
    /// 主线程卡住多久算卡死
    static let hangLimit: TimeInterval = 1.0
    /// 文档的地址：给一个自己的源（没有对应的处理者，什么也取不到）。用 about:blank 的话源是空的，脚本报错只剩「Script error.」
    static let baseURL = URL(string: "tapkite-canvas://canvas/")!

    /// 只给测试用：不注入 CSP，单独验证规则表能拦住所有请求
    static var testHookOmitCSP = false
    /// 所有画布取消掉的导航 / 新窗口（测试用）
    static var blockedNavigationsTotal = 0

    // MARK: 规则表

    private static let ruleListID = "TapKiteCanvasBlockAll-2"
    /// 拦掉一切请求；about: 和 data:（不联网）放过，图片只能内联成 data:
    static let ruleListJSON = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#
    private(set) static var ruleList: WKContentRuleList?
    private static var waiting: [(Bool) -> Void] = []
    private static var compiling = false

    /// 编译规则表（只编一次）；done(false) = 编不出来，画布不跑（宁可不画也不放开网络）
    static func prepare(_ done: ((Bool) -> Void)? = nil) {
        if ruleList != nil { done?(true); return }
        if let done { waiting.append(done) }
        guard !compiling else { return }
        compiling = true
        guard let store = WKContentRuleListStore.default() else { finishPrepare(nil); return }
        store.compileContentRuleList(forIdentifier: ruleListID, encodedContentRuleList: ruleListJSON) { list, error in
            DispatchQueue.main.async {
                if list == nil { NSLog("[TapKite] 画布规则表编译失败：\(error?.localizedDescription ?? "?")") }
                finishPrepare(list)
            }
        }
    }

    private static func finishPrepare(_ list: WKContentRuleList?) {
        ruleList = list
        compiling = false
        let w = waiting
        waiting = []
        w.forEach { $0(list != nil) }
    }

    // MARK: 注入

    /// 加在 Agent 写的内容前面（同审阅页的 CV_HEAD）：CSP、关 DNS 预取、颜色和字体变量、透明背景。一行写完：报错的行号就是 Agent 写的行号
    static var head: String {
        let cspMeta = testHookOmitCSP ? "" : #"<meta http-equiv="Content-Security-Policy" content="\#(csp)">"#
        return #"<!doctype html><html><head><meta charset="utf-8">"# + cspMeta + #"<meta http-equiv="x-dns-prefetch-control" content="off">"#
            + "<style>:root{--fg:rgba(255,255,255,.93);--fg2:rgba(255,255,255,.62);--fg3:rgba(255,255,255,.42);--amber:#ffb547;--ok:#7ee2a0;"
            + "--blue:#3fb0ff;--red:#ff8f80;--bg:#1b1d22;--font:-apple-system,BlinkMacSystemFont,\"PingFang SC\",sans-serif;color-scheme:dark}"
            + "html,body{margin:0;height:100%;background:transparent;color:var(--fg);font:12px/1.4 var(--font);-webkit-font-smoothing:antialiased;"
            + "overflow:hidden;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}</style>"
    }

    static func document(_ html: String) -> String { head + html }

    /// 页面里唯一的桥 + 报错收集 + 删掉本机接口（页面世界、文档开始前、所有框架）
    static let bridgeScript = """
    (function () {
      'use strict';
      var mh = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tapkite;
      if (!mh) return;
      var pm = mh.postMessage.bind(mh);
      function post(m) { try { pm(m); } catch (_) {} }
      function str(x) { try { return String(x); } catch (_) { return '?'; } }
      window.addEventListener('error', function (e) {
        if (!(e instanceof ErrorEvent)) return;
        post({ t: 'err', msg: str(e.message || 'Error'), line: e.lineno || 0 });
      }, true);
      window.addEventListener('unhandledrejection', function (e) {
        var r = e.reason;
        post({ t: 'err', msg: '未处理的 Promise 拒绝：' + str(r && r.message ? r.message : r), line: 0 });
      });
      var ce = console.error;
      console.error = function () {
        var a = []; for (var i = 0; i < arguments.length; i++) a.push(str(arguments[i]));
        post({ t: 'console', msg: a.join(' ') });
        try { return ce.apply(console, arguments); } catch (_) {}
      };
      document.addEventListener('securitypolicyviolation', function (e) {
        post({ t: 'csp', uri: str(e.blockedURI || ''), dir: str(e.effectiveDirective || e.violatedDirective || '') });
      });
      // 链接点了什么也不做（导航反正会被取消；不让 WebKit 在问导航策略之前先去连对方）
      function noLink(e) { var t = e.target; if (t && t.closest && t.closest('a[href], a[*|href], area[href]')) e.preventDefault(); }
      window.addEventListener('click', noLink, true);
      window.addEventListener('auxclick', noLink, true);
      var api = Object.freeze({ act: function (id) { post({ t: 'act', id: str(id) }); } });
      try { Object.defineProperty(window, 'tapkite', { value: api, enumerable: true }); } catch (_) {}
      function off(o, k) { try { Object.defineProperty(o, k, { get: function () { return undefined; }, set: function () {}, configurable: false }); } catch (_) {} }
      ['geolocation', 'mediaDevices', 'clipboard', 'credentials', 'share', 'canShare', 'bluetooth', 'usb', 'hid', 'serial', 'xr',
       'requestMIDIAccess', 'wakeLock', 'getUserMedia', 'webkitGetUserMedia', 'requestMediaKeySystemAccess'].forEach(function (k) { off(Navigator.prototype, k); off(navigator, k); });
      ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'Notification', 'speechSynthesis',
       'SpeechSynthesisUtterance', 'AudioContext', 'webkitAudioContext', 'OfflineAudioContext', 'PaymentRequest', 'ApplePaySession',
       'showOpenFilePicker', 'showSaveFilePicker'].forEach(function (k) { off(window, k); });
      try { window.open = function () { post({ t: 'nav', what: 'open' }); return null; }; } catch (_) {}
      try { window.print = function () {}; } catch (_) {}
      try {
        var ex = Document.prototype.execCommand;
        Document.prototype.execCommand = function (c) { return /^(copy|cut|paste)$/i.test(str(c)) ? false : ex.apply(this, arguments); };
      } catch (_) {}
    })();
    """

    /// 自检时页面不可见（锁屏、离屏）：动画帧退回定时器，只在动画回调里画的页面也能截到图
    static let checkScript = """
    if (document.visibilityState === 'hidden') {
      window.requestAnimationFrame = function (cb) { return setTimeout(function () { cb(performance.now()); }, 16); };
      window.cancelAnimationFrame = function (id) { clearTimeout(id); };
    }
    """

    /// 探一下主线程，顺便量内容高度
    static let pingScript = "(function(){var d=document.documentElement,b=document.body;return Math.max(d?d.scrollHeight:0,b?b.scrollHeight:0)})()"

    /// 自检量的东西（隔离世界里跑，页面改不了这里的函数）：内容大小、每段看得见的字的位置 / 颜色 / 透明度
    static let measureScript = """
    (function () {
      var d = document.documentElement, b = document.body;
      var out = { W: innerWidth, H: innerHeight, sh: Math.max(d ? d.scrollHeight : 0, b ? b.scrollHeight : 0),
                  sw: Math.max(d ? d.scrollWidth : 0, b ? b.scrollWidth : 0), texts: [], chars: 0 };
      function op(el) {
        var o = 1;
        for (var e = el; e && e.nodeType === 1; e = e.parentElement) {
          var cs = getComputedStyle(e);
          if (cs.display === 'none' || cs.visibility === 'hidden') return 0;
          o *= parseFloat(cs.opacity); if (!(o > 0.03)) return 0;
        }
        return o;
      }
      var seen = new Set(), rg = document.createRange(), n;
      var tw = document.createTreeWalker(b || d, NodeFilter.SHOW_TEXT);
      while ((n = tw.nextNode()) && out.texts.length < 80) {
        var s = (n.nodeValue || '').replace(/\\s+/g, ' ').trim(); if (!s) continue;
        var p = n.parentElement; if (!p || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|TITLE)$/.test(p.tagName)) continue;
        var el = p, rects = [], col, fo = 1, cs;
        if (p.closest('svg')) {
          var t = p.closest('text'); if (!t || seen.has(t)) continue; seen.add(t); el = t;
          s = (t.textContent || '').replace(/\\s+/g, ' ').trim();
          var r = t.getBoundingClientRect(); rects = [[r.left, r.top, r.width, r.height]];
          cs = getComputedStyle(t); col = cs.fill; fo = parseFloat(cs.fillOpacity); if (isNaN(fo)) fo = 1;
        } else {
          rg.selectNodeContents(n);
          var list = rg.getClientRects();
          for (var i = 0; i < list.length && i < 6; i++) rects.push([list[i].left, list[i].top, list[i].width, list[i].height]);
          cs = getComputedStyle(p); col = cs.color;
        }
        rects = rects.filter(function (r) { return r[2] >= 1 && r[3] >= 1; });
        if (!rects.length) continue;
        var o = op(el) * fo; if (o < 0.03) continue;
        out.chars += s.length;
        out.texts.push({ s: s.slice(0, 24), r: rects, c: String(col), o: o, fs: parseFloat(cs.fontSize) || 12 });
      }
      return JSON.stringify(out);
    })()
    """

    // MARK: 自检

    /// 离屏跑一遍（同一个沙盒），主线程回调报告。declared = bridge 里声明的 act id
    static func check(html: String, height: CGFloat, width: CGFloat, declared: Set<String> = [],
                      completion: @escaping (AICanvasReport) -> Void) {
        let c = AICanvasCheck(html: html, size: CGSize(width: width, height: min(AICanvasSpec.maxHeight, max(1, height))),
                              declared: declared, completion: completion)
        c.start()
    }

    static func check(_ spec: AICanvasSpec, width: CGFloat, completion: @escaping (AICanvasReport) -> Void) {
        check(html: spec.html, height: spec.height, width: width, declared: Set(spec.bridge.keys), completion: completion)
    }

    /// 源码里写死的 tapkite.act('id')（点了才调的也能查到）
    static func staticActIDs(_ html: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"tapkite\s*\.\s*act\s*\(\s*(['"`])([^'"`]{1,64})\1"#) else { return [] }
        let ns = html as NSString
        var out: [String] = []
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let id = ns.substring(with: m.range(at: 2))
            if !out.contains(id) { out.append(id) }
        }
        return out
    }

    /// "4.1 KB · SVG + 脚本"
    static func describe(_ html: String) -> String {
        let n = html.utf8.count
        let size = n < 1024 ? "\(n) B" : String(format: "%.1f KB", Double(n) / 1024)
        let l = html.lowercased()
        var kind: [String] = []
        if l.contains("<svg") { kind.append("SVG") }
        if l.contains("<canvas") { kind.append("canvas") }
        if kind.isEmpty { kind.append("HTML") }
        if l.contains("<script") { kind.append("脚本") }
        return kind.joined(separator: " + ") + " · " + size
    }
}

// MARK: - 网页视图

/// 画布用的 WKWebView：记下用户最近一次在里面点 / 按键的时间（tapkite.act 要靠它放行）；没有右键菜单；不收拖进来的东西
final class AICanvasWebView: WKWebView {
    private(set) var lastUserEvent: CFTimeInterval = -1
    /// 用户在画布里按下 / 拖 / 松开 / 按键（卡片拿来判断「在操作」、按下算看过）
    var onUserEvent: ((NSEvent.EventType) -> Void)?

    override func mouseDown(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.leftMouseDown); super.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.leftMouseUp); super.mouseUp(with: event) }
    override func mouseDragged(with event: NSEvent) { onUserEvent?(.leftMouseDragged); super.mouseDragged(with: event) }
    override func keyDown(with event: NSEvent) { lastUserEvent = CACurrentMediaTime(); onUserEvent?(.keyDown); super.keyDown(with: event) }
    // 右键：不给网页（没有「重新载入」「查询」这些菜单项），交给卡片
    override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }
    override func rightMouseUp(with event: NSEvent) { nextResponder?.rightMouseUp(with: event) }
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

/// 脚本消息转发（WKUserContentController 强引用处理者，中间隔一层免得循环引用）
private final class AICanvasMessageProxy: NSObject, WKScriptMessageHandler {
    weak var session: AICanvasSession?
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        MainActor.assumeIsolated { session?.receive(m) }
    }
}

/// 一个沙盒里的网页：配置、导航策略、桥、看门狗。卡片里的画布和自检各用一个
@preconcurrency @MainActor
final class AICanvasSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    enum Mode { case live, check }

    let webView: AICanvasWebView
    let mode: Mode
    private(set) var blockedNavigations = 0
    /// 脚本报错（去重，按先后）：(消息, 行号)
    private(set) var errors: [(String, Int)] = []
    /// 被 CSP 拦掉的请求（去重）
    private(set) var blocked: [String] = []
    /// 页面调过的所有 tapkite.act（自检报告用）
    private(set) var acts: [String] = []
    private(set) var loaded = false
    private(set) var stopped = false

    /// 用户点过之后的 tapkite.act（还没查 bridge）
    var onAct: ((String) -> Void)?
    /// 页面自己调的（没有用户手势），被拦下
    var onRejectedAct: ((String) -> Void)?
    var onLoaded: (() -> Void)?
    var onHang: (() -> Void)?
    var onTerminated: ((String) -> Void)?
    /// 每次探到主线程活着：内容高度
    var onPing: ((CGFloat) -> Void)?
    /// 内存 / CPU 超限（只在 live 且开了 monitorsResources 时）
    var onResourceLimit: ((String) -> Void)?
    var monitorsResources = false

    private let proxy = AICanvasMessageProxy()
    private var initialAllowed = false
    private var initialResponseAllowed = false
    private var consumedGesture: CFTimeInterval = -1
    private var watchdog: Timer?
    private var pingID = 0
    private var pingSentAt: CFTimeInterval?
    private var cpuSamples: [(t: CFTimeInterval, cpu: Double)] = []
    private var lastResourceCheck: CFTimeInterval = 0

    init(frame: NSRect, mode: Mode) {
        self.mode = mode
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()          // 每个画布一个新的：没有 cookie、没有存储，也不和别的网页共用进程
        cfg.suppressesIncrementalRendering = false
        cfg.mediaTypesRequiringUserActionForPlayback = .all
        let prefs = cfg.preferences
        prefs.javaScriptCanOpenWindowsAutomatically = false
        prefs.isFraudulentWebsiteWarningEnabled = false   // 不去查安全浏览名单（也是联网）
        prefs.isElementFullscreenEnabled = false
        prefs.isTextInteractionEnabled = false
        // WebRTC 不归 CSP 管（STUN 能把数据带出去）：偏好里关掉（私有开关，没有就靠页面里删构造函数）
        if prefs.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) { prefs.setValue(false, forKey: "peerConnectionEnabled") }
        // 点链接时 WebKit 会在问导航策略之前先连上对方（预连接不过规则表）：关掉；再关 DNS 预取、各种预取（私有开关，没有就靠页面里拦链接点击）
        if prefs.responds(to: NSSelectorFromString("_setDNSPrefetchingEnabled:")) { prefs.setValue(false, forKey: "DNSPrefetchingEnabled") }
        Self.disableFeatures(prefs, ["LinkPreconnect", "LinkPreconnectEarlyHintsEnabled", "LinkPrefetchEnabled", "LinkDNSPrefetchEnabled", "SpeculationRulesPrefetchEnabled"])
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        let uc = WKUserContentController()
        if let rules = AICanvasSandbox.ruleList { uc.add(rules) }
        uc.add(proxy, contentWorld: .page, name: "tapkite")
        uc.addUserScript(WKUserScript(source: AICanvasSandbox.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        if mode == .check {
            uc.addUserScript(WKUserScript(source: AICanvasSandbox.checkScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        cfg.userContentController = uc
        webView = AICanvasWebView(frame: frame, configuration: cfg)
        super.init()
        proxy.session = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.allowsLinkPreview = false
        if #available(macOS 13.3, *) { webView.isInspectable = false }
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) { webView.setValue(false, forKey: "drawsBackground") }
        webView.unregisterDraggedTypes()
        // 自检的窗口在屏幕外：不按遮挡判断可见性，动画帧照常跑（私有开关，没有就靠 checkScript 退回定时器）
        if mode == .check, webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
            webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
    }

    /// WebKit 的内部特性开关（私有接口；没有就什么也不做）
    private static let features: [NSObject] = {
        let cls: AnyObject = WKPreferences.self
        let sel = NSSelectorFromString("_features")
        guard cls.responds(to: sel), let list = cls.perform(sel)?.takeUnretainedValue() as? [NSObject] else { return [] }
        return list
    }()

    private static func disableFeatures(_ prefs: WKPreferences, _ keys: Set<String>) {
        let sel = NSSelectorFromString("_setEnabled:forFeature:")
        guard prefs.responds(to: sel), let imp = prefs.method(for: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        let set = unsafeBitCast(imp, to: Fn.self)
        for f in features where keys.contains((f.value(forKey: "key") as? String) ?? "") { set(prefs, sel, false, f) }
    }

    /// 加载 Agent 写的 html（规则表没编好时拒绝：宁可不画也不放开网络）
    func load(_ html: String) {
        guard AICanvasSandbox.ruleList != nil else { onTerminated?("沙盒没准备好"); return }
        webView.loadHTMLString(AICanvasSandbox.document(html), baseURL: AICanvasSandbox.baseURL)
    }

    // MARK: 看门狗

    /// 每 0.25 秒用 evaluateJavaScript 探一下；上一次超过 1 秒没回应 = 卡死。live 模式只在看得见时探（看不见时网页可能被系统挂起）
    func startWatchdog() {
        watchdog?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] t in
            MainActor.assumeIsolated { if let self { self.tick() } else { t.invalidate() } }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private var visibleForWatchdog: Bool {
        if mode == .check { return true }
        guard let w = webView.window, !webView.isHiddenOrHasHiddenAncestor else { return false }
        return w.occlusionState.contains(.visible)
    }

    private func tick() {
        guard !stopped else { return }
        let now = CACurrentMediaTime()
        guard visibleForWatchdog else { pingSentAt = nil; return }
        if let sent = pingSentAt {
            if now - sent > AICanvasSandbox.hangLimit { hang() }
            return
        }
        pingID += 1
        let id = pingID
        pingSentAt = now
        webView.evaluateJavaScript(AICanvasSandbox.pingScript, in: nil, in: .defaultClient) { [weak self] r in
            guard let self, id == self.pingID else { return }
            self.pingSentAt = nil
            if case .success(let v) = r, let h = (v as? NSNumber)?.doubleValue { self.onPing?(CGFloat(h)) }
        }
        if monitorsResources && now - lastResourceCheck >= 1 { lastResourceCheck = now; checkResources(now) }
    }

    private func hang() {
        guard !stopped else { return }
        stop(kill: true)
        onHang?()
    }

    // MARK: 资源

    private var contentPID: pid_t? {
        guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let pid = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0, pid != getpid() else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, 256) > 0, String(cString: name).contains("WebContent") else { return nil }
        return pid
    }

    private static let timebase: Double = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return Double(tb.numer) / Double(tb.denom) }()

    private func checkResources(_ now: CFTimeInterval) {
        guard let pid = contentPID else { return }
        var info = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
        guard r == 0 else { return }
        if info.ri_phys_footprint > 600 * 1024 * 1024 { stop(kill: true); onResourceLimit?("画布占的内存太多"); return }
        let cpu = Double(info.ri_user_time + info.ri_system_time) * Self.timebase / 1e9
        cpuSamples.append((now, cpu))
        cpuSamples.removeAll { now - $0.t > 8.5 }
        if let first = cpuSamples.first, now - first.t >= 8, (cpu - first.cpu) / (now - first.t) > 0.95 {
            stop(kill: true)
            onResourceLimit?("画布一直占满 CPU")
        }
    }

    /// 停掉：kill = 杀掉网页进程（卡死的进程释放了也会一直空转，只能杀）
    func stop(kill: Bool) {
        guard !stopped else { return }
        stopped = true
        watchdog?.invalidate()
        watchdog = nil
        if kill {
            if webView.responds(to: NSSelectorFromString("_killWebContentProcess")) { webView.perform(NSSelectorFromString("_killWebContentProcess")) }
            if let pid = contentPID { Darwin.kill(pid, SIGKILL) }
        }
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    // MARK: 消息

    fileprivate func receive(_ m: WKScriptMessage) {
        guard !stopped, let b = m.body as? [String: Any], let t = b["t"] as? String else { return }
        switch t {
        case "err", "console":
            let msg = String((b["msg"] as? String ?? "Error").prefix(160))
            let line = (b["line"] as? NSNumber)?.intValue ?? 0
            if !errors.contains(where: { $0.0 == msg }) && errors.count < 8 { errors.append((msg, line)) }
        case "csp":
            let uri = String((b["uri"] as? String ?? "").prefix(160))
            let shown = uri.isEmpty || uri == "inline" || uri == "eval" ? "内联代码（\(b["dir"] as? String ?? "?")）" : uri
            if !blocked.contains(shown) && blocked.count < 8 { blocked.append(shown) }
        case "act":
            guard m.frameInfo.isMainFrame, let id = b["id"] as? String else { return }
            acts.append(id)
            guard mode == .live else { return }
            // 只认用户刚在画布里点过 / 按过键之后的（1 秒内，一次只算一次）
            let g = webView.lastUserEvent
            if g > 0, CACurrentMediaTime() - g <= 1.0, g > consumedGesture {
                consumedGesture = g
                onAct?(id)
            } else {
                onRejectedAct?(id)
            }
        case "nav":
            blockedNavigations += 1
            AICanvasSandbox.blockedNavigationsTotal += 1
        default:
            break
        }
    }

    // MARK: 导航：只放行第一次加载

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if !initialAllowed, action.targetFrame?.isMainFrame == true, action.request.url == AICanvasSandbox.baseURL {
            initialAllowed = true
            decisionHandler(.allow)
            return
        }
        blockedNavigations += 1
        AICanvasSandbox.blockedNavigationsTotal += 1
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if !initialResponseAllowed, response.isForMainFrame, response.response.url == AICanvasSandbox.baseURL {
            initialResponseAllowed = true
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !loaded else { return }
        loaded = true
        onLoaded?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if !loaded && !stopped { onTerminated?("加载失败") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if !loaded && !stopped { onTerminated?("加载失败") }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !stopped else { return }
        stop(kill: false)
        onTerminated?("网页进程退出了")
    }

    // MARK: 不给弹窗、新窗口、选文件、摄像头

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        blockedNavigations += 1
        AICanvasSandbox.blockedNavigationsTotal += 1
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) { completionHandler() }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor ([URL]?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}

// MARK: - 自检的一次运行

/// 离屏跑一遍：屏幕外的无边框窗口里放一个沙盒网页，载完等一会儿（脚本、动画跑起来）→ 量 → 截图 → 分析
@MainActor
private final class AICanvasCheck {
    private static var running: [AICanvasCheck] = []
    static let settle: TimeInterval = 0.35
    static let timeout: TimeInterval = 4

    private let html: String
    private let size: CGSize
    private let declared: Set<String>
    private let completion: (AICanvasReport) -> Void
    private var session: AICanvasSession?
    private var window: NSWindow?
    private var report = AICanvasReport()
    private var t0 = CACurrentMediaTime()
    private var finished = false

    init(html: String, size: CGSize, declared: Set<String>, completion: @escaping (AICanvasReport) -> Void) {
        self.html = html
        self.size = size
        self.declared = declared
        self.completion = completion
        report.size = size
        report.bytes = html.utf8.count
    }

    func start() {
        Self.running.append(self)
        t0 = CACurrentMediaTime()
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self else { return }
            guard ok else { self.add(.crashed, "沙盒没准备好（规则表编译失败）"); self.finish(); return }
            self.run()
        }
    }

    private func run() {
        let w = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height), styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.sharingType = .none
        w.isExcludedFromWindowsMenu = true
        w.collectionBehavior = [.transient, .ignoresCycle]
        let s = AICanvasSession(frame: NSRect(origin: .zero, size: size), mode: .check)
        w.contentView = s.webView
        w.orderFrontRegardless()
        window = w
        session = s
        s.onLoaded = { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { self?.measure() }
        }
        s.onHang = { [weak self] in
            self?.add(.hang, "脚本卡住超过 1 秒，已停掉")
            self?.finish()
        }
        s.onTerminated = { [weak self] why in
            self?.add(.crashed, "画布没跑起来（\(why)）")
            self?.finish()
        }
        s.load(html)
        s.startWatchdog()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.timeout) { [weak self] in
            guard let self, !self.finished else { return }
            self.add(.timeout, "\(Int(Self.timeout)) 秒内没跑完")
            self.finish()
        }
    }

    private func add(_ k: AICanvasProblem.Kind, _ detail: String) {
        report.problems.append(AICanvasProblem(kind: k, detail: detail))
    }

    private func measure() {
        guard !finished, let s = session, !s.stopped else { return }
        s.webView.evaluateJavaScript(AICanvasSandbox.measureScript, in: nil, in: .defaultClient) { [weak self] r in
            guard let self, !self.finished else { return }
            var m: [String: Any] = [:]
            if case .success(let v) = r, let str = v as? String, let d = str.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { m = obj }
            self.snapshot(m)
        }
    }

    private func snapshot(_ m: [String: Any]) {
        guard let s = session else { return }
        let cfg = WKSnapshotConfiguration()
        cfg.rect = NSRect(origin: .zero, size: size)
        s.webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self, !self.finished else { return }
            self.analyze(m, image)
            self.finish()
        }
    }

    // MARK: 分析

    private func analyze(_ m: [String: Any], _ image: NSImage?) {
        guard let s = session else { return }
        // 跑的时候：报错、被拦的请求、tapkite.act
        for (msg, line) in s.errors.prefix(3) { add(.scriptError, "脚本报错：\(msg)" + (line > 0 ? "（第 \(line) 行）" : "")) }
        for u in s.blocked.prefix(3) { add(.blocked, "请求被拦：\(u)") }
        report.acts = s.acts
        report.blockedNavigations = s.blockedNavigations
        var undeclared: [String] = []
        for id in s.acts + AICanvasSandbox.staticActIDs(html) where !declared.contains(id) && !undeclared.contains(id) { undeclared.append(id) }
        for id in undeclared.prefix(3) { add(.undeclaredAct, "调了没声明的 tapkite.act('\(id)')") }
        // 大小
        let W = (m["W"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? size.width
        let H = (m["H"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? size.height
        let sh = (m["sh"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? H
        let sw = (m["sw"] as? NSNumber).map { CGFloat($0.doubleValue) } ?? W
        report.contentSize = CGSize(width: sw, height: sh)
        var overflow = false
        // 超出 8pt 以内不算：100% 高的行内 svg 下面有 4pt 基线空隙，看不见；真被裁掉的字下面「超出边缘」会查
        if sh > H + 8 { add(.overflow, "超高：内容高 \(Int(sh.rounded()))pt，画布只有 \(Int(H))pt"); overflow = true }
        if sw > W + 2 { add(.overflow, "超宽：内容宽 \(Int(sw.rounded()))pt，画布只有 \(Int(W))pt"); overflow = true }
        // 截图
        guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        guard let px = AICanvasPixels(cg, background: AICanvasSandbox.background) else { return }
        report.snapshot = px.image
        report.snapshotPNG = px.image.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        let scale = CGFloat(px.width) / max(1, size.width)
        let texts: [CanvasText] = (m["texts"] as? [[String: Any]] ?? []).compactMap(CanvasText.init)
        let chars = (m["chars"] as? NSNumber)?.intValue ?? 0
        // 空白：几乎一片纯色
        let diff = px.nonDominantFraction()
        if diff < 0.0004 || (diff < 0.002 && chars == 0) { add(.blank, "画出来是空白") }
        // 文字看不清：字的颜色 vs 字周围一圈的颜色
        var low: [(String, Double)] = []
        for t in texts {
            guard let fg = t.color, let r = t.rects.first, let bg = px.ringMedian(r, scale: scale) else { continue }
            let a = fg.a * t.opacity
            let shown = (fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a))
            let ratio = Self.contrast(shown, (bg.r, bg.g, bg.b))
            if ratio < (t.fontSize >= 18 ? 2.0 : 2.5) { low.append((t.text, ratio)) }
        }
        for (s, r) in low.sorted(by: { $0.1 < $1.1 }).prefix(3) { add(.lowContrast, "「\(s)」看不清（对比度 \(String(format: "%.1f", r)):1）") }
        // 文字压在一起
        var overlaps = 0
        outer: for i in texts.indices {
            for j in texts.indices where j > i {
                for a in texts[i].rects { for b in texts[j].rects {
                    let x = a.intersection(b)
                    guard !x.isNull, x.width >= 3, x.height >= 3 else { continue }
                    if x.width * x.height >= 0.3 * min(a.width * a.height, b.width * b.height) {
                        add(.textOverlap, "「\(texts[i].text)」和「\(texts[j].text)」压在一起")
                        overlaps += 1
                        if overlaps >= 3 { break outer }
                        continue outer
                    }
                } }
            }
        }
        // 文字超出边缘（超高 / 超宽已经报了就不重复）
        if !overflow {
            let view = CGRect(x: 0, y: 0, width: W, height: H)
            var clipped = 0
            for t in texts where clipped < 3 {
                if t.rects.contains(where: { $0.intersects(view) && ($0.minX < -2 || $0.maxX > W + 2 || $0.minY < -2 || $0.maxY > H + 2) }) {
                    add(.textClipped, "「\(t.text)」超出了画布边缘")
                    clipped += 1
                }
            }
        }
    }

    /// WCAG 对比度
    static func contrast(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func lum(_ c: (Double, Double, Double)) -> Double { 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2) }
        let la = lum(a), lb = lum(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        report.duration = CACurrentMediaTime() - t0
        if let s = session, !s.stopped { s.stop(kill: false) }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        session = nil
        let r = report
        let done = completion
        Self.running.removeAll { $0 === self }
        done(r)
    }
}

/// 自检量到的一段字
private struct CanvasText {
    var text: String
    var rects: [CGRect]
    var color: (r: Double, g: Double, b: Double, a: Double)?
    var opacity: Double
    var fontSize: Double

    init?(_ d: [String: Any]) {
        guard let s = d["s"] as? String, let rs = d["r"] as? [[NSNumber]] else { return nil }
        text = s
        rects = rs.compactMap { r in r.count == 4 ? CGRect(x: r[0].doubleValue, y: r[1].doubleValue, width: r[2].doubleValue, height: r[3].doubleValue) : nil }
        opacity = (d["o"] as? NSNumber)?.doubleValue ?? 1
        fontSize = (d["fs"] as? NSNumber)?.doubleValue ?? 12
        color = (d["c"] as? String).flatMap(Self.parse)
        if rects.isEmpty { return nil }
    }

    /// rgb(1, 2, 3) / rgba(1, 2, 3, 0.4) / rgb(1 2 3 / 0.4) / color(srgb 1 1 1 / 0.4)；渐变（url(#…)）、none 认不了
    static func parse(_ s: String) -> (Double, Double, Double, Double)? {
        let t = s.lowercased()
        let nums = t.split(whereSeparator: { !($0.isNumber || $0 == "." || $0 == "-") }).compactMap { Double($0) }
        if t.hasPrefix("rgb"), nums.count >= 3 { return (nums[0] / 255, nums[1] / 255, nums[2] / 255, nums.count > 3 ? nums[3] : 1) }
        if t.hasPrefix("color(srgb"), nums.count >= 3 { return (nums[0], nums[1], nums[2], nums.count > 3 ? nums[3] : 1) }
        return nil
    }
}

/// 截图合成在画布底色上之后的像素（RGBA8，第 0 行是顶上）
private struct AICanvasPixels {
    let width: Int, height: Int
    let data: [UInt8]
    let image: CGImage?

    init?(_ cg: CGImage, background: NSColor) {
        width = cg.width
        height = cg.height
        guard width > 0, height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let p = ctx.data else { return nil }
        data = Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        image = ctx.makeImage()
    }

    /// 和最多的那种颜色差得明显的像素占多少
    func nonDominantFraction() -> Double {
        var bins = [Int](repeating: 0, count: 4096)
        var sums = [(Int, Int, Int)](repeating: (0, 0, 0), count: 4096)
        var i = 0
        while i < data.count {
            let k = Int(data[i] >> 4) << 8 | Int(data[i + 1] >> 4) << 4 | Int(data[i + 2] >> 4)
            bins[k] += 1
            sums[k].0 += Int(data[i]); sums[k].1 += Int(data[i + 1]); sums[k].2 += Int(data[i + 2])
            i += 4
        }
        guard let mode = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[mode] > 0 else { return 1 }
        let n = bins[mode]
        let (r, g, b) = (sums[mode].0 / n, sums[mode].1 / n, sums[mode].2 / n)
        var diff = 0
        i = 0
        while i < data.count {
            if abs(Int(data[i]) - r) > 14 || abs(Int(data[i + 1]) - g) > 14 || abs(Int(data[i + 2]) - b) > 14 { diff += 1 }
            i += 4
        }
        return Double(diff) / Double(width * height)
    }

    /// 字框外面一圈（往外 1…4pt）的中位色（0…1）
    func ringMedian(_ r: CGRect, scale: CGFloat) -> (r: Double, g: Double, b: Double)? {
        let outer = r.insetBy(dx: -4, dy: -4), inner = r.insetBy(dx: -1, dy: -1)
        let x0 = max(0, Int((outer.minX * scale).rounded(.down))), x1 = min(width - 1, Int((outer.maxX * scale).rounded(.up)))
        let y0 = max(0, Int((outer.minY * scale).rounded(.down))), y1 = min(height - 1, Int((outer.maxY * scale).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        var hr = [Int](repeating: 0, count: 256), hg = hr, hb = hr
        var n = 0
        let ix0 = inner.minX * scale, ix1 = inner.maxX * scale, iy0 = inner.minY * scale, iy1 = inner.maxY * scale
        let step = max(1, Int(scale / 2))
        for y in stride(from: y0, through: y1, by: step) {
            for x in stride(from: x0, through: x1, by: step) {
                let fx = CGFloat(x) + 0.5, fy = CGFloat(y) + 0.5
                if fx > ix0 && fx < ix1 && fy > iy0 && fy < iy1 { continue }
                let i = (y * width + x) * 4
                hr[Int(data[i])] += 1; hg[Int(data[i + 1])] += 1; hb[Int(data[i + 2])] += 1
                n += 1
            }
        }
        guard n >= 8 else { return nil }
        func median(_ h: [Int]) -> Double {
            var acc = 0
            for (v, c) in h.enumerated() { acc += c; if acc * 2 >= n { return Double(v) / 255 } }
            return 1
        }
        return (median(hr), median(hg), median(hb))
    }
}

// MARK: - 卡片里的画布

/// 卡片里的画布：自检进度 → 淡入 / 「图没画成 · 再画一次」（见文件开头）
final class AICanvasView: NSView {
    enum State: Equatable {
        case idle
        case checking       // 自检中（显示进度）
        case waitingFix     // 有问题，交回 Agent 改了，等改好的版本
        case loadingLive    // 自检过了，卡片里的那份在加载
        case shown
        case failed(String)
    }

    private(set) var state: State = .idle { didSet { if state != oldValue { stateChanged(oldValue) } } }
    private(set) var spec: AICanvasSpec
    var width: CGFloat {
        didSet {
            guard width != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
            onHeightChange?()
            // 宽度变了（两列 340 ↔ 380）：网页跟着排，截图过一会儿重拍
            if state == .shown { scheduleStillRefresh(after: 0.5) }
        }
    }
    /// 自检不过时最多交回 Agent 改几轮
    var maxFixRounds = 2
    /// 已经交回去改了几轮
    private(set) var round = 0
    /// 等改好的版本最多等多久（点了「再画一次」之后转圈最多也转这么久）
    var fixTimeout: TimeInterval = 90
    /// 「画布」标签 + ⤢ 浮在画布右上角；false = 外壳自己把 accessory 放进标题那行
    var overlaysAccessory = true { didSet { needsLayout = true } }
    /// 最近一次自检的报告
    private(set) var lastReport: AICanvasReport?
    /// 看不见时（在一摞下面、卡片收成一行、用过的、窗口藏起来）不留网页进程：停掉，换成最后一张截图；
    /// 再看得见时用同一份（检查过的）html 重新载入，不再自检。卡片里的画布打开，单独用的（画廊、放大）不用
    var parksWhenHidden = false { didSet { scheduleParkCheck() } }
    /// 现在是停着的（显示截图，没有网页进程）
    private(set) var parked = false

    var onAct: ((String) -> Void)?
    var onBlockedAct: ((String) -> Void)?
    /// 自检有问题、还有轮数：外壳把 report.reportText(round:of:) 当隐藏消息发给 Agent（可以带上截图），拿到改好的版本后调 load(_:)
    var onNeedsFix: ((AICanvasReport, Int) -> Void)?
    var onShown: (() -> Void)?
    var onFailed: ((String) -> Void)?
    var onRetry: (() -> Void)?
    var onEnlarge: (() -> Void)?
    var onHeightChange: (() -> Void)?
    /// 用户在画布里按下 / 拖 / 松开 / 按键（外壳：在操作；按下算看过）
    var onInteract: ((NSEvent.EventType) -> Void)?
    /// 状态变了（标题那行的灰字跟着换）
    var onStateChange: (() -> Void)?

    /// 「画布」小标签 + ⤢（放大）
    let accessory = AICanvasAccessory()

    private let checks: Bool
    private let heightOverride: CGFloat?
    private let checkPanel = AICanvasCheckPanel()
    private let failPanel = AICanvasFailPanel()
    private let liveClip = AICanvasFlipped()
    /// 停着时 / 刚恢复还没载完时盖在上面的截图
    private let stillView = AICanvasStillView()
    private var live: AICanvasSession?
    /// 换新版时还在显示的旧网页（新的载完淡过去再停）
    private var outgoing: AICanvasSession?
    private var started = false
    private var halted = false
    private var generation = 0
    private var fixTimer: Timer?
    private var retryTimer: Timer?
    private var tallPings = 0
    private var parkGen = 0
    private var stillGen = 0
    private var lastStill: CGImage?
    private var windowObservers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// checks = false：不自检直接显示（Agent 已经用预览工具看过 / 放大看 / 这一版已经查过）
    init(spec: AICanvasSpec, width: CGFloat, checks: Bool = true, height: CGFloat? = nil) {
        self.spec = spec
        self.width = width
        self.checks = checks
        heightOverride = height
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height ?? spec.height))
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        liveClip.wantsLayer = true
        liveClip.layer?.cornerRadius = 14
        liveClip.layer?.cornerCurve = .continuous
        liveClip.layer?.masksToBounds = true
        liveClip.layer?.backgroundColor = AICanvasSandbox.background.cgColor
        liveClip.isHidden = true
        stillView.isHidden = true
        liveClip.addSubview(stillView)
        addSubview(checkPanel)
        addSubview(liveClip)
        addSubview(failPanel)
        addSubview(accessory)
        failPanel.isHidden = true
        accessory.onZoom = { [weak self] in self?.onEnlarge?() }
        failPanel.onRetry = { [weak self] in self?.retryPressed() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("画布：" + spec.alt)
        updateAccessory()
        if !checks, let s = Self.cachedStill(spec, width) { lastStill = s }
        // 放进来后下一轮开始（外壳可以先设好回调）
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit { windowObservers.forEach { NotificationCenter.default.removeObserver($0) } }

    /// 画布高度（自检、显示时）
    var canvasHeight: CGFloat { heightOverride ?? spec.height }

    /// 给标题那行的灰字
    var statusNote: String? {
        switch state {
        case .checking, .idle: return checks ? "画好了，先自己看一眼" : nil
        case .waitingFix: return "有问题，在改…"
        case .loadingLive, .shown: return nil
        case .failed: return nil
        }
    }

    // MARK: 尺寸

    func height(forWidth w: CGFloat) -> CGFloat {
        if case .failed = state { return failPanel.height(forWidth: w) }
        return canvasHeight
    }

    override var intrinsicContentSize: NSSize { NSSize(width: width, height: height(forWidth: width)) }

    override func layout() {
        super.layout()
        let b = NSRect(x: 0, y: 0, width: bounds.width, height: canvasHeight)
        checkPanel.frame = b
        liveClip.frame = b
        live?.webView.frame = liveClip.bounds
        outgoing?.webView.frame = liveClip.bounds
        stillView.frame = liveClip.bounds
        failPanel.frame = NSRect(x: 0, y: 0, width: bounds.width, height: failPanel.height(forWidth: bounds.width))
        let a = accessory.preferredSize
        if overlaysAccessory {
            accessory.frame = NSRect(x: bounds.width - a.width - 8, y: 8, width: a.width, height: a.height)
        }
    }

    // MARK: 流程

    /// 开始（init 之后会自己调一次；重复调没事）
    func start() {
        guard !started, !halted else { return }
        started = true
        if checks { runCheck(isFix: false) } else { showLive() }
    }

    /// 新版本：在等改好的版本时算下一轮；否则（整张换了 / 点了再画一次之后）从头来
    func load(_ newSpec: AICanvasSpec) {
        guard !halted else { return }
        let isFix = state == .waitingFix
        spec = newSpec
        setAccessibilityLabel("画布：" + newSpec.alt)
        started = true
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        failPanel.busy = false
        tearDownLive()
        if !isFix { round = 0 }
        if checks { runCheck(isFix: isFix) } else { showLive() }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 新版本已经在离屏查过了（checked = true）：不再自检。正显示着 → 旧的留着，新的载完淡过去；停着 → 换掉 html，露出来时再载；
    /// 别的状态（还在自检 / 等改 / 没画成）→ 直接显示新的。checked = false 同 load(_:)
    func load(_ newSpec: AICanvasSpec, checked: Bool) {
        guard checked else { load(newSpec); return }
        guard !halted else { return }
        let wasShown = state == .shown
        spec = newSpec
        setAccessibilityLabel("画布：" + newSpec.alt)
        started = true
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        failPanel.busy = false
        round = 0
        lastStill = Self.cachedStill(newSpec, width)
        if wasShown && parked {
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            scheduleParkCheck()
        } else if wasShown && live != nil {
            swapLive()
        } else {
            generation += 1
            tearDownLive()
            showLive()
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    /// 外面判定失败（Agent 没回、出错）
    func fail(_ reason: String) {
        generation += 1
        fixTimer?.invalidate()
        tearDownLive()
        state = .failed(reason)
    }

    /// 停掉一切（卡片关掉、卡片从栏里拿掉时）：之后不会再载入网页
    func stop() {
        halted = true
        generation += 1
        parkGen += 1
        fixTimer?.invalidate()
        retryTimer?.invalidate()
        tearDownLive()
    }

    private func retryPressed() {
        guard case .failed = state, !failPanel.busy else { return }
        failPanel.busy = true
        round = 0
        // Agent 一直没回：别一直转圈，过一会儿又能点
        retryTimer?.invalidate()
        let t = Timer(timeInterval: fixTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.failPanel.busy = false }
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
        onRetry?()
    }

    private var dwell: TimeInterval { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.2 : 0.55 }

    /// 自检：写好了 → 在沙盒里跑一遍 → 看一眼截图 → 都对了 / 交回去改 / 图没画成
    private func runCheck(isFix: Bool) {
        generation += 1
        let gen = generation
        state = .checking
        if !isFix { checkPanel.rows = [] }
        checkPanel.add(.init(.ok, isFix ? "改好了" : "写好了", AICanvasSandbox.describe(spec.html)))
        checkPanel.add(.init(.spin, "在沙盒里跑一遍"))
        let began = CACurrentMediaTime()
        let s = spec
        AICanvasSandbox.check(s, width: width) { [weak self] report in
            guard let self, gen == self.generation else { return }
            self.lastReport = report
            let wait = max(0, self.dwell - (CACurrentMediaTime() - began))
            self.after(wait, gen) { self.showRunResult(report, gen) }
        }
    }

    private func showRunResult(_ r: AICanvasReport, _ gen: Int) {
        let run = r.problems.filter { $0.kind.isRunProblem }
        if let p = run.first {
            checkPanel.replaceLast(.init(.warn, "在沙盒里跑一遍", run.count > 1 ? "\(p.detail) 等 \(run.count) 处" : p.detail))
        } else {
            checkPanel.replaceLast(.init(.ok, "在沙盒里跑一遍", "没报错 · 高 \(Int(r.contentSize.height.rounded()))pt 没超"))
        }
        checkPanel.add(.init(.spin, "看一眼截图"))
        after(dwell, gen) { self.showLookResult(r, gen) }
    }

    private func showLookResult(_ r: AICanvasReport, _ gen: Int) {
        let look = r.problems.filter { !$0.kind.isRunProblem }
        if r.snapshot == nil {
            checkPanel.replaceLast(.init(.warn, "看一眼截图", "没拿到截图"))
        } else if let p = look.first {
            checkPanel.replaceLast(.init(.warn, "看一眼截图", look.count > 1 ? "\(p.detail) 等 \(look.count) 处" : p.detail))
        } else {
            checkPanel.replaceLast(.init(.ok, "看一眼截图", "不是空白 · 字都看得清"))
        }
        if r.ok {
            checkPanel.add(.init(.ok, "都对了", "出图"))
            // 自检的截图就是卡片里会显示的样子：先记下（停着时、飞进「用过的」时画它）
            if let img = r.snapshot { lastStill = img; Self.cacheStill(img, spec, width) }
            after(0.25, gen) { self.showLive() }
        } else if round < maxFixRounds {
            round += 1
            checkPanel.add(.init(.warn, "发现 \(r.problems.count) 处问题", "交回去改 · 第 \(round) / \(maxFixRounds) 轮"))
            checkPanel.add(.init(.spin, "等它改好"))
            state = .waitingFix
            fixTimer?.invalidate()
            let t = Timer(timeInterval: fixTimeout, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state == .waitingFix, gen == self.generation else { return }
                    self.fail("没等到改好的版本")
                }
            }
            RunLoop.main.add(t, forMode: .common)
            fixTimer = t
            onNeedsFix?(r, round)
        } else {
            fail("自己检查了 \(maxFixRounds) 轮还是不对（\(r.problems.first?.detail ?? "")）")
        }
    }

    private func after(_ t: TimeInterval, _ gen: Int, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self, gen == self.generation else { return }
            f()
        }
    }

    /// 新开一个卡片里的网页（同一个沙盒）：看门狗、超高、内存 / CPU 盯着；loaded 时回调
    private func makeLive(_ gen: Int, loaded: @escaping (AICanvasSession) -> Void) -> AICanvasSession {
        let s = AICanvasSession(frame: liveClip.bounds, mode: .live)
        s.monitorsResources = true
        s.onAct = { [weak self] id in
            guard let self else { return }
            if self.spec.bridge[id] != nil { self.onAct?(id) } else { self.onBlockedAct?(id) }
        }
        s.onRejectedAct = { [weak self] id in self?.onBlockedAct?(id) }
        s.onLoaded = { [weak self, weak s] in
            self?.after(0.08, gen) { if let s { loaded(s) } }
        }
        s.onHang = { [weak self, weak s] in if self?.live === s { self?.fail("画布卡住了，已停掉") } }
        s.onTerminated = { [weak self, weak s] why in if self?.live === s { self?.fail("画布没跑起来（\(why)）") } }
        s.onResourceLimit = { [weak self, weak s] why in if self?.live === s { self?.fail(why + "，已停掉") } }
        s.onPing = { [weak self, weak s] h in
            guard let self, self.state == .shown, self.live === s else { return }
            // 显示后内容长得比画布高出一截（一直往里加东西）：停掉
            self.tallPings = h > self.canvasHeight + 24 ? self.tallPings + 1 : 0
            if self.tallPings >= 2 { self.live?.stop(kill: true); self.fail("画布超高了，已停掉") }
        }
        s.webView.onUserEvent = { [weak self] type in self?.userEvent(type) }
        s.webView.frame = liveClip.bounds
        s.webView.autoresizingMask = [.width, .height]
        liveClip.addSubview(s.webView, positioned: .below, relativeTo: stillView)
        s.load(spec.html)
        s.startWatchdog()
        return s
    }

    /// 卡片里的那份：同一个沙盒，载完淡入。卡片里的画布看不见时先不开网页（停着，显示自检的截图），露出来再载
    private func showLive() {
        generation += 1
        let gen = generation
        if parksWhenHidden && !isShowing {
            parked = true
            liveClip.isHidden = false
            liveClip.alphaValue = 1
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            stillView.isHidden = false
            stillView.alphaValue = 1
            state = .shown
            onShown?()
            return
        }
        // 没自检就显示的（这一版查过：重建的卡、用过的点开看）：有上次的截图就先盖着，网页载完再淡过去
        let fromStill = !checks && lastStill != nil
        state = .loadingLive
        if fromStill {
            liveClip.isHidden = false
            liveClip.alphaValue = 1
            stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
            stillView.alphaValue = 1
            stillView.isHidden = false
        }
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            self.live = self.makeLive(gen) { [weak self] _ in self?.reveal(fromStill: fromStill) }
            self.liveClip.isHidden = false
            if !fromStill { self.liveClip.alphaValue = 0 }
        }
    }

    private func reveal(fromStill: Bool = false) {
        guard state == .loadingLive else { return }
        state = .shown
        liveClip.alphaValue = 1
        if fromStill {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                ctx.allowsImplicitAnimation = true
                stillView.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, !self.parked, !self.snapshotting else { return }
                self.stillView.isHidden = true
                self.stillView.alphaValue = 1
            })
            scheduleStillRefresh(after: 0.6)
            onShown?()
            scheduleParkCheck()
            return
        }
        stillView.isHidden = true
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let l = liveClip.layer {
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 0
            o.toValue = 1
            var anims: [CAAnimation] = [o]
            if !reduce {
                let t = CABasicAnimation(keyPath: "transform")
                let b = liveClip.bounds
                var m = CATransform3DMakeTranslation(b.width * 0.01, b.height * 0.01, 0)
                m = CATransform3DScale(m, 0.98, 0.98, 1)
                t.fromValue = NSValue(caTransform3D: m)
                t.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anims.append(t)
            }
            let g = CAAnimationGroup()
            g.animations = anims
            g.duration = reduce ? 0.15 : 0.5
            g.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            l.add(g, forKey: "cvIn")
        }
        scheduleStillRefresh(after: 0.6)
        onShown?()
        scheduleParkCheck()
    }

    /// 换新版（已经查过）：旧的网页留着，新的在上面载完淡入，再停掉旧的
    private func swapLive() {
        generation += 1
        let gen = generation
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = live
        live = nil
        tallPings = 0
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            let s = self.makeLive(gen) { [weak self] s in
                guard let self, self.live === s else { return }
                let old = self.outgoing
                self.outgoing = nil
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.3
                    ctx.allowsImplicitAnimation = true
                    s.webView.animator().alphaValue = 1
                }, completionHandler: {
                    old?.stop(kill: false)
                    old?.webView.removeFromSuperview()
                })
                self.scheduleStillRefresh(after: 0.6)
                self.onShown?()
            }
            s.webView.alphaValue = 0
            self.live = s
        }
    }

    private func tearDownLive() {
        live?.stop(kill: false)
        live?.webView.removeFromSuperview()
        live = nil
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = nil
        liveClip.isHidden = true
        stillView.isHidden = true
        parked = false
        tallPings = 0
    }

    private func stateChanged(_ old: State) {
        let failed: Bool = { if case .failed = state { return true } else { return false } }()
        checkPanel.isHidden = failed || state == .shown
        checkPanel.animating = state == .checking || state == .waitingFix || state == .loadingLive
        failPanel.isHidden = !failed
        if case .failed(let why) = state {
            failPanel.reason = why
            failPanel.busy = false
            tearDownLive()
        }
        updateAccessory()
        let oldFailed: Bool = { if case .failed = old { return true } else { return false } }()
        if failed != oldFailed { invalidateIntrinsicContentSize(); needsLayout = true; onHeightChange?() }
        onStateChange?()
        if case .failed(let why) = state { onFailed?(why) }
    }

    private func updateAccessory() {
        accessory.showsZoom = state == .shown
        accessory.isHidden = overlaysAccessory && !(state == .shown || state == .checking || state == .waitingFix || state == .loadingLive)
        needsLayout = true
    }

    // MARK: 用户在画布里

    private func userEvent(_ type: NSEvent.EventType) {
        onInteract?(type)
        // 点过、拖过、按过键：画布的样子可能变了，截图过一会儿重拍
        if type == .leftMouseUp || type == .keyUp || type == .keyDown { scheduleStillRefresh(after: 0.35) }
    }

    // MARK: 截图（飞进「用过的」、停着时用）

    /// 现在画布上的样子（合成在画布底色上）；显示着的时候才有
    var still: CGImage? { state == .shown ? lastStill : nil }

    private var snapshotting = false
    /// 拍静态图（cacheDisplay 画不出网页）之前：把最后一张截图盖在网页上面，「画布」小标签照样在最上面；返回有没有盖
    @discardableResult
    func beginSnapshot() -> Bool {
        guard state == .shown, !parked, live != nil, let img = lastStill else { return false }
        snapshotting = true
        stillView.image = NSImage(cgImage: img, size: liveClip.bounds.size)
        stillView.alphaValue = 1
        stillView.isHidden = false
        return true
    }

    /// 拍完：拿掉盖上的截图
    func endSnapshot() {
        guard snapshotting else { return }
        snapshotting = false
        if !parked { stillView.isHidden = true }
    }

    private final class StillBox { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let stillCache: NSCache<NSString, StillBox> = { let c = NSCache<NSString, StillBox>(); c.countLimit = 24; return c }()
    private static func stillKey(_ s: AICanvasSpec, _ w: CGFloat) -> NSString { "\(Int(w))#\(s.checkKey.hashValue)" as NSString }
    private static func cachedStill(_ s: AICanvasSpec, _ w: CGFloat) -> CGImage? { stillCache.object(forKey: stillKey(s, w))?.image }
    private static func cacheStill(_ i: CGImage, _ s: AICanvasSpec, _ w: CGFloat) { stillCache.setObject(StillBox(i), forKey: stillKey(s, w)) }

    private func scheduleStillRefresh(after t: TimeInterval) {
        stillGen += 1
        let g = stillGen
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self, g == self.stillGen else { return }
            self.refreshStill()
        }
    }

    /// 给卡片里的网页拍一张（看得见、载完了才拍）
    private func refreshStill() {
        guard state == .shown, !parked, let s = live, s.loaded, !s.stopped, s.webView.window != nil else { return }
        let cfg = WKSnapshotConfiguration()
        cfg.rect = s.webView.bounds
        let spec = self.spec, w = width
        s.webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self, let image, self.spec == spec, let cg = Self.composite(image) else { return }
            self.lastStill = cg
            Self.cacheStill(cg, spec, w)
        }
    }

    /// 截图合成在画布底色上（网页背景是透明的）
    private static func composite(_ image: NSImage) -> CGImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 0, cg.height > 0,
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(AICanvasSandbox.background.cgColor)
        ctx.fill(r)
        ctx.draw(cg, in: r)
        return ctx.makeImage()
    }

    // MARK: 看不见时停掉网页进程

    /// 在显示：在窗口里、窗口显示着、自己和上面都没藏起来
    private var isShowing: Bool {
        guard let w = window, w.isVisible, !isHiddenOrHasHiddenAncestor else { return false }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers = []
        if let w = window {
            for n in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: .main) { [weak self] _ in self?.scheduleParkCheck() })
            }
        }
        scheduleParkCheck()
    }

    override func viewDidHide() { super.viewDidHide(); scheduleParkCheck() }
    override func viewDidUnhide() { super.viewDidUnhide(); scheduleParkCheck() }

    /// 看不见 0.6 秒以上才停（换列、摞里翻页时会先拿下来再放上去）；露出来马上恢复
    private func scheduleParkCheck() {
        guard parksWhenHidden, !halted else { return }
        parkGen += 1
        let g = parkGen
        DispatchQueue.main.asyncAfter(deadline: .now() + (isShowing ? 0 : 0.6)) { [weak self] in
            guard let self, g == self.parkGen else { return }
            self.applyParking()
        }
    }

    private func applyParking() {
        guard parksWhenHidden, !halted, state == .shown else { return }
        if isShowing { if parked { unpark() } } else if !parked && live != nil { park() }
    }

    /// 停：网页进程关掉，盖上最后一张截图（没有截图就是画布底色）
    private func park() {
        generation += 1
        live?.stop(kill: false)
        live?.webView.removeFromSuperview()
        live = nil
        outgoing?.stop(kill: false)
        outgoing?.webView.removeFromSuperview()
        outgoing = nil
        parked = true
        stillView.image = lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
        stillView.alphaValue = 1
        stillView.isHidden = false
        liveClip.isHidden = false
        liveClip.alphaValue = 1
    }

    /// 恢复：同一份 html 重新载入（不再自检），载完截图淡出
    private func unpark() {
        generation += 1
        let gen = generation
        parked = false
        stillView.image = stillView.image ?? lastStill.map { NSImage(cgImage: $0, size: liveClip.bounds.size) }
        stillView.isHidden = false
        AICanvasSandbox.prepare { [weak self] ok in
            guard let self, gen == self.generation else { return }
            guard ok else { self.fail("沙盒没准备好"); return }
            self.live = self.makeLive(gen) { [weak self] s in
                guard let self, self.live === s else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.2
                    ctx.allowsImplicitAnimation = true
                    self.stillView.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self, !self.parked else { return }
                    self.stillView.isHidden = true
                    self.stillView.alphaValue = 1
                })
                self.scheduleStillRefresh(after: 0.5)
            }
        }
    }

    // MARK: 放大 / 测试用

    /// 放大看：同一份内容、不再自检，桥照样指回这张卡
    func enlargedCopy(width: CGFloat, height: CGFloat) -> AICanvasView {
        let v = AICanvasView(spec: spec, width: width, checks: false, height: height)
        v.onAct = { [weak self] id in self?.onAct?(id) }
        v.onBlockedAct = { [weak self] id in self?.onBlockedAct?(id) }
        return v
    }

    /// 卡片里正在显示的网页（测试用）
    var liveWebView: AICanvasWebView? { live?.webView }
    /// 卡片里那份取消掉的导航 / 新窗口（测试用）
    var liveBlockedNavigations: Int { live?.blockedNavigations ?? 0 }
    /// 自检进度那几行（测试用）
    var progressLines: [String] { checkPanel.rows.map { $0.title + ($0.detail.map { " · " + $0 } ?? "") } }
    /// 「再画一次」按钮（测试用：模拟按下）
    func pressRetryForTesting() { retryPressed() }
    /// 「再画一次」在转圈（测试用）
    var retryBusy: Bool { failPanel.busy }
}

// MARK: - 画布的零件

/// 停着时 / 拍静态图时盖在画布上的截图：圆角自己裁（离屏 cacheDisplay 不管图层的圆角）；不接点击（点了落到卡片上）
private final class AICanvasStillView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).addClip()
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private class AICanvasFlipped: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 彩虹细环转圈（同卡片的 .spin）
private final class AICanvasSpinner: AICanvasFlipped {
    private let ring = CALayer()

    init(side: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        ring.frame = bounds
        let colors = AIViewStyle.rainbow
        let c = CGPoint(x: side / 2, y: side / 2)
        for (i, col) in colors.enumerated() {
            let s = CAShapeLayer()
            let p = CGMutablePath()
            p.addArc(center: c, radius: side / 2 - 1, startAngle: .pi * 2 * CGFloat(i) / CGFloat(colors.count),
                     endAngle: .pi * 2 * CGFloat(i + 1) / CGFloat(colors.count) + 0.06, clockwise: false)
            s.path = p
            s.strokeColor = col.cgColor
            s.fillColor = nil
            s.lineWidth = 2
            ring.addSublayer(s)
        }
        layer?.addSublayer(ring)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard ring.animation(forKey: "spin") == nil else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        a.toValue = Double.pi * 2
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        ring.add(a, forKey: "spin")
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 自检进度（稿里 .cvck）：网格 + 两团光 + 扫光，进度一行行从下往上长
private final class AICanvasCheckPanel: AICanvasFlipped {
    struct Row: Equatable {
        enum Icon: Equatable { case ok, warn, spin }
        var icon: Icon
        var title: String
        var detail: String?
        init(_ icon: Icon, _ title: String, _ detail: String? = nil) { self.icon = icon; self.title = title; self.detail = detail }
    }

    var rows: [Row] = [] { didSet { rebuild() } }
    var animating = false { didSet { if animating != oldValue { updateShimmer() } } }
    private var spinners: [AICanvasSpinner] = []
    private let shimmer = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        shimmer.colors = [NSColor.clear.cgColor, NSColor(white: 1, alpha: 0.07).cgColor, NSColor.clear.cgColor]
        shimmer.locations = [0.3, 0.5, 0.7]
        shimmer.startPoint = CGPoint(x: 0, y: 0.45)
        shimmer.endPoint = CGPoint(x: 1, y: 0.55)
        layer?.addSublayer(shimmer)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func add(_ r: Row) { rows.append(r) }
    func replaceLast(_ r: Row) { if rows.isEmpty { rows = [r] } else { rows[rows.count - 1] = r } }

    private func rebuild() {
        spinners.forEach { $0.removeFromSuperview() }
        spinners = rows.filter { $0.icon == .spin }.map { _ in AICanvasSpinner(side: 14) }
        spinners.forEach(addSubview)
        setAccessibilityValue(rows.map { $0.title + ($0.detail.map { "：" + $0 } ?? "") }.joined(separator: "；"))
        needsLayout = true
        needsDisplay = true
    }

    private func updateShimmer() {
        shimmer.removeAllAnimations()
        shimmer.isHidden = !animating || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !shimmer.isHidden else { return }
        let a = CABasicAnimation(keyPath: "locations")
        a.fromValue = [-0.4, -0.2, 0]
        a.toValue = [1, 1.2, 1.4]
        a.duration = 1.6
        a.repeatCount = .infinity
        shimmer.add(a, forKey: "skel")
    }

    private static let rowH: CGFloat = 22

    /// 从下往上排（最新的在最下面），放不下的旧行切掉
    private var rowFrames: [NSRect] {
        let pad: CGFloat = 12
        var y = bounds.height - pad - Self.rowH
        var out = [NSRect](repeating: .zero, count: rows.count)
        for i in rows.indices.reversed() {
            out[i] = NSRect(x: pad, y: y, width: bounds.width - pad * 2, height: Self.rowH)
            y -= Self.rowH
        }
        return out
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shimmer.frame = bounds
        CATransaction.commit()
        let fr = rowFrames
        var k = 0
        for (i, r) in rows.enumerated() where r.icon == .spin {
            spinners[k].frame = NSRect(x: fr[i].minX + 1, y: fr[i].minY + 4, width: 14, height: 14)
            spinners[k].isHidden = fr[i].minY < 4
            k += 1
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        NSColor(white: 0, alpha: 0.26).setFill()
        b.fill()
        // 两团光
        for (cx, cy, rx, ry, col) in [(0.3, 0.4, 120.0, 60.0, AIViewStyle.rgb(0x3d87ff, 0.16)), (0.72, 0.58, 140.0, 70.0, AIViewStyle.rgb(0xa85cf5, 0.14))] {
            ctx.saveGState()
            ctx.translateBy(x: b.width * cx, y: b.height * cy)
            ctx.scaleBy(x: 1, y: CGFloat(ry / rx))
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [col.cgColor, col.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: CGFloat(rx), options: [])
            }
            ctx.restoreGState()
        }
        // 网格
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.035).cgColor)
        ctx.setLineWidth(1)
        var x: CGFloat = 0
        while x < b.width { ctx.move(to: CGPoint(x: x + 0.5, y: 0)); ctx.addLine(to: CGPoint(x: x + 0.5, y: b.height)); x += 28 }
        var y: CGFloat = 0
        while y < b.height { ctx.move(to: CGPoint(x: 0, y: y + 0.5)); ctx.addLine(to: CGPoint(x: b.width, y: y + 0.5)); y += 28 }
        ctx.strokePath()
        // 进度
        for (i, f) in rowFrames.enumerated() where f.minY >= 4 {
            let r = rows[i]
            let icon = NSRect(x: f.minX, y: f.minY + 3, width: 16, height: 16)
            switch r.icon {
            case .ok:
                AIViewStyle.green.withAlphaComponent(0.16).setFill()
                NSBezierPath(ovalIn: icon).fill()
                let p = NSBezierPath()
                p.move(to: NSPoint(x: icon.minX + 4.6, y: icon.midY + 0.2))
                p.line(to: NSPoint(x: icon.minX + 7, y: icon.midY + 2.6))
                p.line(to: NSPoint(x: icon.minX + 11.4, y: icon.midY - 2.4))
                p.lineWidth = 1.6
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                AIViewStyle.green.setStroke()
                p.stroke()
            case .warn:
                AIViewStyle.amber.withAlphaComponent(0.2).setFill()
                NSBezierPath(ovalIn: icon).fill()
                AIViewStyle.draw(AIViewStyle.text("!", .systemFont(ofSize: 10, weight: .bold), AIViewStyle.amber, align: .center), in: icon)
            case .spin:
                break
            }
            let title = AIViewStyle.text(r.icon == .spin ? r.title + "…" : r.title, AIViewStyle.font(12, .medium), r.icon == .spin ? AIViewStyle.t2 : AIViewStyle.t1)
            let tsz = AIViewStyle.size(title)
            AIViewStyle.draw(title, in: NSRect(x: f.minX + 24, y: f.minY, width: min(tsz.width, f.width - 24), height: f.height))
            if let d = r.detail {
                let dx = f.minX + 24 + tsz.width + 8
                AIViewStyle.draw(AIViewStyle.text(d, AIViewStyle.font(11.5), r.icon == .warn ? AIViewStyle.amberText : AIViewStyle.t3),
                                 in: NSRect(x: dx, y: f.minY, width: max(0, f.maxX - dx), height: f.height))
            }
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 「图没画成 · 再画一次」（稿里 .cvfail）
private final class AICanvasFailPanel: AICanvasFlipped {
    var reason = "" { didSet { needsLayout = true; needsDisplay = true; setAccessibilityValue("图没画成：" + reason) } }
    var busy = false { didSet { button.busy = busy } }
    var onRetry: (() -> Void)?
    private let button = AICanvasButton(title: "再画一次")

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(button)
        button.onPress = { [weak self] in self?.onRetry?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var text: NSAttributedString {
        let s = NSMutableAttributedString(attributedString: AIViewStyle.text("图没画成", AIViewStyle.font(12.5, .semibold), AIViewStyle.amberText, wrap: true, lineHeight: 1.45))
        if !reason.isEmpty { s.append(AIViewStyle.text(" · " + reason, AIViewStyle.font(12.5), AIViewStyle.amberText, wrap: true, lineHeight: 1.45)) }
        return s
    }

    private func textWidth(_ w: CGFloat) -> CGFloat { max(40, w - 12 - 14 - 9 - button.preferredWidth - 9 - 10) }

    func height(forWidth w: CGFloat) -> CGFloat {
        max(52, min(AIViewStyle.size(text, width: textWidth(w)).height, 54) + 20)
    }

    override func layout() {
        super.layout()
        let bw = button.preferredWidth
        button.frame = NSRect(x: bounds.width - 10 - bw, y: AIViewStyle.px((bounds.height - 32) / 2), width: bw, height: 32)
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        let p = NSBezierPath(roundedRect: b, xRadius: 14, yRadius: 14)
        AIViewStyle.amber.withAlphaComponent(0.08).setFill()
        p.fill()
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: 13.5, yRadius: 13.5)
        rim.lineWidth = 1
        AIViewStyle.amber.withAlphaComponent(0.28).setStroke()
        rim.stroke()
        if let img = AIViewStyle.symbol("arrow.clockwise", 12, .semibold) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                AIViewStyle.amber.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: 12, y: AIViewStyle.px((b.height - img.size.height) / 2), width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let tw = textWidth(b.width)
        let h = min(AIViewStyle.size(text, width: tw).height, 54)
        text.draw(with: NSRect(x: 12 + 14 + 9, y: AIViewStyle.px((b.height - h) / 2), width: tw, height: h),
                  options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
}

/// 卡片按钮的样子（灰底 32 高；同 AICButton 的 normal）
private final class AICanvasButton: AICanvasFlipped {
    var onPress: (() -> Void)?
    var busy = false { didSet { spinner.isHidden = !busy; needsLayout = true; needsDisplay = true } }
    private let title: String
    private let spinner = AICanvasSpinner(side: 13)
    private var pressed = false { didSet { needsDisplay = true } }
    private var hovering = false { didSet { needsDisplay = true } }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        addSubview(spinner)
        spinner.isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var label: NSAttributedString { AIViewStyle.text(title, AIViewStyle.font(12.5, .medium), AIViewStyle.t1) }
    var preferredWidth: CGFloat { ceil(13 + 19 + AIViewStyle.size(label).width + 13) }

    override func layout() {
        super.layout()
        spinner.frame = NSRect(x: 13, y: AIViewStyle.px((bounds.height - 13) / 2), width: 13, height: 13)
    }

    override func draw(_ dirtyRect: NSRect) {
        let a: CGFloat = pressed ? 0.22 : hovering ? 0.16 : 0.1
        NSColor(white: 1, alpha: a).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let lw = AIViewStyle.size(label).width
        let x = busy ? 13 + 19 : (bounds.width - lw) / 2
        AIViewStyle.draw(label, in: NSRect(x: x, y: 0, width: lw, height: bounds.height))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { guard !busy else { return }; pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = bounds.contains(convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let was = pressed
        pressed = false
        if was && inside && !busy { onPress?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard !busy, let onPress else { return false }
        onPress()
        return true
    }
}

/// 「画布」小标签 + ⤢：浮在画布上时垫一层深色胶囊
final class AICanvasAccessory: NSView {
    var showsZoom = true { didSet { if showsZoom != oldValue { needsDisplay = true; invalidateIntrinsicContentSize() } } }
    var onZoom: (() -> Void)?
    private var hoveringZoom = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("放大画布")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    private var label: NSAttributedString { AIViewStyle.text("画布", AIViewStyle.font(10.5, .medium), AIViewStyle.t2) }
    var preferredSize: CGSize { CGSize(width: ceil(9 + AIViewStyle.size(label).width + (showsZoom ? 6 + 22 : 9)), height: 24) }
    override var intrinsicContentSize: NSSize { preferredSize }
    private var zoomRect: NSRect { NSRect(x: bounds.width - 24, y: 1, width: 22, height: 22) }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        NSColor(white: 0, alpha: 0.5).setFill()
        NSBezierPath(roundedRect: b, xRadius: b.height / 2, yRadius: b.height / 2).fill()
        NSColor(white: 1, alpha: 0.12).setStroke()
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: b.height / 2 - 0.5, yRadius: b.height / 2 - 0.5)
        rim.lineWidth = 1
        rim.stroke()
        let ls = AIViewStyle.size(label)
        AIViewStyle.draw(label, in: NSRect(x: 9, y: 0, width: ls.width, height: b.height))
        guard showsZoom else { return }
        let z = zoomRect
        if hoveringZoom { NSColor(white: 1, alpha: 0.12).setFill(); NSBezierPath(ovalIn: z).fill() }
        if let img = AIViewStyle.symbol("arrow.up.left.and.arrow.down.right", 10, .semibold) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                AIViewStyle.t1.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: AIViewStyle.px(z.midX - img.size.width / 2), y: AIViewStyle.px(z.midY - img.size.height / 2), width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func mouseMoved(with event: NSEvent) { hoveringZoom = showsZoom && zoomRect.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hoveringZoom = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        // 整个胶囊都算（小标签太小，手指点不准）
        if showsZoom && bounds.contains(convert(event.locationInWindow, from: nil)) { onZoom?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard showsZoom, let onZoom else { return false }
        onZoom()
        return true
    }
}
