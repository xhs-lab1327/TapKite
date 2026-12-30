import Cocoa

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
    func appendUser(_ text: String) { impl.flow.appendUser(text) }
    /// Agent 自己开的一轮（后台任务跑完接着做）：开新一轮，但不当成用户说的话
    func beginAgentRound(_ text: String) { impl.flow.beginAgentRound(text) }
    /// 输入胶囊里带着的东西（指的几处取到的场景、贴进来 / 截下来的图片和文件的路径）：发这句话之前取走
    func takeCarried() -> (scenes: [Any], files: [String]) { impl.bag.takeCarried() }
    /// 点了输入胶囊上的「指一处」/「＋」里的「截一块屏幕」（或按了 ⌘⇧P / ⌘⇧S）。正在指时再来一次指一处（或按 Esc）= 不指了
    var onCarryTool: ((AgentCardShell.CarryTool) -> Void)? { get { impl.onCarryTool } set { impl.onCarryTool = newValue } }
    /// 正在为这张卡指一处：「指一处」亮着，占位字说怎么做
    func setPicking(_ on: Bool) { impl.bag.setPicking(on) }
    /// 正在为这张卡截一块屏幕（系统的框选开着）
    func setCapturing(_ on: Bool) { impl.bag.capturing = on }
    /// 指了一处：先占一个位置（「正在看这里…」）。flying：光球还在路上，落下（revealCarried）标签才出来。带不了 / 带满了返回 nil
    func beginCarriedScene(flying: Bool) -> Int? { impl.bag.beginCarriedScene(flying: flying) }
    func revealCarried(_ id: Int) { impl.bag.revealCarried(id) }
    /// 那一处取到了（payload 为 nil = 没取到：去掉）
    func finishCarriedScene(_ id: Int, title: String, preview: ComposerPreview?, payload: Any?) {
        impl.bag.finishCarriedScene(id, title: title, preview: preview, payload: payload)
    }
    /// 带上图片 / 文件（截下来的一块屏幕）
    @discardableResult
    func addAttachments(_ paths: [String], screenshot: Bool = false) -> Int { impl.bag.addAttachments(paths, screenshot: screenshot) }
    /// 新带上的东西在输入胶囊里落在哪（CG）；卡片没露着时是 nil
    var carryLanding: CGPoint? { impl.bag.carryLanding }
    var carryFull: Bool { impl.bag.carryFull }
    /// 卡片下面写了的标注：「标注「标题」：…」几行（调用方接在这句后面一起发），取过就清掉；没有是 nil。隐藏前缀的 id 由 hiddenContext 带上
    func takeNoteLines() -> String? { impl.noteBook.takeNoteLines() }
    /// 运行中又说了一句：不开新一轮，过程块里记一行。steering = 会话能插话（不能插话时会先打断这一轮再带上这句重发）
    func interject(_ text: String, steering: Bool, splittable: Bool = false) { impl.flow.interject(text, steering: steering, splittable: splittable) }
    /// 点了插话那行的「改成新对话」/ 把那一行从这个对话里拿掉
    var onSplitInterjection: (() -> Void)? { get { impl.flow.onSplitInterjection } set { impl.flow.onSplitInterjection = newValue } }
    func removeLastInterjection() { impl.flow.removeLastInterjection() }
    /// 当前这一段回答（累计全文，流式频繁调用）：tapkite 块变成卡片，其余是结论
    func setMessage(_ markdown: String) { impl.output.setMessage(markdown) }
    /// 记进对话记录的回答：结论正文（去掉卡片块）+ 这一段报过的卡片标题
    var recordedReply: String { impl.output.recordedReply }
    /// 记进对话记录的原文（结论 + 这一轮的 tapkite 块）：从记录重新打开时喂回 setMessage，卡片照样出来
    var restorableReply: String { impl.output.restorableReply }
    /// 卡片上做过的事（键「第几轮/卡片 id」）/ 从记录重新打开时放回去（都记成看过）
    func cardStateRecords() -> [String: AICardStateRecord] { impl.records.cardStateRecords() }
    func restoreCardStates(_ records: [String: AICardStateRecord]) { impl.records.restoreCardStates(records) }
    /// 从记录重新打开：一轮一轮放回去 —— 每句用户的话开一轮（首问打开卡片时已放好），进下一轮之前先放回卡片上做过的事（带到下一轮的卡按当时的样子挑），
    /// 每段回答的原文喂回 setMessage（卡片「更新于」按那一轮的时间）；一轮里你点了按钮之后 Agent 又更新的卡照记录出更正卡。最后把做过的事全放回去、
    /// 记成看过。放的这段时间不排版，放完一次排好。AgentConversations.continueConversation 和演示都走这里
    func replay(_ turns: [AgentReplayTurn], states: [String: AICardStateRecord]) { impl.records.replay(turns, states: states) }
    /// 每次排完一遍：调用方把卡片状态记进对话记录
    var onFlushed: (() -> Void)? { get { impl.onFlushed } set { impl.onFlushed = newValue } }
    /// 当前轮思考 / 进度摘要（过程块的标题、展开后的步骤里用）
    func setThought(_ text: String) { impl.output.setThought(text) }
    /// 工具行（同 id 更新）。parent：子 Agent 里的调用 = 发起它的那次调用的 id（挂在那一步下面，不算主 Agent 的一步）。
    /// 返回这一行是不是主 Agent 的一步（子 Agent 里的、挂到了发起它的那一步下面的 = false）
    @discardableResult
    func upsertTool(id: String, title: String, kind: AgentToolKind, status: String, detail: String?, images: [AgentToolImage] = [], parent: String? = nil) -> Bool {
        impl.output.upsertTool(id: id, title: title, kind: kind, status: status, detail: detail, images: images, parent: parent)
    }
    /// 作废的工具调用（插话时还没写完、没执行）：拿掉那一行，不算一步
    func dropTool(id: String) { impl.output.dropTool(id: id) }
    /// 待办列表（completed ✓ / in_progress ● / pending ○）
    func setPlan(_ items: [(content: String, status: String)]) { impl.output.setPlan(items) }
    /// 运行中：输入胶囊右端是 ■，发出的话是插话
    func setRunning(_ on: Bool) { impl.output.setRunning(on) }
    /// 这一轮结束以后还在后台跑的东西（名字；空 = 没有）：回答下面一行、右上角的胶囊 / 圆点上都看得出「还没完」
    func setBackgroundTasks(_ names: [String]) { impl.setBackgroundTasks(names) }
    /// 这次结束的是一次卡片操作、而且升成了正式的一轮：返回那一轮的问题（「在卡片「…」上点了「…」」），取一次就清掉
    func takePromotedAction() -> String? { impl.output.takePromotedAction() }
    /// 刚因为点卡片按钮开了新的一轮：返回那一轮的问题（取一次就清掉），调用方记进对话记录
    func takeActionRoundQuestion() -> String? { impl.output.takeActionRoundQuestion() }
    var isRunning: Bool { impl.output.running }
    /// 还在等确认的权限请求一律拒绝（插话时：用户说了新的要求，就是「不要这样做，听我的」）
    func declinePermissions() { impl.permissions.declinePermissions() }
    func showError(_ message: String) { impl.output.showError(message) }
    /// 权限确认：卡片栏顶上一张确认卡（琥珀），按 options 顺序出按钮（allow_* 主按钮 / 普通、reject_* 只有字），
    /// 点了回调 optionId；卡片关闭时回调 nil
    /// outlivesRound：这张确认卡不跟着这一轮结束而取消。后端来的权限请求一轮结束时会话那边就作废了，卡要跟着收；
    /// TapKite 自己问的（建 / 改 / 删自动任务）等的是用户，和这一轮跑没跑完无关——Agent 等不及先把话说完了，卡还得留着让用户点
    @discardableResult
    func askPermission(title: String, detail: String?, options: [(id: String, name: String, kind: String)],
                       outlivesRound: Bool = false, trial: Bool = false, rows: [(key: String, value: String)] = [],
                       completion: @escaping (String?) -> Void) -> ((String) -> Void)? {
        impl.permissions.askPermission(title: title, detail: detail, options: options, outlivesRound: outlivesRound,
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
    func hiddenContext(includeLedger: Bool) -> String? { impl.composer.hiddenContext(includeLedger: includeLedger) }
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
    var isEditing: Bool { impl.editor.editingIndex != nil }
    /// 修改中：用这段文字（语音结果）发出
    func submitEdit(_ text: String) { impl.editor.submitEdit(text) }
    /// 第 index 句用户说的话
    func userText(at index: Int) -> String? { impl.flow.userText(at: index) }
    /// 去掉第 index 句及之后的所有轮次，换成新的一句
    func rewind(to index: Int, with text: String) { impl.flow.rewind(to: index, with: text) }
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
    func dropRounds(from index: Int) { impl.flow.dropRounds(from: index) }
    /// 这一轮是在别的窗口长按接进来的：过程块第一行「接着问 · 带上了 Numbers「Q4 预算」的内容」+「改成新对话」（appendUser 之后调）
    func markContinued(_ via: AgentRoundVia) { impl.flow.markContinued(via) }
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
