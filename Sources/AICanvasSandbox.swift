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
//
// 按职责分在几个文件里：
// - AICanvasSandbox.swift  沙盒的规矩：内容安全策略、规则表、注入的开头、自检的入口
// - AICanvasSession.swift  沙盒里的一个网页：配置、导航策略、看门狗、资源上限（AICanvasSession / AICanvasWebView）
// - AICanvasBridge.swift   页面和卡片之间唯一的桥：注入的脚本、消息转发
// - AICanvasInbox.swift    页面发来的消息收不收、tapkite.act 放不放行（纯判断）
// - AICanvasReport.swift   自检报告
// - AICanvasCheck.swift    自检的一次运行：离屏跑、量、截图
// - AICanvasLook.swift     量到的和截图上有没有问题（纯判断）
// - AICanvasStills.swift   截图：合成底色、缓存
// - AICanvasView.swift     卡片里的画布
// - AICanvasParts.swift    画布的零件：自检进度、「图没画成」、小标签
import Cocoa
import WebKit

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
