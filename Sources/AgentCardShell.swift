// AgentCardShell.swift — Agent 对话卡片（审阅页 v3.5「卡片本体」）：对话在中间一列，卡片放到旁边一栏
//
// 结构
// - 中间一列：一个透明的无边框面板（AnswerWindow：层级 1，在全屏触控层下面，所有桌面都在，需要打字时才成为 key），
//   默认宽 360pt（拖左右边框改，320–760pt；新开的卡用上次拖到的宽度，双击边框回到 360），从上到下是各自独立的玻璃块（AIGlassBlock，间距 8pt）：
//     问题胶囊（右端一颗星标：关掉以后能找回来）+ 锚 / 钉住 / 关闭三个独立圆钮 → [问题全文] → [往前 N 轮] → 过程 → [结论] → 输入胶囊。
//   问题行和输入胶囊固定，整列超过高度上限时中间几块自己滚动（边缘虚化）。过程 / 往前 N 轮展开着、滚到它的标题那行看不见时，
//   中间那段顶上钉一条「⌃ 收起 · 标题」（AgentStickyCollapseBar），点了收起那一块、滚回它的标题那行。高度上限默认是屏幕可见高度的 76%；拖输入胶囊的底边改
//   （顶边不动，最矮 220pt、最高到屏幕底；内容没那么高时卡片照旧按内容高），新开的卡用上次拖到的上限，双击底边回到默认。
// - 卡片栏（AgentRail）：另一个透明面板，作为子窗口挂在中间一列下面（拖动时一起走），宽 380pt（两列 728pt），顶上和问题胶囊对齐，
//   放在离手指远的那边。没有卡片时藏起来。
// - 窗口背景透明，阴影由窗口服务器按内容算（AnswerWindow.hasShadow，内容变了 refreshShadow）：块之间的缝、四周完全透明，
//   点击 / 随航轻点穿透到下面的应用；块外面只剩确认卡的琥珀光晕（窗口四周为它留了边）。全屏层转来的触摸按块的位置判断
//   （hits / onDragHandle），两个窗口都算，块之间的缝不算。
// - 卡片：每次 setMessage(累计全文) 都喂给 AICardStream：去掉 tapkite 块的正文 → 结论；指令 → 这一轮的卡片（按 id 原地更新）。
//   一轮结束时 finish()；新的一段（新一轮 / 插话 / 卡片上点的交回 Agent）开始时 reset()。
// - 过程和结论分开：一次新的工具调用开始时，这一段已经写出来的正文算过程（「我查一下明天两地的天气。」）——过程块运行中的灰字是它的最后一句，
//   展开每一步时记在工具前面；结论只要最后一次工具调用之后写的，这一段跑完了工具后面还是没字，就整段当结论。卡片照样按全文解析。
// - 边做边报（照稿里 lvNew / lvUpd / lvDrop / lvNotify / lvState / lvOnScreen）：
//   · 看过：点了这张（卡片上任何地方）、滚卡片栏时它露了出来（≥ 60pt 或 60%，没收成一行）、一摞翻到它、展开收成一行的它、
//     从计划小块 / 底边那条跳过来。只是摆在眼前不算。蓝点给这一轮跑着时到的、和更新过新版还没看的。
//   · 同 id 再报：拍过板的（含一摞里待发的）→ 旧的「已过时」、追加更正卡（id-fix，之后再报旧 id 就是它）；在操作的（指针在上面、
//     离开不到 1 秒，而且最近 2 秒在它上面动过、不是触摸藏起来的指针；自己点开了选项；正在给它写标注）→ 顶上「有更新 · 换上」，
//     点了 / 松手才换，按了旧版的按钮先换上、摊开改了啥、再按一次才执行；
//     看过或正露在眼前的 → 原地换、亮一下、「刚更新 · 改了啥」（看过的在看不见的地方 → 底边「更新了 N 张」）；没看过也不在眼前 → 悄悄换。
//   · 撤回：拍过板 → 留着标「已过时」；在操作 → 顶上「这张撤回了 · 收起」；看过或正露在眼前 → 「用过的」里一行「撤回了 · 原因」；
//     没看过也不在眼前 → 直接拿掉。
//   · 新到：3 秒内你滚过卡片栏 → 不抢滚动，底边「新到 N 条」（自己滚到 / 点了就收起）；否则滚过去给你看，一阵（每张间隔不到 1.5 秒）只滚一次，
//     摞起时结果卡放最上面。账本（AICardLedger）按这些真实状态写，接着问时带上。
// - 按钮：agent → 交回 Agent（隐藏消息走 onCardAction，不算用户的一句话）；open / copy / insert / local / edit 本地做；
//   权限请求变成卡片栏顶上的确认卡（琥珀），按了走原来的 completion。决策卡用完 0.4 秒后飞进「用过的」。
// - 插入到发起时的输入框（阶段 5b，审阅页 #insert）：insertTarget = 发起对话时手指下的输入框（应用名、位置；接着问从别的输入框长按就换）。
//   草稿卡的「插入到 <App>」/「复制」TapKite 显示前自己加（AICard.withInsertActions；没有输入框时主按钮是「复制」，Agent 不用知道）；
//   点了把选中语气的那段交给 onInsert（Coordinator 按 AgentInsertFlow 接到 VoiceTyping：原来的输入框 → 那个应用现在聚焦的 → 都没有就复制），
//   插进去后「✓ 已插入到 <App>」+「撤销」（恢复插入前的文本 / ⌘Z）。写作类要求（写 / 回 / 起草 / 翻译 / 改写…）、这一轮没有草稿卡时，
//   结论行复制左边给「插入到 <App>」（整段回答就是草稿）。输入胶囊里说「插进去」「就这么回」= 按最近那张草稿卡的插入（不发给 Agent）。
// - 动效的时长和曲线都用 AIMotion（审阅页 #motion 节奏表）；减弱动态效果时位移 / 缩放换成 150ms 淡入淡出。
// - 一摞（照稿里 deckBlocks / deckRun / deckUndo / deckFlush / deckAdvance）：这一轮不在跑（边做边报时照常一张张出来）、
//   要你拍板的有 2 张以上（这一轮的 + 带过来的；权限确认卡不算，它总是单独在最上面）→ 叠成一摞：最上面那张整张，
//   标题上面「要你拍板 i / n ⌄ · 小圆点 · 稍后」，后面露边角；确认类排前面，再按到的先后。「稍后」放到最后；点「i / n ⌄」摊开。
//   叠过以后这一轮一直按一摞办（只剩 1 张时照常展开）：按了会用完它的按钮（交回 Agent / 本地记一笔）→ 按钮弹一下，0.3 秒后
//   翻到下一张，这张变成下面「处理过 N 件」里的一行「待发」+ 倒计时圈 +「撤销」（回到最上面，什么都没发）；5 秒内又拍了别的，
//   计时重来（从第一件算最多 15 秒）；到点交给 Agent 的合成一条隐藏消息（batchMessage），本地的直接办。那几行转圈等回报 → ✓。
// - 交回 Agent 的（单张卡上点的、一摞里交出去的）都记成 AgentHandoff 等回报：Agent 报了没成功、或这一轮结束了还没回报，
//   2 / 5 / 10 秒后各自动问一次「做了吗？没做就做；做了就只回报 status」（retryMessage），按钮 / 那一行照样转圈、一行小字；
//   3 次都不行标琥珀：「重试」（再问一遍，重新数 3 次）/「改一下」（在卡片下面写标注）。晚到的回报照样认。停下了的不重试。
//   过程块标题照稿里 actHTML：「N 件拍好了，马上一起交出去」/「后台在做 N 件」/「有 N 件没成功」；单张卡在办写最近按的那件
//   还在办的「发送中…」（没成功的那件不再占着标题）。几个时间在 timing 里（测试调短）。
// - 插话（运行中又说了一句）：不开新一轮，过程块里一行「你插了 N 句」+ 最近一句 + Agent 的回复（或转圈）。
// - 卡片标注（2026-12-08，替掉了以前的「引用进输入胶囊」）：长按卡片 / 点「说一下」/「改一下」/「都不合适？」→ 在那张卡下面开一个
//   标注输入框（AgentCardNoteBlock，卡片栏摆），回车记下、Esc 不写了；可以给好几张卡写。写了的卡列在输入胶囊左边的小标签里
//  （✕ 全去掉），下次发话（打字、语音、长按接进来的，见 takeNoteLines）一起带上：看得见的那句后面跟「标注「标题」：…」几行，
//   隐藏前缀【卡片标注】给出这几张卡的 id；只写了标注、没打字也能发。发出去就清掉。正在写标注的卡算「在操作」（新版先挂着）。
// - 接着问（没在运行）：这一轮掉进「往前 N 轮」，过程 / 结论清空；卡片栏带上上一轮还在栏里的结果卡和没拍的决策卡
//   （同一个状态对象，标「上一轮 · 」；新一轮报了同 id / 同标题的就换成新的），用过的留在原来那轮。你打字开的一轮最多带 8 张，
//   留下的结果卡下面写「还有 N 张留在上一轮 · 拿回来」；卡片上点按钮另开的、Agent 自己开的一轮没换话题，全部带过去。
// - 卡片栏的排法（栏头的摊开 / 收起 / 摞起；结果卡多了自动摞起；摊开很多张时往里扩成两列，中间一列往外让、收回时回原处）见 AgentRail。
// - 「打开」只开白名单里的（网址、mailto: / message:、存在的文件、「应用程序」里的应用）；脚本 / 可执行文件只在访达里显示；
//   文件不在了按钮写「找不到了」。tapkite://… 不是打开，是 TapKite 自己办的一件事（接着办、不用了、再跑一次、停用任务…）：
//   交给 performOpen(.tapkite) → AICardLinks（上层登记了怎么办），按结果改那一行 —— 办成且了结的（不用了）那一行变淡、标题划掉、
//   写结果和「撤销」，没办成行内写原因、还能再点，只是去了别处（接着办）不变；结果跟着卡片状态存进对话记录，
//   同一份记录在别处（设置页）点了，这里当场跟上（AICardLinkEvent）。
// - 视图卡（审阅页 v3.3「视图卡」、边做边报「画布也一样」）：积木直接画；画布一到，卡片上画布的位置显示自检进度（结论不等它），
//   过了淡入；没过 → 报告（reportText(round:of: 2)）当隐藏消息【画布自检】交回 Agent（和卡片按钮同一条路：运行中插进去、空闲时发；
//   不算用户的操作、不等回报、不自动重试），它回一个同 id 的 put = 改好的版本，悄悄换上、接着查；2 轮还不行「图没画成 · 再画一次」，
//   点了再要一版（轮数从头算）。一次回复最多 1 张画布，多的只显示 alt（账本里告诉 Agent）。
//   显示过的画布又报新版：先在离屏查，过了才按边做边报的规矩换上（旧的照样显示；在画布里悬停 / 拖 / 点算在操作，点了算看过）；
//   新版没过照样交回改，2 轮还不行就留着旧的。画布里 tapkite.act(id) = 点 bridge 指的那个按钮（同一条路：一摞、重试、白名单都照旧），
//   没声明的拦下、卡片上一行小字。⤢ 放大（AgentCanvasEnlarge），关卡片时所有画布停掉。
// - 1 分钟规则 / 右上角（阶段 4a，规矩在 AgentShelf）：这里记状态（dock 在哪、compact 精简卡、seen 看没看过、stale 变淡、isMain 主会话），
//   两个窗口收到的点击 / 滚动 / 按键、全屏层转来的拖动 / 长按、卡片上的按钮、按住说话都报「碰了一下」（touched）；
//   收着 / 归档时两个窗口拿下来、不排位置；右上角展开时中间一列贴着屏幕右上角、卡片栏放左边、不分两列；
//   精简卡没有输入胶囊、结论只露前几行（「碰一下看完整内容 · 还有 N 张卡片」）、卡片栏只开一张（要你拍板的优先）；
//   完整卡还有别的在等你时输入胶囊上面一行「下一个等你的」。顶上两个钮意思固定：「–」= 收到右上角（任务照跑；Esc / ⌘W 同样），
//   「✕」= 关闭（进「最近」、对话记录里还在）；还在跑时先变成「停下并关闭」，3 秒内再点一下才停下关掉。
//   问题胶囊拖到右上角的虚线框里松手 = 收回胶囊。快到 1 分钟时问题胶囊底边一条琥珀倒计时细线。
// - 接着问还是新开（阶段 4b；去哪由 Coordinator 按 AgentRouter 定）：锚 = 锁定为主会话（白底黑字；同时只有一个，交给 AgentShelf.setMain；
//   关掉就解除；关闭钮对主会话照常是 ✕，点别处才只收不关）。接进来的那一轮过程块第一行「接着问 · 带上了 Numbers「Q4 预算」的内容」
//   （拿不准 琥珀、主会话 白）+「改成新对话」（onSplit；调用方停掉这一轮后 dropRounds 回到接进来之前，在原处另开）。
//   收着 / 展开着 / 归档的对话接进一句时拿到手边（showNear，AgentShelf.bringToHand）。
// 所有 API 在主线程调用；对外坐标一律 CG（主屏左上角原点，y 向下）。
import Cocoa
import UniformTypeIdentifiers
import QuartzCore

// MARK: - 公开 API

extension AnswerPanel {
    /// 新开一张 Agent 对话卡片（手边那张有内容的收到右上角、空的关掉；钉住的、右上角的不动）。
    /// appBundleID：发起应用（问题胶囊左边、胶囊架的圆点上显示它的图标）；originWindow：发起时手指下的窗口（点圆点时亮一下它的边框）；
    /// agentName 不显示（卡片上不写是哪个 AI）。docked = 直接在右上角展开（从「最近」重新打开）。
    /// restoring = 按记录直接收在胶囊架上（重启后放回上次开着的、自动任务的结果、设置页在后台接着办）：不展开、不让别的卡让位
    /// （archived：归档着；hidden：圆点先藏着，等从发起处飞过去落地再露出来，见 AgentShelf.arrived）；放好后调 AgentCard.finishRestore。
    /// 返回的句柄绑定一个 Agent 会话；卡片关闭（含点别处关闭、划走）时回调 onClose。
    func openAgentCard(question: String, near point: CGPoint, agentName: String, appBundleID: String? = nil,
                       originWindow: CGWindowID? = nil, docked: Bool = false,
                       restoring: (archived: Bool, main: Bool)? = nil, hidden: Bool = false) -> AgentCard {
        if let restoring, shelf.enabled {
            let impl = register(AgentCardShell(appBundleID: appBundleID))
            impl.current.question = question.trimmingCharacters(in: .whitespacesAndNewlines)
            shelf.placeRestored(impl, archived: restoring.archived, main: restoring.main, hidden: hidden)
            updateMonitors()
            return AgentCard(impl)
        }
        closeDismissable(except: nil)
        let impl = register(AgentCardShell(appBundleID: appBundleID))
        impl.originWindow = originWindow
        if docked && shelf.enabled {
            impl.current.question = question.trimmingCharacters(in: .whitespacesAndNewlines)
            impl.shelfDisplay = (ScreenGeometry.screen(containing: point) ?? NSScreen.main)?.tapkiteDisplayID
            impl.dock = .shelf
            shelf.expand(impl, auto: false, animated: false)
            impl.markShown()
        } else {
            impl.present(question: question, near: point)
        }
        updateMonitors()
        return AgentCard(impl)
    }
}

/// Agent 对话卡片句柄（主线程使用）。卡片关闭后，对句柄的调用都会被安全忽略。
final class AgentCard {
    let impl: AgentCardShell
    init(_ impl: AgentCardShell) { self.impl = impl }

    /// 接着问：这一轮掉进「往前 N 轮」，开新的一轮（运行中调用 = 插话）
    func appendUser(_ text: String) { impl.appendUser(text) }
    /// Agent 自己开的一轮（后台任务跑完接着做）：开新一轮，但不当成用户说的话
    func beginAgentRound(_ text: String) { impl.beginAgentRound(text) }
    /// 输入胶囊里带着的东西（指的几处取到的场景、贴进来 / 截下来的图片和文件的路径）：发这句话之前取走
    func takeCarried() -> (scenes: [Any], files: [String]) { impl.takeCarried() }
    /// 点了输入胶囊上的「指一处」/「＋」里的「截一块屏幕」（或按了 ⌘⇧P / ⌘⇧S）。正在指时再来一次指一处（或按 Esc）= 不指了
    var onCarryTool: ((AgentCardShell.CarryTool) -> Void)? { get { impl.onCarryTool } set { impl.onCarryTool = newValue } }
    /// 正在为这张卡指一处：「指一处」亮着，占位字说怎么做
    func setPicking(_ on: Bool) { impl.setPicking(on) }
    /// 正在为这张卡截一块屏幕（系统的框选开着）
    func setCapturing(_ on: Bool) { impl.capturing = on }
    /// 指了一处：先占一个位置（「正在看这里…」）。flying：光球还在路上，落下（revealCarried）标签才出来。带不了 / 带满了返回 nil
    func beginCarriedScene(flying: Bool) -> Int? { impl.beginCarriedScene(flying: flying) }
    func revealCarried(_ id: Int) { impl.revealCarried(id) }
    /// 那一处取到了（payload 为 nil = 没取到：去掉）
    func finishCarriedScene(_ id: Int, title: String, preview: ComposerPreview?, payload: Any?) {
        impl.finishCarriedScene(id, title: title, preview: preview, payload: payload)
    }
    /// 带上图片 / 文件（截下来的一块屏幕）
    @discardableResult
    func addAttachments(_ paths: [String], screenshot: Bool = false) -> Int { impl.addAttachments(paths, screenshot: screenshot) }
    /// 新带上的东西在输入胶囊里落在哪（CG）；卡片没露着时是 nil
    var carryLanding: CGPoint? { impl.carryLanding }
    var carryFull: Bool { impl.carryFull }
    /// 卡片下面写了的标注：「标注「标题」：…」几行（调用方接在这句后面一起发），取过就清掉；没有是 nil。隐藏前缀的 id 由 hiddenContext 带上
    func takeNoteLines() -> String? { impl.takeNoteLines() }
    /// 运行中又说了一句：不开新一轮，过程块里记一行。steering = 会话能插话（不能插话时会先打断这一轮再带上这句重发）
    func interject(_ text: String, steering: Bool, splittable: Bool = false) { impl.interject(text, steering: steering, splittable: splittable) }
    /// 点了插话那行的「改成新对话」/ 把那一行从这个对话里拿掉
    var onSplitInterjection: (() -> Void)? { get { impl.onSplitInterjection } set { impl.onSplitInterjection = newValue } }
    func removeLastInterjection() { impl.removeLastInterjection() }
    /// 当前这一段回答（累计全文，流式频繁调用）：tapkite 块变成卡片，其余是结论
    func setMessage(_ markdown: String) { impl.setMessage(markdown) }
    /// 记进对话记录的回答：结论正文（去掉卡片块）+ 这一段报过的卡片标题
    var recordedReply: String { impl.recordedReply }
    /// 记进对话记录的原文（结论 + 这一轮的 tapkite 块）：从记录重新打开时喂回 setMessage，卡片照样出来
    var restorableReply: String { impl.restorableReply }
    /// 卡片上做过的事（键「第几轮/卡片 id」）/ 从记录重新打开时放回去（都记成看过）
    func cardStateRecords() -> [String: AICardStateRecord] { impl.cardStateRecords() }
    func restoreCardStates(_ records: [String: AICardStateRecord]) { impl.restoreCardStates(records) }
    /// 从记录重新打开：一轮一轮放回去 —— 每句用户的话开一轮（首问打开卡片时已放好），进下一轮之前先放回卡片上做过的事（带到下一轮的卡按当时的样子挑），
    /// 每段回答的原文喂回 setMessage（卡片「更新于」按那一轮的时间）；一轮里你点了按钮之后 Agent 又更新的卡照记录出更正卡。最后把做过的事全放回去、
    /// 记成看过。放的这段时间不排版，放完一次排好。AgentConversations.continueConversation 和演示都走这里
    func replay(_ turns: [AgentReplayTurn], states: [String: AICardStateRecord]) { impl.replay(turns, states: states) }
    /// 每次排完一遍：调用方把卡片状态记进对话记录
    var onFlushed: (() -> Void)? { get { impl.onFlushed } set { impl.onFlushed = newValue } }
    /// 当前轮思考 / 进度摘要（过程块的标题、展开后的步骤里用）
    func setThought(_ text: String) { impl.setThought(text) }
    /// 工具行（同 id 更新）。parent：子 Agent 里的调用 = 发起它的那次调用的 id（挂在那一步下面，不算主 Agent 的一步）。
    /// 返回这一行是不是主 Agent 的一步（子 Agent 里的、挂到了发起它的那一步下面的 = false）
    @discardableResult
    func upsertTool(id: String, title: String, kind: AgentToolKind, status: String, detail: String?, images: [AgentToolImage] = [], parent: String? = nil) -> Bool {
        impl.upsertTool(id: id, title: title, kind: kind, status: status, detail: detail, images: images, parent: parent)
    }
    /// 作废的工具调用（插话时还没写完、没执行）：拿掉那一行，不算一步
    func dropTool(id: String) { impl.dropTool(id: id) }
    /// 待办列表（completed ✓ / in_progress ● / pending ○）
    func setPlan(_ items: [(content: String, status: String)]) { impl.setPlan(items) }
    /// 运行中：输入胶囊右端是 ■，发出的话是插话
    func setRunning(_ on: Bool) { impl.setRunning(on) }
    /// 这一轮结束以后还在后台跑的东西（名字；空 = 没有）：回答下面一行、右上角的胶囊 / 圆点上都看得出「还没完」
    func setBackgroundTasks(_ names: [String]) { impl.setBackgroundTasks(names) }
    /// 这次结束的是一次卡片操作、而且升成了正式的一轮：返回那一轮的问题（「在卡片「…」上点了「…」」），取一次就清掉
    func takePromotedAction() -> String? { impl.takePromotedAction() }
    /// 刚因为点卡片按钮开了新的一轮：返回那一轮的问题（取一次就清掉），调用方记进对话记录
    func takeActionRoundQuestion() -> String? { impl.takeActionRoundQuestion() }
    var isRunning: Bool { impl.running }
    /// 还在等确认的权限请求一律拒绝（插话时：用户说了新的要求，就是「不要这样做，听我的」）
    func declinePermissions() { impl.declinePermissions() }
    func showError(_ message: String) { impl.showError(message) }
    /// 权限确认：卡片栏顶上一张确认卡（琥珀），按 options 顺序出按钮（allow_* 主按钮 / 普通、reject_* 只有字），
    /// 点了回调 optionId；卡片关闭时回调 nil
    /// outlivesRound：这张确认卡不跟着这一轮结束而取消。后端来的权限请求一轮结束时会话那边就作废了，卡要跟着收；
    /// TapKite 自己问的（建 / 改 / 删自动任务）等的是用户，和这一轮跑没跑完无关——Agent 等不及先把话说完了，卡还得留着让用户点
    @discardableResult
    func askPermission(title: String, detail: String?, options: [(id: String, name: String, kind: String)],
                       outlivesRound: Bool = false, trial: Bool = false, rows: [(key: String, value: String)] = [],
                       completion: @escaping (String?) -> Void) -> ((String) -> Void)? {
        impl.askPermission(title: title, detail: detail, options: options, outlivesRound: outlivesRound,
                           trial: trial, rows: rows, completion: completion)
    }
    var onStop: (() -> Void)? { get { impl.onStop } set { impl.onStop = newValue } }
    /// 输入胶囊发出的话（回车 / ↑；运行中也能发 = 插话）。卡片不会自己开新一轮，由调用方 appendUser / interject
    var onFollowUp: ((String) -> Void)? { get { impl.onFollowUp } set { impl.onFollowUp = newValue } }
    /// 点了卡片上交回 Agent 的按钮：参数是要发给 Agent 的隐藏消息（【卡片操作】…），不算用户的一句话、不开新一轮。
    /// 调用方：运行中 steer，否则 send 并 setRunning(true)
    var onCardAction: ((String) -> Void)? { get { impl.onCardAction } set { impl.onCardAction = newValue } }
    /// 这版画布 Agent 是不是已经用工具查过、通过了（是 → 收到时不再自检，直接出图）
    var canvasPreviewed: ((AICanvasSpec) -> Bool)? { get { impl.canvasPreviewed } set { impl.canvasPreviewed = newValue } }
    /// 发给 Agent 前要加在用户这句话前面的隐藏内容（用户看不见）：【卡片标注】这句里标注了哪几张卡（id；先调 takeNoteLines），
    /// includeLedger 时再带上【卡片状态】账本（接着问时带，插话不带）。在 appendUser 之前调用；取过就清掉
    func hiddenContext(includeLedger: Bool) -> String? { impl.hiddenContext(includeLedger: includeLedger) }
    /// 输入胶囊右端的麦克风（点一下）
    var onFollowUpVoice: (() -> Void)? { get { impl.onFollowUpVoice } set { impl.onFollowUpVoice = newValue } }
    /// 按住麦克风 / 按住输入胶囊：true = 开始按住，false = 松开
    var onFollowUpVoiceHold: ((Bool) -> Void)? { get { impl.onFollowUpVoiceHold } set { impl.onFollowUpVoiceHold = newValue } }
    /// 取消进行中的追问 / 重说语音（Esc、按住后滑开松手）：停止听写，结果不要送回来
    var onFollowUpVoiceCancel: (() -> Void)? { get { impl.onFollowUpVoiceCancel } set { impl.onFollowUpVoiceCancel = newValue } }
    /// 按住麦克风时滑出 / 滑回取消范围（用来换语音提示）
    var onFollowUpVoiceHoldOutside: ((Bool) -> Void)? { get { impl.onFollowUpVoiceHoldOutside } set { impl.onFollowUpVoiceHoldOutside = newValue } }
    /// 卡片关闭（关闭按钮 / ESC / 点别处 / 被新卡片替换）
    var onClose: (() -> Void)? { get { impl.onClose } set { impl.onClose = newValue } }
    /// 修改了第 index 句（从 0 数，首问是 0）后发出：调用方负责 rewind 并重新发给 Agent。设置后才有「修改 / 重说」
    var onEditMessage: ((Int, String) -> Void)? { get { impl.onEditMessage } set { impl.onEditMessage = newValue } }
    /// 正在修改某一句（这时语音追问的结果应交给 submitEdit）
    var isEditing: Bool { impl.editingIndex != nil }
    /// 修改中：用这段文字（语音结果）发出
    func submitEdit(_ text: String) { impl.submitEdit(text) }
    /// 第 index 句用户说的话
    func userText(at index: Int) -> String? { impl.userText(at: index) }
    /// 去掉第 index 句及之后的所有轮次，换成新的一句
    func rewind(to index: Int, with text: String) { impl.rewind(to: index, with: text) }
    /// 中间一列的位置（CG）
    var frame: CGRect { impl.columnFrameCG }
    /// 追问语音进行中：输入胶囊右端变成 ↑（再点一下结束）。重说时语音结束却没有 submitEdit，自动退出重说
    func setListening(_ on: Bool) { impl.setListening(on) }
    /// 实际生效的「模型 · 推理强度」（如「Sonnet 5.5 · medium」）：问题胶囊左边图标的提示里显示
    func setModelInfo(_ info: String) { impl.setModelInfo(info) }
    /// 钉住：点别处不收起
    func setPinned(_ on: Bool) { impl.setPinned(on) }
    /// 主会话（问题胶囊右边的锚；同时只有一个，关掉就解除）：不变淡、不归档，点别处只收到右上角，胶囊上一个小「主」
    var isMain: Bool { get { impl.isMain } set { impl.isMain = newValue } }
    /// 关掉以后在任务面板「最近」里点了重新打开（调用方用记录接着聊）
    var onReopen: (() -> Void)? { get { impl.reopenHandler } set { impl.reopenHandler = newValue } }

    // 接着问还是新开（阶段 4b）
    /// 对话记录的 id：关掉后「最近」里那一行认得是哪个对话（接着问关掉不久的对话时把它从「最近」里拿掉）
    var conversationKey: String? { get { impl.conversationKey } set { impl.conversationKey = newValue } }
    /// 星标（问题胶囊右端）：nil = 没有对话记录、不显示；点了星回调 onStar(要改成的样子)
    var starred: Bool? { get { impl.starred } set { impl.starred = newValue } }
    var onStar: ((Bool) -> Void)? { get { impl.onStar } set { impl.onStar = newValue } }
    /// 重启后放回的接上会话了（成没成都调）：看过没看过照上次的，从这时起照常找你
    func finishRestore(seen: Bool) { finishRestore(as: seen ? .seen : .unseen) }
    /// 按记录直接收在胶囊架上的接上会话了（成没成都调）：放回去之后是什么样子见 AgentShelfArrival
    func finishRestore(as arrival: AgentShelfArrival) { impl.shelf?.finishRestore(impl, as: arrival) }
    /// 从记录重新打开、照着放回每一轮时：卡片的「更新于」按那一轮当时的时间记（nil = 现在）
    var cardClock: Date? { get { impl.cardClock } set { impl.cardClock = newValue } }
    /// 从记录重新打开、一轮一轮放回去的这段时间：先不排版（几十轮的对话每放一轮就整个重排一遍，要卡好一会），放完设回 false 时一次排好
    var replaying: Bool { get { impl.replaying } set { impl.replaying = newValue } }
    /// 胶囊上写的主题（第一问）、这一轮的问题
    var topic: String { impl.topic }
    var lastQuestion: String { impl.current.question }
    /// 发起应用（问题胶囊左边的图标）
    var bundleID: String? { impl.bundleID }
    /// 用户最近一次碰它（点、滚、按键、按钮、说话、打字）
    var lastTouched: Date { impl.lastTouched }
    var isClosed: Bool { impl.isClosing }
    /// 有几轮（首问那轮也算）：接着问之前记下（接进来的就是第 roundCount 轮，从 0 数），「改成新对话」时 dropRounds(from:) 回到这里
    var roundCount: Int { impl.rounds.count }
    /// 去掉第 index 轮和之后的（不换上新的一句）：回到第 index - 1 轮做完时的样子（「改成新对话」）
    func dropRounds(from index: Int) { impl.dropRounds(from: index) }
    /// 这一轮是在别的窗口长按接进来的：过程块第一行「接着问 · 带上了 Numbers「Q4 预算」的内容」+「改成新对话」（appendUser 之后调）
    func markContinued(_ via: AgentRoundVia) { impl.markContinued(via) }
    /// 点了「改成新对话」：调用方停掉这一轮、回滚、在原处另开
    var onSplit: (() -> Void)? { get { impl.onSplit } set { impl.onSplit = newValue } }
    /// 接着问：收着 / 右上角展开着 / 归档的拿到手边（near 附近，像刚问完一样）；已经在手边的不挪
    func bringToHand(near p: CGPoint) {
        if let s = impl.shelf { s.bringToHand(impl, near: p) } else { impl.window.orderFrontRegardless() }
    }
    /// 停下这一轮（和 ■ 一样走 onStop；会话随后以 cancelled 结束这一轮）
    func requestStop() { impl.requestStop() }
    func close() { impl.close(animated: true) }

    // 插入到发起时的输入框（阶段 5b）
    /// 发起对话时手指下的输入框：有 → 草稿卡的主按钮是「插入到 <App>」，写作类要求的结论行也给「插入到 <App>」；nil → 主按钮是「复制」。
    /// 接着问时从别的输入框长按，换成那个（Agent 不用知道，按钮在显示前由 TapKite 改写）
    var insertTarget: AgentInsertTarget? { get { impl.insertTarget } set { impl.insertTarget = newValue } }
    /// 点了「插入到 <App>」（草稿卡、结论行、输入胶囊里说「插进去」）：把这段字插回去，completion（主线程）报结果。没设 = 只复制
    var onInsert: ((String, @escaping (AgentInsertOutcome) -> Void) -> Void)? { get { impl.onInsert } set { impl.onInsert = newValue } }
    /// 输入胶囊里说的这句是不是本地就办了（「插进去」「就这么回」= 按最近那张草稿卡的插入）：true = 办了，别发给 Agent。
    /// 打字发的外壳自己先查过；语音追问的结果调用方发之前先问一下
    func handleLocalCommand(_ text: String) -> Bool { impl.handleLocalCommand(text) }
}

/// 从记录重新打开时放回去的一句（AgentCard.replay）：用户的话（开一轮），或一段回答（原文，带 tapkite 块；date：那一轮当时的时间）
struct AgentReplayTurn {
    var user: Bool
    var text: String
    var date: Date? = nil
    /// 用户这一句是插话（上一段回答还在跑时说的）：不另开一轮，记成这一轮里的一句插话
    var interject = false
}

// MARK: - 参数

enum AgentShellMetrics {
    static let column: CGFloat = 360
    /// 窗口四周留的透明边（确认卡的琥珀光晕画在块外约 20pt；阴影是窗口服务器画的，不占这里）
    static let margin = NSEdgeInsets(top: 16, left: 24, bottom: 34, right: 24)
    static let gap: CGFloat = 8
    static let row: CGFloat = 44
    static let circle: CGFloat = 36
    static let capsule: CGFloat = 48
    static let maxHeightRatio: CGFloat = 0.76
    static let gapToPoint: CGFloat = 24
    static let screenMargin: CGFloat = 12
    static let railGap: CGFloat = 10
    /// 决策卡用完多久飞进「用过的」
    static let usedDelay: TimeInterval = 0.4
}

/// 一摞和交回 Agent 的几个时间（照稿里 UNDO_MS / UNDO_MAX、0.3 秒翻页、2 / 5 / 10 秒重试；测试里调短）
struct AgentShellTiming: Equatable {
    /// 一摞里拍了板，多久后交出去（这段时间里能撤销）；5 秒内又拍了别的就重新计时，但从第一件算最多等 undoMax
    var undo: TimeInterval = 5
    var undoMax: TimeInterval = 15
    /// 按下到翻到下一张
    var flip: TimeInterval = 0.3
    /// 交回 Agent 没回报 / 报了没成功：第 1、2、3 次自动重试前各等多久（空 = 不自动重试，第一次就标琥珀）
    var retries: [TimeInterval] = [2, 5, 10]
    /// 指针停在卡上算「在操作」：最近这么久里在它上面动过（停着不动的、触摸藏起来的指针不算）
    var hoverHold: TimeInterval = 2
    /// 没插成、复制了：「已复制，没找到能插入的地方」挂多久再换回「插入到 <App>」
    var insertNote: TimeInterval = 3
}

/// 一摞里拍过板的一件：「处理过 N 件」里的一行
final class AgentDeckRow {
    typealias Phase = AgentProcessedModel.Phase
    let id: String
    let key: String
    let action: AICardAction
    /// 补充的话（草稿换过语气）
    let extra: String?
    var phase: Phase = .pending
    /// 翻走了（按下 0.3 秒后）：这之前它还在一摞最上面，「处理过」里还没有这一行
    var shown = false
    /// 重试时那一行的小字（「网络超时 · 2 秒后自动重试」「自动重试第 1 次…」）
    var note: String?

    init(id: String, key: String, action: AICardAction, extra: String?) {
        self.id = id
        self.key = key
        self.action = action
        self.extra = extra
    }
}

/// 交回 Agent 的一件事（单张卡上点的，或一摞里并批交出去的）：等它按 id 回报；这一轮结束了还没回报、或者报了没成功，
/// 2 / 5 / 10 秒后各自动问一次「做了吗？」，3 次都不行才标琥珀找你。晚到的回报照样认
final class AgentHandoff {
    enum Phase: Equatable {
        /// 交出去了，等回报
        case waiting
        /// 没回报 / 没成功，等着自动重试（retryAt 到点再问）
        case retry
        /// 自动重试也用完了：琥珀，「重试」「改一下」
        case failed
    }
    let cardId: String
    let key: String
    let action: AICardAction
    /// 回报用的 id（AICardProtocol.statusTarget）
    let target: String
    /// 一摞里交出去的（「处理过」里那一行）；nil = 单张卡上点的
    let row: AgentDeckRow?
    /// Agent 报过「还在做」（progress）的时间：这一轮结束时不算没回报，接着等（最多等 inProgressMax）
    var progressAt: CFTimeInterval?
    var phase: Phase = .waiting
    /// 自动重试了几次
    var tries = 0
    var reason: String?
    var retryAt: CFTimeInterval = 0
    /// 交出去（或点「重试」）的时间：过程块标题写最近按的那件
    var started = CACurrentMediaTime()
    /// 没成功以后你点开看过了：收起来不再为它闪琥珀（再没成功一次重新算）
    var acknowledged = false

    init(cardId: String, key: String, action: AICardAction, row: AgentDeckRow?) {
        self.cardId = cardId
        self.key = key
        self.action = action
        self.target = AICardProtocol.statusTarget(cardId: cardId, key: key)
        self.row = row
    }
}

// MARK: - 插入到发起时的输入框（阶段 5b，审阅页 #insert）

/// 发起对话时手指下的输入框（长按落在可编辑的文本框上时有）：草稿卡的主按钮写「插入到 <app>」
struct AgentInsertTarget: Equatable {
    /// 输入框所在的应用（「Mail」）
    var app: String
    /// 输入框在屏幕上的位置（CG）：知道就让插入的文字往那儿飞
    var frame: CGRect?
}

/// 「插入到 <App>」的结果（AgentCard.onInsert 的回调；Coordinator 接到 VoiceTyping，测试里假装）
enum AgentInsertOutcome {
    /// 插进去了：app = 插到哪个应用；elsewhere = 原来的输入框不在了，插到了那个应用现在聚焦的输入框；
    /// undo = 撤销（恢复插入前的文本，做不到就对那个应用发 ⌘Z），回调成没成
    case inserted(app: String, elsewhere: Bool, undo: (@escaping (Bool) -> Void) -> Void)
    /// 没插成：外壳复制这段字，按钮上写「已复制，<why>」（nil = 没找到能插入的地方）
    case copied(String?)
}

/// 插回去在系统里怎么做（审阅页 #insert「其他说法」）：原来的输入框还在 → 插回去（激活原窗口、恢复光标由 insert 负责）；
/// 不在了（窗口关了、页面跳了）→ 插到那个应用现在聚焦的输入框；再没有 → 没找到（外壳复制、提示）。
/// 撤销：插之前读到了全文、之后又只多了插进去的那段 → 整段写回；否则对那个应用发 ⌘Z。
/// 这里只有先后和兜底（同步执行，调用方放在后台队列）；Coordinator 用 VoiceTyping 填这几个钩子，测试里换成假的
struct AgentInsertFlow<Field> {
    /// 这个输入框还在不在
    var alive: (Field) -> Bool
    /// 那个应用现在聚焦的输入框（原来的不在了时用；应用都不在了 = nil）
    var focused: (Field) -> Field?
    /// 插进去之前读一下全文（原生输入框；网页 / 终端 / 读不到 = nil，撤销就只能 ⌘Z）
    var read: (Field) -> String?
    /// 插进去：成没成、怎么插的（失败时 "failed:原因"，同 TextInserter）
    var insert: (String, Field) -> (ok: Bool, method: String)
    /// 写回插入前的全文
    var write: (String, Field) -> Bool
    /// 激活那个应用、发 ⌘Z
    var undoKey: (Field) -> Bool
    var appName: (Field) -> String

    enum Result {
        case inserted(field: Field, app: String, elsewhere: Bool, before: String?)
        case notFound
        case failed(String)
    }

    func run(_ text: String, origin: Field?) -> Result {
        guard let origin else { return .notFound }
        var field = origin, elsewhere = false
        if !alive(origin) {
            guard let f = focused(origin) else { return .notFound }
            field = f
            elsewhere = true
        }
        var before = read(field)
        var r = insert(text, field)
        // 插的时候才发现原来的不在了：再找一次那个应用现在聚焦的
        if !r.ok, !elsewhere, r.method.hasSuffix("target-gone"), let f = focused(origin) {
            field = f
            elsewhere = true
            before = read(f)
            r = insert(text, f)
        }
        if r.ok { return .inserted(field: field, app: appName(field), elsewhere: elsewhere, before: before) }
        return r.method.hasSuffix("target-gone") || r.method.hasSuffix("app-gone") ? .notFound : .failed(r.method)
    }

    /// 撤销：inserted 是插进去的那段（去掉首尾空白之后的）
    func undo(_ inserted: String, field: Field, before: String?) -> Bool {
        if let b = before, let cur = read(field) {
            if cur == b { return true }            // 已经没了（你自己删了 / 撤销了）
            if Self.canRestore(current: cur, before: b, inserted: inserted), write(b, field) { return true }
        }
        return undoKey(field)
    }

    /// 现在的全文是不是「插入前的 + 插进去的那段」：只多了那么长、插入点前后和原来一样（键入时换行会变成空格，所以只比长度和两头）。
    /// 之后又打了字 / 删了字就不整段写回（会把你后来改的弄丢），改发 ⌘Z
    static func canRestore(current: String, before: String, inserted: String) -> Bool {
        let c = Array(current.utf16), b = Array(before.utf16)
        let n = inserted.utf16.count
        guard n > 0, c.count == b.count + n else { return false }
        var p = 0
        while p < b.count && c[p] == b[p] { p += 1 }
        return Array(c[(p + n)...]) == Array(b[p...])
    }
}

/// 结论行整段插进去的那一下（写作类要求、没有草稿卡时）
final class AgentAnswerInsertState {
    var look: AgentAnswerInsert
    var undo: ((@escaping (Bool) -> Void) -> Void)?
    init(_ look: AgentAnswerInsert) { self.look = look }
}

// MARK: - 一轮

final class AgentShellRound {
    enum SegmentKind: Equatable {
        case question
        case interjection
        /// 卡片上点的交回 Agent；idle = 当时没在运行（Agent 只是回一句，不当结论）
        case cardAction(idle: Bool)
        /// 画布自检交回 Agent 改（【画布自检】）：回的是改好的画布，不当结论
        case canvasFix(idle: Bool)

        var isCanvasFix: Bool { if case .canvasFix = self { return true } else { return false } }
    }
    struct Segment {
        var kind: SegmentKind
        /// 卡片上点的交回 Agent 的这一段：点的是什么（「在卡片「挑一个时间」上点了「发邀请」」）。Agent 回了一整段时这一段升成正式的一轮，
        /// 这句就是那一轮的问题；自动重试问的「做了吗」没有
        var label: String?
        var prose = ""
        var cardIDs: [String] = []
        /// 最后一次工具调用开始时已经写出来的正文：算过程（「我查一下明天两地的天气。」），不进结论
        var cutText = ""
        /// 这一轮跑完了（之后工具后面还是没字，就整段当结论）
        var finished = false
        /// Agent 发来的原文（带 tapkite 块）：记进对话记录，从记录重新打开时卡片照样出来
        var raw = ""

        /// 工具调用之后写的（结论那部分）
        var after: String {
            guard !cutText.isEmpty else { return prose }
            if prose.hasPrefix(cutText) { return String(prose.dropFirst(cutText.count)) }
            // 正文前面变了一点（收尾时末尾半个围栏露出来之类）：按相同的前缀切
            var i = prose.startIndex, j = cutText.startIndex
            while i < prose.endIndex, j < cutText.endIndex, prose[i] == cutText[j] {
                i = prose.index(after: i)
                j = cutText.index(after: j)
            }
            return String(prose[i...])
        }
    }
    final class Interjection {
        let text: String
        /// Agent 接到这句以后说的第一段话（整段，到它接着去动手为止；边写边更新）
        var reply: String?
        /// 那段话说完了（Agent 接着去调工具了）：不再跟着后面写的字变
        var replyDone = false
        let cut: Bool
        /// 长按说的、被接进这个正在跑的对话的：可以「改成新对话」
        var splittable = false
        init(text: String, cut: Bool) { self.text = text; self.cut = cut }
    }
    struct ToolInfo {
        var title: String
        var kind: AgentToolKind
        var status: String
    }

    var question: String
    let started = Date()
    var ended: Date?
    /// 运行中收到过 Agent 的东西（回放的旧轮次没有，不显示用时）
    var live = false
    /// 这一轮是在别的窗口长按接进来的（过程块第一行「接着问 · 带上了 …」+「改成新对话」）
    var via: AgentRoundVia?
    // 过程
    var thought: AgentThoughtView?
    var plan: AgentPlanView?
    var steps: [AgentItemView] = []
    var toolOrder: [String] = []
    var toolInfo: [String: ToolInfo] = [:]
    /// 子 Agent 里的每一步：按发起它的那一步（主 Agent 的一步）的 id 挂着，按先后（不在 steps / toolOrder 里，不算主 Agent 的步数）
    var subSteps: [String: [AgentToolRow]] = [:]
    /// 子 Agent 里的一步挂在哪一步下面（子 Agent 里又开的子 Agent 也挂在最外面那一步下面）
    var subParent: [String: String] = [:]
    var errors: [String] = []
    var stopped = false
    var cardPlan: [(id: String, title: String)] = []
    /// 过程块点开 / 收起：nil = 没点过，照默认（在跑问题 / 插话时开着，Agent 过程中说的话看得见；跑完收起），见 AgentCardShell.processShown
    var processOpen: Bool?
    // 结论（每段的正文）
    var segments: [Segment]
    var interjections: [Interjection] = []
    var interjectionsOpen = false
    // 卡片
    var order: [String] = []
    var cards: [String: AICard] = [:]
    var states: [String: AICardState] = [:]
    var permIDs: [String] = []
    var openUsed: String?
    /// 上一轮带过来的卡（和上一轮是同一个 AICardState 对象）：没拍的决策卡在前、结果卡在后（你打字开的一轮最多 8 张），再是你拿回来的；
    /// 卡片和状态也放在 cards / states 里，按钮、回报、账本照常按 id 找
    var carried: [String] = []
    /// 拍过板的卡又被更新：旧的过时，换成更正卡（id-fix）；之后 Agent 再报旧 id，就是在说那张更正卡
    var alias: [String: String] = [:]
    /// 卡片栏：手动选过的排法（nil = 没选过：结果卡到设置里的张数就自动摞起）、摞起时最上面那张（换轮时跟着带过来的卡一起过来，见 carry）
    var railMode: AgentRailModel.Mode?
    var pileTop: String?
    /// 卡片夹：这一轮你点过的那一栏（nil = 没点过：有结果停在「现状」，还没有停在「计划」）
    var folderTab: AgentFolderTab?
    /// 「往前 N 轮」里这一轮那一项（做好的留着，内容没变不重做）
    var historyCache: (key: String, item: AgentHistoryItem)?
    /// 交回 Agent 的事做完后写的字（过程块标题；在做时的「发送中…」按还在办的那件现算）
    var actionDone: String?
    var actionReply: String?
    // 一摞（要你拍板的 ≥ 2 张时叠起来，这一轮不在边做边报时才叠；叠过以后这一轮一直按一摞办，只剩 1 张时照常展开）
    var deckOn = false
    /// 一摞里的卡（最上面那张在前；确认类排前面，再按到的先后；「稍后」放到最后，撤销回到最上面）
    var deckQueue: [String] = []
    /// 拍过板的（「处理过 N 件」，按翻走的先后）
    var deckRows: [AgentDeckRow] = []
    /// 摊开了（全部整张排出来）
    var deckSpread = false
    /// 「处理过」里点开看原卡的那一行
    var openRow: String?
    /// 上一轮带过来、还没办完的「处理过」那几行的卡（只在「处理过」里，不当卡片排）
    var rowCarried: [String] = []
    /// 写作类要求、没有草稿卡时，结论行「插入到 <App>」插成什么样了（nil = 还没按）
    var answerInsert: AgentAnswerInsertState?

    init(question: String) {
        self.question = question
        segments = [Segment(kind: .question)]
    }

    var tools: [AgentToolRow] { steps.compactMap { $0 as? AgentToolRow } }

    /// 结论：最近一段工具调用之后写的正文（之前写的是过程，放进过程块）；这一段跑完了工具后面还是没字，就整段当结论。
    /// 没在运行时点的按钮，Agent 回的那句不算结论
    var conclusion: String {
        // 画布自检交回去改时回的那几句（「改好了」）不顶掉原来的结论；之前一句结论都没有时才用
        for skipFix in [true, false] {
            for s in segments.reversed() where s.kind != .canvasFix(idle: true) && !(skipFix && s.kind.isCanvasFix) {
                // 卡片上点的按钮：Agent 只回一句的（「发出去了」）放在过程块里，不顶掉结论；回了一整段的（办完的结果、接下来怎么办）
                // 就是新的结论 —— 原来那段说的是拍板之前的事（「有两条路…」），再留着就和卡片对不上了
                if s.kind == .cardAction(idle: true), !Self.substantial(s.prose) { continue }
                let a = s.after
                if !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return a }
                if s.finished && !s.prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s.prose }
            }
        }
        return ""
    }

    /// 不只是一句话的回答（超过 80 个字，或者分了段）
    static func substantial(_ prose: String) -> Bool {
        let t = prose.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > 80 || t.contains("\n")
    }

    /// 这一段的过程那部分（最后一次工具调用之前写的）
    var progress: String { segments.last?.cutText ?? "" }

    var hasBusyCards: Bool { states.values.contains { !$0.busy.isEmpty } }

    /// 这一轮的卡 + 带过来的卡（卡片栏的顺序；不含权限确认卡）
    var allIDs: [String] { order + carried }

    /// 卡片和状态（账本用；含带过来的、「处理过」里带过来的，不含权限确认卡）
    var cardStates: [(AICard, AICardState)] { (allIDs + rowCarried).compactMap { id in cards[id].flatMap { c in states[id].map { (c, $0) } } } }

    /// Agent 说的 id 现在指哪张（拍过板后更正了的，指更正卡）
    func resolve(_ id: String) -> String {
        var cur = id, n = 0
        while let next = alias[cur], next != cur, n < 8 { cur = next; n += 1 }
        return cur
    }
}

// MARK: - 外壳

final class AgentCardShell: NSObject, AnswerPanelCard, AnswerWindowOwner {
    typealias M = AgentShellMetrics
    enum Placement {
        case below(CGPoint)     // 中间一列顶边在触点下方 24pt
        case above(CGPoint)     // 底边在触点上方 24pt
        case free(CGPoint)      // 被拖动过：块区左上角固定（CG）
        case docked(CGRect)     // 右上角展开：贴着这块屏幕可见区（CG）的右上角
    }

    // AnswerPanelCard
    var onClosed: ((AnswerPanelCard) -> Void)?
    var onStateChanged: ((AnswerPanelCard) -> Void)?
    private(set) var isClosing = false
    private(set) var shownAt: CFTimeInterval = 0
    private(set) var isPinned = false
    var isDismissable: Bool { !isPinned && !isActive && !isClosing }
    /// 运行中、等你确认、卡片上点的还在办、一摞里还有待发的 / 交回 Agent 的还没结果：点别处不收起
    var isActive: Bool {
        running || !pending.isEmpty || current.hasBusyCards || batch != nil || handoffs.values.contains { $0.phase != .failed }
    }

    // 对外回调
    var onStop: (() -> Void)?
    var onFollowUp: ((String) -> Void)? { didSet { refreshCapsule() } }
    var sessionReady: (() -> Bool)?
    var pendingReplacement = false { didSet { refreshCapsule() } }
    private var canSubmit: Bool { !isClosing && onFollowUp != nil && sessionReady?() != false }
    var onFollowUpVoice: (() -> Void)?
    var onFollowUpVoiceHold: ((Bool) -> Void)?
    var onFollowUpVoiceCancel: (() -> Void)?
    /// 每次排完一遍（卡片上做了什么、Agent 来了新东西）：调用方据此把卡片状态记进对话记录（自己去抖、比较）
    var onFlushed: (() -> Void)?
    var onFollowUpVoiceHoldOutside: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onEditMessage: ((Int, String) -> Void)? { didSet { scheduleFlush() } }
    var onCardAction: ((String) -> Void)?
    /// 这版画布 Agent 是不是已经用工具（tapkite_canvas_preview）查过、通过了：是 → 收到时不再自检
    var canvasPreviewed: ((AICanvasSpec) -> Bool)?
    /// 点了过程块第一行的「改成新对话」
    var onSplit: (() -> Void)?
    /// 发起时手指下的输入框（阶段 5b）：变了草稿卡上的插入 / 复制按钮重算
    var insertTarget: AgentInsertTarget? { didSet { if insertTarget != oldValue { insertTargetChanged() } } }
    /// 点了「插入到 <App>」：把字插回去（Coordinator 接到 VoiceTyping）
    var onInsert: ((String, @escaping (AgentInsertOutcome) -> Void) -> Void)?
    /// 插进去了的卡怎么撤销（卡片 id → 恢复插入前的文本 / ⌘Z）
    private var insertUndos: [String: (@escaping (Bool) -> Void) -> Void] = [:]

    // 窗口和块
    let window = AnswerWindow(clear: true)
    let rail = AgentRail()
    private let root = AgentShellFlipped()
    /// 中间几块的滚动区（测试里也滚它）
    let midScroll = NSScrollView()
    private let midDoc = AgentShellFlipped()
    let pill: AgentQuestionPill
    /// 锚 / 钉 / 收 / 关：问题胶囊右边四个独立圆钮（锚 = 主会话；收 = 收到右上角，没有胶囊架时不出现）
    let mainBlock = AgentCircleButton(symbol: "circle", label: "设为主会话")
    let pinBlock = AgentCircleButton(symbol: "pin", onSymbol: "pin.fill", label: "钉住")
    let minBlock = AgentCircleButton(symbol: "minus", label: "收到右上角")
    let closeBlock = AgentCircleButton(symbol: "xmark", label: "关闭")
    let detail = AgentQuestionDetailBlock()
    let history = AgentHistoryBlock()
    let process = AgentProcessBlock()
    /// 展开着的过程 / 往前 N 轮滚过了标题那行：中间那段顶上钉的「收起」
    let stickyBar = AgentStickyCollapseBar()
    enum StickyKind { case process, history }
    /// 那条「收起」现在管的是哪一块（nil = 没露出来）
    private(set) var stickyKind: StickyKind?
    let conclusion = AgentConclusionBlock()
    let capsule = AgentInputCapsule()

    // 状态
    private(set) var rounds: [AgentShellRound] = [AgentShellRound(question: "")]
    var current: AgentShellRound { rounds[rounds.count - 1] }
    private let stream = AICardStream()
    private let ledger = AICardLedger()
    private var lastMessage: String?
    private(set) var running = false
    private var stopping = false
    private var listening = false
    private(set) var editingIndex: Int?
    private var revoicing = false
    private var holdRevoice = false
    /// 改之前那句时，输入框里原来写着的（连句子里的小标签）：改完放回来
    private var draftBeforeEdit = NSAttributedString()
    private var detailOpen = false
    private var historyOpen = false
    private var historyExpanded: Int?
    private var historyKey = ""
    /// 卡片下面的标注（还没发出去的，按写的先后；一张卡一条）
    private(set) var notes: [(id: String, title: String, text: String)] = []
    /// 正开着标注输入框的那张卡；开始改之前记下的字（Esc 回到它；新开的是 nil，Esc 就去掉）
    private(set) var noteEditing: String?
    private var noteBefore: String?
    /// 刚发出去那句里标注了哪几张（takeNoteLines 记下，hiddenContext 写进隐藏前缀后清掉）
    private var sentNotes: [(id: String, title: String)] = []
    /// 写了字的标注
    private var filledNotes: [(id: String, title: String, text: String)] {
        notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// round：确认卡现在在哪一轮（新开一轮时跟过去，carryConfirms）；origin：它是哪一轮问的（改掉 / 拆走那一轮时才作废）
    private var pending: [String: (round: AgentShellRound, origin: AgentShellRound, completion: (String?) -> Void, reject: String?, keep: Bool, trial: Bool)] = [:]
    private var permCount = 0
    private var modelInfo = ""
    private var placement: Placement = .below(.zero)
    private var anchor: CGPoint = .zero
    private var columnLeft: CGFloat?
    private var userMoved = false
    private var railSide: AgentRail.Side?
    /// 两列之前中间一列在哪（收回一列时回去，除非这期间拖过）
    private var spreadL0: CGFloat?
    private var spreadDragged = false
    private var drag: (start: NSPoint, origin: NSPoint)?
    /// 中间一列多宽（拖左右边框改；新开的卡用上次拖到的宽度）
    private(set) var columnWidth = AgentCardShell.preferredColumnWidth
    /// 中间一列最高多高（拖底边改；nil = 默认，屏幕可见高度的 76%；新开的卡用上次拖到的）
    private(set) var heightCap: CGFloat? = AgentCardShell.preferredColumnHeight
    /// 正在拖边框改宽度 / 拖底边改高度：哪边、起点（CG）、开始时的宽度 / 高度和左右边
    private var resize: (edge: ResizeEdge, startX: CGFloat, startY: CGFloat, width: CGFloat, height: CGFloat, left: CGFloat, right: CGFloat)?
    private let leftEdge = AgentResizeEdge(), rightEdge = AgentResizeEdge(), bottomEdge = AgentResizeEdge(horizontal: true)
    private var dragLast: NSPoint?
    private var flushScheduled = false
    private var flushAnimated = false
    private var layoutGen = 0
    private var closeNotified = false
    private var finalized = false
    private var swapQuestion = false
    private var midBlocks: [AIGlassBlock] = []
    private var lastRail: (x: CGFloat, top: CGFloat, height: CGFloat)?
    private var heldButton: AnswerIconButton?
    private var colFrame: CGRect = .zero
    private var conclusionKey = ""
    private var animUntil: CFTimeInterval = 0
    private var nextRowShown = false
    /// 上次排的时候输入胶囊多高（字多了折行长高；变了就重排）
    private var capsuleHeight = M.capsule
    private var scrollObserver: NSObjectProtocol?
    // 边做边报
    /// 底边那条「新到 N 条」/「更新了 N 张」里的几张（先来的在前；点一下带你去看第一张）
    private(set) var notices: [(id: String, line: String, update: Bool)] = []
    /// 下次排完位置要滚到的卡（新到的一阵里第一张、点了底边那条 / 进度里那件）
    private var pendingReveal: String?
    /// 换了内容、等它露出来再亮一下的卡
    private var flashPending: Set<String> = []
    /// 亮过的卡、滚过去给你看的卡（按先后，测试用）
    private(set) var flashLog: [String] = []
    private(set) var revealLog: [String] = []
    /// 指针什么时候离开的这张（离开 1 秒内还算在操作）
    private var hoverLeft: [String: CFTimeInterval] = [:]
    /// 新到的一阵（每张离上一张不到 1.5 秒）：只滚一次、摞起时只换一次最上面
    private var lastArrival: CFTimeInterval = -10
    private var burstRevealed = false
    private var burstTopSet = false
    /// 有「有更新 · 换上」挂着时每 0.25 秒看一眼：你不操作了就换上
    private var liveTimer: Timer?
    /// 指针最近一次在某张卡上动（进、出、挪）的时间：停着不动超过 timing.hoverHold 就不算在操作
    private var hoverMoved: [String: CFTimeInterval] = [:]
    // 一摞 / 交回 Agent
    /// 一摞和交回 Agent 的几个时间（测试里调短）
    var timing = AgentShellTiming()
    /// 要你拍板的 ≥ 2 张时叠成一摞（关掉 = 照旧一张张摊开、点了马上交出去）
    var deckEnabled = true
    /// 卡片夹：卡片栏就是「清单 + 点开的那张卡」两块（见 AgentFolder.swift）。要你拍板的不叠成一摞（一张张排在「现状」最上面，
    /// 点开在旁边那块里拍），卡片不滚、不摞、不分两列。
    /// 以前那种排法（卡片一张张摊在一列里、多了摞起来、要拍板的叠成一摞）应用里已经走不到：usesFolder 只有离屏测试会关掉，
    /// 用来照看那部分还没删的代码（railModel、摞、一摞要拍板的）——等「拍板挪到对话下面」做完一起删
    static var usesFolder = true
    let folderMode = AgentCardShell.usesFolder
    /// 阅读区里正读的那张（nil = 没点开）
    private(set) var folderReading: String?
    /// 你关掉过阅读区的那几张：不再自己点开（权限确认、等你拍板的会自己点开一次）
    private var folderDismissed: Set<String> = []
    /// 阅读区里那张是在等你拍板时读着的：拍完、办好了就让给下一张等你的，没有就收起（和以前「用完飞进用过的」一样不留在眼前）；
    /// 从「已完成」里点开看的不算
    private var folderWasWaiting = false
    /// 指针被触摸藏起来了（随航点完，指针停在卡上不该算在操作）；启动时由 AppWiring 接上
    static var pointerHiddenByTouch: () -> Bool = { false }
    /// 交回 Agent、还没有结果的（按回报 id）：等回报 / 等着自动重试 / 重试用完了（晚到的回报照样认）
    private(set) var handoffs: [String: AgentHandoff] = [:]
    /// 一摞里待发的一批：5 秒撤销期，再拍一件计时重来（从第一件算最多 15 秒）
    private var batch: (rows: [AgentDeckRow], first: CFTimeInterval, due: CFTimeInterval, window: TimeInterval)?
    private var batchGen = 0
    private var retryTimer: Timer?
    /// 交回 Agent 的隐藏消息（按先后，测试用；含【画布自检】）
    private(set) var sentLog: [String] = []
    // 视图卡的画布
    /// 显示过的画布又报了新版：先在离屏查着的那一版（卡片 id → 新版）；查过了才按边做边报的规矩换上
    private var canvasPrechecks: [String: AICard] = [:]
    /// 新版画布没过自检、交回改了几轮（换上了 / 放弃了清掉）
    private var canvasUpdateRounds: [String: Int] = [:]
    /// ⤢ 放大看画布（用到时才建）
    private(set) var enlarge: AgentCanvasEnlarge?
    /// 放大的刚被「点外面」收起（同一下点在 ⤢ 上时别又打开）
    private var enlargeClosed: (id: String, at: CFTimeInterval)?
    /// 最近一次在某张卡的画布里按下 / 拖 / 松开 / 按键的时间（在操作）
    private var canvasInteracted: [String: CFTimeInterval] = [:]
    // 1 分钟规则 / 右上角（阶段 4a；AgentShelf 改这些、按这些办）
    weak var shelf: AgentShelf?
    /// 在哪：手边 / 右上角收着 / 右上角展开 / 归档
    var dock: AgentDock = .float
    /// 精简卡（收着时做完了 / 要你确认自己展开的）：内容和完整卡一样（回答、卡片、输入胶囊都在），只是不抢键盘、点别处不收；碰一下变完整卡
    var compact = false {
        didSet {
            // 精简卡不抢焦点：先把两个窗口设成不接键盘，再排（排的时候窗口重新显示，AppKit 可能顺手设成 key）
            window.refusesKey = compact
            rail.window.refusesKey = compact
            if compact != oldValue && !isClosing { flush(animated: window.isVisible) }
        }
    }
    /// 主会话（4b，锚）：不变淡、不归档，点别处只收到右上角；之后在任何窗口长按都接着它问。同时只有一个（AgentShelf.setMain），关掉就解除
    /// 解除时「多久没碰」从这一刻重新算：锁着的时候不变淡、不归档，但时间照走，不重算的话锁过很久的一解除（比如锚换给了另一个）下一拍就归档了
    var isMain = false {
        didSet {
            guard isMain != oldValue else { return }
            if !isMain { touchedAt = AgentShelf.now() }
            refreshMainButton()
            shelf?.refreshItems()
        }
    }
    /// 对话记录的 id（「最近」里认得是哪个对话）
    var conversationKey: String?
    /// 问题胶囊右端的星标：nil = 没有对话记录（不显示）。调用方按记录设，点了星回调 onStar（要改成的样子），记录改好后再设回来
    var starred: Bool? { get { pill.starred } set { pill.starred = newValue } }
    var onStar: ((Bool) -> Void)?
    var cardClock: Date?
    var replaying = false { didSet { if oldValue && !replaying { flush(animated: false) } } }
    /// 从记录重新打开、一轮一轮放回的这段时间（replay）：同一个 id 又报了一版、眼前还没拍过板时，问记录当时出没出更正卡（AICardReplay.recordedFix）
    private var replayFix: ((String, AICardState, AgentShellRound) -> String?)?
    /// 用户最近一次碰它（接着问的候选按它和 Agent 的动静算「最近活动」）
    private(set) var lastTouched = Date()
    /// 看过了：做完了 / 要你确认之后点了它、滑了它才算（收着时做完、精简卡自己展开都不算）
    var seen = true
    /// 1 分钟规则从这时算起（碰一下、展开、收起都重新算）
    var idleSince = AgentShelf.now()
    /// 「多久没碰」从这时算起（变淡 / 归档；在跑的一直算新；取消主会话 / 取消钉住时也重新算）
    var touchedAt = AgentShelf.now()
    /// 收着很久没碰：变淡 + 虚线框
    var stale = false
    /// 变成琥珀的时间（胶囊架里琥珀的先到先排）
    var attnAt: CFTimeInterval = 0
    /// 上一次看时是不是「要找你」（变成要找你的那一下才展开 / 闪）
    var attnFlag = false
    /// 重启后正在放回（回放记录、接回会话）：这期间不找你，放好了照上次的样子（AgentShelf.finishRestore）
    var restoring = false
    /// 这一轮最近一次出新的回答（开始跑也算；AgentShelf.now）和最近一次报工具调用：
    /// 在用工具、之后一直没出新的回答 = 在干活（长任务），手边的过几秒就收到右上角；只在想 / 在答的是快速回复，留在手边
    private(set) var replyAt = AgentShelf.now()
    private(set) var toolAt: CFTimeInterval = 0
    /// 在干活、没在回答：这一轮在跑、上次出回答之后又用了工具、也没在等你确认权限（等你的时候你正被问着，不收走）
    var executingQuietly: Bool { running && pending.isEmpty && toolAt >= replyAt }
    let born = AgentShelf.now()
    let bundleID: String?
    /// 发起时手指下的窗口（点圆点时它亮一下边框）
    var originWindow: CGWindowID?
    /// 收在哪块屏幕的胶囊架上
    var shelfDisplay: CGDirectDisplayID?
    /// 正在飞 / 收拢（不计时、不重复触发）
    var animBusy = false
    /// 任务面板「最近」里点了重新打开
    var reopenHandler: (() -> Void)?
    /// 「下一个等你的」（只在右上角展开的完整卡上）
    var nextWaiting: AgentNextWaiting? { didSet { if nextWaiting != oldValue && !isClosing { scheduleFlush(animated: true) } } }
    let nextRow = AgentNextWaitingBlock()
    /// 快到 1 分钟：问题胶囊底边的琥珀倒计时细线还剩多少（0–1；nil = 不显示）
    var countdown: CGFloat? { didSet { if countdown != oldValue { pill.countdown = countdown } } }

    deinit {
        if let o = scrollObserver { NotificationCenter.default.removeObserver(o) }
        if let o = linkObserver { NotificationCenter.default.removeObserver(o) }
        liveTimer?.invalidate()
        retryTimer?.invalidate()
    }

    /// 同一份对话记录在别处点了 tapkite:// 按钮的通知（见 AICardLinkEvent）
    private var linkObserver: NSObjectProtocol?

    init(appBundleID: String?) {
        pill = AgentQuestionPill(icon: appBundleID.flatMap { AgentShellStyle.appIcon($0) })
        bundleID = appBundleID
        super.init()
        window.owner = self
        rail.window.owner = self
        // 块之间的缝、四周留给阴影和光晕的透明边点不中，指针长按照常认成下面那个窗口（见 AnswerWindow.contentHit）
        window.contentHit = { [weak self] p in self?.hits(p) ?? false }
        rail.window.contentHit = { [weak self] p in self?.hits(p) ?? false }
        linkObserver = AICardLinks.observe(conversation: { [weak self] in self?.conversationKey }, origin: self) { [weak self] e in
            self?.linkChangedElsewhere(e)
        }
        root.wantsLayer = true
        window.contentView = root

        midScroll.drawsBackground = false
        midScroll.contentView.drawsBackground = false
        midScroll.borderType = .noBorder
        midScroll.hasVerticalScroller = false
        midScroll.hasHorizontalScroller = false
        midScroll.horizontalScrollElasticity = .none
        midScroll.verticalScrollElasticity = .automatic
        midScroll.documentView = midDoc
        midScroll.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: midScroll.contentView, queue: .main) { [weak self] _ in
            guard let self else { return }
            AgentRail.applyFades(self.midBlocks, in: self.midScroll, padTop: M.gap, padBottom: M.gap)
            self.updateStickyBar()
            self.window.refreshShadow()
        }
        root.addSubview(midScroll)
        // 盖在滚动区上面（顶上那条「收起」）
        stickyBar.isHidden = true
        stickyBar.onTap = { [weak self] in self?.collapseSticky() }
        root.addSubview(stickyBar)
        root.addSubview(nextRow)
        nextRow.isHidden = true
        nextRow.onTap = { [weak self] in
            guard let self else { return }
            self.shelf?.nextTapped(self)
        }
        root.addSubview(capsule)
        root.addSubview(pill)
        root.addSubview(mainBlock)
        root.addSubview(pinBlock)
        root.addSubview(minBlock)
        root.addSubview(closeBlock)
        // 左右边框：拖动改宽度（盖在各块上面，只占边上窄窄一条）
        for (v, e) in [(leftEdge, ResizeEdge.left), (rightEdge, ResizeEdge.right)] {
            v.scrollTarget = midScroll
            v.onBegan = { [weak self] p in self?.beginResize(e, at: p) }
            v.onMoved = { [weak self] p in self?.moveResize(to: p) }
            v.onEnded = { [weak self] in self?.endResize() }
            v.onReset = { [weak self] in self?.resetColumnWidth(keeping: e == .left ? .right : .left) }
            root.addSubview(v)
        }
        // 底边（输入胶囊的下沿）：拖动改高度上限
        bottomEdge.onBegan = { [weak self] p in self?.beginResize(.bottom, at: p) }
        bottomEdge.onMoved = { [weak self] p in self?.moveResize(to: p) }
        bottomEdge.onEnded = { [weak self] in self?.endResize() }
        bottomEdge.onReset = { [weak self] in self?.resetColumnHeight() }
        bottomEdge.scrollTarget = midScroll
        root.addSubview(bottomEdge)
        // 三指滑动有手指落在卡片上时，并入全屏层那组触摸一起识别（见 TouchHub）
        root.addGestureRecognizer(FloatingTouchReporter(target: nil, action: nil))

        // 问题胶囊：点一下看全文；拖动挪卡片（鼠标 / 直接触摸；全屏层转来的拖动见 touchDragBegan）
        let pan = NSPanGestureRecognizer(target: self, action: #selector(pillPan(_:)))
        pan.allowedTouchTypes = [.direct]   // 含 .indirect 会抛异常
        pill.addGestureRecognizer(pan)
        let click = NSClickGestureRecognizer(target: self, action: #selector(pillClick(_:)))
        click.allowedTouchTypes = [.direct]
        pill.addGestureRecognizer(click)
        pan.delegate = pill.gestureGate
        click.delegate = pill.gestureGate
        pill.onTap = { [weak self] in self?.touched(); self?.toggleDetail() }
        pill.onStar = { [weak self] on in
            guard let self else { return }
            self.touched()
            self.onStar?(on)
        }

        // 锚：没有对应的 SF Symbol，照稿里的图自己画；锁定时白底黑字（和钉住的浅灰底分开）
        mainBlock.button.templateImage = AgentShellStyle.anchorImage()
        mainBlock.button.onFill = .white
        mainBlock.button.onColor = AgentShellStyle.ink
        refreshMainButton()
        mainBlock.button.onTap = { [weak self] in
            guard let self else { return }
            self.touched()
            self.toggleMain()
        }
        pinBlock.button.onTap = { [weak self] in
            guard let self else { return }
            self.touched()
            self.setPinned(!self.isPinned)
        }
        minBlock.button.toolTip = "收到右上角（任务照跑）"
        minBlock.button.onTap = { [weak self] in self?.userShelve() }
        closeBlock.button.toolTip = "关闭"
        closeBlock.button.onTap = { [weak self] in self?.closeTapped() }
        // 两个窗口收到点击 / 滚动 / 按键 = 碰了一下（1 分钟规则从头算）
        window.onInteraction = { [weak self] _ in self?.touched() }
        rail.window.onInteraction = { [weak self] _ in self?.touched() }

        detail.onClose = { [weak self] in self?.toggleDetail() }
        // 问题全文上的「修改」「重说」：改的是这一轮（最后一轮）
        detail.editButton.onTap = { [weak self] in
            guard let self else { return }
            self.beginEdit(self.rounds.count - 1, voice: false)
        }
        detail.revoiceButton.onTap = { [weak self] in
            guard let self else { return }
            self.revoiceTap(self.rounds.count - 1)
        }
        detail.revoiceButton.onHold = { [weak self] down in
            guard let self else { return }
            self.revoiceHold(self.rounds.count - 1, down: down)
        }
        detail.revoiceButton.onHoldCancel = { [weak self] in self?.cancelEdit() }
        detail.revoiceButton.onHoldOutside = { [weak self] out in self?.onFollowUpVoiceHoldOutside?(out) }

        history.onToggle = { [weak self] in
            guard let self else { return }
            self.historyOpen.toggle()
            self.historyExpanded = nil
            self.flush(animated: true)
        }
        history.onSelect = { [weak self] i in
            guard let self else { return }
            self.historyExpanded = self.historyExpanded == i ? nil : i
            self.flush(animated: true)
        }
        history.onEdit = { [weak self] i in self?.beginEdit(i, voice: false) }
        history.onRevoice = { [weak self] i in self?.revoiceTap(i) }
        history.onRevoiceHold = { [weak self] i, down in self?.revoiceHold(i, down: down) }
        history.onRevoiceHoldCancel = { [weak self] _ in self?.cancelEdit() }
        history.onRevoiceHoldOutside = { [weak self] out in self?.onFollowUpVoiceHoldOutside?(out) }
        history.onCopy = { [weak self] i in
            guard let self, self.rounds.indices.contains(i) else { return }
            Self.copy(self.rounds[i].conclusion)
        }

        process.onToggle = { [weak self] in
            guard let self else { return }
            self.current.processOpen = !self.processShown(self.current)
            self.flush(animated: true)
        }
        // 过程块里自己开合了一截（一段的每一步、一段长的话、插话的回复）：重排，高度带着玻璃一起动
        process.onLayoutChange = { [weak self] in
            guard let self else { return }
            self.touched()
            self.flush(animated: true)
        }
        process.onToggleInterjections = { [weak self] in
            guard let self else { return }
            self.current.interjectionsOpen.toggle()
            self.flush(animated: true)
        }
        process.onChip = { [weak self] i in self?.planChipTapped(i) }
        process.onEarlierSteps = { [weak self] dy in
            guard let self else { return }
            self.touched()
            self.flush(animated: false)
            // 多放进来的那一批排在上面：滚动位置跟着往下挪，眼前那几步留在原处
            let clip = self.midScroll.contentView
            let maxY = max(0, self.midDoc.frame.height - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: min(maxY, clip.bounds.minY + dy)))
            self.midScroll.reflectScrolledClipView(clip)
        }
        // 刚点开很长的一段：只放了最后一批，带你看到最新的那一步（它在眼前的下面时才滚；往上滑是「前面还有 N 步」）
        process.onShowLatest = { [weak self] row in
            guard let self, row.window != nil else { return }
            let clip = self.midScroll.contentView
            let bottom = self.midDoc.convert(row.bounds, from: row).maxY + 12
            let maxY = max(0, self.midDoc.frame.height - clip.bounds.height)
            guard bottom > clip.bounds.maxY else { return }
            clip.scroll(to: NSPoint(x: 0, y: min(maxY, bottom - clip.bounds.height)))
            self.midScroll.reflectScrolledClipView(clip)
        }
        process.onSplitInterjection = { [weak self] in self?.touched(); self?.onSplitInterjection?() }
        process.onSplit = { [weak self] in
            guard let self else { return }
            self.touched()
            self.onSplit?()
        }
        conclusion.copyButton.onPress = { [weak self] in
            guard let self else { return }
            Self.copy(self.current.conclusion)
            self.conclusion.copyButton.flash("已复制")
        }
        conclusion.insertButton.onPress = { [weak self] in self?.touched(); self?.insertAnswer() }
        conclusion.undoButton.onPress = { [weak self] in self?.touched(); self?.undoAnswerInsert() }

        capsule.onSubmit = { [weak self] text in self?.touched(); self?.submitFromCapsule(text) }
        capsule.onMorphTap = { [weak self] mode in
            guard let self else { return }
            self.touched()
            switch mode {
            case .mic, .rec: self.onFollowUpVoice?()
            case .send:
                let t = self.capsule.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty || !self.carried.isEmpty else { return }
                self.submitFromCapsule(t)
            case .stop: self.stop()
            }
        }
        capsule.onVoiceHold = { [weak self] down in self?.touched(); self?.onFollowUpVoiceHold?(down) }
        capsule.onVoiceHoldCancel = { [weak self] in
            guard let self else { return }
            if self.editingIndex != nil { self.cancelEdit() } else { self.onFollowUpVoiceCancel?() }
        }
        capsule.onVoiceHoldOutside = { [weak self] out in self?.onFollowUpVoiceHoldOutside?(out) }
        capsule.onChipClose = { [weak self] key in
            guard let self else { return }
            self.touched()
            if key == "edit" { self.cancelEdit() }
            else if key == "notes" { self.clearNotes() }
        }
        capsule.onPick = { [weak self] in self?.requestCarry(.pick) }
        capsule.onShot = { [weak self] in self?.requestCarry(.shot) }
        capsule.onTokensChange = { [weak self] in self?.tokensChanged() }
        capsule.onTextChange = { [weak self] in self?.touched(); self?.closePreview(); self?.refreshCapsule() }      // 接着打字：预览收起
        capsule.onTokenHover = { [weak self] id in self?.hoverToken(id) }
        capsule.onTokenClick = { [weak self] id in self?.clickToken(id) }

        rail.onEvent = { [weak self] e in self?.railEvent(e) }
        rail.onScrolled = { [weak self] in self?.railScrolled() }
    }

    // MARK: 出现

    func present(question: String, near p: CGPoint) {
        current.question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        placeNear(p)
        flush(animated: false)
        animateIn()
    }

    /// 放到触点附近：中间一列顶边在触点下方 24pt，下面放不下放上方；之前拖到、放过的位置都不要了
    private func placeNear(_ p: CGPoint) {
        anchor = p
        columnLeft = nil
        userMoved = false
        railSide = nil
        spreadL0 = nil
        let vis = Self.visibleFrame(containing: p)
        let roomBelow = vis.maxY - M.screenMargin - (p.y + M.gapToPoint)
        let roomAbove = (p.y - M.gapToPoint) - (vis.minY + M.screenMargin)
        let want = min(320, vis.height * M.maxHeightRatio)
        placement = (roomBelow >= want || roomBelow >= roomAbove) ? .below(p) : .above(p)
    }

    /// 拿到手边（4b 接着问：收着 / 展开着 / 归档的对话接进了一句新的）：放到长按处附近，像刚问完一样。
    /// hideBlocks：各块先藏着，等飞过来的胶囊落地再出来（AgentShelf.bringToHand）
    func showNear(_ p: CGPoint, hideBlocks: Bool) {
        placeNear(p)
        showWindows(hideBlocks: hideBlocks)
    }

    private func animateIn() {
        window.alphaValue = 0
        window.orderFrontRegardless()
        SpaceGuard.ensureVisible(window, "对话卡片")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AgentShellStyle.reduceMotion ? AIMotion.reducedFade : AIMotion.switchFast
            ctx.timingFunction = AIMotion.easeOut
            window.animator().alphaValue = 1
        }
        // 兜底：动画若没推进（显示器休眠 / 锁屏），到时间直接显示
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isClosing, self.window.alphaValue < 1 else { return }
            self.window.alphaValue = 1
        }
        shownAt = CACurrentMediaTime()
        guard !AgentShellStyle.reduceMotion, let layer = root.layer else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: Self.centeredScale(0.94, in: layer))
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.stiffness = 340
        spring.damping = 26
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "pop")
    }

    static func centeredScale(_ s: CGFloat, in layer: CALayer) -> CATransform3D { AIMotion.centered(s, in: layer) }

    // MARK: 轮次

    func appendUser(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosing, !t.isEmpty else { return }
        if running { interject(t, steering: true); return }
        startRound(t)
    }

    /// 不是用户说的一轮（后台任务跑完 Agent 自己接着做）：照常开新一轮，但不算「用户在对话里回应了决策卡」
    func beginAgentRound(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosing, !t.isEmpty, !running else { return }
        startRound(t, byUser: false)
    }

    /// 用户说了一句（新一轮 / 插话）：眼前那些看过、还没拍的决策卡，多半就是在说它们 —— 不再算「等你拍板」，等 Agent 来更新
    private func markTalked() {
        let r = current
        var n = 0
        for id in r.allIDs where !r.permIDs.contains(id) {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, !st.talked, !st.isUnseen,
                  st.usedAt == nil, !st.isDecided, st.busy.isEmpty, st.dropped == nil, !st.stale, st.deckPending == nil, st.failed == nil else { continue }
            st.talked = true
            n += 1
        }
        // 交回去没办成、标了琥珀「重试」的也一样：你已经在对话里接着说了，不用再闪着催
        for h in handoffs.values where h.phase == .failed {
            guard let st = rounds.last(where: { $0.states[h.cardId] != nil })?.states[h.cardId], !st.talked, !st.isUnseen else { continue }
            st.talked = true
            n += 1
        }
        if n > 0 { Log.info("AI 卡片：你直接说了话，\(n) 张看过没拍的决策卡不再算等你拍板（等 Agent 更新）") }
    }

    private func startRound(_ t: String, byUser: Bool = true) {
        if byUser { markTalked() }
        // 这一轮掉进「往前 N 轮」；它的卡片和状态留在轮次记录里；还在栏里的结果卡和没拍的决策卡带到新一轮
        let r = AgentShellRound(question: t)
        settlePending(current)
        // 卡片上点按钮另开的、Agent 自己开的一轮：没换话题，卡全部带过去（你打字开的最多 8 张）
        Self.carry(from: rounds, into: r, all: !byUser)
        rounds.append(r)
        carryConfirms(into: r)
        // 阅读区里正读着、这一轮没带过来的那张（你打字开的一轮最多带 8 张）：拿到这一轮，不然它的按钮按不动
        if folderMode, let id = folderReading, r.cards[id] == nil { bringBack([id]) }
        resetLive()
        stream.reset()
        lastMessage = nil
        detailOpen = false
        historyExpanded = nil
        swapQuestion = true
        flush(animated: true)
    }

    /// 还在等你点的确认卡（TapKite 自己问的：建 / 改 / 删自动任务、正在试跑）跟到新的一轮，照旧排在最上面、照旧算等你确认。
    /// 卡片上的按钮、胶囊上的「等你确认」都只认眼前这一轮：出过一次——确认卡还等着，后台任务跑完 Agent 自己开了一轮，
    /// 卡留在上一轮：清单里没有它，阅读区里那张的按钮是灰的，点不了（以前那种排法里是整张不见了）
    private func carryConfirms(into r: AgentShellRound) {
        func n(_ id: String) -> Int { Int(id.split(separator: "-").last ?? "") ?? 0 }
        for id in pending.keys.sorted(by: { n($0) < n($1) }) {
            guard let p = pending[id], p.round !== r, let c = p.round.cards[id], let st = p.round.states[id] else { continue }
            p.round.permIDs.removeAll { $0 == id }
            p.round.cards[id] = nil
            p.round.states[id] = nil
            r.cards[id] = c
            r.states[id] = st
            r.permIDs.append(id)
            pending[id]?.round = r
            Log.info("AI 卡片：确认卡「\(c.title)」还在等你点 → 跟到新的一轮")
        }
    }

    /// 第 index 轮和之后的要去掉了：这几轮里问的确认作废；更早问的、跟到了这几轮里的不作废，先放回留下的最后一轮
    private func voidConfirms(from index: Int) {
        let gone = rounds[index...]
        for (id, p) in pending where gone.contains(where: { $0 === p.round }) {
            if index > 0, !gone.contains(where: { $0 === p.origin }), let c = p.round.cards[id], let st = p.round.states[id] {
                let keep = rounds[index - 1]
                keep.cards[id] = c
                keep.states[id] = st
                keep.permIDs.append(id)
                pending[id]?.round = keep
                continue
            }
            pending[id] = nil
            p.completion(nil)
        }
    }

    /// 跨轮带卡（照稿里 carryOf / carryIn）：上一轮（含它带过来的）还在栏里的结果卡、还没拍的决策卡（权限确认卡不带），
    /// 决策卡优先；状态是同一个对象。用过的、撤回的、过时的留在原来那轮（「往前 N 轮」里）。
    /// all = 不是你打字开的一轮（卡片上点按钮另开的、Agent 自己开的）：全部带过去；你打字开的最多 8 张，留下的几张卡片栏里写
    /// 「还有 N 张留在上一轮」，点了拿回来（bringBack）。从记录重新打开时，拿回来过的在开这一轮时就带上（AICardReplay.backInto）。
    /// 挑哪几张用 AICardReplay.carryPick：只凭记录取卡（日报、设置页）照同一套规矩重放，两边带过去的一样。
    /// rounds：到上一轮为止的所有轮（新一轮是第 rounds.count 轮）
    static func carry(from rounds: [AgentShellRound], into r: AgentShellRound, all: Bool) {
        guard let prev = rounds.last else { return }
        let keep = AICardReplay.carryPick(carryCandidates(prev), all: all, card: { prev.cards[$0] }, state: { prev.states[$0] })
        for id in keep {
            r.cards[id] = prev.cards[id]
            r.states[id] = prev.states[id]
        }
        r.carried = keep
        for b in AICardReplay.backInto(rounds.count, rounds: rounds.map { x in (x.allIDs, { x.cards[$0] }, { x.states[$0] }) },
                                       has: { r.cards[$0] != nil }) {
            r.cards[b.id] = b.card
            r.states[b.id] = b.state
            r.carried.append(b.id)
        }
        // 一摞：还没办完的「处理过」那几行跟过来（待发的照常计时、在办的照常等回报）；办好了的留在上一轮。
        // 一摞还在的话照样叠着、顺序照旧
        let unfinished = prev.deckRows.filter { $0.phase != .done }
        for row in unfinished where r.cards[row.id] == nil {
            r.cards[row.id] = prev.cards[row.id]
            r.states[row.id] = prev.states[row.id]
            r.rowCarried.append(row.id)
        }
        r.deckRows = unfinished
        r.deckQueue = prev.deckQueue.filter { keep.contains($0) }
        r.deckOn = prev.deckOn && (!r.deckQueue.isEmpty || !unfinished.isEmpty)
        // 眼前的排法也跟过来：手动选过的排法、摞起时翻到的那张、一摞摊开着没有。没在跑时点了卡片上交回 Agent 的按钮会马上另开一轮，
        // 以前这几样留在上一轮，新一轮的摞起回到第一张——翻到第 7 张点了「采用」，卡片一下跳回第 1 张。这一轮新到的结果卡照旧放到最上面（liveArrived）
        r.railMode = prev.railMode
        if let top = prev.pileTop, keep.contains(top) { r.pileTop = top }
        r.deckSpread = prev.deckSpread && r.deckOn && r.deckQueue.count >= 2
    }

    /// 上一轮里能带过去的那些（去掉权限确认卡和一摞里「处理过」的那几行，它们另外跟过来）
    static func carryCandidates(_ prev: AgentShellRound) -> [String] {
        let rowIDs = Set(prev.deckRows.map(\.id))
        return prev.allIDs.filter { !prev.permIDs.contains($0) && !rowIDs.contains($0) }
    }

    /// 你打字开的这一轮没带过来、留在上一轮的几张（还能带的、这一轮里没有的）：卡片栏写「还有 N 张留在上一轮」
    var leftBehindIDs: [String] { Self.leftBehind(rounds) }

    /// 最近那次你打字开的一轮没带过来的几张，眼前这一轮里还没有的。之后点卡片按钮另开的、Agent 自己开的几轮全部带过去，
    /// 留下的那几张照样算（不然点一下「采用」，「还有 4 张留在上一轮」那一行就没了，那几张再也找不回来）
    static func leftBehind(_ rounds: [AgentShellRound]) -> [String] {
        guard let r = rounds.last else { return [] }
        var j = rounds.count - 1
        while j > 0, AICardReplay.notSaidByUser(rounds[j].question) { j -= 1 }
        guard j >= 1 else { return [] }
        let prev = rounds[j - 1]
        return AICardReplay.leftBehind(carryCandidates(prev), card: { prev.cards[$0] }, state: { prev.states[$0] }, has: { r.cards[$0] != nil })
    }

    /// 把更早的轮里的几张拿回到眼前这一轮（卡片栏「还有 N 张留在上一轮 · 拿回来」；设置页里按了这张卡上交回 Agent 的按钮）：
    /// 和带过来的一样排在这一轮的卡后面、状态是同一个对象，记下拿回到第几轮（重新打开时照样在这一轮）。
    /// 这一轮已经有的、哪一轮都找不到的、不在栏里了的（撤回、过时、关掉、结束）不拿。返回拿回来的
    @discardableResult
    func bringBack(_ ids: [String]) -> [String] {
        guard !isClosing else { return [] }
        let r = current, index = rounds.count - 1
        var got: [String] = []
        for id in ids where r.cards[id] == nil {
            guard let o = rounds.last(where: { $0.cards[id] != nil }), let c = o.cards[id], let st = o.states[id], AICardReplay.isLive(st) else { continue }
            r.cards[id] = c
            r.states[id] = st
            r.carried.append(id)
            st.broughtBack.insert(index)
            got.append(id)
        }
        guard !got.isEmpty else { return [] }
        Log.info("AI 卡片：拿回了留在前面几轮的 \(got.count) 张（\(got.compactMap { r.cards[$0]?.title }.joined(separator: "、"))）")
        notifyStateChanged()
        flush(animated: true)
        return got
    }

    /// 最近那句插话「改成新对话」：从这个对话里拿掉那一行（调用方另开新对话、告诉 Agent 别管那句）
    var onSplitInterjection: (() -> Void)?
    func removeLastInterjection() {
        guard !isClosing, let last = current.interjections.last, last.splittable else { return }
        current.interjections.removeLast()
        Log.info("AI 卡片：最近那句插话改成新对话 → 从这里拿掉")
        flush(animated: true)
    }

    func interject(_ text: String, steering: Bool, splittable: Bool = false) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosing, !t.isEmpty else { return }
        // 自动任务发回这份对话的插话不是你说的：眼前看过没拍的决策卡不因此变成不再催
        if !AICardReplay.notSaidByUser(t) { markTalked() }
        current.interjections.append(AgentShellRound.Interjection(text: t, cut: !steering))
        current.interjections.last?.splittable = splittable
        startSegment(.interjection)
        flush(animated: true)
    }

    /// 新的一段回答从头累计（会话插话 / 新一轮都会把回答清零）
    private func startSegment(_ kind: AgentShellRound.SegmentKind) {
        stream.reset()
        lastMessage = nil
        current.segments.append(AgentShellRound.Segment(kind: kind))
    }

    func userText(at index: Int) -> String? { rounds.indices.contains(index) ? rounds[index].question : nil }

    func rewind(to index: Int, with text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isClosing, rounds.indices.contains(index), !t.isEmpty else { return }
        if editingIndex != nil { endEdit(restoreDraft: true) }
        // 被换掉的轮次里还在等确认的权限：一并作废（会话那边随后会被停止）
        voidConfirms(from: index)
        cancelBatch()       // 改了之前说的话：还在撤销期里的那几件不交出去了
        rounds.removeSubrange(index...)
        // 拿回到被换掉的那几轮的不再算（新的这一轮从头带）
        for x in rounds { for st in x.states.values where st.broughtBack.contains(where: { $0 >= index }) { st.broughtBack = st.broughtBack.filter { $0 < index } } }
        let r = AgentShellRound(question: t)
        if let prev = rounds.last { settlePending(prev); Self.carry(from: rounds, into: r, all: false) }
        rounds.append(r)
        carryConfirms(into: r)
        resetLive()
        stream.reset()
        lastMessage = nil
        detailOpen = false
        historyExpanded = nil
        swapQuestion = true
        notifyStateChanged()
        flush(animated: true)
    }

    /// 「改成新对话」（4b）：去掉第 index 轮和之后的，不换上新的一句 —— 回到第 index - 1 轮做完时的样子
    /// （它的结论、卡片栏照旧；被拆走那轮里还在等确认的权限作废，撤销期里的不交出去）。首问那轮去不掉
    func dropRounds(from index: Int) {
        guard !isClosing, index >= 1, index < rounds.count else { return }
        if editingIndex != nil { endEdit(restoreDraft: true) }
        voidConfirms(from: index)
        cancelBatch()
        rounds.removeSubrange(index...)
        resetLive()
        stream.reset()
        lastMessage = nil
        detailOpen = false
        historyExpanded = nil
        swapQuestion = true
        notifyStateChanged()
        flush(animated: true)
    }

    /// 这一轮是在别的窗口长按接进来的：过程块第一行写清楚带上了哪儿，能一键「改成新对话」
    func markContinued(_ via: AgentRoundVia) {
        guard !isClosing else { return }
        current.via = via
        flush(animated: true)
    }

    // MARK: Agent 的输出

    func setMessage(_ markdown: String) {
        guard !isClosing else { return }
        let r = current
        if running { r.live = true }
        if markdown != lastMessage { replyAt = AgentShelf.now() }
        lastMessage = markdown
        let out = stream.feed(markdown)
        r.segments[r.segments.count - 1].prose = out.prose
        r.segments[r.segments.count - 1].raw = markdown
        apply(out.ops, to: r)
        noteReply(r, final: false)
        scheduleFlush()
    }

    var recordedReply: String {
        let r = current
        // 画布自检交回去改的那几句不算（记录里留原来那段回答）
        guard let seg = r.segments.last(where: { !$0.kind.isCanvasFix }) ?? r.segments.last else { return "" }
        var s = seg.prose.trimmingCharacters(in: .whitespacesAndNewlines)
        // 视图卡记 alt（没写就是标题）：复制、历史、朗读都用它
        let titles = seg.cardIDs.compactMap { r.cards[$0]?.plainText }.filter { !$0.isEmpty }
        if !titles.isEmpty { s += (s.isEmpty ? "" : "\n\n") + "（卡片：" + titles.joined(separator: "、") + "）" }
        return s
    }

    /// 记进对话记录、从记录重新打开时喂回 setMessage 的：结论那段正文 + 这一轮各段里的 tapkite 块（按到的先后）。
    /// 卡片按原来的先后重新出来（更新、撤回、回报照样生效）；你在卡片上做过的事另外记（cardStateRecords）
    var restorableReply: String {
        let r = current
        let seg = r.segments.last(where: { !$0.kind.isCanvasFix }) ?? r.segments.last
        let prose = seg?.prose.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let blocks = r.segments.flatMap { Self.tapkiteBlocks(in: $0.raw) }
        return ([prose] + blocks).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// 原文里写完了的 ```tapkite 块（整块原样，含围栏）
    static func tapkiteBlocks(in raw: String) -> [String] { AICardReplay.tapkiteBlocks(in: raw) }

    /// 每轮卡片上你做过的事（键：「第几轮/卡片 id」，什么都没做过的不记）
    func cardStateRecords() -> [String: AICardStateRecord] {
        var out: [String: AICardStateRecord] = [:]
        for (i, r) in rounds.enumerated() {
            for (id, st) in r.states {
                let rec = AICardStateRecord(st)
                if !rec.isEmpty { out["\(i)/\(id)"] = rec }
            }
        }
        return out
    }

    /// 从记录重新打开：一轮一轮放回去（见 AgentCard.replay）
    func replay(_ turns: [AgentReplayTurn], states: [String: AICardStateRecord]) {
        guard !isClosing else { return }
        // 一轮进行中你点了按钮、Agent 回报又更新了那张卡：当时出了更正卡，可点的按钮要到进下一轮之前才放回去 —— 照记录出（和关掉前一样）
        let replaced = AICardReplay.replacedIDs(turns.filter { !$0.user }.map(\.text))
        replayFix = { [unowned self] id, st, r in
            let i = self.rounds.lastIndex { $0 === r } ?? self.rounds.count - 1
            return AICardReplay.recordedFix(states["\(i)/\(id)"], id: id, puts: st.puts, replaced: replaced.contains(id), taken: { r.cards[$0] != nil })
        }
        replaying = true
        var first = true
        // 这一轮里上一段回答的原文、下一段是不是接在插话后面（接在插话后面的只放新的部分，见 AICardReplay.increment）
        var lastReply: String?, afterInterject = false
        for t in turns {
            if t.user {
                // 进下一轮之前先把这几轮做过的事放回去：带到下一轮的卡按当时的样子挑（拍过板的留在原来那轮）。首问打开卡片时已放好。
                // 卡片上点按钮另开的、Agent 自己开的一轮：当时就不算你开口说了话（眼前没拍的决策卡照样等你），重放时也不算
                if first { first = false } else if t.interject {
                    // 插话：还是这一轮（卡片都在，不按「新的一轮最多带 8 张」挑），后面那段回答接着放进来
                    interject(t.text, steering: true)
                    afterInterject = true
                } else {
                    restoreCardStates(states)
                    if AICardReplay.notSaidByUser(t.text) { beginAgentRound(t.text) } else { appendUser(t.text) }
                    lastReply = nil
                    afterInterject = false
                }
            } else {
                cardClock = t.date       // 卡片的「更新于」按这一轮当时的时间
                setMessage(afterInterject ? lastReply.map { AICardReplay.increment(t.text, after: $0) } ?? t.text : t.text)
                lastReply = t.text
                afterInterject = false
                cardClock = nil
            }
        }
        // 卡片上做过的事放回去（拍过的板、按完的、忽略 / 稍后 / 收起的），全部记成看过
        restoreCardStates(states)
        replayFix = nil
        replaying = false
    }

    /// 从记录重新打开：把卡片上做过的事放回去，全部记成看过（不再标蓝点、不算新到）
    func restoreCardStates(_ records: [String: AICardStateRecord]) {
        guard !isClosing else { return }
        for (key, rec) in records {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, let i = Int(parts[0]), rounds.indices.contains(i), let st = rounds[i].states[String(parts[1])] else { continue }
            rec.apply(to: st)
        }
        for r in rounds {
            for st in r.states.values {
                st.markSeen()
                st.arrivedLive = false
            }
        }
        notifyStateChanged()
        flush(animated: false)
    }

    /// 插话后的第一句：写在过程块那一行下面；卡片上点的交回 Agent（没在运行时），回的那句写在过程块的灰字里
    private func noteReply(_ r: AgentShellRound, final: Bool) {
        guard let seg = r.segments.last else { return }
        switch seg.kind {
        case .interjection:
            // 插话下面写 Agent 接到这句以后说的第一段话（整段，边写边更新；它接着去调工具时定下来，见 cutProgress），证明它回应了、回应的是什么
            if let it = r.interjections.last, !it.replyDone, let s = Self.replyText(seg.prose) { it.reply = s }
        case .cardAction(idle: true):
            if let s = Self.firstSentence(seg.prose, complete: !final) { r.actionReply = s }
        default: break
        }
    }

    /// 插话的回复：整段（去掉 Markdown 的粗体记号，不截断；过程块里长的先折起来、点开看全文）
    static func replyText(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        return t.isEmpty ? nil : t
    }

    /// 第一句（到句号 / 问号 / 叹号 / 换行）；complete = 句子写完了才算
    static func firstSentence(_ text: String, complete: Bool) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        var out = ""
        for ch in t {
            if ch == "\n" { return out.isEmpty ? nil : clip(out) }
            out.append(ch)
            if "。！？!?；".contains(ch) { return clip(out) }
        }
        return complete ? nil : clip(out)
    }

    private static func clip(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        return t.count > 60 ? String(t.prefix(60)) + "…" : t
    }

    /// 最后一句（到句号 / 问号 / 叹号 / 分号 / 换行为止的最后一段）
    static func lastSentence(_ text: String) -> String? {
        var parts: [String] = [], cur = ""
        for ch in text {
            if ch == "\n" { parts.append(cur); cur = ""; continue }
            cur.append(ch)
            if "。！？!?；".contains(ch) { parts.append(cur); cur = "" }
        }
        parts.append(cur)
        let last = parts.map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.hasPrefix("- ") || $0.hasPrefix("* ") ? String($0.dropFirst(2)) : $0 }
            .last { !$0.isEmpty && $0 != "---" }
        return last.map(clip)
    }

    /// 一次新的工具调用开始了：这一段到现在写出来的正文算过程 —— 新写的那部分记成过程里的一行，结论从这里往后算
    private func cutProgress(_ r: AgentShellRound) {
        let i = r.segments.count - 1
        let seg = r.segments[i]
        let fresh = seg.after.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fresh.isEmpty else { return }
        r.segments[i].cutText = seg.prose
        let note = fresh.replacingOccurrences(of: "**", with: "")
        // 整段记下（不截断）：过程块里整段写出来，长的先折起来、点开看全文
        r.steps.append(AgentNoteView(style: .progress, text: note))
        // 插话后 Agent 说的第一段话到这里说完了（接着去动手了）：插话下面那行定成这一段
        if seg.kind == .interjection, let it = r.interjections.last, !it.replyDone {
            it.reply = note
            it.replyDone = true
        }
    }

    /// 过程块运行中的灰字：Agent 动手前说的最后一句（插话的回复已经写在插话那行的不重复）
    private func progressLine(_ r: AgentShellRound) -> String? {
        guard let s = Self.lastSentence(r.progress), !s.isEmpty else { return nil }
        if let reply = r.interjections.last?.reply, case .interjection = r.segments.last?.kind,
           reply == s || Self.replyText(r.progress) == reply { return nil }
        return s
    }

    func setThought(_ text: String) {
        guard !isClosing else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = current
        if t.isEmpty && r.thought == nil { return }
        if running { r.live = true }
        if r.thought == nil {
            let v = AgentThoughtView()
            v.onToggle = { [weak self] in self?.flush(animated: true) }
            r.thought = v
        }
        r.thought?.text = t
        scheduleFlush()
    }

    @discardableResult
    func upsertTool(id: String, title: String, kind: AgentToolKind, status: String, detail: String?, images: [AgentToolImage], parent: String? = nil) -> Bool {
        guard !isClosing else { return parent == nil }
        if running { current.live = true }
        toolAt = AgentShelf.now()
        // 子 Agent 里的一步：挂在发起它的那一步下面（不是主 Agent 的一步，不算进几步、不切过程里的话）。
        // 已经当主 Agent 的一步排出来的（来的时候还没见过发起它的那一步）照旧在原处；发起它的那一步没见过就照常当一步
        if rounds.last(where: { $0.toolInfo[id] != nil }) == nil,
           let s = rounds.last(where: { $0.subParent[id] != nil }) ?? parent.flatMap({ p in rounds.last { $0.toolInfo[p] != nil || $0.subParent[p] != nil } }) {
            // 子 Agent 里又开的子 Agent：都挂在最外面那一步下面
            let root = s.subParent[id] ?? parent.map { s.subParent[$0] ?? $0 } ?? ""
            let row: AgentToolRow
            if let existing = s.subSteps[root]?.first(where: { $0.toolID == id }) {
                row = existing
            } else {
                row = AgentToolRow(id: id)
                row.onToggle = { [weak self] in self?.flush(animated: true) }
                s.subSteps[root, default: []].append(row)
                s.subParent[id] = root
            }
            row.update(title: title, kind: kind, status: status, detail: detail, images: images)
            scheduleFlush()
            return false
        }
        let r = rounds.last { $0.toolInfo[id] != nil } ?? current
        let row: AgentToolRow
        if let existing = r.tools.first(where: { $0.toolID == id }) {
            row = existing
        } else {
            // 新的一次工具调用：这之前写出来的正文算过程（进度），过程里记一行，结论只留工具之后写的
            if r === current { cutProgress(r) }
            row = AgentToolRow(id: id)
            row.onToggle = { [weak self] in self?.flush(animated: true) }
            r.steps.append(row)
            r.toolOrder.append(id)
        }
        r.toolInfo[id] = AgentShellRound.ToolInfo(title: title, kind: kind, status: status)
        row.update(title: title, kind: kind, status: status, detail: detail, images: images)
        scheduleFlush()
        return true
    }

    func dropTool(id: String) {
        guard !isClosing else { return }
        // 子 Agent 里作废的一步：从发起它的那一步下面拿掉
        if let s = rounds.last(where: { $0.subParent[id] != nil }), let root = s.subParent[id] {
            s.subSteps[root]?.removeAll { $0.toolID == id }
            if s.subSteps[root]?.isEmpty == true { s.subSteps[root] = nil }
            s.subParent[id] = nil
            scheduleFlush()
            return
        }
        guard let r = rounds.last(where: { $0.toolInfo[id] != nil }) else { return }
        r.steps.removeAll { ($0 as? AgentToolRow)?.toolID == id }
        r.toolOrder.removeAll { $0 == id }
        r.toolInfo[id] = nil
        scheduleFlush()
    }

    func setPlan(_ items: [(content: String, status: String)]) {
        guard !isClosing else { return }
        let r = current
        if items.isEmpty {
            r.plan = nil
        } else {
            if r.plan == nil { r.plan = AgentPlanView() }
            r.plan?.items = items
        }
        scheduleFlush()
    }

    func setRunning(_ on: Bool) {
        guard !isClosing else { return }
        let changed = on != running
        let r = current
        running = on
        if on && changed { replyAt = AgentShelf.now() }      // 新的一轮从这时算有没有快速回复
        if on {
            r.ended = nil
            r.stopped = false
        } else {
            r.ended = Date()
            if stopping { r.stopped = true }
            // 收尾：Agent 忘了写收尾 ``` 的末尾那块也照样解析
            if let last = lastMessage {
                let out = stream.finish(last)
                r.segments[r.segments.count - 1].prose = out.prose
                apply(out.ops, to: r)
            }
            noteReply(r, final: true)
            for i in r.segments.indices { r.segments[i].finished = true }
            // 交回 Agent 的事：这一轮结束了还没回报 = 没确认，和报错一样 → 2 / 5 / 10 秒后自动问「做了吗」；停下了的不重试
            // 后台还有东西在跑（Agent 把活放到后台就停下了，跑完它会自己接着做、再回报）：这不算「没回报」，接着等；
            // 不然会连着问三次「做了吗」、标成没成功，而它其实正在做
            let waitBackground = !backgroundTasks.isEmpty && !r.stopped
            for h in handoffs.values.sorted(by: { $0.started < $1.started }) where h.phase == .waiting {
                if r.stopped { stopHandoff(h) } else if waitBackground || h.progressAt != nil { continue } else { handoffFailed(h, reason: "没回报") }
            }
            if waitBackground, handoffs.values.contains(where: { $0.phase == .waiting }) {
                Log.info("AI 卡片：这一轮结束了、交回去的还没回报，但后台还在跑 \(backgroundTasks.count) 件 → 接着等，不问「做了吗」")
            }
            // 没交给谁等回报的（旧的路子）：照旧当作办完了
            let tracked = Set(handoffs.values.map { $0.cardId + "\u{1}" + $0.key })
            for (id, st) in r.states where !st.busy.isEmpty {
                let loose = st.busy.filter { !tracked.contains(id + "\u{1}" + $0) }
                guard !loose.isEmpty else { continue }
                st.busy.subtract(loose)
                if !r.stopped { st.done.formUnion(loose) }
            }
            if case .cardAction(idle: _) = r.segments.last?.kind, !r.stopped { r.actionDone = r.actionDone ?? "办好了" }
            // 这一轮结束时会话已经把没答的权限请求取消了：确认卡也收起（晚到的回答会话那边会忽略）。
            // TapKite 自己问的那种（keep：建 / 改 / 删自动任务）不收：出过一次——Agent 等了 45 秒先回了话、说「在旁边的卡片上点一下确认」，
            // 6 秒后这一轮结束，卡被当成「已取消」收走，任务没建成，用户照着它说的去点已经点不了了
            for id in r.permIDs where pending[id] != nil && pending[id]?.keep != true { resolvePermission(id, optionId: nil, line: "已取消") }
            for t in r.tools + r.subSteps.values.joined() where t.isRunning { t.markInterrupted() }
            for i in r.interjections where i.reply == nil && r.stopped { i.reply = "停下了" }
            // 做完了：要你点了 / 滑了才算看过（你自己停下的不算新东西）
            if changed && !r.stopped { seen = false }
        }
        stopping = false
        if !on { promoteActionSegment(r); flushRepairs() }
        if changed { notifyStateChanged() }
        flush(animated: true)
        if !on { scheduleBlockAudit("一轮结束") }
    }

    /// 刚因为点卡片按钮开了新的一轮（问题那句）：调用方取走、在对话记录里记成用户的一句（这一轮的回答照常 commit）
    private var actionRoundQuestion: String?
    func takeActionRoundQuestion() -> String? { defer { actionRoundQuestion = nil }; return actionRoundQuestion }

    static func actionLabel(_ card: AICard, _ a: AICardAction) -> String {
        AICardReplay.actionLabel(card: card.title, action: a.title)     // 重放时认得出这一轮不是你开口说的（AICardReplay.notSaidByUser）
    }

    /// 刚升成正式一轮的那次卡片操作（问题那句）：调用方取走、记进对话记录（recordedReply / restorableReply 这时就是那一轮的）
    private var promotedQuestion: String?
    func takePromotedAction() -> String? { defer { promotedQuestion = nil }; return promotedQuestion }

    /// 没在跑的时候点了卡片上交回 Agent 的按钮，Agent 回了一整段（办完的结果、接下来怎么办）：这不是「回一句办好了」，是正式的一轮 ——
    /// 原来那一轮（连同它拍板之前的回答）掉进「往前 N 轮」，新一轮的问题是「在卡片「…」上点了「…」」，回答、卡片照这一段的原文重新放一遍
    /// （和从记录重新打开是同一条路）。只回一句的照旧留在原来那轮的过程块里
    private func promoteActionSegment(_ r: AgentShellRound) {
        guard r === current, !r.stopped, r.errors.isEmpty, let seg = r.segments.last, seg.kind == .cardAction(idle: true),
              let label = seg.label, AgentShellRound.substantial(seg.prose), r.segments.count > 1 else { return }
        let raw = seg.raw
        r.segments.removeLast()
        r.actionDone = nil
        r.actionReply = nil
        startRound(label, byUser: false)
        let n = current
        lastMessage = raw
        let out = stream.finish(raw)
        n.segments[n.segments.count - 1].prose = out.prose
        n.segments[n.segments.count - 1].raw = raw
        apply(out.ops, to: n)
        for i in n.segments.indices { n.segments[i].finished = true }
        n.ended = Date()
        promotedQuestion = label
        Log.info("AI 卡片：\(label) → Agent 回了一整段（\(out.prose.count) 字），算正式的一轮")
    }

    func showError(_ message: String) {
        guard !isClosing else { return }
        let m = message.isEmpty ? "出错了" : message
        current.errors.append(m)
        current.steps.append(AgentNoteView(style: .error, text: m))
        flush(animated: true)
    }

    // MARK: 卡片指令

    private func apply(_ ops: [AICardOp], to r: AgentShellRound) {
        guard !ops.isEmpty else { return }
        var changed = false
        for op in ops {
            switch op {
            case .put(var c):
                // 拍过板后更正过的：Agent 再报旧 id 说的是那张更正卡
                let asked = c.id
                c.id = r.resolve(c.id)
                if repairStubs.remove(c.id) != nil { Log.info("AI 卡片：「\(c.title)」重写好了 → 换掉占位") }
                if c.id != asked && c.replaces == nil { c.replaces = asked }
                // 新一轮报了同一个 id（或同一个标题）的卡：换掉带过来的那张（新卡用新的状态，以前的几版接着记，翻得回去）
                var inherited: [AICardVersion] = []
                func inherit(_ id: String) {
                    guard let oc = r.cards[id], let os = r.states[id] else { return }
                    inherited = os.history + (oc == c ? [] : [AICardVersion(card: oc, at: os.updatedAt)])
                }
                if let i = r.carried.firstIndex(of: c.id) {
                    inherit(c.id)
                    r.carried.remove(at: i)
                    r.cards[c.id] = nil
                    r.states[c.id] = nil
                    if r.pileTop == c.id { r.pileTop = nil }
                }
                if r.cards[c.id] == nil, !c.title.isEmpty, let j = r.carried.firstIndex(where: { r.cards[$0]?.title == c.title }) {
                    let old = r.carried[j]
                    inherit(old)
                    r.carried.remove(at: j)
                    r.cards[old] = nil
                    r.states[old] = nil
                    if r.pileTop == old { r.pileTop = c.id }
                }
                // 草稿卡的「插入到 <App>」/「复制」TapKite 自己加（Agent 不用知道是在哪问的）；同 id 的更新带上插过的样子，免得被当成改了按钮
                c = c.withInsertActions(target: insertTarget?.app, inserted: r.states[c.id]?.inserted)
                let landed: String
                if r.cards[c.id] == nil {
                    // 一次回复最多 1 张画布：这一段回答里已经有一张了，这张只显示 alt
                    let seg = r.segments[r.segments.count - 1].cardIDs.compactMap { r.cards[$0] }
                    let limited = AICardProtocol.canvasOverLimit(c, earlier: seg)
                    r.order.append(c.id)
                    r.states[c.id] = AICardState()
                    r.states[c.id]?.updatedAt = cardClock ?? Date()
                    r.states[c.id]?.canvasLimited = limited
                    // 版本号、看没看过照旧从这一轮算（蓝点、账本不变），只是以前的几版接着记
                    if !inherited.isEmpty { r.states[c.id]?.history = Array(inherited.suffix(AICardState.maxHistory)) }
                    // Agent 已经用工具（tapkite_canvas_preview）查过这一版：不再自检，直接出图
                    if !limited, let cv = c.view?.canvas, canvasPreviewed?(cv) == true { r.states[c.id]?.canvasPassed.insert(cv.checkKey) }
                    r.cards[c.id] = c
                    if limited { Log.info("AI 卡片：「\(c.title)」是这次回复的第 2 张画布 → 一次最多 1 张，只显示 alt") }
                    liveArrived(c.id, in: r)
                    landed = c.id
                } else if let routed = canvasPut(c, in: r) {
                    landed = routed
                } else {
                    landed = liveUpdate(c, in: r)
                }
                r.states[landed]?.puts += 1       // 和从记录重放数的是同一样东西（AICardReplay）：更正卡记下「第几次之后」
                if !r.segments[r.segments.count - 1].cardIDs.contains(landed) { r.segments[r.segments.count - 1].cardIDs.append(landed) }
                if let old = c.replaces, old != landed, let st = r.states[old], !st.stale {
                    st.stale = true
                    st.pendingCard = nil
                    st.pendingDrop = nil
                }
                changed = true
            case .drop(let asked, let why):
                let id = r.resolve(asked)
                if let st = r.states[id] {
                    liveDrop(id, st, why: why.flatMap { $0.isEmpty ? nil : $0 } ?? "不再需要", in: r)
                    changed = true
                }
            case .plan(let tasks):
                r.cardPlan = tasks
                changed = true
            case .status(let id, let ok, let line):
                resolveStatus(id, ok: ok, line: line)
                changed = true
            case .progress(let id, let line):
                if noteProgress(id, line: line) { changed = true }
            case .resolve(let asked, let pick, let line):
                if resolveInTalk(r.resolve(asked), pick: pick, line: line) { changed = true }
            case .close(let asked, let line):
                if endCard(r.resolve(asked), line: line) { changed = true }
            case .invalid(let raw, let reason):
                Log.info("AI 卡片：看不懂的 tapkite 块（\(reason)）：\(raw.prefix(120))")
                if noteBrokenBlock(raw: raw, reason: reason, in: r) { changed = true }
            }
        }
        if changed { pruneHandoffs(); notifyStateChanged() }
    }

    /// 交回 Agent 的事有回报了：按回报的 id 找到那张卡和那个按钮（和在等的那件）。办好了 → ✓（一摞里那一行绿一下；
    /// 单张卡重试后才办好的飞进「用过的」）；没办成 → 在等的算一次失败，自动重试（见 handoffFailed）。晚到的照样认
    /// 用户在对话里把这张决策卡定了（没按按钮）：记成拍过板、存档进「用过的」。选项卡按 pick（从 1 数的序号 / 标题）记选了哪个，
    /// 别的卡记主按钮按过；什么都不发给 Agent（它自己已经照着做了）。已经拍过 / 在办 / 撤回 / 过时的不动
    @discardableResult
    private func resolveInTalk(_ id: String, pick: String?, line: String?) -> Bool {
        guard let r = rounds.last(where: { $0.states[id] != nil }), let c = r.cards[id], let st = r.states[id] else {
            Log.info("AI 卡片：resolve 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard st.dropped == nil, !st.stale, st.usedAt == nil || st.ignored, st.busy.isEmpty, st.deckPending == nil, !r.permIDs.contains(id) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        var key: String?
        if c.type == .choice, !c.options.isEmpty {
            let p = pick?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let i = Int(p).map { $0 - 1 }.flatMap { c.options.indices.contains($0) ? $0 : nil }
                ?? (p.isEmpty ? nil : c.options.firstIndex { $0.title == p } ?? c.options.firstIndex { $0.title.contains(p) || p.contains($0.title) })
                ?? st.selected.flatMap { c.options.indices.contains($0) ? $0 : nil }
            if let i {
                st.picked = (i, 0)
                st.selected = i
                if !c.options[i].actions.isEmpty { key = "o\(i):0" }
            }
        } else if let i = c.actions.firstIndex(where: { $0.style == .primary }) ?? (c.actions.isEmpty ? nil : 0) {
            key = "a\(i)"
        }
        if let key { st.done.insert(key) }
        st.ignored = false
        st.failed = nil
        st.failedKey = nil
        st.retryNote = nil
        st.usedAt = Date()
        st.usedLine = text ?? "对话里定了"
        if let i = r.deckQueue.firstIndex(of: id) { r.deckQueue.remove(at: i) }
        Log.info("AI 卡片：「\(c.title)」在对话里定了\(text.map { "（\($0)）" } ?? "") → 记成拍过板，进「用过的」")
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
        return true
    }

    /// 这件事结束了（Agent 报的 close）：卡片变淡收进「用过的」，写「已结束 · 结果」；不算撤回，点开还能看原卡（只读）。
    /// 在办的、已经撤回 / 过时的不动
    @discardableResult
    private func endCard(_ id: String, line: String?) -> Bool {
        guard let r = rounds.last(where: { $0.states[id] != nil }), let c = r.cards[id], let st = r.states[id] else {
            Log.info("AI 卡片：close 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty, st.deckPending == nil, !r.permIDs.contains(id) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        st.ended = true
        st.ignored = false
        st.failed = nil
        st.failedKey = nil
        st.retryNote = nil
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)
        st.usedLine = text
        if let i = r.deckQueue.firstIndex(of: id) { r.deckQueue.remove(at: i) }
        if r.openUsed == id { r.openUsed = nil }
        Log.info("AI 卡片：「\(c.title)」结束了\(text.map { "（\($0)）" } ?? "") → 变淡，收进「用过的」")
        return true
    }

    /// 报了「还在做」以后最多再等多久（过了还没报 status、也没在跑、后台也没东西 → 按没回报处理）
    static let inProgressMax: TimeInterval = 15 * 60

    /// 交回 Agent 的事还在做（progress）：卡片接着转圈、下面写这一句，这一轮结束也不问「做了吗」；已经标了没成功的拉回「在办」
    private func noteProgress(_ id: String, line: String?) -> Bool {
        let (cid, key) = AICardProtocol.splitStatusTarget(id)
        guard let st = rounds.last(where: { $0.states[cid] != nil })?.states[cid] else {
            Log.info("AI 卡片：progress 的 id「\(id)」找不到对应的卡")
            return false
        }
        guard let h = handoffs[id] ?? (key == nil ? handoffs.values.filter({ $0.cardId == cid }).max { $0.started < $1.started } : nil) else { return false }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "还在做…"
        h.progressAt = CACurrentMediaTime()
        h.phase = .waiting
        h.tries = 0
        st.busy.insert(h.key)
        st.failed = nil
        st.failedKey = nil
        st.retried = 0
        st.talked = false
        // 进展那句也记在卡上：一摞里拍过的那件，「处理过」那一行写着新的进展，点开看原卡时卡上也要有这一句（以前只写在那一行上）
        if let row = h.row { row.phase = .sending; row.note = text }
        st.retryNote = text
        Log.info("AI 卡片：「\(rounds.last(where: { $0.cards[cid] != nil })?.cards[cid]?.title ?? cid)」Agent 说还在做（\(text)）→ 接着等，不问「做了吗」")
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.inProgressMax) { [weak self, weak h] in
            guard let self, let h, !self.isClosing, h.phase == .waiting, let at = h.progressAt,
                  CACurrentMediaTime() - at >= Self.inProgressMax - 1, !self.running, self.backgroundTasks.isEmpty,
                  self.handoffs[h.target] === h else { return }
            self.handoffFailed(h, reason: "没回报")
            self.notifyStateChanged()
            self.flush(animated: true)
        }
        return true
    }

    private func resolveStatus(_ id: String, ok: Bool, line: String?) {
        let (cid, key) = AICardProtocol.splitStatusTarget(id)
        guard let r = rounds.last(where: { $0.states[cid] != nil }), let st = r.states[cid] else {
            Log.info("AI 卡片：回报的 id「\(id)」找不到对应的卡")
            return
        }
        let h = handoffs[id] ?? (key == nil ? handoffs.values.filter { $0.cardId == cid }.max { $0.started < $1.started } : nil)
        var keys: Set<String> = h.map { Set([$0.key]) } ?? key.map { Set([$0]) } ?? st.busy.filter { !$0.hasPrefix("r") }
        if keys.isEmpty, key == nil, let last = lastPressed[cid] { keys = [last] }
        let text = line?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let row = h?.row ?? rounds.reversed().lazy.flatMap(\.deckRows).first { $0.id == cid && keys.contains($0.key) }
        if ok {
            let wasRetried = h.map { $0.tries > 0 || $0.phase != .waiting } ?? false
            if let h { dropHandoff(h) }
            st.busy.subtract(keys)
            st.done.formUnion(keys)
            st.failed = nil
            st.failedKey = nil
            st.retryNote = nil
            st.retried = 0
            if let text {
                st.statusLine = text
                st.statusWarn = false
                if st.usedAt != nil { st.usedLine = text }
                if r === current { r.actionDone = text }
            }
            if let row {
                row.phase = .done
                row.note = nil
                Log.info("AI 卡片：「\(r.cards[cid]?.title ?? cid)」办好了（一摞里那一行 ✓）\(wasRetried ? "，重试后才成" : "")")
            } else if h != nil, let c = r.cards[cid], let k = keys.first, let a = c.action(for: k), c.usesUp(k, a), st.usedAt == nil {
                // 单张卡：之前没成功拿回来了，现在办好了 → 用完，飞进「用过的」
                if let p = Self.optionPair(k) { st.picked = p }
                st.usedAt = Date()
                st.usedLine = text ?? usedLine(c, key: k, action: a)
                DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
            }
        } else {
            let reason = text ?? "没成功"
            if let h, h.phase == .waiting {
                handoffFailed(h, reason: reason)
            } else if let h {
                // 已经在等重试 / 已经标了琥珀：只换原因
                h.reason = reason
                if h.phase == .failed { st.failed = reason }
            } else {
                // 没在等的（Agent 自己报的）：照旧直接标失败
                st.busy.subtract(keys)
                st.failed = reason
                st.failedKey = keys.first
                if st.usedAt != nil {
                    st.usedAt = nil
                    st.usedLine = nil
                    st.picked = nil
                }
                if let row { row.phase = .failed }
            }
        }
    }

    /// "o1:0" → (1, 0)
    static func optionPair(_ key: String) -> (option: Int, action: Int)? {
        guard key.hasPrefix("o") else { return nil }
        let p = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    private var lastPressed: [String: String] = [:]

    // MARK: 边做边报（照稿里 lvNew / lvUpd / lvDrop / lvNotify / lvState / lvOnScreen）

    /// 你这边对这张卡做到哪一步了：拍过板（按过会执行的按钮、在办、用过了；过时的也算）/ 在操作 / 看过 / 没看过
    enum LiveState { case acted, touch, seen, new }

    func liveState(_ id: String, in r: AgentShellRound) -> LiveState {
        guard let st = r.states[id] else { return .new }
        if AICardReplay.acted(st) { return .acted }
        if isOperated(id, st) { return .touch }
        return st.seenVersion > 0 ? .seen : .new
    }

    /// 在操作：指针在这张上（离开 1 秒内也算）而且最近 2 秒在它上面动过、指针不是被触摸藏起来的；
    /// 最近 2 秒在画布里拖过、点过；自己点开了某个选项还没执行；正在给它写标注 / 写了还没发
    func isOperated(_ id: String, _ st: AICardState) -> Bool {
        // 卡片夹：阅读区里正读的那张一直算在操作 —— 新版不在你眼前换，顶上提示「有更新 · 换上」
        if folderMode && folderReading == id && rail.shown(id) != nil { return true }
        if hoverHolds(id) { return true }
        // 在画布里拖、点（随航触摸时指针是藏着的，也算）：最近 timing.hoverHold 秒内动过
        if let t = canvasInteracted[id], CACurrentMediaTime() - t < timing.hoverHold { return true }
        if st.userSelected && !st.isActed { return true }
        return noteEditing == id || notes.contains { $0.id == id }
    }

    /// 指针停在卡上算不算在操作：随航点完指针就停在那儿（触摸时指针是藏着的）、指针放着不动超过 2 秒，都不挡更新
    func hoverHolds(_ id: String) -> Bool {
        guard !Self.pointerHiddenByTouch() else { return false }
        let now = CACurrentMediaTime()
        let over = rail.view(for: id)?.hovering == true || (hoverLeft[id].map { now - $0 < 1.0 } ?? false)
        guard over, let moved = hoverMoved[id] else { return false }
        return now - moved < timing.hoverHold
    }

    /// 正露在眼前：卡片栏显示着、它在滚动区里露出来（≥ 60pt 或它的 60%）、没收成一行、不在一摞下面
    func isOnScreen(_ id: String) -> Bool {
        guard window.isVisible, !isClosing, let s = rail.shown(id) else { return false }
        return s.visible && !s.collapsed
    }

    /// 新到一张：有没有在翻卡片栏（3 秒内滚过）→ 底边记一条「新到 N 条」，不抢滚动；没有 → 滚过去给你看（一阵里只滚一次），
    /// 摞起时结果卡放到最上面（决策卡不摞）。蓝点：这一轮跑着时到的
    private func liveArrived(_ id: String, in r: AgentShellRound) {
        guard let st = r.states[id], let c = r.cards[id] else { return }
        st.arrivedLive = running
        let now = CACurrentMediaTime()
        if now - lastArrival >= 1.5 { burstRevealed = false; burstTopSet = false }
        lastArrival = now
        if now - rail.lastUserScroll < 3 {
            addNotice(id, line: (c.isDecision ? "要你拍板：" : "") + Self.cardName(c), update: false)
            Log.info("AI 卡片：新到「\(c.title)」，你在翻卡片栏 → 不抢滚动，底边记一条")
            return
        }
        if !burstRevealed { burstRevealed = true; pendingReveal = id }
        if !c.isDecision && !burstTopSet { burstTopSet = true; r.pileTop = id }
    }

    /// 同一个 id 又报了一版：按你对旧版做到哪一步了换（照稿里 lvUpd）。返回新版落在哪张卡上（拍过板的是新的更正卡）
    private func liveUpdate(_ c: AICard, in r: AgentShellRound) -> String {
        let id = c.id
        guard let old = r.cards[id], let st = r.states[id] else { return id }
        if st.pendingCard == c { return id }                    // 挂着的那版原样又报一遍
        if st.ignored && !old.isDecision && st.dropped == nil && !st.stale {
            // 你关掉了的结果卡 Agent 又报上来（原样或更新了）：当新到的一张重新出来
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            swapIn(c, st, in: r, mark: false)
            liveArrived(id, in: r)
            Log.info("AI 卡片：关掉了的「\(c.title)」Agent 又报上来 → 重新摆出来")
            return id
        }
        if old == c && st.dropped == nil {
            // 现在这版原样又报一遍：没变；挂着的新版作废（Agent 改回来了）
            st.pendingCard = nil
            st.pendingChanges = []
            // 你在对话里说过话、这张不再催了，Agent 又把它原样报了一遍 = 这件事还没定，还要你拍板：重新算等你
            if st.talked {
                st.talked = false
                Log.info("AI 卡片：「\(c.title)」Agent 又报了一遍 → 还没定，重新等你拍板")
            }
            return id
        }
        if st.dropped != nil && !st.stale {
            // 撤回了的又报上来：当新到的一张重新出来
            st.dropped = nil
            st.removed = false
            st.pendingDrop = nil
            swapIn(c, st, in: r, mark: false)
            liveArrived(id, in: r)
            return id
        }
        let state = liveState(id, in: r)
        // 从记录重新打开、一轮一轮放回时：你在卡上点的按钮要到进下一轮之前才放回去，这一版到的时候当时是不是已经拍过板、出了更正卡，问记录
        let recorded = state == .acted ? nil : replayFix?(id, st, r)
        if state == .acted || recorded != nil {
            // 拍过板：不改历史 —— 旧的标「已过时」，后面追加一张更正卡（Agent 忘了写 replaces 也这样）
            st.stale = true
            st.pendingCard = nil
            st.pendingChanges = []
            st.pendingDrop = nil
            var fix = c
            fix.id = recorded ?? AICardReplay.fixID(id, taken: { r.cards[$0] != nil })
            fix.replaces = id
            st.fixedBy = (fix.id, st.puts)       // 记进对话记录：重新打开时重放到这里照样出更正卡
            r.alias[id] = fix.id
            r.order.append(fix.id)
            r.states[fix.id] = AICardState()
            r.states[fix.id]?.updatedAt = cardClock ?? Date()
            // 更正卡也翻得回去：拍板时那一版（和它之前的几版）记在它的历史里
            r.states[fix.id]?.history = st.history
            r.states[fix.id]?.archive(old, at: st.updatedAt)
            r.cards[fix.id] = fix
            Log.info("AI 卡片：「\(old.title)」\(recorded != nil ? "当时已经拍过板（照记录）" : "你已经拍过板") → 不改历史，旧的标「已过时」，追加一张更正卡")
            liveArrived(fix.id, in: r)
            return fix.id
        }
        switch state {
        case .acted:
            break       // 上面出了更正卡
        case .touch:
            // 正在操作：不在手指底下换，顶上一条「有更新 · 换上」
            st.pendingCard = c
            st.pendingChanges = c.changes(from: old)
            st.pendingDrop = nil
            ensureLiveTimer()
            Log.info("AI 卡片：「\(old.title)」你正在操作 → 先不换，顶上一条「有更新 · 换上」")
        case .seen:
            // 看过：原地换掉，亮一下，标「刚更新」；滚在外面 / 收成一行 / 摞在下面 → 底边记一条「更新了 1 张」
            let shown = isOnScreen(id)
            swapIn(c, st, in: r, mark: true)
            if !shown { addNotice(id, line: Self.cardName(c), update: true) }
        case .new:
            // 没看过：正露在眼前的也亮一下、标「刚更新」（回执里还是没看过）；不在眼前的悄悄换
            swapIn(c, st, in: r, mark: isOnScreen(id))
        }
        return id
    }

    /// 换上新版：版本 +1；mark = 亮一下（等它露出来）+「刚更新 · 改了啥」
    private func swapIn(_ c: AICard, _ st: AICardState, in r: AgentShellRound, mark: Bool, changes: [(key: String, old: String, new: String)]? = nil) {
        let old = r.cards[c.id]
        if let old, old != c { st.archive(old, at: st.updatedAt) }     // 旧的这版留着，卡片底下翻得回去
        r.cards[c.id] = c
        st.version += 1
        st.talked = false            // 换了新版：重新等你拍板
        st.updatedAt = cardClock ?? Date()
        st.pendingCard = nil
        st.pendingChanges = []
        st.recheck = false
        if mark {
            st.changes = changes ?? old.map { c.changes(from: $0) } ?? []
            flashPending.insert(c.id)
        } else {
            st.changes = []
        }
    }

    /// 撤回一张（照稿里 lvDrop）：拍过板 → 留着标「已过时」（Agent 会另报一张说明）；在操作 → 顶上「这张撤回了 · 收起」；
    /// 看过或正露在眼前 → 收进「用过的」：撤回了 · 原因；没看过也不在眼前 → 直接拿掉
    private func liveDrop(_ id: String, _ st: AICardState, why: String, in r: AgentShellRound) {
        guard st.dropped == nil else { return }
        switch liveState(id, in: r) {
        case .acted:
            if !st.stale { st.stale = true; st.staleNote = why }
            st.pendingCard = nil
            st.pendingDrop = nil
        case .touch:
            st.pendingDrop = why
            st.pendingCard = nil
            st.pendingChanges = []
            ensureLiveTimer()
        case .seen:
            st.dropped = why
        case .new:
            st.dropped = why
            // 卡片夹里哪张都不凭空消失：没看过就撤回的也留在「已完成 · 撤回的」
            st.removed = !folderMode && !isOnScreen(id)
        }
        notices.removeAll { $0.id == id }
        flashPending.remove(id)
        Log.info("AI 卡片：撤回「\(r.cards[id]?.title ?? id)」→ \(st.stale ? "拍过板，标已过时" : st.pendingDrop != nil ? "你正在看，顶上提示" : st.removed ? "没看过，直接拿掉" : "收进「用过的」")")
    }

    /// 挂着的新版 / 撤回换上去：点了「换上」/「收起」、按了旧版的按钮、或者你不操作了
    private func applyPending(_ id: String, in r: AgentShellRound, seen: Bool) {
        guard let st = r.states[id] else { return }
        if let why = st.pendingDrop {
            st.pendingDrop = nil
            st.dropped = why
            notices.removeAll { $0.id == id }
        } else if let c = st.pendingCard {
            swapIn(c, st, in: r, mark: true, changes: st.pendingChanges)
            if seen { st.markSeen() }
        }
    }

    /// 换轮之前：上一轮还挂着的新版直接换上、撤回直接收起（不亮）
    private func settlePending(_ r: AgentShellRound) {
        for (id, st) in r.states where st.hasPending {
            if let why = st.pendingDrop {
                st.dropped = why
            } else if let c = st.pendingCard {
                if let old = r.cards[id], old != c { st.archive(old, at: st.updatedAt) }
                r.cards[id] = c
                st.version += 1
                st.updatedAt = cardClock ?? Date()
                st.changes = []
            }
            st.pendingDrop = nil
            st.pendingCard = nil
            st.pendingChanges = []
        }
    }

    private func resetLive() {
        notices.removeAll()
        pendingReveal = nil
        flashPending.removeAll()
        hoverLeft.removeAll()
        hoverMoved.removeAll()
        canvasInteracted.removeAll()
        lastArrival = -10
    }

    private func ensureLiveTimer() {
        guard liveTimer == nil, !isClosing else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.liveTick() }
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    /// 挂着「有更新 · 换上」的卡：你松手（指针离开 1 秒、选项收起、引用发出去）了就换上
    private func liveTick() {
        let r = current
        var changed = false
        for id in r.allIDs + r.permIDs {
            guard let st = r.states[id], st.hasPending, !isOperated(id, st) else { continue }
            Log.info("AI 卡片：「\(r.cards[id]?.title ?? id)」你不操作了 → 换上挂着的\(st.pendingDrop != nil ? "撤回" : "新版")")
            applyPending(id, in: r, seen: false)
            changed = true
        }
        if !r.states.values.contains(where: { $0.hasPending }) {
            liveTimer?.invalidate()
            liveTimer = nil
        }
        if changed { notifyStateChanged(); flush(animated: true) }
    }

    private func addNotice(_ id: String, line: String, update: Bool) {
        notices.removeAll { $0.id == id }
        notices.append((id, line, update))
    }

    /// 已经露出来的、不在了的从底边那条里去掉；返回有没有变
    @discardableResult
    private func pruneNotices() -> Bool {
        let r = current
        let n0 = notices.count
        notices.removeAll { n in
            guard let st = r.states[n.id], st.dropped == nil, !st.stale else { return true }
            return isOnScreen(n.id)
        }
        return notices.count != n0
    }

    /// 你滚了卡片栏：滚的时候露出来的卡算看过；底边那条里滚到了的去掉；该亮的亮
    private func userScrolled() {
        let r = current
        var changed = false
        for id in r.allIDs + r.permIDs {
            guard let st = r.states[id], st.dropped == nil, st.seenVersion < st.version, isOnScreen(id) else { continue }
            st.markSeen()
            changed = true
        }
        if pruneNotices() { changed = true }
        checkFlashes()
        if changed { notifyStateChanged(); scheduleFlush() }
    }

    /// 滚动位置变了（程序滚的也算）
    private func railScrolled() {
        checkFlashes()
        if pruneNotices() { scheduleFlush(); return }
        // 底边那条的箭头跟着变方向（第一张从下面滚到了上面）
        if let first = notices.first, let shown = rail.notice.model, rail.shown(first.id)?.above ?? shown.up != shown.up { scheduleFlush() }
    }

    /// 换了内容的卡露出来了就亮一下（减弱动态效果时不亮，照样记）
    private func checkFlashes() {
        for id in flashPending where isOnScreen(id) {
            flashPending.remove(id)
            flashLog.append(id)
            if !AgentShellStyle.reduceMotion { rail.flash(id) }
        }
    }

    /// 带你去看某一张（底边那条、进度里那件）：收成一行的展开、摞在下面的翻上来、用过的点开，滚过去、亮一下，算看过
    func revealCard(_ id: String) {
        let r = current
        if folderMode {
            guard r.states[id] != nil else { return }
            openInFolder(id)
            return
        }
        guard let st = r.states[id], let c = r.cards[id], !st.removed else { return }
        if r.deckRows.contains(where: { $0.id == id }) {
            // 在「处理过」里：点开那一行看原卡
            r.openRow = id
            pendingReveal = nil
        } else if st.dropped != nil || st.stale || (c.isDecision && st.usedAt != nil) {
            if st.dropped == nil { r.openUsed = id }
        } else if r.deckOn, let i = r.deckQueue.firstIndex(of: id), r.deckQueue.count >= 2, !r.deckSpread {
            // 压在一摞下面：翻到最上面
            if i > 0 { r.deckQueue.remove(at: i); r.deckQueue.insert(id, at: 0) }
            flashPending.insert(id)
            pendingReveal = id
        } else {
            let n = r.allIDs.filter { r.cards[$0]?.isDecision == false && r.states[$0]?.dropped == nil && r.states[$0]?.stale == false }.count
            let mode = railMode(r, results: n)
            if !c.isDecision && mode == .rows { st.expanded = true } else { st.collapsed = false }
            if !c.isDecision && mode == .pile { r.pileTop = id }
            flashPending.insert(id)
            pendingReveal = id
        }
        notices.removeAll { $0.id == id }
        if st.markSeen() { notifyStateChanged() }
        flush(animated: true)
    }

    /// 点了过程块里计划的第 i 件
    private func planChipTapped(_ i: Int) {
        let r = current
        guard r.cardPlan.indices.contains(i) else { return }
        let id = r.resolve(r.cardPlan[i].id)
        guard r.cards[id] != nil else { return }      // 还在做，做完就出来
        revealCard(id)
    }

    /// 排完位置：滚到要看的那张、露出来的亮一下、滚到了的从底边那条去掉
    private func finishLiveLayout(animated: Bool) {
        if let id = pendingReveal {
            pendingReveal = nil
            revealLog.append(id)
            rail.reveal(id, animated: animated)
        }
        checkFlashes()
        if pruneNotices() { scheduleFlush() }
    }

    /// 底边那条、提示里叫它什么
    private static func cardName(_ c: AICard) -> String { c.title.isEmpty ? "一张卡" : c.title }

    // MARK: 卡片按钮

    private func railEvent(_ e: AgentRailEvent) {
        let r = current
        switch e {
        case .heightChanged, .hover, .pointerMoved, .canvas: break
        default: touched()          // 卡片上的按钮、滚动、点了一下……都算碰了一下
        }
        switch e {
        case .action(let id, let key, let a):
            cardAction(id, key: key, action: a)
        case .folder(let fe):
            switch fe {
            case .tab(let t):
                r.folderTab = t
                flush(animated: true)
            case .pick(let id):
                // 再点正读的那一行 = 收起
                if folderReading == id { closeFolderReading() } else { openInFolder(id) }
            case .close:
                closeFolderReading()
            }
        case .select(let id, let i):
            guard let st = r.states[id] else { return }
            st.selected = i
            // 自己点开了一个选项（还没执行）= 在操作：这时报上来的新版先不换
            st.userSelected = i >= 0
            st.markSeen()
            flush(animated: true)
        case .reopen(let id):
            guard let st = r.states[id] else { return }
            st.markSeen()
            st.picked = nil
            st.done.removeAll()
            st.usedAt = nil
            st.usedLine = nil
            st.selected = nil
            if r.openUsed == id { r.openUsed = nil }
            notifyStateChanged()
            flush(animated: true)
        case .noneHint(let id):
            annotate(id)
        case .toggleCollapse(let id):
            guard let st = r.states[id], let c = r.cards[id] else { return }
            // 「收起」模式下的结果卡：点一行展开这一张（再点收回）；其它照常单张收起 / 展开
            let n = r.allIDs.filter { r.cards[$0]?.isDecision == false && r.states[$0]?.dropped == nil && r.states[$0]?.stale == false }.count
            let rows = !c.isDecision && railMode(r, results: n) == .rows
            if rows { st.expanded.toggle() } else { st.collapsed.toggle() }
            // 展开了收成一行的那张 = 看过（收起不算）
            if rows ? st.expanded : !st.collapsed { st.markSeen() }
            flush(animated: true)
        case .tone(let id, let i):
            r.states[id]?.tone = i
            r.states[id]?.markSeen()
            flush(animated: true)
        case .longPress(let id):
            annotate(id)
        case .openUsed(let id):
            r.openUsed = r.openUsed == id ? nil : id
            flush(animated: true)
        case .heightChanged:
            scheduleFlush(animated: true)
        case .mode(let m):
            // 换排法：摊开 = 每张都展开；收起 = 结果卡都收成一行（决策卡照样开着）；摞起 = 结果卡摞成一摞
            r.railMode = m
            for id in r.allIDs + r.permIDs {
                guard let st = r.states[id] else { continue }
                if m == .list { st.collapsed = false }
                if m == .rows { st.expanded = false }
            }
            Log.info("AI 卡片：卡片栏换成「\(m.title)」")
            flush(animated: true)
        case .pileMove(let d):
            let ids = railModel().results.map(\.id)
            let i = ids.firstIndex(of: r.pileTop ?? "") ?? 0
            let j = min(max(0, i + d), ids.count - 1)
            guard ids.indices.contains(j), j != i else { return }
            flipPile(to: ids[j])
        case .pilePick(let id):
            guard id != r.pileTop else { return }
            flipPile(to: id)
        case .touched(let id):
            // 点了这张（卡片上任何地方）= 看过
            guard let st = r.states[id] else { return }
            let had = notices.count
            notices.removeAll { $0.id == id }
            if st.markSeen() { notifyStateChanged(); flush(animated: true) } else if notices.count != had { scheduleFlush() }
        case .hover(let id, let inside):
            let now = CACurrentMediaTime()
            hoverMoved[id] = now        // 进来、出去都是指针动了
            if !inside { hoverLeft[id] = now }
            if r.states[id]?.hasPending == true { ensureLiveTimer() }
        case .pointerMoved(let id):
            hoverMoved[id] = CACurrentMediaTime()
        case .fix(let id), .deckFix(let id):
            // 「改一下」：在卡片下面写标注，下次发话一起带上
            annotate(id)
        case .note(let id, let ev):
            noteEvent(id, ev)
        case .deckSpread(let on):
            guard r.deckOn else { return }
            r.deckSpread = on && r.deckQueue.count >= 2
            Log.info("AI 卡片：一摞\(r.deckSpread ? "摊开" : "叠回去")")
            flush(animated: true)
        case .deckLater:
            deckLater()
        case .deckIgnore:
            if let top = r.deckQueue.first { ignore(top) }
        case .ignore(let id):
            ignore(id)
        case .deckUndo(let id):
            deckUndo(id)
        case .deckRetry(let id):
            if let h = handoffs.values.first(where: { $0.row?.id == id && $0.phase == .failed }) { manualRetry(h) }
        case .deckRow(let id):
            r.openRow = r.openRow == id ? nil : id
            if r.openRow != nil { r.states[id]?.markSeen() }
            flush(animated: true)
        case .applyPending(let id):
            applyPending(id, in: r, seen: true)
            notifyStateChanged()
            flush(animated: true)
        case .userScrolled:
            userScrolled()
        case .noticeTap:
            guard let n = notices.first else { return }
            notices.removeFirst()
            revealCard(n.id)
        case .bringBack:
            // 拿回来的排在这一轮的卡后面：带你去看第一张（摞起时翻到它）
            if let first = bringBack(leftBehindIDs).first { revealCard(first) }
        case .canvas(let id, let ev):
            canvasEvent(id, ev)
        }
    }

    /// 一摞里翻到某张：它就算看过了
    private func flipPile(to id: String) {
        let r = current
        r.pileTop = id
        r.states[id]?.markSeen()
        notices.removeAll { $0.id == id }
        flush(animated: true)
    }

    // MARK: 卡片标注（长按 / 「说一下」/「改一下」/「都不合适？」：在卡片下面写，下次发话一起带上）

    /// 在这张卡下面开标注输入框（已经写过的接着改）；别的卡开着的输入框先记下
    func annotate(_ id: String) {
        guard !isClosing, let c = current.cards[id] else { return }
        current.states[id]?.markSeen()
        if editingIndex != nil { endEdit(restoreDraft: true) }
        if let open = noteEditing, open != id { finishNote(open) }
        touched()
        if let i = notes.firstIndex(where: { $0.id == id }) {
            noteBefore = notes[i].text
        } else {
            notes.append((id, c.title.isEmpty ? "这张卡" : c.title, ""))
            noteBefore = nil
        }
        noteEditing = id
        Log.info("AI 卡片：在「\(c.title)」下面写标注")
        refreshCapsule()
        flush(animated: true)
        rail.focusNote(id)
        // 刚排进来的那一块：窗口这一拍才排好位置，下一拍再拿一次键盘（第一次拿到了就什么也不变）
        DispatchQueue.main.async { [weak self] in
            guard let self, self.noteEditing == id, !self.rail.isEditingNote else { return }
            self.rail.focusNote(id)
        }
    }

    private func noteEvent(_ id: String, _ ev: AgentNoteEvent) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        touched()
        switch ev {
        case .changed(let t):
            notes[i].text = t
            refreshCapsule()
        case .commit(let t):
            notes[i].text = t
            finishNote(id)
            // 回车记下了：接着在输入胶囊里补一句（或者再去标注别的卡）
            capsule.focus()
        case .edit:
            annotate(id)
        case .remove:
            notes.remove(at: i)
            if noteEditing == id { noteEditing = nil; noteBefore = nil }
            Log.info("AI 卡片：去掉了一条标注（还有 \(notes.count) 条）")
            refreshCapsule()
            flush(animated: true)
        case .height:
            scheduleFlush(animated: true)
        }
    }

    /// 写完这一条（回车、去写别的卡）：没写字的拿掉
    private func finishNote(_ id: String) {
        if noteEditing == id { noteEditing = nil; noteBefore = nil }
        if let i = notes.firstIndex(where: { $0.id == id }), notes[i].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes.remove(at: i)
        } else if let n = notes.first(where: { $0.id == id }) {
            Log.info("AI 卡片：「\(n.title)」的标注记下了（\(n.text.count) 字；一共 \(filledNotes.count) 条，下次发话一起带上）")
        }
        refreshCapsule()
        flush(animated: true)
    }

    /// Esc：不写了 —— 改的是记下过的就回到原来的字，新开的就拿掉
    private func cancelNote(_ id: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { noteEditing = nil; return }
        if let before = noteBefore, !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notes[i].text = before
        } else {
            notes.remove(at: i)
        }
        noteEditing = nil
        noteBefore = nil
        refreshCapsule()
        flush(animated: true)
        capsule.focus()
    }

    /// 输入胶囊小标签上的 ✕ / Esc：标注全去掉
    private func clearNotes() {
        guard !notes.isEmpty else { return }
        notes.removeAll()
        noteEditing = nil
        noteBefore = nil
        Log.info("AI 卡片：标注全去掉了")
        refreshCapsule()
        flush(animated: true)
    }

    /// 发话之前（打字、语音、长按接进来的都走这里，见 AgentConversations.say）：写了的标注变成「标注「标题」：…」几行（接在那句后面一起发），
    /// 然后清掉；没有标注是 nil。隐藏前缀里的 id 由 hiddenContext 写
    func takeNoteLines() -> String? {
        let list = filledNotes
        guard !list.isEmpty else { return nil }
        notes.removeAll()
        noteEditing = nil
        noteBefore = nil
        sentNotes = list.map { ($0.id, $0.title) }
        Log.info("AI 卡片：\(list.count) 条标注跟这句一起发（\(list.map(\.title).joined(separator: "、"))）")
        refreshCapsule()
        flush(animated: true)
        return list.map { "标注「\($0.title)」：" + $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
    }


    /// 卡片栏里的标注（正在写的那条没写字也排出来：输入框要露着）
    private var railNotes: [AgentRailNote] {
        notes.compactMap { n in
            let editing = noteEditing == n.id
            guard editing || !n.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return AgentRailNote(id: n.id, title: n.title, text: n.text, editing: editing)
        }
    }

    /// deck = false：不进一摞的 5 秒撤销期，和单张卡上点的一样马上交出去（设置页在后台点的：页面上没有一摞，撤销看不见；
    /// 只有一件时一摞交出去的也是同一句 actionMessage）
    func cardAction(_ id: String, key: String, action a: AICardAction, deck: Bool = true) {
        let r = current
        guard let card = r.cards[id], let st = r.states[id] else { return }
        // 插进去以后 TapKite 加的「撤销」：恢复插入前的文本（不算拍板，不走下面那些规矩）
        if a.tapkite == .undo { undoInsert(id, key: key); return }
        // 忽略了的只是收起来：在「用过的」里点开又按了按钮 = 改主意了，放回要你拍板的那块、照常办
        if st.ignored, !st.stale, st.dropped == nil, a.kind != .open, a.kind != .copy {
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            Log.info("AI 卡片：「\(card.title)」忽略过，又点了「\(a.title)」→ 不算忽略了，照常办")
        }
        // 用过的决策卡（飞走之前那 0.4 秒）、一摞里刚拍了板还没翻走的，不再响应，除了打开 / 复制
        if st.usedAt != nil, a.kind != .open, a.kind != .copy { return }
        if st.deckPending != nil, a.kind != .open, a.kind != .copy { return }
        // 你按的是旧版本的按钮（新版挂在顶上还没换）：先换上新版、把改了啥摊开，请你再按一次；撤回了的不再执行
        if st.pendingCard != nil {
            applyPending(id, in: r, seen: true)
            st.recheck = true
            Log.info("AI 卡片：「\(card.title)」按的是旧版本的按钮 → 先换上新版，再按一次才执行")
            notifyStateChanged()
            flush(animated: true)
            return
        }
        if st.pendingDrop != nil {
            applyPending(id, in: r, seen: true)
            Log.info("AI 卡片：「\(card.title)」已经撤回了 → 收起，不执行")
            notifyStateChanged()
            flush(animated: true)
            return
        }
        st.recheck = false
        if a.kind != .open && a.kind != .copy { st.userSelected = false }
        st.markSeen()
        // 自动重试用完了、点了琥珀的「重试」：先问 Agent 做了没有（不会做两遍）
        if st.failedKey == key, let h = handoffs[AICardProtocol.statusTarget(cardId: id, key: key)], h.phase == .failed {
            manualRetry(h)
            return
        }
        // Agent 回报没带是哪个按钮时算到最近按的那个头上：只是去看的（打开、复制）不算
        if !AICardSet.looksOnly(a) { lastPressed[id] = key }
        if st.failedKey == key { st.failed = nil; st.failedKey = nil; st.retried = 0 }
        let picks = key.hasPrefix("o")
        let toAgent = a.kind == .agent || (a.kind == .allow && !r.permIDs.contains(id))
        // 一摞：会用完这张的按钮（交回 Agent / 本地记一笔）先待发 5 秒能撤销，0.3 秒后翻到下一张；复制、打开照常
        if deck, r.deckOn, r.deckQueue.contains(id), card.usesUp(key, a), toAgent || a.kind == .local || (a.kind == .deny && !r.permIDs.contains(id)) {
            guard !toAgent || onCardAction != nil else {
                st.failed = "还没连上 Agent，稍后再点"
                st.failedKey = key
                flush(animated: true)
                return
            }
            deckAct(r, id, key: key, action: a)
            return
        }
        switch a.kind {
        case .agent:
            guard onCardAction != nil else {
                st.failed = "还没连上 Agent，稍后再点"
                st.failedKey = key
                flush(animated: true)
                return
            }
            st.busy.insert(key)
            if picks, let p = Self.optionPair(key) { st.picked = p; st.selected = p.option }
            if !key.hasPrefix("r") { st.failed = nil; st.failedKey = nil; st.retried = 0; st.retryNote = nil }   // 换了个按钮再交：之前那次的失败不再挂着
            r.actionDone = a.done
            r.actionReply = nil
            handOff(id, key: key, action: a, row: nil)
            Log.info("AI 卡片：「\(card.title)」点了「\(a.title)」→ 交回 Agent")
            send(AICardProtocol.actionMessage(card: card, key: key, action: a, extra: toneExtra(card, st)), label: Self.actionLabel(card, a))
        case .open:
            open(a, card: id, key: key)
        case .copy:
            Self.copy(a.text ?? card.draftText(tone: st.tone))       // 草稿卡复制的是现在选中的语气那段
            st.done.insert(key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak st] in
                guard let st, st.done.contains(key) else { return }
                st.done.remove(key)
                self?.scheduleFlush()
            }
        case .insert:
            insertDraft(id, key: key, action: a, card: card, st: st)
        case .local:
            st.done.insert(key)
            if picks, let p = Self.optionPair(key) { st.picked = p }
        case .edit:
            annotate(id)
            return
        case .allow, .deny:
            st.done.insert(key)
            if r.permIDs.contains(id) {
                resolvePermission(id, optionId: a.optionId, line: a.title)
            } else if a.kind == .allow, onCardAction != nil {
                // Agent 自己报的确认卡：允许 = 交回 Agent 去做
                st.busy.insert(key)
                st.done.remove(key)
                r.actionDone = a.done
                handOff(id, key: key, action: a, row: nil)
                send(AICardProtocol.actionMessage(card: card, key: key, action: a), label: Self.actionLabel(card, a))
            }
            // 不同意：只在本地记一笔，下一轮账本里告诉 Agent
        }
        if card.usesUp(key, a), st.usedAt == nil {
            st.usedAt = Date()
            st.usedLine = st.usedLine ?? usedLine(card, key: key, action: a)
            DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
        }
        notifyStateChanged()
        flush(animated: true)
    }

    /// 发一条隐藏消息交回 Agent（新的一段：Agent 回的那句不当结论）
    private func send(_ msg: String, label: String? = nil) {
        guard let out = onCardAction else { return }
        if !running, let label {
            // 没在跑的时候在卡片上点了按钮：马上另开一轮 —— 上一条回答进「往前 N 轮」（不再留在眼前，像是还没开始做），
            // 新一轮的问题是「在卡片「…」上点了「…」」（问题胶囊里看得到是哪张卡，回答的位置不再重复卡片内容）；Agent 的回答、过程照常算这一轮的
            startRound(label, byUser: false)
            actionRoundQuestion = label
        } else {
            startSegment(.cardAction(idle: !running))
            current.segments[current.segments.count - 1].label = label
        }
        sentLog.append(msg)
        out(msg)
    }

    // MARK: 插入到发起时的输入框（阶段 5b，审阅页 #insert）

    /// 「插入到 <App>」：当前选中语气的那段插回发起对话时的输入框（onInsert；Coordinator 接到 VoiceTyping）。
    /// 插进去了 → 按钮「✓ 已插入到 <App>」、旁边「撤销」；没插成 → 复制，按钮上「已复制，没找到能插入的地方」一会儿；
    /// 没有发起时的输入框（按钮写「复制」）/ 没接 onInsert → 照复制办
    private func insertDraft(_ id: String, key: String, action a: AICardAction, card: AICard, st: AICardState) {
        let text = a.text ?? card.draftText(tone: st.tone)
        guard insertTarget != nil, let hook = onInsert else {
            Self.copy(text)
            st.done.insert(key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak st] in
                guard let st, st.done.contains(key), st.inserted == nil else { return }
                st.done.remove(key)
                self?.scheduleFlush()
            }
            return
        }
        st.busy.insert(key)
        st.inserted = nil
        st.failed = nil
        st.failedKey = nil
        Log.info("AI 卡片：「\(card.title)」点了「\(a.title)」→ 插回发起时的输入框（\(text.count) 字）")
        flyInsert(id)
        hook(text) { [weak self, weak st] outcome in
            guard let self, let st, !self.isClosing else { return }
            st.busy.remove(key)
            switch outcome {
            case .inserted(let app, let elsewhere, let undo):
                st.done.insert(key)
                st.inserted = AICardInserted(key: key, line: elsewhere ? "已插入到 \(app) 现在的输入框" : "已插入到 \(app)", undoable: true)
                self.insertUndos[id] = undo
                Log.info("AI 卡片：「\(card.title)」插进去了（\(elsewhere ? "原来的输入框不在了，插到 \(app) 现在聚焦的输入框" : app)）")
            case .copied(let why):
                Self.copy(text)
                st.done.insert(key)
                let line = "已复制，" + (why ?? "没找到能插入的地方")
                st.inserted = AICardInserted(key: key, line: line, undoable: false)
                Log.info("AI 卡片：「\(card.title)」没插进去 → \(line)")
                DispatchQueue.main.asyncAfter(deadline: .now() + self.timing.insertNote) { [weak self, weak st] in
                    guard let self, let st, st.inserted?.line == line, st.inserted?.undoable == false else { return }
                    st.inserted = nil
                    st.done.remove(key)
                    self.refreshInsertActions([id])
                    self.flush(animated: true)
                }
            }
            self.refreshInsertActions([id])
            self.notifyStateChanged()
            self.flush(animated: true)
        }
    }

    /// 「撤销」：恢复插入前的文本（做不到就 ⌘Z，见 AgentInsertFlow.undo）；成了回到「插入到 <App>」+「复制」，没成按钮琥珀「重试」
    private func undoInsert(_ id: String, key: String) {
        guard let st = current.states[id] ?? rounds.last(where: { $0.states[id] != nil })?.states[id],
              let ins = st.inserted, ins.undoable, st.busy.isEmpty else { return }
        st.markSeen()
        let finish = { [weak self, weak st] (ok: Bool) in
            guard let self, let st, !self.isClosing else { return }
            st.busy.remove(key)
            if ok {
                st.done.remove(ins.key)
                st.inserted = nil
                st.failed = nil
                st.failedKey = nil
                self.insertUndos[id] = nil
                Log.info("AI 卡片：撤销了插入")
            } else {
                st.failed = "没能撤销"
                st.failedKey = key
                Log.info("AI 卡片：撤销插入没成")
            }
            self.refreshInsertActions([id])
            self.notifyStateChanged()
            self.flush(animated: true)
        }
        st.failed = nil
        st.failedKey = nil
        guard let undo = insertUndos[id] else { finish(false); return }
        st.busy.insert(key)
        flush(animated: true)
        undo { ok in finish(ok) }
    }

    /// 发起时的输入框换了：每张卡上的插入 / 复制按钮重算
    private func insertTargetChanged() {
        refreshInsertActions()
        scheduleFlush(animated: true)
    }

    /// 草稿卡上 TapKite 加的按钮按现在的输入框、插过没有重算（ids = nil：全部；带过来的卡在每一轮里都改）
    private func refreshInsertActions(_ ids: Set<String>? = nil) {
        let app = insertTarget?.app
        for r in rounds {
            for (id, c) in r.cards where ids?.contains(id) ?? true {
                let st = r.states[id]
                r.cards[id] = c.withInsertActions(target: app, inserted: st?.inserted)
                if let p = st?.pendingCard { st?.pendingCard = p.withInsertActions(target: app, inserted: st?.inserted) }
            }
        }
    }

    /// 插入的那段沿弧线飞向原来的输入框（知道它在哪、草稿卡露着的时候；减弱动态效果时不飞）
    private func flyInsert(_ id: String) {
        guard !AgentShellStyle.reduceMotion, let to = insertTarget?.frame, to.width > 2, to.height > 2,
              let v = rail.view(for: id), v.window?.isVisible == true, let w = v.window else { return }
        let from = ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
        guard from.width > 0, from.height > 0 else { return }
        // 落点：输入框里靠左上的一小块（文字落进去的地方），按卡片的比例缩小，不是整个框
        let lw = max(24, min(to.width - 16, from.width * 0.5))
        let land = CGRect(x: to.minX + 8, y: to.minY + 4, width: lw, height: lw * from.height / from.width)
        AgentShelfFlight.fly(from: from, to: land, image: v.snapshotImage(), toImage: nil, duration: AIMotion.flight, arc: true) {}
    }

    /// 结论行的「插入到 <App>」：这一轮做完了、有字、这一轮没有草稿卡、问的是写作类要求、发起时在输入框上（精简卡不给）
    private func canInsertAnswer(_ r: AgentShellRound) -> Bool {
        guard insertTarget != nil, !running, !compact, r === current,
              !r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.isWritingRequest(r.question) else { return false }
        return !r.order.contains { r.cards[$0]?.type == .draft }
    }

    private func answerInsertLook(_ r: AgentShellRound) -> AgentAnswerInsert? {
        guard !compact else { return nil }
        if let s = r.answerInsert { return s.look }
        guard canInsertAnswer(r), let app = insertTarget?.app else { return nil }
        return .ready("插入到 " + app)
    }

    /// 结论行点了「插入到 <App>」：整段回答（去掉 Markdown 记号）当草稿插回去
    private func insertAnswer() {
        let r = current
        if let s = r.answerInsert, case .note = s.look { r.answerInsert = nil }
        guard r.answerInsert == nil, canInsertAnswer(r) else { return }
        // 渲染后的字（行内的 ** ` 这些记号都去掉了；plain 只去了块级的）
        let text = AnswerMarkdown.flattened(AnswerMarkdown.render(r.conclusion).text).replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hook = onInsert else {
            Self.copy(text)
            conclusion.copyButton.flash("已复制")
            return
        }
        let state = AgentAnswerInsertState(.busy("插入中…"))
        r.answerInsert = state
        Log.info("AI 卡片：写作类要求、没有草稿卡 → 整段回答插回发起时的输入框（\(text.count) 字）")
        flush(animated: true)
        hook(text) { [weak self, weak r] outcome in
            guard let self, let r, r.answerInsert === state, !self.isClosing else { return }
            switch outcome {
            case .inserted(let app, let elsewhere, let undo):
                state.look = .inserted(elsewhere ? "已插入到 \(app) 现在的输入框" : "已插入到 \(app)")
                state.undo = undo
            case .copied(let why):
                Self.copy(text)
                state.look = .note("已复制，" + (why ?? "没找到能插入的地方"))
                DispatchQueue.main.asyncAfter(deadline: .now() + self.timing.insertNote) { [weak self, weak r] in
                    guard let self, let r, r.answerInsert === state else { return }
                    r.answerInsert = nil
                    self.flush(animated: true)
                }
            }
            self.flush(animated: true)
        }
    }

    private func undoAnswerInsert() {
        let r = current
        guard let state = r.answerInsert, case .inserted(let line) = state.look else { return }
        guard let undo = state.undo else { r.answerInsert = nil; flush(animated: true); return }
        state.look = .busy("撤销中…")
        flush(animated: true)
        undo { [weak self, weak r] ok in
            guard let self, let r, r.answerInsert === state else { return }
            if ok { r.answerInsert = nil } else {
                state.look = .inserted(line)
                self.conclusion.undoButton.flash("没能撤销", color: AgentShellStyle.amber)
            }
            self.flush(animated: true)
        }
    }

    /// 输入胶囊里说的「插进去」「就这么回」：按最近那张草稿卡的插入（这一轮的从后往前，再是带过来的）；没有草稿卡、但结论行能插 → 整段插。
    /// 返回 false = 不是这句话 / 没有能插的（照常发给 Agent）
    func handleLocalCommand(_ text: String) -> Bool {
        guard editingIndex == nil, !isClosing, Self.isInsertCommand(text) else { return false }
        let r = current
        for id in Array(r.order.reversed()) + r.carried {
            guard let c = r.cards[id], c.type == .draft, let st = r.states[id], st.dropped == nil, !st.stale,
                  let hit = Self.keyedActions(c).first(where: { $0.action.kind == .insert && $0.action.tapkite != .undo }) else { continue }
            let (key, a) = hit
            touched()
            if st.inserted?.undoable == true || !st.busy.isEmpty {
                Log.info("AI 卡片：说了「\(text)」→「\(c.title)」已经插过 / 正在插")
                return true
            }
            Log.info("AI 卡片：说了「\(text)」→ 按「\(c.title)」上的「\(a.title)」（本地做，不发给 Agent）")
            cardAction(id, key: key, action: a)
            return true
        }
        if r.answerInsert != nil || canInsertAnswer(r) {
            touched()
            Log.info("AI 卡片：说了「\(text)」→ 结论行的插入（本地做，不发给 Agent）")
            insertAnswer()
            return true
        }
        return false
    }

    /// 「插进去」「就这么回」这类：去掉空白、标点和句末的语气词再比（不是这几句的照常发给 Agent）
    static func isInsertCommand(_ text: String) -> Bool {
        var t = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) }
            .map(String.init).joined()
        while let last = t.last, "吧啊呀哈了嘛呗".contains(last), t.count > 2 { t.removeLast() }
        if t.hasPrefix("帮我") || t.hasPrefix("直接") { t.removeFirst(2) }
        return insertPhrases.contains(t)
    }

    private static let insertPhrases: Set<String> = [
        "插进去", "插进来", "插回去", "插入", "插上", "插上去", "插到输入框", "插到输入框里", "插进输入框", "插进输入框里",
        "就这么回", "就这样回", "就这么回复", "就这样回复", "这么回", "就这么写", "就这样写", "就用这个回", "就这么发",
    ]

    /// 写作类要求（写 / 回 / 起草 / 翻译 / 改写…）：没用草稿卡时整段回答就算草稿（结论行给「插入到 <App>」）。
    /// 「谁写的」「写了什么」「写在哪」这种问写的内容的不算
    static func isWritingRequest(_ q: String) -> Bool {
        let t = q.lowercased()
        if t.range(of: #"写(?![的着了在过])"#, options: .regularExpression) != nil { return true }
        let words = ["回复", "回一下", "回个", "回封", "回条", "回句", "回他", "回她", "回它", "回信", "回邮件", "回消息", "帮我回", "替我回", "怎么回",
                     "起草", "草拟", "拟一", "拟个", "拟封", "翻译", "译成", "译为", "翻成", "改写", "重写", "润色", "缩写", "扩写",
                     "改短", "改简", "措辞"]
        if words.contains(where: { t.contains($0) }) { return true }
        return t.range(of: #"\b(write|reply|respond|draft|translate|rewrite|rephrase|polish|compose)\b"#, options: .regularExpression) != nil
    }

    // MARK: 视图卡的画布（自检交回改、新版先查再换、桥、放大）

    /// 同一张画布卡又报了一版。还没显示过（在自检 / 等改 / 没画成）→ 这是改好的 / 重画的版本：悄悄换上（用户没见过旧的），
    /// 卡片里的画布接着查；显示过的 → 新版先在离屏查，过了才走边做边报（canvasPrechecked）。返回 nil = 不归这里管，照常更新
    private func canvasPut(_ c: AICard, in r: AgentShellRound) -> String? {
        guard let old = r.cards[c.id], let st = r.states[c.id], st.dropped == nil, !st.stale, !st.canvasLimited,
              old.view?.canvas != nil, let nc = c.view?.canvas else {
            canvasPrechecks[c.id] = nil
            return nil
        }
        let previewed = canvasPreviewed?(nc) == true     // Agent 用工具查过这一版
        if st.canvasPassed.isEmpty {
            r.cards[c.id] = c
            if previewed { st.canvasPassed.insert(nc.checkKey) }
            st.canvasNote = nil
            canvasPrechecks[c.id] = nil
            Log.info("AI 卡片：「\(c.title)」画布改好的版本到了 → 换上，接着查")
            return c.id
        }
        // 查过的那一版（只改了按钮、标题之类，或 Agent 自己查过）：照常更新
        if previewed { st.canvasPassed.insert(nc.checkKey) }
        if st.canvasPassed.contains(nc.checkKey) { canvasPrechecks[c.id] = nil; return nil }
        if canvasPrechecks[c.id] == c { return c.id }
        canvasPrechecks[c.id] = c
        let w = rail.canvasView(for: c.id)?.width ?? (AgentRail.width - 32)
        Log.info("AI 卡片：「\(c.title)」画布报了新版 → 先在离屏查一遍，过了再换（旧的照样显示）")
        AICanvasSandbox.check(nc, width: w) { [weak self] report in self?.canvasPrechecked(c, report) }
        return c.id
    }

    /// 新版画布在离屏查完了：过了 → 记成查过、按边做边报的规矩换上（在操作时挂「有更新 · 换上」）；没过 → 交回改（最多 2 轮），
    /// 还不行就留着旧的（账本里说一声）
    private func canvasPrechecked(_ c: AICard, _ report: AICanvasReport) {
        guard !isClosing, canvasPrechecks[c.id] == c, let nc = c.view?.canvas else { return }   // 又来了更新的一版：以那版为准
        canvasPrechecks[c.id] = nil
        guard let r = rounds.last(where: { $0.states[c.id] != nil }), let st = r.states[c.id], st.dropped == nil, !st.stale else { return }
        if report.ok {
            st.canvasPassed.insert(nc.checkKey)
            st.canvasNote = nil
            canvasUpdateRounds[c.id] = nil
            let landed = liveUpdate(c, in: r)
            r.states[landed]?.canvasPassed.insert(nc.checkKey)     // 拍过板的：更正卡用的也是这一版
            Log.info("AI 卡片：「\(c.title)」新版画布查过了 → 换上")
            notifyStateChanged()
            flush(animated: true)
            return
        }
        let n = (canvasUpdateRounds[c.id] ?? 0) + 1
        if n <= 2 {
            canvasUpdateRounds[c.id] = n
            Log.info("AI 卡片：「\(c.title)」新版画布没过自检（\(report.summary)）→ 交回去改，第 \(n) / 2 轮；旧的照样显示")
            sendCanvasFix(AICardProtocol.canvasFixMessage(card: c, report: report.reportText(round: n, of: 2)))
        } else {
            canvasUpdateRounds[c.id] = nil
            st.canvasNote = "新版画布自检 2 轮没过，还显示旧的"
            Log.info("AI 卡片：「\(c.title)」新版画布 2 轮都没过 → 留着旧的")
            notifyStateChanged()
        }
    }

    /// 卡片里画布的事（AICardView.CanvasEvent）
    private func canvasEvent(_ id: String, _ ev: AICardView.CanvasEvent) {
        let r = current
        guard let c = r.cards[id], let st = r.states[id] else { return }
        switch ev {
        case .needsFix(let report, let round):
            guard st.dropped == nil, !st.stale else { return }
            Log.info("AI 卡片：「\(c.title)」画布没过自检（\(report.summary)）→ 交回去改，第 \(round) / 2 轮")
            sendCanvasFix(AICardProtocol.canvasFixMessage(card: c, report: report.reportText(round: round, of: 2)))
        case .retry:
            var why: String?
            if case .failed(let w)? = rail.canvasView(for: id)?.state { why = w }
            st.canvasNote = nil
            Log.info("AI 卡片：「\(c.title)」点了「再画一次」→ 交回 Agent 重画")
            sendCanvasFix(AICardProtocol.canvasRedrawMessage(card: c, reason: why))
            notifyStateChanged()
        case .shown(let spec):
            st.canvasPassed.insert(spec.checkKey)
            st.canvasNote = nil
        case .failed(let why):
            st.canvasNote = "画布没画成"
            Log.info("AI 卡片：「\(c.title)」画布没画成（\(why)）")
            notifyStateChanged()
        case .act(let act):
            // 画布里点了声明过的动作 = 点那个按钮（同一条路：一摞、交回 Agent、重试、白名单都照旧）
            guard let key = c.view?.canvas?.actionKey(for: act), let a = c.action(for: key) else {
                Log.info("AI 卡片：「\(c.title)」画布想调 tapkite.act('\(act)')，bridge 指的按钮不存在 → 拦下")
                return
            }
            Log.info("AI 卡片：「\(c.title)」画布里点了 tapkite.act('\(act)') → 和点「\(a.title)」一样")
            cardAction(id, key: key, action: a)
        case .blocked(let act):
            Log.info("AI 卡片：「\(c.title)」画布想调没声明的 tapkite.act('\(act)')（或不是用户点的）→ 拦下")
        case .enlarge:
            toggleEnlarge(id)
        case .interact:
            canvasInteracted[id] = CACurrentMediaTime()
            if st.hasPending { ensureLiveTimer() }
        }
    }

    // MARK: 看不懂的卡片块：交回 Agent 重写一次

    /// 交回去重写过的（卡片 id，没有 id 的用原文开头）：每张只交一次，重写了还不行就算了
    private var repairAsked: Set<String> = []
    /// 这一轮结束时一起交回去的
    private var repairQueue: [(id: String?, reason: String, raw: String)] = []
    /// TapKite 先放的占位卡（「没画出来，正在重画」）：Agent 重报同一个 id 就换成真的
    private var repairStubs: Set<String> = []
    static let repairMaxPerTurn = 3

    private static func jsonField(_ name: String, in raw: String) -> String? {
        guard let m = raw.firstMatch(of: try! Regex("\"\(name)\"\\s*:\\s*\"([^\"\\n]{1,80})\"")), let v = m.output[1].substring else { return nil }
        let t = v.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// 一个 tapkite 块解析不了：以前只记日志，用户对着「放在旁边的卡片里了」找不到卡，Agent 也不知道自己写坏了。
    /// 现在先放一张占位（认得出 id、栏里又没有这张时），这一轮结束后把原因和原文开头交回 Agent 重写一次；重写还不行就把占位改成说明。
    /// status / drop 这类指令写坏的不管（没有可重画的卡）；从记录重新打开时不交（cardClock 有值 = 在照着记录放）
    private func noteBrokenBlock(raw: String, reason: String, in r: AgentShellRound) -> Bool {
        guard r === current, cardClock == nil, !raw.contains("\"op\"") || raw.contains("\"put\"") else { return false }
        let id = Self.jsonField("id", in: raw).map { r.resolve($0) }
        let key = id ?? String(raw.prefix(80))
        if repairAsked.contains(key) {
            // 重写了还是不行：占位改成说明，不再试
            guard let id, repairStubs.contains(id), let c = r.cards[id] else { return false }
            var c2 = c
            c2.status = "这张卡没画出来（\(reason)）"
            c2.statusWarn = true
            r.cards[id] = c2
            repairStubs.remove(id)
            Log.info("AI 卡片：「\(c.title)」重写了还是解析不了 → 留一行说明，不再试")
            return true
        }
        guard onCardAction != nil, repairQueue.count < Self.repairMaxPerTurn else { return false }
        repairAsked.insert(key)
        repairQueue.append((id, reason, raw))
        guard let id, r.cards[id] == nil else { return false }     // 栏里已经有这张（是一次写坏的更新）：旧的留着
        var stub = AICard(id: id, type: .object, title: Self.jsonField("title", in: raw) ?? "卡片")
        stub.icon = "exclamationmark.triangle"
        stub.status = "这张卡没画出来，正在让 AI 重画…"
        stub.statusWarn = true
        r.order.append(id)
        r.states[id] = AICardState()
        r.states[id]?.updatedAt = Date()
        r.cards[id] = stub
        repairStubs.insert(id)
        liveArrived(id, in: r)
        return true
    }

    /// 这一轮结束了：攒着的看不懂的块一起交回去（和画布自检同一条路：不算用户的一句话，回的不当结论）
    private func flushRepairs() {
        guard !repairQueue.isEmpty else { return }
        let items = repairQueue
        repairQueue = []
        guard !isClosing, !current.stopped, onCardAction != nil else { return }
        Log.info("AI 卡片：\(items.count) 个看不懂的 tapkite 块交回 Agent 重写")
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosing, !self.running else { return }
            self.sendCanvasFix(AICardProtocol.repairMessage(items))
        }
    }

    /// 画布自检交回 Agent（【画布自检】）：和卡片按钮同一条路（运行中插进去、空闲时发一条），不算用户的一句话、不等回报、不自动重试
    private func sendCanvasFix(_ msg: String) {
        guard let out = onCardAction else { Log.info("AI 卡片：还没连上 Agent，画布自检的报告发不出去"); return }
        startSegment(.canvasFix(idle: !running))
        sentLog.append(msg)
        out(msg)
        scheduleFlush()
    }

    /// ⤢：放大 / 收起这张卡的画布
    func toggleEnlarge(_ id: String) {
        if let e = enlarge, e.isOpen, e.cardID == id { e.close(); return }
        // 「点外面」刚把它收起（这一下就点在 ⤢ 上）：不再打开
        if let c = enlargeClosed, c.id == id, CACurrentMediaTime() - c.at < 0.5 { return }
        guard let source = rail.canvasView(for: id), source.state == .shown, let c = current.cards[id] else { return }
        let e = enlarge ?? AgentCanvasEnlarge()
        enlarge = e
        e.onClosed = { [weak self] outside in
            guard let self, outside, let cid = self.lastEnlargedID else { return }
            self.enlargeClosed = (cid, CACurrentMediaTime())
        }
        lastEnlargedID = id
        let near = rail.view(for: id).flatMap { v -> CGPoint? in
            guard let w = v.window else { return nil }
            let r = ScreenGeometry.toCG(w.convertToScreen(v.convert(v.bounds, to: nil)))
            return CGPoint(x: r.midX, y: r.midY)
        } ?? CGPoint(x: colFrame.midX, y: colFrame.midY)
        current.states[id]?.markSeen()
        e.open(cardID: id, title: c.title, source: source, visible: visibleFrame, near: near)
        Log.info("AI 卡片：「\(c.title)」画布放大看")
    }
    private var lastEnlargedID: String?

    // MARK: 一摞（照稿里 deckRun / deckUndo / deckFlush / deckAdvance）

    /// 能进一摞的：决策卡、不是权限确认卡、没用完、没撤回 / 过时、没在「处理过」里、没失败 / 没在重试、没按过会用完它的按钮
    func deckEligible(_ id: String, in r: AgentShellRound) -> Bool {
        guard let c = r.cards[id], let st = r.states[id], c.isDecision, !r.permIDs.contains(id), !st.ignored, !st.talked,
              st.usedAt == nil || spentShowing(st, c, id, in: r),
              st.dropped == nil, !st.stale, !st.removed, st.failed == nil, st.retryNote == nil,
              !r.deckRows.contains(where: { $0.id == id }) else { return false }
        for k in st.busy.union(st.done) { if let a = c.action(for: k), c.usesUp(k, a) { return false } }
        return true
    }

    /// 一摞里能按的都按完了的那张：和拍了板一样先在最上面停一下（0.4 秒）再走，下一张升上来
    private func spentShowing(_ st: AICardState, _ c: AICard, _ id: String, in r: AgentShellRound) -> Bool {
        guard let u = st.usedAt, r.deckQueue.contains(id), st.nothingLeft(on: c) else { return false }
        return Date().timeIntervalSince(u) < M.usedDelay
    }

    /// 决策卡上能拍板的按钮都按完了（做完了 / 找不到了）、也没在办：卡上没东西可按了，算拍过板 ——
    /// 和按了用完它的按钮一样，0.4 秒后进「用过的」（一摞里的先在最上面停一下再走），不再算「等你」
    private func settleSpent() {
        let r = current
        var changed = false
        for id in r.allIDs {
            guard let c = r.cards[id], let st = r.states[id], c.isDecision, st.usedAt == nil, !st.ignored, st.busy.isEmpty,
                  st.deckPending == nil, st.failed == nil, st.retryNote == nil, st.dropped == nil, !st.stale, !r.permIDs.contains(id),
                  !r.deckRows.contains(where: { $0.id == id }), st.nothingLeft(on: c) else { continue }
            st.usedAt = Date()
            if st.usedLine == nil {
                if let line = st.statusLine, !line.isEmpty { st.usedLine = line }
                else if let k = st.done.sorted().last, let a = c.action(for: k) { st.usedLine = usedLine(c, key: k, action: a) }
                else if let m = st.links.sorted(by: { $0.key < $1.key }).last(where: { $0.value.kind == .settled })?.value { st.usedLine = m.line }
            }
            changed = true
            Log.info("AI 卡片：「\(c.title)」能按的都按完了 → 算拍过板，0.4 秒后进「用过的」")
        }
        guard changed else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
        notifyStateChanged()
    }

    /// 关掉一张结果卡（标题那行的 ×）：收进「用过的」写「关掉了」（点开能看原卡、能「放回去」），不带到下一轮；
    /// 「往前 N 轮」里那一轮的卡片清单照样记着；下一轮账本里告诉 Agent 这张关掉了；Agent 再报同一个 id（原样或更新）就重新摆出来（liveUpdate）。
    /// 已经关掉的再点（点开后的「放回去」）= 放回卡片栏
    private func closeResult(_ id: String, in r: AgentShellRound) {
        guard r === current, let c = r.cards[id], let st = r.states[id], !r.permIDs.contains(id),
              st.dropped == nil, !st.stale, !st.ended, st.busy.isEmpty else { return }
        if st.ignored {
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            r.pileTop = id
            Log.info("AI 卡片：「\(c.title)」放回卡片栏")
            notifyStateChanged()
            flush(animated: true)
            return
        }
        // 摞着的：关的是最上面那张 → 下一张顶上来（没有下一张就上一张）
        if r.pileTop == id {
            let ids = railModel().results.map(\.id)
            if let i = ids.firstIndex(of: id) { r.pileTop = ids.indices.contains(i + 1) ? ids[i + 1] : i > 0 ? ids[i - 1] : nil }
        }
        st.ignored = true
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)
        st.usedLine = "关掉了"
        st.userSelected = false
        st.markSeen()
        Log.info("AI 卡片：「\(c.title)」点了关掉 → 收进「用过的」")
        notifyStateChanged()
        flush(animated: true)
    }

    /// 忽略：这张决策卡不拍板、直接关掉 —— 马上离开一摞 / 要你拍板那一块（不进 5 秒的待发，什么都不发给 Agent），
    /// 进「用过的」写「忽略了」（点开能看原卡），不再算「等你」；下一轮账本里告诉 Agent 你忽略了
    private func ignore(_ id: String) {
        if let r = rounds.last(where: { $0.states[id] != nil }), r.cards[id]?.isDecision == false { closeResult(id, in: r); return }
        guard let r = rounds.last(where: { $0.states[id] != nil }), r === current, let c = r.cards[id], let st = r.states[id],
              c.isDecision, !r.permIDs.contains(id), st.busy.isEmpty, st.deckPending == nil else { return }
        // 已经忽略了的再点（点开后的「放回去」）= 放回卡片栏，照样等你拍板
        if st.ignored {
            guard st.dropped == nil, !st.stale, !st.ended else { return }
            st.ignored = false
            st.usedAt = nil
            st.usedLine = nil
            if r.openUsed == id { r.openUsed = nil }
            Log.info("AI 卡片：「\(c.title)」忽略了的放回卡片栏")
            notifyStateChanged()
            flush(animated: true)
            return
        }
        guard st.usedAt == nil else { return }
        st.ignored = true
        st.usedAt = Date().addingTimeInterval(-M.usedDelay)      // 不等 0.4 秒：马上进「用过的」
        st.usedLine = "忽略了"
        st.userSelected = false
        st.markSeen()
        if let i = r.deckQueue.firstIndex(of: id) {
            r.deckQueue.remove(at: i)
            if r.deckQueue.count < 2 { r.deckSpread = false }
            if i == 0, let next = r.deckQueue.first { pendingReveal = next }
        }
        Log.info("AI 卡片：「\(c.title)」点了忽略 → 不拍板，进「用过的」")
        notifyStateChanged()
        flush(animated: true)
    }

    /// 这一轮第一次有 2 张以上要你拍板、又不在边做边报（没在跑）时叠成一摞；叠过以后这一轮一直按一摞办
    private func updateDeckOn(_ r: AgentShellRound) {
        guard deckEnabled, !folderMode, !r.deckOn, !running, r === current else { return }
        let elig = r.allIDs.filter { deckEligible($0, in: r) }
        guard elig.count >= 2 else { return }
        r.deckOn = true
        r.deckQueue = []
        r.deckSpread = false
        Log.info("AI 卡片：要你拍板的有 \(elig.count) 张 → 叠成一摞")
    }

    /// 一摞里现在有哪几张（最上面的在前）：不能进的拿掉，新来的放进去 —— 确认类排在前面（但不顶掉最上面那张），别的放最后
    @discardableResult
    private func syncDeck(_ r: AgentShellRound) -> [String] {
        let elig = r.allIDs.filter { deckEligible($0, in: r) }
        r.deckQueue.removeAll { !elig.contains($0) }
        let fresh = elig.filter { !r.deckQueue.contains($0) }
        let isConfirm: (String) -> Bool = { r.cards[$0]?.type == .confirm }
        for id in fresh where isConfirm(id) {
            let after = r.deckQueue.lastIndex(where: isConfirm).map { $0 + 1 } ?? 0
            r.deckQueue.insert(id, at: min(r.deckQueue.isEmpty ? 0 : max(1, after), r.deckQueue.count))
        }
        r.deckQueue += fresh.filter { !isConfirm($0) }
        if r.deckQueue.count < 2 { r.deckSpread = false }
        return r.deckQueue
    }

    /// 一摞里拍了板：按钮弹一下，这件先待发（撤销期 5 秒，再拍别的计时重来、从第一件算最多 15 秒），0.3 秒后翻到下一张
    private func deckAct(_ r: AgentShellRound, _ id: String, key: String, action a: AICardAction) {
        guard let card = r.cards[id], let st = r.states[id] else { return }
        st.deckPending = key
        if let p = Self.optionPair(key) { st.selected = p.option }
        let row = AgentDeckRow(id: id, key: key, action: a, extra: toneExtra(card, st))
        let now = CACurrentMediaTime()
        var b = batch ?? (rows: [], first: now, due: now, window: 0)
        b.rows.append(row)
        b.due = min(now + timing.undo, b.first + timing.undoMax)
        b.window = max(0.05, b.due - now)
        batch = b
        batchGen += 1
        let g = batchGen
        DispatchQueue.main.asyncAfter(deadline: .now() + b.window) { [weak self] in
            guard let self, self.batchGen == g, !self.isClosing else { return }
            self.flushBatch()
        }
        rail.view(for: id)?.bounce(key: key)
        Log.info("AI 卡片：一摞里「\(card.title)」点了「\(a.title)」→ 先放 \(Self.secs(b.window)) 秒，能撤销"
                 + (b.rows.count > 1 ? "（和前面 \(b.rows.count - 1) 件并成一批，计时重来）" : ""))
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.flip) { [weak self, weak row] in
            guard let self, let row, !row.shown, row.phase == .pending, st.deckPending == key, !self.isClosing else { return }
            self.deckAdvance(row)
        }
        notifyStateChanged()
        flush(animated: true)
    }

    /// 翻：拍了板的那张从一摞里拿掉，变成「处理过」里的一行（飞过去），下一张升上来
    private func deckAdvance(_ row: AgentDeckRow, refresh: Bool = true) {
        guard let r = rounds.last(where: { $0.states[row.id] != nil }) else { return }
        row.shown = true
        r.deckQueue.removeAll { $0 == row.id }
        if !r.deckRows.contains(where: { $0 === row }) { r.deckRows.append(row) }
        if r.deckQueue.count < 2 { r.deckSpread = false }
        if let next = r.deckQueue.first { pendingReveal = next }
        guard refresh else { return }
        notifyStateChanged()
        flush(animated: true)
    }

    /// 撤销（只在待发的 5 秒里）：这张回到一摞最上面，什么都没发出去；同一批的其余几件照常计时
    private func deckUndo(_ id: String) {
        guard var b = batch, let i = b.rows.firstIndex(where: { $0.id == id && $0.phase == .pending }) else { return }
        let row = b.rows.remove(at: i)
        if b.rows.isEmpty { batch = nil; batchGen += 1 } else { batch = b }
        guard let r = rounds.last(where: { $0.states[id] != nil }), let st = r.states[id] else { return }
        st.deckPending = nil
        r.deckRows.removeAll { $0 === row }
        if let k = r.rowCarried.firstIndex(of: id) {
            // 上一轮带过来的那行撤销了：这张当带过来的决策卡回到一摞
            r.rowCarried.remove(at: k)
            r.carried.insert(id, at: 0)
        }
        r.deckQueue.removeAll { $0 == id }
        r.deckQueue.insert(id, at: 0)
        r.deckSpread = false
        if r.openRow == id { r.openRow = nil }
        pendingReveal = id
        Log.info("AI 卡片：撤销「\(r.cards[id]?.title ?? id)」→ 回到一摞最上面" + (batch == nil ? "，什么都没发出去" : "，同一批的其余几件照常计时"))
        notifyStateChanged()
        flush(animated: true)
    }

    /// 稍后：最上面这张放到最后（在办的不动）
    private func deckLater() {
        let r = current
        guard r.deckOn, r.deckQueue.count >= 2, let top = r.deckQueue.first, let st = r.states[top],
              st.deckPending == nil, st.busy.isEmpty else { return }
        r.deckQueue.removeFirst()
        r.deckQueue.append(top)
        st.deferred = true
        pendingReveal = r.deckQueue.first
        Log.info("AI 卡片：一摞「稍后」→「\(r.cards[top]?.title ?? top)」放到最后")
        flush(animated: true)
    }

    /// 到点：交给 Agent 的合成一条隐藏消息发出去（那几行转圈等回报），本地的 TapKite 直接办（✓）
    private func flushBatch() {
        guard let b = batch else { return }
        batch = nil
        batchGen += 1
        var items: [(card: AICard, key: String, action: AICardAction)] = []
        var extras: [String?] = []
        var sent: [AgentDeckRow] = []
        var local: [String] = []
        for row in b.rows {
            guard let r = rounds.last(where: { $0.states[row.id] != nil }), let card = r.cards[row.id], let st = r.states[row.id] else { continue }
            if !row.shown { deckAdvance(row, refresh: false) }
            st.deckPending = nil
            // 待发期间这张撤回了 / 被更正了：不交出去（那一行写原因）
            if st.dropped != nil || st.stale {
                row.phase = .done
                row.note = (st.dropped.map { "撤回了：" + $0 } ?? "后来有更正") + "，没交出去"
                continue
            }
            if let p = Self.optionPair(row.key) { st.picked = p }
            lastPressed[row.id] = row.key
            if row.action.kind == .agent || row.action.kind == .allow {
                st.busy.insert(row.key)
                row.phase = .sending
                items.append((card, row.key, row.action))
                extras.append(row.extra)
                sent.append(row)
            } else {
                st.done.insert(row.key)
                row.phase = .done
                local.append(row.action.title)
            }
        }
        if !local.isEmpty { Log.info("AI 卡片：到点 → TapKite 本地办掉：\(local.joined(separator: "、"))") }
        if !items.isEmpty {
            if onCardAction != nil {
                for row in sent { handOff(row.id, key: row.key, action: row.action, row: row) }
                current.actionDone = nil
                current.actionReply = nil
                Log.info("AI 卡片：到点 → 一条隐藏消息交给 Agent（\(items.count) 件）")
                send(AICardProtocol.batchMessage(items, extras: extras),
                     label: items.count == 1 ? Self.actionLabel(items[0].0, items[0].2)
                        : "在卡片上一起拍板了 \(items.count) 件：" + items.map { "「\($0.2.title)」" }.joined(separator: "、"))
            } else {
                for row in sent {
                    row.phase = .failed
                    if let st = rounds.last(where: { $0.states[row.id] != nil })?.states[row.id] {
                        st.busy.remove(row.key)
                        st.failed = "还没连上 Agent"
                        st.failedKey = row.key
                    }
                }
            }
        }
        notifyStateChanged()
        flush(animated: true)
    }

    /// 改了之前说的话（rewind）：还在撤销期里的那几件不交出去了（都回到没拍的样子）
    private func cancelBatch() {
        guard let b = batch else { return }
        batch = nil
        batchGen += 1
        for row in b.rows {
            for r in rounds {
                r.states[row.id]?.deckPending = nil
                r.deckRows.removeAll { $0 === row }
            }
        }
    }

    /// 测试用：待发的那一批什么时候交出去、从第一件拍下算起
    var batchTimes: (first: CFTimeInterval, due: CFTimeInterval, count: Int)? { batch.map { ($0.first, $0.due, $0.rows.count) } }

    // MARK: 交回 Agent：等回报、自动重试 3 次

    /// 记下交回 Agent 的一件（同一个回报 id 之前那件不等了）
    private func handOff(_ id: String, key: String, action a: AICardAction, row: AgentDeckRow?) {
        let h = AgentHandoff(cardId: id, key: key, action: a, row: row)
        handoffs[h.target] = h
        scheduleRetryTimer()
    }

    private func dropHandoff(_ h: AgentHandoff) {
        if handoffs[h.target] === h { handoffs[h.target] = nil }
        scheduleRetryTimer()
    }

    /// 没回报（这一轮结束了）/ 报了没成功：还有次数就 2 / 5 / 10 秒后自动问「做了吗」（按钮 / 那一行照样转圈，一行小字）；
    /// 用完了标琥珀：单张卡按钮「重试」+「改一下」，一摞里那一行琥珀 +「重试」「改一下」
    private func handoffFailed(_ h: AgentHandoff, reason: String) {
        guard let r = rounds.last(where: { $0.states[h.cardId] != nil }), let st = r.states[h.cardId], let card = r.cards[h.cardId] else {
            dropHandoff(h)
            return
        }
        h.reason = reason
        if h.tries < timing.retries.count {
            let w = timing.retries[h.tries]
            h.phase = .retry
            h.retryAt = CACurrentMediaTime() + w
            st.busy.insert(h.key)
            let note = reason + " · \(Self.secs(w)) 秒后自动重试"
            if let row = h.row {
                row.phase = .retrying
                row.note = note
            } else {
                st.retryNote = note
                bringBack(st, key: h.key)
            }
            Log.info("AI 卡片：「\(card.title)」\(reason) → \(Self.secs(w)) 秒后自动重试（第 \(h.tries + 1) 次）")
        } else {
            h.phase = .failed
            h.acknowledged = false
            st.busy.remove(h.key)
            st.failed = reason
            st.failedKey = h.key
            st.retryNote = nil
            st.retried = h.tries
            if let row = h.row { row.phase = .failed; row.note = nil } else { bringBack(st, key: h.key) }
            Log.info("AI 卡片：「\(card.title)」\(reason)" + (h.tries > 0 ? "，自动重试了 \(h.tries) 次还是不行" : "") + " → 标琥珀，等你决定")
        }
        scheduleRetryTimer()
    }

    /// 单张卡没办成：用过了也拿回来（按钮照样在原处转圈 / 变琥珀），办好了再飞回「用过的」
    private func bringBack(_ st: AICardState, key: String) {
        if st.usedAt != nil {
            st.usedAt = nil
            st.usedLine = nil
        }
        if let p = st.picked { st.selected = p.option; st.picked = nil } else if let p = Self.optionPair(key) { st.selected = p.option }
    }

    /// 停下了（■）：在等的不再重试 —— 单张卡按钮复原，一摞里那一行琥珀「停下了」
    private func stopHandoff(_ h: AgentHandoff) {
        guard let st = rounds.last(where: { $0.states[h.cardId] != nil })?.states[h.cardId] else { dropHandoff(h); return }
        st.busy.remove(h.key)
        st.retryNote = nil
        if let row = h.row {
            h.phase = .failed
            h.reason = "停下了"
            row.phase = .failed
            st.failed = "停下了"
            st.failedKey = h.key
        } else {
            dropHandoff(h)
        }
    }

    /// 卡片撤回了 / 过时了：交回去的那件不再等、不再重试（一摞里那一行当办完了，写原因）
    private func pruneHandoffs() {
        for h in Array(handoffs.values) {
            guard let st = rounds.last(where: { $0.states[h.cardId] != nil })?.states[h.cardId] else { dropHandoff(h); continue }
            guard st.dropped != nil || st.stale else { continue }
            st.busy.remove(h.key)
            st.retryNote = nil
            if let row = h.row {
                row.phase = .done
                row.note = st.dropped ?? st.staleNote ?? "后来有更正"
            }
            dropHandoff(h)
        }
    }

    private func scheduleRetryTimer() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard !isClosing, let next = handoffs.values.filter({ $0.phase == .retry }).map(\.retryAt).min() else { return }
        let t = Timer(timeInterval: max(0.01, next - CACurrentMediaTime()), repeats: false) { [weak self] _ in self?.fireRetries() }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
    }

    /// 到点的自动重试：问 Agent「做了吗？没做就做；做了就只回报 status」（同时到点的几件合成一条）
    private func fireRetries() {
        retryTimer = nil
        let now = CACurrentMediaTime()
        // 后台还在跑：先不问，过 5 秒再看
        if !backgroundTasks.isEmpty {
            for h in handoffs.values where h.phase == .retry && h.retryAt <= now + 0.05 { h.retryAt = now + 5 }
            scheduleRetryTimer()
            return
        }
        var items: [(card: AICard, key: String, action: AICardAction)] = []
        for h in handoffs.values.filter({ $0.phase == .retry && $0.retryAt <= now + 0.05 }).sorted(by: { $0.started < $1.started }) {
            guard let r = rounds.last(where: { $0.states[h.cardId] != nil }), let card = r.cards[h.cardId], let st = r.states[h.cardId],
                  st.dropped == nil, !st.stale else { dropHandoff(h); continue }
            h.tries += 1
            h.phase = .waiting
            st.busy.insert(h.key)
            let note = "自动重试第 \(h.tries) 次…"
            if let row = h.row { row.phase = .sending; row.note = note } else { st.retryNote = note }
            items.append((card, h.key, h.action))
        }
        if !items.isEmpty {
            if onCardAction != nil {
                Log.info("AI 卡片：自动重试 → 问 Agent「做了吗」（\(items.map { $0.card.title }.joined(separator: "、"))）")
                send(AICardProtocol.retryMessage(items))
            } else {
                for it in items { if let h = handoffs[AICardProtocol.statusTarget(cardId: it.card.id, key: it.key)] { handoffFailed(h, reason: "还没连上 Agent") } }
            }
        }
        scheduleRetryTimer()
        notifyStateChanged()
        flush(animated: true)
    }

    /// 点了「重试」（自动重试用完了以后）：重新数 3 次，先问做了没有
    private func manualRetry(_ h: AgentHandoff) {
        guard onCardAction != nil, let r = rounds.last(where: { $0.states[h.cardId] != nil }),
              let card = r.cards[h.cardId], let st = r.states[h.cardId] else { return }
        h.tries = 0
        h.phase = .waiting
        h.reason = nil
        h.started = CACurrentMediaTime()
        st.failed = nil
        st.failedKey = nil
        st.retried = 0
        st.retryNote = nil
        st.busy.insert(h.key)
        if let row = h.row { row.phase = .sending; row.note = nil }
        Log.info("AI 卡片：「\(card.title)」点了「重试」→ 先问 Agent 做了没有")
        send(AICardProtocol.retryMessage([(card, h.key, h.action)]))
        scheduleRetryTimer()
        notifyStateChanged()
        flush(animated: true)
    }

    /// 「2」「0.5」：重试提示里的秒数
    static func secs(_ t: TimeInterval) -> String {
        t >= 1 || t == 0 ? "\(Int(t.rounded()))" : String(format: "%.1f", t)
    }

    /// 单张卡上点的、交回 Agent 还在办的（最近按的那件）：过程块标题写它按钮上的「发送中…」
    private func busyHandoff(_ r: AgentShellRound) -> AgentHandoff? {
        handoffs.values.filter { h in
            h.row == nil && h.phase != .failed && (r.states[h.cardId]?.busy.contains(h.key) ?? false)
        }.max { $0.started < $1.started }
    }

    /// 「用过的」那一行：选项卡写选了哪个 + 按钮做完的字，其它写按钮做完的字
    private func usedLine(_ c: AICard, key: String, action a: AICardAction) -> String {
        let done = a.done ?? a.title
        if key.hasPrefix("o"), let i = key.dropFirst().split(separator: ":").first.flatMap({ Int($0) }), c.options.indices.contains(i) {
            return c.options[i].title + " · " + done
        }
        return done
    }

    /// 草稿换过语气：告诉 Agent 用的是哪一版
    private func toneExtra(_ c: AICard, _ st: AICardState) -> String? {
        guard c.type == .draft, let t = st.tone, t != c.defaultTone, c.tones.indices.contains(t) else { return nil }
        let tone = c.tones[t]
        return "用的是「\(tone.name)」那一版：\(tone.text.prefix(200))"
    }

    private func setActionDone(_ id: String, key: String, text: String) {
        guard var c = current.cards[id], let head = key.first else { return }
        let p = key.dropFirst().split(separator: ":").compactMap { Int($0) }
        switch head {
        case "a" where p.count == 1 && c.actions.indices.contains(p[0]): c.actions[p[0]].done = text
        case "o" where p.count == 2 && c.options.indices.contains(p[0]) && c.options[p[0]].actions.indices.contains(p[1]):
            c.options[p[0]].actions[p[1]].done = text
        case "r" where p.count == 2 && c.rows.indices.contains(p[0]) && c.rows[p[0]].actions.indices.contains(p[1]):
            c.rows[p[0]].actions[p[1]].done = text
        default: return
        }
        current.cards[id] = c
    }

    // MARK: 打开（只开白名单里的，见设计稿「安全」）与 TapKite 自己办的（tapkite://）

    /// 「打开」按钮的目标归哪类：系统去打开的（网址、文件、应用）、TapKite 自己办的（tapkite://）、不打开的
    enum OpenTarget: Equatable {
        /// http / https 网址、mailto:、message:（邮件里的一封信）
        case web(URL)
        /// 存在的文件 / 文件夹
        case file(URL)
        /// 「应用程序」（/Applications、/System/Applications、~/Applications）里的应用
        case app(URL)
        /// 脚本、可执行文件、别处的应用、安装包等：不打开，只在访达里显示出来
        case reveal(URL)
        /// 文件已经不在了
        case missing(String)
        /// tapkite://…：不交给系统，是 TapKite 自己办的一件事（回到那份对话、不再提醒、停用任务…），交给 AICardLinks 登记的那个去办，
        /// 办完按结果改那一行（见 AICardLinks.press）
        case tapkite(String)
        /// 别的协议 / 看不懂：不打开
        case refused(String)
    }

    /// 真去办，办完报结果（演示 / 测试换成记一笔）：系统打开的报 .navigated（外壳不看）；tapkite:// 交给 AICardLinks.shared ——
    /// 上层（main.swift）在那里登记了每种地址怎么办，外壳不认识后台整理、任务调度这些
    static var performOpen: (OpenTarget, @escaping (AICardLinkOutcome) -> Void) -> Void = { t, done in
        switch t {
        case .web(let u), .file(let u), .app(let u): NSWorkspace.shared.open(u); done(.navigated)
        case .reveal(let u): NSWorkspace.shared.activateFileViewerSelecting([u]); done(.navigated)
        case .missing: done(.failed("找不到了"))
        case .refused: done(.failed("不打开这个地址"))
        case .tapkite(let link): AICardLinks.shared.perform(link, done)
        }
    }

    /// 是文件路径（/…、~/…、file://…）就给展开后的路径
    static func filePath(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if t.hasPrefix("/") || t.hasPrefix("~") { return (t as NSString).expandingTildeInPath }
        if t.lowercased().hasPrefix("file:") { return URL(string: t).map(\.path).flatMap { $0.isEmpty ? nil : $0 } ?? "" }
        return nil
    }

    static func classifyOpen(_ raw: String?) -> OpenTarget {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return .refused("") }
        if let p = filePath(t) {
            guard !p.isEmpty else { return .refused(t) }
            let url = URL(fileURLWithPath: p).standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing(url.path) }
            return classifyFile(url, isDir: isDir.boolValue)
        }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased() else {
            // 没写协议的网址（example.com/a）当 https
            if !t.contains(" "), let u = URL(string: "https://" + t), let h = u.host, h.contains(".") { return .web(u) }
            return .refused(t)
        }
        switch scheme {
        case "http", "https": return (u.host ?? "").isEmpty ? .refused(t) : .web(u)
        case "mailto", "message": return .web(u)
        case _ where AICardLinks.isLink(t): return .tapkite(t)
        default: return .refused(t)
        }
    }

    /// 能跑起来的东西（按扩展名）：脚本、终端 / 自动操作 / 快捷指令、安装包、插件、描述文件、指向别处的链接文件……
    private static let runnableExtensions: Set<String> = [
        "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "command", "tool", "terminal", "workflow", "action", "shortcut",
        "scpt", "scptd", "applescript", "py", "rb", "pl", "php", "js", "jar", "pkg", "mpkg", "prefpane", "saver",
        "qlgenerator", "mdimporter", "kext", "systemextension", "plugin", "bundle", "osax", "xpc", "dylib", "so",
        "mobileconfig", "configprofile", "webloc", "inetloc", "fileloc", "exe", "bat", "cmd", "ps1", "vbs",
    ]

    static func classifyFile(_ url: URL, isDir: Bool) -> OpenTarget {
        let real = url.resolvingSymlinksInPath()
        let p = real.path
        let ext = real.pathExtension.lowercased()
        let parents = real.pathComponents.dropLast().map { $0.lowercased() }
        if parents.contains(where: { $0.hasSuffix(".app") }) { return .reveal(real) }      // 应用包里面的东西
        if ext == "app" {
            let roots = ["/Applications/", "/System/Applications/", NSHomeDirectory() + "/Applications/"]
            return roots.contains { p.hasPrefix($0) } ? .app(real) : .reveal(real)
        }
        if runnableExtensions.contains(ext) { return .reveal(real) }
        if let type = try? real.resourceValues(forKeys: [.contentTypeKey]).contentType,
           [UTType.executable, .script, .shellScript, .unixExecutable, .applicationBundle].contains(where: { type.conforms(to: $0) }) {
            return .reveal(real)
        }
        if !isDir && ext.isEmpty && FileManager.default.isExecutableFile(atPath: p) { return .reveal(real) }
        return .file(real)
    }

    private func open(_ a: AICardAction, card id: String, key: String) {
        let t = Self.classifyOpen(a.url)
        switch t {
        case .tapkite:
            pressLink(id, key: key, action: a)
            return
        case .web, .file, .app:
            break
        case .reveal(let u):
            Log.info("AI 卡片：「打开」的是能运行的东西，不打开，只在访达里显示：\(u.lastPathComponent)")
        case .missing(let p):
            Log.info("AI 卡片：要打开的文件不在了：\(p)")
            existsCache[p] = (false, Date())
            current.states[id]?.missing.insert(key)
            flush(animated: true)
        case .refused(let s):
            Log.info("AI 卡片：不打开这个地址（只开网址、mailto:、message:、文件和「应用程序」里的应用）：\(s.prefix(120))")
        }
        Self.performOpen(t) { _ in }
    }

    /// TapKite 自己办的按钮（tapkite://）和它办成以后的「撤销」：交给同一个入口（performOpen → AICardLinks），按结果改这张卡的状态
    /// （AICardLinks.press：在办的、办成了的不再办）。卡片属于一份对话记录时办完发通知，设置页里开着同一份的跟上
    private func pressLink(_ id: String, key: String, action a: AICardAction) {
        let r = current
        guard let card = r.cards[id], let st = r.states[id] else { return }
        let undo = a.tapkite == .undoLink
        let wasUsed = st.usedAt != nil
        let sync = conversationKey.map { (conversation: $0, origin: ObjectIdentifier(self)) }
        let handled = AICardLinks.press(card: card, state: st, key: key, action: a, sync: sync,
                                        perform: { link, done in Self.performOpen(.tapkite(link), done) }) { [weak self, weak st] outcome in
            guard let self, let st, !self.isClosing else { return }
            if let o = outcome {
                Log.info("AI 卡片：「\(card.title)」\(undo ? "撤销" : "点了")「\(a.title)」→ " + Self.describe(o))
                // 决策卡上了结了（停用任务这类）= 拍了板：和按了用完它的按钮一样，0.4 秒后收进「用过的」
                if !wasUsed, st.usedAt != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
                }
            }
            self.notifyStateChanged()
            self.flush(animated: true)
        }
        if handled, st.busy.contains(key) { Log.info("AI 卡片：「\(card.title)」\(undo ? "撤销" : "点了")「\(a.title)」→ 交给 TapKite 自己办") }
    }

    /// 日志里那半句
    private static func describe(_ o: AICardLinkOutcome) -> String {
        switch o {
        case .navigated: return "去了别处，这一行不变"
        case .done(let line, let settles, let undo): return "办成了（\(line)）" + (settles ? "，这件了结" : "") + (undo != nil ? "，能撤销" : "")
        case .failed(let why): return "没办成：\(why)"
        }
    }

    /// 同一份对话记录在别处（设置页）点了 tapkite:// 按钮：同一个结果记进这里那张卡的状态，重画；之后照旧存回记录
    private func linkChangedElsewhere(_ e: AICardLinkEvent) {
        guard !isClosing, let r = rounds.last(where: { $0.states[e.card] != nil }), let c = r.cards[e.card], let st = r.states[e.card] else { return }
        let wasUsed = st.usedAt != nil
        e.apply(to: st, card: c)
        Log.info("AI 卡片：「\(c.title)」在别处\(e.undo ? "撤销了" : "点了")一个按钮 → 这里跟上（" + Self.describe(e.outcome) + "）")
        if !wasUsed, st.usedAt != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
        }
        notifyStateChanged()
        flush(animated: true)
    }

    /// 卡片上的按钮和 key（"a<i>" / "o<i>:<j>" / "r<i>:<j>"）
    static func keyedActions(_ c: AICard) -> [(key: String, action: AICardAction)] {
        var out = c.actions.enumerated().map { (key: "a\($0.offset)", action: $0.element) }
        for (i, o) in c.options.enumerated() { for (j, a) in o.actions.enumerated() { out.append((key: "o\(i):\(j)", action: a)) } }
        for (i, r) in c.rows.enumerated() { for (j, a) in r.actions.enumerated() { out.append((key: "r\(i):\(j)", action: a)) } }
        return out
    }

    private var existsCache: [String: (ok: Bool, at: Date)] = [:]

    /// 画卡片时查一下「打开」的文件还在不在（2 秒内查过的不再查）
    private func checkMissing(_ c: AICard, _ st: AICardState) {
        var miss = Set<String>()
        for (key, a) in Self.keyedActions(c) where a.kind == .open {
            guard let p = Self.filePath(a.url), !p.isEmpty else { continue }
            let now = Date()
            let ok: Bool
            if let e = existsCache[p], now.timeIntervalSince(e.at) < 2 { ok = e.ok } else {
                ok = FileManager.default.fileExists(atPath: p)
                existsCache[p] = (ok, now)
            }
            if !ok { miss.insert(key) }
        }
        if miss != st.missing { st.missing = miss }
    }

    static func copy(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: 权限 → 确认卡

    @discardableResult
    func askPermission(title: String, detail: String?, options: [(id: String, name: String, kind: String)],
                       outlivesRound: Bool = false, trial: Bool = false, rows: [(key: String, value: String)] = [],
                       completion: @escaping (String?) -> Void) -> ((String) -> Void)? {
        guard !isClosing else { completion(nil); return nil }
        permCount += 1
        let id = "perm-\(permCount)"
        var c = AICard(id: id, type: .confirm, title: title.isEmpty ? "需要你确认" : title)
        c.note = trial && !options.contains(where: { $0.kind.hasPrefix("allow") }) ? "可取消" : "等你确认"
        // 给了几行「键：值」的（建 / 改 / 删自动任务）排成两列；别的照原样放一段字
        if !rows.isEmpty {
            c.kv = rows.map { AICardKV(key: $0.key, value: $0.value) }
        } else if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.body = detail
        }
        var primaryUsed = false
        c.actions = options.map { o in
            let allow = o.kind.hasPrefix("allow")
            let style: AICardActionStyle = trial ? .normal : (allow ? (primaryUsed ? .normal : .primary) : .tertiary)
            if allow { primaryUsed = true }
            return AICardAction(title: o.name, kind: allow ? .allow : .deny, style: style, done: allow ? "已允许" : "已拒绝", optionId: o.id)
        }
        if c.actions.isEmpty { c.actions = [AICardAction(title: "知道了", kind: .deny, style: .primary)] }
        let r = current
        r.cards[id] = c
        r.states[id] = AICardState()
        r.permIDs.append(id)
        pending[id] = (r, r, completion, options.first { $0.kind == "reject_once" }?.id, outlivesRound, trial)
        seen = false      // 等你确认：重新算一次没看过
        Log.info("AI 卡片：权限确认 → 卡片栏的确认卡「\(c.title)」")
        notifyStateChanged()
        flush(animated: true)
        guard trial else { return nil }
        return { [weak self] line in
            guard let self, self.pending[id]?.trial == true else { return }
            self.resolvePermission(id, optionId: nil, line: line, ended: true)
            self.flush(animated: true)
        }
    }

    func declinePermissions() {
        for id in pending.keys.sorted() {
            resolvePermission(id, optionId: pending[id]?.reject, line: "已拒绝")
        }
        flush(animated: true)
    }

    private func resolvePermission(_ id: String, optionId: String?, line: String, ended: Bool = false) {
        guard let p = pending.removeValue(forKey: id), let st = p.round.states[id], let c = p.round.cards[id] else { return }
        let allowed = c.actions.first { $0.optionId == optionId && optionId != nil }?.kind == .allow
        st.usedAt = Date()
        st.usedLine = line
        // 过程里记一行（展开每一步时看得到）
        let note = ended ? AgentNoteView(style: .info, text: line) :
            AgentNoteView(style: allowed ? .allowed : .denied, text: (allowed ? "已允许（\(line)）：" : optionId == nil ? "已取消：" : "已拒绝（\(line)）：") + c.title)
        p.round.steps.append(note)
        p.completion(optionId)
        DispatchQueue.main.asyncAfter(deadline: .now() + M.usedDelay + 0.02) { [weak self] in self?.flush(animated: true) }
        notifyStateChanged()
    }

    // MARK: 修改 / 重说

    private func toggleDetail() {
        detailOpen.toggle()
        flush(animated: true)
    }

    @discardableResult
    private func beginEdit(_ index: Int, voice: Bool, hold: Bool = false) -> Bool {
        guard !isClosing, onEditMessage != nil, rounds.indices.contains(index) else { return false }
        if editingIndex == nil { draftBeforeEdit = capsule.draft }
        editingIndex = index
        revoicing = voice
        holdRevoice = hold
        if !voice {
            capsule.setText(rounds[index].question)
            capsule.focus()
        }
        flush(animated: true)
        return true
    }

    private func revoiceTap(_ index: Int) {
        // 重说中再点一下 = 说完了（由语音那边结束并发送）
        if revoicing && editingIndex == index { onFollowUpVoice?(); return }
        guard beginEdit(index, voice: true) else { return }
        onFollowUpVoice?()
    }

    private func revoiceHold(_ index: Int, down: Bool) {
        if down, !(revoicing && editingIndex == index), !beginEdit(index, voice: true, hold: true) { return }
        onFollowUpVoiceHold?(down)
    }

    func submitEdit(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let k = editingIndex, !t.isEmpty else { return }
        endEdit(restoreDraft: true)
        onEditMessage?(k, t)
    }

    /// 取消修改 / 重说：还在听的语音一并停掉，不发送
    private func cancelEdit() {
        guard editingIndex != nil else { return }
        if listening { onFollowUpVoiceCancel?() }
        endEdit(restoreDraft: true)
    }

    private func endEdit(restoreDraft: Bool) {
        let wasText = editingIndex != nil && !revoicing
        editingIndex = nil
        revoicing = false
        holdRevoice = false
        if wasText { capsule.setDraft(restoreDraft ? draftBeforeEdit : NSAttributedString()) }
        draftBeforeEdit = NSAttributedString()
        flush(animated: true)
    }

    func setListening(_ on: Bool) {
        guard !isClosing, on != listening else { return }
        listening = on
        touched()
        refreshCapsule()
        scheduleFlush()
        // 重说的语音结束了：有字的话调用方紧接着 submitEdit；没有（没听到、没开始成、出错）就退出重说
        guard !on, revoicing else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.listening, self.revoicing else { return }
            self.endEdit(restoreDraft: true)
        }
    }

    func setModelInfo(_ info: String) {
        guard !info.isEmpty else { return }
        modelInfo = info
        pill.icon.toolTip = info      // 只写模型和强度，不写是哪个 AI 产品
    }

    func setPinned(_ on: Bool) {
        guard on != isPinned else { return }
        isPinned = on
        if !on { touchedAt = AgentShelf.now() }     // 和主会话一样：钉着时不变淡、不归档，取消钉住从这一刻重新算
        let b = pinBlock.button
        b.isOn = on
        b.toolTip = on ? "取消钉住" : "钉住"
        b.setAccessibilityLabel(on ? "取消钉住" : "钉住")
        notifyStateChanged()
    }

    /// 锚：锁定 / 取消主会话（同时只有一个：交给胶囊架把别的取消掉、提示一句）
    private func toggleMain() {
        let on = !isMain
        if let s = shelf { s.setMain(self, on) } else { isMain = on }
    }

    private func refreshMainButton() {
        let b = mainBlock.button
        b.isOn = isMain
        b.setAccessibilityLabel(isMain ? "取消主会话" : "设为主会话")
        b.toolTip = isMain ? "取消主会话" : "设为主会话：之后在别的窗口长按，都接着这个对话问"
    }

    // MARK: 输入胶囊

    // MARK: 带上的东西：贴进来 / 截下来的图片和文件、指的地方

    /// 输入胶囊里带着、还没发的一样东西（跟下一句话一起发出去）：贴进来 / 截下来的图片和文件（剪贴板里的图片先存成临时 PNG），
    /// 或者用「指一处」指的一处。一样一个小标签，插在输入框句子里光标处（和字条一样；在输入框里删掉它 = 不带）
    struct Carry {
        let id: Int
        var title: String
        var symbol: String
        /// 鼠标停在标签上 / 点一下看到的：这一样到底带了什么（还在看的没有）
        var preview: ComposerPreview?
        /// 图片 / 文件的路径（指的一处没有）
        var path: String?
        /// 指的那一处取到的东西（调用方的场景）
        var payload: Any?
        /// 还在看（「正在看这里…」）
        var pending = false
        /// 光球还在路上：落下了标签才出来
        var flying = false
    }
    enum CarryTool { case pick, shot }

    private(set) var carried: [Carry] = []
    private var nextCarryID = 1
    static let carryMax = 8
    static let carryFullHelp = "已经带满 \(carryMax) 样了"
    static let carryPendingTitle = "正在看这里…"
    static let pickPlaceholder = "点一下要带上的地方，Esc 取消"
    var attachments: [String] { carried.compactMap(\.path) }
    var carryFull: Bool { carried.count >= Self.carryMax }
    /// 这会儿能往输入胶囊里带东西（改之前那句时不能：改的只是那句话）
    private var canCarry: Bool { !isClosing && !compact && editingIndex == nil }

    /// 点了「指一处」/「截一块屏幕」，或按了它们的快捷键（见 handleCarryShortcut）。还没接上（会话没建好）时两个钮是淡的
    var onCarryTool: ((CarryTool) -> Void)? { didSet { refreshCapsule() } }
    private(set) var picking = false
    /// 正在为这张卡截一块屏幕
    var capturing = false
    /// 正在往输入胶囊里带东西（指一处等着点、截屏框选着）：这时在别处点的那一下是在指 / 在框，不是「点了别处」——
    /// 卡片不收起，也不算没碰（AgentShelf 的计时）
    var isCarrying: Bool { picking || capturing }

    func setPicking(_ on: Bool) {
        guard on != picking else { return }
        picking = on
        if on { closePreview() }
        refreshCapsule()
        if on { capsule.focus(keepCaret: true) }      // 键盘留在卡片上：Esc 不指了；光标留在原处，指的那一处就插在那儿
    }

    /// 返回 true = 这一下卡片收了（哪怕这会儿带不了）
    @discardableResult
    private func requestCarry(_ tool: CarryTool) -> Bool {
        guard canCarry, onCarryTool != nil else { return false }
        touched()
        if tool == .pick, picking { onCarryTool?(.pick); return true }      // 正在指：再来一次 = 不指了
        guard !listening, !carryFull else { return true }
        onCarryTool?(tool)
        return true
    }

    /// ⌘⇧P 指一处、⌘⇧S 截一块屏幕（和字条上的一样）
    func handleCarryShortcut(_ key: String) -> Bool {
        switch key {
        case "p": return requestCarry(.pick)
        case "s": return requestCarry(.shot)
        default: return false
        }
    }

    /// 新带上的东西落在哪（CG）：下一个小标签会出现的位置
    var carryLanding: CGPoint? {
        guard window.isVisible, !capsule.isHidden, capsule.window === window else { return nil }
        return ScreenGeometry.toCG(window.convertPoint(toScreen: capsule.carryLanding))
    }

    private static func isImage(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"].contains((path as NSString).pathExtension.lowercased())
    }

    /// 带上图片 / 文件（已经带着的、带满了的不再加）。返回加了几个
    @discardableResult
    func addAttachments(_ paths: [String], screenshot: Bool = false) -> Int {
        guard canCarry else { return 0 }
        var added = 0
        for p in paths where !carried.contains(where: { $0.path == p }) && !carryFull {
            let image = Self.isImage(p)
            let bytes = (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int
            carried.append(Carry(id: nextCarryID, title: screenshot ? "截图" : (p as NSString).lastPathComponent,
                                 symbol: screenshot ? CarryTools.shotSymbol : image ? "photo" : "doc",
                                 preview: ComposerChips.preview(path: p, screenshot: screenshot, bytes: bytes), path: p))
            nextCarryID += 1
            added += 1
        }
        guard added > 0 else { return 0 }
        Log.info("AI 卡片：带上 \(added) 个\(screenshot ? "截图" : "附件")（现在 \(carried.count) 样）")
        touched()
        refreshCapsule()
        return added
    }

    /// 指了一处：先占一个位置（「正在看这里…」），取到了用 finishCarriedScene 填上。flying：光球还在路上，落下（revealCarried）标签才出来
    func beginCarriedScene(flying: Bool) -> Int? {
        guard canCarry, !carryFull else { return nil }
        let id = nextCarryID
        nextCarryID += 1
        carried.append(Carry(id: id, title: Self.carryPendingTitle, symbol: "ellipsis", pending: true, flying: flying))
        touched()
        refreshCapsule()
        return id
    }

    func revealCarried(_ id: Int) {
        guard let i = carried.firstIndex(where: { $0.id == id }), carried[i].flying else { return }
        carried[i].flying = false
        refreshCapsule()
    }

    /// 那一处取到了（payload 为 nil = 没取到：去掉）。标签已经被 ✕ 掉的不管
    func finishCarriedScene(_ id: Int, title: String, preview: ComposerPreview?, payload: Any?) {
        guard let i = carried.firstIndex(where: { $0.id == id }) else { return }
        guard let payload else {
            carried.remove(at: i)
            refreshCapsule()
            return
        }
        carried[i].pending = false
        carried[i].title = title
        carried[i].symbol = "macwindow"
        carried[i].preview = preview
        carried[i].payload = payload
        refreshCapsule()
    }

    // MARK: 小标签的预览：鼠标停在句子里的小标签上 / 点一下，看这一样到底带了什么（和字条一样的内容，见 CarryPreview.swift）

    /// 鼠标要在小标签上停这么久才出预览（划过去不算）；挪开这么久才收（挪到旁边一个、挪进浮窗里都不算挪开）
    static let previewDelay: TimeInterval = 0.35
    static let previewLeave: TimeInterval = 0.15
    private let previewPanel = CarryPreviewPanel()
    /// 开着的是哪一样的预览；pinned：点出来的，鼠标挪开也留着
    private(set) var previewID: Int?
    private(set) var previewPinned = false
    private var previewWork: DispatchWorkItem?
    private var previewWatch: Timer?
    private var hoveredToken: Int?
    private var mouseInPreview = false
    /// 开着的预览写的什么（自测用）
    var previewText: String? { previewID.flatMap(preview(of:))?.plain }
    /// 自测：卡片的窗口没显示也照走一遍（只是不真把浮窗开出来）
    var previewHeadless = false
    private var previewCanShow: Bool { (window.isVisible || previewHeadless) && capsule.window === window && !capsule.isHidden }
    /// 预览浮窗占的地方（CG 坐标）：算卡片的一部分，点在上面不是「点了别处」
    private var previewRectCG: CGRect? { previewID == nil ? nil : previewPanel.frame.map { ScreenGeometry.toCG($0) } }

    private func preview(of id: Int) -> ComposerPreview? { carried.first { $0.id == id && !$0.pending && !$0.flying }?.preview }

    /// 鼠标停到了哪个小标签上（nil = 挪开了）：停一下出预览，挪开就收。点出来留着的那个不被停出来的顶掉
    func hoverToken(_ id: Int?) {
        hoveredToken = id
        previewWork?.cancel(); previewWork = nil
        guard !isClosing, !compact, !isCarrying else { return }
        let work: DispatchWorkItem
        if let id {
            guard previewID != id, !previewPinned, preview(of: id) != nil else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredToken == id, !self.previewPinned, !self.isCarrying else { return }
                self.showPreview(id, pinned: false)
            }
            // 已经开着一个：挪到旁边那个是换过去，不用再等那么久
            DispatchQueue.main.asyncAfter(deadline: .now() + (previewID == nil ? Self.previewDelay : Self.previewLeave), execute: work)
        } else {
            guard previewID != nil, !previewPinned else { return }
            work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredToken == nil, !self.mouseInPreview, !self.previewPinned else { return }
                self.closePreview()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewLeave, execute: work)
        }
        previewWork = work
    }

    /// 点了一下小标签：出它的预览，留着；再点一下收起。鼠标停出来的预览正开着：点一下 = 留着它
    func clickToken(_ id: Int) {
        guard !isClosing, !compact, preview(of: id) != nil else { return }
        touched()
        previewWork?.cancel(); previewWork = nil
        if previewID == id {
            if previewPinned { closePreview() } else { previewPinned = true }
            return
        }
        showPreview(id, pinned: true)
    }

    private func showPreview(_ id: Int, pinned: Bool) {
        guard let p = preview(of: id), let token = capsule.tokenRect(id), previewCanShow else { return }
        previewID = id
        previewPinned = pinned
        previewPanel.onHover = { [weak self] inside in
            guard let self else { return }
            self.mouseInPreview = inside
            if !inside, self.hoveredToken == nil { self.hoverToken(nil) }
        }
        presentPreview(p, token)
        if pinned { Log.info("AI 卡片：点开小标签看带了什么（\(p.title.prefix(20))）") }
        // 开着的时候看着点：卡片收起 / 藏了、那个小标签没了就收；带的内容变了、句子换行了就跟着换
        previewWatch?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkPreview() }
        RunLoop.main.add(t, forMode: .common)
        previewWatch = t
    }

    private func checkPreview() {
        guard let id = previewID else { previewWatch?.invalidate(); previewWatch = nil; return }
        guard !isClosing, !compact, previewCanShow, let p = preview(of: id), let token = capsule.tokenRect(id) else {
            closePreview()
            return
        }
        presentPreview(p, token)
    }

    private func presentPreview(_ p: ComposerPreview, _ token: NSRect) {
        guard window.isVisible else { return }
        previewPanel.show(p, anchor: window.convertToScreen(token),
                          capsule: window.convertToScreen(capsule.convert(capsule.bounds, to: nil)), parent: window)
    }

    /// 收起预览（接着打字、发出去、Esc、那一样不带了、卡片收起）
    func closePreview() {
        previewWork?.cancel(); previewWork = nil
        previewWatch?.invalidate(); previewWatch = nil
        guard previewID != nil else { return }
        previewID = nil
        previewPinned = false
        mouseInPreview = false
        previewPanel.hide()
    }

    /// 用户在输入框里删掉了（或剪走了）哪个小标签，就不带哪一样。光球还在路上的那一样标签还没出来，不算
    private func tokensChanged() {
        guard editingIndex == nil else { return }
        let present = Set(capsule.tokenIDs)
        let gone = carried.filter { !$0.flying && !present.contains($0.id) }.map(\.id)
        guard !gone.isEmpty else { return }
        carried.removeAll { gone.contains($0.id) }
        if let id = previewID, gone.contains(id) { closePreview() }
        Log.info("AI 卡片：输入框里删掉了 \(gone.count) 个小标签，不带了（现在带 \(carried.count) 样）")
    }

    /// 带着的每一样在输入框的句子里都有一个小标签：缺的插在光标处，对应的东西没了的去掉，字变了的跟着换。
    /// 改之前那句时输入框里放的是那句话，不摆（原来的那份连标签存在 draftBeforeEdit 里）
    private func syncTokens() {
        guard editingIndex == nil else { return }
        let want = carried.filter { !$0.flying }
        for id in capsule.tokenIDs where !want.contains(where: { $0.id == id }) { capsule.removeToken(id) }
        for c in want {
            capsule.insertToken(id: c.id, label: c.title, symbol: c.symbol, dim: c.pending)
        }
        if let id = previewID, preview(of: id) == nil { closePreview() }      // 开着预览的那一样不带了
    }

    /// 输入框里的话：句子里的小标签换成〔当前场景：…〕〔第 2 处：…〕〔附件 1：…〕，编号和随这句发出去的各处、附件的先后对得上
    /// （takeCarried 给的顺序）。还在看的那一处这一句不带，句子里也不留它
    private func composedText() -> String {
        let ready = carried.filter { !$0.pending }
        let scenes = ready.filter { $0.payload != nil }, files = ready.filter { $0.path != nil }
        return capsule.text { id in
            if let i = scenes.firstIndex(where: { $0.id == id }) { return CarryTools.mention(scene: i, title: scenes[i].title) }
            if let j = files.firstIndex(where: { $0.id == id }) { return CarryTools.mention(file: j, title: files[j].title) }
            return nil
        }.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 接回失败后从记录重试，保留刚才在同一张卡里写下、尚未发送的内容。
    func recoverInput(from previous: AgentCardShell) {
        guard previous !== self, previous.isClosing, !isClosing,
              let conversationKey, conversationKey == previous.conversationKey,
              capsule.draft.length == 0, carried.isEmpty, notes.isEmpty else { return }
        let draft = previous.editingIndex == nil ? previous.capsule.draft : previous.draftBeforeEdit
        carried = previous.carried.filter { !$0.pending }
        capsule.setDraft(draft)
        nextCarryID = max(nextCarryID, (carried.map(\.id).max() ?? 0) + 1)
        notes = previous.filledNotes
        refreshCapsule()
        if !notes.isEmpty { scheduleFlush() }
    }

    /// 调用方发这句话之前取走（取过就清掉）：指的几处取到的东西（按带上的先后）和图片 / 文件的路径。
    /// 还在看的那一处先留着，跟下一句走
    func takeCarried() -> (scenes: [Any], files: [String]) {
        let ready = carried.filter { !$0.pending }
        guard !ready.isEmpty else { return ([], []) }
        carried.removeAll { !$0.pending }
        refreshCapsule()
        return (ready.compactMap(\.payload), ready.compactMap(\.path))
    }

    /// ⌘V：剪贴板里是文件（访达里复制的）或图片（截图、网页上复制的图）→ 收成附件；是文字就返回 false，照常粘贴
    func handlePasteShortcut() -> Bool {
        guard !isClosing, !compact, editingIndex == nil else { return false }
        let pb = NSPasteboard.general
        var paths: [String] = []
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            paths = urls.map(\.path)
        } else if pb.availableType(from: [.png, .tiff]) != nil {
            // 同时带着文字的（从文档里复制的一段带图的字）按文字粘贴；只有图、或者文字只是这张图的网址时才当图片
            let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard s.isEmpty || s.hasPrefix("http") || s.hasPrefix("file:") else { return false }
            guard let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return false }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tapkite-paste", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent("paste-\(Int(Date().timeIntervalSince1970))-\(carried.count + 1).png")
            guard (try? png.write(to: f)) != nil else { return false }
            paths = [f.path]
        }
        guard !paths.isEmpty else { return false }
        addAttachments(paths)
        capsule.focus()
        return true
    }

    /// 指的那一处还在看时按了发送：正等着它
    private var submitWaiting = false

    private func submitFromCapsule(_ text: String, waited: Int = 0) {
        guard canSubmit else { submitWaiting = false; refreshCapsule(); return }
        if waited == 0, submitWaiting { return }
        // 指的那一处还在看：等它一下（最多 2 秒），别话先发出去、东西落在后面
        if editingIndex == nil, carried.contains(where: { $0.pending }), waited < 20 {
            submitWaiting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.submitFromCapsule(text, waited: waited + 1) }
            return
        }
        submitWaiting = false
        var text = text
        // 句子里的小标签这时才换成字：等过的那一处取到了，编号才对得上
        if editingIndex == nil, !text.isEmpty { text = composedText() }
        if text.isEmpty {
            // 只写了标注：照样发（标注那几行由调用方用 takeNoteLines 接在后面）；只带了东西：替你说一句
            let ready = carried.filter { !$0.pending }
            if !ready.isEmpty && filledNotes.isEmpty {
                let files = ready.allSatisfy { $0.path != nil }
                text = ready.count > 1 ? (files ? "看一下这几个附件" : "看一下这几样") : (files ? "看一下这个" : "看一下这里")
            } else if filledNotes.isEmpty { return }
        }
        capsule.setText("")
        if editingIndex != nil { if !text.isEmpty { submitEdit(text) }; return }     // 改的是之前那句：空的不发（标注留着，随下一句）
        if !text.isEmpty, handleLocalCommand(text) { return }      // 「插进去」「就这么回」：本地按插入，不发给 Agent
        refreshCapsule()
        onFollowUp?(text)
    }

    func hiddenContext(includeLedger: Bool) -> String? {
        var parts: [String] = []
        if !sentNotes.isEmpty {
            parts.append("【卡片标注】下面这句里「标注「…」」那几行是用户写在卡片上的：" + sentNotes.map { "「\($0.title)」（id: \($0.id)）" }.joined(separator: "、") + "。")
            sentNotes = []
        }
        if includeLedger {
            // 账本：这一轮的卡片（含带过来的；这一轮自己还没卡片时连上一轮的一起看），只报变了的
            var list = current.cardStates
            if current.order.isEmpty && rounds.count > 1 {
                let seen = Set(list.map(\.0.id))
                list = rounds[rounds.count - 2].cardStates.filter { !seen.contains($0.0.id) } + list
            }
            if let l = ledger.report(list) { parts.append(l) }
            // 卡片栏里现在摆着的（这一轮的 + 带过来的）：每次带全，Agent 才知道要不要更新 / 撤回前面的
            let r = current
            let shown = r.allIDs.filter { !r.permIDs.contains($0) }.compactMap { id in r.cards[id].flatMap { c in r.states[id].map { (c, $0) } } }
            if let inv = AICardLedger.inventory(shown.filter { $0.1.usedAt == nil }) { parts.append(inv) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func stop() {
        guard running, !stopping else { return }
        stopping = true
        refreshCapsule()
        onStop?()
    }

    private func refreshCapsule() {
        syncTokens()
        let noted = filledNotes
        let mode: AgentInputCapsule.Mode = listening ? .rec : capsule.hasText || !carried.isEmpty || !noted.isEmpty ? .send : running ? .stop : .mic
        capsule.allowsEmptySubmit = !carried.isEmpty || !noted.isEmpty
        capsule.setMode(mode, running: running, stopping: stopping, canSubmit: canSubmit)
        capsule.setTools(shown: canCarry, full: carryFull, picking: picking, busy: listening || onCarryTool == nil, fullHelp: Self.carryFullHelp)
        let placeholder: String
        if listening { placeholder = revoicing && holdRevoice ? "松开发送，滑开取消" : "正在听…" }
        else if revoicing { placeholder = "说完再点一下发送" }
        else if editingIndex != nil { placeholder = "修改后发送…" }
        else if picking { placeholder = Self.pickPlaceholder }
        else if !noted.isEmpty { placeholder = "补一句一起发，或直接发送" }
        else if !carried.isEmpty { placeholder = "说说要拿它做什么（直接发也行）" }
        else if running { placeholder = "插话：按住说，或轻点输入" }
        else if !pending.isEmpty { placeholder = "或者直接说你想怎么做" }
        else if pendingReplacement { placeholder = "原会话未接回，发送时将附上原记录" }
        else { placeholder = "接着问，或按住说话" }
        capsule.setPlaceholder(placeholder)
        // 输入框上面那排小标签：改之前那句时只有「修改这句」；否则标注了哪几张卡
        var chips: [AgentInputCapsule.Chip] = []
        if let k = editingIndex {
            let which = k == rounds.count - 1 ? "这句" : "第 \(k + 1) 句"
            chips.append(.init(key: "edit", text: revoicing ? "重说\(which)" : "修改\(which)", closeLabel: revoicing ? "取消重说" : "取消修改"))
        } else {
            if !noted.isEmpty {
                // 标注了哪几张卡：一张写标题，几张写「标注 2 张：A、B」（放不下省略，鼠标停上去看全的）
                let titles = noted.map(\.title)
                let text = titles.count == 1 ? "标注「\(titles[0])」" : "标注 \(titles.count) 张：" + titles.joined(separator: "、")
                chips.append(.init(key: "notes", text: text, symbol: "square.and.pencil", closeLabel: "去掉标注", tip: text))
            }
            // 带上的东西不在这一排：是句子里的小标签（syncTokens）
        }
        capsule.setChips(chips)
        // 字多了折行、标签占了地方：输入胶囊要的高度变了 → 重排（卡片跟着长高 / 变矮）
        if capsule.fittingHeight(forWidth: columnWidth) != capsuleHeight { scheduleFlush(animated: true) }
    }

    // MARK: 关闭 / 键盘

    func close(animated: Bool) {
        guard !isClosing else { return }
        isClosing = true
        if isMain {
            isMain = false      // 关掉主会话 = 解除：之后长按又按判断接着问 / 新开
            Log.info("AI 卡片：关掉了主会话 → 解除锁定")
        }
        liveTimer?.invalidate()
        liveTimer = nil
        retryTimer?.invalidate()
        retryTimer = nil
        if let o = linkObserver { NotificationCenter.default.removeObserver(o); linkObserver = nil }
        batch = nil         // 关掉了：还在撤销期里的不交出去（会话也跟着关）
        batchGen += 1
        let waiting = pending
        pending.removeAll()
        for (_, p) in waiting { p.completion(nil) }   // 待确认的权限一律回调 nil
        if !closeNotified {
            closeNotified = true
            onClose?()
        }
        // 关掉了：画布都停掉（网页进程关掉），放大的也收起；改画布的那几件不再查
        enlarge?.close()
        rail.tearDownCanvases()
        canvasPrechecks.removeAll()
        canvasUpdateRounds.removeAll()
        let finalize = { [weak self] in
            guard let self, !self.finalized else { return }
            self.finalized = true
            self.window.removeChildWindow(self.rail.window)
            self.rail.window.orderOut(nil)
            self.window.orderOut(nil)
            self.root.layer?.removeAllAnimations()
            self.onClosed?(self)
        }
        guard animated else { finalize(); return }
        // 兜底：显示器休眠 / 锁屏时窗口动画不推进、完成回调不触发（动画 0.16 秒，稍等一点就收尾）。
        // 关闭不跟收拢那一档（200ms）：测试和随航上连着点的节奏按 0.3 秒一步，0.16 + 兜底 0.22 秒留足余量
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { finalize() }
        if let layer = root.layer, !AgentShellStyle.reduceMotion {
            let a = CABasicAnimation(keyPath: "transform")
            a.toValue = NSValue(caTransform3D: Self.centeredScale(0.97, in: layer))
            a.duration = 0.16
            a.timingFunction = AIMotion.easeIn
            a.fillMode = .forwards
            a.isRemovedOnCompletion = false
            layer.add(a, forKey: "shrink")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = AIMotion.easeIn
            window.animator().alphaValue = 0
            rail.window.animator().alphaValue = 0
        }, completionHandler: { finalize() })
    }

    /// ESC：开着小标签的预览 → 收起预览；正在写标注 → 不写了；正在修改 / 重说 → 取消；语音追问中 → 停掉不发；输入框有字 → 清空；有标注 → 全去掉；
    /// 点开的问题全文 → 收起；否则关闭卡片
    func handleEscape() {
        if cancelTrialCards() { return }
        if enlarge?.isOpen == true { enlarge?.close(); return }
        if previewID != nil { closePreview(); return }      // 开着小标签的预览：先收它
        if let id = noteEditing { cancelNote(id); return }
        if editingIndex != nil { cancelEdit(); return }
        if listening { onFollowUpVoiceCancel?(); return }
        if picking { onCarryTool?(.pick); return }      // 正在指一处：不指了
        if capsule.hasText { capsule.setText(""); refreshCapsule(); return }
        if !filledNotes.isEmpty { clearNotes(); return }
        if detailOpen { toggleDetail(); return }
        userShelve()
    }

    /// 试跑中按 Esc 停止。普通权限的收起和关闭沿用原来的行为。
    @discardableResult private func cancelTrialCards() -> Bool {
        let trials = pending.compactMap { $0.value.trial ? $0.key : nil }
        for id in trials { resolvePermission(id, optionId: pending[id]?.reject, line: "已取消") }
        if !trials.isEmpty { flush(animated: true) }
        return !trials.isEmpty
    }

    func handleCloseShortcut() { cancelTrialCards(); userShelve() }

    /// 「–」/ Esc / ⌘W：收到右上角（任务照跑，做没做完都行）；没有胶囊架（规矩关着）时关闭
    func userShelve() {
        if shelf?.enabled == true { shelf?.requestShelve(self) } else { close(animated: true) }
    }

    /// 还在跑时点了一下 ✕：这个时间之前再点一下才停下关掉（按钮这期间写着「停下并关闭」）
    private var closeArmedUntil: CFTimeInterval = 0
    private var closeArmed: Bool { CACurrentMediaTime() < closeArmedUntil }

    /// 「✕」：关闭（进「最近」、对话记录里还在，随时能重新打开；主会话关掉就解除）。
    /// 还在跑（这一轮、后台任务、交回去等回报的）：关掉会停下，第一下先问「停下并关闭」，3 秒内再点才真的关
    func closeTapped() {
        if isWorking, shelf?.enabled == true, !closeArmed {
            closeArmedUntil = CACurrentMediaTime() + 3
            Log.info("AI 卡片：还在跑，点了 ✕ → 按钮变「停下并关闭」，3 秒内再点才关")
            refreshCloseButton()
            scheduleFlush(animated: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.05) { [weak self] in
                guard let self, !self.isClosing, !self.closeArmed else { return }
                self.refreshCloseButton()
                self.scheduleFlush(animated: true)
            }
            return
        }
        if isWorking { Log.info("AI 卡片：停下并关闭") }
        close(animated: true)
    }

    func refreshCloseButton() {
        minBlock.isHidden = shelf?.enabled != true
        let armed = closeArmed
        let b = closeBlock.button
        let label = armed ? "停下并关闭" : "关闭"
        guard b.accessibilityLabel() != label else { return }
        b.setAccessibilityLabel(label)
        b.title = armed ? "停下并关闭" : nil
        b.baseTint = armed ? AgentShellStyle.amber : AgentShellStyle.t1
        b.toolTip = armed ? "还在跑：再点一下停下并关闭" : "关闭"
    }

    /// 顶上一排圆钮（从左到右）
    private var topButtons: [AgentCircleButton] {
        minBlock.isHidden ? [mainBlock, pinBlock, closeBlock] : [mainBlock, pinBlock, minBlock, closeBlock]
    }

    /// ⌘C：第一响应者是有选中文字的文本视图 → 复制选中内容；否则复制这一轮的结论
    func handleCopyShortcut() {
        if let tv = window.firstResponder as? NSTextView, tv.selectedRange().length > 0 { tv.copy(nil); return }
        Self.copy(current.conclusion)
    }

    private func notifyStateChanged() { onStateChanged?(self) }

    // MARK: 命中（全屏层转来的触摸）

    /// 看得见的各块（CG）：中间一列 + 卡片栏
    func blockRectsCG() -> [CGRect] {
        guard window.isVisible, !isClosing else { return [] }
        var out: [CGRect] = []
        for b in [pill, mainBlock, pinBlock, minBlock, closeBlock, nextRow, capsule, stickyBar] as [NSView] where !b.isHidden {
            out.append(ScreenGeometry.toCG(window.convertToScreen(b.convert(b.bounds, to: nil))))
        }
        let vis = midScroll.contentView.bounds
        let box = NSRect(x: vis.minX, y: vis.minY + M.gap, width: vis.width, height: max(0, vis.height - 2 * M.gap))
        for b in midBlocks {
            let r = b.frame.intersection(box)
            guard !r.isNull, r.height > 1 else { continue }
            out.append(ScreenGeometry.toCG(window.convertToScreen(midDoc.convert(r, to: nil))))
        }
        if let e = enlarge?.blockRectCG { out.append(e) }      // 放大的画布也算卡片（点了不收起、触摸转给它）
        if let p = previewRectCG { out.append(p) }             // 小标签的预览浮窗也算（在里面滚着看，不是点了别处）
        return out + rail.blockRectsCG()
    }

    func hits(_ p: CGPoint) -> Bool { blockRectsCG().contains { $0.contains(p) } || resizeEdge(at: p) != nil }

    var pillRectCG: CGRect { ScreenGeometry.toCG(window.convertToScreen(pill.convert(pill.bounds, to: nil))) }

    /// 问题胶囊（拖动挪卡片）、左右边框（拖动改宽度）和底边（拖动改高度）
    func onDragHandle(_ p: CGPoint) -> Bool { pillRectCG.contains(p) || resizeEdge(at: p) != nil }
    func canTouchDrag(at p: CGPoint) -> Bool { onDragHandle(p) }

    func touchDragBegan(at p: CGPoint) {
        if let e = resizeEdge(at: p) { beginResize(e, at: p) } else { beginDrag(ScreenGeometry.toNS(p)) }
    }
    var wantsOutsideClicks: Bool {
        guard shelf?.enabled == true else { return isDismissable }
        return !isPinned && !isClosing && window.isVisible && (dock == .float || (dock == .expanded && !compact))
    }
    /// 点别处：规矩开着交给胶囊架（有没办完的收到右上角、什么都没了关闭、精简卡不理）；关着照旧（空闲且没钉住才收起）
    func outsideClicked(respectingGrace: Bool) {
        if respectingGrace && CACurrentMediaTime() - shownAt < 0.3 { return }
        if isCarrying { return }      // 正在指一处 / 截屏：这一下是指的那一点
        guard let s = shelf, s.enabled else {
            if isDismissable { close(animated: true) }
            return
        }
        s.outsideClicked(self)
    }
    /// 开新卡了：规矩开着时手边那张有内容的收到右上角、空的关掉；关着照旧
    func makeWay() {
        guard let s = shelf, s.enabled else {
            if isDismissable { close(animated: true) }
            return
        }
        s.makeWay(self)
    }
    func touchDragMoved(to p: CGPoint) { if resize != nil { moveResize(to: p) } else { moveDrag(ScreenGeometry.toNS(p)) } }
    func touchDragEnded() { if resize != nil { endResize() } else { endDrag() } }

    /// 长按：先看是不是能按住的按钮（输入胶囊 = 按住说话、重说），再看是不是卡片栏里的卡（直接触发长按 = 引用）
    func touchHoldBegan(at p: CGPoint) -> Bool {
        if let t = holdButton(at: p) {
            t.button.touchHoldBegan(anchor: t.anchor)
            heldButton = t.button
            return true
        }
        if let c = rail.cardView(at: p), c.performLongPress(atWindowPoint: rail.windowPoint(p)) { return true }
        return false
    }
    func touchHoldMoved(to p: CGPoint) { heldButton?.touchHoldMoved(toScreen: p) }
    func touchHoldEnded(at p: CGPoint) { heldButton?.touchHoldEnded(atScreen: p); heldButton = nil }

    private func holdButton(at p: CGPoint) -> (button: AnswerIconButton, anchor: NSView?)? {
        // hitTest 要的是父视图（窗口）坐标
        guard window.isVisible, let hit = root.hitTest(window.convertPoint(fromScreen: ScreenGeometry.toNS(p))) else { return nil }
        var v: NSView? = hit
        while let cur = v {
            if let b = cur as? AnswerIconButton, b.supportsTouchHold { return (b, nil) }
            if let proxy = cur as? TouchHoldProxy, let t = proxy.touchHoldTarget(for: hit) { return (t.button, t.anchor) }
            v = cur.superview
        }
        return nil
    }

    // MARK: 拖动（问题胶囊；拖动即钉住）

    @objc private func pillPan(_ g: NSPanGestureRecognizer) {
        let sp = window.convertPoint(toScreen: g.location(in: nil))
        switch g.state {
        case .began: beginDrag(sp)
        case .changed: moveDrag(sp)
        case .ended, .cancelled, .failed: endDrag()
        default: break
        }
    }

    @objc private func pillClick(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        toggleDetail()
    }

    private func beginDrag(_ sp: NSPoint) {
        touched()
        shelf?.pillDragBegan(self)      // 右上角展开着的：拖出来就是一张独立的卡
        if !isPinned { setPinned(true) }
        userMoved = true
        if spreadL0 != nil { spreadDragged = true }
        drag = (sp, window.frame.origin)
        dragLast = sp
    }

    private func moveDrag(_ sp: NSPoint) {
        guard let d = drag else { return }
        dragLast = sp
        window.setFrameOrigin(NSPoint(x: d.origin.x + sp.x - d.start.x, y: d.origin.y + sp.y - d.start.y))   // 卡片栏是子窗口，跟着走
        shelf?.pillDragMoved(self, to: ScreenGeometry.toCG(sp))     // 拖到右上角：虚线框
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        let f = ScreenGeometry.toCG(window.frame)
        let tl = CGPoint(x: f.minX + M.margin.left, y: f.minY + M.margin.top)
        placement = .free(tl)
        columnLeft = tl.x
        // 松手在右上角的虚线框里：收回胶囊、取消钉住
        if let p = dragLast, shelf?.pillDragEnded(self, at: ScreenGeometry.toCG(p)) == true { return }
        flush(animated: false)
    }

    // MARK: 拖左右边框改宽度、拖底边改高度（鼠标在边上那条 AgentResizeEdge 上拖；全屏层转来的触摸走 touchDragBegan）

    enum ResizeEdge { case left, right, bottom }
    static let minColumn: CGFloat = 320
    static let maxColumn: CGFloat = 760
    /// 边框两边各多宽算「在边上」（手指比指针粗，触摸多给一点）
    static let edgeGrab: CGFloat = 6
    static let edgeTouch: CGFloat = 9

    /// 新开的卡多宽：上次拖到的宽度（没拖过 = 360）
    static var preferredColumnWidth: CGFloat {
        let w = CGFloat(Settings.shared.aiCardColumnWidth)
        return w > 0 ? min(max(w, minColumn), maxColumn) : M.column
    }

    /// 底边两头各让开多少（圆角那一段不算，免得和左右边框抢）
    static let bottomEdgeInset: CGFloat = 26
    /// 高度上限最矮多少（问题那一行 + 中间至少一截 + 输入胶囊）
    static let minColumnHeight: CGFloat = 220

    /// 新开的卡的高度上限：上次拖到的（没拖过 = nil，按屏幕可见高度的 76%）
    static var preferredColumnHeight: CGFloat? {
        let h = CGFloat(Settings.shared.aiCardColumnHeight)
        return h > 0 ? max(h, minColumnHeight) : nil
    }

    /// 整列最高多高：拖过底边按拖到的（不超过这块屏幕放得下的），没拖过是可见高度的 76%
    static func columnHeightLimit(cap: CGFloat?, visible vis: CGRect) -> CGFloat {
        let fit = floor(vis.height - 16)
        guard let cap else { return min(fit, floor(vis.height * M.maxHeightRatio)) }
        return min(fit, max(minColumnHeight, cap))
    }

    /// 点（CG）在哪条边框上：问题那一行下面，中间一列左右边各 edgeTouch 以内；输入胶囊下沿上下 edgeTouch 以内（两头让开圆角）。
    /// 右上角展开着的只有左边能拖（右边贴着屏幕）
    func resizeEdge(at p: CGPoint) -> ResizeEdge? {
        guard window.isVisible, !isClosing, !blocksHidden, colFrame.width > 0, drag == nil else { return nil }
        let col = colFrame, slop = Self.edgeTouch
        if abs(p.y - col.maxY) <= slop, p.x >= col.minX + Self.bottomEdgeInset, p.x <= col.maxX - Self.bottomEdgeInset { return .bottom }
        guard p.y >= col.minY + M.row + M.gap, p.y <= col.maxY else { return nil }
        if abs(p.x - col.minX) <= slop { return .left }
        if !isDocked, abs(p.x - col.maxX) <= slop { return .right }
        return nil
    }

    /// 边框那几条跟着中间一列放（窗口坐标；问题那一行不算，那里是拖动卡片和三个圆钮）
    private func placeResizeEdges() {
        let win = ScreenGeometry.toCG(window.frame), col = colFrame, g = Self.edgeGrab
        let top = col.minY + M.row + M.gap - win.minY
        let h = max(0, col.maxY - win.minY - top)
        leftEdge.frame = NSRect(x: col.minX - win.minX - g, y: top, width: 2 * g, height: h)
        rightEdge.frame = NSRect(x: col.maxX - win.minX - g, y: top, width: 2 * g, height: h)
        rightEdge.isHidden = isDocked
        let inset = Self.bottomEdgeInset
        bottomEdge.frame = NSRect(x: col.minX - win.minX + inset, y: col.maxY - win.minY - g, width: max(0, col.width - 2 * inset), height: 2 * g)
    }

    private func edgeView(_ e: ResizeEdge) -> AgentResizeEdge {
        switch e {
        case .left: return leftEdge
        case .right: return rightEdge
        case .bottom: return bottomEdge
        }
    }

    private func beginResize(_ e: ResizeEdge, at p: CGPoint) {
        guard resize == nil, drag == nil else { return }
        touched()
        resize = (e, p.x, p.y, columnWidth, colFrame.height, colFrame.minX, colFrame.maxX)
        userMoved = true                            // 卡片栏放不下时也不再自己挪这一列
        if spreadL0 != nil { spreadDragged = true } // 两列收回一列时不回到原来的位置
        edgeView(e).setActive(true, at: p)
    }

    private func moveResize(to p: CGPoint) {
        guard let r = resize else { return }
        if r.edge == .bottom {
            setHeightCap(r.height + p.y - r.startY)
        } else {
            let dx = p.x - r.startX
            setColumnWidth(r.edge == .right ? r.width + dx : r.width - dx, keeping: r.edge == .right ? .left : .right,
                           left: r.left, right: r.right, from: r.width)
        }
        edgeView(r.edge).setActive(true, at: p)
    }

    private func endResize() {
        guard let r = resize else { return }
        resize = nil
        leftEdge.setActive(false, at: nil)
        rightEdge.setActive(false, at: nil)
        bottomEdge.setActive(false, at: nil)
        if r.edge == .bottom {
            guard let cap = heightCap, cap != r.height else { return }
            Settings.shared.aiCardColumnHeight = Double(cap)
            Log.info("AI 卡片：拖底边改高度上限 → \(Int(cap))pt（这会儿 \(Int(colFrame.height))pt；新开的卡也用这个上限）")
            flush(animated: false)
            return
        }
        guard columnWidth != r.width else { return }
        Settings.shared.aiCardColumnWidth = Double(columnWidth)
        Log.info("AI 卡片：拖边框改宽度 \(Int(r.width)) → \(Int(columnWidth))pt（新开的卡也用这个宽度）")
        flush(animated: false)
    }

    /// 拖底边：顶边不动，上限跟着手指 / 指针（内容没那么高时卡片照旧按内容高，上限先记着）。不超过这块屏幕的底
    private func setHeightCap(_ want: CGFloat) {
        let vis = visibleFrame
        let top = colFrame.minY
        let room = vis.maxY - 8 - top
        let h = min(max(want, Self.minColumnHeight), max(Self.minColumnHeight, room)).rounded()
        guard h != heightCap else { return }
        heightCap = h
        // 顶边钉住：放在触点上方的（底边贴着触点）改成按左上角放，不然一变高顶边就往上跑
        if !isDocked {
            columnLeft = colFrame.minX
            placement = .free(CGPoint(x: colFrame.minX, y: top))
        }
        layout(animated: false)
    }

    /// 双击底边：高度上限回到默认（屏幕可见高度的 76%），新开的卡也回到默认
    func resetColumnHeight() {
        guard resize == nil, heightCap != nil else { return }
        touched()
        heightCap = nil
        Settings.shared.aiCardColumnHeight = 0
        Log.info("AI 卡片：双击底边 → 高度上限回到默认（屏幕可见高度的 \(Int(M.maxHeightRatio * 100))%）")
        flush(animated: true)
    }

    /// 双击边框：回到默认的 360（另一边不动），新开的卡也回到默认
    func resetColumnWidth(keeping fixed: ResizeEdge) {
        guard resize == nil, columnWidth != M.column else { return }
        touched()
        userMoved = true
        if spreadL0 != nil { spreadDragged = true }
        setColumnWidth(M.column, keeping: fixed, left: colFrame.minX, right: colFrame.maxX, from: columnWidth)
        Settings.shared.aiCardColumnWidth = 0
        Log.info("AI 卡片：双击边框 → 宽度回到 \(Int(M.column))pt")
    }

    /// 改宽度：fixed 那一边不动；不超过 320–760，也不把卡片栏挤出屏幕（已经比能放的宽了就不再往宽里拖，但不会一碰就变窄）
    private func setColumnWidth(_ want: CGFloat, keeping fixed: ResizeEdge, left: CGFloat, right: CGFloat, from start: CGFloat) {
        let vis = visibleFrame
        let railNeed: CGFloat = lastRail != nil ? M.railGap + rail.currentWidth : 0
        let room: CGFloat
        if fixed == .left {
            room = vis.maxX - M.screenMargin - (railSide == .right ? railNeed : 0) - left
        } else {
            room = right - (vis.minX + M.screenMargin) - (railSide == .left ? railNeed : 0)
        }
        let hi = max(min(start, Self.maxColumn), min(Self.maxColumn, room))
        let w = min(max(want, Self.minColumn), max(Self.minColumn, hi)).rounded()
        guard w != columnWidth else { return }
        columnWidth = w
        if !isDocked {                              // 右上角展开着的：右边贴着屏幕，左边跟着宽度走（layout 里算）
            let l = fixed == .left ? left : right - w
            columnLeft = l
            if case .free(let tl) = placement { placement = .free(CGPoint(x: l, y: tl.y)) }
        }
        layout(animated: false)
    }

    // MARK: 右上角（阶段 4a；规矩在 AgentShelf）

    /// 碰了一下（任何操作）：1 分钟从头算、不在跑就算看过、变淡的恢复、精简卡变完整卡
    func touched() {
        guard !isClosing else { return }
        lastTouched = Date()
        shelf?.touched(self)
    }

    var isListening: Bool { listening }
    var isDragging: Bool { drag != nil || resize != nil }

    /// 在干活：这一轮在跑、卡片上点的在办、一摞里有待发的、交回 Agent 的在等回报 / 等着重试
    var isWorking: Bool {
        running || current.hasBusyCards || batch != nil || handoffs.values.contains { $0.phase != .failed } || !backgroundTasks.isEmpty
    }

    /// 有没发出去的：打了一半的字、带上的东西、卡片上的标注
    var hasUnsent: Bool { capsule.draft.length > 0 || !carried.isEmpty || !notes.isEmpty || editingIndex != nil }

    /// Agent 停下来了，但它放到后台的东西（命令、监视…）还在跑：跑完它会自己接着做
    private(set) var backgroundTasks: [String] = []
    func setBackgroundTasks(_ names: [String]) {
        guard !isClosing, names != backgroundTasks else { return }
        backgroundTasks = names
        Log.info("AI 卡片：后台还在跑 \(names.count) 件\(names.first.map { "（\($0)\(names.count > 1 ? " 等" : "")）" } ?? "")")
        // 后台都跑完了：一般 Agent 马上自己接着做、做完回报。等 20 秒它还没动静，交回去还在等的才按「没回报」处理
        if names.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, !self.isClosing, !self.running, self.backgroundTasks.isEmpty else { return }
                let waiting = self.handoffs.values.filter { $0.phase == .waiting }
                guard !waiting.isEmpty else { return }
                for h in waiting { self.handoffFailed(h, reason: "没回报") }
                self.notifyStateChanged()
                self.flush(animated: true)
            }
        }
        conclusionKey = ""
        notifyStateChanged()
        flush(animated: true)
    }
    /// 「后台还在跑 2 件：上传数据集 等」
    private var backgroundLine: String? {
        guard let first = backgroundTasks.first else { return nil }
        let name = first.count > 24 ? String(first.prefix(24)) + "…" : first
        return "后台还在跑 \(backgroundTasks.count) 件：\(name)" + (backgroundTasks.count > 1 ? " 等" : "")
    }

    /// 还没拍板的决策卡的状态（这一轮的 + 带过来的；一摞里的也算；权限确认卡另算）
    private var undecidedStates: [AICardState] {
        let r = current
        return r.allIDs.compactMap { id in
            guard let c = r.cards[id], let st = r.states[id], c.isDecision else { return nil }
            let open = st.usedAt == nil && !st.isDecided && st.busy.isEmpty && st.dropped == nil && !st.stale && st.deckPending == nil && st.failed == nil
                && !st.talked
            return open ? st : nil
        }
    }

    /// 还没拍的板
    var undecidedCount: Int { undecidedStates.count }

    /// 没成功的交回（琥珀「重试」）。你看到以后直接在对话里说了话的不算（talked：不再催，卡上的「重试」还在）
    private var failedHandoffs: [AgentHandoff] {
        handoffs.values.filter { h in
            h.phase == .failed && !(rounds.last(where: { $0.states[h.cardId] != nil })?.states[h.cardId]?.talked ?? false)
        }
    }

    /// 交回 Agent 的、自动重试也没成功的
    var failedCount: Int { failedHandoffs.count }

    /// 你点开这段对话以后才有的（没拍的板、没成功的交回）：收着时只有这些让右上角闪琥珀；点开看过的还在、只是不再催
    private var newUndecidedCount: Int { undecidedStates.filter { !$0.acknowledged }.count }
    private var newFailedCount: Int { failedHandoffs.filter { !$0.acknowledged }.count }

    /// 点开了这段对话：眼前没拍的板、没成功的交回都算你看过了，收起来以后不再为它们闪琥珀（换了新版 / 又没成功会重新算）。
    /// 等你确认的权限不算：Agent 卡在那儿等你，照样一直催
    func acknowledgeOutstanding() {
        var n = 0
        for st in undecidedStates where !st.acknowledged { st.ackVersion = st.version; n += 1 }
        for h in failedHandoffs where !h.acknowledged { h.acknowledged = true; n += 1 }
        guard n > 0 else { return }
        Log.info("AI 卡片：点开看过了，\(n) 件没拍板 / 没成功的收起来以后不再闪琥珀")
        notifyStateChanged()
        scheduleFlush()     // 对话记录里也记上（重新打开、重启放回后不再闪）
    }

    /// 要你动手（右上角闪琥珀、收着时自己展开）：等你确认的权限，你点开以后才有的没拍的板、没成功的交回
    var needsYou: Bool { !pending.isEmpty || newUndecidedCount > 0 || newFailedCount > 0 }

    /// 还有没办完的（点别处 / 开新对话时不关，收到右上角；不归档）：看过没拍的板、没成功的交回也算
    var hasOutstanding: Bool {
        isWorking || !pending.isEmpty || undecidedCount > 0 || failedCount > 0 || current.deckRows.contains { $0.phase == .pending }
    }

    /// 要找你：要你动手的，或者做完了你还没看
    var wantsAttention: Bool { needsYou || (!isWorking && !seen) }

    /// 有你没看过的（不变淡、不归档）：做完了还没看，或者边做边报里有没看过的卡
    var hasUnseen: Bool { !seen || current.cardStates.contains { $0.1.isUnseen } }

    /// 有东西（开新对话时手边那张收到右上角，而不是关掉）
    var hasContent: Bool {
        rounds.count > 1 || rounds.contains { !$0.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.order.isEmpty }
    }

    /// 胶囊上写的对话主题（第一句问的话）
    var topic: String {
        let q = (rounds.first?.question ?? "").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return q.count > 40 ? String(q.prefix(40)) + "…" : q
    }

    /// 中间一列 + 卡片栏占的地方（CG）
    var occupiedFrameCG: CGRect { railFrameCG.map { colFrame.union($0) } ?? colFrame }

    /// 停下这一轮（任务面板里的 ■、往右划走在跑的）
    func requestStop() { stop() }

    /// 刚出现（点别处的 0.3 秒宽限从这时算）
    func markShown() { shownAt = CACurrentMediaTime() }

    /// 胶囊下面那行字（实时的这一步）和右边的小记号（照稿里 capStatus / capInd）
    func shelfStatus() -> AgentShelfStatus {
        let r = current
        if let h = busyHandoff(r), !running { return .init(line: h.action.busy ?? (h.action.title + "…"), ind: "…") }
        if let pid = r.permIDs.first(where: { pending[$0] != nil }) {
            if pending[pid]?.trial == true, let c = r.cards[pid], !c.actions.contains(where: { $0.kind == .allow }) {
                return .init(line: c.title, ind: "…")
            }
            return .init(line: "等你确认：" + (r.cards[pid]?.title ?? ""), ind: "!", tone: .amber)
        }
        if running {
            var ind = ""
            if !r.cardPlan.isEmpty { let (n, k, _, _) = planCounts(r); ind = "\(k)/\(n)" }
            let t = process.currentTitle
            return .init(line: t.isEmpty ? "正在思考…" : t, ind: ind)
        }
        if r.stopped { return .init(line: "已停止", ind: "") }
        if let b = backgroundLine { return .init(line: b + " · 跑完会接着做", ind: "…") }
        // 点开看过的照样写出来，只是不再琥珀
        let f = failedCount
        if f > 0 { return .init(line: "\(f) 件没成功 · 点开看", ind: "!", tone: newFailedCount > 0 ? .amber : .plain) }
        let bg = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        let u = undecidedCount
        if u > 0 { return .init(line: "还有 \(u) 件要你拍板" + (bg > 0 ? " · 后台在做 \(bg) 件" : ""), ind: "\(u)", tone: newUndecidedCount > 0 ? .amber : .plain) }
        if let b = batch { return .init(line: "马上交出去 \(b.rows.count) 件", ind: "…") }
        if bg > 0 || r.hasBusyCards { return .init(line: "后台在处理 \(max(bg, 1)) 件", ind: "…") }
        if !r.errors.isEmpty { return .init(line: "出错了 · 点开看", ind: "!", tone: seen ? .plain : .amber) }
        let blue = r.cardStates.contains { $0.1.isUnseen }
        return seen ? .init(line: "已完成", ind: "✓", tone: blue ? .blue : .green) : .init(line: "完成了 · 点开看", ind: "●", tone: .amber)
    }

    /// 放到右上角展开（贴着这块屏幕的右上角，卡片栏放左边）；hideBlocks：各块先藏着，等飞过来的胶囊落地再出来
    func showDocked(on screen: NSScreen, hideBlocks: Bool) {
        placement = .docked(ScreenGeometry.visibleFrameCG(screen))
        railSide = .left
        showWindows(hideBlocks: hideBlocks)
    }

    /// 拖出来：块区左上角放在 tl（CG）
    func showFree(topLeft tl: CGPoint, hideBlocks: Bool) {
        placement = .free(tl)
        columnLeft = tl.x
        userMoved = true
        showWindows(hideBlocks: hideBlocks)
    }

    private func showWindows(hideBlocks: Bool) {
        guard !isClosing else { return }
        resetDockAnimations()
        window.alphaValue = 0
        window.orderFrontRegardless()       // 不抢焦点（不成为 key）
        SpaceGuard.ensureVisible(window, "对话卡片")
        flush(animated: false)
        // 中间四块不管现在在不在列里都一起藏 / 露（见 blocksHidden）
        for b in allBlocks { b.alphaValue = hideBlocks ? 0 : 1 }
        blocksHidden = hideBlocks
        rail.window.alphaValue = hideBlocks ? 0 : 1
        window.alphaValue = 1
        shownAt = CACurrentMediaTime()
        // 藏着等落地：落地的回调没来（飞行被打断之类）也不能一直藏着
        if hideBlocks {
            let at = shownAt
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.isClosing, self.blocksHidden, self.shownAt == at, self.window.isVisible else { return }
                Log.info("AI 卡片：各块藏着等胶囊落地，2 秒了还没露出来 → 直接露出来")
                self.revealBlocks(fast: true)
            }
        }
        window.refreshShadow(settle: 0.3)
    }

    /// 减弱动态效果：不飞，150ms 淡入
    func fadeIn() {
        guard !isClosing else { return }
        window.alphaValue = 0
        rail.window.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.reducedFade
            window.animator().alphaValue = 1
            rail.window.animator().alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, !self.isClosing else { return }
            self.window.alphaValue = 1
            self.rail.window.alphaValue = 1
        }
    }

    /// 飞过来的胶囊落地了：问题胶囊露出来，其余各块依次出现（错开 45ms；换「下一个」时 28ms）
    func revealBlocks(fast: Bool) {
        guard !isClosing, window.isVisible else { return }
        blocksHidden = false
        pill.alphaValue = 1
        // 藏着的这一会儿被拿出列的块（刚开了新一轮、回答块暂时不在）也要露出来：不然它重新排进来时还是透明的
        for b in [detail, history, process, conclusion] as [NSView] where !midBlocks.contains(where: { $0 === b }) { b.alphaValue = 1 }
        let parts = ([mainBlock, pinBlock, minBlock, closeBlock] as [NSView]) + midBlocks + ([nextRow, capsule] as [NSView])
        var i = 0
        for b in parts where !b.isHidden {
            b.alphaValue = 1
            AgentShellStyle.appear(b, delay: Double(i) * (fast ? 0.028 : AIMotion.stagger))
            i += 1
        }
        for b in parts where b.isHidden { b.alphaValue = 1 }
        if rail.window.parent != nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AIMotion.switchFast
                rail.window.animator().alphaValue = 1
            }
        } else {
            rail.window.alphaValue = 1
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.isClosing, self.rail.window.alphaValue < 1 else { return }
            self.rail.window.alphaValue = 1
        }
        window.refreshShadow(settle: 0.5)
        scheduleBlockAudit("展开后")
    }

    /// 收拢：各块往问题胶囊收（从下往上错开 26ms，200ms ease-in），卡片栏淡出；收完回调（窗口还在，调用方拿下来）
    func converge(_ done: @escaping () -> Void) {
        guard window.isVisible, !isClosing else { done(); return }
        var called = false
        let finish = { if !called { called = true; done() } }
        if AgentShellStyle.reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = AIMotion.reducedFade
                window.animator().alphaValue = 0
                rail.window.animator().alphaValue = 0
            }, completionHandler: finish)
            // 兜底：显示器休眠时动画不推进、完成回调不来
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.reducedFade + 0.1, execute: finish)
            return
        }
        convergedAt = CACurrentMediaTime()
        let pc = window.convertToScreen(pill.convert(pill.bounds, to: nil))
        let order = ([capsule, nextRow] as [NSView]) + midBlocks.reversed().map { $0 as NSView } + ([closeBlock, minBlock, pinBlock, mainBlock] as [NSView])
        var i = 0
        for b in order where !b.isHidden && b.window != nil {
            guard let l = AIMotion.layer(b) else { continue }
            let r = window.convertToScreen(b.convert(b.bounds, to: nil))
            let dy = pc.midY - r.midY        // 屏幕坐标朝上；翻转的图层负数 = 往上
            let t = CABasicAnimation(keyPath: "transform.translation.y")
            t.toValue = -dy
            let o = CABasicAnimation(keyPath: "opacity")
            o.toValue = 0
            let sc = CABasicAnimation(keyPath: "transform.scale")
            sc.toValue = 0.92
            let g = CAAnimationGroup()
            g.animations = [t, o, sc]
            g.beginTime = CACurrentMediaTime() + Double(i) * AIMotion.collapseStagger
            g.duration = AIMotion.collapse
            g.timingFunction = AIMotion.easeIn
            g.fillMode = .both
            g.isRemovedOnCompletion = false
            l.add(g, forKey: "converge")
            i += 1
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = AIMotion.collapse
            rail.window.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.collapse + Double(i) * AIMotion.collapseStagger + 0.02, execute: finish)
    }

    /// 收起来（收到右上角 / 归档 / 换「下一个」）：两个窗口都拿下来，各块的收拢动画清掉
    func hideWindows() {
        window.removeChildWindow(rail.window)
        rail.window.orderOut(nil)
        window.orderOut(nil)
        lastRail = nil
        resetDockAnimations()
        window.alphaValue = 1
        rail.window.alphaValue = 1
    }

    private func resetDockAnimations() {
        // 中间那几块都清（不只是现在排着的 midBlocks）：收拢动画停在「透明」上不会自己拿掉，收起来以后换了一轮、
        // 结论块暂时不在列里的话就清不到它 —— 新回答到了它重新排进来，位置留着、人却是透明的（回答不见了）
        for b in allBlocks {
            b.layer?.removeAnimation(forKey: "converge")
            b.alphaValue = 1
        }
        blocksHidden = false
    }

    /// 各块先藏着、等飞过来的胶囊落地（showWindows(hideBlocks:) → revealBlocks）。这期间排进来的块跟着藏，落地时一起露
    private var blocksHidden = false
    private var convergedAt: CFTimeInterval = 0
    private var auditQueued = false

    /// 中间一列所有的块（问题全文 / 往前几轮 / 过程 / 结论不管现在在不在列里都算）
    private var allBlocks: [NSView] {
        var seen = Set<ObjectIdentifier>()
        let all = ([pill, mainBlock, pinBlock, minBlock, closeBlock, nextRow, capsule, detail, history, process, conclusion] as [NSView]) + midBlocks
        return all.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private static func blockName(_ b: NSView, in s: AgentCardShell) -> String {
        if b === s.pill { return "问题胶囊" }
        if b === s.detail { return "问题全文" }
        if b === s.history { return "往前几轮" }
        if b === s.process { return "过程" }
        if b === s.conclusion { return "回答" }
        if b === s.capsule { return "输入胶囊" }
        if b === s.nextRow { return "下一个等你的" }
        return "圆钮"
    }

    /// 查一遍：排着的块有没有哪块是看不见的（透明、收拢动画停在透明上、没大小）。有就记一行日志并修好。
    /// 「回答不见了、位置还留着」这类问题出过两回，都是某条路把块留在了透明上；下次再有别的路，日志里能看到是哪块、什么状态
    private func scheduleBlockAudit(_ why: String) {
        guard !auditQueued else { return }
        auditQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.auditQueued = false
            self.auditBlocks(why)
        }
    }

    private func auditBlocks(_ why: String) {
        // 藏着等落地、正在收拢、收着、在拖：这些时候透明是对的
        guard !isClosing, window.isVisible, !hiddenOnShelf, !blocksHidden, drag == nil,
              CACurrentMediaTime() - convergedAt > 1.2 else { return }
        var bad: [String] = []
        let shown = ([pill, capsule] as [NSView]) + midBlocks.map { $0 as NSView } + (nextRowShown ? [nextRow as NSView] : [])
        for b in shown where !b.isHidden {
            var why: [String] = []
            let stuck = b.layer?.animation(forKey: "converge") != nil
            if b.alphaValue < 0.99 { why.append("透明度 \(String(format: "%.2f", b.alphaValue))") }
            if stuck { why.append("收拢动画没清") }
            if let o = b.layer?.presentation()?.opacity, o < 0.5, b.alphaValue >= 0.99, !stuck, b.layer?.animation(forKey: "appear") == nil { why.append("图层透明度 \(String(format: "%.2f", o))") }
            if b.superview == nil { why.append("没在窗口里") }
            if b.frame.width < 4 || b.frame.height < 4 { why.append("大小 \(Int(b.frame.width))×\(Int(b.frame.height))") }
            guard !why.isEmpty else { continue }
            bad.append(Self.blockName(b, in: self) + "（" + why.joined(separator: "、") + "）")
            b.layer?.removeAnimation(forKey: "converge")
            b.layer?.removeAnimation(forKey: "appear")
            b.alphaValue = 1
            b.layer?.opacity = 1
        }
        let r = current
        // 有回答、回答块却没排进来
        if !r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, conclusion.isHidden {
            bad.append("回答（有 \(r.conclusion.count) 字，块是隐藏的）")
            conclusionKey = ""
        }
        guard !bad.isEmpty else { return }
        Log.info("AI 卡片：块看不见（\(why)；第 \(rounds.count) 轮，\(running ? "在跑" : "停着")，\(compact ? "精简卡" : "完整卡")，\(isDocked ? "右上角" : "手边")）→ \(bad.joined(separator: "；")) → 已露出来")
        flush(animated: false)
    }

    /// 中间一列现在的样子（换「下一个」时这张缩回圆点用；毛玻璃离屏画不出来，换成深色底）
    func columnSnapshot() -> NSImage? {
        guard window.isVisible else { return nil }
        let parts = ([pill, mainBlock, pinBlock, minBlock, closeBlock] as [AIGlassBlock]) + midBlocks + ([nextRow, capsule] as [AIGlassBlock])
        let shots: [(NSImage, NSRect)] = parts.compactMap { b in
            guard !b.isHidden, let img = b.snapshotImage() else { return nil }
            return (img, window.convertToScreen(b.convert(b.bounds, to: nil)))
        }
        let col = ScreenGeometry.toNS(colFrame)
        guard col.width > 0, col.height > 0 else { return nil }
        return NSImage(size: col.size, flipped: false) { _ in
            for (img, r) in shots { img.draw(in: r.offsetBy(dx: -col.minX, dy: -col.minY)) }
            return true
        }
    }

    /// 收着 / 归档：两个窗口不在屏幕上，不排位置（回来时 flush 重排）
    private var hiddenOnShelf: Bool { dock == .shelf || dock == .archived }

    // MARK: 刷新与布局

    private func scheduleFlush(animated: Bool = false) {
        flushAnimated = flushAnimated || animated
        guard !flushScheduled, !isClosing else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self, self.flushScheduled else { return }
            self.flush(animated: self.flushAnimated)
        }
    }

    func flush(animated: Bool) {
        flushScheduled = false
        flushAnimated = false
        guard !isClosing, !replaying else { return }
        settleSpent()
        refreshBlocks()
        layout(animated: animated)
        onFlushed?()
    }

    /// 各块的内容（不排位置）
    private func refreshBlocks() {
        let r = current
        pill.setQuestion(r.question, animated: swapQuestion)
        pill.icon.ring = !pending.isEmpty ? .wait : (running || r.hasBusyCards || batch != nil) ? .run : .none
        if !modelInfo.isEmpty { pill.icon.toolTip = modelInfo }

        detail.set(question: r.question)
        detail.canEdit = onEditMessage != nil && editingIndex == nil && !listening
        detail.setRevoicing(revoicing && editingIndex == rounds.count - 1)

        let earlier = Array(rounds.dropLast())
        history.canEdit = onEditMessage != nil && editingIndex == nil && !listening
        // 卡片后来怎么样了（在办 → 办好了、关掉了、结束了……）也算进去：往前的轮次里那行卡片清单跟着改
        let cardSig = earlier.map { r in r.order.map { id in r.states[id].map { "\($0.busy.count)\($0.usedLine ?? "")\($0.ended)\($0.ignored)\($0.stale)\($0.dropped != nil)" } ?? "" }.joined() }.joined(separator: "\u{1}")
        let key = earlier.map { $0.question }.joined(separator: "\u{1}") + "|\(historyOpen)|\(historyExpanded ?? -1)|\(history.canEdit)|" + cardSig
        if key != historyKey {
            historyKey = key
            history.update(items: earlier.map(historyItem), open: historyOpen, expanded: historyExpanded)
        }

        process.update(processModel(r))
        let done = !running
        var footer = done ? (r.stopped ? "已停止" : r.live ? "用时 " + AgentShellStyle.duration((r.ended ?? Date()).timeIntervalSince(r.started)) : nil) : nil
        // 停下来了但后台还有东西在跑：写在回答下面，免得以为都做完了
        if done, let b = backgroundLine { footer = "⏳ " + b + " · 跑完会接着做" }
        // 自己展开的卡（compact）：以前结论只露前几行、卡片只开一张，要「碰一下看完整内容」。现在回答和卡片都直接整个摆出来；
        // 输入胶囊也在，只是不抢键盘（你可能正在别处打字），碰一下才接键盘
        // 卡片上拍了板、交回 Agent 在办的这一段：上一条回答先折起来（只露几行），不然满屏还是旧回答，像是没开始做；办完了再放开
        var peek: String?
        if running, let seg = r.segments.last, case .cardAction = seg.kind, !r.conclusion.isEmpty, !AgentShellRound.substantial(seg.prose) { peek = "上一条回答先收起了 · 正在办你拍板的事" }
        // 结论没变就不重新渲染 Markdown（流式时每 40ms 刷一次）
        let ckey = "\(ObjectIdentifier(r).hashValue)|\(r.conclusion)|\(r.errors.joined(separator: "\u{1}"))|\(running)|\(r.stopped)|\(footer ?? "-")|\(r.order.count)|\(r.permIDs.count)|\(r.segments.count)|\(peek ?? "-")"
        if ckey != conclusionKey {
            conclusionKey = ckey
            let text = conclusionText(r)
            conclusion.update(text: text, footer: compact ? nil : footer, showCopy: done && !r.conclusion.isEmpty && !compact)
            conclusion.setPeek(peek)
            conclusion.isHidden = text.length == 0 && peek == nil
        }
        // 写作类要求、没有草稿卡：结论行复制左边「插入到 <App>」（整段回答就是草稿）
        conclusion.setInsert(answerInsertLook(r))
        refreshCapsule()
        refreshCloseButton()
        // 精简卡也带输入胶囊（以前要先碰一下才有）；窗口照旧不抢键盘，点到胶囊那一下先变完整卡、再接焦点
        capsule.isHidden = false
        if let n = nextWaiting { nextRow.set(n) }
        nextRow.isHidden = !showsNextRow
    }

    /// 「下一个等你的」露不露（右上角展开的完整卡、有别的在等你）
    private var showsNextRow: Bool { nextWaiting != nil && dock == .expanded && !compact }

    private var isDocked: Bool { if case .docked = placement { return true } else { return false } }

    /// 往前的每一轮：内容没变就用上次做好的（结论要渲染 Markdown；几十轮的对话每开一轮、每次卡片状态变都全部重做一遍就卡）
    private func historyItem(_ r: AgentShellRound) -> AgentHistoryItem {
        let sig = r.order.map { id in r.states[id].map { "\($0.busy.count)\($0.usedLine ?? "")\($0.ended)\($0.ignored)\($0.stale)\($0.dropped != nil)\($0.picked.map { "\($0.option):\($0.action)" } ?? "")\($0.usedAt != nil)" } ?? "" }.joined(separator: ",")
        let key = r.question + "\u{1}" + r.conclusion + "\u{1}" + r.interjections.map { $0.text + ($0.reply ?? "") }.joined(separator: "\u{2}") + "\u{1}" + sig
            + "\u{1}\(r.order.count)|\(r.steps.count)|\(r.started.timeIntervalSince1970)"
        if let c = r.historyCache, c.key == key { return c.item }
        let item = makeHistoryItem(r)
        r.historyCache = (key, item)
        return item
    }

    private func makeHistoryItem(_ r: AgentShellRound) -> AgentHistoryItem {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let c = r.conclusion
        let one = Self.firstSentence(c, complete: false) ?? r.order.first.flatMap { r.cards[$0]?.title } ?? ""
        // 插过的话写在前面（「⤷ 你插话：…—— 回复」），再是结论
        let md = NSMutableAttributedString()
        for it in r.interjections {
            // 「↳」小字号下画得怪：换成 SF Symbol
            md.append(AgentShellStyle.symbolText("arrow.turn.down.right", 10.5, AgentShellStyle.t3, wrap: true, lineHeight: 1.6))
            md.append(AgentShellStyle.text((AICardReplay.notSaidByUser(it.text) ? " " : " 你插话：") + it.text + (it.reply.map { " —— " + $0 } ?? "") + "\n", AgentShellStyle.font(12.5), AgentShellStyle.t2, wrap: true, lineHeight: 1.6))
        }
        md.append(c.isEmpty ? NSAttributedString(string: "（没有文字回答）", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: AgentShellStyle.t3])
                            : AnswerMarkdown.render(c).text)
        let lines = r.order.compactMap { id -> String? in
            guard let card = r.cards[id] else { return nil }
            // 视图卡写 alt（图里的内容）；别的写小字
            let extra = card.type == .view ? (card.plainText == card.title ? nil : card.plainText) : card.note
            // 这张卡后来怎么样了也写上（拍了什么板、结束了、撤回了）：往前翻的时候这一轮的卡片就是一份存档
            var state: String?
            if let st = r.states[id] {
                if st.dropped != nil { state = "撤回了" }
                else if st.stale { state = "已过时" }
                else if st.ended { state = "已结束" + (st.usedLine.map { " · " + $0 } ?? "") }
                else if st.ignored { state = card.isDecision ? "忽略了" : "关掉了" }
                // 点了按钮、Agent 还在办：只写选了什么 + 「在办」，不写按钮的 done 那行字（「已做好」之类，还没做好）
                else if !st.busy.isEmpty {
                    let picked = st.picked.flatMap { p in card.options.indices.contains(p.option) ? "选了「\(card.options[p.option].title)」 · " : nil } ?? ""
                    state = picked + "在办"
                }
                else if let p = st.picked, card.options.indices.contains(p.option) { state = "选了「\(card.options[p.option].title)」" + (st.usedLine.map { " · " + $0 } ?? "") }
                else if st.usedAt != nil { state = st.usedLine ?? "办了" }
            }
            return "· " + card.title + (extra.map { "：" + $0 } ?? "") + (state.map { "（\($0)）" } ?? "")
        }
        // 没用工具的一轮：不写「做了什么」那行
        return AgentHistoryItem(question: r.question, oneLine: one, time: f.string(from: r.started), processTitle: doneTitle(r)?.title ?? "",
                                conclusion: md, cardLines: lines)
    }

    private func conclusionText(_ r: AgentShellRound) -> NSAttributedString {
        let prose = r.conclusion.trimmingCharacters(in: .whitespacesAndNewlines)
        let out = NSMutableAttributedString()
        if !prose.isEmpty {
            // 一句话的结论：照稿里 .hl（14.5 半粗）；长的、带格式的照常用 Markdown 渲染
            let simple = !prose.contains("\n") && prose.count <= 80 && !prose.contains("`") && !prose.hasPrefix("#") && !prose.hasPrefix("- ")
            if simple {
                let plain = prose.replacingOccurrences(of: "**", with: "")
                out.append(AgentShellStyle.text(plain, AgentShellStyle.font(14.5, .semibold), AgentShellStyle.t1, wrap: true, lineHeight: 1.5))
            } else {
                out.append(AnswerMarkdown.render(prose).text)
            }
        }
        for e in r.errors { out.append(AnswerMarkdown.errorParagraph(e, leadingBreak: out.length > 0)) }
        if out.length == 0, !running, !r.stopped, r.live, r.order.isEmpty, r.permIDs.isEmpty, r.segments.count == 1 {
            out.append(AnswerMarkdown.note("（没有返回内容）"))
        }
        return out
    }

    private static func kindSymbol(_ k: AgentToolKind) -> String { AgentToolRow.symbol(for: k) }
    private static func kindName(_ k: AgentToolKind) -> String {
        switch k {
        case .search: return "搜索"
        case .fetch: return "网页"
        case .read: return "读文件"
        case .edit: return "改文件"
        case .execute: return "命令"
        case .think: return "思考"
        default: return "工具"
        }
    }

    /// 做完了的标题和灰字；没用到工具、也没别的可写（直接回答）= nil：不要过程块
    private func doneTitle(_ r: AgentShellRound) -> (title: String, sub: String)? {
        if r.stopped {
            let last = r.toolOrder.last.flatMap { r.toolInfo[$0]?.title }
            return ("已停止", last.map { "做到第 \(r.toolOrder.count) 步：\($0)" } ?? "还没开始做")
        }
        if let e = r.errors.last { return ("出错了", e) }
        if case .cardAction(idle: true) = r.segments.last?.kind {
            return (r.actionDone ?? "办好了", r.actionReply ?? "你在卡片上点的，Agent 做完了")
        }
        if !r.cardPlan.isEmpty {
            let (n, k, w, f) = planCounts(r)
            if w > 0 { return ("\(k) 件办好，\(w) 件等你拍板" + (f > 0 ? "，\(f) 件没成功" : ""), "拍了板就交给 Agent 去办") }
            if f > 0 { return ("\(k) 件办好，\(f) 件没成功", "看卡片上的「重试」") }
            return (k == n ? "\(n) 件都办好了" : "\(n) 件里做完 \(k) 件", toolSummary(r))
        }
        let n = r.toolOrder.count
        if n > 0 { return ("用了 \(n) 个工具", toolSummary(r)) }
        return nil
    }

    /// 这一轮没什么过程可说：没用工具、没计划、不在跑 / 等你确认 / 交回在办 / 一摞在发、没出错 / 停下、没插话 —— 不要过程块
    /// （接进来的一轮只留「接着问 · 带上了 …」+「改成新对话」那一行，见 AgentProcessModel.headless）
    private func processQuiet(_ r: AgentShellRound) -> Bool {
        guard !running, !r.hasBusyCards, doneTitle(r) == nil, r.plan == nil, r.interjections.isEmpty, r.steps.isEmpty,
              r.deckRows.isEmpty, batch == nil, busyHandoff(r) == nil else { return false }
        if r.permIDs.contains(where: { pending[$0] != nil }) { return false }
        if handoffs.values.contains(where: { $0.phase == .failed && r.states[$0.cardId] != nil }) { return false }
        return true
    }

    /// 中间一列要不要过程块
    private var showsProcess: Bool { !processQuiet(current) || current.via != nil }

    private func toolSummary(_ r: AgentShellRound) -> String {
        var seen: [String] = []
        for id in r.toolOrder { if let k = r.toolInfo[id]?.kind { let n = Self.kindName(k); if !seen.contains(n) { seen.append(n) } } }
        return seen.isEmpty ? "直接回答" : seen.joined(separator: " · ")
    }

    /// 计划里：一共几件、来了卡片的几件、来了但等你拍板的几件、没办成的几件（没办成的不算等你拍板）
    private func planCounts(_ r: AgentShellRound) -> (Int, Int, Int, Int) {
        var k = 0, w = 0, f = 0
        for t in r.cardPlan {
            let id = r.resolve(t.id)
            guard let c = r.cards[id], let st = r.states[id], st.dropped == nil else { continue }
            if st.failed != nil && st.busy.isEmpty { f += 1 }
            else if c.isDecision && st.usedAt == nil && !st.isDecided && st.busy.isEmpty && st.deckPending == nil { w += 1 }
            else { k += 1 }
        }
        return (r.cardPlan.count, k, w, f)
    }

    /// 在跑的是这一轮的问题 / 插话（不是卡片上点的交回 Agent、不是画布自检交回去改）
    private func questionRunning(_ r: AgentShellRound) -> Bool {
        guard running, r === current else { return false }
        if case .cardAction = r.segments.last?.kind { return false }
        return r.segments.last?.kind.isCanvasFix != true
    }

    /// 过程块开着没有：点过的照你点的；没点过的在跑问题 / 插话时开着（Agent 过程中说的话看得见、随时跟得上，工具调用一段段折着），跑完收起
    private func processShown(_ r: AgentShellRound) -> Bool {
        r.processOpen ?? questionRunning(r)
    }

    /// 测试用：这一刻过程块的样子（不排窗口也拿得到）
    var processLook: AgentProcessModel { processModel(current) }

    private func processModel(_ r: AgentShellRound) -> AgentProcessModel {
        var m = AgentProcessModel()
        var icons: [String] = []
        for id in r.toolOrder.reversed() {
            guard let k = r.toolInfo[id]?.kind else { continue }
            let s = Self.kindSymbol(k)
            if !icons.contains(s) { icons.append(s) }
        }
        m.icons = Array(icons.prefix(3).reversed())
        let waitingPerm = r.permIDs.first { pending[$0] != nil }
        // 这一轮在跑的是问题 / 插话（不是卡片上点的交回 Agent）
        let questionRun = questionRunning(r)
        // 一摞：待发的、后台在做的（含等着自动重试的）、重试用完了的；单张卡上点的、重试用完了的
        let pendingRows = r.deckRows.filter { $0.phase == .pending }.count
        let bgRows = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        let failedHand = handoffs.values.filter { h in
            h.phase == .failed && (h.row.map { row in r.deckRows.contains { $0 === row } } ?? (r.states[h.cardId] != nil))
        }
        let failedRows = r.deckRows.filter { $0.phase == .failed }.count
        let failedN = failedRows + failedHand.filter { $0.row == nil }.count
        if let pid = waitingPerm, let c = r.cards[pid] {
            if pending[pid]?.trial == true, !c.actions.contains(where: { $0.kind == .allow }) {
                m.title = c.title
                m.sub = "按 Esc 或点「取消」停止"
                m.spinning = true
            } else {
                m.title = "等你确认：" + c.title
                m.sub = "确认后继续"
                m.waiting = true
            }
        } else if !questionRun, let h = busyHandoff(r) {
            m.title = h.action.busy ?? (h.action.title + "…")
            m.sub = r.states[h.cardId]?.retryNote ?? "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if !questionRun, pendingRows > 0 {
            m.title = "\(pendingRows) 件拍好了，马上一起交出去"
            m.sub = "交出去之前都能撤销；再拍别的会并进同一批"
        } else if !questionRun, bgRows > 0 {
            m.title = "后台在做 \(bgRows) 件"
            m.sub = "你拍板的交给 Agent 在后台执行，不用等"
            m.spinning = true
        } else if !questionRun, failedN > 0 {
            let tries = failedHand.map(\.tries).max() ?? 0
            m.title = "有 \(failedN) 件没成功"
            m.sub = tries > 0 ? "自动重试了 \(tries) 次，看下面那行" : "看下面那行"
        } else if running, r.segments.last?.kind.isCanvasFix == true {
            m.title = "在改画布…"
            m.sub = "TapKite 先跑了一遍画布，有问题交回去改"
            m.spinning = true
        } else if running, case .cardAction = r.segments.last?.kind {
            m.title = "在办你点的…"
            m.sub = "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if running, let it = r.interjections.last, it.cut, it.reply == nil, r.segments.last?.prose.isEmpty ?? true {
            m.title = "打断了，带上你说的重新发…"
            m.sub = "先停下，带上你的话接着做，做完的不重做"
            m.spinning = true
        } else if running {
            let said = progressLine(r)
            if !r.cardPlan.isEmpty {
                let (n, k, w, f) = planCounts(r)
                m.title = "\(n) 件里做完 \(k) 件" + (w > 0 ? " · \(w) 件等你拍板" : "") + (f > 0 ? " · \(f) 件没成功" : "")
                m.sub = said ?? "做完一件报一件，不用等全部做完"
            } else {
                let runningTool = r.toolOrder.last { AgentToolRow.isRunningStatus(r.toolInfo[$0]?.status ?? "") }
                let step = (runningTool ?? r.toolOrder.last).flatMap { r.toolInfo[$0]?.title }
                    ?? r.thought?.text.split(whereSeparator: \.isNewline).last.map(String.init)
                m.title = step.map { Self.clip($0) + (runningTool != nil || r.toolOrder.isEmpty ? "…" : "") } ?? "正在思考…"
                m.sub = said ?? (r.toolOrder.isEmpty ? (r.thought == nil ? "刚开始" : "在想怎么做") : "第 \(r.toolOrder.count) 步")
                // 点开着：眼前这一步写在最下面那行（live），标题不再重复
                m.openTitle = "进行中"
            }
            m.spinning = true
        } else if r.hasBusyCards {
            m.title = "在办你点的…"
            m.sub = "你在卡片上点的，交回 Agent 在做"
            m.spinning = true
        } else if let d = doneTitle(r) {
            m.title = d.title
            m.sub = d.sub
        }
        // 直接回答的一轮：接进来的只留「接着问 · 带上了 …」那一行（不写标题，薄薄一条）；没接进来的整块不要（showsProcess）
        m.headless = processQuiet(r)
        m.expanded = processShown(r) && !m.headless
        // 在跑问题 / 插话：点开时最下面一行写此刻在做什么（在跑的那一步；没有就看是在写字还是在想）
        if questionRun {
            let runningTool = r.toolOrder.last { AgentToolRow.isRunningStatus(r.toolInfo[$0]?.status ?? "") }
            if let t = runningTool.flatMap({ r.toolInfo[$0]?.title }) {
                m.live = t.isEmpty ? "工具" : t
            } else if !(r.segments.last?.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                m.live = "正在写…"
            } else {
                m.live = r.toolOrder.isEmpty ? (r.thought == nil ? "正在思考…" : "在想怎么做…") : "在想下一步…"
            }
        }
        // 计划里每件：它那张卡（拍过板后更正了的看更正卡）到哪一步了；没看过的带蓝点
        m.chips = r.cardPlan.map { t in
            let id = r.resolve(t.id)
            guard let c = r.cards[id], let st = r.states[id] else { return .init(title: t.title, state: .todo) }
            if st.dropped != nil { return .init(title: t.title, state: .done) }
            let state: AgentProcessModel.ChipState
            if !st.busy.isEmpty || st.deckPending != nil { state = .running }
            else if st.failed != nil { state = .failed }
            else if c.isDecision && st.usedAt == nil && !st.isDecided { state = .wait }
            else { state = .done }
            return .init(title: t.title, state: state, unseen: st.isUnseen)
        }
        m.interjections = r.interjections.map { .init(text: $0.text, reply: $0.reply, cut: $0.cut) }
        m.interjectionSplit = (r.interjections.last?.splittable ?? false) && onSplitInterjection != nil
        m.interjectionsOpen = r.interjectionsOpen
        var steps: [AgentItemView] = []
        if let t = r.thought { steps.append(t) }
        if let p = r.plan { steps.append(p) }
        m.steps = steps + r.steps
        m.subSteps = r.subSteps
        m.via = r.via
        if r.live, !running, let end = r.ended { m.elapsed = AgentShellStyle.duration(end.timeIntervalSince(r.started)) }
        return m
    }

    // MARK: 卡片栏的内容

    /// 卡片栏这一刻的样子：等你确认的 → 决策卡（这一轮的，再是带过来的）→ 结果卡（同上）→ 用过的；
    /// 结果卡摊开 / 一行行 / 摞起 / 两列，栏头（≥ 3 张时）
    // MARK: 卡片夹

    /// 卡片夹里的一张：在哪一轮、是不是眼前这一轮的（不是的只能看，点开时还活着的先拿回这一轮）
    private func folderLookup(_ id: String) -> (card: AICard, state: AICardState, current: Bool)? {
        let r = current
        if let c = r.cards[id], let st = r.states[id] { return (c, st, true) }
        guard let o = rounds.dropLast().last(where: { $0.cards[id] != nil }), let c = o.cards[id], let st = o.states[id] else { return nil }
        return (c, st, false)
    }

    private func folderUsed(_ st: AICardState, _ now: Date) -> Bool {
        st.busy.isEmpty && (st.usedAt.map { now.timeIntervalSince($0) >= M.usedDelay } ?? false)
    }

    /// 清单里摆什么：眼前这一轮的（权限确认、这一轮的、带过来的），再是更早几轮里这一轮没有的（同一个 id、同一个标题只留最新的一张）
    func folderItems() -> [AgentFolderSort.Item] {
        let r = current
        let now = Date()
        var out: [AgentFolderSort.Item] = []
        var seen = Set<String>(), titles = Set<String>()
        func add(_ id: String, _ c: AICard, _ st: AICardState, permission: Bool, earlier: Bool) {
            guard seen.insert(id).inserted else { return }
            if !c.title.isEmpty { titles.insert(c.title) }
            let used = folderUsed(st, now)
            var it = AgentFolderSort.Item(id: id, card: c, state: st, used: used, permission: permission, earlier: earlier)
            if AgentFolderSort.place(c, st, used: used, permission: permission) != .now { it.doneLine = AIUsedItem(card: c, state: st).line }
            out.append(it)
        }
        let carried = Set(r.carried)
        for id in r.permIDs { if let c = r.cards[id], let st = r.states[id] { add(id, c, st, permission: true, earlier: false) } }
        for id in r.allIDs + r.rowCarried { if let c = r.cards[id], let st = r.states[id] { add(id, c, st, permission: false, earlier: carried.contains(id)) } }
        // 更早的几轮：从近到远；这一轮已经有的（带过来的、同一个 id 又报了的）、被后来同名的卡顶掉的不重复摆
        for o in rounds.dropLast().reversed() {
            for id in o.allIDs {
                guard !seen.contains(id), !seen.contains(r.resolve(id)), let c = o.cards[id], let st = o.states[id] else { continue }
                if !c.title.isEmpty, titles.contains(c.title), AICardReplay.isLive(st) { seen.insert(id); continue }
                add(id, c, st, permission: false, earlier: true)
            }
        }
        return out
    }

    /// 计划里卡片还没出来的几件：这一轮还在跑时第一件算正在做、后面的排着；跑完了还没出来的写「没做出来」
    func folderTasks() -> [AgentFolderSort.Task] {
        let r = current
        var first = true
        return r.cardPlan.compactMap { t in
            guard r.cards[r.resolve(t.id)] == nil else { return nil }
            defer { first = false }
            return AgentFolderSort.Task(id: t.id, title: t.title, phase: running ? (first ? .doing("") : .queued) : .missed)
        }
    }

    func folderList() -> AgentFolderList {
        AgentFolderSort.list(picked: current.folderTab, tasks: folderTasks(), planned: current.cardPlan.count, items: folderItems(), reading: folderReading)
    }

    /// floor：点开时整块至少这么高（对话那一列的高度）
    func folderModel(floor: CGFloat) -> AgentFolderModel {
        let r = current
        let now = Date()
        let items = folderItems()
        // 等你确认的权限、等你拍板的：没有别的在读时自己点开第一张（你关掉过的不再点开）
        if folderReading == nil {
            let waiting = items.filter { AgentFolderSort.place($0.card, $0.state, used: $0.used, permission: $0.permission) == .waiting && !folderDismissed.contains($0.id) }
            if let w = waiting.first(where: { $0.permission }) ?? waiting.first { folderReading = w.id; folderWasWaiting = true }
        }
        if let id = folderReading, folderLookup(id) == nil { folderReading = nil }
        func waitingNext() -> String? {
            let w = items.filter { AgentFolderSort.place($0.card, $0.state, used: $0.used, permission: $0.permission) == .waiting && !folderDismissed.contains($0.id) }
            return (w.first(where: { $0.permission }) ?? w.first)?.id
        }
        // 等你拍板时读着的那张拍完了：让给下一张等你的，没有就收起
        if let id = folderReading, let it = items.first(where: { $0.id == id }) {
            let place = AgentFolderSort.place(it.card, it.state, used: it.used, permission: it.permission)
            if place == .waiting { folderWasWaiting = true }
            else if folderWasWaiting {
                folderWasWaiting = false
                if place == .decided || place == .closed || place == .withdrawn { folderReading = waitingNext() }
            }
        }
        var m = AgentFolderModel()
        m.floor = floor
        m.list = AgentFolderSort.list(picked: r.folderTab, tasks: folderTasks(), planned: r.cardPlan.count, items: items, reading: folderReading)
        if let id = folderReading, let (c, st, mine) = folderLookup(id) {
            checkMissing(c, st)
            let perm = r.permIDs.contains(id)
            let place = AgentFolderSort.place(c, st, used: folderUsed(st, now), permission: perm)
            var mode: AICardView.Mode = .full
            var ignorable = false
            switch place {
            case .waiting:
                ignorable = mine && !perm && st.usedAt == nil && st.busy.isEmpty
                m.caption = "现状 · 等你拍板"
            case .now:
                // 结果卡标题那行的小「关掉」（一个 ×）这里先不放：紧挨着阅读区自己的关闭，两个 × 分不清
                m.caption = "现状"
            case .decided:
                mode = .readOnly
                m.caption = "已完成 · 你拍板的"
            case .finished:
                mode = .readOnly
                m.caption = "已完成 · 办完的"
            case .closed:
                // 你关掉 / 忽略的：点开照样能按，标题那行有「放回去」
                ignorable = mine && !st.ended && st.busy.isEmpty
                m.caption = "已完成 · 你关掉的"
            case .withdrawn:
                mode = .readOnly
                m.caption = "已完成 · 撤回的 · 只能看"
            }
            if !mine { mode = .readOnly; ignorable = false }
            m.reading = AgentRailEntry(id: id, card: c, state: st, mode: mode, previousRound: mine && r.carried.contains(id), unseen: false, ignorable: ignorable)
        }
        return m
    }

    /// 卡片夹时交给卡片栏的：清单 + 点开的那张，再加卡片下面的标注（跟在点开的那张下面；别的卡的标注开头写卡片标题）
    func folderRailModel(floor: CGFloat) -> AgentRailModel {
        var m = AgentRailModel()
        m.folder = folderModel(floor: floor)
        m.notes = railNotes
        return m
    }

    /// 在阅读区里读这一张：留在前面几轮、还活着的先拿回眼前这一轮（按钮才按得动）；算看过
    func openInFolder(_ id: String) {
        guard folderMode, let found = folderLookup(id) else { return }
        if !found.current, AICardReplay.isLive(found.state) { bringBack([id]) }
        folderReading = id
        folderWasWaiting = false
        folderDismissed.remove(id)
        notices.removeAll { $0.id == id }
        if found.state.markSeen() { notifyStateChanged() }
        flush(animated: true)
    }

    /// 眼前等你拍板的都当成你关过阅读区的（测试用：后面不再自己点开）
    func folderDismissAll() {
        folderDismissed.formUnion(folderItems().map(\.id))
        folderReading = nil
    }

    func closeFolderReading() {
        guard let id = folderReading else { return }
        folderReading = nil
        folderWasWaiting = false
        folderDismissed.insert(id)
        flush(animated: true)
    }

    func railModel() -> AgentRailModel {
        let r = current
        let now = Date()
        let carried = Set(r.carried)
        // 点了按钮、交回 Agent 还在办的（busy）：留在原处转圈，不进「用过的」—— 进去就打绿勾、写「办好了」那行字，和「处理中…」对不上；回报了才进
        func used(_ st: AICardState) -> Bool { st.busy.isEmpty && (st.usedAt.map { now.timeIntervalSince($0) >= M.usedDelay } ?? false) }
        func entry(_ id: String, mode: AICardView.Mode) -> AgentRailEntry? {
            guard let c = r.cards[id], let st = r.states[id] else { return nil }
            checkMissing(c, st)
            return AgentRailEntry(id: id, card: c, state: st, mode: mode, previousRound: carried.contains(id),
                                  unseen: mode != .readOnly && st.isUnseen)
        }
        var m = AgentRailModel()
        var usedIDs: [String] = []
        for id in r.permIDs {
            guard let st = r.states[id] else { continue }
            if used(st) { usedIDs.append(id) } else if let e = entry(id, mode: st.collapsed ? .collapsed : .full) { m.top.append(e) }
        }
        let ids = r.allIDs
        let live = ids.filter { r.states[$0].map(AICardReplay.isLive) == true }
        // 单独排着、还没拍的决策卡：标题那行一个小「忽略」（一摞只剩一张、照常展开时也有）
        func ignorable(_ e: AgentRailEntry) -> AgentRailEntry {
            var e = e
            e.ignorable = e.card.isDecision && !r.permIDs.contains(e.id) && e.state.usedAt == nil && e.state.busy.isEmpty && e.state.deckPending == nil
            return e
        }
        // 一摞：要你拍板的 ≥ 2 张叠起来（权限确认卡不进、单独在最上面）；拍过板的在「处理过」里，不再当卡片排
        updateDeckOn(r)
        let deckIDs = r.deckOn ? syncDeck(r) : []
        let rowIDs = Set(r.deckRows.map(\.id))
        for id in live where r.cards[id]?.isDecision == true && !used(r.states[id]!) && !deckIDs.contains(id) && !rowIDs.contains(id) {
            if let e = entry(id, mode: r.states[id]!.collapsed ? .collapsed : .full) { m.top.append(ignorable(e)) }
        }
        if deckIDs.count >= 2 {
            let top = r.states[deckIDs[0]]
            m.deck = AgentRailModel.Deck(cards: deckIDs.compactMap { entry($0, mode: r.deckSpread && r.states[$0]?.collapsed == true ? .collapsed : .full) },
                                         index: r.deckRows.count + 1,
                                         total: r.deckRows.count + deckIDs.count, spread: r.deckSpread, later: top?.deferred ?? false,
                                         canDefer: top?.deckPending == nil && top?.busy.isEmpty == true,
                                         canIgnore: top?.deckPending == nil && top?.busy.isEmpty == true && top?.usedAt == nil)
        } else if let only = deckIDs.first, let e = entry(only, mode: r.states[only]!.collapsed ? .collapsed : .full) {
            m.top.append(ignorable(e))       // 只剩一张：照常展开（点了照样先待发、和同一批一起交出去）；小「忽略」照样有
        }
        if !r.deckRows.isEmpty { m.processed = processedModel(r, remaining: deckIDs.count) }
        m.notes = railNotes
        if let o = r.openRow, r.deckRows.contains(where: { $0.id == o && $0.phase != .pending }) { m.openRow = entry(o, mode: .readOnly) }
        let resultIDs = live.filter { r.cards[$0]?.isDecision == false }
        let mode = railMode(r, results: resultIDs.count)
        for id in resultIDs {
            guard let st = r.states[id] else { continue }
            let col = mode == .rows ? !st.expanded : st.collapsed
            if var e = entry(id, mode: mode == .pile ? .full : col ? .collapsed : .full) {
                e.ignorable = st.busy.isEmpty      // 结果卡：标题那行一个小「关掉」
                m.results.append(e)
            }
            if st.isUnseen { m.unseen.insert(id) }
        }
        if mode == .pile && !m.results.isEmpty {
            // 最上面那张：上次翻到的；没有就挑第一张有更新没看的，再没有就第一张
            var i = m.results.firstIndex { $0.id == r.pileTop } ?? -1
            if i < 0 { i = m.results.firstIndex { m.unseen.contains($0.id) } ?? 0; r.pileTop = m.results[i].id }
            m.layout = .pile(top: i)
        } else if mode == .list && m.results.count >= spreadMin && !isDocked && AgentRail.twoRoom(visible: visibleFrame, column: columnWidth) {
            m.layout = .two      // 右上角展开时不分两列
        }
        // 你打字开的这一轮没带过来的几张：写明还有几张、哪几张，点了拿回来（不让卡片数悄悄变少）
        let left = leftBehindIDs
        if !left.isEmpty {
            m.leftBehind = AgentRailModel.LeftBehind(count: left.count, titles: left.compactMap { id in rounds.last(where: { $0.cards[id] != nil })?.cards[id]?.title })
        }
        let deckCount = m.deck?.cards.count ?? 0
        if m.top.count + deckCount + m.results.count >= 3 {
            // 一摞里能按的都按完了、正要走的那张不算「等你」
            let deckWaiting = m.deck?.cards.filter { $0.state.usedAt == nil }.count ?? 0
            let waiting = m.top.filter { $0.state.usedAt == nil && $0.state.busy.isEmpty && $0.state.failed == nil }.count + deckWaiting
            m.header = AgentRailModel.Header(count: m.top.count + deckCount + m.results.count, waiting: waiting, mode: mode)
        }
        for id in ids where !rowIDs.contains(id) {    // 一摞里拍过板的在「处理过」里，不进「用过的」
            guard let c = r.cards[id], let st = r.states[id], !st.removed else { continue }   // 没看过就撤回的：直接拿掉
            if (c.isDecision && used(st)) || st.dropped != nil || st.stale || st.ignored || st.ended { usedIDs.append(id) }
        }
        // 用过的按用完的先后排（撤回了 / 过时了的按到达顺序跟在后面）
        usedIDs.sort { a, b in
            let ta = r.states[a]?.usedAt ?? .distantFuture, tb = r.states[b]?.usedAt ?? .distantFuture
            return ta < tb
        }
        m.used = usedIDs.compactMap { id in
            guard let c = r.cards[id], let st = r.states[id] else { return nil }
            return AIUsedItem(card: c, state: st)
        }
        // 点开看原卡：只读；忽略了的只是收起来，点开照样能按（按了就不算忽略了，见 cardAction）
        if let o = r.openUsed, usedIDs.contains(o), let ost = r.states[o], ost.dropped == nil {
            m.openUsed = entry(o, mode: ost.ignored && !ost.stale ? .full : .readOnly)
            // 关掉了的结果卡、忽略了的决策卡点开：标题那行一个「放回去」（不小心点了忽略 / 关掉，能反悔）
            if ost.ignored, !ost.stale, !ost.ended, ost.busy.isEmpty { m.openUsed?.ignorable = true }
        }
        // 精简卡：只开一张（要你拍板的优先），没有栏头、用过的、底边那条
        // （自己展开的卡以前只开一张；现在和完整卡一样全摆出来）
        // 底边那条：新到的 / 看过的卡在看不见的地方更新了
        let ns = notices.filter { n in r.states[n.id].map { $0.dropped == nil && !$0.stale } ?? false }
        if let first = ns.first, let last = ns.last {
            let up = rail.shown(first.id)?.above ?? rail.pileTopID.flatMap { rail.shown($0)?.above } ?? false
            m.notice = AgentRailModel.Notice(text: ns.allSatisfy(\.update) ? "更新了 \(ns.count) 张" : "新到 \(ns.count) 条", line: last.line, up: up)
        }
        return m
    }

    /// 「处理过 N 件」：每件一行（待发 / 在做 / 等着重试 / 办好了 / 没成功），上面一行右边写还剩几件、几件没成功
    private func processedModel(_ r: AgentShellRound, remaining: Int) -> AgentProcessedModel {
        func line(_ row: AgentDeckRow, _ st: AICardState?) -> String {
            switch row.phase {
            case .pending: return row.action.title + " · 待发"
            case .sending: return row.note ?? (row.action.busy ?? "处理中…")
            case .retrying: return row.note ?? "等着自动重试"
            case .done: return row.note ?? st?.statusLine ?? row.action.done ?? row.action.title
            case .failed:
                let n = handoffs.values.first { $0.row === row }?.tries ?? 0
                return (st?.failed ?? "没成功") + (n > 0 ? " · 自动重试了 \(n) 次" : "")
            }
        }
        let rows = r.deckRows.map { row -> AgentProcessedModel.Row in
            let t = r.cards[row.id]?.title ?? ""
            return .init(id: row.id, title: t.isEmpty ? "一张卡" : t, line: line(row, r.states[row.id]), phase: row.phase, open: r.openRow == row.id)
        }
        var p = AgentProcessedModel(rows: rows)
        let bg = r.deckRows.filter { $0.phase == .sending || $0.phase == .retrying }.count
        let failed = r.deckRows.filter { $0.phase == .failed }.count
        let pending = r.deckRows.contains { $0.phase == .pending }
        p.background = remaining > 0 ? bg : 0
        if remaining > 0 { p.right = "还剩 \(remaining) 件" }
        else if failed > 0 { p.right = "\(failed) 件没成功"; p.rightTone = .amber }
        else if pending { p.right = nil }
        else if bg > 0 { p.right = "拍板完了 · 后台还在做 \(bg) 件"; p.rightTone = .purple }
        else { p.right = "都处理完了"; p.rightTone = .green }
        if pending, let b = batch { p.due = b.due; p.window = b.window }
        return p
    }

    /// 结果卡怎么排：这一轮手动选过的为准（摞起至少要 2 张）；没选过：结果卡到设置里的张数（0 = 从不）就摞起
    func railMode(_ r: AgentShellRound, results n: Int) -> AgentRailModel.Mode {
        if let rm = r.railMode { return rm == .pile && n < 2 ? .list : rm }
        let t = Settings.shared.aiCardPileThreshold
        return t > 0 && n >= max(2, t) ? .pile : .list
    }

    /// 摊开时结果卡到几张往里扩成两列（照稿里 pileN || 3；至少 2 张）
    private var spreadMin: Int {
        let t = Settings.shared.aiCardPileThreshold
        return t > 0 ? max(2, t) : 3
    }

    // MARK: 布局

    static func visibleFrame(containing p: CGPoint) -> CGRect {
        let screen = ScreenGeometry.screen(containing: p) ?? NSScreen.main ?? NSScreen.screens.first
        return screen.map { ScreenGeometry.visibleFrameCG($0) } ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private var visibleFrame: CGRect {
        switch placement {
        case .below(let p), .above(let p): return Self.visibleFrame(containing: p)
        case .free(let tl): return Self.visibleFrame(containing: CGPoint(x: tl.x + columnWidth / 2, y: tl.y + 20))
        case .docked(let v): return v
        }
    }

    /// 中间一列块区的位置（CG）
    var columnFrameCG: CGRect { colFrame }
    /// 卡片栏块区的位置（CG；两列时是整个两列；没显示时 nil）
    var railFrameCG: CGRect? { lastRail.map { CGRect(x: $0.x, y: $0.top, width: rail.currentWidth, height: $0.height) } }

    private func layout(animated: Bool) {
        guard !isClosing, drag == nil, !hiddenOnShelf else { return }
        layoutGen += 1
        let gen = layoutGen
        // 上一次的动画还在走时，流式输出带来的变化也接着动，免得块跳一下；拖边框改宽度时不动画（跟手，窗口马上是新的大小）
        let now = CACurrentMediaTime()
        let anim = (animated || now < animUntil) && resize == nil && !AgentShellStyle.reduceMotion && window.isVisible
        if anim && animated { animUntil = now + AIMotion.resize + 0.02 }
        // 减弱动态效果：块的位置直接跳到位，新出来的块 150ms 淡入
        let fadeFresh = animated && AgentShellStyle.reduceMotion && window.isVisible
        let vis = visibleFrame
        let W = columnWidth

        // 1. 中间几块的高度
        var mids: [AIGlassBlock] = []
        if detailOpen { mids.append(detail) }
        if rounds.count > 1 { mids.append(history) }
        if showsProcess { mids.append(process) }
        if !conclusion.isHidden { mids.append(conclusion) }
        let heights = mids.map { ceil($0.fittingHeight(forWidth: W)) }
        let midContent = heights.reduce(0, +) + CGFloat(max(0, mids.count - 1)) * M.gap
        let maxTotal = Self.columnHeightLimit(cap: heightCap, visible: vis)
        // 下面固定的：「下一个等你的」（有时）+ 输入胶囊
        let showNext = showsNextRow
        let nextH: CGFloat = showNext ? AgentNextWaitingBlock.height : 0
        let capH = capsule.fittingHeight(forWidth: W)
        capsuleHeight = capH
        let bottomH = (showNext ? nextH + M.gap : 0) + capH
        let maxMid = max(80, maxTotal - M.row - bottomH - 2 * M.gap)
        let midH = min(midContent, maxMid)
        let colH = M.row + M.gap + midH + M.gap + bottomH

        // 2. 中间一列放哪
        var x: CGFloat, y: CGFloat
        switch placement {
        case .below(let p): x = columnLeft ?? (p.x - W / 2); y = p.y + M.gapToPoint
        case .above(let p): x = columnLeft ?? (p.x - W / 2); y = p.y - M.gapToPoint - colH
        case .free(let tl): x = tl.x; y = tl.y
        case .docked(let v): x = v.maxX - M.screenMargin - W; y = v.minY + AgentShelfMetrics.top
        }
        x = min(max(x, vis.minX + M.screenMargin), vis.maxX - M.screenMargin - W)
        y = min(max(y, vis.minY + 8), vis.maxY - 8 - colH)

        // 3. 卡片栏：放哪边（放不下把整张卡往里挪 ≤140pt，拖过的不挪）
        // 卡片夹：只给 folder，别的都空着（一块「清单 + 阅读区」，不分两列）
        let rm = folderMode ? folderRailModel(floor: colH) : railModel()
        let railWidth = rm.folder.map { AgentFolderView.listWidth + ($0.reading != nil ? AgentFolderView.gap + AgentFolderView.readWidth : 0) } ?? AgentRail.width
        let two = rm.layout == .two
        let showRail = !rm.isEmpty
        if showRail && !two {
            // 一列：从两列收回来时回到原来的位置（这期间拖过就留在拖到的地方）
            if let l0 = spreadL0 {
                if !spreadDragged { x = min(max(l0, vis.minX + M.screenMargin), vis.maxX - M.screenMargin - W) }
                spreadL0 = nil
            }
            let finger: CGFloat? = { if case .free = placement { return nil }; if isDocked { return nil }; return anchor.x }()
            // 右上角展开：卡片栏放左边（设置固定了右边也放不下，照样换到左边），不挪中间一列
            let f = AgentRail.fit(visible: vis, left: x, column: W, fingerX: finger, sticky: isDocked ? .left : railSide,
                                  setting: Settings.shared.aiCardRailSide, shift: !userMoved && !isDocked, railWidth: railWidth)
            railSide = f.side
            x = f.left
        } else if showRail {
            // 两列：卡片栏外沿不动、往里扩，中间一列往外让出里面那列的宽度（再按屏幕收一收）
            let side = railSide ?? AgentRail.fit(visible: vis, left: x, column: W, fingerX: anchor.x, sticky: nil,
                                                 setting: Settings.shared.aiCardRailSide, shift: false).side
            railSide = side
            let extra = AgentRail.twoWidth - AgentRail.width
            if spreadL0 == nil { spreadL0 = x; spreadDragged = false }
            if !spreadDragged, let l0 = spreadL0 { x = side == .right ? l0 - extra : l0 + extra }
            let need = M.railGap + AgentRail.twoWidth
            let lo = vis.minX + M.screenMargin + (side == .left ? need : 0)
            let hi = vis.maxX - M.screenMargin - W - (side == .right ? need : 0)
            x = min(max(x, lo), max(lo, hi))
        } else if let l0 = spreadL0 {
            if !spreadDragged { x = l0 }
            spreadL0 = nil
        }
        if let s = railSide { rail.setSide(s) }
        let railContent = rail.apply(rm, animated: anim)
        columnLeft = x
        if case .free(let tl) = placement, tl.x != x { placement = .free(CGPoint(x: x, y: tl.y)) }
        colFrame = CGRect(x: x, y: y, width: W, height: colH)

        // 4. 中间一列的窗口和各块
        let m = M.margin
        let winCG = CGRect(x: x - m.left, y: y - m.top, width: W + m.left + m.right, height: colH + m.top + m.bottom)
        // 记下各块原来在屏幕上的位置：窗口换了大小，块从原位置动到新位置
        var oldScreen: [ObjectIdentifier: NSRect] = [:]
        if anim {
            for b in [pill, mainBlock, pinBlock, minBlock, closeBlock, nextRow, capsule] as [NSView] + (mids + midBlocks).map({ $0 as NSView }) where b.superview != nil && b.frame.width > 0 && !b.isHidden {
                oldScreen[ObjectIdentifier(b)] = window.convertToScreen(b.convert(b.bounds, to: nil))
            }
        }
        // 变矮时窗口先不缩（透明的，看不见），等块动完再缩，免得块在动的时候被窗口边裁掉
        let oldCG = window.isVisible ? ScreenGeometry.toCG(window.frame) : winCG
        let shownCG = anim ? oldCG.union(winCG) : winCG
        let atBottom = midScroll.contentView.bounds.maxY >= midDoc.frame.height - 4
        // 卡片栏这里不跟着重排：下面第 5 步会带动画排；先不带动画排一遍，卡片已经是新高度，后面的动画就没得动了（收起 / 展开一跳）
        applyWindowFrame(shownCG, relayoutRail: false)
        let off = CGPoint(x: winCG.minX - shownCG.minX, y: winCG.minY - shownCG.minY)

        func place(_ v: NSView, _ f: NSRect, fresh: Bool) {
            if anim, !fresh, let old = oldScreen[ObjectIdentifier(v)], let sv = v.superview {
                let start = sv.convert(window.convertFromScreen(old), from: nil)
                v.frame = start
                if start != f {
                    // 高度 / 位置变化：340ms ease-out（玻璃跟着一起长高 / 变矮，见 AIMotion.animateFrame）
                    AIMotion.animateFrame(v, to: f)
                }
            } else {
                v.frame = f
                if fresh && (anim || fadeFresh) { AgentShellStyle.appear(v) }
            }
        }

        let top = off.y + m.top, left = off.x + m.left
        // 问题胶囊 + 右端几个独立圆钮：锚 / 钉 / 收 / 关（「停下并关闭」时关那个变宽、写字，问题胶囊让出来）
        let circle = M.circle
        let buttons = topButtons
        let widths = buttons.map { $0 === closeBlock && closeArmed ? max(circle, ceil(closeBlock.button.preferredWidth) + 16) : circle }
        let pillW = W - widths.reduce(0) { $0 + $1 + M.gap }
        place(pill, NSRect(x: left, y: top, width: pillW, height: M.row), fresh: false)
        var bx = left + pillW + M.gap
        for (b, w) in zip(buttons, widths) {
            place(b, NSRect(x: bx, y: top + (M.row - circle) / 2, width: w, height: circle), fresh: false)
            bx += w + M.gap
        }

        // 中间：滚动区（上下各留 8pt 透明边）
        let scrollFrame = NSRect(x: 0, y: top + M.row, width: shownCG.width, height: midH + 2 * M.gap)
        // 变矮时滚动区也先不缩（和窗口一样）：往上挪的块在动的时候不会被它的底边裁掉；动完 settle 再缩回 scrollFrame
        var shownScroll = scrollFrame
        if anim, midScroll.frame.width > 0 {
            shownScroll.size.height = max(scrollFrame.height, min(midScroll.frame.height, shownCG.height - scrollFrame.minY))
        }
        scrollTargetHeight = scrollFrame.height
        midScroll.frame = shownScroll
        midDoc.frame = NSRect(x: 0, y: 0, width: scrollFrame.width, height: max(midContent + 2 * M.gap, scrollFrame.height))
        let gone = midBlocks.filter { b in !mids.contains { $0 === b } }
        for b in gone {
            // 拿掉的块（直接回答的一轮做完时的过程块）：原处留一张静态图淡出，下面的块从原位置挪上来
            if anim, let old = oldScreen[ObjectIdentifier(b)], let img = b.snapshotImage() {
                AIMotion.fadeOut(img, frame: midDoc.convert(window.convertFromScreen(old), from: nil), in: midDoc)
            }
            b.removeFromSuperview()
        }
        var my = M.gap
        for (i, b) in mids.enumerated() {
            let fresh = b.superview !== midDoc
            if fresh {
                midDoc.addSubview(b)
                // 重新排进来的块：上次收拢留下的动画（停在透明）一并拿掉；透明度照现在的规矩来 —— 各块藏着等胶囊落地时跟着藏，
                // 平时一定是看得见的（藏着的那一会儿被拿出列、落地后才回来的块，以前就一直透明着：回答不见了、位置还留着）
                b.layer?.removeAnimation(forKey: "converge")
                b.alphaValue = blocksHidden ? 0 : 1
            }
            place(b, NSRect(x: left, y: my, width: W, height: heights[i]), fresh: fresh && !midBlocks.isEmpty)
            my += heights[i] + M.gap
        }
        midBlocks = mids
        // 运行中、本来在底部：新内容出来时跟到底
        let maxScroll = max(0, midDoc.frame.height - midScroll.contentView.bounds.height)
        if running && atBottom && midContent > midH {
            midScroll.contentView.scroll(to: NSPoint(x: 0, y: maxScroll))
            midScroll.reflectScrolledClipView(midScroll.contentView)
        } else if midScroll.contentView.bounds.minY > maxScroll {
            midScroll.contentView.scroll(to: NSPoint(x: 0, y: maxScroll))
            midScroll.reflectScrolledClipView(midScroll.contentView)
        }
        var by = scrollFrame.maxY
        if showNext {
            place(nextRow, NSRect(x: left, y: by, width: W, height: nextH), fresh: !nextRowShown)
            by += nextH + M.gap
        }
        nextRowShown = showNext
        place(capsule, NSRect(x: left, y: by, width: W, height: capH), fresh: false)
        placeResizeEdges()
        AgentRail.applyFades(midBlocks, in: midScroll, padTop: M.gap, padBottom: M.gap)
        updateStickyBar()
        swapQuestion = false

        // 5. 卡片栏的窗口
        if showRail {
            let rx = railSide == .left ? x - M.railGap - rail.currentWidth : x + W + M.railGap
            let mx = max(140, vis.maxY - 12 - y)
            let rh = min(railContent, mx)
            let rt = y + rh > vis.maxY - 12 ? max(vis.minY + 12, vis.maxY - 12 - rh) : y
            lastRail = (rx, rt, rh)
            let appearing = rail.window.parent == nil
            rail.layout(x: rx, top: rt, height: rh, animated: (anim || fadeFresh) && !appearing)
            if appearing {
                rail.window.level = window.level
                rail.window.alphaValue = anim ? 0 : 1
                window.addChildWindow(rail.window, ordered: .above)
                rail.window.orderFront(nil)
                if anim {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = AIMotion.switchFast
                        rail.window.animator().alphaValue = 1
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                        guard let self, !self.isClosing, self.rail.window.alphaValue < 1 else { return }
                        self.rail.window.alphaValue = 1
                    }
                }
            }
        } else if rail.window.parent != nil || rail.window.isVisible {
            window.removeChildWindow(rail.window)
            rail.window.orderOut(nil)
            lastRail = nil
        }
        if showRail { finishLiveLayout(animated: anim) }

        // 窗口的阴影按新的内容重算（动画走完再算一次）
        window.refreshShadow(settle: anim ? AIMotion.resize + 0.08 : 0)
        // 右上角展开着：大小变了，圆点跟着让
        if dock == .expanded { shelf?.expandedLayoutChanged(self) }

        // 6. 动完把窗口缩回真正的大小
        // 滚动区在动画里先不缩（见上）。窗口大小没变的时候（回答很长、整列已经顶到高度上限，只是下面多了一行「下一个等你的」/ 输入胶囊，
        // 中间那段该让出地方）没有下面那次 settle，滚动区就一直比该有的高、底下一截压在输入胶囊后面：滚到头还差一点看不到 → 单独缩回来
        if shownCG == winCG, shownScroll.height != scrollFrame.height {
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.resize + 0.04) { [weak self] in
                guard let self, !self.isClosing, self.layoutGen == gen else { return }
                var sf = self.midScroll.frame
                guard sf.height != self.scrollTargetHeight else { return }
                sf.size.height = self.scrollTargetHeight
                self.midScroll.frame = sf
                AgentRail.applyFades(self.midBlocks, in: self.midScroll, padTop: M.gap, padBottom: M.gap)
            }
        }
        if shownCG != winCG {
            DispatchQueue.main.asyncAfter(deadline: .now() + AIMotion.resize + 0.04) { [weak self] in
                guard let self, !self.isClosing, self.layoutGen == gen, self.drag == nil else { return }
                self.settle(to: winCG, from: shownCG)
            }
        }
    }

    // MARK: 顶上那条「收起」

    /// 过程 / 往前 N 轮的标题那行多高（滚过了这么多就算看不见标题了）
    static let stickyHeaderHeight: CGFloat = 40

    /// 按现在滚到哪决定露不露、管哪一块：展开着的过程 / 往前 N 轮，标题那行已经滚出了顶边、下面还有一大截在眼前
    private func updateStickyBar() {
        var pick: (StickyKind, NSView, String)?
        if !isClosing, !blocksHidden, drag == nil, window.isVisible {
            let top = midScroll.contentView.bounds.minY + M.gap
            func scrolledPast(_ b: NSView) -> Bool {
                b.frame.minY + Self.stickyHeaderHeight < top && b.frame.maxY > top + AgentStickyCollapseBar.height + 12
            }
            if processShown(current), midBlocks.contains(where: { $0 === process }), scrolledPast(process) {
                pick = (.process, process, process.currentTitle.isEmpty ? "过程" : process.currentTitle)
            } else if historyOpen, midBlocks.contains(where: { $0 === history }), scrolledPast(history) {
                pick = (.history, history, "往前 \(rounds.count - 1) 轮")
            }
        }
        guard let (kind, b, text) = pick else {
            if stickyKind != nil { stickyKind = nil; fadeSticky(in: false) }
            return
        }
        stickyBar.setText(text)
        stickyBar.frame = NSRect(x: midScroll.frame.minX + b.frame.minX, y: midScroll.frame.minY + M.gap,
                                 width: b.frame.width, height: AgentStickyCollapseBar.height)
        if stickyKind == nil { fadeSticky(in: true) }
        stickyKind = kind
    }

    private var stickyFade = 0
    private func fadeSticky(in show: Bool) {
        stickyFade += 1
        let g = stickyFade
        if show {
            stickyBar.alphaValue = 0
            stickyBar.isHidden = false
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AgentShellStyle.reduceMotion ? AIMotion.reducedFade : 0.15
            stickyBar.animator().alphaValue = show ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self, self.stickyFade == g, !show else { return }
            self.stickyBar.isHidden = true
        })
        window.refreshShadow(settle: 0.2)
    }

    /// 点了顶上那条：收起那一块，滚回它的标题那行（块的顶边不会因为收起挪动：上面的块没变）
    func collapseSticky() {
        guard let kind = stickyKind else { return }
        touched()
        let b: NSView = kind == .process ? process : history
        let blockTop = b.frame.minY
        switch kind {
        case .process: current.processOpen = false
        case .history: historyOpen = false; historyExpanded = nil
        }
        Log.info("AI 卡片：顶上那条「收起」→ 收起\(kind == .process ? "过程" : "往前 \(rounds.count - 1) 轮")")
        stickyKind = nil
        fadeSticky(in: false)
        flush(animated: true)
        let maxScroll = max(0, midDoc.frame.height - midScroll.contentView.bounds.height)
        midScroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, blockTop - M.gap), maxScroll)))
        midScroll.reflectScrolledClipView(midScroll.contentView)
    }

    /// 窗口从临时的大框缩回真正的大小：块的屏幕位置不变
    private func settle(to winCG: CGRect, from shownCG: CGRect) {
        let dx = winCG.minX - shownCG.minX, dy = winCG.minY - shownCG.minY
        applyWindowFrame(winCG)
        for v in [pill, mainBlock, pinBlock, minBlock, closeBlock, nextRow, capsule] as [NSView] { v.frame = v.frame.offsetBy(dx: -dx, dy: -dy) }
        var sf = midScroll.frame
        sf.size.height = scrollTargetHeight
        sf.origin.y -= dy
        sf.size.width = winCG.width
        midScroll.frame = sf
        midDoc.frame.size.width = sf.width
        for b in midBlocks { b.frame.origin.x -= dx }
        AgentRail.applyFades(midBlocks, in: midScroll, padTop: M.gap, padBottom: M.gap)
        if let r = lastRail { rail.layout(x: r.x, top: r.top, height: r.height, animated: false) }
        placeResizeEdges()
        updateStickyBar()
        window.refreshShadow()
    }

    /// 中间滚动区真正的高度（动画期间滚动区先按大的放，settle 时缩回这个）
    private var scrollTargetHeight: CGFloat = 0

    private func applyWindowFrame(_ cg: CGRect, relayoutRail: Bool = true) {
        let ns = ScreenGeometry.toNS(cg)
        if window.frame != ns { window.setFrame(ns, display: false) }   // 卡片栏是子窗口：会跟着挪，之后再按自己的位置放
        root.frame = NSRect(origin: .zero, size: ns.size)
        if relayoutRail, let r = lastRail, rail.window.parent != nil { rail.layout(x: r.x, top: r.top, height: r.height, animated: false) }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - 中间一列左右边框上拖动改宽度的那条

/// 看不见的一条（边框两边各 6pt）：指针停上去 / 拖着时边框上露出一小条白色把手，指针换成左右箭头；双击回到默认宽度。
/// 窗口是透明的，完全透明的地方点击会穿透到下面的应用：铺一层看不见的底（和 AnswerWindow 不透明时一样 0.012）才接得到。
/// 滚轮交给中间的滚动区（停在边上滚也照样滚）
final class AgentResizeEdge: NSView {
    /// 横着的一条（底边，拖动改高度）：指针是上下箭头，把手横着、跟着指针左右走
    let horizontal: Bool
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    var onReset: (() -> Void)?
    weak var scrollTarget: NSView?

    private let grip = CALayer()
    private var tracking: NSTrackingArea?
    private var hovering = false
    private var active = false
    private var dragging = false

    init(horizontal: Bool = false) {
        self.horizontal = horizontal
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.012).cgColor
        grip.backgroundColor = NSColor(white: 1, alpha: 0.6).cgColor
        grip.cornerRadius = 1.5
        grip.opacity = 0
        layer?.addSublayer(grip)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var cursor: NSCursor { horizontal ? .resizeUpDown : .resizeLeftRight }
    /// 把手沿着这条边的位置（竖的看 y，横的看 x）
    private func along(_ p: NSPoint) -> CGFloat { horizontal ? p.x : p.y }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        cursor.set()
        showGrip(at: along(convert(event.locationInWindow, from: nil)))
    }
    override func mouseMoved(with event: NSEvent) {
        guard hovering, !dragging else { return }
        showGrip(at: along(convert(event.locationInWindow, from: nil)))
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        guard !dragging, !active else { return }
        hideGrip()
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset?(); return }
        dragging = true
        onBegan?(ScreenGeometry.toCG(NSEvent.mouseLocation))
    }
    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        cursor.set()
        onMoved?(ScreenGeometry.toCG(NSEvent.mouseLocation))
    }
    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        onEnded?()
        if !hovering { NSCursor.arrow.set() }
    }

    override func scrollWheel(with event: NSEvent) {
        if let t = scrollTarget { t.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    /// 正在拖（鼠标或全屏层转来的触摸）：把手跟着指针 / 手指（CG）；松手收起
    func setActive(_ on: Bool, at p: CGPoint?) {
        active = on
        if on, let p, let w = window {
            showGrip(at: along(convert(w.convertPoint(fromScreen: ScreenGeometry.toNS(p)), from: nil)))
        } else if !on && !hovering {
            hideGrip()
        }
    }

    private func showGrip(at pos: CGFloat) {
        let h: CGFloat = 36
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if horizontal {
            grip.frame = CGRect(x: min(max(0, pos - h / 2), max(0, bounds.width - h)), y: (bounds.height - 3) / 2, width: min(h, bounds.width), height: 3)
        } else {
            grip.frame = CGRect(x: (bounds.width - 3) / 2, y: min(max(0, pos - h / 2), max(0, bounds.height - h)), width: 3, height: min(h, bounds.height))
        }
        CATransaction.commit()
        guard grip.opacity < 1 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = grip.presentation()?.opacity ?? grip.opacity
        a.duration = 0.12
        grip.opacity = 1
        grip.add(a, forKey: "fade")
    }

    private func hideGrip() {
        guard grip.opacity > 0 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = grip.presentation()?.opacity ?? grip.opacity
        a.duration = 0.18
        grip.opacity = 0
        grip.add(a, forKey: "fade")
    }
}
